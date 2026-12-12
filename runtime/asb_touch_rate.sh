#!/system/bin/sh
# Touch report rate through the maker's touch HAL (V66 test50/51, experimental, option
# touch_report_rate=off|save|game|extreme, off by default; owner decisions 11.12.2026).
# save (owner 12.12): every supported node at 0 - game mode, high frame and report-rate mode off,
# so the driver stays at its normal rate after something raised it. The HAL's stub offers no rate
# below the normal one (setIdleFreq lives only in the native service).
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
# D12 (field test52, OnePlus 15, hbp5 touch service): node 26 is not supported there; the HAL does
# support flags 182 and 184, which newer LineageOS-based trees (AxionOS hardware/oplus) use for high
# touch polling: 184 HIGH_FRAME_ENABLE ("1"/"0") and 182 REPORT_RATE mode ("3" on, "0" off). Where
# node 26 is not usable: game = 184 on (or 182 mode 3 when only 182 is there); extreme = both. The
# mode each node had goes to the ledger (node<N>=<v>) before its first write; off writes them back.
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
_want_lvl() { case "$1" in save) echo 0 ;; game) echo 1 ;; extreme) echo c ;; esac; }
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
# the whole read-back line of a node (184 reads "high_frame_value: N", with spaces)
_pl() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }
# a node's level as ASB writes it: 26 in hex letters (_lvl); 184 0/1 from "high_frame_value:";
# 182 the decimal mode 0..15; anything else '?'
_nlvl() {
  case "$1" in
    26) _lvl "$2" ;;
    184) case "$2" in
        *high_frame_value:*) _x="$(printf '%s' "${2#*high_frame_value:}" | tr -d ' ' | cut -c1)" ;;
        *) _x="$(printf '%s' "$2" | sed -n 's/^\([01]\).*/\1/p')"; case "$2" in [01][0-9]*) _x='' ;; esac ;;
      esac
      case "$_x" in 0|1) echo "$_x" ;; *) echo '?' ;; esac ;;
    182) _x="$(printf '%s' "$2" | sed -n 's/^\([0-9][0-9]*\).*/\1/p')"
      case "$_x" in [0-9]|1[0-5]) echo "$_x" ;; *) echo '?' ;; esac ;;
  esac
}
# the newer nodes this HAL supports (182/184): support 1 and a readable level
_newer() {
  for _n in 184 182; do
    [ "$(_pv "node${_n}_support" "$1")" = 1 ] || continue
    [ "$(_nlvl "$_n" "$(_pl "node$_n" "$1")")" = '?' ] && continue
    echo "$_n"
  done
}
# the plan for the wanted option: "<node>=<value>" per line, or a reason (exit 1)
_plan() {
  _why="$(_usable "$1")" && { echo "26=$(_want_lvl "$2")"; return 0; }
  [ "$_why" = node_unsupported ] || { echo "$_why"; return 1; }
  _nw="$(_newer "$1" | tr '\n' ' ')"
  case "$2:$_nw" in
    *:) echo node_unsupported; return 1 ;;
    save:*) for _n in $_nw; do echo "$_n=0"; done ;;
    game:*184*) echo 184=1 ;;
    game:*) echo 182=3 ;;
    extreme:*) case "$_nw" in *182*) echo 182=3 ;; esac; case "$_nw" in *184*) echo 184=1 ;; esac ;;
  esac
}
# shellcheck disable=SC2046
_get() { _j get "${1:-26}" $(_jars) | sed -n 's/^value=//p' | head -n 1; }
# shellcheck disable=SC2046
_set() { _j set "${2:-26}" "$1" $(_jars) | head -n 1; }
# the ledger: node<N>=<level the phone had>, one line per node ASB wrote
_ledger() { [ -f "$SAVE" ] && sed -n "s/^node${1:-26}=\([0-9a-c][0-9]\{0,1\}\)$/\1/p" "$SAVE" | head -n 1; }
_lednodes() { [ -f "$SAVE" ] && grep -E '^node(26|182|184)=[0-9a-c][0-9]?$' "$SAVE" | sed 's/^node//; s/=.*//'; }
_leddrop() { [ -f "$SAVE" ] && { grep -v "^node$1=" "$SAVE" > "$SAVE.t"; mv -f "$SAVE.t" "$SAVE"; [ -s "$SAVE" ] || rm -f "$SAVE"; }; }

# give back the level of each ledger node not in $1 (a space list of nodes to keep); 0 if all came back
_giveback() {
  _rc=0
  for _n in $(_lednodes); do
    case " $1 " in *" $_n "*) continue ;; esac
    _o="$(_ledger "$_n")"
    _r="$(_set "$_o" "$_n")"
    _log "restore node$_n=$_o: ${_r:-no answer}"
    case "$_r" in result=ok*) _leddrop "$_n" ;; *) _rc=1 ;; esac
  done
  return $_rc
}

_restore() {
  [ -s "$SAVE" ] || { echo "result=off"; return 0; }
  # a ledger from test50 (method names; that build never found a setter, so it sent nothing)
  [ -n "$(_lednodes)" ] || { rm -f "$SAVE"; _log "restore: old ledger without a node level dropped"; echo "result=off"; return 0; }
  _ready || { echo "result=helper_missing"; return 1; }
  if _giveback ""; then rm -f "$SAVE"; echo "result=off"; else echo "result=partial"; return 1; fi
}

_apply() {
  _want="$(_cfg touch_report_rate)"
  case "$_want" in save|game|extreme) ;; *) _restore; return $? ;; esac
  _ready || { _log "apply $_want: helper missing"; echo "result=helper_missing"; return 1; }
  _p="$(_probe)"
  _pn="$(_plan "$_p" "$_want")" || { _log "apply $_want: $_pn - nothing sent"; echo "result=$_pn"; return 1; }
  _keep="$(printf '%s\n' "$_pn" | sed 's/=.*//' | tr '\n' ' ')"
  # a node an earlier choice wrote and this one does not (extreme -> game) gets its level back
  _giveback "$_keep"
  mkdir -p "$D" 2>/dev/null
  _ok=1; _sets=''; _rbs=''
  for _e in $_pn; do
    _n="${_e%%=*}"; _v="${_e#*=}"
    # the ledger first: the level the phone had, so off/uninstall gives exactly that back
    if [ -z "$(_ledger "$_n")" ]; then
      _o="$(_nlvl "$_n" "$(_get "$_n")")"
      case "$_n:$_o" in 26:0|26:1|26:b|26:c|184:0|184:1|182:[0-9]|182:1[0-5]) ;; *) _o=0 ;; esac
      printf 'node%s=%s\n' "$_n" "$_o" >> "$SAVE"
    fi
    _r="$(_set "$_v" "$_n")"
    _rb="$(_nlvl "$_n" "$(_get "$_n")")"
    _log "apply $_want: node$_n=$_v: ${_r:-no answer} readback=$_rb"
    case "$_r" in result=ok*) ;; *) _ok=0 ;; esac
    _sets="$_sets${_sets:+,}$_n:$_v"; _rbs="$_rbs${_rbs:+,}$_n:$_rb"
  done
  if [ "$_keep" = "26 " ]; then
    [ "$_ok" = 1 ] && { echo "result=ok level=$_v readback=$_rb"; return 0; }
    echo "result=failed level=$_v"; return 1
  fi
  [ "$_ok" = 1 ] && { echo "result=ok nodes=$_sets readback=$_rbs"; return 0; }
  echo "result=failed nodes=$_sets"; return 1
}

_status() {
  echo "option=$(_cfg touch_report_rate)"
  _ready || { echo "helper=missing"; return 0; }
  _p="$(_probe)"
  printf '%s\n' "$_p" | grep -E '^(stub|service|helper|api)=' | head -n 3
  _as=''
  for _n in $(_lednodes); do _as="$_as${_as:+,}node$_n (was $(_ledger "$_n"))"; done
  echo "asb_set=${_as:-none}"
  if _usable "$_p" >/dev/null; then
    _lv="$(_get)"
    echo "live=$(_lvl "$_lv") (${_lv:-no answer})"
  else
    _lv=''
    for _n in $(_newer "$_p"); do _lv="$_lv${_lv:+,}$_n:$(_nlvl "$_n" "$(_get "$_n")")"; done
    [ -z "$_lv" ] || echo "live=$_lv"
  fi
}

# the tweak check asks the HAL afresh (it runs once per firmware/passport or on "Check again")
_check() {
  _ready || { echo 'absent|helper_missing'; return 1; }
  _p="$(_probe fresh)"
  _why="$(_plan "$_p" extreme)" || { echo "absent|$_why"; return 1; }
  case "$_why" in
    26=*) echo 'ok|game_switch' ;;
    *182*184*|*184*182*) echo 'ok|report_rate+high_frame' ;;
    *184*) echo 'ok|high_frame' ;;
    *) echo 'ok|report_rate' ;;
  esac
}

case "${1:-status}" in
  probe) _probe "${2:-}" ;;
  check) _check ;;
  status) _status ;;
  apply) _apply ;;
  restore) _restore ;;
  *) echo "usage: asb_touch_rate.sh probe|status|check|apply|restore" >&2; exit 2 ;;
esac
