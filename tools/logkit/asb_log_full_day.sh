#!/system/bin/sh
#

set -u
LK_SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)"
. "$LK_SCRIPT_DIR/_asb_logkit_common.sh"
# Codec / sample-rate timeline and the KRILIKD + KriZygisk stack timeline (owner request).
[ -r "$LK_SCRIPT_DIR/asb_log_stack.sh" ] && . "$LK_SCRIPT_DIR/asb_log_stack.sh"
[ -r "$LK_SCRIPT_DIR/../../runtime/asb_audio_activity.sh" ] && . "$LK_SCRIPT_DIR/../../runtime/asb_audio_activity.sh"

# Auto-detach so the session capture survives Termux closure / phone sleep.
if [ -t 0 ]; then
  if command -v setsid >/dev/null 2>&1; then
    if [ -z "${ASB_LOGKIT_DETACHED:-}" ]; then
      export ASB_LOGKIT_DETACHED=1
      echo "[autodetach] Re-launching detached for full-day capture"
      exec setsid sh "$0" "$@" </dev/null
    fi
  fi
fi

LK_SCENARIO="full_day"
LK_OUT_DIR="$(lk_resolve_outbase)/ASB/logs/asb_log_${LK_SCENARIO}_$$"
LK_HOURS="${1:-0}"
LK_MAX_SEC=$(( LK_HOURS * 3600 ))
LK_RESUME=0
# The folder is this capture's root when it holds a ledger, or battery rows if the ledger is
# gone: continue it. Between a rotation and the new ledger header there is neither for a minute
# or more (the probes and the "before" snapshot come first), and a restart in that window drops
# ASB_LK_EPOCH_ROTATED. The epoch store or the start stamp still proves the root then: the epoch
# has no rows yet, so it starts again in the same folder and the earlier epochs stay with it.
case "${ASB_LK_RESUME_DIR:-}" in
  */asb_log_full_day_*)
    if [ "$LK_MAX_SEC" -eq 0 ] && [ -d "$ASB_LK_RESUME_DIR" ]; then
      if [ "${ASB_LK_EPOCH_ROTATED:-0}" = 1 ]; then
        LK_OUT_DIR="$ASB_LK_RESUME_DIR"
      elif [ -f "$ASB_LK_RESUME_DIR/phase_ledger.tsv" ] || grep -q '^[0-9]' "$ASB_LK_RESUME_DIR/battery_trace.txt" 2>/dev/null; then
        LK_OUT_DIR="$ASB_LK_RESUME_DIR"
        LK_RESUME=1
      elif [ -s "$ASB_LK_RESUME_DIR/epoch_history.tsv" ] || [ -d "$ASB_LK_RESUME_DIR/epochs" ] || [ -f "$ASB_LK_RESUME_DIR/.capture_start_epoch" ]; then
        LK_OUT_DIR="$ASB_LK_RESUME_DIR"
      fi
    fi ;;
esac
LK_RESUME_FILE="${ASB_DEBUG_SUPPORT_RESUMEFILE:-}"
# Report-only threshold: a phase needs at least this much observed mobile RX+TX before
# it is listed as traffic context. This does not trigger a radio action or allocate drain.
LK_MOBILE_TRAFFIC_CONTEXT_MIN_MIB=32

# Debug WebUI starts this script behind an atomic lock directory. The recorder, not its
# short-lived launcher, owns the lock: publish our own PID only after the helper-provided
# token matches, and remove it only if the same PID still owns it. Direct terminal starts do
# not set these variables and retain their original behaviour.
LK_WEBUI_LOCKDIR="${ASB_DEBUG_SUPPORT_LOCKDIR:-}"
LK_WEBUI_LOCK_TOKEN="${ASB_DEBUG_SUPPORT_LOCK_TOKEN:-}"
LK_WEBUI_OUTPUTFILE="${LK_WEBUI_LOCKDIR:+$LK_WEBUI_LOCKDIR/output_dir}"
lk_webui_guard_claim() {
  [ -n "$LK_WEBUI_LOCKDIR" ] && [ -n "$LK_WEBUI_LOCK_TOKEN" ] || return 0
  [ -d "$LK_WEBUI_LOCKDIR" ] || return 1
  _lwg_token="$(cat "$LK_WEBUI_LOCKDIR/token" 2>/dev/null || true)"
  [ "$_lwg_token" = "$LK_WEBUI_LOCK_TOKEN" ] || return 1
  _lwg_tmp="$LK_WEBUI_LOCKDIR/pid.tmp.$$"
  printf '%s\n' "$$" > "$_lwg_tmp" 2>/dev/null || return 1
  mv -f "$_lwg_tmp" "$LK_WEBUI_LOCKDIR/pid" 2>/dev/null || { rm -f "$_lwg_tmp" 2>/dev/null || true; return 1; }
  return 0
}
lk_webui_guard_release() {
  [ -n "$LK_WEBUI_LOCKDIR" ] && [ -d "$LK_WEBUI_LOCKDIR" ] || return 0
  _lwg_pid="$(tr -dc '0-9' < "$LK_WEBUI_LOCKDIR/pid" 2>/dev/null || true)"
  [ "$_lwg_pid" = "$$" ] || return 0
  rm -rf "$LK_WEBUI_LOCKDIR" 2>/dev/null || true
}
lk_webui_guard_publish_output() {
  [ -n "$LK_WEBUI_OUTPUTFILE" ] || return 0
  [ -d "$LK_WEBUI_LOCKDIR" ] && [ -d "$LK_OUT_DIR" ] || return 1
  _lwo_tmp="${LK_WEBUI_OUTPUTFILE}.tmp.$$"
  printf '%s\n' "$LK_OUT_DIR" > "$_lwo_tmp" 2>/dev/null || return 1
  mv -f "$_lwo_tmp" "$LK_WEBUI_OUTPUTFILE" 2>/dev/null || { rm -f "$_lwo_tmp" 2>/dev/null || true; return 1; }
  return 0
}
# Claim before creating capture artefacts, so any observer sees a recorder PID rather than
# a transient launcher PID. A failed claim means a stale/mismatched caller and must exit.
lk_webui_guard_claim || { echo '[debug-webui] guard claim failed'; exit 2; }
LK_SNAPSHOT_S=3600          # full state snapshot every hour
# The report is cheap - awk over files already on disk - and it is what people actually
# read, so it no longer waits for the hourly snapshot it used to ride along with. A folder
# collected before the hour was up carried a report that ended an hour earlier: two
# screen-off phases with 21 and 16 MiB had closed since, and the traffic section was empty
# while the data for it sat in the same folder.
LK_REPORT_S=900             # the first interim report after 15 minutes, then every LK_REPORT_LATER_S
LK_REPORT_LATER_S=1800      # test6: a report took 22 s of a 13R; two an hour instead of four
# V67-test23: both long jobs are paced by what they cost on this phone. A 13R paid 25 s for each
# report and 53 s for each hourly snapshot, 953 of the recorder's 3351 s of CPU in 19 h; an OP15
# paid 7 and 20 s. The next one waits at least so many times its own length: the fast phones keep
# the 30 and 60 min above, a slow one gets them rarer, up to the ceiling. A stop still writes both.
LK_REPORT_PACE=200
LK_REPORT_MAX_S=5400
LK_SNAPSHOT_PACE=120
LK_SNAPSHOT_MAX_S=7200
LK_BSTATS_WINDOW_MIN=$(( LK_SNAPSHOT_S / 60 ))
export LK_BSTATS_WINDOW_MIN
LK_BSTATS_RESET="${ASB_LK_BSTATS_RESET:-0}"
export LK_BSTATS_RESET

# Phase-adaptive poll cadence (seconds)
LK_POLL_FAST=15             # gaming — catch user-visible transients
LK_POLL_NORMAL=45           # active / post-wake / visible charging
LK_POLL_SLOW=90             # uncharged sleep / idle — don't cost battery
# A debug recorder must not repeatedly wake a plugged-in, screen-off phone every 15 seconds.
# Charging-idle state has no interactive deadline, so 60 seconds preserves trend diagnostics
# while cutting dumpsys/sysfs collection opportunities by 75%. This is logkit-only; it never
# changes the installed governor, charge current, radio policy or Android suspend rules.
LK_POLL_CHARGING_IDLE=60
LK_POLL_S=$LK_POLL_NORMAL
# V67-test6: the recorder's own share of the phone. One screen-on tick takes 5-9 s on the
# phones in the field logs, and asbdiag there showed the recorder at 250-700 s of CPU an hour,
# 50-100 times the governor: the figures it records were partly its own load. The sleep after a
# tick is now at least LK_DUTY_REST times as long as the tick itself, up to the slow cadence
# (the normal one in a game), so the recorder stays near a tenth of the time on any phone.
# V67-test15: a twentieth. asbdiag on three phones still had the recorder at 315-378 s of CPU an
# hour, the largest ASB consumer and inside every drain figure it writes. With the factor alone
# nothing changed where a tick takes 9-12 s (8 x 12 s was already cut to the 90 s ceiling), so a
# screen-on tick may now rest until LK_HEAVY_GAP_S after it began. That stays under the 180 s the
# readers of the jank and throttle rows allow between two rows. A screen-off tick keeps the
# slow cadence as its ceiling; nearly all of them are short enough to rest the phase's own time.
LK_DUTY_REST=16
LK_HEAVY_GAP_S=150
LK_SLEEP_S=$LK_POLL_S

# Wakelock attribution snapshot cadence (kernel sources are cheap; app-side
# batterystats is heavier, so only at phase boundaries + hourly).
LK_WAKE_SNAP_S=900

LK_WAKELOCK_NAME="asb_logkit_$$"
LK_HAVE_WAKELOCK=0
LK_WAKE_LOCK_NODE="${ASB_LK_WAKE_LOCK:-/sys/power/wake_lock}"
LK_WAKE_UNLOCK_NODE="${ASB_LK_WAKE_UNLOCK:-/sys/power/wake_unlock}"
# V67-test15 (fleet 15R): asbdiag showed asb_logkit_<pid> held 7.3 h in one acquisition after its
# recorder had stopped writing rows - the bare name has no expiry, so a recorder that hangs or
# is killed inside a tick keeps the phone out of suspend until reboot. The tick lock now carries
# the timeout the finalize lock always had: the kernel drops it by itself LK_WL_NS after the
# last write, and the loop writes it again at each tick start and before its two long stages.
LK_WL_NS="${ASB_LK_WL_NS:-180000000000}"
# Own accounting of the recorder's wakelock (field log 16729: asb_logkit_16729 was among the
# top kernel holders in asbdiag, and no capture report said so). BOOTTIME centiseconds from
# /proc/uptime, summed per acquire/release; screen-off ticks separately. Kept in
# recorder_overhead.env so restarts and reboots inside the capture continue the totals.
LK_WL_T0=""; LK_WL_HELD_CS=0; LK_WL_OFF_HELD_CS=0; LK_WL_TICKS=0; LK_WL_OFF_TICKS=0; LK_WL_DEFERRED=0
LK_TICK_OFF=0
lk_wl_now_cs() {
  _wn=""; read -r _wn _wr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  case "$_wn" in *.*) _wf="${_wn#*.}0"; _wf="${_wf%"${_wf#??}"}"; _wn="${_wn%%.*}" ;; *) _wf=00 ;; esac
  case "$_wn$_wf" in ''|*[!0-9]*) echo 0; return 0 ;; esac
  echo $(( _wn * 100 + ${_wf#0} ))
}
# V67-test15: what a screen-on tick is made of, so the next change to the recorder is aimed at
# the step that costs. The loop marks each step it enters (lk_stage for the groups, lk_stage_mark
# for the collectors inside them); the BOOTTIME centiseconds between two marks go to the step
# that just ended. Only screen-on ticks count: the display keeps the phone awake there, so wall
# time is work time, while a screen-off tick may sleep between two marks. Kept in
# recorder_overhead.env as stage_<name>_cs next to stage_ticks (the ticks counted) and
# light_ticks; built-ins only, no process is started for it.
LK_STG_KEYS=""; LK_STG_NKEYS=0; LK_STG_CUR=""; LK_STG_T0=""; LK_STG_TICKS=0; LK_LIGHT_TICKS=0
lk_stage_account() {   # $1 = the step about to run, $2 = now in centiseconds
  _sa_prev="${LK_STG_CUR:-}"; _sa_t0="${LK_STG_T0:-}"
  LK_STG_CUR="$1"; LK_STG_T0="$2"
  [ -n "$_sa_prev" ] && [ -n "$_sa_t0" ] || return 0
  case "$_sa_prev" in sleep|wake) return 0 ;; esac
  [ "${LK_TICK_OFF:-0}" = 1 ] && return 0
  _sa_d=$(( $2 - _sa_t0 ))
  [ "$_sa_d" -gt 0 ] || return 0
  while :; do
    case "$_sa_prev" in
      *[!A-Za-z0-9_]*) _sa_h="${_sa_prev%%[!A-Za-z0-9_]*}"; _sa_prev="${_sa_h}_${_sa_prev#"$_sa_h"?}" ;;
      *) break ;;
    esac
  done
  case " ${LK_STG_KEYS:-} " in
    *" $_sa_prev "*) ;;
    *)
      [ "${LK_STG_NKEYS:-0}" -lt 48 ] || return 0
      LK_STG_KEYS="${LK_STG_KEYS:-} $_sa_prev"; LK_STG_NKEYS=$(( ${LK_STG_NKEYS:-0} + 1 )) ;;
  esac
  eval "LK_STG_V_$_sa_prev=\$(( \${LK_STG_V_$_sa_prev:-0} + _sa_d ))"
  return 0
}
lk_stage_mark() {
  _sm=""; read -r _sm _smr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  case "$_sm" in *.*) _smf="${_sm#*.}0"; _smf="${_smf%"${_smf#??}"}"; _sm="${_sm%%.*}" ;; *) _smf=00 ;; esac
  # No clock, no mark: a zero here would put the whole uptime into the next step's sum.
  case "$_sm" in ''|0|*[!0-9]*) return 0 ;; esac
  case "$_smf" in [0-9][0-9]) ;; *) return 0 ;; esac
  lk_stage_account "$1" $(( _sm * 100 + ${_smf#0} ))
}
# The recorder's own CPU, the children it has waited for included: utime + stime + cutime +
# cstime of /proc/<pid>/stat, in clock ticks (centiseconds). asbdiag had it at 315-378 s an hour
# and no capture report said so. Sets LK_CPU_NOW, empty when the file cannot be read.
LK_CPU_BASE=0; LK_CPU_START=0; LK_CPU_SINCE=""; LK_CPU_NOW=""
lk_self_cpu_cs() {
  LK_CPU_NOW=""
  _scl=""; read -r _scl 2>/dev/null < "${ASB_LK_SELF_STAT:-/proc/$$/stat}" || :
  case "$_scl" in *") "*) _scl="${_scl##*) }" ;; *) return 0 ;; esac
  set -- $_scl
  [ "$#" -ge 15 ] || return 0
  case "${12}${13}${14}${15}" in ''|*[!0-9]*) return 0 ;; esac
  LK_CPU_NOW=$(( ${12} + ${13} + ${14} + ${15} ))
  return 0
}
# The screen-off ticks' own share: their CPU, and the power and audio dumps they made. Their wall
# time says nothing (the phone sleeps between two steps); CPU ticks stand still in suspend.
LK_OFF_CPU_CS=0; LK_OFF_DUMPS=0; LK_OFF_CPU_T0=""
lk_off_cpu_end() {   # a screen-off tick ends, or the screen came on inside it
  [ -n "${LK_OFF_CPU_T0:-}" ] || return 0
  lk_self_cpu_cs
  [ -n "$LK_CPU_NOW" ] && [ "$LK_CPU_NOW" -ge "$LK_OFF_CPU_T0" ] && LK_OFF_CPU_CS=$(( ${LK_OFF_CPU_CS:-0} + LK_CPU_NOW - LK_OFF_CPU_T0 ))
  LK_OFF_CPU_T0=""
}
# Nothing can have started playing since the last audio dump: that dump (at most ten minutes
# old) had no player, no playback stream is running in the kernel, and this tick's power dump
# was read and lists no audio wakelock - sound that leaves no stream there (Bluetooth encoded in
# software) still holds one with the screen off. Then the dump, over 128 KB of it built by
# system_server, is left out. Any doubt makes the dump. The signature is read every time: on a
# phone without /proc/asound it compares two samples.
LK_AUDIO_DUMP_UP=""
lk_audio_quiet() {
  command -v asb_audio_sig >/dev/null 2>&1 || return 1
  asb_audio_sig
  [ "${LK_TICK_OFF:-0}" = 1 ] && [ "${LK_AUDIO_PLAY:-0}" = 0 ] && [ -n "$_aa_mode" ] && [ -z "$_aa_sig" ] || return 1
  [ "${LK_TICK_POWER_OK:-0}" = 1 ] && [ "${LK_TICK_WL_OK:-0}" = 1 ] || return 1
  case "${LK_TICK_WAKEFULNESS:-}" in Asleep|Dozing) ;; *) return 1 ;; esac
  case "${LK_TICK_WAKELOCKS:-}" in *[Aa]udio*) return 1 ;; esac
  _aqu=""; read -r _aqu _aqr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  _aqu="${_aqu%%.*}"
  case "$_aqu:${LK_AUDIO_DUMP_UP:-}" in :*|*:|*[!0-9:]*) return 1 ;; esac
  [ $(( _aqu - LK_AUDIO_DUMP_UP )) -lt "${LK_AUDIO_DUMP_MAX_S:-600}" ]
}
lk_audio_dump() {
  LK_AUDIO_DUMP_OK=0; LK_AUDIO_DUMP_UP=""
  _adu=""; read -r _adu _adr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  lk_sample_audio
  [ "$LK_AUDIO_DUMP_OK" = 1 ] && LK_AUDIO_DUMP_UP="${_adu%%.*}"
  [ "${LK_TICK_OFF:-0}" = 1 ] && LK_OFF_DUMPS=$(( ${LK_OFF_DUMPS:-0} + 1 ))
  return 0
}
# An epoch rotation re-executes this script in the same process: what the process had used up
# to here belongs to the epoch just archived.
if [ "${ASB_LK_EPOCH_ROTATED:-0}" = 1 ]; then lk_self_cpu_cs; LK_CPU_START="${LK_CPU_NOW:-0}"; fi
lk_recorder_overhead_load() {
  _rol="$LK_OUT_DIR/recorder_overhead.env"
  [ -s "$_rol" ] || return 0
  _rov() { _v="$(sed -n "s/^$1=//p" "$_rol" 2>/dev/null | head -n 1)"; case "$_v" in ''|*[!0-9]*) echo 0 ;; *) echo "$_v" ;; esac; }
  LK_WL_HELD_CS="$(_rov held_cs)"; LK_WL_OFF_HELD_CS="$(_rov screen_off_held_cs)"
  LK_WL_TICKS="$(_rov ticks)"; LK_WL_OFF_TICKS="$(_rov screen_off_ticks)"; LK_WL_DEFERRED="$(_rov deferred)"
  LK_WAKE_FALLBACKS="$(_rov wake_from_prop)"
  # test38: time spent in the 15-min report and the hourly snapshot (centiseconds, count):
  # the two heaviest steps, so a capture says what its own cost is made of.
  LK_REPORT_CS="$(_rov report_cs)"; LK_REPORT_N="$(_rov report_n)"
  LK_SNAP_CS="$(_rov snapshot_cs)"; LK_SNAP_N="$(_rov snapshot_n)"
  LK_STG_TICKS="$(_rov stage_ticks)"; LK_LIGHT_TICKS="$(_rov light_ticks)"
  LK_OFF_CPU_CS="$(_rov off_cpu_cs)"; LK_OFF_DUMPS="$(_rov off_dumps)"
  LK_CPU_BASE="$(_rov cpu_cs)"; LK_CPU_SINCE="$(_rov cpu_since)"
  LK_STG_KEYS=""; LK_STG_NKEYS=0
  while IFS='=' read -r _rsk _rsv; do
    case "$_rsk" in stage_?*_cs) _rsk="${_rsk#stage_}"; _rsk="${_rsk%_cs}" ;; *) continue ;; esac
    case "$_rsk" in *[!A-Za-z0-9_]*) continue ;; esac
    while :; do case "$_rsv" in 0?*) _rsv="${_rsv#0}" ;; *) break ;; esac; done
    case "$_rsv" in ''|*[!0-9]*) continue ;; esac
    [ "${#_rsv}" -le 9 ] && [ "$LK_STG_NKEYS" -lt 48 ] || continue
    case " $LK_STG_KEYS " in *" $_rsk "*) continue ;; esac
    eval "LK_STG_V_$_rsk=$_rsv"
    LK_STG_KEYS="$LK_STG_KEYS $_rsk"; LK_STG_NKEYS=$(( LK_STG_NKEYS + 1 ))
  done 2>/dev/null < "$_rol"
  return 0
}
lk_recorder_overhead_save() {
  [ -n "${LK_OUT_DIR:-}" ] && [ -d "$LK_OUT_DIR" ] || return 0
  _ros="$LK_OUT_DIR/recorder_overhead.env"
  _ros_node=absent; [ -w "$LK_WAKE_LOCK_NODE" ] && _ros_node=ok
  _ros_stg=""
  for _ros_k in ${LK_STG_KEYS:-}; do
    eval "_ros_v=\${LK_STG_V_$_ros_k:-0}"
    _ros_stg="$_ros_stg stage_${_ros_k}_cs=$_ros_v"
  done
  _ros_cpu="${LK_CPU_BASE:-0}"
  lk_self_cpu_cs
  [ -n "$LK_CPU_NOW" ] && [ "$LK_CPU_NOW" -ge "${LK_CPU_START:-0}" ] && _ros_cpu=$(( _ros_cpu + LK_CPU_NOW - ${LK_CPU_START:-0} ))
  case "${LK_CPU_SINCE:-0}" in ''|0|*[!0-9]*) LK_CPU_SINCE="$(date +%s 2>/dev/null)" ;; esac
  for _ros_k in "wakelock=$LK_WAKELOCK_NAME" "node=$_ros_node" "held_cs=$LK_WL_HELD_CS" "ticks=$LK_WL_TICKS" \
    "screen_off_ticks=$LK_WL_OFF_TICKS" "screen_off_held_cs=$LK_WL_OFF_HELD_CS" "deferred=$LK_WL_DEFERRED" \
    "wake_from_prop=${LK_WAKE_FALLBACKS:-0}" "report_cs=${LK_REPORT_CS:-0}" "report_n=${LK_REPORT_N:-0}" \
    "snapshot_cs=${LK_SNAP_CS:-0}" "snapshot_n=${LK_SNAP_N:-0}" \
    "stage_ticks=${LK_STG_TICKS:-0}" "light_ticks=${LK_LIGHT_TICKS:-0}" "cpu_cs=$_ros_cpu" "cpu_since=${LK_CPU_SINCE:-0}" \
    "off_cpu_cs=${LK_OFF_CPU_CS:-0}" "off_dumps=${LK_OFF_DUMPS:-0}" \
    $_ros_stg; do echo "$_ros_k"; done > "$_ros.tmp.$$" 2>/dev/null && lk_mv "$_ros.tmp.$$" "$_ros" 2>/dev/null || rm -f "$_ros.tmp.$$" 2>/dev/null
}
lk_wl_put() {
  echo "$1" > "$LK_WAKE_LOCK_NODE" 2>/dev/null
}
# Timed form first; the bare name only where the kernel refuses a timeout.
lk_wl_write() {
  lk_wl_put "$LK_WAKELOCK_NAME ${LK_WL_NS:-180000000000}" || lk_wl_put "$LK_WAKELOCK_NAME"
}
# Every call writes the lock again (that is what moves its expiry); the held time is counted
# from the first one after a release.
lk_wl_acquire() {
  [ -w "$LK_WAKE_LOCK_NODE" ] || return 0
  lk_wl_write || return 0
  LK_HAVE_WAKELOCK=1
  [ -n "$LK_WL_T0" ] || LK_WL_T0="$(lk_wl_now_cs)"
  return 0
}
# Push the expiry of a lock this tick already holds; never takes one (a screen-off tick has
# released it on purpose).
lk_wl_rearm() {
  [ "$LK_HAVE_WAKELOCK" = "1" ] && [ -w "$LK_WAKE_LOCK_NODE" ] && lk_wl_write
  return 0
}
lk_wl_release() {
  [ "$LK_HAVE_WAKELOCK" = "1" ] || return 0
  _wlt="$(lk_wl_now_cs)"
  if [ -n "$LK_WL_T0" ] && [ "$_wlt" -ge "$LK_WL_T0" ] 2>/dev/null; then
    LK_WL_HELD_CS=$(( LK_WL_HELD_CS + _wlt - LK_WL_T0 ))
    [ "${LK_TICK_OFF:-0}" = 1 ] && LK_WL_OFF_HELD_CS=$(( LK_WL_OFF_HELD_CS + _wlt - LK_WL_T0 ))
  fi
  LK_WL_T0=""
  # Inside a tick the totals are written once, at its end.
  [ "${1:-}" = tick ] || lk_recorder_overhead_save
  echo "$LK_WAKELOCK_NAME" > "$LK_WAKE_UNLOCK_NODE" 2>/dev/null && LK_HAVE_WAKELOCK=0
}

# One `dumpsys power` per tick. Phase detection, the display row and the live wakelock row each
# ran their own a few seconds apart - three binder dumps of system_server per tick, screen off
# included. Read once here, used by all three through LK_TICK_POWER_OK=1, cleared at the end
# of the tick so nothing outside the loop reads a stale copy.
LK_TICK_POWER_OK=0; LK_TICK_WAKEFULNESS=""; LK_TICK_WAKELOCKS=""
lk_tick_power_read() {
  LK_NL='
'
  LK_TICK_POWER_OK=0; LK_TICK_WAKEFULNESS=""; LK_TICK_WAKELOCKS=""; LK_TICK_WL_OK=0
  # L12: not through a shell variable. On the OP15 `dumpsys power` grew past 128 KB by 21:30 and
  # mksh has no printf builtin, so printing the dump from a variable exec'd toybox with one
  # argument over the kernel's per-argument limit: "Argument list too long" on every tick for
  # the rest of the night, wakefulness from the property fallback and no live wakelocks. It goes
  # into awk directly; a file in between was the dump written to shared storage on every tick.
  # One pass over the dump: the wakefulness, whether the "Wake Locks:" header is there (L12: a
  # dump without it is unreadable, not "nothing held"), then that section, 400 lines at most.
  LK_TICK_WAKELOCKS="$(lk_dumpsys power 2>/dev/null | awk '
    !w && /mWakefulness=/ { w = 1; W = $0; sub(/.*mWakefulness=/, "", W); sub(/ .*/, "", W) }
    b || /Wake Locks:/ { h = 1; if (n < 400) L[++n] = $0; b = !(b && $0 == "") }
    END { if (!NR) exit; print W; print h + 0; for (i = 1; i <= n; i++) print L[i] }')"
  [ -n "$LK_TICK_WAKELOCKS" ] || return 0
  LK_TICK_WAKEFULNESS="${LK_TICK_WAKELOCKS%%"$LK_NL"*}"; LK_TICK_WAKELOCKS="${LK_TICK_WAKELOCKS#*"$LK_NL"}"
  LK_TICK_WL_OK="${LK_TICK_WAKELOCKS%%"$LK_NL"*}"
  case "$LK_TICK_WAKELOCKS" in *"$LK_NL"*) LK_TICK_WAKELOCKS="${LK_TICK_WAKELOCKS#*"$LK_NL"}" ;; *) LK_TICK_WAKELOCKS="" ;; esac
  [ "$LK_TICK_WL_OK" = 1 ] || LK_TICK_WL_OK=0
  if [ -z "$LK_TICK_WAKEFULNESS" ]; then
    LK_TICK_WAKEFULNESS="$(lk_wake_from_prop)"
    [ -z "$LK_TICK_WAKEFULNESS" ] || LK_WAKE_FALLBACKS=$((LK_WAKE_FALLBACKS + 1))
  fi
  LK_TICK_POWER_OK=1
}
# Per-tick caches end with the tick.
lk_tick_end() {
  LK_TICK_POWER_OK=0; LK_TICK_WAKEFULNESS=""; LK_TICK_WAKELOCKS=""
  LK_TICK_STATUS_OK=0; LK_TICK_STATUS_JSON=""
}

# ── phase detection ────────────────────────────────────────────────────────
LK_SCREEN_OFF_SINCE=0
LK_LAST_SCREEN="unknown"
LK_WOKE_AT=0
LK_PHASE_OUT=""
LK_GPU_HI=60
LK_GPU_LO=35
LK_GPU_ENTER=2
LK_GPU_EXIT=3
LK_GPU_HI_STREAK=0
LK_GPU_LO_STREAK=0
LK_IN_GAMING=0
LK_GPU_NOW=0

# Charging phase labels are telemetry, never a governor command. OxygenOS can briefly report
# Awake/Asleep transitions while a plugged-in screen is settling; recording each 15s flip made
# `charging_active` and `charging_idle` look like different workloads. Screen-on remains
# immediate, while active→idle must persist for this bounded window before the ledger changes.
LK_CHG_PHASE_STABLE=""
LK_CHG_IDLE_CANDIDATE_SINCE=0
LK_CHG_IDLE_DEBOUNCE_S="${ASB_LOGKIT_CHG_IDLE_DEBOUNCE_S:-45}"
LK_CHG_IDLE_COALESCED=0
LK_CHG_IDLE_SAMPLES=0
LK_CHG_IDLE_AUDIO_SAMPLES=0
LK_SCREENOFF_LONGEST_S=0
lk_stabilize_charging_phase() {
  _lscp="$1"; _lscn="$2"; LK_CHG_PHASE_OUT=""
  case "$_lscp" in charging_active|charging_idle) : ;; *)
    LK_CHG_PHASE_STABLE=""; LK_CHG_IDLE_CANDIDATE_SINCE=0; LK_CHG_PHASE_OUT="$_lscp"; return 0 ;;
  esac
  # First charging sample establishes context. A return to visible screen use is immediate.
  if [ -z "$LK_CHG_PHASE_STABLE" ] || [ "$_lscp" = "charging_active" ]; then
    LK_CHG_PHASE_STABLE="$_lscp"; LK_CHG_IDLE_CANDIDATE_SINCE=0; LK_CHG_PHASE_OUT="$_lscp"; return 0
  fi
  if [ "$_lscp" = "$LK_CHG_PHASE_STABLE" ]; then
    LK_CHG_IDLE_CANDIDATE_SINCE=0; LK_CHG_PHASE_OUT="$_lscp"; return 0
  fi
  # The only deferred edge is active→idle. Keep the currently visible phase until sleep is
  # sustained; this does not suppress sampling, thermal reads or any ASB policy write.
  [ "$LK_CHG_IDLE_CANDIDATE_SINCE" -gt 0 ] 2>/dev/null || LK_CHG_IDLE_CANDIDATE_SINCE="$_lscn"
  if [ $(( _lscn - LK_CHG_IDLE_CANDIDATE_SINCE )) -ge "$LK_CHG_IDLE_DEBOUNCE_S" ] 2>/dev/null; then
    LK_CHG_PHASE_STABLE="charging_idle"; LK_CHG_IDLE_CANDIDATE_SINCE=0; LK_CHG_PHASE_OUT=charging_idle
  else
    LK_CHG_IDLE_COALESCED=$((LK_CHG_IDLE_COALESCED + 1)); LK_CHG_PHASE_OUT="$LK_CHG_PHASE_STABLE"
  fi
}

# One row of wake_gpu_trace.tsv: seconds since the wake, max_pwrlevel, GPU load, ASB state,
# thermal cool-down, devfreq max_freq in MHz. A phone caps its GPU through one of the two
# ceiling nodes and leaves the other at the top, so both are kept. $1 = seconds, $2 = load.
lk_wake_gpu_row() {
  _wg="${ASB_LK_KGSL:-/sys/class/kgsl/kgsl-3d0}"
  _wl=""; { read -r _wl < "$_wg/max_pwrlevel"; } 2>/dev/null
  _wf=""; { read -r _wf < "$_wg/devfreq/max_freq"; } 2>/dev/null
  case "$_wf" in ''|*[!0-9]*) _wf="" ;; *) _wf=$((_wf / 1000000)) ;; esac
  # One awk, not a read loop: mksh reads a file byte by byte, and the state file is long enough
  # for that to cost more than a process, in the very second being measured.
  _ws="$(awk -F= '$1 == "state" { s = $2 } $1 == "thermal_cooldown" { c = $2; exit }
    END { printf "%s\t%s", s, c }' "${ASB_LK_STATE_FILE:-/dev/.asb/state}" 2>/dev/null)"
  [ -n "$_ws" ] || _ws="$(printf '\t')"
  printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$_wl" "$2" "$_ws" "$_wf" >> "$LK_OUT_DIR/wake_gpu_trace.tsv" 2>/dev/null || true
}

lk_sample_gpu_busy() {
  lk_rd "${LK_GPU_BUSY_NODE:-/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage}"; lk_digits "$LK_RV"; LK_GPU_NOW="$LK_RV"
  [ -z "$LK_GPU_NOW" ] && LK_GPU_NOW=0
  # Sample the GPU CEILING too, not only its load.
  #
  # A user reports the display dropping to a lower refresh rate for a few seconds after
  # waking the screen, then recovering. The module never writes a refresh-rate setting -
  # but it does clamp the GPU to 15% in DEEP_IDLE, and the state machine needs two
  # confirmations at a 2-second tick before it lifts that. If the compositor cannot hold
  # 120 Hz under the clamp, the system lowers the rate by itself.
  #
  # That is a reconstruction from the code, not a measurement. The capture records GPU
  # LOAD, which stays low either way, so it cannot tell a clamped GPU from an idle one.
  # The ceiling separates them: max_pwrlevel (higher means more restricted) on the phones that
  # are capped through it, devfreq max_freq on the others, where the level stays 0 for good.
  if [ -n "${LK_WAKE_AT:-}" ]; then
    lk_epoch; _wa=$(( LK_RV - LK_WAKE_AT ))
    if [ "$_wa" -ge 0 ] && [ "$_wa" -le 20 ]; then
      lk_wake_gpu_row "$_wa" "$LK_GPU_NOW"
    else
      LK_WAKE_AT=""
    fi
  fi
  export LK_GPU_NOW
}

# $1 = "scr" when the display is on.
#
# The screen state HAS to be part of the phase name. Measured over a full day, the
# display costs ~368 mA on this device (480 mA average with it on vs 112 mA off), which
# is several times what playback itself draws. Folding both into one "audio_spk" bucket
# meant its %/h figure mostly reported whether the screen happened to be on -- useless
# for judging what audio actually costs, which is the whole point of these phases.
# Screen-off audio is the clean signal; screen-on audio is kept separately rather than
# thrown away, because it is what the user actually experiences.
lk_audio_phase_name() {
  case "$LK_AUDIO_ROUTE" in
    bt|bt_le) _apn="audio_bt" ;;
    # The call link (HFP/SCO) carries a conversation, not playback: 29 minutes of VoIP calls
    # over a headset were booked as audio_bt_scr and read as media time with the screen on.
    bt_sco) _apn="call" ;;
    speaker)  _apn="audio_spk" ;;
    wired|usb) _apn="audio_wired" ;;
    *) _apn="audio" ;;
  esac
  [ "${1:-}" = "scr" ] && _apn="${_apn}_scr"
  echo "$_apn"
}

lk_game_hint_confirmed() {
  _lk_state="${ASB_LK_STATE_FILE:-/dev/.asb/state}"
  _lk_hint="$(grep -m1 '^app_hint=' "$_lk_state" 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
  _lk_inferred="$(grep -m1 '^app_hint_inferred=' "$_lk_state" 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
  # app_hint=4 can be inferred from GPU/heat. Only a package-table classification (explicit
  # provenance 0) may name a report phase "gaming"; an old/missing provenance is not proof.
  [ "${_lk_hint:-0}" -ge 4 ] 2>/dev/null && [ "${_lk_inferred:-1}" = "0" ]
}

lk_detect_phase() {
  _now="$1"
  # charging?
  lk_rd /sys/class/power_supply/battery/status; _cs="$LK_RV"
  # screen state via power manager - this tick's shared read when the loop made one
  if [ "${LK_TICK_POWER_OK:-0}" = 1 ]; then
    _scr="${LK_TICK_WAKEFULNESS:-}"
  else
    _scr=$(lk_dumpsys power 2>/dev/null | grep -m1 'mWakefulness=' | sed 's/.*mWakefulness=//;s/ .*//')
  fi
  [ -n "$_scr" ] || _scr="$(lk_wake_from_prop)"
  [ -z "$_scr" ] && _scr="$LK_LAST_SCREEN"
  # Record the first seconds after the screen comes on, at tick resolution.
  #
  # The per-phase summary averages over minutes, so a clamp that lasts four seconds
  # disappears into it entirely - the phase would read "GPU ceiling normal" because it
  # was normal for 99% of the phase. The complaint is specifically about the first few
  # seconds, so those need their own rows.
  if [ "${LK_SCR_PREV:-x}" != "$_scr" ]; then
    LK_SCR_PREV="$_scr"
    case "$_scr" in
      Awake|true)
        LK_WAKE_AT="$(date +%s 2>/dev/null)"
        # The first 20 seconds at 1 Hz, on request only (ASB_LK_WAKE_GPU_TRACE=1). It answered
        # its question: the governor wakes into an unclamped state, so a refresh rate that drops
        # for a few seconds after an unlock is not the module's ceiling. As a part of every
        # unlock it held the whole tick back by 20 seconds, the rows after the wake with it.
        # In the background for the same reason; an ordinary tick is too slow to show a ceiling
        # that lifts within seconds.
        if [ "${ASB_LK_WAKE_GPU_TRACE:-0}" = 1 ]; then
          (
            _wt=0
            while [ "$_wt" -lt 20 ]; do
              lk_rd "${LK_GPU_BUSY_NODE:-/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage}"; lk_digits "$LK_RV"; _wgb="$LK_RV"
              lk_wake_gpu_row "$_wt" "$_wgb"
              _wt=$(( _wt + 1 ))
              sleep 1
            done
          ) &
        fi
        ;;
    esac
  fi
  # screen-off duration tracking
  if [ "$_scr" = "Asleep" ] || [ "$_scr" = "Dozing" ]; then
    [ "$LK_SCREEN_OFF_SINCE" = "0" ] && LK_SCREEN_OFF_SINCE="$_now"
  else
    # The last moment the screen was seen on: a screen-off reading older than this belongs
    # to an earlier stretch (lk_capture_screenoff_class_row).
    LK_SCREEN_LAST_ON_TS="$_now"
    if [ "$LK_LAST_SCREEN" = "Asleep" ] || [ "$LK_LAST_SCREEN" = "Dozing" ]; then
      LK_WOKE_AT="$_now"            # just woke
    fi
    LK_SCREEN_OFF_SINCE=0
  fi
  LK_LAST_SCREEN="$_scr"
  _off_for=0
  [ "$LK_SCREEN_OFF_SINCE" != "0" ] && _off_for=$(( _now - LK_SCREEN_OFF_SINCE ))
  [ "$_off_for" -gt "$LK_SCREENOFF_LONGEST_S" ] 2>/dev/null && LK_SCREENOFF_LONGEST_S="$_off_for"

  # GPU busy + top-app cpu for gaming detection
  _gb="$LK_GPU_NOW"
  [ -z "$_gb" ] && _gb=0

  # charging branches - a charger online while battery protection holds the level counts
  # (fix148): the phone is not running on its battery then.
  case "$(lk_power_state "$_cs")" in
    charging|full|held)
      LK_IN_GAMING=0; LK_GPU_HI_STREAK=0; LK_GPU_LO_STREAK=0
      if [ "$_scr" = "Awake" ]; then _charge_phase="charging_active"; else _charge_phase="charging_idle"; fi
      lk_stabilize_charging_phase "$_charge_phase" "$_now"
      LK_PHASE_OUT="$LK_CHG_PHASE_OUT"
      return 0 ;;
  esac
  # screen off → sleep vs idle (sleep = off > 20 min)
  if [ "$_scr" = "Asleep" ] || [ "$_scr" = "Dozing" ]; then
    LK_IN_GAMING=0; LK_GPU_HI_STREAK=0; LK_GPU_LO_STREAK=0
    # Audio wins over idle, but not over a genuine night.
    #
    # This returned an audio phase for any screen-off playback, whatever the hour or the
    # duration. AudioMix legitimately holds a partial wakelock, so such a phase reads 99%
    # awake - and a night spent falling asleep to music was therefore classified as
    # audio_bt rather than sleep, with no sleep row in the report at all. The reader then
    # has no baseline to compare against, which is exactly the number these captures exist
    # to produce.
    #
    # Both facts matter, so keep both: past the sleep threshold the phase is named for the
    # night and the audio is recorded as an attribute of it. Short playback with the screen
    # off is unchanged - that really is an audio phase, not a night.
    if [ "$LK_AUDIO_PLAY" = "1" ]; then
      # A call on the headset's call link stays a call however long it runs: it is not a night.
      if [ "$_off_for" -ge 1200 ] 2>/dev/null && [ "$LK_AUDIO_ROUTE" != "bt_sco" ]; then
        LK_PHASE_AUDIO_NIGHT=1
        LK_PHASE_OUT="sleep"
      else
        LK_PHASE_AUDIO_NIGHT=0
        LK_PHASE_OUT="$(lk_audio_phase_name)"
      fi
      return 0
    fi
    LK_PHASE_AUDIO_NIGHT=0
    # Three bands, not two: a pause is not idle.
    #
    # Screen-off under 20 min was all called "idle", so the 40 seconds between putting the
    # phone down and picking it up again landed in the same column as an hour on a desk.
    # The CPU is still finishing what the last app started, so those samples carry
    # screen-on cost into a screen-off average - which is why the idle figure swung from
    # 0.90 %/h to 8.69 between two captures of the same phone, and why the wakelock list
    # for "idle" was full of *launch*.
    #
    # Under two minutes is a gap and is reported as one: still visible, because a phone
    # that never settles is worth seeing, just not averaged into the idle number.
    if [ "$_off_for" -ge 1200 ]; then
      LK_PHASE_OUT="sleep"
    elif [ "$_off_for" -lt 120 ]; then
      LK_PHASE_OUT="gap"
    else
      LK_PHASE_OUT="idle"
    fi
    return 0
  fi
  # screen on: gaming if GPU sustained high (hysteresis, not a single sample)
  if [ "$_gb" -ge "$LK_GPU_HI" ]; then
    LK_GPU_HI_STREAK=$(( LK_GPU_HI_STREAK + 1 )); LK_GPU_LO_STREAK=0
  elif [ "$_gb" -lt "$LK_GPU_LO" ]; then
    LK_GPU_LO_STREAK=$(( LK_GPU_LO_STREAK + 1 )); LK_GPU_HI_STREAK=0
  else
    LK_GPU_HI_STREAK=0; LK_GPU_LO_STREAK=0
  fi
  if [ "$LK_IN_GAMING" = "1" ]; then
    [ "$LK_GPU_LO_STREAK" -ge "$LK_GPU_EXIT" ] && LK_IN_GAMING=0
  else
    [ "$LK_GPU_HI_STREAK" -ge "$LK_GPU_ENTER" ] && LK_IN_GAMING=1
  fi
  # A GPU streak alone is not a game.
  #
  # This labelled any sustained GPU load as "gaming": video, maps, a scrolling feed with
  # heavy animation all reach the threshold. A capture was labelled with a 4-minute
  # gaming phase on a session where the user played nothing, and that phase then
  # carried its own temperature and drain figures into the report as if it were one.
  #
  # The governor publishes app_hint=4 both for package-table games and for an inferred
  # GPU/heat workload. The latter remains a useful native GAMING performance state, but it
  # is not evidence that the owner played a game. Only explicit package provenance names
  # this report phase; inference, an old governor and missing state all fall through.
  if [ "$LK_IN_GAMING" = "1" ] && lk_game_hint_confirmed; then
    LK_PHASE_OUT="gaming"; return 0
  fi
  if [ "$LK_AUDIO_PLAY" = "1" ]; then LK_PHASE_OUT="$(lk_audio_phase_name scr)"; return 0; fi
  # within 5 min of waking → post_wake (ASB ramp window of interest)
  if [ "$LK_WOKE_AT" != "0" ] && [ $(( _now - LK_WOKE_AT )) -le 300 ]; then
    LK_PHASE_OUT="post_wake"; return 0
  fi
  LK_PHASE_OUT="active"
  return 0
}

# Poll cadence per phase
# test38: the first hour after boot is the phone's busiest (app updates, sync, the boot
# itself) and the recorder resumes into it on its own (full_day_resume). A field capture from
# boot held the recorder's wakelock ~7.8 s of every 45 s screen-on tick there. Until uptime
# reaches an hour, the ordinary phases use the slow cadence; games and visible charging keep
# their fast one.
# V67-test6: visible charging takes the ordinary cadence. At 15 s it was a tick of 9 s after every
# 15 s of sleep on a 13R - most of that capture, on a phone already warm from the charger.
lk_poll_for_phase() {
  case "$1" in
    gaming)                 echo "$LK_POLL_FAST" ;;
    charging_active)        echo "$LK_POLL_NORMAL" ;;
    charging_idle)          echo "$LK_POLL_CHARGING_IDLE" ;;
    sleep|idle)             echo "$LK_POLL_SLOW" ;;
    *)
      _lpu=""; read -r _lpu _lpr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
      _lpu="${_lpu%%.*}"
      case "$_lpu" in ''|*[!0-9]*) _lpu=99999 ;; esac
      if [ "$_lpu" -lt "${LK_EARLY_BOOT_S:-3600}" ]; then echo "$LK_POLL_SLOW"; else echo "$LK_POLL_NORMAL"; fi ;;
  esac
}

# The sleep after a tick that took $2 centiseconds in phase $1 (LK_DUTY_REST above). $3, when
# the loop gives one, is the ceiling instead of the phase's own (lk_tick_plan).
lk_sleep_for_tick() {
  LK_SLEEP_S="$LK_POLL_S"
  case "$2" in ''|*[!0-9]*) return 0 ;; esac
  _lst=$(( $2 * LK_DUTY_REST / 100 )); _lsm="$LK_POLL_SLOW"
  [ "$1" = gaming ] && _lsm="$LK_POLL_NORMAL"
  case "${3:-}" in ''|*[!0-9]*) ;; *) _lsm="$3" ;; esac
  [ "$_lst" -le "$_lsm" ] || _lst="$_lsm"
  [ "$_lst" -le "$LK_SLEEP_S" ] || LK_SLEEP_S="$_lst"
  return 0
}

# V67-test15: light ticks. With the screen on and nothing changed, every second tick leaves out
# the three collectors that make system_server and audioserver work for the recorder - the
# audio dump, graphicsstats of every app and the AudioFlinger dump behind the DSP column - and
# keeps every row read from sysfs and /proc. "Nothing changed" is the phase, the audio state
# and the front app; a light tick never follows a light one, a phase change or a tick that
# began with the screen off, is never the tick that writes the report or the hourly snapshot,
# and the full collectors are never further apart than LK_HEAVY_GAP_S. A jank row then spans
# two ticks; no frame is lost, the counters are totals.
#
# The front app as a fingerprint: the pid list of the top-app cgroup, read with built-ins.
# Empty where the node cannot be read; nothing is ever skipped then.
lk_front_sig() {
  LK_FRONT_SIG=""
  _fsf="${ASB_LK_TOPAPP_PROCS:-/dev/cpuset/top-app/cgroup.procs}"
  [ -r "$_fsf" ] || _fsf=/dev/cpuctl/top-app/cgroup.procs
  [ -r "$_fsf" ] || return 0
  _fsn=0
  while [ "$_fsn" -lt 64 ] && read -r _fsp; do
    _fsn=$(( _fsn + 1 )); LK_FRONT_SIG="$LK_FRONT_SIG $_fsp"
  done 2>/dev/null < "$_fsf"
  return 0
}
# 0 when this tick ($1 = now) may be a light one. lk_front_sig has just run.
lk_light_tick_ok() {
  [ "${LK_LT_ARMED:-0}" = 1 ] || return 1
  [ "${LK_TICK_WAKEFULNESS:-}" = Awake ] || return 1
  [ -n "${LK_FRONT_SIG:-}" ] && [ "$LK_FRONT_SIG" = "${LK_LT_FRONT:-}" ] || return 1
  # A row with missed frames is waiting for its second (lk_smart_feedback_observe): the hint
  # to the governor is not made to wait a tick longer.
  [ "${LK_SF_STREAK:-0}" = 0 ] || return 1
  case "${LK_HEAVY_TS:-}" in ''|*[!0-9]*) return 1 ;; esac
  [ $(( $1 - LK_HEAVY_TS + ${LK_POLL_S:-45} )) -le "${LK_HEAVY_GAP_S:-150}" ]
}
# After a tick: what the next one may leave out and how long this one may rest.
#   $1 the tick's start (epoch)  $2 phase  $3 1 = it was a light tick
#   $4 1 = it began with the screen off  $5 1 = the phase changed  $6 its length, centiseconds
# With the screen on (games keep their own ceiling) the rest may run until LK_HEAVY_GAP_S after
# the last full tick began: past the slow cadence after a full tick, up to it after a light one.
lk_tick_plan() {
  LK_SLEEP_CAP=""; LK_REST_STEPS=0; LK_REST_MIN=0; LK_LT_ARMED=0
  [ "${LK_TICK_OFF:-0}" = 1 ] || LK_STG_TICKS=$(( ${LK_STG_TICKS:-0} + 1 ))
  _tp_on=0
  [ "${LK_TICK_OFF:-0}" != 1 ] && [ "${LK_LAST_SCREEN:-}" = Awake ] && [ "$2" != gaming ] && _tp_on=1
  [ "$_tp_on" = 1 ] && [ "$4" = 1 ] && lk_front_sig
  if [ "$3" = 1 ]; then
    LK_LIGHT_TICKS=$(( ${LK_LIGHT_TICKS:-0} + 1 ))
  else
    LK_HEAVY_TS="$1"
    _tp_au="${LK_AUDIO_PLAY:-0}|${LK_AUDIO_ROUTE:-}"
    if [ "$_tp_on" = 1 ] && [ "$4" != 1 ] && [ "$5" != 1 ] && [ "${LK_AUDIO_PLAY:-0}" != 1 ] && \
       [ "$_tp_au" = "${LK_LT_AUDIO:-}" ] && [ -n "${LK_FRONT_SIG:-}" ]; then
      LK_LT_ARMED=1; LK_LT_FRONT="$LK_FRONT_SIG"
    fi
    LK_LT_AUDIO="$_tp_au"
  fi
  [ "$_tp_on" = 1 ] || return 0
  case "${LK_HEAVY_TS:-}:$6" in *[!0-9:]*|:*|*:) return 0 ;; esac
  _tp_room=$(( ${LK_HEAVY_GAP_S:-150} - ($1 - LK_HEAVY_TS) - $6 / 100 ))
  if [ "$3" = 1 ]; then
    [ "$_tp_room" -ge 0 ] || _tp_room=0
    [ "$_tp_room" -le "$LK_POLL_SLOW" ] || _tp_room="$LK_POLL_SLOW"
  else
    [ "$_tp_room" -ge "$LK_POLL_SLOW" ] || _tp_room="$LK_POLL_SLOW"
  fi
  LK_SLEEP_CAP="$_tp_room"; LK_REST_STEPS=1
  # What the rule before this one gave (8 x the tick, up to the slow cadence): lk_rest_steps
  # never ends a rest sooner, so no phone samples more often than it did.
  LK_REST_MIN=$(( $6 * 8 / 100 ))
  [ "$LK_REST_MIN" -le "$LK_POLL_SLOW" ] || LK_REST_MIN="$LK_POLL_SLOW"
  return 0
}
# 0 when a long screen-on rest should end now: the display went off (the phase is about to
# change, and the recorder's sleep stands still once the phone suspends, so a rest left
# running would put the start of the night minutes late) or another app came to the front.
# The governor's state file answers with built-ins; the property only where it does not.
lk_rest_over() {
  _rx_s=""
  if [ -r "${ASB_LK_STATE_FILE:-/dev/.asb/state}" ]; then
    while IFS= read -r _rx_l; do
      case "$_rx_l" in screen=*) _rx_s="${_rx_l#screen=}"; break ;; esac
    done 2>/dev/null < "${ASB_LK_STATE_FILE:-/dev/.asb/state}"
  fi
  case "$_rx_s" in
    0) return 0 ;;
    1) ;;
    *) case "$(getprop debug.tracing.screen_state 2>/dev/null)" in 1|3|4) return 0 ;; esac ;;
  esac
  _rx_f="${LK_FRONT_SIG:-}"
  [ -n "$_rx_f" ] || return 1
  lk_front_sig
  [ -n "$LK_FRONT_SIG" ] && [ "$LK_FRONT_SIG" != "$_rx_f" ]
}
# A rest longer than the phase's own cadence is taken in steps of that cadence, with
# lk_rest_over asked between them once LK_REST_MIN has passed: the display going off and a new
# front app are seen about as soon as before the rests grew, and never by sampling more often
# than then. Leaves the last step to the loop's own sleep (LK_SLEEP_S).
lk_rest_steps() {
  LK_REST_FULL="$LK_SLEEP_S"
  [ "${LK_REST_STEPS:-0}" = 1 ] || return 0
  case "${LK_POLL_S:-}" in ''|0|*[!0-9]*) return 0 ;; esac
  _rs_n=0; _rs_t=0
  while [ "$LK_SLEEP_S" -gt "$LK_POLL_S" ] && [ "$_rs_n" -lt 12 ]; do
    _rs_n=$(( _rs_n + 1 ))
    sleep "$LK_POLL_S" &
    LK_SLEEP_PID=$!
    wait "$LK_SLEEP_PID" 2>/dev/null
    LK_SLEEP_PID=""
    LK_SLEEP_S=$(( LK_SLEEP_S - LK_POLL_S )); _rs_t=$(( _rs_t + LK_POLL_S ))
    if [ "$_rs_t" -ge "${LK_REST_MIN:-0}" ] && lk_rest_over; then LK_SLEEP_S=0; break; fi
  done
  return 0
}

# ── throttle detection ─────────────────────────────────────────────────────
# Prime is the LAST policy, not always policy6.
#
# policy6 is right on a 6+2 layout and does not exist on a 4-cluster one (policy0/2/5/7).
# The same assumption was fixed in the phase sampler earlier; this copy was missed, so on
# those devices the throttle column compared against an empty hwmax and reported 0 for
# every phase - "never throttled" on a phone that was throttling.
LK_PRIME_POL=""
for _pp in /sys/devices/system/cpu/cpufreq/policy*; do
  [ -d "$_pp" ] && LK_PRIME_POL="$_pp"
done
[ -n "$LK_PRIME_POL" ] || LK_PRIME_POL=/sys/devices/system/cpu/cpufreq/policy6
LK_P0_HWMAX=$(cat /sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq 2>/dev/null)
LK_P6_HWMAX=$(cat "$LK_PRIME_POL/cpuinfo_max_freq" 2>/dev/null)
lk_throttle_row() {
  _ph="$1"
  lk_state_fields desired_cpu_max0 desired_cpu_max_prime desired_cpu_maxp cap_writer shell_cpu_max0 shell_cpu_max_prime \
    requested_cpu_max0 requested_cpu_max_prime thermal_cooldown
  lk_rd /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq; _p0="$LK_RV"
  lk_rd "$LK_PRIME_POL/scaling_max_freq"; _p6="$LK_RV"
  _capped=0
  # Throttling means below what ASB ASKED for, not below hardware maximum.
  #
  # A battery or smart profile always caps under hwmax - that is its whole job - so
  # this counted every ordinary tick as throttled. A capture reports 51-53% throttle
  # in the active phases, which reads as "the phone spent half its time being held
  # back" when it only means "a profile was in effect".
  #
  # The interesting event is the cap landing BELOW the module's own request: that is
  # thermal or vendor intervention, the thing a capture is read to find. desired_* is
  # published for exactly this comparison.
  lk_digits "$LKV_desired_cpu_max0"; _d0="$LK_RV"
  # The prime's own request (fix126). desired_cpu_maxp is governor slot 1 - the prime on a
  # two-cluster SoC but a middle cluster on a 1+3+2+1 part (OP12, Ace 5) - and it was
  # compared with the LAST policy's ceiling here. Older governors only have the slot-1 key.
  lk_digits "$LKV_desired_cpu_max_prime"; _dp="$LK_RV"
  [ -n "$_dp" ] || { lk_digits "$LKV_desired_cpu_maxp"; _dp="$LK_RV"; }
  # fix182: in battery/balanced the shell writes the ceilings and desired_* is a rail the
  # writer never sends. An OP15 Battery day logged all 224 samples here - the shell's own
  # 1747200 prime under the unsent 1862400 - and the verdict called it foreign ownership.
  # There the reference is what the shell wrote, and it is also the "requested" value: a
  # live ceiling under it is somebody else's clamp.
  _cw="${LKV_cap_writer%%[!a-z]*}"
  _sh0=""; _shp=""
  if [ "$_cw" = "shell" ]; then
    lk_digits "$LKV_shell_cpu_max0"; _sh0="$LK_RV"
    lk_digits "$LKV_shell_cpu_max_prime"; _shp="$LK_RV"
    case "$_sh0" in ''|0) _d0="" ;; *) _d0="$_sh0" ;; esac
    case "$_shp" in ''|0) _dp="" ;; *) _dp="$_shp" ;; esac
  fi
  [ -n "$_p0" ] && [ -n "$_d0" ] && [ "$_p0" -lt "$_d0" ] 2>/dev/null && _capped=1
  [ -n "$_p6" ] && [ -n "$_dp" ] && [ "$_p6" -lt "$_dp" ] 2>/dev/null && _capped=1
  [ "$_capped" = "0" ] && return 0
  lk_epoch; _e="$LK_RV"
  lk_status_fields
  _temp="$LKJ_temp"; _surf="$LKJ_surface_hotspot"; _own="$LKJ_cap_owner"
  # Per cluster, who put the ceiling under the rail (fix126). cap_owner is one word for the
  # whole phone: the fix124 capture logged 20 minutes as owner=asb while the prime sat at a
  # 1632000 vendor ceiling under ASB's 1862400 request, and the main cores under ASB's own
  # thermal-budget trim - two different causes behind one label.
  lk_digits "$LKV_requested_cpu_max0"; _r0="$LK_RV"
  lk_digits "$LKV_requested_cpu_max_prime"; _rp="$LK_RV"
  [ "$_cw" = "shell" ] && { _r0="$_d0"; _rp="$_dp"; }
  _mb="$(lk_cap_cause "$_p0" "$_d0" "$_r0")"
  _pb="$(lk_cap_cause "$_p6" "$_dp" "$_rp")"
  # ASB's own boost-time registration with msm_performance is a second ceiling the kernel
  # also obeys (fix186). The governor flags a node it wrote itself (headroom reason own_cap);
  # a live ceiling equal to that node's value is then ASB's, not the vendor's.
  if [ "$LKJ_headroom_invalid_reason" = own_cap ]; then
    lk_digits "$LKJ_perf_cap_p0"; _pc0="$LK_RV"
    lk_digits "$LKJ_perf_cap_p6"; _pc6="$LK_RV"
    [ "$_mb" = vendor ] && [ -n "$_pc0" ] && [ "$_p0" = "$_pc0" ] && _mb=asb_msm
    [ "$_pb" = vendor ] && [ -n "$_pc6" ] && [ "$_p6" = "$_pc6" ] && _pb=asb_msm
  fi
  echo "${_e}|${_ph}|p0_max=${_p0}/${LK_P0_HWMAX}|p6_max=${_p6}/${LK_P6_HWMAX}|cpu_temp=${_temp}|surface=${_surf}|cap_owner=${_own}|main_by=${_mb}|prime_by=${_pb}|writer=${_cw:-asb}|req=${_d0:-0}/${_dp:-0}" >> "$LK_OUT_DIR/throttle_trace.txt"
  # Count it for the summary as well as the trace.
  #
  # LK_PH_THROTTLE was declared, reset per phase and printed - and incremented nowhere.
  # So every report from every device showed "throttle 0" in every phase while the trace
  # beside it held hundreds of capping events: 538 on one capture, 297 on another. Four
  # users read that column as "the module never throttles" and concluded the module was
  # doing nothing about the heat. The column was wrong, not the module.
  LK_PH_THROTTLE=$(( LK_PH_THROTTLE + 1 ))
  # Count the ticks where the screen-off cooldown clamp was holding.
  #
  # The clamp only engages on a night that started warm, so the question a capture has
  # to answer is not "is it on now" but "how much of that night did it cover". A count
  # per phase gives that directly: a sleep row with a high number is a night the module
  # actively cooled, and one with zero on a warm night means it never fired and the
  # threshold needs looking at.
  case "$LKV_thermal_cooldown" in
    1) LK_PH_COOLDOWN=$(( ${LK_PH_COOLDOWN:-0} + 1 )) ;;
  esac
}

# ── per-phase accounting ───────────────────────────────────────────────────
LK_CUR_PHASE=""
LK_PH_START=0
LK_PH_START_PCT=0
LK_PH_MAXCPU=0
# Discharge current, summed per sample. The percent column is quantised to whole points
# and lags, so on a short capture it can be out by a factor of two: a night trace with a
# 96 mA median was reported as 0.73 %/h, which is the arithmetic of ~44 mA. Current has
# no such step, so it is carried alongside and the two can be compared.
LK_PH_MASUM=0
LK_PH_MACNT=0
LK_PH_MAXSURF=0
LK_PH_MAXP6=0; LK_PH_SUMP6=0; LK_PH_CNTP6=0; LK_PH_SUMCPU=0; LK_PH_CNTCPU=0; LK_PH_SUMSURF=0; LK_PH_CNTSURF=0
LK_PH_GPUSUM=0
LK_PH_GPUCNT=0
LK_PH_THROTTLE=0
LK_PH_WAKEPEAK=0
LK_PH_START_UP=0

lk_uptime_s() {
  _us=""; read -r _us _usr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  _us="${_us%%.*}"; case "$_us" in ''|*[!0-9]*) _us=0 ;; esac
  echo "$_us"
}

# Seconds the phone has been awake since boot (CLOCK_MONOTONIC, "now at" in timer_list). It stands
# still during suspend like the recorder's own `sleep`, while /proc/uptime goes on. Sets _aw_s,
# empty when it cannot be read; the shell reads three lines, no process is started. Only the
# sleep stage needs it: every other one runs under a wakelock and cannot span a suspend.
lk_awake_read() {
  _aw_s=; _aw_n=0
  [ "$1" = sleep ] || return 0
  while [ "$_aw_n" -lt 6 ] && read -r _aw_a _aw_b _aw_v _aw_r; do
    _aw_n=$(( _aw_n + 1 ))
    [ "$_aw_a $_aw_b" = "now at" ] || continue
    case "$_aw_v" in ''|*[!0-9]*) ;; *) _aw_s="${_aw_v%?????????}"; [ "$_aw_s" != "$_aw_v" ] || _aw_s= ;; esac
    break
  done 2>/dev/null < "${ASB_LK_TIMER_FILE:-/proc/timer_list}" || :
}

# Process liveness is not capture progress. Publish an atomic monotonic heartbeat in the
# existing recorder loop, plus the stage about to run. If a binder call or snapshot blocks,
# the file deliberately stops advancing and its stage names the last operation entered.
# There is no heartbeat daemon and no wall-clock freshness decision across a reboot.
LK_CLK_EPOCH=0; LK_CLK_UP=0
# $1 = the epoch the loop has just read, tied to the uptime of the same moment.
lk_clock_set() {
  _cku=""; read -r _cku _ckr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  _cku="${_cku%%.*}"
  case "$_cku:$1" in :*|*:|*[!0-9:]*) LK_CLK_UP=0 ;; *) LK_CLK_UP="$_cku"; LK_CLK_EPOCH="$1" ;; esac
}
# The time now, from the loop's clock read plus the uptime since: no process.
lk_clock_now() {
  _ckn=""; read -r _ckn _ckr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  _ckn="${_ckn%%.*}"
  case "$_ckn:${LK_CLK_UP:-0}" in :*|*:0|*[!0-9:]*) LK_RV="$(date +%s)"; return 0 ;; esac
  if [ "$_ckn" -ge "$LK_CLK_UP" ]; then LK_RV=$(( LK_CLK_EPOCH + _ckn - LK_CLK_UP )); else LK_RV="$(date +%s)"; fi
}
lk_stage() {
  [ -n "${LK_OUT_DIR:-}" ] && [ -d "$LK_OUT_DIR" ] || return 0
  _lhs_stage="${1:-unknown}"
  case "$_lhs_stage" in
    *[!A-Za-z0-9_:.-]*) _lhs_stage="$(printf '%s' "$_lhs_stage" | tr -d '\t|\r\n' | cut -c1-80)" ;;
    *) [ "${#_lhs_stage}" -le 80 ] || _lhs_stage="$(printf '%s' "$_lhs_stage" | cut -c1-80)" ;;
  esac
  _lhs_file="$LK_OUT_DIR/recorder_heartbeat.env"
  _lhs_tmp="$_lhs_file.tmp.$$"
  if [ -z "${LK_HB_BOOT_ID:-}" ]; then
    LK_HB_BOOT_ID="${ASB_DEBUG_SUPPORT_BOOT_ID:-}"
    [ -n "$LK_HB_BOOT_ID" ] || LK_HB_BOOT_ID="$(cat "${ASB_LK_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}" 2>/dev/null | tr -d ' \r\n')"
    [ -n "$LK_HB_BOOT_ID" ] || LK_HB_BOOT_ID=unknown
  fi
  _lhs_up=0
  read -r _lhs_up _lhs_rest 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  _lhs_f=00
  case "$_lhs_up" in *.*) _lhs_f="${_lhs_up#*.}0"; _lhs_f="${_lhs_f%"${_lhs_f#??}"}" ;; esac
  _lhs_up="${_lhs_up%%.*}"
  case "$_lhs_up" in ''|*[!0-9]*) _lhs_up=0 ;; esac
  # The stage sums (lk_stage_account). A dumpsys mark comes from inside a collector, often from
  # a subshell, so it does not split the sums; the loop's own marks do.
  if [ "$_lhs_up" -gt 0 ]; then
    case "$_lhs_stage:$_lhs_f" in dumpsys:*) ;; *:[0-9][0-9]) lk_stage_account "$_lhs_stage" $(( _lhs_up * 100 + ${_lhs_f#0} )) ;; esac
  fi
  lk_awake_read "$_lhs_stage"
  # A dozen stages per tick: the epoch comes from the loop's own clock read plus the seconds
  # since (/proc/uptime counts suspend too), and the text is one built-in echo.
  if [ "${LK_CLK_UP:-0}" -gt 0 ] && [ "$_lhs_up" -ge "$LK_CLK_UP" ]; then
    _lhs_ep=$(( LK_CLK_EPOCH + _lhs_up - LK_CLK_UP ))
  else
    lk_epoch; _lhs_ep="${LK_RV:-0}"
  fi
  echo "schema=1
pid=$$
epoch=$_lhs_ep
mono=$_lhs_up
tick=${LK_TICK_COUNT:-0}
poll_s=${LK_SLEEP_S:-${LK_POLL_S:-45}}
stage=${_lhs_stage:-unknown}
boot_id=$LK_HB_BOOT_ID${_aw_s:+
awake=$_aw_s}" > "$_lhs_tmp" 2>/dev/null && lk_mv "$_lhs_tmp" "$_lhs_file" 2>/dev/null || rm -f "$_lhs_tmp" 2>/dev/null || true
}

lk_mono_s() {
  lk_awake_read sleep
  echo "${_aw_s:--1}"
}

# V67-test15: values that came through `read ... <<EOF`. A here-document needs a temp file; in
# the owner's capture of 24.12 the shell stopped getting one at 18:18 and every such read kept
# the values of that second for the next two hours - 401 MB of mobile traffic reported against
# 959 MB, and nine ledger rows with one drain figure. Command substitution has no temp file and
# assigns every time: lk_pair puts the two blank-separated values of $1 into LK_F1 / LK_F2,
# empty where there is none, so a failed command gives an empty cell and never an old one.
lk_pair() {
  LK_F1="${1%% *}"; LK_F2=""
  case "$1" in *' '*) LK_F2="${1#* }"; LK_F2="${LK_F2%% *}" ;; esac
  return 0
}
# A value its command always prints came back empty. Said in the capture (recorder_faults.txt,
# and a recorder_fault line in the report) instead of a number nobody measured; the first 40
# of a run in full, the rest only counted.
lk_recorder_fault() {
  LK_FAULT_N=$(( ${LK_FAULT_N:-0} + 1 ))
  [ -n "${LK_OUT_DIR:-}" ] && [ -d "$LK_OUT_DIR" ] || return 0
  [ "$LK_FAULT_N" -le 40 ] || return 0
  echo "$(date +%s 2>/dev/null)|$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)|recorder_fault|what=${1:-unknown}|phase=${LK_CUR_PHASE:-}|tick=${LK_TICK_COUNT:-0}" \
    >> "$LK_OUT_DIR/recorder_faults.txt" 2>/dev/null
  return 0
}
# What the recorder's own shell printed, its errors included, next to the data it explains: the
# fleet bundle carried this tail and the helper's recovery notes (asb_recorder_run.txt) and a
# capture folder sent on its own did not, so nothing in the owner's archive said why those
# reads had failed. Same bounds as there. Only for a recorder started by the helper, which
# names both files.
lk_runlog_tail() {
  _rt_src="${ASB_DEBUG_SUPPORT_RUNLOG:-}"; _rt_rec="${ASB_DEBUG_SUPPORT_RECOVERY_LOG:-}"
  [ -n "$_rt_src" ] && [ -s "$_rt_src" ] || return 0
  [ -n "${LK_OUT_DIR:-}" ] && [ -d "$LK_OUT_DIR" ] || return 0
  _rt_out="$LK_OUT_DIR/asb_recorder_run.txt"
  {
    echo "# recorder run log (tail)"
    tail -n 60 "$_rt_src" 2>/dev/null
    if [ -n "$_rt_rec" ] && [ -s "$_rt_rec" ]; then
      echo "# recovery notes (tail)"
      tail -n 20 "$_rt_rec" 2>/dev/null
    fi
  } | cut -c1-300 | grep -Eiv '([0-9a-f]{2}[:-]){5}[0-9a-f]{2}' > "$_rt_out.tmp.$$" 2>/dev/null
  if [ -s "$_rt_out.tmp.$$" ]; then mv -f "$_rt_out.tmp.$$" "$_rt_out" 2>/dev/null; else rm -f "$_rt_out.tmp.$$" 2>/dev/null; fi
  return 0
}
# Report lines under the overhead line: the recorder's CPU and what a screen-on tick is made
# of (recorder_overhead.env), then the reads that returned nothing, when there were any.
lk_recorder_cost_lines() {
  _rc_f="$LK_OUT_DIR/recorder_overhead.env"
  [ -s "$_rc_f" ] && awk -F= -v now="$(date +%s)" '
    { v[$1] = $2 }
    /^stage_.*_cs=/ { k = $1; sub(/^stage_/, "", k); sub(/_cs$/, "", k); st[k] = $2 + 0 }
    END {
      if (v["cpu_cs"] + 0 > 0 && v["cpu_since"] + 0 > 0 && now - v["cpu_since"] >= 600)
        printf "recorder cost: %d s of CPU in %.1f h of recording, children included (%.0f s an hour) - inside every drain figure of this capture\n",
          v["cpu_cs"] / 100, (now - v["cpu_since"]) / 3600, v["cpu_cs"] * 36 / (now - v["cpu_since"])
      n = v["stage_ticks"] + 0
      if (n < 1) exit
      out = ""
      for (i = 0; i < 8; i++) {
        b = ""; for (k in st) if (!(k in done) && (b == "" || st[k] > st[b])) b = k
        if (b == "" || st[b] <= 0) break
        done[b] = 1
        out = out sprintf("%s%s %.2f", (out == "" ? "" : ", "), b, st[b] / 100 / n)
      }
      if (out != "") printf "recorder stages: s per screen-on tick over %d ticks (%d of them light): %s\n", n, v["light_ticks"] + 0, out
    }' "$_rc_f" 2>/dev/null
  _rc_q="$LK_OUT_DIR/recorder_faults.txt"
  [ -s "$_rc_q" ] && awk -F'|' '
    $3 == "recorder_fault" { n++; w = $4; sub(/^what=/, "", w); c[w]++; if (first == "") first = $2; last = $2 }
    END {
      if (!n) exit
      s = ""; for (w in c) s = s sprintf("%s%s x%d", (s == "" ? "" : ", "), w, c[w])
      printf "recorder_fault: %d%s read(s) returned nothing (%s), %s .. %s - those cells are empty or 0 in the rows of that time, not measured\n", n, (n >= 40 ? " or more" : ""), s, first, last
    }' "$_rc_q" 2>/dev/null
  return 0
}

# Same summed counter as the battery trace (lk_mobile_bytes), so the phase table and the
# trace agree on how much mobile traffic a phase carried.
lk_phase_rmnet_bytes() {
  lk_mobile_bytes
}

# Component context at phase boundaries, never a per-poll worker and never a causal
# attribution. Only Android's resumed/focused component is recorded; no account, intent,
# extras, title or other activity payload enters the capture.
lk_activity_component() {
  lk_dumpsys activity activities 2>/dev/null | awk '
    /topResumedActivity=/ {
      for (i = 1; i <= NF; i++) if ($i ~ /^[A-Za-z0-9_.]+\/[A-Za-z0-9_.$-]+$/ && length($i) <= 255) { print $i; exit }
    }
    /mCurrentFocus=/ {
      for (i = 1; i <= NF; i++) if ($i ~ /^[A-Za-z0-9_.]+\/[A-Za-z0-9_.$-]+$/ && length($i) <= 255) { print $i; exit }
    }'
}

# ── phase drain from the fuel gauge's charge counter ──────────────────────────
#
# The phase mA column was the mean of current_now samples, and those exist only while the
# recorder is awake: a night at 0.75 %/h (field log 16729) read 261 mA - the cost of the
# moments the phone was up, not of the night - and the gauge's own scale (x0.38 on that
# phone) was ignored on top. The charge counter integrates in the gauge, through suspend, so
# its change over the phase's BOOTTIME span is the phase's average drain. Order of sources:
# charge_counter (cc) > battery % x capacity (soc) > sampled current_now (sampled), each
# recorded as such; the sampled mean stays in column 13 as context only.
LK_BAT_DIR="${ASB_LK_BATTERY_DIR:-/sys/class/power_supply/battery}"
# Usable capacity in mAh: charge_full, else charge_full_design (uAh above 100000). Nothing when
# neither is in a plausible range for a phone battery.
lk_battery_full_mah() {
  for _bfn in charge_full charge_full_design; do
    lk_rd "$LK_BAT_DIR/$_bfn"; lk_digits "$LK_RV"; _bfv="$LK_RV"
    [ -n "$_bfv" ] || continue
    [ "$_bfv" -ge 100000 ] 2>/dev/null && _bfv=$(( _bfv / 1000 ))
    [ "$_bfv" -ge 800 ] 2>/dev/null && [ "$_bfv" -le 15000 ] 2>/dev/null && { echo "$_bfv"; return 0; }
  done
  return 1
}
# charge_counter in uAh, or nothing when absent or not sane. Most gauges report uAh, some mAh:
# the unit is told by magnitude against the capacity (a uAh counter above 2% of charge is many
# times the capacity in mAh), and the result must fit the battery (<= 130% of capacity) and,
# where the level is readable, sit within 25 points of it - a counter that disagrees with the
# gauge's own percentage by more is not a counter to measure with.
lk_battery_cc_uah() {
  lk_rd "$LK_BAT_DIR/charge_counter"; _ccr="$LK_RV"
  case "$_ccr" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_ccr" -gt 0 ] 2>/dev/null || return 1
  _ccf="$(lk_battery_full_mah)"
  if [ -n "$_ccf" ]; then
    if [ "$_ccr" -gt $(( _ccf * 2 )) ] 2>/dev/null; then _ccu="$_ccr"; else _ccu=$(( _ccr * 1000 )); fi
    [ "$_ccu" -le $(( _ccf * 1300 )) ] 2>/dev/null || return 1
    lk_rd "$LK_BAT_DIR/capacity"; _ccp="$LK_RV"
    case "$_ccp" in ''|*[!0-9]*) : ;; *)
      _ccd=$(( _ccu / (_ccf * 10) - _ccp )); [ "$_ccd" -lt 0 ] && _ccd=$(( -_ccd ))
      [ "$_ccd" -le 25 ] || return 1 ;;
    esac
  else
    if [ "$_ccr" -ge 100000 ] 2>/dev/null; then _ccu="$_ccr"
    elif [ "$_ccr" -le 15000 ] 2>/dev/null; then _ccu=$(( _ccr * 1000 ))
    else return 1; fi
  fi
  echo "$_ccu"
}
# stdout "drain_ma src" for the open phase: src cc | soc | sampled | chg (the counter rose -
# charge inside the phase, no discharge figure) | - (none). $1 end_pct, $2 BOOTTIME seconds,
# $3 sampled mean (column 13).
lk_phase_drain_ma() {
  _pd_end="$1"; _pd_s="$2"; _pd_samp="${3:-0}"
  _pd_cc="$(lk_battery_cc_uah)"
  if [ -n "${LK_PH_START_CC:-}" ] && [ -n "$_pd_cc" ] && [ "$_pd_s" -ge 60 ] 2>/dev/null; then
    _pd_d=$(( LK_PH_START_CC - _pd_cc ))
    if [ "$_pd_d" -gt 0 ]; then
      awk -v d="$_pd_d" -v s="$_pd_s" 'BEGIN { printf "%d cc\n", d * 3.6 / s + 0.5 }'; return 0
    elif [ "$_pd_d" -lt 0 ]; then
      echo "0 chg"; return 0
    fi
  fi
  _pd_cap="$(lk_battery_full_mah)"
  case "${LK_PH_START_PCT:-}:$_pd_end:$_pd_cap" in *[!0-9:]*|:*|*::*|*:) : ;; *)
    if [ "$(( LK_PH_START_PCT - _pd_end ))" -gt 0 ] && [ "$_pd_s" -gt 0 ] 2>/dev/null; then
      awk -v p="$(( LK_PH_START_PCT - _pd_end ))" -v c="$_pd_cap" -v s="$_pd_s" 'BEGIN { printf "%d soc\n", p * c * 36 / s + 0.5 }'; return 0
    fi ;;
  esac
  if [ "$_pd_samp" -gt 0 ] 2>/dev/null; then echo "$_pd_samp sampled"; return 0; fi
  echo "0 -"
}

lk_phase_ledger_row() {
  [ -z "$LK_CUR_PHASE" ] && return 1
  lk_rd "$LK_BAT_DIR/capacity"; _endpct="$LK_RV"
  lk_epoch; _end="$LK_RV"
  _upend=$(lk_uptime_s)
  lk_awake_read sleep; _monoend="${_aw_s:--1}"
  _gavg=0; [ "$LK_PH_GPUCNT" -gt 0 ] && _gavg=$(( LK_PH_GPUSUM / LK_PH_GPUCNT ))
  _elapsed=$(( _upend - LK_PH_START_UP ))
  _awake=-1
  if [ "$_elapsed" -gt 0 ] && [ "$LK_PH_START_MONO" -ge 0 ] 2>/dev/null && [ "$_monoend" -ge 0 ] 2>/dev/null; then
    _mono=$(( _monoend - LK_PH_START_MONO ))
    [ "$_mono" -lt 0 ] && _mono=0
    _awake=$(( _mono * 100 / _elapsed ))
    [ "$_awake" -gt 100 ] && _awake=100
  fi

  # Name who held the phone awake, for the phases where that is the whole question.
  #
  # A capture recorded gap at 43.7% awake and 236 mA, and the report said exactly that and
  # nothing more - the classifier labelled the phase but never named a culprit, so the only
  # honest reading was "something kept it up". The wakelock report exists but covers the
  # whole session, which is useless for a 25-minute window in the middle of it.
  #
  # Only for the screen-off phases: those are the ones where being awake is the anomaly.
  # dumpsys batterystats is heavy, so it runs once per screen-off phase close rather than
  # per tick (fix143: every such close, since each reading is the next one's baseline).
  # Mark a sleep phase that had audio playing through it.
  #
  # Without this the row is indistinguishable from a silent night, and its awake% - which
  # AudioMix legitimately pushes near 100 - looks like a defect instead of a playing
  # stream. One line in the notes file costs nothing and stops the next reader chasing it.
  if [ "${LK_PHASE_AUDIO_NIGHT:-0}" = "1" ] && [ "$LK_CUR_PHASE" = "sleep" ] && [ "${LK_PH_SNAPSHOT:-0}" != 1 ]; then
    printf 'phase=sleep note=audio_played_through awake=%s%%\n' "$_awake" \
      >> "$LK_OUT_DIR/phase_wakeholders.txt" 2>/dev/null || true
  fi

  # The relabel below (a "gap" that lasted minutes) is needed for the holder header too.
  _pl_name="$LK_CUR_PHASE"
  if [ "$_pl_name" = "gap" ]; then
    _pl_dur=$(( _end - LK_PH_START ))
    if   [ "$_pl_dur" -ge 1200 ] 2>/dev/null; then _pl_name="sleep"
    elif [ "$_pl_dur" -ge 120 ]  2>/dev/null; then _pl_name="idle"
    fi
  fi
  # Holders inside the phase (fix143) - only when it really closes. The interim report
  # snapshots the open phase too (LK_PH_SNAPSHOT=1): that ran two batterystats dumps and
  # appended a block for a phase still in progress - capture 26147 carried "phase=gap
  # awake=100% dur=2s" entries from it.
  if [ "${LK_PH_SNAPSHOT:-0}" != 1 ]; then
    case "$LK_CUR_PHASE" in
      gap|idle|sleep|audio|audio_bt|audio_spk|audio_wired|call)
        # One batterystats read per screen-off close: this phase's holders, and the baseline
        # for the next screen-off stretch (audio phases keep it current without printing).
        # The same dump carries the time Android itself spent in light and deep Doze.
        lk_dumpsys batterystats 2>/dev/null | lk_wh_app_parse "$LK_OUT_DIR/.doze_now" > "$LK_OUT_DIR/.wh_a_now" 2>/dev/null
        [ -f "$LK_OUT_DIR/doze_trace.tsv" ] || printf '# epoch\tphase\tdur_s\tlight_ms\tdeep_ms\tlight_n\tdeep_n\n' > "$LK_OUT_DIR/doze_trace.tsv"
        printf '%s %s %s %s\n' "$_end" "$_pl_name" "$_elapsed" "$(lk_doze_step "$LK_OUT_DIR/.doze_prev" "$LK_OUT_DIR/.doze_now" "$_elapsed")" \
          | tr ' ' '\t' >> "$LK_OUT_DIR/doze_trace.tsv"
        if [ -s "$LK_OUT_DIR/.doze_now" ]; then mv -f "$LK_OUT_DIR/.doze_now" "$LK_OUT_DIR/.doze_prev"
        else rm -f "$LK_OUT_DIR/.doze_now" "$LK_OUT_DIR/.doze_prev" 2>/dev/null; fi
        case "$LK_CUR_PHASE" in gap|idle|sleep) _wh_show=1 ;; *) _wh_show=0 ;; esac
        if [ "$_wh_show" = 1 ] && [ "$_awake" -gt 15 ] 2>/dev/null; then
          lk_wh_kernel_snap > "$LK_OUT_DIR/.wh_k_now" 2>/dev/null || rm -f "$LK_OUT_DIR/.wh_k_now"
          {
            printf 'phase=%s awake=%s%% dur=%ss  (time gained inside this phase)\n' "$_pl_name" "$_awake" "$_elapsed"
            if [ -s "$LK_OUT_DIR/.wh_a_prev" ] && [ -s "$LK_OUT_DIR/.wh_a_now" ]; then
              _wh_rows="$(lk_wh_delta "$LK_OUT_DIR/.wh_a_prev" "$LK_OUT_DIR/.wh_a_now" 3)"
              if [ -n "$_wh_rows" ]; then
                printf '%s\n' "$_wh_rows" | while IFS="$(printf '\t')" read -r _wv _wu _wt; do
                  printf '  app:    +%s  %s  (%s)\n' "$(lk_wh_fmt "$_wv")" "$_wt" "$_wu"
                done
              else
                echo "  app:    none held a wakelock for a second or more in this stretch"
              fi
            elif [ -s "$LK_OUT_DIR/.wh_a_now" ]; then
              # First screen-off close of the capture: no earlier reading to subtract.
              sort -t"$(printf '\t')" -k3,3nr "$LK_OUT_DIR/.wh_a_now" | head -3 \
                | while IFS="$(printf '\t')" read -r _wu _wt _wv; do
                    printf '  app:    %s  %s  (%s)  since Android'"'"'s last unplug - no earlier reading in this capture\n' "$(lk_wh_fmt "$_wv")" "$_wt" "$_wu"
                  done
            fi
            if [ -s "$LK_OUT_DIR/.wh_k_open" ] && [ -s "$LK_OUT_DIR/.wh_k_now" ]; then
              lk_wh_delta "$LK_OUT_DIR/.wh_k_open" "$LK_OUT_DIR/.wh_k_now" 3 \
                | while IFS="$(printf '\t')" read -r _wv _wn; do
                    printf '  kernel: +%s  %s\n' "$(lk_wh_fmt "$_wv")" "$_wn"
                  done
            fi
          } >> "$LK_OUT_DIR/phase_wakeholders.txt" 2>/dev/null || true
          rm -f "$LK_OUT_DIR/.wh_k_now" 2>/dev/null
        fi
        # No reading (dumpsys failed): drop the baseline rather than let the next step span two stretches.
        if [ -s "$LK_OUT_DIR/.wh_a_now" ]; then mv -f "$LK_OUT_DIR/.wh_a_now" "$LK_OUT_DIR/.wh_a_prev"
        else rm -f "$LK_OUT_DIR/.wh_a_now" "$LK_OUT_DIR/.wh_a_prev" 2>/dev/null; fi
        ;;
      charging_idle)
        # On the charger (fix148): batterystats counts no app wakelock there, but the kernel's
        # wakeup sources do - CPH2769 held "wired wakelock", the charger's own, through a
        # 209-minute battery-protection hold. Kernel holders only, no batterystats read.
        if [ "$_awake" -gt 15 ] 2>/dev/null && [ -s "$LK_OUT_DIR/.wh_k_open" ] \
           && lk_wh_kernel_snap > "$LK_OUT_DIR/.wh_k_now" 2>/dev/null; then
          {
            printf 'phase=charging_idle awake=%s%% dur=%ss  (time gained inside this phase; kernel only - batterystats counts no app wakelock on the charger)\n' "$_awake" "$_elapsed"
            lk_wh_delta "$LK_OUT_DIR/.wh_k_open" "$LK_OUT_DIR/.wh_k_now" 3 \
              | while IFS="$(printf '\t')" read -r _wv _wn; do
                  printf '  kernel: +%s  %s\n' "$(lk_wh_fmt "$_wv")" "$_wn"
                done
          } >> "$LK_OUT_DIR/phase_wakeholders.txt" 2>/dev/null || true
        fi
        rm -f "$LK_OUT_DIR/.wh_k_now" 2>/dev/null
        ;;
    esac
  fi
  _maavg=0
    # Blank the average when most readings were unusable.
    #
    # A CPH2691 capture returned 0 mA for 84 of 219 reads - the sensor is not exposed there.
    # The remaining sparse spikes averaged to 619 mA for a sleep phase that actually used
    # 0.82 %/h, roughly 40 mA. A wrong number that looks precise is worse than no number: it
    # gets quoted and reasoned from. Below half usable, report nothing and let pct/h speak.
    _macnt="${LK_PH_MACNT:-0}"
    if [ "${LK_PH_MASEEN:-0}" -gt 0 ] 2>/dev/null && \
       [ $(( _macnt * 2 )) -lt "${LK_PH_MASEEN:-0}" ] 2>/dev/null; then
      _macnt=0
    fi
  [ "$_macnt" -gt 0 ] 2>/dev/null && _maavg=$(( LK_PH_MASUM / _macnt ))
  lk_mobile_sum; _rmrx="$LK_F1"; _rmtx="$LK_F2"
  # No counter now or none at the phase's start: no traffic figure for this row (0), and said so.
  if [ -z "$_rmtx" ] || [ -z "${LK_PH_START_RMNET_TX:-}" ]; then
    lk_recorder_fault mobile_bytes
    _rmrx="${LK_PH_START_RMNET_RX:-0}"; _rmtx="${LK_PH_START_RMNET_TX:-0}"
  fi
  # Not $(( )): the byte counters exceed mksh's 32-bit arithmetic.
  lk_num2_sub "${_rmrx:-0}" "${LK_PH_START_RMNET_RX:-0}"; _drx="$LK_RV"
  lk_num2_sub "${_rmtx:-0}" "${LK_PH_START_RMNET_TX:-0}"; _dtx="$LK_RV"
  # Appended, never inserted: consumers index this file by column number, and a new
  # field in the middle would silently shift throttle into wakepeak everywhere.
  # Averages computed BEFORE the printf, not between its arguments.
  #
  # Placing assignments inside a line-continued argument list splits the command: the
  # first five fields printed and every column after them came out as 0. A whole
  # capture of phase data was lost that way, and the table still looked well-formed.
  _p6avg="$LK_PH_MAXP6"
  [ "${LK_PH_CNTP6:-0}" -gt 0 ] 2>/dev/null && \
    _p6avg=$(( LK_PH_SUMP6 / LK_PH_CNTP6 ))
    _cavg="$LK_PH_MAXCPU"; _savg="$LK_PH_MAXSURF"
    [ "${LK_PH_CNTCPU:-0}" -gt 0 ] 2>/dev/null && _cavg=$(( LK_PH_SUMCPU / LK_PH_CNTCPU ))
    [ "${LK_PH_CNTSURF:-0}" -gt 0 ] 2>/dev/null && _savg=$(( LK_PH_SUMSURF / LK_PH_CNTSURF ))
  # A "gap" that lasted minutes was not a gap.
  #
  # The label is assigned while the phase is open, from "screen has been off under 120 s".
  # If the phone then suspends, the poll loop stops with it and the phase keeps the label
  # it had at the last sample - so a screen-off stretch that ran for eight minutes of real
  # sleep was filed as a gap. One capture spent 24% of its time in eleven such phases, and
  # that time was missing from the sleep numbers while making "gap" look expensive.
  #
  # Relabel on close, by the duration the phase actually had, using the same thresholds
  # the live classifier uses.
  # (_pl_name: relabelled above, before the holders.)
  # Columns 17/18: the phase's drain and where it came from (see lk_phase_drain_ma).
  lk_pair "$(lk_phase_drain_ma "$_endpct" "$_elapsed" "$_maavg")"; _drain_ma="$LK_F1"; _drain_src="$LK_F2"
  [ -n "$_drain_src" ] || { lk_recorder_fault phase_drain; _drain_ma=0; _drain_src=-; }
  _plt="$LK_TAB"
  _plr="$_pl_name$_plt$LK_PH_START$_plt$_end$_plt$LK_PH_START_PCT$_plt$_endpct$_plt$_cavg$_plt$_savg$_plt$_p6avg$_plt$_gavg"
  _plr="$_plr$_plt$LK_PH_THROTTLE$_plt$LK_PH_WAKEPEAK$_plt$_awake$_plt$_maavg$_plt$_drx$_plt$_dtx"
  printf '%s\n' "$_plr$_plt${LK_PH_COOLDOWN:-0}$_plt${_drain_ma:-0}$_plt${_drain_src:--}"
  if [ "${LK_PH_SNAPSHOT:-0}" != 1 ]; then
    case "$_pl_name" in active|post_wake)
      case "$LK_PH_START_PCT:$_endpct" in *[!0-9:]*) ;; *)
        _act_drop=$((LK_PH_START_PCT - _endpct))
        if [ "$_elapsed" -ge 300 ] && [ "$_act_drop" -gt 0 ]; then
          _act_rate="$(awk -v d="$_act_drop" -v s="$_elapsed" 'BEGIN { printf "%.1f", d * 3600 / s }')"
          if awk -v r="$_act_rate" 'BEGIN { exit !(r >= 8.0) }'; then
            _act_end="$(lk_activity_component)"
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$_pl_name" "$LK_PH_START" "$_end" \
              "$_elapsed" "$_act_drop" "$_act_rate" "${LK_PH_ACTIVITY_START:-unknown}" "${_act_end:-unknown}" \
              >> "$LK_OUT_DIR/phase_activity.tsv" 2>/dev/null || true
          fi
        fi ;;
      esac ;;
    esac
  fi
  return 0
}

lk_phase_ledger_flush() {
  lk_phase_ledger_row >> "$LK_OUT_DIR/phase_ledger.tsv" 2>/dev/null || return 0
  rm -f "$LK_OUT_DIR/.phase_live.tsv" 2>/dev/null
  # Closed means closed: the final report asks for the open phase next, and got this one again -
  # a night of 430 min was printed as 860 min at half its real drain (24.12).
  LK_CUR_PHASE=""
}

lk_phase_ledger_live() {
  [ -n "${LK_CUR_PHASE:-}" ] || return 0
  LK_PH_SNAPSHOT=1
  if lk_phase_ledger_row > "$LK_OUT_DIR/.phase_live.tsv.tmp" 2>/dev/null; then
    lk_mv "$LK_OUT_DIR/.phase_live.tsv.tmp" "$LK_OUT_DIR/.phase_live.tsv" 2>/dev/null
  else
    rm -f "$LK_OUT_DIR/.phase_live.tsv.tmp" 2>/dev/null
  fi
  LK_PH_SNAPSHOT=0
}

lk_phase_ledger_snapshot_open() {
  true > "$LK_OUT_DIR/.phase_open.tsv"
  # A row for the interim report, not a close: no holders, no batterystats (fix143).
  LK_PH_SNAPSHOT=1
  lk_phase_ledger_row >> "$LK_OUT_DIR/.phase_open.tsv" 2>/dev/null || true
  LK_PH_SNAPSHOT=0
}

lk_phase_ledger_open() {
  LK_CUR_PHASE="$1"
  # Kernel wakeup sources at the start of a screen-off phase (fix143), for the holders at its close.
  case "$1" in
    gap|idle|sleep|charging_idle) lk_wh_kernel_snap > "$LK_OUT_DIR/.wh_k_open" 2>/dev/null || rm -f "$LK_OUT_DIR/.wh_k_open" ;;
    *) rm -f "$LK_OUT_DIR/.wh_k_open" 2>/dev/null ;;
  esac
  LK_PH_START=$(date +%s)
  LK_PH_START_UP=$(lk_uptime_s)
  LK_PH_START_MONO=$(lk_mono_s)
  LK_PH_START_PCT=$(cat "$LK_BAT_DIR/capacity" 2>/dev/null)
  LK_PH_START_CC="$(lk_battery_cc_uah)"
  LK_PH_ACTIVITY_START=""
  case "$1" in active|post_wake) LK_PH_ACTIVITY_START="$(lk_activity_component)" ;; esac
  LK_PH_MAXCPU=0; LK_PH_MAXSURF=0; LK_PH_MAXP6=0; LK_PH_SUMP6=0; LK_PH_CNTP6=0; LK_PH_SUMCPU=0; LK_PH_CNTCPU=0; LK_PH_SUMSURF=0; LK_PH_CNTSURF=0
  LK_PH_MASUM=0; LK_PH_MACNT=0; LK_PH_MASEEN=0; LK_PH_COOLDOWN=0
  lk_pair "$(lk_phase_rmnet_bytes)"; LK_PH_START_RMNET_RX="$LK_F1"; LK_PH_START_RMNET_TX="$LK_F2"
  LK_PH_GPUSUM=0; LK_PH_GPUCNT=0; LK_PH_THROTTLE=0; LK_PH_WAKEPEAK=0
}

lk_phase_ledger_accumulate() {
  lk_status_fields
  lk_digits "$LKJ_temp"; _temp="$LK_RV"
  lk_digits "$LKJ_surface_hotspot"; _surf="$LK_RV"
  # The governor's reading can be hours old (fix141): deep-idle economy skips the zones, so
  # capture 2830's sleep row read "cpuT 41 surfT 36" - mostly the 01:03 value, held for 7 h - while the
  # capture's own zone reads sat at 26-35 C. Older than two minutes: read the zones here.
  lk_digits "$LKJ_temp_read_epoch"; _tre="$LK_RV"
  # No governor reading at all - Stock (fix177): the phase table printed cpuT 0 and surfT -
  # for every phase of a Stock capture. The zones are read here instead, as for a stale one.
  if { [ -n "$_tre" ] && [ "$_tre" -gt 0 ] 2>/dev/null && lk_epoch && [ $(( LK_RV - _tre )) -gt 120 ] 2>/dev/null; } \
     || [ -z "$_temp" ]; then
    _dtp="$(lk_direct_temps "$LKJ_thermal_surface_zone")"
    _temp="${_dtp%%\|*}"; _surf=""
    case "$_dtp" in *'|'*) _surf="${_dtp#*\|}" ;; esac
  fi
  # The top cluster wherever it is: a hard-coded policy6 read nothing on a 4-cluster SoC
  # (SM8650 is policy0/2/5/7), and an OnePlus 12 capture printed p6MHz 0 for every phase.
  lk_rd "${LK_PRIME_POL:-/sys/devices/system/cpu/cpufreq/policy6}/scaling_cur_freq"; _p6="$LK_RV"
  # 0 means "no surface sensor found", not 0 degC: averaged in, it printed surfT 0 for
  # every phase on the same phone.
  [ "${_surf:-0}" -gt 0 ] 2>/dev/null || _surf=""
  _gb="$LK_GPU_NOW"
  # Accumulate means as well as peaks - the legend promises averages.
  #
  # The table header says "cpuT/surfT=average temps" and the code stored maxima, so a
  # phase that touched 57C once for a second reported 57C throughout. Peak and mean
  # answer different questions: peak says whether the phone got hot at all, mean says
  # whether it stayed hot - and the second is what a drain figure should be read against.
  [ -n "$_temp" ] && [ "$_temp" -gt "$LK_PH_MAXCPU" ] 2>/dev/null && LK_PH_MAXCPU=$_temp
  [ -n "$_surf" ] && [ "$_surf" -gt "$LK_PH_MAXSURF" ] 2>/dev/null && LK_PH_MAXSURF=$_surf
  case "$_temp" in ''|*[!0-9]*) : ;; *)
    LK_PH_SUMCPU=$(( ${LK_PH_SUMCPU:-0} + _temp )); LK_PH_CNTCPU=$(( ${LK_PH_CNTCPU:-0} + 1 )) ;;
  esac
  case "$_surf" in ''|*[!0-9]*) : ;; *)
    LK_PH_SUMSURF=$(( ${LK_PH_SUMSURF:-0} + _surf )); LK_PH_CNTSURF=$(( ${LK_PH_CNTSURF:-0} + 1 )) ;;
  esac
  # Duration-weighted average, not the phase peak.
  #
  # The peak is whatever the cluster touched once in the whole phase, so every row of the
  # table printed roughly the same number - 1731..1775 across phases at 40C and 57C alike.
  # Read literally that says the governor never lowers the prime cap, which is the
  # opposite of what it spends its time doing.
  #
  # The peak is kept alongside: a phase that briefly reached hardware max is worth seeing,
  # it just should not be the only number.
  [ -n "$_p6" ] && [ "$_p6" -gt "$LK_PH_MAXP6" ] 2>/dev/null && LK_PH_MAXP6=$_p6
  case "$_p6" in ''|*[!0-9]*) : ;; *)
    LK_PH_SUMP6=$(( ${LK_PH_SUMP6:-0} + _p6 ))
    LK_PH_CNTP6=$(( ${LK_PH_CNTP6:-0} + 1 ))
   ;;
  esac
  if [ -n "$_gb" ]; then LK_PH_GPUSUM=$(( LK_PH_GPUSUM + _gb )); LK_PH_GPUCNT=$(( LK_PH_GPUCNT + 1 )); fi
  # Discharge current only, and the sign convention decides which samples those are.
  #
  # I assumed negative meant discharge and took the absolute value, which folded charging
  # into the same average: a capture that included a charge session reported 5409 mA for
  # charging_idle and 1003 for idle, both meaningless. On this platform the sign is the
  # other way round - discharge is positive, charge is negative - so charging samples are
  # skipped outright rather than flipped. A phase that is entirely charging simply has no
  # current figure, which is honest: there is no discharge to report.
  lk_rd /sys/class/power_supply/battery/current_now; _ma="$LK_RV"
  case "$_ma" in ''|*[!0-9-]*) _ma='' ;; esac
  if [ -n "$_ma" ]; then
    [ "$_ma" -ge 100000 ] 2>/dev/null && _ma=$(( _ma / 1000 ))
    [ "$_ma" -le -100000 ] 2>/dev/null && _ma=$(( _ma / 1000 ))
    LK_PH_MASEEN=$(( ${LK_PH_MASEEN:-0} + 1 ))
    if [ "$_ma" -gt 0 ] && [ "$_ma" -lt 15000 ] 2>/dev/null; then
      LK_PH_MASUM=$(( LK_PH_MASUM + _ma )); LK_PH_MACNT=$(( LK_PH_MACNT + 1 ))
    fi
  fi
  # wake active peak
  _ksrc=/sys/kernel/debug/wakeup_sources
  [ -r "$_ksrc" ] || _ksrc=/d/wakeup_sources
  if [ -r "$_ksrc" ]; then
    _ka=$(awk -v self="$LK_WAKELOCK_NAME" 'NR>1 && $1!=self && $2>0 {n++} END{print n+0}' "$_ksrc" 2>/dev/null)
    [ -n "$_ka" ] && [ "$_ka" -gt "$LK_PH_WAKEPEAK" ] 2>/dev/null && LK_PH_WAKEPEAK=$_ka
  fi
}

# ── screen-off class observation ─────────────────────────────────────────────
# The runtime classifier already produces one read-only state record while the screen is off.
# Reuse it during the user-requested full-day capture; do not wake or probe another subsystem.
lk_screenoff_class_trace_header() {
  printf '# epoch|phase|class|awake_pct|window_min|bat_mA|reason|class_ts\n' > "$LK_OUT_DIR/screenoff_class_trace.tsv"
}

# One row per classifier OBSERVATION, not per recorder tick. The classifier
# (runtime/asb_screenoff_class.sh) writes once an hour of screen-off, stamped ts=; the row
# was re-copied on every tick, so one hourly reading became 5-10 rows, and after a wake the
# previous stretch's reading was copied into the next stretch until the classifier ran again
# (field log 16729: "12|38" rows from 02:23 still copied at 04:46 and 06:27). A row is now
# written when ts= changes and lies inside the current screen-off stretch - after the last tick
# that saw the screen on (or the capture start) and not in the future. class_ts is appended so
# column indexes 1-7 keep their meaning.
LK_SC_LAST_TS=""
LK_SCREEN_LAST_ON_TS=0
lk_capture_screenoff_class_row() {
  _sc_phase="${1:-}"
  # Only true screen-off phase labels may consume the classifier's state. The file remains
  # deliberately persistent after waking, so reading it for active/post_wake would be stale.
  case "$_sc_phase" in sleep|idle|gap|audio_bt|audio_spk|audio_wired|audio|call) : ;; *) return 0 ;; esac
  _sc_file="${ASB_LK_SCREENOFF_CLASS:-/dev/.asb/screenoff_class}"
  [ -r "$_sc_file" ] || return 0
  lk_kv_fields "$_sc_file" ts; lk_digits "$LKV_ts"; _sc_ts="$LK_RV"
  [ -n "$_sc_ts" ] || return 0
  if [ -z "${LK_SC_LAST_TS:-}" ]; then
    # A restarted recorder (same boot) must not copy the reading it already has.
    LK_SC_LAST_TS="$(awk -F'|' '!/^#/ && NF >= 8 { t = $8 } END { print t }' "$LK_OUT_DIR/screenoff_class_trace.tsv" 2>/dev/null | tr -dc '0-9')"
    [ -n "$LK_SC_LAST_TS" ] || LK_SC_LAST_TS=0
  fi
  [ "$_sc_ts" = "$LK_SC_LAST_TS" ] && return 0
  lk_epoch; _sc_now="$LK_RV"
  _sc_lo="${LK_SCREEN_LAST_ON_TS:-0}"
  [ "${_sc_lo:-0}" -gt 0 ] 2>/dev/null || _sc_lo="${LK_START_EPOCH:-0}"
  [ "$_sc_ts" -gt "${_sc_lo:-0}" ] 2>/dev/null && [ "$_sc_ts" -le "$_sc_now" ] 2>/dev/null || return 0
  _sc_values="$(awk -F= '
    /^class=/{c=$2}
    /^awake_pct=/{a=$2}
    /^window_min=/{w=$2}
    END{printf "%s|%s|%s", c,a,w}
  ' "$_sc_file" 2>/dev/null)"
  _sc_reason="$(sed -n 's/^reason=//p' "$_sc_file" 2>/dev/null | head -n 1 | tr '|' '/')"
  [ -n "$_sc_values" ] || return 0
  _sc_bma="$(tail -n 1 "$LK_OUT_DIR/battery_trace.txt" 2>/dev/null | cut -d'|' -f7)"
  case "$_sc_bma" in ''|*[!0-9-]*) _sc_bma='' ;; esac
  # Header order is epoch, phase, class, awake, window, battery current, reason, class_ts.
  printf '%s|%s|%s|%s|%s|%s\n' "$_sc_now" "$_sc_phase" "$_sc_values" "$_sc_bma" "$_sc_reason" "$_sc_ts" >> "$LK_OUT_DIR/screenoff_class_trace.tsv"
  LK_SC_LAST_TS="$_sc_ts"
}

lk_emit_screenoff_class_summary() {
  _sc_trace="$LK_OUT_DIR/screenoff_class_trace.tsv"
  [ -s "$_sc_trace" ] || return 0
  echo "===== SCREEN-OFF CLASS OBSERVATIONS ====="
  echo "class        samples cover_min avgAwake    avg_mA  latest observed reason"
  awk -F'|' '
    NR==1 {next}
    NF<7 {next}
    {
      # The classifier'"'"'s own time when the row carries it (class_ts), else the copy time.
      now=($8 ~ /^[0-9]+$/)?$8+0:$1+0; c=$3; aw=$4; win=$5; ma=$6; reason=$7
      if(c=="") next
      n[c]++
      if(aw ~ /^[0-9]+$/){aws[c]+=aw; awn[c]++}
      # Assign only the interval between two observations of the same class in the same
      # screen-off stretch (its measured window still growing), at most two hours - the
      # classifier observes once an hour. Gaps, wakes and transitions stay unassigned rather
      # than pretending to know their source; this is observed coverage, not a causal split.
      if(pc==c && pt>0 && now>pt && now-pt<=7200 && win ~ /^[0-9]+$/ && pw ~ /^[0-9]+$/ && win+0>pw+0) cov[c]+=now-pt
      pc=c; pt=now; pw=win; why[c]=reason
      if(ma ~ /^[0-9]+$/ && ma>0){mas[c]+=ma; man[c]++}
    }
    END{
      for(c in n){
        aa=(awn[c]>0)?aws[c]/awn[c]:-1; mm=(man[c]>0)?mas[c]/man[c]:-1
        aas=(aa>=0)?sprintf("%7.1f",aa):"      -"; mms=(mm>=0)?sprintf("%8.0f",mm):"       -"
        printf "%-12s %7d %9.1f %8s %9s  %s\n",c,n[c],cov[c]/60.0,aas,mms,why[c]
      }
    }
  ' "$_sc_trace" | sort
  echo "One sample per classifier observation (about hourly while the screen is off), not per recorder tick."
  echo "Coverage counts the time between two observations of the same class in one screen-off stretch (<=2 h)."
  echo "avg_mA is sampled discharge current only; it is not a percentage or causal energy allocation."
  echo "Use quiet as a valid night reference; media/network/noisy identify context to investigate."
  echo ""
}

# Compare two independent drain estimates only for sufficiently long discharge phases. Android
# capacity is integer-quantised and may lag, so a mismatch is a data-quality flag — never proof
# that a radio, app, ASB or any other source caused a given percentage of battery drain.
lk_emit_current_soc_consistency() {
  _cc_led="$LK_OUT_DIR/phase_ledger.tsv"
  echo "===== CURRENT / SOC CONSISTENCY (MEASUREMENT QUALITY) ====="
  [ -r "$_cc_led" ] || { echo "unavailable — phase ledger is absent."; echo ""; return 0; }
  _cc_cap="${LK_BATTERY_CAPACITY_MAH:-}"
  [ -n "$_cc_cap" ] || _cc_cap="$(lk_battery_full_mah 2>/dev/null)"
  case "$_cc_cap" in ''|*[!0-9]*) _cc_cap=0 ;; esac
  if [ "$_cc_cap" -lt 800 ] 2>/dev/null || [ "$_cc_cap" -gt 15000 ] 2>/dev/null; then
    echo "unavailable — usable battery charge_full capacity was not exposed."
    echo ""
    return 0
  fi
  echo "phase             dur_min  pct/h  current_pct/h  difference  source   verdict"
  # Per phase TYPE, summed over every discharging row of that type.
  #
  # One row per contiguous phase demanded 30 unbroken minutes, and real use alternates
  # every few minutes (video, a reply, video again): a capture with 161 min of
  # audio_spk_scr in 1-5 minute pieces printed "no comparable discharge phase" and the
  # section said nothing. Summing the pieces is the same arithmetic the per-phase table
  # uses for pct/h, so both figures stay on one basis. Charging pieces are left out.
  #
  # The current side is the gauge's charge counter over the phase (column 17 with source cc)
  # wherever it exists. Sampled current_now (column 13) is used only for a phase awake for
  # >= 90 % of its time: elsewhere the samples exist only for the moments the recorder was up,
  # and comparing that with the SOC rate raised CHECK high on every quiet night (field log
  # 16729: night 0.75 %/h against 261 sampled mA). A drain derived from % x capacity is the SOC
  # rate itself and is never compared with it.
  awk -F'\t' -v cap="$_cc_cap" '
    !/^#/ {
      ph=$1; dur=$3-$2; dp=$4-$5
      if(dur<=0 || dp<0) next
      if (NF>=18 && $18=="cc" && $17+0>0) { ma=$17+0; s="counter" }
      else if ($13+0>0 && $12 ~ /^[0-9]+$/ && $12+0>=90) { ma=$13+0; s="sampled" }
      else next
      D[ph]+=dur; DP[ph]+=dp; MA[ph]+=ma*dur
      if (!(ph in SRC)) SRC[ph]=s; else if (SRC[ph]!=s) SRC[ph]="mixed"
    }
    END {
      for (ph in D) {
        # 30 minutes and two whole SOC steps: below that one step dominates the rate.
        if (D[ph] < 1800 || DP[ph] < 2) continue
        soc=DP[ph]*3600.0/D[ph]; cur=(MA[ph]/D[ph])*100.0/cap
        hi=(soc>cur)?soc:cur; diff=(hi>0)?(100.0*((soc>cur)?soc-cur:cur-soc)/hi):0
        # Report the direction of disagreement without attributing a cause.
        verdict=(diff>30)?((cur<soc)?"CHECK low (>30%)":"CHECK high (>30%)"):"aligned"
        printf "%-17s %7.1f %6.2f %13.2f %9.1f%%  %-8s %s\n", ph,D[ph]/60.0,soc,cur,diff,SRC[ph],verdict
        n++
        r=(soc>0)?cur/soc:0; R+=r; if(n==1||r<RL)RL=r; if(n==1||r>RH)RH=r
      }
      if(n==0) print "no phase type with >=30 min of discharge and >=2 SOC steps and a counter (or >=90% awake) current in this capture."
      # A similar ratio across phases is an observation, not a calibrated correction.
      if (n>=2 && RL>0 && (RH-RL)/RL<=0.35 && (R/n<0.77 || R/n>1.3))
        printf "~scale: current_now reads x%.2f of the SOC-derived drain in every phase type (%.2f-%.2f) - inverse ratio %.1f; correlation alone does not establish a correction factor.\n", R/n, RL, RH, n/R
    }
  ' "$_cc_led" | sort | sed 's/^~scale: /scale: /'
  # The governor's own gauge check (fix179): it integrates current_now against the SOC drop
  # over screen-on windows. A CPH2747 read x0.35 over 61 windows - its gauge reports about a
  # third of the current - while the phase ratios above spread too widely to name a scale, so
  # every CHECK low was read as the modem drawing outside the gauge.
  _cc_cs="$(lk_state_kv current_scale_x100 2>/dev/null)"; _cc_cn="$(lk_state_kv current_scale_windows 2>/dev/null)"
  case "$_cc_cs:$_cc_cn" in
    *[!0-9:]*|:*|*:) : ;;
    *) if [ "$_cc_cn" -ge 10 ] && [ "$_cc_cs" -gt 0 ] && { [ "$_cc_cs" -lt 77 ] || [ "$_cc_cs" -gt 130 ]; }; then
         _cc_f=$(( (10000 / _cc_cs + 5) / 10 ))
         echo "governor's gauge check: on screen-on windows current_now integrates to x$(( _cc_cs / 100 )).$(printf '%02d' $(( _cc_cs % 100 ))) of the SOC-derived drain ($_cc_cn windows) - inverse ratio $(( _cc_f / 10 )).$(( _cc_f % 10 )); this is not a calibrated current correction"
       fi ;;
  esac
  echo "current_pct/h = source counter: the gauge's charge counter over the phase; source sampled: the mean of"
  echo "current_now samples, only for phases awake >=90% of the time; both over the reported charge_full capacity."
  echo "Phases without a counter that slept most of the time are not compared: their samples miss the suspend."
  echo "A CHECK result is a measurement-consistency warning, not causal energy attribution."
  echo "CHECK low/high compares the counter (or sampled) current and SOC-derived rates; it does not identify the cause."
  echo "Current sampling, gauge scale, capacity and quantized SOC can all affect the comparison."
  echo "pct/h is derived from SOC change and time; short intervals can have substantial quantization error."
  echo ""
}

# The ledger can contain several disjoint blocks with the same phase label. Map every raw
# battery sample to its concrete [start,end) phase interval before grouping it, rather than
# taking a median of per-row means. The final snapshot interval includes its endpoint, so an
# already-captured sample on an interim-report second is not needlessly dropped.
lk_emit_sampled_current_distribution() {
  _scd_ledger="${1:-$LK_OUT_DIR/phase_ledger.tsv}"
  _scd_trace="$LK_OUT_DIR/battery_trace.txt"
  echo "===== SAMPLED CURRENT DISTRIBUTION ====="
  [ -r "$_scd_ledger" ] && [ -r "$_scd_trace" ] || { echo "unavailable — phase ledger or battery trace is absent."; echo ""; return 0; }
  echo "phase             dur_min samples  mean sampled mA  median sampled mA"
  awk -F'|' -v ledger="$_scd_ledger" '
    # Keep values in a global composite-key array. Passing values[p] as an array is not
    # portable awk (mawk treats that expression as scalar), while value[p,i] works on
    # Android awk as well as host awk.
    function sort_phase(p,n,  i,j,t){
      for(i=2;i<=n;i++){
        t=value[p,i]; j=i-1
        while(j>=1 && value[p,j]>t){value[p,j+1]=value[p,j]; j--}
        value[p,j+1]=t
      }
    }
    BEGIN {
      while((getline row < ledger)>0){
        if(row ~ /^#/) continue
        nf=split(row,f,"\t")
        if(nf<15) continue
        nrow++; phase[nrow]=f[1]; start[nrow]=f[2]+0; finish[nrow]=f[3]+0
        duration[f[1]]+=finish[nrow]-start[nrow]
      }
      close(ledger)
    }
    NR==1 {next}
    {
      ts=$1+0; ma=$7
      if(ts<=0 || ma !~ /^[0-9]+$/) next
      if(ma>=100000) ma=ma/1000.0
      if(ma<=0 || ma>=15000) next
      for(i=1;i<=nrow;i++){
        if(ts>=start[i] && (ts<finish[i] || i==nrow)){
          p=phase[i]; count[p]++; value[p,count[p]]=ma; sum[p]+=ma
          break
        }
      }
    }
    END {
      for(p in count){
        sort_phase(p,count[p])
        mid=int((count[p]+1)/2)
        median=(count[p]%2)?value[p,mid]:(value[p,mid]+value[p,mid+1])/2.0
        printf "%-17s %7.1f %7d %16.1f %18.1f\n",p,duration[p]/60.0,count[p],sum[p]/count[p],median
        emitted++
      }
      if(emitted==0) print "no positive discharge samples mapped to completed/current phase intervals."
    }
  ' "$_scd_trace" | sort
  echo "Mean/median are raw positive discharge samples captured by this recorder, not physical whole-phase averages."
  echo "Suspend and intervals between recorder wake-ups are under-sampled; the median is outlier-resistant, not causal attribution."
  echo ""
}

# Traffic is already captured as phase-start/end counter deltas. Flag only material observed
# volume and preserve phase/screen context; never turn bytes into a claim about radio drain.
lk_emit_mobile_traffic_context() {
  _mtc_ledger="${1:-$LK_OUT_DIR/phase_ledger.tsv}"
  _mtc_min="${LK_MOBILE_TRAFFIC_CONTEXT_MIN_MIB:-32}"
  echo "===== MOBILE TRAFFIC CONTEXT ====="
  [ -r "$_mtc_ledger" ] || { echo "unavailable — phase ledger is absent."; echo ""; return 0; }
  echo "threshold: >=${_mtc_min} MiB observed mobile RX+TX aggregated by phase"
  echo "phase             dur_min  mobileMiB  screen context"
  awk -F'\t' -v min="$_mtc_min" '
    function context(ph){
      if(ph ~ /_scr$/ || ph=="active" || ph=="gaming" || ph=="post_wake" || ph=="charging_active") return "screen-on"
      return "screen-off"
    }
    !/^#/ && NF>=15 {
      d=$3-$2; if(d<0) d=0
      dur[$1]+=d; bytes[$1]+=$14+$15
    }
    END {
      for(p in bytes){
        mib=bytes[p]/1048576.0
        if(mib>=min){
          printf "%-17s %7.1f %10.1f  %s\n",p,dur[p]/60.0,mib,context(p)
          emitted++
        }
      }
      if(emitted==0) print "none at or above the report-only traffic-context threshold."
    }
  ' "$_mtc_ledger" | sort
  echo "Observed mobile traffic may materially contribute to radio energy in a listed phase; it does not prove cause or assign battery percentage."
  echo "Use this as context alongside screen state, current sampling and a longer uncharged screen-off capture."
  echo ""
  # Which APPS moved that traffic, per screen-off phase.
  #
  # The table above says how much went over the modem and never who sent it: two captures
  # showed 140 and 55 MiB of mobile data inside a sleep phase, and the answer was always a
  # guess. The per-UID counters are captured at start and hourly; their history carries
  # 2-hour buckets with absolute byte counts, so a bucket overlapping the phase window can
  # be attributed to it.
  #
  # Names come from the same dump where available. A bare uid= means the package map in
  # that dump did not cover it - "pm list packages --uid N" resolves it in one command.
  _ns_file="$LK_OUT_DIR/netstats_uid_end.txt"
  [ -s "$_ns_file" ] && [ ! "$LK_OUT_DIR/netstats_uid_latest.txt" -nt "$_ns_file" ] || _ns_file="$LK_OUT_DIR/netstats_uid_latest.txt"
  [ -s "$_ns_file" ] || _ns_file="$LK_OUT_DIR/netstats_uid_start.txt"
  if [ -s "$_ns_file" ] && [ -s "$LK_OUT_DIR/phase_ledger.tsv" ]; then
    echo "===== SCREEN-OFF TRAFFIC BY APP ====="
    echo "per screen-off phase >=10 min; the measured figure is exact, the per-app list comes from 2h buckets"
    # 17.12: heavy collectors skip screen-off, so a morning report can come before the first
    # hourly dump - the start one has no night buckets and the section printed nothing.
    [ "$_ns_file" = "$LK_OUT_DIR/netstats_uid_start.txt" ] && echo "per-app list: only the start dump so far - it appears after the next hourly snapshot (screen on)"
    # 10 minutes, not 30.
    #
    # The 30-minute floor was picked to keep the section quiet, and it went too far: a
    # capture with a 13-minute screen-off phase carrying 26 MiB - 2 MB per minute, with
    # the device awake 61% of it - printed nothing at all. Short phases are where this
    # matters most, because that traffic is what ends the sleep.
    # Screen-off audio counts as screen-off.
    #
    # The filter took sleep and idle only, so audio_bt / audio_spk - screen off, playing -
    # never appeared, and those are where a capture found 55 MiB in 11 minutes with the
    # display dark: a video stream being listened to, not music. Every phase that is not
    # screen-on (no _scr suffix, not active/post_wake/gaming/charging) belongs here.
    awk -F'\t' 'NR>1 && $1 !~ /_scr$/ && $1!="active" && $1!="post_wake" && $1!="gaming" && $1 !~ /^charging/ && $1!="gap" && ($3-$2)>=600 {print $1"\t"$2"\t"$3}' \
      "$LK_OUT_DIR/phase_ledger.tsv" 2>/dev/null | while IFS="$(printf '\t')" read -r _ph _a _z; do
      # The honest number first: mobile bytes moved while the screen was really off,
      # from the interface counters in battery_trace, only between two consecutive
      # screen-off samples inside this phase. The netstats buckets below are 2 h wide and
      # are charged whole to any phase they touch; a 31-minute phase once printed 839 MiB
      # that way while the counters showed 25.8 MiB - two external audits took the 839 for
      # background traffic and built their top recommendation on it.
      # The interval in which the screen state changed is counted apart (fix137): its
      # traffic belongs to one side or the other and the counters cannot say which. Left
      # out without a word, it made the phase table (which counts it) and this line
      # disagree - a night read "rmnetMiB 168.7" above "measured 45.7 MiB" here, the
      # difference being 126 MiB moved in the minutes the morning screen came on.
      # Wi-Fi beside it (fix148, the third figure): CPH2769 was on Wi-Fi under a proxy for
      # most of capture 13290 - 3893 kernel wakeups from the Wi-Fi chip - while every phase
      # here read "0.0 MiB, the radio was idle", the mobile radio being the only one counted.
      # A row whose counter cells are empty (the read failed, see recorder_faults.txt) is not
      # a counter at zero: read as one, the next good row added everything counted since boot
      # to this phase - one failed read in a night printed hundreds of MiB that never moved.
      # Each counter keeps its own last good row, so the next good one spans the gap; a gap
      # in which the screen state changed goes to the edge figure, as any such interval does -
      # up to a quarter of an hour. Reads once failed for two hours: over a gap like that the
      # difference is mostly the use after the phase, so it is not counted, and the report says
      # for how long nothing could be read. The fourth figure: 0, 1 = the edge figure bridges a
      # short gap, more = the seconds of a gap too long to place.
      _meas="$(awk -F'|' -v A="$_a" -v Z="$_z" '$1 ~ /^[0-9]+$/ {
          if ($26 ~ /^[0-9]+$/ && $27 ~ /^[0-9]+$/) {
            b = $26 + $27
            # An interval that starts inside the phase counts: the row that closes a phase is
            # the first one of the next, a second after the phase end.
            if (pe != "" && pe >= A && pe < Z && b >= pb) {
              if (ps == "0" && $5 == "0" && !md && $1 <= Z) m += b - pb
              else if (md && $1 - pe > 900) u = $1 - pe
              else if (ps != $5 || md) { e += b - pb; if (md && !u) u = 1 }
            }
            pe = $1; ps = $5; pb = b; md = 0
          } else if (pe != "" && $5 != ps) md = 1
          if ($24 ~ /^[0-9]+$/ && $25 ~ /^[0-9]+$/) {
            w = $24 + $25
            if (we != "" && we >= A && we < Z && w >= pw && ws == "0" && $5 == "0" && !wd && $1 <= Z) wf += w - pw
            we = $1; ws = $5; pw = w; wd = 0
          } else if (we != "" && $5 != ws) wd = 1
        } END { printf "%d %d %d %d", m + 0, e + 0, wf + 0, u + 0 }' "$LK_OUT_DIR/battery_trace.txt" 2>/dev/null)"
      set -- $_meas; _meas="${1:-0}"; _edge="${2:-0}"; _wmeas="${3:-0}"; _mgap="${4:-0}"
      awk -v A="$_a" -v Z="$_z" -v PH="$_ph" -v MAP="$LK_OUT_DIR/uid_map.txt" -v MEAS="${_meas:-0}" -v EDGE="${_edge:-0}" -v WIFI="${_wmeas:-0}" -v GAP="${_mgap:-0}" '
        # Names from pm first: the netstats dump only knows the UIDs it happened to
        # mention, which left the biggest talkers anonymous.
        BEGIN { while ((getline ln < MAP) > 0) { split(ln, f, " "); if (f[1] != "") NAME[f[1]+0]=f[2] } }
        /\{uid=[0-9]+,package=/ {
          s=$0
          while (match(s, /\{uid=[0-9]+,package=[^}]+\}/)) {
            t=substr(s, RSTART, RLENGTH); sub(/.*uid=/, "", t); u=t; sub(/,.*/, "", u)
            n=t; sub(/^[0-9]+,package=/, "", n); sub(/\}.*/, "", n)
            NAME[u+0]=n; s=substr(s, RSTART+RLENGTH)
          }
        }
        # A section header ends the current uid. The dump carries iface/dev histories too,
        # and without this their buckets were charged to whichever uid came last - one
        # nameless row held half the total, double-counting the same bytes.
        /^[A-Za-z][A-Za-z ]*:/ { CUR=""; next }
        match($0, /uid=[0-9]+[ \t]+set=/) { u=$0; sub(/.*uid=/, "", u); sub(/[ \t].*/, "", u); CUR=u+0; next }
        match($0, /st=[0-9]+[ \t]+rb=[0-9]+/) {
          st=$0; sub(/.*st=/, "", st); sub(/[ \t].*/, "", st)
          rb=$0; sub(/.*rb=/, "", rb); sub(/[ \t].*/, "", rb)
          tb=$0; sub(/.*tb=/, "", tb); sub(/[ \t].*/, "", tb)
          if (CUR != "" && st+7200 > A && st < Z) BY[CUR] += rb + tb
        }
        END {
          tot=0; for (u in BY) tot += BY[u]
          # 8 MiB over a short phase is already worth naming; the old 16 MiB floor was
          # sized for half-hour windows.
          #
          # This comment used C syntax once, and awk read the leading "/*" as the start of
          # a regular expression: "runaway regular expression". The whole program died on
          # every phase, so the section printed its header and nothing else - twice I read
          # that as "no phase qualified" and went looking for a threshold problem.
          if (tot < 8388608) exit
          printf "  %s %d min: measured screen-off mobile traffic %.1f MiB, Wi-Fi %.1f MiB (interface counters)\n", PH, (Z-A)/60, MEAS/1048576, WIFI/1048576
          if (EDGE >= 1048576)
            printf "      + %.1f MiB in the interval the screen changed state - the counters cannot place it on\n        either side%s\n", EDGE/1048576, (GAP + 0 ? "; some reads in it failed, so the phase table above may not hold it" : "; the phase table above counts it with this phase")
          if (GAP + 0 > 1)
            printf "      the mobile counters could not be read for %d min across the end of this phase - what moved then is not counted\n", GAP/60
          # Under 1 MiB measured there is nothing to attribute. Listing apps from the
          # surrounding 2h buckets beside "0.0 MiB" reads as blame however carefully the
          # caveat is worded - a sleep phase showed Instagram and WhatsApp under a measured
          # zero. Say what was measured and stop.
          if (MEAS + WIFI < 1048576) {
            printf "      nothing to attribute: neither mobile data nor Wi-Fi moved 1 MiB in this phase\n"
            exit
          }
          if (tot > 3 * (MEAS + WIFI))
            printf "      the 2h usage buckets around it hold %.0f MiB - mostly screen-on use; the apps below\n      used data AROUND this phase, which is not proof of background transfer\n", tot/1048576
          else
            printf "      2h usage buckets around it: %.0f MiB; apps active in that window:\n", tot/1048576
          for (i=0; i<5; i++) {
            best=""; bv=0
            for (u in BY) if (BY[u]+0 > bv) { bv=BY[u]+0; best=u }
            if (bv < 8388608) break
            printf "      %-32s %6.1f MiB\n", (best in NAME ? NAME[best] : "uid=" best), bv/1048576
            BY[best]=0
          }
        }' "$_ns_file" 2>/dev/null
    done
    echo ""
  fi

}

# ── reporting ──────────────────────────────────────────────────────────────
lk_night_chain() {
  cat "$@" 2>/dev/null | awk -F'\t' '!/^#/ && NF >= 5 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/' \
    | sort -t "$(printf '\t')" -k2,2n | awk -F'\t' '
    function fin() {
      if (cd > bd) { bd = cd; bs = cs; be = ce; bct = (cctd > 0) ? cct / cctd : 0; bsf = (csfd > 0) ? csf / csfd : 0; bp6 = cp6; baw = (cawd > 0) ? caw / cawd : -1; bma = (cmad > 0) ? cma / cmad : 0 }
      cd = 0
    }
    {
      d = $3 - $2
      if (($1 == "idle" || $1 == "sleep") && d > 0) {
        if (cd > 0 && $2 - le <= 120) { cd += d; ce = $5 }
        else { fin(); cd = d; cs = $4; ce = $5; cct = 0; cctd = 0; csf = 0; csfd = 0; cp6 = 0; caw = 0; cawd = 0; cma = 0; cmad = 0 }
        # L12: cpuT/surfT are averages in every other row and in the legend; the night printed
        # its hottest phase under that heading. Time-weighted now; p6MHz stays the peak.
        if ($6 + 0 > 0) { cct += ($6 + 0) * d; cctd += d }
        if ($7 + 0 > 0) { csf += ($7 + 0) * d; csfd += d }
        if ($8 + 0 > cp6) cp6 = $8 + 0
        if ($12 ~ /^[0-9.]+$/) { caw += ($12 + 0) * d; cawd += d }
        # Phase drain (column 17, charge counter first) on rows that carry it; column 13 -
        # the sampled current - only on a ledger written before it existed.
        dm = (NF >= 18) ? $17 + 0 : $13 + 0
        if (dm > 0) { cma += dm * d; cmad += d }
        le = $3
      } else { fin(); le = 0 }
    }
    END { fin(); if (bd > 0) printf "%d %d %d %d %d %d %s %d\n", bd, bs, be, bct, bsf, bp6, (baw >= 0 ? sprintf("%.1f", baw) : "-"), bma }'
}

lk_emit_phase_summary() {
  _led="$LK_OUT_DIR/phase_ledger.tsv"
  [ -r "$_led" ] || return 0
  lk_phase_ledger_snapshot_open
  _all="$LK_OUT_DIR/.phase_all.tsv"
  cat "$_led" > "$_all" 2>/dev/null
  [ -s "$LK_OUT_DIR/.phase_open.tsv" ] && cat "$LK_OUT_DIR/.phase_open.tsv" >> "$_all"
  {
    # Say how much of the capture had the screen on, before the per-phase numbers.
    #
    # A capture averaging 9.17 %/h means very different things at 10% screen time and at
    # 56%. Without the split, two captures of the same phone look like a regression when
    # the only thing that changed is how much the phone was used - and that is exactly
    # the comparison these reports get used for.
    # Weight by TIME, not by sample count.
    #
    # Counting samples made sleep almost vanish: while the phone is suspended the recorder
    # does not wake, so a 159-minute night produced only a handful of rows and a capture
    # that was mostly asleep reported "screen on for 97%". With the screen on the CPU is
    # awake and rows arrive about once a minute, so any gap longer than 5 minutes can only
    # be the phone asleep with the screen off. Each interval is credited to the screen
    # state at its start, except those long gaps, which count as screen off.
    _scr_share="$(awk -F'|' '$1 ~ /^[0-9]+$/ {
        if (pe != "") { dt = $1 - pe; if (dt > 300 || ps != "1") off += dt; else on += dt }
        pe = $1; ps = $5
      } END { t = on + off; if (t > 0) printf "%d %d %d", 100*on/t, on/60, off/60 }' \
      "$LK_OUT_DIR/battery_trace.txt" 2>/dev/null)"
    if [ -n "$_scr_share" ]; then
      set -- $_scr_share
      echo "  screen on for $1% of the capture by time ($2 min on, $3 min off) - compare only against captures with a similar share"
    fi
    echo "===== PER-PHASE SUMMARY ====="
    echo ""
    printf "%-15s %8s %7s %8s %6s %9s %8s %8s %9s %7s %9s %8s\n" \
      "phase" "dur_min" "d_pct" "pct/h" "mA" "rmnetMiB" "cpuT" "surfT" "p6MHz" "gpu%" "throttle" "awake%"
    awk -F'\t' '
      /^#/{next}
      {
        ph=$1; dur=($3-$2); dpct=($4-$5);
        D[ph]+=dur; DP[ph]+=dpct; N[ph]++;
        # Count phases where the battery GAINED charge.
        #
        # A charger connected mid-phase does not change the phase label, so a screen-off
        # stretch can end with more charge than it started: one capture showed "sleep
        # 206 min, -0.29 %/h", which then dragged the whole sleep row down to 0.19 %/h and
        # read like the best night on record. Averaging a charging window into a discharge
        # figure is how a phone gets credited for power it was given.
        if (dpct < 0) { CHG[ph]++; CHGD[ph]+=dur }
        # Temperature averaged over the phase, weighted by sample duration - the same
        # basis as pct/h beside it. It was the peak, so one brief spike described a
        # whole night: a capture read "sleep cpuT 67" while the trace behind it sat
        # mostly at 38-44. Peaks keep their place in the hotspots section, where a
        # single moment is exactly the point.
        CT[ph]+=$6*dur; TD[ph]+=dur;
        if($7>0){ SF[ph]+=$7*dur; SFD[ph]+=dur }
        # Average the prime ceiling, do not take its peak.
        #
        # if($8>P6[ph]) kept the highest value seen in the phase. Every phase here is long -
        # a ten-hour sleep has 99 wakeups in it - so each one contains at least one moment
        # at the top, and the column printed the same number for all nine phases: 1689 for
        # sleep, gaming and charging alike. A reader concludes the governor never lowers the
        # cap, which is the opposite of true - the live nodes on both reference devices read
        # well under hardware maximum.
        #
        # Duration-weighted, like cpuT and surfT beside it, so the figure answers "what did
        # this phase mostly run at" rather than "did it ever touch the ceiling".
        if($8>0){ P6[ph]+=$8*dur; P6D[ph]+=dur }
        G[ph]+=$9; TH[ph]+=$10;
        if($12>=0){ AW[ph]+=$12*dur; AWD[ph]+=dur }
        # Current, averaged on the same duration basis. The print line for this column was
        # added without its accumulator, so MA[] stayed empty and every phase reported 0 mA
        # even though the ledger held real values - 681 in the very first row.
        # The phase drain (column 17: charge counter, else % x capacity, else sampled), not
        # the mean of awake-only current_now samples; an older ledger has only column 13.
        dm=(NF>=18)?$17+0:$13+0; src=(NF>=18)?$18:"sampled"
        if(dm>0){ MA[ph]+=dm*dur; MAD[ph]+=dur; SRCD[src]+=dur }
        RX[ph]+=$14; TX[ph]+=$15
      }
      END{
        for(p in D){
          durm=D[p]/60.0;
          rate=(D[p]>0)?(DP[p]*3600.0/D[p]):0;
          gavg=(N[p]>0)?(G[p]/N[p]):0;
          aw=(AWD[p]>0)?(AW[p]/AWD[p]):-1;
          aws=(aw>=0)?sprintf("%.1f",aw):"-";
          # Mark a rate the measurement cannot actually resolve.
          #
          # Battery level moves in whole percent. On a short phase a single step dominates
          # the arithmetic: 1% over 1.6 minutes prints 37.50 pct/h, and 0% over the same
          # span prints 0.00 - neither is a drain figure, both are the quantiser. A capture
          # from this build shows exactly that pattern, and it is what "the phone is
          # burning through the battery" was read from.
          #
          # The threshold is where one SOC step is worth less than about 3 pct/h, i.e.
          # roughly twenty minutes, or where the level moved by at least three steps. Below
          # that the number is printed - it is still evidence of direction - but flagged, so
          # nobody builds a conclusion on the width of the quantiser.
          step=(D[p]>0)?(3600.0/D[p]):999;
          # Quantiser noise has to be small COMPARED TO the rate, not small in absolute
          # terms - and the "three whole steps" escape hatch let that slip through.
          #
          # A 14-minute phase with 5 steps passed the old test and printed 21.15 %/h, while
          # a 71-minute phase in the same log printed 5.05 %/h at almost the same current
          # (146 mA vs 166 mA). One SOC step is worth 4.2 %/h over 14 minutes and 0.8 %/h
          # over 71: the short row was mostly quantiser, and it was shown unmarked next to
          # the long one as if the two were comparable.
          #
          # The rate is meaningful when one step is under a quarter of it. That is a
          # relative test, so it scales: a fast drain can be measured over a shorter window
          # than a slow one, which is exactly right.
          conf=(rate>0 && step<=rate/4.0)?"":"~";
          # No reading is "-", never 0: a phone without a surface sensor, or a policy the
          # recorder could not read, is not a phone at 0 degC with its prime parked at 0 MHz.
          sfs=(SFD[p]>0)?sprintf("%d",SF[p]/SFD[p]):"-";
          p6s=(P6D[p]>0)?sprintf("%d",P6[p]/P6D[p]/1000):"-";
          printf "%-15s %8.1f %7d %7.2f%1s %6d %9.1f %8d %8s %9s %7d %9d %8s\n", \
            p, durm, DP[p], rate, conf, (MAD[p]>0?MA[p]/MAD[p]:0), ((RX[p]+TX[p])/1048576.0), (TD[p]>0?CT[p]/TD[p]:0), sfs, p6s, gavg, TH[p], aws;
        }
        for (ph in CHG) if (CHG[ph] > 0)
          printf "  ^ %s: %d of %d samples gained charge (%.0f min) - a charger was connected inside the phase; its pct/h is not a discharge rate\n", ph, CHG[ph], N[ph], CHGD[ph]/60;
        t=SRCD["cc"]+SRCD["soc"]+SRCD["sampled"]
        if (t>0) printf "  ~mA source by phase time: charge counter %.0f min, battery %% x capacity %.0f min, sampled current_now %.0f min\n", SRCD["cc"]/60, SRCD["soc"]/60, SRCD["sampled"]/60;
      }
    ' "$_all" | sort -k4 -rn | awk '/^  ~mA source/ { m = substr($0, 4); next } { print } END { if (m != "") print "  " m }'
    lk_night_chain "$_all" | awk '
      # Carry current too, and print as many fields as the rows above.
      # When mA was added this line stayed at ten fields while the header went to eleven,
      # so everything after pct/h printed one column left: CPU temperature appeared under
      # "mA" and surface under "cpuT". It reads as plausible numbers, which is exactly
      # what makes it worth fixing rather than tolerating.
      $1 >= 10800 {
        printf "%-15s %8.1f %7d %8.2f %6d %9s %8d %8s %9s %7s %9s %8s\n", \
        "night(longest)", $1/60.0, $2-$3, ($2-$3)*3600.0/$1, $8, "-", $4, ($5>0?sprintf("%d",$5):"-"), ($6>0?sprintf("%d",$6/1000):"-"), "-", "-", $7 }
    '
    echo ""
    echo "Legend: '~' after pct/h = below measurement resolution: the phase was too short or"
  echo "        the battery level moved too few whole steps for the rate to mean anything."
  echo "        Compare only unmarked rows."
  echo "Legend: d_pct=battery % consumed (negative=gained while charging),"
    echo "        pct/h=drain rate (from %), mA=average discharge current over the phase: the"
    echo "        battery's charge counter over the phase's time where the gauge exposes it, else"
    echo "        battery % x capacity, else sampled current_now (awake moments only - biased high;"
    echo "        see SAMPLED CURRENT DISTRIBUTION), rmnetMiB=mobile RX+TX"
    echo "        traffic in the phase, cpuT/surfT=average temps (°C), p6MHz=average prime"
    echo "        clock (the night row: its peak), gpu%=avg GPU busy, throttle=ticks the prime was capped."
    echo "        awake%=awake share = CLOCK_MONOTONIC delta / boottime delta"
    echo "        (Android uptimeMillis/elapsedRealtime); excludes suspend."
    echo "        On sleep/idle blocks target <5%, >15% = something holds the CPU (the same bar as"
    echo "        the screen-off classifier's 'noisy' class and asbdiag's suspend verdict)."
    echo "        night(longest)=longest screen-off night on battery >=3h: idle and sleep phases"
    echo "        back to back, so a phase change or a glance too short to become a phase does not"
    echo "        split it - the pure overnight rate; compare IT (not the mixed idle row) against"
    echo "        0.3-0.7 %/h."
    echo "        The currently-open phase is included, so interim reports are complete."
  } > "$LK_OUT_DIR/phase_summary.txt.part" && mv -f "$LK_OUT_DIR/phase_summary.txt.part" "$LK_OUT_DIR/phase_summary.txt"
  lk_emit_sampled_current_distribution "$_all" > "$LK_OUT_DIR/sampled_current_distribution.txt.part" \
    && mv -f "$LK_OUT_DIR/sampled_current_distribution.txt.part" "$LK_OUT_DIR/sampled_current_distribution.txt"
  lk_emit_mobile_traffic_context "$_all" > "$LK_OUT_DIR/mobile_traffic_context.txt.part" \
    && mv -f "$LK_OUT_DIR/mobile_traffic_context.txt.part" "$LK_OUT_DIR/mobile_traffic_context.txt"
  rm -f "$_all" "$LK_OUT_DIR/.phase_open.tsv" 2>/dev/null
}

# Smart records (fix184, Smart V5 in fix185): what the governor measured per situation and the
# best setting it kept - copied from /dev/.asb/smart_records.txt at the end of the capture.
lk_emit_smart_energy_rows() {
  awk -F'|' '$1 ~ /^(app|class|plug)$/ {
    line=$0; gsub(/[|]/, "  ", line); print "energy: " line
    if ($1 == "class" && $2 == "game" && $3 ~ /^[0-9]+([.][0-9]+)?$/ && $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/ && $3 + 0 == 0 && $4 + 0 == 0 && $5 + 0 == 0)
      print "energy note: no saved game sessions; this zero category row is not gameplay detection."
  }' "$1"
}

lk_emit_smart_records() {
  _srf="${ASB_LK_RECORDS_FILE:-/dev/.asb/smart_records.txt}"
  echo "----- SMART RECORDS (best setting per situation, power compared side by side) -----"
  if [ ! -r "$_srf" ]; then
    echo "no records summary (Smart not running, or a governor older than fix184)"
    return 0
  fi
  cp "$_srf" "$LK_OUT_DIR/smart_records.txt" 2>/dev/null
  # 06.12 logs (3900, 5927): every closed epoch read "meter: waiting blocks_ok=0" - the counters
  # of the governor the module update had just restarted. These counters are the running
  # governor's, since its own start (the mtime of its pid file); when that is after this epoch
  # began, they are marked as such.
  _sra=""
  _srg="$(stat -c %Y "${ASB_LK_GOV_PIDFILE:-/dev/.asb/governor.pid}" 2>/dev/null)"
  _srs="$(cat "$LK_OUT_DIR/.capture_start_epoch" 2>/dev/null | tr -dc '0-9')"; [ -n "$_srs" ] || _srs="${LK_START_EPOCH:-}"
  case "$_srg:$_srs" in
    *[!0-9:]*|:*|*:) ;;
    *) if [ "$_srg" -gt "$_srs" ]; then
         _sra="  (taken after restart)"
         echo "note: taken after restart - the governor restarted $(( (_srg - _srs) / 60 )) min after this epoch began, so the counters marked below cover only the time since that restart, not the whole epoch"
       fi ;;
  esac
  sed -n "s/^counter=/meter: /p" "$_srf" | head -1 | sed "s/\$/$_sra/"
  grep -m1 '^rejected|' "$_srf" | sed "s/^rejected|/set aside: /; s/|/  /g; s/\$/$_sra/"
  if grep -q '^# ctx|status|best|record_mW' "$_srf"; then
    echo "situation         status     best     record_mW  record_mA  blocks  pairs  vs_original  testing"
    awk -F'|' '$1 ~ /^(off|on)_/ {
        vs = ($7 + 0 != 0) ? sprintf("-%.1f%%", $7) : "-"
        if ($7 + 0 < 0) vs = sprintf("+%.1f%%", -$7)
        printf "%-17s %-10s %-8s %9s  %9s  %6s  %5s  %11s  %s\n", $1, $2, $3, ($6 + 0 > 0 ? $4 : "-"), ($6 + 0 > 0 ? $5 : "-"), $13, $9, vs, $8 }' "$_srf"
  else
    # A fix184 governor: milliamps, one block at a time.
    echo "situation         status     best     record_mA  blocks  vs_original  testing"
    awk -F'|' '$1 ~ /^(off|on)_/ {
        vs = ($6 + 0 > 0 && $2 != "measuring") ? sprintf("%+d%%", $7) : "-"
        printf "%-17s %-10s %-8s %9s  %6s  %11s  %s\n", $1, $2, $3, ($5 + 0 > 0 ? $4 : "-"), $13, vs, $8 }' "$_srf"
  fi
  grep '^microwake|' "$_srf" | sed 's/^microwake|/night wakes: /; s/|/  /g'
  grep '^smooth|' "$_srf" | sed 's/^smooth|/smoothness: /; s/|/  /g'
  grep '^conf|' "$_srf" | awk -F'|' 'NF >= 9 && $3 + $4 + $5 > 0 { printf "second checks %s: confirmed %s, rolled back %s, running %s, last %s %s..%s %%\n", $2, $4, $5, $3, $6, $7, $8 }'
  _sef="${ASB_LK_ENERGY_FILE:-/dev/.asb/smart_energy.txt}"
  if [ -r "$_sef" ]; then
    cp "$_sef" "$LK_OUT_DIR/smart_energy.txt" 2>/dev/null
    lk_emit_smart_energy_rows "$_sef"
  fi
  _slf="${ASB_LK_LAB_FILE:-/dev/.asb/smart_lab.txt}"
  if [ -r "$_slf" ]; then
    cp "$_slf" "$LK_OUT_DIR/smart_lab.txt" 2>/dev/null
    awk -F'|' '$1 == "knob" && (NF == 18 || NF == 20) && $3 != "free" {
        t = ($3 == "testing") ? sprintf("trying %s, %d pair(s), %+.1f %% energy, ceiling %+.1f pt, jank %+.2f pt, heat %+d dC/h", $5, $6, $7 / 10, $8 / 10, $9 / 100, $10) : "-"
        x = ""
        if (NF == 20 && $19 != "-") x = x "  last: " $19
        if (NF == 20 && $20 >= 0) x = x sprintf("  re-test in %d d", $20)
        printf "lab: %-11s %-8s best: %-22s %s%s%s\n", $2, $3, $4, t, ($18 != "-" ? "  " $18 : ""), x }' "$_slf"
    sed -n 's/^mem|/lab bus: /p' "$_slf" | tr '|' ' '
    sed -n 's/^now|/lab now: /p' "$_slf" | tr '|' ' ' | sed "s/\$/$_sra/"
    awk -F'|' '$1 == "voter" && NF == 4 { s = s (s ? ", " : "") $2 ":" $3 " (" $4 ")" } END { if (s != "") print "lab voters: " s }' "$_slf"
  fi
  # Evolution windows the lab measured for an explicit experiment (evo_pin): copied so a night that
  # counted no pair still shows each window's result (kept, busy, climate, traffic, ...).
  _elf="${ASB_LK_EVO_LAB_FILE:-/data/adb/asb/evolution/evo_lab.txt}"
  if [ -r "$_elf" ]; then
    cp "$_elf" "$LK_OUT_DIR/evo_lab.txt" 2>/dev/null
    awk -F'|' '$1 == "win" && NF >= 20 { n++; r[$6]++; last = sprintf("#%s %s %s %d min%s", $3, $4, $6, $7 / 60, ($8 + 0 > 0 ? sprintf(", %d mW", $8) : "")) }
      END { if (!n) exit; s = ""; for (q in r) s = s (s ? ", " : "") q " " r[q]
        printf "evolution windows: %d measured (%s); last %s\n", n, s, last }' "$_elf"
  fi
  echo "infinite-log Smart feedback: status=$(lk_state_kv smooth_log_status); accepted=$(lk_state_kv smooth_log_accepted); suppressed=$(lk_state_kv smooth_log_suppressed); rejected=$(lk_state_kv smooth_log_rejected)$_sra"
  echo "The log sends only sustained-jank probe hints. The native governor re-reads frames once, owns every A/B window and keeps plateau/recheck decisions."
  [ -r "$LK_SF_FILE" ] && cp "$LK_SF_FILE" "$LK_OUT_DIR/smart_log_feedback.env" 2>/dev/null || true
  sed -n 's/^last=/last decision: /p' "$_srf" | head -1
  sed -n 's/^last_smooth=/last smoothness decision: /p' "$_srf" | head -1
  echo "record_mW is the power of the best setting's blocks (charge counter x battery voltage, suspend"
  echo "included). vs_original is the product of the side-by-side wins since the original setting: each"
  echo "challenger block is compared with the champion block next to it (within 4 h, 2.5 C and 25 % of"
  echo "charge), so weather, a warm home or a cold street and the charge level count on both sides."
  echo "Blocks with charging or the 20 minutes after it, under 10 %, the battery warming or cooling by 3 C,"
  echo "a busy radio, heavy work, games, the thermal veto or low battery are set aside, not counted."
}

lk_emit_audiomix_summary() {
  echo "----- AUDIOMIX LIVE ATTRIBUTION -----"
  _amix="$LK_OUT_DIR/audio_wakelock_attribution.tsv"
  if [ -r "$_amix" ] && [ "$(awk '!/^#/ && NF {n++} END{print n+0}' "$_amix")" -gt 0 ] 2>/dev/null; then
    # Data rows only, and a shared system uid named once (fix181): the second header line was
    # counted as a holder ("uid|package=worksource_uid|package"), and uid 1000 printed every
    # package that shares it - android, com.android.DeviceAsWebcam, ... - as one long "app".
    awk -F'|' '!/^#/ && $1 ~ /^[0-9]+$/ {
        p = $4; if ($3 ~ /^[0-9]+$/ && $3 + 0 < 10000) p = "system"; else if (p ~ /,/) { sub(/,.*/, "", p); p = p " (shared uid)" }
        k = $3 "|" p; n[k]++ }
      END {for(k in n) print n[k]"  "k}' "$_amix" | sort -rn | head -12 | \
      awk -F'  ' '{print "samples=" $1 "  uid|package=" $2}'
    echo "detail: audio_wakelock_attribution.tsv; unresolved means Android did not expose a UID mapping."
  else
    echo "no AudioMix partial wakelock observed in live power-manager samples."
  fi
}

lk_emit_screenoff_sleep() {
  _bs=$(lk_dumpsys batterystats 2>/dev/null | grep -m1 -iE "screen off:.*realtime.*uptime")
  [ -z "$_bs" ] && { echo "  screen-off CPU sleep: n/a (batterystats line not found)"; return 0; }
  echo "$_bs" | sed 's/.*[Ss]creen off: //; s/ realtime,/|/; s/ uptime.*//' | awk -F'|' '
    function tosec(t,  n,a,i,v,u){ n=split(t,a," "); v=0
      for(i=1;i<=n;i++){ u=a[i]
        if(u ~ /ms$/) continue
        if(u ~ /h$/){sub(/h/,"",u); v+=u*3600}
        else if(u ~ /m$/){sub(/m/,"",u); v+=u*60}
        else if(u ~ /s$/){sub(/s/,"",u); v+=u} }
      return v }
    # Ten minutes at least (fix179): a CPH2747 report ended seconds after an unplug and printed
    # "screen-off: 0.0h realtime, CPU awake 0m -> awake 100.0%" - two seconds of screen-off
    # time, read as a phone that never slept.
    { rt=$1; sub(/ \(.*\)/,"",rt); r=tosec(rt); u=tosec($2); if (r > 0) short = r
      if(r>=600){ aw=u*100.0/r
        printf "  screen-off: %.1fh realtime, CPU awake %.0fm -> awake %.1f%% (deep sleep %.1f%%)\n", r/3600.0, u/60.0, aw, 100-aw
        if (ENVIRON["LK_BSTATS_RESET"] == "1") {
          printf "  NOTE: batterystats is reset every %s min, so this covers only the last\n", ENVIRON["LK_BSTATS_WINDOW_MIN"]
          printf "        window, NOT the whole night. For the overnight number read the\n"
        } else {
          printf "  NOTE: this is Android'"'"'s window (since the last unplug/charge), which may start\n"
          printf "        before the capture. For the capture'"'"'s own night read the\n"
        }
        printf "        awake%% column of night(longest) in the per-phase summary.\n"; done=1 } }
    # The report ends while the screen is on, often seconds after a batterystats reset:
    # the line exists with 0 realtime, and the section printed nothing at all under its
    # heading, which read as a failed probe.
    END { if (!done) {
            if (short > 0)
              printf "  only %ds of screen-off time in Android'"'"'s current window - too short to read as sleep\n", short
            else if (ENVIRON["LK_BSTATS_RESET"] == "1")
              printf "  no screen-off time in the current batterystats window (screen on since the last reset)\n"
            else
              printf "  batterystats reported no screen-off total on this build\n"
            printf "  -> the overnight figure is night(longest) in the per-phase summary below\n" } }'
}

# Screen-on cost by refresh rate and brightness. Answers "did the LTPO patch actually drop
# the rate" and "how much of this drain is just the panel", per device, from the capture.
lk_emit_display_summary() {
  _dt="$LK_OUT_DIR/display_trace.txt"
  [ -s "$_dt" ] || return 0
  echo "===== DISPLAY (screen-on samples) ====="
  awk -F'|' '
    NR == 1 { next }
    $4 != 1 { next }
    { n++
      hz = ($8 == "") ? "?" : $8; c[hz]++
      if ($7 != "") { bs[hz] += $7; bn[hz]++; ball += $7; balln++ }
      if ($9 + 0 > 0) { ms[hz] += $9; mn[hz]++ }
      if ($7 != "") { b = ($7 < 25) ? "0-24" : ($7 < 50) ? "25-49" : ($7 < 75) ? "50-74" : "75-100"
                      bc[b]++; if ($9 + 0 > 0) { bm[b] += $9; bmn[b]++ } } }
    END {
      if (n == 0) { print "no screen-on samples"; exit }
      printf "refresh_hz  samples  share   avg_brightness%%  avg_mA\n"
      for (h in c) printf "%-10s %8d %5.0f%%   %14s  %6s\n", h, c[h], 100.0*c[h]/n,
        (bn[h] ? sprintf("%.0f", bs[h]/bn[h]) : "-"), (mn[h] ? sprintf("%.0f", ms[h]/mn[h]) : "-")
      printf "brightness%%  samples  avg_mA\n"
      split("0-24 25-49 50-74 75-100", o, " ")
      for (i = 1; i <= 4; i++) if (bc[o[i]]) printf "%-11s %8d  %6s\n", o[i], bc[o[i]],
        (bmn[o[i]] ? sprintf("%.0f", bm[o[i]]/bmn[o[i]]) : "-")
      if (balln) printf "average brightness while on: %.0f%%\n", ball/balln
      print "refresh '?' = the rate could not be read on this build; brightness is the panel'"'"'s raw backlight share."
      print "Compare mA across refresh rates at similar brightness before crediting or blaming LTPO."
    }' "$_dt"
  # Always-on display (fix115): screen-off samples with the panel still lit. Before fix115 the
  # governor counted these as screen-ON; now Android's doze state (disp_state 3/4) decides.
  awk -F'|' '
    NR == 1 { next }
    $4 != 0 { next }
    { n++; if ($5 + 0 > 0) { lit++; if ($11 == 3 || $11 == 4) doze++ }
      # Android awake with the display off: counted as screen-off above, named here so a
      # screen-off stretch inside a call or a voice message is not taken for sleep.
      if ($10 == "Awake" && ($11 == 1 || $11 == 3 || $11 == 4)) px++ }
    END {
      if (n > 0 && lit > 0)
        printf "always-on display: %d of %d screen-off samples had the panel lit (%d with Android display state doze)\n", lit, n, doze
      if (px > 0)
        printf "display off while Android was awake (proximity sensor or a held screen-off): %d of %d screen-off samples\n", px, n
    }' "$_dt"
  # What the video-refresh watcher did over its lifetime (counters: lowers|touch|seconds).
  # Lifetime, not this capture: the counters are the watcher's own and are never reset here.
  if [ -s /data/adb/asb/ltpo_video.stats ]; then
    IFS='|' read -r _lvl _lvt _lvs < /data/adb/asb/ltpo_video.stats 2>/dev/null
    printf 'ltpo_video (lifetime): lowered %s times, %s min at the lower rate, %s restored by touch\n' \
      "${_lvl:-0}" "$(( ${_lvs:-0} / 60 ))" "${_lvt:-0}"
    if [ -s "$LK_OUT_DIR/ltpo_video_stats_start.txt" ]; then
      IFS='|' read -r _l0l _l0t _l0s < "$LK_OUT_DIR/ltpo_video_stats_start.txt" 2>/dev/null
      case "${_lvl:-0}${_lvt:-0}${_lvs:-0}${_l0l:-0}${_l0t:-0}${_l0s:-0}" in
        *[!0-9]*) : ;;
        *)
          _dl=$(( ${_lvl:-0} - ${_l0l:-0} )); _dt2=$(( ${_lvt:-0} - ${_l0t:-0} )); _ds=$(( ${_lvs:-0} - ${_l0s:-0} ))
          if [ "$_dl" -ge 0 ] && [ "$_dt2" -ge 0 ] && [ "$_ds" -ge 0 ]; then
            printf 'ltpo_video (capture): lowered %s times, %s min at the lower rate, %s restored by touch\n' \
              "$_dl" "$(( _ds / 60 ))" "$_dt2"
          fi ;;
      esac
    fi
  fi
  echo ""
}

lk_wifi_leave_collect() {
  _wlf="${LK_WIFI_FALLBACK_LOG:-/data/adb/asb/wifi_fallback.log}"
  [ -s "$_wlf" ] || return 0
  _wlo="$LK_OUT_DIR/wifi_leave_events.log"
  _wll="$(tail -n 1 "$_wlo" 2>/dev/null)"
  if [ -n "$_wll" ]; then _wlt="${_wll%% wifi_fallback:*}"; else _wlt="${LK_WIFI_SINCE:-}"; fi
  awk -v last="$_wll" -v lts="$_wlt" '
    { l[NR] = $0; if (last != "" && $0 == last) p = NR }
    END { for (i = 1; i <= NR; i++) if ((p && i > p) || (!p && substr(l[i], 1, 19) > lts)) print l[i] }
  ' "$_wlf" >> "$_wlo" 2>/dev/null
}

lk_emit_wifi_leave_summary() {
  _wlo="$LK_OUT_DIR/wifi_leave_events.log"
  _wlm="${LK_MODDIR:-${MODDIR:-/data/adb/modules/AutoSystemBoost}}/config/governor.conf"
  _wlr="$(grep -E '^[[:space:]]*net_wifi_leave=' "$_wlm" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
  _wld="$(grep -E '^[[:space:]]*net_wifi_leave_dbm=' "$_wlm" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
  echo "===== WI-FI LEAVE (the leave-bad-Wi-Fi watcher, this capture) ====="
  echo "rung now: ${_wlr:-off}, threshold ${_wld:--80} dBm"
  if [ ! -s "$_wlo" ]; then
    echo "no watcher events in this capture"
    echo ""
    return 0
  fi
  awk '
    function sec(s,  y, m, d) {
      y = substr(s, 1, 4) + 0; m = substr(s, 6, 2) + 0; d = substr(s, 9, 2) + 0
      if (m <= 2) { y--; m += 12 }
      return (365 * y + int(y / 4) - int(y / 100) + int(y / 400) + int((153 * (m - 3) + 2) / 5) + d) * 86400 \
             + substr(s, 12, 2) * 3600 + substr(s, 15, 2) * 60 + substr(s, 18, 2)
    }
    function released(t) {
      rel++
      if (st && t - st <= 300) lat[++nl] = t - st
      else lat[++nl] = 0
      st = 0
    }
    { t = sec($0) }
    / pass 1\// { if (st) back++; st = t; next }
    /out of range .* - releasing/ { rr++; released(t); next }
    /released unvalidated Wi-Fi/ { ru++; released(t); next }
    /link dead .* - releasing/ { rd++; released(t); next }
    /re-enabled after ASB fallback window/ { ren++; next }
    /could not disable Wi-Fi/ { nd++; next }
    END {
      if (st) back++
      printf "releases: %d (out of range %d, no internet %d) - Wi-Fi given back after the window: %d, could not disable: %d\n", rel + 0, rr + 0, ru + 0, ren + 0, nd + 0
      if (rd > 0) printf "released because the access point stopped answering at a marginal signal: %d\n", rd
      if (nl > 0) {
        for (i = 2; i <= nl; i++) { v = lat[i]; j = i - 1; while (j > 0 && lat[j] > v) { lat[j + 1] = lat[j]; j-- } lat[j + 1] = v }
        med = (nl % 2) ? lat[(nl + 1) / 2] : (lat[nl / 2] + lat[nl / 2 + 1]) / 2
        printf "first failing reading to the release: median %d s, longest %d s (%d release(s))\n", med, lat[nl], nl
      }
      printf "failing streaks that recovered before a release: %d\n", back + 0
    }' "$_wlo"
  echo "the events themselves: wifi_leave_events.log"
  echo ""
}

# Bounded Zygisk evidence at the capture edges. The existing report schedule refreshes
# "latest"; no observer poll, collector service or additional worker is introduced.
lk_zygisk_snapshot() {
  _zs_tag="$1"
  _zs_out="$LK_OUT_DIR/zygisk_observer_${_zs_tag}.tsv"
  _zs_tmp="$_zs_out.tmp.$$${LK_SUBTAG:-}"
  {
    printf '# ASB read-only Zygisk snapshot; D rows share the device-info schema\n'
    printf 'M\tcaptured_epoch=%s\tcapture_start=%s\tpoint=%s\n' "$(date +%s)" "$LK_START_EPOCH" "$_zs_tag"
    sh "$MODDIR/runtime/asb_zygisk.sh" link-status 2>/dev/null
  } > "$_zs_tmp" 2>/dev/null
  if awk -F '	' '$1 == "D" && $2 == "zygisk_observer" { found=1 } END { exit !found }' "$_zs_tmp" 2>/dev/null || [ ! -s "$_zs_out" ]; then
    mv -f "$_zs_tmp" "$_zs_out" 2>/dev/null || rm -f "$_zs_tmp"
  else
    # A transient failed read never destroys the last usable capture evidence.
    rm -f "$_zs_tmp"
  fi
  return 0
}

# The gap after a long job, seconds. $1 its length in centiseconds  $2 times its length
# $3 the usual gap  $4 the longest one. Result in LK_RV.
lk_pace_gap() {
  LK_RV="$3"
  case "$1" in ''|*[!0-9]*) return 0 ;; esac
  _pg=$(( $1 * $2 / 100 ))
  [ "$_pg" -le "$4" ] || _pg="$4"
  [ "$_pg" -le "$3" ] || LK_RV="$_pg"
}
lk_emit_full_day_report() {
  # Eternal log plan C5: the rows of the shared tweak event journal (time, tweak, event, value,
  # result) from this capture's start, copied with each report write - never per tick.
  _tej="${ASB_TWEAK_EVENTS:-/dev/.asb/tweak_events.tsv}"
  # Appended past the last copied row, so rows that left the 500-row buffer stay in the capture.
  _tel="$(tail -n 1 "$LK_OUT_DIR/tweak_events.tsv" 2>/dev/null | cut -f1 | tr -cd '0-9')"
  [ -s "$_tej" ] && awk -F'\t' -v t0="${LK_START_EPOCH:-0}" -v tl="${_tel:-0}" '$1 ~ /^[0-9]+$/ && $1 >= t0 && $1 > tl' "$_tej" >> "$LK_OUT_DIR/tweak_events.tsv" 2>/dev/null
  _led="$LK_OUT_DIR/phase_ledger.tsv"
  _out="$LK_OUT_DIR/_full_day_report.txt"
  {
    echo "==================================================================="
    echo " ASB INFINITE LOG REPORT — $(date '+%Y-%m-%d %H:%M:%S')"
    if [ "$LK_MAX_SEC" -gt 0 ]; then
      echo " capture: ${LK_HOURS}h target, $(( ($(date +%s) - LK_START_EPOCH) / 60 )) min elapsed"
    else
      echo " capture: 0h target (until stopped), $(( ($(date +%s) - LK_START_EPOCH) / 60 )) min elapsed"
    fi
    echo " capture epoch: ${LK_EPOCH_ID:-1}; this report contains only this ASB/kernel identity"
    if [ -s "$LK_OUT_DIR/epoch_history.tsv" ]; then
      _le_done="$(awk -F'\t' '$1 ~ /^[0-9]+$/ { n++ } END { print n+0 }' "$LK_OUT_DIR/epoch_history.tsv")"
      echo " completed epochs: $_le_done; separate reports: epochs/epoch-*/_full_day_report.txt"
      _le_cut=0
      for _le_f in "$LK_OUT_DIR"/epochs/epoch-*/raw_traces_removed.txt; do [ -f "$_le_f" ] && _le_cut=$((_le_cut + 1)); done
      [ "$_le_cut" -gt 0 ] && echo " raw traces removed from the oldest $_le_cut of them to bound the folder; their reports and digests are kept"
    fi
    if [ -s "$LK_OUT_DIR/reboots.txt" ]; then
      awk -F'|' '!/^#/ && $1 ~ /^[0-9]+$/ {
          if ($6 ~ /^same_boot:/) { r++; if ($3 ~ /^[0-9]+$/) rd += $3; if ($6 == "same_boot:framework_restart") fr++; next }
          n++; if ($3 ~ /^[0-9]+$/) d += $3; m = $4 }
        END { if (n > 0) printf " reboots during the capture: %d (about %d min between the last sample and the resume, in no phase)%s\n", n, d / 60, (m != "" ? "; module after the last one: " m : "")
              if (r > 0) printf " recorder restarted without a reboot: %d (Android framework restart: %d; about %d min between the last sample and the resume, in no phase)\n", r, fr, rd / 60 }' \
        "$LK_OUT_DIR/reboots.txt" 2>/dev/null
    fi
    echo "==================================================================="
    echo ""
    echo "----- NIGHT / SCREEN-OFF CPU SLEEP -----"
    lk_emit_screenoff_sleep
    lk_emit_doze
    echo ""
    lk_emit_capture_validity
    echo ""
    lk_emit_screenoff_class_summary
    lk_emit_current_soc_consistency
    lk_emit_display_summary
    lk_emit_wifi_leave_summary
    lk_emit_cluster_work_summary
    lk_emit_jank_summary
    lk_emit_jank_why
    if [ -r "$LK_OUT_DIR/phase_summary.txt" ]; then
      cat "$LK_OUT_DIR/phase_summary.txt"
    fi
    if [ -r "$LK_OUT_DIR/sampled_current_distribution.txt" ]; then
      cat "$LK_OUT_DIR/sampled_current_distribution.txt"
    fi
    if [ -r "$LK_OUT_DIR/mobile_traffic_context.txt" ]; then
      cat "$LK_OUT_DIR/mobile_traffic_context.txt"
    fi
    echo ""
    echo "----- THROTTLE HOTSPOTS (a ceiling below ASB's profile rail) -----"
    if [ -s "$LK_OUT_DIR/throttle_trace.txt" ]; then
      # One trace row is one scheduled poll where a ceiling was already below hardware max;
      # it is not one independent thermal incident. Count data rows only and group continuous
      # ownership so a 30-minute vendor hold is read as one period, not dozens of "events".
      _tc=$(awk -F'|' 'NR>1 && NF>=6 {n++} END{print n+0}' "$LK_OUT_DIR/throttle_trace.txt")
      echo "throttle samples logged: $_tc (poll observations, not independent clamp incidents)"
      echo "continuous clamp periods (new period after >180s gap or owner change):"
      awk -F'|' '
        function emit(){ if(n>0) printf "  owner=%-8s duration=%4d min samples=%d  epoch=%s..%s\n", own, (last-start)/60, n, start, last }
        NR==1 {next}
        NF<6 {next}
        {
          raw=$0; split(raw,a,"cap_owner="); own_now=a[2]; sub(/\|.*/,"",own_now)
          if(own_now=="") own_now="unknown"
          now=$1+0
          if(n==0){ start=now; last=now; own=own_now; n=1; next }
          if((now-last)>180 || own_now!=own){ emit(); start=now; own=own_now; n=1 }
          else n++
          last=now
        }
        END{emit()}
      ' "$LK_OUT_DIR/throttle_trace.txt"
      echo "by phase:"
      awk -F'|' 'NR>1{print $2}' "$LK_OUT_DIR/throttle_trace.txt" \
        | sort | uniq -c | sort -rn | head
      echo "by cap owner:"
      awk -F'cap_owner=' 'NR>1 && NF>1{split($2,a,"|"); print a[1]}' "$LK_OUT_DIR/throttle_trace.txt" \
        | sort | uniq -c | sort -rn | head
      lk_emit_cap_cause_split "$LK_OUT_DIR/throttle_trace.txt"
      echo "sample (first + worst-temp few):"
      head -3 "$LK_OUT_DIR/throttle_trace.txt"
    else
      echo "none — prime never capped below hardware max during capture."
      echo "(if you gamed hard and still see none, ASB+thermal kept full clocks)"
    fi
    echo ""
    lk_emit_cap_ownership_verdict
    echo ""
    echo "----- WAKE SOURCES (who kept the device awake) -----"
    lk_recorder_overhead_line
    lk_recorder_cost_lines
    if [ -s "$LK_OUT_DIR/_wakelock_report.txt" ]; then
      echo "Android batterystats attribution (works without debugfs):"
      echo "see _wakelock_report.txt for the ranked offenders. Top of it:"
      # Apps by held time first (named, with durations), then the tag counts.
      sed -n '/TOP APPS BY HELD WAKELOCK TIME/,/TOP PARTIAL WAKELOCK HOLDERS/p' \
        "$LK_OUT_DIR/_wakelock_report.txt" 2>/dev/null | head -12
      sed -n '/TOP PARTIAL WAKELOCK HOLDERS/,/TOP ALARM/p' \
        "$LK_OUT_DIR/_wakelock_report.txt" 2>/dev/null | sed -n '2,10p'

    elif [ -s "$LK_OUT_DIR/wake_sources.txt" ]; then
      echo "see wake_sources.txt for full detail. DELTA (active time gained"
      echo "during capture) is the actionable part — top offenders:"
      awk '/DELTA over capture/{f=1;next} /^=====/{f=0} f&&NF>=3 && $1!~/^#/{print}' \
        "$LK_OUT_DIR/wake_sources.txt" | head -12
    else
      echo "wakeup attribution unavailable (no debugfs and no dumpsys)."
    fi
    echo ""
  lk_emit_charging_idle_anomaly
  echo ""
  lk_emit_live_wakelock_holders
  echo ""
  lk_emit_audiomix_summary
  echo ""
  lk_emit_smart_records
  echo ""
    echo "----- SYSTEMUI RESTARTS -----"
    _sw_f="$LK_OUT_DIR/sysui_restarts.txt"
    _sw_n=$(grep -c '^===== SYSTEMUI RESTART' "$_sw_f" 2>/dev/null)
    case "$_sw_n" in ''|*[!0-9]*) _sw_n=0 ;; esac
    if [ "$_sw_n" -gt 0 ]; then
      echo "SystemUI restarted $_sw_n time(s) during the capture:"
      # Each restart with the verdict recorded under it (fix133); older files have none.
      awk '/^===== SYSTEMUI RESTART/ { h = $0; sub(/^===== SYSTEMUI RESTART /, "  ", h); sub(/ =====$/, "", h); print h; next }
           /^verdict: / { print "      " $0 }' "$_sw_f"
      echo "the full record (dropbox, crash buffer, logcat) is in sysui_restarts.txt"
    else
      echo "none observed (SystemUI kept the same process for the whole capture)"
    fi
    echo ""
    lk_emit_native_crashes
    echo "----- BLUETOOTH LIFECYCLE (read-only, addresses redacted) -----"
    _bt_ev="$LK_OUT_DIR/bt_lifecycle_events.tsv"
    _bt_ctx="$LK_OUT_DIR/bt_lifecycle_context.tsv"
    if [ -r "$_bt_ev" ]; then
      _bt_n=$(awk '!/^#/ && NF>=4 {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      _bt_hfp_c=$(awk '!/^#/ && $3=="hfp_audio_connect" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      _bt_hfp_d=$(awk '!/^#/ && $3=="hfp_audio_disconnect" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      _bt_a2dp_c=$(awk '!/^#/ && $3=="a2dp_profile_connect" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      _bt_a2dp_d=$(awk '!/^#/ && $3=="a2dp_profile_disconnect" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      _bt_gc=$(awk '!/^#/ && $3=="connect_generic" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      _bt_gd=$(awk '!/^#/ && $3=="disconnect_generic" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      _bt_r=$(awk '!/^#/ && $3=="reconnect_literal" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      echo "lifecycle events: $_bt_n  A2DP profile=$_bt_a2dp_c/$_bt_a2dp_d (connect/disconnect)  HFP audio=$_bt_hfp_c/$_bt_hfp_d (attach/detach)  generic=$_bt_gc/$_bt_gd  explicit_reconnect=$_bt_r"
      # The time is this phone's clock, like the history rows below.
      sed -n 's/^# budget_exhausted_epoch=\([0-9][0-9]*\)$/\1/p' "$_bt_ev" 2>/dev/null | head -5 | while IFS= read -r _bt_le; do
        echo "lifecycle recorder limited from $(date -d "@$_bt_le" '+%m-%d %H:%M' 2>/dev/null || echo "epoch $_bt_le") to the end of that UTC day: only link and profile changes were kept"
      done
      # The link drops by their HCI reason (fix178): a lost link and one the headset ended look
      # the same to the listener and have different remedies.
      awk -F'\t' '!/^#/ && $3 == "acl_disconnect" {
          r = $4; sub(/^ACL reason=/, "", r); v = r
          if (r ~ /^0x/) { v = 0; h = tolower(substr(r, 3)); for (i = 1; i <= length(h); i++) v = v * 16 + index("0123456789abcdef", substr(h, i, 1)) - 1 }
          n++
          if (v == 8 || v == 34) lost++; else if (v == 19 || v == 21) remote++; else if (v == 22) local++; else other++
        }
        END {
          if (!n) exit
          printf "link drops (ACL disconnects): %d - lost link (timeout): %d, ended by the headset: %d, ended by this phone: %d, other/unknown: %d\n", n, lost, remote, local, other
          if (lost) print "  lost link = range, a body or wall in the way, or the radio busy (2.4 GHz Wi-Fi, a second device on a multipoint headset)"
          if (remote) print "  ended by the headset = it chose to drop this phone - a multipoint headset switching to another device, or its own power saving"
        }' "$_bt_ev" 2>/dev/null
      _bt_led=$(awk '!/^#/ && $3=="acl_disconnect_le" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      [ "${_bt_led:-0}" -gt 0 ] && echo "low-energy links closed (a watch, a tag, a sensor; not in the count above): $_bt_led"
      _bt_hpd=$(awk '!/^#/ && $3=="hfp_profile_disconnect" {n++} END{print n+0}' "$_bt_ev" 2>/dev/null)
      [ "${_bt_hpd:-0}" -gt 0 ] && echo "headset (call) profile disconnects: $_bt_hpd"
      # The service's own state history (fix178): it outlives a logcat stream that went quiet.
      _bt_t0="$(cat "$LK_OUT_DIR/.capture_start_epoch" 2>/dev/null | tr -dc '0-9')"
      [ -n "$_bt_t0" ] && _bt_t0="$(date -d "@$_bt_t0" '+%m-%d %H:%M:%S' 2>/dev/null)"
      lk_bt_history_drops "$LK_OUT_DIR/bt_lifecycle_snapshots.txt" "$_bt_t0"
      echo "HFP audio detach is not a Bluetooth-device disconnect; A2DP profile disconnect is the media-profile evidence."
      echo "see bt_lifecycle_events.tsv for timestamped stack evidence and bt_lifecycle_context.tsv for nearest audio route context."
      echo "A route/context row alone is not counted as a reconnect."
    else
      echo "unavailable — Bluetooth lifecycle recorder did not start."
    fi
    echo ""
    command -v lk_emit_codec_report >/dev/null 2>&1 && { lk_emit_codec_report; lk_emit_stack_report; }
    echo "----- READING THIS -----"
    echo "* Compare pct/h across phases. 'sleep' and 'idle' should be the"
    echo "  lowest; if 'idle' ≈ 'active' something is keeping the SoC busy —"
    echo "  cross-check wake_sources.txt for that window."
    echo "* In 'gaming', look at p6MHz vs hardware max and the throttle count:"
    echo "  if throttle is high and surfT is moderate, the cap is vendor/ASB,"
    echo "  not heat — there may be headroom to let clocks run higher."
    echo "* If a kernel wake source dominates the DELTA and isn't essential,"
    echo "  that's a concrete ASB target (prop/standby tuning)."
    echo "* 'audio_bt' / 'audio_spk' / 'audio_wired' = media was playing on that"
    echo "  route. Compare pct/h and cpuT between BT and speaker playback, and"
    echo "  read audio_trace.txt for codec / offload / effect state per route."
    echo "* 'call' = sound on the headset's call link (HFP/SCO): a voice or VoIP call, a voice"
    echo "  message, the assistant. It is not media playback and is kept out of the audio rows."
    # Single quotes inside the double quotes (fix140): these were backticks, so the shell ran
    # "hfp_audio_disconnect" as a command and the report printed "Bluetooth evidence:  is ...".
    echo "* Bluetooth evidence: 'hfp_audio_disconnect' is an HFP/SCO audio-link detach, not a device loss;"
    echo "  'a2dp_profile_disconnect' is the media-profile disconnect evidence. Use context to correlate route/playback."
    echo "* kernel_params.txt captures governors, sched, io, walt and vm tunables"
    echo "* io_scheduler_trace.tsv records sampled queue/phase changes, not every transient; plan is last successful Smart apply"
    echo "  (stock vs custom kernel); network_trace.txt captures the data path,"
    echo "  signal, tcp tunables and rmnet/wlan counters."
    # ── what the user changed during the capture ─────────────────────────
    # This section exists so a reader never has to guess whether an effect had a
    # cause. Every other trace answers "what happened"; only this one answers
    # "because someone changed X at 14:06".
    if [ -s "$LK_OUT_DIR/config_changes.txt" ] \
       && [ "$(wc -l < "$LK_OUT_DIR/config_changes.txt" 2>/dev/null)" -gt 1 ]; then
      echo ""
      echo "── SETTINGS CHANGED DURING CAPTURE ────────────────────────────"
      echo "  time                 source    key                     old -> new"
      awk -F'|' 'NR>1 && NF>=6 {printf "  %-20s %-9s %-23s %s -> %s\n", $2, $3, $4, $5, $6}' \
        "$LK_OUT_DIR/config_changes.txt" 2>/dev/null | head -60
      echo ""
      echo "  Cross-reference these timestamps against battery_trace.txt and"
      echo "  phase_timeline.txt before blaming any single tunable."
    fi

    # ── charging ─────────────────────────────────────────────────────────
    if [ -s "$LK_OUT_DIR/charge_trace.txt" ] \
       && [ "$(wc -l < "$LK_OUT_DIR/charge_trace.txt" 2>/dev/null)" -gt 1 ]; then
      echo ""
      echo "── CHARGING ───────────────────────────────────────────────────"
      awk -F'|' '
        NR<=1 { next }
        {
          n++
          if ($3 == "Not charging") { held++; hpct = $8 }
          if (first=="") { first=$2; fpct=$8; fcc=$12 }
          last=$2; lpct=$8; lcc=$12
          # current_now is already mA on OnePlus (uA elsewhere); charge is negative.
          # A positive sample while "Charging" means the phone drew more than the
          # charger delivered - counted separately instead of folded into the average.
          mA=$9+0; if (mA>=100000 || mA<=-100000) mA=mA/1000
          if (mA<0) { c=-mA; if (c>peak) peak=c; sum+=c; nc++ }
          else if (mA>0) { nd++; dsum+=mA }
          t=$11/10; if (t>tmax) tmax=t
          if ($4!="" && $4!="?") type[$4]++
          if ($14!="" && $14!="?") { icl=$14/1000; if (iclmin==0 || icl<iclmin) iclmin=icl; if (icl>iclmax) iclmax=icl }
        }
        END {
          if (n==0) exit
          printf "  samples while plugged in : %d\n", n
          if (held > 0) printf "  held, not charging       : %d samples at %s%% - the phone paused the charge (battery protection / smart charging); counted as on the charger\n", held, hpct
          printf "  battery                  : %s%% -> %s%%\n", fpct, lpct
          if (fcc+0>0 && lcc+0>0) printf "  charge counter delta     : %.0f mAh\n", (lcc-fcc)/1000
          if (nc>0) printf "  charge current  avg/peak : %.0f / %.0f mA  (%d charging samples)\n", sum/nc, peak, nc
          if (nd>0) printf "  net DRAIN while plugged  : %d of %d samples, avg %.0f mA  (weak charger/cable or OEM input limit)\n", nd, n, dsum/nd
          if (iclmax>0) printf "  input current limit rng  : %.0f - %.0f mA  (OEM thermal pulls this back)\n", iclmin, iclmax
          printf "  peak battery temperature : %.1f C\n", tmax
          printf "  charge types seen        : "
          for (k in type) printf "%s(%d) ", k, type[k]
          printf "\n"
        }' "$LK_OUT_DIR/charge_trace.txt" 2>/dev/null
      echo ""
      echo "  A falling input-current limit with a rising temperature is the OEM"
      echo "  charger backing off, not ASB - ASB does not touch charge current."
    fi

    # ── ASB feature engagement ───────────────────────────────────────────
    if [ -s "$LK_OUT_DIR/asb_features.txt" ] \
       && [ "$(wc -l < "$LK_OUT_DIR/asb_features.txt" 2>/dev/null)" -gt 1 ]; then
      echo ""
      # What the module itself cost, in one block.
      #
      # The validation table asks for governor CPU time, writer attempts, actual write calls
      # and FSM transitions per hour. They are published to the state file - and had to be
      # pulled from asbdiag by hand, which means a capture taken overnight and read the next
      # morning did not contain them at all.
      #
      # Rates, not totals: the counters are cumulative since boot, and a total is meaningless
      # without knowing how long the governor has been up.
      # Read the captured snapshot first, the live file second.
      #
      # The report is assembled after the capture ends, and /dev/.asb/state may be gone or
      # reset by then - a release-build capture came back with no ASB COST block at all
      # even though every counter was present in the snapshots on disk.
      #
      # The last snapshot is the state as it was during the run, which is what the block
      # is supposed to describe. Falling back to the live file keeps the old behaviour
      # where snapshots are absent.
      _mc="$(ls -1t "$LK_OUT_DIR"/snapshot_*.txt 2>/dev/null | head -1)"
      [ -r "$_mc" ] || _mc="$LK_OUT_DIR/before.txt"
      [ -r "$_mc" ] || _mc="/dev/.asb/state"
      if [ -r "$_mc" ]; then
        _mc_get() { grep -m1 "^$1=" "$_mc" 2>/dev/null | cut -d= -f2 | tr -dc '0-9'; }
        # Divide by the GOVERNOR's uptime, not the system's.
  #
  # The counters start when the governor does, which is after boot and again after every
  # profile change. Using system uptime made a capture report 29 timer wakeups per hour
  # where the idle tick alone produces 360 - the module looked ten times cheaper than it
  # is, and that is the kind of error that stops a real regression being noticed.
# Take the LARGEST uptime across snapshots, not whichever one we read last.
  #
  # The governor restarts on profile changes, so a snapshot taken right after one reports
  # a few seconds of uptime - a capture came back with governor_uptime_s=21, which divides
  # every counter to zero and drops the whole block. The counters reset with the daemon
  # too, so the longest-running snapshot is the one whose numbers are worth reporting.
  # 17.12: a report made before the first snapshot took before.txt (82 s of governor uptime) and
  # printed 133 ms/h for ~1080: the live state joins when it is still this capture's boot.
  _up=0; _live=""
  _hb_b="$(grep -m1 '^boot_id=' "$LK_OUT_DIR/recorder_heartbeat.env" 2>/dev/null | cut -d= -f2)"
  [ -n "$_hb_b" ] && [ "$_hb_b" = "$(tr -d ' \r\n' < "${ASB_LK_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}" 2>/dev/null)" ] && _live=/dev/.asb/state
  for _snap in "$LK_OUT_DIR"/snapshot_*.txt "$LK_OUT_DIR/before.txt" $_live; do
    [ -r "$_snap" ] || continue
    _u="$(grep -m1 '^governor_uptime_s=' "$_snap" 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
    case "$_u" in ''|*[!0-9]*) continue ;; esac
    [ "$_u" -gt "$_up" ] 2>/dev/null && { _up="$_u"; _mc="$_snap"; }
  done
  [ "$_up" -gt 0 ] 2>/dev/null || _up="$(_mc_get governor_uptime_s)"
  case "$_up" in ''|0) _up="$(cut -d. -f1 /proc/uptime 2>/dev/null | tr -dc '0-9')" ;; esac
        case "$_up" in ''|0) _up=1 ;; esac
        _h=$(( _up / 3600 )); [ "$_h" -lt 1 ] && _h=1
        # Per hour of the governor's real uptime (fix133). Whole hours floored 17.9 h to 17,
        # and a 1.9 h capture to 1 - every rate up to twice too high. Under an hour the
        # totals are still printed as they are (_hu = 3600).
        _hu="$_up"; [ "$_hu" -lt 3600 ] 2>/dev/null && _hu=3600
        _ph() { awk -v n="${1:-0}" -v u="$_hu" 'BEGIN { printf "%d", n * 3600 / u }'; }
        echo ""
        echo "── ASB COST (per hour of uptime) ──────────────────────────────"
        echo "  Scope: governor process counters over its uptime, not all ASB processes or energy."
        echo "  Timer events are not measurements of waking the device from suspend."
        echo "  Rates under one hour use a one-hour denominator; do not extrapolate them."
        # Per hour, like every other line under this header. It printed the lifetime total
        # here, and an audit read "4371 ms" as 4371 ms/h - three times the real figure.
        # Owner 12.12: three captures of one boot all read 148 ms/h - the counter runs from the
        # governor's start, so later captures repeat the boot average. Use this capture's own delta
        # when its earliest snapshot is the same governor run (uptime gap matches file-age gap).
        _c1="$(_mc_get governor_cpu_ms)"; _u0=""; _s0=""
        for _snap in "$LK_OUT_DIR"/snapshot_*.txt; do
          [ -r "$_snap" ] || continue
          _u="$(grep -m1 '^governor_uptime_s=' "$_snap" 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
          [ -n "$_u" ] || continue
          { [ -z "$_u0" ] || [ "$_u" -lt "$_u0" ]; } && { _u0="$_u"; _s0="$_snap"; }
        done
        _cr=""; _tr=""
        if [ -n "$_s0" ] && [ "$_s0" != "$_mc" ] && [ $(( _up - _u0 )) -ge 600 ] 2>/dev/null; then
          _c0="$(grep -m1 '^governor_cpu_ms=' "$_s0" 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
          _ag=$(( $(stat -c %Y "$_mc" 2>/dev/null || echo 0) - $(stat -c %Y "$_s0" 2>/dev/null || echo 0) - (_up - _u0) ))
          [ -n "$_c0" ] && [ -n "$_c1" ] && [ "$_c1" -ge "$_c0" ] && [ "$_ag" -ge -120 ] && [ "$_ag" -le 120 ] \
            && _cr="$(( (_c1 - _c0) * 3600 / (_up - _u0) ))"
          # Owner OP15 18.12: the cpu line used this capture's delta but the wakeup line the
          # boot average - 4963 ms/h over 268/h read "18.5 ms a wake"; the same hour had
          # 1513/h, 3.1 ms. Both lines take the same window.
          _t0="$(grep -m1 '^governor_timer_wakeups=' "$_s0" 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
          _t1="$(_mc_get governor_timer_wakeups)"
          [ -n "$_cr" ] && [ -n "$_t0" ] && [ -n "$_t1" ] && [ "$_t1" -ge "$_t0" ] \
            && _tr="$(( (_t1 - _t0) * 3600 / (_up - _u0) ))"
        fi
        if [ -n "$_cr" ]; then
          printf "  governor cpu             : %s ms/h (this capture; %s ms/h since governor start, %s ms total)\n" "$_cr" "$(_ph "$_c1")" "$_c1"
        else
          printf "  governor cpu             : %s ms/h (%s ms total)\n" "$(_ph "$_c1")" "$_c1"
        fi
        _mca="$(_mc_get governor_write_attempts)"
        [ -n "$_mca" ] && printf "  writer attempts          : %s/h\n" "$(_ph "$_mca")"
        printf "  physical write calls     : %s/h\n" "$(_ph "$(_mc_get governor_writes)")"
        _mcn="$(_mc_get governor_already_set)"
        [ -n "$_mcn" ] && printf "  already-set confirms     : %s/h (no physical write)\n" "$(_ph "$_mcn")"
        _mcp="$(_mc_get governor_precheck_reads)"; _mcr="$(_mc_get governor_readbacks)"
        [ -n "$_mcp" ] && printf "  writer reads             : %s/h precheck + %s/h confirmation\n" "$(_ph "$_mcp")" "$(_ph "${_mcr:-0}")"
        printf "  fsm transitions          : %s/h\n" "$(_ph "$(_mc_get governor_transitions)")"
        if [ -n "$_tr" ]; then
          printf "  timer wakeups            : %s/h (this capture; %s/h since governor start)\n" "$_tr" "$(_ph "$(_mc_get governor_timer_wakeups)")"
        else
          printf "  timer wakeups            : %s/h\n" "$(_ph "$(_mc_get governor_timer_wakeups)")"
        fi
        # Where the ticks were and what they cost (fix133). An audit read 578/h as 578
        # wake-ups of a sleeping phone and asked for 100-250/h. The governor's timers are
        # CLOCK_MONOTONIC / plain CLOCK_BOOTTIME, never an _ALARM clock: they fire only while
        # something else keeps the phone awake, and most are the screen-on cadence (2-6 s).
        # wake_by_src splits them.
        _wbs="$(grep -m1 '^wake_by_src=' "$_mc" 2>/dev/null | cut -d= -f2 | tr -d '"')"
        _wba="$(printf '%s' "$_wbs" | tr ',' '\n' | sed -n 's/^active://p' | tr -dc '0-9')"
        _wbi="$(printf '%s' "$_wbs" | tr ',' '\n' | sed -n 's/^idle://p' | tr -dc '0-9')"
        if [ -n "$_wba" ] && [ -n "$_wbi" ]; then
          printf "    by screen state        : screen on %s/h, screen off %s/h - no alarm clock: none of them wakes a sleeping phone (both per hour of uptime, not per hour in that state)\n" \
            "$(_ph "$_wba")" "$(_ph "$_wbi")"
        fi
        # Same unit as the four lines above, or the block compares apples with oranges.
        #
        # These printed running totals beside per-hour rates, so a capture read "923 timer
        # wakeups/h" next to "10 settled ticks" and the second looked alarming. It was a
        # lifetime count sitting next to hourly ones.
        _nt="$(_mc_get noop_ticks)"; _js="$(_mc_get json_skipped)"; _jw="$(_mc_get json_written)"
        case "$_nt" in ''|*[!0-9]*) _nt=0 ;; esac
        case "$_js" in ''|*[!0-9]*) _js=0 ;; esac
        case "$_jw" in ''|*[!0-9]*) _jw=0 ;; esac
        # The counter behind this line only moves when Smart RE-SLOTS (bucket, daypart or
        # confidence change) and the new caps equal the old ones - not on every quiet tick.
        # Labelled "settled ticks", 1/h looked like a writer that never rests; two audits
        # flagged it. It is simply how rarely Smart recomputes.
        printf "  smart re-slots, no change: %s/h  (Smart slot recomputes only, not every tick)\n" "$(_ph "$_nt")"
        if [ $(( _js + _jw )) -gt 0 ]; then
          printf "  json publishes avoided   : %s/h (%s%% of attempts)\n" \
            "$(_ph "$_js")" "$(( _js * 100 / (_js + _jw) ))"
        else
          printf "  json publishes avoided   : %s/h\n" "$(_ph "$_js")"
        fi
      fi
      echo "── ASB FEATURE ENGAGEMENT ─────────────────────────────────────"
      # L12: shares of TIME, not of samples - screen-on rows come about every 95 s and
      # screen-off rows far less often, so a sample count overweights the screen-on hours.
      # A row stands until the next one (at most an hour); the last row has no length.
      awk -F'|' '
        NR<=1 { next }
        $1 !~ /^[0-9]+$/ { next }
        { n++
          if (n > 1) { w = $1 - pe; if (w < 0) w = 0; if (w > 3600) w = 3600
            if (pc == 1) cam += w; lpm[pl] += w; if (pd == 1) dsp += w; if (pv == 1) veto += w; tot += w }
          pe = $1; pc = $3; pl = $4; pd = $5; pv = $8; abi = $7 }
        END {
          if (n==0) exit
          printf "  samples                  : %d over %d min (shares below are of that time)\n", n, tot/60
          if (tot <= 0) exit
          printf "  camera hold active       : %d min (%.1f%%)\n", cam/60, (cam*100.0)/tot
          printf "  thermal veto active      : %d min (%.1f%%)\n", veto/60, (veto*100.0)/tot
          printf "  DSP live (effect attached): %d min (%.1f%%)  abi=%s\n", dsp/60, (dsp*100.0)/tot, abi
          printf "  modem LPM mode           : "
          shown = 0
          for (k in lpm) if (k!="" && lpm[k] > 0) { printf "%s(%.1f%%) ", k, lpm[k]*100.0/tot; shown++ }
          # fix146: the CPH2691 captures printed the label and nothing. asb_lpm.sh publishes
          # its mode only with the LPM feature AND the cellular power policy on.
          if (!shown) printf "not published - the LPM feature or the cellular power policy (radio_policy_enable, off by default) is off"
          printf "\n"
        }' "$LK_OUT_DIR/asb_features.txt" 2>/dev/null
      # fix150: the unlock lift and the night slot with the screen on, from the live state -
      # counters since the governor started, not since the capture did.
      _ulc="$(lk_state_kv unlock_lifts | tr -dc '0-9')"
      if [ -n "$_ulc" ]; then
        _ulk="$(lk_state_kv unlock_lift_skips | tr -dc '0-9')"
        # The total holds every refused lift (touches, app switches, cold starts and lock
        # presses with the wakes); the wakes are a count of their own where the governor has it.
        _ulwk="$(lk_state_kv unlock_wake_skips | tr -dc '0-9')"
        if [ -n "$_ulwk" ]; then
          printf "  unlock lift              : %s lift(s), %s lift(s) refused, of them %s wake(s) (last: %s) - since the governor started\n" \
            "$_ulc" "${_ulk:-0}" "$_ulwk" "$(lk_state_kv unlock_lift_skip_why)"
        else
          printf "  unlock lift              : %s lift(s), %s lift(s) refused, wakes and the other kinds together (last: %s) - since the governor started\n" \
            "$_ulc" "${_ulk:-0}" "$(lk_state_kv unlock_lift_skip_why)"
        fi
      fi
      _nat="$(lk_state_kv smart_night_awake_ticks | tr -dc '0-9')"
      [ -n "$_nat" ] && printf "  night slot, screen on    : evening lean taken in %s Smart tick(s) since the governor started\n" "$_nat"
    fi

    echo ""
    echo "Send the whole output folder back for a targeted ASB tuning pass."
  } > "$_out.part" && mv -f "$_out.part" "$_out"
  # Written aside and renamed (fix142): the report is rebuilt every 15 minutes and a
  # batterystats dump inside it takes seconds, so a folder zipped at that moment carried a
  # 261-byte report that stopped at its first heading (capture 26147, zipped 13:41, report
  # started 13:41:23). Now a folder taken at any instant holds a whole report.
}

# ── report-only validity and attribution helpers ───────────────────────────
# These helpers read recorder artifacts only. They never adjust charging, thermal, CPU or app policy.
lk_emit_capture_validity() {
  _lv_elapsed=$(( $(date +%s) - LK_START_EPOCH ))
  echo "----- CAPTURE VALIDITY -----"
  if [ "$_lv_elapsed" -lt 10800 ]; then
    echo "runtime verdict: preliminary (${_lv_elapsed}s captured; <3h). Use it for state/ownership evidence, not battery-life conclusions."
  elif [ "$_lv_elapsed" -lt 21600 ]; then
    echo "runtime verdict: partial-day (${_lv_elapsed}s captured; <6h). Phase evidence is useful; day-level battery estimates remain provisional."
  else
    echo "runtime verdict: extended capture (${_lv_elapsed}s captured)."
  fi
  # The verdict follows the night(longest) row (fix148): the longest single idle/sleep phase,
  # which is on battery. The screen-off span counts the charger too - CPH2769 read "valid
  # (226 min)" for a night spent on the cable, with no night row below to back it.
  _lv_bat="$(lk_night_chain "$LK_OUT_DIR/phase_ledger.tsv" "$LK_OUT_DIR/.phase_open.tsv" | awk '{ print $1 + 0 }')"
  case "$_lv_bat" in ''|*[!0-9]*) _lv_bat=0 ;; esac
  if [ "$_lv_bat" -ge 10800 ] 2>/dev/null; then
    echo "night verdict: valid (longest screen-off stretch on battery $((_lv_bat / 60)) min >=180 min)."
  elif [ "$LK_SCREENOFF_LONGEST_S" -ge 10800 ] 2>/dev/null; then
    echo "night verdict: unavailable on battery (screen off up to $((LK_SCREENOFF_LONGEST_S / 60)) min, but the longest stretch off the charger was $((_lv_bat / 60)) min; need >=180 min)."
  else
    echo "night verdict: unavailable (longest continuous screen-off $((LK_SCREENOFF_LONGEST_S / 60)) min; need >=180 min)."
  fi
}

lk_emit_cap_ownership_verdict() {
  _lc_trace="$LK_OUT_DIR/throttle_trace.txt"
  [ -s "$_lc_trace" ] || return 0
  _lc_vendor=$(awk -F'cap_owner=' 'NF>1 && $2 ~ /^vendor/{n++} END{print n+0}' "$_lc_trace")
  _lc_shell=$(awk -F'cap_owner=' 'NF>1 && $2 ~ /^shell/{n++} END{print n+0}' "$_lc_trace")
  _lc_asb=$(awk -F'cap_owner=' 'NF>1 && $2 ~ /^asb/{n++} END{print n+0}' "$_lc_trace")
  # "shell" is this module's own manual-profile cap layer (service.sh), not a foreign owner
  # (fix182): counting it as foreign made a Battery day read "foreign cap ownership
  # dominated" for ceilings ASB itself had set.
  _lc_foreign="$_lc_vendor"
  _lc_own=$(( _lc_asb + _lc_shell ))
  echo "----- CAP OWNERSHIP VERDICT -----"
  echo "observed throttle owners: vendor=$_lc_vendor shell=$_lc_shell asb=$_lc_asb (shell = ASB's manual-profile caps)"
  _lc_tot=$(( ${_lc_vendor:-0} + ${_lc_shell:-0} + ${_lc_asb:-0} ))
  if [ "$_lc_tot" -gt 0 ] 2>/dev/null; then
    echo "share of the samples under a ceiling: ASB $(( _lc_asb * 100 / _lc_tot )) %, ASB manual profile $(( _lc_shell * 100 / _lc_tot )) %, vendor $(( _lc_vendor * 100 / _lc_tot )) % of $_lc_tot - where the vendor's share leads, the clock and its savings are the vendor's, not ASB's"
  fi
  _lc_sw=$(grep -c '|writer=shell' "$_lc_trace" 2>/dev/null)
  case "$_lc_sw" in ''|*[!0-9]*) _lc_sw=0 ;; esac
  if [ "$_lc_sw" -gt 0 ]; then
    echo "  $_lc_sw sample(s) were taken in a manual profile: there the reference is the ceiling the shell wrote, so each one is a live ceiling under the profile's own cap."
  fi
  _lc_n=$(grep -c 'prime_by=' "$_lc_trace" 2>/dev/null)
  _lc_pv=$(grep -c 'prime_by=vendor' "$_lc_trace" 2>/dev/null)
  _lc_mv=$(grep -c 'main_by=vendor' "$_lc_trace" 2>/dev/null)
  if [ "$_lc_foreign" -gt "$_lc_own" ] && [ "$_lc_foreign" -ge 3 ]; then
    echo "verdict: foreign cap ownership dominated this capture; ASB does not raise universal frequencies. Native vendor holddown/detente remains responsible for suppressing losing idle writes."
  elif [ "${_lc_n:-0}" -ge 3 ] 2>/dev/null &&
       { [ $(( _lc_pv * 2 )) -gt "$_lc_n" ] || [ $(( _lc_mv * 2 )) -gt "$_lc_n" ]; }; then
    # cap_owner is one whole-device writer/owner label. It can remain ASB while the live
    # prime ceiling is below ASB's request (main_by=-/asb_trim, prime_by=vendor). In that
    # mixed state "no foreign-owner dominance" was technically about the global label but
    # read as "no vendor clamp anywhere". Keep the two scopes explicit; never turn this
    # diagnostic into a reason to raise every ceiling or to fight thermal ownership.
    echo "verdict: mixed cap ownership - a foreign ceiling leads on at least one cluster despite the whole-device owner counts. Do not read the ASB share as every cluster being ASB-owned; no universal frequency raise is justified."
  else
    echo "verdict: no foreign-owner dominance established in this capture."
  fi
  if [ "${_lc_n:-0}" -ge 3 ] 2>/dev/null; then
    [ $(( _lc_pv * 2 )) -gt "$_lc_n" ] && echo "per cluster: the prime sat under a ceiling ASB did not write in $_lc_pv of $_lc_n samples - there the prime clock is the vendor's (PowerHAL or kernel thermal), not ASB's."
    if grep -q '^little=' "$LK_OUT_DIR/cluster_layout.txt" 2>/dev/null; then _lc_mn="little cores"; else _lc_mn="main cores"; fi
    [ $(( _lc_mv * 2 )) -gt "$_lc_n" ] && echo "per cluster: the $_lc_mn sat under a ceiling ASB did not write in $_lc_mv of $_lc_n samples."
  fi
  return 0
}

lk_charge_idle_observe() {
  [ "$1" = "charging_idle" ] || return 0
  LK_CHG_IDLE_SAMPLES=$((LK_CHG_IDLE_SAMPLES + 1))
  [ "${LK_AUDIO_PLAY:-0}" = "1" ] && LK_CHG_IDLE_AUDIO_SAMPLES=$((LK_CHG_IDLE_AUDIO_SAMPLES + 1))
}

lk_emit_charging_idle_anomaly() {
  _lci_ledger="$LK_OUT_DIR/phase_ledger.tsv"
  [ -s "$_lci_ledger" ] || return 0
  _lci=$(awk -F'\t' '$1=="charging_idle" {d=$3-$2; if(d>0){sec+=d; aw+=$12*d}} END{if(sec>0) printf "%d %.1f",sec,aw/sec}' "$_lci_ledger")
  [ -n "$_lci" ] || return 0
  set -- $_lci; _lci_sec="$1"; _lci_awake="$2"
  _lci_audio_pct=0
  [ "$LK_CHG_IDLE_SAMPLES" -gt 0 ] 2>/dev/null && _lci_audio_pct=$(( LK_CHG_IDLE_AUDIO_SAMPLES * 100 / LK_CHG_IDLE_SAMPLES ))
  echo "----- CHARGING-IDLE AWAKE VERDICT -----"
  echo "charging_idle: $((_lci_sec / 60)) min, awake ${_lci_awake}%, audio samples ${_lci_audio_pct}%, debounce-coalesced samples ${LK_CHG_IDLE_COALESCED}"
  if [ "$_lci_sec" -ge 900 ] && awk -v a="$_lci_awake" 'BEGIN{exit !(a >= 50)}' && [ "$_lci_audio_pct" -le 10 ]; then
    echo "anomaly: sustained screen-off charging idle stayed awake. LIVE WAKELOCK HOLDERS below names who held the CPU (batterystats counts nothing while charging); ASB does not alter charge current or kill apps automatically."
    # The kernel holders of those phases (fix148). The charger's own wakeup source holding
    # the CPU is the phone's design, not an app and not a fault.
    _lci_k="$(awk '/^phase=charging_idle/ { f = 1; next } /^phase=/ { f = 0 }
      f && /^  kernel: \+/ { t = $2; sub(/^\+/, "", t); split(t, z, "m"); s = z[1] * 60 + $3; n = ""; for (i = 4; i <= NF; i++) n = n (i > 4 ? " " : "") $i; K[n] += s }
      END { for (k in K) printf "%d\t%s\n", K[k], k }' "$LK_OUT_DIR/phase_wakeholders.txt" 2>/dev/null | sort -rn | head -3)"
    if [ -n "$_lci_k" ]; then
      printf '%s\n' "$_lci_k" | while IFS="$(printf '\t')" read -r _lks _lkn; do
        echo "  kernel holder on the charger: $_lkn $((_lks / 60)) min"
      done
      printf '%s\n' "$_lci_k" | grep -qiE 'wired|charger|usb|vbus|pd_|chg' \
        && echo "  a charger/USB wakeup source of the kernel keeps the CPU up while the cable is in: the phone's own design, nothing an app or ASB holds."
    fi
  else
    echo "verdict: no sustained no-audio charging-idle awake anomaly established."
  fi
}

# Multi-day captures are comparable only inside one software identity. Charging already has
# its own phases and off-charger drain windows; reboot/restart gaps already live outside every
# phase and start fresh process-local gfxstats baselines. A module or kernel replacement is a
# harder boundary: close and archive the old epoch, then re-run normal init in the same capture
# directory. The root report always describes the current epoch only; epoch_history.tsv points
# to completed reports under epochs/ and no cross-build smoothness/drain total is synthesized.
lk_epoch_identity() {
  _ei_mod="${LK_MODDIR:-${MODDIR:-$(lk_resolve_moddir 2>/dev/null)}}"
  _ei_kfile="${ASB_LK_KERNEL_VERSION_FILE:-/proc/version}"
  # A module.prop without its versionCode= line is not a build: half written by a hot install
  # or caught mid-rewrite (06.12 log 5927: two epochs with one identity). No identity then -
  # every caller keeps the current epoch.
  # Nor is a new module.prop over the old payload: the root manager copies that one file into the
  # live folder when an update is flashed, and everything else follows at the restart. That
  # state is stable for minutes, so reading it twice does not catch it; the version the
  # installer and the build wrote into the manifests does. A manifest that names no version,
  # or none at all, says nothing.
  set -- "$_ei_mod/module.prop"
  for _ei_rel in runtime/build_manifest.json build_manifest.json release-manifest.json; do
    [ -f "$_ei_mod/$_ei_rel" ] && set -- "$@" "$_ei_mod/$_ei_rel"
  done
  awk 'NR == FNR { if (/^versionCode=/) c = 1; if (/^version=/ && v == "") { v = substr($0, 9); sub(/[ \t\r]+$/, "", v) } next }
    match($0, /"(asb_)?version"[ \t]*:[ \t]*"[^"]+"/) { m = substr($0, RSTART, RLENGTH - 1); sub(/.*"/, "", m); if (m != v) bad = 1 }
    END { exit !(c && !bad) }' "$@" 2>/dev/null || return 0
  {
    printf 'kernel_release=%s\n' "${ASB_LK_KERNEL_RELEASE:-$(uname -r 2>/dev/null)}"
    [ -r "$_ei_kfile" ] && { printf 'kernel_version='; tr '\n' ' ' < "$_ei_kfile"; printf '\n'; }
    for _ei_rel in module.prop runtime/build_manifest.json build_manifest.json release-manifest.json                    bin/asb bin/arm64-v8a/asb service.sh; do
      [ -f "$_ei_mod/$_ei_rel" ] || continue
      printf 'file=%s\n' "$_ei_rel"
      # module.prop's description= is the live status line the module rewrites at runtime
      # (V66 test31: a field capture split into a new epoch on every status change). Only
      # the lines that name the build count.
      if [ "$_ei_rel" = module.prop ]; then
        grep -v '^description=' "$_ei_mod/$_ei_rel" 2>/dev/null | sha256sum 2>/dev/null | awk '{print $1}'
      else
        sha256sum "$_ei_mod/$_ei_rel" 2>/dev/null | awk '{print $1}'
      fi
    done
  } | sha256sum 2>/dev/null | awk '{print $1}'
}

lk_epoch_close_report() {
  # A process killed during a restart cannot accumulate its in-memory open phase. Its last complete
  # live row is still a valid closed segment; fold it exactly once before producing the report.
  if [ -s "$LK_OUT_DIR/.phase_live.tsv" ]; then
    cat "$LK_OUT_DIR/.phase_live.tsv" >> "$LK_OUT_DIR/phase_ledger.tsv" 2>/dev/null
    rm -f "$LK_OUT_DIR/.phase_live.tsv" 2>/dev/null
  fi
  rm -f "$LK_OUT_DIR/.phase_live.tsv.tmp" "$LK_OUT_DIR/.phase_open.tsv" 2>/dev/null
  lk_emit_phase_summary 2>/dev/null || true
  lk_emit_full_day_report 2>/dev/null || true
}

# Include dotfiles (.capture_start_epoch, jank/cap baselines), but preserve the epoch store
# and its index at the capture root. Nothing from the old counters survives into the new root.
# A name the epoch already has stays in the root: only a finished-later archive can meet one.
lk_epoch_move_root() {
  for _em_f in "$LK_OUT_DIR"/* "$LK_OUT_DIR"/.[!.]* "$LK_OUT_DIR"/..?*; do
    [ -e "$_em_f" ] || continue
    _em_b="${_em_f##*/}"
    case "$_em_b" in epochs|epoch_history.tsv) continue ;; esac
    [ -e "$1/$_em_b" ] && continue
    mv -f "$_em_f" "$1/" 2>/dev/null || return 1
  done
  return 0
}

# Digest and history row of an epoch whose files are all in its folder: <id> <end> <reason>.
lk_epoch_seal() {
  _ea_dir="$LK_OUT_DIR/epochs/epoch-$(printf '%03d' "$1")"
  _ea_start="$(cat "$_ea_dir/.capture_start_epoch" 2>/dev/null | tr -dc '0-9')"
  case "$_ea_start" in ''|*[!0-9]*) _ea_start="$2" ;; esac
  _ea_identity="$(cat "$_ea_dir/.capture_identity" 2>/dev/null | tr -dc '0-9a-fA-F')"
  [ -s "$LK_OUT_DIR/epoch_history.tsv" ] || \
    printf '# epoch\tstart\tend\treason\tidentity\treport\tfrom_build\tto_build\tsummary\n' > "$LK_OUT_DIR/epoch_history.tsv"
  # Eternal log plan C7: the closed epoch is digested once, here, and the digest is kept next
  # to its report (it never changes again; the WebUI epoch picker and the fleet summary read
  # it instead of re-parsing). Columns 7-9 of the history row: the build before and after the
  # change, and the epoch's key numbers. Readers of columns 1-6 are unaffected.
  _ea_dg="${ASB_LK_DIGEST_SCRIPT:-${LK_MODDIR:-$(lk_resolve_moddir 2>/dev/null)}/tools/logkit/asb_fullday_digest.sh}"
  [ -f "$_ea_dg" ] || _ea_dg="$(dirname "$0")/asb_fullday_digest.sh"
  ASB_LK_DIGEST_NO_HISTORY=1 sh "$_ea_dg" "$_ea_dir" > "$_ea_dir/epoch_digest.tsv" 2>/dev/null || rm -f "$_ea_dir/epoch_digest.tsv"
  _ea_from="$(sed -n 's/^module_version:[[:space:]]*//p' "$_ea_dir/env.txt" 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9._()-')"
  _ea_to="$(sed -n 's/^version=//p' "${LK_MODDIR:-$(lk_resolve_moddir 2>/dev/null)}/module.prop" 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9._()-')"
  _ea_sum="$(awk -F'\t' 'function g(k,  i) { for (i = 2; i <= NF; i++) if (index($i, k "=") == 1) return substr($i, length(k) + 2); return "" }
    $1 == "meta" { m = g("elapsed_min") } $1 == "cover" { on = g("on_min"); off = g("off_min") } $1 == "scr" { op = g("on_pctph"); fp = g("off_pctph") }
    $1 == "night" { n = g("pctph") } $1 == "jank" { j = g("pct") }
    END { printf "min=%s,on_min=%s,off_min=%s,on_pctph=%s,off_pctph=%s,night_pctph=%s,jank_pct=%s", m, on, off, op, fp, n, j }' "$_ea_dir/epoch_digest.tsv" 2>/dev/null)"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$_ea_start" "$2" "$3" "${_ea_identity:-unknown}" \
    "epochs/epoch-$(printf '%03d' "$1")/_full_day_report.txt" "${_ea_from:--}" "${_ea_to:--}" "${_ea_sum:--}" >> "$LK_OUT_DIR/epoch_history.tsv"
  LK_RESUME=0
  lk_epoch_prune
  return 0
}

# A capture without an end grows by a few MB a day, and nothing ever left the folder. Once it is
# over max_mb, the raw traces of the oldest closed epochs go, oldest first, until it fits; the
# newest keep_epochs closed epochs and the running one are never touched. Only file names listed
# here are removed, from an epoch that is in the history and has both its report and its digest:
# those, its ledger, settings and environment stay, and so does any file this list does not know.
# Limits: keep_epochs= and max_mb= in the retention file of the logkit folder (max_mb=0: keep all).
lk_epoch_prune() {
  _er_f="${ASB_LK_STATE_DIR:-/data/adb/asb/logkit}/retention"
  _er_keep="${ASB_LK_KEEP_EPOCHS:-$(sed -n 's/^keep_epochs=\([0-9]\{1,\}\)[[:space:]]*$/\1/p' "$_er_f" 2>/dev/null | tail -n 1)}"
  _er_max="${ASB_LK_MAX_MB:-$(sed -n 's/^max_mb=\([0-9]\{1,\}\)[[:space:]]*$/\1/p' "$_er_f" 2>/dev/null | tail -n 1)}"
  case "$_er_keep" in ''|*[!0-9]*) _er_keep=6 ;; esac
  case "$_er_max" in ''|*[!0-9]*) _er_max=64 ;; esac
  # Both limits are compared in awk only: the shell would read 064 as octal, stop at 08 and wrap on
  # a value typed as "no limit", and each of those ends in traces removed that should have stayed.
  case "$_er_max" in *[1-9]*) ;; *) return 0 ;; esac
  case "$LK_OUT_DIR" in */asb_log_full_day_*) ;; *) return 0 ;; esac
  [ ! -L "$LK_OUT_DIR" ] && [ ! -L "$LK_OUT_DIR/epochs" ] || return 0
  for _er_id in $(awk -F'\t' -v k="$_er_keep" '$1 ~ /^[0-9]+$/ { I[++n] = $1 } END { if (k < 1) k = 1; for (i = 1; i <= n - k; i++) print I[i] }' "$LK_OUT_DIR/epoch_history.tsv" 2>/dev/null); do
    du -sk "$LK_OUT_DIR" 2>/dev/null | awk -v m="$_er_max" 'NR == 1 && $1 ~ /^[0-9]+$/ && $1 > m * 1024 { over = 1 } END { exit !over }' || return 0
    _er_d="$LK_OUT_DIR/epochs/epoch-$(printf '%03d' "$_er_id")"
    [ -d "$_er_d" ] && [ ! -L "$_er_d" ] || continue
    # A digest that failed is a file too, with an error line: only one that measured the epoch
    # can stand in for its traces.
    [ -s "$_er_d/_full_day_report.txt" ] && grep -q '^meta' "$_er_d/epoch_digest.tsv" 2>/dev/null || continue
    # The note comes first: the digest reader takes it as "use the kept digest", and an epoch
    # with half its traces must never be counted again.
    [ -s "$_er_d/raw_traces_removed.txt" ] || printf 'Raw traces of this epoch were removed to keep the capture under %s MB. The report and the digest are the ones written when it closed.\n' "$_er_max" > "$_er_d/raw_traces_removed.txt" 2>/dev/null
    [ -s "$_er_d/raw_traces_removed.txt" ] || continue
    for _er_x in "$_er_d"/*_trace.txt "$_er_d"/*_trace.tsv "$_er_d"/snapshot_[0-9]*.txt "$_er_d"/reboot_[0-9]*.txt \
        "$_er_d"/netstats_uid_*.txt "$_er_d"/wake_live.txt "$_er_d"/wake_sources.txt "$_er_d"/kernel_params.txt \
        "$_er_d"/bt_lifecycle_snapshots.txt "$_er_d"/asb_features.txt "$_er_d"/jank_detail.tsv "$_er_d"/audio_wakelock_attribution.tsv; do
      [ -f "$_er_x" ] && [ ! -L "$_er_x" ] && rm -f "$_er_x" 2>/dev/null
    done
  done
  return 0
}

lk_epoch_archive() {
  [ -d "$LK_OUT_DIR" ] || return 1
  _ea_now="$(date +%s)"
  _ea_oldid="$(cat "$LK_OUT_DIR/.epoch_id" 2>/dev/null | tr -dc '0-9')"
  case "$_ea_oldid" in ''|*[!0-9]*) _ea_oldid=1 ;; esac
  mkdir -p "$LK_OUT_DIR/epochs" || return 1
  _ea_dir="$LK_OUT_DIR/epochs/epoch-$(printf '%03d' "$_ea_oldid")"
  while [ -e "$_ea_dir" ]; do _ea_oldid=$((_ea_oldid + 1)); _ea_dir="$LK_OUT_DIR/epochs/epoch-$(printf '%03d' "$_ea_oldid")"; done
  mkdir "$_ea_dir" || return 1
  lk_epoch_move_root "$_ea_dir" || return 1
  lk_epoch_seal "$_ea_oldid" "$_ea_now" "${1:-identity_change}"
}

# A restart can also land inside the archive: some files of the closed epoch are in its folder,
# the rest still in the root, and the history row that lists the epoch is written last. Starting
# over the rest would truncate it, so the newest epoch folder without a row is finished first.
# The root's own .epoch_id tells that apart from a row lost while a later epoch was running.
lk_epoch_finish_archive() {
  _ef_id=0
  for _ef_d in "$LK_OUT_DIR"/epochs/epoch-[0-9]*; do
    [ -d "$_ef_d" ] || continue
    _ef_n="${_ef_d##*/epoch-}"
    while :; do case "$_ef_n" in 0?*) _ef_n="${_ef_n#0}" ;; *) break ;; esac; done
    case "$_ef_n" in *[!0-9]*) continue ;; esac
    [ "$_ef_n" -gt "$_ef_id" ] && _ef_id="$_ef_n"
  done
  [ "$_ef_id" -gt 0 ] || return 0
  awk -F'\t' -v n="$_ef_id" '$1 == n { f = 1 } END { exit !f }' "$LK_OUT_DIR/epoch_history.tsv" 2>/dev/null && return 0
  _ef_root="$(cat "$LK_OUT_DIR/.epoch_id" 2>/dev/null | tr -dc '0-9')"
  [ -n "$_ef_root" ] && [ "$_ef_root" -gt "$_ef_id" ] && return 0
  _ef_d="$LK_OUT_DIR/epochs/epoch-$(printf '%03d' "$_ef_id")"
  lk_epoch_move_root "$_ef_d" || return 1
  _ef_end="$(awk -F'|' '$1 ~ /^[0-9]+$/ { e = $1 } END { print e }' "$_ef_d/battery_trace.txt" 2>/dev/null)"
  [ -n "$_ef_end" ] || _ef_end="$(date +%s)"
  lk_epoch_seal "$_ef_id" "$_ef_end" identity_change
}

lk_epoch_begin() {
  # On resume, the identity lk_epoch_prepare_resume settled on (the old one, or the new one it
  # read twice): a third read here could take a build the two reads there did not agree on.
  LK_CAPTURE_IDENTITY="${LK_EPOCH_KEEP_ID:-}"
  [ -n "$LK_CAPTURE_IDENTITY" ] || LK_CAPTURE_IDENTITY="$(lk_epoch_identity)"
  [ -n "$LK_CAPTURE_IDENTITY" ] || LK_CAPTURE_IDENTITY=unknown
  _eb_n=1
  if [ -d "$LK_OUT_DIR/epochs" ]; then
    _eb_n=$(( $(find "$LK_OUT_DIR/epochs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l) + 1 ))
  fi
  LK_EPOCH_ID="$_eb_n"
  printf '%s\n' "$LK_EPOCH_ID" > "$LK_OUT_DIR/.epoch_id"
  printf '%s\n' "$LK_CAPTURE_IDENTITY" > "$LK_OUT_DIR/.capture_identity"
}

lk_epoch_prepare_resume() {
  lk_epoch_finish_archive || { echo '[debug-webui] epoch archive could not be finished'; exit 2; }
  [ "$LK_RESUME" = 1 ] || return 0
  _ep_new="$(lk_epoch_identity)"
  _ep_old="$(cat "$LK_OUT_DIR/.capture_identity" 2>/dev/null | tr -dc '0-9a-fA-F')"
  LK_EPOCH_KEEP_ID="$_ep_old"
  [ -n "$_ep_new" ] || return 0
  # The runtime guard's rule on resume too: one read can hash a module being replaced (06.12
  # log 5927 split twice with one identity). Rotate only when a second read a moment later
  # gives the same new identity; otherwise resume the old one and leave a real change to the
  # guard's two-tick check.
  if [ "$_ep_old" != "$_ep_new" ]; then
    sleep "${ASB_LK_EPOCH_REREAD_S:-3}"
    [ "$(lk_epoch_identity)" = "$_ep_new" ] || return 0
    LK_EPOCH_KEEP_ID="$_ep_new"
    LK_START_EPOCH="$(cat "$LK_OUT_DIR/.capture_start_epoch" 2>/dev/null | tr -dc '0-9')"
    case "$LK_START_EPOCH" in ''|*[!0-9]*) LK_START_EPOCH="$(date +%s)" ;; esac
    lk_epoch_close_report
    lk_epoch_archive identity_change || { echo '[debug-webui] epoch rotation failed'; exit 2; }
  fi
  return 0
}

lk_epoch_runtime_guard() {
  # The identity hashes about 2 MB in twenty processes, and it changes once per update. While
  # inode, size, mtime and ctime of the files it reads are those of the last tick that found the
  # current identity, it is still that one: one `stat` instead. Not mtime alone, an installer
  # keeps the times of its archive; ctime cannot be carried over. Taken before the hash, so a
  # change in between is seen next time; without a working stat every tick hashes.
  _erg_mod="${LK_MODDIR:-${MODDIR:-$(lk_resolve_moddir 2>/dev/null)}}"
  _erg_cfg="${LK_CFG_MOD:-$_erg_mod}"
  _erg_all="$(stat -c '%i %s %Y %Z %n' "$_erg_mod/module.prop" "$_erg_mod/runtime/build_manifest.json" \
    "$_erg_mod/build_manifest.json" "$_erg_mod/release-manifest.json" "$_erg_mod/bin/asb" \
    "$_erg_mod/bin/arm64-v8a/asb" "$_erg_mod/service.sh" \
    "$_erg_cfg/config/governor.conf" "$_erg_cfg/features.conf" 2>/dev/null)"
  # The last two belong to lk_config_watch_row; the identity does not depend on them.
  _erg_sig=""; LK_CFG_SIG=""
  _erg_ifs="$IFS"; IFS="$LK_EOL"; set -f
  for _erg_l in $_erg_all; do
    case "$_erg_l" in
      *" $_erg_cfg/config/governor.conf"|*" $_erg_cfg/features.conf") LK_CFG_SIG="$LK_CFG_SIG$_erg_l;" ;;
      *) _erg_sig="$_erg_sig$_erg_l;" ;;
    esac
  done
  set +f; IFS="$_erg_ifs"
  [ -n "$_erg_sig" ] && [ "$_erg_sig" = "${LK_EPOCH_SIG:-}" ] && return 1
  LK_EPOCH_SIG=""
  _erg_new="$(lk_epoch_identity)"
  if [ -z "$_erg_new" ] || [ "$_erg_new" = "${LK_CAPTURE_IDENTITY:-}" ]; then
    [ -z "$_erg_new" ] || LK_EPOCH_SIG="$_erg_sig"
    LK_EPOCH_PENDING=""
    return 1
  fi
  # Field log 5927 (test36): a KernelSU hot install swaps the module folder while the capture
  # runs, so one tick can hash a half-copied module. That split the capture into a 157 s epoch
  # with the old identity on both sides. Rotate only once the same new identity is read on two
  # ticks in a row, with module.prop in place.
  if [ "$_erg_new" != "${LK_EPOCH_PENDING:-}" ] || [ ! -f "$_erg_mod/module.prop" ]; then
    LK_EPOCH_PENDING="$_erg_new"
    return 1
  fi
  LK_EPOCH_PENDING=""
  lk_stage epoch_rotate
  lk_phase_ledger_accumulate
  lk_phase_ledger_flush
  lk_smart_feedback_clear
  # Before the epoch closes: the update restarts the recorder, and the next epoch starts from
  # the counters as they are then.
  command -v lk_postnight_epoch_close >/dev/null 2>&1 && lk_postnight_epoch_close
  lk_epoch_close_report
  # Released (and its totals saved) before the archive: the old epoch's recorder_overhead.env
  # moves with its report, and nothing from the old counters is written into the new root.
  lk_wl_release
  lk_epoch_archive identity_change || return 2
  lk_bt_reconnect_stop
  ASB_LK_RESUME_DIR="$LK_OUT_DIR"
  ASB_LK_EPOCH_ROTATED=1
  export ASB_LK_RESUME_DIR ASB_LK_EPOCH_ROTATED
  exec sh "$0" "$LK_HOURS"
}

# ── run ────────────────────────────────────────────────────────────────────
# Full-day logs are a user-requested diagnostic capture. Enable bounded, redacted Bluetooth
# lifecycle evidence by default so a reconnect can be proven without an extra environment flag.
# A tester who explicitly does not want the trace may still start with ASB_BT_RECONNECT_TRACE=0.
: "${ASB_BT_RECONNECT_TRACE:=1}"
export ASB_BT_RECONNECT_TRACE
lk_fresh() {
  [ "$LK_RESUME" = 1 ] && [ -s "$LK_OUT_DIR/$1" ] && return 1
  return 0
}

lk_resume_mark() {
  [ -n "$LK_RESUME_FILE" ] && [ "$LK_MAX_SEC" -eq 0 ] || return 0
  _rmk_tmp="$LK_RESUME_FILE.tmp.$$"
  if { echo "dir=$LK_OUT_DIR"; echo "start=$LK_START_EPOCH"; echo "boot=${ASB_DEBUG_SUPPORT_BOOT_ID:-}"; } > "$_rmk_tmp" 2>/dev/null; then
    mv -f "$_rmk_tmp" "$LK_RESUME_FILE" 2>/dev/null || rm -f "$_rmk_tmp" 2>/dev/null
  fi
  return 0
}

lk_resume_owned() {
  [ -n "$LK_RESUME_FILE" ] && [ -r "$LK_RESUME_FILE" ] || return 1
  [ "$(sed -n 's/^dir=//p' "$LK_RESUME_FILE" 2>/dev/null | head -n 1)" = "$LK_OUT_DIR" ]
}

lk_resume_merge() {
  _rmg_now=$(date +%s)
  if [ -s "$LK_OUT_DIR/.phase_live.tsv" ]; then
    cat "$LK_OUT_DIR/.phase_live.tsv" >> "$LK_OUT_DIR/phase_ledger.tsv" 2>/dev/null
    rm -f "$LK_OUT_DIR/.phase_live.tsv" 2>/dev/null
  fi
  rm -f "$LK_OUT_DIR/.phase_live.tsv.tmp" "$LK_OUT_DIR/.phase_open.tsv" 2>/dev/null
  rm -f "$LK_OUT_DIR"/*.tmp.[0-9]* 2>/dev/null
  _rmg_last="$(awk -F'|' '$1 ~ /^[0-9]+$/ { e = $1 } END { print e }' "$LK_OUT_DIR/battery_trace.txt" 2>/dev/null)"
  case "$_rmg_last" in ''|*[!0-9]*) _rmg_down=-1 ;; *) _rmg_down=$(( _rmg_now - _rmg_last )) ;; esac
  _rmg_ver="$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '|\r')"
  _rmg_rom="$(getprop ro.build.display.id 2>/dev/null | tr -d '|\r')"
  _rmg_why="$(getprop sys.boot.reason 2>/dev/null | tr -d '|\r')"
  [ "${ASB_LK_RESUME_KIND:-}" = restart ] && _rmg_why="same_boot:$(lk_restart_cause "$_rmg_last")"
  [ -s "$LK_OUT_DIR/reboots.txt" ] || echo "# epoch|iso|down_s|module|rom|boot_reason" > "$LK_OUT_DIR/reboots.txt"
  echo "${_rmg_now}|$(date '+%Y-%m-%d %H:%M:%S')|${_rmg_down}|${_rmg_ver}|${_rmg_rom}|${_rmg_why}" >> "$LK_OUT_DIR/reboots.txt"
}

# fix258: bounded log -> native Smart hint. This is not a controller and never writes
# CPU/GPU/VM settings. Two consecutive, comparable jank rows can request an earlier
# native probe; the governor validates freshness/scenario/sequence and performs its
# own A/B measurement. No extra poll, dumpsys call or persistent worker is added.
LK_SF_FILE="${ASB_LK_SMART_FEEDBACK_FILE:-/dev/.asb/log_smart_feedback.env}"
LK_SF_CAPTURE=''
LK_SF_SEQ=0; LK_SF_STREAK=0; LK_SF_SIG=''; LK_SF_PREV_DF=0; LK_SF_PREV_DJ=0
lk_smart_feedback_reset_streak() { LK_SF_STREAK=0; LK_SF_SIG=''; LK_SF_PREV_DF=0; LK_SF_PREV_DJ=0; }
lk_smart_feedback_clear() {
  [ -f "$LK_SF_FILE" ] || return 0
  _sfc="$(sed -n 's/^capture=//p' "$LK_SF_FILE" 2>/dev/null | head -n 1)"
  [ "$_sfc" = "$LK_SF_CAPTURE" ] && rm -f "$LK_SF_FILE" 2>/dev/null || true
}
lk_smart_feedback_observe() {
  [ "${LK_JANK_FEEDBACK_VALID:-0}" = 1 ] || { lk_smart_feedback_reset_streak; return 0; }
  case "${LK_JANK_FEEDBACK_PKG:-}" in ''|-|multi|*systemui*) lk_smart_feedback_reset_streak; return 0 ;; esac
  case "${LK_JANK_FEEDBACK_PHASE:-}" in gaming*|charging*|''|-) lk_smart_feedback_reset_streak; return 0 ;; esac
  [ "${LK_JANK_FEEDBACK_STATE:-mixed}" != mixed ] || { lk_smart_feedback_reset_streak; return 0; }
  lk_state_fields profile smart_mode smart_pkg_detect_ok smart_thermal_veto smart_pkg_hash smart_app_hint smart_bucket_id
  [ "$LKV_profile:$LKV_smart_mode:$LKV_smart_pkg_detect_ok" = smart:1:1 ] || { lk_smart_feedback_reset_streak; return 0; }
  [ "$LKV_smart_thermal_veto" != 1 ] || { lk_smart_feedback_reset_streak; return 0; }
  _sfh="$LKV_smart_pkg_hash"; _sfa="$LKV_smart_app_hint"; _sfb="$LKV_smart_bucket_id"
  case "$_sfh" in ''|*[!0-9a-fA-F]*) lk_smart_feedback_reset_streak; return 0 ;; esac
  [ "${#_sfh}" = 16 ] && [ "$_sfh" != 0000000000000000 ] || { lk_smart_feedback_reset_streak; return 0; }
  case "$_sfa:$_sfb" in *[!0-9:]*|:*|*:) lk_smart_feedback_reset_streak; return 0 ;; esac
  _sfd="${LK_JANK_FEEDBACK_DF:-0}"; _sfj="${LK_JANK_FEEDBACK_DJ:-0}"
  case "$_sfd:$_sfj" in *[!0-9:]*|:*|*:) lk_smart_feedback_reset_streak; return 0 ;; esac
  _sfmin="${ASB_LK_SMART_HINT_MIN_FRAMES:-240}"
  [ "$_sfd" -ge "$_sfmin" ] 2>/dev/null && [ "$_sfj" -gt 0 ] && \
    [ $(( _sfj * 1000 )) -ge $(( _sfd * ${ASB_LK_SMART_HINT_MIN_JANK_X1000:-50} )) ] || {
    lk_smart_feedback_reset_streak; return 0;
  }
  _sfsig="$_sfh:$_sfa:$_sfb:${LK_JANK_FEEDBACK_PKG}:${LK_JANK_FEEDBACK_STATE}"
  if [ "$_sfsig" != "$LK_SF_SIG" ]; then
    LK_SF_STREAK=1; LK_SF_SIG="$_sfsig"; LK_SF_PREV_DF="$_sfd"; LK_SF_PREV_DJ="$_sfj"; return 0
  fi
  LK_SF_STREAK=$((LK_SF_STREAK + 1))
  if [ "$LK_SF_STREAK" -lt 2 ]; then LK_SF_PREV_DF="$_sfd"; LK_SF_PREV_DJ="$_sfj"; return 0; fi
  _sfdf=$((LK_SF_PREV_DF + _sfd)); _sfdj=$((LK_SF_PREV_DJ + _sfj))
  _sfnow="${LK_JANK_FEEDBACK_TS:-$(date +%s)}"; LK_SF_SEQ=$((LK_SF_SEQ + 1))
  _sftmp="$LK_SF_FILE.tmp.$$"
  if ( umask 077; printf '%s\n' \
      'schema=1' "capture=$LK_SF_CAPTURE" "seq=$LK_SF_SEQ" "epoch=$_sfnow" \
      "pkg_hash=$_sfh" "app_hint=$_sfa" "bucket_id=$_sfb" 'rows=2' \
      "frames=$_sfdf" "janky=$_sfdj" "jank_x1000=$(( _sfdj * 1000 / _sfdf ))" > "$_sftmp" ) 2>/dev/null; then
    mv -f "$_sftmp" "$LK_SF_FILE" 2>/dev/null || rm -f "$_sftmp" 2>/dev/null || true
  else
    rm -f "$_sftmp" 2>/dev/null || true
  fi
  # A published hint is deduplicated by capture/seq. Require two fresh qualifying
  # rows before another hint instead of re-requesting probes on every logger poll.
  lk_smart_feedback_reset_streak
}

lk_epoch_prepare_resume
lk_init
lk_epoch_begin
LK_GPU_BUSY_NODE="${ASB_LK_GPU_BUSY_NODE:-$(lk_gpu_busy_node)}"
lk_stage init
lk_recorder_overhead_load
LK_SF_CAPTURE="${LK_START_EPOCH}_$$"
renice -n 10 -p $$ >/dev/null 2>&1 || true
# Publish after lk_init created the per-capture directory. If the user later deletes this
# exact directory, the launcher can safely identify this capture as cancelled/orphaned.
lk_webui_guard_publish_output || { echo '[debug-webui] output marker publish failed'; lk_webui_guard_release; exit 2; }
lk_resume_mark
lk_audio_wakelock_attribution_init
lk_fresh fsm_media_trace.tsv && lk_fsm_media_trace_header
lk_bt_reconnect_start

# trace headers
lk_fresh perf_trace.txt && lk_perf_trace_header
lk_fresh battery_trace.txt && lk_battery_trace_header
lk_fresh display_trace.txt && lk_display_trace_header
lk_fresh jank_trace.tsv && lk_jank_trace_header
lk_display_config_capture
lk_fresh charge_trace.txt && lk_charge_trace_header
lk_fresh asb_features.txt && lk_asb_feature_header
lk_config_watch_init
lk_fresh settings_snapshot.tsv && lk_epoch_meta
lk_fresh screenoff_class_trace.tsv && lk_screenoff_class_trace_header
lk_fresh phase_timeline.txt && { echo "# phase timeline — epoch | iso | phase | trigger"; } > "$LK_OUT_DIR/phase_timeline.txt"
lk_fresh throttle_trace.txt && { echo "# throttle trace — epoch | phase | p0 | p6 | temps | cap_owner"; } > "$LK_OUT_DIR/throttle_trace.txt"
lk_fresh phase_ledger.tsv && printf '# phase\tstart\tend\tstart_pct\tend_pct\tmaxCpuT\tmaxSurfT\tmaxP6\tgpuAvg\tthrottle\twakePeak\tawakePct\tavgMA\trmnetRxBytes\trmnetTxBytes\tcooldown\tdrainMA\tdrainSrc\n' > "$LK_OUT_DIR/phase_ledger.tsv"
[ "$LK_RESUME" = 1 ] && lk_resume_merge
LK_TAG_BEFORE=before; LK_TAG_START=start
[ "$LK_RESUME" = 1 ] && { LK_TAG_BEFORE=resume; LK_TAG_START=resume; }
[ -s "$LK_OUT_DIR/zygisk_observer_start.tsv" ] || lk_zygisk_snapshot start
if [ ! -s "$LK_OUT_DIR/ltpo_video_stats_start.txt" ]; then
  if [ -s /data/adb/asb/ltpo_video.stats ]; then cp /data/adb/asb/ltpo_video.stats "$LK_OUT_DIR/ltpo_video_stats_start.txt" 2>/dev/null
  else printf '0|0|0\n' > "$LK_OUT_DIR/ltpo_video_stats_start.txt" 2>/dev/null; fi
fi
lk_zygisk_snapshot latest

# wakelock baseline + reset
lk_wakelock_kernel_baseline
lk_wakelock_kernel_snapshot "$LK_TAG_START"
lk_wakelock_batterystats_reset
lk_oem_ram_expand_probe "$LK_TAG_START"
lk_oem_toggle_row

# Field 03.12: stopping the infinite log showed "finishing the report" for a long time. Every
# end capture ran one after another: the Bluetooth, Zygisk and stack snapshots, batterystats,
# the "after" state snapshot, netstats and the RAM-expansion probe are binder dumps of several
# seconds each (file times of an hourly snapshot on the phone: about 6 s for the state snapshot
# alone). The report does not read the last three, and the first three are independent of the
# ledger and wakelock work the report waits for. They now run beside it; everything is still
# collected before the recorder releases its lock, and nothing is dropped.
# Background groups do not write the heartbeat (its temp file is named by the recorder's pid).
lk_finalize_mark() {
  [ -n "${LK_OUT_DIR:-}" ] && [ -d "$LK_OUT_DIR" ] || return 0
  _lfm_up=0
  read -r _lfm_up _lfm_rest 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
  printf '%s\t%s\n' "$1" "${_lfm_up:-0}" >> "$LK_OUT_DIR/finalize_trace.tsv" 2>/dev/null || true
}
lk_finalize() {
  [ "${LK_FINALIZED:-0}" = "1" ] && return 0
  LK_FINALIZED=1
  lk_stage finalize
  lk_dc_end
  lk_finalize_mark begin
  lk_smart_feedback_clear
  lk_wl_release
  # L12: a stop from the WebUI followed by the screen going off let the phone suspend inside the
  # finalize - the field capture never reached report_done and was killed at 240 s. A separate
  # lock with a kernel timeout keeps it awake for the finalize only and expires by itself if
  # the recorder is killed, so it can never be left held.
  _lf_wl="${LK_WAKELOCK_NAME}_fin"
  [ -w "$LK_WAKE_LOCK_NODE" ] && echo "$_lf_wl ${ASB_LK_FINALIZE_WL_NS:-180000000000}" > "$LK_WAKE_LOCK_NODE" 2>/dev/null
  (
    lk_stage() { :; }
    LK_SUBTAG=.a
    lk_snapshot_state "after"
    lk_oem_ram_expand_probe "end"
    lk_finalize_mark state_done
  ) &
  _lf_state=$!
  (
    lk_stage() { :; }
    LK_SUBTAG=.b
    lk_bt_reconnect_snapshot "end"
    lk_zygisk_snapshot latest
    # In this group the report waits for: a morning stop has only the start dump otherwise, and
    # the report could not name the app behind the night's traffic (23.12).
    lk_netstats_uid_capture "end"
    command -v lk_stack_snapshot >/dev/null 2>&1 && { lk_codec_observe "$(date +%s)"; lk_kstate_tick "$(date +%s)"; lk_stack_snapshot end; }
    lk_finalize_mark stack_done
  ) &
  _lf_stack=$!
  lk_phase_ledger_accumulate
  lk_phase_ledger_flush
  # The screen-off stretch the stop fell into, and the night's evidence where no snapshot took
  # it yet (a stop in the dark, or within half a minute of the unlock).
  command -v lk_postnight_finalize >/dev/null 2>&1 && lk_postnight_finalize
  lk_wakelock_kernel_snapshot "end"
  lk_wakelock_kernel_delta
  lk_wakelock_batterystats_dump
  lk_wifi_leave_collect
  # Recommendations applied from earlier reports travel with the archive, so its report can judge them.
  [ -s "${ASB_REC_JOURNAL:-/data/adb/asb/rec_journal.tsv}" ] && tail -n 12 "${ASB_REC_JOURNAL:-/data/adb/asb/rec_journal.tsv}" > "$LK_OUT_DIR/rec_journal.tsv" 2>/dev/null
  [ -s "${ASB_LPM_GATE_RESULT:-/data/adb/asb/lpm_gate_result}" ] && head -n 1 "${ASB_LPM_GATE_RESULT:-/data/adb/asb/lpm_gate_result}" > "$LK_OUT_DIR/lpm_gate_result" 2>/dev/null
  lk_finalize_mark wakelocks_done
  wait "$_lf_stack" 2>/dev/null
  lk_bt_reconnect_stop
  lk_emit_phase_summary
  lk_finalize_mark phases_done
  lk_emit_full_day_report
  lk_runlog_tail
  lk_finalize_mark report_done
  # The qdisc failure log carries the tc error text (err=). Without it in the bundle a
  # report can only say "tc refused" - the one line that names the cause stayed on the phone.
  cp /data/adb/asb/qdisc_failures.log "$LK_OUT_DIR/qdisc_failures.log" 2>/dev/null || true
  # V66 test35: ASB's own runtime logs (tmpfs). Lines the in-RAM size cap removed while this
  # capture ran were already appended here as *.cut.log, so the bundle keeps every line.
  for _rl in runtime_apply.log apply_profile.log; do
    cp "/dev/.asb_profile_state/$_rl" "$LK_OUT_DIR/$_rl" 2>/dev/null || true
  done
  command -v lk_emit_drift_summary >/dev/null 2>&1 && lk_emit_drift_summary
  wait "$_lf_state" 2>/dev/null
  lk_finalize_mark end
  [ -w "$LK_WAKE_UNLOCK_NODE" ] && echo "$_lf_wl" > "$LK_WAKE_UNLOCK_NODE" 2>/dev/null
  :
}
lk_on_signal() {
  [ -n "${LK_SLEEP_PID:-}" ] && kill "$LK_SLEEP_PID" 2>/dev/null
  LK_SLEEP_PID=""
  # The WebUI stop removes the resume marker before it signals, so a marker still owned here
  # means the phone is going down (the shutdown property is not always set yet when TERM
  # arrives): keep the marker and the capture continues after boot instead of starting anew.
  if lk_resume_owned; then
    echo "$(date +%s)|$(date '+%Y-%m-%d %H:%M:%S')|${_phase:-unknown}|shutdown" >> "$LK_OUT_DIR/phase_timeline.txt" 2>/dev/null
    lk_wl_release
    lk_bt_reconnect_stop
    lk_webui_guard_release
    rm -f "$LK_OUT_DIR"/*.tmp."$$" 2>/dev/null
    exit 0
  fi
  trap '' TERM INT HUP
  lk_finalize
  lk_resume_owned && rm -f "$LK_RESUME_FILE" 2>/dev/null
  lk_webui_guard_release
  exit 0
}
trap 'lk_on_signal' TERM INT HUP

if [ "$LK_MAX_SEC" -gt 0 ]; then
  echo "[$(date '+%H:%M:%S')] SESSION capture running up to ${LK_HOURS}h. Use the phone normally."
else
  echo "[$(date '+%H:%M:%S')] INFINITE LOG running until it is stopped from the WebUI, across reboots. Use the phone normally."
fi
LK_WIFI_SINCE="$(date '+%Y-%m-%d %H:%M:%S')"

_last_snapshot=$(date +%s)
_last_report=$(date +%s)
_last_wakesnap=$(date +%s)
lk_snapshot_kernel "$LK_TAG_BEFORE"
lk_snapshot_network "$LK_TAG_BEFORE"
lk_sample_gpu_busy
lk_sample_audio
# Resolve the live route counters before opening the first phase, so its mobile
# traffic delta has the same interface identity as later battery-trace rows.
lk_netstats_uid_capture "$LK_TAG_START"
lk_capture_battery_trace_row
lk_snapshot_audio "$LK_TAG_BEFORE"
lk_bt_reconnect_snapshot "$LK_TAG_BEFORE"
if command -v lk_stack_snapshot >/dev/null 2>&1; then
  if [ "$LK_RESUME" = 1 ]; then lk_stack_snapshot "${ASB_LK_RESUME_KIND:-boot}"; else lk_stack_snapshot start; fi
  lk_codec_observe "$(date +%s)"
  lk_kstate_tick "$(date +%s)"
fi
lk_detect_phase "$(date +%s)"; _phase="$LK_PHASE_OUT"
lk_io_scheduler_capture "$(date +%s)" "$_phase" || true
lk_capture_screenoff_class_row "$_phase"
lk_phase_ledger_open "$_phase"
if [ "$LK_RESUME" = 1 ] && [ "${ASB_LK_RESUME_KIND:-}" = restart ]; then
  echo "$(date +%s)|$(date '+%Y-%m-%d %H:%M:%S')|$_phase|restart" >> "$LK_OUT_DIR/phase_timeline.txt"
elif [ "$LK_RESUME" = 1 ]; then
  echo "$(date +%s)|$(date '+%Y-%m-%d %H:%M:%S')|$_phase|reboot" >> "$LK_OUT_DIR/phase_timeline.txt"
else
  echo "$(date +%s)|$(date '+%Y-%m-%d %H:%M:%S')|$_phase|capture_start" >> "$LK_OUT_DIR/phase_timeline.txt"
fi
lk_phase_ledger_live

while : ; do
  lk_epoch; _now="$LK_RV"
  lk_clock_set "$_now"
  _tick_now="$_now"
  _elapsed=$(( _now - LK_START_EPOCH ))
  [ "$LK_MAX_SEC" -gt 0 ] && [ "$_elapsed" -ge "$LK_MAX_SEC" ] && break

  lk_stage sampling
  # A screen-off tick (the screen was off at the last tick) holds the recorder's wakelock only
  # around the cheap sysfs/proc reads below, and leaves the binder-heavy collectors - dumpsys
  # dumps, `settings` - to run without it or to wait for the screen to come on / the next
  # phase change. Field log 16729: the recorder held asb_logkit_<pid> through every stage of
  # every tick, dumpsys included, and it was among the top kernel holders of the night.
  LK_TICK_OFF=0
  case "${LK_LAST_SCREEN:-}" in Asleep|Dozing) LK_TICK_OFF=1 ;; esac
  LK_WL_TICKS=$((LK_WL_TICKS + 1)); [ "$LK_TICK_OFF" = 1 ] && LK_WL_OFF_TICKS=$((LK_WL_OFF_TICKS + 1))
  _rows_done=0; _phase_changed=0
  _tick_t0="$(lk_wl_now_cs)"
  LK_OFF_CPU_T0=""; [ "$LK_TICK_OFF" = 1 ] && { lk_self_cpu_cs; LK_OFF_CPU_T0="$LK_CPU_NOW"; }
  lk_wl_acquire
  lk_epoch_runtime_guard
  _guard_rc=$?
  [ "$_guard_rc" -eq 0 ] || [ "$_guard_rc" -eq 1 ] || exit 2
  LK_TICK_STATUS_OK=0; LK_TICK_STATUS_JSON="$(lk_status_json 2>/dev/null)"; LK_TICK_STATUS_OK=1
  lk_sample_gpu_busy
  if [ "$LK_TICK_OFF" = 1 ]; then
    # Screen off: the sysfs/proc rows now, under the lock; then let the phone sleep.
    lk_stage power_traces
    lk_capture_perf_trace_row
    lk_capture_battery_trace_row
    _rows_done=1
    lk_wl_release tick
  fi
  lk_stage_mark power_dump
  lk_tick_power_read
  [ "$LK_TICK_OFF" = 1 ] && LK_OFF_DUMPS=$(( ${LK_OFF_DUMPS:-0} + 1 ))
  _light=0
  if [ "$LK_TICK_OFF" = 0 ]; then lk_front_sig; lk_light_tick_ok "$_now" && _light=1; fi
  # The tick of a report or an hourly snapshot is a long one: with the full collectors left
  # out as well, two jank rows would be further apart than their reader allows.
  if [ "$_light" = 1 ]; then
    _lt_age=999999
    [ "${LK_WOKE_AT:-0}" != 0 ] && _lt_age=$(( _now - LK_WOKE_AT ))
    case "$_phase" in charging*) _lt_age=999999 ;; esac
    [ $(( _now - _last_report )) -ge "$LK_REPORT_S" ] && [ "$_lt_age" -ge "${LK_REPORT_WAKE_S:-120}" ] && _light=0
    [ $(( _now - _last_snapshot )) -ge "$LK_SNAPSHOT_S" ] && [ "$_lt_age" -ge "${LK_SNAPSHOT_WAKE_S:-600}" ] && _light=0
  fi
  lk_stage_mark audio_dump
  [ "$_light" = 1 ] || lk_audio_quiet || lk_audio_dump
  lk_stage_mark kernel_state
  # Since the lock was let go the phone may have slept inside this tick, for minutes. The phase,
  # the moment of a wake and the rows from here on carry the time it is now: with the time of the
  # tick's start an unlock looked minutes old, and the report ran right after it.
  [ "$LK_TICK_OFF" = 1 ] && { lk_clock_now; _now="$LK_RV"; }
  # Two small file reads each; a row / snapshot only when something changed.
  command -v lk_codec_observe >/dev/null 2>&1 && { lk_codec_observe "$_now"; lk_stack_observe; lk_kstate_tick "$_now" "${LK_LAST_SCREEN:-}" "${LK_TICK_WAKEFULNESS:-}"; }

  # detect phase; on change, flush the ledger and re-open
  lk_stage phase_detection
  lk_detect_phase "$_now"; _new_phase="$LK_PHASE_OUT"
  # A light tick that finds a change after all becomes a full one from here.
  if [ "$_light" = 1 ] && { [ "$_new_phase" != "$_phase" ] || [ "${LK_LAST_SCREEN:-}" != Awake ]; }; then _light=0; lk_audio_dump; fi
  if [ "$LK_TICK_OFF" = 1 ]; then
    case "${LK_LAST_SCREEN:-}" in
      Asleep|Dozing) : ;;
      *) lk_off_cpu_end; LK_TICK_OFF=0; lk_wl_acquire ;;   # the screen came on: the rest is a screen-on tick
    esac
  fi
  if [ "$_new_phase" != "$_phase" ]; then
    _phase_changed=1
    lk_stage phase_transition
    lk_phase_ledger_accumulate
    lk_phase_ledger_flush
    echo "${_now}|$(date '+%Y-%m-%d %H:%M:%S')|${_new_phase}|from:${_phase}" >> "$LK_OUT_DIR/phase_timeline.txt"
    # at every phase boundary, grab a wake snapshot (cheap kernel side)
    lk_wakelock_kernel_snapshot "phase:${_new_phase}"
    # Both snapshots gated on an audio phase, matching the deployed 507 build.
    #
    # My port put the reconnect snapshot after the case instead of inside it, so it fired on
    # every phase transition rather than only audio ones. The recorder is opt-in, so no
    # ordinary capture was affected - but a reconnect trace is about audio, and a snapshot
    # taken entering "idle" spends a logcat read to record nothing.
    case "$_new_phase" in
      audio*|call*)
        lk_snapshot_audio "enter:${_new_phase}"
        # Snapshot Bluetooth only when something Bluetooth-shaped changed.
        #
        # Listening with the screen toggling produces audio_bt -> audio_bt_scr -> audio_bt
        # on every glance, and each entry ran two full dumpsys (bluetooth_manager, audio):
        # 53 snapshots and 4.8 MB in a five-hour capture, most of them identical. Those
        # dumps are generated by system_server, so the measurement was paying for itself
        # in exactly the screen-off audio phases being measured. An audit listed this as
        # an item of its own. The route and the adapter switch are what a reconnect trace
        # is about; when neither moved, the previous snapshot already says it.
        _bt_sig="${LK_AUDIO_ROUTE:-?}|$(settings get global bluetooth_on 2>/dev/null)"
        if [ "$_bt_sig" != "${LK_BT_LAST_SIG:-}" ]; then
          lk_bt_reconnect_snapshot "phase:${_new_phase}"
          LK_BT_LAST_SIG="$_bt_sig"
        fi
        ;;
    esac
    lk_phase_ledger_open "$_new_phase"
    _phase="$_new_phase"
    LK_POLL_S="$(lk_poll_for_phase "$_phase")"
  fi

  # per-poll capture. Dumpsys calls replace this group stage with their own service name.
  lk_stage power_traces
  lk_io_scheduler_capture "$_now" "$_phase" || true
  if [ "$_rows_done" != 1 ]; then
    lk_capture_perf_trace_row
    lk_capture_battery_trace_row
  fi
  lk_stage display_jank
  lk_capture_display_trace_row "$_phase"
  # After the display row: it has just read the wakefulness this needs (fix121).
  lk_stage_mark jank_row
  [ "$_light" = 1 ] || lk_capture_jank_row "$_phase" "${_dscr:-0}"
  [ "$_light" = 1 ] || lk_smart_feedback_observe
  lk_stage feature_traces
  lk_capture_screenoff_class_row "$_phase"
  lk_capture_fsm_media_trace_row "$_phase"
  lk_wakelock_live_row
  # Kernel wake sources per screen-off stretch: read at the two ends of a stretch, a builtin
  # read on the ticks in between.
  command -v lk_wake_stretch_tick >/dev/null 2>&1 && lk_wake_stretch_tick "$_now"
  # Frozen app processes, once an hour for each display state; not on a tick kept light for a game.
  if [ "$_light" != 1 ] && command -v lk_freezer_row >/dev/null 2>&1; then lk_freezer_row "$_now"; fi
  # Five `settings get` calls for switches only a hand on the screen can change: screen-on only,
  # and every five minutes (test6: they ran on every tick).
  if [ "$LK_TICK_OFF" = 1 ]; then LK_WL_DEFERRED=$((LK_WL_DEFERRED + 1))
  elif [ $(( _now - ${LK_OEM_ROW_TS:-0} )) -ge "${LK_OEM_ROW_S:-300}" ]; then LK_OEM_ROW_TS=$_now; lk_oem_toggle_row; fi
  lk_stage_mark watch_rows
  lk_sysui_watch_row
  lk_throttle_row "$_phase"
  # What the user changed, what the charger is doing, and which ASB features are
  # engaged. The first is the one that was missing most: without it a trace shows an
  # effect with no visible cause, because the cause was someone tapping a switch.
  lk_config_watch_row
  lk_charge_trace_row
  lk_stage_mark asb_feature_row
  # A light tick takes the DSP column from the last full one, as a quiet screen-off tick does.
  [ "$_light" = 1 ] && LK_TICK_OFF=1
  lk_asb_feature_row
  [ "$_light" = 1 ] && LK_TICK_OFF=0
  lk_stage_mark charge_wifi
  lk_charge_idle_observe "$_phase"
  lk_wifi_leave_collect
  lk_stage ledger
  lk_phase_ledger_accumulate
  lk_phase_ledger_live
  LK_TICK_COUNT=$((LK_TICK_COUNT + 1))

  # periodic heavier wake snapshot
  if [ $(( _now - _last_wakesnap )) -ge "$LK_WAKE_SNAP_S" ]; then
    lk_stage wake_snapshot
    lk_wakelock_kernel_snapshot "periodic"
    _last_wakesnap=$_now
  fi

  # The report and the hourly snapshot (batterystats, netstats, audio and Bluetooth dumps)
  # wait while the screen is off and run on a later screen-on tick (rules below). Finalize
  # and a stop write the report regardless.
  #
  # test41 (field logs 09.12, test40, three phones): the hourly snapshot held the recorder's
  # wakelock for about 3.5 min each (snapshot_cs / snapshot_n) and the report about 13 s. The
  # old rule let both run on a phase change with the screen off - the first tick after the
  # screen went off is one - and on the very first tick after a night, so every morning unlock
  # started with minutes of batterystats/netstats/audio/Bluetooth dumps on top of the apps
  # waking up. Now: never while the screen is off (a phase change in the dark included), the
  # report not in the first 2 min after the screen comes on, the snapshot not in the first
  # 10 min (on a charger at once), and never both on one tick.
  _heavy_ok=1; _snap_ok=1
  case "${LK_LAST_SCREEN:-}" in Asleep|Dozing) _heavy_ok=0 ;; esac
  [ "$LK_TICK_OFF" = 1 ] && _heavy_ok=0
  _hw_age=999999
  [ "${LK_WOKE_AT:-0}" != 0 ] && _hw_age=$(( _now - LK_WOKE_AT ))
  case "$_phase" in charging*) _hw_age=999999 ;; esac
  [ "$_hw_age" -lt "${LK_REPORT_WAKE_S:-120}" ] && _heavy_ok=0
  [ "$_hw_age" -lt "${LK_SNAPSHOT_WAKE_S:-600}" ] && _snap_ok=0
  # One heavy job per tick. A report that ran while the snapshot was due makes the snapshot
  # wait one tick; on that tick the report yields to it.
  _rep_ok=1
  [ "${LK_SNAP_YIELDED:-0}" = 1 ] && [ "$_heavy_ok" = 1 ] && [ "$_snap_ok" = 1 ] && _rep_ok=0
  # every 30 min or slower (lk_pace_gap; the first after 15): keep the report current for a folder collected at any moment
  if [ $(( _now - _last_report )) -ge "$LK_REPORT_S" ] && [ "$_rep_ok" = 0 ] && [ "$_heavy_ok" = 1 ]; then
    :
  elif [ $(( _now - _last_report )) -ge "$LK_REPORT_S" ] && [ "$_heavy_ok" = 0 ]; then
    [ "${LK_REPORT_WAITING:-0}" = 1 ] || { LK_REPORT_WAITING=1; LK_WL_DEFERRED=$((LK_WL_DEFERRED + 1)); }
  elif [ $(( _now - _last_report )) -ge "$LK_REPORT_S" ]; then
    LK_REPORT_WAITING=0
    lk_stage report
    lk_wl_rearm
    _lkc0="$(lk_wl_now_cs)"
    lk_zygisk_snapshot latest
    lk_emit_phase_summary 2>/dev/null || true
    lk_emit_full_day_report 2>/dev/null || true
    lk_runlog_tail
    _lkc0=$(( $(lk_wl_now_cs) - _lkc0 ))
    LK_REPORT_CS=$(( ${LK_REPORT_CS:-0} + _lkc0 )); LK_REPORT_N=$(( ${LK_REPORT_N:-0} + 1 ))
    _last_report=$_now
    if [ "$LK_REPORT_S" -ge 900 ]; then lk_pace_gap "$_lkc0" "$LK_REPORT_PACE" "$LK_REPORT_LATER_S" "$LK_REPORT_MAX_S"; LK_REPORT_S="$LK_RV"; fi
    [ $(( _now - _last_snapshot )) -ge "$LK_SNAPSHOT_S" ] && LK_SNAP_YIELDED=1
    _snap_ok=0
  fi
  # hourly: full state snapshot + interim reports
  if [ $(( _now - _last_snapshot )) -ge "$LK_SNAPSHOT_S" ] && { [ "$_heavy_ok" = 0 ] || [ "$_snap_ok" = 0 ]; }; then
    [ "${LK_SNAPSHOT_WAITING:-0}" = 1 ] || { LK_SNAPSHOT_WAITING=1; LK_WL_DEFERRED=$((LK_WL_DEFERRED + 1)); }
  elif [ $(( _now - _last_snapshot )) -ge "$LK_SNAPSHOT_S" ]; then
    LK_SNAPSHOT_WAITING=0; LK_SNAP_YIELDED=0
    lk_stage hourly_snapshot
    lk_wl_rearm
    _lkc1="$(lk_wl_now_cs)"
    lk_dc_begin
    lk_snapshot_state "snapshot_${_now}"
    # Refresh the per-UID counters every hour, not only at the very end.
    #
    # The end capture lives in lk_finalize, which only runs when the full 24 h elapses or
    # the capture is stopped cleanly. In practice the folder gets collected after a few
    # hours, so every bundle so far carried netstats_uid_start.txt and nothing to diff it
    # against - the one thing these counters exist for.
    #
    # "latest" is overwritten each hour, so a bundle pulled at any moment has two points.
    lk_netstats_uid_capture "latest"
    lk_snapshot_kernel "hourly"
    lk_snapshot_network "hourly"
    lk_wl_rearm
    lk_snapshot_audio "hourly"
    lk_bt_reconnect_snapshot "hourly"
    lk_dc_end
    lk_verify_caps
    # Android-side wakelock attribution snapshot each hour (works without
    # debugfs). Dumps + refreshes the parsed offenders report, then resets the
    # batterystats window so the next hour is attributed cleanly.
    lk_wl_rearm
    lk_wakelock_batterystats_dump 2>/dev/null || true
    lk_wakelock_batterystats_reset 2>/dev/null || true
    _lkc1=$(( $(lk_wl_now_cs) - _lkc1 ))
    LK_SNAP_CS=$(( ${LK_SNAP_CS:-0} + _lkc1 )); LK_SNAP_N=$(( ${LK_SNAP_N:-0} + 1 ))
    if [ "$LK_SNAPSHOT_S" -ge 3600 ]; then lk_pace_gap "$_lkc1" "$LK_SNAPSHOT_PACE" 3600 "$LK_SNAPSHOT_MAX_S"; LK_SNAPSHOT_S="$LK_RV"; fi
    _last_snapshot=$_now
  fi
  # The night's evidence, half a minute after the screen came on from a long screen-off stretch
  # (not on the tick of the unlock) and not on a tick that ran the report or the hourly snapshot.
  if command -v lk_postnight_tick >/dev/null 2>&1; then
    _pn_busy=0
    if [ "$_last_report" = "$_now" ] || [ "$_last_snapshot" = "$_now" ]; then _pn_busy=1; fi
    lk_postnight_tick "$_now" "$_pn_busy"
  fi

  # The early-boot cadence ends by itself: re-read it each tick until the first hour is over.
  if [ "${LK_EARLY_CADENCE:-1}" = 1 ]; then
    LK_POLL_S="$(lk_poll_for_phase "$_phase")"
    _lec=""; read -r _lec _lecr 2>/dev/null < "${ASB_LK_UPTIME_FILE:-/proc/uptime}" || :
    _lec="${_lec%%.*}"; case "$_lec" in ''|*[!0-9]*) _lec=0 ;; esac
    [ "$_lec" -ge "${LK_EARLY_BOOT_S:-3600}" ] && LK_EARLY_CADENCE=0
  fi
  lk_wl_release tick
  lk_tick_end
  lk_off_cpu_end
  _tick_cs=$(( $(lk_wl_now_cs) - _tick_t0 ))
  lk_tick_plan "$_tick_now" "$_phase" "$_light" "$_rows_done" "$_phase_changed" "$_tick_cs"
  lk_recorder_overhead_save
  lk_sleep_for_tick "$_phase" "$_tick_cs" "$LK_SLEEP_CAP"
  lk_stage sleep
  lk_rest_steps
  sleep "$LK_SLEEP_S" &
  LK_SLEEP_PID=$!
  wait "$LK_SLEEP_PID" 2>/dev/null
  LK_SLEEP_PID=""
  LK_SLEEP_S="${LK_REST_FULL:-$LK_SLEEP_S}"
  # Publish progress at the wake boundary as well as before sleeping. After a normal
  # suspend this immediately replaces the old sleep-stage heartbeat; a recorder that
  # never resumes still becomes stale: the readers age a sleep stage by awake time only.
  lk_stage wake
done

# finalize
lk_finalize
lk_wl_release
lk_finalize
lk_webui_guard_release
echo "[$(date '+%H:%M:%S')] FULL-DAY capture complete. Output: $LK_OUT_DIR"
