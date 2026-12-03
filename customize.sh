set +x
set +v
# Install timing (V66): the uptime when the installer starts. common/install.sh turns it into
# the total shown in the summary and the section times in install_details.log.
ASB_INSTALL_T0_RAW=""
read -r ASB_INSTALL_T0_RAW _ < /proc/uptime 2>/dev/null || ASB_INSTALL_T0_RAW=""
PARTOVER=true

REPLACE="
"

set_permissions() {
  # The template's set_perm_recursive makes every file 0644 (non-exec), then
  if [ -f "$MODPATH/system/bin/asbdiag" ]; then
    set_perm "$MODPATH/system/bin/asbdiag" 0 0 0755 u:object_r:system_file:s0 2>/dev/null \
      || set_perm "$MODPATH/system/bin/asbdiag" 0 0 0755 2>/dev/null || true
  fi
  if [ -f "$MODPATH/system/bin/asb" ]; then
    set_perm "$MODPATH/system/bin/asb" 0 0 0755 u:object_r:system_file:s0 2>/dev/null \
      || set_perm "$MODPATH/system/bin/asb" 0 0 0755 2>/dev/null || true
  fi
  [ -f "$MODPATH/tools/asb_diag.sh" ] && set_perm "$MODPATH/tools/asb_diag.sh" 0 0 0755 2>/dev/null || true
  [ -f "$MODPATH/tools/asb_verify_device.sh" ] && set_perm "$MODPATH/tools/asb_verify_device.sh" 0 0 0755 2>/dev/null || true
}

SKIPUNZIP=1
# Extract by BASENAME, not by path.
#
# A module zip is supposed to have its files at the root, and these patterns assume that.
# When the archive is built with a containing folder - which is what `zip -r x.zip
# AutoSystemBoost-main` produces, and what GitHub's "Download ZIP" produces - every entry
# is prefixed and 'common/functions.sh' matches nothing. unzip then extracts nothing,
# install.sh finds no strings and aborts with "can't open .../common/englishtext.sh",
# which points at the wrong place entirely: the file is in the zip, just not where the
# pattern looked.
#
# '*/common/functions.sh' plus the bare form matches both layouts, and -j flattens either
# way, so the rest of the script does not care which it was.
unzip -qjo "$ZIPFILE" 'common/functions.sh' '*/common/functions.sh' -d $TMPDIR >/dev/null 2>&1
if [ ! -f "$TMPDIR/functions.sh" ]; then
  # Last resort: some builds keep it at the root already.
  unzip -qjo "$ZIPFILE" 'functions.sh' '*/functions.sh' -d $TMPDIR >/dev/null 2>&1
fi
[ -n "$NVBASE" ] || NVBASE=/data/adb

# Live update (V66 test36). The bind payloads under /data/adb/asb are bound right now; the
# installer below may regenerate them. Fingerprint them first, so the end of the install can
# tell whether this update changed anything that only a reboot re-binds.
unzip -qjo "$ZIPFILE" 'runtime/asb_update_apply.sh' '*/runtime/asb_update_apply.sh' -d $TMPDIR >/dev/null 2>&1
ASB_UPD_BINDS_BEFORE=""
[ -f "$TMPDIR/asb_update_apply.sh" ] && \
  ASB_UPD_BINDS_BEFORE="$(ASB_UPD_MODDIR="$TMPDIR" ASB_UPD_STATE_DIR="$NVBASE/asb" sh "$TMPDIR/asb_update_apply.sh" binds-digest 2>/dev/null)"

. $TMPDIR/functions.sh

# Installer strings, extracted alongside functions.sh.
#
# install.sh sources englishtext.sh near the top to get its section headings, and with
# SKIPUNZIP=1 nothing else has unpacked common/ by then. Leaving them out made the
# install abort outright; extracting them here is what makes the translated output
# actually appear rather than falling back to bare keys.
unzip -qjo "$ZIPFILE" 'common/*text.sh' '*/common/*text.sh' -d $TMPDIR >/dev/null 2>&1 || true

# ── FINAL layout normalization ──────────────────────────────────────────────
asb_fix_layout() {
  [ -n "$MODPATH" ] && [ -d "$MODPATH" ] || return 0

  # (1) collapse system/system/<...> into system/<...>
  if [ -d "$MODPATH/system/system" ] && [ ! -L "$MODPATH/system/system" ]; then
    ui_print "- Layout fix: folding system/system into system"
    for _f in $(cd "$MODPATH/system/system" && find . -type f 2>/dev/null | sed 's|^\./||'); do
      _t="$MODPATH/system/$_f"
      if [ ! -f "$_t" ]; then
        mkdir -p "$(dirname "$_t")" 2>/dev/null
        cp -f "$MODPATH/system/system/$_f" "$_t" 2>/dev/null || true
      fi
    done
    rm -rf "$MODPATH/system/system" 2>/dev/null || true
  fi

  # (2) fold any real top-level partition dir into system/<part>/
  for _part in vendor odm product system_ext my_product mi_ext; do
    _root="$MODPATH/$_part"
    [ -e "$_root" ] || continue
    [ -L "$_root" ] && continue        # valid framework symlink — leave it
    [ -d "$_root" ] || continue
    ui_print "- Layout fix: folding /$_part into system/$_part"
    while grep -q " $_root " /proc/mounts 2>/dev/null; do
      umount "$_root" 2>/dev/null || umount -l "$_root" 2>/dev/null || break
    done
    for _f in $(cd "$_root" && find . -type f 2>/dev/null | sed 's|^\./||'); do
      _t="$MODPATH/system/$_part/$_f"
      if [ ! -f "$_t" ]; then
        mkdir -p "$(dirname "$_t")" 2>/dev/null
        cp -f "$_root/$_f" "$_t" 2>/dev/null || true
      fi
    done
    rm -rf "$_root" 2>/dev/null || true
    # If a KSU kernel re-materialises it, fall back to the OP15-style symlink.
    if [ -d "$_root" ] && [ ! -L "$_root" ] && [ -d "$MODPATH/system/$_part" ]; then
      rm -rf "$_root" 2>/dev/null
      [ -e "$_root" ] || ln -s "./system/$_part" "$_root" 2>/dev/null || true
    fi
  done

  # prune stray-path entries from the restore manifest so reinstall stays clean
  if [ -n "$INFO" ] && [ -f "$INFO" ]; then
    sed -i "\|^$MODPATH/system/system/|d" "$INFO" 2>/dev/null || true
    for _part in vendor odm product system_ext my_product mi_ext; do
      sed -i "\|^$MODPATH/$_part/|d" "$INFO" 2>/dev/null || true
    done
  fi

  # ensure SELinux context on the (now sole) system/vendor tree is correct
  if [ -d "$MODPATH/system/vendor/etc" ]; then
    set_perm_recursive "$MODPATH/system/vendor/etc" 0 2000 0755 0644 u:object_r:vendor_configs_file:s0 2>/dev/null || true

  # WebUI assets, including the i18n/ subdirectory available in the current tree.
  #
  # The root manager's WebView fetches these over file:// as an unprivileged renderer, so a
  # directory it cannot traverse or a file it cannot read simply returns nothing - and the
  # synchronous load falls through to English with no error anywhere. Reported as: fresh
  # install shows an English interface while the language picker correctly highlights
  # Russian, because ASB_LANG was right and only the strings were missing.
  #
  # Directories need 0755 (traversable), files 0644 (readable). The template's default pass
  # does not reach a subdirectory created after it runs.
  [ -d "$MODPATH/webroot" ] \
    && set_perm_recursive "$MODPATH/webroot" 0 0 0755 0644 2>/dev/null || true
  fi

  # FINAL cleanup — this is the very last thing the installer does. The Magisk
  for _mroot in /data/adb/modules /data/adb/modules_update \
                /data/adb/ksu/modules /data/adb/ksu/modules_update \
                /data/adb/ap/modules /data/adb/ap/modules_update; do
    rm -f  "$_mroot/.$MODID-files" 2>/dev/null || true
    rm -f  "$_mroot/.AutoSystemBoost-files" 2>/dev/null || true
    rm -rf "$_mroot/AutoSystemBoost/CLEAR" 2>/dev/null || true
  done
  [ -n "$INFO" ] && rm -f "$INFO" 2>/dev/null || true
}
asb_fix_layout

# Live update (V66 test36): decide how this update takes effect - see
# runtime/asb_update_apply.sh. Only an update that changes runtime files alone, on a
# KernelSU-family manager with hot install, over an enabled previous version, asks ksud to
# apply it now; ksud then runs runtime/asb_hot_apply.sh, which restarts ASB's own service.
# Everything else keeps the regular path (reboot, or a quick userspace restart where that is
# enough), and the WebUI and asbdiag say which and why.
asb_update_prepare() {
  _aup="$MODPATH/runtime/asb_update_apply.sh"
  [ -f "$_aup" ] || return 0
  [ "$BOOTMODE" = true ] || return 0
  _aup_hot=0
  if [ "$KSU" = true ] && [ "$APATCH" != true ] && [ "${KSU_HAS_HOT_INSTALL:-}" = true ]; then
    _aup_hot=1
  fi
  _aup_mgr=magisk
  [ "$KSU" = true ] && _aup_mgr=kernelsu
  [ "$APATCH" = true ] && _aup_mgr=apatch
  ASB_UPD_MODDIR="$MODPATH" ASB_UPD_STATE_DIR="$NVBASE/asb" ASB_UPD_OLD="$NVBASE/modules/$MODID" ASB_UPD_NEW="$MODPATH" \
    ASB_UPD_HOT="$_aup_hot" ASB_UPD_MANAGER="$_aup_mgr" ASB_UPD_BINDS_BEFORE="$ASB_UPD_BINDS_BEFORE" \
    ASB_UPD_USER_KEYS="${_user_keys:-}" \
    sh "$_aup" prepare > "$TMPDIR/asb_update.out" 2>/dev/null
  _aup_req=0
  while IFS= read -r _aup_l; do
    case "$_aup_l" in
      ui=*) ui_print "${_aup_l#ui=}" ;;
      hot=1) _aup_req=1 ;;
    esac
  done < "$TMPDIR/asb_update.out"
  rm -f "$TMPDIR/asb_update.out" 2>/dev/null
  if [ "$_aup_req" = 1 ]; then
    export MODULE_HOT_INSTALL_REQUEST=true
    export MODULE_HOT_RUN_SCRIPT=runtime/asb_hot_apply.sh
  fi
  return 0
}
asb_update_prepare
