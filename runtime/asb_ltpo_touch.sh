#!/system/bin/sh
# ASB integrated LTPO interaction controller (fix236).
# The install-time oplus_vrr_config bind remains a separate, stock-safe ADFR enabler.
set -u

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
STATE_DIR="${ASB_LTPO_STATE_DIR:-/data/adb/asb}"
CONF="$MODDIR/config/governor.conf"
RSTATE="${ASB_LTPO_RSTATE:-/dev/.asb/state}"
DISPLAY_DUMP="${ASB_LTPO_DISPLAY_DUMP:-}"
VIDEO_LOWERED="$STATE_DIR/ltpo_video.lowered"
VIDEO_PID="$STATE_DIR/ltpo_video.pid"
PIDFILE="$STATE_DIR/ltpo_touch.pid"
STOPFILE="$STATE_DIR/ltpo_touch.stop"
HEARTBEAT="$STATE_DIR/ltpo_touch.heartbeat"
# Smart V8 stage 4 (R1): Smart chooses a ceiling per app and kind of use; this owner applies it.
MODES_FILE="$STATE_DIR/ltpo_touch.modes"
CHOICE="${ASB_LTPO_CHOICE:-/dev/.asb/smart_refresh_choice}"
MANUAL="${ASB_LTPO_MANUAL:-/dev/.asb/smart_refresh_manual}"
# What the watcher did, for asbdiag: touches after a pause, rates written, looks held by the camera
# or a game. Its CPU is shown per hour, and nothing told how much use that hour held.
STATS="${ASB_LTPO_STATS:-/dev/.asb/ltpo_touch_stats}"
TOUCHES=0
WRITES=0
HOLDS=0
STARTED=""
ACT=0
LASTW=""
CAPON=0
CHILD=""
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
. "$MODDIR/runtime/asb_ltpo_lock.sh"

_cfg() {
  grep -E "^$1=" "$CONF" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d ' \r'
}
_display_modes() {
  if [ -n "$DISPLAY_DUMP" ]; then cat "$DISPLAY_DUMP" 2>/dev/null
  else dumpsys display 2>/dev/null; fi \
    | sed -n 's/.*DisplayMode{id=[0-9]*,.*peakRefreshRate=\([0-9.]*\).*/\1/p'
}
# V67: the mode list is read once at start (it was three `dumpsys display` runs in a row).
_max_mode() {
  printf '%s\n' "$MODES_RAW" | awk '{ v=int($1+0.5); if(v>m)m=v } END { if(m>=30 && m<=480) print m }'
}
_idle_modes() {
  printf '%s\n' "$MODES_RAW" | awk -v max="$MAX" -v idle="$IDLE" '
    { v=int($1+0.5); if(v>=30 && v<=480 && v<max && v>idle && !seen[v]++) print v }
  ' | sort -rn
}
_get() { command -v asb_set_get >/dev/null 2>&1 && asb_set_get system "$1" || settings get system "$1" 2>/dev/null | sed 's/^null$//'; }
# V67: once Settings answered cleanly at start, a touch write is one `settings put`; the checked
# asb_set_put (put, read back, provider fallback) stays for devices where the cmd bridge fails.
# V67-test6: `settings` is a shell script around `cmd settings`; where `cmd` answers it is called
# directly - one process per write instead of a shell and its child.
_put() {
  WRITES=$((WRITES + 1))
  if [ "$SETFAST" = 2 ]; then cmd settings put system "$1" "$2" >/dev/null 2>&1; return; fi
  if [ "$SETFAST" = 1 ]; then command settings put system "$1" "$2" >/dev/null 2>&1; return; fi
  command -v asb_set_put >/dev/null 2>&1 && asb_set_put system "$1" "$2" || settings put system "$1" "$2" >/dev/null 2>&1
}
SETFAST=0
_peak_write() {
  _pw="$1"
  # test15 (field logs: this watcher at 4-7 times the governor's CPU): the lock is an ln and
  # an rm process around every write, and it guards the video watcher's record. Two cases need
  # neither, and change nothing about when or what is written:
  _pwl=1
  if [ ! -f "$VIDEO_LOWERED" ]; then
    # - the value is the one this watcher wrote last and no live read is due (no ceiling):
    #   the section below would write nothing;
    [ "$CAPON" = 1 ] || [ "$LASTW" != "$_pw" ] || return 0
    # - no video watcher is running (its pid file) and nobody is inside the section now:
    #   no record can appear under this write. A stale pid file only keeps the lock in use.
    [ -f "$VIDEO_PID" ] || [ -L "$ASB_LTPO_LOCK_DIR" ] || [ -d "$ASB_LTPO_LOCK_DIR" ] || _pwl=0
  fi
  # The existence check, ownership-record edit and Settings write are one contract.
  # Otherwise video can publish its record between our check and write, and the touch
  # value can overwrite the content-matched rate (or lose the video restore target).
  [ "$_pwl" = 0 ] || asb_ltpo_lock || return 1
  if [ -f "$VIDEO_LOWERED" ]; then
    # The video owner currently holds the live value. Change only the value it will
    # restore; never fight its 24/30/60 fps request.
    asb_ltpo_set_orig "$VIDEO_LOWERED" "$_pw"
    _pw_rc=$?
    LASTW="$_pw"
  else
    # V67: the live value is read only while Smart's ceiling is in force (the hand-set guard
    # below needs it); otherwise our own last write is the reference - one Settings call less
    # per step of every touch.
    _pw_cur="$LASTW"
    [ "$CAPON" = 1 ] && _pw_cur="$(_get peak_refresh_rate)"
    # A value nobody here wrote while Smart's ceiling is in force is the user's own choice:
    # counted for Smart's refresh guard (it ends the ceiling), then applied over as before.
    if [ "$CAPON" = 1 ] && [ -n "$LASTW" ] && [ -n "$_pw_cur" ] && [ "$_pw_cur" != "$LASTW" ]; then
      _mc=0; [ -f "$MANUAL" ] && { read -r _mc < "$MANUAL"; } 2>/dev/null
      case "$_mc" in ''|*[!0-9]*) _mc=0 ;; esac
      printf '%s\n' "$((_mc + 1))" > "$MANUAL" 2>/dev/null
    fi
    [ "$_pw_cur" = "$_pw" ] || _put peak_refresh_rate "$_pw"
    _pw_rc=$?
    LASTW="$_pw"
  fi
  [ "$_pwl" = 0 ] || asb_ltpo_unlock
  return "$_pw_rc"
}
_find_touch() {
  if [ -n "${ASB_LTPO_TOUCH_DEVICE:-}" ] && [ -e "$ASB_LTPO_TOUCH_DEVICE" ]; then
    printf '%s\n' "$ASB_LTPO_TOUCH_DEVICE"; return 0
  fi
  for _d in /dev/input/event*; do
    [ -e "$_d" ] || continue
    if getevent -pl "$_d" 2>/dev/null | grep -q 'ABS_MT_POSITION_X'; then
      printf '%s\n' "$_d"; return 0
    fi
  done
  return 1
}
_wait_event() {
  if [ -n "$CHILD" ] && [ -z "${1:-}" ]; then :   # the parked getevent of the FIFO window
  elif [ -n "${1:-}" ]; then timeout "$1" getevent -qc 1 "$DEV" >/dev/null 2>&1 &
  else getevent -qc 1 "$DEV" >/dev/null 2>&1 & fi
  CHILD=$!
  wait "$CHILD" 2>/dev/null
  _rc=$?
  CHILD=""
  case "$_rc" in
    0) return 0 ;;
    124) return 1 ;;
    *) return 2 ;;
  esac
}
# V67-test10: the wait in the governor's own binary (src/asb_touchwait.h). A gesture of any length
# is one process that looks twice a second, so nothing is started while a finger moves; the
# silence is counted from the last touch report itself. Used when the installed binary answers the
# probe; otherwise the FIFO window or the timeout loop below stays.
TW="${ASB_LTPO_TOUCHWAIT:-$MODDIR/bin/asb}"
# $1 = quiet|event, $2 = seconds (event: 0 = wait for good). The answers of _wait_event.
# Smart's ceiling file is watched inside a gesture only: rewritten while the panel idles it
# would read as a touch and lift the rate with nobody there.
_native_wait() {
  _nf=""; [ "$1" = quiet ] && _nf="$CHOICE"
  "$TW" --touch-wait "$1" "$DEV" "$2" "$STOPFILE" "$_nf" >/dev/null 2>&1 &
  CHILD=$!
  wait "$CHILD" 2>/dev/null; _nw=$?
  CHILD=""
  case "$_nw" in 0) return 0 ;; 1|3) return 1 ;; *) return 2 ;; esac
}
# The same waits asked of one process that stays (asb --touch-wait serve): the question goes down
# its stdin and the answer is read with the shell's own read. A tap and the pause after it started
# three waits and two greps on the governor's state; now it starts only the rate writes. The two
# FIFOs lose their names once both ends are open, and the process ends with this shell. A build
# without it keeps the wait above. The answers of _wait_event; FLAGS holds what the state file
# said when the time was over (h = camera or a game holds the rate, c = a camera stream is open).
FLAGS=""
_serve_init() {
  [ "$(timeout 5 "$TW" --touch-wait probe-serve 2>/dev/null)" = touchserve1 ] || return 1
  _sq="$STATE_DIR/ltpo_touch.ask"; _sr="$STATE_DIR/ltpo_touch.answer"
  rm -f "$_sq" "$_sr" 2>/dev/null
  mkfifo "$_sq" "$_sr" 2>/dev/null || { rm -f "$_sq" "$_sr" 2>/dev/null; return 1; }
  exec 3<>"$_sq"
  "$TW" --touch-wait serve "$DEV" "$STOPFILE" "$CHOICE" "$RSTATE" < "$_sq" > "$_sr" 2>/dev/null 3>&- &
  CHILD=$!
  exec 4<"$_sr"
  rm -f "$_sq" "$_sr" 2>/dev/null
  NAP=serve
}
_serve_wait() {
  FLAGS=""; _st=0
  echo "$1 $2" >&3
  while :; do
    _sa=""; read -r _sa <&4 2>/dev/null
    [ -z "$_sa" ] || break
    # Nothing read: a signal cut the read short, or the process is gone (then every read is empty).
    _st=$((_st + 1)); [ "$_st" -lt 5 ] || return 2
  done
  case "$_sa" in 0) return 0 ;; 1*|3) FLAGS="${_sa#?}"; return 1 ;; *) return 2 ;; esac
}
_native() { if [ "$NAP" = serve ]; then _serve_wait "$1" "$2"; else _native_wait "$1" "$2"; fi; }
# Camera and games can animate without touch: 0 = one of them holds the rate.
_held() {
  if [ "$NAP" = serve ]; then case "$FLAGS" in *h*) return 0 ;; esac; return 1; fi
  grep -Eq '^camera_hold=1$|^state=GAMING$' "$RSTATE" 2>/dev/null
}
_stats() {
  { echo "since=$STARTED touches=$TOUCHES writes=$WRITES holds=$HOLDS"; } 2>/dev/null > "$STATS"
}
# V67: the active state without a process per look. One getevent stays parked on the panel and
# a 0.5 s look is a read timeout on our own FIFO (a shell builtin), so a continuous touch costs
# one getevent per look instead of timeout + getevent + sleep, and the quiet countdown costs
# none. Every asbdiag showed this watcher at 90-300 s of CPU per hour. Used only when the shell
# passes the FIFO read probe below; otherwise the timeout/sleep loop stays.
NAP=""
NAPFIFO="$STATE_DIR/ltpo_touch.nap"
_nap_init() {
  rm -f "$NAPFIFO" 2>/dev/null
  mkfifo "$NAPFIFO" 2>/dev/null || return 1
  exec 3<>"$NAPFIFO" || { rm -f "$NAPFIFO"; return 1; }
  # The probe line is there, so a shell that knows fractional `read -t` returns it at once;
  # one that does not fails with a usage error instead of blocking.
  printf 'x\n' >&3
  _np=""; read -r -t 0.5 _np <&3 2>/dev/null || _np=""
  [ "$_np" = x ] || { exec 3>&-; rm -f "$NAPFIFO"; return 1; }
  NAP=read
}
# 0 = the parked getevent finished, 1 = still waiting, 2 = it ended with an error.
_child_done() {
  _cst=""
  { read -r _cst < "/proc/$CHILD/stat"; } 2>/dev/null
  set -- $_cst
  [ -n "$_cst" ] && [ "${3:-}" != Z ] && return 1
  wait "$CHILD" 2>/dev/null; _crc=$?; CHILD=""
  [ "$_crc" = 0 ] && return 0
  return 2
}
# $1 = quiet seconds before the next step down. The parked getevent is kept over a step (test6):
# the next window, and the idle wait, go on with the same one.
_active_window() {
  _q=0; _aw=$(( ${1:-$TIMEOUT} * 2 ))
  while :; do
    if [ -z "$CHILD" ]; then getevent -qc 1 "$DEV" >/dev/null 2>&1 & CHILD=$!; fi
    read -r -t 0.5 _nap <&3 2>/dev/null; _rr=$?
    [ ! -f "$STOPFILE" ] || return 1
    _child_done; _cd=$?
    # mksh ends a timed read early with status 2 when a child exits (EINTR); busybox ash and
    # bash keep waiting. Finish the look with no child left to interrupt it.
    [ "$_cd" = 0 ] && [ "$_rr" = 2 ] && read -r -t 0.5 _nap <&3 2>/dev/null
    [ "$_cd" = 0 ] && return 0
    [ "$_cd" = 2 ] && return 2
    _q=$((_q + 1))
    [ "$_q" -lt "$_aw" ] || return 1
  done
}
SFSTATE="$STATE_DIR/ltpo_peak_force.state"
SFUNSUP="$STATE_DIR/ltpo_peak_force.unsupported"
PEAK_FORCE=0
SFID=""
SFHZ=""
SFTS=0
SFONE=0
SFON=0
SFFAIL=0
_sf_mode() {
  if [ -n "$DISPLAY_DUMP" ]; then cat "$DISPLAY_DUMP" 2>/dev/null
  else dumpsys display 2>/dev/null; fi | awk '
    function field(s, k,   r) { r = ""; if (match(s, k "=[0-9.]+")) r = substr(s, RSTART + length(k) + 1, RLENGTH - length(k) - 1); return r }
    /mActiveSfDisplayMode=DisplayMode\{/ { aw = field($0, "width") "x" field($0, "height"); next }
    /DisplayMode\{id=[0-9]+, width=/ {
      id = field($0, "id"); wh = field($0, "width") "x" field($0, "height"); pk = field($0, "peakRefreshRate") + 0
      if (id != "" && !((id SUBSEP wh) in seen)) { seen[id SUBSEP wh] = 1; n++; ids[n] = id; whs[n] = wh; pks[n] = pk }
    }
    END {
      if (aw == "" || aw == "x") exit
      b = 0; bp = 0
      for (i = 1; i <= n; i++) if (whs[i] == aw && pks[i] > bp) { bp = pks[i]; b = i }
      one = 1; for (i = 2; i <= n; i++) if (whs[i] != whs[1]) one = 0
      if (b > 0) printf "%s %d %d\n", ids[b], int(bp + 0.5), one
    }'
}
_sf_force() {
  _now_s="$(date +%s 2>/dev/null || echo 0)"
  # The id belongs to the resolution in use, so it is read again after 30 s - by a whole display
  # dump before the touch gets its rate. A panel with one resolution cannot change it.
  if [ -z "$SFID" ] || { [ "$SFONE" != 1 ] && [ $(( _now_s - SFTS )) -ge 30 ]; } 2>/dev/null; then
    _sm="$(_sf_mode)"
    SFTS="$_now_s"
    SFONE="${_sm##* }"; _sm="${_sm% *}"; SFID="${_sm%% *}"; SFHZ="${_sm##* }"
    case "$SFID$SFHZ" in ''|*[!0-9]*) SFID=""; SFHZ="" ;; esac
  fi
  [ -n "$SFID" ] || return 1
  _sr="$(service call SurfaceFlinger 1035 i32 "$SFID" 2>&1)"
  case "$_sr" in
    *rror*|*xception*|'') SFFAIL=$((SFFAIL + 1)); SFONE=0
      if [ "$SFFAIL" -ge 3 ]; then
        PEAK_FORCE=0
        printf 'reason=refused\n' > "$SFUNSUP" 2>/dev/null
        printf 'state=unsupported\n' > "$SFSTATE" 2>/dev/null
      fi
      return 1 ;;
  esac
  SFFAIL=0
  SFON=1
  printf 'state=forced\nmode=%s\nhz=%s\n' "$SFID" "$SFHZ" > "$SFSTATE" 2>/dev/null
  return 0
}
_sf_release() {
  [ "$SFON" = 1 ] || return 0
  service call SurfaceFlinger 1035 i32 -1 >/dev/null 2>&1
  SFON=0
  [ "$PEAK_FORCE" = 1 ] && printf 'state=idle\nmode=%s\nhz=%s\n' "$SFID" "$SFHZ" > "$SFSTATE" 2>/dev/null
  return 0
}
_cap_read() {
  ACT="$MAX"; CAPON=0
  [ -f "$CHOICE" ] || return 0
  _cr=""
  while IFS='=' read -r _ck _cv; do [ "$_ck" = cap ] && _cr="$_cv"; done < "$CHOICE"
  case "$_cr" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_cr" -lt "$MAX" ] && [ "$_cr" -ge "$IDLE" ] && [ "$_cr" -ge 60 ] || return 0
  case " $ALLMODES " in *" $_cr "*) ACT="$_cr"; CAPON=1 ;; esac
  return 0
}
_active() {
  _cap_read
  _peak_write "$ACT.0" && { true > "$HEARTBEAT"; } 2>/dev/null || true
  [ "$PEAK_FORCE" = 1 ] && _sf_force
  return 0
}
_idle_rate() {
  _sf_release
  _peak_write "$1.0" && { true > "$HEARTBEAT"; } 2>/dev/null || true
}
# test15: the governor prints camera_stream=1 while a camera stream is open - a viewfinder in
# any app, not only the camera app camera_hold= stands for. It is moving content nobody touches,
# so the quiet steps then stop at 60 Hz (CAMFLOOR, the lowest panel mode from 60 up). Asked only
# for a rate below 60: the shipped idle rate of 60 never reads the file for it, and a governor
# that does not print the key changes nothing. $1 = the rate about to be written, answer in _cf.
CAMFLOOR=""
_cam_floor() {
  _cf="$1"
  [ "$1" -lt 60 ] 2>/dev/null && [ "$CAMFLOOR" -gt "$1" ] 2>/dev/null || return 0
  if [ "${NAP:-}" = serve ]; then case "$FLAGS" in *c*) _cf="$CAMFLOOR" ;; esac; return 0; fi
  grep -q '^camera_stream=1$' "$RSTATE" 2>/dev/null && _cf="$CAMFLOOR"
  return 0
}
# The rate of quiet step $1 below the active one, empty = go to the idle rate.
# V67-test6: a 165 Hz panel advertises 144, 120, 90 and 60, so every tap ended in four writes,
# each a Settings change and a panel mode switch (23-120 s of CPU an hour in the field logs).
# Fast and Balanced take one step - the highest mode up to 120 Hz, which still carries the end of
# a fling - and then the idle rate. Gentle and a config without the preset walk every mode.
_step_mode() {
  _next=""; _ni=0; _first=""
  for _sv in $STEPS; do
    [ "$_sv" -gt 0 ] 2>/dev/null && [ "$_sv" -lt "$ACT" ] 2>/dev/null || continue
    if [ "$LADDER" = full ]; then
      _ni=$((_ni + 1)); [ "$_ni" = "$1" ] && { _next="$_sv"; return 0; }
      continue
    fi
    [ "$1" = 1 ] || return 0
    [ -n "$_first" ] || _first="$_sv"
    [ "$_sv" -gt 120 ] || { _next="$_sv"; return 0; }
  done
  _next="$_first"
}
_cleanup() {
  _clean_rc="${1:-0}"
  [ -n "$CHILD" ] && kill "$CHILD" 2>/dev/null || true
  _sf_release
  rm -f "$PIDFILE" "$STOPFILE" "$HEARTBEAT" "$MODES_FILE" "$NAPFIFO" "$STATS" 2>/dev/null
  exit "$_clean_rc"
}
trap _cleanup TERM INT HUP

[ "$(_cfg ltpo_force)" = "1" ] || exit 0
mkdir -p "$STATE_DIR" 2>/dev/null
rm -f "$STOPFILE" 2>/dev/null
# Publish ownership only after input and panel discovery both succeed. The apply owner
# uses this PID as the handover barrier: an early failure must leave the external LTPO
# writer running instead of pausing it and then silently losing touch switching.
DEV="$(_find_touch)" || exit 1
command -v timeout >/dev/null 2>&1 || exit 1
MODES_RAW="$(_display_modes)"
MAX="$(_max_mode)"
case "$MAX" in ''|*[!0-9]*) exit 1 ;; esac
printf '%s\n' "$$" > "$PIDFILE" 2>/dev/null || exit 1
# A transition marker is evidence for status/diagnostics. It is deliberately not a
# stale-PID restart timer: a healthy idle watcher may block in getevent indefinitely.
touch "$HEARTBEAT" 2>/dev/null || true
# Probe once: toybox supports fractional delays, some older sleep applets do not.
# test65: 0.5 s between looks during a continuous touch (was 0.2 s): two getevent starts a
# second instead of five; the finger-lift timeout below is unchanged.
SLEEP_STEP=0.5
sleep 0.01 2>/dev/null || SLEEP_STEP=1
IDLE="$(_cfg ltpo_idle_rate)"; [ -n "$IDLE" ] || IDLE=60
case "$IDLE" in ''|*[!0-9]*) IDLE=60 ;; esac
[ "$IDLE" -ge 30 ] 2>/dev/null || IDLE=30
[ "$IDLE" -le "$MAX" ] 2>/dev/null || IDLE="$MAX"
TIMEOUT="$(_cfg ltpo_idle_s)"; [ -n "$TIMEOUT" ] || TIMEOUT=2
case "$TIMEOUT" in ''|*[!0-9]*) TIMEOUT=2 ;; esac
[ "$TIMEOUT" -ge 1 ] 2>/dev/null || TIMEOUT=1
[ "$TIMEOUT" -le 15 ] 2>/dev/null || TIMEOUT=15
STEP_TIMEOUT="$(_cfg ltpo_idle_step_s)"; [ -n "$STEP_TIMEOUT" ] || STEP_TIMEOUT=1
case "$STEP_TIMEOUT" in ''|*[!0-9]*) STEP_TIMEOUT=1 ;; esac
[ "$STEP_TIMEOUT" -ge 1 ] 2>/dev/null || STEP_TIMEOUT=1
[ "$STEP_TIMEOUT" -le 5 ] 2>/dev/null || STEP_TIMEOUT=5
# A single user preset owns both delays. Missing key = legacy config: retain its internal
# values. Unknown values fail back to the shipped balanced timing instead of disabling LTPO.
LADDER=full
case "$(_cfg ltpo_idle_speed)" in
  fast) TIMEOUT=1; STEP_TIMEOUT=1; LADDER=short ;;
  gentle) TIMEOUT=5; STEP_TIMEOUT=3 ;;
  balanced) TIMEOUT=2; STEP_TIMEOUT=1; LADDER=short ;;
  '') : ;;
  *) TIMEOUT=2; STEP_TIMEOUT=1; LADDER=short ;;
esac
STEPS="$(_idle_modes)"
ALLMODES="$(printf '%s\n' "$MODES_RAW" | awk '{ v=int($1+0.5); if(v>=30 && v<=480 && !seen[v]++) print v }' | sort -rn | tr '\n' ' ')"
printf 'max=%s\nmodes=%s\n' "$MAX" "$ALLMODES" > "$MODES_FILE" 2>/dev/null || true
for _cm in $ALLMODES; do [ "$_cm" -ge 60 ] 2>/dev/null && CAMFLOOR="$_cm"; done

if [ "$(_cfg ltpo_peak_force)" = 1 ] && [ ! -f "$SFUNSUP" ] && command -v service >/dev/null 2>&1; then
  PEAK_FORCE=1
  SFON=1
  _sf_release
elif [ "$(_cfg ltpo_peak_force)" != 1 ]; then
  rm -f "$SFSTATE" "$SFUNSUP" 2>/dev/null
fi
_sf_probe="$(command settings get system peak_refresh_rate 2>/dev/null)"
case "$_sf_probe" in *'Failure calling service'*|*'Exception occurred'*|*'Error:'*|*"Can't find service"*) ;; *) [ -n "$_sf_probe" ] && SETFAST=1 ;; esac
if [ "$SETFAST" = 1 ] && command -v cmd >/dev/null 2>&1 && \
   [ "$(cmd settings get system peak_refresh_rate 2>/dev/null)" = "$_sf_probe" ]; then SETFAST=2; fi
{ read -r STARTED _sx < /proc/uptime; } 2>/dev/null; STARTED="${STARTED%%.*}"
if [ -x "$TW" ] && _serve_init; then :
elif [ -x "$TW" ] && [ "$(timeout 5 "$TW" --touch-wait probe 2>/dev/null)" = touchwait1 ]; then NAP=native
else _nap_init || NAP=""; fi
state=active
step=0
HOLD=0
_active
while [ ! -f "$STOPFILE" ] && [ -e "$DEV" ]; do
  if [ "$NAP" = serve ] || [ "$NAP" = native ]; then
    case "$state" in
      # held up by the camera or a game: the next touch, or another look in ten seconds
      active) if [ "$HOLD" = 1 ]; then _native event 10; else _native quiet "$TIMEOUT"; fi ;;
      settling) _native event "$STEP_TIMEOUT" ;;
      *) _native event 0 ;;
    esac
    _event_rc=$?
    HOLD=0
  elif [ "$state" = idle ]; then
    _wait_event ""
    _event_rc=$?
  elif [ "$state" = settling ] && [ "$NAP" != read ]; then
    _wait_event "$STEP_TIMEOUT"
    _event_rc=$?
  elif [ "$NAP" = read ]; then
    if [ "$state" = settling ]; then _active_window "$STEP_TIMEOUT"; else _active_window "$TIMEOUT"; fi
    _event_rc=$?
  else
    _wait_event "$TIMEOUT"
    _event_rc=$?
  fi
  [ ! -f "$STOPFILE" ] || break
  case "$_event_rc" in
    0)
      # L12: a finger still on the glass changes nothing once active is written. Re-running
      # _active cost a lock, a Settings read and an unlock every 200 ms of a scroll.
      _was="$state"
      [ "$_was" = active ] || TOUCHES=$((TOUCHES + 1))
      state=active
      step=0
      _cap_read
      [ "$_was" = active ] && [ "$LASTW" = "$ACT.0" ] || _active
      # Consume a complete gesture at a bounded rate; this is an event wait, not a timer.
      # (The FIFO window already paces itself.)
      case "$NAP" in read|native|serve) ;; *) sleep "$SLEEP_STEP" ;; esac
      ;;
    1)
      # The governor state is read only at this transition, never in a polling loop.
      if _held; then
        HOLDS=$((HOLDS + 1))
        if [ "$state" = settling ]; then state=active; step=0; _active; fi
        HOLD=1
        continue
      fi
      if [ "$state" = active ]; then step=1; else step=$((step + 1)); fi
      _step_mode "$step"
      _cam_floor "${_next:-$IDLE}"
      # Stopped at the camera floor: there is no lower step to wait for.
      [ "$_cf" = "${_next:-$IDLE}" ] || _next=""
      if [ -n "$_next" ]; then
        state=settling
        _idle_rate "$_next"
      else
        state=idle
        _idle_rate "$_cf"
        _stats
      fi
      ;;
    *)
      _active
      _cleanup 1
      ;;
  esac
done
_cleanup
