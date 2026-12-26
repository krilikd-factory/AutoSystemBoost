#!/system/bin/sh
# asb_zygisk_bench.sh run [token]|last|history - the Zygisk provider tester (Zygisk category, one tap).
#
# One run, only when asked: what the active provider's own processes hold (Private_Dirty, Swap,
# Pss from smaps_rollup, threads, CPU ticks during the test), what Zygote holds, and 1 warmup +
# 8 cold starts of Settings (am start -W -S: median, IQR, max). Conditions are recorded with
# every row; a new run is compared only with the newest earlier row taken under the same build,
# kernel, ASB version, Zygisk module set, ASB library state, profile, charging and USAP state.
# |delta| within the larger IQR is "no visible difference"; no percentages, no scores.
#
# Provider processes are found by executable path, not by name: every PID whose /proc/PID/exe
# points inside the provider's module directory (evidence=module:<dir> of the shared registry).
# Magisk's built-in Zygisk runs inside magiskd and YukiSU's inside the kernel/ksud: their cost
# cannot be separated and is not shown as zero.
#
# Refuses (state=refused, nothing launched): screen_off, locked, hot (thermal status >= 2 or
# battery >= 42.0 C), battery_saver (or battery < 15%), boot_settling (uptime < 300 s),
# provider_ambiguous. No provider at all is allowed: that row is the baseline.
#
# Writes only /data/adb/asb/zygisk_bench.tsv (header + last 30 rows), zygisk_bench.last, the
# lock /dev/.asb/zbench.lock and the last tap's token /dev/.asb/zbench.id. No timer, no network, no module is switched on or off.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
MODS="${ASB_ZB_MODULES:-${MODDIR%/*}}"
ADB="${ASB_ZB_ADB:-/data/adb}"
PROC="${ASB_ZB_PROC:-/proc}"
STATE="${ASB_ZB_STATE:-/data/adb/asb}"
RUN="${ASB_ZB_RUN:-/dev/.asb}"
BATT="${ASB_ZB_BATT:-/sys/class/power_supply/battery}"
LOCK="$RUN/zbench.lock"
HIST="$STATE/zygisk_bench.tsv"
LAST="$STATE/zygisk_bench.last"
KEEP=30
RUNS=8
PKG=com.android.settings
COLS='ts boot_id asb_version provider_display provider_version provider_scope fp_hash kernel zmods_sig asb_zlib profile usap charging thermal_status bat_temp_dc cold_n cold_med_ms cold_iqr_ms cold_max_ms prov_n prov_pss_kb prov_pdirty_kb prov_swap_kb prov_cpu_test_ticks zy_rss_kb zy_pdirty_kb'

_zc() { printf '%s' "$1" | tr -d '\r\n\t' | tr -cd 'A-Za-z0-9._: +-' | cut -c1-40; }
_kv() { printf '%s\n' "$2" | sed -n "s/^$1=//p" | head -n 1; }
_num() { case "$1" in ''|*[!0-9]*) echo "${2:-0}" ;; *) echo "$1" ;; esac; }

# smaps_rollup sums for a PID list: "rss pss private_dirty swap".
_zb_mem() {
  for _p in $1; do cat "$PROC/$_p/smaps_rollup" 2>/dev/null; done | \
    awk '/^Rss:/ {r += $2} /^Pss:/ {p += $2} /^Private_Dirty:/ {d += $2} /^Swap:/ {s += $2} END {printf "%d %d %d %d\n", r, p, d, s}'
}
_zb_threads() { for _p in $1; do cat "$PROC/$_p/status" 2>/dev/null; done | awk '/^Threads:/ {t += $2} END {print t + 0}'; }
# utime + stime + cutime + cstime (fields 14-17), after the "pid (comm) " prefix.
_zb_ticks() {
  for _p in $1; do cat "$PROC/$_p/stat" 2>/dev/null; echo; done | \
    awk 'NF {s = $0; sub(/^.*\) /, "", s); split(s, a, " "); t += a[12] + a[13] + a[14] + a[15]} END {print t + 0}'
}
# Every PID whose executable lies under the directory $1 (one ls, not a readlink per PID).
_zb_pids() {
  ls -l "$PROC"/[0-9]*/exe 2>/dev/null | awk -v d="$1/" '
    { i = index($0, " -> "); if (!i) next
      if (index(substr($0, i + 4), d) != 1) next
      n = split(substr($0, 1, i - 1), f, " "); p = f[n]; sub(/\/exe$/, "", p); sub(/^.*\//, "", p)
      if (p ~ /^[0-9]+$/) printf "%s ", p }'
}

_zb_screen_off() {
  _gp=""; read -r _gp < "${ASB_ZB_GOVPID:-$RUN/governor.pid}" 2>/dev/null
  case "$_gp" in ''|*[!0-9]*) ;; *)
    if kill -0 "$_gp" 2>/dev/null; then
      [ "$(grep -m1 '^screen=' "${ASB_ZB_STATEF:-$RUN/state}" 2>/dev/null | cut -d= -f2)" = 0 ]; return
    fi ;;
  esac
  _w="$(dumpsys power 2>/dev/null | grep -m1 'mWakefulness=' | sed 's/.*mWakefulness=//; s/[^A-Za-z].*//')"
  case "$_w" in Awake) return 1 ;; ?*) return 0 ;; esac
  # mWakefulness is missing on some OnePlus builds: the tracing screen state (2/6 = on).
  case "$(getprop debug.tracing.screen_state 2>/dev/null)" in 1|3|4|5) return 0 ;; esac
  return 1
}

_zb_conditions() {
  _reg="$(MODDIR="$MODDIR" ASB_ZP_MODULES="$MODS" ASB_ZP_ADB="$ADB" sh "$MODDIR/runtime/asb_zygisk_providers.sh" show 2>/dev/null)"
  KIND="$(_kv provider_kind "$_reg")"; INST="$(_kv install_state "$_reg")"; EVID="$(_kv evidence "$_reg")"
  DISP="$(_kv provider_display "$_reg")"; PVER="$(_kv provider_version "$_reg")"
  case "$INST" in
    present) case "$KIND:$(_kv injection_model "$_reg")" in
        magisk_builtin:*) SCOPE=shared_with_root ;;
        *:kernel) SCOPE=builtin_not_separable ;;
        *) case "$EVID" in module:?*) SCOPE=module; PDIR="$MODS/${EVID#module:}" ;; *) SCOPE=unknown ;; esac ;;
      esac ;;
    ambiguous) SCOPE=ambiguous ;;
    unknown|'') SCOPE=unknown ;;
    *) SCOPE=none; KIND=none; DISP=none; PVER=- ;;
  esac
  [ "$(_num "$(_kv enabled_providers "$_reg")")" -gt 1 ] && SCOPE=ambiguous
  ROOTS="$(_kv root_stack "$_reg")"
  read -r BOOTID < "$PROC/sys/kernel/random/boot_id" 2>/dev/null
  _up=""; read -r _up _x < "$PROC/uptime" 2>/dev/null; UPTIME="$(_num "${_up%%.*}")"
  MEMAV="$(awk '/^MemAvailable:/ {print $2; exit}' "$PROC/meminfo" 2>/dev/null)"
  ASBV="$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1)"
  FPH="$(getprop ro.build.fingerprint 2>/dev/null | cksum | cut -d' ' -f1)"
  # Two builds of one kernel version are not comparable rows: the stack id goes first, _zc cuts at 40.
  AK_REL=''; AK_STACK=''
  if [ -r "$MODDIR/runtime/asb_kernel_id.sh" ]; then
    ASB_PROC_VERSION="${ASB_PROC_VERSION:-$PROC/version}"; . "$MODDIR/runtime/asb_kernel_id.sh"; asb_kernel_read
  else AK_REL="$(uname -r 2>/dev/null)"; fi
  KERN="${AK_STACK:+$AK_STACK }$AK_REL"
  PROFILE="$(tr -d ' \t\r\n' < "$MODDIR/current_profile" 2>/dev/null)"
  case "$(getprop persist.device_config.runtime_native.usap_pool_enabled 2>/dev/null)" in true|1) USAP=1 ;; *) USAP=0 ;; esac
  # Other enabled Zygisk modules: their number and a checksum of their directory names only.
  _zm=""; for _d in "$MODS"/*/zygisk; do
    _m="${_d%/zygisk}"; [ -d "$_d" ] && [ "$_m" != "$MODDIR" ] || continue
    [ -e "$_m/disable" ] || [ -e "$_m/remove" ] || _zm="$_zm${_m##*/}
"
  done
  ZMODS="$(printf '%s' "$_zm" | grep -c .)"; ZSIG="$(printf '%s' "$_zm" | LC_ALL=C sort | cksum | cut -d' ' -f1)"
  if [ ! -d "$MODDIR/zygisk" ]; then ZLIB=absent; elif [ -e "$MODDIR/zygisk/dormant" ]; then ZLIB=dormant; else ZLIB=loaded; fi
  THERM="$(_num "$(dumpsys thermalservice 2>/dev/null | awk '/Thermal Status:/ {print $NF + 0; exit}')")"
  _t=""; read -r _t < "$BATT/temp" 2>/dev/null; BTEMP="$(_num "$_t" -)"
  _l=""; read -r _l < "$BATT/capacity" 2>/dev/null; LEVEL="$(_num "$_l" -)"
  _s=""; read -r _s < "$BATT/status" 2>/dev/null
  case "$_s" in Charging|Full) CHG=1 ;; *) CHG=0 ;; esac
  LOWP=0; [ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh" && \
    [ "$(asb_set_get global low_power 2>/dev/null)" = 1 ] && LOWP=1
}

_zb_refusal() {
  [ "$SCOPE" = ambiguous ] && { echo provider_ambiguous; return; }
  _zb_screen_off && { echo screen_off; return; }
  dumpsys window 2>/dev/null | grep -Eq 'mDreamingLockscreen=true|mShowingLockscreen=true' && { echo locked; return; }
  { [ "$THERM" -ge 2 ] || { [ "$BTEMP" != - ] && [ "$BTEMP" -ge 420 ]; }; } && { echo hot; return; }
  { [ "$LOWP" = 1 ] || { [ "$LEVEL" != - ] && [ "$LEVEL" -lt 15 ]; }; } && { echo battery_saver; return; }
  [ "$UPTIME" -lt 300 ] && { echo boot_settling; return; }
  echo none
}

# One cold start; prints "total wait" for a valid one, nothing otherwise.
_zb_launch() {
  _o="$(am start -W -S -n "$COMP" 2>&1)"
  _tt="$(printf '%s\n' "$_o" | sed -n 's/^TotalTime: *\([0-9]*\).*/\1/p' | head -n 1)"
  _wt="$(printf '%s\n' "$_o" | sed -n 's/^WaitTime: *\([0-9]*\).*/\1/p' | head -n 1)"
  printf '%s\n' "$_o" | grep -q '^Status: ok' && printf '%s\n' "$_o" | grep -q '^LaunchState: COLD' || return 0
  [ "$(_num "$_tt")" -ge 1 ] && [ "$_tt" -le 20000 ] || return 0
  # The keyguard, a touch or another window on top makes the number meaningless.
  dumpsys activity activities 2>/dev/null | grep -m1 -E 'topResumedActivity|mResumedActivity' | grep -q "$PKG/" || return 0
  echo "$_tt $(_num "$_wt")"
}
# Sorted numbers on stdin -> "n median min max iqr" (nearest-rank quartiles).
_zb_stats() {
  sort -n | awk 'NF {v[++n] = $1} END {
    if (!n) { print "0 0 0 0 0"; exit }
    m = (n % 2) ? v[(n + 1) / 2] : int((v[n / 2] + v[n / 2 + 1]) / 2 + 0.5)
    a = int(n * 0.25); if (a < n * 0.25) a++; b = int(n * 0.75); if (b < n * 0.75) b++
    if (a < 1) a = 1
    print n, m, v[1], v[n], v[b] - v[a] }'
}

_zb_emit() {
  echo schema=1; echo "state=$1"; echo "reason=$2"
  for _k in ts boot_id asb_version fp_hash kernel provider_kind provider_display provider_version root_stack provider_scope \
            zmods zmods_sig asb_zlib profile usap thermal_status bat_temp_dc charging level low_power uptime_s mem_avail_kb; do
    case "$_k" in
      ts) _v="$TS" ;; boot_id) _v="$BOOTID" ;; asb_version) _v="$ASBV" ;; fp_hash) _v="$FPH" ;; kernel) _v="$KERN" ;;
      provider_kind) _v="$KIND" ;; provider_display) _v="$DISP" ;; provider_version) _v="$PVER" ;; root_stack) _v="$ROOTS" ;;
      provider_scope) _v="$SCOPE" ;; zmods) _v="$ZMODS" ;; zmods_sig) _v="$ZSIG" ;; asb_zlib) _v="$ZLIB" ;; profile) _v="$PROFILE" ;;
      usap) _v="$USAP" ;; thermal_status) _v="$THERM" ;; bat_temp_dc) _v="$BTEMP" ;; charging) _v="$CHG" ;; level) _v="$LEVEL" ;;
      low_power) _v="$LOWP" ;; uptime_s) _v="$UPTIME" ;; mem_avail_kb) _v="$MEMAV" ;;
    esac
    _v="$(_zc "$_v")"; echo "$_k=${_v:--}"
  done
}

_zb_unlock() {
  [ "$_launched" = 1 ] && am force-stop "$PKG" >/dev/null 2>&1
  rmdir "$LOCK" 2>/dev/null
}

zb_run() {
  mkdir -p "$RUN" "$STATE" 2>/dev/null
  # $1 is the WebUI's per-tap token: a repeat call for a tap whose launches already began (the
  # blocking re-read after a lost detached job) never measures again.
  _id="$(_zc "$1")"; _prev=""; read -r _prev 2>/dev/null < "$RUN/zbench.id"
  if [ -n "$_id" ] && [ "$_prev" = "$_id" ]; then
    if [ -d "$LOCK" ]; then printf 'schema=1\nstate=busy\nreason=busy\n'
    elif grep -qxF "run_id=$_id" "$LAST" 2>/dev/null; then cat "$LAST"
    else printf 'schema=1\nstate=failed\nreason=interrupted\n'; fi
    return 0
  fi
  if ! mkdir "$LOCK" 2>/dev/null; then
    _now="$(date +%s)"; _lt="$(stat -c %Y "$LOCK" 2>/dev/null)"
    if [ $(( $(_num "$_now") - $(_num "$_lt" "$_now") )) -lt 300 ] || ! { rmdir "$LOCK" 2>/dev/null && mkdir "$LOCK" 2>/dev/null; }; then
      printf 'schema=1\nstate=busy\nreason=busy\n'; return 0
    fi
  fi
  _launched=0
  trap '_zb_unlock' EXIT
  trap 'exit 1' HUP INT TERM
  TS="$(date +%s)"
  _zb_conditions
  _why="$(_zb_refusal)"
  [ "$_why" = none ] || { _zb_emit refused "$_why"; return 0; }
  if [ -z "$(pm path "$PKG" 2>/dev/null)" ]; then _zb_emit failed no_settings; return 0; fi
  COMP="$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER "$PKG" 2>/dev/null | tail -n 1 | tr -cd 'A-Za-z0-9_./$')"
  case "$COMP" in "$PKG"/*) ;; *) COMP="$PKG/.Settings" ;; esac
  PIDS=""; [ "$SCOPE" = module ] && PIDS="$(_zb_pids "$PDIR")"
  # A provider module with no process found (daemon down, exe elsewhere): not measured, not zero.
  [ "$SCOPE" = module ] && [ -z "$PIDS" ] && SCOPE=not_running
  ZY="$(pidof zygote64 2>/dev/null | awk '{print $1}')"; [ -n "$ZY" ] || ZY="$(pidof zygote 2>/dev/null | awk '{print $1}')"
  set -- $(_zb_mem "$PIDS"); P_RSS=$1; P_PSS=$2; P_PD=$3; P_SW=$4
  P_THR="$(_zb_threads "$PIDS")"; T0="$(_zb_ticks "$PIDS")"
  set -- $(_zb_mem "$ZY"); Z_RSS=$1; Z_PSS=$2; Z_PD=$3; Z_SW=$4
  Z_THR="$(_zb_threads "$ZY")"
  printf '%s\n' "$_id" > "$RUN/zbench.id"
  _launched=1
  _zb_launch >/dev/null; sleep 2
  _cold=""; _wait=""; _ok=0; _bad=0; _streak=0; _tries=0
  while [ "$_ok" -lt "$RUNS" ] && [ "$_tries" -lt $((RUNS + 4)) ]; do
    _tries=$((_tries + 1))
    _r="$(_zb_launch)"
    if [ -n "$_r" ]; then _cold="$_cold ${_r% *}"; _wait="$_wait ${_r#* }"; _ok=$((_ok + 1)); _streak=0
    else _bad=$((_bad + 1)); _streak=$((_streak + 1)); [ "$_streak" -ge 2 ] && break; fi
    sleep 2
  done
  T1="$(_zb_ticks "$PIDS")"
  set -- $(printf '%s\n' $_cold | _zb_stats); C_N=$1; C_MED=$2; C_MIN=$3; C_MAX=$4; C_IQR=$5
  [ "$C_N" -ge "$RUNS" ] || { _zb_emit failed launch_invalid; echo "cold_n=$C_N"; echo "cold_discarded=$_bad"; return 0; }
  set -- $(printf '%s\n' $_wait | _zb_stats); W_MED=$2
  HZ="$(_num "$(getconf CLK_TCK 2>/dev/null)" 100)"; [ "$HZ" -gt 0 ] || HZ=100
  _tk=$((T1 - T0)); [ "$_tk" -ge 0 ] || _tk=0
  {
    _zb_emit done none
    [ -z "$_id" ] || echo "run_id=$_id"
    case "$SCOPE" in
      module) printf 'prov_n=%s\nprov_rss_kb=%s\nprov_pss_kb=%s\nprov_pdirty_kb=%s\nprov_swap_kb=%s\nprov_threads=%s\nprov_cpu_test_ticks=%s\nprov_cpu_test_ms=%s\n' \
                "$(printf '%s' "$PIDS" | wc -w | tr -d ' ')" "$P_RSS" "$P_PSS" "$P_PD" "$P_SW" "$P_THR" "$_tk" $((_tk * 1000 / HZ)) ;;
      *) printf 'prov_n=-\n' ;;
    esac
    printf 'zy_rss_kb=%s\nzy_pss_kb=%s\nzy_pdirty_kb=%s\nzy_swap_kb=%s\nzy_threads=%s\n' "$Z_RSS" "$Z_PSS" "$Z_PD" "$Z_SW" "$Z_THR"
    printf 'cold_n=%s\ncold_discarded=%s\ncold_med_ms=%s\ncold_min_ms=%s\ncold_max_ms=%s\ncold_iqr_ms=%s\nwait_med_ms=%s\n' \
      "$C_N" "$_bad" "$C_MED" "$C_MIN" "$C_MAX" "$C_IQR" "$W_MED"
  } > "$LAST.tmp"
  _row="$(awk -F= -v cols="$COLS" 'NR == FNR { v[$1] = substr($0, length($1) + 2); next } END {
      n = split(cols, c, " "); s = ""
      for (i = 1; i <= n; i++) { x = (c[i] in v) ? v[c[i]] : "-"; if (x == "") x = "-"; s = s (i > 1 ? "\t" : "") x }
      print s }' "$LAST.tmp" /dev/null)"
  _zb_compare "$_row" >> "$LAST.tmp"
  _zb_hist_lines >> "$LAST.tmp"
  {
    echo "#$(echo "$COLS" | tr ' ' '\t')"
    { grep -v '^#' "$HIST" 2>/dev/null; printf '%s\n' "$_row"; } | tail -n "$KEEP"
  } > "$HIST.tmp" && mv -f "$HIST.tmp" "$HIST"
  mv -f "$LAST.tmp" "$LAST"
  cat "$LAST"
}

# The newest earlier row with the same comparison key; prints cmp_* lines.
_zb_compare() {
  grep -v '^#' "$HIST" 2>/dev/null | awk -F'\t' -v cur="$1" -v cols="$COLS" '
    BEGIN { n = split(cols, c, " "); for (i = 1; i <= n; i++) ix[c[i]] = i; split(cur, me, "\t")
            k = "asb_version fp_hash kernel zmods_sig asb_zlib profile usap charging"; nk = split(k, key, " ") }
    { ok = ($(ix["cold_n"]) + 0 >= 5)
      for (j = 1; j <= nk; j++) if ($(ix[key[j]]) != me[ix[key[j]]]) ok = 0
      if (ok) { best = $0 } }
    END {
      if (best == "") { print "cmp_verdict=none"; exit }
      split(best, p, "\t")
      a = me[ix["cold_med_ms"]] + 0; b = p[ix["cold_med_ms"]] + 0; d = a - b
      q = me[ix["cold_iqr_ms"]] + 0; if (p[ix["cold_iqr_ms"]] + 0 > q) q = p[ix["cold_iqr_ms"]] + 0
      print "cmp_verdict=" ((d <= q && -d <= q) ? "same" : "diff")
      print "cmp_ts=" p[ix["ts"]]; print "cmp_provider=" p[ix["provider_display"]]; print "cmp_provider_version=" p[ix["provider_version"]]
      print "cmp_cold_med_ms=" b; print "cmp_delta_ms=" d
      if (me[ix["prov_pdirty_kb"]] != "-" && p[ix["prov_pdirty_kb"]] != "-")
        print "cmp_prov_mem_delta_kb=" (me[ix["prov_pdirty_kb"]] + me[ix["prov_swap_kb"]]) - (p[ix["prov_pdirty_kb"]] + p[ix["prov_swap_kb"]]) }'
}
# Up to five earlier rows, newest first: hist=<provider>|<version>|<median>|<iqr>|<ts>
_zb_hist_lines() {
  grep -v '^#' "$HIST" 2>/dev/null | tail -n 5 | awk -F'\t' '{ l[NR] = "hist=" $4 "|" $5 "|" $17 "|" $18 "|" $1 } END { for (i = NR; i >= 1; i--) print l[i] }'
}

case "${1:-last}" in
  run) zb_run "$2" ;;
  last) if [ -s "$LAST" ]; then cat "$LAST"; else printf 'schema=1\nstate=none\nreason=none\n'; fi ;;
  history) cat "$HIST" 2>/dev/null; true ;;
  *) echo 'usage: asb_zygisk_bench.sh run [token]|last|history' >&2; exit 2 ;;
esac
