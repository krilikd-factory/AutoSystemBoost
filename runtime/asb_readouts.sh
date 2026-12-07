#!/system/bin/sh
# Plan stage 4 (E2, N1, N6, B3): read-only cards and measurements. Nothing here writes a
# setting, a property or a kernel node; every command only reads, and the line check (N1)
# is the one network use, started only from its WebUI button.
#   probe-refresh | refresh-status | refresh-tick       time per refresh rate (E2)
#   probe-line    | line-run [mobile] | line-status    line check before/after (N1)
#   probe-conn    | conn-status                         connection passport (N6)
#   probe-batt    | batt-status | batt-tick             battery passport (B3)
#   evidence                                            line checks and refresh days (X2)
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_RO_CONF:-$MODDIR/config/governor.conf}"
RO="${ASB_RO_DIR:-/data/adb/asb/readouts}"
PS="${ASB_RO_PS:-/sys/class/power_supply/battery}"
NET="${ASB_RO_NET:-/sys/class/net}"
PROC_ROOT="${ASB_RO_PROC:-/proc}"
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
_transport() {
  if [ -n "${ASB_RO_TRANSPORT:-}" ]; then echo "$ASB_RO_TRANSPORT"; return; fi
  _dev="$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n 1)"
  [ -n "$_dev" ] || { echo none; return; }
  if [ -d "$NET/$_dev/wireless" ] || [ -d "$NET/$_dev/phy80211" ]; then echo wifi; return; fi
  case "$_dev" in wlan*|swlan*) echo wifi ;; lo|dummy*) echo none ;; *) echo mobile ;; esac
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
  printf '%s\n' "$_rec" >> "$RO/line.tsv" 2>/dev/null
  _keep "$RO/line.tsv" 20
  if [ -z "$_kb" ] && [ -z "$_idle" ]; then echo "line|result|unreachable|$_rec"; return 1; fi
  [ -n "$_kb" ] || { echo "line|result|download_failed|$_rec"; return 1; }
  echo "line|result|ok|$_rec"
}
_lc_status() {
  _t="$(_transport)"
  set -- $(_lc_keys "$_t")
  echo "line|now|$_t|$(_cfg "$1")|$(_cfg "$2")"
  [ -r "$RO/line.tsv" ] && sed 's/^/line|rec|/' "$RO/line.tsv" 2>/dev/null
  return 0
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

case "${1:-}" in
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
  *) echo 'usage: asb_readouts.sh probe-refresh|refresh-status|refresh-tick|probe-line|line-run [mobile]|line-status|probe-conn|conn-status|probe-batt|batt-status|batt-tick|evidence' >&2; exit 2 ;;
esac
