#!/system/bin/sh
# asb_anim_apply.sh - animation speed, as a user choice rather than a profile side effect.
#
# The scales were only ever set by the active profile (performance 0.8, balanced 0.9,
# battery 1.0), which meant the speed of the UI was decided by a power setting. Someone
# who likes a snappy phone on Battery, or a calm one on Performance, had no way to say so.
#
# No reboot: WindowManager reads these per animation, so the next transition already uses
# the new value. UX_ANIM_FORCE_RESTART existed to make that immediate and is not needed.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
# `settings` through the fallback wrapper: on some OnePlus builds the cmd bridge answers
# "Failure calling service settings: Failed transaction" while exiting 0, and a script run
# as its own process does not inherit the wrapper from service.sh.
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
CONF="$MODDIR/config/governor.conf"
[ -f "$CONF" ] || exit 0
[ -r "$MODDIR/runtime/asb_baseline.sh" ] && . "$MODDIR/runtime/asb_baseline.sh"

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]'
}
_put() {
  if command -v asb_settings_put >/dev/null 2>&1; then asb_settings_put global "$1" "$2"
  else settings put global "$1" "$2" >/dev/null 2>&1 || true; fi
}

# Numeric positions from the slider, words from older configs. -1 is "let the profile
# decide", which is the shipped default and the only value that changes nothing.
_anim_pos() {
  case "$1" in
    -1|profile|'') echo "" ;;
    0|off)         echo 0    ;;
    1|fastest)     echo 0.5  ;;
    2|faster)      echo 0.7  ;;
    3|fast)        echo 0.85 ;;
    4)             echo 0.9  ;;
    5)             echo 0.95 ;;
    6|stock)       echo 1    ;;
    7|slow)        echo 1.25 ;;
    8|slower)      echo 1.5  ;;
    *)             echo "" ;;
  esac
}
_v="$(_anim_pos "$(_cfg anim_speed)")"

# Plan I1: each of Android's three scales can override Animation Speed on its own
# (anim_window, anim_transition, anim_animator; -1 = as Animation Speed). A scale an
# override wrote is listed in OWNED; when its override and Animation Speed are both back on
# -1 (and the profile does not own the scales), the scale gets its pre-ASB value from the
# baseline that asb_settings_put recorded before the first write.
OWNED="${ASB_ANIM_OWNED:-/data/adb/asb/anim_split_owned}"
_o_win="$(_anim_pos "$(_cfg anim_window)")"
_o_tr="$(_anim_pos "$(_cfg anim_transition)")"
_o_an="$(_anim_pos "$(_cfg anim_animator)")"
_owned() { grep -qx "$1" "$OWNED" 2>/dev/null; }
_own() { _owned "$1" || { mkdir -p "${OWNED%/*}" 2>/dev/null; echo "$1" >> "$OWNED"; }; }
_disown() {
  [ -f "$OWNED" ] || return 0
  grep -vx "$1" "$OWNED" > "$OWNED.tmp" 2>/dev/null
  if [ -s "$OWNED.tmp" ]; then mv -f "$OWNED.tmp" "$OWNED"; else rm -f "$OWNED" "$OWNED.tmp"; fi
}

_restored=0
if [ -z "$_v" ] && [ "$(_cfg UX_MANAGE_TIMEOUTS)" != 1 ]; then
  for _pair in "window_animation_scale:$_o_win" "transition_animation_scale:$_o_tr" "animator_duration_scale:$_o_an"; do
    _k="${_pair%%:*}"; _w="${_pair#*:}"
    [ -z "$_w" ] && _owned "$_k" || continue
    if command -v asb_baseline_restore_setting >/dev/null 2>&1 && asb_baseline_restore_setting global "$_k"; then
      _restored=$((_restored + 1))
    fi
    _disown "$_k"
  done
fi

if [ -z "$_v$_o_win$_o_tr$_o_an" ]; then
  [ "$_restored" -gt 0 ] && { echo "animations: $_restored scale(s) back to the pre-ASB value"; exit 0; }
  echo "animations: following the profile"; exit 0
fi

_want() {
  case "$1" in
    window_animation_scale) [ -n "$_o_win" ] && { echo "$_o_win"; return; } ;;
    transition_animation_scale) [ -n "$_o_tr" ] && { echo "$_o_tr"; return; } ;;
    animator_duration_scale) [ -n "$_o_an" ] && { echo "$_o_an"; return; } ;;
  esac
  echo "$_v"
}

if [ "${1:-}" = "--if-changed" ]; then
  _same=1
  for _k in window_animation_scale transition_animation_scale animator_duration_scale; do
    _w="$(_want "$_k")"; [ -n "$_w" ] || continue
    _now="$(settings get global "$_k" 2>/dev/null)"
    awk -v a="$_now" -v b="$_w" 'BEGIN { exit !(a != "" && a != "null" && a + 0 == b + 0) }' || _same=0
  done
  [ "$_same" = 1 ] && { echo "animations: scales already set"; exit 0; }
fi

_out=""
for _k in window_animation_scale transition_animation_scale animator_duration_scale; do
  _w="$(_want "$_k")"; [ -n "$_w" ] || continue
  _put "$_k" "$_w"
  case "$_k" in
    window_animation_scale) [ -n "$_o_win" ] && _own "$_k" ;;
    transition_animation_scale) [ -n "$_o_tr" ] && _own "$_k" ;;
    animator_duration_scale) [ -n "$_o_an" ] && _own "$_k" ;;
  esac
  [ -n "$_o_win$_o_tr$_o_an" ] || continue
  _out="$_out ${_k%%_*}=${_w}x"
done
if [ -n "$_out" ]; then
  echo "animations:$_out (applies to the next transition)"
else
  echo "animations: scale ${_v}x (applies to the next transition)"
fi
exit 0
