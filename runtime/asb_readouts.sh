#!/system/bin/sh
# Plan stage 4 (E2, N1, N6, B3): read-only cards and measurements. Nothing here writes a
# setting, a property or a kernel node; every command only reads, and the line check (N1)
# is the one network use, started only from its WebUI button.
#   probe-refresh | refresh-status | refresh-tick       time per refresh rate (E2)
#   probe-line    | line-run [mobile] | line-status    line check before/after (N1)
#   probe-conn    | conn-status                         connection passport (N6)
#   probe-batt    | batt-status | batt-tick             battery passport (B3)
#   evidence                                            line checks and refresh days (X2)
#   line-pick                                           N2: best measured variant on this network
#   probe-mem | mem-status                              S4: apps kept in memory right now
#   stage5                                              K4, K7, I3, E1, E6: what the phone has
#   audio-path                                          A1: outputs playing now and their effects
case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_RO_CONF:-$MODDIR/config/governor.conf}"
RO="${ASB_RO_DIR:-/data/adb/asb/readouts}"
PS="${ASB_RO_PS:-/sys/class/power_supply/battery}"
NET="${ASB_RO_NET:-/sys/class/net}"
PROC_ROOT="${ASB_RO_PROC:-/proc}"
SYS_ROOT="${ASB_RO_SYS:-/sys}"
DEV_ROOT="${ASB_RO_DEV:-/dev}"
LC_HOST="${ASB_RO_LC_HOST:-speed.cloudflare.com}"
LC_BYTES="${ASB_RO_LC_BYTES:-25000000}"
LC_SECS="${ASB_RO_LC_SECS:-10}"
HOT_TENTHS="${ASB_RO_HOT:-400}"
HIGH_PCT="${ASB_RO_HIGH:-90}"

_cfg() {
  awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" { v=$2; sub(/#.*/, "", v); gsub(/[[:space:]\r]/, "", v); print v; exit }' "$CONF" 2>/dev/null
}
_now() { case "${ASB_RO_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_RO_NOW" ;; esac; }
_day() { case "${ASB_RO_DAY:-}" in ''|*[!0-9]*) date +%Y%m%d 2>/dev/null ;; *) echo "$ASB_RO_DAY" ;; esac; }
_boot() { if [ -n "${ASB_RO_BOOTID:-}" ]; then echo "$ASB_RO_BOOTID"; else tr -cd 'a-f0-9' < "$PROC_ROOT/sys/kernel/random/boot_id" 2>/dev/null; fi; }
_up() { awk '{ printf "%d\n", $1 }' "$PROC_ROOT/uptime" 2>/dev/null; }
_read() { head -n 1 "$1" 2>/dev/null | tr -d ' \r\n'; }
_num() { case "$1" in ''|*[!0-9-]*) return 1 ;; esac; return 0; }
_keep() { tail -n "$2" "$1" > "$1.tmp" 2>/dev/null && mv -f "$1.tmp" "$1" 2>/dev/null; }
_put() { mkdir -p "$RO" 2>/dev/null; printf '%s\n' "$2" > "$RO/$1.tmp" 2>/dev/null && mv -f "$RO/$1.tmp" "$RO/$1" 2>/dev/null; }

# --- E2: SurfaceFlinger's own running time per refresh rate, kept since boot. The block holds
# a "ScreenOff : N ms" line and one "<rate> Hz|fps : N ms" line per rate; only a contiguous run
# of such lines that includes ScreenOff is taken, so no other number in the dump is read.
_rr_parse() {
  awk '
    function flush() { if (have_off && !done) { for (r in t) print r, t[r]; print "off", off; done = 1 } delete t; off = 0; have_off = 0; inrun = 0 }
    /[Ss]creen[ _]?[Oo]ff[[:space:]]*:[[:space:]]*[0-9]+[[:space:]]*ms/ { v = $0; sub(/.*:[[:space:]]*/, "", v); off += v + 0; have_off = 1; inrun = 1; next }
    /^[[:space:]]*[0-9]+(\.[0-9]+)?[[:space:]]*(fps|Hz)[^:]*:[[:space:]]*[0-9]+[[:space:]]*ms/ {
      h = $0; sub(/^[[:space:]]*/, "", h); v = $0; sub(/.*:[[:space:]]*/, "", v)
      t[int(h + 0.5)] += v + 0; inrun = 1; next }
    { if (inrun) flush() }
    END { flush(); if (!done) exit 1 }'
}
_rr_now() {
  if [ -n "${ASB_RO_SF_DUMP:-}" ]; then _rr_parse < "$ASB_RO_SF_DUMP"; return; fi
  dumpsys SurfaceFlinger --vsync 2>/dev/null | _rr_parse && return 0
  dumpsys SurfaceFlinger 2>/dev/null | _rr_parse
}
_rr_sub() {
  awk 'FILENAME == ARGV[1] { b[$1] = $2; next } $1 != "off" { d = $2 - (($1 in b) ? b[$1] : 0); if (d < 0) d = 0; printf "%s%s:%d", s, $1, d; s = "," } END { print "" }' "$1" "$2"
}
_rr_tick() {
  _t="$(_now)" _d="$(_day)" _b="$(_boot)"
  _bd="" _bt=0 _bb="" _bf="" _bs="" _bp=0
  [ -r "$RO/rr.head" ] && IFS='|' read -r _bd _bt _bb _bf _bs _bp < "$RO/rr.head" 2>/dev/null
  if [ "${1:-}" != force ]; then
    [ "$_bd" = "$_d" ] && [ "$_bb" = "$_b" ] && [ -r "$RO/rr.base" ] && return 0
    [ "$(cat "$RO/rr.fail" 2>/dev/null)" = "$_d|$_b" ] && return 1
  fi
  _cur="$RO/rr.cur.$$"
  mkdir -p "$RO" 2>/dev/null
  _rr_now > "$_cur" 2>/dev/null || { rm -f "$_cur"; _put rr.fail "$_d|$_b"; return 1; }
  _f="$(_cfg ltpo_force)" _s="$(_cfg ltpo_idle_speed)"
  if [ "$_bb" != "$_b" ] || [ ! -r "$RO/rr.base" ]; then
    _u="$(_up)"; _num "$_u" || _u=0
    printf '' > "$RO/rr.base.tmp" 2>/dev/null && mv -f "$RO/rr.base.tmp" "$RO/rr.base" 2>/dev/null
    _put rr.head "$_d|$((_t - _u))|$_b|$_f|$_s|1"
  elif [ "$_bd" != "$_d" ]; then
    _mx=0; { [ "$_bf" != "$_f" ] || [ "$_bs" != "$_s" ]; } && _mx=1
    printf '%s|%s|%s|%s|%s|%s\n' "$_bd" "$_bf" "$_bs" "$_mx" "${_bp:-0}" "$(_rr_sub "$RO/rr.base" "$_cur")" >> "$RO/rr.days" 2>/dev/null
    _keep "$RO/rr.days" 28
    cp -f "$_cur" "$RO/rr.base" 2>/dev/null
    _put rr.head "$_d|$_t|$_b|$_f|$_s|0"
  fi
  mv -f "$_cur" "$RO/rr.last" 2>/dev/null
  return 0
}
_rr_days() { [ -r "$RO/rr.days" ] && sed 's/^/rrday|/' "$RO/rr.days" 2>/dev/null; return 0; }
_rr_status() {
  _rr_tick force || { echo 'rr|absent|no_refresh_stats'; return 1; }
  IFS='|' read -r _bd _bt _bb _bf _bs _bp < "$RO/rr.head" 2>/dev/null
  echo "rr|since|${_bt:-0}|${_bp:-0}"
  awk 'FILENAME == ARGV[1] { b[$1] = $2; next } { d = $2 - (($1 in b) ? b[$1] : 0); if (d < 0) d = 0; print ($1 == "off" ? "rr|off|" : "rr|hz|" $1 "|") d }' \
    "$RO/rr.base" "$RO/rr.last" 2>/dev/null
  _rr_days
}

# --- N1: one short line check, started by the user. Idle latency (ping), latency while a
# download runs, and the download rate. The record keeps the link type and the ASB transport
# settings of that link at that moment; the network's name is never written.
# Android's own ip(8): the root manager's BusyBox applet names no route tables.
_ip() { if [ -x /system/bin/ip ]; then /system/bin/ip "$@"; else ip "$@"; fi; }
# With a VPN on, the route names the tunnel and not the network it runs over (the same text in
# asb_private_dns.sh and asb_readouts.sh). netd's rule for unmarked local traffic with no uid
# range names the system default network; without such a rule the default routes decide, and
# when both links have one the answer is "none": nothing is filed or set for a guessed link.
_under_vpn() {
  case "$(_ip rule show 2>/dev/null | awk '/fwmark 0x0\/0xffff iif lo .*lookup / && !/uidrange/ { sub(/.* lookup /, ""); print $1; exit }')" in
    wlan*|swlan*) echo wifi; return ;;
    rmnet*|ccmni*|v4-rmnet*|v4-ccmni*) echo mobile; return ;;
  esac
  _ip route show table all 2>/dev/null | awk '/^default/ && / dev s?wlan/ { w = 1 } /^default/ && / dev (v4-)?(rmnet|ccmni)/ { m = 1 }
    END { print (w && !m) ? "wifi" : (m && !w) ? "mobile" : "none" }'
}
_transport() {
  if [ -n "${ASB_RO_TRANSPORT:-}" ]; then echo "$ASB_RO_TRANSPORT"; return; fi
  _dev="$(_ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n 1)"
  [ -n "$_dev" ] || { echo none; return; }
  if [ -d "$NET/$_dev/wireless" ] || [ -d "$NET/$_dev/phy80211" ]; then echo wifi; return; fi
  case "$_dev" in wlan*|swlan*) echo wifi ;; lo|dummy*) echo none ;; tun*|tap*|wg*|ppp*|ipsec*|vgate*) _under_vpn ;; *) echo mobile ;; esac
}
_lc_client() {
  if [ -n "${ASB_RO_CLIENT:-}" ]; then echo "$ASB_RO_CLIENT"; return 0; fi
  if command -v curl >/dev/null 2>&1; then echo "curl -s -o -"; return 0; fi
  for _bb in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /data/adb/ap/bin/busybox; do
    [ -x "$_bb" ] && "$_bb" wget --help >/dev/null 2>&1 && { echo "$_bb wget -q -O -"; return 0; }
  done
  command -v wget >/dev/null 2>&1 && { echo "wget -q -O -"; return 0; }
  return 1
}
_lc_ping() {
  ${ASB_RO_PING:-ping} -c "$1" -i "$2" -W 2 "$LC_HOST" 2>/dev/null \
    | sed -n 's|.*= *[0-9.]*/\([0-9.]*\)/.*|\1|p' | head -n 1 | awk '{ if ($1 > 0) printf "%d\n", $1 + 0.5 }'
}
_lc_keys() {
  case "$1" in wifi) echo "net_congestion_wifi net_qdisc_wifi" ;; mobile) echo "net_congestion_mobile net_qdisc_mobile" ;; *) echo "net_congestion net_qdisc" ;; esac
}
# N2: a number that tells two networks apart: the cksum of the Wi-Fi name or of the mobile
# operator code. The name itself is never written; the number stays on the phone (line.tsv)
# and is not printed by asbdiag.
_netid() {
  if [ -n "${ASB_RO_NETID:-}" ]; then echo "$ASB_RO_NETID"; return; fi
  case "$1" in
    wifi) _ni="$(_wifi_dump | sed -n 's/.*connected to "\(.*\)".*/\1/p; s/^[[:space:]]*SSID: "\(.*\)".*/\1/p' | head -n 1)" ;;
    mobile) _ni="$(getprop gsm.operator.numeric 2>/dev/null | cut -d, -f1)" ;;
    *) _ni="" ;;
  esac
  [ -n "$_ni" ] || { echo -; return; }
  printf '%s' "$_ni" | cksum | awk '{print $1}'
}
_lc_run() {
  _t="$(_transport)"
  [ "$_t" = none ] && { echo 'line|result|no_network'; return 1; }
  [ "$_t" = mobile ] && [ "${1:-}" != mobile ] && { echo 'line|result|needs_confirm'; return 1; }
  _cl="$(_lc_client)" || { echo 'line|result|no_http_client'; return 1; }
  command -v "${ASB_RO_PING:-ping}" >/dev/null 2>&1 || { echo 'line|result|no_ping'; return 1; }
  mkdir -p "$RO" 2>/dev/null
  mkdir "$RO/line.lock" 2>/dev/null || { echo 'line|result|busy'; return 1; }
  trap 'rm -rf "$RO/line.lock" "$RO/line.bytes.$$"' EXIT HUP INT TERM
  _idle="$(_lc_ping 5 0.2)"
  _to=""; command -v timeout >/dev/null 2>&1 && _to="timeout $LC_SECS"
  _c0="$(awk '{ printf "%d\n", $1 * 100 }' "$PROC_ROOT/uptime" 2>/dev/null)"
  ( $_to $_cl "https://$LC_HOST/__down?bytes=$LC_BYTES" 2>/dev/null | wc -c > "$RO/line.bytes.$$" ) &
  _job=$!
  sleep 1
  _load="$(_lc_ping 8 0.5)"
  wait "$_job" 2>/dev/null
  _c1="$(awk '{ printf "%d\n", $1 * 100 }' "$PROC_ROOT/uptime" 2>/dev/null)"
  _by="$(tr -cd '0-9' < "$RO/line.bytes.$$" 2>/dev/null)"
  _kb=""
  if _num "$_by" && [ "$_by" -ge 100000 ] && _num "$_c0" && _num "$_c1" && [ "$_c1" -gt "$_c0" ]; then
    _kb="$(awk -v b="$_by" -v c="$((_c1 - _c0))" 'BEGIN { printf "%d\n", b * 8 / 1000 / (c / 100) }')"
  fi
  set -- $(_lc_keys "$_t")
  _rec="$(_now)|$_t|${_idle:--}|${_load:--}|${_kb:--}|$(_cfg "$1")|$(_cfg "$2")|$(_read "$PROC_ROOT/sys/net/ipv4/tcp_congestion_control")"
  printf '%s|%s\n' "$_rec" "$(_netid "$_t")" >> "$RO/line.tsv" 2>/dev/null
  _keep "$RO/line.tsv" 40
  _lc_pick >/dev/null 2>&1
  if [ -z "$_kb" ] && [ -z "$_idle" ]; then echo "line|result|unreachable|$_rec"; return 1; fi
  [ -n "$_kb" ] || { echo "line|result|download_failed|$_rec"; return 1; }
  echo "line|result|ok|$_rec"
}
_lc_status() {
  _t="$(_transport)"
  set -- $(_lc_keys "$_t")
  echo "line|now|$_t|$(_cfg "$1")|$(_cfg "$2")"
  # The network number is replaced by "1" for this network and "0" for another one, so the
  # WebUI can tell them apart without seeing the number.
  _id="$(_netid "$_t")"
  [ -r "$RO/line.tsv" ] && awk -F'|' -v id="$_id" 'BEGIN { OFS = "|" } { if (NF >= 9) $9 = ($9 == id && id != "-") ? 1 : 0; print "line", "rec", $0 }' "$RO/line.tsv" 2>/dev/null
  [ -r "$RO/net_pick" ] && grep "^$_t|" "$RO/net_pick" 2>/dev/null | cut -d'|' -f1,3- | sed 's/^/line|pick|/'
  return 0
}
# N2: for the link in use and its network, the variant (algorithm and queue) with the best
# median latency under load, from line checks on this network only: two variants with at least
# two checks each, and the winner ahead by 15 % on latency under load or on speed with no loss
# on the other. Written to net_pick as kind|netid|cc|q; asb_net_apply.sh reads it while
# net_per_network=1. Not enough checks: the row of that link is removed, the settings rule.
_lc_pick() {
  _t="$(_transport)"
  case "$_t" in wifi|mobile) : ;; *) echo 'pick|none|no_link'; return 0 ;; esac
  _id="$(_netid "$_t")"
  _best=""
  if [ "$_id" != - ] && [ -r "$RO/line.tsv" ]; then
    _best="$(awk -F'|' -v t="$_t" -v id="$_id" '
      function med(s,   a, n, i, j, x) { n = split(s, a, " "); for (i = 2; i <= n; i++) { x = a[i]; for (j = i - 1; j >= 1 && a[j] + 0 > x + 0; j--) a[j + 1] = a[j]; a[j + 1] = x } return n ? a[int((n + 1) / 2)] : 0 }
      $2 == t && $9 == id && $5 + 0 > 0 && $4 + 0 > 0 { v = $6 "|" $7; n[v]++; L[v] = L[v] " " $4; K[v] = K[v] " " $5 }
      END {
        for (v in n) if (n[v] >= 2) { c++; ml[v] = med(L[v]); mk[v] = med(K[v]) }
        if (c < 2) exit
        for (v in ml) { win = 1
          for (w in ml) if (w != v) {
            better = (ml[v] <= ml[w] * 0.85 && mk[v] >= mk[w] * 0.85) || (mk[v] >= mk[w] * 1.15 && ml[v] <= ml[w] * 1.15)
            if (!better) win = 0 }
          if (win) { print v; exit } }
      }' "$RO/line.tsv" 2>/dev/null)"
  fi
  mkdir -p "$RO" 2>/dev/null
  { grep -v "^$_t|" "$RO/net_pick" 2>/dev/null; [ -n "$_best" ] && printf '%s|%s|%s\n' "$_t" "$_id" "$_best"; } > "$RO/net_pick.tmp" 2>/dev/null
  mv -f "$RO/net_pick.tmp" "$RO/net_pick" 2>/dev/null
  [ -n "$_best" ] && echo "pick|$_t|$_best" || echo "pick|none|$_t"
}

# --- N6: what the current link is, from one Wi-Fi status call and one telephony dump. Fields
# the firmware does not print are left out.
_wifi_dump() { if [ -n "${ASB_RO_WIFI:-}" ]; then cat "$ASB_RO_WIFI" 2>/dev/null; else cmd wifi status 2>/dev/null; fi; }
_tel_dump() { if [ -n "${ASB_RO_TEL:-}" ]; then cat "$ASB_RO_TEL" 2>/dev/null; else dumpsys telephony.registry 2>/dev/null; fi; }
_cp_wifi() {
  _wifi_dump | awk '
    /WifiInfo:|mWifiInfo/ && !done { done = 1; l = $0
      if (!match(l, /Frequency: *[0-9]+ *MHz/)) exit
      v = substr(l, RSTART, RLENGTH); gsub(/[^0-9]/, "", v); print "cp|wifi_freq|" v
      if (match(l, /Wi-Fi standard: *[0-9A-Za-z]+/)) { v = substr(l, RSTART, RLENGTH); sub(/.*: */, "", v); print "cp|wifi_std|" v }
      if (match(l, /RSSI: *-[0-9]+/)) { v = substr(l, RSTART, RLENGTH); sub(/.*: */, "", v); if (v + 0 > -127) print "cp|wifi_rssi|" v }
      if (match(l, /Tx Link speed: *[0-9]+ *Mbps/)) { v = substr(l, RSTART, RLENGTH); gsub(/[^0-9]/, "", v); if (v + 0 > 0) print "cp|wifi_tx|" v }
      if (match(l, /Rx Link speed: *[0-9]+ *Mbps/)) { v = substr(l, RSTART, RLENGTH); gsub(/[^0-9]/, "", v); if (v + 0 > 0) print "cp|wifi_rx|" v }
      if (match(l, /[Cc]hannel [Ww]idth[=: ]*[0-9]+ *MHz/)) { v = substr(l, RSTART, RLENGTH); gsub(/[^0-9]/, "", v); print "cp|wifi_width|" v } }'
}
_cp_cell() {
  _tel_dump | awk '
    function num(s, k,   v) { if (!match(s, k "[ =]*-?[0-9]+")) return ""; v = substr(s, RSTART, RLENGTH); sub(/.*[ =]/, "", v); if (v + 0 >= 2147483647 || v + 0 <= -2147483647 || v == "") return ""; return v }
    /Phone Id=/ { p = $0; sub(/.*Phone Id=/, "", p); sub(/[^0-9].*/, "", p) }
    /mServiceState=/ && !(p in reg) {
      n = split($0, a, "NetworkRegistrationInfo\\{")
      for (i = 2; i <= n; i++) if (a[i] ~ /domain=PS/ && a[i] ~ /transportType=WWAN/ && a[i] ~ /registrationState=(HOME|ROAMING)/) {
        reg[p] = 1; c = a[i]
        r = ""; if (match(c, /accessNetworkTechnology=[A-Z_0-9]+/)) { r = substr(c, RSTART, RLENGTH); sub(/.*=/, "", r) }
        if (c ~ /nrState=CONNECTED/ && r == "LTE") r = "LTE+NR"
        b = ""; if (match(c, /mBands *= *\[[0-9, ]*\]/)) { b = substr(c, RSTART, RLENGTH); gsub(/[^0-9,]/, "", b) }
        rat[p] = r; band[p] = b; if (first == "") first = p; break } }
    /mSignalStrength=/ && !(p in sig) { sig[p] = $0 }
    END {
      if (first == "") exit
      s = sig[first]; print "cp|cell_rat|" rat[first]
      if (band[first] != "") print "cp|cell_band|" ((rat[first] ~ /^NR/) ? "n" : "B") band[first]
      nr = s; if (match(s, /CellSignalStrengthNr:[^}]*/)) nr = substr(s, RSTART, RLENGTH); else nr = ""
      lte = ""; if (match(s, /CellSignalStrengthLte:[^,}]*/)) lte = substr(s, RSTART, RLENGTH)
      if (rat[first] ~ /^NR/ && nr != "") { v = num(nr, "ssRsrp"); if (v != "") print "cp|cell_rsrp|" v; v = num(nr, "ssRsrq"); if (v != "") print "cp|cell_rsrq|" v; v = num(nr, "ssSinr"); if (v != "") print "cp|cell_sinr|" v; v = num(nr, "level"); if (v != "") print "cp|cell_level|" v }
      else if (lte != "") { v = num(lte, "rsrp"); if (v != "") print "cp|cell_rsrp|" v; v = num(lte, "rsrq"); if (v != "") print "cp|cell_rsrq|" v; v = num(lte, "rssnr"); if (v != "") print "cp|cell_sinr|" v; v = num(lte, "level"); if (v != "") print "cp|cell_level|" v }
    }'
}
_cp_status() {
  echo "cp|transport|$(_transport)"
  _w="$(_cp_wifi)"
  if [ -n "$_w" ]; then printf '%s\n' "$_w"
  elif [ -r "$PROC_ROOT/net/wireless" ]; then
    _r="$(awk 'NR>2 && $1 ~ /^wlan/ {gsub(/\./,"",$4); print $4; exit}' "$PROC_ROOT/net/wireless" 2>/dev/null)"
    case "$_r" in -[0-9]*) echo "cp|wifi_rssi|$_r" ;; esac
  fi
  _cp_cell
  return 0
}

# --- B3: wear, a weekly capacity record, and two counters kept by the five-minute pass: time
# at 40 C or more and time at 90 % or more. A stretch counts when both of its ends were in
# that state and it is short enough to trust (15 min for heat, 12 h for charge level).
_bp_status() {
  for _k in cycle_count charge_full charge_full_design capacity temp; do
    _v="$(_read "$PS/$_k")"; _num "$_v" && echo "bp|$_k|$_v"
  done
  [ -r "$RO/bp.hist" ] && sed 's/^/bp|hist|/' "$RO/bp.hist" 2>/dev/null
  [ -r "$RO/bp.cnt" ] && { read -r _hs _gs _since _x < "$RO/bp.cnt"; echo "bp|counters|${_hs:-0}|${_gs:-0}|${_since:-0}"; }
  return 0
}
_bp_tick() {
  _t="$(_now)"; _c="$(_read "$PS/capacity")"; _tp="$(_read "$PS/temp")"
  _num "$_c" && _num "$_tp" || return 0
  mkdir -p "$RO" 2>/dev/null
  _hs=0 _gs=0 _since="$_t" _pt="" _pc="" _ptp=""
  [ -r "$RO/bp.cnt" ] && read -r _hs _gs _since _pt _pc _ptp < "$RO/bp.cnt"
  if _num "$_pt" && _num "$_pc" && _num "$_ptp" && [ "$_t" -gt "$_pt" ]; then
    _d=$((_t - _pt))
    [ "$_d" -le 900 ] && [ "$_tp" -ge "$HOT_TENTHS" ] && [ "$_ptp" -ge "$HOT_TENTHS" ] && _hs=$((_hs + _d))
    [ "$_d" -le 43200 ] && [ "$_c" -ge "$HIGH_PCT" ] && [ "$_pc" -ge "$HIGH_PCT" ] && _gs=$((_gs + _d))
  fi
  _put bp.cnt "$_hs $_gs ${_since:-$_t} $_t $_c $_tp"
  _f="$(_read "$PS/charge_full")"
  _num "$_f" && [ "$_f" -gt 0 ] || return 0
  _l="$(tail -n 1 "$RO/bp.hist" 2>/dev/null | cut -d'|' -f1)"
  if ! _num "$_l" || [ $((_t - _l)) -ge 604800 ]; then
    printf '%s|%s|%s\n' "$_t" "$_f" "$(_read "$PS/cycle_count")" >> "$RO/bp.hist" 2>/dev/null
    _keep "$RO/bp.hist" 104
  fi
  return 0
}

# --- S4: how many apps Android keeps in memory now, from the activity manager's LRU list, and
# the memory the kernel calls available. Read-only; nothing is cleared or killed.
_lru() { if [ -n "${ASB_RO_LRU:-}" ]; then cat "$ASB_RO_LRU" 2>/dev/null; else dumpsys activity lru 2>/dev/null; fi; }
_mem_status() {
  _lru | awk '
    /^[[:space:]]*#[0-9]+:/ { n++; if ($0 ~ /cch/) c++ }
    END { printf "mem|apps|%d|%d\n", n, c }'
  awk '/^MemAvailable:/ { printf "mem|avail|%d\n", $2 / 1024 } /^MemTotal:/ { printf "mem|total|%d\n", $2 / 1024 }
       /^SwapTotal:/ { st = $2 } /^SwapFree:/ { printf "mem|swap|%d\n", (st - $2) / 1024 }' "$PROC_ROOT/meminfo" 2>/dev/null
  return 0
}

# --- Stage 5 probes that stay probes: what the phone has for K4, K7, I3, E1 and E6. File and
# node names only, no content; asbdiag section 8b2 prints this, and no WebUI control exists
# for them (see docs/README.advanced.md, plan stage 5).
ODM_ROOT="${ASB_RO_ODM:-/odm}"
VENDOR_ROOT="${ASB_RO_VENDOR:-/vendor}"

_touch_entry_name() {
  # grep validates lines; reject embedded newlines before treating a name as one line.
  case "$1" in *'
'*) return 1 ;; esac
  printf '%s\n' "$1" | LC_ALL=C grep -Eq '^[A-Za-z0-9_.:-]{1,48}$'
}

# Owner log 30.12: this readout took 41 of asbdiag's 134 s - two or three processes for every bus
# driver, sysfs class, init file and vendor binary. The names of one directory go through one filter.
_touch_pick() { ls "$1" 2>/dev/null | LC_ALL=C grep -E '^[A-Za-z0-9_.:-]{1,48}$' | grep -iE "$2"; }

_touch_attr_name() {
  case "$1" in
    uevent|driver|subsystem|power|modalias|of_node|supplier:*|consumer:*|firmware_node|waiting_for_supplier|driver_override) return 1 ;;
  esac
  _touch_entry_name "$1"
}

_touch_device_attrs() (
  _count=0
  for _entry in "$1"/*; do
    [ -e "$_entry" ] || continue
    _name="${_entry##*/}"
    _touch_attr_name "$_name" || continue
    printf '%s\n' "$_name"
    _count=$((_count + 1))
    [ "$_count" -lt 24 ] || return 0
    case "$_name" in touch*|tp_*|oplus_*) ;; *) continue ;; esac
    [ -d "$_entry" ] || continue
    for _child in "$_entry"/*; do
      [ -e "$_child" ] || continue
      _child_name="${_child##*/}"
      _touch_attr_name "$_child_name" || continue
      printf '%s/%s\n' "$_name" "$_child_name"
      _count=$((_count + 1))
      [ "$_count" -lt 24 ] || return 0
    done
  done
)

_touch_bus_drivers() (
  for _bus in spi i2c platform; do
    for _driver_name in $(_touch_pick "$SYS_ROOT/bus/$_bus/drivers" "$1"); do
      [ -d "$SYS_ROOT/bus/$_bus/drivers/$_driver_name" ] || continue
      printf '%s/%s\n' "$_bus" "$_driver_name"
    done
  done
)

_touch_bus_bindings() (
  _count=0
  while IFS=/ read -r _bus _driver; do
    [ -n "$_driver" ] || continue
    for _device in "$SYS_ROOT/bus/$_bus/drivers/$_driver/"*; do
      [ -L "$_device" ] && [ -d "$_device" ] || continue
      _name="${_device##*/}"
      case "$_name" in bind|unbind|uevent|module) continue ;; esac
      if [ "$1" = drivers ]; then
        # A binding alias can contain punctuation we must omit. The driver name is safe.
        printf '%s/%s\n' "$_bus" "$_driver"
        _count=$((_count + 1))
        break
      fi
      _touch_entry_name "$_name" || continue
      _attrs="$(_touch_device_attrs "$_device" | tr '\n' ',' | sed 's/,$//')"
      printf '%s/%s/%s:%s;' "$_bus" "$_driver" "$_name" "${_attrs:-none}"
      _count=$((_count + 1))
      [ "$_count" -lt 8 ] || return 0
    done
    [ "$_count" -lt 8 ] || return 0
  done
)

_touch_named_interfaces() (
  _count=0
  for _root in class kernel devices/virtual; do
    for _name in $(_touch_pick "$SYS_ROOT/$_root" "$1"); do
      _interface="$SYS_ROOT/$_root/$_name"
      [ -d "$_interface" ] || continue
      _attrs="$(_touch_device_attrs "$_interface" | tr '\n' ',' | sed 's/,$//')"
      printf '%s/%s:%s;' "$_root" "$_name" "${_attrs:-none}"
      _count=$((_count + 1))
      [ "$_count" -lt 6 ] || return 0
    done
  done
)

_touch_tree_names() (
  # E6f: entry names of one device directory and one level into its real subdirectories
  # (vendor groups such as sysfs/ or dynamic_config/). Symlinked dirs lead to other devices.
  _count=0
  for _entry in "$1"/*; do
    [ -e "$_entry" ] || continue
    _name="${_entry##*/}"
    _touch_attr_name "$_name" || continue
    printf '%s\n' "$_name"
    _count=$((_count + 1))
    [ "$_count" -lt 40 ] || return 0
    [ -d "$_entry" ] || continue
    # test51 (OnePlus 15): "sysfs" came back with nothing under it. Say why a group shows no
    # names: a link to another device, a directory this shell may not list, or an empty one.
    if [ -L "$_entry" ]; then _why='~link'
    elif [ ! -r "$_entry" ] || [ ! -x "$_entry" ]; then _why='~denied'
    else _why='~empty'; fi
    if [ "$_why" = '~empty' ]; then
      for _child in "$_entry"/*; do
        [ -e "$_child" ] || continue
        _child_name="${_child##*/}"
        _touch_attr_name "$_child_name" || continue
        _why=""
        printf '%s/%s\n' "$_name" "$_child_name"
        _count=$((_count + 1))
        [ "$_count" -lt 40 ] || return 0
      done
    fi
    [ -n "$_why" ] || continue
    printf '%s/%s\n' "$_name" "$_why"
    _count=$((_count + 1))
    [ "$_count" -lt 40 ] || return 0
  done
)

_touch_interface_children() (
  # E6f: E6e found class/<iface>:tcm0 on OnePlus 15. List what each child device holds,
  # once per real directory (class/ entries link to devices/virtual/).
  _count=0; _seen=" "
  for _root in class kernel devices/virtual; do
    for _name in $(_touch_pick "$SYS_ROOT/$_root" "$1"); do
      _interface="$SYS_ROOT/$_root/$_name"
      [ -d "$_interface" ] || continue
      for _child in "$_interface"/*; do
        [ -d "$_child" ] || continue
        _child_name="${_child##*/}"
        _touch_attr_name "$_child_name" || continue
        _real="$(cd "$_child" 2>/dev/null && pwd -P)" || continue
        case "$_seen" in *" $_real "*) continue ;; esac
        _seen="$_seen$_real "
        _attrs="$(_touch_tree_names "$_child" | tr '\n' ',' | sed 's/,$//')"
        printf '%s/%s:%s;' "$_name" "$_child_name" "${_attrs:-none}"
        _count=$((_count + 1))
        [ "$_count" -lt 4 ] || return 0
      done
    done
  done
)

_touch_bound_aliases() (
  # E6f: E6d prints only bindings with safe names. Here every bound device counts; a name
  # with rejected characters is replaced by its position (dev0, dev1...).
  _count=0
  while IFS=/ read -r _bus _driver; do
    [ -n "$_driver" ] || continue
    _index=0
    for _device in "$SYS_ROOT/bus/$_bus/drivers/$_driver/"*; do
      [ -L "$_device" ] && [ -d "$_device" ] || continue
      _name="${_device##*/}"
      case "$_name" in bind|unbind|uevent|module) continue ;; esac
      _touch_entry_name "$_name" || _name="dev$_index"
      _index=$((_index + 1))
      _attrs="$(_touch_tree_names "$_device" | tr '\n' ',' | sed 's/,$//')"
      printf '%s/%s/%s:%s;' "$_bus" "$_driver" "$_name" "${_attrs:-none}"
      _count=$((_count + 1))
      [ "$_count" -lt 4 ] || return 0
    done
  done
)

_touch_generic_hal_names() (
  # Main VINTF manifests can declare a touch HAL without a touch-specific fragment.
  # Only match qualified names, and never query the service manager or a HAL.
  for _root in "$VENDOR_ROOT" "$ODM_ROOT"; do
    _manifest="$_root/etc/vintf/manifest.xml"
    [ -f "$_manifest" ] || continue
    head -c 65536 "$_manifest" 2>/dev/null | awk '
      BEGIN { RS = "<" }
      /^!--/ { comment = !index($0, "-->"); next }
      comment { if (index($0, "-->")) comment = 0; next }
      /^hal([[:space:]]|>)/ { hal = 1; name = ""; next }
      /^\/hal[[:space:]]*>/ { hal = 0 }
      hal && /^name>/ {
        name = substr($0, 6)
        sub(/^[[:space:]]+/, "", name)
        sub(/[[:space:]]+$/, "", name)
        next
      }
      hal && name != "" && /^\/name[[:space:]]*>/ { print name; hal = 0 }
      { name = "" }'
  done | LC_ALL=C grep -E '^[A-Za-z0-9_.:-]{1,48}$' |
    grep -iE '\.' | grep -iE 'touch|(^|[_.-])tp([_.-]|$)' |
    sort -u | head -n 8 | tr '\n' ',' | sed 's/,$//'
)

_touch_hal_manifests() (
  # VINTF fragments are static files. Avoid binder queries and bound the read.
  _count=0
  for _manifest in "$VENDOR_ROOT/etc/vintf/"*.xml "$VENDOR_ROOT/etc/vintf/manifest/"*.xml; do
    [ -f "$_manifest" ] || continue
    _name="${_manifest##*/}"
    _touch_entry_name "$_name" || continue
    printf '%s\n' "$_name" | grep -iqE 'touch|(^|[_.-])tp([_.-]|$)' || continue
    printf '%s\n' "$_manifest"
    _count=$((_count + 1))
    [ "$_count" -lt 8 ] || return 0
  done
)

_stage5() {
  # K4: camera processing files split per sensor or per video mode?
  _k4="$(ls "$ODM_ROOT/etc/camera" "$VENDOR_ROOT/etc/camera" 2>/dev/null | grep -v ':$' | sort -u)"
  _k4n="$(printf '%s\n' "$_k4" | grep -c .)"
  _k4s="$(printf '%s\n' "$_k4" | grep -ciE 'imx|ov[0-9]|s5k|jn1|hm[0-9]|gn[0-9]|lyt|sensor')"
  _k4v="$(printf '%s\n' "$_k4" | grep -ciE 'video|record|vid_')"
  echo "s5|K4|files=$_k4n|per_sensor_names=$_k4s|video_names=$_k4v"
  # K7: shutter sound, torch steps, third-party access to extra lenses.
  _k7a="$(getprop ro.camera.sound.forced 2>/dev/null)"; _k7a="${_k7a:-unset}"
  _k7t=none; for _f in /sys/class/leds/*torch*/max_brightness /sys/class/leds/*flash*/max_brightness; do [ -r "$_f" ] && { _k7t="$(_read "$_f")"; break; }; done
  _k7x="$(getprop vendor.camera.aux.packagelist 2>/dev/null)$(getprop persist.vendor.camera.privapp.list 2>/dev/null)"
  echo "s5|K7|shutter_forced=$_k7a|torch_max=$_k7t|aux_list=$([ -n "$_k7x" ] && echo set || echo unset)"
  # I3: where the system emoji and fonts live and whether a font config names them.
  _i3e="$(ls /system/fonts 2>/dev/null | grep -ci emoji)"
  _i3c=none; for _f in /system/etc/fonts.xml /system/etc/font_fallback.xml /product/etc/fonts_customization.xml; do [ -r "$_f" ] && { _i3c="${_f##*/}"; break; }; done
  _i3o="$(ls -d /system/fonts /my_product/fonts /product/fonts 2>/dev/null | tr '\n' ,)"
  echo "s5|I3|emoji_files=$_i3e|font_config=$_i3c|font_dirs=${_i3o:-none}"
  # E1: the governor names the foreground app in its state; the refresh rate keys ASB owns.
  _e1f="$(sed -n 's/^smart_pkg_status=//p' "${ASB_STATE_FILE:-/dev/.asb/state}" 2>/dev/null | head -n 1 | tr -cd 'a-z_')"
  echo "s5|E1|smart_pkg_status=${_e1f:-none}|owner=asb_ltpo_apply"
  # E6: touch report rate - only a standard input node would do; vendor touchpanel paths are
  # listed by name, never written. test44 (a request for a touch sampling switch): newer oplus
  # drivers use /proc/touchscreen (tp_report_rate) instead of /proc/touchpanel, so both trees'
  # entry NAMES are listed (no values, at most 24) to learn what each phone offers.
  _e6=none; for _f in /sys/devices/virtual/touch/touch_dev/report_rate "$PROC_ROOT/touchscreen/tp_report_rate" "$PROC_ROOT/touchpanel/game_switch_enable" "$PROC_ROOT/touchpanel/report_rate"; do [ -e "$_f" ] && { _e6="${_f#"$PROC_ROOT"}"; case "$_e6" in /sys/*) ;; *) _e6="/proc$_e6" ;; esac; break; }; done
  _e6l=""; for _d in touchscreen touchpanel touchpanel0 touchpanel1; do
    [ -d "$PROC_ROOT/$_d" ] || continue
    _e6n="$(ls "$PROC_ROOT/$_d" 2>/dev/null | grep -E '^[a-z0-9_]{1,40}$' | head -n 24 | tr '\n' ',')"
    _e6l="$_e6l$_d:${_e6n%,};"
  done
  echo "s5|E6|node=$_e6|standard=$(case "$_e6" in /proc/*|none) echo no ;; *) echo maybe ;; esac)|entries=${_e6l:-none}"
  # E6b (test45: the OnePlus 15 has neither tree - its touch chip is a separate one): where the
  # multi-touch input device lives - its name, its driver and the attribute NAMES of its device
  # (no values) - and which names under /proc, /sys/kernel and /dev speak of touch. Read only.
  _e6in=none; _e6dr=none; _e6at=none
  for _ev in "$SYS_ROOT"/class/input/event*; do
    _ab="$(cat "$_ev/device/capabilities/abs" 2>/dev/null)"; _ab="${_ab##* }"
    [ ${#_ab} -ge 14 ] || continue
    _hx="$(printf '%s' "$_ab" | cut -c$((${#_ab} - 13)))"
    case "$_hx" in 2|3|6|7|a|b|e|f) ;; *) continue ;; esac   # bit 53: ABS_MT_POSITION_X
    _e6in="$(head -c 64 "$_ev/device/name" 2>/dev/null | tr -cd 'A-Za-z0-9_.-')"; _e6in="${_e6in:-unnamed}"
    _dv="$_ev/device/device"
    _dl="$(readlink "$_dv/driver" 2>/dev/null)"; [ -n "$_dl" ] && _e6dr="$(printf '%s' "${_dl##*/}" | tr -cd 'A-Za-z0-9_.-')"
    _e6at="$(ls "$_dv" 2>/dev/null | grep -E '^[a-z0-9_]{1,40}$' | grep -vxE 'driver|subsystem|power|uevent|modalias|of_node|input|supplier.*|consumer.*|firmware_node|waiting_for_supplier|driver_override' | head -n 30 | tr '\n' ',')"
    _e6at="${_e6at%,}"; [ -n "$_e6at" ] || _e6at=none
    break
  done
  _e6g() { ls "$1" 2>/dev/null | grep -iE 'touch|^tp_|_tp$|^tp$|lingxi|^ts_|^tsp' | grep -E '^[A-Za-z0-9_.-]{1,40}$' | head -n 12 | tr '\n' ',' | sed 's/,$//'; }
  _e6p="$(_e6g "$PROC_ROOT")"; _e6k="$(_e6g "$SYS_ROOT/kernel")"; _e6d="$(_e6g "$DEV_ROOT")"
  echo "s5|E6b|input=$_e6in|driver=$_e6dr|attrs=$_e6at|proc=${_e6p:-none}|sys_kernel=${_e6k:-none}|dev=${_e6d:-none}"
  # E6c (test46, OnePlus 15: the input "touchpanel" has no parent with a driver - a virtual
  # device made by the vendor module): where it sits in sysfs, which loaded modules and bus
  # drivers speak of touch, and the entry names of a touch directory found under /proc. Names only.
  _e6r=none; for _ev in "$SYS_ROOT"/class/input/event*; do
    [ "$(head -c 64 "$_ev/device/name" 2>/dev/null | tr -cd 'A-Za-z0-9_.-')" = "$_e6in" ] || continue
    _e6r="$(cd "$_ev/device" 2>/dev/null && pwd -P)"; _e6r="${_e6r#"$SYS_ROOT"}"
    _e6r="$(printf '%s' "${_e6r:-none}" | tr -cd 'A-Za-z0-9_./:-' | cut -c1-120)"; break
  done
  _e6re='touch|^tp_|_tp_|_tp$|syna|goodix|focal|fts|nvt|novatek|ilitek|himax|lingxi|sec_ts|chipone|^ts_'
  _e6m="$(ls "$SYS_ROOT/module" 2>/dev/null | grep -iE "$_e6re" | grep -E '^[A-Za-z0-9_.-]{1,48}$' | head -n 12 | tr '\n' ',' | sed 's/,$//')"
  _e6bd=""; for _b in spi i2c platform; do
    for _n in $(ls "$SYS_ROOT/bus/$_b/drivers" 2>/dev/null | grep -iE "$_e6re" | grep -E '^[A-Za-z0-9_.-]{1,48}$' | head -n 6); do _e6bd="$_e6bd$_b/$_n,"; done
  done
  _e6x=""; for _n in $(ls "$PROC_ROOT" 2>/dev/null | grep -iE 'touch|^tp_|_tp$|^tp$' | grep -E '^[A-Za-z0-9_.-]{1,40}$' | head -n 4); do
    [ -d "$PROC_ROOT/$_n" ] || continue
    _e6x="$_e6x$_n:$(ls "$PROC_ROOT/$_n" 2>/dev/null | grep -E '^[a-z0-9_]{1,40}$' | head -n 24 | tr '\n' ',' | sed 's/,$//');"
  done
  _e6bd="${_e6bd%,}"
  echo "s5|E6c|path=$_e6r|modules=${_e6m:-none}|bus_drivers=${_e6bd:-none}|proc_dirs=${_e6x:-none}"
  # E6d: the virtual input node has no driver parent. Follow the actual bus bindings for names.
  _e6match="$_e6re|^tp([0-9.-]|$)|[.-]tp([.-]|$)"
  _e6drivers="$(_touch_bus_drivers "$_e6match")"
  _e6bound="$(printf '%s\n' "$_e6drivers" | _touch_bus_bindings devices)"
  _e6manifests="$(_touch_hal_manifests)"
  _e6halfiles="$(printf '%s\n' "$_e6manifests" | sed 's|.*/||' | sort -u | tr '\n' ',' | sed 's/,$//')"
  _e6halnames="$(printf '%s\n' "$_e6manifests" | while IFS= read -r _manifest; do
    [ -n "$_manifest" ] || continue
    head -c 16384 "$_manifest" 2>/dev/null | sed -n 's/.*<name>[[:blank:]]*\([^<]*\)<\/name>.*/\1/p'
  done | LC_ALL=C grep -E '^[A-Za-z0-9_.:-]{1,48}$' | grep -iE 'touch|(^|[_.-])tp([_.-]|$)' | sort -u | head -n 8 | tr '\n' ',' | sed 's/,$//')"
  echo "s5|E6d|bound=${_e6bound:-none}|hal_manifests=${_e6halfiles:-none}|hal_names=${_e6halnames:-none}"
  # E6e: field test47 returned no E6d matches. Check other static entry points for names.
  _e6owner="$(printf '%s\n' "$_e6drivers" | _touch_bus_bindings drivers | tr '\n' ',' | sed 's/,$//')"
  _e6controls="$(_touch_named_interfaces "$_e6match")"
  _e6generic="$(_touch_generic_hal_names)"
  echo "s5|E6e|bound_drivers=${_e6owner:-none}|sysfs=${_e6controls:-none}|manifest_hal_names=${_e6generic:-none}"
  # E6f (test50, OnePlus 15: syna_tcm2 bound, interface synaptics_tcm_hbp/tcm0): entry names inside
  # tcm0 and inside the bound device even when its name has punctuation, and /dev nodes of the
  # driver family. Names only; nothing is opened for reading or writing.
  _e6kids="$(_touch_interface_children "$_e6match")"
  _e6alias="$(printf '%s\n' "$_e6drivers" | _touch_bound_aliases)"
  _e6nodes="$(ls "$DEV_ROOT" 2>/dev/null | grep -iE 'tcm|syna|touch|^tp' | LC_ALL=C grep -E '^[A-Za-z0-9_.:-]{1,48}$' | head -n 8 | tr '\n' ',' | sed 's/,$//')"
  echo "s5|E6f|iface_children=${_e6kids:-none}|bound_devices=${_e6alias:-none}|dev=${_e6nodes:-none}"
  # E6g (test48, OnePlus 15: the bound device's sysfs/ group is empty, so no report-rate node
  # exists; the driver's only door is /dev/tcm0). Who uses that door: each node's type, owner
  # and SELinux type, the names of processes holding it open, and the vendor init files,
  # services and programs that speak of touch. Names only; the node is never opened.
  _e6dev="$(printf '%s\n' "$_e6nodes" | tr ',' '\n' | while IFS= read -r _n; do
    [ -n "$_n" ] && _touch_dev_info "$_n"
  done | tr '\n' ';')"
  _e6hold="$(printf '%s\n' "$_e6nodes" | tr ',' '\n' | _touch_dev_holders | tr '\n' ',' | sed 's/,$//')"
  _e6rc="$(_touch_vendor_init rc | tr '\n' ',' | sed 's/,$//')"
  _e6svc="$(_touch_vendor_init services | tr '\n' ',' | sed 's/,$//')"
  _e6bin="$(_touch_vendor_bins | tr '\n' ',' | sed 's/,$//')"
  echo "s5|E6g|dev_nodes=${_e6dev:-none}|holders=${_e6hold:-none}|init_rc=${_e6rc:-none}|services=${_e6svc:-none}|bins=${_e6bin:-none}"
  # E6h: field test49 (OnePlus 15): nothing holds /dev/tcm0 open, and the touch is run by a
  # vendor touch HAL (touchDaemon, vendor.touch-aidl-2). Name what that HAL offers - the
  # binder interfaces its init files declare, the touch services registered right now, and the
  # method-like names inside its binaries - so a report-rate switch can use the HAL's own
  # call instead of raw writes to the chip. Names only; nothing is called.
  _e6rcif="$(_touch_hal_api rcif | tr '\n' ',' | sed 's/,$//')"
  _e6live="$(_touch_hal_api svc | tr '\n' ',' | sed 's/,$//')"
  _e6api="$(_touch_hal_api api | tr '\n' ',' | sed 's/,$//')"
  echo "s5|E6h|rc_interfaces=${_e6rcif:-none}|registered=${_e6live:-none}|api_names=${_e6api:-none}"
  # E6i (test50/51): what the touch HAL's own Java stub offers and the touch driver's game switch
  # (node 26) level, from the probe asb_touch_rate.sh cached for this boot (touch_report_rate,
  # experimental). Reads that file only; no HAL call here.
  _e6c="${ASB_RO_TOUCH_HAL:-/dev/.asb/touch_hal}"
  if [ -s "$_e6c" ]; then
    _e6st="$(sed -n 's/^stub=\([a-z_]*\).*/\1/p' "$_e6c" | head -n 1)"
    _e6sv="$(sed -n 's/^service=\([A-Za-z_]*\).*/\1/p' "$_e6c" | head -n 1)"
    _e6ap="$(sed -n 's/^api=\([a-z_]*\).*/\1/p' "$_e6c" | head -n 1)"
    _e6su="$(sed -n 's/^node26_support=\([A-Za-z0-9_-]*\).*/\1/p' "$_e6c" | head -n 1)"
    _e6nv="$(sed -n 's/^node26=\([A-Za-z0-9_-]*\).*/\1/p' "$_e6c" | head -n 1)"
    _e6nm="$(sed -n 's/^methods=\([A-Za-z0-9_,]*\).*/\1/p' "$_e6c" | head -n 1)"
    _e6n="$(sed -n 's/^methods_total=\([0-9]*\).*/\1/p' "$_e6c" | head -n 1)"
    # test52: when node 26 is not supported, the probe lists the node flags the HAL does support
    _e6sn="$(sed -n 's/^supported_nodes=\([0-9a-z:=,-]*\).*/\1/p' "$_e6c" | head -n 1)"
    # D12: the newer report-rate (182) and high-frame (184) nodes: support/what they read back
    _e6x=''
    for _e6k in 182 184; do
      _e6xs="$(sed -n "s/^node${_e6k}_support=\([A-Za-z0-9_-]*\).*/\1/p" "$_e6c" | head -n 1)"
      [ -n "$_e6xs" ] || continue
      _e6xv="$(sed -n "s/^node${_e6k}=//p" "$_e6c" | head -n 1 | tr -d ' ' | tr -c 'A-Za-z0-9_:,.\n-' '?' | cut -c1-40)"
      _e6x="$_e6x|n$_e6k=$_e6xs/${_e6xv:--}"
    done
    echo "s5|E6i|stub=${_e6st:-unknown}|service=${_e6sv:-unknown}|api=${_e6ap:-unknown}|support=${_e6su:-unknown}|node26=${_e6nv:-unknown}|methods=${_e6n:-0}|names=${_e6nm:-none}$_e6x${_e6sn:+|nodes=$_e6sn}"
  else
    echo "s5|E6i|probe=not_run"
  fi
  return 0
}

# Owner 12.12: `service list` asks every service for its interface over binder and hung asbdiag
# here for good when one service did not answer; `dumpsys -l` asks servicemanager for names only.
_svc_list() { if [ -n "${ASB_RO_SVCLIST:-}" ]; then cat "$ASB_RO_SVCLIST" 2>/dev/null; else timeout 5 dumpsys -l 2>/dev/null; fi; }

_touch_hal_api() (
  case "$1" in
    rcif)
      for _rc in "$VENDOR_ROOT"/etc/init/*.rc "$VENDOR_ROOT"/etc/init/hw/*.rc "$ODM_ROOT"/etc/init/*.rc; do
        case "${_rc##*/}" in *[Tt][Oo][Uu][Cc][Hh]*) ;; *) continue ;; esac
        [ -f "$_rc" ] || continue
        head -c 65536 "$_rc" 2>/dev/null | awk '$1 == "interface" && NF == 3 { if ($2 == "aidl") print $3; else print $2 "/" $3 }'
      done | LC_ALL=C grep -E '^[A-Za-z0-9_.:@/-]{1,80}$' | sort -u | head -n 6 ;;
    svc)
      _svc_list | grep -ioE '[A-Za-z0-9_.@/-]*touch[A-Za-z0-9_.@/-]*' |
        LC_ALL=C grep -E '^[A-Za-z0-9_.@/-]{1,80}$' | sort -u | head -n 6 ;;
    api)
      _n=0
      for _b in "$VENDOR_ROOT"/bin/hw/* "$VENDOR_ROOT"/bin/* "$ODM_ROOT"/bin/hw/* "$ODM_ROOT"/bin/*; do
        case "${_b##*/}" in *[Tt][Oo][Uu][Cc][Hh]*) ;; *) continue ;; esac
        [ -f "$_b" ] || continue
        _n=$((_n + 1)); [ "$_n" -le 3 ] || break
        head -c 8388608 "$_b" 2>/dev/null | tr -c 'A-Za-z0-9_' '\n'
      done | LC_ALL=C grep -E '^[a-z][a-z0-9]*[A-Z][A-Za-z0-9]{3,40}$' |
        grep -E 'Node|Rate|Report|Game|Sample|Freq|Switch|Mode' | LC_ALL=C sort -u |
        # test50: the report-rate names first. In alphabetical order alone the first 12 of the
        # OnePlus 15 touch HAL were mostly game and mode calls and a setter after them was cut.
        awk '/Rate|Report|Sample|Freq/ { print; next } { rest[++n] = $0 } END { for (i = 1; i <= n; i++) print rest[i] }' |
        head -n 16 ;;
  esac
)

_touch_safe() { tr -cd 'A-Za-z0-9_.:-' | cut -c1-48; }

_touch_dev_info() (
  # <name>:<char|block|file|other>:<owner>.<group>:<selinux type> - stat/ls only, no open().
  _p="$DEV_ROOT/$1"
  if [ -c "$_p" ]; then _t=char; elif [ -b "$_p" ]; then _t=block; elif [ -f "$_p" ]; then _t=file; elif [ -e "$_p" ]; then _t=other; else return 0; fi
  _o="$(stat -c '%U.%G' "$_p" 2>/dev/null | _touch_safe)"
  _l="$(ls -Zd "$_p" 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^u:object_r:/) { print $i; exit } }')"
  _l="$(printf '%s' "$_l" | cut -d: -f3 | _touch_safe)"
  printf '%s:%s:%s:%s\n' "$1" "$_t" "${_o:-unknown}" "${_l:-unknown}"
)

_touch_dev_holders() (
  # Process names (comm) with one of the given /dev nodes open, at most 6, read from the
  # fd links in /proc. readlink only; nothing is opened.
  _want=""; while IFS= read -r _n; do [ -n "$_n" ] && _want="$_want|/dev/$_n"; done
  [ -n "$_want" ] || return 0
  # test53 (OnePlus 15): one readlink per fd of every process forked ~10^5 times and held
  # asbdiag for 5 minutes. One `ls -l` lists every fd link; /dev/null first keeps the
  # "<dir>:" headers even when a single process directory matches.
  timeout 15 ls -l /dev/null "$PROC_ROOT"/[0-9]*/fd 2>/dev/null | awk -v want="$_want|" '
    /:$/ { d = substr($0, 1, length($0) - 1); sub(/\/fd$/, "", d); n = split(d, a, "/"); pid = a[n]; next }
    / -> / && pid != "" && index(want, "|" $NF "|") { print pid }' | sort -u |
  while IFS= read -r _pid; do
    head -c 32 "$PROC_ROOT/$_pid/comm" 2>/dev/null | tr -d '\n' | _touch_safe; echo
  done | grep . | sort -u | head -n 6
)

_touch_vendor_init() (
  # rc: init files under vendor/odm that mention the touch chip's node or touch; services:
  # service names in them whose name or program speaks of touch. At most 8 each.
  _re='tcm[0-9]|touch|(^|[^a-z])tp_|syna'
  grep -liE "$_re" /dev/null "$VENDOR_ROOT"/etc/init/*.rc "$VENDOR_ROOT"/etc/init/hw/*.rc "$ODM_ROOT"/etc/init/*.rc 2>/dev/null | while IFS= read -r _rc; do
    [ -f "$_rc" ] || continue
    if [ "$1" = rc ]; then
      printf '%s\n' "${_rc##*/}" | LC_ALL=C grep -E '^[A-Za-z0-9_.:-]{1,48}$'
    else
      head -c 65536 "$_rc" 2>/dev/null | awk '$1 == "service" && NF >= 3 { print $2 " " $3 }' |
        grep -iE "$_re" | awk '{ print $1 }' | LC_ALL=C grep -E '^[A-Za-z0-9_.:-]{1,48}$'
    fi
  done | sort -u | head -n 8
)

_touch_vendor_bins() (
  for _d in "$VENDOR_ROOT/bin" "$VENDOR_ROOT/bin/hw" "$ODM_ROOT/bin" "$ODM_ROOT/bin/hw"; do
    ls "$_d" 2>/dev/null
  done | grep -iE 'touch|tcm|syna|(^|[._-])tp([._-]|$)' | LC_ALL=C grep -E '^[A-Za-z0-9_.:@-]{1,48}$' | sort -u | head -n 8
)

# A1 audio path: every output AudioFlinger is playing on right now, as one line each -
#   apath|<thread>|type=<MIXER..>|flags=<PRIMARY+FAST..>|dev=<SPEAKER..>|hal=<frames>|rate=<Hz>|
#        fmt=<HAL format>|tracks=<usage>@<Hz>:<gain dB>,..|fx=<effect>:<on|off>,..
# so the same song played as music and as a ringtone can be compared: which output each one
# takes (deep buffer, offload, low latency, spatializer) and which effects sit on it. Read from
# one dumpsys; no package or client names, only usages. "apath|none" when nothing plays.
_af_dump() { if [ -n "${ASB_RO_AF:-}" ]; then cat "$ASB_RO_AF" 2>/dev/null; else dumpsys media.audio_flinger 2>/dev/null; fi; }
_audio_path() {
  _af_dump | awk '
    function clean(s) { gsub(/[^A-Za-z0-9 ._+:-]/, "", s); return substr(s, 1, 40) }
    function usage(u) {
      if (u == 0) return "unknown"; if (u == 1) return "media"; if (u == 2) return "voice"
      if (u == 4) return "alarm"; if (u == 5) return "notification"; if (u == 6) return "ringtone"
      if (u >= 7 && u <= 10) return "notification_comm"; if (u == 11) return "accessibility"
      if (u == 12) return "navigation"; if (u == 13) return "sonification"; if (u == 14) return "game"
      if (u == 16) return "assistant"; return "u" u
    }
    function flush() {
      if (name != "" && (standby == "no" || ntr > 0))
        printf "apath|%s|type=%s|flags=%s|dev=%s|hal=%s|rate=%s|fmt=%s|tracks=%s|fx=%s\n",
          name, type, flags, dev, hal, rate, fmt, (ntr ? tr : "none"), (fx == "" ? "none" : fx)
      if (name != "" && (standby == "no" || ntr > 0)) shown++
      name = ""
    }
    function inner(s) { sub(/^[^(]*\(/, "", s); sub(/\).*$/, "", s); return s }
    /^Output thread / {
      flush()
      name = $0; sub(/.*name /, "", name); sub(/,.*/, "", name); name = clean(name)
      type = inner($0); standby = "?"; flags = "none"; dev = "none"; hal = "?"; rate = "?"; fmt = "?"
      tr = ""; ntr = 0; fx = ""; inlog = 0; pend = ""; next
    }
    /^Historical Thread Log|^Input thread |^- / { flush(); stop = 1 }
    stop || name == "" { next }
    /^  Local log:/ { inlog = 1 }
    inlog { next }
    /^  Standby: / { standby = $2 }
    /^  Sample rate: / { rate = $3 }
    /^  HAL frame count: / { hal = $4 }
    /^  HAL format: / { fmt = inner($0); sub(/^AUDIO_FORMAT_/, "", fmt); fmt = clean(fmt) }
    /^  Output devices: / { dev = inner($0); gsub(/AUDIO_DEVICE_OUT_/, "", dev); gsub(/[|, ]+/, "+", dev); dev = clean(dev) }
    /^  AudioStreamOut: / { flags = inner($0); gsub(/AUDIO_OUTPUT_FLAG_/, "", flags); gsub(/\|/, "+", flags); flags = clean(flags); if (flags == "") flags = "none" }
    /Session State Registered Internal Enabled Suspended:/ { getline; pend = ($5 == "y") ? "on" : "off"; next }
    /^[ \t]*- name: / {
      n = $0; sub(/^[ \t]*- name: /, "", n); n = clean(n)
      if (pend != "") { fx = fx (fx == "" ? "" : ",") n ":" pend; pend = "" }
      next
    }
    {
      for (i = 2; i <= NF; i++) if ($i ~ /^[0-9]+\/$/ || $i ~ /^[0-9]+\/[0-9]+$/) break
      if (i > NF || $(i - 1) != "yes") next
      o = ($i ~ /\/$/) ? 1 : 0
      sr = $(i + 7 + o); us = $(i + 9 + o); gd = $(i + 11 + o)
      if (sr !~ /^[0-9]+$/ || us !~ /^[0-9]+$/ || gd !~ /^-?[0-9.]+$/) next
      if (ntr < 6) tr = tr (tr == "" ? "" : ",") usage(us + 0) "@" sr ":" gd "dB"
      ntr++
    }
    END { flush(); if (!shown) print "apath|none|nothing is playing" }'
}

case "${1:-}" in
  line-pick) _lc_pick ;;
  probe-mem)
    _lru | grep -q '^[[:space:]]*#[0-9]*:' || { echo 'absent|no_lru_list'; exit 1; }
    echo 'ok|lru_list' ;;
  mem-status) _mem_status ;;
  stage5) _stage5 ;;
  audio-path) _audio_path ;;
  probe-refresh)
    if _rr_now | grep -q '^off '; then echo 'ok|refresh_stats'
    else echo 'absent|no_refresh_stats'; exit 1; fi ;;
  refresh-status) _rr_status ;;
  refresh-tick) _rr_tick >/dev/null 2>&1; exit 0 ;;
  probe-line)
    _lc_client >/dev/null || { echo 'absent|no_http_client'; exit 1; }
    command -v "${ASB_RO_PING:-ping}" >/dev/null 2>&1 || { echo 'absent|no_ping'; exit 1; }
    echo 'ok|client' ;;
  line-run) shift; _lc_run "$@" ;;
  line-status) _lc_status ;;
  probe-conn)
    if _wifi_dump | grep -q 'Wifi is\|WifiInfo'; then echo 'ok|wifi_status'
    elif _tel_dump | grep -q 'mServiceState='; then echo 'ok|telephony'
    else echo 'absent|no_link_source'; exit 1; fi ;;
  conn-status) _cp_status ;;
  probe-batt)
    { _num "$(_read "$PS/capacity")" && _num "$(_read "$PS/temp")"; } || { echo 'absent|no_battery_nodes'; exit 1; }
    echo 'ok|battery_nodes' ;;
  batt-status) _bp_status ;;
  batt-tick) _bp_tick; exit 0 ;;
  evidence) _lc_status; _rr_days ;;
  *) echo 'usage: asb_readouts.sh probe-refresh|refresh-status|refresh-tick|probe-line|line-run [mobile]|line-status|probe-conn|conn-status|probe-batt|batt-status|batt-tick|evidence|line-pick|probe-mem|mem-status|stage5' >&2; exit 2 ;;
esac
