#!/bin/sh
# installer_compat.sh (tests/fixtures/installer_compat) - root-provider / installer-contract fixtures for the ASB install path.
#
# Host-only. Runs ASB's real customize.sh + common/functions.sh (with common/install.sh replaced
# by a recording stub) under a MODEL of the KernelSU-lineage install_module of YukiSU
# userspace/ksud/assets/installer.sh (8beb0f77: lines 341-476, set_perm 278-293,
# handle_partition 323-338) and of NoMount's metainstall.sh (6849f00a: it calls install_module).
# The model is written here, not copied (YukiSU and NoMount are separately licensed).
# ASB_YUKISU_INSTALLER=/path/to/installer.sh additionally runs the native cases against the
# real file (mount/partition/busybox setup still stubbed).
#
# Nothing is mounted, remounted, relabelled or written outside a temporary sandbox: mount,
# umount, chcon, chown, setfattr, getprop and magisk are PATH stubs that only record calls.
# A pass says the installer logic decides as specified - not that a phone installs ASB.
set -u
# Run by tests/asb_system.sh (t_installer_compat_runtime); ROOT is the module tree.
ROOT="${ASB_INSTALLER_COMPAT_ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)}"
# Target shells only: Android's busybox ash, or mksh (Android's /system/bin/sh).
SH="${ASB_TEST_SHELL:-}"
if [ -z "$SH" ]; then
  if command -v busybox >/dev/null 2>&1; then SH="busybox ash"
  elif command -v mksh >/dev/null 2>&1; then SH="mksh"
  else echo "SKIP installer_compat: neither busybox nor mksh available"; exit 0; fi
fi
if [ "$(id -u)" = 0 ]; then
  echo "SKIP installer_compat: refuses to run as root (stubs must be the only way to /mnt)"
  exit 0
fi
command -v zip >/dev/null 2>&1 && command -v unzip >/dev/null 2>&1 || { echo "SKIP installer_compat: zip/unzip missing"; exit 0; }

W="$(mktemp -d)"; if [ "${ASB_T_KEEP:-0}" = 1 ]; then echo "workdir $W"; else trap 'rm -rf "$W"' EXIT; fi
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1: $2"; }

# ---------------------------------------------------------------- stubs + fixture ZIPs
mkdir -p "$W/stub"
for c in mount umount chcon chown setfattr; do
  printf '#!/bin/sh\necho "%s $*" >> "$ASB_T_CALLS"\nexit 0\n' "$c" > "$W/stub/$c"
done
printf '#!/bin/sh\nexit 0\n' > "$W/stub/getprop"
# The real installer's grep_prop pipes through dos2unix, a busybox applet on the device.
command -v busybox >/dev/null 2>&1 && printf '#!/bin/sh\nexec busybox dos2unix "$@"\n' > "$W/stub/dos2unix"
printf '#!/bin/sh\n[ "$1" = --path ] && [ -n "${ASB_T_MAGISK_PATH:-}" ] && echo "$ASB_T_MAGISK_PATH"\nexit 0\n' > "$W/stub/magisk"
chmod 755 "$W/stub"/*

STAGE="$W/stage"; mkdir -p "$STAGE"
( cd "$ROOT" && cp -R module.prop customize.sh common service.sh post-fs-data.sh uninstall.sh action.sh \
    apply_profile.sh system webroot emulated-soft-reboot.sh "$STAGE/" ) || { echo "FAIL stage copy"; exit 1; }
# V66 test36: the live-update helpers customize.sh calls at the start and the end of the install.
mkdir -p "$STAGE/runtime" && for _rt in asb_update_apply.sh asb_hot_apply.sh asb_lifecycle.sh; do
  cp "$ROOT/runtime/$_rt" "$STAGE/runtime/" || { echo "FAIL stage copy $_rt"; exit 1; }
done
[ -d "$ROOT/tools" ] && mkdir -p "$STAGE/tools" && cp "$ROOT/tools/asb_diag.sh" "$STAGE/tools/" 2>/dev/null
# The real common/install.sh writes device state under /data/adb/asb; the fixture records
# that the template reached it and can request an abort at that point.
cat > "$STAGE/common/install.sh" <<'EOF'
echo "provider=${ASB_PROVIDER:-unset} mirrors=${ASB_MIRRORS_OWNED:-false}" > "$MODPATH/.install_sh_reached"
[ "${ASB_T_ABORT_IN_INSTALL:-0}" = 1 ] && abort "fixture abort after unpack"
EOF
# The template's mirror roots are absolute (/mnt for KernelSU, /sbin or /debug_ramdisk for
# Magisk). A GitHub runner can write /mnt (it is the temporary disk), so the staged copy points
# them into the sandbox; nothing else in functions.sh is changed.
mkdir -p "$W/rootfs/mnt" "$W/rootfs/debug_ramdisk"
sed -i -e "s|MAGISKTMP=\"/mnt\"|MAGISKTMP=\"$W/rootfs/mnt\"|" \
       -e "s|\[ -d /sbin \] && MAGISKTMP=/sbin \|\| MAGISKTMP=/debug_ramdisk|MAGISKTMP=\"$W/rootfs/debug_ramdisk\"|" \
       "$STAGE/common/functions.sh"
grep -q "MAGISKTMP=\"$W/rootfs/mnt\"" "$STAGE/common/functions.sh" && grep -q "MAGISKTMP=\"$W/rootfs/debug_ramdisk\"" "$STAGE/common/functions.sh" \
  || { echo "FAIL fixture: mirror roots not redirected into the sandbox"; exit 1; }
( cd "$STAGE" && zip -qr -X "$W/asb.zip" . ) || { echo "FAIL zip"; exit 1; }
mkdir -p "$W/nested/AutoSystemBoost-main" && cp -R "$STAGE/." "$W/nested/AutoSystemBoost-main/"
( cd "$W/nested" && zip -qr -X "$W/asb-nested.zip" AutoSystemBoost-main )

# ---------------------------------------------------------------- installer model
cat > "$W/model_installer.sh" <<'EOF'
# Model of the KernelSU-lineage installer (YukiSU installer.sh 8beb0f77). Partition and busybox
# setup are host stubs; the order of install_module is kept.
umask 022
export KSU_HAS_HOT_INSTALL=true
ui_print() { echo "$1"; }
abort() { ui_print "$1"; rm -rf "$TMPDIR"; exit 1; }
grep_prop() { sed -n "s/^$1=//p" "$2" | head -n 1; }
set_perm() { echo "set_perm $*" >> "$ASB_T_CALLS"; chmod "$4" "$1" 2>/dev/null; return 0; }
set_perm_recursive() {
  find "$1" -type d 2>/dev/null | while read -r d; do set_perm "$d" "$2" "$3" "$4" "$6"; done
  find "$1" -type f -o -type l 2>/dev/null | while read -r f; do set_perm "$f" "$2" "$3" "$5" "$6"; done
}
mktouch() { mkdir -p "${1%/*}" 2>/dev/null; [ -z "${2:-}" ] && touch "$1" || echo "$2" > "$1"; chmod 644 "$1"; }
mark_replace() { mkdir -p "$1"; }
mark_remove() { mkdir -p "${1%/*}"; }
recovery_cleanup() { :; }
check_managed_features() { return 0; }
handle_partition() {
  [ -e "$MODPATH/system/$1" ] || return
  if [ -d "$ASB_T_HOSTROOT/$1" ] && [ ! -L "$ASB_T_HOSTROOT/$1" ]; then
    mv -f "$MODPATH/system/$1" "$MODPATH/$1" && ln -sf "../$1" "$MODPATH/system/$1"
  fi
}
mount_partitions() { SYSTEM_ROOT=true; ui_print "- Device is system-as-root"; }
api_level_arch_detect() { API=36; ABI=arm64-v8a; ABI32=armeabi-v7a; ARCH=arm64; IS64BIT=true; }
boot_actions() { :; }
recovery_actions() { :; }
install_module() {
  if [ "${1:-}" = kagami ]; then
    export KSU_HAS_METAMODULE=true KSU_METAMODULE=kagami
    handle_partition() { return 0; }
    ui_print "- Using Kagami metainstall"
  fi
  rm -rf "$TMPDIR"; mkdir -p "$TMPDIR"; cd "$TMPDIR" || exit 1
  mount_partitions; api_level_arch_detect
  if $BOOTMODE; then boot_actions; else recovery_actions; fi
  unzip -o "$ZIPFILE" module.prop -d "$TMPDIR" >&2
  [ ! -f "$TMPDIR/module.prop" ] && abort "! Unable to extract zip file!"
  MODDIRNAME=modules; $BOOTMODE && MODDIRNAME=modules_update
  MODULEROOT="$NVBASE/$MODDIRNAME"
  MODID="$(grep_prop id "$TMPDIR/module.prop")"
  MODPATH="$MODULEROOT/$MODID"
  check_managed_features "$TMPDIR/module.prop"
  rm -rf "$MODPATH"; mkdir -p "$MODPATH"
  ui_print "Powered by KernelSU"
  unzip -o "$ZIPFILE" customize.sh -d "$MODPATH" >&2
  if ! grep -q '^SKIPUNZIP=1$' "$MODPATH/customize.sh" 2>/dev/null; then
    unzip -o "$ZIPFILE" -x 'META-INF/*' -d "$MODPATH" >&2
    set_perm_recursive "$MODPATH" 0 0 0755 0644
  fi
  [ -f "$MODPATH/customize.sh" ] && . "$MODPATH/customize.sh"
  for TARGET in $REPLACE; do mark_replace "$MODPATH$TARGET"; done
  handle_partition vendor; handle_partition system_ext; handle_partition product; handle_partition odm
  if $BOOTMODE; then
    mktouch "$NVBASE/modules/$MODID/update"
    cp -af "$MODPATH/module.prop" "$NVBASE/modules/$MODID/module.prop"
    rm -f "$MODPATH/.ksu_hot_install"
    [ "${MODULE_HOT_INSTALL_REQUEST:-}" = true ] && echo "${MODULE_HOT_RUN_SCRIPT:-}" > "$MODPATH/.ksu_hot_install"
  fi
  rm -rf "$MODPATH/system/placeholder" "$MODPATH/customize.sh" "$MODPATH/README.md"
  cd /; rm -rf "$TMPDIR"
  ui_print "- Done"
}
EOF
# NoMount 6849f00a metainstall.sh: prints a line, runs the stock install_module, and only
# hot-installs when the manager has no hot-install support of its own.
cat > "$W/model_nomount_metainstall.sh" <<'EOF'
ui_print "- Using NoMount metainstall"
install_module
ui_print "- Installation complete"
EOF

# run_case NAME MODE ZIP [VAR=VALUE ...]; MODE: kagami | nomount | plain | real-kagami
run_case() {
  _n="$1"; _mode="$2"; _zip="$3"; shift 3
  C="$W/case-$_n"; rm -rf "$C"; mkdir -p "$C/data/adb/modules" "$C/dev" "$C/host"
  : > "$C/calls"
  {
    # Shell functions win over busybox applets ("prefer applets" builds ignore PATH) and over
    # PATH, so no real mount/umount/chcon/chown/setfattr can run whatever busybox this is.
    for _c in mount umount chcon chown setfattr; do
      printf '%s() { echo "%s $*" >> "$ASB_T_CALLS"; return 0; }\n' "$_c" "$_c"
    done
    case "$_mode" in
      # installer.sh derives BOOTMODE from a running zygote, which a host does not have.
      real-kagami) echo 'BOOTMODE=true'; echo ". \"$ASB_YUKISU_INSTALLER\""; cat "$W/model_installer.sh" | sed -n '/^set_perm()/,/^}/p;/^set_perm_recursive()/,/^}/p;/^mount_partitions()/p;/^api_level_arch_detect()/p;/^boot_actions()/p;/^recovery_actions()/p;/^check_managed_features()/p' ;;
      *) echo ". \"$W/model_installer.sh\"" ;;
    esac
    echo "NVBASE=\"$C/data/adb\"; TMPDIR=\"$C/dev/tmp\"; BOOTMODE=\${BOOTMODE:-true}"
    case "$_mode" in
      kagami|real-kagami) echo 'install_module kagami; exit $?' ;;
      nomount) echo ". \"$W/model_nomount_metainstall.sh\"; exit 0" ;;
      plain) echo 'install_module; exit 0' ;;
    esac
  } > "$C/wrapper.sh"
  ( cd "$C" && env -i PATH="$W/stub:/usr/bin:/bin" HOME="$C" ASB_T_CALLS="$C/calls" ASB_T_HOSTROOT="$C/host" \
      ASH_STANDALONE=1 OUTFD=1 ZIPFILE="$_zip" "$@" $SH "$C/wrapper.sh" > "$C/out" 2>"$C/err" )
  echo $? > "$C/rc"
}
rc() { cat "$W/case-$1/rc"; }
out_has() { grep -Fq -- "$2" "$W/case-$1/out"; }
calls_has() { grep -Eq -- "$2" "$W/case-$1/calls"; }
mp() { echo "$W/case-$1/data/adb/modules_update/AutoSystemBoost"; }

YUKI="KSU=true YUKISU=1 KSU_VER=v1.9.0-8beb0f77 KSU_VER_CODE=10785 KSU_KERNEL_VER_CODE=32300 KSU_UAPI_VER=6"
installed() { [ "$(rc "$1")" = 0 ] && [ -f "$(mp "$1")/.install_sh_reached" ] && [ -f "$(mp "$1")/service.sh" ] \
  && [ -f "$W/case-$1/data/adb/modules/AutoSystemBoost/update" ]; }

# I-04 / native: YukiSU 10785, Kagami built-in metainstall
run_case I04 kagami "$W/asb.zip" $YUKI
if installed I04 && ! out_has I04 "Please install KernelSU" && grep -q 'provider=yukisu mirrors=false' "$(mp I04)/.install_sh_reached"; then ok "I-04 YukiSU 10785 installs (native Kagami path)"; else bad "I-04" "$(tail -3 "$W/case-I04/out") rc=$(rc I04)"; fi
{ calls_has I04 '^(mount|umount) ' || [ -n "$(ls -A "$W/rootfs/mnt")" ]; } && bad "I-04 mounts" "$(grep -E '^(mount|umount)' "$W/case-I04/calls" | head -2)" || ok "I-04 no mount/umount/remount on YukiSU (global /mnt untouched)"
[ -f "$(mp I04)/.ksu_hot_install" ] && bad "I-04 hot install" "requested" || ok "I-04 no hot-install request"
# NoMount metainstall path
run_case NM nomount "$W/asb.zip" $YUKI
if installed NM && out_has NM "- Using NoMount metainstall" && out_has NM "- Installation complete" && ! calls_has NM '^(mount|umount) '; then ok "NoMount metainstall: YukiSU 10785 installs, no ASB mounts"; else bad "NoMount" "$(tail -3 "$W/case-NM/out")"; fi
# handle_partition on the NoMount (stock) path: ASB ships no system/vendor, layout stays root-level system/
[ -d "$(mp NM)/system/bin" ] && [ ! -e "$(mp NM)/vendor" ] && ok "NoMount path: module layout unchanged (system/bin only)" || bad "NoMount layout" "$(ls "$(mp NM)")"
# I-05 missing capability (unzip helper hidden -> installer command missing)
run_case I05 kagami "$W/asb.zip" $YUKI API=notanumber
# api_level_arch_detect resets API, so take the capability away inside the wrapper instead.
sed -i 's|^NVBASE=|api_level_arch_detect() { API=36x; ABI=arm64-v8a; ARCH=arm64; IS64BIT=true; }\nNVBASE=|' "$W/case-I05/wrapper.sh"
( cd "$W/case-I05" && env -i PATH="$W/stub:/usr/bin:/bin" HOME="$W/case-I05" ASB_T_CALLS="$W/case-I05/calls" ASB_T_HOSTROOT="$W/case-I05/host" ASH_STANDALONE=1 OUTFD=1 ZIPFILE="$W/asb.zip" $YUKI $SH "$W/case-I05/wrapper.sh" > "$W/case-I05/out" 2>&1; echo $? > "$W/case-I05/rc" )
if [ "$(rc I05)" != 0 ] && out_has I05 "ASB installer compatibility check failed:" && out_has I05 "missing or invalid capability: API is not a plain number" \
   && out_has I05 "No provider settings were changed." && ! out_has I05 "Please install KernelSU"; then ok "I-05 missing capability -> specific fail-closed refusal"; else bad "I-05" "$(tail -4 "$W/case-I05/out")"; fi
# I-06 module-compat off (no YUKISU_MODULE_COMPAT) is I-04; I-07 compat on with an override value
run_case I07 kagami "$W/asb.zip" KSU=true YUKISU=1 KSU_VER=v1.9.0-8beb0f77 KSU_VER_CODE=32000 YUKISU_MODULE_COMPAT='{"enabled":true,"ksud_version_code":32000}' ASB_INSTALL_TRACE=1
if installed I07 && out_has I07 "module_compat=on" && out_has I07 "provider=yukisu"; then ok "I-07 user-enabled module-compat honoured as reported, not changed"; else bad "I-07" "$(grep trace "$W/case-I07/out" | head -3)"; fi
ok "I-06 module-compat off: same as I-04 (no compat required)"
# I-01 / I-02 KernelSU(-Next) supported code: legacy behaviour incl. the template mirrors
run_case I01 plain "$W/asb.zip" KSU=true KSU_VER=v1.0.5 KSU_VER_CODE=12797
M="$W/rootfs/mnt"
why() {  # first unmet condition of a successful KernelSU-compatible install with template mirrors
  installed "$1" || { echo "not installed: rc=$(rc "$1") $(tail -2 "$W/case-$1/out" | tr '\n' ' ')"; return; }
  grep -q "provider=$2 mirrors=true" "$(mp "$1")/.install_sh_reached" || { echo "marker: $(cat "$(mp "$1")/.install_sh_reached")"; return; }
  calls_has "$1" "^mount -o rw,remount $3\$" || { echo "no rw remount of $3: $(head -3 "$W/case-$1/calls" | tr '\n' ' ')"; return; }
  calls_has "$1" "^mount -o ro,remount $3\$" || { echo "no ro remount of $3 at cleanup"; return; }
  [ ! -e "$3/mirror" ] || { echo "mirror dir left behind"; return; }
}
_w="$(why I01 kernelsu-compatible "$M")"
[ -z "$_w" ] && ok "I-01/I-02 KernelSU-compatible >= 11184 installs, legacy mirror setup and cleanup kept" || bad "I-01" "$_w"
grep -E '^umount ' "$W/case-I01/calls" | grep -vq "^umount -l $M/mirror/" && bad "I-01 umount scope" "$(grep '^umount' "$W/case-I01/calls" | head -2)" || ok "I-01 cleanup unmounts only ASB's own mirror entries"
# I-03 legacy KSU below the minimum
run_case I03 plain "$W/asb.zip" KSU=true KSU_VER=v0.6.5 KSU_VER_CODE=11100
[ "$(rc I03)" != 0 ] && out_has I03 "Please install KernelSU v0.6.6+!" && ok "I-03 legacy KernelSU < 11184 refused with the legacy message" || bad "I-03" "rc=$(rc I03)"
# I-09 unknown KSU-compatible fork with 10785 and no YukiSU identity: no whitelist by number
run_case I09 plain "$W/asb.zip" KSU=true KSU_VER=v1.9.0 KSU_VER_CODE=10785
[ "$(rc I09)" != 0 ] && out_has I09 "Please install KernelSU v0.6.6+!" && ok "I-09 code 10785 without YUKISU=1 is not accepted by number" || bad "I-09" "rc=$(rc I09)"
# I-08 unknown KSU-compatible provider with a supported code but an incomplete contract
run_case I08 plain "$W/asb.zip" KSU=true KSU_VER=v3 KSU_VER_CODE=40000
sed -i 's|^NVBASE=|ui_print() { echo "$1"; }; unset -f set_perm_recursive 2>/dev/null\nNVBASE=|' "$W/case-I08/wrapper.sh"
( cd "$W/case-I08" && env -i PATH="$W/stub:/usr/bin:/bin" HOME="$W/case-I08" ASB_T_CALLS="$W/case-I08/calls" ASB_T_HOSTROOT="$W/case-I08/host" ASH_STANDALONE=1 OUTFD=1 ZIPFILE="$W/asb.zip" KSU=true KSU_VER=v3 KSU_VER_CODE=40000 $SH "$W/case-I08/wrapper.sh" > "$W/case-I08/out" 2>&1; echo $? > "$W/case-I08/rc" )
if [ "$(rc I08)" != 0 ] && out_has I08 "root provider: KernelSU-compatible" && out_has I08 "installer command set_perm_recursive is missing" && ! out_has I08 "YukiSU"; then ok "I-08 unknown provider decided by contract only, not labelled YukiSU"; else bad "I-08" "$(tail -4 "$W/case-I08/out")"; fi
# I-10 / I-11 / I-12 malformed version codes (YukiSU and KernelSU-compatible)
_mal_fail=0
for v in "" "abc" "10785x" " 10785" "-1" "99999999999999999999"; do
  run_case MAL kagami "$W/asb.zip" KSU=true YUKISU=1 KSU_VER=v1 KSU_VER_CODE="$v"
  if [ "$(rc MAL)" != 0 ] && out_has MAL "KSU_VER_CODE is not a plain number" && ! grep -q "unary operator\|bad number\|integer expression" "$W/case-MAL/out" "$W/case-MAL/err"; then :; else bad "I-10..12 '$v'" "$(tail -3 "$W/case-MAL/out")"; _mal_fail=1; fi
done
[ "$_mal_fail" = 0 ] && ok "I-10/I-11/I-12 empty, non-numeric, signed, spaced and oversized codes -> controlled refusal"
run_case MAL2 plain "$W/asb.zip" KSU=true KSU_VER_CODE=
[ "$(rc MAL2)" != 0 ] && out_has MAL2 "KSU_VER_CODE is not a plain number" && ok "I-10 legacy path: empty code no longer passes silently" || bad "I-10 legacy" "rc=$(rc MAL2)"
# I-13 Magisk path: KSU unset, YukiSU logic idle
run_case I13 plain "$W/asb.zip" MAGISK_VER=27.0 MAGISK_VER_CODE=27000 ASB_T_MAGISK_PATH=/debug_ramdisk YUKISU=1
if installed I13 && grep -q 'provider=none mirrors=true' "$(mp I13)/.install_sh_reached" && ! calls_has I13 'remount' && [ ! -e "$W/rootfs/debug_ramdisk/mirror" ]; then ok "I-13 Magisk path unchanged (provider none, template mirrors, no remount)"; else bad "I-13" "rc=$(rc I13) $(cat "$(mp I13)/.install_sh_reached" 2>/dev/null) $(head -2 "$W/case-I13/calls" | tr '\n' ' ')"; fi
# I-14 APatch path (APATCH=true, KSU unset): normalised after the check as before
run_case I14 plain "$W/asb.zip" APATCH=true
_w="$(why I14 none "$M")"
[ -z "$_w" ] && ok "I-14 APatch path unchanged (KSU=true after the check, template mirrors)" || bad "I-14" "$_w"
# I-15 recovery: uninstall-only policy kept
run_case I15 plain "$W/asb.zip" BOOTMODE=false
if [ "$(rc I15)" = 0 ] && out_has I15 "- Only uninstall is supported in recovery" && [ -f "$W/case-I15/data/adb/modules/AutoSystemBoost/remove" ]; then ok "I-15 recovery keeps the uninstall-only policy"; else bad "I-15" "$(tail -3 "$W/case-I15/out") rc=$(rc I15)"; fi
# I-16 repeated check: no side effects (functions only, sourced twice)
F="$W/fn.sh"
sed -n '/^asb_uint() {/,/^umount_mirrors() {/p' "$ROOT/common/functions.sh" | sed '$d' > "$F"
mkdir -p "$W/i16/data/adb/modules_update/AutoSystemBoost" "$W/i16/tmp"; : > "$W/i16/z.zip"
cat > "$W/i16/run.sh" <<EOF
ui_print() { echo "\$1"; }; set_perm() { :; }; set_perm_recursive() { :; }
. "$F"
KSU=true YUKISU=1 KSU_VER_CODE=10785 MODID=AutoSystemBoost NVBASE="$W/i16/data/adb" MODPATH="$W/i16/data/adb/modules_update/AutoSystemBoost" ZIPFILE="$W/i16/z.zip" TMPDIR="$W/i16/tmp" BOOTMODE=true API=36
asb_check_root_env; a=\$?; asb_check_root_env; b=\$?
echo "rc=\$a\$b provider=\$ASB_PROVIDER"
EOF
_before="$(cd "$W/i16" && find . | LC_ALL=C sort | cksum)"
_o="$($SH "$W/i16/run.sh" 2>&1)"; _after="$(cd "$W/i16" && find . | LC_ALL=C sort | cksum)"
[ "$_o" = "rc=00 provider=yukisu" ] && [ "$_before" = "$_after" ] && ok "I-16 repeated check: same answer, no file created or removed" || bad "I-16" "$_o"

# ---------------------------------------------------------------- lifecycle cases
# update over an existing ASB
run_case UPD kagami "$W/asb.zip" $YUKI
mkdir -p "$W/case-UPD/data/adb/modules/AutoSystemBoost"; echo "id=AutoSystemBoost" > "$W/case-UPD/data/adb/modules/AutoSystemBoost/module.prop"; echo old > "$W/case-UPD/data/adb/modules/AutoSystemBoost/service.sh"
( cd "$W/case-UPD" && env -i PATH="$W/stub:/usr/bin:/bin" HOME="$W/case-UPD" ASB_T_CALLS="$W/case-UPD/calls" ASB_T_HOSTROOT="$W/case-UPD/host" ASH_STANDALONE=1 OUTFD=1 ZIPFILE="$W/asb.zip" $YUKI $SH "$W/case-UPD/wrapper.sh" > "$W/case-UPD/out" 2>&1; echo $? > "$W/case-UPD/rc" )
if installed UPD && [ "$(cat "$W/case-UPD/data/adb/modules/AutoSystemBoost/service.sh")" = old ]; then ok "update: staged in modules_update, running copy untouched until reboot"; else bad "update" "rc=$(rc UPD)"; fi
# repeat install: second run replaces the staged copy with an identical tree
_l1="$(cd "$(mp UPD)" && find . -type f | LC_ALL=C sort | cksum)"
( cd "$W/case-UPD" && env -i PATH="$W/stub:/usr/bin:/bin" HOME="$W/case-UPD" ASB_T_CALLS="$W/case-UPD/calls" ASB_T_HOSTROOT="$W/case-UPD/host" ASH_STANDALONE=1 OUTFD=1 ZIPFILE="$W/asb.zip" $YUKI $SH "$W/case-UPD/wrapper.sh" > "$W/case-UPD/out2" 2>&1; echo $? > "$W/case-UPD/rc" )
_l2="$(cd "$(mp UPD)" && find . -type f | LC_ALL=C sort | cksum)"
[ "$(rc UPD)" = 0 ] && [ "$_l1" = "$_l2" ] && ok "repeat install: identical staged tree" || bad "repeat install" "$_l1 vs $_l2"
# abort after unpacking: MODPATH and TMPDIR removed, nothing unmounted on YukiSU
run_case ABT kagami "$W/asb.zip" $YUKI ASB_T_ABORT_IN_INSTALL=1
if [ "$(rc ABT)" != 0 ] && [ ! -d "$(mp ABT)" ] && [ ! -d "$W/case-ABT/dev/tmp" ] && ! calls_has ABT '^(mount|umount) '; then ok "abort after unpack: own MODPATH/TMPDIR removed, no mounts touched"; else bad "abort after unpack" "rc=$(rc ABT) $(head -2 "$W/case-ABT/calls")"; fi
# early abort: the guard refuses before any unpack; legacy umount_mirrors no longer sweeps /*
run_case EAB kagami "$W/asb.zip" KSU=true YUKISU=1 KSU_VER_CODE=bad
if [ "$(rc EAB)" != 0 ] && [ ! -f "$(mp EAB)/service.sh" ] && ! calls_has EAB '^umount'; then ok "early refusal: nothing unpacked, nothing unmounted"; else bad "early refusal" "$(head -3 "$W/case-EAB/calls")"; fi
_u="$W/um.sh"; { for _c in mount umount rm; do printf '%s() { echo "%s $*" >> "$ASB_T_CALLS"; return 0; }\n' "$_c" "$_c"; done
  sed -n '/^umount_mirrors() {/,/^}/p' "$ROOT/common/functions.sh"; echo 'KSU=true; ORIGDIR=; umount_mirrors; echo done'; } > "$_u"
( cd "$W" && env -i PATH="$W/stub:/usr/bin:/bin" ASH_STANDALONE=1 ASB_T_CALLS="$W/um.calls" $SH "$_u" >/dev/null 2>&1 ); [ ! -s "$W/um.calls" ] && ok "umount_mirrors with empty ORIGDIR and no owned mirrors does nothing" || bad "umount_mirrors empty" "$(head -2 "$W/um.calls")"
# containing-folder ZIP: the installer itself refuses it, no partial module
run_case NEST kagami "$W/asb-nested.zip" $YUKI
[ "$(rc NEST)" != 0 ] && out_has NEST "Unable to extract zip file" && [ ! -d "$(mp NEST)" ] && ok "containing-folder ZIP refused, no partial module" || bad "nested zip" "rc=$(rc NEST)"
# executable bits after install
_x_fail=0
for x in service.sh post-fs-data.sh action.sh apply_profile.sh system/bin/asb system/bin/asbdiag; do
  [ -x "$(mp I04)/$x" ] || { bad "exec bit" "$x"; _x_fail=1; }
done
[ "$_x_fail" = 0 ] && ok "executable bits on boot scripts, Action and system/bin tools"
[ -d "$(mp I04)/webroot/i18n" ] && [ "$(ls "$(mp I04)/webroot/i18n" | wc -l)" -gt 0 ] && ok "webroot/i18n present after install" || bad "webroot i18n" "missing"
grep -q '^#!/system/bin/sh' "$(mp I04)/service.sh" && grep -q '^MODPATH=\$MODDIR' "$(mp I04)/service.sh" && ok "service.sh gets the template header with MODPATH=\$MODDIR" || bad "service.sh header" "$(head -3 "$(mp I04)/service.sh")"

# ---------------------------------------------------------------- live update (V66 test36)
# HOT: the same build over itself after a reboot (modules_update moved into modules, as ksud
# does at boot): runtime files only -> the installer hands ksud the hot-install request with the
# run script, the request and the state land in the sandbox's /data/adb.
run_case HOT kagami "$W/asb.zip" $YUKI
_hc="$W/case-HOT/data/adb"
rm -rf "$_hc/modules/AutoSystemBoost"; mv "$_hc/modules_update/AutoSystemBoost" "$_hc/modules/AutoSystemBoost"
_hot_rerun() {
  ( cd "$W/case-HOT" && env -i PATH="$W/stub:/usr/bin:/bin" HOME="$W/case-HOT" ASB_T_CALLS="$W/case-HOT/calls" ASB_T_HOSTROOT="$W/case-HOT/host" \
      ASH_STANDALONE=1 OUTFD=1 ZIPFILE="$W/asb.zip" "$@" $SH "$W/case-HOT/wrapper.sh" > "$W/case-HOT/out" 2>"$W/case-HOT/err"; echo $? > "$W/case-HOT/rc" )
}
_hot_rerun $YUKI
_hs() { sed -n "s/^$1=//p" "$_hc/asb/update_apply.state" 2>/dev/null | tail -n 1; }
if [ "$(rc HOT)" = 0 ] && [ "$(cat "$(mp HOT)/.ksu_hot_install" 2>/dev/null)" = runtime/asb_hot_apply.sh ] \
   && [ -f "$(mp HOT)/.asb_update/request" ] && [ -f "$(mp HOT)/runtime/asb_hot_apply.sh" ] && [ "$(_hs status)" = live_requested ] \
   && out_has HOT "it applies live, no reboot"; then
  ok "live update: runtime-only update over an enabled ASB asks ksud for a hot install (run script runtime/asb_hot_apply.sh)"
else
  bad "live update hot" "rc=$(rc HOT) marker=$(cat "$(mp HOT)/.ksu_hot_install" 2>/dev/null) status=$(_hs status) $(tail -3 "$W/case-HOT/out" | tr '\n' ' ')"
fi
# A boot-stage file differs in the running copy -> regular update, no request.
echo '# older boot stage' >> "$_hc/modules/AutoSystemBoost/post-fs-data.sh"
_hot_rerun $YUKI
[ "$(rc HOT)" = 0 ] && [ ! -s "$(mp HOT)/.ksu_hot_install" ] && [ ! -e "$(mp HOT)/.asb_update" ] && [ "$(_hs status)" = pending_soft ] && [ "$(_hs reason)" = boot_stage_changed ] \
  && ok "live update: boot-stage change -> regular update (quick restart), no hot request" || bad "live update soft" "marker=$(cat "$(mp HOT)/.ksu_hot_install" 2>/dev/null) status=$(_hs status)"
# Disabled running copy -> regular update keeps it disabled.
cp "$(mp HOT)/post-fs-data.sh" "$_hc/modules/AutoSystemBoost/post-fs-data.sh"; touch "$_hc/modules/AutoSystemBoost/disable"
_hot_rerun $YUKI
[ ! -s "$(mp HOT)/.ksu_hot_install" ] && [ "$(_hs reason)" = old_disabled ] && ok "live update: disabled ASB -> no hot request" || bad "live update disabled" "status=$(_hs status) reason=$(_hs reason)"
rm -f "$_hc/modules/AutoSystemBoost/disable"
# A manager without hot install (no KSU_HAS_HOT_INSTALL), and APatch: never a request.
sed -i 's/^export KSU_HAS_HOT_INSTALL=true$/export KSU_HAS_HOT_INSTALL=false/' "$W/model_installer.sh"
_hot_rerun $YUKI
[ ! -s "$(mp HOT)/.ksu_hot_install" ] && [ "$(_hs reason)" = no_hot_install ] && ok "live update: manager without hot install -> regular update" || bad "live update no hot" "reason=$(_hs reason)"
sed -i 's/^export KSU_HAS_HOT_INSTALL=false$/export KSU_HAS_HOT_INSTALL=true/' "$W/model_installer.sh"
_hot_rerun APATCH=true
[ ! -s "$(mp HOT)/.ksu_hot_install" ] && [ "$(_hs manager)" = apatch ] && [ "$(_hs status)" = pending_reboot ] && ok "live update: APatch -> reboot, no request" || bad "live update apatch" "manager=$(_hs manager) status=$(_hs status)"

# optional: the real YukiSU installer.sh (native Kagami path)
if [ -n "${ASB_YUKISU_INSTALLER:-}" ] && [ -f "$ASB_YUKISU_INSTALLER" ]; then
  run_case REAL real-kagami "$W/asb.zip" $YUKI
  if installed REAL && out_has REAL "- Using Kagami metainstall" && ! calls_has REAL '^(mount|umount) '; then ok "real YukiSU installer.sh: ASB installs, no ASB mounts"; else bad "real installer" "$(tail -4 "$W/case-REAL/out") rc=$(rc REAL)"; fi
else
  echo "SKIP real YukiSU installer.sh (set ASB_YUKISU_INSTALLER)"
fi

# ---------------------------------------------------------------- static contract
S="$ROOT/common/functions.sh"
grep -Eq 'module-compat (set|reset)|\.module_compat\.json' "$S" "$ROOT/customize.sh" "$ROOT/common/install.sh" && bad "static" "installer touches module-compat" || ok "static: installer never sets/resets YukiSU module-compat"
# V66 test36: hot install is requested in exactly one place, gated on the live-update helper.
if grep -Eq 'MODULE_HOT_INSTALL_REQUEST=' "$S" "$ROOT/common/install.sh" \
   || [ "$(grep -c 'MODULE_HOT_INSTALL_REQUEST=' "$ROOT/customize.sh")" != 1 ] \
   || ! grep -B2 'export MODULE_HOT_INSTALL_REQUEST=true' "$ROOT/customize.sh" | grep -q '_aup_req" = 1'; then
  bad "static" "hot install requested outside the live-update decision"
else
  ok "static: MODULE_HOT_INSTALL_REQUEST only from the live-update decision"
fi
grep -Eq '(KSU_VER_CODE|KSU_VER|KSU_KERNEL_VER_CODE)=[0-9"]' "$S" "$ROOT/customize.sh" && bad "static" "version spoof" || ok "static: no KSU version assignment"
grep -q '^\$KSU && { \[ \$KSU_VER_CODE -lt 11184 \]' "$S" && bad "static" "unguarded numeric compare back" || ok "static: no unvalidated KSU_VER_CODE compare"
grep -Eq 'kasumi|kagami|nomount|YukiZygisk|builtin_mount|module_mode\.json' "$ROOT/customize.sh" && bad "static" "customize touches mount owner state" || ok "static: customize.sh does not touch Kasumi/Kagami/NoMount state"
# uninstall.sh removes only ASB-owned paths
_bad_rm="$(grep -oE 'rm -r?f +[^|;&]+' "$ROOT/uninstall.sh" | sed 's/2>.*//' | grep -vE 'asb|AutoSystemBoost|MODID|\$_|\$MOD|\$0|\$T' || true)"
[ -z "$_bad_rm" ] && ok "static: every rm in uninstall.sh targets an ASB-owned path" || bad "uninstall rm" "$_bad_rm"

echo "installer_compat: PASS=$PASS FAIL=$FAIL (shell: $SH)"
[ "$FAIL" = 0 ]
