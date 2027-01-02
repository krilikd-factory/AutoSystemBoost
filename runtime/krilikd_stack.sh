#!/system/bin/sh
# krilikd_stack.sh - which parts of the KRILIKD FACTORY stack are on this phone and who owns what.
# Run it (sh krilikd_stack.sh), do not source it. Read-only: file reads by shell built-ins, it
# writes nothing and starts no service. Prints key=value lines, contract 1 (docs/stack/STACK.md).
# The original is KRILIKD-KERNEL docs/stack/krilikd_stack.sh; every module ships an identical
# copy, so each works alone and needs no other module to know its neighbours.
A="${KS_ADB:-/data/adb}"; S="${KS_SYS:-/sys}"; M="$A/modules"; U="$A/modules_update"

# get FILE KEY -> V: the first value of the key; anything but plain printable text is dropped.
get() {
  V=
  [ -r "$1" ] || return 1
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in "$2="*) V="${l#*=}"; break ;; esac
  done < "$1"
  case "$V" in *[!A-Za-z0-9._+'() '-]*) V= ;; esac
}
# st ID -> T: absent | pending (first boot still to come) | removing | disabled | enabled.
st() {
  T=absent
  if [ -f "$M/$1/module.prop" ]; then
    T=enabled
    if [ -e "$M/$1/remove" ]; then T=removing
    elif [ -e "$M/$1/disable" ]; then T=disabled
    elif [ -e "$M/$1/update" ] && [ ! -e "$M/$1/post-fs-data.sh" ]; then T=pending; fi
  elif [ -f "$U/$1/module.prop" ]; then T=pending; fi
  case "$T" in removing|pending) R=1 ;; esac
  [ ! -e "$M/$1/update" ] || R=1
}
# part KEY ID: the lines of one module.
part() {
  st "$2"; echo "$1.state=$T"
  [ "$T" != absent ] || return 0
  p="$M/$2/module.prop"; [ -f "$p" ] || p="$U/$2/module.prop"
  echo "$1.id=$2"; get "$p" version; echo "$1.version=$V"; get "$p" versionCode; echo "$1.code=$V"
}
note() { N="$N${N:+ }$1"; }
# KriZygisk up to v4.8 was installed as zygisksu, an id other projects use too.
is_kz() { while IFS= read -r l || [ -n "$l" ]; do case "$l" in updateJson=*/KriZygisk/*) return 0 ;; esac; done < "$1"; return 1; }

R=0; N=
echo contract=1

# The kernel: /sys/kernel/krilikd/caps, trusted by the rules of docs/krilikd-caps.md.
c="$S/kernel/krilikd/caps"; k=absent; tok=; id=
if [ -r "$c" ]; then
  k=untrusted; get "$c" contract; kc="$V"; get "$c" stack_id; id="$V"; get "$c" tokens; tok="$V"
  case "$id" in
    unknown) i=1 ;;
    k-*) i=0; h="${id#k-}"; [ "${#h}" = 12 ] && case "$h" in *[!0-9a-f]*) ;; *) i=1 ;; esac ;;
    *) i=0 ;;
  esac
  if [ "$kc" = 1 ] && [ "$i" = 1 ]; then k=enabled; else tok=; id=; fi
fi
echo "kernel.state=$k"
[ "$k" != enabled ] || { echo "kernel.tokens=$tok"; echo "kernel.stack_id=$id"; }
susfs=unknown
[ "$k" != enabled ] || case " $tok " in *' SUSFS '*) susfs=kernel ;; *) susfs=none ;; esac
echo "susfs=$susfs"

ks=krisusfs; st krisusfs; a="$T"; st krisufs; b="$T"
[ "$a" != absent ] || [ "$b" = absent ] || ks=krisufs
[ "$a$b" != enabledenabled ] || note krisusfs_twice
kz=krizygisk; st krizygisk
if [ "$T" = absent ] && [ -r "$M/zygisksu/module.prop" ] && is_kz "$M/zygisksu/module.prop"; then kz=zygisksu; fi
part krisusfs "$ks"; su="$T"
part krizygisk "$kz"; zs="$T"
part krintegrity krintegrity; ki="$T"
part asb AutoSystemBoost; as="$T"

# Every enabled Zygisk implementation; more than one is a conflict.
z=; n=0
for i in krizygisk zygisksu rezygisk onyxzygisk yukizygisk; do
  st "$i"; [ "$T" = enabled ] || continue
  n=$((n + 1)); [ "$i" != "$kz" ] || i=krizygisk
  z="$z${z:+ }$i"
done
# Magisk's own Zygisk is a setting in its database, which this reader does not open.
[ -n "$z" ] || { z=none; [ ! -d "$A/magisk" ] || z=unknown; }
echo "zygisk=$z"
[ "$n" -le 1 ] || note two_zygisk
[ "$ki$z" != enablednone ] || note no_zygisk
[ "$su$susfs" != enablednone ] || note no_susfs

# One owner per surface, the rules the modules themselves follow.
pr=; o=none; [ "$su" != enabled ] || o=krisusfs
for i in playintegrityfork specter krintegrity; do [ -d "$M/$i" ] && [ ! -f "$M/$i/disable" ] && pr="$i"; done
echo "owner.props=${pr:-$o}"
um="$o"
# kernel_umount as a whole word of managedFeatures, as KriSUSFS feature_owner() reads it.
if [ "$zs" = enabled ]; then
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in managedFeatures=kernel_umount|managedFeatures=kernel_umount[!a-z_]*|managedFeatures=*[!a-z_]kernel_umount|managedFeatures=*[!a-z_]kernel_umount[!a-z_]*) um=krizygisk ;; esac
  done < "$M/$kz/module.prop"
fi
echo "owner.unmount=$um"
ph="$o"; [ "$as" != enabled ] || ph=asb
echo "owner.phantom_limit=$ph"
echo "reboot=$R"
echo "notes=$N"
