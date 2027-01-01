#!/system/bin/sh
# Plan B2 and B6 (07.12.2026): charging pause in games / when hot, and quiet charging at night.
#
# Owner decision: only behind a probe and only through standard power-supply nodes of the
# Linux power-supply class; no vendor path is guessed and no thermal or charging limit of the
# firmware is lifted. Both features only ever take charging DOWN: a pause stops the battery
# taking charge while the charger keeps powering the phone, quiet charging lowers the charge
# current. Neither raises anything above what the phone chose.
#
#   B2 node: <battery>/charge_behaviour (kernel ABI: auto | inhibit-charge | force-discharge).
#      Only "inhibit-charge" is ever written, never force-discharge. charging_enabled is not
#      used: it is the night charge limit's switch, and two owners on one node could leave a
#      pause behind.
#   B6 node: <battery>/constant_charge_current (microamps), only written lower than it reads.
#
#   probe-pause | probe-quiet    passport probes: the node is there and writable, and the live
#                                test recorded on this phone passed. Without a recorded test
#                                and on the charger, the probe runs the test (10 s, then the
#                                original value is written back).
#   test-pause | test-quiet      the live test itself (needs the charger)
#   tick                         from the two-minute pass: hold or release per the settings
#   restore                      give back every value ASB still owns (Off, uninstall)
#   status                       what is held now and the recorded tests
#   quiet-check                  B6 node, live test and hold, read only (Smart class quiet_charge_night)
#
# Smart class quiet_charge_night: while night_quiet_charge is off, the desk's grant file
# smart_auth/quiet_charge (start=HHMM, end=HHMM from the learned night) is the quiet window.
case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_CX_CONF:-$MODDIR/config/governor.conf}"
PSY="${ASB_CX_PSY:-/sys/class/power_supply/battery}"
STATE="${ASB_CX_STATE:-/data/adb/asb}"
STATE_FILE="${ASB_STATE_FILE:-/dev/.asb/state}"
WAIT="${ASB_CX_WAIT:-10}"
HOT="${ASB_CX_HOT:-400}"
COOL="${ASB_CX_COOL:-380}"
PL="$STATE/charge_pause.ledger"
QL="$STATE/charge_quiet.ledger"
TESTS="$STATE/charge_extra.tests"
SQ="${ASB_CX_SMART:-$STATE/smart_auth/quiet_charge}"
BN="$PSY/charge_behaviour"
QN="$PSY/constant_charge_current"

# V68: a pass did this with four processes a setting and two a node; a setting is one now and a
# node's first line is the shell's own read.
_cfg() { awk -v k="$1" '{ l = $0; sub(/^[ \t]+/, "", l) } index(l, k "=") == 1 { sub(/.*=/, "", l); gsub(/[ \r]/, "", l); print l; exit }' "$CONF" 2>/dev/null; }
_cxcr="$(printf '\r')"
_rd() {
  _rdl=""; [ -r "$1" ] || return 0
  { IFS= read -r _rdl < "$1"; } 2>/dev/null
  case "$_rdl" in '') return 0 ;; *"$_cxcr"*) _rdl="$(printf '%s\n' "$_rdl" | tr -d '\r')" ;; esac
  echo "$_rdl"
}
_num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
_abs() { case "$1" in -*) echo "${1#-}" ;; *) echo "$1" ;; esac; }
_now() { date +%s 2>/dev/null || echo 0; }
# Eternal log plan C5: one row of the shared tweak event journal (time, tweak, event, value, result).
_tev() {
  _tf="${ASB_TWEAK_EVENTS:-/dev/.asb/tweak_events.tsv}"
  { tail -n 499 "$_tf" 2>/dev/null; printf '%s\t%s\t%s\t%s\t%s\n' "$(date +%s 2>/dev/null)" "$1" "$2" "${3:--}" "${4:-ok}"; } > "$_tf.tmp" 2>/dev/null && mv -f "$_tf.tmp" "$_tf" 2>/dev/null
  return 0
}
_fp() { getprop ro.build.fingerprint 2>/dev/null | cksum | awk '{print $1}'; }
_charging() { case "$(_rd "$PSY/status")" in Charging|Full) return 0 ;; esac; return 1; }
_plugged() {
  for _pu in "${PSY%/*}"/usb/online "${PSY%/*}"/ac/online "${PSY%/*}"/wireless/online; do
    [ "$(_rd "$_pu")" = 1 ] && return 0
  done
  _charging
}
_bh_cur() { _rd "$BN" | sed -n 's/.*\[\([a-z-]*\)\].*/\1/p'; }
_bh_val() { _c="$(_bh_cur)"; [ -n "$_c" ] && echo "$_c" || _rd "$BN"; }
_test_ok() { awk -F'|' -v k="$1" -v fp="$(_fp)" '$1==k && $2=="holds" && $4==fp {f=1} END {exit !f}' "$TESTS" 2>/dev/null; }
_test_rec() {
  mkdir -p "$STATE" 2>/dev/null
  { grep -v "^$1|" "$TESTS" 2>/dev/null; printf '%s|%s|%s|%s\n' "$1" "$2" "$(_now)" "$(_fp)"; } > "$TESTS.tmp" 2>/dev/null && mv -f "$TESTS.tmp" "$TESTS"
}

# --- B2 ------------------------------------------------------------------------------------
_pause_node_ok() {
  [ -r "$BN" ] || { echo 'absent|no_charge_behaviour'; return 1; }
  case "$(_rd "$BN")" in *inhibit-charge*) : ;; *) echo 'absent|no_inhibit_charge'; return 1 ;; esac
  [ -w "$BN" ] || { echo 'rejected|read_only'; return 1; }
  return 0
}
_test_pause() {
  _pause_node_ok || return 1
  _charging || { echo 'absent|needs_charger'; return 1; }
  _tp_orig="$(_bh_val)"; _tp_cap="$(_rd "$PSY/capacity")"
  echo inhibit-charge > "$BN" 2>/dev/null
  sleep "$WAIT"
  _tp_st="$(_rd "$PSY/status")"; _tp_back="$(_bh_val)"; _tp_cap2="$(_rd "$PSY/capacity")"
  echo "$_tp_orig" > "$BN" 2>/dev/null
  [ "$(_bh_val)" = "$_tp_orig" ] || { _test_rec pause restore_failed; echo 'restore_failed|charge_behaviour'; return 1; }
  [ "$_tp_back" = inhibit-charge ] || { _test_rec pause not_kept; echo 'mismatch|not_kept'; return 1; }
  case "$_tp_st" in
    'Not charging') : ;;
    Discharging) _test_rec pause discharges; echo 'rejected|discharges_on_charger'; return 1 ;;
    *) _test_rec pause no_effect; echo 'rejected|kept_charging'; return 1 ;;
  esac
  if _num "$_tp_cap" && _num "$_tp_cap2" && [ "$_tp_cap2" -lt "$_tp_cap" ]; then
    _test_rec pause discharges; echo 'rejected|discharges_on_charger'; return 1
  fi
  _test_rec pause holds
  echo 'ok|pause_holds'
}
_probe_pause() {
  _pause_node_ok || return 1
  _test_ok pause && { echo 'ok|pause_holds'; return 0; }
  _r="$(awk -F'|' -v fp="$(_fp)" '$1=="pause" && $4==fp {print $2}' "$TESTS" 2>/dev/null)"
  case "$_r" in ''|restore_failed) _test_pause; return $? ;; esac
  echo "rejected|$_r"; return 1
}
_pause_want() {
  _m="$(_cfg charge_pause)"
  case "$_m" in game|heat|both) : ;; *) return 1 ;; esac
  _plugged || return 1
  if [ "$_m" != heat ]; then
    _h="$(grep -m1 '^smart_app_hint=' "$STATE_FILE" 2>/dev/null | cut -d= -f2)"
    _num "$_h" && [ "$_h" -ge 4 ] && { echo game; return 0; }
  fi
  if [ "$_m" != game ]; then
    _t="$(_rd "$PSY/temp")"
    if _num "$_t"; then
      [ "$_t" -ge "$HOT" ] && { echo heat; return 0; }
      [ -f "$PL" ] && grep -q '|heat|' "$PL" 2>/dev/null && [ "$_t" -gt "$COOL" ] && { echo heat; return 0; }
    fi
  fi
  return 1
}
_pause_release() {
  [ -f "$PL" ] || { echo 'pause|idle|not_held'; return 0; }
  IFS='|' read -r _pr_orig _pr_w _pr_why _pr_t _pr_cap < "$PL"
  if [ "$(_bh_val)" = "$_pr_w" ]; then
    echo "$_pr_orig" > "$BN" 2>/dev/null
    [ "$(_bh_val)" = "$_pr_orig" ] || { echo 'pause|restore_failed|readback'; return 1; }
    rm -f "$PL"; _tev charge pause_end "$(( $(_now) - ${_pr_t:-0} ))" ok; echo "pause|released|$_pr_why"; return 0
  fi
  rm -f "$PL"; echo 'pause|released|changed_elsewhere'
}
_pause_tick() {
  if [ -f "$PL" ]; then
    IFS='|' read -r _pt_orig _pt_w _pt_why _pt_t _pt_cap < "$PL"
    _pt_c="$(_rd "$PSY/capacity")"
    # Fail-safe: the battery lost charge while paused on the charger. Release and record it,
    # so the probe hides the feature on this phone.
    if _num "$_pt_cap" && _num "$_pt_c" && [ "$_pt_c" -le $((_pt_cap - 2)) ]; then
      _pause_release >/dev/null; _test_rec pause discharges; echo 'pause|released|discharged'; return 0
    fi
  fi
  if _why="$(_pause_want)" && _test_ok pause && [ ! -f "$STATE/night_charge.ledger" ]; then
    [ -f "$PL" ] && { echo "pause|held|$_why"; return 0; }
    _pause_node_ok >/dev/null || { echo 'pause|idle|no_node'; return 0; }
    _o="$(_bh_val)"
    [ "$_o" = inhibit-charge ] && { echo 'pause|idle|already_inhibited'; return 0; }
    mkdir -p "$STATE" 2>/dev/null
    printf '%s|inhibit-charge|%s|%s|%s\n' "$_o" "$_why" "$(_now)" "$(_rd "$PSY/capacity")" > "$PL" || return 1
    echo inhibit-charge > "$BN" 2>/dev/null
    if [ "$(_bh_val)" != inhibit-charge ]; then rm -f "$PL"; echo 'pause|failed|readback'; return 1; fi
    _tev charge pause_start "$(_rd "$PSY/temp")" "$_why"; echo "pause|held|$_why"; return 0
  fi
  _pause_release
}

# --- B6 ------------------------------------------------------------------------------------
_quiet_node_ok() {
  [ -r "$QN" ] || { echo 'absent|no_constant_charge_current'; return 1; }
  _num "$(_rd "$QN")" || { echo 'absent|unreadable'; return 1; }
  [ -w "$QN" ] || { echo 'rejected|read_only'; return 1; }
  return 0
}
_quiet_target() {
  _qc="$(_rd "$QN")"; _qm="$(_rd "${QN}_max")"
  _num "$_qm" && [ "$_qm" -gt 0 ] || _qm="$_qc"
  _qt=$((_qm / 2)); [ "$_qt" -ge 1000000 ] || _qt=1000000
  [ "$_qt" -lt "$_qc" ] && echo "$_qt"
}
_test_quiet() {
  _quiet_node_ok || return 1
  _charging || { echo 'absent|needs_charger'; return 1; }
  _tq_orig="$(_rd "$QN")"; _tq_t="$(_quiet_target)" || { _test_rec quiet already_low; echo 'rejected|already_low'; return 1; }
  _tq_i0="$(_abs "$(_rd "$PSY/current_now")")"
  echo "$_tq_t" > "$QN" 2>/dev/null
  sleep "$WAIT"
  _tq_back="$(_rd "$QN")"; _tq_i1="$(_abs "$(_rd "$PSY/current_now")")"
  echo "$_tq_orig" > "$QN" 2>/dev/null
  [ "$(_rd "$QN")" = "$_tq_orig" ] || { _test_rec quiet restore_failed; echo 'restore_failed|constant_charge_current'; return 1; }
  [ "$_tq_back" = "$_tq_t" ] || { _test_rec quiet not_kept; echo 'mismatch|not_kept'; return 1; }
  if ! _num "$_tq_i0" || ! _num "$_tq_i1" || [ "$_tq_i0" -le 0 ] || [ $((_tq_i1 * 10)) -gt $((_tq_i0 * 8)) ]; then
    _test_rec quiet no_effect; echo 'rejected|current_unchanged'; return 1
  fi
  _test_rec quiet holds
  echo 'ok|quiet_holds'
}
_probe_quiet() {
  _quiet_node_ok || return 1
  _test_ok quiet && { echo 'ok|quiet_holds'; return 0; }
  _r="$(awk -F'|' -v fp="$(_fp)" '$1=="quiet" && $4==fp {print $2}' "$TESTS" 2>/dev/null)"
  case "$_r" in ''|restore_failed) _test_quiet; return $? ;; esac
  echo "rejected|$_r"; return 1
}
_hm2m() { echo $(( 1${1%??} % 100 * 60 + 1${1#??} % 100 )); }
_smart_q() { [ "$(_cfg night_quiet_charge)" != 1 ] && [ -f "$SQ" ]; }
_in_night() {
  if _smart_q; then
    _qs="$(sed -n 's/^start=//p' "$SQ" | head -n 1)"; _qe="$(sed -n 's/^end=//p' "$SQ" | head -n 1)"
    _qn="${ASB_CX_HHMM:-$(date +%H%M 2>/dev/null)}"
    case "$_qs:$_qe:$_qn" in [0-2][0-9][0-5][0-9]:[0-2][0-9][0-5][0-9]:[0-2][0-9][0-5][0-9]) ;; *) return 1 ;; esac
    _qs="$(_hm2m "$_qs")"; _qe="$(_hm2m "$_qe")"; _qn="$(_hm2m "$_qn")"
    if [ "$_qs" -le "$_qe" ]; then [ "$_qn" -ge "$_qs" ] && [ "$_qn" -lt "$_qe" ]
    else [ "$_qn" -ge "$_qs" ] || [ "$_qn" -lt "$_qe" ]; fi
    return
  fi
  _qs="$(_cfg night_quiet_hour_start)"; _qe="$(_cfg night_quiet_hour_end)"
  _num "$_qs" || _qs=23; _num "$_qe" || _qe=6
  _hr="${ASB_CX_HOUR:-$(date +%H 2>/dev/null)}"; _hr="${_hr#0}"; _num "$_hr" || _hr=0
  # The last hour before the end of quiet hours charges at full speed again.
  _qe1=$(( (_qe + 23) % 24 ))
  if [ "$_qs" -le "$_qe1" ]; then [ "$_hr" -ge "$_qs" ] && [ "$_hr" -lt "$_qe1" ]
  else [ "$_hr" -ge "$_qs" ] || [ "$_hr" -lt "$_qe1" ]; fi
}
_quiet_release() {
  [ -f "$QL" ] || { echo 'quiet|idle|not_held'; return 0; }
  IFS='|' read -r _qr_orig _qr_w _qr_t < "$QL"
  if [ "$(_rd "$QN")" = "$_qr_w" ]; then
    echo "$_qr_orig" > "$QN" 2>/dev/null
    [ "$(_rd "$QN")" = "$_qr_orig" ] || { echo 'quiet|restore_failed|readback'; return 1; }
    rm -f "$QL"; echo 'quiet|released|restored'; return 0
  fi
  rm -f "$QL"; echo 'quiet|released|changed_elsewhere'
}
_quiet_tick() {
  if { [ "$(_cfg night_quiet_charge)" = 1 ] || _smart_q; } && _plugged && _in_night && _test_ok quiet; then
    [ -f "$QL" ] && { echo 'quiet|held|night'; return 0; }
    _quiet_node_ok >/dev/null || { echo 'quiet|idle|no_node'; return 0; }
    _qo="$(_rd "$QN")"; _qw="$(_quiet_target)" || { echo 'quiet|idle|already_low'; return 0; }
    mkdir -p "$STATE" 2>/dev/null
    printf '%s|%s|%s\n' "$_qo" "$_qw" "$(_now)" > "$QL" || return 1
    echo "$_qw" > "$QN" 2>/dev/null
    if [ "$(_rd "$QN")" != "$_qw" ]; then rm -f "$QL"; echo 'quiet|failed|readback'; return 1; fi
    echo 'quiet|held|night'; return 0
  fi
  _quiet_release
}

case "${1:-status}" in
  probe-pause) _probe_pause ;;
  probe-quiet) _probe_quiet ;;
  test-pause) _test_pause ;;
  test-quiet) _test_quiet ;;
  quiet-check)
    _qk="$(_quiet_node_ok)" && _qk=ok
    _qt="$(awk -F'|' -v fp="$(_fp)" '$1=="quiet" && $4==fp {print $2}' "$TESTS" 2>/dev/null)"
    _ql="-"; [ -f "$QL" ] && _ql="$(cut -d'|' -f2 "$QL")"
    echo "node=${_qk%%"|"*}|test=${_qt:-none}|held=$([ -f "$QL" ] && echo 1 || echo 0)|limit=$_ql|readback=$(_rd "$QN")"
    exit 0 ;;
  tick)
    [ -f "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ] && { _pause_release; _quiet_release; exit 0; }
    _pause_tick; _quiet_tick ;;
  restore) _pause_release; _quiet_release ;;
  status)
    echo "cx|pause|$(_cfg charge_pause)|$( [ -f "$PL" ] && cut -d'|' -f3 "$PL" || echo -)"
    echo "cx|quiet|$(_cfg night_quiet_charge)|$( [ -f "$QL" ] && echo held || echo -)"
    [ -f "$SQ" ] && echo "cx|quiet_smart|$(tr '\n' '|' < "$SQ")"
    [ -r "$TESTS" ] && sed 's/^/cx|test|/' "$TESTS" | cut -d'|' -f1-5
    exit 0 ;;
  *) echo 'usage: asb_charge_extra.sh probe-pause|probe-quiet|test-pause|test-quiet|tick|restore|status|quiet-check' >&2; exit 2 ;;
esac
