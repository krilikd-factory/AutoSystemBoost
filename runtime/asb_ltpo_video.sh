#!/system/bin/sh
# asb_ltpo_video.sh - the lowest judder-free refresh rate while a video plays (ltpo_video=1).
#
# WHY
#
# A field capture of YouTube on the OnePlus 15: the video's SurfaceView asks for
# "30 Hz ExactOrMultiple", the OEM caps the render range at 0-90, and SurfaceFlinger picks
# 90 Hz - three panel refreshes per video frame where two are enough. Nothing is wrong with
# that choice for smoothness; it is just more refreshes than the content can use, for as
# long as the video runs. 60 Hz shows the same 30 fps with the same even cadence.
#
# The panel has no "video" mode to ask for, and Android exposes no per-app lever a module
# could use safely. What it does expose is the user's own ceiling, peak_refresh_rate. So
# this lowers that ceiling to the smallest panel mode that is an exact multiple of the
# video, and only while nothing else could notice.
#
# WHAT "NOTHING ELSE COULD NOTICE" MEANS HERE - every one of these must hold:
#   - the screen is on and audio is actually playing (kernel PCM state, no dumpsys),
#   - a layer asks for an explicit 30 or 60 fps with Exact/ExactOrMultiple compatibility,
#     which is what video players do and UI does not,
#   - no layer at all asks for a High frame-rate category (an animation, a touch hint),
#   - the governor is not in its GAMING state,
#   - the touchscreen has been quiet for 3 s.
# 24, 25 and 50 fps have no judder-free mode at or below 60, so they are left alone: a
# lower rate with uneven cadence is a worse picture, not a saving.
#
# AND IT LETS GO AT ONCE: the first touch (a background getevent writes the old value back
# the moment the screen is touched), the end of playback, the video layer going away, a
# high-category request, the screen turning off, or the switch going off. If the value is
# changed by anyone else while lowered - the user in Settings, the OEM - that value is
# theirs and is left alone.
#
# The record is written BEFORE the setting, so a crash or a reboot mid-video is repaired
# by the next reconcile (boot runs one) rather than leaving the phone at 60 Hz.

MODID="AutoSystemBoost"
MODDIR="${MODDIR:-/data/adb/modules/$MODID}"
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
CONF="$MODDIR/config/governor.conf"
STATE_DIR="${ASB_LTPO_STATE_DIR:-/data/adb/asb}"
RSTATE="${ASB_LTPO_RSTATE:-/dev/.asb/state}"
ASOUND="${ASB_LTPO_ASOUND:-/proc/asound}"
BL_ROOT="${ASB_LTPO_BACKLIGHT:-/sys/class/backlight}"
PIDF="$STATE_DIR/ltpo_video.pid"
GUARD="$STATE_DIR/ltpo_video.guard"
LOWERED="$STATE_DIR/ltpo_video.lowered"
STAT="$STATE_DIR/ltpo_video.stats"
LOG="$STATE_DIR/ltpo_video.log"
TOUCHDEV="$STATE_DIR/ltpo_video.touchdev"
TOUCH_AT="$STATE_DIR/ltpo_video.touch_at"
. "$MODDIR/runtime/asb_ltpo_lock.sh"
# test65: the binder-free playback probe (audioserver's AudioOut threads) for phones without
# readable PCM status; dumpsys audio stays the fallback when it has no answer.
[ -r "$MODDIR/runtime/asb_audio_activity.sh" ] && . "$MODDIR/runtime/asb_audio_activity.sh"
COVERED="$STATE_DIR/ltpo_video.covered"
QUIET_S="${ASB_LTPO_QUIET_S:-3}"
# Right after a touch gave the rate back, the next lower waits for a longer quiet (fix136).
# Reading comments under a playing video touched, went quiet for 3 s, touched again: every
# pause was a 165 -> 60 -> 165 Hz switch, and an LTPO panel can show each switch as a short
# brightness/gamma step. An OP15 evening: 319 lowers, 319 touch restores in ~3.5 h.
REARM_S="${ASB_LTPO_REARM_S:-60}"
REARM_QUIET_S="${ASB_LTPO_REARM_QUIET_S:-10}"
# While lowered, how often the SurfaceFlinger dump re-checks that the video is still there
# at the same rate. Playback stopping, the screen going off and a touch are all noticed
# without it (PCM state, backlight, the touch guard), so it only has to catch a change of
# content under continuing audio - 30 s is enough, and each dump runs on SF's own thread.
LOWERED_RECHECK_S="${ASB_LTPO_RECHECK_S:-30}"

_cfg() { grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'; }
_has() { command -v "$1" >/dev/null 2>&1; }
_now() { date +%s 2>/dev/null || echo 0; }
_enabled() { [ "$(_cfg ltpo_video)" = 1 ]; }
_log() {
  mkdir -p "$STATE_DIR" 2>/dev/null
  printf '%s ltpo_video: %s\n' "$(date '+%F %T' 2>/dev/null || echo now)" "$*" >> "$LOG" 2>/dev/null
  tail -n 40 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" 2>/dev/null || true
}
_get() { if _has asb_set_get; then asb_set_get system peak_refresh_rate; else settings get system peak_refresh_rate 2>/dev/null | sed 's/^null$//'; fi; }
_put() { if _has asb_set_put; then asb_set_put system peak_refresh_rate "$1"; else settings put system peak_refresh_rate "$1" >/dev/null 2>&1; fi; }
_del() { if _has asb_set_del; then asb_set_del system peak_refresh_rate; else settings delete system peak_refresh_rate >/dev/null 2>&1; fi; }
_int() { printf '%s' "$1" | awk '{ printf "%d", $1 + 0.5 }'; }

# Counters for the diag/WebUI: lowers, touch restores, seconds spent lowered.
_stat_bump() {   # $1=field $2=add
  _l=0; _t=0; _s=0
  [ -f "$STAT" ] && IFS='|' read -r _l _t _s < "$STAT" 2>/dev/null
  case "$1" in
    lowers) _l=$(( ${_l:-0} + $2 )) ;;
    touch)  _t=$(( ${_t:-0} + $2 )) ;;
    secs)   _s=$(( ${_s:-0} + $2 )) ;;
  esac
  printf '%s|%s|%s\n' "${_l:-0}" "${_t:-0}" "${_s:-0}" > "$STAT" 2>/dev/null
}

# --- signals -------------------------------------------------------------------------

_screen_on() {
  _seen=0
  for _b in "$BL_ROOT"/*/brightness; do
    [ -r "$_b" ] || continue
    _seen=1
    [ "$(cat "$_b" 2>/dev/null)" -gt 0 ] 2>/dev/null && return 0
  done
  [ "$_seen" = 1 ] && return 1
  [ "$(sed -n 's/^screen=//p' "$RSTATE" 2>/dev/null | head -1)" = 1 ]
}

# Kernel PCM state: a file read, no binder call. dumpsys audio only where this kernel
# exposes no PCM status files at all.
# The state is the status file's first line, so the read builtin answers without a fork.
_audio_live() {
  _any=0
  for _f in "$ASOUND"/card*/pcm*p/sub*/status; do
    [ -r "$_f" ] || continue
    _any=1
    _l=""; IFS= read -r _l < "$_f" 2>/dev/null
    case "$_l" in *RUNNING*) return 0 ;; esac
  done
  [ "$_any" = 1 ] && return 1
  if command -v asb_audio_sig >/dev/null 2>&1; then
    ASB_AUDIO_ASOUND="$ASOUND"
    asb_audio_sig
    if [ "$_aa_mode" = threads ]; then [ -n "$_aa_sig" ] && return 0; return 1; fi
  fi
  # No PCM status: dumpsys is a binder call into audioserver, so its answer is reused for 30 s.
  _ad_now="$(_now)"
  if [ $(( _ad_now - ${_ad_ts:-0} )) -ge 30 ] || [ "$_ad_now" -lt "${_ad_ts:-0}" ]; then
    _ad_ts="$_ad_now"; _ad_live=1
    dumpsys audio 2>/dev/null | grep -qE 'AudioPlaybackConfiguration .*state:started' && _ad_live=0
  fi
  return "$_ad_live"
}

# test65 (SUBSYS-3): touch idle (ltpo_force, its watcher alive) already drops the panel to
# ltpo_idle_rate once the screen is left alone. With no panel mode below that rate this
# watcher could never go lower, so it stays out. $1 = the mode list when already known.
_covered() {
  [ "$(_cfg ltpo_force)" = 1 ] || return 1
  _cvp="$(cat "$STATE_DIR/ltpo_touch.pid" 2>/dev/null | tr -dc '0-9')"
  [ -n "$_cvp" ] && kill -0 "$_cvp" 2>/dev/null || return 1
  _cvi="$(_cfg ltpo_idle_rate)"
  case "$_cvi" in ''|*[!0-9]*) _cvi=60 ;; esac
  _cvm="${1:-$(_modes)}"
  [ -n "$_cvm" ] || return 1
  for _cv in $_cvm; do [ "$_cv" -lt "$_cvi" ] 2>/dev/null && return 1; done
  return 0
}

_gaming() { [ "$(sed -n 's/^state=//p' "$RSTATE" 2>/dev/null | head -1)" = GAMING ]; }

# Physical modes of the panel, integer Hz, ascending.
_modes() {
  if [ -n "${ASB_LTPO_DISPLAY_DUMP:-}" ]; then cat "$ASB_LTPO_DISPLAY_DUMP" 2>/dev/null
  else dumpsys display 2>/dev/null; fi \
    | sed -n 's/.*DisplayMode{id=[0-9]*,.*peakRefreshRate=\([0-9.]*\).*/\1/p' \
    | awk '{ v = int($1 + 0.5); if (v >= 1 && !(v in s)) { s[v] = 1; print v } }' | sort -n
}

# Explicit video rates requested right now, one per line, or HIGH when any layer asks
# for a high frame-rate category - which vetoes everything.
_video_rates() {
  if [ -n "${ASB_LTPO_SF_DUMP:-}" ]; then cat "$ASB_LTPO_SF_DUMP" 2>/dev/null
  else dumpsys SurfaceFlinger 2>/dev/null; fi | awk '
    /requestedFrameRate: \{/ {
      s = $0; sub(/.*requestedFrameRate: \{/, "", s); sub(/\}.*/, "", s)
      n = split(s, a, " ")
      r = a[1] + 0; c = ""; g = ""
      for (i = 2; i <= n; i++) {
        if (a[i] ~ /^FrameRateCompatibility::/) c = a[i]
        if (a[i] ~ /^FrameRateCategory::/) g = a[i]
      }
      if (g ~ /::High/) high = 1
      if (r > 0 && (c ~ /::ExactOrMultiple$/ || c ~ /::Exact$/)) rates[int(r + 0.5)] = 1
    }
    END { if (high) { print "HIGH"; exit } for (r in rates) print r }'
}

# Smallest mode that every requested rate divides evenly, if it is 60 Hz or lower.
_pick() {   # $1 = rates (newline list), modes on stdin
  ASB_LV_RATES="$1" awk 'BEGIN { n = split(ENVIRON["ASB_LV_RATES"], r, "\n") }
    { m = $1 + 0; ok = (n > 0)
      for (i = 1; i <= n; i++) { v = r[i] + 0; if (v <= 0 || m % v) { ok = 0; break } }
      if (ok && m <= 60) { print m; exit } }'
}

# --- touch ---------------------------------------------------------------------------

_touch_dev() {
  if [ -s "$TOUCHDEV" ]; then
    _td="$(cat "$TOUCHDEV" 2>/dev/null)"
    [ -c "$_td" ] && { printf '%s' "$_td"; return 0; }
  fi
  _td="$(getevent -pl 2>/dev/null | awk '/^add device/ { d = $4 } /ABS_MT_POSITION_X/ && d { print d; exit }')"
  [ -n "$_td" ] || return 1
  printf '%s\n' "$_td" > "$TOUCHDEV" 2>/dev/null
  printf '%s' "$_td"
}

# 0 = quiet for $2 (default QUIET_S) seconds, 1 = touched, 2 = cannot tell (then nothing is
# lowered).
_quiet() {
  _has timeout || return 2
  _qs="${2:-$QUIET_S}"
  _t0="$(_now)"
  timeout "$_qs" getevent -qc 1 "$1" >/dev/null 2>&1
  _rc=$?
  [ "$_rc" = 0 ] && return 1
  # timeout's own "timed out" status, and only after the time actually passed: a getevent
  # that could not open the device fails at once, and that must not read as "quiet".
  if [ "$_rc" = 124 ] || [ "$_rc" = 143 ]; then
    [ $(( $(_now) - _t0 )) -ge $(( _qs - 1 )) ] && return 0
  fi
  return 2
}

_guard_stop() {
  _gp="$(cat "$GUARD" 2>/dev/null | tr -dc '0-9')"
  # The file can outlive the guard (a reboot, a kill) and its number can by then be anybody's.
  # The script's own name is the guard in the moment before it became getevent.
  [ -n "$_gp" ] && case "$({ tr '\000' ' ' < "/proc/$_gp/cmdline"; } 2>/dev/null)" in
    *getevent*|*asb_ltpo_video.sh*) kill "$_gp" 2>/dev/null ;;
  esac
  rm -f "$GUARD" 2>/dev/null
}

# --- lower / restore -----------------------------------------------------------------

_lower() {   # $1 = mode Hz, $2 = content rate(s)
  asb_ltpo_lock || return 1
  # A touch/range writer may have changed the peak immediately before this lock.
  _orig="$(_get)"
  [ -n "$_orig" ] || _orig=__unset
  case "$_orig" in
    __unset) : ;;
    *)
      _oi="$(_int "$_orig")"
      if [ "${_oi:-0}" -gt 0 ] 2>/dev/null && [ "$_oi" -le "$1" ] 2>/dev/null; then
        asb_ltpo_unlock
        return 2
      fi ;;
  esac
  mkdir -p "$STATE_DIR" 2>/dev/null
  if ! printf 'orig=%s\nset=%s.0\ncontent=%s\nsince=%s\n' "$_orig" "$1" "$(printf '%s' "$2" | tr '\n' ',' | sed 's/,$//')" "$(_now)" \
    > "$LOWERED" 2>/dev/null; then
    asb_ltpo_unlock
    return 1
  fi
  if ! _put "$1.0"; then
    rm -f "$LOWERED" 2>/dev/null
    asb_ltpo_unlock
    _log "could not lower to $1 Hz (Settings refused) - nothing changed"
    return 1
  fi
  asb_ltpo_unlock
  _stat_bump lowers 1
  # Several layers give several rates, one per line: joined, or the log line broke in two
  # ("for 30" / "60 fps video" in a CPH2769 capture, fix148).
  _log "lowered peak ${_orig} -> $1 Hz for $(printf '%s' "$2" | tr '\n' ',' | sed 's/,$//') fps video"
  # The first touch puts the old value back straight from here - no polling interval in
  # between - and only then tells the loop. Fastest path: one settings put, no reads.
  (
    exec </dev/null >/dev/null 2>&1   # detach here, not with a redirect on the ( ): mksh then waits for a body that uses $(...)
    getevent -qc 1 "$_dev" >/dev/null 2>&1 &
    _g=$!
    printf '%s\n' "$_g" > "$GUARD" 2>/dev/null
    wait "$_g"
    asb_ltpo_lock || exit 0
    if [ ! -f "$LOWERED" ]; then asb_ltpo_unlock; exit 0; fi
    _o="$(sed -n 's/^orig=//p' "$LOWERED" 2>/dev/null | head -1)"
    case "$_o" in
      __unset) command settings delete system peak_refresh_rate >/dev/null 2>&1 ;;
      ?*) command settings put system peak_refresh_rate "$_o" >/dev/null 2>&1 ;;
    esac
    # Verify the fast write; fall back to the wrapper where the cmd bridge is broken.
    [ "$_o" = __unset ] || [ "$(_get)" = "$_o" ] || _put "$_o"
    _since="$(sed -n 's/^since=//p' "$LOWERED" 2>/dev/null | head -1)"
    rm -f "$LOWERED" "$GUARD" 2>/dev/null
    asb_ltpo_unlock
    _now > "$TOUCH_AT" 2>/dev/null
    _stat_bump touch 1
    [ -n "$_since" ] && _stat_bump secs $(( $(_now) - _since ))
  ) &
  return 0
}

_abandon_external() {
  # The live peak already belongs to someone else. Drop only our record, under the
  # same lock used by touch/range writers; never restore the stale recorded value.
  asb_ltpo_lock || return 1
  [ -f "$LOWERED" ] || { asb_ltpo_unlock; return 0; }
  _since="$(sed -n 's/^since=//p' "$LOWERED" 2>/dev/null | head -1)"
  _guard_stop
  rm -f "$LOWERED" 2>/dev/null
  asb_ltpo_unlock
  [ -n "$_since" ] && _stat_bump secs $(( $(_now) - _since ))
  return 0
}

_restore() {   # $1 = reason
  [ -f "$LOWERED" ] || { _guard_stop; return 0; }
  asb_ltpo_lock || return 1
  [ -f "$LOWERED" ] || { asb_ltpo_unlock; _guard_stop; return 0; }
  _o="$(sed -n 's/^orig=//p' "$LOWERED" 2>/dev/null | head -1)"
  _s="$(sed -n 's/^set=//p' "$LOWERED" 2>/dev/null | head -1)"
  _since="$(sed -n 's/^since=//p' "$LOWERED" 2>/dev/null | head -1)"
  _guard_stop
  _cur="$(_get)"
  if [ -n "$_s" ] && [ -n "$_cur" ] && [ "$(_int "$_cur")" != "$(_int "$_s")" ]; then
    # Someone else set a new value while we held it low. It is theirs now.
    _log "peak changed to $_cur by someone else while lowered - left as it is ($1)"
  else
    case "$_o" in
      __unset|'') _del ;;
      *) _put "$_o" || {
           asb_ltpo_unlock
           _log "restore to $_o failed ($1) - record kept for a retry"
           return 1
         } ;;
    esac
    _log "restored peak $_o ($1)"
  fi
  rm -f "$LOWERED" 2>/dev/null
  asb_ltpo_unlock
  [ -n "$_since" ] && _stat_bump secs $(( $(_now) - _since ))
  return 0
}

# --- loop ----------------------------------------------------------------------------

_watch() {
  mkdir -p "$STATE_DIR" 2>/dev/null
  printf '%s\n' "$$" > "$PIDF" 2>/dev/null
  trap '_restore stopped; rm -f "$PIDF" 2>/dev/null; exit 0' HUP INT TERM
  _dev="$(_touch_dev)"
  if [ -z "$_dev" ]; then
    _log "no touchscreen found through getevent - not acting (a lowered rate needs a touch to undo it)"
    rm -f "$PIDF" 2>/dev/null
    return 0
  fi
  _sf_ts=0; _sf_pick=""; _sf_rates=""; _nov=10; _err_logged=0; _lt=0; _cur=""; _cur_ts=0; _cov_ts=0
  # Panel modes do not change while the watcher runs: one dumpsys display per run.
  _mc="$(_modes)"
  while _enabled; do
    _tnow="$(_now)"
    if [ -f "$LOWERED" ]; then
      if ! _screen_on; then _restore screen_off
      elif ! _audio_live; then _restore playback_stopped
      elif _gaming; then _restore gaming
      elif [ $(( _tnow - _lt )) -ge "$LOWERED_RECHECK_S" ]; then
        _lt="$_tnow"
        _r="$(_video_rates)"
        _m="$(printf '%s\n' "$_mc" | _pick "$_r")"
        _s="$(sed -n 's/^set=//p' "$LOWERED" 2>/dev/null | head -1)"
        if [ "$_r" = HIGH ] || [ -z "$_m" ]; then _restore video_gone
        elif [ "$(_int "$_m")" != "$(_int "$_s")" ]; then _restore content_changed
        else
          _cur="$(_get)"
          if [ -n "$_cur" ] && [ "$(_int "$_cur")" != "$(_int "$_s")" ]; then
            _log "peak changed to $_cur by someone else while lowered - left as it is"
            _abandon_external
            # Do not take it straight back: wait for this playback to end first.
            while _enabled && _audio_live && _screen_on; do sleep 10; done
          fi
        fi
      fi
      sleep 2
      continue
    fi
    # Screen off: nothing can be lowered, so a minute between looks (test65, was 10 s).
    _screen_on || { sleep 60; continue; }
    if [ $(( _tnow - _cov_ts )) -ge 60 ] || [ "$_tnow" -lt "$_cov_ts" ]; then
      _cov_ts="$_tnow"
      # An empty first read (display service not up yet) is retried here, once a minute.
      [ -n "$_mc" ] || _mc="$(_modes)"
      if _covered "$_mc"; then
        _restore covered
        _log "covered by touch idle - watcher stops"   # last: the report reads the latest line
        true > "$COVERED" 2>/dev/null
        rm -f "$PIDF" 2>/dev/null
        return 0
      fi
    fi
    _audio_live || { _sf_ts=0; _nov=10; sleep 5; continue; }
    _gaming && { sleep 10; continue; }
    # Nothing to gain when the ceiling is already at or below the lowest rate this ever
    # picks. The peak setting is read through `settings` - a process spawn and a binder
    # call - and it almost never changes, so the value is kept for 30 s (and dropped after
    # every lower/restore). Scrolling a feed with sound used to read it on every touch.
    if [ $(( _tnow - _cur_ts )) -ge 30 ]; then _cur="$(_get)"; _cur_ts="$_tnow"; fi
    _ci="$(_int "${_cur:-0}")"
    # Unset peak means "the system default", which on these panels is the maximum.
    [ -z "$_cur" ] && _ci=999
    [ "$_ci" -gt 60 ] 2>/dev/null || { sleep 30; continue; }
    # Quiet first, SurfaceFlinger second.
    #
    # The SurfaceFlinger dump is the one expensive read here, and SurfaceFlinger serves it
    # from the thread that composes frames. It was taken every 10 s during any playback,
    # touched or not - so scrolling Reels or Shorts for an hour (never quiet, nothing
    # would ever be lowered) paid ~360 dumps on the exact thread that has to keep the
    # scroll smooth. Now the touchscreen has to be quiet for QUIET_S before the dump is
    # even considered; a touch costs a getevent wake, nothing more.
    _qs="$QUIET_S"
    _ta=""
    [ -r "$TOUCH_AT" ] && read -r _ta < "$TOUCH_AT" 2>/dev/null
    case "$_ta" in ''|*[!0-9]*) : ;; *) [ $(( _tnow - _ta )) -lt "$REARM_S" ] && _qs="$REARM_QUIET_S" ;; esac
    _qt0="$(_now)"
    _quiet "$_dev" "$_qs"
    case $? in
      0) : ;;
      1) [ "$_nov" -gt 30 ] && _nov=30; sleep 1; continue ;;
      *) [ "$_err_logged" = 1 ] || _log "cannot watch the touchscreen (timeout/getevent) - not lowering"
         _err_logged=1; sleep 30; continue ;;
    esac
    _tnow="$(_now)"
    # A pick taken before the quiet wait began is not used to lower (fix136): the video can
    # end or the audio stop inside it, and the log had "lowered ... restored (video_gone)"
    # and "... restored (playback_stopped)" in the same second - two refresh switches for
    # nothing. Only re-read when it would lead to a lower, so idle music costs nothing more.
    if [ $(( _tnow - _sf_ts )) -ge "$_nov" ] || { [ -n "$_sf_pick" ] && [ "$_sf_ts" -lt "$_qt0" ]; }; then
      _sf_ts="$_tnow"
      _sf_rates="$(_video_rates)"
      if [ "$_sf_rates" = HIGH ] || [ -z "$_sf_rates" ]; then _sf_pick=""
      else _sf_pick="$(printf '%s\n' "$_mc" | _pick "$_sf_rates")"; fi
      # No video under this audio (music, a call): back off, doubling up to 4 min (test65);
      # a touch brings it back to 30 s at most.
      if [ -z "$_sf_pick" ]; then _nov=$((_nov * 2)); [ "$_nov" -gt 240 ] && _nov=240; else _nov=10; fi
    fi
    [ -n "$_sf_pick" ] || { sleep 5; continue; }
    [ "$_ci" -gt "$_sf_pick" ] 2>/dev/null || { sleep 10; continue; }
    _audio_live || continue
    _lower "$_sf_pick" "$_sf_rates"
    # The dump this lower stands on is seconds old: the first content re-check is due one
    # full interval from now, not on the very next pass.
    _lt="$(_now)"
    _cur_ts=0
  done
  _restore switched_off
  rm -f "$PIDF" 2>/dev/null
}

_alive() {
  _p="$(cat "$PIDF" 2>/dev/null | tr -dc '0-9')"
  [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null || return 1
  tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null | grep -q 'asb_ltpo_video.sh watch'
}

_stop() {
  if _alive; then
    _p="$(cat "$PIDF" 2>/dev/null | tr -dc '0-9')"
    kill "$_p" 2>/dev/null
    sleep 1
  fi
  _restore stopped
  rm -f "$PIDF" 2>/dev/null
}

case "${1:-reconcile}" in
  reconcile)
    if ! _alive; then
      # A record with no live watcher is a crash or a reboot mid-video: repair it first.
      if [ -f "$LOWERED" ] && [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ]; then
        _restore recovered
      fi
      rm -f "$PIDF" 2>/dev/null
      if _enabled && _covered; then
        [ -f "$COVERED" ] || _log "covered by touch idle - watcher not started"
        true > "$COVERED" 2>/dev/null
      elif _enabled; then
        # Said in the log as well: its last line is what the report has of this decision.
        [ -f "$COVERED" ] && _log "touch idle no longer covers it - watching again"
        rm -f "$COVERED" 2>/dev/null
        # Out of the WebUI's app cgroups before the watcher is forked (fix141).
        [ -f "$MODDIR/runtime/asb_cgroup.sh" ] && . "$MODDIR/runtime/asb_cgroup.sh" && asb_cgroup_detach $$ >/dev/null 2>&1
        ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ltpo_video.sh" watch </dev/null >/dev/null 2>&1 & )
      fi
    elif ! _enabled; then
      _stop
    fi
    ;;
  watch)
    _alive && exit 0
    [ -f "$MODDIR/runtime/asb_cgroup.sh" ] && . "$MODDIR/runtime/asb_cgroup.sh" && asb_cgroup_detach $$ >/dev/null 2>&1
    _watch ;;
  stop) _stop ;;
  status)
    _l=0; _t=0; _s=0
    [ -f "$STAT" ] && IFS='|' read -r _l _t _s < "$STAT" 2>/dev/null
    if ! _enabled; then _st=off
    elif [ -f "$LOWERED" ]; then _st="lowered:$(sed -n 's/^set=//p' "$LOWERED" | head -1)"
    elif _alive; then _st=watching
    elif [ -f "$COVERED" ]; then _st=covered
    else _st=not_running; fi
    printf 'state=%s lowers=%s touch_restores=%s lowered_s=%s touch_dev=%s\n' \
      "$_st" "${_l:-0}" "${_t:-0}" "${_s:-0}" "$(cat "$TOUCHDEV" 2>/dev/null || echo -)"
    ;;
  # Host fixtures: the pure decision, without touching anything.
  decide)
    _r="$(_video_rates)"
    if [ "$_r" = HIGH ]; then echo veto_high; exit 0; fi
    _m="$(_modes | _pick "$_r")"
    echo "${_m:-none}"
    ;;
  *) echo 'usage: asb_ltpo_video.sh reconcile|watch|stop|status' >&2; exit 2 ;;
esac
exit 0
