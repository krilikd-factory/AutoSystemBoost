#!/system/bin/sh
# Binder-safe AppOps transport. Some ColorOS builds let the Java appops client
# print "Failure calling service appops" and still exit 0. Never parse that as
# an empty/default op: retry through the native cmd bridge and fail honestly.
asb_appops() {
  _aso_out="$(appops "$@" </dev/null 2>&1)"; _aso_rc=$?
  if [ "$_aso_rc" -eq 0 ]; then
    case "$_aso_out" in
      *'Failure calling service appops'*|*'Failed transaction'*|*'Exception occurred while executing'*) : ;;
      *) printf '%s\n' "$_aso_out"; return 0 ;;
    esac
  fi
  if command -v cmd >/dev/null 2>&1; then
    _aso_out2="$(cmd appops "$@" </dev/null 2>&1)"; _aso_rc2=$?
    if [ "$_aso_rc2" -eq 0 ]; then
      case "$_aso_out2" in
        *'Failure calling service appops'*|*'Failed transaction'*|*'Exception occurred while executing'*) : ;;
        *) printf '%s\n' "$_aso_out2"; return 0 ;;
      esac
    fi
  fi
  return 1
}

# Issue #29: an AppOps mode ASB changes is given back as it was found, not as "allow".
# ASB_APPOPS_ORIG holds one "pkg|OP|mode" row per op ASB changed, written before the first
# change. "<file>.started" marks that this phone keeps rows: before it, an older build may
# have set ASB's own mode with no row, and that mode found again is taken as ASB's.
ASB_APPOPS_ORIG="${ASB_APPOPS_ORIG:-/data/adb/asb/gms_appops_orig}"
asb_appops_mode() {
  _apm_out="$(asb_appops get "$1" "$2" 2>/dev/null)" || return 1
  _apm="$(printf '%s\n' "$_apm_out" | grep -v 'Uid mode' | sed -n "s/.*$2: \([a-z_]*\).*/\1/p" | head -n 1)"
  if [ -z "$_apm" ]; then
    case "$_apm_out" in *'No operations'*) _apm=default ;; *) return 1 ;; esac
  fi
  printf '%s\n' "$_apm"
}
asb_appops_set_kept() {
  if ! grep -q "^$1|$2|" "$ASB_APPOPS_ORIG" 2>/dev/null; then
    _apk="$(asb_appops_mode "$1" "$2")" || return 1
    [ ! -f "$ASB_APPOPS_ORIG.started" ] && [ "$_apk" = "$3" ] && _apk=default
    if [ "$_apk" != "$3" ]; then
      mkdir -p "${ASB_APPOPS_ORIG%/*}" 2>/dev/null
      printf '%s|%s|%s\n' "$1" "$2" "$_apk" >> "$ASB_APPOPS_ORIG" 2>/dev/null || return 1
    fi
  fi
  mkdir -p "${ASB_APPOPS_ORIG%/*}" 2>/dev/null
  true > "$ASB_APPOPS_ORIG.started" 2>/dev/null
  asb_appops set "$1" "$2" "$3" >/dev/null 2>&1
}
asb_appops_give_back() {
  _apg="$(sed -n "s/^$1|$2|//p" "$ASB_APPOPS_ORIG" 2>/dev/null | head -n 1)"
  if [ -z "$_apg" ] && [ ! -f "$ASB_APPOPS_ORIG.started" ] && [ -n "${3:-}" ] \
     && [ "$(asb_appops_mode "$1" "$2")" = "$3" ]; then
    _apg=default
  fi
  [ -n "$_apg" ] || return 0
  asb_appops set "$1" "$2" "$_apg" >/dev/null 2>&1 || return 1
  [ "$(asb_appops_mode "$1" "$2")" = "$_apg" ] || return 1
  if [ -f "$ASB_APPOPS_ORIG" ]; then
    grep -v "^$1|$2|" "$ASB_APPOPS_ORIG" > "$ASB_APPOPS_ORIG.tmp" 2>/dev/null
    mv -f "$ASB_APPOPS_ORIG.tmp" "$ASB_APPOPS_ORIG" 2>/dev/null
  fi
  return 0
}
