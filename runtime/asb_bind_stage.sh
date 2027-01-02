#!/system/bin/sh
# Patched copies of ROM files that ASB binds over the originals: the refresh-rate table (ltpo)
# and the multimedia feedback list (mmfeed).
#
# Sourced by the installer and by the two bind owners, so the patch made at install time and
# the one made again after a system update cannot drift apart. $1 is always the state
# directory or the kind; nothing here mounts or unmounts.
#
# A payload is a full copy of one ROM's file. <kind>_bind.base records which: "rom=" is the
# build it was taken on, "sum=" the checksum of the stock file. The build is the cheap test on
# every boot. The checksum decides when the build differs, because a system update often leaves
# the file as it was, and because other modules change the build properties.

asb_bind_rom() {
  _br=""
  for _br_p in ro.build.fingerprint ro.odm.build.fingerprint ro.build.display.id ro.build.version.ota; do
    _br_v="$(getprop "$_br_p" 2>/dev/null)"
    [ -n "$_br_v" ] && _br="$_br|$_br_v"
  done
  printf '%s' "$_br"
}

asb_bind_sum() { cksum < "$1" 2>/dev/null | awk '{ print $1 "-" $2 }'; }

# $1 = state dir, $2 = kind, $3 = the unbound stock file
asb_bind_base_write() {
  _bw="$1/${2}_bind.base"; _bw_sum="$(asb_bind_sum "$3")"
  [ -n "$_bw_sum" ] || { rm -f "$_bw" 2>/dev/null; return 1; }
  printf 'rom=%s\nsum=%s\n' "$(asb_bind_rom)" "$_bw_sum" > "$_bw.new" 2>/dev/null && mv -f "$_bw.new" "$_bw" 2>/dev/null
}

# Patch a copy of $2 into $3. $1 = kind.
# 0 = done, 1 = the file already is what the patch would make it, 2 = not a file we know how
# to patch, 3 = could not write. $3 is only touched on 0.
asb_bind_stage() {
  _bs="$3.new"
  mkdir -p "$(dirname "$3")" 2>/dev/null || return 3
  cp -f "$2" "$_bs" 2>/dev/null || { rm -f "$_bs" 2>/dev/null; return 3; }
  case "$1" in
    ltpo)   _asb_patch_ltpo "$_bs" "$2" ;;
    mmfeed) _asb_patch_mmfeed "$_bs" ;;
    *)      false ;;
  esac
  _bs_rc=$?
  [ "$_bs_rc" = 0 ] || { rm -f "$_bs" 2>/dev/null; return "$_bs_rc"; }
  chmod 0644 "$_bs" 2>/dev/null
  _bs_ctx="$(ls -Zd "$2" 2>/dev/null | awk '{print $1}')"
  case "$_bs_ctx" in
    ?*:?*:?*:?*) chcon "$_bs_ctx" "$_bs" 2>/dev/null || true ;;
  esac
  mv -f "$_bs" "$3" 2>/dev/null || { rm -f "$_bs" 2>/dev/null; return 3; }
}

_asb_patch_ltpo() { # $1 = copy to patch, $2 = stock file
  # Flip only the switches this table actually carries: a flag absent from the file is
  # one this display stack does not implement, and adding it would be the static-table
  # mistake all over again. Direction one turns panel power-saving paths ON where the
  # OEM left them off; the list is grown from real stock tables (OP15 verified), never
  # from a foreign file. Direction two turns the display stack's own telemetry OFF -
  # those flags feed only logging/collection paths (VRR info records, histogram data,
  # big-data and shader cache-miss upload), so cutting them is free battery with zero
  # rendering impact. mvt/touch_frame_change are deliberately untouched: they reshape
  # the render pipeline and the touch boost, which is a power/feel trade, not a win.
  _lt_n=0
  for _lt_flag in hw_enable sw_enable adfr_enable touch_idle darkmode_enable \
                  deferred_mode_change normalized_minfps cvt frtc pdfr \
                  refreshrate_director histogram_enable feature_hybrid_acc \
                  stablize_enable limit_fps_when_app_exit; do
    if grep -q "\"$_lt_flag\"[[:space:]]*:[[:space:]]*false" "$1" 2>/dev/null; then
      sed -i "s/\"$_lt_flag\"[[:space:]]*:[[:space:]]*false/\"$_lt_flag\": true/g" "$1" 2>/dev/null || continue
      _lt_n=$((_lt_n + 1))
    fi
  done
  for _lt_flag in vrr_info_record hist_data_enable big_data re_cache_miss \
                  collect_re_shader_param; do
    if grep -q "\"$_lt_flag\"[[:space:]]*:[[:space:]]*true" "$1" 2>/dev/null; then
      sed -i "s/\"$_lt_flag\"[[:space:]]*:[[:space:]]*true/\"$_lt_flag\": false/g" "$1" 2>/dev/null || continue
      _lt_n=$((_lt_n + 1))
    fi
  done
  # Everything was already enabled (or nothing patchable) - binding an identical file
  # would be a mount with no effect.
  [ "$_lt_n" -gt 0 ] && ! cmp -s "$1" "$2" 2>/dev/null || return 1
  # Fail-closed JSON sanity, same rule as the overlay guard: an unbalanced patched
  # table must never reach a bind mount in front of the display service.
  _lt_open="$(tr -cd '{' < "$1" 2>/dev/null | wc -c)"
  _lt_close="$(tr -cd '}' < "$1" 2>/dev/null | wc -c)"
  [ "${_lt_open:-0}" = "${_lt_close:-1}" ] && [ "${_lt_open:-0}" -gt 0 ] 2>/dev/null || return 2
}

_asb_patch_mmfeed() { # $1 = copy to patch
  # Unknown format: without exactly one isOpen tag we do not know what we are holding,
  # and fail-closed means leaving it alone.
  [ "$(grep -c '<isOpen>' "$1" 2>/dev/null)" = "1" ] || return 2
  grep -q '<isOpen>[[:space:]]*true[[:space:]]*</isOpen>' "$1" 2>/dev/null || return 1
  sed -i 's|<isOpen>[[:space:]]*true[[:space:]]*</isOpen>|<isOpen>false</isOpen>|' "$1" 2>/dev/null || return 3
  # The patch must change exactly the isOpen line and keep the filter-conf root intact,
  # otherwise the payload must never reach a bind mount.
  [ "$(grep -c '<isOpen>' "$1" 2>/dev/null)" = "1" ] \
    && grep -q '<isOpen>false</isOpen>' "$1" 2>/dev/null \
    && grep -q '<filter-conf>' "$1" 2>/dev/null \
    && grep -q '</filter-conf>' "$1" 2>/dev/null || return 2
}

# May the payload in the manifest go in front of the file that is there now?
# $1 = state dir, $2 = kind. On 1, asb_bind_why says why not.
asb_bind_base_ok() {
  asb_bind_why=""
  IFS='|' read -r _bo_t _bo_p < "$1/${2}_bind_manifest.txt" 2>/dev/null || return 0
  _bo_f="$1/${2}_bind.base"
  if [ -f "$_bo_f" ]; then
    _bo_rom="$(sed -n 's/^rom=//p' "$_bo_f" 2>/dev/null)"
    [ -n "$_bo_rom" ] && [ "$_bo_rom" = "$(asb_bind_rom)" ] && return 0
    # Bound already in this boot: the live path is the payload and was judged before.
    cmp -s "$_bo_t" "$_bo_p" 2>/dev/null && return 0
    _bo_sum="$(asb_bind_sum "$_bo_t")"
    [ -z "$_bo_sum" ] || [ "$_bo_sum" = "$(sed -n 's/^sum=//p' "$_bo_f" 2>/dev/null)" ] && return 0
    asb_bind_why=rom_changed
    return 1
  fi
  cmp -s "$_bo_t" "$_bo_p" 2>/dev/null && return 0
  # A payload from a version that kept no record. The stock file is in view now, so patch it
  # again: the same result proves the payload belongs to this ROM.
  asb_bind_stage "$2" "$_bo_t" "$_bo_p.chk"
  if [ $? = 0 ] && cmp -s "$_bo_p.chk" "$_bo_p" 2>/dev/null; then
    rm -f "$_bo_p.chk" 2>/dev/null
    asb_bind_base_write "$1" "$2" "$_bo_t"
    return 0
  fi
  rm -f "$_bo_p.chk" 2>/dev/null
  asb_bind_why=rom_unknown
  return 1
}

# After boot_completed: a payload that does not belong to this ROM is made again from the
# stock file in view. It is bound from the next boot on. Prints what was done.
asb_bind_restage() { # $1 = state dir, $2 = kind
  [ -f "$1/${2}_bind_manifest.txt" ] && [ ! -f "$1/vendor_overlay_blocked" ] || return 0
  asb_bind_base_ok "$1" "$2" && return 0
  [ -s "$_bo_t" ] && [ -n "$_bo_p" ] || return 0
  asb_bind_stage "$2" "$_bo_t" "$_bo_p"
  case $? in
    0) asb_bind_base_write "$1" "$2" "$_bo_t"
       echo 'ready' > "$1/${2}_state" 2>/dev/null
       echo "result=restaged reason=$asb_bind_why" ;;
    1) asb_bind_drop "$1" "$2" already; echo 'result=dropped reason=nothing_to_patch' ;;
    2) asb_bind_drop "$1" "$2" invalid; echo 'result=dropped reason=unknown_format' ;;
  esac
}

# The NoMount rule of a bind owner with bind_scope=1 goes before its payload: root reads through
# it as well, and a payload deleted under the rule reads as a missing file. $3 = target, when the
# manifest may already be gone.
asb_bind_rule_drop() { # $1 = state dir, $2 = kind [, $3 = target]
  [ -f "$1/${2}_bind.scoped" ] || return 0
  _rr_t="${3:-}"
  [ -n "$_rr_t" ] || IFS='|' read -r _rr_t _rr_p < "$1/${2}_bind_manifest.txt" 2>/dev/null
  for _rr_c in "${ASB_NM:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/nm" "${ASB_ADB_DIR:-/data/adb}/ap/bin/nm"; do
    [ -n "$_rr_t" ] && [ -n "$_rr_c" ] && [ -x "$_rr_c" ] && "$_rr_c" version >/dev/null 2>&1 || continue
    "$_rr_c" rule del --uid-range 0-9999 "$_rr_t" >/dev/null 2>&1
    break
  done
  rm -f "$1/${2}_bind.scoped" 2>/dev/null
  return 0
}

asb_bind_drop() { # $1 = state dir, $2 = kind, $3 = state word
  asb_bind_rule_drop "$1" "$2"
  rm -f "$1/${2}_bind_manifest.txt" "$1/${2}_bind.base" 2>/dev/null
  rm -rf "$1/${2}_patched" 2>/dev/null
  echo "$3" > "$1/${2}_state" 2>/dev/null
}
