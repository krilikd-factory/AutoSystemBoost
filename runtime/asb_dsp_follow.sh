#!/system/bin/sh
# asb_dsp_follow.sh [route] - one look, after playback started or moved, at whether the DSP
# effect sits on the output the music plays on (V66 test35).
#
# The attacher creates the effect on the global mix (session 0) and Android puts it on the
# output that plays music at that moment. When the music later moves to an output of its own -
# Bluetooth at 192 kHz opens a separate thread - the effect can stay on the old mixer, which
# is now silent: registered, enabled, not suspended, and nothing is processed. Reported from the
# field: +30 dB on LHDC 192 kHz, no difference with the DSP on or off.
#
# Where that happens (asb_dsp_live_where says "stranded"), a new attach fixes it: the attacher
# is restarted and Android places the new instance on the output that plays now. Bounded: one
# look per playback start or route change (the route watcher asks), at most 4 restarts an hour.
# A direct, bit-perfect or MMAP output takes no effect at all (an Android rule); that is
# recorded, nothing is restarted. A placement two restarts did not change is Android's own choice
# of output (asb_dsp_live_held): it is recorded as stranded_policy and the budget is left for the
# cases a restart does repair, until audioserver restarts or the effect does reach that output.
# No instance at all (where=none) while the DSP is on and the
# route is selected starts the attacher, or restarts it (V66 test40), from the same budget.
#
# Music on a compress-offload output (V66 test36, 05.12 log: Bluetooth on AudioOut_9D type 4,
# the effect on the 48 kHz mixer, no difference on or off) is decoded in the audio DSP, where
# Android admits no effect without offload support. There ASB sets audio.offload.disable=true,
# which the audio policy reads for every new track, and restarts the attacher: enabling a
# global effect without offload support makes AudioFlinger invalidate the offloaded music
# tracks, so the player reopens them on a mixer, where the effect follows the music. The value
# found before is kept in /dev/.asb/dsp_offload and put back by "--release" (service.sh and
# asb_audio_apply.sh call it when the DSP turns off or its output is not selected), so offload
# stays off only while the DSP has music to process.
#
# Writes /dev/.asb/dsp_follow (where=, eff=, play=, play_type=, play_rate=, restarts=, at=,
# result=) for the action screen and asbdiag, and one line per restart to the module's
# vendor_mounts.log.
#
# DSP plan D1: when service.sh asks at a music start (ASB_DSP_FOLLOW_J=1) this look also adds one
# line to /dev/.asb/dsp_latency, the last 20 kept:
#   at=<epoch> clock=<HH:MM:SS> route= mode=<all|filter> within=<s> sig=<s> pre=<where> path= landed=<s|-> result=
# at is when the start was seen; within is how long it could have gone unseen before that (since
# the last look that saw nothing playing); sig and landed count from at: the attacher's signal and
# the first look that found the effect on the music output. path says how it got there:
#   ready    it already was, before the signal (service.sh looked first)
#   signal   it was not, and was by the 2 s look (or the look below) without a restart
#   android  Android moved it to the music output by itself between the two looks below
#   restart  the attacher was (re)started here and the effect landed on the music
#   offload  hardware offload was turned off for music and the effect landed after the restart
#   direct   the music plays on a direct / bit-perfect / MMAP output, no effect can go there
#   off      the DSP is off or this output is not selected
#   stopped  the music stopped before the effect was seen on it
#   failed   still not on the music output (result= says why)
# Where the effect was not there at the start, one extra look is taken 2 s in; nothing else runs
# for the journal.
MODDIR="${MODDIR:-${0%/runtime/*}}"
ST="${ASB_DSP_FOLLOW_STATE:-/dev/.asb/dsp_follow}"
LOCK="$ST.lock"
ATT="${ASB_DSP_ATTACH_BIN:-/data/adb/asb/asb_dsp_attach}"
EVLOG="${ASB_DSP_FOLLOW_LOG:-/data/adb/asb/vendor_mounts.log}"
WAIT="${ASB_DSP_FOLLOW_WAIT:-6}"
MAXN="${ASB_DSP_FOLLOW_MAX:-4}"
OFF="${ASB_DSP_OFFLOAD_STATE:-/dev/.asb/dsp_offload}"
HELD="${ASB_DSP_FOLLOW_HELD:-/dev/.asb/dsp_follow_held}"
_rp() { resetprop -n "$1" "$2" >/dev/null 2>&1 || setprop "$1" "$2" >/dev/null 2>&1; }

_release() {
  [ -f "$OFF" ] || return 0
  _prev="$(sed -n 's/^prev=//p' "$OFF" 2>/dev/null | head -n 1)"
  _rp audio.offload.disable "${_prev:-false}"
  rm -f "$OFF" 2>/dev/null
  echo "ts=$(date +%s 2>/dev/null) action=dsp_offload_restored value=${_prev:-false}" >> "$EVLOG" 2>/dev/null
  return 0
}
if [ "${1:-}" = "--release" ]; then
  _release
  exit 0
fi

# DSP plan D5 (owner decision 07.12: early, and only for the outputs selected for the DSP).
# "--early" turns hardware offload off BEFORE the music starts, while the DSP is on and the
# route in use is one of its selected outputs (route_allowed=1, which "all" means for every
# route but a call); in any other state it gives offload back like "--release". asb_audio_apply.sh
# calls it once the route is published, service.sh at every route change.
#
# Why early: the late path above only acts once a song is already playing on a compress-offload
# output - two looks, a restart of the attacher and the player reopening its track, about 18 s of
# dry music by the latency journal (path=offload). Off ahead of time, the next track opens on a
# mixer and the effect is there from its first buffer.
#
# Battery, honestly: compress offload decodes music in the audio DSP and lets the CPU sleep
# between large buffers; without it the CPU decodes and mixes. While the effect is on for this
# output that is the price of the effect itself - an enabled effect without offload support
# already keeps new tracks off offload (the audio policy refuses offload while one is enabled)
# and the late path turned it off anyway the moment music landed there. The difference is only
# the minutes before the effect is enabled or before the first song. Off the selected outputs,
# with the DSP off, or with no attacher to create the effect, offload is given back (the value
# found before is kept in the same state file as the late path), so the low-power path is
# untouched wherever the DSP has nothing to do. A2DP offload (persist.bluetooth.a2dp_offload.*)
# and direct / hi-res outputs are separate paths and are not touched here.
if [ "${1:-}" = "--early" ]; then
  _gm="$(getprop persist.asb.dsp.gain_mb 2>/dev/null)"; case "$_gm" in ''|*[!0-9]*) _gm=0 ;; esac
  if [ "$(getprop persist.asb.dsp.enable 2>/dev/null)" = 1 ] && [ "$_gm" -gt 0 ] \
     && [ "$(getprop persist.asb.dsp.route_allowed 2>/dev/null)" = 1 ] \
     && [ -f "$ATT" ] && [ ! -f "${ASB_DSP_BLOCKED_FILE:-/data/adb/asb/dsp_effects_blocked}" ]; then
    [ -f "$OFF" ] && exit 0
    _prev="$(getprop audio.offload.disable 2>/dev/null)"
    # Already off by someone else: nothing to take, so nothing to give back later.
    [ "$_prev" = true ] && exit 0
    mkdir -p "${OFF%/*}" 2>/dev/null
    { echo "prev=$_prev"; echo "how=early"; } > "$OFF.tmp" 2>/dev/null && mv -f "$OFF.tmp" "$OFF" 2>/dev/null || exit 0
    _rp audio.offload.disable true
    echo "ts=$(date +%s 2>/dev/null) action=dsp_offload_early route=$(getprop persist.asb.dsp.route 2>/dev/null) prev=${_prev:-unset}" >> "$EVLOG" 2>/dev/null
    exit 0
  fi
  _release
  exit 0
fi

[ -r "$MODDIR/runtime/asb_dsp_live.sh" ] || exit 0
. "$MODDIR/runtime/asb_dsp_live.sh"
mkdir -p "${ST%/*}" 2>/dev/null
if ! mkdir "$LOCK" 2>/dev/null; then
  _now="$(date +%s 2>/dev/null)"; _lt="$(stat -c %Y "$LOCK" 2>/dev/null)"
  case "$_now$_lt" in ''|*[!0-9]*) exit 0 ;; esac
  [ $((_now - _lt)) -ge 120 ] || exit 0
  rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

route="${1:-}"
[ -n "$route" ] || route="$(getprop persist.asb.dsp.route 2>/dev/null)"
JR="${ASB_DSP_LATENCY_LOG:-/dev/.asb/dsp_latency}"
_j="${ASB_DSP_FOLLOW_J:-}"; _jpre="${ASB_DSP_J_PRE:-}"; _jearly=""; _was=""
if [ -n "$_j" ]; then
  _jd="$(date '+%s %H:%M:%S' 2>/dev/null)"; _jat="${_jd%% *}"; _jclk="${_jd#* }"
  _jlag="${ASB_DSP_J_LAG:-0}"; case "$_jlag" in ''|*[!0-9]*) _jlag=0 ;; esac
  case "$_jat" in ''|*[!0-9]*) _j="" ;; *) _jat=$((_jat - _jlag)) ;; esac
fi
_jsince() { _jt="$(date +%s 2>/dev/null)"; case "$_jt" in ''|*[!0-9]*) echo "-" ;; *) echo $((_jt - _jat)) ;; esac; }
_kv() { printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1; }
_rd() { sed -n "s/^$1=//p" "$ST" 2>/dev/null | head -n 1; }
_jline() { # $1 result, $2 the last look
  [ -n "$_j" ] || return 0
  _jl="-"
  case "$1" in
    ok|attached_meanwhile)
      case "$2" in
        where=on_music*)
          case "$_jpre" in where=on_music*) _jp=ready; _jl=0 ;; *) _jp=signal; _jl="${_jearly:-$(_jsince)}" ;; esac ;;
        where=idle*)
          if [ -n "$_jearly" ]; then _jp=signal; _jl="$_jearly"
          else case "$_jpre" in where=on_music*) _jp=ready; _jl=0 ;; *) _jp=stopped ;; esac; fi ;;
        *) _jp=failed ;;
      esac ;;
    moved_by_android) _jp=android; _jl="$(_jsince)" ;;
    *_on_music*)
      case "$1:$_was:$_jpre" in
        *:where=on_music*:where=on_music*) _jp=ready; _jl=0 ;;
        *:where=on_music*:*) _jp=signal; _jl="${_jearly:--}" ;;
        offload_off_*) _jp=offload; _jl="$(_jsince)" ;;
        *) _jp=restart; _jl="$(_jsince)" ;;
      esac ;;
    direct_output) _jp=direct ;;
    none_not_wanted) _jp=off ;;
    *) case "$2" in where=idle*) _jp=stopped ;; *) _jp=failed ;; esac ;;
  esac
  mkdir -p "${JR%/*}" 2>/dev/null
  { tail -n 19 "$JR" 2>/dev/null
    echo "at=$_jat clock=$_jclk route=${route:--} mode=${ASB_DSP_J_MODE:-?} within=${ASB_DSP_J_WITHIN:-?} sig=${ASB_DSP_J_SIG:-?} pre=$(_kv where "$_jpre") path=$_jp landed=$_jl result=$1"
  } > "$JR.tmp" 2>/dev/null && mv -f "$JR.tmp" "$JR" 2>/dev/null
  # Eternal log plan C5: the same start as one row of the shared tweak event journal
  # (time, tweak, event, value, result); the recorder copies it into the capture.
  _jv="$_jl"; case "$_jv" in ''|-|*[!0-9.]*) _jv=- ;; esac
  # test38: "stopped" is playback that ended before the look, not a failed attach (14 of 18
  # starts in a field capture, which the report showed as "0/14 (!)"): it is not counted.
  _jr=ok; case "$_jp" in failed) _jr=fail ;; direct|off|stopped) _jr=skip ;; esac
  { tail -n 499 "${ASB_TWEAK_EVENTS:-/dev/.asb/tweak_events.tsv}" 2>/dev/null
    printf '%s\tdsp\tmusic_start_%s\t%s\t%s\n' "$_jat" "$_jp" "$_jv" "$_jr"
  } > "${ASB_TWEAK_EVENTS:-/dev/.asb/tweak_events.tsv}.tmp" 2>/dev/null && mv -f "${ASB_TWEAK_EVENTS:-/dev/.asb/tweak_events.tsv}.tmp" "${ASB_TWEAK_EVENTS:-/dev/.asb/tweak_events.tsv}" 2>/dev/null
  return 0
}
_save() {
  _jline "$2" "$1"
  {
    echo "where=$(_kv where "$1")"; echo "eff=$(_kv eff "$1")"; echo "play=$(_kv play "$1")"
    echo "play_type=$(_kv play_type "$1")"; echo "play_rate=$(_kv play_rate "$1")"
    echo "route=$route"; echo "restarts=$n"; echo "win=$win"; echo "at=$(date +%s 2>/dev/null)"
    echo "result=$2"
  } > "$ST.tmp" 2>/dev/null && mv -f "$ST.tmp" "$ST" 2>/dev/null
}

# The effect did reach the output it was held off from: forget the record. Music heard on another
# output says nothing about that one.
_held_reached() {
  [ -f "$HELD" ] || return 0
  _hp="$(_kv play "$1")"
  grep -q " play=$_hp " "$HELD" 2>/dev/null && rm -f "$HELD" 2>/dev/null
  return 0
}

# The journal's 2 s look (only when the effect was not on the music output at the start); the
# decision below still comes WAIT seconds in, as without the journal.
_jw=""
if [ -n "$_j" ]; then
  case "$_jpre" in where=on_music*) ;; *) case "$WAIT" in ''|*[!0-9]*) ;; *) _jw=1 ;; esac ;; esac
fi
if [ -n "$_jw" ]; then
  _w1=2; [ "$WAIT" -lt 2 ] && _w1="$WAIT"
  sleep "$_w1"
  case "$(asb_dsp_live_where "" "$route")" in where=on_music*) _jearly="$(_jsince)" ;; esac
  [ $((WAIT - _w1)) -gt 0 ] && sleep $((WAIT - _w1))
else
  sleep "$WAIT"
fi
n="$(_rd restarts)"; case "$n" in ''|*[!0-9]*) n=0 ;; esac
win="$(_rd win)"; case "$win" in ''|*[!0-9]*) win=0 ;; esac
now="$(date +%s 2>/dev/null)"; case "$now" in ''|*[!0-9]*) now=0 ;; esac
[ $((now - win)) -ge 3600 ] && { win="$now"; n=0; }

# V66 test36: the ringtone instance (asb_dsp_live.sh, ring=) is placed again the same way when
# the policy carried it off the primary output (moved) or the music moved onto it (shared).
w="$(asb_dsp_live_where "" "$route")"
case "$w" in where=on_music*) [ -n "$_j" ] && [ -z "$_jearly" ] && _jearly="$(_jsince)"; _held_reached "$w" ;; esac
if asb_dsp_live_held "$w" "$route"; then _save "$w" "stranded_policy"; exit 0; fi
case "$w" in
  where=stranded*|where=offload*|*" ring=moved"*|*" ring=shared"*)
    sleep 4
    w="$(asb_dsp_live_where "" "$route")"
    case "$w" in where=stranded*|where=offload*|*" ring=moved"*|*" ring=shared"*) ;; *) _save "$w" "moved_by_android"; exit 0 ;; esac
    # Offload goes off only for the restart below; past the limit or with no attacher the
    # restart cannot happen, so offload is left as it is (issue #29).
    if [ "$n" -ge "$MAXN" ]; then _save "$w" "limit"; exit 0; fi
    [ -f "$ATT" ] || { _save "$w" "no_attacher"; exit 0; }
    _off=""
    case "$w" in
      where=offload*)
        _off=1
        if [ ! -f "$OFF" ]; then
          echo "prev=$(getprop audio.offload.disable 2>/dev/null)" > "$OFF.tmp" 2>/dev/null && mv -f "$OFF.tmp" "$OFF" 2>/dev/null
        fi
        _rp audio.offload.disable true ;;
    esac
    _log=/dev/null
    { [ -f /data/adb/asb/debug ] || [ "$(getprop persist.asb.debug 2>/dev/null)" = 1 ]; } && _log=/data/adb/asb/dsp_attach.log
    pkill -f asb_dsp_attach 2>/dev/null || killall asb_dsp_attach 2>/dev/null
    sleep 1
    if [ -x "$ATT" ]; then
      nohup "$ATT" >> "$_log" 2>&1 </dev/null &
    else
      nohup /system/bin/linker64 "$ATT" >> "$_log" 2>&1 </dev/null &
    fi
    n=$((n + 1))
    _was="$w"
    sleep 6
    w="$(asb_dsp_live_where "" "$route")"
    _r="reattached"; case "$w" in where=on_music*) _r="reattached_on_music" ;; where=stranded*) _r="reattached_still_stranded" ;; where=offload*) _r="reattached_still_offload" ;; esac
    [ -n "$_off" ] && _r="offload_off_${_r#reattached_}"
    case "$_was" in
      *" ring=moved"*|*" ring=shared"*)
        case "$w" in *" ring=ok"*) _r="${_r}_ring_ok" ;; *" ring="*) _r="${_r}_ring_$(_kv ring "$w")" ;; esac ;;
    esac
    _hf=""
    case "$w" in
      where=on_music*) _held_reached "$w" ;;
      where=stranded*)
        _hk="$(asb_dsp_live_pair "$w" "$route")"
        if [ -n "$_hk" ]; then
          _hc=$(($(asb_dsp_live_fails "$w" "$route") + 1)); _hf=" fails=$_hc"
          echo "$_hk fails=$_hc" > "$HELD.tmp" 2>/dev/null && mv -f "$HELD.tmp" "$HELD" 2>/dev/null
        fi ;;
    esac
    echo "ts=$now action=dsp_follow from=$(_kv eff "$_was") play=$(_kv play "$_was")/$(_kv play_type "$_was")/$(_kv play_rate "$_was") result=$_r restarts=$n$_hf" >> "$EVLOG" 2>/dev/null
    _save "$w" "$_r"
    ;;
  where=direct*) _save "$w" "direct_output" ;;
  where=none*)
    # V66 test40: no ASB instance anywhere while the DSP is on and this route is selected.
    # 05.12 field log (V66-test35 group build, LHDC 192 kHz): library loaded in the audio HAL,
    # gain 3000 mB published, and no effect in AudioFlinger - stock sound, "+30 dB does
    # nothing". The stranded/offload repair above never ran because there was nothing to
    # move. Here the attacher is started when it is not running, or restarted when it runs
    # and still holds nothing; same 4-an-hour budget, nothing done while the effects crash
    # guard holds the DSP.
    _don="$(getprop persist.asb.dsp.enable 2>/dev/null)"
    _dgain="$(getprop persist.asb.dsp.gain_mb 2>/dev/null)"
    case "$_dgain" in ''|*[!0-9]*) _dgain=0 ;; esac
    if [ "$_don" != "1" ] || [ "$_dgain" -le 0 ] \
       || [ "$(getprop persist.asb.dsp.route_allowed 2>/dev/null)" = "0" ] \
       || [ -f /data/adb/asb/dsp_effects_blocked ]; then
      _save "$w" "none_not_wanted"; exit 0
    fi
    sleep 4
    w="$(asb_dsp_live_where "" "$route")"
    case "$w" in where=none*) ;; *) _save "$w" "attached_meanwhile"; exit 0 ;; esac
    if [ "$n" -ge "$MAXN" ]; then _save "$w" "none_limit"; exit 0; fi
    [ -f "$ATT" ] || { _save "$w" "no_attacher"; exit 0; }
    _was_run=0
    pgrep -f asb_dsp_attach >/dev/null 2>&1 && _was_run=1
    _log=/dev/null
    { [ -f /data/adb/asb/debug ] || [ "$(getprop persist.asb.debug 2>/dev/null)" = 1 ]; } && _log=/data/adb/asb/dsp_attach.log
    if [ "$_was_run" = 1 ]; then
      pkill -f asb_dsp_attach 2>/dev/null || killall asb_dsp_attach 2>/dev/null
      sleep 1
    fi
    if [ -x "$ATT" ]; then
      nohup "$ATT" >> "$_log" 2>&1 </dev/null &
    else
      nohup /system/bin/linker64 "$ATT" >> "$_log" 2>&1 </dev/null &
    fi
    n=$((n + 1))
    sleep 6
    w="$(asb_dsp_live_where "" "$route")"
    if [ "$_was_run" = 1 ]; then _r="none_restarted"; else _r="none_started"; fi
    case "$w" in
      where=none*) _r="${_r}_still_none" ;;
      where=on_music*) _r="${_r}_on_music" ;;
      where=*) _r="${_r}_$(_kv where "$w")" ;;
    esac
    echo "ts=$now action=dsp_follow from=none attacher_was_running=$_was_run result=$_r restarts=$n" >> "$EVLOG" 2>/dev/null
    _save "$w" "$_r"
    ;;
  *) _save "$w" "ok" ;;
esac
exit 0
