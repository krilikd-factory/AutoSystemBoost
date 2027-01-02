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

# The injected DSP library, where NoMount serves it. SUSFS cannot drop a NoMount entry from a
# folder listing (it looks the entry up on the vendor file system, the library is on /data), so an
# app saw the name and got ENOENT for it (field report 30.12.2026). A rule for uids below 10000
# takes the name out for apps altogether; audioserver and the HAL still load the library.
_scoped=" "
if [ "${ASB_SUSFS_PATH:-1}" != 0 ]; then
  for _nc in "${ASB_NM:-}" "$ADB/ksu/bin/nm" "$ADB/ap/bin/nm"; do
    [ -n "$_nc" ] && [ -x "$_nc" ] || continue
    _rules="$("$_nc" rule list --json 2>/dev/null)" || continue
    for _lb in lib64 lib; do
      _lp="/vendor/$_lb/soundfx/libz_asbdsp.so"
      _src="${MODDIR:-$ADB/modules/AutoSystemBoost}"
      for _lr in "$_src/system/vendor/$_lb/soundfx/libz_asbdsp.so" "$_src/vendor/$_lb/soundfx/libz_asbdsp.so"; do
        [ -f "$_lr" ] && break
        _lr=""
      done
      case "$_rules" in *"\"$_lp\""*) ;; *) continue ;; esac
      [ -n "$_lr" ] || continue
      if "$_nc" rule add --uid-range 0-9999 "$_lp" "$_lr" >/dev/null 2>&1 \
         && "$_nc" rule del "$_lp" >/dev/null 2>&1; then
        _scoped="$_scoped$_lp "
        _log "action=nomount_scope target=$_lp result=system_only"
      else
        _log "action=nomount_scope target=$_lp result=failed"
      fi
    done
    # gps.conf, the module's tuned copy: the rule for every uid showed apps a synthetic inode and
    # the name out of order in /odm/etc. The GNSS HAL and system_server are below 10000. The
    # experiment's bind on top goes first when the copy carries the same XTRA value; if the copy
    # is not in front afterwards, the rule for every uid comes back.
    _gx() { sed -n 's/^[[:space:]]*XTRA_CA_PATH[[:space:]]*=[[:space:]]*//p' "$1" 2>/dev/null | head -n 1; }
    for _gp in ${ASB_SUSFS_GPS:-/vendor/etc/gps.conf /odm/etc/gps.conf /vendor/odm/etc/gps.conf}; do
      _gs="${MODDIR:-$ADB/modules/AutoSystemBoost}/system$_gp"
      [ -f "$_gs" ] || continue
      case "$_rules" in *"\"$_gp\""*) ;; *) continue ;; esac
      awk -v t="$_gp" '$5 == t && $4 ~ /\/adb\/asb\/gnss_xtra\// { f = 1 } END { exit !f }' "$MI" 2>/dev/null \
        && [ "$(_gx "$_gs")" = "$(_gx "$_gp")" ] && nsenter -t 1 -m -- umount "$_gp" 2>/dev/null
      if ! "$_nc" rule add --uid-range 0-9999 "$_gp" "$_gs" >/dev/null 2>&1; then
        _log "action=nomount_scope target=$_gp result=failed"
      elif ! "$_nc" rule del "$_gp" >/dev/null 2>&1; then
        # Both rules stay: taking the new one back could leave the GNSS HAL with neither.
        _log "action=nomount_scope target=$_gp result=failed"
      elif cmp -s "$_gs" "$_gp" 2>/dev/null; then
        _log "action=nomount_scope target=$_gp result=system_only"
      else
        "$_nc" rule del --uid-range 0-9999 "$_gp" >/dev/null 2>&1
        "$_nc" rule add "$_gp" "$_gs" >/dev/null 2>&1
        _log "action=nomount_scope target=$_gp result=rolled_back"
      fi
    done
    break
  done
fi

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
# One probe of the CLI's usage text, shared by the path- and mount-hiders below.
_subs=" $("$SUSFS" 2>&1 | sed -n 's/^    \([a-z_]*\).*/\1/p' | tr '\n' ' ') "

# ASB's own injected shared libs (libz_asbdsp.so) reach /vendor via KernelSU magic-mount, not an
# ASB bind, so the mount pass below never sees them. A new name appended to an EROFS soundfx
# directory comes back LAST from getdents instead of the partition's native lexical order, and the
# library is visible to any app listing the dir - a readdir/order detector flags both. These are
# ASB's OWN files (never an OEM file), so SUSFS may hide them from untrusted apps (uid>=10000) with
# no OEM file touched: the appended entry drops out of an app's getdents (native order restored)
# and the lib reads ENOENT, while audioserver (uid 1041) still loads the DSP. add_sus_path_loop
# re-applies per zygote spawn where the CLI offers it; add_sus_path is the fallback. No-op without
# the verb; idempotent; gated by ASB_SUSFS_PATH=0.
if [ "${ASB_SUSFS_PATH:-1}" != 0 ]; then
  _pv=""
  case "$_subs" in
    *" add_sus_path_loop "*) _pv=add_sus_path_loop ;;
    *" add_sus_path "*)      _pv=add_sus_path ;;
  esac
  if [ -n "$_pv" ]; then
    for _lp in /vendor/lib64/soundfx/libz_asbdsp.so /vendor/lib/soundfx/libz_asbdsp.so; do
      case "$_scoped" in *" $_lp "*) continue ;; esac
      if "$SUSFS" "$_pv" "$_lp" >/dev/null 2>&1; then
        _log "action=susfs_hide_path target=$_lp verb=$_pv result=hidden"
      else
        _log "action=susfs_hide_path target=$_lp verb=$_pv result=failed"
      fi
    done
  else
    _log "action=susfs_hide_path result=no_add_sus_path"
  fi
fi

# SUSFS 2.x CLIs (v2.4.0) have no per-mount add_sus_mount, only the global
# hide_sus_mnts_for_non_su_procs, which belongs to the user's SUSFS manager, not to ASB.
case "$_subs" in
  *" add_sus_mount "*)
    # Field 4 is the mount's root inside its filesystem; ASB's payloads live under /data/adb/asb,
    # shown as /adb/asb on the data fs. Field 5 is the live mountpoint to hide.
    awk '!/^[[:space:]]*#/ && $4 ~ /\/adb\/asb\// {print $5}' "$MI" 2>/dev/null | sort -u | while IFS= read -r _t; do
      [ -n "$_t" ] || continue
      if "$SUSFS" add_sus_mount "$_t" >/dev/null 2>&1; then
        _log "action=susfs_hide target=$_t result=hidden"
      else
        _log "action=susfs_hide target=$_t result=failed"
      fi
    done ;;
  *) _log "action=susfs_hide result=no_add_sus_mount" ;;
esac

_log "action=susfs_hide result=done"
exit 0
