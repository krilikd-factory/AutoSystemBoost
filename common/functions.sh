set +x
ASB_SED_INPLACE_MODE=''
_asb_sed_do() { local mode="$1"; shift; if [ "$mode" = "gnu" ]; then asb_sed "$@"; else asb_sed "" "$@"; fi; }
asb_sed() {
  if [ -z "$ASB_SED_INPLACE_MODE" ]; then
    local t="${TMPDIR:-/dev/tmp}/.asb_sedtest.$$"
    echo x > "$t" 2>/dev/null
    if _asb_sed_do gnu 's/x/x/' "$t" >/dev/null 2>&1; then ASB_SED_INPLACE_MODE='gnu';
    elif _asb_sed_do bsd 's/x/x/' "$t" >/dev/null 2>&1; then ASB_SED_INPLACE_MODE='bsd';
    else ASB_SED_INPLACE_MODE='none'; fi
    rm -f "$t" 2>/dev/null
  fi
  if [ "$ASB_SED_INPLACE_MODE" = 'gnu' ]; then _asb_sed_do gnu "$@";
  elif [ "$ASB_SED_INPLACE_MODE" = 'bsd' ]; then _asb_sed_do bsd "$@";
  else sed "$@"; fi
}
set +v
require_new_ksu() {
  ui_print "**********************************"
  ui_print " Please install KernelSU v0.6.6+! "
  ui_print "**********************************"
  exit 1
}

# ── Root provider and installer contract (docs/yukisu-compatibility.md) ────────────────
# The template's only KSU gate was "KSU_VER_CODE < 11184 -> Please install KernelSU v0.6.6+"
# (MMT-Extended v3.3, 0e4a36d: classic KernelSU v0.6.6, the release that added
# boot-completed scripts). ASB ships no boot-completed.sh. YukiSU's ksud exports YUKISU=1
# and counts its own builds (v1.9.0 = 10745, 8beb0f77 = 10785), so comparing it with the
# classic KernelSU number refused a supported install. Each provider is checked in its own
# namespace, and every KSU-family install must also offer the installer contract ASB uses.
# Read-only: nothing here changes a provider setting, a mount or a file outside $TMPDIR.
asb_uint() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 9 ]
}
asb_env_text() { printf '%s' "$1" | tr -cd 'A-Za-z0-9._+-' | cut -c1-64; }
asb_root_provider() {
  ASB_PROVIDER=none
  [ "$KSU" = "true" ] || return 0
  if [ "${YUKISU:-}" = "1" ]; then ASB_PROVIDER=yukisu; else ASB_PROVIDER=kernelsu-compatible; fi
}
# Prints the first missing installer capability and fails; prints nothing when complete.
asb_install_contract() {
  for _asb_v in MODPATH MODID ZIPFILE TMPDIR NVBASE; do
    eval "_asb_x=\"\${$_asb_v:-}\""
    [ -n "$_asb_x" ] || { echo "$_asb_v is not set"; return 1; }
  done
  [ -f "$ZIPFILE" ] || { echo "ZIPFILE is not a readable file"; return 1; }
  [ -d "$MODPATH" ] || { echo "MODPATH does not exist"; return 1; }
  [ -d "$TMPDIR" ] || { echo "TMPDIR does not exist"; return 1; }
  case "$MODPATH" in
    "$NVBASE"/modules_update/"$MODID"|"$NVBASE"/modules/"$MODID") ;;
    *) echo "MODPATH is not the module root of $MODID"; return 1 ;;
  esac
  case "${BOOTMODE:-}" in true|false) ;; *) echo "BOOTMODE is not true/false"; return 1 ;; esac
  asb_uint "${API:-}" || { echo "API is not a plain number"; return 1; }
  for _asb_f in ui_print set_perm set_perm_recursive unzip; do
    command -v "$_asb_f" >/dev/null 2>&1 || { echo "installer command $_asb_f is missing"; return 1; }
  done
  return 0
}
asb_root_env_fail() {
  ui_print "**********************************"
  ui_print " ASB installer compatibility check failed:"
  ui_print " - root provider: $1"
  ui_print " - reported userspace version: $2"
  ui_print " - missing or invalid capability: $3"
  ui_print " No provider settings were changed."
  ui_print "**********************************"
  exit 1
}
asb_check_root_env() {
  asb_root_provider
  [ "$ASB_PROVIDER" = none ] && return 0
  _asb_ver="$(asb_env_text "${KSU_VER:-}")"
  _asb_code="$(asb_env_text "${KSU_VER_CODE:-}")"
  _asb_label="YukiSU (ksud exports YUKISU=1)"
  [ "$ASB_PROVIDER" = yukisu ] || _asb_label="KernelSU-compatible"
  ASB_COMPAT_OVERRIDE=off
  [ -n "${YUKISU_MODULE_COMPAT:-}" ] && ASB_COMPAT_OVERRIDE=on
  _asb_reported="${_asb_ver:-unset} (${_asb_code:-unset})"
  [ "$ASB_COMPAT_OVERRIDE" = on ] && _asb_reported="$_asb_reported, YukiSU module-compat override active"
  if [ "${ASB_INSTALL_TRACE:-0}" = "1" ] || [ -f /data/adb/asb/install_trace ]; then
    ui_print "[trace] provider=$ASB_PROVIDER ksu_ver=${_asb_ver:-unset} ksu_ver_code=${_asb_code:-unset}"
    ui_print "[trace] ksu_kernel_ver_code=$(asb_env_text "${KSU_KERNEL_VER_CODE:-}") module_compat=$ASB_COMPAT_OVERRIDE metamodule=$(asb_env_text "${KSU_METAMODULE:-none}") bootmode=$(asb_env_text "${BOOTMODE:-}") api=$(asb_env_text "${API:-}")"
  fi
  asb_uint "${KSU_VER_CODE:-}" \
    || asb_root_env_fail "$_asb_label" "$_asb_reported" "KSU_VER_CODE is not a plain number"
  # Classic KernelSU numbering only; YukiSU's numbers are a different series.
  [ "$ASB_PROVIDER" = kernelsu-compatible ] && [ "$KSU_VER_CODE" -lt 11184 ] && require_new_ksu
  _asb_missing="$(asb_install_contract)" \
    || asb_root_env_fail "$_asb_label" "$_asb_reported" "$_asb_missing"
  [ "${ASB_INSTALL_TRACE:-0}" = "1" ] || [ -f /data/adb/asb/install_trace ] \
    && ui_print "[trace] installer contract: complete"
  return 0
}

umount_mirrors() {
  # Only mirrors this installer mounted itself. An empty ORIGDIR made "[ -d $ORIGDIR ]" true
  # and the loop below "umount -l /*" when abort ran before ORIGDIR was set.
  [ "${ASB_MIRRORS_OWNED:-false}" = "true" ] && [ -n "$ORIGDIR" ] && [ -d "$ORIGDIR" ] || return 0
  for i in $ORIGDIR/*; do
    umount -l $i 2>/dev/null
  done
  rm -rf $ORIGDIR 2>/dev/null
  $KSU && mount -o ro,remount $MAGISKTMP
}

cleanup() {
  if $KSU || [ $MAGISK_VER_CODE -ge 27000 ]; then umount_mirrors; fi
  rm -rf $MODPATH/common $MODPATH/install.zip 2>/dev/null
}

abort() {
  rm -rf $MODPATH 2>/dev/null
  cleanup
  rm -rf $TMPDIR 2>/dev/null
  exit 1
}

device_check() {
  local opt=`getopt -o dm -- "$@"` type=device
  eval set -- "$opt"
  while true; do
    case "$1" in
      -d) local type=device; shift;;
      -m) local type=manufacturer; shift;;
      --) shift; break;;
      *) abort "Invalid device_check argument $1! Aborting!";;
    esac
  done
  local prop=$(echo "$1" | tr '[:upper:]' '[:lower:]')
  for i in /system /vendor /odm /product /system_ext /mi_ext /my_product; do
    if [ -f $i/build.prop ]; then
      for j in "ro.product.$type" "ro.build.$type" "ro.product.vendor.$type" "ro.vendor.product.$type"; do
        [ "$(sed -n "s/^$j=//p" $i/build.prop 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]')" == "$prop" ] && return 0
      done
      [ "$type" == "device" ] && [ "$(sed -n "s/^"ro.build.product"=//p" $i/build.prop 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]')" == "$prop" ] && return 0
    fi
  done
  return 1
}

cp_ch() {
  local opt=`getopt -o nr -- "$@"` BAK=true UBAK=true FOL=false
  eval set -- "$opt"
  while true; do
    case "$1" in
      -n) UBAK=false; shift;;
      -r) FOL=true; shift;;
      --) shift; break;;
      *) abort "Invalid cp_ch argument $1! Aborting!";;
    esac
  done
  local SRC="$1" DEST="$2" OFILES="$1"
  $FOL && local OFILES=$(find $SRC -type f 2>/dev/null)
  [ -z $3 ] && PERM=0644 || PERM=$3
  case "$DEST" in
    $TMPDIR/*|$MODULEROOT/*|$NVBASE/modules/$MODID/*) BAK=false;;
  esac
  for OFILE in ${OFILES}; do
    if $FOL; then
      if [ "$(basename $SRC)" == "$(basename $DEST)" ]; then
        local FILE=$(echo $OFILE | sed "s|$SRC|$DEST|")
      else
        local FILE=$(echo $OFILE | sed "s|$SRC|$DEST/$(basename $SRC)|")
      fi
    else
      [ -d "$DEST" ] && local FILE="$DEST/$(basename $SRC)" || local FILE="$DEST"
    fi
    if $BAK && $UBAK; then
      [ ! "$(grep "$FILE$" $INFO 2>/dev/null)" ] && echo "$FILE" >> $INFO
      [ -f "$FILE" -a ! -f "$FILE~" ] && { mv -f $FILE $FILE~; echo "$FILE~" >> $INFO; }
    elif $BAK; then
      [ ! "$(grep "$FILE$" $INFO 2>/dev/null)" ] && echo "$FILE" >> $INFO
    fi
    [ -f "$OFILE" ] || continue
    [ -n "$FILE" ] || continue
    install -D -m $PERM "$OFILE" "$FILE"
  done
}

install_script() {
  case "$1" in
    -b) shift;
        if $KSU; then
          local INPATH=$NVBASE/boot-completed.d
        else
          local INPATH=$SERVICED
          sed -i"" -e '1i (\nwhile [ "$(getprop sys.boot_completed)" != "1" ]; do\n  sleep 1\ndone\nsleep 3\n' -e '$a)&' $1
        fi;;
    -l) shift; local INPATH=$SERVICED;;
    -p) shift; local INPATH=$POSTFSDATAD;;
    *) local INPATH=$SERVICED;;
  esac
  [ "$(grep "#!/system/bin/sh" $1)" ] || sed -i"" "1i #!/system/bin/sh" $1
  local i; for i in "MODPATH" "LIBDIR" "MODID" "INFO" "MODDIR"; do
    case $i in
      "MODPATH") sed -i"" "1a $i=$NVBASE/modules/$MODID" $1;;
      "MODDIR") sed -i"" "1a $i=\${0%/*}" $1;;
      *) sed -i"" "1a $i=$(eval echo \$$i)" $1;;
    esac
  done
  case $1 in
    "$MODPATH/post-fs-data.sh"|"$MODPATH/service.sh"|"$MODPATH/uninstall.sh") sed -i"" "s|^MODPATH=.*|MODPATH=\$MODDIR|" $1;;
    "$MODPATH/boot-completed.sh") $KSU && sed -i"" "s|^MODPATH=.*|MODPATH=\$MODDIR|" $1 || { cp_ch -n $1 $INPATH/$MODID-$(basename $1) 0755; rm -f $MODPATH/boot-completed.sh; };;
    *) cp_ch -n $1 $INPATH/$(basename $1) 0755;;
  esac
}

prop_process() {
  # current installer-safe deliberately forbids installer-time writes to module-level
  # system.prop: Magisk would apply them before ASB can check feature flags and
  # a fingerprint-validated device pack. Add explicit, marker-delimited entries
  # to runtime/asb_managed.props instead and apply them through the managed gate.
  ui_print "! ASB safe build: prop_process refused early system.prop mutation"
  return 1
}

mount_mirrors() {
  ASB_MIRRORS_OWNED=true
  $KSU && mount -o rw,remount $MAGISKTMP
  mkdir -p $ORIGDIR/system
  if $SYSTEM_ROOT; then
    mkdir -p $ORIGDIR/system_root
    mount -o ro / $ORIGDIR/system_root
    mount -o bind $ORIGDIR/system_root/system $ORIGDIR/system
  else
    mount -o ro /system $ORIGDIR/system
  fi
  for i in /vendor /odm /product /system_ext /my_product $PARTITIONS; do
    [ ! -d $i -o -d $ORIGDIR$i ] && continue
    mkdir -p $ORIGDIR$i
    mount -o ro $i $ORIGDIR$i
  done
}

ui_print " "
ui_print "    █████╗    ███████╗██████╗ "
ui_print "  ██╔══██╗██╔════╝██╔══██╗"
ui_print "  ███████║███████╗██████╔╝"
ui_print "  ██╔══██║╚════██║██╔══██╗"
ui_print "  ██║      ██║███████║██████╔╝"
ui_print "  ╚═╝      ╚═╝╚══════╝╚═════╝ "
ui_print " "
ui_print "  A u t o S y s t e m B o o s t"
ui_print "  ─────────────────────────────────────────"
ui_print "  Adaptive Runtime Engine for OnePlus"
ui_print "  phones and tablets · Snapdragon and Dimensity"
ui_print "  by Dima_Krylov"
ui_print "  ─────────────────────────────────────────"
ui_print " "

[ -z $MINAPI ] || { [ $API -lt $MINAPI ] && abort "! Your system API of $API is less than the minimum api of $MINAPI! Aborting!"; }
[ -z $MAXAPI ] || { [ $API -gt $MAXAPI ] && abort "! Your system API of $API is greater than the maximum api of $MAXAPI! Aborting!"; }

[ -z $KSU ] && KSU=false
asb_check_root_env

[ -z $APATCH ] && APATCH=false
[ "$APATCH" == "true" ] && KSU=true

# Shell tracing only on request.
#
# The template turned on set -x here for every install, so the manager's log carried ~50
# lines of "+ '[' -z ]" between the banner and the first real line, and the user saw them.
# Touch /data/adb/asb/install_trace (or export ASB_INSTALL_TRACE=1) to get it back.
if [ "${ASB_INSTALL_TRACE:-0}" = "1" ] || [ -f /data/adb/asb/install_trace ]; then
  ASB_INSTALL_TRACE=1
  set -x
fi

[ -z $ARCH32 ] && ARCH32="$(echo $ABI32 | cut -c-3)"
[ $API -lt 26 ] && DYNLIB=false
[ -z $DYNLIB ] && DYNLIB=false
[ -z $PARTOVER ] && PARTOVER=false
[ -z $SYSTEM_ROOT ] && SYSTEM_ROOT=$SYSTEM_AS_ROOT
[ -z $SERVICED ] && SERVICED=$NVBASE/service.d
[ -z $POSTFSDATAD ] && POSTFSDATAD=$NVBASE/post-fs-data.d
INFO=$NVBASE/modules/.$MODID-files
if $KSU; then
  MAGISKTMP="/mnt"
  ORIGDIR="$MAGISKTMP/mirror"
  # Nothing in ASB reads through $ORIGDIR. On YukiSU the global /mnt also holds Kagami's
  # mirror storage (/mnt/<random>), so the template's rw/ro remount of /mnt is not done there.
  [ "${ASB_PROVIDER:-}" = yukisu ] || mount_mirrors
elif [ "$(magisk --path 2>/dev/null)" ]; then
  if [ $MAGISK_VER_CODE -ge 27000 ]; then
    if [ -z $MAGISKTMP ]; then
      [ -d /sbin ] && MAGISKTMP=/sbin || MAGISKTMP=/debug_ramdisk
    fi
    ORIGDIR="$MAGISKTMP/mirror"
    mount_mirrors
  else
    ORIGDIR="$(magisk --path 2>/dev/null)/.magisk/mirror"
  fi
elif [ "$(echo $MAGISKTMP | awk -F/ '{ print $NF}')" == ".magisk" ]; then
  ORIGDIR="$MAGISKTMP/mirror"
else
  ORIGDIR="$MAGISKTMP/.magisk/mirror"
fi

if $DYNLIB; then
  LIBPATCH="\/vendor"
  LIBDIR=/system/vendor
else
  LIBPATCH="\/system"
  LIBDIR=/system
fi

EXTRAPART=true
mkdir -p $MODPATH/tools/$MAGISK_VER
if $KSU || [ "$(find $MODPATH/tools -maxdepth 1 -type d -iname "*kitsune*")" ] || [ "$(find $MODPATH/tools -maxdepth 1 -type d -iname "*delta*")" ]; then
  EXTRAPART=true
elif ! $PARTOVER; then
  unset PARTITIONS
fi

if ! $BOOTMODE; then
  ui_print "- Only uninstall is supported in recovery"
  ui_print "  Uninstalling!"
  touch $MODPATH/remove
  [ -s $INFO ] && install_script $MODPATH/uninstall.sh || rm -f $INFO $MODPATH/uninstall.sh
  recovery_cleanup
  cleanup
  rm -rf $NVBASE/modules_update/$MODID $TMPDIR 2>/dev/null
  exit 0
fi

# Quiet unless tracing: the file-by-file listing was 150 lines of "inflating: ..." in the
# install log. Errors still reach stderr either way.
if [ "${ASB_INSTALL_TRACE:-0}" = "1" ]; then
  unzip -o "$ZIPFILE" -x 'META-INF/*' 'common/functions.sh' -d $MODPATH >&2
else
  unzip -qo "$ZIPFILE" -x 'META-INF/*' 'common/functions.sh' -d $MODPATH >&2
fi
[ -f "$MODPATH/common/addon.tar.xz" ] && tar -xf $MODPATH/common/addon.tar.xz -C $MODPATH/common 2>/dev/null

if [ "$(ls -A $MODPATH/common/addon/*/install.sh 2>/dev/null)" ]; then
  for i in $MODPATH/common/addon/*/install.sh; do
    . $i
  done
fi

if [ -f $INFO ]; then
  while read LINE; do
    [ -z "$LINE" ] && continue
    if [ "$(echo -n $LINE | tail -c 1)" == "~" ]; then
      continue
    elif [ -f "$LINE~" ]; then
      mv -f $LINE~ $LINE
    else
      rm -f $LINE
      while true; do
        LINE=$(dirname "$LINE" 2>/dev/null)
        [ -z "$LINE" ] && break 1
        [ "$(ls -A $LINE 2>/dev/null)" ] && break 1 || rm -rf $LINE
      done
    fi
  done < $INFO
  rm -f $INFO
fi

[ -f "$MODPATH/common/install.sh" ] && . $MODPATH/common/install.sh

for i in $(find $MODPATH -type f -name "*.sh" -o -name "*.prop" -o -name "*.rule"); do
  [ -f $i ] && { sed -i"" -e "/^#/d" -e "/^ *$/d" $i; [ "$(tail -1 $i)" ] && echo "" >> $i; } || continue
  case $i in
    "$MODPATH/boot-completed.sh") install_script -b $i;;
    "$MODPATH/service.sh") install_script -l $i;;
    "$MODPATH/post-fs-data.sh") install_script -p $i;;
    "$MODPATH/uninstall.sh") if [ -s $INFO ] || [ "$(head -n1 $MODPATH/uninstall.sh)" != "# Don't modify anything after this" ]; then
                               cp -f $MODPATH/uninstall.sh $MODPATH/$MODID-uninstall.sh
                               sed -i"" "1i[ -d \"\$MODPATH\" ] && exit 0" $MODPATH/$MODID-uninstall.sh
                               echo 'rm -f $0' >> $MODPATH/$MODID-uninstall.sh
                               install_script -l $MODPATH/$MODID-uninstall.sh
                               rm -f $MODPATH/$MODID-uninstall.sh
                               install_script $MODPATH/uninstall.sh
                             else
                               rm -f $INFO $MODPATH/uninstall.sh
                             fi;;
  esac
done

$IS64BIT || for i in $(find $MODPATH/system -type d -name "lib64"); do rm -rf $i 2>/dev/null; done
[ -d "/system/priv-app" ] || mv -f $MODPATH/system/priv-app $MODPATH/system/app 2>/dev/null
[ -d "/system/xbin" ] || mv -f $MODPATH/system/xbin $MODPATH/system/bin 2>/dev/null
if $DYNLIB; then
  for FILE in $(find $MODPATH/system/lib* -type f 2>/dev/null | sed "s|$MODPATH/system/||"); do
    [ -s $MODPATH/system/$FILE ] || continue
    case $FILE in
      lib*/modules/*) continue;;
    esac
    mkdir -p $(dirname $MODPATH/system/vendor/$FILE)
    mv -f $MODPATH/system/$FILE $MODPATH/system/vendor/$FILE
    [ "$(ls -A `dirname $MODPATH/system/$FILE`)" ] || rm -rf `dirname $MODPATH/system/$FILE`
  done

  toybox find $MODPATH/system/lib* -type d -empty -delete >/dev/null 2>&1
fi

set_perm_recursive $MODPATH 0 0 0755 0644
for i in /system/vendor /vendor /mi_ext /my_product /system/system_ext /system_ext /mi_ext/etc /my_product/etc /my_product/vendor/etc /system/system_ext/etc /system_ext/etc /mi_ext/app /my_product/app /system/system_ext/app /system_ext/app /system/vendor/app /vendor/app /system/vendor/etc /vendor/etc /system/odm/etc /odm/etc /system/vendor/odm/etc /vendor/odm/etc /system/vendor/overlay /vendor/overlay; do
  if [ -d "$MODPATH$i" ] && [ ! -L "$MODPATH$i" ]; then
    case $i in
      *"/vendor") set_perm_recursive $MODPATH$i 0 0 0755 0644 u:object_r:vendor_file:s0;;
      *"/app") set_perm_recursive $MODPATH$i 0 0 0755 0644 u:object_r:vendor_app_file:s0;;
      *"/overlay") set_perm_recursive $MODPATH$i 0 0 0755 0644 u:object_r:vendor_overlay_file:s0;;
      *"/etc") set_perm_recursive $MODPATH$i 0 2000 0755 0644 u:object_r:vendor_configs_file:s0;;
    esac
  fi
done
for i in $(find $MODPATH/system/vendor $MODPATH/vendor -type f -name *".apk" 2>/dev/null); do
  chcon u:object_r:vendor_app_file:s0 $i
done
[ -f $MODPATH/post-fs-data.sh ] && set_perm $MODPATH/post-fs-data.sh 0 0 0755
[ -f $MODPATH/service.sh ] && set_perm $MODPATH/service.sh 0 0 0755
[ -f $MODPATH/action.sh ] && set_perm $MODPATH/action.sh 0 0 0755
[ -f $MODPATH/apply_profile.sh ] && set_perm $MODPATH/apply_profile.sh 0 0 0755
[ -f $MODPATH/bin/asb ] && set_perm $MODPATH/bin/asb 0 0 0755
[ -f $MODPATH/common/profile_core.sh ] && set_perm $MODPATH/common/profile_core.sh 0 0 0755
[ -d $MODPATH/profiles ] && set_perm_recursive $MODPATH/profiles 0 0 0755 0644
set_permissions

cleanup
