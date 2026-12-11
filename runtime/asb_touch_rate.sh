#!/system/bin/sh
# Touch report rate through the maker's touch HAL (V66 test50, experimental, option
# touch_report_rate=off|game|extreme, off by default; owner decision 11.12.2026).
#
#   asb_touch_rate.sh probe     what the HAL's own Java stub offers (read-only, cached per boot)
#   asb_touch_rate.sh status    option, helper, stub, what ASB set and the HAL's read values
#   asb_touch_rate.sh apply     with the option on: game = the HAL's game mode on; extreme = that
#                               plus its extreme game report rate. Off = restore.
#   asb_touch_rate.sh restore   every call ASB made is answered with 0, newest first
#   asb_touch_rate.sh check     tweak passport: ok|game_mode or absent|<why> (read-only)
#
# OnePlus 15 (field test49/50): no report-rate node in sysfs or proc; the chip's only device node
# speaks the raw TouchComm protocol, which ASB never writes. The maker's touch HAL
# (vendor.oplus.hardware.touch.IOplusTouch/default) has gameMode and extremeGameReportRate. The
# Java part, asb.Touch in bin/asb_btcodec.dex, talks to it only through the HAL's generated stub
# found on the phone (real transaction codes and parameter types) and refuses any method that is
# not a one-int game-mode/report-rate setter. Without the stub nothing is sent. Applied at boot and
# when the setting changes; no loop, no polling. Higher touch report rates cost battery.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
D="${ASB_TR_DIR:-/data/adb/asb}"
SAVE="$D/touch_rate.save"
LOGF="$D/touch_rate.log"
CACHE="${ASB_TR_CACHE:-/dev/.asb/touch_hal}"
DEX="${ASB_TR_DEX:-$MODDIR/bin/asb_btcodec.dex}"
JAR_DIRS="${ASB_TR_JAR_DIRS:-/system/framework /system_ext/framework /product/framework /vendor/framework /odm/framework}"

_cfg() { grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'; }
_ap() {
  # ASB_TR_APP_PROCESS: host fixtures only (a fake runtime); never set on a device.
  if [ -n "${ASB_TR_APP_PROCESS:-}" ] && [ -x "$ASB_TR_APP_PROCESS" ]; then echo "$ASB_TR_APP_PROCESS"
  elif [ -x /system/bin/app_process64 ]; then echo /system/bin/app_process64
  elif [ -x /system/bin/app_process ]; then echo /system/bin/app_process
  fi
}
_ready() { [ -f "$DEX" ] && [ -n "$(_ap)" ]; }
# Framework jars that carry the stub's class name (dex inside system jars is stored uncompressed),
# at most four, so the Java part loads only those. Only jars whose names speak of the maker, the
# vendor or touch are read: the whole framework is hundreds of megabytes.
_jars() {
  for _d in $JAR_DIRS; do
    for _f in "$_d"/*oplus*.jar "$_d"/*touch*.jar "$_d"/vendor*.jar; do
      [ -f "$_f" ] || continue
      # shellcheck disable=SC2016
      grep -aqF 'Lvendor/oplus/hardware/touch/IOplusTouch$Stub;' "$_f" 2>/dev/null && echo "$_f"
    done
  done | awk '!seen[$0]++' | head -n 4
}
_j() { CLASSPATH="$DEX" "$(_ap)" /system/bin asb.Touch "$@" 2>/dev/null | tr -d '\r'; }
_log() {
  mkdir -p "$D" 2>/dev/null
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "$1" >> "$LOGF" 2>/dev/null
  [ "$(wc -l < "$LOGF" 2>/dev/null)" -gt 200 ] 2>/dev/null && { tail -n 100 "$LOGF" > "$LOGF.t" && mv -f "$LOGF.t" "$LOGF"; }
}

# probe output, cached in tmpfs for the boot (the stub does not change while the phone runs)
_probe() {
  if [ -s "$CACHE" ] && [ "${1:-}" != fresh ]; then cat "$CACHE"; return 0; fi
  _ready || { echo "helper=missing"; return 0; }
  # shellcheck disable=SC2046
  _o="$(_j probe $(_jars))"
  [ -n "$_o" ] || _o="helper=no_answer"
  mkdir -p "${CACHE%/*}" 2>/dev/null
  printf '%s\n' "$_o" > "$CACHE.$$" 2>/dev/null && mv -f "$CACHE.$$" "$CACHE" 2>/dev/null
  printf '%s\n' "$_o"
}
# _setter <game|extreme>: the HAL's setter for that step, as the stub names it (use=set only)
_setter() {
  _probe | sed -nE 's/^m=([A-Za-z0-9_]+)\((int|boolean)\)->[^ ]* code=-?[0-9]+ use=set$/\1/p' | while IFS= read -r _m; do
    _l="$(printf '%s' "$_m" | tr '[:upper:]' '[:lower:]')"
    case "$1:$_l" in
      extreme:*extreme*) echo "$_m" ;;
      game:*extreme*|game:*divided*) ;;
      game:*gamemode*) echo "$_m" ;;
    esac
  done | head -n 1
}
_set() { # method value
  # shellcheck disable=SC2046
  _j set "$1" "$2" $(_jars)
}
_saved() { [ -f "$SAVE" ] && grep -qx "$1" "$SAVE" 2>/dev/null; }

_restore() {
  [ -s "$SAVE" ] || { echo "result=off"; return 0; }
  _ready || { echo "result=helper_missing"; return 1; }
  _bad=0
  for _m in $(awk '{ l[NR] = $0 } END { for (i = NR; i >= 1; i--) print l[i] }' "$SAVE"); do
    case "$_m" in *[!A-Za-z0-9_]*|'') continue ;; esac
    _r="$(_set "$_m" 0 | head -n 1)"
    _log "restore $_m=0: ${_r:-no answer}"
    case "$_r" in result=ok*) ;; *) _bad=1 ;; esac
  done
  if [ "$_bad" = 0 ]; then rm -f "$SAVE"; echo "result=off"; else echo "result=partial"; return 1; fi
}

_apply() {
  _want="$(_cfg touch_report_rate)"
  case "$_want" in game|extreme) ;; *) _restore; return $? ;; esac
  _ready || { _log "apply $_want: helper missing"; echo "result=helper_missing"; return 1; }
  _p="$(_probe)"
  case "$_p" in *stub=found*) ;; *) _log "apply $_want: the touch HAL's Java stub is not on this phone - nothing sent"; echo "result=no_stub"; return 1 ;; esac
  case "$_p" in *service=ok*) ;; *) _log "apply $_want: touch HAL not reachable"; echo "result=no_service"; return 1 ;; esac
  _steps="game"; [ "$_want" = extreme ] && _steps="game extreme"
  # a step no longer wanted (extreme -> game) is answered with 0 first
  if [ "$_want" = game ]; then
    _xm="$(_setter extreme)"
    if [ -n "$_xm" ] && _saved "$_xm"; then
      _r="$(_set "$_xm" 0 | head -n 1)"; _log "apply game: $_xm=0: ${_r:-no answer}"
      case "$_r" in result=ok*) grep -vx "$_xm" "$SAVE" > "$SAVE.t" 2>/dev/null; mv -f "$SAVE.t" "$SAVE" ;; esac
    fi
  fi
  _done=0; _miss=""
  for _s in $_steps; do
    _m="$(_setter "$_s")"
    [ -n "$_m" ] || { _miss="${_miss:+$_miss,}$_s"; continue; }
    mkdir -p "$D" 2>/dev/null
    # the ledger first: a call that lands and a shell that dies still get answered with 0
    _saved "$_m" || printf '%s\n' "$_m" >> "$SAVE"
    _r="$(_set "$_m" 1 | head -n 1)"
    _log "apply $_want: $_m=1: ${_r:-no answer}"
    case "$_r" in result=ok*) _done=$((_done + 1)) ;; *) _miss="${_miss:+$_miss,}$_s" ;; esac
  done
  if [ -z "$_miss" ]; then echo "result=ok steps=$_done"; return 0; fi
  echo "result=partial missing=$_miss steps=$_done"; return 1
}

_status() {
  echo "option=$(_cfg touch_report_rate)"
  _ready || { echo "helper=missing"; return 0; }
  _p="$(_probe)"
  printf '%s\n' "$_p" | grep -E '^(stub|service|helper)=' | head -n 2
  echo "asb_set=$( [ -s "$SAVE" ] && tr '\n' ',' < "$SAVE" | sed 's/,$//' || echo none)"
  # the HAL's own read-outs (at most three, read-only)
  printf '%s\n' "$_p" | sed -nE 's/^m=([A-Za-z0-9_]+)\(\)->[^ ]* code=-?[0-9]+ use=read$/\1/p' | head -n 3 | while IFS= read -r _m; do
    # shellcheck disable=SC2046
    echo "read_$_m=$(_j get "$_m" $(_jars) | sed -n 's/^value=//p' | head -n 1)"
  done
}

_check() {
  _ready || { echo 'absent|helper_missing'; return 1; }
  _p="$(_probe)"
  case "$_p" in *stub=found*) ;; *) echo 'absent|no_stub'; return 1 ;; esac
  case "$_p" in *service=ok*) ;; *) echo 'absent|no_service'; return 1 ;; esac
  [ -n "$(_setter game)" ] || { echo 'absent|no_game_mode_setter'; return 1; }
  if [ -n "$(_setter extreme)" ]; then echo 'ok|game_mode,extreme'; else echo 'ok|game_mode'; fi
}

case "${1:-status}" in
  probe) _probe "${2:-}" ;;
  check) _check ;;
  status) _status ;;
  apply) _apply ;;
  restore) _restore ;;
  *) echo "usage: asb_touch_rate.sh probe|status|check|apply|restore" >&2; exit 2 ;;
esac
