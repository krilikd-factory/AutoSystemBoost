#!/system/bin/sh
# Multimedia-telemetry-off runtime bind owner.
#
# install.sh (asb_prepare_mmfeed_patch) clones THIS device's Multimedia_Feedback_List.xml,
# flips <isOpen>true</isOpen> to false - which closes the OPlus multimedia feedback
# collector (audio/video/display diag events, dumps and uploads) - and registers the
# pair in mmfeed_bind_manifest.txt. This script is the only consumer: it binds the
# patched copy over the stock one when mmfeed_off=1, and removes its own binds when the
# toggle is off, the feature is uninstalled, or the bootloop fuse is set.
#
# The stock file is never modified - a bind mount only shadows it, so stock is always
# one umount (or one reboot) away. Same fail-closed contract as the LTPO bind owner.

MODID="AutoSystemBoost"
MODDIR="${MODDIR:-/data/adb/modules/$MODID}"
for _d in "$MODDIR" "/data/adb/modules/$MODID" "/data/adb/modules_update/$MODID"; do
  [ -f "$_d/module.prop" ] && { MODDIR="$_d"; break; }
done

# Injectable for host-side fixtures, same pattern as the LTPO bind owner.
STATE_DIR="${ASB_MMFEED_STATE_DIR:-/data/adb/asb}"
MAN="$STATE_DIR/mmfeed_bind_manifest.txt"
ACTIVE="$STATE_DIR/mmfeed_bind.active"
BLOCK="$STATE_DIR/vendor_overlay_blocked"
MOUNTS_LOG="$STATE_DIR/vendor_mounts.log"
CONF="$MODDIR/config/governor.conf"

_cfg() {
  [ -f "$CONF" ] || return 0
  _v="$(grep -E "^$1=" "$CONF" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d ' \r')"
  printf '%s' "$_v"
}

# test39: post-fs-data runs before the clock is set - an owner log read ts=1135145 (January 1970).
# A time before 2020 is written as ts=0 (unknown) with the seconds since boot beside it.
_log() {
  mkdir -p "$STATE_DIR" 2>/dev/null
  _lt="$(date +%s 2>/dev/null)"; case "$_lt" in ''|*[!0-9]*) _lt=0 ;; esac
  [ "$_lt" -ge 1577836800 ] || _lt="0 up=$(cut -d. -f1 "${ASB_PROC_UPTIME:-/proc/uptime}" 2>/dev/null)"
  echo "ts=$_lt $*" >> "$MOUNTS_LOG" 2>/dev/null
}

# Where the patched config may be bound. Only the real partition paths are allowed in
# production; ASB_MMFEED_LIVE_ROOT exists for host fixtures, which relocate the live
# tree, and is never set on a device - so on a device this list is the whole story.
_mmfeed_target_allowed() {
  case "$1" in
    /my_product/etc/Multimedia_Feedback_List.xml|/odm/etc/Multimedia_Feedback_List.xml|\
    /vendor/etc/Multimedia_Feedback_List.xml|/system_ext/etc/Multimedia_Feedback_List.xml|\
    /product/etc/Multimedia_Feedback_List.xml) return 0 ;;
  esac
  [ -n "${ASB_MMFEED_LIVE_ROOT:-}" ] || return 1
  case "$1" in
    "${ASB_MMFEED_LIVE_ROOT%/}"/*/etc/Multimedia_Feedback_List.xml|"${ASB_MMFEED_LIVE_ROOT%/}"/etc/Multimedia_Feedback_List.xml) return 0 ;;
  esac
  return 1
}

# Fail-closed manifest validation, mirroring asb_ltpo_apply.sh: a malformed or
# out-of-bounds entry must never become a mount in front of the feedback service.
# The payload is XML, so the sanity check is structural: exactly one isOpen tag and
# the filter-conf root element must survive intact.
_mmfeed_guard() {
  [ -f "$MAN" ] || return 1
  _g_n=0
  while IFS='|' read -r _g_t _g_p _g_x; do
    case "$_g_t$_g_p$_g_x" in ''|'#'*) continue ;; esac
    [ -n "$_g_t" ] && [ -n "$_g_p" ] && [ -z "$_g_x" ] || return 1
    _mmfeed_target_allowed "$_g_t" || return 1
    case "$_g_p" in "$STATE_DIR/mmfeed_patched/"*) ;; *) return 1 ;; esac
    [ -s "$_g_p" ] || return 1
    [ -e "$_g_t" ] || return 1
    [ "$(grep -c '<isOpen>' "$_g_p" 2>/dev/null)" = "1" ] || return 1
    grep -q '<isOpen>false</isOpen>' "$_g_p" 2>/dev/null || return 1
    grep -q '<filter-conf>' "$_g_p" 2>/dev/null || return 1
    grep -q '</filter-conf>' "$_g_p" 2>/dev/null || return 1
    _g_n=$((_g_n + 1))
  done < "$MAN"
  [ "$_g_n" -gt 0 ]
}

# The payload is a copy of one ROM's file: after a system update the old copy must not go in
# front of the new file. The stock one stays for this boot, "restage" makes a new copy after it.
[ -r "$MODDIR/runtime/asb_bind_stage.sh" ] && . "$MODDIR/runtime/asb_bind_stage.sh"
_mmfeed_base() {
  command -v asb_bind_base_ok >/dev/null 2>&1 || return 0
  asb_bind_base_ok "$STATE_DIR" mmfeed && return 0
  rm -f "$ACTIVE" 2>/dev/null
  _log "action=mmfeed_bind result=skipped reason=$asb_bind_why"
  return 1
}
_mmfeed_restage() {
  command -v asb_bind_restage >/dev/null 2>&1 || return 0
  _rs="$(asb_bind_restage "$STATE_DIR" mmfeed)"
  [ -z "$_rs" ] || _log "action=mmfeed_bind $_rs"
}

_is_bound() {
  # A bind-mounted file appears as its own mountpoint; the stock file on the partition
  # does not. This is what "we own a bind here" means. The mounts table is injectable
  # for host fixtures, the same portability pattern as the Wi-Fi fallback's PROC_ROOT.
  grep -q " $1 " "${ASB_MMFEED_PROC_MOUNTS:-/proc/mounts}" 2>/dev/null
}

# SUSFS: hide a freshly-created bind from non-su mountinfo at the moment it is made. The boot
# pass (runtime/asb_susfs_hide.sh) runs once, so a runtime mmfeed re-bind that lands after it
# must register its own mount. No-op without SUSFS/CLI; idempotent; never changes the bind.
#
# One lazy resolver for the ksu_susfs CLI, shared by the mount- and kstat-hiders.
_SUS=""
_sus_cli() {
  [ -n "$_SUS" ] && { [ "$_SUS" = off ] && return 1; return 0; }
  # SUSFS presence is detected by the CLI itself (ksu_susfs is installed only on a SUSFS setup);
  # an older /sys/kernel/susfs gate silently disabled every hider on newer SUSFS kernels (NoMount
  # v2.4.0) that expose no such node while the CLI works. Non-SUSFS kernel: the call no-ops.
  for _sc in "${ASB_KSU_SUSFS:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/ksu_susfs" ksu_susfs; do
    [ -n "$_sc" ] && command -v "$_sc" >/dev/null 2>&1 && { _SUS="$_sc"; return 0; }
  done
  _SUS=off
  return 1
}
_sus_hide() {   # $1 = mountpoint just bound
  [ -n "$1" ] || return 0
  [ "${ASB_MMFEED_SUSFS:-1}" = 0 ] && return 0
  _sus_cli || return 0
  "$_SUS" add_sus_mount "$1" >/dev/null 2>&1 || true
  return 0
}
# st_dev/st_ino spoof: add_sus_mount hides the mountinfo line, but a bind leaves the path's
# stat() reporting the /data (f2fs) device instead of the original partition - a mount scanner
# comparing st_dev with sibling files flags that. Snapshot the original dev+ino before the bind
# (add_sus_kstat) and re-apply it after (update_sus_kstat). No-op without SUSFS/CLI or a kstat
# subcommand; ASB_MMFEED_KSTAT=0 disables; never changes the bind result.
_sus_kstat_pre() {   # $1 = target, before the bind (path still original inode)
  [ -n "$1" ] || return 0
  [ "${ASB_MMFEED_SUSFS:-1}" = 0 ] && return 0
  [ "${ASB_MMFEED_KSTAT:-1}" = 0 ] && return 0
  _sus_cli || return 0
  "$_SUS" add_sus_kstat "$1" >/dev/null 2>&1 || true
  return 0
}
_sus_kstat_post() {   # $1 = target, after a successful bind
  [ -n "$1" ] || return 0
  [ "${ASB_MMFEED_SUSFS:-1}" = 0 ] && return 0
  [ "${ASB_MMFEED_KSTAT:-1}" = 0 ] && return 0
  _sus_cli || return 0
  "$_SUS" update_sus_kstat "$1" >/dev/null 2>&1 || true
  return 0
}

# bind_scope=1 (off by default): after the early bind, a NoMount rule serves the payload to uids
# below 10000 and apps read the genuine file, with its own mount id, birth time and EROFS answer.
# Off by default because a reader of this file with an app uid is not ruled out: it would read the
# stock file. Early passes (post-fs-data) always bind; ASB_MMFEED_NM=0 turns the rule off.
_scope=0
[ "$(_cfg bind_scope)" = 1 ] && [ "${2:-}" != early ] && [ "${ASB_MMFEED_NM:-1}" != 0 ] && _scope=1
SCOPED="$STATE_DIR/mmfeed_bind.scoped"
_NM=""
_nm_cli() {
  [ -n "$_NM" ] && { [ "$_NM" = off ] && return 1; return 0; }
  for _nc in "${ASB_NM:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/nm" "${ASB_ADB_DIR:-/data/adb}/ap/bin/nm"; do
    [ -n "$_nc" ] && [ -x "$_nc" ] && "$_nc" version >/dev/null 2>&1 && { _NM="$_nc"; return 0; }
  done
  _NM=off
  return 1
}
_nm_drop() { _nm_cli && "$_NM" rule del --uid-range 0-9999 "$1" >/dev/null 2>&1; return 0; }
# Only a mount whose root (mountinfo field 4) is the tail of our payload path is ours to take down,
# and only while it is the top one (the last line for the path): umount takes the top one.
_own_bind() {   # $1 target $2 payload
  awk -v t="$1" -v p="$2" '$5 == t { f = ($4 != "/" && substr(p, length(p) - length($4) + 1) == $4) } END { exit !f }' \
    "${ASB_MMFEED_MOUNTINFO:-/proc/1/mountinfo}" 2>/dev/null
}
_nm_scope() {   # $1 target $2 payload -> 0 when the payload is served through the rule, unmounted
  _nm_cli || return 1
  if _is_bound "$1"; then
    _own_bind "$1" "$2" || return 1
    _unbind_one "$1"
    _is_bound "$1" && return 1
  fi
  if "$_NM" rule add --uid-range 0-9999 "$1" "$2" >/dev/null 2>&1 && cmp -s "$2" "$1" 2>/dev/null; then
    true > "$SCOPED" 2>/dev/null
    return 0
  fi
  _nm_drop "$1"
  return 1
}

# bind_scope switched off: the rules go first, so the bind can come back.
_scope_off() {
  { [ "$(_cfg bind_scope)" != 1 ] && [ -f "$SCOPED" ]; } || return 0
  while IFS='|' read -r _so_t _so_p; do
    case "$_so_t" in ''|'#'*) continue ;; esac
    _nm_drop "$_so_t"
  done < "$MAN"
  rm -f "$SCOPED" 2>/dev/null
}

_bind_one() {
  _b_t="$1"; _b_p="$2"
  # Already served without a mount (our rule): a bind over it would bring the mount back.
  _is_bound "$_b_t" || ! cmp -s "$_b_t" "$_b_p" 2>/dev/null || return 0
  [ "$_scope" = 1 ] && _nm_scope "$_b_t" "$_b_p" && return 0
  _is_bound "$_b_t" && { cmp -s "$_b_t" "$_b_p" 2>/dev/null && return 0; }
  # Snapshot the original kstat only while the path is not yet bound this boot.
  _is_bound "$_b_t" || _sus_kstat_pre "$_b_t"
  if command -v nsenter >/dev/null 2>&1 \
     && nsenter -t 1 -m -- mount --bind "$_b_p" "$_b_t" 2>/dev/null; then
    _sus_hide "$_b_t"; _sus_kstat_post "$_b_t"; return 0
  fi
  if mount --bind "$_b_p" "$_b_t" 2>/dev/null; then _sus_hide "$_b_t"; _sus_kstat_post "$_b_t"; return 0; fi
  return 1
}

_unbind_one() {
  _u_t="$1"
  _is_bound "$_u_t" || return 0
  if command -v nsenter >/dev/null 2>&1 \
     && nsenter -t 1 -m -- umount "$_u_t" 2>/dev/null; then
    return 0
  fi
  umount "$_u_t" 2>/dev/null
}

_mmfeed_bind_all() {
  _a_any=0
  while IFS='|' read -r _a_t _a_p; do
    case "$_a_t" in ''|'#'*) continue ;; esac
    if _bind_one "$_a_t" "$_a_p"; then
      _a_any=1
      true > "$ACTIVE" 2>/dev/null
    fi
  done < "$MAN"
  [ "$_a_any" = "1" ]
}

_mmfeed_unbind_all() {
  _r_any=0
  [ -f "$MAN" ] || { rm -f "$ACTIVE" 2>/dev/null; return 1; }
  while IFS='|' read -r _r_t _r_p; do
    case "$_r_t" in ''|'#'*) continue ;; esac
    _unbind_one "$_r_t" && _r_any=1
    # Nothing is mounted under a rule, so it goes even then.
    _nm_drop "$_r_t"
  done < "$MAN"
  rm -f "$ACTIVE" "$SCOPED" 2>/dev/null
  [ "$_r_any" = "1" ]
}

case "${1:-apply}" in
  apply)
    if [ "$(_cfg mmfeed_off)" = "1" ] && [ ! -f "$BLOCK" ] && _mmfeed_guard && _mmfeed_base; then
      _scope_off
      if _mmfeed_bind_all; then
        _log 'action=mmfeed_bind result=applied'
      fi
    else
      # Toggle off (or fuse set): a bind of ours must not survive the choice that
      # removed it. Stock content is what the file shows again from this umount on.
      if [ -f "$ACTIVE" ]; then
        _mmfeed_unbind_all && _log 'action=mmfeed_bind result=removed'
      fi
    fi
    ;;
  remove)
    # Uninstall path: drop whatever we own regardless of the toggle state.
    _mmfeed_unbind_all && _log 'action=mmfeed_bind result=removed reason=uninstall'
    ;;
  restage)
    _mmfeed_restage
    ;;
  status)
    if [ ! -f "$MAN" ]; then
      echo 'mmfeed_patch_absent'
    elif [ "$(_cfg mmfeed_off)" != "1" ]; then
      echo 'mmfeed_off'
    elif [ -f "$ACTIVE" ]; then
      echo 'mmfeed_active'
    else
      echo 'mmfeed_pending_boot'
    fi
    ;;
esac
exit 0
