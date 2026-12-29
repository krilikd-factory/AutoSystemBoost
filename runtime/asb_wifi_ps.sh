#!/system/bin/sh
# Plan N4 (07.12.2026): Wi-Fi power save "Live" - on, except while a game is in front, a phone
# call is up or an app holds a voice/video call (the audio mode is "in communication").
#
#   asb_wifi_ps.sh probe   ok when the driver answers `iw ... get power_save` with on/off
#   asb_wifi_ps.sh want    on|off and the reason, nothing is written
#   asb_wifi_ps.sh state   now=<on|off|-> first=<the kept first state|-> asb_on=<0|1>
#                          effect=<none|some|unknown>: "none" when the radio already saves power
#                          and ASB did not switch it, so turning it on with the screen off
#                          (screen_off, the Smart grant, the night experiment) changes nothing
#   asb_wifi_ps.sh tick    with wifi_powersave=live: put the radio in the wanted state
#
# Who calls tick: the Smart tuner on every activity change (a game starting is seen at once)
# and the two-minute screen-on pass of service.sh (calls). No worker of its own.
# What it writes: only `iw dev wlan0 set power_save`. The first state of the radio is in
# /data/adb/asb/wifipm_baseline (shared with the other modes); /data/adb/asb/wifipm_live
# marks that Live switched it. Leaving Live (another mode, Off) puts the baseline back through
# the tuner's existing restore, and asb_wifi_ps.sh restore does it directly.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_WPS_CONF:-$MODDIR/config/governor.conf}"
D="${ASB_WPS_DIR:-/data/adb/asb}"
STATE_FILE="${ASB_STATE_FILE:-/dev/.asb/state}"
IFACE="${ASB_WPS_IFACE:-wlan0}"

_cfg() { grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'; }
_now() { iw dev "$IFACE" get power_save 2>/dev/null | grep -oE 'on|off' | head -n 1; }
_set() { iw dev "$IFACE" set power_save "$1" >/dev/null 2>&1; [ "$(_now)" = "$1" ]; }
_game() {
  _h="${ASB_WPS_HINT:-}"
  [ -n "$_h" ] || _h="$(grep -m1 '^smart_app_hint=' "$STATE_FILE" 2>/dev/null | cut -d= -f2)"
  case "$_h" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_h" -ge 4 ]
}
_call() {
  if [ -n "${ASB_WPS_TEL:-}" ]; then cat "$ASB_WPS_TEL"; else dumpsys telephony.registry 2>/dev/null; fi \
    | grep -qE 'mCallState=[12]'
}
_voip() {
  if [ -n "${ASB_WPS_AUDIO:-}" ]; then cat "$ASB_WPS_AUDIO"; else dumpsys audio 2>/dev/null | head -n 400; fi \
    | grep -qE '^[[:space:]]*(Actual mode|mMode)[[:space:]]*[=:][[:space:]]*MODE_IN_(COMMUNICATION|CALL)'
}
_want() {
  if _game; then echo 'off|game'
  elif _call; then echo 'off|call'
  elif _voip; then echo 'off|voip'
  else echo 'on|idle'; fi
}

case "${1:-want}" in
  probe)
    command -v iw >/dev/null 2>&1 || { echo 'absent|no_iw'; exit 1; }
    case "$(_now)" in on|off) echo 'ok|power_save_readable' ;; *) echo 'absent|no_power_save'; exit 1 ;; esac ;;
  want) _want ;;
  state)
    # The live state answers it, not the kept first one: a profile or the boot tweaks may have
    # set the radio since. An unreadable radio (no iw, no wlan0) leaves the question open.
    _n="$(_now)"; case "$_n" in on|off) : ;; *) _n=- ;; esac
    _b=""; { read -r _b < "$D/wifipm_baseline"; } 2>/dev/null; case "$_b" in on|off) : ;; *) _b=- ;; esac
    _m=0; [ ! -f "$D/wifipm_restore" ] && [ ! -f "$D/wifipm_live" ] || _m=1
    case "$_n$_m" in on0) _e=none ;; -*) _e=unknown ;; *) _e=some ;; esac
    echo "now=$_n first=$_b asb_on=$_m effect=$_e" ;;
  tick)
    # P1 (owner): also act when Smart owns the want (the authority's radio grant file), without
    # touching the shipped wifi_powersave=off knob; _want below keeps the game/call/voip
    # exemptions and the probe (_now, below) still guards the write.
    [ "$(_cfg wifi_powersave)" = live ] || [ -f "${ASB_RADIO_GRANT:-/data/adb/asb/smart_auth/radio_wifi}" ] || { echo 'wps|idle|not_live'; exit 0; }
    command -v iw >/dev/null 2>&1 || { echo 'wps|idle|no_iw'; exit 0; }
    # The driver answers for a radio without a link too, and the wanted state costs two system
    # dumps: with Wi-Fi off there is nothing to decide. The first tick after it connects does.
    _os=""; { read -r _os < "${ASB_NET_SYS:-/sys/class/net}/$IFACE/operstate"; } 2>/dev/null
    case "$_os" in down|notpresent) echo 'wps|idle|no_link'; exit 0 ;; esac
    _n="$(_now)"
    case "$_n" in on|off) : ;; *) echo 'wps|idle|no_wifi'; exit 0 ;; esac
    grep -qxE 'on|off' "$D/wifipm_baseline" 2>/dev/null || { mkdir -p "$D" 2>/dev/null; printf '%s\n' "$_n" > "$D/wifipm_baseline" 2>/dev/null; }
    _w="$(_want)"; _ws="${_w%%\|*}"
    [ "$_n" = "$_ws" ] && { echo "wps|kept|$_w"; exit 0; }
    if _set "$_ws"; then true > "$D/wifipm_live" 2>/dev/null; echo "wps|set|$_w"
    else echo "wps|failed|$_w"; exit 1; fi ;;
  restore)
    [ -f "$D/wifipm_live" ] || { echo 'wps|restore|not_owned'; exit 0; }
    _b="$(cat "$D/wifipm_baseline" 2>/dev/null)"
    case "$_b" in on|off) _set "$_b" >/dev/null 2>&1 ;; esac
    rm -f "$D/wifipm_live" 2>/dev/null
    echo "wps|restore|${_b:-unknown}" ;;
  *) echo 'usage: asb_wifi_ps.sh probe|want|state|tick|restore' >&2; exit 2 ;;
esac
