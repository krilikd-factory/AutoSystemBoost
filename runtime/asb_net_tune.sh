#!/system/bin/sh
# asb_net_tune.sh - plan N7: find the best download ramp (TCP congestion control) and packet
# queue (root qdisc) for the link in use, by measuring them on this link, and keep the winner.
#
#   candidates            the link in use (wifi|mobile), what the kernel offers and the plan
#   run [--allow-mobile]  measure, decide, apply the clear winner (Wi-Fi; mobile only with the flag)
#   status                last result per link kind, for the WebUI and asbdiag
#   revert                the network values ASB had before the first tune
#
# Only from the WebUI button: no schedule, no worker, nothing reported anywhere. The one network
# use is the download itself, https://speed.cloudflare.com/__down?bytes=N (the host the line check
# already uses), plus ICMP echo to the same host while it runs. No address, network name, operator
# or MAC is written; the state keeps algorithm names, Mbit/s and ms.
#
# The measurement:
# - candidates: the chain in force plus at most 5 (Wi-Fi) or 3 (mobile) others, from what the
#   kernel lists in tcp_available_congestion_control and the queues tc can really put on this
#   link (each tried and taken back at once). A root qdisc ASB cannot recreate (a vendor htb tree,
#   noqueue) is never replaced: then only the ramp is tried.
# - two rounds in mirrored order (A B C ... C B A): a slow drift of the line cannot favour one.
#   Each sample is one download of a fixed size; Mbit/s from bytes over time, and the median of
#   pings sent while it runs as the delay under load.
# - a winner must beat the chain in force by more than the spread measured in this run (the range
#   of both, at least 3 % of the speed and 1 ms): faster with no worse delay, or a lower delay with
#   no lower speed. Otherwise the chain in force stays ("within noise" / "already best").
# - hard limit of 90 s; the original values come back on any exit, failure or a change of link.
# The winner is kept through governor.conf's per-link keys (net_congestion_<kind>,
# net_qdisc_<kind>) with asb_config_safe.sh and applied by asb_net_apply.sh, their one owner; the
# route watcher re-applies the per-link choice when the link changes (event-driven).
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_NT_CONF:-$MODDIR/config/governor.conf}"
D="${ASB_NT_DIR:-/data/adb/asb/net_tune}"
PROC="${ASB_NT_PROC:-/proc}"
NET="${ASB_NT_NET:-/sys/class/net}"
HOST="${ASB_NT_HOST:-speed.cloudflare.com}"
CFGW="${ASB_NT_CFGW:-$MODDIR/runtime/asb_config_safe.sh}"
PICK="${ASB_NT_PICK:-/data/adb/asb/readouts/net_pick}"
SNAP="${ASB_NT_SNAP:-/data/adb/asb/governor.conf.snapshot}"
BYTES_WIFI="${ASB_NT_BYTES_WIFI:-8000000}"
BYTES_MOBILE="${ASB_NT_BYTES_MOBILE:-3000000}"
SECS_WIFI="${ASB_NT_SECS_WIFI:-6}"
SECS_MOBILE="${ASB_NT_SECS_MOBILE:-8}"
MAX_WIFI=6
MAX_MOBILE=4
ROUNDS=2
LIMIT="${ASB_NT_LIMIT:-90}"
PINGS=8
PING_DELAY="${ASB_NT_PING_DELAY:-0.2}"

_cfg() { grep -m1 -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | sed 's/.*=//; s/#.*//' | tr -d ' \r'; }
_now() { case "${ASB_NT_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_NT_NOW" ;; esac; }
_cs() { awk '{ printf "%d\n", $1 * 100 + 0.5 }' "$PROC/uptime" 2>/dev/null; }
_num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
_name() { case "$1" in ''|*[!a-z0-9_]*) return 1 ;; esac; return 0; }

# iproute2 and tc from the system, never the root manager's BusyBox applets (no congctl there).
_bin() {
  for _b in "/system/bin/$1" "/system/xbin/$1" "/vendor/bin/$1"; do [ -x "$_b" ] && { echo "$_b"; return 0; }; done
  command -v "$1" 2>/dev/null
}
IP="${ASB_NT_IP:-$(_bin ip)}"; IP="${IP:-ip}"
TC="${ASB_NT_TC-$(_bin tc)}"
PING="${ASB_NT_PING:-ping}"

# --- the link in use ---------------------------------------------------------------------------
_dev() { "$IP" route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n 1; }
_kind() {
  [ -n "$1" ] || { echo none; return; }
  if [ -d "$NET/$1/wireless" ] || [ -d "$NET/$1/phy80211" ]; then echo wifi; return; fi
  case "$1" in
    wlan*|swlan*) echo wifi ;;
    rmnet*|ccmni*|wwan*|v4-rmnet*|v4-ccmni*|ppp*) echo mobile ;;
    *) echo other ;;
  esac
}
_routes() { "$IP" route show table all 2>/dev/null | grep '^default' | grep -E " dev $1( |\$)"; }
_cc_live() { head -n 1 "$PROC/sys/net/ipv4/tcp_congestion_control" 2>/dev/null | tr -d ' \r\n'; }
_cc_set() { _name "$1" && printf '%s\n' "$1" > "$PROC/sys/net/ipv4/tcp_congestion_control" 2>/dev/null; }
# The ramp the link really runs: a congctl on its route beats the system-wide value.
_cc_eff() {
  _ce="$(_routes "$1" | sed -n 's/.* congctl \([a-z0-9_]*\).*/\1/p' | head -n 1)"
  [ -n "$_ce" ] && echo "$_ce" || _cc_live
}
_q_live() {
  [ -n "$TC" ] || { echo -; return; }
  _ql="$("$TC" qdisc show dev "$1" 2>/dev/null | awk '/ root/ { print $2; exit }')"
  echo "${_ql:--}"
}
# Same grammar as asb_net_apply.sh, so a kept queue is the queue that was measured.
_q_put() {
  case "$2" in
    fq) "$TC" qdisc replace dev "$1" root fq pacing >/dev/null 2>&1 ;;
    fq_codel) "$TC" qdisc replace dev "$1" root fq_codel target 5ms interval 100ms ecn >/dev/null 2>&1 ;;
    cake) "$TC" qdisc replace dev "$1" root cake besteffort triple-isolate >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
  [ "$(_q_live "$1")" = "$2" ]
}
# Only a root ASB can put back exactly: its own three, or a kernel default that deleting the root
# recreates. A vendor tree (htb with classes and filters) or noqueue is left alone.
_q_restorable() { case "$1" in fq|fq_codel|cake|pfifo_fast|mq) return 0 ;; esac; return 1; }
_q_back() {
  case "$2" in
    fq|fq_codel|cake) _q_put "$1" "$2" ;;
    *) "$TC" qdisc del dev "$1" root >/dev/null 2>&1; [ "$(_q_live "$1")" = "$2" ] ;;
  esac
}

# --- one run at a time ----------------------------------------------------------------------------
_HELD=0
_lock() {
  mkdir -p "$D" 2>/dev/null
  if ! mkdir "$D/lock" 2>/dev/null; then
    _lp="$(cat "$D/lock/pid" 2>/dev/null | tr -cd '0-9')"
    if [ -n "$_lp" ] && kill -0 "$_lp" 2>/dev/null; then return 1; fi
    [ -z "$_lp" ] && [ -n "$(find "$D/lock" -maxdepth 0 -mmin -5 2>/dev/null)" ] && return 1
    rm -rf "$D/lock" 2>/dev/null; mkdir "$D/lock" 2>/dev/null || return 1
  fi
  echo "$$" > "$D/lock/pid" 2>/dev/null
  _HELD=1
}
_unlock() { [ "$_HELD" = 1 ] && rm -rf "$D/lock" 2>/dev/null; _HELD=0; }

# --- what can be tried ------------------------------------------------------------------------------
_avail() { tr ' \t' '\n\n' < "$PROC/sys/net/ipv4/tcp_available_congestion_control" 2>/dev/null | grep -E '^[a-z0-9_]+$' | awk '!s[$0]++' | tr '\n' ' '; }
# Each of ASB's queues put on the link and taken back at once; a refusal or a root that cannot
# be put back leaves the queue out.
_q_probe() {
  _qp=""
  [ -n "$TC" ] && _q_restorable "$2" || { echo ""; return; }
  for _q in fq fq_codel cake; do
    if [ "$_q" = "$2" ]; then _qp="$_qp $_q"; continue; fi
    if _q_put "$1" "$_q"; then _qp="$_qp $_q"; fi
    _q_back "$1" "$2" || { _q_back "$1" "$2"; }
  done
  echo "$_qp"
}
# cc|q lines, the chain in force first ("q" empty = the queue in force).
_plan() {
  _pa=" $1 " _pq=" $2 " _pc="$3" _pq0="$4" _pmax="$5"
  {
    echo "$_pc|"
    if [ -n "$(echo $2)" ]; then
      for _pp in bbr:fq cubic:fq_codel bbr3:fq westwood:fq_codel cubic:cake bbr:fq_codel cubic:fq bbr:cake; do
        echo "${_pp%%:*}|${_pp#*:}"
      done
    fi
    for _pp in bbr bbr3 cubic westwood htcp; do echo "$_pp|"; done
  } | while IFS='|' read -r _c _q; do
    case "$_pa" in *" $_c "*) : ;; *) continue ;; esac
    [ -n "$_q" ] && [ "$_q" = "$_pq0" ] && _q=""
    if [ -n "$_q" ]; then case "$_pq" in *" $_q "*) : ;; *) continue ;; esac; fi
    echo "$_c|$_q"
  done | awk -v m="$_pmax" '!s[$0]++ && n < m { print; n++ }'
}

# --- one sample -------------------------------------------------------------------------------------
_client() {
  if [ -n "${ASB_NT_CLIENT:-}" ]; then echo "$ASB_NT_CLIENT"; return 0; fi
  if command -v curl >/dev/null 2>&1; then echo "curl -4 -f -s -o - --max-time $1"; return 0; fi
  for _bb in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /data/adb/ap/bin/busybox; do
    [ -x "$_bb" ] && "$_bb" wget --help >/dev/null 2>&1 && { echo "$_bb wget -q -O - -T $1"; return 0; }
  done
  command -v wget >/dev/null 2>&1 && { echo "wget -q -O - -T $1"; return 0; }
  return 1
}
_JOB=""
_sample() {
  _f="$D/bytes.$$"; rm -f "$_f"
  _to=""; [ -z "${ASB_NT_CLIENT:-}" ] && command -v timeout >/dev/null 2>&1 && _to="timeout $SECS"
  _c0="$(_cs)"
  ( $_to $CLIENT "https://$HOST/__down?bytes=$BYTES" 2>/dev/null | wc -c > "$_f" ) &
  _JOB=$!
  # A moment for the transfer to start, so the pings meet a loaded link, not the TLS handshake.
  sleep "$PING_DELAY" 2>/dev/null
  _pl=""; _pn=0
  while [ "$_pn" -lt "$PINGS" ]; do
    _pt="$($PING -c 1 -W 1 "$HOST" 2>/dev/null | sed -n 's/.*time[=<]\([0-9.]*\).*/\1/p' | head -n 1)"
    [ -n "$_pt" ] && _pl="$_pl $_pt"
    _pn=$((_pn + 1))
    kill -0 "$_JOB" 2>/dev/null || break
  done
  wait "$_JOB" 2>/dev/null; _JOB=""
  _c1="$(_cs)"
  _by="$(tr -cd '0-9' < "$_f" 2>/dev/null)"; rm -f "$_f"
  _kb=0
  if _num "$_by" && [ "$_by" -ge 100000 ] && _num "$_c0" && _num "$_c1" && [ "$_c1" -gt "$_c0" ]; then
    _kb="$(awk -v b="$_by" -v c="$((_c1 - _c0))" 'BEGIN { printf "%d\n", b * 8 / 1000 / (c / 100) }')"
  fi
  _ms="$(echo $_pl | tr ' ' '\n' | grep . | sort -n | awk '{ a[NR] = $1 } END { if (NR) printf "%d\n", (NR % 2 ? a[(NR + 1) / 2] : (a[NR / 2] + a[NR / 2 + 1]) / 2) + 0.5; else print "-" }')"
  echo "$_kb|${_ms:--}"
}

# --- the chain in force and its way back ----------------------------------------------------------------
_TOUCH=0 _QCHG=0 _RTS="" CC0="" SYS0="" Q0="" DEV=""
# A link whose routes carry their own ramp gets the candidate on those routes only; otherwise the
# system-wide value carries it. The system-wide value is put back as it was (SYS0), not as the
# link ran (CC0).
_set() {
  _TOUCH=1
  if [ -z "$_RTS" ]; then _cc_set "$1" || return 1
  else
    printf '%s\n' "$_RTS" | while IFS= read -r _r; do
      [ -n "$_r" ] || continue
      "$IP" route change $(printf '%s' "$_r" | sed 's/ congctl [a-z0-9_]*//') congctl "$1" >/dev/null 2>&1
    done
  fi
  [ "$(_cc_eff "$DEV")" = "$1" ] || return 1
  if [ -n "$2" ]; then _QCHG=1; _q_put "$DEV" "$2" || return 1
  elif [ "$_QCHG" = 1 ]; then _q_back "$DEV" "$Q0" || return 1; _QCHG=0
  fi
  return 0
}
_restore() {
  [ "$_TOUCH" = 1 ] || return 0
  [ -n "$_JOB" ] && kill "$_JOB" 2>/dev/null
  [ "$(_cc_live)" = "$SYS0" ] || _cc_set "$SYS0"
  if [ -n "$_RTS" ]; then
    printf '%s\n' "$_RTS" | while IFS= read -r _r; do [ -n "$_r" ] && "$IP" route change $_r >/dev/null 2>&1; done
  fi
  [ "$_QCHG" = 1 ] && { _q_back "$DEV" "$Q0" || _q_back "$DEV" "$Q0"; }
  _TOUCH=0 _QCHG=0
}

# --- the decision -------------------------------------------------------------------------------------------
# In: the plan (cc|q per line, the chain in force first) and the samples (cc|q|kbit/s|ms).
# Out: m|cc|q|median kbit/s|range kbit/s|median ms|range ms|samples|in force|winner, then
# w|<plan line or 0>|<reason>.
_decide() {
  awk -F'|' '
    function med(arr, n,   i, j, x, t) { for (i = 1; i <= n; i++) t[i] = arr[i]
      for (i = 2; i <= n; i++) { x = t[i]; for (j = i - 1; j >= 1 && t[j] > x; j--) t[j + 1] = t[j]; t[j + 1] = x }
      lo = t[1]; hi = t[n]; return n % 2 ? t[(n + 1) / 2] : (t[n / 2] + t[n / 2 + 1]) / 2 }
    function mx(a, b) { return a > b ? a : b }
    FNR == NR { ord[++nc] = $1 "|" $2; next }
    { k = $1 "|" $2; if ($3 + 0 > 0) { nk[k]++; K[k, nk[k]] = $3 + 0
        if ($4 ~ /^[0-9]+$/) { nm[k]++; M[k, nm[k]] = $4 + 0 } } }
    END {
      for (i = 1; i <= nc; i++) { k = ord[i]; n = nk[k] + 0
        if (n >= 2) { for (j = 1; j <= n; j++) a[j] = K[k, j]; mk[i] = med(a, n); rk[i] = hi - lo
          if (nm[k] >= 1) { for (j = 1; j <= nm[k]; j++) a[j] = M[k, j]; mm[i] = med(a, nm[k]); rm[i] = hi - lo; hm[i] = 1 } }
        ok[i] = n >= 2 }
      win = 0; why = "current_failed"
      if (ok[1]) {
        bs = 0; best = 1
        for (i = 2; i <= nc; i++) if (ok[i]) {
          sk = mx(mx(rk[i], rk[1]), mk[1] * 0.03); dk = mk[i] - mk[1]
          h = hm[i] && hm[1]; sm = mx(mx(rm[i], rm[1]), 1); dm = mm[i] - mm[1]
          fast = dk > sk && (!h || dm <= sm); calm = h && -dm > sm && -dk <= sk
          if (fast || calm) { sc = dk / mk[1] + (h ? -dm / mx(mm[1], 1) : 0); if (sc > bs) { bs = sc; win = i } }
          if (mk[i] > mk[1] || (h && mm[i] < mm[1])) best = 0 }
        why = win ? "clear_winner" : best ? "current_best" : "noise" }
      for (i = 1; i <= nc; i++) { split(ord[i], p, "|")
        printf "m|%s|%s|%s|%s|%s|%s|%d|%d|%d\n", p[1], p[2], ok[i] ? int(mk[i] + 0.5) : "-", ok[i] ? int(rk[i] + 0.5) : "-",
          hm[i] ? int(mm[i] + 0.5) : "-", hm[i] ? int(rm[i] + 0.5) : "-", nk[ord[i]] + 0, (i == 1), (i == win) }
      printf "w|%d|%s\n", win, why
    }' "$1" "$2"
}

# --- results -------------------------------------------------------------------------------------------------
# last_<kind>: r|epoch|verdict|reason|cc in force|queue in force|kbit/s|ms|cc kept|queue kept|kbit/s|ms|chains,
# then the m| lines with the queue in force written out (never an address, name or interface).
_save() {
  _sk="$1" _sv="$2" _sr="$3"
  mkdir -p "$D" 2>/dev/null
  {
    if [ -s "$D/meas.$$" ]; then
      awk -F'|' -v e="$(_now)" -v v="$_sv" -v r="$_sr" -v q0="$Q0" -v n="$_NC" '
        $1 == "m" { if ($3 == "") $3 = q0; line[++c] = $0; if ($9 == 1) cur = $0; if ($10 == 1) w = $0 }
        END { split(cur, a, "|"); if (w == "") w = cur; split(w, b, "|")
          printf "r|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n", e, v, r, a[2], a[3], a[4], a[6], b[2], b[3], b[4], b[6], n
          for (i = 1; i <= c; i++) print line[i] }' OFS='|' "$D/meas.$$"
    else
      printf 'r|%s|%s|%s|%s|%s|-|-|%s|%s|-|-|%s\n' "$(_now)" "$_sv" "$_sr" "${CC0:--}" "${Q0:--}" "${CC0:--}" "${Q0:--}" "${_NC:-0}"
    fi
  } > "$D/last_$_sk.tmp" 2>/dev/null && mv -f "$D/last_$_sk.tmp" "$D/last_$_sk" 2>/dev/null
}
_status() {
  echo "nt|host|$HOST"
  echo "nt|limits|$BYTES_WIFI|$BYTES_MOBILE|$ROUNDS|$MAX_WIFI|$MAX_MOBILE|$LIMIT"
  [ -s "$D/orig.conf" ] && echo 'nt|revertable|1' || echo 'nt|revertable|0'
  [ -s "$D/refused" ] && echo "nt|refused|$(head -n 1 "$D/refused")"
  # win|kind|ramp|queue|Smart applies the ramp|Smart applies the queue; smart|profile is Smart|link now|in force now
  _sm=0; _smart && [ "$(_cfg net_per_network)" != 1 ] && _sm=1
  _sn="$(_kind "$(_dev)")" _so=0
  for _k in wifi mobile; do
    _wr="$(head -n 1 "$D/win_$_k" 2>/dev/null)"
    case "$_wr" in *\|*) : ;; *) continue ;; esac
    _xc="${_wr%%\|*}" _xq="${_wr#*\|}" _oc=0 _oq=0
    [ "$_sm" = 1 ] && [ -n "$_xc" ] && _auto net_congestion "$_k" && _oc=1
    [ "$_sm" = 1 ] && [ -n "$_xq" ] && _auto net_qdisc "$_k" && _oq=1
    [ "$_k" = "$_sn" ] && [ "$_oc$_oq" != 00 ] && _so=1
    echo "nt|win|$_k|$_xc|$_xq|$_oc|$_oq"
  done
  _smart && echo "nt|smart|1|$_sn|$_so" || echo "nt|smart|0|$_sn|0"
  for _k in wifi mobile; do
    [ -s "$D/last_$_k" ] || continue
    sed -n '1s/^r|/nt|last|'"$_k"'|/p; 2,$s/^m|/nt|meas|'"$_k"'|/p' "$D/last_$_k" 2>/dev/null
  done
  return 0
}
_out() { echo "nt|result|$1|$2|${KIND:-none}"; [ -n "${3:-}" ] && _save "$KIND" "$1" "$2"; _status; }

# --- the settings ------------------------------------------------------------------------------------------
_apply() { if [ -n "${ASB_NT_APPLY:-}" ]; then $ASB_NT_APPLY >/dev/null 2>&1; else MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_apply.sh" >/dev/null 2>&1; fi; }
# A button choice like a WebUI one: through the one writer, into the snapshot that keeps user choices.
# A busy writer (another ASB change holding the config lock) gets one more try; a refusal keeps the
# writer's own reason in $D/refused, so the card and asbdiag say why instead of a bare code (test39).
_write() {
  _wn=0
  while :; do
    if sh "$CFGW" set-many --snapshot "$SNAP" "$@" >/dev/null 2>"$D/write.err"; then rm -f "$D/write.err" "$D/refused"; return 0; fi
    _wn=$((_wn + 1))
    grep -q 'lock' "$D/write.err" 2>/dev/null && [ "$_wn" -lt 2 ] && { sleep "${ASB_NT_RETRY_S:-2}" 2>/dev/null; continue; }
    break
  done
  _wm="$(sed -n 's/^asb_config_safe: //p' "$D/write.err" 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_ .:=-' | cut -c1-120)"
  printf '%s|%s\n' "$(_now)" "${_wm:-no_reason}" > "$D/refused" 2>/dev/null
  rm -f "$D/write.err"; return 1
}
# What ASB had before the first tune: the four per-link keys, the system-wide ramp and the queue of
# each link kind as the first tune of that kind found it.
_orig_keep() {
  mkdir -p "$D" 2>/dev/null
  if [ ! -s "$D/orig.conf" ]; then
    { for _ok in net_congestion_wifi net_qdisc_wifi net_congestion_mobile net_qdisc_mobile; do
        _ov="$(_cfg "$_ok")"; echo "$_ok=${_ov:-auto}"; done
      echo "live_cc=$SYS0"; } > "$D/orig.conf.tmp" && mv -f "$D/orig.conf.tmp" "$D/orig.conf" && _ORIG_NEW=1
  fi
  grep -q "^live_q_$KIND=" "$D/orig.conf" 2>/dev/null || echo "live_q_$KIND=$DEV:$Q0" >> "$D/orig.conf"
}
# Under the Smart profile a dimension whose keys are "auto" (the link kind's and the global one) is
# Smart's: the tune leaves those keys alone and files the winner in win_<kind> (ramp|queue), which
# asb_net_apply.sh applies while Smart is the profile, on its usual passes and route events. A value
# the user set is still written, and wins. Outside Smart the file is not used.
_smart() { [ "$(tr -d ' \t\r\n' 2>/dev/null < "$MODDIR/current_profile")" = smart ]; }
_auto() { case "$(_cfg "$1_$2")" in ''|auto) case "$(_cfg "$1")" in ''|auto) return 0 ;; esac ;; esac; return 1; }
_win_put() { if [ -n "$2" ]; then printf '%s\n' "$2" > "$D/win_$1.tmp" && mv -f "$D/win_$1.tmp" "$D/win_$1"; else rm -f "$D/win_$1"; fi; }
_watch() {
  [ "${ASB_NT_NO_WATCH:-0}" = 1 ] && return 0
  [ -f "$MODDIR/runtime/asb_net_routes.sh" ] || return 0
  sh "$MODDIR/runtime/asb_net_routes.sh" alive >/dev/null 2>&1 && return 0
  ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_routes.sh" watch >/dev/null 2>&1 & ) &
}

# --- commands --------------------------------------------------------------------------------------------------
_link() {
  DEV="$(_dev)"; KIND="$(_kind "$DEV")"
  case "$KIND" in none) return 1 ;; esac
  CC0="$(_cc_eff "$DEV")"; SYS0="$(_cc_live)"; Q0="$(_q_live "$DEV")"
  case "$KIND" in mobile) BYTES="$BYTES_MOBILE" SECS="$SECS_MOBILE" MAX="$MAX_MOBILE" ;; *) BYTES="$BYTES_WIFI" SECS="$SECS_WIFI" MAX="$MAX_WIFI" ;; esac
  # Every chain twice inside the limit, each sample bounded by its download time and one ping.
  _fit=$(( LIMIT / (ROUNDS * (SECS + 1)) ))
  [ "$_fit" -lt "$MAX" ] && MAX="$_fit"
  return 0
}
_candidates() {
  _AV="$(_avail)"
  _QOK=""; _q_restorable "$Q0" && _QOK="$(_q_probe "$DEV" "$Q0")"
  PLAN="$(_plan "$_AV" "$_QOK" "$CC0" "$Q0" "$MAX")"
  _NC="$(printf '%s\n' "$PLAN" | grep -c .)"
}
_print_plan() {
  echo "nt|transport|$KIND"
  echo "nt|current|$CC0|$Q0"
  echo "nt|cc_avail|$(echo $_AV)"
  _q_restorable "$Q0" && [ -n "$TC" ] && echo "nt|qdisc_avail|$(echo $_QOK)" || echo "nt|qdisc_locked|$Q0"
  printf '%s\n' "$PLAN" | sed 's/^/nt|cand|/'
  echo "nt|plan|$KIND|$_NC|$ROUNDS|$BYTES|$(( (BYTES * ROUNDS * _NC + 999999) / 1000000 ))|$LIMIT|$HOST"
}

cmd_candidates() {
  _lock || { echo 'nt|result|busy|busy|none'; return 1; }
  trap '_unlock' EXIT
  _link || { echo 'nt|result|refused|no_network|none'; return 1; }
  [ "$KIND" = other ] && { echo 'nt|result|refused|other_link|other'; return 1; }
  _candidates
  _print_plan
}

cmd_run() {
  _allow=0; [ "${1:-}" = --allow-mobile ] && _allow=1
  _lock || { echo 'nt|result|busy|busy|none'; return 1; }
  trap '_restore; rm -f "$D/meas.$$" "$D/samples.$$" "$D/plan.$$" "$D/bytes.$$"; _unlock' EXIT
  trap 'exit 130' HUP INT TERM
  rm -f "$D/refused"
  KIND=none
  _link || { _out refused no_network; return 1; }
  [ "$KIND" = other ] && { _out refused other_link; return 1; }
  [ "$KIND" = mobile ] && [ "$_allow" != 1 ] && { _out refused needs_confirm; return 1; }
  if [ "$(_cfg net_per_network)" = 1 ] && grep -q "^$KIND|" "$PICK" 2>/dev/null; then _out refused per_network_on; return 1; fi
  CLIENT="$(_client "$SECS")" || { _out refused no_http_client; return 1; }
  _NC=0
  _candidates
  [ "$_NC" -ge 2 ] || { _out kept one_candidate save; return 0; }
  _print_plan
  # Routes that carry their own ramp take the candidate on the route, and get theirs back.
  _RTS="$(_routes "$DEV" | grep ' congctl ')"
  printf '%s\n' "$PLAN" > "$D/plan.$$"
  true > "$D/samples.$$"
  _t0="$(_cs)"
  _ord="$(printf '%s\n' "$PLAN"; printf '%s\n' "$PLAN" | awk '{ l[NR] = $0 } END { for (i = NR; i >= 1; i--) print l[i] }')"
  _abort=""
  _i=0
  for _row in $_ord; do
    _i=$((_i + 1))
    _el=$(( ($(_cs) - _t0) / 100 ))
    [ $((_el + SECS + 1)) -le "$LIMIT" ] || { _abort=timeout; break; }
    _nd="$(_dev)"
    if [ "$_nd" != "$DEV" ] || [ "$(_kind "$_nd")" != "$KIND" ]; then _abort=transport_changed; break; fi
    _set "${_row%%\|*}" "${_row#*\|}" || { _abort=set_failed; break; }
    _s="$(_sample)"
    _nd="$(_dev)"
    if [ "$_nd" != "$DEV" ] || [ "$(_kind "$_nd")" != "$KIND" ]; then _abort=transport_changed; break; fi
    printf '%s|%s\n' "$_row" "$_s" >> "$D/samples.$$"
  done
  _restore
  if [ "$_abort" = transport_changed ]; then _out aborted transport_changed save; return 1; fi
  _decide "$D/plan.$$" "$D/samples.$$" > "$D/meas.$$"
  _w="$(sed -n 's/^w|//p' "$D/meas.$$")"
  _wi="${_w%%\|*}" _why="${_w#*\|}"
  # No verdict (an awk that refused the program) or a row that is not one chain: nothing is written.
  _num "$_wi" || { rm -f "$D/meas.$$"; _out failed decide_failed save; return 1; }
  if [ "$_why" = current_failed ]; then _out failed "${_abort:-download_failed}" save; return 1; fi
  if [ "$_wi" = 0 ]; then _out kept "$_why" save; return 0; fi
  _wrow="$(sed -n "${_wi}p" "$D/plan.$$")"
  _wc="${_wrow%%\|*}" _wq="${_wrow#*\|}"
  _name "$_wc" && { [ -z "$_wq" ] || _name "$_wq"; } || { _out failed decide_failed save; return 1; }
  # Smart's dimensions go to win_<kind>; a queue kept from an earlier Smart win stays with a ramp-only winner.
  _prev_w="$(head -n 1 "$D/win_$KIND" 2>/dev/null)" _sc="" _sq=""
  if _smart; then
    _auto net_congestion "$KIND" && _sc="$_wc"
    _auto net_qdisc "$KIND" && { _sq="$_wq"; [ -z "$_wq" ] && case "$_prev_w" in *"|$Q0") _sq="$Q0" ;; esac; }
  fi
  set --
  [ "$_wc" != "$CC0" ] && [ -z "$_sc" ] && set -- "$@" "net_congestion_$KIND" "$_wc"
  [ -n "$_wq" ] && [ -z "$_sq" ] && set -- "$@" "net_qdisc_$KIND" "$_wq"
  _prev_c="$(_cfg "net_congestion_$KIND")" _prev_q="$(_cfg "net_qdisc_$KIND")"
  _ORIG_NEW=0
  _orig_keep
  [ -n "$_sc$_sq" ] && _win_put "$KIND" "$_sc|$_sq"
  if [ "$#" -gt 0 ] && ! _write "$@"; then _win_put "$KIND" "$_prev_w"; _out failed config_refused save; return 1; fi
  _apply
  _lc="$(_cc_eff "$DEV")" _lq="$(_q_live "$DEV")"
  if [ "$_lc" != "$_wc" ] || { [ -n "$_wq" ] && [ "$_lq" != "$_wq" ]; }; then
    _win_put "$KIND" "$_prev_w"
    _write "net_congestion_$KIND" "${_prev_c:-auto}" "net_qdisc_$KIND" "${_prev_q:-auto}"
    _apply
    [ "$_ORIG_NEW" = 1 ] && rm -f "$D/orig.conf"
    _out failed apply_mismatch save; return 1
  fi
  case "$(_cfg "net_congestion_$KIND")" in ''|auto) [ -n "$_sc" ] && _watch ;; *) _watch ;; esac
  _out applied clear_winner save
}

cmd_revert() {
  _lock || { echo 'nt|result|busy|busy|none'; return 1; }
  trap '_unlock' EXIT
  KIND=none
  [ -s "$D/orig.conf" ] || { _out kept nothing_to_revert; return 0; }
  set --
  for _ok in net_congestion_wifi net_qdisc_wifi net_congestion_mobile net_qdisc_mobile; do
    _ov="$(sed -n "s/^$_ok=//p" "$D/orig.conf" | head -n 1)"
    _name "$_ov" && set -- "$@" "$_ok" "$_ov"
  done
  [ "$#" -gt 0 ] && { _write "$@" || { _out failed config_refused; return 1; }; }
  rm -f "$D/win_wifi" "$D/win_mobile" 2>/dev/null
  _apply
  # The live values the first tune found, where the settings alone do not bring them back: "auto"
  # leaves a queue on the link and the system-wide ramp as they are.
  for _k in wifi mobile; do
    _lv="$(sed -n "s/^live_q_$_k=//p" "$D/orig.conf" | head -n 1)"
    _ld="${_lv%%:*}" _lq="${_lv#*:}"
    [ -n "$_ld" ] && [ -e "$NET/$_ld" ] && [ -n "$TC" ] || continue
    case "$(_cfg "net_qdisc_$_k")" in ''|auto) : ;; *) continue ;; esac
    _q_restorable "$_lq" && [ "$(_q_live "$_ld")" != "$_lq" ] && _q_back "$_ld" "$_lq"
  done
  _lcc="$(sed -n 's/^live_cc=//p' "$D/orig.conf" | head -n 1)"
  case "$(_cfg net_congestion)" in ''|auto) _name "$_lcc" && [ "$(_cc_live)" != "$_lcc" ] && _cc_set "$_lcc" ;; esac
  rm -f "$D/orig.conf" 2>/dev/null
  for _k in wifi mobile; do
    [ -s "$D/last_$_k" ] && sed -i '1s/^\(r|[^|]*\)|[^|]*|[^|]*|/\1|reverted|reverted|/' "$D/last_$_k" 2>/dev/null
  done
  _out reverted reverted
}

case "${1:-}" in
  candidates) cmd_candidates ;;
  run) shift; cmd_run "$@" ;;
  status) _status ;;
  revert) cmd_revert ;;
  *) echo 'usage: asb_net_tune.sh candidates | run [--allow-mobile] | status | revert' >&2; exit 2 ;;
esac
