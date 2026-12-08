#!/system/bin/sh
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_MT_CONF:-$MODDIR/config/governor.conf}"
STATE="${ASB_MT_STATE:-/data/adb/asb}"
LAST="$STATE/maintenance.last"
LOCK="$STATE/maintenance.lock"
PSY="${ASB_MT_PSY:-/sys/class/power_supply}"
SCREEN="${ASB_MT_SCREEN:-/dev/.asb/state}"
EVERY_S="${ASB_MT_EVERY_S:-259200}"
MIN_PCT="${ASB_MT_MIN_PCT:-50}"
ZRAM_OUT="${ASB_MT_ZRAM_OUT:-/dev/.asb/smart_zram_recomp.txt}"
AOT_LOG="${ASB_MT_AOT_LOG:-$STATE/zygisk_aot_log}"

_cfg() {
  awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" { v=$2; sub(/#.*/, "", v); gsub(/[[:space:]\r]/, "", v); print v; exit }' "$CONF" 2>/dev/null
}
_now() { case "${ASB_MT_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_MT_NOW" ;; esac; }
_hour() { case "${ASB_MT_HOUR:-}" in ''|*[!0-9]*) date +%H 2>/dev/null | sed 's/^0//' ;; *) echo "$ASB_MT_HOUR" ;; esac; }
_read() { head -n 1 "$1" 2>/dev/null | tr -d ' \r\n'; }
_plugged() {
  for _p in usb ac wireless dc; do [ "$(_read "$PSY/$_p/online")" = 1 ] && return 0; done
  case "$(_read "$PSY/battery/status")" in Charging|Full) return 0 ;; esac
  return 1
}
_capacity() {
  _c="$(_read "$PSY/battery/capacity")"
  case "$_c" in ''|*[!0-9]*) echo 0 ;; *) echo "$_c" ;; esac
}
_screen_off() {
  case "$(grep -m1 '^screen=' "$SCREEN" 2>/dev/null | cut -d= -f2)" in
    0) return 0 ;;
    1) return 1 ;;
  esac
  case "$(dumpsys deviceidle get screen 2>/dev/null)" in false|Asleep) return 0 ;; esac
  return 1
}
_still() {
  _screen_off || { echo screen_on; return 1; }
  _plugged || { echo unplugged; return 1; }
  return 0
}
_last_field() { sed -n "s/^$1=//p" "$LAST" 2>/dev/null | head -n 1; }
_has_fstrim() { sm 2>&1 | grep -q 'fstrim'; }

_record() {
  mkdir -p "$STATE" 2>/dev/null
  printf 'time=%s\nduration_s=%s\nresult=%s\nsteps=%s\nlast_done=%s\n' "$1" "$2" "$3" "$4" "$5" > "$LAST.tmp" 2>/dev/null \
    && mv -f "$LAST.tmp" "$LAST" 2>/dev/null
}

_run() {
  mkdir -p "$STATE" 2>/dev/null
  mkdir "$LOCK" 2>/dev/null || { echo 'maintenance|busy|'; return 0; }
  trap 'rmdir "$LOCK" 2>/dev/null' EXIT HUP INT TERM
  _t0="$(_now)"; _steps=""; _res=done; _prev_done="$(_last_field last_done)"
  _why="$(_still)" || _res="aborted_$_why"
  if [ "$_res" = done ]; then
    if _has_fstrim && sm fstrim >/dev/null 2>&1; then _steps="fstrim:requested"; else _steps="fstrim:unavailable"; fi
  fi
  if [ "$_res" = done ]; then
    _why="$(_still)" || _res="aborted_$_why"
  fi
  if [ "$_res" = done ] && [ -f "$MODDIR/runtime/asb_junk_cleanup.sh" ]; then
    _j="$(ASB_JUNK_KEEP_TRASH=1 sh "$MODDIR/runtime/asb_junk_cleanup.sh" run 2>/dev/null | sed -n 's/^junk_cleanup|result|state=\([a-z_]*\).*/\1/p' | tail -n 1)"
    _steps="$_steps,junk:${_j:-failed}"
    _why="$(_still)" || _res="aborted_$_why"
  fi
  if [ "$_res" = done ] && [ -f "$STATE/zygisk_aot" ] && [ -f "$MODDIR/runtime/asb_zygisk_aot.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_aot.sh" tick >/dev/null 2>&1
    _steps="$_steps,compile:tick"
    _why="$(_still)" || _res="aborted_$_why"
  fi
  _t1="$(_now)"
  _done="$_prev_done"
  [ "$_res" = done ] && _done="$_t1"
  _record "$_t0" "$(( _t1 - _t0 ))" "$_res" "${_steps#,}" "$_done"
  _tf="${ASB_TWEAK_EVENTS:-/dev/.asb/tweak_events.tsv}"
  { tail -n 499 "$_tf" 2>/dev/null; printf '%s\tmaint\tnight_run\t%s\t%s\n' "$_t1" "$(( _t1 - _t0 ))" "$_res"; } > "$_tf.tmp" 2>/dev/null && mv -f "$_tf.tmp" "$_tf" 2>/dev/null
  rmdir "$LOCK" 2>/dev/null
  trap - EXIT HUP INT TERM
  echo "maintenance|$_res|${_steps#,}"
}

_tick() {
  [ "$(_cfg night_maint_enable)" = 1 ] || { echo 'maintenance|idle|disabled'; return 0; }
  _d="$(_last_field last_done)"
  case "$_d" in ''|*[!0-9]*) _d=0 ;; esac
  [ $(( $(_now) - _d )) -ge "$EVERY_S" ] || { echo 'maintenance|idle|not_due'; return 0; }
  _h="$(_hour)"
  case "$_h" in 1|2|3|4|5) ;; *) echo 'maintenance|idle|not_night'; return 0 ;; esac
  [ "$(_capacity)" -ge "$MIN_PCT" ] || { echo 'maintenance|idle|battery_low'; return 0; }
  _still >/dev/null || { echo 'maintenance|idle|not_charging_screen_off'; return 0; }
  _run
}

_status() {
  printf 'enabled=%s\n' "$( [ "$(_cfg night_maint_enable)" = 1 ] && echo 1 || echo 0)"
  if [ -s "$LAST" ]; then cat "$LAST"; else echo 'result=never'; fi
  _z="$(head -n 1 "$ZRAM_OUT" 2>/dev/null)"
  [ -n "$_z" ] && printf 'zram=%s\n' "$_z"
  _a="$(tail -n 1 "$AOT_LOG" 2>/dev/null)"
  [ -n "$_a" ] && printf 'compile=%s\n' "$_a"
  true
}

case "${1:-status}" in
  tick) _tick ;;
  run) _run ;;
  status) _status ;;
  probe)
    command -v sm >/dev/null 2>&1 || { echo 'absent|no_storage_manager_command'; exit 1; }
    _has_fstrim || { echo 'absent|no_fstrim_command'; exit 1; }
    echo 'ok|fstrim_command'
    ;;
  *) echo 'usage: asb_maintenance.sh tick|run|status|probe' >&2; exit 2 ;;
esac
