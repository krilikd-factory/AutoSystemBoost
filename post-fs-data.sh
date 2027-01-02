#!/system/bin/sh
MODID="AutoSystemBoost"
MODDIR="${0%/*}"
[ -z "$MODDIR" ] || [ "$MODDIR" = "$0" ] && MODDIR="/data/adb/modules/$MODID"
# Stage the attacher daemon into our OWN data dir and make it executable there. Setting the
# exec bit inside the module dir does not stick: the root manager re-applies its permissions
# to module files after installation, so the binary stays 0644 and cannot be exec'd
# (observed on device: "can't execute: Permission denied", no daemon, no log).
# /data/adb/asb is ours, so the mode set here survives.
if [ -f "$MODDIR/bin/asb_dsp_attach" ]; then
  mkdir -p /data/adb/asb 2>/dev/null
  cp -f "$MODDIR/bin/asb_dsp_attach" /data/adb/asb/asb_dsp_attach 2>/dev/null
  chmod 0755 /data/adb/asb/asb_dsp_attach 2>/dev/null
fi

chmod 0755 "$MODDIR/system/bin/asb" 2>/dev/null
# First boot after an update: settings chosen while it waited for this reboot. Before anything
# here reads the config - the binds and the audio switches below take their values from it.
if [ -f /data/adb/asb/update_base.conf ] && [ -f "$MODDIR/runtime/asb_update_apply.sh" ]; then
  sh "$MODDIR/runtime/asb_update_apply.sh" boot-carry >/dev/null 2>&1 || true
fi
mkdir -p /dev/.asb_profile_state 2>/dev/null
cp -f "$MODDIR/config/governor.conf" /dev/.asb_profile_state/governor.boot.conf 2>/dev/null || true

mkdir -p /data/adb/asb 2>/dev/null
# Debug builds record only lifecycle markers; this must remain a no-op in release builds.
[ -f "$MODDIR/runtime/asb_boot_timeline.sh" ] && \
  ASB_BOOT_TIMELINE_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_boot_timeline.sh" begin postfs_begin >/dev/null 2>&1 || true

# Camera/media overlay is shipped to system/vendor/odm ONLY (see install.sh),

# Clean up a phantom /data/adb/magisk/busybox symlink that earlier builds
if [ ! -x /data/adb/magisk/magisk ] && [ ! -x /data/adb/magisk/magisk64 ]; then
  if [ -L /data/adb/magisk/busybox ] && [ ! -e /data/adb/magisk/busybox ]; then
    rm -f /data/adb/magisk/busybox 2>/dev/null
    rmdir /data/adb/magisk 2>/dev/null
  fi
fi
for _legacy_pair in \
    "asb_vendor_boot_counter:vendor_boot_counter" \
    "asb_vendor_mounts.log:vendor_mounts.log" \
    "asb_vendor_overlay_active:vendor_overlay_active"; do
  _old="${_legacy_pair%:*}"
  _new="${_legacy_pair#*:}"
  if [ -e "/data/adb/$_old" ] && [ ! -e "/data/adb/asb/$_new" ]; then
    mv "/data/adb/$_old" "/data/adb/asb/$_new" 2>/dev/null || true
  elif [ -e "/data/adb/$_old" ]; then
    rm -f "/data/adb/$_old" 2>/dev/null || true
  fi
done

[ -r "$MODDIR/runtime/asb_baseline.sh" ] && . "$MODDIR/runtime/asb_baseline.sh"
[ -r "$MODDIR/runtime/asb_device_tier.sh" ] && . "$MODDIR/runtime/asb_device_tier.sh"
# Produce an explicit per-fingerprint device-pack state before any gated domain
# is evaluated. This never authorizes broad vendor properties by model alone.
[ -r "$MODDIR/runtime/asb_device_pack_manifest.sh" ] && \
  sh "$MODDIR/runtime/asb_device_pack_manifest.sh" >/dev/null 2>&1 || true
# Hardware inventory is read-only and runs once per boot. The native governor
# and diagnostics use this manifest to avoid treating absent vendor nodes as a
# policy failure or retrying unsupported features every tick.
[ -r "$MODDIR/runtime/asb_capabilities.sh" ] && \
  sh "$MODDIR/runtime/asb_capabilities.sh" probe >/data/adb/asb/capabilities.last 2>&1 || true
[ -f "$MODDIR/runtime/asb_boot_timeline.sh" ] && \
  ASB_BOOT_TIMELINE_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_boot_timeline.sh" mark postfs_capabilities_done >/dev/null 2>&1 || true
command -v asb_persist_safe >/dev/null 2>&1 || asb_persist_safe() { setprop "$1" "$2" 2>/dev/null || true; }

# Early boot has no safe fallback for optional writers: a missing/corrupt feature file must
# leave all optional domains untouched.  This local copy avoids sourcing asb_utils.sh here,
# because that helper owns normal-service governor lifecycle.
asb_feature_enabled() {
  _key="$1"
  [ -n "$_key" ] || return 1
  [ -r "$MODDIR/features.conf" ] || return 1
  _line="$(grep -E "^[[:space:]]*${_key}=" "$MODDIR/features.conf" 2>/dev/null | tail -n 1)"
  [ -n "$_line" ] || return 1
  _value="${_line#*=}"
  _value="${_value%%#*}"
  _value="$(printf '%s' "$_value" | tr -d '[:space:]\r')"
  [ "$_value" = "1" ]
}
asb_bt_policy_enabled() {
  asb_feature_enabled BT && [ -f /data/adb/asb/enable_bt_policy ]
}
# Boot fuse: counts the boots that never finish while ASB puts something in front of the system,
# and takes all of it out after a few in a row. It runs before the first bind, so the boot that
# trips it already starts without them, and it does not depend on VENDOR_OVERLAY: the refresh
# table, the feedback list and the generated files (the DSP library among them) are mounted
# with that feature off as well. Nothing in place - nothing counted. service.sh sets the count
# back to zero on every finished boot.
#
# The /odm binds are not a reason to count: service.sh makes them after boot_completed.
_asb_fuse_cfg() {
  [ "$(grep "^$1=" "$MODDIR/config/governor.conf" 2>/dev/null | tail -n 1 | cut -d= -f2 | tr -d ' \r')" = "1" ]
}
_fuse_on=""; _fuse_tripped=0
[ -s /data/adb/asb/ltpo_bind_manifest.txt ] && _asb_fuse_cfg ltpo_force && _fuse_on="$_fuse_on,ltpo"
[ -s /data/adb/asb/mmfeed_bind_manifest.txt ] && _asb_fuse_cfg mmfeed_off && _fuse_on="$_fuse_on,mmfeed"
[ ! -f "$MODDIR/skip_mount" ] && grep -q '^[^#]' "$MODDIR/generated_overlay_manifest.txt" 2>/dev/null \
  && _fuse_on="$_fuse_on,overlay"
_fuse_on="${_fuse_on#,}"
_mounts_log="/data/adb/asb/vendor_mounts.log"
_bootctr="/data/adb/asb/vendor_boot_counter"
_cur_ctr=$(cat "$_bootctr" 2>/dev/null || echo 0)
case "$_cur_ctr" in ''|*[!0-9]*) _cur_ctr=0 ;; esac
# How many bad boots before everything is taken out.
#
# One unfinished boot is not evidence: a battery that ran out or a forced power-off looks the
# same from here, and a false trip costs the user the DSP, the camera files and the refresh
# table until the next install. So two in a row on the generic path, where the overlay is not
# validated for the model, and three on reference devices, where a failed boot is more likely to
# be something else entirely.
_fuse_max=3
[ "$(cat "$MODDIR/overlay_device_class" 2>/dev/null)" = "generic" ] && _fuse_max=2
# The clock is not set this early; a time before 2020 is written as unknown, as in the bind logs.
_fuse_ts="$(date +%s 2>/dev/null)"
case "$_fuse_ts" in ''|*[!0-9]*) _fuse_ts=0 ;; esac
[ "$_fuse_ts" -ge 1577836800 ] || _fuse_ts="0 up=$(cut -d. -f1 /proc/uptime 2>/dev/null)"
if [ -n "$_fuse_on" ] && [ "$_cur_ctr" -ge "$_fuse_max" ]; then
  echo "ts=$_fuse_ts action=skip reason=bootloop_protection counter=$_cur_ctr fuse_max=$_fuse_max active=$_fuse_on" >> "$_mounts_log"
  # The block goes first: a power-off in the middle of the removal must not leave the binds free.
  echo "boot_fuse counter=$_cur_ctr fuse_max=$_fuse_max active=$_fuse_on" > /data/adb/asb/vendor_overlay_blocked 2>/dev/null
  _fuse_tripped=1
  rm -f /data/adb/asb/vendor_overlay_active 2>/dev/null
  rm -f "$MODDIR"/system/vendor/etc/perf/* 2>/dev/null
  # The unified device-native pipeline clones THIS device's own audio, camera,
  # media, GPS and perf into the module. If the device keeps failing to boot,
  # tear the whole generated overlay back out so it returns fully stock for all
  # of these (everything re-clones on the next clean reinstall). Audio is
  # included because a malformed mixer/effects file is a plausible boot blocker.
  # We remove by category AND replay the manifest, so anything generated is
  # covered even if the category list ever drifts.
  rm -rf "$MODDIR/system/vendor/etc/audio" \
         "$MODDIR/system/vendor/odm/etc/audio" \
         "$MODDIR/system/odm/etc/audio" 2>/dev/null
  # The DSP effect too, not just the config files it reads.
  #
  # The effect attaches to AUDIO_SESSION_OUTPUT_MIX - every stream on the device passes
  # through it. If it deadlocks, audioserver blocks and the UI goes with it: a OnePlus 12
  # user reported a hard freeze on opening MX Player Pro, which is exactly the shape of
  # an audio-path stall rather than a crash.
  #
  # Tearing out the mixer XML while leaving the effect library in place would have left
  # the actual suspect running. Cleared here so a phone that keeps failing to boot
  # comes back with the audio path fully stock.
  rm -f "$MODDIR"/system/lib64/soundfx/lib*asbdsp*.so \
        "$MODDIR"/system/lib/soundfx/lib*asbdsp*.so \
        "$MODDIR"/system/vendor/lib64/soundfx/lib*asbdsp*.so \
        "$MODDIR"/system/vendor/lib/soundfx/lib*asbdsp*.so 2>/dev/null
  resetprop -n persist.asb.dsp.enable 0 >/dev/null 2>&1 \
    || setprop persist.asb.dsp.enable 0 >/dev/null 2>&1
  rm -rf "$MODDIR/system/vendor/odm/etc/camera" \
         "$MODDIR/system/odm/etc/camera" \
         "$MODDIR/system/vendor/etc/camera" 2>/dev/null
  rm -f  "$MODDIR/system/vendor/etc/media_profiles"*.xml \
         "$MODDIR/system/vendor/odm/etc/media_profiles"*.xml \
         "$MODDIR/system/odm/etc/media_profiles"*.xml 2>/dev/null
  rm -f  "$MODDIR/system/vendor/etc/gps.conf" "$MODDIR/system/odm/etc/gps.conf" \
         "$MODDIR/system/vendor/odm/etc/gps.conf" \
         "$MODDIR/system/vendor/etc/izat.conf" "$MODDIR/system/odm/etc/izat.conf" \
         "$MODDIR/system/vendor/odm/etc/izat.conf" 2>/dev/null
  # Manifest replay: delete every file the generator recorded (belt + braces).
  if [ -f "$MODDIR/generated_overlay_manifest.txt" ]; then
    while IFS= read -r _gf; do
      case "$_gf" in '#'*|'') continue ;; esac
      rm -f "$MODDIR/$_gf" 2>/dev/null
    done < "$MODDIR/generated_overlay_manifest.txt"
    mv -f "$MODDIR/generated_overlay_manifest.txt" \
          "$MODDIR/generated_overlay_manifest.reverted.txt" 2>/dev/null
  fi
  echo "ts=$_fuse_ts action=revert_generated_overlay reason=bootloop_protection" >> "$_mounts_log"

  # Disable the /odm runtime binds too, and record why.
  #
  # Two separate mechanisms put files in front of the system here: the magic-mount
  # overlay under $MODDIR/system, torn out above, and the bind mounts listed in
  # odm_bind_manifest.txt whose payload lives in /data/adb/asb/odm_patched. The
  # protection only ever undid the first. A device stopped by a bad BOUND file - a
  # mixer, an effects config, a volume table - kept getting that same file bound on
  # every boot, and the counter just ran on with nothing actually changing.
  #
  # vendor_overlay_blocked is the flag every producer of these files already checks
  # before regenerating, and install.sh even tells the user to delete it to try
  # again; it is written at the top of this branch.
  rm -f /data/adb/asb/odm_bind_manifest.txt 2>/dev/null
  rm -rf /data/adb/asb/odm_patched 2>/dev/null
  # A NoMount rule of the two owners below (bind_scope=1) goes before its payload.
  [ -r "$MODDIR/runtime/asb_bind_stage.sh" ] && ( . "$MODDIR/runtime/asb_bind_stage.sh"
    asb_bind_rule_drop /data/adb/asb ltpo; asb_bind_rule_drop /data/adb/asb mmfeed ) 2>/dev/null
  # The LTPO bind is the same class of file-in-front-of-the-system: if we are here, it
  # goes too, or a bad patched refresh table would keep landing on every boot.
  rm -f /data/adb/asb/ltpo_bind_manifest.txt /data/adb/asb/ltpo_bind.active /data/adb/asb/ltpo_bind.base 2>/dev/null
  rm -rf /data/adb/asb/ltpo_patched 2>/dev/null
  # The multimedia-telemetry bind is the same class: it goes too.
  rm -f /data/adb/asb/mmfeed_bind_manifest.txt /data/adb/asb/mmfeed_bind.active /data/adb/asb/mmfeed_bind.base 2>/dev/null
  rm -rf /data/adb/asb/mmfeed_patched 2>/dev/null
  # And the call-recording binds/staging are the same class again.
  rm -f /data/adb/asb/callrec_line_manifest.txt /data/adb/asb/callrec_line.active 2>/dev/null
  rm -f /data/adb/asb/callrec_prompt.active /data/adb/asb/callrec_apps.active 2>/dev/null
  rm -f /data/adb/asb/callrec_boot_pending 2>/dev/null
  rm -rf /data/adb/asb/callrec_patched 2>/dev/null
  echo "ts=$_fuse_ts action=block_odm_binds reason=bootloop_protection" >> "$_mounts_log"
elif [ -n "$_fuse_on" ]; then
  _cur_ctr=$((_cur_ctr + 1))
  echo "$_cur_ctr" > "$_bootctr"
  echo "ts=$_fuse_ts action=boot counter=$_cur_ctr fuse_max=$_fuse_max active=$_fuse_on" >> "$_mounts_log"
fi
# Dynamic audio/camera overlay edits require the overlay feature and an exact
# fingerprint-validated overlay pack; never mutate generic-device payloads.
if asb_feature_enabled VENDOR_OVERLAY && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows overlay \
   && [ -r "$MODDIR/runtime/asb_tweaks.sh" ]; then
  . "$MODDIR/runtime/asb_tweaks.sh"
  asb_apply_dynamic_tweaks "$MODDIR"
fi
# A generated /odm bind must be structurally safe before later boot consumers can mount it.
# The guard writes vendor_overlay_blocked on failure, which every overlay producer already honors.
if [ -r "$MODDIR/runtime/asb_overlay_guard.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_overlay_guard.sh" >/dev/null 2>&1 || true
fi
# Process numbers of the last boot: none of them runs now, and the same numbers are about to be
# given to other processes.
rm -f /data/adb/asb/lte_light.pid /data/adb/asb/lte_screenoff.pid /data/adb/asb/ltpo_video.pid \
      /data/adb/asb/ltpo_video.guard /data/adb/asb/ltpo_touch.pid /data/adb/asb/wifi_fallback.pid 2>/dev/null
rm -rf /data/adb/asb/wifi_fallback.watch.lock 2>/dev/null
# The kernel starts every boot with the device's own MTU probing value, and the card records it
# again before its first write. A record kept across boots may come from a build whose profiles
# wrote the same switch: the profile's value, given back as the device's.
rm -f /data/adb/asb/net_mtu_probing.prev 2>/dev/null
rm -f /data/adb/asb/ltpo_video.lock/pid 2>/dev/null
rmdir /data/adb/asb/ltpo_video.lock 2>/dev/null
rm -rf /data/adb/asb/heytap_art_compile.lock 2>/dev/null
rm -rf /data/adb/asb/battery_fix.lock 2>/dev/null
rmdir /data/adb/asb/junk_cleanup/run.lock /data/adb/asb/soter_fix/run.lock /data/adb/asb/maintenance.lock /data/adb/asb/tweak_probe.tsv.lock /data/adb/asb/night_charge.lock 2>/dev/null
# These name their owner by pid, and a pid of the boot before can belong to anyone now: the lock
# would look held. A held config lock refuses every settings change, the others stop the app
# evidence and the night compile. No ASB writer is alive this early.
rm -f /data/adb/asb/config.lock/pid /data/adb/asb/config.lock/pid_start /data/adb/asb/config.lock/started /data/adb/asb/smart7/refresh.lock/pid /data/adb/asb/lsp_lite/refresh.lock/pid /data/adb/asb/zygisk_aot.lock/pid 2>/dev/null
rmdir /data/adb/asb/config.lock /data/adb/asb/smart7/refresh.lock /data/adb/asb/lsp_lite/refresh.lock /data/adb/asb/zygisk_aot.lock 2>/dev/null
rm -f /data/adb/asb/battery_fix.pkgs.* /data/adb/asb/battery_fix.compile.tmp.* \
      /data/adb/asb/battery_fix.stop 2>/dev/null
[ -f /data/adb/asb/battery_fix.pending ] && [ -f "$MODDIR/runtime/asb_battery_fix.sh" ] && \
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_battery_fix.sh" boot >/dev/null 2>&1 || true
if [ -f "$MODDIR/runtime/asb_zygisk_park.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_park.sh" boot >/dev/null 2>&1 || true
fi
if [ -f "$MODDIR/runtime/asb_zygisk.sh" ]; then
  ASB_ZYGISK_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk.sh" sync >/dev/null 2>&1 || true
fi
# Force-LTPO bind: the script itself gates on the ltpo_force toggle (default off) and on
# the bootloop fuse, and re-validates its manifest fail-closed before mounting anything.
if [ -r "$MODDIR/runtime/asb_ltpo_apply.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ltpo_apply.sh" apply early >/dev/null 2>&1 || true
fi
# Multimedia-telemetry bind: same gating contract as LTPO (mmfeed_off toggle, bootloop
# fuse, fail-closed manifest re-validation before anything is mounted).
if [ -r "$MODDIR/runtime/asb_mmfeed_apply.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_mmfeed_apply.sh" apply early >/dev/null 2>&1 || true
fi
# ASB:LOG:BEGIN
if asb_feature_enabled LOG && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows properties; then
asb_persist_safe persist.vendor.radio.adb_log_on 0
asb_persist_safe persist.vendor.radio.log_loc 0
asb_persist_safe persist.radio.low_priority_static_log 0
asb_persist_safe persist.vendor.ims.disableADBLogs 1
asb_persist_safe persist.vendor.ims.disableDebugDataPathLogs 1
asb_persist_safe persist.vendor.ims.disableDebugLogs 1
asb_persist_safe persist.vendor.ims.disableIMSLogs 1
asb_persist_safe persist.vendor.ims.disableQXDMLogs 1
asb_persist_safe persist.vendor.ims.dumpWiFiLogs 0
asb_persist_safe persist.vendor.ims.vt.enableadb 0
asb_persist_safe persist.vendor.logkit.ctrl 0
asb_persist_safe persist.vendor.logkit.logcat 0
asb_persist_safe persist.vendor.qcomlog.enable 0
asb_persist_safe persist.vendor.sys.log.collector 0
# Keep Perfetto available. Suppressing diagnostics makes it impossible to prove
# an energy/thermal benefit or investigate a device-specific regression.
asb_persist_safe persist.vendor.qti.telemetry.disable 1
fi
# ASB:LOG:END
if command -v resetprop >/dev/null 2>&1; then
  # ASB:LOG:BEGIN
  if asb_feature_enabled LOG && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows properties; then
  # tombstoned.max_tombstone_count is left at the platform default. Setting it to 0 threw
  # away every native crash record - the one thing that explains a hang or a dead service
  # after the reboot that cleared it - and saved nothing: tombstoned only writes when a
  # process actually crashes.
  resetprop -n ro.lmk.log_stats false >/dev/null 2>&1 || true
  resetprop -n ro.lmk.debug false >/dev/null 2>&1 || true
  fi
  # ASB:LOG:END
  # ASB:BT:BEGIN
  if asb_bt_policy_enabled && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows audio; then
  resetprop --delete media.resolution.limit.16bit >/dev/null 2>&1 || true
  resetprop --delete media.resolution.limit.24bit >/dev/null 2>&1 || true
  resetprop --delete media.resolution.limit.32bit >/dev/null 2>&1 || true
  resetprop --delete media.resolution.limit.64bit >/dev/null 2>&1 || true
  # persist.bluetooth.a2dp_offload.disabled is the bt_a2dp_offload policy's alone (test49).
  fi
  # ASB:BT:END
# bt_a2dp_offload=off has to be in place before the Bluetooth stack and audioserver start: audio
# policy picks the offload or the software A2DP configuration once, at its start. Set later (the
# post-boot restore), Off never took effect.
if asb_feature_enabled AUDIO && [ -f /data/adb/asb/audio_user_policy_enabled ]; then
  case "$(grep -E '^[[:space:]]*bt_a2dp_offload=' "$MODDIR/config/governor.conf" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]')" in
    off|0|false)
      resetprop -n persist.bluetooth.a2dp_offload.disabled true >/dev/null 2>&1 || true
      resetprop -n persist.vendor.bluetooth.a2dp_offload.disabled true >/dev/null 2>&1 || true ;;
  esac
fi
  # ASB:NET:BEGIN
  if asb_feature_enabled NET && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows network; then
  resetprop --delete ro.ril.gprs.mtu >/dev/null 2>&1 || true
  resetprop --delete persist.data.mtu.pref >/dev/null 2>&1 || true
  resetprop --delete persist.data.wda.mtu >/dev/null 2>&1 || true
  resetprop --delete persist.vendor.data.mtu >/dev/null 2>&1 || true
  resetprop --delete persist.data.mtu.pref6 >/dev/null 2>&1 || true
  resetprop --delete persist.vendor.data.mtu6 >/dev/null 2>&1 || true
  resetprop --delete persist.data.profile_mtu6 >/dev/null 2>&1 || true
  resetprop --delete persist.data_netmgrd_mtu >/dev/null 2>&1 || true
  fi
  # ASB:NET:END
  # ASB:KERNEL:BEGIN
  if asb_feature_enabled KERNEL && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows system; then
  resetprop --delete persist.sys.power.fuel.gauge >/dev/null 2>&1 || true
  fi
  # ASB:KERNEL:END
fi
# ASB:WIFI:BEGIN
if asb_feature_enabled WIFI && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows properties; then
  asb_persist_safe persist.vendor.wlan.scan_throttle 1
fi
# ASB:WIFI:END
# ASB:BT:BEGIN
if asb_bt_policy_enabled && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows audio; then
  asb_persist_safe persist.vendor.bluetooth.btsnoopenable false
fi
# ASB:BT:END
# ASB:VENDOR_OVERLAY:BEGIN
if [ "$_fuse_tripped" = 0 ] && asb_feature_enabled VENDOR_OVERLAY && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows overlay && { [ -d "$MODDIR/system/vendor/etc/perf" ] || [ -d "$MODDIR/system/vendor/odm/etc/camera" ] || [ -d "$MODDIR/system/odm/etc/camera" ] || [ -d "$MODDIR/system/vendor/etc/audio" ] || [ -f "$MODDIR/generated_overlay_manifest.txt" ]; }; then
  echo 1 > /data/adb/asb/vendor_overlay_active
  if command -v resetprop >/dev/null 2>&1; then
    resetprop -n ro.vendor.perf.qape.boost_duration 3 >/dev/null 2>&1 || true
    resetprop -n ro.vendor.perf.qape.max_boost_count 1 >/dev/null 2>&1 || true
  fi
fi
# ASB:VENDOR_OVERLAY:END

# Make the staged DSP library match dsp_effect_abi, HERE, before the overlay mounts.
#
# post-fs-data runs before the root manager mounts the module, so a swap done at this
# point is live on THIS boot. Doing it later - from service.sh or the WebUI - only takes
# effect on the NEXT one, which fails the one rule that matters: install, reboot once,
# it works.
#
# It is also the only thing that actually enforces the setting. The WebUI hook backgrounds
# the switcher with "&" inside ksu.exec, and that child does not survive the exec call
# returning; media_loudness and disable_blur looked like they worked only because both
# have a boot-time self-heal of their own. dsp_effect_abi had none, so on a OnePlus 15 the
# config read "legacy" while /vendor/lib64/soundfx/libz_asbdsp.so was still the 378760-byte
# AIDL build, and nothing anywhere was going to change that.
# Force the read-only blur keys with resetprop.
#
# system.prop is enough on some devices and not on others: on a OnePlus 13 every ro.*
# key below took effect from system.prop alone, while on a OnePlus 15 the same file left
# them at their original values - supports_background_blur still 1, gaussianlevel still
# 3 - and only the persist.* one applied. Same module, same file, different result,
# which is why "blur does not turn off" was reported from one device and not the other.
#
# resetprop rewrites the property area directly and does not care that a key is ro.*,
# so it works in both cases. post-fs-data runs before the UI stack starts, which is
# early enough for these to be read.
if command -v resetprop >/dev/null 2>&1 && asb_feature_enabled DISPLAY \
   && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows properties \
   && [ -f "$MODDIR/config/governor.conf" ]; then
  _blur_want="$(grep -E '^[[:space:]]*disable_blur=' "$MODDIR/config/governor.conf" 2>/dev/null \
                | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_blur_want" in
    1|on|true|off|light|partial)
      for _bp in "ro.surface_flinger.supports_background_blur 0" \
                 "ro.surface_flinger.media_panel_bg_blur 0" \
                 "vendor.display.supports_background_blur 0" \
                 "ro.oplus.display.disable.volume_blur 1" \
                 "ro.oplus.gaussianlevel 0" \
                 "ro.launcher.blur.appLaunch 0" \
                 "persist.sys.sf.disable_blurs 1" \
                 "persist.sys.oplus.material_blur_switch false"; do
        resetprop -n ${_bp} >/dev/null 2>&1 || true
      done
      ;;
  esac
fi

if command -v resetprop >/dev/null 2>&1 && asb_feature_enabled AUDIO \
   && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows properties \
   && [ "$(grep -E '^[[:space:]]*audio_remove_volume_limit=' "$MODDIR/config/governor.conf" 2>/dev/null \
           | head -1 | sed 's/.*=//' | tr -d ' \r')" = "1" ]; then
  resetprop -n audio.safemedia.bypass true >/dev/null 2>&1 || true
fi

if command -v resetprop >/dev/null 2>&1 && asb_feature_enabled AUDIO \
   && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows properties; then
  _rs_q="$(grep -E '^[[:space:]]*audio_resampler=' "$MODDIR/config/governor.conf" 2>/dev/null \
           | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_rs_q" in
    high) _rs_sb=140; _rs_hl=160; _rs_co=100 ;;
    max)  _rs_sb=179; _rs_hl=320; _rs_co=99 ;;
    *)    _rs_sb="" ;;
  esac
  if [ -n "$_rs_sb" ]; then
    resetprop -n ro.audio.resampler.psd.enable_at_samplerate 44100 >/dev/null 2>&1 || true
    resetprop -n ro.audio.resampler.psd.stopband "$_rs_sb" >/dev/null 2>&1 || true
    resetprop -n ro.audio.resampler.psd.halflength "$_rs_hl" >/dev/null 2>&1 || true
    resetprop -n ro.audio.resampler.psd.cutoff_percent "$_rs_co" >/dev/null 2>&1 || true
  fi
  _mv_st="$(grep -E '^[[:space:]]*media_vol_steps=' "$MODDIR/config/governor.conf" 2>/dev/null \
            | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_mv_st" in
    ''|*[!0-9]*) : ;;
    *) if [ "$_mv_st" -ge 16 ] && [ "$_mv_st" -le 100 ]; then resetprop -n ro.config.media_vol_steps "$_mv_st" >/dev/null 2>&1 || true; fi ;;
  esac
fi

_abi_conf="$MODDIR/config/governor.conf"
if asb_feature_enabled AUDIO \
   && [ -f "$_abi_conf" ] && [ -f "$MODDIR/runtime/asb_dsp_abi_apply.sh" ]; then
  _abi_want="$(grep -E '^[[:space:]]*dsp_effect_abi=' "$_abi_conf" 2>/dev/null \
               | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]')"
  # "auto" is not a no-op: it means "whatever the installer's probe chose", which is
  # recorded in dsp_abi_installed. Skipping it made the switch one-way - trying legacy
  # once and setting the card back to auto left the legacy library staged, so the config
  # said auto while /vendor/lib64/soundfx/libz_asbdsp.so was still the 9488-byte legacy
  # build. On an AIDL-only device that is a silently dead DSP in every mode.
  if [ "$_abi_want" = "auto" ] || [ -z "$_abi_want" ]; then
    _abi_want="$(cat "$MODDIR/dsp_abi_installed" 2>/dev/null)"
  fi
  case "$_abi_want" in
    legacy|aidl|aidl_v[0-9]*)
      _abi_src="$MODDIR/bin/libasbdsp.so"
      case "$_abi_want" in
        legacy)   _abi_src="$MODDIR/bin/libasbdsp_legacy.so" ;;
        aidl_v*)  _abi_src="$MODDIR/bin/libasbdsp_${_abi_want#aidl_}.so" ;;
      esac
      _abi_dst="$MODDIR/system/vendor/lib64/soundfx/libz_asbdsp.so"
      if [ -f "$_abi_src" ] && [ -f "$_abi_dst" ] && ! cmp -s "$_abi_src" "$_abi_dst"; then
        sh "$MODDIR/runtime/asb_dsp_abi_apply.sh" "$_abi_want" >/dev/null 2>&1
      fi
      ;;
  esac
fi

# Plan 4 L3: the GPS XTRA certificate experiment binds its one-line gps.conf copy here, before
# the GNSS HAL starts (only while started from the Infirmary; boot fuse and stale check inside).
if [ -f /data/adb/asb/gnss_xtra/state ] && [ -f "$MODDIR/runtime/asb_gnss_xtra.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_gnss_xtra.sh" boot >/dev/null 2>&1
fi
if [ -f /data/adb/asb/cn_gms/state ] && [ -f "$MODDIR/runtime/asb_cn_gms.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_cn_gms.sh" boot >/dev/null 2>&1
fi

# Plan S1: the boot fuse of the user's own Android tweaks counts boots that did not finish while
# they were written; two in a row and service.sh gives every original value back.
if [ -s /data/adb/asb/own_tweaks/ledger.tsv ] && [ -f "$MODDIR/runtime/asb_own_tweaks.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_own_tweaks.sh" fuse-count >/dev/null 2>&1
fi

if [ -f /data/adb/asb/camera_tools/webcam ] && [ -f "$MODDIR/runtime/asb_camera_tools.sh" ]; then
  sh "$MODDIR/runtime/asb_camera_tools.sh" webcam prop >/dev/null 2>&1
fi

# 14.12 (group): another module's camera files win over ASB's copy (asb_odm_rebind.sh yield).
[ -f "$MODDIR/runtime/asb_odm_rebind.sh" ] && ASB_ODM_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_odm_rebind.sh" yield >/dev/null 2>&1

[ -f "$MODDIR/runtime/asb_boot_timeline.sh" ] && \
  ASB_BOOT_TIMELINE_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_boot_timeline.sh" mark postfs_complete >/dev/null 2>&1 || true
exit 0
