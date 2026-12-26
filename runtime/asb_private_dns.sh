#!/system/bin/sh
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_PDNS_CONF:-$MODDIR/config/governor.conf}"
STATE="${ASB_PDNS_STATE:-/data/adb/asb}"
OFF_LIST="$STATE/pdns_off_ssids"
APPLIED="$STATE/pdns.applied"
PREV="$STATE/pdns.prev"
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
  if [ -n "${ASB_PDNS_TRANSPORT:-}" ]; then echo "$ASB_PDNS_TRANSPORT"; return; fi
  _dev="$(_ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n 1)"
  [ -n "$_dev" ] || { echo none; return; }
  if [ -d "$NET/$_dev/wireless" ] || [ -d "$NET/$_dev/phy80211" ]; then echo wifi; return; fi
  case "$_dev" in wlan*|swlan*) echo wifi ;; lo|dummy*) echo none ;; tun*|tap*|wg*|ppp*|ipsec*|vgate*) _under_vpn ;; *) echo mobile ;; esac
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
_live() { asb_set_get global "$1" 2>/dev/null; }
# 0 = the phone still holds what ASB wrote last; an unreadable mode decides nothing.
_still_ours() {
  [ -f "$APPLIED" ] || return 1
  _so_m=""; _so_h=""; IFS='|' read -r _so_t _so_m _so_h < "$APPLIED"
  _so_l="$(_live private_dns_mode)"
  [ -n "$_so_l" ] || return 0
  [ "$_so_l" = "$_so_m" ] || return 1
  [ -z "$_so_h" ] || [ "$(_live private_dns_specifier)" = "$_so_h" ]
}
# pdns.prev is the user's own mode|server, as it was when ASB took the setting this time. The
# first-ever value in baseline.txt is not that: a transport on Stock hands the setting back on
# every network change, and the user may have chosen another server since. A choice made while
# ASB held the setting becomes the one to give back.
_keep_prev() {
  if [ -f "$APPLIED" ]; then _still_ours && return 0
  elif [ -f "$PREV" ]; then return 0
  fi
  printf '%s|%s\n' "$(_live private_dns_mode)" "$(_live private_dns_specifier)" > "$PREV.tmp" 2>/dev/null \
    && mv -f "$PREV.tmp" "$PREV" 2>/dev/null
}
_back() { if [ -n "$2" ]; then asb_set_put global "$1" "$2"; else asb_set_del global "$1"; fi >/dev/null 2>&1; }
_restore() {
  if [ -f "$APPLIED" ] && ! _still_ours; then
    rm -f "$PREV" 2>/dev/null      # changed by the user since: theirs already
    return 0
  fi
  if [ -f "$PREV" ]; then
    _pv_m=""; _pv_h=""; IFS='|' read -r _pv_m _pv_h < "$PREV"
    _back private_dns_specifier "$_pv_h"
    _back private_dns_mode "$_pv_m" && rm -f "$PREV" 2>/dev/null
    return 0
  fi
  # A rule written by a build without pdns.prev: only the first-ever value is known.
  [ -f "$APPLIED" ] && command -v asb_baseline_restore_setting >/dev/null 2>&1 || return 0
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
    if [ -f "$APPLIED" ] || [ -f "$PREV" ]; then _restore; rm -f "$APPLIED" 2>/dev/null; echo 'pdns|stock|restored'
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
      if [ -f "$APPLIED" ] || [ -f "$PREV" ]; then _restore; rm -f "$APPLIED" 2>/dev/null; fi
      echo "pdns|stock|$_t"; return 0 ;;
  esac
  _mode="${_x%%\|*}"; _host="${_x#*\|}"
  [ "$(cat "$APPLIED" 2>/dev/null)" = "$_t|$_x" ] && [ "$(asb_set_get global private_dns_mode 2>/dev/null)" = "$_mode" ] && {
    echo "pdns|$_mode|$_t|unchanged"; return 0; }
  _keep_prev
  if [ -n "$_host" ]; then
    _put private_dns_specifier "$_host" || { [ -f "$APPLIED" ] || rm -f "$PREV" 2>/dev/null; echo "pdns|failed|specifier"; return 1; }
  fi
  _put private_dns_mode "$_mode" || {
    # Half written: the mode ASB had before is no longer the one to compare with.
    if [ -f "$PREV" ]; then rm -f "$APPLIED" 2>/dev/null; fi
    _restore; echo "pdns|failed|mode"; return 1; }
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
