#!/system/bin/sh
set -u

MODID="AutoSystemBoost"
resolve_moddir() {
  for d in \
    "/data/adb/modules/$MODID" \
    "/data/adb/modules_update/$MODID" \
    "/data/adb/ksu/modules/$MODID" \
    "/data/adb/ksu/modules_update/$MODID" \
    "/data/adb/ap/modules/$MODID"; do
    [ -f "$d/module.prop" ] || continue
    grep -qx "id=$MODID" "$d/module.prop" 2>/dev/null && { printf '%s' "$d"; return 0; }
  done
  return 1
}

MODDIR="${ASB_DEBUG_SUPPORT_MODDIR:-$(resolve_moddir 2>/dev/null || true)}"
[ -n "$MODDIR" ] || { echo 'error=module_not_found'; exit 2; }
STATE_DIR="${ASB_DEBUG_SUPPORT_STATE_DIR:-/data/adb/asb/logkit}"
# A directory is an atomic lock on Android filesystems. Unlike a PID file, it cannot be
# observed as a simultaneously absent/empty guard, and it carries the recorder's own PID.
LOCKDIR="$STATE_DIR/full_day_webui.lock"
BOOTIDFILE="$LOCKDIR/boot_id"

# Identity of the current boot session.
#
# A PID only means something within the boot that produced it. This lock lives in
# /data/adb/asb/logkit, which survives a reboot, so after a restart the recorded PID is
# just a number - and the kernel hands out low PIDs again from scratch. Roughly half the
# time that number now belongs to somebody else's process, kill -0 succeeds, and the lock
# is judged live forever. That is the "log capture works every other reboot" report: it
# depends purely on whether the stale PID landed on a live one.
#
# boot_id changes on every boot and is readable without root on every Android kernel.
# Where it is absent, the boot instant derived from uptime is close enough - it moves by
# whole reboots, which is the only resolution this needs.
current_boot_id() {
  _cb="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d ' \r\n')"
  if [ -n "$_cb" ]; then printf '%s' "$_cb"; return 0; fi
  _up="$(cut -d. -f1 /proc/uptime 2>/dev/null | tr -dc '0-9')"
  _now="$(date +%s 2>/dev/null || echo 0)"
  case "$_up" in ''|*[!0-9]*) _up=0 ;; esac
  # Round to the nearest minute: the fallback drifts, and a drifting boot id silently
  # invalidates live locks.
  #
  # date and /proc/uptime are sampled a moment apart and each rounds down, so two calls
  # seconds apart can differ by one - and lock_known_dead reads "different boot id" as
  # "lock is from a previous boot, release it". Two concurrent starts then both reclaim the
  # lock and both record, which is the concurrency contract failing at a random round.
  #
  # Only devices without /proc/sys/kernel/random/boot_id reach this line; on those, a minute
  # of granularity is still far finer than the thing it identifies.
  printf 'boot-%s' "$(( (_now - _up) / 60 ))"
}
PIDFILE="$LOCKDIR/pid"
LAUNCHERFILE="$LOCKDIR/launcher"
TOKENFILE="$LOCKDIR/token"
# Recorder-owned output directory. It is published only after the recorder has created it;
# a missing published directory means the user intentionally removed this capture's results.
OUTPUTFILE="$LOCKDIR/output_dir"
# Kept only to avoid starting a second recorder when the module is upgraded while a capture
# started by the pre-lock-directory helper is still alive. New starts never create this file.
LEGACY_PIDFILE="$STATE_DIR/full_day_webui.pid"
RUNLOG="${ASB_DEBUG_SUPPORT_RUNLOG:-/data/local/tmp/asb_full_day.out}"
# Unified bounded evidence for a manually removed capture directory. This tells a future
# diagnostic exactly why the slot was or was not recovered without writing policy state.
RECOVERY_LOG="${ASB_DEBUG_SUPPORT_RECOVERY_LOG:-$STATE_DIR/full_day_webui.recovery.log}"
# Kept injectable for the host contract only; production always reads Android's /proc.
PROC_ROOT="${ASB_DEBUG_SUPPORT_PROC_ROOT:-/proc}"
RESUMEFILE="$STATE_DIR/full_day_resume"
STOPFILE="$STATE_DIR/full_day_stopping"
DIAG_OUTDIR="${ASB_DEBUG_SUPPORT_DIAG_OUTDIR:-/sdcard/ASB/logs}"
# A WebView bridge waits for stdout to close. Long actions therefore need a deliberately
# detached launcher and a tiny status file: otherwise the browser cannot paint feedback
# until asbdiag has already finished. This state never touches policy.
DIAG_LOCKDIR="$STATE_DIR/asbdiag_webui.lock"
DIAG_BOOTIDFILE="$DIAG_LOCKDIR/boot_id"
DIAG_PIDFILE="$DIAG_LOCKDIR/pid"
DIAG_TOKENFILE="$DIAG_LOCKDIR/token"
DIAG_STATUSFILE="$STATE_DIR/asbdiag_webui.status"
# asbsplash1: the WebUI counts down to the end of an asbdiag run from this phone's own past
# runs. Each finished run leaves one line "seconds sections" here, newest last, at most five.
DIAG_HISTFILE="$STATE_DIR/asbdiag_webui.durations"
DIAG_STARTEDFILE="$DIAG_LOCKDIR/started"
DIAG_REPORTTMPFILE="$DIAG_LOCKDIR/report_tmp"
# Before the first run on a phone. The owner's OnePlus 15 report took 39 s.
DIAG_EST_DEFAULT=40
# asbdiag's SEC() prints this rule above and below every section title.
DIAG_SEC_RULE='================================================================'

pid_from_file() {
  _pf="${1:-}"
  [ -r "$_pf" ] || return 1
  _pf_pid="$(tr -dc '0-9' < "$_pf" 2>/dev/null)"
  [ -n "$_pf_pid" ] || return 1
  printf '%s' "$_pf_pid"
}

pid_is_live() {
  _pl_pid="${1:-}"
  [ -n "$_pl_pid" ] || return 1
  kill -0 "$_pl_pid" 2>/dev/null || return 1
  # A killed child stays visible as a zombie until its parent reaps it, and kill -0
  # succeeds on a zombie - so "did it die?" answered no for a process that is already gone.
  # That is the "skip=still_live" line in the recovery log after a successful
  # cancel=output_removed: the slot was never reclaimed because the corpse still answered.
  #
  # /proc state Z is the difference between "running" and "finished but not collected".
  # Falls through to the kill -0 answer where /proc is unavailable.
  if [ -r "/proc/$_pl_pid/stat" ]; then
    case "$(cat "/proc/$_pl_pid/stat" 2>/dev/null)" in
      *') Z '*|*') X '*|*') x '*) return 1 ;;
    esac
  fi
  return 0
}

prop_get() {
  if [ -n "${ASB_DEBUG_SUPPORT_PROPS:-}" ]; then
    sed -n "s/^$1=//p" "$ASB_DEBUG_SUPPORT_PROPS" 2>/dev/null | head -n 1
  else
    getprop "$1" 2>/dev/null
  fi
}

resume_dir() {
  [ -r "$RESUMEFILE" ] || return 1
  _rsd="$(sed -n 's/^dir=//p' "$RESUMEFILE" 2>/dev/null | head -n 1 | tr -d '\r')"
  case "$_rsd" in */asb_log_full_day_*) printf '%s' "$_rsd"; return 0 ;; esac
  return 1
}

resume_pending() {
  _rpd="$(resume_dir 2>/dev/null)" || return 1
  _rpb="$(sed -n 's/^boot=//p' "$RESUMEFILE" 2>/dev/null | head -n 1 | tr -d ' \r')"
  [ -n "$_rpb" ] && [ "$_rpb" != "$(current_boot_id)" ] || return 1
  printf '%s' "$_rpd"
}

revive_pending() {
  _vpd="$(resume_dir 2>/dev/null)" || return 1
  _vpb="$(sed -n 's/^boot=//p' "$RESUMEFILE" 2>/dev/null | head -n 1 | tr -d ' \r')"
  [ -n "$_vpb" ] && [ "$_vpb" = "$(current_boot_id)" ] && [ -d "$_vpd" ] || return 1
  printf '%s' "$_vpd"
}

full_day_idle_status() {
  _fis="$(resume_pending 2>/dev/null || true)"
  if [ -n "$_fis" ]; then
    echo 'status=resuming'
    echo "output=$_fis"
  elif _fis="$(revive_pending 2>/dev/null)"; then
    echo 'status=resuming'
    echo 'reason=restart'
    echo "output=$_fis"
  else
    echo 'status=idle'
  fi
}

full_day_recovery_note() {
  # Keep this log tiny: it exists for the explicit "I deleted the output directory" recovery
  # path only. Never let diagnostics make a capture start fail.
  _fdrn_msg="${1:-unknown}"
  mkdir -p "$STATE_DIR" 2>/dev/null || true
  _fdrn_tmp="${RECOVERY_LOG}.tmp.$$"
  {
    [ -r "$RECOVERY_LOG" ] && tail -n 79 "$RECOVERY_LOG" 2>/dev/null || true
    printf '%s full-day-recovery %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo now)" "$_fdrn_msg"
  } > "$_fdrn_tmp" 2>/dev/null && mv -f "$_fdrn_tmp" "$RECOVERY_LOG" 2>/dev/null || rm -f "$_fdrn_tmp" 2>/dev/null || true
}

lock_live_pid() {
  # The launcher PID covers the tiny interval before the recorder publishes its own PID.
  # Once published, both usually name the same `sh asb_log_full_day.sh` process.
  for _lp_file in "$PIDFILE" "$LAUNCHERFILE"; do
    _lp_pid="$(pid_from_file "$_lp_file" 2>/dev/null || true)"
    if [ -n "$_lp_pid" ] && full_day_pid_owns_lock "$_lp_pid"; then
      printf '%s' "$_lp_pid"
      return 0
    fi
  done
  return 1
}

legacy_live_pid() {
  _legacy_pid="$(pid_from_file "$LEGACY_PIDFILE" 2>/dev/null || true)"
  if [ -n "$_legacy_pid" ] && pid_is_live "$_legacy_pid"; then
    printf '%s' "$_legacy_pid"
    return 0
  fi
  return 1
}

lock_wait_live_pid() {
  # A concurrent request can arrive after mkdir but before the winner publishes launcher/pid.
  # Give that bounded handoff three 100ms attempts; never remove the directory on timeout.
  _lwp_try=0
  while [ "$_lwp_try" -lt 3 ]; do
    _lwp_pid="$(lock_live_pid 2>/dev/null || true)"
    if [ -n "$_lwp_pid" ]; then
      printf '%s' "$_lwp_pid"
      return 0
    fi
    sleep 0.1
    _lwp_try=$(( _lwp_try + 1 ))
  done
  return 1
}

full_day_output_path() {
  [ -r "$OUTPUTFILE" ] || return 1
  _fdo_path="$(tr -d '\r\n' < "$OUTPUTFILE" 2>/dev/null)"
  [ -n "$_fdo_path" ] || return 1
  printf '%s' "$_fdo_path"
}

full_day_output_missing() {
  _fdom_path="$(full_day_output_path 2>/dev/null || true)"
  [ -n "$_fdom_path" ] && [ ! -d "$_fdom_path" ]
}

# Seconds awake since boot, see lk_awake_read in tools/logkit/asb_log_full_day.sh. Sets _aw_s.
full_day_awake_read() {
  _aw_s=; _aw_n=0
  while [ "$_aw_n" -lt 6 ] && read -r _aw_a _aw_b _aw_v _aw_r; do
    _aw_n=$(( _aw_n + 1 ))
    [ "$_aw_a $_aw_b" = "now at" ] || continue
    case "$_aw_v" in ''|*[!0-9]*) ;; *) _aw_s="${_aw_v%?????????}"; [ "$_aw_s" != "$_aw_v" ] || _aw_s= ;; esac
    break
  done 2>/dev/null < "${ASB_DEBUG_SUPPORT_TIMER_FILE:-/proc/timer_list}" || :
}

# Additional status fields, deliberately separate from status=running: the latter keeps the
# stop control available for a live process, while capture_state says whether samples advance.
full_day_progress_fields() {
  _fpf_pid="${1:-}"
  _fpf_out="$(full_day_output_path 2>/dev/null || true)"
  _fpf_hb="${_fpf_out:+$_fpf_out/recorder_heartbeat.env}"
  _fpf_state=unknown; _fpf_age=-1; _fpf_stage=unknown
  [ -n "$_fpf_pid" ] && [ -n "$_fpf_out" ] && [ -s "$_fpf_hb" ] || {
    # No heartbeat yet just after a start is not "progress unknown": the first sample is still
    # being taken (owner 12.12 read the unknown label as a fault). Only a recorder that has had
    # the stale window and still wrote nothing stays unknown.
    if [ -n "$_fpf_pid" ] && [ -f "$PIDFILE" ]; then
      _fpf_pm="$(stat -c %Y "$PIDFILE" 2>/dev/null)"; _fpf_wall="$(date +%s 2>/dev/null)"
      case "$_fpf_pm$_fpf_wall" in ''|*[!0-9]*) ;; *)
        [ $(( _fpf_wall - _fpf_pm )) -le "${ASB_DEBUG_SUPPORT_STALE_AFTER_S:-180}" ] && _fpf_state=starting ;;
      esac
    fi
    printf 'capture_state=%s\nheartbeat_age_s=%s\nstage=%s\n' "$_fpf_state" "$_fpf_age" "$_fpf_stage"; return 0;
  }
  _fpf_hpid="$(sed -n 's/^pid=//p' "$_fpf_hb" 2>/dev/null | head -n 1 | tr -d '\t\r\n')"
  _fpf_mono="$(sed -n 's/^mono=//p' "$_fpf_hb" 2>/dev/null | head -n 1 | tr -d '\t\r\n')"
  _fpf_boot="$(sed -n 's/^boot_id=//p' "$_fpf_hb" 2>/dev/null | head -n 1 | tr -d ' \r\n')"
  _fpf_poll="$(sed -n 's/^poll_s=//p' "$_fpf_hb" 2>/dev/null | head -n 1 | tr -d '\t\r\n')"
  case "$_fpf_hpid" in ''|*[!0-9]*) _fpf_hpid= ;; esac
  case "$_fpf_mono" in ''|*[!0-9]*) _fpf_mono= ;; esac
  _fpf_stage="$(sed -n 's/^stage=//p' "$_fpf_hb" 2>/dev/null | head -n 1 | tr -d '\t\r\n' | cut -c1-80)"
  _fpf_now="$(awk '{printf "%d", $1}' "${ASB_DEBUG_SUPPORT_UPTIME_FILE:-/proc/uptime}" 2>/dev/null || echo 0)"
  _fpf_lockboot="$(cat "$BOOTIDFILE" 2>/dev/null | tr -d ' \r\n')"
  case "$_fpf_now" in ''|*[!0-9]*) _fpf_now=0 ;; esac
  if [ "$_fpf_hpid" = "$_fpf_pid" ] && [ -n "$_fpf_mono" ] && [ "$_fpf_now" -ge "$_fpf_mono" ] && \
     { [ -z "$_fpf_lockboot" ] || [ -z "$_fpf_boot" ] || [ "$_fpf_boot" = "$_fpf_lockboot" ]; }; then
    _fpf_age=$(( _fpf_now - _fpf_mono ))
    # A phone in deep sleep stops the recorder's `sleep` too: that time is not a stall.
    _fpf_awake="$(sed -n 's/^awake=//p' "$_fpf_hb" 2>/dev/null | head -n 1 | tr -d '\t\r\n')"
    case "$_fpf_stage:$_fpf_awake" in sleep:|sleep:*[!0-9]*) ;; sleep:*)
      full_day_awake_read
      if [ -n "$_aw_s" ] && [ "$_aw_s" -ge "$_fpf_awake" ]; then _fpf_age=$(( _aw_s - _fpf_awake )); fi ;;
    esac
    _fpf_limit="${ASB_DEBUG_SUPPORT_STALE_AFTER_S:-180}"
    case "$_fpf_limit" in ''|*[!0-9]*|0) _fpf_limit=180 ;; esac
    case "$_fpf_poll" in ''|*[!0-9]*) _fpf_poll=0 ;; esac
    [ $(( _fpf_poll * 3 )) -le "$_fpf_limit" ] || _fpf_limit=$(( _fpf_poll * 3 ))
    if [ "$_fpf_age" -le "$_fpf_limit" ]; then _fpf_state=running; else _fpf_state=stale; fi
  fi
  [ -n "$_fpf_stage" ] || _fpf_stage=unknown
  printf 'capture_state=%s\nheartbeat_age_s=%s\nstage=%s\n' "$_fpf_state" "$_fpf_age" "$_fpf_stage"
}

full_day_pid_matches_recorder() {
  _fdpm_pid="${1:-}"
  [ -n "$_fdpm_pid" ] || return 1
  # Android toybox ps differs by release: `args` can be unsupported, `cmd` can be truncated,
  # and some builds expose only /proc/PID/cmdline. Read every available representation.
  _fdpm_cmd="$(ps -p "$_fdpm_pid" -o args= 2>/dev/null || ps -p "$_fdpm_pid" -o cmd= 2>/dev/null || true)"
  if [ -r "$PROC_ROOT/$_fdpm_pid/cmdline" ]; then
    _fdpm_proc="$(tr '\000' ' ' < "$PROC_ROOT/$_fdpm_pid/cmdline" 2>/dev/null || true)"
    [ -n "$_fdpm_proc" ] && _fdpm_cmd="$_fdpm_cmd $_fdpm_proc"
  fi
  # The exact path remains the strongest proof. The basename fallback is intentionally limited
  # to an already-live lock PID whose recorder-owned published output was explicitly deleted.
  # This avoids a permanent slot when toybox has shortened a legitimate command line while
  # still never killing a PID merely because it is stale or because an output path is absent.
  case "$_fdpm_cmd" in
    *"$MODDIR/tools/logkit/asb_log_full_day.sh"*) return 0 ;;
    *asb_log_full_day.sh*) return 0 ;;
  esac
  return 1
}

# Does this live PID still belong to the capture?
#
# kill -0 alone answered "something has this number". Within one boot Android hands PIDs out
# again, so a recorder that ended long ago left a lock whose number now belongs to an unrelated
# process: the lock looked alive, the output-missing recovery then (correctly) refused to kill a
# process that is not ours, and every tap answered "already running" until a reboot - although
# nothing was recording. A PID owns the lock only while it is our recorder, or the launching
# helper itself in the instant between fork and exec.
full_day_pid_owns_lock() {
  _fpol_pid="${1:-}"
  pid_is_live "$_fpol_pid" || return 1
  full_day_pid_matches_recorder "$_fpol_pid" && return 0
  _fpol_cmd=""
  [ -r "$PROC_ROOT/$_fpol_pid/cmdline" ] && _fpol_cmd="$(tr '\000' ' ' < "$PROC_ROOT/$_fpol_pid/cmdline" 2>/dev/null || true)"
  case "$_fpol_cmd" in *asb_debug_support.sh*|*asb_log_full_day.sh*|'') return 0 ;; esac
  return 1
}

# Every descendant of PID (children, grandchildren...), from /proc - the recorder runs its
# samplers as background subshells, and stopping only the parent left them writing.
pid_descendants() {
  _pd_root="${1:-}"; [ -n "$_pd_root" ] || return 0
  cat "$PROC_ROOT"/[0-9]*/stat 2>/dev/null | awk -v r="$_pd_root" '
    { l = $0; p = $1; sub(/^.*\) /, "", l); split(l, f, " "); if (p ~ /^[0-9]+$/ && f[2] ~ /^[0-9]+$/) pp[p] = f[2] }
    END {
      q[1] = r; n = 1; h = 1
      while (h <= n) { c = q[h++]; for (p in pp) if (pp[p] == c && !(p in got)) { got[p] = 1; q[++n] = p; printf " %s", p } }
    }'
}

# V67-test15 (fleet 15R): a recorder's kernel wakelock outlived it. asbdiag showed
# asb_logkit_<pid> held 7.3 h in one acquisition after its recorder had stopped writing rows,
# and a recorder KILLed inside a tick (stop=forced, cancel=output_removed) cannot release its
# own - the phone then could not suspend until the next reboot. The recorder's lock now expires
# by itself; this is the other half, for a kernel that takes no timeout and for locks left by an
# older build: every asb_logkit_<pid> and asb_logkit_<pid>_fin still held is released unless
# <pid> is a live logkit script. $2 names a recorder that has just been KILLed - it may still
# read as alive for a moment and is released all the same. One note in the recovery log.
WAKE_LOCK_NODE="${ASB_DEBUG_SUPPORT_WAKE_LOCK:-/sys/power/wake_lock}"
WAKE_UNLOCK_NODE="${ASB_DEBUG_SUPPORT_WAKE_UNLOCK:-/sys/power/wake_unlock}"
full_day_release_stale_locks() {   # why [pid just KILLed]
  [ -r "$WAKE_LOCK_NODE" ] && [ -w "$WAKE_UNLOCK_NODE" ] || return 0
  _rsl_why="${1:-start}"; _rsl_dead="${2:-}"; _rsl_done=""
  # The node is one line of names: the locks held now.
  _rsl_held=""; read -r _rsl_held 2>/dev/null < "$WAKE_LOCK_NODE" || :
  for _rsl_n in $_rsl_held; do
    case "$_rsl_n" in asb_logkit_[0-9]*) ;; *) continue ;; esac
    _rsl_p="${_rsl_n#asb_logkit_}"; _rsl_p="${_rsl_p%_fin}"
    case "$_rsl_p" in ''|*[!0-9]*) continue ;; esac
    if [ "$_rsl_p" != "$_rsl_dead" ] && pid_is_live "$_rsl_p"; then
      # Never a running capture's lock: the recorder, or one of the other logkit scripts,
      # which take the same name. A pid that is some other process by now does not count; one
      # whose command line cannot be read is left alone.
      _rsl_c="$(tr '\000' ' ' < "$PROC_ROOT/$_rsl_p/cmdline" 2>/dev/null || true)"
      case "$_rsl_c" in ''|*asb_log_*) continue ;; esac
    fi
    echo "$_rsl_n" > "$WAKE_UNLOCK_NODE" 2>/dev/null && _rsl_done="$_rsl_done,$_rsl_n"
  done
  [ -z "$_rsl_done" ] || full_day_recovery_note "wakelock_released=${_rsl_done#,} why=$_rsl_why"
  return 0
}

full_day_cancel_orphan() {
  # Deleting the published output directory is an explicit user cancellation of this capture.
  # Never kill an arbitrary reused PID: only a live command line that is our own recorder may
  # be terminated, and the atomic lock is removed only after that process is confirmed dead.
  _fdco_pid="${1:-}"
  _fdco_out="$(full_day_output_path 2>/dev/null || true)"
  if ! full_day_output_missing; then full_day_recovery_note "skip=output_present pid=${_fdco_pid:-none}"; return 1; fi
  if ! pid_is_live "$_fdco_pid"; then full_day_recovery_note "skip=pid_dead pid=${_fdco_pid:-none}"; return 1; fi
  if ! full_day_pid_matches_recorder "$_fdco_pid"; then full_day_recovery_note "skip=recorder_unverified pid=$_fdco_pid"; return 1; fi
  full_day_recovery_note "cancel=output_removed pid=$_fdco_pid"
  # The folder is gone, so there is nothing to finalize: TERM would make the recorder build
  # its report and archive into a directory that no longer exists, and outlive the short
  # wait below. Stop the recorder and every sampler it spawned at once.
  _fdco_kids="$(pid_descendants "$_fdco_pid")"
  # Children first and without a status check: a sampler's short-lived "sleep" may already be
  # gone, and kill with several PIDs fails if any one of them is - which read as "could not
  # stop the recorder" although it had. Only the recorder's own kill decides.
  [ -n "$_fdco_kids" ] && kill -KILL $_fdco_kids 2>/dev/null
  kill -KILL "$_fdco_pid" 2>/dev/null || { full_day_recovery_note "skip=kill_failed pid=$_fdco_pid"; return 1; }
  # Up to 3 s, then 2 s more after a second KILL (fix146): a loaded machine took longer than
  # the 1.7 s this allowed - a CI run read the recorder as alive, kept the lock and answered
  # "already running" to a cancellation that had in fact worked.
  _fdco_try=0
  while [ "$_fdco_try" -lt 30 ]; do
    pid_is_live "$_fdco_pid" || break
    sleep 0.1
    _fdco_try=$(( _fdco_try + 1 ))
  done
  if pid_is_live "$_fdco_pid"; then
    kill -KILL "$_fdco_pid" 2>/dev/null || return 1
    _fdco_try=0
    while [ "$_fdco_try" -lt 20 ]; do
      pid_is_live "$_fdco_pid" || break
      sleep 0.1
      _fdco_try=$(( _fdco_try + 1 ))
    done
  fi
  # A KILLed process can still read as alive while it is leaving D-state (the report
  # writer finishing its I/O on a loaded box): one more short grace, and the still_live
  # note carries the /proc state so the next flake explains itself instead of guessing.
  if pid_is_live "$_fdco_pid"; then
    _fdco_try=0
    while [ "$_fdco_try" -lt 30 ]; do
      pid_is_live "$_fdco_pid" || break
      sleep 0.1
      _fdco_try=$(( _fdco_try + 1 ))
    done
  fi
  # KILLed inside a tick, the recorder left its wakelock held.
  full_day_release_stale_locks cancel "$_fdco_pid"
  if pid_is_live "$_fdco_pid"; then
    _fdco_state="$(cat "/proc/$_fdco_pid/stat" 2>/dev/null)"
    _fdco_state="${_fdco_state##*) }"; _fdco_state="${_fdco_state%% *}"
    full_day_recovery_note "skip=still_live pid=$_fdco_pid state=${_fdco_state:-unknown}"; return 1
  fi
  rm -rf "$LOCKDIR" 2>/dev/null || true
  [ -n "$_fdco_out" ] && [ "$(resume_dir 2>/dev/null || true)" = "$_fdco_out" ] && rm -f "$RESUMEFILE" 2>/dev/null
  full_day_recovery_note "recovered=output_removed pid=$_fdco_pid"
  return 0
}

lock_known_dead() {
  # A lock can be released only after both recorded process identities are known to be dead.
  # A missing PID is deliberately NOT considered stale: fail closed rather than risk a second
  # recorder during startup or after an interrupted launch.
  [ -d "$LOCKDIR" ] || return 1

  # A lock from a previous boot is dead by definition, whatever its PIDs now point at.
  # Checked before the PID logic, because that logic cannot tell our old recorder from
  # an unrelated process that inherited the number.
  _lk_boot="$(cat "$BOOTIDFILE" 2>/dev/null | tr -d ' \r\n')"
  if [ -n "$_lk_boot" ] && [ "$_lk_boot" != "$(current_boot_id)" ]; then
    return 0
  fi
  # An older lock with no boot_id recorded cannot be attributed to this boot either.
  # Releasing it is safe: the recorder it belonged to cannot have survived a restart.
  # An unwritten boot id means "too early to tell", not "dead".
  #
  # The winner creates the lock directory and writes the boot id a moment later. In
  # that window this line declared the lock stale, so a second request reclaimed it
  # and both recorded - the concurrency contract failing at a random round, which is
  # exactly the shape of a race.
  #
  # Everywhere else this function fails closed on missing evidence; this was the one
  # place that failed open, and it undid the rest. A genuinely orphaned lock with no
  # boot id is still cleared by the PID checks below and by the output-missing path.
  [ -n "$_lk_boot" ] || return 1

  _lk_seen=0
  for _lk_file in "$PIDFILE" "$LAUNCHERFILE"; do
    _lk_pid="$(pid_from_file "$_lk_file" 2>/dev/null || true)"
    [ -n "$_lk_pid" ] || continue
    _lk_seen=1
    full_day_pid_owns_lock "$_lk_pid" && return 1
  done
  [ "$_lk_seen" = 1 ] || return 1
  return 0
}

stopping_since() {
  [ -n "${1:-}" ] && [ -r "$STOPFILE" ] || return 1
  [ "$(sed -n 's/^pid=//p' "$STOPFILE" 2>/dev/null | head -n 1 | tr -dc '0-9')" = "$1" ] || return 1
  _sst="$(sed -n 's/^at=//p' "$STOPFILE" 2>/dev/null | head -n 1 | tr -dc '0-9')"
  printf '%s' "${_sst:-0}"
}

# The capture's own number: the suffix of its folder (asb_log_full_day_<n>), the same name its
# archive and report carry. A resumed capture keeps the number of the folder it continues.
full_day_capture_id() {
  _cid="$(cat "$OUTPUTFILE" 2>/dev/null | head -n 1 | tr -d '\r')"
  [ -n "$_cid" ] || _cid="$(resume_dir 2>/dev/null || true)"
  _cid="${_cid##*/asb_log_full_day_}"
  case "$_cid" in ''|*[!0-9]*) return 1 ;; esac
  echo "capture_id=$_cid"
}

full_day_status() {
  _pid="$(lock_live_pid 2>/dev/null || true)"
  if [ -n "$_pid" ]; then
    if _since="$(stopping_since "$_pid")"; then
      echo "status=stopping"
      echo "pid=$_pid"
      echo "since=$_since"
      echo "log=$RUNLOG"
      full_day_capture_id || true
      return 0
    fi
    echo "status=running"
    echo "pid=$_pid"
    echo "log=$RUNLOG"
    full_day_capture_id || true
    full_day_progress_fields "$_pid"
    return 0
  fi
  rm -f "$STOPFILE" 2>/dev/null || true
  _pid="$(legacy_live_pid 2>/dev/null || true)"
  if [ -n "$_pid" ]; then
    echo "status=running"
    echo "pid=$_pid"
    echo "log=$RUNLOG"
    full_day_capture_id || true
    full_day_progress_fields "$_pid"
    return 0
  fi
  if [ -d "$LOCKDIR" ]; then
    if lock_known_dead; then
      rm -rf "$LOCKDIR" 2>/dev/null || true
      full_day_idle_status
    else
      # Winner has the atomic directory but has not published a PID yet. Do not remove it
      # and do not start a competing capture; the next status call will show the PID.
      echo 'status=starting'
      echo 'pid=starting'
      echo "log=$RUNLOG"
    fi
    return 0
  fi
  # Safe cleanup of a legacy PID file only after its recorded process is known dead.
  if [ -f "$LEGACY_PIDFILE" ]; then
    _legacy_raw="$(pid_from_file "$LEGACY_PIDFILE" 2>/dev/null || true)"
    if [ -n "$_legacy_raw" ] && ! pid_is_live "$_legacy_raw"; then
      rm -f "$LEGACY_PIDFILE" 2>/dev/null || true
    fi
  fi
  full_day_idle_status
}

diag_lock_live_pid() {
  _dlp="$(pid_from_file "$DIAG_PIDFILE" 2>/dev/null || true)"
  [ -n "$_dlp" ] && pid_is_live "$_dlp" || return 1
  printf '%s' "$_dlp"
}

diag_lock_known_dead() {
  [ -d "$DIAG_LOCKDIR" ] || return 1

  # Same reasoning as the full-day lock: a PID recorded before a reboot names nothing,
  # and roughly half the time it now names an unrelated live process. asbdiag is the
  # button people press first after restarting, so this path sees the problem more often
  # than the recorder does.
  _dld_boot="$(cat "$DIAG_BOOTIDFILE" 2>/dev/null | tr -d ' \r\n')"
  if [ -n "$_dld_boot" ] && [ "$_dld_boot" != "$(current_boot_id)" ]; then
    return 0
  fi
  [ -n "$_dld_boot" ] || return 0
  _dld_pid="$(pid_from_file "$DIAG_PIDFILE" 2>/dev/null || true)"
  # A lock with no recorded PID and no live worker is dead, not alive.
  #
  # This required a PID to declare the lock stale, so a run that started the worker but
  # failed to record its PID - the warn=diag_pid_unrecorded path a few lines below -
  # left a lock nothing could ever clear. The next press got "already running", and the
  # press after that succeeded only because the boot id or the worker had moved on.
  # That is the "works on the second try" the user reported.
  #
  # With no PID, fall back to the status file: if the worker published a terminal
  # state, or nothing at all for over a minute, there is no run to protect.
  if [ -n "$_dld_pid" ]; then
    ! pid_is_live "$_dld_pid"
  else
    case "$(cat "$DIAG_STATUSFILE" 2>/dev/null)" in
      *status=done*|*status=failed*) return 0 ;;
    esac
    # No _mtime helper exists here; find is in every toybox build. A lock older than a
    # minute with no PID and no terminal status is not protecting a live run.
    [ -n "$(find "$DIAG_LOCKDIR" -maxdepth 0 -mmin +1 2>/dev/null)" ]
  fi
}

diag_status_write() {
  _ds_tmp="${DIAG_STATUSFILE}.tmp.$$"
  printf '%s\n' "$@" > "$_ds_tmp" 2>/dev/null && mv -f "$_ds_tmp" "$DIAG_STATUSFILE" 2>/dev/null || rm -f "$_ds_tmp" 2>/dev/null || true
}

# Median of the recorded run lengths, how many runs it rests on, and the section count of the
# newest full report (the static count of asbdiag's sections before any run is recorded).
diag_estimate() {
  _de_n=0; _de_s=''; _de_sec=''
  if [ -r "$DIAG_HISTFILE" ]; then
    _de_v="$(awk '$1 ~ /^[0-9]+$/ && $1 > 0 && $1 < 3600 { print $1 }' "$DIAG_HISTFILE" 2>/dev/null | sort -n)"
    _de_n="$(printf '%s\n' "$_de_v" | grep -c '^[0-9]' 2>/dev/null)"
    _de_s="$(printf '%s\n' "$_de_v" | awk 'NF { v[++n] = $1 } END { if (n) print (n % 2) ? v[(n + 1) / 2] : int((v[n / 2] + v[n / 2 + 1] + 1) / 2) }')"
    _de_sec="$(awk '$1 ~ /^[0-9]+$/ && $1 > 0 && $2 ~ /^[0-9]+$/ && $2 > 0 { s = $2 } END { if (s) print s }' "$DIAG_HISTFILE" 2>/dev/null)"
  fi
  case "$_de_n" in ''|*[!0-9]*) _de_n=0 ;; esac
  [ "$_de_n" -gt 0 ] && [ -n "$_de_s" ] || { _de_s="$DIAG_EST_DEFAULT"; _de_n=0; }
  [ -n "$_de_sec" ] || _de_sec="$(grep -c '^[[:space:]]*SEC "' "$MODDIR/system/bin/asbdiag" 2>/dev/null)"
  echo "est=$_de_s"
  echo "est_runs=$_de_n"
  case "$_de_sec" in ''|0|*[!0-9]*) ;; *) echo "est_sections=$_de_sec" ;; esac
}

# Keep the newest five run lengths. Written through a temporary file and renamed, so a reader
# never sees half a list.
diag_history_add() {
  case "${1:-}" in ''|0|*[!0-9]*) return 0 ;; esac
  _dh_tmp="${DIAG_HISTFILE}.tmp.$$"
  if { { tail -n 4 "$DIAG_HISTFILE" 2>/dev/null; printf '%s %s\n' "$1" "${2:-0}"; } > "$_dh_tmp"; } 2>/dev/null; then
    mv -f "$_dh_tmp" "$DIAG_HISTFILE" 2>/dev/null || rm -f "$_dh_tmp" 2>/dev/null || true
  else
    rm -f "$_dh_tmp" 2>/dev/null || true
  fi
  return 0
}

# Seconds since this run started and the sections its report already holds. One date, one
# cat and one grep over the growing report: cheap enough for every status read.
diag_progress() {
  _dp_t0="$(cat "$DIAG_STARTEDFILE" 2>/dev/null | tr -dc '0-9')"
  _dp_now="$(date +%s 2>/dev/null | tr -dc '0-9')"
  if [ -n "$_dp_t0" ] && [ -n "$_dp_now" ] && [ "$_dp_now" -ge "$_dp_t0" ]; then
    echo "elapsed=$(( _dp_now - _dp_t0 ))"
  fi
  _dp_tmp="$(cat "$DIAG_REPORTTMPFILE" 2>/dev/null)"
  if [ -n "$_dp_tmp" ] && [ -r "$_dp_tmp" ]; then
    _dp_rules="$(grep -cxF "$DIAG_SEC_RULE" "$_dp_tmp" 2>/dev/null)"
    case "$_dp_rules" in ''|*[!0-9]*) ;; *) echo "sections=$(( _dp_rules / 2 ))" ;; esac
  fi
  return 0
}

diag_status() {
  _dspid="$(diag_lock_live_pid 2>/dev/null || true)"
  if [ -n "$_dspid" ]; then
    echo 'status=running'
    echo "pid=$_dspid"
    diag_progress
    return 0
  fi
  if [ -d "$DIAG_LOCKDIR" ]; then
    # A child owns the token but has not published a PID yet. It is intentionally
    # fail-closed: no second export may start while this small handoff exists.
    echo 'status=starting'
    diag_progress
    return 0
  fi
  [ -r "$DIAG_STATUSFILE" ] && { cat "$DIAG_STATUSFILE"; return 0; }
  echo 'status=idle'
}

write_diag() {
  _outdir="$DIAG_OUTDIR"
  # Keep asbdiag beside Infinite Log. The override exists for host tests; production never
  # falls back to Download or /sdcard, because that would silently recreate the old copies.
  # Failure to create the requested directory is an explicit export failure, not a success
  # under a different path.
  if [ ! -d "$_outdir" ]; then
    mkdir -p "$_outdir" 2>/dev/null || {
      echo 'error=diag_outdir_failed'
      return 5
    }
  fi
  [ -d "$_outdir" ] || { echo 'error=diag_outdir_failed'; return 5; }
  _stamp="$(date '+%Y%m%d_%H%M%S' 2>/dev/null || echo now)"
  _out="$_outdir/asbdiag_${_stamp}.txt"
  _tmp="${_out}.tmp.$$"
  # The WebUI worker names a file here so a status read can count the sections written so far.
  if [ -n "${1:-}" ]; then { printf '%s\n' "$_tmp" > "$1"; } 2>/dev/null || true; fi
  if [ ! -x "$MODDIR/system/bin/asbdiag" ]; then
    echo 'error=asbdiag_missing'
    return 4
  fi
  ASB_DIAG_NO_SIDE_COPIES=1 "$MODDIR/system/bin/asbdiag" > "$_tmp" 2>&1
  _rc=$?
  mv -f "$_tmp" "$_out" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null || true; echo 'error=diag_write_failed'; return 5; }
  echo "path=$_out"
  echo "exit=$_rc"
  if [ "$_rc" -ne 0 ]; then
    echo "error=asbdiag_exit_${_rc}"
    return "$_rc"
  fi
  echo "status=saved"
  return 0
}

# Has a PID-less lock outlived the window a starting worker needs to publish its PID?
#
# The worker writes its PID immediately after taking the lock, so anything past two minutes
# means it died in between. Returns false when the timestamp cannot be read, preserving the
diag_start() {
  [ -x "$MODDIR/system/bin/asbdiag" ] || { echo 'error=asbdiag_missing'; return 4; }
  mkdir -p "$STATE_DIR" 2>/dev/null || { echo 'error=state_dir_failed'; return 7; }
  _pid="$(diag_lock_live_pid 2>/dev/null || true)"
  if [ -n "$_pid" ]; then
    echo 'status=already_running'; echo "pid=$_pid"; diag_estimate; diag_progress; return 0
  fi
  if [ -d "$DIAG_LOCKDIR" ]; then
    # A recorded dead worker cannot become live again. Reclaim exactly that stale lock;
    # PID-less locks remain fail-closed because they may be in the publish window.
    if diag_lock_known_dead; then
      rm -rf "$DIAG_LOCKDIR" 2>/dev/null || true
    else
      # A lock with no PID that is older than the publish window is debris, not a
      # starting worker. Left alone it occupied the slot until reboot: the WebUI kept
      # answering "already running" while the output folder stayed empty, which is why
      echo 'status=already_running'; echo 'pid=starting'; return 0
    fi
  fi
  if ! mkdir "$DIAG_LOCKDIR" 2>/dev/null; then
    echo 'status=already_running'; echo 'pid=starting'; return 0
  fi
  _token="$(date +%s 2>/dev/null || echo now).$$"
  # Braces around the redirect, not just 2>/dev/null on the command.
  #
  # A failed redirect is reported by the shell BEFORE the command runs, so the trailing
  # 2>/dev/null never sees it: dash prints "cannot create ...: Directory nonexistent" to
  # the real stderr regardless. The canonical host regression treats that output as a
  # failure and the whole debug build stopped with exit code 8.
  #
  # Wrapping the redirect in a group puts the error inside the suppressed scope. The write
  # is genuinely optional - a missing boot stamp degrades to "cannot attribute this lock to
  # a boot", which the caller already handles - so failing quietly is correct here.
  { printf '%s\n' "$(current_boot_id)" > "$DIAG_BOOTIDFILE"; } 2>/dev/null || true
  # Every optional write here needs the braces, not just the boot stamp.
  #
  # A failed redirect is reported by the shell before the command runs, so a trailing
  # 2>/dev/null never suppresses it. I fixed this for BOOTIDFILE last round and left these
  # four alone because they predated my changes - but "it was already there" is not the
  # same as "it is correct", and the host regression fails on the printed line regardless
  # of who wrote it.
  if ! { printf '%s\n' "$_token" > "$DIAG_TOKENFILE"; } 2>/dev/null; then
    rmdir "$DIAG_LOCKDIR" 2>/dev/null || true
    echo 'error=diag_guard_failed'; return 8
  fi
  { date +%s > "$DIAG_STARTEDFILE"; } 2>/dev/null || true
  diag_status_write 'status=starting'
  # stdout/stderr/stdin are detached BEFORE backgrounding. KSU can therefore return to
  # WebView immediately; the caller gets a real PID and paints its modal on the next frame.
  (
    exec </dev/null >/dev/null 2>&1   # detach here, not with a redirect on the ( ): mksh then waits for a body that uses $(...)
    _owner_token="$_token"
    # In a POSIX shell $$ in a subshell may still name the parent launcher. Wait for
    # the parent to publish the actual background PID instead of writing an ambiguous
    # identity into status, then let only this token owner publish terminal state.
    _ready=0
    while [ "$_ready" -lt 20 ]; do
      _self="$(pid_from_file "$DIAG_PIDFILE" 2>/dev/null || true)"
      [ -n "$_self" ] && break
      sleep 0.05
      _ready=$(( _ready + 1 ))
    done
    diag_status_write 'status=running' "pid=${_self:-starting}"
    _t0="$(date +%s 2>/dev/null | tr -dc '0-9')"
    _result="$(write_diag "$DIAG_REPORTTMPFILE")"; _rc=$?
    if [ "$_rc" -eq 0 ]; then
      # A finished run teaches the next countdown how long this phone takes.
      _t1="$(date +%s 2>/dev/null | tr -dc '0-9')"
      _rpath="$(printf '%s\n' "$_result" | sed -n 's/^path=//p' | head -n 1)"
      _rsec="$(grep -cxF "$DIAG_SEC_RULE" "$_rpath" 2>/dev/null)"
      case "$_rsec" in ''|*[!0-9]*) _rsec=0 ;; esac
      [ -n "$_t0" ] && [ -n "$_t1" ] && [ "$_t1" -ge "$_t0" ] && diag_history_add "$(( _t1 - _t0 ))" "$(( _rsec / 2 ))"
      diag_status_write "$_result"
    else
      diag_status_write "$_result" 'status=failed'
    fi
    [ "$(cat "$DIAG_TOKENFILE" 2>/dev/null || true)" = "$_owner_token" ] && rm -rf "$DIAG_LOCKDIR" 2>/dev/null || true
  ) &
  _pid=$!
    # The worker is already running - do not report failure for a bookkeeping miss.
    #
    # The background job is forked on the line above; by the time this runs it is already
    # writing the report. Returning an error here told the WebUI "could not collect log"
    # while the file was visibly filling up on disk - exactly the report we received. The
    # user then has a red toast, a growing file, and no idea which to believe.
    #
    # A PID we could not record is a tracking problem, not a collection failure. Say the
    # capture started, because it did, and note the gap so status can still be read from
    # the worker's own published state.
    if ! { printf '%s\n' "$_pid" > "$DIAG_PIDFILE"; } 2>/dev/null; then
      echo 'warn=diag_pid_unrecorded'
    fi
  echo 'status=started'
  echo "pid=$_pid"
  echo 'elapsed=0'
  diag_estimate
}

start_full_day() {
  _async="${1:-0}"
  _resume="${2:-}"
  _resume_kind="${3:-}"
  [ -f "$MODDIR/tools/logkit/asb_log_full_day.sh" ] || { echo 'error=logkit_missing'; return 6; }
  mkdir -p "$STATE_DIR" 2>/dev/null || { echo 'error=state_dir_failed'; return 7; }

  _pid="$(lock_live_pid 2>/dev/null || true)"
  if [ -n "$_pid" ]; then
    # A live recorder normally blocks a second 24h job. The one exception is a capture whose
    # published output directory was manually removed: safely terminate that orphan and reuse
    # the single slot, instead of leaving the user with a stale PID forever.
    if full_day_output_missing && full_day_cancel_orphan "$_pid"; then
      echo 'orphan_recovered=output_dir_removed'
    else
      echo "status=already_running"
      echo "pid=$_pid"
      # Where it is writing: deleting that folder is how a user restarts it from the WebUI.
      _ar_out="$(full_day_output_path 2>/dev/null || true)"
      [ -n "$_ar_out" ] && echo "output=$_ar_out"
      echo "log=$RUNLOG"
      full_day_progress_fields "$_pid"
      return 0
    fi
  fi
  _pid="$(legacy_live_pid 2>/dev/null || true)"
  if [ -n "$_pid" ]; then
    echo "status=already_running"
    echo "pid=$_pid"
    echo "log=$RUNLOG"
    return 0
  fi
  if [ -d "$LOCKDIR" ]; then
    if lock_known_dead; then
      # Claim the dead lock by RENAMING it, not by deleting it.
      #
      # rm -rf followed by mkdir is two steps, and two concurrent requests can both pass
      # lock_known_dead, both delete, and both then succeed at mkdir - which is exactly the
      # "concurrent start count round=N" failure: two recorders, two status=started.
      #
      # mv of a directory onto a name that does not exist is a single rename() and only one
      # caller can win it. The loser finds the lock already gone, falls through to mkdir,
      # and one of the two ends up owning the slot - never both.
      _reclaim="$LOCKDIR.dead.$$"
      if mv "$LOCKDIR" "$_reclaim" 2>/dev/null; then
        rm -rf "$_reclaim" 2>/dev/null || true
        # The rename winner creates the fresh lock immediately, inside the same branch.
        # Doing it here rather than falling through closes the window between "the dead
        # lock is gone" and "the new lock exists", which is where a second request would
        # otherwise slip in and also succeed at mkdir - two owners, two recorders.
        if ! mkdir "$LOCKDIR" 2>/dev/null; then
          _pid="$(lock_wait_live_pid 2>/dev/null || true)"
          echo 'status=already_running'; echo "pid=${_pid:-starting}"; echo "log=$RUNLOG"
          return 0
        fi
        _lock_claimed=1
      else
        # Someone else won the rename and is already creating the lock. The request is
        # being served, just not by us.
        _pid="$(lock_wait_live_pid 2>/dev/null || true)"
        echo 'status=already_running'
        echo "pid=${_pid:-starting}"
        echo "log=$RUNLOG"
        return 0
      fi
    else
      _pid="$(lock_wait_live_pid 2>/dev/null || true)"
      # A lock without a ready PID is still owned by another request. Returning a benign
      # already-running state is safer than guessing and creating a parallel recorder.
      echo 'status=already_running'
      echo "pid=${_pid:-starting}"
      echo "log=$RUNLOG"
      return 0
    fi
  fi
  if [ -f "$LEGACY_PIDFILE" ]; then
    _legacy_raw="$(pid_from_file "$LEGACY_PIDFILE" 2>/dev/null || true)"
    if [ -n "$_legacy_raw" ] && ! pid_is_live "$_legacy_raw"; then
      rm -f "$LEGACY_PIDFILE" 2>/dev/null || true
    fi
  fi

  # mkdir is atomic. Metadata failures here occur before any child exists, so removing this
  # just-created directory is safe; from the nohup line onward only the recorder/dead-PID
  # verifier may release the guard.
  if [ "${_lock_claimed:-0}" != "1" ] && ! mkdir "$LOCKDIR" 2>/dev/null; then
    _pid="$(lock_wait_live_pid 2>/dev/null || true)"
    echo 'status=already_running'
    echo "pid=${_pid:-starting}"
    echo "log=$RUNLOG"
    return 0
  fi
  _token="$(date +%s 2>/dev/null || echo now).$$"
  rm -f "$STOPFILE" 2>/dev/null || true
  # Stamp the boot session before anything else. Written first so a lock can never exist
  # without the one fact that makes its PIDs interpretable.
  { printf '%s\n' "$(current_boot_id)" > "$BOOTIDFILE"; } 2>/dev/null || true
  if ! { printf '%s\n' "$_token" > "$TOKENFILE"; } 2>/dev/null; then
    rmdir "$LOCKDIR" 2>/dev/null || true
    echo 'error=pid_guard_failed'
    return 8
  fi

  # The slot is ours and no recorder runs: a lock still named after an earlier one is a leak.
  full_day_release_stale_locks "${_resume_kind:-${_resume:+resume}}"
  _fd_setsid=""
  [ "${ASB_DEBUG_SUPPORT_SETSID:-1}" = 1 ] && command -v setsid >/dev/null 2>&1 && _fd_setsid=setsid
  # The recorder receives the lock token and publishes its own PID before it begins capture.
  # The launcher PID is written immediately after fork to cover the publish interval.
  ASB_DEBUG_SUPPORT_LOCKDIR="$LOCKDIR" ASB_DEBUG_SUPPORT_LOCK_TOKEN="$_token" \
    ASB_DEBUG_SUPPORT_RESUMEFILE="$RESUMEFILE" ASB_DEBUG_SUPPORT_BOOT_ID="$(current_boot_id)" \
    ASB_LK_RESUME_DIR="$_resume" ASB_LK_RESUME_KIND="$_resume_kind" \
    ASB_DEBUG_SUPPORT_RUNLOG="$RUNLOG" ASB_DEBUG_SUPPORT_RECOVERY_LOG="$RECOVERY_LOG" \
    nohup $_fd_setsid sh "$MODDIR/tools/logkit/asb_log_full_day.sh" 0 > "$RUNLOG" 2>&1 < /dev/null &
  _pid=$!
  if ! { printf '%s\n' "$_pid" > "$LAUNCHERFILE"; } 2>/dev/null; then
    # Recorder may already be alive: leave the lock in place rather than clearing ownership.
    echo 'error=pid_guard_unconfirmed'
    return 8
  fi

  # The WebUI variant returns as soon as the atomic lock and launcher PID exist. The
  # recorder still claims its own token before capture; status then reports starting/running.
  if [ "$_async" = 1 ]; then
    echo 'status=started'
    echo "pid=$_pid"
    echo 'hours=0'
    echo 'limit=until_stopped'
    echo "log=$RUNLOG"
    return 0
  fi

  # A loaded CI runner may not schedule the detached recorder within the old 3 s
  # handoff even though it is alive and owns the lock. Keep the wait bounded, but allow
  # 10 s and poll at 100 ms so a prompt claim still returns immediately. This is a
  # one-shot launch handshake, not a persistent worker; timeout remains fail-closed.
  _wait=0
  while [ "$_wait" -lt 100 ]; do
    _claim="$(pid_from_file "$PIDFILE" 2>/dev/null || true)"
    if [ "$_claim" = "$_pid" ] && pid_is_live "$_pid"; then
      echo 'status=started'
      echo "pid=$_pid"
      echo 'hours=0'
      echo 'limit=until_stopped'
      echo "log=$RUNLOG"
      return 0
    fi
    if ! pid_is_live "$_pid"; then
      # A competing request may already have replaced our token and published a live winner.
      # In that case our child correctly refused the old token and exited, but the capture as
      # a whole did NOT fail: this request lost the race and must join the current owner. The
      # old unconditional error=recorder_exited contradicted the winner's status=started even
      # though exactly one recorder was alive. Ownership remains mandatory - a changed token
      # without a verified live replacement still follows the honest failure path below.
      if [ "$(cat "$TOKENFILE" 2>/dev/null || true)" != "$_token" ]; then
        _winner="$(lock_wait_live_pid 2>/dev/null || true)"
        if [ -n "$_winner" ]; then
          echo 'status=already_running'
          echo "pid=$_winner"
          _winner_out="$(full_day_output_path 2>/dev/null || true)"
          [ -n "$_winner_out" ] && echo "output=$_winner_out"
          echo "log=$RUNLOG"
          return 0
        fi
      fi
      # Our own sole launched process exited before ownership claim. No recorder for this
      # token can begin later, so only OUR lock may be removed and a future tap can retry.
      [ "$(cat "$TOKENFILE" 2>/dev/null || true)" = "$_token" ] && rm -rf "$LOCKDIR" 2>/dev/null || true
      echo 'error=recorder_exited'
      tail -n 4 "$RUNLOG" 2>/dev/null || true
      return 8
    fi
    sleep 0.1
    _wait=$(( _wait + 1 ))
  done

  # The launch process is alive but has not claimed in time. Fail closed: it may still be
  # about to claim, therefore no path here removes the directory or starts another recorder.
  echo 'status=starting'
  echo "pid=$_pid"
  echo "log=$RUNLOG"
  return 0
}

stop_full_day() {
  _sp="$(lock_live_pid 2>/dev/null || true)"
  [ -n "$_sp" ] || _sp="$(legacy_live_pid 2>/dev/null || true)"
  if [ -z "$_sp" ]; then
    _sr="$(resume_dir 2>/dev/null || true)"
    rm -f "$RESUMEFILE" 2>/dev/null || true
    if [ -n "$_sr" ]; then
      full_day_recovery_note "stop=resume_cancelled"
      echo 'status=stopped'
      echo "output=$_sr"
    else
      echo 'status=idle'
    fi
    return 0
  fi
  if ! full_day_pid_matches_recorder "$_sp"; then
    echo 'status=starting'
    echo "pid=$_sp"
    return 0
  fi
  _so="$(cat "$OUTPUTFILE" 2>/dev/null || true)"
  if _since="$(stopping_since "$_sp")"; then
    echo 'status=stopping'
    echo "pid=$_sp"
    echo "since=$_since"
    [ -n "$_so" ] && echo "output=$_so"
    return 0
  fi
  [ -f "$MODDIR/runtime/asb_cgroup.sh" ] && . "$MODDIR/runtime/asb_cgroup.sh" && asb_cgroup_detach $$ >/dev/null 2>&1
  rm -f "$RESUMEFILE" 2>/dev/null || true
  _sk="$(pid_descendants "$_sp")"
  kill -TERM "$_sp" 2>/dev/null || { echo 'error=stop_failed'; return 9; }
  mkdir -p "$STATE_DIR" 2>/dev/null
  printf 'pid=%s\nat=%s\n' "$_sp" "$(date +%s 2>/dev/null || echo 0)" > "$STOPFILE" 2>/dev/null || true
  for _sc in $_sk; do
    _scc="$(tr '\000' ' ' < "$PROC_ROOT/$_sc/cmdline" 2>/dev/null || true)"
    case "$_scc" in sleep\ *|*/sleep\ *) kill -TERM "$_sc" 2>/dev/null || true ;; esac
  done
  full_day_recovery_note "stop=term pid=$_sp"
  (
    exec </dev/null >/dev/null 2>&1
    _sw=0
    while [ "$_sw" -lt "${ASB_DEBUG_SUPPORT_STOP_WAIT_S:-240}" ] && pid_is_live "$_sp"; do
      sleep 1
      _sw=$(( _sw + 1 ))
    done
    if pid_is_live "$_sp" && full_day_pid_matches_recorder "$_sp"; then
      kill -KILL "$_sp" 2>/dev/null || true
      full_day_recovery_note "stop=forced pid=$_sp"
      # Once it is gone (it cannot take the lock again then), at most 2 s.
      _sw=0
      while [ "$_sw" -lt 20 ] && pid_is_live "$_sp"; do sleep 0.1; _sw=$(( _sw + 1 )); done
      full_day_release_stale_locks stop_forced "$_sp"
    fi
    for _sc in $_sk; do
      pid_is_live "$_sc" && full_day_pid_matches_recorder "$_sc" && kill -KILL "$_sc" 2>/dev/null
    done
    if [ -d "$LOCKDIR" ] && [ "$(pid_from_file "$PIDFILE" 2>/dev/null || true)" = "$_sp" ] && ! pid_is_live "$_sp"; then
      rm -rf "$LOCKDIR" 2>/dev/null || true
    fi
    pid_is_live "$_sp" || rm -f "$STOPFILE" 2>/dev/null || true
  ) &
  echo 'status=stopping'
  echo "pid=$_sp"
  [ -n "$_so" ] && echo "output=$_so"
  return 0
}

resume_full_day() {
  _rd="$(resume_dir 2>/dev/null || true)"
  if [ -z "$_rd" ]; then
    rm -f "$RESUMEFILE" 2>/dev/null || true
    echo 'status=idle'
    return 0
  fi
  if [ -z "$(resume_pending 2>/dev/null || true)" ]; then
    echo 'status=idle'
    return 0
  fi
  _rpoll="${ASB_DEBUG_SUPPORT_RESUME_POLL_S:-15}"
  _rmax="${ASB_DEBUG_SUPPORT_RESUME_WAIT_S:-43200}"
  (
    exec </dev/null >/dev/null 2>&1
    _rw=0; _rce=0
    while :; do
      [ "$(resume_dir 2>/dev/null || true)" = "$_rd" ] || exit 0
      if [ "$(prop_get sys.boot_completed)" = 1 ]; then
        if [ -d "$_rd" ]; then
          _rce=0
          _rup="$(cut -d. -f1 /proc/uptime 2>/dev/null | tr -dc '0-9')"
          [ "${_rup:-0}" -ge "${ASB_DEBUG_SUPPORT_RESUME_SETTLE_S:-90}" ] && break
        elif [ "$(prop_get sys.user.0.ce_available)" = true ]; then
          if [ "$_rce" -ge "${ASB_DEBUG_SUPPORT_RESUME_GRACE_S:-60}" ]; then
            # Publish the reason before removing the marker. A status watcher treats marker
            # removal as completed cancellation and must never observe a missing explanation.
            full_day_recovery_note "resume=dir_missing"
            rm -f "$RESUMEFILE" 2>/dev/null
            exit 0
          fi
          _rce=$(( _rce + _rpoll ))
        fi
      fi
      [ "$_rw" -ge "$_rmax" ] && { full_day_recovery_note "resume=timeout"; exit 0; }
      sleep "$_rpoll"
      _rw=$(( _rw + _rpoll ))
    done
    full_day_recovery_note "resume=start"
    start_full_day 1 "$_rd" >/dev/null 2>&1
  ) &
  echo 'status=resuming'
  echo "output=$_rd"
}

revive_full_day() {
  _vd="$(revive_pending 2>/dev/null || true)"
  if [ -z "$_vd" ]; then
    echo 'status=idle'
    return 0
  fi
  _vp="$(lock_live_pid 2>/dev/null || true)"
  [ -n "$_vp" ] || _vp="$(legacy_live_pid 2>/dev/null || true)"
  if [ -n "$_vp" ]; then
    echo 'status=running'
    echo "pid=$_vp"
    return 0
  fi
  if [ -d "$LOCKDIR" ] && ! lock_known_dead; then
    echo 'status=starting'
    return 0
  fi
  if [ "$(prop_get sys.boot_completed)" != 1 ]; then
    echo 'status=resuming'
    echo 'reason=restart'
    echo "output=$_vd"
    return 0
  fi
  full_day_recovery_note "revive=start"
  start_full_day 1 "$_vd" restart
}

bundle_mtime() {
  _bm_t="$(stat -c %Y "$1" 2>/dev/null || echo 0)"
  case "$_bm_t" in ''|*[!0-9]*) _bm_t=0 ;; esac
  if [ -d "$1" ] && [ -e "$1/recorder_heartbeat.env" ]; then
    _bm_h="$(stat -c %Y "$1/recorder_heartbeat.env" 2>/dev/null || echo 0)"
    case "$_bm_h" in ''|*[!0-9]*) _bm_h=0 ;; esac
    [ "$_bm_h" -gt "$_bm_t" ] && _bm_t="$_bm_h"
  fi
  printf '%s' "$_bm_t"
}

bundle_newest() {
  _bn_best=""; _bn_t=0
  _bn_now="$(date +%s 2>/dev/null || echo 0)"
  for _bn_f in "$DIAG_OUTDIR"/$1; do
    [ -e "$_bn_f" ] || continue
    case "$_bn_f" in *.tmp|*.tmp.*) continue ;; esac
    if [ "$2" = d ]; then [ -d "$_bn_f" ] || continue; else [ -f "$_bn_f" ] || continue; fi
    _bn_m="$(bundle_mtime "$_bn_f")"
    [ "$(( _bn_now - _bn_m ))" -le "${3:-259200}" ] || continue
    if [ -z "$_bn_best" ] || [ "$_bn_m" -gt "$_bn_t" ]; then _bn_best="$_bn_f"; _bn_t="$_bn_m"; fi
  done
  [ -n "$_bn_best" ] || return 1
  printf '%s %s' "$_bn_t" "$_bn_best"
}

bundle_log_dir() {
  _bl_o="$(tr -d '\r\n' < "$OUTPUTFILE" 2>/dev/null || true)"
  if [ -n "$_bl_o" ] && [ -d "$_bl_o" ] && [ "${_bl_o%/*}" = "$DIAG_OUTDIR" ]; then
    printf '%s %s' "$(bundle_mtime "$_bl_o")" "$_bl_o"
    return 0
  fi
  bundle_newest 'asb_log_full_day_*' d 259200
}

bundle_fingerprint() {
  command -v cksum >/dev/null 2>&1 || return 0
  {
    [ -n "$1" ] && [ -d "$1" ] && find "$1" -type f ! -name '*.tmp' ! -name '*.part' 2>/dev/null | sort | while IFS= read -r _fpf; do
      stat -c '%n %s %Y' "$_fpf" 2>/dev/null
    done
    for _fpf in "$2" "$3"; do
      [ -n "$_fpf" ] && stat -c '%n %s %Y' "$_fpf" 2>/dev/null
    done
  } | cksum 2>/dev/null | cut -d' ' -f1
}

# A manually collected diagnostic is reusable only if it belongs to the installed
# version and is no older than the installation's module.prop.
bundle_current_diag() {
  _bc_d="$(bundle_newest 'asbdiag_*.txt' f 315360000 2>/dev/null || true)"
  [ -n "$_bc_d" ] || return 1
  _bc_t="${_bc_d%% *}"; _bc_p="${_bc_d#* }"
  _bc_v="$(sed -n 's/^[[:space:]]*version[[:space:]]*:[[:space:]]*//p' "$_bc_p" | head -n 1)"
  _bc_ver="$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1)"
  _bc_code="$(sed -n 's/^versionCode=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1)"
  _bc_inst="$(bundle_mtime "$MODDIR/module.prop")"
  [ -n "$_bc_ver" ] && [ -n "$_bc_code" ] && [ "$_bc_v" = "$_bc_ver  ($_bc_code)" ] &&
    [ "$_bc_inst" -gt 0 ] && [ "$_bc_t" -ge "$_bc_inst" ] || return 1
  # Test builds can share a version number. If the installation exposes a payload
  # hash, require the diagnostic to identify that exact payload as well.
  if [ -r "$MODDIR/release-manifest.json" ]; then
    _bc_hash="$(sed -n 's/.*"payload_sha256"[[:space:]]*:[[:space:]]*"\([a-fA-F0-9]*\)".*/\1/p' "$MODDIR/release-manifest.json" | head -n 1)"
    if grep -q '"payload_sha256"[[:space:]]*:' "$MODDIR/release-manifest.json"; then
      [ "${#_bc_hash}" = 64 ] || return 1
      _bc_report_hash="$(sed -n 's/^[[:space:]]*payload_sha256[[:space:]]*:[[:space:]]*//p' "$_bc_p" | head -n 1)"
      [ "${#_bc_report_hash}" = 64 ] || return 1
      [ "$(printf '%s' "$_bc_report_hash" | tr 'A-F' 'a-f')" = "$(printf '%s' "$_bc_hash" | tr 'A-F' 'a-f')" ] || return 1
    fi
  fi
  printf '%s\n' "$_bc_d"
}

bundle_check() {
  _now="$(date +%s 2>/dev/null || echo 0)"
  _d="$(bundle_current_diag 2>/dev/null || true)"
  if [ -n "$_d" ]; then echo 'diag_current=1'
  else echo 'diag_current=0'; _d="$(bundle_newest 'asbdiag_*.txt' f 259200 2>/dev/null || true)"; fi
  _l="$(bundle_log_dir 2>/dev/null || true)"
  if [ -n "$_d" ]; then _dt="${_d%% *}"; echo "diag=${_d#* }"; echo "diag_age_s=$(( _now - _dt ))"; else echo 'diag='; fi
  if [ -n "$_l" ]; then _lt="${_l%% *}"; echo "log=${_l#* }"; echo "log_age_s=$(( _now - _lt ))"; else echo 'log='; fi
  echo 'status=ok'
}

bundle_am() {
  _ba_o="$(am start "$@" 2>&1)" || return 1
  case "$_ba_o" in *Error*|*error:*|*'unable to resolve'*|*'does not exist'*|*Security*|*denied*) return 1 ;; esac
  return 0
}

bundle_media_own() {
  _mo="$1"
  _mp="${ASB_MEDIA_PREFIX:-/storage/emulated/0}"
  case "$_mo" in "$_mp"/*) ;; *) return 0 ;; esac
  _mr="${_mo#"$_mp"/}"
  _mf="${ASB_FUSE_ROOT:-/mnt/user/0/emulated/0}"
  if [ -d "$_mf" ] && grep -q ' /mnt/user/0/emulated fuse' /proc/mounts 2>/dev/null || [ -n "${ASB_FUSE_ROOT:-}" ]; then
    _mt="$_mf/$_mr.share.tmp"
    _msz="$(wc -c < "$_mo" 2>/dev/null | tr -dc '0-9')"
    if cat "$_mo" > "$_mt" 2>/dev/null && [ -n "$_msz" ] && [ "$(wc -c < "$_mt" 2>/dev/null | tr -dc '0-9')" = "$_msz" ] \
       && { ! command -v cmp >/dev/null 2>&1 || cmp -s "$_mo" "$_mt"; } \
       && mv -f "$_mt" "$_mf/$_mr" 2>/dev/null && [ "$(wc -c < "$_mf/$_mr" 2>/dev/null | tr -dc '0-9')" = "$_msz" ]; then
      echo 'media_owner=fuse'
      return 0
    fi
    rm -f "$_mt" 2>/dev/null
    echo 'media_fuse=failed'
  fi
  _md="${_mo%/*}"
  _mug="$(stat -c '%u:%g' "$_md" 2>/dev/null)"
  [ -n "$_mug" ] && chown "$_mug" "$_mo" 2>/dev/null
  chmod 0664 "$_mo" 2>/dev/null
  _mc="$(ls -Zd "$_md" 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^u:object_r:/) { print $i; exit } }')"
  [ -n "$_mc" ] && chcon "$_mc" "$_mo" 2>/dev/null
  echo "media_owner=${_mug:-unknown}"
  return 0
}

# Verify the exact URI before handing it to a receiving app. A successful
# activity launch alone does not mean the provider can open the attachment.
bundle_uri_readable() {
  command -v cmp >/dev/null 2>&1 || return 1
  content read --uri "$1" 2>/dev/null | cmp -s - "$2"
}

bundle_archive_valid() {
  case "$1" in
    *.tar.gz) tar -tzf "$1" >/dev/null 2>&1 ;;
    *.tar) tar -tf "$1" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# Android never issues a Uri permission grant on behalf of root ("the system cannot issue a
# Uri permission grant"): a share sheet started by the root shell opens, but the app the user
# picks gets the archive's URI without the right to read it, and only a client that already
# has its own storage access can attach it - "works for me, not for everyone". The shell uid
# (the identity adb uses) can grant. The codec helper's dex carries an as-shell mode that
# drops to that uid and runs one command; without it the root start is kept as before.
# Bounded: a runtime that does not come up must not leave the WebUI waiting on the send.
bundle_am_shell() {
  _bs_dex="$MODDIR/bin/asb_btcodec.dex"
  [ -s "$_bs_dex" ] || return 1
  if [ -n "${ASB_DEBUG_SUPPORT_APP_PROCESS:-}" ] && [ -x "$ASB_DEBUG_SUPPORT_APP_PROCESS" ]; then _bs_ap="$ASB_DEBUG_SUPPORT_APP_PROCESS"
  elif [ -x /system/bin/app_process64 ]; then _bs_ap=/system/bin/app_process64
  elif [ -x /system/bin/app_process ]; then _bs_ap=/system/bin/app_process
  else return 1; fi
  _bs_to=""; command -v timeout >/dev/null 2>&1 && _bs_to="timeout 20"
  _bs_o="$(CLASSPATH="$_bs_dex" $_bs_to "$_bs_ap" /system/bin asb.BtCodec as-shell am start "$@" 2>&1)" || return 1
  case "$_bs_o" in *as_shell=2000*) ;; *) return 1 ;; esac
  case "$_bs_o" in *Error*|*error:*|*'unable to resolve'*|*'does not exist'*|*Security*|*denied*|*as_shell=failed*) return 1 ;; esac
  return 0
}

bundle_send_as() {
  if [ "$1" = shell ]; then _bf=bundle_am_shell; else _bf=bundle_am; fi
  "$_bf" -a android.intent.action.SEND -d "$2" -t application/octet-stream \
    --eu android.intent.extra.STREAM "$2" --grant-read-uri-permission -f 0x10000001
}

bundle_share() {
  _bp="$1"
  [ -n "$_bp" ] && [ -s "$_bp" ] || { echo 'error=no_archive'; return 3; }
  _bc="$(readlink -f "$_bp" 2>/dev/null)"
  [ -n "$_bc" ] || _bc="$_bp"
  case "$_bc" in /sdcard/*) _bc="/storage/emulated/0/${_bc#/sdcard/}" ;; /storage/self/primary/*) _bc="/storage/emulated/0/${_bc#/storage/self/primary/}" ;; /data/media/0/*) _bc="/storage/emulated/0/${_bc#/data/media/0/}" ;; esac
  _bp="$_bc"
  bundle_media_own "$_bp"
  content call --uri content://media/external/file --method scan_file --arg "$_bp" >/dev/null 2>&1 \
    || am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://$_bp" >/dev/null 2>&1 || true
  _bid=""
  _bt=0
  while [ "$_bt" -lt 6 ] && [ -z "$_bid" ]; do
    _bid="$(content query --uri content://media/external/file --projection _id --where "_data='$_bp'" 2>/dev/null | sed -n 's/.*_id=\([0-9][0-9]*\).*/\1/p' | head -n 1)"
    [ -n "$_bid" ] && break
    _bt=$((_bt + 1))
    sleep 1
  done
  [ -n "$_bid" ] && echo "media_id=$_bid"
  # The same file under its two providers: MediaStore, then the documents provider for
  # Android builds whose MediaStore refuses the grant. Each is read back before it is offered.
  _bmu=""; _bdu=""
  [ -n "$_bid" ] && _bmu="content://media/external/file/$_bid"
  _bpre="${ASB_MEDIA_PREFIX:-/storage/emulated/0}"
  case "$_bp" in
    "$_bpre"/*)
      _bdoc="$(printf '%s' "primary:${_bp#"$_bpre"/}" | sed 's/%/%25/g; s/:/%3A/g; s#/#%2F#g; s/ /%20/g')"
      _bdu="content://com.android.externalstorage.documents/document/$_bdoc" ;;
  esac
  [ -n "$_bmu" ] && { bundle_uri_readable "$_bmu" "$_bp" || _bmu=""; }
  [ -n "$_bdu" ] && { bundle_uri_readable "$_bdu" "$_bp" || _bdu=""; }
  # A real grant first, under either provider; the root start (no grant) only after both.
  for _bw in shell root; do
    for _bk in media document; do
      if [ "$_bk" = media ]; then _bu="$_bmu"; else _bu="$_bdu"; fi
      [ -n "$_bu" ] || continue
      if bundle_send_as "$_bw" "$_bu"; then
        echo "share_as=$_bw"
        echo "share_uri=$_bk"
        echo 'opened=share'
        return 0
      fi
    done
  done
  if bundle_am -a android.intent.action.VIEW -d 'tg://resolve?domain=KRILIKD&post=3&thread=3'; then
    echo 'opened=telegram'
    return 0
  fi
  if bundle_am -a android.intent.action.VIEW -d 'https://t.me/KRILIKD/3'; then
    echo 'opened=browser'
    return 0
  fi
  echo 'opened=none'
  return 0
}

# Eternal log plan C4: the anonymous install number (16 random hex digits, made once, kept in the
# ASB data folder, never derived from phone data). The recorder writes it into each capture
# (tools/logkit: lk_install_id, same file); the bundle names it; "reset" makes a new one.
install_id_file() { printf '%s' "${ASB_INSTALL_ID_FILE:-/data/adb/asb/install_id}"; }
install_id_get() {
  _iif="$(install_id_file)"
  _iiv=""; [ -r "$_iif" ] && _iiv="$(tr -dc '0-9a-f' < "$_iif" 2>/dev/null | cut -c1-16)"
  if [ "${#_iiv}" != 16 ]; then
    _iiv="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -dc '0-9a-f' | cut -c1-16)"
    [ "${#_iiv}" = 16 ] || return 1
    mkdir -p "${_iif%/*}" 2>/dev/null
    printf '%s\n' "$_iiv" > "$_iif.tmp" 2>/dev/null && mv -f "$_iif.tmp" "$_iif" 2>/dev/null
  fi
  printf '%s' "$_iiv"
}
install_id_cmd() {
  if [ "${1:-}" = reset ]; then rm -f "$(install_id_file)" 2>/dev/null; fi
  _iiv="$(install_id_get)" || { echo 'error=install_id_failed'; return 1; }
  echo "install_id=$_iiv"
}

bundle_id_new() {
  _bir="$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -dc '0-9a-f')"
  [ -n "$_bir" ] || _bir="$(printf '%08x' "$(( $$ * 2654435761 % 4294967296 ))")"
  printf '%s-%s' "$(date '+%Y%m%d_%H%M%S' 2>/dev/null || echo now)" "$_bir"
}

# What the logs were made on: the kernel stack, the Zygisk provider and the totals of the
# diagnostic. They are otherwise only deep inside the parts (the totals end a report of 170 KB,
# the stack is in a trace of the recording), so whoever sorts archives by stack found blanks.
bundle_stack() {   # $1 = the diagnostic that goes into the archive, or empty
  _bs_c="${ASB_KRILIKD_CAPS:-/sys/kernel/krilikd/caps}"
  if [ -r "$_bs_c" ]; then echo "kernel_stack=$(sed -n 's/^stack_id=//p' "$_bs_c" 2>/dev/null | head -n 1 | tr -cd 'a-z0-9-' | cut -c1-20)"
  else echo 'kernel_stack=absent'; fi
  _bs_z="$(MODDIR="$MODDIR" sh "${ASB_ZP_REGISTRY:-$MODDIR/runtime/asb_zygisk_providers.sh}" show 2>/dev/null)"
  _bs_k="$(printf '%s\n' "$_bs_z" | sed -n 's/^provider_kind=//p' | head -n 1 | tr -cd 'a-z0-9_')"
  _bs_v="$(printf '%s\n' "$_bs_z" | sed -n 's/^provider_version=//p' | head -n 1 | tr -cd 'A-Za-z0-9._()+ -' | cut -c1-60)"
  echo "zygisk_provider=${_bs_k:-unknown}"
  echo "zygisk_version=${_bs_v:-unknown}"
  _bs_t=""
  [ -n "$1" ] && _bs_t="$(tail -c 16384 "$1" 2>/dev/null | grep -E '^[ \t]*PASS=[0-9]+ +FAIL=[0-9]+' | tail -n 1)"
  echo "diag_pass=$(printf '%s\n' "$_bs_t" | sed -n 's/^[ \t]*PASS=\([0-9]*\).*/\1/p')"
  echo "diag_fail=$(printf '%s\n' "$_bs_t" | sed -n 's/^[ \t]*PASS=[0-9]* *FAIL=\([0-9]*\).*/\1/p')"
  # HELD= is printed only when there is something held; totals without it mean none.
  _bs_h="$(printf '%s\n' "$_bs_t" | sed -n 's/.* HELD=\([0-9]*\).*/\1/p')"
  echo "diag_held=${_bs_h:-${_bs_t:+0}}"
}

bundle_logs() {
  _bo="${ASB_DEBUG_SUPPORT_BUNDLE_DIR:-$DIAG_OUTDIR}"
  _d="$(bundle_current_diag 2>/dev/null || true)"
  _l="$(bundle_log_dir 2>/dev/null || true)"
  _r="$(bundle_newest 'asb_report_*.txt' f 259200 2>/dev/null || true)"
  [ -n "$_d" ] && _d="${_d#* }"; [ -n "$_l" ] && _l="${_l#* }"; [ -n "$_r" ] && _r="${_r#* }"
  [ -n "$_d$_l" ] || { echo 'error=nothing_to_send'; return 3; }
  mkdir -p "$_bo" 2>/dev/null
  [ -d "$_bo" ] || { echo 'error=bundle_dir_failed'; return 5; }
  _lb=0
  [ -n "$_l" ] && _lb="$(du -sk "$_l" 2>/dev/null | cut -f1 | tr -dc '0-9')"
  _fp="$(bundle_fingerprint "$_l" "$_d" "$_r")"
  _active=0
  _ao=""
  [ -r "$OUTPUTFILE" ] && _ao="$(tr -d '\r\n' < "$OUTPUTFILE" 2>/dev/null)"
  [ -n "$_ao" ] && [ "$_ao" = "$_l" ] && _active=1
  _key="${_d##*/}/${_l##*/}/${_r##*/}/$_fp"
  _last="$STATE_DIR/bundle.last"
  _id=""
  if [ -n "$_fp" ] && [ "$_active" = 0 ] && [ -r "$_last" ] && [ "$(sed -n 's/^key=//p' "$_last" | head -n 1)" = "$_key" ]; then
    _id="$(sed -n 's/^id=//p' "$_last" | head -n 1 | tr -dc '0-9a-f_-')"
    _old="$(sed -n 's/^path=//p' "$_last" | head -n 1)"
    if [ -n "$_id" ] && [ -s "$_old" ] && bundle_archive_valid "$_old"; then
      echo "path=$_old"
      echo "id=$_id"
      echo 'reused=1'
      echo 'status=saved'
      return 0
    fi
  fi
  [ -n "$_id" ] || _id="$(bundle_id_new)"
  _mf="$DIAG_OUTDIR/asb_bundle.txt"
  {
    echo "bundle_id=$_id"
    echo "created=$(date '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null)"
    echo "asb_version=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1)"
    echo "device=$(prop_get ro.product.model)"
    echo "install_id=$(install_id_get 2>/dev/null)"
    echo "diag=${_d##*/}"
    echo "log=${_l##*/}"
    echo "log_kb=${_lb:-0}"
    echo "report=${_r##*/}"
    # The page was saved while the log still ran: the whole recording is in _full_day_report.txt.
    if [ -n "$_r" ] && [ -n "$_l" ] && [ -f "$_l/_full_day_report.txt" ] && [ "$_l/_full_day_report.txt" -nt "$_r" ]; then
      echo 'report_covers=part_of_the_log'
    fi
    echo "source_fingerprint=${_fp:-unknown}"
    echo "recorder_active=$_active"
    bundle_stack "$_d"
  } > "$_mf" 2>/dev/null || { echo 'error=bundle_failed'; return 6; }
  # Field log L-1e0cd3 (09.12): after a build change and a reboot the new epoch wrote nothing for
  # 70 min and the WebUI said "progress unknown", but why the recorder stopped is only in its own
  # run log, which never left the phone. Its tail (and the recovery notes) now ride along: the
  # recorder's own messages and paths only, lines cut at 300 characters, anything shaped like a
  # hardware address dropped.
  _rl="$DIAG_OUTDIR/asb_recorder_run.txt"
  rm -f "$_rl" 2>/dev/null
  if [ -s "$RUNLOG" ] || [ -s "$RECOVERY_LOG" ]; then
    {
      echo '# recorder run log (tail)'
      [ -r "$RUNLOG" ] && tail -n 60 "$RUNLOG" 2>/dev/null
      echo '# recovery notes (tail)'
      [ -r "$RECOVERY_LOG" ] && tail -n 20 "$RECOVERY_LOG" 2>/dev/null
    } | cut -c1-300 | grep -Eiv '([0-9a-f]{2}[:-]){5}[0-9a-f]{2}' > "$_rl" 2>/dev/null || true
    [ -s "$_rl" ] || rm -f "$_rl" 2>/dev/null
  fi
  _bl="$STATE_DIR/bundle.list"
  mkdir -p "$STATE_DIR" 2>/dev/null
  _bf="$_bo/ASB_logs_${_id}.tar.gz"
  _skip=0
  for _pass in all trim; do
    {
      echo asb_bundle.txt
      [ -s "$_rl" ] && echo asb_recorder_run.txt
      [ -n "$_d" ] && echo "${_d##*/}"
      [ -n "$_r" ] && echo "${_r##*/}"
      if [ -n "$_l" ]; then
        if [ "$_pass" = all ]; then
          (cd "$DIAG_OUTDIR" && find "${_l##*/}" -type f ! -name '*.tmp' ! -name '*.part' 2>/dev/null)
        else
          (cd "$DIAG_OUTDIR" && find "${_l##*/}" -type f ! -name '*.tmp' ! -name '*.part' -size -4096k 2>/dev/null)
        fi
      fi
    } > "$_bl" 2>/dev/null
    if [ "$_pass" = trim ]; then
      _all="$( (cd "$DIAG_OUTDIR" && find "${_l##*/}" -type f ! -name '*.tmp' ! -name '*.part' 2>/dev/null) | wc -l | tr -dc '0-9')"
      _kept="$(grep -c "^${_l##*/}/" "$_bl" 2>/dev/null | tr -dc '0-9')"
      _skip=$(( ${_all:-0} - ${_kept:-0} ))
      echo "trimmed_files=$_skip" >> "$_mf"
    fi
    _bf="$_bo/ASB_logs_${_id}.tar.gz"
    rm -f "$_bf.tmp" 2>/dev/null
    tar -czf "$_bf.tmp" -C "$DIAG_OUTDIR" -T "$_bl" >/dev/null 2>&1
    [ -s "$_bf.tmp" ] || tar -czf "$_bf.tmp" -C "$DIAG_OUTDIR" $(cat "$_bl") >/dev/null 2>&1
    if [ ! -s "$_bf.tmp" ]; then
      rm -f "$_bf.tmp" 2>/dev/null
      _bf="$_bo/ASB_logs_${_id}.tar"
      tar -cf "$_bf.tmp" -C "$DIAG_OUTDIR" -T "$_bl" >/dev/null 2>&1
    fi
    _bb="$(wc -c < "$_bf.tmp" 2>/dev/null | tr -dc '0-9')"
    case "$_bb" in ''|*[!0-9]*) _bb=0 ;; esac
    [ "$_bb" -gt 19000000 ] && [ -n "$_l" ] && [ "$_pass" = all ] && continue
    break
  done
  rm -f "$_mf" "$_bl" "$_rl" 2>/dev/null
  [ -s "$_bf.tmp" ] || { rm -f "$_bf.tmp" 2>/dev/null; echo 'error=bundle_failed'; return 6; }
  if [ "$_bb" -gt 19000000 ]; then
    rm -f "$_bf.tmp" 2>/dev/null
    echo 'error=too_big'; echo "bytes=$_bb"; return 7
  fi
  # tar validates the complete stream, including the gzip checksum. An
  # interrupted or truncated archive must not be offered as an attachment.
  case "$_bf" in
    *.tar.gz) tar -tzf "$_bf.tmp" >/dev/null 2>&1 ;;
    *.tar) tar -tf "$_bf.tmp" >/dev/null 2>&1 ;;
    *) false ;;
  esac || { rm -f "$_bf.tmp" 2>/dev/null; echo 'error=bundle_failed'; return 6; }
  mv -f "$_bf.tmp" "$_bf" 2>/dev/null || { rm -f "$_bf.tmp" 2>/dev/null; echo 'error=bundle_failed'; return 6; }
  mkdir -p "$STATE_DIR" 2>/dev/null
  { echo "key=$_key"; echo "id=$_id"; echo "path=$_bf"; } > "$_last" 2>/dev/null || true
  echo "path=$_bf"
  echo "id=$_id"
  echo "bytes=$_bb"
  [ -n "$_d" ] && echo "diag=${_d##*/}"
  [ -n "$_l" ] && echo "log=${_l##*/}"
  [ -n "$_r" ] && echo "report=${_r##*/}"
  [ "$_skip" -gt 0 ] && echo "trimmed_files=$_skip"
  echo 'status=saved'
  return 0
}

# Eternal log plan C9: the goal the tester picked for the recording (night, day, game, check).
# The recorder copies it into each new epoch; a running epoch gets it at once, so the report's
# "what to record next time" card reads the goal the tester has now, not the one at start.
set_capture_goal() {
  case "${1:-}" in night|day|game|check) ;; *) echo 'error=bad_goal'; return 64 ;; esac
  mkdir -p "$STATE_DIR" 2>/dev/null || { echo 'error=state_dir_failed'; return 7; }
  printf '%s\n' "$1" > "$STATE_DIR/capture_goal" 2>/dev/null || { echo 'error=write_failed'; return 7; }
  _scg_out="$(full_day_output_path 2>/dev/null || true)"
  [ -n "$_scg_out" ] && [ -d "$_scg_out" ] && printf 'goal=%s\n' "$1" > "$_scg_out/capture_goal.txt" 2>/dev/null
  echo "goal=$1"
  return 0
}

case "${1:-status}" in
  status) full_day_status ;;
  goal) set_capture_goal "${2:-}" ;;
  diag) write_diag ;;
  diag-start) diag_start ;;
  diag-status) diag_status ;;
  full-day) start_full_day ;;
  full-day-start) start_full_day 1 ;;
  full-day-stop) stop_full_day ;;
  full-day-resume) resume_full_day ;;
  full-day-revive) revive_full_day ;;
  bundle-check) bundle_check ;;
  bundle) bundle_logs ;;
  bundle-share) bundle_share "${2:-}" ;;
  install-id) install_id_cmd ;;
  install-id-reset) install_id_cmd reset ;;
  *) echo 'error=bad_action'; exit 64 ;;
esac
