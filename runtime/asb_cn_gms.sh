#!/system/bin/sh
# Google features on a Chinese ColorOS build (plan 4 L6, Infirmary, off until started).
#
#   asb_cn_gms.sh status    region, China-mode feature, file, whether it is offered, state
#   asb_cn_gms.sh apply     start: from the next boot the China-mode feature lines are gone
#   asb_cn_gms.sh undo      stop: the stock file again from the next boot
#   asb_cn_gms.sh boot      post-fs-data: bind the edited copy (only while started)
#   asb_cn_gms.sh booted    service.sh after boot_completed: clear the boot fuse
#
# A Chinese ColorOS build declares the system feature cn.google.services (and on some builds
# a services_updater feature) in a permissions XML. Google Play services reads it and runs in
# its China mode, where Location History / Timeline and Nearby / Quick Share stay off. The
# mechanism is the one the cn2global Magisk module describes (no licence given there, so none
# of its code is used): the same file without those feature lines.
#
# Safety: only whole lines that are a single self-closing <feature name="..."/> element are
# removed; a file that mentions the names in any other form is not offered. The edited copy
# is rebuilt from the live file at every post-fs-data, checked (the lines are gone, every
# other line is unchanged, the root element is closed), labelled like the original and
# bind-mounted over it. A boot with the bind that never reaches boot_completed trips a fuse
# and the next boot skips it; vendor overlays blocked by ASB's boot protection skip it too.
# Undo and uninstall: nothing is bound from the next boot.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
D="${ASB_CG_DIR:-/data/adb/asb/cn_gms}"
STATE="$D/state"; PAY="$D/features.xml"; PEND="$D/pending"; LOGF="$D/log"
BLOCKF="${ASB_CG_BLOCK:-/data/adb/asb/vendor_overlay_blocked}"
FILES="${ASB_CG_FILES:-/my_product/etc/permissions/oplus_google_cn_gms_features.xml /my_bigball/etc/permissions/oplus_google_cn_gms_features.xml /my_heytap/etc/permissions/my_heytap_cn_gms_features.xml /product/etc/permissions/services.cn.google.xml /product/etc/permissions/cn.google.services.xml /system/etc/permissions/services.cn.google.xml /system/etc/permissions/com.oppo.features.cn_google.xml /vendor/etc/permissions/services.cn.google.xml}"
NAMES='cn\.google\.services|services_updater'
STRICT='^[[:space:]]*<feature[[:space:]]+name="[^"]*('"$NAMES"')[^"]*"[[:space:]]*/>[[:space:]]*$'

_log() {
  mkdir -p "$D" 2>/dev/null
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "$1" >> "$LOGF" 2>/dev/null
  [ "$(wc -l < "$LOGF" 2>/dev/null)" -gt 120 ] 2>/dev/null && { tail -n 60 "$LOGF" > "$LOGF.t" && mv -f "$LOGF.t" "$LOGF"; }
}
_sv() { sed -n "s/^$1=//p" "$STATE" 2>/dev/null | head -n 1; }
_cn() {
  for _rg in ro.vendor.oplus.regionmark ro.oplus.regionmark persist.sys.oplus.region; do
    _rv="$(getprop "$_rg" 2>/dev/null | tr -d ' \r')"
    [ -n "$_rv" ] && { [ "$_rv" = CN ]; return; }
  done
  return 1
}
_feature() { pm has-feature cn.google.services 2>/dev/null | grep -q true; }
_strict_n() { grep -Ec "$STRICT" "$1" 2>/dev/null; }
_any_n() { grep -Ec "$NAMES" "$1" 2>/dev/null; }
# The file to edit: the first one with China-mode lines, all of them in the strict form.
# Prints "file" or "file bad" when the lines are there in a form this does not edit.
_target() {
  for _f in $FILES; do
    [ -f "$_f" ] || continue
    _a="$(_any_n "$_f")"; [ "${_a:-0}" -gt 0 ] 2>/dev/null || continue
    if [ "$(_strict_n "$_f")" = "$_a" ]; then echo "$_f"; else echo "$_f bad"; fi
    return 0
  done
  return 1
}
# Edited copy of $1 into $2, checked.
_build() {
  grep -Ev "$STRICT" "$1" > "$2" 2>/dev/null || return 1
  [ "$(_any_n "$2")" = 0 ] || return 1
  _want=$(( $(wc -l < "$1") - $(_strict_n "$1") ))
  [ "$(wc -l < "$2")" = "$_want" ] || return 1
  grep -q '</permissions>' "$2" || grep -q '</config>' "$2" || return 1
  return 0
}

# SUSFS st_dev/mnt_id alignment for the bound permissions file, mirroring asb_odm_rebind.sh's bind
# owners. A bind points the path at a payload on /data (f2fs, dm-NN), so a non-root stat() reports
# a device that differs from the file's /product|/vendor|/system neighbours - a st_dev "mount
# detector" flags exactly that. add_sus_kstat snapshots the genuine inode BEFORE the bind,
# update_sus_kstat re-applies it AFTER, so a non-su stat() on the bound path keeps the partition
# dev+ino. The CLI (ksu_susfs) is present only on a SUSFS setup; a call on any other kernel just
# no-ops. ASB_CG_SUSFS=0 turns the hider off, ASB_CG_KSTAT=0 only the kstat snapshot.
_SUS=""
_sus_cli() {
  [ -n "$_SUS" ] && { [ "$_SUS" = off ] && return 1; return 0; }
  for _sc in "${ASB_KSU_SUSFS:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/ksu_susfs" ksu_susfs; do
    [ -n "$_sc" ] && command -v "$_sc" >/dev/null 2>&1 && { _SUS="$_sc"; return 0; }
  done
  _SUS=off; return 1
}
_SUS_SUBS=""
_sus_can() {
  _sus_cli || return 1
  [ -n "$_SUS_SUBS" ] || _SUS_SUBS=" $("$_SUS" 2>&1 | sed -n 's/^    \([a-z_]*\).*/\1/p' | tr '\n' ' ') "
  case "$_SUS_SUBS" in *" $1 "*) return 0 ;; esac
  return 1
}
_sus_hide() {   # $1 = mountpoint just bound (mnt_id hiding; SUSFS 2.x has no add_sus_mount -> no-op)
  [ -n "$1" ] || return 0
  [ "${ASB_CG_SUSFS:-1}" = 0 ] && return 0
  _sus_cli || return 0
  _sus_can add_sus_mount || { _log "action=cngms_sus_hide target=$1 result=no_add_sus_mount"; return 0; }
  if "$_SUS" add_sus_mount "$1" >/dev/null 2>&1; then _log "action=cngms_sus_hide target=$1 result=hidden"
  else _log "action=cngms_sus_hide target=$1 result=failed"; fi
  return 0
}
_sus_kstat_pre() {   # $1 = target, while the path is still the original inode (not yet bound)
  [ -n "$1" ] || return 0
  [ "${ASB_CG_SUSFS:-1}" = 0 ] && return 0
  [ "${ASB_CG_KSTAT:-1}" = 0 ] && return 0
  _sus_cli || return 0
  if "$_SUS" add_sus_kstat "$1" >/dev/null 2>&1; then _log "action=cngms_sus_kstat target=$1 result=snapshot"
  else _log "action=cngms_sus_kstat target=$1 result=snapshot_failed"; fi
  return 0
}
_sus_kstat_post() {   # $1 = target, after a successful bind
  [ -n "$1" ] || return 0
  [ "${ASB_CG_SUSFS:-1}" = 0 ] && return 0
  [ "${ASB_CG_KSTAT:-1}" = 0 ] && return 0
  _sus_cli || return 0
  if "$_SUS" update_sus_kstat "$1" >/dev/null 2>&1; then _log "action=cngms_sus_kstat target=$1 result=applied"
  else _log "action=cngms_sus_kstat target=$1 result=apply_failed"; fi
  return 0
}

_status() {
  if _cn; then echo "rom_cn=yes"; else echo "rom_cn=no"; fi
  if _feature; then echo "feature=yes"; else echo "feature=no"; fi
  _tg="$(_target)"; echo "target=${_tg:-none}"
  _on="$(_sv on)"
  if [ "$_on" = 1 ]; then
    if [ -f "$D/fused" ]; then echo "state=fused"
    elif [ -f "$D/stale" ]; then echo "state=stale"
    elif ! _feature; then echo "state=active"
    elif [ -f "$BLOCKF" ]; then echo "state=fused"
    else echo "state=after_reboot"; fi
  else
    echo "state=off"
  fi
  case "$_tg" in
    ''|*' bad') echo "offer=no" ;;
    *) if [ "$_on" != 1 ] && _cn; then echo "offer=yes"; else echo "offer=no"; fi ;;
  esac
  _l="$(tail -n 1 "$LOGF" 2>/dev/null)"; [ -n "$_l" ] && echo "last=$_l"
}

_apply() {
  [ "$(_sv on)" = 1 ] && { echo "result=already"; return 0; }
  _cn || { echo "result=not_cn"; return 0; }
  _tg="$(_target)" || { echo "result=not_needed"; return 0; }
  case "$_tg" in *' bad') echo "result=unsupported"; return 0 ;; esac
  mkdir -p "$D" 2>/dev/null || { echo "result=write_failed"; return 1; }
  _build "$_tg" "$D/check.t" || { rm -f "$D/check.t"; echo "result=unsupported"; return 0; }
  rm -f "$D/check.t" "$D/fused" "$D/stale" "$PEND" 2>/dev/null
  { echo "on=1"; echo "target=$_tg"; echo "lines=$(_strict_n "$_tg")"; } > "$STATE.t" && mv -f "$STATE.t" "$STATE" \
    || { echo "result=write_failed"; return 1; }
  _log "apply: $(_sv lines) China-mode feature line(s) in $_tg go from the next boot"
  [ "$(_sv on)" = 1 ] || { echo "result=readback_failed"; return 1; }
  echo "result=ok reboot=1"
}

_undo() {
  [ -f "$STATE" ] || { echo "result=ok"; return 0; }
  sed -i 's/^on=.*/on=0/' "$STATE" 2>/dev/null
  rm -f "$PAY" "$PEND" "$D/fused" "$D/stale" 2>/dev/null
  _log "undo: stock file from the next boot"
  [ "$(_sv on)" = 0 ] || { echo "result=readback_failed"; return 1; }
  echo "result=ok reboot=1"
}

_boot() {
  [ "$(_sv on)" = 1 ] || return 0
  [ -f "$BLOCKF" ] && { _log "boot: vendor overlays blocked by boot protection; skipped"; return 0; }
  if [ -f "$PEND" ]; then
    true > "$D/fused"; rm -f "$PEND"
    _log "boot: the last boot with the bind did not complete; skipped (fused)"
    return 0
  fi
  _t="$(_sv target)"
  [ -f "$_t" ] || { true > "$D/stale"; _log "boot: $_t missing; skipped"; return 0; }
  _a="$(_any_n "$_t")"
  if [ "${_a:-0}" = 0 ] || [ "$(_strict_n "$_t")" != "$_a" ]; then
    true > "$D/stale"; _log "boot: $_t changed (an update?); skipped (stale)"; return 0
  fi
  rm -f "$D/stale"
  _build "$_t" "$PAY.t" && mv -f "$PAY.t" "$PAY" || { rm -f "$PAY.t"; _log "boot: copy check failed"; return 0; }
  chmod 0644 "$PAY" 2>/dev/null
  _ctx="$(ls -Z "$_t" 2>/dev/null | awk '{print $1}')"
  case "$_ctx" in u:object_r:*) chcon "$_ctx" "$PAY" 2>/dev/null ;; esac
  true > "$PEND"
  # Snapshot the genuine OEM inode while $_t still is it (the checks above proved it still carries
  # the China-mode lines, so it is not yet bound), then re-apply after the bind so a non-su stat()
  # sees the partition dev+ino, not the /data payload's - closes the st_dev neighbour mismatch.
  _sus_kstat_pre "$_t"
  if ${ASB_CG_MOUNT:-mount} --bind "$PAY" "$_t" 2>/dev/null && [ "$(_any_n "$_t")" = 0 ]; then
    _sus_hide "$_t"; _sus_kstat_post "$_t"
    _log "boot: $_t bound without the China-mode feature lines"
  else
    rm -f "$PEND"; _log "boot: bind over $_t did not show"
  fi
}

case "${1:-status}" in
  status) _status ;;
  apply) _apply ;;
  undo) _undo ;;
  boot) _boot ;;
  booted) rm -f "$PEND" 2>/dev/null ;;
  *) echo "result=bad_request"; exit 2 ;;
esac
exit 0
