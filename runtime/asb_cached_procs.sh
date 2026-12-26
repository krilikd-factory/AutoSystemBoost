#!/system/bin/sh
# Smart V8 stage 6 (T7): the cached-process limit by RAM - the owner. The governor chooses the
# value for this RAM size (asb_memnight.h: 48 on 12 GB, 64 on 16 GB); the authority desk
# (asb_smart_authority.sh, class "cached") calls `apply` once the user said yes, `verify` on every
# five-minute pass and `restore` when the grant ends. It writes Android's own knob,
# `device_config activity_manager max_cached_processes`, keeps the value that was there first,
# reads it back, and checks that it holds: the system (ColorOS) may put its own back - found
# overridden twice, the original value returns, the lever is hidden ("does_not_hold" in
# cached_hidden) and asbdiag says so. The record names the ROM build it was made on: another
# build may keep the value, so there the record is dropped and the lever gets one fresh try
# (`hidden` asks; the desk does once a boot). On the same build it stays hidden for good.
# It never kills or starts anything.
#
#   apply <n> | verify | restore | status | hidden
case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
D="${ASB_CP_DIR:-/data/adb/asb/smart_auth}"
NS=activity_manager
KEY=max_cached_processes

_now() { case "${ASB_CP_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_CP_NOW" ;; esac; }
_num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
_t() { if command -v timeout >/dev/null 2>&1; then timeout 10 "$@"; else "$@"; fi; }
_get() { _t cmd device_config get "$NS" "$KEY" 2>/dev/null | tr -d ' \r' | head -n 1; }
_put() { _t cmd device_config put "$NS" "$KEY" "$1" >/dev/null 2>&1; }
_sv() { sed -n "s/.*|$1=\([^|]*\).*/\1/p; s/^$1=\([^|]*\).*/\1/p" "$D/cached_state" 2>/dev/null | head -n 1; }
_fp() { getprop ro.build.fingerprint 2>/dev/null | tr -d '|\r'; }
# Is the lever hidden on this build? A record of another build is dropped (1 = not hidden). A
# record from before the build was written down is taken to be about this one. While the build
# cannot be read nothing is dropped.
_hidden() {
  [ -f "$D/cached_hidden" ] || return 1
  _hl="$(head -n 1 "$D/cached_hidden" 2>/dev/null)"
  _cf="$(_fp)"
  [ -n "$_cf" ] || return 0
  case "$_hl" in
    *"|fp=$_cf") return 0 ;;
    *'|fp='*) rm -f "$D/cached_hidden"; return 1 ;;
  esac
  printf '%s|fp=%s\n' "$_hl" "$_cf" > "$D/cached_hidden.t" 2>/dev/null && mv -f "$D/cached_hidden.t" "$D/cached_hidden"
  return 0
}
_restore() {
  [ -f "$D/cached_orig" ] || { echo 'result=nothing'; return 0; }
  _o="$(head -n 1 "$D/cached_orig" 2>/dev/null | tr -d ' \r')"
  if _num "$_o"; then _put "$_o"; else _t cmd device_config delete "$NS" "$KEY" >/dev/null 2>&1; fi
  rm -f "$D/cached_orig" "$D/cached_state"
  echo "result=restored|was=${_o:-null}"
}

case "${1:-status}" in
  apply)
    _num "${2:-}" || { echo 'result=bad_request'; exit 2; }
    { [ "$2" -ge 16 ] && [ "$2" -le 128 ]; } || { echo 'result=bad_request'; exit 2; }
    _hidden && { echo "result=hidden|$(head -n 1 "$D/cached_hidden")"; exit 1; }
    command -v cmd >/dev/null 2>&1 || { echo 'result=unsupported|why=no_cmd'; exit 1; }
    mkdir -p "$D" 2>/dev/null
    if [ ! -f "$D/cached_orig" ]; then
      _o="$(_get)"; _num "$_o" || _o=null
      printf '%s\n' "$_o" > "$D/cached_orig"
    fi
    _put "$2"
    _rb="$(_get)"
    if [ "$_rb" != "$2" ]; then
      _restore >/dev/null
      echo "result=failed|value=$2|readback=${_rb:-none}"; exit 1
    fi
    printf 'value=%s|at=%s|checks=0|overrides=0\n' "$2" "$(_now)" > "$D/cached_state"
    echo "result=ok|value=$2|readback=$_rb|was=$(head -n 1 "$D/cached_orig")" ;;
  verify)
    [ -f "$D/cached_state" ] || { echo 'result=not_applied'; exit 0; }
    _v="$(_sv value)"; _c="$(_sv checks)"; _x="$(_sv overrides)"; _a="$(_sv at)"
    _num "$_v" || { echo 'result=not_applied'; exit 0; }
    _num "$_c" || _c=0; _num "$_x" || _x=0
    _c=$((_c + 1))
    _g="$(_get)"
    if [ "$_g" = "$_v" ]; then
      printf 'value=%s|at=%s|checks=%s|overrides=%s\n' "$_v" "$_a" "$_c" "$_x" > "$D/cached_state"
      echo "result=holds|value=$_v|checks=$_c|overrides=$_x"
    else
      _x=$((_x + 1))
      if [ "$_x" -ge 2 ]; then
        _restore >/dev/null
        _cf="$(_fp)"; [ -n "$_cf" ] && _cf="|fp=$_cf"
        printf 'does_not_hold|%s|value=%s|seen=%s%s\n' "$(_now)" "$_v" "${_g:-none}" "$_cf" > "$D/cached_hidden"
        echo "result=does_not_hold|value=$_v|seen=${_g:-none}|overrides=$_x"
      else
        _put "$_v"
        printf 'value=%s|at=%s|checks=%s|overrides=%s\n' "$_v" "$_a" "$_c" "$_x" > "$D/cached_state"
        echo "result=overridden|value=$_v|seen=${_g:-none}|overrides=$_x"
      fi
    fi ;;
  restore) _restore ;;
  hidden)
    if [ ! -f "$D/cached_hidden" ]; then echo 'result=clear'
    elif _hidden; then echo "result=hidden|$(head -n 1 "$D/cached_hidden")"
    else echo 'result=new_build'
    fi ;;
  status)
    if [ -f "$D/cached_hidden" ]; then echo "hidden=$(head -n 1 "$D/cached_hidden")"; else echo 'hidden=0'; fi
    if [ -f "$D/cached_state" ]; then echo "state=$(head -n 1 "$D/cached_state")"; else echo 'state=none'; fi
    [ -f "$D/cached_orig" ] && echo "original=$(head -n 1 "$D/cached_orig")"
    true ;;
  *) echo 'result=bad_request'; exit 2 ;;
esac
exit 0
