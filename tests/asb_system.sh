#!/usr/bin/env bash
# ASB host tests: Install, config, updates, packaging, CI and the field-fix contracts.
#
# Each test is a function t_<name> whose body runs in its own subshell, exactly as the
# standalone script it used to be; the C fixtures it builds are the functions _c_<name>.
#   bash tests/asb_system.sh                 run every test in this file
#   bash tests/asb_system.sh NAME [NAME...]  run the named tests
#   bash tests/asb_system.sh --list          list the tests
#   bash tests/asb_system.sh --source NAME   print an embedded C fixture
# tools/asb_full_regression.sh runs every test of every tests/asb_*.sh in parallel.

_c_config_safety() {
  cat <<'ASB_C_EOF'
#include <stdio.h>
#include <string.h>
#include "asb_config.h"

static int load_text(const char *path, const char *text, asb_runtime_config_t *cfg) {
    FILE *f = fopen(path, "w");
    if (!f) return -99;
    fputs(text, f);
    fclose(f);
    asb_config_defaults(cfg);
    return asb_config_load_file(path, cfg);
}

int main(void) {
    /* asb_config.h declares this static app-heat flag for the production
     * governor. This standalone parser test does not otherwise consume it;
     * mark it used so GCC -Wall -Wextra -Werror in CI checks the test logic,
     * rather than rejecting an unrelated header-local symbol. */
    (void)g_asb_appheat_hot;

    const char *path = "/tmp/asb_config_safety_test.conf";
    asb_runtime_config_t cfg;

    const char *valid =
        "sustained_temp_enter=65\n"
        "sustained_temp_exit=55\n"
        "quiet_tick_s=30\n"
        "quiet_entry_ticks=60\n"
        "quiet_exit_grace=3\n"
        "night_quiet_hour_start=23\n"
        "night_quiet_hour_end=6\n"
        "heavy_min_dwell_s=8\n"
        "sustained_min_dwell_s=24\n"
        "gaming_min_dwell_s=25\n"
        "reassert_heavy_s=12\n"
        "reassert_gaming_s=6\n"
        "perf_hot_guard_ticks=0\n"
        "camera_hold_max_s=180\n"
        "auto_battery_low_pct=20\n"
        "auto_battery_high_pct=30\n"
        "auto_battery_min_gap_s=300\n";

    if (load_text(path, valid, &cfg) != 0) return 1;
    if (load_text(path, "sustained_temp_enter=65\nsustained_temp_enter=64\n", &cfg) != -3) return 2;
    if (load_text(path, "quiet_tick_s=0\n", &cfg) == 0) return 3;
    if (load_text(path, "sustained_temp_enter=40\nsustained_temp_exit=75\n", &cfg) == 0) return 4;
    if (load_text(path, "night_quiet_hour_start=99\n", &cfg) == 0) return 5;
    /* The writer has matching shell validation, but the native parser remains
     * the final trust boundary for manual edits and malformed imports. */
    if (load_text(path, "thermal_overlay_pct=999\n", &cfg) == 0) return 6;
    if (load_text(path, "thermal_junction_hard_c=0\n", &cfg) == 0) return 7;
    if (load_text(path, "thermal_skin_c=66\n", &cfg) == 0) return 8;
    if (load_text(path, "camera_busy_pct=0\n", &cfg) == 0) return 9;
    if (load_text(path, "smart_conf_low=700\nsmart_conf_high=650\n", &cfg) == 0) return 10;
    if (load_text(path, "thermal_budget_light_headroom_pct=40\nthermal_budget_moderate_headroom_pct=50\n", &cfg) == 0) return 11;
    if (load_text(path, "thermal_budget_severe_trim_pct=99\n", &cfg) == 0) return 12;
    if (load_text(path, "thermal_budget_dwell_s=0\n", &cfg) == 0) return 13;
    if (load_text(path, "shadow_mode=2\n", &cfg) == 0) return 14;

    /* ASB-01: ceiling and enter must be independent of persisted key order. */
    if (load_text(path, "sustained_temp_ceiling=68\nsustained_temp_enter=65\n", &cfg) != 0 ||
        cfg.sustained_temp_enter != 65 || cfg.sustained_temp_enter_user != 68) return 15;
    if (load_text(path, "sustained_temp_enter=65\nsustained_temp_ceiling=68\n", &cfg) != 0 ||
        cfg.sustained_temp_enter != 65 || cfg.sustained_temp_enter_user != 68) return 16;
    /* A stale/lower ceiling is normalized up to the active safety threshold. */
    if (load_text(path, "sustained_temp_ceiling=62\nsustained_temp_enter=65\n", &cfg) != 0 ||
        cfg.sustained_temp_enter_user != 65) return 17;

    /* ASB-04: manual config/import data reaches native code; malformed values
     * must not silently become zero or a non-finite FSM threshold. */
    if (load_text(path, "heavy_load_enter=nan\n", &cfg) == 0) return 18;
    if (load_text(path, "heavy_load_enter=inf\n", &cfg) == 0) return 19;
    if (load_text(path, "gpu_idle_trim_pct=-100\n", &cfg) == 0) return 20;
    if (load_text(path, "gpu_video_max_pct=999\n", &cfg) == 0) return 21;
    if (load_text(path, "gaming_confirm_ticks=0\n", &cfg) == 0) return 22;
    if (load_text(path, "thermal_throttle_temp=0\n", &cfg) == 0) return 23;
    if (load_text(path, "device_bounds_override=999\n", &cfg) == 0) return 24;

    asb_config_defaults(&cfg);
    cfg.sustained_level = 0.62f;
    cfg.sustained_level_user_set = 1;
    asb_config_apply_burst_override(&cfg);
    if (cfg.sustained_level != 0.62f) return 25;
    asb_config_apply_stable_override(&cfg);
    if (cfg.sustained_level != 0.62f) return 26;
    asb_config_defaults(&cfg);
    if (cfg.zygisk_enabled != 0 || cfg.zygisk_hints != 0 || cfg.zygisk_launch != 0 || cfg.zygisk_ledger != 0) return 27;
    if (load_text(path, "zygisk_enabled=1\nzygisk_hints=1\nzygisk_launch=1\nzygisk_ledger=1\n", &cfg) != 0 ||
        cfg.zygisk_enabled != 1 || cfg.zygisk_hints != 1 || cfg.zygisk_launch != 1 || cfg.zygisk_ledger != 1) return 28;

    remove(path);
    puts("PASS config safety");
    return 0;
}
ASB_C_EOF
}

t_arbiter() (
# arbiter — lease priority and camera ownership regression.
set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/asb_arbiter.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export ASB_ARBITER_DIR="$TMP/leases"
export ASB_ARBITER_EVENTS="$TMP/events.jsonl"
export ASB_ARBITER_LOCK="$TMP/leases/.lock"
export ASB_CAMERA_GUARD="$TMP/camera_guard"
# Sourced: command-mode dispatcher is intentionally not invoked.
# shellcheck disable=SC1091
. "$ROOT_DIR/runtime/asb_arbiter.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }

asb_arbiter_claim cpu_cap profile 30 60 profile_apply || fail 'profile cpu_cap claim'
asb_arbiter_can_write cpu_cap profile || fail 'same owner may write'
if asb_arbiter_can_write cpu_cap smart; then fail 'lower Smart owner bypassed profile lease'; fi
asb_arbiter_can_write cpu_cap safety || fail 'safety owner could not preempt profile'
asb_arbiter_claim cpu_cap safety 80 60 thermal_guard || fail 'safety preemption failed'
if asb_arbiter_can_write cpu_cap profile; then fail 'profile bypassed safety lease'; fi

# A zero-TTL lease is immediately expired and must not block a later normal claim.
asb_arbiter_claim temporary user_cap 40 0 one_shot || fail 'zero ttl claim failed'
asb_arbiter_can_write temporary smart || fail 'expired lease blocked Smart owner'

: > "$ASB_CAMERA_GUARD"
if asb_arbiter_can_write cpuset_fg profile; then fail 'profile bypassed camera cpuset lease'; fi
if asb_arbiter_can_write uclamp_max profile; then fail 'profile bypassed camera uclamp lease'; fi
asb_arbiter_can_write cpuset_fg camera || fail 'camera could not own cpuset'
asb_arbiter_can_write uclamp_max camera || fail 'camera could not own uclamp'
rm -f "$ASB_CAMERA_GUARD"
asb_arbiter_can_write cpuset_fg profile || fail 'profile remained blocked after camera release'

asb_arbiter_claim cpuset_fg profile 30 60 profile_apply || fail 'cpuset profile claim'
asb_arbiter_note cpuset_fg profile profile_apply 0-7 0-7 applied || fail 'lease applied note'
LEASE="$ASB_ARBITER_DIR/cpuset_fg.lease"
grep -qx 'desired=0-7' "$LEASE" || fail 'desired state missing'
grep -qx 'applied=0-7' "$LEASE" || fail 'applied state missing'
grep -qx 'last_error=none' "$LEASE" || fail 'last error state missing'
grep -q '"action":"claim"' "$ASB_ARBITER_EVENTS" || fail 'claim telemetry missing'
grep -q '"resource":"cpuset_fg"' "$ASB_ARBITER_EVENTS" || fail 'write telemetry missing'

# V67-test14: the lock sets no trap. It is sourced into the profile worker, whose own EXIT/TERM
# traps it replaced and then reset to nothing - the worker lock was never released at exit and a
# TERM killed the worker mid-write. In every shell the device may run: the caller's traps survive
# a claim and a note, and a lock left behind by a killed process is broken after a minute.
grep -q "trap " "$ROOT_DIR/runtime/asb_arbiter.sh" && grep -v '^#' "$ROOT_DIR/runtime/asb_arbiter.sh" | grep -q 'trap ' && fail 'the arbiter sets a trap in its caller again'
for sh in sh dash mksh "busybox ash"; do
  command -v ${sh%% *} >/dev/null 2>&1 || continue
  rm -rf "$TMP/t14"; mkdir -p "$TMP/t14"
  out="$(ASB_ARBITER_DIR="$TMP/t14/l" ASB_ARBITER_EVENTS="$TMP/t14/e" ASB_ARBITER_LOCK="$TMP/t14/l/.lock" $sh -c '
    trap "echo exit-trap" EXIT
    trap "echo term-trap; exit 0" TERM
    . "$1"
    asb_arbiter_claim cpu_cap profile 30 60 t || echo claim-failed
    asb_arbiter_note cpu_cap profile t 1 1 applied || echo note-failed
    kill -TERM $$
    sleep 1
    echo not-reached' x "$ROOT_DIR/runtime/asb_arbiter.sh" 2>&1)" || true
  [ "$out" = "$(printf 'term-trap\nexit-trap')" ] || fail "$sh: the caller's traps did not survive the arbiter: $(printf '%s' "$out" | tr '\n' ' ')"
  [ ! -d "$TMP/t14/l/.lock" ] || fail "$sh: the lock was left behind"
  mkdir -p "$TMP/t14/l/.lock"; touch -d '3 minutes ago' "$TMP/t14/l/.lock"
  ASB_ARBITER_DIR="$TMP/t14/l" ASB_ARBITER_EVENTS="$TMP/t14/e" ASB_ARBITER_LOCK="$TMP/t14/l/.lock" $sh -c '. "$1"; asb_arbiter_claim cpu_cap profile 30 60 t' x "$ROOT_DIR/runtime/asb_arbiter.sh" ||
    fail "$sh: a lock left by a killed process blocks every later claim"
  [ ! -d "$TMP/t14/l/.lock" ] || fail "$sh: the stale lock was taken and not released"
done

echo 'PASS arbiter'
)

t_camera_boot_regrade_runtime() (
# Runtime: the boot pass (asb_apply_dynamic_tweaks) grades the module-root camera copy
# (odm/etc/camera/... - the file the bind payload follows) from a STOCK baseline with the
# current settings; a graded baseline is dropped instead of being graded again; the install
# pass reads the running module's settings, not the staging dir's shipped config.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL camera boot regrade: $*" >&2; fail=1; }
MD="$T/modules/AutoSystemBoost"
mkdir -p "$MD/config" "$MD/runtime" "$MD/odm/etc/camera" "$T/base" "$T/bin"
cp "$ROOT/runtime/asb_camera_grade.sh" "$MD/runtime/"
echo CAMERA=1 > "$MD/features.conf"
printf 'CAMERA_LEVEL=10\nCAMERA_GRAIN=3\nCAMERA_CONTRAST=3\nCAMERA_PORTRAIT=0\nCAMERA_LOWLIGHT=0\n' > "$MD/config/governor.conf"
printf '#!/bin/sh\necho canoe\n' > "$T/bin/getprop"; chmod +x "$T/bin/getprop"
export PATH="$T/bin:$PATH"
STOCK='{
  "EnhanceNetParamsSet": 1,
  "Main1x_Rgb2YuvParams": [0.299, 0.587, 0.114, -0.168736, -0.331264, 0.5, 0.5, -0.418688, -0.081312],
  "BlendWeight": [0.35, 0.5, 0.7],
  "SatuColorScale": 1.0
}'
CT="$MD/odm/etc/camera/conf_tuning_params.json"
printf '%s\n' "$STOCK" > "$CT"

run() {
  ( set +u; . "$ROOT/runtime/asb_tweaks.sh"; ASB_TWEAK_BASE_DIR="$T/base"
    asb_log() { :; }
    MODDIR="$MD"; export MODDIR; asb_apply_dynamic_tweaks "$1" ) >"$T/run.log" 2>&1
}
bw() { grep -m1 -o '"BlendWeight"[^]]*]' "$1" | sed 's/.*\[//;s/\]//'; }

# Base naming: module-root and system/ copies, installed or staged, share one name.
( . "$ROOT/runtime/asb_tweaks.sh"; ASB_TWEAK_BASE_DIR=/b
  a="$(asb_tw_base_path /data/adb/modules/AutoSystemBoost/odm/etc/camera/x.json)"
  b="$(asb_tw_base_path /data/adb/modules_update/AutoSystemBoost/odm/etc/camera/x.json)"
  c="$(asb_tw_base_path /data/adb/modules/AutoSystemBoost/system/odm/etc/camera/x.json)"
  d="$(asb_tw_base_path /data/adb/modules/AutoSystemBoost/system/vendor/odm/etc/camera/x.json)"
  [ "$a" = /b/odm_etc_camera_x.json.asbbase ] && [ "$a" = "$b" ] && [ "$a" = "$c" ] \
    && [ "$d" = /b/vendor_odm_etc_camera_x.json.asbbase ] ) || f "baseline names differ between copies"

# 1. Fresh: stock module copy -> baseline captured, copy graded.
run "$MD"
[ "$(bw "$CT")" = "1, 1, 1" ] || f "module-root copy not graded at boot (BlendWeight $(bw "$CT"))"
[ "$(bw "$T/base/odm_etc_camera_conf_tuning_params.json.asbbase")" = "0.35, 0.5, 0.7" ] || f "stock baseline not captured"

# 2. Re-run: idempotent (graded from the stock base, not from the graded copy).
cp "$CT" "$T/first"
run "$MD"
cmp -s "$CT" "$T/first" || f "second boot changed the table again (compounding)"

# 3. A graded baseline (left by older installs) is dropped, never graded from.
cp "$T/first" "$T/base/odm_etc_camera_conf_tuning_params.json.asbbase"
run "$MD"
[ -f "$T/base/odm_etc_camera_conf_tuning_params.json.asbbase" ] \
  && ! grep -q -- '-0.1687' "$T/base/odm_etc_camera_conf_tuning_params.json.asbbase" \
  && f "graded baseline kept"
grep -q -- '-0.42184' "$CT" && ! grep -q -- '-1.05' "$CT" || f "table graded from a graded baseline: $(grep -o '"Main1x_Rgb2YuvParams"[^]]*]' "$CT")"

# 4. Settings change (stock level) -> back to stock from the baseline.
printf '%s\n' "$STOCK" > "$CT"; rm -f "$T/base/"*
run "$MD"
sed -i 's/CAMERA_LEVEL=10/CAMERA_LEVEL=0/' "$MD/config/governor.conf"
run "$MD"
[ "$(bw "$CT")" = "0.35, 0.5, 0.7" ] || f "level 0 did not restore stock (BlendWeight $(bw "$CT"))"

# 5. No forced baseline save at install (that is what stored the graded file as "stock").
sed -n '/^asb_save_dynamic_baselines()/,/^}/p' "$ROOT/runtime/asb_tweaks.sh" \
  | grep 'conf_tuning_params.json' >/dev/null || f "baseline saver no longer covers the camera"
sed -n '/^asb_save_dynamic_baselines()/,/^}/p' "$ROOT/runtime/asb_tweaks.sh" \
  | grep 'asb_tw_save_base "$_cam" force' >/dev/null && f "camera baseline still force-saved after grading"
grep -q '_cam_conf=/data/adb/modules/AutoSystemBoost/config/governor.conf' "$ROOT/runtime/asb_tweaks.sh" \
  || f "install pass grades from the staging dir's shipped config"

# 6. fix127: the installer runs the baseline saver (audio section) BEFORE it clones the camera
# files, so the fresh staging dir has no camera copy yet. The orphan prune deleted the stock
# camera baseline there, the clone then fell back to the live file - the previous install's
# graded overlay - and every second install printed "camera colour graded from a previous
# build, install again" (OP15 install logs alternate exactly so). A stock camera baseline
# survives the prune; a graded one and a real orphan do not.
ST="$T/stage/AutoSystemBoost"; mkdir -p "$ST" "$T/b6"
printf '%s\n' "$STOCK" > "$T/b6/odm_etc_camera_conf_tuning_params.json.asbbase"
printf '%s\n' "$STOCK" > "$T/b6/vendor_odm_etc_camera_conf_tuning_params.json.asbbase"
printf '%s\n' "$STOCK" | sed 's/-0.168736/-0.1/' > "$T/b6/system_odm_bad_conf_tuning_params.json.asbbase"
echo old > "$T/b6/vendor_etc_audio_mixer_paths_gone.xml.asbbase"
( set +u; . "$ROOT/runtime/asb_tweaks.sh"; ASB_TWEAK_BASE_DIR="$T/b6"; asb_save_dynamic_baselines "$ST" ) >/dev/null 2>&1
[ -f "$T/b6/odm_etc_camera_conf_tuning_params.json.asbbase" ] || f "stock camera baseline pruned before the clone"
[ -f "$T/b6/vendor_odm_etc_camera_conf_tuning_params.json.asbbase" ] || f "stock vendor camera baseline pruned"
[ -f "$T/b6/system_odm_bad_conf_tuning_params.json.asbbase" ] && f "graded camera baseline kept by the prune"
[ -f "$T/b6/vendor_etc_audio_mixer_paths_gone.xml.asbbase" ] && f "real orphan kept"
# ...and since a baseline now lives across installs, it carries the ROM build it came from: a
# stock table from before an OTA is not this ROM's stock and must not be graded into the new one.
printf '%s\n' "$STOCK" > "$T/b6/odm_etc_camera_conf_tuning_params.json.asbbase"
echo "OnePlus/old:15/AP3A.240617.008/release-keys" > "$T/b6/odm_etc_camera_conf_tuning_params.json.asbbase.rom"
( set +u; . "$ROOT/runtime/asb_tweaks.sh"; ASB_TWEAK_BASE_DIR="$T/b6"; asb_save_dynamic_baselines "$ST" ) >/dev/null 2>&1
[ -f "$T/b6/odm_etc_camera_conf_tuning_params.json.asbbase" ] && f "baseline from another ROM build kept"
[ -f "$T/b6/odm_etc_camera_conf_tuning_params.json.asbbase.rom" ] && f "stale ROM stamp left behind"
mkdir -p "$T/s7/AutoSystemBoost/odm/etc/camera"; printf '%s\n' "$STOCK" > "$T/s7/AutoSystemBoost/odm/etc/camera/conf_tuning_params.json"
( set +u; . "$ROOT/runtime/asb_tweaks.sh"; ASB_TWEAK_BASE_DIR="$T/b6"
  asb_tw_save_base "$T/s7/AutoSystemBoost/odm/etc/camera/conf_tuning_params.json" force ) >/dev/null 2>&1
[ "$(cat "$T/b6/odm_etc_camera_conf_tuning_params.json.asbbase.rom" 2>/dev/null)" = canoe ] || f "camera baseline saved without its ROM stamp"
( set +u; . "$ROOT/runtime/asb_tweaks.sh"; ASB_TWEAK_BASE_DIR="$T/b6"; asb_save_dynamic_baselines "$ST" ) >/dev/null 2>&1
[ -f "$T/b6/odm_etc_camera_conf_tuning_params.json.asbbase" ] || f "stamped stock baseline of this ROM pruned"
grep -q 'if command -v asb_tw_base_rom_ok >/dev/null 2>&1 && ! asb_tw_base_rom_ok "$_ct_bp"; then' "$ROOT/common/install.sh" \
  || f "installer clones from a baseline of another ROM build"

[ "$fail" = 0 ] && echo "PASS camera boot regrade runtime"
exit "$fail"
)

t_camera_grade_contract() (
# Contract: camera controls must reach the real grader, be visibly stronger at level 10,
# and never claim an independent slider applied when CAMERA_LEVEL remains stock.
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
GRADE="$ROOT/runtime/asb_camera_grade.sh"
TWEAKS="$ROOT/runtime/asb_tweaks.sh"
WRITER="$ROOT/runtime/asb_config_safe.sh"
UI="$ROOT/webroot/index.html"
ACTION="$ROOT/action.sh"
INSTALL="$ROOT/common/install.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
MOD="$TMP/module"
STATE="$TMP/state"
SRC="$TMP/conf_tuning_params.json"
OUT="$TMP/graded.json"

fail() { echo "FAIL camera-grade: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing $2"; }
run_writer() { MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" sh "$WRITER" "$@"; }

mkdir -p "$MOD/config"
cp "$ROOT/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT/config/governor.conf.shipped" "$MOD/config/governor.conf.shipped"

sh -n "$GRADE" || fail "grader shell syntax"
sh -n "$TWEAKS" || fail "dynamic overlay shell syntax"
sh -n "$WRITER" || fail "writer shell syntax"

# The visible upper bounds must be exactly the runtime/writer bounds, not optimistic sliders.
need "$UI" "{ key:'CAMERA_LEVEL', type:'range', def:'0', min:0, max:10"
need "$UI" "{ key:'CAMERA_CONTRAST', type:'range', def:'3', min:0, max:10"
need "$UI" "{ key:'CAMERA_GRAIN', type:'range', def:'3', min:0, max:10"
need "$UI" "{ key:'CAMERA_LOWLIGHT', type:'range', def:'0', min:0, max:10"
need "$UI" "CAMERA_AGGRESSIVE:'camera_aggressive'"
need "$UI" "CAMERA_AGGRESSIVE_INJECT:'camera_inject'"
need "$GRADE" '[ "$_lvl" -gt 10 ] 2>/dev/null && _lvl=10'
need "$GRADE" '[ "$_grain" -gt 10 ] 2>/dev/null && _grain=10'
need "$GRADE" '[ "$_contrast" -gt 10 ] 2>/dev/null && _contrast=10'
need "$GRADE" '[ "$_lowlight" -gt 10 ] 2>/dev/null && _lowlight=10'
need "$TWEAKS" '[ "$_lv" -gt 10 ] 2>/dev/null && _lv=10'
need "$TWEAKS" 'asb_tw_camera_grade_needed()'
need "$TWEAKS" '_cam_grade_needed=0'
need "$TWEAKS" 'asb_tw_vb_add_apps()'
need "$INSTALL" 'final camera payload verified'
need "$ACTION" '/odm/etc/camera/config/video_beauty_default_config'
need "$ACTION" '/vendor/odm/etc/camera/config/video_beauty_default_config'

cat > "$SRC" <<'EOF'
{
  "EnhanceNetParamsSet": 1,
  "Main1x_Rgb2YuvParams": [1, 1, 1, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6],
  "EnhanceNetPortraitParams": {
    "PersonBlendWeight": [0, 0, 0],
    "SkinBlendWeight": [0, 0, 0],
    "FaceBlendWeight": [0, 0, 0]
  },
  "NormalParams": {
    "BnScale": [1],
    "QbcScale": [1]
  },
  "MacroParams": {
    "BnScale": [1],
    "QbcScale": [1]
  },
  "addNoiseWeightMain1X": 1,
  "addNoiseWeightUltraWidePortrait": 0.5,
  "addNoiseWeightFront": [0.25, 0.5],
  "low20XcontrastScale": 1,
  "SatuColorScale": 1
}
EOF

# Level 10 must be more than the old level-8 endpoint and affect all declared axes.
sed -i \
  -e 's/^CAMERA_LEVEL=.*/CAMERA_LEVEL=10/' \
  -e 's/^CAMERA_GRAIN=.*/CAMERA_GRAIN=10/' \
  -e 's/^CAMERA_CONTRAST=.*/CAMERA_CONTRAST=10/' \
  -e 's/^CAMERA_PORTRAIT=.*/CAMERA_PORTRAIT=6/' \
  -e 's/^CAMERA_LOWLIGHT=.*/CAMERA_LOWLIGHT=10/' "$MOD/config/governor.conf"
MODDIR="$MOD" ASB_GRADE_DIR="$TMP/grade_marks" sh "$GRADE" "$SRC" "$OUT" >/dev/null || fail "level-10 grade failed"
need "$OUT" '"Main1x_Rgb2YuvParams": [1, 1, 1, 0.25, 0.5, 0.75, 1, 1.25, 1.5]'
need "$OUT" '"PersonBlendWeight": [0.85, 0.92, 1]'
need "$OUT" '"NormalParams": {'
need "$OUT" '"BnScale": [3.5]'
need "$OUT" '"MacroParams": {'
need "$OUT" '"BnScale": [3.2]'
need "$OUT" '"addNoiseWeightMain1X": 16'
need "$OUT" '"addNoiseWeightUltraWidePortrait": 8'
need "$OUT" '"addNoiseWeightFront": [4, 8]'
need "$OUT" '"low20XcontrastScale": 1.7'
GRADE_STATS="$(find "$TMP/grade_marks" -type f -name '*.stats' | head -1)"
[ -n "$GRADE_STATS" ] || fail 'camera apply coverage report missing'
need "$GRADE_STATS" 'grain_keys=3'
need "$GRADE_STATS" 'grain_pct=1600'
need "$GRADE_STATS" 'contrast_rules=2'
need "$GRADE_STATS" 'contrast_pct=170'

# Independent settings must grade even with Camera Grade at stock. This is the exact former
# silent-no-op regression: contrast 10 had been accepted and displayed but copied unchanged.
sed -i \
  -e 's/^CAMERA_LEVEL=.*/CAMERA_LEVEL=0/' \
  -e 's/^CAMERA_GRAIN=.*/CAMERA_GRAIN=3/' \
  -e 's/^CAMERA_CONTRAST=.*/CAMERA_CONTRAST=10/' \
  -e 's/^CAMERA_PORTRAIT=.*/CAMERA_PORTRAIT=0/' \
  -e 's/^CAMERA_LOWLIGHT=.*/CAMERA_LOWLIGHT=0/' "$MOD/config/governor.conf"
MODDIR="$MOD" ASB_GRADE_DIR="$TMP/grade_marks" sh "$GRADE" "$SRC" "$OUT" >/dev/null || fail "independent contrast grade failed"
need "$OUT" '"low20XcontrastScale": 1.7'
need "$OUT" '"Main1x_Rgb2YuvParams": [1, 1, 1, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6]'
need "$GRADE_STATS" 'grain_keys=0'
need "$GRADE_STATS" 'contrast_rules=2'
need "$ROOT/tools/asb_diag.sh" 'camera grade coverage:'
need "$UI" 'cfgCameraNotExposed(it.key, cur)'
need "$UI" 'ASB_GRADE.grain_keys === 0'
need "$UI" '/^grain_keys=(\d+)$/'
need "$UI" "cfg_not_exposed"

# Retouch injection must survive the final staging pass and remain idempotent. A stock-like
# fixture starts with four package entries; the helper must append the known app set once, not
# duplicate it on every install/update.
VB="$TMP/video_beauty_default_config"
cat > "$VB" <<'EOF_VB'
{
  "appConfigList": [
    { "appName":"Discord", "packageName":"com.discord", "videoBeautyParam": { "isOpen": 0 } },
    { "appName":"Teams", "packageName":"com.microsoft.teams", "videoBeautyParam": { "isOpen": 0 } },
    { "appName":"WeChat", "packageName":"com.tencent.mm", "videoBeautyParam": { "isOpen": 0 } },
    { "appName":"WhatsApp", "packageName":"com.whatsapp", "videoBeautyParam": { "isOpen": 0 } }
  ]
}
EOF_VB
. "$TWEAKS"
asb_tw_vb_add_apps "$VB"
_vb_first="$(grep -c '"packageName"' "$VB" 2>/dev/null)"
[ "${_vb_first:-0}" -ge 7 ] 2>/dev/null || fail "retouch injection count=$_vb_first"
grep -Fq '"packageName":"org.telegram.messenger"' "$VB" || fail 'Telegram retouch entry missing'
asb_tw_vb_add_apps "$VB"
_vb_second="$(grep -c '"packageName"' "$VB" 2>/dev/null)"
[ "$_vb_second" = "$_vb_first" ] || fail 'retouch injection duplicated entries'

# Writer accepts the declared maximum and rejects anything the grader would clamp away.
run_writer set CAMERA_LEVEL 10 >/dev/null
run_writer set CAMERA_GRAIN 10 >/dev/null
run_writer set CAMERA_CONTRAST 10 >/dev/null
run_writer set CAMERA_LOWLIGHT 10 >/dev/null
if run_writer set CAMERA_LEVEL 11 >/dev/null 2>&1; then fail "CAMERA_LEVEL=11 accepted"; fi
if run_writer set CAMERA_GRAIN 11 >/dev/null 2>&1; then fail "CAMERA_GRAIN=11 accepted"; fi
if run_writer set CAMERA_CONTRAST 11 >/dev/null 2>&1; then fail "CAMERA_CONTRAST=11 accepted"; fi
if run_writer set CAMERA_LOWLIGHT 11 >/dev/null 2>&1; then fail "CAMERA_LOWLIGHT=11 accepted"; fi

echo 'PASS camera grade capability contract'
)

t_config_bundle_runtime() (
# Runtime (fix125): a configuration saved to a folder is ONE file, NAME.asb - settings, their
# checksum and the whole Smart learning payload - and opens back through the same checks.
# Anything else inside the archive (extra names, traversal, two profiles, a link) is refused;
# older three-part copies still open.
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
HELPER="$ROOT_DIR/tools/asb_config_backup.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL config bundle: $*" >&2; exit 1; }
MOD="$TMP/module"; STATE="$TMP/state"; SMART="$TMP/smart"; OUT="$TMP/storage/Backups"
mkdir -p "$MOD/config" "$MOD/runtime" "$STATE" "$SMART" "$OUT"
cp "$ROOT_DIR/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT_DIR/config/governor.conf.shipped" "$MOD/config/governor.conf.shipped"
cp "$ROOT_DIR/runtime/asb_config_safe.sh" "$MOD/runtime/asb_config_safe.sh"
run() { MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" ASB_SMART_STATE="$SMART" ASB_SMART_RESTORE_SKIP_DAEMON=1 sh "$HELPER" "$@"; }
KEYS='gnss_trim night_modem_idle doze_level wifi_country'
printf 'bucket-learning-fixture\n' > "$SMART/buckets.bin"
printf 'bucket-fallback-fixture\n' > "$SMART/buckets.bin.bak"
printf 'appheat-learning-fixture\n' > "$SMART/smart_appheat.bin"
printf 'sleep_min=1380\nwake_min=420\nsamples=12\n' > "$SMART/night_window.conf"
printf '1\n' > "$SMART/smart_mode_enabled"
i=0; : > "$SMART/session_history.jsonl"
while [ $i -lt 400 ]; do printf '{"v":9,"profile":"smart","dur":360,"bat_ttd":75,"n":%d}\n' $i >> "$SMART/session_history.jsonl"; i=$((i+1)); done
printf '{"count":4,"t2s":20}\n' > "$MOD/runtime/pstats_battery.json"

run create daily $KEYS >/dev/null

# 1. Save to a folder: exactly one file.
# An older three-part copy of the same name sits there and is superseded.
printf '# ASB_PROFILE_SCHEMA=1\ngnss_trim=1\n' > "$OUT/daily.conf"; printf 'x\n' > "$OUT/daily.conf.sha256"; mkdir -p "$OUT/daily.smart"
# ...while a user's own unrelated file of another name is left alone.
printf 'mine\n' > "$OUT/notes.conf"
out="$(run export-path daily "$OUT")"
printf '%s\n' "$out" | grep -x "exported=$OUT/daily.asb" >/dev/null || fail "export did not report the .asb file: $out"
printf '%s\n' "$out" | grep -x 'smart_learning=saved' >/dev/null || fail "Smart learning not in the file: $out"
[ "$(ls -A "$OUT" | grep -c '^daily')" = 1 ] || fail "more than one entry for one configuration: $(ls -A "$OUT")"
[ -f "$OUT/notes.conf" ] || fail "a user file was removed"
[ "$(head -c 2 "$OUT/daily.asb" | od -An -tx1 | tr -d ' \n')" = 1f8b ] || fail "not compressed"
tar -tzf "$OUT/daily.asb" | grep -x 'daily.smart/session_history.jsonl' >/dev/null || fail "session history missing inside"

# 2. Opens back - the name comes from inside, whatever the file is called now.
run delete daily >/dev/null
cp "$OUT/daily.asb" "$OUT/renamed copy.asb"
imp="$(run import-path "$OUT/renamed copy.asb")"
printf '%s\n' "$imp" | grep -x 'imported=daily' >/dev/null || fail "import did not restore the name: $imp"
printf '%s\n' "$imp" | grep -x 'smart_learning=saved' >/dev/null || fail "Smart learning not imported: $imp"
run list | grep '^daily|.*|ok|saved$' >/dev/null || fail "imported profile not listed with Smart learning"
rm -f "$SMART/buckets.bin"
run restore daily $KEYS | grep -x 'smart_learning=restored' >/dev/null || fail "restore from an imported file failed"
[ -s "$SMART/buckets.bin" ] || fail "learning not restored from the file"
printf 'current-learning-must-stay\n' > "$SMART/buckets.bin"
run restore daily --no-smart $KEYS | grep -x 'smart_learning=kept_by_choice' >/dev/null || fail "restore ignored settings-only choice"
[ "$(cat "$SMART/buckets.bin")" = 'current-learning-must-stay' ] || fail "settings-only restore changed Smart learning"


# 3. Refused: tampered content, an extra entry, traversal, two profiles, a link.
mk() {   # $1 = name of a staging dir already filled; $2 = output
  ( cd "$TMP/$1" && tar -czf "$2" * ) 2>/dev/null
}
rm -rf "$TMP/x" && mkdir -p "$TMP/x" && tar -xzf "$OUT/daily.asb" -C "$TMP/x"
printf 'tamper' >> "$TMP/x/daily.conf"; mk x "$TMP/bad1.asb"
if run import-path "$TMP/bad1.asb" >/dev/null 2>&1; then fail "tampered settings accepted"; fi
rm -rf "$TMP/x" && mkdir -p "$TMP/x" && tar -xzf "$OUT/daily.asb" -C "$TMP/x"
printf 'evil\n' > "$TMP/x/payload.sh"; mk x "$TMP/bad2.asb"
if run import-path "$TMP/bad2.asb" >/dev/null 2>&1; then fail "an extra file inside accepted"; fi
rm -rf "$TMP/x" && mkdir -p "$TMP/x" && tar -xzf "$OUT/daily.asb" -C "$TMP/x"
cp "$TMP/x/daily.conf" "$TMP/x/other.conf"; mk x "$TMP/bad3.asb"
if run import-path "$TMP/bad3.asb" >/dev/null 2>&1; then fail "two profiles in one file accepted"; fi
rm -rf "$TMP/x" && mkdir -p "$TMP/x" && tar -xzf "$OUT/daily.asb" -C "$TMP/x"
ln -s /etc/passwd "$TMP/x/daily.smart/buckets.bin.bak" 2>/dev/null || true
rm -f "$TMP/x/daily.smart/buckets.bin.bak"; ln -s /etc/passwd "$TMP/x/daily.smart/buckets.bin.bak"; mk x "$TMP/bad4.asb"
if run import-path "$TMP/bad4.asb" >/dev/null 2>&1; then fail "a link inside accepted"; fi
( cd "$TMP" && tar -czf "$TMP/bad5.asb" --transform 's|^x/|../|' x/ASB_BUNDLE ) 2>/dev/null || true
if [ -s "$TMP/bad5.asb" ] && run import-path "$TMP/bad5.asb" >/dev/null 2>&1; then fail "a traversal entry accepted"; fi
printf 'not an archive' > "$TMP/bad6.asb"
if run import-path "$TMP/bad6.asb" >/dev/null 2>&1; then fail "garbage accepted"; fi
[ -z "$(ls -A "$STATE/config_profiles" | grep '^\.unpack')" ] || fail "an unpack folder was left behind"

# 4. Older three-part copies still open.
run delete daily >/dev/null 2>&1 || true
run create legacy $KEYS >/dev/null
run export legacy downloads >/dev/null 2>&1 || true
LEG="$STATE/config_profiles"
mkdir -p "$TMP/old" && cp "$LEG/legacy.conf" "$LEG/legacy.conf.sha256" "$TMP/old/" && cp -R "$LEG/legacy.smart" "$TMP/old/"
run delete legacy >/dev/null
legacy_import="$(run import-path "$TMP/old/legacy.conf")"
printf '%s\n' "$legacy_import" | grep -qx 'imported=legacy' || fail "an older .conf copy no longer opens"
printf '%s\n' "$legacy_import" | grep -qx 'smart_learning=saved' || fail "an older .conf copy lost its Smart learning"

# 5. The WebUI browser lists .asb files and shows the file the helper wrote.
UI="$ROOT_DIR/webroot/index.html"
grep -q 'const conf = !dir && /\\.(asb|conf)$/i.test(name);' "$UI" || fail "file browser does not list .asb"
grep -q "const outFile = exm ? exm\[2\].replace" "$UI" || fail "save toast does not name the written file"

echo "PASS config bundle: one .asb file per saved configuration, verified import, old copies still open"
)

t_config_legacy_import_runtime() (
# Runtime (fix134): older multi-file backups open, new saves stay one .asb file, and the save
# dialog chooses whether Smart learning goes in.
#
# The multi-file copies (NAME.conf + NAME.conf.sha256 + NAME.smart) open as before when they
# are intact. What a messenger or a second download delivers often is not: the checksum and the
# learning folder stay behind and the file is "name (1).conf". Those were refused outright.
# Now they are read line by line - known keys, plain values, the current validator - and a
# value this module rejects is left out by name instead of sinking the whole backup.
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
HELPER="$ROOT_DIR/tools/asb_config_backup.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL config legacy import: $*" >&2; exit 1; }
MOD="$TMP/module"; STATE="$TMP/state"; SMART="$TMP/smart"; OLD="$TMP/storage/Telegram"
mkdir -p "$MOD/config" "$MOD/runtime" "$STATE" "$SMART" "$OLD"
cp "$ROOT_DIR/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT_DIR/config/governor.conf.shipped" "$MOD/config/governor.conf.shipped"
cp "$ROOT_DIR/runtime/asb_config_safe.sh" "$MOD/runtime/asb_config_safe.sh"
run() { MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" ASB_SMART_STATE="$SMART" ASB_SMART_RESTORE_SKIP_DAEMON=1 sh "$HELPER" "$@"; }
KEYS='gnss_trim night_modem_idle doze_level wifi_country quiet_tick_s'
printf 'bucket-learning-fixture\n' > "$SMART/buckets.bin"
printf '1\n' > "$SMART/smart_mode_enabled"

# 0. Is there learning to offer?
run smart-available | grep -x 'smart_learning=available' >/dev/null || fail "learning on the phone not reported"

# 1. Save without learning: settings only, and the .asb carries no learning folder.
out="$(run create shareable --no-smart $KEYS)"
printf '%s\n' "$out" | grep -qx 'smart_learning=skipped_by_choice' || fail "--no-smart ignored: $out"
[ ! -d "$STATE/config_profiles/shareable.smart" ] || fail "learning saved although left out"
mkdir -p "$TMP/out"
run export-path shareable "$TMP/out" | grep -x "exported=$TMP/out/shareable.asb" >/dev/null || fail "not one .asb file"
if tar -tzf "$TMP/out/shareable.asb" | grep -q 'shareable.smart'; then fail "learning inside a settings-only file"; fi
# ...and replacing a profile that had learning drops the old learning.
run create both $KEYS >/dev/null
[ -d "$STATE/config_profiles/both.smart" ] || fail "learning not saved by default"
run replace both --no-smart $KEYS >/dev/null
[ ! -d "$STATE/config_profiles/both.smart" ] || fail "replaced profile kept the old learning"

# 2. An intact multi-file copy opens on the strict path, learning included.
run create daily $KEYS >/dev/null
cp "$STATE/config_profiles/daily.conf" "$STATE/config_profiles/daily.conf.sha256" "$OLD/"
cp -R "$STATE/config_profiles/daily.smart" "$OLD/"
run delete daily >/dev/null
out="$(run import-path "$OLD/daily.conf")"
printf '%s\n' "$out" | grep -qx 'imported=daily' || fail "intact copy: $out"
printf '%s\n' "$out" | grep -qx 'smart_learning=saved' || fail "intact copy lost its learning: $out"
printf '%s\n' "$out" | grep -q 'format=older' && fail "intact copy took the line-by-line path"

# 3. The same copy after a messenger: no checksum, no learning folder, renamed.
cp "$OLD/daily.conf" "$OLD/daily (1).conf"
out="$(run import-path "$OLD/daily (1).conf")"
printf '%s\n' "$out" | grep -qx 'imported=daily-1' || fail "renamed copy without checksum refused: $out"
printf '%s\n' "$out" | grep -qx 'format=older_checked_line_by_line' || fail "line-by-line path not reported"
run list | grep '^daily-1|.*|ok|empty$' >/dev/null || fail "imported copy not stored with a fresh checksum"
run restore daily-1 $KEYS | grep -x 'restored=daily-1' >/dev/null || fail "imported copy does not restore"

# 4. A pre-V64 whole-config backup with an inline comment, a value the current module rejects
#    and a key that no longer exists: the rest opens, the bad one is named.
{ echo '# ASB_BACKUP_SCHEMA=2'; echo '# created_at=1'
  grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$MOD/config/governor.conf" \
    | sed 's/^quiet_tick_s=.*/quiet_tick_s=1/; s/^gnss_trim=.*/gnss_trim=1   # mine/'
  echo 'net_handover_fast=1'; printf 'doze_level=two words\r\n'; } > "$OLD/asb_settings_backup.conf"
out="$(run import-path "$OLD/asb_settings_backup.conf")"
printf '%s\n' "$out" | grep -qx 'imported=asb_settings_backup' || fail "whole-config backup refused: $out"
printf '%s\n' "$out" | grep -qx 'skipped_keys=quiet_tick_s' || fail "rejected value not named: $out"
P="$STATE/config_profiles/asb_settings_backup.conf"
grep -qx 'gnss_trim=1' "$P" || fail "inline comment not stripped"
grep -q '^net_handover_fast=' "$P" && fail "a key this module no longer has was kept"
grep -q '^doze_level=two' "$P" && fail "a value with a space inside was kept"
grep -q '^quiet_tick_s=' "$P" && fail "the rejected value was kept"
run restore asb_settings_backup $KEYS >/dev/null || fail "whole-config backup does not restore"
grep -qx 'gnss_trim=1' "$MOD/config/governor.conf" || fail "restored value not applied"

# 5. Not ours: refused.
printf 'foo=1\nbar=2\n' > "$OLD/random.conf"
if run import-path "$OLD/random.conf" >/dev/null 2>&1; then fail "a foreign .conf accepted"; fi

# 6. WebUI: the choice, the flag and the notice, in every language.
UI="$ROOT_DIR/webroot/index.html"
grep -q "' smart-available'" "$UI" || fail "save dialog does not ask whether learning exists"
grep -q "' --no-smart'" "$UI" || fail "save does not pass the choice"
grep -q 'format=older_checked_line_by_line' "$UI" || fail "older-copy import not announced"
for f in "$ROOT_DIR"/webroot/i18n/*.json; do
  for k in cfg_profile_smart_include cfg_profile_smart_include_on cfg_profile_smart_include_off cfg_profile_imported_older cfg_profile_imported_skipped; do
    grep -q "\"$k\"" "$f" || fail "$k missing in ${f##*/}"
  done
done
echo "PASS config legacy import: old copies open (intact or not), saves stay one .asb, Smart learning optional"
)

t_config_lock_contract() (
# Config writer lease contract: no blind lock deletion, no orphan timeout without evidence.
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
WRITER="$ROOT_DIR/runtime/asb_config_safe.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
MOD="$TMP/module"
STATE="$TMP/state"
mkdir -p "$MOD/config" "$STATE"
cp "$ROOT_DIR/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT_DIR/config/governor.conf.shipped" "$MOD/config/governor.conf.shipped"

run_writer() {
  MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" sh "$WRITER" "$@"
}
need() { grep -Fqx "$2" "$1" >/dev/null || { echo "FAIL: missing [$2] in $1" >&2; exit 1; }; }

# A dead owner whose lease is older than the conservative stale threshold may be reclaimed.
mkdir "$STATE/config.lock"
printf '%s\n' '999999' > "$STATE/config.lock/pid"
touch -d '90 seconds ago' "$STATE/config.lock"
run_writer set gnss_trim 0 >/dev/null
need "$MOD/config/governor.conf" 'gnss_trim=0'
need "$STATE/config_last_txn" 'result_class=success'
grep -q '^lock_recovered=stale_owner=999999,owner_state=pid_present,age=' "$STATE/config_last_txn" || {
  echo 'FAIL: stale PID reclaim provenance absent' >&2; exit 1;
}
[ ! -d "$STATE/config.lock" ] || { echo 'FAIL: successful writer left lock behind' >&2; exit 1; }

# A V63/interrupted legacy lock can have no pid at all. It is safe to reclaim only after the
# exact same conservative age threshold: fresh metadata-less acquisition is still protected.
mkdir "$STATE/config.lock"
touch -d '90 seconds ago' "$STATE/config.lock"
run_writer set gnss_trim 1 >/dev/null
need "$MOD/config/governor.conf" 'gnss_trim=1'
grep -q '^lock_recovered=stale_owner=missing,owner_state=missing_metadata,age=' "$STATE/config_last_txn" || {
  echo 'FAIL: stale pid-less reclaim provenance absent' >&2; exit 1;
}
[ ! -d "$STATE/config.lock" ] || { echo 'FAIL: pid-less stale reclaim left lock behind' >&2; exit 1; }

# Malformed historical pid metadata also has no trustworthy owner identity, but may only be
# reclaimed after the stale threshold.
mkdir "$STATE/config.lock"
printf '%s\n' 'not-a-pid' > "$STATE/config.lock/pid"
touch -d '90 seconds ago' "$STATE/config.lock"
run_writer set gnss_trim 0 >/dev/null
grep -q '^lock_recovered=stale_owner=missing,owner_state=invalid_metadata,age=' "$STATE/config_last_txn" || {
  echo 'FAIL: invalid pid reclaim provenance absent' >&2; exit 1;
}
[ ! -d "$STATE/config.lock" ] || { echo 'FAIL: invalid-pid stale reclaim left lock behind' >&2; exit 1; }

# Fresh pid-less metadata can be in the post-mkdir acquisition window and must not be stolen.
mkdir "$STATE/config.lock"
if MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" ASB_CONFIG_LOCK_WAIT_TICKS=2 \
  sh "$WRITER" set gnss_trim 1 >/dev/null 2>&1; then
  echo 'FAIL: writer stole fresh pid-less lock' >&2; exit 1
fi
need "$STATE/config_last_txn" 'result_class=lock_live'
need "$STATE/config_last_txn" 'lock_owner=missing'
need "$STATE/config_last_txn" 'lock_owner_state=missing_metadata'
rm -f "$STATE/config.lock/pid" "$STATE/config.lock/started"
rmdir "$STATE/config.lock"

# A live owner must never be stolen, even if directory mtime is old. Shorten only test wait.
mkdir "$STATE/config.lock"
printf '%s\n' "$$" > "$STATE/config.lock/pid"
touch -d '90 seconds ago' "$STATE/config.lock"
if MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" ASB_CONFIG_LOCK_WAIT_TICKS=2 \
  sh "$WRITER" set gnss_trim 1 >/dev/null 2>&1; then
  echo 'FAIL: writer stole live lock' >&2; exit 1
fi
need "$STATE/config_last_txn" 'result_class=lock_live'
need "$STATE/config_last_txn" "lock_owner=$$"
need "$STATE/config_last_txn" 'lock_owner_state=pid_present'
grep -q '^lock_age=' "$STATE/config_last_txn" || { echo 'FAIL: live lock age absent' >&2; exit 1; }
need "$STATE/config_last_txn" 'lock_path=config.lock'
POLICY_JSON="$TMP/effective_policy.json"
MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" sh "$ROOT_DIR/tools/asb_effective_policy.sh" > "$POLICY_JSON" 2>/dev/null
python3 - "$POLICY_JSON" "$$" <<'PY'
import json, sys
with open(sys.argv[1], encoding='utf-8') as fh:
    txn = json.load(fh)['config_last_txn']
assert txn['lock_owner'] == sys.argv[2], txn
assert txn['lock_owner_state'] == 'pid_present', txn
assert isinstance(txn['lock_age'], int) and txn['lock_age'] >= 0, txn
PY
rm -f "$STATE/config.lock/pid" "$STATE/config.lock/started"
rmdir "$STATE/config.lock"

echo 'PASS config lock lease contract'
)

t_config_ownership_registry() (
# Contract: every governor.conf key has one explicit ownership class and consumer;
# public keys match WebUI, and native/shell metadata cannot drift from the implementations.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CONF="$ROOT/config/governor.conf"
REG="$ROOT/config/key_ownership.tsv"
LINT="$ROOT/tools/asb_lint.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL config ownership registry: $*" >&2; exit 1; }

[ -f "$CONF" ] || fail 'governor.conf missing'
[ -f "$REG" ] || fail 'key_ownership.tsv missing'
[ -f "$LINT" ] || fail 'asb_lint.sh missing'
sh -n "$LINT"

awk -F= '/^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=/{k=$1; sub(/^[[:space:]]+/, "", k); sub(/[[:space:]]+$/, "", k); print k}' "$CONF" | sort > "$TMP/conf"
awk -F'|' '
  /^[[:space:]]*#/ || /^[[:space:]]*$/ {next}
  NF != 4 {print "malformed row " NR > "/dev/stderr"; bad=1; next}
  $1 !~ /^[A-Za-z_][A-Za-z0-9_]*$/ {print "invalid key " $1 > "/dev/stderr"; bad=1}
  $2 !~ /^(user|advanced|internal)$/ {print "invalid class " $1 "=" $2 > "/dev/stderr"; bad=1}
  $3 !~ /^[a-z_][a-z0-9_]*$/ {print "invalid intent " $1 "=" $3 > "/dev/stderr"; bad=1}
  $4 !~ /^(shell|native|both)$/ {print "invalid consumer " $1 "=" $4 > "/dev/stderr"; bad=1}
  {print $1}
  END {exit bad}
' "$REG" | sort > "$TMP/registry" || fail 'registry row format/class vocabulary'
[ "$(wc -l < "$TMP/conf")" = "332" ] || fail "expected 332 config keys, got $(wc -l < "$TMP/conf")"
[ "$(wc -l < "$TMP/registry")" = "332" ] || fail "expected 332 registry keys, got $(wc -l < "$TMP/registry")"
[ "$(uniq -d "$TMP/registry" | wc -l)" = "0" ] || fail "duplicate registry keys: $(uniq -d "$TMP/registry" | tr '\n' ' ')"
diff -u "$TMP/conf" "$TMP/registry" >/dev/null || fail 'registry key set differs from governor.conf'
grep -qx 'kernel_sched_stats|advanced|webui_sensitive|shell' "$REG" || fail 'kernel_sched_stats consumer is not pinned to shell'
grep -qx 'CAMERA_PREVIEW_TNR|user|webui_standard|shell' "$REG" || fail 'CAMERA_PREVIEW_TNR consumer is not pinned to shell'
for _kc_key in io_scheduler mglru_mode kernel_mglru_min_ttl kernel_timer_migration kernel_sched_nr_migrate kernel_sched_autogroup kernel_sched_child_runs_first kernel_hrtimer_migration kernel_lpm_prediction kernel_usb_autosuspend kernel_rt_boost kernel_bore; do
  grep -qx "$_kc_key|advanced|webui_sensitive|shell" "$REG" || fail "$_kc_key consumer is not pinned to shell"
done
grep -qx 'net_mtu_probing|advanced|webui_sensitive|shell' "$REG" || fail 'net_mtu_probing consumer is not pinned to shell'
grep -oE '!strcmp\(k, "[A-Za-z_][A-Za-z0-9_]*"\)' "$ROOT/src/asb_config.h" \
  | sed 's/.*"\([A-Za-z_][A-Za-z0-9_]*\)".*/\1/' | sort -u > "$TMP/native"
cat "$ROOT"/runtime/*.sh "$ROOT"/common/*.sh "$ROOT"/profiles/*.sh "$ROOT"/*.sh > "$TMP/shell"
awk -F'|' '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {print $1 "|" $4}' "$REG" | while IFS='|' read -r key consumer; do
  grep -Fqx "$key" "$TMP/native" && native=1 || native=0
  grep -Eq "(^|[^A-Za-z0-9_])${key}([^A-Za-z0-9_]|$)" "$TMP/shell" && shell=1 || shell=0
  case "$consumer:$native:$shell" in
    native:1:*|both:1:1|shell:0:1) : ;;
    *) echo "$key=$consumer(native=$native,shell=$shell)" ;;
  esac
done > "$TMP/consumer_bad"
[ ! -s "$TMP/consumer_bad" ] || fail "consumer drift: $(tr '\n' ' ' < "$TMP/consumer_bad")"

sed -n '/const CFG_ITEMS = \[/,/^\];/p' "$ROOT/webroot/index.html" \
  | grep -oE "key:'[A-Za-z_][A-Za-z0-9_]*'" | sed "s/key:'//;s/'//" | sort -u > "$TMP/cards"
# The PEQ renderer exposes one target selector and 27 output/band controls dynamically.
for _route in speaker wired bt; do
  for _band in 0 1 2; do
    for _field in f q g; do printf 'dsp_eq_%s_b%s_%s\n' "$_route" "$_band" "$_field"; done
  done
done >> "$TMP/cards"
printf 'dsp_eq_target\n' >> "$TMP/cards"
sort -u "$TMP/cards" > "$TMP/cards.all"; mv "$TMP/cards.all" "$TMP/cards"
[ "$(wc -l < "$TMP/cards")" = "182" ] || fail "expected 182 WebUI cards, got $(wc -l < "$TMP/cards")"
_card_bad="$(while IFS= read -r key; do
  cls="$(awk -F'|' -v k="$key" '$1==k {print $2; exit}' "$REG")"
  case "$cls" in user|advanced) : ;; *) printf '%s ' "$key" ;; esac
done < "$TMP/cards")"
[ -z "$_card_bad" ] || fail "card(s) internal or unregistered: $_card_bad"
_public="$(awk -F'|' '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} ($2=="user" || $2=="advanced") {print $1}' "$REG" | sort)"
_public_stale="$(printf '%s\n' "$_public" | while IFS= read -r key; do grep -Fqx "$key" "$TMP/cards" || printf '%s ' "$key"; done)"
[ -z "$_public_stale" ] || fail "public registry key(s) without WebUI card: $_public_stale"

for cls in user advanced internal; do
  n="$(awk -F'|' -v c="$cls" '$2==c {n++} END{print n+0}' "$REG")"
  [ "$n" -gt 0 ] || fail "ownership class $cls is unused"
done

grep -Fq 'Config Key Ownership' "$LINT" || fail 'lint does not enforce ownership registry'
grep -Fq 'config ownership key-set drift' "$LINT" || fail 'lint lacks key-set drift failure'
grep -Fq 'WebUI/ownership drift' "$LINT" || fail 'lint lacks WebUI ownership boundary failure'

# Every WebUI card must survive an update.
#
# common/install.sh carries user values across a reinstall using a hand-written
# _user_keys list. Two cards were added without being put on it, so their values were
# silently dropped on every update - indistinguishable, from the user's side, from a
# tweak that does not save. Nothing checked this, so nothing caught it.
_uk="$(awk '/_user_keys="/{f=1} f{printf "%s ", $0} f&&/"[[:space:]]*$/{exit}' "$ROOT/common/install.sh" | sed 's/.*_user_keys="//;s/".*//;s/\\\\//g')"
_missing=""
for _c in $(grep -oE "\{ key:'[A-Za-z_][A-Za-z_0-9]*'" "$ROOT/webroot/index.html" \
            | sed "s/.*key:'//;s/'//" | sort -u); do
  case " $_uk " in *" $_c "*) : ;; *) _missing="$_missing $_c" ;; esac
done
[ -z "$_missing" ] || fail "cards missing from install.sh _user_keys:$_missing"
# fix240: the snapshot that outlives the module had its own, shorter copy of the list - five
# cards added later (Keep Apps In Memory, Bluetooth link stability, Leave Bad Wi-Fi, Wi-Fi power
# save, LSPosed log) were not in it, so a reinstall after removal reset them.
_sk="$(awk '/^  _keys="audio_profile/{f=1} f{printf "%s ", $0} f&&/"[[:space:]]*$/{exit}' "$ROOT/common/install.sh" | sed 's/.*_keys="//;s/".*//;s/\\\\//g')"
[ -n "$_sk" ] || fail "snapshot key list not found"
_missing=""
for _c in $(grep -oE "\{ key:'[A-Za-z_][A-Za-z_0-9]*'" "$ROOT/webroot/index.html" \
            | sed "s/.*key:'//;s/'//" | sort -u); do
  case " $_sk " in *" $_c "*) : ;; *) _missing="$_missing $_c" ;; esac
done
[ -z "$_missing" ] || fail "cards missing from the install.sh settings snapshot:$_missing"

echo 'PASS config ownership registry contract (332 keys; 64 user, 118 advanced, 150 internal)'
)

t_config_metadata_coherence_buildfix1() (
# CI buildfix1: a checkout mixed the dev64 WebUI cards with the older 237-key
# config/registry metadata. Pin the coherent dev64+ state and prove that the exact
# stale mixture is rejected while the three corrective files make lint green.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CONF="$ROOT/config/governor.conf"
SHIPPED="$ROOT/config/governor.conf.shipped"
REG="$ROOT/config/key_ownership.tsv"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL config metadata coherence buildfix1: $*" >&2; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "$3"; }
keys='ui_recents_memory ui_recents_corner_radius ui_smooth_corners ui_nav_handle_autohide feel_pointer_speed feel_gesture_mistouch feel_game_memc feel_dc_dimming'

for key in $keys; do
  grep -Fqx "$key|user|webui_standard|shell" "$REG" || fail "$key is not a public user row"
  grep -Fqx "$key=stock" "$CONF" || fail "$key default missing from governor.conf"
  grep -Fqx "$key=stock" "$SHIPPED" || fail "$key default missing from governor.conf.shipped"
done
cmp -s "$CONF" "$SHIPPED" || fail 'active and shipped config copies differ'
shape="$(cd "$ROOT" && grep -oE "key:'[a-zA-Z0-9_]+'[^}]*(opts:\[[^]]*\]|min:-?[0-9]+, max:[0-9]+)" webroot/index.html \
  | sed -E "s/.*key:'([a-zA-Z0-9_]+)'.*(opts:\[[^]]*\]|min:-?[0-9]+, max:[0-9]+)/\1=\2/" \
  | sort | md5sum | cut -c1-12)"
[ "$shape" = 936b1b152739 ] || fail "unexpected computed WebUI shape: $shape"
grep -Fqx "# CONFIG_SHAPE=$shape" "$CONF" || fail 'governor.conf shape is stale'
grep -Fqx "# CONFIG_SHAPE=$shape" "$SHIPPED" || fail 'shipped config shape is stale'
schema="$(grep -m1 'echo [0-9]* > /data/adb/asb/config_schema' "$ROOT/common/install.sh" \
  | grep -oE 'echo [0-9]+' | grep -oE '[0-9]+')"
[ "$schema" = 6 ] || fail "config schema changed unexpectedly: $schema"

mkdir "$TMP/stale"
cp -R "$ROOT/." "$TMP/stale/"
python3 - "$TMP/stale" <<'PY' || fail 'could not construct stale metadata fixture'
from pathlib import Path
import shutil
import sys
root = Path(sys.argv[1])
# Other parallel host tests may import helper modules while this fixture is copied.
# Generated bytecode is not source input and must not add unrelated lint findings.
for cache in root.rglob('__pycache__'):
    shutil.rmtree(cache)
# ZIP timestamp rounding and test order must not turn this two-error fixture into a
# timestamp-warning test. Content drift is still checked by lint's regeneration gate.
for rel in ('config/profile_bounds.generated.sh', 'src/asb_fsm_bounds.generated.h'):
    (root / rel).touch()
keys = {'ui_recents_memory', 'ui_recents_corner_radius', 'ui_smooth_corners',
        'ui_nav_handle_autohide', 'feel_pointer_speed', 'feel_gesture_mistouch',
        'feel_game_memc', 'feel_dc_dimming'}
for rel in ('config/governor.conf', 'config/governor.conf.shipped', 'config/key_ownership.tsv'):
    path = root / rel
    kept = []
    for line in path.read_text(encoding='utf-8').splitlines(keepends=True):
        separator = '|' if rel.endswith('.tsv') else '='
        if line.split(separator, 1)[0] not in keys:
            kept.append(line)
    text = ''.join(kept)
    if separator == '=':
        text = text.replace('# CONFIG_SHAPE=936b1b152739',
                            '# CONFIG_SHAPE=928eea600217', 1)
    path.write_text(text, encoding='utf-8')
PY
if (cd "$TMP/stale" && MODE=RELEASE_STRICT bash tools/asb_lint.sh) > "$TMP/before.log" 2>&1; then
  fail 'stale 237-key metadata with dev64 WebUI cards passed lint'
fi
need "$TMP/before.log" 'internal-or-unregistered-cards=[feel_dc_dimming feel_game_memc feel_gesture_mistouch feel_pointer_speed ui_nav_handle_autohide ui_recents_corner_radius ui_recents_memory ui_smooth_corners ] stale-public-keys=[]' 'ownership drift no longer reproduces the CI failure'
need "$TMP/before.log" 'config shape changed (928eea600217 -> 936b1b152739) but nothing says the schema moved.' 'shape drift no longer reproduces the CI failure'
if ! grep -Fq 'Lint: ❌ 2 errors  ⚠️  0 warnings' "$TMP/before.log"; then cat "$TMP/before.log" >&2; fail 'stale fixture has unexpected additional lint findings'; fi

cp "$CONF" "$TMP/stale/config/governor.conf"
cp "$SHIPPED" "$TMP/stale/config/governor.conf.shipped"
cp "$REG" "$TMP/stale/config/key_ownership.tsv"
(cd "$TMP/stale" && MODE=RELEASE_STRICT bash tools/asb_lint.sh) > "$TMP/after.log" 2>&1 || {
  cat "$TMP/after.log" >&2
  fail 'three coherent metadata files did not repair the stale fixture'
}
need "$TMP/after.log" 'config shape matches the recorded fingerprint (schema 6)' 'schema 6 coherence was not reported'
need "$TMP/after.log" 'Lint: ❌ 0 errors  ⚠️  0 warnings' 'corrected fixture is not lint-clean'
echo 'PASS config metadata coherence buildfix1: eight public dev64 cards, synchronized 332-key configs, shape 936b1b152739/schema 6, exact stale-CI failure and three-file repair'
)

t_config_restore_outcome_runtime() (
# Runtime (fix142): applying a saved configuration reports what it did - how many settings the
# file carries and how many it changed - and the WebUI turns save/apply into an outcome panel
# in the window instead of a two-second toast and a dialog left as it was.
#
# A user: "it is not clear whether the backup was saved or applied - the window does not
# close until I close it myself". Saving to a folder left the dialog unchanged; opening a
# file only selected it (a toast said "press Apply") and the user read it as applied.
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
HELPER="$ROOT_DIR/tools/asb_config_backup.sh"
W="$ROOT_DIR/webroot/index.html"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL config restore outcome: $*" >&2; exit 1; }
MOD="$TMP/module"; STATE="$TMP/state"; SMART="$TMP/smart"
mkdir -p "$MOD/config" "$MOD/runtime" "$STATE" "$SMART"
cp "$ROOT_DIR/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT_DIR/runtime/asb_config_safe.sh" "$MOD/runtime/asb_config_safe.sh"
run() { MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" ASB_SMART_STATE="$SMART" ASB_SMART_RESTORE_SKIP_DAEMON=1 TMPDIR="$TMP" sh "$HELPER" "$@"; }
KEYS='gnss_trim night_modem_idle doze_level wifi_country'
run create daily $KEYS >/dev/null
# Change two of the four settings, then apply the saved copy: 4 in the file, 2 changed back.
sed -i -e 's/^gnss_trim=.*/gnss_trim=9/' -e 's/^doze_level=.*/doze_level=9/' "$MOD/config/governor.conf"
grep -q '^gnss_trim=9' "$MOD/config/governor.conf" || fail "fixture edit did not take"
out="$(run restore daily $KEYS)" || fail "restore failed: $out"
printf '%s\n' "$out" | grep -x 'restored=daily' >/dev/null || fail "no restored= line: $out"
printf '%s\n' "$out" | grep -x 'keys=4' >/dev/null || fail "settings in the file not reported: $out"
printf '%s\n' "$out" | grep -x 'changed=2' >/dev/null || fail "changed count wrong: $out"
out="$(run restore daily $KEYS)"
printf '%s\n' "$out" | grep -x 'changed=0' >/dev/null || fail "a second apply reports changes: $out"
[ -z "$(ls "$TMP" | grep asb_restore_before)" ] || fail "temporary copy left behind"

# WebUI wiring (the flow itself was driven in Chromium for this change).
grep -q 'function cfgProfileShowResult(res)' "$W" || fail "no outcome panel"
grep -q "if (_cfgProfile.result) { cfgProfilePaintResult(body); return; }" "$W" || fail "outcome not painted in the window"
grep -q "cfg_res_saved_file_title" "$W" || fail "saving to a folder still leaves the dialog unchanged"
grep -q "const settingsDone = /(^|\\\\n)restored=/.test(detail);" "$W" || fail "a Smart-only failure still reads as nothing restored"
grep -q "cfg_res_opened_banner" "$W" || fail "an opened file is not marked as not applied"
grep -q "if (_cfgProfile.resultLeft <= 0) { cfgProfileResultStop(); cfgProfileClose(); return; }" "$W" || fail "a clean success does not close itself"
for f in "$ROOT_DIR"/webroot/i18n/*.json; do
  grep -q '"cfg_res_opened_banner"' "$f" && grep -q '"cfg_res_applied_title"' "$f" || fail "outcome strings missing in ${f##*/}"
done
echo "PASS config restore outcome: keys/changed reported; save and apply answer in the window"
)

t_config_safety() (
# Config parser clamps and rejects out-of-range values (src/asb_config.h), built with -Werror.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CCX="${HOST_CC:-${CC:-}}"
[ -n "$CCX" ] || for c in cc gcc clang; do command -v "$c" >/dev/null 2>&1 && { CCX="$c"; break; }; done
[ -n "$CCX" ] || { echo "FAIL config_safety: no host C compiler" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_c_config_safety > "$T/t.c"
"$CCX" -O2 -Wall -Wextra -Werror -I "$ROOT/src" "$T/t.c" -o "$T/t"
"$T/t"
)

t_config_writer() (
# config_writer — regression tests for the only runtime writer.
set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
WRITER="$ROOT_DIR/runtime/asb_config_safe.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/asb_cfg_writer.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
MOD="$TMP/module"
STATE="$TMP/state"
SNAP="$TMP/governor.conf.snapshot"
BACKUP="$TMP/backup.conf"

fail() { echo "FAIL: $*" >&2; exit 1; }
need_line() { grep -qx "$2" "$1" || fail "missing '$2' in $1"; }

mkdir -p "$MOD/config"
cp "$ROOT_DIR/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT_DIR/config/governor.conf" "$MOD/config/governor.conf.shipped"

# Source checkout must not ship a stale writer whitelist.
current_keys="$TMP/current.keys"
shipped_keys="$TMP/shipped.keys"
sed -n -E 's/^[[:space:]]*([A-Za-z0-9_]+)=.*/\1/p' "$ROOT_DIR/config/governor.conf" | sort -u > "$current_keys"
sed -n -E 's/^[[:space:]]*([A-Za-z0-9_]+)=.*/\1/p' "$ROOT_DIR/config/governor.conf.shipped" | sort -u > "$shipped_keys"
diff -u "$current_keys" "$shipped_keys" >/dev/null || fail "governor.conf.shipped key set is stale"

run_writer() {
  MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" sh "$WRITER" "$@"
}

# Upgrade compatibility: a retained active config can predate current schema keys.
# They remain closed to the shipped schema, but must be appendable by WebUI rather
# than reported as "unknown key" and left visually disabled.
sed -i '/^gnss_trim=/d; /^night_modem_idle=/d' "$MOD/config/governor.conf"
run_writer set gnss_trim 1 >/dev/null
run_writer set night_modem_idle 1 >/dev/null
need_line "$MOD/config/governor.conf" "gnss_trim=1"
need_line "$MOD/config/governor.conf" "night_modem_idle=1"
if run_writer set ace5_unknown_toggle 1 >/dev/null 2>&1; then
  fail "unknown key was accepted through shipped-schema fallback"
fi

# Ace 5 legacy recovery: older WebUI could leave enter above its former Smart
# ceiling. An unrelated setting must recover only that stale pair atomically,
# record why it did so, and then preserve the normal refusal for an explicit
# invalid thermal edit.
sed -i 's/^sustained_temp_enter=.*/sustained_temp_enter=70/' "$MOD/config/governor.conf"
run_writer set gnss_trim 1 >/dev/null
need_line "$MOD/config/governor.conf" "sustained_temp_enter=70"
need_line "$MOD/config/governor.conf" "sustained_temp_ceiling=70"
need_line "$STATE/config_last_txn" "recovery=legacy_thermal_ceiling"
if run_writer set sustained_temp_ceiling 68 >/dev/null 2>&1; then
  fail "explicit invalid thermal ceiling was accepted"
fi
need_line "$MOD/config/governor.conf" "sustained_temp_ceiling=70"

# F-02: a thermal overlay above 100 used to become a negative multiplier and
# make the writer silently skip the safety cap. Both values must be rejected.
if run_writer set thermal_overlay_pct 999 >/dev/null 2>&1; then
  fail "unsafe thermal_overlay_pct was accepted"
fi
if run_writer set thermal_junction_hard_c 0 >/dev/null 2>&1; then
  fail "unsafe thermal_junction_hard_c was accepted"
fi
need_line "$MOD/config/governor.conf" "thermal_overlay_pct=18"
need_line "$MOD/config/governor.conf" "thermal_junction_hard_c=95"

# ASB-04: the transaction boundary must reject malformed or out-of-range values
# before they reach a persisted config, not only rely on WebUI slider constraints.
for _pair in \
  'heavy_load_enter nan' \
  'gpu_idle_trim_pct -100' \
  'gpu_video_max_pct 999' \
  'smart_media_guard 2' \
  'gaming_confirm_ticks 0' \
  'thermal_throttle_temp 0' \
  'device_bounds_override 999'; do
  set -- $_pair
  if run_writer set "$1" "$2" >/dev/null 2>&1; then
    fail "unsafe $1=$2 was accepted"
  fi
done
need_line "$MOD/config/governor.conf" "heavy_load_enter=20.0"
need_line "$MOD/config/governor.conf" "gpu_idle_trim_pct=12"
need_line "$MOD/config/governor.conf" "gaming_confirm_ticks=6"
need_line "$MOD/config/governor.conf" "smart_media_guard=0"
run_writer set smart_media_guard 1 >/dev/null
need_line "$MOD/config/governor.conf" "smart_media_guard=1"
run_writer set net_mtu_probing on >/dev/null
need_line "$MOD/config/governor.conf" "net_mtu_probing=on"
if run_writer set net_mtu_probing always >/dev/null 2>&1; then
  fail "net_mtu_probing=always was accepted"
fi
need_line "$MOD/config/governor.conf" "net_mtu_probing=on"

# A linked slider update must commit both keys and its snapshot under one lock.
run_writer set-many --snapshot "$SNAP" \
  sustained_temp_enter 60 sustained_temp_mode manual >/dev/null
need_line "$MOD/config/governor.conf" "sustained_temp_enter=60"
need_line "$MOD/config/governor.conf" "sustained_temp_mode=manual"
need_line "$SNAP" "sustained_temp_enter=60"
need_line "$SNAP" "sustained_temp_mode=manual"

# Ace 5 regression: moving the WebUI thermal slider above the previous smart
# ceiling must stage the linked ceiling in the same transaction. In particular,
# 70 is a valid inclusive upper bound, not a writer failure.
run_writer set-many --snapshot "$SNAP" \
  sustained_temp_enter 70 sustained_temp_ceiling 70 sustained_temp_mode manual >/dev/null
need_line "$MOD/config/governor.conf" "sustained_temp_enter=70"
need_line "$MOD/config/governor.conf" "sustained_temp_ceiling=70"
need_line "$MOD/config/governor.conf" "sustained_temp_mode=manual"
need_line "$SNAP" "sustained_temp_enter=70"
need_line "$SNAP" "sustained_temp_ceiling=70"
need_line "$SNAP" "sustained_temp_mode=manual"

# F-03: malformed imports must leave the active configuration untouched.
printf 'sustained_temp_enter=999\n' > "$BACKUP"
if run_writer import "$BACKUP" "$SNAP" sustained_temp_enter sustained_temp_mode >/dev/null 2>&1; then
  fail "invalid import was accepted"
fi
need_line "$MOD/config/governor.conf" "sustained_temp_enter=70"

# A valid import is applied as one validated transaction and updates the snapshot.
printf 'sustained_temp_enter=62\nsustained_temp_mode=manual\n' > "$BACKUP"
run_writer import "$BACKUP" "$SNAP" sustained_temp_enter sustained_temp_mode >/dev/null
need_line "$MOD/config/governor.conf" "sustained_temp_enter=62"
need_line "$MOD/config/governor.conf" "sustained_temp_mode=manual"
need_line "$SNAP" "sustained_temp_enter=62"
need_line "$SNAP" "sustained_temp_mode=manual"

# ASB config self-heal: a force-stop mid-write (or a truncated restore) can leave required
# scalars empty or gone, which made _validate die on the first one and blocked EVERY unrelated
# WebUI write - zygisk_enabled included - with "missing or non-numeric sustained_temp_enter".
# The writer must backfill the missing required keys from the shipped copy, record that it did
# so, and still apply the unrelated edit, so the user is never locked out of their own settings.
cp "$MOD/config/governor.conf.shipped" "$MOD/config/governor.conf"
sed -i 's/^sustained_temp_enter=.*/sustained_temp_enter=/' "$MOD/config/governor.conf"
sed -i '/^thermal_throttle_temp=/d' "$MOD/config/governor.conf"
exp_enter="$(sed -n 's/^sustained_temp_enter=//p' "$MOD/config/governor.conf.shipped" | head -n1)"
exp_tt="$(sed -n 's/^thermal_throttle_temp=//p' "$MOD/config/governor.conf.shipped" | head -n1)"
run_writer set gnss_trim 1 >/dev/null || fail "corrupt config blocked an unrelated write"
need_line "$MOD/config/governor.conf" "gnss_trim=1"
need_line "$MOD/config/governor.conf" "sustained_temp_enter=$exp_enter"
need_line "$MOD/config/governor.conf" "thermal_throttle_temp=$exp_tt"
grep -q '^recovery=.*shipped_backfill' "$STATE/config_last_txn" || fail "self-heal was not recorded"
# Both repairs in one transaction: the legacy thermal repair must append to the backfill
# note, not replace it, so config_last_txn reports every recovery that was applied.
cp "$MOD/config/governor.conf.shipped" "$MOD/config/governor.conf"
sed -i 's/^sustained_temp_enter=.*/sustained_temp_enter=70/; /^thermal_throttle_temp=/d' "$MOD/config/governor.conf"
run_writer set gnss_trim 1 >/dev/null || fail "corrupt legacy config blocked an unrelated write"
need_line "$MOD/config/governor.conf" "sustained_temp_ceiling=70"
grep -q '^recovery=shipped_backfill:[0-9]*,legacy_thermal_ceiling$' "$STATE/config_last_txn" || fail "legacy thermal repair dropped the backfill note"
# Gate: a config that merely predates an OPTIONAL key is not corrupt. The writer must NOT
# resurrect other absent optional keys behind the user's back on an unrelated write.
cp "$MOD/config/governor.conf.shipped" "$MOD/config/governor.conf"
sed -i '/^gnss_trim=/d; /^night_modem_idle=/d' "$MOD/config/governor.conf"
run_writer set gnss_trim 1 >/dev/null
grep -q '^night_modem_idle=' "$MOD/config/governor.conf" && fail "optional key resurrected without a wipe"
grep -q '^recovery=.*shipped_backfill' "$STATE/config_last_txn" && fail "self-heal fired on a non-corrupt config"

echo "PASS config writer"
)

t_contract_bundle() (
# Source-pin contracts bundled into one script (fix98).
#
# Each section is one former tests/test_<name>.sh, verbatim, run in its own subshell so
# its variables, traps and early "exit 0" skips stay local. They were ~40 separate files
# of 10-200 ms each; the runtime tests that wait on real timers stay separate so the
# parallel regression runner can overlap them. Add a new source-pin contract as a new
# section here rather than a new file.

# ==== action_helper_order_contract ====================================================================
(
# Contract: action.sh never calls a helper before the line that defines it.
# A fix44 block called _st above its definition and the report printed "_st: not found".
set -u
A="$(cd "$(dirname "$0")/.." && pwd)/action.sh"
fail=0
for h in _st _cfg _feat _s _f _join; do
  d="$(grep -n "^$h() *{" "$A" | sed -n '1p' | cut -d: -f1)"
  [ -n "$d" ] || continue
  u="$(grep -nE "(\\\$\\(|^[[:space:]]*|[;&|] *)$h " "$A" | grep -v "^$d:" | sed -n '1p' | cut -d: -f1)"
  [ -n "$u" ] && [ "$u" -lt "$d" ] && { echo "FAIL action helper order: $h used on line $u, defined on line $d" >&2; fail=1; }
done
[ "$fail" = 0 ] && echo "PASS action helper order"
exit "$fail"

) || { echo "FAIL in bundled contract: action_helper_order_contract" >&2; exit 1; }

# ==== action_i18n_contract ====================================================================
(
# Contract: action.sh report translations.
#
# Every runtime/i18n/action_<lang>.sh must cover every T_* key action.sh defines, with
# the same printf placeholders in the same number - a missing %s shifts every value after
# it, and a bare % makes printf eat the rest of the line. No translation may contain a
# backslash, a backtick or "$(" - the files are sourced, not parsed.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ACTION="$ROOT/action.sh"
DIR="$ROOT/runtime/i18n"
fail=0
f() { echo "FAIL: $*" >&2; fail=1; }

# One awk pass per language: placeholder COUNTS (%s, %%, any other %), not order -
# Turkish writes the percent sign before the number ("%%%s").
_awk='
function sig(v,  r, n1, n2, n3) {
  r = v; n2 = gsub(/%%/, "", r); n1 = gsub(/%s/, "", r); n3 = gsub(/%/, "", r)
  return "s=" n1 " pct=" n2 " bare=" n3
}
function val(line,  v) { v = line; sub(/^[A-Z0-9_]+="/, "", v); sub(/"[[:space:]]*$/, "", v); return v }
FNR == NR { if ($0 ~ /^T_[A-Z0-9_]+="/) { k = $0; sub(/=.*/, "", k); if (!(k in en)) { en[k] = val($0); order[++n] = k } } next }
$0 ~ /^T_[A-Z0-9_]+="/ { k = $0; sub(/=.*/, "", k); tr[k] = val($0) }
END {
  if (n == 0) { print "no T_* defaults in action.sh"; exit }
  for (i = 1; i <= n; i++) { k = order[i]
    if (!(k in tr)) { print lang ": missing " k; continue }
    if (sig(tr[k]) != sig(en[k])) print lang ": " k " placeholders " sig(tr[k]) " != en " sig(en[k])
  }
  for (k in tr) if (!(k in en)) print lang ": unknown key " k
}'

for lang in ru uk de es pt tr id fr hy it ar zh; do
  file="$DIR/action_${lang}.sh"
  [ -f "$file" ] || { f "missing $file"; continue; }
  sh -n "$file" 2>/dev/null || f "$lang: syntax error"
  if grep -nE '\\|`|\$\(' "$file" | grep -v '^[0-9]*:#' >/dev/null; then f "$lang: shell-unsafe character"; fi
  _out="$(awk -v lang="$lang" "$_awk" "$ACTION" "$file")"
  [ -z "$_out" ] || { echo "$_out" | while IFS= read -r l; do echo "FAIL: $l" >&2; done; fail=1; }
  # Indonesian has no learning-block strings in action.sh itself; its file must carry them.
  if [ "$lang" = id ]; then
    for k in M_CONF_LOW M_SLOT M_DP0 M_WEEKDAY M_W_HOT; do
      grep -qE "(^|[; ])$k=" "$file" || f "id: missing $k"
    done
  fi
done

grep -q 'runtime/i18n/action_${_asb_lang}.sh' "$ACTION" || f "action.sh does not load the translation file"

[ "$fail" = 0 ] && echo "PASS: action i18n contract"
exit "$fail"

) || { echo "FAIL in bundled contract: action_i18n_contract" >&2; exit 1; }

# ==== asb_state_dir_fixes_contract ====================================================================
(
# fix88: findings from an OP15 /data/adb/asb snapshot.
#  - gpu_pwrlevel_floor was a one-time snapshot of max_pwrlevel (9 of 18, ASB's own earlier
#    write) that clamped every profile apply; the live thermal level is the vendor limit.
#  - capabilities.env said dsp_soundfx=0 with the effect audible: the probe runs before the
#    overlay is mounted, so the module's staged copy has to count.
#  - every Smart session was conf=low / sig=mixed (500 of 500).
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL asb state-dir fixes: $*" >&2; exit 1; }
grep -Fq 'rm -f /data/adb/asb/gpu_pwrlevel_floor' "$ROOT/service.sh" || fail "stale GPU floor snapshot not removed"
grep -Fq '_vfloor="$(cat /sys/class/kgsl/kgsl-3d0/thermal_pwrlevel 2>/dev/null)"' "$ROOT/service.sh" || fail "GPU floor not taken from the live thermal level"
grep -q 'cat "\$_floor_file"' "$ROOT/service.sh" && fail "service.sh still reads the snapshot"
grep -Fq '"$MODDIR/system/vendor/lib64/soundfx"' "$ROOT/runtime/asb_capabilities.sh" || fail "capability probe ignores the staged DSP library"
G="$ROOT/src/asb_governor.c"
grep -Fq 'static int asb_smart_session_idle_dominant(' "$G" || fail "Smart session idle/active split missing"
awk '/^static const char \*classify_confidence\(/,/^}$/' "$G" | grep 'PROFILE_SMART' >/dev/null || fail "Smart has no confidence branch"
awk '/^static const char \*classify_signature\(/,/^}$/' "$G" | grep 'PROFILE_SMART' >/dev/null || fail "Smart has no signature branch"
grep -Fq "asb_settings_put global dropbox_max_files 50" "$ROOT/service.sh" || fail "dropbox still capped so low that crash evidence is lost"
echo "PASS /data/adb/asb findings: GPU floor, DSP capability, Smart session labels"

) || { echo "FAIL in bundled contract: asb_state_dir_fixes_contract" >&2; exit 1; }

# ==== audio_live_player_contract ====================================================================
(
# Contract + fixture: "something is playing" means a live AudioPlaybackConfiguration line.
# History lines and idle players must not count (external audit fix44, P2).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0; f() { echo "FAIL audio live player: $*" >&2; fail=1; }
RX='AudioPlaybackConfiguration .*state:started'
live='  AudioPlaybackConfiguration piid:79 deviceIds:[2] type:android.media.MediaPlayer u/pid:10652/9876 state:started attr:AudioAttributes: usage=USAGE_MEDIA'
idle='  AudioPlaybackConfiguration piid:80 deviceIds:[] type:AAudio u/pid:10658/1234 state:paused attr:AudioAttributes: usage=USAGE_MEDIA'
hist='  10-07 12:01:02:123 player piid:63 state:started'
hist2='  10-07 12:01:02:123 player piid:63 event:started'
printf '%s\n' "$live" | grep -E "$RX" >/dev/null || f "live player not recognised"
printf '%s\n%s\n%s\n' "$idle" "$hist" "$hist2" | grep -E "$RX" >/dev/null && f "idle player or history counted as playing"
for file in runtime/asb_screenoff_class.sh service.sh tools/asb_diag.sh tools/logkit/_asb_logkit_common.sh tools/logkit/asb_audio_ab.sh; do
  grep -q "AudioPlaybackConfiguration .\*state:started" "$ROOT/$file" || f "$file does not use the live-player pattern"
  grep -vE '^[[:space:]]*#' "$ROOT/$file" | grep -E "player piid\.\*started|grep -q[a-zA-Z]* '?\"?state:started|\*state:started\*" >/dev/null && f "$file still matches history lines"
done
[ "$fail" = 0 ] && echo "PASS audio live player"
exit "$fail"

) || { echo "FAIL in bundled contract: audio_live_player_contract" >&2; exit 1; }

# ==== bg_bucket_restore_contract ====================================================================
(
# Contract + runtime: standby buckets forced by background trimming are recorded and
# handed back, and uninstall does it too.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/service.sh"; U="$ROOT/uninstall.sh"
fail=0; f() { echo "FAIL bg buckets: $*" >&2; fail=1; }
blk="$(sed -n '/^asb_bg_trim_apply_buckets() {/,/^}/p' "$S")"
printf '%s\n' "$blk" | grep 'am set-standby-bucket' >/dev/null && f "apply_buckets forces a bucket without recording it"
grep -q '/data/adb/asb/bg_buckets_orig' "$U" || f "uninstall does not restore recorded buckets"
# Uninstall's fallback list must be the heavy list, or an old install keeps apps in rare.
heavy="$(sed -n '/^_BG_TRIM_HEAVY="/,/^"/p' "$S" | grep -E '^[a-z]' | sort | tr '\n' ' ')"
unl="$(sed -n '/for _bp in com.facebook.katana/,/; do/p' "$U" | tr -s ' \\\n' '\n' | sed 's/;$//' | grep -E '^com\.' | sort | tr '\n' ' ')"
[ "$heavy" = "$unl" ] || f "uninstall fallback list differs from _BG_TRIM_HEAVY: [$heavy] vs [$unl]"

# Runtime: extract the two helpers and drive them with a stub am.
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/am" <<'A'
#!/bin/sh
case "$1" in
  get-standby-bucket) case "$2" in com.inst|com.daily) echo 10 ;; com.gone) echo "Error: no package" ;; *) echo 30 ;; esac ;;
  set-standby-bucket) echo "$2 $3" >> "$AMLOG" ;;
esac
A
chmod +x "$T/bin/am"
{ sed -n '/^ASB_BG_BUCKETS_ORIG=/p' "$S"; sed -n '/^asb_bg_bucket_set() {/,/^}/p;/^asb_bg_bucket_restore() {/,/^}/p;/^asb_bg_bucket_demote_idle() {/,/^}/p' "$S"; } \
  | sed "s#/data/adb/asb#$T/d#g" > "$T/h.sh"
cat >> "$T/h.sh" <<'E'
asb_bg_bucket_set com.inst rare
asb_bg_bucket_set com.inst rare
asb_bg_bucket_set com.gone rare
asb_bg_bucket_set com.msg active
asb_bg_bucket_demote_idle com.daily rare
asb_bg_bucket_demote_idle com.weekly rare
asb_bg_bucket_restore
E
AMLOG="$T/am.log" PATH="$T/bin:$PATH" bash "$T/h.sh"
grep -qx 'com.inst 10' "$T/am.log" || f "original bucket not restored"
grep -qx 'com.msg 30' "$T/am.log" || f "second app not restored"
grep -q 'com.gone' "$T/am.log" && f "uninstalled package touched"
[ "$(grep -c '^com.inst rare$' "$T/am.log")" = 2 ] || f "set not applied"
[ -f "$T/d/bg_buckets_orig" ] && f "record not cleared after restore"
grep -q '^com.daily ' "$T/am.log" && f "an app in daily use was demoted"
grep -qx 'com.weekly rare' "$T/am.log" || f "an app out of daily use was not demoted"
# Heavy apps go through the idle-only rule; aggressive without opt-in gets the periodic pass.
printf '%s\n' "$blk" | grep 'asb_bg_bucket_demote_idle "$_p" rare' >/dev/null || f "heavy apps bypass the idle-only rule"
sed -n '/allow_disruptive_bg_trim \]; then/,/return 0/p' "$S" | grep 'asb_bg_trim_periodic' >/dev/null || f "smart aggressive has no periodic pass"
[ "$fail" = 0 ] && echo "PASS bg bucket restore"
exit "$fail"

) || { echo "FAIL in bundled contract: bg_bucket_restore_contract" >&2; exit 1; }

# ==== camera_bind_requeue_contract ====================================================================
(
# Contract: every staged camera payload is queued for the boot-time bind - no comparison with
# the live file at install time (fix54 skipped on equality; fix64 drops the comparison: what
# the live path shows mid-install says nothing about what it shows after the reboot).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
I="$ROOT/common/install.sh"
fail=0; f() { echo "FAIL camera bind requeue: $*" >&2; fail=1; }
body="$(sed -n '/^asb_generate_odm_camera_binds()/,/^}/p' "$I")"
printf '%s\n' "$body" | grep 'cmp -s' >/dev/null && f 'a live-file comparison can skip the camera bind again'
printf '%s\n' "$body" | grep -F 'echo "${_obc_live}|${_obc_dst}" >> "$_obc_man"' >/dev/null || f 'camera payload no longer queued'
grep -Fq 'camera bind: ' "$ROOT/tools/asb_diag.sh" || f 'asbdiag does not show camera bind evidence'
grep -Fq 'nsenter -t 1 -m -- umount "$_ct_live"' "$I" || f 'installer does not take down its own camera bind before declaring the live tone table dirty'
# fix112: the skipped install ships no tone file and the install wipes odm_patched and the
# bind manifest, so after its reboot one more install finds stock - no disable step needed.
grep -q 'ASB_L_CAM_LIVE_DIRTY2=".*after the reboot just install ASB once more' "$ROOT/common/englishtext.sh" || f 'dirty-camera advice does not say "install once more after the reboot"'
# fix146: the wipe moved to asb_reset_odm_binds (before the audio stage); payloads and the
# manifest still go, only the partition's stock snapshots are kept.
_rb="$(sed -n '/^asb_reset_odm_binds() {/,/^}/p' "$I")"
printf '%s\n' "$_rb" | grep -F "find \"\$_rb_root\" -type f ! -name '*.stock' ! -name '.base_fp' -delete" >/dev/null \
  && printf '%s\n' "$_rb" | grep -F 'rm -f "${ASB_ODM_MAN:-/data/adb/asb/odm_bind_manifest.txt}"' >/dev/null \
  || f 'install no longer wipes the old odm payloads and the manifest (the advice depends on it)'
[ "$fail" = 0 ] && echo "PASS camera bind requeue contract"
exit "$fail"

) || { echo "FAIL in bundled contract: camera_bind_requeue_contract" >&2; exit 1; }

# ==== cap_source_own_write_contract ====================================================================
(
# fix74: the ceiling ASB wrote to scaling_max_freq is classified as ASB's, not as a vendor
# clamp. The classifier compared the live ceiling with the msm_performance cap, which the
# writer only touches in HEAVY/GAMING - so every Smart cap in LIGHT/MODERATE read as
# "vendor_clamp" (field OP15, 35 C: vendor_clamp_1h=424, holddown active on its own writes).
# Executable fixture: the REAL cap_source_classify() cut out of asb_governor.c.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL cap source own-write: $*" >&2; exit 1; }

grep -q 'real_max_p0, hw_ceil_p0,' "$G" || fail "status builder call changed shape"
grep -q 'g_wcache.cpu_max\[0\]);' "$G" || fail "little cluster classified without ASB's written cap"
grep -q 'g_wcache.cpu_max\[1\]);' "$G" || fail "prime cluster classified without ASB's written cap"

awk '/^static inline const char \*cap_source_classify\(/{on=1} on{print} on&&/^}/{exit}' "$G" > "$T/fn.c"
[ -s "$T/fn.c" ] || fail "cap_source_classify not found"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <string.h>
#include "fn.c"
static int bad;
static void eq(const char *got, const char *want, const char *what) {
    if (strcmp(got, want)) { printf("%s: got %s want %s\n", what, got, want); bad = 1; }
}
int main(void) {
    // OP15 LIGHT_IDLE: profile ceiling 3628800, msm cap at hw max, ASB wrote 1440000
    eq(cap_source_classify(3628800, 3628800, 1440000, 3628800, 1440000), "asb_dynamic", "own smart cap");
    eq(cap_source_classify(1440000, 3628800, 1440000, 3628800, 1440000), "asb", "own cap = profile");
    // something below what ASB wrote is still a clamp
    eq(cap_source_classify(3628800, 3628800, 1209600, 3628800, 1440000), "vendor_clamp", "real clamp");
    // somebody rewrote the node above ours
    eq(cap_source_classify(3628800, 1440000, 2000000, 3628800, 1440000), "vendor_raised", "raised");
    // no msm_performance node: ASB's own write is not a shell override
    eq(cap_source_classify(3628800, 0, 1440000, 3628800, 1440000), "asb_dynamic", "no msm, own cap");
    eq(cap_source_classify(3628800, 0, 3628800, 3628800, 0), "shell_applied", "nothing written yet");
    return bad;
}
X
cc -std=gnu11 -Wall -Werror -I"$T" "$T/t.c" -o "$T/t" || fail "fixture does not compile"
"$T/t" || fail "classification wrong"
echo "PASS cap source recognises ASB's own writes"

) || { echo "FAIL in bundled contract: cap_source_own_write_contract" >&2; exit 1; }

# ==== cfg_conflicts_contract ====================================================================
(
# WebUI tweak conflicts: choosing one side of a real contradiction switches the other side
# off in the same atomic write, so two cards can never both read "on" for a pair the
# runtime resolves behind the user's back. Dependencies are explained, never auto-enabled.
# Executable fixture: the REAL rule tables and resolver functions under node.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
fail() { echo "FAIL cfg conflicts: $*" >&2; exit 1; }

grep -q "const _fix = cfgConflictResolve(key, val, cfgCurVal);" "$H" || fail "cfgSet does not resolve conflicts"
grep -q "' set-many --snapshot ' + shQuote(snap) + ' ' +" "$H" || fail "no atomic set-many write"
grep -Fq "_fix.map(function(c) { return ' ' + shQuote(c.key) + ' ' + shQuote(c.val); }).join('')" "$H" || fail "counterparts not in the same write"
grep -Fq "_fix.forEach(function(c) { _cfgVals[c.key] = c.val; });" "$H" || fail "UI state not updated for the switched-off card"
grep -Fq "((AUDIO_DSP_KEYS.indexOf(key) >= 0 || key.indexOf('dsp_eq_') === 0) && !_fix.length) ? ' dsp' : ''" "$H" || fail "a resolved audio_profile change would take the DSP-only path"
# The pair is real: the runtime resolves it the same way.
grep -q 'eq_compat wins and the DSP is turned off outright' "$ROOT/runtime/asb_audio_apply.sh" || fail "eq_compat/DSP precedence gone from runtime - re-check the rule"
grep -q '_radio_policy_enabled' "$ROOT/runtime/asb_lpm.sh" || fail "night_modem_idle dependency no longer real"
for f in "$ROOT"/webroot/i18n/*.json; do
  for k in t_cfg_conflict_off t_cfg_needs t_cfg_idle; do
    grep -q "\"$k\"" "$f" || fail "$(basename "$f") lacks $k"
  done
done

command -v node >/dev/null 2>&1 || { echo "PASS cfg conflicts contract (no node: source pins only)"; exit 0; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
{
  sed -n '/^const CFG_ITEMS = \[/,/^\];/p' "$H"
  sed -n '/^const CFG_CONFLICTS = \[/,/^\];/p' "$H"
  sed -n '/^const CFG_REQUIRES = \[/,/^\];/p' "$H"
  for fn in cfgConflictResolve cfgRequireNotes cfgDefOf; do
    sed -n "/^function $fn(/,/^}/p" "$H"
  done
  cat <<'EOF'
let bad = 0;
const keys = CFG_ITEMS.map(function(x) { return x.key; });
function chk(c, m) { if (!c) { console.log('FAIL ' + m); bad++; } }
CFG_CONFLICTS.forEach(function(r) {
  [r.a, r.b].forEach(function(s) {
    chk(keys.indexOf(s.key) >= 0, 'conflict key ' + s.key + ' is not a setting');
    chk(!s.on(s.off), 'off value of ' + s.key + ' still counts as on');
  });
});
CFG_REQUIRES.forEach(function(r) {
  chk(keys.indexOf(r.key) >= 0 && keys.indexOf(r.needs) >= 0, 'requires keys unknown: ' + r.key);
});
function cur(map) { return function(k) { return (k in map) ? map[k] : cfgDefOf(k); }; }
let x = cfgConflictResolve('dsp_loudness', '6', cur({ audio_profile:'eq_compat' }));
chk(x.length === 1 && x[0].key === 'audio_profile' && x[0].val === 'stock', 'DSP on did not switch EQ profile off: ' + JSON.stringify(x));
x = cfgConflictResolve('audio_profile', 'eq_compat', cur({ dsp_loudness:'12' }));
chk(x.length === 1 && x[0].key === 'dsp_loudness' && x[0].val === '0', 'EQ profile did not switch DSP off: ' + JSON.stringify(x));
chk(cfgConflictResolve('audio_profile', 'hifi', cur({ dsp_loudness:'12' })).length === 0, 'hifi is not a conflict');
chk(cfgConflictResolve('dsp_loudness', '0', cur({ audio_profile:'eq_compat' })).length === 0, 'DSP off is not a conflict');
chk(cfgConflictResolve('dsp_loudness', '6', cur({ audio_profile:'stock' })).length === 0, 'no conflict with stock');
chk(cfgConflictResolve('disable_blur', '1', cur({})).length === 0, 'unrelated key touched');
let n = cfgRequireNotes('night_modem_idle', '1', cur({ radio_policy_enable:'0' }));
chk(n.length === 1 && n[0].kind === 'needs' && n[0].other === 'radio_policy_enable', 'missing master not noted');
chk(cfgRequireNotes('night_modem_idle', '1', cur({ radio_policy_enable:'1' })).length === 0, 'note with master on');
n = cfgRequireNotes('dsp_loudness', '0', cur({ dsp_bass:'5' }));
chk(n.length === 1 && n[0].kind === 'idle' && n[0].key === 'dsp_bass', 'bass left idle not noted');
chk(cfgRequireNotes('heavy_prime_escape', '0', cur({})).length === 0, 'default burst/rest noted as idle');
chk(cfgRequireNotes('doze_trim_whitelist', '1', cur({ doze_level:'night' })).length === 0, 'night doze satisfies trim');
process.exit(bad);
EOF
} > "$TMP/t.js"
node "$TMP/t.js" || fail "resolver fixture failed"
echo "PASS cfg conflicts contract"

) || { echo "FAIL in bundled contract: cfg_conflicts_contract" >&2; exit 1; }

# ==== current_scale_contract ====================================================================
(
# Contract + simulation: the governor measures the battery-current gauge scale.
# A gauge that reports half the real current (OnePlus 15) must come out near 0.5; screen-off
# time and charging must not contaminate the window.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail=0; f() { echo "FAIL current scale: $*" >&2; fail=1; }
grep -q 'current_scale_x100=%d' "$G" || f "scale not published"
[ "$(grep -c 'asb_curscale_track(metrics.misc.screen_on' "$G")" -ge 2 ] || f "not called on both tick paths"
command -v gcc >/dev/null 2>&1 || { [ "$fail" = 0 ] && echo "PASS current scale (contract only, no gcc)"; exit "$fail"; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
python3 - "$G" "$T" <<'PY' || { echo "FAIL current scale: extraction" >&2; exit 1; }
import sys
s=open(sys.argv[1]).read(); t=sys.argv[2]
a=s.index('#define ASB_CURSCALE_FILE'); b=s.index('/* Called once per tick. screen_on resets the window')
code=s[a:b].replace('"/data/adb/asb/current_scale_x100"','"%s/cs"' % t)
main=r'''
int main(int argc,char**argv){ double gauge=atof(argv[1]); int pct; int t;
 for(t=0;t<5*3600;t+=5){ g_now=t*1000L;
   double used=700.0*t/3600.0; pct=85-(int)(used*100/7300);
   int scr=(t/600)%3!=2;
   int chg=(t>=3*3600 && t<3*3600+600);    /* a charger plugged in briefly */
   asb_curscale_track(scr,pct,chg,(int)(700.0*gauge)); }
 printf("%d %d\n",g_curscale_x100,g_curscale_n); return 0;}
'''
open(t+'/t.c','w').write('#include <stdio.h>\n#include <stdlib.h>\n#include <time.h>\nstatic long g_now=0;\nstatic long asb_clock_ms(int c){(void)c;return g_now;}\nstatic long sysfs_read_long(const char*p,long d){(void)p;(void)d;return 7300000;}\n'+code+main)
PY
gcc -Wall -Werror -o "$T/t" "$T/t.c" || { echo "FAIL current scale: compile" >&2; exit 1; }
set -- $("$T/t" 0.5); [ "$1" -ge 42 ] && [ "$1" -le 58 ] && [ "$2" -ge 2 ] || f "half-reading gauge measured as $1 ($2 windows)"
rm -f "$T/cs"
set -- $("$T/t" 1.0); [ "$1" -ge 88 ] && [ "$1" -le 112 ] || f "true gauge measured as $1"
[ "$fail" = 0 ] && echo "PASS current scale"
exit "$fail"

) || { echo "FAIL in bundled contract: current_scale_contract" >&2; exit 1; }

# ==== dsp_core_cpu_contract ====================================================================
(
# fix78: the compressor gain (log10f + powf) is evaluated every ASB_COMP_EVERY frames and
# skipped below the knee instead of 48000 times a second; the limiter stays per frame.
# Host measurement at +12 dB on a 60 s music-like signal: 101 -> 45 ms CPU, output
# difference -55 dB relative, peak still under the ceiling. Runtime: same signal through the
# real core, every output sample within the ceiling.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/src/DSP_AIDL/asb_dsp_core.h"
fail() { echo "FAIL dsp core cpu: $*" >&2; exit 1; }
grep -q '#define ASB_COMP_EVERY   16' "$H" || fail "no decimation constant"
grep -q 'if (env <= c->knee_lo_lin) return 1.0f;' "$H" || fail "no below-knee shortcut"
[ "$(grep -c 'float cg = asb_core_comp_step(c, peak);' "$H")" = 2 ] || fail "a process path still evaluates the gain per frame"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <stdlib.h>
#include "asb_dsp_core.h"
#define N 96000
static float in[N*2], out[N*2];
int main(void){
  srand(3);
  for(int i=0;i<N;i++){ float e=0.3f+0.7f*fabsf(sinf(i*0.0003f)); float x=e*(0.6f*sinf(i*0.05f)+0.3f*((rand()/(float)RAND_MAX)-0.5f)); in[2*i]=x; in[2*i+1]=-x; }
  asb_core_t c={0}; asb_core_reset(&c);
  asb_core_configure_ex(&c,1,2500,-15,1,60,-2400,2,48000,1,0,300);
  for(int o=0;o<N;o+=480) asb_core_process_f32(&c,in+2*o,out+2*o,480,0);
  for(int i=0;i<N*2;i++) if (fabsf(out[i]) > c.ceiling + 1e-6f) { printf("over ceiling at %d: %f\n", i, out[i]); return 1; }
  return 0;
}
X
cc -O2 -I"$ROOT/src/DSP_AIDL" "$T/t.c" -lm -o "$T/t" && "$T/t" || fail "limiter ceiling broken"
echo "PASS DSP core evaluates the compressor gain per block"

) || { echo "FAIL in bundled contract: dsp_core_cpu_contract" >&2; exit 1; }

# ==== dsp_route_backoff_contract ====================================================================
(
# Contract: the DSP route watcher does not dump the audio service on a fixed 5 s clock.
#
# With a dsp_outputs filter set it ran `dumpsys audio` every 5 s of screen-on time - about
# 720 framework dumps an hour, nearly all returning the same route. It now backs off to
# 30 s (15 s while playing) and is pulled forward by the kernel's PCM state, which costs
# a file read instead of a binder walk.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/service.sh"
fail=0; f() { echo "FAIL dsp route backoff: $*" >&2; fail=1; }
blk="$(sed -n '/_prev_route=""/,/persist.asb.dsp.route "\$_now"/p' "$S")"
[ -n "$blk" ] || { echo "FAIL dsp route backoff: watcher block not found" >&2; exit 1; }
printf '%s\n' "$blk" | grep '_sig="$_aa_sig"' >/dev/null || f "no playback-state pull-forward"
# DSP plan D2: the PCM state is read with the shell's own read, one line per substream, so a
# 5 s look with the screen on starts no process (it was grep | tr in a subshell).
grep -q 'IFS= read -r _aa_l 2>/dev/null < "$_aa_f"' "$ROOT/runtime/asb_audio_activity.sh" || f "PCM state no longer read where the kernel has it"
grep -q 'grep -l RUNNING' "$ROOT/runtime/asb_audio_activity.sh" && f "PCM state read with a grep process again"
grep -q 'AudioOut_\*) _aa_outs=' "$ROOT/runtime/asb_audio_activity.sh" || f "no playback signal on kernels without PCM state"
printf '%s\n' "$blk" | grep '\[ "$_since" -lt "${_iv:-5}" \]' >/dev/null || f "dump not gated by the interval"
printf '%s\n' "$blk" | grep '_ivmax=30; \[ "$_play_now" = 1 \] && _ivmax=15' >/dev/null || f "back-off ceilings changed"
# The dump must come after the gate, never straight after a fixed sleep.
printf '%s\n' "$blk" | awk '/sleep 5$/ { s = NR } /_adump="\$\(dumpsys audio/ { if (s && NR - s < 3) bad = 1 } END { exit bad }' \
  || f "dumpsys audio directly after a fixed sleep"
[ "$fail" = 0 ] && echo "PASS dsp route backoff contract"
exit "$fail"

) || { echo "FAIL in bundled contract: dsp_route_backoff_contract" >&2; exit 1; }

# ==== dsp_route_release_contract ====================================================================
(
# fix77: off the selected outputs the attach daemon RELEASES the effect instead of keeping
# it attached at gain 0. An enabled effect on the global mix is non-offloadable for the
# audio policy even as a pass-through, so the stream stayed off the offload path and the
# CPU awake (dsp_outputs=speaker/bt is set on field phones). The daemon is a prebuilt, so
# the freshness gate must refuse an older binary.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
A="$ROOT/src/DSP_AIDL/asb_dsp_attach.cpp"
fail() { echo "FAIL dsp route release: $*" >&2; exit 1; }
grep -q 'int route_ok = route_allows_dsp();' "$A" || fail "daemon does not check the route before attaching"
grep -q 'if (want_on && !route_ok) {' "$A" || fail "no release branch"
grep -q 'logline("released (route not selected)");' "$A" || fail "release not logged (freshness marker)"
# the release branch must come before the attach code, or it never runs while attached
_rel="$(grep -n 'if (want_on && !route_ok) {' "$A" | cut -d: -f1)"
_att="$(grep -n 'next->set(&kAsbTypeUuid' "$A" | cut -d: -f1)"
[ "$_rel" -lt "$_att" ] || fail "release branch after the attach path"
grep -q '"released (route not selected)"[^;]*; do' "$ROOT/src/build_ndk_release.sh" || fail "freshness gate misses the release marker"
grep -q 'persist.asb.dsp.voice' "$A" || fail "voice edits do not trigger a push"
grep -q 'DSP released on purpose' "$ROOT/tools/asb_diag.sh" || fail "asbdiag reports the intended release as a failure"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
# fix79: with the screen off the route watcher still reacts to a PCM change (one pass)
grep -q '_sig_off="$_aa_sig"' "$ROOT/service.sh" || fail "screen-off route change is never noticed"
# Gated on a PCM change - plus, from fix137, one route look a minute into an idle stretch.
grep -q 'if \[ "$_sig_off" = "${_prev_sig:-}" \]; then' "$ROOT/service.sh" || fail "screen-off pass is not gated on a PCM change"
grep -Eq '(_idle_due|\{ _idle_due \|\| _ev_due; \}) && _force=1 \|\| continue' "$ROOT/service.sh" || fail "screen-off pass is not gated on a PCM change"
echo "PASS DSP released off the selected outputs"

) || { echo "FAIL in bundled contract: dsp_route_release_contract" >&2; exit 1; }

# ==== fg_uclamp_guard_contract ====================================================================
(
# One native owner handles Smart's screen transitions, Battery's short foreground lift,
# the pre-existing max correction and camera exclusion. The executable fixture drives the REAL
# production functions against a synthetic cgroup/state directory; manual profiles must not
# inherit Smart's sleep cap, and Smart/Balanced must not inherit Battery's foreground lift.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"; G="$ROOT/src/asb_governor.c"; D="$ROOT/runtime/smart_dynamic_tune.sh"
fail() { echo "FAIL fg uclamp guard contract: $*"; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "$3"; }
need "$W" 'static void writer_fg_guard(int screen_on, int smart_screen_policy,' 'native owner missing'
need "$W" 'if (g_cam_guard_on) { g_fg_max_since = 0; return; }' 'camera guard is not exclusive'
need "$W" 'if (!smart_screen_policy || cur <= 35) return;' 'manual profile inherited Smart sleep cap'
need "$W" 'if (now - g_fg_max_since < 60) return;' 'no 60 s persistence before acting'
need "$W" 'g_fg_backoff_until = now + 600' 'no stand-down when something keeps reasserting'
need "$G" 'writer_fg_guard(metrics.misc.screen_on, fsm.profile_idx == PROFILE_SMART,' 'Smart policy not scoped in governor loop'
need "$G" 'fsm.profile_idx == PROFILE_BATTERY && g_unlock_lift_now &&' 'Battery foreground lift not scoped in governor loop'
need "$G" 'fg_guard_fixes=%lu' 'corrections not published'
grep -Fq '/dev/cpuctl/foreground/cpu.uclamp.max' "$D" && fail 'shell tuner still writes foreground uclamp'
grep -Fq '_ucfg_fallback' "$D" && fail 'shell fallback writer remains'

CC=""; for c in ${HOST_CC:-} gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
if [ -z "$CC" ]; then echo 'PASS fg uclamp guard contract (source pins only)'; exit 0; fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
sed -n '/^static int    g_fg_last_good = -1;$/,/^static void writer_fg_guard(int screen_on, int smart_screen_policy,$/p' "$W" > "$T/fg.c"
# The range above ends at the function opening; append its complete body through the next brace.
awk '/^static void writer_fg_guard\(int screen_on, int smart_screen_policy,$/{on=1; next} on{print; if ($0 == "}") exit}' "$W" >> "$T/fg.c"
grep -q 'writer_fg_fallback' "$T/fg.c" || fail 'native fixture extraction failed'
cat > "$T/t.c" <<X
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#define UCLAMP_FG_MAX "$T/fg"
#define UCFG_LAST_GOOD "$T/last"
#define UCFG_RESTORE "$T/restore"
static int g_cam_guard_on = 0;
static char g_profile[24] = "smart";
static void writer_read_current_profile(char *out, size_t n) { snprintf(out, n, "%s", g_profile); }
static int sysfs_read_int(const char *path, int def) {
    FILE *f = fopen(path, "r"); int v = def;
    if (f) { if (fscanf(f, "%d", &v) != 1) v = def; fclose(f); }
    return v;
}
static int uclamp_read_pct(const char *path, int def) {
    char b[32] = {0}; FILE *f = fopen(path, "r");
    if (!f) return def;
    if (!fgets(b, sizeof(b), f)) { fclose(f); return def; }
    fclose(f);
    return !strncmp(b, "max", 3) ? 100 : (int)strtol(b, NULL, 10);
}
static int sysfs_write_int(const char *path, int value) {
    FILE *f = fopen(path, "w"); if (!f) return -1;
    int rc = fprintf(f, "%d.00\n", value) > 0 ? 0 : -1; fclose(f); return rc;
}
#include "fg.c"
static int fails = 0;
static void put_raw(const char *s) { FILE *f = fopen(UCLAMP_FG_MAX, "w"); fputs(s, f); fclose(f); }
static void put_state(const char *path, int v) { FILE *f = fopen(path, "w"); if (f) { fprintf(f, "%d\n", v); fclose(f); } }
static void reset_fg(const char *raw, const char *profile) {
    put_raw(raw); snprintf(g_profile, sizeof(g_profile), "%s", profile);
    unlink(UCFG_LAST_GOOD); unlink(UCFG_RESTORE); g_cam_guard_on = 0;
    g_fg_last_good = -1; g_fg_max_since = 0; g_fg_fix_n = 0; g_fg_fix_window = 0;
    g_fg_backoff_until = 0; g_fg_fix_total = 0;
    g_fg_lift_on = 0; g_fg_lift_saved = -1;
}
static void check(int cond, const char *what) { if (!cond) { printf("  FAIL %s\n", what); fails++; } }
int main(void) {
    reset_fg("70.00\n", "smart"); writer_fg_guard(0, 1, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 35, "Smart screen-off did not lower to 35");
    check(sysfs_read_int(UCFG_RESTORE, -1) == 70, "ordinary wake value not saved");
    check(sysfs_read_int(UCFG_LAST_GOOD, -1) == 70, "last-good not saved");
    writer_fg_guard(0, 1, 0, 80);
    check(sysfs_read_int(UCFG_RESTORE, -1) == 70, "second sleep tick overwrote restore");
    writer_fg_guard(1, 1, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 70 && access(UCFG_RESTORE, F_OK) != 0, "wake did not restore exactly once");

    reset_fg("max\n", "smart"); put_state(UCFG_LAST_GOOD, 70); writer_fg_guard(0, 1, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 35 && sysfs_read_int(UCFG_RESTORE, -1) == 70, "max was not replaced by last-good");

    reset_fg("max\n", "balanced"); writer_fg_guard(0, 1, 0, 80);
    check(sysfs_read_int(UCFG_RESTORE, -1) == 70, "balanced fallback changed");
    reset_fg("max\n", "performance"); writer_fg_guard(0, 1, 0, 80);
    check(sysfs_read_int(UCFG_RESTORE, -1) == 88, "performance fallback changed");
    reset_fg("max\n", "smart"); writer_fg_guard(0, 1, 0, 80);
    check(sysfs_read_int(UCFG_RESTORE, -1) == 55, "smart fallback changed");
    reset_fg("max\n", "battery"); writer_fg_guard(0, 1, 0, 80);
    check(sysfs_read_int(UCFG_RESTORE, -1) == 55, "battery fallback changed");

    reset_fg("35.00\n", "smart"); put_state(UCFG_LAST_GOOD, 70); put_state(UCFG_RESTORE, 100); writer_fg_guard(1, 1, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 70 && access(UCFG_RESTORE, F_OK) != 0, "legacy restore=100 survived wake");

    reset_fg("70.00\n", "balanced"); writer_fg_guard(0, 0, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 70 && access(UCFG_RESTORE, F_OK) != 0, "manual Balanced gained Smart sleep policy");

    reset_fg("max\n", "smart"); g_cam_guard_on = 1; writer_fg_guard(0, 1, 0, 80); writer_fg_guard(1, 1, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 100 && access(UCFG_RESTORE, F_OK) != 0, "camera guard was overwritten");

    reset_fg("max\n", "balanced"); put_state(UCFG_LAST_GOOD, 70);
    writer_fg_guard(1, 0, 0, 80); check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 100, "short max boost cut short");
    g_fg_max_since = time(NULL) - 61; writer_fg_guard(1, 0, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 70 && g_fg_fix_total == 1, "persistent max not corrected");

    /* fix234: only an armed Battery interaction borrows foreground uclamp. The exact shell
     * baseline returns at expiry/screen-off; higher vendor values are never lowered. */
    reset_fg("50.00\n", "battery"); writer_fg_guard(1, 0, 1, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 80 && g_fg_lift_on && g_fg_lift_saved == 50,
          "Battery interaction did not lift foreground from its saved baseline");
    writer_fg_guard(1, 0, 1, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 80 && g_fg_last_good == 50,
          "active Battery lift polluted the ordinary last-good value");
    writer_fg_guard(1, 0, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 50 && !g_fg_lift_on && g_fg_lift_saved == -1,
          "Battery foreground lift did not hand back exactly 50");

    reset_fg("70.00\n", "battery"); writer_fg_guard(1, 0, 1, 80);
    writer_fg_guard(0, 0, 1, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 70 && !g_fg_lift_on,
          "screen-off did not end the Battery foreground lift or gained Smart sleep policy");

    reset_fg("90.00\n", "battery"); writer_fg_guard(1, 0, 1, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 90 && !g_fg_lift_on,
          "Battery foreground lift lowered a higher vendor ceiling");

    reset_fg("50.00\n", "battery"); writer_fg_guard(1, 0, 1, 100);
    g_fg_max_since = time(NULL) - 61; writer_fg_guard(1, 0, 1, 100);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 100 && g_fg_fix_total == 0,
          "persistent-max correction fought an active Battery lift");
    writer_fg_guard(1, 0, 0, 100);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 50, "100%% Battery lift did not restore");

    reset_fg("50.00\n", "battery"); writer_fg_guard(1, 0, 1, 80);
    g_cam_guard_on = 1; put_raw("max\n"); writer_fg_guard(1, 0, 1, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 100, "Battery lift overwrote the camera guard");
    g_cam_guard_on = 0; writer_fg_guard(1, 0, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 50 && !g_fg_lift_on,
          "post-camera Battery handback did not restore the saved value");

    reset_fg("50.00\n", "battery"); writer_fg_guard(1, 0, 1, 80);
    snprintf(g_profile, sizeof(g_profile), "%s", "smart"); writer_fg_guard(1, 1, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 80 && !g_fg_lift_on,
          "profile switch restored stale Battery foreground value over Smart");

    reset_fg("50.00\n", "smart"); writer_fg_guard(1, 1, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 50, "Smart gained Battery foreground lift");
    reset_fg("50.00\n", "balanced"); writer_fg_guard(1, 0, 0, 80);
    check(uclamp_read_pct(UCLAMP_FG_MAX, -1) == 50, "Balanced gained Battery foreground lift");

    if (fails) return 1;
    puts("PASS fg uclamp native runtime: sleep/wake, Battery lift handback, max fallback, profile scope, camera exclusion");
    return 0;
}
X
"$CC" -std=gnu99 -Wall -Wextra -Werror -I"$T" -o "$T/t" "$T/t.c" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail 'native fixture does not compile'; }
"$T/t" || fail 'native runtime behaviour mismatch'
echo "PASS fg uclamp guard contract"

) || { echo "FAIL in bundled contract: fg_uclamp_guard_contract" >&2; exit 1; }

# ==== gpu_pwrlevel_order_contract ====================================================================
(
# fix74: a GPU ceiling lowered past the live floor is put back once the floor follows.
#
# KGSL clamps max_pwrlevel to min_pwrlevel at write time (higher index = lower clock), so
# "write ceiling 17, then floor 17" against a floor of 8 ends as max=8 min=17. The override
# check then blamed the vendor and held every GPU write for 15 s - OP15 field capture:
# max_overrides=323 backoffs=492, written 17 / observed 8 with the floor at 17.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"
fail() { printf '%s\n' "FAIL gpu pwrlevel order: $*" >&2; exit 1; }
need() { grep -Fq "$1" "$W" || fail "missing [$1]"; }

need 'int _gmax_pl_this_tick = -1;'
need 'g_wcache.last_max_pwrlevel_written = pl; _gmax_pl_this_tick = pl;'
need 'if (_gmax_pl_this_tick >= 0 && g_gpu_uses_pwrlevel && g_gpu_max_path[0]) {'
# only when the pair is consistent: a vendor floor above our ceiling is not fought
need 'if (_gmin_now < 0 || _gmin_now >= _gmax_pl_this_tick)'

# the re-check runs AFTER the floor write, or it would see the old floor
_floor="$(grep -Fn 'g_wcache.last_min_pwrlevel_written = pl;' "$W" | head -1 | cut -d: -f1)"
_fix="$(grep -Fn 'if (_gmax_pl_this_tick >= 0 && g_gpu_uses_pwrlevel' "$W" | head -1 | cut -d: -f1)"
[ -n "$_floor" ] && [ -n "$_fix" ] || fail "anchors not found"
[ "$_fix" -gt "$_floor" ] || fail "ceiling re-check precedes the floor write"

# Model of the KGSL rule the fix relies on (kgsl_pwrctrl max/min_pwrlevel_store):
# max cannot exceed min as an index, min cannot go below max.
python3 - <<'PY'
class K:
    def __init__(s, mx, mn): s.max, s.min = mx, mn
    def wmax(s, l): s.max = min(l, s.min)
    def wmin(s, l): s.min = max(l, s.max)
k = K(0, 8)            # vendor floor at 8
k.wmax(17); k.wmin(17) # the old order
assert (k.max, k.min) == (8, 17), (k.max, k.min)
if k.max != 17 and k.min >= 17: k.wmax(17)   # the fix
assert (k.max, k.min) == (17, 17), (k.max, k.min)
k = K(0, 8); k.wmax(17)                        # floor NOT ours to move (no min write)
if k.max != 17 and k.min >= 17: k.wmax(17)
assert k.max == 8                              # left alone
PY
printf '%s\n' 'PASS gpu pwrlevel order contract'

) || { echo "FAIL in bundled contract: gpu_pwrlevel_order_contract" >&2; exit 1; }

# ==== heavy_prime_escape_contract ====================================================================
(
# HEAVY prime escape: a bounded, Smart-only lift of a pinned prime ceiling. Every limit is
# the point of the feature, so each one is pinned here.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="$ROOT/src/asb_fsm.h"; G="$ROOT/src/asb_governor.c"; C="$ROOT/src/asb_config.h"
fail() { echo "FAIL heavy prime escape contract: $*"; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "$3"; }
need "$F" 'fsm->profile_idx == PROFILE_SMART' 'not limited to Smart'
need "$F" '(fsm->state == ASB_STATE_HEAVY || fsm->state == ASB_STATE_MODERATE) &&' 'not limited to HEAVY/MODERATE'
need "$F" '                  m->misc.screen_on &&' 'not limited to screen on'
need "$F" '!fsm->thermal_cap && !m->bat.charging && !m->misc.camera_active' 'thermal/charging/camera gates missing'
need "$F" 'm->misc.app_hint < ASB_APP_GAMING' 'games are not excluded'
need "$F" 'asb_config_profile_sustained_temp_exit(&g_asb_cfg, fsm->profile_idx) &&' 'die temperature gate missing'
need "$F" 'g_asb_cfg.thermal_skin_c - 8' 'skin pre-lean gate missing'
# Burst and rest are WebUI settings now; the contract is that both stay bounded.
need "$F" 'if (_now - _esc_since >= _esc_burst)' 'burst is not time-limited'
need "$F" '_esc_rest_until = _now + _esc_rest;' 'no rest period after a burst'
need "$F" 'if (_esc_burst > 60) _esc_burst = 60;' 'burst not capped at 60 s'
need "$F" 'if (_esc_rest < 10) _esc_rest = 10;' 'rest not floored at 10 s'
need "$ROOT/src/asb_config.h" 'c->prime_escape_burst_s         = 20;' 'burst default is not 20 s'
need "$ROOT/src/asb_config.h" 'c->prime_escape_rest_s          = 40;' 'rest default is not 40 s'
need "$F" 'int _need = (fsm->state == ASB_STATE_MODERATE ? 3 : 2);' 'escape does not require the prime to stay pinned (3 ticks in MODERATE)'
need "$F" 'if (_esc_streak >= _need) {' 'pinned streak no longer gates the burst'
need "$F" 'g_profile_bounds[PROFILE_BALANCED]' 'ceiling is not bounded by Balanced'
need "$F" 'g_state_level[_lvl_state]' 'bound is not the Balanced rail of the current state'
need "$F" 'int _lvl_state = (fsm->state == ASB_STATE_MODERATE) ? ASB_STATE_MODERATE' 'MODERATE burst may reach the HEAVY rail'
# The escape must sit before the caps are committed and before the thermal budget runs
# (the budget lives in the governor and is applied to the committed caps afterwards).
_e="$(grep -n 'HEAVY prime escape (Smart only)' "$F" | head -1 | cut -d: -f1)"
_c="$(grep -n 'memcmp(&new_caps, &fsm->current_caps' "$F" | head -1 | cut -d: -f1)"
[ -n "$_e" ] && [ -n "$_c" ] && [ "$_e" -lt "$_c" ] || fail "escape applied after the caps are committed"
need "$C" 'c->heavy_prime_escape           = 1;' 'default not on'
need "$C" '"heavy_prime_escape"' 'config key not parsed'
grep -q '^heavy_prime_escape=1$' "$ROOT/config/governor.conf.shipped" || fail 'shipped config lacks the key'
need "$G" 'prime_escape=%d' 'state file does not publish the escape'
need "$G" 'prime_escape: lift' 'lift edge not logged'
# Multi-cluster: on 3+ cluster SoCs the middle slot is part of the burst (trigger and lift),
# and two-cluster devices must not grow a slot - the mid index exists only when slot 2 does.
need "$F" 'int _ms = (g_cpu_policy_ids[2] >= 0 && g_cpu_policy_ids[1] >= 0) ? 1 : -1;' 'mid slot not derived from topology'
need "$F" 'int _pinned = (_pinned_prime && !asb_esc_ceiling_foreign(m, _ps)) ||' 'prime cannot trigger the burst'
need "$F" '(_pinned_mid && !asb_esc_ceiling_foreign(m, _ms));' 'mid cluster cannot trigger the burst'
need "$F" 'int _slots[2] = { _ps, _ms };' 'burst does not lift the mid cluster'
need "$F" 'if (_hw > 0 && _lim > _hw) _lim = _hw;' 'lift not bounded by hardware max'
need "$G" 'prime_escape_mid=%d' 'mid lift not published'
echo "PASS heavy prime escape contract"

) || { echo "FAIL in bundled contract: heavy_prime_escape_contract" >&2; exit 1; }

# ==== learner_prediction_contract ====================================================================
(
# Contract + runtime: the hour-of-week learner predicts from screen share, never slows a
# ramp-up below the FSM default, and keeps its data outside the module directory.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
L="$ROOT/src/asb_learner.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL learner prediction: $*" >&2; fail=1; }
grep -Fq '#define LEARN_FILE        "/data/adb/asb/learn.bin"' "$L" || f 'learn.bin still inside the module directory (lost on every update)'
grep -Fq 'learner_load_from(db, LEARN_FILE_LEGACY)' "$L" || f 'legacy learn.bin not carried over'
grep -Fq 'drain_ma_ema < ' "$L" && f 'prediction still uses milliamps (awake-only samples, gauge-scaled)'
grep -Fq '/data/adb/asb/learn.bin' "$ROOT/service.sh" || f 'learning reset does not clear learn.bin'
grep -Fq '#define PERSISTENT_STATS_DIR        "/data/adb/asb"' "$ROOT/src/asb_governor.c" || f 'pstats/env fingerprint still inside the module directory'
grep -Fq 'pstats_load_migrating(PERSISTENT_STATS_FILE' "$ROOT/src/asb_governor.c" || f 'legacy pstats not carried over'
CC="${CC:-}"; [ -n "$CC" ] || CC="$(command -v gcc || command -v clang || true)"
if [ -n "$CC" ]; then
  cat > "$T/t.c" <<'C'
#include <stdint.h>
#include <unistd.h>
#include "asb_learner.h"
#include <stdio.h>
int main(void) {
  asb_learn_db_t db; memset(&db, 0, sizeof db);
  int slot = learner_slot(), up, down, bad = 0;
  float shares[] = { 0.05f, 0.30f, 0.80f };
  int want[] = { LEARN_PREDICT_IDLE, LEARN_PREDICT_LIGHT, LEARN_PREDICT_ACTIVE };
  for (int i = 0; i < 3; i++) {
    db.slots[slot].samples = 5; db.slots[slot].screen_on_ema = shares[i];
    db.slots[slot].drain_ma_ema = 500.0f;   /* a real awake-sampled hour */
    if ((int)learner_predict(&db) != want[i]) { printf("share %.2f predicted %d\n", shares[i], learner_predict(&db)); bad = 1; }
    learner_adjust_windows(&db, &up, &down);
    if (up > 2) { printf("share %.2f slows ramp-up to %d ticks\n", shares[i], up); bad = 1; }
  }
  return bad;
}
C
  if "$CC" -I"$ROOT/src" -o "$T/t" "$T/t.c" -lm 2>"$T/err"; then
    "$T/t" || f 'runtime prediction check failed'
  else
    f "learner header does not compile standalone: $(head -3 "$T/err")"
  fi
fi
[ "$fail" = 0 ] && echo "PASS learner prediction contract"
exit "$fail"

) || { echo "FAIL in bundled contract: learner_prediction_contract" >&2; exit 1; }

# ==== mksh_32bit_arith_contract ====================================================================
(
# Contract: byte counters and other values past 2^31 are not summed or compared with
# shell arithmetic in device scripts.
#
# Android's /system/bin/sh is mksh, whose arithmetic is 32-bit signed (a built mksh R59:
# $((2147483647+1)) = -2147483648, and [ 3000000000 -gt 2000000000 ] is false). Host
# shells are 64-bit, so host tests never saw it. Field effects: the screen-off class lost
# "network" after 2 GiB received since boot, the opt-in zram rebuild compared against a
# wrapped 8 GiB and ran every boot. These go through awk now.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0; f() { echo "FAIL mksh 32-bit: $*" >&2; fail=1; }
grep -nE '\$\(\([^)]*(rx_bytes|tx_bytes)' "$ROOT"/runtime/*.sh "$ROOT"/action.sh "$ROOT"/tools/logkit/*.sh && f 'byte counter in $(( ))'
grep -Fq '_rx1=$(( _rx1 +' "$ROOT/runtime/asb_screenoff_class.sh" && f 'screen-off class sums rx bytes in shell arithmetic'
grep -Fq '_mrx=$(( _mrx + _a ))' "$ROOT/tools/logkit/_asb_logkit_common.sh" && f 'logkit sums mobile bytes in shell arithmetic'
grep -Fq '$((ZRAM_SIZE_MB * 1024 * 1024))' "$ROOT/service.sh" && f 'zram bytes computed in shell arithmetic'
grep -Fq '_wf_rate * 125000 * 60' "$ROOT/runtime/asb_net_routes.sh" && f 'BDP product overflows 32 bits above ~286 Mbit/s'
grep -Fq '_ma * 100 / _mt' "$ROOT/runtime/smart_dynamic_tune.sh" && f 'memory share overflows on 24 GB phones'
if command -v mksh >/dev/null 2>&1; then
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/net/rmnet_data0/statistics"
  echo 3000000000 > "$T/net/rmnet_data0/statistics/rx_bytes"
  _s="$(cat "$T"/net/rmnet_data*/statistics/rx_bytes | awk '{ s += $1 } END { printf "%.0f", s + 0 }')"
  [ "$_s" = 3000000000 ] || f "awk sum under mksh gave $_s"
fi
[ "$fail" = 0 ] && echo "PASS mksh 32-bit arithmetic contract"
exit "$fail"

) || { echo "FAIL in bundled contract: mksh_32bit_arith_contract" >&2; exit 1; }

# ==== mksh_background_detach_contract ====================================================================
(
# Contract: runtime helpers detach background bodies with an exec inside the subshell,
# never with a redirect on the closing ")".
#
# Under mksh (Android's /system/bin/sh) "( ...; x=$(cmd); ... ) >/dev/null 2>&1 &" does not
# release the caller's stdout: a caller capturing the output - the WebUI's exec bridge -
# waits for the whole background body. Measured: the async asbdiag start returned only
# after the export finished (1066 ms for a 1 s fake export, 19 ms under dash). The
# working form is "( exec </dev/null >/dev/null 2>&1; ... ) &".
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
bad="$(grep -nE '^[[:space:]]*\)[[:space:]]*(</dev/null[[:space:]]*)?>[[:space:]]*/dev/null[[:space:]]+2>&1[[:space:]]*(</dev/null[[:space:]]*)?&[[:space:]]*$' \
        "$ROOT"/runtime/*.sh "$ROOT"/uninstall.sh 2>/dev/null)"
if [ -n "$bad" ]; then
  echo "FAIL mksh background detach: redirect on a closing ) - use exec inside the subshell:" >&2
  printf '%s\n' "$bad" >&2
  exit 1
fi
if command -v mksh >/dev/null 2>&1; then
  _a="$(date +%s%N 2>/dev/null || echo 0)"
  _x="$(mksh -c '( exec </dev/null >/dev/null 2>&1; y="$(echo z)"; sleep 1 ) & echo p')"
  _b="$(date +%s%N 2>/dev/null || echo 0)"
  [ "$_a" != 0 ] && [ $(( (_b - _a) / 1000000 )) -lt 500 ] || { echo "FAIL mksh background detach: the exec form still blocks on this mksh" >&2; exit 1; }
fi
echo "PASS mksh background-detach contract"

) || { echo "FAIL in bundled contract: mksh_background_detach_contract" >&2; exit 1; }

# ==== mksh_pipe_pattern_contract ====================================================================
(
# Contract: no unescaped | inside a ${var#pat} / ${var%pat} pattern.
#
# Android's /system/bin/sh is mksh, and mksh reads a bare | in those patterns as an
# alternation: "${l%%|*}" on "0|916479" yields "" and "${l#*|}" yields the whole string.
# Every host shell (dash, bash, BusyBox ash) does the expected split, so host tests passed
# while the device failed: the screen-off LTE restore dropped every record as "bad" and
# never gave 5G back, and the GNSS, phantom-process and Wi-Fi fallback restores parsed
# their records the same way. Write \| (works in every shell) or split with IFS/read.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
bad="$(cd "$ROOT" && grep -rnoE '\$\{[A-Za-z_][A-Za-z0-9_]*(%%?|##?)[^}]*\}' \
        --include=*.sh common runtime tools system/bin service.sh post-fs-data.sh uninstall.sh action.sh customize.sh 2>/dev/null \
      | grep -E '[^\\]\|' | grep -vE '"[^"]*\|[^"]*"' )"
if [ -n "$bad" ]; then
  echo "FAIL mksh pipe patterns: unescaped | in a parameter pattern:" >&2
  printf '%s\n' "$bad" >&2
  exit 1
fi
echo "PASS mksh pipe-pattern contract"

) || { echo "FAIL in bundled contract: mksh_pipe_pattern_contract" >&2; exit 1; }

# ==== module_overlap_contract ====================================================================
(
# Contract + fixture: asbdiag names other enabled modules that set properties ASB manages,
# with the differing values (AIST v2.1 shares 141 keys with ASB, 16 at other values).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
D="$ROOT/tools/asb_diag.sh"
fail=0; f() { echo "FAIL module overlap: $*" >&2; fail=1; }
grep -q 'SEC "0a0. MODULE OVERLAP' "$D" || f "section missing"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || f "system/bin/asbdiag out of sync"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
printf '# c\nk.same=1\nk.diff=true\nk.only=1\n' > "$T/asb"
printf 'k.same=1\nk.diff=false\nk.other=1\n# k.diff=x\n' > "$T/other"
awk_prog="$(sed -n "/_ov_rows=\"\$(awk -F= '/,/' \"\$_ov_asb\" \"\$_ov_m\/system.prop\" 2>\/dev\/null)\"/p" "$D" | sed "1s/.*awk -F= '//; \$s/' \"\\\$_ov_asb\".*//")"
[ -n "$awk_prog" ] || f "could not extract the overlap program"
out="$(awk -F= "$awk_prog" "$T/asb" "$T/other")"
printf '%s\n' "$out" | grep -x 'k.diff|true|false' >/dev/null || f "differing key not reported: $out"
printf '%s\n' "$out" | grep -x '#|2|1' >/dev/null || f "summary wrong: $out"
printf '%s\n' "$out" | grep 'k.same|' >/dev/null && f "equal key reported as different"
[ "$fail" = 0 ] && echo "PASS module overlap contract"
exit "$fail"

) || { echo "FAIL in bundled contract: module_overlap_contract" >&2; exit 1; }

# ==== offdrain_contract ====================================================================
(
# Measured screen-off drain replaces the idle guess in every forecast.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"; A="$ROOT/action.sh"; W="$ROOT/webroot/index.html"; D="$ROOT/tools/asb_diag.sh"
fail() { echo "FAIL offdrain contract: $*"; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "$3"; }
need "$G" 'if (charging) { g_offdrain_start_ms = 0; g_offdrain_on_ms = 0; g_offdrain_media = 0; return; }' 'charging window not discarded'
need "$G" 'if (dur >= 3600000L && dpct >= 2) {' 'short or rounding-only windows can count'
need "$G" 'now - g_offdrain_on_ms >= 120000L' 'a glance at the clock splits the night'
need "$G" 'long now = asb_clock_ms(CLOCK_BOOTTIME);' 'window not timed on a suspend-aware clock'
need "$G" 'offdrain_pctph_x100=%d\noffdrain_windows=%d' 'not published'
[ "$(grep -c 'asb_offdrain_track(metrics.misc.screen_on' "$G")" -ge 2 ] || fail 'not called on both tick paths'
need "$A" "grep -m1 '^offdrain_pctph_x100=' /dev/.asb/state" 'action ignores the measured idle drain'
need "$W" 'kv.offdrain_pctph_x100' 'WebUI ignores the measured idle drain'
need "$D" "^offdrain_pctph_x100=" 'diag does not report it'
echo "PASS offdrain contract"

) || { echo "FAIL in bundled contract: offdrain_contract" >&2; exit 1; }

# ==== quiet_night_any_profile_contract ====================================================================
(
# Contract: Quiet Night is eligible inside the night window on any profile.
#
# A full OP15 night on Smart (battery weight 0.45-0.79, under the 0.8 "battery-like" bar)
# never entered Quiet Night, while two daytime screen-offs did. The mode trims the
# governor's own footprint on a sleeping phone; the profile's performance lean is not a
# reason to keep polling all night. Outside the window the battery-like rule still applies.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail=0; f() { echo "FAIL quiet night eligibility: $*" >&2; fail=1; }
grep -Fq '(asb_profile_battery_like(fsm.profile_idx) || _qn_window) &&' "$G" || f 'night window does not make any profile eligible'
grep -Fq 'if (g_asb_cfg.night_quiet_enable && fsm.state == ASB_STATE_DEEP_IDLE &&' "$G" || f 'window is not gated by night_quiet_enable'
grep -Fq 'if (!_use_fast) _use_fast = _qn_window;' "$G" || f 'night window no longer speeds up entry'
[ "$fail" = 0 ] && echo "PASS quiet night any-profile contract"
exit "$fail"

) || { echo "FAIL in bundled contract: quiet_night_any_profile_contract" >&2; exit 1; }

# ==== route_table_all_contract ====================================================================
(
# Contract: route readers use every table, and the route watcher cannot feed itself.
#
# Android keeps each network's default route in its own table ("... table rmnet_data2"),
# never in main. Reading `ip route show` found no route on any phone: initcwnd/initrwnd
# were never applied, per-route congctl was "not supported" without the kernel being
# asked, and the report waited for a link forever.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0; f() { echo "FAIL route tables: $*" >&2; fail=1; }
for file in runtime/asb_net_routes.sh runtime/asb_net_apply.sh action.sh tools/asb_diag.sh; do
  sh -n "$ROOT/$file" || f "$file syntax"
  # Any `ip [-6] route show` that is not followed by a table selector reads main only.
  if grep -nE 'ip( -6)? route show( |$)' "$ROOT/$file" | grep -v '^[0-9]*:[[:space:]]*#' \
       | grep -vE 'route show table' >/dev/null; then
    f "$file reads the main table only: $(grep -nE 'ip( -6)? route show( |$)' "$ROOT/$file" | grep -vE 'route show table|^[0-9]*:[[:space:]]*#' | head -1)"
  fi
done
R="$ROOT/runtime/asb_net_routes.sh"
grep -q 'route show table all' "$R" || f "net_routes does not read table all"
# Our own route change is a route event: the watcher must compare a fingerprint that
# strips the tokens it writes, or it re-applies forever.
grep -q '_route_fp()' "$R" || f "no route fingerprint"
grep -q '\[ "$_nfp" = "$_fp" \] && continue' "$R" || f "monitor loop does not skip unchanged routes"
for tok in initcwnd initrwnd congctl; do
  sed -n '/^_route_fp()/,/^}/p' "$R" | grep "s/ $tok " >/dev/null || f "fingerprint keeps $tok"
done
# A re-created route lost its congctl too; the watcher restores it through the routes mode.
grep -q 'asb_net_apply.sh" routes' "$R" || f "watcher does not re-apply per-route congctl"
grep -q '\[ "$ASB_NET_MODE" = routes \] && exit 0' "$ROOT/runtime/asb_net_apply.sh" || f "net_apply has no routes mode"
grep -q 'route get 1.1.1.1' "$ROOT/runtime/asb_net_apply.sh" || f "active link not taken from the kernel's own route choice"
# Per-link congestion alone must still run the boot apply and keep the watcher alive.
grep -q 'net_congestion_wifi net_congestion_mobile net_qdisc_wifi net_qdisc_mobile; do' "$ROOT/service.sh" \
  || f "boot apply ignores per-link network keys"
[ "$(grep -c "_rw_mode=cc_only\|_asb_rt=cc_only" "$ROOT/service.sh")" -ge 2 ] || f "watcher not started for per-link congctl alone"
grep -q 'in auto|conservative|aggressive) _apply' "$R" || f "watcher replays route windows while they are off"
# iproute2, not BusyBox: the root manager's applet has no monitor/initcwnd/congctl.
for file in runtime/asb_net_routes.sh runtime/asb_net_apply.sh; do
  grep -q 'for _ipb in /system/bin/ip' "$ROOT/$file" || f "$file does not prefer /system/bin/ip"
  if grep -vE '^[[:space:]]*#' "$ROOT/$file" | grep -E '(^|[;|&(]|then|else|do)[[:space:]]*ip (route|-6|monitor)' >/dev/null; then
    f "$file still calls a bare ip"
  fi
done
[ "$fail" = 0 ] && echo "PASS route table contract"
exit "$fail"

) || { echo "FAIL in bundled contract: route_table_all_contract" >&2; exit 1; }

# ==== route_watch_idle_contract ====================================================================
(
# Contract: the DSP route watcher does not dump the audio service while nothing plays
# (kernel PCM state unchanged and empty) on kernels that expose PCM state; a stream opening
# still forces a dump at once, and kernels without PCM files keep the timed back-off.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/service.sh"
fail=0; f() { echo "FAIL route watch idle: $*" >&2; fail=1; }
blk="$(sed -n '/^# Keep persist.asb.dsp.route honest while the phone is running./,/^) >\/dev\/null 2>&1 &$/p' "$S")"
printf '%s\n' "$blk" | grep 'elif \[ -z "$_sig" \] && \[ -n "${_pcm_known:-}" \] && \[ -n "$_prev_route" \]; then' >/dev/null \
  || f "idle skip missing"
printf '%s\n' "$blk" | grep '_pcm_known=1' >/dev/null || f "PCM-state availability not detected"
# Order: a changed signature must be handled before the idle skip.
_a="$(printf '%s\n' "$blk" | grep -n 'if \[ "$_sig" != "${_prev_sig:-}" \]; then' | cut -d: -f1)"
_b="$(printf '%s\n' "$blk" | grep -n 'elif \[ -z "$_sig" \]' | cut -d: -f1)"
[ -n "$_a" ] && [ -n "$_b" ] && [ "$_a" -lt "$_b" ] || f "playback start no longer forces a dump first"
printf '%s\n' "$blk" | grep '\*bt_sco\*|\*BLUETOOTH_SCO\*) _now="call"' >/dev/null || f "SCO route lost"
[ "$fail" = 0 ] && echo "PASS route watch idle contract"
exit "$fail"

) || { echo "FAIL in bundled contract: route_watch_idle_contract" >&2; exit 1; }

# ==== screen_wake_recheck_contract ====================================================================
(
# Contract: a display event inside the 30 s follow-up budget still buys one quick look.
#
# Field captures (OP15, two days): 22 of 54 screen-ons were noticed only by the idle tick,
# each exactly 45 s after the previous tick, with deep-idle rails and frozen cap writes in
# the meantime - an unlock and camera launch ran on sleep rails. The budget that rations the
# ~2 s follow-up chain had been spent by an earlier display event, and inside it nothing was
# armed at all. Guard the single re-check, its spacing, and the counters that expose it.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail=0; f() { echo "FAIL screen wake recheck: $*" >&2; fail=1; }
need() { grep -Fq -- "$1" "$G" || f "$2"; }
need 'time(NULL) - g_disp_single_ts >= 10' 'single re-check is not spaced (AOD would buy a wakeup per event)'
need 'arm_timerfd_once_ms(tfd_active, 1000);' 'no single re-check inside the follow-up budget'
need 'g_disp_retry = 3;' 'single re-check can grow into a chain'
need 'screen_on_detect=' 'screen-on detection path not published'
need 'g_scr_on_by_tick++' 'slow-path wakes not counted'
need 'make_timerfd_clock(CLOCK_BOOTTIME, TIMER_IDLE_S)' 'screen-off tick still on CLOCK_MONOTONIC (stalls through suspend)'
need 'g_scr_resume_chains++' 'no re-check chain after a resume'
grep -Fq 'screen_on_detect=' "$ROOT/tools/asb_diag.sh" || f 'asbdiag does not show how wakes were noticed'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || f 'asbdiag copy out of date'
[ "$fail" = 0 ] && echo "PASS screen wake re-check contract"
exit "$fail"

) || { echo "FAIL in bundled contract: screen_wake_recheck_contract" >&2; exit 1; }

# ==== screenoff_awake_gate_contract ====================================================================
(
# Screen-off "real work" must mean the CPU was actually awake, not just a high loadavg.
#
# loadavg on these kernels counts uninterruptible waiters and is frozen across suspend: a
# OnePlus 15 night read load1 40-112 while suspended 96% of the time, held LIGHT_IDLE for
# hours, cut the deep-idle share the environment classifier reads (env=noisy all night)
# and kept the screen-off prime gate shut. The gate is the monotonic/boottime ratio per
# tick, which no idle waiter can fake and which reads the same on every SoC.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
M="$ROOT/src/asb_metrics.h"; F="$ROOT/src/asb_fsm.h"; G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL screen-off awake gate: $*"; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "$3"; }
need "$M" 'int     awake_tick_pct;' 'cpu metrics lack the awake share'
need "$M" 'clock_gettime(CLOCK_MONOTONIC, &_ts)' 'awake share not measured from CLOCK_MONOTONIC'
need "$M" 'clock_gettime(CLOCK_BOOTTIME, &_ts)' 'awake share not measured against CLOCK_BOOTTIME'
need "$M" 'if (_db >= 1000)' 'sub-second gaps are not ignored'
need "$F" 'int _awake_ok = (m->cpu.awake_tick_pct < 0 || m->cpu.awake_tick_pct >= 50);' 'busy rule not gated on awake share'
need "$F" 'if (m->cpu.load1 >= 8.0f && _awake_ok) {' 'busy streak still counts a sleeping CPU'
need "$F" '(m->cpu.awake_tick_pct >= 0 && m->cpu.awake_tick_pct < 50)) &&' 'screen-off prime gate ignores suspend'
need "$G" 'awake_tick_pct=%d' 'awake share not published'
# Three-tick streak and the load threshold itself are unchanged: the screen-off BT playback
# case this rule was built for (load1 13-19, CPU awake 99.8%) must still promote.
need "$F" 'int _off_busy = (_off_busy_streak >= 3);' 'streak requirement changed'
echo "PASS screen-off awake gate contract"

) || { echo "FAIL in bundled contract: screenoff_awake_gate_contract" >&2; exit 1; }

# ==== settings_wrapper_coverage_contract ====================================================================
(
# Contract: every standalone script that calls `settings` loads the fallback wrapper.
#
# On some OnePlus builds `settings` answers "cmd: Failure calling service settings: Failed
# transaction" and exits 0. The wrapper falls back to the content provider and never
# returns that text as a value; a script started with `sh` does not inherit it from
# service.sh. action.sh took the error string as the locale and printed in English.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
for f in "$ROOT"/runtime/*.sh "$ROOT/action.sh" "$ROOT/service.sh" "$ROOT"/tools/logkit/_asb_logkit_common.sh; do
  case "${f##*/}" in
    asb_settings.sh|asb_apply_ledger.sh) continue ;;   # the wrapper itself / a sourced library
  esac
  # awk, not grep|grep -q: the second grep exits on its first match and the first one dies
  # writing to the closed pipe - three "grep: write error: Broken pipe" lines of CI noise
  # per run (fix216). awk reads the file once and answers with its exit code.
  awk '!/^[[:space:]]*#/ && /(^|[^_a-zA-Z.])settings (get|put|delete) / { f=1 } END { exit(1-f) }' "$f" || continue
  grep -q 'asb_settings.sh' "$f" || { echo "FAIL settings wrapper: ${f#$ROOT/} calls settings without the wrapper" >&2; fail=1; }
done
grep -q "case \"\$_asb_loc\" in \*\[Ff\]ailure\*" "$ROOT/action.sh" || { echo "FAIL settings wrapper: action.sh may take an error string as the locale" >&2; fail=1; }
[ "$fail" = 0 ] && echo "PASS settings wrapper coverage"
exit "$fail"

) || { echo "FAIL in bundled contract: settings_wrapper_coverage_contract" >&2; exit 1; }

# ==== smart_prime_floor_contract ====================================================================
(
# fix80: Smart writes (and repairs) the lowest-OPP floor on every slot, including the prime
# slot whose profile floor is 0. Field OP12: policy7 min=672000 against 480000, the only
# cluster Smart never touched ("smart minimum: WARN"). Non-Smart profiles keep skipping a
# slot without a floor, and HEAVY/GAMING keep their profile floors.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"
fail() { echo "FAIL smart prime floor: $*" >&2; exit 1; }
grep -Fq 'int _smart_floor = (fsm_profile_is_smart && state <= ASB_STATE_SUSTAINED);' "$W" || fail "primary path"
grep -Fq 'if (want_min <= 0 && !_smart_floor) continue;' "$W" || fail "primary path still skips a zero floor in Smart"
grep -Fq 'if (want_min <= 0 && !(fsm_profile_is_smart && state <= ASB_STATE_SUSTAINED)) continue;' "$W" || fail "extra clusters"
[ "$(grep -Fc 'if (want_min <= 0) continue;' "$W")" -ge 2 ] || fail "no guard against writing 0 when the OPP table is missing"
echo "PASS Smart floors every slot at its lowest OPP"

) || { echo "FAIL in bundled contract: smart_prime_floor_contract" >&2; exit 1; }

# ==== smart_prime_slot_cap_contract ====================================================================
(
# Smart caps the separate prime core of a 3/4-cluster part (slot 2), which nothing held
# before (field OP12 diag in Smart: "prime ceiling: none from ASB", policy7 at 2496000 of
# 3302400). Executable fixture: the REAL helper, plus source pins for where it is applied
# and for the HEAVY prime escape being able to lift it.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="$ROOT/src/asb_fsm.h"
fail() { echo "FAIL smart prime slot cap: $*" >&2; exit 1; }

grep -q 'int _pc = asb_smart_prime_slot_cap_khz((int)state, g_cpu_slot_hwmax\[2\],' "$F" || fail "helper not applied in fsm_interpolate_caps"
grep -q 'if (_pc > 0 && (out->cpu_max\[2\] <= 0 || out->cpu_max\[2\] > _pc))' "$F" || fail "an unmanaged (0) prime is not capped"
grep -q 'if (_lim <= 0) _lim = _hw;' "$F" || fail "HEAVY prime escape cannot lift a prime Balanced leaves unmanaged"

CC_BIN=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC_BIN="$c"; break; }; done
[ -n "$CC_BIN" ] || { echo "PASS smart prime slot cap contract (no C compiler: source pins only)"; exit 0; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
{
  echo '#include <stdio.h>'
  echo 'enum { ASB_STATE_DEEP_IDLE = 0, ASB_STATE_LIGHT_IDLE, ASB_STATE_MODERATE, ASB_STATE_HEAVY, ASB_STATE_SUSTAINED, ASB_STATE_GAMING };'
  sed -n '/^static int asb_smart_prime_slot_cap_khz(/,/^}$/p' "$F"
  cat <<'EOF'
static int bad = 0;
#define EQ(a, b, m) do { if ((a) != (b)) { printf("FAIL %s: got %d want %d\n", m, (a), (b)); bad++; } } while (0)
int main(void) {
    const int hw = 3302400;   /* OP12 prime */
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_MODERATE, hw, 4, 0, 1), hw * 62 / 100, "moderate 62%");
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_HEAVY, hw, 4, 0, 1), hw * 62 / 100, "heavy 62%");
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_SUSTAINED, hw, 4, 0, 1), hw * 50 / 100, "sustained 50%");
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_LIGHT_IDLE, hw, 4, 0, 1), hw * 55 / 100, "light idle screen on 55%");
    /* fix181: never 0 (unmanaged) on a 3/4-cluster part - the writer skipped such a slot and
     * the prime kept MODERATE's 62% through the screen-off night (CPH2691 capture 8952) and
     * through GAMING. Screen off is a defined 55% that the screen-off cap and the cooldown
     * lower further; GAMING and a busy game get the whole prime back. */
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_LIGHT_IDLE, hw, 4, 0, 0), hw * 55 / 100, "light idle screen off 55%");
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_DEEP_IDLE, hw, 4, 0, 0), hw * 55 / 100, "deep idle 55%, lowered further by the screen-off cap");
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_GAMING, hw, 4, 0, 1), hw, "gaming: the whole prime back");
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_MODERATE, hw, 4, 1, 1), hw, "a busy game: the whole prime back");
    if (asb_smart_prime_slot_cap_khz(ASB_STATE_DEEP_IDLE, hw, 4, 0, 0) >= asb_smart_prime_slot_cap_khz(ASB_STATE_MODERATE, hw, 4, 0, 1)) { puts("FAIL screen-off prime not below MODERATE"); bad++; }
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_MODERATE, 4608000, 2, 0, 1), 0, "2-cluster part: slot 1 is the prime, not this");
    EQ(asb_smart_prime_slot_cap_khz(ASB_STATE_MODERATE, 0, 4, 0, 1), 0, "unknown hw max");
    /* Still the fastest core: above the middle cores' MODERATE share (58%). */
    if (!(asb_smart_prime_slot_cap_khz(ASB_STATE_MODERATE, hw, 4, 0, 1) > hw * 58 / 100)) { puts("FAIL prime below middle share"); bad++; }
    return bad;
}
EOF
} > "$TMP/t.c"
"$CC_BIN" -O2 -Wall -Werror -o "$TMP/t" "$TMP/t.c" 2> "$TMP/e" || { cat "$TMP/e"; fail "fixture did not compile"; }
"$TMP/t" || fail "helper returned wrong caps"
echo "PASS smart prime slot cap contract"

) || { echo "FAIL in bundled contract: smart_prime_slot_cap_contract" >&2; exit 1; }

# ==== smart_wake_reblend_contract ====================================================================
(
# fix84-85: three Smart field defects.
#  1. CPH2769: after two hours screen-off the Smart blend kept the screen-off lean (pure
#     Battery rails) through the next screen-on session - the slot gate never looked at alpha.
#  2. PLQ110: GAMING <-> SUSTAINED every ~30 s at 49-52 C - exit was one degree under entry
#     and the trend path re-entered five degrees under it.
#  3. CPH2769 / OP15: the thermal-trend trim (18-32%) fired at 48-49 C on phones whose
#     learned normal is 45-54 C. In Smart the trend counts from the learned warm mark.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/src/asb_smart.h"; F="$ROOT/src/asb_fsm.h"
fail() { echo "FAIL smart wake re-blend: $*" >&2; exit 1; }
grep -Fq 'if (abs(rt->alpha_battery_x1000 - rt->last_alpha_x1000) >= 50) return 1;' "$S" || fail "alpha change does not re-blend"
grep -Fq 'if (abs(rt->interactive_bonus_x1000 - rt->last_bonus_x1000) >= 50) return 1;' "$S" || fail "bonus change does not re-blend"
grep -Fq 'rt->last_alpha_x1000 = rt->alpha_battery_x1000;' "$S" || fail "alpha not recorded at blend time"
grep -Fq 'm->therm.cpu_max_c <= sustained_temp_enter - ASB_GAME_SUS_HYST_C)' "$F" || fail "game exit lacks hysteresis"
grep -Fq '!_trend_game_exempt &&' "$F" || fail "trend path still pulls a busy game into SUSTAINED early"
G="$ROOT/src/asb_governor.c"
grep -Fq 'g_smart_rt.therm_warm_x10 / 10 > _trend_mark)' "$G" || fail "trend trim ignores the learned warm mark"
grep -Fq 'int _trend_warm = (!m->therm.temp_valid) || m->therm.cpu_max_c >= _trend_mark;' "$G" || fail "trend gate"
echo "PASS Smart re-blends on wake, and games have SUSTAINED hysteresis"

) || { echo "FAIL in bundled contract: smart_wake_reblend_contract" >&2; exit 1; }

# ==== special_builtin_redirect_contract ====================================================================
(
# Contract: no ": > file" in device scripts. ":" is a special builtin, and a failed
# redirect on one aborts the script under mksh and POSIX shells (asbdiag stopped at line 34
# when /sdcard was missing). "true > file" fails only the command.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
bad="$(cd "$ROOT" && grep -nE '(^|[;&|{(]|[[:space:]]):[[:space:]]*>>?[[:space:]]*["$/]' \
        runtime/*.sh tools/*.sh tools/logkit/*.sh common/*.sh action.sh service.sh post-fs-data.sh uninstall.sh apply_profile.sh customize.sh system/bin/asbdiag 2>/dev/null \
      | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#')"
if [ -n "$bad" ]; then printf 'FAIL special-builtin redirect:\n%s\n' "$bad" >&2; exit 1; fi
echo "PASS special-builtin redirect contract"

) || { echo "FAIL in bundled contract: special_builtin_redirect_contract" >&2; exit 1; }

# ==== surface_fallback_contract ====================================================================
(
# Contract: a phone without sys-therm/board zones still has a surface temperature.
#
# OnePlus 12 (SM8650) exposes only shell_* body sensors. surface_hotspot stayed 0 there,
# so every surface-driven heat trim was silently off on that model.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
M="$ROOT/src/asb_metrics.h"; G="$ROOT/src/asb_governor.c"
fail=0; f() { echo "FAIL surface fallback: $*" >&2; fail=1; }
grep -q 'g_thermal_surface_zone < 0 && g_thermal_board_zone < 0' "$M" || f "no fallback when both zones are missing"
grep -q 't->surface_hotspot_c = t->skin_temp_c;' "$M" || f "fallback does not use the shell sensor"
grep -q '!g_surface_from_skin &&' "$M" || f "borrowed surface counted twice in consensus"
grep -q 'surface_source=%s' "$G" || f "surface provenance not published"
grep -q 'surface_source' "$ROOT/tools/asb_diag.sh" || f "diag does not report the surface source"
grep -q 'policy6}/scaling_cur_freq' "$ROOT/tools/logkit/asb_log_full_day.sh" || f "logkit phase prime read is not policy-agnostic"
grep -q 'LK_PRIME_POL:-' "$ROOT/tools/logkit/asb_log_full_day.sh" || f "logkit phase prime read ignores LK_PRIME_POL"
[ "$fail" = 0 ] && echo "PASS surface fallback contract"
exit "$fail"

) || { echo "FAIL in bundled contract: surface_fallback_contract" >&2; exit 1; }

# ==== thermal_trend_gap_contract ====================================================================
(
# Thermal trend must not read a sleep gap or the unlock burst as a fast climb.
#
# The trend sums per-tick deltas, and ticks are 2-6 s on screen but 45 s or a whole
# suspend apart off screen. A OnePlus 15 day showed the first tick after unlock (40 -> 50 C)
# firing thermal_trend_fast - a 34% trim at the moment of interaction, "cool" 30 s later.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="$ROOT/src/asb_fsm.h"
fail() { echo "FAIL thermal trend gap contract: $*"; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "$3"; }
need "$F" 'clock_gettime(CLOCK_BOOTTIME, &_tts)' 'gap not measured on a suspend-aware clock'
need "$F" 'if (_tr_gap > 6) delta = (int)((long)delta * 6L / _tr_gap);' 'long-gap deltas are not scaled down'
need "$F" 'int _tr_wake = (m->misc.screen_on && _tr_prev_screen == 0);' 'screen-on edge not detected'
need "$F" 'fsm->warm_anchor_c = m->therm.cpu_max_c;' 'warm anchor not re-seeded on wake'
# Short ticks keep their tuning: the scale may only shrink a delta.
grep -Fq 'delta * 6L / _tr_gap' "$F" && ! grep -Eq 'delta \* _tr_gap' "$F" || fail 'deltas can be scaled up'
# The slow-climb rule itself is unchanged.
need "$F" 'if (m->therm.cpu_max_c >= 50 && _rise >= 6 && fsm->thermal_trend < 6)' 'slow-climb rule changed'
echo "PASS thermal trend gap contract"

) || { echo "FAIL in bundled contract: thermal_trend_gap_contract" >&2; exit 1; }

# ==== uevent_parking_contract ====================================================================
(
# Uevent parking: with the screen on, the uevent socket is out of epoll (a field OP15 had
# 29298 display uevents in ~7 h, each an epoll wake + panel sysfs read); the tick that sees
# the screen go off puts it back, drops what queued, and runs the screen-off work the
# uevent path runs (stats context, screen-off session plan + prearm).
# Executable fixture: the REAL park/unpark functions against epoll and a datagram socket.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/src/asb_governor.c"
fail() { echo "FAIL uevent parking: $*" >&2; exit 1; }

grep -q 'uev_park(epfd, uefd);' "$SRC" || fail "screen-on paths do not park"
grep -q 'if (screen_on) uev_park(epfd, uefd);' "$SRC" || fail "startup with the screen on does not park"
_off="$(sed -n '/} else if (!metrics.misc.screen_on && _ts == 1) {/,/^                }/p' "$SRC")"
printf '%s\n' "$_off" | grep 'uev_unpark(epfd, uefd);' >/dev/null || fail "tick screen-off does not unpark"
printf '%s\n' "$_off" | grep 'session_plan_build(&fsm, 0);' >/dev/null || fail "tick screen-off skips the screen-off session plan"
printf '%s\n' "$_off" | grep 'session_plan_apply_prearm(&fsm);' >/dev/null || fail "tick screen-off skips the prearm"
printf '%s\n' "$_off" | grep 'persistent_stats_screen_off(&fsm);' >/dev/null || fail "tick screen-off skips the screen-off stats context"
grep -q 'uevent_dropped_while_parked=' "$SRC" || fail "parking not published"
grep -q 'uevent_dropped_while_parked' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show parking"

CC_BIN=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC_BIN="$c"; break; }; done
if [ -z "$CC_BIN" ]; then echo "PASS uevent parking contract (no C compiler: source pins only)"; exit 0; fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
{
  printf '#include <stdio.h>\n#include <string.h>\n#include <errno.h>\n#include <unistd.h>\n#include <fcntl.h>\n#include <sys/ioctl.h>\n#include <linux/input.h>\n#include <sys/epoll.h>\n#include <sys/socket.h>\n'
  # The display-state waiter flag (fix118) lives above the cut; 0 = not running, old behaviour.
  printf 'static volatile int g_disp_waiter_up = 0;\n'
  sed -n '/^static int           g_uev_parked = 0;$/,/^static void uev_unpark(int epfd, int uefd) {$/p' "$SRC" | sed '$d'
  sed -n '/^static void uev_unpark(int epfd, int uefd) {$/,/^}$/p' "$SRC"
  cat <<'EOF'
int main(void) {
    int sv[2], ep = epoll_create1(0), bad = 0;
    struct epoll_event ev = {0}, out[2];
    if (socketpair(AF_UNIX, SOCK_DGRAM, 0, sv) != 0 || ep < 0) return 2;
    ev.events = EPOLLIN; ev.data.fd = sv[0];
    epoll_ctl(ep, EPOLL_CTL_ADD, sv[0], &ev);
    uev_park(ep, sv[0]);
    if (!g_uev_parked || g_uev_parks != 1) { puts("not parked"); bad++; }
    uev_park(ep, sv[0]);
    if (g_uev_parks != 1) { puts("parked twice"); bad++; }
    for (int i = 0; i < 3; i++) send(sv[1], "x", 1, 0);
    if (epoll_wait(ep, out, 2, 0) != 0) { puts("parked socket still wakes epoll"); bad++; }
    uev_unpark(ep, sv[0]);
    if (g_uev_parked) { puts("not unparked"); bad++; }
    if (g_uev_unpark_dropped != 3) { printf("dropped %lu, want 3\n", g_uev_unpark_dropped); bad++; }
    if (epoll_wait(ep, out, 2, 0) != 0) { puts("stale events left after unpark"); bad++; }
    send(sv[1], "y", 1, 0);
    if (epoll_wait(ep, out, 2, 0) != 1) { puts("unparked socket does not wake epoll"); bad++; }
    return bad;
}
EOF
} > "$TMP/t.c"
"$CC_BIN" -O2 -Wall -Werror -Wno-unused-function -Wno-unused-variable -o "$TMP/t" "$TMP/t.c" 2> "$TMP/err" || { cat "$TMP/err"; fail "fixture did not compile"; }
"$TMP/t" || fail "park/unpark fixture failed"
echo "PASS uevent parking contract"

) || { echo "FAIL in bundled contract: uevent_parking_contract" >&2; exit 1; }

# ==== undefined_shell_functions_contract ====================================================================
(
# Contract: every _helper called at command position in a device script is defined in that
# script (or, for the logkit, in its common library). smart_dynamic_tune.sh called an
# undefined _cfg, so wifi_powersave silently never applied.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
command -v python3 >/dev/null 2>&1 || { echo "SKIP undefined-function contract (no python3)"; exit 0; }
python3 - "$ROOT" <<'PY'
import re,glob,os,sys
root=sys.argv[1]; os.chdir(root)
files=glob.glob('runtime/*.sh')+['action.sh','service.sh','post-fs-data.sh','apply_profile.sh','uninstall.sh','tools/asb_diag.sh']+glob.glob('tools/logkit/*.sh')
dre=re.compile(r'^\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(\)',re.M)
alld={f:set(dre.findall(open(f).read())) for f in files}
# These two runtime files are sourced only by the Device collector, whose _emit/_read/_mem
# helpers are their defined host interface (the same sourced-library model as logkit common).
device_defs=set(dre.findall(open('tools/asb_device_info.sh').read()))
bad=[]
for f in files:
    d=alld[f]
    if 'logkit' in f: d=d|alld.get('tools/logkit/_asb_logkit_common.sh',set())
    if f in ('runtime/asb_pressure.sh','runtime/asb_zygisk_info.sh','runtime/asb_lsposed_info.sh'): d=d|device_defs
    # dev47: the Monitor's standalone pressure reader hosts the same collector itself.
    if f == 'runtime/asb_pressure_snapshot.sh': d=d|alld.get('runtime/asb_pressure.sh',set())
    # link-status sources the read-only collector and calls its defined entry point.
    if f == 'runtime/asb_zygisk.sh': d=d|alld.get('runtime/asb_zygisk_info.sh',set())
    # test64: the stack line sources the provider registry for its bold-name reader.
    if f == 'action.sh': d=d|{'_zp_unbold'}
    for i,line in enumerate(open(f).read().split('\n'),1):
        t=line.strip()
        if t.startswith('#'): continue
        t=re.sub(r'\$\(\([^)]*\)\)','',t)
        for m in re.finditer(r'(?:^|;\s*|&&\s*|\|\|\s*|\|\s*|\$\(\s*|\b(?:then|do|else)\s+)(_[a-z][a-z0-9_]*)(?=\s|$|\)|;)',t):
            if re.match(r'\s*=', t[m.end():]): continue
            if m.group(1) not in d: bad.append('%s:%d %s'%(f,i,m.group(1)))
if bad:
    print('FAIL undefined shell functions:\n  '+'\n  '.join(bad), file=sys.stderr); sys.exit(1)
print('PASS undefined-function contract')
PY

) || { echo "FAIL in bundled contract: undefined_shell_functions_contract" >&2; exit 1; }

# ==== vendor_ceiling_cost_contract ====================================================================
(
# A vendor-raised CPU ceiling is reported by what it COST, not merely that it happened.
# The old line said "leak_observed ... reconcile.sh handles" for every raise - untrue during
# sleep detente and useless: on a OnePlus 15 night the clock exceeded ASB's limit in 3 of
# 64 screen-off samples. Raised-but-unused and really-used are counted separately.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"; A="$ROOT/action.sh"
fail() { echo "FAIL vendor ceiling cost contract: $*"; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "$3"; }
need "$G" '(long)metrics.cpu.cur_freq[0] * 1000L > (long)want_p0 + 100000L' 'little clock not compared with the limit (MHz vs kHz)'
need "$G" 'if (used0 || used1) g_leak_used_ticks++;' 'really-used ticks not counted'
need "$G" 'vendor_ceiling_ticks=%lu\nvendor_ceiling_used_ticks=%lu' 'counters not published'
need "$G" 'int _lvl = (used0 || used1) ? 1 : 3;' 'unused raises still logged at the normal level'
grep -F 'asb_log(' "$G" | grep -F 'reconcile.sh handles' >/dev/null && fail 'misleading "reconcile.sh handles" text is back'
need "$A" '_vcu="$(_st vendor_ceiling_used_ticks)"' 'action does not report the cost'
echo "PASS vendor ceiling cost contract"

) || { echo "FAIL in bundled contract: vendor_ceiling_cost_contract" >&2; exit 1; }

# ==== webui_apply_truth_contract ====================================================================
(
# Contract: keys the WebUI sends to "governor reload" are keys the governor reads.
# BG_TRIM_LEVEL, UX_MANAGE_* and sustained_temp_mode were in that list; the binary parses
# none of them, so the toast said "applied" and nothing changed until a reboot.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
fail=0; f() { echo "FAIL webui apply truth: $*" >&2; fail=1; }
keys="$(sed -n "/var GOV_KEYS = \[/,/\];/p" "$H" | grep -oE "'[A-Za-z_]+'" | tr -d "'")"
for k in $keys; do
  # Keys handled by their own branch before the generic reload are fine.
  case "$k" in BG_TRIM_LEVEL|UX_MANAGE_OEM_TOGGLES|UX_MANAGE_TIMEOUTS|sustained_temp_mode)
    grep -q "key === '$k'" "$H" || f "$k has no dedicated apply branch"; continue ;;
  esac
  grep -q "\"$k\"" "$ROOT/src/asb_config.h" "$ROOT/src/asb_governor.c" || f "$k is reload-applied but the governor never parses it"
done
grep -q "shQuote('sustained_temp_user_override') + ' ' + shQuote('1')" "$H" || f "slider move does not publish the override flag"
# V66 test35: the six-hour pass rides the five-minute pass; "off" hands the buckets back and stops it.
grep -q 'off) asb_bg_bucket_restore >/dev/null 2>&1; rm -f "$ASB_BG_PERIODIC"; return 0 ;;' "$ROOT/service.sh" || f "six-hour bucket pass ignores BG_TRIM_LEVEL=off"
[ "$fail" = 0 ] && echo "PASS webui apply truth"
exit "$fail"

) || { echo "FAIL in bundled contract: webui_apply_truth_contract" >&2; exit 1; }

# ==== webui_hidden_poll_contract ====================================================================
(
# Contract: the WebUI does not poll the governor while it is not visible.
# The manager keeps the WebView alive in the background; its timers kept spawning root
# shells every 3 s (Live page) or 30 s (home) while the user was in another app.
set -u
H="$(cd "$(dirname "$0")/.." && pwd)/webroot/index.html"
fail=0
sed -n '/^async function pollLive(visible, prefetch) {/,/^  try {/p' "$H" | grep 'if (document.hidden) return;' >/dev/null \
  || { echo "FAIL webui: pollLive runs while hidden" >&2; fail=1; }
VIS="$(sed -n "/^document.addEventListener('visibilitychange', () => {/,/^});/p" "$H")"
printf '%s\n' "$VIS" | grep -F 'if (_liveOpen) liveMonitorSchedule(0);' >/dev/null \
  || { echo "FAIL webui: no scheduled catch-up poll when Monitor is shown again" >&2; fail=1; }
printf '%s\n' "$VIS" | grep -F 'asbStartupLater(asbStartupLive, 300, 0);' >/dev/null \
  || { echo "FAIL webui: no Home catch-up poll when the page is shown again" >&2; fail=1; }
printf '%s\n' "$VIS" | grep -F 'liveBackgroundSchedule();' >/dev/null \
  || { echo "FAIL webui: background schedule is not restored on visibility" >&2; fail=1; }
[ "$(printf '%s\n' "$VIS" | grep -Fc 'clearTimeout')" -eq 2 ] \
  || { echo "FAIL webui: hidden-page timeouts are not both cleared" >&2; fail=1; }
[ "$fail" = 0 ] && echo "PASS webui hidden poll"
exit "$fail"

) || { echo "FAIL in bundled contract: webui_hidden_poll_contract" >&2; exit 1; }

# ==== writer_sybg_screen_flip_contract ====================================================================
(
# system-background follows the screen (floor 50 while on), so a screen change is a new
# target, not drift. If flips went through the drift path they would count toward the
# 5-rewrite backoff - never cleared for uclamp nodes - and every few screen cycles leave
# the node stuck at the background ceiling right after screen-on.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"
fail() { echo "FAIL sybg screen-flip contract: $*"; exit 1; }
grep -q 'static int s_sybg_screen = -1;' "$W" || fail "no per-screen memory for the sybg target"
grep -q 'if (_sybg_flip) _ucl_sybg_drift = 0;' "$W" || fail "a screen flip still counts as drift"
grep -q 'force || _ucl_bg_drift || _ucl_sybg_drift || _sybg_flip ||' "$W" || fail "a screen flip does not force the write"
grep -q 's_sybg_screen = fsm_screen_is_on ? 1 : 0;' "$W" || fail "screen state not recorded after the write"
# The floor itself must be applied identically on all three writers of the node.
[ "$(grep -c 'fsm_screen_is_on && _sybg_' "$W")" -ge 4 ] || fail "screen-on floor missing on a sybg writer"
echo "PASS sybg screen-flip contract"

) || { echo "FAIL in bundled contract: writer_sybg_screen_flip_contract" >&2; exit 1; }

echo "PASS: contract bundle (39 contracts)"
)

t_device_safety_contract() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

# Device-pack producer must make absence explicit without authorizing broad
# properties by device model/fingerprint guesswork.
mkdir -p "$TMP/bin" "$TMP/state"
cat > "$TMP/bin/getprop" <<'EOF'
#!/usr/bin/env sh
[ "${1:-}" = "ro.build.fingerprint" ] && printf '%s\n' 'test/vendor/device:16/TEST/1:user/release-keys'
EOF
chmod 0755 "$TMP/bin/getprop"
PATH="$TMP/bin:$PATH" ASB_CONFIG_STATE="$TMP/state" MODDIR="$ROOT" \
  sh "$ROOT/runtime/asb_device_pack_manifest.sh"
grep -qx 'status=blocked' "$TMP/state/device_pack.state"
grep -qx 'reason=no_certified_domain_manifest' "$TMP/state/device_pack.state"
test ! -e "$TMP/state/device_pack_verified"

# A stale validated manifest must be invalidated rather than authorizing another OTA.
cat > "$TMP/state/device_pack_verified" <<'EOF'
fingerprint=other/vendor/device:16/OLD/1:user/release-keys
tier=validated
domain=properties
EOF
PATH="$TMP/bin:$PATH" ASB_CONFIG_STATE="$TMP/state" MODDIR="$ROOT" \
  sh "$ROOT/runtime/asb_device_pack_manifest.sh"
test ! -e "$TMP/state/device_pack_verified"

# Profile switches are transactional: each request obtains an epoch and workers
# serialise through a module lock while observing supersession between passes.
grep -q '^profile_next_epoch()' "$ROOT/apply_profile.sh"
grep -q '^profile_worker_lock()' "$ROOT/apply_profile.sh"
grep -q 'worker superseded' "$ROOT/apply_profile.sh"
grep -q 'WORKER_EPOCH="${4:-}"' "$ROOT/apply_profile.sh"

# Device evidence showed an invalid WALT sentinel and external CPU policy
# disagreement. Both must be classified and bounded, not retried aggressively.
grep -q 'unsupported_readback' "$ROOT/src/asb_writer.h"
grep -q 'external_policy_holddown' "$ROOT/src/asb_writer.h"
grep -q 'vendor_stricter_ceiling' "$ROOT/src/asb_writer.h"
grep -q 'writer_node_is_cpu_max' "$ROOT/src/asb_writer.h"
grep -q 'live_max > cmax\[i\]' "$ROOT/src/asb_writer.h"
grep -q 'consecutive_failures' "$ROOT/src/asb_writer.h"
grep -q 'retry_at = now + 86400' "$ROOT/src/asb_writer.h"
# OP15/ColorOS evidence: the kernel's INT_MIN WALT sentinel is unsupported hardware surface,
# not a rejected write. Preserve it as UNSUPPORTED evidence and never mix it into FAIL counts.
[ "$(grep -c 'writer_write_unsupported_event(node, path, requested, observed, h->retry_at);' "$ROOT/src/asb_writer.h")" -eq 2 ]
grep -q 'writer_write_event("UNSUPPORTED"' "$ROOT/src/asb_writer.h"
grep -q "sed -n '/^FAIL /s/.*node=" "$ROOT/tools/asb_diag.sh"
grep -q "grep '\^FAIL ' /dev/.asb/write_errors" "$ROOT/tools/asb_diag.sh"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag"
# The vendor-disagreement holddown must exist and be short enough to act within one
# thermal episode.
#
# This asserted the literal string "now + 900". That pinned a number, not a behaviour, and
# the number turned out to be the bug: at fifteen minutes the governor was silent for most
# of its life - a field diag read attempts=34 applied=23 backoff_skips=25, with cap_owner
# vendor 92% / asb 0%. Asserting the constant meant the suite defended the defect.
#
# What matters is that the holddown is present (so no tick-by-tick write war) and bounded
# (so the governor still gets to act). 300 s is the ceiling: longer than most thermal
# episodes, which is what made 900 useless.
grep -qE 'retry_at = now \+ (9|[1-9][0-9]|[12][0-9][0-9]|300);' "$ROOT/src/asb_writer.h"
grep -q 'external_policy_holddown' "$ROOT/src/asb_writer.h"
! grep -q 'asb_settings_put global google_core_control 0' "$ROOT/runtime/profile_core.sh"

# Diagnostics must expose the safely blocked property state and the DSP clamp.
grep -q 'device-pack state' "$ROOT/tools/asb_diag.sh"
grep -q 'managed properties' "$ROOT/tools/asb_diag.sh"
grep -q 'DSP gain applied' "$ROOT/tools/asb_diag.sh"
grep -q '\[ -r "\$MODDIR/runtime/asb_device_pack_manifest.sh" \]' "$ROOT/post-fs-data.sh"
grep -q 'sh "\$MODDIR/runtime/asb_device_pack_manifest.sh"' "$ROOT/post-fs-data.sh"
grep -q '\[ -r "\$MODDIR/runtime/asb_capabilities.sh" \]' "$ROOT/post-fs-data.sh"
grep -q '\[ -r "\$MODDIR/runtime/asb_apply_managed_props.sh" \]' "$ROOT/service.sh"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag"
printf '%s\n' 'PASS device safety contract'
)

t_donor_telemetry_contract() (
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

# The effective policy extension must remain a JSON-producing observer. It is
# intentionally executable on a host with neither Android properties nor ZRAM.
MODDIR="$ROOT" sh "$ROOT/tools/asb_effective_policy.sh" > "$TMP/effective_policy.json"
python3 - "$TMP/effective_policy.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    payload = json.load(handle)

for section in ("audio", "network", "memory", "asb_overhead"):
    assert section in payload, f"missing {section}"

assert set(("dsp_enabled", "dsp_route_published", "a2dp_offload_requested")) <= set(payload["audio"])
assert set(("congestion_requested", "congestion_result", "qdisc_requested", "qdisc_result")) <= set(payload["network"])
assert set(("psi_some_avg10", "psi_full_avg10", "zram_algorithm", "zram_mm_stat")) <= set(payload["memory"])
PY

# Telemetry is evidence only. No new property, settings, sysctl or ZRAM writer
# may appear in the effective-policy producer or in the added logkit blocks.
! grep -Eq '^[[:space:]]*(setprop|resetprop|sysctl[[:space:]]+-w|settings[[:space:]]+put|swapoff|swapon|mkswap)[[:space:]]' \
  "$ROOT/tools/asb_effective_policy.sh"
! grep -Eq '^[[:space:]]*(setprop|resetprop|sysctl[[:space:]]+-w|settings[[:space:]]+put|swapoff|swapon|mkswap)[[:space:]]' \
  "$ROOT/tools/logkit/_asb_logkit_common.sh"

# The routine captures must disclose requested-versus-live state. A raw property
# alone is not sufficient because it cannot tell a refused kernel write from a
# setting that ASB never requested.
grep -q 'ASB audio / offload provenance' "$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q 'ASB network provenance' "$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q 'memory PSI (read-only' "$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q 'zram\.\$_zf' "$ROOT/tools/logkit/_asb_logkit_common.sh"

# Human and machine diagnostics must expose the same core facts, and the
# installed command must never drift from the source copy.
grep -q 'bt_a2dp_offload: requested=' "$ROOT/tools/asb_diag.sh"
grep -q 'DSP requested/applied gain' "$ROOT/tools/asb_diag.sh"
grep -q 'memory PSI (read-only)' "$ROOT/tools/asb_diag.sh"
grep -q '"audio"' "$ROOT/tools/asb_effective_policy.sh"
grep -q '"network"' "$ROOT/tools/asb_effective_policy.sh"
grep -q '"memory"' "$ROOT/tools/asb_effective_policy.sh"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag"
[ -f "$ROOT/docs/log_schemas.md" ] && grep -q 'provenance snapshots' "$ROOT/docs/log_schemas.md"

# A selected throttle point equal to the live CPU maximum is the policy transition edge,
# not evidence that the diagnostic itself failed. Only a strictly hotter live sensor may
# emit the red verdict. A vendor camera file with comments is similarly not proof that ASB
# wrote malformed JSON unless one of ASB's staged payloads is itself commented.
grep -Fq '[ "$_tp_set" -lt "$_tp_now" ]' "$ROOT/tools/asb_diag.sh"
grep -Fq 'boundary observed, not a failure' "$ROOT/tools/asb_diag.sh"
if grep -Fq '[ "$_tp_set" -le "$_tp_now" ]' "$ROOT/tools/asb_diag.sh"; then
  printf '%s\n' 'FAIL asbdiag equality is still a red throttle diagnostic' >&2
  exit 1
fi
grep -q '^camera_json_comment_verdict() {' "$ROOT/tools/asb_diag.sh"
grep -Fq 'ASB-managed camera payload has // comments' "$ROOT/tools/asb_diag.sh"
grep -Fq 'vendor JSON-with-comments:' "$ROOT/tools/asb_diag.sh"
grep -Fq 'ASB did not assert a JSON policy for this live vendor camera domain' "$ROOT/tools/asb_diag.sh"
# Execute the branch in isolation: equality must not call V (the failure printer), while
# a live temperature strictly over the configured point must still do so.
sed -n '/^case "$_tp_set" in/,/^esac$/p' "$ROOT/tools/asb_diag.sh" > "$TMP/throttle_boundary.sh"
[ -s "$TMP/throttle_boundary.sh" ] || { printf '%s\n' 'FAIL asbdiag throttle boundary branch not extracted' >&2; exit 1; }
P(){ printf 'P:%s\n' "$1"; }
NOTE(){ printf 'NOTE:%s\n' "$1"; }
V(){ printf 'V:%s|%s|%s|%s\n' "$1" "$2" "$3" "$4"; }
# The strictly-over branch is mode-aware: a point ASB derived itself (auto/smart) that the
# live sensor has already passed is the red verdict, while the same temperatures under a
# MANUAL point are the user's own informed choice and rate a WARN, never a FAIL.
cfg(){ [ "$1" = "sustained_temp_mode" ] && printf '%s\n' "${_tp_mode:-auto}"; }
_tp_set=60 _tp_now=60 _tp_n=1 _tp_mode=auto
_boundary_out="$(. "$TMP/throttle_boundary.sh")"
printf '%s\n' "$_boundary_out" | grep -F 'boundary observed, not a failure' >/dev/null || { printf '%s\n' 'FAIL asbdiag equality boundary message missing' >&2; exit 1; }
if printf '%s\n' "$_boundary_out" | grep '^V:' >/dev/null; then
  printf '%s\n' 'FAIL asbdiag equality invoked red verdict' >&2
  exit 1
fi
# The red verdict needs the screen off: with the screen on the report's own load can heat a
# core past an automatic point, which is the clamp doing its job, so that case is a note.
_tp_set=60 _tp_now=61 _tp_n=1 _tp_mode=auto _pl_scr=0
_over_out="$(. "$TMP/throttle_boundary.sh")"
printf '%s\n' "$_over_out" | grep -F 'V:  throttle point below live CPU sensor with the screen off' >/dev/null || { printf '%s\n' 'FAIL asbdiag strictly-over-threshold sensor lost verdict' >&2; exit 1; }
_tp_set=60 _tp_now=61 _tp_n=1 _tp_mode=auto _pl_scr=1
_on_out="$(. "$TMP/throttle_boundary.sh")"
if printf '%s\n' "$_on_out" | grep '^V:' >/dev/null; then
  printf '%s\n' 'FAIL asbdiag screen-on load still emits a red throttle verdict' >&2
  exit 1
fi
printf '%s\n' "$_on_out" | grep -F 'intended behaviour' >/dev/null || { printf '%s\n' 'FAIL asbdiag screen-on throttle note missing' >&2; exit 1; }
_tp_set=60 _tp_now=61 _tp_n=1 _tp_mode=manual
_manual_out="$(. "$TMP/throttle_boundary.sh")"
if printf '%s\n' "$_manual_out" | grep '^V:' >/dev/null; then
  printf '%s\n' 'FAIL asbdiag manual throttle point emitted red verdict' >&2
  exit 1
fi
printf '%s\n' "$_manual_out" | grep -F 'P:  [WARN] throttle point below live CPU sensor (manual' >/dev/null || { printf '%s\n' 'FAIL asbdiag manual throttle point lost WARN' >&2; exit 1; }
# Exercise camera provenance without Android paths. A commented live vendor file is INFO
# when ASB carries no malformed payload; a commented ASB payload remains a V failure.
sed -n '/^camera_json_comment_verdict() {/,/^}/p' "$ROOT/tools/asb_diag.sh" > "$TMP/camera_json_verdict.sh"
[ -s "$TMP/camera_json_verdict.sh" ] || { printf '%s\n' 'FAIL asbdiag camera JSON helper not extracted' >&2; exit 1; }
MODDIR="$TMP/module"
LIVE="$TMP/live_camera/video_beauty_default_config"
mkdir -p "$(dirname "$LIVE")" "$MODDIR/system/odm$(dirname "$LIVE")"
printf '// vendor comment\n{}\n' > "$LIVE"
. "$TMP/camera_json_verdict.sh"
_vendor_out="$(camera_json_comment_verdict "$LIVE")"
printf '%s\n' "$_vendor_out" | grep -F 'vendor JSON-with-comments:' >/dev/null || { printf '%s\n' 'FAIL asbdiag vendor comment was not informational' >&2; exit 1; }
if printf '%s\n' "$_vendor_out" | grep '^V:' >/dev/null; then
  printf '%s\n' 'FAIL asbdiag vendor comment emitted a malformed-ASB verdict' >&2
  exit 1
fi
printf '// broken staged payload\n{}\n' > "$MODDIR/system/odm$LIVE"
_managed_out="$(camera_json_comment_verdict "$LIVE")"
printf '%s\n' "$_managed_out" | grep -F 'V:  ASB-managed camera payload has // comments' >/dev/null || { printf '%s\n' 'FAIL asbdiag malformed ASB camera payload lost verdict' >&2; exit 1; }

# Conservative offload semantics must stay conservative.
#
# A review found this contract had lost its offload assertions at the same time the code
# lost the behaviour - so the suite went green on a regression it was written to catch. A
# test deleted alongside its feature proves nothing, which makes these three lines the
# actual protection rather than the code comment above them.
#
# Assert on the SHAPE of the verdict, not on wording: it must be able to say "unknown", and
# it must not conclude offload from an AudioFlinger thread alone.
grep -q 'offload state:' "$ROOT/tools/asb_diag.sh"
grep -q '_ev_verdict="unknown"' "$ROOT/tools/asb_diag.sh"
grep -q '_ev_route' "$ROOT/tools/asb_diag.sh"
grep -q '_ev_play' "$ROOT/tools/asb_diag.sh"
# The bare form - verdict set from the thread with no corroboration - is the regression.
if grep -qE '^\s*\[ -n "\$_ev_af" \] && _ev_verdict=' "$ROOT/tools/asb_diag.sh"; then
  printf '%s\n' 'FAIL offload verdict taken from AudioFlinger thread alone' >&2
  exit 1
fi
# Every capture must carry the same field, or an A/B experiment has nothing to compare -
# and it must apply the SAME rule as the manual report.
#
# Tightening asbdiag while leaving logkit on the old one-signal logic is exactly what
# happened once: the hand-run report became honest while every full-day archive kept
# claiming offload from an uncorroborated thread. These assertions exist so the two copies
# cannot drift apart again without the suite saying so.
grep -q 'offload.state' "$ROOT/tools/logkit/_asb_logkit_common.sh"
# Assert the corroborating signals by their real names.
#
# My first version of this test looked for _lk_route and _lk_play - variables from my own
# implementation. The deployed build reaches the same conclusion through LK_AUDIO_ROUTE and
# LK_AUDIO_PLAY, and is stricter still: it also reports "conflicting" when a thread exists
# while a property says offload is blocked. Testing for my variable names would have failed
# the better implementation, which is a good reminder that a contract should describe
# behaviour, not the author who wrote it first.
grep -q 'LK_AUDIO_ROUTE' "$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q 'LK_AUDIO_PLAY' "$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q 'conflicting AudioFlinger' "$ROOT/tools/logkit/_asb_logkit_common.sh"
# The bare form - verdict from the thread with nothing corroborating it - is the regression.
if grep -qE 'offload.state = offload thread present"' "$ROOT/tools/logkit/_asb_logkit_common.sh"; then
  printf '%s\n' 'FAIL logkit offload verdict taken from AudioFlinger thread alone' >&2
  exit 1
fi

# The reconnect recorder must survive merges.
#
# It was present in the deployed 507 build and absent from the source for three rounds -
# nobody noticed until an audit compared the two. These assertions cover the functions, the
# default full-day enablement, and every call site, so a future merge that drops it fails here
# instead of in a user's log six hours into a capture.
grep -q 'ASB_BT_RECONNECT_TRACE' "$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -Fq ': "${ASB_BT_RECONNECT_TRACE:=1}"' "$ROOT/tools/logkit/asb_log_full_day.sh"
grep -q 'lk_bt_reconnect_start' "$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q 'lk_bt_reconnect_snapshot' "$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q 'lk_bt_reconnect_stop' "$ROOT/tools/logkit/_asb_logkit_common.sh"
_bt_calls="$(grep -c 'lk_bt_reconnect_' "$ROOT/tools/logkit/asb_log_full_day.sh")"
if [ "$_bt_calls" -lt 6 ]; then
  printf '%s\n' "FAIL reconnect recorder call sites: found $_bt_calls, expected 6" >&2
  exit 1
fi
[ -f "$ROOT/docs/log_schemas.md" ] && grep -q 'Bluetooth lifecycle recorder' "$ROOT/docs/log_schemas.md"
[ -f "$ROOT/docs/log_schemas.md" ] && grep -q 'bt_lifecycle_events.tsv' "$ROOT/docs/log_schemas.md"
[ -f "$ROOT/docs/log_schemas.md" ] && grep -q 'bt_lifecycle_context.tsv' "$ROOT/docs/log_schemas.md"

# phase_ledger.tsv: the printf format and the documented column list must agree.
#
# Readers index this file positionally, so adding a field without updating the schema does
# not break anything visibly - it just makes every documented column after the insertion
# point describe the wrong number. That is the failure this check exists to make loud.
# phase_ledger.tsv: the printf format and the documented column list must agree.
#
# Readers index this file positionally, so adding a field without updating the schema
# is silent - every documented column after the insertion point then describes the
# wrong number.
#
# Every grep here is guarded with || true. The script runs under set -e, and a grep
# that finds nothing exits 1 - which killed the whole contract in CI while passing
# locally, because the local tree happened to match. A check that aborts the suite on
# a miss is worse than no check: it hides every test after it.
_pl_line="$(grep -n '"\$_pl_name" "\$LK_PH_START"' \
            "$ROOT/tools/logkit/asb_log_full_day.sh" 2>/dev/null | head -1 | cut -d: -f1 || true)"
case "$_pl_line" in ''|*[!0-9]*) _pl_line="" ;; esac
if [ -n "$_pl_line" ] && [ -f "$ROOT/docs/log_schemas.md" ]; then
  _pl_cols="$(sed -n "$(( _pl_line - 1 ))p" "$ROOT/tools/logkit/asb_log_full_day.sh" \
              | grep -o '%s' | wc -l || true)"
  _pl_doc="$(sed -n '/^1  phase/,/^```/p' "$ROOT/docs/log_schemas.md" \
             | grep -cE '^[0-9]+ ' || true)"
  case "$_pl_cols" in ''|*[!0-9]*) _pl_cols=0 ;; esac
  case "$_pl_doc"  in ''|*[!0-9]*) _pl_doc=0  ;; esac
  if [ "$_pl_cols" -gt 0 ] && [ "$_pl_doc" -gt 0 ] && [ "$_pl_cols" -ne "$_pl_doc" ]; then
    printf '%s\n' "FAIL phase_ledger columns: code emits $_pl_cols, docs describe $_pl_doc" >&2
    exit 1
  fi
fi

printf '%s\n' 'PASS donor telemetry contract'
)

t_field_fixes_contract() (
# Field-fix contracts (fix90 onward), one section per fix. Kept in one file so that each
# small fix no longer adds a script of its own - new ones go in as a new section.

# ---- fix90 ----------------------------------------------------------------
asb_has_test() {
  _ht="${1#test_}"; _ht="${_ht%.*}"
  grep -Eq "^(t|_c)_${_ht}\(\) [({]" "$ROOT"/tests/asb_*.sh
}
(
# fix90: (1) never disable the kernel's reboot-on-panic / panic-on-oops - a wedged phone
# (OP12: black launcher, alarm missed, reboot fixed it) is worse than any saving;
# (2) LIGHT_IDLE escalates when the main cores sit at the light-idle ceiling (OP15: 52% of
# screen-on LIGHT_IDLE samples pinned at 1440 MHz).
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL fix90: $*" >&2; exit 1; }
grep -rnE 'sysctlw kernel\.panic(_on_oops)? |/proc/sys/kernel/panic(_on_oops)?' \
  "$ROOT/service.sh" "$ROOT/post-fs-data.sh" "$ROOT/runtime" "$ROOT/profiles" 2>/dev/null \
  | grep -v '^\s*#' | grep -v ':[0-9]*: *#' && fail "a script still writes kernel.panic / panic_on_oops"
F="$ROOT/src/asb_fsm.h"
grep -Fq '#define ASB_LI_PIN_HOLD_S 40' "$F" || fail "pin hold constant"
grep -Fq 'if (_cm > 0 && _cc > 0 && _cc * 100 >= _cm * 98) _sl = _c;' "$F" || fail "pinned test"
grep -Fq 'if (m->misc.screen_on && !fsm_profile_is_battery && !m->misc.camera_active) {' "$F" || fail "escalation must be screen-on, not Battery, not camera"
grep -Fq 'light_idle_pin_escalations=' "$ROOT/src/asb_governor.c" || fail "escalations not published"
grep -q 'resetprop -n tombstoned.max_tombstone_count 0' "$ROOT/post-fs-data.sh" && fail "native crash records still thrown away"
grep -Eq 'for _svc in .*(minidump|mtdoopslog|bootstat)' "$ROOT/service.sh" && fail "bg_trim still stops the crash recorders"
grep -Fq 'kernel panic policy' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show the panic policy"
for _k in persist.sys.crash_dumps persist.sys.pstore_dumps persist.sys.mdlog_dumpback \
          persist.sys.oom_crash_on_watchdog persist.sys.stability.nativehang.enable \
          persist.sys.stability.nativehangII.enable persist.sys.stability.qcom_hang_task.enable \
          persist.sys.stability.scout.enable persist.sys.stability.enable_res_leak_abort; do
  grep -q "^$_k=" "$ROOT/runtime/asb_managed.props" && fail "managed props still set $_k"
done
echo "PASS fix90: panic reboot left to the vendor, pinned light idle escalates"
) || exit 1

# ---- fix94 ----------------------------------------------------------------
(
# fix94: tombstones kept by the platform; carried-over drain rate never replaces a live one;
# the ASB board-temperature cell is not labelled as the die.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $*"; exit 1; }
grep -qE '^tombstoned\.max_tombstone_count=' "$ROOT/runtime/asb_managed.props" && fail "managed props still zero tombstones"
grep -qE '^ro\.tombstoned\.crash\.dump=' "$ROOT/runtime/asb_managed.props" && fail "managed props still disable tombstone dumps"
G="$ROOT/src/asb_governor.c"
grep -q 'if (live_x10 <= 0 && g_smart_drain_last_x10 > 0' "$G" || fail "stale drain rate can override the live one"
grep -q 'if (_live_stale) _pub_win = 0;' "$G" || fail "carried-over rate published with a live window"
grep -q "T('lv_board', 'Board')" "$ROOT/webroot/index.html" || fail "board cell still labelled as die"
for f in "$ROOT"/webroot/i18n/*.json; do
  grep -q '"lv_board"' "$f" || fail "lv_board missing in $f"
  grep -q '"lv_board_tip"' "$f" || fail "lv_board_tip missing in $f"
done
echo "PASS: fix94 contract"
) || exit 1

# ---- fix95 ----------------------------------------------------------------
(
# fix95: the 40% ceiling guard snaps UP to a real OPP; asbdiag reads screen state from the
# governor when the panel node is absent and flags post-boot heat in the throttle warning.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $*"; exit 1; }
W="$ROOT/src/asb_writer.h"
awk '/^static int cpu_floor_ceiling/,/^}/' "$W" > /tmp/_asb_fc.$$ 
grep -q 'if (v >= guard && (up == 0 || v < up)) up = v;' /tmp/_asb_fc.$$ || { rm -f /tmp/_asb_fc.$$; fail "guard still rounds down below 40%"; }
rm -f /tmp/_asb_fc.$$
# Runtime: build the guard against the OP15 prime table and check the result.
T="${TMPDIR:-/tmp}/asb_fix95.$$"; mkdir -p "$T"
cat > "$T/t.c" <<'C'
#include <stdio.h>
static long g_cpu_freq_tables[16][32]; static int g_cpu_freq_table_len[16];
static void cpu_read_freq_tables(void) {}
static long cpu_snap_freq(int p, long w) { long b=0; for (int i=0;i<g_cpu_freq_table_len[p];i++){long v=g_cpu_freq_tables[p][i]; if(v<=w&&v>b)b=v;} return b?b:w; }
#define ASB_MIN_CEILING_PCT_OF_HW 40
static int g_writer_floor_pct = 0;   /* fix184: the records' one-write floor */
C
awk '/^static int cpu_floor_ceiling/,/^}/' "$W" >> "$T/t.c"
cat >> "$T/t.c" <<'C'
int main(void){
  long t[]={1497600,1747200,1900800,2380800,4608000};
  for(int i=0;i<5;i++) g_cpu_freq_tables[1][i]=t[i]; g_cpu_freq_table_len[1]=5;
  int a=cpu_floor_ceiling(1,1497600,0), b=cpu_floor_ceiling(1,1497600,1), c=cpu_floor_ceiling(1,2380800,0);
  if(a!=1900800||b!=1497600||c!=2380800){printf("got %d %d %d\n",a,b,c);return 1;}
  g_writer_floor_pct = 25;   /* the records trying x0.75: 25 % for that write only */
  if(cpu_floor_ceiling(1,1497600,0)!=1497600){puts("lowered floor ignored");return 1;}
  g_writer_floor_pct = 60;   /* never above the 40 % guard */
  if(cpu_floor_ceiling(1,1497600,0)!=1900800){puts("floor override raised the guard");return 1;}
  return 0; }
C
gcc -O0 -o "$T/t" "$T/t.c" 2>"$T/err" || { cat "$T/err"; rm -rf "$T"; fail "guard harness does not build"; }
"$T/t" || { rm -rf "$T"; fail "guard result wrong"; }
rm -rf "$T"
D="$ROOT/tools/asb_diag.sh"
grep -q "grep -m1 '^screen=\[01\]\$' /dev/.asb/state" "$D" || fail "diag plan line has no governor screen fallback"
grep -q 'post-boot dexopt/indexing heat' "$D" || fail "throttle warning does not flag post-boot heat"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix95 contract"
) || exit 1

# ---- fix96 ----------------------------------------------------------------
(
# fix96: budget grading scales by the anchor level; screen forecast falls back to the slot's
# learned drain before a fixed mA; diag block order; zero-second dwell hidden.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
grep -q '(_elapsed \* (long)g_budget_acc_anchor_pct \* 100L)' "$G" || fail "budget grade not scaled by anchor level"
grep -q '(_elapsed \* 100L \* 100L)' "$G" && fail "old per-100% budget grade still present"
# Arithmetic: 44 % anchor, 3.3 h to empty -> 13.3 %/h -> 30 min predicts ~6.7 %.
_p=$(( 1800 * 44 * 100 / (33 * 360) ))
[ "$_p" -ge 660 ] && [ "$_p" -le 670 ] || fail "budget grade arithmetic: $_p"
A="$ROOT/action.sh"

grep -q 'smart_bucket_drain_x10=" /dev/.asb/state' "$A" || fail "action ETA lacks slot fallback"
grep -q '_eta_kind=slot' "$A" || fail "action ETA slot kind missing"
grep -q "kv.smart_bucket_drain_x10 || '0'" "$ROOT/webroot/index.html" || fail "WebUI ETA lacks slot fallback"
for l in ar de en es fr hy id it pt ru tr uk zh; do
  { [ "$l" = en ] || grep "^T_ETA_SLOT=" "$ROOT/runtime/i18n/action_$l.sh" >/dev/null; } || fail "T_ETA_SLOT missing: $l"
  grep -q '"eta_slot"' "$ROOT/webroot/i18n/$l.json" || fail "eta_slot missing: $l"
done
grep -q '^T_ETA_SLOT=' "$A" || fail "T_ETA_SLOT default missing"
D="$ROOT/tools/asb_diag.sh"
_l=$(grep -n 'P "  LMKD / vmpressure props:"' "$D" | cut -d: -f1)
_r=$(grep -n 'for _p in ro.lmk.use_psi' "$D" | cut -d: -f1)
_o=$(grep -n 'P "  OEM toggles' "$D" | cut -d: -f1)
[ "$_l" -lt "$_r" ] && [ "$_r" -lt "$_o" ] || fail "LMKD props not under their header"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag differs"
grep -q '\[ "$_g_dwell" -lt 5 \] && _g_dwell=""' "$A" || fail "zero-second dwell still printed"
echo "PASS: fix96 contract"
) || exit 1
# ---- fix97 ----------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix97: $*"; exit 1; }
[ -e "$ROOT/webroot/switch.mp3" ] && fail "switch.mp3 is back"
grep -q 'switch\.mp3"' "$ROOT/webroot/index.html" && fail "WebUI still loads switch.mp3"
grep -q 'clickAudio' "$ROOT/webroot/index.html" && fail "clickAudio fallback still referenced"
grep -q '^run_queue$' "$ROOT/tools/asb_full_regression.sh" || fail "regression no longer runs the queue"
grep -q 'ASB_REGRESSION_JOBS' "$ROOT/tools/asb_full_regression.sh" || fail "parallel runner missing"
echo "PASS: fix97 contract"
) || exit 1
# ---- fix99 ----------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix99: $*"; exit 1; }
A="$ROOT/action.sh"
F="${TMPDIR:-/tmp}/asb_npl.$$"
sed -n '/^_npl() {/,/^}/p' "$A" > "$F"
[ -s "$F" ] || fail "_npl helper missing"
_got="$(sh -c '. "$1"; M_X=many; M_X_1=one; M_X_2=few; M_E=items
  for n in 1 2 5 11 12 21 24 111 579; do printf "%s " "$(_npl $n M_X)"; done; _npl 3 M_E' _ "$F")"
rm -f "$F"
[ "$_got" = "one few many many many one few many many items" ] || fail "plural forms wrong: $_got"
grep -q '^    M_SES_LEARNED_1="сессия изучена"' "$A" || fail "ru singular form missing"
grep -q '$(_npl "$_l_sess" M_SES_LEARNED)' "$A" || fail "sessions line not pluralised"
grep -q 'в %s проверках' "$ROOT/runtime/i18n/action_ru.sh" && fail "ru vendor-ceiling line still declines a bare count"
echo "PASS: fix99 contract"
) || exit 1
# ---- fix100 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix100: $*"; exit 1; }
W="$ROOT/runtime/asb_wakelock_watch.sh"
grep -q 'had WAKE_LOCK reset by the system - limit re-applied' "$W" || fail "lapsed fitness limit not re-asserted"
grep -q 'had WIFI_MULTICAST reset by the system - denial re-applied' "$W" || fail "lapsed multicast denial not re-asserted"
grep -q 'limit lapsed - the system reset this app-op' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not flag a lapsed limit"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix100 contract"
) || exit 1
# ---- fix101 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix101: $*"; exit 1; }
S="$ROOT/src/asb_smart.h"
grep -q 'static void asb_smart_apply_memory_pressure(asb_smart_runtime_t \*rt, int screen_on) {' "$S" || fail "memory lean has no screen gate"
grep -q '    if (screen_on) return;' "$S" || fail "memory lean still applies with the screen on"
grep -q 'm->misc.screen_on, &g_smart_rt);' "$ROOT/src/asb_governor.c" || fail "modifiers not told the screen state"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS: fix101 contract (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  printf '#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n'
  sed -n '/^static int asb_smart_refresh_rate_hz(void) {/,/^}$/p' "$S" \
    | sed -e 's#"/sys/class/drm/sde-crtc-0/measured_fps"#getenv("FPS_FILE")#' -e 's#static const char \*paths#const char *paths#'
  cat <<'X'
int main(void) { printf("%d\n", asb_smart_refresh_rate_hz()); return 0; }
X
} > "$T/t.c"
"$CC" -O2 -o "$T/t" "$T/t.c" 2>"$T/e" || { cat "$T/e"; fail "refresh fixture did not compile"; }
chk() { printf '%s\n' "$1" > "$T/fps"; r="$(FPS_FILE="$T/fps" "$T/t")"; [ "$r" = "$2" ] || fail "measured_fps '$1' -> $r, want $2"; }
chk 'fps: 59.9 duration:500000 frame_count:30' 59
chk 'fps: 120.0 duration:500000 frame_count:60' 120
chk 'fps: 1.0 duration:500000 frame_count:1' 0
chk '90' 90
echo "PASS: fix101 contract"
) || exit 1
# ---- fix102 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix102: $*"; exit 1; }
M="$ROOT/src/asb_metrics.h"
grep -q 'g_cam_pids\[g_cam_npid++\] = pid;' "$M" || fail "camera scan still stops at the first match"
grep -q 'cam_read_jiffies_all() : cam_read_jiffies(g_cam_pid)' "$M" || fail "camera load not summed"
grep -q 'wall - g_cam_scan_ts >= 300 && wall >= g_cam_hold_until' "$M" || fail "camera set never refreshed"
# fix338: a dead member must schedule a new scan even while cameraserver survives. Otherwise
# a restarted vendor provider is absent from the CPU sum for up to five minutes.
grep -q 'if (g_cam_set_stale && wall >= g_cam_hold_until)' "$M" || fail "a partial camera PID-set loss does not request a rescan"
grep -q 'wall - g_cam_scan_ts >= ASB_CAM_RESCAN_SCREEN_ON_S' "$M" || fail "a stale/unreadable camera PID can cause an unthrottled /proc rescan loop"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS: fix102 contract (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  printf '#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <unistd.h>\n#include <fcntl.h>\n#include <sys/types.h>\n'
  printf '#define ASB_CAM_PID_MAX 8\nstatic pid_t g_cam_pids[ASB_CAM_PID_MAX]; static int g_cam_npid = 0; static int g_cam_set_stale = 0;\n'
  sed -n '/^static unsigned long long cam_read_jiffies(pid_t pid) {/,/^}$/p' "$M"
  sed -n '/^static unsigned long long cam_read_jiffies_all(void) {/,/^}$/p' "$M"
  cat <<'X'
int main(void) {
    volatile unsigned long x = 0; for (unsigned long i = 0; i < 300000000UL; i++) x += i;
    unsigned long long self = cam_read_jiffies(getpid());
    g_cam_pids[0] = 999999; g_cam_pids[1] = getpid(); g_cam_npid = 2;
    unsigned long long all = cam_read_jiffies_all();
    if (all < self) { printf("sum %llu < self %llu\n", all, self); return 1; }
    if (!g_cam_set_stale) { puts("one dead member must mark the surviving set stale"); return 1; }
    g_cam_set_stale = 0;
    g_cam_pids[0] = getpid(); g_cam_npid = 1;
    if (cam_read_jiffies_all() < self || g_cam_set_stale) { puts("a fully live set must not request a rescan"); return 1; }
    g_cam_pids[0] = 999999; g_cam_pids[1] = 999998; g_cam_npid = 2;
    if (cam_read_jiffies_all() != 0ULL) { puts("all dead must read 0"); return 1; }
    if (!g_cam_set_stale) { puts("an entirely dead set must also be stale"); return 1; }
    return 0;
}
X
} > "$T/t.c"
"$CC" -O0 -o "$T/t" "$T/t.c" 2>"$T/e" || { cat "$T/e"; fail "camera fixture did not compile"; }
"$T/t" || fail "camera load sum wrong"
echo "PASS: fix102 contract"
) || exit 1
# ---- fix103 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix103: $*"; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^asb_cpu_cluster_init() {/,/^}$/p' "$ROOT/runtime/profile_core.sh" > "$T/f.sh"
[ -s "$T/f.sh" ] || fail "asb_cpu_cluster_init not found"
mk() { # name present "pol:cpus:max" ...
  d="$T/$1"; mkdir -p "$d/cpufreq"; echo "$2" > "$d/present"; shift 2
  for x in "$@"; do p="${x%%:*}"; r="${x#*:}"; c="${r%%:*}"; m="${r##*:}"
    mkdir -p "$d/cpufreq/policy$p"; echo "$c" > "$d/cpufreq/policy$p/related_cpus"; echo "$m" > "$d/cpufreq/policy$p/cpuinfo_max_freq"; done; }
mk op12 0-7 "0:0 1:2265600" "2:2 3 4:3148800" "5:5 6:2956800" "7:7:3302400"
mk op15 0-7 "0:0 1 2 3 4 5:3628800" "6:6 7:4608000"
mk sm8550 0-7 "0:0 1 2:2016000" "3:3 4 5 6:2803200" "7:7:3187200"
got() { sh -c '. "$1"; PROFILE="$3"; ASB_CPU_SYSFS="$2" asb_cpu_cluster_init; echo "$FG_CPUS|$BG_CPUS"' _ "$T/f.sh" "$T/$1" "$2"; }
[ "$(got op12 battery)" = "0-7|0-1" ] || fail "OP12 battery foreground must include every core: $(got op12 battery)"
[ "$(got op15 battery)" = "0-7|0-5" ] || fail "OP15 battery foreground must include the prime pair: $(got op15 battery)"
[ "$(got sm8550 battery)" = "0-7|0-2" ] || fail "SM8550 battery foreground must include every core: $(got sm8550 battery)"
[ "$(got op12 balanced)" = "0-7|0-1" ] || fail "OP12 balanced: $(got op12 balanced)"
[ "$(got op15 smart)" = "0-7|0-5" ] || fail "OP15 Smart placement changed: $(got op15 smart)"
[ "$(got sm8550 smart)" = "0-7|0-2" ] || fail "SM8550 Smart placement changed: $(got sm8550 smart)"
echo "PASS: fix103/fix233 foreground cpuset contract"
) || exit 1
# ---- fix104 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix104: $*"; exit 1; }
S="$ROOT/service.sh"
grep -q 'writef_retry /dev/cpuset/top-app/cpus         "0-${cpu_max}"' "$S" || fail "service.sh top-app cannot reach every core"
grep -q 'writef_retry /dev/cpuset/foreground/cpus      "0-${cpu_max}"' "$S" || fail "service.sh foreground cannot reach every core"
grep -q '_fg="0-${cpu_max}"' "$S" || fail "service.sh cgroup pass does not use every foreground core"
! grep -q 'bat_fg_end' "$S" || fail "a stale Battery-only foreground cpuset restriction remains"
# The background policy is deliberately unchanged: visible apps get all cores, background does not.
grep -q 'writef_retry /dev/cpuset/background/cpus        "0-${little_end}"' "$S" || fail "background economy cpuset changed"
echo "PASS: fix104/fix233 service cpuset contract"
) || exit 1
# ---- fix107 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix107: $*"; exit 1; }
D="$ROOT/runtime/smart_dynamic_tune.sh"
grep -q "s/^full .*avg10=" "$D" || fail "screen-on swappiness ignores memory stalls"
grep -q 'if \[ "$_psf_i" -ge 2 \] 2>/dev/null && \[ "$_swp" -lt $((_base + 20)) \]; then' "$D" || fail "stall gate changed"
sh -n "$D" || fail "smart_dynamic_tune.sh syntax"
grep -q 'fsm.state == ASB_STATE_MODERATE ? "MODERATE" : "HEAVY"' "$ROOT/src/asb_governor.c" || fail "lift log does not name the state"
# V67-test14: the stall rule on the REAL block of the tuner. A stall that waits for app memory
# coming back out of zram (anon refaults twice the file ones) keeps the profile's value; a stall
# on dropped file pages, no counters, a first run or a stale sample raise it as before.
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{ echo 'set -u; _base=35; _swp=35'
  sed -n '/^    _psf="\$(sed -n .s\/\^full /,/^    # Smart V8 (T5)/p' "$D" | sed '$d' | sed 's#/proc/pressure/memory#"$PSI"#'
  echo 'echo "$_swp"'; } > "$T/blk.sh"
grep -q 'workingset_refault_anon' "$T/blk.sh" && grep -q '_swp=\$((_base + 20))' "$T/blk.sh" || fail "the stall block was not found in the tuner"
vm() { printf 'nr_free_pages 1\nworkingset_refault_anon %s\nworkingset_refault_file %s\n' "$1" "$2" > "$T/vmstat"; }
st() { printf 'some avg10=%s avg60=0 avg300=0 total=1\nfull avg10=%s avg60=0 avg300=0 total=1\n' "$1" "$1" > "$T/psi"; echo "$2 0" > "$T/uptime"
  PSI="$T/psi" ASB_VMSTAT="$T/vmstat" ASB_UPTIME="$T/uptime" ASB_SDT_REFAULT="$T/rf" ASB_SDT_STALL="$T/stall" $3 "$T/blk.sh"; }
for sh in sh dash mksh "busybox ash"; do
  command -v "${sh%% *}" >/dev/null 2>&1 || continue
  rm -f "$T/rf" "$T/stall"
  vm 1000 1000; o="$(st 0.10 100 "$sh")"                 # calm: the sample is taken, nothing changes
  vm 9000 1500; o="$o $(st 3.50 400 "$sh")"              # 8000 anon vs 500 file refaults in 5 min
  s1="$(cat "$T/stall" 2>/dev/null)"
  vm 9100 9500; o="$o $(st 3.50 500 "$sh")"              # 100 anon vs 8000 file
  vm 9150 9520; o="$o $(st 3.50 600 "$sh")"              # too few pages to tell: as before
  vm 99000 9520; o="$o $(st 3.50 3000 "$sh")"            # the sample is 40 min old: as before
  rm -f "$T/rf"; vm 99000 9520; o="$o $(st 3.50 3100 "$sh")"   # no earlier sample
  printf 'workingset_refault 5\n' > "$T/vmstat"; o="$o $(st 3.50 3200 "$sh")"   # an older kernel: one counter
  [ "$o" = "35 35 55 55 55 55 55" ] || fail "$sh: stall rule: $o"
  case "$s1" in "kept|swp=35|anon=8000|file=500|up=400") : ;; *) fail "$sh: the kept stall is not noted: $s1" ;; esac
  grep -q '^raised|swp=55|' "$T/stall" || fail "$sh: the raised stall is not noted: $(cat "$T/stall")"
done
echo "PASS: fix107 contract (+ runtime: a stall on app memory from zram keeps swappiness, a stall on file pages raises it)"
) || exit 1
# ---- fix108 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix108: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
grep -q '(_mem_stall << 1) | screen_on_v;' "$G" || fail "tuner signature has no memory-stall bit"
grep -q 'if (_pf >= 200) {' "$G" || fail "stall entry threshold changed"
grep -q 'else if (_pf >= 0 && _pf < 100) _mem_stall = 0;' "$G" || fail "stall exit hysteresis missing"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS: fix108 contract (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{ printf '#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n'
  sed -n '/^static int asb_read_mem_psi_full_x100(void) {/,/^}$/p' "$G" | sed 's#"/proc/pressure/memory"#getenv("PSI")#'
  printf 'int main(void){printf("%%d\\n", asb_read_mem_psi_full_x100());return 0;}\n'; } > "$T/t.c"
"$CC" -O2 -o "$T/t" "$T/t.c" 2>"$T/e" || { cat "$T/e"; fail "PSI fixture did not compile"; }
printf 'some avg10=7.39 avg60=8.41 avg300=2.74 total=9449753\nfull avg10=4.78 avg60=4.16 avg300=1.26 total=4448849\n' > "$T/p"
[ "$(PSI="$T/p" "$T/t")" = 478 ] || fail "full avg10 parsed as $(PSI="$T/p" "$T/t")"
printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=1\n' > "$T/p"
[ "$(PSI="$T/p" "$T/t")" = -1 ] || fail "missing full line must read -1"
echo "PASS: fix108 contract"
) || exit 1
# ---- fix109 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix109: $*"; exit 1; }
F="$ROOT/src/asb_fsm.h"
grep -Fq 'int _cand[2] = { _multi ? 1 : 0, _multi ? 2 : -1 };' "$F" || fail "light-idle pin still watches only slot 0 on 3/4-cluster parts"
grep -Fq '_li_pin_slot = _sl;' "$F" || fail "pinned slot not remembered for the hold"
grep -Fq '_li_pin_cap = 0; _li_pin_slot = -1; }' "$F" || fail "pinned slot not cleared when the hold ends"
echo "PASS: fix109 contract"
) || exit 1
# ---- fix110 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix110: $*"; exit 1; }
F="$ROOT/src/asb_fsm.h"; G="$ROOT/src/asb_governor.c"
grep -Fq '? _t10 : fsm->ses_temp_ema_x10 + (_t10 - fsm->ses_temp_ema_x10) / 4;' "$F" || fail "session temperature EMA missing"
grep -Fq 'fsm->ses_max_temp_sm         = 0;' "$F" || fail "smoothed peak not reset per session"
grep -Fq 'sin.max_temp_c = (fsm->ses_max_temp_sm > 0) ? fsm->ses_max_temp_sm : fsm->ses_max_temp;' "$G" || fail "learner still taught the raw single-sample peak"
grep -Fq 'ses_max_temp_raw=%d\nses_max_temp_smooth=%d\n' "$G" || fail "raw/smooth peaks not published"
# Safety thresholds keep the RAW peak.
grep -Fq 'if (fsm->ses_max_temp >= 90) cur_cause = 5;' "$G" || fail "safety classification moved off the raw peak"
# EMA arithmetic: a one-tick 94 C spike over a 45 C session must not reach 70 C.
e=450; pk=0; for t in 45 45 94 45 45 45; do e=$(( e + (t*10 - e) / 4 )); s=$(( (e+5)/10 )); [ $s -gt $pk ] && pk=$s; done
[ "$pk" -lt 70 ] || fail "one-tick 94 C spike reached $pk C"
e=450; pk=0; for t in 72 72 72 72 72 72 72 72 72 72 72 72; do e=$(( e + (t*10 - e) / 4 )); s=$(( (e+5)/10 )); [ $s -gt $pk ] && pk=$s; done
[ "$pk" -ge 70 ] || fail "sustained 72 C (12 ticks) reached only $pk C"
echo "PASS: fix110 contract"
) || exit 1
# ---- fix111 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix111: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"; D="$ROOT/tools/asb_diag.sh"
grep -Fq 'if (!_mem_stall) g_mem_stall_entries++;' "$G" || fail "stall entries not counted on the rising edge"
grep -Fq 'mem_stall_now=%d\nmem_stall_entries=%lu\n' "$G" || fail "stall counters not published"
grep -Fq 'screen-on memory stalls since governor start' "$D" || fail "asbdiag does not show memory stalls"
grep -Fq 'current session peak: raw ${_spr}C, smoothed ${_sps}C' "$D" || fail "asbdiag does not show raw vs smoothed peak"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix111 contract"
) || exit 1
# ---- fix112 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix112: $*"; exit 1; }
D="$ROOT/tools/asb_diag.sh"
grep -Fq '(tombstones kept: ${_tbk:-platform default})' "$D" || fail "unset tombstone prop still prints blank"
grep -Fq "see 'last boot reason' below" "$D" || fail "blank boot reason in the timeline"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
for f in "$ROOT"/common/*text.sh; do
  grep -q '^ASB_L_CAM_LIVE_DIRTY2=' "$f" || fail "$(basename "$f") lacks the camera advice"
  grep -qiE '^ASB_L_CAM_LIVE_DIRTY2=.*(disable ASB|отключите ASB|вимкніть ASB)' "$f" && fail "$(basename "$f") still asks to disable ASB first"
done
echo "PASS: fix112 contract"
) || exit 1
# ---- fix113 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix113: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"; F="$ROOT/src/asb_fsm.h"; A="$ROOT/action.sh"
grep -Fq 'int _sm_boot = ((long)(_sm_now - _sm_t0) < 300);' "$F" || fail "boot window still feeds the smoothed peak"
grep -Fq 'if (!_sm_boot && m->therm.temp_valid' "$F" || fail "boot gate not applied"
grep -q '^T_A_VOICE=' "$A" || fail "no English voice-tone line"
for l in ar de es fr hy id it pt ru tr uk zh; do
  grep -q '^T_A_VOICE=' "$ROOT/runtime/i18n/action_$l.sh" || fail "T_A_VOICE missing: $l"
done
# Runtime: level 4 prints +2.0 / -2.4, level 0 and DSP off print nothing.
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^_a_voice=/,/^esac$/p' "$A" > "$T/v.sh"
run() { sh -c '_f() { _sfmt="$1"; shift; printf "$_sfmt\n" "$@"; }; _cfg(){ echo "$V"; }; T_A_VOICE="v %s +%s -%s"; _a_dsp="$D"; . "$1"' _ "$T/v.sh"; }
[ "$(V=4 D=5 run | sed 's/^ *//')" = "v 4 +2.0 -2.4" ] || fail "level 4 rendered as '$(V=4 D=5 run)'"
[ -z "$(V=0 D=5 run)" ] || fail "level 0 printed a line"
[ -z "$(V=4 D=off run)" ] || fail "voice line printed with the DSP off"
echo "PASS: fix113 contract"
) || exit 1
# ---- fix114 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix114: $*"; exit 1; }
L="$ROOT/runtime/asb_lte_screenoff.sh"
# fix131: the drop mark moved to 2 Mbit/s and a sustained-demand mark (3 Mbit/s) was added -
# see test_lte_bulk_runtime.sh.
grep -q '^LIGHT_LOW_KBPS="${ASB_LTE_LIGHT_LOW_KBPS:-2000}"' "$L" || fail "light low mark not 2 Mbit/s"
grep -q '^LIGHT_BUSY_KBPS="${ASB_LTE_LIGHT_BUSY_KBPS:-3000}"' "$L" || fail "no sustained-demand mark"
grep -q '^LIGHT_HIGH_KBPS="${ASB_LTE_LIGHT_HIGH_KBPS:-12000}"' "$L" || fail "light high mark not 12 Mbit/s"
grep -q '^  screen_on) do_screen_on ;;' "$L" || fail "no screen_on entry"
grep -Fq 'asb_lte_screenoff.sh screen_on' "$ROOT/runtime/smart_dynamic_tune.sh" || fail "tuner still restores on every screen-on tick"
grep -Fq 'asb_lte_screenoff.sh restore' "$ROOT/runtime/smart_dynamic_tune.sh" && fail "tuner would undo a light LTE choice"
for c in config/governor.conf config/governor.conf.shipped; do
  grep -q '^net_lte_light=0$' "$ROOT/$c" || fail "$c: net_lte_light not off by default"
done
grep -q '^net_lte_light|' "$ROOT/config/key_ownership.tsv" || fail "key ownership missing"
[ "$(grep -c "net_screen_off_lte net_lte_light" "$ROOT/common/install.sh")" -ge 2 ] || fail "installer does not keep the toggle"
grep -Fq "key:'net_lte_light'" "$ROOT/webroot/index.html" || fail "no WebUI item"
grep -Fq "if (key === 'net_lte_light')" "$ROOT/webroot/index.html" || fail "WebUI toggle not live"
for j in "$ROOT"/webroot/i18n/*.json; do
  grep -q '"net_lte_light"' "$j" || fail "$(basename "$j") lacks net_lte_light"
done
for l in ar de es fr hy id it pt ru tr uk zh; do
  for k in T_N_LTE_LIGHT_LTE T_N_LTE_LIGHT_5G; do
    grep -q "^$k=" "$ROOT/runtime/i18n/action_$l.sh" || fail "$k missing: $l"
  done
done
grep -Fq 'fprintf(f, "screen_on=%d' "$ROOT/src/asb_governor.c" && fail "redundant screen_on= key is back (state has screen=)"
grep -Fq "5G only when needed: LTE chosen" "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report the light mode"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix114 contract"
) || exit 1
# ---- fix115 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix115: $*"; exit 1; }
M="$ROOT/src/asb_metrics.h"
grep -q '#include <sys/system_properties.h>' "$M" || fail "property API not included on Android"
grep -q '^#if defined(__ANDROID__)$' "$M" || fail "property include not guarded for host builds"
# the doze veto runs before every panel node
awk '/^static int metrics_screen_on\(/{f=1} f&&/asb_display_state_read\(\)/{print "prop"; exit} f&&/PATH_SCREEN_STATUS/{print "node"; exit}' "$M" | grep -x prop >/dev/null \
  || fail "a panel node is read before Android's display state"
grep -q 'display_state|' "$ROOT/tools/logkit/_asb_logkit_common.sh" || grep '|wake|disp_state"' "$ROOT/tools/logkit/_asb_logkit_common.sh" >/dev/null \
  || fail "logkit display trace lacks wake/disp_state"
grep -q 'always-on display: %d of %d' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "full-day report does not count lit screen-off samples"
grep -q 'always-on display counted as screen-off' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report AOD time"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix115 contract"
) || exit 1
# ---- fix116 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix116: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
grep -q '^#include <sys/eventfd.h>$' "$G" || fail "eventfd header missing"
grep -q 'dlsym(RTLD_DEFAULT, "__system_property_wait")' "$G" || fail "waiter not resolved at run time (API 24 target)"
grep -q 'asb_disp_waiter_start();' "$G" || fail "waiter never started"
grep -q '^LDFLAGS=(-lm -ldl)' "$ROOT/src/build_ndk_release.sh" || fail "NDK build does not link libdl"
grep -q '^LDFLAGS="-lm -ldl"$' "$ROOT/src/build_termux.sh" || fail "Termux build does not link libdl"
grep -q 'display-state waiter:' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report the waiter"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix116 contract"
) || exit 1
# ---- fix117 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix117: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
grep -q 'asb_bit_test(absb, ABS_MT_POSITION_X) && asb_bit_test(absb, ABS_MT_TRACKING_ID)' "$G" || fail "touch panel not identified by multitouch axes"
grep -q 'INPUT_PROP_DIRECT' "$G" || fail "touchpads/digitisers not excluded"
grep -q 'EVIOCGRAB' "$G" && fail "the touch node must never be grabbed"
grep -q 'touch watch:' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report the touch watch"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix117 contract"
) || exit 1
# ---- fix118 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix118: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
grep -q 'for (int i = 0; i < 20 && !pi; i++)' "$G" && fail "the waiter still gives up after ten minutes"
grep -q 'if (!pi) sleep(ASB_DISP_FIND_RETRY_S);' "$G" || fail "waiter does not keep looking for the property"
grep -q 'if (g_disp_waiter_up == 2 && g_uev_parked) { wake_keys_park(epfd, 0); return; }' "$G" || fail "screen-off still unparks the uevent socket with the waiter live"
grep -q 'if (g_disp_waiter_up == 2 && g_uev_parked) { wake_keys_park(epfd, 1); return; }' "$G" || fail "screen-on leaves the wake keys (touch panel) in epoll"
grep -q 'int _not_wake = (g_disp_waiter_up == 2 && (_dsr == 1 || _dsr == 3 || _dsr == 4));' "$G" || fail "resume chain not skipped when Android says off/doze"
grep -q '} else if (g_disp_waiter_up != 2 && g_uev_parked) {' "$G" || fail "uevent socket not given back when the waiter is gone"
grep -q 'screen_on_resume_skipped=%lu' "$G" || fail "skipped resume chains not published"
grep -q 'resume re-check(s) skipped' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report skipped resume chains"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix118 contract"
) || exit 1
# ---- fix119 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix119: $*"; exit 1; }
L="$ROOT/runtime/asb_lte_screenoff.sh"
grep -q 'case "$_dev" in rmnet\*|ccmni\*|v4-rmnet\*|v4-ccmni\*) return 0 ;; esac' "$L" || fail "CLAT route not read as mobile"
grep -q '"$_IPB" route show table all' "$L" || fail "VPN check still reads only the main table"
grep -q 'v4-rmnet\*|v4-ccmni\*) echo mobile' "$ROOT/runtime/asb_net_apply.sh" || fail "net apply does not class CLAT as mobile"
grep -q 'rmnet\*|ccmni\*|wwan\*|v4-rmnet\*|v4-ccmni\*)' "$ROOT/runtime/asb_net_routes.sh" || fail "route windows do not class CLAT as mobile"
grep -q '^T_N_LTE_LIGHT_HINT=' "$ROOT/action.sh" || fail "no English hint"
for l in ar de es fr hy id it pt ru tr uk zh; do
  grep -q '^T_N_LTE_LIGHT_HINT=' "$ROOT/runtime/i18n/action_$l.sh" || fail "T_N_LTE_LIGHT_HINT missing: $l"
done
grep -q 'g_asb_cfg.log_level >= (g_active_by_touch && calm ? 3 : 1)' "$ROOT/src/asb_governor.c" || fail "touch cadence still floods the log"
echo "PASS: fix119 contract"
) || exit 1
# ---- fix120 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix120: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
F="$ROOT/src/asb_fsm.h"
grep -q 'int cam_open = m->misc.camera_active;' "$G" || fail "camera flag not read by the app-hint inference"
# Four branches, all guarded: the two Smart inferences and, since fix210, their mirror in
# asb_fg_classify_tick on the manual profiles - each heat branch must keep !cam_open.
[ "$(grep -c '} else if (!boot_grace && !cam_open &&' "$G")" = 4 ] || fail "a heat branch still infers a game with the camera open"
grep -q 'static const char \*_snames\[\]' "$G" && fail "heartbeat still carries its own state-name table"
grep -q 'asb_state_names\[fsm.state\] : "?",' "$G" || fail "heartbeat does not use the FSM state names"
# The name table must follow the enum, entry for entry.
_enum="$(sed -n '/^typedef enum {/,/} asb_state_t;/p' "$F" | grep -oE 'ASB_STATE_[A-Z_]+ *= *[0-9]+' | grep -v COUNT | sort -t '=' -k2,2n | sed -E 's/ASB_STATE_([A-Z_]+).*/\1/' | tr '\n' ' ')"
_names="$(sed -n '/^static const char \*asb_state_names\[\] = {/,/};/p' "$F" | grep -oE '"[A-Z_]+"' | tr -d '"' | tr '\n' ' ')"
[ -n "$_enum" ] || fail "state enum not found"
[ "$_enum" = "$_names" ] || fail "asb_state_names ($_names) does not follow the enum ($_enum)"
echo "PASS: fix120 contract"
) || exit 1
# ---- fix121 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix121: $*"; exit 1; }
L="$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q '^lk_capture_jank_row() {' "$L" || fail "no jank row capture"
grep -q 'lk_dumpsys graphicsstats' "$L" || fail "jank trace does not read graphicsstats"
grep -q '/^Janky frames:/ ' "$L" || fail "legacy janky count could be summed instead of the current one"
grep -q 'lk_capture_jank_row "$_phase" "${_dscr:-0}"' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "full-day capture does not record UI smoothness"
grep -q 'UI smoothness today' "$ROOT/tools/asb_diag.sh" || fail "asbdiag has no UI smoothness line"
grep -q 'jank_trace.tsv' "$ROOT/docs/log_schemas.md" || fail "jank_trace.tsv schema not documented"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
grep -q 'int _cma = asb_comfort_ma(m);' "$ROOT/src/asb_governor.c" || fail "comfort trims still read one current sample"
echo "PASS: fix121 contract"
) || exit 1
# ---- fix122 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix122: $*"; exit 1; }
L="$ROOT/runtime/asb_lte_screenoff.sh"
# fix131 restructured the loop (the timer keeps watching after the switch); the mobile-data
# gate is the same comparison.
grep -q '\[ $(( _dk \* DELAY )) -ge $(( OFF_MIN_KIB \* _dt )) \]; }; then' "$L" || fail "screen-off LTE does not wait for mobile data"
grep -q '_screen_off_strict || return 0' "$L" || fail "no re-check right before the switch"
grep -q 'the screen came on during the switch' "$L" || fail "an interrupted switch is not given back"
grep -q '/ccmni\*; do' "$L" || fail "ccmni links not counted by the scripts"
grep -q 'ccmni\*/statistics/rx_bytes' "$ROOT/runtime/asb_screenoff_class.sh" || fail "screen-off classifier ignores ccmni"
grep -q 'strncmp(nm, "ccmni", 5)' "$ROOT/src/asb_metrics.h" || fail "governor does not count ccmni"
grep -q '"rmnet_ipa0"' "$ROOT/src/asb_metrics.h" && fail "governor still adds the ipa0 transport"
grep -q 'quiet_windows=' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report quiet windows"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix122 contract"
) || exit 1
# ---- fix123 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix123: $*"; exit 1; }
M="$ROOT/src/asb_metrics.h"
grep -q 'strstr(type, "cpu_big") || strstr(type, "cpu-big")' "$M" || fail "MediaTek big-core thermal zones not recognised"
grep -q 'strcmp(type, "soc_max") == 0 || strcmp(type, "mtktscpu") == 0' "$M" || fail "MediaTek SoC aggregate not recognised"
grep -q '"/sys/kernel/ged/hal/gpu_utilization",' "$M" || fail "no MediaTek GPU load source"
grep -q 'case_mediatek_lvts_names();' "$ROOT/tests/asb_smart.sh" || fail "no MTK thermal fixture"
echo "PASS: fix123 contract"
) || exit 1
# ---- fix124 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix124: $*"; exit 1; }
S="$ROOT/src/asb_smart.h"
grep -q 'if (asb_smart_pkg_via_activity_top(pkg' "$S" && fail "dumpsys activity top still in the probe chain"
grep -q 'int _topapp = asb_smart_pkg_via_topapp(pkg, sizeof(pkg));' "$S" || fail "top-app cgroup not asked"
grep -q '"/dev/cpuset/top-app/cgroup.procs"' "$S" || fail "top-app cpuset not read"
grep -q 'if (_upn - g_user_poll_ts >= 120' "$ROOT/src/asb_governor.c" || fail "user poll still every few ticks"
grep -q 'from the top-app cgroup' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report top-app answers"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix124 contract"
) || exit 1
# ---- fix125 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix125: $*"; exit 1; }
UI="$ROOT/webroot/index.html"
B="$ROOT/tools/asb_config_backup.sh"
_cell="$(awk '/^\.live-cell \{/{on=1} on{print} on&&/^}/{exit}' "$UI")"
printf '%s\n' "$_cell" | grep -E '^ *min-height: 54px;' >/dev/null || fail "forecast cells do not grow with their text"
printf '%s\n' "$_cell" | grep -E '^ *height: 54px;' >/dev/null && fail "fixed 54px cell height is back"
grep -q '_bundle_write()' "$B" || fail "no single-file export"
grep -q '_bundle_import()' "$B" || fail "no single-file import"
grep -q 'import-path FILE.asb|FILE.conf' "$B" || fail "usage does not name .asb"
grep -q 'const conf = !dir && /\\.(asb|conf)$/i.test(name);' "$UI" || fail "file browser does not list .asb"
A="$ROOT/runtime/asb_audio_apply.sh"
[ "$(grep -c '\[ "$(getprop "$1" 2>/dev/null)" = "$2" \] && return 0' "$A")" -ge 2 ] || fail "persist mirrors still rewritten when unchanged"
S="$ROOT/src/asb_smart.h"
grep -q 'if (screen_on_now && g_stat_probe_topapp > 0 && _ttl < 60) _ttl = 60;' "$S" || fail "dumpsys fallback not held back where the cgroup works"
grep -q 'probe_topapp_empty=%lu' "$ROOT/src/asb_governor.c" || fail "fallback reasons not published"
grep -q '(writer p%d: %s, req %d, holds %lu, backoff %lds)' "$ROOT/src/asb_governor.c" || fail "vendor_ceiling line lacks the writer status"
K="$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q '^lk_cap_share()' "$K" || fail "no time-at-ceiling from time_in_state"
grep -q '^lk_topapp_pkg()' "$K" || fail "no app column in the jank trace"
grep -q 'dstart = int(top / day) \* day' "$ROOT/tools/asb_diag.sh" || fail "asbdiag frames-today still keys on one start time"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix125 contract"
) || exit 1
# ---- fix126 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix126: $*"; exit 1; }
F="$ROOT/src/asb_fsm.h"; G="$ROOT/src/asb_governor.c"; W="$ROOT/src/asb_writer.h"
grep -q '#define ASB_ESC_ENTRY_MARGIN_C 3' "$F" || fail "no entry margin under the exit mark"
grep -q 'if (m->therm.cpu_max_c > _exit_c - ASB_ESC_ENTRY_MARGIN_C) {' "$F" || fail "burst opens right under its own exit mark"
grep -q 'int _pinned = (_pinned_prime && !asb_esc_ceiling_foreign(m, _ps)) ||' "$F" || fail "burst opens under a foreign ceiling"
grep -q 'g_fsm_slot_req_khz\[i\] = cmax\[i\];' "$W" || fail "writer does not record its kept request"
grep -q 'prime_escape_skip_warm=%lu\\nprime_escape_skip_foreign=%lu' "$G" || fail "escape refusals not published"
grep -q 'static int writer_slot_path_idx(int slot)' "$W" || fail "no slot -> policy table mapping"
grep -q 'writer_slot_ceiling(0, fsm.current_caps.cpu_max\[0\], fsm.thermal_cap);' "$G" || fail "vendor_ceiling still snaps with table index = slot"
grep -q 'desired_cpu_max_prime=%d\\neffective_cpu_max_prime=%d' "$G" || fail "prime figures not published"
grep -q 'screen_off_detect=\\"uevent:%lu,display:%lu,tick:%lu\\"' "$G" || fail "screen-off sources not counted"
grep -q 'asb_log("screen OFF (Android display state)")' "$G" || fail "waiter screen-off still logged as a tick"
D="$ROOT/tools/asb_diag.sh"
grep -q 'lifted to the race-to-idle floor (40% of hardware max)' "$D" || fail "asbdiag prime ceiling ignores the floor"
grep -q "_s0n: ASB's own thermal-budget trim" "$D" || fail "asbdiag blames the vendor for ASB's own trim"
grep -q 'screen-off noticed by:' "$D" || fail "asbdiag does not show screen-off sources"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
grep -q '|main_by=${_mb}|prime_by=${_pb}|writer=${_cw:-asb}|req=${_d0:-0}/${_dp:-0}"' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "throttle rows carry no cause"
echo "PASS: fix126 contract"
) || exit 1
# ---- fix127 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix127: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"; A="$ROOT/action.sh"; W="$ROOT/webroot/index.html"
grep -q 'fprintf(f, "forecast_rate_x10=%d\\nforecast_basis=%s\\n", _fr, _fb);' "$G" || fail "governor publishes no forecast"
grep -q '_frx=$(grep -m1 "^forecast_rate_x10=" /dev/.asb/state' "$A" || fail "action does not read the governor forecast"
grep -Fq "const _fPick = lvSlotToMeter(parseInt(kv.forecast_rate_x10 || '0', 10), String(kv.forecast_basis || ''));" "$W" || fail "WebUI does not read the governor forecast"
grep -q '_ton_min=$(( _lvl \* 600 / _eta_rate ))' "$A" || fail "action minutes not percent over rate"
grep -q 'Math.floor(bcap \* 600 / ewma_x10)' "$W" || fail "WebUI minutes not percent over rate"
grep -q 'echo "       ${M_PREDICT}: $(_s "$T_ETA_SCREEN" "$_ton_h" "$_ton_m") ${_eta_note}"' "$A" || fail "Smart card prints its own forecast"
for l in ar de es fr hy id it pt ru tr uk zh; do
  grep -q '^T_ETA_SCREEN=' "$ROOT/runtime/i18n/action_$l.sh" || fail "T_ETA_SCREEN missing: $l"
  grep -q '^T_ETA_AVG=".*%s' "$ROOT/runtime/i18n/action_$l.sh" || fail "forecast note without its rate: $l"
done
for l in ar de en es fr hy id it pt ru tr uk zh; do
  grep -q '"lv_avgdrain_tip"' "$ROOT/webroot/i18n/$l.json" || fail "slot tile tooltip missing: $l"
  grep -q '"unit_pcth"' "$ROOT/webroot/i18n/$l.json" || fail "unit missing: $l"
done
grep -q 'high-input-latency events %d' "$ROOT/tools/asb_diag.sh" || fail "asbdiag latency still a share"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
grep -q 'per cluster: the prime sat under a ceiling ASB did not write' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "verdict ignores the per-cluster cause"
Y="$ROOT/.github/workflows/build-release.yml"
TW="$ROOT/.github/workflows/build-test.yml"
! grep -q 'prerelease:\|PRERELEASE_INPUT\|rc\[1-9\]' "$Y" || fail "obsolete rc/prerelease channel remains"
grep -q 'test_sequence:' "$TW" || fail "test workflow has no positive testN input"
grep -q 'ASB_VER="${BASE_VER}-test${TEST_SEQ}"' "$TW" || fail "testN does not name the build"
[ ! -e "$ROOT/.github/workflows/build-debug.yml" ] || fail "separate debug channel remains"
grep -q '\*conf_tuning_params.json.asbbase) asb_tw_cam_stock "$_bf" && asb_tw_base_rom_ok "$_bf" && continue ;;' "$ROOT/runtime/asb_tweaks.sh" \
  || fail "orphan prune deletes the stock camera baseline before the installer clones"
grep -q '\*conf_tuning_params.json.asbbase) asb_tw_base_rom_stamp "$_bp" ;;' "$ROOT/runtime/asb_tweaks.sh" || fail "camera baseline saved without a ROM stamp"
echo "PASS: fix127 contract"
) || exit 1
# ---- fix128 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix128: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"; P="$ROOT/runtime/profile_core.sh"
grep -q 'if (!_live_stale && live_x10 > 0 && _pub_win >= 600 && _bconf >= 2) {' "$G" || fail "forecast does not lead with the actual drain"
grep -q '"lv_avgdrain": "Расход"' "$ROOT/webroot/i18n/ru.json" || fail "Monitor tile is not the actual drain"
grep -q '"eta_measured": "по факту"' "$ROOT/webroot/i18n/ru.json" || fail "actual forecast label not short"
grep -q '^T_ETA_MEASURED="(по факту %s)"' "$ROOT/runtime/i18n/action_ru.sh" || fail "action actual label"
grep -q 'rm -f "$_ux_base" 2>/dev/null' "$P" || fail "UX baseline restored on every run"
grep -q '\[ "$_cur_anim" = "$_mine" \] && _restore=1' "$P" || fail "restore ignores what the user set afterwards"
grep -q 'true > "$_ux_legacy"' "$P" || fail "legacy 0.8/0.9 cleanup not one-shot"
grep -q 'asb_anim_apply.sh" --if-changed' "$P" || fail "explicit Animation Speed loses to the profile"
grep -q 'animation scales: yours - ASB does not change them' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not name the owner"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix128 contract"
) || exit 1
# ---- fix129 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix129: $*"; exit 1; }
M="$ROOT/src/asb_metrics.h"; L="$ROOT/runtime/asb_apply_ledger.sh"
grep -q '^static void thermal_conf_recheck(time_t now) {' "$M" || fail "no runtime confidence re-check"
grep -q '        thermal_conf_recheck(now);' "$M" || fail "re-check not called from the thermal read"
grep -q 'case_disputed_fallback_promoted_at_runtime();' "$ROOT/tests/asb_smart.sh" || fail "no fixture for the promotion"
grep -q 'thermal_conf_promotions=%lu' "$ROOT/src/asb_governor.c" || fail "promotions not published"
grep -q 'rejected before on this ROM build - not retried' "$L" || fail "refused settings retried every pass"
grep -q '_lg_cr="$(printf' "$L" || fail "ledger note still forks per field"
grep -q "printf '%s|%.120s|%.120s" "$L" || fail "ledger field cap lost"
# An already-recorded setting must be usable while the provider is unavailable.
( . "$ROOT/runtime/asb_baseline.sh"
  d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT
  ASB_PROFILE_BASELINE="$d/ledger"; printf 'setting|global:example|original\n' > "$ASB_PROFILE_BASELINE"
  settings() { echo touched > "$d/read"; return 1; }
  asb_profile_baseline_capture_setting global example && [ ! -e "$d/read" ]
) || fail "baseline capture reads Android for recorded keys"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix129 contract"
) || exit 1
# ---- fix130 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix130: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"; D="$ROOT/tools/asb_diag.sh"
grep -q '^static void asb_main_capacity_parity(asb_profile_caps_t \*caps, const asb_metrics_t \*m,$' "$G" || fail "no main/prime parity"
grep -q 'if (g_parity_main_khz > want_p0) want_p0 = g_parity_main_khz;' "$G" || fail "the raised main ceiling would be logged as a leak"
grep -q 'if (g_parity_main_khz > _d0) _d0 = g_parity_main_khz;' "$G" || fail "desired_cpu_max0 does not include the raise"
grep -q '^static int writer_slot_step_at_least(int slot, long khz) {' "$ROOT/src/asb_writer.h" || fail "no step-at-or-above helper"
grep -q 'capacity at the ceilings: main' "$D" || fail "asbdiag does not show which cluster looks bigger"
grep -q 'main kept level with the prime' "$D" || fail "asbdiag does not report the raise"
grep -q 'uiAudioRelease(ctx, endAt);' "$ROOT/webroot/index.html" || fail "UI sounds keep the audio output open"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix130 contract"
) || exit 1
# ---- fix132 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix132: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"; D="$ROOT/tools/asb_diag.sh"; I="$ROOT/common/install.sh"
grep -q '^#define ASB_PARITY_NEAR_PCT 90' "$G" || fail "no near-parity share"
grep -q 'lift = (int)top; near = 1;' "$G" || fail "level step over the limit still refuses everything"
grep -q 'main_parity_near=%d' "$G" || fail "state does not say the raise is the nearest step"
grep -q 'not raised - level needs $_mpo kHz, over 60% of the main maximum' "$D" || fail "asbdiag still says not needed when the limit refused it"
grep -q 'nearly level (within 10%)' "$D" || fail "asbdiag calls a near-level main ceiling the smaller cluster"
grep -q 'within 10%% of the prime' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "full-day report has no near-level bucket"
grep -q 'ASB_D_BT_STOCK:-BT absolute volume: stock' "$I" || fail "stock BT install prints an empty heading"
for f in "$ROOT"/common/*text.sh; do grep -q '^ASB_D_BT_STOCK=' "$f" || fail "ASB_D_BT_STOCK missing in ${f##*/}"; done
grep -q 'LK_BT_LAST_KIND' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "BT lifecycle recorder still writes a row per duplicate line"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix132 contract"
) || exit 1
# ---- fix133 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix133: $*"; exit 1; }
W="$ROOT/src/asb_writer.h"; D="$ROOT/tools/asb_diag.sh"; L="$ROOT/tools/logkit"
grep -q 'if (!_vendor_hold || requested == h->requested) {' "$W" || fail "a vendor hold still swallows a changed request"
grep -q 'writer_hold_bypass=%lu' "$W" || fail "hold bypasses not published"
grep -q 'sent through a vendor hold' "$D" || fail "asbdiag does not count hold bypasses"
grep -q 'by screen state        : screen on' "$L/asb_log_full_day.sh" || fail "timer wakeups not split by screen state"
grep -q "_ph() { awk" "$L/asb_log_full_day.sh" || fail "cost rates still divide by whole hours"
grep -q '^lk_sysui_verdict() {' "$L/_asb_logkit_common.sh" || fail "SystemUI restart has no verdict"
grep -q 'ASB_DSP_REFERENCE_OPTIONAL' "$ROOT/tests/asb_features.sh" || fail "DSP reference has no explicit source-only switch"
grep -q 'bash tools/asb_source_regression.sh' "$ROOT/.github/workflows/host-regression.yml" || fail "source-only test workflow cannot reach the native build"
grep -q 'export ASB_DSP_REFERENCE_OPTIONAL=1' "$ROOT/tools/asb_source_regression.sh" || fail "source-only entry point does not set its explicit mode"
grep -q 'MODE=SOURCE_ONLY' "$ROOT/tools/asb_full_regression.sh" || fail "runner does not announce source-only mode"
grep -q 'MODE=RELEASE_STRICT' "$ROOT/tools/asb_full_regression.sh" || fail "runner does not announce strict mode"
grep -Fq 'if [ "$_pb_missing" = 1 ] && [ "${{ inputs.strict_reference }}" != true ]; then' "$ROOT/.github/workflows/host-regression.yml" || fail "strict DSP reference gate missing"
grep -q 'ASB_DSP_REFERENCE_OPTIONAL' "$ROOT/.github/workflows/build-release.yml" && fail "release build must never skip the DSP reference"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix133 contract"
) || exit 1
# ---- fix134 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix134: $*"; exit 1; }
F="$ROOT/runtime/asb_wifi_fallback.sh"; N="$ROOT/runtime/asb_net_apply.sh"; B="$ROOT/tools/asb_config_backup.sh"
grep -q '^_enabled() { case "$(_cfg net_wifi_leave)" in weak|unusable|aggressive) return 0 ;; esac; return 1; }' "$F" || fail "leave watch still limited to one rung"
grep -q '^_uses_validation() { case "$(_cfg net_wifi_leave)" in unusable|aggressive)' "$F" || fail "weak rung reads validation"
grep -q '^_release_window() {' "$F" || fail "no escalating release window"
grep -q '_sn="${_sl%%\\|\*}"' "$F" || fail "release-window streak split not mksh-safe"
grep -q '^IDLE_INTERVAL_S=30' "$F" || fail "screen-off watch interval lost"
grep -q '_abw_prev=/data/adb/asb/avoid_bad_wifi.prev' "$N" || fail "avoid_bad_wifi written without keeping the device value"
grep -q 'case "$_nwl" in weak|unusable|aggressive) _wf=1' "$N" || fail "wifi_fallback status ignores weak/unusable"
grep -q 'avoid_bad_wifi.prev ] && _asb_net_any=1' "$ROOT/service.sh" || fail "boot apply skips a pending avoid_bad_wifi restore"
grep -q 'settings put global network_avoid_bad_wifi "$_abw_old"' "$ROOT/uninstall.sh" || fail "uninstall leaves avoid_bad_wifi=1"
grep -q 'Wi-Fi leave watch (' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show the leave watch"
grep -q 'if \[ "${1:-}" = "--no-smart" \]; then _with_smart=0; shift; fi' "$B" || fail "save cannot leave the learning out"
grep -q '^smart_available() {' "$B" || fail "no smart-available probe"
grep -q '^_legacy_import() {' "$B" || fail "older multi-file copies have no line-by-line import"
grep -q "' --no-smart'" "$ROOT/webroot/index.html" || fail "save dialog does not pass the choice"
asb_has_test test_wifi_leave_rungs_runtime.sh || fail "leave-rungs runtime test missing"
asb_has_test test_config_legacy_import_runtime.sh || fail "legacy import runtime test missing"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix134 contract"
) || exit 1
# ---- fix135 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix135: $*"; exit 1; }
A="$ROOT/runtime/asb_audio_apply.sh"; H="$ROOT/runtime/asb_dsp_thermal.sh"
[ -f "$H" ] || fail "no shared heat rule for the DSP gain"
grep -q 'cpu_max_c=' "$A" && fail "the DSP gain still follows the CPU's hottest core"
grep -q '^ASB_DSP_TH_BAT="${ASB_DSP_TH_BAT:-/sys/class/power_supply/battery/temp}"' "$H" || fail "heat rule not on the battery temperature"
grep -q 'case "$_tc_r" in bt|wired|call) echo "$_tc_g"; return 0 ;; esac' "$H" || fail "Bluetooth/wired reduced for heat"
grep -q '1) if \[ "$_ts_t" -ge 450 \]; then echo 2; elif \[ "$_ts_t" -lt 400 \]; then echo 0; else echo 1; fi ;;' "$H" || fail "no hysteresis"
grep -q 'asb_dsp_thermal_tick' "$ROOT/service.sh" || fail "no minute re-check"
grep -q 'if \[ "${_mwake:-0}" = 1 \]; then' "$A" || fail "mirror does not wake the attach daemon on a gain change"
[ -f "$ROOT/runtime/asb_dsp_live.sh" ] || fail "no live effect probe"
grep -q 'asb_dsp_live_state' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show the live effect"
asb_has_test test_dsp_heat_backoff_runtime.sh || fail "heat back-off runtime test missing"
asb_has_test test_dsp_live_state_runtime.sh || fail "live state runtime test missing"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix135 contract"
) || exit 1
# ---- fix136 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix136: $*"; exit 1; }
W="$ROOT/runtime/asb_wakelock_watch.sh"; N="$ROOT/runtime/asb_net_apply.sh"; V="$ROOT/runtime/asb_ltpo_video.sh"
grep -q 'org.thoughtcrime.securesms|im.molly' "$W" || fail "Signal not protected by its real package id"
grep -q '^_wl_doze_exempt() {' "$W" || fail "apps exempt from battery optimisation can be restricted"
grep -q '^_wl_release_protected() {' "$W" || fail "a wrong earlier restriction is never released"
grep -q 'case "$_pall" in \*" congctl "\*) _congctl_ok=1; return 0 ;; esac' "$N" || fail "per-route congctl not decided on evidence"
grep -q 'cc\[\$_pk\]=\$_pw-pending' "$N" || fail "stale unsupported congestion verdict kept"
grep -q 'REARM_QUIET_S="${ASB_LTPO_REARM_QUIET_S:-10}"' "$V" || fail "no longer quiet after a touch restore"
grep -q 'ok_asb_dynamic (actual = ASB' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "a matching dynamic cap still reported as DESYNC"
grep -q 'T_N_SUF_WAIT' "$ROOT/action.sh" || fail "action screen silent about a per-link choice waiting for its link"
for t in test_wakelock_messenger_guard_runtime.sh test_net_congctl_probe_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix136 contract"
) || exit 1
# ---- fix137 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix137: $*"; exit 1; }
W="$ROOT/runtime/asb_wakelock_watch.sh"
grep -q 'elif \[ "\$_act" = 1 \] && \[ "\$_s" -lt 600 \] 2>/dev/null && \[ "\$_h" != 1 \]; then' "$W" || fail "a two-minute holder can still be restricted"
grep -q '^_wl_used_today() {' "$W" || fail "an app used today can be restricted"
grep -q '^_wl_rules_migrate() {' "$W" || fail "old-rule restrictions never handed back"
grep -Eq '(_idle_due|\{ _idle_due \|\| _ev_due; \}) && _force=1 \|\| continue' "$ROOT/service.sh" || fail "idle DSP route never refreshed"
grep -q 'in the interval the screen changed state' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "screen-change traffic still silently dropped"
grep -q "no ASB record of changing it" "$ROOT/tools/asb_diag.sh" || fail "avoid-bad-Wi-Fi owner not named"
for t in test_dsp_route_idle_runtime.sh test_logkit_traffic_edge_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix137 contract"
) || exit 1
# ---- fix138 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix138: $*"; exit 1; }
N="$ROOT/runtime/asb_net_apply.sh"
grep -q '_out="\$_out qdisc\[\$_pk\]=\$_pw-pending"' "$N" || fail "a per-link qdisc with no link still has no verdict"
grep -qF 'qdisc\[wifi*-pending*)' "$N" || fail "mapper has no pending for the Wi-Fi qdisc"
w="$(grep -nF 'qdisc\[wifi*-pending*)' "$N" | cut -d: -f1)"; g="$(grep -nF 'qdisc\[wifi*)' "$N" | head -1 | cut -d: -f1)"
[ "$w" -lt "$g" ] || fail "qdisc pending line after the generic ok line"
grep -q "case \"\$_pv\" in ''|\*=unsupported)" "$N" || fail "congestion kind without a verdict not filed as pending"
grep -qF 'if ! asb_kc_same "$_aka_want" "$_aka_before"; then' "$ROOT/runtime/asb_kernel_controls.sh" || fail "MGLRU readback-equal value is still rewritten"
grep -q 'lru_gen_took_' "$ROOT/runtime/smart_dynamic_tune.sh" || fail "the per-boot readback memo is gone: a clamped node (OP15 reads 0x0001) never equals a 5/7 request, so the helper's equal-value skip alone rewrites it on every Smart pass"
grep -q 'a bit missing here is one this kernel does not keep' "$ROOT/tools/asb_diag.sh" || fail "MGLRU bits not explained"
grep -q 'an app that held the CPU for 10+ minutes and was not used today' "$ROOT/webroot/i18n/en.json" || fail "wakelock card does not describe the fix137 rule (dev60: in the Act line of the per-option table)"
for f in "$ROOT"/webroot/i18n/*.json; do
  case "${f##*/}" in en.json) continue ;; esac
  grep -q '10' "$f" || fail "${f##*/} lacks the wakelock rule text"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix138 contract"
) || exit 1
# ---- fix139 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix139: $*"; exit 1; }
E="$ROOT/src/DSP_AIDL/asb_effect_aidl.cpp"
grep -q 'void queueCommon(const Parameter::Common& common)' "$E" || fail "AIDL effect has no way to take a new stream format"
grep -q 'mContext->queueCommon(param.get<Parameter::common>())' "$E" || fail "setParameter does not hand a new Parameter::common to the context"
grep -q 'if (mCommonPending.load(std::memory_order_acquire)) applyPendingCommonLocked();' "$E" || fail "process() never applies a queued format"
grep -q 'std::unique_lock<std::mutex> core(mCoreLock, std::try_to_lock);' "$E" || fail "process() waits on a settings push (or does not guard the core)"
grep -q 'applyTunables(mPushedGainMb);' "$E" || fail "a format change drops the gain pushed over binder"
grep -q 'mPushedGainMb = gainMb;' "$E" || fail "pushed gain not remembered"
# The freshness gate must not demand the new literal: an older library keeps working.
grep -q 'ASB reconfigure' "$ROOT/src/build_ndk_release.sh" && fail "release gate demands the fix139 literal"
grep -q 'rate=%s session=' "$ROOT/runtime/asb_dsp_live.sh" || fail "live state does not show the output rate"
grep -q '(Input|Record) thread' "$ROOT/runtime/asb_dsp_live.sh" || fail "capture threads counted against the output"
grep -q "ASB reconfigure" "$ROOT/tools/asb_diag.sh" || fail "asbdiag silent about a pre-fix139 library on a non-48 kHz output"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix139 contract"
) || exit 1
# ---- fix140 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix140: $*"; exit 1; }
C="$ROOT/tools/logkit/_asb_logkit_common.sh"
grep -q '> "\$LK_OUT_DIR/.wl_uid_delta"' "$C" || fail "per-uid batterystats deltas not kept"
grep -q "not one app's total moved in" "$C" || fail "a stalled batterystats still reads as 'no app held a wakelock'"
grep -q '^lk_capture_on_battery()' "$C" || fail "stall check not limited to a capture on battery"
grep -q 'batterystats disagrees with these samples:' "$C" || fail "live holders not checked against batterystats"
grep -q 'within %s (%s), by ASB state and touch' "$C" && grep -q 'wn += within(top, "most frames")' "$C" || fail "jank by state not shown inside one app"
F="$ROOT/tools/logkit/asb_log_full_day.sh"
grep -n 'echo "' "$F" | grep '`' >/dev/null && fail "a backtick inside a double-quoted echo runs a command"
grep -q "'hfp_audio_disconnect' is an HFP/SCO audio-link detach" "$F" || fail "Bluetooth evidence line still empty"
grep -q 'Look again for up to 3 s before naming anything' "$ROOT/tools/asb_diag.sh" || fail "asbdiag grades a momentary boost as a vendor floor"
grep -q 'vendor floor - \$_drv/\$_gov clamps the minimum, not a write failure' "$ROOT/tools/asb_diag.sh" && fail "unproven vendor-floor claim still printed"
for t in test_logkit_bstats_stall_runtime.sh test_jank_app_state_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix140 contract"
) || exit 1
# ---- fix141 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix141: $*"; exit 1; }
M="$ROOT/src/asb_metrics.h"; G="$ROOT/src/asb_governor.c"
grep -q 'No camera guard while the screen is off (fix141)' "$M" || fail "camera guard still runs with the screen off"
awk '/static int metrics_camera_active/ { f = 1 } f && /if \(!g_cam_scr_prev\) \{/ { ok = 1; exit } END { exit !ok }' "$M" || fail "screen-off check not in the camera probe"
grep -q '^static int metrics_pcm_playing(void)' "$M" || fail "no PCM playback probe"
grep -q 'if (!g_offdrain_media && metrics_pcm_playing() == 1) g_offdrain_media = 1;' "$G" || fail "screen-off drain does not notice playback"
grep -q 'g_offdrain_media_skipped++;' "$G" || fail "a window with music still counts as idle"
grep -q 'if (got >= 3 && fmt == ASB_OFFDRAIN_FMT' "$G" || fail "a pre-fix141 idle figure (music mixed in) is still trusted"
grep -q 'offdrain_media_skipped=%d' "$G" || fail "skipped windows not published"
grep -q 'if (!need_thermal && metrics.misc.screen_on && g_last_thermal_read_ts > 0 &&' "$G" || fail "a screen-on tick can still decide on an hours-old temperature"
grep -q 'not below the race-to-idle floor' "$G" || fail "cooldown log still claims the hardware minimum"
grep -q '^asb_cgroup_detach()' "$ROOT/runtime/asb_cgroup.sh" || fail "no cgroup detach helper"
for f in asb_ltpo_video.sh asb_wifi_fallback.sh asb_lte_screenoff.sh; do
  grep -q 'asb_cgroup_detach \$\$' "$ROOT/runtime/$f" || fail "$f watcher stays in the WebUI's app cgroups"
done
grep -q "uid_\[0-9\]+|/apps|/top-app|/foreground|frozen" "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "recorder still calls top-app not_needed"
grep -q '"runtime/asb_cgroup.sh"' "$ROOT/.github/workflows/build-release.yml" || fail "release build does not require asb_cgroup.sh"
grep -q '^_asb_tombstones() {' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not name crashed processes"
grep -q '^lk_emit_native_crashes() {' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "captures do not name crashed processes"
grep -q '^lk_direct_temps() {' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "stale governor temperatures still in the phase table"
grep -q 'com.radolyn.ayugram' "$ROOT/runtime/asb_wakelock_watch.sh" || fail "Telegram forks not protected"
for t in test_camera_pcm_native_runtime.sh test_cgroup_detach_runtime.sh test_native_crash_names_runtime.sh test_logkit_stale_temp_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
asb_has_test test_camera_pcm_native.c || fail "native fixture source missing"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix141 contract"
) || exit 1
# ---- fix142 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix142: $*"; exit 1; }
W="$ROOT/webroot/index.html"; C="$ROOT/tools/logkit/_asb_logkit_common.sh"; F="$ROOT/tools/logkit/asb_log_full_day.sh"
grep -q 'function cfgProfileShowResult(res)' "$W" || fail "save/apply outcome not shown in the window"
grep -q 'cfg_res_opened_banner' "$W" || fail "an opened file is not marked as not applied"
grep -q 'const settingsDone = ' "$W" || fail "a Smart-only failure after the settings were written reads as nothing applied"
grep -q 'echo "changed=' "$ROOT/tools/asb_config_backup.sh" || fail "restore does not report what it changed"
grep -q '} > "$_out.part" && mv -f "$_out.part" "$_out"' "$F" || fail "full-day report still rewritten in place"
grep -q 'phase_summary.txt.part' "$F" || fail "phase summary still rewritten in place"
grep -q 'oa = age; if (offst > 0 && e - offst < oa) oa = e - offst' "$C" || fail "live holds compared with batterystats including screen-on time"
grep -q '^lk_screen_off_min() {' "$C" || fail "stall claim without screen-off time"
grep -q 'first frame outside libc' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not name the crashing code"
grep -q 'first frame outside libc' "$C" || fail "captures do not name the crashing code"
grep -q "AIDL library: fix139 build" "$ROOT/tools/asb_diag.sh" || fail "asbdiag cannot tell which DSP library is installed"
grep -q '^T_S_MC_PAST=' "$ROOT/action.sh" || fail "multicast with Wi-Fi off still reads as a present cost"
for f in "$ROOT"/runtime/i18n/action_*.sh; do grep -q '^T_S_MC_PAST=' "$f" || fail "T_S_MC_PAST missing in ${f##*/}"; done
asb_has_test test_config_restore_outcome_runtime.sh || fail "outcome test missing"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix142 contract"
) || exit 1
# ---- fix143 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix143: $*"; exit 1; }
C="$ROOT/tools/logkit/_asb_logkit_common.sh"; F="$ROOT/tools/logkit/asb_log_full_day.sh"
grep -q '^lk_gfx_pkg_delta() {' "$C" || fail "jank trace does not record which app drew the janky frames"
grep -q '|fg_pkg|jank_pkgs|wake"' "$C" || fail "jank trace header lacks column 17"
grep -q 'steady floor: %.2f janky frames a second' "$C" || fail "report does not tell a steady floor from lag"
grep -q 'printf "%-16s %9s %9s %8s %8s\\n", "ASB state", "intervals", "frames", "janky", "janky/s"' "$C" || fail "state table without janky/s"
grep -q '^asb_gfx_run_delta() {' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not measure frames per app while it runs"
grep -q 'wake_lock=\[^:" \]\*:"\\\*walarm' "$C" || fail "alarm list still counts releases and summary lines"
grep -q 'alarmtimer -16: a wake-up alarm was due within 2 s' "$C" || fail "alarmtimer refusals still called driver faults"
grep -q '^lk_wh_app_parse() {' "$C" || fail "phase holders still batterystats running totals"
grep -q '^lk_wh_kernel_snap() {' "$C" || fail "kernel holders not measured per phase"
grep -q 'LK_PH_SNAPSHOT=1' "$F" || fail "interim report snapshot still writes holder blocks"
grep -q 'asb_wakelock_watch.sh" fitness' "$ROOT/service.sh" || fail "fitness limit not put back after boot"
grep -q '^if \[ "\${1:-}" = fitness \]; then' "$ROOT/runtime/asb_wakelock_watch.sh" || fail "watcher has no fitness-only pass"
for t in test_jank_floor_runtime.sh test_phase_wakeholders_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix143 contract"
) || exit 1
# ---- fix144 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix144: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
grep -q 'runtime/asb_reconcile.sh"' "$G" && fail "governor still spawns the no-op reconcile --once"
grep -q 'runtime/asb_watchdog.sh"' "$G" && fail "governor still spawns the no-op watchdog --once"
grep -q '^asb_gov_liveness() {' "$ROOT/service.sh" || fail "no governor liveness check"
grep -q '^    asb_gov_liveness$' "$ROOT/service.sh" || fail "liveness check not on the housekeeping tick"
grep -q 'stopped cleanly (pid %d)' "$G" || fail "a clean stop leaves no trace"
grep -q '^asb_gov_starts() {' "$ROOT/tools/asb_diag.sh" || fail "asbdiag cannot tell crashes from boots"
grep -q "with the native governor the ROM's value stays" "$ROOT/tools/asb_diag.sh" || fail "asbdiag still names a gmin target nothing applies"
asb_has_test test_gov_liveness_runtime.sh || fail "liveness test missing"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix144 contract"
) || exit 1
# ---- fix145 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix145: $*"; exit 1; }
W="$ROOT/webroot/index.html"; D="$ROOT/tools/asb_diag.sh"
grep -q 'id="cfgSoundBtn" type="button" onclick="uiSoundToggle()"' "$W" || fail "no switch for the interface sounds"
grep -q '^function uiOtherAudioRefresh() {' "$W" || fail "cues still play over another app's audio"
grep -q "if (_screen !== _cfgShownScreen) {" "$W" || fail "settings entrance runs on every repaint (cards twitch)"
grep -q '^_vlim="$(grep -iE .safe_?media' "$D" || fail "asbdiag does not show Android's volume limits"
# D12 speed: the volume limits come from the one cached dumpsys audio, not a fresh dump
grep -q '^_ap="$(dumpsys audio 2>/dev/null)"' "$D" || fail "asbdiag no longer caches dumpsys audio"
[ "$(grep 'dumpsys audio 2>' "$D" | grep -vc '|| _ap=')" = 1 ] || fail "asbdiag runs dumpsys audio more than once"
[ "$(grep 'dumpsys media.audio_flinger 2>' "$D" | grep -vc '|| _afd=')" -le 2 ] || fail "asbdiag re-dumps audio_flinger per check"
grep -q 'collection time: ' "$D" || fail "asbdiag does not print per-section collection time"
grep -q 'disabled|on) V "BT absolute volume disabled' "$D" || fail "asbdiag ignores bt_absvol_mode=disabled"
grep -q 'dsp_load_check.txt' "$D" || fail "asbdiag does not print the boot DSP load check"
grep -q '_dlc=/data/adb/asb/dsp_load_check.txt' "$ROOT/service.sh" || fail "no DSP load check a minute after boot"
grep -q '# volume limits (safe media volume, sound dose, absolute volume)' "$ROOT/tools/logkit/_asb_logkit_common.sh" \
  || fail "full-day audio snapshot without the volume limits"
asb_has_test test_webui_quiet_ui_runtime.sh || fail "quiet-ui test missing"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix145 contract"
) || exit 1
# ---- fix146 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix146: $*"; exit 1; }
I="$ROOT/common/install.sh"; C="$ROOT/tools/logkit/_asb_logkit_common.sh"; D="$ROOT/tools/asb_diag.sh"
grep -q '^asb_reset_odm_binds() {' "$I" || fail "no odm bind reset ahead of the audio stage"
grep -q '^asb_odm_bound_by_asb() {' "$I" || fail "the generator cannot tell its own bind from stock"
sed -n '/^asb_generate_odm_binds() {/,/^}/p' "$I" | grep 'rm -rf "$_ob_root"' >/dev/null && fail "the generator wipes the DSP registration's bind again"
grep -q '^lk_cluster_roles() {' "$C" || fail "jank trace still guesses main/prime from policy numbers"
grep -q 'wn += within(topj, "most janky frames")' "$C" || fail "no table for the app with the most janky frames"
grep -q 'the little cluster (%s) runs no UI' "$C" || fail "report does not name the clusters on a 4-cluster part"
grep -q '_tier="little"; \[ "$_npol" -eq 2 \] && _tier="main"' "$D" || fail "asbdiag calls the six main cores little"
grep -q 'no ASB entry and no runtime bind queued - check the active SKU' "$D" || fail "asbdiag does not explain a stock /odm effects config"
for t in test_cluster_roles_runtime.sh test_odm_bind_reinstall_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix146 contract"
) || exit 1
# ---- fix148 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix148: $*"; exit 1; }
C="$ROOT/tools/logkit/_asb_logkit_common.sh"; F="$ROOT/tools/logkit/asb_log_full_day.sh"
grep -q '^lk_power_state() {' "$C" || fail "no power state that knows a paused charge"
grep -q 'case "$(lk_power_state "$_cs")" in' "$F" || fail "a battery-protection hold is filed as sleep again"
grep -q 'longest stretch off the charger was' "$F" || fail "night verdict counts the charger"
grep -q 'kernel holder on the charger:' "$F" || fail "charging-idle verdict names no kernel holder"
grep -q "else if (st\[0\] == 'D')                 b->charging = 0;" "$ROOT/src/asb_metrics.h" || fail "governor reads Not charging as on battery"
asb_has_test test_charge_hold_runtime.sh || fail "charge hold test missing"
echo "PASS: fix148 contract"
) || exit 1
# ---- fix149 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix149: $*"; exit 1; }
C="$ROOT/tools/logkit/_asb_logkit_common.sh"; F="$ROOT/tools/logkit/asb_log_full_day.sh"
grep -q '^lk_bt_dump_filter() {' "$C" || fail "BT evidence still crowded out by Android 16 flag lines"
[ "$(grep -c 'lk_dumpsys bluetooth_manager 2>/dev/null | lk_bt_dump_filter' "$C")" = 2 ] || fail "a BT dump left unfiltered"
grep -q 'fwmark 0x0/0xffff iif lo .*lookup ' "$ROOT/runtime/asb_wifi_fallback.sh" || fail "leave-bad-Wi-Fi blind under a VPN"
grep -q 'fwmark 0x0/0xffff iif lo .*lookup ' "$ROOT/runtime/asb_lte_screenoff.sh" || fail "LTE check guesses the network under a VPN"
grep -q 'measured screen-off mobile traffic %.1f MiB, Wi-Fi %.1f MiB' "$F" || fail "screen-off traffic counts mobile only"
grep -q '_label="LITTLE"; \[ "$_cv_np" -eq 2 \] && _label="MAIN"' "$C" || fail "cap_verify calls the six main cores LITTLE"
grep -q 'metrics.bat.charging ? -1 : metrics.bat.current_ma' "$ROOT/src/asb_governor.c" || fail "hourly learner takes charging current as drain"
grep -q "tr '\\\\n' ',' | sed 's/,\$//') fps video" "$ROOT/runtime/asb_ltpo_video.sh" || fail "LTPO log line breaks on two rates"
for t in test_wifi_default_vpn_runtime.sh test_learner_charging_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
echo "PASS: fix149 contract"
) || exit 1
# ---- fix150 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix150: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"; C="$ROOT/tools/logkit/_asb_logkit_common.sh"; D="$ROOT/tools/asb_diag.sh"
# fix223 deliberately adds touch_active for Battery's already-armed continuous-touch hold.
grep -q '^static int asb_unlock_lift_update(int screen_on, int touch_kick, int touch_active,$' "$G" || fail "no unlock lift"
grep -q '^static void asb_smart_night_awake(int screen_on, int daypart, int is_weekend, time_t now) {$' "$G" || fail "no night-awake lean"
grep -q '^unlock_lift_s=3$' "$ROOT/config/governor.conf" && grep -q '^smart_night_awake=1$' "$ROOT/config/governor.conf" || fail "not shipped on"
cmp -s "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" || fail "shipped governor.conf differs"
grep -q 'NF >= 18 && $18 == "wake" {' "$C" || fail "wake rows mixed into the ordinary jank figures"
grep -q '"wake" >> "$LK_OUT_DIR/jank_trace.tsv"' "$C" || fail "the wake itself is still in no row"
grep -q '_s0n="little"; \[ "$_s1n" = "prime" \] && _s0n="main"' "$D" || fail "asbdiag cap line calls the main cores little"
grep -q 'waiting_for_wifi_default_route) _f "       $T_N_FB_WAIT" ;;' "$ROOT/action.sh" || fail "action screen prints the watcher's raw token"
for t in test_unlock_lift_runtime.sh test_smart_night_awake_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix150 contract"
) || exit 1
# ---- fix151 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix151: $*"; exit 1; }
D="$ROOT/tools/asb_diag.sh"
_ln_nv="$(grep -n '^\[ -n "\$NVBASE" \] || NVBASE=/data/adb$' "$ROOT/customize.sh" | cut -d: -f1)"
_ln_fn="$(grep -n '^\. \$TMPDIR/functions.sh$' "$ROOT/customize.sh" | cut -d: -f1)"
[ -n "$_ln_nv" ] && [ -n "$_ln_fn" ] && [ "$_ln_nv" -lt "$_ln_fn" ] || fail "NVBASE not defaulted before the template reads it"
grep -q '  resetprop -n audio.safemedia.bypass true >/dev/null 2>&1 || true' "$ROOT/post-fs-data.sh" || fail "limiter switch does not set the bypass before Android starts"
grep -q 'audio.safemedia.bypass = ${_smb:-<unset>}' "$D" || fail "asbdiag does not show the bypass"
grep -q '_no_now="$(ls -d /sys/class/net/\*/queues/rx-\* 2>/dev/null | wc -l):$(cat /sys/class/net/wlan\*/tx_queue_len' "$ROOT/service.sh" || fail "a Wi-Fi queue reset by the driver is not noticed"
grep -q 'the queue did not take (send this diag)' "$D" || fail "asbdiag does not judge the Wi-Fi queue"
# test31: the signature is stored after the run, or the run's own queue write reads as a change.
awk '/sh "\$MODDIR\/runtime\/asb_net_offload.sh" >\/dev\/null 2>&1$/{r=1;next} r&&/_no_prev="\$\(ls -d \/sys\/class\/net\/\*\/queues\/rx-\*/{ok=1} /^    done$/{r=0} END{exit !ok}' "$ROOT/service.sh" || fail "the net watcher stores the pre-run signature (re-applies after its own write)"
grep -q '^CONFIRM_INTERVAL_S=3$' "$ROOT/runtime/asb_wifi_fallback.sh" || fail "no fast confirmation"
for t in test_net_txqueue_runtime.sh test_wifi_leave_fast_confirm_runtime.sh test_asbdiag_report_host_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix151 contract"
) || exit 1
# ---- fix152 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix152: $*"; exit 1; }
D="$ROOT/tools/asb_diag.sh"
Z="$ROOT/runtime/asb_doze_apply.sh"
H="$ROOT/webroot/index.html"
grep -q '^if \[ "${1:-}" = list \]; then$' "$Z" || fail "the applier has no list for the picker"
_ln_l="$(grep -n '^if \[ "${1:-}" = list \]; then$' "$Z" | cut -d: -f1)"
_ln_c="$(grep -n '^case "$_lvl" in$' "$Z" | head -1 | cut -d: -f1)"
[ -n "$_ln_l" ] && [ -n "$_ln_c" ] && [ "$_ln_l" -lt "$_ln_c" ] || fail "list runs after the night block that pauses AOD"
grep -q '_ga_file="${_DZ_DIR}/doze_whitelist_added"' "$Z" || fail "no record of the exemptions ASB grants"
grep -q 'done < /data/adb/asb/doze_whitelist_added' "$ROOT/uninstall.sh" || fail "uninstall leaves ASB's grants behind"
grep -q 'doze_whitelist_removed" "$D/doze_whitelist_keep" 2>/dev/null' "$ROOT/runtime/asb_wakelock_watch.sh" || fail "wakelock watcher forgets apps the trim removed"
grep -q '^async function dozeOpenEditor() {$' "$H" || fail "no picker"
grep -q 'id="dozeKeepSearch" type="search"' "$H" || fail "the picker has no search"
grep -q 'made exempt by ASB: $(_dzn added)' "$D" || fail "asbdiag does not show the trim's records"
for t in test_doze_keep_list_runtime.sh test_webui_doze_keep_picker_runtime.sh test_wakelock_trimmed_exempt_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix152 contract"
) || exit 1
# ---- fix153 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix153: $*"; exit 1; }
D="$ROOT/tools/asb_diag.sh"
grep -q ' s of CPU per hour"$' "$D" || fail "asbdiag does not put ASB's CPU per hour"
grep -q '^    lk_emit_wifi_leave_summary$' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "the capture does not report Wi-Fi leaving"
grep -q '^  lk_wifi_leave_collect$' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "the capture does not keep the watcher's events"
[ -s "$ROOT/docs/field_baseline/fix150.json" ] || fail "no fix150 baseline to compare against"
[ -f "$ROOT/tools/asb_capture_compare.py" ] || fail "no comparison tool"
for t in test_logkit_wifi_leave_runtime.sh test_capture_compare_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix153 contract"
) || exit 1
# ---- fix154 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix154: $*"; exit 1; }
H="$ROOT/webroot/index.html"
grep -q '^  --page-fade-in: 0.18s;$' "$H" || fail "no fade timing"
grep -q 'translateX(-50%) translateX(120%)' "$H" && fail "pages still slide in from the right"
grep -q '^  audio_remove_volume_limit:APPLY_REBOOT,$' "$H" || fail "the limiter card still claims to apply at once"
grep -q "resetprop -n audio.safemedia.bypass true'" "$H" || fail "the limiter switch does not set the bypass"
grep -q '^LIGHT_HOLD_MAX_S="${ASB_LTE_LIGHT_HOLD_MAX_S:-2400}"$' "$ROOT/runtime/asb_lte_screenoff.sh" || fail "no growing 5G hold"
grep -q 'T_A_LIMIT_ON=' "$ROOT/action.sh" || fail "action screen does not show the limiter"
grep -q 'ASB_DOZE_KEEP:-/data/adb/asb/doze_whitelist_keep' "$ROOT/service.sh" || fail "background trim ignores the keep list"
for t in test_lte_light_flap_runtime.sh test_keep_list_guards_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
echo "PASS: fix154 contract"
) || exit 1
# ---- fix155 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix155: $*"; exit 1; }
H="$ROOT/webroot/index.html"
grep -q "opts:\['off','all','speaker','wired','bt','speaker+wired','speaker+bt','wired+bt'\], name:'DSP Outputs'" "$H" || fail "DSP Outputs has no off"
grep -q '^_dsp_out_off=0$' "$ROOT/runtime/asb_audio_apply.sh" || fail "the applier does not know DSP Outputs = off"
grep -q '_dspp inactive_reason "outputs_off"' "$ROOT/runtime/asb_audio_apply.sh" || fail "DSP Outputs = off does not record why the DSP is off"
grep -q "{ key:'audio_resampler', type:'seg', def:'stock', stock:'stock', opts:\['stock','high','max'\]" "$H" || fail "no resampler card"
grep -q "{ key:'media_vol_steps', type:'range', def:'stock', stock:'stock'" "$H" || fail "no volume steps card"
grep -q '^  audio_resampler:APPLY_REBOOT,$' "$H" || fail "the resampler card does not ask for a reboot"
grep -q '^  media_vol_steps:APPLY_REBOOT,$' "$H" || fail "the volume steps card does not ask for a reboot"
for k in audio_resampler media_vol_steps; do
  grep -q "^$k=stock$" "$ROOT/config/governor.conf" || fail "$k not shipped as stock"
  grep -q "^$k|advanced|webui_sensitive|" "$ROOT/config/key_ownership.tsv" || fail "$k has no owner"
  [ "$(grep -c " $k " "$ROOT/common/install.sh")" -ge 2 ] || fail "$k is not carried over on update"
done
grep -q 'resetprop -n ro.config.media_vol_steps "$_mv_st"' "$ROOT/post-fs-data.sh" || fail "volume steps are not set before Android starts"
grep -q 'resetprop -n ro.audio.resampler.psd.stopband "$_rs_sb"' "$ROOT/post-fs-data.sh" || fail "the resampler is not set before Android starts"
grep -q 'cyr = re.compile' "$ROOT/tools/asb_lint.sh" || fail "lint does not catch Cyrillic in other languages"
for t in test_dsp_outputs_off_runtime.sh test_audio_prop_tweaks_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS: fix155 contract"
) || exit 1
# ---- fix156 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix156: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
grep -q 'fsm->state >= ASB_STATE_LIGHT_IDLE && fsm->state <= ASB_STATE_SUSTAINED &&' "$G" || fail "parity still limited to light idle and moderate"
grep -q 'g_cpu_policy_ids\[2\] < 0 && m->misc.screen_on && !fsm->thermal_cap &&$' "$G" || fail "parity gate changed beyond the trim"
grep -q 'trim <= 0' "$G" && fail "a thermal budget trim still turns parity off"
grep -q 'main_parity_cooling=%d' "$G" || fail "state does not say the raise is held while cooling"
grep -q 'main_parity_cool_lifts' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report cooling raises"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
grep -q 'warm (surface 40 C and above), %d samples:' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "the capture report has no warm split"
grep -q '"warm_below_pct"' "$ROOT/tools/asb_capture_compare.py" || fail "the comparison does not read the warm split"
grep -q '"warm_below_pct"' "$ROOT/docs/field_baseline/fix150.json" || fail "the fix150 baseline has no warm figures"
for t in test_main_capacity_parity_runtime.sh test_capture_compare_warm_runtime.sh test_logkit_cluster_wakelock_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
echo "PASS: fix156 contract"
) || exit 1
# ---- fix158 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix158: $*"; exit 1; }
Z="$ROOT/runtime/asb_doze_apply.sh"
grep -q '^_doze_night_window() {$' "$Z" || fail "the night window is not one shared function"
grep -q '^_doze_off_restore() {$' "$Z" || fail "the day path still withdraws the ticked apps' exemptions"
grep -q '^asb_doze_keep_grants() {$' "$Z" || fail "no grant routine of its own"
grep -q 'echo "window=$_in_night"' "$Z" || fail "list does not say whether the sleep window is open"
grep -q 'asb_doze_restore_whitelist' "$Z" || fail "trim off no longer restores everything"
H="$ROOT/webroot/index.html"
grep -q 'id="dozeKeepLegend"' "$H" || fail "the picker does not explain its labels"
grep -q "doze_tag_back" "$H" || fail "a ticked trimmed app does not say it comes back"
for t in test_doze_night_keep_runtime.sh test_webui_doze_keep_tags_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
echo "PASS: fix158 contract"
) || exit 1
# ---- fix159 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix159: $*"; exit 1; }
S="$ROOT/service.sh"; H="$ROOT/webroot/index.html"; A="$ROOT/runtime/asb_audio_activity.sh"
[ -f "$A" ] || fail "no audio activity reader"
grep -q '. "$MODDIR/runtime/asb_audio_activity.sh"' "$S" || fail "the route watcher does not load the activity reader"
grep -q 'if \[ "$_so" -lt 12 \]; then _wake=1; _iv=5; continue; fi' "$S" || fail "screen on is not noticed inside the screen-off nap"
grep -q '\[ "$(getprop persist.asb.dsp.route 2>/dev/null)" = "$_now" \] && continue' "$S" || fail "an overwritten route is never republished"
grep -q 'route lag: music is on' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show a lagging DSP route"
grep -q 'SEC "11. YOUR SETTINGS vs WHAT IS LIVE' "$ROOT/tools/asb_diag.sh" || fail "asbdiag has no settings-vs-live summary"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
grep -q 'governor.boot.conf' "$ROOT/post-fs-data.sh" || fail "the config this boot used is not kept"
[ "$(grep -c "addEventListener('popstate'" "$H")" = 1 ] || fail "back is handled twice"
grep -q '^const NAV_OVERLAYS = \[' "$H" || fail "no in-page back navigation"
grep -q 'id="bnDrainStrip"' "$H" || fail "Smart card has no screen-on/off drain"
grep -q 'html\[data-asb-theme="light"\] .live-cell-value { color:var(--text) !important; }' "$H" || fail "Monitor values are green in the light theme"
grep -q '## status bar redraw settings' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "captures do not record the status-bar redraw settings"
for t in test_dsp_route_wake_runtime.sh test_asbdiag_settings_summary_runtime.sh test_webui_back_nav_runtime.sh test_logkit_sysui_redraw_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
echo "PASS: fix159 contract"
) || exit 1
# ---- fix160 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix160: $*"; exit 1; }
H="$ROOT/webroot/index.html"; G="$ROOT/src/asb_governor.c"
grep -q 'asb_core_set_width' "$ROOT/src/DSP_AIDL/asb_dsp_core.h" || fail "no stereo width stage in the DSP core"
grep -q "{ key:'dsp_width', type:'range'" "$H" || fail "no Stereo Width card"
grep -q '^dsp_width=0$' "$ROOT/config/governor.conf.shipped" || fail "dsp_width not shipped off"
grep -q '^dsp_width|advanced|' "$ROOT/config/key_ownership.tsv" || fail "dsp_width not registered"
grep -q '_dspp width "$_wdx"' "$ROOT/runtime/asb_audio_apply.sh" || fail "width not published"
grep -q "{ key:'media_vol_steps', type:'range', def:'stock', stock:'stock', stockAt:15, min:15, max:100, step:5" "$H" || fail "media volume steps is not a slider"
grep -q 'if \[ "$_mv_st" -ge 16 \] && \[ "$_mv_st" -le 100 \]' "$ROOT/post-fs-data.sh" || fail "slider values are not applied"
grep -q 'asb_trend_body_cool' "$G" || fail "trend trims still fire on a cool body"
grep -q 'ASB_CEIL_OVER_OWN' "$G" || fail "ASB's own lifts still read as vendor raises"
for l in ar de es fr hy id it pt ru tr uk zh; do grep -q '^T_A_WIDTH=' "$ROOT/runtime/i18n/action_$l.sh" || fail "action_$l lacks T_A_WIDTH"; done
for t in test_dsp_stereo_width_runtime.sh test_smart_trend_cool_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
echo "PASS: fix160 contract"
) || exit 1
# ---- fix161 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix161: $*"; exit 1; }
H="$ROOT/webroot/index.html"
[ -f "$ROOT/runtime/asb_drain_meter.sh" ] || fail "no profile-independent drain meter"
grep -q 'runtime/asb_drain_meter.sh" run' "$ROOT/service.sh" || fail "the meter is not started"
[ -f "$ROOT/tools/asb_tree_check.sh" ] || fail "no tree check"
[ -s "$ROOT/tools/asb_tree.sha256" ] || fail "no delivered-tree manifest"
grep -q 'data-i18n="lv_slot_heat"' "$H" || fail "the usual-peak tile is still a bare temperature"
grep -q 'class="cfg-lang-pop cfg-reboot-pop"' "$H" || fail "compact restart menu is missing"
grep -q 'id="cfgRebootWrap"' "$H" && fail "the old separate restart row is back"
grep -q '^	    asb_sec_line audio "      + ${ASB_I_HP_LIMIT' "$ROOT/common/install.sh" || fail "the headphone limiter is still a warning"
grep -q 'берегите слух' "$ROOT/common/russiantext.sh" && fail "the hearing warning text is still there"
for t in test_drain_meter_runtime.sh test_tree_check_runtime.sh test_webui_monitor_compact_runtime.sh; do asb_has_test "$t" || fail "$t missing"; done
echo "PASS: fix161 contract"
) || exit 1
# ---- fix162 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix162: $*"; exit 1; }
H="$ROOT/webroot/index.html"
grep -q 'top: -8px' "$H" && fail "a chip is still pinned to the card border"
grep -q '🤖 Bucket' "$H" && fail "the Smart card still has untranslated labels"
grep -q "batteryStatus !== 'discharging' &&" "$H" || fail "Stock can still read an explicit Discharging as charging"
asb_has_test test_webui_monitor_card_head_runtime.sh || fail "test_webui_monitor_card_head_runtime.sh missing"
echo "PASS: fix162 contract"
) || exit 1
# ---- fix163 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix163: $*"; exit 1; }
H="$ROOT/webroot/index.html"
grep -q 'id="liveTopSecLabel"' "$H" || fail "the Monitor has no section title over its card"
grep -q 'class="smart-banner-head"' "$H" && fail "the card still carries a title row"
grep -q '<span id="liveEtaOn">' "$H" || fail "time to empty is not under the drain figure"
grep -q 'id="bnBasis"' "$H" || fail "the Smart card does not say what it leans on"
grep -q "function lvEtaPaint()" "$H" || fail "no single owner for the time to empty"
asb_has_test test_webui_monitor_card_head_runtime.sh || fail "test_webui_monitor_card_head_runtime.sh missing"
echo "PASS: fix163 contract"
) || exit 1
# ---- fix164 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix164: $*"; exit 1; }
[ "$(find "$ROOT/tests" -type f -name 'asb_*.sh' | wc -l)" -eq 6 ] || fail "the host tests are not the six suites"
asb_has_test test_suite_runner_runtime.sh || fail "suite runner test missing"
grep -q 'extra: ' "$ROOT/tools/asb_tree_check.sh" || fail "the tree check does not name leftover files"
echo "PASS: fix164 contract"
) || exit 1
# ---- fix165 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix165: $*"; exit 1; }
H="$ROOT/webroot/index.html"
grep -q '^#define ASB_CFG_MAX_KEYS 1024$' "$ROOT/src/asb_config.h" || fail "the config reader still stops at 192 keys"
asb_has_test test_config_shipped_load_runtime.sh || fail "no host test loads the shipped governor.conf"
grep -q "governor accepted governor.conf" "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not check that the governor took the config"
grep -q 'T_CFG_REFUSED' "$ROOT/action.sh" || fail "the action screen does not say when the config was refused"
grep -q 'Charging|Full) return 0 ;;' "$ROOT/runtime/asb_drain_meter.sh" || fail "the drain meter still reads an Unknown status as charging"
grep -q 'T_CPR_FLOOR' "$ROOT/action.sh" || fail "the action screen still prints the prime wish instead of the written ceiling"
grep -q '^\.page:not(\.live-page) > \.header { margin-bottom: 22px; }$' "$H" || fail "Home's section title sits lower than Monitor's and Settings'"
grep -q '^\.live-page \.live-top-sec, \.config-page \.header + \.sec { margin-bottom: 12px !important; }$' "$H" || fail "title-to-content gap differs between pages"
[ "$(grep -c '^\.live-page \.sec {' "$H")" = 2 ] || fail "a duplicate Monitor section rule is back"
echo "PASS: fix165 contract"
) || exit 1
# ---- fix166 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix166: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
grep -q '^static int asb_therm_keepalive_due(time_t now, time_t last_read, int cooldown) {$' "$G" || fail "deep idle can still go hours without a temperature"
asb_has_test test_thermal_keepalive_runtime.sh || fail "thermal keepalive test missing"
grep -q '^static void asb_night_wake_confirm(void) {$' "$G" || fail "the night window still learns single screen-offs"
asb_has_test test_night_window_chain_runtime.sh || fail "night window chain test missing"
grep -q 'asb_unlock_gate_die(metrics.therm.cpu_max_c,' "$G" || fail "the unlock lift still judges warm on the wake burst alone"
grep -q 'temperature reading   : ' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show how old the temperature is"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is stale"
echo "PASS: fix166 contract"
) || exit 1
# ---- fix167 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix167: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"
asb_has_test test_session_lifecycle_runtime.sh || fail "session lifecycle test missing"
grep -q '^static void persistent_stats_screen_off(const asb_fsm_t \*fsm) { persistent_stats_save_ex(fsm, 0); }$' "$G" || fail "screen-off still runs the full stats save"
[ "$(grep -c 'persistent_stats_screen_off(&fsm);' "$G")" = 2 ] || fail "both screen-off paths must keep only the context"
[ "$(grep -c 'lk_night_chain ' "$ROOT/tools/logkit/asb_log_full_day.sh")" -ge 2 ] || fail "the night row and the night verdict must both chain the phases"
echo "PASS: fix167 contract"
) || exit 1
# ---- fix168 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix168: $*"; exit 1; }
H="$ROOT/webroot/index.html"
grep -Fq "const notTemp = /trip|bcl|lvl|limit|ibat|vbat|socd/i;" "$H" || fail "Stock can read a 95 C trip point as the CPU temperature"
asb_has_test test_webui_stock_monitor_runtime.sh || fail "Stock monitor test missing"
asb_has_test test_webui_live_info_runtime.sh || fail "live tile explanation test missing"
asb_has_test test_webui_fill_pages_runtime.sh || fail "page fill test missing"
asb_has_test test_profile_net_reassert_runtime.sh || fail "network re-assert test missing"
asb_has_test test_webui_device_font_runtime.sh || fail "device font test missing"
grep -q 'runtime/asb_net_apply.sh' "$ROOT/runtime/asb_stock_policy.sh" || fail "Stock leaves the user's queue discipline at the restored baseline"
echo "PASS: fix168 contract"
) || exit 1
# ---- fix169 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix169: $*"; exit 1; }
asb_has_test test_comfort_burst_hold_runtime.sh || fail "comfort burst hold test missing"
asb_has_test test_asbdiag_stock_governor_runtime.sh || fail "asbdiag governor lookup test missing"
asb_has_test test_action_stock_header_runtime.sh || fail "action Stock header test missing"
asb_has_test test_eta_slot_meter_runtime.sh || fail "slot-to-meter forecast test missing"
asb_has_test test_webui_option_labels_runtime.sh || fail "option label test missing"
grep -q "awk -F= 'tolower(\$1) ~ /network_speed" "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "status-bar settings are matched on their values again"
grep -q "pgrep -f '/bin/asb\$'" "$ROOT/tools/asb_verify_device.sh" || fail "verify_device looks for a process name the governor does not have"
echo "PASS: fix169 contract"
) || exit 1
# ---- fix177 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix177: $*"; exit 1; }
for t in test_stock_switch_fast_runtime.sh test_wakelock_netpath_fgs_runtime.sh test_wakelock_fitness_status_runtime.sh \
         test_logkit_stock_battery_row_runtime.sh test_webui_live_info_runtime.sh test_webui_stock_monitor_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
[ -f "$ROOT/runtime/asb_rom_telemetry.sh" ] || fail "no builtin-read ROM snapshot for the Stock Monitor"
grep -q '^asb_stock_enter_fast() {' "$ROOT/runtime/asb_stock_policy.sh" || fail "Stock still restores every setting inside the WebUI call"
grep -q '^run_stock_finish() {' "$ROOT/apply_profile.sh" || fail "no background settings pass for Stock"
grep -q 'fitness-status' "$ROOT/runtime/asb_wakelock_watch.sh" || fail "the watcher does not answer the fitness badge"
grep -q 'function lviFill(t) {' "$ROOT/webroot/index.html" || fail "sheet texts still carry their own value lists"
grep -q 'asb_tree_check' "$ROOT/.github/workflows/build-test.yml" && fail "CI still annotates the tree differences"
echo "PASS: fix177 contract"
) || exit 1
# ---- fix178 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix178: $*"; exit 1; }
for t in test_drain_meter_runtime.sh test_asbdiag_wake_paths_runtime.sh test_bt_lifecycle_recorder_contract.sh \
         test_native_crash_names_runtime.sh test_asbdiag_report_host_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
grep -q 'DM_GLANCE_S=' "$ROOT/runtime/asb_drain_meter.sh" || fail "a glance at the clock ends the screen-off window again"
grep -q '\[ "\$dm_prev_scr" = 0 \] || _aa_prev=""' "$ROOT/runtime/asb_drain_meter.sh" || fail "the audio probe carries the screen-on activity into screen-off"
grep -q '^lk_bt_history_drops() {' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "the Bluetooth service history is not read back"
grep -q '<name>' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "AVRCP device names are not redacted"
grep -q 'BluetoothRemoteDevices:V' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "the ACL disconnect reason tag is not recorded"
grep -q '^lk_wifi_link() {' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "the network trace has no Wi-Fi link reader"
grep -q 'cmd wifi status' "$ROOT/tools/asb_diag.sh" || fail "asbdiag reads the Wi-Fi link from the first SSID in the dump again"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix178 contract"
) || exit 1
# ---- fix179 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix179: $*"; exit 1; }
for t in test_current_corroboration_runtime.sh test_logkit_screenoff_sleep_runtime.sh test_debug_support_contract.sh; do
  asb_has_test "$t" || fail "$t missing"
done
grep -q '^static float asb_current_corroboration_bar(float mod_thr, float quiet_floor) {' "$ROOT/src/asb_fsm.h" || fail "the current shortcut to MODERATE ignores the phone's idle load"
grep -q "grep 'AudioMix')" "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "AudioMix attribution credits every held lock again"
grep -q 'if(r>=600){' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "seconds of screen-off time are read as a night again"
echo "PASS: fix179 contract"
) || exit 1
# ---- fix180 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix180: $*"; exit 1; }
for t in test_logkit_energy_model_runtime.sh test_logkit_multicast_by_app_runtime.sh test_asbdiag_write_ratio_runtime.sh \
         test_asbdiag_wake_paths_runtime.sh test_logkit_capture_quality_contract.sh; do
  asb_has_test "$t" || fail "$t missing"
done
grep -q '^lk_energy_model_write() {' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "the capture does not record the CPU energy model"
grep -q 'Wi-Fi multicast by app' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "multicast holders are not named in the capture"
grep -q 'P "    writes per transition: $_wpt (8+ with little vendor contention' "$ROOT/tools/asb_diag.sh" && fail "asbdiag calls a high write ratio chattering again"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix180 contract"
) || exit 1
# ---- fix181 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix181: $*"; exit 1; }
for t in test_sustained_repeat_runtime.sh test_logkit_audiomix_summary_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
grep -q '^static void fsm_sustained_edges(asb_fsm_t \*fsm, time_t now) {' "$ROOT/src/asb_fsm.h" || fail "SUSTAINED edges are not recorded after the transitions"
grep -q 'case ASB_STATE_GAMING:     pct = 100; break;' "$ROOT/src/asb_fsm.h" || fail "GAMING keeps the last Smart prime cap on a 3/4-cluster part"
grep -q 'case ASB_STATE_DEEP_IDLE:' "$ROOT/src/asb_fsm.h" || fail "the screen-off prime is unmanaged again"
grep -q 'An unmanaged slot (0) is given back' "$ROOT/src/asb_writer.h" || fail "the writer keeps an old cap on an unmanaged slot"
grep -q 'sustained_repeat=%d' "$ROOT/src/asb_governor.c" || fail "sustained_repeat is not published"
echo "PASS: fix181 contract"
) || exit 1
# ---- fix182 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix182: $*"; exit 1; }
for t in test_shell_cap_owner_runtime.sh test_shell_caps_publish_runtime.sh test_logkit_shell_cap_reference_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
grep -q '^asb_shell_caps_publish() {' "$ROOT/service.sh" || fail "service.sh does not record the manual-profile caps"
grep -q '^static inline const char \*cap_source_classify_shell(' "$ROOT/src/asb_governor.c" || fail "no classification against the shell's own ceiling"
grep -q 'shell_mode ? "shell" : "governor"' "$ROOT/src/asb_governor.c" || fail "the ceiling watch does not say whose cap it compared with"
grep -q '_lc_foreign="$_lc_vendor"' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "the ownership verdict counts the shell as foreign"
grep -q 'cap profile/effective' "$ROOT/tools/asb_diag.sh" || fail "asbdiag compares manual caps with the governor rail"
grep -q 'cap_writer' "$ROOT/docs/log_schemas.md" || fail "cap_writer undocumented"
awk '/int manual_cap_skip = /{on=1} on && /msm_perf_release\(\);/{rel=NR} on && /goto skip_cpu_caps;/{print (rel ? "ok" : "no"); exit}' "$ROOT/src/asb_writer.h" | grep -x ok >/dev/null || fail "a manual profile keeps ASB's msm_performance registration after HEAVY/SUSTAINED"
grep -q 'if (state != ASB_STATE_HEAVY && state != ASB_STATE_GAMING && state != ASB_STATE_SUSTAINED)' "$ROOT/src/asb_writer.h" || fail "the msm release does not wait for the anti-clamp states to end"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix182 contract"
) || exit 1
# ---- fix183 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix183: $*"; exit 1; }
for t in test_shell_cap_owner_runtime.sh test_shell_caps_publish_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
grep -q '^asb_shell_caps_precompute() {' "$ROOT/service.sh" || fail "the manual rungs are not precomputed"
grep -q '^asb_manual_cap_pct() {' "$ROOT/service.sh" || fail "the per-device percentages are not shared by the precompute"
grep -q 'asb_shell_caps_precompute "$_dev"' "$ROOT/service.sh" || fail "apply_screen_aware_caps does not refresh the records"
grep -q '^static int writer_manual_handback(int profile_idx, asb_state_t state) {' "$ROOT/src/asb_writer.h" || fail "no hand-back of governor-written manual ceilings"
grep -q 'static int s_writer_prof_seen = -1;' "$ROOT/src/asb_writer.h" || fail "a switch into a manual profile does not put its ceilings in"
grep -q 'g_fsm_cooldown_active = _cool_active;' "$ROOT/src/asb_fsm.h" || fail "the cooldown is not visible to the writer"
grep -q 'battery|balanced) asb_feature_enabled CPU && apply_screen_aware_caps ;;' "$ROOT/runtime/asb_reconcile.sh" || fail "the fallback reconcile loop ignores a switch into a manual profile"
grep -q '/dev/.asb/shell_cpu_caps.battery' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail "the capture does not carry the precomputed records"
grep -q 'manual-profile cap records' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not list the records"
grep -q 'shell_cpu_caps.battery' "$ROOT/docs/log_schemas.md" || fail "the records are undocumented"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix183 contract"
) || exit 1
# ---- fix184 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix184: $*"; exit 1; }
asb_has_test test_smart_records_runtime.sh || fail "test_smart_records_runtime.sh missing"
[ -f "$ROOT/src/asb_record.h" ] || fail "asb_record.h missing"
grep -q '#define ASB_REC_CC_PATH     "/sys/class/power_supply/battery/charge_counter"' "$ROOT/src/asb_record.h" || fail "the records do not measure with the charge counter"
grep -q 'asb_rec_save() == 0) asb_log("smart records flushed on shutdown");' "$ROOT/src/asb_governor.c" || fail "records not flushed on shutdown"
grep -q '_ri.idle_state = (fsm.state == ASB_STATE_DEEP_IDLE && _rq_quiet &&' "$ROOT/src/asb_governor.c" || fail "screen-off quiet flag has no hysteresis / ignores the detente"
grep -q 'smart_records.bin' "$ROOT/runtime/asb_smart_reset.sh" || fail "the Smart reset keeps the records"
grep -q '^lk_emit_smart_records() {' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "no SMART RECORDS section in the full-day report"
grep -q 'Smart records        :' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show the records"
grep -q 'smart_records.txt' "$ROOT/docs/log_schemas.md" || fail "records undocumented"
for k in smart_records smart_records_explore smart_microwake; do
  grep -q "^$k=1$" "$ROOT/config/governor.conf" || fail "$k not shipped on"
  grep -q "^$k|internal|" "$ROOT/config/key_ownership.tsv" || fail "$k not registered"
  grep -q "\"$k\"" "$ROOT/src/asb_config.h" || fail "$k not parsed"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix184 contract"
) || exit 1
# ---- fix185 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix185: $*"; exit 1; }
asb_has_test test_smart_records_runtime.sh || fail "test_smart_records_runtime.sh missing"
asb_has_test test_smart_smoothness_runtime.sh || fail "test_smart_smoothness_runtime.sh missing"
grep -q '#define ASB_SMART_VER         7' "$ROOT/src/asb_smart_defs.h" || fail "Smart engine is not V7"
grep -q 'if (st->version >= ASB_SMART_VER_KEEP) {' "$ROOT/src/asb_smart.h" || fail "a V4 store would lose what it learned"
grep -q '#define ASB_REC_VERSION     2' "$ROOT/src/asb_record.h" || fail "records store version"
grep -q 'static void asb_rec_pair(asb_rec_ctx_t \*c, int slot, const asb_rec_last_t \*me) {' "$ROOT/src/asb_record.h" || fail "no side-by-side pairing"
grep -q 'double mw = ma \* v;' "$ROOT/src/asb_record.h" || fail "records not measured as power"
grep -q 'if (climate) { asb_rec_reject(REJ_CLIMATE); return; }' "$ROOT/src/asb_record.h" || fail "no climate rejection"
grep -q 'in->unplug_age_s < ASB_REC_SETTLE_S' "$ROOT/src/asb_record.h" || fail "no settle time after the charger"
grep -q 's->drain_pctph_x10 >= 0 && !s->climate);' "$ROOT/src/asb_smart.h" || fail "the bucket learner still takes drain the climate explains"
grep -q 'sin.climate = _cl ? 1 : 0;' "$ROOT/src/asb_governor.c" || fail "the session climate flag is never set"
grep -q 'if (g_asb_cfg.smart_cold_guard && !charging && battery_pct >= 0 && battery_pct < 40 &&' "$ROOT/src/asb_governor.c" || fail "no cold guard"
[ -f "$ROOT/runtime/asb_gfx_probe.sh" ] || fail "no frame-statistics probe"
grep -q 'dumpsys graphicsstats' "$ROOT/runtime/asb_gfx_probe.sh" || fail "the probe does not read graphicsstats"
grep -v '^[[:space:]]*#' "$ROOT/runtime/asb_gfx_probe.sh" | grep 'gfxinfo' >/dev/null && fail "the probe must not call into the app (gfxinfo)"
grep -q 'snprintf(disp, sizeof(disp), "app %016llx", (unsigned long long)h);' "$ROOT/src/asb_governor.c" || fail "the smoothness log names apps in plaintext in release builds"
for k in smart_smooth smart_cold_guard; do
  grep -q "^$k=1$" "$ROOT/config/governor.conf" || fail "$k not shipped on"
  grep -q "^$k=1$" "$ROOT/config/governor.conf.shipped" || fail "$k not in the shipped config"
  grep -q "^$k|internal|" "$ROOT/config/key_ownership.tsv" || fail "$k not registered"
  grep -q "\"$k\"" "$ROOT/src/asb_config.h" || fail "$k not parsed"
done
grep -q "smart_cold'" "$ROOT/webroot/index.html" || fail "the WebUI does not show the cold guard"
grep -q '"smart_cold":' "$ROOT/webroot/i18n/ru.json" || fail "cold guard untranslated"
grep -q 'smoothness           :' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show the smoothness check"
grep -q "grep '^smooth|'" "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "the full-day report does not show the smoothness check"
grep -q 'asb_gfx_probe.sh' "$ROOT/docs/log_schemas.md" || fail "probe undocumented"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix185 contract"
) || exit 1
# ---- fix186 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix186: $*"; exit 1; }
G="$ROOT/src/asb_governor.c"; W="$ROOT/src/asb_writer.h"; A="$ROOT/action.sh"
asb_has_test test_msm_final_ceiling_runtime.sh || fail "test_msm_final_ceiling_runtime.sh missing"
asb_has_test test_webui_smart_basis_runtime.sh || fail "test_webui_smart_basis_runtime.sh missing"
grep -q 'msm_perf_write_caps(msm_c0, msm_c1, msm_c2);' "$W" || fail "msm_performance still gets the raw ceiling"
grep -q 'g_drain_rs_drop_x100 = g_drain_rs_drop_x100 \* 3 / 4 + g_smart_drain_drop_x100;' "$G" || fail "recent drain is not a ratio of sums"
grep -q 'if (sin.drain_pctph_x10 > 0) {' "$G" && ! grep -q 'g_smart_drain_rate_ewma_x10 = (int)r;' "$G" && fail "recent drain still averages only sessions with a step"
grep -q 'if (screen_on && _app_prev_on == 0) g_smart_rt.app_cache_last_refresh = 0;' "$G" || fail "the app in front is not re-read on wake"
awk '/^static void asb_smooth_probe_tick/,/^}/' "$G" | grep 'g_smooth_probe_ts = 0;' >/dev/null && fail "the smoothness probe still runs out of turn"
grep -q '"headroom_real_pct=%d\\n"' "$G" || fail "headroom_real_pct not in the state"
grep -q '_g_head="$(_st headroom_real_pct)"' "$A" || fail "action shows a different headroom than the Monitor"
grep -q '\[ "$_l_dwin" -lt 600 \]' "$A" || fail "action prints an unproven drain-now figure"
grep -q '#define ASB_REC_T2              6.25' "$ROOT/src/asb_record.h" || fail "records verdict threshold"
grep -q 'rec_ctx=%s' "$G" || fail "records situation not published"
grep -q 'const _b = lvBasisPaint(kv, fb, dp, we, conf, night, veto);' "$ROOT/webroot/index.html" || fail "Basis tile"
for l in ar de es fr hy id it pt ru tr uk zh; do
  grep -q '^T_HEADROOM=".*thermal\|^T_HEADROOM="тепловой' "$ROOT/runtime/i18n/action_$l.sh" && fail "$l: headroom still called thermal"
done
grep -q 'asb_msm' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "the capture blames the vendor for ASB's msm registration"
grep -q 'asb_msm' "$ROOT/docs/log_schemas.md" || fail "asb_msm undocumented"
echo "PASS: fix186 contract"
) || exit 1
# ---- fix187 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix187: $*"; exit 1; }
H="$ROOT/webroot/index.html"; L="$ROOT/runtime/asb_lsposed.sh"
asb_has_test test_lsposed_verbose_runtime.sh || fail "test_lsposed_verbose_runtime.sh missing"
asb_has_test test_webui_home_offdrain_runtime.sh || fail "test_webui_home_offdrain_runtime.sh missing"
asb_has_test test_webui_navbar_profiles.sh || fail "test_webui_navbar_profiles.sh missing"
asb_has_test test_webui_lsposed_badge_runtime.sh || fail "test_webui_lsposed_badge_runtime.sh missing"
[ -f "$ROOT/src/asb_lspd.h" ] && [ -f "$L" ] || fail "LSPosed switch missing"
grep -q '#include "asb_lspd.h"' "$ROOT/src/asb_governor.c" || fail "the binary does not carry the LSPosed helper"
grep -q 'dlopen(libs\[i\], RTLD_NOW)' "$ROOT/src/asb_lspd.h" || fail "libsqlite is not opened at run time"
grep -q '^lsposed_verbose=keep$' "$ROOT/config/governor.conf" || fail "the switch must ship as keep"
grep -q '^lsposed_verbose|advanced|' "$ROOT/config/key_ownership.tsv" || fail "lsposed_verbose not registered"
grep -qE 'asb_lsposed\.sh"?[[:space:]]+(apply|restore|open)\b' "$ROOT/service.sh" "$ROOT/post-fs-data.sh" 2>/dev/null && fail "the LSPosed switch must never run at boot"
grep -q 'asb_lsposed' "$ROOT/post-fs-data.sh" 2>/dev/null && fail "the LSPosed sweep must not run in post-fs-data"
grep -q 'asb_lsposed.sh" restore' "$ROOT/uninstall.sh" || fail "uninstall leaves LSPosed changed"
grep -q 'asb_lsposed.sh' "$ROOT/docs/log_schemas.md" || fail "asb_lsposed.sh status undocumented"
grep -q '0f. LSPOSED LOGGING' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report LSPosed"
grep -q 'const on = lvOnFigure(prof), off = homeOffFigure(prof);' "$H" || fail "home card does not use the shared battery rules"
grep -q '"nav_home": "Профили"' "$ROOT/webroot/i18n/ru.json" || fail "the first tab is not Profiles"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix187 contract"
) || exit 1
# ---- fix188 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix188: $*"; exit 1; }
asb_has_test test_asbdiag_msm_owner_runtime.sh || fail "test_asbdiag_msm_owner_runtime.sh missing"
asb_has_test test_boot_override_noop_runtime.sh || fail "test_boot_override_noop_runtime.sh missing"
grep -q '"msm_asb_hold=%d' "$ROOT/src/asb_governor.c" || fail "msm_performance ownership not published"
grep -q 'msm_asb_hold' "$ROOT/docs/log_schemas.md" || fail "msm_asb_hold undocumented"
grep -q 'if \[ "$_tm_cur" != "$_tm_ovr" \]' "$ROOT/service.sh" || fail "the boot pass rewrites an unchanged override flag"
grep -q '\[ "$(cat "$PREV" 2>/dev/null)" = off \] && rm -f "$PREV"' "$ROOT/runtime/asb_lsposed.sh" || fail "an already-off LSPosed log is still recorded as ASB's change"
grep -q 'shared browser code apps load for web pages, not a hook' "$ROOT/tools/asb_diag.sh" || fail "WebView crashes still blamed on a hook module"
grep -q 'smoothed: not formed yet' "$ROOT/tools/asb_diag.sh" || fail "a peak not formed yet reads as 0 C"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix188 contract"
) || exit 1
# ---- fix189 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix189: $*"; exit 1; }
for t in test_offdrain_by_profile_runtime.sh test_webui_monitor_manual_tiles_runtime.sh \
         test_asbdiag_lsposed_modlog_runtime.sh test_webui_home_offdrain_runtime.sh \
         test_shell_cap_owner_runtime.sh test_shell_caps_publish_runtime.sh test_drain_meter_runtime.sh; do
  asb_has_test "$t" || fail "$t missing"
done
grep -q 'g_shell_live.khz\[pol\] > 0)' "$ROOT/src/asb_writer.h" || fail "an empty shell record still hides the precomputed rung"
grep -q 'elif \[ -w "$_smax" \] && \[ "$(cat "$_smax" 2>/dev/null)" -le "$_want" \] 2>/dev/null; then _wok=1' "$ROOT/service.sh" || fail "a request held lower by a clamp is not recorded"
grep -q '"offdrain_by_profile="' "$ROOT/src/asb_governor.c" || fail "no per-profile screen-off figure"
grep -q 'function lvOffFigure(profile)' "$ROOT/webroot/index.html" || fail "no shared screen-off rule"
grep -q "if (_lvGovOff.x > 0) return" "$ROOT/webroot/index.html" && fail "a card borrows the phone-wide figure"
grep -q 'drain_meter.rej' "$ROOT/runtime/asb_drain_meter.sh" || fail "meter rejections not kept"
grep -q 'drain_meter.rej' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show meter rejections"
grep -q 'true > "$_f" 2>/dev/null && _freed=' "$ROOT/runtime/asb_lsposed.sh" || fail "LSPosed's current verbose logs are deleted, not emptied"
grep -q 'echo "modules_kib=' "$ROOT/runtime/asb_lsposed.sh" || fail "the modules log is not reported apart"
grep -q 'offdrain_by_profile' "$ROOT/docs/log_schemas.md" || fail "offdrain_by_profile undocumented"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix189 contract"
) || exit 1
# ---- fix190 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix190: $*"; exit 1; }
asb_has_test test_webui_monitor_binding_tiles_contract.sh || fail "test_webui_monitor_binding_tiles_contract.sh missing"
grep -q "if (kv.charging === '1') {" "$ROOT/webroot/index.html" || fail "the Basis tile says 'own slot' on the charger"
python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d['lv_sessions_short']=='сес.'" "$ROOT/webroot/i18n/ru.json" || fail "session abbreviation"
echo "PASS: fix190 contract"
) || exit 1
# ---- fix191 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix191: $*"; exit 1; }
asb_has_test test_reassert_manual_ceiling_runtime.sh || fail "test_reassert_manual_ceiling_runtime.sh missing"
grep -q '^static int writer_reassert_target(int slot, int rail, asb_state_t state) {' "$ROOT/src/asb_writer.h" || fail "no reassert target"
grep -q 'ASB applies NO cap in performance' "$ROOT/tools/asb_diag.sh" && fail "asbdiag still says Performance has no ASB cap"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix191 contract"
) || exit 1
# ---- fix192 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix192: $*"; exit 1; }
asb_has_test test_webui_header_capsules.sh || fail "test_webui_header_capsules.sh missing"
grep -q -- '--cap-wash: linear-gradient(135deg, rgba(0,240,180,0.04), rgba(0,212,255,0.025));' "$ROOT/webroot/index.html" || fail "no shared capsule material"
[ "$(grep -c 'class="hdr-cap hdr-info"' "$ROOT/webroot/index.html")" -eq 6 ] || fail "not every page has the chip/version capsule"
grep -q '^function asbHeaderFit(force) {' "$ROOT/webroot/index.html" || fail "the island is never fitted"
echo "PASS: fix192 contract"
) || exit 1
# ---- fix196 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix196: $*"; exit 1; }
# The LTPO diagnostic read as corruption on two field devices.
grep -q 'min=%s original: %s' "$ROOT/runtime/asb_ltpo_apply.sh" || fail "ltpo range diagnostic still glues the recorded originals onto an empty min"
grep -q "printf 'max_mode=%s peak=%s min=%s recorded=%s" "$ROOT/runtime/asb_ltpo_apply.sh" && fail "the old glued recorded= format is back"
# The action sheet shows the same idle figure as the profile's card.
asb_has_test test_action_idle_per_profile_runtime.sh || fail "action idle per-profile test missing"
grep -q 'awk -F: -v p="$PROFILE"' "$ROOT/action.sh" || fail "action.sh does not pick the active profile's idle figure"
# The prime-ceiling label named the rail's ask "requested" - the writer's request is the
# floor-lifted value; all 12 locales carry the corrected wording with its %s intact.
for _l in "$ROOT"/runtime/i18n/action_*.sh; do
  grep -q '^T_CPR_FLOOR=' "$_l" || fail "${_l##*/} lacks T_CPR_FLOOR"
  [ "$(sed -n 's/^T_CPR_FLOOR=//p' "$_l" | grep -c '%s')" -eq 1 ] || fail "${_l##*/} T_CPR_FLOOR lost its %s"
  [ "$(sed -n 's/^T_CPR_TAIL=//p' "$_l" | grep -o '%s' | wc -l)" -eq 1 ] || fail "${_l##*/} lacks T_CPR_TAIL with one %s"
done
grep -q '^T_CPR_TAIL=' "$ROOT/action.sh" || fail "action.sh has no English lift-tail line"
grep -Fq '[ $(( _cprq * 2 )) -gt "$_cpr_hw" ]' "$ROOT/action.sh" || fail "a lifted ceiling is still called the responsiveness floor"
grep -q 'T_CPR_FLOOR="эффективный минимум' "$ROOT/runtime/i18n/action_ru.sh" && fail "the misleading ru wording is back"
# OP12's uag/qcom-cpufreq-hw boosts the minimum on touches exactly like walt - a NOTE, not a WARN.
grep -q '\*scmi\*|\*walt\*|\*uag\*|\*qcom-cpufreq-hw\*)' "$ROOT/tools/asb_diag.sh" || fail "asbdiag still warns on a uag platform floor boost"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS: fix196 contract"
) || exit 1
# ---- fix199 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix199: $*"; exit 1; }
# The build must not depend on CHANGELOG.md. The owner keeps the changelog by hand in his
# own repo; a stale or missing one must never fail a build. It did: the fix198 contract
# pinned "the changelog names fix198" and the CI run of a tree whose changelog lagged the
# code failed on exactly that, and lint warned "no section heading" on the same tree. Both
# are gone; nothing in the gates may read the changelog again. (The tree-check fixture's
# made-up temp file of the same name is a fixture, not a gate.)
_clpat='CHANGE''LOG'
grep -q "$_clpat" "$ROOT/tools/asb_lint.sh" && fail "lint still reads the changelog"
for _s in asb_smart asb_features asb_ui; do
  grep -q "$_clpat" "$ROOT/tests/$_s.sh" && fail "tests/$_s.sh still reads the changelog"
done
_clreal='$ROOT/CHANGE''LOG.md'
grep -qF "$_clreal" "$ROOT/tests/asb_system.sh" && fail "this suite still reads the real changelog"
grep -q "$_clpat" "$ROOT/tools/asb_full_regression.sh" && fail "the regression still reads the changelog"
# The changelog stays in the delivered tree and in the tree manifest - it is the owner's
# release notes, just never a build gate.
grep -q '  CHANGELOG.md$' "$ROOT/tools/asb_tree.sha256" || fail "the changelog fell out of the tree manifest"
echo "PASS: fix199 contract"
) || exit 1
# ---- fix210 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
T="$ROOT/tests/asb_smart.sh"
fail() { echo "FAIL fix210: $*"; exit 1; }
# Owner's report: FSM said GAMING on Balanced while he was scrolling a feed (GPU 57 %,
# load 7.1), the Monitor's thermal trend kept showing "...", the Monitor's drain tiles
# looked at odds with the log report's, and the wake section said "holders not recorded"
# while the capture plainly knew what woke the phone.
# 1) GAMING on the manual profiles: the foreground-package classification ran only inside
#    asb_smart_tick, so on Battery/Balanced/Performance the hint stayed 0 and the FSM
#    gate's "no package information" fallback (app_hint == 0 counts as agreement) fired
#    permanently - any busy GPU plus a busy CPU read as a game. asb_fg_classify_tick now
#    mirrors Smart's classification on the manual profiles (same detector, same media and
#    camera guards, same heat inference, same wake-edge re-read, plus a no-signal load
#    heuristic that never invents GAMING) and runs before BOTH app_hint publishes.
grep -q '^static void asb_fg_classify_tick' "$G" || fail "no manual-profile classification"
[ "$(grep -c 'asb_fg_classify_tick(&metrics, &fsm);' "$G")" -eq 2 ] || fail "must run before both app_hint publishes (startup and the main loop)"
grep -q 'if (g_smart_rt.enabled && g_smart_store_loaded) return;' "$G" || fail "Smart must keep owning the classification"
grep -q 't_fg_classify_manual_gaming_runtime' "$T" || fail "the manual-profile classification runtime test is gone"
# 2) Thermal trend: the verdict needs three samples over a 30 s span, and a recreated
#    WebView threw them away - on a real phone that is every visit. The samples and the
#    last verdict now persist in localStorage and survive a page reload (fresh to 115 s,
#    so the oldest restored sample still counts at the next 10 s read).
grep -qF "asb_stock_trend" "$H" || fail "the thermal trend lost its persistence"
# fix214: the reset-on-Stock must KEEP the trend, not drop it - the samples come from the
# ROM's own thermal zones and are profile-agnostic. Dropping them on every switch to Stock
# (and a profile switch is exactly when the Monitor gets opened) is what made the tile sit
# at "..." for half a minute after nearly every visit.
! grep -qF "localStorage.removeItem('asb_stock_trend')" "$H" || fail "the monitor reset drops the persisted trend again (fix214 keeps it)"
grep -qF 'x.t <= 115000' "$H" || fail "restored samples outlive the verdict span"
grep -qF 'd.l.t <= 600000' "$H" || fail "the last verdict is not restored beyond the sample window (fix214)"
# 3) Wake section: flat held-time counters hid the causes the capture already knew. The
#    digest now surfaces them - the top partial-wakelock holders by occurrence (wlt), the
#    top alarm/wakeup sources (wla), and the idle radio traffic (sradio) - and the sheet
#    renders them and names the loudest one in the awake tip instead of shrugging.
grep -qF 'printf "wlt\ttag=%s\tn=%d\n"' "$D" || fail "the digest lost the holder line"
grep -qF 'printf "wla\ttag=%s\tn=%d\n"' "$D" || fail "the digest lost the alarm line"
grep -qF 'printf "sradio\tmib=%.1f\n"' "$D" || fail "the digest lost the idle-radio line"
grep -qF "tag === 'wlt'" "$H" || fail "the report parser dropped the holder line"
grep -qF "tag === 'wla'" "$H" || fail "the report parser dropped the alarm line"
grep -qF 'lr_wlt_head' "$H" || fail "the holder rows are not rendered"
grep -qF 'lr_wla_head' "$H" || fail "the alarm rows are not rendered"
grep -qF 'lr_sradio' "$H" || fail "the idle-radio row is not rendered"
grep -qF 'lr_tip_awake_alarm' "$H" || fail "the awake tip never names the alarm"
grep -qF 'lr_tip_awake_hold' "$H" || fail "the awake tip never names the holder"
# 4) The drain tiles vs the report: not a bug - four different windows (the tiles count
#    only calm stretches of an hour or more, the report covers the whole capture), and the
#    sheet now says so right under the screen rows so the two pages stop looking at odds.
grep -qF 'lr_scr_note' "$H" || fail "the screen-rows reconciliation note is gone"
for _l in "$ROOT"/webroot/i18n/*.json; do
  for _k in lr_wlt_head lr_wla_head lr_times lr_sradio lr_tip_awake_alarm lr_tip_awake_hold lr_scr_note; do
    grep -q "\"$_k\"" "$_l" || fail "${_l##*/} lacks $_k"
  done
done
echo "PASS: fix210 contract"
) || exit 1
# ---- fix211 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
H="$ROOT/webroot/index.html"
U="$ROOT/tests/asb_ui.sh"
fail() { echo "FAIL fix211: $*"; exit 1; }
# Owner's suspicion, confirmed on three captures: "the Battery profile influences Smart".
# It did. Two leaks, both closed.
# 1) Session banking ran under a stale Smart flag. apply_profile.sh clears
#    smart_mode_enabled on a manual switch, but a live socket switch never re-read the
#    flag, and the banking gate checked the flag only - so a Battery/Balanced session
#    after a Smart session was banked into the Smart buckets the per-app records already
#    refused (they gate on fsm.profile_idx == PROFILE_SMART). The banking gate now checks
#    the profile too, and the profile-change handler re-syncs the in-memory flag.
grep -qF 'fsm->profile_idx == PROFILE_SMART' "$G" || fail "Smart session banking is not gated on the Smart profile"
grep -qF '_sf != g_smart_rt.enabled' "$G" || fail "a live profile switch never re-syncs the smart_mode_enabled flag"
# 2) The drain carry/reset lived INSIDE the banked block; gating the block on the profile
#    would have leaked the accumulators into the next Smart session. The unconditional
#    fallback after the block keeps every non-Smart session's drain accounting local.
grep -qF 'fix211: the drain carry and reset inside the block above' "$G" || fail "the non-Smart drain carry/reset fallback is gone"
# 3) The asbcost tip read ms/h against an absolute 2500 - on a busy day (3627 ms/h at
#    3.0 ms per wake, the normal per-wake price on every capture we have) it told the
#    owner to mail the developer. The tip now judges the per-wake price: cheap at or
#    under 8 ms a wake, high only above that, with the absolute figure kept for a
#    capture that has no wake count.
grep -qF "if (ms > 10000 || (ms > 2500 && (per === null || per > 8))) return 'problem';" "$H" || fail "the asbcost rule does not judge the per-wake price"
grep -qF 'const _cst = logReportAsbCostState(cost, _norm);' "$H" || fail "the asbcost tip does not use the per-wake rule"
grep -qF 'a busy day at 3 ms a tick reads cheap' "$U" || fail "the per-wake cost tip is not exercised"
# 4) Noise gates from the same captures: a 5.2 %/h screen-off figure off 11 minutes and
#    an AOD verdict off 1 of 4 checks read red. The screen-off warn now needs 30+
#    minutes of off data, the AOD verdict needs 20+ checks before it can go red.
grep -qF '(+scr.off_min || 0) >= 30' "$H" || fail "the screen-off drain warns on sub-30-minute data"
grep -qF '(+aod.of || 0) >= 20' "$H" || fail "the AOD verdict can go red on a handful of checks"
echo "PASS: fix211 contract"
) || exit 1
# ---- fix212 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
W="$ROOT/src/asb_writer.h"
T="$ROOT/tests/asb_smart.sh"
fail() { echo "FAIL fix212: $*"; exit 1; }
# Owner's report: "подлагивания при открытии и сворачивании приложений и при разблокировке" on
# the Battery profile. The field evidence was already in the captures: an OP15 Battery day
# (17155) janked 32 % of SystemUI frames against 3.5-4.4 % on the Smart captures (18069,
# 30827). Root cause: the fix150 unlock lift was Smart-only, so on Battery/Balanced a wake or
# an app switch ran on the shell's static screen-on caps (OP15: 50/38 %) with WALT boost off.
# The lift now runs on every capped profile (Performance is never capped and skips), a
# foreground-app switch arms the same short window (once per 5 s, never extending a running
# lift), and the writer lets the borrowed ceilings through while it runs - marking the paths
# held (fix183) and handing the shell's values back when the window ends. The profiles' static
# values are UNTOUCHED: Battery stays Battery, the lift is a short ceiling-only burst.
grep -qF 'static int asb_unlock_lift_profile_ok(int profile_idx)' "$G" || fail "no profile gate"
grep -qF 'return profile_idx != PROFILE_PERFORMANCE;' "$G" || fail "the gate is not 'everyone but Performance'"
grep -qF '#define ASB_LAUNCH_LIFT_GAP_MS 5000L' "$G" || fail "no launch rate limit"
# fix220 merged the app switch with the tap and lock press; buildfix13 deliberately splits
# routine touches into a 20-second arm while preserving the independent app/lock fast path.
grep -qF 'g_unlock_arm_why = lock_kick ? "lock key" : "app switch";' "$G" || fail "no app-switch arm"
grep -qF 'g_unlock_arm_why = "touch";' "$G" || fail "no routine-touch arm"
grep -qF '#define ASB_TOUCH_LIFT_GAP_MS 30000L' "$G" || fail "no independent routine-touch rate limit"
grep -qF 'g_unlock_arm_why = "screen on";' "$G" || fail "the wake arm lost its reason"
grep -qF 'static long g_launch_prev_hash = 0;' "$G" || fail "no foreground-hash baseline in the tick"
grep -qF 'uint64_t _fh = g_smart_rt.app_hash;' "$G" || fail "the launch kick does not read the foreground hash"
grep -qF '!g_fsm_cooldown_active && !g_unlock_lift_now;' "$G" || fail "the shell-ownership rule does not yield during the lift"
grep -qF 'const int manual_lift     = manual_profile && (g_unlock_lift_now || g_writer_class_lift > 0) &&' "$W" || fail "the writer still clamps the borrowed ceilings"
grep -qF 'int manual_cap_skip = manual_profile && !manual_override && !manual_lift && !manual_replay;' "$W" || fail "manual_cap_skip does not yield to the lift"
# The pinned fix183 line must survive verbatim next to the new flag.
grep -qF 'const int manual_override = manual_profile && (thermal_cap || g_fsm_cooldown_active);' "$W" || fail "the thermal/cooldown override line changed"
grep -qF 't_unlock_lift_runtime' "$T" || fail "the runtime test is not registered"
grep -qF 'Battery did not lift' "$T" || fail "Battery/Balanced lifts are not exercised"
grep -qF 'an app switch did not lift' "$T" || fail "the launch lift is not exercised"
grep -qF 'a switch during a running lift re-armed' "$T" || fail "the no-extend rule is not exercised"
grep -qF 'lift: the governor owns the ceilings' "$T" || fail "the ownership exclusion is not exercised"
echo "PASS: fix212 contract"
) || exit 1
# ---- fix213 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MP="$ROOT/module.prop"
UJ="$ROOT/update.json"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
DG="$ROOT/tools/asb_diag.sh"
fail() { echo "FAIL fix213: $*" >&2; exit 1; }
# Audit K1/K2 (fix215): the exact update.json<->module.prop identity check lives in the
# RELEASE pipeline now (.github/workflows/build-release.yml, step "Validate OTA manifest"),
# where it gates PUBLISHING. It must never gate BUILDING: this block ran in the always-run
# host suite, so any checkout whose metadata had not been bumped yet - a fork, a debug run,
# the owner's own repo between releases - failed CI on a metadata file, which is exactly
# "module.prop/update.json must not influence the build". What stays pinned here is only
# structural: (1) update.json exists and stays out of both flashable zips, (2) the release
# workflow still carries the manifest gate, so it cannot silently disappear.
[ -f "$UJ" ] || fail 'update.json missing at repo root'
grep -qF -- "--exclude 'update.json'" "$ROOT/.github/workflows/build-test.yml" || fail "the test build stopped excluding update.json"
grep -qF -- "--exclude 'update.json'" "$ROOT/.github/workflows/build-release.yml" || fail "the release build stopped excluding update.json"
# The manifest can only name an asset that already exists, so the owner edits it after the
# release is published. A gate before packaging failed the V65 release run on a manifest that
# still (correctly) described V64. The release workflow now reports, after building and
# attaching, what update.json should say - as a notice or a warning, never as a failure.
RW="$ROOT/.github/workflows/build-release.yml"
grep -qF 'Validate OTA manifest (update.json)' "$RW" && fail "the update.json gate before packaging is back"
grep -qF '\"versionCode\": ${BASE_CODE}' "$RW" || fail "the manifest check must compare versionCode against module.prop"
grep -qF '/releases/download/${MAJ}/' "$RW" || fail "the manifest check must look at the zipUrl release dir"
_ota_at="$(grep -n -- '- name: OTA manifest check (update.json, advisory)$' "$RW" | cut -d: -f1)"
_pkg_at="$(grep -n -- '- name: Package RELEASE zip$' "$RW" | cut -d: -f1)"
_att_at="$(grep -n -- '- name: Attach to GitHub release$' "$RW" | cut -d: -f1)"
[ -n "$_ota_at" ] && [ -n "$_pkg_at" ] && [ -n "$_att_at" ] && [ "$_ota_at" -gt "$_pkg_at" ] && [ "$_ota_at" -gt "$_att_at" ] \
  || fail "the manifest check must run after the zip is built and attached ($_ota_at/$_pkg_at/$_att_at)"
_OT="$(mktemp -d)"
sed -n '/^      - name: OTA manifest check (update.json, advisory)$/,/^      - name: Build summary$/p' "$RW" | sed '1,2d;$d' | sed 's/^          //' > "$_OT/ota.sh"
grep -q 'exit 1' "$_OT/ota.sh" && fail "the manifest check can still fail the release run"
mkdir -p "$_OT/r"
printf 'id=AutoSystemBoost\nversion=V65\nversionCode=650\n' > "$_OT/r/module.prop"
printf '{\n  "version": "V64",\n  "versionCode": 640,\n  "zipUrl": "https://github.com/o/r/releases/download/64/ASB-V64.zip"\n}\n' > "$_OT/r/update.json"
_ota_out="$(cd "$_OT/r" && GITHUB_REPOSITORY=o/r ZIP_REL=ASB-V65.zip GITHUB_STEP_SUMMARY="$_OT/sum" bash -e "$_OT/ota.sh" 2>&1)" \
  || { rm -rf "$_OT"; fail "a manifest that still names the previous release failed the run: $_ota_out"; }
printf '%s\n' "$_ota_out" | grep '^::warning::update.json does not describe this build yet.*versionCode 650 and zipUrl https://github.com/o/r/releases/download/65/ASB-V65.zip' >/dev/null \
  || { rm -rf "$_OT"; fail "the warning does not say what to set: $_ota_out"; }
grep -q 'GITHUB_STEP_SUMMARY' "$_OT/ota.sh" && { rm -rf "$_OT"; fail "the advisory still writes a separate OTA summary block"; }
[ ! -e "$_OT/sum" ] || { rm -rf "$_OT"; fail "the advisory still duplicates update.json in the job summary"; }
printf '{\n  "version": "V65",\n  "versionCode": 650,\n  "zipUrl": "https://github.com/o/r/releases/download/65/ASB-V65.zip"\n}\n' > "$_OT/r/update.json"
_ota_out="$(cd "$_OT/r" && GITHUB_REPOSITORY=o/r ZIP_REL=ASB-V65.zip bash -e "$_OT/ota.sh" 2>&1)" || { rm -rf "$_OT"; fail "a matching manifest failed: $_ota_out"; }
printf '%s\n' "$_ota_out" | grep '^::notice::update.json already describes V65 / 650 / release 65$' >/dev/null || { rm -rf "$_OT"; fail "matching manifest: $_ota_out"; }
rm -f "$_OT/r/update.json"
(cd "$_OT/r" && bash -e "$_OT/ota.sh" >/dev/null 2>&1) || { rm -rf "$_OT"; fail "a missing manifest failed the run"; }
rm -rf "$_OT"
# Audit K3: a profile's GPU intent is GPU_MAX_PCT alone. thermal_pwrlevel belongs to the
# vendor thermal engine - the governor reads it back as a vendor cap, so the profile's
# static level (battery 7, balanced/performance 2) looked like one and double-capped the
# GPU. Profile changes and boot must preserve the live vendor cap.
for _p in "$ROOT"/profiles/*.sh; do
  grep -q 'GPU_THERMAL_PWRLEVEL' "$_p" && fail "profile still pins thermal_pwrlevel: $_p"
done
if grep -E 'gpu_tpl_released|writef_retry .*thermal_pwrlevel' "$ROOT/runtime/profile_core.sh" "$ROOT/service.sh"; then
  fail "ASB must leave the vendor GPU thermal cap untouched"
fi
grep -qF 'vendor thermal cap, read-only for us' "$ROOT/src/asb_writer.h" || fail "the writer lost the vendor-cap reading of the node"
# Audit K4: asbdiag probes the meter itself, not only the recorder's summary - a phone
# without a usable charge_counter used to stay silently blind (Smart V5 learns nothing).
grep -qF '/sys/class/power_supply/battery/charge_counter' "$DG" || fail "asbdiag does not probe the charge counter directly"
grep -qF 'smart meter' "$DG" || fail "asbdiag lost the smart meter line"
cmp -s "$DG" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
# Audit K8: the LSPosed answer names the serialization layout it parsed, so a future
# schema change shows up instead of failing silently.
grep -qF 'ASB_LSPD_FORMAT' "$ROOT/src/asb_lspd.h" || fail "the LSPosed answer does not name the schema"
grep -qF 'format=' "$ROOT/runtime/asb_lsposed.sh" || fail "the LSPosed status does not pass the schema through"
# Audit 8.1/8.2/8.3/8.8: the log report grew the device context, the capture history the
# trend reads from, the heat durations and the night habits. The runtime coverage (a
# fixture capture through the real digest, the parser and the tips in node, all 13
# locales) lives in t_webui_log_report_runtime - pin that it is registered and pins the
# new sections.
grep -qF "printf 'meta2" "$D" || fail "the digest emits no device context"
grep -qF 'printf "heat' "$D" || fail "the digest emits no heat detail"
grep -qF "printf 'mwake" "$D" || fail "the digest emits no night habits"
grep -qF 'report_history.tsv' "$D" || fail "the digest keeps no capture history"
grep -qF 'sustained_temp_mode' "$D" || fail "the advice snapshot lost the thermal switch"
grep -qF 'meta2' "$ROOT/tests/asb_ui.sh" || fail "the runtime test does not pin the device context"
grep -qF 'lr_tip_heat_warm' "$ROOT/tests/asb_ui.sh" || fail "the runtime test does not pin the heat advice"
grep -qF 'report_history.tsv' "$ROOT/tests/asb_ui.sh" || fail "the runtime test does not exercise the history"
grep -qF 'lr_sec_trend' "$ROOT/tests/asb_ui.sh" || fail "the runtime test does not pin the trend locale keys"
grep -qF 't_webui_log_report_runtime' "$ROOT/tests/asb_ui.sh" || fail "the report runtime test is not registered"
echo "PASS: fix213 contract"
) || exit 1
# ---- fix214 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="$ROOT/src/asb_fsm.h"
H="$ROOT/webroot/index.html"
TEL="$ROOT/runtime/asb_rom_telemetry.sh"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
fail() { echo "FAIL fix214: $*" >&2; exit 1; }
# Field report (fix212 build, OP15-class device): the FSM sat at HEAVY with two light apps
# open. Three causes, all pinned here.
# 1) bat_suppress_gaming landed on HEAVY INSTANTLY - one tick with the GPU past the gaming
#    gate (an app launch, a scroll fling) held HEAVY's looser rails for a whole ~48 s tick.
#    The suppression must keep Battery out of GAMING but reach HEAVY through the same
#    two-tick, CPU-backed gate as every other GPU-led escalation.
! grep -qE '^[[:space:]]+if \(g_asb_cfg\.bat_suppress_gaming && fsm_profile_is_battery\)$' "$F" || fail "bat_suppress_gaming is an instant HEAVY again"
grep -qF 'int suppress_gaming = (g_asb_cfg.bat_suppress_gaming && fsm_profile_is_battery);' "$F" || fail "the suppression flag is gone"
grep -qF 'if (!suppress_gaming &&' "$F" || fail "a suppressed game can still reach GAMING"
# 2) The "CPU participates" bars were fixed per-core constants (0.15/0.25 -> load1 1.2/2.0
#    on eight cores) calibrated on a phone idling near zero. OP15-class devices idle at
#    load1 6-9, so the bars were always true and every GPU flicker qualified. The gate is
#    the device's own learned quiet floor with the burst margin; the constants are the
#    pre-learning fallback.
grep -qF 'static int asb_cpu_participates(const asb_metrics_t *m, float per_core_fallback)' "$F" || fail "the floor-relative participation gate is gone"
[ "$(grep -c 'asb_cpu_participates(m,' "$F")" -ge 3 ] || fail "not every GPU-led gate uses the participation check"
grep -qF 'qf * (1.0f + (float)ASB_UI_BURST_MARGIN_PCT / 100.0f)' "$F" || fail "the participation gate does not use the quiet floor"
# 3) The Monitor answered the confusion with a share that made it worse: the load average
#    counts tasks waiting on storage, so "9.4 . 118%" showed an overload that was not
#    there. The tile now shows the real CPU-busy share between two /proc/stat readings;
#    the loadavg share moved to the tooltip.
grep -qF 'cpustat=' "$TEL" || fail "the ROM telemetry does not publish /proc/stat"
grep -qF '_stockCpuStatPrev' "$H" || fail "the WebUI does not derive the busy share"
grep -qF 'stock_load_busy' "$H" || fail "the busy share has no caption"
grep -qF "String(kv.cpustat || '')" "$H" || fail "the busy share does not read the telemetry line"
# The thermal trend survives a profile switch to Stock (ROM data, profile-agnostic) and
# the last verdict is restored for ten minutes, so the tile stops sitting at "..." after
# every Monitor visit.
! grep -qF "localStorage.removeItem('asb_stock_trend')" "$H" || fail "the Stock switch wipes the trend again"
grep -qF '_stockCpuStatPrev = null;' "$H" || fail "the busy-share state is declared nowhere"
# A running capture's elapsed time comes from the ledger and the clock, not from the
# interim report rewritten every fifteen minutes - the status line disagreed with the
# live sections below it by up to a quarter of an hour.
grep -qF '_el_live=' "$D" || fail "the digest lost the live elapsed time"
grep -qF 'recording · {min} min of {h} h' "$H" || fail "the report status line is gone"
echo "PASS: fix214 contract"
) || exit 1
# ---- fix216 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
TEL="$ROOT/runtime/asb_rom_telemetry.sh"
fail() { echo "FAIL fix216: $*" >&2; exit 1; }
# The CI debug build failed on a FLAKE, not on code: the device-font discovery filtered
# FULL PATHS with the family/exclusion tokens, and mktemp named the test's fixture dir
# "tmp.5wIeilzKrt" - the "kr" in the random suffix matched the Korean-face exclusion and
# emptied the whole list. On device the same shape silently drops a user font living in a
# directory named "kr"/"mono"/.... The patterns are anchored to the file name now; the
# runtime reproduction (a dir carrying the tokens) lives in tests/asb_ui.sh.
grep -qF 'grep -iE \"/[^/]*(syssans|oplussans|oneplussans|opsans)[^/]*$\"' "$H" || fail "the family match is not anchored to the file name"
grep -qF 'grep -viE \"/[^/]*(mono|cond|hans|hant|jp|kr|arab|thai|hebr|deva|beng|mya)[^/]*$\"' "$H" || fail "the CJK/variant exclusion is not anchored to the file name"
grep -qF 'grep -viE \"/[^/]*(emoji|mono|symbol)[^/]*$\"' "$H" || fail "the /data branch exclusion is not anchored to the file name"
grep -qF 'grep -iE \"syssans|' "$H" && fail "the unanchored family match is back"
grep -qF 'kr-mono-hans-cond-arab' "$ROOT/tests/asb_ui.sh" || fail "the token-dir reproduction is gone from the runtime test"
# Same class of noise in the telemetry script: `read ... < file 2>/dev/null` lets the shell
# report the missing input file on the ORIGINAL stderr (redirections apply left to right),
# which is where the CI log's "cannot open .../cpu/online" lines came from. The stderr
# redirect comes first now; the reads still answer empty on a missing file.
grep -qF 'read -r _on 2>/dev/null < "$SYS/devices/system/cpu/online"' "$TEL" || fail "the cpu/online read reports a missing file again"
grep -qF 'read -r _up _x 2>/dev/null < "$PROC/uptime"' "$TEL" || fail "the uptime read lost its redirect order"
grep -qF 'read -r _md 2>/dev/null < "$CACHE"' "$TEL" || fail "the settings-cache read lost its redirect order"
# ...and the settings-wrapper contract answers with awk's exit code, not a grep|grep pipe
# whose upstream dies with "write error: Broken pipe" three times per CI run.
grep -qF 'END { exit(1-f) }' "$ROOT/tests/asb_system.sh" || fail "the settings-wrapper scan is a SIGPIPE pipe again"
echo "PASS: fix216 contract"
) || exit 1
# ---- fix217 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
fail() { echo "FAIL fix217: $*" >&2; exit 1; }
# Cosmetic: enabled tweak cards wear the hub-tile look. The row carries its cat-*
# class (single render site, cfgRenderRow), the category hue map feeds the icon AND
# the row, and the enabled card takes the tile's category gradient, border tint and
# glow - in both themes. The classless teal .cfg-row.is-on rules stay as the fallback
# for rows without a category.
grep -qF "row.className = 'cfg-row ' + cfgCatClass(it.key) + (isOn ? ' is-on' : '') + (zyLocked ? ' zy-master-off' : '');" "$H" || fail "tweak rows lost their category class"
grep -qF ':is(.cfg-icon,.cfg-row).cat-audio' "$H" || fail "the hue map no longer feeds tweak rows"
grep -qF '.cfg-row.is-on[class*="cat-"] {' "$H" || fail "enabled cards lost the category rule"
grep -qF 'color-mix(in srgb, var(--cat, var(--accent)) 17%, transparent) 0%' "$H" || fail "enabled cards lost the hub-tile gradient"
grep -qF '0 4px 16px -8px color-mix(in srgb, var(--cat, var(--accent)) 55%, transparent)' "$H" || fail "enabled cards lost the category glow"
grep -qF 'html[data-asb-theme="light"] .cfg-row.is-on[class*="cat-"] {' "$H" || fail "the light enabled-card rule is gone"
grep -qF 'html[data-asb-theme="light"] .cfg-row.cat-audio   { --cat:#981836; }' "$H" || fail "light rows lost the deepened hues"
grep -qF 'color-mix(in srgb, var(--cat) 13%, #ffffff) 0%' "$H" || fail "light enabled cards lost the hub-tile tint"
echo "PASS: fix217 contract"
) || exit 1
# ---- fix218 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
fail() { echo "FAIL fix218: $*" >&2; exit 1; }
# A field capture's report named "Recording gap" the hottest phase of the day: a
# sub-two-minute screen-off pause happened to hold the peak reading and the heat block
# attributed the peak to it. The peak now goes to the hottest NAMED phase (gap minutes
# still count in the durations), the Hottest-phase row shows that phase's own peak
# temperature, and the phase table can no longer wrap the %/h unit onto its own line.
grep -qF 'if ($1 != "gap" && c > mcn) { mcn = c; mp = $1 }' "$D" || fail "a gap can be named the hottest phase again"
grep -qF 'peak_c=%d' "$D" || fail "the heat line lost the named phase's peak"
grep -qF "((+heat.peak_c || 0) > 0 ? ' · ' + String(+heat.peak_c) + '°' : '')" "$H" || fail "the hottest-phase row lost its peak temperature"
grep -qF ".replace(/\//g, '/\u2060');" "$H" || fail "the phase drain cell can orphan its unit again"
echo "PASS: fix218 contract"
) || exit 1
# ---- fix219 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
T="$ROOT/tests/asb_ui.sh"
fail() { echo "FAIL fix219: $*" >&2; exit 1; }
# A field capture's report said "Throttling periods: 16 (asb)" - for a day where the
# trace shows 3 ASB periods, 6 vendor, 6 shell and 1 unknown. The digest had counted
# the periods correctly but kept only the LAST period's owner, so whoever clamped last
# took the blame for the whole day. The throttle line now reports the dominant owner
# (the one with the most periods; the more recent wins a tie) and carries the full
# per-owner split as by=owner:n,...; the sheet names every owner in the clamp note.
# The runtime behaviour (the majority-owner fixture, the parser) is exercised in
# tests/asb_ui.sh:t_webui_log_report_runtime; here the structural pins.
sh -n "$D" || fail "digest script has a syntax error"
grep -qF 'cnt[o]++; last[o] = t' "$D" || fail "the digest no longer counts periods per owner"
grep -qF 'printf "throttle\tclamps=%d\towner=%s\tby=%s\ton_batt=%d\n"' "$D" || fail "the throttle line lost the per-owner split"
grep -qF "const names = { asb: 'ASB', asb_governor: 'ASB', vendor: 'ROM', shell: 'profile', thermal: 'ROM thermal', unknown: '?' };" "$H" || fail "the sheet no longer names every throttle owner"
grep -qF "by.indexOf(',') > 0" "$H" || fail "the sheet ignores the per-owner split"
grep -qF 'by=asb_governor:1,thermal:1' "$T" || fail "the runtime fixture lost the per-owner split"
grep -qF 'clamps=3	owner=vendor	by=vendor:2,asb:1' "$T" || fail "the majority-owner fixture is gone"
echo "PASS: fix219 contract"
) || exit 1
# ---- fix220 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
T="$ROOT/tests/asb_ui.sh"
S="$ROOT/tests/asb_smart.sh"
fail() { echo "FAIL fix220: $*" >&2; exit 1; }
# ColorOS 17 / Android 17 on the OP15: animations at app open/close and at lock/unlock
# visibly janked on Smart and Battery. The app-switch arm (fix212) is seen on the next
# metrics tick - up to 2 s after the tap, past the animation's first frames - and the
# lock press had no arm at all. Two earlier signals now arm the same 3 s ceilings-only
# lift: the first touch after a calm spell (the tap that starts the open/close) and the
# power key with the screen on (the lock press; the wake keys stay in epoll with the
# screen on, except the touch panel's gesture node). The day report grew the wake-jank
# line, per-phase and per-state jank tables and the current-sensor gauge note, and its
# red verdicts learned the duration guards (a 40-minute "night" and 6 loud minutes are
# noise, not findings). The runtime behaviour (the lift arms, the digest lines, the
# parser, the tips) is exercised in tests/asb_smart.sh:t_unlock_lift_runtime and
# tests/asb_ui.sh:t_webui_log_report_runtime; here the structural pins.
sh -n "$D" || fail "digest script has a syntax error"
grep -qF 'int lock_kick, int launch_kick,' "$G" || fail "the update does not take the lock kick"
grep -qF 'g_unlock_arm_why = lock_kick ? "lock key" : "app switch";' "$G" || fail "the arm no longer names its source"
grep -qF 'g_lock_key_kick = 1;' "$G" || fail "the power key with the screen on raises no kick"
grep -qF 'if (g_wake_key_touch[i])' "$G" || fail "wake_keys_park parks the power key with the screen on again"
grep -qF 'jwake\twakes=%s\tpct=%s\tord=%s\tframes=%s\ttop=%s\ttop_pct=%s' "$D" || fail "the digest emits no wake-jank line"
grep -qF 'jphase\tphase=%s\tintv=%s\tframes=%s\tpct=%s\tjps=%s' "$D" || fail "the digest emits no per-phase jank"
grep -qF 'jstate\tstate=%s\tintv=%s\tframes=%s\tpct=%s\tjps=%s' "$D" || fail "the digest emits no per-state jank"
grep -qF "gauge\tfactor=%s\twindows=%s\tmult=%s" "$D" || fail "the digest emits no gauge line"
grep -qF "tag === 'jphase'" "$H" || fail "the parser drops the per-phase rows"
grep -qF "tag === 'jstate'" "$H" || fail "the parser drops the per-state rows"
grep -qF "lr_tip_jank_wake" "$H" || fail "the wake-jank advice is gone"
grep -qF "lr_gauge_note" "$H" || fail "the gauge note is gone"
grep -qF "(+night.dur_min || 0) >= 120" "$H" || fail "the night verdict lost its duration guard"
grep -qF "(+audio.pctph || 0) >= 8 && (+audio.spk_min || 0) >= 30" "$H" || fail "the speaker row colours noise red again"
grep -qF "lr_nd_verdict_short" "$H" || fail "a short night still gets a red verdict"
grep -qF 'jwake\twakes=23\tpct=7.3\tord=5.1' "$T" || fail "the wake-jank fixture is gone"
grep -qF 'a 40-minute night stretch draws no night tip' "$T" || fail "the night duration-guard assertion is gone"
grep -qF 'the tap that opens an app did not lift' "$S" || fail "the touch-arm assertion is gone"
grep -qF 'the lock press did not lift' "$S" || fail "the lock-arm assertion is gone"
grep -qF 'wakes, first touches, app opens/closes, lock presses' "$ROOT/tools/asb_diag.sh" || fail "asbdiag still says wakes + first touches"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is stale"
echo "PASS: fix220 contract"
) || exit 1
# ---- fix221 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
L="$ROOT/runtime/asb_apply_ledger.sh"
D="$ROOT/tools/asb_diag.sh"
T="$ROOT/tests/asb_features.sh"
U="$ROOT/tests/asb_ui.sh"
fail() { echo "FAIL fix221: $*"; exit 1; }
# Other users' diag reports (ColorOS 16: CPH2747, CPH2769, CPH2691) listed
# network_recommendations_enabled and cloud_dns_happy_eyeballs_priority_enabled as
# "refused, not in effect ... the ROM blocks this write" - but the read-back was empty
# before and after the write: these keys simply do not exist on those ROMs. A refusal is
# a permission problem; an absent key is not, and naming it one sent people chasing a
# ghost. The ledger now files the empty-before-and-after signature as "unsupported" (its
# own class for "the key or node does not exist on this device"), remembers it in the
# same rejected list so it is still not retried, and asbdiag lists such keys apart under
# a calm "not on this ROM" line instead of the refusal list.
sh -n "$L" || fail "asb_apply_ledger.sh does not parse"
grep -qF '_ls_absent=0' "$L" || fail "no absent-key detection in the ledger"
grep -qF '[ -n "$_ls_v" ] && [ -z "$_ls_prev" ] && [ -z "$_ls_now" ]' "$L" || fail "absent-key signature changed"
grep -qF 'unsupported "key absent on this ROM"' "$L" || fail "absent key not filed as unsupported"
# The silently-ignored write (rc=0, still no key) is remembered too, or every boot and
# every reinforce pass keeps paying three `settings` calls for it.
grep -qF '# Silently ignored write to a key this ROM does not have: remember it too' "$L" || fail "rc=0 absent-key write not remembered"
[ "$(grep -c '>> "$ASB_SETTINGS_REJECTED"' "$L")" -ge 2 ] || fail "the absent key is not remembered in the rejected list on both paths"
sh -n "$D" || fail "asb_diag.sh does not parse"
grep -qF 'else if (last[k] == "unsupported" && k ~ /^settings\//) { u++; printf "U|%s|%s\n", k, req[k] }' "$D" || fail "diag does not split absent settings keys out of the refusal list"
grep -qF '· not on this ROM ' "$D" || fail "diag summary does not name the absent-key count"
grep -qF 'not on this ROM: $_uk (wanted ${_ur:-?}) - this ROM has no such setting; nothing is wrong' "$D" || fail "diag absent-key line gone"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is stale"
grep -qF 'unsupported|key absent on this ROM' "$T" || fail "the runtime absent-key assertion is gone"
grep -qF 'existing-key refusal no longer filed as not_writable' "$T" || fail "the existing-key refusal assertion is gone"
grep -qF 'not on this ROM: settings/cloud_dns_happy_eyeballs_priority_enabled (wanted off)' "$U" || fail "the diag fixture lost the absent-key line"
grep -qF 'an unsupported sysfs node leaked into the settings list' "$U" || fail "the sysfs-leak assertion is gone"
echo "PASS: fix221 contract"
) || exit 1
# ---- fix222 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
U="$ROOT/tests/asb_ui.sh"
fail() { echo "FAIL fix222: $*"; exit 1; }
# The owner's debug13 screenshots (CPH2745, ColorOS 17, a running Smart capture): the
# report called a 40-minute daytime stretch "the night" - red 1.5 %/h rows, a verdict and
# a night advice card, at 19:57, before any night had happened; the awake tip blamed
# com.android.systemui while the red AOD line (14 of 67 screen-off checks) sat a card
# away with no connection drawn; 214.7 MiB of background mobile data glowed red with no
# advice; and the profile table printed "0.0 %/h" for a profile whose counted idle
# minutes had nearly all sat on the charger. All four are report-honesty repairs; no
# governor or profile numbers moved.
grep -qF "const shortNight = (+night.dur_min || 0) < 120;" "$H" || fail "the short-stretch night detector is gone"
grep -qF "T('lr_sec_nightd_short', '🌙 Longest idle stretch in detail')" "$H" || fail "the short stretch is still titled a night"
grep -qF "T('lr_nd_spent_short', 'Spent over the stretch')" "$H" || fail "the spent row still says overnight on a short stretch"
grep -qF 'pctph > 0.8 && !shortNight' "$H" || fail "a short stretch still paints the spent row red"
grep -qF '(deep < 70 || awake > 15) && !shortNight' "$H" || fail "a short stretch still paints the awake row red"
grep -qF 'if (holder && !shortNight)' "$H" || fail "a capture-wide holder is still named the night's holder on a short stretch"
grep -qF "(+idle.awake || 0) > 15 && (+idle.dur_min || 0) >= 20" "$H" || fail "the awake verdict lost its duration floor"
grep -qF "key: 'lr_tip_awake_aod'" "$H" || fail "the AOD awake tip is gone"
grep -qF "(+_aodt.lit || 0) * 100 >= 10 * (+_aodt.of || 0)" "$H" || fail "the AOD pattern threshold changed"
grep -qF "key: 'lr_tip_sradio'" "$H" || fail "the background-traffic tip is gone"
grep -qF "(cfg.net_screen_off_lte || '0') === '0'" "$H" || fail "the traffic tip must treat a missing cfg snapshot as the shipped default"
grep -qF "p.offMin >= 20 ? { txt: String(p.offP.toFixed(1))" "$H" || fail "the profile table lost its too-few-minutes dash"
for k in lr_sec_nightd_short lr_nd_spent_short lr_tip_awake_aod lr_tip_sradio; do
  grep -qF "\"$k\"" "$ROOT/webroot/i18n/en.json" || fail "en.json lost $k"
done
grep -qF 'SystemUI + AOD names the display' "$U" || fail "the AOD tip assertion is gone"
grep -qF 'a ten-minute stretch draws no awake tip' "$U" || fail "the awake duration-floor assertion is gone"
grep -qF 'the traffic tip names its setting' "$U" || fail "the sradio tip assertion is gone"
grep -qF "const _smRan = d.profs.some(function (p) { return p.name === 'smart' && (p.onMin + p.offMin) >= 30; });" "$H" || fail "the Smart-ran check is gone - the not-a-Smart-day note fires on a mid-day switch again"
echo "PASS: fix222 contract"
) || exit 1
# ---- fix223 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
F="$ROOT/src/asb_fsm.h"
W="$ROOT/src/asb_writer.h"
S="$ROOT/tests/asb_smart.sh"
fail() { echo "FAIL fix223: $*"; exit 1; }
# Re-review of the post-fix219 screenshots and captures found a real responsiveness
# asymmetry, not a reason to move static profile caps. CPH2745 Battery touch intervals had
# 9.7% janky frames in LIGHT_IDLE versus 7.1% in MODERATE; same-device CPH2747 Battery ->
# Smart showed Telegram 8.1% versus 3.7%, TikTok 15.6% versus 6.8%. Manual Battery ceilings
# are shell-owned, so merely removing its FSM touch exclusion would not fix the scroll.
# Instead, continuous touch extends an ALREADY ARMED unlock-lift window on Battery only.
# The writer borrows ceilings above the shell caps and hands them back on expiry. Quiet
# reading, the FSM's Battery exclusions, static profile frequencies and all other profiles
# stay unchanged. No absolute frequency, new setting or Android/ColorOS API is introduced.
grep -qF 'int touch_active,' "$G" || fail "continuous touch is absent from the lift update"
# test44 (Ace 6 log, "constant small lags" gone with ASB removed): Smart and Balanced hold an
# armed lift with the finger too (levelled like Battery's after its own window); still
# already-armed-only, never Performance, ended by a thermal cap.
grep -qF 'if (touch_active && asb_unlock_touch_hold_ok(profile_idx) && g_unlock_until_ms > 0 &&' "$G" \
  || fail "the hold is not per-profile and already-armed-only"
grep -qF 'if (profile_idx == PROFILE_BATTERY) return g_bhold_allow;' "$G" || fail "Battery's per-app hold verdict is bypassed"
grep -qF '_touch_active, g_lock_key_kick, _launch_kick,' "$G" || fail "the main loop does not pass continuous touch"
grep -qF 'metrics.misc.screen_on && !metrics.misc.camera_active &&' "$G" || fail "the touch-active signal lost its screen/camera gates"
grep -qF 'time(NULL) - g_touch_last_ts <= ASB_TOUCH_RECENT_S;' "$G" || fail "the hold is not bounded by the sampled touch clock"
# fix240: the touch floor and the first-touch lift now include Battery (its LIGHT_IDLE GPU
# ceiling is the governor's own lowest step); only the CPU pin escalation keeps it out.
[ "$(grep -cF '!fsm_profile_is_battery && !m->misc.camera_active' "$F")" -eq 1 ] \
  || fail "Battery's quiet-screen FSM exclusions changed"
grep -qF 'const int manual_lift     = manual_profile && (g_unlock_lift_now || g_writer_class_lift > 0) &&' "$W" \
  || fail "the writer does not borrow the manual-profile ceilings"
grep -qF 'int manual_cap_skip = manual_profile && !manual_override && !manual_lift && !manual_replay;' "$W" \
  || fail "manual_cap_skip does not yield to the lift"
grep -qF 'writer_manual_handback' "$W" || fail "manual-profile ceiling handback is missing"
grep -q '^unlock_lift_s=3$' "$ROOT/config/governor.conf" || fail "the lift duration changed"
grep -q '^unlock_lift_pct=80$' "$ROOT/config/governor.conf" || fail "the hardware-relative lift share changed"
for pin in 'continuous Battery scrolling expired after the original 3 s' \
           'touch-active alone started a Battery lift without an arm event' \
           'touch hold restarted a thermally cancelled Battery lift' \
           'touch hold bypassed the warm-start veto' \
           'test44: a finger did not hold the Smart lift' \
           'test44: the Smart hold outlived the finger' \
           'test44: touch-active alone started a Smart lift' \
           'test44: a finger did not hold the Balanced lift' \
           'test44: Performance may hold a lift'; do
  grep -qF "$pin" "$S" || fail "missing runtime assertion: $pin"
done
echo "PASS: fix223 contract"
) || exit 1
# ---- fix209 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/src/asb_smart.h"
G="$ROOT/src/asb_governor.c"
R="$ROOT/src/asb_record.h"
T="$ROOT/tests/asb_smart.sh"
fail() { echo "FAIL fix209: $*"; exit 1; }
# Smart teaches heat against THIS device, not an OP15's numbers. The session-feedback
# thresholds (hot / very hot / clean-cool) were absolute 70/80/55 C - right for the
# reference phone, wrong everywhere the sensors run warmer or cooler. They now sit at a
# fixed offset over the device's own learned temperature median (the same median the
# warm/cool boundaries already use), clamped to a sane band, with the absolute values kept
# for any caller that has no store yet. The governor hands the median in at the one call
# site. The night-check learner got its own repair: a capture showed twenty checks banked
# with nights=0 - a night whose morning never confirmed (an irregular wake, a rejected
# sample) never received night_end, so tonight kept counting across days and the slot
# weights never faded; the first confirming morning would have folded it all into one
# "night" of twenty checks. A note that lands ten or more hours after the previous one now
# closes the pending night first (capped at four checks - an unbounded accumulation is not
# one night's habit), exactly as the confirmed path does.
grep -qF 'static int asb_smart_therm_median_x10(const asb_smart_store_t *st)' "$S" || fail "the device-median helper is gone"
grep -qF 'asb_smart_bucket_update_from_session_ex(' "$S" || fail "the median-aware session update is gone"
grep -qF 'asb_clamp_int(device_median_c + 25, 60, 80)' "$S" || fail "the hot threshold is not median-relative any more"
grep -qF 'asb_smart_bucket_update_from_session_ex(b, s, now, 0);' "$S" || fail "the no-median fallback lost the absolute thresholds"
grep -qF 'asb_smart_therm_median_x10(&g_smart_store) / 10' "$G" || fail "the governor does not hand the device median to the learner"
grep -qF '#define ASB_MW_FOLD_GAP_S   (10L * 3600)' "$R" || fail "the unconfirmed-night gap is gone"
grep -qF '#define ASB_MW_FOLD_MAX     4' "$R" || fail "an unbounded tonight is folded as one night again"
grep -qF 'start_wall - (long)w->last_ts >= ASB_MW_FOLD_GAP_S' "$R" || fail "the lazy night fold is gone"
grep -qF 'test_bucket_learn_relative_thresholds();' "$T" || fail "the median-relative threshold test is not registered"
grep -qF 'the unconfirmed night did not close' "$T" || fail "the lazy-fold assertions are gone"
echo "PASS: fix209 contract"
) || exit 1
# ---- fix208 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
fail() { echo "FAIL fix208: $*"; exit 1; }
# The night deserves its own sheet: a day capture holds the one stretch where the phone
# should cost almost nothing, and the report only had a two-line hero for it. The digest
# now walks the same longest deep-sleep chain the hero reports and tallies it in detail -
# weighted average current, rmnet radio traffic, peak CPU/skin temperatures - as a nightd
# line emitted only when that chain ran at least 15 minutes. The sheet renders a "Night in
# detail" section right after the drain hero: what the night cost and at what pace, the
# deep-sleep share, the awake share, the average current, the radio traffic (a modem that
# talks all night is THE classic night drain), the peak temperatures (charging on a
# wireless pad warms the phone and keeps it shallow), the loudest live holder, and AOD
# time - closed by a three-tier verdict so a good night says so plainly.
# The same capture answers "which profile is cheaper on THIS phone": when two or more
# profiles each held the screen for half an hour, a tip quotes the measured cheapest vs
# the measured priciest screen-on figure (a tester day: battery 1.6 %/h against
# performance 6.1 %/h) instead of generic advice.
sh -n "$D" || fail "digest script has a syntax error"
grep -qF 'printf "nightd\tma=%d\tradio_mib=%.1f\tcpu_t=%d\tskin_t=%d\twake_pk=%d\n"' "$D" || fail "the digest lost the night-detail line"
grep -qF 'bd >= 900' "$D" || fail "the night detail must not fire on a sub-15-minute chain"
grep -qF 'd.sections.nightd' "$H" || fail "the report parser dropped the night-detail line"
grep -qF "lr_sec_nightd" "$H" || fail "the night-detail section is not rendered"
grep -qF "lr_nd_verdict_bad" "$H" || fail "the night verdict lost its bad tier"
grep -qF "lr_tip_prof_save" "$H" || fail "the measured cheapest-profile tip is gone"
grep -qF "busy.onP >= cheap.onP * 2" "$H" || fail "the profile tip fires without a real (2x) gap"
echo "PASS: fix208 contract"
) || exit 1
# ---- fix207 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
fail() { echo "FAIL fix207: $*"; exit 1; }
# Owner's report sheet: "В простое телефон бодрствовал 30% времени - что-то мешает
# глубокому сну" right above "Блокировок сна от приложений не записано - отлично", and
# "Самый долгий простой 0.7 %/ч" against Monitor's "Экран выкл 1.3 %/ч". Two fixes.
# 1) The contradiction: batterystats had recorded nothing (flat per-uid delta), so the
#    sheet claimed excellence under a restless idle. The wake section now never prints
#    "excellent" when the awake share is high and nothing was recorded - it says the
#    counters stayed flat and points at the full report. Kernel wakelock holders on the
#    charger (the only named holders on a charging day) are listed too.
# 2) The figure mismatch: three windows, three right answers. The night hero is ONE
#    deep-sleep-heavy chain; Monitor's meter averages clean hour-plus stretches without
#    music; the digest now also emits the whole-ledger screen on/off split (the report
#    writer's own classification) and the sheet shows all three side by side, plus a
#    deep-sleep share in the night hero. More detail: a per-phase breakdown table (time,
#    signed drop, %/h) aggregated from the ledger.
sh -n "$D" || fail "digest script has a syntax error"
grep -qF 'printf "scr\ton_pctph=%.1f\toff_pctph=%.1f\ton_min=%d\toff_min=%d\tidle_pctph=%.1f\tidle_min=%d\tmusic_min=%d\n"' "$D" || fail "the digest lost the screen on/off split"
grep -qF 'printf "phase\tname=%s\tmin=%d\tdrop=%d\tpctph=%.1f\n"' "$D" || fail "the digest lost the phase rows"
grep -qF 'printf "kwk\ttag=%s\tmin=%d\n"' "$D" || fail "the digest lost the kernel charger holders"
grep -qF 'ph ~ /_scr$/ || ph == "active" || ph == "gaming" || ph == "post_wake"' "$D" || fail "the split no longer uses the report writer's classification"
grep -qF 'd.phases.push' "$H" || fail "the report parser dropped the phase table"
grep -qF 'd.kwk.push' "$H" || fail "the report parser dropped the kernel holders"
grep -qF "lr_sec_phases" "$H" || fail "the phase breakdown section is not rendered"
grep -qF "lr_drain_off" "$H" || fail "the screen-off drain row is gone"
grep -qF "lr_wake_gap" "$H" || fail "a restless idle with flat counters still prints 'excellent'"
grep -qF "lr_deep_sleep" "$H" || fail "the night hero lost its deep-sleep share"
echo "PASS: fix207 contract"
) || exit 1
# ---- fix206 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
fail() { echo "FAIL fix206: $*"; exit 1; }
# Two user reports drove this fix.
# 1) "Монитор листается, Профили не листаются" - a KernelSU-family WebView host that
#    gesture-scrolls overflowing ELEMENTS but not the document (Monitor, a live-page with
#    element scroll, worked; Home, the last document-scrolled page, did not). Home is now
#    a self-scrolling fixed overlay exactly like .live-page, centered with left/right:0 +
#    margin:auto - NOT translateX(-50%), because the prefers-reduced-motion block forces
#    transform:none on .page:not(.live-page). asbFitPages measures it through the overlay
#    path (unclamped bottom/height) and sizeCards reads the overlay's own scrollTop.
# 2) Log analysis (three full-day captures): the report hid the real wake story whenever
#    batterystats counted nothing (the owner's MountServiceIdler at 23% of samples over a
#    flat per-uid delta printed "no wakelocks - excellent"), said nothing about a day on
#    the charger (5W wireless, +62% over ~400 min), and could not compare profiles on the
#    day a tester ran them all. The digest now emits wlive (power-manager-sampled live
#    holders), prof (per-profile drain from the battery trace's profile field, only when
#    two or more profiles ran), chg (charging sessions from the ledger), ltpo and aod;
#    the sheet renders a profiles table, a charging row, an AOD row, live holders in the
#    wake section, an LTPO row, a Smart-only learning note when the capture ran under
#    another profile, and the awake tip names its top holder. The runtime behaviour is
#    exercised in tests/asb_ui.sh (t_webui_page_scroll, t_webui_fill_pages_runtime,
#    t_webui_log_report_runtime); here the structural pins.
sh -n "$D" || fail "digest script has a syntax error"
grep -qF 'printf "wlive\ttag=%s\tpct=%d\tmin=%d\tpkg=%s\tkind=%s\tn=%d\n"' "$D" || fail "the digest lost the live-holder rows"
grep -qF 'printf "prof\tname=%s\ton_min=%d\toff_min=%d\ton_pctph=%.1f\toff_pctph=%.1f\n"' "$D" || fail "the digest lost the per-profile rows"
grep -qF 'printf "chg\tmin=%d\tgain=%d\tsess=%d\n"' "$D" || fail "the digest lost the charging line"
grep -qF "printf 'ltpo\tn=%s\tmin=%s\tbasis=%s%s\n'" "$D" || fail "the digest lost the ltpo line"
grep -qF "printf 'aod\tlit=%s\tof=%s\n'" "$D" || fail "the digest lost the aod line"
grep -qF 'if (np >= 2)' "$D" || fail "a one-profile day must not emit a comparison"
grep -qF ".page:not(.live-page) {" "$H" || fail "home page rule missing"
grep -qF 'else el = document.querySelector('"'"'.page:not(.live-page)'"'"');' "$H" || fail "asbFitPages no longer measures home through the overlay path"
grep -qF 'const home = document.querySelector('"'"'.page:not(.live-page)'"'"');' "$H" || fail "sizeCards no longer reads the home overlay's scrollTop"
grep -qF 'd.wlive.push' "$H" || fail "the report parser dropped live holders"
grep -qF 'd.profs.push' "$H" || fail "the report parser dropped per-profile rows"
grep -qF "lr_sec_profiles" "$H" || fail "the profiles comparison section is not rendered"
grep -qF "lr_tip_awake_who" "$H" || fail "the awake tip does not name its holder"
grep -qF "if ((smart || smartLive) && (_smDay || smartLive)) {" "$H" || fail "Smart card lost its capture-state gate"
grep -qF "slState === 'manual'" "$H" || fail "a manual day with stored records is not explicitly labelled (fix321)"
grep -qF "lr_wlive_fmt" "$H" || fail "the live-holder row format is gone"
echo "PASS: fix206 contract"
) || exit 1
# ---- fix205 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
fail() { echo "FAIL fix205: $*"; exit 1; }
# Owner's OP15 after fix204: every page back to normal except the log report - "look at
# the header". The report is a long list BY DESIGN and scrolls; its content sections are
# not tier-styled at all, so the compaction tiers there compressed only the shared header
# (logo, title, capsules) and bought zero room. The tiers now apply only where their
# styled content lives (Profiles and Monitor): Device, the report, the Settings hub and open
# tweak categories always keep the chrome as drawn and scroll. The runtime behaviour (the
# report never compacts, a carried-over tier comes off, the hub and an open category are
# exempt) is exercised in node by t_webui_fill_pages_runtime.
grep -qF "const fittable = !document.body.classList.contains('device-active') &&" "$H" || fail "the Device page can still take a compaction tier"
grep -qF "!document.body.classList.contains('report-active') &&" "$H" || fail "the report page can still take a compaction tier"
grep -qF "!document.body.classList.contains('config-active');" "$H" || fail "the Settings hub or an open tweak category can still take a compaction tier"
grep -qF "the compact 3 x 3 Settings hub keeps its full header" "$ROOT/tests/asb_ui.sh" || fail "the runtime test lost the complete Config header exemption"
grep -qF 'if (fittable && over > need && tier < 2)' "$H" || fail "escalation is not gated on the page having tier-styled content"
grep -qF 'let reportOpen = false, reportBase = 3000;' "$ROOT/tests/asb_ui.sh" || fail "the fit test lost its report-page mock"
echo "PASS: fix205 contract"
) || exit 1
# ---- fix204 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
fail() { echo "FAIL fix204: $*"; exit 1; }
# Owner's live capture: at "0 min of 24 h" the report sheet counted four native crashes
# (latest com.oplus.screenshot - from screenshots taken BEFORE the recording); a few
# minutes later the same section read "no crashes". Cause: a capture that just started
# has neither the phase ledger nor the interim report (the first snapshot lands after
# fifteen minutes), so the crash window fell back to "the last 24h" and counted
# pre-capture tombstones - which then fell out of the window the moment the first ledger
# row landed. The window of a RUNNING capture with no ledger yet now opens at the
# capture's own launch, stamped on the WebUI lock's pid file; the ledger's leading "#"
# comment is skipped when the first data row is read. And the sheet names the time of
# the latest crash ("latest: proc, HH:MM"), so the user can place it instead of
# wondering who crashed and why. The behaviour (fixture captures, incl. the fresh one
# with a live lock) is exercised in tests/asb_ui.sh:t_webui_log_report_runtime.
sh -n "$D" || fail "digest script has a syntax error"
grep -qF '_start="$(stat -c %Y "$_LOCK/pid"' "$D" || fail "a fresh running capture still opens its crash window 24h back"
grep -qF "awk -F'\\t' '!/^#/ { print \$2; exit }' \"\$_LEDGER\"" "$D" || fail "the crash window still reads the ledger's comment header as its first row"
grep -qF 'crash\tcount=%d\tasb=%d\tlatest=%s\tltime=%s\n' "$D" || fail "the digest does not report when the latest crash happened"
grep -qF 'crash.ltime' "$H" || fail "the sheet does not show the latest crash's time"
echo "PASS: fix204 contract"
) || exit 1
# ---- fix203 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
fail() { echo "FAIL fix203: $*"; exit 1; }
# Owner's OP15 screenshots a day after fix202: Config, Monitor and Profiles sat compacted
# into the top of the screen with a void above the bar - "first paint is fine, a second
# later it looks like this". Four causes: the overflow reading counted the floating bar's
# reserved bottom padding (a perfectly fit page read a full bar's height too tall), the
# overlays were measured through scrollHeight, which never reads below the box's own
# clientHeight (every fixed page reported the bar's height of overflow even when its
# content was short), the measurement ran AFTER the cards grew into the freed space
# (every tier read "just fits", so the hysteresis trial latched it), and the cards can
# only shrink to their natural height (min-height only), so the compaction freed space
# nothing re-absorbed. The tier decision now measures the page as it asks to be: the
# fitted heights are zeroed for the measurement and restored after, the reading excludes
# the bar's reserved padding, a fixed overlay is unclamped (bottom/height auto for one
# layout), and an overflow within a fifth of the screen - at least 56 px - keeps the look
# and just scrolls (the fix201 fallback). A tier comes off only with real room (need - 8
# px of hysteresis). The runtime behaviour (escalation, the allowance, the hysteresis) is
# exercised in node by t_webui_fill_pages_runtime; here the structural pins.
grep -qF 'const need = Math.max(56, Math.round(' "$H" || fail "a small overflow must keep the look and scroll, not compact"
grep -qF "if (homeOn && fittable) prof.style.setProperty('--pbtn-h', '0px');" "$H" || fail "the tier is not decided from the page's natural height"
grep -qF "if (hubOn && fittable) hubHost.style.setProperty('--cfg-tile-h', '0px');" "$H" || fail "the Settings tiles' fitted height is not neutralized for the measurement"
grep -qF "st.bottom = 'auto'; st.height = 'auto';" "$H" || fail "a fixed overlay is still measured through its clamped scrollHeight"
grep -qF 'over2 > need - 8' "$H" || fail "a tier comes off without hysteresis"
grep -qF 'getComputedStyle(el).paddingBottom' "$H" || fail "the bar's reserved padding is still counted as overflow"
grep -qF "let homeBase = 1022, cfgBase = 1100, clientH = 1900, barTop = 1700;" "$ROOT/tests/asb_ui.sh" || fail "the fit test lost its natural-measurement mock"
echo "PASS: fix203 contract"
) || exit 1
# ---- fix202 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
fail() { echo "FAIL fix202: $*"; exit 1; }
# Owner's design intent, restated after the fix201 scroll repair: the pages were meant to
# FIT one screen at any DPI/height, with no need to scroll; the users' screens clipped and
# they asked for scrolling. The logic is reconsidered: asbFitPages (fix168) only GREW the
# cards into free space - on a short screen it hit its floors and the page scrolled. It now
# measures the visible page's overflow and compacts in two tiers (asb-fit-c1/c2 on <html>:
# top gap, logo, wordmark, capsules, cards, Monitor cells, support rail), with the card
# and tile floors stepping down (68/58/48, 104/92/80). fix203 reworked the measurement -
# it is taken from the page's natural height against the bar's fit line, with the bar's
# reserved padding excluded and a small overflow left to scroll; a tier comes off only
# when the lighter tier fits within the allowance minus a margin, so the layout cannot
# flip-flop. If even tier 2 overflows, the fix201 scroll remains as the fallback - nothing
# is clipped. The runtime behaviour (escalation, hysteresis, per-page measurement) is
# exercised in node by t_webui_fill_pages_runtime; here the structural pins.
grep -q 't_webui_fill_pages_runtime' "$ROOT/tests/asb_ui.sh" || fail "the fit runtime test is missing"
grep -qF "let homeBase = 1022, cfgBase = 1100, clientH = 1900, barTop = 1700;" "$ROOT/tests/asb_ui.sh" || fail "the fit test lost its measured-overflow mock"
for t in asb-fit-c1 asb-fit-c2; do
  grep -qF "html.$t { --page-top:" "$H" || fail "$t does not tighten the top gap"
  grep -qF "html.$t .logo-c {" "$H" || fail "$t does not shrink the logo"
  grep -qF "html.$t .live-cell {" "$H" || fail "$t does not compact the Monitor cells"
done
grep -qF "classList.toggle('asb-fit-c1', t >= 1)" "$H" || fail "tier classes are not raised from the measurement"
grep -qF 'Math.max([68, 58, 48][tier]' "$H" || fail "the profile-card floor does not step down"
grep -qF 'Math.max([100, 88, 76][tier]' "$H" || fail "the compact tile floor does not step down"
grep -qF 'else if (document.body.classList.contains('"'"'live-active'"'"')) el = _el('"'"'livePage'"'"');' "$H" || fail "the Monitor page is not the thing measured while it is open"
# The fix201 fallback must survive intact: overlays still scroll themselves.
grep -q 't_webui_page_scroll' "$ROOT/tests/asb_ui.sh" || fail "the scroll regression test is missing"
echo "PASS: fix202 contract"
) || exit 1
# ---- fix201 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL fix201: $*"; exit 1; }
# The fix192-era audit's P0 was real: common/install.sh failed bash -n. The cause sits at
# line 259's default string ("...module's WebUI..."): an apostrophe inside ${var:-...}
# inside double quotes is literal text for POSIX sh/mksh but OPENS a single quote for bash,
# so bash's parse error surfaced pages later, at line 551. mksh on device always parsed it
# right - this is a CI/maintainability landmine, not a device bug - but the installer is
# the most sensitive script we ship, and lint now gates the whole installer family under
# BOTH shells so the class cannot come back.
bash -n "$ROOT/common/install.sh" 2>/dev/null || fail "install.sh fails bash -n again"
sh -n "$ROOT/common/install.sh" 2>/dev/null || fail "install.sh fails sh -n"
for _s in customize.sh service.sh post-fs-data.sh uninstall.sh action.sh apply_profile.sh; do
  bash -n "$ROOT/$_s" 2>/dev/null || fail "$_s fails bash -n"
  sh -n "$ROOT/$_s" 2>/dev/null || fail "$_s fails sh -n"
done
grep -q 'bash -n "$_f"' "$ROOT/tools/asb_lint.sh" || fail "lint does not gate the bash parse"
grep -q 'common/install.sh' "$ROOT/tools/asb_lint.sh" || fail "lint does not check the installer"
# The scroll regression pins live in tests/asb_ui.sh:t_webui_page_scroll.
grep -q 't_webui_page_scroll' "$ROOT/tests/asb_ui.sh" || fail "the scroll regression test is missing"
# Locale key parity (a fix192-era drift: t_cfg_video existed in 12 locales but not en) is
# asserted inside t_webui_log_report_runtime's locale pass.
grep -q 'key set differs from en' "$ROOT/tests/asb_ui.sh" || fail "the locale key-parity check is missing"
echo "PASS: fix201 contract"
) || exit 1
# ---- fix200 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
fail() { echo "FAIL fix200: $*"; exit 1; }
# The log report grew from a drain summary into the full "what kind of day was it" sheet:
# saved captures are named (start time + profile), smoothness comes with the real per-app
# frame table, the display-refresh split, Smart learner progress, ASB's own cost, speaker
# playback and charge types - and advice can name the exact Settings switch. The digest
# mines the recorder's own interim report (no dumpsys), so it works on running AND saved
# captures alike, under every profile.
sh -n "$D" || fail "digest script has a syntax error"
grep -qF 'started=%s\tprofile=%s' "$D" || fail "the digest must name when a saved capture started and under which profile"
grep -q 'current_profile:' "$D" || fail "the digest must read the capture profile from env.txt"
grep -qF 'japp\tpkg=' "$D" || fail "the digest must emit per-app jank rows"
grep -qF 'hz\tmode=' "$D" || fail "the digest must emit the display refresh split"
grep -qF 'asbcost\tcpu_msh=' "$D" || fail "the digest must emit ASB's own cost"
grep -qF 'audio\tspk_min=' "$D" || fail "the digest must emit speaker playback cost"
grep -qF 'charge\ttypes=' "$D" || fail "the digest must emit charge types"
grep -qF 'smart\twatching=' "$D" || fail "the digest must emit Smart learner progress"
grep -q 'wakelock_action ltpo_video night_modem_idle' "$D" || fail "the digest must snapshot the settings the advice points at"
# No quotes may break the shell: the awk programs are single-quoted, an apostrophe inside
# them once broke the whole script (dash sh -n caught it - keep it caught).
grep -q "nobody's" "$D" && fail "apostrophe inside a single-quoted awk program"
# WebUI side.
grep -q 'd.japps' "$H" || fail "the parser must collect per-app jank rows"
grep -q 'd.hzs' "$H" || fail "the parser must collect the refresh split"
grep -q 'd.cfg' "$H" || fail "the parser must collect the settings snapshot"
grep -q 'function logReportTable(' "$H" || fail "the table builder is missing"
grep -q "lr_saved" "$H" || fail "a saved capture must be named as such"
grep -q 'tips.slice(0, 6)' "$H" || fail "advice stays readable: at most six cards"
grep -q 'td.textContent' "$H" || fail "table cells must be textContent - device data never becomes markup"
# The full behaviour (digest over a fixture capture, parser+tips in node, all 13 locales)
# lives in tests/asb_ui.sh:t_webui_log_report_runtime.
grep -q 'lr_tip_jank_bad' "$ROOT/tests/asb_ui.sh" || fail "the runtime test must cover the fix200 advice"
echo "PASS: fix200 contract"
) || exit 1
# ---- fix198 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
R="$ROOT/src/asb_record.h"
fail() { echo "FAIL fix198: $*"; exit 1; }
# The smoothness check's entry bar is 5 % of 3000+ frames (was 8 %): two full-day flagship
# captures showed 8 % above anything a healthy phone's apps reach, so no test ever ran.
grep -Fq '#define ASB_SMOOTH_TRIGGER_JANK    0.05' "$R" || fail "the test trigger is not 5 %"
grep -Fq 'The trigger was 8 % until fix198' "$R" || fail "the design comment lost the field evidence"
# A test is bounded: six windows per arm always end it, even on thin frames - the verdict
# is kept-headroom only with the full evidence, otherwise the app is left as it was.
grep -Fq 'if (!enough && !full) return 0;' "$R" || fail "the frames floor still gates the verdict"
grep -Fq 'if (enough && j1 <= j0 * (1.0 - ASB_SMOOTH_GAIN_REL)' "$R" || fail "thin frames could keep the headroom"
grep -Fq 'a full test without enough frames for a verdict: left as it was' "$R" || fail "no thin-frames verdict"
grep -Fq 'a->t_frames[0] ? (double)a->t_janky[0] / a->t_frames[0] : 0.0' "$R" || fail "a thin arm would divide by zero"
asb_has_test test_smart_smoothness_runtime.sh || fail "smoothness runtime test missing"
echo "PASS: fix198 contract"
) || exit 1
# ---- fix197 ---------------------------------------------------------------
(
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
fail() { echo "FAIL fix197: $*"; exit 1; }
# The segment control and the switch wear the navigation bar's capsule material.
sed -n '/^\.cfg-seg {$/,/^}/p' "$H" | grep 'background: var(--cap-wash), var(--tabbar-bg, #000000);' >/dev/null || fail "the segment is not the bar's capsule"
sed -n '/^\.cfg-seg {$/,/^}/p' "$H" | grep 'border: 1px solid var(--cap-edge);' >/dev/null || fail "the segment lost the teal edge"
sed -n '/^\.cfg-seg {$/,/^}/p' "$H" | grep 'box-shadow: var(--cap-shadow);' >/dev/null || fail "the segment lost the lit edge"
sed -n '/^\.cfg-seg {$/,/^}/p' "$H" | grep -E '^[[:space:]]*overflow: hidden;' >/dev/null && fail "the clip is back - it cuts the floating pill's ring"
sed -n '/^\.cfg-seg button {$/,/^}/p' "$H" | grep 'border-radius: 11px;' >/dev/null || fail "the segment buttons are not pills"
sed -n '/^\.cfg-seg button\.on {$/,/^}/p' "$H" | grep 'background: var(--pill-wash);' >/dev/null || fail "the selected option lost the tonal pill"
sed -n '/^\.cfg-switch {$/,/^}/p' "$H" | grep 'background: var(--cap-wash), var(--tabbar-bg, #000000);' >/dev/null || fail "the switch track is not the bar's capsule"
sed -n '/^\.cfg-switch {$/,/^}/p' "$H" | grep 'box-shadow: var(--cap-shadow);' >/dev/null || fail "the switch lost the lit edge"
sed -n '/^\.cfg-switch\.on {$/,/^}/p' "$H" | grep 'rgba(0,240,180,0.5)' >/dev/null || fail "the on state lost the accent wash"
grep -q 'html\[data-asb-theme="light"\] \.cfg-seg {' "$H" || fail "no light-theme segment capsule"
grep -q 'html\[data-asb-theme="light"\] \.cfg-switch {' "$H" || fail "no light-theme switch capsule"
# The log report is a page in the back-gesture history, like the others.
[ "$(grep -c '^let _rpOpen = false;' "$H")" -eq 1 ] || fail "_rpOpen declared twice or never"
[ "$(grep -n '^let _rpOpen = false;' "$H" | cut -d: -f1)" -lt "$(grep -n '^function navUiDepth()' "$H" | cut -d: -f1)" ] || fail "_rpOpen is declared after the nav code that reads it"
grep -q 'if (_rpOpen) d++;' "$H" || fail "the report page owns no history entry"
grep -q "if (_rpOpen) { uiSound('nav'); closeReportPage(); return; }" "$H" || fail "back does not close the report page"
grep -q "if (e.key === 'Escape' && _rpOpen)" "$H" || fail "Escape does not close the report page"
# The LSPosed card keeps the modules log clean: apply empties it once, the service loop
# sweeps it every ten minutes while the card says off, and the setting is still never
# written at boot.
grep -q '^_sweep_logs() {' "$ROOT/runtime/asb_lsposed.sh" || fail "no sweep helper"
grep -q '^  sweep)' "$ROOT/runtime/asb_lsposed.sh" || fail "no sweep command"
grep -q 'log/modules_\*\.log' "$ROOT/runtime/asb_lsposed.sh" || fail "the sweep does not touch the modules log"
grep -q 'status|apply|sweep|restore|open' "$ROOT/runtime/asb_lsposed.sh" || fail "usage line not updated"
grep -q 'asb_lsposed.sh" sweep' "$ROOT/service.sh" || fail "no sweep loop in service.sh"
grep -qE 'asb_lsposed\.sh"?\s+apply\b' "$ROOT/service.sh" && fail "the LSPosed setting is written at boot"
asb_has_test test_lsposed_verbose_runtime.sh || fail "lsposed runtime test missing"
# The card tells the user about the modules-log cleaning in every shipped language.
grep -q 'The modules log - what the LSPosed modules themselves write - has no switch' "$H" || fail "the English card text is silent about the modules log"
for _l in ru:лога\ модулей uk:логу\ модулів de:Modulprotokoll es:registro\ de\ módulos fr:journal\ des\ modules it:log\ dei\ moduli pt:log\ de\ módulos tr:Modül\ günlüğünün id:Log\ modul ar:سجل\ الوحدات hy:Մոդուլների\ լոգը zh:模块日志; do
  _f="$_l"; _lang="${_f%%:*}"; _word="${_f#*:}"
  grep -q "$_word" "$ROOT/webroot/i18n/$_lang.json" || fail "$_lang.json: the card text is silent about the modules log"
done
echo "PASS: fix197 contract"
) || exit 1
(
# L12: the Digital Volume count reads the same values as the printed peak (a BRE with \| that
# toybox grep refuses gave PASS beside a peak of 100); the vendor's own mixer is a note.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL L12 diag: $*"; exit 1; }
D="$ROOT/tools/asb_diag.sh"
grep -q '_vclip=$(printf .%s\\n. "$_vvals" | awk' "$D" || fail "Digital Volume count not taken from the peak's values"
grep -q "Digital Volume\" value=\"\\\\(9" "$D" && fail "the BRE Digital Volume count is back"
grep -q 'Digital Volume above 88 in $_vclip line(s) - the vendor mixer' "$D" || fail "vendor mixer above 88 is not a note"
_vv="$(printf '<ctl name="WSA_RX0 Digital Volume" value="100"/>\n<ctl name="RX_RX1 Digital Volume" value="84"/>\n' | grep -oE '(RX_RX[012]|WSA_RX[01]) Digital Volume" value="[0-9]+"' | sed 's/.*value="//; s/"$//')"
[ "$(printf '%s\n' "$_vv" | awk '$1 + 0 > 88 { c++ } END { print c + 0 }')" = 1 ] || fail "value 100 not counted"
grep -q "grep -m1 -oE 'status:(kernel_floor_higher" "$D" || fail "skip cause still matched on key names"
_sw="$(printf 'writer_vendor_overrides=0\nwriter_node_cpu_max0=requested:1,status:kernel_floor_higher\n' | grep -m1 -oE 'status:(kernel_floor_higher|unsupported_[a-z]+|vendor_[a-z_]+)' | sed 's/^status://')"
[ "$_sw" = kernel_floor_higher ] || fail "skip cause read from a key: $_sw"
grep -q "case \"\$1\" in '  \[WARN\]'\*) WARNN=" "$D" || fail "WARN lines not counted"
grep -q "printf '   WARN=%s' \"\$WARNN\"" "$D" || fail "WARN count not on the totals line"
# L12: a One UI key is not written on ColorOS.
grep -q 'ro.build.version.oneui' "$ROOT/runtime/profile_core.sh" || fail "sem_low_heat_mode written on every ROM"
# L12: the night(longest) row averages cpuT/surfT over time like every other row (it printed the
# hottest phase under "average"); p6MHz stays the peak.
_nc="$(mktemp)"
printf 'idle\t0\t7200\t80\t78\t30\t28\t900000\nsleep\t7260\t10860\t78\t77\t36\t31\t1200000\n' > "$_nc"
awk '/^lk_night_chain\(\) \{/ { f = 1 } f { print } f && /^}/ { exit }' "$ROOT/tools/logkit/asb_log_full_day.sh" > "$_nc.sh"
_nr="$(sh -c '. "$1"; lk_night_chain "$2"' _ "$_nc.sh" "$_nc" 2>/dev/null)"; rm -f "$_nc.sh"
case "$_nr" in "10800 80 77 32 29 1200000 "*) : ;; *) fail "night row temps not time-weighted: $_nr" ;; esac
rm -f "$_nc"
# L12: FEATURE ENGAGEMENT shares are of time: two 95 s screen-on rows with DSP live, then an hour
# of night LPM - by samples DSP was 2 of 4 rows (50%), by time 190 s of 3790 s (5.0%).
printf 'epoch|d|camera_hold|lpm_mode|dsp_enable|g|abi|veto\n1000|x|0|day|1|0|a|0\n1095|x|0|day|1|0|a|0\n1190|x|0|night|0|0|a|0\n4790|x|0|night|0|0|a|0\n' > "$_nc"
awk '/L12: shares of TIME/ { f = 1 } f && /awk -F/ { p = 1 } p { print } p && /asb_features\.txt"/ { exit }' "$ROOT/tools/logkit/asb_log_full_day.sh" \
  | sed 's#"$LK_OUT_DIR/asb_features.txt" 2>/dev/null#"$1"#' > "$_nc.sh"
_fe="$(sh "$_nc.sh" "$_nc" 2>&1)"; rm -f "$_nc.sh" "$_nc"
printf '%s\n' "$_fe" | grep -q 'DSP live (effect attached): 3 min (5.0%)' && printf '%s\n' "$_fe" | grep -q 'night(95.0%) ' \
  || fail "feature engagement not time-weighted: $_fe"
echo "PASS: L12 diag contract"
) || exit 1
echo "PASS: field-fix contracts"
)

t_boot_override_noop_runtime() (
# Runtime (fix188): the boot pass leaves governor.conf alone when the override flag already
# says what it would write. It used to replace the file on every boot a few seconds after the
# governor read it - an extra reload, "governor.conf changed after the governor started" in
# every boot asbdiag, and this write as the "last config transaction" over the user's own.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL boot override noop: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/config" "$T/mod/runtime"
awk '/^asb_thermal_mode_apply\(\) \{$/ { b = 1 } b { print } b && /^}$/ { exit }' "$ROOT/service.sh" > "$T/fn.sh"
[ -s "$T/fn.sh" ] || fail "function not found"
printf 'echo "$*" >> "%s/calls"\n' "$T" > "$T/mod/runtime/asb_config_safe.sh"
run() { ( MODDIR="$T/mod"; asb_log() { :; }; . "$T/fn.sh"; asb_thermal_mode_apply ) }
printf 'sustained_temp_mode=manual\nsustained_temp_user_override=1\n' > "$T/mod/config/governor.conf"
run; [ ! -s "$T/calls" ] || fail "an unchanged flag was written again: $(cat "$T/calls")"
printf 'sustained_temp_mode=manual\nsustained_temp_user_override=0\n' > "$T/mod/config/governor.conf"
run; grep -qx 'set sustained_temp_user_override 1' "$T/calls" || fail "a changed flag was not written: $(cat "$T/calls" 2>/dev/null)"
: > "$T/calls"
printf 'sustained_temp_mode=smart\nsustained_temp_user_override=1\n' > "$T/mod/config/governor.conf"
run; grep -qx 'set sustained_temp_user_override 0' "$T/calls" || fail "leaving manual does not clear the flag"
echo "PASS boot override noop: governor.conf is rewritten at boot only when the flag changes"
)

t_offdrain_by_profile_runtime() (
# Runtime (fix189): a screen-off window counts for the profile it ran in. The phone-wide
# figure went onto whichever card was running: an OP15 switched from Smart to Balanced showed
# Smart's 0.70 %/h on Balanced's card a minute later. The REAL governor code runs: a Smart
# night counts for Smart, a window with a switch in it counts only phone-wide, both survive a
# restart through their files.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL offdrain by profile: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP offdrain by profile: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
G="$ROOT/src/asb_governor.c"
awk '/^#define ASB_OFFDRAIN_FILE /{ b = 1 } b { print } b && /^static void asb_offdrain_track\(/ { t = 1 } t && /^}$/ { exit }' "$G" \
  | sed "s#/data/adb/asb/offdrain_pctph_x100#$T/od#; s#/data/adb/asb/offdrain_profiles#$T/odp#" > "$T/od.inc"
grep -q 'g_offdrain_p_x100\[wp\]' "$T/od.inc" || fail "per-profile accounting not found"
cat > "$T/m.c" <<C
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
static long g_now;
static long asb_clock_ms(clockid_t w) { (void)w; return g_now; }
static int metrics_pcm_playing(void) { return -1; }
#include "$T/od.inc"
#define MIN 60000L
int main(void) {
    /* Smart (3): off 2 h, 3 % down, on for 3 min */
    g_now = 1000; asb_offdrain_track(0, 80, 0, 3);
    g_now += 120 * MIN; asb_offdrain_track(1, 77, 0, 3);
    g_now += 3 * MIN; asb_offdrain_track(1, 77, 0, 3);
    /* off in Smart, switched to Balanced (1) during the night */
    g_now += 1 * MIN; asb_offdrain_track(0, 77, 0, 3);
    g_now += 60 * MIN; asb_offdrain_track(0, 76, 0, 1);
    g_now += 60 * MIN; asb_offdrain_track(1, 74, 0, 1);
    g_now += 3 * MIN; asb_offdrain_track(1, 74, 0, 1);
    printf("%d %d %d %d %d %d\n", g_offdrain_x100, g_offdrain_n, g_offdrain_p_x100[3], g_offdrain_p_n[3], g_offdrain_p_x100[1], g_offdrain_p_n[1]);
    return 0;
}
C
"$CC" -std=gnu11 -Wall -Werror -o "$T/m" "$T/m.c" || fail "does not compile"
out="$("$T/m")"
set -- $out
[ "$2" = 2 ] || fail "both windows count phone-wide: $out"
[ "$3" = 150 ] && [ "$4" = 1 ] || fail "the Smart night is not Smart's: $out"
[ "$5" = -1 ] && [ "$6" = 0 ] || fail "a night with a switch in it was given to Balanced: $out"
grep -qx 'smart 150 1' "$T/odp" || fail "per-profile figure not kept on disk: $(cat "$T/odp" 2>/dev/null)"
grep -q '"offdrain_by_profile="' "$G" || fail "not published in the state"
echo "PASS offdrain by profile: a window counts for the profile that held it from screen-off to screen-on"
)

t_action_idle_per_profile_runtime() (
# Runtime (fix196): the action page's idle figure is the CURRENT profile's own measurement -
# the number the WebUI shows on the profile's card - not the phone-wide one. An OP15 on
# Smart printed "idle measured 0.63 %/h (6 windows)" in the action sheet while the Smart card
# and the Monitor tile said 0.42 %/h (1 window): same minute, two figures, one phone. The
# REAL block from action.sh runs against a state file that carries both scopes.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL action idle per-profile: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
A="$ROOT/action.sh"
awk '/^_offx="\$\(grep -m1/{f=1} f{print} f && /^_idle_measured=0/{g=1} g && /^fi$/{exit}' "$A" \
  | sed "s#/dev/.asb/state#$T/state#g; s#/dev/.asb_drain_meter#$T/dm#g; s#/data/adb/asb/drain_meter#$T/dm#g" > "$T/blk.sh"
grep -q 'offdrain_by_profile' "$T/blk.sh" || fail "the block does not read the per-profile figure"
grep -q '^fi$' "$T/blk.sh" || fail "extraction stopped before the ETA branch"
run_blk() { # $1=profile -> "offx offn measured toff_min"
  PROFILE="$1" _lvl=53 _remain_mah=0 _off_ma=0 sh -c ". '$T/blk.sh'; printf '%s %s %s %s\n' \"\$_offx\" \"\$_offn\" \"\$_idle_measured\" \"\$_toff_min\""
}
cat > "$T/state" <<'S'
offdrain_pctph_x100=63
offdrain_windows=6
offdrain_by_profile=battery:37:1,balanced:-1:0,performance:-1:0,smart:42:1
S
out="$(run_blk smart)"
[ "$out" = "42 1 1 7571" ] || fail "Smart must see its own 0.42 %/h (1 window): $out"
out="$(run_blk balanced)"
[ "$out" = "63 6 1 5047" ] || fail "a profile with no clean window falls back to phone-wide: $out"
# No per-profile key at all: the phone-wide figure stands, as before fix189 existed.
cat > "$T/state" <<'S'
offdrain_pctph_x100=63
offdrain_windows=6
S
out="$(run_blk smart)"
[ "$out" = "63 6 1 5047" ] || fail "missing per-profile key must keep the phone-wide figure: $out"
# fix253: with the new nine-field meter, the action sheet and WebUI both prefer the fresh night.
cat > "$T/state" <<'S'
offdrain_pctph_x100=102
offdrain_windows=5
offdrain_by_profile=battery:150:2,balanced:-1:0,performance:-1:0,smart:43:3
S
cat > "$T/dm" <<'S'
battery 10604 2614 43401 1100 2 40 18000 1793343720
current battery
S
out="$(run_blk battery)"
[ "$out" = "40 2 1 7950" ] || fail "the action sheet kept the stale average instead of the fresh 0.40 %/h night: $out"
cat > "$T/dm" <<'S'
battery 10604 2614 25301 900 1
current battery
S
out="$(run_blk battery)"
[ "$out" = "128 1 1 2484" ] || fail "a six-field meter lost its compatible aggregate fallback: $out"
echo "PASS action idle per-profile: the action sheet shows the same idle figure as the profile's card"
)


t_profile_net_reassert_runtime() (
# Runtime (fix168): a profile switch never leaves the network on the profile's rails.
#
# Owner's capture switched Smart <-> Stock several times. Afterwards asbdiag said "queue (other
# networks): requested fq_codel, running pfifo_fast" and the Wi-Fi transmit queue sat at the
# profile's 1024 instead of the user's 256. Stock restores the profile baseline, and that
# baseline also held default_qdisc because boot captured it; on the way back profile_core
# wrote its WIFI_TXQLEN over net_txqueue. Neither path ran the WebUI network appliers again.
# The worker is run here with stub appliers and a stub profile core.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL profile net reassert: $*" >&2; exit 1; }
AP="$ROOT/apply_profile.sh"
SP="$ROOT/runtime/asb_stock_policy.sh"
python3 - "$AP" "$SP" "$ROOT/action.sh" <<'P' || fail "order"
import sys
ap = open(sys.argv[1], encoding='utf-8').read()
w = ap[ap.index('_passes=4'):ap.index('asb_log "worker done profile=$PROFILE rc=$_rc"')]
blk = w[w.index('  done\n'):]
assert 'if [ "$PROFILE" != "stock" ] && profile_epoch_current; then' in blk, "no guarded re-assert after the profile passes"
assert blk.index('asb_net_offload.sh') < blk.index('asb_net_apply.sh'), "transmit queue and qdisc appliers out of order"
sp = open(sys.argv[2], encoding='utf-8').read()
e = sp[sp.index('asb_stock_enter() {'):sp.index('asb_stock_leave() {')]
assert e.index('asb_stock_restore_profile_runtime') < e.index('runtime/asb_net_apply.sh'), "Stock re-applies the network before the baseline restore"
assert '>/dev/null 2>&1 & )' in e, "Stock waits for the network applier"
act = open(sys.argv[3], encoding='utf-8').read()
assert """[ "$PROFILE" = "stock" ] || pgrep -f 'asb_governor|/asb$' >/dev/null 2>&1 || _add_bad "$T_B_GOV\"""" in act, "the action screen still calls a stopped governor a problem on Stock"
P
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/runtime"
printf 'echo offload >> "%s/order"\n' "$T" > "$T/runtime/asb_net_offload.sh"
printf 'echo apply >> "%s/order"\n' "$T" > "$T/runtime/asb_net_apply.sh"
for prof in balanced stock; do
  rm -f "$T/order"
  cat > "$T/w.sh" <<EOF
MODDIR="$T"; PROFILE="$prof"; _rc=0; _i=1
asb_log() { :; }
asb_apply_profile_once() { echo pass >> "$T/order"; }
profile_epoch_current() { return 0; }
sleep() { :; }
EOF
  sed -n '/^  _passes=4$/,/^  asb_log "worker done profile=\$PROFILE rc=\$_rc"$/p' "$AP" | sed 's/^  //' >> "$T/w.sh"
  sh "$T/w.sh"
  got="$(tr '\n' ' ' < "$T/order")"
  if [ "$prof" = stock ]; then
    [ "$got" = "pass " ] || fail "Stock ran the user network appliers inside the release pass: $got"
  else
    [ "$got" = "pass pass pass pass offload apply " ] || fail "balanced: $got"
  fi
done
echo "PASS profile net reassert: the WebUI network settings are applied again after every profile switch and after the Stock baseline restore"
)

t_asbdiag_stock_governor_runtime() (
# Runtime (fix169): asbdiag finds the governor itself, and on Stock expects it stopped.
#
# Owner's Stock asbdiag: "[PASS] ASB governor process alive" ten minutes after the governor
# stopped. The fallback pattern '/asb' matched any process with that in its command line - the
# running /system/bin/asbdiag included - so the check could not fail, on Stock or after a crash.
# Its Smart learning and thermal source sections then read an absent state file as "expected a
# session by now" and "uninitialized". The REAL lines run with a fake pgrep that answers '/asb'
# the way the phone did.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
D="$ROOT/tools/asb_diag.sh"
fail() { echo "FAIL asbdiag stock governor: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/mod"
cat > "$T/bin/pgrep" <<'S'
#!/bin/sh
shift
case "$1" in
  '/bin/asb$') [ "${FAKE_GOV:-0}" = 1 ] && echo 4242 ;;
  *asb*) echo 777 ;;
esac
exit 0
S
chmod +x "$T/bin/pgrep"
for prof in stock smart; do
  for gov in 0 1; do
    printf '%s\n' "$prof" > "$T/mod/current_profile"
    {
      echo "MODDIR='$T/mod'; OUT1=''; OUT2=''; PASS=0; FAIL=0; NA=0; INFO=0; CHK_LIST=''"
      echo "gp() { :; }"
      sed -n '/^P()  { /p; /^V() {/,/^}/p; /^NOTE(){ /p' "$D"
      sed -n '/^_gov_pid="\$(pgrep/,/^fi$/p' "$D"
    } > "$T/run.sh"
    out="$(FAKE_GOV=$gov PATH="$T/bin:$PATH" sh "$T/run.sh" 2>&1)"
    case "$prof/$gov" in
      stock/0) printf '%s\n' "$out" | grep '^  \[PASS\] ASB governor stopped (Stock profile)$' >/dev/null || fail "Stock, stopped: $out" ;;
      stock/1) printf '%s\n' "$out" | grep '^  \[FAIL\] ASB governor stopped (Stock profile)$' >/dev/null || fail "Stock with a governor running must fail: $out" ;;
      smart/0) printf '%s\n' "$out" | grep '^  \[FAIL\] ASB governor process alive$' >/dev/null || fail "a dead governor passed because asbdiag itself matched: $out" ;;
      smart/1) printf '%s\n' "$out" | grep '^  \[PASS\] ASB governor process alive$' >/dev/null || fail "running governor: $out" ;;
    esac
  done
done
grep -q "pgrep -f '/asb' " "$D" && fail "the loose '/asb' pattern is back"
grep -q 'NOTE "Stock profile: the governor is stopped, so Smart neither learns nor decides' "$D" || fail "Smart learning section reads an absent state on Stock"
grep -q 'NOTE "control source: none - Stock profile' "$D" || fail "thermal source section reads an absent state on Stock"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is stale"
echo "PASS asbdiag stock governor: the governor is looked up by its own binary, expected stopped on Stock, and the learning sections say why they are empty"
)

t_intent_backup() (
# intent_backup — intent transaction and backup preview regression.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ROOT_DIR=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/asb_intent.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
MOD="$TMP/module"
mkdir -p "$MOD/runtime" "$MOD/tools"
cp -a "$ROOT_DIR/config" "$MOD/config"
cp "$ROOT_DIR/runtime/asb_config_safe.sh" "$MOD/runtime/asb_config_safe.sh"
chmod 0755 "$MOD/runtime/asb_config_safe.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
get() { awk -F= -v k="$1" '$1==k {print $2; exit}' "$MOD/config/governor.conf"; }
export MODDIR="$MOD"
export ASB_CONFIG_STATE="$TMP/state"
export ASB_INTENT_STATE="$TMP/intent"

sh "$ROOT_DIR/tools/asb_intent.sh" apply travel >/dev/null
[ "$(get perf_ceiling_pct)" = "75" ] || fail 'travel ceiling'
[ "$(get smart_goal)" = "67" ] || fail 'travel goal toward autonomy'
sh "$ROOT_DIR/tools/asb_intent.sh" apply daily >/dev/null
[ "$(get perf_ceiling_pct)" = "90" ] || fail 'daily ceiling'
[ "$(get smart_goal)" = "0" ] || fail 'daily resets the travel goal'

BACKUP="$TMP/asb.backup"
sh "$ROOT_DIR/tools/asb_config_backup.sh" create "$BACKUP" >/dev/null
if ! [ -s "$BACKUP" ] || ! [ -s "$BACKUP.sha256" ]; then fail 'backup/checksum missing'; fi
sh "$ROOT_DIR/tools/asb_config_backup.sh" preview "$BACKUP" >/dev/null
printf 'thermal_overlay_pct=999\n' >> "$BACKUP"
if sh "$ROOT_DIR/tools/asb_config_backup.sh" preview "$BACKUP" >/dev/null 2>&1; then
  fail 'tampered checksum accepted'
fi

echo 'PASS intent backup'
)

t_named_config_profiles() (
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
HELPER="$ROOT_DIR/tools/asb_config_backup.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
MOD="$TMP/module"; STATE="$TMP/state"; SMART="$TMP/smart"; EXPORT_ROOT="$TMP/external"
mkdir -p "$MOD/config" "$MOD/runtime" "$STATE" "$SMART"
cp "$ROOT_DIR/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT_DIR/config/governor.conf.shipped" "$MOD/config/governor.conf.shipped"
cp "$ROOT_DIR/runtime/asb_config_safe.sh" "$MOD/runtime/asb_config_safe.sh"
run() { MODDIR="$MOD" ASB_CONFIG_STATE="$STATE" ASB_SMART_STATE="$SMART" ASB_SMART_RESTORE_SKIP_DAEMON=1 ASB_PROFILE_EXPORT_ROOT="$EXPORT_ROOT" sh "$HELPER" "$@"; }
need() { grep -Fqx "$2" "$1" >/dev/null || { echo "FAIL: missing [$2]" >&2; exit 1; }; }
KEYS='gnss_trim night_modem_idle doze_level wifi_country'
# Minimal non-empty artifacts: helper hashes and bounds bytes while native validates its own
# binary magic/version at boot. The complete portable state includes compact Smart model,
# bounded session history and all aggregate persistent stats read by startup feedback.
printf 'bucket-learning-fixture\n' > "$SMART/buckets.bin"
printf 'bucket-fallback-fixture\n' > "$SMART/buckets.bin.bak"
printf 'appheat-learning-fixture\n' > "$SMART/smart_appheat.bin"
printf 'sleep_min=1380\nwake_min=420\nsamples=12\n' > "$SMART/night_window.conf"
printf '1\n' > "$SMART/smart_mode_enabled"
printf 'balanced\n' > "$SMART/smart_prev_profile"
printf '{"v":9,"profile":"battery","dur":360,"bat_ttd":75,"bat_deep":120,"bat_light":80,"bat_mod":100}\n' > "$SMART/session_history.jsonl"
printf '{"count":5,"t2s":30}\n' > "$MOD/runtime/session_stats.json"
printf '{"count":4,"t2s":20}\n' > "$MOD/runtime/pstats_battery.json"
printf '{"count":5,"t2s":30}\n' > "$MOD/runtime/pstats_balanced.json"
printf '{"count":3,"t2s":10}\n' > "$MOD/runtime/pstats_performance.json"

_create_out="$(run create battery-test $KEYS)"
printf '%s\n' "$_create_out" | grep '^smart_learning=saved$' >/dev/null || { echo 'FAIL: Smart learning was not saved' >&2; exit 1; }
printf '%s\n' "$_create_out" | grep '^smart_learning_files=11$' >/dev/null || { echo 'FAIL: complete Smart payload count missing' >&2; exit 1; }
printf '%s\n' "$_create_out" | grep '^smart_learning_bytes=[1-9][0-9]*$' >/dev/null || { echo 'FAIL: Smart payload byte count missing' >&2; exit 1; }
run list | grep '^battery-test|.*|ok|saved$' >/dev/null || { echo 'FAIL: profile not listed with saved Smart learning' >&2; exit 1; }
[ -f "$STATE/config_profiles/battery-test.conf" ] || { echo 'FAIL: profile missing' >&2; exit 1; }
[ -f "$STATE/config_profiles/battery-test.smart/manifest" ] || { echo 'FAIL: Smart learning manifest missing' >&2; exit 1; }
grep -Fqx '# ASB_SMART_PROFILE_SCHEMA=3' "$STATE/config_profiles/battery-test.smart/manifest" || { echo 'FAIL: Smart schema 3 manifest missing' >&2; exit 1; }
grep -q '^session_history.jsonl|' "$STATE/config_profiles/battery-test.smart/manifest" || { echo 'FAIL: session history missing from Smart payload' >&2; exit 1; }
grep -q '^session_stats.json|' "$STATE/config_profiles/battery-test.smart/manifest" || { echo 'FAIL: session aggregate missing from Smart payload' >&2; exit 1; }
grep -q '^pstats_battery.json|' "$STATE/config_profiles/battery-test.smart/manifest" || { echo 'FAIL: battery persistent stats missing from Smart payload' >&2; exit 1; }
run preview battery-test $KEYS | grep 'Smart learning' >/dev/null || { echo 'FAIL: preview did not disclose Smart learning payload' >&2; exit 1; }

# Restore must be one writer transaction and restore every learning artifact atomically.
sed -i 's/^gnss_trim=.*/gnss_trim=1/' "$MOD/config/governor.conf"
rm -f "$SMART/buckets.bin" "$SMART/buckets.bin.bak" "$SMART/smart_appheat.bin" "$SMART/night_window.conf" "$SMART/smart_mode_enabled" "$SMART/smart_prev_profile" "$SMART/session_history.jsonl"
rm -f "$MOD/runtime/session_stats.json" "$MOD/runtime/pstats_battery.json" "$MOD/runtime/pstats_balanced.json" "$MOD/runtime/pstats_performance.json"
_restore_out="$(run restore battery-test $KEYS)"
printf '%s\n' "$_restore_out" | grep '^smart_learning=restored$' >/dev/null || { echo 'FAIL: Smart learning did not restore' >&2; exit 1; }
printf '%s\n' "$_restore_out" | grep '^smart_learning_files=11$' >/dev/null || { echo 'FAIL: Smart restore count missing' >&2; exit 1; }
printf '%s\n' "$_restore_out" | grep '^smart_learning_bytes=[1-9][0-9]*$' >/dev/null || { echo 'FAIL: Smart restore byte count missing' >&2; exit 1; }
need "$MOD/config/governor.conf" 'gnss_trim=0'
[ -s "$SMART/buckets.bin" ] && [ -s "$SMART/buckets.bin.bak" ] && [ -s "$SMART/smart_appheat.bin" ] && [ -s "$SMART/night_window.conf" ] && [ "$(cat "$SMART/smart_mode_enabled")" = 1 ] && [ "$(cat "$SMART/smart_prev_profile")" = balanced ] || { echo 'FAIL: restored compact learner state missing' >&2; exit 1; }
grep -Fq '"bat_ttd":75' "$SMART/session_history.jsonl" || { echo 'FAIL: session history was not restored' >&2; exit 1; }
grep -Fq '"count":5' "$MOD/runtime/session_stats.json" || { echo 'FAIL: aggregate session stats were not restored' >&2; exit 1; }
grep -Fq '"count":4' "$MOD/runtime/pstats_battery.json" || { echo 'FAIL: battery persistent stats were not restored' >&2; exit 1; }
grep -Fq '"count":5' "$MOD/runtime/pstats_balanced.json" || { echo 'FAIL: balanced persistent stats were not restored' >&2; exit 1; }
grep -Fq '"count":3' "$MOD/runtime/pstats_performance.json" || { echo 'FAIL: performance persistent stats were not restored' >&2; exit 1; }

# External copies are atomic and carry the full Smart sidecar. Arbitrary paths remain forbidden.
run export battery-test downloads >/dev/null
[ -f "$EXPORT_ROOT/Download/ASB-Profiles/battery-test.conf" ] || { echo 'FAIL: Downloads export missing' >&2; exit 1; }
[ -f "$EXPORT_ROOT/Download/ASB-Profiles/battery-test.smart/manifest" ] || { echo 'FAIL: Downloads Smart learning copy missing' >&2; exit 1; }
[ -f "$EXPORT_ROOT/Download/ASB-Profiles/battery-test.smart/buckets.bin.bak" ] || { echo 'FAIL: Downloads Smart fallback copy missing' >&2; exit 1; }
[ -f "$EXPORT_ROOT/Download/ASB-Profiles/battery-test.smart/smart_mode_enabled" ] || { echo 'FAIL: Downloads Smart mode state missing' >&2; exit 1; }
[ -f "$EXPORT_ROOT/Download/ASB-Profiles/battery-test.smart/session_history.jsonl" ] || { echo 'FAIL: Downloads session history missing' >&2; exit 1; }
[ -f "$EXPORT_ROOT/Download/ASB-Profiles/battery-test.smart/pstats_battery.json" ] || { echo 'FAIL: Downloads battery persistent stats missing' >&2; exit 1; }
run list-external downloads | grep '^battery-test|.*|ok|saved$' >/dev/null || { echo 'FAIL: exported profile not listed with Smart learning' >&2; exit 1; }
if run export battery-test ../../escape >/dev/null 2>&1; then echo 'FAIL: arbitrary export destination accepted' >&2; exit 1; fi
run delete battery-test >/dev/null
run import-external downloads battery-test >/dev/null
[ -f "$STATE/config_profiles/battery-test.conf" ] || { echo 'FAIL: exported profile did not re-import' >&2; exit 1; }
[ -f "$STATE/config_profiles/battery-test.smart/manifest" ] || { echo 'FAIL: exported Smart learning did not re-import' >&2; exit 1; }
# A corrupt sidecar is skipped, while the independently checksummed settings profile remains restorable.
printf 'tamper' >> "$STATE/config_profiles/battery-test.smart/buckets.bin"
rm -f "$SMART/buckets.bin"
run restore battery-test $KEYS | grep 'smart_learning=skipped_invalid' >/dev/null || { echo 'FAIL: corrupt Smart learning was not rejected' >&2; exit 1; }
[ ! -e "$SMART/buckets.bin" ] || { echo 'FAIL: corrupt Smart learning reached live state' >&2; exit 1; }

# Invalid names cannot escape the profile store and checksum corruption blocks restore.
if run create '../escape' $KEYS >/dev/null 2>&1; then echo 'FAIL: traversal profile name accepted' >&2; exit 1; fi
printf '%s\n' '# tamper' >> "$STATE/config_profiles/battery-test.conf"
if run restore battery-test $KEYS >/dev/null 2>&1; then echo 'FAIL: checksum mismatch accepted' >&2; exit 1; fi
run delete battery-test >/dev/null
[ ! -e "$STATE/config_profiles/battery-test.conf" ] || { echo 'FAIL: profile not deleted' >&2; exit 1; }

# Screenshot path compatibility: the manager recognises only the exact legacy backup name,
# validates its ASB header, computes a checksum and exposes it as a bounded profile row.
mkdir -p "$EXPORT_ROOT/Documents"
printf '# ASB_BACKUP_SCHEMA=2\ngnss_trim=1\n' > "$EXPORT_ROOT/Documents/asb_settings_backup.conf"
run list-external documents | grep '^asb-settings-backup|1|ok|empty$' >/dev/null || { echo 'FAIL: legacy Documents backup was not migrated' >&2; exit 1; }
[ -f "$EXPORT_ROOT/Documents/ASB-Profiles/asb-settings-backup.conf.sha256" ] || { echo 'FAIL: migrated backup lacks checksum' >&2; exit 1; }
run import-external documents asb-settings-backup >/dev/null
run restore asb-settings-backup $KEYS >/dev/null
need "$MOD/config/governor.conf" 'gnss_trim=1'

echo 'PASS named config profiles contract'
)

t_p0_provenance_contract() (
# P0 provenance contract: all fixtures stay under mktemp; do not create /data/adb.
set -eu

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
WRITER="$ROOT_DIR/runtime/asb_config_safe.sh"
POLICY="$ROOT_DIR/tools/asb_effective_policy.sh"
STATE_SRC="$ROOT_DIR/src/asb_governor.c"
METRICS_SRC="$ROOT_DIR/src/asb_metrics.h"
SCREENOFF="$ROOT_DIR/runtime/asb_screenoff_class.sh"
LOGKIT="$ROOT_DIR/tools/logkit/_asb_logkit_common.sh"
WEBUI="$ROOT_DIR/webroot/index.html"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/asb_p0_contract.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail() { echo "FAIL: $*" >&2; exit 1; }
need_line() { grep -qx "$2" "$1" || fail "missing '$2' in $1"; }
need_text() { grep -Fq "$2" "$1" || fail "missing text '$2' in $1"; }

# Native producer: consumers must never invent these fields independently.
need_text "$STATE_SRC" 'startup_quarantined=%lu'
need_text "$STATE_SRC" 'thermal_control_source=\"%s\"'
need_text "$STATE_SRC" 'thermal_source_confidence=%d'
need_text "$STATE_SRC" 'thermal_rejected_type=\"%s\"'
need_text "$STATE_SRC" 'thermal_rejected_raw=%d'
need_text "$STATE_SRC" 'if (m->bat.charging)'
need_text "$METRICS_SRC" 'ASB_SOCD_MAX_ABOVE_PEERS_C 25'
need_text "$METRICS_SRC" 'g_thermal_cpu_zone = fallback_zone'
need_text "$METRICS_SRC" 'g_thermal_cpu_fallback_zone = -1'
need_text "$METRICS_SRC" 'strcmp(g_thermal_cpu_type, "socd") == 0'

# The classifier may record its own observation but must not write a system node or setting.
if grep -nE '>[[:space:]]*/sys/|settings[[:space:]]+put|setprop[[:space:]]' "$SCREENOFF" >/dev/null; then
  fail "screen-off classifier contains a system-policy write"
fi

# Thermal slider transaction must keep its linked ceiling coherent when the user
# selects 69–70°C above the previous Smart ceiling. The writer validates the staged
# file as a whole, so WebUI must publish the matching value in the same set-many call.
need_text "$WEBUI" "shQuote('sustained_temp_ceiling') + ' ' + shQuote(val)"

# Transaction writer must use the injected state path, not a hard-coded production location.
need_text "$WRITER" 'ASB_TXN="${ASB_CONFIG_TXN:-$STATE/config_last_txn}"'
if grep -Fq 'ASB_TXN="/data/adb/asb/config_last_txn"' "$WRITER"; then
  fail "writer hard-codes production transaction path"
fi

MOD="$TMP/module"
CFG_STATE="$TMP/config-state"
RUNTIME_STATE="$TMP/runtime.state"
mkdir -p "$MOD/config" "$CFG_STATE"
cp "$ROOT_DIR/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT_DIR/config/governor.conf.shipped" "$MOD/config/governor.conf.shipped"

MODDIR="$MOD" ASB_CONFIG_STATE="$CFG_STATE" sh "$WRITER" set sustained_temp_enter 60 >/dev/null
TXN="$CFG_STATE/config_last_txn"
[ -f "$TXN" ] || fail "isolated writer did not create transaction record"
need_line "$TXN" 'result_class=success'
need_line "$TXN" 'reason=applied'
need_line "$TXN" 'key=sustained_temp_enter'
need_line "$TXN" 'reload_accepted=not_requested'
grep -Eq '^pre_epoch=[0-9]+$' "$TXN" || fail "transaction missing numeric pre_epoch"
grep -Eq '^post_epoch=[0-9]+$' "$TXN" || fail "transaction missing numeric post_epoch"

printf '%s\n' \
  'thermal_control_source="cpu-1-1-0"' \
  'thermal_control_zone=7' \
  'thermal_source_confidence=1' \
  'thermal_rejected_type="socd"' \
  'thermal_rejected_raw=92000' \
  'startup_quarantined=4' > "$RUNTIME_STATE"
MODDIR="$MOD" ASB_CONFIG_STATE="$CFG_STATE" ASB_RUNTIME_STATE="$RUNTIME_STATE" \
  sh "$POLICY" > "$TMP/effective_policy.json"
# jq is installed in the release/debug workflows. Keep portable writer/source assertions above
# meaningful locally, and do not paint a false failure when only the optional JSON validator is absent.
if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP P0 provenance JSON semantic assertions: jq not installed (CI installs jq)"
  exit 0
fi
jq -e '.thermal_provenance == {"control_source":"cpu-1-1-0","control_zone":7,"confidence":1,"rejected_type":"socd","rejected_raw":92000,"startup_quarantined":4}' "$TMP/effective_policy.json" >/dev/null \
  || fail "thermal provenance JSON object is invalid or incomplete"
jq -e '.config_last_txn.result_class == "success" and .config_last_txn.reason == "applied" and .config_last_txn.reload_accepted == "not_requested" and .config_last_txn.recovery == ""' "$TMP/effective_policy.json" >/dev/null \
  || fail "config transaction JSON object is invalid or incomplete"

# logkit must retain thermal confidence/rejection in its transition trace and snapshots.
need_text "$LOGKIT" '"thermal_src_conf"'
need_text "$LOGKIT" '"thermal_rejected_type"'
need_text "$LOGKIT" 'config_last_txn (writer provenance)'

echo "PASS P0 provenance contract"
)

t_package_functional_parity_contract() (
# Contract: release and testN share one complete diagnostic feature set and package definition.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
REL="$ROOT/.github/workflows/build-release.yml"
TEST="$ROOT/.github/workflows/build-test.yml"

need() { grep -Fq -- "$2" "$1" || { echo "FAIL package parity: missing [$2] in ${1##*/}" >&2; exit 1; }; }
not_need() { ! grep -Fq -- "$2" "$1" || { echo "FAIL package parity: forbidden [$2] in ${1##*/}" >&2; exit 1; }; }

for wf in "$REL" "$TEST"; do
  [ -f "$wf" ] || { echo "FAIL package parity: missing workflow $wf" >&2; exit 1; }
  need "$wf" 'bin/asb_dsp_attach'
  need "$wf" 'system/bin/asbdiag'
  need "$wf" 'runtime/asb_debug_support.sh'
  need "$wf" 'runtime/asb_wifi_fallback.sh'
  need "$wf" 'runtime/asb_stock_policy.sh'
done

# Support actions are unified: no version suffix may disable them on a public release.
not_need "$ROOT/runtime/asb_debug_support.sh" 'debug_only'
need "$ROOT/src/build_ndk_release.sh" '-DASB_DEBUG_BUILD=1'
need "$REL" 'ASB_BUILD_MODE=release'
need "$TEST" 'ASB_BUILD_MODE=test'
need "$ROOT/runtime/asb_wifi_fallback.sh" 'asb_wifi_fallback'
need "$ROOT/runtime/asb_stock_policy.sh" 'asb_stock_enter'

# Release must retain every normal on-device capture and support script. They are POSIX shell,
# are used by users to collect support evidence, and must remain available in both release and testN.
for tool in \
  asb_diag.sh asb_kernel_uv_coexist.sh asb_doctor.sh asb_recents_probe.sh \
  asb_effective_policy.sh asb_intent.sh asb_config_backup.sh asb_state_sampler.sh \
  asb_drain_analyzer.sh asb_vendor_thermal_probe.sh asb_audit_state.sh asb_verify_device.sh; do
  need "$REL" "tools/$tool"
done
for tool in \
  _asb_logkit_common.sh asb_audio_ab.sh asb_log_battery_mixed.sh \
  asb_log_battery_sleep.sh asb_log_bgtrim_snapshot.sh asb_log_full_day.sh \
  asb_log_perf.sh asb_log_smart_daily.sh asb_log_smart_gaming.sh asb_log_smart_sleep.sh asb_log_stack.sh; do
  need "$REL" "tools/logkit/$tool"
done

# Host/Python analysis remains deliberately outside a flashable release ZIP.
for forbidden in tools/asb_field_report.py tools/asb_field_report.sh tools/asb_compare_sessions.py tools/asb_analyze.py; do
  need "$REL" "\"$forbidden\""
done
not_need "$REL" '"tools/logkit/"'

# The release manifest must describe the support paths that are needed after installation.
need "$REL" '"bin/asb_dsp_attach"'
need "$REL" '"tools/asb_config_backup.sh"'
need "$REL" '"tools/logkit/asb_log_full_day.sh"'

# Compare the actual staging definitions, not merely a list of names. Only package identity
# may differ: testN must not silently lose a diagnostic helper or gain a dev-only payload.
python3 - "$REL" "$TEST" <<'PY_PARITY'
import sys
from pathlib import Path
r, t = (Path(p).read_text(encoding='utf-8') for p in sys.argv[1:])
def block(s, start, end):
    i = s.index(start)
    return s[i:s.index(end, i)]
rb = block(r, '          rsync -a ./ "$PKG_REL"/', '          ASB_COMMIT=')
tb = block(t, '          rsync -a ./ "$PKG_TEST"/', '          BASE_VER=')
tb = tb.replace('PKG_TEST', 'PKG_REL').replace('pkg-test', 'pkg-release')
assert rb == tb, 'release/test staging definitions diverged'
PY_PARITY

echo 'PASS release/test functional package parity contract'
)

t_profile_uv_webui_package_contract() (
# Contract: named profiles must remain installed and user-visible. External kernel/UV evidence
# remains diagnostics-only (asbdiag/helper); it must not occupy a WebUI card or infer a result
# from ambiguous vendor properties.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
UI="$ROOT/webroot/index.html"
REL="$ROOT/.github/workflows/build-release.yml"
TEST="$ROOT/.github/workflows/build-test.yml"
HELPER="$ROOT/tools/asb_config_backup.sh"
UV="$ROOT/tools/asb_kernel_uv_coexist.sh"
INSTALL="$ROOT/common/install.sh"
fail() { echo "FAIL profile/UV package contract: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }
absent() { ! grep -Fq "$2" "$1" || fail "unexpected [$2] in $1"; }
[ -f "$HELPER" ] || fail 'backup helper source missing'
[ -f "$UV" ] || fail 'UV helper source missing'
[ -f "$INSTALL" ] || fail 'installer source missing'

# Installer prune must retain both user-visible profile helper and diagnostics-only UV helper.
# The whitelist now lives in tools/release_tools.list (the manifest the release workflow also
# ships from). Instead of duplicating the prune expression here - the copy is how the old test
# passed while the installer deleted shipped tools - the REAL block is extracted from
# install.sh between its markers and executed against a scratch module dir.
MF="$ROOT/tools/release_tools.list"
[ -f "$MF" ] || fail 'release tools manifest missing'
need "$INSTALL" '_rt_list="$MODPATH/tools/release_tools.list"'
need "$INSTALL" '# asb_tools_prune_begin'
need "$INSTALL" '# asb_tools_prune_end'
need "$MF" 'asb_config_backup.sh'
need "$MF" 'asb_kernel_uv_coexist.sh'
need "$INSTALL" 'chmod 0755 "$MODPATH/tools/asb_config_backup.sh"'
need "$INSTALL" 'chmod 0755 "$MODPATH/tools/asb_kernel_uv_coexist.sh"'
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/tools"
cp "$HELPER" "$TMP/tools/asb_config_backup.sh"
cp "$UV" "$TMP/tools/asb_kernel_uv_coexist.sh"
cp "$MF" "$TMP/tools/release_tools.list"
printf '%s\n' '#!/system/bin/sh' > "$TMP/tools/unrelated_dev_tool.sh"
sed -n '/^# asb_tools_prune_begin$/,/^# asb_tools_prune_end$/p' "$INSTALL" > "$TMP/prune.sh"
[ -s "$TMP/prune.sh" ] || fail 'no asb_tools_prune block in install.sh'
MODPATH="$TMP" sh "$TMP/prune.sh" || fail 'extracted installer prune block did not run'
[ -f "$TMP/tools/asb_config_backup.sh" ] || fail 'installer prune deletes profile helper'
[ -f "$TMP/tools/asb_kernel_uv_coexist.sh" ] || fail 'installer prune deletes UV helper'
[ ! -e "$TMP/tools/unrelated_dev_tool.sh" ] || fail 'installer prune no longer removes unrelated tool'
# The CI-ships-it / install-keeps-it contract, executed for real: with every manifest tool
# present, the prune must keep ALL of them and still remove a dev-only file.
for _n in $(sed 's/#.*//; s/[ \t\r]//g; /^$/d' "$MF"); do
  [ -f "$TMP/tools/$_n" ] || printf '%s\n' '#!/system/bin/sh' > "$TMP/tools/$_n"
done
printf '%s\n' '# dev only' > "$TMP/tools/zz_dev_only.py"
MODPATH="$TMP" sh "$TMP/prune.sh" || fail 'second prune run did not run'
for _n in $(sed 's/#.*//; s/[ \t\r]//g; /^$/d' "$MF"); do
  [ -f "$TMP/tools/$_n" ] || fail "installer prune deletes CI-shipped tool: $_n"
done
[ ! -e "$TMP/tools/zz_dev_only.py" ] || fail 'installer prune keeps a dev-only tool'
# V66 dev9: the package carries asbdiag once (system/bin/asbdiag); the installer gives the old
# tools/asb_diag.sh path back as a link to it, after the prune, so neither path is lost.
rm -f "$TMP/tools/asb_diag.sh"; mkdir -p "$TMP/system/bin"; printf '#!/system/bin/sh\necho diag-ok\n' > "$TMP/system/bin/asbdiag"
MODPATH="$TMP" sh "$TMP/prune.sh" || fail 'third prune run did not run'
[ -L "$TMP/tools/asb_diag.sh" ] || [ -f "$TMP/tools/asb_diag.sh" ] || fail 'tools/asb_diag.sh not restored from system/bin/asbdiag'
[ "$(sh "$TMP/tools/asb_diag.sh")" = diag-ok ] || fail 'tools/asb_diag.sh does not run the shipped asbdiag'
for WF in "$REL" "$TEST"; do
  need "$WF" 'if cmp -s "$PKG_'
  need "$WF" 'python3 tools/asb_slim_package.py "$PKG_'
done

# Both workflows must preserve and verify the exact helpers in their flashable packages.
for WF in "$REL" "$TEST"; do
  need "$WF" 'tools/asb_config_backup.sh'
  need "$WF" 'tools/asb_kernel_uv_coexist.sh'
done

# Profile controls are explicit, readable and remain the only storage UI. There is no arbitrary
# filesystem picker: closed profile names/checksums and transactional restore remain mandatory.
need "$UI" "const CFG_PROFILE_HELPER = MD + '/tools/asb_config_backup.sh';"
need "$UI" 'data-i18n="cfg_profile_save_short"'
need "$UI" 'data-i18n="cfg_profile_load_short"'
absent "$UI" 'data-i18n="cfg_profile_storage_hint"'
need "$UI" 'grid-template-columns: repeat(3, minmax(0, 1fr))'
need "$UI" '#cfgActionsRow .cfg-backup { min-width: 0; min-height: 40px; padding: 8px 5px; font-size: 11px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }'
# V66 test30: Reset moved into the one Configs menu (the owner's request); the menu item keeps its
# label and calls the same confirmation dialog.
need "$UI" 'onclick="cfgConfigsMenuAction(event,'"'"'reset'"'"')"><span class="cm-ico" aria-hidden="true">'
need "$UI" '<span class="cm-t" data-i18n="cfg_smart_reset">Reset</span><span class="cm-h" data-i18n="cfg_cm_reset_h">'
need "$UI" "else if (kind === 'reset') cfgResetDialogOpen();"
absent "$UI" 'id="cfgResetRow"'
need "$UI" 'id="cfgResetModal"'
need "$UI" '.cfg-reset-modal { position:fixed; z-index:1410; inset:0; display:flex; align-items:center; justify-content:center; padding:20px; background:rgba(0,0,0,.91); backdrop-filter:none; -webkit-backdrop-filter:none; }'
need "$UI" 'background:#000 padding-box'
need "$UI" '.cfg-reset-choice { width:100%; display:block; margin:0 0 9px; padding:13px 12px; text-align:left; border:1px solid rgba(255,255,255,.14); border-radius:14px; color:#eef5f3; background:#050505; }'
need "$UI" 'function cfgResetDialogOpen()'
need "$UI" "cfgResetDialogRun('settings')"
need "$UI" "cfgResetDialogRun('smart')"
need "$UI" "MD + '/config/governor.conf.shipped'"
need "$UI" "MD + '/runtime/asb_config_safe.sh'"
need "$UI" "MD + '/runtime/asb_smart_reset.sh'"
# Pin the requirement, not the declaration.
#
# This held the padding shorthand verbatim, so adjusting the bottom gap failed a contract
# that exists to check packaging. Second time in two visual changes - the same fragile
# pattern the work log warns about.
#
# What matters is that the sheet respects the safe area at all; the exact values are a
# layout decision.
need "$UI" 'env(safe-area-inset-bottom'
need "$UI" 'env(safe-area-inset-left'
need "$UI" 'min-height: min(36vh, 500px); max-height: min(88vh, 780px);'
# Pin what the sheet must HAVE, not one exact declaration string.
#
# This pinned the whole style verbatim, so any visual change to the sheet failed the
# contract even when nothing about the package changed - which is what this test is
# actually for. The work log already flags this class of check as fragile.
#
# The properties below are the ones that matter: the sheet is opaque, rounded, and
# outlined. How the outline is painted is a design decision, not a contract.
need "$UI" 'border-radius:26px'
need "$UI" '.cfg-profile-sheet'
need "$UI" 'cfg-profile-actions button.cfg-profile-apply.is-running'
need "$UI" '@keyframes cfgProfileApplyPulse'
need "$UI" 'cfg-profile-progress'
absent "$UI" 'background-image: linear-gradient(160deg, #0c1415, #070a0b 72%)'
absent "$UI" 'rgba(73,224,187,.82)'
absent "$UI" 'box-shadow: inset 0 -1px 0'
need "$UI" 'function cfgProfileNameOK(name)'
need "$UI" 'id="cfgProfileModal"'
need "$UI" 'function cfgProfileOpen(mode)'
need "$UI" 'function cfgProfileSuggestedName()'
need "$UI" "return base + '-' + (n + 1);"
need "$UI" 'html:root:root:root .cfg-profile-actions button.danger'
need "$UI" '.header .hdr-cap > .badge, .header .hdr-cap > .hdr-vitals { font: 750 9.5px/1 var(--sans)'
need "$UI" 'function cfgProfileSelect(name)'
need "$UI" 'cfg-profile-row'
need "$UI" "'list-external '"
# Any-folder flow: the WebUI browser exports and imports through the validated path commands.
need "$UI" "' export-path '"
need "$UI" "' import-path '"
need "$UI" 'id="cfgFm"'
need "$UI" 'function cfgFmPathOK(p)'

need "$UI" "' restore '"
need "$UI" 'function cfgProfilePaintYield()'
need "$UI" "_cfgProfile.busy = true;"
need "$UI" "await cfgProfilePaintYield();"
need "$UI" "T('cfg_profile_apply_active','Applying saved configuration…')"
need "$UI" "T('cfg_profile_apply_wait','Please wait while ASB restores every saved setting. Do not close this window.')"
absent "$UI" 'cfgProfilePreview'
absent "$UI" 'cfg_profile_prepare_apply'
absent "$UI" "prompt(T('cfg_profile_name'"
absent "$UI" "confirm(T('cfg_profile_replace_q'"
absent "$UI" "confirm(T('cfg_profile_preview'"
need "$HELPER" 'EXPORT_ROOT="${ASB_PROFILE_EXPORT_ROOT:-/sdcard}"'
need "$HELPER" '_export_dir()'
need "$HELPER" 'downloads)'
need "$HELPER" 'documents)'
need "$HELPER" 'list-external)'
need "$HELPER" 'import-external)'
need "$HELPER" 'export-path)'
need "$HELPER" 'import-path)'
need "$HELPER" '_path_ok()'
need "$HELPER" '_migrate_legacy_external()'
need "$HELPER" 'asb_settings_backup.conf'

# Audio remains one top-level category. DSP is its first labelled subsection and Outputs its
# first card, not a second destination or duplicate renderer; locales keep their compact labels.
need "$UI" "const CFG_GROUP_SECTIONS = {"
need "$UI" "audio: ["
need "$UI" "titleKey:'cfg_audio_section_dsp'"
need "$UI" "keys:['dsp_outputs','dsp_ring','dsp_ring_vendor','dsp_loudness','dsp_bass','dsp_voice','dsp_width','dsp_clarity','dsp_rumble','dsp_compressor','dsp_headroom','dsp_true_peak','dsp_lookahead','dsp_dc_protect']"
need "$UI" 'function cfgRenderGroup(list, groupId)'
need "$UI" 'cfgRenderGroup(list, _cfgGroup);'
need "$UI" '.cfg-section-hint'

# Every profile/category/section/tweak now uses a deterministic inline SVG glyph instead of
# Android-dependent emoji. The map must cover all registered config keys, while the fallback
# remains semantic (`generic`) rather than a gear emoji.
need "$UI" 'const TECH_ICON_PATHS = {'
need "$UI" 'function techIcon(kind) {'
need "$UI" 'function renderStaticTechIcons() {'
need "$UI" 'data-tech-icon="smart"'
need "$UI" 'data-tech-icon="performance"'
need "$UI" 'data-tech-icon="stock"'
need "$UI" "ic.innerHTML = techIcon(g.icon);"
need "$UI" "ico.innerHTML = techIcon(section.icon);"
need "$UI" "ic.innerHTML = techIcon(CFG_ICONS[it.key] || 'generic');"
need "$UI" 'data-tech-icon="telegram"'
need "$UI" "const vendorPeriodActive = capSrc === 'vendor_clamp' || String(kv.cap_owner || '') === 'vendor';"
need "$UI" "const ownerSince = parseInt(kv.cap_owner_since || '0', 10);"
need "$UI" "T('lv_vendor_clamps', 'Vendor clamps')"
need "$UI" "fmt('cap_clamps_val', '{h}/h · {t} total', {h: c1h, t: cTot})"
absent "$UI" 'Кепы vendor: 1ч / всего'
need "$UI" "CAMERA_AGGRESSIVE:'camera_aggressive'"
need "$UI" "net_wifi_leave:'wifileave'"
need "$UI" 'grid-template-areas: "ico title" ". hint";'
need "$UI" '.cfg-section-title {'
need "$UI" 'min-height: 22px;'
need "$UI" '.tg-link-ico .tech-icon { width: 18px; height: 18px; }'

# Contextual sonic feedback is local WebAudio with the old click asset only as fallback. DSP
# gain/bass stay silent because they reconfigure the path through which a cue would play.
need "$UI" 'const UI_SONIC = {'
need "$UI" 'function uiSound(kind) {'
need "$UI" "uiSound('profile');"
need "$UI" "uiSound('capture');"
need "$UI" "tile.onclick = () => { uiSound('nav');"
need "$UI" "if (CFG_SILENT_KEYS.indexOf(key) < 0 && key.indexOf('dsp_eq_') !== 0) uiSound(cfgSoundKind(key, val));"
need "$UI" "const CFG_SILENT_KEYS = ['dsp_loudness','dsp_bass','dsp_voice','dsp_width','dsp_clarity','dsp_rumble','dsp_ring','dsp_ring_vendor','dsp_true_peak','dsp_lookahead','dsp_dc_protect'];"

python3 - "$UI" <<'PY'
import re, sys
text = open(sys.argv[1], encoding='utf-8').read()
audio = re.search(r'\n  audio: \[(.*?)\n  \],\n  battery:', text, re.S)
assert audio, 'audio section model missing'
section_order = re.findall(r"\{ id:'([^']+)'", audio.group(1))
assert section_order == ['dsp', 'playback', 'safety'], f'audio priority/order drifted: {section_order}'
dsp = re.search(r"\{ id:'dsp'.*?keys:\[([^]]+)\]", audio.group(1), re.S)
assert dsp, 'DSP section keys missing'
dsp_keys = re.findall(r"'([^']+)'", dsp.group(1))
assert dsp_keys == ['dsp_outputs','dsp_ring','dsp_ring_vendor','dsp_loudness','dsp_bass','dsp_voice','dsp_width','dsp_clarity','dsp_rumble','dsp_compressor','dsp_headroom','dsp_true_peak','dsp_lookahead','dsp_dc_protect'], f'DSP order drifted: {dsp_keys}'
items = set(re.findall(r"\{ key:'([^']+)'", text))
block = re.search(r'const CFG_ICONS = \{(.*?)\n\};', text, re.S)
assert block, 'CFG_ICONS block missing'
icons = re.findall(r"(?:^|,)\s*([A-Za-z0-9_]+):'([a-z_]+)'", block.group(1), re.M)
icon_keys = {k for k, _ in icons}
missing = sorted(items - icon_keys)
assert not missing, f'config keys without hi-tech icon kind: {missing}'
used_kinds = [kind for key, kind in icons if key in items]
assert len(used_kinds) == len(items), 'registered item map count drifted'
duplicates = sorted({kind for kind in used_kinds if used_kinds.count(kind) > 1})
assert not duplicates, f'visible tweak cards reuse glyph kinds: {duplicates}'
paths = re.search(r'const TECH_ICON_PATHS = \{(.*?)\n\};', text, re.S)
assert paths, 'TECH_ICON_PATHS block missing'
path_kinds = set(re.findall(r'^\s*([a-z_]+):', paths.group(1), re.M))
unknown = sorted(set(used_kinds) - path_kinds)
assert not unknown, f'visible tweak mappings miss SVG paths: {unknown}'
glyph = dict(re.findall(r"^\s*([a-z_0-9]+):\s*'([^']*)'", paths.group(1), re.M))
same = sorted({k for k, v in glyph.items() if list(glyph.values()).count(v) > 1})
assert not same, f'icon kinds share one identical SVG: {same}'
zy = glyph.get('zygisk_observer', '')
assert zy and zy != glyph.get('sun'), 'Zygisk icon missing or identical to the light-theme sun'
assert 'r="3"' not in zy and 'M12 3v3' not in zy and 'm5.6 5.6' not in zy, 'Zygisk icon still draws a dot with sun rays'
assert '19.8 7.3v9.4' in zy and 'h6l-6' in zy, 'Zygisk icon lost its hexagon-and-Z glyph'
assert not re.search(r"CFG_ICONS = \{[^}]*\\uD83|CFG_ICONS = \{[^}]*\\u26", block.group(0), re.S), 'emoji literal remains in CFG_ICONS'
print(f'PASS unique SVG icon coverage: {len(items)} config keys')
PY

# UV collector remains available to asbdiag but must not display ambiguous properties in WebUI.
need "$UV" 'asb_action" "diagnostics_only'
need "$UV" 'ASB does not own, write, validate, disable or revert external voltage policy'
absent "$UI" 'cfgUvCard'
absent "$UI" 'cfgLoadUvStatus'
absent "$UI" 'CFG_UV_HELPER'
absent "$UI" 'cfg_uv_'

# Profile labels remain localized in all supported UI locales. Removed UV card strings must not
# linger as dead UI surface translations.
python3 - "$ROOT" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1]) / 'webroot' / 'i18n'
keys = {'cfg_profile_save_short','cfg_profile_load_short','cfg_audio_section_playback','cfg_audio_section_playback_hint','cfg_audio_section_dsp','cfg_audio_section_dsp_hint','cfg_audio_section_safety','cfg_audio_section_safety_hint','lv_vendor_period','cap_period_active','cap_period_none','cap_period_none_tip','cap_period_just_now','cap_period_minutes','cap_period_hours_minutes','cap_period_tip'}
manager_keys = {'cfg_profile_manager_title','cfg_profile_save_copy','cfg_profile_open_copy','cfg_profile_location','cfg_profile_store_asb','cfg_profile_store_downloads','cfg_profile_store_documents','cfg_profile_save_action','cfg_profile_replace','cfg_profile_name_hint','cfg_profile_replace_ready','cfg_profile_keys','cfg_profile_apply','cfg_profile_apply_active','cfg_profile_apply_wait','cfg_profile_delete','cfg_profile_delete_confirm','cfg_profile_apply_hint','cfg_profile_export_err'}
reset_keys = {'cfg_reset_dialog_title','cfg_reset_dialog_copy','cfg_reset_all_title','cfg_reset_all_copy','cfg_reset_smart_title','cfg_reset_smart_copy','cfg_reset_confirm','cfg_reset_all_done','cfg_reset_all_fail'}
files = sorted(root.glob('*.json'))
assert len(files) == 13, f'expected 13 locale files, got {len(files)}'
for p in files:
    data = json.loads(p.read_text(encoding='utf-8'))
    missing = sorted(k for k in keys if not isinstance(data.get(k), str) or not data[k].strip())
    assert not missing, f'{p.name}: missing {missing}'
    stale = sorted(k for k in data if k.startswith('cfg_uv_'))
    assert not stale, f'{p.name}: stale UV card keys {stale}'
    missing_manager = sorted(k for k in manager_keys if not isinstance(data.get(k), str) or not data[k].strip())
    assert not missing_manager, f'{p.name}: missing manager keys {missing_manager}'
    if p.stem in {'en', 'ru'}:
        missing_reset = sorted(k for k in reset_keys if not isinstance(data.get(k), str) or not data[k].strip())
        assert not missing_reset, f'{p.name}: missing reset keys {missing_reset}'
print('PASS profile, Audio/DSP subsection locale keys and diagnostics-only UV boundary: 13 locales')
PY

echo 'PASS profile/UV package contract'
)

t_project_safety_hardening_contract() (
# Contract: cross-directory hardening must not regress into silent broad boot mutations.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL project safety hardening: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }
absent() { grep -Fq "$2" "$1" && fail "forbidden [$2] in $1" || true; }

UTILS="$ROOT/runtime/asb_utils.sh"
CORE="$ROOT/runtime/profile_core.sh"
POSTFS="$ROOT/post-fs-data.sh"
TWEAKS="$ROOT/runtime/asb_tweaks.sh"
SERVICE="$ROOT/service.sh"
AUDIO="$ROOT/runtime/asb_audio_apply.sh"
GUARD="$ROOT/runtime/asb_overlay_guard.sh"
ATTACH="$ROOT/src/DSP_AIDL/asb_dsp_attach.cpp"
NATIVE_BUILD="$ROOT/src/build_ndk_release.sh"
REL="$ROOT/.github/workflows/build-release.yml"
TEST="$ROOT/.github/workflows/build-test.yml"
ATTWF="$ROOT/.github/workflows/build-dsp-attach.yml"
WEB="$ROOT/webroot/index.html"
for f in "$UTILS" "$CORE" "$POSTFS" "$TWEAKS" "$SERVICE" "$AUDIO" "$GUARD" "$ATTACH" "$NATIVE_BUILD" "$REL" "$TEST" "$ATTWF" "$WEB"; do
  [ -f "$f" ] || fail "missing $f"
done
for f in "$UTILS" "$CORE" "$POSTFS" "$TWEAKS" "$SERVICE" "$AUDIO" "$GUARD"; do
  sh -n "$f" || fail "shell syntax $f"
done

# All independent feature readers fail closed for missing/unknown state.
need "$UTILS" '[ -r "$MODDIR/features.conf" ] || return 1'
need "$CORE" '[ -r "$MODDIR/features.conf" ] || return 1'
need "$POSTFS" '[ -r "$MODDIR/features.conf" ] || return 1'
need "$TWEAKS" '[ -r "$_ftf" ] || return 1'
need "$UTILS" 'asb_bt_policy_enabled()'
need "$UTILS" 'asb_audio_boot_policy_enabled()'
need "$POSTFS" 'asb_bt_policy_enabled()'

# Every early/framework automatic Bluetooth policy path is behind the same explicit opt-in.
need "$POSTFS" 'if asb_bt_policy_enabled && command -v asb_device_pack_allows'
need "$SERVICE" 'asb_bt_policy_enabled && apply_bt_runtime'
need "$SERVICE" 'if asb_bt_policy_enabled; then'

# AUDIO=1 exposes manual controls, but no longer triggers broad boot-time HAL policy/deletes.
need "$SERVICE" 'audio runtime: default ROM policy retained'
need "$SERVICE" 'asb_audio_boot_policy_enabled && [ -f "$MODDIR/runtime/asb_audio_apply.sh" ]'
need "$AUDIO" '/data/adb/asb/audio_user_policy_enabled'
need "$AUDIO" 'if [ "$_mode" = "boot" ]; then'
need "$AUDIO" 'boot restore, no audioserver restart'
absent "$SERVICE" 'resetprop -p --delete audio.hal.output.suspend.supported'

# A malformed ODM bind manifest blocks its own overlay instead of falling through to mount.
need "$POSTFS" 'runtime/asb_overlay_guard.sh'
need "$GUARD" 'vendor_overlay_blocked'
need "$GUARD" 'forbidden_target'
need "$GUARD" 'missing_payload'
need "$GUARD" 'invalid_xml_payload'
need "$GUARD" 'invalid_json_payload'

# The dedicated attacher workflow compiles current source and publishes auditable SHA-256
# provenance. Release/test keep the compatible prebuilt guard on functional source literals;
# an observability-only source marker must not make normal module builds unbuildable.
need "$ATTWF" 'SOURCE_SHA256='
need "$ATTWF" 'source_sha256=$SOURCE_SHA256'
need "$ATTWF" 'binary_sha256='
need "$ATTWF" 'asb_dsp_attach.provenance'
for _workflow in "$ATTWF" "$ROOT/.github/workflows/build-dsp-aidl.yml"; do
  need "$_workflow" 'asb_aosp_mutable.before'
  need "$_workflow" 'asb-aosp-changed-files.tsv'
  need "$_workflow" 'asb-aosp-buildfiles.after.sha256'
done
need "$NATIVE_BUILD" 'pushed gain_mb'
need "$NATIVE_BUILD" 'settings change'
need "$NATIVE_BUILD" 'attached to session'
absent "$ATTACH" 'kAsbAttachBuildId'
absent "$REL" 'ATT is stale for source marker'
absent "$TEST" 'ATT is stale for source marker'
for w in "$REL" "$TEST"; do
  need "$w" 'tests/asb_smart.sh'
  need "$w" 'tests/asb_features.sh'
  need "$w" 'tests/asb_ui.sh'
  need "$w" 'tests/asb_system.sh'
done

# Post-boot connectivity must be bounded and single-owner; Stock read-only telemetry must not
# create a three-second shell wakeup loop while a comparison page is open.
need "$SERVICE" 'wifi_reassert.lock'
need "$SERVICE" 'wait_path /sys/class/net/wlan0 10'
need "$SERVICE" 'while [ "$t" -lt 30 ]'
absent "$SERVICE" '[ $t -lt 120 ]'
need "$WEB" 'STOCK_TELEMETRY_MIN_INTERVAL_MS = 10000'
need "$WEB" 'if (!force && (now - _stockTelemetryLastMs) < STOCK_TELEMETRY_MIN_INTERVAL_MS) {'
need "$WEB" 'if (Object.keys(_stockTelemetryKv).length) paintStockLive(_stockTelemetryKv);'

echo 'PASS project safety hardening contract'
)

t_quick_restart_contract() (
# Contract: ASB never pretends to accelerate a full reboot. Quick restart must choose only
# a ROM-supported userspace reboot; it must not kill processes directly, persist boot
# properties, restart Zygote as an unsupported shortcut, or turn a refused request into a generic reboot.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
HELPER="$ROOT/runtime/asb_quick_restart.sh"
UI="$ROOT/webroot/index.html"
INSTALL="$ROOT/common/install.sh"
SERVICE="$ROOT/service.sh"
fail() { echo "FAIL quick restart contract: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }
absent() { ! grep -Fq "$2" "$1" || fail "unexpected [$2] in $1"; }
[ -f "$HELPER" ] || fail 'quick restart helper missing'

need "$HELPER" 'init.userspace_reboot.is_supported'
need "$HELPER" 'svc power reboot userspace'
need "$HELPER" 'sys.boot_completed'
absent "$HELPER" 'killall'
absent "$HELPER" 'ctl.restart zygote'
absent "$HELPER" 'sys.powerctl'
absent "$HELPER" 'persist.'
need "$UI" "const ASB_QUICK_RESTART = MD + '/runtime/asb_quick_restart.sh';"
need "$UI" "sh ' + shQuote(ASB_QUICK_RESTART) + ' status'"
need "$UI" "sh ' + shQuote(ASB_QUICK_RESTART) + ' restart'"
absent "$UI" 'setprop ctl.restart zygote 2>/dev/null || killall zygote'
need "$UI" 't_quick_explain'
need "$UI" 't_quick_unavailable'
need "$INSTALL" 'asb_quick_restart.sh'

# Applied user tweaks may use PackageManager/framework or cmd -w networking. They must not
# synchronously occupy the userspace-reboot startup path: service returns first, then a bounded
# post-boot worker reapplies them after boot_complete plus a settle window.
need "$SERVICE" 'post_boot_tweaks: begin'
need "$SERVICE" 'post_boot_tweaks: complete'
need "$SERVICE" 'post_boot_tweaks: skipped (boot completion timeout)'
need "$SERVICE" 'sleep 2'
_pb_line="$(grep -nF 'post_boot_tweaks: begin' "$SERVICE" | head -1 | cut -d: -f1)"
[ -n "$_pb_line" ] || fail 'post-boot stage marker missing'
for _helper in asb_gms_freeze.sh asb_gms_trim.sh asb_system_tweaks.sh asb_athena_apply.sh asb_net_offload.sh asb_doze_apply.sh asb_net_apply.sh; do
  _call_line="$(grep -nF "sh \"\$MODDIR/runtime/$_helper\"" "$SERVICE" | head -1 | cut -d: -f1)"
  [ -n "$_call_line" ] && [ "$_call_line" -gt "$_pb_line" ] || fail "$_helper is not deferred after boot completion"
done

# Aggressive BG_TRIM reaches PackageManager, app-standby buckets, cgroup UID lookups and
# vendor services. It previously ran before boot-completed and is therefore a plausible
# contributor to the measured 48-second OP15 service interval. Preserve its policy but run it
# only from the detached worker, after the same lifecycle gate as other framework work.
absent "$SERVICE" 'asb_feature_enabled BG_TRIM && apply_bg_trim_runtime'
_bg_line="$(grep -nF '    apply_bg_trim_runtime' "$SERVICE" | head -1 | cut -d: -f1)"
[ -n "$_bg_line" ] && [ "$_bg_line" -gt "$_pb_line" ] || fail 'BG_TRIM is not deferred after boot completion'
need "$SERVICE" 'asb_timeline_mark service_maintenance_complete'
need "$SERVICE" 'asb_timeline_mark service_cpu_deferred'
need "$SERVICE" 'asb_timeline_mark service_vm_deferred'
need "$SERVICE" 'asb_timeline_mark service_network_complete'
need "$SERVICE" 'asb_timeline_mark service_connectivity_complete'
need "$SERVICE" 'asb_timeline_mark service_media_kernel_deferred'
need "$SERVICE" 'asb_timeline_mark service_runtime_kernel_memory_deferred'
need "$SERVICE" 'asb_timeline_mark service_runtime_core_deferred'
need "$SERVICE" 'asb_timeline_mark service_dispatched'
# The first UI must not wait for cgroup readiness/retries, direct profile caps,
# VM/kernel/DSP/ZRAM writes or WALT delayed reassertion. Stock/vendor policy is
# retained until the lifecycle-gated core worker applies the same ASB policy.
absent "$SERVICE" 'wait_path /dev/cpuset/background/cpus 8'
absent "$SERVICE" 'wait_path /dev/cpuctl/top-app 8'
absent "$SERVICE" '( sleep 5; asb_load_profile; apply_walt_boost; apply_walt_live )'
need "$SERVICE" 'asb_timeline_mark post_boot_core_policy_begin'
need "$SERVICE" 'asb_timeline_mark post_boot_core_policy_complete'
need "$SERVICE" 'asb_apply_deferred_core_boot() {'
_core_def_line="$(grep -nF 'asb_apply_deferred_core_boot() {' "$SERVICE" | head -1 | cut -d: -f1)"
[ -n "$_core_def_line" ] || fail 'deferred core definition missing'
# `apply_runtime_profile_now` remains a callable manual profile-switch helper and is
# intentionally defined before this function. Its body is not an initial boot call.
# Guard actual initial-path scheduling by requiring the explicit deferred markers and
# forbidding the previous direct early invocations/settle task below.
absent "$SERVICE" 'asb_feature_enabled CPU && apply_cpugov_hints'
absent "$SERVICE" 'asb_timeline_mark service_cpu_complete'
absent "$SERVICE" 'asb_timeline_mark service_vm_complete'
absent "$SERVICE" 'asb_timeline_mark service_media_kernel_complete'
absent "$SERVICE" 'asb_timeline_mark service_runtime_kernel_memory_complete'
_core_line="$(grep -nF 'asb_timeline_mark post_boot_core_policy_begin' "$SERVICE" | head -1 | cut -d: -f1)"
_core_call_line="$(grep -nF '  asb_apply_deferred_core_boot' "$SERVICE" | tail -1 | cut -d: -f1)"
[ -n "$_core_line" ] && [ -n "$_core_call_line" ] && [ "$_core_call_line" -gt "$_core_line" ] && [ "$_core_line" -gt "$_pb_line" ] || fail 'deferred core policy is not boot-complete gated'
need "$SERVICE" 'asb_timeline_mark post_boot_bgtrim_begin'
need "$SERVICE" 'asb_timeline_mark post_boot_bgtrim_complete'
# test39: a CPH2691 timeline had 63 s between the audio restore and post_boot_bgtrim_begin with
# nothing stamped in between - each of the three owners there gets a begin/complete pair, in order.
awk '
  /asb_timeline_mark post_boot_audio_user_policy_complete/ { a = NR }
  /asb_timeline_mark post_boot_gms_freeze_begin/ { fb = NR }
  /sh "\$MODDIR\/runtime\/asb_gms_freeze.sh" >\/dev\/null 2>&1/ { f = NR }
  /asb_timeline_mark post_boot_gms_freeze_complete/ { fc = NR }
  /asb_timeline_mark post_boot_gms_trim_begin/ { tb = NR }
  /sh "\$MODDIR\/runtime\/asb_gms_trim.sh" >\/dev\/null 2>&1/ { t = NR }
  /asb_timeline_mark post_boot_gms_trim_complete/ { tc = NR }
  /asb_timeline_mark post_boot_system_tweaks_begin/ { sb = NR }
  /sh "\$MODDIR\/runtime\/asb_system_tweaks.sh" >\/dev\/null 2>&1/ { s = NR }
  /asb_timeline_mark post_boot_system_tweaks_complete/ { sc = NR }
  /asb_timeline_mark post_boot_bgtrim_begin/ { b = NR }
  END { exit !(a && a < fb && fb < f && f < fc && fc < tb && tb < t && t < tc && tc < sb && sb < s && s < sc && sc < b) }
' "$SERVICE" || fail 'gms freeze/gms trim/system tweaks are not each stamped begin/complete between the audio restore and BG_TRIM'
need "$SERVICE" 'ASB_TIMELINE_ENABLED=1'
absent "$SERVICE" 'ASB_TIMELINE_DEBUG'
absent "$SERVICE" '_asb_timeline_seq'

# Wi-Fi readiness can wait for wlan0/operstate (10 + 15 seconds), with a separate link
# reassertion that can wait longer. The OP15 timeline measured 19 seconds in that stage before
# boot completion, so all initial Wi-Fi/GPS/qdisc actions must be owned by post-boot worker.
need "$SERVICE" 'asb_timeline_mark post_boot_connectivity_begin'
need "$SERVICE" 'asb_timeline_mark post_boot_connectivity_complete'
_conn_line="$(grep -nF 'asb_timeline_mark post_boot_connectivity_begin' "$SERVICE" | head -1 | cut -d: -f1)"
[ -n "$_conn_line" ] && [ "$_conn_line" -gt "$_pb_line" ] || fail 'post-boot connectivity marker is not lifecycle-gated'
for _connect_call in \
  '    asb_wifi_cc_heal' \
  '    apply_wifi_settings' \
  '    apply_wifi_country' \
  '    apply_wlan0_txqlen' \
  '    apply_wlan0_qdisc' \
  '    apply_wifi_pm' \
  '    apply_wifi_dtim' \
  '    apply_mobile_qdisc' \
  '    apply_net_steering' \
  '  asb_feature_enabled GPS && apply_gps_hygiene' \
  '    ( asb_wifi_link_reassert ) >/dev/null 2>&1 &'; do
  _connect_line="$(grep -nF "$_connect_call" "$SERVICE" | head -1 | cut -d: -f1)"
  [ -n "$_connect_line" ] && [ "$_connect_line" -gt "$_conn_line" ] || fail "connectivity call not deferred: $_connect_call"
done
need "$SERVICE" 'asb_wifi_link_reassert() {'
need "$SERVICE" 'never launched during the init/service startup path'

# Runtime framework operations are distinct from early kernel/ZRAM writes. On the OP15 they
# occupied the residual 11-second runtime segment, so settings, DeviceIdle, tracking and
# nonessential-service operations must execute only in the post-boot worker.
need "$SERVICE" 'asb_timeline_mark service_runtime_kernel_memory_deferred'
need "$SERVICE" 'asb_timeline_mark service_runtime_framework_deferred'
need "$SERVICE" 'asb_timeline_mark post_boot_runtime_framework_begin'
need "$SERVICE" 'asb_timeline_mark post_boot_runtime_framework_complete'
_runtime_line="$(grep -nF 'asb_timeline_mark post_boot_runtime_framework_begin' "$SERVICE" | head -1 | cut -d: -f1)"
[ -n "$_runtime_line" ] && [ "$_runtime_line" -gt "$_conn_line" ] || fail 'runtime framework marker is not post-boot'
for _runtime_call in \
  '    apply_bt_settings' \
  '    apply_bt_codec_policy' \
  '    apply_bt_volume_behavior' \
  '    apply_bt_audio_hygiene' \
  '  asb_feature_enabled LOG && apply_tracking_block' \
  '  asb_feature_enabled VM && apply_doze' \
  '  asb_feature_enabled VM && apply_network_stats_poll' \
  '  apply_extra_settings' \
  '  asb_stop_nonessential_services'; do
  # `apply_runtime_profile_now` deliberately retains a callable runtime Doze apply for
  # manual profile changes after boot. Select the last occurrence, which is the boot worker
  # invocation guarded by post_boot_runtime_framework_begin.
  _runtime_call_line="$(grep -nF "$_runtime_call" "$SERVICE" | tail -1 | cut -d: -f1)"
  [ -n "$_runtime_call_line" ] && [ "$_runtime_call_line" -gt "$_runtime_line" ] || fail "runtime framework call not deferred: $_runtime_call"
done
absent "$SERVICE" 'asb_feature_enabled BT && apply_bt_settings'
absent "$SERVICE" 'asb_feature_enabled BT && apply_bt_codec_policy'
absent "$SERVICE" 'asb_feature_enabled BT && apply_bt_volume_behavior'
absent "$SERVICE" 'asb_feature_enabled BT && apply_bt_audio_hygiene'
need "$SERVICE" 'asb_stop_nonessential_services() {'

python3 - "$ROOT" <<'PY'
import json, sys
from pathlib import Path
keys = {'t_quick_explain','t_quick_confirm','t_quick_going','t_quick_unavailable'}
root = Path(sys.argv[1]) / 'webroot' / 'i18n'
files = sorted(root.glob('*.json'))
assert len(files) == 13, f'expected 13 locale files, got {len(files)}'
for path in files:
    data = json.loads(path.read_text(encoding='utf-8'))
    missing = sorted(k for k in keys if not isinstance(data.get(k), str) or not data[k].strip())
    assert not missing, f'{path.name}: missing {missing}'
print('PASS quick restart locale keys: 13 locales')
PY

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/bin"
cat > "$TMP/bin/getprop" <<'EOF'
#!/bin/sh
case "$1" in
  sys.boot_completed) printf '%s\n' "${ASB_TEST_BOOT:-1}" ;;
  init.userspace_reboot.is_supported) printf '%s\n' "${ASB_TEST_USERSPACE:-0}" ;;
  *) printf '\n' ;;
esac
EOF
cat > "$TMP/bin/svc" <<'EOF'
#!/bin/sh
printf 'svc:%s\n' "$*" >> "$ASB_TEST_LOG"
exit "${ASB_TEST_SVC_RC:-0}"
EOF
cat > "$TMP/bin/setprop" <<'EOF'
#!/bin/sh
printf 'setprop:%s\n' "$*" >> "$ASB_TEST_LOG"
exit "${ASB_TEST_SETPROP_RC:-0}"
EOF
chmod 0755 "$TMP/bin/getprop" "$TMP/bin/svc" "$TMP/bin/setprop"

run_helper() {
  PATH="$TMP/bin:$PATH" \
  ASB_TEST_LOG="$TMP/calls.log" \
  ASB_TEST_BOOT="${1:-1}" \
  ASB_TEST_USERSPACE="${2:-0}" \
  sh "$HELPER" "${3:-status}"
}

out="$(run_helper 1 1 status)"
[ "$out" = 'mode=userspace reason=init_supported' ] || fail "userspace status: $out"
: > "$TMP/calls.log"
out="$(run_helper 1 1 restart)"
[ "$out" = $'mode=userspace reason=init_supported\nrequested=userspace' ] || fail "userspace restart: $out"
grep -qx 'svc:power reboot userspace' "$TMP/calls.log" || fail 'userspace request not issued exactly once'
! grep -q '^setprop:' "$TMP/calls.log" || fail 'userspace path must not restart zygote'

: > "$TMP/calls.log"
if run_helper 1 0 status >/tmp/asb_quick_restart_nosupport.out 2>&1; then
  fail 'quick restart accepted without init userspace capability'
else
  rc=$?
  [ "$rc" -eq 3 ] || fail "userspace-not-supported exit=$rc"
fi
grep -qx 'mode=unavailable reason=userspace_not_supported' /tmp/asb_quick_restart_nosupport.out || fail 'userspace-not-supported verdict missing'
[ ! -s "$TMP/calls.log" ] || fail 'unsupported path issued a restart command'

: > "$TMP/calls.log"
if run_helper 0 1 status >/tmp/asb_quick_restart_unavailable.out 2>&1; then
  fail 'quick restart accepted before boot complete'
else
  rc=$?
  [ "$rc" -eq 3 ] || fail "boot-not-complete exit=$rc"
fi
grep -qx 'mode=unavailable reason=boot_not_completed' /tmp/asb_quick_restart_unavailable.out || fail 'boot-not-complete verdict missing'
[ ! -s "$TMP/calls.log" ] || fail 'unavailable path issued a restart command'

rm -f /tmp/asb_quick_restart_unavailable.out /tmp/asb_quick_restart_nosupport.out

echo 'PASS quick restart capability and no-destructive-fallback contract'
)

t_release_package_tool_contract() (
# Release ZIP contract: tools/ is intentionally excluded from the module package,
# then the tools named in tools/release_tools.list are copied back. That manifest is
# the single source of truth for BOTH sides: the workflow ships from it and the
# installer's whitelist prune keeps exactly what it names. Every tool required by
# the ZIP validator must therefore be in the manifest, the manifest may name only
# files that exist, and the installer's inline fallback must match the manifest.
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
WF="$ROOT/.github/workflows/build-release.yml"
MF="$ROOT/tools/release_tools.list"
INSTALL="$ROOT/common/install.sh"

[ -f "$WF" ] || { echo "FAIL: release workflow missing: $WF" >&2; exit 1; }
[ -f "$MF" ] || { echo "FAIL: release tools manifest missing: $MF" >&2; exit 1; }
grep -Fq -- "--exclude 'tools'" "$WF" || {
  echo "FAIL: test assumes wholesale tools exclusion is present" >&2
  exit 1
}

# The manifest is the package step's list: names only, no comments, no paths.
MANIFEST_NAMES="$(sed 's/#.*//; s/[ \t\r]//g; /^$/d' "$MF" | sort -u)"
[ -n "$MANIFEST_NAMES" ] || { echo "FAIL: release_tools.list is empty" >&2; exit 1; }
printf '%s\n' "$MANIFEST_NAMES" | grep '/' >/dev/null && {
  echo "FAIL: release_tools.list must hold bare top-level names, no paths" >&2
  exit 1
}
for name in $MANIFEST_NAMES; do
  [ -f "$ROOT/tools/$name" ] || {
    echo "FAIL: release_tools.list names missing source: tools/$name" >&2
    exit 1
  }
done

# The workflow copy-back must read the manifest (not its own inline list).
grep -Fq 'done < tools/release_tools.list' "$WF" || {
  echo "FAIL: Package RELEASE zip does not copy tools back from tools/release_tools.list" >&2
  exit 1
}
# And the manifest itself must be in the package, so the on-device installer reads
# the real list instead of its inline fallback.
grep -Fq 'install -m 0644 tools/release_tools.list' "$WF" || {
  echo "FAIL: Package RELEASE zip does not ship tools/release_tools.list" >&2
  exit 1
}

# Every tools/... entry in Validate RELEASE zip must be covered: top-level names by
# the manifest, logkit names by the logkit copy-back loop.
REQUIRED_TOOLS="$(sed -n '/for required in \\/,/webroot\/index.html"; do/p' "$WF" \
  | grep -oE '"tools/[A-Za-z0-9_./-]+"' \
  | tr -d '"' \
  | sort -u)"
[ -n "$REQUIRED_TOOLS" ] || {
  echo "FAIL: no tools paths found in release ZIP required-file contract" >&2
  exit 1
}
for path in $REQUIRED_TOOLS; do
  name="${path#tools/}"
  case "$name" in
    logkit/*)
      base="${name#logkit/}"
      grep -Fq -- 'tools/logkit/$_t' "$WF" || {
        echo "FAIL: release ZIP requires $path but the logkit copy-back loop is gone" >&2
        exit 1
      }
      [ -f "$ROOT/$path" ] || {
        echo "FAIL: release ZIP requires missing source file: $path" >&2
        exit 1
      }
      ;;
    release_tools.list)
      : # shipped by the manifest loop itself, checked above
      ;;
    *)
      printf '%s\n' "$MANIFEST_NAMES" | grep -xF "$name" >/dev/null || {
        echo "FAIL: release ZIP requires $path but release_tools.list does not name it" >&2
        exit 1
      }
      ;;
  esac
done

# Installer side: the prune must read the manifest, and the inline fallback heredoc
# must list exactly the manifest's names - a stale fallback is the drift this whole
# contract exists to prevent.
grep -Fq '_rt_list="$MODPATH/tools/release_tools.list"' "$INSTALL" || {
  echo "FAIL: install.sh tools prune does not read tools/release_tools.list" >&2
  exit 1
}
FALLBACK="$(sed -n "/<<'EOF'/,/^EOF\$/p" "$INSTALL" | sed '1d; $d' | sed 's/[ \t\r]//g; /^$/d' | sort -u)"
[ -n "$FALLBACK" ] || {
  echo "FAIL: install.sh has no inline fallback list for the tools prune" >&2
  exit 1
}
if [ "$FALLBACK" != "$MANIFEST_NAMES" ]; then
  echo "FAIL: install.sh fallback whitelist and tools/release_tools.list disagree:" >&2
  diff <(printf '%s\n' "$MANIFEST_NAMES") <(printf '%s\n' "$FALLBACK") >&2 || true
  exit 1
fi

printf 'PASS: %s manifest tools shipped and kept; %s release-required tools covered; installer fallback matches\n' \
  "$(printf '%s\n' "$MANIFEST_NAMES" | wc -l | tr -d ' ')" \
  "$(printf '%s\n' "$REQUIRED_TOOLS" | wc -l | tr -d ' ')"
)

t_reversible_settings_contract() (
# Contract: user-visible framework settings written by ASB must retain their original namespace/value.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
BASE="$ROOT/runtime/asb_baseline.sh"
AUDIO="$ROOT/runtime/asb_audio_apply.sh"
BLUR="$ROOT/runtime/asb_blur_apply.sh"
HAPTICS="$ROOT/runtime/asb_haptics_apply.sh"
NET="$ROOT/runtime/asb_net_apply.sh"
INSTALL="$ROOT/common/install.sh"
UNINSTALL="$ROOT/uninstall.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL reversible settings: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }

mkdir -p "$TMP/bin"
cat > "$TMP/bin/settings" <<'EOF_SETTINGS'
#!/bin/sh
DB="${ASB_FAKE_SETTINGS_DB:?}"
case "${1:-}" in
  get)
    awk -F'|' -v ns="$2" -v key="$3" '$1==ns && $2==key {print $3; found=1; exit} END{if(!found) print "null"}' "$DB"
    ;;
  put)
    tmp="$DB.tmp.$$"
    awk -F'|' -v ns="$2" -v key="$3" '!($1==ns && $2==key)' "$DB" > "$tmp"
    printf '%s|%s|%s\n' "$2" "$3" "$4" >> "$tmp"
    mv -f "$tmp" "$DB"
    ;;
  delete)
    tmp="$DB.tmp.$$"
    awk -F'|' -v ns="$2" -v key="$3" '!($1==ns && $2==key)' "$DB" > "$tmp"
    mv -f "$tmp" "$DB"
    ;;
  *) exit 2 ;;
esac
EOF_SETTINGS
chmod 0755 "$TMP/bin/settings"
cat > "$TMP/settings.db" <<'EOF_DB'
global|bluetooth_a2dp_offload_enabled|before-offload
global|bluetooth_disable_absolute_volume|before-absvol-global
secure|bluetooth_disable_absolute_volume|before-absvol-secure
global|disable_window_blurs|before-blur
system|haptic_feedback_enabled|before-haptic-enabled
system|haptic_feedback_intensity|before-haptic-intensity
global|wifi_scan_throttle_enabled|before-scan
EOF_DB
cp "$TMP/settings.db" "$TMP/original-settings.db"

PATH="$TMP/bin:$PATH"
export PATH ASB_FAKE_SETTINGS_DB="$TMP/settings.db" ASB_BASELINE="$TMP/baseline.txt" MODDIR="$ROOT"
. "$BASE"

# These are the seven audit keys and namespaces. A later ASB write must not replace the first
# captured original, then targeted and complete restore must replay that original exactly.
while IFS='|' read -r ns key before; do
  asb_settings_put "$ns" "$key" "asb-${key}"
  grep -Fqx "settings|$ns|$key|$before" "$ASB_BASELINE" || fail "baseline did not capture $ns/$key"
  asb_settings_put "$ns" "$key" "asb-second-${key}"
  [ "$(grep -Fxc "settings|$ns|$key|$before" "$ASB_BASELINE")" = 1 ] || fail "baseline duplicated $ns/$key"
done < "$TMP/original-settings.db"

asb_baseline_restore_setting global disable_window_blurs || fail 'targeted blur baseline restore failed'
[ "$(settings get global disable_window_blurs)" = before-blur ] || fail 'targeted blur baseline restored wrong value'
asb_baseline_replay
while IFS='|' read -r ns key before; do
  [ "$(settings get "$ns" "$key")" = "$before" ] || fail "full baseline replay restored wrong $ns/$key"
done <<'EOF_EXPECTED'
global|bluetooth_a2dp_offload_enabled|before-offload
global|bluetooth_disable_absolute_volume|before-absvol-global
secure|bluetooth_disable_absolute_volume|before-absvol-secure
global|disable_window_blurs|before-blur
system|haptic_feedback_enabled|before-haptic-enabled
system|haptic_feedback_intensity|before-haptic-intensity
global|wifi_scan_throttle_enabled|before-scan
EOF_EXPECTED

need "$AUDIO" 'runtime/asb_baseline.sh'
need "$AUDIO" '_asb_setting_put global bluetooth_a2dp_offload_enabled'
need "$AUDIO" '_asb_setting_put global bluetooth_disable_absolute_volume'
need "$AUDIO" '_asb_setting_put secure bluetooth_disable_absolute_volume'
need "$BLUR" 'runtime/asb_baseline.sh'
need "$BLUR" 'asb_baseline_restore_setting global disable_window_blurs'
need "$NET" 'runtime/asb_baseline.sh'
# The scan-throttle rungs write the boolean and the interval together; rung 2 must write
# 1/300000, never the rung number itself into the boolean key.
need "$NET" '_wt_write 1 300000'
need "$NET" '_asb_setting_put global wifi_scan_throttle_enabled "$1"'
need "$HAPTICS" 'runtime/asb_baseline.sh'
need "$HAPTICS" '_asb_setting_put system haptic_feedback_enabled 1'
need "$HAPTICS" '_asb_setting_put system haptic_feedback_intensity'
need "$INSTALL" '_asb_install_setting_put global disable_window_blurs 1'
! grep -Fq 'settings put global disable_window_blurs' "$INSTALL" || fail 'installer still writes blur stock without baseline-aware helper'
need "$UNINSTALL" '*/haptics_baseline.conf) _restore_ns=system'

echo 'PASS reversible settings baseline contract (7 audited keys and haptics namespace)'
)

t_profile_capture_serialization() (
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
export ASB_PROFILE_BASELINE="$work/ledger"
printf '77\n' > "$work/node"
{
  printf '%s\n' '#include <stdio.h>' '#include <fcntl.h>' '#include <unistd.h>' '#include <string.h>'
  sed -n '/^#include <sys\/file.h>/,/^\/\* Absolute floor/{ /^\/\* Absolute floor/!p; }' "$ROOT/src/asb_writer.h"
  echo 'int main(int argc, char **argv) { if (argc != 2) return 2; writer_profile_baseline_record_path(argv[1]); return 0; }'
} > "$work/writer.c"
cc -DASB_PROFILE_BASELINE_PATH=\""$ASB_PROFILE_BASELINE"\" "$work/writer.c" -o "$work/writer"
exec 8>>"$ASB_PROFILE_BASELINE.lock"; flock -x 8
"$work/writer" "$work/node" 8>&- & native=$!
sh -c '. "$1"; asb_profile_baseline_capture_path "$2"' sh "$ROOT/runtime/asb_baseline.sh" "$work/node" 8>&- & shell=$!
flock -u 8; wait "$native"; wait "$shell"
[ "$(cat "$ASB_PROFILE_BASELINE")" = "path|$work/node|77" ]
printf '11\n' > "$work/node"
. "$ROOT/runtime/asb_baseline.sh"
asb_profile_baseline_restore
[ "$(cat "$work/node")" = 77 ]
)
t_stock_switch_fast_runtime() (
# Runtime (fix177): choosing Stock returns at once; the settings part of the profile ledger is
# put back by a background pass that a newer profile stops between keys.
#
# Owner (fix176, Smart -> Stock): "Stock selected - restoring ROM baseline..." for about 30 s
# with the phone frozen and the Smart and Stock cards both half lit. apply_profile.sh ran the
# whole ledger in the WebUI's root call, and every setting in it is a `settings` process. The
# REAL asb_profile_baseline_restore runs here on a stub `settings`; the direct path and the
# background pass are pinned in apply_profile.sh and asb_stock_policy.sh.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL stock switch fast: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/mod/runtime"
cp "$ROOT/runtime/asb_baseline.sh" "$T/mod/runtime/"
cat > "$T/bin/settings" <<'SETTINGS'
#!/bin/sh
key="$SLOG.$2.$3"
case "$1" in
  get) if [ -f "$key" ]; then cat "$key"; else echo null; fi ;;
  put) echo "$*" >> "$SLOG"; printf '%s' "$4" > "$key" ;;
  delete) echo "$*" >> "$SLOG"; rm -f "$key" ;;
esac
SETTINGS
chmod +x "$T/bin/settings"
echo 1996800 > "$T/cpu_max"; echo 100 > "$T/swappiness"
mk() {
  printf 'path|%s|3628800\npath|%s|60\nsetting|global:a|1\nsetting|global:b|\nsetting|system:c|x\n' \
    "$T/cpu_max" "$T/swappiness" > "$T/pb"
  : > "$T/slog"
}
cat > "$T/run.sh" <<EOF
MODDIR="$T/mod"; ASB_PROFILE_BASELINE="$T/pb"; ASB_BASELINE="$T/b.txt"; PATH="$T/bin:\$PATH"; SLOG="$T/slog"
export SLOG
. "$T/mod/runtime/asb_baseline.sh"
EOF
mk
sh -c ". '$T/run.sh'; asb_profile_baseline_restore path" || fail "path pass failed"
[ "$(cat "$T/cpu_max")" = 3628800 ] && [ "$(cat "$T/swappiness")" = 60 ] || fail "sysfs values not restored by the immediate pass"
[ -s "$T/slog" ] && fail "the immediate pass started settings: $(cat "$T/slog")"
[ -f "$T/pb" ] || fail "the immediate pass dropped the ledger the background pass needs"
[ "$(sh -c ". '$T/run.sh'; asb_profile_baseline_pending_settings")" = 3 ] || fail "pending count"
# Superseded after the first key: stops, keeps the ledger with the original values.
cat >> "$T/run.sh" <<'EOF'
_n=0; guard() { _n=$((_n + 1)); [ "$_n" -le 1 ]; }
EOF
rc=0; sh -c ". '$T/run.sh'; ASB_PB_GUARD=guard asb_profile_baseline_restore setting" || rc=$?
[ "$rc" = 2 ] || fail "a superseded pass did not say so (rc=$rc)"
[ "$(wc -l < "$T/slog")" = 1 ] || fail "a superseded pass went on: $(cat "$T/slog")"
grep -q '^setting|global:b|$' "$T/pb" || fail "the ledger lost the original values"
# Completed: every setting back, an unset one deleted, the ledger gone.
: > "$T/slog"
sh -c ". '$T/run.sh'; asb_profile_baseline_restore setting" || fail "settings pass failed"
[ "$(tr '\n' ';' < "$T/slog")" = 'put global a 1;delete global b;put system c x;' ] || fail "settings restored: $(cat "$T/slog")"
[ -f "$T/pb" ] && fail "ledger kept after a complete pass"
# A missing node must survive a partial restore, and a new process can retry it.
printf 'path|%s|11\npath|%s|22\n' "$T/cpu_max" "$T/missing" > "$T/pb"
if sh -c ". '$T/run.sh'; asb_profile_baseline_restore path"; then fail "partial restore reported success"; fi
[ "$(cat "$T/pb")" = "path|$T/missing|22" ] || fail "wrong retry ledger"
[ "$(sh -c ". '$T/run.sh'; asb_profile_baseline_pending_settings")" = 0 ] || fail "duplicate zero count"
: > "$T/missing"
sh -c ". '$T/run.sh'; asb_profile_baseline_restore path" || fail "retry failed"
[ "$(cat "$T/missing")" = 22 ] && [ ! -e "$T/pb" ] || fail "retry lost baseline"
if sh -c ". '$T/run.sh'; settings() { return 1; }; asb_profile_baseline_capture_setting global sample"; then fail "captured failed settings read"; fi
[ ! -e "$T/pb" ] || fail "failed read created a ledger"
# The full transaction (boot, worker) is unchanged: everything, in one pass.
mk
sh -c ". '$T/run.sh'; asb_profile_baseline_restore" || fail "full pass"
[ "$(wc -l < "$T/slog")" = 3 ] && [ ! -f "$T/pb" ] || fail "full restore"

python3 - "$ROOT/apply_profile.sh" "$ROOT/runtime/asb_stock_policy.sh" "$ROOT/webroot/index.html" <<'P' || fail "wiring"
import sys
ap, sp, ui = (open(p, encoding='utf-8').read() for p in sys.argv[1:4])
q = ap[ap.index('quick_return_or_spawn() {'):ap.index('run_worker() {')]
st = q[q.index('if [ "$PROFILE" = "stock" ]; then'):q.index('exit 0')]
assert 'asb_stock_enter_fast' in st and 'spawn_stock_finish' in st, 'direct Stock path not split'
assert st.index('asb_stock_enter_fast') < st.index('spawn_stock_finish'), 'background pass scheduled before the immediate part'
assert 'spawn_worker' not in st, 'Stock spawns the ordinary worker'
f = sp[sp.index('asb_stock_enter_fast() {'):sp.index('asb_stock_finish() {')]
assert 'asb_profile_baseline_restore path' in f, 'immediate part does not restore sysfs'
assert 'settings' not in f.replace('settings follow', ''), 'immediate part starts settings'
assert 'asb_net_apply' not in f, 'immediate part runs the network applier'
g = sp[sp.index('asb_stock_finish() {'):sp.index('asb_stock_leave() {')]
assert 'asb_profile_baseline_restore setting || return $?' in g, 'background pass ignores supersede'
assert g.index('asb_profile_baseline_restore setting') < g.index('asb_net_apply.sh'), 'network re-applied before the restore'
r = ap[ap.index('run_stock_finish() {'):ap.index('quick_return_or_spawn() {')]
assert 'ASB_PB_GUARD=profile_epoch_current' in r, 'background pass not epoch-guarded'
assert "trap 'profile_worker_unlock; exit 0' HUP INT TERM" in r, 'a killed pass would go on restoring'
assert 'profile_worker_lock' in r, 'background pass does not hold the apply lock'
assert '[ "$MODE" = "stock_finish" ] && run_stock_finish' in ap
assert 'nohup /system/bin/sh "$MODDIR/apply_profile.sh" --stock-finish' in ap and '</dev/null >/dev/null 2>&1 &' in ap, 'background pass not detached'
P
echo "PASS stock switch fast: Stock returns after the sysfs restore, the settings follow in an epoch-guarded background pass"
)

t_bg_trim_level_boot_runtime() (
# test11 (log of 23.12): the boot pass read a variable nobody set, so "off" and "aggressive" ran
# as "safe" after every reboot. The REAL function runs over a config file with stubs around it.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/config"; MODDIR="$T"; unset BG_TRIM_LEVEL
fail() { echo "FAIL bg trim level: $1" >&2; exit 1; }
sed -n '/^apply_bg_trim_runtime() {/,/^}/p' "$ROOT/service.sh" | sed "s#/data/adb/asb/#$T/#g" > "$T/f.sh"
grep -q '^}' "$T/f.sh" || fail 'function not found'
. "$T/f.sh"
am() { :; }; pm() { :; }
asb_bg_bucket_restore() { echo restore >> "$T/c"; }
asb_bg_trim_apply_buckets() { echo buckets >> "$T/c"; }
asb_bg_trim_apply_memcg() { echo "memcg=$_bg_level" >> "$T/c"; }
asb_bg_trim_periodic() { echo periodic >> "$T/c"; }
asb_log() { echo "$*" >> "$T/log"; }
want() { : > "$T/c"; printf '%s\n' "$1" > "$T/config/governor.conf"; apply_bg_trim_runtime
  got="$(tr '\n' ' ' < "$T/c")"; [ "$got" = "$2" ] || fail "[$1] ran: $got"; }
want 'BG_TRIM_LEVEL=off' 'restore '
want 'BG_TRIM_LEVEL=safe' 'buckets memcg=safe '
want 'BG_TRIM_LEVEL=aggressive' 'buckets memcg=aggressive periodic '
want 'BG_TRIM_LEVEL = x' 'buckets memcg=safe '
want 'other=1' 'buckets memcg=safe '
echo 'PASS bg trim level: the boot pass follows the setting (off hands the buckets back, aggressive adds the 6 h pass), anything else is safe'
)

t_stock_profile_contract() (
# Contract: Stock is an explicit, persistent no-intervention profile. It must never silently
# become Balanced, restart the native governor, or move the three-button debug support rail.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
UI="$ROOT/webroot/index.html"
INSTALL="$ROOT/common/install.sh"
SERVICE="$ROOT/service.sh"
APPLY="$ROOT/apply_profile.sh"
CORE="$ROOT/runtime/profile_core.sh"
UTILS="$ROOT/runtime/asb_utils.sh"
STOCK="$ROOT/runtime/asb_stock_policy.sh"
BASELINE="$ROOT/runtime/asb_baseline.sh"
WATCHDOG="$ROOT/runtime/asb_watchdog.sh"
RECONCILE="$ROOT/runtime/asb_reconcile.sh"
EFFECTIVE="$ROOT/tools/asb_effective_policy.sh"
fail() { echo "FAIL stock profile contract: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }
need_count() { _n="$(grep -Fc "$2" "$1" || true)"; [ "$_n" = "$3" ] || fail "expected $3 occurrences of [$2] in $1, got $_n"; }

for f in "$UI" "$INSTALL" "$SERVICE" "$APPLY" "$CORE" "$UTILS" "$STOCK" "$BASELINE" "$WATCHDOG" "$RECONCILE" "$EFFECTIVE"; do
  [ -f "$f" ] || fail "missing source $f"
done
for f in "$INSTALL" "$SERVICE" "$APPLY" "$CORE" "$UTILS" "$STOCK" "$BASELINE" "$WATCHDOG" "$RECONCILE" "$EFFECTIVE"; do
  sh -n "$f" || fail "shell syntax $f"
done

# Backend: Stock stops/refrains from starting only ASB profile policy, releases ASB leases and
# does not ask the native daemon to interpret an unsupported profile:stock command.
need "$STOCK" 'asb_stock_enter()'
need "$STOCK" 'asb_stock_stop_governor'
need "$STOCK" 'asb_stock_release_profile_leases'
need "$STOCK" 'cpu_cap gpu_cap uclamp_max cpuset_fg'
need "$STOCK" 'asb_stock_restore_profile_runtime'
need "$STOCK" 'asb_profile_baseline_restore'
need "$STOCK" 'profile-owned baseline restored'
need "$BASELINE" 'ASB_PROFILE_BASELINE='
need "$BASELINE" 'asb_profile_baseline_capture_path()'
need "$BASELINE" 'asb_profile_baseline_capture_setting()'
need "$BASELINE" 'asb_profile_baseline_restore()'
need "$BASELINE" 'manual audio'
need "$APPLY" 'stock|performance|balanced|battery)'
need "$APPLY" 'if [ "$PROFILE" = "stock" ]; then'
need "$APPLY" 'asb_stock_enter'
need "$APPLY" 'description=[Stock 👶🏻 active ✅]'
need "$CORE" 'description=[Stock 👶🏻 active ✅]'
! grep -Fq 'Stock ◻️ | ASB performance policy stopped' "$APPLY" || fail 'legacy Stock status remains in apply fallback'
! grep -Fq 'Stock ◻️ | ASB performance policy stopped' "$CORE" || fail 'legacy Stock status remains in profile core'
need "$APPLY" 'asb_stock_start_governor'
need "$APPLY" '[ "$PROFILE" = "stock" ] && _passes=1'
need "$APPLY" 'stock_cancel_pending_worker()'
need "$APPLY" 'profile_next_epoch 0.05 4'
need "$APPLY" 'stock applied immediately; no duplicate profile worker spawned'
# Stock is fully restored by notify_governor in the direct path. Do not queue a second worker
# behind the outgoing Smart worker lock after that real Stock restore has completed.
_stock_direct="$(sed -n '/^quick_return_or_spawn()/,/^run_worker()/p' "$APPLY" | sed -n '/if \[ "$PROFILE" = "stock" \]; then/,/^[[:space:]]*fi/p')"
printf '%s\n' "$_stock_direct" | grep -F 'spawn_worker' >/dev/null && fail 'Stock direct path still spawns a duplicate worker'
! grep -Fq '"profile:$PROFILE"' "$APPLY" || true
need "$CORE" 'stock)'
need "$CORE" 'ASB_STOCK_PROFILE=1'
need "$CORE" '[ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0'
need "$CORE" 'asb_stock_enter'
need "$CORE" 'ASB_PROFILE_BASELINE_CAPTURE=1'
need "$CORE" 'asb_profile_baseline_capture_path'
need "$UTILS" 'asb_stock_profile_active'
need "$UTILS" 'return 2'
need "$UTILS" 'ASB_DEFER_GOVERNOR_START'
need "$SERVICE" 'ASB_DEFER_GOVERNOR_START=1'
need "$SERVICE" 'post_boot_governor_start_begin'
need "$SERVICE" 'post_boot_governor_stock_off'
need "$SERVICE" 'asb_governor_start || { [ ! -x "$ASB_GOV" ] || touch /dev/.asb/gov_start_failed 2>/dev/null; asb_log "post_boot: governor start failed - the 5-minute pass retries it"; }'
need "$SERVICE" 'stock|battery|balanced|performance|smart)'
need "$SERVICE" 'asb_stock_enter'
need "$SERVICE" '[ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0'
need "$SERVICE" 'Stock is an explicit terminal boundary for this runtime pass'
need "$SERVICE" 'ASB_PROFILE_BASELINE_CAPTURE=1'
need "$WATCHDOG" 'current_profile'
need "$WATCHDOG" '"stock" ] && exit 0'
need "$RECONCILE" '"stock" ]; then'
need "$EFFECTIVE" '_owner="rom_stock"'
need "$EFFECTIVE" '_cpu_min_strategy="not_managed"'

# Fresh install explicitly persists Stock, while upgrade migration preserves an already selected
# profile including Stock.
need "$INSTALL" "printf '%s\\n' stock > \"\$MODPATH/current_profile\""
need "$INSTALL" 'stock|performance|battery|balanced|smart|none)'
need "$INSTALL" 'Stock profile active; ASB CPU/GPU/governor policy is off'
need "$INSTALL" 'asb_stock_policy.sh'

# WebUI: shipped markup must not invent a selected Stock card before the stored profile is
# known. The neutral first frame is replaced by live load with the actual stored profile.
# Compact spacing retains the support rail's three equal controls.
need "$UI" "class=\"pbtn pbtn-stock\" data-p=\"stock\" onclick=\"goAsk('stock')\""
need "$UI" '<div class="pico" data-tech-icon="stock"></div>'
need "$UI" 'data-i18n="prof_stock"'
need "$UI" 'data-i18n="prof_stock_sub"'
need "$UI" '.pbtn[data-p="stock"]'
# Stock inherits the shared inactive pbtn surface. Silver is applied only through
# its --c token when selected; a dedicated .pbtn-stock surface would visibly split
# its border from Performance, Balanced and Battery.
if grep -Fq '.pbtn-stock {' "$UI"; then
  fail 'Stock has a dedicated inactive surface instead of the shared pbtn border'
fi
_profile_order="$(grep -E 'class=\"pbtn[^\"]*\" data-p=\"(smart|performance|balanced|battery|stock)\"' "$UI" | sed -n 's/.*data-p="\([^"]*\)".*/\1/p' | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
[ "$_profile_order" = 'smart performance balanced battery stock' ] || \
  fail "unexpected profile card order: $_profile_order"
need "$UI" "['stock','performance','balanced','battery','smart'].includes(p)"
need "$UI" "T('t_stock_applied', 'Stock active · ASB policy stopped')"
! grep -Fq 'reboot recommended' "$UI" || fail 'Stock WebUI fallback still recommends a reboot'
need "$UI" "let _selectedProfile = 'none';"
need "$UI" 'function paintStockLive(stockKv = null) {'
need "$UI" 'let _stockTelemetryKv = {};'
need "$UI" 'function parseStockTelemetry(text) {'
need "$UI" "const colon = line.indexOf(':');"
need "$UI" 'const cut = eq > 0 ? eq : colon;'
need "$UI" 'function fmtStockLoad(raw) {'
need "$UI" "T('stock_load_now', '1 min')"
need "$UI" "setLiveLabel('bnStockDrainLabel', 'stock_battery_current', 'Battery current');"
need "$UI" 'Each Stock tile opens the Monitor sheet like Smart'"'"'s (fix177)'
need "$UI" 'id="stockTelemetry"'
need "$UI" '.stock-telemetry { display:none !important;'
need "$UI" 'async function pollStockTelemetry(visible, force = false)'
# fix177: the ROM reads live in a script of builtin reads the page runs.
need "$UI" "'/runtime/asb_rom_telemetry.sh'"
need "$ROOT/runtime/asb_rom_telemetry.sh" '/class/power_supply/battery'
need "$ROOT/runtime/asb_rom_telemetry.sh" '/devices/system/cpu/cpufreq/policy'
need "$UI" 'const freshKv = parseStockTelemetry(text);'
need "$UI" '_stockTelemetryKv = freshKv;'
need "$UI" 'paintStockLive(_stockTelemetryKv);'
need "$UI" "set('liveCpu'"
need "$UI" "set('liveGpu'"
need "$UI" "set('liveHeadroom'"
need "$UI" 'id="liveStockRomBanner"'
need "$UI" 'id="bnStockDrain"'
need "$UI" 'id="bnStockTrend"'
need "$UI" 'id="bnStockLpm"'
need "$UI" 'id="bnStockCpuClock"'
need "$UI" 'id="bnStockLoad"'
need "$UI" 'id="bnStockBattery"'
need "$UI" 'id="bnStockUptime"'
need "$ROOT/runtime/asb_rom_telemetry.sh" 'settings get global mobile_data_always_on'
need "$UI" 'let _stockRomHistory = { ts: 0, cpuT: 0 };'
! grep -A130 'async function pollStockTelemetry' "$UI" | grep -E 'settings put|resetprop|tee .*\/sys|echo .*\/sys' >/dev/null || fail 'Stock telemetry contains a write operation'
! grep -Eq 'settings put|resetprop|tee .*/sys|> *"?\$(_|SYS|_d|_b|_g|_z)' "$ROOT/runtime/asb_rom_telemetry.sh" || fail 'the ROM snapshot script writes somewhere'
need "$UI" "if (_selectedProfile === 'stock') {"
need "$UI" "if (visible) await pollStockTelemetry(true);"
need "$UI" 'Terminal boundary: never read /dev/.asb/state, learner_state.json, native status or'
need "$UI" "const off = T('prof_stock_sub', 'ASB policy off');"
need "$UI" 'function stockMonitorReset() {'
need "$UI" 'function restoreManagedLiveLabels() {'
need "$UI" "setLiveLabel('liveStateLabel', 'stock_cpu_ceiling', 'CPU ceiling');"
grep -q "set('liveEtaOn'" "$UI" && fail 'Stock writes battery current into the time-to-empty line of the drain tiles'
need "$UI" "setLiveLabel('liveCapSrcLabel', 'stock_bat_temp', 'Battery temp');"
need "$UI" "setLiveLabel('liveLearnerLabel', 'stock_smart_learn', 'Smart learning');"
need "$UI" 'stockProfileCommit'
need "$UI" 'function profilePaintFrame() {'
need "$UI" "T('t_stock_switching', 'Stock selected · restoring ROM baseline…')"
# UI must acknowledge a profile tap before waiting for the root-side lifecycle. In particular,
# Smart → Stock can safely take longer while the governor stops and the profile baseline restores.
# A failed root transition must return the highlight to the confirmed previous profile.
python3 - "$UI" <<'PY'
import sys
from pathlib import Path
s = Path(sys.argv[1]).read_text(encoding='utf-8')
start = s.index('async function go(p) {')
end = s.index('\nfunction openTelegram', start)
go = s[start:end]
def require(fragment):
    if fragment not in go:
        raise SystemExit('FAIL Stock UI switch contract: missing ' + fragment)
def before(left, right):
    if go.index(left) >= go.index(right):
        raise SystemExit('FAIL Stock UI switch contract: expected ' + left + ' before ' + right)
require("const previousProfile = _selectedProfile;")
require('ui(p);')
require('stockMonitorReset();')
require('await profilePaintFrame();')
require("const r = await goApply(p);")
require('ui(previousProfile);')
before('ui(p);', 'await profilePaintFrame();')
before('await profilePaintFrame();', "const r = await goApply(p);")
before("const r = await goApply(p);", 'ui(previousProfile);')
# Stock must return from pollLive before it can parse stale governor state or learner data.
poll = s[s.index('async function pollLive(visible, prefetch) {'):s.index('\nfunction fmtStock', s.index('async function pollLive(visible, prefetch) {')) if '\nfunction fmtStock' in s[s.index('async function pollLive(visible, prefetch) {'):] else len(s)]
terminal = poll.index("if (_selectedProfile === 'stock') {")
# fix278: the governor state is read in the pass's one batched shell (liveBatchParts); webui-perf
# P2: or arrives as that same batch from the Monitor stream (the third argument). test38: a
# background pass may send that batch through the spawn bridge (a second runBatch argument).
state_read = poll.index("const _lb = arguments[2] || await runBatch(liveBatchParts(visible, prime)")
assert "parts = [['state', 'cat /dev/.asb/state']]" in s, 'the batched pass no longer reads the governor state first'
assert terminal < state_read, 'Stock terminal boundary occurs after stale state read'
stock_branch = poll[terminal:state_read]
assert 'return;' in stock_branch, 'Stock terminal branch does not return before stale state read'
print('PASS Stock immediate paint and ROM-only terminal monitor contract')
PY
need "$UI" 'gap: 8px;'
need_count "$UI" '<button class="debug-support-btn" data-debug-action="diag"' 3
need_count "$UI" '<button class="debug-support-btn" data-debug-action="full-day"' 3
need "$UI" 'debugActionPulse'
need "$UI" "T(action === 'diag' ? 'dbg_diag_wait' : 'dbg_log_wait'"
need "$UI" "b.classList.add('is-running')"
need "$UI" "b.classList.remove('is-running')"
need "$UI" 'footer-support-row'
need "$UI" 'flex-wrap: nowrap;'

# All 13 locales must expose the new profile and immediate action status to the user.
python3 - "$ROOT" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1]) / 'webroot' / 'i18n'
files = sorted(root.glob('*.json'))
assert len(files) == 13, f'expected 13 locales, got {len(files)}'
for p in files:
    data = json.loads(p.read_text(encoding='utf-8'))
    for key in ('prof_stock', 'prof_stock_sub', 't_stock_applied', 't_stock_switching', 'stock_cpu_clock', 'stock_load', 'stock_load_now', 'stock_battery', 'stock_uptime', 'stock_battery_current', 'stock_thermal_trend', 'stock_lpm_state', 'stock_ram_available', 'stock_cpu_ceiling', 'stock_gpu_clock', 'stock_bat_temp', 'stock_zram', 'stock_smart_learn', 'stock_learn_paused', 'stock_gpu_load', 'dbg_diag_wait', 'dbg_log_wait'):
        assert isinstance(data.get(key), str) and data[key].strip(), f'{p.name}: missing {key}'
    stale = ('reboot', 'перезаг', 'neustart', 'reiniciar', 'redémarrage', 'վերագործարկ', 'mulai ulang', 'riavvio', 'yeniden başlat', '重启')
    assert not any(word in data['t_stock_applied'].lower() for word in stale), f'{p.name}: stale reboot recommendation'
print('PASS Stock profile, live ROM metric and immediate action locale coverage: 13 locales')
PY

# Behavioural fixture: profile runtime baseline must preserve the first pre-ASB value,
# restore it without reboot, and disappear afterwards so the next non-Stock session captures
# a fresh ROM state. It uses a temporary ordinary file; no Android setting or sysfs is touched.
_tmp="$(mktemp -d)"; trap 'rm -rf "$_tmp"' EXIT HUP INT TERM
_node="$_tmp/node"; _snap="$_tmp/profile_runtime_baseline.v1"
printf '111\n' > "$_node"
ASB_PROFILE_BASELINE="$_snap"
. "$BASELINE"
asb_profile_baseline_capture_path "$_node"
printf '222\n' > "$_node"
asb_profile_baseline_capture_path "$_node"
[ "$(cat "$_node")" = "222" ] || fail 'fixture setup changed node unexpectedly'
asb_profile_baseline_restore
[ "$(cat "$_node")" = "111" ] || fail 'immediate profile baseline restore did not restore first value'
[ ! -e "$_snap" ] || fail 'restored profile baseline was not cleared'

need "$ROOT/src/asb_writer.h" 'writer_profile_baseline_record_path'
need "$ROOT/src/asb_writer.h" 'profile_runtime_baseline.v1'

echo 'PASS stock profile contract'
)

_c_config_shipped_load() {
  cat <<'ASB_C_EOF'
#include <stdio.h>
#include <stdlib.h>
#include "asb_config.h"

static int load(const char *path, asb_runtime_config_t *c) {
    asb_config_defaults(c);
    return asb_config_load_file(path, c);
}

int main(int argc, char **argv) {
    (void)g_asb_appheat_hot;
    if (argc < 3) return 90;
    asb_runtime_config_t c;
    int rc = load(argv[1], &c);
    printf("shipped rc=%d gaming_gpu_enter=%d sustained_temp_enter=%d thermal_skin_c=%d device_bounds_override=%d\n",
           rc, c.gaming_gpu_enter, c.sustained_temp_enter, c.thermal_skin_c, c.device_bounds_override);
    if (rc != 0) return 1;
    char path[512];
    for (int n = 300; n <= ASB_CFG_MAX_KEYS + 1; n += ASB_CFG_MAX_KEYS + 1 - 300) {
        snprintf(path, sizeof(path), "%s/many_%d.conf", argv[2], n);
        FILE *f = fopen(path, "w");
        if (!f) return 91;
        fputs("gaming_gpu_enter=58\n", f);
        for (int i = 1; i < n; i++) fprintf(f, "asb_future_key_%d=1\n", i);
        fclose(f);
        rc = load(path, &c);
        printf("keys=%d rc=%d gaming_gpu_enter=%d\n", n, rc, c.gaming_gpu_enter);
        if (n == 300 && (rc != 0 || c.gaming_gpu_enter != 58)) return 2;
        if (n != 300 && rc != ASB_CFG_RC_TOO_MANY_KEYS) return 3;
    }
    snprintf(path, sizeof(path), "%s/dup.conf", argv[2]);
    FILE *f = fopen(path, "w");
    if (!f) return 92;
    fputs("gaming_gpu_enter=58\ngaming_gpu_enter=60\n", f);
    fclose(f);
    if (load(path, &c) != -3) return 4;
    return 0;
}
ASB_C_EOF
}

t_config_shipped_load_runtime() (
# Runtime (fix165): the shipped governor.conf loads in the governor's own reader.
#
# The fix163 capture: "config: auto-reload refused rc=-4; keeping last-known-good" at every
# WebUI save, and the governor running gaming_gpu=65, sustained 65/55 and highload default
# against a governor.conf of 55, 64/52 and stable. The reader stopped at 192 keys and the
# file had 193 since fix160 added dsp_width - so from then on the governor ignored the
# user's settings and ran its built-in defaults. The REAL asb_config_load_file reads the
# shipped file, a file with 300 keys, one past the new bound and one with a duplicate.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CCX="${HOST_CC:-${CC:-}}"
[ -n "$CCX" ] || for c in cc gcc clang; do command -v "$c" >/dev/null 2>&1 && { CCX="$c"; break; }; done
[ -n "$CCX" ] || { echo "FAIL config shipped load: no host C compiler" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_c_config_shipped_load > "$T/t.c"
"$CCX" -O1 -I "$ROOT/src" "$T/t.c" -lm -o "$T/t" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; echo "FAIL config shipped load: fixture did not build" >&2; exit 1; }
out="$("$T/t" "$ROOT/config/governor.conf" "$T")" || { printf '%s\n' "$out" >&2; echo "FAIL config shipped load: the governor's reader refuses its own governor.conf (or the key bound is wrong)" >&2; exit 1; }
want="$(sed -n 's/^gaming_gpu_enter=//p' "$ROOT/config/governor.conf" | head -1)"
printf '%s\n' "$out" | grep "^shipped rc=0 gaming_gpu_enter=$want " >/dev/null || { printf '%s\n' "$out" >&2; echo "FAIL config shipped load: the file's value did not reach the governor" >&2; exit 1; }
n="$(grep -v '^[[:space:]]*#' "$ROOT/config/governor.conf" | grep -c '=')"
lim="$(sed -n 's/^#define ASB_CFG_MAX_KEYS \([0-9]*\)$/\1/p' "$ROOT/src/asb_config.h")"
[ "$n" -lt $((lim / 2)) ] || { echo "FAIL config shipped load: governor.conf has $n keys, the reader stops at $lim - raise it before it bites again" >&2; exit 1; }
grep -q 'fprintf(f, "cfg_load_rc=%d' "$ROOT/src/asb_governor.c" || { echo "FAIL config shipped load: the governor does not publish whether it accepted governor.conf" >&2; exit 1; }
echo "PASS config shipped load: the governor reads its own governor.conf ($n keys, bound $lim), 300 keys load, overflow and duplicates are refused with their own codes"
)

t_suite_runner_runtime() (
# Runtime (fix164): the host tests are six suites, not 161 files.
#
# Asked for: as few files in tests/ as possible. Every former script is a function t_<name> whose
# body runs in its own subshell - its exit, trap, set -e and variables stay its own - and every C
# fixture is a function _c_<name>. The real dispatcher, cut from a suite, runs a made-up suite:
# a pass, a failure that does not stop the next test, set -e still ending a test, an EXIT trap,
# --list and --source; then the real suites are checked for the same dispatcher and that the
# regression, lint and CI use them.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL suite runner: $*" >&2; exit 1; }
[ "$(find "$ROOT/tests" -type f -name 'asb_*.sh' | wc -l)" -eq 6 ] || fail "want six suites"
d0=""
for s in "$ROOT"/tests/asb_*.sh; do
  bash -n "$s" || fail "$(basename "$s") does not parse"
  d="$(sed -n '/^_asb_tests() {/,/^esac$/p' "$s")"
  [ -n "$d" ] || fail "$(basename "$s") has no dispatcher"
  [ -z "$d0" ] || [ "$d" = "$d0" ] || fail "$(basename "$s") dispatcher differs from the others"
  d0="$d"
done
total=0
for s in "$ROOT"/tests/asb_*.sh; do total=$((total + $(bash "$s" --list | wc -l))); done
[ "$total" -ge 158 ] || fail "only $total tests in the suites"
{
  echo 't_pass() ( echo pass-ran; )'
  echo 't_fail() ( echo fail-ran; exit 3; )'
  echo 't_errexit() ( set -e; false; echo errexit-leaked; )'
  echo "t_trap() ( trap 'echo trap-ran' EXIT; echo trap-body; )"
  echo "_c_fx() { cat <<'ASB_C_EOF'"
  echo 'int main(void) { return 0; }'
  echo 'ASB_C_EOF'
  echo '}'
  printf '%s\n' "$d0"
} > "$T/asb_fake.sh"
[ "$(bash "$T/asb_fake.sh" --list | tr '\n' ' ')" = "errexit fail pass trap " ] || fail "--list: $(bash "$T/asb_fake.sh" --list | tr '\n' ' ')"
[ "$(bash "$T/asb_fake.sh" --source fx)" = 'int main(void) { return 0; }' ] || fail "--source"
bash "$T/asb_fake.sh" pass >/dev/null 2>&1 || fail "a passing test failed the suite"
out="$(bash "$T/asb_fake.sh" 2>&1)" && fail "a failing test passed the suite"
printf '%s\n' "$out" | grep -x 'FAILED: fail' >/dev/null || fail "the failure is not named: $out"
printf '%s\n' "$out" | grep -x 'FAILED: errexit' >/dev/null || fail "set -e no longer ends a test: $out"
printf '%s\n' "$out" | grep 'errexit-leaked' >/dev/null && fail "a test kept running past set -e"
printf '%s\n' "$out" | grep -x 'pass-ran' >/dev/null || fail "a failure stopped the next test"
printf '%s\n' "$out" | grep -x 'trap-ran' >/dev/null || fail "an EXIT trap did not run"
bash "$T/asb_fake.sh" nosuch >/dev/null 2>&1 && fail "an unknown test name passed"
R="$ROOT/tools/asb_full_regression.sh"
grep -q 'for suite in tests/asb_\*.sh; do' "$R" || fail "the regression does not run the suites"
grep -q 'queue "$area: $name" bash "$suite" "$name"' "$R" || fail "suite tests are not queued one by one"
grep -q 'tests/test_' "$R" && fail "the regression still names a test file"
grep -q 'bash "$MODDIR/tests/asb_smart.sh" --source "$_t"' "$ROOT/tools/asb_lint.sh" || fail "lint does not build the Smart fixtures from the suite"
for w in build-test build-release; do
  grep -q 'tests/test_' "$ROOT/.github/workflows/$w.yml" && fail "$w.yml still requires a test file"
  for s in asb_smart asb_features asb_ui asb_system asb_package_tweaks asb_zygisk; do
    grep -q "tests/$s.sh" "$ROOT/.github/workflows/$w.yml" || fail "$w.yml does not require tests/$s.sh"
  done
done
echo "PASS suite runner: six suites, each test isolated in its own subshell, run one by one in parallel by the regression"
)

t_tree_check_runtime() (
# Runtime (fix161): CI names every file that differs from the delivered tree.
#
# The fix160 debug build failed with "FAIL dsp stereo width: legacy effect does not apply the
# width". The test was right: src/DSP/asb_dsp.c in the repository was still the fix159 file - it
# had not been uploaded with the rest of the delivery (CHANGELOG.md neither, which back then
# drew the lint warning "no section heading for V65"; fix199 later dropped that warning - the
# build must not depend on the changelog). The real tools/asb_tree_check.sh is run on a made-up
# tree: unchanged, one file edited, one missing, the files it must ignore, CI annotations and
# the --strict exit. fix164: a file left over from an older delivery (the tests that became
# four suites) is named as extra, so the owner knows what to delete.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
C="$ROOT/tools/asb_tree_check.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL tree check: $*" >&2; fail=1; }
# fix177: a local tool. The CI step annotated every build with the owner's own repository
# differences ("Tree differs from the delivered archive"), which told him nothing to act on.
for w in build-test build-release; do
  grep -q 'asb_tree_check' "$ROOT/.github/workflows/$w.yml" && f "$w.yml still runs the tree check"
done
mkdir -p "$T/r/src/DSP" "$T/r/tools" "$T/r/.github/workflows" "$T/r/src/DSP_AIDL/prebuilt"
echo a > "$T/r/src/DSP/asb_dsp.c"; echo b > "$T/r/CHANGELOG.md"; echo c > "$T/r/service.sh"
echo v > "$T/r/module.prop"; echo u > "$T/r/update.json"; echo w > "$T/r/.github/workflows/x.yml"; echo p > "$T/r/src/DSP_AIDL/prebuilt/lib.so"
export ASB_TREE_ROOT="$T/r"
out="$(sh "$C" write)"; printf '%s\n' "$out" | grep 'tree manifest: 3 files' >/dev/null || f "manifest should hold the 3 source files: $out"
grep -q 'module.prop\|update.json\|\.github\|prebuilt' "$T/r/tools/asb_tree.sha256" && f "manifest lists files the owner edits or CI builds"
out="$(sh "$C" check)"; printf '%s\n' "$out" | grep 'every delivered file is here and unchanged (3 files)' >/dev/null || f "clean tree not recognised: $out"
echo v2 > "$T/r/module.prop"; echo w2 > "$T/r/.github/workflows/x.yml"
out="$(sh "$C" check)"; printf '%s\n' "$out" | grep 'unchanged' >/dev/null || f "edits to module.prop or a workflow were reported: $out"
echo old > "$T/r/src/DSP/asb_dsp.c"; rm "$T/r/CHANGELOG.md"
out="$(sh "$C" check)"; rc=$?
[ "$rc" = 0 ] || f "a differing tree failed the step without --strict"
printf '%s\n' "$out" | grep 'this tree is NOT the delivered one - 1 file(s) differ, 1 missing, 0 extra' >/dev/null || f "summary line: $out"
printf '%s\n' "$out" | grep -x '    differs: src/DSP/asb_dsp.c' >/dev/null || f "the stale file is not named: $out"
printf '%s\n' "$out" | grep -x '    missing: CHANGELOG.md' >/dev/null || f "the missing file is not named: $out"
mkdir -p "$T/r/tests"; echo old > "$T/r/tests/test_old_runtime.sh"
out="$(sh "$C" check)"
printf '%s\n' "$out" | grep 'this tree is NOT the delivered one - 1 file(s) differ, 1 missing, 1 extra' >/dev/null || f "summary with a leftover: $out"
printf '%s\n' "$out" | grep -x '    extra: tests/test_old_runtime.sh' >/dev/null || f "the leftover file is not named: $out"
out="$(GITHUB_ACTIONS=true GITHUB_STEP_SUMMARY="$T/sum" sh "$C" check)"
printf '%s\n' "$out" | grep '^::warning' >/dev/null && f "CI annotations are back: $out"
[ -s "$T/sum" ] && f "a job summary was written: $(cat "$T/sum")"
sh "$C" check --strict >/dev/null 2>&1 && f "--strict passed a differing tree"
rm -f "$T/r/tools/asb_tree.sha256"
out="$(sh "$C" check)"; printf '%s\n' "$out" | grep 'none in this tree' >/dev/null || f "no manifest should be said, not failed: $out"
[ "$fail" = 0 ] && echo "PASS tree check: files that differ from the delivered tree, are missing or are left over are named on request - never as CI annotations"
exit "$fail"
)

t_update_handover_theme_contract() (
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "missing $2 in ${1#$ROOT/}"; }
absent() { ! grep -Fq -- "$2" "$1" || fail "unexpected $2 in ${1#$ROOT/}"; }

INSTALL="$ROOT/common/install.sh"
SERVICE="$ROOT/service.sh"
WEB="$ROOT/webroot/index.html"

# A manager that removes the old modules/<id> directory before customize.sh must still
# accept ASB's durable, module-specific snapshot. A true uninstall clears that state.
need "$INSTALL" 'if [ -z "$_src" ] && [ -f "$_snap_src" ]; then'
# The migration strips device_bounds_override from COPIES: editing the running module's
# live governor.conf made the governor drop device bounds until the next reboot.
need "$INSTALL" 'sed -i '"'"'/^[[:space:]]*device_bounds_override=/d'"'"' "$_mig_tmp/old.conf"'
grep -q 'sed -i .*device_bounds_override=/d.*"\$_stale_conf"' "$INSTALL" && fail 'installer edits the live config in place again'
need "$INSTALL" 'Root managers do not agree on update ordering'
need "$INSTALL" 'update_snapshot_state'
need "$INSTALL" 'named_profiles=$(find /data/adb/asb/config_profiles'
need "$INSTALL" "-name '*.conf'"
need "$INSTALL" 'smart_learning='
need "$SERVICE" 'local _expected_schema=20'
need "$INSTALL" '"schema_version": 20'
need "$INSTALL" 'radio_policy_enable net_wifi_leave'

# Watcher lifecycle is late-boot, exact-process scoped and restored at uninstall.
need "$SERVICE" 'asb_wifi_fallback.sh" reconcile'
need "$ROOT/uninstall.sh" 'asb_wifi_fallback.sh" stop'
# fix134: the leave watcher runs on weak/unusable/aggressive, cellular master or not - the
# master (and LPM) only decide whether mobile data is kept warm in advance.
need "$ROOT/action.sh" 'T_N_FB_ACTIVE="Wi-Fi leave watch: %s"'
need "$ROOT/tools/asb_diag.sh" 'Wi-Fi leave watch ($_nwl_d, below'
need "$ROOT/runtime/asb_lpm.sh" 'if ! _feat_on LPM || ! _radio_policy_enabled; then'
need "$ROOT/runtime/asb_wifi_fallback.sh" '_enabled() { case "$(_cfg net_wifi_leave)" in weak|unusable|aggressive) return 0 ;; esac; return 1; }'
absent "$ROOT/runtime/asb_wifi_fallback.sh" '_radio_policy_enabled && [ "$(_cfg net_wifi_leave)" = aggressive ]'

# Palette and Glass material are restored before first paint; the same compact pair appears
# beside the version badge on all three surfaces.
need "$WEB" "var t=localStorage.getItem('asb_theme'),b=localStorage.getItem('asb_glass_base');if(t==='light'||(t==='glass'&&b==='light'))"
need "$WEB" 'asbPaintThemeControls()'
need "$WEB" 'data-theme-toggle="verBadge"'
need "$WEB" 'data-theme-toggle="liveVerBadge"'
need "$WEB" 'data-theme-toggle="cfgVerBadge"'
need "$WEB" 'data-theme-choice="dark"'
need "$WEB" 'data-theme-choice="light"'
need "$WEB" 'data-theme-choice="glass"'
need "$WEB" 'data-tech-icon="theme_moon"'
need "$WEB" 'data-tech-icon="theme_glass"'
need "$WEB" 'theme_glass:'
absent "$WEB" 'data-tech-icon="quiet_moon"></span></button><button class="theme-choice"'
need "$WEB" 'theme_moon:'
# CSS matches literal value selectors, so palette and material updates must be immediate.
need "$WEB" "setAttribute('data-asb-theme', 'light')"
need "$WEB" "removeAttribute('data-asb-theme')"
need "$WEB" "setAttribute('data-asb-glass', '1')"
need "$WEB" "removeAttribute('data-asb-glass')"
absent "$WEB" "toggleAttribute('data-asb-theme'"
absent "$WEB" "toggleAttribute('data-asb-glass'"
# fix192: the pair is one segmented capsule in the bottom bar's material; the selected icon
# sits on the bar's tonal pill (which follows html[data-asb-theme]) - never a full green fill.
need "$WEB" '.theme-choice { position:relative; z-index:1; display:grid; place-items:center; width:38px; height:24px;'
need "$WEB" '<div class="badge badge-a" id="verBadge">V67</div>'
need "$WEB" '<div class="badge badge-a" id="liveVerBadge">V67</div>'
need "$WEB" '<div class="badge badge-a" id="cfgVerBadge">V67</div>'
need "$WEB" '.theme-choice.active { color:var(--accent); }'
need "$WEB" 'html[data-asb-theme="light"] .theme-toggle::before { transform: translateX(38px); }'
need "$WEB" 'html[data-asb-glass="1"] .theme-toggle::before { transform: translateX(76px); }'
need "$WEB" 'html[dir="rtl"][data-asb-glass="1"] .theme-toggle::before { transform: translateX(-76px); }'
need "$WEB" 'html[data-asb-glass="1"] .theme-toggle::before'
absent "$WEB" '.theme-choice.active { color:#04120f; background:linear-gradient'
absent "$WEB" ':is(.cfg-reset-choice.armed,.theme-choice.active) { color:#04120f !important; }'
# These cover readable dialog/title copy, Smart monitor telemetry and small configuration text.
need "$WEB" '--text-secondary:#365048; --text-tertiary:#526b62;'
need "$WEB" 'html[data-asb-theme="light"] .debug-action-wait-title { color:var(--text) !important; }'
need "$WEB" '.smart-banner-value { color:#006c56; }'
need "$WEB" '.cfg-desc { color:var(--text-secondary); opacity:1; }'
# Android WebView light controls: every control that had retained translucent light text has an explicit override.
# fix192: chip and version are text segments inside one paper capsule in light mode, not
# two tinted chips of their own.
need "$WEB" 'html[data-asb-theme="light"] .hdr-cap .badge { background:transparent !important;'
absent "$WEB" 'html[data-asb-theme="light"] .badge-a {'
need "$WEB" 'html[data-asb-theme="light"] .cfg-sel-btn { color:var(--text) !important; background:#fff !important;'
need "$WEB" 'html[data-asb-theme="light"] .cfg-sel-pop button { color:var(--text-secondary) !important;'
need "$WEB" 'html[data-asb-theme="light"] .cfg-range input[type="range"] { height:6px; background:linear-gradient(90deg,#adc2bb,#e4eeeb) !important;'
need "$WEB" 'html[data-asb-theme="light"] .cfg-seg button.on { color:#063d32; background:linear-gradient(135deg,#b7f4e6,#b8edf2);'
# Only outer cards may receive the paper surface; broad substring selectors paint transparent
# children into the rectangular white seams reported in the light-theme screenshots.
need "$WEB" 'Only outer material surfaces'
# The light-theme override list is checked by membership, not as one literal line:
# adding a selector to it is a normal change, and pinning the whole line makes every
# such addition look like a regression.
need "$WEB" 'html[data-asb-theme="light"] .cfg-reset-dialog,'
need "$WEB" 'html[data-asb-theme="light"] .debug-action-wait-sheet,'
need "$WEB" 'html[data-asb-theme="light"] .asb-tabbar {'
absent "$WEB" '[class*="cfg-row"]'
absent "$WEB" '[class*="live-cell"]'
need "$WEB" '.cfg-search::placeholder { color:#61776f; opacity:1; }'
need "$WEB" '.cfg-switch.on { background:linear-gradient(135deg,#57d9cc,#53cce8);'
# The page-ending support caption and every profile glyph must remain readable while
# inheriting the exact same accent token as the corresponding selected profile card.
need "$WEB" '.tg-link-sub {'
need "$WEB" 'color: var(--text-secondary);'
need "$WEB" 'font-weight: 600;'
need "$WEB" 'html[data-asb-theme="light"] .tg-link-sub { color:#315a4f !important; }'
need "$WEB" '.pbtn[data-p] { --tech-icon: var(--c); }'
need "$WEB" '.pbtn-smart.on .pico-smart .tech-icon { color:var(--c);'
need "$WEB" 'html[data-asb-theme="light"] .pbtn-smart.on .pico-smart .tech-icon { color:var(--c);'
absent "$WEB" '.pbtn[data-p="balanced"]    { --tech-icon: #aab8cb; }'
need "$WEB" 'stroke-width: 1.95;'
need "$WEB" "key:'radio_policy_enable'"
# Radio master must be the first actual card after the Network heading, ahead of every dependent setting.
first_net_card=$(awk '/\/\/ ---- Network/{in_network=1; next} in_network && /\{ key:/{print; exit}' "$WEB")
[ "$first_net_card" = "  { key:'radio_policy_enable', type:'bool', def:'0', stock:'0', name:'Cellular / radio controls'," ] || fail 'radio policy master is not the first Network card'
need "$WEB" 'radio_policy_enable:APPLY_LIVE'
need "$WEB" '--bg:#edf4f1'
need "$WEB" 'ASB_UI_BUILD=light-surface-contract-1'

echo 'PASS: update continuity, active fallback and theme contract'
)

t_update_snapshot_only_migration() (
# Contract: some root managers remove modules/<id> before customize.sh runs. The ASB-owned
# durable snapshot must then preserve user governor settings without touching learner/profile data.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL snapshot-only update: $*" >&2; exit 1; }
need_line() { grep -Fqx -- "$2" "$1" >/dev/null || fail "missing [$2] in ${1##*/}"; }

MODID=AutoSystemBoost
NVBASE="$TMP/nv"
MODPATH="$TMP/new_module"
STATE="$TMP/state"
mkdir -p "$NVBASE/modules_update" "$MODPATH/config" "$STATE/config_profiles/user.smart"
cp "$ROOT/config/governor.conf.shipped" "$MODPATH/config/governor.conf"
cp "$ROOT/module.prop" "$MODPATH/module.prop"

# This represents ASB's prior atomic snapshot. There is deliberately no NVBASE/modules/<id>.
cat > "$STATE/governor.conf.snapshot" <<'EOF'
# ASB WebUI settings snapshot — survives module update/reinstall
radio_policy_enable=1
net_wifi_leave=1
net_wifi_leave=1
audio_profile=eq_friendly
sustained_temp_enter=63
smart_battery_bias=600
smart_bg_apps=2
smart_doze=0
smart_trust=0
EOF
printf 'smart\n' > "$STATE/current_profile.bak"
printf 'smart-session-payload\n' > "$STATE/config_profiles/user.smart/manifest"
printf 'smart-history\n' > "$STATE/session_history.jsonl"
printf 'module_id=AutoSystemBoost\n' > "$STATE/update_snapshot_state"
printf '3\n' > "$STATE/config_schema"

# Extract the exact production function and redirect only its durable path for test isolation.
{
  sed -n '/^asb_restore_profile_description() {/,/^}/p' "$ROOT/common/install.sh"
  sed -n '/^asb_preserve_user_config() {/,/^}/p' "$ROOT/common/install.sh"
} | sed "s|/data/adb/asb|$STATE|g" > "$TMP/preserve_fn.sh"
[ -s "$TMP/preserve_fn.sh" ] || fail 'could not extract production preserve function'
ui_print() { :; }
asb_neutralise_fresh_install() { fail 'snapshot-only update was incorrectly treated as fresh'; }
# shellcheck disable=SC1090
source "$TMP/preserve_fn.sh"
# The installer itself does not set errexit: grep returning 1 for an untouched optional key is
# normal inside its migration loop. Retain strict assertions before/after, but invoke the exact
# production function under the same semantics.
set +e
asb_preserve_user_config
_preserve_rc=$?
set -e
[ "$_preserve_rc" -eq 0 ] || fail "preserve function returned $_preserve_rc"

[ "$ASB_CONFIG_MIGRATION_MODE" = preserved ] || fail "migration mode is $ASB_CONFIG_MIGRATION_MODE"
[ "$ASB_CONFIG_MIGRATION_SOURCE" = snapshot ] || fail "migration source is $ASB_CONFIG_MIGRATION_SOURCE"
[ "$ASB_CONFIG_MIGRATED_COUNT" -ge 5 ] || fail 'snapshot values were not migrated'
need_line "$MODPATH/config/governor.conf" 'radio_policy_enable=1'
need_line "$MODPATH/config/governor.conf" 'net_wifi_leave=1'
need_line "$MODPATH/config/governor.conf" 'net_wifi_leave=1'
need_line "$MODPATH/config/governor.conf" 'audio_profile=eq_friendly'
need_line "$MODPATH/config/governor.conf" 'sustained_temp_enter=63'
# Smart V8 stage 5 (schema 5): the old manual lean moves onto the goal slider - 600 is the autonomy end
need_line "$MODPATH/config/governor.conf" 'smart_goal=100'
! grep -q '^smart_battery_bias=' "$MODPATH/config/governor.conf" || fail 'the old smart_battery_bias key was carried over'
# Schema 6 (owner 14.12): the former default Ask becomes Autopilot and trust turns on; Off stays Off.
need_line "$MODPATH/config/governor.conf" 'smart_bg_apps=3'
need_line "$MODPATH/config/governor.conf" 'smart_doze=0'
need_line "$MODPATH/config/governor.conf" 'smart_trust=1'
need_line "$STATE/config_schema" '6'
need_line "$MODPATH/current_profile" 'smart'
need_line "$MODPATH/module.prop" 'description=[Smart Mode 🤖 active ✅]'
# Exercise the exact installer description writer for every preserved profile. This is
# presentation-only: no runtime profile code is sourced and no governor is started.
for _profile in stock performance battery balanced smart none; do
  printf '%s\n' "$_profile" > "$MODPATH/current_profile"
  asb_restore_profile_description
  case "$_profile" in
    stock) _expected='description=[Stock 👶🏻 active ✅]' ;;
    performance) _expected='description=[Performance 🔥 active ✅]' ;;
    battery) _expected='description=[Battery 🔋 active ✅]' ;;
    balanced) _expected='description=[Balanced ⚖️ active ✅]' ;;
    smart) _expected='description=[Smart Mode 🤖 active ✅]' ;;
    none) _expected='description=[no profile selected — open the WebUI to choose one]' ;;
  esac
  need_line "$MODPATH/module.prop" "$_expected"
done
printf 'not-a-profile\n' > "$MODPATH/current_profile"
cp "$MODPATH/module.prop" "$TMP/module.prop.before-invalid"
asb_restore_profile_description
cmp -s "$MODPATH/module.prop" "$TMP/module.prop.before-invalid" || fail 'invalid profile changed module description'
need_line "$STATE/config_profiles/user.smart/manifest" 'smart-session-payload'
need_line "$STATE/session_history.jsonl" 'smart-history'
[ -f "$STATE/governor.conf.snapshot" ] || fail 'migration removed its own durable snapshot'

echo 'PASS snapshot-only update migration contract'
)

t_v62_to_v64_migration() (
# Public-release migration contract. V62 schema 17 lacked the keys below; the
# remaining V62 defaults matched the V64 shipped config. Keep this list explicit:
# a future schema change must update its own migration rather than accidentally making
# the V62 upgrade path untestable.
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/asb_v62_v63_migration.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail() { echo "FAIL: $*" >&2; exit 1; }
need_line() { grep -qx "$2" "$1" || fail "missing '$2' in $1"; }

MODDIR="$TMP/module"
STATE="$TMP/state"
mkdir -p "$MODDIR/config" "$STATE"
cp "$ROOT_DIR/config/governor.conf" "$MODDIR/config/governor.conf"
cp "$ROOT_DIR/config/governor.conf.shipped" "$MODDIR/config/governor.conf.shipped"

# Reconstruct the shipped V62 config shape from the exact V62→V64 schema delta.
# Do not create /data/adb: this is an isolated host contract.
V62_ONLY_MISSING=(
  gnss_trim net_rps net_txqueue night_modem_idle perf_ceiling_pct shadow_mode
  thermal_budget_dwell_s thermal_budget_enable thermal_budget_light_headroom_pct
  thermal_budget_light_trim_pct thermal_budget_moderate_headroom_pct
  thermal_budget_moderate_trim_pct thermal_budget_severe_headroom_pct
  thermal_budget_severe_trim_pct wakelock_action radio_policy_enable net_wifi_leave
)
for key in "${V62_ONLY_MISSING[@]}"; do
  sed -i "/^[[:space:]]*${key}=/d" "$MODDIR/config/governor.conf"
done

# Representative persisted V62 user values must survive the update unchanged.
sed -i \
  -e 's/^sustained_temp_enter=.*/sustained_temp_enter=64/' \
  -e 's/^sustained_temp_ceiling=.*/sustained_temp_ceiling=66/' \
  -e 's/^sustained_temp_mode=.*/sustained_temp_mode=manual/' \
  "$MODDIR/config/governor.conf"
# A V62 config carries the manual lean that Smart V8 stage 5 replaced with the goal slider: the
# additive merge keeps it (the governor reads it as the goal, install.sh moves it at schema 5).
sed -i '/^[[:space:]]*smart_goal=/d' "$MODDIR/config/governor.conf"
printf 'smart_battery_bias=420\n' >> "$MODDIR/config/governor.conf"
printf '%s\n' 17 > "$MODDIR/config/.schema_version"
cp "$MODDIR/config/governor.conf" "$TMP/v62_before.conf"

# Extract and run the exact production migration function under test-local paths.
sed -n '/^asb_migrate_governor_conf() {/,/^}/p' "$ROOT_DIR/service.sh" > "$TMP/migrate_fn.sh"
[ -s "$TMP/migrate_fn.sh" ] || fail "cannot extract production migration function"
asb_log() { printf '%s\n' "$*" >> "$TMP/migrate.log"; }
# shellcheck disable=SC1090
source "$TMP/migrate_fn.sh"
asb_migrate_governor_conf

need_line "$MODDIR/config/.schema_version" '20'
find "$MODDIR/config" -maxdepth 1 -name 'governor.conf.bak.schema17.*' | grep . >/dev/null || fail "V62 backup missing"
for line in \
  'sustained_temp_enter=64' \
  'sustained_temp_ceiling=66' \
  'sustained_temp_mode=manual' \
  'smart_battery_bias=420'; do
  need_line "$MODDIR/config/governor.conf" "$line"
done
for key in "${V62_ONLY_MISSING[@]}"; do
  expected=$(grep -m1 "^[[:space:]]*${key}=" "$MODDIR/config/governor.conf.shipped")
  [ -n "$expected" ] || fail "missing shipped V64 default for $key"
  need_line "$MODDIR/config/governor.conf" "$expected"
done
if ! awk '/^[[:space:]]*#/ || /^[[:space:]]*$/ {next} {p=index($0,"="); if(!p)next; k=substr($0,1,p-1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k); if(++seen[k]>1)bad=1} END{exit bad}' "$MODDIR/config/governor.conf"; then
  fail "migration left duplicate keys"
fi

# Re-running migration must be a no-op once marker 20 is committed.
first_sum=$(sha256sum "$MODDIR/config/governor.conf" | awk '{print $1}')
asb_migrate_governor_conf
second_sum=$(sha256sum "$MODDIR/config/governor.conf" | awk '{print $1}')
[ "$first_sum" = "$second_sum" ] || fail "migration is not idempotent at schema 20"

# The V64 safe writer must accept and atomically update an added V64 key afterwards.
MODDIR="$MODDIR" ASB_CONFIG_STATE="$STATE" sh "$ROOT_DIR/runtime/asb_config_safe.sh" set gnss_trim 1 >/dev/null
need_line "$MODDIR/config/governor.conf" 'gnss_trim=1'
need_line "$STATE/config_last_txn" 'result_class=success'

echo "PASS V62-to-V64 migration contract"
)

t_perf_thermal_migration_test38() (
# test38: Performance moved from the coolest thermal band (48/42, hot guard 58) to the generic one
# (65/52, hot guard 68). governor.conf survives a restored backup or an imported config, so the
# boot migration in service.sh moves values still at the old preset and leaves every other value:
# the old preset moves; a user's own entry temperature keeps the pair (a lone exit of 52 above a
# user enter of 50 would fail validation) while a guard still at 58 moves; a user's guard stays;
# a current config and a second run change nothing; the shipped configs carry the new band.
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/asb_perf_mig.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL perf thermal migration: $*" >&2; exit 1; }
val() { sed -n "s/^[[:space:]]*$2=//p" "$1" | head -n 1; }
for c in config/governor.conf config/governor.conf.shipped; do
  for kv in perf_sustained_temp_enter=65 perf_sustained_temp_exit=52 perf_hot_guard_temp=68 \
            balanced_sustained_temp_enter=54 balanced_sustained_temp_exit=48 sustained_temp_enter=65 sustained_temp_exit=52; do
    grep -qx "$kv" "$ROOT_DIR/$c" || fail "$c lacks $kv"
  done
done
sed -n '/^asb_migrate_perf_thermal() {/,/^}/p' "$ROOT_DIR/service.sh" > "$TMP/fn.sh"
[ -s "$TMP/fn.sh" ] || fail "cannot extract asb_migrate_perf_thermal from service.sh"
grep -q '^asb_migrate_perf_thermal$' "$ROOT_DIR/service.sh" || fail "service.sh does not run the migration"
_g="$(grep -n 'asb_config_guard.sh" check' "$ROOT_DIR/service.sh" | head -n 1 | cut -d: -f1)"
_m="$(grep -n '^asb_migrate_perf_thermal$' "$ROOT_DIR/service.sh" | cut -d: -f1)"
[ -n "$_g" ] && [ "$_m" -gt "$_g" ] || fail "the migration runs before the config guard's restore"
asb_log() { printf '%s\n' "$*" >> "$TMP/log"; }
MODDIR="$TMP/mod"
# shellcheck disable=SC1090
. "$TMP/fn.sh"
mk() {
  sed -e "s/^perf_sustained_temp_enter=.*/perf_sustained_temp_enter=$1/" \
      -e "s/^perf_sustained_temp_exit=.*/perf_sustained_temp_exit=$2/" \
      -e "s/^perf_hot_guard_temp=.*/perf_hot_guard_temp=$3/" "$ROOT_DIR/config/governor.conf" > "$4"
}
# The old preset moves as a whole.
mk 48 42 58 "$TMP/a.conf"
asb_migrate_perf_thermal "$TMP/a.conf"
[ "$(val "$TMP/a.conf" perf_sustained_temp_enter)/$(val "$TMP/a.conf" perf_sustained_temp_exit)/$(val "$TMP/a.conf" perf_hot_guard_temp)" = 65/52/68 ] \
  || fail "old preset not migrated: $(grep '^perf_' "$TMP/a.conf" | tr '\n' ' ')"
cmp -s "$TMP/a.conf" "$ROOT_DIR/config/governor.conf" || fail "the migrated preset differs from the shipped config elsewhere"
grep -q 'enter/exit 48/42 -> 65/52, hot guard 58 -> 68' "$TMP/log" || fail "no log line: $(cat "$TMP/log")"
# A user's own entry temperature keeps the pair; the guard still at the old preset moves.
mk 50 42 58 "$TMP/b.conf"
asb_migrate_perf_thermal "$TMP/b.conf"
[ "$(val "$TMP/b.conf" perf_sustained_temp_enter)/$(val "$TMP/b.conf" perf_sustained_temp_exit)/$(val "$TMP/b.conf" perf_hot_guard_temp)" = 50/42/68 ] \
  || fail "a user-changed pair was moved: $(grep '^perf_' "$TMP/b.conf" | tr '\n' ' ')"
# A user's own guard stays while the old pair moves.
mk 48 42 62 "$TMP/c.conf"
asb_migrate_perf_thermal "$TMP/c.conf"
[ "$(val "$TMP/c.conf" perf_sustained_temp_enter)/$(val "$TMP/c.conf" perf_sustained_temp_exit)/$(val "$TMP/c.conf" perf_hot_guard_temp)" = 65/52/62 ] \
  || fail "a user-changed guard was moved: $(grep '^perf_' "$TMP/c.conf" | tr '\n' ' ')"
# Current config and a second run: byte for byte unchanged, nothing logged.
cp "$ROOT_DIR/config/governor.conf" "$TMP/d.conf"
: > "$TMP/log"
asb_migrate_perf_thermal "$TMP/d.conf"
asb_migrate_perf_thermal "$TMP/a.conf"
cmp -s "$TMP/d.conf" "$ROOT_DIR/config/governor.conf" || fail "a current config was rewritten"
cmp -s "$TMP/a.conf" "$ROOT_DIR/config/governor.conf" || fail "the migration is not idempotent"
[ ! -s "$TMP/log" ] || fail "a no-op migration logged: $(cat "$TMP/log")"
ls "$TMP"/*.perfmig.* >/dev/null 2>&1 && fail "a temporary file was left behind"
# Missing file: no error.
asb_migrate_perf_thermal "$TMP/missing.conf" || fail "a missing config is an error"
echo "PASS perf thermal migration test38: the old Performance preset (48/42, guard 58) moves to 65/52/68 after the config guard, the pair only together; user values, a current config and a second run are left unchanged"
)

t_v64_hardening_contract() (
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
WRITER="$ROOT_DIR/runtime/asb_config_safe.sh"
BACKUP="$ROOT_DIR/tools/asb_config_backup.sh"
WEBUI="$ROOT_DIR/webroot/index.html"
TEST_WF="$ROOT_DIR/.github/workflows/build-test.yml"
RELEASE_WF="$ROOT_DIR/.github/workflows/build-release.yml"
MODULE_PROP="$ROOT_DIR/module.prop"
INSTALL="$ROOT_DIR/common/install.sh"
DIAG="$ROOT_DIR/tools/asb_diag.sh"
LINT="$ROOT_DIR/tools/asb_lint.sh"
REFERENCE_MODEL="$ROOT_DIR/docs/reference_models/asb_allocator_reference_model.py"
REFERENCE_DOC="$ROOT_DIR/docs/reference_models.md"
PROFILE_CORE="$ROOT_DIR/runtime/profile_core.sh"
BLUR_APPLY="$ROOT_DIR/runtime/asb_blur_apply.sh"
SERVICE="$ROOT_DIR/service.sh"
need() { grep -Fq -- "$2" "$1" || { echo "FAIL: $1 missing [$2]" >&2; exit 1; }; }
absent() { ! grep -Fq -- "$2" "$1" || { echo "FAIL: $1 still contains [$2]" >&2; exit 1; }; }

# Lock evidence and recovery must use the same canonical directory the writer acquires.
need "$WRITER" 'LOCK="$STATE/config.lock"'
need "$WRITER" 'LOCK_WAIT_TICKS="${ASB_CONFIG_LOCK_WAIT_TICKS:-100}"'
need "$WRITER" 'LOCK_STALE_S="${ASB_CONFIG_LOCK_STALE_S:-30}"'
need "$WRITER" '_lock_reclaim_stale()'
need "$WRITER" 'mv "$LOCK" "$_old"'
need "$WRITER" 'lock_path=config.lock'
need "$WRITER" 'lock_recovered=$_LOCK_RECOVERED'
absent "$WRITER" '$STATE/lock/pid'

# Profile manager is closed-name, checksum-protected and always restores through writer import.
need "$BACKUP" '_profile_ok()'
need "$BACKUP" 'config_profiles'
need "$BACKUP" 'profile checksum mismatch or absent'
# Exact writer call prevents a future direct sed/echo restore implementation.
need "$BACKUP" 'sh "$WRITER" import "$_in" "$SNAPSHOT" "$@"'
need "$BACKUP" 'list|create|replace|preview|restore|delete'
need "$BACKUP" 'ASB_SMART_PROFILE_SCHEMA=3'
need "$BACKUP" "'# ASB_SMART_PROFILE_SCHEMA=1'|'# ASB_SMART_PROFILE_SCHEMA=2'|'# ASB_SMART_PROFILE_SCHEMA=3'"
need "$BACKUP" '_smart_file_ok()'
need "$BACKUP" 'buckets.bin.bak'
need "$BACKUP" 'smart_mode_enabled'
need "$BACKUP" 'session_history.jsonl'
need "$BACKUP" 'session_stats.json'
need "$BACKUP" 'pstats_battery.json'
need "$BACKUP" '_smart_max_bytes()'
need "$BACKUP" 'smart_restore()'
need "$BACKUP" '.smart_restore.stage.$$'
need "$BACKUP" 'smart_learning=restored'
need "$BACKUP" 'smart_learning_files=$_n'
need "$BACKUP" 'smart_learning_bytes=$_total'
need "$BACKUP" '_migrate_legacy_external()'
need "$BACKUP" 'asb_settings_backup.conf'

# UI must use the helper and object result handling; the former one-file /sdcard flow is gone.
need "$WEBUI" "const CFG_PROFILE_HELPER = MD + '/tools/asb_config_backup.sh';"
need "$WEBUI" 'data-i18n="cfg_profile_save_short"'
need "$WEBUI" 'data-i18n="cfg_profile_load_short"'
absent "$WEBUI" 'data-i18n="cfg_profile_storage_hint"'
need "$WEBUI" 'function cfgProfileNameOK(name)'
need "$WEBUI" ' cfgProfileArgs()'
need "$WEBUI" "' restore '"
need "$WEBUI" 'function cfgProfilePaintYield()'
need "$WEBUI" '_cfgProfile.busy = true;'
need "$WEBUI" 'await cfgProfilePaintYield();'
need "$WEBUI" "T('cfg_profile_apply_wait','Please wait while ASB restores every saved setting. Do not close this window.')"
absent "$WEBUI" 'cfgProfilePreview'
absent "$WEBUI" 'cfg_profile_prepare_apply'
need "$WEBUI" 'r.errno !== 0'
absent "$WEBUI" 'CFG_BACKUP_PATH'
need "$WEBUI" 'cfg_profile_smart_saved'
# fix142: the apply outcome reads smart_learning=<state> by key and names each state.
need "$WEBUI" "cfgProfileKV(detail, 'smart_learning')"
need "$WEBUI" "restored: T('cfg_res_smart_restored'"
# night_modem_idle is read after governor config reload, so it must never fall through to
# the generic reboot-only metadata path.
need "$WEBUI" 'night_modem_idle:APPLY_LIVE'
need "$WEBUI" "'night_quiet_enable','night_modem_idle'"
need "$LINT" 'cards missing APPLY_MODE'
need "$LINT" 'locales missing global WebUI strings'

# `disable_blur=0` is a true user-owned stock/no-touch display state.  In particular, no
# post-boot WindowManager transaction may re-resolve a vendor screen-scale/density override.
# Explicit blur-off and an explicit WebUI return-to-stock action remain supported.
need "$PROFILE_CORE" '0) : ;;  # stock mode does not touch WindowManager or display configuration'
absent "$PROFILE_CORE" '0) asb_settings_put global disable_window_blurs 0'
# V67-test14: with blur off chosen, the profile pass writes the setting and pokes WindowManager
# only when the setting is not there yet, and never in the first minutes of a boot - it ran
# `wm disable-blur true` on every boot and four times on every profile switch.
_bl="$(mktemp -d)"
sed -n '/^_asb_ux_uptime_s() {$/,/^}$/p' "$PROFILE_CORE" > "$_bl/f.sh"
awk '/_blur_want="\$\(grep/ { on = 1 } on { print } on && /^  esac$/ { exit }' "$PROFILE_CORE" > "$_bl/b.sh"
grep -q 'wm disable-blur true' "$_bl/b.sh" && grep -q '^_asb_ux_uptime_s() {$' "$_bl/f.sh" || { echo "FAIL: the profile blur block was not extracted" >&2; exit 1; }
for _bsh in sh dash mksh "busybox ash"; do
  command -v ${_bsh%% *} >/dev/null 2>&1 || continue
  for _bc in "1 1 1 600 -" "1 null 1 600 put,wm" "1 0 1 600 put,wm" "1 0 1 60 put" "1 0 0 600 put" "0 0 1 600 -" "0 1 1 600 -"; do
    set -- $_bc
    printf 'disable_blur=%s\n' "$1" > "$_bl/conf"
    : > "$_bl/log"
    _bo="$(BL_LIVE="$2" BL_BOOT="$3" BL_UP="$4" BL_LOG="$_bl/log" $_bsh -c '
      settings() { [ "$1" = get ] && echo "$BL_LIVE"; return 0; }
      asb_settings_put() { printf "put," >> "$BL_LOG"; }
      wm() { printf "wm," >> "$BL_LOG"; }
      getprop() { echo "$BL_BOOT"; }
      . "$1"; [ "$(_asb_ux_uptime_s)" -ge 0 ] || echo bad-uptime
      _asb_ux_uptime_s() { echo "$BL_UP"; }
      _ux_conf="$2"; . "$3"; :' x "$_bl/f.sh" "$_bl/conf" "$_bl/b.sh" 2>&1)" || true
    _bo="$_bo$(cat "$_bl/log")"; _bo="${_bo%,}"; [ -n "$_bo" ] || _bo=-
    [ "$_bo" = "$5" ] || { echo "FAIL: $_bsh: blur want=$1 live=$2 boot=$3 uptime=$4 did '$_bo', expected '$5'" >&2; rm -rf "$_bl"; exit 1; }
  done
done
rm -rf "$_bl"
# V67-test14: a profile that forces the Wi-Fi power save (Performance: off, Battery: on) notes
# what was there, and the next "auto" profile puts it back - Performance used to leave the radio
# awake between beacons on every later profile.
_wf="$(mktemp -d)"
sed -n '/^asb_apply_wifi() {$/,/^}$/p' "$PROFILE_CORE" > "$_wf/f.sh"
grep -q 'wifipm_profile' "$_wf/f.sh" || { echo "FAIL: asb_apply_wifi was not extracted" >&2; exit 1; }
for _wsh in sh dash mksh "busybox ash"; do
  command -v ${_wsh%% *} >/dev/null 2>&1 || continue
  rm -rf "$_wf/d"; mkdir -p "$_wf/d"; echo on > "$_wf/iw"; echo 1 > "$_wf/pm"
  _wo="$(ASB_DATA_DIR="$_wf/d" ASB_WLAN_PM_NODE="$_wf/pm" WF_IW="$_wf/iw" $_wsh -c '
    has() { return 0; }; asb_feature_enabled() { return 0; }; ip() { :; }
    writef_retry() { echo "$2" > "$1"; }
    iw() { if [ "$3" = get ]; then echo "Power save: $(cat "$WF_IW")"; elif [ "$3" = set ] && [ "$4" = power_save ]; then echo "$5" > "$WF_IW"; fi; }
    st() { printf "%s:%s%s " "$(cat "$WF_IW")" "$(cat "$ASB_WLAN_PM_NODE")" "$([ -s "$ASB_DATA_DIR/wifipm_profile" ] && echo m)"; }
    . "$1"; WIFI_TXQLEN=1000; WIFI_COUNTRY=
    WIFI_PM_MODE=auto; asb_apply_wifi; st          # nothing forced yet: untouched
    WIFI_PM_MODE=off;  asb_apply_wifi; st          # Performance
    WIFI_PM_MODE=off;  asb_apply_wifi; st          # applied again: the note keeps the first state
    WIFI_PM_MODE=auto; asb_apply_wifi; st          # Smart: back to what it was
    WIFI_PM_MODE=auto; asb_apply_wifi; st
    echo off > "$WF_IW"; echo 0 > "$ASB_WLAN_PM_NODE"   # a ROM that ships it off
    WIFI_PM_MODE=on;   asb_apply_wifi; st          # Battery
    WIFI_PM_MODE=off;  asb_apply_wifi; st          # Battery -> Performance: still the ROM state noted
    WIFI_PM_MODE=auto; asb_apply_wifi; st' x "$_wf/f.sh" 2>&1)" || true
  [ "$_wo" = "on:1 off:0m off:0m on:1 on:1 on:1m off:0m off:0 " ] || { echo "FAIL: $_wsh: Wi-Fi power save across profiles: '$_wo'" >&2; rm -rf "$_wf"; exit 1; }
done
rm -rf "$_wf"
# V67-test14: the boot reinforce does not write the profile watermark over the Smart tuner's
# screen-off hold (the rule profile_core.sh already had).
_vm="$(mktemp -d)"
sed -n '/^apply_vm() {$/,/^}$/p' "$SERVICE" > "$_vm/f.sh"
grep -q 'wmark_restore' "$_vm/f.sh" || { echo "FAIL: apply_vm does not know the tuner's watermark hold" >&2; exit 1; }
for _vsh in sh dash mksh "busybox ash"; do
  command -v ${_vsh%% *} >/dev/null 2>&1 || continue
  for _vc in "smart 1 hold:60" "smart 0 write:60" "balanced 1 write:60"; do
    set -- $_vc
    rm -f "$_vm/wr" "$_vm/log"; [ "$2" = 1 ] && echo 10 > "$_vm/wr"
    ASB_PROFILE="$1" ASB_WMARK_RESTORE="$_vm/wr" VM_LOG="$_vm/log" MODDIR="$_vm/none" $_vsh -c '
      asb_cam_guard_active() { return 1; }; asb_apply_io_vm() { :; }; asb_log() { :; }; writef_retry() { :; }
      sysctlw() { [ "$1" = vm.watermark_scale_factor ] && echo "write:$2" > "$VM_LOG"; return 0; }
      _P_SWAP=35; _P_DEXP=1; _P_DWB=1; _P_VFS=1; _P_STATINT=1; _P_WMARK=60; _P_MINFREE=1; VM_PAGE_CLUSTER=0
      . "$1"; apply_vm' x "$_vm/f.sh" >/dev/null 2>&1 || true
    _vo="$(cat "$_vm/log" 2>/dev/null || true)"; [ -n "$_vo" ] || _vo="hold:$(cat "$_vm/wr" 2>/dev/null || true)"
    [ "$_vo" = "$3" ] || { echo "FAIL: $_vsh: apply_vm profile=$1 hold=$2 did '$_vo', expected '$3'" >&2; rm -rf "$_vm"; exit 1; }
  done
done
rm -rf "$_vm"
need "$BLUR_APPLY" 'ASB_BLUR_BOOT_SYNC=0'
need "$BLUR_APPLY" '[ "${1:-}" = "--boot" ] && ASB_BLUR_BOOT_SYNC=1'
need "$BLUR_APPLY" 'elif [ "$ASB_BLUR_BOOT_SYNC" != "1" ]; then'
need "$BLUR_APPLY" 'wm disable-blur false >/dev/null 2>&1 || true'
need "$SERVICE" 'sh "$MODDIR/runtime/asb_blur_apply.sh" --boot >/dev/null 2>&1'
need "$SERVICE" 'elif [ "$_asb_blur_want" = "1" ]; then'
absent "$SERVICE" 'Re-assert BOTH directions, not just "off".'

# The former pytest file was a standalone reference implementation, not coverage of ASB C
# code. Keep it explicitly documented outside tests rather than pretending an unused Python
# dependency validates governor behaviour.
[ -f "$REFERENCE_MODEL" ] || { echo "FAIL: missing allocator reference model" >&2; exit 1; }
[ -f "$REFERENCE_DOC" ] || { echo "FAIL: missing reference-model boundary documentation" >&2; exit 1; }
need "$REFERENCE_DOC" '**not** executable tests of the AutoSystemBoost production implementation'
need "$REFERENCE_DOC" 'must be a host C harness'
if find "$ROOT_DIR/tests" -maxdepth 1 -type f -name '*invariant_asb_governor*' | grep . >/dev/null; then
  echo "FAIL: pytest reference model remains under tests" >&2; exit 1
fi
if grep -RIlE '^[[:space:]]*import[[:space:]]+pytest([[:space:]]|$)' "$ROOT_DIR/tests" 2>/dev/null | grep . >/dev/null; then
  echo "FAIL: pytest-dependent reference material remains under tests" >&2; exit 1
fi

# Test identity changes only after rsync in package staging. It keeps the public
# versionCode so V65-test1 can be manually flashed over V65; public source/OTA stay unchanged.
need "$TEST_WF" 'test_sequence:'
need "$TEST_WF" 'Positive test sequence after this public release'
need "$TEST_WF" 'TEST_SEQ_INPUT: ${{ inputs.test_sequence }}'
need "$TEST_WF" 'TEST_SEQ="${TEST_SEQ_INPUT:-}"'
need "$TEST_WF" 'TEST_CODE="$BASE_CODE"'
need "$TEST_WF" 'ASB_VER="${BASE_VER}-test${TEST_SEQ}"'
need "$TEST_WF" 'sed -i "s/^version=.*/version=${ASB_VER}/" "$PKG_TEST/module.prop"'
need "$TEST_WF" 'grep -qx "versionCode=${BASE_CODE}" "$PKG_TEST/module.prop"'
absent "$TEST_WF" 'TEST_CODE=$((BASE_CODE + TEST_SEQ))'
absent "$TEST_WF" 'one integer from 1 to 9'
need "$TEST_WF" 'name: ASB-${{ env.ASB_VER }}'
[ ! -e "$ROOT_DIR/.github/workflows/build-debug.yml" ] || { echo 'FAIL: separate debug workflow remains' >&2; exit 1; }

# Execute the workflow's real validation fragment: every positive decimal testN identifier
# is valid, but ambiguous/unsafe spellings must never become filenames or shell input.
TMP_TEST_GATE="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST_GATE"' EXIT HUP INT TERM
sed -n '/^          TEST_SEQ="${TEST_SEQ_INPUT:-}"$/,/^          TEST_CODE="$BASE_CODE"$/p' "$TEST_WF" > "$TMP_TEST_GATE/gate.sh"
[ -s "$TMP_TEST_GATE/gate.sh" ] || { echo 'FAIL: test workflow validation fragment missing' >&2; exit 1; }
test_sequence_valid() (
  BASE_CODE=640 TEST_SEQ_INPUT="$1"
  . "$TMP_TEST_GATE/gate.sh"
  [ "$TEST_SEQ" = "$1" ]
)
for _valid_seq in 1 9 10 42 999999999; do
  test_sequence_valid "$_valid_seq" || { echo "FAIL: valid test sequence rejected: $_valid_seq" >&2; exit 1; }
done
for _invalid_seq in '' 0 00 01 -1 +1 1.0 test10 '10 '; do
  if test_sequence_valid "$_invalid_seq" >"$TMP_TEST_GATE/invalid.out" 2>&1; then
    echo "FAIL: invalid test sequence accepted: $_invalid_seq" >&2
    exit 1
  fi
done
if ( BASE_CODE=64x TEST_SEQ_INPUT=10 . "$TMP_TEST_GATE/gate.sh" ) >"$TMP_TEST_GATE/invalid-base-code.out" 2>&1; then
  echo 'FAIL: non-decimal module versionCode accepted by test gate' >&2
  exit 1
fi

# Public module identity: only the FORMAT is pinned here (fix215). The exact version and
# versionCode are metadata the owner edits on his own schedule - a hard pin on the values
# (V65/65214) failed CI builds whose checkout simply had not merged the bump yet, which is
# precisely "module.prop must not influence the build". The update.json agreement moved to
# the release workflow for the same reason (see the fix213 block and build-release.yml).
grep -qE '^version=V[0-9]+(-[A-Za-z0-9.]+)?$' "$MODULE_PROP" || { echo 'FAIL: module.prop version is not V<number>' >&2; exit 1; }
grep -qE '^versionCode=[0-9]+$' "$MODULE_PROP" || { echo 'FAIL: module.prop versionCode is not decimal' >&2; exit 1; }

# Release publication must validate the immutable public identity rather than patching it from
# an arbitrary GitHub tag. Exercise the literal workflow fragment under safe subshell fixtures.
need "$RELEASE_WF" '- name: Validate release tag'
need "$RELEASE_WF" 'GITHUB_EVENT_NAME'
need "$RELEASE_WF" 'GITHUB_REF_TYPE'
need "$RELEASE_WF" 'does not match module version'
absent "$RELEASE_WF" 'sed -i "s/^version=.*/version=${TAG}/" module.prop'
TMP_RELEASE_GATE="$(mktemp -d)"
trap 'rm -rf "$TMP_TEST_GATE" "$TMP_RELEASE_GATE"' EXIT HUP INT TERM
sed -n '/^          TAG="${GITHUB_REF_NAME:-}"$/,/^          fi$/p' "$RELEASE_WF" | sed 's/^          //' > "$TMP_RELEASE_GATE/gate.sh"
[ -s "$TMP_RELEASE_GATE/gate.sh" ] || { echo 'FAIL: release workflow identity gate missing' >&2; exit 1; }
release_identity_valid() (
  cd "$ROOT_DIR"
  GITHUB_REF_NAME="$1" GITHUB_EVENT_NAME="$2" GITHUB_REF_TYPE="$3"
  . "$TMP_RELEASE_GATE/gate.sh"
)
# workflow_dispatch uses the selected branch as ref name; it must not be treated as a
# release tag and therefore must pass for main or any other branch.
for _manual_ref in '' main develop maintenance/V64; do
  release_identity_valid "$_manual_ref" workflow_dispatch branch || { echo "FAIL: manual branch build rejected: $_manual_ref" >&2; exit 1; }
done
# GitHub Release and tag-ref runs may publish an asset, so only spellings of the module.prop version are valid.
for _valid_tag in V67 v67 67; do
  release_identity_valid "$_valid_tag" release tag || { echo "FAIL: accepted release tag rejected: $_valid_tag" >&2; exit 1; }
  release_identity_valid "$_valid_tag" push tag || { echo "FAIL: accepted tag ref rejected: $_valid_tag" >&2; exit 1; }
done
for _invalid_tag in '' main V66 v66 66 V68 v68 68 debug10 'V67 '; do
  if release_identity_valid "$_invalid_tag" release tag >"$TMP_RELEASE_GATE/invalid-tag.out" 2>&1; then
    echo "FAIL: mismatched release tag accepted: $_invalid_tag" >&2
    exit 1
  fi
done

# Installer and diagnostics expose, but do not alter, the actual config migration result.
need "$INSTALL" 'ASB_CONFIG_MIGRATION_MODE=unknown'
need "$INSTALL" 'ASB_CONFIG_MIGRATION_MODE=fresh'
need "$INSTALL" 'ASB_CONFIG_MIGRATION_MODE=preserved'
need "$INSTALL" 'last_install_state'
need "$INSTALL" 'asb_prepare_webui_first_install()'
need "$INSTALL" 'Full component set prepared; optional tweaks remain at stock.'
absent "$INSTALL" 'All components are prepared. Optional tweaks stay stock until you choose them in WebUI.'
need "$INSTALL" 'ASB_DSP_REGISTRATION_DONE'
need "$INSTALL" 'ui_print "      + DSP: $(printf "${ASB_L_DSP_REG_N'
need "$INSTALL" 'ASB_AUDIO_CLONE_DEFER=1'
need "$INSTALL" 'ASB_L_MIRROR_AUDIO_TOTAL'
need "$INSTALL" 'asb_neutralise_fresh_install'
absent "$INSTALL" 'asb_choose_cat AUDIO'
need "$DIAG" 'last install: config='

for f in "$ROOT_DIR"/webroot/i18n/*.json; do
  need "$f" '"cfg_profile_name"'
  need "$f" '"cfg_profile_restored"'
  need "$f" '"cfg_profile_save"'
  need "$f" '"cfg_profile_load"'
  need "$f" '"cfg_profile_save_short"'
  need "$f" '"cfg_profile_load_short"'
  # EN/RU carry the dedicated Smart strings; other locales fall back to English through T().
done
cmp -s "$ROOT_DIR/tools/asb_diag.sh" "$ROOT_DIR/system/bin/asbdiag" || { echo 'FAIL: asbdiag copies differ' >&2; exit 1; }
echo 'PASS V64 hardening contract'
)

t_v64_p0_contract() (
# V64 P0 regression contract: actual Trial transaction + thermal producer/consumer safety.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/asb_v64_p0_contract.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# --- Thermal consensus/state/asbdiag contract --------------------------------------------
MET="$ROOT/src/asb_metrics.h"
GOV="$ROOT/src/asb_governor.c"
DIAG="$ROOT/tools/asb_diag.sh"
BIN_DIAG="$ROOT/system/bin/asbdiag"

cmp -s "$DIAG" "$BIN_DIAG" || fail "asbdiag copies differ"
grep -Fq 'thermal_control_source=' "$GOV" || fail "state misses thermal_control_source"
grep -Fq 'thermal_source_confidence=' "$GOV" || fail "state misses thermal_source_confidence"
grep -Fq 'thermal_peer_hi=' "$GOV" || fail "state misses thermal_peer_hi"
grep -Fq 'thermal_peer_lo=' "$GOV" || fail "state misses thermal_peer_lo"
grep -Fq 'thermal_peer_n=' "$GOV" || fail "state misses thermal_peer_n"
grep -Fq 'thermal_consensus=' "$GOV" || fail "state misses thermal_consensus"
grep -Fq 'thermal_spike_holds=' "$GOV" || fail "state misses thermal spike hold count"
grep -Fq 'thermal_spike_last_c=' "$GOV" || fail "state misses thermal spike candidate"
grep -Fq '\"thermal_spike_holds\"' "$GOV" || fail "JSON misses thermal spike hold count"
grep -Fq 'thermal_spike_holds=' "$DIAG" || fail "diag misses thermal spike holds"
grep -Fq 'a repeated high reading is accepted on the next tick' "$DIAG" || fail "diag omits sustained-heat acceptance"
grep -Fq "^thermal_control_source=" "$DIAG" || fail "diag reads stale thermal_cpu_type key"
grep -Fq "^thermal_source_confidence=" "$DIAG" || fail "diag reads stale thermal_src_conf key"
grep -Fq "^thermal_peer_hi=" "$DIAG" || fail "diag misses peer high"
grep -Fq "^thermal_peer_lo=" "$DIAG" || fail "diag misses peer low"
! grep -Fq 't->cpu_max_c = hi' "$MET" || fail "non-CPU peer still replaces CPU control"
# Board read must precede consensus; peer telemetry must reset for a no-peer tick.
board_line=$(grep -n 'Board must be read before consensus' "$MET" | head -1 | cut -d: -f1)
cons_line=$(grep -n 'Thermal consensus v2:' "$MET" | head -1 | cut -d: -f1)
[ -n "$board_line" ] && [ -n "$cons_line" ] && [ "$board_line" -lt "$cons_line" ] || fail "board read order is stale"
grep -Fq 'g_thermal_peer_n  = 0;' "$MET" || fail "peer count is not reset"
grep -Fq "g_thermal_consensus_note[0] = '\\0';" "$MET" || fail "consensus note is not reset"
grep -Fq 'if (z < 0 || z == g_thermal_cpu_zone) continue;' "$MET" || fail "spike peer check can count the control sensor itself"
grep -Fq 'if (!g_thermal_spike_hold_active && !used_fallback &&' "$MET" || fail "spike hold is not limited to one read"
grep -Fq 'g_thermal_spike_hold_active = 0;' "$MET" || fail "spike hold latch is never cleared"
pass "thermal state/diagnostic and non-CPU control contract"

# --- Trial transaction contract ------------------------------------------------------------
MOD="$TMP/mod"
STATE="$TMP/state"
mkdir -p "$MOD/config" "$MOD/runtime" "$STATE"
cp "$ROOT/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT/runtime/asb_config_safe.sh" "$MOD/runtime/asb_config_safe.sh"
cp "$ROOT/runtime/asb_trial.sh" "$MOD/runtime/asb_trial.sh"
cp "$ROOT/runtime/asb_apply_ledger.sh" "$MOD/runtime/asb_apply_ledger.sh"
chmod 0755 "$MOD/runtime/asb_config_safe.sh" "$MOD/runtime/asb_trial.sh"
TRIAL="sh $MOD/runtime/asb_trial.sh"
get_conf() { awk -F= -v k="$1" '$1 ~ /^[[:space:]]*[A-Za-z0-9_]+[[:space:]]*$/ {x=$1; gsub(/^[[:space:]]+|[[:space:]]+$/, "", x); if(x==k){v=$2; sub(/#.*/,"",v); gsub(/^[[:space:]]+|[[:space:]]+$/, "",v); print v; exit}}' "$MOD/config/governor.conf"; }

old_doze=$(get_conf doze_level)
case "$old_doze" in moderate) new_doze=stock ;; *) new_doze=moderate ;; esac
ASB_CONFIG_STATE="$STATE" MODDIR="$MOD" $TRIAL start doze_level "$new_doze" 1 >/dev/null || fail "trial start rejected valid setting"
[ "$(get_conf doze_level)" = "$new_doze" ] || fail "trial start did not apply config"
[ -f "$STATE/trial/doze_level.trial" ] || fail "trial record absent after apply"
ASB_CONFIG_STATE="$STATE" MODDIR="$MOD" $TRIAL confirm doze_level >/dev/null || fail "trial confirm failed"
[ -f "$STATE/trial/doze_level.kept" ] || fail "kept record absent after confirm"
[ "$(get_conf doze_level)" = "$new_doze" ] || fail "confirm changed accepted value"

old_gnss=$(get_conf gnss_trim)
case "$old_gnss" in 0) new_gnss=1 ;; *) new_gnss=0 ;; esac
ASB_CONFIG_STATE="$STATE" MODDIR="$MOD" $TRIAL start gnss_trim "$new_gnss" 1 >/dev/null || fail "second trial start failed"
[ "$(get_conf gnss_trim)" = "$new_gnss" ] || fail "second trial did not apply"
ASB_CONFIG_STATE="$STATE" MODDIR="$MOD" $TRIAL revert gnss_trim >/dev/null || fail "trial revert failed"
[ "$(get_conf gnss_trim)" = "$old_gnss" ] || fail "trial revert did not restore exact previous value"
[ ! -f "$STATE/trial/gnss_trim.trial" ] || fail "trial record removed only after failed/unfinished revert"

# Malformed/path-like keys are rejected before any state path is created.
if ASB_CONFIG_STATE="$STATE" MODDIR="$MOD" $TRIAL start '../escaped' 1 1 >/dev/null 2>&1; then
  fail "path-like trial key accepted"
fi
[ ! -e "$STATE/escaped.trial" ] && [ ! -e "$STATE/escaped.before" ] || fail "path-like trial key escaped trial directory"
# Allowlisted key with invalid config scalar must not become an active trial.
if ASB_CONFIG_STATE="$STATE" MODDIR="$MOD" $TRIAL start doze_level invalid 1 >/dev/null 2>&1; then
  fail "invalid config value accepted by trial"
fi
[ ! -f "$STATE/trial/doze_level.trial" ] || fail "failed start created active trial"
pass "Trial allowlist, apply/read-back, confirm, revert and path protection contract"

echo "ALL V64 P0 CONTRACTS PASSED"
)

t_v64_webui_trial_ledger_contract() (
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
python3 - "$ROOT" <<'ASB_PY_EOF'
"""Host contract for the V64 Trial/Ledger WebUI safety surface."""
from pathlib import Path
import json
import re
import sys

ROOT = Path(sys.argv[1])
HTML = (ROOT / 'webroot/index.html').read_text(encoding='utf-8')
TRIAL = (ROOT / 'runtime/asb_trial.sh').read_text(encoding='utf-8')
errors = []

def require(needle: str, message: str) -> None:
    if needle not in HTML:
        errors.append(message)

def before(first: str, second: str, message: str) -> None:
    a, b = HTML.find(first), HTML.find(second)
    if a < 0 or b < 0 or a >= b:
        errors.append(message)

# WebUI bridge contract: ksu.exec resolves {errno, stdout, stderr}; a shell failure does not
# reject the Promise. Trial/Ledger must therefore never treat a result object as a string.
require("ok({errno:e, stdout:o || '', stderr:r || ''})", 'run() result object contract missing')
require("function runText(result)", 'missing safe bridge output helper')
require("function runOk(result)", 'missing bridge errno helper')
require("const raw = (result && result.stdout) || '';", 'ledger/trial loader does not use run().stdout')
require("if (!runOk(pv))", 'preview failure is not checked before confirmation')
require("if (!runOk(out))", 'trial start/action does not check run().errno')
require("const text = runText(out);", 'trial command output is not normalized from stdout/stderr')

# UI Trial keys must exactly match the runtime allowlist. A button without backend support is a
# release blocker because it promises a transaction that the device will always reject.
ui_match = re.search(r"const TRIAL_KEYS\s*=\s*\[([^]]*)\]", HTML, re.S)
ui_keys = set(re.findall(r"'([A-Za-z][A-Za-z0-9_]*)'", ui_match.group(1) if ui_match else ''))
backend_match = re.search(r"_trial_key_allowed\(\) \{.*?case .*? in\s*(.*?)\)\s*return 0", TRIAL, re.S)
backend_text = (backend_match.group(1) if backend_match else '').replace('\\\n', ' ')
backend_keys = set(re.findall(r"[A-Za-z][A-Za-z0-9_]*", backend_text))
if ui_keys != backend_keys:
    errors.append(f'Trial key mismatch: UI-only={sorted(ui_keys-backend_keys)}, backend-only={sorted(backend_keys-ui_keys)}')
if 'perf_ceiling_pct' in ui_keys:
    errors.append('perf_ceiling_pct shown as Trial without backend semantic contract')

# Device rejection is factual outcome and must outrank an informational active-trial badge.
before('const _lb = ledgerBadge(it.key);', 'const _tl = trialHoursLeft(it.key);',
       'ledger rejection must outrank active trial in cfgStatus')
require("if (trialExpired(it.key)) return { cls:'warn', text: T('trial_expired_wait'", 'missing expired Trial status')
before('} else if (trialExpired(it.key)) {', "b.textContent = T('trial_try'", 
       'expired record can still expose a second Trial start button')

# First render must wait for safety evidence, preventing a false successful-looking card.
require('await cfgLoadV64State();\n  cfgRender();', 'V64 evidence is not awaited before first cfgRender')

# All user-facing V64 Trial/Ledger terms need every shipped locale and valid JSON.
keys = sorted(set(re.findall(r"T\('(trial_[A-Za-z0-9_]+|st_[A-Za-z0-9_]+|ledger_[A-Za-z0-9_]+)'", HTML)))
locales = sorted((ROOT / 'webroot/i18n').glob('*.json'))
if len(locales) != 13:
    errors.append(f'expected 13 locale files, found {len(locales)}')
for locale in locales:
    try:
        data = json.loads(locale.read_text(encoding='utf-8'))
    except Exception as exc:
        errors.append(f'{locale.name}: invalid JSON: {exc}')
        continue
    missing = [key for key in keys if key not in data]
    if missing:
        errors.append(f'{locale.name}: missing V64 keys {missing}')

if errors:
    print('FAIL V64 WebUI Trial/Ledger contract')
    for error in errors:
        print(' -', error)
    sys.exit(1)
print('PASS V64 WebUI Trial/Ledger contract')
print('trial keys:', ', '.join(sorted(ui_keys)))
print('locale files:', len(locales))
ASB_PY_EOF
)

t_workflow_executable_modes_contract() (
# Contract: uploaded source archives may lose executable bits, but every CI job must restore
# them before use. The canonical suite is split over three independent runners; their matrix
# must cover every suite exactly once and the package job must depend on all of them.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
_helpers='runtime/asb_io_scheduler.sh runtime/asb_active_efficiency_envelope.sh runtime/asb_boot_timeline.sh runtime/asb_debug_support.sh runtime/asb_page_export.sh runtime/asb_kernel_controls.sh runtime/asb_wakeup_blocker.sh runtime/asb_stock_policy.sh runtime/asb_overlay_guard.sh runtime/asb_wifi_fallback.sh runtime/asb_probe.sh runtime/asb_battery_saver.sh runtime/asb_maintenance.sh runtime/asb_private_dns.sh runtime/asb_ui_scale.sh runtime/asb_readouts.sh runtime/asb_net_tune.sh runtime/asb_app_card.sh runtime/asb_charge_extra.sh runtime/asb_goal_presets.sh runtime/asb_own_tweaks.sh runtime/asb_wifi_ps.sh runtime/asb_package_state.sh runtime/asb_heytap_mcs.sh runtime/asb_art_compile.sh runtime/asb_documentsui_fix.sh runtime/asb_junk_cleanup.sh runtime/asb_pressure_snapshot.sh runtime/asb_soter_fix.sh runtime/asb_screenshot_policy.sh runtime/asb_keystore_fix.sh runtime/asb_camera_tools.sh runtime/asb_module_desc.sh tools/asb_kernel_uv_coexist.sh tools/asb_device_info.sh'
fail() { echo "FAIL workflow executable modes: $*" >&2; exit 1; }

for WF in "$ROOT/.github/workflows/build-test.yml" "$ROOT/.github/workflows/build-release.yml"; do
  [ -f "$WF" ] || fail "missing $WF"
  grep -Fq 'uses: ./.github/workflows/host-regression.yml' "$WF" || fail "missing shared regression"
  grep -Fq 'needs: regression' "$WF" || fail "packaging lost its gate"
done
for WF in "$ROOT/.github/workflows/host-regression.yml"; do
  grep -Fq 'fail-fast: false' "$WF" || fail "one shard can hide the diagnostics of another in $WF"
  [ "$(sed -n 's/^            suites: //p' "$WF" | wc -l)" = 3 ] \
    || fail "expected exactly three regression shards in $WF"
  _coverage=" $(sed -n 's/^            suites: //p' "$WF" | tr '\n' ' ') "
  for area in features package_tweaks smart system ui zygisk; do
    [ "$(printf '%s\n' "$_coverage" | grep -ow "$area" | wc -l)" = 1 ] \
      || fail "$area is missing or duplicated in the $WF shard matrix"
  done
  grep -Fq 'ASB_REGRESSION_SUITES="${{ matrix.suites }}"' "$WF" \
    || fail "matrix selection is not passed to the canonical runner in $WF"
  grep -Fq 'ASB_REGRESSION_JOBS=8' "$WF" || fail "CI did not retain the measured eight-worker queue in $WF"
  grep -Fq 'for tool in zip unzip curl file rsync jq; do' "$WF" \
    || fail "jq must be a verified runner dependency in $WF"
  for p in $_helpers; do
    [ "$(grep -c "$p" "$WF")" -ge 1 ] || fail "$WF does not restore $p in both jobs"
  done
done
grep -Fq 'ASB_REGRESSION_SUITES:-' "$ROOT/tools/asb_full_regression.sh" \
  || fail "canonical runner has no explicit suite selection"
grep -Fq 'unknown regression suite:' "$ROOT/tools/asb_full_regression.sh" \
  || fail "canonical runner silently accepts an unknown shard"

# Simulate browser/git mode loss and execute all four real normalization blocks (two jobs in
# each workflow), not a hand-copied chmod list.
for p in $_helpers; do
  mkdir -p "$TMP/$(dirname "$p")"
  cp "$ROOT/$p" "$TMP/$p"
  chmod 0644 "$TMP/$p"
done
_n=0
for WF in "$ROOT/.github/workflows/host-regression.yml" "$ROOT/.github/workflows/build-test.yml" "$ROOT/.github/workflows/build-release.yml"; do
  awk '
    /- name: Normalize executable source script modes/ { capture=1; next }
    capture && /^      - name:/ { capture=0 }
    capture && /^          / {
      line=$0; sub(/^          /, "", line)
      if (line != "run: |") print line
    }
  ' "$WF" > "$TMP/blocks.sh"
  # Split at the second chmod comment: each block is complete and independently executable.
  awk -v prefix="$TMP/normalize." '/# Browser uploads can turn git mode/{n++} {print > (prefix n ".sh")}' "$TMP/blocks.sh"
  for block in "$TMP"/normalize.*.sh; do
    _n=$(( _n + 1 ))
    for p in $_helpers; do chmod 0644 "$TMP/$p"; done
    (cd "$TMP" && sh "$block") || fail "extracted normalize step failed for $WF block $_n"
    for p in $_helpers; do [ -x "$TMP/$p" ] || fail "$WF block $_n did not restore $p"; done
    rm -f "$block"
  done
done

echo 'PASS workflow shard/mode contract: six suites covered once, packaging gated, four real CI blocks restore 33 helpers'
)

t_workflow_required_files_shell() (
# Contract: the required-source-files blocks are executable shell, not merely YAML text.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL workflow required-files shell: $*" >&2; exit 1; }
extract_step() {
  _wf="$1" _out="$2"
  awk '
    /- name: Validate required source files/ { capture=1; next }
    capture && /^      - name:/ { exit }
    capture && /^          / {
      line=$0; sub(/^          /, "", line)
      if (line != "run: |") print line
    }
  ' "$_wf" > "$_out"
  [ -s "$_out" ] || fail "could not extract required-files step from $(basename "$_wf")"
}

for name in build-test.yml build-release.yml; do
  wf="$ROOT/.github/workflows/$name"
  out="$TMP/${name%.yml}.sh"
  [ -f "$wf" ] || fail "missing $wf"
  extract_step "$wf" "$out"
  sh -n "$out" || fail "$name extracted shell has syntax error"
  (cd "$ROOT" && sh "$out") || fail "$name required-files step fails"
done

echo "PASS workflow required-files shell contract"
)

t_ci_build_summary_contract() (
# V66 dev26: one package-derived report, no separate/duplicated OTA summary block.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL CI build summary: $*" >&2; exit 1; }
for WF in "$ROOT/.github/workflows/build-test.yml" "$ROOT/.github/workflows/build-release.yml"; do
  grep -Fq 'python3 -I tools/asb_ci_summary.py' "$WF" || fail "generator missing from $WF"
  [ "$(grep -Fc 'cat "$SUMMARY_OUT" >> "$GITHUB_STEP_SUMMARY"' "$WF")" = 1 ] \
    || fail "summary is absent or appended more than once in $WF"
  grep -Fq 'ASB_REGRESSION_RESULT: ${{ needs.regression.result }}' "$WF" \
    || fail "matrix result is not passed to the summary in $WF"
  grep -Fq 'id: upload-artifact' "$WF" || fail "artifact outcome is not observable in $WF"
done
python3 - "$ROOT" "$TMP" <<'ASB_CI_SUMMARY_TEST'
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
from zipfile import ZipFile

root = Path(sys.argv[1])
tmp = Path(sys.argv[2])
repo = tmp / "repo"
repo.mkdir()
(repo / "module.prop").write_text("id=AutoSystemBoost\nname=-ASB\nversion=V66\nversionCode=660\n", encoding="utf-8")
(repo / "update.json").write_text(json.dumps({
    "version": "V65", "versionCode": 650,
    "zipUrl": "https://github.com/krilikd-factory/AutoSystemBoost/releases/download/65/ASB-V65.zip",
    "changelog": "https://raw.githubusercontent.com/krilikd-factory/AutoSystemBoost/main/CHANGELOG.md",
}), encoding="utf-8")
payloads = {
    "bin/asb": b"governor-arm64", "bin/asb_dsp_attach": b"attacher-arm64",
    "bin/libasbdsp_v2.so": b"dsp-v2-64", "bin/libasbdsp_v2_32.so": b"dsp-v2-32",
    "bin/libasbdsp_v3.so": b"dsp-v3-64", "bin/libasbdsp_v3_32.so": b"dsp-v3-32",
    "zygisk/arm64-v8a.so": b"observer-64", "zygisk/armeabi-v7a.so": b"observer-32",
}

def make_zip(name, version):
    path = repo / name
    manifest = {
        "schema": 1, "distribution": "flashable-module", "version": version,
        "versionCode": 660, "source_commit": "abc123def456", "dsp_reference_present": True,
        "dsp_aidl_built": True, "dsp_runtime_verified": False,
        "dsp_runtime_evidence": "not_run_on_host",
    }
    with ZipFile(path, "w") as z:
        z.writestr("module.prop", f"id=AutoSystemBoost\nversion={version}\nversionCode=660\n")
        z.writestr("release-manifest.json", json.dumps(manifest))
        for filename, data in payloads.items():
            z.writestr(filename, data)
    return path

def run_summary(mode, zip_path, output, job="success", regression="success", upload="success"):
    env = dict(os.environ,
        GITHUB_REPOSITORY="krilikd-factory/AutoSystemBoost", GITHUB_EVENT_NAME="workflow_dispatch",
        GITHUB_REF_NAME="main", GITHUB_SHA="a" * 40, GITHUB_RUN_ID="12345", ASB_VER="V66")
    subprocess.run([
        "python3", "-I", str(root / "tools/asb_ci_summary.py"), "--mode", mode,
        "--workspace", str(repo), "--zip", str(zip_path), "--output", str(output),
        "--job-status", job, "--regression-result", regression, "--upload-outcome", upload,
    ], check=True, env=env, stdout=subprocess.DEVNULL)
    return output.read_text(encoding="utf-8")

test_zip = make_zip("ASB-V66-test2.zip", "V66-test2")
test = run_summary("test", test_zip, tmp / "test.md")
for needle in ("# ⚡ AutoSystemBoost", "Test build", "V66-test2", "All 3 shards passed",
               hashlib.sha256(test_zip.read_bytes()).hexdigest(), "CRC", "zygisk/armeabi-v7a.so",
               "Not run on host", "Device validation remains separate", "Test artifact only"):
    assert needle in test, needle
assert "## 🔄 OTA manifest" not in test
assert '"zipUrl"' not in test
assert "owner/repo" not in test
for name, data in payloads.items():
    assert hashlib.sha256(data).hexdigest() in test, name

release_zip = make_zip("ASB-V66.zip", "V66")
release = run_summary("release", release_zip, tmp / "release.md")
assert release.count("## 🔄 OTA manifest") == 1
assert release.count('"versionCode": 660') == 1
assert release.count('"zipUrl"') == 1
assert "https://github.com/krilikd-factory/AutoSystemBoost/releases/download/66/ASB-V66.zip" in release
assert "Publish the release asset first" in release
assert "owner/repo" not in release

candidate = {
    "version": "V66", "versionCode": 660,
    "zipUrl": "https://github.com/krilikd-factory/AutoSystemBoost/releases/download/66/ASB-V66.zip",
    "changelog": "https://raw.githubusercontent.com/krilikd-factory/AutoSystemBoost/main/CHANGELOG.md",
}
(repo / "update.json").write_text(json.dumps(candidate), encoding="utf-8")
matching = run_summary("release", release_zip, tmp / "release-matching.md")
assert "already matches this build" in matching

failed = run_summary("test", repo / "missing.zip", tmp / "failed.md", job="failure", regression="failure", upload="")
assert "Failed / incomplete" in failed
assert "not found: missing.zip" in failed
assert "Regression result: failure" in failed
assert "✅ Success" not in failed
print("PASS CI build summary: test/release, hashes, gates, single OTA and failed-build fallback")
ASB_CI_SUMMARY_TEST
)

t_session_lifecycle_runtime() (
# Runtime (fix167): the boot session exists, a screen-off does not end it, shutdown banks once.
#
# The fix163 capture booted at 01:49 and Smart banked nothing until the capture ended at 08:49:
# smart_sessions_total 726 and smart_quality_last -1 in every snapshot. fsm_init clears the
# FSM and nothing gave the boot session a start time, so every gate on the session age - the
# 20-minute Smart bank, the deep-idle boundary, intent, the history line, the bank on shutdown -
# read 0 until a profile change. The REAL fsm_init and fsm_session_reset, compiled from
# asb_fsm.h, show the dead clock and the sentinels the reset gives (efficiency -1, headroom
# minimum 100 - a 0 there read as a vendor clamp); then the governor is checked to reset at
# startup, to keep the per-profile learning out of the two screen-off paths, and to bank one
# shutdown session, not two.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL session lifecycle: $*" >&2; exit 1; }
awk '/^    fsm_init\(&fsm, profile_idx\);$/{i=NR} /^    fsm_session_reset\(&fsm\);$/{if(i && !r) r=NR}
     /^    while \(g_running\) \{$/{if(!w) w=NR} END{exit !(i && r > i && r < i + 20 && w > r)}' "$G" \
  || fail "the governor starts without a session (fsm_session_reset must follow fsm_init in main)"
for p in '} else if (!metrics.misc.screen_on && _ts == 1) {' '                            disarm_timerfd(tfd_active);'; do
  _blk="$(awk -v p="$p" 'index($0, p) == 1 || index($0, p) {f=1} f{print; n++} n > 30 {exit}' "$G")"
  printf '%s\n' "$_blk" | grep 'persistent_stats_screen_off(&fsm);' >/dev/null || fail "a screen-off path does not keep the next-session context"
  printf '%s\n' "$_blk" | grep 'persistent_stats_save(&fsm);' >/dev/null && fail "a screen-off path still folds the session into the per-profile learning"
done
awk '/^static void persistent_stats_save_ex\(const asb_fsm_t \*fsm, int learn\) \{$/{f=1}
     f && /g_last_session_env = classify_environment\(fsm\);/{e=NR}
     f && /if \(!learn\) return;/{l=NR}
     f && /asb_persistent_stats_t \*ps = &g_pstats_per\[pidx\];/{p=NR; exit}
     END{exit !(e && l == e + 1 && p > l)}' "$G" || fail "the context-only save does not stop before the learning"
[ "$(grep -c 'session_history_append_ex(&fsm, "shutdown");' "$G")" = 1 ] || fail "shutdown appends (and banks) the session more than once"
grep -q 'int _ses_long = fsm.ses_start_ts > 0 && (long)(time(NULL) - fsm.ses_start_ts) >= 1200;' "$G" || fail "a Smart session under 20 minutes is banked on shutdown"
CC=""; for c in ${HOST_CC:-} gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS session lifecycle (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/t.c" <<'X'
#include <stdio.h>
int g_qn_skip_this_tick = 0;
#include "asb_fsm.h"
asb_runtime_config_t g_asb_cfg;
int main(void) {
    int bad = 0;
    asb_fsm_t f;
    fsm_init(&f, 3);
    if (f.ses_start_ts != 0) { printf("fsm_init now starts the session itself - update this test\n"); bad = 1; }
    if (f.ses_headroom_min != 0 || f.ses_sustained_efficiency != 0) { printf("fsm_init sentinels changed\n"); bad = 1; }
    time_t t0 = time(NULL);
    fsm_session_reset(&f);
    if (f.ses_start_ts < t0 || f.ses_start_ts > t0 + 2) { printf("reset: no session start\n"); bad = 1; }
    if (f.ses_sustained_efficiency != -1) { printf("reset: efficiency sentinel %d\n", f.ses_sustained_efficiency); bad = 1; }
    if (f.ses_headroom_min != 100) { printf("reset: headroom minimum %d (0 reads as a vendor clamp)\n", f.ses_headroom_min); bad = 1; }
    if (f.profile_idx != 3 || f.state != ASB_STATE_LIGHT_IDLE) { printf("reset touched profile or state\n"); bad = 1; }
    f.ses_start_ts = t0 - 1200;
    long age = (f.ses_start_ts > 0) ? (long)(time(NULL) - f.ses_start_ts) : 0;
    if (age < 1200) { printf("a 20-minute session does not read as 20 minutes\n"); bad = 1; }
    if (!bad) printf("ok\n");
    return bad;
}
X
"$CC" -O1 -I"$ROOT/src" -o "$T/t" "$T/t.c" -lm 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness did not compile"; }
out="$("$T/t")" || { printf '%s\n' "$out" >&2; fail "session reset wrong"; }
echo "PASS session lifecycle: the boot session has a start and its sentinels, screen-offs keep context without re-learning, shutdown banks once"
)

t_device_bounds_long_fingerprint_runtime() (
# Runtime (fix240): the governor reads a fingerprint longer than 91 characters whole.
#
# Owner's OP15 asbdiag: "bounds status: stale/fingerprint" and the governor log
# "device_bounds: stale/fingerprint ... compiled reference rails in force" on every start,
# minutes after the synthesis wrote the current fingerprint. The OP15 fingerprint is 92
# characters; __system_property_get() answers a read-only property that long with bionic's
# fixed "Must use __system_property_read_callback() to read", so the comparison could never
# match, while the shell's getprop accepted the same file. The REAL loader is compiled as for
# Android against a fake property area with bionic's semantics: the callback reader is found
# at run time and the file applies; with no callback reader the short reader still sees only
# the legacy text, which is the old behaviour.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL device bounds long fingerprint: $*" >&2; exit 1; }
CC=""; for c in ${HOST_CC:-} gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP device bounds long fingerprint: no host C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/inc/sys"
cat > "$T/inc/sys/system_properties.h" <<'X'
#pragma once
#define PROP_VALUE_MAX 92
typedef struct prop_info prop_info;
const prop_info *__system_property_find(const char *name);
int __system_property_get(const char *name, char *value);
X
sed "s#\"/data/adb/asb/device_bounds.env\"#\"$T/device_bounds.env\"#" "$ROOT/src/asb_fsm.h" > "$T/asb_fsm_test.h"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <sys/system_properties.h>
#define ASB_DEVICE_BOUNDS_CPUFREQ_ROOT "/nonexistent/asb-long-fingerprint"
#define FP "OnePlus/CPH2745IN/OP611FL1:16/BP2A.250605.015/B.R4T3.1abf132_aeee51_aea830:user/release-keys"
struct prop_info { int dummy; };
static struct prop_info g_fp_info;
const prop_info *__system_property_find(const char *name) {
    return strcmp(name, "ro.build.fingerprint") == 0 ? &g_fp_info : NULL;
}
int __system_property_get(const char *name, char *value) {
    if (strcmp(name, "ro.build.fingerprint") != 0) { value[0] = '\0'; return 0; }
    if (strlen(FP) >= PROP_VALUE_MAX) { strcpy(value, "Must use __system_property_read_callback() to read"); return (int)strlen(value); }
    strcpy(value, FP); return (int)strlen(value);
}
#ifdef WITH_CALLBACK
void __system_property_read_callback(const prop_info *pi,
        void (*cb)(void *, const char *, const char *, uint32_t), void *cookie) {
    if (pi == &g_fp_info) cb(cookie, "ro.build.fingerprint", FP, 1);
}
#endif
#include "asb_fsm_test.h"
asb_runtime_config_t g_asb_cfg;
static asb_profile_bounds_t defs[3];
int main(void) {
    memcpy(defs, g_profile_bounds, sizeof(defs));
    g_cpu_policy_count = 2; g_cpu_all_count = 2;
    g_cpu_policy_ids[0] = 0; g_cpu_policy_ids[1] = 6; g_cpu_policy_ids[2] = -1;
    g_cpu_slot_hwmax[0] = 3628800; g_cpu_slot_hwmax[1] = 4608000; g_cpu_slot_hwmax[2] = 0;
    g_cpu_all_ids[0] = 0; g_cpu_all_ids[1] = 6; g_cpu_all_slot[0] = 0; g_cpu_all_slot[1] = 1;
    g_cpu_all_hwmax[0] = 3628800; g_cpu_all_hwmax[1] = 4608000;
    FILE *f = fopen(ASB_DEVICE_BOUNDS_FILE, "w");
    if (!f) return 90;
    fputs("schema=3\nconfidence=high\nsource=measured\npolicy_count=2\n"
          "cluster_signature=0:3628800>none:0>6:4608000\n"
          "cluster_signature_full=0:3628800,6:4608000\n"
          "logical_roles=little:0,mid:none,big:6,extra:none\n"
          "policy_map=0:0:3628800:0:0:0,6:1:4608000:0:0:0\nfingerprint=" FP "\n"
          "BALANCED_CPU_MAX_LITTLE=2611200\n", f);
    fclose(f);
    int n = asb_load_device_bounds_override(1, defs);
    printf("%s/%s %d\n", g_device_bounds_status, g_device_bounds_reason, n);
    return 0;
}
X
[ "$(printf %s 'OnePlus/CPH2745IN/OP611FL1:16/BP2A.250605.015/B.R4T3.1abf132_aeee51_aea830:user/release-keys' | wc -c)" -gt 91 ] || fail "fixture fingerprint is not long"
"$CC" -O1 -D__ANDROID__ -DWITH_CALLBACK -I"$T/inc" -I"$ROOT/src" -rdynamic -o "$T/cb" "$T/t.c" -lm -ldl 2>"$T/cc1.log" || { cat "$T/cc1.log" >&2; fail "callback build"; }
"$CC" -O1 -D__ANDROID__ -I"$T/inc" -I"$ROOT/src" -o "$T/nocb" "$T/t.c" -lm -ldl 2>"$T/cc2.log" || { cat "$T/cc2.log" >&2; fail "fallback build"; }
out="$("$T/cb")"
[ "$out" = "applied/ok 1" ] || fail "a 92-character fingerprint is still not read whole: $out"
out="$("$T/nocb")"
[ "$out" = "stale/fingerprint 0" ] || fail "without the callback reader the short reader must behave as bionic does: $out"
grep -q 'dlsym(RTLD_DEFAULT, "__system_property_read_callback")' "$ROOT/src/asb_fsm.h" || fail "the long-property reader is not looked up"
echo "PASS device bounds long fingerprint: a 92-character fingerprint is read whole and the measured bounds apply in the governor, as they already did in the shell"
)

t_device_bounds_confidence_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL device bounds validation: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# Exercise the real native loader with persistent state and Android property access redirected.
CC=""; for c in ${HOST_CC:-} gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || fail "no host C compiler"
sed "s#\"/data/adb/asb/device_bounds.env\"#\"$T/device_bounds.env\"#" \
  "$ROOT/src/asb_fsm.h" > "$T/asb_fsm_test.h"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <string.h>
static int test_bounds_getprop(const char *key, char *value) {
    if (strcmp(key, "ro.build.fingerprint") != 0) { value[0] = '\0'; return 0; }
    strcpy(value, "OnePlus/test/user");
    return (int)strlen(value);
}
#define ASB_DEVICE_BOUNDS_PROPERTY_GET test_bounds_getprop
#define ASB_DEVICE_BOUNDS_CPUFREQ_ROOT "/nonexistent/asb-confidence"
#include "asb_fsm_test.h"
asb_runtime_config_t g_asb_cfg;
static asb_profile_bounds_t defs[3];
static int run_case(const char *text, int enabled, int expect_n, int expect_value,
                    const char *expect_status, const char *expect_reason) {
    FILE *f = fopen(ASB_DEVICE_BOUNDS_FILE, "w");
    if (!f) return 90;
    fputs(text, f); fclose(f);
    memcpy(g_profile_bounds, defs, sizeof(defs));
    int before = g_profile_bounds[PROFILE_BALANCED].ceil.cpu_max[0];
    int n = asb_load_device_bounds_override(enabled, defs);
    int got = g_profile_bounds[PROFILE_BALANCED].ceil.cpu_max[0];
    if (n != expect_n) { printf("applied=%d want=%d result=%s/%s\n", n, expect_n, g_device_bounds_status, g_device_bounds_reason); return 1; }
    if (got != expect_value) { printf("value=%d want=%d (before=%d)\n", got, expect_value, before); return 2; }
    if (g_profile_bounds[PROFILE_BALANCED].floor.cpu_max[0] > got ||
        g_profile_bounds[PROFILE_BALANCED].ceil.cpu_min[0] > got ||
        g_profile_bounds[PROFILE_BALANCED].floor.cpu_min[0] >
            g_profile_bounds[PROFILE_BALANCED].floor.cpu_max[0]) {
        puts("post-validation left an inverted reference-device range"); return 4;
    }
    if (strcmp(g_device_bounds_status, expect_status) || strcmp(g_device_bounds_reason, expect_reason)) {
        printf("result=%s/%s want=%s/%s\n", g_device_bounds_status, g_device_bounds_reason,
               expect_status, expect_reason); return 3;
    }
    return 0;
}
#define VALID_META "schema=3\nconfidence=high\nsource=measured\npolicy_count=2\n" \
    "cluster_signature=0:3000000>none:0>6:4000000\n" \
    "cluster_signature_full=0:3000000,6:4000000\n" \
    "logical_roles=little:0,mid:none,big:6,extra:none\n" \
    "policy_map=0:0:3000000:0:0:0,6:1:4000000:0:0:0\nfingerprint=OnePlus/test/user\n"
#define VALID4_META "schema=3\nconfidence=high\nsource=measured\npolicy_count=4\n" \
    "cluster_signature=0:2000000>5:3000000>7:3300000\n" \
    "cluster_signature_full=0:2000000,2:2800000,5:3000000,7:3300000\n" \
    "logical_roles=little:0,mid:5,big:7,extra:2\n" \
    "policy_map=0:0:2000000:0:0:0,2:1:2800000:0:0:0,5:1:3000000:0:0:0,7:2:3300000:0:0:0\n" \
    "fingerprint=OnePlus/test/user\n"
int main(void) {
    memcpy(defs, g_profile_bounds, sizeof(defs));
    g_cpu_policy_count = 2;
    g_cpu_all_count = 2;
    g_cpu_policy_ids[0] = 0; g_cpu_policy_ids[1] = 6; g_cpu_policy_ids[2] = -1;
    g_cpu_slot_hwmax[0] = 3000000; g_cpu_slot_hwmax[1] = 4000000; g_cpu_slot_hwmax[2] = 0;
    g_cpu_all_ids[0] = 0; g_cpu_all_ids[1] = 6; g_cpu_all_slot[0] = 0; g_cpu_all_slot[1] = 1;
    g_cpu_all_hwmax[0] = 3000000; g_cpu_all_hwmax[1] = 4000000;
    int stock = defs[PROFILE_BALANCED].ceil.cpu_max[0];
    int rc = 0;
    rc |= run_case(VALID_META "BALANCED_CPU_MAX_LITTLE=2340000\n", 1, 1, 2340000, "applied", "ok");
    rc |= run_case("schema=3\nconfidence=low\nsource=measured\nBALANCED_CPU_MAX_LITTLE=2340000\n", 1, 0, stock, "skipped", "confidence");
    rc |= run_case("schema=3\nBALANCED_CPU_MAX_LITTLE=2340000\n", 1, 0, stock, "skipped", "confidence");
    rc |= run_case("# confidence=high  topology=2c\nBALANCED_CPU_MAX_LITTLE=2340000\n", 1, 0, stock, "skipped", "schema");
    rc |= run_case(VALID_META "BALANCED_CPU_MAX_LITTLE=2340000\n", 0, 0, stock, "disabled", "off");
    rc |= run_case("schema=3\nconfidence=high\nsource=measured\nBALANCED_CPU_MAX_LITTLE=2340000\npolicy_count=2\ncluster_signature=0:3000000>none:0>6:4000000\nfingerprint=OnePlus/old/user\n", 1, 0, stock, "stale", "fingerprint");
    rc |= run_case("schema=3\nconfidence=high\nsource=measured\npolicy_count=3\ncluster_signature=0:3000000>none:0>6:4000000\nfingerprint=OnePlus/test/user\nBALANCED_CPU_MAX_LITTLE=2340000\n", 1, 0, stock, "stale", "policy_count");
    rc |= run_case("schema=3\nconfidence=high\nsource=measured\npolicy_count=2\ncluster_signature=0:2995200>none:0>6:4000000\nfingerprint=OnePlus/test/user\nBALANCED_CPU_MAX_LITTLE=2340000\n", 1, 0, stock, "stale", "cluster_signature");
    rc |= run_case("schema=3\nconfidence=high\npolicy_count=2\ncluster_signature=0:3000000>none:0>6:4000000\nfingerprint=OnePlus/test/user\nBALANCED_CPU_MAX_LITTLE=2340000\n", 1, 0, stock, "skipped", "source");
    memcpy(g_profile_bounds, defs, sizeof(defs));
    FILE *f = fopen(ASB_DEVICE_BOUNDS_FILE, "w");
    if (!f) return 90;
    fputs(VALID_META
          "BALANCED_CPU_MIN_LITTLE=700000\nBALANCED_CPU_CAP_LITTLE=1400000\nBALANCED_CPU_MAX_LITTLE=2340000\n"
          "PERFORMANCE_CPU_MIN_MID=800000\nPERFORMANCE_CPU_CAP_MID=1600000\nPERFORMANCE_CPU_MAX_MID=2400000\n", f);
    fclose(f);
    int n = asb_load_device_bounds_override(1, defs);
    if (n != 6 ||
        g_profile_bounds[PROFILE_BALANCED].floor.cpu_min[0] != 700000 ||
        g_profile_bounds[PROFILE_BALANCED].floor.cpu_max[0] != 1400000 ||
        g_profile_bounds[PROFILE_BALANCED].ceil.cpu_min[0] != 1400000 ||
        g_profile_bounds[PROFILE_BALANCED].ceil.cpu_max[0] != 2340000 ||
        g_profile_bounds[PROFILE_PERFORMANCE].floor.cpu_min[1] != 800000 ||
        g_profile_bounds[PROFILE_PERFORMANCE].floor.cpu_max[1] != 1600000 ||
        g_profile_bounds[PROFILE_PERFORMANCE].ceil.cpu_min[1] != 1600000 ||
        g_profile_bounds[PROFILE_PERFORMANCE].ceil.cpu_max[1] != 2400000) {
        printf("full native MIN/CAP/MAX import diverged (n=%d)\n", n); rc |= 1;
    }
    /* A 4-policy file proves every physical policy, including the extra policy mapped to MID. */
    g_cpu_policy_count = 3; g_cpu_all_count = 4;
    g_cpu_policy_ids[0] = 0; g_cpu_policy_ids[1] = 5; g_cpu_policy_ids[2] = 7;
    g_cpu_slot_hwmax[0] = 2000000; g_cpu_slot_hwmax[1] = 3000000; g_cpu_slot_hwmax[2] = 3300000;
    g_cpu_all_ids[0] = 0; g_cpu_all_ids[1] = 2; g_cpu_all_ids[2] = 5; g_cpu_all_ids[3] = 7;
    g_cpu_all_slot[0] = 0; g_cpu_all_slot[1] = 1; g_cpu_all_slot[2] = 1; g_cpu_all_slot[3] = 2;
    g_cpu_all_hwmax[0] = 2000000; g_cpu_all_hwmax[1] = 2800000;
    g_cpu_all_hwmax[2] = 3000000; g_cpu_all_hwmax[3] = 3300000;
    rc |= run_case(VALID4_META "BALANCED_CPU_MAX_LITTLE=1800000\n", 1, 1, 1800000, "applied", "ok");
    rc |= run_case("schema=3\nconfidence=high\nsource=measured\npolicy_count=4\n"
        "cluster_signature=0:2000000>5:3000000>7:3300000\n"
        "cluster_signature_full=0:2000000,2:2800000,5:3000000,7:3300000\n"
        "logical_roles=little:0,mid:5,big:7,extra:2\n"
        "policy_map=0:0:2000000:0:0:0,2:0:2800000:0:0:0,5:1:3000000:0:0:0,7:2:3300000:0:0:0\n"
        "fingerprint=OnePlus/test/user\nBALANCED_CPU_MAX_LITTLE=1800000\n",
        1, 0, stock, "stale", "policy_map");
    return rc;
}
X
"$CC" -O1 -I"$T" -I"$ROOT/src" -o "$T/t" "$T/t.c" -lm 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "native harness did not compile"; }
"$T/t" || fail "native provenance/fingerprint/policy/signature behavior diverged"

# Exercise the actual shell validator/importer against a live-looking sysfs fixture.
mkdir -p "$T/bin" "$T/sys/cpufreq/policy0" "$T/sys/cpufreq/policy6"
printf '3000000\n' > "$T/sys/cpufreq/policy0/cpuinfo_max_freq"
printf '4000000\n' > "$T/sys/cpufreq/policy6/cpuinfo_max_freq"
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
[ "${1:-}" = ro.build.fingerprint ] && printf '%s\n' 'OnePlus/test/user'
X
chmod +x "$T/bin/getprop"
shell_value() {
  printf '%s' "$2" > "$T/shell_bounds.env"
  ( PATH="$T/bin:$PATH" ASB_CPU_SYSFS="$T/sys"
    . "$ROOT/runtime/asb_device_bounds.sh"
    asb_device_bounds_import "$T/shell_bounds.env" >/dev/null 2>&1 || true
    printf '%s' "${BALANCED_CPU_MAX_LITTLE:-stock}" )
}
shell_meta='schema=3
confidence=high
source=measured
policy_count=2
cluster_signature=0:3000000>none:0>6:4000000
cluster_signature_full=0:3000000,6:4000000
logical_roles=little:0,mid:none,big:6,extra:none
policy_map=0:0:3000000:0:0:0,6:1:4000000:0:0:0
fingerprint=OnePlus/test/user
'
[ "$(shell_value high "$shell_meta"'BALANCED_CPU_MAX_LITTLE=2340000
')" = 2340000 ] || fail "shell rejected current valid bounds"
[ "$(shell_value low 'schema=3
confidence=low
BALANCED_CPU_MAX_LITTLE=2340000
')" = stock ] || fail "shell accepted low confidence"
[ "$(shell_value unknown 'schema=3
BALANCED_CPU_MAX_LITTLE=2340000
')" = stock ] || fail "shell accepted unknown confidence"
[ "$(shell_value legacy '# confidence=high  topology=2c
BALANCED_CPU_MAX_LITTLE=2340000
')" = stock ] || fail "shell accepted legacy file without provenance"
[ "$(shell_value stale_fp 'schema=3
confidence=high
source=measured
policy_count=2
cluster_signature=0:3000000>none:0>6:4000000
fingerprint=OnePlus/old/user
BALANCED_CPU_MAX_LITTLE=2340000
')" = stock ] || fail "shell accepted stale fingerprint"
[ "$(shell_value stale_count 'schema=3
confidence=high
source=measured
policy_count=3
cluster_signature=0:3000000>none:0>6:4000000
fingerprint=OnePlus/test/user
BALANCED_CPU_MAX_LITTLE=2340000
')" = stock ] || fail "shell accepted changed policy count"
[ "$(shell_value stale_hw 'schema=3
confidence=high
source=measured
policy_count=2
cluster_signature=0:2995200>none:0>6:4000000
fingerprint=OnePlus/test/user
BALANCED_CPU_MAX_LITTLE=2340000
')" = stock ] || fail "shell accepted changed hw_max"
! grep -qE '(^|[[:space:];])eval([[:space:]]|$)' "$ROOT/runtime/asb_device_bounds.sh" || fail "shell importer still uses eval"

# Synthesis emits useful provenance, but frequencies only for resolved 2/3/4-policy topologies.
sed -e "s#^CAPS=.*#CAPS=\"$T/device_caps.env\"#" \
    -e "s#^OUT=.*#OUT=\"$T/synthesized.env\"#" \
    -e "s#^ASB_DIR=.*#ASB_DIR=\"$T\"#" \
    "$ROOT/tools/asb_synthesize_bounds.sh" > "$T/synthesize.sh"
cat > "$T/device_caps.env" <<'X'
cpu_policy_count=2
cpu_policy_list=6 0
cpu_policy0_hwmax=3000000
cpu_policy6_hwmax=4000000
fingerprint=OnePlus/test/user
X
sh "$T/synthesize.sh" >/dev/null
grep -q '^schema=3$' "$T/synthesized.env" || fail "schema metadata missing"
grep -q '^confidence=high$' "$T/synthesized.env" || fail "resolved topology is not high confidence"
grep -q '^source=measured$' "$T/synthesized.env" || fail "measured source missing"
grep -q '^fingerprint=OnePlus/test/user$' "$T/synthesized.env" || fail "fingerprint missing"
grep -q '^cluster_signature=0:3000000>none:0>6:4000000$' "$T/synthesized.env" || fail "signature did not use hardware ordering"
grep -q '^cluster_signature_full=0:3000000,6:4000000$' "$T/synthesized.env" || fail "full signature is not canonical"
grep -q '^logical_roles=little:0,mid:none,big:6,extra:none$' "$T/synthesized.env" || fail "2-policy roles missing"
grep -q '^policy_map=0:0:3000000:0:0:0,6:1:4000000:0:0:0$' "$T/synthesized.env" || fail "2-policy map missing"
grep -q '^BALANCED_CPU_MAX_LITTLE=[0-9]' "$T/synthesized.env" || fail "high synthesis emitted no bounds"
range_ok() {
  awk -F= -v p="$1" -v s="$2" '
    $1 == p "_CPU_MIN_" s { lo=$2 } $1 == p "_CPU_CAP_" s { cap=$2 } $1 == p "_CPU_MAX_" s { hi=$2 }
    END { exit !(lo > 0 && lo <= cap && cap <= hi) }' "$T/synthesized.env"
}
for _p in BATTERY BALANCED PERFORMANCE; do
  for _s in LITTLE BIG; do range_ok "$_p" "$_s" || fail "invalid synthesized $_p/$_s MIN/CAP/MAX range"; done
done
cat > "$T/device_caps.env" <<'X'
cpu_policy_count=4
cpu_policy_list=0 2 5 7
cpu_policy0_hwmax=2000000
cpu_policy2_hwmax=2800000
cpu_policy5_hwmax=3000000
cpu_policy7_hwmax=3300000
fingerprint=OnePlus/test/user
X
sh "$T/synthesize.sh" >/dev/null
grep -q '^confidence=high$' "$T/synthesized.env" || fail "4-policy topology was rejected"
grep -q '^cluster_signature=0:2000000>5:3000000>7:3300000$' "$T/synthesized.env" || fail "4-policy strongest-middle signature wrong"
grep -q '^cluster_signature_full=0:2000000,2:2800000,5:3000000,7:3300000$' "$T/synthesized.env" || fail "4-policy full signature omits the extra policy"
grep -q '^logical_roles=little:0,mid:5,big:7,extra:2$' "$T/synthesized.env" || fail "4-policy extra mapping missing"
grep -q '^policy_map=0:0:2000000:0:0:0,2:1:2800000:0:0:0,5:1:3000000:0:0:0,7:2:3300000:0:0:0$' "$T/synthesized.env" || fail "4-policy full map wrong"
grep -q '^BALANCED_CPU_MAX_MID=[0-9]' "$T/synthesized.env" || fail "4-policy mid bounds missing"
grep -q '^BATTERY_CPU_MAX_PRIME=[0-9]' "$T/synthesized.env" || fail "4-policy prime bound missing"
for _p in BATTERY BALANCED PERFORMANCE; do
  for _s in LITTLE MID; do range_ok "$_p" "$_s" || fail "invalid 4-policy $_p/$_s MIN/CAP/MAX range"; done
done
# Shell and native accept the same complete 4-policy identity. Mutating only the extra
# policy, its logical slot or its OPP shape must reject the whole file before any import.
rm -rf "$T/sys/cpufreq/policy6"
mkdir -p "$T/sys/cpufreq/policy2" "$T/sys/cpufreq/policy5" "$T/sys/cpufreq/policy7"
printf '2000000\n' > "$T/sys/cpufreq/policy0/cpuinfo_max_freq"
printf '2800000\n' > "$T/sys/cpufreq/policy2/cpuinfo_max_freq"
printf '3000000\n' > "$T/sys/cpufreq/policy5/cpuinfo_max_freq"
printf '3300000\n' > "$T/sys/cpufreq/policy7/cpuinfo_max_freq"
_four_meta="$(cat "$T/synthesized.env")"
_four_val="$(grep -E '^BALANCED_CPU_MAX_LITTLE=' "$T/synthesized.env" | cut -d= -f2)"
[ "$(shell_value valid4 "$_four_meta
")" = "$_four_val" ] || fail "shell rejected valid full 4-policy provenance"
[ "$(shell_value stale4hw "$(printf '%s\n' "$_four_meta" | sed 's/2:2800000/2:2700000/g')
")" = stock ] || fail "shell accepted a changed fourth-policy hardware ceiling"
[ "$(shell_value stale4roles "$(printf '%s\n' "$_four_meta" | sed 's/extra:2/extra:none/')
")" = stock ] || fail "shell accepted a changed extra-policy role record"
[ "$(shell_value stale4map "$(printf '%s\n' "$_four_meta" | sed 's/2:1:2800000:/2:0:2800000:/')
")" = stock ] || fail "shell accepted a changed extra-policy writer slot"
[ "$(shell_value stale4opp "$(printf '%s\n' "$_four_meta" | sed 's/2:1:2800000:0:0:0/2:1:2800000:9:600000:2800000/')
")" = stock ] || fail "shell accepted a changed fourth-policy OPP shape"
# Real OPP tables: ceilings snap DOWN, never to a nearer but higher frequency. The
# Balanced little target is 2158800, where the old nearest rule chose 2200000.
mkdir -p "$T/cpufreq/policy0" "$T/cpufreq/policy6"
printf '%s\n' 3000000 2200000 1000000 2100000 900000 2800000 2000000 600000 1300000 1400000 2900000 > "$T/cpufreq/policy0/scaling_available_frequencies"
printf '%s\n' 4000000 3600000 3200000 2800000 2400000 2000000 1600000 1200000 800000 400000 > "$T/cpufreq/policy6/scaling_available_frequencies"
cat > "$T/device_caps.env" <<'X'
cpu_policy_count=2
cpu_policy_list=6 0
cpu_policy0_hwmax=3000000
cpu_policy6_hwmax=4000000
cpu_policy0_opp_count=11
cpu_policy0_opp_min=600000
cpu_policy0_opp_max=3000000
cpu_policy6_opp_count=10
cpu_policy6_opp_min=400000
cpu_policy6_opp_max=4000000
fingerprint=OnePlus/test/user
X
ASB_CPUFREQ_ROOT="$T/cpufreq" sh "$T/synthesize.sh" >/dev/null
grep -q '^policy_map=0:0:3000000:11:600000:3000000,6:1:4000000:10:400000:4000000$' "$T/synthesized.env" || fail "OPP shape missing from canonical policy map"
grep -q '^BALANCED_CPU_MAX_LITTLE=2100000$' "$T/synthesized.env" || fail "ceiling snapped above the requested profile ratio"
grep -q '^BALANCED_CPU_CAP_LITTLE=900000$' "$T/synthesized.env" || fail "CAP did not preserve the scaled range on the real OPP table"
grep -q '^BALANCED_CPU_MIN_LITTLE=600000$' "$T/synthesized.env" || fail "MIN did not preserve the scaled range on the real OPP table"
for _p in BATTERY BALANCED PERFORMANCE; do
  for _s in LITTLE BIG; do range_ok "$_p" "$_s" || fail "OPP-snapped $_p/$_s range is inverted"; done
done
# The floored x10000 ratio (4603) lands 64 kHz under the OP15 step it was taken from.
printf '%s\n' 3628800 1670400 1555200 787200 > "$T/cpufreq/policy0/scaling_available_frequencies"
sed -i 's/^cpu_policy0_hwmax=.*/cpu_policy0_hwmax=3628800/' "$T/device_caps.env"
ASB_CPUFREQ_ROOT="$T/cpufreq" sh "$T/synthesize.sh" >/dev/null
grep -q '^BATTERY_CPU_MAX_LITTLE=1670400$' "$T/synthesized.env" || fail "floored ratio dropped the reference OPP step"
cat > "$T/device_caps.env" <<'X'
cpu_policy_count=1
cpu_policy_list=0
cpu_policy0_hwmax=3000000
fingerprint=OnePlus/test/user
X
sh "$T/synthesize.sh" >/dev/null
grep -q '^confidence=low$' "$T/synthesized.env" || fail "1-policy topology is not low confidence"
! grep -q '^BALANCED_CPU_MAX_LITTLE=' "$T/synthesized.env" || fail "1-policy synthesis emitted an override"
cat > "$T/device_caps.env" <<'X'
cpu_policy_count=5
cpu_policy_list=0 2 4 5 7
cpu_policy0_hwmax=1800000
cpu_policy2_hwmax=2400000
cpu_policy4_hwmax=2800000
cpu_policy5_hwmax=3000000
cpu_policy7_hwmax=3300000
fingerprint=OnePlus/test/user
X
sh "$T/synthesize.sh" >/dev/null
grep -q '^confidence=low$' "$T/synthesized.env" || fail "5-policy topology is not low confidence"
grep -q '^policy_count=5$' "$T/synthesized.env" || fail "5-policy provenance missing"
grep -q '^# confidence=low  topology=unsupported' "$T/synthesized.env" || fail "5-policy topology is not marked unsupported"
! grep -qE '^(BATTERY|BALANCED|PERFORMANCE)_CPU_(MAX|CAP|MIN)_' "$T/synthesized.env" || fail "5-policy synthesis emitted an override"
grep -q 'bounds status.*applied/stale/skipped' "$ROOT/tools/asb_diag.sh" || fail "diag lacks explicit bounds status"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "diag copies diverged"
echo "PASS device bounds validation: current identity/topology required; stale and 5-policy files fail closed; no eval"
)

t_synth_bounds_floor_order_test15() (
# test15 (fleet, a 3-cluster SM8650 phone): the synthesized Battery profile held the mid cluster
# at 614400 kHz while Balanced and Performance allowed 499200 - each floor is a share of its own
# profile's ceiling, and the shares only keep their order on the reference hardware. The REAL
# script on that phone's shape: per cluster Battery <= Balanced <= Performance with Balanced
# (the rail Smart rides) never moved - Battery comes down to it, Performance goes up to it;
# the change is named in the file; ceilings, caps and a table that is already in order are
# left exactly as synthesized.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL synthesized floor order: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -e "s#^CAPS=.*#CAPS=\"$T/device_caps.env\"#" \
    -e "s#^OUT=.*#OUT=\"$T/synthesized.env\"#" \
    -e "s#^ASB_DIR=.*#ASB_DIR=\"$T\"#" \
    "$ROOT/tools/asb_synthesize_bounds.sh" > "$T/synthesize.sh"
val() { sed -n "s/^$1=//p" "$T/synthesized.env" | head -1; }
ordered() {
  for _s in "$@"; do
    _a="$(val "BATTERY_CPU_MIN_$_s")"; _b="$(val "BALANCED_CPU_MIN_$_s")"; _c="$(val "PERFORMANCE_CPU_MIN_$_s")"
    [ -n "$_a" ] && [ -n "$_b" ] && [ -n "$_c" ] || fail "$_s: a floor is missing ($_a/$_b/$_c)"
    [ "$_a" -le "$_b" ] && [ "$_b" -le "$_c" ] || fail "$_s floors out of order: Battery $_a, Balanced $_b, Performance $_c"
  done
}
range_ok() {
  awk -F= -v p="$1" -v s="$2" '
    $1 == p "_CPU_MIN_" s { lo=$2 } $1 == p "_CPU_CAP_" s { cap=$2 } $1 == p "_CPU_MAX_" s { hi=$2 }
    END { exit !(lo > 0 && lo <= cap && cap <= hi) }' "$T/synthesized.env"
}
mkdir -p "$T/cpufreq/policy0" "$T/cpufreq/policy2" "$T/cpufreq/policy5" "$T/cpufreq/policy7"
MIDF='499200 614400 729600 844800 960000 1075200 1190400 1305600 1420800 1536000 1651200 1766400 1920000 2035200 2150400 2265600 2380800 2496000 2592000 2688000 2764800 2841600 2918400 2995200 3072000 3148800'
printf '%s\n' 364800 460800 556800 672000 787200 902400 1017600 1132800 1248000 1344000 1459200 1574400 1689600 1804800 1920000 2035200 2150400 2265600 > "$T/cpufreq/policy0/scaling_available_frequencies"
# shellcheck disable=SC2086
printf '%s\n' $MIDF > "$T/cpufreq/policy2/scaling_available_frequencies"
# shellcheck disable=SC2086
printf '%s\n' $MIDF | grep -v 3148800 > "$T/cpufreq/policy5/scaling_available_frequencies"
printf '%s\n' 480000 672000 864000 1056000 1248000 1440000 1632000 1824000 2016000 2208000 2400000 2592000 2784000 2976000 3168000 3302400 > "$T/cpufreq/policy7/scaling_available_frequencies"
cat > "$T/device_caps.env" <<'X'
cpu_policy_count=4
cpu_policy_list=0 2 5 7
cpu_policy0_hwmax=2265600
cpu_policy2_hwmax=3148800
cpu_policy5_hwmax=2956800
cpu_policy7_hwmax=3302400
fingerprint=OnePlus/test/user
X
ASB_CPUFREQ_ROOT="$T/cpufreq" sh "$T/synthesize.sh" >/dev/null
grep -q '^confidence=high$' "$T/synthesized.env" || fail "the 4-policy shape was not synthesized"
# The field values: Balanced and Performance at the policy's lowest step, Battery brought down to it.
[ "$(val BALANCED_CPU_MIN_MID)" = 499200 ] && [ "$(val PERFORMANCE_CPU_MIN_MID)" = 499200 ] || fail "fixture drifted: Balanced/Performance mid floors $(val BALANCED_CPU_MIN_MID)/$(val PERFORMANCE_CPU_MIN_MID)"
[ "$(val BATTERY_CPU_MIN_MID)" = 499200 ] || fail "Battery still holds the mid cluster at $(val BATTERY_CPU_MIN_MID) over Balanced's 499200"
grep -q '^# floor_order: BATTERY_CPU_MIN_MID 614400 -> 499200 ' "$T/synthesized.env" || fail "the lowering is not named in the file: $(grep floor_order "$T/synthesized.env" || echo none)"
ordered LITTLE MID
for _p in BATTERY BALANCED PERFORMANCE; do
  for _s in LITTLE MID; do range_ok "$_p" "$_s" || fail "$_p/$_s MIN/CAP/MAX range broken by the order"; done
done
# Nothing but floors moved: the same run without the order step gives the same file otherwise.
sed '/^for _fs in LITTLE MID BIG; do$/,/^done$/d' "$T/synthesize.sh" > "$T/raw.sh"
cp "$T/synthesized.env" "$T/ordered.env"
ASB_CPUFREQ_ROOT="$T/cpufreq" sh "$T/raw.sh" >/dev/null
[ "$(val BATTERY_CPU_MIN_MID)" = 614400 ] || fail "the fixture does not reproduce the field inversion: $(val BATTERY_CPU_MIN_MID)"
grep -v -e '^# generated_at=' -e '^# floor_order:' -e '^BATTERY_CPU_MIN_MID=' "$T/synthesized.env" > "$T/a"
grep -v -e '^# generated_at=' -e '^# floor_order:' -e '^BATTERY_CPU_MIN_MID=' "$T/ordered.env" > "$T/b"
cmp -s "$T/a" "$T/b" || fail "the order step changed more than the inverted floor: $(diff "$T/a" "$T/b" | head -n 4)"
# The reference 2-cluster shape with no frequency table: there the shares put Balanced's big
# floor (19.2 % of the hardware ceiling) over Performance's (17.6 %). Performance goes up to
# Balanced's floor - Balanced, and Smart with it, stays where it was on the most common shape -
# Battery was below both and stays, and again nothing but a floor moves.
rm -rf "$T/cpufreq"
cat > "$T/device_caps.env" <<'X'
cpu_policy_count=2
cpu_policy_list=6 0
cpu_policy0_hwmax=3628800
cpu_policy6_hwmax=4608000
fingerprint=OnePlus/test/user
X
ASB_CPUFREQ_ROOT="$T/cpufreq" sh "$T/raw.sh" >/dev/null
_rb="$(val BALANCED_CPU_MIN_BIG)"; _rp="$(val PERFORMANCE_CPU_MIN_BIG)"; _rt="$(val BATTERY_CPU_MIN_BIG)"
[ "$_rb" -gt "$_rp" ] && [ "$_rt" -le "$_rp" ] || fail "fixture drifted: raw big floors $_rt/$_rb/$_rp"
cp "$T/synthesized.env" "$T/raw.env"
ASB_CPUFREQ_ROOT="$T/cpufreq" sh "$T/synthesize.sh" >/dev/null
[ "$(val BALANCED_CPU_MIN_BIG)" = "$_rb" ] && [ "$(val BATTERY_CPU_MIN_BIG)" = "$_rt" ] && [ "$(val PERFORMANCE_CPU_MIN_BIG)" = "$_rb" ] \
  || fail "2-cluster big floors: $(val BATTERY_CPU_MIN_BIG)/$(val BALANCED_CPU_MIN_BIG)/$(val PERFORMANCE_CPU_MIN_BIG) (want $_rt/$_rb/$_rb)"
grep -q "^# floor_order: PERFORMANCE_CPU_MIN_BIG $_rp -> $_rb " "$T/synthesized.env" || fail "the Performance raise is not named in the file"
ordered LITTLE BIG
for _p in BATTERY BALANCED PERFORMANCE; do
  for _s in LITTLE BIG; do range_ok "$_p" "$_s" || fail "2-cluster $_p/$_s MIN/CAP/MAX range broken by the order"; done
done
grep -v -e '^# generated_at=' -e '^# floor_order:' -e '^PERFORMANCE_CPU_MIN_BIG=' "$T/synthesized.env" > "$T/a"
grep -v -e '^# generated_at=' -e '^# floor_order:' -e '^PERFORMANCE_CPU_MIN_BIG=' "$T/raw.env" > "$T/b"
cmp -s "$T/a" "$T/b" || fail "2-cluster: the order step changed more than the inverted floor: $(diff "$T/a" "$T/b" | head -n 4)"
# Floors that are already in order (real tables, every floor on the lowest step it may use):
# no line changes and nothing is noted.
mkdir -p "$T/cpufreq/policy0" "$T/cpufreq/policy6"
printf '%s\n' 3000000 2200000 1000000 2100000 900000 2800000 2000000 600000 1300000 1400000 2900000 > "$T/cpufreq/policy0/scaling_available_frequencies"
printf '%s\n' 4000000 3600000 3200000 2800000 2400000 2000000 1600000 1200000 800000 400000 > "$T/cpufreq/policy6/scaling_available_frequencies"
sed -i -e 's/^cpu_policy0_hwmax=.*/cpu_policy0_hwmax=3000000/' -e 's/^cpu_policy6_hwmax=.*/cpu_policy6_hwmax=4000000/' "$T/device_caps.env"
ASB_CPUFREQ_ROOT="$T/cpufreq" sh "$T/raw.sh" >/dev/null
cp "$T/synthesized.env" "$T/raw.env"
ASB_CPUFREQ_ROOT="$T/cpufreq" sh "$T/synthesize.sh" >/dev/null
ordered LITTLE BIG
grep -v '^# generated_at=' "$T/synthesized.env" > "$T/a"; grep -v '^# generated_at=' "$T/raw.env" > "$T/b"
cmp -s "$T/a" "$T/b" || fail "floors already in order were changed: $(diff "$T/a" "$T/b" | head -n 4)"
grep -q '^# floor_order:' "$T/synthesized.env" && fail "a lowering was noted where nothing was out of order"
# An unsupported topology writes provenance only; the order step has nothing to do and breaks nothing.
printf 'cpu_policy_count=5\ncpu_policy_list=0 1 2 3 4\nfingerprint=OnePlus/test/user\n' > "$T/device_caps.env"
sh "$T/synthesize.sh" >/dev/null
grep -q '^confidence=low$' "$T/synthesized.env" || fail "an unsupported topology lost its provenance"
grep -q '_CPU_MIN_' "$T/synthesized.env" && fail "an unsupported topology got floors"
echo "PASS synthesized floor order: per cluster Battery <= Balanced <= Performance with Balanced unmoved, the change named in the file, everything else as synthesized"
)

t_net_route_watch_dormant_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
R="$ROOT/runtime/asb_net_routes.sh"
fail() { echo "FAIL net route watcher dormant: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/mod/config"
printf 'net_route_tune=auto\nnet_congestion_wifi=auto\nnet_congestion_mobile=auto\n' > "$T/mod/config/governor.conf"
cat > "$T/bin/ip" <<'X'
#!/bin/sh
case "$*" in
  *"monitor route"*) echo 'netlink unavailable' >&2; exit 1 ;;
  *"route show table all"*) [ ! -f "$ASB_TEST_ROUTE_FILE" ] || cat "$ASB_TEST_ROUTE_FILE" ;;
esac
exit 0
X
cat > "$T/bin/sleep" <<'X'
#!/bin/sh
if [ "$1" = 60 ]; then
  echo poll >> "$ASB_TEST_POLLS"
  [ "${ASB_TEST_LOSE_ROUTE:-0}" != 1 ] || rm -f "$ASB_TEST_ROUTE_FILE"
fi
exit 0
X
chmod +x "$T/bin/ip" "$T/bin/sleep"
mkdir -p "$T/no-route"
ASB_TEST_POLLS="$T/no-route/polls"; export ASB_TEST_POLLS
ASB_TEST_ROUTE_FILE="$T/no-route/default"; export ASB_TEST_ROUTE_FILE
ASB_IP="$T/bin/ip" ASB_NET_STATE_DIR="$T/no-route" PATH="$T/bin:$PATH" MODDIR="$T/mod" sh "$R" watch >/dev/null 2>&1
[ ! -e "$T/no-route/polls" ] || fail "no-active-route branch entered fallback polling"
[ "$(cat "$T/no-route/net_routes_watch.mode")" = dormant ] || fail "no-route mode is not dormant"
grep -q 'no active default route' "$T/no-route/net_routes_watch.exit" || fail "no-route reason missing"
mkdir -p "$T/lost"
echo 'default via 10.0.0.1 dev wlan0 table wlan0 proto static' > "$T/lost/default"
ASB_TEST_POLLS="$T/lost/polls"; export ASB_TEST_POLLS
ASB_TEST_ROUTE_FILE="$T/lost/default"; export ASB_TEST_ROUTE_FILE
ASB_TEST_LOSE_ROUTE=1; export ASB_TEST_LOSE_ROUTE
ASB_IP="$T/bin/ip" ASB_NET_STATE_DIR="$T/lost" PATH="$T/bin:$PATH" MODDIR="$T/mod" sh "$R" watch >/dev/null 2>&1
[ "$(wc -l < "$T/lost/polls")" = 1 ] || fail "route loss did not stop on the first poll"
[ "$(cat "$T/lost/net_routes_watch.mode")" = dormant ] || fail "route-lost mode is not dormant"
grep -q 'active route lost' "$T/lost/net_routes_watch.exit" || fail "route-lost reason missing"
echo "PASS net route watcher dormant: no route skips fallback; route loss stops it immediately"
)

t_net_route_watch_ttl_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
R="$ROOT/runtime/asb_net_routes.sh"
fail() { echo "FAIL net route watcher TTL: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/mod/config" "$T/state"
printf 'net_route_tune=auto\nnet_congestion_wifi=auto\nnet_congestion_mobile=auto\n' > "$T/mod/config/governor.conf"
cat > "$T/bin/ip" <<'X'
#!/bin/sh
case "$*" in
  *"monitor route"*) echo 'netlink unavailable' >&2; exit 1 ;;
  *"route show table all"*) echo 'default via 10.0.0.1 dev wlan0 table wlan0 proto static' ;;
esac
exit 0
X
cat > "$T/bin/sleep" <<'X'
#!/bin/sh
[ "$1" = 60 ] && echo poll >> "$ASB_TEST_POLLS"
exit 0
X
chmod +x "$T/bin/ip" "$T/bin/sleep"
ASB_TEST_POLLS="$T/polls"; export ASB_TEST_POLLS
ASB_IP="$T/bin/ip" ASB_NET_STATE_DIR="$T/state" PATH="$T/bin:$PATH" MODDIR="$T/mod" sh "$R" watch >/dev/null 2>&1
[ "$(wc -l < "$T/polls")" = 15 ] || fail "fallback did not stop after 15 polls: $(wc -l < "$T/polls")"
[ "$(cat "$T/state/net_routes_watch.mode")" = dormant ] || fail "dormant mode not recorded"
grep -q 'fallback TTL exhausted after 15 polls' "$T/state/net_routes_watch.exit" || fail "dormant reason missing"
grep -q 'route link watcher: dormant' "$ROOT/tools/asb_diag.sh" || fail "diag does not explain dormant state"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "diag copies diverged"
echo "PASS net route watcher TTL: broken netlink gets 15 polls, then a diagnosable dormant state"
)


t_battery_jank_guard_runtime() (
# Battery insurance must react to measured frame windows, never learn like Smart.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL Battery jank guard: $*" >&2; exit 1; }
for pin in \
  'g_asb_cfg.battery_jank_guard && fsm->profile_idx == PROFILE_BATTERY' \
  'm->misc.screen_on && !m->misc.camera_active && !fsm->thermal_cap' \
  'asb_bjank_capture_live(now)' \
  'df >= ASB_BJANK_MIN_FRAMES && dj >= ASB_BJANK_MIN_JANKY' \
  'dj * 100L >= df * ASB_BJANK_MIN_PCT' \
  'df >= ASB_BJANK_SHORT_FRAMES' \
  'dj * 100L >= df * ASB_BJANK_SHORT_PCT' \
  'g_unlock_until_ms = now_ms + ASB_BJANK_TTL_MS' \
  'g_unlock_lift_now = 1' \
  'g_unlock_edge = 1'; do
  grep -Fq "$pin" "$G" || fail "missing safety/runtime pin: $pin"
done
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS Battery jank guard (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^\/\* Battery jank insurance (fix236)/,/^static int g_rec_on_applied/p' "$G" | sed '$d' \
  | sed "s#\"/data/adb/asb/logkit/full_day_webui.lock\"#\"$T/lock\"#" > "$T/b.c"
grep -q 'asb_battery_jank_guard_tick' "$T/b.c" || fail 'runtime block extraction failed'
mkdir -p "$T/lock"
cp /proc/sys/kernel/random/boot_id "$T/lock/boot_id"
printf '%s\n' "$$" > "$T/lock/pid"
: > "$T/gfx"
cat > "$T/t.c" <<X
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/stat.h>
#include <stdarg.h>
#define ASB_GFX_FILE "$T/gfx"
#define ASB_APP_GAMING 3
enum { PROFILE_BATTERY, PROFILE_BALANCED, PROFILE_PERFORMANCE, PROFILE_SMART };
typedef struct { int profile_idx, thermal_cap; } asb_fsm_t;
typedef struct { struct { int screen_on, camera_active; } misc; } asb_metrics_t;
static struct { int battery_jank_guard, unlock_lift_pct; } g_asb_cfg = { 1, 80 };
static struct { uint64_t app_hash; int app_hint; char app_pkg_cached[64]; } g_smart_rt = { 7, 0, "com.example.launcher" };
static int g_pkg_detect_ok = 1;
static int g_bhold_allow = 1, g_bhold_spoil = 0;
static char probe_args[200];
static long g_unlock_until_ms = 0, test_now_ms = 10000;
static int g_unlock_lift_now = 0, g_unlock_edge = 0, probe_calls = 0;
static const char *g_unlock_arm_why = "";
static long gfx_frames = 1000, gfx_janky = 10;
static long sys_frames = 500, sys_janky = 5;
static long asb_clock_ms(clockid_t which) { (void)which; return test_now_ms; }
static int asb_gfx_read_pkg(const char *pkg, long *fr, long *jk) {
    if (!strcmp(pkg, "com.example.launcher")) { *fr = gfx_frames; *jk = gfx_janky; return 0; }
    if (!strcmp(pkg, "com.android.systemui")) { *fr = sys_frames; *jk = sys_janky; return 0; }
    return -1;
}
static void asb_run_modscript(const char *script, const char *pkg) {
    (void)script; snprintf(probe_args, sizeof(probe_args), "%s", pkg); probe_calls++;
}
static void asb_log(const char *fmt, ...) { (void)fmt; }
static int asb_unlock_lift_share(int profile_idx) { return profile_idx == PROFILE_BATTERY ? g_asb_cfg.unlock_lift_pct * 4 / 5 : g_asb_cfg.unlock_lift_pct; }
#include "b.c"
static int bad = 0;
#define CHK(c, what) do { if (!(c)) { printf("%s\\n", what); bad = 1; } } while (0)
static void advance_file(void) {
    static int seq = 0;
    struct timespec ts[2];
    ts[0].tv_sec = time(NULL) + 2 + ++seq; ts[0].tv_nsec = 0; ts[1] = ts[0];
    utimensat(AT_FDCWD, ASB_GFX_FILE, ts, 0);
}
int main(void) {
    asb_fsm_t f = { PROFILE_BATTERY, 0 };
    asb_metrics_t m = { { 1, 0 } };
    asb_battery_jank_guard_tick(&f, &m);
    CHK(probe_calls == 1 && !g_unlock_lift_now, "initial probe triggered a lift");
    CHK(!strcmp(probe_args, "com.example.launcher com.android.systemui"),
        "fix271: the probe does not name the SystemUI window the guard reads");
    advance_file(); asb_battery_jank_guard_tick(&f, &m);
    CHK(g_bjank_frames == 1000 && g_bjank_janky == 10, "baseline not captured");
    CHK(probe_calls == 1 && !g_unlock_lift_now, "baseline triggered a lift");
    advance_file(); gfx_frames = 1400; gfx_janky = 50; test_now_ms += 1000;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(g_bjank_windows == 2 && g_bjank_triggers == 1, "foreground/SystemUI windows not measured independently");
    CHK(g_unlock_lift_now && g_bjank_armed && g_unlock_until_ms == test_now_ms + 10000,
        "bounded lift not armed");
    CHK(!strcmp(g_unlock_arm_why, "battery jank guard"), "ownership reason missing");
    f.profile_idx = PROFILE_BALANCED; asb_battery_jank_guard_tick(&f, &m);
    CHK(!g_unlock_lift_now && g_unlock_until_ms == 0, "non-Battery profile kept the lift");
    f.profile_idx = PROFILE_BATTERY; g_smart_rt.app_hash = 8;
    advance_file(); asb_battery_jank_guard_tick(&f, &m);
    advance_file(); gfx_frames = 1800; gfx_janky = 90;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(g_bjank_armed && g_unlock_lift_now, "second measured window not armed");
    test_now_ms += 11000; asb_battery_jank_guard_tick(&f, &m);
    CHK(!g_bjank_armed, "TTL did not expire");
    g_unlock_lift_now = 0; g_unlock_until_ms = 0; /* ordinary unlock owner sees the same expiry */
    m.misc.camera_active = 1;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(g_bjank_frames == -1 && probe_calls == 1, "camera gate failed or polled");
    m.misc.camera_active = 0; f.thermal_cap = 1;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(probe_calls == 1, "thermal gate failed");
    f.thermal_cap = 0; g_smart_rt.app_hint = ASB_APP_GAMING;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(probe_calls == 1, "game entered Battery insurance");
    g_smart_rt.app_hint = 0; g_bjank_log_ts = 0;
    unlink("$T/lock/pid"); asb_battery_jank_guard_tick(&f, &m);
    CHK(probe_calls == 1 && g_bjank_frames == -1, "missing live recorder was ignored");
    /* A smooth foreground must not hide a janky launcher/shade/recents SystemUI window. */
    FILE *pf = fopen("$T/lock/pid", "w"); fprintf(pf, "%d\n", getpid()); fclose(pf);
    g_bjank_log_ts = 0; g_smart_rt.app_hash = 9;
    gfx_frames = 2000; gfx_janky = 20; sys_frames = 500; sys_janky = 5;
    advance_file(); asb_battery_jank_guard_tick(&f, &m);
    advance_file(); gfx_frames = 2400; gfx_janky = 30; sys_frames = 900; sys_janky = 45;
    unsigned long before = g_bjank_triggers;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(g_bjank_triggers == before + 1 && g_bjank_armed,
        "SystemUI jank was hidden by a smooth foreground package");
    /* A short but visibly rough 150-frame window must not wait for 300 frames. */
    f.profile_idx = PROFILE_BALANCED; asb_battery_jank_guard_tick(&f, &m);
    f.profile_idx = PROFILE_BATTERY; g_smart_rt.app_hash = 10;
    gfx_frames = 3000; gfx_janky = 30; sys_frames = 1000; sys_janky = 10;
    advance_file(); asb_battery_jank_guard_tick(&f, &m);
    advance_file(); gfx_frames = 3150; gfx_janky = 50;
    before = g_bjank_triggers;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(g_bjank_triggers == before + 1 && g_bjank_armed,
        "short 150-frame high-jank window did not arm the bounded guard");
    CHK(g_bhold_spoil == 1, "fix271: a guard lift did not spoil the hold measurement window");
    /* fix271: an app whose measured hold was released is not lifted by the guard either;
     * SystemUI is a separate surface and keeps its own window. */
    f.profile_idx = PROFILE_BALANCED; asb_battery_jank_guard_tick(&f, &m);
    f.profile_idx = PROFILE_BATTERY; g_smart_rt.app_hash = 11; g_bhold_allow = 0; g_bhold_spoil = 0;
    gfx_frames = 4000; gfx_janky = 40; sys_frames = 2000; sys_janky = 20;
    advance_file(); asb_battery_jank_guard_tick(&f, &m);
    advance_file(); gfx_frames = 4400; gfx_janky = 120;
    before = g_bjank_triggers;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(g_bjank_triggers == before && !g_bjank_armed && !g_bhold_spoil,
        "fix271: the guard lifted an app whose hold was released");
    advance_file(); gfx_frames = 4800; gfx_janky = 125; sys_frames = 2400; sys_janky = 80;
    asb_battery_jank_guard_tick(&f, &m);
    CHK(g_bjank_triggers == before + 1 && g_bjank_armed, "fix271: SystemUI jank lost its own window");
    g_bhold_allow = 1;
    return bad;
}
X
"$CC" -std=c11 -Wall -Wextra -Werror -D_GNU_SOURCE -I"$T" "$T/t.c" -o "$T/t" || fail 'runtime fixture did not compile'
"$T/t" || fail 'runtime behavior mismatch'
echo "PASS Battery jank guard: live capture gate, long/short windows, SystemUI and bounded handback"
)

t_battery_hold_learn_runtime() (
# fix271: whether a finger may hold the Battery lift is decided per app from that app's own
# frames - windows alternate hold / no hold; kept where the hold removes a quarter of the
# janky frames and 1.5 points, released after six windows a side without that, kept when the
# frames are too few or absent. Thermal or a jank-guard lift spoils a window. Verdicts persist
# and are retested after 21 days. The REAL block runs against a fake clock and frame file.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL Battery hold learner: $*" >&2; exit 1; }
for pin in \
  'if (touch_active && asb_unlock_touch_hold_ok(profile_idx) && g_unlock_until_ms > 0 &&' \
  'if (profile_idx == PROFILE_BATTERY) return g_bhold_allow;' \
  'asb_bhold_tick(&fsm, &metrics);' \
  '(g_bhold_allow || strcmp(pkg, "com.android.systemui") == 0)' \
  'battery_hold=%d\nbattery_hold_kept=%d'; do
  grep -Fq "$pin" "$G" || fail "missing pin: $pin"
done
grep -q '^battery_hold_learn=1$' "$ROOT/config/governor.conf" || fail 'not shipped on'
grep -q '^battery_hold_learn|internal|' "$ROOT/config/key_ownership.tsv" || fail 'key not registered'
grep -q 'battery_hold.tsv' "$ROOT/runtime/asb_smart_reset.sh" || fail 'the Smart reset keeps stale verdicts'
grep -q 'Battery scroll hold, measured per app' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag says nothing about the verdicts'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'system/bin/asbdiag is stale'
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS Battery hold learner (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^\/\* Battery scroll hold, measured per app (fix271)/,/^\/\* Battery jank insurance (fix236)/p' "$G" | sed '$d' > "$T/b.c"
grep -q 'static void asb_bhold_tick' "$T/b.c" || fail 'block extraction failed'
cat > "$T/t.c" <<X
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <stdarg.h>
static long fake_now = 1800000000L;
#define time(x) ((time_t)fake_now)
#define ASB_GFX_FILE "$T/gfx"
#define ASB_BHOLD_FILE "$T/hold.tsv"
#define ASB_DEBUG_BUILD 0
#define ASB_APP_GAMING 3
enum { PROFILE_BATTERY, PROFILE_BALANCED, PROFILE_PERFORMANCE, PROFILE_SMART };
typedef struct { int profile_idx, thermal_cap; } asb_fsm_t;
typedef struct { struct { int screen_on, camera_active; } misc; } asb_metrics_t;
static struct { int battery_hold_learn, unlock_lift_s, smart_pkg_plaintext; } g_asb_cfg = { 1, 3, 1 };
static struct { uint64_t app_hash; int app_hint; char app_pkg_cached[64]; } g_smart_rt = { 1, 0, "com.example.feed" };
static int g_pkg_detect_ok = 1, g_bhold_allow = 1, probe_calls = 0;
static char last_log[300];
static long cur_frames = 0, cur_janky = 0;
static long g_touch_last_ts = 0;
static int file_has_pkg = 1;
static int asb_smart_is_system_ui(const char *p) { return !strcmp(p, "com.android.systemui"); }
static int asb_gfx_read_pkg(const char *pkg, long *fr, long *jk) {
    if (!file_has_pkg || strcmp(pkg, g_smart_rt.app_pkg_cached)) return -1;
    *fr = cur_frames; *jk = cur_janky; return 0;
}
static void asb_run_modscript(const char *s, const char *a) { (void)s; (void)a; probe_calls++; }
static void asb_log(const char *fmt, ...) { va_list ap; va_start(ap, fmt); vsnprintf(last_log, sizeof(last_log), fmt, ap); va_end(ap); }
#include "b.c"
static int bad = 0;
#define CHK(c, what) do { if (!(c)) { printf("%s\\n", what); bad = 1; } } while (0)
static asb_fsm_t F = { PROFILE_BATTERY, 0 };
static asb_metrics_t M = { { 1, 0 } };
static void touch_file(void) {
    FILE *f = fopen(ASB_GFX_FILE, "w"); if (f) { fputs("x\\n", f); fclose(f); }
    struct timespec ts[2]; ts[0].tv_sec = fake_now; ts[0].tv_nsec = 0; ts[1] = ts[0];
    utimensat(AT_FDCWD, ASB_GFX_FILE, ts, 0);
}
/* One probe answer 180 s later carrying df/dj more frames since the last one. */
static void step(long df, long dj) {
    fake_now += 180; g_touch_last_ts = fake_now;
    cur_frames += df; cur_janky += dj; touch_file(); asb_bhold_tick(&F, &M);
}
static void step_idle(void) {
    fake_now += 180; touch_file(); asb_bhold_tick(&F, &M);
}
static void app(uint64_t h, const char *pkg) {
    g_smart_rt.app_hash = h; snprintf(g_smart_rt.app_pkg_cached, 64, "%s", pkg);
    cur_frames = 100000; cur_janky = 1000;
}
static asb_bhold_app_t *rec(uint64_t h) {
    for (int i = 0; i < ASB_BHOLD_APPS; i++) if (g_bhold[i].hash == h) return &g_bhold[i];
    return NULL;
}
int main(void) {
    /* Not Battery: nothing measured, the hold allowed. */
    F.profile_idx = PROFILE_BALANCED; asb_bhold_tick(&F, &M);
    CHK(probe_calls == 0 && g_bhold_allow == 1 && g_bhold_now == -1, "measured outside Battery");
    F.profile_idx = PROFILE_BATTERY;
    /* App 1: the hold cuts the jank (3 % with, 10 % without) - kept. */
    app(1, "com.example.feed"); g_touch_last_ts = fake_now;
    asb_bhold_tick(&F, &M);
    CHK(probe_calls == 1 && g_bhold_now == 2 && g_bhold_allow == 1, "a new app is not tested hold-first");
    step_idle();
    CHK(probe_calls == 1, "an untouched screen launched another probe");
    step(0, 0);
    CHK(probe_calls == 2, "new interaction did not permit the next probe");
    for (int w = 0; w < 6 && rec(1)->state == 0; w++) {
        int arm = g_bhold_allow;
        step(1500, arm ? 45 : 150);
    }
    CHK(rec(1) && rec(1)->state == 1 && g_bhold_allow == 1, "a helpful hold was not kept");
    CHK(strstr(last_log, "helps") != NULL, "the verdict was not logged");
    long pc = probe_calls; step(1500, 45);
    CHK(probe_calls == pc, "a decided app is still probed");
    /* App 2: the hold changes nothing (5 % either way) - released after six windows a side. */
    app(2, "com.example.chat");
    asb_bhold_tick(&F, &M); step(0, 0);
    for (int w = 0; w < 14 && rec(2)->state == 0; w++) step(1500, 75);
    CHK(rec(2)->state == 2 && g_bhold_allow == 0 && g_bhold_now == 0, "a useless hold was not released");
    CHK(rec(2)->windows[0] == 6 && rec(2)->windows[1] == 6, "released before six windows a side");
    /* App 3: thermal spoils the window it touched. */
    app(3, "com.example.maps");
    asb_bhold_tick(&F, &M); step(0, 0);
    F.thermal_cap = 1; asb_bhold_tick(&F, &M); F.thermal_cap = 0;
    step(1500, 30);
    CHK(rec(3)->windows[0] + rec(3)->windows[1] == 0, "a thermally capped window was counted");
    g_bhold_spoil = 1; step(1500, 30);
    CHK(rec(3)->windows[0] + rec(3)->windows[1] == 0, "a jank-guard-lifted window was counted");
    step(1500, 30);
    CHK(rec(3)->windows[0] + rec(3)->windows[1] == 1, "a clean window after a spoiled one was lost");
    /* App 4: no frames Android counts - the hold stays after six probes. */
    app(4, "com.example.reader"); file_has_pkg = 0;
    asb_bhold_tick(&F, &M);
    for (int w = 0; w < 6; w++) step(0, 0);
    CHK(rec(4)->state == 1 && g_bhold_allow == 1, "an app with no frames lost the hold");
    file_has_pkg = 1;
    /* SystemUI / launcher and games stay out and are never probed. */
    pc = probe_calls;
    app(5, "com.android.systemui"); asb_bhold_tick(&F, &M);
    CHK(g_bhold_allow == 1 && probe_calls == pc && !rec(5), "SystemUI entered the learner");
    app(6, "com.example.game"); g_smart_rt.app_hint = ASB_APP_GAMING; asb_bhold_tick(&F, &M);
    CHK(g_bhold_allow == 1 && probe_calls == pc && !rec(6), "a game entered the learner");
    g_smart_rt.app_hint = 0;
    /* Off switch: every app keeps the hold, as before. */
    app(2, "com.example.chat"); g_asb_cfg.battery_hold_learn = 0; asb_bhold_tick(&F, &M);
    CHK(g_bhold_allow == 1, "battery_hold_learn=0 still released the hold");
    g_asb_cfg.battery_hold_learn = 1;
    /* Persistence: the verdicts come back after a restart. */
    memset(g_bhold, 0, sizeof(g_bhold)); g_bhold_loaded = 0;
    asb_bhold_tick(&F, &M);
    CHK(rec(1) && rec(1)->state == 1 && rec(2) && rec(2)->state == 2 && g_bhold_allow == 0,
        "verdicts were not persisted");
    /* After 21 days a verdict is tested again, hold-first. */
    fake_now += 22L * 24 * 3600; asb_bhold_tick(&F, &M);
    CHK(rec(2)->state == 0 && g_bhold_allow == 1 && g_bhold_now == 2, "an old verdict was not retested");
    /* A corrupt file is ignored line by line, never trusted. */
    FILE *hf = fopen(ASB_BHOLD_FILE, "w");
    fputs("zz 1 1 0 1 1 1 1 1 1 1 1\\n00000000000000aa 1 0 0 10 20 0 0 0 0 0 0\\n00000000000000bb 2 0 0 10 1 10 1 6 6 5 5\\n", hf);
    fclose(hf);
    memset(g_bhold, 0, sizeof(g_bhold)); g_bhold_loaded = 0; asb_bhold_load();
    CHK(!rec(0xaa) && rec(0xbb) && rec(0xbb)->state == 2, "a corrupt verdict line was trusted");
    int k, r, t; asb_bhold_counts(&k, &r, &t);
    CHK(k == 0 && r == 1 && t == 0, "counts wrong");
    /* No readable touch stream: retain the old bounded probe cadence. */
    app(7, "com.example.nosensors"); g_touch_last_ts = 0;
    asb_bhold_tick(&F, &M); pc = probe_calls; step_idle();
    CHK(probe_calls == pc + 1, "touch-not-exposed fallback disabled learning");
    return bad;
}
X
"$CC" -std=c11 -Wall -Wextra -Werror -Wno-unused-function -D_GNU_SOURCE -I"$T" "$T/t.c" -o "$T/t" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail 'fixture did not compile'; }
"$T/t" || fail 'runtime behavior mismatch'
echo "PASS Battery hold learner: kept where it cuts the jank, released where it does not, spoiled/empty windows, gates, persistence and retest"
)

t_manual_screen_switches_runtime() (
# fix248: LTE with the screen off, 5G only when needed and Wi-Fi power save with the screen off
# are the user's switches, but the tuner that drives them was only started from the Smart
# tick - on Battery, Balanced and Performance they never ran (an OP15 on Battery: two days,
# 1.9 GiB of mobile data, applies=19 and light_watch=0 in every snapshot). The governor now
# runs the tuner at every screen change on a manual profile, in a "manual" mode that does the
# switches and writes none of Smart's memory and I/O nodes.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"; D="$ROOT/runtime/smart_dynamic_tune.sh"
fail() { echo "FAIL manual screen switches: $*" >&2; exit 1; }
awk '/^static int asb_smart_tick\(const asb_metrics_t \*m, const asb_fsm_t \*fsm\) \{$/ { t = 1 }
     t && /if \(!g_smart_rt.enabled \|\| !g_smart_store_loaded\) \{/ { e = 1 }
     t && e && /asb_manual_screen_tune\(m\);/ { c = 1 }
     t && /^    g_manual_tune_screen = -1;$/ { r = 1 }
     t && /^    time_t now = time\(NULL\);$/ { exit }
     END { exit !(e && c && r) }' "$G" || fail "the Smart tick does not hand manual profiles to the screen hook"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
if [ -n "$CC" ]; then
  awk '/^static int g_manual_tune_screen = -1;$/ { on = 1 } on { print } on && /^static void asb_manual_screen_tune\(/ { last = 1 } last && /^}$/ { exit }' "$G" > "$T/h.c"
  grep -q 'asb_run_modscript("runtime/smart_dynamic_tune.sh", args);' "$T/h.c" || fail 'hook extraction failed'
  grep -q '^static int asb_evn_tune_slot(time_t now, int screen_on) {$' "$T/h.c" || fail 'the night slot of the hook is gone'
  cat > "$T/t.c" <<X
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#define ASB_EVN_ON "$T/night_on"
#define ASB_EVN_TO_H 6
typedef struct { struct { int screen_on; } misc; } asb_metrics_t;
static struct { int app_hint; } g_smart_rt;
static int g_smart_last_tune_sig = 7;
static int runs = 0; static char last[64];
static void asb_run_modscript(const char *p, const char *a) { (void)p; runs++; snprintf(last, sizeof(last), "%s", a); }
#include "$T/h.c"
int main(void) {
    asb_metrics_t m; int bad = 0;
    g_smart_rt.app_hint = 2; m.misc.screen_on = 1;
    asb_manual_screen_tune(&m);
    if (runs != 1 || strcmp(last, "2 0 1 manual")) { printf("first manual tick: runs=%d args=%s\n", runs, last); bad = 1; }
    if (g_smart_last_tune_sig != -1) { printf("Smart would not re-run its tuner\n"); bad = 1; }
    asb_manual_screen_tune(&m); asb_manual_screen_tune(&m);
    if (runs != 1) { printf("the tuner forked on ticks without a screen change\n"); bad = 1; }
    m.misc.screen_on = 0; g_smart_rt.app_hint = 0;
    asb_manual_screen_tune(&m);
    if (runs != 2 || strcmp(last, "0 0 0 manual")) { printf("screen off: runs=%d args=%s\n", runs, last); bad = 1; }
    g_manual_tune_screen = -1;
    asb_manual_screen_tune(&m);
    if (runs != 3) { printf("a return from Smart did not re-run the switches\n"); bad = 1; }
    /* V67-test14: the night slot - the screen off inside 18:00-06:00 with night experiments on. */
    setenv("TZ", "UTC", 1); tzset();
    time_t d0 = 1798070400;   /* 2026-12-24 00:00 UTC */
    if (asb_evn_tune_slot(d0 + 19 * 3600, 0) || asb_evn_tune_slot(d0 + 3 * 3600, 0)) { printf("the night slot is on with the experiments off\n"); bad = 1; }
    FILE *nf = fopen(ASB_EVN_ON, "w"); if (nf) fclose(nf);
    if (!asb_evn_tune_slot(d0 + 18 * 3600, 0) || !asb_evn_tune_slot(d0 + 23 * 3600 + 3599, 0) || !asb_evn_tune_slot(d0 + 5 * 3600 + 3599, 0)) { printf("no night slot inside 18:00-06:00\n"); bad = 1; }
    if (asb_evn_tune_slot(d0 + 6 * 3600, 0) || asb_evn_tune_slot(d0 + 12 * 3600, 0) || asb_evn_tune_slot(d0 + 17 * 3600 + 3599, 0)) { printf("a night slot in the daytime\n"); bad = 1; }
    if (asb_evn_tune_slot(d0 + 19 * 3600, 1)) { printf("a night slot with the screen on\n"); bad = 1; }
    return bad;
}
X
  "$CC" -std=c11 -Wall -Wextra -Werror -o "$T/t" "$T/t.c" || fail 'hook fixture did not compile'
  "$T/t" || fail 'hook behaviour'
fi
mkdir -p "$T/mod/runtime" "$T/mod/config" "$T/asb" "$T/vm" "$T/lru" "$T/blk/sda/queue" "$T/dev" "$T/bin"
for n in dirty_bytes dirty_background_bytes dirty_ratio dirty_background_ratio laptop_mode watermark_scale_factor swappiness; do echo 77 > "$T/vm/$n"; done
echo 0 > "$T/vm/dirty_bytes"; echo 1 > "$T/lru/enabled"; echo 0 > "$T/blk/sda/queue/rotational"
echo 128 > "$T/blk/sda/queue/read_ahead_kb"; echo 128 > "$T/blk/sda/queue/nr_requests"
printf 'wifi_powersave=screen_off\nnet_screen_off_lte=1\nnet_lte_light=1\n' > "$T/mod/config/governor.conf"
printf '#!/bin/sh\necho "lte $*" >> "%s/calls"\n' "$T" > "$T/mod/runtime/asb_lte_screenoff.sh"
printf '#!/bin/sh\necho "audio $*" >> "%s/calls"\n' "$T" > "$T/mod/runtime/asb_audio_apply.sh"
cat > "$T/bin/iw" <<X
#!/bin/sh
case "\$*" in
  *"get power_save"*) echo "Power save: \$(cat "$T/pm")" ;;
  *"set power_save on"*) echo on > "$T/pm"; echo "iw on" >> "$T/calls" ;;
  *"set power_save off"*) echo off > "$T/pm"; echo "iw off" >> "$T/calls" ;;
esac
X
chmod 755 "$T/bin/iw"
sed -e "s#/data/adb/modules/AutoSystemBoost#$T/mod#g" -e "s#/data/adb/asb#$T/asb#g" -e "s#/proc/sys/vm#$T/vm#g" \
    -e "s#/sys/kernel/mm/lru_gen#$T/lru#g" -e "s#/sys/block/sd\*#$T/blk/sd*#g" -e "s#/dev/\.asb#$T/dev#g" "$D" > "$T/tune.sh"
grep -q "$T/vm/watermark_scale_factor" "$T/tune.sh" || fail 'tuner path rewrite failed'
snap() { cat "$T/vm/"* "$T/lru/enabled" "$T/blk/sda/queue/"* | tr '\n' ' '; }
before="$(snap)"
echo off > "$T/pm"; : > "$T/calls"
PATH="$T/bin:$PATH" sh "$T/tune.sh" 0 0 0 manual
grep -qx 'lte arm' "$T/calls" || fail "manual screen-off did not arm LTE with the screen off: $(cat "$T/calls")"
grep -qx 'iw on' "$T/calls" || fail 'manual screen-off did not turn Wi-Fi power save on'
grep -q '^audio' "$T/calls" && fail 'manual mode ran the DSP mirror'
[ "$(snap)" = "$before" ] || fail "manual mode wrote memory or I/O nodes: $before -> $(snap)"
[ -e "$T/asb/wmark_restore" ] && fail 'manual mode saved a watermark it never lowered'
: > "$T/calls"
PATH="$T/bin:$PATH" sh "$T/tune.sh" 2 0 1 manual
grep -qx 'lte screen_on' "$T/calls" || fail "manual screen-on did not start the 5G watcher: $(cat "$T/calls")"
grep -qx 'iw off' "$T/calls" || fail 'manual screen-on did not give Wi-Fi power save back'
[ "$(snap)" = "$before" ] || fail 'manual screen-on wrote memory or I/O nodes'
printf 'wifi_powersave=off\nnet_screen_off_lte=1\nnet_lte_light=1\n' > "$T/mod/config/governor.conf"
echo off > "$T/asb/wifipm_baseline"; echo on > "$T/pm"; : > "$T/calls"
PATH="$T/bin:$PATH" sh "$T/tune.sh" 2 0 1 manual
grep -qx 'iw off' "$T/calls" && fail "manual screen-on turned off the power save a Battery profile forces on"
: > "$T/calls"
PATH="$T/bin:$PATH" sh "$T/tune.sh" 0 0 0
[ "$(cat "$T/vm/laptop_mode")" = 1 ] || fail 'Smart screen-off no longer writes its memory nodes'
[ "$(cat "$T/vm/watermark_scale_factor")" = 10 ] || fail 'Smart screen-off no longer relaxes the watermark'
grep -qx 'lte arm' "$T/calls" || fail 'Smart screen-off no longer arms LTE'
# 16.12: a Smart "radio" grant turns the user's wifi_powersave=off into screen_off, and only then
printf 'wifi_powersave=off\n' > "$T/mod/config/governor.conf"; rm -f "$T/asb/wifipm_restore"; echo off > "$T/pm"; : > "$T/calls"
PATH="$T/bin:$PATH" sh "$T/tune.sh" 0 0 0
grep -qx 'iw on' "$T/calls" && fail 'Wi-Fi power save turned on with the setting off and no Smart grant'
mkdir -p "$T/asb/smart_auth"; echo since=1 > "$T/asb/smart_auth/radio_wifi"
PATH="$T/bin:$PATH" sh "$T/tune.sh" 0 0 0
grep -qx 'iw on' "$T/calls" || fail 'the Smart radio grant did not turn Wi-Fi power save on with the screen off'
: > "$T/calls"; PATH="$T/bin:$PATH" sh "$T/tune.sh" 2 0 1
grep -qx 'iw off' "$T/calls" || fail 'screen-on did not give Wi-Fi power save back after a Smart grant'
rm -f "$T/asb/smart_auth/radio_wifi"
A="$ROOT/action.sh"
sed -n '/^if \[ "$(_cfg net_lte_light)" = "1" \]; then$/,/^else$/p' "$A" | sed '$d' > "$T/a.sh"; echo fi >> "$T/a.sh"
grep -q 'T_N_LTE_LIGHT_IDLE' "$T/a.sh" || fail 'action block extraction failed'
mkdir -p "$T/am/runtime"
act() {
  printf '#!/bin/sh\nprintf "%%b" "%s"\n' "$1" > "$T/am/runtime/asb_lte_screenoff.sh"
  MODDIR="$T/am" sh -c '_cfg() { [ "$1" = net_lte_light ] && echo 1 || echo 0; }; _f() { _x="$1"; shift; printf "$_x\n" "$@"; }
    T_N_LTE_LIGHT_LTE=LTE; T_N_LTE_LIGHT_5G=WATCH; T_N_LTE_LIGHT_IDLE=IDLE; T_N_LTE_STOP="STOP %s"; . "$1"' _ "$T/a.sh" | tr -d ' '
}
[ "$(act 'reason=none\nlight_watch=0\nunsupported=0\n')" = IDLE ] || fail "action says the traffic is watched with no watcher running"
[ "$(act 'reason=none\nlight_watch=1\nunsupported=0\n')" = WATCH ] || fail 'action lost the watching line'
[ "$(act 'reason=light\nlight_watch=1\nunsupported=0\n')" = LTE ] || fail 'action lost the LTE line'
[ "$(act 'reason=none\nlight_watch=0\nunsupported=1\nlast=apply: no\n')" = "STOPapply:no" ] || fail 'action hides that the switch stopped itself'
for l in ar de es fr hy id it pt ru tr uk zh; do
  grep -q '^T_N_LTE_LIGHT_IDLE="' "$ROOT/runtime/i18n/action_$l.sh" || fail "T_N_LTE_LIGHT_IDLE missing: $l"
done
echo "PASS manual screen switches: LTE, 5G-on-demand and Wi-Fi power save follow the screen on every profile; manual mode leaves memory and I/O to the profile"
)

t_fix253_power_smoothness_runtime() (
# Field fix253: reduce ASB's own noisy screen-off cadence, and let Battery's scheduler
# notice foreground work a little sooner without turning Battery into Balanced.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL fix253 power/smoothness: $*" >&2; exit 1; }
bat="$(awk -F= '$1 == "WALT_TOPAPP_WEIGHT" { print $2 }' "$ROOT/profiles/battery.sh")"
bal="$(awk -F= '$1 == "WALT_TOPAPP_WEIGHT" { print $2 }' "$ROOT/profiles/balanced.sh")"
[ "$bat" = 105 ] || fail "Battery foreground weight is $bat, want the bounded 105 step"
[ "$bal" -gt "$bat" ] || fail "Battery no longer sits below Balanced ($bat vs $bal)"
for pin in \
  'CPU_MAX_LITTLE="${BATTERY_CPU_MAX_LITTLE:-1670400}"' \
  'CPU_MAX_BIG="${BATTERY_CPU_MAX_BIG:-1632000}"' \
  'GPU_MAX_PCT="${BATTERY_GPU_MAX_PCT:-44}"'; do
  grep -Fq "$pin" "$ROOT/profiles/battery.sh" || fail "Battery ceiling changed unexpectedly: $pin"
done
grep -Fq '#define TIMER_IDLE_NOISY_S 30' "$ROOT/src/asb_governor.c" || fail 'noisy screen-off cadence is not 30 s'
grep -Fq 'fsm.plan.idle_noisy_slow ? TIMER_IDLE_NOISY_S' "$ROOT/src/asb_governor.c" || fail 'the slower tier is not wired into the timer'
grep -Fq 'Display,' "$ROOT/src/asb_governor.c" || fail 'event-driven display response is not documented'
echo "PASS fix253 power/smoothness: Battery foreground response stays below Balanced; noisy screen-off ASB checks are capped at 120/h with event-driven wake paths kept"
)

t_native_warning_locale_runtime() (
# CI regression: GCC uses curly diagnostic quotes in a UTF-8 locale. The same reviewed
# warning must keep the same inventory signature, while a genuinely different site fails.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/asb_warning_locale.XXXXXX")"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL native warning locale: $*" >&2; exit 1; }
cat > "$T/gcc" <<'FAKE_GCC'
#!/bin/sh
printf '%s\n' "${LC_ALL-}" > "$ASB_FAKE_GCC_DIR/locale"
if [ "$LC_ALL" = C ]; then
  printf "/work/src/asb_governor.c:10:2: warning: conversion from '%s' to 'float' may change value [-Wconversion]\n" \
    "${ASB_FAKE_GCC_TYPE:-int}" >&2
else
  printf "/work/src/asb_governor.c:10:2: warning: conversion from ‘%s’ to ‘float’ may change value [-Wconversion]\n" \
    "${ASB_FAKE_GCC_TYPE:-int}" >&2
fi
FAKE_GCC
chmod 755 "$T/gcc"
printf '1\n' > "$T/baseline"
printf "asb_governor.c|conversion from 'int' to 'float' may change value [-Wconversion]\n" > "$T/inventory"
export ASB_FAKE_GCC_DIR="$T"
run_gate() {
  env LC_ALL=C.utf8 CC="$T/gcc" ASB_WARNING_BASELINE="$T/baseline" \
    ASB_WARNING_INVENTORY="$T/inventory" ASB_FAKE_GCC_TYPE="${1:-int}" \
    sh "$ROOT/tools/asb_native_warning_budget.sh"
}
run_gate int > "$T/same.log" 2>&1 || { cat "$T/same.log" >&2; fail 'UTF-8 caller changed a reviewed warning signature'; }
grep -qx 'C' "$T/locale" || fail "compiler locale was not pinned: $(cat "$T/locale")"
grep -q 'GCC warning inventory: new=0 resolved=0 baseline_sites=1' "$T/same.log" || fail 'reviewed site did not match'
if run_gate double > "$T/new.log" 2>&1; then fail 'genuinely new warning site bypassed the inventory'; fi
grep -q 'GCC warning inventory: new=1 resolved=1 baseline_sites=1' "$T/new.log" || fail 'new-site result is not exact'
grep -q "conversion from 'double' to 'float'" "$T/new.log" || fail 'new diagnostic was not reported'
echo 'PASS native warning locale: deterministic GCC signatures; genuinely new warning sites still fail'
)


t_diag_pending_camera_readback() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/asb_diag_pending.XXXXXX")"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL diag pending/camera read-back: $*" >&2; exit 1; }
D="$ROOT/tools/asb_diag.sh"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
{
  printf '%s\n' 'NOTE() { printf "%s\n" "$*"; }' \
    'settings() { [ "$1 $2 $3" = "get global wifi_on" ] || return 2; printf "%s\n" "$ASB_TEST_WIFI_ON"; }' \
    'run_pending() { _nk="$1"; _nw="$2"; case pending in'
  sed -n '/^      pending)$/,/^        esac ;;/p' "$D"
  printf '%s\n' 'esac; }'
} > "$T/pending.sh"
. "$T/pending.sh"
ASB_TEST_WIFI_ON=0 run_pending net_qdisc_wifi fq_codel > "$T/wifi_off"
grep -Fq 'Wi-Fi is off' "$T/wifi_off" || fail 'Wi-Fi-off pending state is not explained'
grep -Fq 'pending, not a failed apply' "$T/wifi_off" || fail 'Wi-Fi-off pending state became a failure'
ASB_TEST_WIFI_ON=1 run_pending net_qdisc_wifi fq_codel > "$T/wifi_on"
grep -Fq 'waiting for a link' "$T/wifi_on" || fail 'Wi-Fi-on pending state regressed'
! grep -Fq 'Wi-Fi is off' "$T/wifi_on" || fail 'enabled Wi-Fi was reported off'
ASB_TEST_WIFI_ON=0 run_pending net_qdisc_mobile fq_codel > "$T/mobile"
grep -Fq 'waiting for a link' "$T/mobile" || fail 'mobile pending state was changed by Wi-Fi state'
! grep -Fq 'Wi-Fi is off' "$T/mobile" || fail 'mobile key inherited the Wi-Fi-off explanation'
{
  printf '%s\n' 'NOTE() { printf "%s\n" "$*"; }'
  sed -n '/^camera_bind_readback_note() {/,/^}/p' "$D"
} > "$T/camera.sh"
. "$T/camera.sh"
camera_bind_readback_note 'camera.xml state=live mounted=no' > "$T/live"
grep -Fq 'content already matches the payload' "$T/live" || fail 'live payload equivalence is not explained'
grep -Fq 'not a mismatch' "$T/live" || fail 'live mounted=no was not explicitly cleared as a mismatch'
camera_bind_readback_note 'camera.xml state=stale mounted=no' > "$T/stale"
! grep -Fq 'not a mismatch' "$T/stale" || fail 'stale payload was falsely cleared as equivalent'
echo 'PASS diag pending/camera read-back: Wi-Fi-off, mobile pending and live-without-bind semantics stay non-fatal and domain-specific'
)

t_fix321_smart_zygisk_contract() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL fix321 Smart/Zygisk: $*" >&2; exit 1; }
Z="$ROOT/runtime/asb_zygisk_link.sh"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
H="$ROOT/webroot/index.html"
# LSPosed scope is not causal evidence. One hooked cold outlier retains the normal lift;
# only the common measured-median threshold may select the long class.
grep -Fq 'A hook scope is context, not proof' "$Z" || fail 'hook evidence bound missing'
! grep -Fq 'if (k >= 1 && md >= slow) cls = "slow"' "$Z" || fail 'one hooked launch still selects the long class'
grep -Fq 'else if (k >= minn)' "$Z" || fail 'common measured threshold missing'
grep -Fq 'one hooked slow launch must keep the normal lift' "$ROOT/tests/asb_zygisk.sh" || fail 'hooked outlier regression missing'
grep -Fq 't_smart_log_capture_state_runtime' "$ROOT/tests/asb_smart.sh" || fail 'Smart digest runtime regression missing'
grep -Fq 't_webui_log_report_runtime' "$ROOT/tests/asb_ui.sh" || fail 'WebUI report runtime regression missing'
# Live state belongs only to a capture whose recorder process is still alive. A stale
# capture may expose that independent current fact, while fix339 separately makes every
# analytical verdict unknown. Saved captures use their own snapshots and explicit deltas.
grep -Fq 'if [ "$_process_alive" = 1 ] && [ -r "${ASB_GOV_STATE_FILE:-/dev/.asb/state}" ]' "$D" || fail 'saved report can read current live state'
grep -Fq 'state="adapting"' "$D" || fail 'positive accepted delta is not distinguished'
grep -Fq 'deltas",hs && hl ? (reset ? "counter_reset_or_restart"' "$D" || fail 'counter-reset bound missing'
grep -Fq 'const smartLive = d.sections.smartlive || null;' "$H" || fail 'WebUI does not consume smartlive'
grep -Fq "T('lr_sm_feedback_note'" "$H" || fail 'native ownership of log hints is not explained'
for l in ar de en es fr hy id it pt ru tr uk zh; do
  for k in lr_sm_capture lr_sm_state_adapting lr_sm_state_active lr_sm_state_manual lr_sm_state_disabled lr_sm_state_unknown lr_sm_feedback lr_sm_feedback_fmt lr_sm_feedback_unknown lr_sm_feedback_note; do
    grep -q "\"$k\"" "$ROOT/webroot/i18n/$l.json" || fail "$l lacks $k"
  done
done
grep -Fq 'Digest row `smartlive` (fix321)' "$ROOT/docs/log_schemas.md" || fail 'smartlive schema undocumented'
grep -Fq 'an enabled LSPosed scope is context only' "$ROOT/docs/log_schemas.md" || fail 'hook evidence rule undocumented'
echo 'PASS fix321 Smart/Zygisk: measured-only hooked long class, live versus stored Smart evidence, bounded deltas and 13 locales'
)


t_night_charge_sysfs_runtime() (
# fix330: exercise the real helper against a temporary power-supply directory.
# This is lifecycle/host validation, not a claim that OnePlus 15 exposes either node.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
H="$ROOT/runtime/asb_night_charge.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/asb_night_charge.XXXXXX")"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL night charge sysfs: $*" >&2; exit 1; }
state() { printf '%s\n' "$1" | sed -n 's/^state=//p' | head -1; }
setup_case() {
  rm -rf "$T/case"
  mkdir -p "$T/case/mod/config" "$T/case/psy" "$T/case/state"
  printf 'night_charge_enable=1\n' > "$T/case/mod/config/governor.conf"
  printf 'boot-a\n' > "$T/case/boot"
  printf '75\n' > "$T/case/psy/capacity"
  printf 'Charging\n' > "$T/case/psy/status"
  NOW=1320
}
run_nc() {
  MODDIR="$T/case/mod" ASB_NC_PSY="$T/case/psy" ASB_NC_STATE="$T/case/state" ASB_NC_OPLUS="$T/case/oplus" \
    ASB_NC_BOOTID="$T/case/boot" ASB_NC_NOW_MIN="$NOW" sh "$H" "${1:-apply}"
}
make_limit() {
  printf '100\n' > "$T/case/psy/charge_control_end_threshold"
}
make_switch() { printf '1\n' > "$T/case/psy/charging_enabled"; }

# The real clock parser is exercised with a stub date, independently of NOW_MIN.
setup_case; make_limit
mkdir "$T/case/bin"
printf '#!/bin/sh\nprintf "22 00\\n"\n' > "$T/case/bin/date"
chmod +x "$T/case/bin/date"
out="$(MODDIR="$T/case/mod" ASB_NC_PSY="$T/case/psy" ASB_NC_STATE="$T/case/state" \
  ASB_NC_BOOTID="$T/case/boot" PATH="$T/case/bin:$PATH" sh "$H" apply)"
[ "$(state "$out")" = holding ] || fail "22:00 real-clock arithmetic: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 80 ] || fail '22:00 did not set the limit'

# Limit interface: before the window, across midnight, and exact handback at 06:00.
setup_case; make_limit
NOW=1319; out="$(run_nc apply)"; [ "$(state "$out")" = released ] || fail "21:59: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 100 ] || fail '21:59 changed the node'
[ ! -e "$T/case/state/night_charge.ledger" ] || fail '21:59 created ownership'
NOW=1320; out="$(run_nc apply)"; [ "$(state "$out")" = holding ] || fail "22:00: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 80 ] || fail 'limit is not 80'
grep -qx 'original=100' "$T/case/state/night_charge.ledger" || fail 'original limit not saved'
NOW=0; out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "00:00: $out"
NOW=359; out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "05:59: $out"
NOW=360; out="$(run_nc tick)"; [ "$(state "$out")" = released ] || fail "06:00: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 100 ] || fail '06:00 did not restore 100'
[ ! -e "$T/case/state/night_charge.ledger" ] || fail '06:00 retained ownership'

# Custom same-day interval: minute precision, inclusive start and exclusive end.
setup_case; make_limit
printf 'night_charge_start=08:15\nnight_charge_end=17:45\n' >> "$T/case/mod/config/governor.conf"
grep -qx 'night_charge_start=08:15' "$T/case/mod/config/governor.conf" || fail 'custom start fixture not written'
grep -qx 'night_charge_end=17:45' "$T/case/mod/config/governor.conf" || fail 'custom end fixture not written'
NOW=494; out="$(run_nc apply)"; [ "$(state "$out")" = released ] || fail "08:14 custom same-day: $out"
NOW=495; out="$(run_nc apply)"; [ "$(state "$out")" = holding ] || { cat "$T/case/mod/config/governor.conf" >&2; fail "08:15 custom start: $out"; }
printf '%s\n' "$out" | grep -x 'window=08:15-17:45' >/dev/null || fail "custom status window: $out"
NOW=1064; out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "17:44 custom same-day: $out"
NOW=1065; out="$(run_nc tick)"; [ "$(state "$out")" = released ] || fail "17:45 custom end: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 100 ] || fail 'custom end did not restore the original'

# A boundary edit while holding must release immediately; malformed/equal manual values
# fail closed and still hand back the old hold instead of stranding it.
sed -i 's/^night_charge_start=.*/night_charge_start=23:17/;s/^night_charge_end=.*/night_charge_end=04:19/' "$T/case/mod/config/governor.conf"
NOW=1397; out="$(run_nc apply)"; [ "$(state "$out")" = holding ] || fail "23:17 custom overnight: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 80 ] || fail 'custom overnight did not hold'
# The config writer keeps one key per setting; emulate its atomic result, not a duplicate.
sed -i 's/^night_charge_start=.*/night_charge_start=22:00/;s/^night_charge_end=.*/night_charge_end=23:00/' "$T/case/mod/config/governor.conf"
NOW=1397; out="$(run_nc apply)"; [ "$(state "$out")" = released ] || fail "active window edit handback: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 100 ] || fail 'active window edit left the old hold'
NOW=1320; out="$(run_nc apply)"; [ "$(state "$out")" = holding ] || fail "edited overnight start: $out"
sed -i 's/^night_charge_end=.*/night_charge_end=22:00/' "$T/case/mod/config/governor.conf"
out="$(run_nc apply)"; [ "$(state "$out")" = invalid_window ] || fail "equal endpoints: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 100 ] || fail 'equal endpoints stranded a hold'
sed -i 's/^night_charge_end=.*/night_charge_end=24:00/' "$T/case/mod/config/governor.conf"
out="$(run_nc status)"; [ "$(state "$out")" = invalid_window ] || fail "invalid HH:MM status: $out"

# Already above 80: charging may stop, capacity is never artificially lowered.
setup_case; make_limit; printf '91\n' > "$T/case/psy/capacity"
out="$(run_nc apply)"; [ "$(state "$out")" = holding ] || fail "above 80: $out"
[ "$(cat "$T/case/psy/capacity")" = 91 ] || fail 'helper discharged the fixture battery'
printf 'night_charge_enable=0\n' > "$T/case/mod/config/governor.conf"
out="$(run_nc apply)"; [ "$(state "$out")" = off ] || fail "disable: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 100 ] || fail 'disable did not restore the original'

# Binary switch: wait below 80, hold at 80, and do not mistake Not charging for unplug.
setup_case; make_switch; printf '79\n' > "$T/case/psy/capacity"
out="$(run_nc apply)"; [ "$(state "$out")" = waiting ] || fail "switch below 80: $out"
[ "$(cat "$T/case/psy/charging_enabled")" = 1 ] || fail 'switch changed below 80'
printf '80\n' > "$T/case/psy/capacity"
out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "switch at 80: $out"
[ "$(cat "$T/case/psy/charging_enabled")" = 0 ] || fail 'switch did not stop charging'
printf 'Not charging\n' > "$T/case/psy/status"
out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "own Not charging released the switch: $out"
[ "$(cat "$T/case/psy/charging_enabled")" = 0 ] || fail 'Not charging caused an apply/release oscillation'
printf '79\n' > "$T/case/psy/capacity"
out="$(run_nc tick)"; [ "$(state "$out")" = waiting ] || fail "switch below target resume: $out"
[ "$(cat "$T/case/psy/charging_enabled")" = 1 ] || fail 'charging was not resumed below 80'
printf '85\n' > "$T/case/psy/capacity"
printf 'Charging\n' > "$T/case/psy/status"
out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "switch above 80: $out"
printf 'Discharging\n' > "$T/case/psy/status"
out="$(run_nc tick)"; [ "$(state "$out")" = waiting ] || fail "explicit unplug: $out"
[ "$(cat "$T/case/psy/charging_enabled")" = 1 ] || fail 'unplug did not hand the switch back'
printf 'Charging\n' > "$T/case/psy/status"; printf '82\n' > "$T/case/psy/capacity"
out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "switch hold before an unreadable charge level: $out"
printf 'garbage\n' > "$T/case/psy/capacity"
out="$(run_nc tick)"; [ "$(state "$out")" = waiting ] || fail "an unreadable charge level kept charging switched off: $out"
[ "$(cat "$T/case/psy/charging_enabled")" = 1 ] || fail 'charging stayed off with no charge level to hold it at'

# Unsupported hardware and an external owner are explicit, never false success.
setup_case
out="$(run_nc apply)"; [ "$(state "$out")" = not_exposed ] || fail "unsupported state: $out"
setup_case; make_limit; out="$(run_nc apply)"
printf '100\n' > "$T/case/psy/charge_control_end_threshold"
out="$(run_nc tick)"; [ "$(state "$out")" = external_change ] || fail "external change: $out"
grep -qx 'owned=0' "$T/case/state/night_charge.ledger" || fail 'external ownership not yielded'
printf 'night_charge_enable=0\n' > "$T/case/mod/config/governor.conf"
out="$(run_nc apply)"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 100 ] || fail 'disable overwrote the external value'

# dev49: a user's OnePlus (stock 6.12, OPlus charger) has neither standard node and showed
# "not exposed". The OPlus charge switch mmi_charging_enable (1 = charge, 0 = stop) is used
# like charging_enabled, first under oplus_chg, then under power_supply. A switch-type hold
# is not released on "Discharging" while a charger is still online (that status is what a
# stopped charger may report), but it is on a real unplug.
setup_case; mkdir -p "$T/case/oplus"; printf '1\n' > "$T/case/oplus/mmi_charging_enable"; printf '1\n' > "$T/case/psy/mmi_charging_enable"
printf '80\n' > "$T/case/psy/capacity"
out="$(run_nc apply)"; [ "$(state "$out")" = holding ] || fail "oplus mmi hold: $out"
printf '%s\n' "$out" | grep -x 'interface=mmi' >/dev/null || fail "oplus mmi not chosen first: $out"
[ "$(cat "$T/case/oplus/mmi_charging_enable")" = 0 ] && [ "$(cat "$T/case/psy/mmi_charging_enable")" = 1 ] || fail 'wrong mmi node written'
grep -qx 'kind=mmi' "$T/case/state/night_charge.ledger" || fail 'mmi ownership not recorded'
printf '%s\n' "$(run_nc status)" | grep -x 'interface=mmi' >/dev/null || fail 'status lost the mmi interface'
mkdir -p "$T/case/usb"; printf '1\n' > "$T/case/usb/online"; printf 'Discharging\n' > "$T/case/psy/status"
out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "a stopped charger reporting Discharging released the hold: $out"
printf '0\n' > "$T/case/usb/online"
out="$(run_nc tick)"; [ "$(state "$out")" = waiting ] || fail "real unplug did not release mmi: $out"
[ "$(cat "$T/case/oplus/mmi_charging_enable")" = 1 ] || fail 'unplug did not hand mmi back'
printf 'Charging\n' > "$T/case/psy/status"; printf '1\n' > "$T/case/usb/online"
out="$(run_nc tick)"; [ "$(state "$out")" = holding ] || fail "mmi re-hold: $out"
out="$(run_nc restore)"; [ "$(state "$out")" = off ] && [ "$(cat "$T/case/oplus/mmi_charging_enable")" = 1 ] || fail "restore did not hand mmi back: $out"
setup_case; printf '1\n' > "$T/case/psy/mmi_charging_enable"; printf '81\n' > "$T/case/psy/capacity"
out="$(run_nc apply)"; printf '%s\n' "$out" | grep -x 'interface=mmi_psy' >/dev/null && [ "$(cat "$T/case/psy/mmi_charging_enable")" = 0 ] || fail "power_supply mmi: $out"
printf 'night_charge_enable=0\n' > "$T/case/mod/config/governor.conf"
out="$(run_nc apply)"; [ "$(state "$out")" = off ] && [ "$(cat "$T/case/psy/mmi_charging_enable")" = 1 ] || fail "disable did not restore mmi_psy: $out"
setup_case; make_switch; mkdir -p "$T/case/oplus"; printf '1\n' > "$T/case/oplus/mmi_charging_enable"; printf '80\n' > "$T/case/psy/capacity"
out="$(run_nc apply)"; printf '%s\n' "$out" | grep -x 'interface=switch' >/dev/null || fail "standard switch must win over mmi: $out"
setup_case; mkdir -p "$T/case/oplus"; printf 'x\n' > "$T/case/oplus/mmi_charging_enable"
out="$(run_nc apply)"; [ "$(state "$out")" = not_exposed ] || fail "a non-binary mmi node was used: $out"
grep -q '/sys/class/oplus_chg/battery/mmi_charging_enable' "$ROOT/tools/asb_diag.sh" || fail 'diag shows no evidence for the OPlus switch'

# Uninstall calls the same restore command and hands back an ASB-owned value.
setup_case; make_limit; out="$(run_nc apply)"
out="$(run_nc restore)"; [ "$(state "$out")" = off ] || fail "restore command: $out"
[ "$(cat "$T/case/psy/charge_control_end_threshold")" = 100 ] || fail 'restore command left 80'
grep -Fq 'asb_night_charge.sh restore' "$ROOT/uninstall.sh" || fail 'uninstall does not invoke restore'

echo 'PASS night charge sysfs: default/custom same-day/overnight windows, exact handback, invalid fail-safe, limit/switch/OPlus mmi, plug-aware unplug and uninstall'
)

t_night_charge_learn_runtime() (
# Runtime (V66, Smart V7 idea 9): the night charge limit learns when the phone comes off the
# charger and lets it finish charging 90 minutes before that, instead of at a fixed hour. Unplug
# times come from the charger's own online flag (a held limit reads "Not charging" while still
# plugged), between 03:00 and 12:00, kept for 28 days, weekdays and weekends apart. The REAL
# helper runs against a temporary power-supply tree.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
H="$ROOT/runtime/asb_night_charge.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/asb_nc_learn.XXXXXX")"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL night charge learn: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/psy/battery" "$T/psy/usb" "$T/state"
printf 'night_charge_enable=1\n' > "$T/mod/config/governor.conf"
printf 'boot-a\n' > "$T/boot"; printf '80\n' > "$T/psy/battery/capacity"; printf 'Not charging\n' > "$T/psy/battery/status"
printf '100\n' > "$T/psy/battery/charge_control_end_threshold"
run() { MODDIR="$T/mod" ASB_NC_PSY="$T/psy/battery" ASB_NC_STATE="$T/state" ASB_NC_BOOTID="$T/boot" ASB_NC_NOW_MIN="$NOW" ASB_NC_NOW_WK="$WK" sh "$H" "$@"; }
kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1; }
NOW=420; WK=2
out="$(run status)"; [ "$(kv "$out" learn)" = 0 ] && [ "$(kv "$out" learned_end)" = none ] || fail "default status: $out"
[ "$(run learn on)" = result=on ] || fail "learn on"
for d in 1 2 3 4; do
  echo 1 > "$T/psy/usb/online"; NOW=$((420 + d)); run tick >/dev/null
  echo 0 > "$T/psy/usb/online"; NOW=$((450 + d)); run tick >/dev/null
done
[ "$(wc -l < "$T/state/night_charge.unplug" | tr -d ' ')" = 4 ] || fail "unplugs not recorded: $(cat "$T/state/night_charge.unplug")"
echo 1 > "$T/psy/usb/online"; NOW=840; run tick >/dev/null; echo 0 > "$T/psy/usb/online"; run tick >/dev/null
[ "$(wc -l < "$T/state/night_charge.unplug" | tr -d ' ')" = 4 ] || fail "an afternoon unplug was learned"
touch -d '2001-01-01 00:00:00' "$T/state/night_charge.plug"; NOW=845; run tick >/dev/null
[ "$(stat -c %Y "$T/state/night_charge.plug")" = "$(date -d '2001-01-01 00:00:00' +%s)" ] || fail "the plug state was rewritten on a tick with no change"
echo 1 > "$T/psy/usb/online"; echo 'Charging' > "$T/psy/battery/status"; NOW=1380; run tick >/dev/null
[ "$(cat "$T/psy/battery/charge_control_end_threshold")" = 80 ] || fail "the limit did not hold at 23:00"
NOW=200; out="$(run status)"; [ "$(kv "$out" learned_end)" = 06:02 ] && [ "$(kv "$out" window)" = 22:00-06:02 ] || fail "learned end (median 07:32 - 90 min): $out"
NOW=361; run tick >/dev/null; [ "$(cat "$T/psy/battery/charge_control_end_threshold")" = 80 ] || fail "released before the learned end"
NOW=362; run tick >/dev/null; [ "$(cat "$T/psy/battery/charge_control_end_threshold")" = 100 ] || fail "not released at the learned end to finish charging"
WK=7; NOW=200; out="$(run status)"; [ "$(kv "$out" learned_end)" = none ] && [ "$(kv "$out" window)" = 22:00-06:00 ] || fail "weekend used weekday unplugs: $out"
WK=2; [ "$(run learn off)" = result=off ] || fail "learn off"
NOW=200; out="$(run status)"; [ "$(kv "$out" window)" = 22:00-06:00 ] || fail "learn off kept the learned end: $out"
echo "PASS night charge learn: unplug times from the charger flag, weekdays apart, finish 90 min before the usual unplug, fixed window back when off"
)

t_night_charge_failure_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
H="$ROOT/runtime/asb_night_charge.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/asb_night_charge_fail.XXXXXX")"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL night charge failure: $*" >&2; exit 1; }
state() { printf '%s\n' "$1" | sed -n 's/^state=//p' | head -1; }
mkdir -p "$T/mod/config" "$T/psy" "$T/state"
printf 'night_charge_enable=1\n' > "$T/mod/config/governor.conf"
printf 'boot-a\n' > "$T/boot"
printf '75\nCharging\n' > "$T/psy/capacity"
printf 'Charging\n' > "$T/psy/status"
printf '100\n' > "$T/psy/charge_control_end_threshold"
run_nc() {
  MODDIR="$T/mod" ASB_NC_PSY="$T/psy" ASB_NC_STATE="$T/state" ASB_NC_BOOTID="$T/boot" \
    ASB_NC_NOW_MIN=1320 sh "$H" "${1:-apply}"
}
# A ledger path occupied by a directory must fail closed and roll the sysfs write back.
mkdir "$T/state/night_charge.ledger"
out="$(run_nc apply)"; [ "$(state "$out")" = write_failed ] || fail "ledger failure: $out"
[ "$(cat "$T/psy/charge_control_end_threshold")" = 100 ] || fail 'ledger failure did not roll back sysfs'
rmdir "$T/state/night_charge.ledger"

# A read-back mismatch follows the same rollback path. Extract the production functions,
# then replace only the read seam: the write and rollback themselves remain real.
sed '/^case "${1:-apply}" in$/,$d' "$H" > "$T/functions.sh"
cat > "$T/readback.sh" <<'EOF_READBACK'
. "$1"
STATE="$2/state"; LEDGER="$STATE/night_charge.ledger"; STATUS="$STATE/night_charge.status"
NC_KIND=limit; NC_NODE="$2/psy/charge_control_end_threshold"; NC_ENABLED=1; NC_CAPACITY=75; NC_CHARGING=1; NC_BOOT=boot-a
_nc_read() { printf '100\n'; }
_nc_apply_new limit "$NC_NODE" 80
EOF_READBACK
out="$(sh "$T/readback.sh" "$T/functions.sh" "$T")"
[ "$(state "$out")" = write_failed ] || fail "read-back mismatch: $out"
[ "$(cat "$T/psy/charge_control_end_threshold")" = 100 ] || fail 'read-back mismatch was not rolled back'
[ ! -e "$T/state/night_charge.ledger" ] || fail 'failed read-back created ownership'

# Restore failure remains visible in the read-only status command even after disabling.
rm -f "$T/state/night_charge.ledger" "$T/state/night_charge.status"
out="$(run_nc apply)"; [ "$(state "$out")" = holding ] || fail "setup for restore failure: $out"
printf 'night_charge_enable=0\n' > "$T/mod/config/governor.conf"
chmod 0444 "$T/psy/charge_control_end_threshold"
out="$(run_nc apply)"; [ "$(state "$out")" = restore_failed ] || fail "restore failure: $out"
out="$(run_nc status)"; [ "$(state "$out")" = restore_failed ] || fail "status hid restore failure: $out"
printf 'night_charge_enable=1\nnight_charge_start=22:00\nnight_charge_end=22:00\n' > "$T/mod/config/governor.conf"
out="$(run_nc status)"; [ "$(state "$out")" = restore_failed ] || fail "invalid window hid restore failure: $out"
[ "$(cat "$T/psy/charge_control_end_threshold")" = 80 ] || fail 'restore failure fixture changed unexpectedly'
chmod 0644 "$T/psy/charge_control_end_threshold"

# Ownership never crosses a boot ID; a stale ledger is discarded instead of replayed.
printf 'night_charge_enable=1\n' > "$T/mod/config/governor.conf"
out="$(run_nc apply)"; [ "$(state "$out")" = holding ] || fail "reboot setup: $out"
printf 'boot-b\n' > "$T/boot"
printf 'night_charge_enable=0\n' > "$T/mod/config/governor.conf"
out="$(run_nc apply)"; [ "$(state "$out")" = off ] || fail "stale boot handback: $out"
[ ! -e "$T/state/night_charge.ledger" ] || fail 'stale boot ledger survived'

# Shell ownership stays outside the native governor key set and no second worker is added.
! grep -Eq "night_charge_enable.*GOV_KEYS|GOV_KEYS.*night_charge_enable" "$ROOT/src/asb_governor.c" || fail 'native governor owns the shell key'
[ "$(grep -Fc 'sh "$MODDIR/runtime/asb_night_charge.sh' "$ROOT/service.sh")" -eq 2 ] || fail 'expected boot apply and existing-loop tick only'
grep -Fq "night_charge_enable|advanced|webui_sensitive|shell" "$ROOT/config/key_ownership.tsv" || fail 'key ownership missing'
echo 'PASS night charge failures: ledger/read-back rollback, visible restore failure, boot-scoped ownership and scheduler contract'
)



t_night_charge_config_writer() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/asb_night_charge_config.XXXXXX")"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL night charge config: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
cp "$ROOT/config/governor.conf" "$T/mod/config/governor.conf"
cp "$ROOT/config/governor.conf.shipped" "$T/mod/config/governor.conf.shipped"
grep -qx 'night_charge_enable=0' "$T/mod/config/governor.conf" || fail 'active default is not off'
grep -qx 'night_charge_enable=0' "$T/mod/config/governor.conf.shipped" || fail 'shipped default is not off'
run_writer() { MODDIR="$T/mod" ASB_CONFIG_STATE="$T/state" sh "$ROOT/runtime/asb_config_safe.sh" "$@"; }
run_writer set night_charge_enable 1 "$T/state/governor.conf.snapshot" >/dev/null || fail 'valid enable rejected'
grep -qx 'night_charge_enable=1' "$T/mod/config/governor.conf" || fail 'active config not written'
grep -qx 'night_charge_enable=1' "$T/state/governor.conf.snapshot" || fail 'snapshot not written atomically'
before="$(sha256sum "$T/mod/config/governor.conf" | cut -d' ' -f1)"
if run_writer set night_charge_enable 2 "$T/state/governor.conf.snapshot" >/dev/null 2>&1; then fail 'invalid value accepted'; fi
after="$(sha256sum "$T/mod/config/governor.conf" | cut -d' ' -f1)"
[ "$before" = "$after" ] || fail 'invalid write changed active config'
grep -qx 'night_charge_enable=1' "$T/state/governor.conf.snapshot" || fail 'invalid write changed snapshot'
run_writer set night_charge_enable 0 "$T/state/governor.conf.snapshot" >/dev/null || fail 'disable rejected'
run_writer set night_charge_start 08:15 "$T/state/governor.conf.snapshot" >/dev/null || fail 'valid custom start rejected'
run_writer set night_charge_end 17:45 "$T/state/governor.conf.snapshot" >/dev/null || fail 'valid custom end rejected'
grep -qx 'night_charge_start=08:15' "$T/state/governor.conf.snapshot" || fail 'custom start missing from snapshot'
grep -qx 'night_charge_end=17:45' "$T/state/governor.conf.snapshot" || fail 'custom end missing from snapshot'
for pair in 'night_charge_start 24:00' 'night_charge_start 8:15' 'night_charge_end 12:60' 'night_charge_end 08:15'; do
  before="$(sha256sum "$T/mod/config/governor.conf" | cut -d' ' -f1)"
  if run_writer set $pair "$T/state/governor.conf.snapshot" >/dev/null 2>&1; then fail "invalid interval accepted: $pair"; fi
  after="$(sha256sum "$T/mod/config/governor.conf" | cut -d' ' -f1)"
  [ "$before" = "$after" ] || fail "invalid interval changed config: $pair"
done
# A pre-fix330/332 config has none of these keys: validation remains optional during
# migration, and the normal writer can add them without weakening its closed schema.
sed -i '/^night_charge_enable=/d;/^night_charge_start=/d;/^night_charge_end=/d;/^# Optional 22:00-06:00 charge ceiling/d;/^# Optional charge ceiling in a custom HH:MM interval/d;/^# Start is inclusive, end exclusive/d' "$T/mod/config/governor.conf"
run_writer set night_charge_enable 1 "$T/state/governor.conf.snapshot" >/dev/null || fail 'legacy config migration rejected'
[ "$(grep -c '^night_charge_enable=' "$T/mod/config/governor.conf")" -eq 1 ] || fail 'migration did not add one key'
[ "$(grep -c 'night_charge_enable' "$ROOT/common/install.sh")" -ge 4 ] || fail 'upgrade/snapshot preservation lists incomplete'
echo 'PASS night charge config: default off, atomic writer/snapshot, invalid rollback and legacy migration'
)

t_installer_presentation_fix331() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
I="$ROOT/common/install.sh"
fail() { echo "FAIL installer presentation: $*" >&2; exit 1; }
[ -f "$I" ] || fail "common/install.sh missing"
bash -n "$I" || fail "installer syntax"
# The rejected duplicate category checklist is gone; the detailed topic sections remain.
grep -q 'ASB_SEC_CATEGORIES\|ASB_CAT_' "$I" && fail 'rejected category checklist remains'
grep -q 'for _c in CPU VM KERNEL DISPLAY FPS AUDIO MEDIA CAMERA' "$I" && fail 'category loop remains'
# V66: one-line sections were folded into their neighbours (Bluetooth and media under audio,
# location and Wi-Fi under performance, config and governor under device, display, vibration,
# battery and memory under system). The headings that remain, and every detail line, stay.
for key in ASB_SEC_AUDIO asb_sec_flush ASB_SEC_CAMERA ASB_SEC_PERF ASB_SEC_DEVICE ASB_SEC_SYSTEM \
           ASB_SEC_MEMORY ASB_SEC_HAPTICS ASB_L_BAT_AUTO ASB_L_BAT_CHARGE ASB_L_BAT_COOL ASB_L_BAT_NIGHT \
           asb_patch_location_inplace asb_patch_wifi_inplace asb_apply_bt_absvol ASB_D_GOV ASB_D_BLUR; do
  grep -q "$key" "$I" || fail "detailed section lost: $key"
done
_heads="$(grep -cE '^[[:space:]]*ui_print "  [^ a-zA-Z$+(.*!•✓↳─-][^ ]*  \$\{ASB_SEC_' "$I")"
[ "$_heads" -le 7 ] || fail "installer has $_heads emoji section headings again (merged to 7 or fewer)"
for token in 'ASB_SEC_ZYGISK' 'zygisk/arm64-v8a.so' 'zygisk/armeabi-v7a.so' \
             'ASB_L_ZY_BOTH' 'ASB_L_ZY_ARM64' 'ASB_L_ZY_ARM32' 'ASB_L_ZY_NONE' 'ASB_L_ZY_CHECK' 'ASB_L_ZY_ARM64_NO32'; do
  grep -q "$token" "$I" || fail "Zygisk package state missing: $token"
done
grep -q 'runtime activation: check WebUI after reboot' "$I" || fail 'runtime verification is not deferred to WebUI'
python3 - "$ROOT/common" <<'PY'
from pathlib import Path
import re, sys
root=Path(sys.argv[1]); files=sorted(root.glob('*text.sh'))
assert len(files)==13, len(files)
menu=(('AUDIO',1),('BT',2),('CAMERA',3),('CPU',4),('VM',5),('NET',6),('WIFI',7),('GPS',8),
      ('KERNEL',9),('LOG',10),('RADIO_IMS',11),('DISPLAY',12),('FPS',13),('SECURITY',14),('BG_TRIM',15))
zykeys=('ASB_SEC_ZYGISK','ASB_L_ZY_BOTH','ASB_L_ZY_ARM64','ASB_L_ZY_ARM32','ASB_L_ZY_NONE','ASB_L_ZY_CHECK',
        'ASB_L_ZY_ARM64_NO32','ASB_L_ABI32_SKIPPED','ASB_L_ABI32_NONE')
for p in files:
    s=p.read_text(encoding='utf-8')
    assert len(re.findall(r'^ASB_MENU_[A-Z_]+=',s,re.M))==15, p.name+' menu count'
    for key,i in menu:
        assert re.search(r'^ASB_MENU_'+key+r'=" *'+str(i)+r'\)',s,re.M), (p.name,key,'stable numeric id')
    assert 'ASB_SEC_CATEGORIES' not in s and not re.search(r'^ASB_CAT_',s,re.M), p.name+' stale checklist labels'
    for key in zykeys:
        m=re.search(r'^'+key+r'="([^"]+)"$',s,re.M)
        assert m and m.group(1).strip(), (p.name,key)
    assert 'ASB_L_BAT_NIGHT=' in s, p.name+' night note'
print('13 locales: stable menu IDs, detailed sections, Zygisk summary and 32-bit keys')
PY
for f in "$ROOT"/common/*text.sh; do bash -n "$f" || fail "locale syntax: ${f##*/}"; done
# Execute the real summary against all four actual ABI payload states.
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
sed -n '/^asb_sec_title() {/,/^}/p;/^asb_sec_capture() {/,/^}/p;/^asb_sec_line() {/,/^}/p;/^asb_sec_flush() {/,/^}/p;/^asb_category_map() {/,/^}/p;/^asb_end_banner() {/,/^}/p' "$I" > "$T/summary.sh"
[ -s "$T/summary.sh" ] || fail 'summary extraction'
. "$ROOT/common/englishtext.sh"
. "$T/summary.sh"
ui_print() { asb_sec_capture "$1" || printf '%s\n' "$1"; }
ASB_SEC_BUF="$T/secbuf"; ASB_SEC_ROUTE=""; ASB_SEC_ORDER="system kernel zygisk battery net audio camera feel iface"
SEPARATOR='---'; INFO=''; NVBASE="$T"; MODID=AutoSystemBoost; ASB_NOTES=''; ASB_NOTES_N=0
for state in both arm64 arm64no32 arm32 none; do
  MODPATH="$T/$state"; mkdir -p "$MODPATH/zygisk" "$MODPATH/config"
  : > "$MODPATH/config/governor.conf"; printf 'version=V65\n' > "$MODPATH/module.prop"
  case "$state" in
    both) printf x > "$MODPATH/zygisk/arm64-v8a.so"; printf x > "$MODPATH/zygisk/armeabi-v7a.so" ;;
    arm64) printf x > "$MODPATH/zygisk/arm64-v8a.so" ;;
    arm64no32) printf x > "$MODPATH/zygisk/arm64-v8a.so"; printf 'reason=no_32bit_abi\n' > "$MODPATH/abi32_not_installed" ;;
    arm32) printf x > "$MODPATH/zygisk/armeabi-v7a.so" ;;
  esac
  out="$(asb_end_banner)"
  printf '%s\n' "$out" | grep 'ZYGISK OBSERVER' >/dev/null || fail "$state: section absent"
  printf '%s\n' "$out" | grep 'runtime activation: check WebUI after reboot' >/dev/null || fail "$state: runtime boundary absent"
  case "$state" in
    both) printf '%s\n' "$out" | grep 'arm64 + arm32 libraries staged' >/dev/null || fail "$state: wrong payload" ;;
    arm64) printf '%s\n' "$out" | grep 'arm64 library staged; arm32 not present' >/dev/null || fail "$state: wrong payload" ;;
    arm64no32) printf '%s\n' "$out" | grep 'arm64 library staged; arm32 not installed: this phone has no 32-bit ABI' >/dev/null || fail "$state: wrong payload" ;;
    arm32) printf '%s\n' "$out" | grep 'arm32 library staged; arm64 not present' >/dev/null || fail "$state: wrong payload" ;;
    none) printf '%s\n' "$out" | grep 'native libraries not present in this package' >/dev/null || fail "$state: false payload success" ;;
  esac
  printf '%s\n' "$out" | grep 'PREPARED COMPONENTS' >/dev/null && fail "$state: rejected list printed"
done
echo 'PASS installer presentation fix331: detailed sections kept, no duplicate checklist, five honest Zygisk ABI states (incl. no 32-bit ABI) and 13 locales'
)

t_installer_section_order_runtime() (
# test53 (owner): "АУДИО · МЕДИА, then PERFORMANCE, then CAMERA, then SYSTEM - all mixed up".
# The install log prints its detail lines under the WebUI categories, from system down to
# interface (test54),
# whatever order the work ran in. Runs the real helpers and ui_print from common/install.sh.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
I="$ROOT/common/install.sh"
fail() { echo "FAIL installer section order: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
# test54 (owner): from the foundation up, not the WebUI order.
_want="system kernel zygisk battery net audio camera feel iface"
_ord="$(sed -n 's/^ASB_SEC_ORDER="\([a-z ]*\)"$/\1/p' "$I")"
[ "$_ord" = "$_want" ] || fail "section order '$_ord', want '$_want'"
{
  sed -n '/^asb_cs_of() {/,/^}/p;/^asb_uptime_cs() {/,/^}/p;/^asb_detail() {/,/^}/p' "$I"
  # Whole functions: ui_print has a line that starts with "}" inside a quoted string.
  awk '/^(asb_sec_title|asb_sec_capture|asb_sec_route|asb_sec_line|asb_sec_flush|ui_print)\(\) \{/ { f = 1 } f { print } f && /^}$/ { f = 0 }' "$I"
} > "$T/h.sh"
for sh in bash dash busybox; do
  command -v "$sh" >/dev/null 2>&1 || continue
  case "$sh" in busybox) run="busybox sh" ;; *) run="$sh" ;; esac
  out="$($run -c '
    . "$1/common/russiantext.sh"
    ASB_INSTALL_DETAILS="$2/details.log"; ASB_INSTALL_T0=""; ASB_NOTES=""; ASB_NOTES_N=0
    ASB_SEC_BUF="$2/buf"; ASB_SEC_ROUTE=""; ASB_SEC_ORDER="$3"
    . "$2/h.sh"
    ui_print "  🔍  DEVICE-HEAD"
    ui_print "      + device line"
    asb_sec_route audio;  ui_print " "; ui_print "      + audio one"; ui_print "        audio sub"
    asb_sec_route camera; ui_print "      + bitrate"
    asb_sec_route kernel; ui_print "      + perf"
    asb_sec_route net;    ui_print "      + gps"
    asb_sec_route "";     ui_print "[*] margin note"
    asb_sec_route system; ui_print "      + telemetry"
    asb_sec_line kernel "      + bounds"
    asb_sec_line iface  "      + blur"
    asb_sec_line audio  "      ! limiter warning"
    ui_print "ABORT-LIKE"
    asb_sec_line feel "      + vibration"
    asb_sec_line battery "      + charge"
    ASB_SEC_ROUTE=zygisk; ui_print "      ✓  zygisk"
    asb_sec_flush
    ui_print "      + after flush"
    printf "NOTES=%s\n" "$ASB_NOTES_N"
  ' x "$ROOT" "$T" "$_ord")"
  printf '%s\n' "$out" > "$T/out.$sh"
  # margin lines print at once, in place; details wait for their category
  exp="  🔍  DEVICE-HEAD
      + device line
[*] margin note
ABORT-LIKE
 
  ⚙️  СИСТЕМА
      + telemetry
 
  ⚡  ЯДРО · ПРОИЗВОДИТЕЛЬНОСТЬ
      + perf
      + bounds
 
  🧩  ZYGISK OBSERVER
      ✓  zygisk
 
  🔋  БАТАРЕЯ
      + charge
 
  🌐  СЕТЬ
      + gps
 
  🎵  АУДИО
      + audio one
        audio sub
      ! limiter warning
 
  📷  КАМЕРА
      + bitrate
 
  📱  ЭКРАН И ОТКЛИК
      + vibration
 
  🎨  ИНТЕРФЕЙС
      + blur
      + after flush
NOTES=1"
  [ "$out" = "$exp" ] || { diff <(printf '%s\n' "$exp") "$T/out.$sh" >&2 || true; fail "$sh: wrong layout"; }
  ls "$T"/buf.* >/dev/null 2>&1 && fail "$sh: buffers left behind"
  rm -f "$T/details.log"
done
# An empty category prints no heading at all.
printf '%s\n' "$out" | grep -c '^  [^ ][^ ]*  ' | grep -qx 10 || fail 'heading count'
# Static: every former fixed heading in the tuning path is a category route now, and the
# categories the WebUI shows are the only ones.
grep -q 'ui_print "  🎵  ${ASB_SEC_AUDIO' "$I" && fail 'fixed AUDIO heading is back'
grep -q 'ui_print "  ⚡  ${ASB_SEC_PERF' "$I" && fail 'fixed PERFORMANCE heading is back'
grep -q 'ui_print "  📷  ${ASB_SEC_CAMERA' "$I" && fail 'fixed CAMERA heading is back'
grep -q 'ui_print "  ⚙️  ${ASB_SEC_SYSTEM' "$I" && fail 'fixed SYSTEM heading is back'
awk '/asb_sec_route camera/ && !m { c = NR } /asb_patch_media_profiles_inplace$/ && c && !m { m = NR } END { exit !(m && c < m) }' "$I" || fail 'media_profiles is not under CAMERA'
awk '/asb_sec_route net/ { n = NR } /asb_patch_location_inplace +"\$2"/ && n { ok = 1 } END { exit !ok }' "$I" || fail 'GPS is not under NETWORK'
grep -q 'asb_sec_line iface "      + ${ASB_D_BLUR' "$I" || fail 'blur is not under INTERFACE'
grep -q 'asb_sec_line kernel "      + ${ASB_D_BOUNDS' "$I" || fail 'bounds are not under KERNEL'
grep -q 'asb_sec_line battery "      + ${ASB_L_BAT_CHARGE' "$I" || fail 'battery lines are not under BATTERY'
awk '/^asb_end_banner[(][)]/ { b = 1 } b && /^  asb_sec_flush$/ && !f { f = NR } b && /^  asb_category_map$/ && !m { m = NR } END { exit !(f && m && f < m) }' "$I" || fail 'flush must come before the WebUI map'
# The stock-file analysis is one line; its raw rows go to the details log.
grep -q 'asb_detail "probe: ' "$I" || fail 'probe rows not kept in the details log'
grep -q 'ui_print "        $_line"' "$I" && fail 'raw probe rows are printed again'
python3 - "$ROOT/common" <<'PY'
import pathlib, re, sys
for p in sorted(pathlib.Path(sys.argv[1]).glob('*text.sh')):
    s = p.read_text(encoding='utf-8')
    for k in ('IFACE', 'FEEL', 'NET', 'BATTERY', 'KERNEL', 'CAMERA', 'AUDIO', 'SYSTEM', 'PERF', 'ZYGISK'):
        m = re.search(r'^ASB_SEC_' + k + r'="([^"]+)"$', s, re.M)
        assert m and m.group(1).strip(), (p.name, k)
PY
echo 'PASS installer section order: detail lines grouped under the WebUI categories, system first down to interface (bash/dash/busybox), margin lines immediate, empty categories silent, probe on one line, 13 locales'
)

t_action_section_order_runtime() (
# test53 (owner): the Action report printed AUDIO, CAMERA, MEMORY, NETWORK, Wi-Fi, GPS,
# INTERFACE, SLEEP, Zygisk, SYSTEM - not the order of the WebUI. The sections still run in
# the order their data needs; each writes into its own buffer and the buffers are printed in
# WebUI order. Without a writable temp directory they print at once, in run order.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/action.sh"
fail() { echo "FAIL action section order: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
# Every section heading sits in exactly the buffer named for it.
awk '
  /^\{$/ { if (open) bad = bad " nested@" NR; open = NR; n = 0; delete h; next }
  /^\} >>"\$\(_ao_to [a-z]+\)"$/ {
    name = $0; sub(/^\} >>"\$\(_ao_to /, "", name); sub(/\)"$/, "", name)
    for (k in h) if (h[k] != name) bad = bad " " k "->" name "(want " h[k] ")"
    seen[name]++; open = 0; next
  }
  open && /^ *echo "  🎵  \$\{H_AUDIO\}"/   { h["audio"] = "audio" }
  open && /^ *echo "  📷  \$\{H_CAMERA\}"/  { h["camera"] = "camera" }
  open && /^ *echo "  💾  \$\{H_MEMORY\}"/  { h["memory"] = "memory" }
  open && /^ *echo "  🌐  \$\{H_NETWORK\}"/ { h["net"] = "net" }
  open && /echo "  📶  \$\{H_WIFI\}"/       { h["wifi"] = "net" }
  open && /echo "  🛰  \$\{H_GPS\}"/        { h["gps"] = "net" }
  open && /^echo "  🖥  \$\{H_IFACE\}"/     { h["iface"] = "iface" }
  open && /^echo "  🌙  \$\{H_SLEEP\}"/     { h["sleep"] = "sleep" }
  open && /T_ZY_HEAD.*_zy_label/            { h["zygisk"] = "zygisk" }
  open && /^echo "  ⚙️  \$\{H_SYSTEM\}"/    { h["system"] = "system" }
  open && /echo "  🔋  \$\{H_BATT\}"/       { h["batt"] = "batt" }
  open && /^_f "  🧬  \$T_ST_HEAD"/        { h["stack"] = "stack" }
  END {
    split("audio camera memory net iface sleep zygisk system batt stack", want, " ")
    for (i = 1; i <= 10; i++) if (seen[want[i]] != 1) bad = bad " buffer:" want[i] "=" seen[want[i]] + 0
    if (open) bad = bad " unclosed@" open
    if (bad != "") { print bad; exit 1 }
  }' "$A" > "$T/awk.out" || fail "headings/buffers: $(cat "$T/awk.out")"
_order="$(sed -n 's/^  for _aos in \([a-z ]*\); do$/\1/p' "$A")"
[ "$_order" = "stack iface net camera audio sleep batt memory zygisk system" ] || fail "print order: $_order"
# The headline order follows the WebUI categories the matrix at the end of the report uses.
grep -q '^for _lcc in iface feel net camera audio battery kernel zygisk ui; do' "$A" || fail 'matrix order changed; recheck the section order against it'
# Mechanics, with the real setup and print lines and stand-in sections, in the target shells.
{
  grep -E '^_ao="\$\(mktemp -d |^_ao_to\(\) \{|^\[ -z "\$_ao" \] \|\| trap ' "$A"
  for sec in audio camera memory net iface sleep zygisk system batt stack; do
    printf '{\nX=%s; echo "== %s"\n} >>"$(_ao_to %s)"\n' "$sec" "$sec" "$sec"
  done
  sed -n '/^if \[ -n "\$_ao" \]; then$/,/^fi$/p' "$A"
  echo 'echo "last=$X"'
} > "$T/m.sh"
for sh in bash dash "busybox sh"; do
  command -v ${sh%% *} >/dev/null 2>&1 || continue
  mkdir -p "$T/tmp"
  out="$(TMPDIR="$T/tmp" $sh "$T/m.sh")"
  exp="== stack
== iface
== net
== camera
== audio
== sleep
== batt
== memory
== zygisk
== system
last=stack"
  [ "$out" = "$exp" ] || fail "$sh buffered: $(printf '%s' "$out" | tr '\n' ' ')"
  [ -z "$(ls -A "$T/tmp")" ] || fail "$sh: temp buffers left behind"
  out="$(TMPDIR="$T/none/missing" $sh "$T/m.sh")"
  exp="== audio
== camera
== memory
== net
== iface
== sleep
== zygisk
== system
== batt
== stack
last=stack"
  [ "$out" = "$exp" ] || fail "$sh fallback: $(printf '%s' "$out" | tr '\n' ' ')"
done
# Stack block, cut out of action.sh and run against a fake /data/adb, caps file and battery.
mkdir -p "$T/adb/ksu" "$T/adb/modules/zygisksu" "$T/ps" "$T/mod/config"
# test64 (owner log): the real card name is Unicode bold and used to print as "Zygisk: -".
printf 'id=zygisksu\nname=-𝗞𝗿𝗶𝗭𝘆𝗴𝗶𝘀𝗸\nversion=v3.1-kri\n' > "$T/adb/modules/zygisksu/module.prop"
mkdir -p "$T/mod/runtime"; cp "$ROOT/runtime/asb_zygisk_providers.sh" "$T/mod/runtime/"
printf 'contract=1\ntokens=BORE EXEC_GATE ENERGY SUSFS_SKIP NIGHT CAPS2 EXTRA\n' > "$T/caps"
printf '4200000\n' > "$T/ps/charge_full"; printf '5000000\n' > "$T/ps/charge_full_design"; printf '212\n' > "$T/ps/cycle_count"
printf 'a=1\nb=2\nc=x\nc=y\n' > "$T/mod/config/governor.conf.shipped"
printf 'a=1\n b=3\nc=x\ntouch_report_rate=save\ndoze_level=extreme\nnew_key=1\n' > "$T/mod/config/governor.conf"
{
  grep -E '^_(s|f)\(\) \{' "$A"
  sed -n '/^_join() {$/,/^}$/p; /^_cfg() {$/,/^}$/p' "$A"
  sed -n '/^T_ST_[A-Z_]*=/p' "$A"
  sed -n '/^# Owner 12.12: the screen told what each section does/,/^} >>"\$(_ao_to stack)"$/p' "$A" | sed '$d'
} > "$T/st.sh"
grep -q 'T_ST_BATT' "$T/st.sh" || fail 'stack block not found'
for sh in bash dash "busybox sh"; do
  command -v ${sh%% *} >/dev/null 2>&1 || continue
  out="$(MODDIR="$T/mod" ASB_ST_ADB="$T/adb" ASB_ST_CAPS="$T/caps" ASB_ST_PS="$T/ps" $sh "$T/st.sh" 2>&1)"
  for want in 'ASB STACK & MODS' 'KRILIKD, 7 components: BORE EXEC_GATE ENERGY SUSFS_SKIP NIGHT CAPS2 …' \
              'root: KernelSU' 'Zygisk: KriZygisk v3.1-kri' 'your changes: 1 of 3 settings' \
              'experiments on: touch rate save' 'deep sleep extreme' 'battery: 84% of design capacity (charge controller estimate) · 212 cycles'; do
    printf '%s\n' "$out" | grep -qF -- "$want" || fail "$sh stack: no '$want' in: $out"
  done
  printf '%s\n' "$out" | grep -q 'not found\|syntax' && fail "$sh stack: $out"
  touch "$T/adb/modules/zygisksu/disable"; rm -f "$T/caps" "$T/ps/cycle_count"
  printf '9\n' > "$T/ps/charge_full"
  out="$(MODDIR="$T/mod" ASB_ST_ADB="$T/adb" ASB_ST_CAPS="$T/caps" ASB_ST_PS="$T/ps" $sh "$T/st.sh" 2>&1)"
  printf '%s\n' "$out" | grep -q 'not KRILIKD' || fail "$sh stack: other kernel not told: $out"
  printf '%s\n' "$out" | grep -q 'Zygisk:\|battery:' && fail "$sh stack: disabled provider or implausible battery shown: $out"
  rm -f "$T/adb/modules/zygisksu/disable"
  printf 'contract=1\ntokens=BORE EXEC_GATE ENERGY SUSFS_SKIP NIGHT CAPS2 EXTRA\n' > "$T/caps"
  printf '4200000\n' > "$T/ps/charge_full"; printf '212\n' > "$T/ps/cycle_count"
done
for l in "$ROOT"/runtime/i18n/action_*.sh; do
  for k in T_ST_HEAD T_ST_KRN T_ST_KRN_OTHER T_ST_ROOT T_ST_ZYG T_ST_CHANGED T_ST_SAME T_ST_EXP T_ST_X_TOUCH T_ST_X_DOZE T_ST_X_FREEZE T_ST_X_RING T_ST_BATT T_ST_BATT_NC; do
    e="$(sed -n "s/^$k=//p" "$A" | grep -o '%s' | wc -l)"; g="$(sed -n "s/^$k=//p" "$l" | grep -o '%s' | wc -l)"
    [ "$e" = "$g" ] && [ "$g" != "" ] || fail "${l##*/} $k: $g values, want $e"
  done
done
# The Zygisk block uses the same indent as every other section.
grep -q '^_f "     \$T_ZY_' "$A" && fail 'Zygisk lines are indented differently from the other sections'
grep -q '^T_ZY_POLICY="Policy' "$ROOT/runtime/i18n/action_ru.sh" && fail 'Russian Zygisk policy line is still English'
for l in "$ROOT"/runtime/i18n/action_*.sh; do
  for k in T_ZY_POLICY T_ZY_POL_OK T_ZY_POL_WAIT T_ZY_COST T_M_ZRATIO T_M_PSI T_S_NIGHT_WIN; do
    grep -q "^$k=\"" "$l" || fail "${l##*/}: no $k"
    e="$(sed -n "s/^$k=//p" "$A" | grep -o '%s' | wc -l)"; g="$(sed -n "s/^$k=//p" "$l" | grep -o '%s' | wc -l)"
    [ "$e" = "$g" ] || fail "${l##*/} $k: $g values, want $e"
  done
done
grep -E '^T_ZY_(POLICY|COST)=' "$ROOT/runtime/i18n/action_ru.sh" "$A" | grep -q 'KB\|КБ\|generation\|поколение' && fail 'Zygisk lines still show raw KB or generation numbers'
grep -q '\*magisk\*|\*ksu\*|\*kernelsu\*|\*apatch\*' "$A" || fail 'the root manager is still reported as the foreground app'
echo 'PASS action section order: stack overview first (kernel/root/Zygisk/changes/experiments/battery, 13 locales), sections buffered and printed in WebUI order (bash/dash/busybox), run-order fallback without a temp dir, no buffers left, Zygisk indent matches'
)

t_net_congctl_digits_runtime() (
# test52 asbdiag: "rmnet_data2: congctl=bbr" while the kernel ran bbr3. Every place that
# strips or reads the per-route algorithm matched [a-z_] only, so "congctl bbr3" lost " bbr"
# and kept a stray "3": the next "ip route change" got an extra argument and failed quietly,
# and the route identity/fingerprint no longer matched the saved route.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL congctl digits: $*" >&2; exit 1; }
if grep -n 'congctl \[a-z_\]' "$ROOT"/runtime/*.sh "$ROOT/tools/asb_diag.sh" "$ROOT/action.sh" "$ROOT/service.sh"; then
  fail 'a congctl pattern still stops at the first digit'
fi
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag is not a byte copy of tools/asb_diag.sh'
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
awk '/^_route_identity\(\) \{/ { f = 1 } f { print } f && /^}$/ { exit }' "$ROOT/runtime/asb_net_routes.sh" > "$T/id.sh"
[ -s "$T/id.sh" ] || fail '_route_identity not found'
r='default via 10.0.0.1 dev rmnet_data2 proto static initcwnd 16 initrwnd 64 congctl bbr3'
for sh in bash dash "busybox sh"; do
  command -v ${sh%% *} >/dev/null 2>&1 || continue
  got="$($sh -c '. "$1"; _route_identity "$2"' x "$T/id.sh" "$r")"
  [ "$got" = 'default via 10.0.0.1 dev rmnet_data2 proto static' ] || fail "$sh identity: '$got'"
done
for f in "$ROOT/runtime/asb_net_apply.sh" "$ROOT/runtime/asb_net_routes.sh"; do
  grep -q "s/ congctl \[a-z0-9_\]\*//" "$f" || fail "${f##*/}: no digit-aware congctl cleanup"
done
got="$(printf '%s' "$r" | sed -e 's/ congctl [a-z0-9_]*//')"
case "$got" in *' 3'|*'bbr'*) fail "route change cleanup: '$got'" ;; esac
got="$(printf '%s' "$r" | grep -oE "$(sed -n "s/.*grep -oE '\(congctl \[a-z0-9_\]+\)'.*/\1/p" "$ROOT/tools/asb_diag.sh" | head -1)" | cut -d' ' -f2)"
[ "$got" = bbr3 ] || fail "asbdiag reads '$got'"
# The freezer count probes the layouts Android uses and says when none is there.
D="$ROOT/tools/asb_diag.sh"
grep -q 'for _fz_root in /sys/fs/cgroup /sys/fs/cgroup/apps; do' "$D" || fail 'freezer probe misses a cgroup v2 layout'
grep -q '/dev/freezer/frozen/cgroup.procs' "$D" || fail 'freezer probe misses the v1 freezer'
grep -q 'frozen now: not exposed' "$D" || fail 'a missing freezer still reads as 0 of 0'
echo 'PASS congctl digits: bbr3 kept whole in route identity, route change cleanup and asbdiag (bash/dash/busybox); freezer count probes v2 root, v2 apps/ and v1, not exposed otherwise'
)

t_installer_category_map_runtime() (
# test50: the install closes with every WebUI category and its real setting count. Runs the
# real asb_category_map in the target shells against the shipped config, index.html and
# ownership registry, and checks the counts against an independent parse of CFG_GROUP_OF.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
I="$ROOT/common/install.sh"
fail() { echo "FAIL installer category map: $*" >&2; exit 1; }
sed -n '/^asb_end_banner() {/,/^}/p' "$I" | grep -q '^  asb_category_map$' || fail 'summary does not print the map'
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
M="$T/m"; mkdir -p "$M/config" "$M/webroot"
cp "$ROOT/config/governor.conf.shipped" "$ROOT/config/key_ownership.tsv" "$M/config/"
cp "$ROOT/config/governor.conf" "$M/config/governor.conf"
cp "$ROOT/webroot/index.html" "$M/webroot/"
sed -n '/^asb_category_map() {/,/^}/p' "$I" > "$T/fn.sh"
[ -s "$T/fn.sh" ] || fail 'function extraction'
cat > "$T/run.sh" <<EOF
ui_print() { printf '%s\n' "\$1"; }
MODPATH="\$1"
. "\$2"
. "$T/fn.sh"
asb_category_map
EOF
expect="$(python3 - "$ROOT" <<'PY2'
import re, sys
from pathlib import Path
r = Path(sys.argv[1])
h = (r/'webroot/index.html').read_text(encoding='utf-8')
b = re.sub(r'/\*.*?\*/', '', re.search(r'^const CFG_GROUP_OF = \{(.*?)^\};', h, re.S | re.M).group(1), flags=re.S)
g = dict(re.findall(r"(\w+):'(\w+)'", b))
own = {}
for l in (r/'config/key_ownership.tsv').read_text().splitlines():
    if l and not l.startswith('#'):
        p = l.split('|'); own[p[0]] = p[1]
n = {}
for l in (r/'config/governor.conf').read_text().splitlines():
    l = l.strip()
    if not l or l.startswith('#') or '=' not in l: continue
    k = l.split('=', 1)[0].strip()
    if own.get(k, 'internal') == 'internal': continue
    gg = 'audio' if k.startswith('dsp_eq_') else g.get(k, 'ui')
    n[gg] = n.get(gg, 0) + 1
o = 'iface feel net camera audio battery kernel zygisk ui'.split()
print(' '.join(str(n.get(x, 0)) for x in o), sum(n.get(x, 0) for x in o))
PY2
)"
set -- $expect
shells="bash"; command -v busybox >/dev/null 2>&1 && shells="$shells busybox"; command -v mksh >/dev/null 2>&1 && shells="$shells mksh"
for sh in $shells; do
  case "$sh" in busybox) run="busybox ash" ;; *) run="$sh" ;; esac
  out="$($run "$T/run.sh" "$M" "$ROOT/common/englishtext.sh")"
  printf '%s\n' "$out" | grep -qx "  🗂  WEBUI · ${10} settings in 9 categories" || fail "$sh: heading/total (want ${10}): $out"
  [ "$(printf '%s\n' "$out" | grep -c '^      •  ')" -eq 9 ] || fail "$sh: not nine category rows"
  i=1
  for name in 'Interface' 'Display & Haptics' 'Network' 'Camera' 'Audio' 'Battery' 'Kernel' 'Zygisk' 'System'; do
    eval "want=\${$i}"
    printf '%s\n' "$out" | grep -qxF "      •  $name · $want settings" || fail "$sh: $name count (want $want)"
    i=$((i + 1))
  done
  printf '%s\n' "$out" | grep -q 'not default' && fail "$sh: shipped config reported as changed"
  printf '%s\n' "$out" | grep -q 'Infirmary · Evolution Engine' || fail "$sh: extras line"
done
# Values away from the shipped defaults are counted in their own category only.
sed -i -e 's/^anim_speed=.*/anim_speed=0.5/' -e 's/^dsp_bass=.*/dsp_bass=4/' -e 's/^dsp_eq_target=.*/dsp_eq_target=headphones/' "$M/config/governor.conf"
out="$(bash "$T/run.sh" "$M" "$ROOT/common/englishtext.sh")"
printf '%s\n' "$out" | grep -qx "      •  Interface · $1 settings · 1 not default" || fail "interface change not counted: $out"
printf '%s\n' "$out" | grep -qx "      •  Audio · $5 settings · 2 not default" || fail "audio changes not counted: $out"
[ "$(printf '%s\n' "$out" | grep -c 'not default')" -eq 2 ] || fail 'change counted outside its category'
# Russian: no number-agreement trap, label first.
out="$(bash "$T/run.sh" "$M" "$ROOT/common/russiantext.sh")"
printf '%s\n' "$out" | grep -qx "      •  Аудио · настроек: $5 · не по умолчанию: 2" || fail "ru row: $out"
# Any missing input: no block at all, never a half map.
rm "$M/webroot/index.html"
[ -z "$(bash "$T/run.sh" "$M" "$ROOT/common/englishtext.sh")" ] || fail 'map printed without index.html'
python3 - "$ROOT/common" <<'PY2'
import re, sys
from pathlib import Path
keys = ['ASB_SEC_WEBUI_MAP'] + ['ASB_GRP_' + k for k in 'IFACE FEEL NET CAMERA AUDIO BATTERY KERNEL ZYGISK SYSTEM'.split()] \
     + ['ASB_L_GRP_N', 'ASB_L_GRP_MINE', 'ASB_L_GRP_MORE', 'ASB_L_GRP_AFTER']
files = sorted(Path(sys.argv[1]).glob('*text.sh')); assert len(files) == 13
for p in files:
    s = p.read_text(encoding='utf-8')
    for k in keys:
        m = re.search(r'^' + k + r'="([^"]+)"$', s, re.M)
        assert m and m.group(1).strip(), (p.name, k)
    assert re.search(r'^ASB_SEC_WEBUI_MAP="[^"]*%s[^"]*"$', s, re.M).group(0).count('%') == 1, p.name
    assert re.search(r'^ASB_L_GRP_N="[^"]*"$', s, re.M).group(0).count('%s') == 2, p.name
    assert re.search(r'^ASB_L_GRP_MINE="[^"]*"$', s, re.M).group(0).count('%s') == 1, p.name
PY2
echo 'PASS installer category map: nine WebUI categories with counts from CFG_GROUP_OF + ownership (bash/busybox/mksh), not-default per category, ru wording, silent without inputs, 13 locales'
)

t_logkit_recorder_freshness_runtime() (
# fix339: execute the real monotonic heartbeat and bounded dumpsys collector. The incident
# had a live PID but no new samples; these contracts pin stage evidence, timeout recovery,
# bounded event history and operation without a timeout binary.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
C="$ROOT/tools/logkit/_asb_logkit_common.sh"
F="$ROOT/tools/logkit/asb_log_full_day.sh"
D="$ROOT/runtime/asb_debug_support.sh"
fail() { echo "FAIL logkit recorder freshness: $*" >&2; exit 1; }
for f in "$C" "$F" "$D" "$ROOT/tools/logkit/asb_fullday_digest.sh"; do sh -n "$f" || fail "shell syntax: $f"; done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/cap" "$T/bin"
sed -n '/^lk_run_bounded() {$/,/^lk_have_dumpsys() {/p' "$C" | sed '$d' > "$T/collector.sh"
sed -n '/^lk_uptime_s() {$/,/^lk_mono_s() {$/p' "$F" | sed '$d' > "$T/heartbeat.sh"
[ -s "$T/collector.sh" ] && [ -s "$T/heartbeat.sh" ] || fail 'real functions not extracted'
grep -q '^lk_stage() {' "$T/heartbeat.sh" || fail 'heartbeat function missing'
! sed -n '/^lk_stage() {$/,/^}/p' "$T/heartbeat.sh" | grep -E 'sleep|&$|while ' >/dev/null || fail 'heartbeat created a polling worker'
printf '1000.25 2000.50\n' > "$T/uptime"
out="$(sh -c '. "$1"; LK_OUT_DIR="$2"; LK_TICK_COUNT=4; LK_POLL_S=90; ASB_LK_UPTIME_FILE="$3"; ASB_DEBUG_SUPPORT_BOOT_ID=boot-test; lk_stage "dumpsys:power"; cat "$2/recorder_heartbeat.env"' x "$T/heartbeat.sh" "$T/cap" "$T/uptime")"
printf '%s\n' "$out" | grep -x 'mono=1000' >/dev/null || fail "heartbeat is not monotonic uptime: $out"
printf '%s\n' "$out" | grep -x 'stage=dumpsys:power' >/dev/null || fail 'current collector stage missing'
printf '%s\n' "$out" | grep -x 'tick=4' >/dev/null || fail 'recorder tick missing'
printf '%s\n' "$out" | grep -x 'boot_id=boot-test' >/dev/null || fail 'boot identity missing'
find "$T/cap" -name 'recorder_heartbeat.env.tmp.*' | grep . >/dev/null && fail 'atomic heartbeat temporary file remained'
# Owner 24.12: after a night the menu said "stalled": the phone slept, so did the recorder's own
# `sleep`, and only /proc/uptime went on. The sleep stage carries the awake clock.
printf 'Timer List Version: v0.10\nHRTIMER_MAX_CLOCK_BASES: 8\nnow at 700123456789 nsecs\n\ncpu: 0\n' > "$T/timer"
hb_sleep() { sh -c '. "$1"; LK_OUT_DIR="$2"; ASB_LK_UPTIME_FILE="$3"; ASB_DEBUG_SUPPORT_BOOT_ID=b; ASB_LK_TIMER_FILE="$4"; lk_stage "$5"; cat "$2/recorder_heartbeat.env"' x "$T/heartbeat.sh" "$T/cap" "$T/uptime" "$1" "$2"; }
hb_sleep "$T/timer" sleep | grep -x 'awake=700' >/dev/null || fail 'the sleep stage lacks the awake clock'
! hb_sleep "$T/timer" sampling | grep '^awake=' >/dev/null || fail 'a sampling stage reads the awake clock'
! hb_sleep "$T/absent" sleep | grep '^awake=' >/dev/null || fail 'an unreadable awake clock was invented'
# The heartbeat runs about a dozen times per poll, so its own cost is pinned: after the first
# stage of a recorder only `date` and the atomic `mv` start a process. The boot identity is
# read once, the uptime is read by the shell, and an odd stage name is still sanitized.
mkdir -p "$T/count" "$T/hb"
for x in date mv cat tr cut awk rm; do
  printf '#!/bin/sh\necho %s >> "%s"\nexec %s "$@"\n' "$x" "$T/count/log" "$(command -v "$x")" > "$T/count/$x"
  chmod +x "$T/count/$x"
done
printf 'boot-one\n' > "$T/boot_id"; printf '1234.75 99.00' > "$T/uptime.nonl"
out="$(PATH="$T/count" /bin/sh -c '. "$1"; LK_OUT_DIR="$2"; ASB_LK_UPTIME_FILE="$3"; ASB_LK_BOOT_ID_FILE="$4"
  lk_stage init; : > "$5"; lk_stage sampling; lk_stage dumpsys:media.audio_flinger; lk_stage wake
  printf "boot-two\n" > "$4"; lk_stage "bad|stage	x"; cat "$2/recorder_heartbeat.env"' x "$T/heartbeat.sh" "$T/hb" "$T/uptime.nonl" "$T/boot_id" "$T/count/log")"
[ "$(sed -n 1,6p "$T/count/log" | sort | uniq -c | awk '{printf "%s:%s ", $2, $1}')" = 'date:3 mv:3 ' ] \
  || fail "a heartbeat stage starts more than date and mv: $(sed -n 1,6p "$T/count/log" | tr '\n' ' ')"
printf '%s\n' "$out" | grep -x 'mono=1234' >/dev/null || fail "uptime without a trailing newline: $out"
printf '%s\n' "$out" | grep -x 'boot_id=boot-one' >/dev/null || fail "boot identity re-read inside one recorder: $out"
printf '%s\n' "$out" | grep -x 'stage=badstagex' >/dev/null || fail "unsafe stage text reached the heartbeat: $out"
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "${1:-}" != hang ] || { sleep 5; exit 0; }
[ "${1:-}" != ignore_term ] || { trap '' TERM; exec sleep 30; }
printf 'collector-ok\n'
X
chmod +x "$T/bin/dumpsys"
# Normal Android/toybox path (host timeout stands in for it).
set +e
out="$(PATH="$T/bin:$PATH" LK_OUT_DIR="$T/cap" ASB_LK_UPTIME_FILE="$T/uptime" ASB_LK_DUMPSYS_TIMEOUT_S=1 sh -c '. "$1"; lk_dumpsys hang' x "$T/collector.sh" 2>/dev/null)"
rc=$?
set -e
case "$rc" in 124|137|143) ;; *) fail "hung dumpsys was not bounded: rc=$rc out=$out" ;; esac
[ -z "$out" ] || fail 'a timed-out collector invented sample output'
grep -Eq '^[0-9]+\|1000\|dumpsys:hang\|(124|137|143)$' "$T/cap/collector_events.tsv" || fail 'timeout gap was not journaled'
out="$(PATH="$T/bin:$PATH" LK_OUT_DIR="$T/cap" ASB_LK_UPTIME_FILE="$T/uptime" sh -c '. "$1"; lk_dumpsys power' x "$T/collector.sh")"
[ "$out" = collector-ok ] || fail "quick collector output regressed: $out"
# A collector that ignores TERM must still be killed; otherwise the recorder can
# wait forever despite having a nominal timeout.
set +e
PATH="$T/bin:$PATH" LK_OUT_DIR="$T/cap" ASB_LK_UPTIME_FILE="$T/uptime" ASB_LK_DUMPSYS_TIMEOUT_S=1 \
  timeout -k 1 6 sh -c '. "$1"; lk_dumpsys ignore_term' x "$T/collector.sh" >/dev/null 2>&1
rc=$?
set -e
case "$rc" in 124|137|143) ;; *) fail "TERM-resistant collector did not terminate: $rc" ;; esac
grep -Eq '^[0-9]+\|1000\|dumpsys:ignore_term\|(124|137|143)$' "$T/cap/collector_events.tsv" || fail 'forced-kill gap not journaled'
# Fallback path: hide timeout, retain only the utilities used by the functions/fixture.
mkdir -p "$T/fallback"
for x in sleep awk tail cut tr date mv rm; do ln -s "$(command -v "$x")" "$T/fallback/$x"; done
ln -s "$T/bin/dumpsys" "$T/fallback/dumpsys"
set +e
PATH="$T/fallback" LK_OUT_DIR="$T/cap" ASB_LK_UPTIME_FILE="$T/uptime" ASB_LK_DUMPSYS_TIMEOUT_S=1 /bin/sh -c '. "$1"; lk_dumpsys hang' x "$T/collector.sh" >/dev/null 2>&1
rc=$?
set -e
case "$rc" in 124|137|143) ;; *) fail "watchdog fallback did not bound dumpsys: rc=$rc" ;; esac
[ "$(wc -l < "$T/cap/collector_events.tsv")" -eq 3 ] || fail 'fallback timeout was not recorded'
# Infinite logging must not turn repeated collector failures into an unbounded file.
i=0; while [ $i -lt 210 ]; do
  LK_OUT_DIR="$T/cap" ASB_LK_UPTIME_FILE="$T/uptime" sh -c '. "$1"; lk_collector_event dumpsys:test 124' x "$T/collector.sh"
  i=$((i+1))
done
[ "$(wc -l < "$T/cap/collector_events.tsv")" -eq 200 ] || fail 'collector event log is not bounded to 200 rows'
for token in 'lk_stage sampling' 'lk_stage phase_detection' 'lk_stage power_traces' 'lk_stage display_jank' 'lk_stage report' 'lk_stage hourly_snapshot' 'lk_stage sleep' 'lk_stage wake' 'lk_stage finalize'; do
  grep -Fq "$token" "$F" || fail "main loop lost stage: $token"
done
grep -Fq 'full_day_progress_fields "$_pid"' "$D" || fail 'process status has no separate capture progress fields'
echo 'PASS logkit recorder freshness: atomic monotonic stage heartbeat at two process starts per stage, bounded dumpsys with/without timeout, 200-row gap evidence and loop stages'
)


t_mglru_ttl_update_migration_dev55() (
# dev55: Hold and Aggressive came from the retired mglru_hold writer. An update carries that
# intent into kernel_mglru_min_ttl (1000 / 2000 ms) once and sets the legacy key to stock;
# 5000 ms is no longer offered and becomes 2000; an explicit TTL choice is never overridden.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL mglru ttl migration: $*" >&2; exit 1; }
sed -n '/^asb_preserve_user_config() {/,/^}/p' "$ROOT/common/install.sh" | sed "s|/data/adb/asb|$TMP/state|g" > "$TMP/fn.sh"
[ -s "$TMP/fn.sh" ] || fail 'could not extract the production preserve function'
grep -q '_mg_ttl=' "$TMP/fn.sh" || fail 'migration is not inside the preserve function'
ui_print() { printf '%s\n' "$*" >> "$TMP/ui.log"; }
asb_neutralise_fresh_install() { fail 'update treated as a fresh install'; }
# shellcheck disable=SC1090
source "$TMP/fn.sh"
MODID=AutoSystemBoost
case_run() {
  rm -rf "$TMP/nv" "$TMP/state" "$TMP/ui.log"
  NVBASE="$TMP/nv"; MODPATH="$TMP/nv/modules_update/$MODID"
  mkdir -p "$NVBASE/modules/$MODID/config" "$MODPATH/config" "$TMP/state"
  cp "$ROOT/config/governor.conf.shipped" "$MODPATH/config/governor.conf"
  cp "$ROOT/config/governor.conf.shipped" "$MODPATH/config/governor.conf.shipped"
  cp "$ROOT/module.prop" "$MODPATH/module.prop"
  cp "$ROOT/config/governor.conf.shipped" "$NVBASE/modules/$MODID/config/governor.conf"
  printf '3\n' > "$TMP/state/config_schema"
  _o="$NVBASE/modules/$MODID/config/governor.conf"
  sed -i "s|^mglru_hold=.*|mglru_hold=$1|; s|^kernel_mglru_min_ttl=.*|kernel_mglru_min_ttl=$2|" "$_o"
  set +e; asb_preserve_user_config >/dev/null 2>&1; rc=$?; set -e
  [ "$rc" -eq 0 ] || fail "preserve returned $rc for hold=$1 ttl=$2"
  got_ttl="$(sed -n 's/^kernel_mglru_min_ttl=//p' "$MODPATH/config/governor.conf")"
  got_hold="$(sed -n 's/^mglru_hold=//p' "$MODPATH/config/governor.conf")"
  [ "$got_ttl" = "$3" ] || fail "hold=$1 ttl=$2 -> ttl $got_ttl, want $3"
  [ "$got_hold" = stock ] || fail "hold=$1 ttl=$2 left mglru_hold=$got_hold"
  [ "$(grep -c '^kernel_mglru_min_ttl=' "$MODPATH/config/governor.conf")" = 1 ] || fail 'duplicate TTL lines'
}
case_run hold stock 1000
grep -q 'MGLRU generation protection carried over: 1000 ms' "$TMP/ui.log" || fail 'carry-over not reported'
case_run aggressive stock 2000
case_run stock 5000 2000
case_run hold 2000 2000
case_run aggressive 1000 1000
case_run stock stock stock
[ ! -s "$TMP/ui.log" ] || ! grep -q 'MGLRU' "$TMP/ui.log" || fail 'reported a carry-over that did not happen'
case_run stock 1000 1000
echo 'PASS mglru ttl migration: Hold -> 1000 ms, Aggressive -> 2000 ms, 5000 -> 2000, explicit TTL kept, legacy key reset, one line, reported once'
)

t_module_desc_zygisk_dev57() (
# dev57: the root manager's module card shows the Zygisk state next to the profile.
# dev58: the owner's format, "[Smart Mode 🤖 active ✅]   [Zygisk 🧩 connected ✅]", written by
# one helper from current_profile (no parsing of whatever an older version left), and the
# post-boot refresh polls every 10 s while the state is "waiting" (at most 10 minutes) instead
# of first looking after 2 minutes; the WebUI refreshes the card once per session.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
H="$ROOT/runtime/asb_module_desc.sh"
fail() { echo "FAIL module desc zygisk: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
M="$T/mod"; Z="$T/zdir"; R="$T/run"
mkdir -p "$M/config" "$M/zygisk" "$M/runtime" "$Z" "$R" "$T/proc/4242" "$T/data"
# V66 test32: the card takes the collector's verdict (asb_zygisk.sh link-status), so the
# fixture module carries the same read-only helpers the device does.
cp "$ROOT/runtime/asb_zygisk.sh" "$ROOT/runtime/asb_zygisk_info.sh" "$ROOT/runtime/asb_zygisk_providers.sh" "$M/runtime/"
printf '1000.0 0.0\n' > "$T/proc/uptime"
printf '4242 (app) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 777 19\n' > "$T/proc/4242/stat"
export ASB_ZYGISK_PROC="$T/proc" ASB_ZYGISK_DATA="$T/data"
fresh() { printf 'Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t3\n' > "$R/state.arm64-v8a.tsv"; [ "${1:-}" != live ] || printf 'P\t4242\t777\tcom.example.app\t100\n' >> "$R/state.arm64-v8a.tsv"; }
cfg() { printf 'zygisk_enabled=%s\nzygisk_launch=%s\nzygisk_ledger=0\n' "$1" "${2:-0}" > "$M/config/governor.conf"; }
hx() { MODDIR="$M" ASB_ZYGISK_DIR="$Z" ASB_ZYGISK_RUN_DIR="$R" sh "$H" "$@"; }
chk() { [ "$(hx state)" = "$1" ] && [ "$(hx suffix)" = "$2" ] || fail "want $1 / $2, got $(hx state) / $(hx suffix)"; }
cfg 0; chk off '[Zygisk 🧩 off ⏸️]'
cfg 1; chk not_installed '[Zygisk 🧩 not installed ⛔]'
: > "$M/zygisk/arm64-v8a.so"; chk idle '[Zygisk 🧩 idle 💤]'
cfg 1 1; chk waiting '[Zygisk 🧩 waiting ⏳]'
cfg 1 0; printf 'com.example.app\n' > "$Z/packages.list"; chk waiting '[Zygisk 🧩 waiting ⏳]'
: > "$R/state.arm64-v8a.tsv"; chk waiting '[Zygisk 🧩 waiting ⏳]'
# A non-empty state file is not a connection (field V66-test30: card "connected", page "waiting").
printf 'Z\tevents_total\t3\n' > "$R/state.arm64-v8a.tsv"; chk waiting '[Zygisk 🧩 waiting ⏳]'
fresh; chk confirmed '[Zygisk 🧩 connected ✅]'
printf 'Z\tupdated_boottime_ms\t999000\nZ\tevents_dropped_invalid\t277\nZ\tinvalid_peer_pid_mismatch\t277\n' > "$R/state.arm64-v8a.tsv"
chk rejected '[Zygisk 🧩 companion rejected events ⚠️]'
fresh live; chk connected '[Zygisk 🧩 connected ✅]'
: > "$Z/disable"; chk safe '[Zygisk 🧩 safe mode 🛟]'
rm -f "$Z/disable"
printf 'smart\n' > "$M/current_profile"
[ "$(hx line)" = 'description=[Smart Mode 🤖 active ✅]   [Zygisk 🧩 connected ✅]' ] || fail "owner's format: $(hx line)"
for p in performance battery balanced stock smart none ''; do
  printf '%s\n' "$p" > "$M/current_profile"
  case "$p" in
    performance) w='[Performance 🔥 active ✅]' ;; battery) w='[Battery 🔋 active ✅]' ;; balanced) w='[Balanced ⚖️ active ✅]' ;;
    stock) w='[Stock 👶🏻 active ✅]' ;; smart) w='[Smart Mode 🤖 active ✅]' ;; *) w='[no profile selected — open the WebUI to choose one]' ;;
  esac
  case "$p" in ''|none) want="description=$w" ;; *) want="description=$w   [Zygisk 🧩 connected ✅]" ;; esac
  [ "$(hx line)" = "$want" ] || fail "$p: $(hx line)"
done
# Every writer of the plain profile part says the same words.
for f in "$ROOT/runtime/profile_core.sh" "$ROOT/runtime/asb_utils.sh" "$ROOT/apply_profile.sh" "$ROOT/common/install.sh"; do
  for w in '[Performance 🔥 active ✅]' '[Battery 🔋 active ✅]' '[Smart Mode 🤖 active ✅]' '[Stock 👶🏻 active ✅]' '[Balanced ⚖️ active ✅]'; do
    grep -Fq "description=$w" "$f" || fail "${f##*/} lacks $w"
  done
  grep -q 'description=status:' "$f" && fail "${f##*/} still writes the old status: format"
done
# module.prop itself is the owner's file (his version lines); its template description is
# replaced by the installer and by every writer above, so it is not pinned here (CI 2026-11-15).
# refresh: rewrites the whole line from current_profile, replaces an old-format line, writes nothing when equal.
printf 'smart\n' > "$M/current_profile"
printf 'id=AutoSystemBoost\nname=ASB\ndescription=status: Smart Mode 🤖 | active ✅ | Zygisk ⏳ waiting\nversion=V66\n' > "$M/module.prop"
hx refresh
grep -qxF 'description=[Smart Mode 🤖 active ✅]   [Zygisk 🧩 connected ✅]' "$M/module.prop" || fail "refresh: $(cat "$M/module.prop")"
[ "$(wc -l < "$M/module.prop")" = 4 ] && grep -qx 'version=V66' "$M/module.prop" || fail 'other lines changed'
touch -d '2001-01-01' "$M/module.prop"; hx refresh
[ "$(date -r "$M/module.prop" +%Y)" = 2001 ] || fail 'unchanged refresh touched module.prop'
cfg 0; hx refresh
grep -qxF 'description=[Smart Mode 🤖 active ✅]   [Zygisk 🧩 off ⏸️]' "$M/module.prop" || fail "state change: $(grep description "$M/module.prop")"
# settle: the sleep stub publishes connected on poll two, so this regression does not
# depend on a background writer winning a wall-clock race on a loaded CI runner.
cfg 1 0; rm -f "$R/state.arm64-v8a.tsv"
mkdir -p "$T/bin"
cat > "$T/bin/sleep" <<'SH'
#!/bin/sh
_n=0
[ ! -s "$ASB_MD_TEST_COUNT" ] || _n="$(cat "$ASB_MD_TEST_COUNT")"
_n=$((_n + 1))
printf '%s\n' "$_n" > "$ASB_MD_TEST_COUNT"
[ "${ASB_MD_TEST_PUBLISH:-0}" = 1 ] || exit 0
[ "$_n" -lt 2 ] || printf 'Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t1\nP\t4242\t777\tcom.example.app\t100\n' > "$ASB_MD_TEST_STATE"
SH
chmod +x "$T/bin/sleep"
: > "$T/settle.count"
ASB_MD_TEST_COUNT="$T/settle.count" ASB_MD_TEST_STATE="$R/state.arm64-v8a.tsv" ASB_MD_TEST_PUBLISH=1 PATH="$T/bin:$PATH" MODDIR="$M" ASB_ZYGISK_DIR="$Z" ASB_ZYGISK_RUN_DIR="$R" ASB_MD_SETTLE_SLEEP=10 ASB_MD_SETTLE_STEPS=50 sh "$H" settle
[ "$(cat "$T/settle.count")" = 2 ] || fail "settle poll count: $(cat "$T/settle.count")"
grep -qxF 'description=[Smart Mode 🤖 active ✅]   [Zygisk 🧩 connected ✅]' "$M/module.prop" || fail "settle did not pick up the connection: $(grep description "$M/module.prop")"
rm -f "$R/state.arm64-v8a.tsv"; : > "$T/settle.count"
ASB_MD_TEST_COUNT="$T/settle.count" ASB_MD_TEST_STATE="$R/state.arm64-v8a.tsv" PATH="$T/bin:$PATH" MODDIR="$M" ASB_ZYGISK_DIR="$Z" ASB_ZYGISK_RUN_DIR="$R" ASB_MD_SETTLE_SLEEP=10 ASB_MD_SETTLE_STEPS=5 sh "$H" settle
[ "$(cat "$T/settle.count")" = 5 ] || fail "settle exceeded its step budget: $(cat "$T/settle.count")"
grep -qxF 'description=[Smart Mode 🤖 active ✅]   [Zygisk 🧩 waiting ⏳]' "$M/module.prop" || fail 'settle left a stale line'
# The profile writer (runtime/profile_core.sh) appends the same suffix; install-time stays plain.
cp "$H" "$M/runtime/asb_module_desc.sh"
printf 'description=old\n' > "$M/module.prop"
{ echo 'MODDIR="$1"'; sed -n '/^asb_update_desc() {/,/^}/p' "$ROOT/runtime/profile_core.sh"; echo 'asb_update_desc'; } > "$T/desc.sh"
fresh live
printf 'battery\n' > "$M/current_profile"
ASB_ZYGISK_DIR="$Z" ASB_ZYGISK_RUN_DIR="$R" bash "$T/desc.sh" "$M"
grep -qxF 'description=[Battery 🔋 active ✅]   [Zygisk 🧩 connected ✅]' "$M/module.prop" || fail "profile writer: $(cat "$M/module.prop")"
printf 'none\n' > "$M/current_profile"
ASB_ZYGISK_DIR="$Z" ASB_ZYGISK_RUN_DIR="$R" bash "$T/desc.sh" "$M"
grep -qxF 'description=[no profile selected — open the WebUI to choose one]' "$M/module.prop" || fail 'profile writer added a suffix to the no-profile line'
rm -f "$M/runtime/asb_module_desc.sh"; printf 'smart\n' > "$M/current_profile"
ASB_ZYGISK_DIR="$Z" ASB_ZYGISK_RUN_DIR="$R" bash "$T/desc.sh" "$M"
grep -qxF 'description=[Smart Mode 🤖 active ✅]' "$M/module.prop" || fail 'missing helper must leave the plain line'
grep -q 'asb_module_desc' "$ROOT/common/install.sh" && fail 'install-time description must stay helper-free'
python3 - "$ROOT/service.sh" "$ROOT/webroot/index.html" <<'PY' || fail 'refresh callers'
import sys
s = open(sys.argv[1], encoding='utf-8').read()
i = s.index('asb_module_desc.sh" settle')
blk = s[s.rindex('(\n', 0, i):s.index(') &', i)]
assert 'until [ "$(getprop sys.boot_completed)" = "1" ]' in blk and 'for _mdw in 300 900 1800; do' in blk and 'while' not in blk
h = open(sys.argv[2], encoding='utf-8').read()
z = h[h.index("if (/^zygisk_/.test(key)) {"):h.index("return;", h.index("if (/^zygisk_/.test(key)) {"))]
assert 'asbModuleDescRefresh();' in z and 'await asbModuleDescRefresh' not in h
f = h[h.index('async function zygiskHeaderRead()'):h.index('\n}\n', h.index('async function zygiskHeaderRead()'))]   # webui-perf B4: the read behind zygiskHeaderRefresh
assert 'if (!_asbModuleDescSynced) {' in f and 'asbModuleDescRefresh();' in f and f.index('zygiskHeaderPublish(d);') < f.index('_asbModuleDescSynced = true')
# test39: the refresh never holds the page (2626 ms through ksu.exec on an owner's phone).
g = h[h.index('function asbModuleDescRefresh() {'):h.index('\n}\n', h.index('function asbModuleDescRefresh() {'))]
assert "asb_module_desc.sh') + ' refresh" in g and 'runAsync(cmd' in g and "run('( ' + cmd + ' ) </dev/null >/dev/null 2>&1 &'" in g, g
assert h.count("/runtime/asb_module_desc.sh') + ' refresh") == 1
PY
grep -nE '^[[:space:]]*#|[[:space:]]#[[:space:]]' "$H" | grep -v '^1:#!' && fail 'comments in module shell code'
echo 'PASS module desc zygisk: "[Smart Mode 🤖 active ✅]   [Zygisk 🧩 connected ✅]", the collector link verdict (a non-empty state file alone is never connected; 277 refused frames read rejected), one wording in every writer, old-format lines replaced, unchanged refresh writes nothing, bounded 10 s settle after boot, profile writer appends it, WebUI refresh once per session'
)

t_display_ui_settings_runtime_dev64() (
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/asb_display_ui.XXXXXX")"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL display/ui settings dev64: $*" >&2; exit 1; }
M="$T/mod"; S="$T/settings"; W="$T/writer"
mkdir -p "$M/runtime" "$M/config" "$S" "$T/bin" "$W/mod/config" "$W/state"
cp "$ROOT/runtime/asb_display_ui_apply.sh" "$ROOT/runtime/asb_settings.sh" "$ROOT/runtime/asb_baseline.sh" "$M/runtime/"
cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$W/mod/config/"
cat > "$M/config/governor.conf" <<'CFG'
ui_recents_memory=stock
ui_recents_corner_radius=stock
ui_smooth_corners=stock
ui_nav_handle_autohide=stock
feel_pointer_speed=stock
feel_gesture_mistouch=stock
feel_game_memc=stock
feel_dc_dimming=stock
CFG
cat > "$T/bin/settings" <<'MOCK'
#!/bin/sh
p="$S/$1.$2"
case "$1" in
  get) [ -f "$S/$2.$3" ] && cat "$S/$2.$3" || printf 'null\n' ;;
  put)
    [ "${FAIL_SETTING:-}" = "$2/$3" ] && exit 0
    printf '%s\n' "$4" > "$S/$2.$3"
    ;;
  delete) rm -f "$S/$2.$3" ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$T/bin/settings"
export S PATH="$T/bin:$PATH" MODDIR="$M" ASB_BASELINE="$T/baseline.txt"
printf '30000\n' > "$S/system.screen_off_timeout"
setval() { printf '%s\n' "$3" > "$S/$1.$2"; }
getval() { [ -f "$S/$1.$2" ] && cat "$S/$1.$2" || printf 'null\n'; }
setcfg() { sed -i "s|^$1=.*|$1=$2|" "$M/config/governor.conf"; }
run_apply() { sh "$M/runtime/asb_display_ui_apply.sh" "$@"; }
setval secure display_memory_information_recent_task 0
setval global oost_recent_task_radius 0
setval global oost_recent_task_radius_dp -1
setval global smooth_corner_enabled 1
setval global oost_navigation_handle_auto_hide 1
setval system pointer_speed 0
setval secure gesture_mistouch_prevention_enable 1
setval secure display_memc_game_enable 0
setval secure display_dc_settings_switch 1
out="$(run_apply apply ui_recents_memory)"
[ "$out" = 'ui_recents_memory|stock_unowned|no_baseline' ] || fail "untouched stock: $out"
[ ! -e "$ASB_BASELINE" ] || fail 'stock without ownership created a baseline'
setcfg ui_recents_memory on
setcfg ui_recents_corner_radius 20
setcfg ui_smooth_corners off
setcfg ui_nav_handle_autohide off
setcfg feel_pointer_speed -7
setcfg feel_gesture_mistouch off
setcfg feel_game_memc on
setcfg feel_dc_dimming off
run_apply apply >/dev/null || fail 'bounded apply set rejected'
[ "$(getval secure display_memory_information_recent_task)" = 1 ] || fail 'Recents memory mapping'
[ "$(getval global oost_recent_task_radius)" = 1 ] || fail 'Recents radius master mapping'
[ "$(getval global oost_recent_task_radius_dp)" = 20 ] || fail 'Recents radius dp mapping'
[ "$(getval global smooth_corner_enabled)" = 0 ] || fail 'smooth corners mapping'
[ "$(getval global oost_navigation_handle_auto_hide)" = 0 ] || fail 'navigation handle mapping'
[ "$(getval system pointer_speed)" = -7 ] || fail 'pointer speed mapping'
[ "$(getval secure gesture_mistouch_prevention_enable)" = 0 ] || fail 'mistouch mapping'
[ "$(getval secure display_memc_game_enable)" = 1 ] || fail 'game MEMC mapping'
[ "$(getval secure display_dc_settings_switch)" = 0 ] || fail 'DC dimming mapping'
for key in ui_recents_memory ui_recents_corner_radius ui_smooth_corners ui_nav_handle_autohide feel_pointer_speed feel_gesture_mistouch feel_game_memc feel_dc_dimming; do setcfg "$key" stock; done
run_apply apply >/dev/null || fail 'exact baseline restore rejected'
[ "$(getval secure display_memory_information_recent_task)" = 0 ] || fail 'Recents memory restore'
[ "$(getval global oost_recent_task_radius)" = 0 ] || fail 'Recents radius master restore'
[ "$(getval global oost_recent_task_radius_dp)" = -1 ] || fail 'Recents radius dp restore'
[ "$(getval global smooth_corner_enabled)" = 1 ] || fail 'smooth corners restore'
[ "$(getval global oost_navigation_handle_auto_hide)" = 1 ] || fail 'navigation handle restore'
[ "$(getval system pointer_speed)" = 0 ] || fail 'pointer speed restore'
[ "$(getval secure gesture_mistouch_prevention_enable)" = 1 ] || fail 'mistouch restore'
[ "$(getval secure display_memc_game_enable)" = 0 ] || fail 'game MEMC restore'
[ "$(getval secure display_dc_settings_switch)" = 1 ] || fail 'DC dimming restore'
# A rejected write is a visible error and returns the original value, never a false success.
# Start away from the requested value: matching the target by coincidence is not a rejected write fixture.
printf '0\n' > "$S/secure.display_dc_settings_switch"
setcfg feel_dc_dimming on
if out="$(FAIL_SETTING=secure/display_dc_settings_switch run_apply apply feel_dc_dimming 2>/dev/null)"; then fail 'rejected DC write returned success'; fi
[ "$out" = 'feel_dc_dimming|write_failed|readback_mismatch' ] || fail "rejected write verdict: $out"
[ "$(getval secure display_dc_settings_switch)" = 0 ] || fail 'rejected DC write did not restore the pre-attempt value'
setcfg feel_dc_dimming stock
run_apply apply feel_dc_dimming >/dev/null || fail 'Stock restore after a rejected edit failed'
[ "$(getval secure display_dc_settings_switch)" = 1 ] || fail 'rejected edit damaged the persistent pre-ASB baseline'
# Failure of only the dp half must also roll back the radius master.
setcfg ui_recents_corner_radius 24
if out="$(FAIL_SETTING=global/oost_recent_task_radius_dp run_apply apply ui_recents_corner_radius 2>/dev/null)"; then fail 'partial radius write returned success'; fi
[ "$out" = 'ui_recents_corner_radius|write_failed|readback_mismatch' ] || fail "partial radius verdict: $out"
[ "$(getval global oost_recent_task_radius)" = 0 ] || fail 'partial radius master was not rolled back'
[ "$(getval global oost_recent_task_radius_dp)" = -1 ] || fail 'partial radius dp was not rolled back'
setcfg ui_recents_corner_radius stock
# Boot reconciles only explicit overrides; it must not restore a stock key over a later user change.
printf '5\n' > "$S/system.pointer_speed"
run_apply boot >/dev/null || fail 'stock-only boot failed'
[ "$(getval system pointer_speed)" = 5 ] || fail 'stock boot overwrote a later user value'
# Atomic config validation accepts only the same bounded vocabulary.
run_writer() { MODDIR="$W/mod" ASB_CONFIG_STATE="$W/state" sh "$ROOT/runtime/asb_config_safe.sh" "$@"; }
run_writer set feel_pointer_speed -7 "$W/state/snapshot" >/dev/null || fail 'valid pointer speed rejected'
run_writer set ui_recents_corner_radius 32 "$W/state/snapshot" >/dev/null || fail 'valid radius rejected'
for pair in 'feel_pointer_speed -8' 'feel_pointer_speed 8' 'ui_recents_corner_radius 33' 'feel_game_memc 1'; do
  before="$(sha256sum "$W/mod/config/governor.conf" | cut -d' ' -f1)"
  if run_writer set $pair "$W/state/snapshot" >/dev/null 2>&1; then fail "invalid value accepted: $pair"; fi
  after="$(sha256sum "$W/mod/config/governor.conf" | cut -d' ' -f1)"
  [ "$before" = "$after" ] || fail "invalid write changed config: $pair"
done
need() { grep -F "$2" "$1" >/dev/null || fail "$3"; }
need "$ROOT/common/install.sh" 'asb_display_ui_apply.sh' 'installer executable registration missing'
need "$ROOT/service.sh" 'asb_display_ui_apply.sh" boot' 'boot reconcile missing'
need "$ROOT/.github/workflows/build-test.yml" 'runtime/asb_display_ui_apply.sh' 'test CI syntax list missing'
need "$ROOT/.github/workflows/build-release.yml" 'runtime/asb_display_ui_apply.sh' 'release CI syntax list missing'
need "$ROOT/webroot/index.html" 'DISPLAY_UI_KEYS' 'WebUI read-back verdict branch missing'
python3 - "$ROOT/webroot" <<'PY' || fail 'pointer-speed baseline semantics are not explicit in every locale'
import json, pathlib, sys
w = pathlib.Path(sys.argv[1])
notes = {
'en':'The saved baseline is the value captured when ASB first applied an override, not necessarily the factory default.',
'ru':'Исходное состояние — это значение, сохранённое при первом применении настройки ASB, а не обязательно заводское значение.',
'uk':'Початкове значення — це значення, збережене під час першого застосування налаштування ASB, а не обов’язково заводське.',
'de':'Der gespeicherte Ausgangswert ist der Wert bei der ersten ASB-Anwendung, nicht unbedingt der Werksstandard.',
'fr':'La valeur de référence enregistrée est celle capturée lors de la première application par ASB, pas nécessairement la valeur d’usine.',
'es':'El valor base guardado es el capturado cuando ASB aplicó el primer ajuste, no necesariamente el valor de fábrica.',
'it':'Il valore iniziale salvato è quello rilevato quando ASB ha applicato la prima modifica, non necessariamente il valore di fabbrica.',
'pt':'O valor base guardado é o capturado quando o ASB aplicou a primeira alteração, não necessariamente o valor de fábrica.',
'tr':'Kaydedilen başlangıç değeri, ASB ilk değişikliği uyguladığında alınan değerdir; fabrika varsayılanı olmak zorunda değildir.',
'id':'Nilai awal yang disimpan adalah nilai saat ASB pertama kali menerapkan perubahan, bukan selalu nilai bawaan pabrik.',
'zh':'保存的基准值是 ASB 首次应用修改时读取的值，不一定是出厂默认值。',
'ar':'القيمة المرجعية المحفوظة هي القيمة الملتقطة عند أول تطبيق من ASB، وليست بالضرورة القيمة الافتراضية من المصنع.',
'hy':'Պահպանված սկզբնական արժեքը ASB-ի առաջին փոփոխություն կիրառելիս գրանցված արժեքն է, ոչ պարտադիր գործարանային լռելյայնը։',
}
def find(x, key):
    if isinstance(x, dict):
        if key in x: return x[key]
        for v in x.values():
            r = find(v, key)
            if r is not None: return r
    return None
for lang, note in notes.items():
    data = json.loads((w / 'i18n' / (lang + '.json')).read_text(encoding='utf-8'))
    assert find(data, 'feel_pointer_speed')['desc'].endswith(note), lang
assert notes['en'] in (w / 'index.html').read_text(encoding='utf-8')
PY
echo 'PASS display/ui settings dev64: eight bounded mappings, exact first-apply restore, rejected-write and paired-radius rollback, stock boot ownership, atomic config validation, installer/CI/WebUI wiring and explicit non-factory baseline semantics in 13 locales'
)

t_display_ui_diagnostics_buildfix16() (
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/asb_display_diag.XXXXXX")"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL display/ui diagnostics buildfix16: $*" >&2; exit 1; }
M="$T/mod"; S="$T/settings"
mkdir -p "$M/runtime" "$M/config" "$S" "$T/bin"
cp "$ROOT/runtime/asb_display_ui_apply.sh" "$ROOT/runtime/asb_settings.sh" "$ROOT/runtime/asb_baseline.sh" "$M/runtime/"
cat > "$M/config/governor.conf" <<'CFG'
ui_recents_memory=on
ui_recents_corner_radius=20
ui_smooth_corners=off
ui_nav_handle_autohide=off
feel_pointer_speed=-7
feel_gesture_mistouch=off
feel_game_memc=on
feel_dc_dimming=off
CFG
cat > "$T/bin/settings" <<'MOCK'
#!/bin/sh
case "$1" in
  get)
    if [ ! -f "$S/$2.$3" ] && [ "$2/$3" = system/screen_off_timeout ]; then printf 'Failure calling service settings\n'; exit 0; fi
    [ -f "$S/$2.$3" ] && cat "$S/$2.$3" || printf 'null\n' ;;
  put) printf '%s\n' "$4" > "$S/$2.$3" ;;
  delete) rm -f "$S/$2.$3" ;;
  *) exit 1 ;;
esac
MOCK
cat > "$T/bin/content" <<'MOCK'
#!/bin/sh
exit 1
MOCK
cat > "$T/bin/cmd" <<'MOCK'
#!/bin/sh
[ "${1:-} ${2:-}" = 'package resolve-activity' ] || exit 1
printf 'priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true\ncom.example.launcher/.RecentsActivity\n'
MOCK
cat > "$T/bin/dumpsys" <<'MOCK'
#!/bin/sh
[ "${1:-}" = package ] || exit 1
printf '    versionCode=123 minSdk=34 targetSdk=35\n    versionName=4.5.6\n'
MOCK
chmod +x "$T/bin/settings" "$T/bin/content" "$T/bin/cmd" "$T/bin/dumpsys"
export S PATH="$T/bin:$PATH" MODDIR="$M" ASB_BASELINE="$T/baseline.txt"
setval() { printf '%s\n' "$3" > "$S/$1.$2"; }
setcfg() { sed -i "s|^$1=.*|$1=$2|" "$M/config/governor.conf"; }
run_ui() { sh "$M/runtime/asb_display_ui_apply.sh" "$@"; }
setval system screen_off_timeout 30000
setval secure display_memory_information_recent_task 0
setval global oost_recent_task_radius 0
setval global oost_recent_task_radius_dp -1
setval global smooth_corner_enabled 1
setval global oost_navigation_handle_auto_hide 1
setval system pointer_speed 0
setval secure gesture_mistouch_prevention_enable 1
setval secure display_memc_game_enable 0
setval secure display_dc_settings_switch 1
run_ui apply >/dev/null || fail 'diagnostic fixture apply failed'
snapshot() { find "$S" -type f -print0 | sort -z | xargs -0 sha256sum; sha256sum "$ASB_BASELINE"; }
before="$(snapshot)"
out="$(run_ui diagnose)" || fail 'diagnose returned an error'
after="$(snapshot)"
[ "$before" = "$after" ] || fail 'read-only diagnose changed Settings or baselines'
grep -Fq 'display_ui_diagnostics|schema=1|settings_transport=available|home=com.example.launcher/.RecentsActivity|home_version=4.5.6' <<<"$out" || fail 'Home/transport evidence missing'
# Plan stage 5 (I4) added three controls left on Stock here: back gesture width per edge and
# the quiet status bar; they are diagnosed as unowned Stock.
[ "$(printf '%s\n' "$out" | grep -c '^display_ui_key|')" = 11 ] || fail 'not all eleven controls were diagnosed'
[ "$(printf '%s\n' "$out" | grep -c '^display_ui_target|')" = 12 ] || fail 'paired radius targets were not both diagnosed'
[ "$(printf '%s\n' "$out" | grep -c 'verdict=stock_unowned_observed')" = 3 ] || fail 'the stage 5 controls on Stock were not diagnosed as unowned'
[ "$(printf '%s\n' "$out" | grep -c 'verdict=write_verified_visual_unverified')" = 8 ] || fail 'matching readback did not retain the visual-unknown boundary'
grep -Fq 'display_ui_target|key=ui_recents_corner_radius|namespace=global|name=oost_recent_task_radius_dp|expected=20|live=20|baseline=-1|baseline_state=owned' <<<"$out" || fail 'radius expected/live/baseline row'
grep -Fq 'display_ui_visual|unverified|settings_readback_is_not_launcher_or_systemui_rendering_evidence' <<<"$out" || fail 'visual evidence boundary missing'
! grep -Fq 'visual=verified' <<<"$out" || fail 'diagnostics invented visual verification'
# Stock with an owned baseline is compared to that exact baseline, not a factory guess.
setcfg ui_recents_memory stock
run_ui apply ui_recents_memory >/dev/null || fail 'Stock fixture restore failed'
out="$(run_ui diagnose ui_recents_memory)"
grep -Fq 'verdict=stock_baseline_matches' <<<"$out" || fail "Stock baseline verdict: $out"
# A later ROM overwrite is a readback mismatch even though the original ASB write succeeded.
setcfg ui_recents_corner_radius 20
setval global oost_recent_task_radius_dp 999
out="$(run_ui diagnose ui_recents_corner_radius)"
grep -Fq 'verdict=readback_mismatch_visual_unverified' <<<"$out" || fail "ROM overwrite verdict: $out"
grep -Fq 'name=oost_recent_task_radius_dp|expected=20|live=999|baseline=-1' <<<"$out" || fail 'ROM overwrite values missing'
# L12: DC "auto" whose brightness side just changed is pending the next screen-on pass.
mkdir -p "$T/bl/p"; echo 200 > "$T/bl/p/brightness"; echo 255 > "$T/bl/p/max_brightness"
setcfg feel_dc_dimming auto
setval secure display_dc_settings_switch 1
out="$(ASB_BACKLIGHT_ROOT="$T/bl" run_ui diagnose feel_dc_dimming)"
grep -Fq 'verdict=auto_pending_next_pass_visual_unverified' <<<"$out" || fail "DC auto pending verdict: $out"
# Transport failure stays distinct from a missing renderer and never leaks raw error text.
rm -f "$S/system.screen_off_timeout"
out="$(run_ui diagnose ui_recents_memory)"
grep -Fq 'settings_transport=unavailable' <<<"$out" || fail 'unavailable transport header'
grep -Fq 'verdict=settings_unavailable' <<<"$out" || fail 'unavailable transport verdict'
grep -Fq 'live=unknown' <<<"$out" || fail 'unavailable live value was not unknown'
! grep -Fq 'Failure calling service' <<<"$out" || fail 'raw transport error leaked as a value'
setval system screen_off_timeout 30000
mv "$T/bin/cmd" "$T/bin/cmd.off"
out="$(run_ui diagnose ui_recents_memory)"
grep -Fq 'home=unknown|home_version=unknown' <<<"$out" || fail 'unavailable Home was not unknown'
if run_ui diagnose not_a_key >"$T/out" 2>&1; then fail 'unknown diagnostic key accepted'; fi
grep -Fq 'error=unknown_key' "$T/out" || fail 'unknown diagnostic key verdict'
need() { grep -Fq "$2" "$1" || fail "$3"; }
need "$ROOT/tools/asb_diag.sh" '_dui_diag' 'asbdiag lacks the new evidence section'
need "$ROOT/tools/asb_diag.sh" 'visual effect is never inferred from Settings readback' 'asbdiag visual boundary missing'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
python3 - "$ROOT/webroot" <<'PY' || fail 'WebUI/localization contract'
import json,pathlib,sys
w=pathlib.Path(sys.argv[1]); h=(w/'index.html').read_text()
assert "T('t_cfg_settings_written_visual_unverified', ' · Settings saved; visible effect not verified')" in h
for p in sorted((w/'i18n').glob('*.json')):
 d=json.loads(p.read_text()); assert d.get('t_cfg_settings_written_visual_unverified'),p.name
PY
echo 'PASS display/ui diagnostics buildfix16: read-only eight-control evidence, exact expected/live/baselines, Home/version, transport and ROM-overwrite separation, visual unverified, asbdiag/WebUI and 13 locales'
)

t_benchmark_learning_isolation_dev63() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL benchmark learning isolation dev63: $*" >&2; exit 1; }
python3 - "$G" <<'PY' || fail 'source contract changed'
import sys
s = open(sys.argv[1], encoding='utf-8').read()
a = s.index('static void persistent_stats_save_ex(const asb_fsm_t *fsm, int learn) {')
b = s.index('\nstatic void persistent_stats_save(', a)
f = s[a:b]
assert 'if (pidx < 0 || pidx > 2) pidx = 1;' in f, 'Smart must retain its explicit Balanced-store mapping'
assert 'if (fsm->ses_intent == INTENT_BENCHMARK) {' in f, 'benchmark guard must cover every profile that can receive that intent'
assert 'pidx == PROFILE_PERFORMANCE && fsm->ses_intent == INTENT_BENCHMARK' not in f, 'Performance-only benchmark guard returned'
assert f.index('if (fsm->ses_intent == INTENT_BENCHMARK) {') < f.index('if (!skip_per_profile) {'), 'guard runs after learning'
a = s.index('if (fsm_profile_is_battery) {', s.index('if (!fsm.ses_intent_locked && fsm.ses_start_ts > 0)'))
b = s.index('} else if (have_thermal && total_act > 30', a)
assert 'INTENT_BENCHMARK' not in s[a:b], 'Battery classifier must not be relabelled from benchmark evidence'
assert 'fsm.ses_intent = INTENT_BENCHMARK;' in s[b:b+500], 'non-Battery thermal burst classifier disappeared'
PY
echo 'PASS benchmark learning isolation dev63: Smart benchmark bursts no longer teach the shared Balanced store; Battery classification and ordinary sessions unchanged'
)

t_scheduler_ab_evidence_dev65() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TOOL="$ROOT/tools/asb_scheduler_ab.py"
fail() { echo "FAIL scheduler A/B evidence dev65: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
python3 -I "$TOOL" template --output "$T/template.json" --family 6.12.x-android16 \
  --source-commit 0123456789abcdef0123456789abcdef01234567 --feature-set bore || fail 'template'
python3 - "$T" <<'PY' || fail 'template contract'
import json,pathlib,sys
p=pathlib.Path(sys.argv[1]); d=json.loads((p/'template.json').read_text())
assert d['status']=='not_measured' and d['kind']=='asb_scheduler_capture'
assert set(d['metrics'])=={'frame_time_p95_ms','frame_time_p99_ms','jank_percent','cpu_residency','temperature_c','battery_current_ma','battery_drain_percent_per_hour','network_latency_ms','network_jitter_ms','thermal_throttling_duration_s','kernel_logs','asb_counters'}
assert all(v is None for v in d['metrics'].values())
PY
python3 -I "$TOOL" validate "$T/template.json" > "$T/validation.json" || fail 'not-measured template rejected'
python3 - "$T" "$TOOL" <<'PY' || fail 'validation/comparison semantics'
import copy,json,pathlib,subprocess,sys
p=pathlib.Path(sys.argv[1]); tool=sys.argv[2]
def run(*args): return subprocess.run(['python3','-I',tool,*map(str,args)],text=True,capture_output=True)
def write(name,data): q=p/name; q.write_text(json.dumps(data)); return q
base=json.loads((p/'template.json').read_text())
base.update(status='measured',label='6.12.69 BORE off')
base['kernel'].update(release='6.12.69-android16-test',version='#1 SMP')
base['identity'].update(root='KernelSU test build',susfs='SUSFS test build',asb='V66 dev65')
base['workload'].update(name='identical scroll workload',duration_s=600,screen='on')
base['thermal_state'].update(start_skin_c=34.0,start_cpu_c=41.0,throttled_at_start=False)
base['bore'].update(build_config='y',runtime='off')
base['metrics'].update(frame_time_p95_ms=10.0,frame_time_p99_ms=16,jank_percent=2.5,cpu_residency={'p0':{'1000000':2.5}},kernel_logs={'throttle':'none'},asb_counters={'profile_switches':2})
b=write('base.json',base)
r=run('validate',b); assert r.returncode==0,r.stderr
candidate=copy.deepcopy(base); candidate['label']='6.12.69 BORE on'; candidate['bore']['runtime']='on'
candidate['thermal_state'].update(start_skin_c=34.5,start_cpu_c=41.0)
candidate['metrics']['frame_time_p95_ms']=9.0; candidate['metrics']['cpu_residency']['p0']['1000000']=3.0
candidate['metrics']['asb_counters']['profile_switches']=2
c=write('candidate.json',candidate); out=p/'comparison.json'
r=run('compare',b,c,'--output',out); assert r.returncode==0,r.stderr
report=json.loads(out.read_text()); m=report['metrics']
assert m['metrics.frame_time_p95_ms']['delta']==-1.0
assert m['metrics.cpu_residency.p0.1000000']['delta']==0.5
assert m['metrics.asb_counters.profile_switches']['delta']==0
assert m['metrics.kernel_logs.throttle']['delta'] is None and m['metrics.kernel_logs.throttle']['status']=='recorded_not_compared'
assert m['metrics.network_latency_ms']['status']=='not_measured' and m['metrics.network_latency_ms']['delta'] is None
assert report['thermal_comparability']['start_delta_c']['start_skin_c']==0.5
assert report['improvement_claim']=='not_computed' and 'not independently attested' in report['evidence_scope']
partial=copy.deepcopy(candidate); partial['metrics']['frame_time_p95_ms']=None
q=write('partial.json',partial); r=run('compare',b,q); assert r.returncode==0,r.stderr
line=json.loads(r.stdout)['metrics']['metrics.frame_time_p95_ms']; assert line['status']=='not_comparable' and line['delta'] is None and line['candidate'] is None
for section,key in [('identity','root'),('identity','susfs'),('identity','asb'),('identity','feature_set'),('kernel','release'),('kernel','version'),('kernel','source_commit'),('kernel','family'),('workload','name'),('workload','duration_s'),('workload','screen'),('bore','build_config')]:
 bad=copy.deepcopy(candidate); bad[section][key]='different-value'
 q=write('bad.json',bad); r=run('compare',b,q)
 assert r.returncode!=0,(section,key,r.stdout,r.stderr)
bad=copy.deepcopy(candidate); bad['bore']['runtime']='off'; q=write('bad-direction.json',bad)
assert run('compare',b,q).returncode!=0
bad=copy.deepcopy(base); bad['status']='not_measured'; q=write('unmeasured.json',bad)
assert run('compare',q,c).returncode!=0
for mutate in ('no_numeric','bad_commit','unknown_identity','bad_duration'):
 bad=copy.deepcopy(base)
 if mutate=='no_numeric': bad['metrics']={k:None for k in bad['metrics']}
 elif mutate=='bad_commit': bad['kernel']['source_commit']='not_recorded'
 elif mutate=='unknown_identity': bad['identity']['root']='unknown'
 else: bad['workload']['duration_s']=0
 q=write(mutate+'.json',bad); assert run('validate',q).returncode!=0,mutate
bad=copy.deepcopy(base); bad['status']='not_measured'; q=write('false-unmeasured.json',bad)
assert run('validate',q).returncode!=0
(p/'nan.json').write_text('{"schema":1,"kind":"asb_scheduler_capture","status":"not_measured","metrics":{},"x":NaN}')
assert run('validate',p/'nan.json').returncode!=0
print('scheduler A/B fixtures OK')
PY
echo 'PASS scheduler A/B evidence dev65: null-safe measured-only validation, exact kernel/root/SUSFS/ASB/workload identity, numeric deltas without improvement claims'
)


t_logkit_output_hierarchy() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
F="$ROOT/tools/logkit/asb_log_full_day.sh"
D="$ROOT/tools/logkit/asb_fullday_digest.sh"
fail() { echo "FAIL logkit output hierarchy: $*" >&2; exit 1; }
grep -Fq 'LK_OUT_DIR="$(lk_resolve_outbase)/ASB/logs/asb_log_${LK_SCENARIO}_$$"' "$F" || fail 'new captures are not under ASB/logs'
! grep -Fq 'LK_OUT_DIR="$(lk_resolve_outbase)/asb_log_${LK_SCENARIO}_$$"' "$F" || fail 'old root-level output assignment remains'
grep -Fq 'for _b in /sdcard/ASB/logs /storage/emulated/0/ASB/logs /data/local/tmp/ASB/logs /sdcard /storage/emulated/0 /data/local/tmp; do' "$D" || fail 'digest does not prefer ASB/logs with legacy fallback'
grep -Fq '*/asb_log_full_day_*)' "$F" || fail 'nested resume directories are rejected'
grep -Fq 'mkdir -p "$LK_OUT_DIR"' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail 'nested output parents are not created'
sh -n "$F" && sh -n "$D" || fail 'shell syntax'
echo 'PASS logkit output hierarchy: new full-day captures use ASB/logs/asb_log_full_day_*, nested parents are created, resume accepts them, digest prefers new paths and retains legacy root captures'
)


t_io_scheduler_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
IOS="$ROOT/runtime/asb_io_scheduler.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL I/O scheduler runtime: $*" >&2; exit 1; }
mkdir -p "$T/mod"
printf 'balanced\n' > "$T/mod/current_profile"
new_fixture() {
  unset ASB_PROFILE
  rm -rf "$T/block" "$T/state"
  mkdir -p "$T/block/sda/queue" "$T/block/mmcblk0/queue" "$T/state"
  printf '0\n' > "$T/block/sda/queue/rotational"
  printf '0\n' > "$T/block/mmcblk0/queue/rotational"
  printf 'none [mq-deadline] kyber bfq\n' > "$T/block/sda/queue/scheduler"
  printf 'none mq-deadline [kyber] bfq\n' > "$T/block/mmcblk0/queue/scheduler"
}
run_io() {
  env MODDIR="$T/mod" ASB_CONF="$T/conf" ASB_IO_BLOCK_ROOT="$T/block" \
    ASB_IO_SCHEDULER_STATE="$T/state" ${ASB_PROFILE:+ASB_PROFILE="$ASB_PROFILE"} sh "$IOS" "$@"
}
new_fixture
printf 'io_scheduler=stock\n' > "$T/conf"
out="$(run_io status)"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|writable|stock|mixed|none' || fail "mixed live discovery: $out"
printf '%s\n' "$out" | grep -Fq 'io_scheduler_options|bfq kyber mq-deadline none' || fail "scheduler union: $out"
printf 'io_scheduler=auto\n' > "$T/conf"
out="$(run_io apply)"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|applied|auto|mq-deadline|mixed' || fail "balanced auto/readback/baseline: $out"
grep -Fq '[mq-deadline]' "$T/block/sda/queue/scheduler" || fail 'sda did not retain/select mq-deadline'
[ "$(cat "$T/block/mmcblk0/queue/scheduler")" = mq-deadline ] || fail 'mmcblk0 did not select mq-deadline'
printf 'io_scheduler=stock\n' > "$T/conf"
out="$(run_io restore)"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|restored|stock|mixed|none' || fail "per-device restore: $out"
[ "$(cat "$T/block/sda/queue/scheduler")" = mq-deadline ] || fail 'sda baseline was not restored'
[ "$(cat "$T/block/mmcblk0/queue/scheduler")" = kyber ] || fail 'mmcblk0 baseline was not restored'
[ ! -e "$T/state/sda.prev" ] && [ ! -e "$T/state/mmcblk0.prev" ] || fail 'restored baselines were not released'

new_fixture
printf 'io_scheduler=auto\n' > "$T/conf"
out="$(ASB_PROFILE=performance run_io apply)"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|applied|auto|kyber|mixed' || fail "performance auto: $out"

new_fixture
printf 'none [mq-deadline] adios kyber bfq\n' > "$T/block/sda/queue/scheduler"
printf 'none mq-deadline [kyber] adios bfq\n' > "$T/block/mmcblk0/queue/scheduler"
printf 'io_scheduler=auto\n' > "$T/conf"
out="$(run_io apply)"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|applied|auto|mq-deadline|mixed' || fail "Balanced mq-deadline auto/readback: $out"
printf 'io_scheduler=stock\n' > "$T/conf"
out="$(run_io restore)"
[ "$(cat "$T/block/sda/queue/scheduler")" = mq-deadline ] && [ "$(cat "$T/block/mmcblk0/queue/scheduler")" = kyber ] || fail 'ADIOS stock did not restore per-device baselines'

new_fixture
printf 'none [mq-deadline] bfq-mq\n' > "$T/block/sda/queue/scheduler"
printf 'none [mq-deadline] bfq-mq\n' > "$T/block/mmcblk0/queue/scheduler"
printf 'io_scheduler=bfq-mq\n' > "$T/conf"
out="$(run_io apply)"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|applied|bfq-mq|bfq-mq|mq-deadline' || fail "custom kernel scheduler: $out"

new_fixture
before_sda="$(cat "$T/block/sda/queue/scheduler")"
before_mmc="$(cat "$T/block/mmcblk0/queue/scheduler")"
printf 'io_scheduler=deadline\n' > "$T/conf"
if run_io apply > "$T/out" 2>&1; then fail 'unsupported explicit scheduler reported success'; fi
grep -Fq 'io_scheduler|not_exposed|deadline|' "$T/out" || fail 'unsupported verdict'
[ "$(cat "$T/block/sda/queue/scheduler")" = "$before_sda" ] && [ "$(cat "$T/block/mmcblk0/queue/scheduler")" = "$before_mmc" ] || fail 'unsupported explicit request changed a queue'

new_fixture
printf 'none [mq-deadline] kyber\n' > "$T/block/sda/queue/scheduler"
printf 'none mq-deadline bfq\n' > "$T/block/mmcblk0/queue/scheduler"
printf 'io_scheduler=kyber\n' > "$T/conf"
if run_io apply > "$T/out" 2>&1; then fail 'partially supported request reported success'; fi
[ "$(cat "$T/block/sda/queue/scheduler")" = 'none [mq-deadline] kyber' ] || fail 'preflight changed first queue before second failed'

new_fixture
printf 'vendor-iosched [vendor-alt]\n' > "$T/block/sda/queue/scheduler"
printf 'vendor-iosched [vendor-alt]\n' > "$T/block/mmcblk0/queue/scheduler"
printf 'io_scheduler=auto\n' > "$T/conf"
if run_io apply > "$T/out" 2>&1; then fail 'auto invented a fallback outside policy'; fi
grep -Fq 'io_scheduler|not_exposed|auto|vendor-alt|none' "$T/out" || fail 'custom-only auto verdict'

new_fixture
mkdir -p "$T/block/sda../escape/queue" "$T/block/sdb/queue"
printf 'none [mq-deadline]\n' > "$T/block/sda../escape/queue/scheduler"
printf '1\n' > "$T/block/sdb/queue/rotational"
printf 'none [mq-deadline]\n' > "$T/block/sdb/queue/scheduler"
printf 'io_scheduler=../../etc/passwd\n' > "$T/conf"
run_io apply > "$T/out" 2>&1 || fail 'invalid value was not safely reduced to unowned Stock'
[ ! -e "$T/block/sda../escape/queue/scheduler.prev" ] || fail 'invalid device escaped discovery boundary'
[ "$(cat "$T/block/sdb/queue/scheduler")" = 'none [mq-deadline]' ] || fail 'rotational queue was touched'
! grep -Fq '/etc/passwd' "$T/out" || fail 'arbitrary path appeared in output'

new_fixture
chmod 0444 "$T/block/sda/queue/scheduler" "$T/block/mmcblk0/queue/scheduler"
chmod 0755 "$T" "$T/block" "$T/block/sda" "$T/block/sda/queue" "$T/block/mmcblk0" "$T/block/mmcblk0/queue"
printf 'io_scheduler=kyber\n' > "$T/conf"; chmod 0644 "$T/conf"
if run_io apply > "$T/out" 2>&1; then
  fail 'read-only queues reported success'
fi
grep -Fq 'io_scheduler|not_writable|' "$T/out" || fail "read-only verdict: $(cat "$T/out")"
chmod 0644 "$T/block/sda/queue/scheduler" "$T/block/mmcblk0/queue/scheduler"

new_fixture
rm -f "$T/block/mmcblk0/queue/scheduler" "$T/block/sda/queue/scheduler"
ln -s /dev/full "$T/block/sda/queue/scheduler"
rm -rf "$T/block/mmcblk0"
mkdir -p "$T/bin"
cat > "$T/bin/cat" <<'EOF'
#!/bin/sh
case "${1:-}" in
  */sda/queue/scheduler) printf 'none [mq-deadline] kyber\n' ;;
  *) exec /bin/cat "$@" ;;
esac
EOF
chmod 0755 "$T/bin/cat"
printf 'io_scheduler=kyber\n' > "$T/conf"
if PATH="$T/bin:$PATH" run_io apply > "$T/out" 2>&1; then fail 'write failure reported success'; fi
grep -Fq 'io_scheduler|write_failed|' "$T/out" || fail "write failure verdict: $(cat "$T/out")"

new_fixture
rm -rf "$T/block/mmcblk0"
rm -f "$T/block/sda/queue/scheduler"; ln -s /dev/null "$T/block/sda/queue/scheduler"
cat > "$T/bin/cat" <<'EOF'
#!/bin/sh
case "${1:-}" in
  */sda/queue/scheduler)
    n=0; [ ! -f "$CAT_COUNT" ] || n="$(/bin/cat "$CAT_COUNT")"; n=$((n + 1)); printf '%s\n' "$n" > "$CAT_COUNT"
    if [ "$n" -ge 5 ]; then printf 'none [none] mq-deadline\n'; else printf 'none [mq-deadline]\n'; fi ;;
  *) exec /bin/cat "$@" ;;
esac
EOF
chmod 0755 "$T/bin/cat"
printf 'io_scheduler=mq-deadline\n' > "$T/conf"
if CAT_COUNT="$T/cat-count" PATH="$T/bin:$PATH" run_io apply > "$T/out" 2>&1; then fail 'readback mismatch reported success'; fi
grep -Fq 'io_scheduler|rollback_failed|' "$T/out" || fail "readback mismatch with failed rollback verdict: $(cat "$T/out")"
rm -rf "$T/bin"

new_fixture
rm -rf "$T/block/mmcblk0"
printf 'io_scheduler=kyber\n' > "$T/conf"
run_io apply >/dev/null || fail 'kernel-id fixture apply'
sed -i '2c different|kernel' "$T/state/sda.prev"
printf 'io_scheduler=stock\n' > "$T/conf"
out="$(run_io restore)"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|stock_unowned|' || fail "stale kernel baseline claimed restore: $out"
[ "$(cat "$T/block/sda/queue/scheduler")" = kyber ] || fail 'stale kernel baseline was written'
[ ! -e "$T/state/sda.prev" ] || fail 'stale kernel baseline was not discarded'

# Package and dispatch boundaries: one fixed helper, no arbitrary WebUI path/value writer.
grep -Fq '_akc_io="$ASB_KC_MODDIR/runtime/asb_io_scheduler.sh"' "$ROOT/runtime/asb_kernel_controls.sh" || fail 'kernel-control dispatch missing'
grep -Fq "io_scheduler=stock" "$ROOT/config/governor.conf.shipped" || fail 'shipped Stock default missing'
grep -Fq "['stock','auto'].concat(ASB_IO_SCHEDULERS" "$ROOT/webroot/index.html" || fail 'WebUI is not limited to discovered options'
echo 'PASS I/O scheduler runtime: multi-device discovery, custom names, auto policies, preflight, bounded paths, read-only/write/readback failures, exact Stock restore and kernel-id invalidation'
)


t_io_scheduler_smart_scenarios() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
IOS="$ROOT/runtime/asb_io_scheduler.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL Smart I/O scheduler scenarios: $*" >&2; exit 1; }
mkdir -p "$T/mod"
new_fixture() {
  unset ASB_PROFILE
  rm -rf "$T/block" "$T/state"
  mkdir -p "$T/block/sda/queue" "$T/block/mmcblk0/queue" "$T/state"
  printf '0\n' > "$T/block/sda/queue/rotational"
  printf '0\n' > "$T/block/mmcblk0/queue/rotational"
  printf 'none [mq-deadline] kyber adios bfq\n' > "$T/block/sda/queue/scheduler"
  printf 'none mq-deadline [kyber] adios bfq\n' > "$T/block/mmcblk0/queue/scheduler"
  printf 'smart\n' > "$T/mod/current_profile"
  printf 'io_scheduler=auto\n' > "$T/conf"
}
run_io() {
  env MODDIR="$T/mod" ASB_CONF="$T/conf" ASB_IO_BLOCK_ROOT="$T/block" \
    ASB_IO_SCHEDULER_STATE="$T/state" ${ASB_PROFILE:+ASB_PROFILE="$ASB_PROFILE"} sh "$IOS" "$@"
}
active() {
  if grep -Fq '[' "$1"; then sed -n 's/.*\[\([^][]*\)\].*/\1/p' "$1"; else cat "$1"; fi
}
expect_both() {
  [ "$(active "$T/block/sda/queue/scheduler")" = "$1" ] || fail "sda expected $1, got $(active "$T/block/sda/queue/scheduler")"
  [ "$(active "$T/block/mmcblk0/queue/scheduler")" = "$1" ] || fail "mmcblk0 expected $1, got $(active "$T/block/mmcblk0/queue/scheduler")"
}
expose_both() {
  case "$1" in
    adios) line='none mq-deadline kyber [adios] bfq' ;;
    kyber) line='none mq-deadline [kyber] adios bfq' ;;
    mq-deadline) line='none [mq-deadline] kyber adios bfq' ;;
    none) line='[none] mq-deadline kyber adios bfq' ;;
    *) fail "cannot expose unexpected active scheduler $1" ;;
  esac
  printf '%s\n' "$line" > "$T/block/sda/queue/scheduler"
  printf '%s\n' "$line" > "$T/block/mmcblk0/queue/scheduler"
}
expect_smart() {
  out="$(run_io smart "$1" "$2")" || fail "smart $1 $2 failed: $out"
  printf '%s\n' "$out" | grep -Fq 'io_scheduler|applied|auto|' || fail "smart $1 $2 verdict: $out"
  expect_both "$3"
  [ "$(cat "$T/state/smart.plan")" = "$1 $2" ] || fail "smart plan was not saved for $1 $2"
  # A real sysfs queue keeps its available list after a write. Recreate that readback
  # contract so consecutive scenario changes do not collapse to a one-value fixture.
  expose_both "$3"
}

new_fixture
expect_smart 4 1 adios
expect_smart 3 1 adios
expect_smart 2 1 kyber
expect_smart 1 1 kyber
expect_smart 0 1 mq-deadline
expect_smart 4 0 mq-deadline
expect_smart 0 0 mq-deadline
printf 'none mq-deadline kyber adios [bfq]\n' > "$T/block/sda/queue/scheduler"
printf 'none mq-deadline kyber adios [bfq]\n' > "$T/block/mmcblk0/queue/scheduler"
expect_smart 0 0 none
expect_smart 4 1 adios
out="$(run_io apply)" || fail "generic Smart apply after gaming plan failed: $out"
expect_both adios
[ "$(cat "$T/state/smart.plan")" = '4 1' ] || fail 'generic apply discarded gaming plan'
expose_both adios
expect_smart 2 1 kyber
out="$(run_io apply)" || fail "generic Smart apply after daily plan failed: $out"
expect_both kyber
[ "$(cat "$T/state/smart.plan")" = '2 1' ] || fail 'generic apply discarded daily plan'

new_fixture
printf 'none [mq-deadline] kyber bfq\n' > "$T/block/sda/queue/scheduler"
printf 'none [mq-deadline] kyber bfq\n' > "$T/block/mmcblk0/queue/scheduler"
expect_smart 4 1 kyber
printf 'none [mq-deadline] bfq\n' > "$T/block/sda/queue/scheduler"
printf 'none [mq-deadline] bfq\n' > "$T/block/mmcblk0/queue/scheduler"
expect_smart 2 1 mq-deadline

new_fixture
printf '[bfq]\n' > "$T/block/sda/queue/scheduler"
printf '[bfq]\n' > "$T/block/mmcblk0/queue/scheduler"
for profile in smart balanced performance battery; do
  if ASB_PROFILE="$profile" run_io apply > "$T/out" 2>&1; then fail "$profile Auto selected BFQ"; fi
  grep -Fq 'io_scheduler|not_exposed|auto|' "$T/out" || fail "$profile BFQ-only verdict"
  [ "$(cat "$T/block/sda/queue/scheduler")" = '[bfq]' ] || fail "$profile Auto changed BFQ-only sda"
  [ "$(cat "$T/block/mmcblk0/queue/scheduler")" = '[bfq]' ] || fail "$profile Auto changed BFQ-only mmcblk0"
done
if run_io smart 4 1 > "$T/out" 2>&1; then fail 'scenario Auto selected BFQ'; fi
grep -Fq 'io_scheduler|not_exposed|auto|' "$T/out" || fail 'scenario BFQ-only verdict'
[ ! -e "$T/state/sda.prev" ] && [ ! -e "$T/state/mmcblk0.prev" ] || fail 'failed BFQ-only preflight captured baselines'

new_fixture
printf 'io_scheduler=bfq\n' > "$T/conf"
out="$(run_io smart 4 1)" || fail "explicit Smart BFQ failed: $out"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|applied|bfq|' || fail "explicit BFQ verdict: $out"
expect_both bfq
[ ! -e "$T/state/smart.plan" ] || fail 'manual BFQ created an automatic scenario plan'
printf 'io_scheduler=stock\n' > "$T/conf"
run_io restore >/dev/null || fail 'manual BFQ Stock restore failed'
[ "$(cat "$T/block/sda/queue/scheduler")" = mq-deadline ] || fail 'manual BFQ did not restore sda baseline'
[ "$(cat "$T/block/mmcblk0/queue/scheduler")" = kyber ] || fail 'manual BFQ did not restore mmcblk0 baseline'

new_fixture
expect_smart 4 1 adios
expect_smart 0 1 mq-deadline
printf 'io_scheduler=stock\n' > "$T/conf"
out="$(run_io restore)" || fail "Smart Auto Stock restore failed: $out"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|restored|stock|' || fail "Smart Stock verdict: $out"
[ "$(cat "$T/block/sda/queue/scheduler")" = mq-deadline ] || fail 'Smart Stock did not restore sda baseline'
[ "$(cat "$T/block/mmcblk0/queue/scheduler")" = kyber ] || fail 'Smart Stock did not restore mmcblk0 baseline'
[ ! -e "$T/state/smart.plan" ] || fail 'Stock retained Smart scenario plan'

new_fixture
expect_smart 4 1 adios
if run_io smart 5 1 > "$T/out" 2>&1; then fail 'invalid hint succeeded'; fi
grep -Fq 'error=bad_hint' "$T/out" || fail 'invalid hint verdict'
if run_io smart 4 2 > "$T/out" 2>&1; then fail 'invalid screen succeeded'; fi
grep -Fq 'error=bad_screen' "$T/out" || fail 'invalid screen verdict'
if run_io smart 4 > "$T/out" 2>&1; then fail 'missing screen succeeded'; fi
grep -Fq 'usage: asb_io_scheduler.sh smart HINT SCREEN' "$T/out" || fail 'missing screen usage'
if run_io smart 4 1 extra > "$T/out" 2>&1; then fail 'extra smart argument succeeded'; fi
expect_both adios
[ "$(cat "$T/state/smart.plan")" = '4 1' ] || fail 'invalid command changed Smart plan'

new_fixture
printf 'balanced\n' > "$T/mod/current_profile"
out="$(run_io apply)" || fail "non-Smart static Auto failed: $out"
expect_both mq-deadline
[ ! -e "$T/state/smart.plan" ] || fail 'non-Smart static Auto created scenario plan'
new_fixture
printf 'battery\n' > "$T/mod/current_profile"
out="$(run_io apply)" || fail "Battery static Auto failed: $out"
expect_both none
[ ! -e "$T/state/smart.plan" ] || fail 'Battery static Auto created scenario plan'
new_fixture
printf 'mq-deadline [kyber] adios bfq\n' > "$T/block/sda/queue/scheduler"
printf 'mq-deadline [kyber] adios bfq\n' > "$T/block/mmcblk0/queue/scheduler"
expect_smart 4 0 kyber
printf '[adios] bfq\n' > "$T/block/sda/queue/scheduler"
printf '[adios] bfq\n' > "$T/block/mmcblk0/queue/scheduler"
expect_smart 4 0 adios
echo 'PASS Smart I/O scheduler scenarios: gaming/heavy ADIOS, daily Kyber, idle mq-deadline, screen-off keeps the live scheduler with discovered fallbacks, Battery none, Balanced mq-deadline, manual-only BFQ and exact Stock restore'
)


t_io_scheduler_multidevice_buildfix16() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
IOS="$ROOT/runtime/asb_io_scheduler.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL I/O scheduler multidevice buildfix16: $*" >&2; exit 1; }
mkdir -p "$T/mod"
printf 'smart\n' > "$T/mod/current_profile"
printf 'io_scheduler=auto\n' > "$T/conf"
new_tree() {
  rm -rf "$T/block" "$T/state" "$T/bin"
  mkdir -p "$T/block/sda/queue" "$T/block/mmcblk0/queue" "$T/state"
  printf '0\n' > "$T/block/sda/queue/rotational"
  printf '0\n' > "$T/block/mmcblk0/queue/rotational"
}
run_io() {
  env MODDIR="$T/mod" ASB_CONF="$T/conf" ASB_IO_BLOCK_ROOT="$T/block" \
    ASB_IO_SCHEDULER_STATE="$T/state" sh "$IOS" "$@"
}
active() {
  if grep -Fq '[' "$1"; then sed -n 's/.*\[\([^][]*\)\].*/\1/p' "$1"; else cat "$1"; fi
}
# Different queues can legitimately expose different sets. Auto must choose per queue,
# report mixed live state, and restore different originals rather than require one global name.
new_tree
printf 'none [mq-deadline] adios\n' > "$T/block/sda/queue/scheduler"
printf '[none] mq-deadline\n' > "$T/block/mmcblk0/queue/scheduler"
out="$(run_io smart 4 1)" || fail "partial-exposure Auto failed: $out"
printf '%s\n' "$out" | grep -Fq 'io_scheduler|applied|auto|mixed|' || fail "partial-exposure verdict: $out"
[ "$(active "$T/block/sda/queue/scheduler")" = adios ] || fail 'sda did not use exposed ADIOS'
[ "$(active "$T/block/mmcblk0/queue/scheduler")" = mq-deadline ] || fail 'second queue did not fall back independently'
printf 'io_scheduler=stock\n' > "$T/conf"
out="$(run_io restore)" || fail "partial-exposure Stock failed: $out"
[ "$(active "$T/block/sda/queue/scheduler")" = mq-deadline ] || fail 'sda original not restored'
[ "$(active "$T/block/mmcblk0/queue/scheduler")" = none ] || fail 'mmc original not restored'
[ ! -e "$T/state/smart.plan" ] || fail 'Stock retained partial-exposure Smart plan'
# Minimal kernels exposing only none or only ADIOS still have a bounded automatic result.
for only in none adios; do
  new_tree
  printf '[%s]\n' "$only" > "$T/block/sda/queue/scheduler"
  printf '[%s]\n' "$only" > "$T/block/mmcblk0/queue/scheduler"
  printf 'io_scheduler=auto\n' > "$T/conf"
  out="$(run_io smart 0 1)" || fail "$only-only Auto failed: $out"
  printf '%s\n' "$out" | grep -Fq 'io_scheduler|applied|auto|' || fail "$only-only verdict"
  [ "$(active "$T/block/sda/queue/scheduler")" = "$only" ] || fail "$only-only sda changed unexpectedly"
  [ "$(active "$T/block/mmcblk0/queue/scheduler")" = "$only" ] || fail "$only-only mmc changed unexpectedly"
done
# A failure on the second queue rolls the first queue back to its pre-attempt value.
new_tree
printf 'none [mq-deadline] kyber\n' > "$T/block/sda/queue/scheduler"
rm -f "$T/block/mmcblk0/queue/scheduler"; ln -s /dev/full "$T/block/mmcblk0/queue/scheduler"
mkdir -p "$T/bin"
cat > "$T/bin/cat" <<'MOCK'
#!/bin/sh
case "${1:-}" in
  */mmcblk0/queue/scheduler) printf 'none [mq-deadline] kyber\n' ;;
  *) exec /bin/cat "$@" ;;
esac
MOCK
chmod +x "$T/bin/cat"
printf 'io_scheduler=auto\n' > "$T/conf"
if PATH="$T/bin:$PATH" run_io smart 2 1 > "$T/out" 2>&1; then fail 'second-queue write failure returned success'; fi
grep -Fq 'io_scheduler|write_failed|' "$T/out" || fail "second-queue failure verdict: $(cat "$T/out")"
[ "$(active "$T/block/sda/queue/scheduler")" = mq-deadline ] || fail 'first queue retained a partial Smart apply'
[ ! -e "$T/state/smart.plan" ] || fail 'failed partial apply saved a Smart plan'
[ "$(head -n 1 "$T/state/sda.prev")" = mq-deadline ] || fail 'rollback damaged the persistent sda Stock baseline'
[ "$(head -n 1 "$T/state/mmcblk0.prev")" = mq-deadline ] || fail 'rollback damaged the persistent mmc Stock baseline'
echo 'PASS I/O scheduler multidevice buildfix16: per-queue partial exposure, mixed live state, minimal none/ADIOS kernels, exact per-device Stock and second-write transactional rollback with preserved baselines'
)

t_smart_manual_mglru_ownership() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL Smart manual MGLRU ownership: $*" >&2; exit 1; }
S="$ROOT/runtime/asb_system_tweaks.sh"
D="$ROOT/runtime/smart_dynamic_tune.sh"
python3 - "$S" "$D" <<'PY' || fail 'apply/dynamic ownership branch'
import re,sys
s=open(sys.argv[1]).read(); d=open(sys.argv[2]).read()
m=re.search(r'case "\$\(_cfg mglru_mode\):\$\(cat "\$MODDIR/current_profile"[\s\S]*?esac',s)
assert m,'profile ownership case missing'
b=m.group(0)
smart=re.search(r'smart:smart\)\s+_kc_keys="([^"]+)"',b)
manual=re.search(r'\*\)\s+_kc_keys="([^"]+)"',b)
assert smart and manual,'branch keys missing'
assert 'mglru_mode' not in smart.group(1).split(),'dynamic Smart value would be overwritten by ordinary apply'
assert 'mglru_mode' in manual.group(1).split(),'manual on/off/stock is silently dropped in Smart'
assert 'io_scheduler' in smart.group(1).split() and 'io_scheduler' in manual.group(1).split(),'scheduler no longer applied'
assert 'if [ "$MODE" != manual ] && [ "$(_cfg mglru_mode)" = smart ]; then' in d,'dynamic writer is not limited to mglru_mode=smart'
assert 'if [ "$MODE" != manual ] && [ "$(_cfg io_scheduler)" = auto ]; then' in d,'Smart I/O owner is not limited to Auto and non-manual mode'
assert 'if [ "$_ios_profile" = smart ] && [ -r "$_ios_mod/runtime/asb_io_scheduler.sh" ]; then' in d,'Smart I/O owner is not limited to the active Smart profile'
assert 'sh "$_ios_mod/runtime/asb_io_scheduler.sh" smart "$HINT" "$SCREEN"' in d,'Smart I/O owner does not pass the bounded scenario'
PY
echo 'PASS Smart manual ownership: MGLRU remains explicit; scenario I/O runs only for active Smart + Auto + non-manual and receives HINT/SCREEN through the registered helper'
)

t_profile_details_collector_buildfix26() (
# buildfix26: the active-profile explanation is a read-only projection of trusted profile
# intent plus the apply ledger. Exercise current, legacy and absent-ledger JSON, including
# the per-device I/O readback trailer; never require Android sysfs on the host.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
D="$ROOT/tools/asb_profile_details.sh"
fail() { echo "FAIL profile details collector buildfix26: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/mod/profiles" "$T/state"
cp "$ROOT/profiles/balanced.sh" "$ROOT/profiles/battery.sh" "$T/mod/profiles/"
printf 'smart\n' > "$T/mod/current_profile"
printf '410\n' > "$T/epoch"
cat > "$T/ledger" <<'EOF'
100|profile|apply_begin|balanced|||deferred|old transaction
101|cpu|old_key|1|0|1|applied|old row
200|profile|apply_begin|smart|||deferred|epoch=410
201|cpu|CPU_MIN_LITTLE|300000|0|300000|applied|epoch=410
202|gpu|GPU_MIN_FREQ|0|0||unsupported|not exposed
203|profile|apply_end|smart|||applied|epoch=410 rc=0
204|vm|VM_SWAPPINESS|120|120|120|already_set|dynamic evidence
EOF
run_collector() {
  MODDIR="$T/mod" ASB_CONFIG_STATE="$T/state" ASB_PROFILE_EPOCH_FILE="$T/epoch" \
    ASB_LEDGER="$T/ledger" sh "$D" "$1"
}
run_collector smart > "$T/current.json"
python3 - "$T/current.json" <<'PY' || fail 'current transaction JSON'
import json,sys
p=json.load(open(sys.argv[1]))
assert p['schema']==1 and p['profile']=='smart' and p['intent_base']=='balanced'
assert p['epoch']==410 and len(p['intent'])==75
assert len({x['key'] for x in p['intent']})==75
l=p['ledger']; assert l['scope']=='current_profile_transaction' and l['shown']==3,l
assert [x['key'] for x in l['entries']]==['CPU_MIN_LITTLE','GPU_MIN_FREQ','VM_SWAPPINESS']
assert l['summary']['applied']==1 and l['summary']['already_set']==1 and l['summary']['unsupported']==1
assert all(x['key']!='old_key' for x in l['entries'])
assert isinstance(p['io'],list)
assert all(set(x)=={'device','active','scheduler'} for x in p['io'])
PY
# With no transaction marker the tool explicitly labels the bounded recent history legacy.
grep -v '|profile|apply_begin|' "$T/ledger" > "$T/legacy"
ASB_LEDGER="$T/legacy" MODDIR="$T/mod" ASB_PROFILE_EPOCH_FILE="$T/epoch" sh "$D" balanced > "$T/legacy.json"
python3 - "$T/legacy.json" <<'PY' || fail 'legacy JSON'
import json,sys
p=json.load(open(sys.argv[1])); assert p['profile']=='balanced' and p['intent_base']=='balanced'
assert p['ledger']['scope']=='legacy_recent' and p['ledger']['shown']==4
PY
# A missing ledger is honest unavailable evidence, not a truncated/invalid document.
MODDIR="$T/mod" ASB_CONFIG_STATE="$T/state" ASB_PROFILE_EPOCH_FILE="$T/epoch" \
  ASB_LEDGER="$T/does-not-exist" sh "$D" battery > "$T/missing.json"
python3 - "$T/missing.json" <<'PY' || fail 'absent ledger JSON'
import json,sys
p=json.load(open(sys.argv[1])); l=p['ledger']
assert l['scope']=='unavailable' and l['shown']==0 and l['entries']==[]
assert sum(l['summary'].values())==0 and len(p['intent'])==75 and isinstance(p['io'],list)
PY
if MODDIR="$T/mod" ASB_LEDGER="$T/ledger" sh "$D" stock > "$T/bad" 2>/dev/null; then
  fail 'unsupported profile returned success'
fi
[ "$(cat "$T/bad")" = '{"error":"unsupported_profile"}' ] || fail 'unsupported profile payload'
grep -Fq 'case "$_io_dev" in loop*|ram*|zram*|dm-*) continue ;; esac' "$D" || fail 'virtual block filter missing'
grep -Fq '[ -e "/sys/block/$_io_dev/device" ] || continue' "$D" || fail 'physical block-device gate missing'
grep -Fq '{"device":"%s","active":"%s","scheduler":"%s"}' "$D" || fail 'active/raw scheduler JSON missing'
# Opening the collector must not create state, workers or profile changes.
find "$T/state" -mindepth 1 -print | grep . >/dev/null && fail 'collector created state'
[ "$(cat "$T/mod/current_profile")" = smart ] || fail 'collector changed selected profile'
grep -Eq '(^|[[:space:]])(apply_profile|asb_intent|asb_ledger_note)([[:space:]]|$)' "$D" && fail 'collector gained a writer call'
echo 'PASS profile details collector buildfix26: valid 75-value Smart/Balanced/Battery JSON after ROM-owned DNS retirement, exact transaction and legacy scopes, absent-ledger fallback, physical-device-only active/raw I/O evidence and read-only behavior'
)


t_io_scheduler_ab_runner_buildfix37() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"; U="$ROOT/tools/asb_io_scheduler_ab.sh"
fail(){ echo "FAIL I/O scheduler A/B buildfix37: $*" >&2; exit 1; }
T="$(mktemp -d)"; mkdir -p "$T/block/sda/queue" "$T/block/sda/device" "$T/bin" "$T/data/local/tmp" "$T/state"
printf '0\n' > "$T/block/sda/queue/rotational"
printf 'kyber [adios] mq-deadline bfq none\n' > "$T/block/sda/queue/scheduler"
cat > "$T/bin/fio" <<'EOF'
#!/bin/sh
out=;file=;while [ $# -gt 0 ];do case "$1" in --output)out=$2;shift 2;;--output=*)out=${1#*=};shift;;--filename)file=$2;shift 2;;--filename=*)file=${1#*=};shift;;*)shift;;esac;done
[ -z "${ASB_TEST_FIO_FILES:-}" ] || printf '%s\n' "$file" >> "$ASB_TEST_FIO_FILES"
printf x > "$file"
[ "${ASB_TEST_FIO_SLEEP:-0}" = 0 ] || sleep "$ASB_TEST_FIO_SLEEP"
[ "${ASB_TEST_FIO_FAIL:-0}" != 1 ] || exit 42
cat > "$out" <<'J'
{"jobs":[{"clat_ns":{"percentile":{"50.000000":1000,"95.000000":2000,"99.000000":3000}}}]}
J
EOF
chmod 755 "$T/bin/fio"
# Inject failure in each pre-trap ledger write without changing the queue. The
# new lock is owned by this run and must disappear even if the second write fails.
mkdir -p "$T/failbin"
cat > "$T/failbin/mkdir" <<'EOF'
#!/bin/sh
/bin/mkdir "$@" || exit
ln -s /dev/full "$1/$ASB_TEST_FAIL_LEDGER"
EOF
chmod 755 "$T/failbin/mkdir"
for item in boot_id pid; do
  if PATH="$T/failbin:$T/bin:$PATH" ASB_TEST_FAIL_LEDGER="$item" ASB_IO_BLOCK_ROOT="$T/block" ASB_IO_AB_LOCK="$T/state/pretrap" ASB_IO_AB_TEST_ROOT="$T/data/local/tmp" sh "$U" run --file "$T/data/local/tmp/pretrap.fio" --seconds 2 >"$T/pretrap.out" 2>&1; then fail "$item write failure returned success"; fi
  grep -F 'error=ledger_write_failed' "$T/pretrap.out" >/dev/null || fail "$item failure not reported"
  [ ! -e "$T/state/pretrap" ] || fail "$item failure retained its new lock"
  [ ! -e "$T/data/local/tmp/pretrap.fio" ] || fail "$item failure created a test file"
  [ "$(cat "$T/block/sda/queue/scheduler")" = 'kyber [adios] mq-deadline bfq none' ] || fail "$item failure modified scheduler"
done
# Host-only bounded sysfs emulator. The shipped utility itself has no worker or polling loop.
# buildfix43: a read between the runner's truncate and its write is empty; converting that
# wiped the active marker (CI run 44894672322: "dm-0 restore after fio failure"). Empty reads
# are skipped, and the runner's readback waits longer here than the 200 ms a kernel needs.
( while [ ! -f "$T/stop" ]; do for node in "$T"/block/*/queue/scheduler; do [ -f "$node" ] || continue; v="$(cat "$node")"; [ -n "$v" ] || continue; case "$v" in *\[*) continue;; esac; case "$node" in */dm-0/*) opts='adios none';; *) opts='kyber adios mq-deadline bfq none';; esac; line=''; for s in $opts; do if [ "$s" = "$v" ]; then line="$line [$s]"; else line="$line $s"; fi; done; printf '%s\n' "${line# }" > "$node"; done; sleep 0.01; done ) & wp=$!
trap 'touch "$T/stop"; kill "$wp" 2>/dev/null || true; rm -rf "$T"' EXIT HUP INT TERM
ASB_IO_AB_READBACK_TRIES=500; export ASB_IO_AB_READBACK_TRIES
PATH="$T/bin:$PATH" ASB_IO_BLOCK_ROOT="$T/block" ASB_IO_AB_LOCK="$T/state/lock" sh "$U" status | grep -F 'queue=sda active=adios' >/dev/null || fail 'status evidence'
out="$(PATH="$T/bin:$PATH" ASB_TEST_FIO_FILES="$T/fio.files" ASB_IO_BLOCK_ROOT="$T/block" ASB_IO_AB_LOCK="$T/state/lock" ASB_IO_AB_TEST_ROOT="$T/data/local/tmp" sh "$U" run --file "$T/data/local/tmp/new.fio" --seconds 2 --rounds 1)" || fail "$out"
printf '%s\n' "$out" | grep -F 'scheduler=adios round=1 p50=1000 p95=2000 p99=3000' >/dev/null || fail "latency evidence: $out"
printf '%s\n' "$out" | grep -F 'verdict=complete_no_auto_selection original_schedulers_restored=1' >/dev/null || fail 'auto-selection boundary'
[ "$(cat "$T/block/sda/queue/scheduler")" = 'kyber [adios] mq-deadline bfq none' ] || fail 'baseline not restored'
[ ! -e "$T/data/local/tmp/new.fio" ] && [ ! -d "$T/state/lock" ] || fail 'cleanup failed'
[ "$(wc -l < "$T/fio.files")" = "$(sort -u "$T/fio.files" | wc -l)" ] || fail 'test files reused across schedulers'

printf old > "$T/data/local/tmp/existing"
if PATH="$T/bin:$PATH" ASB_IO_BLOCK_ROOT="$T/block" ASB_IO_AB_LOCK="$T/state/lock2" ASB_IO_AB_TEST_ROOT="$T/data/local/tmp" sh "$U" run --file "$T/data/local/tmp/existing" --seconds 2 >"$T/refused" 2>&1; then fail 'existing file accepted'; fi
grep -F 'error=test_file_must_be_new' "$T/refused" >/dev/null || fail 'unsafe-file refusal'
PATH="$T/bin:$PATH" ASB_TEST_FIO_SLEEP=2 ASB_TEST_FIO_FILES="$T/interrupt.files" ASB_IO_BLOCK_ROOT="$T/block" ASB_IO_AB_LOCK="$T/state/interrupt" ASB_IO_AB_TEST_ROOT="$T/data/local/tmp" sh "$U" run --file "$T/data/local/tmp/interrupted.fio" --seconds 2 --rounds 1 > "$T/interrupt.out" 2>&1 & testpid=$!
for _i in $(seq 1 100); do [ -s "$T/interrupt.files" ] && break; sleep .02; done
[ -s "$T/interrupt.files" ] || fail 'interrupt fixture never started fio'
kill -TERM "$testpid"
if wait "$testpid"; then fail 'interrupted run returned success'; fi
grep -F 'verdict=degraded original_schedulers_restored=1' "$T/interrupt.out" >/dev/null || fail 'interrupted run did not report restored degradation'
[ ! -d "$T/state/interrupt" ] || fail 'interrupted run retained a restored ledger'
mkdir -p "$T/block/dm-0/queue" "$T/block/dm-0/device"
printf '0\n' > "$T/block/dm-0/queue/rotational"
printf 'adios [none]\n' > "$T/block/dm-0/queue/scheduler"
if out="$(PATH="$T/bin:$PATH" ASB_TEST_FIO_FAIL=1 ASB_IO_BLOCK_ROOT="$T/block" ASB_IO_AB_LOCK="$T/state/lock3" ASB_IO_AB_TEST_ROOT="$T/data/local/tmp" sh "$U" run --file "$T/data/local/tmp/partial.fio" --seconds 2 --rounds 1)"; then fail "fio failure returned success"; fi
printf '%s\n' "$out" | grep -F 'verdict=degraded original_schedulers_restored=1' >/dev/null || fail "fio failure verdict: $out"
printf '%s\n' "$out" | grep -F 'skip scheduler=kyber reason=not_exposed_on_every_queue' >/dev/null || fail 'partial exposure was not excluded'
printf '%s\n' "$out" | grep -F 'scheduler=adios round=1 verdict=fio_failed' >/dev/null || fail 'fio failure not reported'
printf '%s\n' "$out" | grep -F 'scheduler=none round=1 verdict=fio_failed' >/dev/null || fail 'common scheduler missing'
printf '%s\n' "$out" | grep -F 'scheduler=kyber round=1' >/dev/null && fail 'partial scheduler ran'
[ "$(cat "$T/block/sda/queue/scheduler")" = 'kyber [adios] mq-deadline bfq none' ] || fail 'sda restore after fio failure'
[ "$(cat "$T/block/dm-0/queue/scheduler")" = 'adios [none]' ] || fail 'dm-0 restore after fio failure'
[ ! -e "$T/data/local/tmp/partial.fio" ] && [ ! -d "$T/state/lock3" ] || fail 'failure cleanup'
mkdir "$T/state/failed-restore"
printf '%s\n' "$(cat /proc/sys/kernel/random/boot_id)" > "$T/state/failed-restore/boot_id"
printf '99999999\n' > "$T/state/failed-restore/pid"
printf 'adios\n' > "$T/state/failed-restore/sdb.orig"
printf 'ready\n' > "$T/state/failed-restore/ready"
if ASB_IO_BLOCK_ROOT="$T/block" ASB_IO_AB_LOCK="$T/state/failed-restore" ASB_IO_AB_READBACK_TRIES=1 sh "$U" recover > "$T/recover.out" 2>&1; then fail 'missing queue restore reported success'; fi
[ -f "$T/state/failed-restore/sdb.orig" ] || fail 'failed restore removed baseline'
grep -F 'recovery_ledger_retained=1' "$T/recover.out" >/dev/null || fail 'failed restore evidence missing'
mkdir -p "$T/isolated/sdb/queue"
printf '[none] adios\n' > "$T/isolated/sdb/queue/scheduler"
if ASB_IO_BLOCK_ROOT="$T/isolated" ASB_IO_AB_LOCK="$T/state/failed-restore" ASB_IO_AB_READBACK_TRIES=1 sh "$U" recover > "$T/mismatch.out" 2>&1; then fail 'readback mismatch reported success'; fi
[ -f "$T/state/failed-restore/sdb.orig" ] || fail 'readback mismatch removed baseline'
grep -F 'restore_failed queue=sdb' "$T/mismatch.out" >/dev/null || fail 'readback mismatch was not reported'
printf 'different-boot\n' > "$T/state/failed-restore/boot_id"
if ASB_IO_BLOCK_ROOT="$T/isolated" ASB_IO_AB_LOCK="$T/state/failed-restore" sh "$U" recover > "$T/boot.out" 2>&1; then fail 'old boot ledger accepted'; fi
grep -F 'error=boot_identity_mismatch' "$T/boot.out" >/dev/null || fail 'boot mismatch not reported'
mkdir "$T/state/busy"
if PATH="$T/bin:$PATH" ASB_IO_BLOCK_ROOT="$T/block" ASB_IO_AB_LOCK="$T/state/busy" ASB_IO_AB_TEST_ROOT="$T/data/local/tmp" sh "$U" run --file "$T/data/local/tmp/busy.fio" --seconds 2 >"$T/busy.out" 2>&1; then fail 'busy lock accepted'; fi
grep -F 'error=busy' "$T/busy.out" >/dev/null || fail 'busy error missing'
[ "$(cat "$T/block/dm-0/queue/scheduler")" = 'adios [none]' ] || fail 'busy path changed scheduler'
echo 'PASS I/O scheduler A/B buildfix37: physical/common exposure, interleaved fio percentiles, new-file-only safety, no winner, fio/busy failures and exact sda/dm-0 baseline restoration'
)

t_device_db_runtime() (
  # The model-code table names every OnePlus the owner listed and the MediaTek and tablet
  # lines, and the installer no longer treats the Chinese OnePlus 13 (PJZ110) as a OnePlus 15.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL device db: $*" >&2; exit 1; }
  db="$ROOT/runtime/asb_device_db.sh"
  chk() { out="$(sh "$db" model "$1")" || fail "$1 unknown"; case "$out" in ("name=$2 "*) ;; (*) fail "$1 -> $out (want $2)" ;; esac; }
  chk OPD2403 'OnePlus Pad 2 (2024)'; chk CPH2723 'OnePlus 13s'; chk CPH2609 'OnePlus 12R'
  chk CPH2955 'OnePlus N6'; chk CPH2663 'OnePlus Nord 4'; chk CPH2449 'OnePlus 11'
  chk CPH2709 'OnePlus Nord 5'; chk CPH2645 'OnePlus 13R'; chk CPH2653 'OnePlus 13'
  chk PKX110 'OnePlus 13T'; chk PKR110 'OnePlus Ace 5 Pro'; chk OPD2413 'OnePlus Pad 2 Pro'
  chk OPD2415 'OnePlus Pad 3'; chk PLC110 'OnePlus Ace 5 Ultra'; chk PLQ110 'OnePlus Ace 6'
  chk PLF110 'OnePlus Ace 5 Race'; chk CPH2719 'OnePlus Nord CE 5'; chk CPH2745 'OnePlus 15'
  chk pjz110 'OnePlus 13'; chk CPH2551 'OnePlus Open'
  sh "$db" model OPD2415 | grep -q 'form=tablet' || fail 'Pad 3 is not a tablet'
  sh "$db" model ZZZ999 >/dev/null && fail 'an unknown code matched'
  sh "$db" soc canoe | grep -q 'soc_name=Snapdragon 8 Elite Gen 5 soc_vendor=Qualcomm soc_class=flagship' || fail 'canoe'
  sh "$db" soc MT6991 | grep -q 'soc_vendor=MediaTek soc_class=flagship' || fail 'MT6991'
  sh "$db" soc SM7675 | grep -q 'soc_class=upper_mid' || fail 'SM7675'
  sh "$db" soc exynos >/dev/null && fail 'a non-OnePlus chip matched'
  if grep -n 'pjz110' "$ROOT/common/install.sh" | grep -q 'ASB_IS_OP15\|op611fl1'; then fail 'PJZ110 still selects the OnePlus 15 overlay'; fi
  grep -q '"pjz110"' "$ROOT/common/install.sh" || fail 'PJZ110 is not a OnePlus 13'
  grep -q 'asb_db_model "$ASB_MODEL_RAW"' "$ROOT/common/install.sh" || fail 'installer does not use the table'
  grep -q 'asb_device_db.sh' "$ROOT/tools/asb_device_info.sh" || fail 'device page does not use the table'
  echo 'PASS device db: listed OnePlus models, tablets and MediaTek chips resolve; PJZ110 is a OnePlus 13'
)

t_bt_ldac_quality_runtime() (
  # LDAC quality: Auto stops and removes the helper; a fixed value needs the dex helper and
  # refuses cleanly without it; the helper only acts on LDAC and reads the value back.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL bt ldac quality: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/m/config" "$T/m/bin" "$T/s"
  sc="$ROOT/runtime/asb_bt_codec.sh"
  printf 'bt_ldac_quality=auto\n' > "$T/m/config/governor.conf"
  MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" apply | grep -qx 'result=stock' || fail 'auto is not stock'
  printf 'bt_ldac_quality=990\n' > "$T/m/config/governor.conf"
  out="$(MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" apply || true)"
  case "$out" in (*result=unavailable*reason=no_helper*) ;; (*) fail "no helper: $out" ;; esac
  MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" status | grep -qx 'want=990' || fail 'status want'
  printf 'bt_ldac_quality=bogus\n' > "$T/m/config/governor.conf"
  MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" status | grep -qx 'want=auto' || fail 'bad value is not auto'
  printf 'bt_ldac_quality=auto\nbt_ldac_rate=96\n' > "$T/m/config/governor.conf"
  out="$(MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" apply || true)"
  case "$out" in (*result=unavailable*reason=no_helper*) ;; (*) fail "a fixed rate alone does not start the helper: $out" ;; esac
  MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" status | grep -qx 'want_rate=96' || fail 'status rate'
  printf 'bt_ldac_rate=384\n' > "$T/m/config/governor.conf"
  MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" status | grep -qx 'want_rate=auto' || fail 'bad rate is not auto'
  j="$ROOT/src/btcodec/asb/BtCodec.java"
  grep -q 'SOURCE_CODEC_TYPE_LDAC' "$j" && grep -q 'getCodecSpecific1' "$j" || fail 'helper does not check LDAC/read back'
  # V66 test31: rates come from the headset's selectable list, every write is read back, and an
  # unreadable list never leads to a rate write (the JVM scenarios in t_bt_codec_attempts_runtime).
  grep -q 'getCodecsSelectableCapabilities' "$j" && grep -qF 'if (readQ == sentQ && readR == sentR)' "$j" || fail 'rate not checked against the headset or read back'
  grep -qF 'if (sel < 0) { rPre = "caps_unknown"; l.add(cur); return l; }' "$j" || fail 'unreadable headset capabilities still lead to a rate write'
  sed -n '/private static void state(String s, String extra)/,/^    }/p' "$j" | grep -q 'renameTo' || fail 'the helper state file is still truncated in place (a concurrent status read sees it empty)'
  grep -q 'getField("SOURCE_CODEC_TYPE_LDAC")' "$j" && grep -q 'n.contains("LDAC")' "$j" || fail 'LDAC found by a hard-coded number only (OPlus LHDC builds renumber codecs)'
  grep -qF 'if (wantRate == R_MAX && !hiRes) { rPre = "not_applicable"' "$j" || fail 'Maximum reaches codecs other than LDAC/LHDC'
  # V66 test30: the LDAC choice is applied to LHDC in its own codecSpecific1 format, and only
  # where the link already reports it that way; any other encoding is named and left alone.
  grep -qF 'else qPre = "encoding_unknown";' "$j" || fail 'an LHDC link in an unknown quality format is not named'
  grep -qF '(ldac || isLhdc(cfg) ? String.valueOf(num(cfg, "getCodecSpecific1"))' "$j" || fail 'the LHDC quality is not shown in the helper status'
  grep -q 'state("failed"' "$j" || fail 'a helper that dies at start leaves no trace'
  grep -q 'invoke(ctx, "bluetooth")' "$j" || fail 'the adapter still comes only from getDefaultAdapter (null in app_process on Android 16+)'
  grep -q 'state("waiting"' "$j" && grep -q 'handler.postDelayed(() -> start(ctx)' "$j" || fail 'a watcher exits when Bluetooth is not up yet instead of waiting'
  grep -q 'asb_bt_codec.sh" apply >/dev/null' "$ROOT/service.sh" || fail 'a dead helper is never restarted'
  grep -q 'setBluetoothServiceManager' "$j" && grep -q 'ensureServiceManager();' "$j" || fail 'app_process never gets the Bluetooth binder, so the adapter stays null on Android 13+'
  grep -q '"no_adapter" + (adapterWhy' "$j" || fail 'a missing adapter does not say why'
  grep -qF 'grep -q asb_btcodec "/proc/$_bt_p/cmdline"' "$ROOT/service.sh" || fail 'the 5-minute pass starts a shell and reads the config even while the helper runs'
  # V66 test30: the steady cadence is unchanged (30 min only once broadcasts are proven to
  # arrive; otherwise 2 min with a headset, 5 min without, uptime only); a registration that is
  # accepted but never delivers no longer leaves a post-boot connection unchecked for 30 min.
  # V66 test31: no recurring tick at all - one check after a write, follow-ups after an event,
  # a bounded fallback only while no event source can tell a connection.
  ! grep -qE '1800000|activeCodec\(\) != null \? 120000' "$ROOT/src/btcodec/asb/BtCodec.java" || fail 'the helper still has a recurring cadence'
  grep -qF 'static final int FALLBACK_MAX = 6;' "$ROOT/src/btcodec/asb/BtCodec.java" && grep -qF 'recurring_tick_scheduled=no' "$ROOT/src/btcodec/asb/BtCodec.java" || fail 'fallback not bounded'
  grep -qF 'eventsSeen = true;' "$ROOT/src/btcodec/asb/BtCodec.java" && grep -qF 'if (followUp) followups = 3;' "$ROOT/src/btcodec/asb/BtCodec.java" || fail 'a received broadcast does not prove delivery or start the bounded follow-ups'
  # The real helper in a JVM over android.* stubs: the delays its Handler is given.
  if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
    J="$T/j"; mkdir -p "$J/src/asb"
    sh "$ROOT/tests/fixtures/btcodec/android_stubs.sh" "$J/src"
    cat > "$J/src/asb/Cadence.java" <<'X'
package asb;
import java.lang.reflect.*;
public final class Cadence {
    static Field f(String n) throws Exception { Field x = BtCodec.class.getDeclaredField(n); x.setAccessible(true); return x; }
    static long tick() throws Exception {
        android.os.Handler.delays.clear();
        Method t = BtCodec.class.getDeclaredMethod("tick"); t.setAccessible(true); t.invoke(null);
        return android.os.Handler.delays.isEmpty() ? -1 : android.os.Handler.delays.get(android.os.Handler.delays.size() - 1);
    }
    public static void main(String[] a) throws Exception {
        f("handler").set(null, new android.os.Handler(null));
        f("events").setBoolean(null, true);
        StringBuilder o = new StringBuilder();
        o.append(tick());                                  // registered, nothing received yet, no headset: bounded fallback
        f("eventsSeen").setBoolean(null, true); f("followups").setInt(null, 3);   // what an event sets
        for (int i = 0; i < 3; i++) o.append(' ').append(tick());
        f("devCb").setBoolean(null, true); o.append(' ').append(tick());          // a device callback tells connections: nothing
        f("devCb").setBoolean(null, false); f("events").setBoolean(null, false);
        for (int i = 0; i < 6; i++) o.append(' ').append(tick());                 // no source at all: the rest of the 6, then nothing
        Method lq = BtCodec.class.getDeclaredMethod("lhdcQuality", long.class, long.class); lq.setAccessible(true);
        o.append(" |");
        long[][] c = { {1000, 0x8009}, {1001, 0x8009}, {1002, 0x8009}, {1003, 0x8007}, {1000, 0x18009}, {1000, 0x9}, {1000, 0x800A}, {1000, -1}, {0, 0x8009} };
        for (long[] x : c) o.append(' ').append(Long.toHexString((Long) lq.invoke(null, x[0], x[1])));
        System.out.println(o);
    }
}
X
    if javac --release 8 -nowarn -d "$J/c" $(find "$J/src" -name '*.java') "$ROOT/src/btcodec/asb/BtCodec.java" 2>"$J/err"; then
      got="$(java -cp "$J/c" asb.Cadence 2>/dev/null)"
      [ "$got" = '300000 5000 15000 45000 -1 300000 300000 300000 300000 300000 -1 | 8007 8006 8005 8009 18007 ffffffffffffffff ffffffffffffffff ffffffffffffffff ffffffffffffffff' ] || fail "watcher cadence / LHDC mapping: $got"
    else
      cat "$J/err" >&2; fail 'BtCodec.java does not compile'
    fi
  fi
  grep -q 'bt_ldac_rate=auto' "$ROOT/config/governor.conf" || fail 'rate default missing'
  grep -q '^bt_ldac_rate|' "$ROOT/config/key_ownership.tsv" || fail 'rate ownership missing'
  grep -q 'bt_ldac_(quality|rate)=' "$ROOT/service.sh" || fail 'boot does not start the helper for a fixed rate'
  grep -q 'bt_ldac_quality=auto' "$ROOT/config/governor.conf" || fail 'default missing'
  grep -q '^bt_ldac_quality|' "$ROOT/config/key_ownership.tsv" || fail 'ownership missing'
  grep -q 'asb_bt_codec.sh" stop' "$ROOT/uninstall.sh" || fail 'uninstall does not stop the helper'
  echo 'PASS bt ldac quality: auto removes the helper, a fixed value needs it, LDAC and known-format LHDC with read-back'
)

t_bt_codec_attempts_runtime() (
  # V66 test31: the real BtCodec over a simulated A2DP stack (tests/fixtures/btcodec/BtSim.java):
  # per-axis requested/candidate/sent/readback/verdict, bounded writes, Maximum supported,
  # stale readbacks, reconnects, codec/device changes and outside changes. One JVM per scenario.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL bt codec attempts: $*" >&2; exit 1; }
  if ! command -v javac >/dev/null 2>&1 || ! command -v java >/dev/null 2>&1; then echo 'SKIP bt codec attempts: no JDK'; exit 0; fi
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/src/asb" "$T/c"
  sh "$ROOT/tests/fixtures/btcodec/android_stubs.sh" "$T/src"
  cp "$ROOT/tests/fixtures/btcodec/BtSim.java" "$T/src/asb/"
  javac --release 8 -nowarn -d "$T/c" $(find "$T/src" -name '*.java') "$ROOT/src/btcodec/asb/BtCodec.java" 2>"$T/err" || { cat "$T/err" >&2; fail 'does not compile'; }
  for sc in F01_stack_keeps_0x8009 F01_stack_accepts_0x8007 F02_max_48_to_192 F02_max_192_not_kept F02_max_nothing_kept \
            F03_only_48 F03_48_96 F03_manual_192_not_offered F03_caps_unreadable F03_caps_empty F03_caps_change_after_reconnect \
            F04_ldac_values F04_ldac_max F04_lhdc_unknown_format F05_rate_only F05_quality_only F05_both_ignored F05_already_active \
            F06_codec_switch_while_pending F06_device_change F06_late_readback F06_external_override F06_disconnect \
            F06_second_watcher F06_api_not_exposed F06_refused F06_aac_untouched \
            F17_field_high_to_abr_192 F18_high_already_active F05_foreign_caps F09_event_storm F08_reconnect_scope \
            F19_reject_only_high_192 F20_high_192_accepted_then_reverted F21_three_rates_budget F22_manual_high_192_not_kept \
            F23_ldac_joint_rejection F24_reconnect_without_broadcasts \
            E01_healthy_idle_queue_empty E02_nominal_192_playback_rearm E03_max_nominal_best_rearm E04_boot_write_then_playback \
            E05_write_during_playback_no_rearm E06_no_96_no_rearm E07_rearm_interrupted E08_fallback_bounded_no_device \
            E09_device_callback_connection E10_playback_storm E11_rearm_then_outside_changes E12_rearm_budget \
            E13_rearm_intermediate_refused E14_disconnect_pending_followups E15_playback_stop_published \
            E16_rearm_again_after_call E17_calls_bounded_by_budget E18_call_before_any_activation E19_rearm_dwells_at_96 E20_final_rate_from_audio_device E21_lower_quality_192_rearm \
            E22_own_reopen_is_not_a_connection E23_real_disconnect_in_the_echo_window \
            S01_as_shell_drops_to_2000 S02_as_shell_refused_runs_nothing \
            A01_later_player_is_told_the_codec A02_announce_waits_for_the_helpers_own_writes \
            A03_announce_is_rate_limited_and_not_for_an_unkept_pair A04_announce_refused_rearms_for_the_new_player \
            A05_announce_answered_by_a_reopen_turns_itself_off \
            N01_first_start_on_192_link_writes_nothing N02_boot_write_then_first_start_no_second_write \
            G01_ldac_index_encoding G02_max_guard_after_drop G03_fixed_990_no_guard G04_drop_without_top_no_guard \
            G05_device_change_not_a_drop G06_stack_restart_at_990 G07_stack_restart_without_top; do
    out="$(java -cp "$T/c" asb.BtSim "$sc" 2>&1 | grep -v '^Picked up')" || fail "$out"
    [ "$out" = "ok $sc" ] || fail "$out"
  done
  # The scenarios must fail on the defects they guard (mutations of a temporary copy only):
  # V66 test31: H - a recurring 30-minute tick restored, I - a rearm on every playback start,
  # J - an unbounded fallback. V66 test32: K - the LDAC 0-3 index read raw, L - no link guard.
  # A - the old removeCallbacksAndMessages(null) that dropped a pending readback,
  # B - a degraded Maximum reported as a full one, C - no bound on writes per profile.
  mkdir -p "$T/m"
  # V66 test30r: D - the old silent cap on profiles, E - a write that changes bit depth and
  # channel mode, F - the High candidate swapped for the link's current ABR before the first write,
  # G - the stale-readback guard removed.
  # Field 03.12 (test42): O - the output re-opening after ASB's own write read as a new connection.
  # Field 03.12 (test43): P - a player that joins later is not told the codec, Q - the announce
  # does not wait for the helper's own rearm (the intermediate rate goes out), R - no rate limit,
  # S - an output re-open in answer to the announce read as a new connection.
  # Field 03.12 (test46 fade log): T/U - the first music start rearms 96 -> 192 on a link already at 192 kHz.
  # test43: V - LHDC ABR under Maximum graded as a degraded Maximum again, W - LDAC adaptive (1003,
  # tops out at 990) counted as the maximum too. B now proves itself on the foreign-caps rate case.
  for mut in A:F06_late_readback B:F05_foreign_caps C:F01_stack_keeps_0x8009 D:F21_three_rates_budget \
             E:F02_max_48_to_192 F:F19_reject_only_high_192 G:F06_late_readback \
             H:E01_healthy_idle_queue_empty I:E02_nominal_192_playback_rearm J:E08_fallback_bounded_no_device \
             K:G01_ldac_index_encoding L:G02_max_guard_after_drop M:E16_rearm_again_after_call N:E21_lower_quality_192_rearm \
             O:E22_own_reopen_is_not_a_connection P:A01_later_player_is_told_the_codec Q:A02_announce_waits_for_the_helpers_own_writes \
             R:A03_announce_is_rate_limited_and_not_for_an_unkept_pair S:A05_announce_answered_by_a_reopen_turns_itself_off \
             T:N01_first_start_on_192_link_writes_nothing U:N02_boot_write_then_first_start_no_second_write \
             V:F17_field_high_to_abr_192 W:F23_ldac_joint_rejection; do
    m="${mut%%:*}"; sc="${mut#*:}"
    cp "$ROOT/src/btcodec/asb/BtCodec.java" "$T/m/BtCodec.java"
    case "$m" in
      A) sed -i 's/handler.removeCallbacks(TICK);/handler.removeCallbacksAndMessages(null);/' "$T/m/BtCodec.java" ;;
      B) sed -i 's/        if ("0".equals(q) || "0".equals(r)) return "partial";//' "$T/m/BtCodec.java" ;;
      C) sed -i 's/if (profWrites >= perProfile) {/if (false) {/' "$T/m/BtCodec.java" ;;
      D) sed -i 's/for (long r : rs) for (long q : qs) profiles.add(new Profile(q, r));/for (long r : rs) for (long q : qs) if (profiles.size() < 4) profiles.add(new Profile(q, r));/' "$T/m/BtCodec.java" ;;
      E) sed -i 's/rate, bits, ch, cs1, c2, c3, c4);/rate, 4, 1, cs1, c2, c3, c4);/' "$T/m/BtCodec.java" ;;
      F) sed -i 's/        long best = want == Q_MAX ? (linkGuard ? 1003 : 1000) : want;/        long best = want == Q_MAX \&\& lhdc ? (cur \& 0xFF) : want == Q_MAX ? (linkGuard ? 1003 : 1000) : want;/' "$T/m/BtCodec.java" ;;
      G) sed -i 's/        if (myAttempt != attempt || mySeq != writeSeq) { stale++; return; }/        if (false) { stale++; return; }/' "$T/m/BtCodec.java" ;;
      H) sed -i 's/        if (next >= 0) { handler.removeCallbacks(TICK); handler.postDelayed(TICK, next); tickPending = true; trigger = why; }/        if (next < 0) next = 1800000; if (next >= 0) { handler.removeCallbacks(TICK); handler.postDelayed(TICK, next); tickPending = true; trigger = why; }/' "$T/m/BtCodec.java" ;;
      I) sed -i 's/        if (exit || !playbackActive || activatedInPlayback || rearmCount >= rearmAllowed || p.r != 0x20) return false;/        if (exit || !playbackActive || p.r != 0x20) return false;/' "$T/m/BtCodec.java" ;;
      M) sed -i 's/            rearmAllowed = rearmCount + 1;/            /' "$T/m/BtCodec.java" ;;
      J) sed -i 's/        else if (fallbackCount < FALLBACK_MAX \&\& /        else if (true \&\& /' "$T/m/BtCodec.java" ;;
      K) sed -i 's/        if (v >= 1 \&\& v <= 3) { ldacIndexEnc = true; return 1000 + v; }//' "$T/m/BtCodec.java" ;;
      L) sed -i 's/(linkGuard ? 1003 : 1000)/1000/' "$T/m/BtCodec.java" ;;
      N) sed -i 's/        if (!(wantRate == 0x20 || wantRate == R_MAX)) return false;/        if (!(wantRate == 0x20 || (wantRate == R_MAX \&\& prof == 0))) return false;/' "$T/m/BtCodec.java" ;;
      O) sed -i 's/        if (ownEcho()) { evEcho++;/        if (false) { evEcho++;/' "$T/m/BtCodec.java" ;;
      P) sed -i 's/        if (fresh) announceSoon(ANNOUNCE_DELAY_MS);/        if (false) announceSoon(ANNOUNCE_DELAY_MS);/; s/event("playback", false, DEBOUNCE_MS); announceSoon(ANNOUNCE_DELAY_MS); }/event("playback", false, DEBOUNCE_MS); }/' "$T/m/BtCodec.java" ;;
      Q) sed -i 's/        boolean settled = !awaiting \&\& !rearmBusy \&\& !ctxLost \&\& ctxDev != null \&\& terminal != null \&\& kept(terminal);/        boolean settled = ctxDev != null;/' "$T/m/BtCodec.java" ;;
      S) sed -i 's/        if (announceEcho(added)) { evEcho++; republish(); return; }//' "$T/m/BtCodec.java" ;;
      R) sed -i 's/announceAt >= 0 \&\& now - announceAt < ANNOUNCE_GAP_MS ? ANNOUNCE_GAP_MS - (now - announceAt) : 0;/0;/' "$T/m/BtCodec.java" ;;
      V) sed -i 's/        return qLhdcMax \&\& want == Q_MAX/        return false \&\& want == Q_MAX/' "$T/m/BtCodec.java" ;;
      W) sed -i 's/(read \& 0xFF00L) == LHDC_MAGIC \&\& (read \& 0xFFL) == 9;/(read \& 0xFFL) == 9 || read == 1003;/' "$T/m/BtCodec.java" ;;
      T|U) sed -i 's/    static boolean rearmOnStart = false;/    static boolean rearmOnStart = true;/' "$T/m/BtCodec.java" ;;
    esac
    ! cmp -s "$T/m/BtCodec.java" "$ROOT/src/btcodec/asb/BtCodec.java" || fail "mutation $m no longer applies"
    rm -rf "$T/mc"; mkdir "$T/mc"
    javac --release 8 -nowarn -d "$T/mc" $(find "$T/src" -name '*.java') "$T/m/BtCodec.java" 2>/dev/null || fail "mutation $m does not compile"
    out="$(timeout 60 java -cp "$T/mc" asb.BtSim "$sc" 2>/dev/null | head -n 1 || true)"
    [ "$out" != "ok $sc" ] || fail "mutation $m is not caught by $sc"
  done
  rc=0; out="$(java -cp "$T/c" asb.BtSim once_not_kept 2>/dev/null)" || rc=$?
  [ "$rc" = 7 ] && printf '%s\n' "$out" | grep -qx 'result=not_kept' && printf '%s\n' "$out" | grep -qx 'q_readback=32777' || fail "one-shot verdict: rc=$rc $out"
  # The shell side: Maximum starts the helper, one-shot never races a running watcher.
  sc="$ROOT/runtime/asb_bt_codec.sh"; mkdir -p "$T/m/config" "$T/s"
  printf 'bt_ldac_quality=max\nbt_ldac_rate=max\n' > "$T/m/config/governor.conf"
  MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" status | grep -qx 'want=max' || fail 'max quality is not read'
  MODDIR="$T/m" ASB_CONFIG_STATE="$T/s" sh "$sc" status | grep -qx 'want_rate=max' || fail 'max rate is not read'
  grep -q "bt_ldac_(quality|rate)=" "$ROOT/service.sh" && grep -q 'max|990|660|330|abr|44|48|88|96|192' "$ROOT/service.sh" || fail 'boot does not start the helper for Maximum'
  grep -q 'result=busy' "$sc" || fail 'a one-shot apply can still race the watcher'
  echo 'PASS bt codec attempts: 70 JVM scenarios on the real helper (field 03.12 test46 fade log: a first music start on a link already at 192 kHz or written before the music makes no 96->192 rearm - no stream restart, the player is told by the announce, mutations T U caught; the rearm mechanics below are opted in; field 03.12 test43: a player that starts or joins after the codec write is told the stack'"'"'s current status with the stack'"'"'s own broadcast - no codec write, after the helper'"'"'s own rearm, rate limited, nothing for an unkept pair or during a call, a refused send falls back to the bounded rearm, an output re-open in answer to it is not a connection and the second one turns the announce off; mutations P Q R S caught; as-shell for the log sender: one command as uid 2000 with its output and exit code, nothing run when the uid does not change; field 03.12: the A2DP output re-opening after its own codec write is not a new connection - one rearm, no 96/192 loop; a real disconnect in that window still is; mutation O caught; test40: a kept lower-quality pair at 192 kHz rearms once per connection, mutation N caught; a playback stop is published at once without a write, ledger line or callback; V66 test32: LDAC quality read in the 0-3 index form matched without a rewrite loop, Maximum goes adaptive after a drop of the link that held 990, a fixed 990 is kept, no guard without the top quality or on a device change; 2 more mutations caught; V66 test31: healthy idle schedules nothing, one 96->192 activation rearm per connection when playback starts on a link already at 192 or written before playback, none on a write during playback, none without 96 kHz, interrupted rearm dropped, bounded fallback only without an event source, audio-device callback connection, playback storm, budget, conflict), 10 mutations caught; test43: LHDC ABR kept under Maximum is the adaptive top (grade full, verdict adaptive_max) while LDAC adaptive stays partial, mutations V W caught; earlier: (field High->ABR at 192 kHz = partial until test43; High+192 refused alone -> ABR+192 reported as a fallback with High+96 untested; 48 kHz kept in the model; fixed High+192 never falls back; LDAC matrix), 7 mutations caught, one-shot verdict, Maximum wiring'
)

t_bt_diag_grade_runtime() (
  # V66 test31: asbdiag judges the codec preference by the helper's aggregate grade. The owner's
  # V66-test30 session (rate 192 kHz kept, quality High asked but ABR kept, retained_lower) was
  # printed as "[PASS] codec preference read back as targeted ... live: held"; it is DEGRADED
  # now - not PASS, not FAIL - and the full case stays PASS. The real block of tools/asb_diag.sh
  # runs over a stub helper.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL bt diag grade: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/m/runtime"
  sed -n '/_bts="$(MODDIR="$MODDIR" sh "$MODDIR\/runtime\/asb_bt_codec.sh" status probe/,/^  \[ -z "\$_btpb" \]/p' "$ROOT/tools/asb_diag.sh" > "$T/block.sh"
  [ "$(wc -l < "$T/block.sh")" -gt 10 ] || fail 'diag block not found'
  run() {  # fixture lines
    printf '#!/bin/sh\ncat "%s/fix"\n' "$T" > "$T/m/runtime/asb_bt_codec.sh"; printf '%s\n' "$@" > "$T/fix"
    MODDIR="$T/m" sh -c '
      P() { printf "%s\n" "$1"; }; V() { printf "V|%s|%s|%s|%s\n" "$1" "$2" "$3" "${4:-eq}"; }
      DEG() { printf "DEG|%s|%s|%s|%s\n" "$1" "$2" "$3" "$4"; }
      . "$1"' x "$T/block.sh"
  }
  field="$(run watch=1 live_outcome=retained_lower live_grade=partial live_q_verdict=kept_current live_q_candidate=32775 live_q_readback=32777 \
    live_r_verdict=applied live_r_candidate=192000 live_r_readback=192000)"
  printf '%s\n' "$field" | grep -q '^DEG|codec preference held only in part (retained_lower): quality kept_current (candidate 32775, read back 32777) / rate applied (candidate 192000, read back 192000)|full|partial|bt_codec$' \
    || fail "field case: $field"
  printf '%s\n' "$field" | grep -q '^V|codec preference' && fail "the field case still gives a PASS/FAIL check: $field"
  full="$(run watch=1 live_outcome=retained live_grade=full live_q_verdict=applied live_r_verdict=applied)"
  printf '%s\n' "$full" | grep -q '^V|codec preference read back as the best candidate on every requested axis (nominal Bluetooth codec pair; final A2DP stage separate)|full|full|eq$' || fail "full case: $full"
  old="$(run watch=1 live_outcome=retained_lower)"
  printf '%s\n' "$old" | grep -q '^DEG|' || fail "an older helper without a grade still passes a lower result: $old"
  bad="$(run watch=1 live_outcome=not_kept live_grade=failed)"
  printf '%s\n' "$bad" | grep -q '^V|codec preference read back as targeted: .*|full|not_kept|eq$' || fail "failed case: $bad"
  pairs="$(run watch=1 live_outcome=applied_lower live_grade=partial live_pair_best=32775@192000 live_pair_final=32777@192000 live_pairs_failed=32775@192000 \
    live_pairs_untested=32775@96000,32777@96000 live_fallback_policy=rate_first live_joint_caps=not_exposed)"
  printf '%s\n' "$pairs" | grep -qx '  \[INFO\] codec pairs (quality@rate): best 32775@192000, kept 32777@192000, did not hold 32775@192000, not tried 32775@96000,32777@96000, fallback rate_first, supported pairs not_exposed' \
    || fail "pairs line: $pairs"
  none="$(run watch=1)"
  printf '%s\n' "$none" | grep -q '^V|codec preference read back (no attempt yet, grade none: not a verdict)|full||has$' || fail "no attempt: $none"
  grep -q 'DEGRADED=%s' "$ROOT/tools/asb_diag.sh" && cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'totals line or asbdiag copy'
  echo 'PASS bt diag grade: the field High->ABR + 192 kHz session is DEGRADED (not PASS/FAIL), full stays PASS, failed stays FAIL, no attempt is N/A'
)

t_component_state_class_only() (
  # Android lists disabled/enabled components by class name only; the package/Class form used
  # by tests must keep working too. A disable used to read back "not enforced" on phones.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL component state: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  sed -n '/^_wl_svc_state()/,/^}/p' "$ROOT/runtime/asb_wakelock_watch.sh" > "$T/f.sh"
  out="$(sh -c '. "$1"
d="  Package [ru.oneme.app]:
    User 0: installed=true
      disabledComponents:
        one.me.webapp.util.WebAppNfcService
        ru.oneme.app.Short
      enabledComponents:
        androidx.work.impl.background.systemjob.SystemJobService
      gids=[]"
_wl_svc_state "$d" ru.oneme.app/one.me.webapp.util.WebAppNfcService
_wl_svc_state "$d" ru.oneme.app/androidx.work.impl.background.systemjob.SystemJobService
_wl_svc_state "$d" ru.oneme.app/.Short
_wl_svc_state "$d" ru.oneme.app/other.Cls
_wl_svc_state "disabledComponents:
    ru.oneme.app/x.Y" ru.oneme.app/x.Y' _ "$T/f.sh")"
  [ "$out" = "disabled
enabled
disabled
disabled" ] || fail "got: $out"
  echo 'PASS component state: class-only and package/Class dumps both read back'
)

t_vendor_cap_runtime() (
  # Vendor CPU ceiling: lifted only where the owner allows it (Performance by default), to each
  # CPU's own hardware maximum, locked against vendor rewrites, the OPlus game-scene ceiling
  # switched off, and everything handed back exactly as it was. Never fights another owner.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL vendor cap: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/mods/AutoSystemBoost"; mkdir -p "$M/config" "$T/s" "$T/sys/kernel/msm_performance/parameters" "$T/proc/game_opt"
  for c in 0 1 2 3 4 5 6 7; do
    mkdir -p "$T/sys/devices/system/cpu/cpu$c/cpufreq"
    if [ "$c" -lt 6 ]; then echo 3532800 > "$T/sys/devices/system/cpu/cpu$c/cpufreq/cpuinfo_max_freq"
    else echo 4473600 > "$T/sys/devices/system/cpu/cpu$c/cpufreq/cpuinfo_max_freq"; fi
  done
  N="$T/sys/kernel/msm_performance/parameters/cpu_max_freq"; G="$T/proc/game_opt/disable_cpufreq_limit"
  orig='0:2131200 1:2131200 2:2131200 3:2131200 4:2131200 5:2131200 6:2592000 7:2592000'
  echo "$orig " > "$N"; chmod 0644 "$N"; echo 0 > "$G"
  run() { MODDIR="$M" ASB_CONFIG_STATE="$T/s" ASB_VC_SYS="$T/sys" ASB_VC_PROC="$T/proc" ASB_VC_MODULES="$T/mods" sh "$ROOT/runtime/asb_vendor_cap.sh" "$@"; }
  echo balanced > "$M/current_profile"; : > "$M/config/governor.conf"
  run sync | grep -qx result=stock || fail 'Balanced lifted by default'
  [ "$(cat "$N")" = "$orig " ] || fail 'Balanced touched the node'
  echo performance > "$M/current_profile"
  out="$(run sync)"; echo "$out" | grep -qx result=lifted || fail "Performance: $out"
  [ "$(cat "$N")" = '0:3532800 1:3532800 2:3532800 3:3532800 4:3532800 5:3532800 6:4473600 7:4473600' ] || fail "lift value: $(cat "$N")"
  [ "$(stat -c %a "$N")" = 444 ] || fail 'node not locked against vendor rewrites'
  [ "$(cat "$G")" = 1 ] || fail 'game-scene ceiling not switched off'
  chmod 0644 "$N"; echo '0:3532800 1:3532800 2:3532800 3:3532800 4:3532800 5:3532800 6:2000000 7:2000000' > "$N"; chmod 0444 "$N"
  run sync >/dev/null
  grep -q '6:2000000' "$N" || fail 'a root write while locked (the governor itself) was overwritten'
  echo balanced > "$M/current_profile"
  run sync | grep -qx result=stock || fail 'leaving Performance did not hand back'
  [ "$(tr -s ' ' < "$N" | sed 's/ $//')" = "$orig" ] && [ "$(stat -c %a "$N")" = 644 ] && [ "$(cat "$G")" = 0 ] || fail 'not handed back exactly'
  [ ! -e "$T/s/vendor_cap" ] || fail 'ownership kept after the hand-back'
  printf 'cpu_vendor_unlock=always\n' > "$M/config/governor.conf"
  run sync | grep -qx result=lifted || fail 'always did not lift in Balanced'
  echo stock > "$M/current_profile"
  run sync | grep -qx result=stock || fail 'Stock must never be lifted'
  echo balanced > "$M/current_profile"; printf 'cpu_vendor_unlock=off\n' > "$M/config/governor.conf"
  run sync | grep -qx result=stock || fail 'off lifted'
  printf 'cpu_vendor_unlock=perf\n' > "$M/config/governor.conf"; echo performance > "$M/current_profile"
  run sync | grep -qx result=lifted || fail 'Performance did not lift again'
  chmod 0644 "$N"; rm -f "$N"; mkdir "$N"
  echo balanced > "$M/current_profile"
  rc=0; out="$(run sync)" || rc=$?
  [ "$rc" != 0 ] && printf '%s\n' "$out" | grep -qx result=restore_failed && printf '%s\n' "$out" | grep -qx node_restore=failed \
    || fail "a refused hand-back was reported as Stock (rc=$rc): $out"
  grep -qx node=1 "$T/s/vendor_cap" && grep -q "^node_orig=$orig" "$T/s/vendor_cap" || fail 'a refused hand-back dropped the ownership and the baseline'
  rmdir "$N"; echo '0:3532800 1:3532800 2:3532800 3:3532800 4:3532800 5:3532800 6:4473600 7:4473600' > "$N"; chmod 0444 "$N"
  run sync | grep -qx result=stock || fail 'the retained baseline was not handed back on the next sync'
  [ "$(tr -s ' ' < "$N" | sed 's/ $//')" = "$orig" ] && [ ! -e "$T/s/vendor_cap" ] || fail 'the retained baseline was not restored exactly'
  echo performance > "$M/current_profile"
  mkdir -p "$T/mods/oplus-cloud-block"
  run sync | grep -qx result=other_owner || fail 'fought another ceiling module'
  [ "$(stat -c %a "$N")" = 644 ] || fail 'locked the node while another module owns it'
  rm -rf "$T/mods/oplus-cloud-block" "$T/sys/kernel/msm_performance" "$T/proc/game_opt"
  run sync | grep -qx result=unsupported || fail 'a device without the vendor nodes'
  grep -q '^cpu_vendor_unlock=perf' "$ROOT/config/governor.conf" || fail 'default missing'
  grep -q '^cpu_vendor_unlock|' "$ROOT/config/key_ownership.tsv" || fail 'ownership missing'
  grep -q 'asb_vendor_cap.sh" restore' "$ROOT/uninstall.sh" || fail 'uninstall does not hand back'
  grep -q 'asb_vendor_cap.sh" sync' "$ROOT/apply_profile.sh" || fail 'profile switch does not follow'
  grep -q 'asb_vendor_cap.sh" sync' "$ROOT/service.sh" || fail 'boot does not apply'
  echo 'PASS vendor cap: Performance-only by default, hardware maximum, locked, game ceiling off, exact hand-back with read-back, a refused hand-back keeps ownership and retries, no fight with another owner'
)

t_debug_log_bundle_runtime() (
  fail() { echo "FAIL debug log bundle: $1"; exit 1; }
  ROOT="${ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)}"
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/mod" "$T/logs" "$T/out"
  echo 'id=AutoSystemBoost' > "$T/mod/module.prop"
  run() { ASB_DEBUG_SUPPORT_MODDIR="$T/mod" ASB_DEBUG_SUPPORT_STATE_DIR="$T/st" ASB_DEBUG_SUPPORT_DIAG_OUTDIR="$T/logs" \
    ASB_DEBUG_SUPPORT_BUNDLE_DIR="$T/out" sh "$ROOT/runtime/asb_debug_support.sh" "$@"; }
  # test11: with nothing set, the archive lies beside the logs it was made from, in the ASB folder.
  grep -q '_bo="${ASB_DEBUG_SUPPORT_BUNDLE_DIR:-$DIAG_OUTDIR}"' "$ROOT/runtime/asb_debug_support.sh" \
    && grep -q 'DIAG_OUTDIR:-/sdcard/ASB/logs}"' "$ROOT/runtime/asb_debug_support.sh" || fail 'the archive does not go to the ASB folder'
  # Same version and installation timestamp permit an older manual diagnostic.
  printf 'id=AutoSystemBoost\nversion=V66-test27\nversionCode=660\n' > "$T/mod/module.prop"
  touch -d '-10 days' "$T/mod/module.prop"
  printf ' version : V66-test27  (660)\n' > "$T/logs/asbdiag_current.txt"
  touch -d '-5 days' "$T/logs/asbdiag_current.txt"
  out="$(run bundle-check)"; printf '%s\n' "$out" | grep -qx 'diag_current=1' || fail 'current-build manual diagnostic not reusable'
  out="$(run bundle)"; p="$(printf '%s\n' "$out" | sed -n 's/^path=//p')"
  tar -tf "$p" | grep -qx asbdiag_current.txt || fail 'reusable old diagnostic missing from archive'
  hash="$(printf 'a%.0s' {1..64})"
  printf '{"payload_sha256":"%s"}\n' "$hash" > "$T/mod/release-manifest.json"
  out="$(run bundle-check)"; printf '%s\n' "$out" | grep -qx 'diag_current=0' || fail 'diagnostic without installed payload identity was trusted'
  mkdir -p "$T/logs/asb_log_full_day_99"; echo data > "$T/logs/asb_log_full_day_99/env.txt"
  out="$(run bundle)"; p="$(printf '%s\n' "$out" | sed -n 's/^path=//p')"
  tar -tf "$p" | grep -q 'asbdiag_current.txt' && fail 'missing payload hash was packed'
  rm -rf "$T/logs/asb_log_full_day_99"; rm -f "$T/out"/*
  printf ' payload_sha256 : %s\n' "$hash" >> "$T/logs/asbdiag_current.txt"
  touch -d '-5 days' "$T/logs/asbdiag_current.txt"
  out="$(run bundle-check)"; printf '%s\n' "$out" | grep -qx 'diag_current=1' || fail 'matching payload identity not recognized'
  printf '{"payload_sha256":"wrong-hash"}\n' > "$T/mod/release-manifest.json"
  out="$(run bundle-check)"; printf '%s\n' "$out" | grep -qx 'diag_current=0' || fail 'malformed payload identity accepted'
  printf '{"payload_sha256":"%s"}\n' "$(printf '%064d' 1)" > "$T/mod/release-manifest.json"
  out="$(run bundle-check)"; printf '%s\n' "$out" | grep -qx 'diag_current=0' || fail 'different payload identity accepted'
  printf '{"payload_sha256":"%s"}\n' "$hash" > "$T/mod/release-manifest.json"
  rm -f "$T/mod/release-manifest.json"
  touch "$T/mod/module.prop"
  out="$(run bundle-check)"; printf '%s\n' "$out" | grep -qx 'diag_current=0' || fail 'diagnostic older than installation was trusted'
  rm -f "$T/logs/asbdiag_current.txt" "$T/out"/*
  out="$(run bundle)"; printf '%s\n' "$out" | grep -qx 'error=nothing_to_send' || fail 'an empty log folder must not produce an archive'
  out="$(run bundle-check)"; printf '%s\n' "$out" | grep -qx 'diag=' || fail 'no asbdiag must read as missing'
  touch -d '-10 days' "$T/mod/module.prop"
  mkdir -p "$T/logs/asb_log_full_day_7"; echo 'model: X' > "$T/logs/asb_log_full_day_7/env.txt"
  printf ' version : V66-test27  (660)\n' > "$T/logs/asbdiag_20260101_000000.txt"; touch -d '-5 hours' "$T/logs/asbdiag_20260101_000000.txt"
  printf ' version : V66-test27  (660)\n' > "$T/logs/asbdiag_20260102_000000.txt"; touch -d '-1 hours' "$T/logs/asbdiag_20260102_000000.txt"
  echo part > "$T/logs/asbdiag_20260103_000000.txt.tmp.9"
  out="$(run bundle-check)"
  printf '%s\n' "$out" | grep -q '^diag=.*asbdiag_20260102_000000.txt$' || fail 'the newest asbdiag is not chosen'
  age="$(printf '%s\n' "$out" | sed -n 's/^diag_age_s=//p')"
  [ "$age" -ge 3500 ] && [ "$age" -le 3700 ] || fail "asbdiag age is $age"
  out="$(run bundle)"
  p="$(printf '%s\n' "$out" | sed -n 's/^path=//p')"
  [ -s "$p" ] || fail 'no archive written'
  case "$p" in "$T/out/ASB_logs_"*.tar.gz|"$T/out/ASB_logs_"*.tar) ;; *) fail "unexpected archive $p" ;; esac
  l="$(tar -tf "$p")"
  printf '%s\n' "$l" | grep -qx 'asbdiag_20260102_000000.txt' || fail 'asbdiag missing from the archive'
  printf '%s\n' "$l" | grep -qx 'asb_log_full_day_7/env.txt' || fail 'infinite log missing from the archive'
  printf '%s\n' "$l" | grep -q 'asbdiag_20260101\|\.tmp' && fail 'old or partial files packed'
  ls "$T/out" | grep -q '\.tmp' && fail 'temporary archive left behind'
  id1="$(printf '%s\n' "$out" | sed -n 's/^id=//p')"
  case "$id1" in [0-9]*_[0-9]*-[0-9a-f]*) ;; *) fail "bad bundle id $id1" ;; esac
  case "$p" in *"$id1"*) ;; *) fail 'the archive name does not carry its id' ;; esac
  tar -xOf "$p" asb_bundle.txt | grep -qx "bundle_id=$id1" || fail 'the archive does not carry its id inside'
  [ -e "$T/logs/asb_bundle.txt" ] && fail 'the id file stays in the log folder'
  out2="$(run bundle)"
  printf '%s\n' "$out2" | grep -qx "id=$id1" && printf '%s\n' "$out2" | grep -qx 'reused=1' || fail 'unchanged logs got a second archive'
  [ "$(ls "$T/out" | wc -l)" -eq 1 ] || fail 'a second archive of the same logs was written'
  printf 'x' >> "$T/logs/asb_log_full_day_7/env.txt"; touch -d '-1 hour' "$T/logs/asb_log_full_day_7/env.txt" "$T/logs/asb_log_full_day_7"
  out2b="$(run bundle)"
  printf '%s\n' "$out2b" | grep -qx 'reused=1' && fail 'a log changed by one byte (same disk usage) reused the old archive'
  tar -xOf "$(printf '%s\n' "$out2b" | sed -n 's/^path=//p')" asb_bundle.txt | grep -q '^source_fingerprint=[0-9]' || fail 'the archive carries no source fingerprint'
  id1="$(printf '%s\n' "$out2b" | sed -n 's/^id=//p')"
  printf ' version : V66-test27  (660)\n' > "$T/logs/asbdiag_20260104_000000.txt"
  out3="$(run bundle)"
  id3="$(printf '%s\n' "$out3" | sed -n 's/^id=//p')"
  [ -n "$id3" ] && [ "$id3" != "$id1" ] || fail 'new logs reused the old id'
  echo more >> "$T/logs/asb_log_full_day_7/env.txt"; dd if=/dev/zero of="$T/logs/asb_log_full_day_7/big" bs=1024 count=8 2>/dev/null
  id4="$(run bundle | sed -n 's/^id=//p')"
  [ -n "$id4" ] && [ "$id4" != "$id3" ] || fail 'a grown infinite log reused the old id'
  grep -q "'send'" "$ROOT/webroot/index.html" && grep -q 'bundle-check' "$ROOT/webroot/index.html" || fail 'WebUI does not offer sending'
  grep -qF "https://t.me/KRILIKD/3" "$ROOT/webroot/index.html" || fail 'WebUI does not open the Bugs topic'
  mkdir -p "$T/bin"
  cat > "$T/bin/content" <<'STUB'
#!/bin/sh
echo "content $*" >> "$STUB_LOG"
case "$*" in
  *query*) [ -f "$STUB_DIR/indexed" ] && echo "Row: 0 _id=4242" ;;
  *call*) touch "$STUB_DIR/indexed" ;;
  *read*) [ -f "$STUB_DIR/bad_uri" ] && exit 1; cat "$STUB_SOURCE" ;;
esac
exit 0
STUB
  cat > "$T/bin/am" <<'STUB'
#!/bin/sh
echo "am${STUB_AS:+@$STUB_AS} $*" >> "$STUB_LOG"
case "$*" in *SEND*) [ -f "$STUB_DIR/no_share" ] && { echo 'Error: Activity not started, unable to resolve Intent'; exit 0; } ;; esac
case "${STUB_AS:-root}:$*" in shell:*SEND*content://media/*) [ -f "$STUB_DIR/media_grant_refused" ] && { echo 'Error: Activity not started, unknown error code -96'; exit 0; } ;; esac
echo 'Starting: Intent'
exit 0
STUB
  cat > "$T/bin/sleep" <<'STUB'
#!/bin/sh
exit 0
STUB
  cat > "$T/bin/app_process" <<'STUB'
#!/bin/sh
echo "app_process $CLASSPATH $*" >> "$STUB_LOG"
[ -f "$STUB_DIR/uid_stays_root" ] && { echo as_shell=failed; exit 70; }
shift 3
echo as_shell=2000
STUB_AS=shell exec "$@"
STUB
  chmod 755 "$T/bin/content" "$T/bin/am" "$T/bin/sleep" "$T/bin/app_process"
  share() { STUB_LOG="$T/stub.log" STUB_DIR="$T" STUB_SOURCE="$p" PATH="$T/bin:$PATH" ASB_DEBUG_SUPPORT_APP_PROCESS="$T/bin/app_process" run bundle-share "$@"; }
  out="$(STUB_LOG="$T/stub.log" STUB_DIR="$T" STUB_SOURCE="$p" PATH="$T/bin:$PATH" run bundle-open "$p" 2>&1 || true)"
  printf '%s\n' "$out" | grep -q 'attachment=manual\|opened=' && fail 'the manual attach command is still there'
  grep -q 'bundle_open\|bundle-open' "$ROOT/runtime/asb_debug_support.sh" "$ROOT/webroot/index.html" && fail 'manual attach code left behind'
  rm -f "$T/stub.log"
  # Without the helper dex the share sheet is started by root, as before (no Uri grant from Android).
  out="$(share "$p")"
  printf '%s\n' "$out" | grep -qx 'opened=share' && printf '%s\n' "$out" | grep -qx 'share_as=root' || fail "no root share without the helper: $out"
  grep -q '^app_process' "$T/stub.log" && fail 'app_process started without the helper dex'
  # With it the share sheet is started as the shell uid: Android issues the read grant only then.
  mkdir -p "$T/mod/bin"; echo dex > "$T/mod/bin/asb_btcodec.dex"; rm -f "$T/stub.log"
  out="$(share "$p")"
  printf '%s\n' "$out" | grep -qx 'share_as=shell' && printf '%s\n' "$out" | grep -qx 'share_uri=media' || fail "the share sheet was not started as the shell uid: $out"
  grep -q "^app_process $T/mod/bin/asb_btcodec.dex /system/bin asb.BtCodec as-shell am start -a android.intent.action.SEND" "$T/stub.log" || fail "as-shell not invoked: $(cat "$T/stub.log")"
  grep -q '^am@shell start -a android.intent.action.SEND -d content://media/external/file/4242 ' "$T/stub.log" || fail 'the share intent did not run under the shell uid'
  grep -q '^am start -a android.intent.action.SEND' "$T/stub.log" && fail 'root started a second share sheet'
  # MediaStore refuses the grant to the shell uid: the documents provider is tried as the shell uid before any root start.
  touch "$T/media_grant_refused"; rm -f "$T/stub.log"
  out="$(ASB_MEDIA_PREFIX="$T" share "$p")"
  printf '%s\n' "$out" | grep -qx 'share_as=shell' && printf '%s\n' "$out" | grep -qx 'share_uri=document' || fail "refused media grant did not move to the documents provider: $out"
  grep -q '^am@shell start -a android.intent.action.SEND -d content://com.android.externalstorage.documents/document/primary%3Aout%2FASB_logs_' "$T/stub.log" || fail "documents URI not offered as the shell uid: $(cat "$T/stub.log")"
  grep -q '^am start -a android.intent.action.SEND' "$T/stub.log" && fail 'root share tried before the documents provider'
  rm -f "$T/media_grant_refused"
  # The uid did not change: nothing runs through the helper, root starts the sheet.
  touch "$T/uid_stays_root"; rm -f "$T/stub.log"
  out="$(share "$p")"
  printf '%s\n' "$out" | grep -qx 'share_as=root' && printf '%s\n' "$out" | grep -qx 'opened=share' || fail "failed uid drop did not fall back to root: $out"
  grep -q '^am@shell' "$T/stub.log" && fail 'a command ran as shell although the uid drop failed'
  rm -f "$T/uid_stays_root" "$T/stub.log"
  out="$(share "$p")"
  printf '%s\n' "$out" | grep -qx 'opened=share' || fail "the share sheet was not opened: $out"
  grep -q 'method scan_file' "$T/stub.log" || fail 'the archive was not indexed for the file picker'
  grep -q 'android.intent.extra.STREAM content://media/external/file/4242' "$T/stub.log" || fail 'the share sheet did not carry the archive'
  grep 'SEND' "$T/stub.log" | grep -q -- '-d content://media/external/file/4242 .*--grant-read-uri-permission' || fail 'the receiving app gets no read grant for the archive (Telegram: unsupported attachment)'
  grep 'SEND' "$T/stub.log" | grep -q -- '-t application/octet-stream' || fail 'archive was not shared as a generic binary'
  touch "$T/bad_uri"; rm -f "$T/stub.log"
  out="$(share "$p")"
  printf '%s\n' "$out" | grep -qx 'opened=telegram' || fail "unreadable provider did not fall back to manual attach: $out"
  grep 'SEND' "$T/stub.log" >/dev/null && fail 'unreadable URI offered to the recipient'
  rm -f "$T/bad_uri"
  touch "$T/no_share"; rm -f "$T/stub.log"
  out="$(share "$p")"
  printf '%s\n' "$out" | grep -qx 'opened=telegram' || fail "no Telegram fallback: $out"
  grep -q 'tg://resolve?domain=KRILIKD' "$T/stub.log" || fail 'the Telegram app link was not tried first'
  grep -q 'https://t.me' "$T/stub.log" && fail 'the browser was opened although Telegram took the link'
  out="$(share "$T/none.tar.gz")"; printf '%s\n' "$out" | grep -qx 'error=no_archive' || fail 'sharing a missing archive'
  mkdir -p "$T/sd/Download" "$T/fuse/Download" "$T/fb"
  sed -n '/^bundle_media_own() {/,/^}/p' "$ROOT/runtime/asb_debug_support.sh" > "$T/fns.sh"
  head -c 5000 /dev/urandom > "$T/sd/Download/a.tar.gz"; cp "$T/sd/Download/a.tar.gz" "$T/a.ref"
  mo="$(ASB_MEDIA_PREFIX="$T/sd" ASB_FUSE_ROOT="$T/fuse" sh -c '. "$1"; bundle_media_own "$2"' x "$T/fns.sh" "$T/sd/Download/a.tar.gz")"
  printf '%s\n' "$mo" | grep -qx media_owner=fuse && cmp -s "$T/fuse/Download/a.tar.gz" "$T/a.ref" || fail "the archive was not rewritten through the media view: $mo"
  rm -f "$T/fuse/Download/a.tar.gz"
  printf '#!/bin/sh\nhead -c 100 "$1"\n' > "$T/fb/cat"; chmod 755 "$T/fb/cat"
  mo="$(PATH="$T/fb:$PATH" ASB_MEDIA_PREFIX="$T/sd" ASB_FUSE_ROOT="$T/fuse" sh -c '. "$1"; bundle_media_own "$2"' x "$T/fns.sh" "$T/sd/Download/a.tar.gz")"
  printf '%s\n' "$mo" | grep -qx media_fuse=failed || fail "a truncated media-view copy was taken as success: $mo"
  cmp -s "$T/sd/Download/a.tar.gz" "$T/a.ref" && [ ! -e "$T/fuse/Download/a.tar.gz" ] && [ ! -e "$T/fuse/Download/a.tar.gz.share.tmp" ] \
    || fail 'a failed media-view rewrite lost or left a partial archive'
  rm -rf "$T/logs" "$T/out" "$T/st"; mkdir -p "$T/logs" "$T/out"
  for n in 1 2 3; do mkdir -p "$T/logs/asb_log_full_day_$n"; echo x > "$T/logs/asb_log_full_day_$n/env.txt"; touch -d '-10 days' "$T/logs/asb_log_full_day_$n/env.txt" "$T/logs/asb_log_full_day_$n"; done
  echo old > "$T/logs/asbdiag_20250101_000000.txt"; touch -d '-9 days' "$T/logs/asbdiag_20250101_000000.txt"
  out="$(run bundle)"; printf '%s\n' "$out" | grep -qx 'error=nothing_to_send' || fail 'a dump of old logs was packed'
  mkdir -p "$T/logs/asb_log_full_day_4" "$T/logs/asb_log_full_day_5" "$T/st/full_day_webui.lock"
  echo a > "$T/logs/asb_log_full_day_4/env.txt"; echo b > "$T/logs/asb_log_full_day_5/env.txt"
  touch -d '-2 hours' "$T/logs/asb_log_full_day_4/env.txt" "$T/logs/asb_log_full_day_4"
  printf '%s\n' "$T/logs/asb_log_full_day_4" > "$T/st/full_day_webui.lock/output_dir"
  echo new > "$T/logs/asbdiag_20260105_000000.txt"
  out="$(run bundle)"; p="$(printf '%s\n' "$out" | sed -n 's/^path=//p')"
  l="$(tar -tf "$p")"
  printf '%s\n' "$l" | grep -q '^asb_log_full_day_4/' || fail 'the running capture was not the one packed'
  printf '%s\n' "$l" | grep -q '^asb_log_full_day_[1235]/\|asbdiag_2025' && fail 'other folders or old reports were packed'
  rm -rf "$T/st/full_day_webui.lock"
  head -c 21000000 /dev/urandom > "$T/logs/asb_log_full_day_5/raw_trace.bin"; touch "$T/logs/asb_log_full_day_5"
  out="$(run bundle)"; p="$(printf '%s\n' "$out" | sed -n 's/^path=//p')"
  [ -s "$p" ] || fail "an oversized capture was not trimmed: $out"
  printf '%s\n' "$out" | grep -qx 'trimmed_files=1' || fail 'the trimmed file count is missing'
  tar -tf "$p" | grep -q 'raw_trace.bin' && fail 'the oversized file was packed'
  tar -tf "$p" | grep -qx 'asb_log_full_day_5/env.txt' || fail 'the small files of a trimmed capture are missing'
  # L-1e0cd3: the recorder's run log tail and the recovery notes travel with the archive,
  # filtered (no hardware-address shapes, lines cut at 300), and leave nothing in the log folder.
  rm -f "$T/logs/asb_log_full_day_5/raw_trace.bin"; touch "$T/logs/asb_log_full_day_5"
  { echo '[debug-webui] guard claim failed'; echo 'peer AA:BB:CC:DD:EE:01 up'; printf 'L%0400d\n' 0; } > "$T/runlog"
  printf '2026-12-09 22:03:00 full-day-recovery resume=start\n' > "$T/st/full_day_webui.recovery.log"
  out="$(ASB_DEBUG_SUPPORT_RUNLOG="$T/runlog" run bundle)"; p="$(printf '%s\n' "$out" | sed -n 's/^path=//p')"
  rl="$(tar -xOf "$p" asb_recorder_run.txt 2>/dev/null)" || fail 'the recorder run log is not in the archive'
  printf '%s\n' "$rl" | grep -qx '\[debug-webui\] guard claim failed' || fail 'the run log tail is missing'
  printf '%s\n' "$rl" | grep -q 'resume=start' || fail 'the recovery notes are missing'
  printf '%s\n' "$rl" | grep -qi 'AA:BB:CC' && fail 'a hardware-address shaped line was packed'
  [ "$(printf '%s\n' "$rl" | awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')" -le 300 ] || fail 'a run log line was not cut'
  [ -e "$T/logs/asb_recorder_run.txt" ] && fail 'the run log copy stays in the log folder'
  rm -f "$T/runlog" "$T/st/full_day_webui.recovery.log"
  # A non-empty but damaged archive must not be published or reused.
  mkdir -p "$T/broken-bin"
  real_tar="$(command -v tar)"
  cat > "$T/broken-bin/tar" <<'BROKEN_TAR'
#!/bin/sh
case "$1" in -czf) printf 'broken gzip data' > "$2"; exit 0 ;; esac
exec "$REAL_TAR" "$@"
BROKEN_TAR
  chmod 755 "$T/broken-bin/tar"
  rm -f "$T/st/bundle.last"
  out="$(REAL_TAR="$real_tar" PATH="$T/broken-bin:$PATH" run bundle)"
  printf '%s\n' "$out" | grep -qx 'error=bundle_failed' || fail "a corrupt archive was accepted: $out"
  [ ! -f "$T/st/bundle.last" ] || fail 'a broken archive was recorded as reusable'
  echo 'PASS debug log bundle: newest asbdiag and infinite log packed into the ASB folder, partial files skipped, empty folder refused, old dumps ignored, running capture first, oversize trimmed'
)

t_mksh_flock_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
if ! command -v mksh >/dev/null 2>&1; then echo 'SKIP mksh flock runtime: mksh is not installed'; exit 0; fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
ln -s "$(command -v mksh)" "$T/sh"
PATH="$T:$PATH" bash "$ROOT/tests/asb_system.sh" profile_capture_serialization bt_ldac_quality_runtime stock_switch_fast_runtime
echo 'PASS mksh flock: shared baseline and Bluetooth locks survive child exec'
)

t_io_scheduler_trace_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/block/nvme0n1/queue" "$T/block/mmcblk0/queue" "$T/block/loop0/queue" "$T/out" "$T/mod/config"
printf 'io_scheduler=auto\n' > "$T/mod/config/governor.conf"
printf 'smart\n' > "$T/mod/current_profile"
export LK_MODDIR="$T/mod"
printf '%s\n' 'none [mq-deadline] kyber' > "$T/block/nvme0n1/queue/scheduler"
printf '%s\n' '[bfq]' > "$T/block/mmcblk0/queue/scheduler"
printf '%s\n' '[none]' > "$T/block/loop0/queue/scheduler"
printf '%s\n' '3 1' > "$T/plan"
export ASB_LK_IO_BLOCK_ROOT="$T/block" ASB_LK_IO_PLAN="$T/plan"
. "$ROOT/tools/logkit/_asb_logkit_common.sh"
LK_OUT_DIR="$T/out"
lk_io_scheduler_capture 10 active
lk_io_scheduler_capture 11 active
lk_io_scheduler_capture 12 gaming
printf '%s\n' '0 0' > "$T/plan"
printf '%s\n' '[none] mq-deadline kyber' > "$T/block/nvme0n1/queue/scheduler"
lk_io_scheduler_capture 13 sleep
F="$T/out/io_scheduler_trace.tsv"
[ "$(wc -l < "$F" | tr -d ' ')" = 4 ] || { echo 'FAIL scheduler trace dedup'; exit 1; }
grep -Fq '10|active|smart|auto|3,1|' "$F" && grep -Fq '12|gaming|smart|auto|3,1|' "$F" && grep -Fq '13|sleep|smart|auto|0,0|' "$F" || { echo 'FAIL scheduler trace phases'; exit 1; }
grep -Fq 'nvme0n1=none [mq-deadline] kyber;' "$F" && grep -Fq 'mmcblk0=[bfq];' "$F" || { echo 'FAIL scheduler trace queues'; exit 1; }
if grep -q 'loop0=' "$F"; then echo 'FAIL unrelated queue'; exit 1; fi
printf 'invalid\n' > "$T/plan"; lk_io_scheduler_capture 14 active
grep -Fq '14|active|smart|auto|unknown|' "$F" || { echo 'FAIL malformed plan'; exit 1; }
echo 'PASS scheduler trace: adaptive samples, phase changes, per-device options and malformed plan'
)

t_regression_timeout_process_group() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export ASB_TIMEOUT_TEST_DIR="$T"
bash "$ROOT/tools/asb_regression_worker.sh" bash -c 'sleep 100 & echo "$!" > "$ASB_TIMEOUT_TEST_DIR/child"; wait' > "$T/out" 2>&1 &
supervisor=$!
# Wait for the supervised child, so a busy runner cannot deliver the signal
# before the supervisor has installed its trap.
ready=0
for _ in $(seq 1 100); do
  if [ -s "$T/child" ]; then ready=1; break; fi
  kill -0 "$supervisor" 2>/dev/null || break
  sleep 0.1
done
if [ "$ready" != 1 ]; then kill "$supervisor" 2>/dev/null || true; wait "$supervisor" 2>/dev/null || true; echo 'FAIL supervisor did not become ready' >&2; exit 1; fi
kill -USR1 "$supervisor"
if wait "$supervisor"; then
  echo 'FAIL timed-out test returned success' >&2; exit 1
fi
grep -q 'TIMEOUT process group' "$T/out" || { echo 'FAIL no process snapshot' >&2; exit 1; }
pid="$(cat "$T/child")"
state="$(ps -o stat= -p "$pid" 2>/dev/null || true)"
case "$state" in ''|Z*) ;; *) echo 'FAIL timed-out descendant is still running' >&2; exit 1 ;; esac
echo 'PASS regression timeout reports and terminates the test process group'
)

t_workflows_external_actions_pinned() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
import pathlib, re, sys
for path in (pathlib.Path(sys.argv[1]) / '.github/workflows').glob('*.yml'):
    for target in re.findall(r'^\s*uses:\s*([^\s#]+)', path.read_text(), re.M):
        if target.startswith('./'):
            continue
        if not re.fullmatch(r'[^@\s]+@[0-9a-f]{40}', target):
            raise SystemExit(f'FAIL unpinned workflow action: {path.name}: {target}')
print('PASS workflow external action references are full commit IDs')
PY
)

t_installer_compat_runtime() (
# Root provider / installer contract (docs/yukisu-compatibility.md): ASB's real customize.sh and
# common/functions.sh under a model of the KernelSU-lineage install_module (native Kagami and
# NoMount metainstall paths), with mount/umount/chcon stubs. YukiSU 10785 must install; legacy
# KernelSU, Magisk, APatch and recovery behaviour must stay; malformed input must be refused.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
sh "$ROOT/tests/fixtures/installer_compat/installer_compat.sh"
)

t_diag_bind_namespace_runtime() (
# Field report 29.11: asbdiag read FAIL "LTPO patch live (bound, but live content differs)" and
# "MMFEED bind active ... not bound" from the root shell's own mount namespace, while the bind
# owners mount in init's namespace (nsenter -t 1 -m), where the display/feedback services read.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
D="$ROOT/tools/asb_diag.sh"
fail() { echo "FAIL diag bind namespace: $*" >&2; exit 1; }
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail 'asbdiag entry points differ'
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
{ printf 'P() { printf "%%s\\n" "$1"; }\n'; sed -n '/^_ns_mounted() {$/,/^_ns_log() {$/p' "$D"; sed -n '/^_ns_log() {$/,/^}$/p' "$D" | sed 1d; } > "$T/h.sh"
. "$T/h.sh"
export ASB_DIAG_INIT_MOUNTINFO="$T/init.mi" ASB_DIAG_SELF_MOUNTS="$T/self.mounts" ASB_DIAG_NO_NSENTER=1 ASB_DIAG_MOUNTS_LOG="$T/vm.log"
TG="$T/my_product/etc/oplus_vrr_config.json"; PL="$T/payload.json"; mkdir -p "${TG%/*}"
printf 'patched\n' > "$PL"; printf 'patched\n' > "$TG"
printf '1 0 259:1 / / rw - ext4 /dev/root rw\n' > "$T/init.mi"; : > "$T/self.mounts"
_ns_mounted "$TG" && fail 'nothing is mounted anywhere'
[ "$(_ns_where "$TG")" = 'init namespace=no  this shell=no' ] || fail "where: $(_ns_where "$TG")"
printf '812 30 254:40 /asb/ltpo_patched/x %s ro,relatime shared:1 - f2fs /dev/block/dm-40 rw\n' "$TG" >> "$T/init.mi"
_ns_mounted "$TG" || fail 'a bind visible only in init namespace was missed (the field false FAIL)'
[ "$(_ns_where "$TG")" = 'init namespace=yes  this shell=no' ] || fail "where init: $(_ns_where "$TG")"
_ns_same "$TG" "$PL" || fail 'matching content read as differs'
printf 'stock\n' > "$TG"; _ns_same "$TG" "$PL" && fail 'differing content read as match'
: > "$T/init.mi"; printf '/dev/x %s ext4 ro 0 0\n' "$TG" > "$T/self.mounts"
_ns_mounted "$TG" || fail 'this shell view is no longer a fallback'
rm -f "$T/init.mi"; [ "$(_ns_where "$TG")" = 'init namespace=unreadable  this shell=yes' ] || fail "unreadable: $(_ns_where "$TG")"
printf 'ts=1 action=ltpo_bind result=applied owner=asb\nts=2 action=mmfeed_bind result=applied\nts=3 action=ltpo_range result=skipped\nts=4 action=ltpo_bind result=removed\n' > "$T/vm.log"
[ "$(_ns_log ltpo_bind | wc -l)" = 2 ] && _ns_log ltpo_bind | grep -q 'result=removed' && ! _ns_log ltpo_bind | grep -q ltpo_range || fail 'log tail'
[ "$(_ns_log mmfeed_bind)" = '    ts=2 action=mmfeed_bind result=applied' ] || fail 'mmfeed log tail'
# V66 test31: through a real nsenter path a JSON table WITHOUT a trailing newline that matches
# byte for byte must read the same (the $(...) read used to add a newline: always "differs").
mkdir -p "$T/bin"; printf '#!/bin/sh\nshift 4\nexec "$@"\n' > "$T/bin/nsenter"; chmod 755 "$T/bin/nsenter"
printf '{"hw_enable": true}' > "$TG"; printf '{"hw_enable": true}' > "$PL"
( unset ASB_DIAG_NO_NSENTER; PATH="$T/bin:$PATH"; _ns_same "$TG" "$PL" ) || fail 'a table without a trailing newline read as differing'
printf '{"hw_enable": false}' > "$TG"
( unset ASB_DIAG_NO_NSENTER; PATH="$T/bin:$PATH"; _ns_same "$TG" "$PL" ) && fail 'a differing table read as the same'
h1="$( unset ASB_DIAG_NO_NSENTER; PATH="$T/bin:$PATH"; _ns_hash "$TG")"; [ "${#h1}" = 12 ] || fail "hash: $h1"
printf '1 0 259:1 / / rw - ext4 /dev/root rw\n2 1 254:40 /asb/ltpo_patched/x %s ro - f2fs /dev/block/dm-40 rw\n3 2 0:99 /m/x %s ro - overlay overlay rw\n' "$TG" "$TG" > "$T/init.mi"
case "$(_ns_mounts "$TG")" in 2\ \(*overlay*) : ;; *) fail "mount stack: $(_ns_mounts "$TG")" ;; esac
# Both sections read through the helpers; neither still asks only this shell's table.
python3 - "$D" <<'PY' || fail 'sections still read only this shell mount table'
import sys
s = open(sys.argv[1], encoding='utf-8').read()
l = s[s.index('SEC "0b2. LTPO REFRESH PATCH'):s.index('SEC "0b3. MULTIMEDIA TELEMETRY PATCH')]
m = s[s.index('SEC "0b3. MULTIMEDIA TELEMETRY PATCH'):s.index('SEC "0c. AUDIO CONFIG TREE')]
for sec, t in ((l, '_lt_t'), (m, '_mf_t')):
    assert '/proc/mounts' not in sec, t
    assert '_ns_mounted "$%s"' % t in sec and '_ns_same "$%s"' % t in sec and '_ns_where "$%s"' % t in sec
assert '_ns_log ltpo_bind' in l and '_ns_log mmfeed_bind' in m and '_ns_cat "$_mf_t"' in m
PY
grep -nE '(^|[[:space:]])(mount|umount)[[:space:]]' "$T/h.sh" && fail 'the diagnostic helpers gained a mount writer'
echo 'PASS diag bind namespace: LTPO/MMFEED read the bind from init namespace first (where the owners mount and the services read), this shell as fallback, content compared through it, last bind log lines shown, read-only'
)

t_bt_codec_boot_launcher_runtime() (
  # Field 30.11 (OnePlus 15, V66-test30): after a reboot the boot watcher (pid unchanged between
  # two reports) was "waiting_device" at 09:53, then applied abr@192000 with a matching readback
  # at 09:58 by itself; the owner's re-apply came at 10:03. The boot path works and is the same
  # as the manual one; the delay is the uptime cadence while broadcasts are unverified. This pins
  # the launcher: same config, same arguments, one watcher, stale PIDs and Auto handled.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL bt codec boot launcher: $*" >&2; exit 1; }
  command -v setsid >/dev/null 2>&1 || command -v nohup >/dev/null 2>&1 || { echo 'SKIP bt codec boot launcher: no setsid/nohup'; exit 0; }
  T="$(mktemp -d)"; trap 'for p in $(cat "$T"/pids 2>/dev/null); do kill "$p" 2>/dev/null || true; done; rm -rf "$T"' EXIT
  M="$T/mod"; S="$T/state"; mkdir -p "$M/config" "$M/bin" "$S"
  : > "$M/bin/asb_btcodec.dex"
  # The fake runtime records its arguments and stays up like the watcher.
  printf '#!/bin/sh\necho "$$ $*" >> "%s/args"\necho $$ >> "%s/pids"\ntrap "exit 0" TERM\nsleep 300 & wait\n' "$T" "$T" > "$T/app_process"
  chmod 755 "$T/app_process"
  L() { MODDIR="$M" ASB_CONFIG_STATE="$S" ASB_BT_APP_PROCESS="$T/app_process" sh "$ROOT/runtime/asb_bt_codec.sh" "$@"; }
  pidrec() { cut -d'|' -f1 "$S/bt_ldac.pid"; }
  printf 'bt_ldac_quality=abr\nbt_ldac_rate=192\n' > "$M/config/governor.conf"
  # BT-01/02: the boot block and the WebUI call the same script and command; boot's guard
  # starts it for abr/192 (a value other than auto) after boot_completed + 40 s.
  boot="$(sed -n '/^case "\$(grep -E .\^\[\[:space:\]\]\*bt_ldac_(quality|rate)=/,/^esac$/p' "$ROOT/service.sh")"
  printf '%s\n' "$boot" | grep -q 'max|990|660|330|abr|44|48|88|96|192)' && printf '%s\n' "$boot" | grep -q 'asb_bt_codec.sh" apply' \
    || fail 'boot does not start the helper for abr/192 through the same apply'
  grep -qF "run('sh ' + MD + '/runtime/asb_bt_codec.sh apply 2>/dev/null')" "$ROOT/webroot/index.html" || fail 'WebUI apply is not the same command'
  o="$(L apply)"; printf '%s\n' "$o" | grep -qx 'result=started' && printf '%s\n' "$o" | grep -qx 'quality=abr' && printf '%s\n' "$o" | grep -qx 'rate=192' || fail "BT-01 start: $o"
  sleep 0.3
  grep -q " /system/bin --nice-name=asb_btcodec asb.BtCodec watch abr $S/bt_ldac.state 192\$" "$T/args" || fail "BT-02 watcher args: $(cat "$T/args")"
  p1="$(pidrec)"
  # BT-06: a repeated apply with the same values keeps the one watcher.
  o="$(L apply)"; printf '%s\n' "$o" | grep -qx 'result=running' || fail "BT-06 repeat: $o"
  [ "$(wc -l < "$T/args")" = 1 ] && [ "$(pidrec)" = "$p1" ] || fail 'BT-06 a second watcher was started'
  L status | grep -qx 'watch=1' || fail 'status does not see the watcher'
  # BT-07: a PID record whose start time no longer matches (PID reuse) is not "running", and the
  # unrelated process with that PID is never killed.
  sleep 300 & other=$!; echo "$other" >> "$T/pids"
  printf '%s|abr|192|1\n' "$other" > "$S/bt_ldac.pid"
  o="$(L apply)"; printf '%s\n' "$o" | grep -qx 'result=started' || fail "BT-07 stale record taken as running: $o"
  kill -0 "$other" 2>/dev/null || fail 'BT-07 an unrelated process was killed'
  # a changed value restarts exactly one watcher with the new arguments
  printf 'bt_ldac_quality=abr\nbt_ldac_rate=96\n' > "$M/config/governor.conf"
  o="$(L apply)"; printf '%s\n' "$o" | grep -qx 'result=started' || fail "value change: $o"
  sleep 0.3; tail -n 1 "$T/args" | grep -q 'watch abr .* 96$' || fail 'value change args'
  # BT-14: Auto/Auto stops the helper and removes its state; the system default is left.
  printf 'bt_ldac_quality=auto\nbt_ldac_rate=auto\n' > "$M/config/governor.conf"
  : > "$S/bt_ldac.state"
  o="$(L apply)"; printf '%s\n' "$o" | grep -qx 'result=stock' && [ ! -e "$S/bt_ldac.pid" ] && [ ! -e "$S/bt_ldac.state" ] || fail "BT-14 auto: $o"
  # BT-16: a new watcher starts without the previous state (no inherited "retained").
  printf 'bt_ldac_quality=abr\nbt_ldac_rate=192\n' > "$M/config/governor.conf"
  printf 'state=retained\nretained=session\n' > "$S/bt_ldac.state"
  L apply >/dev/null; [ ! -s "$S/bt_ldac.state" ] || fail 'BT-16 a fresh watcher kept the previous retained state'
  # WebUI: "waiting_device" names the uptime cadence instead of a flat "no device" while
  # broadcasts are unverified (the 09:56 report: codec active, helper not yet looked again).
  grep -qF "bt_l_nodevice_cadence" "$ROOT/webroot/index.html" || fail 'waiting_device wording'
  for f in "$ROOT"/webroot/i18n/*.json; do grep -q '"bt_l_nodevice_cadence": ".*{t}' "$f" || fail "locale ${f##*/}"; done
  echo 'PASS bt codec boot launcher: boot and WebUI run the same apply with the same config; abr/192 reaches the watcher as "watch abr <state> 192"; one watcher on repeat; stale PID records restart without killing the unrelated process; Auto stops it; no inherited retained state; waiting_device names the uptime cadence'
)

t_update_desc_no_rewrite_runtime() (
# R2 audit (3.4): a profile switch called asb_update_desc on every pass - five rewrites of
# module.prop per switch even when the line was already right (and a reader can catch the
# file half-written). Both copies (profile_core.sh wins when sourced, asb_utils.sh otherwise)
# now leave the file alone when the description line is unchanged and still write a change.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL update desc no rewrite: $*" >&2; exit 1; }
for src in runtime/profile_core.sh runtime/asb_utils.sh; do
  M="$T/mod"; rm -rf "$M"; mkdir -p "$M"
  { echo 'MODDIR="$1"'; sed -n '/^asb_update_desc() {/,/^}/p' "$ROOT/$src"; echo 'asb_update_desc'; } > "$T/desc.sh"
  printf 'id=asb\ndescription=[Battery 🔋 active ✅]\nversion=1\n' > "$M/module.prop"
  printf 'battery\n' > "$M/current_profile"
  touch -d @1000000000 "$M/module.prop"
  bash "$T/desc.sh" "$M"; bash "$T/desc.sh" "$M"
  [ "$(stat -c %Y "$M/module.prop")" = 1000000000 ] || fail "$src rewrote an unchanged module.prop"
  [ ! -e "$M/module.prop.tmp" ] || fail "$src left a temp file"
  printf 'smart\n' > "$M/current_profile"
  chmod 0640 "$M/module.prop"; ino="$(stat -c %i "$M/module.prop")"
  bash "$T/desc.sh" "$M"
  grep -qxF 'description=[Smart Mode 🤖 active ✅]' "$M/module.prop" || fail "$src did not write a change: $(cat "$M/module.prop")"
  [ "$(sed -n 1p "$M/module.prop")" = id=asb ] && [ "$(sed -n 3p "$M/module.prop")" = version=1 ] || fail "$src touched other lines"
  # 06.12 log 5927: a reader caught module.prop truncated. A change is a rename of a full file
  # (new inode), with the old mode kept.
  [ "$(stat -c %i "$M/module.prop")" != "$ino" ] || fail "$src rewrote module.prop in place"
  [ "$(stat -c %a "$M/module.prop")" = 640 ] || fail "$src lost the mode: $(stat -c %a "$M/module.prop")"
  [ ! -e "$M/module.prop.tmp" ] || fail "$src left a temp file after a change"
done
# The fallback in apply_profile.sh and the status line writer do the same.
M="$T/mod"; rm -rf "$M"; mkdir -p "$M"
printf 'id=asb\ndescription=[Battery 🔋 active ✅]\nversion=1\n' > "$M/module.prop"; chmod 0640 "$M/module.prop"
ino="$(stat -c %i "$M/module.prop")"
{ echo 'MODDIR="$1"'; sed -n '/^asb_update_desc_fallback() {/,/^}/p' "$ROOT/apply_profile.sh"; echo 'asb_update_desc_fallback smart'; } > "$T/fb.sh"
bash "$T/fb.sh" "$M"
grep -qxF 'description=[Smart Mode 🤖 active ✅]' "$M/module.prop" || fail "apply_profile.sh fallback did not write: $(cat "$M/module.prop")"
[ "$(stat -c %i "$M/module.prop")" != "$ino" ] && [ "$(stat -c %a "$M/module.prop")" = 640 ] && [ ! -e "$M/module.prop.tmp" ] \
  || fail "apply_profile.sh fallback is not an atomic rename with the mode kept"
for src in runtime/asb_utils.sh runtime/profile_core.sh apply_profile.sh runtime/asb_module_desc.sh; do
  grep -q '&& cat "$MODDIR/module.prop.tmp" > "$MODDIR/module.prop"$\|^    cat "$_amd_prop.tmp" > "$_amd_prop"$' "$ROOT/$src" && fail "$src still truncates module.prop in place"
  grep -q 'mv -f "$\(MODDIR/module.prop.tmp" "$MODDIR/module.prop\|_amd_prop.tmp" "$_amd_prop\)"' "$ROOT/$src" || fail "$src has no atomic rename"
done
echo 'PASS update desc no rewrite: an unchanged description leaves module.prop untouched (both copies); a change is written as an atomic rename that keeps the mode (all writers)'
)

t_profile_locks_stale_runtime() (
# Issue #29: apply_profile.sh's locks could outlive a crashed holder and the old and new profile
# workers could overlap.
#  - the epoch lock had no owner: one crash inside it and every later switch failed with
#    "epoch lock unavailable" until a reboot;
#  - the worker lock was broken only for a dead pid: a holder that died before writing its pid,
#    or whose pid was given to another process, kept it forever;
#  - a worker killed by a newer one ran its TERM trap (unlock) and went on applying without
#    the lock, and its unlock could remove the newer worker's lock;
#  - the newer worker gave up after 10 s while the old one was still finishing.
# The functions are taken from apply_profile.sh itself.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"
fail=0; f() { echo "FAIL profile locks stale: $*" >&2; fail=1; }
trap 'kill ${keep:-} ${old:-} 2>/dev/null; rm -rf "$T"' EXIT
A="$ROOT/apply_profile.sh"
for fn in profile_lock_owner_live profile_lock_age profile_lock_stale profile_next_epoch profile_epoch_current profile_worker_lock profile_worker_unlock; do
  grep -q "^$fn() {" "$A" || f "apply_profile.sh has no $fn"
done
sed -n '/^profile_lock_owner_live() {/,/^}/p; /^profile_lock_age() {/,/^}/p; /^profile_lock_stale() {/,/^}/p; /^profile_next_epoch() {/,/^}/p; /^profile_epoch_current() {/,/^}/p; /^profile_worker_lock() {/,/^}/p; /^profile_worker_unlock() {/,/^}/p' "$A" > "$T/fns.sh"
run() { # $1 shell code, with the functions, in a process named apply_profile.sh
  printf 'STATE_DIR=%s\nEPOCH_FILE=%s/epoch\nEPOCH_LOCK=%s/epoch.lock\nWORKER_LOCK=%s/worker.lock\nPIDFILE=%s/worker.pid\nasb_log() { echo "$*" >> %s/log; }\n. %s/fns.sh\n%s\n' \
    "$T" "$T" "$T" "$T" "$T" "$T" "$T" "$1" > "$T/apply_profile.sh"
  timeout 30 sh "$T/apply_profile.sh"
}
old_dir() { mkdir -p "$1"; touch -d '2 minutes ago' "$1"; }
# Epoch lock left by a crash with no pid: taken over after the grace.
old_dir "$T/epoch.lock"
out="$(run 'profile_next_epoch 0.1 3')" || f "an ownerless epoch lock from a crash blocked every later switch"
[ "$out" = 1 ] || f "epoch after a stale lock: $out"
[ ! -e "$T/epoch.lock" ] || f "the epoch lock was left behind"
# Epoch lock of a dead pid: taken over at once.
mkdir -p "$T/epoch.lock"; echo 999999 > "$T/epoch.lock/pid"
run 'profile_next_epoch 0.1 2' >/dev/null || f "an epoch lock of a dead process blocked the switch"
# Epoch lock of a live profile process: respected.
mkdir -p "$T/holder"; printf 'sleep 60\n' > "$T/holder/apply_profile.sh"
sh "$T/holder/apply_profile.sh" & keep=$!
sleep 0.2
mkdir -p "$T/epoch.lock"; echo "$keep" > "$T/epoch.lock/pid"
run 'profile_next_epoch 0.1 2' >/dev/null && f "the epoch lock of a live profile process was broken"
rm -rf "$T/epoch.lock"
# Worker lock: no pid and old (holder died between mkdir and writing it) -> taken over.
old_dir "$T/worker.lock"
run 'profile_worker_lock 2 && cat "$WORKER_LOCK/pid"' >/dev/null || f "an ownerless worker lock from a crash was never broken"
# Worker lock whose pid now belongs to another process (not apply_profile.sh) -> taken over.
sleep 60 & other=$!
mkdir -p "$T/worker.lock"; echo "$other" > "$T/worker.lock/pid"
run 'profile_worker_lock 2' >/dev/null || f "a worker lock whose pid was reused kept the lock"
kill "$other" 2>/dev/null
# A live profile worker's lock is respected, and unlock only removes one's own lock.
mkdir -p "$T/worker.lock"; echo "$keep" > "$T/worker.lock/pid"
run 'profile_worker_lock 2' >/dev/null && f "the lock of a live worker was broken"
run 'profile_worker_unlock'
[ "$(cat "$T/worker.lock/pid" 2>/dev/null)" = "$keep" ] || f "unlock removed another worker's lock"
# A newer worker waits for an old one that is still finishing (more than 10 s).
( sleep 12; rm -rf "$T/worker.lock" ) &
run 'profile_worker_lock 60' >/dev/null || f "the newer worker gave up while the old one was finishing"
kill "$keep" 2>/dev/null
# run_worker: a TERM ends the worker after its unlock instead of applying on without the lock.
grep -q "^  trap 'profile_worker_unlock; exit 0' HUP INT TERM\$" <(sed -n '/^run_worker() {/,/^}/p' "$A") || f "a killed worker goes on applying without the lock"
sed -n '/^run_worker() {/,/^}/p' "$A" | grep -q "trap 'profile_worker_unlock' EXIT HUP INT TERM" && f "the old TERM trap is still there"
sed -n '/^run_worker() {/,/^}/p' "$A" | grep -q 'profile_worker_lock 60' || f "the worker does not wait for an old worker that is finishing"
[ "$fail" = 0 ] && echo "PASS profile locks stale: an epoch or worker lock left by a crashed holder (no pid, dead pid, reused pid) is taken over, a live holder is respected, unlock removes only its own lock, a newer worker waits for one that is finishing, a killed worker stops"
[ "$fail" = 0 ]
)

t_profile_worker_pid_identity_runtime() (
# R2 audit (3.1): worker.pid was written at spawn and never removed when the worker finished,
# so a later profile switch sent SIGTERM - as root - to whatever process had been given that
# PID since. kill_prev_worker now signals the PID only while it is still an apply_profile.sh
# process, and a finishing worker removes the file when it still names itself.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"
fail() { echo "FAIL profile worker pid identity: $*" >&2; exit 1; }
PIDFILE="$T/worker.pid"; WORKER_LOCK="$T/lock"
eval "$(sed -n '/^profile_worker_unlock() {/,/^}/p; /^kill_prev_worker() {/,/^}/p' "$ROOT/apply_profile.sh")"
sleep 300 >/dev/null 2>&1 </dev/null & other=$!
trap 'kill "$other" "${w:-}" 2>/dev/null; rm -rf "$T"; true' EXIT
echo "$other" > "$PIDFILE"
kill_prev_worker
sleep 0.2
kill -0 "$other" 2>/dev/null || fail 'a reused PID (not a profile worker) was killed'
[ ! -e "$PIDFILE" ] || fail 'the stale pid file was kept'
printf 'trap "echo term > %s/term; exit 0" TERM\nn=0; while [ $n -lt 300 ]; do sleep 1; n=$((n + 1)); done\n' "$T" > "$T/apply_profile.sh"
sh "$T/apply_profile.sh" --worker smart manual 7 >/dev/null 2>&1 </dev/null & w=$!
sleep 0.2
echo "$w" > "$PIDFILE"
kill_prev_worker
n=0; while [ ! -e "$T/term" ] && [ $n -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
[ -e "$T/term" ] || { kill -9 "$w" 2>/dev/null; fail 'the previous worker was not signalled'; }
echo "$$" > "$PIDFILE"; mkdir -p "$WORKER_LOCK"; profile_worker_unlock
[ ! -e "$PIDFILE" ] || fail 'a finishing worker left its pid file'
echo 999999 > "$PIDFILE"; profile_worker_unlock
[ -e "$PIDFILE" ] || fail 'a worker removed a newer worker'"'"'s pid file'
echo 'PASS profile worker pid identity: a reused PID is never signalled, a real previous worker still is, a finished worker clears only its own pid file'
)

t_abi32_not_installed_runtime() (
# V66 test35: a phone with no 32-bit ABI gets no 32-bit Zygisk/DSP files; everything that
# reports them says why instead of calling them missing, and nothing tries to use them.
# Executes the real installer functions, the real ABI switch, the real Zygisk report and the
# real asbdiag block against a fake getprop.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
I="$ROOT/common/install.sh"
fail() { echo "FAIL abi32 not installed: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/bin"
cat > "$T/bin/getprop" <<'GP'
#!/bin/sh
case "$1" in
  ro.product.cpu.abilist) printf '%s\n' "${FAKE_ABILIST-arm64-v8a}" ;;
  ro.product.cpu.abilist32) printf '%s\n' "${FAKE_ABILIST32-}" ;;
  ro.zygote) printf '%s\n' "${FAKE_ZYGOTE-zygote64}" ;;
  *) echo ;;
esac
GP
chmod 0755 "$T/bin/getprop"
PATH="$T/bin:$PATH"; export PATH
ASB_ABI32_KEEP="$T/abi32_keep"; export ASB_ABI32_KEEP
sed -n '/^asb_abi32_absent() {/,/^}/p; /^asb_prune_abi32() {/,/^}/p; /^asb_install_dsp_lib() {/,/^}/p' "$I" > "$T/fn.sh"
grep -q '^asb_prune_abi32() {' "$T/fn.sh" && grep -q '^asb_install_dsp_lib() {' "$T/fn.sh" || fail 'installer functions not found'
grep -q '^	asb_prune_abi32$' "$I" || fail 'the installer never calls the prune'
ui_print() { printf '%s\n' "$1" >> "$T/ui.log"; }
asb_pick_dsp_abi() { printf 'aidl_v3'; }
. "$T/fn.sh"
stage() {
  MODPATH="$T/m_$1"; rm -rf "$MODPATH"; mkdir -p "$MODPATH/zygisk" "$MODPATH/bin"
  printf 'z64' > "$MODPATH/zygisk/arm64-v8a.so"; printf 'z32-library' > "$MODPATH/zygisk/armeabi-v7a.so"
  for v in v2 v3 legacy; do printf "dsp-$v-64" > "$MODPATH/bin/libasbdsp_$v.so"; printf "dsp-$v-32" > "$MODPATH/bin/libasbdsp_${v}_32.so"; done
  unset ASB_ABI32_ABSENT
  asb_install_dsp_lib || fail "$1: DSP library not staged"
  asb_prune_abi32
}
# 1. 64-bit only: the 32-bit files go, the 64-bit ones stay, the marker says why.
FAKE_ABILIST=arm64-v8a FAKE_ABILIST32= FAKE_ZYGOTE=zygote64; export FAKE_ABILIST FAKE_ABILIST32 FAKE_ZYGOTE
stage only64
M="$T/m_only64"
for f in zygisk/armeabi-v7a.so bin/libasbdsp_v2_32.so bin/libasbdsp_v3_32.so bin/libasbdsp_legacy_32.so system/vendor/lib/soundfx/libasbdsp.so; do
  [ ! -e "$M/$f" ] || fail "64-bit-only phone kept $f"
done
[ ! -d "$M/system/vendor/lib" ] || fail 'an empty /vendor/lib overlay directory was left (one more magic-mount point)'
for f in zygisk/arm64-v8a.so bin/libasbdsp_v2.so bin/libasbdsp_v3.so bin/libasbdsp_legacy.so; do
  [ -s "$M/$f" ] || fail "64-bit-only phone lost $f"
done
cmp -s "$M/bin/libasbdsp_v3.so" "$M/system/vendor/lib64/soundfx/libasbdsp.so" || fail 'the 64-bit DSP copy was not staged'
grep -qx 'reason=no_32bit_abi' "$M/abi32_not_installed" || fail 'marker reason missing'
grep -qx 'files=zygisk/armeabi-v7a.so bin/libasbdsp_legacy_32.so bin/libasbdsp_v2_32.so bin/libasbdsp_v3_32.so' "$M/abi32_not_installed" \
  || fail "marker file list: $(cat "$M/abi32_not_installed")"
grep -qx 'bytes=42' "$M/abi32_not_installed" || fail "marker byte count: $(cat "$M/abi32_not_installed")"
grep -q '32-bit libraries not installed: this phone has no 32-bit ABI' "$T/ui.log" || fail 'installer did not say what it left out'
# 2-4. Anything that is not a certain "no 32-bit ABI" keeps every file and leaves no marker.
for case_ in 'armeabi-v7a,armeabi zygote64_32' ' zygote64_32' ' zygote32' 'armeabi-v7a zygote64'; do
  FAKE_ABILIST32="${case_%% *}"; FAKE_ZYGOTE="${case_#* }"; export FAKE_ABILIST32 FAKE_ZYGOTE
  printf stale > "$T/stale"; stage keep; M="$T/m_keep"
  [ -s "$M/zygisk/armeabi-v7a.so" ] && [ -s "$M/bin/libasbdsp_v3_32.so" ] || fail "[$case_] 32-bit files removed"
  cmp -s "$M/bin/libasbdsp_v3_32.so" "$M/system/vendor/lib/soundfx/libasbdsp.so" || fail "[$case_] 32-bit DSP copy not staged"
  [ ! -e "$M/abi32_not_installed" ] || fail "[$case_] marker written"
done
FAKE_ABILIST= FAKE_ABILIST32= FAKE_ZYGOTE=; export FAKE_ABILIST FAKE_ABILIST32 FAKE_ZYGOTE
stage silent; [ -s "$T/m_silent/zygisk/armeabi-v7a.so" ] || fail 'a getprop that answers nothing removed the 32-bit files'
FAKE_ABILIST=arm64-v8a; export FAKE_ABILIST; : > "$ASB_ABI32_KEEP"
stage kept; [ -s "$T/m_kept/zygisk/armeabi-v7a.so" ] || fail 'abi32_keep did not keep the 32-bit files'
rm -f "$ASB_ABI32_KEEP"
# A reinstall on a phone WITH a 32-bit ABI clears an old marker.
M="$T/m_only64"; FAKE_ABILIST32=armeabi-v7a; export FAKE_ABILIST32; unset ASB_ABI32_ABSENT
MODPATH="$M" asb_prune_abi32; [ ! -e "$M/abi32_not_installed" ] || fail 'stale marker kept'
printf 'reason=no_32bit_abi\nfiles=zygisk/armeabi-v7a.so\nbytes=11\n' > "$M/abi32_not_installed"
# 5. The DSP ABI switch never looks for a 32-bit copy that is not there, and says why.
mkdir -p "$M/config" "$M/runtime"; : > "$M/config/governor.conf"
FAKE_ABILIST32=; export FAKE_ABILIST32
out="$(MODDIR="$M" sh "$ROOT/runtime/asb_dsp_abi_apply.sh" aidl_v2)" || fail "ABI switch failed: $out"
printf '%s\n' "$out" | grep -q 'staged the aidl_v2 effect (1 lib(s))' || fail "ABI switch: $out"
printf '%s\n' "$out" | grep -q '32-bit copy not staged: this phone has no 32-bit ABI' || fail "ABI switch did not say why: $out"
cmp -s "$M/bin/libasbdsp_v2.so" "$M/system/vendor/lib64/soundfx/libasbdsp.so" || fail 'ABI switch did not stage the 64-bit library'
[ ! -e "$M/system/vendor/lib/soundfx/libasbdsp.so" ] || fail 'ABI switch created a 32-bit copy'
FAKE_ABILIST32=armeabi-v7a; export FAKE_ABILIST32
out="$(MODDIR="$M" sh "$ROOT/runtime/asb_dsp_abi_apply.sh" aidl_v3)" || fail "ABI switch failed after a 32-bit ABI appeared: $out"
printf '%s\n' "$out" | grep -q 'reinstall ASB to add it' || fail "a phone that gained a 32-bit ABI is not told to reinstall: $out"
[ ! -e "$M/system/vendor/lib/soundfx/libasbdsp.so" ] || fail 'a 32-bit copy appeared from nowhere'
# 6. The Zygisk report: installed_abis stays honest, the new field explains the absence.
FAKE_ABILIST32=; export FAKE_ABILIST32
: > "$T/zout"
( _read() { [ -r "$1" ] && cat "$1" 2>/dev/null; }; _emit() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$T/zout"; }
  MODDIR="$M"; PROC="$T/proc"; DATA="$T/data"; ASB_ZYGISK_DIR="$T/data/asb/zygisk_observer"; ASB_ZYGISK_RUN_DIR="$T/run"
  mkdir -p "$PROC" "$ASB_ZYGISK_DIR" "$ASB_ZYGISK_RUN_DIR"
  . "$ROOT/runtime/asb_zygisk_info.sh"; _asb_zygisk_info ) >/dev/null 2>&1 || true
grep -Fqx "$(printf 'zygisk_observer\tinstalled_abis\tarm64-v8a')" "$T/zout" || fail "installed_abis: $(grep abis "$T/zout")"
grep -Fqx "$(printf 'zygisk_observer\tabi32\tnot installed: this phone has no 32-bit ABI')" "$T/zout" || fail "abi32: $(grep abi32 "$T/zout")"
# 7. asbdiag: a note on a 64-bit-only phone, a FAIL that names the reinstall if a 32-bit ABI appears.
D="$ROOT/tools/asb_diag.sh"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail 'tools/asb_diag.sh and system/bin/asbdiag differ'
sed -n '/^# V66 test35: on a phone with no 32-bit ABI/,/^fi$/p' "$D" > "$T/diag.sh"
[ -s "$T/diag.sh" ] || fail 'asbdiag 32-bit block not found'
run_diag() ( NOTE() { printf 'NOTE %s\n' "$1"; }; V() { printf 'V %s|%s|%s\n' "$1" "$2" "$3"; }; MODDIR="$M"; . "$T/diag.sh" )
FAKE_ABILIST32=; export FAKE_ABILIST32
run_diag | grep -q '^NOTE 32-bit library: not installed - this phone has no 32-bit ABI (zygisk/armeabi-v7a.so; 11 bytes saved)$' || fail "asbdiag note: $(run_diag)"
FAKE_ABILIST32=armeabi-v7a; export FAKE_ABILIST32
run_diag | grep -q '^V 32-bit libraries for the 32-bit ABI (armeabi-v7a)|installed|left out at install' || fail "asbdiag gained-ABI verdict: $(run_diag)"
grep -q 'case "$(_asb_zdiag_field abi32)" in installed|unknown|' "$D" || fail 'asbdiag Zygisk section does not print the 32-bit state'
echo 'PASS abi32 not installed: 64-bit-only phone gets no 32-bit Zygisk/DSP files (marker with files and bytes), every unclear case keeps them, ABI switch/Zygisk report/asbdiag explain it and a gained 32-bit ABI fails closed with a reinstall hint'
)

t_tmpfs_log_cap_runtime() (
# V66 test35 (stage 0 of the lightening plan): runtime_apply.log and apply_profile.log live on
# tmpfs (RAM) and grew for the whole uptime. Executes the real cap under the host shell and
# under sh: past 256 KB the log keeps its head (asbdiag's boot lines) and its tail, one marker
# carries the removed counts, and asbdiag's governor-death total stays the same.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
C="$ROOT/runtime/asb_log_cap.sh"
fail() { echo "FAIL tmpfs log cap: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
L="$T/runtime_apply.log"
fill() {
  awk -v n="$1" -v d="$2" 'BEGIN {
    for (i = 1; i <= n; i++) {
      if (i % (int(n / (d + 1)) + 1) == 0 && d-- > 0) printf "[2026-12-02T10:%02d:00] governor: pid %d had died without a clean stop - restarted (1 in 30 min)\n", i % 60, 1000 + i
      else printf "[2026-12-02T10:%02d:00] pass %06d: wakeup blocker apply auto - nothing changed on this tick, a filler line\n", i % 60, i
    }
  }' >> "$L"
}
diag_deaths() {
  sed -n "/^_gdr=\"\$(grep -c 'governor: pid/,/^_gdr=\$((/p" "$ROOT/tools/asb_diag.sh" \
    | sed "s#/dev/.asb_profile_state/runtime_apply.log#$L#g" > "$T/gdr.sh"
  [ "$(wc -l < "$T/gdr.sh")" -eq 4 ] || fail "asbdiag death count block not found: $(cat "$T/gdr.sh")"
  sh -c '. "$1"; echo "$_gdr"' _ "$T/gdr.sh"
}
for SH in sh bash; do
  : > "$L"
  printf '[2026-12-02T10:00:00] boot: post-boot policy took 4321 ms\n[2026-12-02T10:00:01] soter_fix: result=ok\n' >> "$L"
  fill 3300 7
  LC_ALL=C awk '{ p += length($0) + 1; if (p > 65536) exit; print }' "$L" > "$T/head.want"
  hw="$(wc -c < "$T/head.want")"
  printf '[2026-12-02T11:00:00] governor: pid 77 had died without a clean stop - restarted (1 in 30 min)\n[2026-12-02T11:00:01] the very last line\n' >> "$L"
  before_deaths="$(diag_deaths)"; [ "$before_deaths" = 8 ] || fail "$SH: fixture has $before_deaths deaths"
  tail -n 5 "$L" > "$T/tail.want"
  sz0="$(wc -c < "$L")"; [ "$sz0" -gt 262144 ] || fail "fixture too small: $sz0"
  $SH -c '. "$1"; asb_log_cap "$2"' _ "$C" "$L"
  sz1="$(wc -c < "$L")"
  [ "$sz1" -le 200704 ] && [ "$sz1" -ge 190000 ] || fail "$SH: capped size $sz1"
  head -c "$hw" "$L" | cmp -s - "$T/head.want" || fail "$SH: the head of the log changed"
  grep -q 'post-boot policy took 4321 ms' "$L" && grep -q 'soter_fix: result=ok' "$L" || fail "$SH: boot lines asbdiag reads were cut"
  tail -n 5 "$L" | cmp -s - "$T/tail.want" || fail "$SH: the tail changed"
  [ "$(grep -c 'asb_log_cap: removed lines=' "$L")" = 1 ] || fail "$SH: marker count"
  [ "$(diag_deaths)" = 8 ] || fail "$SH: asbdiag death total after the cut: $(diag_deaths)"
  # A second cut folds the first marker in: still one marker, nothing counted twice.
  fill 3000 3
  $SH -c '. "$1"; asb_log_cap "$2"' _ "$C" "$L"
  [ "$(grep -c 'asb_log_cap: removed lines=' "$L")" = 1 ] || fail "$SH: second cut left $(grep -c 'asb_log_cap: removed' "$L") markers"
  [ "$(diag_deaths)" = 11 ] || fail "$SH: death total after two cuts: $(diag_deaths)"
  head -c "$hw" "$L" | cmp -s - "$T/head.want" || fail "$SH: the head changed on the second cut"
  removed="$(sed -n 's/.*removed lines=\([0-9]*\).*/\1/p' "$L")"
  [ "$(( removed + $(wc -l < "$L") - 1 ))" -eq 6304 ] || fail "$SH: removed+kept lines do not add up: $removed + $(wc -l < "$L")"
  # Under the limit: untouched, byte for byte.
  : > "$T/small"; fill_small() { i=0; while [ $i -lt 50 ]; do echo "line $i" >> "$T/small"; i=$((i+1)); done; }; fill_small
  cp "$T/small" "$T/small.want"; $SH "$C" "$T/small"; cmp -s "$T/small" "$T/small.want" || fail "$SH: a small log was changed"
  $SH "$C" "$T/missing" || fail "$SH: a missing log is an error"
done
grep -q '^\[ -r "$MODDIR/runtime/asb_log_cap.sh" \] && \. "$MODDIR/runtime/asb_log_cap.sh"$' "$ROOT/service.sh" || fail 'service.sh does not load the cap'
sed -n '/_wd_last="$_ho_now"/,/^    fi$/p' "$ROOT/service.sh" | grep -q 'asb_log_cap "$ASB_STATE_LOG"' || fail 'the half-hour step does not cap runtime_apply.log'
sed -n '/_wd_last="$_ho_now"/,/^    fi$/p' "$ROOT/service.sh" | grep -q 'asb_log_cap /dev/.asb_profile_state/apply_profile.log' || fail 'the half-hour step does not cap apply_profile.log'
grep -q 'asb_log_cap "$LOGFILE"' "$ROOT/apply_profile.sh" || fail 'apply_profile.sh does not cap its log'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
# While an infinite-log capture runs (live recorder pid in the lock dir), the removed middle goes
# to the capture folder: head + cut + tail is the whole original log, nothing lost.
mkdir -p "$T/lock" "$T/cap"; echo "$$" > "$T/lock/pid"; echo "$T/cap" > "$T/lock/output_dir"
: > "$L"; fill 3300 5; cp "$L" "$T/orig"
ASB_LOG_CAP_CAPTURE_LOCK="$T/lock" sh -c '. "$1"; asb_log_cap "$2"' _ "$C" "$L"
[ "$(wc -c < "$L")" -le 262144 ] || fail 'the log was not capped during a capture'
[ -s "$T/cap/runtime_apply.log.cut.log" ] || fail 'no cut file in the capture folder'
grep -v 'asb_log_cap: removed' "$L" > "$T/kept"
[ "$(cat "$T/kept" "$T/cap/runtime_apply.log.cut.log" | sort | cksum)" = "$(sort "$T/orig" | cksum)" ] || fail 'lines were lost during a capture'
echo 99999999 > "$T/lock/pid"; : > "$L"; fill 3300 5; rm -f "$T/cap/runtime_apply.log.cut.log"
ASB_LOG_CAP_CAPTURE_LOCK="$T/lock" sh -c '. "$1"; asb_log_cap "$2"' _ "$C" "$L"
[ ! -e "$T/cap/runtime_apply.log.cut.log" ] || fail 'a dead recorder pid still received the cut lines'
grep -q 'cp "/dev/.asb_profile_state/$_rl" "$LK_OUT_DIR/$_rl"' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail 'the infinite log does not bundle the runtime logs'
grep -q 'runtime_apply.log.cut.log' "$ROOT/tools/logkit/_asb_logkit_common.sh" || fail 'the drift summary ignores the cut lines'
echo 'PASS tmpfs log cap: during an infinite-log capture the removed lines go to the capture folder (head + cut + tail = the whole log); the infinite log bundles runtime_apply/apply_profile and its drift summary'
echo 'PASS tmpfs log cap: past 256 KB head (boot lines) and tail kept, one marker carries removed lines/bytes/deaths, asbdiag death total unchanged across two cuts, small logs untouched, wired into the half-hour pass and apply_profile'
)

t_ten_minute_fold_runtime() (
# V66 test35: the LSPosed modules-log sweep and the aggressive background-trim six-hour pass
# lost their own loops (each a shell plus a sleep for the whole uptime) and ride the existing
# five-minute pass every second tick. Executes the real block of that pass and the real
# bg_trim functions over simulated ticks: same ten-minute cadence, same six hours of wall time,
# same stop conditions, and nothing at all when the cards are off.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/service.sh"
fail() { echo "FAIL ten-minute fold: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
# No loop of their own any more.
! grep -q 'sleep 600$' "$S" || fail 'a sleep-600 loop is back'
grep -c 'asb_lsposed.sh" sweep' "$S" | grep -qx 1 || fail 'the sweep is started from more than one place'
! sed -n '/^asb_bg_trim_periodic() {/,/^}/p' "$S" | grep -q 'while' || fail 'asb_bg_trim_periodic still loops'
# The ten-minute block of the five-minute pass, exactly as shipped.
sed -n '/^    _p10=\$(( \${_p10:-0} + 1 ))$/,/^    \[ \$(( _ho_now - _wd_last )) -ge 1800 \]/p' "$S" | sed '$d' > "$T/p10.sh"
[ "$(wc -l < "$T/p10.sh")" -gt 10 ] || fail 'ten-minute block not found'
[ "$(grep -n '^    _p10=' "$S" | head -1 | cut -d: -f1)" -lt "$(grep -n '_wd_last="\$_ho_now"' "$S" | head -1 | cut -d: -f1)" ] \
  || fail 'the ten-minute block runs only on the half-hour step'
sed -n '/^ASB_BG_PERIODIC=/p; /^asb_bg_trim_periodic() {/,/^}/p; /^asb_bg_trim_periodic_tick() {/,/^}/p' "$S" > "$T/bg.sh"
grep -q '^asb_bg_trim_periodic_tick() {' "$T/bg.sh" || fail 'bg_trim tick not found'
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/lspd"
printf '#!/bin/sh\necho "sweep $*" >> "%s/calls"\n' "$T" > "$T/mod/runtime/asb_lsposed.sh"
{
  echo "MODDIR='$T/mod'; ASB_LSPD_DIR='$T/lspd'; ASB_BG_PERIODIC='$T/bgp'; C='$T/calls'"
  echo 'sleep() { :; }'
  echo 'asb_bg_trim_apply_buckets() { echo apply >> "$C"; }'
  echo 'asb_bg_trim_screen_off() { [ "${SCREEN_OFF:-0}" = 1 ]; }'
  echo 'asb_bg_trim_reclaim_once() { echo reclaim >> "$C"; }'
  echo 'asb_bg_bucket_restore() { echo restore >> "$C"; }'
  echo ". '$T/bg.sh'"
  echo "tick() { _ho_now=\"\$1\"; . '$T/p10.sh'; echo \"tick \$1\" >> \"\$C\"; }"
  echo 'ticks() { t=$1; while [ "$t" -le "$2" ]; do tick "$t"; t=$((t + 300)); done; }'
} > "$T/run.sh"
for SH in bash sh; do
  # LSPosed: keep -> nothing; off -> a sweep on every second tick; no LSPosed -> nothing.
  : > "$T/calls"; printf 'lsposed_verbose=keep\nBG_TRIM_LEVEL=safe\n' > "$T/mod/config/governor.conf"
  $SH -c ". '$T/run.sh'; ticks 1000 2500"
  ! grep -q '^sweep' "$T/calls" || fail "$SH: keep swept"
  : > "$T/calls"; printf 'lsposed_verbose=off\nBG_TRIM_LEVEL=safe\n' > "$T/mod/config/governor.conf"
  $SH -c ". '$T/run.sh'; ticks 1000 2500"
  [ "$(tr '\n' ' ' < "$T/calls")" = 'tick 1000 sweep sweep tick 1300 tick 1600 sweep sweep tick 1900 tick 2200 sweep sweep tick 2500 ' ] \
    || fail "$SH: sweep cadence: $(tr '\n' ' ' < "$T/calls")"
  rmdir "$T/lspd"; : > "$T/calls"
  $SH -c ". '$T/run.sh'; ticks 1000 2500"
  ! grep -q '^sweep' "$T/calls" || fail "$SH: swept without LSPosed"
  mkdir -p "$T/lspd"
  # bg_trim aggressive: armed at boot, first pass after six hours of WALL time, then every six.
  : > "$T/calls"; rm -f "$T/bgp"; printf 'lsposed_verbose=keep\nBG_TRIM_LEVEL=aggressive\n' > "$T/mod/config/governor.conf"
  $SH -c ". '$T/run.sh'; date() { echo 100000; }; asb_bg_trim_periodic; unset -f date; ticks 100300 144000"
  [ "$(grep -c '^apply$' "$T/calls")" = 2 ] || fail "$SH: six-hour passes in 44000 s: $(grep -c '^apply$' "$T/calls")"
  first="$(awk '/^apply$/ { print t; exit } /^tick/ { t = $2 }' "$T/calls")"
  [ "$first" -ge 121300 ] && [ "$first" -le 121900 ] || fail "$SH: first pass after tick $first, want six hours after 100000 within ten minutes"
  ! grep -q '^reclaim$' "$T/calls" || fail "$SH: reclaimed with the screen on"
  : > "$T/calls"; echo 100000 > "$T/bgp"
  $SH -c ". '$T/run.sh'; SCREEN_OFF=1; ticks 121600 121900"
  grep -q '^reclaim$' "$T/calls" || fail "$SH: no screen-off reclaim on the six-hour pass"
  # Switched to safe: the pass stops for good, the boot-time buckets stand.
  : > "$T/calls"; echo 100000 > "$T/bgp"; printf 'BG_TRIM_LEVEL=safe\n' > "$T/mod/config/governor.conf"
  $SH -c ". '$T/run.sh'; ticks 121600 121900; ticks 200000 200300"
  if grep -q '^apply$\|^restore$' "$T/calls" || [ -e "$T/bgp" ]; then fail "$SH: safe did not stop the pass: $(tr '\n' ' ' < "$T/calls")"; fi
  # Switched off: buckets handed back once, then nothing.
  : > "$T/calls"; echo 100000 > "$T/bgp"; printf 'BG_TRIM_LEVEL=off\n' > "$T/mod/config/governor.conf"
  $SH -c ". '$T/run.sh'; ticks 121600 121900; ticks 200000 200300"
  [ "$(grep -c '^restore$' "$T/calls")" = 1 ] && ! grep -q '^apply$' "$T/calls" && [ ! -e "$T/bgp" ] \
    || fail "$SH: off: $(tr '\n' ' ' < "$T/calls")"
  # Never armed (not aggressive at boot): nothing runs and the config is not even read.
  : > "$T/calls"; rm -f "$T/bgp"; printf 'lsposed_verbose=keep\nBG_TRIM_LEVEL=aggressive\n' > "$T/mod/config/governor.conf"
  rmdir "$T/lspd"
  $SH -c ". '$T/run.sh'; grep() { echo grep >> \"\$C\"; }; ticks 121600 122200; ticks 500000 500300"
  ! grep -q '^grep$\|^apply$\|^restore$\|^sweep' "$T/calls" || fail "$SH: an idle pass read the config or ran: $(tr '\n' ' ' < "$T/calls")"
  mkdir -p "$T/lspd"
done
echo 'PASS ten-minute fold: LSPosed sweep and the bg_trim six-hour pass ride every second five-minute tick (same 10-min cadence, same 6 h wall time, same stop on safe/off); nothing runs with the cards off'
)

_c_live_update_governor_stub() {
  cat <<'ASB_C_EOF'
/* Stands in for the native governor in the live-update tests: argv0 is the module's bin/asb
 * and there is no argument, exactly like the real daemon; a clean TERM removes the pid file. */
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
static const char *pidfile;
static void on_term(int s) { (void)s; if (pidfile) unlink(pidfile); _exit(0); }
int main(void) {
    pidfile = getenv("ASB_GOV_PIDFILE");
    signal(SIGTERM, on_term);
    if (pidfile) { FILE *f = fopen(pidfile, "w"); if (f) { fprintf(f, "%d\n", (int)getpid()); fclose(f); } }
    for (;;) pause();
    return 0;
}
ASB_C_EOF
}

# Shared fixture for the live-update tests: a module dir whose service.sh starts the shapes a
# real stack has (forked loops, a resident watcher, the governor through nice), plus the real
# runtime helpers under test.
_live_update_fixture() {
  _lf_mod="$1"; _lf_root="$2"
  mkdir -p "$_lf_mod/runtime" "$_lf_mod/bin" "$_lf_mod/config"
  for _lf_f in runtime/asb_lifecycle.sh runtime/asb_update_apply.sh runtime/asb_hot_apply.sh runtime/asb_config_safe.sh emulated-soft-reboot.sh; do
    if [ -f "$_lf_root/$_lf_f" ]; then cp "$_lf_root/$_lf_f" "$_lf_mod/$_lf_f"; fi
  done
  cp "$_lf_root/config/governor.conf.shipped" "$_lf_mod/config/governor.conf"
  cp "$_lf_root/config/governor.conf.shipped" "$_lf_mod/config/governor.conf.shipped"
  printf 'id=AutoSystemBoost\nversion=V9-test1\nversionCode=9\n' > "$_lf_mod/module.prop"
  printf 'balanced\n' > "$_lf_mod/current_profile"
  printf 'while :; do sleep 1; done\n' > "$_lf_mod/runtime/asb_net_routes.sh"
  printf 'while :; do sleep 1; done\n' > "$_lf_mod/runtime/asb_media_apply.sh"
  cat > "$_lf_mod/service.sh" <<'SVC'
MODDIR="${0%/*}"
( while :; do sleep 1; done ) &
( trap '' TERM; while :; do sleep 1; done ) &
sh "$MODDIR/runtime/asb_net_routes.sh" watch &
if [ ! -f "$MODDIR/no_governor" ]; then nice -n 10 "$MODDIR/bin/asb" & fi
sleep 600
SVC
}

t_live_update_classifier_runtime() (
# V66 test36 live update, classifier: what an update changes decides how it can take effect.
# Runtime files only -> live; system/bin/asbdiag alone -> live with the terminal copy reported as
# stale; boot-stage files -> quick userspace restart; anything mounted (system/, the partition
# dirs the root manager moved to the module root, deferred_overlay, zygisk) -> reboot. The
# layout link the manager leaves at system/vendor is not content; a mode change of a mounted
# file is content; a file that cannot be hashed fails closed (reboot), never "no change".
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT
fail() { echo "FAIL live update classifier: $*" >&2; exit 1; }
U="$ROOT/runtime/asb_update_apply.sh"
mk() {
  mkdir -p "$1/system/bin" "$1/vendor/etc/audio" "$1/runtime" "$1/zygisk" "$1/webroot"
  echo a > "$1/vendor/etc/audio/mixer_paths.xml"; echo diag > "$1/system/bin/asbdiag"
  echo wrap > "$1/system/bin/asb"; echo pfd > "$1/post-fs-data.sh"; echo svc > "$1/service.sh"
  echo zy > "$1/zygisk/arm64-v8a.so"; echo ui > "$1/webroot/index.html"; echo CPU=1 > "$1/features.conf"
  printf 'id=AutoSystemBoost\nversion=V1\nversionCode=1\n' > "$1/module.prop"
}
for SH in sh bash mksh; do
  command -v "$SH" >/dev/null 2>&1 || continue
  rm -rf "$T/old" "$T/new"; mk "$T/old"; mk "$T/new"
  # The old dir after the root manager's install: vendor/ at the root, system/vendor a link.
  ln -s ../vendor "$T/old/system/vendor"
  c() { "$SH" "$U" classify "$T/old" "$T/new" | tr '\n' ' '; }
  case "$(c)" in "class=live reason=runtime_only detail= cli_stale=0 ") ;; *) fail "$SH identical trees: $(c)" ;; esac
  echo svc2 > "$T/new/service.sh"; echo ui2 > "$T/new/webroot/index.html"; echo r > "$T/new/runtime/x.sh"
  case "$(c)" in "class=live reason=runtime_only detail= cli_stale=0 ") ;; *) fail "$SH runtime change: $(c)" ;; esac
  echo diag2 > "$T/new/system/bin/asbdiag"
  case "$(c)" in *"class=live "*"cli_stale=1 ") ;; *) fail "$SH asbdiag-only change: $(c)" ;; esac
  # The new staging dir keeps system/vendor as a real dir (handle_partition runs after customize).
  mkdir -p "$T/new/system/vendor/etc/audio"; mv "$T/new/vendor/etc/audio/mixer_paths.xml" "$T/new/system/vendor/etc/audio/"; rm -rf "$T/new/vendor"
  case "$(c)" in *"class=live "*) ;; *) fail "$SH partition layout was read as content: $(c)" ;; esac
  echo pfd2 > "$T/new/post-fs-data.sh"
  case "$(c)" in "class=soft reason=boot_stage_changed detail=post-fs-data.sh cli_stale=1 ") ;; *) fail "$SH post-fs-data change: $(c)" ;; esac
  echo pfd > "$T/new/post-fs-data.sh"; echo CPU=0 > "$T/new/features.conf"
  case "$(c)" in *"class=soft "*"detail=features.conf "*) ;; *) fail "$SH features.conf change: $(c)" ;; esac
  echo CPU=1 > "$T/new/features.conf"; echo zy2 > "$T/new/zygisk/arm64-v8a.so"
  case "$(c)" in *"class=reboot reason=zygisk_or_init_changed detail=zygisk/arm64-v8a.so "*) ;; *) fail "$SH zygisk change: $(c)" ;; esac
  echo zy > "$T/new/zygisk/arm64-v8a.so"; chmod 600 "$T/new/system/vendor/etc/audio/mixer_paths.xml"
  case "$(c)" in *"class=reboot reason=overlay_changed detail=system/vendor/etc/audio/mixer_paths.xml "*) ;; *) fail "$SH mode change: $(c)" ;; esac
  chmod --reference="$T/old/vendor/etc/audio/mixer_paths.xml" "$T/new/system/vendor/etc/audio/mixer_paths.xml"; echo b > "$T/new/system/vendor/etc/audio/mixer_paths.xml"
  case "$(c)" in *"class=reboot reason=overlay_changed"*) ;; *) fail "$SH content change: $(c)" ;; esac
  echo a > "$T/new/system/vendor/etc/audio/mixer_paths.xml"; mkdir -p "$T/new/deferred_overlay/x"; echo d > "$T/new/deferred_overlay/x/f"
  case "$(c)" in *"class=reboot reason=overlay_changed detail=deferred_overlay/x/f "*) ;; *) fail "$SH deferred overlay: $(c)" ;; esac
  rm -rf "$T/new/deferred_overlay"; echo wrap2 > "$T/new/system/bin/asb"
  case "$(c)" in *"class=reboot"*) ;; *) fail "$SH system/bin/asb wrapper is mounted, not live: $(c)" ;; esac
  echo wrap > "$T/new/system/bin/asb"
  case "$(c)" in *"class=live "*) ;; *) fail "$SH back to live: $(c)" ;; esac
  # Runtime-written Zygisk state (asb_zygisk.sh, screenshot helper) lives only in the old dir.
  for f in dormant policy classes screenshot.policy policy.tmp classes.rollback.tmp .screenshot-policy.Ab12; do echo x > "$T/old/zygisk/$f"; done
  case "$(c)" in *"class=live "*) ;; *) fail "$SH runtime zygisk state forced a reboot: $(c)" ;; esac
  echo x > "$T/new/zygisk/policy2"
  case "$(c)" in *"class=reboot reason=zygisk_or_init_changed detail=zygisk/policy2 "*) ;; *) fail "$SH runtime filter matched a shipped name: $(c)" ;; esac
  rm -f "$T/new/zygisk/policy2"; echo zy2 > "$T/new/zygisk/arm64-v8a.so"
  case "$(c)" in *"class=reboot reason=zygisk_or_init_changed detail=zygisk/arm64-v8a.so "*) ;; *) fail "$SH library change hidden by the runtime filter: $(c)" ;; esac
  echo zy > "$T/new/zygisk/arm64-v8a.so"
  if [ "$(id -u)" != 0 ]; then
    chmod 000 "$T/new/system/vendor/etc/audio/mixer_paths.xml"
    case "$(c)" in *"class=reboot reason=digest_failed"*) ;; *) fail "$SH unreadable file did not fail closed: $(c)" ;; esac
    chmod --reference="$T/old/vendor/etc/audio/mixer_paths.xml" "$T/new/system/vendor/etc/audio/mixer_paths.xml"
  fi
done
# Bind payloads: one fingerprint, changes with content, "none" without any.
S="$T/state"; mkdir -p "$S"
[ "$(ASB_UPD_STATE_DIR="$S" sh "$U" binds-digest)" = none ] || fail 'binds digest without binds'
mkdir -p "$S/odm_patched/etc"; echo x > "$S/odm_patched/etc/a.xml"; echo '/odm/etc/a.xml' > "$S/odm_bind_manifest.txt"
b1="$(ASB_UPD_STATE_DIR="$S" sh "$U" binds-digest)"; b2="$(ASB_UPD_STATE_DIR="$S" sh "$U" binds-digest)"
[ "$b1" = "$b2" ] && [ "$b1" != none ] || fail "binds digest not stable: $b1 / $b2"
echo y > "$S/odm_patched/etc/a.xml"
[ "$(ASB_UPD_STATE_DIR="$S" sh "$U" binds-digest)" != "$b1" ] || fail 'binds digest blind to a payload change'
echo "PASS live update classifier: runtime-only -> live, asbdiag -> live + stale CLI, boot stage -> quick restart, mounted/zygisk/mode/deferred -> reboot, unreadable -> reboot, binds fingerprinted"
)

t_live_update_prepare_runtime() (
# V66 test36 live update, install-time decision ("prepare", called at the end of customize.sh):
# only a runtime-only update over an enabled previous version on a manager with hot install asks
# for the live path and leaves the request (old settings, migrated keys) in the new dir. No hot
# install -> quick restart on KernelSU, reboot elsewhere; boot stage -> quick restart only when
# the RUNNING version has the hook to stop itself; disabled/removed, changed binds or a missing
# bind fingerprint -> reboot; a first install is recorded as such.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL live update prepare: $*" >&2; exit 1; }
U="$ROOT/runtime/asb_update_apply.sh"
S="$T/state"; mkdir -p "$S"; printf 'boot-1\n' > "$T/boot_id"
mk() {
  rm -rf "$1"; mkdir -p "$1/system/bin" "$1/config"; echo pfd > "$1/post-fs-data.sh"; echo diag > "$1/system/bin/asbdiag"
  printf 'id=AutoSystemBoost\nversion=%s\nversionCode=660\n' "$2" > "$1/module.prop"
  printf 'BG_TRIM_LEVEL=safe\nanim_speed=4\n' > "$1/config/governor.conf"; printf 'smart\n' > "$1/current_profile"
}
prep() { # hot manager binds_before
  ASB_UPD_STATE_DIR="$S" ASB_UPD_BOOT_ID_FILE="$T/boot_id" ASB_UPD_OLD="$T/old" ASB_UPD_NEW="$T/new" \
  ASB_UPD_HOT="$1" ASB_UPD_MANAGER="$2" ASB_UPD_BINDS_BEFORE="$3" ASB_UPD_USER_KEYS="BG_TRIM_LEVEL anim_speed" sh "$U" prepare
}
st() { sed -n "s/^$1=//p" "$S/update_apply.state" | tail -n 1; }
mk "$T/old" V66-test35; mk "$T/new" V66-test36
out="$(prep 1 kernelsu none)"
printf '%s\n' "$out" | grep -qx 'hot=1' || fail "runtime-only + hot install did not ask for live: $out"
[ "$(st status)" = live_requested ] && [ "$(st decision)" = live ] && [ "$(st from_version)" = V66-test35 ] && [ "$(st to_version)" = V66-test36 ] \
  || fail "live state: $(tr '\n' ' ' < "$S/update_apply.state")"
[ "$(st boot_id)" = boot-1 ] || fail 'boot id not recorded'
cmp -s "$T/old/config/governor.conf" "$T/new/.asb_update/old_governor.conf" || fail 'old settings not kept for the carry-over'
[ "$(cat "$T/new/.asb_update/old_current_profile")" = smart ] || fail 'old profile not kept'
[ "$(tr '\n' ' ' < "$T/new/.asb_update/user_keys")" = 'BG_TRIM_LEVEL anim_speed ' ] || fail 'migrated keys not kept'
grep -qx 'from_version=V66-test35' "$T/new/.asb_update/request" || fail 'request file'
cmp -s "$T/old/config/governor.conf" <(printf 'BG_TRIM_LEVEL=safe\nanim_speed=4\n') || fail 'prepare touched the running config'
printf '%s\n' "$out" | grep -q '^ui=- Update: only scripts' || fail "no installer line: $out"
# Magisk/APatch: no live path; KernelSU without hot install: quick restart.
mk "$T/new" V66-test36; out="$(prep 0 magisk none)"
printf '%s\n' "$out" | grep -qx 'hot=0' && [ "$(st status)" = pending_reboot ] && [ "$(st reason)" = no_hot_install ] || fail "magisk: $out / $(st status)"
[ ! -e "$T/new/.asb_update" ] || fail 'a request was left without hot install'
out="$(prep 0 kernelsu none)"; [ "$(st status)" = pending_soft ] && [ "$(st reason)" = no_hot_install ] || fail "kernelsu without hot install: $(st status)"
# Boot stage changed: quick restart offered only when the running version has the hook.
echo pfd2 > "$T/new/post-fs-data.sh"; out="$(prep 1 kernelsu none)"
printf '%s\n' "$out" | grep -qx 'hot=0' && [ "$(st status)" = pending_soft ] && [ "$(st soft_ok)" = 0 ] || fail "boot stage, old without hook: $out"
printf '%s\n' "$out" | grep -q 'cannot stop itself' || fail "installer did not say why: $out"
cp "$ROOT/emulated-soft-reboot.sh" "$T/old/"; out="$(prep 1 kernelsu none)"
[ "$(st soft_ok)" = 1 ] && printf '%s\n' "$out" | grep -q 'quick userspace restart' || fail "boot stage with hook: $out"
out="$(prep 1 apatch none)"; [ "$(st status)" = pending_reboot ] || fail 'apatch boot-stage change is not a reboot'
# Mounted file changed -> reboot.
mk "$T/new" V66-test36; mkdir -p "$T/new/system/vendor/etc"; echo x > "$T/new/system/vendor/etc/a.xml"; out="$(prep 1 kernelsu none)"
printf '%s\n' "$out" | grep -qx 'hot=0' && [ "$(st reason)" = overlay_changed ] && [ "$(st detail)" = system/vendor/etc/a.xml ] || fail "overlay: $out"
# Binds changed or unknown -> reboot.
mk "$T/new" V66-test36; out="$(prep 1 kernelsu 123-4)"; [ "$(st reason)" = bind_payload_changed ] || fail "binds changed: $(st reason)"
out="$(prep 1 kernelsu '')"; [ "$(st reason)" = bind_check_unavailable ] && printf '%s\n' "$out" | grep -qx 'hot=0' || fail "binds unknown: $(st reason)"
# Disabled or removed previous version -> regular path (keeps the disable flag).
touch "$T/old/disable"; out="$(prep 1 kernelsu none)"; [ "$(st reason)" = old_disabled ] && printf '%s\n' "$out" | grep -qx 'hot=0' || fail 'disabled'
rm -f "$T/old/disable"; touch "$T/old/remove"; out="$(prep 1 kernelsu none)"; [ "$(st reason)" = old_marked_for_removal ] || fail 'remove'
rm -f "$T/old/remove"
# First install.
rm -rf "$T/old"; out="$(prep 1 kernelsu none)"
printf '%s\n' "$out" | grep -qx 'hot=0' && [ "$(st status)" = first_install ] || fail "first install: $out"
echo "PASS live update prepare: live only for runtime-only updates over an enabled module with hot install; quick restart / reboot otherwise, with the reason; first install unchanged"
)

t_lifecycle_stop_start_runtime() (
# V66 test36: asb_lifecycle.sh stops exactly ASB's service stack - the service.sh shell and its
# forked loops, a resident watcher, the governor (argv0 bin/asb, no argument) and everything
# they started - and nothing else: a grep naming service.sh, a WebUI job running another
# runtime script, a service.sh of another module dir and the caller survive. A child that
# ignores TERM is KILLed; a fresh scan must then be empty; the stale governor pid file goes.
# start runs service.sh detached with the same command-line shape the manager uses.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"
PIDS=""
# The second module dir's service.sh forks its own loops; killing the parent alone left them
# running after the suite, so its stack is stopped the same way as the module's own.
trap '[ -n "${O:-}" ] && ASB_LC_MODDIR="$O" sh "$M/runtime/asb_lifecycle.sh" stop >/dev/null 2>&1; kill $PIDS 2>/dev/null; MODDIR="$M" ASB_LC_MODDIR="$M" sh "$M/runtime/asb_lifecycle.sh" stop >/dev/null 2>&1; rm -rf "$T"' EXIT
fail() { echo "FAIL lifecycle: $*" >&2; exit 1; }
CC=""; for c in ${HOST_CC:-} gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo 'SKIP lifecycle: no C compiler'; exit 0; }
M="$T/modules/AutoSystemBoost"; O="$T/other/AutoSystemBoost"
_live_update_fixture "$M" "$ROOT"
bash "$0" --source live_update_governor_stub > "$T/gov.c"; "$CC" -O0 -o "$M/bin/asb" "$T/gov.c" || fail 'stub governor'
export ASB_GOV_PIDFILE="$T/governor.pid" ASB_LC_ATTACH="$T/asb_dsp_attach" ASB_LC_MODDIR="$M"
L="$M/runtime/asb_lifecycle.sh"
( cd "$M" && exec sh "$M/service.sh" ) </dev/null >/dev/null 2>&1 &
mkdir -p "$O"; cp "$M/service.sh" "$O/service.sh"; mkdir -p "$O/runtime" "$O/bin"; touch "$O/no_governor"
cp "$M/runtime/asb_net_routes.sh" "$O/runtime/"
( cd "$O" && exec sh "$O/service.sh" ) </dev/null >/dev/null 2>&1 & PIDS="$PIDS $!"
sh "$M/runtime/asb_media_apply.sh" </dev/null >/dev/null 2>&1 & JOB=$!; PIDS="$PIDS $JOB"
sh -c "while :; do sleep 1; done # $M/service.sh" & NAMER=$!; PIDS="$PIDS $NAMER"
i=0; while [ ! -s "$ASB_GOV_PIDFILE" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$ASB_GOV_PIDFILE" ] || fail 'stub governor did not start'
GOV="$(cat "$ASB_GOV_PIDFILE")"
sleep 0.5
cnt="$(sh "$L" count)"
case "$cnt" in "governor=1 service="[1-9]*" attach=0 resident=1 child="[1-9]*) ;; *) fail "count before stop: $cnt" ;; esac
sh "$L" list | awk '{print $1}' | grep -qx "$JOB" && fail 'a WebUI-style job was listed'
sh "$L" list | awk '{print $1}' | grep -qx "$NAMER" && fail 'a process that merely names service.sh was listed'
out="$(sh "$L" stop)" || fail "stop failed: $out"
printf '%s\n' "$out" | grep -qx 'stop=ok' || fail "stop: $out"
printf '%s\n' "$out" | grep -q 'killed=[1-9]' || fail "the TERM-ignoring loop was not KILLed: $out"
[ "$(sh "$L" count)" = 'governor=0 service=0 attach=0 resident=0 child=0' ] || fail "left after stop: $(sh "$L" list)"
kill -0 "$GOV" 2>/dev/null && fail 'governor still alive'
[ ! -e "$ASB_GOV_PIDFILE" ] || fail 'governor pid file left behind'
for p in $PIDS; do kill -0 "$p" 2>/dev/null || fail "an unrelated process was stopped: $p"; done
ASB_LC_MODDIR="$O" sh "$L" count | grep -q 'service=[1-9]' || fail 'the other module dir stack was touched'
# An idle stop is a no-op; a bad module dir is refused.
[ "$(sh "$L" stop | head -n 1)" = 'stop=ok' ] || fail 'idle stop'
ASB_LC_MODDIR=/ sh "$L" stop >/dev/null 2>&1 && fail 'stop accepted a bad module dir'
# A pid file naming a live non-governor process is removed, never acted on.
sleep 300 & SLP=$!; PIDS="$PIDS $SLP"; echo "$SLP" > "$ASB_GOV_PIDFILE"
sh "$L" stop >/dev/null; kill -0 "$SLP" 2>/dev/null || fail 'a reused governor pid was signalled'
[ ! -e "$ASB_GOV_PIDFILE" ] || fail 'a pid file naming another process was kept'
# start: service.sh under "sh <path>", detached; the governor comes up once.
out="$(sh "$L" start)"; printf '%s\n' "$out" | grep -q '^started_pid=[0-9]' || fail "start: $out"
i=0; while [ ! -s "$ASB_GOV_PIDFILE" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
sleep 0.3
case "$(sh "$L" count)" in "governor=1 service="[1-9]*) ;; *) fail "after start: $(sh "$L" count)" ;; esac
sh "$L" stop >/dev/null || fail 'second stop'
[ "$(sh "$L" count)" = 'governor=0 service=0 attach=0 resident=0 child=0' ] || fail 'second stop left processes'
echo "PASS lifecycle: stops service loops, resident, governor and their children (KILL after TERM), never a namesake, another module dir or a WebUI job; start runs one detached service"
)

t_live_update_hot_runtime() (
# V66 test36 live update, the hot path ksud runs after swapping the module dir: the previous
# stack stops, a setting changed in the old dir during the install is carried over through the
# config writer (and nothing else in governor.conf changes), the new service starts and the
# state says live_active only once exactly one governor runs. A new version whose governor never
# comes up is reported live_failed (reboot), and a stop that cannot finish starts nothing.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'MODDIR="$M" ASB_LC_MODDIR="$M" sh "$M/runtime/asb_lifecycle.sh" stop >/dev/null 2>&1; rm -rf "$T"' EXIT
fail() { echo "FAIL live update hot: $*" >&2; exit 1; }
CC=""; for c in ${HOST_CC:-} gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo 'SKIP live update hot: no C compiler'; exit 0; }
M="$T/modules/AutoSystemBoost"; TRASH="$T/trash"; S="$T/state"
mkdir -p "$S" "$TRASH"; printf 'boot-1\n' > "$T/boot_id"
_live_update_fixture "$M" "$ROOT"
# The new dir has no Zygisk runtime state (the classifier ignores it); the hot path writes it.
cp "$ROOT/runtime/asb_zygisk.sh" "$ROOT/runtime/asb_screenshot_policy.sh" "$ROOT/runtime/asb_ltpo_lock.sh" "$M/runtime/"; mkdir -p "$M/zygisk"
bash "$0" --source live_update_governor_stub > "$T/gov.c"; "$CC" -O0 -o "$M/bin/asb" "$T/gov.c" || fail 'stub governor'
export ASB_GOV_PIDFILE="$T/governor.pid" ASB_LC_ATTACH="$T/asb_dsp_attach" ASB_UPD_STATE_DIR="$S" \
       ASB_UPD_TRASH_DIR="$TRASH" ASB_UPD_BOOT_ID_FILE="$T/boot_id" ASB_UPD_STAGED="$T/staged" \
       ASB_UPD_ARBITER_LOCK="$T/arbiter.lock" ASB_UPD_VERIFY_S=8 ASB_UPD_LATE_VERIFY_S=3
waitgov() { i=0; while [ ! -s "$ASB_GOV_PIDFILE" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }
st() { sed -n "s/^$1=//p" "$S/update_apply.state" | tail -n 1; }
# 1) The old version runs.
( cd "$M" && exec sh "$M/service.sh" ) </dev/null >/dev/null 2>&1 &
waitgov; OLDGOV="$(cat "$ASB_GOV_PIDFILE")"
# 2) The installer migrated the old config; during the install the user changed BG_TRIM_LEVEL in
#    the old dir. ksud then moved the old dir to the trash and the new one into place.
OLD="$TRASH/AutoSystemBoost.1700000000000000000"; mkdir -p "$OLD/config"
cp "$M/module.prop" "$OLD/module.prop"; cp "$M/config/governor.conf" "$OLD/config/governor.conf"; cp "$M/current_profile" "$OLD/"
mkdir -p "$M/.asb_update"
cp "$OLD/config/governor.conf" "$M/.asb_update/old_governor.conf"; cp "$OLD/current_profile" "$M/.asb_update/old_current_profile"
printf 'BG_TRIM_LEVEL\nanim_speed\n' > "$M/.asb_update/user_keys"
printf 'ts=100\nfrom_version=V9-test0\nto_version=V9-test1\n' > "$M/.asb_update/request"
grep -q '^BG_TRIM_LEVEL=' "$OLD/config/governor.conf" || fail 'fixture config has no BG_TRIM_LEVEL'
_cur="$(sed -n 's/^BG_TRIM_LEVEL=//p' "$OLD/config/governor.conf" | head -n 1)"
_want=aggressive; [ "$_cur" = aggressive ] && _want=safe
sed -i "s/^BG_TRIM_LEVEL=.*/BG_TRIM_LEVEL=$_want/" "$OLD/config/governor.conf"
sed -i 's/^anim_speed=.*//' "$M/config/governor.conf"; printf 'anim_speed=5\n' >> "$M/config/governor.conf"
cp "$M/config/governor.conf" "$T/new_conf_before"
printf 'ts=100\nboot_id=boot-1\nfrom_version=V9-test0\nto_version=V9-test1\ndecision=live\nstatus=live_requested\nreason=runtime_only\ncli_stale=1\n' > "$S/update_apply.state"
mkdir -p "$T/arbiter.lock"
out="$(sh "$M/runtime/asb_hot_apply.sh")"
printf '%s\n' "$out" | grep -q 'V9-test1 is active - no reboot needed' || fail "hot output: $out"
printf '%s\n' "$out" | grep -q 'terminal command asbdiag' || fail "stale CLI not mentioned: $out"
[ "$(st status)" = live_active ] || fail "state: $(tr '\n' ' ' < "$S/update_apply.state")"
[ "$(st apply_boot_id)" = boot-1 ] && [ "$(st gov_expected)" = 1 ] || fail 'apply evidence'
kill -0 "$OLDGOV" 2>/dev/null && fail 'the old governor survived'
waitgov
[ "$(cat "$ASB_GOV_PIDFILE")" != "$OLDGOV" ] || fail 'no new governor'
case "$(ASB_LC_MODDIR="$M" sh "$M/runtime/asb_lifecycle.sh" count)" in "governor=1 "*) ;; *) fail 'not exactly one governor' ;; esac
[ ! -e "$M/.asb_update" ] || fail 'request left behind'
[ ! -d "$T/arbiter.lock" ] || fail 'a stale arbiter lock survived the stop'
# Settings: exactly the key changed during the install moved over; the rest is the installer's.
grep -qx "BG_TRIM_LEVEL=$_want" "$M/config/governor.conf" || fail 'in-window change not carried'
grep -qx 'anim_speed=5' "$M/config/governor.conf" || fail 'a migrated value was overwritten'
diff <(grep -v '^BG_TRIM_LEVEL=' "$T/new_conf_before") <(grep -v '^BG_TRIM_LEVEL=' "$M/config/governor.conf") >/dev/null || fail 'other lines of governor.conf changed'
[ "$(st carried_keys)" = 1 ] || fail "carried_keys=$(st carried_keys)"
grep -qx "BG_TRIM_LEVEL=$_want" "$S/governor.conf.snapshot" || fail 'durable snapshot not updated'
[ "$(cat "$M/current_profile")" = balanced ] || fail 'profile changed without a change in the old dir'
[ -f "$M/zygisk/dormant" ] && [ ! -e "$M/zygisk/policy" ] || fail 'hot path did not write the Zygisk runtime state (dormant with every feature off)'
view="$(sh "$M/runtime/asb_update_apply.sh" status | sed -n 's/^view=//p')"; [ "$view" = live_active ] || fail "view $view"
sh "$M/runtime/asb_update_apply.sh" status --line | grep -q 'applied live, no restart' || fail 'asbdiag line'
# 3) No in-window change: governor.conf is left byte-identical.
cp "$M/config/governor.conf" "$T/conf_now"; mkdir -p "$M/.asb_update"
cp "$OLD/config/governor.conf" "$M/.asb_update/old_governor.conf"; cp "$OLD/current_profile" "$M/.asb_update/old_current_profile"
printf 'BG_TRIM_LEVEL\n' > "$M/.asb_update/user_keys"; printf 'ts=200\nfrom_version=V9-test1\nto_version=V9-test1\n' > "$M/.asb_update/request"
sh "$M/runtime/asb_hot_apply.sh" >/dev/null
cmp -s "$T/conf_now" "$M/config/governor.conf" || fail 'a live apply without in-window changes rewrote governor.conf'
[ "$(st status)" = live_active ] || fail "second apply: $(st status)"
# 4) The new version's governor never starts: live_failed (reboot), checked again later.
touch "$M/no_governor"; mkdir -p "$M/.asb_update"; printf 'ts=300\nfrom_version=V9-test1\nto_version=V9-test2\n' > "$M/.asb_update/request"
out="$(ASB_UPD_VERIFY_S=2 sh "$M/runtime/asb_hot_apply.sh")"
printf '%s\n' "$out" | grep -q 'governor is not up yet' || fail "slow governor output: $out"
i=0; while [ "$(st status)" = live_applying ] && [ "$i" -lt 80 ]; do sleep 0.1; i=$((i + 1)); done
[ "$(st status)" = live_failed ] && [ "$(st fail_reason)" = governor_not_started ] || fail "no governor: $(st status) $(st fail_reason)"
sh "$M/runtime/asb_update_apply.sh" status | grep -qx 'view=live_failed' || fail 'failed view'
case "$(ASB_LC_MODDIR="$M" sh "$M/runtime/asb_lifecycle.sh" count)" in "governor=0 "*) ;; *) fail 'a governor appeared' ;; esac
# 5) A stop that cannot finish starts nothing and says reboot.
rm -f "$M/no_governor"; ASB_LC_MODDIR="$M" sh "$M/runtime/asb_lifecycle.sh" stop >/dev/null
printf '#!/bin/sh\ncase "$1" in stop) echo stop=incomplete; echo left=123:service; exit 1 ;; count) echo governor=0 service=0 ;; start) echo started_pid=1; touch "%s/started" ;; esac\n' "$T" > "$T/lc_stub.sh"
mkdir -p "$M/.asb_update"; printf 'ts=400\nfrom_version=V9-test2\nto_version=V9-test3\n' > "$M/.asb_update/request"
out="$(ASB_UPD_LIFECYCLE="$T/lc_stub.sh" sh "$M/runtime/asb_hot_apply.sh")"
printf '%s\n' "$out" | grep -q 'did not stop completely' || fail "incomplete stop output: $out"
[ ! -e "$T/started" ] || fail 'a new service was started after an incomplete stop'
[ "$(st status)" = live_failed ] && [ "$(st fail_reason)" = stop_incomplete ] || fail "incomplete stop state: $(st status)"
# 6) No request (a manager that ran the script without our installer's decision): nothing happens.
rm -rf "$M/.asb_update"; out="$(sh "$M/runtime/asb_hot_apply.sh")"
printf '%s\n' "$out" | grep -q 'no live-update request' || fail "no-request output: $out"
echo "PASS live update hot: old stack stopped, in-window setting carried (only that key), one new governor, live_active; no governor -> live_failed; incomplete stop -> nothing started"
)

t_live_update_status_runtime() (
# V66 test36: "status" folds the state into one view. After a reboot (new boot id) a pending
# update reads applied_reboot; a quick restart applies a soft one but not a reboot-class one;
# pending_soft needs the running hook AND ksud's soft-reboot; a live request the manager turned
# into a regular update reads pending_reboot; live views end with the boot. soft-restart stops
# the stack and records the restart.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL live update status: $*" >&2; exit 1; }
M="$T/modules/AutoSystemBoost"; S="$T/state"; mkdir -p "$S"
_live_update_fixture "$M" "$ROOT"
printf 'id=AutoSystemBoost\nversion=V9-test2\nversionCode=9\n' > "$M/module.prop"
printf '#!/bin/sh\n[ "$1 $2" = "soft-reboot --help" ] && exit 0\n[ "$1" = soft-reboot ] && touch "%s/soft_called"\nexit 2\n' "$T" > "$T/ksud"; chmod +x "$T/ksud"
export ASB_UPD_STATE_DIR="$S" ASB_UPD_BOOT_ID_FILE="$T/boot_id" ASB_UPD_STAGED="$T/staged" ASB_UPD_KSUD="$T/ksud" \
       ASB_LC_MODDIR="$M" ASB_GOV_PIDFILE="$T/governor.pid" ASB_LC_ATTACH="$T/attach"
U="$M/runtime/asb_update_apply.sh"
now="$(date +%s)"
w() { printf 'ts=%s\nboot_id=boot-1\nfrom_version=V9-test1\nto_version=V9-test2\n%s\n' "${2:-$now}" "$1" > "$S/update_apply.state"; }
v() { sh "$U" status | sed -n 's/^view=//p'; }
echo boot-1 > "$T/boot_id"
[ "$(sh "$U" status)" = 'view=none' ] || fail 'no state'
w 'decision=live
status=live_active'; [ "$(v)" = live_active ] || fail "live_active: $(v)"
echo boot-2 > "$T/boot_id"; [ "$(v)" = none ] || fail 'a live note survived the reboot'
echo boot-1 > "$T/boot_id"
w 'decision=soft
status=pending_soft
reason=boot_stage_changed
detail=post-fs-data.sh
soft_ok=1'; [ "$(v)" = pending_soft ] || fail "pending_soft: $(v)"
ASB_UPD_KSUD="$T/nope" sh "$U" status | grep -qx 'view=pending_reboot' || fail 'no ksud soft-reboot must read pending_reboot'
sh "$U" soft-apply | grep -qx 'requested=1' || fail 'soft-apply'
i=0; while [ ! -e "$T/soft_called" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
[ -e "$T/soft_called" ] || fail 'ksud soft-reboot not called'
w 'decision=soft
status=pending_soft
reason=boot_stage_changed
soft_ok=0'; sh "$U" status | grep -qx 'reason=running_version_cannot_quick_restart' || fail 'missing hook reason'
[ "$(v)" = pending_reboot ] || fail "no hook: $(v)"
sh "$U" soft-apply >/dev/null 2>&1 && fail 'soft-apply ran for a reboot-class update'
# The quick-restart hook stops the stack and records the restart.
w 'decision=soft
status=pending_soft
reason=boot_stage_changed
soft_ok=1' $((now - 5))
sh "$M/emulated-soft-reboot.sh"
[ -n "$(sed -n 's/^soft_restart_ts=//p' "$S/update_apply.state")" ] || fail 'hook did not record the restart'
[ "$(v)" = applied_soft ] || fail "applied_soft: $(v)"
w 'decision=reboot
status=pending_reboot
reason=overlay_changed
detail=system/vendor/etc/a.xml' $((now - 5)); sh "$M/emulated-soft-reboot.sh"
[ "$(v)" = reboot_still_needed ] || fail "reboot_still_needed: $(v)"
sh "$U" status --line | grep -q 'full reboot still needed (overlay_changed: system/vendor/etc/a.xml)' || fail "line: $(sh "$U" status --line)"
echo boot-2 > "$T/boot_id"; [ "$(v)" = applied_reboot ] || fail "applied_reboot: $(v)"
printf 'id=AutoSystemBoost\nversion=V9-test1\nversionCode=9\n' > "$M/module.prop"; [ "$(v)" = none ] || fail 'applied_reboot with another version installed'
printf 'id=AutoSystemBoost\nversion=V9-test2\nversionCode=9\n' > "$M/module.prop"; echo boot-1 > "$T/boot_id"
w 'decision=live
status=live_requested'; [ "$(v)" = live_applying ] || fail 'fresh live request'
mkdir -p "$T/staged"; printf 'version=V9-test2\n' > "$T/staged/module.prop"
sh "$U" status | grep -qx 'reason=manager_fallback' && [ "$(v)" = pending_reboot ] || fail 'manager fallback'
rm -rf "$T/staged"; w 'decision=live
status=live_requested' $((now - 600)); sh "$U" status | grep -qx 'reason=hot_script_not_run' || fail 'hot script never ran'
w 'decision=live
status=live_failed
fail_reason=two_governors'; sh "$U" status | grep -qx 'reason=two_governors' && [ "$(v)" = live_failed ] || fail 'failed reason'
echo "PASS live update status: live notes end with the boot; pending updates read applied after a reboot or quick restart (reboot-class stays pending); quick restart only with hook and ksud; manager fallback detected"
)

t_live_update_webui_runtime() (
# V66 test36: the WebUI note. The REAL model functions run in node: every view gets a title,
# a body with the version and the reason, and only pending/failed views get an action (soft
# for a quick restart, reboot otherwise); hostile values never reach markup; "none" shows
# nothing. Every key exists in all 13 locales with the same placeholders; the note is painted
# only through textContent; the helper path and the startup read are wired.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
H="$ROOT/webroot/index.html"
fail() { echo "FAIL live update webui: $*" >&2; exit 1; }
grep -qF "const ASB_UPDATE_APPLY = MD + '/runtime/asb_update_apply.sh';" "$H" || fail 'helper path'
python3 - "$H" <<'PY' || fail 'startup read: once, from the localized boot, after the strings'
import sys
s = open(sys.argv[1], encoding='utf-8').read()
boot = s[s.index('function boot() {', s.index('// ── localized boot:')):s.index('I18N_READY.then(boot);')]
# webui-perf S3: priority 2 - the update read waits for the start-up settle, not the first paint.
assert s.count('asbStartupLater(asbUpdRefresh') == 1 and 'asbStartupLater(asbUpdRefresh, 400, 2);' in boot
assert boot.index('applyStaticI18n();') < boot.index('asbUpdRefresh')
PY
for id in updNote updNoteTitle updNoteBody updNoteBtn updNoteClose; do grep -q "id=\"$id\"" "$H" || fail "markup $id"; done
grep -qF "' soft-apply 2>/dev/null'" "$H" || fail 'soft apply goes through the helper'
sed -n '/^function asbUpdPaint(/,/^}/p' "$H" | grep -q innerHTML && fail 'innerHTML in the painter'
python3 - "$ROOT" <<'PY' || fail 'locale keys'
import json, os, re, sys
root = sys.argv[1]; h = open(os.path.join(root, 'webroot/index.html'), encoding='utf-8').read()
seg = h[h.index('const ASB_UPDATE_APPLY'):h.index('let _cfgSoftArmed = 0;')]
keys = sorted(set(re.findall(r"\b[Tf]\('(upd_[a-z_]+)'", seg)))
assert len(keys) >= 24, keys
d = os.path.join(root, 'webroot/i18n'); en = json.load(open(os.path.join(d, 'en.json'), encoding='utf-8'))
for k in keys:
    m = re.search(r"\b[Tf]\('%s', '((?:[^'\\]|\\.)*)'\)" % k, seg)
    assert m and m.group(1) == en.get(k), ('fallback differs from en.json', k)
n = 0
for f in sorted(os.listdir(d)):
    if not f.endswith('.json'): continue
    n += 1
    loc = json.load(open(os.path.join(d, f), encoding='utf-8'))
    for k in keys:
        v = loc.get(k)
        assert isinstance(v, str) and v, (f, k)
        assert sorted(re.findall(r'\{[a-z]+\}', v)) == sorted(re.findall(r'\{[a-z]+\}', en[k])), (f, k, v)
        if f != 'en.json' and len(en[k]) > 8: assert v != en[k], (f, k)
assert n == 13, n
PY
command -v node >/dev/null 2>&1 || { echo 'PASS live update webui (locales; model skipped: no node)'; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  echo 'const T = (k, d) => d;'
  for fn in asbUpdParse asbUpdFill asbUpdWhy asbUpdModel; do sed -n "/^function $fn(/,/^}/p" "$H"; done
  cat <<'JS'
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
const kv = (s) => asbUpdParse(s);
chk(asbUpdModel(kv('view=none')) === null && asbUpdModel(kv('')) === null && asbUpdModel(kv('view=bogus')) === null, 'none shows nothing');
for (const done of ['live_active', 'applied_soft', 'applied_reboot'])
  chk(asbUpdModel(kv('view=' + done + '\nto_version=V66-test41\ncli_stale=1')) === null, 'a finished update still shows a card: ' + done);
let m;
m = asbUpdModel(kv('view=live_failed\nto_version=V1\nreason=two_governors')); chk(m.action === 'reboot' && m.tone === 'bad' && /two_governors/.test(m.body), 'failed');
m = asbUpdModel(kv('view=pending_soft\nto_version=V1\nreason=boot_stage_changed\ndetail=post-fs-data.sh,features.conf,system.prop'));
chk(m.action === 'soft' && m.body.indexOf('boot-stage files (post-fs-data.sh, features.conf)') > 0 && m.body.indexOf('system.prop') < 0, 'soft ' + m.body);
m = asbUpdModel(kv('view=pending_reboot\nto_version=V1\nreason=overlay_changed\ndetail=system/vendor/lib64/soundfx/libasbdsp.so'));
chk(m.action === 'reboot' && /mounted into system\/vendor \(system\/vendor\/lib64\/soundfx\/libasbdsp\.so\)/.test(m.body), 'reboot ' + m.body);
for (const r of ['no_hot_install', 'old_disabled', 'bind_payload_changed', 'zygisk_or_init_changed', 'running_version_cannot_quick_restart', 'manager_fallback', 'hot_script_not_run', 'odd'])
  chk(asbUpdModel(kv('view=pending_reboot\nto_version=V1\nreason=' + r)).body.indexOf('{') < 0, 'placeholder left for ' + r);
m = asbUpdModel(kv('view=reboot_still_needed\nto_version=V1\nreason=overlay_changed\ndetail=a')); chk(m.action === 'reboot', 'still needed');
m = asbUpdModel(kv('view=pending_reboot\nto_version=<img src=x onerror=1>')); chk(m.title.indexOf('<') < 0 && m.title.indexOf(' ') > 0, 'hostile version ' + m.title);
chk(asbUpdParse('view=a\nview=b\nBAD KEY=1\n=x').view === 'a' && !('BAD KEY' in asbUpdParse('BAD KEY=1')), 'parser');
process.exit(bad ? 1 : 0);
JS
} > "$T/u.js"
node "$T/u.js" || fail 'model assertions'
echo "PASS live update webui: a finished update shows no card; every other view has title/body/action from the real model, reasons and versions filled, hostile values inert, 13 locales with matching placeholders"
)

t_live_update_contracts() (
# V66 test36 contracts around the live update: customize.sh asks ksud for a hot install only on
# the helper's hot=1 and names an existing run script; the quick-restart hook calls the helper;
# asbdiag (both copies identical) hands a stale mounted copy over and prints the update line;
# the new scripts parse under bash and mksh; the Telegram post has its test36 header.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL live update contracts: $*" >&2; exit 1; }
C="$ROOT/customize.sh"
[ "$(grep -c 'MODULE_HOT_INSTALL_REQUEST' "$C")" = 1 ] || fail 'customize.sh requests hot install in more than one place'
grep -A3 'if \[ "\$_aup_req" = 1 \]; then' "$C" | grep -q 'export MODULE_HOT_INSTALL_REQUEST=true' || fail 'hot install not gated on the helper'
grep -q 'export MODULE_HOT_RUN_SCRIPT=runtime/asb_hot_apply.sh' "$C" || fail 'run script'
[ -f "$ROOT/runtime/asb_hot_apply.sh" ] || fail 'run script missing'
grep -q 'KSU_HAS_HOT_INSTALL:-}" = true' "$C" && grep -q '"\$APATCH" != true' "$C" || fail 'hot capability gate'
grep -q 'binds-digest' "$C" || fail 'binds fingerprint before the install'
grep -q 'asb_update_apply.sh" soft-restart' "$ROOT/emulated-soft-reboot.sh" || fail 'quick restart hook'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
grep -q 'exec sh /data/adb/modules/AutoSystemBoost/system/bin/asbdiag "\$@"' "$ROOT/system/bin/asbdiag" || fail 'asbdiag hand-over'
grep -q 'NOTE "last update: ' "$ROOT/system/bin/asbdiag" || fail 'asbdiag update line'
for f in runtime/asb_lifecycle.sh runtime/asb_update_apply.sh runtime/asb_hot_apply.sh emulated-soft-reboot.sh customize.sh; do
  bash -n "$ROOT/$f" || fail "bash -n $f"
  if command -v mksh >/dev/null 2>&1; then mksh -n "$ROOT/$f" || fail "mksh -n $f"; fi
done
# The post's items change with every group build (test33 announced the live update, test34 does
# not); only its header is a contract.
head -n 3 "$ROOT/docs/TELEGRAM_POST.txt" | grep -q 'V6[0-9]-test[0-9]' || fail 'Telegram post header'
grep -qF 'docs/TELEGRAM_POST.txt is not written for $ASB_VER' "$ROOT/.github/workflows/build-test.yml" || fail 'group post without a header check'
echo "PASS live update contracts: hot install only on hot=1 with an existing run script, quick-restart hook, asbdiag hand-over and update line, parse checks, post header"
)

t_config_guard_runtime() (
# V66 test39: a field update left governor.conf at the shipped defaults (72 choices -> 0)
# while the durable snapshot still held them, and the next update cemented the loss. Executes
# the real guard under sh and bash: a near-default config next to a snapshot with the user's
# choices is restored through the config writer at boot; a WebUI "reset all" is never undone;
# the installer picks the snapshot over a near-default module config; backups keep 5.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/runtime/asb_config_guard.sh"
fail() { echo "FAIL config guard: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
for SH in sh bash; do
  rm -rf "$T/m" "$T/s"; mkdir -p "$T/m/config" "$T/m/runtime" "$T/s"
  cp "$ROOT/config/governor.conf.shipped" "$T/m/config/governor.conf.shipped"
  cp "$ROOT/config/governor.conf.shipped" "$T/m/config/governor.conf"
  cp "$ROOT/runtime/asb_config_safe.sh" "$G" "$T/m/runtime/"
  sed -e 's/^audio_profile=.*/audio_profile=hifi/' -e 's/^BG_TRIM_LEVEL=.*/BG_TRIM_LEVEL=aggressive/' \
      -e 's/^CAMERA_LEVEL=.*/CAMERA_LEVEL=10/' -e 's/^net_congestion=.*/net_congestion=bbr3/' \
      -e 's/^doze_level=.*/doze_level=aggressive/' -e 's/^gms_trim=.*/gms_trim=strict/' \
      "$T/m/config/governor.conf.shipped" > "$T/s/governor.conf.snapshot"
  E() { ASB_GUARD_MODDIR="$T/m" ASB_GUARD_STATE_DIR="$T/s" "$SH" "$T/m/runtime/asb_config_guard.sh" "$@"; }
  [ "$(E status | sed -n 's/^snapshot_changed=//p')" = 6 ] || fail "$SH: snapshot count $(E status)"
  # The installer: a near-default module config loses to the snapshot; a real one wins.
  [ "$(E pick "$T/m/config/governor.conf" "$T/s/governor.conf.snapshot")" = "$T/s/governor.conf.snapshot" ] || fail "$SH: pick did not take the snapshot"
  # Boot: restored through the writer, then a second check changes nothing.
  E check | grep -q '^restored=6 ' || fail "$SH: check did not restore"
  grep -q '^audio_profile=hifi$' "$T/m/config/governor.conf" && grep -q '^gms_trim=strict$' "$T/m/config/governor.conf" || fail "$SH: values not restored"
  grep -q '^key=config_guard_restore$' "$T/s/config_last_txn" || fail "$SH: restore did not go through the config writer"
  E check | grep -q '^check=ok changed=6$' || fail "$SH: second check not idempotent"
  [ "$(E pick "$T/m/config/governor.conf" "$T/s/governor.conf.snapshot")" = "$T/m/config/governor.conf" ] || fail "$SH: pick replaced a real module config"
  # Zygisk auto-config does not hide a reset.
  cp "$T/m/config/governor.conf.shipped" "$T/m/config/governor.conf"
  sed -i 's/^zygisk_enabled=.*/zygisk_enabled=1/' "$T/m/config/governor.conf"
  E check | grep -q '^restored=6 ' || fail "$SH: zygisk_enabled hid the reset"
  # Backups: a pre-update copy, defaults are not worth a slot, five kept.
  E backup before-V66-test38 "$T/m/config/governor.conf" | grep -q '^backup=.*changed=6$' || fail "$SH: backup"
  E backup x "$T/m/config/governor.conf.shipped" | grep -q '^backup=skipped_defaults$' || fail "$SH: defaults backed up"
  for i in 1 2 3 4 5 6; do E backup "n$i" "$T/m/config/governor.conf" >/dev/null; sleep 0; done
  [ "$(ls "$T/s/config_backups" | wc -l | tr -d ' ')" -le 5 ] || fail "$SH: more than 5 backups kept"
  # A deliberate WebUI reset: the snapshot is rewritten to defaults by the import, and the
  # marker keeps any older backup from undoing it.
  sleep 1
  E mark-reset >/dev/null
  cp "$T/m/config/governor.conf.shipped" "$T/m/config/governor.conf"
  cp "$T/m/config/governor.conf.shipped" "$T/s/governor.conf.snapshot"; touch -d '2 seconds ago' "$T/s/governor.conf.snapshot"
  E check | grep -q '^check=ok changed=0$' || fail "$SH: a deliberate reset was undone"
  [ "$(E pick "$T/m/config/governor.conf" "$T/s/governor.conf.snapshot")" = "$T/m/config/governor.conf" ] || fail "$SH: pick undid a deliberate reset"
  # The explicit WebUI restore still brings them back.
  E restore | grep -q '^restored=6 ' || fail "$SH: explicit restore"
  [ ! -e "$T/s/config_reset_by_user" ] || fail "$SH: restore left the reset marker"
done
grep -q 'asb_config_guard.sh" check' "$ROOT/service.sh" || fail 'service.sh does not run the boot check'
grep -q 'sh "\$_guard" pick "\$_old_conf" "\$_snap_conf"' "$ROOT/common/install.sh" || fail 'installer does not ask the guard for the source'
grep -q 'sh "\$_guard" backup' "$ROOT/common/install.sh" || fail 'installer does not back up the config'
grep -q "asb_config_guard.sh') + ' mark-reset'" "$ROOT/webroot/index.html" || fail 'WebUI reset does not mark itself'
grep -q 'id="cfgRestoreBtn"' "$ROOT/webroot/index.html" || fail 'WebUI restore option'
for l in "$ROOT"/webroot/i18n/*.json; do grep -q '"cfg_restore_title"' "$l" || fail "locale $(basename "$l")"; done
for l in "$ROOT"/common/*text.sh; do grep -q '^ASB_I_CFG_RECOVERED=' "$l" || fail "installer locale $(basename "$l")"; done
grep -q 'NOTE "config guard: ' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag line'
! grep -q 'while \[ "\$_i" -lt 60 \]' "$ROOT/common/install.sh" || fail 'installer still prints 60 blank lines'
echo "PASS config guard: a near-default config is restored from the snapshot at boot and at install, Zygisk auto-config does not hide it, a WebUI reset is never undone, explicit restore, 5 backups, asbdiag/WebUI/locales wired"
)

t_dsp_registration_idempotent() (
# V66 test39: the installer registers the DSP effect into copies of the mounted, already
# patched effects XMLs. The cleanup left the emptied lines behind, so every reinstall grew each
# audio_effects*.xml by two lines and every update - even of the same build - was classified
# "mounted files changed - reboot". Registering three times must give the same file, and the
# update digest ignores whitespace-only lines in XMLs.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL dsp registration idempotent: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/m/system/vendor/lib64/soundfx"; : > "$T/m/system/vendor/lib64/soundfx/libasbdsp.so"
printf '<audio_effects_conf>\n    <libraries>\n        <library name="bundle" path="libbundlewrapper.so"/>\n    </libraries>\n    <effects>\n        <effect name="bassboost" library="bundle" uuid="x"/>\n    </effects>\n</audio_effects_conf>\n' > "$T/a.xml"
sed -n '/^asb_register_dsp_effect() {/,/^}/p' "$ROOT/common/install.sh" > "$T/f.sh"
for SH in sh bash; do
  cp "$T/a.xml" "$T/b.xml"
  "$SH" -c 'sedi() { sed -i "$@"; }; MODPATH="$1"; ASB_DSP_UUID=u; ASB_DSP_TYPE=t; . "$2"
    asb_register_dsp_effect "$3"; cp "$3" "$3.1"; asb_register_dsp_effect "$3"; asb_register_dsp_effect "$3"' _ "$T/m" "$T/f.sh" "$T/b.xml"
  cmp -s "$T/b.xml.1" "$T/b.xml" || fail "$SH: the XML changed on reinstall: $(diff "$T/b.xml.1" "$T/b.xml" | head -5)"
  [ "$(grep -c 'name="asbdsp"' "$T/b.xml")" = 1 ] && [ "$(grep -c 'name="asb_loudness"' "$T/b.xml")" = 1 ] || fail "$SH: registration count"
  grep -q 'asb_loudness_ring' "$T/b.xml" && fail "$SH: an older library (no ringtone descriptor) got the ringtone registration"
done
# test43: a library with the ringtone descriptor gets a second entry, right after asb_loudness,
# and reinstalling keeps exactly one of each.
printf 'ELF..ASB Loudness ring..' > "$T/m/system/vendor/lib64/soundfx/libasbdsp.so"
for SH in sh bash; do
  cp "$T/a.xml" "$T/b.xml"
  "$SH" -c 'sedi() { sed -i "$@"; }; MODPATH="$1"; ASB_DSP_UUID=u; ASB_DSP_TYPE=t; ASB_DSP_RING_UUID=r; . "$2"
    asb_register_dsp_effect "$3"; cp "$3" "$3.1"; asb_register_dsp_effect "$3"; asb_register_dsp_effect "$3"' _ "$T/m" "$T/f.sh" "$T/b.xml"
  cmp -s "$T/b.xml.1" "$T/b.xml" || fail "$SH: ring: the XML changed on reinstall: $(diff "$T/b.xml.1" "$T/b.xml" | head -5)"
  [ "$(grep -c 'name="asb_loudness_ring" library="asbdsp" uuid="r" type="t"' "$T/b.xml")" = 1 ] || fail "$SH: ring registration count: $(cat "$T/b.xml")"
  [ "$(grep -n 'asb_loudness' "$T/b.xml" | cut -d: -f2 | tr -d ' ' | tr '\n' ' ')" = '<effectname="asb_loudness"library="asbdsp"uuid="u"type="t"/> <effectname="asb_loudness_ring"library="asbdsp"uuid="r"type="t"/> ' ] \
    || fail "$SH: the ringtone entry is not right after the music one: $(grep -n asb_loudness "$T/b.xml")"
  "$SH" -c 'sedi() { sed -i "$@"; }; MODPATH="$1"; . "$2"; asb_register_dsp_effect "$3" blocked' _ "$T/m" "$T/f.sh" "$T/b.xml"
  grep -q 'asb_loudness' "$T/b.xml" && fail "$SH: the fuse cleanup left an ASB entry: $(grep asb_loudness "$T/b.xml")"
done
mkdir -p "$T/o/system/vendor/etc" "$T/n/system/vendor/etc"
cp "$T/b.xml" "$T/n/system/vendor/etc/audio_effects.xml"
awk '{ print } /<libraries>/ { print "        " }' "$T/b.xml" > "$T/o/system/vendor/etc/audio_effects.xml"
for d in o n; do printf 'id=AutoSystemBoost\nversion=x\n' > "$T/$d/module.prop"; done
out="$(ASB_UPD_STATE_DIR="$T/s" sh "$ROOT/runtime/asb_update_apply.sh" classify "$T/o" "$T/n")"
printf '%s\n' "$out" | grep -q '^class=live$' || fail "blank lines in an XML still force a reboot: $out"
sed -i 's/uuid="x"/uuid="y"/' "$T/n/system/vendor/etc/audio_effects.xml"
out="$(ASB_UPD_STATE_DIR="$T/s" sh "$ROOT/runtime/asb_update_apply.sh" classify "$T/o" "$T/n")"
printf '%s\n' "$out" | grep -q '^reason=overlay_changed$' || fail "a real XML change is not seen: $out"
echo "PASS dsp registration idempotent: three registrations give one file under sh and bash (the ringtone entry only for a library that has it, right after the music one); whitespace-only XML lines do not force a reboot, a real change still does"
)

t_dsp_registration_keeps_vendor_stream() (
# Issue #29: the cleanup of an earlier ASB registration dropped a whole <stream> block when its
# body had no <apply> line, so a vendor chain whose <apply> sits on the <stream> opening (or
# closing) line was deleted together with ASB's entry. Only a block that held an ASB apply and
# has nothing left may go; every vendor apply stays wherever it sits on the line.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL dsp registration keeps vendor stream: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
sed -n '/^asb_register_dsp_effect() {/,/^}/p' "$ROOT/common/install.sh" > "$T/f.sh"
cat > "$T/a.xml" <<'X'
<audio_effects_conf>
    <libraries>
        <library name="vendor" path="libvendor.so"/>
        <library name="asbdsp" path="libasbdsp.so"/>
    </libraries>
    <effects>
        <effect name="music_helper" library="vendor" uuid="v"/>
        <effect name="asb_loudness" library="asbdsp" uuid="u"/>
    </effects>
    <postprocess>
        <stream type="music"><apply effect="music_helper"/>
            <apply effect="asb_loudness"/>
        </stream>
        <stream type="ring">
            <apply effect="asb_loudness"/>
            <apply effect="ring_helper"/></stream>
        <stream type="voice_call">
            <apply effect="asb_loudness"/>
        </stream>
        <stream type="alarm"><apply effect="asb_loudness"/></stream>
        <stream type="system">
        </stream>
    </postprocess>
</audio_effects_conf>
X
for SH in sh bash; do
  cp "$T/a.xml" "$T/b.xml"
  "$SH" -c '. "$1"; asb_register_dsp_effect "$2" blocked' _ "$T/f.sh" "$T/b.xml" || fail "$SH: cleanup failed"
  grep -q 'asbdsp\|asb_loudness' "$T/b.xml" && fail "$SH: ASB registration left"
  grep -Fq '<stream type="music"><apply effect="music_helper"/>' "$T/b.xml" || fail "$SH: vendor chain on the opening line lost: $(cat "$T/b.xml")"
  grep -Fq '<apply effect="ring_helper"/></stream>' "$T/b.xml" || fail "$SH: vendor chain on the closing line lost: $(cat "$T/b.xml")"
  grep -Fq 'type="voice_call"' "$T/b.xml" && fail "$SH: a block emptied by the cleanup stayed"
  grep -Fq 'type="alarm"' "$T/b.xml" && fail "$SH: a one-line block emptied by the cleanup stayed"
  grep -Fq '<stream type="system">' "$T/b.xml" || fail "$SH: a vendor block ASB never touched was removed"
  [ "$(grep -c '</stream>' "$T/b.xml")" = 3 ] || fail "$SH: stream blocks unbalanced: $(cat "$T/b.xml")"
  cp "$T/b.xml" "$T/c.xml"
  "$SH" -c '. "$1"; asb_register_dsp_effect "$2" blocked' _ "$T/f.sh" "$T/c.xml"
  cmp -s "$T/b.xml" "$T/c.xml" || fail "$SH: a second cleanup changed the file"
done
echo "PASS dsp registration keeps vendor stream: a vendor <apply> on the <stream> opening or closing line survives the ASB cleanup; only blocks emptied by it go; untouched vendor blocks stay; idempotent under sh and bash"
)

t_installer_sedi_multi_equivalence() (
# Installer speed: the long runs of "sedi EXPR $FILE" (one sed+cat+rm and a full rewrite per
# expression, about a hundred per mixer_paths*.xml) became one sedi_multi pass per run. Every
# run in common/install.sh is replayed both ways - one sedi per expression, and the run as
# sedi_multi - on input built from its own patterns and replacements, under every shell and
# with GNU and busybox sed; the files must be byte-identical. A run holding an expression sed
# rejects must still match the old per-expression result (fallback).
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL sedi_multi: $*" >&2; exit 1; }
awk '/^sedi\(\) \{/,/^}/' "$ROOT/common/install.sh" > "$T/f.sh"
awk '/^sedi_multi\(\) \{/,/^}/' "$ROOT/common/install.sh" >> "$T/f.sh"
grep -q '^sedi_multi() {' "$T/f.sh" || fail "sedi_multi not found in install.sh"
python3 - "$ROOT/common/install.sh" "$T" <<'PY'
import re, sys, random, pathlib
src = pathlib.Path(sys.argv[1]).read_text().split('\n')
out = pathlib.Path(sys.argv[2])
runs = []
i = 0
while i < len(src):
    if re.match(r'^\s*sedi_multi "\$\w+" \\$', src[i]):
        exprs = []
        i += 1
        while True:
            m = re.match(r"^\s*'([^']*)'( \\)?$", src[i])
            if not m: raise SystemExit('FAIL sedi_multi: unparsable run line: ' + src[i])
            exprs.append(m.group(1)); i += 1
            if not m.group(2): break
        runs.append(exprs)
    else:
        i += 1
if len(runs) < 10: raise SystemExit('FAIL sedi_multi: only %d runs found' % len(runs))
rnd = random.Random(7)
def lit(t): return t.replace('\\', '')
for n, ex in enumerate(runs):
    pieces = []
    for e in ex:
        if e.startswith('s/'):
            a, b, _ = e[2:].split('/')
            pieces += [lit(a), lit(b)]
        else:
            pieces.append(lit(e[1:].split('/')[0]))
    lines = ['<?xml version="1.0"?>', '<mixer>']
    for _ in range(400):
        k = rnd.choice([1, 1, 2, 3])
        lines.append('    <ctl ' + ' '.join(rnd.choice(pieces) for _ in range(k)) + ' />')
    lines += ['</mixer>', '<ctl ' + pieces[0] + ' />']
    (out / ('run%d.in' % n)).write_text('\n'.join(lines))  # last line without a newline
    (out / ('run%d.ex' % n)).write_text('\n'.join(ex) + '\n')
    (out / ('run%d.bad' % n)).write_text('\n'.join(ex[:1] + ['s/[unclosed/x/g'] + ex[1:]) + '\n')
(out / 'runs').write_text(str(len(runs)))
PY
N="$(cat "$T/runs")"
mkdir -p "$T/bb"; command -v busybox >/dev/null 2>&1 && for a in sed cat rm; do ln -sf "$(command -v busybox)" "$T/bb/$a"; done
checked=0
for SH in sh bash mksh "busybox sh"; do
  command -v "${SH%% *}" >/dev/null 2>&1 || { echo "SKIP $SH: not installed"; continue; }
  for TOOLS in gnu busybox; do
    [ "$TOOLS" = busybox ] && ! command -v busybox >/dev/null 2>&1 && continue
    P="$PATH"; [ "$TOOLS" = busybox ] && P="$T/bb:$PATH"
    n=0
    while [ "$n" -lt "$N" ]; do
      for kind in ex bad; do
        cp "$T/run$n.in" "$T/old"; cp "$T/run$n.in" "$T/new"
        PATH="$P" $SH -c '. "$1"; while IFS= read -r e; do sedi "$e" "$2"; done < "$3"' _ "$T/f.sh" "$T/old" "$T/run$n.$kind"
        # every expression is its own argument, as in install.sh
        PATH="$P" $SH -c '. "$1"; f="$2"; x="$3"; set --; while IFS= read -r e; do set -- "$@" "$e"; done < "$x"; sedi_multi "$f" "$@"' _ "$T/f.sh" "$T/new" "$T/run$n.$kind"
        cmp -s "$T/old" "$T/new" || fail "$SH/$TOOLS run $n ($kind): $(diff "$T/old" "$T/new" | head -4)"
        [ "$kind" = ex ] && { cmp -s "$T/old" "$T/run$n.in" && fail "run $n changed nothing - the input does not exercise it"; }
        ls "$T"/*.asbsed.* "$T"/*.asbtmp.* >/dev/null 2>&1 && fail "$SH/$TOOLS run $n left temp files"
        checked=$((checked + 1))
      done
      n=$((n + 1))
    done
  done
done
echo "PASS sedi_multi: all $N installer runs byte-identical to one sedi per expression ($checked comparisons: installed shells of sh, bash, mksh, busybox sh x GNU/busybox sed, valid and fallback)"
)

t_installer_audio_scan_equivalence() (
# Installer speed: the sixteen audio/BT config lists came from sixteen find runs over /system,
# /vendor, /system_ext and /product; asb_audio_scan walks them once. On a generated tree with
# every edge the old expressions had - case, symlinks, directories with a matching name,
# /system/odm and /system/my_product (excluded only in the main branch), lib*/media*/vintf/
# selinux, the two "-o -iname" branches - plus random entries, every list must equal the old
# code's list, line for line and in order, under each shell with GNU and busybox find/grep/sed.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL audio scan: $*" >&2; exit 1; }
R="$T/r"
for fn in asb_audio_scan_legacy asb_audio_list asb_audio_scan; do
  awk "/^$fn\\(\\) \\{/,/^}/" "$ROOT/common/install.sh"
done > "$T/raw.sh"
[ "$(grep -c '() {$' "$T/raw.sh")" = 3 ] || fail "functions not found"
python3 - "$T/raw.sh" "$R" > "$T/f.sh" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
print(re.sub(r'(?<=[\s"(|])/(system_ext|system|vendor|product)\b', sys.argv[2] + r'/\1', s))
PY
grep -q "$R/system/odm/\*|$R/system/my_product/\*)" "$T/f.sh" || fail "root rewrite missed the case pattern"
python3 - "$R" <<'PY'
import os, random, sys
R = sys.argv[1]
def mk(path, kind='f'):
    p = R + path
    os.makedirs(os.path.dirname(p), exist_ok=True)
    if kind == 'f': open(p, 'w').write('x')
    elif kind == 'd': os.makedirs(p, exist_ok=True)
    elif kind == 'l': os.symlink(R + '/vendor/etc/target.txt', p)
    elif kind == 'dl': os.symlink(R + '/nowhere', p)
mk('/vendor/etc/target.txt')
fixed = [
 ('/vendor/etc/mixer_paths.xml','f'), ('/vendor/etc/audio/sku_pineapple/mixer_paths_qrd.xml','f'),
 ('/vendor/etc/MIXER_PATHS_UP.XML','f'), ('/vendor/etc/mixer_paths_link.xml','l'),
 ('/vendor/etc/mixer_paths_dir.xml','d'), ('/system/odm/etc/mixer_paths.xml','f'),
 ('/system/my_product/etc/resourcemanager_x.xml','f'), ('/system/odm/etc/audio_io_policy.conf','f'),
 ('/vendor/etc/audio_io_policy.conf','l'), ('/vendor/etc/Audio_IO_Policy.conf','f'),
 ('/vendor/etc/resourcemanager_dir.xml','d'), ('/vendor/etc/resourcemanager_dangling.xml','dl'),
 ('/system/odm/etc/resourcemanager_mixer_paths.xml','f'), ('/vendor/etc/resourcemanager_mixer_paths.xml','l'),
 ('/vendor/lib64/mixer_paths.xml','f'), ('/vendor/libfoo/x/usb_audio.xml','f'), ('/vendor/etc/vintf/usb.xml','f'),
 ('/product/media/x/a2dp_audio.xml','f'), ('/product/Media/a2dp_audio.xml','f'), ('/system/etc/selinux/bt_stack.conf','f'),
 ('/system_ext/etc/audio_output_policy.conf','f'), ('/system/etc/media_codecs_google_audio.xml','f'),
 ('/system/etc/sound_trigger_platform_info.xml','f'), ('/vendor/etc/bt_configstore.conf','f'),
 ('/vendor/etc/bluetooth_qti_audio_policy_configuration.xml','f'), ('/vendor/etc/audio_policy_configuration.xml','f'),
 ('/vendor/etc/audio_effects.xml','f'), ('/vendor/etc/audio_effects.conf','f'), ('/vendor/etc/audio_configs_stock.xml','f'),
 ('/vendor/etc/audio_platform_info_intcodec.xml','f'), ('/vendor/etc/audio_cloud_control.xml','f'),
 ('/vendor/etc/vehicle_x.xml','f'), ('/vendor/etc/virtual_x.xml','f'), ('/system/my_product/etc/usb_x.xml','f'),
 ('/vendor/etc/mixer_paths', 'f'), ('/vendor/etc/mixer_paths.xml.bak','f'), ('/vendor/etc/.mixer_paths_hidden.xml','f'),
 ('/system/odmx/mixer_paths.xml','f'), ('/system/my_product_x/resourcemanager_y.xml','f'),
]
for p, k in fixed: mk(p, k)
seen = set(p for p, _ in fixed)
rnd = random.Random(11)
dirs = ['/system/etc','/vendor/etc','/vendor/etc/audio','/system_ext/etc','/product/etc','/system/odm/etc',
        '/system/my_product/etc','/vendor/lib','/vendor/etc/vintf','/product/media','/vendor/etc/selinux',
        '/vendor/Etc','/system/etc/libs','/vendor/mediax/etc','/system/x/odm']
names = ['mixer_paths','Mixer_Path','audio_platform_info','audio_configs','audio_effects','audio_cloud_control',
         'audio_policy_configuration','a2dp','vehicle','virtual','usb','bluetooth','audio_output_policy',
         'audio_io_policy','bt_configstore','bt_stack','media_codecs_x_audio','sound_trigger_platform_info',
         'resourcemanager','other','A2DP','USB']
for _ in range(1500):
    d = rnd.choice(dirs); n = rnd.choice(names) + rnd.choice(['','_a','_b2','-x']) + rnd.choice(['.xml','.XML','.conf','.Conf','.txt',''])
    p = d + '/' + n
    if p in seen: continue
    seen.add(p)
    mk(p, rnd.choice(['f','f','f','f','l','d','dl']))
PY
mkdir -p "$T/bb"; command -v busybox >/dev/null 2>&1 && for a in find grep sed; do ln -sf "$(command -v busybox)" "$T/bb/$a"; done
VARS="MPATHS APINF ACONFS AEFFECT ACCXML APCXML A2DPXML VEHXML VIRTXML USBXML BTQTIXML APIOCXML BTCONF BTCONF2 MEDCA SNDTRPL"
dump='for v in '"$VARS"'; do eval "printf \"%s=[%s]\n\" \$v \"\$$v\""; done'
checked=0
for SH in sh bash mksh "busybox sh"; do
  command -v "${SH%% *}" >/dev/null 2>&1 || { echo "SKIP $SH: not installed"; continue; }
  for TOOLS in gnu busybox; do
    [ "$TOOLS" = busybox ] && ! command -v busybox >/dev/null 2>&1 && continue
    P="$PATH"; [ "$TOOLS" = busybox ] && P="$T/bb:$PATH"
    PATH="$P" TMPDIR="$T" $SH -c '. "$1"; asb_audio_scan_legacy 2>/dev/null; '"$dump" _ "$T/f.sh" > "$T/old"
    PATH="$P" TMPDIR="$T" $SH -c '. "$1"; asb_audio_scan || exit 9; '"$dump" _ "$T/f.sh" > "$T/new" \
      || fail "$SH/$TOOLS: the single scan failed and would have fallen back"
    cmp -s "$T/old" "$T/new" || fail "$SH/$TOOLS: $(diff "$T/old" "$T/new" | head -6)"
    ls "$T"/asb_scan_* >/dev/null 2>&1 && fail "$SH/$TOOLS left scan files"
    checked=$((checked + 1))
  done
done
for v in MPATHS SNDTRPL APIOCXML USBXML; do
  grep -q "^$v=\[\]$" "$T/old" && fail "fixture gives an empty $v - it does not exercise the list"
done
grep -q 'resourcemanager_dir.xml' "$T/old" || fail "fixture misses the -o branch directory case"
# A find that fails must take the old path. The symlink goes first: writing through it would
# overwrite the real busybox.
rm -f "$T/bb/find"
cat > "$T/bb/find" <<'SH'
#!/bin/sh
exit 1
SH
chmod +x "$T/bb/find"
PATH="$T/bb:$PATH" TMPDIR="$T" sh -c '. "$1"; asb_audio_scan' _ "$T/f.sh" && fail "a failing find was accepted"
echo "PASS audio scan: one walk gives the same 16 lists, in order, as the 16 old finds ($checked shell/tool combinations; failing find falls back)"
)

t_action_parameters_block() (
# Action window, PARAMETERS block: counts come from the module's own records. Feature groups
# from features.conf; settings/kernel knobs from each key's LATEST ledger result (a refusal
# later corrected counts as working; retired keys and reconcile/trial rows do not count);
# system properties from the applier's state; overlay files compared with what is served at
# the real path. Rendered in English and Russian with stand-in paths.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL action parameters: $*" >&2; exit 1; }
M="$T/mod"; S="$T/state"; R="$T/root"
mkdir -p "$M/system/vendor/etc/audio" "$S" "$R/system/vendor/etc/audio"
printf '# c\nAUDIO=1\nBT=1  # x\nCAMERA=0\nLOG=1\n' > "$M/features.conf"
{
  echo '1|settings|a|1|0|0|not_writable|'
  echo '2|settings|a|1|0|1|applied|'
  echo '3|sysfs|/sys/x|1|0|1|already_set|'
  echo '4|sysfs|/sys/y|1||unsupported|unsupported|'
  echo '5|settings|b|1|0|0|readback_mismatch|'
  echo '6|settings|c|1|0|0|safety_veto|'
  echo '7|settings|assisted_gps_enabled|1|0|0|not_writable|'
  echo '8|reconcile|drift|1|0|0|not_writable|'
}> "$S/apply_ledger"
printf 'status=applied\nreason=ok\napplied=120\nskipped=30\n' > "$S/managed_props.state"
echo one > "$M/system/vendor/etc/mixer_paths.xml"; echo one > "$R/system/vendor/etc/mixer_paths.xml"
echo two > "$M/system/vendor/etc/audio/x.xml";     echo old > "$R/system/vendor/etc/audio/x.xml"
awk '/^# PARAMETERS \(V66\)/,/^unset _pf_on/' "$ROOT/action.sh" \
  | sed "s|/data/adb/asb/|$S/|g; s|_po_root=/proc/1/root|_po_root=$R|; s|\[ -r /proc/1/root/system \]|true|" > "$T/block.sh"
grep -q 'T_P_FILES' "$T/block.sh" || fail "block not found"
for lang in en ru; do
  {
    awk '/^_s\(\) \{/{print} /^_f\(\) \{/{print} /^_join\(\) \{/,/^}/' "$ROOT/action.sh"
    sed -n '/^T_PARAMS_HEAD=/,/^T_P_FILES_REST=/p' "$ROOT/action.sh"
    [ "$lang" = ru ] && sed -n '/^T_PARAMS_HEAD=/,/^T_P_FILES_REST=/p' "$ROOT/runtime/i18n/action_ru.sh"
    echo "MODDIR='$M'"
    cat "$T/block.sh"
  } > "$T/run_$lang.sh"
  sh "$T/run_$lang.sh" > "$T/out_$lang" 2>"$T/err_$lang" || fail "$lang: exit $? $(cat "$T/err_$lang")"
  [ -s "$T/err_$lang" ] && fail "$lang stderr: $(cat "$T/err_$lang")"
done
o="$T/out_en"
grep -q 'Feature groups on: 3 of 4' "$o" || fail "features: $(cat "$o")"
grep -q 'Settings and kernel knobs: 5 checked, 2 working' "$o" || fail "knobs: $(cat "$o")"
grep -q '1 not on this device  ·  1 refused by the system  ·  1 held back' "$o" || fail "knob split: $(cat "$o")"
grep -q 'System properties: 120 set, 30 left' "$o" || fail "props: $(cat "$o")"
grep -q 'Config files in the overlay: 2, live on the system: 1' "$o" || fail "files: $(cat "$o")"
grep -q '1 of them not live right now' "$o" || fail "files rest: $(cat "$o")"
grep -q 'ПАРАМЕТРЫ' "$T/out_ru" && grep -q 'проверено 5, работают 2' "$T/out_ru" || fail "ru: $(cat "$T/out_ru")"
touch "$S/vendor_overlay_blocked"
sh "$T/run_en.sh" | grep -q 'held by the boot guard' || fail "blocked overlay not reported"
rm -f "$S/apply_ledger" "$S/managed_props.state"
sh "$T/run_en.sh" | grep -q 'no read-back record yet' || fail "missing ledger not reported"
echo "PASS action parameters: features, latest-result knob counts, properties and live overlay files render (en, ru)"
)

t_bt_offload_off_boot_runtime() (
# bt_a2dp_offload=off was written live (too late: audio policy and the Bluetooth stack choose at
# their start) and service.sh then forced offload back on every boot, so Off never took effect.
# Now post-fs-data sets Off before both start and the service stage leaves it; auto/on unchanged.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL bt offload off at boot: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/m/config" "$T/bin"
cat > "$T/bin/resetprop" <<'SH'
#!/bin/sh
echo "resetprop $*" >> "$ASB_T_LOG"
SH
chmod +x "$T/bin/resetprop"
awk '/^# bt_a2dp_offload=off has to be in place/{f=1} f{print} f&&/^fi$/{exit}' "$ROOT/post-fs-data.sh" > "$T/pfd.sh"
grep -q 'audio_user_policy_enabled' "$T/pfd.sh" || fail 'post-fs-data block not found'
sed -n '/^apply_bt_runtime() {/,/^}/p' "$ROOT/service.sh" > "$T/svc.sh"
[ -s "$T/svc.sh" ] || fail 'apply_bt_runtime not found'
run_case() {
  printf 'bt_a2dp_offload=%s\n' "$1" > "$T/m/config/governor.conf"
  : > "$T/log"
  ASB_T_LOG="$T/log" PATH="$T/bin:$PATH" sh -c '
    MODDIR="$1"; asb_feature_enabled() { [ "$1" = AUDIO ]; }
    asb_persist_safe() { echo "setprop $1 $2" >> "$ASB_T_LOG"; }
    sed "s#/data/adb/asb/audio_user_policy_enabled#$2#" "$3" > "$3.x"; . "$3.x"
    . "$4"; apply_bt_runtime' _ "$T/m" "$T/flag" "$T/pfd.sh" "$T/svc.sh"
}
: > "$T/flag"
run_case off
grep -qx 'resetprop -n persist.bluetooth.a2dp_offload.disabled true' "$T/log" || fail "off: platform prop not set early: $(cat "$T/log")"
grep -qx 'resetprop -n persist.vendor.bluetooth.a2dp_offload.disabled true' "$T/log" || fail 'off: vendor prop not set early'
grep -q 'a2dp_offload.disabled false' "$T/log" && fail "off: the service stage re-enabled offload: $(cat "$T/log")"
for v in auto on; do
  run_case "$v"
  grep -q 'disabled true' "$T/log" && fail "$v: offload disabled"
  grep -qx 'setprop persist.bluetooth.a2dp_offload.disabled false' "$T/log" || fail "$v: service stage changed"
done
rm -f "$T/flag"; run_case off
grep -q 'disabled true' "$T/log" && fail 'off applied without an explicit audio policy'
H="$ROOT/webroot/index.html"
grep -q "bt_a2dp_offload:APPLY_REBOOT," "$H" || fail 'the card still promises a live apply'
sed -n "/if (key === 'bt_a2dp_offload') {/,/return;/p" "$H" | grep -q "t_cfg_audio_reboot" || fail 'toast does not ask for a reboot'
if command -v node >/dev/null 2>&1; then
  { echo 'const T = (k, d) => d; let _cfgVals = {};'
    for fn in btRateName btFinalRate; do sed -n "/^function $fn(/,/^}/p" "$H"; done
    cat <<'JS'
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
let f = btFinalRate({ live_final_a2dp_rate: '48000', live_nominal_codec_rate: '192000' });
chk(f && f.low && f.out === '48\u00a0kHz' && f.codec === '192\u00a0kHz', 'test41 field case ' + JSON.stringify(f));
f = btFinalRate({ live_final_a2dp_rate: '192000', live_nominal_codec_rate: '192000' }); chk(f && !f.low, 'match shown as low');
chk(btFinalRate({ live_final_a2dp_rate: 'not_exposed', live_nominal_codec_rate: '192000' }) === null, 'not_exposed read as a rate');
chk(btFinalRate({ live_final_a2dp_rate: '<b>1</b>', live_rate: '96000' }) === null, 'hostile value accepted');
process.exit(bad ? 1 : 0);
JS
  } > "$T/f.js"
  node "$T/f.js" || fail 'final rate model'
fi
grep -q "T('bt_d_final_low'" "$H" || fail 'the details do not name the Android output rate'
# Field 03.12 (test42): Off + reboot left the Android output at 48 kHz while the link carried
# 192 kHz, so a lower output rate is no warning and the card gives no hardware codec advice.
for k in bt_l_codec_only bt_l_android_out bt_d_final_offload; do
  grep -q "$k" "$H" "$ROOT"/webroot/i18n/*.json && fail "the withdrawn warning $k is back"
done
sed -n '/^function btLiveLine(/,/^}/p' "$H" | grep -q 'btFinalRate' && fail 'the card line still depends on the Android output rate'
grep -q "ftxt, /^failed/.test(rs)\]" "$H" || fail 'a lower Android output rate is still marked as a fault'
grep -q 'WARN\] codec: Bluetooth runs' "$ROOT/tools/asb_diag.sh" && fail 'asbdiag still warns about the Android output rate'
for k in bt_d_final_ok bt_d_final_low; do
  [ "$(grep -l "\"$k\"" "$ROOT"/webroot/i18n/*.json | wc -l)" -eq 13 ] || fail "locale key $k"
done
echo "PASS bt offload off at boot: Off set in post-fs-data before audio policy and Bluetooth start, the service stage no longer re-enables it, auto/on unchanged, nothing without an explicit audio policy; the card asks for a reboot; the Android output rate is a neutral detail, no warning and no hardware codec advice (13 locales)"
)

t_device_pack_manifest_after_overlays() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL device pack manifest order: $*" >&2; exit 1; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
# The manifest is written at the end of the device section, after the overlays exist.
# Written first (until V66-test47) it never saw odm/etc/camera, so domain=camera was
# never granted and every camera runtime setting stayed unset.
_a="$(grep -n 'asb_write_device_pack_manifest "$_asb_dpm_pack_name" announce' "$ROOT/common/install.sh" | cut -d: -f1)"
_o="$(grep -n 'cp -f "$_man" /data/adb/asb/generated_overlay_manifest.txt' "$ROOT/common/install.sh" | head -1 | cut -d: -f1)"
_w="$(grep -n 'asb_write_device_pack_manifest "$_asb_dpm_pack_name" write' "$ROOT/common/install.sh" | cut -d: -f1)"
[ -n "$_a" ] && [ -n "$_o" ] && [ -n "$_w" ] || fail "announce/write calls missing"
[ "$_a" -lt "$_o" ] && [ "$_o" -lt "$_w" ] || fail "manifest written before the overlay ($_a $_o $_w)"
# Run the producer itself with a camera overlay present.
awk '/^asb_write_device_pack_manifest\(\) \{/,/^}/' "$ROOT/common/install.sh" > "$TMP/f.sh"
sed -i "s|/data/adb/asb|$TMP/asb|g" "$TMP/f.sh"
mkdir -p "$TMP/mod/odm/etc/camera"
getprop() { printf '%s\n' 'test/vendor/device:16/TEST/1:user/release-keys'; }
ui_print() { :; }
MODPATH="$TMP/mod"
. "$TMP/f.sh"
asb_write_device_pack_manifest OnePlus12 write
grep -qx 'domain=properties' "$TMP/asb/device_pack_verified" || fail "properties domain missing"
grep -qx 'domain=camera' "$TMP/asb/device_pack_verified" || fail "camera domain not granted with overlay present"
! grep -q '^domain=audio' "$TMP/asb/device_pack_verified" || fail "audio domain claimed without an audio overlay"
# test49: with an audio overlay the audio domain is granted too.
mkdir -p "$TMP/mod/odm/etc/audio"
asb_write_device_pack_manifest OnePlus12 write
grep -qx 'domain=audio' "$TMP/asb/device_pack_verified" || fail "audio domain not granted with an audio overlay present"
# ...and its boot consumer no longer deletes the A2DP offload switch the offload policy owns.
awk '/asb_device_pack_allows audio; then/,/^  fi/' "$ROOT/post-fs-data.sh" | grep -v '^ *#' | grep -q 'a2dp_offload' && fail "audio domain consumer still touches the A2DP offload property"
# announce writes nothing.
rm -rf "$TMP/asb"
asb_write_device_pack_manifest OnePlus12 announce 2>/dev/null || true
test ! -e "$TMP/asb/device_pack_verified" || fail "announce wrote the manifest"
# No overlay, no camera domain.
rm -rf "$TMP/mod/odm"
asb_write_device_pack_manifest OnePlus12 write
! grep -q '^domain=camera' "$TMP/asb/device_pack_verified" || fail "camera domain without overlay"
echo "PASS: device pack manifest after overlays"
)

t_awake_last_persist_runtime() (
# Runtime (test51): the last finished screen-off stretch survives a governor restart.
# It lived in memory only, so every report taken the evening a new build went in read
# "not measured yet" after a night of sleep. The real load/save/track code runs on the host
# with mock clocks: a 20-minute stretch at 25 % awake is written once at screen-on, a fresh
# process reads it back, and a damaged or future file is ignored.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
command -v cc >/dev/null 2>&1 || { echo "SKIP awake last persist: no cc"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL awake last persist: $*" >&2; exit 1; }
awk '/^#define ASB_AWAKE_LAST_FILE/ { f = 1 } f { print } f && /^}/ && last ~ /g_awake_pct > 100/ { exit } { last = last2; last2 = $0 }' \
  "$ROOT/src/asb_governor.c" | sed "s#\"/data/adb/asb/awake_last\"#\"$T/awake_last\"#" > "$T/body.c"
grep -q 'static void asb_awake_track' "$T/body.c" && grep -q 'asb_awake_last_save();' "$T/body.c" || fail "extraction"
cat > "$T/t.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
static long g_mono, g_boot;
static long asb_clock_ms(clockid_t c) { return c == CLOCK_MONOTONIC ? g_mono : g_boot; }
static long   g_awake_win_mono_ms = 0, g_awake_win_boot_ms = 0, g_awake_last_mono_ms = 0, g_awake_last_boot_ms = 0;
static int    g_awake_pct = -1, g_awake_last_pct = -1;
static long   g_awake_last_min = 0, g_awake_last_end = 0;
static int    g_awake_last_screen_off = 0;
#include "body.c"
int main(int argc, char **argv) {
    if (argv[1][0] == 'w') {             /* one process: screen off 20 min at 25 % awake, then on */
        g_mono = 1000; g_boot = 1000; asb_awake_track(1);
        for (int i = 1; i <= 20; i++) { g_boot += 60000; g_mono += 15000; asb_awake_track(0); }
        asb_awake_track(1);
    } else {                             /* a fresh process: the first tick loads the file */
        g_mono = 5; g_boot = 5; asb_awake_track(1);
    }
    printf("%d %ld %d\n", g_awake_last_pct, g_awake_last_min, g_awake_last_end > 0);
    return 0;
}
C
cc -std=gnu11 -w -o "$T/t" "$T/t.c" -I"$T" || fail "compile"
[ "$("$T/t" r)" = "-1 0 0" ] || fail "no file should read as not measured: $("$T/t" r)"
[ "$("$T/t" w)" = "25 20 1" ] || fail "stretch not recorded: $("$T/t" w)"
read -r p m e < "$T/awake_last" && [ "$p $m" = "25 20" ] || fail "file: $(cat "$T/awake_last")"
[ "$("$T/t" r)" = "25 20 1" ] || fail "restart lost the stretch: $("$T/t" r)"
echo "garbage" > "$T/awake_last"; [ "$("$T/t" r)" = "-1 0 0" ] || fail "a damaged file was used"
echo "30 40 $(( $(date +%s) + 86400 ))" > "$T/awake_last"; [ "$("$T/t" r)" = "-1 0 0" ] || fail "a future stretch was used"
echo "30 5 100" > "$T/awake_last"; [ "$("$T/t" r)" = "-1 0 0" ] || fail "a stretch under 10 min was used"
echo "PASS awake last persist: the last screen-off stretch is written once at screen-on and read back by a restarted governor; damaged, future or short records are ignored"
)

t_awake_night_stretch_runtime() (
# Runtime (stack plan F1): one night gives one number, and it agrees with the drain.
# 15R test33 read "awake 86 % of 10 min" for a night whose drain was 0.00 %/h over 180 min:
# the governor does not tick in suspend, so the gap from the last screen-off tick to the
# screen-on - the deep sleep itself - was never added, and the last 10+ min stretch overwrote
# the night. The real track code runs on the host with mock clocks.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
command -v cc >/dev/null 2>&1 || { echo "SKIP awake night stretch: no cc"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL awake night stretch: $*" >&2; exit 1; }
awk '/^#define ASB_AWAKE_LAST_FILE/ { f = 1 } f { print } f && /^}/ && last ~ /g_awake_pct > 100/ { exit } { last = last2; last2 = $0 }' \
  "$ROOT/src/asb_governor.c" | sed "s#\"/data/adb/asb/awake_last\"#\"$T/awake_last\"#" > "$T/body.c"
grep -q 'static void asb_awake_stretch_end' "$T/body.c" || fail "extraction"
cat > "$T/t.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
static long g_mono = 1000, g_boot = 1000;
static long asb_clock_ms(clockid_t c) { return c == CLOCK_MONOTONIC ? g_mono : g_boot; }
static long   g_awake_win_mono_ms = 0, g_awake_win_boot_ms = 0, g_awake_last_mono_ms = 0, g_awake_last_boot_ms = 0;
static int    g_awake_pct = -1, g_awake_last_pct = -1;
static long   g_awake_last_min = 0, g_awake_last_end = 0;
static int    g_awake_last_screen_off = 0;
#include "body.c"
#define MIN 60000L
static void off_awake(int m) { for (int i = 0; i < m; i++) { g_mono += MIN; g_boot += MIN; asb_awake_track(0); } }
static void on(void) { asb_awake_track(1); }
int main(int argc, char **argv) {
    on();
    switch (argv[1][0]) {
    case 'n':   /* 10 min awake after the lock, then 3 h of suspend with one minute of alarms */
        off_awake(10); g_mono += MIN; g_boot += 180 * MIN; on(); break;
    case 'k':   /* that night, then a 15-minute spell at 50 % after the morning glance */
        off_awake(10); g_mono += MIN; g_boot += 180 * MIN; on();
        g_mono += MIN; g_boot += MIN; on();
        for (int i = 0; i < 15; i++) { g_mono += MIN / 2; g_boot += MIN; asb_awake_track(0); }
        on(); break;
    case 'l':   /* nine hours without a single tick: longer than the old six-hour bound */
        off_awake(1); g_mono += 2 * MIN; g_boot += 540 * MIN; on(); break;
    case 's':   /* a 15-minute spell at 50 %, nothing else */
        off_awake(1); for (int i = 0; i < 14; i++) { g_mono += MIN / 2; g_boot += MIN; asb_awake_track(0); }
        on(); break;
    case 'w':   /* screen on throughout: nothing is a stretch */
        for (int i = 0; i < 30; i++) { g_mono += MIN; g_boot += MIN; on(); } break;
    }
    printf("%d %ld\n", g_awake_last_pct, g_awake_last_min);
    return 0;
}
C
cc -std=gnu11 -w -o "$T/t" "$T/t.c" -I"$T" || fail "compile"
rm -f "$T/awake_last"; r="$("$T/t" n)"; [ "$r" = "5 190" ] || fail "the suspended tail was not counted: $r (want 5 190)"
rm -f "$T/awake_last"; r="$("$T/t" k)"; [ "$r" = "5 190" ] || fail "a short later stretch replaced the night: $r"
rm -f "$T/awake_last"; r="$("$T/t" l)"; [ "$r" = "0 541" ] || fail "a nine-hour suspended gap was dropped: $r"
rm -f "$T/awake_last"; r="$("$T/t" w)"; [ "$r" = "-1 0" ] || fail "screen-on time became a stretch: $r"
# Kept night from an earlier day (ended 17 h ago): a new, shorter stretch takes its place.
echo "3 420 $(( $(date +%s) - 17 * 3600 ))" > "$T/awake_last"
r="$("$T/t" s)"; [ "$r" = "53 15" ] || fail "a night from an earlier day was kept: $r"
# Kept night from today (ended 2 h ago): the shorter stretch does not replace it.
echo "3 420 $(( $(date +%s) - 2 * 3600 ))" > "$T/awake_last"
r="$("$T/t" s)"; [ "$r" = "3 420" ] || fail "today's night was replaced by a shorter stretch: $r"
# asbdiag: the verdict needs an hour; a shorter stretch shows its number without one.
D="$ROOT/tools/asb_diag.sh"
grep -q 'too short for a verdict' "$D" || fail "asbdiag gives a verdict on any length"
grep -q 'does not match the measured screen-off drain' "$D" || fail "test64: a normal measured night still reads as NOT suspending"
grep -q '_awk_win:-0}" -ge 60' "$D" || fail "asbdiag has no 60-minute gate"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS awake night stretch: the suspended tail up to the screen-on is counted, the longest stretch of a night is kept over a later short one, a nine-hour tick-free gap counts, a night from an earlier day is replaced, the verdict waits for 60 min"
)

t_sleep_failing_verdict_runtime() (
# Runtime (stack plan F2): asbdiag says sleep is failing, at which step, and who is likely
# behind it. 15R: FailedSuspendDelay 2518 s over 4620 attempts, qup_uart 994x and
# hal_bluetooth_lock 1013x - all in the report, no conclusion. The real block runs on mock
# sysfs in bash, dash and busybox sh.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL sleep failing verdict: $*" >&2; exit 1; }
awk '/^# Stack plan F2:/ { f = 1 } f { print } /^# end F2$/ { exit }' "$ROOT/tools/asb_diag.sh" \
  | sed -e "s#_swk=/sys/class/wakeup#_swk=\$T/wk#" -e "s#_swt=/data/adb/asb/wakelock_top#_swt=\$T/wlt#" > "$T/f2.sh"
grep -q '^# end F2$' "$T/f2.sh" || fail "extraction"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
mkdir -p "$T/ss"
run() { _o=""; for sh in bash mksh dash "busybox sh"; do
    command -v ${sh%% *} >/dev/null 2>&1 || continue
    _r="$(T="$T" _ss="$T/ss" $sh -c 'P() { printf "%s\n" "$1"; }; NOTE() { P "  (i) $1"; }; . "$T/$1"' x "${1:-f2.sh}" 2>&1)"
    [ -z "$_o" ] || [ "$_o" = "$_r" ] || fail "$sh differs: $_r"; _o="$_r"; done; printf '%s\n' "$_o"; }
wk() { mkdir -p "$T/wk/w$1"; echo "$2" > "$T/wk/w$1/name"; echo "$3" > "$T/wk/w$1/wakeup_count"; }
# 1. The 15R night: Android backs off after failed suspends, no per-source abort counters.
echo 3100 > "$T/ss/success"; echo 0 > "$T/ss/fail"
printf '%s\n' 'PowerManagerService.WakeLocks|1715000|381' 'SuspendControl.FailedSuspendDelay|2518000|4620' \
  'rmnet_ctl|178000|90' '1994000.qcom,qup_uart|132000|994' 'hal_bluetooth_lock|120000|1013' 'com.whatsapp|60000|4000' > "$T/wlt"
o="$(run)"
printf '%s\n' "$o" | grep -q '\[WARN\] SLEEP IS FAILING:.*2518 s after 4620 failed attempts' || fail "15R night not called failing: $o"
printf '%s\n' "$o" | grep -q 'likely culprit (sources taken about as often as the failed suspends): 1994000.qcom,qup_uart (994x), hal_bluetooth_lock (1013x)$' || fail "culprit: $o"
printf '%s\n' "$o" | grep -q -- '-> Bluetooth: a connected device' || fail "Bluetooth hint: $o"
printf '%s\n' "$o" | grep -q 'whatsapp\|rmnet_ctl\|PowerManagerService' && fail "an app or a system aggregate was named: $o"
# 2. Kernel counters: the failing step and the sources that aborted suspends.
echo 200 > "$T/ss/success"; echo 120 > "$T/ss/fail"; echo 7 > "$T/ss/failed_freeze"; echo 110 > "$T/ss/failed_suspend"
wk 1 wlan_rx_wake 40; wk 2 alarmtimer 3; wk 3 ipa_ws 90; wk 4 SuspendControl.X 999; wk 5 idle 0
o="$(run)"
printf '%s\n' "$o" | grep -q 'SLEEP IS FAILING: 120 of 320 suspend attempts failed' || fail "counter verdict: $o"
printf '%s\n' "$o" | grep -q 'failing step: suspend (110 of the failures)$' || fail "step: $o"
printf '%s\n' "$o" | grep -q 'likely culprit (wake events per source since boot): ipa_ws (90x), wlan_rx_wake (40x), alarmtimer (3x)$' || fail "abort counters: $o"
printf '%s\n' "$o" | grep -q -- '-> mobile data' || fail "mobile data hint: $o"
# 2b. Owner 24.12: 245 failed suspends next to a source counted 181900 times. That counter rises on
# every event while a suspend check is armed, so a top count above the failures names no culprit:
# the list stays, the "likely culprit" label and the hint do not.
echo 8 > "$T/ss/success"; echo 245 > "$T/ss/fail"; : > "$T/wlt"
wk 1 fastrpc-non_secure 181900; wk 2 hbp_ws 34391; wk 3 IPA_WS 69674
o="$(run)"
printf '%s\n' "$o" | grep -q '(i)   wake events per source since boot: fastrpc-non_secure (181900x), IPA_WS (69674x), hbp_ws (34391x)$' || fail "implausible list: $o"
printf '%s\n' "$o" | grep -q 'likely culprit: not named - the top source counts 181900 events against 245 failed suspends' || fail "implausible counts still name a culprit: $o"
printf '%s\n' "$o" | grep -q -- '  -> \|likely culprit (' && fail "a hint from implausible counts: $o"
# Android's own count of failed attempts is a bound too (the kernel's counter is this boot's).
printf '%s\n' 'SuspendControl.FailedSuspendDelay|2518000|200000' > "$T/wlt"
o="$(run)"
printf '%s\n' "$o" | grep -q 'likely culprit (wake events per source since boot): fastrpc-non_secure (181900x)' || fail "a count inside Android's failure count lost its line: $o"
# Only from a snapshot taken in this boot: the per-source counts start at boot, so an earlier
# boot's failed attempts cannot make room for a top count above this boot's failures.
echo 40 > "$T/ss/success"; echo 60 > "$T/ss/fail"; rm -rf "$T/wk"; wk 1 IPA_WS 150; wk 2 rmnet_ctl 30
printf '%s\n' 'SuspendControl.FailedSuspendDelay|200000|400' > "$T/wlt"; touch -d '2001-01-01 00:00:00' "$T/wlt"
o="$(run)"
printf '%s\n' "$o" | grep -q 'likely culprit: not named - the top source counts 150 events against 60 failed suspends' || fail "an earlier boot's failure count named a culprit: $o"
printf '%s\n' "$o" | grep -q -- '  -> \|likely culprit (' && fail "a hint from an earlier boot's bound: $o"
touch "$T/wlt"
o="$(run)"
printf '%s\n' "$o" | grep -q 'likely culprit (wake events per source since boot): IPA_WS (150x), rmnet_ctl (30x)$' || fail "this boot's snapshot no longer bounds the count: $o"
# 3. A healthy night: a few failures, short back-off - no alarm.
rm -rf "$T/wk" "$T/ss"/failed_*; echo 900 > "$T/ss/success"; echo 12 > "$T/ss/fail"
printf '%s\n' 'SuspendControl.FailedSuspendDelay|176000|284' > "$T/wlt"
o="$(run)"
printf '%s\n' "$o" | grep -q 'SLEEP IS FAILING' && fail "a healthy night was called failing: $o"
printf '%s\n' "$o" | grep -q 'sleep attempts: mostly succeed (12 failed of 912 since boot; FailedSuspendDelay 176 s / 284x since the last unplug)' || fail "healthy line: $o"
# 3b. Fresh boot (OP15 04.12): the kernel has tried nothing yet while Android's counter spans
# the time since the unplug. Not "0 failed of 0" as a verdict.
echo 0 > "$T/ss/success"; echo 0 > "$T/ss/fail"
printf '%s\n' 'SuspendControl.FailedSuspendDelay|352000|537' > "$T/wlt"
o="$(run)"
printf '%s\n' "$o" | grep -q 'mostly succeed\|0 failed of 0\|SLEEP IS FAILING' && fail "fresh boot read as a verdict: $o"
printf '%s\n' "$o" | grep -q "sleep attempts: none yet since this boot; Android's FailedSuspendDelay 352 s / 537x covers the time since the last unplug" || fail "fresh boot line: $o"
# 3c. test39: 9 min after a reboot an owner report said SLEEP IS FAILING from a 959 s back-off in a
# wakelock snapshot taken before the boot, with 0 suspend attempts this boot. A snapshot older than
# the boot is not a verdict; one taken in this boot still is.
printf '%s\n' 'SuspendControl.FailedSuspendDelay|959000|1555' > "$T/wlt"; touch -d '2001-01-01 00:00:00' "$T/wlt"
o="$(run)"
printf '%s\n' "$o" | grep -q 'SLEEP IS FAILING' && fail "a previous boot's back-off failed a fresh boot: $o"
printf '%s\n' "$o" | grep -q "sleep attempts: none yet since this boot; Android's FailedSuspendDelay 959 s / 1555x" || fail "fresh boot with an old snapshot: $o"
touch "$T/wlt"
o="$(run)"
printf '%s\n' "$o" | grep -q '\[WARN\] SLEEP IS FAILING:; Android waited 959 s after 1555 failed attempts' || fail "this boot's own long back-off lost its verdict: $o"
# 3d. L12: the same failures over a night measured at 6% awake for 492 min (the OP15) - a note
# with the detail and the culprit, not a warning; a short or restless stretch keeps the warning.
echo 200 > "$T/ss/success"; echo 120 > "$T/ss/fail"
o="$(_awk_pct=6 _awk_win=492; export _awk_pct _awk_win; run)"
printf '%s\n' "$o" | grep -q 'WARN' && fail "a night that slept was warned about: $o"
printf '%s\n' "$o" | grep -q '(i) suspend attempts fail, but the night slept (awake 6% of 492 min): 120 of 320 suspend attempts failed' || fail "good-night note: $o"
o="$(_awk_pct=31 _awk_win=492; export _awk_pct _awk_win; run)"
printf '%s\n' "$o" | grep -q '\[WARN\] SLEEP IS FAILING: 120 of 320' || fail "a restless night lost its warning: $o"
# OP15 13.12: kernel counters are this boot's, a pre-boot snapshot's back-off is said as such.
printf '%s\n' "$o" | grep -q '120 of 320 suspend attempts failed since boot; Android waited 959 s after 1555 failed attempts (FailedSuspendDelay, since the last unplug)$' || fail "this boot's snapshot label: $o"
touch -d '2001-01-01 00:00:00' "$T/wlt"; o="$(_awk_pct=6 _awk_win=492; export _awk_pct _awk_win; run)"
printf '%s\n' "$o" | grep -q 'failed attempts (FailedSuspendDelay, since the last unplug, snapshot from before this boot)$' || fail "pre-boot snapshot not labelled: $o"
touch "$T/wlt"
o="$(_awk_pct=4 _awk_win=40; export _awk_pct _awk_win; run)"
printf '%s\n' "$o" | grep -q '\[WARN\] SLEEP IS FAILING: 120 of 320' || fail "a 40 min stretch cleared the warning: $o"
# The stretch is kept across restarts: a night that ended before this boot is not the outcome
# of this boot's attempts. The warning stays, with the old night as context; a stretch that
# ended in this boot still clears it.
o="$(_awk_pct=6 _awk_win=492 _aw_end=1; export _awk_pct _awk_win _aw_end; run)"
printf '%s\n' "$o" | grep -q 'night slept' && fail "a night from before this boot cleared the warning: $o"
printf '%s\n' "$o" | grep -q '\[WARN\] SLEEP IS FAILING: 120 of 320 suspend attempts failed since boot.*; last measured night, before this boot: awake 6% of 492 min - not this boot.s$' || fail "an earlier night is not said as context beside the warning: $o"
o="$(_awk_pct=6 _awk_win=492 _aw_end="$(date +%s)"; export _awk_pct _awk_win _aw_end; run)"
printf '%s\n' "$o" | grep -q '(i) suspend attempts fail, but the night slept (awake 6% of 492 min): 120 of 320' || fail "a night of this boot no longer clears the warning: $o"
printf '%s\n' "$o" | grep -q 'WARN\|before this boot' && fail "a night of this boot was called an earlier one: $o"
o="$(_awk_pct=31 _awk_win=492 _aw_end=1; export _awk_pct _awk_win _aw_end; run)"
printf '%s\n' "$o" | grep -q 'last measured night' && fail "a restless earlier night was offered as context: $o"
# The end of the stretch comes from the block that picks the kept stretch, and without it the
# verdict takes the stretch for one of this boot. Both blocks run together on a mock state, ten
# hours after boot, with the kept stretch ending before the boot and inside it.
awk '/^_awk_pct="\$\(grep -m1/ { f = 1 } f { print } /^# end F2$/ { exit }' "$ROOT/tools/asb_diag.sh" \
  | sed -e "s#/dev/.asb/state#\$T/state#g" -e "s#/data/adb/asb/doze_level_since#\$T/doze_level_since#g" \
        -e 's#^_ss=/sys/power/suspend_stats#_ss="$T/ss"#' -e "s#/proc/uptime#\$T/uptime#g" -e "s#/proc/timer_list#\$T/timer_list#g" \
        -e "s#_swk=/sys/class/wakeup#_swk=\$T/wk#" -e "s#_swt=/data/adb/asb/wakelock_top#_swt=\$T/wlt#" > "$T/all.sh"
grep -q '^# end F2$' "$T/all.sh" && grep -q '^_ss="\$T/ss"$' "$T/all.sh" && grep -q 'awake_last_end=. \$T/state' "$T/all.sh" || fail "extraction of the two blocks"
echo '36000.00 1.00' > "$T/uptime"; now="$(date +%s)"
printf 'awake_pct_screenoff=-1\nawake_last_pct=6\nawake_last_min=492\nawake_last_end=%s\n' "$((now - 40000))" > "$T/state"
o="$(run all.sh)"
printf '%s\n' "$o" | grep -q '(i) longest screen-off stretch of the last night' || fail "the kept stretch did not stand in: $o"
printf '%s\n' "$o" | grep -q 'night slept' && fail "the kept stretch of an earlier boot cleared the warning in the full section: $o"
printf '%s\n' "$o" | grep -q '\[WARN\] SLEEP IS FAILING: 120 of 320 .*; last measured night, before this boot: awake 6% of 492 min' || fail "the end of the kept stretch does not reach the verdict: $o"
printf 'awake_pct_screenoff=-1\nawake_last_pct=6\nawake_last_min=492\nawake_last_end=%s\n' "$((now - 600))" > "$T/state"
o="$(run all.sh)"
printf '%s\n' "$o" | grep -q '(i) suspend attempts fail, but the night slept (awake 6% of 492 min): 120 of 320' || fail "the kept stretch of this boot no longer clears the warning in the full section: $o"
printf '%s\n' "$o" | grep -q 'WARN\|before this boot' && fail "the kept stretch of this boot was called an earlier one: $o"
grep -q '_sf_okn=1' "$ROOT/tools/asb_diag.sh" && grep -q '^_awk_pct=' "$ROOT/tools/asb_diag.sh" || fail "the night outcome does not reach the verdict"
# 4. Nothing failing and no back-off: silent.
echo 0 > "$T/ss/fail"; : > "$T/wlt"
[ -z "$(run)" ] || fail "spoke with nothing to say: $(run)"
echo "PASS sleep failing verdict: failed suspends or a long FailedSuspendDelay give one verdict with the failing step and the likely culprit (kernel abort counters, else sources that track the failures; apps and aggregates never named), a hint per culprit class, silence on a healthy night, and nothing from before this boot bounds a culprit or clears the warning"
)

t_doze_night_compare_runtime() (
# Runtime (stack plan F3): extreme Doze becomes a default only after a night on it measures no
# more awake than a night on stock. asbdiag names the level a stretch ran on, and whether the
# level changed inside it; asb_doze_apply.sh records the level with the time it took effect.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL doze night compare: $*" >&2; exit 1; }
D="$ROOT/runtime/asb_doze_apply.sh"
awk '/^# Stack plan F3: the level and when/ { f = 1 } f && /^# Only the timings that decide WHEN/ { exit } f { print }' "$D" > "$T/rec.sh"
grep -q 'doze_level_since' "$T/rec.sh" || fail "doze_apply does not record the level"
awk 'NR == FNR && /^# Stack plan F3: the level/ { print FNR; exit }' "$D" > "$T/n1"
awk '/^if \[ "\$\{1:-\}" = list \]; then/ { print NR; exit }' "$D" > "$T/n2"
[ "$(cat "$T/n2")" -lt "$(cat "$T/n1")" ] || fail "the record is written before the read-only list mode exits"
for sh in bash dash "busybox sh"; do
  command -v ${sh%% *} >/dev/null 2>&1 || continue
  rm -f "$T/doze_level_since"
  _DZ_DIR="$T" _lvl=extreme $sh "$T/rec.sh" || fail "$sh: record"
  read -r l t1 < "$T/doze_level_since"; [ "$l" = extreme ] || fail "$sh: level $l"
  echo "extreme 100" > "$T/doze_level_since"
  _DZ_DIR="$T" _lvl=extreme $sh "$T/rec.sh"
  [ "$(cat "$T/doze_level_since")" = "extreme 100" ] || fail "$sh: an unchanged level moved its time"
  _DZ_DIR="$T" _lvl=stock $sh "$T/rec.sh"
  read -r l t2 < "$T/doze_level_since"; [ "$l" = stock ] && [ "$t2" -gt 100 ] || fail "$sh: a change was not recorded"
done
# asbdiag: the night verdict block, run on a mock state with the level set before / inside it.
awk '/^_awk_pct="\$\(grep -m1/ { f = 1 } f { print } /^# A second, independent source/ { exit }' "$ROOT/tools/asb_diag.sh" \
  | sed -e "s#/dev/.asb/state#$T/state#g" -e "s#/data/adb/asb/doze_level_since#$T/doze_level_since#g" > "$T/aw.sh"
now="$(date +%s)"
printf 'awake_pct_screenoff=-1\nawake_last_pct=3\nawake_last_min=420\nawake_last_end=%s\n' "$((now - 3600))" > "$T/state"
for sh in bash dash "busybox sh"; do
  command -v ${sh%% *} >/dev/null 2>&1 || continue
  echo "extreme $((now - 3600 - 430 * 60))" > "$T/doze_level_since"
  o="$($sh -c 'NOTE() { printf "  (i) %s\n" "$1"; }; . "$1"' x "$T/aw.sh" 2>&1)"
  printf '%s\n' "$o" | grep -q 'Doze during this stretch: extreme throughout' || fail "$sh: level held: $o"
  echo "extreme $((now - 3600 - 100 * 60))" > "$T/doze_level_since"
  o="$($sh -c 'NOTE() { printf "  (i) %s\n" "$1"; }; . "$1"' x "$T/aw.sh" 2>&1)"
  printf '%s\n' "$o" | grep -q 'Doze changed to extreme at .* not a clean night' || fail "$sh: level changed inside: $o"
  rm -f "$T/doze_level_since"
  o="$($sh -c 'NOTE() { printf "  (i) %s\n" "$1"; }; . "$1"' x "$T/aw.sh" 2>&1)"
  printf '%s\n' "$o" | grep -q 'Doze' && fail "$sh: spoke of Doze without a record: $o"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
echo "PASS doze night compare: the Doze level is recorded with the time it took effect (only on a change, never by the list mode), and asbdiag says whether the night stretch ran on one level throughout or the level changed inside it"
)

t_asbdiag_sleep_attempts_honest_runtime() (
# Runtime (OP15 test58, 04.12): 30 min after a reboot asbdiag said "sleep attempts: mostly
# succeed (6 failed of 8)" and "suspended 0% of 0 h uptime". The words now follow the numbers:
# a handful of attempts gets no verdict, "mostly succeed" needs fewer than 1 in 10 failed, a
# higher share is said as it is, and an uptime under two hours is given in minutes. The real
# blocks run on mock sysfs in bash, dash and busybox sh.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL asbdiag sleep attempts honest: $*" >&2; exit 1; }
D="$ROOT/tools/asb_diag.sh"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
awk '/^# Stack plan F2:/ { f = 1 } f { print } /^# end F2$/ { exit }' "$D" \
  | sed -e "s#_swk=/sys/class/wakeup#_swk=\$T/wk#" -e "s#_swt=/data/adb/asb/wakelock_top#_swt=\$T/wlt#" > "$T/f2.sh"
awk '/^# A second, independent source/ { f = 1 } /^# Stack plan F2:/ { exit } f { print }' "$D" \
  | sed -e 's#^_ss=/sys/power/suspend_stats#_ss="$T/ss"#' -e "s#/proc/uptime#\$T/uptime#" -e "s#/proc/timer_list#\$T/timer_list#" -e 's#"/sys/bus/#"$T/bus/#g' > "$T/ss.sh"
grep -q '^# end F2$' "$T/f2.sh" && grep -q 'second source' "$T/ss.sh" || fail "extraction"
grep -q '"\$T/bus/platform/devices/\$_ss_dev"' "$T/ss.sh" && ! grep -q '/sys/bus/' "$T/ss.sh" || fail "the driver lookup would read this machine's devices"
mkdir -p "$T/ss"
run() { _o=""; for sh in bash mksh dash "busybox sh"; do
    command -v ${sh%% *} >/dev/null 2>&1 || continue
    _r="$(T="$T" _ss="$T/ss" $sh -c 'P() { printf "%s\n" "$1"; }; NOTE() { P "  (i) $1"; }; . "$T/$1"' x "$1" 2>&1)"
    [ -z "$_o" ] || [ "$_o" = "$_r" ] || fail "$sh differs: $_r"; _o="$_r"; done; printf '%s\n' "$_o"; }
# 1. The test58 report: 2 suspends, 6 failed, Android's back-off since the unplug.
echo 2 > "$T/ss/success"; echo 6 > "$T/ss/fail"
printf '%s\n' 'SuspendControl.FailedSuspendDelay|352000|537' > "$T/wlt"
o="$(run f2.sh)"
printf '%s\n' "$o" | grep -q 'mostly succeed\|SLEEP IS FAILING' && fail "6 of 8 failed read as a verdict: $o"
printf '%s\n' "$o" | grep -q 'sleep attempts: 6 failed of 8 since boot - too few attempts for a verdict yet (the phone has mostly been awake); FailedSuspendDelay 352 s / 537x since the last unplug$' || fail "few attempts line: $o"
# 2. Enough attempts, one in five failed, under the 50-failure bar: said as it is.
echo 160 > "$T/ss/success"; echo 40 > "$T/ss/fail"; : > "$T/wlt"
o="$(run f2.sh)"
printf '%s\n' "$o" | grep -q 'mostly succeed' && fail "20 % failed called mostly succeeding: $o"
printf '%s\n' "$o" | grep -q 'sleep attempts: often fail (40 failed of 200 since boot, 20%) - below the 50-failure bar for SLEEP IS FAILING; recheck after a night$' || fail "often-fail line: $o"
printf '%s\n' "$o" | grep -q 'FailedSuspendDelay 0 s' && fail "an empty back-off counter was printed: $o"
# 3. Fewer than 1 in 10 failed: mostly succeed, as before.
echo 900 > "$T/ss/success"; echo 12 > "$T/ss/fail"
printf '%s\n' "$(run f2.sh)" | grep -q 'sleep attempts: mostly succeed (12 failed of 912 since boot)$' || fail "healthy line: $(run f2.sh)"
# 4. Kernel counters: 30 min of uptime read "0 h"; under two hours it is minutes.
echo 2 > "$T/ss/success"; echo 6 > "$T/ss/fail"
echo '1792.40 5000.00' > "$T/uptime"; printf 'Timer List Version: v0.9\nnow at 1790000000000 nsecs\n' > "$T/timer_list"
o="$(run ss.sh)"
printf '%s\n' "$o" | grep -q 'kernel counters (second source): 2 suspend(s), 6 failed since boot; suspended 0% of 29 min uptime (screen-on time included)$' || fail "minutes uptime: $o"
printf '%s\n' "$o" | grep -q ' 0 h uptime' && fail "0 h uptime printed: $o"
echo '36000.00 1.00' > "$T/uptime"; printf 'now at 18000000000000 nsecs\n' > "$T/timer_list"
printf '%s\n' "$(run ss.sh)" | grep -q 'suspended 50% of 10 h uptime' || fail "hours uptime: $(run ss.sh)"
# 5. The kernel keeps the last failed step, errno and device apart, and writes the device only
# when a device callback refuses. A failure at the freeze step beside a device kept from an
# earlier attempt was printed as one event: "alarmtimer at freeze, the device was busy".
echo 100 > "$T/ss/success"; echo 60 > "$T/ss/fail"
echo alarmtimer.0.auto > "$T/ss/last_failed_dev"; echo freeze > "$T/ss/last_failed_step"; echo -16 > "$T/ss/last_failed_errno"
o="$(run ss.sh)"
printf '%s\n' "$o" | grep 'alarmtimer.0.auto' | grep -q 'at freeze\|freeze (' && fail "the device of an earlier attempt is blamed for a freeze failure: $o"
printf '%s\n' "$o" | grep -q 'the device was busy' && fail "a freeze failure is explained as a busy device: $o"
printf '%s\n' "$o" | grep -q '(i) last failed step: freeze (-16, usually a wake-up source pending while tasks were being frozen) - no device refused at this step$' || fail "freeze step line: $o"
printf '%s\n' "$o" | grep -q '(i) last device that refused to suspend (an earlier attempt): alarmtimer.0.auto$' || fail "earlier device line: $o"
printf '%s\n' "$o" | grep -q 'alarmtimer -16: an alarm was due within 2 s, so the kernel did not suspend - not a driver fault' || fail "alarm timer note: $o"
# The driver goes with the device it belongs to, on the earlier-attempt line.
mkdir -p "$T/bus/platform/devices/alarmtimer.0.auto" "$T/bus/platform/drivers/alarmtimer"
ln -s ../../drivers/alarmtimer "$T/bus/platform/devices/alarmtimer.0.auto/driver"
o="$(run ss.sh)"
printf '%s\n' "$o" | grep -q '(i) last device that refused to suspend (an earlier attempt): alarmtimer.0.auto (driver alarmtimer)$' || fail "driver of the earlier device: $o"
printf '%s\n' "$o" | grep -q 'last failed step: freeze.*driver' && fail "a driver on the freeze line: $o"
# The alarm timer's own refusal, at the device step: one event as before, and not a driver fault.
echo suspend > "$T/ss/last_failed_step"
o="$(run ss.sh)"
printf '%s\n' "$o" | grep -q '(i) last failed suspend: alarmtimer.0.auto (driver alarmtimer) at suspend (-16, the device was busy)$' || fail "alarm timer device step line changed: $o"
printf '%s\n' "$o" | grep -q '(i)   (alarmtimer -16: an alarm was due within 2 s, so the kernel did not suspend - not a driver fault)$' || fail "the alarm timer's refusal reads as a busy driver: $o"
echo freeze > "$T/ss/last_failed_step"
# No device on record: the freeze line stands alone.
: > "$T/ss/last_failed_dev"
o="$(run ss.sh)"
printf '%s\n' "$o" | grep -q 'last failed step: freeze' || fail "freeze step line without a device: $o"
printf '%s\n' "$o" | grep -q 'an earlier attempt\|alarm was due\|no device named' && fail "a device line without a device: $o"
# Another device after a freeze failure gets no alarm note.
echo 1c00000.example > "$T/ss/last_failed_dev"
o="$(run ss.sh)"
printf '%s\n' "$o" | grep -q 'an earlier attempt): 1c00000.example$' || fail "earlier device line for a driver: $o"
printf '%s\n' "$o" | grep -q 'alarm was due' && fail "the alarm note on another device: $o"
# A device step is one event, and reads as before.
echo suspend > "$T/ss/last_failed_step"
o="$(run ss.sh)"
printf '%s\n' "$o" | grep -q '(i) last failed suspend: 1c00000.example at suspend (-16, the device was busy)$' || fail "device step line changed: $o"
printf '%s\n' "$o" | grep -q 'last failed step\|an earlier attempt\|alarm was due' && fail "a device step was split or given the alarm note: $o"
echo "PASS asbdiag sleep attempts honest: few attempts get no verdict, 'mostly succeed' only under 1 in 10 failed, a higher share is said as it is, an empty back-off counter is not printed, a short uptime is given in minutes, a failure at the freeze step is not pinned on the device left from an earlier attempt, and the alarm timer's refusal is not read as a driver fault at either step"
)

t_asbdiag_zygisk_ack_lsposed_honest_runtime() (
# Runtime (OP15 test58): (1) "companion: events accepted; policy acknowledgement pending" with
# written_gen equal to the report's own time - the policy had been rewritten after the
# companion's last report, and acknowledgement comes only with the next app start. The REAL
# asb_zygisk_info.sh now says what the companion had loaded and whether the policy is newer
# than its report; asbdiag keeps "pending" only for a companion that reported after the write
# and still holds an older policy. (2) The automatic allowlist arrives ranked by use, and a
# mere reorder no longer rewrites the policy. (3) LSPosed lighter changes whose scope came
# back are no longer called "(active)".
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL asbdiag zygisk ack / lsposed honest: $*" >&2; exit 1; }
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
# --- (1a) the collector: loaded generation and policy-after-report, read only.
mkdir -p "$T/mod/zygisk" "$T/mod/config" "$T/run" "$T/data/asb/zygisk_observer" "$T/proc"
printf 'zygisk_enabled=1\nzygisk_mode=observer\nzygisk_launch=1\n' > "$T/mod/config/governor.conf"
printf 'v=2\ngen=1796415572\nobserver=1\nhints=0\nlaunch=1\nledger=0\npkg=com.example.app\n' > "$T/mod/zygisk/policy"
printf 'Z\tpolicy_generation\t804435\nZ\tpolicy_generation_seen\t804435\nZ\tevents_total\t5\n' > "$T/run/state.arm64-v8a.tsv"
echo '1800.00 0.00' > "$T/proc/uptime"
touch -d '2026-12-04 20:17:00' "$T/run/state.arm64-v8a.tsv"; touch -d '2026-12-04 20:19:32' "$T/mod/zygisk/policy"
info() { ( MODDIR="$T/mod"; PROC="$T/proc"; DATA="$T/data"; ASB_ZYGISK_DIR="$T/data/asb/zygisk_observer"; ASB_ZYGISK_RUN_DIR="$T/run"
  _emit() { printf '%s\t%s\t%s\n' "$1" "$2" "$3"; }; _read() { cat "$1" 2>/dev/null; }
  . "$ROOT/runtime/asb_zygisk_info.sh"; _asb_zygisk_info ) 2>/dev/null; }
before="$(sha256sum "$T/mod/zygisk/policy" "$T/run/state.arm64-v8a.tsv")"
info > "$T/rows"
[ "$before" = "$(sha256sum "$T/mod/zygisk/policy" "$T/run/state.arm64-v8a.tsv")" ] || fail "the collector changed the policy or the companion state"
grep -Fqx "$(printf 'zygisk_observer\tpolicy_loaded_generation\t804435')" "$T/rows" || fail "loaded generation: $(grep policy_ "$T/rows")"
grep -Fqx "$(printf 'zygisk_observer\tpolicy_written_after_report\t1')" "$T/rows" || fail "policy after report: $(grep policy_ "$T/rows")"
touch -d '2026-12-04 20:25:00' "$T/run/state.arm64-v8a.tsv"
info | grep -Fqx "$(printf 'zygisk_observer\tpolicy_written_after_report\t0')" || fail "a report newer than the policy read as older"
# --- (1b) asbdiag's companion line on rows like the report's.
{ printf 'P() { printf "%%s\\n" "$*"; }\nNOTE() { printf "%%s\\n" "$*"; }\n'
  printf '_asb_observer_diag="$(cat "$T/diag.rows")"\n'
  sed -n '/^    _asb_zdiag_field() {/,/^    P "  RAW PRESSURE/p' "$ROOT/tools/asb_diag.sh" | sed '$d'
} > "$T/zy.sh"
rows() { { printf 'zygisk_observer\tlink_state\tconnected\nzygisk_observer\tenabled\t1\nzygisk_observer\tsafe_mode\toff\n'
  printf 'zygisk_observer\tevents_dropped_invalid\t0\nzygisk_observer\tpolicy_generation\t1796415572\n'
  printf 'zygisk_observer\tpolicy_seen_generation\t%s\nzygisk_observer\tpolicy_loaded_generation\t%s\n' "$1" "$2"
  [ -z "$3" ] || printf 'zygisk_observer\tpolicy_written_after_report\t%s\n' "$3"
  cat "$T/ll.rows" 2>/dev/null || true; } > "$T/diag.rows"; }
zy() { for sh in bash dash "busybox sh"; do command -v ${sh%% *} >/dev/null 2>&1 || continue
  T="$T" MODDIR="$T/mod" $sh "$T/zy.sh" > "$T/zy.$sh.out" 2>&1 || fail "$sh: asbdiag block failed: $(cat "$T/zy.$sh.out")"; done; cat "$T/zy.bash.out"; }
rows 804435 804435 1; o="$(zy)"
printf '%s\n' "$o" | grep -q "companion  : events accepted; the policy was rewritten after the companion's last report - it is read at the next app start (not a fault)$" || fail "rewrite after the report: $o"
printf '%s\n' "$o" | grep -q 'written_gen=1796415572 acknowledged_gen=804435 loaded_gen=804435 ' || fail "policy evidence: $o"
rows 804435 1796415572 0; o="$(zy)"
printf '%s\n' "$o" | grep -q 'companion  : PASS - accepted senders, no refused frame, current policy loaded; no app started under it yet' || fail "loaded, no start yet: $o"
rows 1796415572 1796415572 0
zy | grep -q 'companion  : PASS - accepted senders, no refused frame, policy acknowledged' || fail "acknowledged: $(zy)"
rows 804435 804435 0; o="$(zy)"
printf '%s\n' "$o" | grep -q 'companion  : events accepted; policy acknowledgement pending (the companion reported after the policy was written and still holds an older one)' || fail "a real stale policy was excused: $o"
rows 804435 0 ""
zy | grep -q 'policy acknowledgement pending' || fail "an older collector without the new fields was excused: $(zy)"
# --- (3) LSPosed lighter: a returned scope's change is not "(active)".
mkdir -p "$T/mod/runtime"
cat > "$T/mod/runtime/asb_lsposed_lite.sh" <<'LL'
printf '%s\n' version=1 auto=1 pending_reboot=0 evidence_age=10 usage=ok ledger=1 \
  'back|com.mod.a|com.app.one|1' \
  'j|1|100|user|scope_del|com.mod.a|com.app.one|0|1|active' \
  'j|2|100|user|scope_del|com.mod.a|com.app.two|0|1|active' \
  'j|3|100|user|scope_del|com.mod.a|com.app.six|0|1|active' \
  'j|4|100|user|scope_del|com.mod.a|com.app.ten|0|1|undone' 'jback|1' 'jback|3'
LL
printf 'lsposed_hooks\tpresent\t1\nlsposed_hooks\tfindings\t0\n' > "$T/ll.rows"
rows 1796415572 1796415572 0; o="$(zy)"
printf '%s\n' "$o" | grep -q 'lighter    : .* changes_active=1 changes_came_back=2$' || fail "active count: $(printf '%s\n' "$o" | grep lighter)"
printf '%s\n' "$o" | grep -q 'change #1 100 by user: scope_del com.mod.a com.app.one (scope came back - not in effect now; the journal keeps it for undo)$' || fail "#1: $o"
printf '%s\n' "$o" | grep -q 'change #3 .*(scope came back - not in effect now' || fail "#3 (jback without a candidate row): $o"
printf '%s\n' "$o" | grep -q 'change #2 100 by user: scope_del com.mod.a com.app.two (active)$' || fail "#2 still in effect: $o"
printf '%s\n' "$o" | grep -q 'change #4 .*(undone)$' || fail "#4 undone: $o"
printf '%s\n' "$o" | grep -q 'came back: com.mod.a in com.app.one after change #1 removed it' || fail "came back line: $o"
# --- (2) a reorder of the automatic allowlist keeps the policy and its generation.
Z="$T/z"; mkdir -p "$Z/mod/config" "$Z/mod/zygisk" "$Z/state/zygisk_observer" "$Z/bin" "$Z/run"
printf 'zygisk_enabled=1\nzygisk_mode=observer\nzygisk_hints=0\nzygisk_launch=0\nzygisk_ledger=1\n' > "$Z/mod/config/governor.conf"
printf '#!/bin/sh\nprintf "package:com.app.alpha\\npackage:com.app.beta\\n"\n' > "$Z/bin/pm"; chmod +x "$Z/bin/pm"
printf 'version=2\nmode=observe\nupdated=5\n' > "$Z/state/zygisk_observer/auto"
printf 'com.app.alpha\ncom.app.beta\n' > "$Z/state/zygisk_observer/packages.list"
zr() { PATH="$Z/bin:$PATH" ASB_ZYGISK_MODDIR="$Z/mod" ASB_ZYGISK_DIR="$Z/state/zygisk_observer" ASB_ZYGISK_RUN_DIR="$Z/run" \
  ASB_ZYGISK_AOT_COUNT="$Z/state/count" ASB_ZYGISK_AOT_EXCLUDE="$Z/state/excl" sh "$ROOT/runtime/asb_zygisk.sh" "$@"; }
zr sync | grep -q '^policy=written ' || fail "setup: first policy"
g1="$(sed -n 's/^gen=//p' "$Z/mod/zygisk/policy")"; p1="$(stat -c '%i:%Y:%s' "$Z/mod/zygisk/policy")"
printf 'com.app.beta 9 1\ncom.app.alpha 1 1\n' > "$Z/state/count"; sleep 1
zr auto-refresh | grep -qx 'result=refreshed' || fail "auto-refresh"
[ "$(sed -n 's/^gen=//p' "$Z/mod/zygisk/policy")" = "$g1" ] && [ "$(stat -c '%i:%Y:%s' "$Z/mod/zygisk/policy")" = "$p1" ] \
  || fail "a reorder by use rewrote the policy: $(cat "$Z/mod/zygisk/policy")"
[ "$(cat "$Z/state/zygisk_observer/packages.list")" = "$(printf 'com.app.alpha\ncom.app.beta')" ] || fail "a reorder rewrote the list"
printf '#!/bin/sh\nprintf "package:com.app.alpha\\npackage:com.app.beta\\npackage:com.app.gamma\\n"\n' > "$Z/bin/pm"; sleep 1
zr auto-refresh >/dev/null
grep -qx 'pkg=com.app.gamma' "$Z/mod/zygisk/policy" && [ "$(sed -n 's/^gen=//p' "$Z/mod/zygisk/policy")" != "$g1" ] \
  || fail "a new app did not reach the policy with a new generation: $(cat "$Z/mod/zygisk/policy")"
echo "PASS asbdiag zygisk ack / lsposed honest: a policy rewritten after the companion's last report, or loaded with no start since, is not 'pending'; a companion that reported later and kept an old policy still is; a reorder of the automatic allowlist keeps the policy and its generation while a new app still reaches it; LSPosed changes whose scope came back are not called active"
)

t_asbdiag_net_readback_runtime() (
# Runtime (OP15 test59 diag, 14.12): an "ok" network verdict printed the wanted value as live
# (net_congestion_wifi "live cubic" with Wi-Fi off, wifi_country never read), and net_rps
# credited the modem's own rmnet masks to ASB. The REAL blocks run on fixtures.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# /tmp/x/net/<if> keeps the interface at the cut -d/ -f5 field the diag reads.
T="$(mktemp -d /tmp/asbnr.XXXXXX)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL asbdiag net readback: $*" >&2; exit 1; }
D="$ROOT/tools/asb_diag.sh"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
{ cat <<'STUB'
P() { printf "%s\n" "$1"; }; NOTE() { P "  (i) $1"; }; OFF() { P "  [OFF] $1"; }
V() { [ "$3" = "$2" ] && P "  [PASS] $1 want=$2 live=$3" || P "  [FAIL] $1 want=$2 live=$3"; }
cfg() { sed -n "s/^$1=//p" "$T/conf" | tail -1; }
ip() { cat "$T/routes"; }
tc() { cat "$T/tc_$4" 2>/dev/null; }
cmd() { cat "$T/cc_code" 2>/dev/null; }
CONF="$T/conf"
STUB
  sed -n '/^_rps_want=/,/^if \[ -n "\$_txq_want" \]/p' "$D" | sed '$d'
  sed -n '/^_nvf="\/data\/adb\/asb\/net_apply_result"$/,/^fi$/p' "$D"
} | sed -e "s#/data/adb/asb/#\$T/#g" -e "s#/proc/sys/net/ipv4/tcp_congestion_control#\$T/gcc#g" \
        -e "s#/proc/sys/net/core/default_qdisc#\$T/gdq#g" -e "s#/sys/class/net#\$T/net#g" -e "s#/system/bin/ip#\$T/none#g" > "$T/nr.sh"
grep -q 'mobile links left to the platform:\$_rps_mob' "$T/nr.sh" && tail -1 "$T/nr.sh" | grep -qx fi || fail "extraction"
run() { _o=""; for sh in bash dash "busybox sh"; do command -v ${sh%% *} >/dev/null 2>&1 || continue
  _r="$(T="$T" $sh "$T/nr.sh" 2>&1)"; [ -z "$_o" ] || [ "$_o" = "$_r" ] || fail "$sh differs: $_r"; _o="$_r"; done; printf '%s\n' "$_o"; }
printf 'net_rps=little\nnet_congestion=bbr\nnet_qdisc=fq_codel\nnet_congestion_wifi=cubic\nnet_congestion_mobile=bbr\nnet_qdisc_wifi=fq_codel\nnet_qdisc_mobile=fq_codel\nwifi_country=CR\nnet_mtu_probing=1\n' > "$T/conf"
printf 'net_congestion=ok\nnet_qdisc=ok\nnet_congestion_wifi=ok\nnet_congestion_mobile=ok\nnet_qdisc_wifi=ok\nnet_qdisc_mobile=ok\nwifi_country=ok\nnet_mtu_probing=ok\n' > "$T/net_apply_result"
echo bbr > "$T/gcc"; echo fq_codel > "$T/gdq"
for i in rmnet_data0 rmnet_ipa0 wlan0 lo; do mkdir -p "$T/net/$i/queues/rx-0"; echo 0f > "$T/net/$i/queues/rx-0/rps_cpus"; done
# 1. Mobile only, no Wi-Fi route, the driver silent: nothing Wi-Fi is PASS, mobile is read back.
printf 'default via 10.0.0.1 dev rmnet_data2 table 1012 proto static mtu 1500 congctl bbr\n' > "$T/routes"
printf 'qdisc mq 0: root\nqdisc fq_codel 0: parent :1 limit 10240p\n' > "$T/tc_rmnet_data2"
o="$(run)"
printf '%s\n' "$o" | grep -qx '  (i) net_rps=little - live on: wlan0' || fail "rps credits the modem: $o"
printf '%s\n' "$o" | grep -qx '  (i)   mobile links left to the platform: rmnet_data0 rmnet_ipa0' || fail "rps mobile line: $o"
printf '%s\n' "$o" | grep -qx '  \[PASS\]   net_congestion want=bbr live=bbr' || fail "global congestion: $o"
printf '%s\n' "$o" | grep -qx '  \[PASS\]   net_qdisc want=fq_codel live=fq_codel' || fail "global qdisc: $o"
printf '%s\n' "$o" | grep -qx '  (i) net_congestion_wifi = cubic - applied on the last link; no Wi-Fi route now to read back' || fail "wifi congestion without a route: $o"
printf '%s\n' "$o" | grep -qx '  (i) net_qdisc_wifi = fq_codel - applied on the last link; no Wi-Fi route now to read back' || fail "wifi qdisc without a route: $o"
printf '%s\n' "$o" | grep -qx '  \[PASS\]   net_congestion_mobile want=bbr live=bbr' || fail "mobile congestion: $o"
printf '%s\n' "$o" | grep -qx '  \[PASS\]   net_qdisc_mobile want=fq_codel live=fq_codel' || fail "mobile qdisc under mq: $o"
printf '%s\n' "$o" | grep -qx '  (i) wifi_country = CR - applied on the last link; the Wi-Fi driver did not answer to read back' || fail "country unread: $o"
printf '%s\n' "$o" | grep -q 'PASS.*wifi' && fail "a Wi-Fi key PASSed with no Wi-Fi: $o"
printf '%s\n' "$o" | grep -qx '  \[PASS\]   net_mtu_probing want=1 live=1' || fail "a global key without a readback lost its PASS: $o"
# 2. Wi-Fi up: a route without congctl runs the global algorithm; a reset country is a FAIL.
printf 'default via 192.168.1.1 dev wlan0 table 1030 proto static\n' > "$T/routes"
printf 'qdisc fq 0: root refcnt 2\n' > "$T/tc_wlan0"; echo US > "$T/cc_code"
o="$(run)"
printf '%s\n' "$o" | grep -qx '  \[FAIL\]   net_congestion_wifi want=cubic live=bbr' || fail "wifi congestion read back: $o"
printf '%s\n' "$o" | grep -qx '  (i) net_qdisc_wifi = fq_codel - live fq on wlan0: the apply.s fallback (the kernel refused fq_codel)' || fail "fq fallback: $o"
printf '%s\n' "$o" | grep -qx '  \[FAIL\]   wifi_country want=CR live=US' || fail "country read back: $o"
# 3. No cellular RPS: the verdict looks at non-cellular links only.
echo 0 > "$T/net/wlan0/queues/rx-0/rps_cpus"
run | grep -qx '  (i) net_rps=little - requested but NO interface has a non-zero rps_cpus' || fail "rps verdict counted the modem: $(run)"
# 4. No per-route congctl, Wi-Fi active: the global switch serves Wi-Fi; mobile differing is a NOTE, not a FAIL.
printf 'default via 192.168.1.1 dev wlan0 table 1030 proto static\ndefault via 10.0.0.1 dev rmnet_data2 table 1012 proto static\n' > "$T/routes"
echo cubic > "$T/gcc"; o="$(run)"
printf '%s\n' "$o" | grep -qx '  \[PASS\]   net_congestion_wifi want=cubic live=cubic' || fail "active link via global: $o"
printf '%s\n' "$o" | grep -qx '  (i) net_congestion_mobile = bbr - global cubic on rmnet_data2, not the active link (no per-route congctl; the global switch follows the active link)' || fail "inactive link without congctl: $o"
echo "PASS asbdiag net readback: ok verdicts read the live value back (NOTE with no link), cellular RPS masks left to the platform"
)

t_asbdiag_layout_and_reasons_runtime() (
# Runtime (OP15 test58): section 8a printed the notification-fix helper raw (version=,
# findings=, selected=, row|...) under an 11-name header for 12-field rows; section 6 printed
# "id=nomount" bare under the metamodule note; section 0b named the 40 % race-to-idle floor for
# a prime written at the unlock lift's 80 %; section 5a2 said "expected one by now" for a
# session that had nothing the governor banks. The REAL blocks run on fixtures.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL asbdiag layout and reasons: $*" >&2; exit 1; }
D="$ROOT/tools/asb_diag.sh"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
each() { _o=""; for sh in bash dash "busybox sh"; do command -v ${sh%% *} >/dev/null 2>&1 || continue
    _r="$(T="$T" MODDIR="$T/mod" ASB_DIAG_NOTIF_LEDGER="$T/notif_fix" ASB_DIAG_METAMODULE="$T/meta" $sh -c '
      P() { printf "%s\n" "$1"; }; NOTE() { P "  (i) $1"; }
      _rget() { grep -E "^$1=" "$2" 2>/dev/null | tail -1 | sed "s/^[^=]*=//"; }
      cfg() { sed -n "s/^$1=//p" "$T/conf" 2>/dev/null | tail -1; }
      . "$T/$1"' x "$1" 2>&1)"
    [ -z "$_o" ] || [ "$_o" = "$_r" ] || fail "$sh differs: $_r"; _o="$_r"; done; printf '%s\n' "$_o"; }
# --- 8a: notification fix readback.
awk '/^# Notification fix readback\./ { f = 1 } f { print } /^# end notif readback$/ { exit }' "$D" > "$T/nf.sh"
grep -q 'end notif readback' "$T/nf.sh" || fail "extraction (8a)"
mkdir -p "$T/mod/runtime"; echo 'org.example.chat|10100|1' > "$T/notif_fix"
cat > "$T/mod/runtime/asb_notif_fix.sh" <<'NF'
printf '%s\n' version=1 'findings=gms_strict doze_trim' selected=2 'row|org.example.chat|1|user|default|default|allow|default|10|ok|0|yes' 'row|org.example.gone|0|gone|-|-|-|-|-|-|-'
NF
o="$(each nf.sh)"
printf '%s\n' "$o" | grep -v '^  (i) ' | grep . && fail "8a: a line without the note indent: $o"
printf '%s\n' "$o" | grep -E '^  \(i\) (version=|findings=|selected=|row\|)' && fail "8a: raw helper lines: $o"
h="$(printf '%s\n' "$o" | grep '^  (i)     package | ok |')"
[ "$(printf '%s\n' "$h" | awk -F' [|] ' '{ print NF }')" = 11 ] || fail "8a: header columns: $h"
printf '%s\n' "$h" | grep -q '| screen_off_starts | athena_nofrozen$' || fail "8a: last column unnamed: $h"
r="$(printf '%s\n' "$o" | grep '^  (i)     org.example.chat |')"
[ "$(printf '%s\n' "$r" | awk -F' [|] ' '{ print NF }')" = 11 ] && printf '%s\n' "$r" | grep -q '| 0 | yes$' || fail "8a: row: $r"
printf '%s\n' "$o" | grep -q '^  (i)     org.example.gone | 0 | gone | - | - | - | - | - | - | - | -$' || fail "8a: a short row is not padded: $o"
printf '%s\n' "$o" | grep -q '^  (i)   findings: gms_strict doze_trim$' && printf '%s\n' "$o" | grep -q '^  (i)   apps selected: 2$' \
  && printf '%s\n' "$o" | grep -q '^  (i) Notification fix readback (format 1):$' || fail "8a: summary lines: $o"
rm -f "$T/notif_fix"; [ -z "$(each nf.sh)" ] || fail "8a: spoke without a ledger"
# --- 6: metamodule on one line.
awk '/^# OP15 test58: "ls && grep"/ { f = 1 } f { print } f && /^  NOTE "metamodule: none"$/ { g = 1; next } g && /^fi$/ { exit }' "$D" > "$T/mm.sh"
grep -q 'metamodule: none' "$T/mm.sh" && tail -1 "$T/mm.sh" | grep -qx fi || fail "extraction (6)"
mkdir -p "$T/meta"; printf 'id=nomount\nname=NoMount\nversion=v1.2\n' > "$T/meta/module.prop"
o="$(each mm.sh)"
[ "$o" = "  (i) metamodule: nomount v1.2 ($T/meta/module.prop)" ] || fail "6: one line: $o"
rm -rf "$T/meta"; [ "$(each mm.sh)" = "  (i) metamodule: none" ] || fail "6: none: $(each mm.sh)"
# --- 0b: the reason the prime ceiling was lifted.
awk '/^  # Which stage set the prime ceiling\./ { f = 1 } f { print } f && /set by \$\{_cpr\}"$/ { n++ } n == 2 && /^  fi$/ { exit }' "$D" \
  | sed -e "s#/dev/.asb/state#\$T/state#g" -e "s#/sys/devices/system/cpu/cpufreq#\$T/cpufreq#g" > "$T/pc.sh"
tail -1 "$T/pc.sh" | grep -qx '  fi' || fail "extraction (0b)"
mkdir -p "$T/cpufreq/policy7"; echo 4608000 > "$T/cpufreq/policy7/cpuinfo_max_freq"
echo '1036800 1497600 1843200 2342400 3014400 3648000 4608000' > "$T/cpufreq/policy7/scaling_available_frequencies"
echo unlock_lift_pct=80 > "$T/conf"
st() { printf 'cap_prime_reason=profile\ncap_prime_base_khz=1497600\ncap_prime_eff_khz=1497600\nslot_policy_ids=0,2,5,7\nrequested_cpu_max_prime=%s\nunlock_lift=%s\nprime_escape=%s\n' "$1" "$2" "$3" > "$T/state"; }
st 3648000 0 0; o="$(each pc.sh)"
printf '%s\n' "$o" | grep -q 'race-to-idle' && fail "0b: 80 % called the race-to-idle floor: $o"
printf '%s\n' "$o" | grep -q 'prime ceiling: 3648000 kHz written - profile asked 1497600, at the unlock-lift level (79% of hardware max; lift level 80%) - a wake, touch or app open lifted it seconds ago' || fail "0b: lift level: $o"
st 3648000 1 0; each pc.sh | grep -q 'lifted by the unlock lift in force now (79% of hardware max)' || fail "0b: lift now: $(each pc.sh)"
st 4608000 0 1; each pc.sh | grep -q 'lifted by the HEAVY prime escape burst in force now (100% of hardware max)' || fail "0b: escape: $(each pc.sh)"
st 1843200 0 0; each pc.sh | grep -q 'prime ceiling: 1843200 kHz written - profile asked 1497600, lifted to the race-to-idle floor (40% of hardware max); profile 1497600$' || fail "0b: floor: $(each pc.sh)"
st 1497600 0 0; each pc.sh | grep -q 'prime ceiling: 1497600 kHz (profile 1497600) - set by profile$' || fail "0b: unlifted: $(each pc.sh)"
# OP15 prime has no 1843200 step: the writer snaps the 40 % floor up to 1862400.
echo '1036800 1497600 1747200 1862400 2342400 3014400 3648000 4608000' > "$T/cpufreq/policy7/scaling_available_frequencies"
st 1862400 0 0; each pc.sh | grep -q 'prime ceiling: 1862400 kHz written - profile asked 1497600, lifted to the race-to-idle floor (40% of hardware max)' || fail "0b: floor between steps: $(each pc.sh)"
# --- 5a2: a session with nothing the governor banks is not "expected by now".
awk '/^  # The last banked session beside the bucket average\./ { f = 1 } f { print } f && /NOTE "last banked session: max/ { g = 1; next } g && /^  fi$/ { exit }' "$D" \
  | sed -e "s#/dev/.asb/state#\$T/state#g" > "$T/bk.sh"
tail -1 "$T/bk.sh" | grep -qx '  fi' || fail "extraction (5a2)"
printf 'ses_last_temp=0\ngovernor_uptime_s=1792\nses_t_heavy=4\nses_sustained=0\nbat_deep_idle=0\n' > "$T/state"; o="$(each bk.sh)"
printf '%s\n' "$o" | grep -q 'expected one by now' && fail "5a2: light screen-on use read as missing banks: $o"
printf '%s\n' "$o" | grep -q 'last banked session: none yet (governor up 1792s; this session has 4 s HEAVY, 0 sustained entries, 0 s deep idle - .*not a fault)$' || fail "5a2: gate line: $o"
printf 'ses_last_temp=0\ngovernor_uptime_s=1792\nses_t_heavy=120\nses_sustained=0\nbat_deep_idle=0\n' > "$T/state"
each bk.sh | grep -q 'last banked session: none (governor up 1792s - expected one by now)$' || fail "5a2: a session that met the gate was excused: $(each bk.sh)"
printf 'ses_last_temp=0\ngovernor_uptime_s=1792\n' > "$T/state"
each bk.sh | grep -q 'expected one by now' || fail "5a2: an older governor without the counters was excused: $(each bk.sh)"
printf 'ses_last_temp=0\ngovernor_uptime_s=600\nses_t_heavy=0\nses_sustained=0\nbat_deep_idle=0\n' > "$T/state"
each bk.sh | grep -q 'none yet (governor up 600s; first bank needs ~20 min)$' || fail "5a2: early: $(each bk.sh)"
# --- resident memory: toybox ps prints the governor's ARGS as a bare "asb".
{ printf '%s\n' '_gov_pid=4242' 'ps() { printf "%s\n" "PID PPID ARGS" "4242 1 asb" "4300 1 sh /data/adb/modules/AutoSystemBoost/runtime/asb_ltpo_video.sh watch" "4400 1 asb_other_tool"; }'
  awk '/^# What ASB itself costs in memory/ { f = 1 } f { print } f && /no resident ASB process found"$/ { g = 1; next } g && /^fi$/ { exit }' "$D"; } \
  | sed 's#/proc/#$T/proc/#g' > "$T/rm.sh"
# The fake PIDs can be live processes on the CI host: read an empty proc tree, not the real one.
tail -1 "$T/rm.sh" | grep -qx fi || fail "extraction (resident memory)"
o="$(each rm.sh)"
printf '%s\n' "$o" | grep -q 'ASB resident memory: 2 processes, PSS 0.0 MB:.* governor 0.0 MB' && printf '%s\n' "$o" | grep -q 'asb_ltpo_video.sh 0.0 MB' \
  || fail "resident memory: governor missing: $o"
# test65 ENERGY-09: CPU per resident script from /proc/PID/stat (utime+stime+cutime+cstime,
# ticks of 10 ms) over its age (uptime - starttime/100), as ms per hour. A comm with ") " in it
# must not shift the fields.
cp "$T/rm.sh" "$T/rmc.sh"
mkdir -p "$T/proc/4242" "$T/proc/4300"
echo '7200.00 1000.00' > "$T/proc/uptime"
echo '4242 (asb) S 1 4242 4242 0 -1 4194560 10 0 0 0 100 50 0 0 20 0 1 0 360000 1000 50' > "$T/proc/4242/stat"
echo '4300 (sh) x) S 1 4300 4300 0 -1 4194560 10 0 0 0 30 10 5 5 20 0 1 0 0 1000 50' > "$T/proc/4300/stat"
printf 'Pss:  2048 kB\n' > "$T/proc/4242/smaps_rollup"
o="$(each rmc.sh)"
printf '%s\n' "$o" | grep -q 'ASB resident memory: 2 processes, PSS 2.0 MB:.* governor 2.0 MB' || fail "resident memory line changed: $o"
_cl="$(printf '%s\n' "$o" | grep 'ASB CPU per script (ms/h incl. children):')"
printf '%s\n' "$_cl" | grep -q ' governor=1500\( \|$\)' && printf '%s\n' "$_cl" | grep -q ' asb_ltpo_video.sh=250\( \|$\)' \
  || fail "CPU per script: $o"
printf '%s\n' "$_cl" | grep -q 'uptime' && fail "CPU per script: boot note after 2 h: $_cl"
# V66 owner log: a subshell of the same script forked a second ago (10 ticks) must not count
# as 36 s per hour - the script's processes share the oldest one's age.
sed -i 's/"4400 1 asb_other_tool"/"4301 4300 sh \/data\/adb\/modules\/AutoSystemBoost\/runtime\/asb_ltpo_video.sh watch"/' "$T/rmc.sh"
mkdir -p "$T/proc/4301"; echo '4301 (sh) S 4300 4300 4300 0 -1 4194560 10 0 0 0 10 0 0 0 20 0 1 0 719900 1000 50' > "$T/proc/4301/stat"
_cl="$(each rmc.sh | grep 'ASB CPU per script')"
printf '%s\n' "$_cl" | grep -q ' asb_ltpo_video.sh=300\( \|$\)' || fail "CPU per script: a fresh subshell extrapolated: $_cl"
# 13R log, test6: a helper 24 s old read as 2463158 ms/h. Under a minute: the CPU so far and the age.
echo '4300 (sh) S 1 4300 4300 0 -1 4194560 10 0 0 0 1000 600 0 0 20 0 1 0 717600 1000 50' > "$T/proc/4300/stat"
_cl="$(each rmc.sh | grep 'ASB CPU per script')"
printf '%s\n' "$_cl" | grep -q ' asb_ltpo_video.sh=16100ms-in-24s(just-started)' && printf '%s\n' "$_cl" | grep -q ' governor=1500\( \|$\)' || fail "CPU per script: a just started script extrapolated: $_cl"
echo '120.00 10.00' > "$T/proc/uptime"; echo '4242 (asb) S 1 4242 4242 0 -1 4194560 10 0 0 0 100 50 0 0 20 0 1 0 0 1000 50' > "$T/proc/4242/stat"
each rmc.sh | grep -q 'ASB CPU per script.* (uptime 120 s: boot work' || fail "CPU per script: no boot note: $(each rmc.sh)"
# 13R 24.12: the table at 845 s of uptime went into a comparison. A flag a parser can read sits
# on the line under 900 s of uptime and nowhere else; the sum of every resident process is printed
# beside it with the recorder apart, since the asb_cost figure counts the governor alone.
each rmc.sh | grep -q 'ASB CPU per script.*=[0-9]* boot_inflated=1 (uptime 120 s' || fail "CPU per script: no boot_inflated flag: $(each rmc.sh)"
each rmc.sh | grep -q 'ASB CPU, all resident processes.* boot_inflated=1$' || fail "CPU of all processes: no boot_inflated flag: $(each rmc.sh)"
echo '7200.00 1000.00' > "$T/proc/uptime"
echo '4242 (asb) S 1 4242 4242 0 -1 4194560 10 0 0 0 100 50 0 0 20 0 1 0 360000 1000 50' > "$T/proc/4242/stat"
echo '4300 (sh) S 1 4300 4300 0 -1 4194560 10 0 0 0 30 10 5 5 20 0 1 0 0 1000 50' > "$T/proc/4300/stat"
sed -i 's/"4301 4300 sh [^"]*"/"4400 1 sh \/data\/adb\/modules\/AutoSystemBoost\/tools\/logkit\/asb_log_full_day.sh run"/' "$T/rmc.sh"
mkdir -p "$T/proc/4400"; echo '4400 (sh) S 1 4400 4400 0 -1 4194560 10 0 0 0 6000 2000 0 0 20 0 1 0 0 1000 50' > "$T/proc/4400/stat"
o="$(each rmc.sh)"
printf '%s\n' "$o" | grep -q 'boot_inflated' && fail "CPU per script: boot_inflated after 2 h: $o"
printf '%s\n' "$o" | grep -q 'ASB CPU, all resident processes (ms/h incl. children, the recorder apart): all_ms_h=41750 recorder_ms_h=40000 rest_ms_h=1750$' || fail "CPU of all processes: $o"
echo "PASS asbdiag layout and reasons: 8a readback indented with one named column per field, 6 metamodule on one line, 0b names the stage behind a lifted prime (floor, lift now, escape, unlock-lift level), 5a2 tells a session with nothing to bank from a missing bank, the resident list names the governor"
)

t_asbdiag_evolution_plan_runtime() (
# Runtime (Evolution plan E2/E11/E15): the Evolution section gains, after its existing lines,
# what each knob needs on this phone (pairs for 3 %, noise, or not measurable), the median and
# share in favour while a test runs, where the screen-off blocks went (offw) and why they did
# not begin (offg, shares of ticks), the one Evolution mode and the measurement version; an older lab
# without those lines gives one "no data" line. Plus a read-only Power Stats HAL presence line.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL asbdiag evolution plan: $*" >&2; exit 1; }
D="$ROOT/tools/asb_diag.sh"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
awk '/^# Evolution plan numbers/ { f = 1 } f { print } /^# end evolution plan$/ { exit }' "$D" > "$T/ep.sh"
grep -q '^# end evolution plan$' "$T/ep.sh" || fail "extraction"
# The block comes after the existing Evolution check and executor lines, which stay as they were.
awk '/Evolution executor   : unavailable/ { e = NR } /^# Evolution plan numbers/ { p = NR } END { exit !(e && p > e) }' "$D" || fail "not after the existing Evolution lines"
grep -q 'P "  Evolution check      : \$(printf' "$D" && grep -q 'NOTE "evolution executor: experiments run only after an explicit user action' "$D" || fail "existing Evolution lines changed"
each() { _o=""; for sh in bash dash "busybox sh"; do command -v ${sh%% *} >/dev/null 2>&1 || continue
    _r="$(T="$T" ASB_DIAG_PSROOT="$T/root" $sh -c 'P() { printf "%s\n" "$1"; }; NOTE() { P "  (i) $1"; }; _evo="$(cat "$T/evo" 2>/dev/null)"; _slf="$T/lab"; . "$T/ep.sh"' 2>&1)"
    [ -z "$_o" ] || [ "$_o" = "$_r" ] || fail "$sh differs from $_p: $(printf '%s\n' "$_o" > "$T/d1"; printf '%s\n' "$_r" > "$T/d2"; diff "$T/d1" "$T/d2")"; _o="$_r"; _p="$sh"; done; printf '%s\n' "$_o"; }
cat > "$T/evo" <<'E'
policy=ok
generation=m3:9f8e7d
mode=report
autopilot=0
confirm_each=1
kx|radio|trial|42|12|61|-8|60|150|250|0|-1
kx|wake_lift|idle|0|2|0|0|-1|150|0|0|-1
kx|membus_off|await_user|0|20|300|0|-1|150|0|1|120
offw|begun=0|kept=0|short=0|climate=0|no_charge_counter=0|busy=0|traffic=0|out_of_range=0|bg_n=0|bg_adjusted=0
offg|ticks=200|ok=0|charging=150|bus_off=0|records_busy=10|thermal=0|low_battery=0|settling=20|no_voter=0|held=20
kmode|holdouts=1|canary_back=0|recheck_back=2|autopilot=1|confirm_each=0
E
o="$(each)"
printf '%s\n' "$o" | grep -q '^  Evolution plan       : measurement version m3 (environment 9f8e7d) · mode report$' || fail "header: $o"
printf '%s\n' "$o" | grep -q '^    radio       trial        needs ~42 pair(s) for 3 % (noise ±6.1 % from 12 self-pair(s)) · median -0.8 %, 60 % of pairs in favour · stops at 150 pairs$' || fail "radio: $o"
printf '%s\n' "$o" | grep -q '^    wake_lift   idle         pairs needed: not known yet (2 champion-vs-itself pair(s) so far)' || fail "wake_lift: $o"
printf '%s\n' "$o" | grep -q 'wake_lift.*median' && fail "a median was shown for an idle knob: $o"
printf '%s\n' "$o" | grep -q '^    membus_off  await_user   not measurable on this phone (noise ±30.0 % .*more than 150 pairs).* · waiting for your confirmation 120 s$' || fail "membus_off: $o"
printf '%s\n' "$o" | grep -q '^    screen-off blocks: 0 begun, 0 kept$' || fail "offw: $o"
printf '%s\n' "$o" | grep -q '^    screen-off ticks a block could start on: 0 % of 200 · not started because: charging 75 %, records_busy 5 %, settling 10 %, held 10 %$' || fail "offg: $o"
printf '%s\n' "$o" | grep -q '^    why 0 pairs off screen: no screen-off block began (charging 75 %, records_busy 5 %, settling 10 %, held 10 %)$' || fail "why 0 pairs: $o"
printf '%s\n' "$o" | grep -q '^    holdouts 1, canary rolled back 0, recheck rolled back 2$' || fail "kmode: $o"
printf '%s\n' "$o" | grep -q '^  Power Stats HAL      : not found (no VINTF declaration, no iio energy rails) - read-only check$' || fail "no HAL: $o"
# Blocks that began and were all lost name the losses.
sed -i 's/^offw|.*/offw|begun=9|kept=0|short=6|climate=1|no_charge_counter=0|busy=2|traffic=0|out_of_range=0|bg_n=3|bg_adjusted=1/' "$T/evo"
each | grep -q '^    why 0 pairs off screen: every block that began was lost (short 6, climate 1, busy 2)$' || fail "losses: $(each)"
# Screen-off time the Evolution check used is named, not blamed on the gate.
sed -i 's/^offw|.*/offw|begun=0|kept=0|short=0|climate=0|no_charge_counter=0|busy=0|traffic=0|out_of_range=0|bg_n=17|bg_adjusted=0|evo=12/' "$T/evo"
each | grep -q '^    screen-off blocks: 0 begun, 0 kept · background drift from 17 window(s), 0 block(s) adjusted · 12 window(s) went to the Evolution check$' || fail "evo windows: $(each)"
each | grep -q '^    why 0 pairs off screen: the screen-off time went to the Evolution check (12 window(s)); see its progress above$' || fail "evo why: $(each)"
# An older Evolution check: the lab summary itself is read.
grep -E '^(kx|offw|offg|kmode)[|]' "$T/evo" > "$T/lab"; printf 'policy=ok\n' > "$T/evo"
o="$(each)"
printf '%s\n' "$o" | grep -q 'measurement version not reported · mode auto$' && printf '%s\n' "$o" | grep -q '^    radio       trial' || fail "lab fallback: $o"
# Without a mode line the lab's own flags decide: "confirm each" is ask, otherwise auto.
sed -i 's/confirm_each=0/confirm_each=1/' "$T/lab"
each | grep -q 'measurement version not reported · mode ask$' || fail "lab fallback ask: $(each)"
# An older lab: one line, no error.
: > "$T/lab"
o="$(each)"
[ "$(printf '%s\n' "$o" | grep -c 'Evolution plan')" = 1 ] && printf '%s\n' "$o" | grep -q '^  Evolution plan       : no data' || fail "no data: $o"
printf '%s\n' "$o" | grep -qi 'error\|not found:\|syntax' && fail "an older lab printed an error: $o"
# Power Stats HAL: a VINTF declaration and iio rails are seen; nothing is written.
mkdir -p "$T/root/vendor/etc/vintf/manifest" "$T/root/sys/bus/iio/devices/iio:device0" "$T/root/sys/bus/iio/devices/iio:device1"
printf '<manifest><hal format="aidl"><name>android.hardware.power.stats</name></hal></manifest>\n' > "$T/root/vendor/etc/vintf/manifest/power.stats.xml"
echo 't=1 CH0(T=1)[S2M_VDD_CPUCL2], 1000' > "$T/root/sys/bus/iio/devices/iio:device0/energy_value"
echo 't=1 CH0(T=1)[S3M_VDD], 10' > "$T/root/sys/bus/iio/devices/iio:device1/energy_value"
chmod -R a-w "$T/root"
each | grep -q '^  Power Stats HAL      : present (declared in /vendor/etc/vintf/manifest/power.stats.xml, 2 iio energy rail device(s)) - not used by ASB yet (read-only check)$' || fail "HAL present: $(each)"
chmod -R u+w "$T/root"
sed -n '/^# Power Stats HAL/,/^# end evolution plan$/p' "$T/ep.sh" | grep -E '>[^&]|tee |service |lshal|dumpsys|setprop|echo .*> ' | grep -v '2>/dev/null' && fail "the HAL check writes or runs a long command"
echo "PASS asbdiag evolution plan: per knob stage, pairs needed with noise or 'not measurable', median and share in favour during a test, screen-off block losses and why blocks did not begin (shares of ticks), why 0 pairs, the one mode (report/ask/auto, from the lab's flags when the line is missing) and measurement version, lab fallback, one 'no data' line for an older lab; Power Stats HAL presence read only"
)

t_digest_sleep_subsystems_gate_journal() (
# 14.12 (OP15): kernel abort reasons by subsystem (wsub), the night modem gate's last pass (lpmg)
# and recommendations applied from an earlier report (recj, bad lines dropped).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL digest sleep/gate/journal: $*" >&2; exit 1; }
mkdir -p "$T/cap"
printf '%s\n' '  -- kernel wake_reason (what resumed the SoC) --' \
  '  x90   "Abort: Pending Wakeup Sources: IPA_CLIENT_APPS_WAN_LOW_LAT_CONS rmnet_ctl"' \
  '  x10   "Abort: Last active Wakeup Source: alarmtimer"' '  x40   "25 pm8xxx_rtc_alarm"' '' > "$T/cap/_wakelock_report.txt"
printf 'ts=1797200000 action=disabled wakeup_nodes=0 net_ifaces=0\n' > "$T/cap/lpm_gate_result"
printf '1797100000\tnet_lte_light\t0\t1\t2.5\t9.0\t1.2\n1797100001\tbad key\t0\t1\t1\t1\t1\n' > "$T/cap/rec_journal.tsv"
O="$(ASB_REC_JOURNAL=/nonexistent ASB_LPM_GATE_RESULT=/nonexistent sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$T/cap" 2>/dev/null)"
printf '%s\n' "$O" | grep -q "^wsub	ab_total=100	ab_modem=90	ab_alarm=10	" || fail "wsub: $(printf '%s\n' "$O" | grep '^wsub')"
printf '%s\n' "$O" | grep -q "^lpmg	action=disabled	nodes=0	ifaces=0	at=1797200000$" || fail "lpmg"
[ "$(printf '%s\n' "$O" | grep -c '^recj	')" = 1 ] || fail "recj count"
printf '%s\n' "$O" | grep -q "^recj	at=1797100000	key=net_lte_light	from=0	to=1	night=2.5	on=9.0	off=1.2$" || fail "recj row"
grep -q "lr_ks_gate_none" "$ROOT/webroot/index.html" && grep -q '"lr_ks_gate_none"' "$ROOT/webroot/i18n/ru.json" || fail "gate note wiring"
# V67-test7: qcom_rx_wakelock is the Wi-Fi driver's receive lock; the driver's wake counters are read
# between snapshots, the longest gap apart (the night), and a restart of the driver is not a minus.
printf '%s\n' '  -- kernel wake_reason (what resumed the SoC) --' '  x7    "Abort: Pending Wakeup Sources: qcom_rx_wakelock"' '  x3    "Abort: Last active Wakeup Source: qrtr_ws_cmd:7[0:88]"' '' > "$T/cap/_wakelock_report.txt"
awk '/^lk_wifi_wake\(\)/ { f = 1 } f { print } f && /^}/ { exit }' "$ROOT/tools/logkit/_asb_logkit_common.sh" > "$T/ww.sh"
snap() { printf '===== NETWORK [hourly] %s =====\n' "$1"; printf 'Wlan Wake Reasons: totalCmdEventWake %s totalDriverFwLocalWake %s totalRxDataWake 0 rxUnicast %s rxMulticast %s rxBroadcast %s icmp 0 cmdEventWakeCntArray[0] 5\n  Active lock owners: {1000=1, 10137=2}\n' "$2" "$3" "$4" "$5" "$6" > "$T/wd"; sh -c '. "$1"; lk_wifi_wake "$2"' x "$T/ww.sh" "$T/wd"; }
{ snap 2026-12-22T22:00:00Z 1 1 10 10 10; snap 2026-12-22T23:00:00Z 1 2 15 11 10; snap 2026-12-23T05:30:00Z 2 3 25 311 60; snap 2026-12-23T06:00:00Z 0 0 2 1 0; } > "$T/cap/network_trace.txt"
O="$(ASB_REC_JOURNAL=/nonexistent ASB_LPM_GATE_RESULT=/nonexistent sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$T/cap" 2>/dev/null)"
printf '%s\n' "$O" | grep -q "^wsub	ab_total=10	ab_modem=3	ab_alarm=0	ab_wifi=7	" || fail "wsub, Wi-Fi receive lock: $(printf '%s\n' "$O" | grep '^wsub')"
printf '%s\n' "$O" | grep -qx "wwake	uni=17	mc=302	bc=50	fw=2	cmd=1	gap_min=390	gap_uni=10	gap_mc=300	gap_bc=50	gap_fw=1	act=1000,10137" || fail "wwake: $(printf '%s\n' "$O" | grep '^wwake')"
echo "PASS digest: wsub subsystems, lpmg gate pass, recj journal with bad line dropped"
)

t_digest_recorder_cost_screen_off_window() (
# The recorder's screen-off wakelock time is shown as "per hour with the screen off". It was
# divided by the whole capture, so a day spent mostly with the screen on shrank it to nothing.
# The rate is taken over the recorded screen-off minutes, which the row now names (off_min);
# a capture with no screen-off time gets no figure.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL digest recorder cost: $*" >&2; exit 1; }
C="$T/cap"; mkdir -p "$C" "$T/st"
dg() { ASB_LK_DIGEST_NO_HISTORY=1 ASB_LK_STATE_DIR="$T/st" ASB_CFG_FILE="$T/none" ASB_TOMBSTONE_DIR="$T/tomb" ASB_REC_JOURNAL=/nonexistent ASB_LPM_GATE_RESULT=/nonexistent "$1" "$ROOT/tools/logkit/asb_fullday_digest.sh" "$C" 2>/dev/null; }
echo ' capture: 0h target (until stopped), 300 min elapsed' > "$C/_full_day_report.txt"
printf 'ticks=300\nheld_cs=180000\nscreen_off_held_cs=600\nscreen_off_ticks=4\ndeferred=2\n' > "$C/recorder_overhead.env"
# trace <rows with the screen on> <rows with it off>, one row every 5 minutes
trace() { awk -v on="$1" -v off="$2" 'BEGIN { for (i = 0; i <= on + off; i++) printf "%d|d|IDLE|smart|%d|80|-40|4100000|0|35\n", 1000000 + i * 300, (i < on ? 1 : 0) }' > "$C/battery_trace.txt"; }
for shl in sh mksh; do
  command -v "$shl" >/dev/null 2>&1 || continue
  trace 56 4
  o="$(dg "$shl")"
  printf '%s\n' "$o" | grep -qx 'cover	on_min=280	off_min=20	on_pct=93' || fail "$shl: fixture cover: $(printf '%s\n' "$o" | grep '^cover')"
  # 6 s held over 20 screen-off minutes is 18 s per screen-off hour (1.2 s over the whole capture).
  printf '%s\n' "$o" | grep -qx 'reccost	held_msh=360000	off_held_msh=18000	off_min=20	ticks_h=60.0	deferred=2' || fail "$shl: screen-off rate: $(printf '%s\n' "$o" | grep '^reccost')"
  trace 60 0
  o="$(dg "$shl")"
  printf '%s\n' "$o" | grep -qx 'reccost	held_msh=360000	off_held_msh=-	off_min=0	ticks_h=60.0	deferred=2' || fail "$shl: no screen-off time: $(printf '%s\n' "$o" | grep '^reccost')"
  # Too short a trace for a cover row: the capture rate stays, the screen-off one has no window.
  trace 1 0
  o="$(dg "$shl")"
  printf '%s\n' "$o" | grep -qx 'reccost	held_msh=360000	off_held_msh=-	off_min=-	ticks_h=60.0	deferred=2' || fail "$shl: no cover row: $(printf '%s\n' "$o" | grep '^reccost')"
done
echo "PASS digest recorder cost: the screen-off rate is per recorded screen-off hour and names its window; no screen-off time gives no figure"
)

t_digest_kernel_wake_sources_long_stretches() (
# The recorder brackets every screen-off stretch with a read of the kernel wake sources
# (wake_kernel_delta.tsv), and nothing read the table: a source held active stops Android from
# even trying to suspend, so it never shows among the abort reasons. The digest names the
# longest ones over the stretches of half an hour or more on battery. A short stretch (mostly
# the wake that ends it), a stretch on the charger, one whose sources could not be read, the
# recorder's own source and the userspace wakelock sources are left out.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL digest kernel wake sources: $*" >&2; exit 1; }
C="$T/cap"; mkdir -p "$C" "$T/st"
dg() { ASB_LK_DIGEST_NO_HISTORY=1 ASB_LK_STATE_DIR="$T/st" ASB_CFG_FILE="$T/none" ASB_TOMBSTONE_DIR="$T/tomb" ASB_REC_JOURNAL=/nonexistent ASB_LPM_GATE_RESULT=/nonexistent "$1" "$ROOT/tools/logkit/asb_fullday_digest.sh" "$C" 2>/dev/null | grep '^wkh	'; }
echo ' capture: 0h target (until stopped), 300 min elapsed' > "$C/_full_day_report.txt"
s() { printf 'S\t%s\t%s\t%s\t10\t20\tscreen_on\t%s\t%s\n' "$1" "$(($1 + $2))" "$2" "$3" "$4"; }
w() { printf 'W\t%s\t%s\t4\t5\t6\t%s\t0\n' "$1" "$2" "$3"; }
{ echo '# kernel wake sources per screen-off stretch'
  s 1000 3600 battery 5
  w 1000 src_a 1800000; w 1000 IPA_CLIENT_X 360000; w 1000 PowerManagerService.WakeLocks 900000
  w 1000 SuspendControl.x 600000; w 1000 asb_logkit_1 90000; w 1000 src_brief 30000
  printf 'R\t1500\tsome resume reason\n'
  s 5000 90 battery 2
  w 5000 src_a 80000
  s 6000 7200 charger 3
  w 6000 src_b 7000000
  s 20000 3600 mixed 1
  w 20000 src_c 3000000
  printf 'S\t30000\t33600\t3600\t-\t-\tscreen_on\tbattery\t-\n'
} > "$C/wake_kernel_delta.tsv"
want="$(printf 'wkh\tsrc=src_a\theld_s=1800\tpct_off=50\tstretches=1\tcls=other\nwkh\tsrc=IPA_CLIENT_X\theld_s=360\tpct_off=10\tstretches=1\tcls=modem')"
for shl in sh mksh; do
  command -v "$shl" >/dev/null 2>&1 || continue
  o="$(dg "$shl")"
  [ "$o" = "$want" ] || fail "$shl: $o"
done
# A second long stretch: the time adds up over both, each source counts its stretches, the
# rows stay four at most and a source active for longer than the stretches reads 100%.
{ s 40000 3600 battery 6
  w 40000 src_a 900000; w 40000 bt_host_wake 720000; w 40000 wlan_x 400000; w 40000 alarmtimer 300000; w 40000 src_e 200000
} >> "$C/wake_kernel_delta.tsv"
o="$(dg sh)"
want="$(printf 'wkh\tsrc=src_a\theld_s=2700\tpct_off=37\tstretches=2\tcls=other\nwkh\tsrc=bt_host_wake\theld_s=720\tpct_off=10\tstretches=1\tcls=bt\nwkh\tsrc=wlan_x\theld_s=400\tpct_off=5\tstretches=1\tcls=wifi\nwkh\tsrc=IPA_CLIENT_X\theld_s=360\tpct_off=5\tstretches=1\tcls=modem')"
[ "$o" = "$want" ] || fail "two stretches: $o"
{ echo '# h'; s 1000 1800 battery 1; w 1000 src_a 2700000; } > "$C/wake_kernel_delta.tsv"
[ "$(dg sh)" = "$(printf 'wkh\tsrc=src_a\theld_s=2700\tpct_off=100\tstretches=1\tcls=other')" ] || fail "share over 100%: $(dg sh)"
# No long stretch on battery, or no table at all: no row.
{ echo '# h'; s 5000 1799 battery 2; w 5000 src_a 1700000; } > "$C/wake_kernel_delta.tsv"
[ -z "$(dg sh)" ] || fail "a stretch under half an hour is named: $(dg sh)"
rm -f "$C/wake_kernel_delta.tsv"
[ -z "$(dg sh)" ] || fail "rows without the table: $(dg sh)"
echo "PASS digest kernel wake sources: the longest holders over the screen-off stretches of 30+ min on battery, with their share, stretches and subsystem; short, charger and unread stretches and the recorder's own source are left out"
)

t_probe_boot_rechecks_transient_audio() (
# 14.12 (group log L-ab6602): ring_eq probed before the DSP library was mounted stayed
# "absent|no_dsp_library" while the library was installed. Boot re-checks only those reasons.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL probe boot recheck: $*" >&2; exit 1; }
printf 'asb_role_v1=ring_speaker_eq\n' > "$T/lib.so"; printf 'persist.asb.dsp.ring_eq\n' > "$T/att"
printf '%s\n' 'ring_eq|dsp_ring=eq|audio|cmd:asb_audio_apply.sh probe-ring-eq|r|t' 'other|x=1|audio|cmd:asb_audio_apply.sh probe-ring-eq|r|t' > "$T/pp"
SUM="$( { cat "$T/pp"; grep -E '^version(Code)?=' "$ROOT/module.prop"; } | cksum | awk '{print $1}')"
printf '#fp=fpx|passport=%s|time=1\nring_eq|absent|no_dsp_library|1\nother|absent|key_absent|1\n' "$SUM" > "$T/st"
MODDIR="$ROOT" ASB_PROBE_FP=fpx ASB_PROBE_PASSPORT="$T/pp" ASB_PROBE_STATE="$T/st" ASB_DSP_LIB="$T/lib.so" ASB_DSP_ATTACH_BIN="$T/att" \
  sh "$ROOT/runtime/asb_probe.sh" boot
grep -q '^ring_eq|ok|ring_role|' "$T/st" || fail "ring_eq not re-checked: $(cat "$T/st")"
grep -qx 'other|absent|key_absent|1' "$T/st" || fail "a settled verdict was re-run"
echo "PASS probe boot: transient audio absences re-checked, settled verdicts kept"
)

t_identify_giulia_model_code_and_camera() (
# 14.12 (group): a 13R (CPH2645) showed market name "OnePlus Ace 5"; the model code wins, and
# the OP12-platform camera mirror stays off on giulia.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL identify giulia: $*" >&2; exit 1; }
awk '/^asb_identify_device\(\) \{/,/^}/' "$ROOT/common/install.sh" > "$T/f.sh"
[ -s "$T/f.sh" ] || fail "function not found"
run() {
  MODPATH="$ROOT" M="$1" CAM="$2" LIVE="${3:-}" sh -c '
    asb_prop_first() { [ "$1" = ro.vendor.oplus.market.enname ] && echo "OnePlus Ace 5"; [ "$1" = ro.product.model ] && [ -n "${LIVE:-}" ] && echo "$LIVE"; true; }
    asb_detail() { :; }; ui_print() { echo "UI $*"; }
    ASB_MODEL_RAW="$M"; ASB_CAMERA="$CAM"; ASB_MANUFACTURER_RAW=OnePlus
    . "$0"; asb_identify_device; echo "name=$ASB_DEVICE_NAME cam=$ASB_CAMERA"' "$T/f.sh"
}
o="$(run CPH2645 true)"
printf '%s\n' "$o" | grep -qx 'name=OnePlus 13R cam=false' || fail "13R: $o"
printf '%s\n' "$o" | grep -q '^UI .*13R / Ace 5' || fail "no installer line: $o"
o="$(run ossi true CPH2691)"
printf '%s\n' "$o" | grep -qx 'name=OnePlus 13R cam=false' || fail "build.prop model=ossi, live CPH2691: $o"
o="$(run CPH2581 true)"
printf '%s\n' "$o" | grep -q 'cam=true' || fail "camera off outside giulia: $o"
for f in "$ROOT"/common/*text.sh; do grep -q '^ASB_D_CAM_GIULIA=' "$f" || fail "no ASB_D_CAM_GIULIA in $f"; done
echo "PASS identify: model code wins over the market name, giulia keeps camera files stock"
)

t_thermal_skip_single_owner() (
# test65 NATIVE-3: the plan cadence (g_sensor_skip) also skipped thermal reads within 12 C of
# the trip, where the distance rule reads every tick. It now applies only when that rule
# cannot judge (no reading yet, or no trip).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail=0; f() { echo "FAIL thermal skip: $*" >&2; fail=1; }
B="$(grep -n 'g_sensor_skip++;' "$G" | cut -d: -f1)"
[ "$(grep -c 'g_sensor_skip++;' "$G")" = 1 ] || f "expected one plan-cadence counter"
sed -n "$((B - 1))p" "$G" | grep -q 'if (fsm.plan.thermal_div > 1 && (g_last_cpu_max_c <= 0 || _trip <= 0)) {' \
  || f "plan cadence still applies when the distance rule can judge"
grep -q 'if (trip > 0 && g_last_cpu_max_c <= trip - 12) {' "$G" || f "distance rule lost"
CC_BIN="$(command -v cc || command -v gcc || command -v clang || true)"
if [ -n "$CC_BIN" ]; then
  T="$(mktemp -d)"
  "$CC_BIN" -std=gnu11 -O0 -w -I"$ROOT/src" -c "$G" -o "$T/g.o" 2>"$T/err" || f "governor does not compile: $(head -5 "$T/err")"
  rm -rf "$T"
else
  echo "SKIP thermal skip: no C compiler"
fi
[ "$fail" = 0 ] && echo "PASS thermal skip: the distance rule alone sets the cadence near the trip"
exit "$fail"
)

t_storm_shield_calm_wall_time() (
# test65 NATIVE-4: the storm shield's calm exit counted 60 ticks for "10 minutes", but the
# shield's own longer ticks stretched that far past 10 min. Now 10 min of wall time.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail=0; f() { echo "FAIL storm shield calm: $*" >&2; fail=1; }
grep -q '^static time_t g_shield_calm_since = 0;' "$G" || f "no calm start time"
grep -q 'g_shield_calm_ticks >= 60' "$G" && f "tick-count exit still present"
grep -q 'if (time(NULL) - g_shield_calm_since >= 600 && g_shield_calm_ticks >= 3) {' "$G" || f "no wall-time exit"
grep -q 'if (!g_shield_calm_since) g_shield_calm_since = time(NULL);' "$G" || f "calm start not stamped"
sed -n '/^static void storm_shield_reset(void) {/,/^}/p' "$G" | grep -q 'g_shield_calm_since = 0;' || f "reset keeps the calm start"
[ "$(grep -c 'g_shield_calm_since = 0;' "$G")" -ge 2 ] || f "a new wake does not restart the calm window"
[ "$fail" = 0 ] && echo "PASS storm shield calm: exit after 10 min of wall-clock calm"
exit "$fail"
)

t_wakelock_action_skips_charging() (
# test65 ENERGY-08: a wakelock held on the charger costs no battery, yet the screen-off
# tracker counted charger time and the watcher could restrict an app for it.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock charging: $*" >&2; fail=1; }
G="$ROOT/src/asb_governor.c"
[ "$(grep -c 'asb_awake_track(metrics.misc.screen_on || metrics.bat.charging);' "$G")" = 2 ] || f "an awake-tracker call site still counts charger time"
grep -q 'asb_awake_track(metrics.misc.screen_on);' "$G" && f "screen-only awake tracking left"
sed -n '/^_wl_may_act() {/,/^}/p' "$ROOT/runtime/asb_wakelock_watch.sh" > "$T/f.sh"
mkdir -p "$T/bin"; printf '#!/bin/sh\necho "mScreenOn=false"\n' > "$T/bin/dumpsys"; chmod +x "$T/bin/dumpsys"
run() { PATH="$T/bin:$PATH" RSTATE="$T/state" sh -c '_cfg() { echo 1; }; . "$1"; _wl_may_act; echo "rc=$?"' x "$T/f.sh"; }
printf 'charging=1\nawake_pct_screenoff=80\nawake_window_min=60\n' > "$T/state"
[ "$(run)" = rc=1 ] || f "acted on the charger"
printf 'charging=0\nawake_pct_screenoff=80\nawake_window_min=60\n' > "$T/state"
[ "$(run)" = rc=0 ] || f "no longer acts on battery: $(run)"
[ "$fail" = 0 ] && echo "PASS wakelock charging: charger time neither counts as awake drain nor triggers an action"
exit "$fail"
)

t_night_charge_ignores_current_limit_node() (
# test65 SUBSYS-1: the "limit" interface wrote the target percent into charge_control_limit,
# which is a current-throttle level (its max is in driver units, e.g. 3000000): charging got
# throttled instead of stopped at 80 %. Only charge_control_end_threshold (percent) is used now.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
H="$ROOT/runtime/asb_night_charge.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL night charge node: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/psy" "$T/state"
printf 'night_charge_enable=1\n' > "$T/mod/config/governor.conf"
printf 'boot-a\n' > "$T/boot"; printf '75\n' > "$T/psy/capacity"; printf 'Charging\n' > "$T/psy/status"
printf '3000000\n' > "$T/psy/charge_control_limit_max"; printf '0\n' > "$T/psy/charge_control_limit"
run() { MODDIR="$T/mod" ASB_NC_PSY="$T/psy" ASB_NC_STATE="$T/state" ASB_NC_OPLUS="$T/oplus" \
  ASB_NC_BOOTID="$T/boot" ASB_NC_NOW_MIN=1320 sh "$H" "$@"; }
out="$(run apply)"
[ "$(cat "$T/psy/charge_control_limit")" = 0 ] || fail "current-limit node written: $(cat "$T/psy/charge_control_limit")"
printf '%s\n' "$out" | grep -q '^interface=limit$' && fail "current-limit node taken as the limit interface: $out"
out="$(run probe 2>&1 || true)"
printf '%s\n' "$out" | grep -q 'absent|no_standard_charge_node' || fail "probe found a node: $out"
printf '250\n' > "$T/psy/charge_control_end_threshold"
run probe >/dev/null 2>&1 && fail "out-of-range threshold accepted"
printf '100\n' > "$T/psy/charge_control_end_threshold"
out="$(run apply)"
[ "$(cat "$T/psy/charge_control_end_threshold")" = 80 ] || fail "percent threshold not held at 80: $out"
grep -q 'charge_control_limit' "$ROOT/tools/asb_diag.sh" && fail "asbdiag still lists the current-limit node"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
# Hot install over a holding test64: its ledger names the current-limit node; that goes back.
rm -f "$T/psy/charge_control_end_threshold"; printf '80\n' > "$T/psy/charge_control_limit"
printf 'version=1\nkind=limit\noriginal=0\napplied=80\nowned=1\nboot=boot-a\n' > "$T/state/night_charge.ledger"
run restore >/dev/null 2>&1 || true
[ "$(cat "$T/psy/charge_control_limit")" = 0 ] || fail "older build's current-limit hold not given back: $(cat "$T/psy/charge_control_limit")"
[ -e "$T/state/night_charge.ledger" ] && fail "older build's ledger kept after its restore"
printf '50\n' > "$T/psy/charge_control_limit"
printf 'version=1\nkind=limit\noriginal=0\napplied=80\nowned=1\nboot=boot-a\n' > "$T/state/night_charge.ledger"
run restore >/dev/null 2>&1 || true
[ "$(cat "$T/psy/charge_control_limit")" = 50 ] || fail "a value set outside ASB was overwritten"
echo "PASS night charge node: only the percent end threshold is used as the limit interface; an older build's current-limit hold is given back"
)

t_diag_night_charge_effective_source() (
# test65 SUBSYS-10: Smart can enable night charge while night_charge_enable=0, and asbdiag
# printed only the config key ("enabled=0") next to a live hold. It now prints the script's
# effective enabled/source and the config value beside them.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
D="$ROOT/tools/asb_diag.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL diag night charge source: $*" >&2; exit 1; }
{ printf '%s\n' 'cfg() { case "$1" in night_charge_enable) echo 0 ;; charge_limit_mode) echo night ;; charge_limit_pct) echo 80 ;; esac; }' \
    'NOTE() { printf "%s\n" "$*"; }' \
    '_ncs="$(printf "version=1\nenabled=1\nstate=holding\ninterface=limit\nwindow=22:00-06:00\nsource=smart\n")"' \
    '_s3h() { printf "version=1 enabled=1 state=holding interface=limit source=smart full_once=0 "; }'
  grep -m1 '^  NOTE "night charge: enabled=' "$D"
  grep -m1 '^_s3nc="$(_s3h asb_night_charge.sh status)"$' "$D"
  grep -m1 '^NOTE "charge limit (B1): ' "$D"; } > "$T/s.sh"
out="$(sh "$T/s.sh")"
printf '%s\n' "$out" | grep -q '^night charge: enabled=1 source=smart (config night_charge_enable=0) state=holding interface=limit' \
  || fail "section 1 line: $out"
printf '%s\n' "$out" | grep -q '^charge limit (B1): enabled=1 source=smart (config night_charge_enable=0) mode=night target=80%' \
  || fail "B1 line: $out"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS diag night charge source: effective enabled/source shown beside the config key"
)

t_idle_timer_disarmed_screen_on() (
# test65 NATIVE-1: the idle timer kept its 10 s+ period with the screen on, a second wakeup
# source beside the active timer that already drives every screen-on pass. It is disarmed
# (want 0) while the screen is on; the metrics pass of every screen-off transition re-arms it.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail=0; f() { echo "FAIL idle timer screen on: $*" >&2; fail=1; }
B="$(awk '/static int g_idle_interval = TIMER_IDLE_S;/ { f = 1 } f { print; n++ } f && n > 30 { exit }' "$G")"
[ -n "$B" ] || f "idle block not found"
printf '%s\n' "$B" | grep -q 'int want = metrics.misc.screen_on ? 0$' || f "screen-on want is not 0"
printf '%s\n' "$B" | grep -q 'if (want) arm_timerfd(tfd_idle, want);' || f "idle timer armed with want 0"
printf '%s\n' "$B" | grep -q 'else disarm_timerfd(tfd_idle);' || f "idle timer not disarmed"
printf '%s\n' "$B" | grep -q 'g_quiet_night_active ? g_asb_cfg.quiet_tick_s' || f "quiet-night tick lost"
printf '%s\n' "$B" | grep -q 'log_level >= ((old == 0 || want == 0) ? 3 : 1)' || f "on/off flips not at debug level"
grep -q '^static void disarm_timerfd(int fd) {' "$G" || f "disarm_timerfd missing"
# The screen-off transitions that must reach this block all ask for a metrics pass.
grep -q 'if (metrics.misc.screen_on) need_metrics = 1;' "$G" || f "display-off event no longer runs a metrics pass"
awk '/confirmed \? "ON" : "OFF", drained\);/ { f = 1 } f && /need_metrics = 1;/ { ok = 1; exit } END { exit !ok }' "$G" || f "uevent screen-off no longer runs a metrics pass"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
if [ -n "$CC" ]; then "$CC" -std=gnu11 -fsyntax-only -I"$ROOT/src" "$G" || f "governor does not compile"; fi
[ "$fail" = 0 ] && echo "PASS idle timer screen on: the idle timer is disarmed while the screen is on and re-armed by the screen-off pass"
exit "$fail"
)

_asb_tests() { declare -F | awk '$3 ~ /^t_/ { print substr($3, 3) }'; }
case "${1:-}" in
  --list) _asb_tests ;;
  --source) "_c_${2:?fixture name}" ;;
  *)
    _asb_failed=0
    for _asb_t in ${*:-$(_asb_tests)}; do
      if [ "${ASB_UI_REQUIRE_BROWSER:-0}" = 1 ]; then
        # webui-perf Q2: CI installs Node + Playwright + Chromium and sets this, so a browser or
        # node block that skips itself is a failure there, never a silent pass.
        _asb_o="$(mktemp)"
        "t_$_asb_t" > "$_asb_o" 2>&1
        _asb_rc=$?
        cat "$_asb_o"
        if grep -Eq '^SKIP .*(no node|node (missing|unavailable)|playwright)' "$_asb_o"; then
          printf 'FAILED: %s skipped its node/browser part although ASB_UI_REQUIRE_BROWSER=1\n' "$_asb_t" >&2
          _asb_rc=1
        fi
        rm -f "$_asb_o"
      else
        "t_$_asb_t"
        _asb_rc=$?
      fi
      [ "$_asb_rc" -eq 0 ] || { printf 'FAILED: %s\n' "$_asb_t" >&2; _asb_failed=$((_asb_failed + 1)); }
    done
    [ "$_asb_failed" -eq 0 ]
    ;;
esac
