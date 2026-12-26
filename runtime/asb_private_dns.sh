#!/system/bin/sh
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_PDNS_CONF:-$MODDIR/config/governor.conf}"
STATE="${ASB_PDNS_STATE:-/data/adb/asb}"
OFF_LIST="$STATE/pdns_off_ssids"
APPLIED="$STATE/pdns.applied"
NET="${ASB_PDNS_NET:-/sys/class/net}"
[ -r "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
[ -r "$MODDIR/runtime/asb_baseline.sh" ] && . "$MODDIR/runtime/asb_baseline.sh"

_cfg() {
  awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" { v=$2; sub(/#.*/, "", v); gsub(/[[:space:]\r]/, "", v); print v; exit }' "$CONF" 2>/dev/null
}
_mode_of() {
  case "$(_cfg "$1")" in off|auto|host) _cfg "$1" ;; *) echo stock ;; esac
}
_host_ok() {
  case "$1" in ''|.*|*.|*..*|*[!a-z0-9.-]*) return 1 ;; *.*) ;; *) return 1 ;; esac
  [ "${#1}" -le 253 ]
}
_transport() {
  if [ -n "${ASB_PDNS_TRANSPORT:-}" ]; then echo "$ASB_PDNS_TRANSPORT"; return; fi
  _dev="$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n 1)"
  [ -n "$_dev" ] || { echo none; return; }
  if [ -d "$NET/$_dev/wireless" ] || [ -d "$NET/$_dev/phy80211" ]; then echo wifi; return; fi
  case "$_dev" in wlan*|swlan*) echo wifi ;; lo|dummy*) echo none ;; *) echo mobile ;; esac
}
_ssid_sum() {
  if [ -n "${ASB_PDNS_SSID:-}" ]; then _s="$ASB_PDNS_SSID"
  else
    _s="$(cmd wifi status 2>/dev/null | sed -n 's/.*connected to "\(.*\)".*/\1/p; s/^[[:space:]]*SSID: "\(.*\)".*/\1/p' | head -n 1)"
  fi
  [ -n "$_s" ] || return 1
  printf '%s' "$_s" | cksum | awk '{print $1}'
}
_ssid_off() {
  [ -s "$OFF_LIST" ] || return 1
  _sum="$(_ssid_sum)" || return 1
  grep -qx "$_sum" "$OFF_LIST" 2>/dev/null
}
_put() {
  command -v asb_settings_put >/dev/null 2>&1 || return 1
  asb_settings_put global "$1" "$2" >/dev/null 2>&1
  [ "$(asb_set_get global "$1" 2>/dev/null)" = "$2" ]
}
_restore() {
  command -v asb_baseline_restore_setting >/dev/null 2>&1 || return 0
  asb_baseline_restore_setting global private_dns_specifier >/dev/null 2>&1
  asb_baseline_restore_setting global private_dns_mode >/dev/null 2>&1
  return 0
}
_want() {
  _t="$1"
  case "$_t" in wifi) _k=pdns_wifi ;; mobile) _k=pdns_mobile ;; *) echo keep; return ;; esac
  _m="$(_mode_of "$_k")"
  if [ "$_t" = wifi ] && [ "$_m" != stock ] && _ssid_off; then echo 'off|'; return; fi
  case "$_m" in
    stock) echo stock ;;
    off) echo 'off|' ;;
    auto) echo 'opportunistic|' ;;
    host)
      _h="$(_cfg "${_k}_host" | tr 'A-Z' 'a-z')"
      if _host_ok "$_h"; then echo "hostname|$_h"; else echo 'opportunistic|'; fi ;;
  esac
}
_apply() {
  _w="$(_mode_of pdns_wifi)"; _mb="$(_mode_of pdns_mobile)"
  if [ "$_w" = stock ] && [ "$_mb" = stock ]; then
    rm -f "$STATE/pdns.watch" 2>/dev/null
    if [ -f "$APPLIED" ]; then _restore; rm -f "$APPLIED" 2>/dev/null; echo 'pdns|stock|restored'
    else echo 'pdns|stock|untouched'; fi
    return 0
  fi
  mkdir -p "$STATE" 2>/dev/null
  true > "$STATE/pdns.watch" 2>/dev/null
  if [ "${ASB_PDNS_NO_WATCH:-0}" != 1 ] && [ -f "$MODDIR/runtime/asb_net_routes.sh" ] && command -v ip >/dev/null 2>&1 \
     && ! sh "$MODDIR/runtime/asb_net_routes.sh" alive >/dev/null 2>&1; then
    ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_routes.sh" watch >/dev/null 2>&1 & ) &
  fi
  _t="$(_transport)"
  _x="$(_want "$_t")"
  case "$_x" in
    keep) echo "pdns|kept|no_network"; return 0 ;;
    stock)
      if [ -f "$APPLIED" ]; then _restore; rm -f "$APPLIED" 2>/dev/null; fi
      echo "pdns|stock|$_t"; return 0 ;;
  esac
  _mode="${_x%%\|*}"; _host="${_x#*\|}"
  [ "$(cat "$APPLIED" 2>/dev/null)" = "$_t|$_x" ] && [ "$(asb_set_get global private_dns_mode 2>/dev/null)" = "$_mode" ] && {
    echo "pdns|$_mode|$_t|unchanged"; return 0; }
  if [ -n "$_host" ]; then
    _put private_dns_specifier "$_host" || { echo "pdns|failed|specifier"; return 1; }
  fi
  _put private_dns_mode "$_mode" || { _restore; echo "pdns|failed|mode"; return 1; }
  mkdir -p "$STATE" 2>/dev/null
  printf '%s|%s\n' "$_t" "$_x" > "$APPLIED" 2>/dev/null
  echo "pdns|$_mode|$_t|${_host:-}"
}
_exclude() {
  _sum="$(_ssid_sum)" || { echo 'pdns|exclude|no_wifi'; return 1; }
  mkdir -p "$STATE" 2>/dev/null
  case "$1" in
    on)
      grep -qx "$_sum" "$OFF_LIST" 2>/dev/null || echo "$_sum" >> "$OFF_LIST"
      echo 'pdns|exclude|on' ;;
    off)
      grep -vx "$_sum" "$OFF_LIST" > "$OFF_LIST.tmp" 2>/dev/null
      mv -f "$OFF_LIST.tmp" "$OFF_LIST" 2>/dev/null
      [ -s "$OFF_LIST" ] || rm -f "$OFF_LIST" 2>/dev/null
      echo 'pdns|exclude|off' ;;
    *) echo 'usage: exclude-current on|off' >&2; return 2 ;;
  esac
  rm -f "$APPLIED" 2>/dev/null
  _apply >/dev/null 2>&1
  return 0
}
_status() {
  printf 'wifi=%s\nmobile=%s\n' "$(_mode_of pdns_wifi)" "$(_mode_of pdns_mobile)"
  printf 'transport=%s\n' "$(_transport)"
  printf 'mode=%s\nspecifier=%s\n' "$(asb_set_get global private_dns_mode 2>/dev/null)" "$(asb_set_get global private_dns_specifier 2>/dev/null)"
  printf 'applied=%s\n' "$(cat "$APPLIED" 2>/dev/null)"
  _n=0; [ -s "$OFF_LIST" ] && _n="$(wc -l < "$OFF_LIST" | tr -d ' ')"
  printf 'excluded_networks=%s\n' "$_n"
  if [ "$_n" != 0 ] && _ssid_off; then echo 'this_network=excluded'; fi
  true
}

case "${1:-status}" in
  apply) _apply ;;
  status) _status ;;
  exclude-current) _exclude "${2:-}" ;;
  stock)
    _restore; rm -f "$APPLIED" "$STATE/pdns.watch" 2>/dev/null; echo 'pdns|stock|restored' ;;
  probe) MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_probe.sh" spec 'setting:global:private_dns_mode:opportunistic+setting:global:private_dns_specifier:dns.google' ;;
  *) echo 'usage: asb_private_dns.sh apply|status|exclude-current on|off|stock|probe' >&2; exit 2 ;;
esac
