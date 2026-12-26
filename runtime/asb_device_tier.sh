#!/system/bin/sh
# Capability tier gate for model-specific ASB packs.
#
# Unknown devices are deliberately Tier 0: generic governor telemetry is safe,
# but vendor property mutations (domain=properties), camera/audio overlays and
# carrier changes are not applied until a pack was verified for the exact current
# build fingerprint. A validated pack may list more than one domain, one per line.

asb_device_tier_file="/data/adb/asb/device_pack_verified"

# The fingerprint as a hiding module shows it: such a module turns userdebug into user and
# test-keys into release-keys, and it may do so only after ASB has saved or first read the value.
# The build itself (device, version, incremental) is still compared in full.
asb_fp_plain() {
  _afp="$1"
  case "$_afp" in *userdebug*) _afp="${_afp%%userdebug*}user${_afp#*userdebug}" ;; esac
  case "$_afp" in *test-keys*) _afp="${_afp%%test-keys*}release-keys${_afp#*test-keys}" ;; esac
  printf '%s\n' "$_afp"
}

asb_device_pack_allows() {
  _domain="$1"
  [ -r "$asb_device_tier_file" ] || return 1
  _fp="$(getprop ro.build.fingerprint 2>/dev/null)"
  [ -n "$_fp" ] || return 1
  grep -Fqx "fingerprint=$_fp" "$asb_device_tier_file" 2>/dev/null \
    || [ "$(asb_fp_plain "$(sed -n 's/^fingerprint=//p' "$asb_device_tier_file" 2>/dev/null | head -n 1)")" = "$(asb_fp_plain "$_fp")" ] \
    || return 1
  grep -Fqx "tier=validated" "$asb_device_tier_file" 2>/dev/null || return 1
  grep -Fqx "domain=$_domain" "$asb_device_tier_file" 2>/dev/null
}

asb_device_tier_name() {
  if asb_device_pack_allows "$1"; then
    echo "validated"
  else
    echo "generic"
  fi
}
