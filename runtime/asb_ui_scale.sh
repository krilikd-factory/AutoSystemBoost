#!/system/bin/sh
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
STATE="${ASB_UIS_STATE:-/data/adb/asb}"
ORIG="$STATE/ui_scale.orig"
PEND="$STATE/ui_scale.pending"
WAIT_S="${ASB_UIS_WAIT_S:-15}"
[ -r "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"

_now() { date +%s 2>/dev/null || echo 0; }
_wm() { wm density "$@" 2>/dev/null; }
_phys() { _wm | sed -n 's/^Physical density: *\([0-9][0-9]*\).*/\1/p' | head -n 1; }
_over() {
  _ov="$(_wm | sed -n 's/^Override density: *\([0-9][0-9]*\).*/\1/p' | head -n 1)"
  echo "${_ov:-none}"
}
_font() {
  _fv="$(asb_setting_read_baseline system font_scale 2>/dev/null)"
  echo "${_fv:-null}"
}
_field() { sed -n "s/^$1=//p" "$2" 2>/dev/null | head -n 1; }
_set_density() {
  case "$1" in
    none) _wm reset >/dev/null ;;
    *) _wm "$1" >/dev/null ;;
  esac
  [ "$(_over)" = "$1" ] || { [ "$1" != none ] && [ "$1" = "$(_phys)" ] && [ "$(_over)" = none ]; }
}
_set_font() {
  case "$1" in
    null|'') asb_set_del system font_scale >/dev/null 2>&1; return 0 ;;
  esac
  asb_set_put system font_scale "$1" >/dev/null 2>&1
}
_density_ok() { case "$1" in 800|850|900|950|1000|1050|1100|1150|1200) return 0 ;; esac; return 1; }
_font_ok() { case "$1" in 0.85|0.9|1.0|1.1|1.15|1.2|1.3) return 0 ;; esac; return 1; }

_status() {
  printf 'physical=%s\noverride=%s\nfont=%s\n' "$(_phys)" "$(_over)" "$(_font)"
  printf 'owned=%s\n' "$( [ -s "$ORIG" ] && echo 1 || echo 0)"
  if [ -s "$PEND" ]; then
    _left=$(( $(_field until "$PEND") - $(_now) ))
    [ "$_left" -lt 0 ] && _left=0
    printf 'pending=%s\nleft=%s\n' "$(_field token "$PEND")" "$_left"
  else
    echo 'pending='
  fi
}

_try() {
  _d="$1" _f="$2"
  _p="$(_phys)"
  case "$_p" in ''|*[!0-9]*) echo 'uiscale|failed|no_wm_density'; return 1 ;; esac
  [ "$_d" = - ] || _density_ok "$_d" || { echo 'uiscale|failed|bad_density'; return 1; }
  [ "$_f" = - ] || _font_ok "$_f" || { echo 'uiscale|failed|bad_font'; return 1; }
  mkdir -p "$STATE" 2>/dev/null
  if [ -s "$PEND" ]; then _revert quiet; fi
  _cur_d="$(_over)"; _cur_f="$(_font)"
  [ -s "$ORIG" ] || printf 'density=%s\nfont=%s\n' "$_cur_d" "$_cur_f" > "$ORIG" || { echo 'uiscale|failed|state'; return 1; }
  _tok="$(_now)$$"
  printf 'token=%s\nuntil=%s\ndensity=%s\nfont=%s\n' "$_tok" "$(( $(_now) + WAIT_S ))" "$_cur_d" "$_cur_f" > "$PEND" || { echo 'uiscale|failed|state'; return 1; }
  _ok=1
  if [ "$_d" != - ]; then
    _nd=$(( _p * _d / 1000 ))
    [ "$_d" = 1000 ] && _nd=none
    _set_density "$_nd" || _ok=0
  fi
  if [ "$_f" != - ] && [ "$_ok" = 1 ]; then
    if [ "$_f" = 1.0 ] && [ "$(_field font "$ORIG")" = null ]; then _set_font null; else _set_font "$_f" || _ok=0; fi
  fi
  if [ "$_ok" != 1 ]; then
    _revert quiet
    echo 'uiscale|failed|readback'
    return 1
  fi
  if [ "${ASB_UIS_NO_TIMER:-0}" != 1 ]; then
    ( sleep "$WAIT_S"; MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ui_scale.sh" expire "$_tok" >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
  fi
  echo "uiscale|trying|$_tok|$WAIT_S"
}

_revert() {
  [ -s "$PEND" ] || { [ "$1" = quiet ] || echo 'uiscale|idle|nothing_pending'; return 0; }
  _rd="$(_field density "$PEND")"; _rf="$(_field font "$PEND")"
  _ok=1
  [ -n "$_rd" ] && { _set_density "$_rd" || _ok=0; }
  [ -n "$_rf" ] && { _set_font "$_rf" || _ok=0; }
  rm -f "$PEND" 2>/dev/null
  _back_d="$(_field density "$ORIG")"; _back_f="$(_field font "$ORIG")"
  [ "$(_over)" = "$_back_d" ] && [ "$(_font)" = "$_back_f" ] && rm -f "$ORIG" 2>/dev/null
  [ "$1" = quiet ] && return 0
  if [ "$_ok" = 1 ]; then echo 'uiscale|reverted|'; else echo 'uiscale|restore_failed|readback'; return 1; fi
}

_stock() {
  rm -f "$PEND" 2>/dev/null
  [ -s "$ORIG" ] || { echo 'uiscale|stock|untouched'; return 0; }
  _ok=1
  _set_density "$(_field density "$ORIG")" || _ok=0
  _set_font "$(_field font "$ORIG")" || _ok=0
  if [ "$_ok" = 1 ]; then rm -f "$ORIG" 2>/dev/null; echo 'uiscale|stock|restored'; else echo 'uiscale|restore_failed|readback'; return 1; fi
}

case "${1:-status}" in
  status) _status ;;
  try) _try "${2:--}" "${3:--}" ;;
  keep)
    if [ -s "$PEND" ]; then rm -f "$PEND" 2>/dev/null; echo 'uiscale|kept|'; else echo 'uiscale|idle|nothing_pending'; fi ;;
  revert) _revert ;;
  expire)
    [ -n "${2:-}" ] && [ "$(_field token "$PEND")" = "$2" ] || { echo 'uiscale|idle|stale_token'; exit 0; }
    _revert ;;
  stock) _stock ;;
  probe)
    case "$(_phys)" in ''|*[!0-9]*) echo 'absent|no_wm_density'; exit 1 ;; esac
    echo 'ok|wm_density' ;;
  *) echo 'usage: asb_ui_scale.sh status|try <permille|-> <font|->|keep|revert|expire <token>|stock|probe' >&2; exit 2 ;;
esac
