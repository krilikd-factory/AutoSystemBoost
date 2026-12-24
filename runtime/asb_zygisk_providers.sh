#!/system/bin/sh
# ASB Zygisk provider registry (V66 test31): ONE read-only classifier for every caller - the
# parking decision (asb_zygisk_park.sh), the device page (asb_zygisk_info.sh), the Capability
# Passport, asbdiag and the WebUI. No timer, no write, no process scan, no secrets.
#
# Evidence, strongest first; nothing here is runtime proof (runtime_state stays
# not_runtime-discoverable unless a provider documents a read-only interface, none does yet):
#   exact        module.prop id + name match one provider (reviewed sources below)
#   family       a shared id (zygisksu: Zygisk Next / NeoZygisk / NyaZygisk, KriZygisk up to v4.8; rezygisk:
#                ReZygisk / BreZygisk) without a name that tells them apart
#   name_only    a known provider name under another id
#   path_marker  YukiSU's built-in YukiZygisk files under /data/adb/ksu (no module directory)
#   binary_only  bin/zygiskd* in a module without readable identity: provider-like, kind unknown
#
# Reviewed public sources (2026-11-29, full SHAs; a newer release may change any marker):
#   Zygisk Next  Dr-TSNG/ZygiskNext a638ed1d6a60f8cd732b07223a95fcadf7ec09f2 (module.yaml id/name)
#   NeoZygisk    JingMatrix/NeoZygisk cc0bbba7c2e0215b0f3fe1fb27e2ee88ade9e688 (moduleId/moduleName)
#   NyaZygisk    bily31/NyaZygisk-rootfix 469546ac531bc4c530a2ca21c7e9c7f15ea5d906 (a fork; the
#                original repository was not found; same id zygisksu, name NyaZygisk)
#   KriZygisk    krilikd-factory/KriZygisk cd14127ac236b597e05ba71c3d78e8bee406cd41 (ASB's own fork of
#                NeoZygisk via NyaZygisk; id krizygisk, up to v4.8 zygisksu; documents a read-only
#                status interface in its work directory, read by asb_zygisk_info.sh)
#   OnyxZygisk   OnyxZygisk/OnyxZygisk 88140aae2f948e4804fcb493ca0423dc9ebe0daf (onyxzygisk)
#   YukiZygisk   Rouyashiki/YukiZygisk 0ba2cce21cef76e3a21a20eb7346f755adbc0e55 (yukizygisk)
#   YukiSU       Rouyashiki/YukiSU 8beb0f775291f5e7ace966a3f3cc391691577c66 (ksud: lib/yukizygisk,
#                yukizygisk/; with YukiZygisk on it disables other Zygisk implementation modules)
#   ReZygisk     PerformanC/ReZygisk bfa54ef5bb55a3dfd43c6309db950ef1327a6553: its id/name come
#                from build files outside the reviewed tree; ASB keeps its earlier mapping
#                (id rezygisk, name ReZygisk). BreZygisk: no public source was found; name only.
#
# YukiSU's ksud stages its embedded YukiZygisk payload in /data/adb/ksu/lib/yukizygisk
# (userspace/ksud/src/core/assets.cpp ensure_yukizygisk) whenever the assets are embedded, so on
# YukiSU that directory exists next to the standalone YukiZygisk module too. A staged payload is
# not a second enabled provider: exactly one enabled module that the exact classifier names
# YukiZygisk (id yukizygisk, name YukiZygisk*), on a stack classified yukisu_lkm, beside that
# payload is coexistence_class=standalone_with_builtin_payload, the standalone module is the
# provider and the payload's activity is not claimed. Any other provider beside the payload
# (another family, name-only or family evidence, two modules, an unexpected root stack, a
# binary-only zygiskd) stays ambiguous and no_mutation.
#
# Parking decision (fail-safe): allow_unpark only for exactly one enabled provider identified by
# exact/family/name evidence, or Magisk's own Zygisk switched on; allow_park only after a
# complete enumeration proves no provider at all; everything else - ambiguous, unknown, binary
# only, YukiSU built-in (its enabled state is not readable here), a Zygisk module without a
# provider, an unreadable or partial scan - is no_mutation.
#
#   sh asb_zygisk_providers.sh [show]
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
MODS="${ASB_ZP_MODULES:-${MODDIR%/*}}"
ADB="${ASB_ZP_ADB:-/data/adb}"
ZP_SCHEMA=1

# Module names styled with Unicode "Mathematical Sans-Serif Bold" letters (ASB's own card is
# "-𝗔𝗦𝗕", KriZygisk's is "-𝗞𝗿𝗶𝗭𝘆𝗴𝗶𝘀𝗸") read as their plain letters. Byte-sequence substitutions, so
# no locale or multibyte-aware tool is needed.
_zp_unbold() { sed -e 's/𝗔/A/g' -e 's/𝗕/B/g' -e 's/𝗖/C/g' -e 's/𝗗/D/g' -e 's/𝗘/E/g' -e 's/𝗙/F/g' -e 's/𝗚/G/g' -e 's/𝗛/H/g' -e 's/𝗜/I/g' -e 's/𝗝/J/g' -e 's/𝗞/K/g' -e 's/𝗟/L/g' -e 's/𝗠/M/g' -e 's/𝗡/N/g' -e 's/𝗢/O/g' -e 's/𝗣/P/g' -e 's/𝗤/Q/g' -e 's/𝗥/R/g' -e 's/𝗦/S/g' -e 's/𝗧/T/g' -e 's/𝗨/U/g' -e 's/𝗩/V/g' -e 's/𝗪/W/g' -e 's/𝗫/X/g' -e 's/𝗬/Y/g' -e 's/𝗭/Z/g' -e 's/𝗮/a/g' -e 's/𝗯/b/g' -e 's/𝗰/c/g' -e 's/𝗱/d/g' -e 's/𝗲/e/g' -e 's/𝗳/f/g' -e 's/𝗴/g/g' -e 's/𝗵/h/g' -e 's/𝗶/i/g' -e 's/𝗷/j/g' -e 's/𝗸/k/g' -e 's/𝗹/l/g' -e 's/𝗺/m/g' -e 's/𝗻/n/g' -e 's/𝗼/o/g' -e 's/𝗽/p/g' -e 's/𝗾/q/g' -e 's/𝗿/r/g' -e 's/𝘀/s/g' -e 's/𝘁/t/g' -e 's/𝘂/u/g' -e 's/𝘃/v/g' -e 's/𝘄/w/g' -e 's/𝘅/x/g' -e 's/𝘆/y/g' -e 's/𝘇/z/g'; }
_zpn() { _zp_unbold | tr 'A-Z' 'a-z' | tr -d ' _\r-' | tr -cd 'a-z0-9.'; }
_zpv() { tr -d '\r' | tr -cd 'A-Za-z0-9._+() -' | cut -c1-40; }
# kind family display, from a normalized id and name; prints nothing for a non-provider
_zp_classify() {  # id name
  case "$1" in
    zygisksu)
      case "$2" in
        krizygisk*) echo 'krizygisk zygisksu exact' ;;
        nyazygisk*) echo 'nyazygisk zygisksu exact' ;;
        neozygisk*) echo 'neozygisk zygisksu exact' ;;
        zygisknext*) echo 'zygisk_next zygisksu exact' ;;
        *) echo 'ambiguous zygisksu family' ;;
      esac ;;
    rezygisk)
      case "$2" in
        brezygisk*) echo 'brezygisk rezygisk exact' ;;
        rezygisk*) echo 'rezygisk rezygisk exact' ;;
        *) echo 'ambiguous rezygisk family' ;;
      esac ;;
    # KriZygisk's own id (after v4.8). The family stays zygisksu: the same line of code and API.
    krizygisk) case "$2" in krizygisk*) echo 'krizygisk zygisksu exact' ;; *) echo 'krizygisk zygisksu family' ;; esac ;;
    onyxzygisk) case "$2" in onyxzygisk*) echo 'onyxzygisk onyxzygisk exact' ;; *) echo 'onyxzygisk onyxzygisk family' ;; esac ;;
    yukizygisk) case "$2" in yukizygisk*) echo 'yukizygisk yukizygisk_standalone exact' ;; *) echo 'yukizygisk yukizygisk_standalone family' ;; esac ;;
    *)
      case "$2" in
        krizygisk*) echo 'krizygisk zygisksu name_only' ;;
        nyazygisk*) echo 'nyazygisk zygisksu name_only' ;;
        neozygisk*) echo 'neozygisk zygisksu name_only' ;;
        zygisknext*) echo 'zygisk_next zygisksu name_only' ;;
        brezygisk*) echo 'brezygisk rezygisk name_only' ;;
        rezygisk*) echo 'rezygisk rezygisk name_only' ;;
        onyxzygisk*) echo 'onyxzygisk onyxzygisk name_only' ;;
        yukizygisk*) echo 'yukizygisk yukizygisk_standalone name_only' ;;
      esac ;;
  esac
}

# ZYGISK_ENABLED=1 is Magisk's word only on a Magisk (or not yet classified) root stack.
# YukiZygisk publishes the same variable into the KernelSU-family manager's own process
# (core.cpp, README "ZYGISK_ENABLED"), and everything the manager's WebUI starts inherits it:
# on YukiSU that read as a second, Magisk built-in provider and turned one enabled module into
# multiple_enabled_providers (field 30.11, enabled_count=1). Magisk's own setting still counts.
_zp_magisk_builtin() {  # root stack
  [ -n "${KSU:-}${APATCH:-}" ] && return 1
  case "${1:-unknown}" in magisk|unknown) [ "${ZYGISK_ENABLED:-}" = 1 ] && return 0 ;; esac
  command -v magisk >/dev/null 2>&1 || return 1
  magisk --sqlite "SELECT value FROM settings WHERE key='zygisk'" 2>/dev/null | grep -q 'value=1'
}

zp_registry() {
  _rs_lines=''; _en=0; _en_kind=''; _en_fam=''; _en_conf=''; _en_ver=''; _en_ev=''
  _inactive=0; _inactive_state=''; _binonly=0; _users=0; _scan=complete; _n=0
  if [ ! -d "$MODS" ] || [ ! -r "$MODS" ]; then _scan=unreadable; fi
  for _d in "$MODS"/*; do
    [ "$_scan" = complete ] || break
    [ -d "$_d" ] || continue
    [ "$_d" = "$MODDIR" ] && continue
    _n=$((_n + 1)); [ "$_n" -le 64 ] || { _scan=partial; break; }
    if [ -e "$_d/remove" ]; then _st=pending_remove; elif [ -e "$_d/disable" ]; then _st=disabled; else _st=enabled; fi
    _id=''; _nm=''; _ver=''
    if [ -e "$_d/module.prop" ]; then
      if [ -r "$_d/module.prop" ]; then
        _id="$(sed -n 's/^id=//p' "$_d/module.prop" 2>/dev/null | head -n 1 | _zpn)"
        _nm="$(sed -n 's/^name=//p' "$_d/module.prop" 2>/dev/null | head -n 1 | _zpn)"
        _ver="$(sed -n 's/^version=//p' "$_d/module.prop" 2>/dev/null | head -n 1 | _zpv)"
      else _scan=partial; fi
    fi
    _c="$(_zp_classify "$_id" "$_nm")"
    if [ -z "$_c" ]; then
      for _pb in "$_d/bin/zygiskd" "$_d/bin/zygiskd64" "$_d/bin/zygiskd32" "$_d"/bin/*/zygiskd; do
        [ -f "$_pb" ] && { _c='unknown other binary_only'; break; }
      done
    fi
    if [ -z "$_c" ]; then
      # Not a provider; a module that ships Zygisk libraries says some provider may be expected.
      if [ "$_st" = enabled ]; then for _pz in "$_d"/zygisk/*.so; do [ -f "$_pz" ] && { _users=$((_users + 1)); break; }; done; fi
      continue
    fi
    set -- $_c
    _base="${_d##*/}"
    _rs_lines="${_rs_lines}provider|$1|$2|$_st|${_ver:-unknown}|$3|module:$(printf '%s' "$_base" | tr -cd 'A-Za-z0-9._-' | cut -c1-40)
"
    if [ "$_st" = enabled ]; then
      if [ "$3" = binary_only ]; then _binonly=$((_binonly + 1)); continue; fi
      _en=$((_en + 1)); _en_kind="$1"; _en_fam="$2"; _en_conf="$3"; _en_ver="${_ver:-unknown}"; _en_ev="module:$(printf '%s' "$_base" | tr -cd 'A-Za-z0-9._-' | cut -c1-40)"
    else _inactive=$((_inactive + 1)); _inactive_state="$_st"; fi
  done
  # YukiSU built-in YukiZygisk lives in the root's own directory, not in a module.
  _yuki=0; { [ -d "$ADB/ksu/lib/yukizygisk" ] || [ -d "$ADB/ksu/yukizygisk" ]; } && _yuki=1
  _rk=0; _ra=0; _rm=0
  [ -d "$ADB/ksu" ] && _rk=1; [ -d "$ADB/ap" ] && _ra=1; { [ -d "$ADB/magisk" ] || command -v magisk >/dev/null 2>&1; } && _rm=1
  # V66 test31: the payload directory is not the root's identity. It stays in /data/adb/ksu
  # after a switch from YukiSU to another KernelSU fork (field 30.11: KernelSU Next + BreZygisk
  # read yukisu_lkm). YukiSU needs its own daemon's word: its ksud carries the yukizygisk staging
  # code; KernelSU Next is named only when its ksud names itself. Read-only, first match only.
  _ksud=''; for _kd in "$ADB/ksud" "$ADB/ksu/bin/ksud"; do [ -f "$_kd" ] && [ -r "$_kd" ] && { _ksud="$_kd"; break; }; done
  _ky=0; _kn=0
  if [ -n "$_ksud" ]; then
    grep -qa -m 1 'yukizygisk' "$_ksud" 2>/dev/null && _ky=1
    [ "$_ky" = 1 ] || { grep -qai -m 1 'kernelsu[ _-]next' "$_ksud" 2>/dev/null && _kn=1; }
  fi
  case "$_rk$_ra$_rm" in
    100)
      if [ "$_yuki" = 1 ] && [ "$_ky" = 1 ]; then ROOT_STACK=yukisu_lkm; ROOT_EVID=ksud_yukizygisk_marker+payload_path
      elif [ "$_kn" = 1 ]; then ROOT_STACK=kernelsu_next; ROOT_EVID=ksud_names_kernelsu_next
      else ROOT_STACK=kernelsu; ROOT_EVID=ksu_dir; fi
      [ "$_yuki" = 1 ] && [ "$_ky" = 0 ] && ROOT_EVID="${ROOT_EVID}+payload_path_without_yukisu_daemon" ;;
    010) ROOT_STACK=apatch; ROOT_EVID=ap_dir ;; 001) ROOT_STACK=magisk; ROOT_EVID=magisk_dir_or_binary ;;
    000) ROOT_STACK=unknown; ROOT_EVID=none ;; *) ROOT_STACK=ambiguous; ROOT_EVID=multiple_root_dirs ;;
  esac
  _mb=0; _zp_magisk_builtin "$ROOT_STACK" && _mb=1

  KIND=unknown; FAMILY=unknown; INSTALL=unknown; CONF=none; VER=unknown; EVID=none; INJ=unknown
  DECISION=no_mutation; REASON=''; COEX=none
  BUILTIN=absent; [ "$_yuki" = 1 ] && BUILTIN=present
  if [ "$_scan" != complete ]; then
    REASON="module_scan_$_scan"
  elif [ "$_en" -gt 1 ] || { [ "$_en" -ge 1 ] && [ "$_mb" = 1 ]; }; then
    KIND=ambiguous; FAMILY=unknown; INSTALL=ambiguous; REASON=multiple_enabled_providers; COEX=conflict
  elif [ "$_en" = 1 ] && [ "$_yuki" = 1 ] && [ "$_en_kind" = yukizygisk ] && [ "$_en_conf" = exact ] \
       && [ "$ROOT_STACK" = yukisu_lkm ] && [ "$_binonly" = 0 ]; then
    # The standalone YukiZygisk module beside YukiSU's own staged payload: one provider.
    KIND=yukizygisk; FAMILY=yukizygisk_standalone; INSTALL=present; CONF=exact; VER="$_en_ver"; EVID="$_en_ev"
    COEX=standalone_with_builtin_payload; REASON=one_enabled_provider_with_builtin_payload; DECISION=allow_unpark
  elif [ "$_en" = 1 ] && [ "$_yuki" = 1 ] && [ "$_binonly" = 0 ] && [ "$ROOT_STACK" = kernelsu_next ] \
       && [ "$_en_kind" != ambiguous ]; then
    # test49 (experimental): the root's own daemon names itself KernelSU Next and carries no
    # YukiZygisk staging code, so nothing loads the payload left in ksu/lib after a switch from
    # YukiSU (owner 04.12: KRILIKD + KernelSU Next + KriZygisk). The files are inert: one provider,
    # parking allowed. A plain "kernelsu" read (daemon unreadable or unnamed) stays unproven.
    KIND="$_en_kind"; FAMILY="$_en_fam"; INSTALL=present; CONF="$_en_conf"; VER="$_en_ver"; EVID="$_en_ev"
    REASON=one_enabled_provider_stale_payload_inert; COEX=stale_payload_inert; DECISION=allow_unpark
  elif [ "$_en" = 1 ] && [ "$_yuki" = 1 ] && [ "$_binonly" = 0 ]; then
    # ONE identified module provider beside a staged payload whose coexistence is not proven
    # (another family, or YukiZygisk on a root that is not proven YukiSU). It is one provider,
    # not "multiple enabled"; nothing is moved until the coexistence is proven.
    KIND="$_en_kind"; FAMILY="$_en_fam"; INSTALL=present; CONF="$_en_conf"; VER="$_en_ver"; EVID="$_en_ev"
    [ "$KIND" = ambiguous ] && KIND=unknown
    REASON=single_enabled_with_unproven_builtin_payload; COEX=unproven
  elif [ "$_en" -ge 1 ] && [ "$_yuki" = 1 ]; then
    # A provider plus an unidentified zygiskd beside the payload.
    KIND=ambiguous; FAMILY=unknown; INSTALL=ambiguous; REASON=provider_beside_builtin_payload_unproven; COEX=conflict
  elif [ "$_en" = 1 ]; then
    KIND="$_en_kind"; FAMILY="$_en_fam"; INSTALL=present; CONF="$_en_conf"; VER="$_en_ver"; EVID="$_en_ev"
    # A shared id without a telling name proves that SOME provider of that family is enabled
    # (every one of them serves the standard API), not which: kind unknown, family known.
    if [ "$KIND" = ambiguous ]; then KIND=unknown; REASON="shared_id_${FAMILY}_without_name"; else REASON=one_enabled_provider; fi
    DECISION=allow_unpark
    [ "$_binonly" -gt 0 ] && { DECISION=no_mutation; KIND=ambiguous; INSTALL=ambiguous; REASON=provider_plus_unidentified_zygiskd; }
  elif [ "$_yuki" = 1 ] && [ "$ROOT_STACK" != yukisu_lkm ]; then
    # Payload files without the YukiSU daemon (left over after a root switch, or unreadable):
    # no provider is claimed, nothing moves.
    REASON=staged_payload_without_yukisu_daemon; COEX=unproven
  elif [ "$_yuki" = 1 ]; then
    KIND=yukizygisk; FAMILY=yukisu_builtin; INSTALL=present; CONF=path_marker; EVID='path:ksu/lib/yukizygisk|ksu/yukizygisk'; INJ=kernel
    REASON=yukisu_builtin_enabled_state_not_readable; COEX=builtin_only
  elif [ "$_mb" = 1 ]; then
    KIND=magisk_builtin; FAMILY=magisk_builtin; INSTALL=present; CONF=exact; EVID='magisk:settings.zygisk=1'; DECISION=allow_unpark; REASON=magisk_zygisk_on
  elif [ "$_binonly" -gt 0 ]; then
    REASON=unidentified_zygiskd_only; CONF=binary_only
  elif [ "$_users" -gt 0 ]; then
    REASON=zygisk_module_without_known_provider
  elif [ "$_inactive" -gt 0 ]; then
    INSTALL="$_inactive_state"; [ "$_inactive" -gt 1 ] && INSTALL=disabled
    DECISION=allow_park; REASON=no_enabled_provider
  else
    INSTALL=absent; DECISION=allow_park; REASON=no_provider_after_full_scan
  fi
  [ -n "$REASON" ] || REASON=unknown
}

zp_display() {
  case "$1" in
    krizygisk) echo KriZygisk ;; nyazygisk) echo NyaZygisk ;; neozygisk) echo NeoZygisk ;; zygisk_next) echo 'Zygisk Next' ;;
    rezygisk) echo ReZygisk ;; brezygisk) echo BreZygisk ;; onyxzygisk) echo OnyxZygisk ;; yukizygisk) echo YukiZygisk ;;
    magisk_builtin) echo 'Magisk Zygisk' ;; ambiguous) echo ambiguous ;; *) echo unknown ;;
  esac
}

zp_show() {
  zp_registry
  echo "registry_schema=$ZP_SCHEMA"
  echo "provider_kind=$KIND"
  echo "provider_family=$FAMILY"
  echo "provider_display=$(zp_display "$KIND")"
  echo "provider_version=$VER"
  echo "install_state=$INSTALL"
  echo "runtime_state=not_runtime-discoverable"
  echo "injection_model=$INJ"
  echo "root_stack=$ROOT_STACK"
  # Directory layout only: a classification by the registry, not the root daemon's own word.
  echo "root_stack_evidence=${ROOT_EVID:-none}"
  echo "zygisk_api=unknown"
  echo "observer_state=not_probed"
  echo "evidence=$EVID"
  echo "confidence=$CONF"
  echo "module_scan=$_scan"
  echo "enabled_providers=$_en"
  # Additive (schema 1 readers ignore them): the module count above never includes the
  # built-in payload, which is reported on its own and is not runtime evidence.
  echo "enabled_module_provider_count=$_en"
  echo "builtin_payload_state=$BUILTIN"
  echo "coexistence_class=$COEX"
  echo "identity_confidence=$CONF"
  case "$COEX" in conflict|unproven) echo "conflict_reason=$REASON" ;; *) [ "$_scan" = complete ] && echo "conflict_reason=none" || echo "conflict_reason=$REASON" ;; esac
  echo "zygisk_modules_without_provider=$( [ "$_en" = 0 ] && [ "$_mb" = 0 ] && [ "$_yuki" = 0 ] && echo "$_users" || echo 0)"
  echo "parking_decision=$DECISION"
  echo "parking_reason=$REASON"
  printf '%s' "$_rs_lines"
}

# Sourced by other scripts for the functions; run directly for the report.
case "${0##*/}" in
  asb_zygisk_providers.sh) case "${1:-show}" in show) zp_show ;; *) echo 'usage: asb_zygisk_providers.sh [show]' >&2; exit 2 ;; esac ;;
esac
