#!/system/bin/sh
# asb_audio_apply.sh — apply the audio tweaks that do NOT need a reboot.
#
# Which tweaks can land live, and why: audio_profile - plain properties + an audioserver
# restart re-reads them.
# dsp_loudness - libz_asbdsp.so reads its gain from persist.asb.dsp.* at INIT/ENABLE (never
# inside process()), so a restart re-creates the effect with the new gain.
#
# Deliberately NOT here (a reboot is unavoidable, not laziness): media_loudness - the volume
# curves live in an overlay XML that audiopolicy parses once at boot.
#
# Restarting audioserver briefly cuts audio, so this is only ever run on demand from
# the WebUI, never automatically.

# Settings wrapper: falls back to the content provider where the `settings` command
# cannot reach the service. On a OnePlus 15R every call returned "Failure calling
# service settings" while exiting 0, so writes looked successful and reads returned the
# error text as a value - this makes those calls work without changing any of them.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh"
# Bluetooth framework settings are user-visible, so preserve the pre-ASB values before the
# first live write. The helper also keeps the settings-provider fallback path intact.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_baseline.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_baseline.sh"

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
# The gain's heat back-off (fix135): battery temperature, hysteresis, loudspeaker only.
[ -r "$MODDIR/runtime/asb_dsp_thermal.sh" ] && . "$MODDIR/runtime/asb_dsp_thermal.sh"
[ -f "$CONF" ] || { echo "config not found: $CONF"; exit 1; }
# DSP activation is controlled by the user's DSP settings and the installer's ABI
# probe. Do not make an audio effect depend on a separate fingerprint marker: that
# marker was absent on the known working device path and silently prevented any attach.

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]'
}
_dsp_int() {
  case "$2" in ''|*[!0-9-]*) printf '%s\n' "$4"; return ;; esac
  case "$2" in --*|*-*-*) printf '%s\n' "$4"; return ;; esac
  [ "$2" -ge "$1" ] 2>/dev/null && [ "$2" -le "$3" ] 2>/dev/null && printf '%s\n' "$2" || printf '%s\n' "$4"
}

# Full modules ship asb_baseline.sh. Retain a direct fallback solely for a deliberately
# stripped/legacy layout, so an explicit user action never turns into a silent no-op.
_asb_setting_put() {
  if command -v asb_settings_put >/dev/null 2>&1; then asb_settings_put "$@"; else settings put "$@" >/dev/null 2>&1; fi
}
_has() { command -v "$1" >/dev/null 2>&1; }
# Unchanged values are not written again (fix125).
#
# "mirror" runs from the Smart tuner on every screen on/off and app-tier change - a few
# hundred times a day - and republished all ten persist.vendor.asb.dsp.* values each time.
# Those go through property_service, and init rewrites /data/property/persistent_properties
# (a whole-file write and an fsync) for every persist.* set, equal value or not: thousands of
# flash writes a day, several of them on the unlock path, for values that had not moved.
_persist() {
  [ "$(getprop "$1" 2>/dev/null)" = "$2" ] && return 0
  _has resetprop && resetprop -n "$1" "$2" >/dev/null 2>&1 || setprop "$1" "$2" 2>/dev/null
}

# The vendor-namespace copy is created through property_service rather than with resetprop -n,
# so it picks up its SELinux context from property_contexts.
#
# Each way is taken as done only when getprop then reads the value back (issue #29): a refused
# or silently ignored write used to count as done, and the effect, which reads the vendor copy
# first, kept the previous output's value while the legacy copy had moved on. resetprop -n,
# straight into the property area, is the last try.
_persist_ctx() {
  [ "$(getprop "$1" 2>/dev/null)" = "$2" ] && return 0
  _has resetprop && resetprop "$1" "$2" >/dev/null 2>&1 && [ "$(getprop "$1" 2>/dev/null)" = "$2" ] && return 0
  setprop "$1" "$2" 2>/dev/null && [ "$(getprop "$1" 2>/dev/null)" = "$2" ] && return 0
  _has resetprop && resetprop -n "$1" "$2" >/dev/null 2>&1 && [ "$(getprop "$1" 2>/dev/null)" = "$2" ]
}

# Every DSP tunable is written twice, under the legacy name and under the vendor namespace.
# The effect runs inside the vendor HAL process, and persist.asb.* lands in the default_prop
# SELinux context which a vendor domain generally cannot read - the vendor namespace is the one
# vendor code is meant to read.
_dspp() {
  _persist "persist.asb.dsp.$1" "$2"; _persist_ctx "persist.vendor.asb.dsp.$1" "$2"; _dspp_rc=$?
  [ "$1" = enable ] && { _dsp_enable_mirror; _dsp_offload_back; }
  return "$_dspp_rc"
}

# The DSP route watcher in service.sh and its heat check ask every minute whether the DSP is
# on. This is the only runtime writer of persist.asb.dsp.enable, so it leaves what the property
# now holds (read back, not what was asked) in a tmpfs file the watcher reads with a shell
# builtin. If the file cannot be written it is removed, and the watcher asks getprop (V66 test35).
_dsp_enable_mirror() {
  _dem="${ASB_DSP_ENABLE_FILE:-/dev/.asb/dsp_enable}"
  mkdir -p "${_dem%/*}" 2>/dev/null
  if getprop persist.asb.dsp.enable > "$_dem.tmp.$$" 2>/dev/null && mv -f "$_dem.tmp.$$" "$_dem" 2>/dev/null; then
    return 0
  fi
  rm -f "$_dem.tmp.$$" "$_dem" 2>/dev/null
  return 0
}
# V66 test36: the DSP turned off - offload back to what it was before asb_dsp_follow.sh took
# it away for the music (only when it did).
_dsp_offload_back() {
  [ "$(getprop persist.asb.dsp.enable 2>/dev/null)" = 1 ] && return 0
  [ -f "${ASB_DSP_OFFLOAD_STATE:-/dev/.asb/dsp_offload}" ] || return 0
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_dsp_follow.sh" --release </dev/null >/dev/null 2>&1
  return 0
}
# DSP plan D5: hardware offload off ahead of the music while the DSP is on for the route in use,
# given back otherwise. asb_dsp_follow.sh --early decides (owner decision 07.12: only for the
# outputs selected for the DSP); it reads a few properties and sets at most one.
_dsp_offload_early() {
  [ -f "$MODDIR/runtime/asb_dsp_follow.sh" ] || return 0
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_dsp_follow.sh" --early </dev/null >/dev/null 2>&1
  return 0
}

# Advanced-v1 requests are derived in every mode, including boot/mirror. Otherwise a
# restored config would keep stale properties until the user opened the audio editor.
# A value counts as moved when either copy differs: the effect reads the vendor copy first, so
# a vendor copy left behind needs the attacher woken as much as a new legacy value (issue #29).
_asb_dsp_advanced_prop() {
  { [ "$(getprop "persist.asb.dsp.$1" 2>/dev/null)" = "$2" ] \
    && [ "$(getprop "persist.vendor.asb.dsp.$1" 2>/dev/null)" = "$2" ]; } || _mwake=1
  _dspp "$1" "$2" || _vfail="${_vfail:+$_vfail }$1"
}
_asb_dsp_advanced_publish() {
  _dv="$(_cfg dsp_true_peak)"; case "$_dv" in 1|on|true) _dv=1 ;; *) _dv=0 ;; esac
  _asb_dsp_advanced_prop true_peak "$_dv"
  _dv="$(_cfg dsp_lookahead)"; case "$_dv" in 0|2|5|10) ;; *) _dv=5 ;; esac
  _asb_dsp_advanced_prop lookahead_ms "$_dv"
  _dv="$(_cfg dsp_dc_protect)"; case "$_dv" in 0|off|false) _dv=0 ;; *) _dv=1 ;; esac
  _asb_dsp_advanced_prop dc_protect "$_dv"
  # Clarity and the sub-bass filter (V66 test31). They used to be written by the mirror branch
  # only, and the WebUI (no argument / "dsp") and boot ("boot"/"dsp") never run mirror, so on
  # most phones both read back empty and the filters stayed off (16 of 19 field diags with
  # clarity > 0). Published here, in every mode, with the mirror branch's ranges; off = 0.
  _dv="$(_cfg dsp_clarity)"
  case "$_dv" in ''|off|*[!0-9]*) _dv=0 ;; esac
  { [ "$_dv" -ge 0 ] 2>/dev/null && [ "$_dv" -le 8 ] 2>/dev/null; } || _dv=0
  _asb_dsp_advanced_prop clarity "$_dv"
  _dv="$(_cfg dsp_rumble)"; case "$_dv" in 35|50|70) ;; *) _dv=0 ;; esac
  _asb_dsp_advanced_prop rumble_hz "$_dv"
  # Ringtone (V66 test36): the attacher's second instance on the primary output, which carries
  # ringtones, notifications and system sounds. 3 or 6 dB, off = 0; never more than +6 dB.
  # Issue #29: with a library that has the ringtone role the instance takes the loudspeaker's
  # own EQ (spk_eq_*, below) whatever the music plays on; "eq" keeps that EQ with no extra gain
  # (ring_eq=1). The extra gain is the loudspeaker's, so any heat step takes it away and leaves
  # the EQ (asb_dsp_ring_decide); ring_requested_mb is what the minute check gives back.
  _dv="$(_cfg dsp_ring)"; case "$_dv" in 3) _dv=300 ;; 6) _dv=600 ;; *) _dv=0 ;; esac
  _de=0; case "$(_cfg dsp_ring)" in eq|full|3|6) _de=1 ;; esac
  # V66 test50: "full" is the speaker EQ plus density (ring_body=1: a gentle 3:1 compressor
  # in the ringtone role, asb_dsp_core.h). Its make-up is loudness on the loudspeaker, so a
  # heat step takes it away with the extra gain; ring_body_requested is what comes back.
  _db=0; [ "$(_cfg dsp_ring)" = full ] && _db=1
  _asb_dsp_advanced_prop ring_requested_mb "$_dv"
  _asb_dsp_advanced_prop ring_body_requested "$_db"
  command -v asb_dsp_ring_decide >/dev/null 2>&1 && _dv="$(asb_dsp_ring_decide "$_dv")"
  command -v asb_dsp_ring_decide >/dev/null 2>&1 && _db="$(asb_dsp_ring_decide "$_db")"
  _asb_dsp_advanced_prop ring_gain_mb "$_dv"
  _asb_dsp_advanced_prop ring_body "$_db"
  _asb_dsp_advanced_prop ring_eq "$_de"
  # V66 test50, experimental (owner decision 11.12.2026): the phone maker's own music effect on
  # ringtones and notifications (dsp_ring_vendor=on). The attacher registers the uuid published
  # here as those streams' default effect; empty = off and it removes the registration. Only an
  # effect the phone's own audio effects configuration lists is ever published.
  _dv=""; [ "$(_cfg dsp_ring_vendor)" = on ] && _dv="$(_asb_vendor_ring_uuid)"
  _asb_dsp_advanced_prop ring_vendor_uuid "$_dv"
  _asb_publish_eq_bands speaker spk_eq
  _asb_publish_route_eq "$(getprop persist.asb.dsp.route 2>/dev/null)"
}
# _asb_vendor_ring_uuid: the uuid of the maker's music effect when the phone's audio effects
# configuration lists it, nothing otherwise. Known: OplusAudioX (OnePlus/OPPO/realme), seen on the
# OnePlus 15 as the insert effect on the music output (asbdiag A1). Read-only, a few small files.
ASB_VENDOR_RING_FX="41f6c0f4-5d8f-11ec-bf63-0242ac130002"
_asb_vendor_ring_uuid() {
  for _vd in ${ASB_AUDIO_EFFECTS_DIRS:-/odm/etc /vendor/etc /vendor/etc/audio /system/etc}; do
    for _vf in "$_vd"/audio_effects*.xml "$_vd"/audio_effects*.conf; do
      [ -f "$_vf" ] || continue
      if grep -qi "$ASB_VENDOR_RING_FX" "$_vf" 2>/dev/null; then
        echo "$ASB_VENDOR_RING_FX"; return 0
      fi
    done
  done
  return 0
}
# The three EQ bands of one output (speaker, wired or bt) from governor.conf. Shared by every
# apply and by "route-eq", which the DSP route watcher in service.sh runs when the music moves
# to another output: the bands used to be published only at an apply, so moving from the
# speaker to a USB DAC or to Bluetooth kept the speaker's EQ until the WebUI was opened.
_asb_publish_route_eq() { _asb_publish_eq_bands "$1" eq; }
# _asb_publish_eq_bands <route> <prefix>: the route's bands as <prefix>_b<n>_*. "eq" is the media
# route's set every instance reads; "spk_eq" is the loudspeaker's, read only in the ringtone role.
_asb_publish_eq_bands() {
  _eq_route="$1"; _eq_pre="$2"
  case "$_eq_route" in speaker|wired|bt) ;; *) _eq_route=speaker ;; esac
  _b=0
  while [ "$_b" -lt 3 ]; do
    case "$_b" in 0) _fd=100 ;; 1) _fd=1000 ;; *) _fd=8000 ;; esac
    _f="$(_cfg "dsp_eq_${_eq_route}_b${_b}_f")"
    _q="$(_cfg "dsp_eq_${_eq_route}_b${_b}_q")"
    _g="$(_cfg "dsp_eq_${_eq_route}_b${_b}_g")"
    _f="$(_dsp_int 40 "$_f" 16000 "$_fd")"
    _q="$(_dsp_int 3 "$_q" 40 10)"
    _g="$(_dsp_int -120 "$_g" 120 0)"
    _asb_dsp_advanced_prop "${_eq_pre}_b${_b}_f" "$_f"
    _asb_dsp_advanced_prop "${_eq_pre}_b${_b}_q_x100" "$((_q * 10))"
    _asb_dsp_advanced_prop "${_eq_pre}_b${_b}_gain_mb" "$((_g * 10))"
    _b=$((_b + 1))
  done
}

# "dsp" restricts this run to the DSP values and skips the audioserver restart: the attach
# daemon hands the new gain to the live effect over binder, so there is no need to tear the
# audio stack down and no momentary drop-out when the slider moves.
_mode="${1:-all}"

# V66 test40: the gain first. A slider move waited for the whole DSP pass (profile, Bluetooth
# settings, dumpsys, every tunable) before the attach daemon heard of it: seconds per move. With
# the DSP already on, the new gain goes out at once - requested and applied value, the heat
# back-off for the route already published, the signal - and the full pass follows and corrects
# it if the route or anything else moved. "gain N" (the WebUI, before the setting is written) does
# only this; "dsp" does this, then everything else. With the DSP off, or no valid gain, nothing.
_gain_fast() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ] 2>/dev/null && [ "$1" -le 30 ] 2>/dev/null || return 1
  [ "$(getprop persist.asb.dsp.enable 2>/dev/null)" = 1 ] || return 1
  [ "$(getprop persist.vendor.asb.dsp.enable 2>/dev/null)" = 1 ] || return 1
  [ -f /vendor/lib64/soundfx/libz_asbdsp.so ] || [ -f /vendor/lib/soundfx/libz_asbdsp.so ] || return 1
  # One awk instead of two five-process _cfg pipelines (V67: this runs while the slider moves).
  _gf_off="$(awk '{ k = $0; sub(/^[[:space:]]*/, "", k); sub(/=.*/, "", k) }
    (k == "audio_profile" || k == "dsp_outputs") && !(k in s) { v = $0; sub(/.*=/, "", v); gsub(/[ \r]/, "", v); s[k] = tolower(v) }
    END { print (s["audio_profile"] == "eq_compat" || s["dsp_outputs"] == "off") ? 1 : 0 }' "$CONF" 2>/dev/null)"
  [ "$_gf_off" = 0 ] || return 1
  _gf_route="$(getprop persist.asb.dsp.route 2>/dev/null)"
  case "$_gf_route" in speaker|wired|bt|call) : ;; *) _gf_route=speaker ;; esac
  _gf_req=$(($1 * 100)); _gf_app="$_gf_req"; [ "$_gf_app" -gt 3000 ] && _gf_app=3000
  if command -v asb_dsp_thermal_decide >/dev/null 2>&1; then
    _gf_app="$(asb_dsp_thermal_decide "$_gf_req" "$_gf_route")"
  fi
  case "$_gf_app" in ''|*[!0-9]*) return 1 ;; esac
  [ "$(getprop persist.vendor.asb.dsp.gain_mb 2>/dev/null)" = "$_gf_app" ] && return 0
  _persist persist.asb.dsp.gain_requested_mb "$_gf_req"
  _persist persist.asb.dsp.gain_applied_mb "$_gf_app"
  _dspp gain_mb "$_gf_app"
  pkill -USR1 -f asb_dsp_attach 2>/dev/null || killall -USR1 asb_dsp_attach 2>/dev/null || true
  return 0
}
# V67: the tone sliders land while the finger moves, like the gain: that one value pair and the
# signal, nothing else. The full "dsp" pass after the release writes and checks everything again.
_tune_fast() {
  case "$1" in
    dsp_bass) _tf_p=bass_db; _tf_max=10 ;; dsp_voice) _tf_p=voice; _tf_max=10 ;;
    dsp_width) _tf_p=width; _tf_max=10 ;; dsp_clarity) _tf_p=clarity; _tf_max=8 ;;
    *) return 1 ;;
  esac
  case "$2" in ''|*[!0-9]*) return 1 ;; esac
  [ "$2" -le "$_tf_max" ] 2>/dev/null || return 1
  [ "$(getprop persist.asb.dsp.enable 2>/dev/null)" = 1 ] || return 1
  _dspp "$_tf_p" "$2"
  pkill -USR1 -f asb_dsp_attach 2>/dev/null || killall -USR1 asb_dsp_attach 2>/dev/null || true
  return 0
}
# "live <key> <value>": the WebUI while a DSP slider is dragged, before the setting is written.
if [ "$_mode" = live ]; then
  case "${2:-}" in dsp_loudness) _gain_fast "${3:-}" ;; *) _tune_fast "${2:-}" "${3:-}" ;; esac \
    && echo "applied: ${2}=${3} (live)"
  exit 0
fi
if [ "$_mode" = gain ]; then
  _gain_fast "${2:-}" && echo "applied: gain=${2} (live, gain only)"
  exit 0
fi
[ "$_mode" = dsp ] && _gain_fast "$(_cfg dsp_loudness)"

# "route-eq <route>": only the EQ bands of the output the music now plays on. Run by the DSP
# route watcher (service.sh) after it published the new route; the watcher then wakes the attach
# daemon, which hands the effect its parameters again (the bands are re-read). Exit 0 when a band
# moved. The call link (bt_sco) keeps the bands it had: the attacher passes calls through at
# unity, and the media output's EQ is the one wanted when the call ends.
if [ "$_mode" = "route-eq" ]; then
  case "${2:-}" in
    speaker|wired|bt)
      _mwake=0; _vfail=""
      _asb_publish_route_eq "$2"
      [ -n "$_vfail" ] && echo "route eq: vendor copy not written: $_vfail"
      if [ "$_mwake" = 1 ]; then echo "route eq: $2 bands published"; exit 0; fi
      echo "route eq: $2 bands unchanged"; exit 1 ;;
    *) echo "route eq: kept for route ${2:-none}"; exit 1 ;;
  esac
fi

# "probe-ring-eq" (plan X4 probe for dsp_ring=eq): the speaker EQ for ringtones needs a DSP
# library and an attach daemon that both know the ringtone role (issue #29). Reads two files,
# writes nothing.
case "$_mode" in
  probe-ring-eq)
    _pr_lib=""
    for _pr_c in ${ASB_DSP_LIB:-/vendor/lib64/soundfx/libz_asbdsp.so /vendor/lib/soundfx/libz_asbdsp.so}; do
      [ -f "$_pr_c" ] && { _pr_lib="$_pr_c"; break; }
    done
    [ -n "$_pr_lib" ] || { echo 'absent|no_dsp_library'; exit 1; }
    grep -aq 'asb_role_v1=ring_speaker_eq' "$_pr_lib" 2>/dev/null || { echo 'absent|library_predates_ring_eq'; exit 1; }
    grep -aq 'persist.asb.dsp.ring_eq' "${ASB_DSP_ATTACH_BIN:-/data/adb/asb/asb_dsp_attach}" 2>/dev/null \
      || { echo 'absent|attacher_predates_ring_eq'; exit 1; }
    echo 'ok|ring_role'
    exit 0 ;;
  # V66 test50 (dsp_ring_vendor): the maker's effect listed in the phone's audio effects
  # configuration and an attach daemon that registers it. Reads files, writes nothing.
  probe-ring-vendor)
    [ -n "$(_asb_vendor_ring_uuid)" ] || { echo 'absent|no_maker_effect'; exit 1; }
    grep -aq 'persist.asb.dsp.ring_vendor_uuid' "${ASB_DSP_ATTACH_BIN:-/data/adb/asb/asb_dsp_attach}" 2>/dev/null \
      || { echo 'absent|attacher_predates_ring_vendor'; exit 1; }
    echo 'ok|maker_effect'
    exit 0 ;;
esac

# A manual WebUI action is explicit consent to restore this selected policy after a reboot.
# The internal `boot`/`mirror` modes must never create consent on their own.
case "$_mode" in
  all|dsp)
    mkdir -p /data/adb/asb 2>/dev/null || true
    true > /data/adb/asb/audio_user_policy_enabled 2>/dev/null || true
    ;;
esac

# "mirror" republishes whatever the DSP properties currently hold under the vendor namespace
# and does nothing else.
if [ "$_mode" = "mirror" ]; then
  # Mirror never sets `enable`, but it runs at every boot where the DSP was on before: leave
  # the route watcher what the property holds.
  _dsp_enable_mirror
  # Reconcile the VALUE properties against the config before republishing.
  #
  # Mirror deliberately does not touch `enable` - see above.
  # But it used to republish every property verbatim, including gain, and that left the gain
  # frozen forever: the boot path only calls the full "dsp" mode when persist.asb.dsp.enable is
  # not 1, and `enable` is a PERSIST property, so once the DSP has been on once, boot goes to
  # mirror every time from then on and nothing ever re-derives gain from the config.
  #
  # Observed on a real device: governor.conf said dsp_loudness=1 (+1 dB) while the daemon
  # attached at gain_mb=1800 (+18 dB) - a stale value from an earlier setting, surviving a
  # fresh reinstall because the config is restored but the property is not recomputed.
  #
  # Recomputing just the scalar gain here is safe: it needs no library present, it
  # cannot switch the DSP off, and it makes the property track the config the way the
  # user already believes it does.
  _mdsp="$(_cfg dsp_loudness)"
  case "$_mdsp" in
    ''|off|0|*[!0-9]*) : ;;
    *)
      if [ "$_mdsp" -ge 1 ] 2>/dev/null && [ "$_mdsp" -le 30 ] 2>/dev/null; then
        _mrequested="$(( _mdsp * 100 ))"
        _mapplied="$_mrequested"
        # Current legacy and AIDL DSP sources use the same +30 dB ceiling. The effect still
        # protects output with its sample-peak limiter and final hard sample clamp. Previously
        # shipped prebuilt libraries remain capped at +25 dB until the user rebuilds them.
        [ "$_mapplied" -gt 3000 ] && _mapplied=3000
        # Back the gain off while the phone is hot - on the loudspeaker only, from the battery
        # temperature, with hysteresis (asb_dsp_thermal.sh; fix135).
        #
        # This read cpu_max_c, the hottest core at that instant, and the Smart tuner calls
        # mirror exactly when that number has just jumped (a heat band crossing) or the
        # foreground changed - so a volume-panel animation could cut +25 dB to +8 dB and only
        # the next app switch (opening the WebUI) gave it back. Reported from the field as
        # "change the volume and the sound sinks and goes flat; open the WebUI and it is back".
        if command -v asb_dsp_thermal_decide >/dev/null 2>&1; then
          _mapplied="$(asb_dsp_thermal_decide "$_mrequested")"
        fi
        _persist persist.asb.dsp.gain_requested_mb "$_mrequested"
        _persist persist.asb.dsp.gain_applied_mb "$_mapplied"
        _mhave="$(getprop persist.asb.dsp.gain_mb 2>/dev/null)"
        if [ "$_mhave" != "$_mapplied" ]; then
          _persist persist.asb.dsp.gain_mb "$_mapplied"
          # The vendor copy follows below; the daemon is woken after it so the effect gets the
          # new gain now, not at its next 30 s poll.
          _mwake=1
          echo "dsp gain reconciled from config: requested=${_mrequested}mB applied=${_mapplied}mB"
        fi
      fi
      ;;
  esac
  # Same story for bass: it is a plain scalar read from the config, and leaving it
  # stale produces the same silent divergence.
  _mbass="$(_cfg dsp_bass)"
  case "$_mbass" in
    ''|off|*[!0-9]*) : ;;
    *)
      if [ "$_mbass" -ge 0 ] 2>/dev/null && [ "$_mbass" -le 10 ] 2>/dev/null; then
        _mbhave="$(getprop persist.asb.dsp.bass_db 2>/dev/null)"
        if [ "$_mbhave" != "$_mbass" ]; then
          _persist persist.asb.dsp.bass_db "$_mbass"; _mwake=1
        fi
      fi
      ;;
  esac
  _mvoice="$(_cfg dsp_voice)"
  case "$_mvoice" in
    ''|off|*[!0-9]*) : ;;
    *)
      if [ "$_mvoice" -ge 0 ] 2>/dev/null && [ "$_mvoice" -le 10 ] 2>/dev/null; then
        _mvhave="$(getprop persist.asb.dsp.voice 2>/dev/null)"
        if [ "$_mvhave" != "$_mvoice" ]; then
          _persist persist.asb.dsp.voice "$_mvoice"; _mwake=1
        fi
      fi
      ;;
  esac
  _mwidth="$(_cfg dsp_width)"
  case "$_mwidth" in
    ''|off|*[!0-9]*) : ;;
    *)
      if [ "$_mwidth" -ge 0 ] 2>/dev/null && [ "$_mwidth" -le 10 ] 2>/dev/null; then
        _mwhave="$(getprop persist.asb.dsp.width 2>/dev/null)"
        if [ "$_mwhave" != "$_mwidth" ]; then
          _persist persist.asb.dsp.width "$_mwidth"; _mwake=1
        fi
      fi
      ;;
  esac
  _mclarity="$(_cfg dsp_clarity)"
  case "$_mclarity" in
    ''|off|*[!0-9]*) : ;;
    *) if [ "$_mclarity" -ge 0 ] 2>/dev/null && [ "$_mclarity" -le 8 ] 2>/dev/null; then
         _mchave="$(getprop persist.asb.dsp.clarity 2>/dev/null)"
         if [ "$_mchave" != "$_mclarity" ]; then
           _persist persist.asb.dsp.clarity "$_mclarity"; _mwake=1
         fi
       fi ;;
  esac
  _mrumble="$(_cfg dsp_rumble)"
  case "$_mrumble" in 35|50|70) ;; *) _mrumble=0 ;; esac
  _mrhave="$(getprop persist.asb.dsp.rumble_hz 2>/dev/null)"
  if [ "$_mrhave" != "$_mrumble" ]; then
    _persist persist.asb.dsp.rumble_hz "$_mrumble"; _mwake=1
  fi
  _mhead="$(_cfg dsp_headroom)"
  case "$_mhead" in
    15|30|50|100)
      _mhhave="$(getprop persist.asb.dsp.ceiling_mb 2>/dev/null)"
      if [ "$_mhhave" != "-$_mhead" ]; then
        _persist persist.asb.dsp.ceiling_mb "-$_mhead"; _mwake=1
      fi ;;
  esac
  _asb_dsp_advanced_publish
  for _k in enable gain_mb ceiling_mb comp comp_ratio_x10 comp_thresh_mb softclip postgain_x100 bass_db voice width clarity rumble_hz true_peak lookahead_ms dc_protect eq_b0_f eq_b0_q_x100 eq_b0_gain_mb eq_b1_f eq_b1_q_x100 eq_b1_gain_mb eq_b2_f eq_b2_q_x100 eq_b2_gain_mb; do
    _v="$(getprop "persist.asb.dsp.$_k" 2>/dev/null)"
    [ -n "$_v" ] || continue
    [ "$(getprop "persist.vendor.asb.dsp.$_k" 2>/dev/null)" = "$_v" ] && continue
    _persist_ctx "persist.vendor.asb.dsp.$_k" "$_v" || echo "vendor copy not written: $_k"
    _mwake=1
  done
  if [ "${_mwake:-0}" = 1 ]; then
    pkill -USR1 -f asb_dsp_attach 2>/dev/null \
      || killall -USR1 asb_dsp_attach 2>/dev/null || true
  fi
  echo "mirrored dsp props into the vendor namespace"
  exit 0
fi

changed=""

# ---- audio_profile ---------------------------------------------------------------
_ap="$(_cfg audio_profile)"
case "$_ap" in eq_compat|stock|hifi) : ;; *) _ap="stock" ;; esac
setprop ro.audio.bt.connect.disable.mute true 2>/dev/null || true
if [ "$_ap" = "eq_compat" ]; then
  _persist persist.audio.uhqa 0
  _persist persist.vendor.audio.uhqa false
  setprop af.resampler.quality 0 2>/dev/null || true
else
  _persist persist.audio.hifi.int_codec true
  _persist persist.vendor.audio.hifi.int_codec true
  # AEC belongs to the call path, not to a media profile. Do not change it
  # from stock/HiFi: a device-specific call tweak must be a separate opt-in
  # capability with its own baseline, call-state guard and rollback.
  if [ "$_ap" = "hifi" ]; then
    setprop ro.audio.hifi true 2>/dev/null || true
    setprop ro.vendor.audio.hifi true 2>/dev/null || true
    _persist persist.audio.hifi true
    _persist persist.vendor.audio.hifi true
    _persist persist.audio.uhqa 1
    _persist persist.vendor.audio.uhqa true
    # DO NOT set af.resampler.quality here.
    # 7=DYN_HIGH), and this line used to write 255 - out of range, silently dropped, so hifi
    # always ran at DEFAULT.
    setprop af.resampler.quality 0 2>/dev/null || true
  else
    # Stock profile must actively undo the persistent HiFi values that an earlier manual
    # selection set; otherwise a visible Stock choice kept the old boot policy alive.
    _persist persist.audio.hifi false
    _persist persist.vendor.audio.hifi false
    _persist persist.audio.uhqa 0
    _persist persist.vendor.audio.uhqa false
    setprop af.resampler.quality 0 2>/dev/null || true
  fi
fi
changed="${changed}profile=${_ap} "

# ---- bt_absvol_mode -------------------------------------------------------------- A2DP
# offload.
# system.prop pins the four offload properties to "enabled" at boot, which is right for on|auto
# but silently ignores off - the key documented three values and honoured one.
#
# Offload hands A2DP encoding to the DSP: better battery, but effect engines (ViPER, and our
# own DSP) never see the stream, because it bypasses the framework mixer.
# That is exactly why someone would want it off, and it has to be a live settings write rather
# than a system.prop line, since system.prop cannot express "leave it alone".
_a2dp="$(_cfg bt_a2dp_offload)"
case "$_a2dp" in
  off|0|false)
    _asb_setting_put global bluetooth_a2dp_offload_enabled 0 || true
    if _has resetprop; then
      resetprop -n persist.bluetooth.a2dp_offload.disabled true >/dev/null 2>&1 || true
      resetprop -n persist.vendor.bluetooth.a2dp_offload.disabled true >/dev/null 2>&1 || true
    fi
    changed="${changed}a2dp_offload=off " ;;
  on|1|true)
    _asb_setting_put global bluetooth_a2dp_offload_enabled 1 || true
    if _has resetprop; then
      resetprop -n persist.bluetooth.a2dp_offload.disabled false >/dev/null 2>&1 || true
      resetprop -n persist.vendor.bluetooth.a2dp_offload.disabled false >/dev/null 2>&1 || true
    fi ;;
  *) : ;;   # auto: leave whatever the ROM and other modules decided
esac

_bt="$(_cfg bt_absvol_mode)"
case "$_bt" in on|disabled) _bt="disabled" ;; *) _bt="stock" ;; esac
if [ "$_bt" = "disabled" ]; then _dav=1; _dp="true"; else _dav=0; _dp="false"; fi
if _has settings; then
  _asb_setting_put global bluetooth_disable_absolute_volume "$_dav" || true
  _asb_setting_put secure bluetooth_disable_absolute_volume "$_dav" || true
fi
_persist persist.bluetooth.disableabsvol "$_dp"
_persist persist.vendor.bluetooth.disableabsvol "$_dp"
changed="${changed}bt_absvol=${_bt} "

# ---- dsp_loudness (gain only) ---------------------------------------------------- Slider
# UI accepts 0..30 dB. The same +30 dB ceiling is compiled into current AIDL and legacy
# DSP cores; their sample-peak limiter and final sample clamp remain active at every value.
# The DSP effect re-reads persist.asb.dsp.* on ENABLE, and the audioserver restart below
# triggers that ENABLE - which is why gain changes here apply live, no reboot.
_dsp="$(_cfg dsp_loudness)"
_dsp_ok=0
case "$_dsp" in
  ''|off|0) _dsp_ok=0 ;;
  *[!0-9]*) _dsp_ok=0 ;;
  *) [ "$_dsp" -ge 1 ] 2>/dev/null && [ "$_dsp" -le 30 ] 2>/dev/null && _dsp_ok=1 ;;
esac
# The eq_compat profile exists to hand the stream to an external engine (ViPER and friends).
# Our own effect sits on the same output and the external driver then does not see the stream
# at all, so the two cannot share it: eq_compat wins and the DSP is turned off outright.
_dsp_eq_off=0
if [ "$_ap" = "eq_compat" ] && [ "$_dsp_ok" = "1" ]; then
  _dsp_ok=0
  _dsp_eq_off=1
fi
_dsp_out_off=0
if [ "$(_cfg dsp_outputs)" = "off" ] && [ "$_dsp_ok" = "1" ]; then
  _dsp_ok=0
  _dsp_out_off=1
fi
if [ "$_dsp_ok" = "1" ]; then
    if [ -f /vendor/lib64/soundfx/libz_asbdsp.so ] || [ -f /vendor/lib/soundfx/libz_asbdsp.so ]; then
      _dsp_requested_mb="$((_dsp * 100))"
      _dsp_applied_mb="$_dsp_requested_mb"
      [ "$_dsp_applied_mb" -gt 3000 ] && _dsp_applied_mb=3000
      _persist persist.asb.dsp.gain_requested_mb "$_dsp_requested_mb"
      _dspp enable 1
      # Output routing. The library reads this and skips the effect on any sink whose
      # name does not match - previously it attached to everything, so a Bluetooth-only
      # boost also lifted the loudspeaker, which is the driver least able to take it.
      _dsp_out="$(_cfg dsp_outputs)"
      case "$_dsp_out" in
        ''|all) _dsp_out="all" ;;
        speaker|wired|bt|speaker+wired|speaker+bt|wired+bt) : ;;
        *) _dsp_out="all" ;;
      esac
      _dspp outputs "$_dsp_out"
      # Publish the CURRENT route as well.
      #
      # The library filters on the device the framework hands it, but on the global mix
      # that information does not always arrive - and an effect that never learns its
      # route was treating "bt" as permission to process the speaker. Reading the live
      # route here and exposing it as a property gives the library something to check
      # when the framework tells it nothing.
      #
      # dumpsys is the source of truth for what audio is coming out of right now; the
      # order matters, because a phone with headphones connected AND a BT device paired
      # routes to whichever was selected last, not to both.
      _asb_route=""
      if _has dumpsys; then
        # The "Devices:" line of the STREAM_MUSIC block, as the route watcher in service.sh
        # reads it (fix135 here). The first "Devices:" line anywhere in the dump belongs to
        # whichever stream is listed first - a call or system stream - not to the music.
        _rt_all="$(dumpsys audio 2>/dev/null)"
        _rt_dump="$(printf '%s\n' "$_rt_all" | awk '/^[[:space:]]*- STREAM_MUSIC:/ { m = 1; next }
                    m && /^[[:space:]]*- STREAM_/ { exit }
                    m && /Devices:/ { print; exit }')"
        [ -n "$_rt_dump" ] || _rt_dump="$(printf '%s\n' "$_rt_all" | grep -m1 -iE 'Device[s]?: *(speaker|bt|ble|usb|wired|headset|headphone)')"
        _rt_all=""
        # bt_sco is the CALL link (HFP), not the media one: an app opened a voice channel
        # and the headset was moved off A2DP. Treating it as "bt" let a Bluetooth music
        # boost (a field config had +25 dB) process whatever reached the mix during a VoIP
        # call or voice note. It gets a route of its own that no dsp_outputs value names.
        case "$_rt_dump" in
          *bt_sco*|*BLUETOOTH_SCO*) _asb_route="call" ;;
          *ble_headset*|*ble_speaker*|*ble_broadcast*|*le_audio*|*BLE_*) _asb_route="bt" ;;
          *bt_a2dp*|*BLUETOOTH_A2DP*|*bt_le*) _asb_route="bt" ;;
          *usb*|*USB*|*wired_headset*|*wired_headphone*|*HEADSET*|*HEADPHONE*) _asb_route="wired" ;;
          *speaker*|*SPEAKER*) _asb_route="speaker" ;;
        esac
      fi
      # Fall back to the A2DP connection state: if something is connected over A2DP and
      # playing, the route is bt whatever the dump said.
      if [ -z "$_asb_route" ] && _has dumpsys; then
        dumpsys bluetooth_manager 2>/dev/null | grep -qiE 'A2DP.*(connected|playing)' \
          && _asb_route="bt"
      fi
      [ -n "$_asb_route" ] || _asb_route="speaker"
      _dspp route "$_asb_route"
      # The gain, now that the route is known: the heat back-off only touches the speaker
      # (asb_dsp_thermal.sh). Same decision as the Smart tuner's mirror and the minute
      # watcher, so a slider move cannot hand out a gain the next check takes away.
      if command -v asb_dsp_thermal_decide >/dev/null 2>&1; then
        _dsp_applied_mb="$(asb_dsp_thermal_decide "$_dsp_requested_mb" "$_asb_route")"
      fi
      _persist persist.asb.dsp.gain_applied_mb "$_dsp_applied_mb"
      _dspp gain_mb "$_dsp_applied_mb"
      # Say whether the effect is supposed to process the CURRENT route, and why not.
      #
      # enable=1 only means the gain is configured. With dsp_outputs=bt and the sound on
      # the speaker the effect correctly does nothing - and every capture showed the DSP
      # as "off" with no way to tell "disabled", "not this route" and "broken" apart. An
      # audit read a 4-hour speaker video phase next to "gain 400 mB" and had to rule out
      # the DSP as the drain by hand.
      #
      # route_allowed is what the outputs setting permits for the route detected now;
      # inactive_reason names the cause when it is 0. Neither claims the effect is
      # attached - that is the audio HAL's to report - only what ASB asked for.
      case "$_asb_route:$_dsp_out" in
        call:*) _dsp_ra=0 ;;
        *:all) _dsp_ra=1 ;;
        *) case "+$_dsp_out+" in *"+$_asb_route+"*) _dsp_ra=1 ;; *) _dsp_ra=0 ;; esac ;;
      esac
      _dspp route_allowed "$_dsp_ra"
      if [ "$_dsp_ra" = "1" ]; then
        _dspp inactive_reason "none"
      else
        _dspp inactive_reason "route_${_asb_route}_not_in_${_dsp_out}"
      fi
      _dsp_offload_early
      _dsp_head="$(_cfg dsp_headroom)"
      case "$_dsp_head" in 15|30|50|100) ;; *) _dsp_head=15 ;; esac
      _dspp ceiling_mb "-$_dsp_head"
      # Compressor, on unless the user asked for it off.
      #
      # It exists so that large gain does not simply slam into the limiter: 6:1 above -24 dBFS
      # holds the body of the track down while the peaks stay clean.
      # At +2..+4 dB it is the wrong one - peaks barely reach the ceiling anyway, so all the
      # compressor does is squash dynamics that never needed squashing, which is exactly what
      # someone listening to a mastered recording hears as "processed".
      #
      # Turning it off does NOT remove the limiter: sample peaks are still caught at the
      # ceiling, so this cannot clip. What it can do at high gain is make the limiter work
      # continuously instead of occasionally, which sounds worse than the compressor did.
      _dsp_comp="$(_cfg dsp_compressor)"
      case "$_dsp_comp" in
        off|0|false) _dspp comp 0; changed="${changed}comp=off " ;;
        *)           _dspp comp 1 ;;
      esac
      _dspp comp_ratio_x10 60
      _dspp comp_thresh_mb -2400
      changed="${changed}dsp=requested+${_dsp}dB/applied+$(( _dsp_applied_mb / 100 ))dB "
    else
      # The library is only mounted after the overlay comes up.
      _dspp enable 0
      _dspp route_allowed 0
      _dspp inactive_reason "needs_reboot"
      changed="${changed}dsp=needs-reboot "
    fi
elif [ "$_dsp_eq_off" = "1" ]; then
    _dspp enable 0
    _dspp route_allowed 0
    _dspp inactive_reason "eq_compat"
    changed="${changed}dsp=off(eq_compat) "
elif [ "$_dsp_out_off" = "1" ]; then
    _dspp enable 0
    _dspp route_allowed 0
    _dspp inactive_reason "outputs_off"
    changed="${changed}dsp=off(outputs) "
else
    _dspp enable 0
    _dspp route_allowed 0
    _dspp inactive_reason "disabled"
    changed="${changed}dsp=off "
fi

# ---- advanced-v1 DSP: true peak, look-ahead, DC protection and per-output PEQ --------
# These properties are requests to a rebuilt advanced-v1 library. The old shipped sample-peak
# prebuilt ignores them; tools/asb_diag.sh reports that capability boundary explicitly.
_asb_dsp_advanced_publish

# ---- saturation: permanently off -------------------------------------------------- The tanh
# saturator is gone from the UI: at every drive it audibly buzzed on real material, which is
# not a trade worth offering.
_dspp softclip 0
_dspp postgain_x100 300

# ---- dsp_bass (low-shelf boost) --------------------------------------------------- A shelf
# at 90 Hz: full lift at DC, half of it at the corner, nothing above ~1 kHz.
# It runs at the head of the chain so the compressor and limiter see the boosted low end -
# which also means the extra bass eats headroom and the limiter engages sooner.
_bs="$(_cfg dsp_bass)"
case "$_bs" in
  ''|off|0)  _bsx=0 ;;
  *[!0-9]*)  _bsx=0 ;;
  *) if [ "$_bs" -ge 1 ] 2>/dev/null && [ "$_bs" -le 10 ] 2>/dev/null; then _bsx="$_bs"; else _bsx=0; fi ;;
esac
_dspp bass_db "$_bsx"
[ "$_bsx" = "0" ] && changed="${changed}bass=off " || changed="${changed}bass=+${_bsx}dB "

# ---- dsp_voice (voice tone) ------------------------------------------------------- Two
# broad bands in the shared core: +0.5 dB/step of body at 350 Hz, -0.6 dB/step of presence
# at 3.2 kHz. For the "tinny / shrill voice on the speaker" complaint: a phone speaker
# barely reproduces the 90 Hz bass shelf, but it does reproduce the body band.
_vo="$(_cfg dsp_voice)"
case "$_vo" in
  ''|off|0)  _vox=0 ;;
  *[!0-9]*)  _vox=0 ;;
  *) if [ "$_vo" -ge 1 ] 2>/dev/null && [ "$_vo" -le 10 ] 2>/dev/null; then _vox="$_vo"; else _vox=0; fi ;;
esac
_dspp voice "$_vox"
[ "$_vox" = "0" ] && changed="${changed}voice=off " || changed="${changed}voice=${_vox} "

_wd="$(_cfg dsp_width)"
case "$_wd" in
  ''|off|0)  _wdx=0 ;;
  *[!0-9]*)  _wdx=0 ;;
  *) if [ "$_wd" -ge 1 ] 2>/dev/null && [ "$_wd" -le 10 ] 2>/dev/null; then _wdx="$_wd"; else _wdx=0; fi ;;
esac
_dspp width "$_wdx"
[ "$_wdx" = "0" ] && changed="${changed}width=off " || changed="${changed}width=${_wdx} "

# ---- go live ----------------------------------------------------------------------
# Wake the attach helper on every run, not only in "dsp" mode.
#
# The helper sleeps 60 s while the effect is off, so a settings change it does not
# hear about lands up to a minute late - which is exactly the delay reported when
# turning the gain on and starting music. SIGUSR1 interrupts that sleep.
#
# The WebUI calls this script with no mode argument (index.html:5897), so the signal
# was only sent on the boot path that already passes "dsp". Sending it regardless
# costs one pkill against a process that may not exist and needs no rebuild of the
# binary - the handler is already there.
pkill -USR1 -f asb_dsp_attach 2>/dev/null \
  || killall -USR1 asb_dsp_attach 2>/dev/null || true
if [ "$_mode" = "dsp" ]; then
  # No audioserver restart: the attach daemon hands the new gain to the already-running
  # effect over binder, so the change is immediate and the audio never drops out. The
  # signal only cuts the daemon's poll sleep short so it does not wait up to 30 s.
  pkill -USR1 -f asb_dsp_attach 2>/dev/null \
    || killall -USR1 asb_dsp_attach 2>/dev/null || true
  echo "applied: $changed (live - no audioserver restart)"
  exit 0
fi
# Boot restoration must not restart audioserver: services are already live and a restart can
# produce a user-visible route drop or Bluetooth renegotiation. The properties are persistent
# and the regular boot path will re-read them naturally.
if [ "$_mode" = "boot" ]; then
  echo "applied: $changed (boot restore, no audioserver restart)"
  exit 0
fi
setprop ctl.restart audioserver 2>/dev/null || true
echo "applied: $changed"

# ---- read back what is ACTUALLY live ---------------------------------------------- Testers
# reasonably ask "how do I know any of this took effect?" - printing what we wrote proves
# nothing, because a property can be rejected (out-of-range values are silently dropped) or
# overwritten by the platform.
_n=0
while [ "$_n" -lt 20 ]; do
  [ "$(getprop init.svc.audioserver 2>/dev/null)" = "running" ] && break
  sleep 1; _n=$((_n + 1))
done
sleep 1
echo ""
echo "live state after audioserver restart:"
printf '  %-42s = %s\n' "audio_profile (config)"          "$_ap"
printf '  %-42s = %s\n' "af.resampler.quality"            "$(getprop af.resampler.quality 2>/dev/null)"
printf '  %-42s = %s\n' "audio_resampler (config)"        "$(_cfg audio_resampler)"
printf '  %-42s = %s\n' "ro.audio.resampler.psd.stopband"  "$(getprop ro.audio.resampler.psd.stopband 2>/dev/null)"
printf '  %-42s = %s\n' "ro.audio.resampler.psd.halflength" "$(getprop ro.audio.resampler.psd.halflength 2>/dev/null)"
printf '  %-42s = %s\n' "media_vol_steps (config)"        "$(_cfg media_vol_steps)"
printf '  %-42s = %s\n' "ro.config.media_vol_steps"       "$(getprop ro.config.media_vol_steps 2>/dev/null)"
printf '  %-42s = %s\n' "persist.audio.uhqa"              "$(getprop persist.audio.uhqa 2>/dev/null)"
printf '  %-42s = %s\n' "persist.vendor.audio.uhqa"       "$(getprop persist.vendor.audio.uhqa 2>/dev/null)"
printf '  %-42s = %s\n' "persist.audio.hifi.int_codec"    "$(getprop persist.audio.hifi.int_codec 2>/dev/null)"
printf '  %-42s = %s\n' "bt_absvol_mode (config)"         "$_bt"
printf '  %-42s = %s\n' "persist.bluetooth.disableabsvol" "$(getprop persist.bluetooth.disableabsvol 2>/dev/null)"
printf '  %-42s = %s\n' "dsp_loudness (config)"           "$_dsp"
printf '  %-42s = %s\n' "persist.asb.dsp.enable"          "$(getprop persist.asb.dsp.enable 2>/dev/null)"
printf '  %-42s = %s\n' "persist.asb.dsp.gain_mb"         "$(getprop persist.asb.dsp.gain_mb 2>/dev/null)"
printf '  %-42s = %s\n' "persist.asb.dsp.comp"            "$(getprop persist.asb.dsp.comp 2>/dev/null)"
printf '  %-42s = %s\n' "persist.asb.dsp.comp_ratio_x10"  "$(getprop persist.asb.dsp.comp_ratio_x10 2>/dev/null)"
printf '  %-42s = %s\n' "libz_asbdsp.so present"            "$({ [ -f /vendor/lib64/soundfx/libz_asbdsp.so ] || [ -f /vendor/lib/soundfx/libz_asbdsp.so ]; } && echo yes || echo no)"
printf '  %-42s = %s\n' "audioserver"                     "$(getprop init.svc.audioserver 2>/dev/null)"
echo ""
echo "note: af.resampler.quality must read 0 (DEFAULT). ASB deliberately does not raise"
echo "      it: forcing VERY_HIGH starves the audio thread and breaks calls/playback."
exit 0
