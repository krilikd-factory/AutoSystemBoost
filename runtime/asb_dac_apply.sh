#!/system/bin/sh
# asb_dac_apply.sh - the Hi-Fi DAC mode (audio_dac_hifi) on the mixer file the audio HAL reads.
#
# The mode used to be applied only by the dynamic-tweak pass (post-fs-data), which runs on a
# module with VENDOR_OVERLAY=1 and a fingerprint-validated device pack. Every build ships
# VENDOR_OVERLAY=0, so the WebUI stored the setting and nothing changed: a OnePlus 15 diag
# (09.12.2026) read audio_dac_hifi=2 while /vendor/etc/audio/sku_canoe/mixer_paths_canoe_cdp.xml
# still said CLS_H_HIFI, and the user heard stock after every reboot.
#
# The live mixer sits under /vendor, which the module tree does not reach on these devices, so
# it goes the way the effects config already goes: a patched copy under odm_patched, one
# manifest line per file, bound and read back by asb_odm_rebind.sh at boot (audioserver is
# restarted once when an audio file changed, and the HAL re-reads the mixer with it).
#
#   build    rebuild this script's payloads and manifest lines from stock + the setting
#   status   one line per mixer file this script manages
#
# The stock base: when ASB's bind is not in front of the live path, the live file IS the
# partition's file and is snapshotted afresh - so an OTA is picked up by itself at the next
# boot, before the bind. With ASB's bind in front (a change from the WebUI), the snapshot taken
# before it is the base. Mode 0 drops the lines; the bind already in place goes with the reboot.
# A target another writer already owns in the manifest (the installer's /odm mixer line) is
# left to it - two writers for one target is how the effects config was once lost.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_DAC_CONF:-$MODDIR/config/governor.conf}"
STATE="${ASB_ODM_STATE:-/data/adb/asb}"
ROOT="${ASB_ODM_PATCHED:-$STATE/odm_patched}"
MAN="${ASB_ODM_MAN:-$STATE/odm_bind_manifest.txt}"
MI="${ASB_ODM_MOUNTINFO:-/proc/1/mountinfo}"
LOG="${ASB_ODM_LOG:-$STATE/vendor_mounts.log}"
LIVE="${ASB_ODM_LIVE_PREFIX:-}"
DAC="$ROOT/dac"

[ -r "$MODDIR/runtime/asb_tweaks.sh" ] || { echo "asb_tweaks.sh missing - reinstall the module"; exit 1; }
. "$MODDIR/runtime/asb_tweaks.sh"

_log() { echo "ts=$(date +%s) $*" >> "$LOG" 2>/dev/null; }

# Live mixer files that carry the headphone controls the mode changes. ftm_* is the factory
# test set, never the playback one.
_targets() {
  for _g in "$LIVE"/vendor/etc/audio/mixer_paths*.xml "$LIVE"/vendor/etc/audio/*/mixer_paths*.xml \
            "$LIVE"/vendor/etc/mixer_paths*.xml "$LIVE"/odm/etc/audio/mixer_paths*.xml \
            "$LIVE"/odm/etc/audio/*/mixer_paths*.xml "$LIVE"/odm/etc/mixer_paths*.xml; do
    [ -f "$_g" ] || continue
    case "${_g##*/}" in ftm_*) continue ;; esac
    grep -qE 'name="(RX HPH Mode|HPH[LR] Compander)"' "$_g" 2>/dev/null || continue
    printf '%s\n' "${_g#$LIVE}"
  done | head -n 12
}

# 0 when a bind of an ASB payload sits on $1 in init's namespace.
_bound_by_asb() {
  _r="$(readlink -f "$LIVE$1" 2>/dev/null)"; _r="${_r#$LIVE}"
  awk -v t="$1" -v r="${_r:-$1}" '($5 == t || $5 == r) && index($4, "odm_patched") { f = 1 } END { exit !f }' \
    "$MI" 2>/dev/null
}

# Manifest without this script's lines; another writer's line for $1 -> 0.
_owned_by_other() {
  grep -s "^$1|" "$MAN" | grep -qv "|$DAC/"
}

# A NoMount rule over a payload about to be deleted makes the live path read as missing, and the
# build below starts from that path: the rule goes with its line.
_drop_rules() {
  [ "${ASB_ODM_NM:-1}" != 0 ] && grep -qs "|$DAC/" "$MAN" || return 0
  for _nc in "${ASB_NM:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/nm" "${ASB_ADB_DIR:-/data/adb}/ap/bin/nm"; do
    [ -n "$_nc" ] && [ -x "$_nc" ] && "$_nc" version >/dev/null 2>&1 || continue
    grep "|$DAC/" "$MAN" | while IFS='|' read -r _nt _np; do
      "$_nc" rule del --uid-range 0-9999 "$_nt" </dev/null >/dev/null 2>&1
    done
    return 0
  done
  return 0
}

_drop_lines() {
  [ -f "$MAN" ] || return 0
  _drop_rules
  _k="$MAN.dac.$$"
  grep -v "|$DAC/" "$MAN" > "$_k" 2>/dev/null
  if [ -s "$_k" ]; then cat "$_k" > "$MAN"; else rm -f "$MAN"; fi
  rm -f "$_k"
}

do_build() {
  _mode="$(asb_tw_dac_mode "$CONF")"
  # A tripped audio crash fuse took these lines out; they stay out until the user turns the
  # mode off and on again (which clears the flag below).
  if [ "$_mode" = 0 ]; then
    rm -f "$STATE/dac_mixer_blocked" 2>/dev/null
  elif [ -f "$STATE/dac_mixer_blocked" ]; then
    _drop_lines; find "$DAC" -type f ! -name '*.stock' -delete 2>/dev/null
    echo "audio_dac_hifi=$_mode - held: the audio crash fuse took the mixer out (set off, then on, to try again)"
    _log "action=dac_mixer result=blocked mode=$_mode"
    return 0
  fi
  [ -f "$STATE/vendor_overlay_blocked" ] && { echo "binds are blocked by the boot fuse - nothing built"; return 0; }
  if ! asb_tw_feature_on AUDIO; then _mode=0; fi
  _drop_lines
  find "$DAC" -type f ! -name '*.stock' -delete 2>/dev/null
  if [ "$_mode" = 0 ]; then
    echo "audio_dac_hifi=0 - mixer left stock"
    _log "action=dac_mixer result=stock"
    return 0
  fi
  _n=0; _skip=0
  for _dt in $(_targets); do
    if _owned_by_other "$_dt"; then _skip=$((_skip + 1)); _log "action=dac_mixer target=$_dt result=owned_by_installer"; continue; fi
    # _dt, not _t: asb_tw_sedi (asb_tweaks.sh) uses _t for its temp file.
    _p="$DAC$_dt"
    mkdir -p "${_p%/*}" 2>/dev/null || continue
    if ! _bound_by_asb "$_dt"; then
      cp -f "$LIVE$_dt" "$_p.stock.tmp" 2>/dev/null && mv -f "$_p.stock.tmp" "$_p.stock" 2>/dev/null \
        || { rm -f "$_p.stock.tmp"; continue; }
    fi
    [ -s "$_p.stock" ] || continue
    cp -f "$_p.stock" "$_p" 2>/dev/null || continue
    chmod 0644 "$_p" 2>/dev/null
    asb_tw_aggr_audio "$_p" "$_mode"
    # Nothing to change on this file (no compander on, no class to lift): no bind.
    if cmp -s "$_p" "$_p.stock" 2>/dev/null || ! grep -q '<' "$_p" 2>/dev/null; then
      rm -f "$_p"; continue
    fi
    _ctx="$(ls -Zd "$LIVE$_dt" 2>/dev/null | awk '{print $1}')"
    case "$_ctx" in u:object_r:*) chcon "$_ctx" "$_p" 2>/dev/null || true ;; esac
    echo "$_dt|$_p" >> "$MAN"
    _n=$((_n + 1))
  done
  _log "action=dac_mixer result=built mode=$_mode files=$_n skipped=$_skip"
  if [ "$_n" -gt 0 ]; then
    echo "audio_dac_hifi=$_mode - $_n mixer file(s) prepared; reboot to apply"
  elif [ "$_skip" -gt 0 ]; then
    echo "audio_dac_hifi=$_mode - the mixer is the installer's: reinstall the module to apply"
  else
    echo "audio_dac_hifi=$_mode - no mixer file with headphone controls on this device"
  fi
}

do_status() {
  _mode="$(asb_tw_dac_mode "$CONF")"
  echo "mode=$_mode blocked=$([ -f "$STATE/dac_mixer_blocked" ] && echo 1 || echo 0)"
  grep -s "|$DAC/" "$MAN" | while IFS='|' read -r _t _p; do
    if [ ! -f "$_p" ]; then _s=payload_missing
    elif cmp -s "$_p" "$LIVE$_t" 2>/dev/null; then _s=live
    else _s=after_reboot
    fi
    _hm="$(grep -o 'name="RX HPH Mode" value="[A-Z_]*"' "$LIVE$_t" 2>/dev/null | sed 's/.*value="//; s/"//' | sort -u | tr '\n' ' ')"
    echo "$_t state=$_s live_hph=${_hm% }"
  done
}

case "${1:-build}" in
  build)  do_build ;;
  status) do_status ;;
  *) echo "usage: $0 build | status" >&2; exit 2 ;;
esac
