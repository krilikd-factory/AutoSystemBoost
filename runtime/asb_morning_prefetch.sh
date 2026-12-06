#!/system/bin/sh
# Smart V8 stage 5 (A10 / T10): the morning file-cache prefetch. The authority desk
# (asb_smart_authority.sh, class "morning") calls it once a day, a few minutes before the learned
# wake, on the charger with the screen off and after the R6 night window ended. It reads the
# launcher's and the trusted morning apps' package files (the APKs and their compiled code) into
# the page cache, so the first opening of the day finds them there. FILE CACHE ONLY: it never
# starts an app, an activity or a service, and it writes no setting. Bounded: at most
# ASB_PF_APPS_MAX apps besides the launcher, a file larger than FILE_MAX_KB is skipped, and the
# whole pass stops at BUDGET_KB. The launcher is resolved once a day.
#
#   run      read the files (apps from ASB_PF_APPS, ':'-separated, "-" = none; ASB_PF_ROOT is a test root)
#   status   the last pass
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
OUT="${ASB_PF_OUT:-/dev/.asb/smart_morning_prefetch.txt}"
LCACHE="${ASB_PF_LAUNCHER:-/data/adb/asb/smart_auth/launcher}"
BUDGET_KB="${ASB_PF_BUDGET_KB:-196608}"
FILE_MAX_KB="${ASB_PF_FILE_MAX_KB:-131072}"
APPS_MAX=3
FSROOT="${ASB_PF_ROOT:-}"

_now() { case "${ASB_PF_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_PF_NOW" ;; esac; }
_pkgok() {
  case "$1" in ''|*[!A-Za-z0-9_.]*|.*|*..*|*.) return 1 ;; *.*) return 0 ;; esac
  return 1
}
_t() { if command -v timeout >/dev/null 2>&1; then timeout 5 "$@"; else "$@"; fi; }
_launcher() {
  _day=$(( $(_now) / 86400 ))
  _lc="$(head -n 1 "$LCACHE" 2>/dev/null)"
  if [ "${_lc%%\|*}" = "$_day" ] && _pkgok "${_lc#*\|}"; then echo "${_lc#*\|}"; return 0; fi
  _lp="$(_t cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null \
    | tr -d '\r' | sed -n 's#^\([A-Za-z0-9_.]*\)/.*#\1#p' | tail -n 1)"
  _pkgok "$_lp" || return 1
  mkdir -p "${LCACHE%/*}" 2>/dev/null
  printf '%s|%s\n' "$_day" "$_lp" > "$LCACHE.t" 2>/dev/null && mv -f "$LCACHE.t" "$LCACHE"
  echo "$_lp"
}
_size_kb() {
  _sz="$(stat -c %s "$1" 2>/dev/null)"
  case "$_sz" in ''|*[!0-9]*) _sz="$(ls -ln "$1" 2>/dev/null | awk '{ print $5 }')" ;; esac
  case "$_sz" in ''|*[!0-9]*) echo -1 ;; *) echo $(( _sz / 1024 )) ;; esac
}
_files() {
  _t pm path "$1" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p' | while IFS= read -r _apk; do
    case "$_apk" in */../*|*/./*) continue ;; /data/app/*|/system/*|/product/*|/system_ext/*|/vendor/*) ;; *) continue ;; esac
    [ -f "$FSROOT$_apk" ] && echo "$FSROOT$_apk"
    _dir="$FSROOT${_apk%/*}"
    for _o in "$_dir"/oat/*/*.odex "$_dir"/oat/*/*.vdex "$_dir"/oat/*/*.art; do [ -f "$_o" ] && echo "$_o"; done
  done | awk '!s[$0]++'
}

case "${1:-status}" in
  run)
    _kb=0; _nf=0; _na=0; _skip=0
    _lp="$(_launcher)"
    _list="$_lp"
    _n=0
    for _p in $(printf '%s\n' "${ASB_PF_APPS:--}" | tr ':' ' '); do
      _pkgok "$_p" || continue
      [ "$_p" = "$_lp" ] && continue
      [ "$_n" -ge "$APPS_MAX" ] && break
      _list="$_list $_p"; _n=$((_n + 1))
    done
    for _p in $_list; do
      _pkgok "$_p" || continue
      _na=$((_na + 1))
      for _f in $(_files "$_p"); do
        _s="$(_size_kb "$_f")"
        if [ "$_s" -lt 0 ] || [ "$_s" -gt "$FILE_MAX_KB" ] || [ $((_kb + _s)) -gt "$BUDGET_KB" ]; then _skip=$((_skip + 1)); continue; fi
        cat "$_f" > /dev/null 2>&1 && { _kb=$((_kb + _s)); _nf=$((_nf + 1)); }
      done
    done
    _res="result=ok|at=$(_now)|launcher=${_lp:--}|apps=$_na|files=$_nf|kib=$_kb|skipped=$_skip|started_processes=0"
    mkdir -p "${OUT%/*}" 2>/dev/null
    printf '%s\n' "$_res" > "$OUT.t" 2>/dev/null && mv -f "$OUT.t" "$OUT"
    echo "$_res" ;;
  status) cat "$OUT" 2>/dev/null || echo 'result=none' ;;
  *) echo 'result=bad_request'; exit 2 ;;
esac
exit 0
