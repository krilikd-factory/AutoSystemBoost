#!/system/bin/sh
# Touch report rate through the maker's touch HAL (V66 test50/51, experimental, option
# touch_report_rate=off|game|extreme, off by default; owner decisions 11.12.2026).
#
#   asb_touch_rate.sh probe     what the HAL's own Java stub offers and the game switch's level
#                               (read-only, cached per boot and per build of the Java part)
#   asb_touch_rate.sh status    option, stub, service, what ASB set and the live level
#   asb_touch_rate.sh apply     game = the touch driver's game switch on (level 1); extreme = its
#                               extreme game level (0xc). Off = restore.
#   asb_touch_rate.sh restore   the level the phone had before ASB is written back
#   asb_touch_rate.sh check     tweak passport: ok|game_switch or absent|<why> (read-only)
#
# OnePlus 15 (field test49/50): no report-rate node in sysfs or proc; the chip's only device node
# speaks the raw TouchComm protocol, which ASB never writes. Field test50: the phone's Java stub of
# the maker's touch HAL (vendor.oplus.hardware.touch.IOplusTouch/default) has no game-mode call; it
# is a gateway to the touch driver's nodes (isTouchNodeSupport / touchReadNodeFile /
# touchWriteNodeFile). LineageOS switches "high touch polling rate" on these phones the same way:
# node 26 (game_switch_enable), touch IC 0. The Java part, asb.Touch in bin/asb_btcodec.dex, uses
# only the HAL's generated stub found on the phone and refuses any other node or value. Without the
# stub nothing is sent. Applied at boot and when the setting changes; no loop, no polling. A game
# that ends can switch the driver's game mode off again (the phone's own game assistant writes the
# same node); status and asbdiag show the live level. Higher touch report rates cost battery.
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

# probe output, cached in tmpfs for the boot (the stub does not change while the phone runs).
# The cache names the Java part it came from: an update installed without a reboot (test50 ->
# test51 field case) must not answer with the old build's probe.
_dexkey() { cksum < "$DEX" 2>/dev/null | awk '{print $1}'; }
_probe() {
  if [ -s "$CACHE" ] && [ "${1:-}" != fresh ] && [ "$(head -n 1 "$CACHE")" = "dex=$(_dexkey)" ]; then
    sed 1d "$CACHE"; return 0
  fi
  _ready || { echo "helper=missing"; return 0; }
  # shellcheck disable=SC2046
  _o="$(_j probe $(_jars))"
  [ -n "$_o" ] || _o="helper=no_answer"
  # cached only once it is final: a HAL not up yet early in boot is asked again next time
  case "$_o" in *stub=missing*|*service=ok*)
    mkdir -p "${CACHE%/*}" 2>/dev/null
    printf 'dex=%s\n%s\n' "$(_dexkey)" "$_o" > "$CACHE.$$" 2>/dev/null && mv -f "$CACHE.$$" "$CACHE" 2>/dev/null ;;
  esac
  printf '%s\n' "$_o"
}
_pv() { printf '%s\n' "$2" | sed -n "s/^$1=\([^ ]*\).*/\1/p" | head -n 1; }
# the driver prints its level in decimal ("12, high_frame_support:..."); writes take hex
_lvl() {
  case "$(printf '%s' "$1" | sed -n 's/^\([0-9][0-9]*\).*/\1/p')" in
    0) echo 0 ;; 1) echo 1 ;; 11) echo b ;; 12) echo c ;; '') echo '?' ;; *) echo other ;;
  esac
}
_want_lvl() { case "$1" in game) echo 1 ;; extreme) echo c ;; esac; }
# node 26 usable: the stub has the node calls, the service answers, and the HAL says the node is
# supported or reads it back as a number
_usable() {
  case "$1" in *stub=found*) ;; *) echo no_stub; return 1 ;; esac
  case "$1" in *service=ok*) ;; *) echo no_service; return 1 ;; esac
  [ "$(_pv api "$1")" = node ] || { echo no_node_api; return 1; }
  _su="$(_pv node26_support "$1")"; _nv="$(_pv node26 "$1")"
  case "$_su" in [1-9]*) return 0 ;; esac
  case "$_nv" in [0-9]*) return 0 ;; esac
  echo node_unsupported; return 1
}
# shellcheck disable=SC2046
_get() { _j get 26 $(_jars) | sed -n 's/^value=//p' | head -n 1; }
# shellcheck disable=SC2046
_set() { _j set 26 "$1" $(_jars) | head -n 1; }
_ledger() { [ -f "$SAVE" ] && sed -n 's/^node26=\([01bc]\)$/\1/p' "$SAVE" | head -n 1; }

_restore() {
  [ -s "$SAVE" ] || { echo "result=off"; return 0; }
  _o="$(_ledger)"
  # a ledger from test50 (method names; that build never found a setter, so it sent nothing)
  [ -n "$_o" ] || { rm -f "$SAVE"; _log "restore: old ledger without a node level dropped"; echo "result=off"; return 0; }
  _ready || { echo "result=helper_missing"; return 1; }
  _r="$(_set "$_o")"
  _log "restore node26=$_o: ${_r:-no answer}"
  case "$_r" in result=ok*) rm -f "$SAVE"; echo "result=off" ;; *) echo "result=partial"; return 1 ;; esac
}

_apply() {
  _want="$(_cfg touch_report_rate)"
  case "$_want" in game|extreme) ;; *) _restore; return $? ;; esac
  _ready || { _log "apply $_want: helper missing"; echo "result=helper_missing"; return 1; }
  _p="$(_probe)"
  _why="$(_usable "$_p")" || { _log "apply $_want: $_why - nothing sent"; echo "result=$_why"; return 1; }
  _v="$(_want_lvl "$_want")"
  mkdir -p "$D" 2>/dev/null
  # the ledger first: the level the phone had, so off/uninstall gives exactly that back
  if [ -z "$(_ledger)" ]; then
    _o="$(_lvl "$(_get)")"
    case "$_o" in 0|1|b|c) ;; *) _o=0 ;; esac
    printf 'node26=%s\n' "$_o" > "$SAVE"
  fi
  _r="$(_set "$_v")"
  _rb="$(_lvl "$(_get)")"
  _log "apply $_want: node26=$_v: ${_r:-no answer} readback=$_rb"
  case "$_r" in
    result=ok*) echo "result=ok level=$_v readback=$_rb"; return 0 ;;
    *) echo "result=failed level=$_v"; return 1 ;;
  esac
}

_status() {
  echo "option=$(_cfg touch_report_rate)"
  _ready || { echo "helper=missing"; return 0; }
  _p="$(_probe)"
  printf '%s\n' "$_p" | grep -E '^(stub|service|helper|api)=' | head -n 3
  _o="$(_ledger)"
  echo "asb_set=$( [ -n "$_o" ] && echo "node26 (was $_o)" || echo none)"
  if _usable "$_p" >/dev/null; then
    _lv="$(_get)"
    echo "live=$(_lvl "$_lv") (${_lv:-no answer})"
  fi
}

# the tweak check asks the HAL afresh (it runs once per firmware/passport or on "Check again")
_check() {
  _ready || { echo 'absent|helper_missing'; return 1; }
  _why="$(_usable "$(_probe fresh)")" || { echo "absent|$_why"; return 1; }
  echo 'ok|game_switch'
}

case "${1:-status}" in
  probe) _probe "${2:-}" ;;
  check) _check ;;
  status) _status ;;
  apply) _apply ;;
  restore) _restore ;;
  *) echo "usage: asb_touch_rate.sh probe|status|check|apply|restore" >&2; exit 2 ;;
esac
