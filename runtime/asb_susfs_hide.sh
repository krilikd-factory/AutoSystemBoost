#!/system/bin/sh
# Hide ASB's own bind mounts from non-su processes via SUSFS.
#
# ASB stages patched OEM payloads under /data/adb/asb/* and binds them over their live paths
# in init's mount namespace (asb_odm_rebind.sh, asb_ltpo_apply.sh, asb_mmfeed_apply.sh). Those
# binds are NOT under /data/adb/modules, so KernelSU's module auto-umount never covers them,
# and SUSFS's "hide suspicious mounts for non-su" only hides mounts it was told about - so
# every untrusted app can read them in /proc/self/mountinfo. A mount scanner (a root/injection
# detector) then lists them as anomalies, although the files they serve are ordinary OEM config
# (gps.conf, audio/camera tuning, the LTPO VRR config).
#
# This pass runs once after the binds are applied: it reads the live mountinfo, finds every
# mountpoint whose source lives under ASB's own staging dir, and registers each with SUSFS
# add_sus_mount so non-su processes stop seeing the line. It changes nothing for root/system -
# the bind stays live in init's namespace, so the tuning keeps working; it only removes the
# entry from an app's mount view. Idempotent, and a no-op where SUSFS or its CLI is absent.
#
# This is the boot-time BACKSTOP only. add_sus_mount flags one specific struct mount, so a
# mount replaced after this pass runs (the backgrounded effect/camera re-applies, a runtime
# audio/DAC/LTPO toggle) is a fresh, unflagged struct this pass never sees. Each bind owner
# therefore registers its own mount at bind time (asb_odm_rebind.sh, asb_ltpo_apply.sh,
# asb_mmfeed_apply.sh _sus_hide); this pass just catches anything bound before it ran.
#
# Env overrides (tests): ASB_SUSFS_MOUNTINFO, ASB_SUSFS_LOG, ASB_ADB_DIR, ASB_KSU_SUSFS
# (SUSFS presence is the CLI itself; there is no /sys/kernel/susfs gate any more).

MI="${ASB_SUSFS_MOUNTINFO:-/proc/1/mountinfo}"
LOG="${ASB_SUSFS_LOG:-/data/adb/asb/vendor_mounts.log}"
ADB="${ASB_ADB_DIR:-/data/adb}"

_log() { echo "ts=$(date +%s) $*" >> "$LOG" 2>/dev/null; }

# Locate the SUSFS CLI the same way action.sh's stack report does.
SUSFS="${ASB_KSU_SUSFS:-}"
if [ -z "$SUSFS" ]; then
  for _c in "$ADB/ksu/bin/ksu_susfs" ksu_susfs; do
    if command -v "$_c" >/dev/null 2>&1; then SUSFS="$_c"; break; fi
  done
fi
[ -n "$SUSFS" ] || { _log "action=susfs_hide result=no_cli"; exit 0; }
# SUSFS presence is the CLI itself (installed only on a SUSFS setup). The old /sys/kernel/susfs
# gate silently exited here on newer SUSFS kernels (NoMount v2.4.0, OnePlus 15) that expose no
# such node while the CLI and its ioctls work. A call on a non-SUSFS kernel just fails and is
# logged as failed, so resolving the CLI is a safe gate.
[ -r "$MI" ] || { _log "action=susfs_hide result=no_mountinfo"; exit 0; }
# SUSFS 2.x CLIs (v2.4.0) have no per-mount add_sus_mount, only the global
# hide_sus_mnts_for_non_su_procs, which belongs to the user's SUSFS manager, not to ASB.
"$SUSFS" 2>&1 | grep -q '^    add_sus_mount' || { _log "action=susfs_hide result=no_add_sus_mount"; exit 0; }

# Field 4 is the mount's root inside its filesystem; ASB's payloads live under /data/adb/asb,
# shown as /adb/asb on the data fs. Field 5 is the live mountpoint to hide.
awk '!/^[[:space:]]*#/ && $4 ~ /\/adb\/asb\// {print $5}' "$MI" 2>/dev/null | sort -u | while IFS= read -r _t; do
  [ -n "$_t" ] || continue
  if "$SUSFS" add_sus_mount "$_t" >/dev/null 2>&1; then
    _log "action=susfs_hide target=$_t result=hidden"
  else
    _log "action=susfs_hide target=$_t result=failed"
  fi
done

_log "action=susfs_hide result=done"
exit 0
