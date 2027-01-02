#!/system/bin/sh
# ===================================================================== ASB GLOBAL DIAGNOSTIC —
# AutoSystemBoost full system audit
# ===================================================================== Easiest way to run
# (module installs a launcher on PATH): su -c asbdiag
#
#  Or run the script directly:
#       su -c 'sh /data/adb/modules/AutoSystemBoost/tools/asb_diag.sh'
#
# Write probes are disabled by default. They temporarily change live CPU/GPU
# limits and can collide with a game, camera, thermal mitigation or PowerHAL.
# Run them only on an idle device with explicit consent:
#       su -c 'sh /data/adb/modules/AutoSystemBoost/tools/asb_diag.sh --write-test'
#
# It inspects the LIVE system — the real mounted files and the real runtime properties/settings
# the OS is using right now — across every area ASB touches: module status, mounts, audio,
# bluetooth, GPS, Wi-Fi, network/TCP, camera, performance, display, props and the WebUI config.
#
# The full report is printed and, for a direct terminal run, saved beside Infinite Log in
# /sdcard/ASB/logs/asb_diag_report.txt. WebUI sets ASB_DIAG_NO_SIDE_COPIES=1 because its
# bounded wrapper already writes the timestamped report; no Download or /sdcard-root copy.

# Live update (V66 test36): /system/bin/asbdiag is the copy mounted at boot. After an update
# applied without a reboot it would run the previous version's checks against the new module,
# so it hands over to the module's own copy whenever the two differ. The WebUI always runs the
# module's copy; the variable stops any second hand-over.
if [ "${ASB_DIAG_FORWARDED:-0}" != 1 ] && [ "$0" = /system/bin/asbdiag ] \
   && [ -f /data/adb/modules/AutoSystemBoost/system/bin/asbdiag ] \
   && ! cmp -s /system/bin/asbdiag /data/adb/modules/AutoSystemBoost/system/bin/asbdiag 2>/dev/null; then
  ASB_DIAG_FORWARDED=1
  export ASB_DIAG_FORWARDED
  exec sh /data/adb/modules/AutoSystemBoost/system/bin/asbdiag "$@"
fi

# Read settings the way the module does.
# Without this the report showed "Failure calling service settings" for every value on a
# device where the module itself was already working through the content provider -
# the diagnostic was describing its own broken reads, not the module.
[ -f /data/adb/modules/AutoSystemBoost/runtime/asb_settings.sh ] && \
  . /data/adb/modules/AutoSystemBoost/runtime/asb_settings.sh

WRITE_TEST=0
[ "${1:-}" = "--write-test" ] && WRITE_TEST=1
if [ "${ASB_DIAG_NO_SIDE_COPIES:-0}" = 1 ]; then
  OUT1=""; OUT2=""
else
  OUT1="/sdcard/ASB/logs/asb_diag_report.txt"; OUT2=""
  mkdir -p "${OUT1%/*}" 2>/dev/null || OUT1=""
  [ -n "$OUT1" ] && { true > "$OUT1" 2>/dev/null || OUT1=""; }
fi

# L12: a [WARN] line (sleep failing, a HAL abort) was in no total - the closing line read clean.
WARNN=0
P()  { case "$1" in '  [WARN]'*) WARNN=$((WARNN+1)) ;; esac; printf '%s\n' "$1"; [ -n "$OUT1" ] && printf '%s\n' "$1" >> "$OUT1"; [ -n "$OUT2" ] && printf '%s\n' "$1" >> "$OUT2"; return 0; }
HR() { P "----------------------------------------------------------------"; }
# D12: per-section wall time, so a slow report names its slow sections. mksh's EPOCHREALTIME
# costs no fork; arithmetic stays relative to the start second (mksh integers are 32-bit).
_ms_now() {
  case "${EPOCHREALTIME:-}" in
    *[.,]*) _s="${EPOCHREALTIME%[.,]*}"; _f="${EPOCHREALTIME#*[.,]}000"; _f="${_f%"${_f#???}"}" ;;
    *) _s="$(date +%s 2>/dev/null)"; _f=000 ;;
  esac
  case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
  [ -n "${_SEC_S0:-}" ] || _SEC_S0=$_s
  while case "$_f" in 0?*) true ;; *) false ;; esac; do _f="${_f#0}"; done
  _MS=$(( (_s - _SEC_S0) * 1000 + _f ))
}
_sec_mark() { _ms_now; [ -n "${_SEC_CUR:-}" ] && _SEC_T="${_SEC_T:-}$((_MS - _SEC_MS)) ${_SEC_CUR}
"; _SEC_MS=$_MS; }
_ms_now; _SEC_MS=$_MS; _SEC_CUR="start (environment, config)"
SEC(){ _sec_mark; _SEC_CUR="$(printf '%s' "$1" | cut -c1-60)"; P ""; P "================================================================"; P " $1"; P "================================================================"; }

# The /my_product bind owners (asb_ltpo_apply.sh, asb_mmfeed_apply.sh) mount in init's
# namespace (nsenter -t 1 -m), where the display and feedback services read the files. This
# shell can sit in the root manager's own namespace, whose /proc/mounts does not show those
# binds - a field report read "not bound" / "differs" from there. Read what init's namespace
# sees first; this shell's own view is the fallback when init's table is not readable.
_ns_mounted() {
  grep -qs " $1 " "${ASB_DIAG_INIT_MOUNTINFO:-/proc/1/mountinfo}" || grep -qs " $1 " "${ASB_DIAG_SELF_MOUNTS:-/proc/mounts}"
}
_ns_where() {
  _nw_i=no; _nw_s=no
  [ -r "${ASB_DIAG_INIT_MOUNTINFO:-/proc/1/mountinfo}" ] || _nw_i=unreadable
  grep -qs " $1 " "${ASB_DIAG_INIT_MOUNTINFO:-/proc/1/mountinfo}" && _nw_i=yes
  grep -qs " $1 " "${ASB_DIAG_SELF_MOUNTS:-/proc/mounts}" && _nw_s=yes
  printf 'init namespace=%s  this shell=%s' "$_nw_i" "$_nw_s"
}
_ns_cat() {
  if [ -z "${ASB_DIAG_NO_NSENTER:-}" ] && command -v nsenter >/dev/null 2>&1; then
    _nc_out="$(nsenter -t 1 -m -- cat "$1" 2>/dev/null)"
    [ -n "$_nc_out" ] && { printf '%s\n' "$_nc_out"; return 0; }
  fi
  cat "$1" 2>/dev/null
}
# Byte for byte, inside init's namespace when it can be entered: the payload path is the same
# there. (V66 test31: reading through $(...) dropped trailing newlines, so a JSON table without
# one always read "differs".)
_ns_enter() { [ -z "${ASB_DIAG_NO_NSENTER:-}" ] && command -v nsenter >/dev/null 2>&1 && nsenter -t 1 -m -- true 2>/dev/null; }
_ns_same() {
  if _ns_enter; then nsenter -t 1 -m -- cmp -s "$1" "$2" 2>/dev/null; return $?; fi
  cmp -s "$1" "$2" 2>/dev/null
}
_ns_hash() {
  if _ns_enter; then nsenter -t 1 -m -- sha256sum "$1" 2>/dev/null | cut -c1-12; return 0; fi
  sha256sum "$1" 2>/dev/null | cut -c1-12
}
# Every entry stacked at a path in init's mountinfo, oldest first: count and sources (field 4 of
# mountinfo is the source root, after " - " the fs type and device).
_ns_mounts() {
  awk -v t="$1" '$5 == t { n++; s = s (s ? "; " : "") $4 " " $(NF-1) } END { printf "%d%s", n, (s ? " (" s ")" : "") }' \
    "${ASB_DIAG_INIT_MOUNTINFO:-/proc/1/mountinfo}" 2>/dev/null
}
_ns_log() {
  grep -s "action=$1 " "${ASB_DIAG_MOUNTS_LOG:-/data/adb/asb/vendor_mounts.log}" | tail -n 3 | while IFS= read -r _nl; do P "    $_nl"; done
}

PASS=0; FAIL=0; NA=0; INFO=0; OFFN=0; OFF_LIST=""; CHK_LIST=""
# verdict: $1 label  $2 expected  $3 actual  $4 mode(eq|has|ge|present)
V() {
  _l="$1"; _e="$2"; _a="$3"; _m="${4:-eq}"; _st="FAIL"
  case "$_m" in
    eq)      [ "$_a" = "$_e" ] && _st="PASS" ;;
    has)     printf '%s' "$_a" | grep -q -- "$_e" && _st="PASS" ;;
    ge)      [ -n "$_a" ] && [ "$_a" -ge "$_e" ] 2>/dev/null && _st="PASS" ;;
    le)      [ -n "$_a" ] && [ "$_a" -le "$_e" ] 2>/dev/null && _st="PASS" ;;
    present) [ -n "$_a" ] && _st="PASS" ;;
  esac
  if [ -z "$_a" ] && [ "$_m" != "eq" ]; then _st="N/A "; NA=$((NA+1));
  elif [ "$_st" = "PASS" ]; then PASS=$((PASS+1));
  else FAIL=$((FAIL+1)); fi
  P "  [$_st] $_l"
  [ "$_m" != "info" ] && P "         want: $_e   live: ${_a:-<none>}"
  CHK_LIST="${CHK_LIST}${_st}	${_l}	${_e}	${_a}
"
}
NOTE(){ P "  (i) $1"; INFO=$((INFO+1)); }
# L12: a setting that is on but not in effect - the ROM ignores it, or it waits for a reboot. A
# note alone let the verdict say "everything ... is in effect" over an ignored volume scale.
NIE_LIST=""
NIE(){ NOTE "$1"; case ", $NIE_LIST, " in *", $2, "*) : ;; *) NIE_LIST="${NIE_LIST:+$NIE_LIST, }$2" ;; esac; }
# KriZygisk K4: did KriZygisk find this build's Zygote native methods? hook.cpp logs, from
# zygote, "no matching signature for <method>" when none of a method's known variants is
# registered (a new Android changed the JNI signature): Zygisk modules then never load in that
# process class. Only logcat carries it, so the answer is trusted only while the log still
# reaches back to zygote's start. $1 = logcat text, $2 = oldest log epoch, $3 = zygote start epoch.
kz_jni_verdict() {
  _kj_miss="$(sed -n 's/.*zygisk-core[0-9]*.*no matching signature for \([A-Za-z]*\);.*/\1/p' "$1" 2>/dev/null | sort -u | tr '\n' ' ' | sed 's/ $//')"
  _kj_vm="$(grep -c 'zygisk-core[0-9]*.*JNI_GetCreatedJavaVMs not found' "$1" 2>/dev/null)"
  if [ -n "$_kj_miss" ]; then
    echo "mismatch|$_kj_miss"
  elif [ "${_kj_vm:-0}" -gt 0 ] 2>/dev/null; then
    echo "no_vm|JNI_GetCreatedJavaVMs"
  elif [ -n "$2" ] && [ -n "$3" ] && [ "$2" -gt 0 ] 2>/dev/null && [ "$3" -gt 0 ] 2>/dev/null && [ "$2" -le "$3" ]; then
    echo "matched|nativeForkAndSpecialize nativeSpecializeAppProcess nativeForkSystemServer"
  else
    echo "unknown|"
  fi
}

# KriZygisk events.log ("<unix_seconds> <text>"): the last lines as "age  text". Tokens with two
# or more dots (package names) are masked; module ids stay. $1 = now (epoch), stdin = the lines.
kz_events_fmt() {
  awk -v now="$1" '$1 ~ /^[0-9]+$/ { t = $1; sub(/^[0-9]+[ \t]*/, ""); gsub(/[^ -~]/, "")
      gsub(/[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)(\.[A-Za-z0-9_]+)+/, "<app>")
      # Owner 24.12: "20783d ago  daemon started" - the daemon stamped the line (70303) before
      # the clock was set at boot. Such a stamp is no date: no age is made of it.
      if (t + 0 < 1000000000 && now + 0 >= 1000000000) { printf "%9s  %s  (stamped before the clock was set)\n", "at boot", substr($0, 1, 160); next }
      d = now - t; if (d < 0) d = 0
      a = (d < 3600) ? int(d / 60) "m" : (d < 86400) ? int(d / 3600) "h" int(d % 3600 / 60) "m" : int(d / 86400) "d"
      printf "%5s ago  %s\n", a, substr($0, 1, 160) }'
}
# The unlock-lift share for the report: the governor's lift_pct_now (the share in force) when the
# state has it, else the setting. Owner 24.12: "ceilings to 80%" was the setting, printed beside
# a line saying the lift reaches four fifths of it. $1 = unlock_lift_pct, $2 = lift_pct_now or empty.
lift_share_now() {
  case "$2" in ''|*[!0-9]*) return 1 ;; esac
  [ "$2" -ge 1 ] && [ "$2" -le 100 ] || return 1
  printf '%s\n' "$2"
}
lift_share_text() {
  _lst_n="$(lift_share_now "$1" "$2")" || _lst_n=""
  if [ -n "$_lst_n" ] && [ "$_lst_n" != "$1" ]; then echo "ceilings to ${_lst_n}% of hardware max now (unlock_lift_pct ${1}%)"
  else echo "ceilings to ${1}% of hardware max"; fi
}
# The lifts the governor refused, the wakes apart from the rest. The governor's total holds every
# refused lift - routine touches, app switches, cold starts and lock presses with the wakes -
# and the report called the sum "wakes not lifted": more of them than the screen came on.
# $1 = wake|other, $2 = unlock_lift_skips, $3 = unlock_wake_skips (empty: a governor that does
# not count them apart), $4 = unlock_lift_skip_arm, $5 = the reason of the last one, as text.
lift_refused_text() {
  case "$2" in ''|*[!0-9]*) return 0 ;; esac
  [ "$2" -gt 0 ] || return 0
  case "$3" in
    ''|*[!0-9]*)
      [ "$1" = wake ] && echo "lifts refused: $2 - wakes, touches, app switches, cold starts and lock presses together (last: $5)"
      return 0 ;;
  esac
  _lrt_o=$(( $2 - $3 )); [ "$_lrt_o" -ge 0 ] || _lrt_o=0
  case "$4" in ''|-|screen_on|glance) _lrt_k="" ;; *) _lrt_k="$(printf '%s' "$4" | tr '_' ' ')" ;; esac
  if [ "$1" = wake ]; then
    if [ -z "$_lrt_k" ] && [ "$3" -gt 0 ]; then echo "wakes not lifted: $3 (last: $5)"
    else echo "wakes not lifted: $3"; fi
  elif [ "$_lrt_o" -gt 0 ]; then
    if [ -n "$_lrt_k" ]; then echo "other lifts refused: ${_lrt_o} (touch / app switch / cold start / lock key; last: ${_lrt_k}, $5)"
    else echo "other lifts refused: ${_lrt_o} (touch / app switch / cold start / lock key)"; fi
  fi
}
# Smart authority rows from the desk's "class|name|set|now|days|need|n" lines (stdin). The day
# counter runs on after the report period ("report day 18 of 14"): the text stops at the need.
smart_auth_rows() {
  awk -F'|' '$1 == "class" {
      split("off report ask autopilot", L, " ")
      d = ($6 + 0 > 0 && $5 + 0 >= $6 + 0) ? $6 " of " $6 " (done)" : $5 " of " $6
      printf "    %-12s set %-9s now %-9s report day %s, would have changed %s time(s)\n", $2, L[$3 + 1], L[$4 + 1], d, $7 }'
}
# night_modem_idle does two things in the night window: it stretches TCP keepalive (any kernel)
# and gates the radio wake sources (needs a power/wakeup handle the kernel may not expose).
# Owner 24.12 / 13R: "will not reduce them here" read as "the switch does nothing", and a phone
# whose night window never ran read the same. $1 = setting, $2 = 1 when a gate record exists,
# $3 = wakeup-class nodes the gate matched, $4 = interfaces, $5 = gateable radio sources now,
# interface switches included (empty when not known), $6 = what the gate's last pass said of itself
# (failed = a switch did not take: the night pass then stops before the keepalive stretch),
# $7 = which hours count as night (only told while there is no record).
night_modem_text() {
  case "$1" in 1|on|true) ;; *) echo "night_modem_idle is OFF (setting) - the modem wakeup gate is disabled, not failing"; return 0 ;; esac
  if [ "$2" != 1 ]; then
    _nmt="no modem wakeup gate record yet - night_modem_idle is ON but the night window has not run since install (neither its keepalive stretch nor the modem wake gate has acted yet)"
    [ -n "${7:-}" ] && _nmt="$_nmt; it acts with the screen off $7"
    [ "${5:-}" = 0 ] && _nmt="$_nmt; when it runs, only the keepalive stretch will act - no radio wake source is gateable on this kernel"
    echo "$_nmt"; return 0
  fi
  [ "${6:-}" = failed ] && { echo "night_modem_idle: the last night pass failed - a wake source did not take the switch, the pass was rolled back and the keepalive stretch did not run"; return 0; }
  case "${3:-0}" in
    ''|0|*[!0-9]*) echo "night_modem_idle: keepalive stretch active in the night window · modem wake gate unavailable on this kernel (0 wake sources gateable, ${4:-0} interface switch(es) written)" ;;
    *) echo "night_modem_idle: keepalive stretch active in the night window · modem wake gate active ($3 wake source(s), ${4:-0} interface(s))" ;;
  esac
}
# Time Android itself held the CPU for an app's jobs and syncs, from batterystats on stdin:
# "Wake lock *job*/<pkg>/<class>: 9m 30s 100ms partial (69 times) ..." under the app's uid.
# $1 = packages to look for (space separated); prints "pkg|seconds" for each with any.
# Fleet 15R (24.12): an app on the explicit limit list read "9 min ... read-back confirms it"
# while the time was a work job restarting every 20 s. WAKE_LOCK=ignore stops the locks an app
# takes itself; a lock the system takes to run its job or sync is booked to the app all the same.
wl_job_locks() {
  awk -v pk="$1" '
    BEGIN { np = split(pk, P, " ") }
    /^ +Wake lock \*(job|sync)\*/ && / partial/ {
      l = $0; sub(/^ +Wake lock /, "", l); sub(/ partial.*/, "", l)
      d = l; while ((q = index(d, ": ")) > 0) d = substr(d, q + 2)
      nm = substr(l, 1, length(l) - length(d) - 2)
      n = split(d, t, " "); sec = 0
      for (i = 1; i <= n; i++) {
        v = t[i]; if (v ~ /^[0-9]+ms$/) continue
        if (v ~ /^[0-9]+d$/) sec += v * 86400; else if (v ~ /^[0-9]+h$/) sec += v * 3600
        else if (v ~ /^[0-9]+m$/) sec += v * 60; else if (v ~ /^[0-9]+s$/) sec += v + 0
      }
      for (i = 1; i <= np; i++) if (index(nm, "/" P[i] "/") || index(nm, "@" P[i] "/")) S[P[i]] += sec
    }
    END { for (i = 1; i <= np; i++) if (S[P[i]] > 0) printf "%s|%d\n", P[i], S[P[i]] }'
}
# The synthesised CPU floors of a device_bounds.env ($1), checked per cluster: a lighter profile
# must not hold a higher floor than a heavier one (Battery <= Balanced <= Performance). 13R
# 24.12: BATTERY_CPU_MIN_MID=614400 above BALANCED_CPU_MIN_MID=499200 sat in the list unnoticed.
bounds_floor_order() {
  awk -F= '/^(BATTERY|BALANCED|PERFORMANCE)_CPU_MIN_[A-Z0-9]+=[0-9]+$/ {
      p = $1; sub(/_CPU_MIN_.*/, "", p); c = $1; sub(/.*_CPU_MIN_/, "", c)
      V[p "." c] = $2 + 0; H[p "." c] = 1; if (!(c in S)) { S[c] = 1; O[++n] = c } }
    END { if (!n) exit
      for (i = 1; i <= n; i++) { c = O[i]; ok = ok (ok == "" ? "" : ", ") c
        if (H["BATTERY." c] && H["BALANCED." c] && V["BATTERY." c] > V["BALANCED." c])
          bad = bad (bad == "" ? "" : "; ") c " Battery " V["BATTERY." c] " > Balanced " V["BALANCED." c]
        if (H["BALANCED." c] && H["PERFORMANCE." c] && V["BALANCED." c] > V["PERFORMANCE." c])
          bad = bad (bad == "" ? "" : "; ") c " Balanced " V["BALANCED." c] " > Performance " V["PERFORMANCE." c] }
      if (bad == "") printf "floors ordered Battery <= Balanced <= Performance on every cluster (%s)\n", ok
      else printf "floors NOT ordered Battery <= Balanced <= Performance: %s - a lighter profile holds the higher floor there; include this report when you write about drain\n", bad }' "$1" 2>/dev/null
}
# Why nights are or are not learned, from the governor's state file ($1): the counts since it
# started and the last dark stretches. Prints nothing for a governor that does not publish them.
night_learn_text() {
  awk -F= '
    function hm(m) { return m < 0 ? "?" : sprintf("%02d:%02d", int(m / 60), m % 60) }
    function say(r) { gsub(/_/, " ", r); return r }
    $1 == "night_samples_accepted" { acc = $2 + 0 }
    $1 == "night_drops" { d = $2; have = 1 }
    $1 == "night_chains" { c = $2 }
    END {
      if (!have) exit
      n = split(d, a, ","); m = 0; why = ""
      for (i = 1; i <= n; i++) { split(a[i], b, ":"); if (b[2] + 0 > 0) { m += b[2]; why = why (why == "" ? "" : ", ") say(b[1]) " x" b[2] } }
      printf "nights since the governor started: %d learned, %d dark stretch(es) not learned%s\n", acc, m, (why == "" ? "" : " (" why ")")
      n = c == "" ? 0 : split(c, a, ",")
      for (i = 1; i <= n; i++) { split(a[i], b, ":"); printf "  %s-%s, dark %d h %02d min: %s\n", hm(b[1]), hm(b[2]), int(b[3] / 60), b[3] % 60, say(b[4]) }
    }' "$1" 2>/dev/null
}
# Play services trim: what is in force, from the outcome asb_gms_trim.sh records. Owner 24.12:
# gms_trim=strict on a ROM that keeps Play services Doze-exempt as a system entry runs as lite,
# and the report listed "strict" only. $1 = setting, $2 = recorded outcome. Silent without a
# known outcome.
gms_trim_text() {
  case "$2" in
    strict_system_exempt) _gtt="strict requested, lite in force (Play services is exempt by the ROM)" ;;
    strict_pushfix) _gtt="strict requested, lite in force (the push fix keeps Play services Doze-exempt)" ;;
    strict_removed) _gtt="strict in force (Play services is out of the Doze exemption list; notifications may lag)" ;;
    lite) _gtt="lite in force" ;;
    stock) _gtt="stock - nothing restricted" ;;
    *) return 1 ;;
  esac
  # The outcome is written when the trim runs; a setting changed since then is said as such.
  case "$1:$2" in
    strict:strict_*|lite:lite|stock:stock|:*) echo "Play services trim (gms_trim=${1:-?}): $_gtt" ;;
    *) echo "Play services trim (gms_trim=$1): last recorded outcome was for another setting ($_gtt) - it is recorded again when the trim next runs" ;;
  esac
}
# KRILIKD plan N1: the ten device checks of KRILIKD's device_evidence.py, filled in by ASB on the
# phone itself so a kernel build can be marked known-good from evidence instead of a manual
# checklist. Read-only; records pass/fail and counts, never names of networks, accounts or
# hardware ids. ASB_KRK_ROOT prefixes the file paths (tests). One line per check: name|state|reason.
krk_ev_checks() {
  _ke_r="${ASB_KRK_ROOT:-}"
  if [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ]; then
    echo "boot|passed|boot completed"
  else
    echo "boot|failed|sys.boot_completed is not 1"
  fi
  _ke_want=""
  for _ke_f in "$_ke_r/vendor_dlkm/lib/modules/modules.load" "$_ke_r/vendor/lib/modules/modules.load"; do
    [ -r "$_ke_f" ] && _ke_want="$_ke_want $(sed 's#.*/##; s#\.ko$##; s#-#_#g' "$_ke_f" | tr -cd 'A-Za-z0-9_\n' | tr '\n' ' ')"
  done
  _ke_n="$(printf '%s\n' $_ke_want | grep -c .)"
  if [ "${_ke_n:-0}" -eq 0 ]; then
    echo "vendor_modules|not_run|no modules.load list"
  else
    _ke_have="$(cut -d' ' -f1 "$_ke_r/proc/modules" 2>/dev/null | tr '\n' ' ')"
    _ke_miss=""; _ke_mc=0; _ke_skip=0
    _ke_wl=""; for _ke_f in "$_ke_r"/sys/class/net/wlan*; do [ -e "$_ke_f" ] && _ke_wl=1; done
    for _ke_m in $(printf '%s\n' $_ke_want | sort -u); do
      case " $_ke_have " in *" $_ke_m "*) continue ;; esac
      case "_${_ke_m}_" in *_test_*|*_tests_*|*_selftest_*|*_kunit_*) _ke_skip=$((_ke_skip+1)); continue ;; esac
      [ -n "$_ke_wl" ] && case "$_ke_m" in *wlan*|qca_cld*|icnss*|cnss*) _ke_skip=$((_ke_skip+1)); continue ;; esac
      _ke_mc=$((_ke_mc+1)); [ "$_ke_mc" -le 5 ] && _ke_miss="$_ke_miss $_ke_m"
    done
    _ke_n="$(printf '%s\n' $_ke_want | sort -u | grep -c .)"
    _ke_sym="$(krk_ev_dmesg | grep -cE 'disagrees about version of symbol|Unknown symbol|version magic')"
    _ke_sk=""; [ "$_ke_skip" -gt 0 ] && _ke_sk=", $_ke_skip test/WLAN not needed"
    if [ "$_ke_mc" -eq 0 ] && [ "${_ke_sym:-0}" -eq 0 ]; then
      echo "vendor_modules|passed|$((_ke_n - _ke_skip)) of $_ke_n loaded$_ke_sk"
    elif [ "$_ke_mc" -eq 0 ]; then
      echo "vendor_modules|failed|$((_ke_n - _ke_skip)) of $_ke_n loaded$_ke_sk, ${_ke_sym} symbol errors in dmesg"
    elif [ "${_ke_sym:-0}" -gt 0 ]; then
      echo "vendor_modules|failed|$_ke_mc of $_ke_n not loaded:$_ke_miss, ${_ke_sym} symbol errors in dmesg"
    else
      echo "vendor_modules|partial|$_ke_mc of $_ke_n not loaded:$_ke_miss$_ke_sk, 0 symbol errors in dmesg"
    fi
  fi
  _ke_touch="$(awk '/^I:/ { abs = "" } /^B: ABS=/ { sub(/^B: ABS=/, ""); n = split($0, w, " "); abs = w[n] }
    /^$/ && abs != "" { while (length(abs) < 16) abs = "0" abs; c = index("0123456789abcdef", tolower(substr(abs, 3, 1))) - 1
      if (c >= 0 && int(c / 2) % 4 == 3) t++; abs = "" }
    END { if (abs != "") { while (length(abs) < 16) abs = "0" abs; c = index("0123456789abcdef", tolower(substr(abs, 3, 1))) - 1
      if (c >= 0 && int(c / 2) % 4 == 3) t++ } print t + 0 }' "$_ke_r/proc/bus/input/devices" 2>/dev/null)"
  _ke_disp="$(dumpsys SurfaceFlinger --display-id 2>/dev/null | grep -c '^Display ')"
  if [ "${_ke_disp:-0}" -ge 1 ] && [ "${_ke_touch:-0}" -ge 1 ]; then
    echo "display_touch|passed|$_ke_disp display, $_ke_touch multi-touch input"
  elif [ "${_ke_disp:-0}" -ge 1 ]; then
    echo "display_touch|failed|no multi-touch input device"
  else
    echo "display_touch|failed|SurfaceFlinger lists no display"
  fi
  if [ -e "$_ke_r/sys/class/net/wlan0" ]; then
    echo "wifi|passed|wlan interface present"
  else
    echo "wifi|failed|no wlan interface (driver not up)"
  fi
  _ke_sim="$(getprop gsm.sim.state 2>/dev/null)"
  if [ "$(settings get global airplane_mode_on 2>/dev/null)" = 1 ]; then
    echo "cellular|not_run|airplane mode"
  else
    case ",$_ke_sim," in
      *,LOADED,*|*,READY,*)
        if dumpsys telephony.registry 2>/dev/null | grep -q 'RegState=0(IN_SERVICE)'; then
          echo "cellular|passed|in service"
        else
          echo "cellular|failed|SIM ready, not in service"
        fi ;;
      *) echo "cellular|not_run|no SIM ready" ;;
    esac
  fi
  _ke_cam="$(dumpsys media.camera 2>/dev/null | sed -n 's/^Number of camera devices: *\([0-9][0-9]*\).*/\1/p' | head -n 1)"
  if [ "${_ke_cam:-0}" -ge 1 ] 2>/dev/null; then
    echo "camera|passed|$_ke_cam camera devices"
  else
    echo "camera|failed|camera service lists no device"
  fi
  _ke_out="$(dumpsys media.audio_flinger 2>/dev/null | grep -c '^Output thread')"
  if [ "${_ke_out:-0}" -ge 1 ]; then
    echo "audio|passed|$_ke_out output threads"
  else
    echo "audio|failed|AudioFlinger has no output thread"
  fi
  _ke_t="${ASB_KRK_TMP:-/data/local/tmp}/.krk_ev.$$"
  if grep -q '^[^ ]* /data [^ ]* rw[, ]' "$_ke_r/proc/mounts" 2>/dev/null && echo krk > "$_ke_t" 2>/dev/null && [ "$(cat "$_ke_t" 2>/dev/null)" = krk ]; then
    echo "storage|passed|/data mounted rw, write and read back"
  else
    echo "storage|failed|/data is not writable"
  fi
  rm -f "$_ke_t"
  _ke_z="$(for _ke_f in "$_ke_r"/sys/class/thermal/thermal_zone*/temp; do cat "$_ke_f" 2>/dev/null; done | awk '$1 ~ /^-?[0-9]+$/ && $1 > -40000 && $1 < 150000 { n++ } END { print n + 0 }')"
  if [ "${_ke_z:-0}" -ge 3 ]; then
    echo "thermal|passed|$_ke_z thermal zones readable"
  else
    echo "thermal|failed|${_ke_z:-0} thermal zones readable"
  fi
  if [ -z "$MODDIR" ] || [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
    echo "asb|failed|module disabled or not found"
  elif [ "$(cat "$MODDIR/current_profile" 2>/dev/null)" = stock ] || pgrep -f '/bin/asb$' >/dev/null 2>&1; then
    echo "asb|passed|module enabled, governor in its profile state"
  else
    echo "asb|failed|governor not running"
  fi
}
# Section 10b's one dmesg read, through a heredoc: the phone's printf is /system/bin/printf, and a
# whole dmesg as one argument fails with "Argument list too long" (17.12: every check read nothing).
krk_ev_dmesg() {
  if [ -n "${_ke_dmesg+x}" ]; then
    cat <<KRKDMESG
$_ke_dmesg
KRKDMESG
  else dmesg 2>/dev/null; fi
}
# test65: why each vendor module named in the vendor_modules reason ($1, at most five) is not
# loaded - up to two error-like dmesg lines that name it, from section 10b's one dmesg read.
krk_ev_modlines() {
  _kml="${1#*not loaded:}"; _kml="${_kml%%,*}"
  krk_ev_dmesg | awk -v mods="$_kml" '
    function hit(s, f,  p, a, b) {
      while ((p = index(s, f)) > 0) {
        a = (p > 1) ? substr(s, p - 1, 1) : ""; b = substr(s, p + length(f), 1)
        if (a !~ /[A-Za-z0-9_-]/ && b !~ /[A-Za-z0-9_-]/) return 1
        s = substr(s, p + 1)
      }
      return 0
    }
    BEGIN { n = split(mods, m, " "); for (i = 1; i <= n; i++) { h[i] = m[i]; gsub(/_/, "-", h[i]) } }
    tolower($0) ~ /symbol|version|fail|error|err -|unable|not found|invalid|denied/ {
      for (i = 1; i <= n; i++) if (c[i] < 2 && (hit($0, m[i]) || hit($0, h[i]))) { c[i]++; o[i, c[i]] = substr($0, 1, 160) }
    }
    END { for (i = 1; i <= n; i++) {
      if (!c[i]) printf "      %s: no dmesg error line names it (the log may have rotated)\n", m[i]
      for (j = 1; j <= c[i]; j++) printf "      %s: %s\n", m[i], o[i, j] } }'
}
# One-line JSON for KRILIKD's "Mark build as known-good" (device_validation input, schema 2).
# $1 = output of krk_ev_checks, $2 = stack_id from the caps file.
krk_ev_json() {
  _kj_kr="$(uname -r 2>/dev/null | tr -cd 'A-Za-z0-9._+-' | cut -c1-80)"
  _kj_dev="$(getprop ro.product.model 2>/dev/null | tr -cd 'A-Za-z0-9_-' | cut -c1-32)"
  _kj_up="$(cut -d. -f1 "${ASB_KRK_ROOT:-}/proc/uptime" 2>/dev/null)"
  printf '%s\n' "$1" | awk -F'|' -v sid="$2" -v kr="$_kj_kr" -v dev="$_kj_dev" -v up="${_kj_up:-0}" -v at="$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
    function clean(s) { gsub(/[^A-Za-z0-9 ._,:\/()-]/, "", s); return s }
    NF == 3 { c = c (c ? "," : "") "\"" $1 "\":\"" $2 "\""; d = d (d ? "," : "") "\"" $1 "\":\"" clean($3) "\"" }
    END { printf "{\"schema\":2,\"source\":\"asb_auto\",\"stack_id\":\"%s\",\"kernel_release\":\"%s\",\"device\":\"%s\",\"checks\":{%s},\"details\":{%s},\"tested_at\":\"%s\",\"uptime_s\":%d}\n", sid, kr, dev, c, d, at, up }'
}
# KRILIKD plan N7: the kernel symbols, with their modversions CRC, that this firmware's vendor
# modules import (the __versions section of every .ko). KRILIKD's CI checks each image against
# this list, so a CRC drift that would hang the phone at the logo is caught before flashing.
# Reads 64-bit little-endian ELF with od only (no python on the phone). One line per import:
# 0x<crc><TAB><symbol>.
krk_ko_versions() {
  _kv_hdr="$(od -An -v -tx1 -N64 "$1" 2>/dev/null | tr -s ' \n' '  ')"
  _kv_geo="$(printf '%s\n' "$_kv_hdr" | awk '{
    if ($1 != "7f" || $2 != "45" || $3 != "4c" || $4 != "46" || $5 != "02" || $6 != "01") exit
    o = 0; for (i = 48; i >= 41; i--) o = o * 256 + h($i)
    print o, h($59) + h($60) * 256, h($61) + h($62) * 256, h($63) + h($64) * 256 }
    function h(x,  v, i) { v = 0; for (i = 1; i <= length(x); i++) v = v * 16 + index("0123456789abcdef", substr(x, i, 1)) - 1; return v }')"
  [ -n "$_kv_geo" ] || return 0
  set -- "$1" $_kv_geo
  [ "$3" = 64 ] && [ "$4" -gt 0 ] 2>/dev/null && [ "$4" -lt 4096 ] || return 0
  _kv_sec="$(od -An -v -tx1 -j "$2" -N "$(($3 * $4))" "$1" 2>/dev/null | awk '
    function h(x,  v, i) { v = 0; for (i = 1; i <= length(x); i++) v = v * 16 + index("0123456789abcdef", substr(x, i, 1)) - 1; return v }
    function le(a, n,  v, i) { v = 0; for (i = a + n - 1; i >= a; i--) v = v * 256 + h(b[i]); return v }
    { for (i = 1; i <= NF; i++) b[n++] = $i }
    END { for (s = 0; s * 64 < n; s++) { p = s * 64; print s, le(p, 4), le(p + 24, 8), le(p + 32, 8) } }')"
  _kv_str="$(printf '%s\n' "$_kv_sec" | awk -v s="$5" '$1 == s { print $3, $4 }')"
  [ -n "$_kv_str" ] || return 0
  set -- "$1" $_kv_str
  [ "$3" -gt 0 ] 2>/dev/null && [ "$3" -lt 1048576 ] || return 0
  _kv_name="$(od -An -v -tx1 -j "$2" -N "$3" "$1" 2>/dev/null | awk '
    { for (i = 1; i <= NF; i++) b[n++] = $i }
    END { t = "5f 5f 76 65 72 73 69 6f 6e 73 00"; m = split(t, w, " ")
      for (p = 0; p + m <= n; p++) { ok = (p == 0 || b[p - 1] == "00"); for (k = 1; ok && k <= m; k++) if (b[p + k - 1] != w[k]) ok = 0; if (ok) { print p; exit } } }')"
  [ -n "$_kv_name" ] || return 0
  _kv_v="$(printf '%s\n' "$_kv_sec" | awk -v nm="$_kv_name" '$2 == nm { print $3, $4; exit }')"
  [ -n "$_kv_v" ] || return 0
  set -- "$1" $_kv_v
  [ "$3" -gt 0 ] 2>/dev/null && [ "$3" -lt 4194304 ] || return 0
  od -An -v -tx1 -j "$2" -N "$3" "$1" 2>/dev/null | awk '
    BEGIN { for (i = 32; i < 127; i++) c[sprintf("%02x", i)] = sprintf("%c", i) }
    { for (i = 1; i <= NF; i++) b[n++] = $i }
    END { for (r = 0; r + 64 <= n; r += 64) {
        crc = b[r + 3] b[r + 2] b[r + 1] b[r]; s = ""
        for (k = r + 8; k < r + 64 && b[k] != "00"; k++) { if (!(b[k] in c)) { s = ""; break } s = s c[b[k]] }
        if (s ~ /^[A-Za-z0-9_.$]+$/) printf "0x%s\t%s\n", crc, s } }'
}
# $1 = output file. Every vendor module of this firmware, one sorted list; the header names the
# kernel and the firmware build it was read on.
krk_vendor_symbols() {
  _kvs_r="${ASB_KRK_ROOT:-}"
  _kvs_t="$1.tmp.$$"
  for _kvs_k in "$_kvs_r"/vendor_dlkm/lib/modules/*.ko "$_kvs_r"/vendor/lib/modules/*.ko; do
    [ -f "$_kvs_k" ] || continue
    krk_ko_versions "$_kvs_k"
  done | sort -u -k2,2 -k1,1 > "$_kvs_t"
  _kvs_n="$(ls "$_kvs_r"/vendor_dlkm/lib/modules/*.ko "$_kvs_r"/vendor/lib/modules/*.ko 2>/dev/null | grep -c '\.ko$')"
  {
    echo "# KRILIKD vendor symbols (plan N7), written by ASB asbdiag"
    echo "# kernel=$({ cat "$_kvs_r/proc/sys/kernel/osrelease" || uname -r; } 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9._+-')"
    echo "# firmware=$(getprop ro.build.display.id 2>/dev/null | tr -cd 'A-Za-z0-9._()-' | cut -c1-80)"
    echo "# modules=$_kvs_n symbols=$(grep -c . "$_kvs_t")"
    cat "$_kvs_t"
  } > "$1"
  rm -f "$_kvs_t"
}
# A check that was not run because the user's setting turns the feature off (or leaves it
# on "auto", i.e. the system default). Counted apart from N/A and listed in the summary.
#
# Without this the totals said "16 PASS" on one phone and "30 PASS" on another and nothing
# explained the gap: most of it was camera grading, per-link network choices and media
# loudness switched off on the first phone - settings, not defects. A reader comparing two
# reports needs to see that at a glance instead of diffing them line by line.
OFF(){ P "  [OFF ] $1"; OFFN=$((OFFN+1)); OFF_LIST="${OFF_LIST:+$OFF_LIST, }$2"; }
# A check whose subject one of ASB's own safety guards keeps off on purpose. Not FAIL
# ("not what ASB intended": while the guard holds, staying off IS what ASB intends) and not
# OFF (the user's setting is on). A OnePlus 13R sent the same report four times with FAIL=2,
# "library mapped" and "effect registered" both absent, under a tripped effects guard that
# had unbound the effect itself. Counted apart, listed in B and named in the verdict, so the
# held feature stays visible without being called an install failure.
# $1 label  $2 guard and its record  $3 short name for the summary list
# V66 test31: a check that held only in part (e.g. Bluetooth Maximum kept 192 kHz but not the
# best quality). Neither PASS (it is not what was asked) nor FAIL (something was kept): counted
# apart, appended to the totals line only when present, so older parsers keep "PASS=n FAIL=n".
DEGN=0; DEG_LIST=""
ZYF=0; ZYF_LIST=""; ZYD=0; ZYU=0
DEG(){
  P "  [DEGR] $1"
  P "         want: $2   live: $3"
  DEGN=$((DEGN+1))
  case ", $DEG_LIST, " in *", $4, "*) : ;; *) DEG_LIST="${DEG_LIST:+$DEG_LIST, }$4" ;; esac
  CHK_LIST="${CHK_LIST}DEGR	${1}	${2}	${3}
"
}
HELDN=0; HELD_LIST=""
HELD(){
  P "  [HELD] $1"
  P "         held by: $2"
  HELDN=$((HELDN+1))
  case ", $HELD_LIST, " in *", $3, "*) : ;; *) HELD_LIST="${HELD_LIST:+$HELD_LIST, }$3" ;; esac
  CHK_LIST="${CHK_LIST}HELD	${1}	held	${2}
"
}

gp() { getprop "$1" 2>/dev/null; }
firstf() { for _g in $@; do for _f in $_g; do [ -f "$_f" ] && { printf '%s' "$_f"; return 0; }; done; done; return 1; }

# A vendor camera config may deliberately use JSON-with-comments. ASB strips leading
# comments from every payload it stages, but the live /odm file is not proof that ASB
# owns it: some root managers leave the vendor file visible, and unsupported camera
# domains have no ASB overlay at all. Report a real malformed ASB payload as FAIL;
# otherwise retain the observation as information rather than a false thermal/power alarm.
camera_json_comment_verdict() {
  _cj_file="$1"
  _cj_count="$(grep -cE '^[[:space:]]*//' "$_cj_file" 2>/dev/null)"
  if [ "${_cj_count:-0}" = "0" ]; then
    P "  [PASS] $_cj_file present, strict JSON (no // comments)"; PASS=$((PASS+1))
    return 0
  fi

  _cj_rel="${_cj_file#/odm}"
  _cj_asb_file=""
  _cj_asb_count=0
  # These are the exact destinations used by the installer and its deferred /odm bind.
  # A clean staged payload is intentionally not treated as ownership of a commented live
  # vendor file: the diagnostic must not turn a failed/unsupported mount into a false
  # claim that ASB wrote malformed JSON.
  for _cj_candidate in \
      "$MODDIR/system/odm$_cj_rel" \
      "$MODDIR/system/vendor/odm$_cj_rel" \
      "/data/adb/asb/odm_patched$_cj_file"; do
    [ -f "$_cj_candidate" ] || continue
    _cj_candidate_count="$(grep -cE '^[[:space:]]*//' "$_cj_candidate" 2>/dev/null)"
    if [ "${_cj_candidate_count:-0}" -gt 0 ] 2>/dev/null; then
      _cj_asb_file="$_cj_candidate"
      _cj_asb_count="$_cj_candidate_count"
      break
    fi
  done
  if [ -n "$_cj_asb_file" ]; then
    V "  ASB-managed camera payload has // comments (HAL JSON parser may reject)" "0" "$_cj_asb_count" eq
    NOTE "  staged payload: $_cj_asb_file"
  else
    NOTE "vendor JSON-with-comments: $_cj_file (${_cj_count}); ASB did not assert a JSON policy for this live vendor camera domain"
  fi
}

# ---- module discovery (KSU / APatch / Magisk) ----
MODDIR=""
for _root in /data/adb/modules /data/adb/ap/modules /data/adb/ksu/modules; do
  [ -d "$_root" ] || continue
  for _m in "$_root"/*; do
    [ -f "$_m/module.prop" ] || continue
    grep -q '^id=AutoSystemBoost$' "$_m/module.prop" 2>/dev/null && { MODDIR="$_m"; break; }
  done
  [ -n "$MODDIR" ] && break
done
[ -z "$MODDIR" ] && [ -d /data/adb/modules/AutoSystemBoost ] && MODDIR=/data/adb/modules/AutoSystemBoost
CONF="$MODDIR/config/governor.conf"
if [ -f "$MODDIR/runtime/asb_appops.sh" ]; then
  . "$MODDIR/runtime/asb_appops.sh"
else
  asb_appops() { appops "$@" </dev/null; }
fi

# A private DNS name can carry the id of the user's own profile at the provider, and this report is
# made to be shared: only the well-known public resolvers are named, any other server is "custom".
_dns_awk='function dnsv(v) { return (v == "" || v == "none" || v == "null" || tolower(v) ~ /^(dns\.google|one\.one\.one\.one|1dot1dot1dot1\.cloudflare-dns\.com|dns\.quad9\.net|dns\.adguard-dns\.com)$/) ? v : "custom" }
  function dnsk(k, v) { return k ~ /(_host|private_dns_specifier)$/ ? dnsv(v) : v }
'

cfg() { grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/^[^=]*=//' | tr -d ' \r'; }

# =====================================================================
P "################################################################"
P "#         AutoSystemBoost — GLOBAL SYSTEM DIAGNOSTIC            #"
P "################################################################"
P " date    : $(date 2>/dev/null)"
P " device  : $(gp ro.product.manufacturer) $(gp ro.product.model)  ($(gp ro.product.device))"
if [ -r "$MODDIR/runtime/asb_device_db.sh" ]; then
  _db_out="$(sh "$MODDIR/runtime/asb_device_db.sh" identify 2>/dev/null)"
  P " model db: $(printf '%s\n' "$_db_out" | sed -n 's/^name=//p') $(printf '%s\n' "$_db_out" | sed -n 's/^codename=//p') $(printf '%s\n' "$_db_out" | sed -n 's/^form=//p')"
  P " chip    : $(printf '%s\n' "$_db_out" | sed -n 's/^soc_name=//p') ($(printf '%s\n' "$_db_out" | sed -n 's/^soc_model=//p'), $(printf '%s\n' "$_db_out" | sed -n 's/^soc_class=//p'))"
fi
P " android : $(gp ro.build.version.release) (sdk $(gp ro.build.version.sdk))  | build $(gp ro.build.id)"
P " platform: $(gp ro.board.platform)  | soc $(gp ro.soc.model)$(gp ro.hardware.chipname)"
P " kernel  : $(uname -r 2>/dev/null)"
# SUSFS can answer uname with a fixed text; /proc/version keeps the release of the running kernel.
_kreal="$(awk 'NR == 1 && $1 == "Linux" { print $3 }' "${ASB_DIAG_PROC_VERSION:-/proc/version}" 2>/dev/null)"
[ -z "$_kreal" ] || [ "$_kreal" = "$(uname -r 2>/dev/null)" ] || P " kernel  : uname is spoofed, the running kernel is $(printf '%s' "$_kreal" | tr -cd 'A-Za-z0-9._+-' | cut -c1-80)"
# KRILIKD capability file (contract C1): read-only, fixed tokens only; absent on other kernels.
_kcaps="${ASB_KRILIKD_CAPS:-/sys/kernel/krilikd/caps}"
if [ -r "$_kcaps" ]; then
  P " KRILIKD : contract $(sed -n 's/^contract=//p' "$_kcaps" | head -n 1 | tr -cd '0-9' | cut -c1-4) | $(sed -n 's/^tokens=//p' "$_kcaps" | head -n 1 | tr -cd 'A-Z0-9_ ' | cut -c1-120 | sed 's/^ *//; s/ *$//; s/^$/no components/') | stack $(sed -n 's/^stack_id=//p' "$_kcaps" | head -n 1 | tr -cd 'a-z0-9-' | cut -c1-20)"
fi
# OnePlus's HMBird II (sched_ext) places games and the camera itself while it is on: BORE and FAIR rest.
_scx="${ASB_SCHED_EXT_DIR:-/sys/kernel/sched_ext}"
if [ -r "$_scx/state" ]; then
  P " HMBird  : $(head -n 1 "$_scx/state" 2>/dev/null | tr -cd 'a-z') | started $(head -n 1 "$_scx/enable_seq" 2>/dev/null | tr -cd '0-9') times since boot$([ -r "$_scx/root/ops" ] && printf ' | %s' "$(head -n 1 "$_scx/root/ops" | tr -cd 'A-Za-z0-9_.-' | cut -c1-40)")"
fi
# The Zygisk provider next to the kernel: the full record is near the end of a long report,
# where a reader of the first lines never gets.
if [ -r "$MODDIR/runtime/asb_zygisk_providers.sh" ]; then
  _zph="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_providers.sh" show 2>/dev/null)"
  P " zygisk  : $(printf '%s\n' "$_zph" | sed -n 's/^provider_display=//p' | head -n 1) $(printf '%s\n' "$_zph" | sed -n 's/^provider_version=//p' | head -n 1 | cut -c1-60)"
fi
if [ -r "$MODDIR/runtime/asb_io_scheduler.sh" ]; then
  _dio="$(MODDIR="$MODDIR" ASB_CONF="$MODDIR/config/governor.conf" sh "$MODDIR/runtime/asb_io_scheduler.sh" status 2>/dev/null)"
  printf '%s
' "$_dio" | sed -n 's#^io_scheduler|# I/O scheduler: #p; s#^io_scheduler_options|# I/O schedulers exposed: #p'
fi
_root_mgr="unknown"
[ -d /data/adb/ap ] && _root_mgr="APatch"
[ -d /data/adb/ksu ] && _root_mgr="KernelSU"
[ -f /data/adb/magisk/magisk ] && _root_mgr="Magisk"
P " root    : $_root_mgr"
# The other modules of the stack by their own module.prop, so a change that came with an update of
# one of them is not blamed on ASB. krisufs is the id KriSUSFS had up to v0.1.3.
_stk_mods="${ASB_DIAG_MODULES:-/data/adb/modules}"; _stk_l=''
for _stk_i in krisusfs:KriSUSFS krisufs:KriSUSFS krintegrity:KRINTEGRITY teesim:TEESimulator tricky_store:"Tricky Store" playintegrityfork:"Play Integrity Fork"; do
  _stk_p="$_stk_mods/${_stk_i%%:*}"; [ -r "$_stk_p/module.prop" ] || continue
  _stk_v="$(sed -n 's/^version=//p' "$_stk_p/module.prop" | head -n 1 | tr -cd 'A-Za-z0-9 ._()+-' | cut -c1-48)"
  _stk_c="$(sed -n 's/^versionCode=//p' "$_stk_p/module.prop" | head -n 1 | tr -cd '0-9' | cut -c1-12)"
  _stk_s=''; if [ -e "$_stk_p/remove" ]; then _stk_s=', removal pending'; elif [ -e "$_stk_p/disable" ]; then _stk_s=', disabled'; fi
  _stk_l="${_stk_l:+$_stk_l | }${_stk_i#*:} ${_stk_v:-?} [${_stk_c:-?}]$_stk_s"
done
P " stack   : ${_stk_l:-KriSUSFS, KRINTEGRITY and keystore modules not installed}"
# Who owns the settings several modules could write, and conflicts between them, by the shared
# reader of the stack (KRILIKD-KERNEL docs/stack/STACK.md). Without it the line is left out.
_stk_r="$(KS_ADB="${_stk_mods%/modules}" sh "$MODDIR/runtime/krilikd_stack.sh" 2>/dev/null)"
case "$_stk_r" in contract=1*) P "$(printf '%s\n' "$_stk_r" | awk -F= '
  /^owner\./ { o = o (o ? " " : "") substr($1, 7) "=" $2 } $1 == "zygisk" { z = $2 } $1 == "notes" { n = $2 } $1 == "reboot" { r = $2 }
  END { print " owners  : " o " | zygisk: " z (n ? " | notes: " n : "") (r == 1 ? " | reboot pending" : "") }')" ;; esac
P " module  : ${MODDIR:-NOT FOUND}"
[ -n "$MODDIR" ] && P " version : $(grep '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)  ($(grep '^versionCode=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2))"
if [ -r "$MODDIR/release-manifest.json" ]; then
  for _field in source_commit payload_sha256 run_id run_attempt channel shipped_config_sha256; do
    _value="$(sed -n 's/.*"'"$_field"'"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_-]*\)".*/\1/p' "$MODDIR/release-manifest.json" | head -1)"
    [ -z "$_value" ] || P " $_field : $_value"
  done
  P " live_config_sha256 : $(sha256sum "$MODDIR/config/governor.conf" 2>/dev/null | cut -d' ' -f1)"
fi

if [ -z "$MODDIR" ]; then
  P ""; P "  !! AutoSystemBoost module not found — is it installed & enabled?"
  P ""; exit 0
fi

# Frames per app while this report runs (fix143). The day totals in 7c cannot show a steady
# source: capture 26147 had about 1.5 janky frames a second in every ASB state and at every
# frame rate, and asbdiag only had "since midnight" numbers. Read the counters here and again
# in 7c; the difference is what each app drew in between, with the phone in the user's hand.
# asb_gfx_pkg_begin
asb_gfx_pkg() {   # stdin: dumpsys graphicsstats; stdout: "package frames janky", all blocks summed
  awk '{ sub(/^[ \t]+/, "") }
    /^Package:/ { p = $2 }
    /^Total frames rendered:/ { if (p != "") { f[p] += $4; j[p] += 0 } }
    /^Janky frames:/ { if (p != "") j[p] += $3 }
    END { for (k in f) printf "%s %.0f %.0f\n", k, f[k], j[k] }'
}
asb_report_host() {
  _rh_pr="${ASB_PROC_ROOT:-/proc}"
  for _rh_p in $(cat "${ASB_CPUSET_ROOT:-/dev/cpuset}/top-app/cgroup.procs" 2>/dev/null); do
    case "$_rh_p" in ''|*[!0-9]*) continue ;; esac
    [ "$(cat "$_rh_pr/$_rh_p/oom_score_adj" 2>/dev/null)" = 0 ] || continue
    _rh_u="$(awk '/^Uid:/ {print $2; exit}' "$_rh_pr/$_rh_p/status" 2>/dev/null)"
    case "$_rh_u" in ''|*[!0-9]*) continue ;; esac
    [ "$_rh_u" -ge 10000 ] || continue
    _rh_c="$(tr '\000' '\n' < "$_rh_pr/$_rh_p/cmdline" 2>/dev/null | head -1)"
    case "$_rh_c" in ''|*/*|*' '*) continue ;; esac
    printf '%s' "${_rh_c%%:*}"
    return 0
  done
  return 0
}
asb_gfx_run_delta() {   # $1 earlier asb_gfx_pkg lines, $2 later ones, $3 seconds between, $4 app in front at the start
  { printf '%s\n' "$1"; echo "--"; printf '%s\n' "$2"; } | awk -v S="${3:-0}" -v H="${4:-}" '
    !sec && $0 == "--" { sec = 1; next }
    !sec { if (NF == 3) { f[$1] = $2; j[$1] = $3 }; next }
    NF == 3 { df = $2 - f[$1]; dj = $3 - j[$1]
      if (df < 0 || dj < 0) next
      F += df; if (dj > 0) { n++; P[n] = $1; DJ[n] = dj; DF[n] = df } }
    END {
      if (S < 5 || F <= 0) exit
      if (n == 0) { printf "while this report ran (%d s): %d frames drawn, none janky\n", S, F; exit }
      # A terminal drawing the most janky frames is where the report is being printed (fix178):
      # on a CPH2691 the top-app lookup found no host, and com.termux - scrolling this very
      # report - was called "a redraw that runs by itself".
      if (H == "") { b = 0; for (k = 1; k <= n; k++) if (b == 0 || DJ[k] > DJ[b]) b = k
        if (P[b] ~ /^(com\.termux|jackpal\.androidterm|com\.offsec\.nhterm|yarolegovich\.materialterminal)$|terminal/) H = P[b] }
      line = ""
      for (r = 1; r <= 4; r++) {
        b = 0
        for (k = 1; k <= n; k++) if (!(k in used) && (b == 0 || DJ[k] > DJ[b])) b = k
        if (b == 0) break
        used[b] = 1
        line = line (line == "" ? "" : "  ·  ") sprintf("%s %d of %d frames (%.2f/s%s)", P[b], DJ[b], DF[b], DJ[b] / S, (H != "" && P[b] == H) ? ", the window this report is printed in" : "")
        if (r == 1) { tp = P[b]; tj = DJ[b]; tf = DF[b] }
      }
      printf "while this report ran (%d s), janky frames by app: %s\n", S, line
      # One app missing most of what it drew, about every other second or more, while the
      # user was only waiting for this report: a redraw that runs on its own.
      if (tj / S >= 0.5 && tj * 2 >= tf && H != "" && tp == H)
        printf "host: %s missed %d of the %d frames it drew - the report scrolling in it, not a lag\n", tp, tj, tf
      else if (tj / S >= 0.5 && tj * 2 >= tf)
        printf "steady: %s missed %d of the %d frames it drew - about %.1f a second while you only waited for this report\n", tp, tj, tf, tj / S
    }'
}
# asb_gfx_pkg_end
_gfx_run0="$(dumpsys graphicsstats 2>/dev/null | asb_gfx_pkg)"
_gfx_run0_t="$(date +%s)"
_gfx_host="$(asb_report_host)"

# =====================================================================
SEC "0. BOOT TIMELINE  (unified passive lifecycle evidence)"
_boot_timeline="/data/adb/asb/boot_timeline.tsv"
if [ -r "$_boot_timeline" ]; then
    _boot_rows="$(grep -cv '^#' "$_boot_timeline" 2>/dev/null)"
    P "  recorder             : active · ${_boot_rows:-0} marker(s)"
    # ro.boot.bootreason is empty on current OnePlus builds (the reason lives in
    # sys.boot.reason, set later by bootstat); say where to look instead of a blank.
    _tl_br="$(grep '^# bootreason=' "$_boot_timeline" 2>/dev/null | head -1 | cut -d= -f2-)"
    P "  boot reason           : ${_tl_br:-(not in ro.boot.bootreason - see 'last boot reason' below)}"
    P "  latest lifecycle rows:"
    tail -n 16 "$_boot_timeline" 2>/dev/null | while IFS= read -r _boot_row; do
      case "$_boot_row" in '#'*|'') continue ;; esac
      P "    $_boot_row"
    done
    NOTE "Rows use uptime_ms. A long gap before service_enter is pre-service; a long gap after service_dispatched is framework/vendor startup; a long post_boot_tweaks span identifies deferred helper work."
else
  NOTE "No boot timeline yet. Reboot once, wait for the system to finish starting, then export asbdiag again."
fi

_asb_app_anr_rows() {
  awk '/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9:.]+ system_app_anr/ { if (h != "") print h "  " (p != "" ? p : "?") "  ?"; h = substr($0, 1, 19); p = ""; next }
    h != "" && /^Process: / { p = $2; next }
    h != "" && /^Subject: / { s = substr($0, 10); sub(/\([0-9a-f]+ [^ ]+ is not responding\. */, "(", s); print h "  " (p != "" ? p : "?") "  " substr(s, 1, 110); h = "" }
    END { if (h != "") print h "  " (p != "" ? p : "?") "  ?" }'
}
_asb_app_crash_rows() {
  awk '
    function flush() {
      if (h == "") return
      line = h "  " (p != "" ? p : "?") "  " (ex != "" ? substr(ex, 1, 110) : "?")
      if (hk != "") line = line "  [hook frame in the stack]"
      if (fr != "") line = line "  first app frame: " substr(fr, 1, 90)
      print line
      h = ""
    }
    /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9:.]+ system_app_crash/ { flush(); h = substr($0, 1, 19); p = ""; ex = ""; hk = ""; fr = ""; body = 0; next }
    h == "" { next }
    body == 0 && /^Process: / { p = $2; next }
    body == 0 && /^[ \t]*$/ { body = 1; next }
    body == 1 && ex == "" && NF > 0 { ex = $0; next }
    body == 1 && /[Xx]posed|LSPHooker|[Ll][Ss][Pp]osed/ { hk = 1 }
    body == 1 && fr == "" && /^[ \t]+at / {
      f = $2
      if (f !~ /^(java|javax|android|androidx|com\.android|com\.google\.android\.material|dalvik|kotlin|kotlinx|libcore|sun|jdk|com\.oplus|com\.coloros|oplus|org\.lsposed|de\.robv|io\.github\.libxposed|LSPHooker|J)[.$_]/) fr = f
    }
    END { flush() }'
}

# Why did the LAST boot end? Readable on every build.
#
# An OP12 report: in the morning the launcher was black with only the clock, the alarm did
# not ring, the power button clicked but the screen stayed on; a reboot fixed it and nobody
# had logs. Everything that explains such a night is gone after the reboot except what the
# platform keeps on its own: the boot reason, and the dropbox entries for a system_server
# watchdog, a kernel panic or a tombstone. Counting them here costs one dumpsys call and
# turns "the phone hung" into "system_server watchdog at 06:41" or "nothing recorded".
_lb_reason="$(getprop sys.boot.reason 2>/dev/null)"
[ -n "$_lb_reason" ] || _lb_reason="$(getprop ro.boot.bootreason 2>/dev/null)"
_lb_hist="$(getprop persist.sys.boot.reason.history 2>/dev/null | tr '\n' ' ' | cut -c1-160)"
P "  last boot reason      : ${_lb_reason:-unknown}"
# Whether a kernel crash reboots the phone or leaves it hanging. ASB set both to 0 up to
# fix89; another module or a custom kernel may still do it. 0/0 turns a crash the phone would
# reboot out of into a hang that needs a forced restart (black screen, alarm missed).
_kp="$(cat /proc/sys/kernel/panic 2>/dev/null)"; _kpo="$(cat /proc/sys/kernel/panic_on_oops 2>/dev/null)"
# getprop prints an empty line, with status 0, for an unset prop - so "|| echo default"
# never fired and the line read "tombstones kept: " once fix94 stopped setting it.
_tbk="$(getprop tombstoned.max_tombstone_count 2>/dev/null)"
P "  kernel panic policy   : panic=${_kp:-?} panic_on_oops=${_kpo:-?}  (tombstones kept: ${_tbk:-platform default})"
[ "$_tbk" = "0" ] && NOTE "native crash records (tombstones) are thrown away: tombstoned.max_tombstone_count=0. ASB no longer sets it since fix94; after a reboot on this build it should read 'platform default' - if not, another module sets it."
if [ "$_kp" = "0" ] || [ "$_kpo" = "0" ]; then
  NOTE "a kernel crash will NOT reboot this phone (panic=0 waits forever / panic_on_oops=0 runs on after an oops) - a hang then looks like a frozen black screen until a forced restart. ASB no longer sets these; if they stay 0 after a reboot, another module or the kernel does."
fi
[ -n "$_lb_hist" ] && P "  boot reason history   : $_lb_hist"
_ss_cnt="$(getprop sys.system_server.start_count 2>/dev/null | tr -dc '0-9')"
_ss_el="$(getprop sys.system_server.start_elapsed 2>/dev/null | tr -dc '0-9')"
_ss_up="$(cut -d' ' -f1 /proc/uptime 2>/dev/null | tr -dc '0-9')"
if [ -n "$_ss_cnt" ] && [ -n "$_ss_el" ] && [ -n "$_ss_up" ]; then
  _ss_at=$(( $(date +%s) - (_ss_up * 10 - _ss_el) / 1000 ))
  _ss_when="$(date -d "@$_ss_at" '+%F %T' 2>/dev/null || date -r "$_ss_at" '+%F %T' 2>/dev/null || echo "$_ss_at")"
  P "  Android framework     : started ${_ss_cnt} time(s) this boot; the running one since ${_ss_when} ($(( _ss_el / 60000 )) min after the kernel started)"
  if [ "$_ss_cnt" -gt 1 ] 2>/dev/null; then
    NOTE "the Android framework (system_server) restarted $(( _ss_cnt - 1 )) time(s) without a reboot, the latest at ${_ss_when}: SystemUI, the launcher, Bluetooth and every app started again together. A system_server crash or watchdog record below names the cause; with none, it was killed or restarted from outside (a module, a root app, the ROM's hang monitor). Infinite logs started from the WebUI before fix279 stopped with it."
  fi
fi
if command -v dumpsys >/dev/null 2>&1; then
  _lb_db="$(dumpsys dropbox 2>/dev/null | grep -E '^[0-9-]+ [0-9:.]+ [A-Za-z_]+( |$)')"
  for _lb_tag in system_server_watchdog system_server_crash system_server_native_crash SYSTEM_RESTART SYSTEM_TOMBSTONE SYSTEM_LAST_KMSG system_app_crash system_app_native_crash system_app_anr system_server_anr; do
    _lb_last="$(printf '%s\n' "$_lb_db" | grep -E "^[0-9-]+ [0-9:.]+ $_lb_tag( |$)" | tail -1 | cut -c1-19)"
    _lb_n="$(printf '%s\n' "$_lb_db" | grep -cE "^[0-9-]+ [0-9:.]+ $_lb_tag( |$)")"
    [ "${_lb_n:-0}" -gt 0 ] && P "  dropbox $_lb_tag : ${_lb_n} (latest ${_lb_last})"
  done
  if printf '%s\n' "$_lb_db" | grep -qE '^[0-9-]+ [0-9:.]+ system_app_crash( |$)'; then
    P "  latest system app crashes (Java, newest last):"
    dumpsys dropbox --print system_app_crash 2>/dev/null | _asb_app_crash_rows | tail -n 4 | while IFS= read -r _lb_row; do P "    $_lb_row"; done
  fi
  # Owner OP15 13.12: "system_app_anr : 2 (latest 10:00:43)" a minute after boot, and which app
  # hung could not be told. The entry names the process and the reason (Subject).
  if printf '%s\n' "$_lb_db" | grep -qE '^[0-9-]+ [0-9:.]+ system_app_anr( |$)'; then
    P "  latest system app ANRs (newest last):"
    dumpsys dropbox --print system_app_anr 2>/dev/null | _asb_app_anr_rows | tail -n 3 | while IFS= read -r _lb_row; do P "    $_lb_row"; done
  fi
  NOTE "After a hang or a forced reboot, export asbdiag BEFORE using the phone further: the dropbox keeps only a few entries per tag."
fi
# Which processes crashed (fix141). The 22:45 asbdiag on the OP15 counted 18 tombstones, the
# latest about a minute after the reboot, and the 17:33 one 3 - a count and nothing else, so whether the
# audio HAL with ASB's effect in it was among them could not be told. The text tombstones
# name the process, the signal and the abort message; the newest few are listed, and one
# with ASB code in its backtrace is called out.
_asb_tombstones() {
  _tb_abs=""; _tb_injs=""; _tb_libs=""
  _tb_list="$(ls -t "${ASB_TOMBSTONE_DIR:-/data/tombstones}"/tombstone_[0-9][0-9] 2>/dev/null | head -8)"
  if [ -n "$_tb_list" ]; then
    P "  recent native crashes (newest first, /data/tombstones):"
    _tb_asb_n=0
    for _tb in $_tb_list; do
      _tb_ts="$(grep -m1 '^Timestamp:' "$_tb" 2>/dev/null | cut -d' ' -f2-3 | cut -c1-19)"
      _tb_cmd="$(grep -m1 '^Cmdline:' "$_tb" 2>/dev/null | cut -d' ' -f2- | cut -c1-80)"
      [ -n "$_tb_cmd" ] || _tb_cmd="$(grep -m1 '>>> .* <<<' "$_tb" 2>/dev/null | sed 's/.*>>> \(.*\) <<<.*/\1/' | cut -c1-80)"
      _tb_sig="$(grep -m1 '^signal ' "$_tb" 2>/dev/null | cut -d',' -f1)"
      _tb_ab="$(grep -m1 '^Abort message:' "$_tb" 2>/dev/null | cut -c1-140)"
      _tb_asb=""
      # The crashed process and the crashing thread's backtrace only: the memory map further
      # down lists every library the process had loaded, libz_asbdsp included in any audio HAL,
      # whatever crashed it.
      _tb_bt="$(awk '/^backtrace:/ { b = 1; next } b && /^[[:space:]]*$/ { exit } b' "$_tb" 2>/dev/null)"
      if printf '%s\n%s\n' "$_tb_cmd" "$_tb_bt" | grep -qE 'asbdsp|asb_dsp_attach|AutoSystemBoost|/data/adb/asb/'; then
        _tb_asb="  << ASB code in this crash"; _tb_asb_n=$((_tb_asb_n + 1))
      fi
      # fix142: the first frame outside libc names the code that asked for the abort. Eight
      # app processes died at boot on the OP15 with one FORTIFY message and nothing to say
      # whose memcpy it was.
      _tb_fr="$(printf '%s\n' "$_tb_bt" | awk '/#[0-9]+ pc / {
          for (i = 1; i <= NF; i++) if ($i == "pc") { lib = $(i + 2); fn = $(i + 3); break }
          if (lib ~ /\/(libc|libc\+\+|libbase|liblog|libutils)\.so$/) next
          if (fn !~ /^\(/ || fn ~ /^\(offset/) fn = ""
          print lib (fn != "" ? " " fn : ""); exit }' | cut -c1-110)"
      P "    ${_tb_ts:-?}  ${_tb_cmd:-?}  ${_tb_sig:-}${_tb_asb}"
      [ -n "$_tb_ab" ] && P "      $_tb_ab"
      [ -n "$_tb_fr" ] && P "      first frame outside libc: $_tb_fr"
      _tb_det="$(awk -v proc="${_tb_cmd%%:*}" '
        function clean(s) { sub(/ \(BuildId: [^)]*\)/, "", s); gsub(/ \(offset 0x[0-9a-fA-F]+\)/, "", s); return s }
        /^Cause: / && cause == "" { cause = substr($0, 8) }
        /^pid: [0-9]+, tid: [0-9]+, name: / && thr == "" { t = $0; sub(/^.*, name: /, "", t); sub(/ +>>>.*$/, "", t); thr = t }
        /^backtrace:/ && !done { b = 1; next }
        b && /^[[:space:]]*$/ { b = 0; done = 1 }
        b && /#[0-9]+ pc / {
          l = clean($0)
          if (l ~ /LSPHooker|[Xx]posed|lspd|LSPosed/) hook = 1
          r = l; sub(/^[[:space:]]*#[0-9]+ pc [0-9a-fA-F]+ +/, "", r)
          path = r; sub(/ .*$/, "", path)
          fn = r; sub(/^[^ ]* */, "", fn)
          if (fn ~ /^\(.*\)$/) fn = substr(fn, 2, length(fn) - 2); else fn = ""
          sub(/\+[0-9]+$/, "", fn)
          # V67-test24: the nearest frame that is neither the system, an installed app nor compiled
          # Java - a Zygisk library (memfd, /data/adb) or a page of generated code (a hook).
          if (nat == "" && path !~ /^(\/apex\/|\/system\/|\/system_ext\/|\/vendor\/|\/product\/|\/odm\/|\/my_[a-z_]*\/|\/data\/app\/|\/data\/dalvik-cache\/|\/data\/misc\/apexdata\/|\/memfd:jit-|\[|\/dev\/ashmem\/dalvik|\[anon:dalvik)/ && path !~ /\.(oat|odex|vdex|jar|apk)$/) {
            nat = substr(path, 1, 70) (fn != "" ? " (" substr(fn, 1, 70) ")" : "") }
          if (injpkg == "" && path ~ /\/data\/app\//) {
            q = path; sub(/^.*\/data\/app\//, "", q); if (q ~ /^~~/) sub(/^[^\/]*\//, "", q); sub(/[-\/].*$/, "", q)
            if (q != "" && q != proc && q !~ /^com\.(google\.android\.(webview|trichromelibrary)|android\.(webview|chrome)|chrome\.)/) { lib = path; sub(/^.*[!\/]/, "", lib); injpkg = q; injfn = lib (fn != "" ? " (" substr(fn, 1, 70) ")" : "") }
          }
          if (fn ~ /^([A-Za-z_$][A-Za-z0-9_$]*\.)+[A-Za-z_$<][A-Za-z0-9_$<>]*$/ && fn ~ /\..*\./ &&
              fn !~ /^(java|javax|android|androidx|dalvik|kotlin|kotlinx|libcore|sun|jdk|com\.android|com\.google\.android|com\.oplus|art)\./ &&
              !(fn in seen) && nj < 3) { seen[fn] = 1; j = j (j != "" ? " <- " : "") fn; nj++ }
        }
        END {
          if (thr != "") print "T|" substr(thr, 1, 40)
          if (cause != "") print "C|" substr(cause, 1, 110)
          if (injpkg != "") print "I|" injpkg "|" injfn
          if (nat != "" && nat ~ /^[\/<]/) print "N|" nat
          if (j != "") print "J|" j
          if (hook) print "H|1"
        }' "$_tb" 2>/dev/null)"
      _tb_thr="$(printf '%s\n' "$_tb_det" | sed -n 's/^T|//p')"
      _tb_cause="$(printf '%s\n' "$_tb_det" | sed -n 's/^C|//p')"
      _tb_ip="$(printf '%s\n' "$_tb_det" | sed -n 's/^I|\([^|]*\)|.*/\1/p')"
      _tb_if="$(printf '%s\n' "$_tb_det" | sed -n 's/^I|[^|]*|//p')"
      _tb_jv="$(printf '%s\n' "$_tb_det" | sed -n 's/^J|//p')"
      [ -n "$_tb_thr" ] && P "      crashing thread: $_tb_thr"
      [ -n "$_tb_cause" ] && P "      cause: $_tb_cause"
      [ -n "$_tb_ip" ] && P "      crashed inside code of $_tb_ip: $_tb_if"
      _tb_nat="$(printf '%s\n' "$_tb_det" | sed -n 's/^N|//p')"
      [ -n "$_tb_nat" ] && P "      injected native code on the stack (nearest): $_tb_nat"
      [ -n "$_tb_jv" ] && P "      app/hook code on the stack (nearest first): $_tb_jv"
      printf '%s\n' "$_tb_det" | grep -q '^H|1' && P "      the stack passes through the hook framework (a hooked method was running)"
      if [ -n "$_tb_ip" ]; then
        _tb_injdet="${_tb_injdet:-}$_tb_ip|${_tb_cmd%%:*}|$_tb_if|$_tb_jv
"
      fi
      [ -n "$_tb_ab" ] && _tb_abs="${_tb_abs:-}$_tb_ab
"
      # Code of an installed app inside a system process (fix178): a CPH2691 listed eight
      # com.oplus.battery/ota aborts whose first frame was LuckyTool's libdexkit.so - a hook
      # module injected there - and nothing said so.
      _tb_inj="$(printf '%s\n' "$_tb_fr" | sed -n 's#^/data/app/\(~~[^/]*/\)\{0,1\}\([A-Za-z0-9_.]*\)-[^/]*/.*#\2#p' | head -1)"
      # fix188: WebView (and the Chrome/Trichrome builds that provide it) is shared code every
      # app with a web page loads from its own APK - a com.booking crash in it was reported as
      # "a hook / Xposed module" to switch off. Those are named as what they are.
      case "$_tb_inj" in
        ''|"${_tb_cmd%%:*}") : ;;
        com.google.android.webview|com.android.webview|com.google.android.trichromelibrary*|com.android.chrome|com.chrome.*)
          _tb_libs="${_tb_libs:-}${_tb_cmd%%:*}
" ;;
        *) _tb_injs="${_tb_injs:-}$_tb_inj
" ;;
      esac
    done
    # One message across many processes is one cause, not many crashes.
    if [ -n "${_tb_abs:-}" ]; then
      _tb_topn="$(printf '%s' "$_tb_abs" | sort | uniq -c | sort -rn | awk 'NR == 1 { print $1 }')"
      [ "${_tb_topn:-0}" -ge 3 ] 2>/dev/null && NOTE "$_tb_topn of the listed crashes end with the same abort message - one cause in many processes (the frame above names whose code)"
    fi
    if [ -n "${_tb_injs:-}" ]; then
      printf '%s' "$_tb_injs" | sort | uniq -c | sort -rn | while read -r _tb_in _tb_ip; do
        NOTE "$_tb_in of the listed crashes start in code of $_tb_ip, loaded into another app's process (a hook / Xposed module) - its hooks there are the first thing to switch off"
        _tb_where="$(printf '%s' "${_tb_injdet:-}" | awk -F'|' -v p="$_tb_ip" '$1 == p { c[$2]++ } END { for (k in c) printf "%d %s\n", c[k], k }' | sort -rn | awk '{ printf "%s%s x%d", (NR > 1 ? ", " : ""), $2, $1 }')"
        _tb_fns="$(printf '%s' "${_tb_injdet:-}" | awk -F'|' -v p="$_tb_ip" '$1 == p && $3 != "" { c[$3]++ } END { for (k in c) printf "%d %s\n", c[k], k }' | sort -rn | head -2 | sed 's/^[0-9]* //' | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
        _tb_jvs="$(printf '%s' "${_tb_injdet:-}" | awk -F'|' -v p="$_tb_ip" '$1 == p && $4 != "" { c[$4]++ } END { for (k in c) printf "%d %s\n", c[k], k }' | sort -rn | head -2 | sed 's/^[0-9]* //' | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
        _tb_scope=""
        _tb_gb="${ASB_GOV_BIN:-${MODDIR:-/data/adb/modules/AutoSystemBoost}/bin/asb}"
        _tb_db="${ASB_LSPD_DIR:-/data/adb/lspd}/config/modules_config.db"
        if [ -x "$_tb_gb" ] && [ -f "$_tb_db" ]; then
          _tb_scope="$("$_tb_gb" --lspd modules "$_tb_db" 2>/dev/null | awk -F'|' -v p="$_tb_ip" '$1 == "scope" && $2 == p { s = s (s ? ", " : "") $3 } END { print s }')"
        fi
        NOTE "  $_tb_ip - crashed in: ${_tb_where:-?}${_tb_fns:+; failing code: $_tb_fns}${_tb_jvs:+; its classes on the stack: $_tb_jvs}${_tb_scope:+; enabled in the hook framework for: $_tb_scope}"
      done
    fi
    if [ -n "${_tb_libs:-}" ]; then
      NOTE "$(printf '%s' "$_tb_libs" | grep -c .) of the listed crashes are in Android System WebView, inside $(printf '%s' "$_tb_libs" | sort -u | tr '\n' ' ' | sed 's/ $//') - shared browser code apps load for web pages, not a hook; if it repeats, update WebView"
    fi
    if [ "$_tb_asb_n" -gt 0 ]; then
      NOTE "$_tb_asb_n of these crashes have ASB code (the DSP library or its attach daemon) in them - send this asbdiag; dsp_loudness=off takes the effect out of the audio path until it is fixed"
    else
      NOTE "none of the listed crashes has ASB code in its backtrace"
    fi
  fi
}
_asb_tombstones

# =====================================================================
# Other modules that set the same properties.
#
# Audio/Bluetooth tweak modules (AIST and its relatives) ship long system.prop lists, and
# ASB's managed list overlaps them heavily - 141 shared keys with AIST v2.1, 16 of them with
# a different value (codec ABR on/off, sniff intervals, BLE power class, LPA). With two
# modules setting one key the boot order decides, the user sees neither module's intent,
# and a Bluetooth complaint can come from either. Name every enabled module that sets a
# key ASB manages to a different value, and what the phone holds now.
SEC "0a0. MODULE OVERLAP  (other modules setting properties ASB manages)"
_ov_asb="$MODDIR/runtime/asb_managed.props"
_ov_any=0; _ov_run=''
if [ -r "$_ov_asb" ]; then
  for _ov_m in "${ASB_DIAG_MODULES:-/data/adb/modules}"/*; do
    [ -d "$_ov_m" ] || continue
    [ "$_ov_m" = "$MODDIR" ] && continue
    [ -f "$_ov_m/disable" ] || [ -f "$_ov_m/remove" ] && continue
    # A module can also set properties from a script; which ones is not visible in a file.
    for _ov_s in "$_ov_m"/*.sh "$_ov_m"/lib/*.sh; do
      case "$_ov_s" in */uninstall.sh|*/customize.sh) continue ;; esac
      grep -q '^[^#]*resetprop' "$_ov_s" 2>/dev/null && { _ov_run="$_ov_run $(basename "$_ov_m")"; break; }
    done
    [ -r "$_ov_m/system.prop" ] || continue
    _ov_rows="$(awk -F= '
      FNR == NR { if ($0 !~ /^[[:space:]]*#/ && NF >= 2) { k = $1; sub(/^[[:space:]]+/, "", k); sub(/[[:space:]]+$/, "", k); v = substr($0, index($0, "=") + 1); a[k] = v }; next }
      $0 !~ /^[[:space:]]*#/ && NF >= 2 {
        k = $1; sub(/^[[:space:]]+/, "", k); sub(/[[:space:]]+$/, "", k); v = substr($0, index($0, "=") + 1)
        if (k in a) { both++; if (a[k] != v) { diff++; print k "|" a[k] "|" v } }
      }
      END { print "#|" both + 0 "|" diff + 0 }' "$_ov_asb" "$_ov_m/system.prop" 2>/dev/null)"
    _ov_sum="$(printf '%s\n' "$_ov_rows" | grep '^#|' | tail -1)"
    _ov_both="$(printf '%s' "$_ov_sum" | cut -d'|' -f2)"; _ov_diff="$(printf '%s' "$_ov_sum" | cut -d'|' -f3)"
    [ "${_ov_both:-0}" -gt 0 ] 2>/dev/null || continue
    _ov_any=1
    NOTE "$(basename "$_ov_m"): sets ${_ov_both} propert(ies) ASB also manages, ${_ov_diff:-0} to a different value"
    printf '%s\n' "$_ov_rows" | grep -v '^#|' | head -n 20 | while IFS='|' read -r _ok _oa _oo; do
      [ -n "$_ok" ] || continue
      P "    $_ok  ASB=$_oa  $(basename "$_ov_m")=$_oo  live=$(getprop "$_ok" 2>/dev/null)"
    done
    case "$(basename "$_ov_m")" in
      AIST*|aist*) NOTE "  AIST also deletes persist.bluetooth.a2dp_offload.disabled and media.resolution.limit.* from its service script, after ASB's own boot pass" ;;
    esac
  done
fi
[ "$_ov_any" = 1 ] || NOTE "no other enabled module sets a property ASB manages in its system.prop"
[ -z "$_ov_run" ] || NOTE "these also call resetprop from their scripts, not compared here:$_ov_run"

# =====================================================================
SEC "0a. EXTERNAL KERNEL / UV COEXISTENCE  (read-only evidence; ASB owns no voltage policy)"
_uv_tool="$MODDIR/tools/asb_kernel_uv_coexist.sh"
_uv_tmp="/data/local/tmp/asb_uv_coexist.$$"
if [ -r "$_uv_tool" ]; then
  sh "$_uv_tool" > "$_uv_tmp" 2>/dev/null
  _uvget() { grep -E "^$1=" "$_uv_tmp" 2>/dev/null | tail -1 | sed 's/^[^=]*=//'; }
  _uv_status="$(_uvget status)"; _uv_conf="$(_uvget confidence)"; _uv_reason="$(_uvget reason)"
  P "  coexistence verdict  : ${_uv_status:-unavailable}  (confidence=${_uv_conf:-none})"
  P "  evidence             : ${_uv_reason:-unavailable}; $(_uvget evidence)"
  P "  ASB voltage owner    : $(_uvget asb_voltage_owner)"
  NOTE "$(_uvget warning)"
  NOTE "$(_uvget limit)"
  case "$_uv_status" in
    voltage_surface_observed|external_uv_hint)
      NOTE "External kernel/UV evidence is present. ASB keeps its CPU/GPU workload policy only; do not attribute voltage stability, reboot or thermal behavior to ASB alone." ;;
    *)
      NOTE "No explicit external UV evidence was observable. This is not proof that the current kernel uses stock voltage tables." ;;
  esac
  rm -f "$_uv_tmp" 2>/dev/null
else
  P "  coexistence verdict  : helper unavailable in this package"
fi

# ===================================================================== EFFECTIVE STATE — the
# computed source-of-truth summary.
SEC "0. EFFECTIVE STATE  (computed source-of-truth — read this first)"
P "  (short answer first: section 11 at the end lists what you changed in the WebUI, what is live and any FAIL)"
# --- Smart enable: file-flag is truth, config is fallback ---
_sm_flag="$(cat /data/adb/asb/smart_mode_enabled 2>/dev/null)"
_sm_cfg="$(cfg smart_mode_enabled)"
if [ -n "$_sm_flag" ]; then
  _sm_eff="$_sm_flag"; _sm_src="file-flag (/data/adb/asb/smart_mode_enabled)"
else
  _sm_eff="${_sm_cfg:-0}"; _sm_src="config-fallback (governor.conf, no file-flag yet)"
fi
[ "$_sm_eff" = "1" ] && _sm_word="ON" || _sm_word="OFF"
P "  smart_mode_effective : $_sm_word  ($_sm_eff)"
P "  smart_mode_source    : $_sm_src"
[ -n "$_sm_cfg" ] && [ -n "$_sm_flag" ] && [ "$_sm_cfg" != "$_sm_flag" ] && \
  NOTE "config says $_sm_cfg but the file-flag ($_sm_flag) wins — config value is just the shipped default."
# --- active profile + who owns the CPU caps right now ---
_prof="$(cat "$MODDIR/current_profile" 2>/dev/null || gp persist.asb.profile)"
_prof="${_prof:-<unknown>}"
P "  active_profile       : $_prof"
if [ "$_sm_eff" = "1" ] || [ "$_prof" = "smart" ]; then
  _cap_owner="smart (governor/FSM synthesises caps from profile_bounds rails)"
  _fsm_active=1; _manual_active=0; _mode="smart"
else
  case "$_prof" in
    performance) _cap_owner="manual (service.sh — performance leaves clusters uncapped)" ;;
    *)           _cap_owner="manual (service.sh per-device % of cpuinfo_max — _P_CPUCAP_*)" ;;
  esac
  _fsm_active=0; _manual_active=1; _mode="manual"
fi
P "  cpu_cap_owner        : $_cap_owner"
P "  effective_profile_mode: $_mode    (fsm_bounds_active=$_fsm_active manual_caps_active=$_manual_active)"
NOTE "thermal override (writer/governor) can clamp on top of EITHER owner when the SoC runs hot."
# --- the goal (Smart V8 stage 5, U9): smart_goal -100..100 replaced smart_battery_bias; its
# autonomy half is the old lean (goal x 6), an old config's smart_battery_bias is read as the goal ---
_goal="$(cfg smart_goal)"; _goal_legacy="$(cfg smart_battery_bias)"
case "$_goal" in ''|*[!0-9-]*|-|*-*-*) _goal=0 ;; esac
case "$_goal_legacy" in ''|*[!0-9]*) _goal_legacy="" ;; esac
if [ -n "$_goal_legacy" ] && [ "$_goal" = 0 ]; then _goal=$(( (_goal_legacy * 100 + 300) / 600 )); [ "$_goal" -gt 100 ] && _goal=100; fi
_bias=0; [ "$_goal" -gt 0 ] 2>/dev/null && _bias=$((_goal * 6))
if [ "$_mode" = "smart" ] && [ "$_goal" -gt 0 ] 2>/dev/null; then
  P "  smart_goal           : $_goal toward autonomy (lean $_bias of 1000; scaled by learner confidence, hard-capped at pure-battery)"
  [ "$_bias" -ge 400 ] 2>/dev/null && NOTE "goal >= 67 can pin active-use alpha into battery-like behaviour — Smart then rides the BATTERY rail in profile_bounds.conf."
elif [ "$_goal" -lt 0 ] 2>/dev/null; then
  P "  smart_goal           : ${_goal#-} toward responsiveness (no lean; new lab verdicts may trade up to 2 % power for launch/jank/heat)"
else
  P "  smart_goal           : $_goal  (neutral)"
fi
[ -n "$_goal_legacy" ] && NOTE "old key smart_battery_bias=$_goal_legacy still in governor.conf - read as smart_goal (600 -> 100, 0 -> 0)"
# --- canonical root manager (single detection, mirrors the module's own logic) ---
_rm="other"
[ -d /data/adb/ap ] && _rm="apatch"
[ -d /data/adb/ksu ] && _rm="ksu"
[ -f /data/adb/magisk/magisk ] && _rm="magisk-like"
P "  root_manager         : $_rm"
[ "$_rm" = "apatch" ] && NOTE "APatch path: OP12 camera handling is scoped specifically for APatch (real /odm mount)."
_cfgrc="$(grep -m1 '^cfg_load_rc=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
if [ -n "$_cfgrc" ]; then
  V "governor accepted governor.conf (it runs your WebUI settings)" "0" "$_cfgrc"
  case "$_cfgrc" in
    0) : ;;
    -16) NOTE "rc=-16: governor.conf has more keys than this governor reads - it runs its last good or the shipped values, not your settings; update ASB" ;;
    -3) NOTE "rc=-3: a key appears twice in governor.conf - the governor keeps its last good or the shipped values; save any setting in the WebUI to rewrite the file" ;;
    -1) NOTE "rc=-1: governor.conf could not be opened - the governor runs the shipped values" ;;
    *) NOTE "rc=$_cfgrc: a value in governor.conf is out of range or malformed - the governor keeps its last good or the shipped values; its log names the refusal (config_reject)" ;;
  esac
fi

# =====================================================================
SEC "0a4. MEMORY / GC  (MGLRU and the ART collector)"
# Report before proposing. A third-party module ships two settings in this area and the
# question is whether ASB should follow - which cannot be answered without knowing what
# the device already does.
#
# MGLRU is a kernel feature; on 6.1+ the vendor usually enables it, and forcing it from
# userspace when it is already on changes nothing while looking like it did something.
if [ -r /sys/kernel/mm/lru_gen/enabled ]; then
  # Bit by bit (fix138): "0x0001 (0x7 = fully on)" read as MGLRU half-off on a kernel that
  # simply has no non-leaf young bit (arm64) - MGLRU itself is on whenever 0x1 is set.
  _mg_v="$(cat /sys/kernel/mm/lru_gen/enabled 2>/dev/null | tr -d ' \r')"
  # The kernel prints hex ("0x0001"); anything else reads as 0 rather than reaching $(( )).
  case "${_mg_v#0x}" in ''|*[!0-9a-fA-F]*) _mg_n=0 ;; *) _mg_n=$(( 0x${_mg_v#0x} )) ;; esac
  if [ $(( _mg_n & 1 )) -eq 1 ]; then
    NOTE "MGLRU: $_mg_v - on (0x1 core$( [ $(( _mg_n & 2 )) -ne 0 ] && echo ' + 0x2 page-table walk')$( [ $(( _mg_n & 4 )) -ne 0 ] && echo ' + 0x4 non-leaf young'); a bit missing here is one this kernel does not keep)"
  else
    NOTE "MGLRU: ${_mg_v:-?} - OFF"
  fi
  NOTE "  min_ttl_ms: $(cat /sys/kernel/mm/lru_gen/min_ttl_ms 2>/dev/null)"
else
  NOTE "MGLRU: not exposed by this kernel"
fi
NOTE "lru_gen_config prop: $(getprop persist.device_config.mglru_native.lru_gen_config 2>/dev/null)"
#
# UFFD GC is the ART collector introduced in Android 14. On a build compiled for it,
# turning it off does not revert to a tuned alternative - it falls back to the older
# concurrent-copying collector, which pauses more. Worth knowing before copying a tweak
# that sets it to false.
NOTE "ART uffd_gc: $(getprop ro.dalvik.vm.enable_uffd_gc 2>/dev/null) (empty = build default)"
NOTE "  (Android 14+ builds default to UFFD; disabling it is a downgrade, not a tune)"

SEC "0a3. WAKEUP SOURCES  (which ones ASB can actually gate)"
# List what exists, so a gate is never written against a guessed path again.
#
# The night gate targeted /sys/devices/platform/soc/*ipa*/power/wakeup for two releases.
# That path does not exist on a CPH2745 - the glob matched nothing, the gate did nothing,
# and the capture still showed 73 IPA wakeups with no error anywhere to explain it.
#
# /sys/class/wakeup is the kernel's own index. Printing the names and their current state
# means the next question about a wakeup source is answered from the device.
if [ -d /sys/class/wakeup ]; then
  for _wd in /sys/class/wakeup/wakeup*; do
    [ -d "$_wd" ] || continue
    _wn="$(cat "$_wd/name" 2>/dev/null)"
    case "$_wn" in *IPA*|*ipa*|*rmnet*|*wlan*|*qrtr*) : ;; *) continue ;; esac
    _wp="$(readlink -f "$_wd/device/power/wakeup" 2>/dev/null)"
    if [ -n "$_wp" ] && [ -e "$_wp" ]; then
      NOTE "$_wn = $(cat "$_wp" 2>/dev/null) (gateable)"
    else
      NOTE "$_wn = no power/wakeup node (cannot be gated from userspace)"
    fi
  done
else
  NOTE "/sys/class/wakeup absent - this kernel does not expose the index"
fi
# Say plainly when nothing here can be gated.
#
# A PLQ110 capture shows 254 IPA/rmnet wakeups an hour and 28 wake sources, none of which
# exposes a power/wakeup node. The night modem gate therefore cannot help on that device -
# and without this line the user reads 28 "cannot be gated" entries and is left to draw
# that conclusion themselves, or worse, to keep enabling a tweak that has no effect.
if [ -d /sys/class/wakeup ]; then
  _wg=0; _wn=0
  for _wd in /sys/class/wakeup/wakeup*; do
    [ -d "$_wd" ] || continue
    _wnm="$(cat "$_wd/name" 2>/dev/null)"
    case "$_wnm" in *IPA*|*ipa*|*rmnet*|*wlan*|*qrtr*) : ;; *) continue ;; esac
    _wn=$(( _wn + 1 ))
    _wp="$(readlink -f "$_wd/device/power/wakeup" 2>/dev/null)"
    [ -n "$_wp" ] && [ -e "$_wp" ] && _wg=$(( _wg + 1 ))
  done
  if [ "$_wn" -gt 0 ] && [ "$_wg" -eq 0 ]; then
    NOTE "none of the $_wn radio wake sources can be gated from userspace on this kernel"
    NOTE "  night_modem_idle: its modem wake gate is unavailable here - the wakeups are held by the"
    NOTE "  modem subsystem itself, with no runtime-PM handle exposed; its keepalive stretch in the"
    NOTE "  night window does not need the gate"
  fi
fi
# And say what the gate itself did the last time it ran.
#
# The CPH2745 day log showed night_modem_idle active all night, this section reporting
# zero gateable sources, and no way to tell whether the gate had even fired - the wakeup
# state file only exists while something is actually gated, so a no-op pass leaves no
# trace. asb_lpm.sh now records every pass; printing it here closes the loop between
# "nothing to gate" and "the gate ran and found nothing".
_gr=/data/adb/asb/lpm_gate_result
if [ -f "$_gr" ]; then
  _gline="$(cat "$_gr" 2>/dev/null)"
  _gact="$(echo "$_gline" | sed -n 's/.*action=\([^ ]*\).*/\1/p')"
  _gws="$(echo "$_gline" | sed -n 's/.*wakeup_nodes=\([0-9]*\).*/\1/p')"
  _gif="$(echo "$_gline" | sed -n 's/.*net_ifaces=\([0-9]*\).*/\1/p')"
  _gts="$(echo "$_gline" | sed -n 's/.*ts=\([0-9]*\).*/\1/p')"
  _gwhen="$(date -d "@$_gts" '+%Y-%m-%d %H:%M' 2>/dev/null)"
  [ -n "$_gwhen" ] || _gwhen="ts=${_gts:-?}"
  NOTE "last modem wakeup gate: action=${_gact:-?} at $_gwhen - matched ${_gws:-0} wakeup-class node(s), ${_gif:-0} interface(s)"
  if [ "${_gws:-0}" = "0" ] && [ "${_gif:-0}" = "0" ]; then
    NOTE "  the gate ran and found nothing to gate - expected on kernels that hide these nodes"
  fi
  # The record is written by the night pass only; unless it says it failed, the keepalive
  # stretch ran with it.
  case "$(cfg night_modem_idle)" in 1|on|true) NOTE "  $(night_modem_text 1 1 "${_gws:-0}" "${_gif:-0}" "" "$(echo "$_gline" | sed -n 's/.*result=\([a-z]*\).*/\1/p')")" ;; esac
else
  # Say WHICH reason it is: "disabled by setting" and "not run yet" read the same in the
  # old line, and an audit asked that a disabled feature never look like a failure.
  # The gate switches the network interfaces' own wakeup too, so they count.
  _nmg=""; [ -d /sys/class/wakeup ] && [ "${_wn:-0}" -gt 0 ] 2>/dev/null && _nmg="${_wg:-}"
  if [ -n "$_nmg" ]; then
    for _wd in /sys/class/net/rmnet* /sys/class/net/wlan*; do
      [ -e "$_wd/device/power/wakeup" ] || continue
      case "$(cat "$_wd/device/power/wakeup" 2>/dev/null)" in enabled|disabled) _nmg=$((_nmg + 1)) ;; esac
    done
  fi
  # The governor's rule: the learned window once it is ready, the configured hours until then.
  if [ "$(grep -m1 '^night_auto_ready=' /dev/.asb/state 2>/dev/null)" = night_auto_ready=1 ]; then
    _nmw="in the learned night window"
  else
    _nmhs="$(cfg night_quiet_hour_start)"; _nmhe="$(cfg night_quiet_hour_end)"
    _nmw="between ${_nmhs:-23}:00 and ${_nmhe:-6}:00 (the Quiet Night hours - no learned window is in use)"
  fi
  NOTE "$(night_modem_text "$(cfg night_modem_idle)" 0 "" "" "$_nmg" "" "$_nmw")"
fi

SEC "0a2. WEBUI SCALE  (measured, not assumed)"
# Density is not the number that matters - the CSS viewport width is.
#
# Two attempts at "everything is too big on stock density" were calibrated against a width
# calculated from dpi, and both were wrong: the reference device reported something other
# than the arithmetic predicted, so it scaled itself down and the one phone that was
# already correct got smaller. The layout container is 420px, so at or above ~440 CSS px
# nothing is applied at all; below that the UI is scaled by exactly the shortfall.
#
# Printed so a support question is answered with numbers instead of screenshots.
NOTE "physical density: $(wm density 2>/dev/null | sed -n 's/.*Physical density: *//p' | head -1)"
NOTE "override density: $(wm density 2>/dev/null | sed -n 's/.*Override density: *//p' | head -1)"
NOTE "physical size: $(wm size 2>/dev/null | sed -n 's/.*Physical size: *//p' | head -1)"
NOTE "(no zoom is applied at or above 440 CSS px - the WebUI renders exactly as authored)"

SEC "0a5. WEBUI HEALTH  (bridge timing, responsiveness, UI errors - measured by the WebUI)"
# webui-perf Q1/Q4/N4: the WebUI writes this file in the same shell that starts asbdiag from
# its own button (index.html asbUiHealthCmd): how long each root bridge call held the page,
# ksu.spawn shell starts apart from results, long tasks and tap latency per page, the jank
# fallback, the Monitor stream counters (P2), and the WebUI error journal (place and error text only - no command output, no
# paths). Run from a terminal, this shows the file left by the last WebUI-started asbdiag.
_wh=/data/adb/asb/webui_health.txt
[ -n "${ASB_DIAG_WEBUI_HEALTH:-}" ] && _wh="$ASB_DIAG_WEBUI_HEALTH"
if [ -s "$_wh" ]; then
  _wh_t="$(sed -n 's/^written=\([0-9][0-9]*\)$/\1/p' "$_wh" 2>/dev/null | head -n 1)"
  _wh_now="$(date +%s 2>/dev/null)"
  case "$_wh_t" in ''|*[!0-9]*) NOTE "written: unknown" ;;
    *) case "$_wh_now" in ''|*[!0-9]*) NOTE "written at epoch $_wh_t" ;;
         *) NOTE "written $(( (_wh_now - _wh_t) / 60 )) min ago (when asbdiag was started from the WebUI)" ;; esac ;;
  esac
  # Known keys only, printable ASCII only, at most 70 lines: the file comes from the page.
  grep -E '^(webview|session_s|bridge_exec|bridge_spawn|bridge_detached_fallback|bridge_top|jank|monitor_stream|webui_build|resp_types|resp_[a-z]+|ui_errors|ui_error)=' "$_wh" 2>/dev/null \
    | LC_ALL=C sed 's/[^ -~]//g' | head -n 70 | while IFS= read -r _wh_l || [ -n "$_wh_l" ]; do P "  $_wh_l"; done
  # test38: toybox tr took the octal set differently and the section came out empty on the
  # phone; sed with a plain printable range behaves the same in toybox, busybox and GNU.
  _wh_dl="$(sed -n 's/^bridge_spawn=.* deadline=\([0-9][0-9]*\).*/\1/p' "$_wh" 2>/dev/null | head -n 1)"
  case "$_wh_dl" in ''|0|*[!0-9]*) ;; *) NOTE "$_wh_dl spawned WebUI read(s) passed their deadline - the root bridge did not answer in time" ;; esac
else
  NOTE "no WebUI health file yet - start asbdiag from the WebUI (asbdiag button) to include it"
fi
# Owner 17.12: the eternal-log report page said "could not read the log data" on a live capture.
# The same read the page makes, here: lines, whether the head row came, time, first line, first stray line.
_lr_dg="$MODDIR/tools/logkit/asb_fullday_digest.sh"
if [ -f "$_lr_dg" ] && [ -s "${ASB_DIAG_LK_LOCK:-/data/adb/asb/logkit/full_day_webui.lock}/output_dir" ]; then
  _lr_t0="$(date +%s)"
  _lr_o="$(timeout 90 sh "$_lr_dg" 2>&1 | head -n 4000)"
  _lr_s=$(( $(date +%s) - _lr_t0 ))
  _lr_n="$(printf '%s\n' "$_lr_o" | grep -c .)"
  _lr_m=no; printf '%s\n' "$_lr_o" | grep -q "^meta	" && _lr_m=yes
  P "  eternal log report read: $_lr_n line(s), head row $_lr_m, ${_lr_s} s, first: $(printf '%s\n' "$_lr_o" | head -n 1 | cut -c1-80 | tr '\t' ' ' | LC_ALL=C sed 's/[^ -~]//g')"
  _lr_x="$(printf '%s\n' "$_lr_o" | grep -v '^[a-z][a-z0-9_]*	' | grep . | head -n 1 | cut -c1-160 | tr '\t' ' ' | LC_ALL=C sed 's/[^ -~]//g')"
  [ -n "$_lr_x" ] && NOTE "eternal log report: stray line (an error from the read): $_lr_x"
fi

SEC "0b. CAMERA GRADE  (is the live tone table actually the graded one?)"
# Compare the marker against the file the camera really reads.
#
# The WebUI can say a camera tweak is saved, and it can say the value matches what was last
# baked - but neither answers "did the graded table reach the camera". The grader writes
# into the module tree, which is bind-mounted over /odm at boot; if that mount is missing or
# a later update replaced the file, the settings are correct and the picture is unchanged.
#
# So read the live path, pull one value the grader always rewrites, and print it next to
# the recorded one. Two numbers that agree is evidence; a status word is not.
_cg_mark=""
_cg_stats=""
for _m in /data/adb/asb/grade_marks/*.mark; do
  [ -f "$_m" ] || continue
  _cg_mark="$(cat "$_m" 2>/dev/null)"
  [ ! -f "$_m.stats" ] || _cg_stats="$(tr '\n' ' ' < "$_m.stats" 2>/dev/null | sed 's/ *$//')"
  break
done
if [ -n "$_cg_mark" ]; then
  NOTE "recorded grade: ${_cg_mark#*=}   (hash:level:grain:contrast:portrait:lowlight)"
  [ -z "$_cg_stats" ] || NOTE "camera grade coverage: $_cg_stats"
else
  NOTE "recorded grade: none - the grader has not run on this install"
fi
_cg_live=""
# The tone keys live in conf_tuning_params.json; video_beauty_default_config is the retouch
# app list and never carries them, so reading it here always printed two empty values.
for _f in /odm/etc/camera/conf_tuning_params.json \
          /vendor/odm/etc/camera/conf_tuning_params.json; do
  [ -r "$_f" ] || continue
  _cg_live="$_f"
  NOTE "live file: $_f"
  NOTE "  SatuColorScale in live file: $(grep -m1 -oE 'SatuColorScale[^,}]*' "$_f" 2>/dev/null)"
  NOTE "  sunsetSatScale in live file: $(grep -m1 -oE 'sunsetSatScale[^,}]*' "$_f" 2>/dev/null)"
  break
done
[ -n "$_cg_live" ] || NOTE "live file: not readable - camera config is not exposed here"
NOTE "(the module tree is bind-mounted over /odm at boot; a value here that never changes"
NOTE " between grade levels means the mount did not take, not that the tweak failed)"

SEC "0b2. LTPO REFRESH PATCH  (is the patched table actually in front of the display?)"
# Same question as the camera section, for the display table: the toggle can be saved
# and the patch can be staged, and neither says the bind took. Evidence, not status words:
# the staged state word, the toggle, the mount table, and a content compare of the file
# the display service reads against the payload that should be shadowing it.
_lt_state="$(cat /data/adb/asb/ltpo_state 2>/dev/null)"
_lt_force="$(grep -m1 '^ltpo_force=' /data/adb/asb/governor.conf.snapshot /data/adb/modules/AutoSystemBoost/config/governor.conf 2>/dev/null | tail -1 | cut -d= -f2 | tr -d ' \r')"
_lt_runtime=""
[ -f /data/adb/modules/AutoSystemBoost/runtime/asb_ltpo_apply.sh ] && \
  _lt_runtime="$(MODDIR=/data/adb/modules/AutoSystemBoost sh /data/adb/modules/AutoSystemBoost/runtime/asb_ltpo_apply.sh status 2>/dev/null)"
NOTE "staged state: ${_lt_state:-none - installer never ran on this build}   toggle ltpo_force=${_lt_force:-0}"
if [ -f /data/adb/asb/ltpo_bind_manifest.txt ]; then
  _lt_t="$(cut -d'|' -f1 /data/adb/asb/ltpo_bind_manifest.txt 2>/dev/null | head -1)"
  _lt_p="$(cut -d'|' -f2 /data/adb/asb/ltpo_bind_manifest.txt 2>/dev/null | head -1)"
  NOTE "manifest target: ${_lt_t:-<malformed>}"
  NOTE "mount seen: $(_ns_where "$_lt_t")   runtime: ${_lt_runtime:-none}"
  _ns_log ltpo_bind
  # V66 test31: what is actually in front of the display service, as facts for the next report:
  # the hashes of the live file (init namespace, this shell), ASB's payload and the stock file
  # underneath, and every mount stacked at the path. Nothing is changed here.
  NOTE "content: live(init)=$(_ns_hash "$_lt_t") live(shell)=$(sha256sum "$_lt_t" 2>/dev/null | cut -c1-12) payload=$(sha256sum "$_lt_p" 2>/dev/null | cut -c1-12)"
  NOTE "mounts at the target in init namespace: $(_ns_mounts "$_lt_t")"
  if [ -z "$_lt_t" ] || [ -z "$_lt_p" ]; then
    V "LTPO manifest parses (target|payload)" "well-formed" "malformed"
  elif [ ! -f "$_lt_p" ]; then
    V "LTPO payload exists" "present" "missing"
  elif [ "$_lt_runtime" = "ltpo_external_bind" ] && _ns_mounted "$_lt_t"; then
    NOTE "an external module owns the live LTPO table; ASB leaves its bind and refresh policy untouched"
    NOTE "  this is external ownership evidence, not an ASB patch success or failure"
  elif _ns_mounted "$_lt_t" &&
       [ "$_lt_force" != "1" ] && [ ! -f /data/adb/asb/ltpo_bind.active ]; then
    # Toggle off and no bind of ours on record, yet the file is a mountpoint: something
    # else shadows it - another refresh-rate module or a root-manager overlay. A field report
    # showed exactly this as FAIL "bound, but live content differs" on a phone where ASB had
    # never bound anything, which blamed the module for another module's file.
    NOTE "toggle is off and ASB holds no bind, but $_lt_t is a mountpoint"
    NOTE "  another module or the root manager shadows this file - not ASB's patch"
    if _ns_same "$_lt_t" "$_lt_p"; then
      NOTE "  (its content happens to equal ASB's payload)"
    fi
  elif _ns_mounted "$_lt_t"; then
    if _ns_same "$_lt_t" "$_lt_p"; then
      V "LTPO patch live (bound, live content matches payload)" "match" "match"
    else
      V "LTPO patch live (bound, but live content differs from payload)" "match" "differs"
    fi
  elif [ -f /data/adb/asb/ltpo_bind.scoped ] && _ns_same "$_lt_t" "$_lt_p"; then
    # bind_scope=1: a NoMount rule serves the payload to uids below 10000, so there is no mount.
    V "LTPO patch live (NoMount rule for system uids, live content matches payload)" "match" "match"
  elif grep 'action=ltpo_bind ' /data/adb/asb/vendor_mounts.log 2>/dev/null | tail -n 1 | grep -q 'result=restaged'; then
    NOTE "the ROM's own file changed: it is in use for this boot, a new patched copy is ready for the next one"
  elif [ "$_lt_force" = "1" ]; then
    V "LTPO bind active (toggle is ON)" "bound" "not bound"
    NOTE " toggle is on but nothing is mounted - check vendor_mounts.log for ltpo_bind lines"
  else
    NOTE "toggle is off - nothing should be mounted, and nothing is (correct)"
  fi
elif [ "$_lt_state" = "already" ]; then
  NOTE "no manifest: this device's table already ships with every switch on - nothing to patch"
elif [ "$_lt_state" = "unsupported" ]; then
  NOTE "no manifest: no oplus_vrr_config.json found on this device - the tweak has nothing to bind"
elif [ "$_lt_state" = "ready" ]; then
  V "LTPO manifest present (state says ready)" "present" "missing"
fi
NOTE "LTPO evidence limit: a matching table and the Android refresh range do not prove a 1 Hz panel mode; actual low-rate selection is not exposed by this report"
# Refresh range (ltpo_force range half) and the video watcher.
if [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_ltpo_apply.sh ]; then
  # One display dump for both reads: each "dumpsys display" costs seconds on OPlus.
  _lt_dd="${TMPDIR:-/data/local/tmp}/asbdiag_ltpo_disp.$$"
  dumpsys display > "$_lt_dd" 2>/dev/null || true > "$_lt_dd"
  NOTE "refresh range: $(ASB_LTPO_DISPLAY_DUMP="$_lt_dd" MODDIR=/data/adb/modules/AutoSystemBoost sh /data/adb/modules/AutoSystemBoost/runtime/asb_ltpo_apply.sh range 2>/dev/null)"
  NOTE "panel maximum on touch (ltpo_peak_force=$(cfg ltpo_peak_force)): $(ASB_LTPO_DISPLAY_DUMP="$_lt_dd" MODDIR=/data/adb/modules/AutoSystemBoost sh /data/adb/modules/AutoSystemBoost/runtime/asb_ltpo_apply.sh peak 2>/dev/null)"
  rm -f "$_lt_dd"
  # Touch report rate (test50, experimental): the option, whether the touch HAL's own stub and
  # service are there, what ASB set (ledger) and the HAL's read values; last log line.
  if [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_touch_rate.sh ]; then
    _trs="$(MODDIR=/data/adb/modules/AutoSystemBoost sh /data/adb/modules/AutoSystemBoost/runtime/asb_touch_rate.sh status 2>/dev/null | tr '\n' ' ')"
    NOTE "touch report rate (touch_report_rate=$(cfg touch_report_rate), experimental): ${_trs:-no answer}"
    [ -s /data/adb/asb/touch_rate.log ] && NOTE "touch report rate last: $(tail -n 1 /data/adb/asb/touch_rate.log 2>/dev/null)"
  fi
fi
if [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_ltpo_video.sh ]; then
  NOTE "video refresh (ltpo_video=$(cfg ltpo_video)): $(MODDIR=/data/adb/modules/AutoSystemBoost sh /data/adb/modules/AutoSystemBoost/runtime/asb_ltpo_video.sh status 2>/dev/null)"
  if [ "$(cfg ltpo_video)" = 1 ] && [ -s /data/adb/asb/ltpo_video.log ]; then
    tail -n 3 /data/adb/asb/ltpo_video.log 2>/dev/null | while IFS= read -r _lv; do P "    $_lv"; done
  fi
fi

SEC "0b3. MULTIMEDIA TELEMETRY PATCH  (is the feedback collector actually closed?)"
# Same evidence-first question for Multimedia_Feedback_List.xml: staged state, toggle,
# mount table, and a content compare - plus a direct read of the isOpen line the
# feedback service sees through the bind.
_mf_state="$(cat /data/adb/asb/mmfeed_state 2>/dev/null)"
_mf_off="$(grep -m1 '^mmfeed_off=' /data/adb/asb/governor.conf.snapshot /data/adb/modules/AutoSystemBoost/config/governor.conf 2>/dev/null | tail -1 | cut -d= -f2 | tr -d ' \r')"
NOTE "staged state: ${_mf_state:-none - installer never ran on this build}   toggle mmfeed_off=${_mf_off:-0}"
if [ -f /data/adb/asb/mmfeed_bind_manifest.txt ]; then
  _mf_t="$(cut -d'|' -f1 /data/adb/asb/mmfeed_bind_manifest.txt 2>/dev/null | head -1)"
  _mf_p="$(cut -d'|' -f2 /data/adb/asb/mmfeed_bind_manifest.txt 2>/dev/null | head -1)"
  NOTE "manifest target: ${_mf_t:-<malformed>}"
  NOTE "mount seen: $(_ns_where "$_mf_t")   runtime: $( [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_mmfeed_apply.sh ] && MODDIR=/data/adb/modules/AutoSystemBoost sh /data/adb/modules/AutoSystemBoost/runtime/asb_mmfeed_apply.sh status 2>/dev/null)"
  _ns_log mmfeed_bind
  if [ -z "$_mf_t" ] || [ -z "$_mf_p" ]; then
    V "MMFEED manifest parses (target|payload)" "well-formed" "malformed"
  elif [ ! -f "$_mf_p" ]; then
    V "MMFEED payload exists" "present" "missing"
  elif _ns_mounted "$_mf_t"; then
    if _ns_same "$_mf_t" "$_mf_p"; then
      V "MMFEED patch live (bound, live content matches payload)" "match" "match"
    else
      V "MMFEED patch live (bound, but live content differs from payload)" "match" "differs"
    fi
    if [ -n "$_mf_t" ]; then
      _mf_open="$(_ns_cat "$_mf_t" | grep -m1 '<isOpen>'  | tr -d ' \r')"
      case "$_mf_open" in
        *false*) NOTE "isOpen through the bind: ${_mf_open:-<unreadable>} (collector closed)" ;;
        *)       V "isOpen through the bind is false" "false" "${_mf_open:-<unreadable>}" ;;
      esac
    fi
  elif [ -f /data/adb/asb/mmfeed_bind.scoped ] && _ns_same "$_mf_t" "$_mf_p"; then
    V "MMFEED patch live (NoMount rule for system uids, live content matches payload)" "match" "match"
  elif grep 'action=mmfeed_bind ' /data/adb/asb/vendor_mounts.log 2>/dev/null | tail -n 1 | grep -q 'result=restaged'; then
    NOTE "the ROM's own file changed: it is in use for this boot, a new patched copy is ready for the next one"
  elif [ "$_mf_off" = "1" ]; then
    V "MMFEED bind active (toggle is ON)" "bound" "not bound"
    NOTE " toggle is on but nothing is mounted - check vendor_mounts.log for mmfeed_bind lines"
  else
    NOTE "toggle is off - nothing should be mounted, and nothing is (correct)"
  fi
elif [ "$_mf_state" = "already" ]; then
  # The installer's word is from install time; the live file says whether it still holds.
  _mf_open=""; _mf_t=""
  for _mf_d in /my_product /odm /vendor /system_ext /product; do
    [ -f "$_mf_d/etc/Multimedia_Feedback_List.xml" ] && { _mf_t="$_mf_d/etc/Multimedia_Feedback_List.xml"; break; }
  done
  [ -n "$_mf_t" ] && _mf_open="$(_ns_cat "$_mf_t" | grep -m1 '<isOpen>' | tr -d ' \r')"
  case "$_mf_open" in
    *true*)
      if [ "$_mf_off" = "1" ]; then
        V "MMFEED collector closed (no manifest, state says already)" "false" "$_mf_open"
        NOTE "  the live list is open and nothing is staged - installing ASB again stages the patch"
      else
        NOTE "no manifest: the state says the list ships closed, but the live list is open ($_mf_t)"
      fi ;;
    *) NOTE "no manifest: this device's feedback list already ships closed - nothing to patch" ;;
  esac
elif [ "$_mf_state" = "unsupported" ]; then
  NOTE "no manifest: no Multimedia_Feedback_List.xml found on this device - the tweak has nothing to bind"
elif [ "$_mf_state" = "ready" ]; then
  V "MMFEED manifest present (state says ready)" "present" "missing"
fi

SEC "0c. AUDIO CONFIG TREE  (which SKU the platform actually reads)"
# ColorOS keeps several SKU trees in one image and loads exactly one.
#
# A stock Ace 5 capture carries sku_pineapple, sku_cliffs and their _qssi variants side by
# side, plus audio_effects.xml at eleven separate paths. ASB's own path list has no SKU
# component, so on such a device it can find a file the framework never reads - and an
# effect registered in one config while audioserver loads another is how audioserver dies,
# taking SystemUI and the camera with it.
#
# Read-only. Printed so a mismatch is visible before it becomes a crash report.
NOTE "board platform: $(gp ro.board.platform)"
_ad_p="$(gp ro.board.platform)"
_ad_live=""
case "$_ad_p" in ''|*[!a-z0-9_]*) _ad_p="" ;; esac
if [ -n "$_ad_p" ]; then
  for _d in "/vendor/etc/audio/sku_$_ad_p" "/odm/etc/audio/sku_$_ad_p"; do
    [ -d "$_d" ] && { _ad_live="$_d"; break; }
  done
fi
NOTE "live audio SKU dir: ${_ad_live:-none (no SKU split on this platform)}"
_ad_n=0
for _f in /vendor/etc/audio_effects.xml /odm/etc/audio_effects.xml \
          /vendor/etc/audio/sku_*/audio_effects.xml /odm/etc/audio/sku_*/audio_effects.xml \
          /vendor/etc/audio_effects_config.xml /odm/etc/audio_effects_config.xml; do
  [ -f "$_f" ] && _ad_n=$(( _ad_n + 1 ))
done
NOTE "audio effect configs present: $_ad_n"
NOTE "(ASB patches audio only where the DSP library exists - see dsp_soundfx in capabilities)"

SEC "0a. DEVICE CAPABILITIES  (discovered facts — from device_caps.env)"
_caps="/data/adb/asb/device_caps.env"
if [ -f "$_caps" ]; then
  _cget() { grep -E "^$1=" "$_caps" 2>/dev/null | head -1 | sed 's/^[^=]*=//'; }
  P "  soc / codename       : $(_cget soc_platform) / $(_cget codename)  ($(_cget model))"
  P "  android api / kernel : $(_cget android_api) / $(_cget kernel)"
  P "  cpu policies         : $(_cget cpu_policy_count) clusters [$(_cget cpu_policy_list)]"
  for _pid in $(_cget cpu_policy_list); do
    _hm="$(_cget cpu_policy${_pid}_hwmax)"; _nf="$(_cget cpu_policy${_pid}_nfreq)"
    _lo="$(_cget cpu_policy${_pid}_lowest_opp)"; _mw="$(_cget cpu_policy${_pid}_min_writable)"
    P "    - policy${_pid}: hw_max=${_hm} kHz, lowest_opp=${_lo:-unknown} kHz, min_write=${_mw:-unknown}, ${_nf} freq steps"
  done
  P "  gpu backend          : $(_cget gpu_backend)"
  P "  thermal zones        : $(_cget thermal_zone_count)"
  P "  paths: odm_camera=$(_cget has_odm_camera_dir) vendor_audio=$(_cget has_vendor_audio_dir) wlan_txqlen=$(_cget has_wlan_txqlen)"
  NOTE "Raw discovered facts. These feed the per-device bounds synthesis below."
else
  P "  (device_caps.env not present yet — run a reinstall, or it writes on next boot)"
fi

# =====================================================================
SEC "0b. RUNTIME ARBITRATION & WRITE HEALTH  (live owner / requested vs applied)"
_runtime_caps="/data/adb/asb/capabilities.env"
_state="/dev/.asb/state"
_rget() { grep -E "^$1=" "$2" 2>/dev/null | tail -1 | sed 's/^[^=]*=//'; }
_stock_thermal="/data/adb/asb/thermal_stock"
_eff_env="/data/adb/asb/active_efficiency.env"
if [ -r "$_eff_env" ]; then
  P "  active-use envelope  : status=$(_rget status "$_eff_env") tier=$(_rget tier "$_eff_env") soc=$(_rget soc "$_eff_env") reason=$(_rget reason "$_eff_env")"
  P "    capability gate     : cpu_policies=$(_rget cpu_policy_count "$_eff_env") gpu=$(_rget gpu_backend "$_eff_env") thermal_zones=$(_rget thermal_zone_count "$_eff_env")"
  P "    policy deltas       : budget=$(_rget budget_light_bonus_pct "$_eff_env")/$(_rget budget_moderate_bonus_pct "$_eff_env")/$(_rget budget_severe_bonus_pct "$_eff_env")% gpu_idle+$(_rget gpu_idle_trim_bonus_pct "$_eff_env")% bg_uclamp-$(_rget bg_uclamp_moderate_delta "$_eff_env")/$(_rget bg_uclamp_severe_delta "$_eff_env")"
else
  P "  active-use envelope  : unavailable (generated at boot; generic ASB policy remains active)"
fi
if [ -r "$_stock_thermal" ]; then
  P "  stock thermal        : source=$(_rget SOURCE "$_stock_thermal") zone=$(_rget ZONE "$_stock_thermal") trip=$(_rget INDEX "$_stock_thermal") type=$(_rget TYPE "$_stock_thermal") raw=$(_rget RAW "$_stock_thermal") resolved=$(_rget RESOLVED "$_stock_thermal")C"
  [ "$(_rget SOURCE "$_stock_thermal")" = "passive_trip_point" ] || NOTE "No passive CPU trip was confirmed: stock/smart mode keeps the configured threshold unchanged."
else
  P "  stock thermal        : unavailable (captured on next boot)"
fi
if [ -r "$_runtime_caps" ]; then
  P "  boot manifest         : policies=$(_rget cpu_policy_count "$_runtime_caps") opp_complete=$(_rget cpu_opp_complete "$_runtime_caps") cgroup_v1=$(_rget cgroup_v1 "$_runtime_caps") cgroup_v2=$(_rget cgroup_v2 "$_runtime_caps")"
  P "  optional signals      : uclamp=$(_rget uclamp "$_runtime_caps") thermal=$(_rget thermal_sensors "$_runtime_caps") battery_current=$(_rget battery_current "$_runtime_caps") gpu_devfreq=$(_rget gpu_devfreq "$_runtime_caps")"
else
  P "  boot manifest         : unavailable (probe may not have completed)"
fi
_pack_state="/data/adb/asb/device_pack.state"
_props_state="/data/adb/asb/managed_props.state"
if [ -r "$_pack_state" ]; then
  P "  device-pack state     : status=$(_rget status "$_pack_state") reason=$(_rget reason "$_pack_state")"
else
  P "  device-pack state     : unavailable"
fi
# Which domains the installer granted. Camera runtime settings (preview TNR, Hasselblad/
# Explorer, SAT fallback) run only with domain=camera; until V66-test47 the manifest was
# written before the camera overlay existed and never held it, which this line makes visible.
if [ -r /data/adb/asb/device_pack_verified ]; then
  P "  device-pack domains   : $(sed -n 's/^domain=//p' /data/adb/asb/device_pack_verified 2>/dev/null | tr '\n' ' ')"
  if [ -d /data/adb/modules/AutoSystemBoost/odm/etc/camera ]; then
    _dpc=missing; grep -qx 'domain=camera' /data/adb/asb/device_pack_verified 2>/dev/null && _dpc=granted
    V "  camera domain granted (camera overlay installed; missing = reinstall the module)" granted "$_dpc" eq
  fi
else
  P "  device-pack domains   : none (no device_pack_verified)"
fi
if [ -r "$_props_state" ]; then
  P "  managed properties    : status=$(_rget status "$_props_state") reason=$(_rget reason "$_props_state") applied=$(_rget applied "$_props_state") skipped=$(_rget skipped "$_props_state")"
else
  P "  managed properties    : unavailable (applier has not run)"
fi
for _lease in /dev/.asb/arbiter/*.lease; do
  [ -r "$_lease" ] || continue
  _lo="$(_rget owner "$_lease")"; _lp="$(_rget priority "$_lease")"; _lr="$(_rget reason "$_lease")"; _le="$(_rget expires "$_lease")"
  _ld="$(_rget desired "$_lease")"; _la="$(_rget applied "$_lease")"; _lerr="$(_rget last_error "$_lease")"
  P "  lease ${_lease##*/} : owner=${_lo:-?} priority=${_lp:-?} reason=${_lr:-?} desired=${_ld:--} applied=${_la:--} error=${_lerr:-none} expires=${_le:-?}"
done
[ -f /dev/.asb/camera_guard ] && P "  camera lease          : ACTIVE (foreground/top-app/uclamp remain camera-owned)" || P "  camera lease          : inactive"
if [ -r "$_state" ]; then
  _wattempts="$(_rget writer_attempts "$_state")"; _wapplied="$(_rget writer_applied "$_state")"; _wfail="$(_rget writer_failures "$_state")"; _wskip="$(_rget writer_backoff_skips "$_state")"
  # Screen-off cooldown: is the clamp holding the caps down right now?
  #
  # Only engages on a phone that went to sleep warm - so it will read 0 in almost every
  # diag taken by hand, and that is correct. It matters in a capture taken the morning
  # after a heavy evening, where it is the difference between "the night was expensive"
  # and "the night was expensive and nothing tried to fix it".
  _cd="$(grep -m1 '^thermal_cooldown=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  case "$_cd" in
    1) P "  cooldown clamp        : ACTIVE (screen off, die still warm - ceilings lowered toward the hw minimum, not below the race-to-idle floor; in Battery/Balanced never above the profile's own caps)" ;;
    0) P "  cooldown clamp        : idle (not needed - phone is cool or screen is on)" ;;
    *) P "  cooldown clamp        : unknown (governor state not readable)" ;;
  esac
  _tre="$(_rget temp_read_epoch "$_state")"; _tka="$(_rget therm_keepalive_reads "$_state")"
  case "$_tre" in ''|0|*[!0-9]*) : ;; *)
    _tage=$(( $(date +%s) - _tre ))
    [ "$_tage" -ge 0 ] 2>/dev/null || _tage=0
    P "  temperature reading   : ${_tage} s old · read in deep idle by the keepalive: ${_tka:-0} time(s)"
  esac
  # Desired versus effective: how far the hardware is from what ASB asked for.
  #
  # cap_owner names the winner but not the margin. A 5% trim and a total override read
  # identically, so a capture could not tell "vendor is slightly stricter" from "our
  # writes are being discarded" - and those need opposite responses.
  _dw0="$(_rget desired_cpu_max0 "$_state")"; _ew0="$(_rget effective_cpu_max0 "$_state")"
  _dwp="$(_rget desired_cpu_maxp "$_state")"; _ewp="$(_rget effective_cpu_maxp "$_state")"
  # fix182: in battery/balanced the shell writes the ceilings (cap_writer=shell) and the
  # governor's desired_* is a rail its writer does not send there. A Battery diag printed
  # "main 1670400 -> 2745600" against a ceiling nobody had asked for; the comparison that
  # means something is the shell's own value against the live one.
  _cwr="$(_rget cap_writer "$_state")"
  if [ "$_cwr" = "shell" ]; then
    _sh0="$(_rget shell_cpu_max0 "$_state")"; _shp="$(_rget shell_cpu_max_prime "$_state")"
    _epx="$(_rget effective_cpu_max_prime "$_state")"; [ -n "$_epx" ] || _epx="$_ewp"
    case "$_sh0$_shp" in ''|*[!0-9]*|00)
      P "  cap profile/effective : shell owns the ceilings (manual profile), but no shell record yet - live main ${_ew0:-?}, prime ${_epx:-?} kHz" ;;
    *)
      P "  cap profile/effective : main $_sh0 -> ${_ew0:-?} kHz, prime $_shp -> ${_epx:-?} kHz (written by service.sh; the governor adds only a thermal clamp)"
      if [ "${_ew0:-0}" -lt "$_sh0" ] 2>/dev/null || [ "${_epx:-0}" -lt "$_shp" ] 2>/dev/null; then
        P "    (a live ceiling sits under the profile's own cap - vendor or kernel thermal holds it)"
      fi
      if [ "${_ew0:-0}" -gt "$_sh0" ] 2>/dev/null || [ "${_epx:-0}" -gt "$_shp" ] 2>/dev/null; then
        P "    (a live ceiling sits ABOVE the profile's cap - something raised it after the shell wrote it)"
      fi ;;
    esac
    _dw0=""   # the rail below is not a request in this mode
  fi
  # fix183: the records the governor hands manual ceilings back from. Without the
  # precomputed ones a switch into Battery/Balanced keeps the previous profile's ceilings
  # until the shell next applies them (boot).
  _scr_line=""
  for _scf in /dev/.asb/shell_cpu_caps /dev/.asb/shell_cpu_caps.battery /dev/.asb/shell_cpu_caps.balanced; do
    if [ -r "$_scf" ]; then
      _scv="$(grep '^policy[0-9]*=' "$_scf" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
      _scp="$(grep -m1 '^profile=' "$_scf" 2>/dev/null | cut -d= -f2)"
      _scr_line="${_scr_line}${_scr_line:+; }${_scf##*/}: ${_scp:-?} ${_scv:-(empty)}"
    else
      _scr_line="${_scr_line}${_scr_line:+; }${_scf##*/}: missing"
    fi
  done
  NOTE "manual-profile cap records: $_scr_line"
  case "$_dw0$_ew0" in ''|*[!0-9]*) : ;; *)
    # The second figure is governor slot 1. That is the prime on a two-cluster SoC
    # (OP13/OP15) but the first mid cluster on a 1+3+2+1 part (OP12), where calling it
    # "prime" put a mid-core number next to the word prime.
    _sp2="$(_rget slot_policy_ids "$_state" | cut -d, -f3)"
    case "$_sp2" in ''|-1) _s1n="prime" ;; *) _s1n="mid" ;; esac
    # Slot 0 is the six main cores on a 6+2 part (OP15/OP13) and the little cluster only on a
    # 3+ cluster one (fix150: "little 1996800" on an OP15 named the cores that run the UI).
    _s0n="little"; [ "$_s1n" = "prime" ] && _s0n="main"
    P "  cap desired/effective : $_s0n $_dw0 -> $_ew0 kHz, $_s1n $_dwp -> $_ewp kHz"
    # The prime itself on 3+ cluster parts (fix126) - slot 1 above is a middle cluster there.
    if [ "$_s1n" = "mid" ]; then
      _dpp="$(_rget desired_cpu_max_prime "$_state")"; _epp="$(_rget effective_cpu_max_prime "$_state")"
      [ -n "$_dpp" ] && P "                          prime $_dpp -> ${_epp:-?} kHz"
    fi
    # What ASB actually wrote, after its own thermal budget (fix126): live below this is a
    # ceiling ASB did not write; live equal to it but below "desired" is ASB's own trim.
    _rq0="$(_rget requested_cpu_max0 "$_state")"; _rqp="$(_rget requested_cpu_max_prime "$_state")"
    case "$_rq0$_rqp" in ''|*[!0-9]*) : ;; *)
      P "  cap written by ASB    : $_s0n $_rq0 kHz, prime $_rqp kHz (after the thermal budget; 0 = not written yet)" ;;
    esac
    if [ "$_ew0" -lt "$_dw0" ] 2>/dev/null; then
      # "desired" is the rail before ASB's own thermal budget. When the live ceiling equals
      # what ASB wrote, the cut is ASB's trim, not the vendor's (fix126) - the boot diag
      # blamed the vendor for ASB's own surface-comfort trim (1670400 -> 1555200).
      _rqa="$(_rget requested_cpu_max0 "$_state")"
      if [ -n "$_rqa" ] && [ "$_rqa" = "$_ew0" ] 2>/dev/null; then
        P "    ($_s0n: ASB's own thermal-budget trim - the live ceiling is what ASB wrote)"
      else
        P "    (hardware is stricter than ASB asked - vendor or thermal owns the cap)"
      fi
    fi
    # The reverse case matters more and was silent.
    #
    # A capture reads prime 1497600 -> 1747200: the hardware is running ABOVE what ASB
    # asked for, which means our ceiling did not take at all. L-d3aa8f (OP15): main 1996800 ->
    # 2227200 and prime 1862400 -> 2227200 printed nothing - the check sat inside the branch
    # for a stricter slot 0.
    if [ "$_ew0" -gt "$_dw0" ] 2>/dev/null; then
      P "    (hardware is ABOVE the requested $_s0n ceiling right now: an ASB lift, a lowering write still to land, or the ROM - the 'ceilings above Smart wish' line counts each)"
    fi
    if [ "$_ewp" -gt "$_dwp" ] 2>/dev/null; then
      P "    (hardware is ABOVE the requested $_s1n ceiling right now: an ASB lift, a lowering write still to land, or the ROM - the 'ceilings above Smart wish' line counts each)"
    fi ;;
  esac
  _re="$(_rget reassert_eligible "$_state")"
  [ "$_re" = "0" ] && P "  reassert              : suppressed (vendor owns the cap right now)"
  # Per-node breakdown beside the totals.
  #
  # "attempts=471" says the writer is busy, not with what. This line names the nodes so a
  # cut in writes can target the one doing the work instead of being spread blindly.
  _wbn="$(grep -m1 '^write_by_node=' /dev/.asb/state 2>/dev/null | cut -d= -f2- | tr -d '"')"
  # Wakeups by source beside the writes: 674/h is the module's real cost, and the split
  # says which timer to look at before touching any interval.
  _wbs="$(grep -m1 '^wake_by_src=' /dev/.asb/state 2>/dev/null | cut -d= -f2- | tr -d '"')"
  # The entries count ready descriptors, and one wake can carry several of them: the wakes
  # that carried anything other than a timer are counted separately, so the two are not
  # added up into a wake total that never existed.
  _ntw="$(_rget governor_nontimer_wakeups "$_state")"
  case "$_ntw" in ''|*[!0-9]*) _ntw="" ;; esac
  [ -n "$_wbs" ] && NOTE "wakeups by source: $_wbs${_ntw:+ (ready descriptors per source - one wake can carry several; $_ntw wake(s) carried something other than a timer)}"
  # Where the governor's own CPU went, by section of its loop. The total alone says what
  # the module costs, not which part of a tick to make cheaper: this line is what a cut in
  # cadence or in the read set is judged on. Absent on a governor that does not publish
  # the sections - a line of zeros would read as "measured, and free".
  _gcs="$(awk -F= '
    $1 ~ /^(metrics|fsm|lab|energy|writer|publish|sock|other|startup)_cpu_ms$/ && $2 ~ /^[0-9]+$/ { v[$1] = $2; if ($1 == "metrics_cpu_ms") have = 1 }
    $1 == "governor_cpu_ms" && $2 ~ /^[0-9]+$/ { all = $2 }
    END {
      if (!have) exit
      n = split("metrics fsm lab energy writer publish sock other startup", k, " ")
      for (i = 1; i <= n; i++) sum += v[k[i] "_cpu_ms"]
      for (i = 1; i <= n; i++) {
        x = v[k[i] "_cpu_ms"] + 0
        line = line (i > 1 ? ", " : "") (k[i] == "sock" ? "socket" : k[i]) " " x
        if (sum > 0) line = line " (" int(x * 100 / sum + 0.5) "%)"
      }
      printf "%s = %d ms on the main thread", line, sum
      if (all > 0) printf "; governor_cpu_ms %d is the whole process, the display waiter thread included", all
    }' "$_state" 2>/dev/null)"
  [ -n "$_gcs" ] && NOTE "governor cpu by section: $_gcs"
  # Boot cost, from the last boot's log line. Decides whether a config-read cache is
  # worth the risk of new state in the atomic writer.
  _bms="$(grep -ao 'post-boot policy took [0-9]* ms' /dev/.asb_profile_state/runtime_apply.log 2>/dev/null | tail -1)"
  [ -n "$_bms" ] && NOTE "boot: $_bms"
  # Which path answered the screen question. 0=unknown 1,2=oplus 3=panel0 4=generic 5=default.
  # 5 means nothing was readable and the module assumed "on"; 0 means it never asked.
  _ssr="$(grep -m1 '^screen_src=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  case "${_ssr:-}" in
    1|2) NOTE "screen source: oplus_display (${_ssr})" ;;
    3)   NOTE "screen source: panel0-backlight" ;;
    4)   NOTE "screen source: generic backlight" ;;
    5)   NOTE "screen source: NONE readable - assuming on (idle cadence will be wrong)" ;;
    6)   NOTE "screen source: Android display state (always-on display = screen off)" ;;
    7)   NOTE "screen source: Android display state (just switched on, panel still dark)" ;;
    0)   NOTE "screen source: not sampled yet" ;;
  esac
  # Android's own display state next to it (fix115): 3/4 = doze, the always-on display. Before
  # fix115 a lit AOD backlight ran the governor screen-ON all night (OP13R: 43 min at a time).
  _dst="$(grep -m1 '^display_state=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _aod="$(grep -m1 '^screen_aod_s=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  case "${_dst:-}" in
    1) _dsn="off" ;; 2) _dsn="on" ;; 3) _dsn="doze (always-on display)" ;; 4) _dsn="doze-suspend (always-on display)" ;;
    5) _dsn="vr" ;; 6) _dsn="on-suspend" ;; -1) _dsn="not published by this ROM - panel nodes decide" ;; *) _dsn="" ;;
  esac
  [ -n "$_dsn" ] && NOTE "Android display state: ${_dsn} · always-on display counted as screen-off: $(( ${_aod:-0} / 60 )) min since governor start"
  # The display-state waiter (fix116): wakes seen the moment Android switches the display on.
  _dwu="$(grep -m1 '^display_waiter=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _dwe="$(grep -m1 '^display_state_events=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  case "${_dwu:-}" in
    2)   NOTE "display-state waiter: live · ${_dwe:-0} on/off transition(s) delivered · uevent socket parked · $(grep -m1 '^screen_on_resume_skipped=' /dev/.asb/state 2>/dev/null | cut -d= -f2) resume re-check(s) skipped (Android said off/doze)" ;;
    1)   NOTE "display-state waiter: started, waiting for Android to publish the display state (appears at the first screen off/on after boot)" ;;
    -1)  NOTE "display-state waiter: unavailable on this ROM - wakes found by display events, keys and re-checks" ;;
  esac
  # Screen-on touch watch (fix117): touches that started after a calm spell, and how many
  # lifted light idle on the spot instead of after two confirming ticks.
  _tw="$(grep -m1 '^touch_watch=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _ts="$(grep -m1 '^touch_starts=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _tl="$(grep -m1 '^touch_lifts=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  # Ticks that found the finger still down and left the watch out of the wake set: each is
  # a wake that did not happen. Read it against the touch entry of "wakeups by source" -
  # that is what a scroll still costs. Absent on a governor that re-armed on every tick.
  _th="$(grep -m1 '^touch_holdouts=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  case "$_th" in ''|*[!0-9]*) _th="" ;; esac
  case "${_tw:-}" in
    1) NOTE "touch watch: on · ${_ts:-0} touch(es) after a calm spell · ${_tl:-0} lifted light idle at once${_th:+ · $_th tick(s) left it out with the finger down}" ;;
    0) NOTE "touch watch: no direct-touch panel found - interaction is read from load and GPU only" ;;
  esac
  # How each wake was noticed. "tick" is the slow path: until then the governor is still on
  # screen-off rails while the phone is in someone's hand. A tick share near zero is the
  # goal; the late figure is an upper bound (time since the screen went off).
  _sod="$(grep -m1 '^screen_on_detect=' /dev/.asb/state 2>/dev/null | cut -d= -f2- | tr -d '"')"
  if [ -n "$_sod" ]; then
    _sot="$(printf '%s' "$_sod" | sed -n 's/.*tick:\([0-9]*\).*/\1/p')"
    _sol="$(grep -m1 '^screen_on_tick_late_max_s=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    _sos="$(grep -m1 '^screen_on_single_rechecks=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    NOTE "screen-on noticed by: $_sod  (single re-checks armed: ${_sos:-0}; slowest tick catch <= ${_sol:-0} s after screen-off)"
    # And screen-off (fix126): "tick" means the sleep rails waited for the next active tick.
    _sfd="$(grep -m1 '^screen_off_detect=' /dev/.asb/state 2>/dev/null | cut -d= -f2- | tr -d '"')"
    [ -n "$_sfd" ] && NOTE "screen-off noticed by: $_sfd"
    _skd="$(grep -m1 '^screen_on_key_devices=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    _skh="$(grep -m1 '^screen_on_key_hints=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    [ -n "$_skd" ] && NOTE "wake keys watched: ${_skd} input device(s) · ${_skh:-0} power/wakeup press(es) started a re-check"
    _lpe="$(grep -m1 '^light_idle_pin_escalations=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    [ -n "$_lpe" ] && NOTE "light idle -> moderate because the main cores sat at the light-idle ceiling: ${_lpe} time(s)"
    # A share, not a count: 5 of 201 wakes over a day is the occasional AOD/pocket case,
    # not a ROM whose display events never arrive - an absolute "> 3" warned on both.
    _sou="$(printf '%s' "$_sod" | sed -n 's/.*uevent:\([0-9]*\).*/\1/p')"
    _sor="$(printf '%s' "$_sod" | sed -n 's/.*recheck:\([0-9]*\).*/\1/p')"
    # The display-state waiter is a path of its own (fix178): left out of the total, an OP12 that
    # caught 32 wakes there and 4 by the tick read "4 of 4 screen wakes were found only by the
    # idle tick".
    _sodp="$(printf '%s' "$_sod" | sed -n 's/.*display:\([0-9]*\).*/\1/p')"
    _sall=$(( ${_sou:-0} + ${_sor:-0} + ${_sot:-0} + ${_sodp:-0} ))
    if [ "${_sot:-0}" -gt 3 ] 2>/dev/null && [ $(( ${_sot:-0} * 10 )) -gt "$_sall" ] 2>/dev/null; then
      NOTE "WARN: $_sot of $_sall screen wakes were found only by the idle tick - send this diag: the display event path misses them on this ROM"
    fi
  fi
  # Display uevents and the parking that keeps them from waking the governor with the
  # screen on (the active tick watches the panel then).
  _uet="$(grep -m1 '^uevent_events_total=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _ueb="$(grep -m1 '^uevent_by_subsys=' /dev/.asb/state 2>/dev/null | cut -d= -f2- | tr -d '"')"
  _uep="$(grep -m1 '^uevent_parks=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _ued="$(grep -m1 '^uevent_dropped_while_parked=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  # No subsystem split before the first uevent: "0 (?)" read like an unreadable counter (fix143).
  [ -n "$_uet" ] && NOTE "uevents handled: ${_uet}${_ueb:+ ($_ueb)}  ·  skipped while the screen was on: ${_ued:-n/a} over ${_uep:-0} screen-on period(s)"
  [ -n "$_wbn" ] && NOTE "writes by node: $_wbn"
  _wwo="$(grep -m1 '^walt_window_owner=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _wwr="$(grep -m1 '^walt_window_rom=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  [ "$_wwo" = rom ] && NOTE "WALT window: left to the ROM, which sizes it to the refresh rate (last seen ${_wwr:-?} ticks) - the profile value is no longer written"
  # Vendor contention beside it: passive=1 means ASB stopped reasserting on purpose.
  _vp="$(grep -m1 '^cap_vendor_passive=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _vc="$(grep -m1 '^cap_vendor_slow_clamps=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  [ -n "$_vp" ] && NOTE "vendor contention: passive=${_vp} slow_clamps=${_vc:-0}"
  # Which stage set the prime ceiling. "profile" means neither the thermal budget nor the
  # efficiency envelope lowered it - the ceiling is simply the state's own.
  _cpr="$(grep -m1 '^cap_prime_reason=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _cpb="$(grep -m1 '^cap_prime_base_khz=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _cpe="$(grep -m1 '^cap_prime_eff_khz=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  # 0 means the profile sets no ceiling for that slot: the cluster runs to its hardware
  # (or vendor) limit. Printing "0 kHz" read as if the prime were switched off.
  if [ -n "$_cpr" ]; then
    if [ "${_cpb:-0}" = "0" ] && [ "${_cpe:-0}" = "0" ]; then
      NOTE "prime ceiling: none from ASB - the top cluster runs to its hardware/vendor limit"
    else
      # The governor publishes the ceiling before it is rounded to an OPP step, so the
      # figure could be a frequency the SoC does not have (1467648). Show the step the
      # writer actually sends: the largest available frequency at or below it.
      _sp_all="$(grep -m1 '^slot_policy_ids=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
      _sp_top=""
      for _spx in $(printf '%s' "$_sp_all" | tr ',' ' '); do
        [ "$_spx" -ge 0 ] 2>/dev/null && _sp_top="$_spx"
      done
      _snapf() {
        _sw="$1"; _sb=""
        for _sf in $(cat "/sys/devices/system/cpu/cpufreq/policy${_sp_top}/scaling_available_frequencies" 2>/dev/null); do
          [ "$_sf" -le "$_sw" ] 2>/dev/null && { [ -z "$_sb" ] || [ "$_sf" -gt "$_sb" ]; } && _sb="$_sf"
        done
        printf '%s' "${_sb:-$1}"
      }
      # The figure above is the stage's wish. The writer then lifts anything under 40% of
      # the hardware maximum to the race-to-idle floor, so the boot-time fix124 diag read
      # "prime ceiling: 1017600 (surface_comfort)" while the prime was written - and held -
      # at 1862400. Say what was written when the floor moved it (fix126).
      _rqx="$(_rget requested_cpu_max_prime /dev/.asb/state 2>/dev/null)"
      if [ -n "$_sp_top" ]; then
        _cpes="$(_snapf "${_cpe:-0}")"
        if [ -n "$_rqx" ] && [ "$_rqx" -gt "${_cpes:-0}" ] 2>/dev/null && [ "${_cpes:-0}" -gt 0 ] 2>/dev/null; then
          # OP15 test58: 3648000 of a 4608000 prime is the unlock lift's 80 %, yet the line
          # always named the 40 % floor. Name the stage the written value matches: the floor
          # (at or under 40 % of the hardware maximum), a lift or escape in force now, or the
          # unlock-lift level the writer lowers again within ~10 s of the lift's end.
          _cphw="$(cat "/sys/devices/system/cpu/cpufreq/policy${_sp_top}/cpuinfo_max_freq" 2>/dev/null)"
          _cplp="$(cfg unlock_lift_pct 2>/dev/null)"
          case "$_cplp" in ''|*[!0-9]*) _cplp=80 ;; esac
          # The Smart lab's wake-lift test can run the lift lower than the setting (lift_pct).
          _cplb="$(sed -n 's/^now|.*|lift_pct=\([0-9][0-9]*\)|.*/\1/p' /dev/.asb/smart_lab.txt 2>/dev/null | head -n 1)"
          case "$_cplb" in ''|*[!0-9]*) ;; *) [ "$_cplb" -gt 0 ] && [ "$_cplb" -lt "$_cplp" ] && _cplp="$_cplb" ;; esac
          # The governor's own figure for the share in force wins when the state has it.
          _cpln="$(_rget lift_pct_now /dev/.asb/state 2>/dev/null)"
          case "$_cpln" in ''|*[!0-9]*) ;; *) [ "$_cpln" -ge 1 ] && [ "$_cpln" -le 100 ] && _cplp="$_cpln" ;; esac
          _cpwhy=""
          if [ "${_cphw:-0}" -gt 0 ] 2>/dev/null; then
            # The writer's cpu_floor_ceiling snaps the floor UP to the next step (OP15 prime:
            # 40% is 1843200, written as 1862400), so _snapf's round-down would miss it.
            _cpfw=$(( _cphw * 40 / 100 )); _cpfl=""
            for _sf in $(cat "/sys/devices/system/cpu/cpufreq/policy${_sp_top}/scaling_available_frequencies" 2>/dev/null); do
              [ "$_sf" -ge "$_cpfw" ] 2>/dev/null && { [ -z "$_cpfl" ] || [ "$_sf" -lt "$_cpfl" ]; } && _cpfl="$_sf"
            done
            if [ "$_rqx" -le "${_cpfl:-$_cpfw}" ] 2>/dev/null; then
              _cpwhy="lifted to the race-to-idle floor (40% of hardware max)"
            elif [ "$(_rget unlock_lift /dev/.asb/state 2>/dev/null)" = 1 ]; then
              _cpwhy="lifted by the unlock lift in force now ($(( _rqx * 100 / _cphw ))% of hardware max)"
            elif [ "$(_rget prime_escape /dev/.asb/state 2>/dev/null)" = 1 ]; then
              _cpwhy="lifted by the HEAVY prime escape burst in force now ($(( _rqx * 100 / _cphw ))% of hardware max)"
            elif [ "$_rqx" -ge "$(_snapf $(( _cphw * (_cplp - 5) / 100 )))" ] 2>/dev/null; then
              _cpwhy="at the unlock-lift level ($(( _rqx * 100 / _cphw ))% of hardware max; lift level ${_cplp}%) - a wake, touch or app open lifted it seconds ago, and the writer lowers it within ~10 s of the lift's end"
            else
              _cpwhy="lifted above the request by another stage ($(( _rqx * 100 / _cphw ))% of hardware max) - not the race-to-idle floor"
            fi
          fi
          NOTE "prime ceiling: $_rqx kHz written - ${_cpr} asked ${_cpes}, ${_cpwhy:-lifted above the request (race-to-idle floor, unlock lift or prime escape; hardware maximum not readable)}; profile $(_snapf "${_cpb:-0}")"
        else
          NOTE "prime ceiling: ${_cpes} kHz (profile $(_snapf "${_cpb:-0}")) - set by ${_cpr}"
        fi
      else
        NOTE "prime ceiling: ${_cpe:-?} kHz (profile ${_cpb:-?}) - set by ${_cpr}"
      fi
    fi
  fi
  _pe="$(grep -m1 '^prime_escape=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _pec="$(grep -m1 '^prime_escape_count=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _gbe="$(_rget gpu_bound_entries /dev/.asb/state 2>/dev/null)"
  [ -n "$_gbe" ] && NOTE "GPU-bound rendering: GAMING reached ${_gbe} time(s) this session without the package table (GPU 90 % busy or more for 3 ticks; latch now $(_rget gpu_bound_streak /dev/.asb/state 2>/dev/null || echo 0); last for $(_rget gpu_bound_pkg /dev/.asb/state 2>/dev/null || echo -); $(_rget gpu_bound_backoffs /dev/.asb/state 2>/dev/null || echo 0) latch(es) that fell apart at once, now $(_rget gpu_bound_need /dev/.asb/state 2>/dev/null || echo 3) ticks needed) - a game or 3D app the table does not list; a video player or a feed named here would be a false latch worth reporting"
  [ -n "$_pe" ] && NOTE "HEAVY prime escape: $([ "$_pe" = 1 ] && echo ACTIVE || echo idle) · bursts this session: ${_pec:-0} · lifted $(_rget prime_escape_total_s /dev/.asb/state 2>/dev/null || echo 0) s in total (heavy_prime_escape=$(cfg heavy_prime_escape), burst $(cfg prime_escape_burst_s) s / rest $(cfg prime_escape_rest_s) s)"
  # Bursts the gates kept shut (fix126) - a pinned prime the escape deliberately left alone.
  _psw="$(_rget prime_escape_skip_warm /dev/.asb/state 2>/dev/null)"
  _psf="$(_rget prime_escape_skip_foreign /dev/.asb/state 2>/dev/null)"
  if [ -n "$_pe" ] && [ "${_psw:-0}${_psf:-0}" != "00" ]; then
    NOTE "  not opened: ${_psw:-0} x die within 3 C of the burst's own exit mark · ${_psf:-0} x pinned at a lower ceiling ASB does not hold (lifting ASB's request would change nothing)"
  fi
  # 3+ cluster SoCs lift the middle cluster with the prime; say which this device is.
  if [ -n "$_pe" ]; then
    _pcl=$(ls -d /sys/devices/system/cpu/cpufreq/policy* 2>/dev/null | wc -l)
    if [ "${_pcl:-0}" -ge 3 ] 2>/dev/null; then
      NOTE "  burst scope: prime + middle cluster (${_pcl} clusters)$([ "$(grep -m1 '^prime_escape_mid=' /dev/.asb/state 2>/dev/null | cut -d= -f2)" = 1 ] && echo ' · mid lifted now')"
    else
      NOTE "  burst scope: big cluster (${_pcl:-?} clusters)"
    fi
  fi
  # Unlock lift (fix150): ceilings lifted for a few seconds after a wake and at the first
  # touch after it. Counts, not a judgement - the jank line of a capture says whether it helps.
  _ull="$(_rget unlock_lifts /dev/.asb/state 2>/dev/null)"
  if [ -n "$_ull" ]; then
    _uls="$(_rget unlock_lift_skips /dev/.asb/state 2>/dev/null)"
    _ulw="$(_rget unlock_lift_skip_why /dev/.asb/state 2>/dev/null)"
    _ulka="$(_rget unlock_lift_skip_arm /dev/.asb/state 2>/dev/null)"
    _ulsec="$(cfg unlock_lift_s)"
    case "$_ulw" in
      off) _ulwt="unlock_lift_s=0" ;;
      profile) _ulwt="not Smart - the shell owns the ceilings in this profile" ;;
      thermal) _ulwt="thermal cap in force, or the die at the sustained-heat mark" ;;
      warm) case "$_ulka" in
              ''|-|screen_on|glance) _ulwt="die at or above bat_comfort_temp both before the wake and at it" ;;
              *) _ulwt="die at or above bat_comfort_temp" ;;
            esac ;;
      *) _ulwt="${_ulw:--}" ;;
    esac
    if [ "${_ulsec:-3}" = 0 ]; then
      NOTE "unlock lift: off (unlock_lift_s=0)"
    else
      NOTE "unlock lift: $([ "$(_rget unlock_lift /dev/.asb/state 2>/dev/null)" = 1 ] && echo 'ACTIVE now' || echo idle) · ${_ull} lift(s) this session (wakes, first touches, app opens/closes, lock presses) · $(lift_share_text "$(cfg unlock_lift_pct)" "$(_rget lift_pct_now /dev/.asb/state 2>/dev/null)") for ${_ulsec:-3} s"
      _utl="$(_rget unlock_touch_lifts /dev/.asb/state 2>/dev/null)"
      _utd="$(_rget unlock_touch_defers /dev/.asb/state 2>/dev/null)"
      [ -n "$_utl" ] && NOTE "  routine touches: ${_utl:-0} lift(s), ${_utd:-0} deferred · one new touch lift per 5 s on Smart and Balanced, per 30 s on Battery; a finger on the glass holds a running lift; app switches, cold starts, wakes and lock presses keep their own fast paths"
      _ucb="$(_rget unlock_cool_body /dev/.asb/state 2>/dev/null)"
      [ "${_ucb:-0}" -gt 0 ] 2>/dev/null && NOTE "  warm die on a cool body: ${_ucb} tick(s) without the warm veto (die at the comfort mark, skin more than 8 C under thermal_skin_c - a burst, not heat)"
      _uhd="$(_rget unlock_hot_die /dev/.asb/state 2>/dev/null)"
      [ "${_uhd:-0}" -gt 0 ] 2>/dev/null && NOTE "  die at the sustained-heat mark: ${_uhd} screen-on pass(es) of the loop in which a lift would be refused, however cool the skin (passes, not lifts refused)"
      [ "$(_rget unlock_smart_lean /dev/.asb/state 2>/dev/null)" = 1 ] && NOTE "  battery goal (smart_goal $(cfg smart_goal) >= 67): Battery's lift rules on Smart - a lift reaches $(_ulpn="$(lift_share_now "" "$(_rget lift_pct_now /dev/.asb/state 2>/dev/null)")" && echo "${_ulpn}% of hardware max now" || echo 'four fifths of the share'), routine touches every 30 s, no finger hold ($(_rget unlock_lean_holds /dev/.asb/state 2>/dev/null || echo 0) hold(s) not given), the warm die vetoes again; wakes, first touches, app switches and cold starts still lift"
      _uws="$(_rget unlock_wake_skips /dev/.asb/state 2>/dev/null)"
      for _ulrk in wake other; do
        _ulr="$(lift_refused_text "$_ulrk" "$_uls" "$_uws" "$_ulka" "$_ulwt")"
        [ -n "$_ulr" ] && NOTE "  $_ulr"
      done
      # Smart V8 (U2/A1): the glance predictor - shadow until its "glance" calls are right
      # often enough, then a predicted glance gets a lower, 2 s lift (a touch re-arms the full one).
      _glm="$(_rget glance_mode /dev/.asb/state 2>/dev/null)"
      [ -n "$_glm" ] && NOTE "  glance predictor: $_glm · scored $(_rget glance_scored /dev/.asb/state 2>/dev/null) session(s), glance calls right $(_rget glance_tp /dev/.asb/state 2>/dev/null) / wrong $(_rget glance_fp /dev/.asb/state 2>/dev/null) (precision $(_rget glance_precision_pct /dev/.asb/state 2>/dev/null) %, applied from 85 % over 40) · cheap wakes $(_rget glance_cheap /dev/.asb/state 2>/dev/null), re-armed by a touch or app $(_rget glance_cheap_rearmed /dev/.asb/state 2>/dev/null)"
      # Smart V8 (U3): the next-app predictor - shadow until its top-3 holds the next app often
      # enough (60 % over 100 switches); nothing acts on it yet, the later stages ask it.
      _nxm="$(_rget next_mode /dev/.asb/state 2>/dev/null)"
      [ -n "$_nxm" ] && NOTE "  next-app predictor: $_nxm · scored $(_rget next_scored /dev/.asb/state 2>/dev/null) switch(es), next app in the top 3 $(_rget next_hit3 /dev/.asb/state 2>/dev/null) time(s) ($(_rget next_hit3_pct /dev/.asb/state 2>/dev/null) %, trusted from 60 % over 100), first guess right $(_rget next_hit1 /dev/.asb/state 2>/dev/null) · no guess yet $(_rget next_nopred /dev/.asb/state 2>/dev/null) · $(_rget next_apps /dev/.asb/state 2>/dev/null) app(s) known"
      # Smart V8 (R3/A9): uclamp.min on the frame threads (UI thread + RenderThread) during the lifts.
      _fbm="$(_rget frame_boost_mode /dev/.asb/state 2>/dev/null)"
      case "$_fbm" in
        '') : ;;
        off) NOTE "  frame-thread boost: off (smart_frame_boost=0)" ;;
        unsupported) NOTE "  frame-thread boost: not supported here (sched_setattr util clamp refused, errno $(_rget frame_boost_probe_errno /dev/.asb/state 2>/dev/null)) - turned off" ;;
        *) NOTE "  frame-thread boost: $_fbm (uclamp.min $(_rget frame_boost_value /dev/.asb/state 2>/dev/null) on SystemUI/launcher at wakes, the app at switches) · $(_rget frame_boost_days /dev/.asb/state 2>/dev/null) day(s), would boost $(_rget frame_boost_would /dev/.asb/state 2>/dev/null) · boosts $(_rget frame_boost_boosts /dev/.asb/state 2>/dev/null), restores $(_rget frame_boost_restores /dev/.asb/state 2>/dev/null), left to another writer $(_rget frame_boost_yielded /dev/.asb/state 2>/dev/null), failures $(_rget frame_boost_failures /dev/.asb/state 2>/dev/null)$([ "$_fbm" = report ] && echo ' · report only: acts after 7 days and 50 lifts')" ;;
      esac
      _ullv="$(_rget unlock_levels /dev/.asb/state 2>/dev/null)"
      _ullk="$(_rget unlock_level_khz /dev/.asb/state 2>/dev/null)"
      if [ "${_ullv:-0}" -gt 0 ] 2>/dev/null; then
        NOTE "  Battery lifts held by a finger kept level with the main cores: ${_ullv} time(s)$([ "${_ullk:-0}" -gt 0 ] 2>/dev/null && echo " · now prime ${_ullk} kHz")"
      fi
      _ulg="$(_rget unlock_gpu_lifts /dev/.asb/state 2>/dev/null)"
      if [ "${_ulg:-0}" -gt 0 ] 2>/dev/null; then
        NOTE "  Battery lifts that also released the light-idle GPU step: ${_ulg}$([ "$(_rget unlock_gpu /dev/.asb/state 2>/dev/null)" = 1 ] && echo ' · released now')"
      fi
      _bhk="$(_rget battery_hold_kept /dev/.asb/state 2>/dev/null)"
      if [ -n "$_bhk" ]; then
        _bhr="$(_rget battery_hold_released /dev/.asb/state 2>/dev/null)"
        _bht="$(_rget battery_hold_testing /dev/.asb/state 2>/dev/null)"
        case "$(_rget battery_hold /dev/.asb/state 2>/dev/null)" in
          1) _bhn="held through a scroll" ;;
          0) _bhn="released - a scroll runs at the Battery ceilings" ;;
          2) _bhn="under test" ;;
          *) _bhn="not measured (not Battery, screen off, a launcher, a game or the camera)" ;;
        esac
        if [ "$(cfg battery_hold_learn)" = 0 ]; then
          NOTE "  Battery scroll hold, measured per app: off (battery_hold_learn=0) - every app keeps the hold"
        else
          NOTE "  Battery scroll hold, measured per app: kept for ${_bhk} app(s), released for ${_bhr:-0}, under test ${_bht:-0} · the app in front: ${_bhn}"
        fi
      fi
      _zcl="$(_rget zygisk_launch_accepted /dev/.asb/state 2>/dev/null)"
      if [ "$(cfg zygisk_launch)" = 1 ] || [ "${_zcl:-0}" -gt 0 ] 2>/dev/null; then
        NOTE "  Zygisk cold starts heard: ${_zcl:-0}, vetoed $(_rget zygisk_launch_vetoed /dev/.asb/state 2>/dev/null || echo 0) · lifts armed by a cold start: $(_rget unlock_cold_lifts /dev/.asb/state 2>/dev/null || echo 0) · running lifts carried over a cold start: $(_rget unlock_cold_extends /dev/.asb/state 2>/dev/null || echo 0)"
      fi
    fi
  fi
  # Which cluster looks bigger to the scheduler right now (fix130). Work goes where the
  # capacity at the CURRENT ceiling is larger; on a 6+2 part the 40% floors made that the two
  # prime cores. MHz keeps the products inside mksh's 32-bit arithmetic.
  _cpn=$(ls -d /sys/devices/system/cpu/cpufreq/policy* 2>/dev/null | wc -l)
  if [ "${_cpn:-0}" -eq 2 ] 2>/dev/null; then
    _cpt=""; for _cpd in /sys/devices/system/cpu/cpufreq/policy*; do _cpt="$_cpd"; done
    _cpf="$(awk '{print $1; exit}' "$_cpt/related_cpus" 2>/dev/null)"
    _cc0="$(cat /sys/devices/system/cpu/cpu0/cpu_capacity 2>/dev/null)"
    _cc1="$(cat "/sys/devices/system/cpu/cpu${_cpf:-6}/cpu_capacity" 2>/dev/null)"
    _cm0="$(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq 2>/dev/null)"
    _ch0="$(cat /sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq 2>/dev/null)"
    _cm1="$(cat "$_cpt/scaling_max_freq" 2>/dev/null)"
    _ch1="$(cat "$_cpt/cpuinfo_max_freq" 2>/dev/null)"
    case "$_cc0$_cc1$_cm0$_ch0$_cm1$_ch1" in ''|*[!0-9]*) : ;; *)
      if [ "$_ch0" -ge 1000 ] && [ "$_ch1" -ge 1000 ]; then
        _ck0=$(( _cc0 * (_cm0 / 1000) / (_ch0 / 1000) ))
        _ck1=$(( _cc1 * (_cm1 / 1000) / (_ch1 / 1000) ))
        if [ "$_ck0" -ge "$_ck1" ]; then _cks="everyday work stays on the main cores"
        elif [ $(( _ck0 * 10 )) -ge $(( _ck1 * 9 )) ]; then _cks="nearly level (within 10%) - everyday work stays on the main cores"
        else _cks="the prime looks bigger - everyday work moves to the two prime cores"; fi
        NOTE "capacity at the ceilings: main $_cm0 kHz = $_ck0, prime $_cm1 kHz = $_ck1 (of 1024) - $_cks"
      fi ;;
    esac
    _mpl="$(_rget main_parity_lifts /dev/.asb/state 2>/dev/null)"
    if [ -n "$_mpl" ]; then
      _mpk="$(_rget main_parity_khz /dev/.asb/state 2>/dev/null)"
      _mpn="$(_rget main_parity_near /dev/.asb/state 2>/dev/null)"
      _mpo="$(_rget main_parity_over_khz /dev/.asb/state 2>/dev/null)"
      # fix132: say why there is no raise when the level step is over the 60% limit, instead
      # of "not needed" next to a capacity line that shows the prime bigger (PLQ110).
      if [ "${_mpk:-0}" -gt 0 ] 2>/dev/null; then
        if [ "${_mpn:-0}" = 1 ]; then _mps="now - main ceiling held at $_mpk kHz, the nearest step inside 60% of its maximum (level would need ${_mpo:-?} kHz)"
        else _mps="now - main ceiling held at $_mpk kHz"; fi
      elif [ "${_mpo:-0}" -gt 0 ] 2>/dev/null; then _mps="not raised - level needs $_mpo kHz, over 60% of the main maximum, and no step inside the limit gets within 10% of the prime"
      else _mps="not needed right now"; fi
      _mpc="$(_rget main_parity_cooling /dev/.asb/state 2>/dev/null)"
      _mpcl="$(_rget main_parity_cool_lifts /dev/.asb/state 2>/dev/null)"
      [ "${_mpc:-0}" = 1 ] && _mps="$_mps, held while the phone cools (trim, HEAVY or SUSTAINED) - the prime is not left the bigger cluster"
      NOTE "  main kept level with the prime: $_mps · started $_mpl times this session, ${_mpcl:-0} of them while cooling (main_capacity_parity=$(cfg main_capacity_parity))"
    fi
  fi
  P "  writer health         : attempts=${_wattempts:-0} applied=${_wapplied:-0} failures=${_wfail:-0} backoff_skips=${_wskip:-0}"
  _vct="$(_rget vendor_ceiling_ticks /dev/.asb/state 2>/dev/null)"
  _vcu="$(_rget vendor_ceiling_used_ticks /dev/.asb/state 2>/dev/null)"
  _owc="$(_rget own_ceiling_ticks /dev/.asb/state 2>/dev/null)"
  _thc="$(_rget trend_trim_held_cool /dev/.asb/state 2>/dev/null)"
  if [ -n "$_owc" ]; then
    if [ "$(_rget cap_writer /dev/.asb/state 2>/dev/null)" = "shell" ]; then
      # fix182: counted against the shell's own value in a manual profile.
      NOTE "  ceilings above ASB's cap: raised by the ROM in ${_vct:-0} ticks (clock above it in ${_vcu:-0}) since the governor started - in this manual profile the cap is the one the shell wrote, in Smart it is Smart's own wish"
    else
      NOTE "  ceilings above Smart's wish: raised by the ROM in ${_vct:-0} ticks (clock above ASB's limit in ${_vcu:-0}), by ASB's own lifts in $_owc ticks (unlock lift, prime burst, a lowering write still to land)"
    fi
  fi
  [ -n "$_thc" ] && NOTE "  thermal-trend trims held on a cool body: $_thc ticks (skin more than 8 C under thermal_skin_c=$(cfg thermal_skin_c) - a burst, not heat)"
  _sthc="$(_rget sustained_trend_held_cool /dev/.asb/state 2>/dev/null)"
  [ -n "$_sthc" ] && NOTE "  early SUSTAINED entries held on a cool body: $_sthc ticks (the die rose fast but stayed under the entry temperature - at that temperature it still enters)"
  _cbs="$(_rget comfort_trim_burst_skips /dev/.asb/state 2>/dev/null)"
  [ -n "$_cbs" ] && NOTE "  screen-on comfort trims held back on a die burst: $_cbs (the die read warm for less than 10 s - the heat of a lift, not of the use)"
  # Say what the two numbers count, because they do not count the same thing.
  #
  # A capture reads attempts=292 backoff_skips=455 - more skips than attempts, which
  # looks impossible. It is not: a write deferred by backoff returns before attempts
  # is incremented, so the two are disjoint. Total requests is their sum.
  #
  # Printing the total makes the ratio readable instead of alarming.
  case "${_wattempts:-0}${_wskip:-0}" in
    *[!0-9]*) : ;;
    *) [ "${_wskip:-0}" -gt 0 ] 2>/dev/null && \
         NOTE "  attempts and skips are disjoint: $(( ${_wattempts:-0} + ${_wskip:-0} )) requests total, $(( 100 * ${_wskip:-0} / (${_wattempts:-0} + ${_wskip:-0}) ))% deferred" ;;
  esac
  # Say WHY writes were skipped - a bare count reads as breakage.
  #
  # A healthy capture shows attempts=84 applied=83 failures=0 backoff_skips=71: almost
  # every write deferred, yet nothing wrong. The usual cause is kernel_floor_higher -
  # the kernel already enforces a minimum above what ASB asked for, so after three
  # confirmations the writer stops retrying for an hour. That is correct behaviour and
  # the opposite of a failure, but the number alone cannot say so.
  # L12: only a node's status: value, never a key - "writer_vendor_overrides=0" read as a cause.
  _wskip_why="$(grep -m1 -oE 'status:(kernel_floor_higher|unsupported_[a-z]+|vendor_[a-z_]+)' \
               "$_state" 2>/dev/null | sed 's/^status://')"
  case "$_wskip_why" in
    kernel_floor_higher) NOTE "  skips are kernel_floor_higher: the kernel enforces a higher minimum than requested - expected, not a fault" ;;
    unsupported_*)       NOTE "  skips are $_wskip_why: the node does not exist on this kernel" ;;
    vendor_*)            NOTE "  skips are $_wskip_why: the vendor owns this node right now" ;;
  esac
  # fix133: a held node defers only the request that was held; a new ceiling or floor (a
  # state change) is sent at once. Before, the back-off swallowed it for five minutes.
  _whb="$(_rget writer_hold_bypass "$_state")"
  case "$_whb" in ''|*[!0-9]*|0) : ;; *)
    NOTE "  sent through a vendor hold: $_whb (a new ceiling/floor during the 5-minute back-off; the held value itself waits)" ;;
  esac
  # Separate "this kernel does not have the node" from "the write was refused".
  #
  # walt_ravg reads back INT_MIN on a custom kernel that lacks it. The writer already
  # handles that correctly - one attempt, then quiet for the day - but it still counts
  # in the failures total, so a healthy phone on OP-WILD shows a permanent FAIL and its
  # owner reasonably reports a bug. Nothing is wrong; the node is simply not there.
  _wh_unsup="$(grep -cE '^writer_node_.*status:unsupported' /dev/.asb/state 2>/dev/null)"
  case "$_wh_unsup" in ''|*[!0-9]*) _wh_unsup=0 ;; esac
  [ "$_wh_unsup" -gt 0 ] && NOTE "of which unsupported on this kernel: $_wh_unsup (not errors - the node does not exist here)"
  _w_vendor_ceiling="$(grep -E '^writer_node_cpu_max[0-2]=.*status:vendor_stricter_ceiling' "$_state" 2>/dev/null | cut -d= -f1 | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
  [ -n "$_w_vendor_ceiling" ] && NOTE "Vendor already holds a stricter CPU ceiling on ${_w_vendor_ceiling}; ASB accepts it and avoids a cap fight."
  P "  energy policy         : shadow=$(_rget shadow_mode "$_state") budget_enabled=$(_rget thermal_budget_enabled "$_state") trim=$(_rget thermal_budget_trim_pct "$_state")% (base=$(_rget thermal_budget_base_trim_pct "$_state")% + envelope=$(_rget thermal_budget_envelope_bonus_pct "$_state")%, stage=$(_rget thermal_budget_stage "$_state")) reason=$(_rget thermal_budget_reason "$_state") dwell=$(_rget thermal_budget_dwell_s "$_state")s"
  P "  active-use runtime    : loaded=$(_rget active_efficiency_active "$_state") tier=$(_rget active_efficiency_tier "$_state") reason=$(_rget active_efficiency_reason "$_state") gpu_idle_bonus=$(_rget active_efficiency_gpu_idle_bonus_pct "$_state")% bg_delta=$(_rget active_efficiency_bg_uclamp_moderate_delta "$_state")/$(_rget active_efficiency_bg_uclamp_severe_delta "$_state")"
  # "events" read as a generic activity count; it is wakeups caused by an event.
  #
  # A capture shows events=10546 next to timer_wakeups=1963, which invites the reading
  # that the governor handles five events per wake. It does not: both are wakeup
  # counts, one from epoll and one from the timer, and their sum is the real total.
  _oh_ms="$(_rget governor_cpu_ms "$_state")"; _oh_up="$(_rget governor_uptime_s "$_state")"
  _oh_rate=""
  case "$_oh_ms:$_oh_up" in
    *[!0-9:]*|:*|*:) : ;;
    *) if [ "$_oh_up" -ge 600 ] 2>/dev/null; then
         # In awk: Android's shell counts in 32 bits, and ten minutes of CPU in ms times 3600 is past that.
         _oh_mh="$(awk -v c="$_oh_ms" -v u="$_oh_up" 'BEGIN { printf "%d", c * 3600 / u }')"
         _oh_rate=" over $(( _oh_up / 3600 )) h $(( _oh_up % 3600 / 60 )) min = $(( _oh_mh / 1000 )).$(( _oh_mh % 1000 / 100 )) s of CPU per hour"
       fi ;;
  esac
  P "  ASB overhead          : event_wakeups=$(_rget governor_event_wakeups "$_state") timer_wakeups=$(_rget governor_timer_wakeups "$_state") cpu_ms=${_oh_ms}${_oh_rate}"
  # Attribution, not just a total.
  #
  # The line above says how much overhead there was; this one says where it came from.
  # The ratio is what carries the meaning: many writes per transition means the reconcile
  # loop is fighting something, many transitions means the ladder is chattering, and a
  # high vendor count means neither - the cap is simply not ours right now.
  _ov_t="$(_rget governor_transitions "$_state")"
  _ov_w="$(_rget governor_writes "$_state")"
  _ov_a="$(_rget governor_write_attempts "$_state")"
  _ov_n="$(_rget governor_already_set "$_state")"
  _ov_pr="$(_rget governor_precheck_reads "$_state")"
  _ov_rb="$(_rget governor_readbacks "$_state")"
  case "$_ov_t" in ''|*[!0-9]*) _ov_t=0 ;; esac
  case "$_ov_w" in ''|*[!0-9]*) _ov_w=0 ;; esac
  case "$_ov_a" in ''|*[!0-9]*) _ov_a="$_ov_w" ;; esac
  case "$_ov_n" in ''|*[!0-9]*) _ov_n=0 ;; esac
  case "$_ov_pr" in ''|*[!0-9]*) _ov_pr=0 ;; esac
  case "$_ov_rb" in ''|*[!0-9]*) _ov_rb=0 ;; esac
  P "    by source        : transitions=$_ov_t writer_attempts=$_ov_a physical_writes=$_ov_w"
  P "    writer I/O       : already_set=$_ov_n precheck_reads=$_ov_pr confirm_reads=$_ov_rb vendor_overrides=$(_rget governor_vendor_overrides "$_state")"
  _wb="$(_rget write_batches "$_state")"
  case "$_wb" in ''|*[!0-9]*) _wb=0 ;; esac
  if [ "$_wb" -gt 0 ] 2>/dev/null && [ "$_ov_w" -gt 0 ] 2>/dev/null; then
    P "    write batches    : $_wb ($(( _ov_w / _wb )) nodes per batch)"
  fi
  _ph="$(_rget probe_cache_hits "$_state")"; _pm="$(_rget probe_cache_misses "$_state")"
  case "$_ph" in ''|*[!0-9]*) _ph=0 ;; esac
  case "$_pm" in ''|*[!0-9]*) _pm=0 ;; esac
  if [ $(( _ph + _pm )) -gt 0 ]; then
    P "    probe cache      : hits=$_ph misses=$_pm ($(( _ph * 100 / (_ph + _pm) ))% avoided forks)"
  fi
  # fix124: the foreground app read from the top-app cgroup - no fork, no dumpsys, nothing
  # asked of the app. Misses above are the dumpsys fallbacks (split screen, unreadable cgroup).
  _pt="$(_rget probe_topapp "$_state")"
  case "$_pt" in ''|*[!0-9]*) : ;; *)
    _ptg="$(_rget probe_topapp_game_resolved "$_state")"
    case "$_ptg" in ''|*[!0-9]*) _ptg=0 ;; esac
    P "    foreground app   : $_pt answer(s) from the top-app cgroup, $_ptg unambiguous game group(s) resolved locally (no dumpsys, the app is never asked to dump its views)" ;;
  esac
    _nt="$(_rget noop_ticks "$_state")"
    case "$_nt" in ''|*[!0-9]*) _nt=0 ;; esac
    if [ $(( _nt + _ov_t )) -gt 0 ]; then
      P "    smart re-slots   : $_nt changed nothing (Smart recomputes only, not every tick)"
    fi
      _jw="$(_rget json_written "$_state")"; _js="$(_rget json_skipped "$_state")"
      case "$_jw" in ''|*[!0-9]*) _jw=0 ;; esac
      case "$_js" in ''|*[!0-9]*) _js=0 ;; esac
      if [ $(( _jw + _js )) -gt 0 ]; then
        P "    json publishes   : written=$_jw skipped=$_js ($(( _js * 100 / (_jw + _js) ))% avoided fsync)"
      fi
  if [ "$_ov_t" -gt 0 ] 2>/dev/null; then
    # One transition legitimately writes ~4-6 nodes (two cluster caps plus the uclamp set),
    # so a flat "4+" threshold flags healthy devices. And vendor overrides inflate the write
    # count without any ladder movement at all: every vendor re-clamp forces a reconcile
    # write. Field captures tripped both ways: 6/transition with 0 overrides (healthy) and
    # 16/transition with 111 overrides (contention, not chatter) read identically.
    _ov_vo="$(_rget governor_vendor_overrides "$_state")"
    case "$_ov_vo" in ''|*[!0-9]*) _ov_vo=0 ;; esac
    _wpt=$(( _ov_w / _ov_t ))
    # governor_vendor_overrides is NOT a write count.
    #
    # It rises once per evaluation while the governor is passive - asb_governor.c only
    # increments it under g_cap_vendor_passive - and passive means ASB is deliberately NOT
    # writing the cap the vendor owns. This used to print "inflated by N vendor-override
    # rewrites", which on a field capture read 1509 rewrites against 317 writes in total:
    # impossible, and it blamed the ratio on writes that never happened.
    #
    # So the ratio is judged on real writes only, and the override figure is reported for
    # what it is - time spent deferring to the vendor.
    _ov_pas="$(_rget cap_vendor_passive "$_state")"
    if [ "$_ov_pas" = "1" ] && [ "$_ov_vo" -gt 0 ] 2>/dev/null; then
      P "    writes per transition: $_wpt  ($_ov_w writes / $_ov_t transitions)"
      P "    vendor-owned ticks   : $_ov_vo spent passive - ASB deferred to the vendor cap, no write"
    elif [ "$_ov_t" -lt 10 ] 2>/dev/null; then
      # The boot pass writes every node once before the first transition: a field diag
      # read "11 per transition - chattering" from 23 writes over 2 transitions.
      P "    writes per transition: $_wpt  ($_ov_w writes / $_ov_t transitions - too few to judge; the boot pass writes every node once)"
    else
      # Judged against what a transition writes on THIS phone, and chatter judged by how
      # often the state changes (fix179). "8+ suggests the ladder is chattering" read 13 on
      # a CPH2691 - three cpufreq slots, so a transition alone writes up to nine nodes, and
      # between transitions the writer also served 65 unlock lifts, 63 prime bursts and 296
      # re-sends through a vendor hold - with 35 state changes an hour, one every 100 s.
      # Many writes per transition is the writer's extra work; chatter is many transitions.
      _ov_sl="$(_rget slot_policy_ids "$_state" | tr ',' '\n' | grep -c '^[0-9]')"
      case "$_ov_sl" in ''|0) _ov_sl=2 ;; esac
      _ov_nd=$(( 2 * _ov_sl + 3 ))
      _ov_ul="$(_rget unlock_lifts "$_state")"; _ov_pb="$(_rget prime_escape_count "$_state")"
      _ov_hb="$(_rget writer_hold_bypass "$_state")"; _ov_up="$(_rget governor_uptime_s "$_state")"
      case "$_ov_ul" in ''|*[!0-9]*) _ov_ul=0 ;; esac
      case "$_ov_pb" in ''|*[!0-9]*) _ov_pb=0 ;; esac
      case "$_ov_hb" in ''|*[!0-9]*) _ov_hb=0 ;; esac
      case "$_ov_up" in ''|*[!0-9]*) _ov_up=0 ;; esac
      if [ "$_wpt" -gt "$_ov_nd" ]; then
        P "    writes per transition: $_wpt - above the $_ov_nd nodes one transition writes on $_ov_sl cpufreq slot(s); between transitions the writer also served $_ov_ul unlock lift(s), $_ov_pb prime burst(s) and $_ov_hb re-send(s) through a vendor hold"
      else
        P "    writes per transition: $_wpt (normal - one transition writes up to $_ov_nd nodes on $_ov_sl cpufreq slot(s))"
      fi
      if [ "$_ov_up" -ge 3600 ]; then
        _ov_tph=$(( _ov_t * 3600 / _ov_up ))
        if [ "$_ov_tph" -ge 360 ]; then
          P "    state changes    : $_ov_tph an hour, one every $(( _ov_up / _ov_t )) s - the ladder is chattering"
        else
          P "    state changes    : $_ov_tph an hour, one every $(( _ov_up / _ov_t )) s on average - not a chattering ladder"
        fi
      fi
    fi
  fi
  if [ "${_wfail:-0}" = "0" ]; then
    NOTE "All observed native writes have read back successfully."
  else
    # Frequency-table size first: it decides how to read everything below.
    _ftn="$(grep -m1 "^freq_table_n=" /dev/.asb/state 2>/dev/null | cut -d= -f2 | tr -d "\"")"
    case "${_ftn:-}" in
      ""|0,0,0) NOTE "OPP table not enumerable on this kernel - ceilings are written unrounded,"
                NOTE "  so observed>requested below is the kernel rounding up, not a vendor override." ;;
      *) NOTE "OPP steps per cluster: ${_ftn} (snapping active)" ;;
    esac
    NOTE "Writer failures are backoff-limited. Recent rejected writes:"
    # Show the rows instead of naming the file.
    #
    # This used to say "inspect /dev/.asb/write_errors" - which is exactly what nobody can
    # do from a pasted report, and what turned a one-line diagnosis into three rounds of
    # guessing at which node was failing and why. The rows carry the node, the value asked
    # for and the value read back; that triple is usually the whole answer.
    if grep -q '^FAIL ' /dev/.asb/write_errors 2>/dev/null; then
      grep '^FAIL ' /dev/.asb/write_errors 2>/dev/null | tail -8 | while IFS= read -r _wl; do
        P "    $_wl"
      done
      NOTE "counts by node:"
      sed -n '/^FAIL /s/.*node=\([A-Za-z_0-9]*\).*/\1/p' /dev/.asb/write_errors 2>/dev/null |
        sort | uniq -c | sort -rn | head -6 | while read -r _wn _wnode; do
          P "    ${_wnode}: ${_wn} rejected write(s)"
        done
    elif [ -s /dev/.asb/write_errors ]; then
      NOTE "(only unsupported device nodes are recorded; they are not rejected writes)"
    else
      NOTE "(no rows recorded yet - failures counted but nothing written to /dev/.asb/write_errors)"
    fi
    if grep -q '^UNSUPPORTED ' /dev/.asb/write_errors 2>/dev/null; then
      NOTE "Capability-only readbacks (long backoff; not counted as successful writes):"
      grep '^UNSUPPORTED ' /dev/.asb/write_errors 2>/dev/null |
        tail -4 |
        while IFS= read -r _wl; do
          P "    $_wl"
        done
    fi
  fi
else
  P "  (native state unavailable — start the governor before checking applied telemetry)"
fi

# =====================================================================
SEC "0a1. STOCK-FILE INVENTORY  (what was patchable at install — install_probe.txt)"
_probe="/data/adb/asb/install_probe.txt"
if [ -f "$_probe" ]; then
  # Echo the install-time per-subsystem summary (audio/wifi/perf/gps/camera/cpu)
  # plus the declared audio SKU, so a field report shows exactly what ASB found
  # it could tune on this specific model.
  _pl="$(grep -E '^[[:space:]]*declared_sku=' "$_probe" 2>/dev/null | head -1 | sed 's/^[[:space:]]*//')"
  [ -n "$_pl" ] && P "  $_pl"
  # Per-subsystem summary of what ASB actually tuned on THIS model (key-level).
  sed -n '/SUMMARY (what ASB/,/Inventory only/p' "$_probe" 2>/dev/null \
    | grep -E '^[[:space:]]+(audio|wifi|perf|gps|camera|cpu)[[:space:]]+:' \
    | while IFS= read -r _ln; do P "  $_ln"; done
  # Key-level tunability detail (which exact keys exist on this device's stock).
  _ct="$(grep -E '^[[:space:]]*camera_tunable=' "$_probe" 2>/dev/null | head -1 | sed 's/.*=//')"
  _at="$(grep -E '^[[:space:]]*audio_tunable=' "$_probe" 2>/dev/null | head -1 | sed 's/.*=//')"
  _wt="$(grep -E '^[[:space:]]*wifi_tunable=' "$_probe" 2>/dev/null | head -1 | sed 's/.*=//')"
  _mt="$(grep -E '^[[:space:]]*media_codecs_tunable=' "$_probe" 2>/dev/null | head -1 | sed 's/.*=//')"
  _pt="$(grep -E '^[[:space:]]*perf_tunable=' "$_probe" 2>/dev/null | head -1 | sed 's/.*=//')"
  _gt="$(grep -E '^[[:space:]]*gps_tunable=' "$_probe" 2>/dev/null | head -1 | sed 's/.*=//')"
  if [ -n "$_ct$_at$_wt$_mt$_pt$_gt" ]; then
    P "  tunable: camera=${_ct:-?} audio=${_at:-?} wifi=${_wt:-?} media=${_mt:-?} perf=${_pt:-?} gps=${_gt:-?}"
  fi
  NOTE "Captured at install. Full inventory + key lists: $_probe"
else
  P "  (install_probe.txt not present — written on next install)"
fi

# =====================================================================
SEC "0a6. DEVICE-ADAPTIVE BOUNDS  (OP15-ratio synthesis — device_bounds.env)"
_dbounds="/data/adb/asb/device_bounds.env"
_ovr_flag="$(cfg device_bounds_override)"
P "  override active       : ${_ovr_flag:-0}  (governor consumes device_bounds.env only when =1)"
_dba="$(_rget device_bounds_applied /dev/.asb/state)"
_dbstatus="$(_rget device_bounds_status /dev/.asb/state)"
_dbreason="$(_rget device_bounds_reason /dev/.asb/state)"
if [ -z "$_dbstatus" ] && [ -r "$MODDIR/runtime/asb_device_bounds.sh" ]; then
  . "$MODDIR/runtime/asb_device_bounds.sh"
  asb_device_bounds_validate "$_dbounds" || true
  _dbstatus="$ASB_BOUNDS_STATUS"
  _dbreason="$ASB_BOUNDS_REASON"
fi
P "  bounds status         : ${_dbstatus:-unknown}/${_dbreason:-unknown} (applied/stale/skipped + reason)"
case "${_ovr_flag:-0}:${_dba:-}" in
  1:0) P "  [WARN] override=1 but the governor loaded 0 values - it runs the compiled OP15 reference rails (snapped to this device's table)" ;;
  1:[1-9]*) P "  governor loaded       : ${_dba} value(s) at start" ;;
esac
if [ -f "$_dbounds" ]; then
  _dconf="$(grep -E '^confidence=' "$_dbounds" 2>/dev/null | head -1 | cut -d= -f2-)"
  [ -n "$_dconf" ] || _dconf="$(grep -E '^# confidence=' "$_dbounds" 2>/dev/null | head -1 | sed 's/^# confidence=//' | awk '{print $1}')"
  _dschema="$(grep -E '^schema=' "$_dbounds" 2>/dev/null | head -1 | cut -d= -f2-)"
  P "  synthesis confidence  : ${_dconf:-unknown} (schema=${_dschema:-legacy}; overrides require high)"
  _dfull="$(grep -E '^cluster_signature_full=' "$_dbounds" 2>/dev/null | head -1 | cut -d= -f2-)"
  _droles="$(grep -E '^logical_roles=' "$_dbounds" 2>/dev/null | head -1 | cut -d= -f2-)"
  _dmap="$(grep -E '^policy_map=' "$_dbounds" 2>/dev/null | head -1 | cut -d= -f2-)"
  P "  full CPU identity     : ${_dfull:-not exposed}"
  P "  logical writer roles  : ${_droles:-not exposed}"
  P "  physical policy map   : ${_dmap:-not exposed} (id:slot:hw_max:opp_count:opp_min:opp_max)"
  _nvals="$(grep -cE '^[A-Z].*=' "$_dbounds" 2>/dev/null)"
  if [ "${_nvals:-0}" -gt 0 ] 2>/dev/null; then
    P "  synthesised bounds (scaled from OP15 ratios, snapped to this device):"
    grep -E '^[A-Z].*=' "$_dbounds" 2>/dev/null | while IFS= read -r _l; do P "    $_l"; done
    _dfo="$(bounds_floor_order "$_dbounds")"; [ -n "$_dfo" ] && NOTE "$_dfo"
    if [ "${_ovr_flag:-0}" != "1" ]; then
      NOTE "These are a PREVIEW — not applied (override flag is off). The governor is using its compiled defaults. On OP15 the synthesised values equal those defaults anyway."
    elif [ "${_dbstatus:-}" = "applied" ] && [ "${_dba:-0}" -gt 0 ] 2>/dev/null; then
      NOTE "ACTIVE: the governor loaded these over its compiled defaults at boot after identity/topology validation."
    else
      NOTE "NOT ACTIVE: validation reported ${_dbstatus:-skipped}/${_dbreason:-unknown}; the file is preserved for diagnostics and compiled defaults stand."
    fi
  else
    P "  (no overrides emitted — see confidence note above; compiled defaults stand)"
  fi
else
  P "  (device_bounds.env not present yet — writes at install or next boot)"
fi

SEC "0a7. AUTO-DEGRADE TIMING  (effective built-in gates)"
P "  auto_degrade_time_gate=builtin: thermal share requires 120s of classified load; gap/ratio and hard-gap gates are event-driven"
P "  There is no hidden single timer and no public config key to drift between releases."

# =====================================================================
SEC "0b. MODULE STATE  (running, mounts, governor)"
P "  module flags:"
for _fl in disable remove update skip_mount; do
  [ -f "$MODDIR/$_fl" ] && P "    - $_fl present (!!)" || P "    - $_fl absent (ok)"
done
# Boot fuse: post-fs-data counts the boots that never finish while a bind or the generated overlay
# is in place; a finished boot sets the count back to zero.
_bf_dir="${ASB_DIAG_FUSE_DIR:-/data/adb/asb}"
P "  boot fuse: unfinished boots counted = $(cat "$_bf_dir/vendor_boot_counter" 2>/dev/null || echo 0)"
_bf_last="$(grep -s 'action=boot counter=' "${ASB_DIAG_MOUNTS_LOG:-$_bf_dir/vendor_mounts.log}" | tail -n 1)"
[ -n "$_bf_last" ] && P "    last count: $_bf_last"
if grep -qs '^boot_fuse ' "$_bf_dir/vendor_overlay_blocked"; then
  NOTE "boot fuse TRIPPED ($(head -n 1 "$_bf_dir/vendor_overlay_blocked")): the phone did not finish booting several times in a row, so ASB removed its overlay and binds; the next module install builds them again"
fi
# governor process
_gov_pid="$(pgrep -f '/bin/asb$' 2>/dev/null | head -1)"
if [ "$(cat "$MODDIR/current_profile" 2>/dev/null)" = "stock" ]; then
  V "ASB governor stopped (Stock profile)" "stopped" "$([ -n "$_gov_pid" ] && echo running || echo stopped)" eq
  # fix177: the settings part of the Stock switch runs in the background; a ledger still here
  # means it was superseded or deferred, and those settings still hold profile values.
  if [ -s /data/adb/asb/profile_runtime_baseline.v1 ]; then
    _pb_n="$(grep -c '^setting|' /data/adb/asb/profile_runtime_baseline.v1 2>/dev/null)"
    if pgrep -f 'apply_profile.sh --stock-finish' >/dev/null 2>&1; then
      NOTE "Stock: $_pb_n profile setting(s) are being put back right now (background pass)"
    else
      NOTE "Stock: $_pb_n profile setting(s) not put back yet - choose Stock again or reboot (boot completes the restore)"
    fi
  fi
else
  V "ASB governor process alive" "running" "$([ -n "$_gov_pid" ] && echo running || echo stopped)" eq
fi
# What ASB itself costs in memory (stack plan 4.1): every resident ASB process and its PSS,
# read once from smaps_rollup here; nothing samples it in the background. asbdiag and the
# helpers it starts are not counted. Toybox ps strips argv[0]'s path, so the governor's ARGS
# is a bare "asb": match it by the PID found above.
# 17.12: nor are the shells that started asbdiag (the WebUI worker counted as asb_debug_support.sh).
_asb_anc=" "; _asb_p="$PPID"; _asb_i=0
while [ "${_asb_p:-0}" -gt 1 ] && [ "$_asb_i" -lt 8 ]; do
  _asb_anc="$_asb_anc$_asb_p "; _asb_i=$((_asb_i + 1))
  _asb_p="$(sed 's/.*) //' "/proc/$_asb_p/stat" 2>/dev/null | cut -d' ' -f2)"
done
_asb_mem="$(ps -A -o PID,PPID,ARGS 2>/dev/null | awk -v me="$$" -v anc="$_asb_anc" -v gov="${_gov_pid:-x}" 'NR > 1 && $1 != me && $2 != me && !index(anc, " " $1 " ") && $3 !~ /(^|\/)(awk|ps)$/ &&
    ($1 == gov || /AutoSystemBoost|\/bin\/asb( |$)|asb_[a-z0-9_]+\.sh|asb_dsp_attach|asb_btcodec| --touch-wait /) && !/asb_diag|asbdiag/ {
  n = "";
  # V67: the resident codec helper (app_process --nice-name=asb_btcodec) counts too.
  for (i = 3; i <= NF; i++) if ($i ~ /\.sh$/ || $i ~ /asb_dsp_attach$/ || $i ~ /^asb_btcodec$/) { n = $i; break }
  # The LTPO touch controller waits in ASB'"'"'s binary: the controller'"'"'s cost, not the governor'"'"'s.
  if (n == "" && / --touch-wait /) n = "asb_ltpo_touch.sh";
  if (n == "") n = ($1 == gov || $3 ~ /\/asb$/) ? "governor" : $3;
  sub(/.*\//, "", n); print $1, n }')"
if [ -n "$_asb_mem" ]; then
  # test65: /proc/PID/stat beside the PSS - fields after the last ") ": 12-15 utime, stime,
  # cutime, cstime and 20 starttime, in clock ticks (USER_HZ 100).
  _asb_rows="$(printf '%s\n' "$_asb_mem" | while read -r _mp _mn; do
    _mk="$(awk '/^Pss:/ { print $2; exit }' "/proc/$_mp/smaps_rollup" 2>/dev/null)"
    _ms="$(sed 's/.*) //' "/proc/$_mp/stat" 2>/dev/null)"
    printf '%s %s %s\n' "$_mn" "${_mk:-0}" "$_ms"
  done)"
  _asb_mem="$(printf '%s\n' "$_asb_rows" | awk '{ if (!($1 in k)) o[++m] = $1; k[$1] += $2; c[$1]++; t += $2; n++ }
    END { printf "%d processes, PSS %.1f MB:", n, t / 1024
          for (i = 1; i <= m; i++) { x = o[i]; printf " %s %.1f MB%s;", x, k[x] / 1024, (c[x] > 1 ? " (" c[x] ")" : "") } }')"
  NOTE "ASB resident memory: ${_asb_mem%;}"
  # One script's processes share its oldest one's age: a subshell forked a second ago would
  # turn a few ticks into seconds per hour (V66 owner log: io_scheduler 3.3 M ms/h).
  _asb_cpu="$(printf '%s\n' "$_asb_rows" | awk -v up="$(cut -d' ' -f1 /proc/uptime 2>/dev/null)" '
    NF >= 22 { age = up - $22 / 100; if (age <= 0) next
      if (!($1 in t)) o[++m] = $1   # listed as found: the order of "for (x in a)" differs between awks
      t[$1] += ($14 + $15 + $16 + $17) * 10; if (age > a[$1]) a[$1] = age }
    # V67-test7: a script started under a minute ago has no hourly figure (24 s of work read as
    # 2463158 ms/h): its CPU so far is given with its age.
    END { for (i = 1; i <= m; i++) { x = o[i]; if (a[x] >= 60) printf " %s=%d", x, t[x] * 3600 / a[x] + 0.5 }
          for (i = 1; i <= m; i++) { x = o[i]; if (a[x] < 60) printf " %s=%dms-in-%ds(just-started)", x, t[x], a[x] + 0.5 }
          # 13R 24.12: at 845 s of uptime the table read two to four times the steady figures and
          # went into a comparison all the same - boot_inflated=1 is the flag a parser can drop it by.
          if (up + 0 < 900) printf " boot_inflated=1 (uptime %d s: boot work counted over a few minutes, read it again later)", up }')"
  [ -n "$_asb_cpu" ] && NOTE "ASB CPU per script (ms/h incl. children):$_asb_cpu"
  # 13R 24.12: the governor, the one process the asb_cost figure counts, was 7388 of about
  # 456000 ms/h in this table. The sum of every resident ASB process, with the log recorder
  # apart: it runs only while a recording is on. Scripts under a minute old have no hourly figure.
  _asb_all="$(printf '%s\n' "$_asb_cpu" | tr ' ' '\n' | awk -F= '
    $1 == "boot_inflated" { b = 1; next }
    NF == 2 && $2 ~ /^[0-9]+$/ { if ($1 ~ /^asb_log_/) r += $2; else o += $2; n++ }
    END { if (n) printf "all_ms_h=%d recorder_ms_h=%d rest_ms_h=%d%s", r + o, r, o, (b ? " boot_inflated=1" : "") }')"
  [ -n "$_asb_all" ] && NOTE "ASB CPU, all resident processes (ms/h incl. children, the recorder apart): $_asb_all"
  # The same figure in the unit of the governor's own overhead line above, which reads as if it
  # were all of ASB.
  _asb_gs="$(printf '%s\n' "$_asb_cpu $_asb_all" | tr ' ' '\n' | awk -F= '$1 == "rest_ms_h" { r = $2 } $1 == "governor" { g = $2 } $1 == "boot_inflated" { b = 1 }
    END { if (r > 0 && !b) printf "%.1f s of CPU per hour, the governor %.1f s of it", r / 1000, g / 1000 }')"
  [ -n "$_asb_gs" ] && NOTE "ASB CPU, everything but the recorder: $_asb_gs"
  # Which helper of the service's five-minute pass the service.sh figure belongs to.
  _hkf="${ASB_HK_FILE:-/dev/.asb/housekeeping_cpu}"
  if [ -s "$_hkf" ]; then
    _hkl="$(awk -F'|' '
      NR == 1 { n = split($0, f, " "); for (i = 1; i <= n; i++) { split(f[i], q, "="); v[q[1]] = q[2] + 0 }; next }
      $1 == "cpu" && $3 ~ /^[0-9]+$/ { m++; k[m] = $2; c[m] = $3 + 0; t += $3 }
      END { h = (v["at"] - v["since"]) / 3600; if (h <= 0 || !m) exit
        for (i = 2; i <= m; i++) { x = c[i]; y = k[i]; for (j = i - 1; j >= 1 && c[j] < x; j--) { c[j + 1] = c[j]; k[j + 1] = k[j] }; c[j + 1] = x; k[j + 1] = y }
        printf "total=%d", t / h + 0.5; for (i = 1; i <= m; i++) printf " %s=%d", k[i], c[i] / h + 0.5
        printf " (%d passes in %.1f h, %d ms each)", v["passes"], h, v["passes"] ? t / v["passes"] : 0 }' "$_hkf" 2>/dev/null)"
    [ -n "$_hkl" ] && NOTE "ASB CPU, five-minute pass by helper (ms/h incl. children): $_hkl"
  fi
  # And the sound-route watcher's share of it.
  _rwc="$(awk '{ for (i = 1; i <= NF; i++) { split($i, q, "="); v[q[1]] = q[2] + 0 }; h = (v["at"] - v["since"]) / 3600
      if (h > 0) printf "%d (over %.1f h)", v["ms"] / h + 0.5, h; exit }' "${ASB_RW_FILE:-/dev/.asb/route_watch_cpu}" 2>/dev/null)"
  [ -n "$_rwc" ] && NOTE "ASB CPU, sound-route watcher (ms/h incl. children): $_rwc"
  # How much use the figure of asb_ltpo_touch.sh stands for.
  _ltw="$(awk -v up="$(cut -d' ' -f1 /proc/uptime 2>/dev/null)" '{ for (i = 1; i <= NF; i++) { split($i, q, "="); v[q[1]] = q[2] + 0 }; h = (up - v["since"]) / 3600
      if (h > 0.02) printf "%d touches after a pause, %d rate writes, %d looks held by the camera or a game in %.1f h (%d touches an hour)", v["touches"], v["writes"], v["holds"], h, v["touches"] / h + 0.5; exit }' "${ASB_LTPO_STATS:-/dev/.asb/ltpo_touch_stats}" 2>/dev/null)"
  [ -n "$_ltw" ] && NOTE "LTPO touch watcher: $_ltw"
else
  NOTE "ASB resident memory: no resident ASB process found"
fi
P "  current profile : $(cat "$MODDIR/current_profile" 2>/dev/null || gp persist.asb.profile)"
_prof_switching=0
pgrep -f 'apply_profile.sh --worker' >/dev/null 2>&1 && _prof_switching=1
[ "$_prof_switching" = 1 ] && NOTE "a profile switch is being applied right now - caps, leases and the network re-apply below can still change; run asbdiag again in a minute for a settled reading"
# is module's system actually mounted?
_mounted="$(grep -c "AutoSystemBoost" /proc/mounts 2>/dev/null)"
NOTE "mount entries mentioning the module: ${_mounted:-0}"
# how the overlay arrived
P "  partitions handled by root mgr (from mounts):"
for _pp in vendor odm product system_ext; do
  grep -q " /$_pp " /proc/mounts 2>/dev/null && P "    - /$_pp is a mount point" || P "    - /$_pp not separately mounted"
done

# =====================================================================
SEC "1. AUDIO  (mixer files + runtime props)"
# The SKU the platform reads first. A device can carry several sku_* trees side by side
# (pineapple next to cliffs on OP12/Ace 5); the plain glob took the alphabetically first one,
# so the report quoted a mixer file the audio HAL never loads.
MIX=""
[ -n "$_ad_live" ] && MIX="$(firstf "$_ad_live/mixer_paths_*_cdp.xml" "$_ad_live/mixer_paths*.xml")"
[ -n "$MIX" ] || MIX="$(firstf '/vendor/etc/audio/sku_*/mixer_paths_*_cdp.xml' '/odm/etc/audio/sku_*/mixer_paths_*_cdp.xml' '/vendor/etc/audio/mixer_paths*.xml' '/odm/etc/audio/mixer_paths*.xml')"
if [ -n "$MIX" ]; then
  P "  mixer file: $MIX"
  # L12: one extraction for the peak and the count. The count was a BRE with \| that toybox
  # grep does not take, so it read 0 (PASS) beside a printed peak of 100.
  _vvals=$(grep -oE '(RX_RX[012]|WSA_RX[01]) Digital Volume" value="[0-9]+"' "$MIX" 2>/dev/null | sed 's/.*value="//; s/"$//')
  _vpeak=$(printf '%s\n' "$_vvals" | grep -E '^[0-9]+$' | sort -n | tail -1)
  _vclip=$(printf '%s\n' "$_vvals" | awk '$1 + 0 > 88 { c++ } END { print c + 0 }')
  _iir=$(grep -c 'IIR0 Enable Band[1-5]" value="1"' "$MIX" 2>/dev/null)
  _rdac=$(grep -c 'HPH[LR]_RDAC Switch" value="1"' "$MIX" 2>/dev/null)
  NOTE "RX/WSA Digital Volume peak: ${_vpeak:-n/a}  (84=0dB unity; SM8650/pineapple caps at 84, sun/SM8750 at 88; SM8845/SM8850 ship a wider stock scale, peak 100)"
  _vol_vov="$(grep -E '^[[:space:]]*VENDOR_OVERLAY=' "$MODDIR/features.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r' | cut -d'#' -f1)"
  if [ "${_vclip:-0}" -gt 0 ] 2>/dev/null && { [ "$(cfg audio_profile)" = "stock" ] || [ "${_vol_vov:-0}" != "1" ]; }; then
    NOTE "Digital Volume reads above the 88 reference in $_vclip line(s) - the vendor's own stock scale (SM8845/SM8850 ship peak 100); ASB does not write it with audio_profile=stock or VENDOR_OVERLAY=0"
  else
    V "No out-of-range Digital Volume (>88 would break the speaker path)" "0" "$_vclip" eq
  fi
  # Only ASB's own claim is a verdict.
  #
  # With audio_profile=stock the module does not touch the mixer at all, so whatever the
  # vendor left in IIR0 is the vendor's business - reporting it as FAIL blamed ASB for a
  # setting it never wrote. The check is still worth printing, just not as a verdict.
  # The mixer flatten ships inside the /vendor overlay. With VENDOR_OVERLAY=0 the module
  # never mounts it, so the live mixer is the vendor's and 5 engaged bands is expected -
  # the audio block below already says "not checked" for exactly this reason, while this
  # line two screens earlier still counted a FAIL against the same missing overlay.
  _iir_vov="$(grep -E '^[[:space:]]*VENDOR_OVERLAY=' "$MODDIR/features.conf" 2>/dev/null \
             | head -1 | sed 's/.*=//' | tr -d ' \r' | cut -d'#' -f1)"
  if [ "$(cfg audio_profile)" = "stock" ]; then
    NOTE "IIR0 EQ bands engaged = $_iir (audio_profile=stock - vendor owns the mixer)"
  elif [ "${_iir_vov:-0}" != "1" ]; then
    NOTE "IIR0 EQ bands engaged = $_iir (flatten needs the /vendor overlay, VENDOR_OVERLAY=0 - not checked)"
  else
    V "IIR0 EQ bands flattened (engaged=0)" "0" "$_iir" eq
  fi
  # RDAC=1 ships in the same overlay patch as the IIR flatten, so it is ASB's only under the same gate.
  if [ "$(cfg audio_profile)" = "stock" ] || [ "${_iir_vov:-0}" != "1" ]; then
    NOTE "HPH RDAC switches on in the vendor mixer: $_rdac (vendor-owned, not an ASB change)"
  else
    V "Class-H headphone DAC armed (RDAC=1 present)" "1" "$_rdac" ge
  fi
  # aggressive (toggle)
  _aud_aggr="$(cfg audio_dac_hifi)"
  [ -n "$_aud_aggr" ] || _aud_aggr="$(cfg AUDIO_AGGRESSIVE)"
  case "${_aud_aggr:-0}" in 1|on|aggressive) _aud_aggr=1; _aud_cls=CLS_H_HIFI ;; 2) _aud_cls=CLS_AB_HIFI ;; *) _aud_aggr=0; _aud_cls='' ;; esac
  NOTE "audio_dac_hifi = ${_aud_aggr} ($( case "$_aud_aggr" in 1) echo 'class H amplifier' ;; 2) echo 'class AB amplifier' ;; *) echo off ;; esac))"
  # What the effective mixer file asks the codec for, whichever the setting: one value per
  # distinct RX HPH Mode with its count. A class the codec does not know stays in the file but
  # is not taken by the driver; the live value is then the driver's own.
  _hphm_all="$(grep -o 'RX HPH Mode" value="[A-Z_]*"' "$MIX" 2>/dev/null | sed 's/.*value="//; s/"$//' | sort | uniq -c | awk '{ printf "%s%s x%s", (n++ ? ", " : ""), $2, $1 }')"
  NOTE "RX HPH Mode in the mixer file: ${_hphm_all:-none}"
  # These land through the /vendor overlay, so without it there is nothing to check.
  #
  # The tweak being on does not mean the writes happened: mixer_paths and the media
  # profiles are patched into an overlay, and VENDOR_OVERLAY=0 ships in this build. The
  # report showed three FAIL lines for a mechanism that was never enabled, which reads as
  # a broken module rather than a disabled feature.
  _vov="$(grep -E '^[[:space:]]*VENDOR_OVERLAY=' "$MODDIR/features.conf" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r' | cut -d'#' -f1)"
  # The DAC mode itself no longer waits for that overlay: asb_dac_apply.sh binds a patched
  # copy of the live mixer at boot (T42, 09.12.2026: a OnePlus 15 read audio_dac_hifi=2 with a
  # stock mixer after every reboot). So the mode is checked whenever its bind is there.
  _dac_bound=0
  if [ "${_aud_aggr:-0}" != "0" ] && [ -r "$MODDIR/runtime/asb_dac_apply.sh" ]; then
    _dac_st="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_dac_apply.sh" status 2>/dev/null)"
    printf '%s\n' "$_dac_st" | sed -n '2,6p' | while IFS= read -r _dl; do NOTE "DAC bind: $_dl"; done
    printf '%s\n' "$_dac_st" | grep -q 'blocked=1' && P "  [WARN] Hi-Fi DAC held: the audio crash fuse took the mixer bind out - set the DAC off and on again to retry"
    if printf '%s\n' "$_dac_st" | grep -q ' state=live'; then
      _dac_bound=1
      _hpat="RX HPH Mode\" value=\"$_aud_cls\""
      _dl1="$(printf '%s\n' "$_dac_st" | awk -F' state=' 'NR > 1 && $2 ~ /^live/ { print $1; exit }')"
      V "Hi-Fi DAC: HPH companders OFF in the bound mixer (engaged=0)" "0" "$(grep -c 'HPH[LR] Compander" value="1"' "$_dl1" 2>/dev/null)" eq
      V "Hi-Fi DAC: RX HPH Mode = $_aud_cls in the bound mixer" "1" "$(grep -c "$_hpat" "$_dl1" 2>/dev/null)" ge
    elif printf '%s\n' "$_dac_st" | grep -q ' state=after_reboot'; then
      NOTE "Hi-Fi DAC prepared - takes effect after a reboot"
    fi
  fi
  if [ "${_aud_aggr:-0}" != "0" ] && [ "${_vov:-0}" != "1" ] && [ "$_dac_bound" = 0 ]; then
    NOTE "mixer/profile tweaks need the /vendor overlay (VENDOR_OVERLAY=0) - not checked"
  fi
  if [ "${_aud_aggr:-0}" != "0" ] && [ "${_vov:-0}" = "1" ] && [ "$_dac_bound" = 0 ]; then
    _comp=$(grep -c 'HPH[LR] Compander" value="1"' "$MIX" 2>/dev/null)
    _hpat="RX HPH Mode\" value=\"$_aud_cls\""
    _hifi=$(grep -c "$_hpat" "$MIX" 2>/dev/null)
    V "Aggressive: HPH companders OFF (engaged=0)" "0" "$_comp" eq
    V "Aggressive: RX HPH Mode = $_aud_cls" "1" "$_hifi" ge
  fi
else
  NA=$((NA+1)); P "  [N/A ] no mixer_paths*.xml found on /vendor or /odm"
fi
# hi-res
APOL="$(firstf '/vendor/etc/audio_policy_configuration*.xml' '/odm/etc/audio_policy_configuration*.xml' '/vendor/etc/audio/audio_policy_configuration*.xml')"
_hr_t="$(awk -F'|' '$1 ~ /audio_policy_configuration[^\/]*\.xml$/ { print $1; exit }' /data/adb/asb/odm_bind_manifest.txt 2>/dev/null)"
_hr_vov="$(grep -E '^[[:space:]]*VENDOR_OVERLAY=' "$MODDIR/features.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r' | cut -d'#' -f1)"
if [ -n "$_hr_t" ] && [ -f "$_hr_t" ]; then
  V "Hi-res 384000 present in audio policy" "1" "$(grep -c '384000' "$_hr_t" 2>/dev/null)" ge
elif [ -n "$APOL" ] && [ "${_hr_vov:-0}" = 1 ] && [ -f "$MODDIR/system$APOL" ]; then
  V "Hi-res 384000 present in audio policy" "1" "$(grep -c '384000' "$APOL" 2>/dev/null)" ge
elif [ -n "$APOL" ]; then
  NOTE "Hi-res 384000 in audio policy: $(grep -c '384000' "$APOL" 2>/dev/null) line(s) in stock $APOL - ASB does not deliver the audio policy on this install (audio tweaks off or no overlay), not checked"
else
  NOTE "audio_policy_configuration not found"
fi
# runtime audio props
#
# The last four are the audio path's power-relevant knobs: how long a track must be to
# reach the DSP offload path, how large a HAL period is, whether the output can suspend,
# and the ADM phase shift. Another module ships its own values for all of them (offload
# from 60 s down to 5, buffer 32 KB up to 200, period multiplier 4) - plausible numbers,
# but numbers the OEM already chose for this chip.
#
# Reported, not changed: the same value that saves power on one device underruns on
# another, and this project has no way to tell which without seeing what the fleet
# actually ships. Read them across a few devices first, then decide.
P "  runtime audio props:"
for _p in persist.audio.hifi persist.audio.uhqa vendor.audio.hifi.dac \
          vendor.audio.feature.hifi_audio.enable \
          persist.vendor.audio.hifi.dac.enable \
          ro.vendor.audio.sdk.fluencetype \
          vendor.audio.offload.buffer.size.kb \
          persist.vendor.audio.ull.period.size \
          vendor.audio.offload.min.duration.secs \
          vendor.audio_hal.period_multiplier \
          vendor.audio.hal.output.suspend.supported \
          vendor.audio.adm.phaseshift.ms; do
  P "    $_p = $(gp $_p)"
done

# HFP state, because that is where the field failures are.
#
# A capture from a CPH2769 recorded 35 hfp_audio disconnects in one session, median hold
# 27 seconds, 18 of them under 30 - the signature of SCO being opened, carrying nothing,
# and being torn down. A2DP was almost untouched, so this is the call profile, not music.
#
# ASB does not configure HFP and will not start: the read-only picture comes first. These
# are the knobs that decide whether the stack keeps an idle SCO link alive, and knowing
# their live values is what separates a fix from a guess.
P "  HFP / SCO state:"
for _p in persist.bluetooth.hfp_available_guard bt.max.hfpclient.connections \
          persist.vendor.btstack.enable.swb persist.vendor.qcom.bluetooth.enable.splita2dp \
          persist.bluetooth.sco_managed_by_audio; do
  P "    $_p = $(gp $_p)"
done
_hfp_sr="$(settings get global bluetooth_hfp_client_enabled 2>/dev/null)"
P "    setting bluetooth_hfp_client_enabled = ${_hfp_sr:-<unset>}"
_hfp_ev="/data/adb/asb/bt_lifecycle_events.tsv"
if [ -r "$_hfp_ev" ]; then
  P "    recorded hfp disconnects: $(grep -c 'hfp_audio_disconnect' "$_hfp_ev" 2>/dev/null)"
  P "    recorded a2dp disconnects: $(grep -c 'a2dp_profile_disconnect' "$_hfp_ev" 2>/dev/null)"
else
  P "    (no lifecycle recording - start a capture with ASB_BT_RECONNECT_TRACE=1)"
fi
# audio_profile (replaced AUDIO_EQ_COMPAT + the property half of AUDIO_AGGRESSIVE)
NOTE "audio_profile = $(cfg audio_profile)"

# =====================================================================
# media_loudness rewrites the volume curves rather than any property, so the check is
# whether the curve file carries our marker - a config value alone proves nothing here.
NOTE "media_loudness = $(cfg media_loudness)"
_vt="$(firstf '/vendor/etc/default_volume_tables.xml' '/odm/etc/default_volume_tables.xml')"
case "$(cfg media_loudness)" in
  ''|stock|off|0)
    OFF "volume curves rebuilt by ASB - media_loudness=stock, curves are left alone" "media_loudness" ;;
  *)
    if [ -n "$_vt" ] && ! grep -q 'ASB:VOLCURVE' "$_vt" 2>/dev/null && grep -q 'ASB:VOLCURVE' "$MODDIR/system${_vt}" 2>/dev/null; then
      NOTE "volume curves built (module copy marked); this shell sees the stock $_vt - the root manager serves module files without a mount here"
    elif [ -n "$_vt" ]; then
      V "  volume curves rebuilt by ASB" "present" "$(grep -m1 -o 'ASB:VOLCURVE' "$_vt" 2>/dev/null)" present
    fi ;;
esac
_a2dp_req="$(cfg bt_a2dp_offload)"
_a2dp_set="$(settings get global bluetooth_a2dp_offload_enabled 2>/dev/null)"
NOTE "bt_a2dp_offload: requested=${_a2dp_req:-auto}  ·  setting=${_a2dp_set:-<unavailable>}  ·  platform_disabled=$(gp persist.bluetooth.a2dp_offload.disabled)  ·  vendor_disabled=$(gp persist.vendor.bluetooth.a2dp_offload.disabled)"
# test33 field (OnePlus Ace 6, FiiO EH11, LDAC): forced offload + absolute volume off + LDAC Maximum,
# with com.android.bluetooth aborting in the Bluetooth audio HAL (StartSession DEAD_OBJECT), and
# "with ASB off everything is fine". Name the forced Bluetooth settings together so they can be
# switched back one by one; ASB cannot repair the HAL, only stop forcing what it may trip over.
_bt_hal_crash="$(ls -t /data/tombstones/tombstone_* 2>/dev/null | head -n 10 | while read -r _t; do grep -l 'BluetoothAudioHal' "$_t" 2>/dev/null; done | head -n 1)"
_bt_forced=""
[ "${_a2dp_req:-auto}" = on ] && _bt_forced="$_bt_forced bt_a2dp_offload=on"
[ "$(cfg bt_absvol_mode)" = disabled ] && _bt_forced="$_bt_forced bt_absvol_mode=disabled"
case "$(cfg bt_ldac_quality)" in max|990) _bt_forced="$_bt_forced bt_ldac_quality=$(cfg bt_ldac_quality)" ;; esac
case "$(cfg media_loudness)" in ''|stock) : ;; *) _bt_forced="$_bt_forced media_loudness=$(cfg media_loudness)" ;; esac
if [ -n "$_bt_hal_crash" ] && [ -n "$_bt_forced" ]; then
  P "  [WARN] Bluetooth audio HAL aborted (tombstone) while ASB forces:${_bt_forced} - for drops or distortion, return them to auto/stock one at a time, offload first"
elif [ "${_a2dp_req:-auto}" = on ] && [ "$(cfg bt_absvol_mode)" = disabled ]; then
  NOTE "Bluetooth: offload forced on and absolute volume off together - if a headset distorts at high volume, absolute volume back to stock is the first thing to try"
fi

SEC "0e. UCLAMP TIERS  (what the scheduler is allowed to ask for, per tier)"
# Read the tiers, not the lease.
#
# The lease line reports whichever tier claimed it last, so a diag showed desired=24 - the
# background value - while top-app was a different number entirely. One figure standing in
# for four made it impossible to tell whether a change to the foreground tier had taken
# effect, which is exactly the question that mattered after top-app was exempted from
# perf_ceiling_pct.
#
# top-app is the one the user is waiting on. If it reads far below the profile rail, the
# scheduler will refuse to raise frequency for the app on screen no matter what the task
# asks for - and the work then finishes slowly, with the display and radio awake for all
# of it.
for _uc_root in /dev/cpuctl /sys/fs/cgroup/cpu; do
  [ -d "$_uc_root" ] || continue
  for _uc_t in top-app foreground background system-background; do
    _uc_v=""
    for _uc_f in "$_uc_root/$_uc_t/cpu.uclamp.max" "$_uc_root/$_uc_t/uclamp.max"; do
      [ -r "$_uc_f" ] && { _uc_v="$(cat "$_uc_f" 2>/dev/null)"; break; }
    done
    [ -n "$_uc_v" ] && NOTE "$_uc_t uclamp.max = $_uc_v"
  done
  _uc_ls=""
  for _uc_f in "$_uc_root/top-app/cpu.uclamp.latency_sensitive" "$_uc_root/top-app/uclamp.latency_sensitive"; do
    [ -r "$_uc_f" ] && { _uc_ls="$(cat "$_uc_f" 2>/dev/null)"; break; }
  done
  [ -n "$_uc_ls" ] && NOTE "top-app latency_sensitive = $_uc_ls"
  break
done
NOTE "(profile rails: top-app should track UCL_TOP_MAX; perf_ceiling_pct no longer scales it)"
# The global ceiling on what any task may request as its minimum. OxygenOS ships 1024
# ("anything may demand full capacity"); ASB lowers it to the profile's top-app floor
# (never below 205). A live 1024 under a non-performance profile means the ROM put it
# back and per-cgroup ceilings are being outranked - reconcile watches this drift.
_gmin_live="$(cat /proc/sys/kernel/sched_util_clamp_min 2>/dev/null)"
case "$_gmin_live" in
  ''|*[!0-9]*) : ;;
  *)
    # fix144: with the native governor nothing sets this at boot (the legacy shell policy is
    # skipped) and the reconcile pass that was meant to watch it never ran - 23 of 24 field
    # reports read 1024. Say what is true instead of naming a target nobody applies.
    if [ -f /dev/.asb/governor.pid ] && [ ! -f /data/adb/asb/allow_boot_shell_policy ]; then
      NOTE "global sched_util_clamp_min = $_gmin_live (with the native governor the ROM's value stays, at boot and on a profile switch alike; without it a profile apply lowers it to the profile floor)"
    else
      NOTE "global sched_util_clamp_min = $_gmin_live (ASB target: (UCL_TOP_MIN*1024)/100, floor 205; OxygenOS default 1024)"
    fi ;;
esac

# The modules log and who fills it (fix189). It holds what LSPosed modules write themselves
# (XposedBridge.log - tag LSPosed-Bridge), with or without the verbose log; LSPosed has no
# switch for it. An OP15 with the verbose log off showed 20 MB an hour after boot, all of it
# this, and the card read "log off" beside it. The lines of the newest file are grouped by the
# app the hook ran in and the start of the message (digits folded), which is usually where a
# module names itself. LSPosed keeps 10 files of 4 MB per boot and moves them to log.old at the
# next start.
_asb_lsp_modlog() {
  _ml_dir="${ASB_LSPD_LOG:-/data/adb/lspd/log}"
  _ml_pk="${ASB_PKG_LIST:-/data/system/packages.list}"
  _ml_b=0; _ml_n=0
  for _ml_f in "$_ml_dir"/modules_*.log; do
    [ -f "$_ml_f" ] || continue
    _ml_s=$(wc -c < "$_ml_f" 2>/dev/null); case "$_ml_s" in ''|*[!0-9]*) continue ;; esac
    _ml_b=$((_ml_b + _ml_s)); _ml_n=$((_ml_n + 1))
  done
  [ "$_ml_n" -gt 0 ] || return 0
  NOTE "modules log (written by the LSPosed modules themselves - no switch in LSPosed, not the verbose log): $((_ml_b / 1024)) KiB in $_ml_n file(s) this boot"
  _ml_new="$(ls -t "$_ml_dir"/modules_*.log 2>/dev/null | head -1)"
  [ -s "$_ml_new" ] || return 0
  awk -v pk="$_ml_pk" '
    BEGIN { while ((getline l < pk) > 0) { split(l, q, " "); if (q[2] ~ /^[0-9]+$/ && !(q[2] in name)) name[q[2]] = q[1] } }
    /^\[ / {
      i = index($0, "] "); if (!i) next
      split(substr($0, 1, i), f, " "); u = f[3]; sub(/:$/, "", u)
      m = substr($0, i + 2); gsub(/[0-9]+/, "#", m); m = substr(m, 1, 56)
      who = (u in name) ? name[u] : (u == "1000" ? "system" : "uid " u)
      c[who " | " m]++; n++
    }
    END { for (k in c) printf "%d %d %s\n", c[k], int(c[k] * 100 / n), k }' "$_ml_new" 2>/dev/null \
    | sort -rn | head -3 | while read -r _ml_c _ml_p _ml_k; do
      NOTE "  ${_ml_p}% of the newest file (${_ml_c} lines): $_ml_k"
    done
}
SEC "0f. LSPOSED LOGGING  (ASB changes it only when you set the card)"
# Report it; change it only on request (fix187).
#
# ASB used to only report this: LSPosed is a separate root module, and writing into another
# module's settings unasked makes ASB an unannounced second writer. A user asked for the
# switch, so the card "LSPosed Verbose Log" (lsposed_verbose=keep|off) writes LSPosed's own
# setting once, when it is changed, and puts LSPosed's earlier value back on "keep". The
# state below is read from LSPosed's database (asb --lspd verbose-get); a verbose_*.log file
# alone does not say much - old ones stay on disk after the switch is turned off.
_lsp_dir=""
for _d in /data/adb/lspd /data/adb/lspd/log /data/misc/lspd; do
  [ -d "$_d" ] && { _lsp_dir="$_d"; break; }
done
if [ -z "$_lsp_dir" ]; then
  NOTE "LSPosed not present (no /data/adb/lspd) - nothing to report"
else
  NOTE "LSPosed directory: $_lsp_dir"
  _lsp_log_bytes=0; _lsp_vb_bytes=0
  for _f in /data/adb/lspd/log/*.log /data/adb/lspd/log/*/*.log; do
    [ -f "$_f" ] || continue
    _sz=$(wc -c < "$_f" 2>/dev/null)
    case "$_sz" in ''|*[!0-9]*) continue ;; esac
    _lsp_log_bytes=$(( _lsp_log_bytes + _sz ))
    case "$_f" in */verbose_*) _lsp_vb_bytes=$(( _lsp_vb_bytes + _sz )) ;; esac
  done
  NOTE "log files on disk: $(( _lsp_log_bytes / 1024 )) KiB, of which verbose: $(( _lsp_vb_bytes / 1024 )) KiB"
  _asb_lsp_modlog
  _lsp_st=""
  [ -x "$MODDIR/bin/asb" ] && _lsp_st="$("$MODDIR/bin/asb" --lspd verbose-get 2>/dev/null)"
  _lsp_v="$(echo "$_lsp_st" | sed -n 's/^verbose=//p' | head -1)"
  _lsp_r="$(echo "$_lsp_st" | sed -n 's/^reason=//p' | head -1)"
  case "$_lsp_v" in
    on)         NOTE "verbose logging: ON (LSPosed's own setting)" ;;
    default_on) NOTE "verbose logging: ON (never set - LSPosed's default)" ;;
    off)        NOTE "verbose logging: off (LSPosed's own setting; it applies from the boot after it was written)" ;;
    *)
      case "$_lsp_r" in
        no_verbose_switch) NOTE "verbose logging: this LSPosed build keeps no verbose switch in its database - LSPosed manager > Settings shows it" ;;
        *) NOTE "verbose logging: could not be read here (${_lsp_r:-?}) - LSPosed manager > Settings shows it" ;;
      esac
      ;;
  esac
  _lsp_inv="$("$MODDIR/bin/asb" --lspd modules 2>/dev/null)"
  _lsp_lay="$(echo "$_lsp_inv" | sed -n 's/^layout=//p' | head -1)"
  _lsp_sch="$(echo "$_lsp_inv" | sed -n 's/^schema=//p' | head -1)"
  _lsp_irc="$(echo "$_lsp_inv" | sed -n 's/^sqlite_rc=//p' | head -1)"
  [ -n "$_lsp_lay" ] && NOTE "module/scope tables: read (${_lsp_lay} layout)"
  [ -n "$_lsp_sch" ] && NOTE "module/scope tables: no known layout (sqlite_rc=${_lsp_irc:-?}) - the database holds: ${_lsp_sch}"
  NOTE "card lsposed_verbose=$(cfg lsposed_verbose) - keep: ASB leaves LSPosed alone; off: ASB writes LSPosed's setting once, when the card is changed, and empties the modules log every 10 min (fix197)"
  # Only a value ASB actually replaced is reported: a fix187 build also recorded "off" when
  # LSPosed's log was already off, and this line then claimed ASB had switched it off.
  _lsp_p="$(cat /data/adb/asb/lsposed_verbose_prev 2>/dev/null)"
  case "$_lsp_p" in
    on|default_on) NOTE "ASB switched it off; LSPosed had '$_lsp_p' before - keep (or uninstalling ASB) puts that back" ;;
    off) NOTE "LSPosed's log was already off when the card was set - ASB changed nothing in LSPosed" ;;
  esac
  # Written after this boot began: the running daemon still has the old value.
  _lsp_at="$(cat /data/adb/asb/lsposed_verbose_prev_at 2>/dev/null)"
  _lsp_up="$(cut -d. -f1 /proc/uptime 2>/dev/null)"; _lsp_now="$(date +%s 2>/dev/null)"
  case "$_lsp_at$_lsp_up$_lsp_now" in
    ''|*[!0-9]*) : ;;
    *) [ "$_lsp_at" -ge $(( _lsp_now - _lsp_up )) ] && NOTE "ASB wrote the setting during this boot - LSPosed picks it up at the next reboot" ;;
  esac
fi

SEC "1a2. AUDIO ROUTE  (what the pipeline is doing right now — read only)"
# Measure the audio path instead of asserting properties at it.
#
# A comparative audit of two other Qualcomm modules concluded that their real value is not
# the property packs they ship - those fight whoever else owns the same files - but the
# fact that they force the question: which route is actually active, and is anything
# offloaded? ASB has never been able to answer it, and audio is the most expensive screen-on
# phase in every capture we have: 348 mA and 14.83 %/h for Bluetooth playback in the last
# one, against 152 for the same audio with the screen off.
#
# Everything below is a read. Nothing here changes a route, a codec or a property - if a
# node is absent the line says so and the report moves on.
_ap="$(dumpsys audio 2>/dev/null)"
if [ -n "$_ap" ]; then
  NOTE "active devices: $(echo "$_ap" | grep -m1 -iE 'Devices?:.*(SPEAKER|BLUETOOTH|USB|HEADSET|HEADPHONE)' | sed 's/^[[:space:]]*//' | cut -c1-90)"
  NOTE "audio mode: $(echo "$_ap" | grep -m1 -iE '^[[:space:]]*Mode:' | sed 's/^[[:space:]]*//' | cut -c1-60)"
else
  NOTE "dumpsys audio unavailable - route unknown"
fi
# Offload EVIDENCE, not an offload verdict.
#
# The first version of this block said hw_params and the PCM device count told us whether
# the DSP or the CPU was decoding. They do not: hw_params describes a stream's format, the
# device count is static platform topology, and a2dp_offload.cap is a capability list -
# what the platform CAN do, not what it IS doing. A review caught the overreach, and it
# mattered: the next step is an A/B experiment on A2DP offload, and starting that from a
# guess dressed as a measurement is how you get a result that means nothing.
#
# So: gather the signals, print them, and say "unknown" when they do not agree. A blank is
# more useful than a confident wrong answer.
_ev_req="$(cfg bt_a2dp_offload)"
_ev_set="$(settings get global bluetooth_a2dp_offload_enabled 2>/dev/null)"
_ev_pdis="$(gp persist.bluetooth.a2dp_offload.disabled)"
_ev_vdis="$(gp persist.vendor.bluetooth.a2dp_offload.disabled)"
_ev_cap="$(gp persist.bluetooth.a2dp_offload.cap)"
# AudioFlinger names an offloaded or compressed thread outright; that is the only line here
# that describes the running pipeline rather than its configuration.
# D12 speed: one audio_flinger dump serves this line, the DSP registration and the BT thread rate
# (a here-document, not an exec argument: a dump can exceed the kernel's argument limit).
_afd="$(dumpsys media.audio_flinger 2>/dev/null)"
_ev_af="$(grep -m1 -iE 'Offload|Compress' <<EOF | sed 's/^[[:space:]]*//' | cut -c1-70
${_afd:-}
EOF
)"
NOTE "a2dp evidence: requested=${_ev_req:-auto} setting=${_ev_set:-<none>} platform_disabled=${_ev_pdis:-<none>} vendor_disabled=${_ev_vdis:-<none>}"
NOTE "a2dp codecs advertised: ${_ev_cap:-<none>}   (capability, not proof of live offload)"
NOTE "audioflinger thread: ${_ev_af:-<no offload/compress thread reported>}"
# A1: every output playing right now and the effects on it (runtime/asb_readouts.sh audio-path).
# Collected once while a song plays and once while the same file rings, the two show which
# output each takes (deep buffer, offload, low latency, spatializer) and which vendor effects
# only the music gets. Read only; usages, never package names.
if [ -n "$MODDIR" ] && [ -r "$MODDIR/runtime/asb_readouts.sh" ]; then
  _apath="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_readouts.sh" audio-path 2>/dev/null | head -n 8)"
  if [ -n "$_apath" ]; then NOTE "audio path (A1): outputs playing now, one per line"; else NOTE "audio path (A1): <not read>"; fi
  [ -n "$_apath" ] && printf '%s\n' "$_apath" | while IFS= read -r _apl; do P "    ${_apl#apath\|}"; done
  NOTE "  (A1: collect asbdiag while a song plays, and again during the same file as a ringtone, to compare the outputs)"
fi
# An offload thread is not evidence unless it belongs to THIS route, right now.
#
# The first version called any AudioFlinger Offload/Compress thread proof of A2DP
# offload. A review pointed out what that misses: the thread may serve a different
# output, or linger after playback stopped. Either way it produces a confident answer
# about Bluetooth from a signal that never mentioned Bluetooth - the same overreach
# this block was rewritten to remove once already.
#
# Three things must agree before the verdict firms up: a thread exists, the active
# route is Bluetooth, and something is actually playing. Short of that the honest
# answer is what is printed - the evidence, and "unknown".
_ev_route="$(echo "$_ap" | grep -m1 -icE 'Devices?:.*BLUETOOTH')"
_ev_play="$(grep -m1 -cE 'AudioPlaybackConfiguration .*state:started' <<EOF
${_ap:-}
EOF
)"
# Conflict first, in the same order the shared logkit uses.
#
# The previous order set "off" from the properties and then let the thread branch
# overwrite it, so a phone whose vendor property blocks offload while AudioFlinger shows
# a thread on an active BT route was told "offload thread present" - a confident answer
# assembled from two signals that contradict each other. The shared logkit already calls
# that case "unknown (conflicting)", and two copies of one contract disagreeing is the
# defect this whole block was rewritten twice to remove.
_ev_blocked=0
case "$_ev_pdis$_ev_vdis" in *true*) _ev_blocked=1 ;; esac
if [ -n "$_ev_af" ] && [ "$_ev_blocked" = "1" ]; then
  _ev_verdict="unknown (conflicting AudioFlinger/property evidence)"
elif [ -n "$_ev_af" ] && [ "${_ev_route:-0}" -gt 0 ] && [ "${_ev_play:-0}" -gt 0 ]; then
  _ev_verdict="AudioFlinger offload/compress observed during BT playback (route association unverified)"
elif [ -n "$_ev_af" ]; then
  _ev_verdict="AudioFlinger offload/compress thread present (not tied to active BT playback)"
elif [ "$_ev_blocked" = "1" ]; then
  _ev_verdict="A2DP offload blocked by platform/vendor property"
else
  _ev_verdict="unknown"
fi
NOTE "offload state: $_ev_verdict"
NOTE "(read-only section: ASB changes nothing here, it only reports what the platform chose)"

SEC "1b. DSP ENGINE  (what the effect is actually doing)"
# The whole DSP block was missing from this report - six settings, none of them checked,
# on the subsystem most likely to be silently doing nothing. Config against live property
# is the only way to tell "configured" from "in force": the library reads the properties,
# not governor.conf.
# Marker probes are content checks: under a mountless metamodule this shell may not see the
# /vendor copy the audio HAL maps, so the module copy (same bytes) stands in, and says so.
_dsp_lib=""; _dsp_lib_src=live
for _dlc in /vendor/lib64/soundfx/libz_asbdsp.so /vendor/lib/soundfx/libz_asbdsp.so; do [ -f "$_dlc" ] && { _dsp_lib="$_dlc"; break; }; done
if [ -z "$_dsp_lib" ]; then
  for _dlc in "$MODDIR/system/vendor/lib64/soundfx/libz_asbdsp.so" "$MODDIR/system/vendor/lib/soundfx/libz_asbdsp.so"; do [ -f "$_dlc" ] && { _dsp_lib="$_dlc"; _dsp_lib_src=module; break; }; done
fi
_dsp_g="$(cfg dsp_loudness)"
[ "$(cfg audio_profile)" = "eq_compat" ] && _dsp_g=eq_compat
[ "$(cfg dsp_outputs)" = "off" ] && _dsp_g=outputs_off
case "$_dsp_g" in ''|0|off) NOTE "dsp_loudness = off - the effect is released from the audio path entirely" ;;
  eq_compat) NOTE "audio_profile = eq_compat - the ASB DSP is intentionally off; tone, dynamics and headroom settings are kept for stock/hifi" ;;
  outputs_off) NOTE "dsp_outputs = off - the DSP is switched off (enable=$(gp persist.asb.dsp.enable)); loudness $(cfg dsp_loudness), bass $(cfg dsp_bass), voice $(cfg dsp_voice), width $(cfg dsp_width), clarity $(cfg dsp_clarity), rumble $(cfg dsp_rumble) and headroom are kept for when an output is picked again" ;;
  *[!0-9]*)
    NOTE "dsp_loudness has a non-numeric value; native gain capability is unknown" ;;
  *)
    _dsp_requested_mb=$((_dsp_g * 100))
    _dsp_expected_mb="$_dsp_requested_mb"
    [ "$_dsp_expected_mb" -gt 3000 ] && _dsp_expected_mb=3000
    # A thermally reduced gain is correct behaviour, not a failed write.
    #
    # Graded against what the module DECIDED (gain_applied_mb), not against the request: a
    # deliberate back-off is not a delivery failure. From fix135 the decision is made by
    # asb_dsp_thermal.sh - battery temperature with hysteresis, loudspeaker only - and it
    # leaves its reasoning in /dev/.asb/dsp_thermal, which is what is quoted here. The old
    # rule read the CPU's hottest core at random moments and kept the answer; seven captures
    # showed want 2500, live 800 or 1200 with the die already back under 55 C.
    _dsp_live_mb="$(gp persist.asb.dsp.gain_mb)"
    _dsp_decided_mb="$(gp persist.asb.dsp.gain_applied_mb)"
    case "$_dsp_decided_mb" in ''|*[!0-9]*) _dsp_decided_mb="" ;; esac
    _dsp_th_step="$(sed -n 's/^step=//p' /dev/.asb/dsp_thermal 2>/dev/null | head -1)"
    _dsp_th_bat="$(sed -n 's/^bat_dC=//p' /dev/.asb/dsp_thermal 2>/dev/null | head -1)"
    _dsp_th_why="$(sed -n 's/^reason=//p' /dev/.asb/dsp_thermal 2>/dev/null | head -1)"
    _dsp_th_c="$_dsp_th_bat"
    case "$_dsp_th_bat" in ''|*[!0-9]*) _dsp_th_c="?" ;; *) _dsp_th_c="$((_dsp_th_bat / 10)).$((_dsp_th_bat % 10))" ;; esac
    if [ -n "$_dsp_decided_mb" ] && [ "$_dsp_decided_mb" -lt "$_dsp_expected_mb" ] 2>/dev/null \
       && [ "$_dsp_live_mb" = "$_dsp_decided_mb" ]; then
      if [ "$_dsp_th_why" = "hot_speaker" ]; then
        NOTE "DSP gain ${_dsp_live_mb}mB (requested ${_dsp_expected_mb}) - heat back-off on the loudspeaker: battery ${_dsp_th_c} C, step ${_dsp_th_step} (full gain again under 40 C)"
      else
        NOTE "DSP gain ${_dsp_live_mb}mB (requested ${_dsp_expected_mb}) - lowered earlier, not by the current rule (${_dsp_th_why:-no decision recorded yet}); the minute check in service.sh gives it back"
      fi
    else
      V "  DSP gain applied (persist.asb.dsp.gain_mb)" "$_dsp_expected_mb" "$_dsp_live_mb"
    fi
    [ -n "$_dsp_th_step" ] && \
      NOTE "  heat back-off: step ${_dsp_th_step} (battery ${_dsp_th_c} C, ${_dsp_th_why}) - loudspeaker only; 42/45 C down, 43/40 C back"
    [ "$_dsp_requested_mb" -ne "$_dsp_expected_mb" ] && \
      NOTE "  requested ${_dsp_requested_mb}mB is safely capped to ${_dsp_expected_mb}mB (+30 dB source limit; old prebuilts remain capped at +25 dB)"
    # enable=1 is only reachable when the native effect has a library to load. Gate the verdict
    # on a staged library (T48, Ace 6 / 15R since test33): with none under /vendor and none in the
    # module tree the installer deliberately staged nothing for this device's audio-effect
    # interface version, so enable=0 is correct, not a failure - a red line would only train
    # people to skim past it. _dsp_lib is the live /vendor copy, else the module copy, else empty.
    if [ -n "$_dsp_lib" ]; then
      V "  DSP enabled" "1" "$(gp persist.asb.dsp.enable)" eq
      # "want 1, live 0" when the library is staged in the module tree but not yet visible under
      # /vendor - a reboot or reinstall through the root manager mounts it.
      if [ "$(gp persist.asb.dsp.enable)" != "1" ] && [ ! -f /vendor/lib64/soundfx/libz_asbdsp.so ] \
         && [ ! -f /vendor/lib/soundfx/libz_asbdsp.so ] \
         && { [ -f "$MODDIR/system/vendor/lib64/soundfx/libz_asbdsp.so" ] || [ -f "$MODDIR/system/vendor/lib/soundfx/libz_asbdsp.so" ]; }; then
        NOTE "  why: the module holds the DSP library (system/vendor/lib64/soundfx) but /vendor does not show it - the root manager or metamodule ($(sed -n 's/^id=//p' /data/adb/metamodule/module.prop 2>/dev/null | head -1 | tr -cd 'A-Za-z0-9_.-' | grep . || echo none)) did not mount it; a reboot or reinstall through the root manager is the fix"
      fi
    else
      NOTE "  DSP enabled: n/a - no DSP library is staged for this device's audio-effect interface (dsp_soundfx=0); enable stays 0 by design, not a failure (see 'installed library' above and the install log under 'ASB DSP')"
    fi
    if [ "$_dsp_requested_mb" -gt 2500 ] 2>/dev/null; then
      _dsp_cap_lib=""
      for _dsp_cap_c in $_dsp_lib; do
        [ -f "$_dsp_cap_c" ] && { _dsp_cap_lib="$_dsp_cap_c"; break; }
      done
      if [ -z "$_dsp_cap_lib" ]; then
        NOTE "  +30 dB capability: unknown (DSP library not readable); the property value is not proof of native support"
      elif grep -aq 'gain_cap_mb=3000' "$_dsp_cap_lib" 2>/dev/null; then
        NOTE "  +30 dB capability marker present in $_dsp_cap_lib (source/binary contract only, not an audibility measurement)"
      else
        NOTE "  +30 dB capability marker absent in $_dsp_cap_lib: rebuild the DSP library; an old prebuilt remains capped at +25 dB even when the requested property says 3000mB"
      fi
    fi
    ;;
esac
# DSP plan D7: does the loaded library fade its processing in (and glide on a gain change), or
# does it still jump to the full gain when it lands mid-song? Its marker says which.
for _dsp_rl in $_dsp_lib; do
  [ -f "$_dsp_rl" ] || continue
  _dsp_rm="$(grep -ao 'dsp_gain_ramp_ms=[0-9]*' "$_dsp_rl" 2>/dev/null | head -n 1)"
  if [ -n "$_dsp_rm" ]; then
    NOTE "DSP fade-in: $_dsp_rm in $_dsp_rl (the effect fades in when it lands, gain changes glide)"
  else
    NOTE "DSP fade-in: no marker in $_dsp_rl - the library predates it and still jumps to the full gain when it lands (rebuild: Build DSP AIDL)"
  fi
  break
done
NOTE "dsp_bass = $(cfg dsp_bass)  ·  live: $(gp persist.asb.dsp.bass_db)"
NOTE "dsp_voice = $(cfg dsp_voice)  ·  live: $(gp persist.asb.dsp.voice)"
# The voice-tone stage lives in the native library: a library built before it ignores the
# setting while the WebUI shows the slider. AIDL logs " voice=", the legacy one reads "voice".
case "$(cfg dsp_voice)" in
  ''|0|off) : ;;
  *)
    _vt_lib=""
    for _vt_c in $_dsp_lib; do
      [ -f "$_vt_c" ] && { _vt_lib="$_vt_c"; break; }
    done
    if [ -n "$_vt_lib" ]; then
      if grep -aq ' voice=' "$_vt_lib" 2>/dev/null || grep -aq 'persist.vendor.asb.dsp.%s' "$_vt_lib" 2>/dev/null \
           && grep -aq 'voice' "$_vt_lib" 2>/dev/null; then
        NOTE "  voice tone: supported by $_vt_lib"
      else
        NOTE "  voice tone: $_vt_lib predates it - the slider has no effect until the DSP library is rebuilt"
      fi
    fi
    ;;
esac
NOTE "dsp_width = $(cfg dsp_width)  ·  live: $(gp persist.asb.dsp.width)"
case "$(cfg dsp_width)" in
  ''|0|off) : ;;
  *)
    _sw_lib=""
    for _sw_c in $_dsp_lib; do
      [ -f "$_sw_c" ] && { _sw_lib="$_sw_c"; break; }
    done
    if [ -n "$_sw_lib" ]; then
      if grep -aq ' stereo_width=' "$_sw_lib" 2>/dev/null || { grep -aq 'persist.vendor.asb.dsp.%s' "$_sw_lib" 2>/dev/null && grep -aq 'width' "$_sw_lib" 2>/dev/null; }; then
        NOTE "  stereo width: supported by $_sw_lib"
      else
        NOTE "  stereo width: $_sw_lib predates it - the slider has no effect until the DSP library is rebuilt"
      fi
    fi
    if [ -f /data/adb/asb/asb_dsp_attach ] && ! grep -aq 'persist.asb.dsp.width' /data/adb/asb/asb_dsp_attach 2>/dev/null; then
      NOTE "  stereo width: the attach daemon predates it - a width change lands with the next gain or tone change"
    fi
    ;;
esac
NOTE "dsp_clarity = $(cfg dsp_clarity)  ·  live: $(gp persist.asb.dsp.clarity)"
NOTE "dsp_rumble = $(cfg dsp_rumble)  ·  live cutoff Hz: $(gp persist.asb.dsp.rumble_hz)"
# Ringtone instance (V66 test36): the attacher's second effect on the primary output.
_dsp_ring_st="$(cat "${ASB_DSP_RING_STATE:-/dev/.asb/dsp_ring}" 2>/dev/null | head -n 1)"
NOTE "dsp_ring = $(cfg dsp_ring)  ·  live gain mB: $(gp persist.asb.dsp.ring_gain_mb)  ·  attacher: ${_dsp_ring_st:-no state (attacher predates the option or has not run)}"
# Issue #29: the ringtone role - the loudspeaker's own EQ whatever the music plays on.
NOTE "  ringtone EQ: ring_eq=$(gp persist.asb.dsp.ring_eq)  ·  requested mB: $(gp persist.asb.dsp.ring_requested_mb)  ·  speaker bands mB: $(gp persist.asb.dsp.spk_eq_b0_gain_mb)/$(gp persist.asb.dsp.spk_eq_b1_gain_mb)/$(gp persist.asb.dsp.spk_eq_b2_gain_mb)"
# V66 test50: density (dsp_ring=full) - a gentle compressor in the ringtone role; the library
# must carry asb_ring_body_v1 (asb_dsp_core.h), an older one ignores it and keeps the speaker EQ.
if [ "$(cfg dsp_ring)" = full ]; then
  _drb_lib=""
  for _drb_c in $_dsp_lib; do
    [ -f "$_drb_c" ] && { _drb_lib="$_drb_c"; break; }
  done
  if [ -n "$_drb_lib" ] && grep -aq 'asb_ring_body_v1=' "$_drb_lib" 2>/dev/null; then
    _drb_cap="the DSP library has it"
  else
    _drb_cap="the DSP library predates it - rebuilt DSP library needed, the speaker EQ still works"
  fi
  [ "$(gp persist.asb.dsp.ring_body_requested)" = 1 ] && [ "$(gp persist.asb.dsp.ring_body)" != 1 ] && _drb_cap="$_drb_cap; held off while the phone is hot"
  NOTE "  ringtone density: ring_body=$(gp persist.asb.dsp.ring_body) requested=$(gp persist.asb.dsp.ring_body_requested) - 3:1 above -18 dBFS, +6 dB make-up; $_drb_cap"
fi
# V66 test50, experimental: the maker's music effect (OplusAudioX) on ringtones/notifications.
# The attacher writes /dev/.asb/dsp_ring_vendor: state=on|partial:..|refused:..|no_call|off.
_drv_st="$(cat "${ASB_DSP_RING_VENDOR_STATE:-/dev/.asb/dsp_ring_vendor}" 2>/dev/null | head -n 1)"
if [ "$(cfg dsp_ring_vendor)" = on ] || [ -n "$_drv_st" ]; then
  _drv_u="$(gp persist.asb.dsp.ring_vendor_uuid)"
  case "$_drv_st" in
    state=on\ *) _drv_v="registered for the ringtone and notification streams" ;;
    state=partial:*) _drv_v="registered for one stream only (${_drv_st%% uuid=*})" ;;
    state=refused:*) _drv_v="the audio policy refused it (${_drv_st%% uuid=*}) - tried again on the next change or in 5 min" ;;
    state=no_call\ *) _drv_v="this Android has no stream default call" ;;
    state=off\ *|'') [ -n "$_drv_u" ] && _drv_v="published, the attacher has not answered (attacher predates it or has not run)" || _drv_v="off" ;;
    *) _drv_v="$_drv_st" ;;
  esac
  [ "$(cfg dsp_ring_vendor)" = on ] && [ -z "$_drv_u" ] && _drv_v="not published: the phone's audio effects configuration does not list the maker's effect"
  NOTE "  maker effect on ringtone (experimental): dsp_ring_vendor=$(cfg dsp_ring_vendor) uuid=${_drv_u:--} - $_drv_v"
fi
case "$_dsp_ring_st" in
  *" eq=speaker"*) NOTE "  ringtone: the library has the ringtone role - the loudspeaker's EQ, extra gain on the loudspeaker only, nothing in a call" ;;
  *" eq=media"*) NOTE "  ringtone: the library predates the ringtone role - ringtones get the music output's EQ; rebuild the DSP library (Build DSP AIDL) for the speaker EQ" ;;
esac
# Where the instance sits. session (test44) = registered as the ringtone stream's default effect:
# the audio policy puts it on each ringtone track's own session, ringtones only; stage = the
# primary output's output stage, which a fast-mixer primary output refuses to software effects;
# mix = the session-0 fallback, which AudioFlinger refuses while the music output holds the one
# session-0 chain it allows.
case "$_dsp_ring_st" in
  state=on*" via=session"*) NOTE "  ringtone: registered as the ringtone stream's default effect - Android puts it on each ringtone's and notification's own audio session (never the music); a new setting reaches the next ringtone" ;;
  state=on*" via=stage"*) NOTE "  ringtone: on the primary output's output stage (ringtone registration refused - older DSP library?)" ;;
  state=on*" via=mix"*) NOTE "  ringtone: on the primary output's session 0 (fallback: the output stage was refused - older DSP library?)" ;;
esac
if [ "$(gp persist.asb.dsp.ring_requested_mb)" != "" ] && [ "$(gp persist.asb.dsp.ring_requested_mb)" != "$(gp persist.asb.dsp.ring_gain_mb)" ]; then
  NOTE "  ringtone: the extra gain is held at 0 while the phone is hot (the speaker EQ stays)"
fi
case "$_dsp_ring_st" in
  state=eq_needs_rebuild*) NOTE "  ringtone: Speaker EQ needs the rebuilt DSP library - the instance is left off, +3/+6 dB still work" ;;
  state=music_on_primary*) NOTE "  ringtone: music plays on the primary output, so the music effect already covers ringtones there; a second instance would add its gain to the music" ;;
  state=no_primary*) NOTE "  ringtone: the audio policy lists no primary output - nothing to attach the ringtone instance to" ;;
  state=create_failed*)
    # Which step refused: session (test44: the ringtone stream's default effect, tried first),
    # stage (the output stage), set (the session-0 placement), initCheck, or setEnabled (en=,
    # added after a refusal there was published as "set=0 init=0").
    _drs_ses="$(printf '%s\n' "$_dsp_ring_st" | sed -n 's/.* session=\(-\{0,1\}[0-9][0-9]*\).*/\1/p')"
    _drs_stage="$(printf '%s\n' "$_dsp_ring_st" | sed -n 's/.* stage=\(-\{0,1\}[0-9][0-9]*\).*/\1/p')"
    _drs_set="$(printf '%s\n' "$_dsp_ring_st" | sed -n 's/.* set=\(-\{0,1\}[0-9][0-9]*\).*/\1/p')"
    _drs_init="$(printf '%s\n' "$_dsp_ring_st" | sed -n 's/.* init=\(-\{0,1\}[0-9][0-9]*\).*/\1/p')"
    _drs_en="$(printf '%s\n' "$_dsp_ring_st" | sed -n 's/.* en=\(-\{0,1\}[0-9][0-9]*\).*/\1/p')"
    if [ -z "$_drs_set$_drs_init" ]; then
      NOTE "  ringtone: create step codes not reported (the attacher predates them)"
    else
      _drs_step=""
      # set=-19 (NO_INIT) at session 0 is AudioFlinger's rule, not a missing effect: one
      # session-0 chain across all outputs, and the music output holds it (test42 field).
      if [ "${_drs_set:-0}" != 0 ]; then _drs_step="set: AudioFlinger allows one session-0 effect chain across outputs and the music output holds it"
        # stage=-19 on a phone whose primary output runs a fast mixer (OnePlus 15, test43 field)
        # is Android's rule: only hardware effects on that output stage, whatever the library.
        [ -n "$_drs_stage" ] && [ "$_drs_stage" != 0 ] && _drs_step="$_drs_step; the output stage refused too (stage=$_drs_stage: on a primary output with a fast mixer Android lets only hardware effects onto the output stage)"
        [ -n "$_drs_ses" ] && [ "$_drs_ses" != 0 ] && _drs_step="$_drs_step; the ringtone registration was refused (session=$_drs_ses: the DSP library has no ringtone entry - AIDL before test44, legacy before test61 - or the reboot after the update is pending)"
      elif [ "${_drs_init:-0}" != 0 ]; then _drs_step="initCheck"
      elif [ "${_drs_en:-0}" != 0 ]; then _drs_step="setEnabled"
      elif [ -z "$_drs_en" ]; then _drs_step="setEnabled (its code is not reported by this attacher)"
      fi
      NOTE "  ringtone: create step codes ${_drs_ses:+session=$_drs_ses }${_drs_stage:+stage=$_drs_stage }set=${_drs_set:-?} init=${_drs_init:-?} en=${_drs_en:--}${_drs_step:+ - refused at $_drs_step}"
    fi
    # test37 field: the ringtone option was on, the instance never attached, and the verdict
    # still read "everything in effect". A chosen option that is not running is held in part
    # (test61: eq and full too - a 13R with dsp_ring=full read "everything in effect").
    if [ "$(cfg dsp_ring)" != off ] && [ -n "$(cfg dsp_ring)" ]; then
      DEG "DSP ringtone gain (dsp_ring=$(cfg dsp_ring))" "ringtone instance on the primary output" "AudioFlinger refused it: ${_dsp_ring_st#state=}" "dsp_ring"
    else
      NOTE "  ringtone: AudioFlinger refused the instance on the primary output (see the attacher log with debug on)"
    fi ;;
  state=no_port_list*) NOTE "  ringtone: this Android's audio client has neither form of the output list the attacher looks for, so only the ringtone instance is left out; music is not affected" ;;
esac
if [ "$(cfg dsp_ring)" = 3 ] || [ "$(cfg dsp_ring)" = 6 ]; then
  if [ -f /data/adb/asb/asb_dsp_attach ] && ! grep -aq 'persist.asb.dsp.ring_gain_mb' /data/adb/asb/asb_dsp_attach 2>/dev/null; then
    NOTE "  ringtone: the attach daemon predates the option - it needs the rebuilt attacher"
  fi
fi
# Binary markers are read-only evidence. Absence of a marker is not proof that a device
# lacks DSP support: it only means this shipped binary was not runtime-discoverable as current.
_tf_lib=""
for _tf_c in $_dsp_lib; do
  [ -f "$_tf_c" ] && { _tf_lib="$_tf_c"; break; }
done
if [ -n "$_tf_lib" ]; then
  if grep -aq 'clarity' "$_tf_lib" 2>/dev/null && grep -aq 'rumble_hz' "$_tf_lib" 2>/dev/null; then
    NOTE "  clarity/sub-bass filter: markers present in $_tf_lib"
  else
    NOTE "  clarity/sub-bass filter: support unknown; current markers not exposed by $_tf_lib - rebuild the DSP library"
  fi
else
  NOTE "  clarity/sub-bass filter: support unknown; loaded library is not runtime-discoverable"
fi
if [ -f /data/adb/asb/asb_dsp_attach ]; then
  if grep -aq 'persist.asb.dsp.clarity' /data/adb/asb/asb_dsp_attach 2>/dev/null \
     && grep -aq 'persist.asb.dsp.rumble_hz' /data/adb/asb/asb_dsp_attach 2>/dev/null; then
    NOTE "  tone-filter live push: attacher markers present"
  else
    NOTE "  tone-filter live push: support unknown; attacher markers not exposed - rebuild asb_dsp_attach"
  fi
fi
NOTE "dsp_true_peak = $(cfg dsp_true_peak)  ·  live: $(gp persist.asb.dsp.true_peak)"
NOTE "dsp_lookahead = $(cfg dsp_lookahead)ms  ·  live: $(gp persist.asb.dsp.lookahead_ms)ms"
NOTE "dsp_dc_protect = $(cfg dsp_dc_protect)  ·  live: $(gp persist.asb.dsp.dc_protect)"
NOTE "DSP EQ route $(gp persist.asb.dsp.route): b0=$(gp persist.asb.dsp.eq_b0_f)Hz/Q$(gp persist.asb.dsp.eq_b0_q_x100)/$(gp persist.asb.dsp.eq_b0_gain_mb)mB; b1=$(gp persist.asb.dsp.eq_b1_f)Hz/Q$(gp persist.asb.dsp.eq_b1_q_x100)/$(gp persist.asb.dsp.eq_b1_gain_mb)mB; b2=$(gp persist.asb.dsp.eq_b2_f)Hz/Q$(gp persist.asb.dsp.eq_b2_q_x100)/$(gp persist.asb.dsp.eq_b2_gain_mb)mB"
if [ -n "$_tf_lib" ]; then
  if grep -aq 'dsp_advanced_v1=true_peak4x_lookahead_peq3_dc_diag' "$_tf_lib" 2>/dev/null; then
    NOTE "  advanced-v1 DSP source/binary marker present: 4x true-peak, look-ahead, PEQ3, DC and counters; runtime activity is proven only by ASB process log lines"
  else
    NOTE "  advanced-v1 DSP marker not exposed by $_tf_lib: new controls are saved but this binary predates them; rebuild via Build DSP AIDL / native release"
  fi
else
  NOTE "  advanced-v1 DSP capability unknown: loaded library is not runtime-discoverable"
fi
NOTE "dsp_compressor = $(cfg dsp_compressor)  ·  live comp: $(gp persist.asb.dsp.comp)"
# Output routing needs the rebuilt library to take effect; a config that says bt with a
# library that predates the feature will process everything and look correct here.
_dsp_o="$(cfg dsp_outputs)"
# Only meaningful while the engine is running.
#
# This reported FAIL on three of six devices in a cross-device sweep, every one of them
# with dsp_loudness=off - the effect is released from the audio path entirely, so the
# routing property is unset by design. Flagging that as a failure trains people to skim
# past red lines, which costs more than the check is worth.
if [ "$(cfg dsp_loudness)" = "off" ] || [ "$(cfg dsp_loudness)" = "0" ] || [ "$(gp persist.asb.dsp.enable)" != "1" ]; then
  NOTE "  DSP outputs: not applicable - the engine is off, so routing is unset by design"
else
  V "  DSP outputs live (persist.asb.dsp.outputs)" "${_dsp_o:-all}" "$(gp persist.asb.dsp.outputs)" eq
fi
# With dsp_outputs=all nothing tracks the route (fix145): the value is whatever was published
# last, and a CPH2691 report read "published_route=speaker" during Bluetooth playback.
case "$(gp persist.asb.dsp.outputs)" in
  ''|all) _pr_note=" (not tracked with dsp_outputs=all - the last value published, not the live route)" ;;
  *)      _pr_note="" ;;
esac
NOTE "  DSP requested/applied gain: requested=$(gp persist.asb.dsp.gain_requested_mb)mB  ·  applied=$(gp persist.asb.dsp.gain_applied_mb)mB  ·  published_route=$(gp persist.asb.dsp.route)$_pr_note"
# dumpsys audio can exceed the kernel's per-argument exec limit. Passing the whole
# capture to /system/bin/printf aborted this probe with "Argument list too long";
# a here-document feeds awk without putting the dump in an exec argument.
_lr_d="$(awk '/^[[:space:]]*- STREAM_MUSIC:/ { m = 1; next } m && /^[[:space:]]*- STREAM_/ { exit } m && /Devices:/ { print; exit }' <<EOF
${_ap:-}
EOF
)"
case "$_lr_d" in
  *bt_sco*|*BLUETOOTH_SCO*) _lr="call" ;;
  *ble_headset*|*ble_speaker*|*ble_broadcast*|*le_audio*|*BLE_*|*bt_a2dp*|*BLUETOOTH_A2DP*|*bt_le*) _lr="bt" ;;
  *usb*|*USB*|*wired_headset*|*wired_headphone*|*HEADSET*|*HEADPHONE*|*headset*|*headphone*) _lr="wired" ;;
  *speaker*|*SPEAKER*) _lr="speaker" ;;
  *) _lr="" ;;
esac
case "$(gp persist.asb.dsp.outputs)" in
  ''|all|off) : ;;
  *)
    if [ -n "$_lr" ] && [ "$_lr" != "$(gp persist.asb.dsp.route)" ]; then
      NOTE "  route lag: music is on $_lr now, the DSP still follows $(gp persist.asb.dsp.route) - the route watcher republishes within seconds; run asbdiag again if this persists"
    elif [ -n "$_lr" ] && [ "$(gp persist.asb.dsp.route_allowed)" = "0" ]; then
      # Tracking the route is not processing it: a OnePlus 15 report read "the DSP follows
      # speaker" one line above "DSP released on purpose: route speaker is not in dsp_outputs=bt".
      NOTE "  route check: music is on $_lr; the DSP tracks it but stays released there (not in dsp_outputs=$(gp persist.asb.dsp.outputs))"
    else
      [ -n "$_lr" ] && NOTE "  route check: music is on $_lr and the DSP follows $_lr"
    fi ;;
esac
# Unset is expected while the engine is off - routing is not published then.
if [ "$(gp persist.asb.dsp.enable)" = "1" ]; then
  case "$(gp persist.asb.dsp.outputs)" in
    '') NOTE "outputs property unset - library may predate per-output routing (rebuild libasbdsp)" ;;
  esac
fi
_sfx64="$(ls -l /vendor/lib64/soundfx/libz_asbdsp.so 2>/dev/null | awk '{print $5}')"; _sfx_src=""
if [ -z "$_sfx64" ] && [ "$_dsp_lib_src" = module ]; then
  _sfx64="$(ls -l "$MODDIR/system/vendor/lib64/soundfx/libz_asbdsp.so" 2>/dev/null | awk '{print $5}')"
  [ -n "$_sfx64" ] && _sfx_src=" (module copy - not visible from this shell)"
fi
NOTE "installed library: ${_sfx64:-<absent>} bytes 64-bit${_sfx_src}  ·  ABI $(cat /data/adb/modules/AutoSystemBoost/dsp_abi_installed 2>/dev/null)"
# V66 test35: on a phone with no 32-bit ABI the installer leaves the 32-bit libraries out
# (marker abi32_not_installed). Say so, so the missing /vendor/lib copy does not read as a
# broken install - and if the phone reports a 32-bit ABI after all, nothing loads a 32-bit
# copy: name the reinstall that adds it.
if [ -f "$MODDIR/abi32_not_installed" ]; then
  _a32_now="$(getprop ro.product.cpu.abilist32 2>/dev/null | tr -d ' ')"
  if [ -n "$_a32_now" ]; then
    V "32-bit libraries for the 32-bit ABI ($_a32_now)" "installed" "left out at install (no 32-bit ABI then) - reinstall ASB to add them"
  else
    NOTE "32-bit library: not installed - this phone has no 32-bit ABI ($(sed -n 's/^files=//p' "$MODDIR/abi32_not_installed" 2>/dev/null | head -n 1); $(sed -n 's/^bytes=//p' "$MODDIR/abi32_not_installed" 2>/dev/null | head -n 1) bytes saved)"
  fi
fi
# Which AIDL build it is (fix142). The fix139 library logs "ASB reconfigure" when the effect
# follows a new stream format; asked "what should the new library change?", the diag could only
# answer with the byte size.
case "$(cat /data/adb/modules/AutoSystemBoost/dsp_abi_installed 2>/dev/null)" in
  aidl*)
    if [ -n "$_dsp_lib" ] && grep -aq 'ASB reconfigure' "$_dsp_lib" 2>/dev/null; then
      NOTE "  AIDL library: fix139 build - re-tunes bass, voice and timing when the output's sample rate or channels change"
    elif [ -n "$_dsp_lib" ]; then
      NOTE "  AIDL library: built before fix139 - keeps the stream format it was created with (rebuild with build-dsp-aidl)"
    fi ;;
esac
# The process that loads effects has a different name per HAL generation: QTI's AIDL
# service on newer builds, the AOSP HIDL service (and its _64 variant) on OP12-era vendor
# images. Only the first name was tried, so on those phones the check silently vanished
# from the report instead of answering.
_dsp_pid=""
for _dsp_hn in audiohalservice.qti android.hardware.audio.service \
               android.hardware.audio.service_64 vendor.audio-hal vendor.audio-hal-aidl \
               android.hardware.audio.service.qti; do
  _dsp_pid="$(pidof "$_dsp_hn" 2>/dev/null | awk '{print $1}')"
  [ -n "$_dsp_pid" ] && { NOTE "audio HAL process: $_dsp_hn (pid $_dsp_pid)"; break; }
done
# V66 test40: is the attach daemon running at all? The 05.12 field log had the library mapped
# in the HAL, the gain published and no effect anywhere, and nothing in the report said
# whether the process that creates the effect existed. Pid, how it was started, its state
# (S = sleeping as it should, D = blocked in the kernel) and where it waits; the last start
# and follow records.
_att_pids="$(pgrep -f asb_dsp_attach 2>/dev/null | tr '\n' ' ')"
if [ -n "$_att_pids" ]; then
  for _ap in $_att_pids; do
    _ap_cmd="$(tr '\0' ' ' < "/proc/$_ap/cmdline" 2>/dev/null | cut -c1-80)"
    case "$_ap_cmd" in *asb_dsp_attach*) ;; *) continue ;; esac
    _ap_st="$(awk '{print $3}' "/proc/$_ap/stat" 2>/dev/null)"
    _ap_wc="$(cat "/proc/$_ap/wchan" 2>/dev/null | tr -cd '[:alnum:]_' | cut -c1-40)"
    _ap_up="$(awk -v hz="$(getconf CLK_TCK 2>/dev/null || echo 100)" -v u="$(cut -d' ' -f1 /proc/uptime 2>/dev/null)" '{ printf "%d", u - $22 / hz }' "/proc/$_ap/stat" 2>/dev/null)"
    NOTE "attach daemon: running (pid $_ap, state ${_ap_st:-?}, waits in ${_ap_wc:-?}, up ${_ap_up:-?} s): $_ap_cmd"
  done
else
  NOTE "attach daemon: NOT running - nothing creates the effect; the next playback start lets ASB start it (V66 test40)"
  # V66 test37: why it is not running. The dynamic linker's list mode links the binary and
  # exits before any of its code runs, so this starts nothing; a symbol this Android no
  # longer has (Android 17 changed AudioSystem::listAudioPorts) shows up here as
  # "cannot locate symbol", which the launcher's /dev/null output never kept.
  if [ -f /data/adb/asb/asb_dsp_attach ] && [ -x /system/bin/linker64 ]; then
    _att_ld="$(timeout 10 /system/bin/linker64 --list /data/adb/asb/asb_dsp_attach 2>&1 | grep -iE 'cannot|not found|error' | head -n 3 | cut -c1-220)"
    if [ -n "$_att_ld" ]; then
      P "  [FAIL] attacher cannot start on this Android (dynamic linker):"; FAIL=$((FAIL+1))
      printf '%s\n' "$_att_ld" | while IFS= read -r _al; do P "         $_al"; done
    else
      NOTE "  attacher links on this Android (dynamic linker list mode found no missing library or symbol)"
    fi
  fi
fi
grep -E 'action=dsp_attach_started|action=dsp_follow' /data/adb/asb/vendor_mounts.log 2>/dev/null | tail -n 3 \
  | while IFS= read -r _al; do NOTE "  $_al"; done
[ -r "${ASB_DSP_FOLLOW_STATE:-/dev/.asb/dsp_follow}" ] && NOTE "  last follow look: $(tr '\n' ' ' < "${ASB_DSP_FOLLOW_STATE:-/dev/.asb/dsp_follow}")"
# The output pair two restarts did not change (asb_dsp_live_held): starts on it read
# path=failed result=stranded_policy below, and none of them restarts the attacher any more.
if [ -r "${ASB_DSP_FOLLOW_HELD:-/dev/.asb/dsp_follow_held}" ]; then
  _dsp_hl="$(head -n 1 "${ASB_DSP_FOLLOW_HELD:-/dev/.asb/dsp_follow_held}" 2>/dev/null)"
  case "${_dsp_hl##* fails=}" in
    ''|0|1|*[!0-9]*) NOTE "  effect placement: $_dsp_hl - a re-attach left it there once" ;;
    *) NOTE "  effect placement: $_dsp_hl - on this phone Android keeps the effect on the first output, playback on the second is not processed; no more re-attaches for it until the audio service restarts" ;;
  esac
fi
# DSP plan D1: the latency journal, one line per music start (asb_dsp_follow.sh keeps the last
# 20). within = how long the start could go unseen, sig / landed = seconds from the moment it was
# seen to the attacher's signal / to the effect on the music output, path = how it got there.
_dsp_lj="${ASB_DSP_LATENCY_LOG:-/dev/.asb/dsp_latency}"
if [ -s "$_dsp_lj" ]; then
  NOTE "  DSP at music start, last $(wc -l < "$_dsp_lj" | tr -d ' ') (within = start unseen up to, sig/landed = s after it was seen; path ready|signal|android|restart|offload|direct|off|stopped|failed):"
  while IFS= read -r _al; do NOTE "    $_al"; done < "$_dsp_lj"
  _dsp_ljs="$(awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^path=/) c[substr($i, 6)]++ } END { for (k in c) printf "%s=%d ", k, c[k] }' "$_dsp_lj" 2>/dev/null)"
  NOTE "  DSP start paths: ${_dsp_ljs:-none}"
else
  NOTE "  DSP at music start: no start journalled since boot (written at each music start while the DSP is on)"
fi
# DSP plan D3/D4/D6: what the attach daemon heard from the audio service itself, one line it
# rewrites on each event (/dev/.asb/dsp_events): wake = pipe (events and SIGUSR1 end its wait) or
# sleep (old timed looks); port / death = the policy's callbacks on, off (no effect wanted here)
# or missing on this Android; events / deaths = how many; moves = the policy carried the effect
# to another output itself; backoff = 1 while it waits after two minutes of failures.
_dsp_ev="${ASB_DSP_EVENTS_STATE:-/dev/.asb/dsp_events}"
if [ -r "$_dsp_ev" ]; then
  _dsp_evl="$(head -n 1 "$_dsp_ev" 2>/dev/null | tr -cd '[:print:]' | cut -c1-200)"
  NOTE "  attacher events: ${_dsp_evl:-empty}"
  case "$_dsp_evl" in
    *"port=missing"*) NOTE "    no audio-port callback on this Android: the attacher finds a new output at its 30 s look or on ASB's signal, as before" ;;
    *"wake=sleep"*) NOTE "    no wake pipe: timed looks and ASB's signal only" ;;
  esac
  case "$_dsp_evl" in *" backoff=1 "*) NOTE "    backing off now: the effect could not be created for 2 min; the next audio event or settings change retries at once" ;; esac
elif [ -n "$_att_pids" ]; then
  NOTE "  attacher events: no /dev/.asb/dsp_events - attacher built before DSP plan D3 (rebuild it: Build DSP AIDL)"
fi
# DSP plan D5: hardware offload turned off ahead of the music (how=early in the state file; the
# late path, music already on offload, writes no how=).
if grep -qx 'how=early' "${ASB_DSP_OFFLOAD_STATE:-/dev/.asb/dsp_offload}" 2>/dev/null; then
  NOTE "  offload off ahead of the music: the DSP is on for the output in use (audio.offload.disable=$(getprop audio.offload.disable 2>/dev/null), before ASB: $(sed -n 's/^prev=//p' "${ASB_DSP_OFFLOAD_STATE:-/dev/.asb/dsp_offload}" 2>/dev/null | head -n 1)); given back off the selected outputs or with the DSP off"
fi
_dsp_on=0
case "$(cfg dsp_loudness)" in ''|0|off) : ;; *) [ "$(gp persist.asb.dsp.enable)" = "1" ] && _dsp_on=1 ;; esac
_dsp_map=""
[ -n "$_dsp_pid" ] && _dsp_map="$(grep -c asbdsp /proc/$_dsp_pid/maps 2>/dev/null | grep -v '^0$')"
[ -n "${_afd:-}" ] || _afd="$(dumpsys media.audio_flinger 2>/dev/null)"
_dsp_reg="$(grep -m1 -oiE 'ASB Loudness|AsbLoudness|asbdsp' <<EOF
${_afd:-}
EOF
)"
# The effects guard unbinds ASB's effect configs when the audio service keeps restarting.
# Absent attach under a tripped guard is the guard's own result, not a failed install.
_dsp_held=""
if [ -z "$_dsp_reg" ] && [ -f /data/adb/asb/dsp_effects_blocked ]; then
  # Printable characters only, bounded; an empty or unreadable record is named as such.
  _dsp_hrec="$(head -c 200 /data/adb/asb/dsp_effects_blocked 2>/dev/null | tr -cd '[:print:]' | cut -c1-60)"
  _dsp_held="effects safety guard (${_dsp_hrec:-record empty}) - investigate the audio-service restarts before retrying"
fi
if [ "$_dsp_on" = "1" ] && [ "$(gp persist.asb.dsp.route_allowed)" = "0" ] && [ -z "$_dsp_reg" ]; then
  # fix77: off the selected outputs the attach daemon releases the effect, so the stream can
  # use the offload path. Not attached is the intended state here, not a failure.
  NOTE "  DSP released on purpose: route $(gp persist.asb.dsp.route) is not in dsp_outputs=$(gp persist.asb.dsp.outputs) (audio stays on the low-power offload path)"
elif [ "$_dsp_on" = "1" ]; then
  # Present = PASS, absent = FAIL. ("has" mode looked for the literal word "present"
  # inside the value, so a library mapped 3 times and an effect named "ASB Loudness" were
  # both reported as failures.)
  if [ -n "$_dsp_pid" ]; then
    if [ -n "$_dsp_map" ]; then
      V "  library mapped into the audio HAL" "present" "$_dsp_map" present
    elif [ -n "$_dsp_held" ]; then
      HELD "  library mapped into the audio HAL" "$_dsp_held" "DSP effect"
    else
      V "  library mapped into the audio HAL" "present" "absent" eq
    fi
  fi
  # Enabled, configured, and not registered means the sound is NOT being processed - the
  # gain and bass PASS lines above only show what ASB asked for. This used to print N/A,
  # which hid the one result that says the DSP does nothing on this phone.
  if [ -n "$_dsp_reg" ]; then
    V "  effect registered with audioflinger" "present" "$_dsp_reg" present
    # Registered is not processing (fix135): the live instance, its output, and whether
    # AudioFlinger has suspended it because an app enabled an effect of its own there.
    if [ -r "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_dsp_live.sh" ]; then
      . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_dsp_live.sh"
      _dsp_lv="$(asb_dsp_live_state)"
      NOTE "  live effect: $_dsp_lv"
      NOTE "    -> $(asb_dsp_live_explain "$_dsp_lv")"
      # fix139: an AIDL library built before it keeps the format the instance was created
      # with. On an output that is not 48 kHz (hi-res wired, LDAC, a 44.1 kHz Bluetooth
      # link) the bass shelf and voice bands sit off-frequency if the effect moved there.
      case "$_dsp_lv" in
        *rate=48000*|*rate=\?*|found=0*) : ;;
        *rate=*)
          if [ -n "$_dsp_lib" ] && grep -aq 'ASB createEffect' "$_dsp_lib" 2>/dev/null \
             && ! grep -aq 'ASB reconfigure' "$_dsp_lib" 2>/dev/null; then
            NOTE "    -> this output is not 48 kHz and the AIDL library predates fix139: if the effect moved here from another output, bass and voice run tuned for the old rate until the library is rebuilt"
          fi ;;
      esac
      # V66 test35: on the output the music plays on? A global effect stays on the thread it
      # was created on; Bluetooth at 192 kHz opening an output of its own left it on a silent
      # mixer ("+30 dB, no difference on or off"). asb_dsp_follow.sh re-attaches it.
      _dsp_wh="$(asb_dsp_live_where "" "$(getprop persist.asb.dsp.route 2>/dev/null)")"
      NOTE "  effect vs music output: $_dsp_wh"
      case "$_dsp_wh" in
        where=on_music*) NOTE "    -> the effect sits on the output the music plays on" ;;
        where=stranded*) if asb_dsp_live_held "$_dsp_wh" "$(getprop persist.asb.dsp.route 2>/dev/null)"; then P "  [WARN] DSP not on the music output: Android keeps the effect on its own choice of output (deep buffer on most phones) and two re-attaches did not change it - what plays on the other output now (often the primary / fast one: short sounds, games, some apps) is not processed; ASB asks again after the audio service restarts"
          else P "  [WARN] DSP not on the music output: the effect stayed on another output while the music plays elsewhere - nothing is processed; ASB re-attaches it a few seconds after playback starts (last look below)"; fi ;;
        where=offload*) P "  [WARN] music plays on a compress-offload output (decoded in the audio DSP): Android admits no effect there, so nothing is processed; ASB turns offload off for music while the DSP is on - the next track, or pause/play, goes through the DSP (audio.offload.disable=$(getprop audio.offload.disable 2>/dev/null))" ;;
        where=direct*) P "  [WARN] music plays on a direct / bit-perfect / MMAP output: Android lets no effect into it, so the DSP cannot process this stream (a player's Hi-Res at 192 kHz or AAudio); a player rate of Auto / 48 kHz goes through the mixer and the DSP, the Bluetooth codec still carries 192 kHz" ;;
        where=idle*) NOTE "    -> nothing plays on this route now - start music and run asbdiag again to check" ;;
      esac
      NOTE "  output threads (name, type, rate, standby, devices, ASB instances):"
      asb_dsp_live_threads | while IFS= read -r _dl; do NOTE "    $_dl"; done
      # V66 test37: which ports audio policy may route to Bluetooth A2DP (a mixer the DSP can
      # sit on, a DIRECT port a player's Hi-Res mode takes) and the rates each allows - the
      # facts a 192 kHz mixer for DSP + hi-res needs.
      NOTE "  A2DP output ports in audio policy (module, port, flags, formats, rates):"
      asb_dsp_live_a2dp_ports | while IFS= read -r _dl; do NOTE "    $_dl"; done
      asb_dsp_live_a2dp_xml | while IFS= read -r _dl; do NOTE "    xml $_dl"; done
      # What the effect itself reports from inside the audio HAL: the device it was told it
      # drives, whether the output filter lets it process, and input vs output peak.
      logcat -d -t 6000 2>/dev/null | grep -E 'ASB (process|device|configure|reconfigure):' | tail -n 4 \
        | while IFS= read -r _dl; do NOTE "    effect: $(printf '%s' "$_dl" | sed 's/.*\(ASB [a-z]*:\)/\1/' | cut -c1-330)"; done
      [ -r "${ASB_DSP_OFFLOAD_STATE:-/dev/.asb/dsp_offload}" ] && NOTE "  offload off for the DSP: audio.offload.disable=$(getprop audio.offload.disable 2>/dev/null) (before ASB: $(sed -n 's/^prev=//p' "${ASB_DSP_OFFLOAD_STATE:-/dev/.asb/dsp_offload}" 2>/dev/null | head -n 1))"
      _ns_log dsp_follow
    fi
  elif [ -n "$_dsp_held" ]; then
    HELD "  effect registered with audioflinger" "$_dsp_held" "DSP effect"
  else
    V "  effect registered with audioflinger" "present" "absent" eq
  fi
  if [ -z "$_dsp_reg" ]; then
    NOTE "  DSP is enabled but no ASB effect is attached: what you hear is stock audio"
    if [ -f /data/adb/asb/dsp_effects_blocked ]; then
      NOTE "  installed ABI: $(cat /data/adb/modules/AutoSystemBoost/dsp_abi_installed 2>/dev/null) - guard is active; do not retry registration until the restart cause is investigated"
    else
      NOTE "  installed ABI: $(cat /data/adb/modules/AutoSystemBoost/dsp_abi_installed 2>/dev/null) - compare legacy/aidl compatibility before changing the ABI"
    fi
    # Which of the three ways it can fail: no config the HAL reads lists the library, the
    # file is not visible / labelled for the HAL, or the HAL tried and refused it (dlopen,
    # symbol, version). A field report on an OnePlus 12 had only "absent" twice and nothing
    # to act on.
    for _dcfg in /odm/etc/audio_effects_config.xml /vendor/odm/etc/audio_effects_config.xml \
                 /vendor/etc/audio_effects_config.xml /vendor/etc/audio/sku_*/audio_effects_config.xml \
                 /odm/etc/audio_effects.xml /vendor/odm/etc/audio_effects.xml \
                 /vendor/etc/audio/sku_*/audio_effects.xml \
                 /vendor/etc/audio_effects.xml /system/etc/audio_effects.xml; do
      [ -f "$_dcfg" ] || continue
      if grep -q 'asb' "$_dcfg" 2>/dev/null; then NOTE "  effects config lists ASB: $_dcfg"
      else NOTE "  effects config WITHOUT ASB: $_dcfg"; fi
    done
    # The file the HAL loads is the FIRST hit in AOSP's order, per name (audio_effects.xml
    # for a HIDL HAL, audio_effects_config.xml for AIDL). Name it, so "registered in three
    # files" cannot hide that the one being read is the fourth.
    _dsku="$(gp ro.boot.product.vendor.sku)"
    for _dn in audio_effects.xml audio_effects_config.xml; do
      _dwin=""
      for _dd in ${_dsku:+/odm/etc/audio/sku_$_dsku /vendor/etc/audio/sku_$_dsku} /odm/etc /vendor/etc /system/etc; do
        [ -f "$_dd/$_dn" ] && { _dwin="$_dd/$_dn"; break; }
      done
      [ -n "$_dwin" ] || continue
      if grep -q 'asbdsp' "$_dwin" 2>/dev/null; then NOTE "  first $_dn in lookup order (candidate): $_dwin - lists ASB"
      else NOTE "  first $_dn in lookup order (candidate): $_dwin - does NOT list ASB"; fi
    done
    # The /odm copy is read before /vendor/etc (fix146). Before fix146 an install over a
    # running module dropped its runtime bind on non-reference phones (PLQ110: "effects
    # config WITHOUT ASB: /odm/etc/audio_effects_config.xml" next to /vendor copies that
    # listed it) - say which of the two it is: never queued, or queued and not live.
    for _dodm in /odm/etc/audio_effects_config.xml /odm/etc/audio_effects.xml; do
      [ -f "$_dodm" ] || continue
      grep -qE 'asbdsp|asb_loudness' "$_dodm" 2>/dev/null && continue
      if [ -f /data/adb/asb/dsp_effects_blocked ]; then
        NOTE "  $_dodm: ASB effects registration is blocked by the audio crash fuse"
      elif grep -q "^$_dodm|" /data/adb/asb/odm_bind_manifest.txt 2>/dev/null; then
        NOTE "  $_dodm: a runtime bind is queued, but the live file is stock - the bind did not take this boot (odm_bind lines in vendor_mounts.log)"
      else
        NOTE "  $_dodm: no ASB entry and no runtime bind queued - the last install did not queue this file; install the module again and reboot"
      fi
    done
    if [ -f /data/adb/asb/vendor_overlay_blocked ]; then
      NOTE "  global vendor overlay safety block is active; do not clear it without finding its cause"
      if [ -s /data/adb/asb/overlay_guard.state ]; then
        sed -n '1,8p' /data/adb/asb/overlay_guard.state | while IFS= read -r _gs; do P "    $_gs"; done
      fi
    fi
    if [ -f /data/adb/asb/dsp_effects_blocked ]; then
      NOTE "  effects safety guard TRIPPED ($(cat /data/adb/asb/dsp_effects_blocked 2>/dev/null)): repeated audio-service PID changes were observed while effects were registered; the cause is not established"
      NOTE "  DSP remains disabled to protect audio. Preserve this report and investigate before retrying."
      if [ -s /data/adb/asb/dsp_guard_evidence.txt ]; then
        NOTE "  saved crash-buffer evidence from the guard (may be incomplete):"
        head -n 80 /data/adb/asb/dsp_guard_evidence.txt | while IFS= read -r _ev; do P "    $_ev"; done
      else
        NOTE "  saved crash-buffer evidence: unavailable (older guard event or no matching crash-buffer lines)"
      fi
    fi
    grep -s 'action=effects_guard' /data/adb/asb/vendor_mounts.log | tail -n 3 | while IFS= read -r _dl; do P "    $_dl"; done
    for _dlib in /vendor/lib64/soundfx/libz_asbdsp.so /vendor/lib/soundfx/libz_asbdsp.so; do
      [ -f "$_dlib" ] && NOTE "  $(ls -Z "$_dlib" 2>/dev/null | awk '{print $1}')  $_dlib"
    done
    logcat -d -t 4000 2>/dev/null | grep -iE 'asbdsp|asb_loudness|EffectsFactory.*(fail|error|cannot|could not)|loadLibrary|dlopen.*soundfx' \
      | tail -n 8 | while IFS= read -r _dl; do P "    log: $(printf '%s' "$_dl" | cut -c1-200)"; done
    # What the HAL logged about the library a minute after boot (fix145) - the log above has
    # usually rotated past the HAL's start by the time anyone runs this.
    if [ -s /data/adb/asb/dsp_load_check.txt ]; then
      NOTE "  at boot (saved a minute in):"
      head -n 13 /data/adb/asb/dsp_load_check.txt | while IFS= read -r _dl; do P "    $_dl"; done
    fi
    # The attach daemon's own account, when debug keeps its log (create failed: set=-19 ...).
    [ -s /data/adb/asb/dsp_attach.log ] && tail -n 3 /data/adb/asb/dsp_attach.log | while IFS= read -r _dl; do P "    attach: $_dl"; done
  fi
else
  OFF "DSP effect registration - the DSP engine is off" "dsp"
fi

# =====================================================================
SEC "2. BLUETOOTH"
# Automatic link-drop mitigation, when it engaged.
#
# Shown because the phone quietly changed a Wi-Fi setting on the user's behalf, and that
# should never be invisible - even when it is the right call.
if [ -f "${ASB_CONFIG_STATE:-/data/adb/asb}/bt_link_auto" ]; then
  NOTE "repeated audio-link drops were detected - Wi-Fi scanning is throttled to keep the link"
  _btl="${ASB_CONFIG_STATE:-/data/adb/asb}/bt_link_watch.log"
  [ -s "$_btl" ] && tail -2 "$_btl" 2>/dev/null | while IFS= read -r _l; do P "    $_l"; done
fi
_btmode="$(cfg bt_absvol_mode)"
NOTE "bt_absvol_mode toggle = ${_btmode:-auto}"
P "  live bluetooth props:"
for _p in persist.bluetooth.disableabsvol persist.bluetooth.leaudio.enabled \
          persist.bluetooth.spatial_audio_support persist.bluetooth.enablenewavrcp \
          persist.bluetooth.a2dp_offload.cap; do
  P "    $_p = $(gp $_p)"
done
# global absolute-volume setting
_absvol="$(settings get global bluetooth_disable_absolute_volume 2>/dev/null)"
NOTE "settings global bluetooth_disable_absolute_volume = ${_absvol:-<unset>}"
case "${_btmode:-auto}" in
  # The WebUI's values are stock|disabled (fix145): only the legacy on/off were checked, so
  # every current install printed "auto - no forced expectation" whatever the setting was.
  disabled|on) V "BT absolute volume disabled (phone drives the gain)" "1" "$_absvol" eq ;;
  off)         V "BT absolute volume kept (mode=off)" "0" "$_absvol" eq ;;
  stock)       NOTE "BT absolute volume as the system has it - headset and phone share one scale" ;;
  *)           NOTE "BT mode auto — no forced expectation" ;;
esac
# What Android itself does to the level on headphones and Bluetooth (fix145). A CPH2691 user
# reported Bluetooth playback much quieter - the maximum barely audible, on two headsets and a
# car - and nothing here showed whether Android was holding the stream down. The safe media
# volume state, sound dose (CSD) and absolute volume lines of the audio service, as printed.
[ -n "${_ap:-}" ] || _ap="$(dumpsys audio 2>/dev/null)"
_vlim="$(grep -iE 'safe_?media|safemedia|csd|sound_?dose|absolute_?vol|absvol' <<EOF | sed 's/^[[:space:]]*//' | cut -c1-170 | head -12
${_ap:-}
EOF
)"
if [ -n "$_vlim" ]; then
  P "  volume limits Android applies (safe media volume, sound dose, absolute volume):"
  printf '%s\n' "$_vlim" | while IFS= read -r _vl; do P "    $_vl"; done
  if [ "$(cfg audio_remove_volume_limit)" = 1 ]; then
    _smb="$(getprop audio.safemedia.bypass 2>/dev/null)"
    NOTE "audio.safemedia.bypass = ${_smb:-<unset>} (set before Android starts while audio_remove_volume_limit=1)"
    if printf '%s\n' "$_vlim" | grep -qiE 'SAFE_MEDIA_VOLUME_ACTIVE|SafeMediaVolumeState[=: ]+3'; then
      if [ "$_smb" = true ]; then
        NOTE "audio_remove_volume_limit=1 and the bypass is set, yet Android reports the safe media volume ACTIVE: this ROM keeps its own limiter - headphone/Bluetooth volume can still be capped below the slider"
      else
        NOTE "audio_remove_volume_limit=1, but Android reports the safe media volume ACTIVE and the bypass is not set: reboot once after turning the switch on - Android decides the limiter at boot"
      fi
    fi
  fi
else
  NOTE "volume limits: the audio service printed no safe-volume / sound-dose / absolute-volume lines on this build"
fi
# The codec on the active A2DP link (fix178). A CPH2769 user's multipoint headphones dropped
# three or four times in an afternoon on LHDC 48 kHz / 24-bit, and the report did not say which
# codec ran. A high-bitrate codec needs the most airtime, which a second link to a laptop
# shares - when drops come with the other device nearby, AAC or a lower quality is the test.
_btc="$(dumpsys bluetooth_manager 2>/dev/null | awk '/A2dpStateMachine for .*\(Active\)/ { a = 1 }
  a && /mCodecConfig:/ {
    n = $0; sub(/.*codecName:/, "", n); sub(/,.*/, "", n)
    r = $0; sub(/.*mSampleRate:[^(]*\(/, "", r); sub(/\).*/, "", r)
    b = $0; sub(/.*mBitsPerSample:[^(]*\(/, "", b); sub(/\).*/, "", b)
    print n " " r " Hz / " b "-bit"; exit }')"
if [ -n "$_btc" ]; then
  NOTE "active A2DP codec: $_btc"
  case "$_btc" in
    LHDC*|LDAC*|aptX\ Adaptive*|aptX\ HD*)
      NOTE "a high-bitrate codec: if a dual-connection (multipoint) headset drops while its other device is near, try AAC or a lower quality in the headset's settings" ;;
  esac
fi
# V66 test35: the final stage of the 192 kHz question. The codec preference reads back from the
# Bluetooth stack; what the audio side actually runs is elsewhere: the audio HAL's Bluetooth
# session (logged by the HAL on stream start, where the ROM logs it) and the audioflinger thread
# that feeds the Bluetooth output. Read-only; no addresses, no package names.
if [ -n "$_btc" ]; then
  _bthal="$( (timeout 5 logcat -d -b main -b system 2>/dev/null || logcat -d -b main -b system 2>/dev/null) \
    | grep -iE 'BTAudio|BluetoothAudio|a2dp_encoding|A2dpSoftware|bluetooth_audio' \
    | grep -ioE '(sample_?rate(_?hz)?|sampleRateHz)[:= ]+[0-9]{4,6}' | tail -n 3 | tr '\n' ' ')"
  NOTE "audio HAL Bluetooth session (last stream starts in logcat): ${_bthal:-not logged by this ROM, or no stream start since the log rotated}"
  [ -n "${_afd:-}" ] || _afd="$(dumpsys media.audio_flinger 2>/dev/null)"
  _btaf="$(awk '
    /^Output thread / { t = $3; sr = ""; out = "" }
    /Sample rate: *[0-9]+/ && t != "" { v = $0; sub(/.*Sample rate: */, "", v); sub(/[^0-9].*/, "", v); sr = v }
    /Output devices?:/ && t != "" { if ($0 ~ /BLUETOOTH_A2DP|BLUETOOTH_BLE|bt_a2dp/) out = 1 }
    /Standby:/ && t != "" && out == 1 && sr != "" { print t " " sr " Hz"; t = ""; out = "" }' <<EOF | head -n 3 | tr '\n' ';'
${_afd:-}
EOF
)"
  NOTE "audioflinger thread for the Bluetooth output: ${_btaf:-none reported (offload path, or nothing playing)}"
fi
if [ -f "$MODDIR/runtime/asb_bt_codec.sh" ] && { [ "$(cfg bt_ldac_quality)" != auto ] || [ "$(cfg bt_ldac_rate)" != auto ]; } \
   && [ -n "$(cfg bt_ldac_quality)$(cfg bt_ldac_rate)" ]; then
  P "  LDAC/sample-rate helper (bt_ldac_quality=$(cfg bt_ldac_quality) bt_ldac_rate=$(cfg bt_ldac_rate)):"
  _bts="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_bt_codec.sh" status probe 2>/dev/null | head -n 90)"
  printf '%s\n' "$_bts" | while IFS= read -r _bl; do [ -n "$_bl" ] && P "    $_bl"; done
  # V66 test31: a running helper and a held codec preference are two different checks.
  V "codec helper process is running (not proof the preference is held)" 1 "$(printf '%s\n' "$_bts" | sed -n 's/^watch=//p' | head -n 1)" eq
  _bto="$(printf '%s\n' "$_bts" | sed -n 's/^live_outcome=//p' | head -n 1)"
  _btg="$(printf '%s\n' "$_bts" | sed -n 's/^live_grade=//p' | head -n 1)"
  _btax="quality $(printf '%s\n' "$_bts" | sed -n 's/^live_q_verdict=//p' | head -n 1) (candidate $(printf '%s\n' "$_bts" | sed -n 's/^live_q_candidate=//p' | head -n 1), read back $(printf '%s\n' "$_bts" | sed -n 's/^live_q_readback=//p' | head -n 1)) / rate $(printf '%s\n' "$_bts" | sed -n 's/^live_r_verdict=//p' | head -n 1) (candidate $(printf '%s\n' "$_bts" | sed -n 's/^live_r_candidate=//p' | head -n 1), read back $(printf '%s\n' "$_bts" | sed -n 's/^live_r_readback=//p' | head -n 1))"
  # The aggregate grade decides (full / partial / failed); an older helper without it falls
  # back to the outcome, where a lower or kept-current result is never a full PASS.
  [ -n "$_btg" ] || case "$_bto" in
    applied|retained|already_active|reapplied) _btg=full ;; applied_lower|retained_lower) _btg=partial ;;
    not_kept|conflict|refused) _btg=failed ;; '') _btg='' ;; *) _btg=skipped ;; esac
  case "$_btg" in
    full) V "codec preference read back as the best candidate on every requested axis (nominal Bluetooth codec pair; final A2DP stage separate)" full full eq ;;
    partial) DEG "codec preference held only in part (${_bto}): $_btax" full "partial" bt_codec ;;
    failed) V "codec preference read back as targeted: $_btax" full "$_bto" eq ;;
    *) V "codec preference read back (${_bto:-no attempt yet}, grade ${_btg:-none}: not a verdict)" full "" has ;;
  esac
  # V66 test30r: the pairs as facts (quality and rate go to the stack as one config): the
  # best candidate, what did not hold, what a fallback left untried. Information, not a verdict.
  _btpb="$(printf '%s\n' "$_bts" | sed -n 's/^live_pair_best=//p' | head -n 1)"
  [ -z "$_btpb" ] || echo "  [INFO] codec pairs (quality@rate): best $_btpb, kept $(printf '%s\n' "$_bts" | sed -n 's/^live_pair_final=//p' | head -n 1), did not hold $(printf '%s\n' "$_bts" | sed -n 's/^live_pairs_failed=//p' | head -n 1), not tried $(printf '%s\n' "$_bts" | sed -n 's/^live_pairs_untested=//p' | head -n 1), fallback $(printf '%s\n' "$_bts" | sed -n 's/^live_fallback_policy=//p' | head -n 1), supported pairs $(printf '%s\n' "$_bts" | sed -n 's/^live_joint_caps=//p' | head -n 1)"
  # V66 test31: the nominal codec pair, the final A2DP stage and the helper's schedule are three
  # facts. Since test38 the final rate is the audio framework's A2DP device rate (what a player shows).
  _btk() { printf '%s\n' "$_bts" | sed -n "s/^live_$1=//p" | head -n 1; }
  if [ -n "$(_btk result_scope)" ]; then
    echo "  [INFO] codec result scope: $(_btk result_scope); nominal rate $(_btk nominal_codec_rate); final A2DP rate $(_btk final_a2dp_rate) (evidence $(_btk final_a2dp_evidence)); activation during playback $(_btk activated_during_playback); rearm $(_btk rearm_state) x$(_btk rearm_count)"
    # Field 03.12 (OnePlus 15, LHDC V5): Android's A2DP output stays at 48 kHz with A2DP offload on
    # and off while the link carries 192 kHz. A lower output rate is a fact, not a fault.
    if [ "$(_btk final_a2dp_match)" = 0 ]; then
      echo "  [INFO] codec: Android's audio output to the headset is $(_btk final_a2dp_rate) Hz, the Bluetooth codec carries $(_btk nominal_codec_rate) Hz (a player shows both, the codec rate last)"
    fi
    # Field 03.12 (test43): a player learns the codec from the stack's broadcast while it runs; one
    # started after the last codec change is told the current status again (no codec write).
    if [ -n "$(_btk announce_state)" ]; then
      echo "  [INFO] codec told to players: $(_btk announce_count) time(s) in this connection, last $(_btk announce_state) (at playback start and for a new player; no codec write; output re-opens after it $(_btk announce_output_reopens))"
    fi
    echo "  [INFO] codec helper schedule: $(_btk schedule_mode), next $(_btk next_callback_reason), recurring tick $(_btk recurring_tick_scheduled); events: registration $(_btk event_registration), audio device callback $(_btk audio_device_callback), playback callback $(_btk playback_callback), last $(_btk last_event_action), evaluations by $(_btk last_eval_trigger); fallback $(_btk fallback_count)/6"
  fi
  # V66 test32: link guard. A drop of the link that held the top quality turns Maximum adaptive
  # (LDAC/LHDC ABR) for this watcher; q_encoding=index is a ROM that reports LDAC quality as 0-3.
  if [ -n "$(_btk link_guard)" ]; then
    echo "  [INFO] codec link: drops while at the top quality $(_btk link_drops), guard $(_btk link_guard), LDAC quality encoding $(_btk q_encoding)"
    [ "$(_btk link_guard)" = adaptive ] && echo "  [INFO]   Maximum switched to adaptive quality after a link drop (990 kbps held no margin on this link); a new choice in the WebUI or a reboot tries 990 again"
    # test33: the Bluetooth process itself restarted under the helper (field: EH11 at 990 kbps).
    case "$(_btk stack_restarts)" in ''|0) : ;; *)
      echo "  [WARN] codec link: the Bluetooth stack restarted $(_btk stack_restarts)x while the helper ran - a stack/HAL fault of this ROM; ASB cannot repair it, only avoid 990 kbps after it (Maximum goes adaptive)" ;; esac
  fi
fi
_rs_c="$(cfg audio_resampler)"
_rs_live="$(gp ro.audio.resampler.psd.stopband)/$(gp ro.audio.resampler.psd.halflength)"
[ "$_rs_live" = "/" ] && _rs_live=""
case "$_rs_c" in
  high|max)
    _rs_w="140/160"; [ "$_rs_c" = max ] && _rs_w="179/320"
    if [ "$_rs_live" = "$_rs_w" ]; then
      V "resampler $_rs_c (ro.audio.resampler.psd stopband/halflength, from $(gp ro.audio.resampler.psd.enable_at_samplerate) Hz)" "$_rs_w" "$_rs_live" eq
    else
      NIE "audio_resampler=$_rs_c is not live yet (stopband/halflength ${_rs_live:-<ROM default>}): it is set before Android starts - reboot once after changing it" "audio_resampler (reboot)"
    fi ;;
  *) OFF "resampler quality - audio_resampler=stock, stopband/halflength ${_rs_live:-<ROM default>}" "audio_resampler" ;;
esac
_mv_c="$(cfg media_vol_steps)"
case "$_mv_c" in ''|*[!0-9]*) _mv_c=stock ;; *) [ "$_mv_c" -ge 16 ] && [ "$_mv_c" -le 100 ] || _mv_c=stock ;; esac
[ -n "${_ap:-}" ] || _ap="$(dumpsys audio 2>/dev/null)"
_mv_live="$(awk '/^[[:space:]]*- STREAM_MUSIC[: ]/{f=1;next} f&&/^[[:space:]]*- STREAM_/{exit} f&&$1=="Max:"{print $2; exit}' <<EOF
${_ap:-}
EOF
)"
# Owner 12.12 (Android 17): the audio dump gave no STREAM_MUSIC Max and the line claimed "not live
# yet, reboot" on a phone that had rebooted. media_session reports the range itself.
case "$_mv_live" in ''|*[!0-9]*) _mv_live="$(timeout 5 cmd media_session volume --stream 3 --get 2>/dev/null | sed -n 's/.*in range \[[0-9]*\.\.\([0-9][0-9]*\)\].*/\1/p' | head -n 1)" ;; esac
# Owner 12.12 (OnePlus 15, Android 17): 30 set, 300 live in 14 reports - OxygenOS keeps ten fine
# steps per slider step, so ten times the setting is the setting in force, not an ignored one.
[ "$_mv_c" != stock ] && [ "$_mv_live" = "$((_mv_c * 10))" ] && { NOTE "media_vol_steps=$_mv_c: Android counts $_mv_live fine steps, ten per slider step (OnePlus fine volume) - the slider has $_mv_c"; _mv_live="$_mv_c"; }
case "$_mv_c" in
  stock) OFF "media volume steps - media_vol_steps=stock, Android uses ${_mv_live:-?} steps" "media_vol_steps" ;;
  *)
    if [ "$_mv_live" = "$_mv_c" ]; then
      V "media volume steps (STREAM_MUSIC Max)" "$_mv_c" "$_mv_live" eq
    elif [ -n "$_mv_live" ] && [ "$(gp ro.config.media_vol_steps)" = "$_mv_c" ]; then
      NIE "ro.config.media_vol_steps=$_mv_c is set, yet the audio service uses $_mv_live steps: this ROM sets its own media volume scale and ignores the property" "media_vol_steps (ignored by this ROM)"
    elif [ -z "$_mv_live" ]; then
      NOTE "media_vol_steps=$_mv_c is set; this Android shows neither the audio dump's STREAM_MUSIC Max nor a media_session range, so the live step count cannot be read - count the steps on the volume slider"
    else
      NIE "media_vol_steps=$_mv_c is not live yet (Android uses $_mv_live steps): it is read when Android starts - reboot once" "media_vol_steps (reboot)"
    fi ;;
esac

# =====================================================================
SEC "3. GPS / LOCATION"
_gfound=0
for GP in /vendor/etc/gps.conf /odm/etc/gps.conf /vendor/odm/etc/gps.conf /system/etc/gps.conf; do
  [ -f "$GP" ] || continue
  _gfound=1
  _cap=$(grep -E '^CAPABILITIES=' "$GP" 2>/dev/null | head -1 | tr -d ' \r')
  _ntp=$(grep -E '^(NTP_SERVER|XTRA_SERVER_1)=' "$GP" 2>/dev/null | head -1 | tr -d ' \r')
  P "  file: $GP"
  # CAPABILITIES is a hardware capability bitmask that legitimately differs per SoC (OP15
  # canoe=0x3F, OP12 pineapple=0x17).
  # It must NOT be forced to a fixed value — doing so could advertise GNSS features the chip
  # lacks.
  [ -n "$_cap" ] && NOTE "GNSS $_cap (device-native bitmask; not forced)"
  [ -n "$_ntp" ] && NOTE "NTP/XTRA: $_ntp"
done
[ "$_gfound" = 0 ] && { NA=$((NA+1)); P "  [N/A ] no gps.conf found in live system"; }

# =====================================================================
# Plan 4 stage 1 (owner 04.12): the symptoms behind three candidate Infirmary fixes, read-only,
# so field logs show who has which before anything is changed. No identifiers: Doze classes,
# 2G allowance per inserted slot, IMS yes/no, XTRA CA path and the TTFF numbers only.
SEC "3a. DEVICE SYMPTOMS  (push delivery, calls without 3G, GPS fix - diagnosis only)"
_ip="$(sh "$MODDIR/runtime/asb_infirmary_probe.sh" show 2>/dev/null)"
_iv() { printf '%s\n' "$_ip" | sed -n "s/^$1=//p" | head -n 1; }
if [ -z "$_ip" ]; then
  NA=$((NA+1)); P "  [N/A ] probe did not run"
else
  NOTE "ROM: $(_iv rom_version) | region $(_iv rom_region)"
  P "  push (FCM): GMS Doze $(_iv push_gms_idle) | GSF $(_iv push_gsf_idle) | Play Store $(_iv push_vending_idle) | GMS bucket $(_iv push_gms_bucket) | FCMFix $(_iv push_fcmfix)"
  case "$(_iv push_symptom)" in
    yes) NOTE "  push symptom: Google Play services are not fully Doze-exempt - pushes can arrive late while the screen is off" ;;
    no) P "  push symptom: none (GMS is Doze-exempt)" ;;
    *) P "  push symptom: unknown (Doze allowlist not readable)" ;;
  esac
  _gto="$(sed -n 's/^outcome=//p' /data/adb/asb/gms_trim.state 2>/dev/null | head -n 1)"
  _gtl="$(gms_trim_text "$(cfg gms_trim 2>/dev/null)" "$_gto")" && NOTE "  $_gtl"
  _slots="$(printf '%s\n' "$_ip" | sed -n 's/^calls_slot\([0-9]*\)_2g=/slot \1: /p' | tr '\n' ' ')"
  P "  calls: 2G ${_slots:-$(_iv calls_2g)}| IMS $(_iv calls_ims)"
  case "$(_iv calls_symptom)" in
    yes) NOTE "  calls symptom: 2G blocked and IMS (VoLTE) not registered - on a network without 3G a call cannot fall back" ;;
    watch) P "  calls symptom: 2G blocked, IMS registered now - fine while VoLTE holds" ;;
    no) P "  calls symptom: none" ;;
    *) P "  calls symptom: unknown" ;;
  esac
  if [ -f "$MODDIR/runtime/asb_calls_2g.sh" ]; then
    _c2="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_calls_2g.sh" status 2>/dev/null | tr '\n' ' ')"
    P "  calls fix (net_calls_2g=$(cfg net_calls_2g)): ${_c2:-no answer}"
    [ -s /data/adb/asb/calls_2g.log ] && P "  calls fix last: $(tail -n 1 /data/adb/asb/calls_2g.log 2>/dev/null)"
  fi
  _ca="$(_iv gnss_xtra_ca_path)"
  P "  GPS: XTRA CA $_ca$( [ "$_ca" != unset ] && printf ' (exists %s%s)' "$(_iv gnss_xtra_ca_exists)" "$( [ "$(_iv gnss_xtra_ca_exists)" = yes ] && printf ', %s certs' "$(_iv gnss_xtra_ca_certs)")") | PSDS/XTRA servers $(_iv gnss_psds_servers) | TTFF mean $(_iv gnss_ttff_mean_s) s over $(_iv gnss_ttff_samples) fixes"
  case "$(_iv gnss_symptom)" in
    yes) NOTE "  GPS symptom: XTRA_CA_PATH points to a missing directory - assistance data may not download (slow first fix)" ;;
    slow) NOTE "  GPS symptom: mean time to first fix over 30 s" ;;
    no) P "  GPS symptom: none" ;;
    *) P "  GPS symptom: unknown (no TTFF statistics yet)" ;;
  esac
  if [ -f "$MODDIR/runtime/asb_gnss_xtra.sh" ]; then
    _gx="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_gnss_xtra.sh" status 2>/dev/null | grep -E '^(state|offer|ca_new|a_mean|now_mean)=' | tr '
' ' ')"
    P "  GPS XTRA experiment: ${_gx:-no answer}"
    [ -s /data/adb/asb/gnss_xtra/log ] && P "  GPS XTRA last: $(tail -n 1 /data/adb/asb/gnss_xtra/log 2>/dev/null)$([ "$(stat -c %Y /data/adb/asb/gnss_xtra/log 2>/dev/null || echo 0)" -ge 1000000000 ] || echo ' (stamped before the clock was set)')"
  fi
  if [ -f "$MODDIR/runtime/asb_aa_wifi.sh" ]; then
    _aa="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_aa_wifi.sh" status 2>/dev/null | grep -E '^(installed|on|car|active|throttle|watch)=' | tr '\n' ' ')"
    P "  Android Auto Wi-Fi (L4): ${_aa:-no answer}"
    [ -s /data/adb/asb/aa_wifi/log ] && P "  Android Auto Wi-Fi last: $(tail -n 1 /data/adb/asb/aa_wifi/log 2>/dev/null)"
  fi
  if [ -f "$MODDIR/runtime/asb_cn_gms.sh" ]; then
    _cg="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_cn_gms.sh" status 2>/dev/null | grep -E '^(rom_cn|feature|state|offer)=' | tr '\n' ' ')"
    P "  Google features on CN ROM (L6): ${_cg:-no answer}"
    [ -s /data/adb/asb/cn_gms/log ] && P "  Google features last: $(tail -n 1 /data/adb/asb/cn_gms/log 2>/dev/null)"
  fi
  # L8: Wi-Fi 7 MLO. Only the shell command names and the mode word - never a network name or address.
  _mlo="$(cmd wifi help 2>/dev/null | grep -oiE '^[[:space:]]*[a-z][a-z0-9-]*mlo[a-z0-9-]*' | tr -d ' \t' | sort -u | tr '\n' ' ')"
  P "  Wi-Fi 7 MLO (L8): shell commands: ${_mlo:-none}"
  case " $_mlo " in *" get-mlo-mode "*)
    P "  Wi-Fi 7 MLO mode: $(cmd wifi get-mlo-mode 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_ =:-' | cut -c1-60)" ;;
  esac
fi

# =====================================================================
SEC "4. WI-FI"
_wfound=0
for WF in /vendor/etc/wifi/*/WCNSS_qcom_cfg.ini /vendor/etc/wifi/WCNSS_qcom_cfg.ini /odm/etc/wifi/*/WCNSS_qcom_cfg.ini; do
  [ -f "$WF" ] || continue
  _wfound=1
  P "  file: $WF"
  _pmd=$(grep -E '^gRuntimePMDelay=' "$WF" 2>/dev/null | head -1 | cut -d= -f2 | tr -d ' \r')
  # Note when the live file is stock because the overlay never mounted.
  #
  # asbdiag reads the live /vendor file. With no overlay mounted that file is stock and
  # every Wi-Fi check reports FAIL although the module wrote its copy correctly - the
  # same confusion the camera checks had before they learned to name the mount problem.
  # The checks below still run; this line says which kind of failure they are.
  _wf_mod="${MODDIR}${WF}"
  # Say WHY the live file is stock. With VENDOR_OVERLAY=0 the module never mounts
  # $MODDIR/vendor at all - KernelSU binds only $MODDIR/system by itself - so "did not
  # mount" read as a mount failure when it is a feature switched off by design.
  _wf_vov="$(grep -E '^[[:space:]]*VENDOR_OVERLAY=' "$MODDIR/features.conf" 2>/dev/null \
            | head -1 | sed 's/.*=//' | tr -d ' \r' | cut -d'#' -f1)"
  if [ -f "$_wf_mod" ] && grep -qE '^gActiveMaxChannelTime=40' "$_wf_mod" 2>/dev/null &&
     ! grep -qE '^gActiveMaxChannelTime=40' "$WF" 2>/dev/null; then
    if [ "${_wf_vov:-0}" != "1" ]; then
      NOTE "  module copy has the tweak; $WF stays stock because VENDOR_OVERLAY=0"
    else
      NOTE "  module copy has the tweak but $WF is stock - the overlay did not mount"
    fi
  fi
  _amc=$(grep -E '^gActiveMaxChannelTime=' "$WF" 2>/dev/null | head -1 | cut -d= -f2 | tr -d ' \r')
  _bbw=$(grep -E '^gBusBandwidthVeryHighThreshold=' "$WF" 2>/dev/null | head -1 | cut -d= -f2 | tr -d ' \r')
  # Device-safe clamp semantics: the patch only LOWERS these toward a ceiling and never raises
  # a device that already ships a better (lower) value.
  # With the overlay off these read the vendor's own file, so a PASS or FAIL here would
  # grade the ROM, not ASB: two passed only because stock already sat under the ceiling,
  # the third failed only because stock is 60. Report the values, count nothing.
  if [ "${_wf_vov:-0}" != "1" ]; then
    NOTE "  WCNSS live values (vendor, overlay off): gRuntimePMDelay=${_pmd:-?} gActiveMaxChannelTime=${_amc:-?} gBusBandwidthVeryHighThreshold=${_bbw:-?}"
  else
  [ -n "$_pmd" ] && V "  gRuntimePMDelay<=2000 (lower=quicker idle)" "2000" "$_pmd" le
  [ -n "$_amc" ] && V "  gActiveMaxChannelTime<=40 (lower=shorter dwell)" "40" "$_amc" le
  [ -n "$_bbw" ] && V "  gBusBandwidthVeryHighThreshold<=12000" "12000" "$_bbw" le
  fi
done
[ "$_wfound" = 0 ] && { NA=$((NA+1)); P "  [N/A ] no WCNSS_qcom_cfg.ini found"; }
# supplicant safety
SUP="$(firstf '/vendor/etc/wifi/wpa_supplicant_overlay.conf' '/odm/etc/wifi/wpa_supplicant_overlay.conf')"
[ -n "$SUP" ] && V "supplicant keeps p2p_disabled=1 (Wi-Fi-safe)" "1" "$(grep -c 'p2p_disabled=1' "$SUP" 2>/dev/null)" ge
# The connected link: band, signal, speed - not its name (fix178). The line took the first
# "SSID" anywhere in the dump and printed a state-machine row ("rec[5]: time=... processed=
# DefaultState") in every report from every phone so far. The band is what matters next to
# Bluetooth: 2.4 GHz Wi-Fi and a headset share the same air.
_wfl="$({ cmd wifi status 2>/dev/null; dumpsys wifi 2>/dev/null; } | awk '
  function fld(re,   v) { if (!match($0, re)) return ""; v = substr($0, RSTART, RLENGTH); sub(/^[^:]*: */, "", v); return v }
  /Frequency: *[0-9]+/ && /RSSI: *-?[0-9]+/ {
    f = fld("Frequency: *[0-9]+"); r = fld("RSSI: *-?[0-9]+")
    if (f + 0 <= 0 || r + 0 <= -127) next
    l = fld("Link speed: *[0-9]+"); w = fld("Wi-Fi standard: *[^,;]+")
    b = (f + 0 < 3000) ? "2.4 GHz" : (f + 0 < 5925) ? "5 GHz" : "6 GHz"
    printf "%s MHz (%s), RSSI %s dBm", f, b, r
    if (l != "") printf ", %s Mbps", l
    if (w != "") printf ", %s", substr(w, 1, 12)
    print ""; exit }')"
P "  live wifi link: ${_wfl:-not connected, or the ROM printed no link line}"
# V67-test7: what the Wi-Fi chip woke the phone for since Wi-Fi started (the driver's own counters),
# and whose multicast lock keeps the packet filter open now. A cached app's lock does not count.
dumpsys wifi 2>/dev/null | awk '/^[ \t]*Wlan Wake Reasons:/ && !w { for (i = 1; i < NF; i++) v[$i] = $(i + 1); if (v["totalRxDataWake"] ~ /^[0-9]+$/) { w = 1
      printf "W|%d|%d|%d|%d|%d\n", v["totalRxDataWake"], v["rxUnicast"], v["rxMulticast"], v["rxBroadcast"], v["totalDriverFwLocalWake"] + v["totalCmdEventWake"] } }
    /^[ \t]*Active lock owners:/ && !m { m = 1; sub(/^[^:]*:/, ""); gsub(/[^0-9=,]/, ""); n = split($0, o, ","); for (i = 1; i <= n && i <= 6; i++) { sub(/=.*/, "", o[i]); if (o[i] != "") print "M|" o[i] } }' \
  | while IFS='|' read -r _wk _w1 _w2 _w3 _w4 _w5; do
    case "$_wk" in
      W) NOTE "Wi-Fi chip woke the phone since Wi-Fi started: ${_w1}x for packets (to this phone ${_w2}, multicast ${_w3}, broadcast ${_w4}) and ${_w5}x for its own events" ;;
      M) _wp=system; [ "$_w1" -ge 10000 ] && _wp="$(pm list packages -U 2>/dev/null | sed -n "s/^package:\([^ ]*\) uid:$_w1\$/\1/p" | head -n 1)"
         NOTE "  multicast filter kept open now by: ${_wp:-uid $_w1}" ;;
    esac
  done
case "$_wfl" in *"(2.4 GHz)"*) NOTE "Wi-Fi on 2.4 GHz shares the air with Bluetooth - with a headset that drops, a 5 GHz network is the first thing to try" ;; esac

# =====================================================================
# Can Settings be reached at all? Ask once, loudly, before anything that depends on it.
#
# A OnePlus 15R report had ten separate lines reading "cmd: Failure calling service
# settings" scattered through Bluetooth, RAM expand, adaptive battery and the lockscreen -
# each looking like its own small problem. They were one problem: the settings command
# cannot bind to the service on that device, and it exits 0 while failing, so every caller
# believed it had worked. One line at the top is worth ten buried ones.
_set_probe="$(settings get system screen_off_timeout 2>/dev/null)"
case "$_set_probe" in
  *'Failure calling service'*|*'Exception'*|'')
    _set_alt="$(content query --uri content://settings/system --where "name='screen_off_timeout'" 2>/dev/null \
                | sed -n 's/.*value=\(.*\)$/\1/p' | head -1)"
    if [ -n "$_set_alt" ]; then
      V "  Settings service" "reachable" "settings-cmd-broken-provider-ok" eq
      NOTE "the settings command fails on this device; ASB falls back to the content provider"
      NOTE "  any tweak that writes a setting works, but only through the fallback"
    else
      V "  Settings service" "reachable" "UNREACHABLE" eq
      NOTE "NEITHER the settings command NOR the content provider answers."
      NOTE "  Every setting-based tweak is inert on this device: Bluetooth absolute volume,"
      NOTE "  scan rate, blur, haptics, the OEM toggles. This is a device"
      NOTE "  or root-manager condition, not something ASB can work around."
    fi
    ;;
  *)
    NOTE "settings service: reachable (screen_off_timeout=$_set_probe)"
    ;;
esac

SEC "5. NETWORK / TCP"
P "  net.tcp buffer sizes (live props):"
for _p in net.tcp.buffersize.wifi net.tcp.buffersize.lte net.tcp.buffersize.5g \
          net.tcp.buffersize.default; do
  P "    $_p = $(gp $_p)"
done
P "  kernel tcp:"
P "    rmem_max = $(cat /proc/sys/net/core/rmem_max 2>/dev/null)"
P "    wmem_max = $(cat /proc/sys/net/core/wmem_max 2>/dev/null)"
P "    rmem_default = $(cat /proc/sys/net/core/rmem_default 2>/dev/null)"
P "    congestion = $(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)"
P "    available_congestion = $(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)"
P "    tcp_fastopen = $(cat /proc/sys/net/ipv4/tcp_fastopen 2>/dev/null)"
P "    tcp_mtu_probing = $(cat /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null)"
P "    default_qdisc = $(cat /proc/sys/net/core/default_qdisc 2>/dev/null)"
# Link quality right now (stack plan 3.1): the kernel's own per-connection round-trip time and
# retransmissions for every established TCP connection, grouped by the interface that owns the
# local address. One read at report time, no sampling; no address or app is printed.
if command -v ss >/dev/null 2>&1; then
  _tq="$( { ip -o addr show 2>/dev/null | awk '{ a = $4; sub(/\/.*/, "", a); print "A", a, $2 }'
            ss -tin state established 2>/dev/null; } | awk '
    $1 == "A" && NF == 3 { ifc[$2] = $3; next }
    /^Recv-Q|^State/ { next }
    /^[0-9]+[ \t]/ || /^ESTAB/ {
      l = ($1 ~ /^[0-9]+$/) ? $3 : $4; sub(/:[0-9*]+$/, "", l); gsub(/[\[\]]/, "", l); sub(/^::ffff:/, "", l); sub(/%.*/, "", l)
      cur = (l in ifc) ? ifc[l] : ""; if (l ~ /^127\.|^::1$/) cur = ""; next }
    cur != "" && /rtt:/ {
      r = ""; so = 0; rt = 0
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^rtt:/) { r = substr($i, 5); sub(/\/.*/, "", r) }
        else if ($i ~ /^segs_out:/) so = substr($i, 10) + 0
        else if ($i ~ /^retrans:/) { t = substr($i, 9); sub(/.*\//, "", t); rt = t + 0 }
      }
      if (r != "") { n[cur]++; rtt[cur, n[cur]] = r + 0; seg[cur] += so; re[cur] += rt }
      cur = "" }
    END {
      for (k in n) {
        m = n[k]
        for (i = 2; i <= m; i++) { v = rtt[k, i]; j = i - 1; while (j >= 1 && rtt[k, j] > v) { rtt[k, j + 1] = rtt[k, j]; j-- } rtt[k, j + 1] = v }
        med = rtt[k, int((m + 1) / 2)]; p90 = rtt[k, int(m * 0.9 + 0.999)]; if (p90 == "") p90 = rtt[k, m]
        printf "%s: %d connection(s), RTT median %.0f ms, p90 %.0f ms, retransmitted %.1f%% of %d segment(s) sent\n", k, m, med, p90, (seg[k] > 0 ? re[k] * 100 / seg[k] : 0), seg[k]
      } }')"
  if [ -n "$_tq" ]; then
    P "  link quality now (established TCP, kernel figures):"
    printf '%s\n' "$_tq" | while IFS= read -r _tql; do P "    $_tql"; done
  else
    NOTE "link quality now: no established TCP connection to measure"
  fi
fi
# DNS / connectivity props ASB may touch
P "  connectivity props:"
for _p in net.dns1 net.dns2 persist.sys.use_dingtalk_dns ro.ril.disable.power.collapse; do
  P "    $_p = $(gp $_p)"
done

# =====================================================================
SEC "5a. THERMAL / NETWORK CHOICES"
NOTE "sustained_temp_enter = $(cfg sustained_temp_enter)°C (ASB's own throttle point; vendor limits sit below and are not raised)"
# auto now means "the value the device shipped with", so the captured stock is worth
# printing - without it there is no way to tell an auto that resolved correctly from an
# auto that silently fell through.
if [ -f /data/adb/asb/net_stock.env ]; then
  NOTE "captured stock: $(tr '\n' ' ' < /data/adb/asb/net_stock.env)"
else
  NOTE "net_stock.env missing - auto has no stock value to resolve to yet (captured on next boot)"
fi
_tcp_w="$(cfg net_congestion)"
case "$_tcp_w" in
  ''|auto)
    # auto keeps the device's own algorithm: name what that is instead of a blank "want".
    _tcp_stock="$(sed -n 's/^STOCK_TCP_CC=//p' /data/adb/asb/net_stock.env 2>/dev/null | head -1)"
    V "  tcp congestion in force (auto = stock ${_tcp_stock:-?})" "present" \
      "$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)" present ;;
  *)
    # Presence only: whether the requested algorithm took is the net_congestion verdict
    # line below, and judging it here as well would count one refusal twice.
    V "  tcp congestion in force" "$_tcp_w" \
      "$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)" present ;;
esac
NOTE "available congestion algorithms: $(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)"
NOTE "qdisc in force: $(cat /proc/sys/net/core/default_qdisc 2>/dev/null)"
# Which tc this report sees, and whether it is real iproute2. Boot contexts can resolve
# tc to a limited applet that rejects the qdisc grammar outright (field log, CPH2745:
# "invalid argument 'root' to 'command'") while /system/bin/tc works - the apply now
# prefers the system binary, and this line shows what the diag context got.
NOTE "tc binary: $(command -v tc 2>/dev/null || echo none) ($(tc -V 2>&1 | head -1))"
# RPS and tx_queue_len: requested versus live, per interface.
#
# Both settings were switched on by the user - net_rps=little, net_txqueue=short - and
# nothing in this report confirmed either one. A tweak that writes a sysfs node and is
# never read back is indistinguishable from one that silently does nothing, which is
# the failure mode this file has hit repeatedly: camera, Wi-Fi, audio and qdisc all
# looked applied while landing somewhere nothing reads.
_rps_want="$(grep -m1 '^net_rps=' "$CONF" 2>/dev/null | cut -d= -f2)"
_txq_want="$(grep -m1 '^net_txqueue=' "$CONF" 2>/dev/null | cut -d= -f2)"
if [ -n "$_rps_want" ]; then
  _rps_seen=""; _rps_mob=""
  for _rd in /sys/class/net/*/queues/rx-0/rps_cpus; do
    [ -r "$_rd" ] || continue
    _rn="$(echo "$_rd" | cut -d/ -f5)"
    case "$_rn" in lo|dummy*) continue ;; esac
    _rm="$(cat "$_rd" 2>/dev/null | tr -d ' \n')"
    _rv="$(printf '%s' "$_rm" | tr -d ',0')"
    [ -n "$_rv" ] || continue
    # With the mask: who wrote it shows in the value, not in the name.
    _rn="$_rn=$_rm"
    # The apply skips cellular links (asb_net_offload.sh _is_cellular): their masks are the platform's.
    case "$_rn" in
      rmnet*|r_rmnet*|rev_rmnet*|ccmni*) _rps_mob="$_rps_mob $_rn" ;;
      *) _rps_seen="$_rps_seen $_rn" ;;
    esac
  done
  if [ "$_rps_want" = stock ]; then
    [ -n "$_rps_seen$_rps_mob" ] && NOTE "net_rps=stock - ASB writes no receive masks; the device's own:${_rps_seen:- none on Wi-Fi}"
  elif [ -n "$_rps_seen" ]; then
    NOTE "net_rps=$_rps_want - live on:$_rps_seen"
  else
    NOTE "net_rps=$_rps_want - requested but NO interface has a non-zero rps_cpus"
  fi
  [ -n "$_rps_mob" ] && NOTE "  mobile links left to the platform:$_rps_mob"
fi
if [ -n "$_txq_want" ] && [ "$_txq_want" != "stock" ]; then
  # Report every real interface, not one hardcoded name.
  #
  # This read rmnet_data0 and fell back to wlan0, so a phone on Wi-Fi with the modem
  # idle reported the modem's untouched 1000 and looked like the tweak had failed.
  # Naming each interface with its own value says plainly which ones took the setting.
  _txq_seen=""; _txq_mob=""; _txq_bad=""
  # smart (V66 test31): short only in Smart's game phase, stock otherwise - resolved here the
  # way asb_net_offload.sh resolves it, so the line says which one is live, not "?".
  _txq_eff="$_txq_want"; _txq_how=""
  if [ "$_txq_want" = smart ]; then
    _txq_ph="$(cat /dev/.asb/net_smart_phase 2>/dev/null)"
    _txq_pf="$(cat "$MODDIR/current_profile" 2>/dev/null | tr -d ' \t\r\n')"
    if [ "$_txq_pf" = smart ] && [ "$_txq_ph" = game ] && [ ! -e /dev/.asb/safe_mode ]; then
      _txq_eff=short
    else
      _txq_eff=stock
    fi
    _txq_how=" -> $_txq_eff now (profile ${_txq_pf:-?}, phase ${_txq_ph:-none})"
  fi
  case "$_txq_eff" in short) _txq_len=256 ;; shorter) _txq_len=128 ;; *) _txq_len="" ;; esac
  # With this setting on stock the active profile sizes the wlan0 queue.
  case "$(cat "$MODDIR/current_profile" 2>/dev/null | tr -d ' \t\r\n')" in ''|none|stock) _txq_def='driver default' ;; *) _txq_def='profile value' ;; esac
  for _td in /sys/class/net/*/tx_queue_len; do
    [ -r "$_td" ] || continue
    _tn="$(echo "$_td" | cut -d/ -f5)"
    case "$_tn" in lo|dummy*|ifb*|gre*|ip6gre*|erspan*|*vti*|ovnet*|p2p*|sit*|ip6tnl*|tun*|tap*) continue ;; esac
    _tv="$(cat "$_td" 2>/dev/null)"
    [ -n "$_tv" ] || continue
    case "$_tn" in
      rmnet*|r_rmnet*|rev_rmnet*|ccmni*) _txq_mob="$_txq_mob $_tn=$_tv" ;;
      *) _txq_seen="$_txq_seen $_tn=$_tv"
         case "$_tn" in wlan*) [ -n "$_txq_len" ] && [ "$_tv" != "$_txq_len" ] && _txq_bad="$_txq_bad $_tn" ;; esac ;;
    esac
  done
  NOTE "net_txqueue=$_txq_want$_txq_how (${_txq_len:-$_txq_def} on Wi-Fi) - live:${_txq_seen:- unreadable}"
  [ -n "$_txq_mob" ] && NOTE "  mobile links left to the platform:$_txq_mob"
  if [ -n "$_txq_bad" ] && [ "${_prof_switching:-0}" = 1 ]; then
    NOTE "  $_txq_bad not at ${_txq_len} yet - the profile switch in progress re-applies the queue when it finishes"
  elif [ -n "$_txq_bad" ]; then
    NOTE "  WARN:$_txq_bad not at ${_txq_len} - the queue did not take (send this diag)"
  fi
fi


# Requested vs accepted, per key.
#
# The live sysctl alone cannot separate "the kernel refused this" from "nobody asked" - both
# look like the previous value.
# asb_net_apply.sh records a verdict per key, and pairing the two is the whole point of a
# diagnostic: a report stating bbr is configured while cubic runs, with no reason given, sends
# someone hunting a bug that is really a missing kernel module.
_nvf="/data/adb/asb/net_apply_result"
if [ -f "$_nvf" ]; then
  for _nk in net_congestion net_qdisc net_congestion_wifi net_congestion_mobile \
             net_qdisc_wifi net_qdisc_mobile net_mtu_probing wifi_country wifi_scan_throttle; do
    _nw="$(cfg "$_nk")"
    case "$_nw" in ''|auto) _net_auto="${_net_auto:+$_net_auto }$_nk"; continue ;; esac
    _nv="$(grep -E "^$_nk=" "$_nvf" 2>/dev/null | head -1 | sed 's/.*=//')"
    case "$_nv" in
      ok)
        # "ok" only says the last apply succeeded: read the live value back, and when there is
        # nothing to read (link gone), say so instead of echoing the wish as live.
        _nl=""; _nn="nothing readable"; _nx=""
        case "$_nk" in
          net_mtu_probing|wifi_scan_throttle) _nl="$_nw" ;;
          net_congestion) _nl="$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)" ;;
          net_qdisc)      _nl="$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)" ;;
          wifi_country)   _nl="$(cmd -w wifi get-country-code 2>/dev/null | grep -oE '[A-Z]{2}' | head -n 1)"; _nn="the Wi-Fi driver did not answer" ;;
          *_wifi|*_mobile)
            case "$_nk" in
              *_wifi) _nre='(wlan|p2p|ap)'; _nn="no Wi-Fi route now" ;;
              *)      _nre='(rmnet|ccmni|wwan|ppp|v4-rmnet|v4-ccmni)'; _nn="no mobile route now" ;;
            esac
            _dipx=ip; [ -x /system/bin/ip ] && _dipx=/system/bin/ip
            _nr="$("$_dipx" route show table all 2>/dev/null | grep '^default' | grep -E " dev ${_nre}[^ ]*( |$)" | head -n 1)"
            _ni="$(printf '%s' "$_nr" | sed -n 's/.* dev \([^ ]*\).*/\1/p')"
            if [ -n "$_ni" ]; then
              _nn="nothing readable on $_ni"
              case "$_nk" in
                net_congestion_*)
                  # A route without congctl runs the global algorithm, which the apply sets for
                  # the active link only: a mismatch on the other link is expected, not a failure.
                  _nl="$(printf '%s' "$_nr" | grep -oE 'congctl [a-z0-9_]+' | cut -d' ' -f2)"
                  if [ -z "$_nl" ]; then
                    _nl="$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)"
                    _na="$("$_dipx" route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n 1)"
                    [ "$_nl" = "$_nw" ] || [ "$_na" = "$_ni" ] || { _nx="global ${_nl:-unknown} on $_ni, not the active link (no per-route congctl; the global switch follows the active link)"; _nl=""; }
                  fi ;;
                *)
                  # Same test as the apply: a multiqueue root (mq) with the wanted children counts.
                  _nq="$(tc qdisc show dev "$_ni" 2>/dev/null)"
                  if printf '%s\n' "$_nq" | grep -q "qdisc $_nw "; then _nl="$_nw"
                  else _nl="$(printf '%s\n' "$_nq" | head -n 1 | awk '{print $2}')"; fi ;;
              esac
            fi ;;
        esac
        if [ -n "$_nx" ]; then
          NOTE "$_nk = $_nw - $_nx"
        elif [ -z "$_nl" ]; then
          NOTE "$_nk = $_nw - applied on the last link; $_nn to read back"
        elif [ "$_nl" = htb ] && [ "${_nk#net_qdisc_}" != "$_nk" ]; then
          NOTE "$_nk = $_nw - live htb on $_ni: the system rebuilt its own traffic tree after the last apply; ASB puts $_nw into its leaves on the next network change"
        elif [ "$_nl" = fq ] && [ "$_nw" != fq ] && [ "${_nk#net_qdisc_}" != "$_nk" ]; then
          NOTE "$_nk = $_nw - live fq on $_ni: the apply's fallback (the kernel refused $_nw)"
        else
          V "  $_nk" "$_nw" "$_nl" eq
        fi
        [ "$_nk" = wifi_scan_throttle ] && NOTE "wifi_scan_interval_ms - interval key written; framework consumer not confirmed" ;;
      off)         OFF "  $_nk=stock (live tcp_mtu_probing=$(cat /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null || echo unknown); original restored)" "net:mtu-stock" ;;
      unavailable)
        # "unavailable" for a qdisc key now also means "no working tc binary anywhere"
        # (the apply emits qdisc=...-unavailable then); for congestion it still means
        # the kernel lacks the algorithm. Name the right one.
        case "$_nk" in
          net_qdisc*) V "  $_nk (no working tc binary found)" "$_nw" "unavailable" eq ;;
          *)          V "  $_nk (kernel lacks it)" "$_nw" "unavailable" eq ;;
        esac ;;
      failed)
        # Name the cause when we have it.
        #
        # "write refused" is true of six different situations, five of which are facts
        # about the device rather than defects: no qdisc in the kernel, no module, a vendor
        # stack holding the root qdisc, a down interface, or SELinux. asb_net_apply now
        # records which one, so print it instead of sending the reader to guess.
        _qraw="$(grep -m1 "want=${_nw} " /data/adb/asb/qdisc_failures.log 2>/dev/null)"
        _qw="$(printf '%s\n' "$_qraw" | sed -n 's/.*why=\([a-z_]*\).*/\1/p')"
        case "$_qw" in
          kernel_lacks_qdisc)    V "  $_nk (kernel has no such qdisc)" "$_nw" "failed" eq ;;
          module_missing)        V "  $_nk (qdisc module not loadable)" "$_nw" "failed" eq ;;
          permission_or_selinux) V "  $_nk (refused - permission/SELinux)" "$_nw" "failed" eq ;;
          iface_absent)          V "  $_nk (interface was not up)" "$_nw" "failed" eq ;;
          root_qdisc_owned)      V "  $_nk (root qdisc held by vendor stack)" "$_nw" "failed" eq ;;
          # Empty reason INSIDE the failed branch is still a failure.
          #
          # This case only runs when the apply reported result=failed, so the apply ran
          # and tc refused. An empty why means tc printed an error none of the five
          # patterns above recognise - an unclassified failure, not a missing verdict.
          #
          # A previous change turned this into a NOTE on the reasoning that an empty grep
          # meant "never ran". That was wrong: the outer case on $_nv already separates
          # "never ran" (the *) branch below) from "failed", so this line hid a real tc
          # error behind an info marker. Restored to FAIL, with honest wording.
          # The writer records an unrecognised tc error as why=unclassified, never empty.
          # Without this branch it fell through to the generic "tc error" line, which sent
          # the reader to qdisc_failures.log without saying the error text is IN it.
          # Two reasons the writer records that this list did not know, so both fell to
          # the generic "tc error" line below. fell_back_to_fq here means fq was tried and
          # did not take either - the successful fallback now reports as ok upstream.
          fell_back_to_fq)       V "  $_nk (fq_codel and fq fallback both refused)" "$_nw" "failed" eq ;;
          tc_binary_limited)     V "  $_nk (tc is a limited applet, not iproute2)" "$_nw" "failed" eq ;;
          tc_error)              V "  $_nk (tc refused - see err= in qdisc_failures.log)" "$_nw" "failed" eq ;;
          unclassified)          V "  $_nk (tc refused - see err= in qdisc_failures.log)" "$_nw" "failed" eq ;;
          "")                    V "  $_nk (tc refused - reason not classified)" "$_nw" "failed" eq ;;
          *)                     V "  $_nk (tc error - see qdisc_failures.log)" "$_nw" "failed" eq ;;
        esac
        # Show the raw line instead of only pointing at the file. The sentence tc
        # printed is the reason the log exists, and "see qdisc_failures.log" defers the
        # answer by one upload every time - the reader of this report cannot open it.
        # The line also names the interface, which the verdict alone never did.
        [ -n "$_qraw" ] && NOTE "  qdisc_failures.log: $_qraw" ;;
      unsupported)
        # An N/A device fact, not a failed write - but the reason differs by key class.
        # qdisc: the link is flagged noqueue (modem-owned rmnet on current Qualcomm
        # kernels), there is no root qdisc for ASB to replace. congestion: the kernel
        # has no per-route congctl, so one algorithm serves every link and a per-link
        # request that differs from the global value cannot be honoured. Printing the
        # qdisc wording under a congestion key described the wrong mechanism.
        NA=$((NA+1))
        case "$_nk" in
          net_congestion_*)
            # fix136: the verdict can predate the evidence. A default route carrying
            # congctl means the kernel takes per-route algorithms - the "unsupported"
            # came from an apply whose probe failed, and the next network change re-files it.
            _dipx=ip; [ -x /system/bin/ip ] && _dipx=/system/bin/ip
            if "$_dipx" route show table all 2>/dev/null | grep '^default' | grep -q ' congctl '; then
              NA=$((NA-1))
              NOTE "$_nk = $_nw - filed as unsupported by an apply whose probe failed; per-route congctl works on this kernel (see below), the next network change re-files it"
            else
              P "  [N/A ] $_nk (no per-route congctl on this kernel - links share the global algorithm)"
            fi ;;
          *)                P "  [N/A ] $_nk (link has no queue, or the system's own htb tree has no plain leaf for it - left as the system set it)" ;;
        esac ;;
      pending)
        case "$_nk" in
          net_*_wifi|wifi_*)
            _pending_wifi_on="$(settings get global wifi_on 2>/dev/null)"
            if [ "$_pending_wifi_on" = 0 ]; then
              NOTE "$_nk = $_nw - stored; Wi-Fi is off, so there is no applicable link right now (pending, not a failed apply)"
            else
              NOTE "$_nk = $_nw - stored, waiting for a link to apply it to"
            fi ;;
          *) NOTE "$_nk = $_nw - stored, waiting for a link to apply it to" ;;
        esac ;;
      *)           NOTE "$_nk = $_nw - no verdict recorded yet (the network apply has not reached this key since it was set)" ;;
    esac
  done
  [ -n "${_net_auto:-}" ] && OFF "network keys on auto (system default, nothing to verify): $_net_auto" "net:auto"
else
  NOTE "net_apply_result missing - no network key applied through the WebUI yet"
fi

# Radio policy is deliberately independent of the power profile. Report the master first, so a
# device log distinguishes a stored handover preference from an allowed active modem policy.
_radio_policy="$(cfg radio_policy_enable)"
case "$_radio_policy" in
  1) NOTE "Cellular/radio controls: enabled by explicit user choice; LPM state: $(cat /dev/.asb/lpm_mode 2>/dev/null || echo not-written)" ;;
  *) NOTE "Cellular/radio controls: off — profiles leave Android mobile-data context and TCP keepalives untouched" ;;
esac
# Fast handover is owned by modem LPM rather than the route-tuning script. Report both the
# stored request and the master gate; save/night correctly defer it until the screen is awake.
# Both are derived from the net_wifi_leave ladder now (asb_lpm.sh / asb_wifi_fallback.sh);
# the old net_handover_fast / net_handover_active keys are no longer in governor.conf, so
# reading them reported "off" on a phone whose fallback watcher was plainly running.
_nwl_d="$(cfg net_wifi_leave)"
case "$_nwl_d" in
  weak|unusable) _ho_fast=1; _ho_active=0 ;;
  aggressive)    _ho_fast=1; _ho_active=1 ;;
  *)             _ho_fast="$(cfg net_handover_fast)"; _ho_active="$(cfg net_handover_active)" ;;
esac
NOTE "net_wifi_leave = ${_nwl_d:-off}"
case "${_ho_fast:-0}:$_radio_policy" in
  1:1) NOTE "Wi-Fi → mobile handover: fast requested; LPM state: $(cat /dev/.asb/lpm_mode 2>/dev/null || echo not-written)" ;;
  1:*) NOTE "Wi-Fi → mobile handover: mobile data not kept warm (cellular/radio controls off) - leaving still works, mobile data comes up after the release" ;;
  *) NOTE "Wi-Fi → mobile handover: stock/off" ;;
esac
# fix134: the leave watcher runs on every rung, cellular master or not; avoid-bad-Wi-Fi is
# Android's own switch, set on unusable/aggressive.
case "$_nwl_d" in
  weak|unusable|aggressive)
    NOTE "Wi-Fi leave watch ($_nwl_d, below $(cfg net_wifi_leave_dbm) dBm): $(MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}" sh "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_wifi_fallback.sh" status 2>/dev/null || echo status-unavailable)"
    # Whose value it is (fix137): "1 (ASB sets 1 on unusable/aggressive)" on the weak rung
    # read as ASB holding it; on OxygenOS 1 is often the device's own default.
    if [ -f /data/adb/asb/avoid_bad_wifi.prev ]; then
      _abw_own="set by ASB, device value $(head -1 /data/adb/asb/avoid_bad_wifi.prev 2>/dev/null | tr -dc '0-9' | sed 's/^$/unset/') kept for restore"
    else
      _abw_own="no ASB record of changing it - the device's value, or one left by a build before fix134; ASB sets it only on unusable/aggressive"
    fi
    NOTE "  Android avoid-bad-Wi-Fi switch: $(settings get global network_avoid_bad_wifi 2>/dev/null | tr -d '\r') ($_abw_own)" ;;
  *) NOTE "Wi-Fi fallback: off" ;;
esac
# Why it fired, not just whether it is armed.
#
# A user reported the phone leaving a good Wi-Fi network and rejoining a minute later. The
# status line says "armed" either way, so there was nothing to look at - the watcher writes
# its reasoning to its own log and the report never showed it.
if [ -s "${ASB_CONFIG_STATE:-/data/adb/asb}/wifi_fallback.log" ]; then
  NOTE "recent Wi-Fi fallback decisions:"
  tail -6 "${ASB_CONFIG_STATE:-/data/adb/asb}/wifi_fallback.log" 2>/dev/null |
    while IFS= read -r _wfl; do P "    $_wfl"; done
fi

# A strongly battery-lean Smart session must not negate its own economy choice by holding
# mobile_data_always_on during a feed/media HEAVY burst.  This is read-only explanation of the
# native policy; confirmed games and camera sessions retain fast LPM.
_smart_lpm_bias="$_bias"
case "$_smart_lpm_bias" in
  ''|*[!0-9]*) ;;
  *) if [ "$_prof" = "smart" ] && [ "$_smart_lpm_bias" -ge 400 ]; then
       NOTE "Smart battery-lean: HEAVY media uses normal LPM; gaming/camera retain fast"
     fi ;;
esac

# Per-interface reality. The global sysctls say nothing about what each link is doing, and
# here they can legitimately differ: congestion is set per route, the queue per interface.
# iproute2, not the root manager's BusyBox applet: BusyBox `ip` does not print initcwnd or
# congctl, so every link read "no-window-tuning" whatever was set.
# Screen-off LTE: how often it engaged and how long the phone stayed on LTE, so an A/B of
# the switch has numbers (external audit R-3).
# "5G only when needed" (net_lte_light, fix114) shares the record and the counters.
if { [ "$(cfg net_screen_off_lte)" = 1 ] || [ "$(cfg net_lte_light)" = 1 ]; } && [ -f "$MODDIR/runtime/asb_lte_screenoff.sh" ]; then
  _lst="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lte_screenoff.sh" status 2>/dev/null)"
  if [ "$(cfg net_lte_light)" = 1 ]; then
    _lla="$(grep -c 'light traffic' /data/adb/asb/lte_screenoff.log 2>/dev/null)"
    _llb="$(grep -c 'light: .* 5G back' /data/adb/asb/lte_screenoff.log 2>/dev/null)"
    NOTE "5G only when needed: LTE chosen ${_lla:-0} time(s) on light traffic, 5G given back ${_llb:-0} time(s) for heavy traffic; now reason=$(printf '%s\n' "$_lst" | sed -n 's/^reason=//p') watcher=$(printf '%s\n' "$_lst" | sed -n 's/^light_watch=//p')"
  fi
  NOTE "screen-off LTE: applied $(printf '%s\n' "$_lst" | sed -n 's/^applies=//p') time(s), restored $(printf '%s\n' "$_lst" | sed -n 's/^restores=//p'), $(printf '%s\n' "$_lst" | sed -n 's/^lte_minutes=//p') min on LTE in total; now applied=$(printf '%s\n' "$_lst" | sed -n 's/^applied=//p') unsupported=$(printf '%s\n' "$_lst" | sed -n 's/^unsupported=//p')"
  NOTE "screen-off LTE: 5G kept in $(printf '%s\n' "$_lst" | sed -n 's/^quiet_windows=//p') screen-off window(s) with no mobile data moving - nothing to save there, and no switch back at the unlock (fix122)"
  _lon="$(printf '%s\n' "$_lst" | sed -n 's/^offneed=//p')"
  [ "${_lon:-1}" -gt 1 ] 2>/dev/null && NOTE "screen-off LTE: the last stays on LTE were short, so the next switch waits for $_lon windows with mobile data"
  # fix131: downloads keep 5G - how often a transfer was seen, on each side of the screen.
  _lbs="$(grep -cE 'light: .*(sustained|in a row).* 5G back' /data/adb/asb/lte_screenoff.log 2>/dev/null)"
  _lbb="$(sed -n 's/.*light: \([0-9][0-9]*\) busy window(s) of a feed burst stayed on LTE.*/\1/p' /data/adb/asb/lte_screenoff.log 2>/dev/null | awk '{ t += $1 } END { print t + 0 }')"
  _lbo="$(grep -c '^.* bulk: ' /data/adb/asb/lte_screenoff.log 2>/dev/null)"
  _lbk="$(grep -c 'is a transfer - 5G kept' /data/adb/asb/lte_screenoff.log 2>/dev/null)"
  NOTE "transfers and 5G (fix131): given back for a download held on LTE ${_lbs:-0}x (screen on) / ${_lbo:-0}x (screen off) · LTE not chosen during a screen-off transfer ${_lbk:-0}x · busy 10 s windows of feed bursts left on LTE ${_lbb:-0} (V66: 5G comes back only for demand in 4 of 6 windows, or 2 fast windows in a row)"
  # Whether 5G is allowed on the data SIM right now - the thing that matters if a restore
  # ever failed. Read the same way the script reads it.
  _l5="$(sh /data/adb/modules/AutoSystemBoost/runtime/asb_lte_screenoff.sh nr 2>/dev/null)"
  case "$_l5" in
    yes) NOTE "5G allowed now: yes" ;;
    no)  NOTE "5G allowed now: NO$([ -f /data/adb/asb/lte_screenoff.saved ] && { grep -q '|light$' /data/adb/asb/lte_screenoff.saved 2>/dev/null && echo ' (parked by ASB, light traffic)' || echo ' (parked by ASB, screen off)'; } || echo ' - and ASB holds no record of removing it: if you did not turn 5G off yourself, turn it back on in Settings')" ;;
  esac
  grep -E 'restore:|repair:|light|bulk:|is a transfer| off: ' /data/adb/asb/lte_screenoff.log 2>/dev/null | tail -n 4 | while IFS= read -r _l5l; do P "    $_l5l"; done
fi
_dip=ip; for _ipb in /system/bin/ip /vendor/bin/ip; do [ -x "$_ipb" ] && { _dip="$_ipb"; break; }; done
if command -v ip >/dev/null 2>&1 || [ -x "$_dip" ]; then
  # table all: Android has no default route in main - one table per network.
  # IPv6 rows are marked v6: ASB sets the ramp on IPv4 routes, so there the two can differ.
  { "$_dip" route show table all 2>/dev/null | grep '^default'
    "$_dip" -6 route show table all 2>/dev/null | sed -n 's/^default/v6 &/p'; } | while IFS= read -r _dr; do
    _di="$(printf '%s' "$_dr" | sed -n 's/.* dev \([^ ]*\).*/\1/p')"
    [ -n "$_di" ] || continue
    case "$_di" in lo|dummy*|ifb*|vgate*|sit*|ip6tnl*) continue ;; esac
    _dcc="$(printf '%s' "$_dr" | grep -oE 'congctl [a-z0-9_]+' | cut -d' ' -f2)"
    _dw="$(printf '%s' "$_dr" | grep -oE 'initcwnd [0-9]+ initrwnd [0-9]+')"
    _dq="$(tc qdisc show dev "$_di" 2>/dev/null | head -1 | awk '{print $2}')"
    case "$_dr" in "v6 "*) _di="$_di v6" ;; esac
    NOTE "link $_di: qdisc=${_dq:-?} congctl=${_dcc:-<global>} ${_dw:-no-window-tuning}"
  done
fi

# Route-window support is a kernel capability, not a setting, and it decides whether the
# per-link congestion choice is genuinely simultaneous or a global switch in disguise.
if "$_dip" route show table all 2>/dev/null | grep '^default' | grep -q 'congctl'; then
  NOTE "per-route congctl: SUPPORTED (Wi-Fi and mobile can differ at the same time)"
else
  NOTE "per-route congctl: not in use (per-link choice falls back to the global switch)"
fi

# The link watcher re-applies route windows when the network changes. Without it the
# tuning survives only until the next reconnect, and does so silently.
# Say WHY, not just whether.
#
# "NOT running" covers at least six different situations - the tweak is off, ip is absent,
# the process exited, it never started, it was blocked by the duplicate guard, or SELinux
# refused it - and they need opposite responses. A single negative sentence sent two people
# hunting for a runtime defect when the answer was a config value.
if [ -f "$MODDIR/runtime/asb_net_routes.sh" ] && sh "$MODDIR/runtime/asb_net_routes.sh" alive >/dev/null 2>&1; then
  if [ "$(cat /data/adb/asb/net_routes_watch.mode 2>/dev/null)" = poll ]; then
    NOTE "route link watcher: running in fallback poll (1 check/min; ip monitor ended: $(cat /data/adb/asb/net_routes_watch.exit 2>/dev/null))"
  else
    NOTE "route link watcher: running (event-driven on ip monitor; no polling)"
  fi
  _nrc=""; { read -r _nrc _nrs < /data/adb/asb/net_routes_watch.count; } 2>/dev/null
  case "$_nrc$_nrs" in ''|*[!0-9]*) ;; *) NOTE "route changes re-applied: $_nrc in $(( ($(date +%s) - _nrs) / 60 )) min" ;; esac
  ip -6 route show table all 2>/dev/null | grep '^default' | grep -qE ' proto ra( |$)| expires ' && \
    NOTE "IPv6 default route learned from the router: left to Android (stock window, system-wide congestion control)"
else
  _rw_cfg="$(cfg net_route_tune)"
  case "$_rw_cfg" in
    ''|off)
      NOTE "route link watcher: disabled (net_route_tune=${_rw_cfg:-unset}) - nothing to run" ;;
    *)
      if ! command -v ip >/dev/null 2>&1; then
        NOTE "route link watcher: missing_ip - the ip binary is not on PATH for this shell"
      elif [ ! -f "$MODDIR/runtime/asb_net_routes.sh" ]; then
        NOTE "route link watcher: missing_script - runtime/asb_net_routes.sh is not installed"
      elif [ "$(cat /data/adb/asb/net_routes_watch.mode 2>/dev/null)" = dormant ]; then
        NOTE "route link watcher: dormant (event monitor unavailable; bounded fallback ended) - $(cat /data/adb/asb/net_routes_watch.exit 2>/dev/null)"
        NOTE "  the existing profile/reconcile or half-hour maintenance event will retry it"
      elif [ -f /data/adb/asb/net_routes_watch.exit ]; then
        NOTE "route link watcher: exited - last reason: $(cat /data/adb/asb/net_routes_watch.exit 2>/dev/null)"
      else
        NOTE "route link watcher: not_started (net_route_tune=$_rw_cfg) - the half-hour"
        NOTE "  maintenance pass restarts it; if this persists, ip monitor is being refused"
      fi ;;
  esac
fi

SEC "5a2. SMART LEARNING  (what the current bucket knows)"
if [ "$(cat "$MODDIR/current_profile" 2>/dev/null)" = "stock" ] && [ ! -s /dev/.asb/state ]; then
  NOTE "Stock profile: the governor is stopped, so Smart neither learns nor decides - what it learned is kept and used again after a switch back"
else
_sb_t="$(grep -m1 '^smart_bucket_temp_x10=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_sb_d="$(grep -m1 '^smart_bucket_drain_x10=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  # The last banked session beside the bucket average.
  #
  # If the session carried 46 C and the bucket reads 30, the averaging is at fault; if the
  # session itself arrives at 30, sessions are closing while the phone is already cool and
  # the learner never sees the warm part of the day.
  _sl="$(grep -m1 "^ses_last_temp=" /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _sd="$(grep -m1 "^ses_last_dur=" /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _sr="$(grep -m1 "^ses_last_reason=" /dev/.asb/state 2>/dev/null | cut -d= -f2 | tr -d '"')"
  # "none" means nothing has been banked SINCE THE GOVERNOR STARTED, so it only says
  # something next to how long that has been. Three reports in a row showed "none" and I
  # read it as frozen learning each time - the logs from the same days carry banked
  # sessions with reasons smart_periodic and smart_bucket_rollover. The governor had
  # simply restarted, which a config save is enough to do.
  _sup="$(grep -m1 '^governor_uptime_s=' /dev/.asb/state 2>/dev/null | tr -dc '0-9')"
  case "$_sup" in ''|*[!0-9]*) _sup="" ;; esac
  if [ "$_sl" = "0" ] || [ -z "$_sl" ]; then
    # OP15 test58: "expected one by now" 30 min after a reboot with the screen on nearly all
    # the time. The governor banks a session only with 10+ s of HEAVY, a sustained entry or
    # 60+ s of deep idle (session_history_append_ex); light screen-on use meets none of them,
    # so nothing is banked and nothing is wrong. Only a session that met the gate and still
    # banked nothing after ~25 min is worth a look.
    _sbh="$(grep -m1 '^ses_t_heavy=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    _sbs="$(grep -m1 '^ses_sustained=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    _sbd="$(grep -m1 '^bat_deep_idle=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    _sbgate=unknown
    case "$_sbh:$_sbs:$_sbd" in
      *[!0-9:]*|:*|*::*|*:) ;;
      *) if [ "$_sbh" -ge 10 ] || [ "$_sbs" -gt 0 ] || [ "$_sbd" -ge 60 ]; then _sbgate=met; else _sbgate=not_met; fi ;;
    esac
    if [ -n "$_sup" ] && [ "$_sup" -lt 1500 ] 2>/dev/null; then
      NOTE "last banked session: none yet (governor up ${_sup}s; first bank needs ~20 min)"
    elif [ "$_sbgate" = not_met ]; then
      NOTE "last banked session: none yet (governor up ${_sup:-?}s; this session has ${_sbh} s HEAVY, ${_sbs} sustained entries, ${_sbd} s deep idle - a session is banked only with 10+ s HEAVY, a sustained entry or 60+ s deep idle, so light screen-on use banks nothing; not a fault)"
    else
      NOTE "last banked session: none (governor up ${_sup:-?}s - expected one by now)"
    fi
  else
    NOTE "last banked session: max ${_sl}C over ${_sd}s (${_sr}), governor up ${_sup:-?}s"
  fi
# What the learner is taught vs the raw single sample (fix110). A large gap means the
# session's "peak" was a launch / dexopt blip, which the learner now ignores.
_spr="$(grep -m1 '^ses_max_temp_raw=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_sps="$(grep -m1 '^ses_max_temp_smooth=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
# fix188: "smoothed 0C" a minute after a boot read as a broken sensor - it is a peak not
# formed yet.
if [ -n "$_spr" ] && [ -n "$_sps" ]; then
  if [ "$_sps" = 0 ]; then
    NOTE "current session peak: raw ${_spr}C, smoothed: not formed yet (the learner uses the smoothed one, so a boot or launch spike is not learned)"
  else
    NOTE "current session peak: raw ${_spr}C, smoothed ${_sps}C (the learner uses the smoothed one)"
  fi
fi
_vr="$(grep -m1 '^smart_thermal_veto_reason=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
case "$_vr" in
  1) NOTE "thermal veto: ON - skin at or above thermal_skin_c" ;;
  2) NOTE "thermal veto: ON - junction at or above thermal_junction_hard_c" ;;
  3) NOTE "thermal veto: ON - no skin sensor, junction fallback threshold" ;;
  4) NOTE "thermal veto: ON - vendor clamps in the last hour over the veto limit" ;;
  5) NOTE "thermal veto: ON - recovery window" ;;
esac
case "${_sb_t:-}" in ''|*[!0-9]*|0) _sb_t_txt="not learned" ;; *) _sb_t_txt="$_sb_t" ;; esac
case "${_sb_d:-}" in ''|*[!0-9]*|0) _sb_d_txt="not learned" ;; *) _sb_d_txt="$_sb_d" ;; esac
NOTE "bucket avg temp = ${_sb_t_txt} (tenths C)  ·  avg drain = ${_sb_d_txt} (tenths %/h); not learned means no usable history, not a zero measurement"
# Night slot with the screen on (fix150): the evening's lean replaces the night seed.
_sna="$(_rget smart_night_awake /dev/.asb/state 2>/dev/null)"
if [ "$_sna" = 1 ]; then
  _snf="$(_rget smart_night_awake_from /dev/.asb/state 2>/dev/null)"
  _snt="$(_rget smart_night_awake_to /dev/.asb/state 2>/dev/null)"
  if [ -n "$_snf" ] && [ "$_snf" != "$_snt" ]; then
    NOTE "night slot, screen on: leaning like your evening slot - learned lean $_snt instead of the night slot's $_snf, before your bias and the safety layers (smart_night_awake=$(cfg smart_night_awake))"
  else
    NOTE "night slot, screen on: the evening slot's touch bonus applies (the lean itself is no harder than the evening's; smart_night_awake=$(cfg smart_night_awake))"
  fi
fi
# Smart records (fix184, Smart V5 in fix185): the best setting found per situation, measured
# as power (charge counter x battery voltage) and compared side by side, plus the night-check
# habit and the smoothness check. Written by the governor to /dev/.asb/smart_records.txt.
_srf=/dev/.asb/smart_records.txt
if [ -r "$_srf" ]; then
  _src="$(sed -n 's/^counter=\([a-z_]*\).*/\1/p' "$_srf" | head -1)"
  _sbo="$(sed -n 's/.*blocks_ok=\([0-9]*\).*/\1/p' "$_srf" | head -1)"
  _sbr="$(sed -n 's/.*blocks_rejected=\([0-9]*\).*/\1/p' "$_srf" | head -1)"
  P "  Smart records        : smart_records=$(cfg smart_records) explore=$(cfg smart_records_explore) · meter=${_src:-?} · blocks kept ${_sbo:-0}, set aside ${_sbr:-0}"
  case "$_src" in
    unavailable) NOTE "the charge counter cannot be read on this phone - power is not measured and no setting is learned" ;;
    not_moving)  NOTE "the charge counter did not move over 10 minutes - those blocks are set aside" ;;
  esac
  _rjl="$(grep -m1 '^rejected|' "$_srf")"
  if [ -n "$_rjl" ] && [ "${_sbr:-0}" -gt 0 ] 2>/dev/null; then
    _rjs="$(echo "$_rjl" | tr '|' '\n' | awk -F= 'NF == 2 && $2 > 0 {
      n = $1
      if (n == "charge") n = "charging / just after"
      else if (n == "climate") n = "battery warmed or cooled (weather, indoors/outdoors)"
      else if (n == "radio") n = "radio busy"
      else if (n == "busy") n = "CPU kept awake"
      else if (n == "meter") n = "meter"
      printf "%s%s %s", sep, n, $2; sep = ", " }')"
    [ -n "$_rjs" ] && NOTE "set aside: $_rjs - not credited to any setting"
  fi
  while IFS='|' read -r _c _st _best _rmw _rma _rn _gain _test _pairs _pdiff _tr _w _bl _first; do
    case "$_c" in off_*|on_*) : ;; *) continue ;; esac
    case "$_st" in
      measuring) _sts="measuring - ${_bl:-0} block(s) so far, no figure yet" ;;
      confirming) _sts="second check of the new best $_best against $_test, which it beat: ${_pairs:-0} pair(s), the old one ${_pdiff:-0} % against it so far" ;;
      testing)   _sts="testing $_test against the best $_best: ${_pairs:-0} pair(s) side by side, the neighbour ${_pdiff:-0} % against it so far"
                 case "$_rmw" in ''|0) : ;; *) _sts="$_sts · best $_rmw mW" ;; esac ;;
      holding)   _sts="best $_best at $_rmw mW ($_rma mA) over $_rn block(s)" ;;
      plateau)   _sts="plateau - $_best is the best found, $_rmw mW (re-checked every 21 days)" ;;
      *)         _sts="$_st" ;;
    esac
    _vss=""
    case "$_gain" in ''|0|0.0|-0.0) : ;; *) _vss=" · ${_gain} % below the original setting (point estimate from side-by-side blocks; the range check below says whether it is proven)" ;; esac
    P "    $_c: $_sts$_vss · trials $_tr, won $_w"
  done < "$_srf"
  # Smart V8 (U6): the screen-off window queue between the records and the lab.
  _sql="$(grep -m1 '^queue|' "$_srf")"
  if [ -n "$_sql" ]; then
    _sqv() { printf '%s\n' "$_sql" | tr '|' '\n' | sed -n "s/^$1=//p" | head -1; }
    NOTE "window queue (Smart V8): records $(_sqv records_s) s, lab $(_sqv lab_s) s of screen-off blocks · turns given to the lab $(_sqv lab_turns) · records cap $(_sqv records_cap_pct) % · trials closed early with no difference possible: $(_sqv futile)"
  fi
  _mwl="$(grep -m1 '^microwake|' "$_srf")"
  if [ -n "$_mwl" ]; then
    _mwn="$(echo "$_mwl" | sed -n 's/.*learned=\([0-9]*\).*/\1/p')"
    _mwp="$(echo "$_mwl" | sed -n 's/.*per_night=\([0-9.]*\).*/\1/p')"
    _mwt="$(echo "$_mwl" | sed -n 's/.*typical_s=\([0-9]*\).*/\1/p')"
    _mwu="$(echo "$_mwl" | sed -n 's/.*usual=\([0-9:-]*\).*/\1/p')"
    _mwh="$(_rget microwake_holds /dev/.asb/state 2>/dev/null)"
    if [ "${_mwn:-0}" -gt 0 ] 2>/dev/null; then
      P "  night wakes          : $_mwn learned · ${_mwp:-?} a night · usually ${_mwt:-?} s · most often ${_mwu:-?} · kept in night radio mode ${_mwh:-0} time(s) since the governor started (smart_microwake=$(cfg smart_microwake))"
    else
      P "  night wakes          : none learned yet (a check of a few minutes after an hour asleep counts)"
    fi
  fi
  _sml="$(grep -m1 '^smooth|' "$_srf")"
  if [ -n "$_sml" ]; then
    _smw="$(echo "$_sml" | sed -n 's/.*watching=\([0-9]*\).*/\1/p')"
    _smt="$(echo "$_sml" | sed -n 's/.*testing=\([0-9]*\).*/\1/p')"
    _smh="$(echo "$_sml" | sed -n 's/.*|helped=\([0-9]*\).*/\1/p')"
    _smn="$(echo "$_sml" | sed -n 's/.*not_helped=\([0-9]*\).*/\1/p')"
    _smp="$(_rget smooth_probes /dev/.asb/state 2>/dev/null)"
    P "  smoothness           : smart_smooth=$(cfg smart_smooth) · apps watched ${_smw:-0}, in a test ${_smt:-0}, helped by headroom ${_smh:-0}, not helped ${_smn:-0} · frame reads ${_smp:-0} since the governor started"
    _slsm="$(sed -n 's/^last_smooth=//p' "$_srf" | head -1)"
    [ -n "$_slsm" ] && NOTE "last smoothness decision: $_slsm"
  fi
  while IFS='|' read -r _c _cx _cck _ccf _crb _clast _clo _chi _cts _csib; do
    [ "$_c" = conf ] || continue
    case "$_cx" in off_*|on_*) : ;; *) continue ;; esac
    [ "${_ccf:-0}" = 0 ] && [ "${_crb:-0}" = 0 ] && [ "${_cck:-0}" = 0 ] && [ "${_csib:-0}" = 0 ] && continue
    _cl="second checks: confirmed ${_ccf:-0}, rolled back ${_crb:-0}"
    [ "${_cck:-0}" = 1 ] && _cl="$_cl, one running now"
    case "$_clast" in ''|-) : ;; *) _cl="$_cl · last verdict $_clast, the setting in force ${_clo}..${_chi} % cheaper than the other (interval)" ;; esac
    [ "${_csib:-0}" = 1 ] && _cl="$_cl · first trial started on the side its sibling situation won"
    P "    $_cx: $_cl"
  done < "$_srf"
  _slast="$(sed -n 's/^last=//p' "$_srf" | head -1)"
  [ -n "$_slast" ] && NOTE "last records decision: $_slast"
else
  P "  Smart records        : no summary yet (written once the governor has loaded them)"
fi
# fix213 (audit K4): the meter itself, probed directly. The summary above only exists
# once the governor has loaded, and its "unavailable / not_moving" note says WHAT the
# recorder decided but not whether the phone even exposes the node - on a coarse-gauge
# device Smart V5 would stay silently blind and the user would never learn why a week of
# Smart taught nothing. Three distinct answers: no node, a node with no usable figure,
# a readable node (then the summary's state says whether it moves over time).
_ccp=/sys/class/power_supply/battery/charge_counter
if [ -r "$_ccp" ]; then
  _ccv="$(cat "$_ccp" 2>/dev/null)"
  case "$_ccv" in
    ''|*[!0-9]*)
      P "  smart meter          : charge_counter reads '${_ccv:-empty}' - the gauge gives no usable figure, so Smart cannot measure power on this device" ;;
    0)
      P "  smart meter          : charge_counter reads 0 - present but not reporting yet; Smart V5 learns once it moves" ;;
    *)
      if [ "${_src:-}" = "ok" ]; then
        P "  smart meter          : charge_counter reads ${_ccv} uAh - the gauge reports, the recorder is measuring"
      else
        NOTE "charge_counter reads ${_ccv} uAh - the node works; if the records above keep saying the meter is unavailable or not moving, send this log to the developer"
      fi ;;
  esac
else
  P "  smart meter          : no charge_counter node on this device - Smart cannot measure power here; the learned settings stay at their shipped values and everything else in Smart still works"
fi
# Smart V7 (V66): cost per app and kind of use, the usual charge, the look-ahead, the profile
# adjustments and the memory bus on quiet screen-off.
_sef=/dev/.asb/smart_energy.txt
if [ -r "$_sef" ]; then
  _sea="$(awk -F'|' '$1 == "app" && NF == 5 { n++; if (n <= 5) printf "%s%s %s min %s mW (%s %%)", (n > 1 ? "; " : ""), $2, $3, $4, $5 }' "$_sef")"
  _seg="$(sed -n 's/^meter|gauge_x100=\(-\{0,1\}[0-9]*\).*/\1/p' "$_sef" | head -1)"
  _sec="$(sed -n 's/^meter|.*|confidence=\([a-z]*\).*/\1/p' "$_sef" | head -1)"
  _sew="$(sed -n 's/^meter|.*|windows=\([0-9]*\).*/\1/p' "$_sef" | head -1)"
  case "$_seg" in
    ''|-1) _seg="the current gauge is not checked against the real drain yet - nothing is credited until it is" ;;
    *) _seg="current gauge x$(awk -v v="$_seg" 'BEGIN { printf "%.2f", v / 100 }') of the real drain, corrected${_sec:+ (confidence $_sec over ${_sew:-?} window(s))}" ;;
  esac
  P "  Smart energy         : smart_energy=$(cfg smart_energy) · $_seg · per app, screen on: ${_sea:-nothing measured yet}"
  _sec="$(awk -F'|' '$1 == "class" && NF == 5 && $3 + 0 >= 0.5 { printf "%s%s %.0fx %s min %s mW", (n++ ? "; " : ""), $2, $3, $4, $5 }' "$_sef")"
  [ -n "$_sec" ] && P "    by kind of use: $_sec"
  _sep="$(sed -n 's/^plug|//p' "$_sef" | head -1)"
  [ -n "$_sep" ] && P "    usual charge: $(echo "$_sep" | tr '|' ' ')"
  case "$(_rget en_budget_plug /dev/.asb/state 2>/dev/null)" in
    1) NOTE "the battery will not last until the usual charge at the current drain - Smart leans to economy" ;;
    -1) NOTE "the battery lasts until the usual charge with room to spare - the low-battery warning lean is not used" ;;
  esac
else
  P "  Smart energy         : no summary yet (smart_energy=$(cfg smart_energy))"
fi
_s7j="${ASB_S7_DIR:-/data/adb/asb/smart7}/journal"
if [ -s "$_s7j" ]; then
  _s7c="$(awk -F'|' 'NF == 8 { n[$8]++; if ($8 == "active") a[$4]++ }
    END { printf "%d active (background budget %d, mobile data %d) · %d undone by ASB · %d left as another component had already changed them", n["active"], a["budget"], a["data"], n["undone"], n["external"] }' "$_s7j")"
  P "  Smart background/data: $_s7c"
  NOTE "\"left as another component had already changed them\": at undo time the app's standby bucket or data restriction was no longer ASB's value, so ASB did not write over it - not an undo by ASB"
fi
P "  Smart V8 look-ahead  : heat in 2 min $(_rget therm_proj_c /dev/.asb/state 2>/dev/null) C (Smart) · Performance lead $(_rget perf_proj_lead_c /dev/.asb/state 2>/dev/null) C, $(_rget perf_proj_early_ticks /dev/.asb/state 2>/dev/null) early tick(s) · kind of use $(_rget en_class /dev/.asb/state 2>/dev/null) · class_auto=$(_rget class_auto /dev/.asb/state 2>/dev/null) (profile_class_auto=$(cfg profile_class_auto)) · Balanced replay $(_rget rec_replay /dev/.asb/state 2>/dev/null) (smart_records_balanced=$(cfg smart_records_balanced)) · smoothness tests skipped for LSPosed-hooked apps $(_rget smooth_lsp_skips /dev/.asb/state 2>/dev/null)"
_ddn="$(_rget ddr_node /dev/.asb/state 2>/dev/null)"
_dds="$(_rget ddr_idle_samples /dev/.asb/state 2>/dev/null)"
case "$_ddn" in
  ''|-) P "  memory bus (DDR)     : no readable DDR clock node - not measured" ;;
  *) if [ "${_dds:-0}" -ge 10 ] 2>/dev/null; then
       P "  memory bus (DDR)     : $_ddn · quiet screen-off: at its lowest step in $(_rget ddr_idle_at_min_pct /dev/.asb/state)% of $_dds reads, average $(_rget ddr_idle_avg_mhz /dev/.asb/state) MHz, lowest $(_rget ddr_min_mhz /dev/.asb/state) MHz (measured only, not steered)"
       NOTE "each read is taken when the governor wakes for its own tick, and the bus is often still up from that wake - an upper bound on the bus clock, not its residency while the phone sleeps"
     else
       P "  memory bus (DDR)     : $_ddn · ${_dds:-0} quiet screen-off read(s) so far (measured only, not steered)"
     fi ;;
esac
_slf=/dev/.asb/smart_lab.txt
if [ -r "$_slf" ]; then
  P "  Smart lab            : smart_lab=$(cfg smart_lab) smart_lab_mem=$(cfg smart_lab_mem) · $(sed -n 's/^now|//p' "$_slf" | head -1 | tr '|' ' ')"
  # Why blocks were not made pairs (since the governor started): their temperatures or charge
  # levels too far apart, or something else (time apart, band, traffic).
  _plx="$(sed -n 's/^pairx|//p' "$_slf" | head -1)"
  if [ -n "$_plx" ]; then
    _plv() { printf '%s\n' "$_plx" | tr '|' '\n' | sed -n "s/^$1=//p" | head -n 1; }
    P "    pairs not made: temperature apart $(_plv temp_delta) · charge apart $(_plv charge_delta) · other (time apart, band, traffic) $(_plv other)"
  fi
  # Smart V8 (U7): the KRILIKD kernel energy counter beside the charge counter in screen-off blocks.
  _kml="$(sed -n 's/^kmeter|//p' "$_slf" | head -1 | tr '|' ' ')"
  [ -n "$_kml" ] && NOTE "lab kernel meter (KRILIKD energy): $_kml - the same battery gauge, split into asleep and awake; it measures a block only when the charge counter file does not move"
  awk -F'|' '$1 == "knob" && (NF == 18 || NF == 20) && $3 != "free" {
      line = sprintf("    %-11s %-8s best: %s", $2, $3, $4)
      if ($3 == "testing") line = line sprintf(" · trying %s, %d pair(s), %+.1f %% so far, ceiling %+.1f pt, jank %+.2f pt, heat %+d dC/h", $5, $6, $7 / 10, $8 / 10, $9 / 100, $10)
      if ($12 > 0) line = line sprintf(" · won %d time(s), last %.1f %% cheaper", $12, $11 / 10)
      if ($14 > 0) line = line sprintf(" · tested again %d time(s) after its cost rose", $14)
      line = line sprintf(" · %d block(s), now %s mW, reference %s mW", $15, $16, $17)
      if ($18 != "-") line = line " · " $18
      if (NF == 20 && $19 != "-") line = line " · last decision: " $19
      if (NF == 20 && $20 >= 0) line = line sprintf(" · re-tested in %d day(s)", $20)
      print line }' "$_slf" | while IFS= read -r _sll; do P "$_sll"; done
  P "    $(sed -n 's/^mem|//p' "$_slf" | head -1 | tr '|' ' ')"
  # Smart V8 (U8): a knob is reopened when its measuring code changed (measure_version), not
  # because the ROM or kernel changed (build: the evidence is kept, only half-pairs are dropped).
  _kvl="$(sed -n 's/^kver|//p' "$_slf" | head -1)"
  if [ -n "$_kvl" ]; then
    _kvr="$(printf '%s' "$_kvl" | tr '|' '\n' | sed -n 's/^reopened_measure_version=//p')"
    _kvb="$(printf '%s' "$_kvl" | tr '|' '\n' | sed -n 's/^build_changed_kept=//p')"
    _kvm="$(printf '%s' "$_kvl" | tr '|' '\n' | sed -n 's/^migrated=//p')"
    P "    measurement versions: $(printf '%s' "$_kvl" | tr '|' '\n' | grep -vE '^(reopened_measure_version|migrated|build_changed_kept)=' | tr '\n' ' ')"
    if [ "${_kvr:-0}" -gt 0 ] 2>/dev/null; then
      NOTE "lab reopen reason: measure_version - ${_kvr} knob(s) reopened at the last start because their measuring code changed"
    elif [ "${_kvb:-0}" = 1 ]; then
      NOTE "lab reopen reason: none - a new build (ROM/kernel) was seen and the evidence was kept (build no longer reopens; a dearer best setting is caught by its cost)"
    else
      NOTE "lab reopen reason: none at the last start$([ "${_kvm:-0}" -gt 0 ] 2>/dev/null && echo " · ${_kvm} knob(s) of an older store took the current measurement version without a reopen")"
    fi
  fi
  _slv="$(awk -F'|' '$1 == "voter" && NF == 4 { s = s (s ? ", " : "") $2 ":" $3 " (" $4 ")" } END { print s }' "$_slf")"
  [ -n "$_slv" ] && P "    bus voters: $_slv"
  P "    cost: lab $(_rget lab_cpu_ms /dev/.asb/state 2>/dev/null || echo ?) ms, energy table $(_rget energy_cpu_ms /dev/.asb/state 2>/dev/null || echo ?) ms of the governor's CPU since it started"
  NOTE "a lab setting wins only at least 3 % cheaper side by side (t >= 2.5) without more ceiling time (+8 pt), janky frames (+1 pt) or faster warming (+15 dC/h); the memory bus is capped only through the CPU's own voters, read back and given back"
else
  P "  Smart lab            : no summary yet (smart_lab=$(cfg smart_lab))"
fi
# Smart V8 (G6): the one gate the records, the lab and new experiments share. While it is set no
# experiment block starts or counts; the lever keeps its decided value.
_nxr="$(_rget no_experiment /dev/.asb/state 2>/dev/null)"
if [ -n "$_nxr" ]; then
  _nxh="$(_rget no_experiment_firmware_hold_s /dev/.asb/state 2>/dev/null)"
  P "  Experiments gate     : no_experiment=$_nxr$([ "$_nxr" = - ] && echo ' (experiments may run)') · ticks held by $(_rget no_experiment_ticks /dev/.asb/state 2>/dev/null | tr -d '"' | tr ',' ' ')$([ "${_nxh:-0}" -gt 0 ] 2>/dev/null && echo " · new firmware: held $((_nxh / 3600)) h more")"
fi
# Smart V8 (G1): the lever contracts - every lever Smart may move, with its six fields.
_lcf="$MODDIR/runtime/asb_lever_contract.tsv"
if [ -r "$_lcf" ]; then
  P "  Lever contracts      : $(awk -F'|' '!/^#/ && NF {
        n++; st[$10]++
        bad = (NF != 10); for (i = 1; i <= NF; i++) if ($i == "" || $i == "-") bad = 1
        if (bad) { m++; mn = mn (mn ? "," : "") $1 }
      } END { printf "%d lever(s): %d active, %d report-only, %d planned · %s", n, st["active"], st["report"], st["planned"], m ? m " incomplete (" mn ")" : "all six fields set (bounds, owner, read-back, rollback, benefit, guards)" }' "$_lcf")"
fi
# Smart V8 stage 2 (U1/G8/A2/U5/R4/R11): situations and recipes, the jank diagnosis by cause, the
# GPU floor per app and the recipe transfer to Battery/Balanced. Written by the governor to
# /dev/.asb/smart_recipes.txt (value:source:confirmed[+migrated][+lab_live]:when:evidence).
_rcf=/dev/.asb/smart_recipes.txt
if [ -r "$_rcf" ]; then
  _rcs="$(sed -n 's/^situation|//p' "$_rcf" | head -1 | tr '|' ' ')"
  _rsm="$(sed -n 's/^rsum|//p' "$_rcf" | head -1)"
  _rv() { printf '%s' "$_rsm" | tr '|' '\n' | sed -n "s/^$1=//p" | head -1; }
  _rml="$(_rv migrated_ts)"
  case "$(_rv load)" in
    0) _rld="loaded" ;; 1) _rld="built from the lab and the records" ;; 2) _rld="unreadable store, rebuilt from the lab and the records" ;; *) _rld="?" ;;
  esac
  P "  Recipes and situations: now $_rcs · $(_rv apps_own) of 8 app(s) with their own recipe ($(_rv apps_confirmed) confirmed) · $(_rv kinds) kind(s) of use with a recipe · $_rld"
  if [ "${_rml:-0}" -gt 0 ] 2>/dev/null; then
    NOTE "recipes taken over from the older stores (G8): $(_rv migrated_lab) lab and $(_rv migrated_records) records verdict(s), marked \"migrated\" - the lab and records files are read, never rewritten"
  fi
  awk -F'|' '$1 == "recipe" {
      line = sprintf("    %-7s %-34s", $2, $3)
      for (i = 4; i <= NF; i++) { split($i, kv, "="); split(kv[2], v, ":"); if (v[2] == "") { line = line " " kv[1] "=" kv[2]; continue }
        line = line sprintf(" %s=%s (%s, %s%s)", kv[1], v[1], v[2], v[3], v[5] > 0 ? ", " v[5] : "") }
      print line }' "$_rcf" | while IFS= read -r _rl; do P "$_rl"; done
  P "    lab slots moved on to the next of the top 8 apps: $(_rv rotated) time(s) · re-checks started from a recipe: $(_rv rechecks)"
  NOTE "lookup ladder: the app's recipe, then its kind of use, then the general one (the twelve cells), then the profile's own value; a lever is set by its usual owner"
  # U5: why the janky windows were janky, per app
  P "  Jank by cause        : $(sed -n 's/^jdtotal|//p' "$_rcf" | head -1 | tr '|' ' ') (janky frame windows since the store began)"
  awk -F'|' '$1 == "jdiag" {
      split($3, w, "="); split($4, j, "="); line = sprintf("    %-34s %s of %s window(s) janky", $2, j[2], w[2]); c = ""
      for (i = 5; i <= 11; i++) { split($i, kv, "="); if (kv[2] > 0) c = c (c ? ", " : "") kv[1] " " kv[2] }
      if (c != "") line = line " · " c
      for (i = 12; i <= NF; i++) { split($i, kv, "=")
        if (kv[1] == "early" && kv[2] != "0/0") line = line " · after a return janky " kv[2]
        if (kv[1] == "lsposed" && kv[2] == "1") line = line " · LSPosed-hooked"
        if (kv[1] == "verdict") line = line " · cause: " (kv[2] == "-" ? "too few windows yet" : kv[2])
        if (kv[1] == "gpu" && kv[2] != "-") line = line " · GPU floor " kv[2] }
      print line }' "$_rcf" | while IFS= read -r _rl; do P "$_rl"; done
  NOTE "smoothness tests held because the jank is not the CPU's: $(_rv smooth_held) · app-switch frame boosts skipped for apps whose jank is their own: $(_rv fb_skipped)"
  _r4l="$(sed -n 's/^r4|//p' "$_rcf" | head -1)"
  _r4v() { printf '%s' "$_r4l" | tr '|' '\n' | sed -n "s/^$1=//p" | head -1; }
  P "  GPU floor per app    : $(_r4v mode) (smart_gpu_floor=$(cfg smart_gpu_floor)) · $(_r4v days) day(s), $(_r4v would) render window(s) counted · tests $(_r4v tests): kept $(_r4v kept), did not help $(_r4v not_helped), stopped by power $(_r4v guard_power) / heat $(_r4v guard_heat) · floor $(_r4v floor_pct) % · now $(_r4v now) %$([ "$(_r4v mode)" = report ] && echo ' · report only: tests after 7 days and 20 render windows')"
  _r11l="$(sed -n 's/^r11|//p' "$_rcf" | head -1)"
  _r11v() { printf '%s' "$_r11l" | tr '|' '\n' | sed -n "s/^$1=//p" | head -1; }
  P "  Recipe transfer      : Battery/Balanced $(_r11v mode) (smart_recipe_transfer=$(cfg smart_recipe_transfer)) · $(_r11v days) day(s), $(_r11v would) wake(s) it would change · acted $(_r11v acted) (lower lift $(_r11v lift), glance $(_r11v glance))$([ "$(_r11v mode)" = report ] && echo ' · report only: acts after 7 days and 50 wakes')"
  NOTE "Battery and Balanced take only a confirmed lift recipe below their own value, never an experiment - as Balanced replays the screen-off setting Smart won"
  _rla="$(sed -n 's/^last=//p' "$_rcf" | head -1)"
  [ -n "$_rla" ] && NOTE "last recipe event: $_rla"
else
  P "  Recipes and situations: no summary yet"
fi
# Evolution Engine (V66 test30, stages 0-3.5): an independent, read-only re-check of the lab's
# experiments under the shipped constitution, on pairs of the current build only. Information
# only: it adds no PASS or FAIL to this report. Numbers are printed only when they parse.
if [ -r "$MODDIR/runtime/asb_evolution.sh" ]; then
  _evo="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_evolution.sh" export 2>/dev/null)"
  if [ -n "$_evo" ]; then
    P "  Evolution check      : $(printf '%s\n' "$_evo" | awk -F= '$1 ~ /^(policy|trust|trust_reason|journal|journal_bad|journal_entries|identity|identity_complete|meter|record|field_aa|holdout)$/ { printf "%s=%s ", $1, $2 }')"
    printf '%s\n' "$_evo" | awk -F'|' 'function num(x) { return x ~ /^-?[0-9]+(\.[0-9]+)?$/ }
      $1 == "ev" && NF == 18 {
        line = sprintf("    %-11s %-21s %s · evidence %s", $2, $14, $15, $17 == "" ? "unknown" : $17)
        if (num($7) && $7 > 0) {
          line = line sprintf(" · %d pair(s) on this build of %s", $7, num($6) ? $6 : "?")
          if (num($8) && num($10)) line = line sprintf(", %+.1f %%, t %.1f", $8 * 100, $10)
        }
        print line }' | while IFS= read -r _evl; do P "$_evl"; done
    printf '%s\n' "$_evo" | awk -F'|' '$1 == "advice" && $3 == "continue" { printf "    suggested (not applied): %s needs about %d more pair(s) on this build\n", $2, $6 }
      $1 == "advice" && $3 == "new_generation" { printf "    suggested (not applied): %s has no pairs proven to be from this build yet\n", $2 }
      $1 == "audit" && NF == 7 { printf "    lab decisions checked: %d promotion(s), %d agreed, %d disputed, %d unconfirmed, %d on another trial or build, %d rejection(s)\n", $2, $3, $4, $5, $6, $7 }' \
      | while IFS= read -r _evl; do P "$_evl"; done
    NOTE "evolution verdicts re-check the lab's measured pairs against rules shipped with ASB; they apply nothing. 'eligible_for_holdout' is not a proven saving: no field A/A or holdout exists yet"
  else
    P "  Evolution check      : unavailable"
  fi
fi
# Evolution Executor (V66 test30, stage 4): the manual A/B/A workflow's state, read from its
# own status (no new collector). Information only: no PASS or FAIL - a missing field run is not
# a fault, and nothing here is a measured saving.
if [ -r "$MODDIR/runtime/asb_evolution_exec.sh" ]; then
  _evx="$(MODDIR="$MODDIR" ASB_EXEC_WAIT_S=0 sh "$MODDIR/runtime/asb_evolution_exec.sh" export 2>/dev/null)"
  if [ -n "$_evx" ]; then
    P "  Evolution executor   : $(printf '%s\n' "$_evx" | awk -F= '$1 ~ /^x_(state|primary_reason|reasons|reason|mode|knob|champion|gen_complete|lab_age_s|aa_state|sel_state|holdout_state|restore_state|restore_src|promo_state|canary|owner|bus_kind|policy)$/ { printf "%s=%s ", substr($1, 3), $2 }')"
    printf '%s\n' "$_evx" | awk -F'|' '$1 == "ctl" && $3 == "0" && ($2 == "start_aa" || $2 == "start_aba") { printf "    %s blocked: %s\n", $2, $4 }
      $1 == "debt" { printf "    evidence debt %s: %s of %s\n", $2, $3, $4 }
      $1 == "hist" { n++; last = sprintf("    last run: %s %s (%s, %s pair(s), restore %s)", $4, $5, $6, $7, $10) } END { if (n) print last }' \
      | while IFS= read -r _evl; do P "$_evl"; done
    # V67-test14: after a check that did not pass the autopilot waits before the next one.
    _evw="$(printf '%s\n' "$_evx" | sed -n 's/^x_auto_wait_s=\([0-9]\{1,8\}\)$/\1/p' | head -n 1)"
    [ "${_evw:-0}" -gt 0 ] 2>/dev/null && P "    autopilot: the next accuracy check starts by itself in $(( (_evw + 1799) / 3600 )) h (the last did not pass; until then the screen-off windows go to the records and the lab)"
    # Live progress of the running experiment (windows the Smart lab measured so far), so a night
    # that measured windows but finished no run still shows what was counted and why not.
    printf '%s\n' "$_evx" | awk -F= '$1 ~ /^x_prog_/ { v[substr($1, 8)] = $2 }
      END { if (v["n"] == "") exit
        printf "    progress: %s of %s planned window(s) kept, %s short, %s not counted%s, %s of %d pair(s)\n", v["kept"], v["n"], v["short"], v["rejected"], (v["reasons"] != "" ? " (" v["reasons"] ")" : ""), v["pairs"], int(v["n"] / 2)
        if (v["last"] == "short" && v["last_dur"] ~ /^[0-9]+$/) printf "    last window: short - ended after %d min (screen on, charger or heat); a window needs 20 min with the screen off, off the charger and not hot, from 20 min after unplugging\n", v["last_dur"] / 60
        else if (v["last"] != "") printf "    last window: %s\n", v["last"] }' \
      | while IFS= read -r _evl; do P "$_evl"; done
    NOTE "evolution executor: experiments run only after an explicit user action, one knob (screen-off memory bus) through its owner; field A/A, holdout and restore proof come from the phone, not from this report"
  else
    P "  Evolution executor   : unavailable"
  fi
fi
# Evolution plan numbers (E2/E11/E15): what each knob needs on this phone, where the screen-off
# blocks went and why they did not begin, the autopilot and the measurement generation. Read
# from the Evolution check's export (it retells the lab's kx/offw/offg/kmode lines), else from
# the lab summary itself. Information only; an older lab without these lines says so once.
_evp_src="${_evo:-}"
printf '%s\n' "$_evp_src" | grep -q -E '^(kx|offw|offg|kmode)[|]' \
  || _evp_src="$(printf '%s\n' "$_evp_src" | grep -E '^(generation|mode|autopilot|confirm_each)='; grep -E '^(kx|offw|offg|kmode)[|]' "${_slf:-/dev/.asb/smart_lab.txt}" 2>/dev/null)"
if printf '%s\n' "$_evp_src" | grep -q -E '^(kx|offw|offg|kmode)[|]'; then
  printf '%s\n' "$_evp_src" | awk -F'|' '
    function n(x) { return x ~ /^-?[0-9]+$/ }
    function pct(x) { return sprintf("%.1f", x / 10) }
    $1 ~ /^generation=/ { g = substr($0, 12) }
    $1 ~ /^autopilot=/ { ap = substr($0, 11) }
    $1 ~ /^confirm_each=/ { ce = substr($0, 14) }
    $1 ~ /^mode=/ { md = substr($0, 6) }
    $1 == "kx" && NF == 12 && $2 ~ /^[a-z0-9_]+$/ {
      st = $3; nk++
      l = sprintf("    %-11s %-12s", $2, st)
      if ($11 == 1) l = l sprintf(" not measurable on this phone (noise ±%s %% from %d self-pair(s); 3 %% would take more than 150 pairs)", pct($6), $5)
      else if (n($4) && $4 > 0) l = l sprintf(" needs ~%d pair(s) for 3 %% (noise ±%s %% from %d self-pair(s))", $4, pct($6), $5)
      else l = l sprintf(" pairs needed: not known yet (%d champion-vs-itself pair(s) so far)", n($5) ? $5 : 0)
      if (st ~ /^(trial|holdout|canary|recheck)$/ && n($8) && $8 >= 0) l = l sprintf(" · median %+.1f %%, %d %% of pairs in favour", $7 / 10, $8)
      if (n($9) && $9 > 0) l = l sprintf(" · stops at %d pairs", $9)
      if (st == "await_engine" && n($12) && $12 >= 0) l = l sprintf(" · waiting for the Evolution check %d s", $12)
      if (st == "await_user" && n($12) && $12 >= 0) l = l sprintf(" · waiting for your confirmation %d s", $12)
      K[nk] = l; next }
    $1 == "offw" || $1 == "offg" || $1 == "kmode" { for (i = 2; i <= NF; i++) { split($i, kv, "="); if (kv[2] ~ /^-?[0-9]+$/) V[$1, kv[1]] = kv[2] + 0; S[$1] = 1 } }
    END {
      gm = g; ge = ""; if (index(g, ":")) { gm = substr(g, 1, index(g, ":") - 1); ge = substr(g, index(g, ":") + 1) }
      print "  Evolution plan       : " (g != "" ? "measurement version " gm (ge != "" ? " (environment " ge ")" : "") : "measurement version not reported") " · mode " (md ~ /^(report|ask|auto)$/ ? md : (((("kmode", "confirm_each") in V ? V["kmode", "confirm_each"] : ce) == 1) ? "ask" : "auto"))
      for (i = 1; i <= nk; i++) print K[i]
      if (S["offw"]) {
        b = V["offw", "begun"]; k = V["offw", "kept"]
        split("short climate no_charge_counter busy traffic out_of_range", W, " "); los = ""
        for (i = 1; i <= 6; i++) if (V["offw", W[i]] > 0) los = los (los ? ", " : "") W[i] " " V["offw", W[i]]
        printf "    screen-off blocks: %d begun, %d kept%s", b, k, (los != "" ? "; lost: " los : "")
        if (V["offw", "bg_n"] > 0 || V["offw", "bg_adjusted"] > 0) printf " · background drift from %d window(s), %d block(s) adjusted", V["offw", "bg_n"], V["offw", "bg_adjusted"]
        if (V["offw", "evo"] > 0) printf " · %d window(s) went to the Evolution check", V["offw", "evo"]
        printf "\n"
      }
      if (S["offg"]) {
        t = V["offg", "ticks"]
        split("charging bus_off records_busy thermal low_battery settling no_voter held", G, " "); why = ""
        for (i = 1; i <= 8; i++) if (V["offg", G[i]] > 0) why = why (why ? ", " : "") G[i] " " (t > 0 ? sprintf("%d %%", V["offg", G[i]] * 100 / t) : V["offg", G[i]] "x")
        if (t > 0) printf "    screen-off ticks a block could start on: %d %% of %d%s\n", V["offg", "ok"] * 100 / t, t, (why != "" ? " · not started because: " why : "")
        else printf "    screen-off ticks a block could start on: none counted yet\n"
      }
      if (S["offw"] && V["offw", "kept"] == 0) {
        if (V["offw", "begun"] == 0 && V["offw", "evo"] > 0) r = "the screen-off time went to the Evolution check (" V["offw", "evo"] " window(s)); see its progress above"
        else if (V["offw", "begun"] == 0) r = (why != "" ? "no screen-off block began (" why ")" : "no screen-off block began yet")
        else r = (los != "" ? "every block that began was lost (" los ")" : "no block was kept yet")
        print "    why 0 pairs off screen: " r
      }
      if (S["kmode"]) printf "    holdouts %d, canary rolled back %d, recheck rolled back %d\n", V["kmode", "holdouts"], V["kmode", "canary_back"], V["kmode", "recheck_back"]
    }' | while IFS= read -r _evl; do P "$_evl"; done
else
  P "  Evolution plan       : no data (this lab build writes no kx/offw/offg/kmode lines)"
fi
# Evolution plan E5/E4/E17/E18/E20/E21: the night experiments, the kernel's sleep/awake split,
# the registry, the goal, launch times and the fleet's hints. Numbers and setting names only: a
# night carries no date here, launch lines no package, and nknob| lines are what the fleet reads.
if [ -r "$MODDIR/runtime/asb_evolution_night.sh" ]; then
  _evn="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_evolution_night.sh" status 2>/dev/null)"
  _evg="$(head -n 1 /data/adb/asb/evolution/goal 2>/dev/null | tr -cd 'a-z')"
  case "$_evg" in balance|performance) : ;; *) _evg=battery ;; esac
  P "  Evolution goal       : ${_evg:-battery}"
  P "  Night experiments    : $(printf '%s\n' "$_evn" | awk -F= '$1 ~ /^(night_on|kernel_energy|nights|need_pairs|stack)$/ { printf "%s=%s ", $1, $2 }')"
  printf '%s\n' "$_evn" | grep -E '^(nplan|nknob|nnight|nskip)[|]' | while IFS= read -r _evl; do P "    $_evl"; done
  # V67-test14: why nights did not count, in words - until now a night marked applied=0 said
  # nothing about the cause, and a plan could stand still for a week unexplained.
  printf '%s\n' "$_evn" | awk -F'|' '$1 == "nskip" {
      n = 0; why = "-"; ch = 0
      for (i = 2; i <= NF; i++) { split($i, p, "="); if (p[1] == "skipped") n = p[2] + 0; if (p[1] == "last") why = p[2]; if (p[1] == "changed") ch = p[2] + 0 }
      w["not_applied"] = "the night ran without its setting in at least one screen-off stretch"
      w["short"] = "under 3 h with the screen off between 00:00 and 06:00"
      w["music"] = "playback for a tenth of the night or more"
      w["no_mobile_data"] = "no mobile data moved, so the LTE switch had nothing to act on"
      w["no_meter"] = "the charge counter gave no reading"
      w["mixed"] = "the setting changed in the middle of the night"
      if (n > 0) printf "    (i) nights of this plan that could not count: %d - the last one: %s\n", n, (why in w) ? w[why] : why
      if (ch) print "    (i) the setting this plan compares against was changed on the phone since: your choice stands at night, and the plan ends and starts over from it at the next close"
    }' | while IFS= read -r _evl; do P "$_evl"; done
  _evw="$(head -n 1 /dev/.asb/evo_night_why 2>/dev/null)"
  case "$_evw" in why=*) _eww="${_evw#why=}"; _eww="${_eww%%\|*}"; _ewt="${_evw##*\|ts=}"
    case "$_ewt" in ''|*[!0-9]*) _ewa=- ;; *) _ewa=$(( ($(date +%s) - _ewt) / 60 )) ;; esac
    case "$_eww" in
      applied) _ewx="the night's setting was applied" ;;
      outside_window) _ewx="outside the night window (18:00-06:00): your own setting" ;;
      setting_changed) _ewx="you changed the setting since the plan was made: your own setting" ;;
      safe_mode) _ewx="Safe mode: your own setting" ;;
      no_plan) _ewx="no night planned: your own setting" ;;
      *) _ewx="not applied ($(printf '%s' "$_eww" | tr -cd 'a-z_'))" ;;
    esac
    P "    (i) last screen-off, $_ewa min ago: $_ewx" ;;
  esac
  _kel="$(grep '^kenergy|' /dev/.asb/evo_night.txt 2>/dev/null | head -n 1)"
  [ -n "$_kel" ] && P "    $_kel"
fi
grep '^klaunch|' "${_slf:-/dev/.asb/smart_lab.txt}" 2>/dev/null | while IFS= read -r _evl; do P "    $_evl"; done
if [ -r "$MODDIR/runtime/asb_evolution.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_evolution.sh" registry 2>/dev/null | awk -F'|' '$1 == "reg" { printf "    reg %-18s %-6s %-9s have=%s\n", $2, $3, $11, substr($12, 6) }' | while IFS= read -r _evl; do P "$_evl"; done
fi
_flt="$MODDIR/runtime/asb_evolution_fleet.tsv"
if [ -r "$_flt" ]; then
  P "  Fleet hints          : $(sed -n 's/^# generated=\([^ ]*\) reports=\([0-9]*\).*/built \1 from \2 report(s)/p' "$_flt" | head -n 1) · $(grep -c '^hint|' "$_flt") hint(s); they only order this phone's own experiments"
fi
# Power Stats HAL (energy counter groundwork, read only): declared in a VINTF manifest, and
# on-device power monitor rails (iio energy_value). Nothing is enabled or read beyond presence.
_psr="${ASB_DIAG_PSROOT:-}"
_psm="$(grep -l -s 'android.hardware.power.stats' "$_psr"/vendor/etc/vintf/manifest.xml "$_psr"/vendor/etc/vintf/manifest/*.xml \
  "$_psr"/odm/etc/vintf/manifest.xml "$_psr"/odm/etc/vintf/manifest/*.xml "$_psr"/system/etc/vintf/manifest.xml "$_psr"/system/etc/vintf/manifest/*.xml 2>/dev/null | head -n 1)"
_psi=0
for _psf in "$_psr"/sys/bus/iio/devices/*/energy_value; do [ -r "$_psf" ] && _psi=$((_psi + 1)); done
if [ -n "$_psm" ] || [ "$_psi" -gt 0 ]; then
  P "  Power Stats HAL      : present ($([ -n "$_psm" ] && echo "declared in ${_psm#"$_psr"}" || echo 'not declared in a VINTF manifest')$([ "$_psi" -gt 0 ] && echo ", ${_psi} iio energy rail device(s)")) - not used by ASB yet (read-only check)"
else
  P "  Power Stats HAL      : not found (no VINTF declaration, no iio energy rails) - read-only check"
fi
# end evolution plan
P "  optional forks       : $(_rget fork_budget_hour /dev/.asb/state 2>/dev/null) this hour (budget 240), $(_rget fork_budget_skips /dev/.asb/state 2>/dev/null) skipped (budget or camera), $(_rget fork_budget_total /dev/.asb/state 2>/dev/null) since start, first-hour probes $(_rget fork_early_probes /dev/.asb/state 2>/dev/null)/60 ($(_rget fork_early_skips /dev/.asb/state 2>/dev/null) skipped) · top-app answers with only a keyboard: $(_rget probe_topapp_keyboard_only /dev/.asb/state 2>/dev/null)"
_scg="$(_rget smart_cold_guard /dev/.asb/state 2>/dev/null)"
[ "$_scg" = 1 ] && NOTE "cold battery under 40 %: Smart holds the CPU peaks down until it warms up or charges (smart_cold_guard=$(cfg smart_cold_guard))"
_scl="$(_rget ses_climate /dev/.asb/state 2>/dev/null)"
case "$_scl" in
  1) NOTE "last session's drain not learned from: the battery was under 5 C" ;;
  2) NOTE "last session's drain not learned from: a cold battery warming or cooling (outdoors/indoors)" ;;
  3) NOTE "last session's drain not learned from: the battery was cooled by its surroundings" ;;
  4) NOTE "last session's drain not learned from: it ran right after the charger" ;;
esac
_tw="$(grep -m1 '^smart_therm_warm_x10=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_tc="$(grep -m1 '^smart_therm_cool_x10=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
# Learned from this device's own median, not hardcoded - a OnePlus 12 and a 15 idle at
# different temperatures, so an absolute threshold would be right for one and wrong for
# the other. 420/380 showing here means not enough buckets have history yet. Zero, empty
# and malformed state are not thermal thresholds and must not be presented as if they were.
case "${_tw:-}" in ''|*[!0-9]*|0) _tw_txt="not learned" ;; *) _tw_txt="$_tw" ;; esac
case "${_tc:-}" in ''|*[!0-9]*|0) _tc_txt="not learned" ;; *) _tc_txt="$_tc" ;; esac
if [ "$_tw_txt" = "not learned" ] || [ "$_tc_txt" = "not learned" ]; then
  NOTE "thermal thresholds (tenths C): warm above ${_tw_txt}, cool below ${_tc_txt} - no usable device-specific history for a missing mark"
else
  NOTE "thresholds in force: warm above ${_tw_txt}, cool below ${_tc_txt} (tenths C, learned from this device)"
  case "${_tw:-0}" in
    420) NOTE "still using fallback thresholds - fewer than 4 buckets have enough history" ;;
  esac
fi
# These two drive the thermal lean added in V62. A bucket with zero here has not reached
# the observation floor yet, which is not a fault - it means the lean is not applied.
#
# Compared against the LEARNED marks, not the 420/380 fallbacks.
#
# The line above prints what the device worked out - warm above 53.9 C on one capture -
# and then this test used 42.0 regardless, so a bucket at 50.3 C was reported as "runs
# warm" while the engine, using the real threshold, treated it as neutral. The report
# contradicted itself two lines apart, and the wrong half is the one people read.
#
# The fallbacks stay as defaults for the case where no learned value is available.
case "${_sb_t:-0}" in
  0) NOTE "no learned thermal history for this bucket yet - lean inactive" ;;
  *) if [ "${_sb_t:-0}" -gt "${_tw:-420}" ] 2>/dev/null; then
       NOTE "-> leaning toward battery (this bucket historically runs warm)"
     elif [ "${_sb_t:-0}" -lt "${_tc:-380}" ] 2>/dev/null; then
       NOTE "-> allowing more headroom (this bucket historically runs cool)"
     else
       NOTE "-> neutral (between the warm and cool marks)"
     fi ;;
esac
NOTE "sessions learned = $(grep -m1 '^smart_sessions_total=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
fi

# Smart V8 (T1): the multitasking metrics the later stages are judged by. Measured only.
SEC "5a2b. MULTITASKING  (do apps come back warm, why they die, how fast and smooth switches are)"
if [ -n "$(_rget mt_ret_30m /dev/.asb/state 2>/dev/null)" ]; then
  for _mtb in 30m 4h 24h; do
    _mtr="$(_rget "mt_ret_$_mtb" /dev/.asb/state)"; _mtw="$(_rget "mt_warm_$_mtb" /dev/.asb/state)"
    _mtc="$(_rget "mt_cold_$_mtb" /dev/.asb/state)"; _mtu="$(_rget "mt_unknown_$_mtb" /dev/.asb/state)"
    _mtp="$(_rget "mt_warm_pct_$_mtb" /dev/.asb/state)"
    P "  warm returns > $(printf '%-4s' "$_mtb")   : ${_mtr:-0} return(s): ${_mtw:-0} warm, ${_mtc:-0} cold, ${_mtu:-0} not known$([ "${_mtp:--1}" -ge 0 ] 2>/dev/null && echo " · ${_mtp} % warm")"
  done
  NOTE "a return is warm when the app's process is older than the switch (it stayed in memory), cold when it started in the last 45 s"
  _mtx="$(_rget mt_exit_scans /dev/.asb/state)"
  if [ "${_mtx:-0}" -gt 0 ] 2>/dev/null; then
    # The cached and freezer classes are -1 until the first pass that counts them.
    _mtxc="$(_rget mt_exit_cached /dev/.asb/state)"; _mtxf="$(_rget mt_exit_freezer /dev/.asb/state)"
    P "  why apps ended       : low memory $(_rget mt_exit_lowmem /dev/.asb/state)$([ "${_mtxc:--1}" -ge 0 ] 2>/dev/null && echo ", too many cached ${_mtxc}, freezer ${_mtxf:-0}"), system $(_rget mt_exit_system /dev/.asb/state), user $(_rget mt_exit_user /dev/.asb/state), crash/ANR $(_rget mt_exit_crash /dev/.asb/state), own exit $(_rget mt_exit_self /dev/.asb/state) · ${_mtx} screen-off pass(es)"
    [ "${_mtxc:--1}" -ge 0 ] 2>/dev/null && NOTE "too many cached = Android's own cached and empty process limits and trims (the limit T7 raises); freezer = a frozen app that could not take a binder call; system = every other kill by the system or the ROM; user = a swipe from recents or a force stop"
  else
    P "  why apps ended       : no screen-off pass yet (Android's exit info is read two minutes into a screen-off, at most every 6 h)"
  fi
  _mtjn="$(_rget mt_jank_samples /dev/.asb/state)"
  if [ "${_mtjn:-0}" -gt 0 ] 2>/dev/null; then
    _mtjp="$(_rget mt_jank_pct_x10 /dev/.asb/state)"
    P "  jank after a return  : $(_rget mt_jank_janky /dev/.asb/state) janky of $(_rget mt_jank_frames /dev/.asb/state) frame(s) ($((_mtjp / 10)).$((_mtjp % 10)) %) over ${_mtjn} return(s), window $(_rget mt_jank_win_ms /dev/.asb/state) ms on average"
  else
    P "  jank after a return  : no sample yet"
  fi
  NOTE "jank after a return is sampled, not exact: Android's frame counters of the app are read about 2 s apart right after the governor sees the return (up to one tick late), at most every 10 min"
  _mtsn="$(_rget mt_switch_n /dev/.asb/state)"
  if [ "${_mtsn:-0}" -gt 0 ] 2>/dev/null; then
    P "  switch time          : median $(_rget mt_switch_med_ms /dev/.asb/state) ms over ${_mtsn} launch(es) · warm $(_rget mt_switch_warm_med_ms /dev/.asb/state) ms ($(_rget mt_switch_warm_n /dev/.asb/state)), cold $(_rget mt_switch_cold_med_ms /dev/.asb/state) ms ($(_rget mt_switch_cold_n /dev/.asb/state))"
  else
    P "  switch time          : no launch logged yet (Android's activity launch times, read in the same screen-off pass)"
  fi
else
  P "  multitasking metrics : none yet (Smart profile, a governor with Smart V8)"
fi
# Smart V8 stage 3: the multitasking levers - memory (R7: working set, compress instead of kill,
# room before a heavy start, memory policy), two apps on screen, background windows, restart
# loops. Report first; the yes is the desk class on Autopilot (cached / background) or smart_memory=2 / smart_background=2.
_mmf=/dev/.asb/smart_memory.txt
if [ -r "$_mmf" ]; then
  _mml() { sed -n "s/^$1|//p" "$_mmf" | head -1; }
  _mmv() { printf '%s' "$1" | tr '|' '\n' | sed -n "s/^$2=//p" | head -1; }
  _mm="$(_mml mem)"; _ma="$(_mml accept)"; _mc="$(_mml cmp)"; _mh="$(_mml heavy)"
  P "  Multitasking levers (stage 3, yes = class cached on Autopilot, smart_cached_procs=$(cfg smart_cached_procs)): $(_mmv "$_mm" mode) (smart_memory=$(cfg smart_memory)) · $(_mmd="$(_mmv "$_mm" days)"; _mmn="$(_mmv "$_mm" need_days)"; case "$_mmd:$_mmn" in *[!0-9:]*|:*|*:|*:0) echo "$_mmd of $_mmn" ;; *) [ "$_mmd" -ge "$_mmn" ] && echo "$_mmn of $_mmn (done)" || echo "$_mmd of $_mmn" ;; esac) report day(s) · RAM $(_mmv "$_mm" ram_gb) GB: working set of $(_mmv "$_mm" ws_size) app(s)"
  [ "$(_mmv "$_mm" mode)" = report ] && NOTE "report only: counts what it would do; after 14 days it acts when the class Cached processes by RAM is on Autopilot (or smart_memory=2); nothing is ever killed"
  _mws="$(awk -F'|' '$1 == "ws" { printf "%s%s (%s, %s)", n++ ? ", " : "", $2, $3, $7 }' "$_mmf")"
  P "  working set          : ${_mws:-empty} · pins: $(_mml pins | tr '|' ' ')"
  NOTE "the working set in force (your pins always; Smart's picks once it acts) is in /data/adb/asb/smart_working_set: background trimming and the restart guard leave it alone, R5 asks before it"
  if [ "$(_mmv "$_mc" krilikd)" = 1 ]; then
    P "  compress cold apps   : $(_mmv "$_mc" gate) · $(_mmv "$_mc" passes) screen-off pass(es): would page out $(_mmv "$_mc" would_apps) app(s), $(( $(_mmv "$_mc" would_kb) / 1024 )) MiB · paged out $(_mmv "$_mc" apps) app(s), $(( $(_mmv "$_mc" kb) / 1024 )) MiB ($(( $(_mmv "$_mc" swap_kb) / 1024 )) MiB more in zram) · guard $(_mmv "$_mc" guard)$([ "$(_mmv "$_mc" hold_until)" != 0 ] && echo " (held until $(_mmv "$_mc" hold_until))")"
    P "  room before heavy    : $(_mmv "$_mh" events) game/camera start(s), $(_mmv "$_mh" passes) pass(es), would page out $(_mmv "$_mh" would_apps) app(s), $(( $(_mmv "$_mh" would_kb) / 1024 )) MiB$(_mhk="$(_mmv "$_mh" kb)"; [ -n "$_mhk" ] && echo " · paged out $(_mmv "$_mh" apps) app(s), $(( _mhk / 1024 )) MiB ($(( $(_mmv "$_mh" swap_kb) / 1024 )) MiB more in zram)")$(_mhs="$(_mmv "$_mh" skip_room)"; [ -n "$_mhs" ] && echo " · skipped ${_mhs} (room already free: a quarter of the RAM available)")"
    _mcl="$(_mml cmplast)"; [ -n "$_mcl" ] && NOTE "last pass: $(printf '%s' "$_mcl" | tr '|' ' ')"
  else
    NOTE "compress instead of kill: hidden - KRILIKD kernel only (stock kernel)"
  fi
  awk -F'|' '$1 == "t5" { printf "    policy %-24s %s\n", $2, $3 " " $4 " " $6 " " $7 " " $8 " " $9 " " $10 }' "$_mmf" | while IFS= read -r _ml; do P "$_ml"; done
  NOTE "memory policy: one knob at a time, day-long blocks of the owner's value (A) and the candidate for this RAM size (B); B is kept only with 5 points more warm returns and no more post-switch jank - smart_dynamic_tune.sh and asb_kernel_controls.sh apply it"
  _mav="$(_mmv "$_ma" verdict)"; _maj="$(_mmv "$_ma" jank_verdict)"
  P "  acceptance (4 h warm returns vs stage 0): stage 0 $(_mmv "$_ma" s0_warm_pct_4h) % of $(_mmv "$_ma" s0_n_4h) · since acting $(_mmv "$_ma" now_warm_pct_4h) % of $(_mmv "$_ma" now_n_4h) · $([ "$_mav" = needs_device_data ] && echo 'needs device data' || echo "$_mav") · post-switch jank $(_mmv "$_ma" s0_jank_x10)/$(_mmv "$_ma" now_jank_x10) (x10) · $([ "$_maj" = needs_device_data ] && echo 'needs device data' || echo "$_maj")"
  P "  guards (G3)          : $(_mml g3table | tr '|' ' ')"
else
  P "  Multitasking levers (stage 3): no summary yet (smart_memory=$(cfg smart_memory))"
fi
_bgf=/dev/.asb/smart_background.txt
if [ -r "$_bgf" ]; then
  _bgl() { sed -n "s/^$1|//p" "$_bgf" | head -1; }
  _bgv() { printf '%s' "$1" | tr '|' '\n' | sed -n "s/^$2=//p" | head -1; }
  _bc="$(_bgl compound)"; _bw="$(_bgl bw)"; _bl="$(_bgl loops)"
  P "  two apps on screen   : now $(_bgv "$_bc" now) $(_bgv "$_bc" apps) (demanding: $(_bgv "$_bc" demanding)) · seen $(_bgv "$_bc" events | tr ',' ' ') · time $(_bgv "$_bc" secs | tr ',' ' ') s · music $(_bgv "$_bc" audio_s) s, navigation $(_bgv "$_bc" nav_s) s · $(_bgv "$_bc" asks) task read(s)"
  NOTE "split screen, a floating window or picture in picture is a situation of its own (multi_window) in the recipes; the window mode comes from one dumpsys read on that switch, at most every 10 min (device check pending)"
  P "  background windows   : $(_bgv "$_bw" mode) (smart_background=$(cfg smart_background), yes = class background on Autopilot, smart_bg_apps=$(cfg smart_bg_apps)) · $(_bgv "$_bw" days) day(s) · now $(_bgv "$_bw" now), applied $(_bgv "$_bw" apply) · guard $(_bgv "$_bw" guard)"
  awk -F'|' '$1 == "bwsec" { printf "    %-18s %s %s %s\n", $2, $3, $4, $5 }' "$_bgf" | while IFS= read -r _ml; do P "$_ml"; done
  NOTE "heavy app in front: background tier at most $(_bgv "$_bw" cap) %; charging with the screen off while an app compile runs: the deep-idle clamp opens to $(_bgv "$_bw" lift) % - never under a thermal cap; the writer applies it, nothing is started"
  P "  restart loops (R5 candidates): source $(_bgv "$_bl" src) · $(_bgv "$_bl" n) app(s) listed, $(_bgv "$_bl" candidates) candidate(s) (at least $(_bgv "$_bl" min) background starts and $(_bgv "$_bl" per_day) a day)"
  awk -F'|' '$1 == "loop" { printf "    %-40s %s background start(s) · %s\n", $2, $3, $6 }' "$_bgf" | while IFS= read -r _ml; do P "$_ml"; done
  NOTE "report only: candidates are handed to R5 (stage 4) in /dev/.asb/smart_r5_candidates; system apps are only shown"
fi

# Smart V8 stage 4: how far Smart may go (report / ask / autopilot), the G4 daily limit, R1 refresh
# ceilings per app, R5 background budget, R6/A4 quiet nights, R9/A8 charging, R8 radio report, and
# the journal of every change (G5) - all read from the authority desk; nothing is changed here.
_aus=""
[ -f "$MODDIR/runtime/asb_smart_authority.sh" ] && _aus="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_smart_authority.sh" status 2>/dev/null)"
if [ -n "$_aus" ]; then
  _auv() { printf '%s\n' "$_aus" | sed -n "s/^$1=//p" | head -1; }
  _aul() { printf '%s\n' "$_aus" | grep "^$1|" | head -1; }
  _auf() { printf '%s' "$1" | tr '|' '\n' | sed -n "s/^$2=//p" | head -1; }
  P "  Smart authority (stage 4): automatic changes in 24 h $(_auv daily_used) of $(_auv daily_limit) (smart_daily_changes, full trust $(_auv trust)) · safe mode $(_auv safe) · learned night $([ "$(_auv night_ready)" = 1 ] && _auv night || echo 'not ready')"
  printf '%s\n' "$_aus" | smart_auth_rows | while IFS= read -r _ml; do P "$_ml"; done
  NOTE "every class reports for its first 14 days whatever it is set to; ask = an Accept/Decline list on the WebUI page \"What Smart changed\"; at most one new automatic change per pass and none while the class is still measuring; your own settings always win"
  _au1="$(_aul au)"
  if [ -n "$_au1" ]; then
    _auo="$(_auf "$_au1" owner)"
    P "  refresh ceiling (R1) : smart_refresh=$(_auf "$_au1" refresh_cfg) · owner $_auo · panel max $(_auf "$_au1" max) Hz, candidate $(_auf "$_au1" candidate) Hz · in force $(_auf "$_au1" choice) $(_auf "$_au1" choice_app) · tests $(_auf "$_au1" tests), kept $(_auf "$_au1" kept), no difference $(_auf "$_au1" no_difference), guards $(_auf "$_au1" guards), undone $(_auf "$_au1" undone), manual changes $(_auf "$_au1" manual)"
    case "$_auo" in
      live) NOTE "the governor only chooses the ceiling (/dev/.asb/smart_refresh_choice); asb_ltpo_touch.sh applies it and restores the peak when the file goes; a video hold of asb_ltpo_video.sh stays its own" ;;
      off) NOTE "R1 off (smart_refresh=0)" ;;
      *) NOTE "R1 cannot act: it needs the touch refresh controller (LTPO on touch, ltpo_force=1) with a lower mode than the panel maximum - shown honestly as $_auo" ;;
    esac
    printf '%s\n' "$_aus" | awk -F'|' '$1 == "r1" { printf "    %-36s %-8s %-14s %s %s %s %s %s\n", $2, $3, $4, $5, $7, $9, $10, $13 }' | head -n 16 | while IFS= read -r _ml; do P "$_ml"; done
  else
    P "  refresh ceiling (R1) : no summary from the governor yet"
  fi
  P "  background apps (R5) : restriction budget $(_auv budget) app(s) · $(printf '%s\n' "$_aus" | grep -c '^g|background|') restricted by Smart · $(printf '%s\n' "$_aus" | grep '^p|' | awk -F'|' '$8 == "pending"' | wc -l | tr -d ' ') proposal(s) waiting"
  NOTE "candidates come from the restart-loop list (T11) and the eternal log's wakelock report; never the working set, system or protected apps; opening the app lifts it, halves the budget and holds it 14 days; asb_smart7.sh applies and restores"
  _aual="$(_auv next_alarm)"; _aunw="$(date +%s 2>/dev/null)"
  case "$_aual$_aunw" in ''|*[!0-9]*) _aual='not known' ;; *) if [ "$_aual" -gt "$_aunw" ]; then _aual="in $(( (_aual - _aunw) / 60 )) min"; else _aual='not known'; fi ;; esac
  P "  night (R6/A4)        : doze_level=$(_auv doze_level) · Smart night Doze $([ "$(_auv doze_night)" = 1 ] && echo 'in force now' || echo 'not in force') · next alarm $_aual (read only on screen-off/charger plug, 30 min apart)"
  _aur6="$(_aul r6)"; _auao="$(_aul aod)"
  [ -n "$_aur6" ] && P "    nights measured ($(_auf "$_aur6" source)): usual $(_auf "$_aur6" nights_base) at $(_auf "$_aur6" uah_h_base) uAh/h · Smart $(_auf "$_aur6" nights_smart) at $(_auf "$_aur6" uah_h_smart) uAh/h"
  [ -n "$_auao" ] && P "    Always-On Display: on $(_auf "$_auao" nights_on) night(s) $(_auf "$_auao" uah_h_on) uAh/h · off $(_auf "$_auao" nights_off) night(s) $(_auf "$_auao" uah_h_off) uAh/h (Smart never switches it off)"
  _auce="$(_auv charge_end)"; case "$_auce" in ''|*[!0-9]*) _auce=none ;; *) _auce="$(printf '%02d:%02d' $((_auce / 60)) $((_auce % 60)))" ;; esac
  P "  charge to wake (R9)  : night_charge_enable=$(_auv night_charge_enable) · hold ends $_auce · lead $(_auv lead) min · early unplugs $(_auv shorts)"
  _aua8="$(_aul a8)"
  [ -n "$_aua8" ] && P "    hours at full charge per week (A8): before $(_auf "$_aua8" full_h_week_before) ($(_auf "$_aua8" days_before) d) · with R9 $(_auf "$_aua8" full_h_week_after) ($(_auf "$_aua8" days_after) d) · night battery $(_auf "$_aua8" night_temp_before)/$(_auf "$_aua8" night_temp_after) C"
  P "  quiet night charge   : supported $(_auv quiet_charge_supported) · window $(_auv quiet_charge_window | grep . || echo none) · $(_auv quiet_charge_check)"
  NOTE "Smart lowers the charge current only inside the learned night until the charge-to-wake top-up, after the live test, while night_quiet_charge is off; the journal shows the written limit against its readback, night temperature is not measured"
  _aur8="$(_aul r8)"
  [ -n "$_aur8" ] && P "  wi-fi / radio (R8)   : report only · $(_auf "$_aur8" screen_off_wifi_passes) screen-off pass(es) on Wi-Fi in $(_auf "$_aur8" days) day(s): power save would apply $(_auf "$_aur8" would_wifi_powersave), LTE $(_auf "$_aur8" would_lte); held by call $(_auf "$_aur8" blocked_call), tethering $(_auf "$_aur8" blocked_tethering); weak signal unmeasured"
  printf '%s\n' "$_aus" | grep '^j|' | tail -n 8 | while IFS='|' read -r _j _js _jt _jk _jp; do P "    journal #$_js $_jk $_jp"; done
  _auj="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_smart_authority.sh" verify 2>/dev/null | tr '\n' ' ')"
  P "  journal (G5)         : ${_auj:-empty}"
else
  P "  Smart authority (stage 4): desk not installed"
fi

# Smart V8 stage 5: goal and proof - the proof of benefit (U10, measured only), the goal's exchange
# rate (U9), the fleet's trial order (U11), the half-hour habits (U4), the unusual day (U12), the
# battery's goal (A3) and the morning (A10). Read from /dev/.asb/smart_goal.txt; nothing is changed.
_s5f=/dev/.asb/smart_goal.txt
if [ -r "$_s5f" ]; then
  _s5l() { grep "^$1|" "$_s5f" | head -1; }
  _s5v() { printf '%s' "$1" | tr '|' '\n' | sed -n "s/^$2=//p" | head -1; }
  _s5x10() { case "$1" in ''|*[!0-9-]*) echo '-' ;; -*) _a=${1#-}; echo "-$((_a / 10)).$((_a % 10))" ;; *) echo "$(($1 / 10)).$(($1 % 10))" ;; esac; }
  _pf="$(_s5l proof)"; _go="$(_s5l goal)"; _fl="$(_s5l fleet)"; _un="$(_s5l unusual)"; _mo="$(_s5l morning)"; _bu="$(_s5l budget)"
  _pfv="$(_s5v "$_pf" verdict)"; _pfn="$(_s5x10 "$(_s5v "$_pf" pct_x10)")"; _pfm="$(_s5x10 "$(_s5v "$_pf" ci_x10)")"; _pfm="${_pfm#-}"
  case "$_pfv" in
    saves|costs) _pft="learned gives $_pfn % ± $_pfm a day" ;;
    no_difference) _pft="learned gives no difference from zero ($_pfn % ± $_pfm a day)" ;;
    *) _pft="learned gives: needs device data ($(_s5v "$_pf" pairs) of $(_s5v "$_pf" need_pairs) comparisons)" ;;
  esac
  [ "$(_s5v "$_pf" state)" = off ] && _pft="off (smart_proof=0)"
  P "  Smart goal and proof (stage 5)"
  P "  proof (U10)          : $_pft"
  P "    state $(_s5v "$_pf" state) · holdouts $(_s5v "$_pf" holds) · pending $(_s5v "$_pf" pending) · not counted $(_s5v "$_pf" invalid), unpaired $(_s5v "$_pf" unpaired) · one in $(_s5v "$_pf" every) session(s) · unit $(_s5v "$_pf" unit)"
  NOTE "about every 20th screen-on session runs on the default recipes and is paired with the learned sessions of the same kind around it (6 h); the figure is measured energy, never assumed; never on an unusual day, in a no-experiment state or under a thermal limit (one appearing ends the holdout)"
  P "  goal (U9)            : smart_goal=$(_s5v "$_go" value) · lean $(_s5v "$_go" lean_x1000)/1000 · worth in % power x100: launch $(_s5v "$_go" rate_launch_x100), jank $(_s5v "$_go" rate_jank_x100), heat $(_s5v "$_go" rate_heat_x100), at ceiling $(_s5v "$_go" rate_press_x100) · may cost $(_s5v "$_go" power_allow_x1000)/1000 more power · goal-score wins $(_s5v "$_go" score_wins) of $(_s5v "$_go" score_candidates) (last $(_s5v "$_go" last)) · warm returns: needs device data"
  P "  fleet hints (U11)    : $(_s5v "$_fl" hints) hint(s), match $(_s5v "$_fl" match) · moved first $(_s5v "$_fl" moved_first), later $(_s5v "$_fl" moved_later) · trial order only, never applied without a local check"
  awk -F'|' '$1 == "habit" { o = "    habit"; for (i = 2; i <= NF; i++) o = o " " $i; print o }' "$_s5f" | while IFS= read -r _ml; do P "$_ml"; done
  NOTE "habits stay shadow until their half-hour predictions hit often enough; then: background work finishes before a heavy session, no experiment starts in a commute half hour (a stretch of at most 2 h on mobile data without Wi-Fi, 6 h of them a day: road= counts those; mobile data all day is not a commute and holds nothing), a long day away from the charger starts saving earlier; weak signal is not measured (needs device data)"
  P "  unusual day (U12)    : today $(_s5v "$_un" today) ($(_s5v "$_un" why)) · hog $(_s5v "$_un" hog) · screen-off drain $(_s5v "$_un" offdrain_x100) vs usual $(_s5v "$_un" norm_x100) (%/h x100, $(_s5v "$_un" norm_days) day(s)) · held $(_s5v "$_un" held), guard $(_s5v "$_un" guard) · smart_unusual=$(_s5v "$_un" level)"
  P "  battery goal (A3)    : source $(_s5v "$_bu" source) · need $(_s5v "$_bu" need_min) min, left $(_s5v "$_bu" left_min) min · lean $(_s5v "$_bu" lean_x1000)/1000 (steps up $(_s5v "$_bu" steps_up), down $(_s5v "$_bu" steps_down)) · last until $(_s5v "$_bu" until) · checked every $(_s5v "$_bu" check_s) s"
  P "  morning (A10)        : learned wake $(_s5v "$_mo" wake) · window now $(_s5v "$_mo" window) · trusted $(_s5v "$_mo" trusted) (right in $(_s5v "$_mo" hit3)% of $(_s5v "$_mo" scored) morning guess(es), top 3) · apps $(_s5v "$_mo" apps)"
  [ -r /dev/.asb/smart_morning_prefetch.txt ] && P "    last prefetch: $(head -n 1 /dev/.asb/smart_morning_prefetch.txt)"
  NOTE "morning prep reads the launcher and up to 3 morning apps into the file cache on the charger before the wake (never starts an app), after the quiet night window"
else
  P "  Smart goal and proof (stage 5): no summary from the governor yet"
fi
_s6f=/dev/.asb/smart_heat.txt
if [ -r "$_s6f" ]; then
  _s6l() { grep "^$1|" "$_s6f" | head -1; }
  _s6v() { printf '%s' "$1" | tr '|' '\n' | sed -n "s/^$2=//p" | head -1; }
  _s6c() { case "$1" in ''|*[!0-9-]*) echo '-' ;; -*) echo '-' ;; *) echo "$(($1 / 10)).$(($1 % 10)) C" ;; esac; }
  _th="$(_s6l thermal)"; _zr="$(_s6l zram)"; _ca="$(_s6l cached)"; _wa="$(_s6l warm)"
  P "  Smart games, heat and kernel (stage 6)"
  _bm="$(_s6v "$_th" budget_min)"
  case "$_bm" in holds) _bt="holds (no rise)" ;; unknown|'') _bt="unknown (needs five minutes with the screen on)" ;; *) _bt="$_bm min to the veto line" ;; esac
  P "  environment (A7)     : $(_s6v "$_th" env) · resting battery $(_s6c "$(_s6v "$_th" rest_dc)") vs norm $(_s6c "$(_s6v "$_th" norm_dc)") · pre-lean $(_s6v "$_th" shift_c) C earlier · hot day $(_s6v "$_th" heat_day) ($(_s6v "$_th" heat_days) so far)"
  P "  thermal budget (A7)  : $_bt · $(_s6v "$_th" sensor) $(_s6c "$(_s6v "$_th" now_dc)") of $(_s6c "$(_s6v "$_th" line_dc)") · rise $(awk -v v="$(_s6v "$_th" rise_x10)" 'BEGIN { if (v ~ /^-?[0-9]+$/) printf "%.2f", v / 100; else printf "-" }') C a minute · rest of the session $(_s6v "$_th" left_min) min · short $(_s6v "$_th" short)"
  P "  game point (A6/R10)  : smart_thermal_point=$(_s6v "$_th" level) · in front $(_s6v "$_th" game) (usual $(_s6v "$_th" len_min) min from $(_s6v "$_th" len_src)) · lower now $(_s6v "$_th" lower) step(s) · sessions $(_s6v "$_th" sessions), cut by the veto $(_s6v "$_th" vetoes), moves $(_s6v "$_th" points), guards $(_s6v "$_th" guards), would $(_s6v "$_th" would)"
  awk -F'|' '$1 == "game" { o = "    game " $2; for (i = 3; i <= NF; i++) o = o " " $i; print o }' "$_s6f" | head -n 12 | while IFS= read -r _ml; do P "$_ml"; done
  NOTE "per game: l<point>=sessions:vetoes:drops 1st half:drops 2nd half (x1000):mean fps x10:peak dC; a point only lowers the CPU and GPU ceilings (8 % a step), never under a floor; the thermal veto always wins; verdict fewer_drops_same_average needs 3 sessions at the point and 3 at the profile's own ceiling"
  case "$(_s6v "$_zr" supported)" in
    1) _zt="supported (secondary $(_s6v "$_zr" algo))" ;;
    *) _zt="hidden ($(_s6v "$_zr" why), kernel $(_s6v "$_zr" kernel))" ;;
  esac
  P "  night zram (T6)      : $_zt · smart_zram_recomp=$(_s6v "$_zr" level) · granted $(_s6v "$_zr" granted) · guard $(_s6v "$_zr" guard)"
  [ -s /data/adb/asb/smart_auth/zram_hist ] && P "    last night: $(tail -n 1 /data/adb/asb/smart_auth/zram_hist)"
  _cht=""
  if [ -f /data/adb/asb/smart_auth/cached_hidden ]; then
    # does_not_hold|<time>|value=<asked>|seen=<what the system put back>[|fp=<ROM build>]
    _chl="$(head -n 1 /data/adb/asb/smart_auth/cached_hidden 2>/dev/null)"
    _chs="$(printf '%s' "$_chl" | tr '|' '\n' | sed -n 's/^seen=//p' | head -n 1)"
    _chv="$(printf '%s' "$_chl" | tr '|' '\n' | sed -n 's/^value=//p' | head -n 1)"
    _chw="$(printf '%s' "$_chl" | cut -d'|' -f2)"
    case "$_chw" in ''|*[!0-9]*) _chw="" ;; *) _chw="$(date -d "@$_chw" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$_chw")" ;; esac
    _cht=" · HIDDEN: the system put back ${_chs:-its own value} over ${_chv:-ours}${_chw:+ on $_chw} (does not hold), the original is back"
    case "$_chl" in *'|fp='*) _cht="$_cht; another ROM build gets one fresh try" ;; esac
  fi
  case "$(_s6v "$_ca" choice)" in
    ''|0) _cct="nothing to change ($(_s6v "$_ca" why))" ;;
    *) _cct="$(_s6v "$_ca" choice) for this RAM ($(_s6v "$_ca" why))" ;;
  esac
  P "  cached procs (T7)    : $_cct · smart_cached_procs=$(_s6v "$_ca" level) · granted $(_s6v "$_ca" granted) · guard $(_s6v "$_ca" guard)$_cht"
  [ -s /data/adb/asb/smart_auth/cached_state ] && P "    applied: $(head -n 1 /data/adb/asb/smart_auth/cached_state)"
  case "$(_s6v "$_wa" verdict)" in
    faster|slower|no_difference) _wv="cold starts after a prefetch $(_s6v "$_wa" after_ms) ms (n=$(_s6v "$_wa" after_n)) vs other $(_s6v "$_wa" other_ms) ms (n=$(_s6v "$_wa" other_n)): $(_s6v "$_wa" verdict)" ;;
    *) _wv="needs launch data ($(_s6v "$_wa" after_n) after / $(_s6v "$_wa" other_n) other cold starts, 5 each)" ;;
  esac
  P "  warm start (T10)     : smart_warm_start=$(_s6v "$_wa" level) · prediction trusted $(_s6v "$_wa" trusted) · runs $(_s6v "$_wa" runs) (apps $(_s6v "$_wa" apps)), would $(_s6v "$_wa" would) · granted $(_s6v "$_wa" granted) · guard $(_s6v "$_wa" guard) · last $(_s6v "$_wa" last)"
  P "    effect: $_wv"
  NOTE "warm start reads the files of the 2-3 apps the trusted next-app prediction names into the file cache on screen-on or on the charger; it never starts an app"
else
  P "  Smart games, heat and kernel (stage 6): no summary from the governor yet"
fi

SEC "5a3. BATTERY BEHAVIOUR  (the governor-owned switches)"
# Is the governor actually quiet while the screen is off?
#
# The awake share is the number that matters and it is not visible anywhere else. Two field
# captures on BALANCED showed idle at 83% awake and charging-idle at 100%, against a <5%
# target - the profile ran full sensor polling with the anti-clamp armed because its plan
# branch never looked at the screen. Print the plan so the next report answers this on its
# own instead of needing a full-day capture.
_pl_cls="$(grep -E '^plan_class=' /dev/.asb/state 2>/dev/null | head -1 | sed 's/.*=//')"
_pl_deep="$(grep -E '^plan_deep=' /dev/.asb/state 2>/dev/null | head -1 | sed 's/.*=//')"
_pl_ac="$(grep -E '^plan_ac=' /dev/.asb/state 2>/dev/null | head -1 | sed 's/.*=//')"
# screen_on is not in the state file; read the display the way metrics does.
_pl_scr="$(cat /sys/kernel/oplus_display/panel_power_status 2>/dev/null | head -1)"
case "$_pl_scr" in 1|2) _pl_scr=1 ;; 0) _pl_scr=0 ;; *) _pl_scr="" ;; esac
# OnePlus 15 has no panel_power_status node, so the plan line read "screen_on=?" on every
# report from it. The governor's own status JSON (a line of the state file) carries what
# its screen detector decided - the uevent/key/dumpsys chain - so use that answer.
# The state file's own "screen=" line (fix113): fix95 grepped the "screen" key of the status
# JSON, which comes from `asb status` and is never in this file, so the line kept "?".
[ -z "$_pl_scr" ] && _pl_scr="$(grep -m1 '^screen=[01]$' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
[ -z "$_pl_scr" ] && [ -x "$MODDIR/bin/asb" ] && \
  _pl_scr="$("$MODDIR/bin/asb" status 2>/dev/null | head -1 | grep -o '"screen":[01]' | head -1 | cut -d: -f2)"
if [ -n "$_pl_cls" ]; then
  # Compare the configured point with actual live CPU sensors, not with hardware
  # trip/setpoint zones. On this OP15, `cpu-hw-trip-*` is a constant 95C shutdown
  # threshold, not a measurement; treating it as idle temperature created a false FAIL.
  _tp_set="$(cfg sustained_temp_enter)"
  _tp_now=0
  _tp_n=0
  for _tz in /sys/class/thermal/thermal_zone*; do
    _tt="$(cat "$_tz/type" 2>/dev/null)"
    case "$_tt" in *cpu*|*CPU*) : ;; *) continue ;; esac
    case "$_tt" in *trip*|*limit*|*shutdown*|*crit*|*alarm*) continue ;; esac
    _tv="$(cat "$_tz/temp" 2>/dev/null)"
    case "$_tv" in ''|*[!0-9]*) continue ;; esac
    [ "$_tv" -gt 1000 ] && _tv=$(( _tv / 1000 ))
    # Values outside plausible live CPU sensor range are setpoints/faults, not
    # evidence that a 40..70C throttle slider is permanently active.
    [ "$_tv" -lt 20 ] && continue
    [ "$_tv" -gt 85 ] && continue
    _tp_n=$((_tp_n + 1))
    [ "$_tv" -gt "$_tp_now" ] && _tp_now="$_tv"
  done
_tp_up="$(cut -d. -f1 /proc/uptime 2>/dev/null)"
case "$_tp_up" in ''|*[!0-9]*) _tp_up=99999 ;; esac
case "$_tp_set" in
  ''|*[!0-9]*) : ;;
  *)
    if [ "$_tp_now" -gt 0 ] && [ "$_tp_set" -lt "$_tp_now" ]; then
      # A manual point is the user's own informed choice: the phone being above it right
      # now is the clamp doing exactly what was asked, not a value ASB got wrong - WARN,
      # not FAIL. FAIL stays for the auto/smart path, where ASB picked the point itself.
      if [ "$(cfg sustained_temp_mode)" = "manual" ]; then
        P "  [WARN] throttle point below live CPU sensor (manual ${_tp_set}C, live ${_tp_now}C)"
        NOTE "  manual threshold, so the sustained clamp engaging is the requested behaviour."
        NOTE "  Raise the point or switch the mode to auto if the clamp is not what you want."
        if [ "${_tp_up:-99999}" -lt 600 ] 2>/dev/null; then NOTE "  phone booted ${_tp_up:-?}s ago: post-boot dexopt/indexing heat, not a steady-state reading - re-check after ~10 min."; fi
      elif [ "${_pl_scr:-}" = "0" ]; then
      V "  throttle point below live CPU sensor with the screen off" "point >= ${_tp_now}C" "${_tp_set}C" eq
      NOTE "  a real CPU sensor is above the selected point while the screen is off; the sustained clamp holds at rest."
      NOTE "  Check what keeps the phone busy or warm before raising the threshold."
      if [ "${_tp_up:-99999}" -lt 600 ] 2>/dev/null; then NOTE "  phone booted ${_tp_up:-?}s ago: post-boot dexopt/indexing heat, not a steady-state reading - re-check after ~10 min."; fi
      else
      NOTE "throttle point ${_tp_set}C vs hottest live CPU sensor ${_tp_now}C with the screen on - load (this report included) heats the cores, and the sustained clamp engaging above the point is its intended behaviour, not a failed setting"
      fi
    elif [ "$_tp_now" -gt 0 ] && [ "$_tp_set" -eq "$_tp_now" ]; then
      NOTE "throttle point ${_tp_set}C equals live CPU max ${_tp_now}C across ${_tp_n} sensor(s) - boundary observed, not a failure"
      NOTE "  Equality is a transition edge; the operational policy remains strict-above to avoid threshold chatter."
    else
      NOTE "throttle point ${_tp_set}C vs live CPU max ${_tp_now}C across ${_tp_n} sensor(s) - headroom ok"
    fi
    ;;
esac
NOTE "governor plan: class=$_pl_cls deep_sleep=${_pl_deep:-?} anti_clamp=${_pl_ac:-?} screen_on=${_pl_scr:-?}"
  if [ "$_pl_scr" = "0" ] && [ "$_pl_deep" = "0" ]; then
    NOTE "  screen is OFF but the plan is not the quiet one - expect a 5s tick and full polling"
  fi
fi
# These live in governor.conf and are read by the native governor, which reloads only on
# command. A value here that the governor has not picked up looks applied and is not -
# the single most common way a setting appears to do nothing.
NOTE "auto_battery = $(cfg auto_battery_enable)  ·  charge_aware = $(cfg charge_aware_enable)"
if [ "$(cfg sustained_temp_mode)" = manual ] && [ "$(cfg sustained_temp_user_override)" != 1 ]; then
  P "  [WARN] throttle mode is manual but sustained_temp_user_override=$(cfg sustained_temp_user_override): on Smart/Balanced/Performance the profile preset still wins over the slider (republished at boot)"
fi
# Gauge scale: what current_now integrates to against the falling SOC, screen-on only.
_csx="$(_rget current_scale_x100 /dev/.asb/state)"; _csn="$(_rget current_scale_windows /dev/.asb/state)"
case "${_csx:--1}" in
  ''|-1|*[!0-9]*) NOTE "battery current gauge: scale not measured yet (needs 5% of screen-on discharge)" ;;
  *) NOTE "battery current gauge: current_now integrates to x$((_csx / 100)).$(printf '%02d' $((_csx % 100))) of the SOC-derived drain (${_csn:-0} window(s), screen-on)"
     if [ "$_csx" -lt 80 ] || [ "$_csx" -gt 125 ]; then
       # owner log 14.12: this line said "needs validation" while Smart energy (5a2) already
       # measured the same ratio with high confidence and corrected its figures by it.
       if grep -q '^meter|gauge_x100=[0-9].*|confidence=high' /dev/.asb/smart_energy.txt 2>/dev/null; then
         NOTE "-> a gauge that reads off scale on this phone; Smart measured the ratio and corrects its power figures by it (Smart energy, section 5a2)"
       else
         NOTE "-> discrepancy needs validation: sampling, gauge scale, capacity and SOC rounding can affect this ratio"
       fi
     fi ;;
esac
NOTE "cool_gaming = $(cfg cool_gaming)  ·  suppress_gaming_on_battery = $(cfg bat_suppress_gaming)"
NOTE "night_quiet = $(cfg night_quiet_enable)  ·  bg_trim = $(cfg BG_TRIM_LEVEL)"
NOTE "throttle mode = $(cfg sustained_temp_mode) at $(cfg sustained_temp_enter)°C"
if [ "$(cfg sustained_temp_mode)" = stock ]; then
  case "$(_rget SOURCE "$_stock_thermal")" in
    passive_trip_point) NOTE "  Stock: the phone's own trip point caps every profile (Balanced/Smart $(cfg balanced_sustained_temp_enter)°C, Performance $(cfg perf_sustained_temp_enter)°C when that is lower)" ;;
    *) NOTE "  Stock changes nothing here: this phone publishes no CPU trip point, so each profile keeps its own (Balanced/Smart $(cfg balanced_sustained_temp_enter)°C, Performance $(cfg perf_sustained_temp_enter)°C, Battery $(cfg sustained_temp_enter)°C)" ;;
  esac
fi
# The governor does not publish this key in its state file, so there is nothing to compare
# against - checked rather than assumed. What CAN be verified is that the governor read
# the config at all: it logs the reload, and a config newer than the last reload means the
# value on screen is not the one in force.
_conf_mtime="$(stat -c %Y /data/adb/modules/AutoSystemBoost/config/governor.conf 2>/dev/null)"
_gov_start="$(stat -c %Y /dev/.asb/governor.pid 2>/dev/null)"
if [ -n "$_conf_mtime" ] && [ -n "$_gov_start" ]; then
  if [ "$_conf_mtime" -gt "$_gov_start" ] 2>/dev/null; then
    # The governor now reloads governor.conf by itself when the file changes, so this is
    # a timing note, not an instruction. Telling the user to reload by hand after that
    # was fixed would send them chasing a problem that resolves within one tick.
    NOTE "governor.conf changed after the governor started - it reloads automatically within a tick; reboot only if a value still looks unapplied a minute later"
  else
    NOTE "governor started after the last config edit - its values are current"
  fi
fi
[ -f /data/adb/asb/auto_battery_origin ] \
  && NOTE "auto-battery is currently active - will return to $(cat /data/adb/asb/auto_battery_origin 2>/dev/null) when charged"
if [ "$(cfg night_charge_enable)" = 1 ] || [ -f /data/adb/asb/night_charge.status ]; then
  _ncs=""
  [ -n "$MODDIR" ] && [ -f "$MODDIR/runtime/asb_night_charge.sh" ] && _ncs="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_night_charge.sh" status 2>/dev/null)"
  # Effective enabled/source from the script: Smart can enable it while the config key says 0.
  NOTE "night charge: enabled=$(printf '%s\n' "$_ncs" | sed -n 's/^enabled=//p' | head -n 1) source=$(printf '%s\n' "$_ncs" | sed -n 's/^source=//p' | head -n 1) (config night_charge_enable=$(cfg night_charge_enable)) state=$(printf '%s\n' "$_ncs" | sed -n 's/^state=//p' | head -n 1) interface=$(printf '%s\n' "$_ncs" | sed -n 's/^interface=//p' | head -n 1) window=$(printf '%s\n' "$_ncs" | sed -n 's/^window=//p' | head -n 1)"
  for _ncn in /sys/class/power_supply/battery/charge_control_end_threshold \
              /sys/class/power_supply/battery/charging_enabled /sys/class/oplus_chg/battery/mmi_charging_enable \
              /sys/class/power_supply/battery/mmi_charging_enable; do
    if [ -e "$_ncn" ]; then
      NOTE "  charge control node $_ncn = $(head -c 16 "$_ncn" 2>/dev/null | tr -d '\r\n' | tr -cd 'A-Za-z0-9 _.-')"
    else
      NOTE "  charge control node $_ncn: absent"
    fi
  done
fi

SEC "5a3b. THERMAL SOURCE PROVENANCE  (which sensor controls the governor)"
_tcs="$(_rget thermal_control_source /dev/.asb/state | tr -d '\"')"
_tcz="$(_rget thermal_control_zone /dev/.asb/state)"
_tconf="$(_rget thermal_source_confidence /dev/.asb/state)"
_trej="$(_rget thermal_rejected_type /dev/.asb/state | tr -d '\"')"
_traw="$(_rget thermal_rejected_raw /dev/.asb/state)"
_sq="$(_rget startup_quarantined /dev/.asb/state)"
if [ -z "$_tcs" ] && [ ! -s /dev/.asb/state ] && [ "$(cat "$MODDIR/current_profile" 2>/dev/null)" = "stock" ]; then
  NOTE "control source: none - Stock profile, the governor is stopped and the ROM's thermal service alone decides"
else
NOTE "control source: ${_tcs:-unknown}  zone: ${_tcz:--1}  confidence: ${_tconf:-0}/2"
case "${_tconf:-0}" in
  2) if [ "$(_rget thermal_conf_promotions /dev/.asb/state)" -gt 0 ] 2>/dev/null; then
       NOTE "-> cross-checked against CPU peers (confirmed after boot - at discovery the cores still disagreed)"
     else
       NOTE "-> cross-checked against CPU peers"
     fi ;;
  1) NOTE "-> LOW confidence: derived fallback or source not peer-validated (re-checked every 30 s; each load-driven state change waits one extra tick meanwhile)" ;;
  *) NOTE "-> uninitialized or unavailable" ;;
esac
fi
if [ -n "$_trej" ]; then
  NOTE "rejected source: $_trej (raw=${_traw:-?}; raw is not displayed as degrees because scale may differ)"
fi
case "$(_rget surface_source /dev/.asb/state)" in
  zone)  NOTE "surface (body) temperature: dedicated zone (sys-therm)" ;;
  zone_pinned)
    if [ "$(_rget surface_pin_boot /dev/.asb/state)" = 1 ]; then
      NOTE "surface (body) temperature: board_temp - the dedicated zone ($(_rget surface_zone_type /dev/.asb/state)) sits at $(_rget surface_pin_c /dev/.asb/state) C whatever the board does; known from an earlier boot, it counts again if it moves 3 C"
    else
      NOTE "surface (body) temperature: board_temp - the dedicated zone ($(_rget surface_zone_type /dev/.asb/state)) stayed at $(_rget surface_pin_c /dev/.asb/state) C while the board moved 4 C or more; remembered for the next boots, it counts again if it moves 3 C"
    fi ;;
  board) NOTE "surface (body) temperature: board_temp zone" ;;
  skin)  NOTE "surface (body) temperature: shell sensor - this phone has no sys-therm/board zone, so the shell reading stands in" ;;
  none)  NOTE "surface (body) temperature: NOT AVAILABLE - surface-based heat trims cannot engage on this phone" ;;
esac
if [ "${_sq:-0}" -gt 0 ] 2>/dev/null; then
  NOTE "startup quarantine: $_sq sample(s) excluded from Smart learning during boot settle"
fi
_txn=/data/adb/asb/config_last_txn
if [ -r "$_txn" ]; then
  NOTE "last config transaction: class=$(_rget result_class "$_txn") reason=$(_rget reason "$_txn" | tr -cd "A-Za-z0-9_ .:=-" | cut -c1-120) key=$(_rget key "$_txn") pre_epoch=$(_rget pre_epoch "$_txn") post_epoch=$(_rget post_epoch "$_txn") reload=$(_rget reload_accepted "$_txn") recovery=$(_rget recovery "$_txn") lock_owner=$(_rget lock_owner "$_txn") lock_owner_state=$(_rget lock_owner_state "$_txn") lock_age=$(_rget lock_age "$_txn") lock_recovered=$(_rget lock_recovered "$_txn")"
else
  NOTE "last config transaction: none recorded yet"
fi
_install_state=/data/adb/asb/last_install_state
if [ -r "$_install_state" ]; then
  NOTE "last install: config=$(_rget config_mode "$_install_state") source=$(_rget config_source "$_install_state") keys=$(_rget config_keys "$_install_state") module=$(_rget module_version "$_install_state") profiles=$(_rget named_profiles "$_install_state") learning=$(_rget smart_learning "$_install_state") snapshot=$(_rget snapshot_state "$_install_state")"
else
  NOTE "last install: no migration record (older installation or first boot not completed)"
fi
# Installer details (V66): the technical lines the installer keeps off the phone's screen and
# the time each install section started (common/install.sh asb_detail).
if [ -s /data/adb/asb/install_details.log ]; then
  NOTE "install details (last install):"
  head -n 60 /data/adb/asb/install_details.log 2>/dev/null | while IFS= read -r _idl; do P "    $_idl"; done
fi
# Config guard (V66 test39): how far the live settings are from the defaults, what the
# snapshot and the newest pre-update backup hold, and the last automatic restore.
if [ -f "$MODDIR/runtime/asb_config_guard.sh" ]; then
  _cg="$(ASB_GUARD_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_config_guard.sh" status 2>/dev/null)"
  _cg_l="$(printf '%s\n' "$_cg" | sed -n 's/^last_action=//p')"
  NOTE "config guard: changed=$(printf '%s\n' "$_cg" | sed -n 's/^current_changed=//p') snapshot=$(printf '%s\n' "$_cg" | sed -n 's/^snapshot_changed=//p') backup=$(printf '%s\n' "$_cg" | sed -n 's/^backup_changed=//p') backups=$(printf '%s\n' "$_cg" | sed -n 's/^backups=//p') last=${_cg_l:-none}$( [ -n "$_cg_l" ] && printf ' count=%s why=%s' "$(printf '%s\n' "$_cg" | sed -n 's/^last_count=//p')" "$(printf '%s\n' "$_cg" | sed -n 's/^last_why=//p')")"
  # V67-test6: a restore stays in the state file for good, so every later report warned about it.
  # A warning for one from this boot; an older one is said with its date.
  if [ "$_cg_l" = restored ]; then
    _cg_t="$(printf '%s\n' "$_cg" | sed -n 's/^last_ts=//p')"; case "$_cg_t" in ''|*[!0-9]*) _cg_t=0 ;; esac
    _cg_n="$(printf '%s\n' "$_cg" | sed -n 's/^last_count=//p')"
    if [ "$_cg_t" -ge $(( $(date +%s) - $(cut -d. -f1 /proc/uptime) - 60 )) ] 2>/dev/null; then
      P "  [WARN] settings had dropped to the defaults - the config guard restored $_cg_n of them at boot"
    else
      NOTE "  that restore was on $(date -d "@$_cg_t" '+%d.%m %H:%M' 2>/dev/null || echo "$_cg_t"): $_cg_n settings had dropped to the defaults and were put back; nothing was lost since"
    fi
  fi
  unset _cg _cg_l _cg_t _cg_n
fi
# How the last update took effect (V66 test36, runtime/asb_update_apply.sh): live without a
# restart, waiting for a quick userspace restart or a reboot, applied by one, or failed - and why.
if [ -f "$MODDIR/runtime/asb_update_apply.sh" ]; then
  NOTE "last update: $(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_update_apply.sh" status --line 2>/dev/null | head -n 1)"
else
  NOTE "last update: no update-apply helper in this build"
fi

SEC "5a4. SUSPEND  (is the phone actually sleeping?)"
# The single most useful overnight number, and the one nothing used to show.
# CLOCK_MONOTONIC stops during suspend, CLOCK_BOOTTIME does not - their ratio over a
# screen-off stretch is the share of it the CPU stayed awake. A capture showed 73% across
# nine hours where the target is under 5%, with drain to match, and no part of the module
# could say so.
_awk_pct="$(grep -m1 '^awake_pct_screenoff=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_awk_win="$(grep -m1 '^awake_window_min=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
# test33: asbdiag runs with the screen on, when the live figure has just been reset; the kept
# stretch stands in for it, with its length and end time. The governor keeps the longest
# stretch of the night (stack plan F1), so it also wins over a live one shorter than an hour.
_awl_pct="$(grep -m1 '^awake_last_pct=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_awl_min="$(grep -m1 '^awake_last_min=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_awk_live=1
[ "${_awk_pct:--1}" != "-1" ] && [ -n "$_awk_pct" ] && [ "${_awk_win:-0}" -lt 60 ] 2>/dev/null \
  && [ "${_awl_min:-0}" -gt "${_awk_win:-0}" ] 2>/dev/null && _awk_live=0
case "${_awk_pct:--1}/${_awl_pct:--1}/$_awk_live" in
  -1/[0-9]*|/[0-9]*|*/[0-9]*/0)
    _awk_pct="$_awl_pct"
    _awk_win="$_awl_min"
    _awl_end="$(grep -m1 '^awake_last_end=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    # Kept across restarts (test51), so it can be from an earlier day: the date goes with it.
    _awl_when="$(date -d "@${_awl_end:-0}" '+%d.%m %H:%M' 2>/dev/null || toybox date -d "@${_awl_end:-0}" '+%d.%m %H:%M' 2>/dev/null)"
    _aw_end="${_awl_end:-0}"
    NOTE "longest screen-off stretch of the last night${_awl_when:+ (ended $_awl_when)}" ;;
esac
[ -n "${_aw_end:-}" ] || _aw_end="$(date +%s)"
case "${_awk_pct:--1}" in
  -1|'') NOTE "not measured yet - needs 10 minutes of continuous screen-off" ;;
  *)
    NOTE "awake ${_awk_pct}% of ${_awk_win:-0} min of screen-off  (target: under 5%)"
    # An hour before a verdict: the first minutes after the lock are awake on every phone
    # (sync, Doze not yet entered), and 10 minutes of them read as a phone that cannot sleep.
    if ! [ "${_awk_win:-0}" -ge 60 ] 2>/dev/null; then
      NOTE "-> too short for a verdict (needs 60 min of screen-off)."
    elif [ "${_awk_pct:-0}" -gt 15 ] 2>/dev/null && _aw_odx="$(grep -m1 '^offdrain_pctph_x100=' /dev/.asb/state 2>/dev/null | cut -d= -f2)" \
      && [ "${_aw_odx:-0}" -gt 0 ] 2>/dev/null && [ "$_aw_odx" -lt 100 ] 2>/dev/null; then
      # test64 (owner log 15.12): 81% awake beside a measured 0.63%/h night - the drain is the truth.
      NOTE "-> does not match the measured screen-off drain ($((_aw_odx / 100)).$(printf '%02d' $((_aw_odx % 100)))%/h, normal): the window likely mixes screen-on time; no verdict."
    elif [ "${_awk_pct:-0}" -gt 15 ] 2>/dev/null; then
      NOTE "-> the phone is NOT suspending properly. This costs more than any tuning here can save."
      # Named from the watcher's own hourly history (epoch|package|seconds) over this stretch.
      _aw_who="$(awk -F'|' -v a="$(( ${_aw_end:-0} - ${_awk_win:-0} * 60 ))" -v b="$(( ${_aw_end:-0} + 60 ))" -v aw="$(( ${_awk_win:-0} * ${_awk_pct:-0} * 60 / 100 ))" '
        NF == 3 && $1 + 0 >= a && $1 + 0 <= b { s[$2] += $3 }
        END { for (p in s) if (s[p] > m) { m = s[p]; w = p }
              if (m > aw) m = aw
              if (m >= 120 && m >= aw * 0.4) printf "%s held the CPU about %d of these %d min", w, m / 60, aw / 60 }' "${ASB_WL_HIST:-/data/adb/asb/wakelock_hist}" 2>/dev/null)"
      if [ -n "$_aw_who" ]; then
        NOTE "   Mostly one app: $_aw_who (section 5a5 says what ASB may do about it)."
      else
        NOTE "   Something holds a wakelock: check 'dumpsys batterystats' for the holder,"
        NOTE "   or run tools/logkit/asb_log_full_day.sh for an attributed report."
        NOTE "   Common causes: a connected Bluetooth device, a sync-heavy app, a bad alarm."
      fi
    elif [ "${_awk_pct:-0}" -gt 5 ] 2>/dev/null; then
      NOTE "-> higher than ideal but not alarming; one chatty app can account for this."
    else
      NOTE "-> suspending normally."
    fi
    # Stack plan F3: which Doze level this stretch ran on. A night on extreme is only
    # comparable with a night on stock when each held one level from start to end.
    _dzs_lvl=""; _dzs_ts=""
    read -r _dzs_lvl _dzs_ts 2>/dev/null < /data/adb/asb/doze_level_since
    case "${_dzs_ts:-}" in ''|*[!0-9]*) ;; *)
      _aw_start=$(( ${_aw_end:-0} - ${_awk_win:-0} * 60 ))
      _dzs_when="$(date -d "@$_dzs_ts" '+%d.%m %H:%M' 2>/dev/null || toybox date -d "@$_dzs_ts" '+%d.%m %H:%M' 2>/dev/null)"
      if [ "$_dzs_ts" -le "$_aw_start" ] 2>/dev/null; then
        NOTE "   Doze during this stretch: ${_dzs_lvl} throughout (set ${_dzs_when}) - compare with nights on another level"
      else
        NOTE "   Doze changed to ${_dzs_lvl} at ${_dzs_when}, inside or after this stretch - not a clean night for comparing Doze levels"
      fi ;;
    esac ;;
esac
# A second, independent source (stack plan 0.3): the kernel's own suspend counters and the gap
# between the two clocks since boot. It covers the whole uptime, screen-on time included, so it
# is lower than the screen-off share above by nature; what it adds is that it needs no governor
# and survives nothing being measured yet, and failed suspends name the driver that refused.
_ss=/sys/power/suspend_stats
if [ -r "$_ss/success" ]; then
  _ss_ok="$(cat "$_ss/success" 2>/dev/null)"; _ss_fail="$(cat "$_ss/fail" 2>/dev/null)"
  _ss_boot="$(awk '{ printf "%d", $1 }' /proc/uptime 2>/dev/null)"
  _ss_mono="$(head -c 600 /proc/timer_list 2>/dev/null | awk '/^now at/ { printf "%d", $3 / 1000000000; exit }')"
  _ss_line="kernel counters (second source): ${_ss_ok:-?} suspend(s), ${_ss_fail:-?} failed since boot"
  case "$_ss_boot/$_ss_mono" in
    *[!0-9/]*|/*|*/) ;;
    *) [ "$_ss_boot" -gt 600 ] 2>/dev/null && [ "$_ss_mono" -le "$_ss_boot" ] 2>/dev/null &&
         { if [ "$_ss_boot" -lt 7200 ]; then _ss_up="$(( _ss_boot / 60 )) min"; else _ss_up="$(( _ss_boot / 3600 )) h"; fi
           _ss_line="$_ss_line; suspended $(( (_ss_boot - _ss_mono) * 100 / _ss_boot ))% of ${_ss_up} uptime (screen-on time included)"; } ;;
  esac
  NOTE "$_ss_line"
  _ss_hw="$(cat "$_ss/total_hw_sleep" 2>/dev/null)"
  case "$_ss_hw" in ''|0|*[!0-9]*) ;; *) NOTE "hardware deep sleep reported by the platform: $(( _ss_hw / 60000000 )) min since boot" ;; esac
  if [ "${_ss_fail:-0}" -gt 0 ] 2>/dev/null; then
    _ss_dev="$(cat "$_ss/last_failed_dev" 2>/dev/null | head -1)"
    _ss_step="$(cat "$_ss/last_failed_step" 2>/dev/null | head -1)"
    _ss_err="$(cat "$_ss/last_failed_errno" 2>/dev/null | head -1)"
    # Owner OP15 13.12: "0000:01:00.0 at freeze (-16)" named a PCI slot, not what sits in it.
    _ss_drv=""
    for _ss_p in "/sys/bus/pci/devices/$_ss_dev" "/sys/bus/platform/devices/$_ss_dev"; do
      [ -n "$_ss_dev" ] && [ -e "$_ss_p/driver" ] && { _ss_drv="$(basename "$(readlink "$_ss_p/driver")")"; break; }
    done
    case "$_ss_drv" in *cnss*|*ath1*|*wlan*) _ss_drv="$_ss_drv - the Wi-Fi chip" ;; *mhi*) _ss_drv="$_ss_drv - the modem link" ;; esac
    # The kernel keeps the three values apart: the step and the errno are written on every
    # failure, the device only when a device callback refuses. A failure while tasks are being
    # frozen names no device, so the one on record is from an earlier attempt and is not the
    # cause of this one - printed as one event it blamed a driver for a pending wake-up source.
    case "$_ss_step" in
      freeze)
        case "$_ss_err" in -16) _ss_err="-16, usually a wake-up source pending while tasks were being frozen" ;; esac
        NOTE "last failed step: freeze${_ss_err:+ ($_ss_err)} - no device refused at this step"
        if [ -n "$_ss_dev" ]; then
          NOTE "last device that refused to suspend (an earlier attempt): ${_ss_dev}${_ss_drv:+ (driver $_ss_drv)}"
        fi ;;
      *)
        case "$_ss_err" in -16) _ss_err="-16, the device was busy" ;; esac
        NOTE "last failed suspend: ${_ss_dev:-no device named}${_ss_drv:+ (driver $_ss_drv)}${_ss_step:+ at $_ss_step}${_ss_err:+ ($_ss_err)}" ;;
    esac
    # The alarm timer refuses with -16 when the next alarm is about to fire: going down only to
    # be woken at once costs more than staying up. Said at whichever step it is on record, so
    # the kernel's own choice does not read as a busy driver.
    case "$_ss_dev" in alarmtimer*) NOTE "  (alarmtimer -16: an alarm was due within 2 s, so the kernel did not suspend - not a driver fault)" ;; esac
  fi
else
  NOTE "kernel suspend counters: not exposed (/sys/power/suspend_stats)"
fi
# Stack plan F2: is sleep failing, at which step, and who is likely behind it. 15R: Android's
# SuspendControl.FailedSuspendDelay held 2518 s over 4620 attempts while qup_uart (994x) and
# hal_bluetooth_lock (1013x) fired as often - a connected Bluetooth device keeping the UART up.
# The counters were in the report, the conclusion was not. Read once, here; nothing polls.
_ssd="${_ss:-/sys/power/suspend_stats}"; _swk=/sys/class/wakeup; _swt=/data/adb/asb/wakelock_top
_sf_fail="$(cat "$_ssd/fail" 2>/dev/null)"; _sf_ok="$(cat "$_ssd/success" 2>/dev/null)"
case "$_sf_fail" in ''|*[!0-9]*) _sf_fail=0 ;; esac
case "$_sf_ok" in ''|*[!0-9]*) _sf_ok=0 ;; esac
_sf_step=""; _sf_stepn=0
for _sfs in freeze prepare suspend suspend_late suspend_noirq resume_noirq resume_early resume; do
  _sfv="$(cat "$_ssd/failed_$_sfs" 2>/dev/null)"
  case "$_sfv" in ''|*[!0-9]*) continue ;; esac
  [ "$_sfv" -gt "$_sf_stepn" ] && { _sf_stepn="$_sfv"; _sf_step="$_sfs"; }
done
[ -n "$_sf_step" ] || { _sf_step="$(cat "$_ssd/last_failed_step" 2>/dev/null | head -1)"; _sf_stepn=0; }
_sf_fsd="$(grep -m1 '^SuspendControl.FailedSuspendDelay|' "$_swt" 2>/dev/null)"
_sf_fsd_s=0; _sf_fsd_n=0
if [ -n "$_sf_fsd" ]; then
  _sf_a="$(echo "$_sf_fsd" | cut -d'|' -f2)"; _sf_fsd_n="$(echo "$_sf_fsd" | cut -d'|' -f3)"
  case "$_sf_a" in ''|*[!0-9]*) _sf_a=0 ;; esac
  case "$_sf_fsd_n" in ''|*[!0-9]*) _sf_fsd_n=0 ;; esac
  _sf_fsd_s=$(( _sf_a / 1000 ))
fi
# Culprits: wakeup_count per source. Without /sys/class/wakeup, sources whose activations track
# the failed-suspend count stand in.
# Owner 24.12: "245 failed" next to "fastrpc-non_secure (181900x), IPA_WS (69674x)" and the hint
# "mobile data". The kernel raises wakeup_count on every event of a source while a suspend check
# is armed, not once per aborted suspend, so the list is wake events since boot; a top count above
# the number of failed suspends cannot be their cause and gets no hint.
_sf_who=""
if [ -d "$_swk" ]; then
  _sf_who="$(for _d in "$_swk"/*; do
      [ -r "$_d/wakeup_count" ] || continue
      _n="$(cat "$_d/name" 2>/dev/null)"; _c="$(cat "$_d/wakeup_count" 2>/dev/null)"
      case "$_c" in ''|0|*[!0-9]*) continue ;; esac
      case "$_n" in ''|SuspendControl.*|PowerManagerService.*) continue ;; esac
      # V67-test6: every completed sleep ends with one [timerfd] event, so on six phones its count
      # was the number of successful suspends (2821 of 2845, 204 of 206). That is the wake-up
      # itself, not something that stopped the phone from sleeping.
      case "$_n" in *'[timerfd]'*) [ "$_sf_ok" -gt 0 ] && [ $(( _c * 10 )) -ge $(( _sf_ok * 8 )) ] && [ $(( _c * 10 )) -le $(( _sf_ok * 12 )) ] && continue ;; esac
      printf '%s %s\n' "$_c" "$_n"
    done | sort -rn | head -3 | awk '{ printf "%s%s (%sx)", (n++ ? ", " : ""), $2, $1 }')"
  [ -n "$_sf_who" ] && _sf_how="wake events per source since boot"
fi
if [ -z "$_sf_who" ] && [ "$_sf_fsd_n" -gt 0 ]; then
  _sf_who="$(awk -F'|' -v n="$_sf_fsd_n" '
      $1 ~ /^(SuspendControl|PowerManagerService)\./ || $1 ~ /^[a-z][a-z0-9_]*\.[a-z0-9_.]+$/ || $3 !~ /^[0-9]+$/ { next }
      $3 >= n * 0.2 && $3 <= n * 4 { printf "%s%s (%sx)", (k++ ? ", " : ""), $1, $3; if (k == 3) exit }' "$_swt" 2>/dev/null)"
  [ -n "$_sf_who" ] && _sf_how="sources taken about as often as the failed suspends"
fi
_sf_bad=0
[ "$_sf_fail" -ge 50 ] && [ $(( _sf_fail * 10 )) -ge $(( _sf_ok + _sf_fail )) ] && _sf_bad=1
# test39: an owner report 9 min after boot said SLEEP IS FAILING from a 959 s FailedSuspendDelay
# while the kernel had made 0 suspend attempts this boot - the snapshot was from the previous boot.
# Android's back-off alone decides only once this boot has tried to sleep or the snapshot is its own.
_sf_fsd_cur=0
_sf_wm="$(stat -c %Y "$_swt" 2>/dev/null)"; _sf_now="$(date +%s 2>/dev/null)"; _sf_up="$(cut -d. -f1 /proc/uptime 2>/dev/null)"
case "$_sf_wm:$_sf_now:$_sf_up" in
  *[!0-9:]*|:*|*::*|*:) ;;
  *) [ "$_sf_wm" -ge $(( _sf_now - _sf_up )) ] && _sf_fsd_cur=1 ;;
esac
if [ "$_sf_fsd_s" -ge 900 ] && { [ $(( _sf_ok + _sf_fail )) -gt 0 ] || [ "$_sf_fsd_cur" = 1 ]; }; then _sf_bad=1; fi
# L12: the failures are a cause, the night is the outcome. With an hour-plus stretch measured
# at 15% awake or less (the OP15: 492 min at 6-7%) the radio's aborted attempts cost nothing
# visible - said as a note with the same detail, not a warning.
# The stretch is kept across restarts while the kernel's counters start at boot: a night that
# ended before this boot is not the outcome of these attempts. It clears nothing then, and is
# said as context beside the warning, the same as a boot with no night measured yet.
_sf_okn=0; _sf_okold=0
case "${_awk_pct:-}/${_awk_win:-}" in
  *[!0-9/]*|/*|*/) ;;
  *) if [ "$_awk_win" -ge 60 ] && [ "$_awk_pct" -le 15 ]; then
       _sf_awe="${_aw_end:-$_sf_now}"
       case "$_sf_awe:$_sf_now:$_sf_up" in
         *[!0-9:]*|:*|*::*|*:) ;;
         *) if [ "$_sf_awe" -ge $(( _sf_now - _sf_up )) ]; then _sf_okn=1; else _sf_okold=1; fi ;;
       esac
     fi ;;
esac
if [ "$_sf_bad" = 1 ]; then
  _sf_l="SLEEP IS FAILING:"
  [ "$_sf_okn" = 1 ] && _sf_l="suspend attempts fail, but the night slept (awake ${_awk_pct}% of ${_awk_win} min):"
  # OP15 13.12: "60 of 98 failed; Android waited 199 s after 524" read as one count - two clocks.
  [ "$_sf_fail" -gt 0 ] && _sf_l="$_sf_l $_sf_fail of $(( _sf_ok + _sf_fail )) suspend attempts failed since boot"
  _sf_fsw="since the last unplug"; [ "$_sf_fsd_cur" = 1 ] || _sf_fsw="$_sf_fsw, snapshot from before this boot"
  [ "$_sf_fsd_s" -gt 0 ] && _sf_l="$_sf_l; Android waited ${_sf_fsd_s} s after ${_sf_fsd_n} failed attempts (FailedSuspendDelay, $_sf_fsw)"
  [ "$_sf_okold" = 1 ] && _sf_l="$_sf_l; last measured night, before this boot: awake ${_awk_pct}% of ${_awk_win} min - not this boot's"
  if [ "$_sf_okn" = 1 ]; then NOTE "$_sf_l"; else P "  [WARN] $_sf_l"; fi
  _sf_sn=""; [ "$_sf_stepn" -gt 0 ] && _sf_sn=" ($_sf_stepn of the failures)"
  [ -n "$_sf_step" ] && NOTE "  failing step: $_sf_step$_sf_sn"
  # The first "(Nx)" is the top count; the bound is the larger of the two failure counts. The
  # parentheses are escaped: mksh reads a bare one in a ${v#pattern} as the start of a group.
  _sf_top="${_sf_who#* \(}"; _sf_top="${_sf_top%%x\)*}"
  case "$_sf_top" in ''|*[!0-9]*) _sf_top=0 ;; esac
  # Android's count is one of the two only from a snapshot taken in this boot: the per-source
  # counts start at boot, and an earlier boot's failures cannot make room for them.
  _sf_lim="$_sf_fail"; [ "$_sf_fsd_cur" = 1 ] && [ "$_sf_fsd_n" -gt "$_sf_lim" ] && _sf_lim="$_sf_fsd_n"
  if [ -n "$_sf_who" ] && [ "$_sf_how" = "wake events per source since boot" ] && [ "$_sf_top" -gt "$_sf_lim" ]; then
    NOTE "  $_sf_how: $_sf_who"
    # These counts do not say it, but Android's wake history quotes the source of every aborted
    # suspend. Named only when one radio is behind half of fifty or more (Ace 6: 97 % mobile data
    # over a night awake for 96 %, reported as "not named").
    _sf_ab="$(dumpsys batterystats 2>/dev/null | awk '
      match($0, /wake_reason=[0-9]*:"[^"]+"/) { r = substr($0, RSTART, RLENGTH); if (r !~ /Abort: /) next; t++
        m = (r ~ /IPA_|rmnet/); w = (r ~ /qcom_rx|wlan|mgmt_txrx/); if (m && !w) a++; else if (w && !m) b++ }
      END { if (t >= 50 && a * 2 >= t) print "mobile " a " " t; else if (t >= 50 && b * 2 >= t) print "wifi " b " " t }')"
  else _sf_ab=""
  fi
  if [ -n "$_sf_ab" ]; then
    _sf_abn="${_sf_ab#* }"
    case "$_sf_ab" in
      mobile*)
        NOTE "  likely culprit (Android's wake history, may reach back before this boot): mobile data packets - ${_sf_abn% *} of ${_sf_abn#* } aborted suspends"
        NOTE "  -> mobile data: the modem keeps delivering packets; a VPN or a chatty app over mobile data is the usual cause" ;;
      *)
        NOTE "  likely culprit (Android's wake history, may reach back before this boot): Wi-Fi packets - ${_sf_abn% *} of ${_sf_abn#* } aborted suspends"
        NOTE "  -> Wi-Fi: the radio wakes for traffic; a VPN keep-alive or multicast on the network is the usual cause" ;;
    esac
  elif [ -n "$_sf_who" ] && [ "$_sf_how" = "wake events per source since boot" ] && [ "$_sf_top" -gt "$_sf_lim" ]; then
    NOTE "  likely culprit: not named - the top source counts $_sf_top events against $_sf_lim failed suspends, so this counter does not say what broke the sleep"
  elif [ -n "$_sf_who" ]; then
    NOTE "  likely culprit ($_sf_how): $_sf_who"
    case "$_sf_who" in
      # test44 (OP15 log): "[timerfd] (833x), qcom_rx_wakelock, qrtr_ws_srv" was explained as modem
      # signalling - the qrtr pattern matched the third name. [timerfd] is the wakeup source of a
      # timer watched through epoll with EPOLLWAKEUP (Android's alarm service and some daemons);
      # when it leads, the scheduled wake-ups are the story, not the radio.
      '[timerfd]'*)
        NOTE "  -> timers: [timerfd] is a wake-up timer watched by a system service (Android's alarm service is the usual one) - scheduled wake-ups, not the radio; asbdiag cannot name the app behind a [timerfd] wake-up yet (Android's alarm service owns that record)" ;;
      *bluetooth*|*qup_uart*|*hci*|*btpower*)
        NOTE "  -> Bluetooth: a connected device (watch, band, earbuds) keeps the BT link and its UART busy; check it with that device disconnected for a night" ;;
      # L-19c342 (Ace 6): "IPA_WS (1464x), qrtr_ws_srv (1325x), rmnet_ctl (1037x)" - packets led and
      # qrtr came second, but the qrtr pattern below matched anywhere and blamed coverage at -71 dBm.
      IPA*|ipa*|rmnet*|qmi*)
        NOTE "  -> mobile data: the modem keeps delivering packets; a VPN or a chatty app over mobile data is the usual cause" ;;
      # OP15 owner log 13.12: "qcom_rx_wakelock (697x), [timerfd], qrtr_ws_srv" - qcom_rx_wakelock is the
      # Qualcomm Wi-Fi driver's receive wakelock, so Wi-Fi traffic led, not the modem.
      qcom_rx_wakelock*|wlan*|cnss*)
        NOTE "  -> Wi-Fi: the radio wakes for traffic; a VPN keep-alive or multicast on the network is the usual cause" ;;
      qrtr*|*' qrtr'*)
        # test42: an Ace 6 log led with qrtr_ws_srv (155x) on Wi-Fi all night and was told "mobile
        # data". qrtr is the modem's control channel (cell and signal reports), not packets; when it
        # leads, the radio itself is talking. Data sources further down the list say the same as below.
        _sf_lte="$(cfg net_screen_off_lte 2>/dev/null)"
        if [ "$_sf_lte" = 1 ]; then
          NOTE "  -> modem signalling (qrtr): the modem reports cell and signal changes to the phone; weak or changing coverage is the usual cause (screen-off LTE is already on)"
        else
          NOTE "  -> modem signalling (qrtr): the modem reports cell and signal changes to the phone; weak or changing coverage is the usual cause - screen-off LTE (net_screen_off_lte, off now) keeps the modem on one network while the screen is off"
        fi ;;
      *rmnet*|*ipa*|*IPA_*|*qmi*)
        NOTE "  -> mobile data: the modem keeps delivering packets; a VPN or a chatty app over mobile data is the usual cause" ;;
      *wlan*|*cnss*|*wifi*|*WiFi*)
        NOTE "  -> Wi-Fi: the radio wakes for traffic; a VPN keep-alive or multicast on the network is the usual cause" ;;
      *alarm*)
        NOTE "  -> alarms: something schedules frequent wake-up alarms; the apps list below names who" ;;
    esac
  else
    NOTE "  likely culprit: not named - no per-source abort counters on this kernel"
  fi
elif [ $(( _sf_ok + _sf_fail )) -eq 0 ] && [ "$_sf_fsd_n" -gt 0 ]; then
  # Fresh boot: the kernel has made no attempt yet, while Android's counter covers the time
  # since the last unplug and may include an earlier boot. "0 failed of 0" read as a verdict.
  NOTE "sleep attempts: none yet since this boot; Android's FailedSuspendDelay ${_sf_fsd_s} s / ${_sf_fsd_n}x covers the time since the last unplug (may include an earlier boot)"
elif [ "$_sf_fail" -gt 0 ] || [ "$_sf_fsd_n" -gt 0 ]; then
  # OP15 test58 (04.12): "mostly succeed (6 failed of 8)" 30 min after a reboot with the screen
  # on - the words contradicted the numbers. "Mostly succeed" only when fewer than 1 in 10
  # failed; a handful of attempts is too few for any verdict; otherwise the share is said as is.
  _sf_tot=$(( _sf_ok + _sf_fail ))
  _sf_fsdt="${_sf_fsd_n:+; FailedSuspendDelay ${_sf_fsd_s} s / ${_sf_fsd_n}x since the last unplug}"
  [ "$_sf_fsd_n" -gt 0 ] || _sf_fsdt=""
  if [ "$_sf_tot" -lt 20 ]; then
    NOTE "sleep attempts: ${_sf_fail} failed of ${_sf_tot} since boot - too few attempts for a verdict yet (the phone has mostly been awake)${_sf_fsdt}"
  elif [ $(( _sf_fail * 10 )) -lt "$_sf_tot" ]; then
    NOTE "sleep attempts: mostly succeed (${_sf_fail} failed of ${_sf_tot} since boot${_sf_fsdt})"
  else
    NOTE "sleep attempts: often fail (${_sf_fail} failed of ${_sf_tot} since boot, $(( _sf_fail * 100 / _sf_tot ))%${_sf_fsdt}) - below the 50-failure bar for SLEEP IS FAILING; recheck after a night"
  fi
fi
# end F2
# The measured screen-off drain the governor learns (windows of 60+ min on battery). This
# is what action and the WebUI now use for the idle forecast instead of a fixed guess.
_odx="$(grep -m1 '^offdrain_pctph_x100=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_odn="$(grep -m1 '^offdrain_windows=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_odm="$(grep -m1 '^offdrain_media_skipped=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
case "${_odx:--1}" in
  -1|''|0) NOTE "screen-off drain: not measured yet - needs one screen-off stretch of 60+ min on battery with nothing playing" ;;
  *) NOTE "screen-off drain: $((_odx / 100)).$(printf '%02d' $((_odx % 100)))%/h measured over ${_odn:-1} window(s), all profiles together  (good night: 0.3-0.7%/h)" ;;
esac
# fix189: the same windows per profile - only a window one profile held from screen-off to
# screen-on counts for it. This, not the figure above, is what a profile card shows.
_odp="$(grep -m1 '^offdrain_by_profile=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
if [ -n "$_odp" ]; then
  _odpl="$(printf '%s\n' "$_odp" | tr ',' '\n' | awk -F: '$2 > 0 { printf "%s%s %.2f%%/h (%d)", (n++ ? ", " : ""), $1, $2 / 100, $3 } END { if (!n) printf "none yet" }')"
  NOTE "  by profile (a window that one profile held throughout): $_odpl"
fi
# fix141: stretches with music or a call playing are not idle and are left out of it.
case "$_odm" in ''|0|*[!0-9]*) : ;; *)
  NOTE "  left out since the governor started: $_odm screen-off stretch(es) with audio playing (music with the screen off is not idle)" ;;
esac
# How the governor sees playback here: many kernels publish no PCM state, and a phone where
# neither source answers can never leave a music stretch out.
case "$(grep -m1 '^pcm_probe=' /dev/.asb/state 2>/dev/null | cut -d= -f2)" in
  pcm) NOTE "  playback is read from the kernel's PCM state" ;;
  threads) NOTE "  playback is read from the audio service's threads (this kernel publishes no PCM state)" ;;
  none) NOTE "  playback cannot be read here (no PCM state, no audio service threads) - stretches with music count as idle" ;;
esac
_dmf=/dev/.asb_drain_meter; [ -s "$_dmf" ] || _dmf=/data/adb/asb/drain_meter
if [ -s "$_dmf" ]; then
  NOTE "LONG-TERM drain history by profile (NOT the current infinite-log capture):"
  awk '$1 != "current" && NF >= 6 {
         on = ($2 >= 600 && $3 > 0) ? sprintf("%.1f%%/h, %d min accumulated", $3 * 36 / $2, $2 / 60) : "not measured";
         off = ($6 >= 1 && $4 > 0) ? sprintf("%.2f%%/h, %d qualifying window(s) accumulated", $5 * 36 / $4, $6) : "not measured";
         latest = (NF >= 9 && $8 >= 3600) ? sprintf(" · LATEST complete screen-off window: %.2f%%/h over %d min (this is the WebUI tile value)", $7 / 100, $8 / 60) : "";
         printf "    %-12s screen-on history: %s · screen-off aggregate: %s%s\n", $1, on, off, latest }' "$_dmf" 2>/dev/null | while IFS= read -r _dml; do P "$_dml"; done
  # fix189: the screen-off windows of 10+ min the meter did not count, and why.
  if [ -r /data/adb/asb/drain_meter.rej ]; then
    read -r _dmrm _dmrs _dmrc _dmrl < /data/adb/asb/drain_meter.rej 2>/dev/null
    NOTE "  screen-off stretches not counted by the meter: ${_dmrm:-0} with playback (1 h+), ${_dmrs:-0} under an hour, ${_dmrc:-0} ended on the charger · latest: ${_dmrl:--} (profile:reason:minutes)"
  fi
fi

SEC "5a6. SCREEN-OFF CLASS  (what the last screen-off stretch actually was)"
# Two identical-looking idle hours can be deep sleep or Bluetooth playback. Naming which
# one it was is the difference between a usable night reference and a conclusion drawn
# from a media session.
if [ -r /dev/.asb/screenoff_class ]; then
  _sc="$(grep -m1 '^class=' /dev/.asb/screenoff_class 2>/dev/null | cut -d= -f2)"
  _sr="$(grep -m1 '^reason=' /dev/.asb/screenoff_class 2>/dev/null | cut -d= -f2-)"
  NOTE "class: ${_sc:-unknown} - ${_sr:-no reason recorded}"
  case "$_sc" in
    quiet)    NOTE "-> usable as a night reference" ;;
    media|network)
              NOTE "-> current here reflects audio or the radio, not CPU policy" ;;
    charging) NOTE "-> excluded from drain adaptation" ;;
    noisy)    NOTE "-> unexplained wakefulness; see the wakelock section below" ;;
  esac
else
  NOTE "not classified yet - runs on the screen-off sampling cycle"
fi
# Battery measurement confidence sits here too: a %/h figure is only as good as the
# window behind it, and both are read together or not at all.
_bwc="$(grep -m1 '^battery_window_confidence=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_bwr="$(grep -m1 '^battery_window_reason=' /dev/.asb/state 2>/dev/null | cut -d= -f2- | tr -d '"')"
case "${_bwc:-}" in
  3) NOTE "battery window: high confidence - ${_bwr}" ;;
  2) NOTE "battery window: medium - ${_bwr}" ;;
  1) NOTE "battery window: LOW - ${_bwr} (treat any %/h as an estimate)" ;;
  0) NOTE "battery window: no valid window - ${_bwr}" ;;
esac

SEC "5a9. THERMAL CONSENSUS  (is the control sensor believable?)"
# One temperature with no provenance is a claim, not a measurement. This shows what it was
# cross-checked against and whether the sources agreed.
_tct="$(grep -m1 '^thermal_control_source=' /dev/.asb/state 2>/dev/null | cut -d= -f2 | tr -d '\"')"
_tsc="$(grep -m1 '^thermal_source_confidence=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_tph="$(grep -m1 '^thermal_peer_hi=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_tpl="$(grep -m1 '^thermal_peer_lo=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_tpn="$(grep -m1 '^thermal_peer_n=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
_tcn="$(grep -m1 '^thermal_consensus=' /dev/.asb/state 2>/dev/null | cut -d= -f2- | tr -d '\"')"
_trt="$(grep -m1 '^thermal_rejected_type=' /dev/.asb/state 2>/dev/null | cut -d= -f2 | tr -d '\"')"
_tsh="$(grep -m1 '^thermal_spike_holds=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
NOTE "control source: ${_tct:-unknown}"
# P7: the governor pins the control zone per build and publishes thermal_cpu_pin_changes when
# this boot's autoselect differed from the pinned zone. Peer agreement alone would report 2/2
# every boot and hide that instability, so the shown confidence is knocked down one notch while
# it persists. Fail-closed: a missing/non-numeric field reads as 0 and nothing changes.
_tpc="$(grep -m1 '^thermal_cpu_pin_changes=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
case "${_tpc:-0}" in ''|*[!0-9]*) _tpc=0 ;; esac
_tsc_shown="${_tsc:-0}"
[ "$_tpc" -gt 0 ] 2>/dev/null && [ "${_tsc:-0}" -ge 2 ] 2>/dev/null && _tsc_shown=1
case "${_tsc_shown:-0}" in
  3) NOTE "confidence: HIGH - cross-checked and agrees with independent sensors" ;;
  2) NOTE "confidence: good - validated against peer CPU zones" ;;
  1) NOTE "confidence: LOW - derived or disputed; see the note below" ;;
  *) NOTE "confidence: not established yet" ;;
esac
[ "$_tpc" -gt 0 ] 2>/dev/null && NOTE "-> control zone changed identity ${_tpc}x across boots this session: held at LOW instead of reading good on instant peer agreement"
[ -n "$_tpn" ] && [ "${_tpn:-0}" -gt 0 ] 2>/dev/null && \
  NOTE "checked against ${_tpn} non-CPU peer sensor(s), range ${_tpl:-?}..${_tph:-?}C"
[ -n "$_tcn" ] && NOTE "consensus: ${_tcn}"
if [ -n "$_trt" ]; then
  # Raw, never with a degree sign: the whole point is that it is not degrees.
  _trr="$(grep -m1 '^thermal_rejected_raw=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  NOTE "rejected candidate: ${_trt} (raw ${_trr}, not a temperature)"
fi
if [ -n "$_tsh" ]; then
  _tslc="$(grep -m1 '^thermal_spike_last_c=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _tslp="$(grep -m1 '^thermal_spike_last_peer_hi=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _tsln="$(grep -m1 '^thermal_spike_last_peer_n=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  NOTE "one-tick CPU spike holds: ${_tsh} (last candidate ${_tslc:-?}C, hottest of ${_tsln:-0} independent CPU peer(s) ${_tslp:-?}C)"
  case "${_tsh:-0}" in
    ''|*[!0-9]|0) ;;
    *) NOTE "a repeated high reading is accepted on the next tick; a hold is not proof that the sensor is faulty" ;;
  esac
fi

SEC "5a8. TRIALS  (settings on probation)"
# A risky tweak that is being evaluated rather than trusted. Shown separately because
# "active" and "on trial until tonight" are different states and the user chose one.
_trd="${ASB_CONFIG_STATE:-/data/adb/asb}/trial"
if [ -d "$_trd" ] && ls "$_trd"/*.trial >/dev/null 2>&1; then
  for _t in "$_trd"/*.trial; do
    _tk="$(grep -m1 '^key=' "$_t" 2>/dev/null | cut -d= -f2)"
    _tv="$(grep -m1 '^trial_value=' "$_t" 2>/dev/null | cut -d= -f2)"
    _tp="$(grep -m1 '^previous_value=' "$_t" 2>/dev/null | cut -d= -f2)"
    _te="$(grep -m1 '^expires=' "$_t" 2>/dev/null | cut -d= -f2)"
    _left=$(( ${_te:-0} - $(date +%s 2>/dev/null || echo 0) ))
    [ "$_left" -lt 0 ] 2>/dev/null && _left=0
    NOTE "${_tk} = ${_tv} (was ${_tp:-stock}) - reverts in $(( _left / 3600 ))h unless confirmed"
  done
else
  NOTE "no settings on trial"
fi
if [ -d "$_trd" ] && ls "$_trd"/*.kept >/dev/null 2>&1; then
  NOTE "confirmed after trial: $(ls "$_trd"/*.kept 2>/dev/null | sed 's|.*/||;s|\.kept$||' | tr '\n' ' ')"
fi

SEC "5a7. APPLY LEDGER  (what the device actually accepted)"
# Scheduler ceilings that drifted and were put back.
#
# Recorded separately because the module CORRECTS them: a live reading always looks right,
  # What was ASKED for, beside what the node holds.
  _uw="$(grep -m1 "^uclamp_want=" /dev/.asb/state 2>/dev/null | cut -d= -f2 | tr -d '"')"
  [ -n "$_uw" ] && NOTE "requested by governor (top,bg): $_uw"
# so this is the only trace that anything was wrong. top-app uclamp.max at 0 means the
# scheduler was forbidden from asking for performance for the app on screen - expensive,
# and invisible without this line.
_led_r="${ASB_CONFIG_STATE:-/data/adb/asb}/apply_ledger"
if [ -s "$_led_r" ]; then
  _rc=$(grep -c '^[0-9]*|reconcile|' "$_led_r" 2>/dev/null)
  case "$_rc" in ''|*[!0-9]*) _rc=0 ;; esac
  if [ "$_rc" -gt 0 ]; then
    NOTE "scheduler ceilings restored ${_rc} time(s) since boot:"
    grep '^[0-9]*|reconcile|' "$_led_r" 2>/dev/null | cut -d'|' -f3,5 | sort | uniq -c |
      while read -r _n _kv; do
        P "    $(printf '%s' "$_kv" | cut -d'|' -f1) was $(printf '%s' "$_kv" | cut -d'|' -f2) (${_n}x)"
      done
    NOTE "-> all were corrected; frequent entries mean the ROM keeps overwriting ASB"
  else
    NOTE "no scheduler ceiling drift recorded"
  fi
fi

# "Enabled" in the UI and "the ROM took it" are different claims. Every writer records a
# read-back result here, so a tweak that reads back wrong is visible instead of silently
# looking fine.
_led="${ASB_CONFIG_STATE:-/data/adb/asb}/apply_ledger"
if [ -s "$_led" ]; then
  NOTE "last 8 write results:"
  tail -8 "$_led" 2>/dev/null | while IFS='|' read -r _t _dom _k _req _prev _now _res _why _ttl; do
    P "    ${_dom}/${_k}: ${_res}${_why:+  (${_why})}"
  done
  # A count by class is what tells you whether this device is fighting the module.
  NOTE "totals: $(awk -F'|' '{c[$7]++} END{for(k in c) printf "%s=%d ", k, c[k]}' "$_led" 2>/dev/null)"
  _bad="$(awk -F'|' '$7=="readback_mismatch"||$7=="not_writable"{n++} END{print n+0}' "$_led" 2>/dev/null)"
  if [ "${_bad:-0}" -gt 0 ] 2>/dev/null; then
    # Name them. A count says the device is fighting the module; only the keys say where.
    # The verdict is each key's LAST result, so a key that failed once at boot and was
    # applied later is not reported as broken - and repeated attempts count once.
    _badk="$(awk -F'|' "$_dns_awk"'{ k = $2 "/" $3; last[k] = $7; why[k] = $8; req[k] = $4; now[k] = $6; n[k]++ }
      END { for (k in last) if (last[k] == "readback_mismatch" || last[k] == "not_writable")
              printf "%s|%s|%s|%s|%s|%d\n", k, last[k], why[k], dnsk(k, req[k]), dnsk(k, now[k]), n[k] }' "$_led" 2>/dev/null | sort)"
    if [ -n "$_badk" ]; then
      NOTE "-> $(printf '%s\n' "$_badk" | grep -c .) key(s) the device did not accept - not in effect (key: result - wanted -> device has):"
      printf '%s\n' "$_badk" | head -15 | while IFS='|' read -r _bk _br _bw _bq _bn _bc; do
        case "$_bw" in
          *"not retried"*) P "    ${_bk}: ${_br} (${_bw}) - wanted ${_bq:-?}, not asked this boot  [${_bc}x]" ;;
          *) P "    ${_bk}: ${_br}${_bw:+ (${_bw})} - ${_bq:-?} -> ${_bn:-?}  [${_bc}x]" ;;
        esac
      done
    else
      NOTE "-> ${_bad} earlier rejection(s), all applied on a later attempt - nothing is outstanding"
    fi
  fi
else
  NOTE "no writes recorded yet"
fi

SEC "5a5. WAKELOCKS  (what is keeping the phone awake)"
# The suspend figure above says the phone is not sleeping; this says who is doing it.
# Without the name, "awake 73%" is a fact the user can do nothing with.
# The snapshot is refreshed at most once an hour, only with the screen off, and survives a
# reboot: 06.12 logs printed one from before the boot as if it were current. Say how old it is.
_wlt_stale=1
_wlt_pre=0; _wlk_snap=""
if [ -s /data/adb/asb/wakelock_top ]; then
  _wlt_m="$(stat -c %Y /data/adb/asb/wakelock_top 2>/dev/null)"; _wlt_now="$(date +%s 2>/dev/null)"
  _wlt_up="$(cut -d. -f1 /proc/uptime 2>/dev/null)"; _wlt_age=""
  case "$_wlt_m:$_wlt_now:$_wlt_up" in
    *[!0-9:]*|:*|*::*|*:) ;;
    *) _wlt_stale=0; _wlt_age="taken $(( (_wlt_now - _wlt_m) / 60 )) min ago"
       if [ "$_wlt_m" -lt $(( _wlt_now - _wlt_up )) ]; then _wlt_stale=1; _wlt_pre=1; _wlt_age="$_wlt_age, snapshot from before this boot"
       elif [ $(( _wlt_now - _wlt_m )) -gt 7200 ]; then _wlt_stale=1; fi ;;
  esac
  _wlt_src=""; [ -r /data/adb/asb/wakelock_top.src ] && read -r _wlt_src < /data/adb/asb/wakelock_top.src 2>/dev/null
  case "$_wlt_src" in
    debugfs|class) NOTE "top sources holding the CPU (name | held at that moment without a break | times taken since boot)${_wlt_age:+ - $_wlt_age}:" ;;
    *) NOTE "top sources holding the CPU (name | ms held | times taken)${_wlt_age:+ - $_wlt_age}:" ;;
  esac
  while IFS='|' read -r _wn _wa _wc; do
    [ -n "$_wn" ] || continue
    # Arithmetic only on digits.
    #
    # The batterystats fallback writes human durations - "11m 2s 985ms" - while the
    # debugfs path writes plain microseconds. $(( )) on the first form aborts the whole
    # shell, which is why the report stopped dead at this section and nothing after it was
    # produced. One unparsed field silently truncated the entire diagnostic.
    # No count (Wi-Fi multicast has none in batterystats): no "0x" that reads as never taken.
    _wcs="  ·  ${_wc}x"; [ -n "${_wc:-}" ] || _wcs=""
    # Fleet 15R (24.12): the recorder's own lock read "26417s · 1x" - one acquisition of 7.3 h -
    # under "held only while a capture runs". A recorder tick holds it for seconds, so ten
    # minutes in one acquisition is a stuck lock that kept the phone awake. The snapshot has
    # no longest hold: from batterystats total / times is its lower bound; the kernel's two
    # readers give the hold that was running, which is one hold whatever the times.
    case "$_wn" in asb_logkit_*)
      _wlk_m=0
      case "${_wa:-}:${_wc:-}" in *[!0-9:]*|:*|*:) ;; *) case "$_wlt_src" in debugfs|class) _wlk_m=$(( _wa / 60000 )) ;; *) [ "$_wc" -gt 0 ] && _wlk_m=$(( _wa / _wc / 60000 )) ;; esac ;; esac
      if [ "$_wlk_m" -ge 10 ]; then
        _wcs="$_wcs  (ASB log recorder - STUCK: one hold of ${_wlk_m} min or more, see the warning below)"
        _wlk_snap="${_wlk_snap:-}${_wlk_snap:+, }$_wn ${_wlk_m} min"
      else _wcs="$_wcs  (ASB log recorder - held only while a capture runs)"; fi ;;
    esac
    case "${_wa:-}" in
      ''|*[!0-9]*) P "    $_wn  ·  ${_wa:-?}$_wcs" ;;
      *)           P "    $_wn  ·  $(( _wa / 1000 ))s$_wcs" ;;
    esac
  done < /data/adb/asb/wakelock_top
  NOTE "kernel sources (qup_uart, alarmtimer, wlan) are the hardware asking, not an app"
  NOTE "a package name here is an app you can restrict, uninstall or exempt yourself"
else
  NOTE "no snapshot yet - ASB refreshes it at most once an hour, only while the screen is off"
fi
# The recorder's own lock, from the kernel now: max_time is the longest single hold since this
# boot (a hold still running counts), so a stuck lock shows even after many short ticks. Only
# the asb_logkit_* sources are read; no debugfs and no class node means no verdict.
_wlk_now=""; _wlk_src="${ASB_WAKEUP_SOURCES:-/sys/kernel/debug/wakeup_sources}"; _wlk_cls="${ASB_WAKEUP_CLASS:-/sys/class/wakeup}"
if [ -r "$_wlk_src" ]; then
  _wlk_now="$(head -n 3000 "$_wlk_src" 2>/dev/null | awk 'NR == 1 {
      for (i = 1; i <= NF; i++) { if ($i == "name") n = i; if ($i == "max_time") m = i; if ($i == "active_since") a = i }
      next }
    n && m && $n ~ /^asb_logkit_/ && $m + 0 >= 600000 {
      printf "%s%s %d min%s", (c++ ? ", " : ""), $n, $m / 60000, (a && $a + 0 >= 600000 ? " (still held)" : "") }')"
elif [ -d "$_wlk_cls" ]; then
  for _wlk_f in "$_wlk_cls"/*/name; do
    [ -r "$_wlk_f" ] || continue
    _wlk_n=""; read -r _wlk_n < "$_wlk_f" 2>/dev/null || :
    case "$_wlk_n" in asb_logkit_*) ;; *) continue ;; esac
    _wlk_x=""; read -r _wlk_x < "${_wlk_f%/name}/max_time_ms" 2>/dev/null || :
    case "$_wlk_x" in ''|*[!0-9]*) continue ;; esac
    [ "$_wlk_x" -ge 600000 ] || continue
    _wlk_a=""; read -r _wlk_a < "${_wlk_f%/name}/active_time_ms" 2>/dev/null || :
    case "$_wlk_a" in ''|*[!0-9]*) _wlk_a=0 ;; esac
    _wlk_now="${_wlk_now}${_wlk_now:+, }$_wlk_n $(( _wlk_x / 60000 )) min$([ "$_wlk_a" -ge 600000 ] && echo ' (still held)')"
  done
fi
# Stale or missing snapshot: one bounded, read-only look at the kernel's wakeup sources now
# (totals since this boot), so the section is not answered from another boot.
if [ "${_wlt_stale:-1}" = 1 ]; then
  _wls=""; _wls_src="${ASB_WAKEUP_SOURCES:-/sys/kernel/debug/wakeup_sources}"; _wls_cls="${ASB_WAKEUP_CLASS:-/sys/class/wakeup}"
  if [ -r "$_wls_src" ]; then
    _wls="$(head -n 3000 "$_wls_src" 2>/dev/null | awk 'NR == 1 {
        for (i = 1; i <= NF; i++) { if ($i == "name") n = i; if ($i == "total_time") t = i; if ($i == "active_count") c = i }
        next }
      n && t && $t + 0 > 0 { printf "%s|%d|%s\n", $n, $t, (c ? $c : "") }' | sort -t'|' -k2 -rn | head -n 8)"
  elif [ -d "$_wls_cls" ]; then
    _wls="$(cd "$_wls_cls" 2>/dev/null && grep -H . ./*/name ./*/total_time_ms ./*/active_count 2>/dev/null | head -n 6000 | awk '{
        i = index($0, ":"); k = substr($0, 1, i - 1); v = substr($0, i + 1)
        d = k; sub(/\/[^\/]*$/, "", d); f = k; sub(/.*\//, "", f)
        if (f == "name") nm[d] = v; else if (f == "total_time_ms") tt[d] = v; else if (f == "active_count") ac[d] = v }
      END { for (d in nm) if (tt[d] + 0 > 0) printf "%s|%d|%s\n", nm[d], tt[d], ac[d] }' | sort -t'|' -k2 -rn | head -n 8)"
  fi
  if [ -n "$_wls" ]; then
    NOTE "read now from the kernel, held since this boot (name | held | times taken):"
    printf '%s\n' "$_wls" | while IFS='|' read -r _wn _wa _wc; do
      case "$_wa" in ''|*[!0-9]*) continue ;; esac
      _wt=""; case "$_wn" in asb_logkit_*) _wt="  (ASB log recorder - held only while a capture runs)"
        case ", $_wlk_now" in *", $_wn "*) _wt="  (ASB log recorder - STUCK, see the warning below)" ;; esac ;; esac
      P "    $_wn  ·  $(( _wa / 1000 ))s${_wc:+  ·  ${_wc}x}$_wt"
    done
  else
    NOTE "kernel wakeup sources not readable now (neither debugfs nor /sys/class/wakeup)"
  fi
fi
[ -z "$_wlk_now" ] || P "  [WARN] ASB log recorder wakelock held for 10 min or more in one acquisition since this boot: $_wlk_now. A recorder tick of the eternal log holds it for seconds - there the lock was stuck and the phone could not suspend under it; stop the log recording (a reboot releases it too) and send this report. A capture started by hand (smart sleep, gaming or daily script) holds this lock for its whole run by design - after one of those this line is expected"
# A snapshot from before this boot is the only witness of a lock the reboot released; one from
# this boot speaks only when the kernel no longer lists the source.
if [ -n "${_wlk_snap:-}" ] && { [ "${_wlt_pre:-0}" = 1 ] || [ -z "$_wlk_now" ]; }; then
  P "  [WARN] ASB log recorder wakelock held for 10 min or more in one acquisition in the snapshot above: $_wlk_snap$([ "${_wlt_pre:-0}" = 1 ] && echo ' (before this boot - the reboot released it)'). A recorder tick of the eternal log holds it for seconds - there the lock was stuck and the phone could not suspend under it; send this report. A capture started by hand (smart sleep, gaming or daily script) holds this lock for its whole run by design"
fi
# Apps, resolved by uid. The kernel list above names sources; this names who asked.
if [ -s /data/adb/asb/wakelock_apps ]; then
  NOTE "apps holding the CPU since the last unplug (package | held | verdict):"
  # One batterystats read, and only when an app with an explicit limit still shows held time.
  _waj=""; _wajp="$(awk -F'|' '$4 == "manual" && $2 + 0 >= 60 && $1 ~ /^[A-Za-z0-9_.]+$/ { printf "%s ", $1 }' /data/adb/asb/wakelock_apps 2>/dev/null)"
  [ -n "$_wajp" ] && _waj="$(dumpsys batterystats 2>/dev/null | wl_job_locks "$_wajp")"
  while IFS='|' read -r _ap _as _ah _av; do
    [ -n "$_ap" ] || continue
    case "$_as" in ''|*[!0-9]*) _as=0 ;; esac
    _al="$(( _as / 60 )) min"; [ "$_ah" = 1 ] && _al="$_al, holding now"
    case "$_av" in
      restricted) _avt="restricted by ASB (undone on uninstall)" ;;
      protected)  _avt="protected: messenger/alarm/fitness class or on the battery-optimisation whitelist - never auto-restricted" ;;
      muted)      _avt="protected as a messenger, but its notifications are switched off in Android: it wakes the phone for messages nobody sees - turn them on, or put the app to sleep (WebUI: App wakelock blocking > App card)" ;;
      in_use)     _avt="visible or audible to you - left alone" ;;
      limited)    _avt="wakelocks ignored by your wakelock_fitness=limit (undone on protect/uninstall)" ;;
      manual)     _avt="WAKE_LOCK=ignore from your explicit app list; read-back confirms it (restorable)" ;;
      manual_lapsed) _avt="explicit WAKE_LOCK limit is recorded but NOT in force now; ASB will retry on its existing passes" ;;
      limit_ignored) _avt="wakelock_fitness=limit is set, but this Android does not enforce the WAKE_LOCK app-op - the app still held the CPU (not DISABLED) after it was set" ;;
      strict)     _avt="wakelock_fitness=strict: WAKE_LOCK ignored and restricted in the background (RUN_ANY_IN_BACKGROUND=ignore); not holding now" ;;
      strict_ignored) _avt="wakelock_fitness=strict is in force and the app STILL held the CPU - this ROM honours neither restriction for it" ;;
      *)          _avt="report only" ;;
    esac
    if [ "$_av" = manual ] && [ -n "$_waj" ]; then
      _wajs="$(printf '%s\n' "$_waj" | sed -n "s/^$_ap|//p" | head -n 1)"
      case "$_wajs" in ''|*[!0-9]*) ;; *) [ "$_wajs" -ge 60 ] && _avt="WAKE_LOCK limit is in force (read-back confirms it), but $(( _wajs / 60 )) min in the battery statistics were held by Android's job and sync locks for this app, which the limit does not cover" ;; esac
    fi
    P "    $_ap  ·  $_al  ·  $_avt"
  done < /data/adb/asb/wakelock_apps
fi
if [ -s /data/adb/asb/wakelock_manual ]; then
  NOTE "explicit user-selected WAKE_LOCK limits (package | original package/uid modes | effective now):"
  while IFS='|' read -r _mp _mo _mu; do
    case "$_mp" in ''|*[!A-Za-z0-9_.]*) continue ;; esac
    _me=unknown
    if command -v appops >/dev/null 2>&1; then
      _me="$(asb_appops get "$_mp" WAKE_LOCK 2>/dev/null | grep -v 'Uid mode' | sed -n 's/.*WAKE_LOCK: \([a-z_]*\).*/\1/p' | head -1)"
      _mu_now="$(asb_appops get "$_mp" WAKE_LOCK 2>/dev/null | sed -n 's/.*Uid mode: WAKE_LOCK: \([a-z_]*\).*/\1/p' | head -1)"
      case "$_mu_now" in ''|default) : ;; *) _me="$_mu_now" ;; esac
    fi
    P "    $_mp | ${_mo:-default}/${_mu:-default} | ${_me:-unknown}"
  done < /data/adb/asb/wakelock_manual
  NOTE "manual limits are user-risk choices; kernel and system wake sources are never blocked"
fi
if [ -s /data/adb/asb/wakelock_multicast ]; then
  _mct="$(sed -n 's/^total|//p' /data/adb/asb/wakelock_multicast | head -1)"
  case "$_mct" in ''|*[!0-9]*) _mct=0 ;; esac
  if [ "$(cat /sys/class/net/wlan0/operstate 2>/dev/null)" = up ]; then
    NOTE "Wi-Fi multicast held $(( _mct / 60 )) min since the last unplug (radio cannot use its packet filter while held)"
  else
    # batterystats keeps counting a held lock with Wi-Fi off (fix142). The current radio
    # state says nothing about the past, and held time alone is not an energy measurement.
    NOTE "Wi-Fi multicast held $(( _mct / 60 )) min since the last unplug - Wi-Fi is off now; current radio cost is not shown, and past cost cannot be inferred from held time alone"
  fi
  grep -v '^total|' /data/adb/asb/wakelock_multicast | while IFS='|' read -r _mp _mv; do
    [ -n "$_mp" ] && P "    holding now: $_mp  ·  $_mv"
  done
  # Who held it, not only who holds it now (fix179): a CPH2769 diag read 229 min with no
  # holder, because the watcher only sees the lock at the moment it looks. batterystats keeps
  # the per-uid figure under each uid's block; matched loosely, named through pm.
  if [ "$_mct" -ge 600 ]; then
    dumpsys batterystats 2>/dev/null | awk '
      /^  (u[0-9]+[ai][0-9]+|[0-9]+):[[:space:]]*$/ { u = $1; sub(/:$/, "", u); next }
      u != "" && /[Mm]ulticast/ && /[Ww]ake ?lock/ && !/Total/ {
        n = u; if (u ~ /^u[0-9]+a[0-9]+$/) { split(u, b, "a"); n = 10000 + b[2] }
        line = $0; sub(/^[[:space:]]+/, "", line); print n "|" u "|" substr(line, 1, 100) }' \
      | head -5 | while IFS='|' read -r _mn _mu _ml; do
        _mpk="system"
        [ "$_mn" -ge 10000 ] 2>/dev/null && _mpk="$(pm list packages -U 2>/dev/null | sed -n "s/^package:\([^ ]*\) uid:$_mn\$/\1/p" | head -1)"
        P "    held since the unplug: ${_mpk:-$_mu}  ·  $_ml"
      done
  fi
fi
_vpn_if=""
for _vi in /sys/class/net/tun* /sys/class/net/wg* /sys/class/net/ppp*; do
  [ -e "$_vi" ] || continue
  [ "$(cat "$_vi/operstate" 2>/dev/null)" = "down" ] && continue
  _vpn_if="${_vi##*/}"; break
done
# Android's own totals (SuspendControl.*, PowerManagerService.*) fill the top of the list and hid
# the real leader from a look at the first three lines.
_vpn_top=""
[ -n "$_vpn_if" ] && _vpn_top="$(grep -vE '^(SuspendControl|PowerManagerService)\.' /data/adb/asb/wakelock_top 2>/dev/null | head -n 1)"
case "$_vpn_top" in
  rmnet*|IPA_*) _vpn_how="the mobile data path (rmnet/IPA)" ;;
  qcom_rx_wakelock*) _vpn_how="the Wi-Fi receive path" ;;
  *) _vpn_how="" ;;
esac
if [ -n "$_vpn_how" ]; then
  NOTE "VPN is up ($_vpn_if) and $_vpn_how leads the wake sources: the tunnel's keepalives are the likely cause - compare one night with the VPN off. Not something ASB can change - the VPN app's keepalive / always-on settings, split tunnelling or Wi-Fi at night can."
fi
NOTE "wakelock_action = $(cfg wakelock_action)  (0 = report only)"
NOTE "wakelock_fitness = $(cfg wakelock_fitness)  (protect = fitness/step apps never touched; strict adds the background restriction where the ROM ignores the limit)"
if [ -s /data/adb/asb/wakelock_fitness_limited ]; then
  while IFS='|' read -r _fp _fo; do
    [ -n "$_fp" ] || continue
    # Proof, not the record: the app-op as Android reads it now, and whether PowerManager
    # actually marks this app's held locks disabled (it prints DISABLED on such a line).
    # The package line, not a "Uid mode:" line printed above it (fix177); a uid mode wins.
    _fops="$(asb_appops get "$_fp" WAKE_LOCK 2>/dev/null)"; _fops_rc=$?
    if [ "$_fops_rc" -eq 0 ]; then
      _fnow="$(printf '%s\n' "$_fops" | grep -v 'Uid mode' | sed -n 's/.*WAKE_LOCK: \([a-z_]*\).*/\1/p' | head -1)"
      _fuidm="$(printf '%s\n' "$_fops" | sed -n 's/.*Uid mode: WAKE_LOCK: \([a-z_]*\).*/\1/p' | head -1)"
    else
      _fnow=unknown; _fuidm=unknown
    fi
    case "$_fuidm" in ''|default|unknown) : ;; *) _fnow="$_fuidm (uid mode)" ;; esac
    _fuid="$(pm list packages -U "$_fp" 2>/dev/null | sed -n "s/^package:$_fp uid:\([0-9]*\).*/\1/p" | head -1)"
    if [ -z "$_fuid" ] && [ -z "$(pm path "$_fp" 2>/dev/null | head -1)" ]; then
      P "    WAKE_LOCK ignored: $_fp  (was: ${_fo:-default}; app is no longer installed)"
      NOTE "  stale ledger entry - the wakelock watcher drops it on its next fitness pass; nothing is applied to an absent app"
      continue
    fi
    _fheld=""; _fdis=""
    if [ -n "$_fuid" ]; then
      # D12 speed: the wakelock rows of one dumpsys power serve every app in this list
      [ -n "${_pwl_done:-}" ] || { _pwl="$(dumpsys power 2>/dev/null | grep 'PARTIAL_WAKE_LOCK')"; _pwl_done=1; }
      _fheld="$(grep -c "PARTIAL_WAKE_LOCK.*uid=$_fuid" <<EOF
${_pwl:-}
EOF
)"
      _fdis="$(grep "PARTIAL_WAKE_LOCK.*uid=$_fuid" <<EOF | grep -c DISABLED
${_pwl:-}
EOF
)"
    fi
    P "    WAKE_LOCK ignored: $_fp  (was: ${_fo:-default}; now: ${_fnow:-default}; held now: ${_fheld:-0}, of them disabled: ${_fdis:-0})"
    # No WAKE_LOCK entry means the op is back at default: the system reset it (app update,
    # permission reset, boot sweep). The wakelock watcher re-applies it on its next pass.
    # fix143: put back about 5 and 10 minutes after boot, then by the hourly screen-off pass.
    case "${_fnow:-default}" in
      ignore*) : ;;
      unknown*)
        NOTE "  appops transport unavailable - current WAKE_LOCK mode is unknown, not proven default/lapsed; ASB retries through cmd appops on its next scheduled pass"
        ;;
      *)
        _fra="$(grep "^$_fp|" /data/adb/asb/wakelock_fitness_reapply 2>/dev/null | tail -1)"
        _fra_t="$(printf '%s' "$_fra" | cut -d'|' -f2)"
        _fra_m="$(printf '%s' "$_fra" | cut -d'|' -f3)"
        _fra_r="$(printf '%s' "$_fra" | cut -d'|' -f4-)"
        _fra_w="$(date -d "@$_fra_t" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$_fra_t")"
        _fraw="$(asb_appops get "$_fp" WAKE_LOCK 2>/dev/null | grep -m1 . | cut -c1-80)"
        if [ -z "$_fra" ]; then
          NOTE "  limit lapsed - the system reset this app-op (OPlus does at boot); ASB puts it back about 5-10 min after boot, otherwise on the next hourly screen-off pass"
        elif [ "$_fra_m" = ignore ]; then
          NOTE "  limit lapsed again - ASB last put it back at $_fra_w and it read back ignore then; the system has reset it since. ASB re-applies it 5 and 10 min after boot and on each hourly screen-off pass"
        else
          NOTE "  not kept by Android - right after ASB set it at $_fra_w the op read back '$_fra_m' (appops: ${_fra_r:--}); this ROM does not store the WAKE_LOCK limit for this app"
        fi
        NOTE "  appops reads now: ${_fraw:-no output}"
        ;;
    esac
  done < /data/adb/asb/wakelock_fitness_limited
fi
if [ -s /data/adb/asb/wakelock_fitness_bg ]; then
  while IFS='|' read -r _fp _fo _ft; do
    [ -n "$_fp" ] || continue
    _fbg="$(asb_appops get "$_fp" RUN_ANY_IN_BACKGROUND 2>/dev/null | grep -v 'Uid mode' | sed -n 's/.*RUN_ANY_IN_BACKGROUND: \([a-z_]*\).*/\1/p' | head -1)"
    P "    background-restricted (strict): $_fp  (was: ${_fo:-default}; now: ${_fbg:-default})"
  done < /data/adb/asb/wakelock_fitness_bg
  [ -s /data/adb/asb/wakelock_fitness_bg.ign ] && NOTE "  still held the CPU with both restrictions: $(tr '\n' ' ' < /data/adb/asb/wakelock_fitness_bg.ign)"
fi
if [ "$(cfg wakelock_fitness)" = limit ] && [ ! -s /data/adb/asb/wakelock_fitness_limited ] \
   && [ -f "$MODDIR/runtime/asb_wakelock_watch.sh" ]; then
  # fix177: limit chosen and nothing on the ledger - say what the watcher sees, so "no fitness
  # apps" in the WebUI can be told apart from "apps there, limit not accepted / not yet run".
  _fst="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakelock_watch.sh" fitness-status 2>/dev/null)"
  NOTE "  nothing recorded as limited; fitness apps installed: $(printf '%s\n' "$_fst" | sed -n 's/^installed=//p'), already in force without a record: $(printf '%s\n' "$_fst" | sed -n 's/^preset=//p'), refused by Android: $(printf '%s\n' "$_fst" | sed -n 's/^refused=//p')  [$(printf '%s\n' "$_fst" | sed -n 's/^names=//p')]"
fi
if [ -s /data/adb/asb/wakelock_restricted ]; then
  NOTE "$(wc -l < /data/adb/asb/wakelock_restricted) app(s) moved to restricted by ASB - undone on uninstall:"
  # Named (fix136): the count alone hid that one of them was Signal.
  while IFS= read -r _wlr; do [ -n "$_wlr" ] && P "      $_wlr"; done < /data/adb/asb/wakelock_restricted
fi

SEC "5b. HAPTICS"
_h_lvl="$(cfg haptic_strength)"
case "$_h_lvl" in
  ''|-1|auto|stock) NOTE "haptic_strength = stock (not managed by ASB)" ;;
  *)
    NOTE "haptic_strength = ${_h_lvl}/10, touch = $(cfg haptic_touch_strength)"
    # The coarse Android keys are a gate, not a level: they were already at 3 on the
    # devices this was built for, which is why setting them alone did nothing. What is
    # felt is the OEM stepless value, so that is what gets verified.
    _h_want=$(( ${_h_lvl:-0} * 2400 / 10 ))
    V "  notification stepless amplitude" "$_h_want" \
      "$(settings get system notification_stepless_vibration_intensity 2>/dev/null)" eq
    V "  ring stepless amplitude" "$_h_want" \
      "$(settings get system ring_stepless_vibration_intensity 2>/dev/null)" eq
    V "  coarse gate open (notification_vibration_intensity)" "3" \
      "$(settings get system notification_vibration_intensity 2>/dev/null)" eq
    NOTE "a live value BELOW the wanted one means the vibrator service rejected it and the script stepped down"
    ;;
esac

SEC "6. CAMERA"
_cam_plat="$(gp ro.board.platform)"
[ -z "$_cam_plat" ] && _cam_plat="$(gp ro.hardware.chipname)"
_is_pineapple=0
case "$_cam_plat" in pineapple|sm8650*) _is_pineapple=1 ;; esac

# --- 6.0 Camera bind evidence: where the retouch list / tone table should come from ---
# The live view depends on the namespace you read it from, so name all three: the bind
# manifest, the payload it points at, and what init's namespace (the one the camera HAL
# lives in) shows at the live path.
_cbm=/data/adb/asb/odm_bind_manifest.txt
if [ -f "$_cbm" ]; then
  _cbn=0
  while IFS='|' read -r _cbt _cbp; do
    case "$_cbt" in */camera/*) : ;; *) continue ;; esac
    _cbn=$((_cbn + 1))
    _cbpa="$(grep -c '"packageName"' "$_cbp" 2>/dev/null)"
    _cbmnt=no; grep -qs " $_cbt " /proc/1/mountinfo && _cbmnt=yes
    _cbinit=""
    command -v nsenter >/dev/null 2>&1 && _cbinit="$(nsenter -t 1 -m -- grep -c '"packageName"' "$_cbt" 2>/dev/null)"
    case "$_cbt" in
      *video_beauty*) NOTE "camera bind: $_cbt  payload apps=${_cbpa:-?}  bound in init ns=$_cbmnt  init-ns apps=${_cbinit:-?}" ;;
      *) NOTE "camera bind: $_cbt  payload=$([ -f "$_cbp" ] && echo present || echo MISSING)  bound in init ns=$_cbmnt" ;;
    esac
  done < "$_cbm"
  [ "$_cbn" = 0 ] && NOTE "camera bind: none queued in odm_bind_manifest.txt (the camera reads stock files)"
else
  NOTE "camera bind: no odm_bind_manifest.txt"
fi
grep 'odm_bind' /data/adb/asb/vendor_mounts.log 2>/dev/null | tail -n 6 | while IFS= read -r _cbl; do P "    $_cbl"; done
# Read-back per manifest line (live = init's namespace reads the payload). A root
# manager may already expose the same bytes through its module/overlay path, so a
# separate visible bind mount is not required when state=live. Do not call that a
# staged/live mismatch; NOT_LIVE and payload_missing remain different states.
camera_bind_readback_note() {
  NOTE "bind read-back: $1"
  case "$1" in
    *" state=live mounted=no")
      NOTE "  content already matches the payload through the live module/overlay path; no separate visible bind mount is required - not a mismatch" ;;
  esac
}
if [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_odm_rebind.sh ]; then
  sh /data/adb/modules/AutoSystemBoost/runtime/asb_odm_rebind.sh status 2>/dev/null \
    | while IFS= read -r _cbl; do camera_bind_readback_note "$_cbl"; done
fi
# Every layer on the camera paths, as init sees them, and the module's own copies - if a
# root-manager layer (magic mount, NoMount, overlayfs) sits in front of the bind, this is
# the line that names it.
grep -s '/camera' /proc/1/mountinfo | awk '{print "    mount: " $5 "  fs=" $(NF-2) "  src=" $(NF-1)}' | head -n 8 \
  | while IFS= read -r _cbl; do P "$_cbl"; done
for _cbf in /data/adb/modules/AutoSystemBoost/odm/etc/camera/config/video_beauty_default_config \
            /data/adb/modules/AutoSystemBoost/odm/etc/camera/conf_tuning_params.json; do
  [ -f "$_cbf" ] || { NOTE "module copy absent: $_cbf"; continue; }
  case "$_cbf" in
    *video_beauty*) NOTE "module copy: video_beauty apps=$(grep -c '"packageName"' "$_cbf" 2>/dev/null)" ;;
    *) NOTE "module copy: conf_tuning BlendWeight=$(grep -m1 -o '"BlendWeight"[^]]*]' "$_cbf" 2>/dev/null | sed 's/.*\[//;s/\]//')" ;;
  esac
done
# OP15 test58: "ls && grep" gave two lines, the path in the note and "id=nomount" bare under
# it. One line: the metamodule's id (and version when its module.prop has one).
_cbmp="${ASB_DIAG_METAMODULE:-/data/adb/metamodule}/module.prop"
if [ -f "$_cbmp" ]; then
  _cbmi="$(grep -m1 '^id=' "$_cbmp" 2>/dev/null | cut -d= -f2- | tr -cd 'A-Za-z0-9._-')"
  _cbmv="$(grep -m1 '^version=' "$_cbmp" 2>/dev/null | cut -d= -f2- | tr -cd 'A-Za-z0-9._ ()-' | cut -c1-40)"
  NOTE "metamodule: ${_cbmi:-id not set}${_cbmv:+ $_cbmv} ($_cbmp)"
else
  NOTE "metamodule: none"
fi

# --- 6a. Multicamera HAL props (the crash is in ChiMcxRoiTranslator) ---
P "  multicamera / HAL props:"
for _p in \
    ro.vendor.oplus.camera.isHasselbladCamera \
    ro.vendor.oplus.camera.isSupportExplorer \
    persist.vendor.camera.video.4k60.eis.enable \
    persist.vendor.camera.mfnr.enable \
    persist.vendor.camera.multiframe.nr.enable \
    persist.vendor.camera.dual_camera_sat \
    persist.vendor.camera.sat.fallback.dist \
    vendor.camera.aux.packagelist \
    ro.vendor.oplus.camera.backCamSize; do
  P "    $_p = $(gp $_p)"
done
# camera provider service health (the process that SIGABRTs on OP12)
P "  camera provider service: init.svc=$(gp init.svc.vendor.camera-provider) cameraserver=$(gp init.svc.cameraserver)"

# --- 6b. OP12 camera env: must MATCH the proven-working module, and /odm must
#     stay in sync with /vendor/odm (a desync between the two is the prime
#     multicamera-HAL crash suspect on APatch). ---
if [ "$_is_pineapple" = "1" ]; then
  NOTE "platform=$_cam_plat -> OP12: camera overlay should match the known-good module; /odm and /vendor/odm must agree"
  # CRITICAL: compare media_profiles on the real /odm partition vs /vendor/odm.
  _mp_odm="/odm/etc/camera/media_profiles.xml"
  _mp_vodm="/vendor/odm/etc/camera/media_profiles.xml"
  _sz_odm="$( [ -f "$_mp_odm" ] && wc -c < "$_mp_odm" 2>/dev/null | tr -d ' ' )"
  _sz_vodm="$( [ -f "$_mp_vodm" ] && wc -c < "$_mp_vodm" 2>/dev/null | tr -d ' ' )"
  P "  media_profiles sizes: /odm=${_sz_odm:-absent}  /vendor/odm=${_sz_vodm:-absent}"
  if [ -n "$_sz_odm" ] && [ -n "$_sz_vodm" ]; then
    if [ "$_sz_odm" = "$_sz_vodm" ]; then
      P "  [PASS] /odm and /vendor/odm media_profiles agree (no desync)"; PASS=$((PASS+1))
    else
      V "  /odm vs /vendor/odm media_profiles DESYNC (HAL crash suspect)" "in-sync" "odm=${_sz_odm}/vodm=${_sz_vodm}" eq
    fi
  fi
  # Owner/timestamp tell us whether the module wrote /vendor/odm directly (group
  # shell + recent date) vs a clean magic-mount. Informational, helps debugging.
  if [ -f "$_mp_vodm" ]; then
    _own="$(ls -l "$_mp_vodm" 2>/dev/null | awk '{print $3":"$4}')"
    P "  /vendor/odm media_profiles owner = ${_own:-?} (root:root = stock/mount, *:shell = module wrote it)"
  fi
  # conf_tuning / video_beauty presence (these SHOULD be present now — we apply
  # the same overlay as the working module, no longer a camera-off).
  for VB in /odm/etc/camera/config/video_beauty_default_config \
            /vendor/odm/etc/camera/config/video_beauty_default_config; do
    [ -f "$VB" ] || continue
    # A comment starts a line. "//" anywhere else is data.
    #
    # grep -c '//' counted every double slash in the file, including the ones inside string
    # values - a URL, a path, an escaped separator. That made this check fail on all six
    # devices in a cross-device sweep, including ones whose file ASB never touched, and a
    # red line that is always red tells you nothing.
    camera_json_comment_verdict "$VB"
  done
  # multicamera/HAL props that must be live for configure_streams to succeed.
  P "  multicamera props live:"
  for _p in persist.vendor.camera.mfnr.enable ro.vendor.oplus.camera.isSupportExplorer \
            persist.camera.dual_camera_sat persist.vendor.camera.sat.fallback.dist; do
    P "    $_p = $(gp $_p)"
  done
else
  # --- 6c. OP13/OP15: camera overlays SHOULD be applied ---
  for VB in /odm/etc/camera/config/video_beauty_default_config /vendor/odm/etc/camera/config/video_beauty_default_config; do
    [ -f "$VB" ] || continue
    P "  file: $VB"
    _ct_present="$(firstf '/odm/etc/camera/conf_tuning_params.json' '/vendor/odm/etc/camera/conf_tuning_params.json')"
    if [ -n "$_ct_present" ]; then
      # When the overlay is not visible to us, these are not module failures.
      #
      # asbdiag runs outside the camera's mount namespace, so on a private-namespace mount
      # it reads the same stock file the camera does. Reporting FAIL there says the tweak
      # broke, when what actually happened is the overlay never reached either of us - and
      # five of ten failures in a field report came from this one cause, dragging pass_ratio
      # to 69% on a phone whose module was working as designed.
      #
      # The grade record is the evidence that ASB did its part: it is written when the
      # grader runs. Present grade + stock live file = a mount problem, and the report
      # should say so instead of blaming the tweak.
      _cam_graded="$(cat /data/adb/asb/grade_marks/*.mark 2>/dev/null | head -1)"
      # Judge what init's namespace (the camera HAL) reads; the note only fits when that copy is graded
      # or cannot be read from here.
      _vb_n=""; _vb_tg=""
      if _ns_enter; then
        _vb_n="$(nsenter -t 1 -m -- grep -c packageName "$VB" 2>/dev/null)"
        _vb_tg="$(nsenter -t 1 -m -- grep -c org.telegram.messenger "$VB" 2>/dev/null)"
      fi
      if [ -n "$_cam_graded" ] && ! grep -q "org.telegram.messenger" "$VB" 2>/dev/null && { [ -z "$_vb_tg" ] || [ "$_vb_tg" -gt 0 ] 2>/dev/null; }; then
        NOTE "camera overlay not visible from here - graded file exists but $VB is stock"
        NOTE "  (private-namespace mount${_vb_tg:+: the init namespace reads the graded file}; not a tweak failure)"
      else
        V "  retouch app count >= 7" "7" "${_vb_n:-$(grep -c packageName "$VB" 2>/dev/null)}" ge
        V "  Telegram present" "1" "${_vb_tg:-$(grep -c org.telegram.messenger "$VB" 2>/dev/null)}" ge
      fi
    else
      NA=$((NA+2))
      P "  [N/A ] retouch/Telegram content is OP15 camera-tone specific (no conf_tuning on this model)"
    fi
    camera_json_comment_verdict "$VB"
  done
  CT="$(firstf '/odm/etc/camera/conf_tuning_params.json' '/vendor/odm/etc/camera/conf_tuning_params.json')"
  # Judge the tone table as the camera HAL reads it: through init's namespace. asbdiag can
  # run in a namespace of its own where a bind made later in init's never shows - the field
  # diag read stock here while init's namespace held the bound, graded copy.
  if [ -n "$CT" ] && command -v nsenter >/dev/null 2>&1; then
    _ct_init="${TMPDIR:-/data/local/tmp}/asbdiag_ct_init.$$"
    if nsenter -t 1 -m -- cat "$CT" > "$_ct_init" 2>/dev/null && [ -s "$_ct_init" ]; then
      cmp -s "$_ct_init" "$CT" 2>/dev/null \
        || NOTE "tone table differs between this shell and init's namespace - checks below use init's (what the camera HAL reads)"
      CT_SHOWN="$CT"; CT="$_ct_init"
    else
      rm -f "$_ct_init" 2>/dev/null
    fi
  fi
  _ctp=/data/adb/asb/odm_patched/odm/etc/camera/conf_tuning_params.json
  [ -f "$_ctp" ] && NOTE "bind payload BlendWeight: $(grep -m1 -o '"BlendWeight"[^]]*]' "$_ctp" 2>/dev/null | sed 's/.*\[//;s/\]//')"
  if [ -n "$CT" ]; then
    P "  file: ${CT_SHOWN:-$CT}"
    # sunsetBrightScale is deliberately NOT written any more.
    #
    # The old sed grader pinned it to 0.9 so boosted warm skies would not clip.
    # The current grader is purely relative - it multiplies what the firmware ships and writes
    # no absolute tone values at all - so this check asserted behaviour that was removed on
    # purpose, and reported FAIL on a device where nothing was wrong.
    NOTE "sunsetBrightScale = $(grep -o '"sunsetBrightScale": *[0-9.]*' "$CT" 2>/dev/null | head -1 | grep -o '[0-9.]*$') (informational: the relative grader does not set this)"
    # Camera grade is driven by CAMERA_LEVEL (0..4 slider).
    # Mirror the runtime value table (runtime/asb_tweaks.sh) so the expected
    # sunsetSatScale/blueSatParam match the user's actual level instead of false-FAILing
    # against the old fixed aggressive numbers.
    _clvl="$(cfg CAMERA_LEVEL)"
    _caggr="$(cfg CAMERA_AGGRESSIVE)"
    if [ -z "$_clvl" ] || [ "$_clvl" = "0" ]; then
      [ "${_caggr:-0}" = "1" ] && _clvl=3 || _clvl=0
    fi
    NOTE "CAMERA_LEVEL = ${_clvl} (legacy CAMERA_AGGRESSIVE=${_caggr:-0} maps to level 3)"
    if [ "${_clvl:-0}" -ge 1 ] 2>/dev/null; then
      _cam_soc="$(getprop ro.board.platform 2>/dev/null)"
      [ -z "$_cam_soc" ] && _cam_soc="$(getprop ro.hardware.chipname 2>/dev/null)"
      # Grading is a RATIO now, so there is no single expected number to compare against - the
      # result depends on what the device shipped.
      # Checking "does it differ from the stock file" is the honest test, and it is also the
      # one that would have caught the two ways this silently did nothing: rules that matched
      # no value, and a hook that graded a file something else overwrote.
      # The device's own saved stock copy first: the literal is OP15's and passes on other models' stock tables.
      _cam_stock_bw="$(grep -m1 -o '"BlendWeight"[^]]*]' /data/adb/asb/tweak_base/odm_etc_camera_conf_tuning_params.json.asbbase 2>/dev/null | sed 's/.*\[//;s/\]//')"
      _cam_stock_bw="${_cam_stock_bw:-0.35, 0.5, 0.7}"
      _cam_live_bw="$(grep -m1 -o '"BlendWeight"[^]]*]' "$CT" 2>/dev/null | sed 's/.*\[//;s/\]//')"
      V "  grade(lvl$_clvl) live file differs from stock" "not [$_cam_stock_bw]" \
        "$(if [ "$_cam_live_bw" = "$_cam_stock_bw" ]; then printf '[%s]' "$_cam_live_bw"; \
           else printf 'not [%s]' "$_cam_stock_bw"; fi)" eq
      NOTE "grain=$(cfg CAMERA_GRAIN) contrast=$(cfg CAMERA_CONTRAST) portrait=$(cfg CAMERA_PORTRAIT) lowlight=$(cfg CAMERA_LOWLIGHT)  (3/3/0/0 = stock)"
      # Portrait weights ship at zero and cannot be scaled, so they are set absolutely -
      # worth checking separately because a zero here means the setting did nothing.
      if [ "$(cfg CAMERA_PORTRAIT)" != "0" ] && [ -n "$(cfg CAMERA_PORTRAIT)" ]; then
        # Read FaceBlendWeight from a PORTRAIT block, and test for zero numerically.
        #
        # Face, not Skin: Skin already ships non-zero in two of the three portrait blocks
        # (0.15), so a check built on it passes on a completely untouched device and can never
        # tell you the setting did nothing.
        #
        # It also used to grep the whole file and take the first weight it saw - which lives in
        # a non-portrait block, where zero is correct and expected.
        # The all-zero filter matched the literal text "0.0, 0.0, 0.0" only, so once the grader
        # rewrote those zeros as "0, 0, 0" the filter stopped catching them, the zero row
        # survived, and the check reported PASS while printing "0, 0, 0" as its own evidence.
        _cam_skin="$(sed -n '/EnhanceNet[A-Za-z]*PortraitParams/,/}/p' "$CT" 2>/dev/null \
                     | grep -o '"FaceBlendWeight"[^]]*]' \
                     | sed 's/.*\[//;s/\]//' \
                     | awk -F, '{ for (i=1;i<=NF;i++) { gsub(/ /,"",$i); if ($i+0 != 0) { print; break } } }' \
                     | head -1)"
        _cam_pb="$(sed -n '/EnhanceNet[A-Za-z]*PortraitParams/,/}/p' "$CT" 2>/dev/null | grep -c '"FaceBlendWeight"')"
        if [ -n "$_cam_skin" ]; then V "  portrait AI weights are non-zero" "present" "$_cam_skin" present
        elif [ "${_cam_pb:-0}" -gt 0 ] 2>/dev/null; then V "  portrait AI weights are non-zero" "non-zero" "0, 0, 0" eq
        else V "  portrait AI weights are non-zero" "present" "" present; fi
      fi
      _row="$_clvl"
      case "$_cam_soc" in sun|sm8750*) _row=$((_clvl - 1)); [ "$_row" -lt 1 ] && _row=1 ;; esac
      _exp_sss=""; _exp_bsat=""
      if [ -n "$_exp_sss" ]; then
        V "  grade(lvl$_clvl) sunsetSatScale=$_exp_sss" "$_exp_sss" "$(grep -o '"sunsetSatScale": *[0-9.]*' "$CT" 2>/dev/null | head -1 | grep -o '[0-9.]*$')" eq
        _inj="$(cfg CAMERA_AGGRESSIVE_INJECT)"; NOTE "inject mode = ${_inj:-safe}"
        if [ "${_inj:-safe}" = "aggressive" ]; then
          V "  grade(lvl$_clvl) blueSatParam=$_exp_bsat" "$_exp_bsat" "$(grep -o '"blueSatParam": *[0-9.]*' "$CT" 2>/dev/null | head -1 | grep -o '[0-9.]*$')" eq
        fi
      fi
    else
      OFF "camera grade checks - CAMERA_LEVEL=0, the tone table is left stock" "CAMERA_LEVEL"
    fi
  else
    NOTE "conf_tuning_params.json absent"
  fi
  # Read the bitrate from the file the recording pipeline actually uses AND that the module can
  # overlay.
  # On OP15 the camera's own /odm/etc/camera/media_profiles sits on a read-only opex partition
  # the module can't touch, so checking it reports stock and falsely fails — the media
  # framework reads the bitrate from /vendor/etc/media_profiles*.xml, which ASB DOES overlay
  # and lift.
  CMP="$(firstf '/vendor/etc/media_profiles.xml' '/vendor/etc/media_profiles_V1_0.xml' '/odm/etc/camera/media_profiles.xml' '/vendor/odm/etc/camera/media_profiles.xml')"
  if [ -n "$CMP" ]; then
    _br=$(awk '/quality="1080p"/{f=1} f&&/bitRate=/{match($0,/bitRate="[0-9]+"/);print substr($0,RSTART+9,RLENGTH-10);exit}' "$CMP" 2>/dev/null)
    case "$_cam_plat" in canoe|sm8850*) _bexp=40000000 ;; *) _bexp=37300000 ;; esac
    # Same overlay dependency as the mixer tweaks above: the media profile is patched
    # into the /vendor overlay, so with VENDOR_OVERLAY=0 the stock value is expected.
    _vov2="$(grep -E '^[[:space:]]*VENDOR_OVERLAY=' "$MODDIR/features.conf" 2>/dev/null \
             | head -1 | sed 's/.*=//' | tr -d ' \r' | cut -d'#' -f1)"
    if [ "${_vov2:-0}" = "1" ]; then
      V "  1080p video bitrate raised" "$_bexp" "$_br" eq
    else
      NOTE "  1080p bitrate needs the /vendor overlay (VENDOR_OVERLAY=0) - not checked"
    fi
  fi
fi
[ -n "${_ct_init:-}" ] && rm -f "$_ct_init" 2>/dev/null

SEC "6a. CAMERA TOOLS  (USB webcam readiness, camera app compilation, measured launches)"
_ctx="$MODDIR/runtime/asb_camera_tools.sh"
if [ -f "$_ctx" ]; then
  sh "$_ctx" status 2>/dev/null | while IFS= read -r _ctl; do P "  $_ctl"; done
  P "  USB gadget HAL        : $(svc usb getGadgetHalVersion 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_.')"
  P "  USB gadget functions  : $(ls -d /config/usb_gadget/*/functions/* 2>/dev/null | sed 's|.*/||' | tr '\n' ' ' | cut -c1-300)"
  P "  ro.usb.uvc.enabled    : $(gp ro.usb.uvc.enabled)"
  P "  webcam service app    : $(pm list packages 2>/dev/null | grep -c 'package:com.android.DeviceAsWebcam$') installed, $(pm list packages -d 2>/dev/null | grep -c 'package:com.android.DeviceAsWebcam$') disabled"
  if [ -s /data/adb/asb/camera_tools/log ]; then
    P "  camera tools log (last 20 lines):"
    tail -n 20 /data/adb/asb/camera_tools/log 2>/dev/null | while IFS= read -r _ctl; do P "    $_ctl"; done
  fi
  _ctc="$(dumpsys media.camera.proxy 2>/dev/null | grep -iE 'latency|open|close' | tail -n 8)"
  [ -n "$_ctc" ] && { P "  camera service proxy (open/close events):"; printf '%s\n' "$_ctc" | cut -c1-200 | while IFS= read -r _ctl; do P "    $_ctl"; done; }
  # Plan K2/K3 probe: can a style be applied without a reboot on this phone?
  #   route=live      the camera tone table is bound from the ASB payload and init's namespace
  #                   reads it back, and a stock baseline exists - the WebUI applies styles
  #                   at once and offers "stock for a minute";
  #   route=reboot    reason names what is missing (no_bind, not_live, no_stock_base, ...);
  #                   the WebUI then says "after a reboot" and hides the comparison.
  #   state/why/restart: the last live apply in this boot (restart=done: provider and
  #                   cameraserver came back with new pids; slow: not within 15 s).
  # Whether the camera really re-reads the table after the restart is checked by eye:
  # two photos of one scene, one during "stock for a minute", one after.
  P "  live style route (plan K2/K3):"
  sh "$_ctx" grade status 2>/dev/null | while IFS= read -r _ctl; do P "    $_ctl"; done
  [ -s /data/adb/asb/camera_tools/styles ] && P "    saved custom styles: $(grep -c . /data/adb/asb/camera_tools/styles 2>/dev/null)"
  # Plan K5: what the camera service reports per camera, and which of the keys the five
  # photo sliders scale exist in this firmware's tuning file (0 = that slider has nothing
  # to change on this phone).
  P "  camera passport (plan K5):"
  sh "$_ctx" passport 2>/dev/null | head -n 20 | while IFS= read -r _ctl; do P "    $_ctl"; done
  # Plan K6: the thermal HAL's first throttling threshold for skin sensors against the
  # current reading. state=no_limit: the firmware reports no threshold, nothing is invented.
  P "  thermal headroom (plan K6): $(sh "$_ctx" thermal 2>/dev/null)"
else
  NOTE "camera tools helper not installed"
fi
# Plan K4 probe (read-only): are the camera's tuning files split per camera module or per
# video mode on this phone, and could ASB's existing mechanism reach them? The mechanism
# binds files under /odm/etc/camera (odm_bind_manifest.txt) and scales the keys of
# asb_camera_grade.sh, so a file is "reachable" only when it lives there AND carries those
# keys. Name hints are only hints: the verdict line counts files, the owner reads the names.
#   K4 verdict: split_files=N reachable=M ... -> N=0 or M=0 means per-camera/video tabs have
#   nothing to work on with the current mechanism (the idea is dropped or needs a new one).
P "  K4 probe - per-camera / video tuning files:"
_k4_keys='Rgb2YuvParams|BlendWeight|BnScale|QbcScale|addNoiseWeight|[Cc]ontrastScale|SatuColorScale'
_k4_files() { find /odm/etc/camera /vendor/etc/camera /my_product/etc/camera /odm/etc/camera/config -maxdepth 2 -type f 2>/dev/null | sort -u | head -n 300; }
# "<per camera> <video> <path>" of every file whose name hints at either, then "n <files seen>":
# one process for all the names instead of four for each.
_k4_named() {
  _k4_files | awk '{ b = $0; sub(/.*\//, "", b); b = tolower(b)
      c = (b ~ /front|rear|back|main|wide|uw|ultra|tele|macro|sensor|imx[0-9]|ov[0-9]|s5k|jn[0-9]|hp[0-9]|lyt|cam[0-9]|_[0-9]+[_.]/)
      v = (b ~ /video|record|movie|eis|hdr10|dolby|vid_|_vid/)
      if (c || v) print c + 0, v + 0, $0 }
    END { print "n", NR }'
}
_k4_probe() {
  _k4_n=0; _k4_split=0; _k4_reach=0; _k4_video=0; _k4_vreach=0
  while read -r _k4cam _k4vid _k4f; do
    [ "$_k4cam" != n ] || { _k4_n="$_k4vid"; continue; }
    [ -n "$_k4f" ] || continue
    _k4sz="$(wc -c < "$_k4f" 2>/dev/null)"; _k4sz="${_k4sz##* }"
    _k4k=0
    [ "${_k4sz:-0}" -le 8388608 ] 2>/dev/null && { _k4k="$(grep -oE "\"[A-Za-z0-9_]*($_k4_keys)[A-Za-z0-9_]*\"" "$_k4f" 2>/dev/null | wc -l)"; _k4k="${_k4k##* }"; }
    case "$_k4f" in /odm/etc/camera/*) _k4in=1 ;; *) _k4in=0 ;; esac
    _k4r=no
    if [ "$_k4in" = 1 ] && [ "${_k4k:-0}" -gt 0 ] 2>/dev/null; then _k4r=yes
    elif [ "$_k4in" = 0 ]; then _k4r='no (outside /odm/etc/camera)'
    else _k4r='no (none of the graded keys)'; fi
    [ "$_k4cam" = 1 ] && { _k4_split=$((_k4_split + 1)); [ "$_k4r" = yes ] && _k4_reach=$((_k4_reach + 1)); }
    [ "$_k4vid" = 1 ] && { _k4_video=$((_k4_video + 1)); [ "$_k4r" = yes ] && _k4_vreach=$((_k4_vreach + 1)); }
    [ $((_k4_split + _k4_video)) -le 40 ] && printf '%s\n' "    $_k4f  size=${_k4sz:-?}  per_camera=$_k4cam video=$_k4vid graded_keys=${_k4k:-0} reachable=$_k4r"
  done <<K4
$(_k4_named)
K4
  _k4ct="$(firstf '/odm/etc/camera/conf_tuning_params.json' '/vendor/odm/etc/camera/conf_tuning_params.json')"
  if [ -n "$_k4ct" ]; then
    # Inside the one table ASB already grades: per-camera key prefixes and video/record keys.
    _k4pre=''
    for _k4p in Main1x Main2x UW Tele1 Tele2 Front Macro; do
      _k4c="$(grep -oE "\"${_k4p}_[A-Za-z0-9_]*\"" "$_k4ct" 2>/dev/null | wc -l | tr -d ' ')"
      _k4pre="$_k4pre $_k4p=${_k4c:-0}"
    done
    _k4vk="$(grep -oE '"[A-Za-z0-9_]*([Vv]ideo|[Rr]ecord)[A-Za-z0-9_]*"' "$_k4ct" 2>/dev/null | sort -u)"
    printf '%s\n' "    conf_tuning_params.json per-camera key prefixes:$_k4pre"
    printf '%s\n' "    conf_tuning_params.json video/record keys: $(printf '%s\n' "$_k4vk" | grep -c .) $(printf '%s' "$_k4vk" | head -n 8 | tr '\n' ' ' | cut -c1-200)"
  fi
  printf '%s\n' "    K4 verdict: files=$_k4_n split_per_camera=$_k4_split reachable=$_k4_reach video=$_k4_video video_reachable=$_k4_vreach"
}
# The answer belongs to the firmware, and reading up to 300 files took a good part of this
# section in every report: it is kept with the firmware's fingerprint and a sum over the file
# names, ASB's own list of bound files and the keys looked for, so a camera module or a changed
# binding is read again.
_k4_c="${ASB_K4_CACHE:-/data/adb/asb/k4_probe.txt}"
_k4_fp="$(getprop ro.build.fingerprint 2>/dev/null)"
_k4_sum="$({ _k4_files; cat /data/adb/asb/odm_bind_manifest.txt 2>/dev/null; echo "$_k4_keys"; } | cksum 2>/dev/null)"
_k4_id="# firmware=$_k4_fp sum=$_k4_sum"
_k4_had=''; [ -n "$_k4_fp" ] && [ -n "$_k4_sum" ] && { IFS= read -r _k4_had < "$_k4_c"; } 2>/dev/null
if [ -n "$_k4_had" ] && [ "$_k4_had" = "$_k4_id" ]; then
  while IFS= read -r _k4l; do case "$_k4l" in '#'*) ;; *) P "$_k4l" ;; esac; done < "$_k4_c"
  NOTE "K4 probe: read once for this firmware, from $_k4_c"
else
  _k4_out="$(_k4_probe)"
  P "$_k4_out"
  if [ -n "$_k4_fp" ] && [ -n "$_k4_sum" ]; then
    mkdir -p "${_k4_c%/*}" 2>/dev/null
    { printf '%s\n%s\n' "$_k4_id" "$_k4_out" > "$_k4_c.tmp"; } 2>/dev/null && mv -f "$_k4_c.tmp" "$_k4_c" 2>/dev/null || rm -f "$_k4_c.tmp" 2>/dev/null
  fi
  unset _k4_out
fi

# =====================================================================
SEC "7. PERFORMANCE / CPU / GPU"
P "  CPU policies (scaling max vs hardware max — shows how hard each cluster is capped):"
# Work out the topology so we can label little / mid / prime, matching the
# governor's own classification (first policy = little, last = prime, anything
# between on a 3+ cluster part = mid workhorse).
_pol_dirs="$(ls -d /sys/devices/system/cpu/cpufreq/policy* 2>/dev/null | sort -t'y' -k2 -n)"
_npol="$(echo "$_pol_dirs" | grep -c .)"
_first_pol="$(echo "$_pol_dirs" | head -1)"
_last_pol="$(echo "$_pol_dirs" | tail -1)"
for _pol in $_pol_dirs; do
  [ -d "$_pol" ] || continue
  _cl=$(basename "$_pol")
  _smax=$(cat "$_pol/scaling_max_freq" 2>/dev/null)
  _hmax=$(cat "$_pol/cpuinfo_max_freq" 2>/dev/null)
  _gov=$(cat "$_pol/scaling_governor" 2>/dev/null)
  _pctmax="?"
  if [ -n "$_smax" ] && [ -n "$_hmax" ] && [ "$_hmax" -gt 0 ] 2>/dev/null; then
    _pctmax=$(( _smax * 100 / _hmax ))
  fi
  _tier="big/prime"
  if [ "$_pol" = "$_first_pol" ]; then
    # Six of the eight cores on a 6+2 part (fix146): "little" there read as "the weak
    # cores are capped at 52%" when they carry most of the phone's work.
    _tier="little"; [ "$_npol" -eq 2 ] && _tier="main"
  elif [ "$_pol" = "$_last_pol" ]; then
    _tier="prime"
  elif [ "$_npol" -ge 3 ]; then
    _tier="mid"
  fi
  P "    $_cl ($_tier): max=${_smax}/${_hmax} kHz (${_pctmax}% of hw) gov=$_gov"
done
_gpu_gov="$(cat /sys/class/kgsl/kgsl-3d0/devfreq/governor 2>/dev/null)"
_gpu_pwr="$(cat /sys/class/kgsl/kgsl-3d0/max_pwrlevel 2>/dev/null)"
_gpu_floor="$(cat /sys/class/kgsl/kgsl-3d0/thermal_pwrlevel 2>/dev/null)"
[ "$_gpu_floor" = "0" ] && _gpu_floor=""
if [ -n "$_gpu_gov" ]; then
  P "  GPU: $_gpu_gov  max_pwrlevel=$_gpu_pwr (devfreq-capped)"
else
  # devfreq freq nodes empty (e.g. OP15 Adreno 840) -> ASB caps via pwrlevel.
  P "  GPU: pwrlevel-controlled  max_pwrlevel=$_gpu_pwr${_gpu_floor:+ (thermal limit=level $_gpu_floor)}"
fi
NOTE "tier shows the governor's cluster role; %-of-hw shows the active cap. In"
NOTE "performance every cluster should read ~100%; in battery the prime cluster"
NOTE "is capped low while little/mid keep enough headroom to stay smooth."
# Profile-aware sanity.
_prof_now="$(cat "$MODDIR/current_profile" 2>/dev/null || gp persist.asb.profile)"
_prime_smax=$(cat "$_last_pol/scaling_max_freq" 2>/dev/null)
_prime_hmax=$(cat "$_last_pol/cpuinfo_max_freq" 2>/dev/null)
_prime_pct="?"
if [ -n "$_prime_smax" ] && [ -n "$_prime_hmax" ] && [ "$_prime_hmax" -gt 0 ] 2>/dev/null; then
  _prime_pct=$(( _prime_smax * 100 / _prime_hmax ))
fi
case "$_prof_now" in
  performance)
    # fix191: the line used to say ASB put no cap on Performance - not true. The governor owns the
    # ceilings in Performance and runs its state ladder on the Performance rails: lower in
    # light use, the rail's top under load, and gaming_cpu_max_ceiling_khz in GAMING (the
    # cool-gaming clamp). The shell writes no cap there - that part was right.
    _pf_req="$(grep -m1 '^requested_cpu_max_prime=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    if [ -n "$_prime_smax" ] && [ "${_pf_req:-0}" -gt 0 ] 2>/dev/null && [ "$_prime_smax" -lt "$_pf_req" ] 2>/dev/null; then
      NOTE "performance: prime live scaling_max=${_prime_pct}% of hw - below the ${_pf_req} kHz ASB wrote: a ceiling ASB did not set holds it (vendor thermal or msm_performance, see section 10)"
    else
      NOTE "performance: prime live scaling_max=${_prime_pct}% of hw - the governor's state ladder on the Performance rails (lower in light use, the rail's top under load, gaming_cpu_max_ceiling_khz=$(cfg gaming_cpu_max_ceiling_khz) in GAMING); the shell writes no cap"
    fi
    ;;
  battery)
    # battery SHOULD cap prime. If the live value is already <=70% that confirms
    # ASB's cap; if higher, it may just be the governor sitting high momentarily,
    # so this is a soft check rather than a hard fail.
    if [ "$_prime_pct" != "?" ] && [ "$_prime_pct" -le 70 ] 2>/dev/null; then
      P "  [PASS] battery: prime cluster capped (${_prime_pct}% of hw)"; PASS=$((PASS+1))
    else
      NOTE "battery: prime live scaling_max=${_prime_pct}% of hw (expected <=70%; if this persists under idle, ASB's cap may not be sticking — check the write-test above)"
    fi ;;
  *)
    # fix188: say whose ceiling it is. An OP15 a minute after boot read "prime cluster at 35%"
    # beside "cap written by ASB: prime 1862400" (40 %) - the 35 % was msm_performance's.
    _prime_req="$(grep -m1 '^requested_cpu_max_prime=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
    if [ -n "$_prime_smax" ] && [ "${_prime_req:-0}" -gt 0 ] 2>/dev/null && [ "$_prime_smax" -lt "$_prime_req" ] 2>/dev/null; then
      NOTE "profile=$_prof_now -> prime cluster at ${_prime_pct}% of hw - below the ${_prime_req} kHz ASB wrote: a ceiling ASB did not set holds it (vendor thermal or msm_performance, see section 10)"
    else
      NOTE "profile=$_prof_now -> prime cluster at ${_prime_pct}% of hw (balanced/smart vary by load)"
    fi ;;
esac
# cool gaming
_cool="$(cfg cool_gaming)"; NOTE "cool_gaming toggle = ${_cool:-0}"
QAPE="$(firstf '/vendor/etc/perf/qapegameconfig.txt' '/odm/etc/perf/qapegameconfig.txt')"
[ -n "$QAPE" ] && NOTE "qapegameconfig present: $QAPE" || NOTE "qapegameconfig absent (normal on OP12)"
# thermal
P "  thermal: $(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null) (zone0 raw)"

# =====================================================================
SEC "7b. MEMORY / LMKD / ZRAM"
# RAM overview
if [ -r /proc/meminfo ]; then
  _memtot=$(grep -m1 MemTotal /proc/meminfo | awk '{print $2}')
  _memfree=$(grep -m1 MemAvailable /proc/meminfo | awk '{print $2}')
  P "  RAM: total=$((${_memtot:-0}/1024))MB available=$((${_memfree:-0}/1024))MB"
  # Detailed breakdown so we can see WHAT occupies RAM (the headline "available" number swings
  # with whatever apps are open at snapshot time, which makes cross-profile comparisons
  # misleading).
  _mi() { grep -m1 "^$1:" /proc/meminfo 2>/dev/null | awk '{print $2}'; }
  _mb() { echo "$(( ${1:-0} / 1024 ))MB"; }
  _free=$(_mi MemFree); _cached=$(_mi Cached); _buffers=$(_mi Buffers)
  _srecl=$(_mi SReclaimable); _sunrecl=$(_mi SUnreclaim); _shmem=$(_mi Shmem)
  _aanon=$(_mi 'Active(anon)'); _ianon=$(_mi 'Inactive(anon)')
  _afile=$(_mi 'Active(file)'); _ifile=$(_mi 'Inactive(file)')
  _swcached=$(_mi SwapCached); _mapped=$(_mi Mapped); _kreclaim=$(_mi KReclaimable)
  P "    MemFree=$(_mb $_free)  Cached=$(_mb $_cached)  Buffers=$(_mb $_buffers)  SwapCached=$(_mb $_swcached)"
  P "    Active(anon)=$(_mb $_aanon)  Inactive(anon)=$(_mb $_ianon)   <- real app (anon) memory"
  P "    Active(file)=$(_mb $_afile)  Inactive(file)=$(_mb $_ifile)   <- file cache (reclaimable)"
  P "    SReclaimable=$(_mb $_srecl)  SUnreclaim=$(_mb $_sunrecl)  KReclaimable=$(_mb $_kreclaim)  Shmem=$(_mb $_shmem)  Mapped=$(_mb $_mapped)"
  # Derived: reclaimable cache that the kernel can hand back under pressure, vs
  # genuinely committed memory. This is the apples-to-apples figure to compare
  # across profiles, not the raw "available".
  _reclaimable=$(( ${_cached:-0} + ${_buffers:-0} + ${_srecl:-0} ))
  _anon=$(( ${_aanon:-0} + ${_ianon:-0} ))
  P "    => reclaimable cache ~$(_mb $_reclaimable), committed app(anon) ~$(_mb $_anon)"
  NOTE "compare app(anon) across profiles, NOT 'available' — 'available' swings with whatever is open at snapshot time"
fi
# swap / zram
if [ -r /proc/swaps ]; then
  P "  swap devices:"
  tail -n +2 /proc/swaps 2>/dev/null | while read _sn _st _ssz _su _sp; do
    P "    $_sn ($_st) size=$((${_ssz:-0}/1024))MB used=$((${_su:-0}/1024))MB"
  done
fi
for _zr in /sys/block/zram0/comp_algorithm /sys/block/zram0/disksize /sys/block/zram0/mem_limit /sys/block/zram0/mm_stat /sys/block/zram0/io_stat; do
  [ -r "$_zr" ] && P "    zram $(basename $_zr): $(cat $_zr 2>/dev/null | tr '\n' ' ')"
done
if [ -r /proc/pressure/memory ]; then
  P "  memory PSI (read-only):"
  sed 's/^/    /' /proc/pressure/memory 2>/dev/null
  # avg10/avg60 straight after boot measure app restore and dexopt, not steady use.
  _psi_up="$(cut -d. -f1 /proc/uptime 2>/dev/null)"
  case "$_psi_up" in ''|*[!0-9]*) _psi_up=99999 ;; esac
  if [ "$_psi_up" -lt 600 ]; then
    NOTE "  phone booted ${_psi_up}s ago: avg10/avg60 reflect boot-time app restore - compare avg300 or re-run after ~10 min"
  fi
  # Screen-on memory stalls the Smart tuner reacted to (fix108/fix111): swappiness is
  # raised to profile+20 while PSI full avg10 >= 2.
  _msn="$(grep -m1 '^mem_stall_now=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _mse="$(grep -m1 '^mem_stall_entries=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  [ -n "$_mse" ] && NOTE "  screen-on memory stalls since governor start: ${_mse} (now: ${_msn:-0}) - swappiness raised while one lasts, unless the stall is the phone waiting for app memory to come back out of zram"
  # V67-test14: what the last stall was waiting for (the tuner's own note; refaults since its previous run).
  _mst="$(head -n 1 /dev/.asb/sdt_stall 2>/dev/null)"
  case "$_mst" in
    kept\|*|raised\|*)
      _msa="$(printf '%s\n' "$_mst" | sed -n 's/.*|anon=\([0-9-]*\)|.*/\1/p')"; _msf="$(printf '%s\n' "$_mst" | sed -n 's/.*|file=\([0-9-]*\)|.*/\1/p')"
      _msw="$(printf '%s\n' "$_mst" | sed -n 's/.*|swp=\([0-9]*\)|.*/\1/p')"
      case "$_mst" in
        kept*) NOTE "  last stall: waiting for app memory from zram (${_msa:-?} app page(s) faulted back, ${_msf:-?} file) - swappiness kept at ${_msw:-?}" ;;
        *) NOTE "  last stall: file pages (${_msf:-?} faulted back, ${_msa:-?} app) or no counters - swappiness raised to ${_msw:-?}" ;;
      esac ;;
  esac
else
  NOTE "memory PSI unavailable on this kernel (no policy is changed)"
fi
# LMKD tunables ASB may touch. The two headers used to print back to back, so the lmk
# props appeared under "OEM toggles" and the LMKD header stood empty.
P "  LMKD / vmpressure props:"
for _p in ro.lmk.use_psi ro.lmk.thrashing_limit ro.lmk.swap_util_max \
          persist.device_config.lmkd_native.thrashing_limit \
          persist.sys.lmkd.camera_adaptive_lmk.enable; do
  P "    $_p = $(gp $_p)"
done
# OEM system toggles ASB can optionally manage (only when UX_MANAGE_OEM_TOGGLES=1).
P "  OEM toggles (managed only if UX_MANAGE_OEM_TOGGLES=1):"
for _ot in ram_expand_size adaptive_battery_management_enabled sem_low_heat_mode; do
  P "    settings global $_ot = $(settings get global $_ot 2>/dev/null)"
done
# kernel VM tunables
P "  kernel VM:"
for _vm in swappiness vfs_cache_pressure watermark_scale_factor; do
  [ -r "/proc/sys/vm/$_vm" ] && P "    vm.$_vm = $(cat /proc/sys/vm/$_vm 2>/dev/null)"
done
# memory cgroup presence (ASB BG_TRIM depends on memcg)
# The groups the BG_TRIM writer targets: per-app v2 groups at the root, or under apps/ (Android 15+).
_memcg="$(firstf '/sys/fs/cgroup/uid_*/memory.low' '/sys/fs/cgroup/apps/uid_*/memory.low')"; _memcg="${_memcg%/uid_*}"
# Say which half is missing, not that the whole tweak is limited.
#
# BG_TRIM has two mechanisms: memory cgroups, and standby buckets via am set-standby-bucket.
# Only the first needs memcg. The old wording - "BG_TRIM limited" - read as "this does not
# work here", and that is how a CPH2769 owner took it, on a device logging 2744 timer
# wakeups a session: exactly what buckets are for, and buckets were running the whole time.
if [ -n "$_memcg" ]; then
  NOTE "memcg present: $_memcg (BG_TRIM: memory limits + standby buckets)"
else
  NOTE "no memcg path (BG_TRIM: standby buckets only - memory limits unavailable here)"
fi
_bgtrim="$(cfg BG_TRIM_LEVEL)"; NOTE "BG_TRIM_LEVEL = ${_bgtrim:-safe}"
# Athena state. ASB never disables com.oplus.athena, but older builds did and did not
# record it, so uninstall could not restore it either. Surfacing it here means a tester
# who sees it disabled can tell at a glance whether the module is responsible.
if pm list packages -d 2>/dev/null | grep -q '^package:com.oplus.athena$'; then
  if grep -q "^pm|com.oplus.athena|" /data/adb/asb/baseline.txt 2>/dev/null; then
    NOTE "com.oplus.athena DISABLED by ASB (recorded in baseline; uninstall will restore it)"
  else
    NOTE "com.oplus.athena DISABLED, but NOT by this build - no baseline record. Likely a"
    NOTE "  leftover from an older ASB. Restore with: pm enable com.oplus.athena"
  fi
elif [ "$(cfg athena_service)" = off ]; then
  NOTE "com.oplus.athena enabled; its AthenaService component (the background-app killer) is $(dumpsys package com.oplus.athena 2>/dev/null | awk '/disabledComponents:/ { d = 1; next } NF != 1 || /:$/ { d = 0 } d && /AthenaService/ { f = 1 } END { print (f ? "disabled" : "not listed as disabled") }') - athena_service=off"
else
  NOTE "com.oplus.athena enabled (ASB does not disable it)"
fi

# Optional package tweaks: report their exposed package state and ASB baseline ownership
# without applying anything. Missing dump fields remain `unknown`; they are not treated as
# proof that a package or capability is absent.
if [ -f "$MODDIR/runtime/asb_heytap_mcs.sh" ]; then
  _pt_hey="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_heytap_mcs.sh" status 2>/dev/null | tr '\n' ' ')"
  NOTE "HeyTap MCS package state (read-only): ${_pt_hey:-status not exposed}"
fi
if [ -f "$MODDIR/runtime/asb_documentsui_fix.sh" ]; then
  _pt_doc="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_documentsui_fix.sh" status 2>/dev/null | tr '\n' ' ')"
  NOTE "DocumentsUI / DSU picker (read-only): ${_pt_doc:-status not exposed}"
fi

# =====================================================================
SEC "8. DISPLAY / UX"
for _p in vendor.display.enable_dpps_dynamic_fps debug.hwui.use_partial_updates persist.sys.hwui.enable_texture_optimize; do
  P "    $_p = $(gp $_p)"
done
P "  animation scales (settings):"
for _s in window_animation_scale transition_animation_scale animator_duration_scale; do
  P "    $_s = $(settings get global $_s 2>/dev/null)"
done

# =====================================================================
NOTE "log_level = $(cfg log_level)  ·  camera_hold = $(cfg camera_hold_enable)"

SEC "7c. UI SPEED / ANIMATION"
# anim_speed overrides the profile's own scale. Both write the same three settings, so
# the live value is the only way to tell which one won.
NOTE "anim_speed = $(cfg anim_speed)  ·  UX_MANAGE_TIMEOUTS = $(cfg UX_MANAGE_TIMEOUTS)"
for _as in window_animation_scale transition_animation_scale animator_duration_scale; do
  P "    live $_as = $(settings get global $_as 2>/dev/null)"
done
# Who owns the scales (fix128): an explicit Animation Speed, the profile (UI speed on), or the
# user - in that last case ASB gave its own value back once and does not touch them again.
case "$(cfg anim_speed)" in
  ''|-1|profile)
    if [ "$(cfg UX_MANAGE_TIMEOUTS)" = "1" ]; then
      NOTE "animation scales: set by the profile (UI speed management is on)"
    else
      NOTE "animation scales: yours - ASB does not change them (its own value was given back once when management was turned off)"
    fi ;;
  *) NOTE "animation scales: Animation Speed = $(cfg anim_speed) owns them; the profile does not override it" ;;
esac
[ -f "$MODDIR/config/ux_baseline.conf" ] && NOTE "  saved pre-ASB scales waiting to be given back: $(tr '\n' ' ' < "$MODDIR/config/ux_baseline.conf" 2>/dev/null)"
NOTE "force animation restart = $(cfg UX_ANIM_FORCE_RESTART) (SystemUI is never restarted on a profile switch since V62)"
# UI smoothness today (fix121): Android's own frame counters, every HWUI app. "Lags" was the
# one complaint no report could answer - this is what the user actually saw, not what ASB set.
# asb_gfx_today_begin
asb_gfx_today() {   # stdin: dumpsys graphicsstats; stdout: report lines (nothing if no frames)
  awk '
    { sub(/^[ \t]+/, "") }
    /^Package:/               { flush(); pkg = $2; since = ""; f = j = u = i = 0; next }
    /^Stats since:/           { since = $3; sub(/ns$/, "", since); next }
    /^Total frames rendered:/ { f = $4; next }
    /^Janky frames:/          { j = $3; next }
    /^Number Slow UI thread:/ { u = $5; next }
    /^Number High input latency:/ { i = $5; next }
    function flush() {
      if (pkg == "" || since == "") return
      nb++; bp[nb] = pkg; bs[nb] = since + 0; bf[nb] = f; bj[nb] = j; bu[nb] = u; bi[nb] = i
      if (since + 0 > top) top = since + 0
      pkg = ""
    }
    END {
      flush()
      # "Today" is the UTC day of the newest block (GraphicsStatsService rotates at UTC
      # midnight). Each process'"'"'s block starts when that process first drew, not at the
      # day boundary, so equality with the newest start kept one late-starting app and
      # dropped the rest - asbdiag printed "no frame counters" with hours of frames there
      # (fix125). The unit of "Stats since" is read from its size: ns, ms or s.
      day = (top > 1e15) ? 86400e9 : (top > 1e11) ? 86400000 : 86400
      dstart = int(top / day) * day
      for (k = 1; k <= nb; k++) {
        if (bs[k] < dstart) continue
        F += bf[k]; J += bj[k]; U += bu[k]; I += bi[k]
        pf[bp[k]] += bf[k]; pj[bp[k]] += bj[k]
      }
      if (F <= 0) exit
      # High input latency is counted per input EVENT, not per frame (fix127): as a share of
      # frames it read 46.6% on a phone with 1.2% janky. A count says what it is.
      printf "frames %d  ·  janky %.1f%%  ·  slow UI thread %.1f%%  ·  high-input-latency events %d\n", \
        F, 100.0 * J / F, 100.0 * U / F, I
      line = ""
      for (r = 1; r <= 5; r++) {
        best = ""; bj_ = -1
        for (p in pf) if (!(p in done) && pf[p] >= 300 && pj[p] > bj_) { best = p; bj_ = pj[p] }
        if (best == "" || bj_ <= 0) break
        done[best] = 1
        line = line (line == "" ? "" : "  ·  ") sprintf("%s %d (%.1f%% of %d)", best, pj[best], 100.0 * pj[best] / pf[best], pf[best])
      }
      # Ranked by janky FRAMES - where the stutter actually was - so the shares are not in
      # order; the label says so (fix127).
      if (line != "") print "most janky frames: " line
    }'
}
# asb_gfx_today_end
_gfx_lines="$(dumpsys graphicsstats 2>/dev/null | asb_gfx_today)"
if [ -n "$_gfx_lines" ]; then
  P "  UI smoothness today (Android's frame counters, every app):"
  printf '%s\n' "$_gfx_lines" | while IFS= read -r _gl; do P "    $_gl"; done
  NOTE "janky = a frame that missed its deadline. Games on their own GL/Vulkan surface are not counted."
  NOTE "For lags: run this right after they happen; the full-day capture splits the same counters by ASB state (jank_trace.tsv)."
  # SystemUI was the steady source in the first captures that could name one (fix145): OP15
  # 1.1 janky frames a second in all 367 screen-on intervals, CPH2691 0.5-0.7. The settings
  # that make it redraw every second, as this ROM names them, so the user knows what to try.
  # Matched on the key only (fix178), as the log kit does since fix169: a CPH2691 matched
  # oplus.radio.smart5g_apk_cfg because its value - a long app list - contains "Internetspeed",
  # and the report printed the whole list.
  _sbs="$(for _ns in system secure global; do settings list "$_ns" 2>/dev/null | sed "s/^/$_ns:/"; done \
          | awk -F= 'tolower($1) ~ /net(work)?_?speed|speed_?(indicator|display|show|switch)|clock_?seconds|show_?seconds|seconds_?clock/ { v = substr($0, length($1) + 2); if (length(v) > 24) v = substr(v, 1, 24) "..."; print $1 "=" v }' \
          | head -6 | tr '\n' ' ')"
  [ -n "$_sbs" ] && NOTE "status-bar settings that can redraw every second (SystemUI): $_sbs"
else
  NOTE "UI smoothness: no frame counters available (dumpsys graphicsstats empty)"
fi
# The same counters between the top of this report and here, per app (fix143).
if [ -n "$_gfx_run0" ]; then
  _gfx_run1="$(dumpsys graphicsstats 2>/dev/null | asb_gfx_pkg)"
  _gfx_run_lines="$(asb_gfx_run_delta "$_gfx_run0" "$_gfx_run1" "$(( $(date +%s) - ${_gfx_run0_t:-0} ))" "$_gfx_host")"
  if [ -n "$_gfx_run_lines" ]; then
    printf '%s\n' "$_gfx_run_lines" | while IFS= read -r _gl; do
      case "$_gl" in
        host:*) NOTE "${_gl#host: }"
                NOTE "  a terminal or root manager redraws on every line of output - read the other apps' figures, and judge lags from the full-day capture" ;;
        steady:*) NOTE "${_gl#steady: }"
                  NOTE "  a redraw that runs by itself: it lands in every ASB state and every app. In SystemUI, turn off one thing it"
                  NOTE "  updates every second (network-speed meter, seconds on the clock) and run asbdiag again to compare" ;;
        *) P "  $_gl" ;;
      esac
    done
  fi
fi

SEC "8a. SLEEP / DOZE  (the subsystem nobody can observe directly)"
_dz="$(cfg doze_level)"
NOTE "doze_level = ${_dz:-stock}"
_dz_live="$(settings get global device_idle_constants 2>/dev/null)"
case "$_dz_live" in null) _dz_live="" ;; esac
case "${_dz:-stock}" in
  stock) OFF "device_idle_constants - doze_level=stock, Android's own timings" "doze_level" ;;
  night)
    # "night" sets the constants inside the learned sleep window only and is stock during
    # the day, so an empty value in the afternoon is the design, not a failed write.
    if [ -n "$_dz_live" ]; then
      V "  device_idle_constants in force (night window)" "present" "$_dz_live" present
    else
      OFF "device_idle_constants - doze_level=night is stock outside the sleep window" "doze_level(night,day)"
    fi ;;
  *) V "  device_idle_constants in force" "present" "$_dz_live" present ;;
esac
if [ -r /data/adb/asb/night_window.conf ] && ! grep -qE '^samples=0*$|^sleep_min=-' /data/adb/asb/night_window.conf; then
  _ns="$(grep -E '^sleep_min=' /data/adb/asb/night_window.conf | head -1 | sed 's/.*=//')"
  _nw="$(grep -E '^wake_min='  /data/adb/asb/night_window.conf | head -1 | sed 's/.*=//')"
  _nn="$(grep -E '^samples='   /data/adb/asb/night_window.conf | head -1 | sed 's/.*=//')"
  # Printed as clock times: minutes-since-midnight is what the file stores and what
  # nobody can read at a glance.
  NOTE "learned sleep window: $(printf '%02d:%02d' $((_ns/60)) $((_ns%60)))-$(printf '%02d:%02d' $((_nw/60)) $((_nw%60))) from ${_nn} night(s)"
  _minsmp="$(cfg night_quiet_auto_min_samples)"; : "${_minsmp:=3}"
  if [ "${_nn:-0}" -lt "$_minsmp" ] 2>/dev/null; then
    NOTE "below ${_minsmp} samples - the configured hours are still being used instead"
  fi
else
  NOTE "no learned window yet (no night learned so far) - static hours in use"
fi
[ "$(cfg night_quiet_auto)" = 0 ] || night_learn_text /dev/.asb/state | while IFS= read -r _nll; do NOTE "$_nll"; done
# AOD is borrowed, not disabled: the baseline file existing means it is currently paused,
# and its absence means either the window is closed or the user never had AOD on.
[ -f /data/adb/asb/aod_baseline ] \
  && NOTE "AOD currently paused by ASB (original: $(cat /data/adb/asb/aod_baseline 2>/dev/null))" \
  || NOTE "AOD not currently held by ASB (doze_always_on = $(settings get secure doze_always_on 2>/dev/null))"
_dzn() { _n=0; [ -f "/data/adb/asb/doze_whitelist_$1" ] && _n="$(grep -c . "/data/adb/asb/doze_whitelist_$1" 2>/dev/null)"; echo "${_n:-0}"; }
NOTE "doze_trim_whitelist = $(cfg doze_trim_whitelist) · trimmed by ASB: $(_dzn removed) · kept (WebUI list): $(_dzn keep) · made exempt by ASB: $(_dzn added)"
[ -s /data/adb/asb/doze_whitelist_removed ] && NOTE "  trimmed: $(grep . /data/adb/asb/doze_whitelist_removed | tr '\n' ' ')"
[ -s /data/adb/asb/doze_whitelist_keep ] && NOTE "  kept: $(grep . /data/adb/asb/doze_whitelist_keep | tr '\n' ' ')"
[ -s /data/adb/asb/doze_whitelist_added ] && NOTE "  made exempt by ASB: $(grep . /data/adb/asb/doze_whitelist_added | tr '\n' ' ')"

# =====================================================================
# Notification fix readback. OP15 test58: the helper's raw lines (version=, findings=,
# selected=, row|...) went out unindented under an 11-name header for 12-field rows (the last
# column, athena_nofrozen, had no name). Same data, one indented line per app.
_nfx_ledger="${ASB_DIAG_NOTIF_LEDGER:-/data/adb/asb/notif_fix}"
if [ -s "$_nfx_ledger" ] && [ -f "$MODDIR/runtime/asb_notif_fix.sh" ]; then
  _nfx_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_notif_fix.sh" status 2>/dev/null | awk -F'|' '
    BEGIN { n = split("package|ok|doze|run_any_bg|run_bg|wake_lock|post_notification|standby|data|screen_off_starts|athena_nofrozen", H, "|") }
    /^version=/ { v = substr($0, 9); next }
    /^findings=/ { f = substr($0, 10); next }
    /^selected=/ { s = substr($0, 10); next }
    /^tools=missing$/ { t = 1; next }
    /^row\|/ { r = "    "; for (i = 1; i <= n; i++) { x = (i + 1 <= NF && $(i + 1) != "") ? $(i + 1) : "-"; r = r (i > 1 ? " | " : "") x }; rows[++k] = r; next }
    NF { other[++m] = "    " $0 }
    END {
      print "Notification fix readback (format " (v != "" ? v : "?") "):"
      if (t) print "  the readback tools (appops/cmd, dumpsys, pm) are missing - nothing was read"
      if (f != "") print "  findings: " f
      if (s != "") print "  apps selected: " s
      if (k) { h = "    "; for (i = 1; i <= n; i++) h = h (i > 1 ? " | " : "") H[i]; print "  per app (ok=1: every check passed; - = not read):"; print h; for (i = 1; i <= k; i++) print rows[i] }
      for (i = 1; i <= m; i++) print other[i]
    }')"
  while IFS= read -r _nfx_l; do [ -n "$_nfx_l" ] && NOTE "$_nfx_l"; done <<_NFX_EOF
$_nfx_out
_NFX_EOF
fi

# Infirmary "Launch fix": which keystore module, which setting per app, is it live.
if [ -f "$MODDIR/runtime/asb_keystore_fix.sh" ]; then
  _ksx="${ASB_DIAG_KEYSTORE_DIR:-/data/adb/asb/keystore_fix}"
  if [ -s "$_ksx/apps" ] || [ -s "$_ksx/trial" ]; then
    NOTE "Keystore module fix (app|mode|live; trial: state|app|mode|total|left|refused):"
    { MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_keystore_fix.sh" status; MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_keystore_fix.sh" list; } 2>/dev/null \
      | while IFS= read -r _ksx_l; do [ -n "$_ksx_l" ] && NOTE "  $_ksx_l"; done
  fi
fi
# end notif readback

SEC "8b. INTERFACE / SYSTEM TWEAKS"
if [ "$(cfg disable_blur)" = "1" ]; then
  V "  window blur disabled" "1" "$(settings get global disable_window_blurs 2>/dev/null)" eq
else
  OFF "window blur - disable_blur=$(cfg disable_blur), the ROM's blur is left alone" "disable_blur"
fi
NOTE "ui_effects_level = $(cfg ui_effects_level)  ·  anim_level prop = $(gp persist.sys.oplus.anim_level)"
# buildfix16: all eight bounded display/UI controls get read-only field evidence. Matching
# Settings values prove persistence only; launcher/SystemUI rendering remains unverified.
if [ -r "$MODDIR/runtime/asb_display_ui_apply.sh" ]; then
  NOTE "display/ui diagnostics: configured/expected/live/baseline are reported separately; visual effect is never inferred from Settings readback"
  _dui_diag="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_display_ui_apply.sh" diagnose 2>/dev/null)"
  if [ -n "$_dui_diag" ]; then
    printf '%s\n' "$_dui_diag" | while IFS= read -r _dui_line; do P "    $_dui_line"; done
  else
    NOTE "display/ui diagnostics: not runtime-discoverable on this install"
  fi
else
  NOTE "display/ui diagnostics: helper not exposed"
fi
# Android reads the setting first and the property only without it, so under Stock a property from
# another module decides while the setting says nothing.
_phl="$(settings get global settings_enable_monitor_phantom_procs 2>/dev/null)"; [ "$_phl" = null ] && _phl=''
_php="$(getprop persist.sys.fflag.override.settings_enable_monitor_phantom_procs 2>/dev/null)"
NOTE "phantom_procs = $(cfg phantom_procs)  ·  live: ${_phl:-not set}"
if [ -n "$_php" ]; then
  if [ -n "$_phl" ]; then NOTE "  a property override is also present ($_php); the live setting above wins"
  else NOTE "  a property override decides instead: monitor=$_php (persist.sys.fflag.override, not written by ASB)"; fi
fi
_fz_live="$(settings get global cached_apps_freezer 2>/dev/null)"
# test52 printed "frozen now: 0 of 0": the per-app cgroups are not always at the cgroup v2
# root. Try the layouts Android uses (v2 root, v2 under apps/, the v1 freezer) and say which
# one answered; with none of them there is no count to give, which is not the same as 0.
# A freeze shows in one of three places: cgroup.freeze of the process, cgroup.freeze of its uid
# (the process file then stays 0), or "frozen 1" in the process's cgroup.events. Counting the
# first alone read "0 of N" on ROMs that freeze a whole uid. grep and not awk opens the files: a
# process that ends between the glob and the read must not stop the count.
_fz_scan() {  # cgroup root; prints: frozen by any signal, on the process, on its uid, by cgroup.events, processes readable
  grep -H '[01]' "$1"/uid_*/cgroup.freeze "$1"/uid_*/pid_*/cgroup.freeze "$1"/uid_*/pid_*/cgroup.events 2>/dev/null | awk -F: '
    { d = $1; sub(/\/[^\/]*$/, "", d) }
    d !~ /\/pid_[^\/]*$/ { if ($2 == "1") U[d] = 1; next }
    { P[d] = 1 }
    $1 ~ /cgroup\.freeze$/ && $2 == "1" { F[d] = 1 }
    $2 == "frozen 1" { E[d] = 1 }
    END { for (d in P) { u = d; sub(/\/pid_[^\/]*$/, "", u); r++
        if (d in F) f++; if (u in U) q++; if (d in E) e++
        if ((d in F) || (u in U) || (d in E)) n++ }
      print n + 0, f + 0, q + 0, e + 0, r + 0 }'
}
_fz_n=""; _fz_all=""; _fz_src=""; _fz_how=""; _fz_seen=0
for _fz_root in /sys/fs/cgroup /sys/fs/cgroup/apps; do
  ls -d "$_fz_root"/uid_*/pid_* >/dev/null 2>&1 || continue
  _fz_all="$(ls -d "$_fz_root"/uid_*/pid_* 2>/dev/null | wc -l | tr -d ' ')"
  read -r _fz_n _fz_p _fz_u _fz_e _fz_seen <<EOF_FZ
$(_fz_scan "$_fz_root")
EOF_FZ
  _fz_how="; on the process $_fz_p, on its uid $_fz_u, by cgroup.events $_fz_e"
  _fz_src="${_fz_root#/sys/fs/cgroup}"; _fz_src="cgroup v2${_fz_src:+ $_fz_src}"
  break
done
if [ -z "$_fz_src" ] && [ -r /dev/freezer/frozen/cgroup.procs ]; then
  _fz_n="$(grep -c . /dev/freezer/frozen/cgroup.procs 2>/dev/null)"
  _fz_un="$(grep -c . /dev/freezer/unfrozen/cgroup.procs 2>/dev/null)"
  _fz_all="$(( ${_fz_n:-0} + ${_fz_un:-0} ))"; _fz_seen="$_fz_all"
  _fz_src="cgroup v1 freezer"
fi
_fz_dc="$(device_config get activity_manager_native_boot use_freezer 2>/dev/null)"
case "$_fz_dc" in true|false) : ;; *) _fz_dc="unset" ;; esac
if [ -n "$_fz_src" ]; then
  _fz_now="frozen now: ${_fz_n:-0} of ${_fz_all:-0} app processes ($_fz_src$_fz_how)"
else
  _fz_now="frozen now: not exposed (no per-app freezer cgroup found)"
fi
NOTE "app_freezer = $(cfg app_freezer)  ·  live: ${_fz_live:-null} (null = ROM default)  ·  use_freezer: $_fz_dc  ·  $_fz_now"
# "Not seen", never "broken": a ROM can suspend apps in a way no cgroup shows. Asked only where
# an empty count means something - enough app processes whose state could be read, and a phone up
# long enough for apps to have reached the cached state.
_fz_up="$(cut -d. -f1 /proc/uptime 2>/dev/null)"; case "$_fz_up" in ''|*[!0-9]*) _fz_up=0 ;; esac
if [ "$(cfg app_freezer)" = on ] && [ "${_fz_seen:-0}" -ge 40 ] && [ "${_fz_n:-0}" = 0 ] && [ "$_fz_up" -ge 1800 ]; then
  P "  [WARN] app_freezer is on, but no frozen app was seen among $_fz_seen app processes - this ROM may freeze apps in a way the count cannot see, or not at all; to find out, set the freezer back to stock, reboot and compare this line"
elif [ "$(cfg app_freezer)" != on ] && [ "${_fz_live:-null}" != disabled ] && [ "${_fz_seen:-0}" -ge 40 ] && [ "${_fz_n:-0}" = 0 ] && [ "$_fz_up" -ge 1800 ]; then
  # Stock is the phone's own setting, so this is a note: on a 13R it read 0 in 88 samples of 2.6
  # days, and an Ace 6 went from 0 to 76 of 124 over one reboot.
  NOTE "no frozen app was seen among $_fz_seen app processes: Android's cached-app freezer does not seem to work in this boot, so background apps can keep using the CPU - reboot once and compare this line"
  _fz_why="$(timeout 10 dumpsys activity 2>/dev/null | grep -iE 'use_freezer=|freezer_[a-z_]*=|Apps frozen:' | head -n 6)"
  [ -n "$_fz_why" ] && printf '%s\n' "$_fz_why" | while IFS= read -r _fz_l; do P "      $_fz_l"; done
fi
if [ -r /proc/sys/kernel/sched_schedstats ]; then
  NOTE "kernel_sched_stats = $(cfg kernel_sched_stats)  ·  live: $(cat /proc/sys/kernel/sched_schedstats 2>/dev/null)  ·  saved baseline: $(head -n 1 /data/adb/asb/kernel_sched_stats.prev 2>/dev/null || echo none)"
else
  NOTE "kernel_sched_stats = $(cfg kernel_sched_stats)  ·  live: not exposed"
fi
if [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_kernel_controls.sh ]; then
  while IFS='|' read -r _kc_k _kc_s _kc_m _kc_l _kc_b; do
    [ -n "$_kc_k" ] || continue
    [ "$_kc_k" = io_scheduler_options ] && { NOTE "io scheduler options on this kernel: ${_kc_s:-none}"; continue; }
    case "$_kc_s" in
      covered_by_timer_migration)
        NOTE "kernel_control: $_kc_k = $_kc_m  ·  no separate node on this kernel - the timer migration control above is the one mechanism and the one write (kernel: ${_kc_l:-unknown})" ;;
      writable) NOTE "kernel_control: $_kc_k = $_kc_m  ·  kernel: ${_kc_l:-unknown}  ·  ASB baseline: ${_kc_b:-none}" ;;
      not_exposed) NOTE "kernel_control: $_kc_k = $_kc_m  ·  interface not exposed by this kernel - nothing written" ;;
      not_writable) NOTE "kernel_control: $_kc_k = $_kc_m  ·  read-only here (kernel: ${_kc_l:-unknown}) - nothing written" ;;
      *) NOTE "kernel_control: $_kc_k = $_kc_m  ·  $_kc_s  ·  kernel: ${_kc_l:-unknown}  ·  ASB baseline: ${_kc_b:-none}" ;;
    esac
  done <<EOF_KC_DIAG
$(sh /data/adb/modules/AutoSystemBoost/runtime/asb_kernel_controls.sh status 2>/dev/null)
EOF_KC_DIAG
fi
NOTE "cpuidle governor: $(cat /sys/devices/system/cpu/cpuidle/current_governor 2>/dev/null || cat /sys/devices/system/cpu/cpuidle/current_governor_ro 2>/dev/null || echo unknown)"
for _lpmm in lpm_levels qcom_lpm qcom_cpu_lpm; do
  [ -d "/sys/module/$_lpmm/parameters" ] || continue
  _lpmp=""
  for _lpmf in /sys/module/$_lpmm/parameters/*; do
    [ -f "$_lpmf" ] || continue
    _lpmp="$_lpmp ${_lpmf##*/}=$(head -c 12 "$_lpmf" 2>/dev/null | tr -d '\r\n' | tr -cd 'A-Za-z0-9_.-')"
  done
  NOTE "idle driver $_lpmm parameters:${_lpmp:- none}"
done
if [ -d /sys/devices/system/cpu/qcom_lpm/parameters ]; then
  _lpmp=""
  for _lpmf in /sys/devices/system/cpu/qcom_lpm/parameters/*; do
    [ -f "$_lpmf" ] || continue
    _lpmp="$_lpmp ${_lpmf##*/}=$(head -c 12 "$_lpmf" 2>/dev/null | tr -d '\r\n' | tr -cd 'A-Za-z0-9_.-')"
  done
  NOTE "idle governor qcom_lpm parameters:${_lpmp:- none}"
fi
for _cmi in nomount:NoMount vpnhide_builtin:"VPN Hide"; do
  _cmid="${_cmi%%:*}"; _cmn="${_cmi#*:}"
  if [ -r "/data/adb/modules/$_cmid/module.prop" ]; then
    _cmv="$(sed -n 's/^version=//p' "/data/adb/modules/$_cmid/module.prop" | head -n 1)"
    _cmc="$(sed -n 's/^versionCode=//p' "/data/adb/modules/$_cmid/module.prop" | head -n 1)"
    case "$_cmv" in *"($_cmc)") ;; *) [ -n "$_cmc" ] && _cmv="$_cmv ($_cmc)" ;; esac
    [ -e "/data/adb/modules/$_cmid/disable" ] && _cmv="$_cmv, disabled"
    [ -r "/data/adb/modules_update/$_cmid/module.prop" ] && _cmv="$_cmv, update to $(sed -n 's/^version=//p' "/data/adb/modules_update/$_cmid/module.prop" | head -n 1) after reboot"
  else
    _cmv='not installed'
  fi
  NOTE "kernel companion module $_cmn: $_cmv"
done
NOTE "lockscreen_shortcuts = $(cfg lockscreen_shortcuts)"
# The property that caused a bootloop. Worth naming explicitly in every report: if it is
# ever back in system.prop, that is the first thing to look at.
_vdb="$(gp vendor.display.supports_background_blur)"
case "$_vdb" in
  0) BAD_NOTE="  vendor.display.supports_background_blur = 0 - this value bootloops the display stack"; P "$BAD_NOTE" ;;
  *) NOTE "vendor.display.supports_background_blur = ${_vdb:-<unset>} (0 would be a problem)" ;;
esac
[ -f /data/adb/asb/prop_blocks_disabled ] \
  && NOTE "BOOT SAFETY FIRED: $(cat /data/adb/asb/prop_blocks_disabled 2>/dev/null | tr '\n' ' ')"

SEC "8b2. PROBE-FIRST TWEAKS  (plan X4: what this phone passed, and the stage 3 helpers)"
# Plan X4: a tweak added after runtime/asb_tweak_passport.tsv is shown in the WebUI only when
# asb_probe.sh found its setting or node on this phone, wrote a value, read it back and left
# the original. Each row below is that verdict; "absent" and "rejected" are why a card is hidden.
# Re-check from the WebUI (Settings, the hidden-tweaks card, Check again) or with
#   su -c sh /data/adb/modules/AutoSystemBoost/runtime/asb_probe.sh run
if [ -n "$MODDIR" ] && [ -r "$MODDIR/runtime/asb_probe.sh" ]; then
  _x4="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_probe.sh" status 2>/dev/null)"
  case "$(printf '%s\n' "$_x4" | head -n 1)" in
    'probe|fresh|') NOTE "probe results are current for this firmware and passport" ;;
    'probe|stale|missing') NOTE "the probe has not run yet - it runs once after boot, or from the WebUI" ;;
    'probe|stale|firmware') NOTE "the firmware changed since the last probe - it runs again after the next boot" ;;
    'probe|stale|passport') NOTE "the module update brought new tweaks - the probe runs again after the next boot" ;;
    *) NOTE "probe status unreadable" ;;
  esac
  printf '%s\n' "$_x4" | while IFS='|' read -r _x4k _x4id _x4st _x4why _x4keys; do
    [ "$_x4k" = tweak ] || continue
    case "$_x4st" in
      ok) P "    $_x4id: shown (${_x4why:-ok})" ;;
      unprobed) P "    $_x4id: hidden until the probe runs" ;;
      *) P "    $_x4id: HIDDEN - $_x4st${_x4why:+ ($_x4why)} - settings: $_x4keys" ;;
    esac
  done
else
  NOTE "probe helper not present in this install"
fi
# This section leads the collection time on most phones: each helper's own time goes to a file (the
# helpers run in command substitutions, a variable would not come back), the end of the report
# names the slowest.
_s3tf="${TMPDIR:-/data/local/tmp}/asbdiag_s3t.$$"; rm -f "$_s3tf" 2>/dev/null
_s3t() { _ms_now; { echo "$((_MS - _s3b)) $*" >> "$_s3tf"; } 2>/dev/null; }
_s3h() {
  _s3f="$1"; shift; [ -n "$MODDIR" ] && [ -r "$MODDIR/runtime/$_s3f" ] || return 1
  _ms_now; _s3b=$_MS
  MODDIR="$MODDIR" ${_S3T:+timeout "$_S3T"} sh "$MODDIR/runtime/$_s3f" "$@" 2>/dev/null | tr '\n' ' '
  _s3t "$_s3f" "$@"
}
NOTE "animation scales (I1): window=$(cfg anim_window) transition=$(cfg anim_transition) animator=$(cfg anim_animator) (-1 = as Animation Speed) · live $(settings get global window_animation_scale 2>/dev/null)/$(settings get global transition_animation_scale 2>/dev/null)/$(settings get global animator_duration_scale 2>/dev/null)"
NOTE "screen size (I2): $(_s3h asb_ui_scale.sh status)"
NOTE "vibration kinds (E3): ring=$(cfg haptic_ring_strength) notifications=$(cfg haptic_notif_strength) alarm=$(cfg haptic_alarm_strength) (-1 = as alerts)"
NOTE "DC dimming (E5): mode=$(cfg feel_dc_dimming) below=$(cfg feel_dc_auto_below)% · switch now $(settings get secure display_dc_settings_switch 2>/dev/null) · $(_s3h asb_display_ui_apply.sh probe-backlight)"
NOTE "private DNS (N3): $(_s3h asb_private_dns.sh status | awk "$_dns_awk"'
  { for (i = 1; i <= NF; i++) {
      if ($i ~ /^specifier=/) $i = "specifier=" dnsv(substr($i, 11))
      else if ($i ~ /^applied=/ && match($i, /[|][^|]*$/)) $i = substr($i, 1, RSTART) dnsv(substr($i, RSTART + 1)) }
    print }')"
NOTE "Wi-Fi leave level (N5): $(cfg net_wifi_leave_dbm) dBm · $(_s3h asb_wifi_fallback.sh rssi)"
_s3nc="$(_s3h asb_night_charge.sh status)"
NOTE "charge limit (B1): enabled=$(printf '%s' "$_s3nc" | tr ' ' '\n' | sed -n 's/^enabled=//p' | head -n 1) source=$(printf '%s' "$_s3nc" | tr ' ' '\n' | sed -n 's/^source=//p' | head -n 1) (config night_charge_enable=$(cfg night_charge_enable)) mode=$(cfg charge_limit_mode) target=$(cfg charge_limit_pct)% · $(printf '%s' "$_s3nc" | tr ' ' '\n' | grep -E '^(state|interface|full_once)=' | tr '\n' ' ')"
NOTE "auto battery (B4/B5): on at $(cfg auto_battery_low_pct)%, back at $(cfg auto_battery_high_pct)% · quiet night $(cfg night_quiet_hour_start)-$(cfg night_quiet_hour_end) h · saver: $(_s3h asb_battery_saver.sh status)"
NOTE "night maintenance (S3): $(_s3h asb_maintenance.sh status)"
NOTE "Action button (S5): $(cfg action_button)"
# Plan stage 4: the read-only cards answer here exactly as in the WebUI (E2, N1, N6, B3, Y1, Y2).
# rr|hz|<Hz>|<ms> is screen-on time per refresh rate since rr|since (1 = since boot); rrday lines
# are closed days (force|speed|mixed|partial|Hz:ms). line|rec is epoch|link|idle ms|load ms|kbit/s|ramp|queue|live.
NOTE "refresh-rate time (E2): $(_s3h asb_readouts.sh refresh-status)"
_s3ls="$(_s3h asb_readouts.sh line-status)"; NOTE "line checks (N1): $_s3ls"
NOTE "connection passport (N6): $(_s3h asb_readouts.sh conn-status)"
NOTE "battery passport (B3): $(_s3h asb_readouts.sh batt-status)"
NOTE "wakeup rules, night drain %/h x100 rule|added|nights before|avg|nights after|avg (Y1): $(_s3h asb_wakeup_blocker.sh impact)"
NOTE "KRILIKD features (Y2): $(if [ -r /sys/kernel/krilikd/caps ]; then sed -n 's/^tokens=//p' /sys/kernel/krilikd/caps | head -n 1 | tr -cd 'A-Z0-9_ '; else echo 'not a KRILIKD kernel - the Kernel page lists what it would add'; fi)"
# Plan stage 5: the new live keys, the goal and memory preset records, own tweaks and the
# research-only readouts (K4, K7, I3, E1, E6 have no switch; their verdict is in the s5 lines).
# Only reads here: no probe or test is run, the network rows carry no network id.
# What Live wants is a verdict only in Live: in the other modes it read as the radio's state.
_wpsm="$(cfg wifi_powersave)"; _wpss="$(_s3h asb_wifi_ps.sh state)"
NOTE "Wi-Fi power save (N4): mode=${_wpsm:-off} · radio ${_wpss}$([ "$_wpsm" = live ] && printf '· Live wants %s' "$(_s3h asb_wifi_ps.sh want)")"
case "$_wpsm:$_wpss" in
  screen_off:*effect=none*) NOTE "Wi-Fi power save: the radio already saves power without ASB, so \"screen off\" changes nothing here" ;;
esac
NOTE "per-network pick (N2): enabled=$(cfg net_per_network) · $(printf '%s' "$_s3ls" | tr ' ' '\n' | grep '^line|pick|' | tr '\n' ' ')"
# Plan N7: the last best-chain search per link kind (button only): epoch|verdict|reason|ramp|queue|
# kbit/s|ms in force, then kept, and the chains tried. No address, network name or interface.
# win|kind|ramp|queue|Smart applies ramp|queue; smart|1 = the Smart profile, then the link now and whether its tuned chain is in force.
# Line by line: a refusal reason keeps its spaces.
_s3l() { _s3f="$1"; shift; [ -n "$MODDIR" ] && [ -r "$MODDIR/runtime/$_s3f" ] || return 1; _ms_now; _s3b=$_MS; MODDIR="$MODDIR" sh "$MODDIR/runtime/$_s3f" "$@" 2>/dev/null; _s3t "$_s3f" "$@"; }
_s3nt="$(_s3l asb_net_tune.sh status)"
NOTE "best network chain (N7): $(printf '%s\n' "$_s3nt" | grep -E '^nt\|(last|revertable|win|refused)\|' | tr '\n' ' ')· $(printf '%s\n' "$_s3nt" | sed -n 's/^nt|smart|1|\([a-z]*\)|1$/Smart applies the tuned chain now (\1)/p; s/^nt|smart|1|\([a-z]*\)|0$/Smart: no tuned chain in force for \1, profile value/p; s/^nt|smart|0|.*/not Smart: a tuned chain only where applied as a setting/p')"
NOTE "charging pause and quiet night charging (B2/B6): $(_s3h asb_charge_extra.sh status)"
NOTE "night dim (E4): mode=$(cfg feel_night_dim) · Extra dim now $(settings get secure reduce_bright_colors_activated 2>/dev/null) · $([ -f /data/adb/asb/night_dim.ledger ] && echo 'held by ASB' || echo 'not held')"
NOTE "back gesture and status bar (I4): left=$(cfg ui_back_left) right=$(cfg ui_back_right) icons=$(cfg ui_statusbar_icons) · live $(settings get secure back_gesture_inset_scale_left 2>/dev/null)/$(settings get secure back_gesture_inset_scale_right 2>/dev/null)"
NOTE "own tweaks (S1, state|on|fuse|fused at|settings ok, then table|key|held|value|live): $(_s3h asb_own_tweaks.sh status | cut -c1-600)"
NOTE "goal preset record (X1): $(_s3h asb_goal_presets.sh status goals | cut -c1-600)"
NOTE "memory profile record (S4): $(_s3h asb_goal_presets.sh status mem | cut -c1-300) · $(_s3h asb_readouts.sh mem-status)"
# Owner 12.12: a hung step here stopped the whole report; 60 s cap, lines printed so far are kept.
_S3T=60; NOTE "research readouts (K4 K7 I3 E1 E6): $(_s3h asb_readouts.sh stage5)"; _S3T=

SEC "8c. SOTER REPAIR  (automatic repair after reboot: what happened in this boot)"
_sfx="$MODDIR/runtime/asb_soter_fix.sh"
_sfd=/data/adb/asb/soter_fix
if [ -f "$_sfx" ]; then
  _sfs="$(sh "$_sfx" status 2>/dev/null | head -n 1)"
  P "  status                : ${_sfs:-no answer}"
  P "  automatic repair      : $([ -f "$_sfd/auto" ] && echo on || echo off)"
  P "  this boot id          : $(tr -cd 'A-Za-z0-9-' < /proc/sys/kernel/random/boot_id 2>/dev/null | cut -c1-40)"
  if [ -f "$_sfd/boot" ]; then
    P "  boot record           : $(tr '\n' ' ' < "$_sfd/boot" 2>/dev/null)"
  else
    P "  boot record           : none"
  fi
  [ -f "$_sfd/key" ] && P "  last key check        : $(tr '\n' ' ' < "$_sfd/key" 2>/dev/null)"
  [ -f "$_sfd/last" ] && P "  last repair           : $(tr '\n' ' ' < "$_sfd/last" 2>/dev/null)"
  P "  unlock signals now    : ce_available=$(gp sys.user.0.ce_available) user0=$(am get-started-user-state 0 2>/dev/null | head -n 1 | tr -cd 'A-Z_')"
  P "  SOTER props           : $(getprop 2>/dev/null | grep -i soter | tr -d '[]' | tr '\n' ' ' | cut -c1-300)"
  P "  SOTER server process  : $(pidof com.tencent.soter.soterserver 2>/dev/null || echo not running)"
  [ -d "$_sfd/run.lock" ] && P "  run.lock              : present since $(stat -c %y "$_sfd/run.lock" 2>/dev/null | cut -c1-19)"
  if [ -s "$_sfd/log" ]; then
    P "  repair log (last 40 lines):"
    tail -n 40 "$_sfd/log" 2>/dev/null | while IFS= read -r _sfl; do P "    $_sfl"; done
  else
    P "  repair log            : empty"
  fi
  _sfr="$(grep 'soter_' "${ASB_STATE_LOG:-/dev/.asb_profile_state/runtime_apply.log}" 2>/dev/null | tail -n 6)"
  [ -n "$_sfr" ] && { P "  runtime log lines:"; printf '%s\n' "$_sfr" | while IFS= read -r _sfl; do P "    $_sfl"; done; }
  _sfc="$(logcat -d -t 4000 2>/dev/null | grep -i soter | tail -n 20)"
  if [ -n "$_sfc" ]; then
    P "  logcat SOTER lines (last 20):"
    printf '%s\n' "$_sfc" | cut -c1-220 | while IFS= read -r _sfl; do P "    $_sfl"; done
  else
    P "  logcat SOTER lines    : none in the current buffer"
  fi
else
  NOTE "SOTER repair helper not installed"
fi

# =====================================================================
SEC "9. WEBUI CONFIG  (governor.conf — what the user selected)"
if [ -f "$CONF" ]; then
  P "  $CONF :"
  awk "$_dns_awk"'
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    /^[[:space:]]*[A-Za-z0-9_]*_host[[:space:]]*=/ {
      i = index($0, "="); v = substr($0, i + 1); sub(/#.*/, "", v); gsub(/[[:space:]]/, "", v)
      print substr($0, 1, i) dnsv(v); next }
    { print }' "$CONF" 2>/dev/null | while IFS= read -r _line; do P "    $_line"; done
else
  P "  governor.conf not found"
fi

# =====================================================================
SEC "10. HARDWARE PROFILE  (for per-SoC governor / profile tuning)"
P "  This section captures the full CPU/GPU/thermal topology so the governor,"
P "  profiles and Smart mode can be tuned individually per SoC (canoe/sun/"
P "  pineapple). The clusters and frequency tables differ per chip, which is why"
P "  one set of battery caps can feel sluggish on OP12 but fine on OP15."
P ""

# --- 10a. CPU cluster topology + full frequency tables ---
P "  CPU CLUSTERS (policy = a cluster; lists every available frequency):"
for _pol in /sys/devices/system/cpu/cpufreq/policy*; do
  [ -d "$_pol" ] || continue
  _pn=$(basename "$_pol")
  _cpus=$(cat "$_pol/affected_cpus" 2>/dev/null)
  _cmin=$(cat "$_pol/cpuinfo_min_freq" 2>/dev/null)
  _cmax=$(cat "$_pol/cpuinfo_max_freq" 2>/dev/null)
  _smin=$(cat "$_pol/scaling_min_freq" 2>/dev/null)
  _smax=$(cat "$_pol/scaling_max_freq" 2>/dev/null)
  _cur=$(cat "$_pol/scaling_cur_freq" 2>/dev/null)
  _gov=$(cat "$_pol/scaling_governor" 2>/dev/null)
  _drv="$(cat "$_pol/scaling_driver" 2>/dev/null)"
  # Writability of both cap nodes: a device can expose a frequency table while
  # rejecting writes, in which case ASB must report an OEM/kernel owner rather than claim control.
  if [ -w "$_pol/scaling_max_freq" ]; then _wf="writable"; else _wf="NOT-writable"; fi
  if [ -w "$_pol/scaling_min_freq" ]; then _minwf="writable"; else _minwf="NOT-writable"; fi
  _lowest="$(tr ' ' '\n' < "$_pol/scaling_available_frequencies" 2>/dev/null | awk 'NF && $1 ~ /^[0-9]+$/ {print}' | sort -n | awk 'NF{print; exit}')"
  _prof_live="$(cat "$MODDIR/current_profile" 2>/dev/null || gp persist.asb.profile)"
  _state_live="$(grep '^state=' /dev/.asb/state 2>/dev/null | head -1 | sed 's/^[^=]*=//' | tr -d ' \r')"
  P "  [$_pn] cpus={$_cpus} gov=$_gov scaling_max=$_wf scaling_min=$_minwf"
  P "        hw_range : $_cmin .. $_cmax"
  P "        scaling  : min=$_smin max=$_smax cur=$_cur"
  P "        lowest_opp: ${_lowest:-unknown}"
  case "$_state_live" in DEEP_IDLE|LIGHT_IDLE|MODERATE|SUSTAINED) _smart_low_floor_state=1 ;; *) _smart_low_floor_state=0 ;; esac
  if [ "$_prof_live" = "smart" ] && [ "$_smart_low_floor_state" = "1" ] && [ -n "$_lowest" ]; then
    # A higher minimum is usually a moment, not a floor (fix140). The same SM8850 read
    # min=384000 in one asbdiag and 787200 / 1036800 in others, and the line called each of
    # those "vendor floor - scmi/walt clamps the minimum": the platform raises the minimum for
    # a second or two on a touch or an app launch (perf/PowerHAL boosts), and running asbdiag
    # is a touch. Look again for up to 3 s before naming anything.
    _smin_w=0
    while [ "$_smin" != "$_lowest" ] && [ "$_smin_w" -lt 3 ]; do
      sleep 1; _smin_w=$((_smin_w + 1))
      _smin=$(cat "$_pol/scaling_min_freq" 2>/dev/null)
    done
    if [ "$_smin" = "$_lowest" ] && [ "$_smin_w" -gt 0 ]; then
      P "        smart minimum: [PASS] Smart requested hardware lowest OPP (the minimum was raised for under ${_smin_w} s - a short platform boost, as on a touch or an app launch)"
    elif [ "$_smin" = "$_lowest" ]; then
      P "        smart minimum: [PASS] Smart requested hardware lowest OPP"
    else
      case "$_drv:$_gov" in
        *scmi*|*walt*|*uag*|*qcom-cpufreq-hw*)
          # The write lands and the platform holds the minimum higher - a longer boost or a
          # vendor floor. Either way it is not ASB's write that limits it; writer health
          # counts these as kernel_floor_higher. uag/qcom-cpufreq-hw (OP12/pineapple) boosts
          # the little-cluster minimum on touches exactly like walt does on SM8850 - a field
          # report showed 672000 held through the whole 3 s watch right after the screen was
          # touched to run this diagnostic (fix196).
          P "        smart minimum: [NOTE] want=$_lowest live=${_smin:-unknown} for 3 s - the platform holds a higher minimum right now (a longer perf/PowerHAL boost or a vendor floor on $_drv/$_gov); ASB's write is not the limit" ;;
        *)
          P "        smart minimum: [WARN] want=$_lowest live=${_smin:-unknown} for 3 s (vendor/kernel override or write failure)" ;;
      esac
    fi
  else
    P "        smart minimum: not expected (profile=${_prof_live:-none} state=${_state_live:-unknown})"
  fi
  P "        available: $(cat "$_pol/scaling_available_frequencies" 2>/dev/null)"
  # governor tunables that shape responsiveness (schedutil / walt)
  for _t in schedutil/rate_limit_us schedutil/up_rate_limit_us \
            schedutil/down_rate_limit_us schedutil/hispeed_freq \
            walt/target_loads walt/up_rate_limit_us walt/down_rate_limit_us \
            walt/hispeed_load walt/hispeed_freq walt/rtg_boost_freq walt/pl walt/boost \
            walt/adaptive_low_freq walt/adaptive_high_freq walt/target_load_thresh; do
    [ -r "$_pol/$_t" ] && P "        tunable $_t = $(cat "$_pol/$_t" 2>/dev/null)"
  done
  if [ "$_gov" = walt ] && [ ! -d "$_pol/schedutil" ]; then
    P "        (walt: the profiles' schedutil rate limits have no node here; walt keeps the values above, and ASB tunes it through /proc/sys/walt and the caps)"
  fi
  # boost / scaling driver
  [ -r "$_pol/scaling_driver" ] && P "        driver   = $(cat "$_pol/scaling_driver" 2>/dev/null)"
done
P ""
# how many distinct clusters -> tells us the topology class
_ncl=$(ls -d /sys/devices/system/cpu/cpufreq/policy* 2>/dev/null | wc -l)
NOTE "cluster count = $_ncl  (canoe/sun usually 2 policies for a 6+2; pineapple 4: 1+3+2+1)"
# Show how ASB's governor maps physical policies -> logical slots (little/big/
# prime). On a 4-cluster OP12 the governor now assigns first->little, last->
# prime, all middles->big, and applies the big cap to BOTH middle clusters.
_pol_ids=""
for _pp in /sys/devices/system/cpu/cpufreq/policy*; do
  [ -d "$_pp" ] && _pol_ids="$_pol_ids $(basename "$_pp" | sed 's/policy//')"
done
_pol_ids="$(echo $_pol_ids | tr ' ' '\n' | sort -n | tr '\n' ' ')"
P "  governor slot mapping (physical policy -> slot):"
# Read the map the governor publishes instead of re-deriving it.
#
# The old rule (first policy slot0, last policy slot2) disagreed with the governor on
# two-cluster phones, where the second policy is slot1 and slot2 is empty. The report
# said "policy6 -> slot2 (prime)" while the governor ran the prime as slot1 - the line
# that should explain the cap numbers contradicted them. The re-derivation stays only
# as a fallback for a governor too old to publish slot_policy_ids.
_spm="$(grep -m1 '^slot_policy_ids=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
case "$_spm" in
  *,*,*)
    _sn=0; _snames="little mid prime"
    _ncl=0; for _sp in $(echo "$_spm" | tr ',' ' '); do [ "$_sp" -ge 0 ] 2>/dev/null && _ncl=$((_ncl+1)); done
    for _sp in $(echo "$_spm" | tr ',' ' '); do
      if [ "$_sp" -ge 0 ] 2>/dev/null; then
        # Name by position among the populated slots: the highest populated slot is
        # always the prime, whatever its index.
        _role=little
        [ "$_ncl" -eq 2 ] && _role=main
        [ "$_sn" -gt 0 ] && _role=mid
        _hi=-1; _k=0; for _q in $(echo "$_spm" | tr ',' ' '); do [ "$_q" -ge 0 ] 2>/dev/null && _hi=$_k; _k=$((_k+1)); done
        [ "$_sn" -eq "$_hi" ] && [ "$_ncl" -gt 1 ] && _role=prime
        P "    policy$_sp -> slot$_sn ($_role)"
      else
        P "    slot$_sn -> (empty)"
      fi
      _sn=$((_sn+1))
    done ;;
  *)
    _first=""; _last=""
    for _id in $_pol_ids; do [ -z "$_first" ] && _first="$_id"; _last="$_id"; done
    for _id in $_pol_ids; do
      if [ "$_id" = "$_first" ]; then
        if [ "$(echo $_pol_ids | wc -w)" -eq 2 ]; then P "    policy$_id -> slot0 (main)"; else P "    policy$_id -> slot0 (little)"; fi
      elif [ "$_id" = "$_last" ]; then P "    policy$_id -> slot2 (prime)"
      else P "    policy$_id -> slot1 (big)"; fi
    done
    P "    (reconstructed - governor did not publish slot_policy_ids)" ;;
esac
P "  PER-CORE map:"
for _c in /sys/devices/system/cpu/cpu[0-9]*; do
  _cn=$(basename "$_c")
  [ -r "$_c/cpufreq/scaling_cur_freq" ] || continue
  P "    $_cn: online=$(cat "$_c/online" 2>/dev/null || echo 1) cur=$(cat "$_c/cpufreq/scaling_cur_freq" 2>/dev/null)"
done

# --- 10b. CPU capacity / EAS energy model (key for Smart scheduling) ---
P ""
P "  CPU CAPACITY (EAS energy model — relative core strength):"
for _c in /sys/devices/system/cpu/cpu[0-9]*; do
  _cn=$(basename "$_c")
  [ -r "$_c/cpu_capacity" ] && P "    $_cn capacity = $(cat "$_c/cpu_capacity" 2>/dev/null)"
done

# --- 10c. sched / walt knobs ASB's governor reasons about ---
P ""
P "  SCHED / WALT globals:"
for _s in /proc/sys/kernel/sched_util_clamp_min /proc/sys/kernel/sched_util_clamp_max \
          /proc/sys/kernel/sched_util_clamp_min_rt_default /proc/sys/kernel/sched_schedstats; do
  [ -r "$_s" ] && P "    $(basename $_s) = $(cat $_s 2>/dev/null)"
done
for _wp in /sys/devices/system/cpu/walt/sched_boost \
           /proc/sys/walt/sched_boost; do
  [ -r "$_wp" ] && P "    $(echo $_wp|sed 's#.*/##') = $(cat $_wp 2>/dev/null)"
done
# msm_performance: a second CPU ceiling the kernel obeys. ASB registers there only in
# HEAVY/GAMING (msm_perf_boost_only=1); the vendor's perf and thermal services use it too.
# fix188: whose values they are, from the governor's own record (msm_asb_hold / msm_asb).
if [ -r /sys/kernel/msm_performance/parameters/cpu_max_freq ]; then
  _msm_v="$(cat /sys/kernel/msm_performance/parameters/cpu_max_freq 2>/dev/null)"
  P "    msm_performance cpu_max_freq = $_msm_v"
  _msm_h="$(grep -m1 '^msm_asb_hold=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  _msm_a="$(grep -m1 '^msm_asb=' /dev/.asb/state 2>/dev/null | cut -d= -f2)"
  # The values below each cluster's hardware maximum: a request somebody holds.
  _msm_low=""; _msm_own=0
  for _msm_p in /sys/devices/system/cpu/cpufreq/policy*; do
    _msm_c="$(awk '{print $1; exit}' "$_msm_p/related_cpus" 2>/dev/null)"
    _msm_hw="$(cat "$_msm_p/cpuinfo_max_freq" 2>/dev/null)"
    _msm_cv="$(printf '%s\n' "$_msm_v" | tr ' ' '\n' | sed -n "s/^${_msm_c:-x}://p" | head -1)"
    case "$_msm_cv$_msm_hw" in ''|*[!0-9]*) continue ;; esac
    [ "$_msm_cv" -lt "$_msm_hw" ] || continue
    _msm_low="${_msm_low}${_msm_low:+, }cpu${_msm_c} ${_msm_cv}"
    case ",${_msm_a:-}," in *",$_msm_cv,"*) _msm_own=1 ;; esac
  done
  if [ -z "$_msm_low" ]; then
    P "      (no ceiling held there - every cluster at its hardware maximum)"
  elif [ "$_msm_h" = 1 ]; then
    P "      (ASB's own HEAVY/GAMING registration, ${_msm_a:-?} kHz by cluster - the same ceilings it writes to scaling_max_freq)"
  elif [ "$_msm_own" = 1 ]; then
    P "      (ASB's last HEAVY/GAMING values (${_msm_a}), still in the node - releasing them on the way out did not land)"
  elif [ -n "$_msm_h" ]; then
    P "      (NOT ASB's: ASB holds nothing in this node now - the ceilings here (${_msm_low}) come from the vendor's perf/thermal service; the live ceiling is the lower of these and ASB's)"
  else
    P "      (whose values: unknown - this governor build does not publish msm_asb_hold)"
  fi
fi
if [ -f "$MODDIR/runtime/asb_vendor_cap.sh" ]; then
  _vc_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_vendor_cap.sh" status 2>/dev/null)"
  _vc_k() { printf '%s\n' "$_vc_out" | sed -n "s/^$1=//p" | head -1; }
  P "    vendor ceiling lift: mode=$(_vc_k mode) profile=$(_vc_k profile) held=$(_vc_k held) node=$(_vc_k node) perm=$(_vc_k node_perm) game_scene_off=$(_vc_k game_scene_off)"
  [ -n "$(_vc_k other_owner)" ] && P "      (another module owns this ceiling: $(_vc_k other_owner) - ASB leaves it alone)"
  [ -s /data/adb/asb/vendor_cap.log ] && tail -n 3 /data/adb/asb/vendor_cap.log 2>/dev/null | while IFS= read -r _vc_l; do P "      $_vc_l"; done
fi

# --- 10d. GPU full profile ---
P ""
P "  GPU (Adreno):"
_kg=/sys/class/kgsl/kgsl-3d0
if [ -d "$_kg" ]; then
  P "    model          = $(cat $_kg/gpu_model 2>/dev/null)"
  _g_gov="$(cat $_kg/devfreq/governor 2>/dev/null)"
  _g_cur="$(cat $_kg/devfreq/cur_freq 2>/dev/null)"
  _g_min="$(cat $_kg/devfreq/min_freq 2>/dev/null)"
  _g_max="$(cat $_kg/devfreq/max_freq 2>/dev/null)"
  _g_av="$(cat $_kg/devfreq/available_frequencies 2>/dev/null)"
  [ -n "$_g_cur" ] || _g_cur="$(cat $_kg/gpuclk 2>/dev/null)"
  [ -n "$_g_min" ] || _g_min="$(cat $_kg/min_gpuclk 2>/dev/null)"
  [ -n "$_g_max" ] || _g_max="$(cat $_kg/max_gpuclk 2>/dev/null)"
  [ -n "$_g_av" ] || _g_av="$(cat $_kg/gpu_available_frequencies 2>/dev/null)"
  if [ -z "$_g_gov" ] && [ -e "$_kg/max_pwrlevel" ]; then _g_gov="pwrlevel (no devfreq node; ASB caps through max_pwrlevel)"; fi
  P "    governor       = $_g_gov"
  P "    cur_freq       = $_g_cur"
  P "    min/max_freq   = $_g_min / $_g_max"
  P "    available_freq = $_g_av"
  P "    max_pwrlevel   = $(cat $_kg/max_pwrlevel 2>/dev/null)  (num_pwrlevels=$(cat $_kg/num_pwrlevels 2>/dev/null))"
  P "    min_pwrlevel   = $(cat $_kg/min_pwrlevel 2>/dev/null)"
  P "    default_pwr    = $(cat $_kg/default_pwrlevel 2>/dev/null)"
  P "    busy_pct       = $(cat $_kg/gpubusy 2>/dev/null)"
  P "    throttling     = $(cat $_kg/throttling 2>/dev/null)"
  # GPU write-test: does ASB actually control the GPU ceiling, or does the vendor governor
  # (msm-adreno-tz) override it like walt does for CPU?
  _gdv="$_kg/devfreq"
  if [ "$WRITE_TEST" != "1" ]; then
    NOTE "GPU write-test skipped in safe read-only mode (rerun with --write-test while idle)"
  elif [ -w "$_gdv/max_freq" ] && [ -s "$_gdv/available_frequencies" ]; then
    _g_orig="$(cat "$_gdv/max_freq" 2>/dev/null)"
    _g_try="$(tr ' ' '\n' < "$_gdv/available_frequencies" 2>/dev/null | grep -v '^$' | sort -n | awk 'NR==3{print}')"
    if [ -n "$_g_try" ] && [ "$_g_try" != "$_g_orig" ]; then
      echo "$_g_try" > "$_gdv/max_freq" 2>/dev/null
      _g_read="$(cat "$_gdv/max_freq" 2>/dev/null)"
      if [ "$_g_read" = "$_g_try" ]; then
        P "    [PASS] GPU max_freq write-test: wrote $_g_try, read back $_g_read (ASB CAN cap the GPU)"
      else
        P "    [FAIL] GPU max_freq write-test: wrote $_g_try but read back $_g_read (vendor governor OVERRIDES the GPU cap)"
      fi
      [ -n "$_g_orig" ] && echo "$_g_orig" > "$_gdv/max_freq" 2>/dev/null
    else
      P "    GPU write-test skipped (no distinct available freq)"
    fi
  elif [ -w "$_kg/max_pwrlevel" ]; then
    _p_orig="$(cat "$_kg/max_pwrlevel" 2>/dev/null)"
    _p_try=$(( ${_p_orig:-0} + 1 ))
    echo "$_p_try" > "$_kg/max_pwrlevel" 2>/dev/null
    _p_read="$(cat "$_kg/max_pwrlevel" 2>/dev/null)"
    if [ "$_p_read" = "$_p_try" ]; then
      P "    [PASS] GPU max_pwrlevel write-test: wrote $_p_try, read back $_p_read (ASB CAN cap via pwrlevel)"
    else
      P "    [FAIL] GPU max_pwrlevel write-test: wrote $_p_try but read back $_p_read (vendor OVERRIDES pwrlevel)"
    fi
    [ -n "$_p_orig" ] && echo "$_p_orig" > "$_kg/max_pwrlevel" 2>/dev/null
  fi
else
  _gdev=""
  for _gd in /sys/class/devfreq/*gpu* /sys/class/devfreq/*mali* /sys/class/devfreq/*powervr* \
             /sys/class/devfreq/*xclipse* /sys/class/devfreq/*adreno* /sys/class/devfreq/*kgsl*; do
    [ -r "$_gd/max_freq" ] && { _gdev="$_gd"; break; }
  done
  if [ -n "$_gdev" ]; then
    P "    generic devfreq  = ${_gdev##*/}"
    P "    governor        = $(cat "$_gdev/governor" 2>/dev/null)"
    P "    cur_freq        = $(cat "$_gdev/cur_freq" 2>/dev/null)"
    P "    min/max_freq    = $(cat "$_gdev/min_freq" 2>/dev/null) / $(cat "$_gdev/max_freq" 2>/dev/null)"
    P "    available_freq  = $(cat "$_gdev/available_frequencies" 2>/dev/null)"
    [ -r "$_gdev/load" ] && P "    load             = $(cat "$_gdev/load" 2>/dev/null)"
    NOTE "generic GPU telemetry is capability-gated; no KGSL pwrlevel assumptions are made"
  else
    NOTE "no recognised GPU devfreq backend (CPU/thermal policy remains active; GPU telemetry is unavailable)"
  fi
fi

# --- 10e. Thermal zones + cooling (why OP12 throttles differently) ---
P ""
P "  THERMAL zones (live temps; governor reads these to back off):"
_tsh_n=0; _tsh_v=""; _tsh_b=""
for _tz in /sys/class/thermal/thermal_zone*; do
  [ -d "$_tz" ] || continue
  _ty=$(cat "$_tz/type" 2>/dev/null)
  _tp=$(cat "$_tz/temp" 2>/dev/null)
  # This list claims to be live temperatures, so keep it that way. Hardware trip/setpoint
  # registers (e.g. cpu-hw-trip-* is a constant 95000 = 95C shutdown threshold, not a
  # reading) and the non-temperature pseudo-zone socd are not measurements; printing them
  # here made the governor look like it was reading 95C. Drop those, plus empty/non-numeric
  # and offline sensors (an unplugged PA reports -273000). The plausibility band is applied
  # to a milli-normalised copy so it holds whether the kernel reports milli-C or C.
  case "$_ty" in *trip*|*limit*|*setpoint*|*shutdown*|*crit*|*alarm*|socd) continue ;; esac
  case "$_tp" in ''|*[!0-9-]*) continue ;; esac
  _tc="$_tp"; [ "$_tc" -ge 1000 ] 2>/dev/null && _tc=$(( _tc / 1000 ))
  [ "$_tc" -lt -40 ] 2>/dev/null && continue
  [ "$_tc" -gt 150 ] 2>/dev/null && continue
  case "$_ty" in
    *cpu*|*gpu*|*skin*|*shell*|*soc*|*battery*|*modem*|*ddr*)
      P "    $(basename $_tz) [$_ty] = $_tp" ;;
  esac
  case "$_ty" in
    shell_front|shell_frame|shell_back)
      case "$_tp" in
        ''|*[!0-9]*) : ;;
        *) if [ "$_tsh_n" = 0 ]; then _tsh_v="$_tp"; _tsh_n=1
           elif [ "$_tp" = "$_tsh_v" ]; then _tsh_n=$((_tsh_n + 1))
           else _tsh_n=99; fi ;;
      esac ;;
    battery) case "$_tp" in ''|*[!0-9]*) : ;; *) _tsh_b="$_tp" ;; esac ;;
  esac
done
# Three shell sensors that agree to the last digit and sit on the battery's own reading are one
# battery thermistor under three names: some ROMs fill the zones that way. The skin limit and
# "cool body" are then judged by the battery, which follows the case minutes late - worth
# knowing before reading any skin figure in this report. Real shell sensors differ by tenths.
if [ "$_tsh_n" = 3 ] && [ -n "$_tsh_b" ] && [ "$_tsh_v" -ge 1000 ]; then
  _tsh_d=$((_tsh_v - _tsh_b)); [ "$_tsh_d" -lt 0 ] && _tsh_d=$((0 - _tsh_d))
  [ "$_tsh_d" -le 300 ] && \
    NOTE "the three shell sensors all read what the battery sensor reads ($_tsh_v / $_tsh_b): on this ROM they look like the battery thermistor, so skin figures here are the battery's temperature and lag behind the case"
fi
# thermal config / mitigation
[ -d /sys/class/thermal/cooling_device0 ] && \
  P "  cooling devices present: $(ls -d /sys/class/thermal/cooling_device* 2>/dev/null | wc -l)"

# --- 10f. Battery state (affects what the battery profile should target) ---
P ""
P "  BATTERY:"
_bp=/sys/class/power_supply/battery
if [ -d "$_bp" ]; then
  P "    capacity   = $(cat $_bp/capacity 2>/dev/null)%"
  P "    status     = $(cat $_bp/status 2>/dev/null)"
  P "    temp       = $(cat $_bp/temp 2>/dev/null)"
  P "    current_now= $(cat $_bp/current_now 2>/dev/null)"
  P "    health     = $(cat $_bp/health 2>/dev/null)"
fi

# --- 10g. ASB governor live state (what it actually decided) ---
P ""
P "  ASB GOVERNOR live state:"
# WRITE-TEST: prove whether ASB can actually set scaling_max_freq on this device.
# If readback != what we wrote, the OEM/kernel is rejecting or overriding ASB's caps — which
# fully explains caps that never match ASB's intended per-device percentages (and battery-mode
# jank if caps don't apply).
_wt_pol="/sys/devices/system/cpu/cpufreq/policy0"
if [ "$WRITE_TEST" != "1" ]; then
  NOTE "CPU scaling_max write-test skipped in safe read-only mode (rerun with --write-test while idle)"
elif [ -w "$_wt_pol/scaling_max_freq" ]; then
  _wt_orig="$(cat "$_wt_pol/scaling_max_freq" 2>/dev/null)"
  # pick a mid available freq distinct from current
  _wt_try="$(tr ' ' '\n' < "$_wt_pol/scaling_available_frequencies" 2>/dev/null | grep -v '^$' | sort -n | awk 'NR==3{print}')"
  if [ -n "$_wt_try" ] && [ "$_wt_try" != "$_wt_orig" ]; then
    echo "$_wt_try" > "$_wt_pol/scaling_max_freq" 2>/dev/null
    sleep 1
    _wt_read="$(cat "$_wt_pol/scaling_max_freq" 2>/dev/null)"
    if [ "$_wt_read" = "$_wt_try" ]; then
      P "    [PASS] scaling_max write-test: wrote $_wt_try, read back $_wt_read (ASB CAN control caps)"
    else
      P "    [FAIL] scaling_max write-test: wrote $_wt_try but read back $_wt_read (OEM/kernel OVERRIDES ASB caps!)"
    fi
    # restore
    echo "$_wt_orig" > "$_wt_pol/scaling_max_freq" 2>/dev/null
  else
    P "    write-test skipped (no distinct available freq)"
  fi
else
  P "    [FAIL] scaling_max_freq is NOT writable on policy0 (ASB cannot cap CPU here!)"
fi
P "    current_profile = $(cat "$MODDIR/current_profile" 2>/dev/null || gp persist.asb.profile)"
# smart_mode flag decides whether the governor owns caps (smart) or the shell does (manual).
# If this is 1 while a manual profile is selected, the governor may be fighting
# apply_screen_aware_caps for the cap — the #1 thing to check when the live caps don't match
# the per-device percentages.
_smf="$(cat /data/adb/asb/smart_mode_enabled 2>/dev/null)"
P "    smart_mode_enabled flag = ${_smf:-<absent>}"
P "    smart_prev_profile = $(cat /data/adb/asb/smart_prev_profile 2>/dev/null || echo '<absent>')"
for _gp in persist.asb.profile persist.asb.smart.alpha persist.asb.last_plan \
           persist.asb.battery.session persist.asb.smart.state; do
  _gv="$(gp $_gp)"; [ -n "$_gv" ] && P "    $_gp = $_gv"
done
# governor's own log tail (decisions, throttle events). The persistent log is
# the authoritative one; check it plus the volatile copies.
for _lg in /data/adb/asb/governor_persist.log "$MODDIR/asb.log" \
           /data/adb/asb/asb.log /data/local/tmp/asb.log; do
  [ -f "$_lg" ] && { P "    log tail ($_lg):"; tail -12 "$_lg" 2>/dev/null | while IFS= read -r _l; do P "      $_l"; done; break; }
done
# Starts by kind (fix144): the tail listed twelve starts and could not say which were boots.
# Lines from fix144 on carry the seconds since boot, and a clean exit writes its own line;
# a start long after boot with no clean stop before it is a death that was restarted.
# asb_gov_starts_begin
asb_gov_starts() {   # stdin: governor_persist.log; stdout: "starts boot after_clean after_crash" or nothing
  awk '/ stopped cleanly / { clean = 1; next }
    / started \(pid [0-9]+, [0-9]+s after boot\)/ {
      s = $0; sub(/.*, /, "", s); sub(/s after boot.*/, "", s); n++
      if (s + 0 <= 300) b++; else if (clean) r++; else c++
      clean = 0; next }
    / started \(pid [0-9]+\)/ { clean = 0 }
    END { if (n) printf "%d %d %d %d\n", n, b, r, c }'
}
# asb_gov_starts_end
_gst="$(asb_gov_starts < /data/adb/asb/governor_persist.log 2>/dev/null)"
if [ -n "$_gst" ]; then
  set -- $_gst
  NOTE "governor starts (since fix144): $1 - at boot $2, after a clean stop $3 (profile to/from stock, restore, Smart reset), after a crash $4"
  [ "$4" -gt 0 ] 2>/dev/null && NOTE "  a crash: the process died with no clean stop and the housekeeping check restarted it - the tombstones list above may name it"
fi
_gdr="$(grep -c 'governor: pid [0-9]* had died' /dev/.asb_profile_state/runtime_apply.log 2>/dev/null)"
# A log capped within the boot (asb_log_cap.sh) names the deaths in its removed middle.
_gdr_cut="$(sed -n 's/.*asb_log_cap: removed lines=[0-9]* bytes=[0-9]* deaths=\([0-9]*\).*/\1/p' /dev/.asb_profile_state/runtime_apply.log 2>/dev/null | awk '{ s += $1 } END { print s + 0 }')"
_gdr=$(( ${_gdr:-0} + ${_gdr_cut:-0} ))
[ "${_gdr:-0}" -gt 0 ] 2>/dev/null && NOTE "governor found dead and restarted by the housekeeping check since boot: $_gdr time(s)"
# Pull the most recent screen_aware_caps decision (what the shell INTENDED to
# write) so it can be compared against the live %-of-hw readout above. A
# mismatch means something overwrote the shell caps after they were applied.
for _lg in /data/adb/asb/governor_persist.log "$MODDIR/asb.log" /data/adb/asb/asb.log; do
  [ -f "$_lg" ] || continue
  _sac="$(grep "screen_aware_caps:" "$_lg" 2>/dev/null | tail -1)"
  [ -n "$_sac" ] && P "    last screen_aware_caps: $_sac"
  break
done

# --- 10h. profile_bounds the module shipped (compare vs hardware above) ---
P ""
P "  SHIPPED battery rails (compare against hw freqs above):"
# The source profile_bounds.conf is intentionally NOT shipped in the installed module (it's a
# dev/source artifact); what ships is the generated .sh (and the values baked into the governor
# binary).
_pb=""
for _cand in "$MODDIR/config/profile_bounds.generated.sh" "$MODDIR/config/profile_bounds.conf"; do
  [ -f "$_cand" ] && { _pb="$_cand"; break; }
done
if [ -n "$_pb" ]; then
  P "    (source: $(basename "$_pb"))"
  grep -E '^(BATTERY|BALANCED|PERFORMANCE)_CPU_(MIN|MAX|CAP)_' "$_pb" 2>/dev/null | while IFS= read -r _l; do P "    $_l"; done
else
  NOTE "no shipped bounds file found (generated.sh expected in module/config)"
fi
P ""
case "${_ovr_flag:-0}:${_dba:-0}" in
  1:[1-9]*)
    NOTE "not in force on this phone: the governor loaded ${_dba} device-adaptive value(s) at start (section 0a6 lists them); the rails above are only the fallback if that synthesis is rejected"
    ;;
  *)
    P "  >>> TUNING HINT: compare BATTERY_CPU_MAX_* above with each cluster's real"
    P "      'available' table. If a battery cap doesn't line up with an actual"
    P "      frequency step for THIS SoC's clusters, the governor may be pinning the"
    P "      wrong cluster low (the likely cause of OP12 battery-mode sluggishness)."
    ;;
esac

if [ -r "$_kcaps" ]; then
  SEC "10b. KRILIKD DEVICE EVIDENCE  (kernel plan N1: the ten checks a build needs to be marked known-good)"
  _ke_sid="$(sed -n 's/^stack_id=//p' "$_kcaps" | head -n 1 | tr -cd 'a-z0-9-' | cut -c1-20)"
  _ke_dmesg="$(dmesg 2>/dev/null)"
  _ke_res="$(krk_ev_checks)"
  _ke_bad=""; _ke_part=""
  _ke_ifs="$IFS"; IFS='
'
  for _ke_l in $_ke_res; do
    IFS='|' read -r _ke_n _ke_s _ke_d <<EOF_KE
$_ke_l
EOF_KE
    P "  $(printf '%-15s %-8s %s' "$_ke_n" "$_ke_s" "$_ke_d")"
    case "$_ke_n|$_ke_d" in vendor_modules\|*'not loaded:'*) _ke_ml="$(krk_ev_modlines "$_ke_d")"; [ -z "$_ke_ml" ] || P "$_ke_ml" ;; esac
    case "$_ke_s" in
      passed) ;;
      partial) _ke_part="${_ke_part:+$_ke_part, }$_ke_n" ;;
      *) _ke_bad="${_ke_bad:+$_ke_bad, }$_ke_n" ;;
    esac
  done
  IFS="$_ke_ifs"
  [ -n "$_ke_part" ] && NOTE "Partly passed: $_ke_part. Some vendor modules of this firmware are not loaded, with no symbol or version-magic error in dmesg. KRILIKD for OnePlus 15 is built from Google GKI (AOSP) sources, not OnePlus sources, so some OnePlus vendor modules (for example ones that need OnePlus-only kernel symbols) may not load on it; the dmesg reason for each is shown under vendor_modules. KRILIKD still counts it as not passed for known-good."
  if [ -z "$_ke_bad" ] && [ -z "$_ke_part" ]; then
    NOTE "All ten passed on stack $_ke_sid. To mark this build known-good, paste the evidence_json line into KRILIKD's 'Mark build as known-good' (device_validation); it is matched to the build by stack_id."
  elif [ -n "$_ke_bad" ]; then
    NOTE "Not passed: $_ke_bad. The build stays boot-only until every check passes (a not_run check needs its condition, e.g. a SIM, then a new report)."
  fi
  P "  evidence_json: $(krk_ev_json "$_ke_res" "$_ke_sid")"
  unset _ke_dmesg _ke_ml
fi

_kvs_fw="$(getprop ro.build.display.id 2>/dev/null | tr -cd 'A-Za-z0-9._()-' | cut -c1-80)"
case "$(getprop ro.product.manufacturer 2>/dev/null)|$(uname -r 2>/dev/null)" in
  [Oo][Nn][Ee][Pp][Ll][Uu][Ss]\|6.12.*-android16*|[Oo][Nn][Ee][Pp][Ll][Uu][Ss]\|6.1.*-android14*)
    SEC "10c. VENDOR MODULE SYMBOLS  (kernel plan N7: what this firmware's modules import, once per firmware)"
    _kvs_c="${ASB_KRK_VS_CACHE:-/data/adb/asb/vendor_symbols.txt}"
    if [ -s "$_kvs_c" ] && grep -qxF "# firmware=$_kvs_fw" "$_kvs_c" 2>/dev/null; then
      NOTE "Already read for firmware $_kvs_fw: $(sed -n 's/^# modules=//p' "$_kvs_c" | head -n 1). The list is in an earlier report and in $_kvs_c."
    else
      mkdir -p "${_kvs_c%/*}" 2>/dev/null
      krk_vendor_symbols "$_kvs_c"
      if [ "$(grep -vc '^#' "$_kvs_c" 2>/dev/null)" -gt 0 ] 2>/dev/null; then
        NOTE "New firmware $_kvs_fw: $(sed -n 's/^# modules=//p' "$_kvs_c" | head -n 1). KRILIKD's CI checks every image against this list (.github/device-vendor-symbols.txt)."
        P "  ---- vendor_symbols begin ----"
        while IFS= read -r _kvs_l; do P "$_kvs_l"; done < "$_kvs_c"
        P "  ---- vendor_symbols end ----"
      else
        rm -f "$_kvs_c"
        NOTE "No vendor module could be read (no modules found or no __versions section)."
      fi
    fi
    ;;
esac

SEC "11. YOUR SETTINGS vs WHAT IS LIVE  (the short answer)"
_ux_ship="$MODDIR/config/governor.conf.shipped"
_ux_own="$MODDIR/config/key_ownership.tsv"
_ux_web="$MODDIR/webroot/index.html"
_ux_boot="${ASB_DIAG_BOOT_CONF:-/dev/.asb_profile_state/governor.boot.conf}"
_ux_conf_rows() {
  awk -v t="$1" '
    /^[[:space:]]*#/ { next }
    {
      i = index($0, "="); if (i < 2) next
      k = substr($0, 1, i - 1); gsub(/[[:space:]]/, "", k)
      if (k !~ /^[A-Za-z0-9_]+$/) next
      v = substr($0, i + 1); gsub(/\r/, "", v); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v)
      print t "|" k "|" v
    }' "$2" 2>/dev/null
}
_ux_web_rows() {
  awk '
    BEGIN { q = sprintf("%c", 39); rk = "[{] key:" q "[A-Za-z0-9_]+" q; rn = " name:" q "[^" q "]*" q
            rg = "[A-Za-z0-9_]+:" q "(audio|camera|iface|net|battery|ui)" q; rr = "[A-Za-z0-9_]+:APPLY_REBOOT" }
    /^const CFG_ITEMS = \[/ { it = 1 }
    /^const CFG_GROUP_OF = [{]/ { gr = 1 }
    /^const APPLY_MODE = [{]/ { am = 1 }
    it && match($0, rk) { pk = substr($0, RSTART + 7, RLENGTH - 8) }
    it && pk != "" && match($0, rn) {
      n = substr($0, RSTART + 7, RLENGTH - 8)
      gsub(/\\u00[bB]7/, "/", n); gsub(/\\u201[34]/, "-", n); gsub(/\\u2019/, q, n); gsub(/\\u[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]/, "?", n)
      print "N|" pk "|" n; pk = ""
    }
    gr { s = $0; while (match(s, rg)) { m = substr(s, RSTART, RLENGTH); c = index(m, ":"); print "G|" substr(m, 1, c - 1) "|" substr(m, c + 2, length(m) - c - 2); s = substr(s, RSTART + RLENGTH) } }
    am { s = $0; while (match(s, rr)) { m = substr(s, RSTART, RLENGTH); print "R|" substr(m, 1, index(m, ":") - 1) "|1"; s = substr(s, RSTART + RLENGTH) } }
    /^\];/ { it = 0 }
    /^[}];/ { gr = 0; am = 0 }' "$_ux_web" 2>/dev/null
}
_ux_rows="$( {
  _ux_web_rows
  awk -F'|' '!/^#/ && NF >= 2 { print "O|" $1 "|" $2 }' "$_ux_own" 2>/dev/null
  _ux_conf_rows S "$_ux_ship"
  _ux_conf_rows C "$CONF"
  _ux_conf_rows B "$_ux_boot"
} | awk -F'|' "$_dns_awk"'
  function cut(k, v) { v = dnsk(k, v); return length(v) > 36 ? substr(v, 1, 33) "..." : v }
  # Owner 12.12: the EQ bands are no CFG_ITEMS cards and printed as bare dsp_eq_speaker_b0_f.
  function nm(k,   e) {
    if (k in N) return N[k]
    if (split(k, e, "_") == 5 && e[1] == "dsp" && e[2] == "eq" && e[4] ~ /^b[0-2]$/ && e[5] ~ /^[fqg]$/)
      return "EQ " e[3] " band " (substr(e[4], 2) + 1) " " (e[5] == "f" ? "freq Hz" : (e[5] == "q" ? "Q x10" : "gain x0.1 dB"))
    return k
  }
  { t = $1; k = $2; v = substr($0, length(t) + length(k) + 3) }
  t == "N" && !(k in N) { N[k] = v }
  t == "G" { G[k] = v }
  t == "R" { R[k] = 1 }
  t == "O" { O[k] = v }
  t == "S" && !(k in S) { S[k] = v }
  t == "C" && !(k in C) { C[k] = v }
  t == "B" && !(k in B) { B[k] = v; nb++ }
  END {
    split("audio camera iface net battery ui", go, " "); split("Audio Camera Interface Network Battery System", gn, " ")
    for (i = 1; i <= 6; i++) gi[go[i]] = i
    for (k in O) {
      if (O[k] != "user" && O[k] != "advanced") continue
      tot++
      if (!(k in S) || !(k in C) || S[k] == C[k]) continue
      g = (k in G) ? G[k] : (k ~ /^dsp_/ ? "audio" : "ui"); x = (g in gi) ? gi[g] : 6
      p = (nb && (k in R) && (k in B) && B[k] != C[k]) ? 1 : 0
      printf "A|%d|%s|%s|%s|%s|%s|%d\n", x, gn[x], nm(k), k, cut(k, S[k]), cut(k, C[k]), p
    }
    for (k in R) if (nb && (k in B) && (k in C) && B[k] != C[k]) printf "P|%s|%s|%s|%s\n", nm(k), k, cut(k, B[k]), cut(k, C[k])
    printf "T|%d|%d\n", tot, nb ? 1 : 0
  }' | sort -t'|' -k1,1 -k2,2n -k4,4)"
# Informational read-only snapshot; deliberately excluded from PASS/FAIL and pass_ratio.
P ""
P "  CURRENT SYSTEM PRESSURE + ZYGISK OBSERVER + LSPOSED HOOKS (informational, no changes applied)"
if [ -r "$MODDIR/tools/asb_device_info.sh" ]; then
  _asb_observer_diag="$(sh "$MODDIR/tools/asb_device_info.sh" --observer 2>/dev/null | awk -F '\t' '$1 == "D" && ($2 == "system_load" || $2 == "zygisk_observer" || $2 == "zygisk_provider" || $2 == "lsposed_hooks") { print $2 "\t" $3 "\t" $4 }')"
  if [ -n "$_asb_observer_diag" ]; then
    _asb_zdiag_field() {
      printf '%s\n' "$_asb_observer_diag" | awk -F '\t' -v k="$1" '$1 == "zygisk_observer" && $2 == k { print $3; found=1; exit } END { if (!found) print "unknown" }'
    }
    _zd_state="$(_asb_zdiag_field link_state)"; [ -n "$_zd_state" ] || _zd_state=unknown
    case "$_zd_state" in
      connected) _zd_verdict='CONNECTED - validated live observed process(es)' ;;
      confirmed) _zd_verdict='CHANNEL CONFIRMED - fresh companion evidence, no live PID currently validated' ;;
      waiting) _zd_verdict='WAITING - work is selected, but no current companion event is proven' ;;
      idle) _zd_verdict='IDLE - enabled, but no allowlisted app, cold-start lift or ledger is selected' ;;
      quiet) _zd_verdict="QUIET - channel confirmed with the current policy; no app process has started for $(( $(_asb_zdiag_field state_age_ms | tr -dc '0-9' | sed 's/^$/0/') / 60000 )) min (the channel only speaks when one starts)" ;;
      stale) _zd_verdict='STALE - historical state only; no current injection is claimed' ;;
      safe) _zd_verdict='SAFE MODE - new injection and requests are disabled' ;;
      off) _zd_verdict='DISABLED - observer is off for new processes' ;;
      rejected) _zd_verdict='REJECTED - the companion is reachable but refused every frame; no app process was accepted' ;;
      degraded) _zd_verdict='DEGRADED - events were accepted, but refused frames are at least as many' ;;
      *) _zd_verdict='UNKNOWN - insufficient read-only evidence; support is not ruled out' ;;
    esac
    # V66 test32: link and provider health join the verdict as their own counters. Settings
    # FAIL keeps its meaning; off, idle, safe and unknown never count as a Zygisk failure.
    _zd_pfield() {
      printf '%s\n' "$_asb_observer_diag" | awk -F '\t' -v k="$1" '$1 == "zygisk_provider" && $2 == k { print $3; found=1; exit } END { if (!found) print "unknown" }'
    }
    if [ "$(_asb_zdiag_field enabled)" = 1 ] && [ "$(_asb_zdiag_field safe_mode)" != on ]; then
      case "$_zd_state" in
        rejected) ZYF=$((ZYF + 1)); ZYF_LIST="${ZYF_LIST:+$ZYF_LIST, }companion rejected every frame ($(_asb_zdiag_field invalid_reasons | tr -cd 'a-z0-9_=,'))" ;;
        degraded) ZYD=$((ZYD + 1)) ;;
      esac
      if [ "$(_zd_pfield coexistence_class)" = conflict ] || [ "$(_zd_pfield install_state)" = multiple_enabled ] \
         || [ "$(_zd_pfield provider_kind)" = ambiguous ]; then
        ZYF=$((ZYF + 1)); ZYF_LIST="${ZYF_LIST:+$ZYF_LIST, }provider conflict ($(_zd_pfield conflict | tr -cd 'a-z0-9_ '))"
      fi
      # One provider beside a staged payload whose coexistence is not proven: not a conflict and
      # not a PASS either - no library is moved (no_mutation); the companion is judged apart.
      [ "$(_zd_pfield coexistence_class)" = unproven ] && ZYU=$((ZYU + 1))
    fi
    if [ "${ZYF:-0}" -gt 0 ]; then _zd_health="FAIL - $ZYF_LIST"
    elif [ "${ZYD:-0}" -gt 0 ]; then _zd_health='DEGRADED - accepted events with as many refusals'
    elif [ "${ZYU:-0}" -gt 0 ]; then _zd_health="UNPROVEN - one provider beside a staged payload whose coexistence is not proven ($(_zd_pfield conflict | tr -cd 'a-z0-9_')); libraries not moved"
    else case "$_zd_state" in
      connected|confirmed) _zd_health='PASS - by the evidence below (no improvement percentage is claimed)' ;;
      quiet) _zd_health='PASS (quiet) - confirmed earlier with the current policy; not a current connection' ;;
      off) _zd_health='OFF - observer disabled' ;; safe) _zd_health='N/A - safe mode' ;;
      idle) _zd_health='N/A - nothing selected' ;; waiting) _zd_health='N/A - waiting for a selected app start' ;;
      stale) _zd_health='UNKNOWN - no fresh evidence' ;; *) _zd_health='UNKNOWN - insufficient evidence' ;;
    esac; fi
    P "  ASB <-> ZYGISK / INJECTION VERDICT"
    P "     link       : $_zd_verdict"
    P "     health     : $_zd_health"
    case "$_zd_state:$(_asb_zdiag_field events_dropped_invalid):$(_asb_zdiag_field policy_seen_generation)" in
      connected:0:*|confirmed:0:*|quiet:0:*)
        # OP15 test58: "acknowledged" is the generation of the last app start the companion let
        # in. A policy written after the companion's last report (or loaded, with no start
        # since) is not a fault; only a companion that reported after the write and still holds
        # an older policy keeps "pending".
        if [ "$(_asb_zdiag_field policy_seen_generation)" = "$(_asb_zdiag_field policy_generation)" ]; then
          P "     companion  : PASS - accepted senders, no refused frame, policy acknowledged (judged apart from the provider verdict)"
        elif [ "$(_asb_zdiag_field policy_loaded_generation)" = "$(_asb_zdiag_field policy_generation)" ]; then
          P "     companion  : PASS - accepted senders, no refused frame, current policy loaded; no app started under it yet (judged apart from the provider verdict)"
        elif [ "$(_asb_zdiag_field policy_written_after_report)" = 1 ]; then
          P "     companion  : events accepted; the policy was rewritten after the companion's last report - it is read at the next app start (not a fault)"
        else P "     companion  : events accepted; policy acknowledgement pending (the companion reported after the policy was written and still holds an older one)"; fi ;;
      *) P "     companion  : see link and refused above" ;;
    esac
    P "     refused    : invalid=$(_asb_zdiag_field events_dropped_invalid) reasons=$(_asb_zdiag_field invalid_reasons) consistent=$(_asb_zdiag_field invalid_reasons_consistent) auth_by_credentials=$(_asb_zdiag_field auth_by_credentials) auth_by_peercred=$(_asb_zdiag_field auth_by_peercred)"
    P "     provider   : kind=$(_zd_pfield provider_kind) builtin_payload=$(_zd_pfield builtin_payload) coexistence=$(_zd_pfield coexistence_class) root_stack=$(_zd_pfield root_stack)"
    # KriZygisk reports its own runtime through a documented status interface (read-only).
    [ "$(_zd_pfield provider_kind)" = krizygisk ] && P "     krizygisk  : runtime=$(_zd_pfield runtime_state) monitor=$(_zd_pfield krizygisk_monitor) mode=$(_zd_pfield krizygisk_monitor_mode) zygote=[$(_zd_pfield krizygisk_zygote)] daemon=[$(_zd_pfield krizygisk_daemon)] watcher=[$(_zd_pfield krizygisk_config_watcher)] safe_resetprop=$(_zd_pfield krizygisk_safe_resetprop)"
    # KriZygisk v3.3: a 32-bit Zygote it cannot inject is information (its apps run without modules), not "partial".
    [ "$(_zd_pfield provider_kind)" = krizygisk ] && [ "$(_zd_pfield krizygisk_zygote32)" != unknown ] && P "     kz 32-bit  : $(_zd_pfield krizygisk_zygote32) - information only"
    # KriZygisk's own guard (any registry verdict): rival = it sat this boot out next to another Zygisk.
    _zd_kg="$(_zd_pfield krizygisk_guard)"; _zd_kl="$(_zd_pfield krizygisk_leftovers)"
    if [ "$_zd_kg" != unknown ] || [ "$_zd_kl" != unknown ]; then
      P "     kz guard   : state=$_zd_kg leftovers=$(printf '%s' "$_zd_kl" | sed 's/^unknown$/none listed/')"
      [ "$_zd_kg" = rival ] && P "  [WARN] KriZygisk did not start this boot: another Zygisk is enabled ($(_zd_pfield krizygisk_rival)). Keep one and reboot; nothing was disabled."
    fi
    if [ "$(_zd_pfield provider_kind)" = krizygisk ]; then
      # KriZygisk v4.1: ASB's library asleep (zygisk/dormant), exec gate verdict, launch cost.
      _zd_kv="$(_zd_pfield krizygisk_dormant)"; [ "$_zd_kv" = unknown ] || P "     kz asb lib : $_zd_kv (sleeping = KriZygisk does not load ASB's library into apps while no ASB Zygisk feature is on)"
      _zd_kv="$(_zd_pfield krizygisk_gate)"; [ "$_zd_kv" = unknown ] || P "     kz gate    : $_zd_kv"
      _zd_kv="$(_zd_pfield krizygisk_launch)"; [ "$_zd_kv" = unknown ] || P "     kz launch  : $_zd_kv"
      _kj_log="${TMPDIR:-/data/local/tmp}/asbdiag_kzjni.$$"
      logcat -d -b main -v epoch -s zygisk-core64 zygisk-core32 > "$_kj_log" 2>/dev/null
      _kj_old="$(logcat -d -b main -v epoch 2>/dev/null | awk '$1 ~ /^[0-9]+\.[0-9]+$/ { sub(/\..*/, "", $1); print $1; exit }')"
      _kj_pid="$(pidof zygote64 2>/dev/null | awk '{print $1}')"; [ -n "$_kj_pid" ] || _kj_pid="$(pidof zygote 2>/dev/null | awk '{print $1}')"
      _kj_zs=""
      if [ -n "$_kj_pid" ] && [ -r "/proc/$_kj_pid/stat" ]; then
        _kj_zs="$(awk -v now="$(date +%s)" -v up="$(cut -d' ' -f1 /proc/uptime 2>/dev/null)" '{ sub(/^.*\) /, ""); printf "%d", now - (up - $20 / 100) }' "/proc/$_kj_pid/stat" 2>/dev/null)"
      fi
      _kj_v="$(kz_jni_verdict "$_kj_log" "$_kj_old" "$_kj_zs")"; rm -f "$_kj_log"
      _kj_ui="aosp"; [ -n "$(getprop ro.build.version.oneui 2>/dev/null)" ] && _kj_ui="oneui"
      _kj_b="Android SDK $(getprop ro.build.version.sdk 2>/dev/null), $_kj_ui variants"
      case "${_kj_v%%\|*}" in
        matched) P "     zygote jni : matched - all three Zygote entry points have a known signature ($_kj_b; the log covers zygote's start)" ;;
        mismatch) P "  [WARN] KriZygisk found no known JNI signature for ${_kj_v#*\|} on this build ($_kj_b): Zygisk modules do not load in those processes. Send this report so the signature can be added." ;;
        no_vm) P "  [WARN] KriZygisk could not reach the Zygote VM (JNI_GetCreatedJavaVMs not found): no Zygote method was hooked this boot ($_kj_b)." ;;
        *) P "     zygote jni : not known - the log no longer reaches back to zygote's start; a mismatch shows here in a report taken soon after a reboot ($_kj_b)" ;;
      esac
      _kz_dir="${ASB_KRZ_DIR:-}"
      [ -n "$_kz_dir" ] || for _kzc in /data/system_de/kzd /data/system_de/nyazygisk /data/system_de/neozygisk; do
        grep -q '^name=KriZygisk' "$_kzc/module.prop" 2>/dev/null && { _kz_dir="$_kzc"; break; }
      done
      _kz_ev="${_kz_dir:-/data/system_de/kzd}/events.log"
      if [ -s "$_kz_ev" ]; then
        P "     kz events  : $(grep -c '^[0-9]' "$_kz_ev" 2>/dev/null) in KriZygisk's events.log, last 10:"
        tail -n 10 "$_kz_ev" 2>/dev/null | kz_events_fmt "$(date +%s)" | while IFS= read -r _kz_l; do P "       $_kz_l"; done
      fi
    fi
    P "     injection  : loaded=$(_asb_zdiag_field loaded_processes) freshness=$(_asb_zdiag_field state_freshness) age_ms=$(_asb_zdiag_field state_age_ms) events=$(_asb_zdiag_field events_total) spawn=$(_asb_zdiag_field spawn_events)"
    P "     tracking   : allowlisted_starts=$(_asb_zdiag_field observe_requested) legacy_socket_kept=$(_asb_zdiag_field observe_retained) process_fd=$(_asb_zdiag_field observe_pidfd) untracked=$(_asb_zdiag_field observe_untracked) watching_now=$(_asb_zdiag_field observe_watching) exits_by_fd=$(_asb_zdiag_field exits_pidfd) exits_by_socket=$(_asb_zdiag_field exits_peer) excluded=$(_asb_zdiag_field excluded_spawns)"
    P "     policy     : written_gen=$(_asb_zdiag_field policy_generation) acknowledged_gen=$(_asb_zdiag_field policy_seen_generation) loaded_gen=$(_asb_zdiag_field policy_loaded_generation) allowlisted_apps=$(_asb_zdiag_field enabled_packages)"
    P "     features   : observer=$(_asb_zdiag_field enabled) lifecycle_hints=$(_asb_zdiag_field lifecycle_hints) cold_start=$(_asb_zdiag_field launch_hints) ledger=$(_asb_zdiag_field spawn_ledger) safe_mode=$(_asb_zdiag_field safe_mode)"
    P "     activity   : hints=$(_asb_zdiag_field policy_hints)/accepted=$(_asb_zdiag_field hints_accepted)/vetoed=$(_asb_zdiag_field hints_vetoed)/not_sent_screen_off=$(_asb_zdiag_field hints_screen_off) launches=$(_asb_zdiag_field launch_events)/accepted=$(_asb_zdiag_field launch_accepted) ledger=$(_asb_zdiag_field ledger_events)"
    P "     overhead   : companion_ipc_cpu_ms=$(_asb_zdiag_field ipc_cpu_ms) ipc_wakeups=$(_asb_zdiag_field ipc_wakeups) observed_app_rss_kb=$(_asb_zdiag_field memory_kb)"
    P "     loops      : screen_off_restart_loops=$(_asb_zdiag_field ledger_restart_loops)"
    P "     staging    : installed_abis=$(_asb_zdiag_field installed_abis) (files alone are not injection evidence)"
    case "$(_asb_zdiag_field abi32)" in installed|unknown|'') : ;; *) P "     arm32      : $(_asb_zdiag_field abi32)" ;; esac
    if [ -f "$MODDIR/runtime/asb_zygisk_guard.sh" ]; then
      _zg_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_guard.sh" status 2>/dev/null)"
      P "     guard      : level=$(printf '%s\n' "$_zg_out" | sed -n 's/^level=//p' | head -1) restricted_now=$(printf '%s\n' "$_zg_out" | grep -c '^active|') unused_apps_restricted=$(printf '%s\n' "$_zg_out" | grep -c '^held|') unused_apps_suggested=$(printf '%s\n' "$_zg_out" | grep -c '^suggest|') history_days10=$(printf '%s\n' "$_zg_out" | sed -n 's/^history_days10=//p' | head -1) screen_off_periods=$(printf '%s\n' "$_zg_out" | grep -c '^night|')"
      printf '%s\n' "$_zg_out" | awk -F'|' '$1 == "active" { printf "       restricted now: %s (%s, restricted after %s starts, %s starts since%s)\n", $2, $5, $4, ($6 == "" ? "?" : $6), ($5 == "loop_on" ? ", held until epoch " $7 : "") }
          $1 == "held" { printf "       unused app restricted by the owner: %s (background starts/day x10 before %s, after %s)\n", $2, $4, ($5 < 0 ? "counting" : $5) }
          $1 == "suggest" { printf "       unused app suggested: %s (%s background starts in %.1f days, never opened)\n", $2, $3, $4 / 10 }
          $1 == "skip" { printf "       never opened, not suggested: %s (%s background starts; %s)\n", $2, $3, ($4 == "protected" ? "on a keep list" : $4 == "budget_recent" ? "Smart limited it less than 3 days ago" : "Android calls it in use") }
          $1 == "bg" { printf "       background starts since enabled: %s %s (of all starts: screen off %s, screen on %s, minus %s opened by you)\n", $2, $3, $4, $5, $6 }
          $1 == "night" { printf "       screen-off period of %d min: %s process starts, %s app(s) restricted, most: %s\n", int(($3 - $2) / 60), $4, $5, $6 }' \
        | head -n 24 | while IFS= read -r _zg_l; do P "$_zg_l"; done
    fi
    if [ -f "$MODDIR/runtime/asb_zygisk_aot.sh" ]; then
      _za_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_aot.sh" status 2>/dev/null)"
      _za_kv() { printf '%s\n' "$_za_out" | sed -n "s/^$1=//p" | head -1; }
      if ! printf '%s\n' "$_za_out" | grep -qx 'version=1'; then
        _za_err="$(MODDIR="$MODDIR" sh -n "$MODDIR/runtime/asb_zygisk_aot.sh" 2>&1 | head -n 2 | tr '\n' ' ')"
        [ -n "$_za_err" ] || _za_err="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_aot.sh" status 2>&1 >/dev/null | head -n 2 | tr '\n' ' ')"
        P "     launch_art : NO ANSWER from asb_zygisk_aot.sh status (shell: $(sh -c 'echo ${KSH_VERSION:-unknown}' 2>/dev/null)) ${_za_err:-no error text}"
      fi
      P "     launch_art : enabled=$(_za_kv enabled) charging=$(_za_kv charging) compiling=$(_za_kv running) launches_recorded=$(_za_kv launches) apps=$(printf '%s\n' "$_za_out" | grep -c '^app|') excluded=$(printf '%s\n' "$_za_out" | grep -c '^exclude|')"
      printf '%s\n' "$_za_out" | awk -F'|' '$1 == "app" {
          printf "       %s: started in front %s times lately, ART %s (%s), last result %s", $2, $3, $4, $5, $7
          if ($10 > 0) printf ", cold start median %s ms over %s", $11, $10; else printf ", no cold start recorded"
          if ($8 > 0) printf "; before compile %s ms over %s, after %s ms over %s", ($13 > 0 ? $13 : "-"), $12, ($15 > 0 ? $15 : "-"), $14
          printf "\n"
        }
        $1 == "exclude" { printf "       excluded by the owner: %s (never compiled by ASB)\n", $2 }
        $1 == "event" && ($4 == "reset" || $4 == "reset_failed") { split($5, rs, ">")
          if ($4 == "reset" && rs[1] == rs[2] && rs[1] != "unknown") printf "       compile state reset for %s: was already %s, nothing to undo\n", $3, rs[1]
          else printf "       compile state reset for %s: %s%s\n", $3, $5, ($4 == "reset_failed" ? " (Android refused the reset)" : "") }' | while IFS= read -r _za_l; do P "$_za_l"; done
    fi
    if [ -f "$MODDIR/runtime/asb_zygisk_park.sh" ]; then
      _zk_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_park.sh" status 2>/dev/null)"
      P "     libraries  : $(printf '%s\n' "$_zk_out" | sed -n 's/^asb_libraries=//p' | head -1) provider=$(printf '%s\n' "$_zk_out" | sed -n 's/^provider=//p' | head -1) seen_before=$(printf '%s\n' "$_zk_out" | sed -n 's/^provider_seen=//p' | head -1)"
      # V66 test31: the shared registry's kind/family and the fail-safe parking decision.
      P "     registry   : kind=$(printf '%s\n' "$_zk_out" | sed -n 's/^provider_kind=//p' | head -1) family=$(printf '%s\n' "$_zk_out" | sed -n 's/^provider_family=//p' | head -1) parking=$(printf '%s\n' "$_zk_out" | sed -n 's/^parking_decision=//p' | head -1) ($(printf '%s\n' "$_zk_out" | sed -n 's/^parking_reason=//p' | head -1)) runtime=not_runtime-discoverable"
    fi
    if [ -f "$MODDIR/runtime/asb_zygisk_link.sh" ]; then
      _zl_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_link.sh" status 2>/dev/null)"
      _zl_kv() { printf '%s\n' "$_zl_out" | sed -n "s/^$1=//p" | head -1; }
      P "     link_class : file=$(_zl_kv classes) slow=$(_zl_kv classes_slow) fast=$(_zl_kv classes_fast) companion_reads_classes=$(_zl_kv comp_supported) companion_loaded=$(_zl_kv comp_classes_loaded) requests_long=$(_zl_kv comp_long) requests_short=$(_zl_kv comp_short) fallback_plain=$(_zl_kv comp_fallback)"
      P "     link_gov   : launches_accepted=$(_zl_kv gov_launch) long=$(_zl_kv gov_long) short=$(_zl_kv gov_short) long_windows=$(_zl_kv gov_cold_long) tap_lifts_ended_early=$(_zl_kv gov_trims)"
      P "     link_hooks : lsposed=$(_zl_kv lsposed) modules_on=$(_zl_kv lsposed_modules) hooked_apps=$(_zl_kv lsposed_apps) framework_modules=$(_zl_kv lsposed_system) systemui_modules=$(_zl_kv lsposed_sysui) unmount_flagged_starts=$(_zl_kv denylist_spawns)"
      printf '%s\n' "$_zl_out" | awk -F'|' '
          $1 == "zmod" { z = z (z ? ", " : "") $4 ($3 == 1 ? "" : " (off)") }
          $1 == "cmp" { printf "       cold start median: apps with LSPosed modules %s ms (%s apps), without %s ms (%s apps) - different apps, not the hooks alone\n", $2, $3, $4, $5 }
          $1 == "app" && n < 12 {
            n++
            printf "       %s: class %s", $2, $3
            if ($4 != $3 && $5 != "excluded") printf " (next pass: %s)", $4
            if ($5 == "measured") printf ", cold start median %s ms over %s", $7, $6; else if ($5 == "hooks") printf ", %s of 3 cold starts measured", $6
            if ($5 == "excluded") printf ", protected system app (never classed)"
            if ($8 > 0) printf ", LSPosed modules %s: %s", $8, $9
            if ($10 > 0) printf ", started in front %s times", $10
            if ($11 >= 0) printf ", background starts %s", $11
            if ($12 != "-") printf ", guard %s", $12
            if ($13 != "-") printf ", ART %s", $13
            if ($14 != "-") printf ", protected (%s)", $14
            if ($15 == 1) printf ", is an LSPosed module (guard never restricts it)"
            printf "\n"
          }
          END { printf "       other Zygisk modules: %s\n", (z ? z : "none") }' | while IFS= read -r _zl_l; do P "$_zl_l"; done
    fi
    NOTE "   The verdict is evidence-bounded: it does not claim total Zygisk control, a cap change, performance improvement or energy saving. RSS includes the observed apps themselves."
    _asb_ldiag_field() {
      printf '%s\n' "$_asb_observer_diag" | awk -F '\t' -v k="$1" '$1 == "lsposed_hooks" && $2 == k { print $3; found=1; exit } END { if (!found) print "unknown" }'
    }
    if [ "$(_asb_ldiag_field present)" = 1 ]; then
      _ld_n="$(_asb_ldiag_field findings)"
      case "$_ld_n" in
        ''|*[!0-9]*) _ld_v='UNKNOWN - the hook evidence could not be read' ;;
        0) _ld_v='NO FINDING - no hooked app crosses the crash, module-error, log-spam or restart-loop threshold' ;;
        *) _ld_v="$_ld_n FINDING(S) TO CHECK - $(_asb_ldiag_field findings_detail)" ;;
      esac
      P "  LSPOSED HOOKS <-> STABILITY / BATTERY (correlation, not attribution)"
      P "     verdict    : $_ld_v"
      P "     inventory  : database=$(_asb_ldiag_field database) enabled_modules=$(_asb_ldiag_field modules_enabled) hooked_apps=$(_asb_ldiag_field hooked_apps)"
      P "     scope      : $(_asb_ldiag_field modules)"
      P "     system     : $(_asb_ldiag_field system_scope)"
      P "     stacked    : $(_asb_ldiag_field multi_hooked)"
      P "     logs       : window_min=$(_asb_ldiag_field log_window_min) rate_kb_h=$(_asb_ldiag_field log_rate_kb_h) top=$(_asb_ldiag_field log_top)"
      P "     problems   : crash_anr=$(_asb_ldiag_field crash_hooked) module_errors=$(_asb_ldiag_field error_modules)"
      P "     cost       : cpu=$(_asb_ldiag_field cpu_hooked_top) screen_off_starts=$(_asb_ldiag_field churn_hooked_top)"
      NOTE "   LSPosed exposes no per-hook call count or energy. Confirm a finding by disabling one module for that one app and comparing."
      if [ -f "$MODDIR/runtime/asb_lsposed_lite.sh" ]; then
        _ll_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lsposed_lite.sh" status 2>/dev/null)"
        _ll_kv() { printf '%s\n' "$_ll_out" | sed -n "s/^$1=//p" | head -1; }
        # OP15 test58: changes #1, #2 and #5 read "(active)" right under "came back" for the
        # same scopes - the journal entry stays active (undo still knows it), but the removal
        # is no longer in effect. A returned scope is said as such and not counted as active.
        _ll_cnt="$(printf '%s\n' "$_ll_out" | awk -F'|' '
            $1 == "jback" && $2 ~ /^[0-9]+$/ { b[$2] = 1; next }
            $1 == "back" && $4 ~ /^[0-9]+$/ { b[$4] = 1; next }
            $1 == "j" && $10 == "active" { a[$2] = 1 }
            END { n = 0; r = 0; for (i in a) { if (i in b) r++; else n++ } printf "%d %d", n, r }')"
        P "     lighter    : auto=$(_ll_kv auto) pending_reboot=$(_ll_kv pending_reboot) evidence_age_s=$(_ll_kv evidence_age) usage=$(_ll_kv usage) ledger=$(_ll_kv ledger) changes_active=${_ll_cnt% *} changes_came_back=${_ll_cnt#* }"
        printf '%s\n' "$_ll_out" | awk -F'|' '
            $1 == "jback" && $2 ~ /^[0-9]+$/ { b[$2] = 1 }
            $1 == "back" && $4 ~ /^[0-9]+$/ { b[$4] = 1 }
            { L[++nl] = $0 }
            END {
              for (k = 1; k <= nl; k++) {
                split(L[k], f, "|")
                if (f[1] == "mod") printf "       module %s: %s, %s scope(s), reach %s, verdict %s (%s), background starts/day %s, unused scopes %s, hook crashes %s\n", f[2], (f[3] == 1 ? "on" : "off"), f[4], f[5], f[6], f[7], (f[8] < 0 ? "unknown" : f[8]), f[9], f[10]
                else if (f[1] == "cand") printf "       lighten %s in %s: %s (background starts/day %s, days unused %s, crashes %s, automatic %s)\n", f[2], f[3], f[5], (f[6] < 0 ? "unknown" : f[6]), (f[7] == 9999 ? "never" : f[7]), f[8], (f[9] == 1 ? "yes" : "no")
                else if (f[1] == "back") printf "       came back: %s in %s after change #%s removed it - not removed automatically again\n", f[2], f[3], f[4]
                else if (f[1] == "j") {
                  st = f[10]
                  if (st == "active" && (f[2] in b)) st = "scope came back - not in effect now; the journal keeps it for undo"
                  printf "       change #%s %s by %s: %s %s %s (%s)\n", f[2], f[3], f[4], f[5], f[6], f[7], st
                }
                else if (f[1] == "ab" && f[2] ~ /^(module|phase|result|a_off|b_off|a_on|b_on|a_cpu|b_cpu|reason|profile_changed)$/) ab = ab (ab ? " " : "") f[2] "=" f[3]
              }
              if (ab) printf "       A/B: %s\n", ab
            }' | head -n 40 | while IFS= read -r _ll_l; do P "$_ll_l"; done
      fi
    else
      P "  LSPOSED HOOKS: not installed"
    fi
    P "  RAW PRESSURE + OBSERVER EVIDENCE (exact values for support)"
    printf '%s\n' "$_asb_observer_diag" | while IFS='	' read -r _od_sec _od_key _od_value; do
      P "     [$_od_sec] $_od_key = $_od_value"
    done
  else
    P "     unknown: the read-only collector returned no pressure/observer records"
  fi
else
  P "     not exposed: tools/asb_device_info.sh is unavailable"
fi
P "     Pressure is a snapshot heuristic, not health or a savings estimate; observer hints are observer-only."
P ""
P "  A. WHAT YOU CHOSE  (WebUI settings that differ from the shipped default)"
_ux_tot="$(printf '%s\n' "$_ux_rows" | awk -F'|' '$1 == "T" { print $2; exit }')"
_ux_n="$(printf '%s\n' "$_ux_rows" | grep -c '^A|')"
if [ ! -r "$_ux_ship" ] || [ ! -r "$CONF" ]; then
  P "     shipped defaults or your config not readable - cannot compare"
elif [ "${_ux_n:-0}" -eq 0 ]; then
  P "     nothing - every setting is at its shipped default"
else
  printf '%s\n' "$_ux_rows" | awk -F'|' '$1 == "A" {
      if ($3 != g) { printf "     %s\n", $3; g = $3 }
      printf "       %-30s %s -> %s%s   [%s]\n", $4, $6, $7, ($8 == 1 ? "  (waits for a reboot)" : ""), $5
    }' | while IFS= read -r _ux_l; do P "$_ux_l"; done
  P "     ${_ux_n} of ${_ux_tot:-?} WebUI settings changed; the rest are at the default."
fi
P "     A tweak left at its default is simply not in use. It is not checked below and it is"
P "     not an install error - it works the moment you turn it on."
P ""
P "  B. WHAT IS REALLY IN EFFECT ON THE DEVICE  (every live check above, one line each)"
if [ -n "$CHK_LIST" ]; then
  printf '%s' "$CHK_LIST" | awk -F'	' 'BEGIN { OFS = "	" } { sub(/^ +/, "", $2) } NF && !seen[$1 FS $2 FS $4]++ { print $1, $2, $3, $4 }' | while IFS='	' read -r _cs _cl _ce _ca; do
    [ -n "$_cs" ] || continue
    [ "${#_ca}" -gt 48 ] && _ca="$(printf '%s' "$_ca" | cut -c1-45)..."
    P "     [$_cs] $_cl  ->  ${_ca:-<none>}"
  done
else
  P "     no live checks ran"
fi
[ "$OFFN" -gt 0 ] && P "     not checked, the setting is off or on auto: $OFF_LIST"
_ux_led="${ASB_CONFIG_STATE:-/data/adb/asb}/apply_ledger"
_ux_refused=0
if [ -s "$_ux_led" ]; then
  # fix221: a settings key this ROM does not have (ColorOS 16 refuses to create unknown
  # keys; the ledger marks them "unsupported" since fix221) is listed apart from real
  # refusals - "the ROM blocks this write" sent people chasing a permission problem that
  # is not there. The summary names the count only when there is one, so a device with
  # no absent keys prints exactly the line it always did.
  _ux_ls="$(awk -F'|' "$_dns_awk"' $2 != "reconcile" { k = $2 "/" $3; last[k] = $7; req[k] = $4; now[k] = $6; why[k] = $8 }
    END { for (k in last) { c[last[k]]++;
            if (last[k] == "not_writable" || last[k] == "readback_mismatch") printf "X|%s|%s|%s|%s\n", k, dnsk(k, req[k]), dnsk(k, now[k]), (why[k] ~ /not retried/ ? "skip" : "");
            else if (last[k] == "unsupported" && k ~ /^settings\//) { u++; printf "U|%s|%s\n", k, dnsk(k, req[k]) } }
          printf "C|%d|%d|%d|%d\n", c["applied"], c["already_set"], c["not_writable"] + c["readback_mismatch"], u }' "$_ux_led" 2>/dev/null)"
  _ux_c="$(printf '%s\n' "$_ux_ls" | grep '^C|')"
  _ux_refused="$(printf '%s' "$_ux_c" | cut -d'|' -f4)"
  case "$_ux_refused" in ''|*[!0-9]*) _ux_refused=0 ;; esac
  _ux_na="$(printf '%s' "$_ux_c" | cut -d'|' -f5)"
  P "     system settings ASB writes (by key, last result): applied $(printf '%s' "$_ux_c" | cut -d'|' -f2) · already set $(printf '%s' "$_ux_c" | cut -d'|' -f3) · refused by Android $(printf '%s' "$_ux_c" | cut -d'|' -f4)$(case "${_ux_na:-0}" in ''|*[!0-9]*|0) ;; *) printf ' · not on this ROM %s' "$_ux_na" ;; esac)"
  printf '%s\n' "$_ux_ls" | grep '^X|' | sort | head -10 | while IFS='|' read -r _x _xk _xr _xn _xs; do
    if [ "$_xs" = skip ]; then
      P "       refused, not in effect: $_xk (wanted ${_xr:-?}) - refused on an earlier boot of this ROM build, not asked again until an OTA or a reinstall"
    else
      P "       refused, not in effect: $_xk (wanted ${_xr:-?}, device keeps ${_xn:-?}) - the ROM blocks this write"
    fi
  done
  printf '%s\n' "$_ux_ls" | grep '^U|' | sort | head -5 | while IFS='|' read -r _u _uk _ur; do
    P "       not on this ROM: $_uk (wanted ${_ur:-?}) - this ROM has no such setting; nothing is wrong"
  done
fi
_ux_pn="$(printf '%s\n' "$_ux_rows" | grep -c '^P|')"
if [ ! -r "$_ux_boot" ]; then
  P "     waiting for a reboot: unknown (no copy of the config from this boot)"
elif [ "${_ux_pn:-0}" -eq 0 ]; then
  P "     waiting for a reboot: nothing - every boot-time setting is the one this boot used"
else
  P "     waiting for a reboot (changed after this boot, read only at boot):"
  printf '%s\n' "$_ux_rows" | grep '^P|' | while IFS='|' read -r _x _pn _pk _pb _pc; do
    P "       $_pn: $_pb -> $_pc   [$_pk]"
  done
fi
P ""
P "  C. VERDICT"
[ "${ZYF:-0}" -gt 0 ] && P "     ZYGISK_FAIL=$ZYF - overall health is NOT PASS even when FAIL=0: $ZYF_LIST (Zygisk section above)."
[ "${ZYU:-0}" -gt 0 ] && P "     ZYGISK_UNPROVEN=$ZYU - one Zygisk provider beside a staged payload whose coexistence is not proven: not a PASS; nothing was moved (Zygisk section above)."
[ "${ZYD:-0}" -gt 0 ] && P "     ZYGISK_DEGRADED=$ZYD - the companion accepted events but refused at least as many (Zygisk section above)."
if [ "$FAIL" -eq 0 ] && [ "$HELDN" -gt 0 ]; then
  P "     FAIL=0 · HELD=$HELDN - no install failure, but $HELD_LIST is kept off on purpose by an ASB safety guard (details above); it stays off until the guard's cause is investigated."
  [ "$_ux_refused" -gt 0 ] && P "     REFUSED=$_ux_refused - Android also kept $_ux_refused requested system setting(s) unchanged (listed above)."
elif [ "$FAIL" -eq 0 ]; then
  if [ "$_ux_refused" -gt 0 ]; then
    P "     FAIL=0 · REFUSED=$_ux_refused - every live check passed, but $_ux_refused Android system setting(s) are not in effect (listed above)."
  elif [ "${ZYF:-0}" -gt 0 ]; then
    P "     FAIL=0 for settings readbacks only - overall health is NOT PASS: ZYGISK_FAIL=$ZYF (above)."
  elif [ -n "$NIE_LIST" ]; then
    P "     FAIL=0 - every live check passed, but these settings are not in effect: $NIE_LIST (details above)."
    NIE_LIST=""
  else
    P "     FAIL=0 - everything this report can check for your settings is in effect."
  fi
else
  P "     FAIL=$FAIL - these did not take effect (details in the sections above):"
  printf '%s' "$CHK_LIST" | while IFS='	' read -r _cs _cl _ce _ca; do
    [ "$_cs" = FAIL ] || continue
    P "       $_cl: want $_ce, live ${_ca:-<none>}"
  done
  [ "$_ux_refused" -gt 0 ] && P "     REFUSED=$_ux_refused - Android also kept $_ux_refused requested system setting(s) unchanged (listed above)."
  [ "$HELDN" -gt 0 ] && P "     HELD=$HELDN - $HELD_LIST is also kept off on purpose by an ASB safety guard (details above)."
fi
[ -n "$NIE_LIST" ] && P "     NOT IN EFFECT: $NIE_LIST (details above)."
P "     Why another phone shows a different PASS count: every PASS is one check of a tweak that"
P "     is ON on that phone. More tweaks on means more checks, fewer tweaks on means fewer -"
P "     11 PASS and 30 PASS with FAIL=0 are both healthy installs. Read FAIL, not PASS."
P ""
# HELD is appended only when present, so every report without a held guard keeps the line
# it always had (log intake and older readers parse "PASS=n FAIL=n").
P "  PASS=$PASS   FAIL=$FAIL   N/A=$NA   OFF=$OFFN   info=$INFO$([ "$HELDN" -gt 0 ] && printf '   HELD=%s' "$HELDN")$([ "$WARNN" -gt 0 ] && printf '   WARN=%s' "$WARNN")$([ "$DEGN" -gt 0 ] && printf '   DEGRADED=%s' "$DEGN")$([ "${ZYF:-0}" -gt 0 ] && printf '   ZYGISK_FAIL=%s' "$ZYF")$([ "${ZYD:-0}" -gt 0 ] && printf '   ZYGISK_DEGRADED=%s' "$ZYD")$([ "${ZYU:-0}" -gt 0 ] && printf '   ZYGISK_UNPROVEN=%s' "$ZYU")"
[ "$DEGN" -gt 0 ] && P "  DEGRADED = checks that held only in part (not counted as PASS or FAIL): $DEG_LIST"
[ "$HELDN" -gt 0 ] && P "  HELD = checks kept off on purpose by an ASB safety guard: $HELD_LIST (excluded from pass_ratio)"
[ "$OFFN" -gt 0 ] && P "  OFF = checks not run because the setting is off/auto here: $OFF_LIST"
# Normalized score so devices are comparable. Raw PASS counts mislead (a device
# with more applicable checks, e.g. bt_absvol=on + aggressive toggles, racks up
# more PASS without being "better optimized"). pass_ratio = PASS / applicable.
_applicable=$((PASS + FAIL))
if [ "$_applicable" -gt 0 ]; then
  _ratio=$(( PASS * 100 / _applicable ))
  P "  applicable=$_applicable   pass_ratio=${_ratio}%   (PASS/(PASS+FAIL); N/A & info excluded)"
  P "  >>> Compare devices by pass_ratio, NOT raw PASS — a higher PASS count"
  P "      usually just means more checks applied on that model."
fi
P ""
P "  How to read this:"
P "   - PASS  = ASB's change is live in the system."
P "   - FAIL  = a file exists but the value isn't what ASB intended"
P "             (or the camera reads a partition ASB can't overlay, e.g."
P "              /odm on OP12 — see notes by each item)."
P "   - N/A   = that file/feature doesn't exist on this model (often"
P "             expected: conf_tuning/qape are absent on OP12/Gen3)."
P "   - (i)   = informational (toggle states, live props, link info).
   - OFF   = not checked because your setting turns that feature off (or
             leaves it on auto). Two phones with different settings will
             show different PASS counts - compare pass_ratio, not PASS.
   - HELD  = your setting is on, but an ASB safety guard keeps it off on
             purpose (shown only when a guard holds; see its section)."
_sec_mark
if [ -n "${_SEC_T:-}" ]; then
  P ""
  P "  collection time: $((_MS / 1000)).$(( (_MS % 1000) / 100 )) s total; slowest sections:"
  printf '%s' "$_SEC_T" | sort -rn | head -n 6 | while read -r _st_ms _st_n; do
    P "    $((_st_ms / 1000)).$(( (_st_ms % 1000) / 100 )) s  $_st_n"
  done
  if [ -s "${_s3tf:-}" ]; then
    P "  slowest helpers of section 8b2:"
    sort -rn "$_s3tf" 2>/dev/null | head -n 3 | while read -r _st_ms _st_n; do
      P "    $((_st_ms / 1000)).$(( (_st_ms % 1000) / 100 )) s  $_st_n"
    done
  fi
  rm -f "${_s3tf:-}" 2>/dev/null
  # One model needs two to three times as long for nearly every section: which cores the report
  # was allowed to use tells a report held on the small cores from slow commands.
  _st_set=""; { read -r _st_set < "/proc/$$/cpuset"; } 2>/dev/null
  _st_on=""; { read -r _st_on < /sys/devices/system/cpu/online; } 2>/dev/null
  P "  this report ran on: cpuset=${_st_set:-unknown} allowed_cpus=$(sed -n 's/^Cpus_allowed_list:[[:space:]]*//p' "/proc/$$/status" 2>/dev/null) online_cpus=${_st_on:-unknown}"
fi
P ""
P "  Report saved to:"
[ -n "$OUT1" ] && P "    $OUT1"
[ -n "$OUT2" ] && P "    $OUT2"
[ -n "$OUT1$OUT2" ] || P "    (not to a file: this run wrote to its caller's output only)"
P "################################################################"

# A diagnostic verdict belongs to the report (PASS/FAIL above), not to the process exit.
# Historically P() inherited a failed optional-side-copy test as the script's final status:
# the wrapper then showed a red error although the timestamped report existed. Collection
# reaching this line is complete; unexpected launcher/collector failures still propagate.
exit 0
