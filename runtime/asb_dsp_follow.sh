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
# recorded, nothing is restarted. No instance at all (where=none) while the DSP is on and the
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
MODDIR="${MODDIR:-${0%/runtime/*}}"
ST="${ASB_DSP_FOLLOW_STATE:-/dev/.asb/dsp_follow}"
LOCK="$ST.lock"
ATT="${ASB_DSP_ATTACH_BIN:-/data/adb/asb/asb_dsp_attach}"
EVLOG="${ASB_DSP_FOLLOW_LOG:-/data/adb/asb/vendor_mounts.log}"
WAIT="${ASB_DSP_FOLLOW_WAIT:-6}"
MAXN="${ASB_DSP_FOLLOW_MAX:-4}"
OFF="${ASB_DSP_OFFLOAD_STATE:-/dev/.asb/dsp_offload}"
_rp() { resetprop -n "$1" "$2" >/dev/null 2>&1 || setprop "$1" "$2" >/dev/null 2>&1; }

if [ "${1:-}" = "--release" ]; then
  [ -f "$OFF" ] || exit 0
  _prev="$(sed -n 's/^prev=//p' "$OFF" 2>/dev/null | head -n 1)"
  _rp audio.offload.disable "${_prev:-false}"
  rm -f "$OFF" 2>/dev/null
  echo "ts=$(date +%s 2>/dev/null) action=dsp_offload_restored value=${_prev:-false}" >> "$EVLOG" 2>/dev/null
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
_kv() { printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1; }
_rd() { sed -n "s/^$1=//p" "$ST" 2>/dev/null | head -n 1; }
_save() {
  {
    echo "where=$(_kv where "$1")"; echo "eff=$(_kv eff "$1")"; echo "play=$(_kv play "$1")"
    echo "play_type=$(_kv play_type "$1")"; echo "play_rate=$(_kv play_rate "$1")"
    echo "route=$route"; echo "restarts=$n"; echo "win=$win"; echo "at=$(date +%s 2>/dev/null)"
    echo "result=$2"
  } > "$ST.tmp" 2>/dev/null && mv -f "$ST.tmp" "$ST" 2>/dev/null
}

sleep "$WAIT"
n="$(_rd restarts)"; case "$n" in ''|*[!0-9]*) n=0 ;; esac
win="$(_rd win)"; case "$win" in ''|*[!0-9]*) win=0 ;; esac
now="$(date +%s 2>/dev/null)"; case "$now" in ''|*[!0-9]*) now=0 ;; esac
[ $((now - win)) -ge 3600 ] && { win="$now"; n=0; }

# V66 test36: the ringtone instance (asb_dsp_live.sh, ring=) is placed again the same way when
# the policy carried it off the primary output (moved) or the music moved onto it (shared).
w="$(asb_dsp_live_where "" "$route")"
case "$w" in
  where=stranded*|where=offload*|*" ring=moved"*|*" ring=shared"*)
    sleep 4
    w="$(asb_dsp_live_where "" "$route")"
    case "$w" in where=stranded*|where=offload*|*" ring=moved"*|*" ring=shared"*) ;; *) _save "$w" "moved_by_android"; exit 0 ;; esac
    _off=""
    case "$w" in
      where=offload*)
        _off=1
        if [ ! -f "$OFF" ]; then
          echo "prev=$(getprop audio.offload.disable 2>/dev/null)" > "$OFF.tmp" 2>/dev/null && mv -f "$OFF.tmp" "$OFF" 2>/dev/null
        fi
        _rp audio.offload.disable true ;;
    esac
    if [ "$n" -ge "$MAXN" ]; then _save "$w" "limit"; exit 0; fi
    [ -f "$ATT" ] || { _save "$w" "no_attacher"; exit 0; }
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
    echo "ts=$now action=dsp_follow from=$(_kv eff "$_was") play=$(_kv play "$_was")/$(_kv play_type "$_was")/$(_kv play_rate "$_was") result=$_r restarts=$n" >> "$EVLOG" 2>/dev/null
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
