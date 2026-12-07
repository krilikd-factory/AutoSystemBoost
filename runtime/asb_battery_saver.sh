#!/system/bin/sh
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_BS_CONF:-$MODDIR/config/governor.conf}"
STATE="${ASB_BS_STATE:-/data/adb/asb}"
LEDGER="$STATE/battery_saver.ledger"
[ -r "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"

_cfg() {
  awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" { v=$2; sub(/#.*/, "", v); gsub(/[[:space:]\r]/, "", v); print v; exit }' "$CONF" 2>/dev/null
}
_now() {
  case "$(asb_set_get global low_power 2>/dev/null)" in 1) echo 1 ;; *) echo 0 ;; esac
}
_set() {
  cmd power set-mode "$1" >/dev/null 2>&1 || settings put global low_power "$1" >/dev/null 2>&1
  [ "$(_now)" = "$1" ]
}
_enter() {
  [ "$(_cfg auto_battery_saver)" = 1 ] || { echo 'saver|off|disabled'; return 0; }
  [ -f "$LEDGER" ] && { echo 'saver|holding|asb'; return 0; }
  [ "$(_now)" = 1 ] && { echo 'saver|untouched|user_on'; return 0; }
  if ! _set 1; then
    [ "$(_now)" = 1 ] && _set 0
    echo 'saver|failed|readback'
    return 1
  fi
  mkdir -p "$STATE" 2>/dev/null
  printf 'owned=1\ntime=%s\n' "$(date +%s 2>/dev/null)" > "$LEDGER" 2>/dev/null || {
    _set 0
    echo 'saver|failed|ledger'
    return 1
  }
  echo 'saver|on|asb'
}
_leave() {
  [ -f "$LEDGER" ] || { echo 'saver|untouched|not_owned'; return 0; }
  if [ "$(_now)" = 1 ]; then
    _set 0 || { echo 'saver|restore_failed|readback'; return 1; }
    rm -f "$LEDGER" 2>/dev/null
    echo 'saver|off|restored'
    return 0
  fi
  rm -f "$LEDGER" 2>/dev/null
  echo 'saver|released|user_changed'
}
_probe() {
  cmd power 2>&1 | grep -q 'set-mode' || { echo 'absent|no_power_set_mode'; return 1; }
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_probe.sh" spec 'setting:global:low_power:0'
}

case "${1:-status}" in
  enter) _enter ;;
  leave) _leave ;;
  apply)
    if [ "$(_cfg auto_battery_saver)" != 1 ]; then _leave
    elif [ -f "$STATE/auto_battery_origin" ]; then _enter
    else echo 'saver|idle|waiting_for_low_battery'; fi
    ;;
  status)
    printf 'enabled=%s\nowned=%s\nlow_power=%s\n' "$( [ "$(_cfg auto_battery_saver)" = 1 ] && echo 1 || echo 0)" \
      "$( [ -f "$LEDGER" ] && echo 1 || echo 0)" "$(_now)"
    ;;
  probe) _probe ;;
  *) echo 'usage: asb_battery_saver.sh enter|leave|apply|status|probe' >&2; exit 2 ;;
esac
