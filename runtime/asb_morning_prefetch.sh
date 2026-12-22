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
# Smart V8 stage 6 (T10) reuses the same routine for the warm start: the governor runs `apps a:b:c`
# with the 2-3 apps the trusted next-app prediction names, on screen-on or on the charger (no
# launcher, a smaller budget, its own result file and a bounded log of what was read when), and
# `effect` sets the cold starts within 30 minutes after a prefetch against the same apps' other
# cold starts (the launches /data/adb/asb/zygisk_aot_launch records: epoch|pkg|ms|cold).
#
#   run         read the files (apps from ASB_PF_APPS, ':'-separated, "-" = none; ASB_PF_ROOT is a test root)
#   apps <a:b>  the warm start: read the files of these apps (at most 3), no launcher
#   effect      the warm start's measured effect, per app and pooled (medians of cold starts)
#   status      the last pass
case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
OUT="${ASB_PF_OUT:-/dev/.asb/smart_morning_prefetch.txt}"
LCACHE="${ASB_PF_LAUNCHER:-/data/adb/asb/smart_auth/launcher}"
BUDGET_KB="${ASB_PF_BUDGET_KB:-196608}"
FILE_MAX_KB="${ASB_PF_FILE_MAX_KB:-131072}"
APPS_MAX=3
FSROOT="${ASB_PF_ROOT:-}"
WOUT="${ASB_PF_WARM_OUT:-/dev/.asb/smart_warm_prefetch.txt}"
WLOG="${ASB_PF_WARM_LOG:-/data/adb/asb/smart_auth/warm_log}"
WBUDGET_KB="${ASB_PF_WARM_BUDGET_KB:-98304}"
LAUNCH="${ASB_PF_LAUNCH:-/data/adb/asb/zygisk_aot_launch}"
EFFECT="${ASB_PF_EFFECT:-/dev/.asb/smart_warm_effect.txt}"
WIN_S=1800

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

# The apps after $1 (the launcher or "-"), at most APPS_MAX, from a ':'-separated list.
_pick() {
  _list=""; _n=0
  for _p in $(printf '%s\n' "${2:--}" | tr ':' ' '); do
    _pkgok "$_p" || continue
    [ "$_p" = "$1" ] && continue
    case " $_list " in *" $_p "*) continue ;; esac
    [ "$_n" -ge "$APPS_MAX" ] && break
    _list="$_list $_p"; _n=$((_n + 1))
  done
}
# The one routine both passes share: read the packages' files into the file cache, within the
# per-file cap and the pass budget $2. Sets _na _nf _kb _skip.
_read_list() {
  _kb=0; _nf=0; _na=0; _skip=0
  for _p in $1; do
    _pkgok "$_p" || continue
    _na=$((_na + 1))
    for _f in $(_files "$_p"); do
      _s="$(_size_kb "$_f")"
      if [ "$_s" -lt 0 ] || [ "$_s" -gt "$FILE_MAX_KB" ] || [ $((_kb + _s)) -gt "$2" ]; then _skip=$((_skip + 1)); continue; fi
      cat "$_f" > /dev/null 2>&1 && { _kb=$((_kb + _s)); _nf=$((_nf + 1)); }
    done
  done
}
_put() { mkdir -p "${1%/*}" 2>/dev/null; printf '%s\n' "$2" > "$1.t" 2>/dev/null && mv -f "$1.t" "$1"; }

case "${1:-status}" in
  run)
    _lp="$(_launcher)"
    _pick "${_lp:--}" "${ASB_PF_APPS:--}"
    _read_list "$_lp $_list" "$BUDGET_KB"
    _res="result=ok|at=$(_now)|launcher=${_lp:--}|apps=$_na|files=$_nf|kib=$_kb|skipped=$_skip|started_processes=0"
    _put "$OUT" "$_res"
    echo "$_res" ;;
  apps)
    _pick - "${2:--}"
    [ -n "$_list" ] || { echo 'result=no_apps'; exit 1; }
    _read_list "$_list" "$WBUDGET_KB"
    _at="$(_now)"
    _res="result=ok|at=$_at|mode=warm|apps=$_na|files=$_nf|kib=$_kb|skipped=$_skip|list=$(printf '%s' "${_list# }" | tr ' ' ':')|started_processes=0"
    _put "$WOUT" "$_res"
    mkdir -p "${WLOG%/*}" 2>/dev/null
    { [ -f "$WLOG" ] && tail -n 199 "$WLOG"; for _p in $_list; do printf '%s|%s\n' "$_at" "$_p"; done; } > "$WLOG.t" 2>/dev/null && mv -f "$WLOG.t" "$WLOG"
    echo "$_res" ;;
  effect)
    # cold starts (cold=1) of the apps ever prefetched: within WIN_S after a prefetch of the same
    # app = "after", else "other"; medians per app and pooled. Five on each side before a verdict.
    _eo="$(awk -F'|' -v wl="$WLOG" -v win="$WIN_S" -v at="$(_now)" '
      function med(arr, n,   i, j, v, t) {
        for (i = 2; i <= n; i++) { v = arr[i]; j = i - 1; while (j >= 1 && arr[j] > v) { arr[j + 1] = arr[j]; j-- } arr[j + 1] = v }
        if (n % 2) return arr[(n + 1) / 2]
        return int((arr[n / 2] + arr[n / 2 + 1]) / 2)
      }
      BEGIN { while ((getline l < wl) > 0) { split(l, q, "|"); if (q[1] ~ /^[0-9]+$/ && q[2] ~ /^[A-Za-z0-9_.]+$/) { k = ++pn[q[2]]; pt[q[2], k] = q[1] } } }
      $1 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 == 1 && ($2 in pn) {
        a = 0
        for (i = 1; i <= pn[$2]; i++) { d = $1 - pt[$2, i]; if (d >= 0 && d <= win) { a = 1; break } }
        if (a) { A[++an] = $3 + 0; aa[$2]++; AA[$2, aa[$2]] = $3 + 0 } else { O[++on] = $3 + 0; oo[$2]++; OO[$2, oo[$2]] = $3 + 0 }
        seen[$2] = 1
      }
      END {
        am = an ? med(A, an) : -1; om = on ? med(O, on) : -1
        v = "needs_launch_data"
        if (an >= 5 && on >= 5) v = (am * 10 <= om * 9) ? "faster" : (am * 100 >= om * 115) ? "slower" : "no_difference"
        np = 0
        for (p in seen) {
          np++
          if (np > 8) break
          na = aa[p] + 0; no = oo[p] + 0
          for (i = 1; i <= na; i++) x[i] = AA[p, i]
          xm = na ? med(x, na) : -1
          for (i = 1; i <= no; i++) y[i] = OO[p, i]
          ym = no ? med(y, no) : -1
          line[np] = "app|" p "|after_n=" na "|after_ms=" xm "|other_n=" no "|other_ms=" ym
        }
        printf "effect|at=%s|apps=%d|after_n=%d|after_ms=%d|other_n=%d|other_ms=%d|verdict=%s\n", at, (np > 8 ? 8 : np), an, am, on, om, v
        for (i = 1; i <= np && i <= 8; i++) print line[i]
      }' "$LAUNCH" 2>/dev/null)"
    [ -n "$_eo" ] || _eo="effect|at=$(_now)|apps=0|after_n=0|after_ms=-1|other_n=0|other_ms=-1|verdict=needs_launch_data"
    _put "$EFFECT" "$_eo"
    printf '%s\n' "$_eo" | head -n 1 ;;
  status)
    cat "$OUT" 2>/dev/null || echo 'result=none'
    [ -s "$WOUT" ] && sed 's/^/warm_/' "$WOUT"
    [ -s "$EFFECT" ] && head -n 1 "$EFFECT"
    true ;;
  *) echo 'result=bad_request'; exit 2 ;;
esac
exit 0
