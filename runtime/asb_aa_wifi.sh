#!/system/bin/sh
# asb_aa_wifi.sh - plan 4 L4: wireless Android Auto without Wi-Fi scan throttling.
#
# Wi-Fi scan throttling limits how often an app may ask for a scan. Wireless Android Auto
# finds and keeps the car's access point with its own scans, and OnePlus owners report
# drops that stop once throttling is off. Turning it off for good costs scans all day, so
# this turns it off only while Android Auto runs (the platform's car mode) and gives the
# previous value back afterwards.
#
# No loop of its own: it runs when a network route changes (the existing ip monitor watcher
# in asb_net_routes.sh), on the existing half-hour service pass and from the WebUI. After a
# route change it looks a bounded number of times, because projection starts a few seconds
# after the car's Wi-Fi joins and car mode ends a few seconds after it leaves.
#
#   status | enable | disable | check | route
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
D="${ASB_AA_DIR:-/data/adb/asb/aa_wifi}"
ON="$D/on"; ACT="$D/active"; LOG="$D/log"; BUSY="$D/busy"
AA=com.google.android.projection.gearhead
KEY=wifi_scan_throttle_enabled

_log() {
  mkdir -p "$D" 2>/dev/null
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "$1" >> "$LOG" 2>/dev/null
  [ "$(wc -l < "$LOG" 2>/dev/null)" -gt 80 ] 2>/dev/null && tail -n 40 "$LOG" > "$LOG.t" 2>/dev/null && mv -f "$LOG.t" "$LOG"
}
_installed() { pm path "$AA" 2>/dev/null | grep -q '^package:'; }
_car() { dumpsys uimode 2>/dev/null | grep -q 'mCarModeEnabled=true'; }
_get() { _g="$(settings get global "$KEY" 2>/dev/null | tr -d '\r')"; echo "${_g:-null}"; }
_put() {
  if [ "$1" = null ]; then settings delete global "$KEY" >/dev/null 2>&1
  else settings put global "$KEY" "$1" >/dev/null 2>&1; fi
}

_engage() {
  [ -f "$ACT" ] && return 0
  _was="$(_get)"
  _put 0
  if [ "$(_get)" != 0 ]; then _log "car mode on: the write was refused (still $(_get))"; return 1; fi
  mkdir -p "$D" 2>/dev/null; echo "$_was" > "$ACT"
  _log "car mode on: scan throttling off (was $_was)"
}
_release() {
  [ -f "$ACT" ] || return 0
  _was="$(cat "$ACT" 2>/dev/null)"; _now="$(_get)"
  if [ "$_now" = 0 ]; then
    _put "${_was:-null}"
    _log "car mode off: scan throttling back to ${_was:-null}"
  else
    _log "car mode off: the value is $_now now, not ours - left as it is"
  fi
  rm -f "$ACT"
}
# One pass: what the car mode says right now.
_check() {
  [ -f "$ON" ] || { _release; return 0; }
  if _car; then _engage; else _release; fi
}
# After a route change: look again for up to a minute while the answer may still change.
_route() {
  [ -f "$ON" ] || { _release; return 0; }
  mkdir -p "$D" 2>/dev/null
  find "$BUSY" -mmin +5 -exec rm -rf {} + 2>/dev/null
  mkdir "$BUSY" 2>/dev/null || return 0
  # Waiting for the change this route event may announce: a start when nothing is engaged,
  # an end when something is.
  _had=0; [ -f "$ACT" ] && _had=1
  _i=0
  while :; do
    _check
    _has=0; [ -f "$ACT" ] && _has=1
    [ "$_has" != "$_had" ] && break
    [ "$_i" -ge "${ASB_AA_TRIES:-12}" ] && break
    _i=$((_i + 1)); sleep "${ASB_AA_STEP:-5}"
  done
  rmdir "$BUSY" 2>/dev/null
}

case "${1:-status}" in
  status)
    if _installed; then echo "installed=yes"; else echo "installed=no"; fi
    [ -f "$ON" ] && echo "on=1" || echo "on=0"
    if _car; then echo "car=yes"; else echo "car=no"; fi
    [ -f "$ACT" ] && echo "active=yes" || echo "active=no"
    echo "throttle=$(_get)"
    if sh "$MODDIR/runtime/asb_net_routes.sh" alive >/dev/null 2>&1; then echo "watch=yes"; else echo "watch=no"; fi
    _l="$(tail -n 1 "$LOG" 2>/dev/null)"; [ -n "$_l" ] && echo "last=$_l"
    ;;
  enable)
    _installed || { echo "result=not_installed"; exit 0; }
    mkdir -p "$D" 2>/dev/null; true > "$ON"
    [ -f "$ON" ] || { echo "result=failed"; exit 0; }
    _log "on"
    if [ -f "$MODDIR/runtime/asb_net_routes.sh" ] && ! sh "$MODDIR/runtime/asb_net_routes.sh" alive >/dev/null 2>&1; then
      ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_routes.sh" watch >/dev/null 2>&1 & ) &
    fi
    _check
    echo "result=ok"
    ;;
  disable)
    rm -f "$ON"; _release; _log "off"
    echo "result=ok"
    ;;
  check) _check ;;
  route) _route ;;
  uninstall) rm -f "$ON"; _release; rm -rf "$D" ;;
esac
exit 0
