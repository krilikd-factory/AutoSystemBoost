#!/system/bin/sh
# ASB Capability Passport (Evolution Engine): what this device stack exposes, read-only and on
# demand (the Evolution page, asbdiag, the Executor's Safety Gate). No timer, no write.
#
# A device is its actual stack, not its marketing name: CPU clusters and their policies, GPU,
# ROM/SDK, kernel, thermal zones, memory, network algorithms, the Zygisk provider, the memory
# bus the Smart lab owns, and ASB's own build. Missing read-only evidence is reported as
# not_exposed, not_runtime-discoverable or readback_unavailable - never as "unsupported", and
# never replaced by a typical value. Nothing here names an account, a serial, a network or the
# content of an app; identifying build strings appear only as opaque hashes.
#
# Generations (opaque, stable across boots): stack_gen (CPU layout + platform + SDK + ROM
# family), rom_gen (build fingerprint), kernel_gen (kernel release/version and the KRILIKD stack
# id, read past a uname spoof), cap_gen (every static capability line below). A Champion is keyed
# to them: a different stack never inherits one.
#
#   sh asb_passport.sh [show|gen]
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
SYS="${ASB_PP_SYS:-/sys}"
PROC="${ASB_PP_PROC:-/proc}"
DEVA="${ASB_PP_DEV:-/dev/.asb}"
LAB="${ASB_EVO_LAB:-$DEVA/smart_lab.txt}"
ADB="${ASB_PP_ADB:-/data/adb}"
MANIFEST="${ASB_EVO_MANIFEST:-$MODDIR/release-manifest.json}"

_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -c1-64; else cksum | tr -c '0-9\n' ' ' | awk '{ printf "ck%s\n", $1 }'; fi; }
_h() { _sha | cut -c1-12; }
_rd() { [ -r "$1" ] && head -c 256 "$1" 2>/dev/null | tr -d '\r' | head -n 1 | tr -cd 'A-Za-z0-9_.,:;+=%/ ()[]-'; }
_prop() { getprop "$1" 2>/dev/null | tr -cd 'A-Za-z0-9_.,:+=/-' | cut -c1-64; }
_kv() { printf '%s=%s\n' "$1" "${2:-not_exposed}"; }
# The running kernel, not what a uname spoof answers.
ASB_PROC_VERSION="${ASB_PROC_VERSION:-$PROC/version}"; ASB_KRILIKD_CAPS="${ASB_KRILIKD_CAPS:-$SYS/kernel/krilikd/caps}"
if [ -r "$MODDIR/runtime/asb_kernel_id.sh" ]; then . "$MODDIR/runtime/asb_kernel_id.sh"; asb_kernel_read
else AK_REL="$(uname -r 2>/dev/null)"; AK_VER="$(uname -v 2>/dev/null)"; AK_STACK=''; fi

_collect() {
  echo 'pp_version=1'
  # CPU: one line per cpufreq policy (cluster), static limits only.
  _np=0
  for p in "$SYS"/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    _np=$((_np + 1))
    printf 'cpu_policy|%s|cpus=%s|min=%s|max=%s|gov=%s|govs=%s\n' "${p##*/}" "$(_rd "$p/related_cpus" | tr ' ' ',')" \
      "$(_rd "$p/cpuinfo_min_freq")" "$(_rd "$p/cpuinfo_max_freq")" "$(_rd "$p/scaling_governor")" \
      "$(_rd "$p/scaling_available_governors" | wc -w | tr -d ' ')"
  done
  _kv cpu_policies "$([ "$_np" -gt 0 ] && echo "$_np")"
  _cap="$(for c in "$SYS"/devices/system/cpu/cpu[0-9]*; do _rd "$c/cpu_capacity"; done | grep -v '^$' | tr '\n' ',' | sed 's/,$//')"
  _kv cpu_capacity "$_cap"
  # Scheduler features live in debugfs, which is not read: not runtime-discoverable here.
  _kv sched_features not_runtime-discoverable
  _kv sched_util_clamp "$([ -r "$PROC/sys/kernel/sched_util_clamp_min" ] && echo exposed)"
  # GPU.
  if [ -d "$SYS/class/kgsl/kgsl-3d0" ]; then _kv gpu kgsl; _kv gpu_max "$(_rd "$SYS/class/kgsl/kgsl-3d0/max_gpuclk")"
  else _g="$(ls "$SYS/class/devfreq" 2>/dev/null | grep -i -m1 -E 'gpu|mali')"; _kv gpu "${_g:+devfreq}"; fi
  # ROM and SDK: release numbers and an opaque family marker, never the fingerprint itself.
  _kv sdk "$(_prop ro.build.version.sdk)"
  _kv android_release "$(_prop ro.build.version.release)"
  _fam=unknown; [ -n "$(_prop ro.build.version.oplusrom)" ] && _fam=oplus
  _kv rom_family "$_fam"
  _kv platform "$(_prop ro.board.platform)"
  # Kernel.
  _kv kernel_release "$(printf '%s' "$AK_REL" | tr -cd 'A-Za-z0-9_.+-' | cut -c1-48)"
  _kv kernel_config "$([ -r "$PROC/config.gz" ] && echo readable)"
  # Thermal: zones and their types as a count and an opaque set; the owner of a throttle is
  # the governor's (thermal_owner in its state), not decided here.
  _nz=0; for z in "$SYS"/class/thermal/thermal_zone*; do [ -r "$z/type" ] && _nz=$((_nz + 1)); done
  _kv thermal_zones "$([ "$_nz" -gt 0 ] && echo "$_nz")"
  _kv thermal_types "$([ "$_nz" -gt 0 ] && for z in "$SYS"/class/thermal/thermal_zone*; do _rd "$z/type"; done | sort | _h)"
  _kv thermal_owner_rules governor_published
  # Memory: totals as a band, zRAM, MGLRU, PSI - present or not, nothing tuned.
  _mt="$(awk '/^MemTotal:/ { printf "%d", ($2 / 1048576) + 0.5 }' "$PROC/meminfo" 2>/dev/null)"
  _kv mem_gib "$_mt"
  _za="$(_rd "$SYS/block/zram0/comp_algorithm" | sed -n 's/.*\[\([a-z0-9-]*\)\].*/\1/p')"
  _kv zram "$([ -r "$SYS/block/zram0/disksize" ] && echo "present${_za:+:$_za}")"
  _kv mglru "$(_rd "$SYS/kernel/mm/lru_gen/enabled")"
  _kv psi_memory "$([ -r "$PROC/pressure/memory" ] && echo exposed)"
  # Network: the algorithms in force and on offer. Radio technology and signal are context of a
  # window, not a capability, and are not read here.
  _kv tcp_cc "$(_rd "$PROC/sys/net/ipv4/tcp_congestion_control")"
  _kv tcp_cc_available "$(_rd "$PROC/sys/net/ipv4/tcp_available_congestion_control" | tr ' ' ',')"
  _kv default_qdisc "$(_rd "$PROC/sys/net/core/default_qdisc")"
  # Audio, camera and WebView stacks are not identified from read-only nodes on this ROM.
  _kv audio_hal not_runtime-discoverable
  _kv camera_stack not_runtime-discoverable
  _kv webview not_runtime-discoverable
  # Zygisk provider and root stack from the shared registry (V66 test31) - the same result the
  # parking decision, the device page and asbdiag use. A shared id (zygisksu: Zygisk Next,
  # NeoZygisk, NyaZygisk) is never named by its directory alone: the owner's NyaZygisk read as
  # zygisk_next here before. Read-only; nothing of a provider is changed.
  _zr="$(ASB_ZP_MODULES="$ADB/modules" ASB_ZP_ADB="$ADB" MODDIR="$MODDIR" sh "${ASB_ZP_REGISTRY:-$MODDIR/runtime/asb_zygisk_providers.sh}" show 2>/dev/null)"
  _zrv() { printf '%s\n' "$_zr" | sed -n "s/^$1=//p" | head -n 1; }
  _kv zygisk_provider "$(_zrv provider_kind)"
  _kv zygisk_family "$(_zrv provider_family)"
  _kv zygisk_install "$(_zrv install_state)"
  _kv zygisk_confidence "$(_zrv confidence)"
  _kv zygisk_runtime "$(_zrv runtime_state)"
  _kv root_stack "$(_zrv root_stack)"
  _kv zygisk_registry_schema "$(_zrv registry_schema)"
  _kv zygisk_coexistence "$(_zrv coexistence_class)"
  _kv zygisk_builtin_payload "$(_zrv builtin_payload_state)"
  # V66 test32: the live link verdict from the same read-only collector as the WebUI, Actions and
  # asbdiag. It is a state of this moment, so cap_gen below leaves it out.
  # V66 test36: the Executor reads the passport for its generation only, which leaves this line
  # out; the full diagnostics collector behind it was most of a 14.8 s Evolution page read.
  [ "${ASB_PP_LIVE:-1}" = 0 ] || _zl="$( [ -f "$MODDIR/runtime/asb_zygisk.sh" ] && ASB_ZYGISK_MODDIR="$MODDIR" ASB_ZYGISK_DATA="$ADB" ASB_ZYGISK_PROC="$PROC" \
    sh "$MODDIR/runtime/asb_zygisk.sh" link-status 2>/dev/null | awk -F '\t' '$1 == "D" && $2 == "zygisk_observer" && $3 == "link_state" { v = $4 } END { if (v ~ /^[a-z]+$/) print v }')"
  if [ "${ASB_PP_LIVE:-1}" = 0 ]; then _kv zygisk_link not_read; else _kv zygisk_link "$_zl"; fi
  _kv safe_mode "$([ -e "$DEVA/safe_mode" ] && echo 1 || echo 0)"
  # The memory bus the Smart lab owns (its own summary): kind, voters, any yielded to another
  # writer - a yielded voter is an owner conflict for an experiment.
  _mem="$(grep -m1 '^mem|' "$LAB" 2>/dev/null)"
  if [ -n "$_mem" ]; then
    printf '%s\n' "$_mem" | awk -F'|' '{ v = a = "-"; for (i = 3; i <= NF; i++) { if ($i ~ /^voters=/) v = substr($i, 8); if ($i ~ /^active=/) a = substr($i, 8) }
      printf "bus_kind=%s\nbus_voters=%s\nbus_active=%s\n", $2, v, a }'
    # Every declared voter must be listed to count the yielded ones; otherwise it is unknown.
    _vd="$(printf '%s\n' "$_mem" | sed -n 's/.*|voters=\([0-9]*\)|.*/\1/p')"; _vl="$(grep -c '^voter|' "$LAB" 2>/dev/null)"
    if [ -n "$_vd" ] && [ "$_vd" = "$_vl" ]; then _kv bus_yielded "$(grep -c '^voter|.*|yielded$' "$LAB" 2>/dev/null)"; else _kv bus_yielded readback_unavailable; fi
  else _kv bus_kind readback_unavailable; fi
  # ASB itself.
  _kv asb_version "$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | tr -cd 'A-Za-z0-9_.-' | cut -c1-32)"
  _kv asb_source "$(sed -n 's/.*"source_commit"[[:space:]]*:[[:space:]]*"\([0-9a-f]\{12\}\).*/\1/p' "$MANIFEST" 2>/dev/null | head -n 1)"
  _kv asb_payload "$(sed -n 's/.*"payload_sha256"[[:space:]]*:[[:space:]]*"\([0-9a-f]\{12\}\).*/\1/p' "$MANIFEST" 2>/dev/null | head -n 1)"
  # Engine code hashes; the Evaluator's constitution is named by the Evaluator itself (policy_hash).
  for f in asb_evolution.sh asb_evolution_exec.sh asb_evolution_exec.policy asb_passport.sh; do
    _kv "hash_$(printf '%s' "$f" | tr '.' '_')" "$( [ -r "$MODDIR/runtime/$f" ] && _h < "$MODDIR/runtime/$f")"
  done
}

_gens() {  # stdin: the collected lines
  _all="$(cat)"
  _layout="$(printf '%s\n' "$_all" | grep '^cpu_policy|' | cut -d'|' -f2-5)"
  _sdk="$(printf '%s\n' "$_all" | sed -n 's/^sdk=//p')"; _fam="$(printf '%s\n' "$_all" | sed -n 's/^rom_family=//p')"
  _plat="$(printf '%s\n' "$_all" | sed -n 's/^platform=//p')"
  _fp="$(getprop ro.build.fingerprint 2>/dev/null)"; _kr="$(printf '%s\n%s\n%s' "$AK_REL" "$AK_VER" "$AK_STACK")"
  if [ -n "$_layout" ]; then echo "stack_gen=$(printf '%s|%s|%s|%s' "$_layout" "$_sdk" "$_fam" "$_plat" | _h)"; else echo 'stack_gen=unknown'; fi
  if [ -n "$_fp" ]; then echo "rom_gen=$(printf '%s' "$_fp" | _h)"; else echo 'rom_gen=unknown'; fi
  if [ -n "$(printf '%s' "$_kr" | tr -d '[:space:]')" ]; then echo "kernel_gen=$(printf '%s' "$_kr" | _h)"; else echo 'kernel_gen=unknown'; fi
  # Static capability lines only (no safe_mode, no live bus counts, no link verdict, no ASB hashes).
  # D12: nor values a setting or a Zygisk update changes (congestion control and qdisc in force,
  # MGLRU state, zRAM algorithm, the provider's install/runtime reading) - the WebUI's network
  # buffers switch used to void a passed A/A. What is on offer (tcp_cc_available) stays.
  echo "cap_gen=$(printf '%s\n' "$_all" | grep -v -E '^(safe_mode|bus_active|bus_yielded|zygisk_link|asb_|hash_|tcp_cc=|default_qdisc=|mglru=|zram=|zygisk_(install|confidence|runtime|coexistence|builtin_payload)=)' | _h)"
}

case "${1:-show}" in
  show) _c="$(_collect)"; printf '%s\n' "$_c"; printf '%s\n' "$_c" | _gens ;;
  gen) _collect | _gens ;;
  *) echo 'usage: asb_passport.sh show|gen' >&2; exit 2 ;;
esac
