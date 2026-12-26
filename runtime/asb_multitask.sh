#!/system/bin/sh
# asb_multitask.sh - Smart V8 (T1): the multitasking metrics the governor cannot read itself.
#
#   gfx <package>  Android's frame counters of one app into a file of their own (the smoothness
#                  probe, runtime/asb_gfx_probe.sh, with another output and lock), for the jank
#                  of the first seconds after a return. The governor asks at most every 10 min.
#   scan           the rare screen-off pass (the governor asks two minutes into a screen-off, at
#                  most every six hours): `dumpsys activity exit-info` counted by reason class
#                  since the last pass - low memory, cached-process limit, freezer, other system
#                  kills, user, crash, own exit - and the activity launch times Android logged
#                  since the last pass (wm_activity_launch_time, as asb_launch_probe.sh reads
#                  them), warm or cold (a process start for the app in the 15 s before). Only
#                  counts and milliseconds are kept: no package names, no exit descriptions,
#                  nothing about the apps leaves this script.
#   status         the four metrics as key=value lines (the shell API for the stage-3 guards).
#   win            Smart V8 stage 3 (T8): the visible tasks and their window mode (split screen,
#                  freeform, picture in picture) from one bounded `dumpsys activity activities`
#                  read - asked by the governor only when the top-app cgroup holds two apps, on that
#                  app switch, at most every ten minutes. At most six "task|mode|package" lines.
#   loops          Smart V8 stage 3 (T11): the apps that start themselves in the background most,
#                  from the Zygisk guard's own history (or its ledger) - at most eight, marked when
#                  they are system apps. Also done inside every scan. Lists, restricts nothing.
#
# One-shot: it starts no worker and loops on nothing.

D="${ASB_MT_DIR:-/data/adb/asb}"
OUT="${ASB_MT_SCAN_OUT:-$D/multitask_scan.txt}"
ST="${ASB_MT_STATE:-$D/multitask_scan.state}"
LH="${ASB_MT_LAUNCH:-$D/multitask_launch}"
LOCK="${ASB_MT_LOCK:-/dev/.asb/multitask.lock}"
GSTATE="${ASB_MT_GOV_STATE:-/dev/.asb/state}"
DUMPSYS="${ASB_DUMPSYS:-dumpsys}"
LOGCAT="${ASB_LOGCAT:-logcat}"
PM="${ASB_PM:-pm}"
WOUT="${ASB_MT_WIN_OUT:-/dev/.asb/mt_win.txt}"
LOUT="${ASB_MT_LOOPS_OUT:-$D/smart_bg_loops.txt}"
ZHIST="${ASB_MT_ZG_HIST:-$D/zygisk_guard_hist}"
ZRUN="${ASB_ZYGISK_RUN_DIR:-/dev/.asb/zygisk}"
HERE="$(dirname "$0")"

_now() { printf '%s' "${ASB_MT_NOW:-$(date +%s 2>/dev/null)}"; }
_get() { sed -n "s/^$1=//p" "$2" 2>/dev/null | tail -n 1; }
_num() { case "$1" in ''|*[!0-9-]*) printf '%s' "${2:-0}" ;; *) printf '%s' "$1" ;; esac; }

_lock() {
  mkdir -p "${LOCK%/*}" 2>/dev/null
  if ! mkdir "$LOCK" 2>/dev/null; then
    _ln="$(_now)"; _lt="$(stat -c %Y "$LOCK" 2>/dev/null)"
    case "$_ln$_lt" in *[!0-9]*|'') return 1 ;; esac
    [ $((_ln - _lt)) -ge 300 ] || return 1
    rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || return 1
  fi
  trap 'rmdir "$LOCK" 2>/dev/null' EXIT
  return 0
}

_gfx() {
  case "${1:-}" in ''|*[!A-Za-z0-9._]*) return 0 ;; esac
  [ -f "$HERE/asb_gfx_probe.sh" ] || return 0
  ASB_GFX_OUT="${ASB_MT_GFX_OUT:-/dev/.asb/mt_gfx.txt}" ASB_GFX_LOCK="${ASB_MT_GFX_LOCK:-/dev/.asb/mt_gfx.lock}" \
    sh "$HERE/asb_gfx_probe.sh" "$1"
}

# Exit reasons since the last pass. The first pass counts the last 24 h (when the date of a day
# ago can be written; otherwise it only takes the newest timestamp as the starting point).
# The classes go by Android's reason and subreason NUMBERS: the text beside them has spaces
# ("TOO MANY CACHED PROCS", "REMOVE TASK") and is worded differently from release to release.
#   cached  - Android's own cached and empty process limits and trims (the limit T7 raises)
#   freezer - a frozen app killed because it could not take a binder call
#   system  - every other kill by the system or the ROM
_exits() {
  _last="$(_get exit_last "$ST")"
  if [ -z "$_last" ]; then
    _last="$(date -d "@$(( $(_now) - 86400 ))" '+%Y-%m-%d %H:%M:%S.000' 2>/dev/null)"
    [ -n "$_last" ] || _last="9999"
  fi
  "$DUMPSYS" activity exit-info 2>/dev/null | awk -v cut="$_last" '
    function cls(r, sr) {
      if (r == 3 || sr == 6 || sr == 30) return "lowmem"
      if (r == 10 || r == 11 || sr == 21 || sr == 22 || sr == 23) return "user"
      if (r >= 4 && r <= 7) return "crash"
      if (r == 1) return "self"
      if (sr == 2 || sr == 3 || sr == 4 || sr == 5 || sr == 16 || sr == 18) return "cached"
      if (r == 14 || sr == 19 || sr == 20 || sr == 31) return "freezer"
      return "system"
    }
    BEGIN { mx = ""; n["lowmem"] = n["system"] = n["user"] = n["crash"] = n["self"] = n["cached"] = n["freezer"] = 0 }
    {
      i = index($0, "timestamp=")
      if (i) { t = substr($0, i + 10, 23); if (t !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9:.]+$/) t = "" }
      if (match($0, / reason=[0-9]+/)) {
        r = substr($0, RSTART + 8, RLENGTH - 8) + 0
        sr = -1
        if (match($0, / subreason=[0-9]+/)) sr = substr($0, RSTART + 11, RLENGTH - 11) + 0
        if (t != "" && t > cut) { n[cls(r, sr)]++; if (t > mx) mx = t }
        t = ""
      }
    }
    END { printf "%d %d %d %d %d %d %d|%s\n", n["lowmem"], n["system"], n["user"], n["crash"], n["self"], n["cached"], n["freezer"], mx }'
}

# Activity launch times since the last pass: "epoch ms cold" lines.
_launches() {
  _since="$(_num "$(_get launch_since "$ST")" 0)"
  "$LOGCAT" -b events -d -v epoch -s wm_activity_launch_time:I am_proc_start:I 2>/dev/null | awk -v since="$_since" '
    {
      t = int($1 + 0); if (t <= since) next
      if (index($0, "am_proc_start: [")) {
        s = $0; sub(/.*am_proc_start: \[/, "", s); n = split(s, f, ",")
        if (n >= 5 && f[5] ~ /activity/) { p = f[4]; sub(/:.*/, "", p); ps[p] = t }
        next
      }
      if (index($0, "wm_activity_launch_time: [")) {
        s = $0; sub(/.*wm_activity_launch_time: \[/, "", s); sub(/\].*/, "", s); n = split(s, f, ",")
        if (n < 4) next
        p = f[3]; sub(/\/.*/, "", p); ms = f[n] + 0
        cold = ((p in ps) && t - ps[p] >= 0 && t - ps[p] <= 15) ? 1 : 0
        if (ms > 0 && ms < 60000) printf "%d %d %d\n", t, ms, cold
      }
    }'
}

_med() {
  # $1: all / 0 (warm) / 1 (cold) -> "n median" over the kept launches
  awk -v w="$1" '$3 ~ /^[01]$/ && (w == "all" || $3 == w) { v[++n] = $2 + 0 }
    END {
      if (!n) { print "0 -1"; exit }
      for (i = 2; i <= n; i++) { x = v[i]; j = i - 1; while (j >= 1 && v[j] > x) { v[j + 1] = v[j]; j-- } v[j + 1] = x }
      m = (n % 2) ? v[(n + 1) / 2] : int((v[n / 2] + v[n / 2 + 1]) / 2)
      print n, m
    }' "$LH" 2>/dev/null
}

_scan() {
  mkdir -p "$D" 2>/dev/null
  _lock || { echo 'result=busy'; return 0; }
  _t="$(_now)"
  _e="$(_exits)"
  _c="${_e%%\|*}"; _mx="${_e#*\|}"
  set -- $_c
  # Totals written before the cached and freezer classes existed hold those exits, and the swipes
  # from recents, inside "system". They cannot be split afterwards, so the counts start again.
  _po="$OUT"; grep -q '^exit_cached=' "$OUT" 2>/dev/null || _po=/dev/null
  _lm=$(( $(_num "$(_get exit_lowmem "$_po")" 0) + $(_num "$1" 0) ))
  _sy=$(( $(_num "$(_get exit_system "$_po")" 0) + $(_num "$2" 0) ))
  _us=$(( $(_num "$(_get exit_user "$_po")" 0) + $(_num "$3" 0) ))
  _cr=$(( $(_num "$(_get exit_crash "$_po")" 0) + $(_num "$4" 0) ))
  _se=$(( $(_num "$(_get exit_self "$_po")" 0) + $(_num "$5" 0) ))
  _ca=$(( $(_num "$(_get exit_cached "$_po")" 0) + $(_num "${6:-}" 0) ))
  _fz=$(( $(_num "$(_get exit_freezer "$_po")" 0) + $(_num "${7:-}" 0) ))
  _sc=$(( $(_num "$(_get exit_scans "$_po")" 0) + 1 ))
  _old_last="$(_get exit_last "$ST")"
  [ -n "$_mx" ] || _mx="${_old_last:-}"
  _launches > "$LH.new" 2>/dev/null
  _ls="$(_get launch_since "$ST")"
  if [ -s "$LH.new" ]; then
    _ls="$(tail -n 1 "$LH.new" | cut -d' ' -f1)"
    { [ -f "$LH" ] && cat "$LH"; cat "$LH.new"; } | tail -n 200 > "$LH.tmp" 2>/dev/null && mv -f "$LH.tmp" "$LH"
  fi
  rm -f "$LH.new" "$LH.tmp" 2>/dev/null
  set -- $(_med all); _an="$1"; _am="$2"
  set -- $(_med 0); _wn="$1"; _wm="$2"
  set -- $(_med 1); _cn="$1"; _cm="$2"
  {
    echo 'v=1'
    echo "scan_at=$_t"
    echo "exit_scans=$_sc"
    echo "exit_lowmem=$_lm"
    echo "exit_system=$_sy"
    echo "exit_user=$_us"
    echo "exit_crash=$_cr"
    echo "exit_self=$_se"
    echo "exit_cached=$_ca"
    echo "exit_freezer=$_fz"
    echo "switch_n=${_an:-0}"
    echo "switch_med_ms=${_am:--1}"
    echo "switch_warm_n=${_wn:-0}"
    echo "switch_warm_med_ms=${_wm:--1}"
    echo "switch_cold_n=${_cn:-0}"
    echo "switch_cold_med_ms=${_cm:--1}"
  } > "$OUT.tmp" 2>/dev/null && mv -f "$OUT.tmp" "$OUT"
  { echo "exit_last=$_mx"; echo "launch_since=$(_num "$_ls" 0)"; } > "$ST.tmp" 2>/dev/null && mv -f "$ST.tmp" "$ST"
  _loops >/dev/null 2>&1
  echo "result=ok exits_lowmem=$_lm launches=${_an:-0}"
}

# T8: the visible tasks, top down. Android prints "* Task{... A=<uid>:<package> ... visible=true
# ... mode=<fullscreen|multi-window|freeform|pinned> ...}"; split screen is multi-window.
_win() {
  mkdir -p "${WOUT%/*}" 2>/dev/null
  _wt="$(_now)"
  {
    echo "at=$_wt"
    "$DUMPSYS" activity activities 2>/dev/null | head -n 800 | awk '
      /\* Task\{/ && / visible=true/ {
        m = "full"
        if (match($0, / mode=[a-z-]+/)) {
          v = substr($0, RSTART + 6, RLENGTH - 6)
          if (v == "multi-window") m = "split"; else if (v == "freeform") m = "freeform"; else if (v == "pinned") m = "pip"
        }
        if (!match($0, / A=[0-9]+:[A-Za-z0-9_.]+/)) next
        p = substr($0, RSTART + 3, RLENGTH - 3); sub(/^[0-9]+:/, "", p)
        if (p !~ /[.]/ || seen[p]++) next
        print "task|" m "|" p
        if (++n >= 6) exit
      }'
  } > "$WOUT.tmp" 2>/dev/null && mv -f "$WOUT.tmp" "$WOUT"
  _wn="$(grep -c '^task|' "$WOUT" 2>/dev/null)"
  echo "result=ok tasks=${_wn:-0}"
}

# T11: background starts per app - the guard's history first (the same sum its status shows:
# starts outside a session plus the waker starts, minus the ones the user opened), else the
# ledger of this boot. days10: tenths of days the history spans (0 unknown).
_loops() {
  mkdir -p "${LOUT%/*}" 2>/dev/null
  _lt="$(_now)"; _src=none; _d10=0; _rows=''
  if [ -s "$ZHIST" ]; then
    _rows="$(awk 'NF == 7 && $1 ~ /^[A-Za-z0-9_.]+$/ && $1 !~ /_zygote$/ { b = $2 + $3 - $4; if (b > 0) print b, $1 }' "$ZHIST" 2>/dev/null | sort -k1,1nr | head -n 8)"
    _hf="$(sed -n '1s/^b [^ ]* \([0-9]*\)$/\1/p' "$ZHIST" 2>/dev/null)"
    case "$_hf$_lt" in ''|*[!0-9]*) _d10=0 ;; *) [ "$_lt" -gt "$_hf" ] && _d10=$(( (_lt - _hf) * 10 / 86400 )) ;; esac
    [ -n "$_rows" ] && _src=history
  fi
  if [ -z "$_rows" ]; then
    _rows="$(cat "$ZRUN"/state.*.tsv 2>/dev/null | awk -F'\t' '$1 == "L" && $2 ~ /^[A-Za-z0-9_.]+$/ && $2 !~ /_zygote$/ { n[$2] += $4; t[$2] += $5 }
      END { for (p in n) { b = n[p] - t[p]; if (b > 0) print b, p } }' | sort -k1,1nr | head -n 8)"
    [ -n "$_rows" ] && { _src=ledger; _d10=0; }
  fi
  _usr=''
  [ -n "$_rows" ] && _usr="$("$PM" list packages -3 2>/dev/null | sed -n 's/^package:\([A-Za-z0-9_.]*\).*/\1/p')"
  {
    echo "at=$_lt"
    echo "src=$_src"
    echo "days10=$_d10"
    printf '%s\n' "$_rows" | while read -r _b _p; do
      [ -n "$_p" ] || continue
      _sy=1
      if [ -n "$_usr" ] && printf '%s\n' "$_usr" | grep -qxF "$_p"; then _sy=0; fi
      echo "loop|$_p|$_b|$_sy"
    done
  } > "$LOUT.tmp" 2>/dev/null && mv -f "$LOUT.tmp" "$LOUT"
  _ln="$(grep -c '^loop|' "$LOUT" 2>/dev/null)"
  echo "result=ok src=$_src loops=${_ln:-0}"
}

_status() {
  for _k in ret_30m warm_30m cold_30m unknown_30m warm_pct_30m ret_4h warm_4h cold_4h unknown_4h warm_pct_4h \
            ret_24h warm_24h cold_24h unknown_24h warm_pct_24h jank_samples jank_frames jank_janky jank_pct_x10 jank_win_ms; do
    echo "$_k=$(_get "mt_$_k" "$GSTATE")"
  done
  for _k in scan_at exit_scans exit_lowmem exit_system exit_user exit_crash exit_self exit_cached exit_freezer \
            switch_n switch_med_ms \
            switch_warm_n switch_warm_med_ms switch_cold_n switch_cold_med_ms; do
    echo "$_k=$(_get "$_k" "$OUT")"
  done
}

case "${1:-}" in
  gfx) _gfx "${2:-}" ;;
  scan) _scan ;;
  status) _status ;;
  win) _win ;;
  loops) _loops ;;
  *) echo 'usage: asb_multitask.sh gfx <package> | scan | status | win | loops' >&2; exit 2 ;;
esac
exit 0
