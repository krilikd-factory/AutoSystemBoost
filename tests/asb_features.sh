#!/usr/bin/env bash
# ASB host tests: Audio and DSP, network (LTE, Wi-Fi, GNSS), doze, wakelocks, display and battery.
#
# Each test is a function t_<name> whose body runs in its own subshell, exactly as the
# standalone script it used to be; the C fixtures it builds are the functions _c_<name>.
#   bash tests/asb_features.sh                 run every test in this file
#   bash tests/asb_features.sh NAME [NAME...]  run the named tests
#   bash tests/asb_features.sh --list          list the tests
#   bash tests/asb_features.sh --source NAME   print an embedded C fixture
# tools/asb_full_regression.sh runs every test of every tests/asb_*.sh in parallel.

_c_camera_pcm_native() {
  cat <<'ASB_C_EOF'
/* fix141 native fixture: the camera guard with the screen off, and the PCM playback probe.
 *
 * Includes the production asb_metrics.h (as the thermal fixture does) and drives the real
 * metrics_camera_active() and metrics_pcm_playing(). The "camera provider" is this process:
 * its own CPU time is what the guard samples, so a busy loop makes it look like a streaming
 * pipeline. The PCM tree is a synthetic /proc/asound below /tmp. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define ASOUND_BASE "/tmp/asb_fx141_asound"
#include "asb_metrics.h"

asb_runtime_config_t g_asb_cfg;

static int g_failures;
static void check_i(const char *name, int got, int want) {
    if (got != want) { printf("  FAIL %-52s got=%d want=%d\n", name, got, want); g_failures++; }
    else printf("  ok   %-52s %d\n", name, got);
}

static void burn(double secs) {
    struct timespec a, b;
    clock_gettime(CLOCK_MONOTONIC, &a);
    volatile unsigned long x = 0;
    for (;;) {
        for (int i = 0; i < 200000; i++) x += (unsigned long)i;
        clock_gettime(CLOCK_MONOTONIC, &b);
        if ((b.tv_sec - a.tv_sec) + (b.tv_nsec - a.tv_nsec) * 1e-9 >= secs) break;
    }
}

static int cam_tick(int screen_on) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    g_cam_scr_prev = screen_on;
    return metrics_camera_active(&now);
}

static void put(const char *path, const char *text) {
    FILE *f = fopen(path, "w");
    if (!f) { printf("  FAIL cannot write %s: %s\n", path, strerror(errno)); g_failures++; return; }
    fputs(text, f);
    fclose(f);
}

int main(void) {
    /* --- camera guard --- */
    g_asb_cfg.camera_hold_enable = 1;
    g_asb_cfg.camera_busy_pct = 15;
    g_asb_cfg.camera_hold_grace_s = 20;
    g_cam_pid = getpid();
    g_cam_npid = 0;
    g_cam_scan_ts = time(NULL);
    g_cam_scr_on_since = time(NULL) - 60;   /* well past the unlock window */

    burn(0.1);                   /* a provider with no CPU time at all reads as gone */
    cam_tick(1);                 /* first sample: no previous jiffies yet */
    burn(0.6);
    check_i("screen on, provider busy -> guard on", cam_tick(1), 1);
    check_i("grace armed while the screen is on", g_cam_hold_until > time(NULL), 1);
    burn(0.6);
    check_i("screen off -> guard off at once", cam_tick(0), 0);
    check_i("screen off -> grace tail dropped", (int)g_cam_hold_until, 0);
    burn(0.6);
    check_i("screen still off, provider still busy -> no guard", cam_tick(0), 0);
    check_i("screen off -> provider not sampled", g_cam_jif_prev == 0ULL, 1);
    cam_tick(1);                 /* screen back on: re-baseline */
    burn(0.6);
    check_i("screen on again -> guard works as before", cam_tick(1), 1);

    /* --- PCM playback probe --- */
    if (system("rm -rf " ASOUND_BASE) != 0) { printf("  FAIL cannot clear the fixture\n"); g_failures++; }
    mkdir(ASOUND_BASE, 0755);
    mkdir(ASOUND_BASE "/card0", 0755);
    mkdir(ASOUND_BASE "/card0/pcm0p", 0755);
    mkdir(ASOUND_BASE "/card0/pcm0p/sub0", 0755);
    mkdir(ASOUND_BASE "/card0/pcm1c", 0755);
    mkdir(ASOUND_BASE "/card0/pcm1c/sub0", 0755);
    mkdir(ASOUND_BASE "/card0/pcm12p", 0755);
    mkdir(ASOUND_BASE "/card0/pcm12p/sub0", 0755);
    put(ASOUND_BASE "/card0/pcm0p/sub0/status", "closed\n");
    put(ASOUND_BASE "/card0/pcm12p/sub0/status", "closed\n");
    /* A running CAPTURE stream (a call's microphone, a hotword) is not playback. */
    put(ASOUND_BASE "/card0/pcm1c/sub0/status", "state: RUNNING\nowner_pid   : 1\n");
    g_pcm_npaths = -1;
    check_i("nothing playing (capture running) -> 0", metrics_pcm_playing(), 0);
    check_i("two playback substreams listed", g_pcm_npaths, 2);
    put(ASOUND_BASE "/card0/pcm12p/sub0/status", "state: RUNNING\nowner_pid   : 1234\n");
    check_i("a playback substream running -> 1", metrics_pcm_playing(), 1);
    if (system("rm -rf " ASOUND_BASE) != 0) { printf("  FAIL cannot remove the fixture\n"); g_failures++; }
    g_pcm_npaths = -1;
    check_i("no /proc/asound -> -1 (unknown, every window counts)", metrics_pcm_playing(), -1);

    if (g_failures) { printf("FAIL camera/pcm native: %d check(s)\n", g_failures); return 1; }
    printf("PASS camera/pcm native: no camera guard with the screen off; PCM playback probe\n");
    return 0;
}
ASB_C_EOF
}

t_active_efficiency_contract() (
# Contract: active-use efficiency must be capability-gated, monotonic and reversible.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
GEN="$ROOT/runtime/asb_active_efficiency_envelope.sh"
SRC="$ROOT/src/asb_governor.c"
SERVICE="$ROOT/service.sh"
DIAG="$ROOT/tools/asb_diag.sh"
BIN_DIAG="$ROOT/system/bin/asbdiag"
EFFECTIVE="$ROOT/tools/asb_effective_policy.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL active-efficiency: $*" >&2; exit 1; }
get() { grep -E "^$1=" "$2" 2>/dev/null | tail -1 | sed 's/^[^=]*=//'; }
mkcaps() {
  cat > "$TMP/device_caps.env" <<EOF
soc_platform=$1
cpu_policy_count=$2
gpu_backend=$3
thermal_zone_count=$4
EOF
}
run_case() {
  _soc="$1" _pol="$2" _gpu="$3" _zones="$4"
  mkcaps "$_soc" "$_pol" "$_gpu" "$_zones"
  ASB_CONFIG_STATE="$TMP" sh "$GEN" >/dev/null 2>&1 || fail "generator execution ($_soc)"
}
assert_monotonic() {
  _light="$(get budget_light_bonus_pct "$TMP/active_efficiency.env")"
  _moderate="$(get budget_moderate_bonus_pct "$TMP/active_efficiency.env")"
  _severe="$(get budget_severe_bonus_pct "$TMP/active_efficiency.env")"
  [ "$_moderate" -ge "$_light" ] 2>/dev/null || fail "nonmonotonic light/moderate envelope"
  [ "$_severe" -ge "$_moderate" ] 2>/dev/null || fail "nonmonotonic moderate/severe envelope"
}

[ -x "$GEN" ] || fail "generator is not executable"
sh -n "$GEN" || fail "generator syntax"

run_case sm8750 2 devfreq 24
[ "$(get status "$TMP/active_efficiency.env")" = "active" ] || fail "SM8750 should be active"
[ "$(get tier "$TMP/active_efficiency.env")" = "sm8750" ] || fail "SM8750 tier"
[ "$(get budget_light_bonus_pct "$TMP/active_efficiency.env")" = "1" ] || fail "SM8750 light bonus"
[ "$(get budget_moderate_bonus_pct "$TMP/active_efficiency.env")" = "2" ] || fail "SM8750 moderate bonus"
[ "$(get budget_severe_bonus_pct "$TMP/active_efficiency.env")" = "2" ] || fail "SM8750 severe bonus"
assert_monotonic

run_case sm8850 2 pwrlevel 98
[ "$(get status "$TMP/active_efficiency.env")" = "active" ] || fail "SM8850 should be active"
[ "$(get tier "$TMP/active_efficiency.env")" = "sm8850" ] || fail "SM8850 tier"
[ "$(get budget_moderate_bonus_pct "$TMP/active_efficiency.env")" = "2" ] || fail "SM8850 moderate bonus"
[ "$(get budget_severe_bonus_pct "$TMP/active_efficiency.env")" = "2" ] || fail "SM8850 severe bonus"
assert_monotonic

run_case sm8650 3 pwrlevel 22
[ "$(get status "$TMP/active_efficiency.env")" = "active" ] || fail "SM8650 should be active"
[ "$(get tier "$TMP/active_efficiency.env")" = "sm8650" ] || fail "SM8650 tier"
[ "$(get budget_moderate_bonus_pct "$TMP/active_efficiency.env")" = "3" ] || fail "SM8650 moderate bonus"
[ "$(get bg_uclamp_moderate_delta "$TMP/active_efficiency.env")" = "64" ] || fail "SM8650 bg moderate delta"
[ "$(get bg_uclamp_severe_delta "$TMP/active_efficiency.env")" = "128" ] || fail "SM8650 bg severe delta"
[ "$(get budget_severe_bonus_pct "$TMP/active_efficiency.env")" = "3" ] || fail "SM8650 severe bonus"
assert_monotonic

run_case sm8550 3 devfreq 20
[ "$(get status "$TMP/active_efficiency.env")" = "active" ] || fail "SM8550 should be active"
[ "$(get tier "$TMP/active_efficiency.env")" = "sm8550" ] || fail "SM8550 tier"
[ "$(get gpu_idle_trim_bonus_pct "$TMP/active_efficiency.env")" = "1" ] || fail "SM8550 gpu bonus"
assert_monotonic

# Unknown hardware must not activate a policy merely from topology.
run_case sm9999 3 devfreq 20
[ "$(get status "$TMP/active_efficiency.env")" = "generic" ] || fail "unknown SoC must remain inactive"
[ "$(get reason "$TMP/active_efficiency.env")" = "unknown_soc_unvalidated" ] || fail "unknown SoC reason"
[ "$(get budget_moderate_bonus_pct "$TMP/active_efficiency.env")" = "0" ] || fail "unknown SoC gained a bonus"
assert_monotonic

run_case sm8650 1 devfreq 20
[ "$(get status "$TMP/active_efficiency.env")" = "generic" ] || fail "insufficient CPU topology must be no-op"
[ "$(get reason "$TMP/active_efficiency.env")" = "missing_cpu_gpu_or_thermal_capability" ] || fail "missing capability reason"

# No raw frequency/voltage writes belong in the derived policy generator.
if sed '/^[[:space:]]*#/d' "$GEN" | grep -Ei 'undervolt|voltage|scaling_max_freq|khz' >/dev/null; then
  fail "generator must remain percentage/uclamp-only"
fi

# Native loader is strict; policy stays inside established thermal/GPU exclusions.
grep -Fq 'ACTIVE_EFFICIENCY_FILE' "$SRC" || fail "native manifest path missing"
grep -Fq 'asb_active_efficiency_load();' "$SRC" || fail "native loader not called"
grep -Fq 'strcmp(g_active_efficiency.tier, "sm8850")' "$SRC" || fail "native SM8850 tier allowlist missing"
grep -Fq 'strcmp(g_active_efficiency.tier, "capability")' "$SRC" || fail "native capability tier allowlist missing"
grep -Fq 'manifest_nonmonotonic' "$SRC" || fail "native monotonic guard missing"
grep -Fq 'fsm->profile_idx != PROFILE_PERFORMANCE' "$SRC" || fail "GPU performance exclusion missing"
grep -Fq 'fsm->state == ASB_STATE_SUSTAINED' "$SRC" || fail "platform thermal exclusion missing"
grep -Fq 'if (target < 128) target = 128;' "$SRC" || fail "background uclamp floor missing"
grep -Fq '!g_asb_cfg.thermal_budget_enable || !g_active_efficiency.active' "$SRC" || fail "thermal budget user opt-out gate missing"
# Screen-on comfort may only add the already-configured light trim with fresh foreground
# evidence. It must fail closed outside Battery/known light-or-medium Smart and never touch
# gaming, camera, charging or sleep.
grep -Fq '"screenon_comfort"' "$SRC" || fail "screen-on comfort reason missing"
grep -Fq 'm->misc.screen_on && !m->misc.camera_active' "$SRC" || fail "screen-on/camera exclusion missing"
grep -Fq 'fsm->state != ASB_STATE_GAMING' "$SRC" || fail "gaming exclusion missing"
grep -Fq 'if (g_asb_cfg.thermal_budget_enable && !fsm->thermal_cap &&' "$SRC" || fail "comfort path must remain thermal-cap gated"
grep -Fq 'fsm->state != ASB_STATE_SUSTAINED) {' "$SRC" || fail "SUSTAINED game-safety exclusion missing"
grep -Fq 'fsm->profile_idx == PROFILE_SMART && g_smart_rt.enabled && g_pkg_detect_ok' "$SRC" || fail "Smart comfort fresh-context gate missing"
grep -Fq 'g_smart_rt.app_hint <= ASB_APP_MEDIUM' "$SRC" || fail "Smart comfort light/medium app gate missing"
grep -Fq 'int comfort_current_ma = g_asb_cfg.smart_battery_bias >= 400 ? 250 :' "$SRC" || fail "Smart/Battery comfort current split missing"
grep -Fq '(smart_screenon_comfort ? 350 : 450);' "$SRC" || fail "Smart moderate-current comfort threshold missing"
grep -Fq 'asb_ma_ref(_cma) >= (_cin ? comfort_current_ma * 4 / 5 : comfort_current_ma)' "$SRC" || fail "adaptive comfort current evidence gate missing (smoothed, with exit band - fix121)"
grep -Fq 'screenon_comfort_smart_medium' "$SRC" || fail "early Smart comfort telemetry reason missing"
# Repeated field captures permit an earlier Smart-only light trim only for a high-current,
# positively classified light/medium foreground context. It must never become a generic cap.
grep -Fq 'int smart_high_current_comfort =' "$SRC" || fail "high-current Smart comfort guard missing"
grep -Fq 'screenon_comfort_smart_high_current' "$SRC" || fail "high-current Smart comfort telemetry reason missing"
grep -Fq 'asb_ma_ref(_cma) >= (_cin ? 480 : 600)' "$SRC" || fail "high-current Smart evidence threshold missing (600 mA entry, fix121 exit band)"
grep -Fq 'm->therm.cpu_max_c >= (_cin ? 40 : 42)' "$SRC" || fail "high-current Smart warmth floor missing (42 C entry, fix121 exit band)"
grep -Fq 'm->gpu.load_pct < g_asb_cfg.heavy_gpu_enter' "$SRC" || fail "high-current Smart low-GPU exclusion missing"
grep -Fq 'fsm->state != ASB_STATE_GAMING && fsm->state != ASB_STATE_SUSTAINED' "$SRC" || fail "high-current Smart game/sustained exclusion missing"
grep -Fq 'surface_comfort_smart' "$SRC" || fail "surface-hotspot Smart comfort telemetry reason missing"
grep -Fq 'surface_comfort_smart_sustained' "$SRC" || fail "light SUSTAINED Smart surface-comfort telemetry reason missing"
grep -Fq 'int surface_comfort_sustained =' "$SRC" || fail "light SUSTAINED Smart comfort gate missing"
grep -Fq 'g_smart_rt.app_hint <= ASB_APP_MEDIUM' "$SRC" || fail "SUSTAINED comfort must stay below heavy/gaming app hint"
grep -Fq 'm->gpu.load_valid' "$SRC" || fail "SUSTAINED comfort requires valid GPU evidence"
# The surface-comfort gate now has an entry/exit band instead of one bare threshold.
#
# It was pinned at >= 43, and a field capture showed why that number was wrong: mean
# surface temperature across 122 phases was exactly 43 C, so the 20% ceiling trim was
# engaged essentially all the time on a phone reported as running hotter and draining
# faster WITH the module than without. A trim that never lifts makes every task longer,
# and a longer task keeps the cores, panel and radio awake for all of it.
#
# What the contract protects is that the gate exists, is driven by surface temperature,
# and has hysteresis - not one particular degree. Pinning the exact value made the test
# fail on the fix rather than on a regression.
grep -Eq 'surface_hotspot_c >= \(g_budget_surface_engaged \? [0-9]+ : [0-9]+\)' "$SRC" \
  || fail "surface-hotspot Smart comfort threshold missing or lost its hysteresis"
grep -Fq 'g_budget_surface_engaged' "$SRC" \
  || fail "surface-comfort hysteresis state missing"
grep -Fq 'g_asb_cfg.thermal_budget_moderate_trim_pct' "$SRC" || fail "surface-hotspot path must reuse bounded moderate trim"
grep -Fq 'smart_screenon_comfort && !m->bat.charging && m->misc.screen_on' "$SRC" || fail "surface comfort charging/screen exclusion missing"
grep -Fq '!m->misc.camera_active && fsm->state != ASB_STATE_GAMING' "$SRC" || fail "surface comfort camera/gaming exclusion missing"
grep -Fq 'fsm->profile_idx == PROFILE_BATTERY' "$SRC" || fail "Battery profile gate missing"
grep -Fq 'g_asb_cfg.smart_battery_bias >= 400' "$SRC" || fail "battery-lean Smart gate missing"
# Media recovery may use the existing light trim only after fresh, positively recognised media
# context. Every QoS/liveness exclusion is independent and must remain explicit.
grep -Fq '"media_recovery"' "$SRC" || fail "media recovery reason missing"
grep -Fq 'fsm->state == ASB_STATE_SUSTAINED' "$SRC" || fail "media recovery sustained gate missing"
grep -Fq 'fsm->profile_idx == PROFILE_SMART && g_smart_rt.enabled' "$SRC" || fail "media recovery Smart gate missing"
grep -Fq 'g_pkg_detect_ok && g_smart_media_pkg_known' "$SRC" || fail "media recovery fresh-media gate missing"
grep -Fq 'g_smart_rt.app_hint < ASB_APP_GAMING' "$SRC" || fail "media recovery game exclusion missing"
grep -Fq '!m->misc.camera_active && !m->bat.charging' "$SRC" || fail "media recovery camera/charging exclusion missing"
grep -Fq 'asb_ma_ref(m->bat.current_ma) >= 450' "$SRC" || fail "media recovery current evidence gate missing"
grep -Fq 'smart_screenon_comfort ? "screenon_comfort_smart_medium" : "screenon_comfort"' "$SRC" || fail "Smart comfort must retain Battery reason split"
grep -Fq 'media_recovery = !strcmp(g_budget_reason, "media_recovery")' "$SRC" || fail "media recovery must recheck dwell-held reason"
grep -Fq 'fsm->state == ASB_STATE_SUSTAINED && !media_recovery' "$SRC" || fail "SUSTAINED must stay blocked outside fresh media recovery"
grep -Fq '(!media_recovery && g_budget_stage < 2)' "$SRC" || fail "light-stage cgroup recovery gate missing"
grep -Fq 'Foreground/top-app caps are deliberately untouched' "$SRC" || fail "media recovery foreground QoS guarantee missing"
grep -Fq 'active_efficiency_active=%d' "$SRC" || fail "state telemetry missing"

# The derived manifest must exist before asb_utils.sh starts the governor.
_pre="$(grep -n 'asb_active_efficiency_envelope.sh' "$SERVICE" | head -1 | cut -d: -f1)"
_utils="$(grep -n 'runtime/asb_utils.sh' "$SERVICE" | head -1 | cut -d: -f1)"
[ -n "$_pre" ] && [ -n "$_utils" ] && [ "$_pre" -lt "$_utils" ] || fail "manifest is not prepared before governor start"

grep -Fq 'active-use envelope' "$DIAG" || fail "diagnostic envelope section missing"
grep -Fq 'active-use runtime' "$DIAG" || fail "diagnostic runtime telemetry missing"
grep -Fq 'Vendor already holds a stricter CPU ceiling' "$DIAG" || fail "cooperative vendor ceiling verdict missing"
grep -Fq '"active_efficiency"' "$EFFECTIVE" || fail "effective-policy JSON telemetry missing"
grep -Fq 'thermal_budget_envelope_bonus_pct' "$EFFECTIVE" || fail "effective-policy staged budget telemetry missing"
cmp -s "$DIAG" "$BIN_DIAG" || fail "asbdiag copies differ"

echo "PASS active-efficiency capability contract"
)

t_active_wifi_fallback_runtime() (
# Runtime fixture for the bounded poor-Wi-Fi fallback. Android commands are mocked so this
# verifies framework-validation gates and lifecycle ownership without touching a real radio.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wifi_fallback.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
TMP="$(mktemp -d)"
trap 'if [[ -n "${WPID:-}" ]]; then kill "$WPID" 2>/dev/null || true; wait "$WPID" 2>/dev/null || true; fi; rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/mod/runtime" "$TMP/mod/config" "$TMP/bin" "$TMP/state"
cp "$SRC" "$TMP/mod/runtime/asb_wifi_fallback.sh"
printf 'radio_policy_enable=1\nnet_wifi_leave=aggressive\n' > "$TMP/mod/config/governor.conf"
cat > "$TMP/bin/dumpsys" <<'EOF'
#!/bin/sh
case "$1" in
  power) printf '%s\n' 'mWakefulness=Awake' ;;
  wifi) cat "$ASB_WIFI_DUMP" ;;
  *) : ;;
esac
EOF
cat > "$TMP/bin/settings" <<'EOF'
#!/bin/sh
case "$1:$2" in
  get:global)
    case "$3" in airplane_mode_on) echo 0 ;; mobile_data) echo 1 ;; *) echo null ;; esac ;;
esac
EOF
cat > "$TMP/bin/ip" <<'EOF'
#!/bin/sh
[ "$1" = route ] && [ "$2" = get ] && printf '%s\n' '1.1.1.1 via 192.168.1.1 dev wlan0 src 192.168.1.9'
EOF
cat > "$TMP/bin/svc" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$ASB_SVC_LOG"
EOF
chmod 0755 "$TMP/bin/dumpsys" "$TMP/bin/settings" "$TMP/bin/ip" "$TMP/bin/svc"
export PATH="$TMP/bin:$PATH" ASB_WIFI_DUMP="$TMP/wifi.dump" ASB_SVC_LOG="$TMP/svc.log"
export ASB_WIFI_FALLBACK_STATE_DIR="$TMP/state"
run() {
  MODDIR="$TMP/mod" ASB_WIFI_FALLBACK_INTERVAL_S=1 ASB_WIFI_FALLBACK_RELEASE_S=2 ASB_WIFI_FALLBACK_COOLDOWN_S=4 \
    sh "$TMP/mod/runtime/asb_wifi_fallback.sh" "$@"
}
wait_for() {
  local f="$1" n="${2:-50}"
  while (( n > 0 )); do [ -e "$f" ] && return 0; sleep 0.1; ((n--)); done
  return 1
}
wait_for_line() {
  local want="$1" f="$2" n="${3:-80}"
  while (( n > 0 )); do grep -qx "$want" "$f" 2>/dev/null && return 0; sleep 0.1; ((n--)); done
  return 1
}
wait_for_absent() {
  local f="$1" n="${2:-50}"
  while (( n > 0 )); do [ ! -e "$f" ] && return 0; sleep 0.1; ((n--)); done
  return 1
}

# A healthy Wi-Fi default route never gets released merely because it is default. reconcile
# starts one detached watcher and a second reconcile must preserve the exact same watcher.
printf '%s\n' 'NetworkInfo: VALIDATED=true' > "$TMP/wifi.dump"
run reconcile
wait_for "$TMP/state/wifi_fallback.pid" || fail 'reconcile did not start watcher'
WPID="$(cat "$TMP/state/wifi_fallback.pid")"
kill -0 "$WPID" 2>/dev/null || fail 'recorded watcher is not alive'
# A shell may exec this script and omit the literal `sh` token from cmdline. Lifecycle
# ownership must depend on the exact ASB script and watch argument, not its interpreter name.
_cmdline="$(tr '\000' ' ' < "/proc/$WPID/cmdline" 2>/dev/null)"
case "$_cmdline" in *"$TMP/mod/runtime/asb_wifi_fallback.sh watch"*) : ;; *) fail 'watcher argv lacks exact script plus watch argument' ;; esac
sleep 0.3
[ ! -s "$TMP/svc.log" ] || fail 'released validated Wi-Fi'
run reconcile
wait_for "$TMP/state/wifi_fallback.pid" || fail 'reconcile lost watcher PID'
[ "$(cat "$TMP/state/wifi_fallback.pid")" = "$WPID" ] || fail 'reconcile spawned duplicate watcher'
[ "$(find "$TMP/state" -maxdepth 1 -type d -name 'wifi_fallback.watch.lock' | wc -l | tr -d ' ')" = 1 ] || fail 'watcher lock missing or duplicated'

# Android-owned non-validation evidence while wlan0 is default releases once, then restores.
printf '%s\n' 'NetworkInfo: VALIDATED=false' > "$TMP/wifi.dump"
wait_for_line 'wifi disable' "$TMP/svc.log" || fail 'did not release unvalidated default Wi-Fi'
wait_for_line 'wifi enable' "$TMP/svc.log" || fail 'did not restore Wi-Fi after bounded release'
[ "$(grep -cx 'wifi disable' "$TMP/svc.log")" -eq 1 ] || fail 'repeated Wi-Fi release during cooldown'

# Turning the feature off via reconcile terminates its watcher and clears only ASB state.
printf 'radio_policy_enable=1\nnet_wifi_leave=off\n' > "$TMP/mod/config/governor.conf"
run reconcile
wait_for_absent "$TMP/state/wifi_fallback.pid" || fail 'stale watcher PID after OFF'
wait_for_absent "$TMP/state/wifi_fallback.watch.lock" || fail 'stale watcher lock after OFF'
watcher_executing() {
  # A container init may not immediately reap an exited orphan.
  local state
  state="$(ps -o stat= -p "$1" 2>/dev/null)" && [ -n "$state" ] && [ "${state#Z}" = "$state" ]
}
watcher_executing "$WPID" && fail 'reconcile OFF did not stop watcher'
[ "$(grep -cx 'wifi disable' "$TMP/svc.log")" -eq 1 ] || fail 'fallback acted after explicit off'
unset WPID

# If OFF happens during an ASB-owned release window, reconcile returns Wi-Fi immediately.
# The arming gate applies here too: a fresh watcher only acts on an attachment that has
# validated at least once, so this phase must let the link validate before it breaks.
printf 'radio_policy_enable=1\nnet_wifi_leave=aggressive\n' > "$TMP/mod/config/governor.conf"
printf '%s\n' 'NetworkInfo: VALIDATED=true' > "$TMP/wifi.dump"
run reconcile
# The log persists across phases, so a stale 'armed' line proves nothing about THIS
# watcher. Give the fresh watcher two full passes (INTERVAL_S=1) to arm on the validated
# link before it breaks.
# Wait for the watcher to actually take a pass, not for a fixed two seconds.
#
# The old "sleep 2" assumed two INTERVAL_S=1 passes fit in two seconds of wall clock. On a
# loaded machine they do not, and the test failed in the full suite while passing on its
# own - twice, and both times the first suspicion was a real regression. Wait for the
# watcher's own evidence instead: the state file it writes once it has armed.
wait_for "$TMP/state/wifi_fallback.confirm" 100 || sleep 2
printf '%s\n' 'NetworkInfo: VALIDATED=false' > "$TMP/wifi.dump"
wait_for "$TMP/state/wifi_fallback.action" || fail 'did not enter owned release window'
WPID="$(cat "$TMP/state/wifi_fallback.pid")"
printf 'radio_policy_enable=1\nnet_wifi_leave=off\n' > "$TMP/mod/config/governor.conf"
run reconcile
wait_for_absent "$TMP/state/wifi_fallback.action" || fail 'OFF did not clear ASB action marker after restore'
wait_for_absent "$TMP/state/wifi_fallback.pid" || fail 'watcher PID remained after active-window OFF'
wait_for_absent "$TMP/state/wifi_fallback.watch.lock" || fail 'watcher lock remained after active-window OFF'
[ "$(grep -cx 'wifi enable' "$TMP/svc.log")" -ge 2 ] || fail 'OFF did not return ASB-owned Wi-Fi'
watcher_executing "$WPID" && fail 'watcher survived active-window OFF'
unset WPID

# A network that NEVER validated must never be touched: this is the field-reported loop
# where a watcher started at boot met validation-pending (or a blocked-region router whose
# connectivity check never succeeds) and kept killing Wi-Fi forever. The fallback may only
# act on an attachment that proved it can validate at least once.
rm -f "$TMP/svc.log"
printf 'radio_policy_enable=1\nnet_wifi_leave=aggressive\n' > "$TMP/mod/config/governor.conf"
printf '%s\n' 'NetworkInfo: VALIDATED=false' > "$TMP/wifi.dump"
run reconcile
wait_for "$TMP/state/wifi_fallback.pid" || fail 'reconcile did not start watcher for never-validated case'
WPID="$(cat "$TMP/state/wifi_fallback.pid")"
sleep 5
[ ! -s "$TMP/svc.log" ] || fail 'released a Wi-Fi attachment that never validated'
[ ! -e "$TMP/state/wifi_fallback.action" ] || fail 'actioned a Wi-Fi attachment that never validated'
printf 'radio_policy_enable=1\nnet_wifi_leave=off\n' > "$TMP/mod/config/governor.conf"
run reconcile
# Same race as above: the OFF signal is delivered, the watcher exits on its next pass.
# Checking the PID the instant reconcile returns failed about one run in three under load.
wait_for_absent "$TMP/state/wifi_fallback.pid" || true
_wv=0; while watcher_executing "$WPID" && [ "$_wv" -lt 50 ]; do sleep 0.1; _wv=$((_wv + 1)); done
watcher_executing "$WPID" && fail 'never-validated watcher survived OFF'
unset WPID

# Model an Android shell that execs the script directly: no literal `sh` argument precedes
# the script, yet the ASB-owned exact path and `watch` role remain verifiable through /proc.
mkdir -p "$TMP/proc/4242"
printf '%s\0' "$TMP/mod/runtime/asb_wifi_fallback.sh" watch > "$TMP/proc/4242/cmdline"
sed -n '/^_pid_is_our_watcher() {/,/^}/p' "$SRC" > "$TMP/pid_identity.sh"
PROC_ROOT="$TMP/proc" MODDIR="$TMP/mod"
. "$TMP/pid_identity.sh"
_pid_is_our_watcher 4242 || fail 'direct-exec watcher identity was not accepted'
printf '%s\0' '/data/local/tmp/asb_wifi_fallback.sh' watch > "$TMP/proc/4242/cmdline"
if _pid_is_our_watcher 4242; then
  fail 'same-basename non-module watcher was accepted'
fi

# Source-visible bounds prevent malformed host overrides from becoming a production busy loop.
grep -Fq '_valid_seconds "$_raw_interval" 1 120' "$SRC" || fail 'interval override is not bounded'
grep -Fq '_valid_seconds "$_raw_release" 1 120' "$SRC" || fail 'release override is not bounded'
grep -Fq '_valid_seconds "$_raw_cooldown" 1 3600' "$SRC" || fail 'cooldown override is not bounded'
grep -Fq 'PROC_ROOT="${ASB_WIFI_FALLBACK_PROC_ROOT:-/proc}"' "$SRC" || fail 'watcher proc root is not injectable for portability fixtures'
grep -Fq '*"$MODDIR/runtime/asb_wifi_fallback.sh watch"*) return 0 ;;' "$SRC" || fail 'watcher identity is not exact script plus watch argument'
if grep -Fq '*"sh $MODDIR/runtime/asb_wifi_fallback.sh watch"*)' "$SRC"; then
  fail 'watcher identity still requires a literal sh interpreter token'
fi
echo 'PASS: active Wi-Fi fallback runtime'
)

t_anim_scale_ownership_runtime() (
# Runtime (fix128): ASB gives the animation scales back once, then leaves them alone.
#
# Field report (OP15, V64): animations removed in Android, ASB's animation options tried and
# switched off again - and the scale returned to 1.0x again and again, through reboots. With
# "UI speed" off, asb_apply_ux restored its saved baseline on EVERY call whenever the live
# value differed from it, and a baseline holding a profile scale (0.8/0.9) was rewritten as
# 1.0 - so the user's own 0 was "corrected" back to 1.0 forever. The OP15 diag of the author
# shows the other half: anim_speed=3 (0.85x) chosen in the WebUI, live scale 0.9 - the
# profile's - because the profile pass overwrote the explicit choice.
# The REAL asb_apply_ux is cut out of profile_core.sh and run against a fake settings store.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL anim ownership: $*" >&2; exit 1; }
MD="$T/mod"; DD="$T/data"; ST="$T/settings"
mkdir -p "$MD/config" "$MD/runtime" "$DD" "$ST" "$T/bin"
cp "$ROOT/runtime/asb_anim_apply.sh" "$MD/runtime/"
cat > "$T/bin/settings" <<'X'
#!/bin/sh
d="$ASB_FAKE_SETTINGS"
case "$1" in
  get) cat "$d/$2.$3" 2>/dev/null || echo null ;;
  put) printf '%s\n' "$4" > "$d/$2.$3"; echo "$2.$3=$4" >> "$d/writes.log" ;;
  delete) rm -f "$d/$2.$3" ;;
esac
X
chmod +x "$T/bin/settings"
export PATH="$T/bin:$PATH" ASB_FAKE_SETTINGS="$ST"
sed -n '/^asb_apply_ux() {/,/^}/p' "$ROOT/runtime/profile_core.sh" > "$T/ux.sh"
[ -s "$T/ux.sh" ] || fail "asb_apply_ux not found"

conf() {   # $1 UX_MANAGE_TIMEOUTS  $2 anim_speed
  printf 'UX_MANAGE_TIMEOUTS=%s\nUX_MANAGE_OEM_TOGGLES=0\nanim_speed=%s\ndisable_blur=0\n' "$1" "$2" > "$MD/config/governor.conf"
}
scale() { printf '%s\n' "$1" > "$ST/global.window_animation_scale"; printf '%s\n' "$1" > "$ST/global.transition_animation_scale"; printf '%s\n' "$1" > "$ST/global.animator_duration_scale"; }
live() { cat "$ST/global.window_animation_scale"; }
apply() {
  ( MODDIR="$MD" ASB_DATA_DIR="$DD" UX_ANIM_SCALE=0.9 sh -c '
      asb_feature_enabled() { return 0; }; has() { command -v "$1" >/dev/null 2>&1; }
      asb_settings_put() { settings put "$1" "$2" "$3"; }
      asb_ram_expand_apply() { :; }
      . "$1"; asb_apply_ux' x "$T/ux.sh" ) >/dev/null 2>&1
}

# 1. UI speed on: the profile scale is applied, the user's own value saved first.
scale 0; conf 1 -1; apply
[ "$(live)" = 0.9 ] || fail "managed scale not applied: $(live)"
grep -q '^BASE_WIN_ANIM=0$' "$MD/config/ux_baseline.conf" || fail "user's own scale not saved"
# 2. Switched off: given back once, then the baseline is gone.
conf 0 -1; apply
[ "$(live)" = 0 ] || fail "user's scale not restored: $(live)"
[ -f "$MD/config/ux_baseline.conf" ] && fail "baseline kept after the restore"
# 3. Afterwards ASB never touches it - whatever the user picks.
scale 1.5; : > "$ST/writes.log"
apply; apply; apply
[ "$(live)" = 1.5 ] || fail "ASB changed a scale it no longer manages: $(live)"
[ -s "$ST/writes.log" ] && fail "settings written while unmanaged: $(cat "$ST/writes.log")"
# 4. The field case: a baseline from an older build (a profile 0.8, read as 1.0), no record of
#    what ASB wrote, and the user's "remove animations" (0). Hands off, every time.
rm -rf "$DD"; mkdir -p "$DD"
printf 'BASE_WIN_ANIM=0.8\nBASE_TRANS_ANIM=0.8\nBASE_DUR_ANIM=0.8\n' > "$MD/config/ux_baseline.conf"
scale 0; conf 0 -1
apply; apply; apply
[ "$(live)" = 0 ] || fail "user's 0 overwritten (the 1.0x every few seconds report): $(live)"
[ -f "$MD/config/ux_baseline.conf" ] && fail "stale baseline kept"
# 5. ...but a scale an older build left behind (0.9) is still given back to stock, once.
rm -rf "$DD"; mkdir -p "$DD"
printf 'BASE_WIN_ANIM=1\nBASE_TRANS_ANIM=1\nBASE_DUR_ANIM=1\n' > "$MD/config/ux_baseline.conf"
scale 0.9; apply
[ "$(live)" = 1 ] || fail "older build's 0.9 not restored: $(live)"
# 6. No baseline at all: the legacy 0.8/0.9 cleanup runs once, then a user's own 0.8 stays.
rm -rf "$DD"; mkdir -p "$DD"; rm -f "$MD/config/ux_baseline.conf"
scale 0.8; apply
[ "$(live)" = 1.0 ] || fail "legacy cleanup did not run: $(live)"
scale 0.8; apply
[ "$(live)" = 0.8 ] || fail "user's own 0.8 reset by the legacy cleanup: $(live)"
# 7. An explicit Animation Speed wins over the profile (anim_speed=3 is 0.85x).
rm -rf "$DD"; mkdir -p "$DD"; rm -f "$MD/config/ux_baseline.conf"
scale 1; conf 1 3; apply
[ "$(live)" = 0.85 ] || fail "profile overwrote the explicit speed: $(live)"
: > "$ST/writes.log"; apply
[ -s "$ST/writes.log" ] && fail "explicit speed rewritten although already set"

echo "PASS anim ownership: given back once, never fought afterwards, explicit speed wins"
)

t_aod_screen_runtime() (
# Runtime (fix115): an always-on display is a screen that is OFF.
#
# Every OnePlus capture answered "is the screen on" from panel0-backlight, and an always-on
# display keeps it lit: an OnePlus 13R ran the governor screen-ON for 43 minutes of a night
# (LIGHT_IDLE, active tick, no quiet night) while Android said "Dozing". The governor now
# reads Android's display state (debug.tracing.screen_state = Display.STATE_*) and treats
# DOZE / DOZE_SUSPEND as off; anything else falls through to the panel nodes as before.
# Executable fixture: the REAL metrics_screen_on() and property parser cut out of
# asb_metrics.h, against a fake sysfs and a fake property store.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
M="$ROOT/src/asb_metrics.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL aod screen: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP aod screen: no C compiler"; exit 0; }

awk '/^static int g_screen_src = 0;/{on=1} on{print} on&&/^static int metrics_screen_on\(/{f=1} f&&/^}/{exit}' "$M" > "$T/scr.c"
grep -q 'debug.tracing.screen_state' "$T/scr.c" || fail "screen detection does not read Android's display state"
grep -q 'if (ds == 3 || ds == 4)' "$T/scr.c" || fail "doze is not the veto"

cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#define PATH_SCREEN_STATUS  "oplus1"
#define PATH_SCREEN_STATUS2 "oplus2"
#define PATH_BACKLIGHT      "panel0"
/* fake sysfs: oplus nodes absent (-1) as on every captured OnePlus; backlight settable */
static int g_bl = -1;
static int sysfs_read_int(const char *p, int def) {
    if (!strcmp(p, "panel0")) return g_bl;
    return def;
}
/* fake property store for the Android branch */
#define PROP_VALUE_MAX 92
static const char *g_prop = NULL;
static int __system_property_get(const char *n, char *v) {
    if (strcmp(n, "debug.tracing.screen_state") || !g_prop) { v[0] = 0; return 0; }
    strcpy(v, g_prop); return (int)strlen(v);
}
#define __ANDROID__ 1
#include "scr.c"
int main(void) {
    int bad = 0;
    #define CHECK(c, msg) do { if (!(c)) { printf("%s\n", msg); bad = 1; } } while (0)
    /* AOD: backlight lit, Android dozing -> off, source 6 */
    g_bl = 493; g_prop = "3";
    CHECK(metrics_screen_on() == 0, "doze with a lit backlight read as on");
    CHECK(metrics_screen_src() == 6, "doze not tagged source 6");
    CHECK(g_display_state == 3, "display state not recorded");
    g_prop = "4";
    CHECK(metrics_screen_on() == 0, "doze-suspend read as on");
    /* really on */
    g_prop = "2";
    CHECK(metrics_screen_on() == 1, "on read as off");
    CHECK(metrics_screen_src() == 3, "on did not fall through to the backlight");
    /* property OFF does not override the panel by itself (only doze decides) */
    g_prop = "1"; g_bl = 0;
    CHECK(metrics_screen_on() == 0, "off with backlight 0 read as on");
    /* no property: exactly the old behaviour */
    g_prop = NULL; g_bl = 300;
    CHECK(metrics_screen_on() == 1, "no property: lit backlight not on");
    CHECK(g_display_state == -1, "missing property not -1");
    g_bl = 0;
    CHECK(metrics_screen_on() == 0, "no property: dark backlight not off");
    /* garbage never decides */
    g_bl = 300; g_prop = "3x";
    CHECK(metrics_screen_on() == 1, "garbage property vetoed a lit screen");
    g_prop = "";
    CHECK(metrics_screen_on() == 1, "empty property vetoed a lit screen");
    /* fix116: a fresh ON from the display-state waiter is trusted for 3 s while the
     * backlight is still dark; afterwards (or without the stamp) the backlight decides */
    g_prop = "2"; g_bl = 0; g_disp_prop_on_ts = time(NULL);
    CHECK(metrics_screen_on() == 1, "fresh ON with a dark backlight not trusted");
    CHECK(metrics_screen_src() == 7, "fresh ON not tagged source 7");
    g_disp_prop_on_ts = time(NULL) - 4;
    CHECK(metrics_screen_on() == 0, "a stale ON stamp kept the screen on");
    g_disp_prop_on_ts = 0;
    CHECK(metrics_screen_on() == 0, "ON without a waiter stamp overrode a dark backlight");
    g_prop = "3"; g_disp_prop_on_ts = time(NULL);
    CHECK(metrics_screen_on() == 0, "doze lost to an ON stamp");
    g_disp_prop_on_ts = 0;
    /* AOD seconds accumulate across reads, a gap over 5 min does not count */
    g_prop = "3"; g_scr_aod_s = 0; g_scr_aod_last = time(NULL) - 40;
    metrics_screen_on();
    CHECK(g_scr_aod_s >= 39 && g_scr_aod_s <= 41, "AOD seconds not accumulated");
    g_scr_aod_last = time(NULL) - 4000; metrics_screen_on();
    CHECK(g_scr_aod_s <= 41, "a long gap was counted as AOD time");
    g_prop = "2"; metrics_screen_on();
    CHECK(g_scr_aod_last == 0, "leaving doze did not reset the AOD clock");
    return bad;
}
X
"$CC" -std=gnu99 -Wall -Wno-unused-function -o "$T/t" "$T/t.c" -I"$T" 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"

# Host build: no property -> -1, old behaviour.
cat > "$T/h.c" <<'X'
#include <stdio.h>
#include <string.h>
#include <time.h>
#define PATH_SCREEN_STATUS  "oplus1"
#define PATH_SCREEN_STATUS2 "oplus2"
#define PATH_BACKLIGHT      "panel0"
static int sysfs_read_int(const char *p, int def) { return strcmp(p, "panel0") ? def : 200; }
#include "scr.c"
int main(void) { return !(metrics_screen_on() == 1 && g_display_state == -1); }
X
"$CC" -std=gnu99 -Wall -Wno-unused-function -o "$T/h" "$T/h.c" -I"$T" 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "host variant does not compile"; }
"$T/h" || fail "host build without the property changed the screen answer"

# The governor publishes it; asbdiag explains it; the shell check follows the same rule.
grep -q 'display_state=%d' "$ROOT/src/asb_governor.c" || fail "state file lacks display_state"
grep -q "screen source: Android display state" "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not name source 6"
sed -n '/^asb_screen_on() {/,/^}/p' "$ROOT/service.sh" > "$T/s.sh"
grep -q 'debug.tracing.screen_state' "$T/s.sh" || fail "service.sh screen check ignores doze"
grep -v '^[[:space:]]*#' "$T/s.sh" | grep 'card0-DSI' >/dev/null && fail "service.sh still trusts DRM 'connected' as screen on"
mkdir -p "$T/bin"
printf '#!/bin/sh\necho "$PROPV"\n' > "$T/bin/getprop"; chmod +x "$T/bin/getprop"
PATH="$T/bin:$PATH" PROPV=3 sh -c '. "$1"; asb_screen_on' _ "$T/s.sh" && fail "shell: doze read as on"
echo "PASS always-on display counts as screen-off (governor, shell, diag)"
)

t_audio_prop_tweaks_runtime() (
# Runtime (fix155): the two audio tweaks applied through system properties.
#
# Resampler Quality and Media Volume Steps are read by Android only when the audio server
# and the audio service start, so ASB sets them before Android starts (post-fs-data) and the
# cards say "reboot to apply". The REAL blocks run here with a fake resetprop / getprop /
# dumpsys:
#   - stock writes nothing at all, and neither does an unknown value;
#   - high and max write the full filter set, max the stronger one, from 44.1 kHz up;
#   - 30 and 50 write the volume steps, any other number does not;
#   - with the audio category off nothing is written;
#   - the action screen and asbdiag tell "live", "after the next reboot" and "this ROM
#     ignores it" apart, reading the media steps from the STREAM_MUSIC block only.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL audio prop tweaks: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PFD="$ROOT/post-fs-data.sh"
_s="$(grep -n "_rs_q=\"\$(grep -E '\^\[\[:space:\]\]\*audio_resampler='" "$PFD" | head -1 | cut -d: -f1)"
[ -n "$_s" ] || fail "post-fs-data does not read audio_resampler"
_s=$((_s - 2))
_e="$(awk -v s="$_s" 'NR>s && /^fi$/ {print NR; exit}' "$PFD")"
sed -n "${_s},${_e}p" "$PFD" > "$T/block.sh"
grep -q 'asb_feature_enabled AUDIO' "$T/block.sh" || fail "the prop block is not gated on the audio category"
grep -q 'asb_device_pack_allows properties' "$T/block.sh" || fail "the prop block ignores the device pack"
mkdir -p "$T/bin" "$T/mod/config"
cat > "$T/bin/resetprop" <<'S'
#!/bin/sh
echo "$*" >> "$RP_LOG"
S
chmod +x "$T/bin/resetprop"
run_pfd() {
  : > "$T/rp"
  printf '%s\n' "$1" > "$T/mod/config/governor.conf"
  PATH="$T/bin:$PATH" MODDIR="$T/mod" RP_LOG="$T/rp" AUDIO_ON="${2:-1}" sh -c '
    asb_feature_enabled() { [ "$1" = AUDIO ] && [ "$AUDIO_ON" = 1 ]; }
    asb_device_pack_allows() { return 0; }
    . "$0"' "$T/block.sh"
}
run_pfd "audio_resampler=stock
media_vol_steps=stock"
[ ! -s "$T/rp" ] || fail "stock wrote properties: $(cat "$T/rp")"
run_pfd "audio_resampler=ultra
media_vol_steps=250"
[ ! -s "$T/rp" ] || fail "an unknown value wrote properties: $(cat "$T/rp")"
run_pfd "audio_resampler=stock
media_vol_steps=12"
[ ! -s "$T/rp" ] || fail "fewer steps than stock were written: $(cat "$T/rp")"
run_pfd "audio_resampler=stock
media_vol_steps=7x"
[ ! -s "$T/rp" ] || fail "a malformed step count was written: $(cat "$T/rp")"
run_pfd "audio_resampler=stock
media_vol_steps=75"
[ "$(cat "$T/rp")" = "-n ro.config.media_vol_steps 75" ] || fail "a slider value (75) not written: $(cat "$T/rp")"
run_pfd "audio_resampler=stock
media_vol_steps=100"
[ "$(cat "$T/rp")" = "-n ro.config.media_vol_steps 100" ] || fail "the slider maximum (100) not written: $(cat "$T/rp")"
run_pfd "audio_resampler=high
media_vol_steps=stock"
[ "$(cat "$T/rp")" = "-n ro.audio.resampler.psd.enable_at_samplerate 44100
-n ro.audio.resampler.psd.stopband 140
-n ro.audio.resampler.psd.halflength 160
-n ro.audio.resampler.psd.cutoff_percent 100" ] || fail "high: $(cat "$T/rp")"
run_pfd "  audio_resampler=max
media_vol_steps=30"
grep -qx -- '-n ro.audio.resampler.psd.stopband 179' "$T/rp" || fail "max stopband: $(cat "$T/rp")"
grep -qx -- '-n ro.audio.resampler.psd.halflength 320' "$T/rp" || fail "max length: $(cat "$T/rp")"
grep -qx -- '-n ro.audio.resampler.psd.cutoff_percent 99' "$T/rp" || fail "max cutoff: $(cat "$T/rp")"
grep -qx -- '-n ro.config.media_vol_steps 30' "$T/rp" || fail "30 steps not written: $(cat "$T/rp")"
for hl in 160 320; do [ $((hl % 4)) -eq 0 ] || fail "half length $hl is not a multiple of 4"; done
run_pfd "audio_resampler=stock
media_vol_steps=50"
[ "$(cat "$T/rp")" = "-n ro.config.media_vol_steps 50" ] || fail "50 steps: $(cat "$T/rp")"
run_pfd "audio_resampler=max
media_vol_steps=50" 0
[ ! -s "$T/rp" ] || fail "audio category off still wrote: $(cat "$T/rp")"
cat > "$T/dumpsys_audio" <<'S'
Stream volumes (device: index)
- STREAM_VOICE_CALL:
   Muted: false
   Min: 1
   Max: 5
- STREAM_RING:
   Muted: false
   Min: 0
   Max: 7
- STREAM_MUSIC:
   Muted: false
   Muted Internally: false
   Min: 0
   Max: __MAX__
   streamVolume:6
   Current: 2 (speaker): 6, 4 (headset): 9
- STREAM_ALARM:
   Muted: false
   Min: 1
   Max: 7
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
[ "$1" = audio ] && sed "s/__MAX__/$FAKE_MAX/" "$FAKE_DUMP"
exit 0
S
cat > "$T/bin/getprop" <<'S'
#!/bin/sh
case "$1" in
  ro.audio.resampler.psd.stopband) printf '%s\n' "${FAKE_SB:-}" ;;
  ro.audio.resampler.psd.halflength) printf '%s\n' "${FAKE_HL:-}" ;;
  ro.audio.resampler.psd.enable_at_samplerate) printf '%s\n' "${FAKE_EN:-}" ;;
  ro.config.media_vol_steps) printf '%s\n' "${FAKE_VS:-}" ;;
esac
S
chmod +x "$T/bin/dumpsys" "$T/bin/getprop"
A="$ROOT/action.sh"
_as="$(grep -n '^_a_rs="$(_cfg audio_resampler)"$' "$A" | cut -d: -f1)"
[ -n "$_as" ] || fail "action screen does not report the resampler"
_ae="$(awk -v s="$_as" 'NR>s && /^_a_vs=/ {f=1} f && /^esac$/ {print NR; exit}' "$A")"
sed -n "${_as},${_ae}p" "$A" > "$T/action_block.sh"
{
  grep -E '^T_A_(RS|VS)_[A-Z]+=' "$A"
  echo '_f() { _sfmt="$1"; shift; printf "$_sfmt\n" "$@"; }'
  echo '_cfg() { sed -n "s/^$1=//p" "$T_CONF" | head -1; }'
  cat "$T/action_block.sh"
} > "$T/action_run.sh"
act() {
  printf '%s\n' "$1" > "$T/act.conf"
  PATH="$T/bin:$PATH" T_CONF="$T/act.conf" FAKE_DUMP="$T/dumpsys_audio" FAKE_MAX="$2" \
    FAKE_SB="$3" FAKE_VS="$4" sh "$T/action_run.sh"
}
o="$(act "audio_resampler=high
media_vol_steps=30" 30 140 30)"
printf '%s\n' "$o" | grep 'resampler: high (active)' >/dev/null || fail "action: live resampler not confirmed: $o"
printf '%s\n' "$o" | grep 'media volume: 30 steps (Android confirms)' >/dev/null || fail "action: live steps not confirmed: $o"
o="$(act "audio_resampler=max
media_vol_steps=50" 15 140 "")"
printf '%s\n' "$o" | grep 'resampler: max - takes effect after the next reboot' >/dev/null || fail "action: pending resampler: $o"
printf '%s\n' "$o" | grep 'media volume: 50 steps - takes effect after the next reboot' >/dev/null || fail "action: pending steps: $o"
o="$(act "audio_resampler=stock
media_vol_steps=50" 16 "" 50)"
printf '%s\n' "$o" | grep 'media volume: 16 steps - this ROM ignores the 50 asked for' >/dev/null || fail "action: ignored steps: $o"
printf '%s\n' "$o" | grep resampler >/dev/null && fail "action: stock resampler reported: $o"
o="$(act "audio_resampler=stock
media_vol_steps=stock" 15 "" "")"
[ -z "$o" ] || fail "action: stock printed lines: $o"
for l in ar de es fr hy id it pt ru tr uk zh; do
  for k in T_A_RS_OK T_A_RS_WAIT T_A_VS_OK T_A_VS_IGN T_A_VS_WAIT; do
    grep -q "^$k=" "$ROOT/runtime/i18n/action_$l.sh" || fail "action_$l.sh lacks $k"
  done
  [ "$(sed -n 's/^T_A_VS_IGN=//p' "$ROOT/runtime/i18n/action_$l.sh" | grep -o '%s' | wc -l)" -eq 2 ] || fail "action_$l.sh T_A_VS_IGN must keep two values"
done
D="$ROOT/tools/asb_diag.sh"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
_ds="$(grep -n '^_rs_c="$(cfg audio_resampler)"$' "$D" | cut -d: -f1)"
[ -n "$_ds" ] || fail "asbdiag does not check the resampler"
_de="$(awk -v s="$_ds" 'NR>s && /^_mv_c=/ {f=1} f && /^esac$/ {print NR; exit}' "$D")"
{
  echo 'V() { echo "V|$1|$2|$3"; }'
  echo 'NOTE() { echo "NOTE|$1"; }'
  echo 'OFF() { echo "OFF|$1|$2"; }'
  echo 'gp() { getprop "$1"; }'
  echo 'cfg() { sed -n "s/^$1=//p" "$T_CONF" | head -1; }'
  sed -n "${_ds},${_de}p" "$D"
} > "$T/diag_run.sh"
diag() {
  printf '%s\n' "$1" > "$T/diag.conf"
  PATH="$T/bin:$PATH" T_CONF="$T/diag.conf" FAKE_DUMP="$T/dumpsys_audio" FAKE_MAX="$2" \
    FAKE_SB="$3" FAKE_HL="$4" FAKE_EN=44100 FAKE_VS="$5" sh "$T/diag_run.sh"
}
o="$(diag "audio_resampler=max
media_vol_steps=50" 50 179 320 50)"
printf '%s\n' "$o" | grep '^V|resampler max .*|179/320|179/320$' >/dev/null || fail "asbdiag: live max not verified: $o"
printf '%s\n' "$o" | grep '^V|media volume steps (STREAM_MUSIC Max)|50|50$' >/dev/null || fail "asbdiag: live steps not verified: $o"
o="$(diag "audio_resampler=high
media_vol_steps=30" 15 "" "" "")"
printf '%s\n' "$o" | grep '^NOTE|audio_resampler=high is not live yet (stopband/halflength <ROM default>)' >/dev/null || fail "asbdiag: pending resampler: $o"
printf '%s\n' "$o" | grep '^NOTE|media_vol_steps=30 is not live yet (Android uses 15 steps)' >/dev/null || fail "asbdiag: pending steps: $o"
printf '%s\n' "$o" | grep '^V|' >/dev/null && fail "asbdiag: a pending setting counted as a check: $o"
o="$(diag "audio_resampler=stock
media_vol_steps=30" 16 90 32 30)"
printf '%s\n' "$o" | grep '^NOTE|ro.config.media_vol_steps=30 is set, yet the audio service uses 16 steps' >/dev/null || fail "asbdiag: ignored steps: $o"
printf '%s\n' "$o" | grep '^OFF|resampler quality - audio_resampler=stock, stopband/halflength 90/32|audio_resampler$' >/dev/null || fail "asbdiag: stock resampler: $o"
o="$(diag "audio_resampler=stock
media_vol_steps=stock" 15 "" "" "")"
printf '%s\n' "$o" | grep '^OFF|media volume steps - media_vol_steps=stock, Android uses 15 steps|media_vol_steps$' >/dev/null || fail "asbdiag: stock steps: $o"
echo "PASS audio prop tweaks: stock writes nothing, high/max/30/50 write exactly their props before Android starts, action and asbdiag tell live, pending and ignored apart"
)

t_bt_lifecycle_recorder_contract() (
# Contract: full-day Bluetooth lifecycle telemetry is read-only, bounded, privacy-aware and
# distinguishes literal reconnect evidence from phase/route snapshots.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
COMMON="$ROOT/tools/logkit/_asb_logkit_common.sh"
FULL="$ROOT/tools/logkit/asb_log_full_day.sh"
DOC="$ROOT/docs/log_schemas.md"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL BT lifecycle recorder: $*" >&2; exit 1; }
[ -f "$COMMON" ] || fail "common logkit missing"
[ -f "$FULL" ] || fail "full-day recorder missing"
sh -n "$COMMON" || fail "common shell syntax"
sh -n "$FULL" || fail "full-day shell syntax"

# Source pure helper definitions. No capture is started by sourcing common.
# shellcheck disable=SC1090
. "$COMMON"
LK_OUT_DIR="$TMP"
LK_BT_RECONNECT_EVENTS="$TMP/bt_lifecycle_events.tsv"
LK_BT_RECONNECT_CONTEXT="$TMP/bt_lifecycle_context.tsv"
LK_BT_RECONNECT_SNAPSHOTS="$TMP/bt_lifecycle_snapshots.txt"
LK_BT_RECONNECT_EVENT_COUNT=0
LK_BT_RECONNECT_MAX_EVENTS=3
printf '%s\n' '# epoch<TAB>iso_utc<TAB>event<TAB>source' > "$LK_BT_RECONNECT_EVENTS"

[ "$(lk_bt_lifecycle_kind '1.0 AdapterService: reconnect requested')" = "reconnect_literal" ] || fail "literal reconnect classification"
[ "$(lk_bt_lifecycle_kind '1.0 HeadsetService: disconnectAudio: device AA:BB:CC:DD:EE:FF')" = "hfp_audio_disconnect" ] || fail "HFP audio detach classification"
[ "$(lk_bt_lifecycle_kind '1.0 HeadsetService: connectAudio: device AA:BB:CC:DD:EE:FF')" = "hfp_audio_connect" ] || fail "HFP audio attach classification"
# A Java stack frame or a state query is not an event (fix44 capture: 240 rows from one trace).
[ -z "$(lk_bt_lifecycle_kind "$(printf '1.0 10675 12397 D BluetoothA2dp: \tat android.bluetooth.BluetoothA2dp.getConnectionState(BluetoothA2dp.java:449)')")" ] || fail "stack frame counted as an event"
[ -z "$(lk_bt_lifecycle_kind '1.0 SystemUI: CachedBluetoothDevice.isConnected() true')" ] || fail "connection-state query counted as an event"
[ "$(lk_bt_lifecycle_kind '1.0 A2dpService: connectionStateChanged, state: 2->3')" = "a2dp_profile_disconnect" ] || fail "A2DP profile disconnect classification"
[ "$(lk_bt_lifecycle_kind '1.0 A2dpService: connectionStateChanged, state: 1->2')" = "a2dp_profile_connect" ] || fail "A2DP profile connect classification"
[ "$(lk_bt_lifecycle_kind '1.0 A2dpService: device disconnected')" = "disconnect_generic" ] || fail "generic disconnect classification"
[ "$(lk_bt_lifecycle_kind '1.0 AdapterService: connected state=2')" = "connect_generic" ] || fail "generic connect classification"
[ -z "$(lk_bt_lifecycle_kind 'feature disconnect_hid_channels_serially=true')" ] || fail "V63 static feature false positive"
[ -z "$(lk_bt_lifecycle_kind 'Devices: bt_a2dp(80)')" ] || fail "route snapshot must not become event"
# fix178: the link drop itself, with its HCI reason, and the one-step 2->0 of a lost link.
_acl='1.0 BluetoothRemoteDevices: aclStateChangeCallback: Adapter State: ON Disconnected: AA:BB:CC:DD:EE:FF transportLinkType: 1 hciReason: 8'
[ "$(lk_bt_lifecycle_kind "$_acl")" = acl_disconnect ] || fail "ACL disconnect classification"
[ "$(lk_bt_lifecycle_source "$_acl")" = "ACL reason=8" ] || fail "ACL reason: $(lk_bt_lifecycle_source "$_acl")"
[ "$(lk_bt_lifecycle_source '1.0 BluetoothRemoteDevices: aclStateChangeCallback: Adapter State: ON Disconnected: AA:BB:CC:DD:EE:FF reason=0x13')" = "ACL reason=0x13" ] || fail "hex ACL reason"
[ "$(lk_bt_lifecycle_kind '1.0 BluetoothRemoteDevices: aclStateChangeCallback: Adapter State: ON Connected: AA:BB:CC:DD:EE:FF')" = acl_connect ] || fail "ACL connect classification"
[ "$(lk_bt_lifecycle_kind '1.0 A2dpStateMachine: Connection state AA:BB:CC:DD:EE:FF: CONNECTED->DISCONNECTED')" = a2dp_profile_disconnect ] || fail "A2DP state machine disconnect"
[ "$(lk_bt_lifecycle_kind '1.0 A2dpStateMachine: Connection state AA:BB:CC:DD:EE:FF: CONNECTING->CONNECTED')" = a2dp_profile_connect ] || fail "A2DP state machine connect"
[ "$(lk_bt_lifecycle_kind '1.0 A2dpService: connectionStateChanged, device: AA:BB:CC:DD:EE:FF, state: 2->0')" = a2dp_profile_disconnect ] || fail "A2DP 2->0 lost link"
[ "$(lk_bt_lifecycle_kind '1.0 HeadsetStateMachine: Connection state AA:BB:CC:DD:EE:FF: CONNECTED->DISCONNECTED')" = hfp_profile_disconnect ] || fail "headset profile disconnect"
printf '%s\n' "$(lk_bt_lifecycle_source "$_acl")" | grep 'AA:BB' >/dev/null && fail "an address in the ACL source"
grep -q 'BluetoothRemoteDevices:V A2dpStateMachine:V' "$COMMON" || fail "the recorder does not listen to the link and state-machine tags"
# The report's reason table, on events from a multipoint morning.
printf '1\tx\tacl_disconnect\tACL reason=8\n2\tx\tacl_disconnect\tACL reason=0x13\n3\tx\tacl_disconnect\tACL reason=19\n4\tx\tacl_disconnect\tACL reason=?\n5\tx\ta2dp_profile_connect\tA2DP\n' > "$TMP/ev.tsv"
python3 - "$FULL" "$TMP/acl.awk" <<'P'
import sys
s = open(sys.argv[1], encoding='utf-8').read()
a = s.index("'!/^#/ && $3 == \"acl_disconnect\"") + 1
b = s.index("' \"$_bt_ev\"", a)
open(sys.argv[2], 'w').write(s[a:b])
P
_r="$(awk -F'\t' -f "$TMP/acl.awk" "$TMP/ev.tsv")"
printf '%s\n' "$_r" | grep '^link drops (ACL disconnects): 4 - lost link (timeout): 1, ended by the headset: 2, ended by this phone: 0, other/unknown: 1$' >/dev/null || fail "ACL reason table: $_r"
printf '%s\n' "$_r" | grep 'multipoint headset switching' >/dev/null || fail "no reading of a headset-ended drop: $_r"
# fix178: the audio mode owner as Android 16 prints it (on the line after the heading).
_ad='Audio mode:
- Requested mode = MODE_IN_COMMUNICATION
- Actual mode = MODE_IN_COMMUNICATION
- Mode owner:
   pid: 4437 uid: 10419 mode: MODE_IN_COMMUNICATION package: org.telegram.messenger'
_mo="$(printf '%s\n' "$_ad" | awk '
      /[Mm]ode owner/ { sub(/.*[Mm]ode owner:?[ \t]*/, ""); if ($0 != "") { print; exit } own = 1; next }
      own && NF { sub(/^[ \t]+/, ""); print; exit }')"
[ "$_mo" = 'pid: 4437 uid: 10419 mode: MODE_IN_COMMUNICATION package: org.telegram.messenger' ] || fail "mode owner: '$_mo'"
grep -q "Actual mode =" "$COMMON" || fail "the audio mode is not read from Android 16's line"

# No raw line, BT address, or device name is written. The file is a four-column evidence TSV.
lk_bt_lifecycle_record '1787300000.100 HeadsetService: disconnectAudio: device AA:BB:CC:DD:EE:FF PixelBuds'
lk_bt_lifecycle_record '1787300001.100 A2dpService: connectionStateChanged, device AA:BB:CC:DD:EE:FF, state: 2->3 PixelBuds'
lk_bt_lifecycle_record '1787300002.100 HeadsetService: reconnect requested AA:BB:CC:DD:EE:FF PixelBuds'
[ "$(awk '!/^#/ {n++} END{print n+0}' "$LK_BT_RECONNECT_EVENTS")" = 3 ] || fail "event persistence count"
awk -F'\t' '!/^#/ { if (NF != 4 || $3 !~ /^(hfp_audio_disconnect|a2dp_profile_disconnect|reconnect_literal)$/) exit 1 }' "$LK_BT_RECONNECT_EVENTS" || fail "event TSV shape"
! grep -Eq 'AA:BB:CC:DD:EE:FF|PixelBuds|device ' "$LK_BT_RECONNECT_EVENTS" || fail "raw identifier leaked"

# Reaching the cap stops rather than continually consuming the all-day log stream.
if lk_bt_lifecycle_record '1787300003.100 AdapterService: connected'; then
  fail "event cap should return stop status"
else
  [ "$?" = 2 ] || fail "event cap returned wrong status"
fi
[ "$(awk '!/^#/ {n++} END{print n+0}' "$LK_BT_RECONNECT_EVENTS")" = 3 ] || fail "cap wrote extra event"

# Context is intentionally separate and can be written without device services on host.
LK_BT_RECONNECT_ENABLED=1
LK_AUDIO_PLAY=1
LK_AUDIO_ROUTE=bt
lk_get_prop() { printf '%s' ''; }
dumpsys() { :; }
settings() { :; }
lk_bt_reconnect_snapshot 'phase:audio_bt'
awk -F '\t' '$3=="phase:audio_bt" && $4=="1" && $5=="bt" {ok=1} END{exit !ok}' "$LK_BT_RECONNECT_CONTEXT" || fail "route context missing"

# Full-day capture turns trace on by default; still allowing an explicit opt-out is essential.
grep -Fq ': "${ASB_BT_RECONNECT_TRACE:=1}"' "$FULL" || fail "default lifecycle trace missing"
grep -Fq 'ASB_BT_RECONNECT_TRACE=0' "$FULL" || fail "explicit opt-out documentation missing"
grep -Fq 'bt_lifecycle_events.tsv' "$FULL" || fail "report lacks lifecycle events reference"
grep -Fq 'bt_lifecycle_context.tsv' "$FULL" || fail "report lacks lifecycle context reference"
grep -Fq 'HFP/SCO audio-link detach, not proof that the' "$COMMON" || fail "HFP versus device disconnect boundary missing"
grep -Fq 'a2dp_profile_disconnect' "$FULL" || fail "A2DP summary boundary missing"
grep -Fq 'disconnect_hid_channels_serially' "$COMMON" || fail "V63 false positive exclusion missing"
grep -Fq 'Bluetooth lifecycle recorder' "$DOC" || fail "schema documentation missing"
grep -Fq 'bt_lifecycle_events.tsv' "$DOC" || fail "event schema missing"
grep -Fq 'bt_lifecycle_context.tsv' "$DOC" || fail "context schema missing"

# fix131: one connection logs 0->1, 1->2 and okToConnect - one row, not three. A later
# connection (or a different kind) in between is its own row.
LK_BT_RECONNECT_EVENT_COUNT=0; LK_BT_RECONNECT_MAX_EVENTS=50; LK_BT_LAST_KIND=""; LK_BT_LAST_EPOCH=0
printf '%s\n' '# epoch<TAB>iso_utc<TAB>event<TAB>source' > "$LK_BT_RECONNECT_EVENTS"
lk_bt_lifecycle_record '1787400000.100 A2dpService: connectionStateChanged, state: 0->1'
lk_bt_lifecycle_record '1787400000.200 A2dpService: connectionStateChanged, state: 1->2'
lk_bt_lifecycle_record '1787400001.100 A2dpService: okToConnect: device x'
lk_bt_lifecycle_record '1787400002.100 HeadsetService: connectAudio: device x'
lk_bt_lifecycle_record '1787400090.100 A2dpService: connectionStateChanged, state: 1->2'
[ "$(awk '!/^#/ && $3=="a2dp_profile_connect" {n++} END{print n+0}' "$LK_BT_RECONNECT_EVENTS")" = 2 ] \
  || fail "one A2DP connection counted more than once ($(grep -c a2dp_profile_connect "$LK_BT_RECONNECT_EVENTS"))"
[ "$(awk '!/^#/ && $3=="hfp_audio_connect" {n++} END{print n+0}' "$LK_BT_RECONNECT_EVENTS")" = 1 ] || fail "a different kind was swallowed"

# fix178: device names in the AVRCP volume table are redacted with the addresses (capture
# 30423 carried a headphone model and a car name); the volume and state stay.
_nm="$(printf '      AA:BB:CC:DD:EE:FF : BMW 68311      :   0 : NotConnected\n      AA:BB:CC:DD:EE:01 : OnePlus Bud... : 160 : Connected\n' | lk_bt_redact_addr)"
printf '%s\n' "$_nm" | grep 'BMW\|OnePlus' >/dev/null && fail "a device name survived redaction: $_nm"
printf '%s\n' "$_nm" | grep '^      <BT_ADDR> : <name> :   0 : NotConnected$' >/dev/null || fail "AVRCP row lost its volume/state: $_nm"
printf '%s\n' "$_nm" | grep '<name> : 160 : Connected$' >/dev/null || fail "second AVRCP row: $_nm"
[ "$(printf 'mCodecConfig: {codecName:LHDC}\n' | lk_bt_redact_addr)" = 'mCodecConfig: {codecName:LHDC}' ] || fail "redaction touched a non-AVRCP line"

# fix178: profile drops from the service's own state history, deduplicated across snapshots.
# Device A: a whole-device drop (call profile with it) back in 2 s, then a media-only drop
# (call profile rows on both sides, same state) back after 18 min; device B: asked for on the
# phone. The A2DP history appears in two snapshots and is counted once.
_sn="$TMP/snap_hist.txt"
_hist_a='  === A2dpStateMachine for XX:XX:XX:XX:B8:86 (Active) ===
    StateMachine: name=A2dpStateMachine state=Connected
       rec[0]: time=10-18 20:11:48.302 processed=Connected org=Connected dest=Disconnecting what=101(0x65) STACK_EVENT: x
       rec[1]: time=10-18 20:11:48.310 processed=Disconnecting org=Disconnecting dest=Disconnected what=101(0x65) STACK_EVENT: x
       rec[2]: time=10-18 20:11:49.788 processed=Disconnected org=Disconnected dest=Connecting what=101(0x65) STACK_EVENT: x
       rec[3]: time=10-18 20:11:50.100 processed=Connecting org=Connecting dest=Connected what=101(0x65) STACK_EVENT: x
       rec[4]: time=10-19 12:59:43.736 processed=Connected org=Connected dest=Disconnecting what=101(0x65) STACK_EVENT: x
       rec[5]: time=10-19 13:17:52.865 processed=Disconnected org=Disconnected dest=Connecting what=101(0x65) STACK_EVENT: x
       rec[6]: time=10-19 13:17:53.072 processed=Connecting org=Connecting dest=Connected what=101(0x65) STACK_EVENT: x
  === A2dpStateMachine for XX:XX:XX:XX:9D:9F ===
    StateMachine: name=A2dpStateMachine state=Disconnected
       rec[0]: time=10-19 08:24:08.000 processed=Connected org=Connected dest=Disconnecting what=2(0x2) DISCONNECT: x'
_hist_h='Profile: HeadsetService
    StateMachine: name=HeadsetStateMachine state=Connected
       rec[0]: time=10-18 20:11:48.265 processed=Connected org=Connected dest=Disconnecting what=101(0x65) STACK_EVENT: x
       rec[1]: time=10-19 12:58:00.000 processed=Connected org=Connected dest=<null> what=10(0xa) DEVICE_STATE_CHANGED: x
       rec[2]: time=10-19 13:01:00.000 processed=Connected org=Connected dest=<null> what=10(0xa) DEVICE_STATE_CHANGED: x'
{ echo '===== BLUETOOTH [hourly] 2026-10-19T10:00:00Z ====='; printf '%s\n' "$_hist_a" "$_hist_h"
  echo '===== BLUETOOTH [hourly] 2026-10-19T11:00:00Z ====='; printf '%s\n' "$_hist_a" "$_hist_h"
  echo '===== BLUETOOTH [other] 2026-10-19T11:30:00Z ====='
  echo '    StateMachine: name=BondStateMachine state=Stable'
  echo '       rec[0]: time=10-19 13:00:00.000 processed=Connected org=Connected dest=Disconnected what=101(0x65) x'; } > "$_sn"
_hd="$(lk_bt_history_drops "$_sn")"
printf '%s\n' "$_hd" | grep '^media drops: 3 (stack-reported 2, asked for on the phone 1); whole device (call profile too): 1; media only (call profile kept): 1$' >/dev/null \
  || fail "history drop summary: $_hd"
printf '%s\n' "$_hd" | grep '^  10-18 20:11:48  device A  reported by the Bluetooth stack.*call profile dropped with it; back after 2s$' >/dev/null || fail "whole-device drop row: $_hd"
printf '%s\n' "$_hd" | grep '^  10-19 12:59:43  device A .*call profile stayed connected; back after 18m09s$' >/dev/null || fail "media-only drop row: $_hd"
printf '%s\n' "$_hd" | grep '^  10-19 08:24:08  device B  asked for on this phone; call profile not in the kept history; not back within the kept history$' >/dev/null || fail "phone-requested drop row: $_hd"
printf '%s\n' "$_hd" | grep 'B8:86\|9D:9F' >/dev/null && fail "an address fragment reached the report"
# A state change with no row for it (AudioOn before, Connected after) is a hole, not "stayed".
sed 's/12:58:00.000 processed=Connected org=Connected dest=<null>/12:58:00.000 processed=AudioOn org=AudioOn dest=<null>/' "$_sn" > "$_sn.2"
lk_bt_history_drops "$_sn.2" | grep '12:59:43 .*call profile not in the kept history' >/dev/null || fail "a history hole read as a kept call profile"
[ -z "$(lk_bt_history_drops "$TMP/none.txt")" ] || fail "missing snapshots printed something"
grep -Fq 'lk_bt_history_drops "$LK_OUT_DIR/bt_lifecycle_snapshots.txt"' "$FULL" || fail "full-day report does not read the service history"
# fix178: the network trace's Wi-Fi link - band, signal and speed, never the SSID/BSSID.
_wl="$(printf '%s\n' 'WifiInfo: SSID: "home", BSSID: 11:22:33:44:55:66, Wi-Fi standard: 11be, RSSI: -58, Link speed: 2882Mbps, Tx Link speed: 2882Mbps, Rx Link speed: 1441Mbps, Frequency: 6115MHz' | lk_wifi_link)"
[ "$_wl" = '6115 MHz (6 GHz), RSSI -58 dBm, 2882 Mbps, 11be' ] || fail "wifi link summary: $_wl"
[ -z "$(printf 'BSSID  Frequency  RSSI\n  aa  2412  -40\n' | lk_wifi_link)" ] || fail "a scan table read as the link"
grep -q 'SSID: \[\^,\]\*, BSSID' "$COMMON" && fail "the network trace still asks for the SSID and BSSID"

echo 'PASS Bluetooth lifecycle recorder contract'
)

t_bt_safe_policy_contract() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
APPLY="$ROOT/runtime/asb_apply_managed_props.sh"
REC="$ROOT/tools/logkit/_asb_logkit_common.sh"
AUDIO="$ROOT/runtime/asb_audio_apply.sh"
fail() { echo "FAIL BT safe policy contract: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }
need "$APPLY" 'enable_bt_policy'
need "$APPLY" 'disabled_default'
need "$APPLY" 'bt_policy=$_bt_policy_state'
need "$APPLY" 'resetprop --delete "$_key"'
need "$AUDIO" 'runtime/asb_baseline.sh'
need "$AUDIO" '_asb_setting_put global bluetooth_a2dp_offload_enabled'
need "$AUDIO" '_asb_setting_put global bluetooth_disable_absolute_volume'
need "$AUDIO" '_asb_setting_put secure bluetooth_disable_absolute_volume'
need "$REC" 'LK_BT_RECONNECT_RAW'
need "$REC" 'bt_lifecycle_stack_evidence.tsv'
need "$REC" 'lk_bt_redact_addr'
need "$REC" 'reason/status/transport'
echo 'PASS BT safe policy contract'
)

t_camera_pcm_native_runtime() (
# Runtime (fix141): builds and runs tests/test_camera_pcm_native.c against the production
# asb_metrics.h - the camera guard drops with the screen off, and the PCM playback probe the
# screen-off drain tracker uses tells playback from capture and from "cannot read".
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CCX="${HOST_CC:-${CC:-}}"
[ -n "$CCX" ] || for c in cc gcc clang; do command -v "$c" >/dev/null 2>&1 && { CCX="$c"; break; }; done
[ -n "$CCX" ] || { echo "FAIL camera/pcm native: no host C compiler" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_c_camera_pcm_native > "$T/fx.c"
"$CCX" -D_GNU_SOURCE -std=c11 -O1 -Wno-unused-function -I "$ROOT/src" "$T/fx.c" -lm -o "$T/fx" \
  || { echo "FAIL camera/pcm native: build failed" >&2; exit 1; }
"$T/fx"
)

t_charge_hold_runtime() (
# Runtime (fix148): a charger online at "Not charging" is the charger, not the battery.
#
# CPH2769 capture 13290: OnePlus battery protection parked the level at 80% with the cable
# in for 161 + 48 minutes. The battery status read "Not charging", so the recorder filed both
# stretches as "sleep" - 99% awake, 0 %/h - the kernel's "wired wakelock" held throughout,
# and the report printed "night verdict: valid (226 min)" with no night row to back it. The
# governor read the same status as "on battery". The REAL functions run here on a fake
# power_supply tree, a fake ledger and fake holder blocks.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
C="$ROOT/tools/logkit/_asb_logkit_common.sh"; F="$ROOT/tools/logkit/asb_log_full_day.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL charge hold: $*" >&2; fail=1; }

# --- 1. power state -----------------------------------------------------------------------
P="$T/psy"; mkdir -p "$P/battery" "$P/usb" "$P/wireless"
st() {   # status usb wireless
  printf '%s\n' "$1" > "$P/battery/status"; echo "$2" > "$P/usb/online"; echo "$3" > "$P/wireless/online"
  ASB_LK_PSY="$P" sh -c '. "$0" >/dev/null 2>&1; lk_power_state' "$C"
}
[ "$(st Charging 1 0)" = charging ] || f "Charging"
[ "$(st Full 1 0)" = full ] || f "Full"
[ "$(st Discharging 1 0)" = battery ] || f "Discharging wins over an online flag"
[ "$(st 'Not charging' 1 0)" = held ] || f "Not charging with the cable in: '$(st 'Not charging' 1 0)' (want held)"
[ "$(st 'Not charging' 0 1)" = held ] || f "Not charging on a wireless pad"
[ "$(st 'Not charging' 0 0)" = battery ] || f "Not charging with no supply online"
[ "$(st Unknown 1 0)" = charging ] || f "Unknown status with a supply online (OxygenOS 16)"
[ "$(st Unknown 0 0)" = battery ] || f "Unknown status, nothing online"
[ "$(ASB_LK_PSY="$P" sh -c '. "$0" >/dev/null 2>&1; lk_power_state Charging' "$C")" = charging ] || f "status passed in"

# --- 2. the recorder files it as a charging phase, the battery trace as charging -----------
grep -q 'case "$(lk_power_state "$_cs")" in' "$F" && grep -q '    charging|full|held)' "$F" || f "phase classifier ignores the hold"
sed -n '/^lk_capture_battery_trace_row\|^lk_battery_trace_row/,/^}/p' "$C" | grep 'case "$(lk_power_state)" in' >/dev/null \
  || grep '  case "$(lk_power_state)" in' "$C" >/dev/null || f "battery trace reads the hold as discharging"

# --- 3. night verdict from the battery phases -----------------------------------------------
{ awk '/^lk_night_chain\(\) \{/ { f = 1 } f { print } f && /^}/ { exit }' "$F"
  awk '/^lk_emit_capture_validity\(\) \{/ { f = 1 } f { print } f && /^}/ { exit }' "$F"; } > "$T/v.sh"
grep -q '^lk_emit_capture_validity() {' "$T/v.sh" && grep -q '^lk_night_chain() {' "$T/v.sh" || f "lk_emit_capture_validity or lk_night_chain not found"
mkdir -p "$T/o"
printf 'charging_idle\t1000\t13000\t28\t80\nsleep\t13000\t22660\t80\t80\nidle\t22660\t23200\t80\t79\n' > "$T/o/phase_ledger.tsv"
out="$(LK_OUT_DIR="$T/o" LK_START_EPOCH=$(( $(date +%s) - 30000 )) LK_SCREENOFF_LONGEST_S=13560 sh -c '. "$1"; lk_emit_capture_validity' x "$T/v.sh")"
printf '%s\n' "$out" | grep '^night verdict: unavailable on battery (screen off up to 226 min, but the longest stretch off the charger was 170 min; need >=180 min).$' >/dev/null \
  || f "night on the charger read as valid: $out"
printf 'active\t23200\t30000\t79\t70\nsleep\t30000\t42000\t90\t86\n' >> "$T/o/phase_ledger.tsv"
out="$(LK_OUT_DIR="$T/o" LK_START_EPOCH=$(( $(date +%s) - 30000 )) LK_SCREENOFF_LONGEST_S=13560 sh -c '. "$1"; lk_emit_capture_validity' x "$T/v.sh")"
printf '%s\n' "$out" | grep '^night verdict: valid (longest screen-off stretch on battery 200 min >=180 min).$' >/dev/null || f "a real night not valid: $out"
mkdir -p "$T/n"
printf 'active\t0\t600\t95\t94\nidle\t600\t1800\t94\t94\nidle\t1802\t3200\t94\t93\nsleep\t3202\t11600\t93\t91\n' > "$T/n/phase_ledger.tsv"
out="$(LK_OUT_DIR="$T/n" LK_START_EPOCH=$(( $(date +%s) - 30000 )) LK_SCREENOFF_LONGEST_S=8520 sh -c '. "$1"; lk_emit_capture_validity' x "$T/v.sh")"
printf '%s\n' "$out" | grep '^night verdict: valid (longest screen-off stretch on battery 183 min >=180 min).$' >/dev/null || f "fix167: a night split into idle and sleep phases is not one night: $out"
printf 'active\t0\t600\t95\t94\nidle\t600\t6000\t94\t93\nactive\t6000\t6600\t93\t92\nsleep\t6600\t12000\t92\t91\n' > "$T/n/phase_ledger.tsv"
out="$(LK_OUT_DIR="$T/n" LK_START_EPOCH=$(( $(date +%s) - 30000 )) LK_SCREENOFF_LONGEST_S=5400 sh -c '. "$1"; lk_emit_capture_validity' x "$T/v.sh")"
printf '%s\n' "$out" | grep '^night verdict: unavailable (longest continuous screen-off 90 min; need >=180 min).$' >/dev/null || f "fix167: ten minutes on screen did not split the night: $out"

# --- 4. charging-idle verdict names the kernel holder ---------------------------------------
awk '/^lk_emit_charging_idle_anomaly\(\) \{/ { f = 1 } f { print } f && /^}/ { exit }' "$F" > "$T/a.sh"
mkdir -p "$T/q"
printf 'charging_idle\t1000\t13000\t28\t80\t33\t31\t418\t0\t0\t0\t100\t0\t0\t0\t0\n' > "$T/q/phase_ledger.tsv"
cat > "$T/q/phase_wakeholders.txt" <<'X'
phase=idle awake=60% dur=900s  (time gained inside this phase)
  kernel: +5m 00s  hal_bluetooth_lock
phase=charging_idle awake=100% dur=9000s  (time gained inside this phase; kernel only - batterystats counts no app wakelock on the charger)
  kernel: +149m 30s  wired wakelock
  kernel: +12m 05s  rmnet_ipa%d
phase=charging_idle awake=100% dur=3000s  (time gained inside this phase; kernel only - batterystats counts no app wakelock on the charger)
  kernel: +50m 00s  wired wakelock
X
out="$(LK_OUT_DIR="$T/q" LK_CHG_IDLE_SAMPLES=10 LK_CHG_IDLE_AUDIO_SAMPLES=0 LK_CHG_IDLE_COALESCED=0 sh -c '. "$1"; lk_emit_charging_idle_anomaly' x "$T/a.sh")"
printf '%s\n' "$out" | grep '^  kernel holder on the charger: wired wakelock 199 min$' >/dev/null || f "charger wakelock not summed over the charging phases: $out"
printf '%s\n' "$out" | grep 'hal_bluetooth_lock' >/dev/null && f "an idle-phase holder counted as a charging one: $out"
printf '%s\n' "$out" | grep 'the phone.s own design, nothing an app or ASB holds' >/dev/null || f "charger wakelock not explained: $out"
grep -q 'gap|idle|sleep|charging_idle) lk_wh_kernel_snap' "$F" || f "no kernel snapshot at a charging-idle phase open"

# --- 5. report line, governor, action screen -------------------------------------------------
grep -q 'held, not charging       : %d samples at %s%%' "$F" || f "charging block does not count the hold"
grep -q "else if (st\[0\] == 'D')                 b->charging = 0;" "$ROOT/src/asb_metrics.h" || f "governor still reads Not charging as on battery"
grep -q 'Held)     _bst_l="  ·  $T_HELD" ;;' "$ROOT/action.sh" || f "action screen does not say the charge is paused"
for l in "$ROOT"/runtime/i18n/action_*.sh; do grep -q '^T_HELD=' "$l" || f "T_HELD missing in ${l##*/}"; done

[ "$fail" = 0 ] && echo "PASS charge hold: a paused charge is the charger in the recorder, the night verdict, the governor and the action screen"
exit "$fail"
)

t_doze_keep_list_runtime() (
# Runtime (fix152): the apps picked in the WebUI are kept out of Doze, for real and at once.
#
# Testers liked the trim ("the best tweak against night drain") and asked to choose the
# apps it must leave alone from the WebUI. The old list showed only apps Android still
# exempted, so an app ASB had already trimmed was not there to tick, and a ticked app that
# Android dozes changed nothing. The REAL applier runs on a fake pm / deviceidle whose
# exemption list persists between calls:
#   - a kept app ASB trimmed earlier is given back and no longer recorded as removed;
#   - a kept app Android dozes is made exempt and recorded as ASB's grant;
#   - unticking it withdraws only ASB's grant; trim off or stock withdraws all grants and
#     returns every trimmed app; protected and system apps are never touched;
#   - `list` reports apps, exemptions, records and the rules' protection for the picker;
#   - a hostile line in the keep file never reaches deviceidle.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_doze_apply.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL doze keep list: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/st" "$T/mod/config"
cat > "$T/bin/pm" <<'S'
#!/bin/sh
printf 'package:%s\n' org.telegram.messenger com.example.vpn com.example.game com.azure.authenticator com.example.trimmed
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
[ "$1" = deviceidle ] || exit 0
[ "$2" = whitelist ] || exit 0
case "${3:-}" in
  +*) echo "$3" >> "$WL_LOG"; p="${3#+}"; grep -qx "$p" "$WL" || echo "$p" >> "$WL"; exit 0 ;;
  -*) echo "$3" >> "$WL_LOG"; p="${3#-}"; grep -vx "$p" "$WL" > "$WL.n"; mv "$WL.n" "$WL"; exit 0 ;;
esac
echo 'system-excidle,com.android.phone,1001'
while IFS= read -r p; do echo "user,$p,10$(printf '%s' "$p" | wc -c)"; done < "$WL"
S
cat > "$T/bin/settings" <<'S'
#!/bin/sh
exit 0
S
chmod +x "$T/bin/"*
printf '%s\n' com.example.vpn com.example.game com.azure.authenticator > "$T/wl"
printf '%s\n' com.example.trimmed > "$T/st/doze_whitelist_removed"
printf '%s\n' org.telegram.messenger com.example.trimmed com.example.vpn 'x;touch /tmp/pwn' > "$T/st/doze_whitelist_keep"
printf '%s' 'com.example.vpn' >> "$T/st/doze_whitelist_keep"
conf() { printf 'doze_level=%s\ndoze_trim_whitelist=%s\n' "$1" "$2" > "$T/mod/config/governor.conf"; }
apply() {
  : > "$T/wl.log"
  PATH="$T/bin:$PATH" WL="$T/wl" WL_LOG="$T/wl.log" MODDIR="$T/mod" ASB_DOZE_STATE_DIR="$T/st" \
    sh "$SRC" "$@" </dev/null 2>/dev/null
}
conf aggressive 1
apply > "$T/out"
grep -qx '+org.telegram.messenger' "$T/wl.log" || f "a kept app Android dozes was not made exempt"
grep -qx 'org.telegram.messenger' "$T/st/doze_whitelist_added" || f "ASB's grant was not recorded"
grep -qx '+com.example.trimmed' "$T/wl.log" || f "a kept app ASB had trimmed was not given back"
grep -qx 'com.example.trimmed' "$T/st/doze_whitelist_removed" && f "a returned app is still recorded as removed"
grep -qx 'com.example.trimmed' "$T/st/doze_whitelist_added" && f "an app given back was recorded as ASB's grant"
grep -qx -- '-com.example.game' "$T/wl.log" || f "an ordinary exempt app was not trimmed"
grep -q 'com.example.vpn' "$T/wl.log" && f "a kept app that was already exempt was touched"
grep -q 'authenticator' "$T/wl.log" && f "a protected app was touched"
grep -q 'com.android.phone' "$T/wl.log" && f "a system entry was touched"
grep -q 'pwn\|touch' "$T/wl.log" && f "a hostile keep-file line reached deviceidle"
[ -e /tmp/pwn ] && f "a hostile keep-file line ran"
grep -q 'org.telegram.messenger is kept - ASB made it exempt from Doze' "$T/out" || f "no line says the kept app was made exempt"
apply list > "$T/list"
grep -qx 'trim=1' "$T/list" || f "list: trim state missing"
grep -qx 'A com.azure.authenticator p' "$T/list" || f "list: rule protection not reported"
grep -qx 'A com.example.game -' "$T/list" || f "list: an ordinary app line wrong"
grep -qx 'E org.telegram.messenger' "$T/list" || f "list: current exemptions missing"
grep -qx 'R com.example.game' "$T/list" || f "list: trimmed apps missing"
grep -qx 'G org.telegram.messenger' "$T/list" || f "list: ASB grants missing"
grep -qx 'K com.example.vpn' "$T/list" || f "list: last keep line without a newline lost"
grep -q 'pwn' "$T/list" && f "list: hostile keep line passed through"
grep -q 'com.android.phone' "$T/list" && f "list: a system entry listed as a user app"
[ -s "$T/wl.log" ] && f "list changed the exemption list: $(tr '\n' ' ' < "$T/wl.log")"
printf '%s\n' com.example.trimmed com.example.vpn > "$T/st/doze_whitelist_keep"
apply >/dev/null
grep -qx -- '-org.telegram.messenger' "$T/wl.log" || f "unticking did not withdraw ASB's grant"
grep -qx 'org.telegram.messenger' "$T/st/doze_whitelist_added" && f "a withdrawn grant is still recorded"
grep -qx -- '-com.example.vpn' "$T/wl.log" && f "unticking another app withdrew the user's own exemption"
printf '%s\n' org.telegram.messenger com.example.trimmed com.example.vpn > "$T/st/doze_whitelist_keep"
apply >/dev/null
grep -qx 'org.telegram.messenger' "$T/st/doze_whitelist_added" || f "re-ticking did not grant again"
conf aggressive 0
apply >/dev/null
grep -qx -- '-org.telegram.messenger' "$T/wl.log" || f "trim off did not withdraw ASB's grant"
grep -qx '+com.example.game' "$T/wl.log" || f "trim off did not give back the trimmed app"
[ -e "$T/st/doze_whitelist_added" ] && f "grant record left behind with trim off"
grep -qx 'com.example.vpn' "$T/wl" || f "the user's own exemption lost with trim off"
grep -qx 'com.example.trimmed' "$T/wl" || f "an app returned earlier lost its exemption with trim off"
apply list > "$T/list.off"
grep -qx 'trim=0' "$T/list.off" || f "list: trim off not reported"
conf moderate 1
apply list > "$T/list.mod"
grep -qx 'trim=0' "$T/list.mod" || f "list: trim reported working with Deep Sleep at moderate"
U="$ROOT/uninstall.sh"
grep -q 'done < /data/adb/asb/doze_whitelist_added' "$U" || f "uninstall does not withdraw ASB's grants"
grep -q 'dumpsys deviceidle whitelist "-$_p"' "$U" || f "uninstall grant removal is not a withdrawal"
[ "$fail" = 0 ] && echo "PASS doze keep list: kept apps given back or made exempt at once, grants withdrawn on untick, off and uninstall"
exit "$fail"
)

t_doze_extreme_runtime() (
# Runtime (owner 04.12, experimental tweaks): Deep Sleep = extreme. The REAL applier runs on a
# fake `settings` store:
#   - extreme writes its own constants: 30 s to inactive, a 30 s retry after motion, and a
#     motion check and location step that are short but NOT zero (zero would make the claim
#     "idle while moving" - Android still needs a still phone, so the timings stay honest);
#   - Android's maintenance windows and idle_to are left alone, as on every level;
#   - the whitelist trim runs on extreme as on aggressive; the output line says experimental;
#   - going back to stock deletes the key.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL doze extreme: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/st" "$T/mod/config" "$T/mod/runtime" "$T/set"
cp "$ROOT/runtime/asb_settings.sh" "$T/mod/runtime/"
cat > "$T/bin/settings" <<'S'
#!/bin/sh
k="$SET/$2.$3"
case "$1" in
  get) [ -f "$k" ] && cat "$k" || echo null ;;
  put) printf '%s' "$4" > "$k" ;;
  delete) rm -f "$k" ;;
esac
exit 0
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
printf 'package:%s\n' com.example.chat
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
[ "$1" = deviceidle ] || exit 0
case "${3:-}" in +*|-*) echo "$3" >> "$WL_LOG"; exit 0 ;; esac
echo 'user,com.example.chat,10001'
S
chmod +x "$T/bin/"*
apply() {
  printf 'doze_level=%s\ndoze_trim_whitelist=1\n' "$1" > "$T/mod/config/governor.conf"
  : > "$T/wl.log"
  PATH="$T/bin:$PATH" SET="$T/set" WL_LOG="$T/wl.log" MODDIR="$T/mod" ASB_DOZE_STATE_DIR="$T/st" \
    sh "$ROOT/runtime/asb_doze_apply.sh" </dev/null 2>/dev/null
}
apply extreme > "$T/out"
C="$(cat "$T/set/global.device_idle_constants" 2>/dev/null)"
[ -n "$C" ] || f "extreme wrote no constants"
for kv in inactive_to=30000 motion_inactive_to=30000 light_after_inactive_to=5000; do
  case ",$C," in *",$kv,"*) : ;; *) f "missing $kv in $C" ;; esac
done
for k in sensing_to locating_to idle_after_inactive_to; do
  v="$(printf '%s' ",$C," | sed -n "s/.*,$k=\([0-9]*\),.*/\1/p")"
  [ -n "$v" ] && [ "$v" -gt 0 ] || f "$k is zero or missing - Android would loop or the claim would be false: $C"
done
case ",$C," in *',idle_to='*|*',max_idle_to='*|*',idle_pending_to='*|*',min_time_to_alarm='*) f "extreme touches Android's own windows: $C" ;; esac
grep -q 'extreme (experimental)' "$T/out" || f "the output does not say experimental: $(cat "$T/out")"
grep -q 'even while moving' "$T/out" && f "the output still claims idle while moving"
grep -qx -- '-com.example.chat' "$T/wl.log" || f "the whitelist trim did not run on extreme"
apply aggressive >/dev/null
A="$(cat "$T/set/global.device_idle_constants" 2>/dev/null)"
[ "$A" != "$C" ] || f "extreme is the same as aggressive"
apply stock >/dev/null
[ -e "$T/set/global.device_idle_constants" ] && f "stock left the constants behind"
H="$ROOT/webroot/index.html"
grep -q "opts:\['stock','night','moderate','aggressive','extreme'\], name:'Deep Sleep'" "$H" || f "the Deep Sleep card has no extreme"
for l in "$ROOT"/webroot/i18n/*.json; do
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["cfg"]["doze_level"]["descOpt"]["extreme"]' "$l" 2>/dev/null || f "$(basename "$l") has no extreme description"
done
grep -q 'stock|moderate|aggressive|night|extreme' "$ROOT/runtime/asb_trial.sh" || f "a trial cannot carry extreme"
[ "$fail" = 0 ] && echo "PASS doze extreme: own honest constants, Android's windows untouched, trim runs, stock deletes, card and 13 locales"
exit "$fail"
)

t_app_freezer_runtime() (
# Runtime (owner 04.12, experimental tweaks): Cached Apps Freezer. The REAL system-tweaks
# script runs on a fake `settings` store and a scratch baseline:
#   - on / off write Android's own key (enabled / disabled) and record the original first;
#   - stock puts back what was there before ASB (deletes the key when it was unset);
#   - stock with no record leaves a user's own value alone;
#   - the card, its reboot mode, carry-over on update, ownership and 13 locales exist.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL app freezer: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime" "$T/set" "$T/asb"
cp "$ROOT/runtime/asb_system_tweaks.sh" "$ROOT/runtime/asb_settings.sh" "$ROOT/runtime/asb_baseline.sh" "$T/mod/runtime/"
cat > "$T/bin/settings" <<'S'
#!/bin/sh
k="$SET/$2.$3"
case "$1" in
  get) [ -f "$k" ] && cat "$k" || echo null ;;
  put) printf '%s' "$4" > "$k" ;;
  delete) rm -f "$k" ;;
esac
exit 0
S
chmod +x "$T/bin/settings"
K="$T/set/global.cached_apps_freezer"
run() {
  printf 'app_freezer=%s\nphantom_procs=stock\n' "$1" > "$T/mod/config/governor.conf"
  PATH="$T/bin:$PATH" SET="$T/set" MODDIR="$T/mod" ASB_BASELINE="$T/asb/baseline.txt" \
    ASB_PROFILE_BASELINE="$T/asb/none" ASB_DATA_DIR="$T/asb" \
    sh "$T/mod/runtime/asb_system_tweaks.sh" </dev/null 2>/dev/null
}
run on > "$T/out"
[ "$(cat "$K" 2>/dev/null)" = enabled ] || f "on did not write enabled: $(cat "$K" 2>/dev/null)"
grep -q '^settings|global|cached_apps_freezer|$' "$T/asb/baseline.txt" 2>/dev/null || f "the unset original was not recorded: $(cat "$T/asb/baseline.txt" 2>/dev/null)"
grep -q 'freezer=on' "$T/out" || f "no report line for on"
run off >/dev/null
[ "$(cat "$K" 2>/dev/null)" = disabled ] || f "off did not write disabled"
[ "$(grep -c 'cached_apps_freezer' "$T/asb/baseline.txt")" = 1 ] || f "the original was recorded twice"
run stock > "$T/out"
[ -e "$K" ] && f "stock did not remove a key that was unset before ASB"
grep -q 'freezer=stock(restored)' "$T/out" || f "stock did not report the restore"
rm -rf "$T/asb"; mkdir -p "$T/asb"; printf 'device_default' > "$K"
run on >/dev/null; run stock >/dev/null
[ "$(cat "$K" 2>/dev/null)" = device_default ] || f "stock did not put back the user's earlier value: $(cat "$K" 2>/dev/null)"
rm -rf "$T/asb"; mkdir -p "$T/asb"; printf 'disabled' > "$K"
run stock >/dev/null
[ "$(cat "$K" 2>/dev/null)" = disabled ] || f "stock with no record touched a value ASB never wrote"
H="$ROOT/webroot/index.html"
grep -q "{ key:'app_freezer', type:'seg', def:'stock', stock:'stock', opts:\['stock','on','off'\]" "$H" || f "no card"
grep -q '^  app_freezer:APPLY_REBOOT,$' "$H" || f "the card does not ask for a reboot"
grep -q '^app_freezer=stock$' "$ROOT/config/governor.conf" || f "not shipped as stock"
grep -q '^app_freezer|advanced|webui_sensitive|shell$' "$ROOT/config/key_ownership.tsv" || f "no owner"
[ "$(grep -c ' app_freezer ' "$ROOT/common/install.sh")" -ge 2 ] || f "not carried over on update"
for l in "$ROOT"/webroot/i18n/*.json; do
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["cfg"]["app_freezer"]["descOpt"]["on"]; d["optFor"]["app_freezer"]["off"]; d["wb_freezer"]' "$l" 2>/dev/null || f "$(basename "$l") lacks the freezer strings"
done
grep -q 'app_freezer = $(cfg app_freezer)' "$ROOT/tools/asb_diag.sh" || f "asbdiag does not show the freezer"
grep -q "app_freezer:'app_freeze'" "$H" && grep -q "^  app_freeze: '<rect" "$H" || f "the card has no glyph of its own"
[ "$fail" = 0 ] && echo "PASS app freezer: on/off write Android's key with the original recorded, stock restores or deletes, a value ASB never wrote is left alone; card, reboot, carry-over, owner, 13 locales, asbdiag"
exit "$fail"
)

t_doze_night_keep_runtime() (
# Runtime (fix158): Deep Sleep on night - what Trimmed and the ticked apps do by day.
#
# A tester asked what the picker's labels mean and to check that Trimmed works. With Deep
# Sleep on night the trim runs inside the sleep window only, and outside it every trimmed app
# is given back - correct, but the picker said "trimming works" by day and showed an empty
# Trimmed with no reason. Worse, the same day path withdrew the exemptions ASB had given to
# ticked apps, so a ticked messenger Android did not exempt was exempt at night and dozed by
# day, against what the card promises. The REAL applier runs on a fake pm / deviceidle and a
# fake clock:
#   - in the window the exempt user apps are trimmed and a ticked app gets ASB's exemption;
#   - out of it the trimmed apps come back and the ticked app keeps its exemption;
#   - unticking by day withdraws ASB's exemption; trim off withdraws everything;
#   - `list` says whether the window is open and when it is, for the picker.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_doze_apply.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL doze night keep: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/st" "$T/mod/config"
cat > "$T/bin/pm" <<'S'
#!/bin/sh
printf 'package:%s\n' org.telegram.messenger com.example.vpn com.example.game
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
[ "$1" = deviceidle ] && [ "$2" = whitelist ] || exit 0
case "${3:-}" in
  +*) p="${3#+}"; grep -qx "$p" "$WL" || echo "$p" >> "$WL"; exit 0 ;;
  -*) p="${3#-}"; grep -vx "$p" "$WL" > "$WL.n"; mv "$WL.n" "$WL"; exit 0 ;;
esac
while IFS= read -r p; do echo "user,$p,10001"; done < "$WL"
S
printf '#!/bin/sh\necho "$FAKE_HM"\n' > "$T/bin/date"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/settings"
chmod +x "$T/bin/"*
conf() { printf 'doze_level=%s\ndoze_trim_whitelist=%s\nnight_quiet_auto=0\nnight_quiet_hour_start=23\nnight_quiet_hour_end=6\n' "$1" "$2" > "$T/mod/config/governor.conf"; }
at() { PATH="$T/bin:$PATH" FAKE_HM="$1" WL="$T/wl" MODDIR="$T/mod" ASB_DOZE_STATE_DIR="$T/st" sh "$SRC" ${2:-} </dev/null 2>/dev/null; }
has() { grep -qx "$1" "$T/wl"; }
printf '%s\n' com.example.vpn com.example.game > "$T/wl"
printf '%s\n' org.telegram.messenger > "$T/st/doze_whitelist_keep"
conf night 1
at 02:30 > "$T/o1"
has org.telegram.messenger || f "night: the ticked app was not made exempt"
has com.example.game && f "night: an exempt user app was not trimmed"
grep -qx com.example.game "$T/st/doze_whitelist_removed" 2>/dev/null || f "night: the trim was not recorded"
at 02:40 list > "$T/l1"
grep -qx 'window=1' "$T/l1" || f "list at night: window not open"
grep -qx 'R com.example.game' "$T/l1" || f "list at night: Trimmed empty"
at 14:00 > "$T/o2"
has com.example.game || f "day: a trimmed app was not given back"
has com.example.vpn || f "day: a trimmed app was not given back"
has org.telegram.messenger || f "day: the ticked app lost the exemption ASB gave it"
grep -qx org.telegram.messenger "$T/st/doze_whitelist_added" 2>/dev/null || f "day: ASB's grant record lost"
[ -s "$T/st/doze_whitelist_removed" ] && f "day: trimmed apps still recorded"
grep -q 'ticked apps keep their exemption' "$T/o2" || f "day: no line says the ticked apps keep their exemption"
at 14:10 list > "$T/l2"
grep -qx 'trim=1' "$T/l2" || f "list by day: trim switch state lost"
grep -qx 'window=0' "$T/l2" || f "list by day: window reported open"
grep -qx 'night=23:00-06:00' "$T/l2" || f "list by day: no sleep window"
grep -q '^R ' "$T/l2" && f "list by day: Trimmed not empty"
grep -qx 'G org.telegram.messenger' "$T/l2" || f "list by day: ASB's grant missing"
at 23:30 >/dev/null
has com.example.game && f "next night: not trimmed again"
has org.telegram.messenger || f "next night: the ticked app lost its exemption"
at 12:00 >/dev/null
: > "$T/st/doze_whitelist_keep"
at 12:30 >/dev/null
has org.telegram.messenger && f "unticked by day: ASB's exemption not withdrawn"
grep -qx org.telegram.messenger "$T/st/doze_whitelist_added" 2>/dev/null && f "unticked by day: grant still recorded"
has com.example.game || f "unticked by day: an app Android exempted was touched"
printf '%s\n' org.telegram.messenger > "$T/st/doze_whitelist_keep"
at 13:00 >/dev/null
has org.telegram.messenger || f "ticked by day: not made exempt"
conf night 0
at 13:30 >/dev/null
has org.telegram.messenger && f "trim off: ASB's exemption kept"
[ -e "$T/st/doze_whitelist_added" ] && f "trim off: grant record left behind"
conf aggressive 1
at 14:00 list > "$T/l3"
grep -q '^window=' "$T/l3" && f "aggressive: a sleep window reported"
grep -qx 'trim=1' "$T/l3" || f "aggressive: trim not reported"
[ "$fail" = 0 ] && echo "PASS doze night keep: trimmed apps back by day, ticked apps exempt day and night, the picker told when the window opens"
exit "$fail"
)

t_doze_whitelist_trim_runtime() (
# Runtime (fix88): doze exemption trimming matches whole package names, keeps wearable /
# caller-ID / authenticator apps, and gives back what an earlier run took wrongly.
# OP15 /data/adb/asb: the system Gboard was trimmed because a third-party fork is called
# dev.jason.com.google.android.inputmethod.latin; the Galaxy Watch plugin and Truecaller too.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL doze trim: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/st" "$T/mod/config"
printf 'doze_level=aggressive\ndoze_trim_whitelist=1\n' > "$T/mod/config/governor.conf"
cat > "$T/bin/pm" <<'S'
#!/bin/sh
printf 'package:%s\n' dev.jason.com.google.android.inputmethod.latin com.samsung.wearable.watch7plugin com.truecaller com.facebook.katana com.example.chat
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
[ "$1" = deviceidle ] || exit 0
case "$3" in
  +*|-*) echo "$3" >> "$WL_LOG"; exit 0 ;;
esac
printf 'user,%s,10001\n' com.google.android.inputmethod.latin dev.jason.com.google.android.inputmethod.latin com.samsung.wearable.watch7plugin com.truecaller com.facebook.katana com.example.chat
S
chmod +x "$T/bin/"*
printf '%s\n' com.google.android.inputmethod.latin com.samsung.wearable.watch7plugin com.facebook.katana > "$T/st/doze_whitelist_removed"
PATH="$T/bin:$PATH" WL_LOG="$T/wl.log" MODDIR="$T/mod" ASB_DOZE_STATE_DIR="$T/st" \
  sh "$ROOT/runtime/asb_doze_apply.sh" >/dev/null 2>&1 </dev/null
grep -qx '+com.google.android.inputmethod.latin' "$T/wl.log" || f "system Gboard not given back"
grep -qx '+com.samsung.wearable.watch7plugin' "$T/wl.log" || f "watch plugin not given back"
grep -qx -- '-com.google.android.inputmethod.latin' "$T/wl.log" && f "system Gboard trimmed (substring match)"
grep -qx -- '-com.truecaller' "$T/wl.log" && f "caller ID trimmed"
grep -qx -- '-com.samsung.wearable.watch7plugin' "$T/wl.log" && f "watch plugin trimmed"
grep -qx -- '-com.example.chat' "$T/wl.log" || f "an ordinary user app was not trimmed"
grep -qx 'com.facebook.katana' "$T/st/doze_whitelist_removed" || f "a still-valid record was dropped"
grep -qx 'com.google.android.inputmethod.latin' "$T/st/doze_whitelist_removed" && f "returned app still recorded as removed"
[ "$fail" = 0 ] && echo "PASS doze whitelist trim is exact and keeps companions"
exit "$fail"
)

t_drain_meter_no_subshell_reads_runtime() (
# R2 audit (3.3): the meter publishes every 30 s with the screen on, and each publish read 75
# values through "$(dm_get ...)" - a subshell each (about 147 forks per publish, measured with
# strace). Values are read with eval into variables now; the table is byte-identical to the
# subshell version for every profile and field, including unset ones.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
M="$ROOT/runtime/asb_drain_meter.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL drain meter reads: $*" >&2; fail=1; }
awk '/^dm_table\(\)|^dm_add_on\(\)|^dm_add_off\(\)/ { on = 1 } on && /^}/ { on = 0 } on && /\$\(dm_get/ { bad = 1 } END { exit bad }' "$M" \
  || f 'dm_table / dm_add_on / dm_add_off still read values through $(dm_get ...) subshells'
ASB_DM_DIR="$T/asb"; ASB_DM_LIVE="$T/live"; ASB_DM_BL="$T/bl"; ASB_DM_PS="$T/ps"
export ASB_DM_DIR ASB_DM_LIVE ASB_DM_BL ASB_DM_PS
. "$M"
dm_load
t=1000; pct=80; i=0
while [ $i -lt 30 ]; do i=$((i + 1)); t=$((t + 30)); [ $i = 12 ] && pct=79; [ $i = 28 ] && pct=78; dm_step "$t" "$pct" 0 1 smart 0; done
t=$((t + 30)); dm_step "$t" 78 0 0 battery 0; t=$((t + 7200)); dm_step "$t" 77 0 0 battery 0
dm_set stock night_last 123
ref() { for _p in $DM_PROFILES; do
  printf '%s %s %s %s %s %s %s %s %s %s %s %s %s %s %s\n' "$_p" "$(dm_get "$_p" on_s)" "$(dm_get "$_p" on_x)" \
    "$(dm_get "$_p" off_s)" "$(dm_get "$_p" off_x)" "$(dm_get "$_p" off_n)" "$(dm_get "$_p" off_last)" "$(dm_get "$_p" off_last_s)" \
    "$(dm_get "$_p" off_last_at)" "$(dm_get "$_p" on_last)" "$(dm_get "$_p" on_last_s)" "$(dm_get "$_p" on_last_at)" \
    "$(dm_get "$_p" night_last)" "$(dm_get "$_p" night_last_s)" "$(dm_get "$_p" night_last_at)"; done; }
[ "$(dm_table)" = "$(ref)" ] || f "table differs: $(dm_table | head -2) vs $(ref | head -2)"
[ "$(dm_get smart on_s)" -gt 0 ] && [ "$(dm_get smart on_x)" = 200 ] || f "screen-on accumulation changed: $(dm_get smart on_s) $(dm_get smart on_x)"
[ "$fail" = 0 ] || exit 1
echo 'PASS drain meter reads: no subshell per value in the publish path, table byte-identical to the subshell reads'
)

t_drain_meter_runtime() (
# Runtime (fix161, status fix165): one drain measurement for every profile, Stock included,
# kept per profile. fix165: the OP15 battery status reads "Unknown" in every state, and the
# meter took anything but "Discharging" for a charger - in the fix163 capture it measured
# nothing in seven hours. A charger is now a Charging/Full status or a supply online, as the
# governor and the log kit read it.
#
# Asked for: the Monitor's screen-on and screen-off drain on every profile, Stock too, so the
# profiles can be compared. Screen-on drain was only counted inside the Smart tick, and Stock
# runs no governor at all. The REAL runtime/asb_drain_meter.sh is sourced and its step function
# driven through a day: screen-on use, a night, music with the screen off, charging, a gap in
# sampling, a profile switch, the file round trip, and the screen read from the backlight when
# Android's display state is not there.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
M="$ROOT/runtime/asb_drain_meter.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL drain meter: $*" >&2; fail=1; }
grep -q 'sh "$MODDIR/runtime/asb_drain_meter.sh" run' "$ROOT/service.sh" || f "service.sh does not start the meter"
_svc_line="$(grep -n 'runtime/asb_drain_meter.sh" run' "$ROOT/service.sh" | cut -d: -f1)"
awk -v L="$_svc_line" 'NR < L && /^if \[ "\$\{ASB_STOCK_PROFILE:-0\}" != "1" \]; then$/ { open = 1 } NR < L && open && /^fi$/ { open = 0 } END { exit open }' "$ROOT/service.sh" \
  || f "the meter is started inside a non-Stock branch"
grep -q '"runtime/asb_drain_meter.sh"' "$ROOT/.github/workflows/build-test.yml" || f "CI does not require the meter"

ASB_DM_DIR="$T/asb"; ASB_DM_LIVE="$T/live"; ASB_DM_BL="$T/bl"; ASB_DM_PS="$T/ps"
export ASB_DM_DIR ASB_DM_LIVE ASB_DM_BL ASB_DM_PS
. "$M"
dm_load
rate_on() { _s="$(dm_get "$1" on_s)"; _x="$(dm_get "$1" on_x)"; [ "$_s" -ge 600 ] && [ "$_x" -gt 0 ] && echo $((_x * 360 / _s)) || echo 0; }
rate_off() { _s="$(dm_get "$1" off_s)"; _x="$(dm_get "$1" off_x)"; [ "$(dm_get "$1" off_n)" -ge 1 ] && [ "$_s" -gt 0 ] && echo $((_x * 3600 / _s)) || echo 0; }

t=1000; pct=80
i=0; while [ $i -lt 40 ]; do
  i=$((i + 1)); t=$((t + 30))
  [ $i = 10 ] && pct=79; [ $i = 25 ] && pct=78; [ $i = 40 ] && pct=77
  dm_step "$t" "$pct" 0 1 smart 0
done
[ "$(dm_get smart on_s)" = 1170 ] || f "screen-on seconds: $(dm_get smart on_s), want 1170"
[ "$(rate_on smart)" = 92 ] || f "screen-on rate x10: $(rate_on smart), want 92 (3% in 19.5 min)"
# The screen coming back on ends a night once it stays on past a glance (fix178): five samples,
# two minutes.
wake() { _wk=0; while [ $_wk -lt 5 ]; do _wk=$((_wk + 1)); t=$((t + 30)); dm_step "$t" "$1" 0 1 smart 0; done; }
t=$((t + 30)); dm_step "$t" 77 0 0 smart 0
t=$((t + 7200)); dm_step "$t" 76 0 0 smart 0
t=$((t + 30)); dm_step "$t" 76 0 1 smart 0
[ "$(dm_get smart off_n)" = 0 ] || f "the night was closed by the first screen-on sample - a glance would end it"
t=$((t + 120)); dm_step "$t" 76 0 1 smart 0
[ "$(dm_get smart off_n)" = 1 ] || f "a 2 h night was not counted"
[ "$(rate_off smart)" = 49 ] || f "screen-off rate x100: $(rate_off smart), want 49 (1% in 2 h 0.5 min)"
t=$((t + 90)); dm_step "$t" 76 0 1 smart 0
# A glance in the night - the time checked for a minute - keeps one window (fix178).
t=$((t + 30)); dm_step "$t" 76 0 0 smart 0
t=$((t + 2400)); dm_step "$t" 76 0 0 smart 0
t=$((t + 30)); dm_step "$t" 76 0 1 smart 0
t=$((t + 30)); dm_step "$t" 76 0 1 smart 0
t=$((t + 30)); dm_step "$t" 76 0 0 smart 0
t=$((t + 2400)); dm_step "$t" 75 0 0 smart 0
wake 75
[ "$(dm_get smart off_n)" = 2 ] || f "a glance split the night into two windows under the hour (off_n=$(dm_get smart off_n))"
[ "$(dm_get smart off_s)" = 12150 ] || f "the glanced night: off_s=$(dm_get smart off_s), want 12150"
# Sustained playback drops the window; a short sound must not (fix253).
t=$((t + 30)); dm_step "$t" 75 0 0 smart 0
i=0; while [ $i -lt 12 ]; do i=$((i + 1)); t=$((t + 60)); dm_step "$t" 75 0 0 smart 1; done
t=$((t + 5000)); dm_step "$t" 74 0 0 smart 0
wake 74
[ "$(dm_get smart off_n)" = 2 ] || f "a screen-off stretch with music was counted"
# A notification, including two consecutive audio samples, is not sustained playback. Before
# fix253 those two samples discarded this entire night and left the previous rate on Monitor.
t=$((t + 30)); dm_step "$t" 74 0 0 smart 1
t=$((t + 60)); dm_step "$t" 74 0 0 smart 1
t=$((t + 60)); dm_step "$t" 74 0 0 smart 0
t=$((t + 5000)); dm_step "$t" 73 0 0 smart 0
wake 73
[ "$(dm_get smart off_n)" = 3 ] || f "a single sound threw the night away"
t=$((t + 30)); dm_step "$t" 73 0 0 smart 0
t=$((t + 1800)); dm_step "$t" 73 0 0 smart 0
wake 73
[ "$(dm_get smart off_n)" = 3 ] || f "a 30 min screen-off stretch was counted"
_before="$(dm_get smart on_s)"
t=$((t + 30)); dm_step "$t" 74 1 1 smart 0
t=$((t + 30)); dm_step "$t" 75 1 1 smart 0
t=$((t + 30)); dm_step "$t" 75 0 1 smart 0
[ "$(dm_get smart on_s)" = "$_before" ] || f "charging time was counted as screen-on drain"
t=$((t + 30)); dm_step "$t" 75 0 0 smart 0
t=$((t + 3000)); dm_step "$t" 80 1 0 smart 0
t=$((t + 3000)); dm_step "$t" 80 0 1 smart 0
[ "$(dm_get smart off_n)" = 3 ] || f "a night with the charger was counted"
_before="$(dm_get smart on_s)"
t=$((t + 600)); dm_step "$t" 79 0 1 smart 0
[ "$(dm_get smart on_s)" = "$_before" ] || f "a 10 min gap between samples was counted as screen time"
t=$((t + 30)); dm_step "$t" 79 0 1 stock 0
i=0; while [ $i -lt 30 ]; do i=$((i + 1)); t=$((t + 30)); [ $i = 15 ] && dm_step "$t" 78 0 1 stock 0 || dm_step "$t" 79 0 1 stock 0; done
[ "$(dm_get stock on_s)" -gt 0 ] || f "Stock got no screen-on time"
[ "$(dm_get smart on_s)" = "$_before" ] || f "Stock time was booked to Smart"
dm_step "$((t + 30))" 79 0 1 none 0
[ -z "$dm_prof" ] || f "an unknown profile was measured"
# fix189: the windows that did not count, and why - the music night, the 30 minutes, the night
# that ended on the charger.
[ "$dm_rej_media $dm_rej_short $dm_rej_charge" = "1 1 1" ] || f "rejections: media=$dm_rej_media short=$dm_rej_short charge=$dm_rej_charge, want 1 1 1"
dm_flush "$t"
awk '$1 == "smart" && NF == 15 && $2 == 1770 && $3 == 300 && $4 == 17300 && $5 == 300 && $6 == 3 && $7 == 69 && $8 == 5150 && $9 > 0 && $10 == 300 && $11 == 1170 && $12 > 0 { ok=1 } END { exit !ok }' "$T/asb/drain_meter" \
  || f "file line for smart, including latest window: $(grep '^smart' "$T/asb/drain_meter")"
grep -qx '1 1 1 smart:charge:50' "$T/asb/drain_meter.rej" || f "rejections not kept: $(cat "$T/asb/drain_meter.rej" 2>/dev/null)"
dm_rej_media=0; dm_load; [ "$dm_rej_media" = 1 ] || f "rejections not read back"
printf '%s\n' 'smart 99 x 1 1 1' 'bogus 1 1 1 1 1' >> "$T/asb/drain_meter"
dm_load
[ "$(dm_get smart on_s)" = 1770 ] && [ "$(dm_get stock on_s)" -gt 0 ] || f "file round trip lost values"
dm_set balanced on_s 14390; dm_set balanced on_x 2000; dm_prof=balanced; dm_add_on 30 1
[ "$(dm_get balanced on_s)" = 7210 ] && [ "$(dm_get balanced on_x)" = 1050 ] || f "screen-on window not halved past 4 h: $(dm_get balanced on_s)/$(dm_get balanced on_x)"
dm_publish
grep -q '^current balanced$' "$T/live" || f "live file does not name the profile"
mkdir -p "$T/bl/panel0-backlight"; echo 0 > "$T/bl/panel0-backlight/brightness"
dm_screen && f "a dark backlight read as screen on"
echo 412 > "$T/bl/panel0-backlight/brightness"
dm_screen || f "a lit backlight read as screen off"
mkdir -p "$T/ps" "$T/psy/usb"; DM_PSY="$T/psy"; echo 0 > "$T/psy/usb/online"
echo Discharging > "$T/ps/status"; dm_charging && f "Discharging read as charging"
echo Charging > "$T/ps/status"; dm_charging || f "Charging not seen"
echo Unknown > "$T/ps/status"; dm_charging && f "the OP15's Unknown status read as charging with no charger online - the meter never measured"
echo 1 > "$T/psy/usb/online"; dm_charging || f "Unknown status with a charger online read as discharging"
echo "Not charging" > "$T/ps/status"; dm_charging || f "a plugged-in held battery counted as discharging"
echo 0 > "$T/psy/usb/online"; dm_charging && f "Not charging with no charger online read as charging"
L="$T/loop"; mkdir -p "$L/bin" "$L/ps" "$L/psy/usb" "$L/bl/panel0-backlight"
echo Unknown > "$L/ps/status"; echo 80 > "$L/ps/capacity"; echo 0 > "$L/psy/usb/online"; echo 300 > "$L/bl/panel0-backlight/brightness"
echo smart > "$L/profile"; echo 1000 > "$L/clock"
printf '#!/bin/sh\nn=$(cat "%s"); n=$((n + 30)); echo $n > "%s"; echo $n\n' "$L/clock" "$L/clock" > "$L/bin/date"
printf '#!/bin/sh\nexec /bin/sleep 0.05\n' > "$L/bin/sleep"
printf '#!/bin/sh\necho 2\n' > "$L/bin/getprop"
chmod +x "$L/bin/date" "$L/bin/sleep" "$L/bin/getprop"
( PATH="$L/bin:$PATH" ASB_DM_DIR="$L/d" ASB_DM_LIVE="$L/live" ASB_DM_PS="$L/ps" ASB_DM_PSY="$L/psy" ASB_DM_BL="$L/bl" \
    ASB_DM_PROFILE="$L/profile" exec sh "$M" run ) >/dev/null 2>&1 &
_lp=$!
_w=0; _on=0
while [ "$_w" -lt 100 ]; do
  _on="$(awk '$1 == "smart" { print $2 }' "$L/live" 2>/dev/null)"
  [ "${_on:-0}" -ge 120 ] 2>/dev/null && break
  /bin/sleep 0.05; _w=$((_w + 1))
done
kill "$_lp" 2>/dev/null; wait "$_lp" 2>/dev/null
[ "${_on:-0}" -ge 120 ] 2>/dev/null || f "the real loop measured no screen-on time with the OP15's Unknown status (smart on_s=${_on:-none})"
[ -s "$L/d/drain_meter" ] || f "the real loop never saved its table"
# fix178: the audio-thread probe is started afresh at each screen-off. The REAL probe and the
# REAL lines of the loop run on a fake audioserver whose output thread ran during screen-on use.
A="$T/aud"; mkdir -p "$A/proc/500/task/501" "$A/noasound"
echo audioserver > "$A/proc/500/comm"; echo AudioOut_D > "$A/proc/500/task/501/comm"
echo "1 2 100" > "$A/proc/500/task/501/schedstat"
sed -n '/^    _lm=0$/,/^    fi$/p' "$M" > "$A/probe.sh"
grep -q '_aa_prev=""' "$A/probe.sh" || f "the loop does not restart the audio probe at screen-off"
( ASB_AUDIO_ASOUND="$A/noasound"; ASB_AUDIO_PROC="$A/proc"; export ASB_AUDIO_ASOUND ASB_AUDIO_PROC
  . "$ROOT/runtime/asb_audio_activity.sh"
  _ls=0; dm_prev_scr=0
  . "$A/probe.sh"                                    # screen off: baseline
  echo "1 2 400" > "$A/proc/500/task/501/schedstat"  # the screen comes on: a video plays
  dm_prev_scr=1; _ls=0
  . "$A/probe.sh"                                    # first sample after screen-off
  [ "$_lm" = 0 ] || { echo "screen-on audio counted as screen-off playback" >&2; exit 1; }
  echo "1 2 430" > "$A/proc/500/task/501/schedstat"
  dm_prev_scr=0
  . "$A/probe.sh"
  [ "$_lm" = 1 ] || { echo "playback with the screen off not seen" >&2; exit 1; }
) || f "audio probe across a screen-on period"
# fix248: screen-on and screen-off time since boot for the Uptime popup. A sample interval
# that started with the screen on counts as on when it is short; a long one (the phone slept
# after the screen went off between two samples) gives the first 30 s to the screen and the
# rest to the dark. The counters survive a meter restart on the same boot and start over on a
# new one.
( B="$T/boot"; mkdir -p "$B"
  ASB_DM_BOOT="$B/meter.boot"; ASB_DM_BOOTID="$B/boot_id"; export ASB_DM_BOOT ASB_DM_BOOTID
  echo "ab12cd34-0000-1111-2222-333344445555" > "$ASB_DM_BOOTID"
  . "$M"
  dm_boot_load
  [ "$dm_b_id" = "ab12cd340000" ] || { echo "boot id read as '$dm_b_id'" >&2; exit 1; }
  dm_boot_step 1000 1; dm_boot_step 1030 1; dm_boot_step 1060 1
  dm_boot_step 1090 0; dm_boot_step 4690 0
  dm_boot_step 4720 1; dm_boot_step 8320 1
  read -r _i _on _off _onx _last _lasts _lastat < "$ASB_DM_BOOT"
  [ "$_on" = 120 ] || { echo "screen-on seconds $_on, want 120 (90 + 30 of a long gap)" >&2; exit 1; }
  [ "$_off" = 7200 ] || { echo "screen-off seconds $_off, want 7200 (3600 + 30 + 3570)" >&2; exit 1; }
  dm_boot_load
  [ "$dm_b_on" = 120 ] && [ "$dm_b_off" = 7200 ] || { echo "a meter restart lost the counters ($dm_b_on/$dm_b_off)" >&2; exit 1; }
  [ -z "$dm_b_ts" ] || { echo "a restart kept the previous sample time" >&2; exit 1; }
  dm_boot_step 9000 1; dm_boot_step 9030 1
  read -r _i _on _off _onx _last _lasts _lastat < "$ASB_DM_BOOT"
  [ "$_on" = 150 ] || { echo "after a restart the gap to the first sample was counted ($_on)" >&2; exit 1; }
  echo "ffee0011-0000-1111-2222-333344445555" > "$ASB_DM_BOOTID"
  dm_boot_load
  [ "$dm_b_on" = 0 ] && [ "$dm_b_off" = 0 ] || { echo "a new boot kept the old counters ($dm_b_on/$dm_b_off)" >&2; exit 1; }
  dm_boot_step 100 0; dm_boot_step 160 0
  read -r _i _on _off _onx _last _lasts _lastat < "$ASB_DM_BOOT"
  [ "$_i" = "ffee00110000" ] && [ "$_on" = 0 ] && [ "$_off" = 60 ] || { echo "new boot file: $_i $_on $_off" >&2; exit 1; }
) || f "screen time since boot"
# buildfix21: per-profile latest screen-on and night history must not borrow another profile's data.
( N="$T/night"; mkdir -p "$N"
  ASB_DM_DIR="$N"; export ASB_DM_DIR; . "$M"; dm_load
  dm_prof=balanced; dm_add_off 14400 2 1763661600   # 2026-11-20 18:00 UTC: local-time dependent, not assumed night
  _night_at="$(date -d '2026-11-20 07:00:00' +%s)"
  dm_add_off 14400 2 "$_night_at"
  dm_prof=smart; dm_add_off 10800 0 "$((_night_at + 86400))"
  dm_flush "$_night_at"; dm_load
  [ "$(dm_get balanced night_last)" = 50 ] && [ "$(dm_get balanced night_last_s)" = 14400 ] || { echo "balanced night missing" >&2; exit 1; }
  [ "$(dm_get smart night_last)" = 0 ] && [ "$(dm_get smart night_last_s)" = 10800 ] || { echo "smart zero-step night missing" >&2; exit 1; }
  [ "$(dm_get stock night_last_s)" = 0 ] || { echo "stock borrowed another profile's night" >&2; exit 1; }
) || f "per-profile night history"
( B="$T/soc"; mkdir -p "$B"
  ASB_DM_BOOT="$B/meter.boot"; ASB_DM_BOOTID="$B/boot_id"; export ASB_DM_BOOT ASB_DM_BOOTID
  echo "aa11bb22-0000-1111-2222-333344445555" > "$ASB_DM_BOOTID"; . "$M"; dm_boot_load
  dm_boot_step 1000 1 90 0; dm_boot_step 1030 1 89 0; dm_boot_step 1060 1 89 0
  [ "$dm_b_onx" = 100 ] || { echo "valid SOC step not counted: $dm_b_onx" >&2; exit 1; }
  dm_boot_step 4060 1 88 0
  [ "$dm_b_onx" = 100 ] || { echo "long-gap SOC drop inflated screen-on rate: $dm_b_onx" >&2; exit 1; }
) || f "since-boot SOC evidence gate"
# buildfix44: charging time is not screen-on drain time, and the active profile gets its own
# this-boot accumulator that restarts on a profile switch and survives a meter restart.
( B="$T/socp"; mkdir -p "$B"
  ASB_DM_BOOT="$B/meter.boot"; ASB_DM_BOOTID="$B/boot_id"; export ASB_DM_BOOT ASB_DM_BOOTID
  echo "cc11dd22-0000-1111-2222-333344445555" > "$ASB_DM_BOOTID"; . "$M"; dm_boot_load
  dm_boot_step 1000 1 90 0 smart; dm_boot_step 1030 1 89 0 smart; dm_boot_step 1060 1 89 1 smart
  dm_boot_step 1090 1 90 1 smart; dm_boot_step 1120 1 90 0 smart; dm_boot_step 1150 1 89 0 smart
  read -r _i _on _off _onx _l1 _l2 _l3 _don _pon _ponx _pprof _psince < "$ASB_DM_BOOT"
  [ "$_on" = 150 ] && [ "$_onx" = 200 ] && [ "$_don" = 60 ] || { echo "charging counted as drain time: on=$_on onx=$_onx don=$_don" >&2; exit 1; }
  [ "$_pon" = 60 ] && [ "$_ponx" = 200 ] && [ "$_pprof" = smart ] && [ "$_psince" = 1000 ] || { echo "profile accumulator: $_pon $_ponx $_pprof $_psince" >&2; exit 1; }
  dm_boot_step 1180 1 89 0 battery; dm_boot_step 1210 1 88 0 battery
  read -r _i _on _off _onx _l1 _l2 _l3 _don _pon _ponx _pprof _psince < "$ASB_DM_BOOT"
  [ "$_pon" = 30 ] && [ "$_ponx" = 100 ] && [ "$_pprof" = battery ] && [ "$_psince" = 1180 ] || { echo "switch did not restart: $_pon $_ponx $_pprof $_psince" >&2; exit 1; }
  [ "$_don" = 120 ] && [ "$_onx" = 300 ] || { echo "phone-wide figure lost a step: $_don $_onx" >&2; exit 1; }
  dm_boot_load
  [ "$dm_bp_on" = 30 ] && [ "$dm_bp_prof" = battery ] && [ "$dm_b_don" = 120 ] || { echo "restart lost the profile accumulator" >&2; exit 1; }
  printf 'cc11dd220000 10 0 0 0 0 0\n' > "$ASB_DM_BOOT"; dm_boot_load
  [ "$dm_b_on" = 10 ] && [ "$dm_b_don" = 0 ] && [ "$dm_bp_prof" = - ] || { echo "seven-field file misread" >&2; exit 1; }
) || f "since-boot charging and profile scope"
# A screen-on session that saw no battery-level step (unplugged at a held 100 %, or a short quiet
# one) is no measurement: it must not replace the last session that had one.
( D="$T/nostep"; mkdir -p "$D"; ASB_DM_DIR="$D"; ASB_DM_LIVE="$D/live"; export ASB_DM_DIR ASB_DM_LIVE
  . "$M"; dm_load
  t=5000; dm_step $t 90 0 1 smart 0
  i=0; while [ $i -lt 40 ]; do i=$((i + 1)); t=$((t + 30)); p=90; [ $i -ge 20 ] && p=89; [ $i -ge 40 ] && p=88; dm_step $t $p 0 1 smart 0; done
  t=$((t + 30)); dm_step $t 88 0 0 smart 0
  [ "$(dm_get smart on_last)" = 200 ] && [ "$(dm_get smart on_last_s)" = 1200 ] || { echo "measured session: $(dm_get smart on_last) $(dm_get smart on_last_s)" >&2; exit 1; }
  t=$((t + 30)); dm_step $t 100 1 1 smart 0
  t=$((t + 30)); dm_step $t 100 0 1 smart 0
  i=0; while [ $i -lt 22 ]; do i=$((i + 1)); t=$((t + 30)); dm_step $t 100 0 1 smart 0; done
  t=$((t + 30)); dm_step $t 100 0 0 smart 0
  [ "$(dm_get smart on_last)" = 200 ] && [ "$(dm_get smart on_last_s)" = 1200 ] || { echo "a zero-step session replaced the measured one: $(dm_get smart on_last) $(dm_get smart on_last_s)" >&2; exit 1; }
) || f "zero-step screen-on session kept out of on_last"
grep -q '"lvi_scr_on_time"' "$ROOT/webroot/i18n/en.json" || f "the Uptime popup does not name the screen-on time"
H="$ROOT/webroot/index.html"
grep -q "function lvMeterParse(text)" "$H" || f "the Monitor does not read the meter"
grep -q "const isCharging = batteryStatus !== 'discharging' && (batteryStatus === 'charging' || batteryStatus === 'full' || ma < 0);" "$H" || f "Stock still reads Discharging as charging"
[ "$fail" = 0 ] && echo "PASS drain meter: screen-on and screen-off drain per profile with one method, Stock included; music, charging, gaps and short nights left out"
exit "$fail"
)

t_dsp_effects_guard_runtime() (
# fix73: the DSP is registered in the effects config a HIDL audio HAL reads
# (/odm/etc/audio_effects.xml on SM8650 - field OP12: library staged, never mapped), and a
# crash fuse removes every effects-config bind if audioserver/the HAL then keeps restarting.
# Runtime: the REAL asb_odm_rebind.sh effects-guard against fake pidof/umount/setprop.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
R="$ROOT/runtime/asb_odm_rebind.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL dsp effects guard: $*" >&2; fail=1; }

# --- installer and boot wiring ------------------------------------------------------------
I="$ROOT/common/install.sh"
grep -q '/odm/etc/audio_effects.xml \\' "$I" || f "installer does not register the HIDL-name odm config"
grep -q 'ro.boot.product.vendor.sku' "$I" || f "installer ignores the vendor SKU dirs"
grep -q 'dsp_effects_blocked' "$I" || f "installer ignores a tripped fuse"
grep -q 'asb_odm_rebind.sh" effects-guard' "$ROOT/service.sh" || f "boot does not start the fuse"
grep -q 'dsp_effects_blocked' "$ROOT/uninstall.sh" || f "uninstall leaves the fuse flag"
grep -q 'first $_dn in lookup order' "$ROOT/tools/asb_diag.sh" || f "asbdiag does not name the config the HAL reads"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || f "asbdiag copies differ"

# A tripped fuse must clean cloned overlays before any registration.
sed -n '/^asb_register_dsp_effect() {/,/^}/p' "$I" > "$T/register.sh"
cat > "$T/effects.xml" <<'DSP_XML'
<audio_effects_conf>
<libraries>
<library name="vendor" path="libvendor.so"/>
<library name="asbdsp" path="libasbdsp.so"/>
</libraries>
<effects>
<effect name="vendor_effect" library="vendor"/>
<effect name="asb_loudness" library="asbdsp"/>
</effects>
</audio_effects_conf>
DSP_XML
sh -c '. "$1"; asb_register_dsp_effect "$2" blocked' sh "$T/register.sh" "$T/effects.xml" || f "blocked cleanup failed"
grep -q 'asbdsp\|asb_loudness' "$T/effects.xml" && f "blocked config retains ASB registration"
grep -q 'vendor_effect' "$T/effects.xml" || f "blocked cleanup removed unrelated effects"
printf '%s\n' '<root><libraries><library name="vendor"/><library name="asbdsp" path="libasbdsp.so"/></libraries><effects><effect name="vendor_effect"/><effect name="asb_loudness" library="asbdsp"/></effects></root>' > "$T/inline.xml"
sh -c '. "$1"; asb_register_dsp_effect "$2" blocked' sh "$T/register.sh" "$T/inline.xml" || f "inline cleanup failed"
grep -q 'asbdsp\|asb_loudness' "$T/inline.xml" && f "inline blocked config retains ASB registration"
grep -q '<root><libraries><library name="vendor"/></libraries><effects><effect name="vendor_effect"/></effects></root>' "$T/inline.xml" || f "inline cleanup damaged other elements"

grep -q 'asb_register_dsp_effect "$_ec" "$_dsp_registration_mode"' "$I" || f "fuse mode not passed to registration"

# Exercise the installer's full blocked path: clean stale ASB nodes but do not
# report the deliberately omitted registration as an additional failure.
mkdir -p "$T/mod/system/vendor/lib64/soundfx" "$T/mod/system/vendor/etc/audio/sku_test" "$T/state"
: > "$T/mod/system/vendor/lib64/soundfx/libasbdsp.so"
printf '%s\n' '<root><libraries><library name="asbdsp" path="libasbdsp.so"/><library name="vendor"/></libraries><effects><effect name="asb_loudness" library="asbdsp"/><effect name="vendor_effect"/></effects></root>' > "$T/mod/system/vendor/etc/audio/sku_test/audio_effects.xml"
: > "$T/state/dsp_effects_blocked"
sed -n '/^asb_register_dsp_all_configs() {/,/^}/p' "$I" | sed "s|/data/adb/asb|$T/state|g" > "$T/register-all.sh"
output="$(MODPATH="$T/mod" ASB_AUDIO=true sh -c 'ui_print() { printf "%s\n" "$*"; }; . "$1"; . "$2"; asb_register_dsp_all_configs' sh "$T/register.sh" "$T/register-all.sh")"
printf '%s\n' "$output" | grep -q 'disabled by safety guard' || f "blocked installer did not explain the guard: $output"
printf '%s\n' "$output" | grep -Eq 'registration did not land|none registered' && f "blocked cleanup reported false registration failures: $output"
grep -q 'asbdsp\|asb_loudness' "$T/mod/system/vendor/etc/audio/sku_test/audio_effects.xml" && f 'installer left blocked effect registered'
grep -q 'vendor_effect' "$T/mod/system/vendor/etc/audio/sku_test/audio_effects.xml" || f 'installer removed the vendor effect'

# --- runtime ---------------------------------------------------------------------------
SH="${ASB_TEST_SH:-sh}"
[ -x "$ROOT/../mksh_bin" ] && SH="$ROOT/../mksh_bin"
mkdir -p "$T/bin" "$T/state"
cat > "$T/bin/pidof" <<'X'
#!/bin/sh
# audioserver pid comes from a counter file advanced on every call when CRASHING=1
case "$1" in
  audioserver)
    n="$(cat "$PIDF" 2>/dev/null || echo 100)"
    [ "${CRASHING:-0}" = 1 ] && { n=$((n + 1)); echo "$n" > "$PIDF"; }
    echo "$n" ;;
  android.hardware.audio.service_64) echo 900 ;;
  *) exit 1 ;;
esac
X
printf '#!/bin/sh\necho "$@" >> "$UMLOG"\nexit 0\n' > "$T/bin/umount"
printf '#!/bin/sh\necho "$@" >> "$SPLOG"\n' > "$T/bin/setprop"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
printf '#!/bin/sh\nprintf "audiohalservice failed loading asbdsp\\nbacktrace fixture\\n"\n' > "$T/bin/logcat"
chmod +x "$T/bin/"*

run_guard() {   # $1 = CRASHING
  printf '/odm/etc/audio_effects.xml|%s/p1\n/odm/etc/camera/x.json|%s/p2\n' "$T" "$T" > "$T/man"
  true > "$T/p1"; true > "$T/p2"
  printf '1 2 0:1 / /odm/etc/audio_effects.xml rw - f2fs /dev/x rw\n' > "$T/mi"
  rm -f "$T/state/dsp_effects_blocked" "$T/um" "$T/sp" "$T/pid"
  ( PATH="$T/bin:$PATH" CRASHING="$1" PIDF="$T/pid" UMLOG="$T/um" SPLOG="$T/sp" \
    ASB_ODM_MAN="$T/man" ASB_ODM_LOG="$T/log" ASB_ODM_MOUNTINFO="$T/mi" ASB_ODM_NS=none \
    ASB_ODM_STATE="$T/state" ASB_ODM_GUARD_POLLS=6 ASB_ODM_GUARD_SLEEP=0 \
    "$SH" "$R" effects-guard )
}

run_guard 0
[ ! -f "$T/state/dsp_effects_blocked" ] || f "stable audio tripped the fuse"
grep -q '/odm/etc/audio_effects.xml' "$T/man" || f "stable audio lost the effects bind"
grep -q 'result=stable restarts=0' "$T/log" || f "stable verdict not logged"

run_guard 1
[ -f "$T/state/dsp_effects_blocked" ] || f "crash loop did not trip the fuse"
grep -q 'audiohalservice failed loading asbdsp' "$T/state/dsp_guard_evidence.txt" || f "bounded crash evidence was not retained"
grep -q 'audio_effects' "$T/man" && f "effects bind still in the manifest after tripping"
grep -q '/odm/etc/camera/x.json' "$T/man" || f "tripping removed an unrelated (camera) bind"
grep -q '/odm/etc/audio_effects.xml' "$T/um" 2>/dev/null || f "effects config not unmounted"
[ ! -f "$T/p1" ] || f "effects payload left behind"
grep -q 'ctl.restart audioserver' "$T/sp" 2>/dev/null || f "audioserver not restarted on stock configs"

# No effects bind at all: the guard does nothing (no polling, no log line).
printf '/odm/etc/camera/x.json|%s/p2\n' "$T" > "$T/man"; true > "$T/log"
( PATH="$T/bin:$PATH" ASB_ODM_MAN="$T/man" ASB_ODM_LOG="$T/log" ASB_ODM_STATE="$T/state" "$SH" "$R" effects-guard )
[ -s "$T/log" ] && f "guard ran without an effects bind"

[ "$fail" = 0 ] && echo "PASS dsp effects guard runtime"
exit "$fail"
)

t_dsp_heat_backoff_runtime() (
# Runtime (fix135): the DSP gain no longer sinks when the volume is changed.
#
# Field report: "loudness, gain and voice only work after I open the WebUI; when I change the
# volume the sound sinks and goes flat; open the WebUI again and it is back". The gain's heat
# back-off read cpu_max_c - the hottest core at that instant - whenever the Smart tuner ran,
# and the tuner runs exactly when that number has just jumped (the volume panel animating) or
# the foreground changed (opening the WebUI). +25 dB became +12 or +8 dB on a cool phone and
# stayed there until the next app switch.
#
# The REAL asb_audio_apply.sh (mirror mode, which the tuner calls) and the REAL helpers run
# here against a mocked property store and mocked Android commands.
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL dsp heat back-off: $*" >&2; exit 1; }
MOD="$TMP/mod"; BIN="$TMP/bin"
mkdir -p "$MOD/config" "$MOD/runtime" "$BIN"
cp "$ROOT_DIR/runtime/asb_audio_apply.sh" "$ROOT_DIR/runtime/asb_dsp_thermal.sh" \
   "$ROOT_DIR/runtime/asb_dsp_live.sh" "$MOD/runtime/"
printf 'dsp_loudness=25\ndsp_bass=2\ndsp_voice=4\ndsp_outputs=speaker\n' > "$MOD/config/governor.conf"
PROPS="$TMP/props"; : > "$PROPS"
cat > "$BIN/getprop" <<'EOF'
#!/bin/sh
echo "$1" >> "$GP_LOG"
grep -m1 "^$1=" "$PROPS" 2>/dev/null | cut -d= -f2-
EOF
cat > "$BIN/resetprop" <<'EOF'
#!/bin/sh
[ "$1" = "-n" ] && shift
grep -v "^$1=" "$PROPS" > "$PROPS.t" 2>/dev/null || true
printf '%s=%s\n' "$1" "$2" >> "$PROPS.t"; mv "$PROPS.t" "$PROPS"
EOF
cp "$BIN/resetprop" "$BIN/setprop"
cat > "$BIN/pkill" <<'EOF'
#!/bin/sh
echo "$*" >> "$PK_LOG"
EOF
cat > "$BIN/dumpsys" <<'EOF'
#!/bin/sh
case "$1" in audio) cat "$AUDIO_DUMP" 2>/dev/null ;; media.audio_flinger) cat "$AF_DUMP" 2>/dev/null ;; esac
EOF
chmod 0755 "$BIN"/*
export PATH="$BIN:$PATH" PROPS GP_LOG="$TMP/gp.log" PK_LOG="$TMP/pk.log" \
       AUDIO_DUMP="$TMP/audio.dump" AF_DUMP="$TMP/af.dump" \
       ASB_DSP_TH_STATE="$TMP/dsp_thermal" ASB_DSP_TH_BAT="$TMP/bat_temp"
prop() { grep -m1 "^$1=" "$PROPS" | cut -d= -f2-; }
setp() { resetprop -n "$1" "$2"; }
mirror() { MODDIR="$MOD" sh "$MOD/runtime/asb_audio_apply.sh" mirror >/dev/null; }
bat() { echo "$1" > "$TMP/bat_temp"; }
setp persist.asb.dsp.enable 1
setp persist.asb.dsp.outputs speaker
setp persist.asb.dsp.route speaker
setp persist.asb.dsp.gain_mb 800        # what the old CPU rule left behind

# 1. Cool phone (battery 29.5 C): full gain, whatever the CPU did a second ago. The old rule
#    gave 800 here with cpu_max_c=70.
bat 295
mirror
[ "$(prop persist.asb.dsp.gain_mb)" = 2500 ] || fail "cool phone: gain $(prop persist.asb.dsp.gain_mb), want 2500"
[ "$(prop persist.vendor.asb.dsp.gain_mb)" = 2500 ] || fail "vendor copy not updated"
grep -q 'USR1' "$PK_LOG" || fail "the attach daemon was not woken for the restored gain"
grep -qx 'reason=cool' "$ASB_DSP_TH_STATE" || fail "decision not recorded"

# 2. Hot on the speaker: one step at 42 C, and it holds until 40 C (hysteresis).
: > "$PK_LOG"
bat 425; mirror
[ "$(prop persist.asb.dsp.gain_mb)" = 1200 ] || fail "42.5 C on the speaker: $(prop persist.asb.dsp.gain_mb), want 1200"
grep -qx 'reason=hot_speaker' "$ASB_DSP_TH_STATE" || fail "hot_speaker not recorded"
bat 410; mirror
[ "$(prop persist.asb.dsp.gain_mb)" = 1200 ] || fail "41 C dropped the back-off (no hysteresis)"
: > "$PK_LOG"; mirror
[ -s "$PK_LOG" ] && fail "the daemon was woken although nothing changed"
bat 395; mirror
[ "$(prop persist.asb.dsp.gain_mb)" = 2500 ] || fail "39.5 C: back-off not released"

# 3. Two steps at 45 C; back to one step only under 43 C.
bat 455; mirror; [ "$(prop persist.asb.dsp.gain_mb)" = 800 ] || fail "45.5 C: want 800"
bat 440; mirror; [ "$(prop persist.asb.dsp.gain_mb)" = 800 ] || fail "44 C left step 2 too early"
bat 425; mirror; [ "$(prop persist.asb.dsp.gain_mb)" = 1200 ] || fail "42.5 C after step 2: want 1200"

# 4. Bluetooth and wired are never reduced - the amplifier is not in the phone / drives mW.
setp persist.asb.dsp.outputs bt; setp persist.asb.dsp.route bt
bat 470; mirror
[ "$(prop persist.asb.dsp.gain_mb)" = 2500 ] || fail "Bluetooth reduced at 47 C"
grep -qx 'reason=hot_not_speaker' "$ASB_DSP_TH_STATE" || fail "hot_not_speaker not recorded"
# outputs=all: nothing keeps the route property fresh, so the music stream's own line decides.
setp persist.asb.dsp.outputs all; setp persist.asb.dsp.route bt
printf '%s\n' '- STREAM_VOICE_CALL:' '   Devices: earpiece' '- STREAM_MUSIC:' '   Muted: false' \
  '   Devices: speaker' '- STREAM_ALARM:' '   Devices: speaker' > "$AUDIO_DUMP"
mirror
[ "$(prop persist.asb.dsp.gain_mb)" = 800 ] || fail "outputs=all on the speaker at 47 C: want 800 (stale route used)"

# 5. Unknown temperature never reduces.
rm -f "$TMP/bat_temp" "$ASB_DSP_TH_STATE"; mirror
[ "$(prop persist.asb.dsp.gain_mb)" = 2500 ] || fail "unreadable battery temperature reduced the gain"

# 6. The once-a-minute check: cool twice in a row costs no property reads past "enable".
. "$MOD/runtime/asb_dsp_thermal.sh"
bat 300; setp persist.asb.dsp.gain_requested_mb 2500; setp persist.asb.dsp.gain_mb 1200
rm -f "$ASB_DSP_TH_STATE"
MODDIR="$MOD" asb_dsp_thermal_tick
[ "$(prop persist.asb.dsp.gain_mb)" = 2500 ] || fail "first check after boot did not release a held gain"
: > "$GP_LOG"
MODDIR="$MOD" asb_dsp_thermal_tick
[ "$(grep -c '' "$GP_LOG")" = 1 ] || fail "cool tick read $(grep -c '' "$GP_LOG") properties, want 1 (enable)"
setp persist.asb.dsp.enable 0; : > "$GP_LOG"; bat 480
MODDIR="$MOD" asb_dsp_thermal_tick
[ "$(prop persist.asb.dsp.gain_mb)" = 2500 ] || fail "DSP off: the check touched the gain"

# 7. The step table itself.
for c in '300 0 0' '420 0 1' '450 0 2' '419 1 1' '399 1 0' '449 1 1' '450 1 2' '430 2 2' '429 2 1' '399 2 0' ' 0 0' 'x 2 0'; do
  set -- $c
  if [ $# = 3 ]; then got="$(asb_dsp_th_step "$1" "$2")"; want="$3"; else got="$(asb_dsp_th_step "" "$1")"; want="$2"; fi
  [ "$got" = "$want" ] || fail "step table: '$c' gave $got"
done
[ "$(asb_dsp_th_cap 3000 0 speaker)" = 3000 ] || fail "+30 dB request capped"
[ "$(asb_dsp_th_cap 3100 0 speaker)" = 3000 ] || fail "cap above +30 dB"
[ "$(asb_dsp_th_cap 900 1 speaker)" = 900 ] || fail "a gain under the step was raised"
[ "$(asb_dsp_th_cap 2500 2 unknown)" = 800 ] || fail "unknown route is not treated as the speaker"
[ "$(asb_dsp_th_cap 2500 2 wired)" = 2500 ] || fail "wired reduced"

# 8. Wiring: every gain writer uses the same rule; the CPU rule is gone.
A="$ROOT_DIR/runtime/asb_audio_apply.sh"
grep -q 'cpu_max_c=' "$A" && fail "asb_audio_apply.sh still reads the CPU temperature"
[ "$(grep -c 'asb_dsp_thermal_decide' "$A")" -ge 2 ] || fail "the WebUI apply path skips the heat rule"
grep -q 'asb_dsp_thermal_tick' "$ROOT_DIR/service.sh" || fail "no once-a-minute re-check"
echo "PASS dsp heat back-off: battery-based, hysteresis, loudspeaker only, re-checked and pushed at once"
)

t_dsp_legacy_core_runtime() (
# fix74: the legacy (HIDL / AELI) DSP effect runs the shared core and takes the gain the
# attach daemon pushes. Before, it had its own gain+limiter copy (no saturation, no bass,
# no bit-exact bypass), configured itself from persist.asb.dsp.* alone - which a vendor
# HAL process cannot read, leaving a loaded effect in bypass - and declared the null type
# while the daemon creates it by Loudness Enhancer type + implementation uuid.
#
# Executable fixture: the REAL src/DSP/asb_dsp.c compiled on the host against a property
# stub, driven through its own AELI create / command() / process() entry points.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/src/DSP/asb_dsp.c"
fail() { echo "FAIL legacy dsp core: $*" >&2; exit 1; }
CC="${CC:-cc}"
command -v "$CC" >/dev/null 2>&1 || CC=gcc
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

grep -q '#include "asb_dsp_core.h"' "$SRC" || fail "legacy effect does not include the shared core"
grep -q 'asb_core_configure_ex' "$SRC" || fail "legacy effect does not configure the shared core"
grep -q 'persist.vendor.asb.dsp.%s' "$SRC" || fail "legacy effect ignores the vendor-namespace props"
grep -q 'I"$SCRIPT_DIR/DSP_AIDL"' "$ROOT/src/build_ndk_release.sh" || fail "NDK build lacks the core include path"
for w in build-test build-release; do
  grep -q 'src/DSP_AIDL/asb_dsp_core.h' "$ROOT/.github/workflows/$w.yml" || fail "$w.yml does not require the core header"
done

mkdir -p "$T/inc/sys"
cat > "$T/inc/sys/system_properties.h" <<'X'
#pragma once
#include <string.h>
#define PROP_VALUE_MAX 92
#define ASB_TEST_PROPS 16
static char g_tp_key[ASB_TEST_PROPS][96];
static char g_tp_val[ASB_TEST_PROPS][PROP_VALUE_MAX];
static int  g_tp_n;
static void tp_set(const char *k, const char *v) {
    for (int i = 0; i < g_tp_n; i++) if (!strcmp(g_tp_key[i], k)) { strcpy(g_tp_val[i], v); return; }
    strcpy(g_tp_key[g_tp_n], k); strcpy(g_tp_val[g_tp_n], v); g_tp_n++;
}
static void tp_clear(void) { g_tp_n = 0; }
static int __system_property_get(const char *k, char *v) {
    for (int i = 0; i < g_tp_n; i++) if (!strcmp(g_tp_key[i], k)) { strcpy(v, g_tp_val[i]); return (int)strlen(v); }
    v[0] = 0; return 0;
}
X

cat > "$T/drv.c" <<'X'
#include "asb_dsp.c"
#include <stdio.h>

static effect_handle_t h;
static int cmd(uint32_t code, uint32_t sz, void *data) {
    int reply = 12345; uint32_t rs = sizeof(int);
    int r = (*h)->command(h, code, sz, data, &rs, &reply);
    if (r != 0) return r;
    return reply;
}
static void make(int ch, uint8_t fmt, uint8_t access) {
    const effect_uuid_t u = g_asb_descriptor.uuid;
    if (AELI.create_effect(&u, 0, 0, &h) != 0) { puts("create"); exit(1); }
    effect_config_t cfg; memset(&cfg, 0, sizeof(cfg));
    cfg.inputCfg.samplingRate = cfg.outputCfg.samplingRate = 48000;
    uint32_t mask = (1u << ch) - 1u;
    cfg.inputCfg.channels = cfg.outputCfg.channels = mask;
    cfg.inputCfg.format = cfg.outputCfg.format = fmt;
    cfg.outputCfg.accessMode = access;
    if (cmd(EFFECT_CMD_INIT, 0, NULL) != 0) { puts("init"); exit(1); }
    if (cmd(EFFECT_CMD_SET_CONFIG, sizeof(cfg), &cfg) != 0) { puts("cfg"); exit(1); }
    if (cmd(EFFECT_CMD_ENABLE, 0, NULL) != 0) { puts("enable"); exit(1); }
}
static int push(int32_t param, int32_t value, uint32_t size_override) {
    uint8_t buf[sizeof(effect_param_t) + 8] = {0};
    effect_param_t *p = (effect_param_t *)buf;
    p->psize = 4; p->vsize = 4;
    memcpy(p->data, &param, 4); memcpy(p->data + 4, &value, 4);
    return cmd(EFFECT_CMD_SET_PARAM, size_override ? size_override : sizeof(buf), buf);
}
#define N 4800
static float in_f[N * 10], out_f[N * 10];
static void sig_f(int ch, float amp) {
    for (int i = 0; i < N; i++) for (int k = 0; k < ch; k++)
        in_f[i * ch + k] = amp * sinf(2.0f * 3.14159f * 440.0f * (float)i / 48000.0f + (float)k);
}
static float run_f(int ch) {
    audio_buffer_t a = { .frameCount = N, .f32 = in_f }, b = { .frameCount = N, .f32 = out_f };
    memset(out_f, 0, sizeof(out_f));
    if ((*h)->process(h, &a, &b) != 0) { puts("process"); exit(1); }
    double si = 0, so = 0;
    for (int i = 0; i < N * ch; i++) { si += in_f[i] * in_f[i]; so += out_f[i] * out_f[i]; }
    return (float)(10.0 * log10(so / si));
}
static int bitexact(int ch) { return memcmp(in_f, out_f, sizeof(float) * N * ch) == 0; }
static float peak_out(int ch) { float m = 0; for (int i = 0; i < N * ch; i++) if (fabsf(out_f[i]) > m) m = fabsf(out_f[i]); return m; }

int main(void) {
    /* descriptor: Loudness Enhancer type, ASB uuid */
    const effect_uuid_t le = { 0xfe3199be, 0xaed0, 0x413f, 0x87bb, { 0x11, 0x26, 0x0e, 0xb6, 0x3c, 0xf1 } };
    if (memcmp(&g_asb_descriptor.type, &le, sizeof(le))) { puts("FAIL type is not Loudness Enhancer"); return 1; }

    /* 1. props invisible (vendor HAL view): bit-exact bypass */
    tp_clear(); make(2, AUDIO_FORMAT_PCM_FLOAT, EFFECT_BUFFER_ACCESS_WRITE); sig_f(2, 0.2f);
    run_f(2); if (!bitexact(2)) { puts("FAIL no props should be a bit-exact bypass"); return 1; }

    /* 2. the daemon's gain push turns it on without any readable property */
    if (push(0, 600, 0) != 0) { puts("FAIL set_param status"); return 1; }
    float d = run_f(2);
    if (d < 3.0f) { printf("FAIL pushed +6 dB delivered %.2f dB\n", d); return 1; }
    if (peak_out(2) > 0.984f) {   /* default ceiling -15 mB = 0.983 */ printf("FAIL limiter ceiling broken: %.3f\n", peak_out(2)); return 1; }

    /* 3. route not selected -> daemon pushes 0 -> bit-exact again */
    push(0, 0, 0); run_f(2);
    if (!bitexact(2)) { puts("FAIL gain 0 push should bypass bit-exact"); return 1; }

    /* 4. malformed / foreign parameters are ignored, not applied */
    push(0, 900, 10); run_f(2);
    if (!bitexact(2)) { puts("FAIL truncated SET_PARAM was applied"); return 1; }
    push(7, 900, 0); run_f(2);
    if (!bitexact(2)) { puts("FAIL foreign parameter id was applied as gain"); return 1; }
    (*h)->command(h, EFFECT_CMD_DISABLE, 0, NULL, &(uint32_t){4}, &(int){0});
    AELI.release_effect(h);

    /* 5. vendor-namespace props win over the legacy name */
    tp_clear();
    tp_set("persist.asb.dsp.enable", "1"); tp_set("persist.asb.dsp.gain_mb", "0");
    tp_set("persist.vendor.asb.dsp.enable", "1"); tp_set("persist.vendor.asb.dsp.gain_mb", "600");
    make(2, AUDIO_FORMAT_PCM_FLOAT, EFFECT_BUFFER_ACCESS_WRITE); sig_f(2, 0.2f);
    d = run_f(2); if (d < 3.0f) { printf("FAIL vendor prop not preferred (%.2f dB)\n", d); return 1; }
    AELI.release_effect(h);

    /* 6. shared-core features reach the legacy effect: softclip is bounded */
    tp_set("persist.vendor.asb.dsp.softclip", "1"); tp_set("persist.vendor.asb.dsp.gain_mb", "2500");
    make(2, AUDIO_FORMAT_PCM_FLOAT, EFFECT_BUFFER_ACCESS_WRITE); sig_f(2, 0.9f);
    run_f(2); if (peak_out(2) > 1.0f) { puts("FAIL softclip escaped [-1,1]"); return 1; }
    AELI.release_effect(h);

    /* 7. 16-bit ACCUMULATE with softclip adds into the output instead of overwriting */
    make(2, AUDIO_FORMAT_PCM_16_BIT, EFFECT_BUFFER_ACCESS_ACCUMULATE);
    {
        static int16_t i16[N * 2], o16[N * 2];
        for (int i = 0; i < N * 2; i++) { i16[i] = 0; o16[i] = 1000; }
        audio_buffer_t a = { .frameCount = N, .s16 = i16 }, b = { .frameCount = N, .s16 = o16 };
        (*h)->process(h, &a, &b);
        for (int i = 0; i < N * 2; i++) if (o16[i] != 1000) { puts("FAIL s16 accumulate overwrote the mix"); return 1; }
    }
    AELI.release_effect(h);

    /* 8. more channels than the core's state holds: passthrough, no out-of-bounds */
    tp_set("persist.vendor.asb.dsp.bass_db", "6");
    make(10, AUDIO_FORMAT_PCM_FLOAT, EFFECT_BUFFER_ACCESS_WRITE); sig_f(10, 0.2f);
    run_f(10); if (!bitexact(10)) { puts("FAIL 10-channel stream was processed"); return 1; }
    AELI.release_effect(h);

    puts("ok");
    return 0;
}
X

_san=""
printf 'int main(void){return 0;}\n' > "$T/probe.c"
if "$CC" -fsanitize=address,undefined "$T/probe.c" -o "$T/probe" >/dev/null 2>&1 && "$T/probe" >/dev/null 2>&1; then
  _san="-fsanitize=address,undefined -fno-sanitize-recover=all"
fi
# shellcheck disable=SC2086
"$CC" -std=gnu11 -O1 -g -Wall -Wextra -Wno-unused-parameter -Wno-sign-compare -Werror \
  $_san -I"$T/inc" -I"$ROOT/src/DSP" -I"$ROOT/src/DSP_AIDL" "$T/drv.c" -lm -o "$T/drv" \
  || fail "the legacy effect does not compile against the shared core"
out="$("$T/drv" 2>&1)" || fail "$out"
[ "$out" = "ok" ] || fail "$out"
echo "PASS legacy DSP runs the shared core"
)

t_dsp_live_state_runtime() (
# Runtime (fix135): asbdiag, the action screen and captures say what AudioFlinger is doing
# with ASB's effect - processing, idle, gone, or SUSPENDED because an app enabled an effect of
# its own on the same output (global effects yield to per-app ones). "Registered" alone could
# not tell a flat-sounding phone's four causes apart.
set -eu
ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL dsp live state: $*" >&2; exit 1; }
. "$ROOT_DIR/runtime/asb_dsp_live.sh"
T="$(printf '\t')"

# Android 14-16 layout: the effect on a deep-buffer mixer, processing.
cat > "$TMP/active.txt" <<EOF
Output thread 0xb400007412b95080, name AudioOut_D, tid 14652, type 0 (MIXER):
  1 Effect Chains
${T}Effect ID 41:
${T}${T}Session State Registered Internal Enabled Suspended:
${T}${T}00000   003   y          n       y       n
${T}${T}Descriptor:
${T}${T}- UUID: 7a8044a0-1a14-11e3-a184-0002a5d5c51b
Output thread 0xb4000073e985e540, name AudioOut_1D, tid 14691, type 0 (MIXER):
  I/O handle: 29
  Sample rate: 48000 Hz
  1 Effect Chains
${T}Effect ID 59:
${T}${T}Session State Registered Internal Enabled Suspended:
${T}${T}00000   003   y          n       y       n
${T}${T}Descriptor:
${T}${T}- UUID: a5b10001-7e55-4c60-9f21-415342445350
${T}${T}- TYPE: fe3199be-aed0-413f-87bb-11260eb63cf1
${T}${T}- name: ASB Loudness
EOF
out="$(asb_dsp_live_state "$TMP/active.txt")"
[ "$out" = "found=1 thread=AudioOut_1D type=MIXER rate=48000 session=0 state=ACTIVE enabled=y suspended=n others_enabled=0" ] \
  || fail "active: $out"
[ "$(asb_dsp_live_explain "$out")" = processing ] || fail "active explained as: $(asb_dsp_live_explain "$out")"

# Suspended: an app's own effect enabled on session 113 of the same output. An enabled
# per-app effect on ANOTHER output does not count.
cat > "$TMP/susp.txt" <<EOF
Output thread 0xa, name AudioOut_D, tid 1, type 0 (MIXER):
${T}Effect ID 7:
${T}${T}Session State Registered Internal Enabled Suspended:
${T}${T}00097   003   y          n       y       n
${T}${T}- UUID: 0bed4300-ddd6-11db-8f34-0002a5d5c51b
Output thread 0xb, name AudioOut_1D, tid 2, type 1 (DIRECT):
  Sample rate: 96000 Hz
${T}Effect ID 60:
${T}${T}Session State Registered Internal Enabled Suspended:
${T}${T}00113   003   y          n       y       n
${T}${T}- UUID: ce772f20-847d-11df-bb17-0002a5d5c51b
${T}Effect ID 59:
${T}${T}Session State Registered Internal Enabled Suspended:
${T}${T}00000   000   y          n       y       y
${T}${T}- UUID: a5b10001-7e55-4c60-9f21-415342445350
EOF
out="$(asb_dsp_live_state "$TMP/susp.txt")"
[ "$out" = "found=1 thread=AudioOut_1D type=DIRECT rate=96000 session=0 state=IDLE enabled=y suspended=y others_enabled=1" ] \
  || fail "suspended: $out"
asb_dsp_live_explain "$out" | grep '^SUSPENDED by AudioFlinger' >/dev/null || fail "suspension not named"

# fix139: a call's echo canceller and noise suppressor are enabled on CAPTURE sessions. The
# input threads come after the outputs in the dump; their effects (and their sample rate) are
# not the output's business.
cat "$TMP/active.txt" - > "$TMP/call.txt" <<EOF
Input thread 0xd, name AudioIn_3E, tid 4, type 3 (RECORD):
  Sample rate: 16000 Hz
${T}Effect ID 80:
${T}${T}Session State Registered Internal Enabled Suspended:
${T}${T}00145   003   y          n       y       n
${T}${T}- UUID: bb392ec0-8d4d-11e0-a896-0002a5d5c51b
${T}Effect ID 81:
${T}${T}Session State Registered Internal Enabled Suspended:
${T}${T}00145   003   y          n       y       n
${T}${T}- UUID: c06c8400-8e06-11e0-9cb6-0002a5d5c51b
EOF
out="$(asb_dsp_live_state "$TMP/call.txt")"
[ "$out" = "found=1 thread=AudioOut_1D type=MIXER rate=48000 session=0 state=ACTIVE enabled=y suspended=n others_enabled=0" ] \
  || fail "capture-side effects counted against the output: $out"

# Older header without Internal/Suspended: parsed by name, unknown columns say "?".
cat > "$TMP/old.txt" <<EOF
Output thread 0xc, name AudioOut_15, tid 3, type 0 (MIXER):
${T}Effect ID 12:
${T}${T}Session Status State Engine:
${T}${T}00000   000    003   0xb400007
${T}${T}- UUID: a5b10001-7e55-4c60-9f21-415342445350
EOF
out="$(asb_dsp_live_state "$TMP/old.txt")"
[ "$out" = "found=1 thread=AudioOut_15 type=MIXER rate=? session=0 state=ACTIVE enabled=? suspended=? others_enabled=0" ] \
  || fail "older layout: $out"

# Released by the attach daemon (or never attached).
grep -v 'a5b10001' "$TMP/active.txt" > "$TMP/none.txt"
[ "$(asb_dsp_live_state "$TMP/none.txt")" = found=0 ] || fail "absent instance reported"
asb_dsp_live_explain found=0 | grep '^no live instance' >/dev/null || fail "absent instance not explained"

# Wired into asbdiag (both copies), the action screen and the capture.
for f in "$ROOT_DIR/tools/asb_diag.sh" "$ROOT_DIR/system/bin/asbdiag"; do
  grep -q 'asb_dsp_live_state' "$f" || fail "${f##*/} does not show the live effect"
done
grep -q 'T_A_SUSP' "$ROOT_DIR/action.sh" || fail "action screen silent about a suspended effect"
grep -q 'asb.dsp.effect_live' "$ROOT_DIR/tools/logkit/_asb_logkit_common.sh" || fail "captures do not record the live effect"
grep -q 'asb.dsp.heat' "$ROOT_DIR/tools/logkit/_asb_logkit_common.sh" || fail "captures do not record the heat decision"
for f in "$ROOT_DIR"/runtime/i18n/action_*.sh; do
  grep -q '^T_A_HEAT=' "$f" && grep -q '^T_A_SUSP=' "$f" || fail "heat/suspend lines missing in ${f##*/}"
done
echo "PASS dsp live state: processing / idle / released / suspended told apart, output rate shown, capture effects not counted"
)

t_dsp_outputs_off_runtime() (
# Runtime (fix155): "DSP Outputs = off" switches the whole DSP off in one step.
#
# Asked for: turning the DSP off meant pulling loudness, bass and voice tone to zero one by
# one, and setting them up again afterwards. The REAL asb_audio_apply.sh runs on a mocked
# property store: with dsp_outputs=off the engine is disabled and says why, the slider
# values stay in the config, the Smart tuner's mirror pass does not switch it back on, and
# the WebUI, action screen and asbdiag treat it as off.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL dsp outputs off: $*" >&2; exit 1; }
MOD="$T/mod"; BIN="$T/bin"
mkdir -p "$MOD/config" "$MOD/runtime" "$BIN"
cp "$ROOT/runtime/asb_audio_apply.sh" "$ROOT/runtime/asb_dsp_thermal.sh" "$ROOT/runtime/asb_dsp_live.sh" "$MOD/runtime/"
printf 'dsp_loudness=25\ndsp_bass=2\ndsp_voice=4\ndsp_outputs=off\naudio_profile=hifi\n' > "$MOD/config/governor.conf"
PROPS="$T/props"; : > "$PROPS"
cat > "$BIN/getprop" <<'X'
#!/bin/sh
grep -m1 "^$1=" "$PROPS" 2>/dev/null | cut -d= -f2-
X
cat > "$BIN/resetprop" <<'X'
#!/bin/sh
[ "$1" = "-n" ] && shift
grep -v "^$1=" "$PROPS" > "$PROPS.t" 2>/dev/null || true
printf '%s=%s\n' "$1" "$2" >> "$PROPS.t"; mv "$PROPS.t" "$PROPS"
X
cp "$BIN/resetprop" "$BIN/setprop"
printf '#!/bin/sh\nexit 0\n' > "$BIN/pkill"
printf '#!/bin/sh\nexit 0\n' > "$BIN/dumpsys"
chmod 0755 "$BIN"/*
export PATH="$BIN:$PATH" PROPS ASB_DSP_TH_STATE="$T/th" ASB_DSP_TH_BAT="$T/bat"
prop() { grep -m1 "^$1=" "$PROPS" | cut -d= -f2-; }
resetprop -n persist.asb.dsp.enable 1
MODDIR="$MOD" sh "$MOD/runtime/asb_audio_apply.sh" dsp > "$T/out" 2>&1 || true
[ "$(prop persist.asb.dsp.enable)" = 0 ] || fail "the DSP is still enabled: $(prop persist.asb.dsp.enable)"
[ "$(prop persist.asb.dsp.inactive_reason)" = outputs_off ] || fail "no reason given: $(prop persist.asb.dsp.inactive_reason)"
grep -q 'dsp=off(outputs)' "$T/out" || fail "the run does not say why: $(cat "$T/out")"
grep -qx 'dsp_loudness=25' "$MOD/config/governor.conf" && grep -qx 'dsp_bass=2' "$MOD/config/governor.conf" \
  || fail "the sliders were touched"
MODDIR="$MOD" sh "$MOD/runtime/asb_audio_apply.sh" mirror >/dev/null 2>&1 || true
[ "$(prop persist.asb.dsp.enable)" = 0 ] || fail "the mirror pass switched the DSP back on"
UI="$ROOT/webroot/index.html"
grep -q "key:'dsp_outputs', type:'seg', def:'all', stock:'all', opts:\['off','all'," "$UI" || fail "no off in the WebUI"
grep -q "const DSP_CFG_KEYS = .*dsp_clarity.*dsp_rumble.*dsp_headroom" "$UI" || fail "DSP card registry is incomplete"
grep -q "function dspEngineActive()" "$UI" || fail "common DSP engine state is missing"
grep -q "if ((DSP_CFG_KEYS.indexOf(it.key) >= 0 || it.key.indexOf('dsp_eq_') === 0) && !dspEngineActive())" "$UI" || fail "the DSP cards do not show off"
for l in ar de en es fr hy id it pt ru tr uk zh; do
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d['optFor']['dsp_outputs']['off']" "$ROOT/webroot/i18n/$l.json" \
    || fail "$l.json has no label for off"
done
grep -q '\[ "$(_cfg dsp_outputs)" = "off" \] && \[ "$_a_dsp" != "off" \]' "$ROOT/action.sh" || fail "action screen still lists the DSP as on"
grep -q '^\[ "$(cfg dsp_outputs)" = "off" \] && _dsp_g=outputs_off$' "$ROOT/tools/asb_diag.sh" || fail "asbdiag still checks the gain"
echo "PASS dsp outputs off: one switch turns the DSP off, sliders kept, mirror keeps it off"
)

t_dsp_reference_contract() (
# Regression: the known-good DSP path must not depend on a device-pack
# marker. It stages the exact shipped AIDL library selected by the ABI helper.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
MOD="$TMP/module"
mkdir -p "$MOD/bin" "$MOD/config" "$MOD/runtime"
cp "$ROOT/config/governor.conf" "$MOD/config/governor.conf"
cp "$ROOT/runtime/asb_dsp_abi_apply.sh" "$MOD/runtime/asb_dsp_abi_apply.sh"
# A source-only archive carries no prebuilt libraries (fix133). The static gates below still
# run; only the staging half needs the .so files. It is skipped ONLY when the caller says so
# explicitly - a release build never sets this, so a package that lost its libraries still
# fails here instead of quietly falling back to the legacy effect.
PB="$ROOT/src/DSP_AIDL/prebuilt"
_pb_missing=0
for _pb in arm64-v8a/libasbdsp_v3.so armeabi-v7a/libasbdsp_v3.so arm64-v8a/asb_dsp_attach \
           arm64-v8a/libasbdsp_v2.so armeabi-v7a/libasbdsp_v2.so; do
  [ -s "$PB/$_pb" ] || _pb_missing=1
done
if [ "$_pb_missing" = 1 ] && [ "${ASB_DSP_REFERENCE_OPTIONAL:-0}" != 1 ]; then
  echo "FAIL: DSP prebuilt libraries missing under src/DSP_AIDL/prebuilt (set ASB_DSP_REFERENCE_OPTIONAL=1 only for a source-only archive)" >&2
  exit 1
fi
if [ "$_pb_missing" = 0 ]; then
  cp "$PB/arm64-v8a/libasbdsp_v3.so" "$MOD/bin/libasbdsp_v3.so"
  cp "$PB/armeabi-v7a/libasbdsp_v3.so" "$MOD/bin/libasbdsp_v3_32.so"
fi

# The feature remains enabled; user-level dsp_loudness defaults to off, so this
# does not enable any gain by itself.
grep -qx 'AUDIO=1' "$ROOT/features.conf"
if grep -q 'asb_device_pack_allows audio' "$ROOT/runtime/asb_dsp_abi_apply.sh" \
   || grep 'asb_device_pack_allows audio' "$ROOT/runtime/asb_audio_apply.sh" >/dev/null; then
  echo 'FAIL: direct DSP runtime still has a fingerprint-only audio gate' >&2
  exit 1
fi
# service.sh owns the boot-time overlay bind and attacher. It may retain separate
# gates for non-DSP vendor tweaks later in the file, but never around this block.
if sed -n '/^(/,/^) >\/dev\/null 2>\&1 \&/p' "$ROOT/service.sh" | grep 'asb_device_pack_allows audio' >/dev/null; then
  echo 'FAIL: boot-time DSP attacher still has a fingerprint-only audio gate' >&2
  exit 1
fi
if sed -n '/_abi_conf=/,/^fi$/p' "$ROOT/post-fs-data.sh" | grep 'asb_device_pack_allows audio' >/dev/null; then
  echo 'FAIL: early DSP ABI staging still has a fingerprint-only audio gate' >&2
  exit 1
fi
grep -q 'DSP status: requested' "$ROOT/action.sh" || {
  echo 'FAIL: action UI lacks DSP runtime status' >&2
  exit 1
}
# WebUI permits 30 dB; every current runtime/core/diagnostic path must expose that same
# source ceiling. Old prebuilt binaries are explicitly diagnosed rather than treated as proof.
# fix74: the legacy effect runs the shared core, so its cap IS the core's cap.
grep -Fq '#include "asb_dsp_core.h"' "$ROOT/src/DSP/asb_dsp.c" || { echo 'FAIL: legacy DSP does not use the shared core (+30 dB cap)' >&2; exit 1; }
grep -Fq '#define ASB_GAIN_MB_MAX    3000' "$ROOT/src/DSP_AIDL/asb_dsp_core.h" || { echo 'FAIL: AIDL DSP cap is not +30 dB' >&2; exit 1; }
grep -Fq '#define ASB_GAIN_CAP_MARKER "gain_cap_mb=3000;dsp_advanced_v1=true_peak4x_lookahead_peq3_dc_diag"' "$ROOT/src/DSP_AIDL/asb_dsp_core.h" || { echo 'FAIL: DSP advanced-v1 capability marker missing' >&2; exit 1; }
grep -Fq 'ASB_GAIN_CAP_MARKER' "$ROOT/src/DSP_AIDL/asb_effect_aidl.cpp" || { echo 'FAIL: AIDL does not embed the capability marker' >&2; exit 1; }
grep -Fq 'ASB_GAIN_CAP_MARKER' "$ROOT/src/DSP/asb_dsp.c" || { echo 'FAIL: legacy DSP does not embed the capability marker' >&2; exit 1; }
grep -Fq '[ "$_dsp_applied_mb" -gt 3000 ] && _dsp_applied_mb=3000' "$ROOT/runtime/asb_audio_apply.sh" || { echo 'FAIL: runtime DSP cap is not +30 dB' >&2; exit 1; }
grep -Fq '[ "$_dsp_expected_mb" -gt 3000 ] && _dsp_expected_mb=3000' "$ROOT/tools/asb_diag.sh" || { echo 'FAIL: diagnostic DSP cap is not +30 dB' >&2; exit 1; }
grep -Fq "gain_cap_mb=3000" "$ROOT/tools/asb_diag.sh" || { echo 'FAIL: diagnostic cannot detect an old prebuilt' >&2; exit 1; }
grep -Fq "max:30" "$ROOT/webroot/index.html" || { echo 'FAIL: WebUI DSP range is not +30 dB' >&2; exit 1; }
grep -Fq '"gain_cap_mb=3000"' "$ROOT/src/build_ndk_release.sh" || { echo 'FAIL: build freshness gate does not detect old DSP prebuilts' >&2; exit 1; }

# fix320: host package evidence and runtime loading evidence are separate manifest fields.
# Both workflows must carry every reference/AIDL artifact, but neither may claim that a host
# grep proved audioserver loaded the effect. Also shell-parse the exact embedded run fragment.
for _wf in build-release.yml build-test.yml; do
  W="$ROOT/.github/workflows/$_wf"
  for _field in dsp_reference_present dsp_aidl_built dsp_runtime_verified dsp_runtime_evidence; do
    [ "$(grep -c "\"$_field\"" "$W")" -ge 1 ] || { echo "FAIL: $_wf lacks $_field" >&2; exit 1; }
  done
  grep -Fq '"dsp_runtime_verified": ${DSP_RUNTIME_VERIFIED}' "$W" || { echo "FAIL: $_wf runtime evidence is not explicit" >&2; exit 1; }
  grep -Fq '"dsp_runtime_evidence": "not_run_on_host"' "$W" || { echo "FAIL: $_wf lacks host evidence boundary" >&2; exit 1; }
  grep -Fq '.dsp_reference_present == true and .dsp_aidl_built == true and .dsp_runtime_verified == false and .dsp_runtime_evidence == "not_run_on_host"' "$W" \
    || { echo "FAIL: $_wf does not enforce the DSP manifest evidence contract" >&2; exit 1; }
  ! grep -Fq '""$PKG_' "$W" || { echo "FAIL: $_wf has malformed package-variable quoting" >&2; exit 1; }
  python3 - "$W" "$TMP/${_wf}.sh" <<'PY' || exit 1
import pathlib, sys
lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
start = next((i for i, line in enumerate(lines) if line.strip() == 'DSP_REFERENCE_PRESENT=true'), None)
end = next((i for i, line in enumerate(lines) if line.strip() == 'DSP_RUNTIME_VERIFIED=false'), None)
assert start is not None and end is not None and end > start, 'DSP evidence block not found'
indent = len(lines[start]) - len(lines[start].lstrip())
pathlib.Path(sys.argv[2]).write_text('\n'.join(line[indent:] for line in lines[start:end + 1]) + '\n')
PY
  sh -n "$TMP/${_wf}.sh" || { echo "FAIL: $_wf DSP evidence block is not valid shell" >&2; exit 1; }
done

if [ "$_pb_missing" = 1 ]; then
  printf '%s\n' 'SKIP DSP reference staging: prebuilt libraries absent, ASB_DSP_REFERENCE_OPTIONAL=1 (static gates passed)'
  exit 0
fi
MODDIR="$MOD" sh "$MOD/runtime/asb_dsp_abi_apply.sh" aidl_v3 >/dev/null
cmp -s "$MOD/bin/libasbdsp_v3.so" "$MOD/system/vendor/lib64/soundfx/libasbdsp.so"
cmp -s "$MOD/bin/libasbdsp_v3_32.so" "$MOD/system/vendor/lib/soundfx/libasbdsp.so"

printf '%s\n' 'PASS DSP reference contract'
)

t_dsp_route_idle_runtime() (
# Runtime (fix137): with nothing playing, the DSP route watcher takes ONE look at the route a
# minute into the idle stretch, so a route published while the headphones were on does not
# outlive them.
#
# OP15 capture 2830: route_published=bt from 22:46 to 08:00 while the audio service had gone
# back to the speaker (play=0 route=speaker in every hourly audio snapshot), and with
# dsp_outputs=bt the attach daemon held the effect all night ("effect_live found=1").
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SVC="$ROOT/service.sh"
fail() { echo "FAIL dsp route idle: $*" >&2; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
sed -n '/^  _idle_at=""; _idle_looked=""; _force=""$/,/^  while true; do$/p' "$SVC" | sed '$d' > "$TMP/idle.sh"
grep -q '_idle_due()' "$TMP/idle.sh" || fail "idle helpers not found in service.sh"
# shellcheck disable=SC1090
. "$TMP/idle.sh"
_pcm_known=1

SECONDS=1000
_idle_track ""                         # playback just stopped
_idle_due && fail "looked before a minute had passed"
SECONDS=1059; _idle_due && fail "looked at 59 s"
SECONDS=1061; _idle_due || fail "no look a minute into the idle stretch"
SECONDS=1200; _idle_track ""; _idle_due && fail "looked twice in one idle stretch"
_idle_track "/proc/asound/card0/pcm0p/sub0/status"   # a stream plays again
SECONDS=2000; _idle_track ""; SECONDS=2061
_idle_due || fail "a new idle stretch did not get its own look"
# Where the kernel does not expose PCM state, idle cannot be told from playing: never look.
_pcm_known=""; _idle_track "x"; SECONDS=3000; _idle_track ""; SECONDS=3100
_idle_due && fail "looked without PCM state (idle and playing look the same there)"

# Wiring: both the screen-off and the screen-on path use it, and a forced pass dumps.
grep -q '_idle_due && _force=1 || continue' "$SVC" || fail "screen-off path never looks"
grep -q '      _idle_due || continue' "$SVC" || fail "screen-on path never looks"
grep -q 'elif \[ -n "\$_force" \]; then' "$SVC" || fail "a forced look does not reach the dump"
[ "$(grep -c '_idle_track "\$_sig' "$SVC")" -ge 2 ] || fail "idle stretch not tracked on both paths"
echo "PASS dsp route idle: one route look a minute into every idle stretch, none without PCM state"
)

t_dsp_route_wake_runtime() (
# Runtime (fix159): the DSP route watcher follows the route on phones whose kernel exposes no
# PCM state, and the screen coming on is noticed in seconds.
#
# Owner's OP15 (AudioReach): music went to Bluetooth while persist.asb.dsp.route still read
# "speaker" - asbdiag at 19:13:57 and the action screen at 19:14:45 both said "playing on
# speaker -> not processed" while STREAM_MUSIC was on bt_a2dp, and the capture's "alsa pcm
# status" section is empty in all 22 audio snapshots of the day, speaker playback included.
# The watcher's only cheap playback signal is that PCM state, so on this phone it never dumped
# the audio service with the screen off, slept through its 60 s nap after the screen came on and
# then waited out a 30 s back-off: about 80 s of unboosted Bluetooth, then +25 dB mid-track.
#
# The REAL watcher loop is cut out of service.sh and run in virtual time (fake sleep advances
# SECONDS), with fake dumpsys / getprop / resetprop, a fake /proc with an audioserver whose
# AudioOut threads count their runs in schedstat, and the REAL runtime/asb_audio_activity.sh.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SVC="${ASB_TEST_SERVICE:-$ROOT/service.sh}"
T="${ASB_TEST_KEEP:-$(mktemp -d)}"; [ -n "${ASB_TEST_KEEP:-}" ] || trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL dsp route wake: $*" >&2; fail=1; }

body="$T/watch.sh"
awk '/^  _prev_route=""$/ { on = 1 } on && /^\) >\/dev\/null 2>&1 &$/ { exit } on { print }' "$SVC" > "$body"
grep -q 'dsp route changed' "$body" || { echo "FAIL dsp route wake: watcher block not found" >&2; exit 1; }

# ---- 1. the activity detector on its own -------------------------------------------------
. "$ROOT/runtime/asb_audio_activity.sh"
P="$T/p1"; mkdir -p "$P/1/task/1" "$P/77/task/77" "$P/77/task/80" "$P/77/task/81" "$P/77/task/82"
echo init > "$P/1/comm"; echo init > "$P/1/task/1/comm"; echo 5 > "$P/1/task/1/schedstat"
echo audioserver > "$P/77/comm"
echo audioserver > "$P/77/task/77/comm"; echo "1 2 900" > "$P/77/task/77/schedstat"
echo AudioOut_D  > "$P/77/task/80/comm"; echo "1 2 1000" > "$P/77/task/80/schedstat"
echo AudioOut_85 > "$P/77/task/81/comm"; echo "1 2 400" > "$P/77/task/81/schedstat"
echo binder:77_2 > "$P/77/task/82/comm"; echo "1 2 50" > "$P/77/task/82/schedstat"
ASB_AUDIO_PROC="$P"; ASB_AUDIO_ASOUND="$T/no_asound"; export ASB_AUDIO_PROC ASB_AUDIO_ASOUND
asb_audio_sig
[ "$_aa_pid" = 77 ] || f "audioserver not found in /proc (pid=$_aa_pid)"
[ -z "$_aa_mode" ] || f "a mode claimed before any baseline: $_aa_mode"
[ -z "$_aa_sig" ] || f "activity claimed on the first look: $_aa_sig"
echo "1 2 460" > "$P/77/task/81/schedstat"; echo "1 2 9000" > "$P/77/task/77/schedstat"; echo "1 2 999" > "$P/77/task/82/schedstat"
asb_audio_sig
[ "$_aa_mode" = threads ] || f "thread mode not reached on the second look: $_aa_mode"
[ "$_aa_sig" = "AudioOut_85 " ] || f "active output not named (only AudioOut threads count): '$_aa_sig'"
asb_audio_sig
[ -z "$_aa_sig" ] || f "a thread that stopped running still reads as playing: '$_aa_sig'"
mkdir -p "$P/77/task/90"; echo AudioOut_95 > "$P/77/task/90/comm"; echo "1 2 30" > "$P/77/task/90/schedstat"
asb_audio_sig
[ "$_aa_sig" = "AudioOut_95 " ] || f "an output thread that just opened and runs is not seen: '$_aa_sig'"
rm -f "$P/77/task/90/schedstat"
printf 'Name:\tAudioOut_95\nvoluntary_ctxt_switches:\t100\nnonvoluntary_ctxt_switches:\t7\n' > "$P/77/task/90/status"
asb_audio_sig
printf 'Name:\tAudioOut_95\nvoluntary_ctxt_switches:\t140\nnonvoluntary_ctxt_switches:\t9\n' > "$P/77/task/90/status"
asb_audio_sig
[ "$_aa_sig" = "AudioOut_95 " ] || f "context switches not used where schedstat is missing: '$_aa_sig'"
mkdir -p "$P/99/task/99" "$P/99/task/101"; echo audioserver > "$P/99/comm"; echo audioserver > "$P/99/task/99/comm"
echo AudioOut_D > "$P/99/task/101/comm"; echo "1 2 10" > "$P/99/task/101/schedstat"
rm -rf "$P/77"
asb_audio_sig
[ "$_aa_pid" = 99 ] || f "audioserver restart not followed (pid=$_aa_pid)"
[ -z "$_aa_sig" ] && [ -z "$_aa_mode" ] || f "a restarted audioserver compared against the old one: mode=$_aa_mode sig='$_aa_sig'"
mkdir -p "$T/asound/card0/pcm0p/sub0" "$T/asound/card0/pcm1p/sub0"
echo closed > "$T/asound/card0/pcm0p/sub0/status"; printf 'state: RUNNING\nowner_pid   : 1\n' > "$T/asound/card0/pcm1p/sub0/status"
ASB_AUDIO_ASOUND="$T/asound" asb_audio_sig
[ "$_aa_mode" = pcm ] || f "PCM state not preferred where the kernel has it: $_aa_mode"
[ "$_aa_sig" = "$T/asound/card0/pcm1p/sub0/status " ] || f "PCM signature changed format: '$_aa_sig'"
echo "screen=1" > "$T/st"; echo "capacity=50" >> "$T/st"
ASB_AUDIO_STATE="$T/st" asb_audio_screen; [ "$_aa_s" = 1 ] || f "screen state not read from the governor's file"
ASB_AUDIO_STATE="$T/none" asb_audio_screen; [ -z "$_aa_s" ] || f "a missing state file read as a screen state"
unset ASB_AUDIO_PROC ASB_AUDIO_ASOUND

# ---- 2. the real watcher loop in virtual time --------------------------------------------
# $1 = scenario name. Scenario timeline (virtual seconds):
#   t=0..   screen on, nothing playing, route published "speaker"
#   t=300   screen off
#   t=600   Bluetooth music starts (STREAM_MUSIC -> bt_a2dp, AudioOut_85 running)
#   t=873   screen on (between two 5 s slices on purpose)
run() {
  S="$T/run_$1"; rm -rf "$S"; mkdir -p "$S/mod/config" "$S/mod/runtime" "$S/props" "$S/proc/50/task/50" "$S/proc/50/task/51" "$S/proc/50/task/52"
  cp "$ROOT/runtime/asb_audio_activity.sh" "$S/mod/runtime/" 2>/dev/null || true
  printf 'dsp_outputs=bt\ndsp_loudness=25\n' > "$S/mod/config/governor.conf"
  echo 1 > "$S/props/persist.asb.dsp.enable"; echo speaker > "$S/props/persist.asb.dsp.route"
  echo audioserver > "$S/proc/50/comm"; echo audioserver > "$S/proc/50/task/50/comm"
  echo AudioOut_D > "$S/proc/50/task/51/comm"; echo AudioOut_85 > "$S/proc/50/task/52/comm"
  echo "0 0 100" > "$S/proc/50/task/50/schedstat"; echo "0 0 100" > "$S/proc/50/task/51/schedstat"; echo "0 0 100" > "$S/proc/50/task/52/schedstat"
  [ "$1" = nodetect ] && rm -rf "$S/proc/50"
  cat > "$S/run.sh" <<EOF
S="$S"; MODDIR="\$S/mod"; SC="$1"
ASB_AUDIO_PROC="\$S/proc"; ASB_AUDIO_ASOUND="\$S/no_asound"; ASB_AUDIO_STATE="\$S/state"
export ASB_AUDIO_PROC ASB_AUDIO_ASOUND ASB_AUDIO_STATE
SECONDS=0; _runs=100
_scr() { if [ "\$SECONDS" -ge 300 ] && [ "\$SECONDS" -lt 873 ]; then echo 0; else echo 1; fi; }
_play() { [ "\$SECONDS" -ge 600 ]; }
_world() {
  printf 'screen=%s\n' "\$(_scr)" > "\$S/state"
  if _play && [ -d "\$S/proc/50" ]; then _runs=\$((_runs + 120)); echo "0 0 \$_runs" > "\$S/proc/50/task/52/schedstat"; fi
  if [ "\$SC" = desync ] && [ "\$SECONDS" -ge 1000 ] && [ ! -e "\$S/desynced" ]; then
    echo speaker > "\$S/props/persist.asb.dsp.route"; : > "\$S/desynced"
  fi
}
sleep() { SECONDS=\$((SECONDS + \$1)); _world; [ "\$SECONDS" -gt 1300 ] && exit 0; return 0; }
asb_screen_state() { [ "\$(_scr)" = 1 ] && echo true || echo false; }
asb_log() { :; }
getprop() { cat "\$S/props/\$1" 2>/dev/null; }
resetprop() { [ "\$1" = -n ] && shift; printf '%s' "\$2" > "\$S/props/\$1"; [ "\$1" = persist.asb.dsp.route ] && echo "\$SECONDS \$2" >> "\$S/routes"; return 0; }
setprop() { resetprop -n "\$@"; }
pkill() { return 0; }
killall() { return 0; }
dumpsys() {
  echo "\$SECONDS" >> "\$S/dumps"
  [ "\$1" = audio ] || return 0
  printf '%s\n' '- STREAM_VOICE_CALL:' '   Devices: earpiece(1)'
  if _play; then
    printf '%s\n' '- STREAM_MUSIC:' '   Muted: false' '   Devices: bt_a2dp(80)' '- STREAM_ALARM:' '   Devices: speaker(2)'
    printf '%s\n' '  AudioPlaybackConfiguration piid:10279 deviceIds:[1298] type:android.media.AudioTrack u/pid:10483/18501 state:started attr:AudioAttributes: usage=USAGE_MEDIA'
  else
    printf '%s\n' '- STREAM_MUSIC:' '   Muted: false' '   Devices: speaker(2)' '- STREAM_ALARM:' '   Devices: speaker(2)'
  fi
}
_world
EOF
  cat "$body" >> "$S/run.sh"
  sh "$S/run.sh" >/dev/null 2>&1
}
first_bt() { awk '$2 == "bt" && $1 >= '"${2:-0}"' { print $1; exit }' "$T/run_$1/routes" 2>/dev/null; }
dumps_between() { awk -v a="$2" -v b="$3" '$1 >= a && $1 < b { n++ } END { print n + 0 }' "$T/run_$1/dumps" 2>/dev/null; }

run detect
t="$(first_bt detect)"
[ -n "$t" ] || f "Bluetooth route never published (phone without PCM state)"
[ -n "$t" ] && [ "$t" -le 680 ] || f "Bluetooth playback started with the screen off at t=600 was published at t=${t:-never}, want by t=680 (screen still off)"
n="$(dumps_between detect 60 300)"
[ "$n" -le 2 ] || f "$n audio dumps in 4 idle screen-on minutes - nothing plays, the thread signal should hold them off"

run nodetect
t="$(first_bt nodetect)"
[ -n "$t" ] && [ "$t" -le 885 ] || f "screen came on at t=873 with the route stale, published at t=${t:-never}, want by t=885"

run desync
t="$(first_bt desync 1000)"
[ -n "$t" ] && [ "$t" -le 1060 ] || f "route overwritten to speaker at t=1000 while Bluetooth plays was not put back (t=${t:-never})"

[ "$fail" = 0 ] && echo "PASS dsp route wake: Bluetooth route followed with the screen off on a phone without PCM state, screen-on noticed within seconds, an overwritten route republished"
exit "$fail"
)

t_dsp_route_idle_cost_runtime() (
# V66 test35: the DSP route watcher's idle minute starts no process. It read dsp_outputs from
# governor.conf (grep|head|sed|tr) and persist.asb.dsp.enable (getprop) every minute, DSP on or
# off. The REAL watcher loop is cut out of service.sh and run in virtual time with counting
# wrappers around every command it could start:
#  - DSP off (and the default dsp_outputs=all): one config read at start, then nothing but the
#    minute sleep, for half an hour;
#  - no enable file (asb_audio_apply.sh never ran): getprop every minute, as before;
#  - governor.conf changed in place, replaced by a rename with an OLDER mtime, or restored in
#    place with a backdated mtime (cp -p): each is picked up on the next pass;
#  - DSP on with a filter: the published routes and the audio dumps are the same, at the same
#    virtual seconds, as with the change detection unavailable (the old every-minute read).
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SVC="$ROOT/service.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL dsp route idle cost: $*" >&2; fail=1; }
body="$T/watch.sh"
awk '/^  _prev_route=""$/ { on = 1 } on && /^\) >\/dev\/null 2>&1 &$/ { exit } on { print }' "$SVC" > "$body"
grep -q 'dsp route changed' "$body" && grep -q '_conf_fresh || _conf_read' "$body" || { echo "FAIL dsp route idle cost: watcher block not found" >&2; exit 1; }
grep -q 'getprop persist.asb.dsp.enable' "$body" && ! grep -q '_dsp_on() {' "$body" && f 'the watcher still asks getprop directly'
grep -q '^asb_dsp_enabled() {' "$ROOT/runtime/asb_dsp_thermal.sh" || f 'the heat check has no file-backed enable test'
sed -n '/^asb_dsp_thermal_tick() {/,/^}/p' "$ROOT/runtime/asb_dsp_thermal.sh" | grep -q 'asb_dsp_enabled || return 0' || f 'the heat check still asks getprop first'
grep -q '\[ "$1" = enable \] && _dsp_enable_mirror' "$ROOT/runtime/asb_audio_apply.sh" || f 'asb_audio_apply.sh does not mirror the enable property'
# $1 scenario, $2 cache (on|off)
run() {
  S="$T/run_$1_$2"; rm -rf "$S"; mkdir -p "$S/mod/config" "$S/mod/runtime" "$S/props" "$S/asb"
  cp "$ROOT/runtime/asb_dsp_thermal.sh" "$S/mod/runtime/"
  case "$1" in
    off|nofile) printf 'dsp_outputs=all\ndsp_loudness=off\n' > "$S/mod/config/governor.conf"; echo 0 > "$S/props/persist.asb.dsp.enable" ;;
    *) printf 'dsp_outputs=bt\ndsp_loudness=25\n' > "$S/mod/config/governor.conf"; echo 1 > "$S/props/persist.asb.dsp.enable" ;;
  esac
  if [ "$1" = stale ]; then echo 0 > "$S/asb/dsp_enable"; touch -d '2020-01-01 00:00:00' "$S/asb/dsp_enable"; fi
  [ "$1" = changes ] && printf 'dsp_outputs=all\ndsp_loudness=off\n' > "$S/mod/config/governor.conf"
  [ "$1" = nofile ] || [ "$1" = stale ] || { cp "$S/props/persist.asb.dsp.enable" "$S/asb/dsp_enable"; touch -d "@$(( $(date +%s) + 2 ))" "$S/asb/dsp_enable"; }
  echo speaker > "$S/props/persist.asb.dsp.route"
  seen="$S/asb/dsp_route_conf"; [ "$2" = off ] && seen="$S/no_such_dir/x"
  {
    echo "S='$S'; MODDIR=\"\$S/mod\"; SC='$1'; ASB_DSP_ROUTE_SEEN='$seen'; ASB_DSP_ENABLE_FILE=\"\$S/asb/dsp_enable\""
    echo "ASB_DSP_TH_STATE=\"\$S/asb/dsp_thermal\"; ASB_DSP_TH_BAT=\"\$S/no_battery\""
    echo "ASB_AUDIO_PROC=\"\$S/proc\"; ASB_AUDIO_ASOUND=\"\$S/no_asound\"; export ASB_AUDIO_PROC ASB_AUDIO_ASOUND"
    cat <<'EOF'
unset SECONDS; SECONDS=0; C="$S/calls"
_log() { echo "$SECONDS $1" >> "$C"; }
grep() { case "$*" in *dsp_outputs=*) _log grepcfg ;; *) _log grep ;; esac; command grep "$@"; }
head() { _log head; command head "$@"; }
sed() { _log sed; command sed "$@"; }
tr() { _log tr; command tr "$@"; }
touch() { _log touch; command touch "$@"; }
cat() { _log cat; command cat "$@"; }
date() { _log date; command date "$@"; }
getprop() { _log getprop; command cat "$S/props/$1" 2>/dev/null; }
resetprop() { [ "$1" = -n ] && shift; printf '%s' "$2" > "$S/props/$1"; [ "$1" = persist.asb.dsp.route ] && echo "$SECONDS $2" >> "$S/routes"; return 0; }
setprop() { resetprop -n "$@"; }
pkill() { return 0; }
killall() { return 0; }
asb_log() { :; }
asb_screen_state() { echo true; }
dumpsys() {
  echo "$SECONDS" >> "$S/dumps"
  [ "$1" = audio ] || return 0
  if [ "$SECONDS" -ge 600 ]; then
    printf '%s\n' '- STREAM_MUSIC:' '   Devices: bt_a2dp(80)' '- STREAM_ALARM:' '   Devices: speaker(2)'
    printf '%s\n' '  AudioPlaybackConfiguration piid:1 type:android.media.AudioTrack state:started'
  else
    printf '%s\n' '- STREAM_MUSIC:' '   Devices: speaker(2)'
  fi
}
_cfg_set() { command printf '%s\n' "$1" > "$S/cfg.tmp"; }
_world() {
  case "$SC:$SECONDS" in
    # in place, at virtual 600 s
    changes:600) command printf 'dsp_outputs=bt\ndsp_loudness=25\n' > "$MODDIR/config/governor.conf"; echo 1 > "$S/props/persist.asb.dsp.enable"; echo 1 > "$S/asb/dsp_enable"; command touch -d "@$(( $(command date +%s) + 4 ))" "$S/asb/dsp_enable" ;;
    # renamed in, with a modification time a day older than the stamp
    changes:900) command printf 'dsp_outputs=all\ndsp_loudness=25\n' > "$S/cfg.tmp"; command touch -d '2020-01-01 00:00:00' "$S/cfg.tmp"; mv -f "$S/cfg.tmp" "$MODDIR/config/governor.conf" ;;
    # restored in place with its old modification time (cp -p)
    changes:1200) command printf 'dsp_outputs=bt\ndsp_loudness=25\n' > "$MODDIR/config/governor.conf"; command touch -d '2019-01-01 00:00:00' "$MODDIR/config/governor.conf" ;;
  esac
  return 0
}
sleep() { _s=$1; while [ "$_s" -gt 0 ]; do SECONDS=$((SECONDS + 1)); _s=$((_s - 1)); _world; done; [ "$SECONDS" -gt 1800 ] && exit 0; return 0; }
EOF
    command cat "$body"
  } > "$S/run.sh"
  : > "$S/calls"; : > "$S/routes"; : > "$S/dumps"
  sh "$S/run.sh" >/dev/null 2>&1
}
procs() { awk -v a="$3" -v b="$4" -v w="$5" '$1 >= a && $1 < b && $2 ~ ("^(" w ")$") { n++ } END { print n + 0 }' "$T/run_$1_$2/calls"; }
reads_at() { awk '$2 == "grepcfg" { print $1 }' "$T/run_$1_$2/calls" | tr '\n' ' '; }
ALL='grep|grepcfg|head|sed|tr|getprop|touch|cat|date'

# DSP off, default outputs: one read at the start, then nothing for half an hour.
run off on
[ "$(procs off on 0 1 "$ALL")" -ge 1 ] || f "no initial config read"
n="$(procs off on 1 1800 "$ALL")"; [ "$n" = 0 ] || f "DSP off: $n processes in 30 idle minutes (want 0): $(awk '$1 >= 1' "$T/run_off_on/calls" | head -5 | tr '\n' ';')"
run off off
n="$(procs off off 1 1800 'grepcfg|head|sed|tr')"; [ "$n" -ge 100 ] || f "the fallback (no stamp) no longer re-reads every minute: $n"
# No enable file: getprop every minute, as before - and the config still read once.
run nofile on
n="$(procs nofile on 1 1800 getprop)"; [ "$n" -ge 29 ] || f "no enable file: getprop $n times in 30 minutes, want one a minute"
n="$(procs nofile on 1 1800 'grepcfg|head|sed|tr')"; [ "$n" = 0 ] || f "no enable file: config re-read $n times with nothing changed"
# Changes: in place (600), renamed with an older mtime (900), restored backdated (1200).
run changes on
r="$(reads_at changes on)"
for want in 600 900 1200; do
  awk -v w="$want" 'BEGIN { ok = 0 } { for (i = 1; i <= NF; i++) if ($i >= w && $i <= w + 60) ok = 1 } END { exit !ok }' <<EOF2 || f "change at $want s not read within a minute (reads at: $r)"
$r
EOF2
done
[ "$(echo $r | wc -w)" -le 8 ] || f "too many config reads around three changes: $r"
first_bt="$(awk '$2 == "bt" { print $1; exit }' "$T/run_changes_on/routes")"
[ -n "$first_bt" ] && [ "$first_bt" -le 660 ] || f "DSP switched on with dsp_outputs=bt at 600 s: route published at ${first_bt:-never}"
# A stale enable file (older than governor.conf: the apply after a settings change could not
# rewrite it) does not outvote the property: getprop decides, and the DSP turned on is routed.
run stale on
first_bt="$(awk '$2 == "bt" { print $1; exit }' "$T/run_stale_on/routes")"
[ -n "$first_bt" ] && [ "$first_bt" -le 660 ] || f "a stale enable file kept the watcher off (route at ${first_bt:-never})"
# DSP on with a filter: same routes and dumps, at the same seconds, as the old every-minute read.
run bt on; run bt off
cmp -s "$T/run_bt_on/routes" "$T/run_bt_off/routes" || f "published routes differ from the old behaviour: $(diff "$T/run_bt_on/routes" "$T/run_bt_off/routes" | head -4 | tr '\n' ';')"
cmp -s "$T/run_bt_on/dumps" "$T/run_bt_off/dumps" || f "audio dumps differ from the old behaviour"
[ -s "$T/run_bt_on/routes" ] || f "no route published with the DSP on"
# The writer side: every enable write leaves the property's read-back in the file; a file that
# cannot be written is removed (so the watcher falls back to getprop), never left stale.
A="$ROOT/runtime/asb_audio_apply.sh"
{ sed -n '/^_has() /p; /^_persist() {/,/^}/p; /^_persist_ctx() {/,/^}/p; /^_dspp() {/,/^}/p; /^_dsp_enable_mirror() {/,/^}/p' "$A"; } > "$T/w.sh"
grep -q '^_dsp_enable_mirror() {' "$T/w.sh" || f 'enable mirror writer not found'
mkdir -p "$T/wp"
out="$(sh -c '
  P="$1"; . "$2"
  getprop() { cat "$P/$1" 2>/dev/null; }
  resetprop() { [ "$1" = -n ] && shift; printf "%s" "$2" > "$P/$1"; }
  setprop() { resetprop -n "$@"; }
  _has() { return 0; }
  ASB_DSP_ENABLE_FILE="$P/asb/dsp_enable"
  _dspp enable 1; printf "a=%s " "$(cat "$ASB_DSP_ENABLE_FILE")"
  _dspp gain_mb 900; printf "b=%s " "$(cat "$ASB_DSP_ENABLE_FILE")"
  _dspp enable 0; printf "c=%s " "$(cat "$ASB_DSP_ENABLE_FILE")"
  resetprop() { return 1; }; setprop() { return 1; }
  _dspp enable 1; printf "d=%s " "$(cat "$ASB_DSP_ENABLE_FILE")"
  : > "$P/plainfile"; ASB_DSP_ENABLE_FILE="$P/plainfile/dsp_enable"
  _dspp enable 1; { [ -e "$ASB_DSP_ENABLE_FILE" ] && printf "e=stale" || printf "e=none"; }' _ "$T/wp" "$T/w.sh" 2>/dev/null)"
[ "$out" = 'a=1 b=1 c=0 d=0 e=none' ] || f "enable mirror: $out (want the read-back value, never what was only asked)"
# The config writer: a settings change leaves the enable file newer than governor.conf (with the
# property's read-back), so a non-audio change does not push the watcher back to getprop.
mkdir -p "$T/cs/mod/config" "$T/cs/state" "$T/cs/bin" "$T/cs/asb"
cp "$ROOT/config/governor.conf" "$T/cs/mod/config/governor.conf"
printf '#!/bin/sh\n[ "$1" = persist.asb.dsp.enable ] && echo 1\n' > "$T/cs/bin/getprop"; chmod 0755 "$T/cs/bin/getprop"
echo 1 > "$T/cs/asb/dsp_enable"; touch -d '2020-01-01 00:00:00' "$T/cs/asb/dsp_enable"
PATH="$T/cs/bin:$PATH" MODDIR="$T/cs/mod" ASB_CONFIG_STATE="$T/cs/state" ASB_DSP_ENABLE_FILE="$T/cs/asb/dsp_enable" \
  sh "$ROOT/runtime/asb_config_safe.sh" set gnss_trim 1 >/dev/null 2>&1 || f 'config writer failed'
grep -q '^gnss_trim=1' "$T/cs/mod/config/governor.conf" || f 'config writer did not write'
[ "$(cat "$T/cs/asb/dsp_enable")" = 1 ] && [ "$T/cs/asb/dsp_enable" -nt "$T/cs/mod/config/governor.conf" ] \
  || f 'a settings change left the enable file older than the config'
rm -f "$T/cs/asb/dsp_enable"
PATH="$T/cs/bin:$PATH" MODDIR="$T/cs/mod" ASB_CONFIG_STATE="$T/cs/state" ASB_DSP_ENABLE_FILE="$T/cs/asb/dsp_enable" \
  sh "$ROOT/runtime/asb_config_safe.sh" set gnss_trim 0 >/dev/null 2>&1 || f 'config writer failed (no enable file)'
[ ! -e "$T/cs/asb/dsp_enable" ] || f 'the config writer created an enable file the audio apply never wrote'
[ "$fail" = 0 ] && echo "PASS dsp route idle cost: DSP off/default outputs start no process per idle minute, getprop fallback kept without the enable file, in-place/renamed/backdated config changes read within a minute, DSP-on routing identical to before, enable file only ever the property read-back (stale one never trusted)"
exit "$fail"
)

t_dsp_stereo_width_runtime() (
# Runtime (fix160): DSP stereo width ("Sound Space", dsp_width 0..10).
#
# Mid/side widening in the shared core (src/DSP_AIDL/asb_dsp_core.h), the object both the
# AIDL and the legacy effect run. The REAL header is compiled on the host and driven with
# sines:
#   - level 0 is bit-identical to a core that never heard of width;
#   - a mono or centred signal (L == R) comes out bit-identical at any level - voices and mono
#     recordings are not touched;
#   - the side signal grows by 1 + 0.1 * level above the 180 Hz corner (x2.0 at level 10) and
#     far less at 50 Hz, so the low end stays mono;
#   - only two-channel streams are processed;
#   - the sample-peak limiter holds the ceiling with +30 dB and full width, float and int16;
#   - both effects and the attach daemon read the new property, and the build gate knows it.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL dsp stereo width: $*" >&2; exit 1; }
CC="${CC:-cc}"
command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP dsp stereo width: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
grep -q 'asb_core_set_width(&mCore, width, (uint32_t)rate);' "$ROOT/src/DSP_AIDL/asb_effect_aidl.cpp" || fail "AIDL effect does not apply the width"
grep -q 'int width  = asb_dsp_prop("width", 0);' "$ROOT/src/DSP_AIDL/asb_effect_aidl.cpp" || fail "AIDL effect does not read the width"
grep -q 'asb_core_set_width(&c->core, asb_dsp_prop("width", 0), rate);' "$ROOT/src/DSP/asb_dsp.c" || fail "legacy effect does not apply the width"
grep -q '__system_property_get("persist.asb.dsp.width", w);' "$ROOT/src/DSP_AIDL/asb_dsp_attach.cpp" || fail "a width edit does not trigger a push"
grep -q '" stereo_width="' "$ROOT/src/build_ndk_release.sh" || fail "build gate does not know the width marker"
cat > "$T/w.c" <<'X'
#include "asb_dsp_core.h"
#include <stdio.h>
#include <string.h>
#define N 9600
#define R 48000u
static float in[N * 6], o0[N * 6], o1[N * 6];
static void cfg(asb_core_t *c, int ch, int gain, int width) {
    memset(c, 0, sizeof(*c));
    asb_core_configure_ex(c, 1, gain, -30, 0, 60, -2400, ch, R, 1, 0, 300);
    asb_core_set_bass(c, 0, R);
    asb_core_set_voice(c, 0, R);
    if (width >= 0) asb_core_set_width(c, width, R);
    asb_core_reset(c);
}
static void sig(int ch, float f, float al, float ar) {
    for (int i = 0; i < N; i++) {
        float v = sinf(2.0f * 3.14159265f * f * (float)i / (float)R);
        for (int k = 0; k < ch; k++) in[i * ch + k] = (k == 0 ? al : (k == 1 ? ar : al)) * v;
    }
}
static double side_rms(const float *b) {
    double s = 0; for (int i = N / 2; i < N; i++) { double d = 0.5 * (b[i * 2] - b[i * 2 + 1]); s += d * d; } return s;
}
static float peak(const float *b, int n) { float m = 0; for (int i = 0; i < n; i++) if (fabsf(b[i]) > m) m = fabsf(b[i]); return m; }
static double ratio(float f, int level) {
    asb_core_t a, b;
    sig(2, f, 0.05f, -0.05f);
    cfg(&a, 2, 100, 0); asb_core_process_f32(&a, in, o0, N, 0);
    cfg(&b, 2, 100, level); asb_core_process_f32(&b, in, o1, N, 0);
    return sqrt(side_rms(o1) / side_rms(o0));
}
int main(void) {
    asb_core_t a, b; int bad = 0;
    sig(2, 1000.0f, 0.3f, 0.1f);
    cfg(&a, 2, 600, -1); asb_core_process_f32(&a, in, o0, N, 0);
    cfg(&b, 2, 600, 0);  asb_core_process_f32(&b, in, o1, N, 0);
    if (b.width_on || memcmp(o0, o1, sizeof(float) * N * 2)) { puts("FAIL level 0 changes the signal"); bad++; }
    sig(2, 1000.0f, 0.2f, 0.2f);
    cfg(&a, 2, 600, 0);  asb_core_process_f32(&a, in, o0, N, 0);
    cfg(&b, 2, 600, 10); asb_core_process_f32(&b, in, o1, N, 0);
    if (!b.width_on || memcmp(o0, o1, sizeof(float) * N * 2)) { puts("FAIL a centred signal is not bit-identical at level 10"); bad++; }
    double r10 = ratio(2000.0f, 10), r5 = ratio(2000.0f, 5), r1 = ratio(4000.0f, 1), rlo = ratio(50.0f, 10);
    printf("side x%.3f at 2 kHz level 10, x%.3f level 5, x%.3f 4 kHz level 1, x%.3f at 50 Hz level 10\n", r10, r5, r1, rlo);
    if (r10 < 1.90 || r10 > 2.02) { puts("FAIL level 10 is not about x2.0 on the side"); bad++; }
    if (r5 < 1.45 || r5 > 1.51) { puts("FAIL level 5 is not about x1.5"); bad++; }
    if (r1 < 1.08 || r1 > 1.11) { puts("FAIL level 1 is not about x1.1"); bad++; }
    if (rlo > 1.35) { puts("FAIL the low end is widened"); bad++; }
    cfg(&a, 1, 600, 10); if (a.width_on) { puts("FAIL width on a mono stream"); bad++; }
    cfg(&a, 6, 600, 10); if (a.width_on) { puts("FAIL width on a 5.1 stream"); bad++; }
    cfg(&a, 2, 600, 11); if (!a.width_on || a.wside > 1.0001f) { puts("FAIL level not clamped to 10"); bad++; }
    sig(2, 3000.0f, 0.9f, -0.9f);
    cfg(&a, 2, 3000, 10); asb_core_process_f32(&a, in, o1, N, 0);
    if (peak(o1, N * 2) > asb_core_mb_to_lin(-30) + 1e-4f) { printf("FAIL ceiling broken with full width: %.4f\n", peak(o1, N * 2)); bad++; }
    {
        static int16_t si[N * 2], so[N * 2];
        for (int i = 0; i < N; i++) { int16_t v = (int16_t)(12000.0f * sinf(2.0f * 3.14159265f * 1500.0f * (float)i / (float)R)); si[i * 2] = v; si[i * 2 + 1] = v; }
        cfg(&a, 2, 600, 10); asb_core_process_s16(&a, si, so, N, 0);
        for (int i = 0; i < N; i++) if (so[i * 2] != so[i * 2 + 1]) { puts("FAIL int16 centred signal split by width"); bad++; break; }
        for (int i = 0; i < N; i++) { int16_t v = (int16_t)(30000.0f * sinf(2.0f * 3.14159265f * 2500.0f * (float)i / (float)R)); si[i * 2] = v; si[i * 2 + 1] = (int16_t)-v; }
        cfg(&a, 2, 3000, 10); asb_core_process_s16(&a, si, so, N, 0);
        int lim = (int)lrintf(asb_core_mb_to_lin(-30) * 32767.0f) + 1;
        for (int i = 0; i < N * 2; i++) if (so[i] > lim || so[i] < -lim) { printf("FAIL int16 ceiling broken: %d\n", so[i]); bad++; break; }
    }
    return bad ? 1 : 0;
}
X
"$CC" -O2 -std=c11 -Wall -Wextra -I"$ROOT/src/DSP_AIDL" "$T/w.c" -lm -o "$T/w" 2> "$T/cc.log" || { cat "$T/cc.log" >&2; fail "core does not compile"; }
[ -s "$T/cc.log" ] && { cat "$T/cc.log" >&2; fail "core compiles with warnings"; }
out="$("$T/w")" || fail "$out"
echo "PASS dsp stereo width: $out; centred sound and level 0 bit-exact, mono/5.1 untouched, ceiling held"
)

t_dsp_voice_tone_runtime() (
# fix75: DSP voice tone (dsp_voice). The shared core adds +0.5 dB/step at 350 Hz and
# -0.6 dB/step at 3.2 kHz; measured here through the REAL legacy effect (asb_dsp.c) on
# sines below the compressor threshold, so only the EQ moves the level. Also checks the
# wiring config -> apply script -> vendor prop -> both effects -> WebUI -> freshness gate.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL dsp voice tone: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

for f in config/governor.conf config/governor.conf.shipped; do
  grep -qx 'dsp_voice=0' "$ROOT/$f" || fail "$f lacks dsp_voice=0"
done
grep -qx 'dsp_voice|advanced|webui_sensitive|shell' "$ROOT/config/key_ownership.tsv" || fail "ownership registry"
[ "$(grep -c ' dsp_voice ' "$ROOT/common/install.sh")" = 2 ] || fail "installer does not carry dsp_voice over on update"
grep -q '_dspp voice "$_vox"' "$ROOT/runtime/asb_audio_apply.sh" || fail "apply script does not publish the voice prop"
grep -Eq 'bass_db voice( [a-z0-9_]+)*; do' "$ROOT/runtime/asb_audio_apply.sh" || fail "voice prop not mirrored into the vendor namespace"
grep -q 'asb_core_set_voice(&c->core, asb_dsp_prop("voice", 0), rate);' "$ROOT/src/DSP/asb_dsp.c" || fail "legacy effect ignores voice"
grep -q 'asb_core_set_voice(&mCore, voice' "$ROOT/src/DSP_AIDL/asb_effect_aidl.cpp" || fail "AIDL effect ignores voice"
grep -q 'for _lit in " voice="[^;]*; do' "$ROOT/src/build_ndk_release.sh" || fail "build does not warn about a pre-voice AIDL prebuilt"
UI="$ROOT/webroot/index.html"
grep -q "{ key:'dsp_voice', type:'range', def:'0', min:0, max:10" "$UI" || fail "WebUI card missing"
grep -q "dsp_voice:APPLY_LIVE" "$UI" || fail "WebUI apply mode missing"
grep -q "var AUDIO_DSP_KEYS = \['dsp_loudness','dsp_bass','dsp_voice'" "$UI" || fail "WebUI does not push voice live"
grep -q "key:'dsp_voice', on:function(v){ return Number(v) > 0; }," "$UI" || fail "dependency on DSP Loudness not explained"
for l in ar de es fr hy id it pt ru tr uk zh; do
  grep -q '"dsp_voice"' "$ROOT/webroot/i18n/$l.json" || fail "no $l translation"
done

mkdir -p "$T/inc/sys"
cat > "$T/inc/sys/system_properties.h" <<'X'
#pragma once
#include <string.h>
#include <stdlib.h>
#define PROP_VALUE_MAX 92
static const char *g_voice = "0";
static int __system_property_get(const char *k, char *v) {
    if (!strcmp(k, "persist.vendor.asb.dsp.enable")) { strcpy(v, "1"); return 1; }
    if (!strcmp(k, "persist.vendor.asb.dsp.gain_mb")) { strcpy(v, "300"); return 3; }
    if (!strcmp(k, "persist.vendor.asb.dsp.voice")) { strcpy(v, g_voice); return (int)strlen(v); }
    v[0] = 0; return 0;
}
X
cat > "$T/drv.c" <<'X'
#include "asb_dsp.c"
#include <stdio.h>
#define N 48000
static float in[N * 2], out[N * 2];
static double level(float hz, const char *voice) {
    g_voice = voice;
    effect_handle_t h; const effect_uuid_t u = g_asb_descriptor.uuid;
    AELI.create_effect(&u, 0, 0, &h);
    effect_config_t cfg; memset(&cfg, 0, sizeof(cfg));
    cfg.outputCfg.samplingRate = 48000; cfg.outputCfg.channels = 3; cfg.outputCfg.format = AUDIO_FORMAT_PCM_FLOAT;
    int r = 0; uint32_t rs = 4;
    (*h)->command(h, EFFECT_CMD_SET_CONFIG, sizeof(cfg), &cfg, &rs, &r);
    (*h)->command(h, EFFECT_CMD_ENABLE, 0, NULL, &rs, &r);
    for (int i = 0; i < N; i++) in[2*i] = in[2*i+1] = 0.01f * sinf(2.0f * 3.14159265f * hz * (float)i / 48000.0f);
    audio_buffer_t a = { .frameCount = N, .f32 = in }, b = { .frameCount = N, .f32 = out };
    (*h)->process(h, &a, &b);
    double e = 0; for (int i = N; i < 2 * N; i++) e += (double)out[i] * out[i];   /* second half: settled */
    AELI.release_effect(h);
    return 10.0 * log10(e);
}
int main(void) {
    double b0 = level(350, "0"),  b10 = level(350, "10");
    double p0 = level(3200, "0"), p10 = level(3200, "10");
    double f0 = level(60, "0"),   f10 = level(60, "10");
    printf("350Hz %+.2f dB  3.2kHz %+.2f dB  60Hz %+.2f dB\n", b10 - b0, p10 - p0, f10 - f0);
    if (b10 - b0 < 4.0 || b10 - b0 > 5.5) return 1;
    if (p10 - p0 > -5.0 || p10 - p0 < -6.5) return 1;
    if (f10 - f0 > 1.0 || f10 - f0 < -1.0) return 1;   /* bass region left alone */
    return 0;
}
X
"$CC" -std=gnu11 -O1 -Wall -Wextra -Wno-unused-parameter -Wno-sign-compare -Werror \
  -I"$T/inc" -I"$ROOT/src/DSP" -I"$ROOT/src/DSP_AIDL" "$T/drv.c" -lm -o "$T/drv" || fail "does not compile"
out="$("$T/drv")" || fail "response off target: $out"
echo "PASS DSP voice tone ($out)"
)

t_gms_freeze_list_runtime() (
# Runtime: gms_freeze touches GMS component names only - never words from a comment that
# slipped into a list - and cleans junk rows an older build left in its state file.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL gms freeze list: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/bin"
printf 'gms_freeze=safe\n' > "$T/mod/config/governor.conf"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
echo "$*" >> "$PM_LOG"
exit 0
X
chmod +x "$T/bin/pm"
printf '%s\n' 'no|enabled' 'needed|enabled' 'com.google.android.gms/.feedback.FeedbackAsyncService|enabled' > "$T/state"
PATH="$T/bin:$PATH" PM_LOG="$T/pm.log" MODDIR="$T/mod" ASB_GMS_STATE="$T/state" \
  sh "$ROOT/runtime/asb_gms_freeze.sh" > "$T/out" </dev/null
grep -q 'safe - 9 component' "$T/out" || { cat "$T/out"; fail "safe level must process exactly 9 components"; }
grep 'disable' "$T/pm.log" | grep -v 'com.google.android.gms/\.' && fail "pm disable called on a non-component"
grep -q '^enable no$\|^enable needed$' "$T/pm.log" && fail "junk rows were re-enabled instead of dropped"
grep -v '^com.google.android.gms/' "$T/state" && fail "junk rows survived in the state file"
[ "$(grep -c . "$T/state")" -eq 9 ] || fail "state must hold the 9 safe components"
echo "PASS gms freeze acts on component names only"
)

t_gms_trim_levels_runtime() (
# Runtime: lowering gms_trim undoes what strict did.
# strict removes GMS from the (persisted) Doze exemption list and denies RUN_ANY_IN_BACKGROUND;
# stock and lite used to leave both in place.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL gms trim levels: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
W="$WLFILE"
case "$3" in
  '') cat "$W" 2>/dev/null ;;
  -*) grep -v ",${3#-}," "$W" > "$W.n"; mv "$W.n" "$W" ;;
  +*) echo "system,${3#+},10147" >> "$W" ;;
esac
S
printf '#!/bin/sh\necho "$*" >> "$OPLOG"\n' > "$T/bin/cmd"
printf '#!/bin/sh\n:\n' > "$T/bin/am"
printf '#!/bin/sh\necho package:com.google.android.gms\n' > "$T/bin/pm"
chmod +x "$T/bin/"*
run() {
  echo "gms_trim=$1" > "$T/mod/config/governor.conf"
  WLFILE="$T/wl" OPLOG="$T/ops" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_GMS_MARK="$T/mark" \
    sh "$ROOT/runtime/asb_gms_trim.sh" >/dev/null 2>&1
}
echo "system,com.google.android.gms,10147" > "$T/wl"
run strict
grep -q 'com.google.android.gms' "$T/wl" && f "strict did not remove GMS from the exemption list"
[ -f "$T/mark" ] || f "strict did not mark the removal"
: > "$T/ops"; run lite
grep -q ',com.google.android.gms,' "$T/wl" || f "lite left GMS outside the exemption list"
grep -q 'RUN_ANY_IN_BACKGROUND allow' "$T/ops" || f "lite kept strict's RUN_ANY_IN_BACKGROUND deny"
run strict; run stock
grep -q ',com.google.android.gms,' "$T/wl" || f "stock left GMS outside the exemption list"
[ "$(grep -c gms "$T/wl")" = 1 ] || f "GMS added twice"
# Old install: no marker, GMS missing at stock -> put back.
: > "$T/wl"; rm -f "$T/mark"; run stock
grep -q ',com.google.android.gms,' "$T/wl" || f "pre-marker install not healed at stock"
# Plan 4: with the Infirmary push fix on, strict leaves GMS exempt and unrestricted.
printf 'com.google.android.gms|1\n' > "$T/push"; rm -f "$T/mark"; : > "$T/ops"
echo "gms_trim=strict" > "$T/mod/config/governor.conf"
o="$(WLFILE="$T/wl" OPLOG="$T/ops" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_GMS_MARK="$T/mark" ASB_NF_PUSHF="$T/push" \
  sh "$ROOT/runtime/asb_gms_trim.sh" 2>/dev/null)"
grep -q ',com.google.android.gms,' "$T/wl" || f "strict removed GMS despite the push fix"
[ -f "$T/mark" ] && f "strict marked a removal it did not make"
grep -q 'com.google.android.gms RUN_ANY_IN_BACKGROUND ignore' "$T/ops" && f "strict restricted GMS despite the push fix"
grep -q 'PSEUDO_LOCATION_REPORTING ignore' "$T/ops" || f "lite savings dropped under the push fix"
case "$o" in *"push fix on"*) : ;; *) f "strict did not say why GMS stays exempt: $o" ;; esac
[ "$fail" = 0 ] && echo "PASS gms trim levels"
exit "$fail"
)

t_gnss_foreground_contract() (
# Contract: gnss_trim restricts BOTH location ops in self-healing FOREGROUND mode,
# records per-op state, and every restore path (off-switch, hourly loop, uninstall)
# parses both the legacy pkg|mode and the current pkg|op|mode record shapes.
#
# Why: two field-visible defects.
#   1. Only COARSE_LOCATION was set with mode "ignore". GNSS drain is a FINE fix, and
#      "ignore" is sticky - it survives the process being promoted. The restore loop ran
#      only from the screen-off hourly cycle, so a navigation app opened after an
#      overnight trim had no location until the next screen-off pass (user report: fix
#      lost mid-drive, recovered at reboot).
#   2. uninstall replayed every record as COARSE_LOCATION regardless of the op.
# MODE_FOREGROUND denies cached processes and allows promoted ones automatically -
# Android flips it with the process state, so no restore timing can strand an app.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
GNSS="$ROOT/runtime/asb_gnss_trim.sh"
UNINSTALL="$ROOT/uninstall.sh"
fail() { echo "FAIL gnss foreground contract: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in ${1#$ROOT/}"; }
absent() { grep -Fq "$2" "$1" && fail "forbidden [$2] in ${1#$ROOT/}" || true; }

[ -f "$GNSS" ] || fail "asb_gnss_trim.sh not found"

# The trim loop covers both ops and uses the self-healing mode.
need "$GNSS" 'for _lop in COARSE_LOCATION FINE_LOCATION; do'
need "$GNSS" 'appops set "$_p" "$_lop" foreground'
absent "$GNSS" 'appops set "$_p" COARSE_LOCATION ignore'

# An app already on ignore/deny/foreground asked for it itself: never rewritten.
need "$GNSS" 'case "$_prev" in ignore|deny|foreground) continue ;; esac'

# State records are per-op: pkg|op|mode.
need "$GNSS" 'printf '"'"'%s|%s|%s\n'"'"' "$_p" "$_lop" "$_prev"'

# Both restore loops in the trim script parse the pipe-bearing record shape and
# sanitise the op name.
[ "$(grep -cF '*"|"*) _rop=' "$GNSS")" -ge 2 ] || fail "gnss restore loops do not parse pkg|op|mode"
[ "$(grep -cF 'COARSE_LOCATION|FINE_LOCATION' "$GNSS")" -ge 2 ] || fail "op sanitiser missing in gnss restores"

# Navigator/safety exclusions must survive any refactor of this file.
need "$GNSS" '*navi*|*waze*|*yandex*'
need "$GNSS" '*emergency*|*sos*|*safety*'

# uninstall.sh restores per-op too, and the record guard admits the pipe character.
need "$UNINSTALL" 'case "$_rop" in COARSE_LOCATION|FINE_LOCATION) : ;; *) _rop="COARSE_LOCATION" ;; esac'
need "$UNINSTALL" 'appops set "$_rp" "$_rop" "$_rm"'
[ "$(grep -cF 'appops set "$_rp" "$_rop" "$_rm"' "$UNINSTALL")" -ge 2 ] \
  || fail "uninstall has two gnss restore blocks; both must be op-aware"

echo "PASS gnss foreground contract"
)

t_gnss_trim_runtime() (
# Runtime: GNSS trim reads current location-dump formats and real process state.
#
# Android 12+ names location callers as "10234/com.foo[tag]", not "package=com.foo", and
# `dumpsys activity processes` prints "cached=false" on every record, so the old parse
# found nothing and the old state check said "cached" for apps in any state. Stubs replay
# both formats plus an event log that must be ignored.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL gnss runtime: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime" "$T/d"
cp "$ROOT/runtime/asb_procstate.sh" "$T/mod/runtime/"
echo "gnss_trim=1" > "$T/mod/config/governor.conf"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
case "$1" in
  deviceidle) echo false ;;
  location) cat <<'L'
  gps provider:
    registrations:
      10700/com.example.weather[loc] (fine) Request[@+10m0s HIGH_ACCURACY]
      10701/com.example.walk Request[@+1s HIGH_ACCURACY]
      10702/com.example.navi.app Request[@+1s HIGH_ACCURACY]
      10703/com.example.foobar Request[@+1m]
    package=com.example.legacy
  Event Log:
    10:00:01 +registration 10704/com.example.gone Request[...]
L
  ;;
  activity) cat <<'A'
  #40: fg     TOP  LCMNFU  ---- 1111:com.example.walk/u0a701
  #20: cch+5  CEM  ----    ---- 2222:com.example.weather/u0a700
  #19: cch+7  CEM  ----    ---- 3333:com.example.legacy/u0a705
  #18: cch+9  CEM  ----    ---- 4444:com.example.gone/u0a704
  #17: cch+9  CEM  ----    ---- 5555:com.example.navi.app/u0a702
A
  ;;
esac
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
printf 'package:com.example.weather\npackage:com.example.walk\npackage:com.example.navi.app\npackage:com.example.foo\npackage:com.example.legacy\npackage:com.example.gone\n'
S
cat > "$T/bin/appops" <<'S'
#!/bin/sh
case "$1" in
  get) echo "$3: allow" ;;
  set) echo "$*" >> "$OPLOG" ;;
esac
S
chmod +x "$T/bin/"*
OPLOG="$T/ops" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_GNSS_DIR="$T/d" \
  sh "$ROOT/runtime/asb_gnss_trim.sh" >/dev/null 2>&1
touch "$T/ops"
grep -q 'set com.example.weather FINE_LOCATION foreground' "$T/ops" || f "cached caller in uid/pkg form not trimmed"
grep -q 'set com.example.legacy COARSE_LOCATION foreground' "$T/ops" || f "legacy package= form not read"
grep -q 'com.example.walk' "$T/ops" && f "foreground app trimmed"
grep -q 'com.example.navi' "$T/ops" && f "navigation app trimmed"
grep -q 'com.example.gone' "$T/ops" && f "event-log entry treated as a live request"
grep -q 'com.example.foobar' "$T/ops" && f "substring third-party match"
[ "$fail" = 0 ] && echo "PASS gnss trim runtime"
exit "$fail"
)

t_keep_list_guards_runtime() (
# Runtime (fix154): an app ticked in the Doze picker is kept awake by every ASB tweak.
#
# The picker says "ticked apps stay exempt from Doze". Two other battery tweaks could still
# hold such an app back: the wakelock watcher (restricted standby bucket) when the Doze
# trim is off, and background trimming (the "rare" bucket and memory trims for heavy apps
# such as Facebook or Instagram). The REAL functions run on mocked am/dumpsys.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL keep list guards: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
cat > "$T/bin/am" <<'S'
#!/bin/sh
case "$1" in
  get-standby-bucket) echo 40 ;;
  *) echo "$*" >> "$AM_LOG" ;;
esac
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
case "$1:${2:-}" in
  batterystats:*) printf '  All partial wake locks:\n  Wake lock u0a750 Sync: 55m 0s 1ms (9 times) realtime\n' ;;
  activity:*) echo '  #18: cch+ 5 CEM  ----    ---- 5680:com.facebook.katana/u0a750' ;;
  deviceidle:whitelist) echo 'system,com.google.android.gms,10146' ;;
  deviceidle:*) echo false ;;
esac
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
echo 'package:com.facebook.katana uid:10750'
S
printf '#!/bin/sh\necho "No operations."\n' > "$T/bin/appops"
printf '#!/bin/sh\necho 4242\n' > "$T/bin/pidof"
chmod +x "$T/bin/"*
echo com.facebook.katana > "$T/d/doze_whitelist_keep"
echo "wakelock_action=1" > "$T/mod/config/governor.conf"
printf 'awake_pct_screenoff=40\nawake_window_min=90\n' > "$T/state"
AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
  sh "$ROOT/runtime/asb_wakelock_watch.sh" > "$T/out" 2>&1
grep -q 'com.facebook.katana restricted' "$T/am.log" 2>/dev/null && f "the wakelock watcher restricted an app ticked to stay awake"
rm -f "$T/d/doze_whitelist_keep"; : > "$T/am.log"
AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
  sh "$ROOT/runtime/asb_wakelock_watch.sh" > "$T/out" 2>&1
grep -q 'com.facebook.katana restricted' "$T/am.log" || f "without the tick the holder is not restricted - the test no longer tells the two apart"
S="$ROOT/service.sh"
{ sed -n '/^asb_bg_bucket_set() {/,/^}/p' "$S"; sed -n '/^asb_bg_bucket_demote_idle() {/,/^}/p' "$S"; sed -n '/^asb_bg_trim_pkg() {/,/^}/p' "$S"; } > "$T/bg.sh"
grep -q 'ASB_DOZE_KEEP' "$T/bg.sh" || f "background trim functions not found"
echo com.facebook.katana > "$T/keep"; : > "$T/am.log"
AM_LOG="$T/am.log" PATH="$T/bin:$PATH" ASB_DOZE_KEEP="$T/keep" ASB_BG_BUCKETS_ORIG="$T/orig" sh -c '
  ASB_BG_BUCKETS_ORIG="$ASB_BG_BUCKETS_ORIG"; asb_bg_trim_is_top() { return 1; }; . "$1"
  asb_bg_bucket_demote_idle com.facebook.katana rare
  asb_bg_bucket_demote_idle com.instagram.android rare
  asb_bg_trim_pkg com.facebook.katana 40
  asb_bg_trim_pkg com.instagram.android 40' x "$T/bg.sh"
grep -q 'set-standby-bucket com.facebook.katana' "$T/am.log" && f "background trim demoted a ticked app"
grep -q 'send-trim-memory.*4242' "$T/am.log" || f "background trim stopped trimming other apps"
grep -q 'set-standby-bucket com.instagram.android rare' "$T/am.log" || f "background trim stopped demoting other apps"
[ "$(grep -c 'send-trim-memory' "$T/am.log")" = 1 ] || f "a ticked app got a memory trim: $(cat "$T/am.log")"
[ "$fail" = 0 ] && echo "PASS keep list guards: ticked apps are never restricted by the wakelock watcher nor trimmed in the background"
exit "$fail"
)

t_lpm_gate_contract() (
# Modem-wakeup-gate observability contract: the night gate must gate exactly the radio
# wake sources a fixture exposes, record+restore them all, and ALWAYS leave a result
# file behind - including the "ran but matched zero nodes" case, which on a CPH2745 is
# the difference between "tweak is working, kernel hides the nodes" and "tweak never ran".
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_lpm.sh"
DIAG="$ROOT/system/bin/asbdiag"
fail() { echo "FAIL lpm gate contract: $*" >&2; exit 1; }

[ -f "$SRC" ] || fail 'runtime/asb_lpm.sh missing'
sh -n "$SRC"

# --- source pins ---
grep -qF 'ASB_LPM_SYSCLASS:-/sys/class' "$SRC" || fail 'sysfs root not injectable for fixtures'
grep -qF '/data/adb/asb/lpm_gate_result' "$SRC" || fail 'gate result file missing'
grep -qF '_g_ws=$((_g_ws + 1))' "$SRC" || fail 'wakeup-class counter missing'
grep -qF '_g_if=$((_g_if + 1))' "$SRC" || fail 'interface counter missing'
grep -qF '"$_SYSCLASS"/wakeup/wakeup*' "$SRC" || fail 'wakeup glob not using the injected root'
grep -qF '"$_SYSCLASS"/net/rmnet*' "$SRC" || fail 'rmnet glob not using the injected root'
grep -qF '"$_SYSCLASS"/net/wlan*' "$SRC" || fail 'wlan glob not using the injected root'
# The restore path must honour the same injected root, or fixtures test a different file.
grep -qF '"$_SYSCLASS/net/$_n/device/power/wakeup"' "$SRC" || fail 'restore path not using the injected root'

# --- diag pins: the result must be visible where a user looks ---
grep -qF 'lpm_gate_result' "$DIAG" || fail 'asbdiag never reads the gate result'
grep -qF 'last modem wakeup gate:' "$DIAG" || fail 'asbdiag gate NOTE missing'
grep -qF 'ran and found nothing to gate' "$DIAG" || fail 'asbdiag zero-match NOTE missing'
cmp -s "$DIAG" "$ROOT/tools/asb_diag.sh" || fail 'asbdiag and tools/asb_diag.sh diverged'

# --- executable fixture: the REAL gate/restore functions against a synthetic sysfs ---
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Extract the variable block plus both functions (two top-level closing braces).
awk '/^_ASB_WAKEUP_STATE=\/data\/adb\/asb\/lpm_wakeup_prev$/{f=1} f{print} f&&/^}$/{c++; if(c==3) exit}' "$SRC" \
  | sed "s|/data/adb/asb|$TMP/asb|g" > "$TMP/lpm.sh"
[ -s "$TMP/lpm.sh" ] || fail 'function block not found'
grep -q '_lpm_wakeup_gate()' "$TMP/lpm.sh" || fail 'gate function not extracted'
grep -q '_lpm_wakeup_restore()' "$TMP/lpm.sh" || fail 'restore function not extracted'

SYS="$TMP/sys/class"
mkdir -p "$SYS/wakeup/wakeup0/device/power" "$SYS/wakeup/wakeup1/device/power" \
         "$SYS/net/rmnet_data3/device/power" "$SYS/net/wlan0/device/power" \
         "$SYS/net/lo/device/power" "$TMP/asb"
printf 'IPA_CLIENT_APPS_WAN_LOW_LAT_CONS\n' > "$SYS/wakeup/wakeup0/name"
printf 'enabled\n' > "$SYS/wakeup/wakeup0/device/power/wakeup"
printf 'pm8xxx_rtc_alarm\n' > "$SYS/wakeup/wakeup1/name"
printf 'enabled\n' > "$SYS/wakeup/wakeup1/device/power/wakeup"
printf 'enabled\n' > "$SYS/net/rmnet_data3/device/power/wakeup"
printf 'enabled\n' > "$SYS/net/wlan0/device/power/wakeup"
printf 'enabled\n' > "$SYS/net/lo/device/power/wakeup"

export ASB_LPM_SYSCLASS="$SYS"
. "$TMP/lpm.sh"

# Gate: only the radio sources flip, everything is recorded, the result file appears.
_lpm_wakeup_gate disabled
[ "$(cat "$SYS/wakeup/wakeup0/device/power/wakeup")" = 'disabled' ] || fail 'IPA wakeup source not gated'
[ "$(cat "$SYS/wakeup/wakeup1/device/power/wakeup")" = 'enabled' ] || fail 'non-radio wakeup source was touched'
[ "$(cat "$SYS/net/rmnet_data3/device/power/wakeup")" = 'disabled' ] || fail 'rmnet interface not gated'
[ "$(cat "$SYS/net/wlan0/device/power/wakeup")" = 'disabled' ] || fail 'wlan interface not gated'
[ "$(cat "$SYS/net/lo/device/power/wakeup")" = 'enabled' ] || fail 'lo was touched'

ST="$TMP/asb/lpm_wakeup_prev"
[ -f "$ST" ] || fail 'wakeup state file not written'
[ "$(wc -l < "$ST" | tr -d ' ')" = '3' ] || fail 'state file must hold all 3 gated nodes'
grep -q '^rmnet_data3=enabled$' "$ST" || fail 'rmnet baseline not recorded'
grep -q '^wlan0=enabled$' "$ST" || fail 'wlan baseline not recorded'
grep -q '^/.*wakeup0.*/power/wakeup=enabled$' "$ST" || fail 'IPA device baseline not recorded as a path'

GR="$TMP/asb/lpm_gate_result"
[ -f "$GR" ] || fail 'gate result file not written'
grep -q 'action=disabled' "$GR" || fail 'result action wrong'
grep -q 'wakeup_nodes=1' "$GR" || fail 'result must count 1 wakeup-class node'
grep -q 'net_ifaces=2' "$GR" || fail 'result must count 2 interfaces'

# A second pass must not overwrite the real baselines with self-written values.
_lpm_wakeup_gate disabled
grep -q '^rmnet_data3=enabled$' "$ST" || fail 'second pass clobbered the rmnet baseline'
[ "$(wc -l < "$ST" | tr -d ' ')" = '3' ] || fail 'second pass duplicated state entries'

# Restore: everything back, state file gone.
_lpm_wakeup_restore
[ "$(cat "$SYS/wakeup/wakeup0/device/power/wakeup")" = 'enabled' ] || fail 'IPA wakeup source not restored'
[ "$(cat "$SYS/net/rmnet_data3/device/power/wakeup")" = 'enabled' ] || fail 'rmnet not restored'
[ "$(cat "$SYS/net/wlan0/device/power/wakeup")" = 'enabled' ] || fail 'wlan not restored'
[ ! -f "$ST" ] || fail 'state file not removed after restore'

# A failed baseline save must leave the node untouched and report failure.
_orig_state="$_ASB_WAKEUP_STATE"
_ASB_WAKEUP_STATE="$TMP/missing/ledger"
if _lpm_wakeup_gate disabled; then fail 'failed baseline save reported success'; fi
[ "$(cat "$SYS/net/wlan0/device/power/wakeup")" = enabled ] || fail 'node changed without baseline'
_ASB_WAKEUP_STATE="$_orig_state"
# An unavailable node retains the ledger for recovery and returns failure.
printf 'wlan_missing=enabled\n' > "$ST"
if _lpm_wakeup_restore; then fail 'missing restore target reported success'; fi
[ -f "$ST" ] || fail 'failed restore discarded its ledger'
rm -f "$ST"

# Exercise the complete transition: an unavailable wakeup node must not block
# independent radio and TCP restoration, and its ledger must remain retryable.
python3 - "$SRC" "$TMP" <<'PY' || fail 'independent LPM recovery after wakeup failure'
import os, pathlib, subprocess, sys
src, root = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]) / 'transition'
for name in ('mod/config', 'mod/profiles', 'asb', 'dev', 'sys/net/ipv4', 'bin'):
    (root / name).mkdir(parents=True, exist_ok=True)
(root/'mod/features.conf').write_text('LPM=1\n')
(root/'mod/config/governor.conf').write_text('radio_policy_enable=1\n')
(root/'mod/profiles/balanced.sh').write_text('NET_TCP_KEEPIDLE=600\n')
(root/'asb/lpm_baseline.conf').write_text('BASE_MDAO=1\nBASE_KEEPIDLE=300\nBASE_KEEPINTVL=75\nBASE_KEEPPROBES=9\n')
(root/'asb/lpm_wakeup_prev').write_text('missing=enabled\n')
names = ('tcp_keepalive_time', 'tcp_keepalive_intvl', 'tcp_keepalive_probes')
for name in names: (root/'sys/net/ipv4'/name).write_text('5\n')
settings = root/'bin/settings'
settings.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "' + str(root/'calls') + '"\n')
settings.chmod(0o755)
script = src.read_text().replace('/data/adb/asb', str(root/'asb')).replace('/dev/.asb', str(root/'dev')).replace('/proc/sys', str(root/'sys'))
(root/'lpm.sh').write_text(script)
env = dict(os.environ, MODDIR=str(root/'mod'), ASB_LPM_SYSCLASS=str(root/'sysclass'), PATH=str(root/'bin')+':'+os.environ['PATH'])
r = subprocess.run(['sh', str(root/'lpm.sh'), 'normal'], env=env, capture_output=True)
assert r.returncode != 0 and (root/'asb/lpm_wakeup_prev').exists()
assert 'put global mobile_data_always_on 1' in (root/'calls').read_text()
assert [(root/'sys/net/ipv4'/n).read_text().strip() for n in names] == ['600', '75', '9']
PY

# The CPH2745 case: a kernel that exposes NOTHING gateable. The gate must still leave a
# result file saying so - this is the whole point of the change.
SYS2="$TMP/sys2/class"
mkdir -p "$SYS2/net" "$SYS2/wakeup"
ASB_LPM_SYSCLASS="$SYS2"
export ASB_LPM_SYSCLASS
. "$TMP/lpm.sh"
_lpm_wakeup_gate disabled
[ -f "$GR" ] || fail 'zero-match pass left no result file'
grep -q 'wakeup_nodes=0' "$GR" || fail 'zero-match pass must report wakeup_nodes=0'
grep -q 'net_ifaces=0' "$GR" || fail 'zero-match pass must report net_ifaces=0'
[ ! -f "$ST" ] || fail 'zero-match pass must not invent a state file'

echo 'lpm gate contract: OK'
)

t_lte_bulk_runtime() (
# Runtime (fix131): a download is not light traffic. Field OP15 (25429): with "5G only when
# needed" the phone sat on LTE for 20-90 minutes at a time with the screen on, through a
# 17-minute download at 2-7 Mbit/s - the give-back wanted one window over 12 Mbit/s, which an
# LTE cell near its own limit never shows - and the screen-off mode switched to LTE in the
# middle of a 5-9 Mbit/s download. Checked here with the REAL script:
#   light mode: drop only under 2 Mbit/s; demand in 4 of the last 6 windows at 3 Mbit/s,
#               or two windows in a row over 12 Mbit/s, give 5G back (V66: a 10-30 s feed
#               burst does not); the LTE-held tick is 10 s;
#   screen off: a transfer window keeps 5G; a stream still switches; a transfer starting
#               on LTE gives 5G back and holds it; a light record kept at screen-off is
#               watched the same way.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
fail=0; f() { echo "FAIL lte bulk: $*" >&2; fail=1; }
cleanup() { for p in "$T/st/lte_screenoff.pid" "$T/st/lte_light.pid"; do [ -f "$p" ] && kill "$(cat "$p")" 2>/dev/null; done; rm -rf "$T"; }
trap cleanup EXIT
mkdir -p "$T/bin" "$T/st" "$T/mod/config" "$T/net/rmnet_data2/statistics"
cat > "$T/bin/cmd" <<'S'
#!/bin/sh
case "$2" in
  get-allowed-network-types-for-users) cat "$MASK" ;;
  set-allowed-network-types-for-users) shift 2; [ "$1" = -s ] && shift 2; echo "$1" > "$MASK" ;;
esac
S
printf '#!/bin/sh\necho 1\n' > "$T/bin/settings"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
echo "id=1 simSlotIndex=0"
echo "mCallState=0"
cat "$WAKEF" 2>/dev/null
S
cat > "$T/bin/ip" <<'S'
#!/bin/sh
echo "1.1.1.1 via 10.0.0.1 dev rmnet_data2 src 10.0.0.2 uid 0"
S
printf '#!/bin/sh\necho 1\n' > "$T/bin/getprop"
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" MASK="$T/mask" MODDIR="$T/mod" ASB_LTE_STATE_DIR="$T/st" \
       ASB_STATE_FILE="$T/state" WAKEF="$T/wake" ASB_NET_SYS="$T/net" ASB_LTE_SETTLE_S=0
L="$ROOT/runtime/asb_lte_screenoff.sh"
NR_ON=11011111110000000001; NR_OFF=1011111110000000001; NR_ON_DEC=916481
SAVE="$T/st/lte_screenoff.saved"
mask() { cat "$MASK"; }
cfg() { printf 'net_screen_off_lte=%s\nnet_lte_light=%s\n' "$1" "$2" > "$T/mod/config/governor.conf"; }
rx() { echo "$1" > "$T/net/rmnet_data2/statistics/rx_bytes"; echo 0 > "$T/net/rmnet_data2/statistics/tx_bytes"; }
sed '/^case "\$1" in$/,$d' "$L" > "$T/hdr.sh"
ticks() { sh -c '. "$1/hdr.sh"; shift; _lowN=0; _busyN=0; for k in "$@"; do _light_tick "$k"; done' _ "$T" "$@"; }
fresh() { sh "$L" restore >/dev/null 2>&1; rm -f "$SAVE" "$T/st/lte_light.hold" "$T/st/lte_screenoff.log"; echo "$NR_ON" > "$MASK"; }

# ---- light mode (screen on) ------------------------------------------------------------
cfg 0 1; printf 'screen=1\nsmart_app_hint=2\n' > "$T/state"; echo "mWakefulness=Awake" > "$WAKEF"
export ASB_LTE_LIGHT_LOW_TICKS=3
fresh; ticks 2500 2500 2500
[ "$(mask)" = "$NR_ON" ] || f "dropped 5G at 2.5 Mbit/s (the drop mark is 2 Mbit/s now)"
ticks 1500 1500 1500
[ "$(mask)" = "$NR_OFF" ] || f "three windows under 2 Mbit/s did not drop to LTE"
ticks 3500 800 3500 900
[ "$(mask)" = "$NR_OFF" ] || f "single busy windows (not in a row) gave 5G back"
ticks 3500 3500
[ "$(mask)" = "$NR_OFF" ] || f "a 20 s feed burst (two busy windows) gave 5G back"
ticks 20000 4000 20000 900
[ "$(mask)" = "$NR_OFF" ] || f "single fast windows (a feed prefetch) gave 5G back"
ticks 3500 3500 900 3500 3500
[ "$(mask)" = "$NR_ON" ] || f "demand in 4 of 5 windows (a download held on LTE) did not give 5G back"
grep -q 'light: 3500 kbit/s sustained, busy in 4 of the last 5 windows - 5G back' "$T/st/lte_screenoff.log" || f "sustained give-back not logged: $(tail -n 2 "$T/st/lte_screenoff.log")"
[ -s "$T/st/lte_light.hold" ] || f "no hold after the sustained give-back"
rm -f "$T/st/lte_light.hold"; ticks 1500 1500 1500
[ "$(mask)" = "$NR_OFF" ] || f "light traffic after the hold did not drop to LTE again"
ticks 20000 20000
[ "$(mask)" = "$NR_ON" ] || f "two fast windows in a row did not give 5G back"
grep -q 'light: 20000 kbit/s over 2 windows in a row - 5G back' "$T/st/lte_screenoff.log" || f "fast give-back not logged"
rm -f "$T/st/lte_light.hold"; ticks 1500 1500 1500
bs="$(sh -c '. "$1/hdr.sh"; _lbursts=0; for k in 3500 900 3500 900; do _light_tick "$k"; done; _light_bursts_note' _ "$T"; grep -c 'light: 2 busy window(s) of a feed burst stayed on LTE' "$T/st/lte_screenoff.log")"
[ "$bs" = 1 ] || f "short bursts kept on LTE not counted"
[ "$(mask)" = "$NR_OFF" ] || f "the burst count changed the link"
fresh; echo nr > "$T/labradio"
ASB_LTE_LAB_FILE="$T/labradio" sh -c '. "$1/hdr.sh"; _lowN=0; for k in 100 100 100 100; do _light_tick "$k"; done' _ "$T"
[ "$(mask)" = "$NR_ON" ] || f "LTE chosen during a Smart lab block with 5G allowed"
rm -f "$T/labradio"
ASB_LTE_LAB_FILE="$T/labradio" sh -c '. "$1/hdr.sh"; _lowN=0; for k in 100 100 100; do _light_tick "$k"; done' _ "$T"
[ "$(mask)" = "$NR_OFF" ] || f "light traffic did not choose LTE once the lab block ended"
grep -q 'if \[ -f "\$SAVE" \] && \[ "\$(_saved_reason)" = "light" \] && \[ "\$(cat "\$LABF" 2>/dev/null)" = nr \]; then' "$L" || f "a held LTE record is not given back for a lab 5G block"
ltk="$(sh -c '. "$1/hdr.sh"; echo "$LIGHT_TICK_LTE_S"' _ "$T")"
[ "$ltk" = 10 ] || f "LTE-held tick is $ltk s, want 10"
ltk="$(ASB_LTE_LIGHT_TICK_S=1 sh -c '. "$1/hdr.sh"; echo "$LIGHT_TICK_LTE_S"' _ "$T")"
[ "$ltk" = 1 ] || f "LTE-held tick longer than the normal tick ($ltk)"

# ---- screen off ------------------------------------------------------------------------
# 1 s windows: stream mark 16 KiB/s (~128 kbit/s), transfer mark 3000 kbit/s (~375 KiB/s).
# dev60: a 4 s hold. With 2 s the waits for the mask and the log line above could use up the
# whole hold on a loaded runner, and the in-hold check below then saw a legitimate switch.
export ASB_LTE_DELAY_S=1 ASB_LTE_OFF_MIN_KIB=16 ASB_LTE_OFF_BULK_HOLD_S=4
cfg 1 0; echo screen=0 > "$T/state"; echo "mWakefulness=Asleep" > "$WAKEF"
fresh; b=1000000; rx $b
sh "$L" arm
# A transfer: ~8 Mbit/s for three windows - 5G stays.
i=0; while [ "$i" -lt 16 ] && ! grep -q 'is a transfer' "$T/st/lte_screenoff.log" 2>/dev/null; do
  b=$((b + 500000)); rx $b; sleep 0.5; i=$((i + 1)); done
for _ in 1 2 3 4; do b=$((b + 500000)); rx $b; sleep 0.5; done
[ -f "$SAVE" ] && f "switched to LTE in the middle of a transfer"
grep -q 'is a transfer - 5G kept' "$T/st/lte_screenoff.log" || f "kept-for-transfer not logged"
[ "$(grep -c 'is a transfer' "$T/st/lte_screenoff.log")" = 1 ] || f "transfer note logged more than once per screen-off"
# The transfer ends, a stream goes on (~100 KiB/s): LTE.
i=0; while [ "$i" -lt 12 ] && [ ! -f "$SAVE" ]; do b=$((b + 50000)); rx $b; sleep 0.5; i=$((i + 1)); done
[ -f "$SAVE" ] || f "a stream after the transfer did not switch to LTE"
# The watcher saves the 5G mask first and writes the LTE mask right after; under a loaded CI
# runner the check can land between the two (CI run of 2026-11-15). Wait briefly for the mask.
i=0; while [ "$i" -lt 30 ] && [ "$(mask)" != "$NR_OFF" ]; do sleep 0.1; i=$((i + 1)); done
[ "$(mask)" = "$NR_OFF" ] || f "mask not LTE for the stream"
# A transfer starts on LTE: 5G back, then held.
i=0; while [ "$i" -lt 12 ] && [ -f "$SAVE" ]; do b=$((b + 600000)); rx $b; sleep 0.5; i=$((i + 1)); done
[ -f "$SAVE" ] && f "a transfer on LTE did not give 5G back"
i=0; while [ "$i" -lt 30 ] && [ "$(mask)" != "$NR_ON" ]; do sleep 0.1; i=$((i + 1)); done
[ "$(mask)" = "$NR_ON" ] || f "mask not 5G after the transfer give-back"
# The state handback and its log line are separate watcher operations. Under a parallel
# regression the saved file can disappear just before the line is flushed; wait briefly
# for that same required evidence instead of turning a valid handback into a host flake.
i=0; while [ "$i" -lt 20 ] && ! grep -q 'bulk: .* kbit/s with the screen off - 5G back for at least 4s' "$T/st/lte_screenoff.log" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done
grep -q 'bulk: .* kbit/s with the screen off - 5G back for at least 4s' "$T/st/lte_screenoff.log" || f "transfer give-back not logged"
# Inside the hold a stream does not switch back at once...
b=$((b + 50000)); rx $b; sleep 0.6
[ -f "$SAVE" ] && f "re-switched to LTE inside the hold"
# ...after it, it does.
i=0; while [ "$i" -lt 20 ] && [ ! -f "$SAVE" ]; do b=$((b + 50000)); rx $b; sleep 0.5; i=$((i + 1)); done
[ -f "$SAVE" ] || f "no LTE after the hold for a stream"
sh "$L" screen_on
[ -f "$T/st/lte_screenoff.pid" ] && f "screen_on left the screen-off watcher running"
[ "$(mask)" = "$NR_ON" ] || f "screen_on did not give a screen-off record back"

# A light record kept at screen-off (both modes on) is watched for transfers too.
cfg 1 1; fresh
printf '0|%s|light\n' "$NR_ON_DEC" > "$SAVE"; echo "$NR_OFF" > "$MASK"
b=5000000; rx $b
sh "$L" arm
[ -s "$T/st/lte_screenoff.pid" ] || f "no watcher over a light record kept at screen-off"
i=0; while [ "$i" -lt 12 ] && [ -f "$SAVE" ]; do b=$((b + 600000)); rx $b; sleep 0.5; i=$((i + 1)); done
[ -f "$SAVE" ] && f "a transfer over a kept light record did not give 5G back"
sh "$L" restore >/dev/null 2>&1

[ "$fail" = 0 ] && echo "PASS lte transfers keep 5G (light mode and screen off)"
exit "$fail"
)

t_ltpo_peak_force_runtime() (
# Runtime (V66 dev8): "Panel maximum on touch" with Force LTPO - the REAL helpers of
# runtime/asb_ltpo_touch.sh on a mocked `service`. The SurfaceFlinger mode asked for is the
# panel's highest one at the resolution in use (an FHD setting must not switch the phone back
# to 1.5K), released with an invalid id so the display manager's own policy returns, and a ROM
# that refuses three times is marked unsupported and left alone.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL ltpo peak force: $*" >&2; fail=1; }
H="$ROOT/runtime/asb_ltpo_touch.sh"
mkdir -p "$T/bin" "$T/st"
cat > "$T/bin/service" <<'S'
#!/bin/sh
echo "$*" >> "$SVC_LOG"
case "$4" in -1) echo "Result: Parcel(Error: 0xffffffea \"Invalid argument\")" ;; *) [ -f "$SVC_REFUSE" ] && echo "Result: Parcel(Error: 0xffffffff)" || echo "Result: Parcel(NULL)" ;; esac
S
chmod +x "$T/bin/service"
dump() {
  printf '    mActiveSfDisplayMode=DisplayMode{id=%s, width=%s, height=%s, xDpi=455.0, peakRefreshRate=60.000004, vsyncRate=60.000004}\n' "$1" "$2" "$3"
  printf '      DisplayMode{id=0, width=1272, height=2772, xDpi=455.0, peakRefreshRate=120.00001, vsyncRate=120.00001}\n'
  printf '      DisplayMode{id=1, width=1272, height=2772, xDpi=455.0, peakRefreshRate=60.000004, vsyncRate=60.000004}\n'
  printf '      DisplayMode{id=5, width=1272, height=2772, xDpi=455.0, peakRefreshRate=165.0, vsyncRate=165.0}\n'
  printf '      DisplayMode{id=6, width=1080, height=2354, xDpi=386.3, peakRefreshRate=120.00001, vsyncRate=120.00001}\n'
  printf '      DisplayMode{id=11, width=1080, height=2354, xDpi=386.3, peakRefreshRate=165.0, vsyncRate=165.0}\n'
  printf '      DisplayModeRecord{mMode={id=1, parentModeId=-1, sfModeId=0, flags=, width=1272, height=2772, fps=120.00001}}\n'
}
dump 1 1272 2772 > "$T/d15k.txt"; dump 7 1080 2354 > "$T/dfhd.txt"
sed -n '/^SFSTATE=/,/^_cleanup() {$/p' "$H" | sed '$d' > "$T/fns.sh"
grep -q '^_sf_force()' "$T/fns.sh" && grep -q '^_sf_release()' "$T/fns.sh" || f "helpers not extracted"
run() {   # $1 dump file, rest = shell
  _d="$1"; shift
  PATH="$T/bin:$PATH" SVC_LOG="$T/svc.log" SVC_REFUSE="$T/refuse" STATE_DIR="$T/st" DISPLAY_DUMP="$_d" \
    sh -c '. "$1"; shift; eval "$*"' _ "$T/fns.sh" "$@"
}
[ "$(run "$T/d15k.txt" _sf_mode)" = "5 165" ] || f "1.5K: wrong mode $(run "$T/d15k.txt" _sf_mode)"
[ "$(run "$T/dfhd.txt" _sf_mode)" = "11 165" ] || f "FHD: the mode would switch the resolution: $(run "$T/dfhd.txt" _sf_mode)"
: > "$T/svc.log"
# Owner's request 30.11: the order before a18a243d is restored - the Settings peak write first,
# then the SurfaceFlinger force (only with ltpo_peak_force=1). Whether either order changes the
# panel's lowest rate is not proven by this host check; it only pins the call order.
run "$T/d15k.txt" '_sf_force() { echo sf >> "$SVC_LOG"; }; _peak_write() { echo settings >> "$SVC_LOG"; }; PEAK_FORCE=1; MAX=165; HEARTBEAT="$STATE_DIR/hb"; _active' >/dev/null
printf 'settings\nsf\n' > "$T/order"; cmp -s "$T/svc.log" "$T/order" || f "touch did not write Settings before the SurfaceFlinger force: $(cat "$T/svc.log")"
: > "$T/svc.log"
# LT-02: without peak force no SurfaceFlinger call at all.
run "$T/d15k.txt" '_sf_force() { echo sf >> "$SVC_LOG"; }; _peak_write() { echo settings >> "$SVC_LOG"; }; PEAK_FORCE=0; MAX=165; HEARTBEAT="$STATE_DIR/hb"; _active' >/dev/null
printf 'settings\n' > "$T/order"; cmp -s "$T/svc.log" "$T/order" || f "PEAK_FORCE=0 still called SurfaceFlinger: $(cat "$T/svc.log")"
: > "$T/svc.log"
# LT-03: a refused Settings write leaves no heartbeat, a refused force returns 0 from _active
# but keeps its own failure accounting (three refusals still mark it unsupported, below).
run "$T/d15k.txt" '_sf_force() { echo sf >> "$SVC_LOG"; return 1; }; _peak_write() { echo settings >> "$SVC_LOG"; return 1; }; PEAK_FORCE=1; MAX=165; HEARTBEAT="$STATE_DIR/hb"; rm -f "$HEARTBEAT"; _active; echo "rc=$? hb=$([ -e "$HEARTBEAT" ] && echo yes || echo no)"' > "$T/o.txt"
grep -qx 'rc=0 hb=no' "$T/o.txt" && printf 'settings\nsf\n' | cmp -s - "$T/svc.log" || f "refusal path: $(cat "$T/o.txt") / $(cat "$T/svc.log")"
: > "$T/svc.log"
run "$T/d15k.txt" 'PEAK_FORCE=1; _sf_force; echo "rc=$? on=$SFON"' > "$T/o.txt"
grep -qx 'rc=0 on=1' "$T/o.txt" || f "force did not report success: $(cat "$T/o.txt")"
grep -qx 'call SurfaceFlinger 1035 i32 5' "$T/svc.log" || f "wrong SurfaceFlinger call: $(cat "$T/svc.log")"
grep -qx 'state=forced' "$T/st/ltpo_peak_force.state" && grep -qx 'hz=165' "$T/st/ltpo_peak_force.state" || f "state not published: $(cat "$T/st/ltpo_peak_force.state")"
: > "$T/svc.log"
run "$T/d15k.txt" 'PEAK_FORCE=1; _sf_force; _sf_release; echo "on=$SFON"' > "$T/o.txt"
grep -qx 'on=0' "$T/o.txt" && grep -qx 'call SurfaceFlinger 1035 i32 -1' "$T/svc.log" || f "release did not clear the forced mode: $(cat "$T/svc.log")"
: > "$T/svc.log"
run "$T/d15k.txt" '_sf_release; echo ok' >/dev/null
[ -s "$T/svc.log" ] && f "a release without a force called SurfaceFlinger"
touch "$T/refuse"
run "$T/d15k.txt" 'PEAK_FORCE=1; _sf_force; _sf_force; _sf_force; echo "pf=$PEAK_FORCE"' > "$T/o.txt"
grep -qx 'pf=0' "$T/o.txt" && [ -f "$T/st/ltpo_peak_force.unsupported" ] || f "a refusing ROM was not marked unsupported: $(cat "$T/o.txt")"
grep -qx 'state=unsupported' "$T/st/ltpo_peak_force.state" || f "unsupported not published"
grep -q '^  _sf_release$' "$H" || f "the watcher does not release the mode on exit"
grep -q "if \[ \"\$(_cfg ltpo_peak_force)\" = 1 \] && \[ ! -f \"\$SFUNSUP\" \]" "$H" || f "peak force not gated by its switch and the unsupported marker"
A="$ROOT/runtime/asb_ltpo_apply.sh"
grep -q "service call SurfaceFlinger 1035 i32 -1" "$A" || f "stopping the watcher does not release a forced mode"
grep -q '^  touch-restart)$' "$A" && grep -q '^  peak)$' "$A" || f "apply script lacks touch-restart/peak"
[ "$fail" = 0 ] && echo "PASS ltpo peak force: highest mode at the resolution in use, released by an invalid id, refusals marked unsupported, released on exit"
exit "$fail"
)

t_lte_light_flap_runtime() (
# Runtime (fix154): "5G only when needed" stops flapping while the phone is in active use.
#
# Two field days on an OP15 (fix150, fix153): after every 10-minute hold the watcher went
# back to LTE as soon as three quiet minutes had passed, and while feeds were being scrolled
# 5G came back 40 s, 50 s, 121 s, 162 s, 253 s, 304 s, 334 s later - a network-type switch
# each way, every 12-15 minutes, for an LTE stint that saved nothing. Now a give-back that
# ends an LTE stint shorter than 5 minutes doubles the next hold (600 -> 1200 -> 2400 s,
# no further); a stint that lasted brings the hold back to 600 s. The REAL _light_tick runs
# on a mocked `cmd phone`.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL lte light flap: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/st" "$T/mod/config"
cat > "$T/bin/cmd" <<'S'
#!/bin/sh
case "$2" in
  get-allowed-network-types-for-users) cat "$MASK" ;;
  set-allowed-network-types-for-users) shift 2; [ "$1" = -s ] && shift 2; echo "$1" > "$MASK" ;;
esac
S
printf '#!/bin/sh\necho 1\n' > "$T/bin/settings"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
echo "id=1 simSlotIndex=0"
echo "mCallState=0"
echo "mWakefulness=Awake"
S
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" MASK="$T/mask" MODDIR="$T/mod" ASB_LTE_STATE_DIR="$T/st" \
       ASB_STATE_FILE="$T/state" ASB_LTE_LIGHT_LOW_TICKS=3
L="$ROOT/runtime/asb_lte_screenoff.sh"
NR_ON=11011111110000000001
SAVE="$T/st/lte_screenoff.saved"
printf 'net_screen_off_lte=1\nnet_lte_light=1\n' > "$T/mod/config/governor.conf"
printf 'screen=1\nsmart_app_hint=2\n' > "$T/state"
echo "$NR_ON" > "$MASK"
sed '/^case "\$1" in$/,$d' "$L" > "$T/hdr.sh"
ticks() { sh -c '. "$1/hdr.sh"; shift; _lowN=0; for k in "$@"; do _light_tick "$k"; done' _ "$T" "$@"; }
hold_left() { echo $(( $(cat "$T/st/lte_light.hold") - $(date +%s) )); }
stint() {   # seconds the LTE stint lasted before the heavy window
  rm -f "$T/st/lte_light.hold"
  ticks 100 100 100
  [ -f "$SAVE" ] || { f "light traffic did not choose LTE"; return; }
  echo $(( $(date +%s) - $1 )) > "$T/st/lte_screenoff.since"
  ticks 20000 20000
  [ -f "$SAVE" ] && f "two heavy windows did not give 5G back"
}
in_range() { [ "$1" -ge $(( $2 - 3 )) ] && [ "$1" -le "$2" ]; }
stint 40
in_range "$(hold_left)" 1200 || f "a 40 s stint did not double the hold: $(hold_left)"
grep -q '5G back for at least 1200s (LTE lasted 4[0-9]s)$' "$T/st/lte_screenoff.log" || f "log does not say why: $(tail -n 2 "$T/st/lte_screenoff.log")"
stint 100
in_range "$(hold_left)" 2400 || f "a second short stint did not double again: $(hold_left)"
stint 60
in_range "$(hold_left)" 2400 || f "the hold grew past its ceiling: $(hold_left)"
stint 900
in_range "$(hold_left)" 600 || f "a stint that lasted did not bring the hold back: $(hold_left)"
ticks 100 100 100
[ -f "$SAVE" ] && f "LTE chosen inside the hold"
[ "$fail" = 0 ] && echo "PASS lte light flap: a short LTE stint doubles the 5G hold up to 40 min, a long one resets it"
exit "$fail"
)

t_lte_light_runtime() (
# Runtime (fix114): "5G only when needed" with the screen on. Light mobile traffic drops the
# NR leg after LIGHT_LOW_TICKS windows; a heavy window gives it back and holds it; Wi-Fi,
# a game and a call leave 5G alone; screen-on keeps a light record but gives back a
# screen-off one; the toggle off or screen-off without the screen-off mode give it back.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
fail=0; f() { echo "FAIL lte light: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/st" "$T/mod/config" "$T/net/rmnet_data2/statistics" "$T/net/rmnet_data3/statistics"
cat > "$T/bin/cmd" <<'S'
#!/bin/sh
case "$2" in
  get-allowed-network-types-for-users) cat "$MASK" ;;
  set-allowed-network-types-for-users) shift 2; [ "$1" = -s ] && shift 2; echo "$1" > "$MASK" ;;
esac
S
printf '#!/bin/sh\necho 1\n' > "$T/bin/settings"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
echo "id=1 simSlotIndex=0"
cat "$CALLF" 2>/dev/null
echo "mWakefulness=Awake"
S
cat > "$T/bin/ip" <<'S'
#!/bin/sh
case "$*" in
  "route show table all") cat "$TABLESF" 2>/dev/null ;;
  *) echo "1.1.1.1 via 10.0.0.1 dev $(cat "$ROUTEF") src 10.0.0.2 uid 0" ;;
esac
S
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" MASK="$T/mask" MODDIR="$T/mod" ASB_LTE_STATE_DIR="$T/st" \
       ASB_STATE_FILE="$T/state" CALLF="$T/call" ROUTEF="$T/route" ASB_NET_SYS="$T/net" TABLESF="$T/tables" \
       ASB_LTE_LIGHT_LOW_TICKS=3
L="$ROOT/runtime/asb_lte_screenoff.sh"
NR_ON=11011111110000000001; NR_OFF=1011111110000000001   # binary, as cmd prints it; bit 19 (524288) is NR
NR_ON_DEC=916481                                          # the record keeps it in decimal
SAVE="$T/st/lte_screenoff.saved"
cfg() { printf 'net_screen_off_lte=%s\nnet_lte_light=%s\n' "$1" "$2" > "$T/mod/config/governor.conf"; }
fresh() { rm -f "$SAVE" "$T/st/lte_light.hold"; echo "$NR_ON" > "$MASK"; }
# Everything above the dispatcher, so _light_tick can be driven without the sleeping loop.
sed '/^case "\$1" in$/,$d' "$L" > "$T/hdr.sh"
ticks() { sh -c '. "$1/hdr.sh"; shift; _lowN=0; for k in "$@"; do _light_tick "$k"; done' _ "$T" "$@"; }
mask() { cat "$MASK"; }
cfg 1 1; echo rmnet_data2 > "$ROUTEF"; echo mCallState=0 > "$T/call"
printf 'screen=1\nsmart_app_hint=2\n' > "$T/state"
fresh

ticks 800 900
[ "$(mask)" = "$NR_ON" ] || f "dropped 5G before LOW_TICKS light windows"
ticks 800 900 700
[ "$(mask)" = "$NR_OFF" ] || f "three light windows did not drop the NR leg (mask $(mask))"
[ "$(cut -d'|' -f3 "$SAVE" 2>/dev/null)" = light ] || f "record does not say light: $(cat "$SAVE" 2>/dev/null)"
ticks 800 5000 800 700
[ "$(mask)" = "$NR_OFF" ] || f "a medium window (between the marks) gave 5G back"
sh "$L" screen_on; sh "$L" arm >/dev/null 2>&1
[ "$(mask)" = "$NR_OFF" ] || f "screen_on / screen-off with both modes on gave a light record back"

# Heavy window: 5G back at once and held.
ticks 20000
[ "$(mask)" = "$NR_OFF" ] || f "one heavy window (a feed burst) gave 5G back"
ticks 20000 20000
[ "$(mask)" = "$NR_ON" ] || f "two heavy windows did not give 5G back"
[ -f "$SAVE" ] && f "record kept after the heavy-window restore"
[ -s "$T/st/lte_light.hold" ] || f "no hold after heavy windows"
ticks 100 100 100
[ "$(mask)" = "$NR_ON" ] || f "re-applied inside the hold"
rm -f "$T/st/lte_light.hold"

# A game in front, a call: no apply.
printf 'screen=1\nsmart_app_hint=4\n' > "$T/state"; ticks 100 100 100
[ "$(mask)" = "$NR_ON" ] || f "applied with a game in front"
printf 'screen=1\nsmart_app_hint=2\n' > "$T/state"
echo "mCallState=2" > "$T/call"; ticks 100 100 100
[ "$(mask)" = "$NR_ON" ] || f "applied during a call"
echo "mCallState=0" > "$T/call"

# A screen-off record is not the watcher's: never re-tagged, given back on screen-on.
printf '0|%s|off\n' "$NR_ON_DEC" > "$SAVE"; echo "$NR_OFF" > "$MASK"
ticks 30000 30000
[ "$(mask)" = "$NR_OFF" ] || f "the watcher touched a screen-off record"
sh "$L" screen_on; sh "$L" arm >/dev/null 2>&1; sh "$L" restore >/dev/null 2>&1
[ "$(mask)" = "$NR_ON" ] || f "screen_on did not give back a screen-off record"

# Old two-field records are screen-off ones.
printf '0|%s\n' "$NR_ON_DEC" > "$SAVE"; echo "$NR_OFF" > "$MASK"
[ "$(sh -c '. "$1/hdr.sh"; _saved_reason' _ "$T")" = off ] || f "two-field record not read as screen-off"
sh "$L" screen_on; sh "$L" restore >/dev/null 2>&1
[ "$(mask)" = "$NR_ON" ] || f "two-field record not given back on screen_on"

# Toggle off: screen_on gives a light record back.
fresh; ticks 100 100 100; cfg 1 0
sh "$L" screen_on
[ "$(mask)" = "$NR_ON" ] || f "light record kept with the toggle off"
# Screen off without the screen-off mode: a light record is given back.
cfg 0 1; fresh; ticks 100 100 100
[ "$(mask)" = "$NR_OFF" ] || f "light mode needs the screen-off mode to work"
sh "$L" arm >/dev/null 2>&1
[ "$(mask)" = "$NR_ON" ] || f "light record kept at screen-off with the screen-off mode off"
grep -q 'bad save' "$T/st/lte_screenoff.log" 2>/dev/null && f "a 3-field record was read as corrupt"

# Status shows the reason.
fresh; cfg 1 1; ticks 100 100 100
sh "$L" status | grep -x 'reason=light' >/dev/null || f "status has no reason=light"
sh "$L" restore >/dev/null 2>&1

# Routes: Wi-Fi is not mobile; rmnet and a VPN over rmnet are.
on_mobile() { sh -c '. "$1/hdr.sh"; _on_mobile' _ "$T"; }
echo wlan0 > "$ROUTEF"; on_mobile && f "Wi-Fi route read as mobile"
echo rmnet_data3 > "$ROUTEF"; on_mobile || f "rmnet route not read as mobile"
# fix119: 464XLAT and VPNs. Android keeps defaults per network table; the main table has none.
echo v4-rmnet_data2 > "$ROUTEF"; on_mobile || f "CLAT (v4-rmnet) route not read as mobile"
echo tun0 > "$ROUTEF"
printf 'default via 10.0.0.1 dev rmnet_data2 table rmnet_data2 proto static\ndefault dev tun0 table tun0 proto static\n' > "$T/tables"
on_mobile || f "VPN over mobile data not read as mobile"
printf 'default via 192.168.1.1 dev wlan0 table wlan0 proto static\ndefault via 10.0.0.1 dev rmnet_data2 table rmnet_data2 proto static\ndefault dev tun0 table tun0 proto static\n' > "$T/tables"
on_mobile && f "VPN over Wi-Fi (mobile kept up for handover) read as mobile"
printf 'default via 192.168.1.1 dev wlan0 table wlan0 proto static\n' > "$T/tables"
on_mobile && f "VPN over Wi-Fi read as mobile"
: > "$T/tables"; on_mobile && f "VPN with no default anywhere read as mobile"

# Counters: summed over every rmnet_data*, safe past 2^31 (mksh is 32-bit).
echo 3000000000 > "$T/net/rmnet_data2/statistics/rx_bytes"; echo 1024 > "$T/net/rmnet_data2/statistics/tx_bytes"
echo 2048 > "$T/net/rmnet_data3/statistics/rx_bytes"; echo 0 > "$T/net/rmnet_data3/statistics/tx_bytes"
k="$(sh -c '. "$1/hdr.sh"; _rmnet_kib' _ "$T")"
[ "$k" = 2929690 ] || f "rmnet KiB with a >2^31 counter: $k (want 2929690)"

# The watcher itself: starts once on screen_on, stops on arm.
cfg 1 1; export ASB_LTE_LIGHT_TICK_S=30
sh "$L" screen_on; p1="$(cat "$T/st/lte_light.pid" 2>/dev/null)"
sh "$L" screen_on; p2="$(cat "$T/st/lte_light.pid" 2>/dev/null)"
[ -n "$p1" ] && [ "$p1" = "$p2" ] || f "screen_on started a second watcher ($p1 / $p2)"
sh "$L" arm >/dev/null 2>&1
[ -f "$T/st/lte_light.pid" ] && f "screen-off did not stop the watcher"
sleep 0.2
# A zombie still answers kill -0 where nothing reaps orphans (some CI inits): check the state.
if [ -n "$p1" ] && [ -d "/proc/$p1" ]; then
  case "$(awk '{print $3}' "/proc/$p1/stat" 2>/dev/null)" in
    Z|X|'') : ;;
    *) f "watcher still alive after arm"; kill "$p1" 2>/dev/null ;;
  esac
fi
sh "$L" restore >/dev/null 2>&1

# End to end with a 1 s window: idle counters drop 5G, a burst (~80 Mbit/s) gives it back.
export ASB_LTE_LIGHT_TICK_S=1 ASB_LTE_LIGHT_LOW_TICKS=2
fresh; echo rmnet_data2 > "$ROUTEF"
sh "$L" screen_on
i=0; while [ "$i" -lt 40 ] && [ "$(mask)" != "$NR_OFF" ]; do sleep 0.2; i=$((i + 1)); done
[ "$(mask)" = "$NR_OFF" ] || f "the watcher did not drop 5G on an idle link"
(
  b=3000000000
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    # awk, not $((...)): past 2^31 the shell's arithmetic is 32-bit under mksh (Android's sh).
    b="$(awk -v x="$b" 'BEGIN { printf "%d", x + 10000000 }')"; echo "$b" > "$T/net/rmnet_data2/statistics/rx_bytes"; sleep 0.2
  done
) &
i=0; while [ "$i" -lt 30 ] && [ "$(mask)" != "$NR_ON" ]; do sleep 0.2; i=$((i + 1)); done
wait
[ "$(mask)" = "$NR_ON" ] || f "the watcher did not give 5G back on a burst"
grep -q 'light: .* 5G back' "$T/st/lte_screenoff.log" 2>/dev/null || f "burst restore not logged"
sh "$L" restore >/dev/null 2>&1
rm -rf "$T"
[ "$fail" = 0 ] && echo "PASS lte light-traffic mode (5G only when needed)"
exit "$fail"
)

t_lte_screenoff_contract() (
# Contract for runtime/asb_lte_screenoff.sh - the opt-in "LTE while screen off" tweak.
#
# It changes the modem's allowed network types, so the safety rules are the whole point
# and every one of them is pinned here against a fake `cmd phone`:
#   - off by default, and a no-op while the toggle is 0;
#   - acts only with the screen off and never during a call;
#   - removes exactly the NR bit and saves the original mask;
#   - restore puts back the saved mask exactly and drops the save file;
#   - a ROM that ignores the write is restored and marked unsupported, after which
#     nothing further is attempted.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_lte_screenoff.sh"
fail() { echo "FAIL lte_screenoff contract: $*"; exit 1; }
[ -f "$S" ] || fail "script missing"

grep -q '^net_screen_off_lte=0$' "$ROOT/config/governor.conf.shipped" || fail "shipped default is not 0"

# The script's screen-off arm timer runs detached (its window is 300 s). Stop any timer this
# test started before its directory goes: it outlived the test as an orphan of PID 1.
T="$(mktemp -d)"
trap 'for _pf in "$T"/state/*.pid; do [ -s "$_pf" ] && kill "$(cat "$_pf")" 2>/dev/null; done; rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/mod/config" "$T/state" "$T/dev"
cat > "$T/bin/settings" <<'EOF'
#!/bin/sh
echo 1
EOF
cat > "$T/bin/dumpsys" <<EOF
#!/bin/sh
case "\$1" in
  isub) echo "[SubscriptionInfoInternal: id=1 iccId=8939 simSlotIndex=1 displayName=SIM2]" ;;
  *)    echo "mCallState=\$(cat $T/callstate 2>/dev/null || echo 0)" ;;
esac
EOF
cat > "$T/bin/cmd" <<EOF
#!/bin/sh
shift
case "\$1" in
  get-allowed-network-types-for-users)
    echo "\$*" >> $T/calls
    m=\$(cat $T/mask); out=""
    # Real AOSP spellings, spaces included.
    for p in "GPRS:1" "EDGE:2" "UMTS:4" "CDMA - EvDo rev. 0:16" "HSPA+:16384" "LTE:4096" "GSM:32768" "LTE_CA:262144" "NR:524288"; do
      n=\${p%:*}; b=\${p##*:}; [ \$(( m & b )) -ne 0 ] && out="\${out:+\$out|}\$n"
    done
    echo "\$out" ;;
  set-allowed-network-types-for-users)
    echo "\$*" >> $T/calls
    [ -f $T/ignore_writes ] && exit 0
    for r in "\$@"; do :; done; v=0
    while [ -n "\$r" ]; do c="\${r%"\${r#?}"}"; r="\${r#?}"; v=\$(( v*2 + c )); done
    echo "\$v" > $T/mask ;;
esac
EOF
chmod +x "$T/bin/"*
sed "s|/data/adb/asb|$T/state|; s|/dev/.asb/state|$T/dev/state|" "$S" > "$T/run.sh"
export PATH="$T/bin:$PATH" MODDIR="$T/mod"
run() { sh "$T/run.sh" "$@" </dev/null >/dev/null 2>&1; }

ORIG=839703          # GPRS|EDGE|UMTS|EVDO_0|HSPA+|LTE|GSM|LTE_CA|NR
echo "$ORIG" > "$T/mask"; echo "screen=0" > "$T/dev/state"

echo "net_screen_off_lte=0" > "$T/mod/config/governor.conf"
run apply; [ "$(cat "$T/mask")" = "$ORIG" ] || fail "acted with the toggle off"

echo "net_screen_off_lte=1" > "$T/mod/config/governor.conf"
echo "screen=1" > "$T/dev/state"
run apply; [ "$(cat "$T/mask")" = "$ORIG" ] || fail "acted with the screen on"

echo "screen=0" > "$T/dev/state"; echo 2 > "$T/callstate"
run apply; [ "$(cat "$T/mask")" = "$ORIG" ] || fail "acted during a call"
rm -f "$T/callstate"

run apply
[ "$(cat "$T/mask")" = "$(( ORIG & ~524288 ))" ] || fail "did not remove exactly the NR bit"
[ "$(cat "$T/state/lte_screenoff.saved")" = "1|$ORIG|off" ] || fail "original mask not saved under the data SIM's SLOT (with the screen-off reason)"
grep -q -- '-s 1' "$T/calls" || fail "slot index not passed to cmd phone (subId 1 lives in slot 1)"

run restore
[ "$(cat "$T/mask")" = "$ORIG" ] || fail "restore did not put the original back"
[ ! -e "$T/state/lte_screenoff.saved" ] || fail "save file left after a good restore"

: > "$T/ignore_writes"
run apply
[ "$(cat "$T/mask")" = "$ORIG" ] || fail "mask changed although the ROM ignored the write"
[ -e "$T/state/lte_screenoff.unsupported" ] && fail "one ignored write already marked unsupported (needs three)"
run apply; run apply
[ -e "$T/state/lte_screenoff.unsupported" ] || fail "three ignored writes did not mark unsupported"
rm -f "$T/ignore_writes"
run apply
[ "$(cat "$T/mask")" = "$ORIG" ] || fail "acted again after being marked unsupported"

grep -q 'asb_lte_screenoff.sh" restore' "$ROOT/uninstall.sh" || fail "uninstall does not restore"
grep -q 'lte_screenoff.saved' "$ROOT/service.sh" || fail "no boot-time restore"

# A call on the second SIM blocks it too. The registry prints one mCallState per phone and
# the first version only looked at the first line.
rm -f "$T/state/lte_screenoff.unsupported"
cat > "$T/bin/dumpsys" <<'EOF2'
#!/bin/sh
echo "mCallState=0"
echo "mCallState=2"
EOF2
chmod +x "$T/bin/dumpsys"
run apply; [ "$(cat "$T/mask")" = "$ORIG" ] || fail "acted during a call on SIM 2"

# The uninstaller must restore before it deletes /data/adb/asb - the saved mask lives
# there - and must defer the restore when telephony is not up yet.
U="$ROOT/uninstall.sh"
_l_rest="$(grep -n 'asb_lte_screenoff.sh" restore' "$U" | head -1 | cut -d: -f1)"
_l_rm="$(grep -n '^rm -rf /data/adb/asb 2>/dev/null' "$U" | head -1 | cut -d: -f1)"
[ -n "$_l_rest" ] && [ -n "$_l_rm" ] && [ "$_l_rest" -lt "$_l_rm" ] \
  || fail "uninstall restores 5G after removing the saved mask"
grep -q 'ASB_LTE_STATE_DIR=' "$U" || fail "uninstall has no deferred restore"
grep -q 'STATE_DIR="${ASB_LTE_STATE_DIR:-/data/adb/asb}"' "$S" || fail "state dir not overridable"

grep -q '_tethering && ' "$S" || fail "applies while tethering"
grep -q 'tail -n 300 "$LOGF"' "$S" || fail "log is unbounded"
echo "PASS lte_screenoff contract"
)

t_lte_screenoff_quiet_runtime() (
# Runtime (fix122): screen-off LTE switches only when mobile data is moving (an idle phone
# keeps 5G - nothing to save, and the restore at the unlock is a data stall); it settles
# and re-checks the power manager before switching, so a timer running out as the phone
# wakes cannot apply under the user's thumb; a switch the screen interrupted is given back;
# MediaTek's ccmni links are counted; a phone with no counters keeps the old behaviour.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
fail=0; f() { echo "FAIL lte quiet: $*" >&2; fail=1; }
cleanup() { [ -f "$T/st/lte_screenoff.pid" ] && kill "$(cat "$T/st/lte_screenoff.pid")" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
mkdir -p "$T/bin" "$T/st" "$T/mod/config" "$T/net/rmnet_data3/statistics"
echo net_screen_off_lte=1 > "$T/mod/config/governor.conf"
echo screen=0 > "$T/state"
cat > "$T/bin/cmd" <<'S'
#!/bin/sh
case "$2" in
  get-allowed-network-types-for-users) cat "$MASK" ;;
  set-allowed-network-types-for-users) shift 2; [ "$1" = -s ] && shift 2; echo "$1" > "$MASK"
    [ -f "$WAKE_ON_SET" ] && echo "mWakefulness=Awake" > "$WAKEF" ;;
esac
S
printf '#!/bin/sh\necho 1\n' > "$T/bin/settings"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
echo "id=1 simSlotIndex=0"
echo "mCallState=0"
cat "$WAKEF" 2>/dev/null
S
printf '#!/bin/sh\ncat "$DSF" 2>/dev/null\n' > "$T/bin/getprop"
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" MASK="$T/mask" MODDIR="$T/mod" ASB_LTE_STATE_DIR="$T/st" \
       ASB_STATE_FILE="$T/state" WAKEF="$T/wake" DSF="$T/ds" ASB_NET_SYS="$T/net" \
       WAKE_ON_SET="$T/wake_on_set" ASB_LTE_DELAY_S=1 ASB_LTE_SETTLE_S=0 \
       ASB_LTE_OFF_BULK_KBPS=1000000
# ^ fix131: with 1 s windows the minimum stream here (512 KiB/s) is above the real transfer
#   mark; this file tests the quiet/settle logic, test_lte_bulk_runtime.sh tests transfers.
L="$ROOT/runtime/asb_lte_screenoff.sh"
NR_ON=11011111110000000001; NR_OFF=1011111110000000001
SAVE="$T/st/lte_screenoff.saved"
rx() { echo "$1" > "$T/net/rmnet_data3/statistics/rx_bytes"; echo 0 > "$T/net/rmnet_data3/statistics/tx_bytes"; }
reset() { sh "$L" restore >/dev/null 2>&1; rm -f "$SAVE" "$T/st/lte_screenoff.quiet" "$WAKE_ON_SET"; echo "$NR_ON" > "$MASK"
          echo "mWakefulness=Asleep" > "$WAKEF"; echo 1 > "$T/ds"; echo screen=0 > "$T/state"; }

# 1. Idle in the pocket: windows pass, 5G stays, the timer keeps watching.
reset; rx 1000000
sh "$L" arm; sleep 2.6
[ -f "$SAVE" ] && f "applied with no mobile data moving"
[ "$(cat "$MASK")" = "$NR_ON" ] || f "mask changed on an idle phone"
[ "$(cat "$T/st/lte_screenoff.quiet" 2>/dev/null)" -ge 1 ] 2>/dev/null || f "quiet windows not counted"
[ -s "$T/st/lte_screenoff.pid" ] && kill -0 "$(cat "$T/st/lte_screenoff.pid")" 2>/dev/null || f "timer stopped watching after a quiet window"
sh "$L" status | grep '^quiet_windows=[1-9]' >/dev/null || f "status does not report quiet windows"
# ...then a stream starts (2 MiB in a 1 s window): the next window switches.
rx 3200000; sleep 1.6
[ -f "$SAVE" ] || f "a stream with the screen off did not switch to LTE"
[ "$(cat "$MASK")" = "$NR_OFF" ] || f "mask not LTE after the stream window: $(cat "$MASK")"

# 2. Screen on mid-wait: the timer goes, nothing is switched.
reset; rx 1000000
sh "$L" arm; sleep 0.3; sh "$L" screen_on; rx 9000000; sleep 1.5
[ -f "$SAVE" ] && f "applied after the screen came on"
[ -f "$T/st/lte_screenoff.pid" ] && f "screen_on did not disarm the timer"

# 3. The wake race: Android already reports the display ON while the governor file says off.
reset; echo 2 > "$T/ds"
sh "$L" apply
[ -f "$SAVE" ] && f "applied while Android's display state is ON"
# ...and the power manager Awake during the settle (display state not yet moved).
reset; ( sleep 0.4; echo "mWakefulness=Awake" > "$WAKEF" ) &
ASB_LTE_SETTLE_S=1 sh "$L" apply; wait
[ -f "$SAVE" ] && f "applied although the power manager turned Awake during the settle"
[ "$(cat "$MASK")" = "$NR_ON" ] || f "mask changed in the wake race"

# 4. The screen comes on during the switch itself: 5G is given straight back.
reset; true > "$WAKE_ON_SET"
sh "$L" apply
[ -f "$SAVE" ] && f "record left after an interrupted switch"
[ "$(cat "$MASK")" = "$NR_ON" ] || f "5G not given back after the screen came on during the switch"
grep -q 'the screen came on during the switch' "$T/st/lte_screenoff.log" || f "interrupted switch not logged"

# 5. MediaTek: ccmni counted.
reset; rm -rf "$T/net/rmnet_data3"; mkdir -p "$T/net/ccmni1/statistics"
echo 5242880 > "$T/net/ccmni1/statistics/rx_bytes"; echo 1048576 > "$T/net/ccmni1/statistics/tx_bytes"
sed '/^case "\$1" in$/,$d' "$L" > "$T/hdr.sh"
kib="$(sh -c '. "$1"; _rmnet_kib' x "$T/hdr.sh")"
[ "$kib" = 6144 ] || f "ccmni traffic not counted (got '$kib' KiB)"

# 6. No counters at all: the old behaviour - apply after one window.
reset; rm -rf "$T/net/ccmni1"
sh "$L" arm; sleep 1.6
[ -f "$SAVE" ] || f "a phone without mobile counters never switches any more"

[ "$fail" = 0 ] && echo "PASS lte screen-off: only with data moving, settle and re-check, interrupted switch undone, ccmni"
exit "$fail"
)

t_lte_screenoff_restore_runtime() (
# Runtime: screen-off LTE always gives 5G back. A good record restores the exact mask; an
# unreadable one still returns the NR bit; a phone whose earlier restore dropped its record
# gets 5G back once.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL lte restore: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/st" "$T/mod/config"
echo net_screen_off_lte=1 > "$T/mod/config/governor.conf"
cat > "$T/bin/cmd" <<'S'
#!/bin/sh
case "$2" in
  get-allowed-network-types-for-users) cat "$MASK" ;;
  set-allowed-network-types-for-users) shift 2; [ "$1" = -s ] && shift 2; echo "$1" > "$MASK" ;;
esac
S
printf '#!/bin/sh\necho 1\n' > "$T/bin/settings"
printf '#!/bin/sh\necho "id=1 simSlotIndex=0"\n' > "$T/bin/dumpsys"
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" MASK="$T/mask" MODDIR="$T/mod" ASB_LTE_STATE_DIR="$T/st"
L="$ROOT/runtime/asb_lte_screenoff.sh"
NR_ON=11011111110000000001     # 916481
NR_OFF=01011111110000000001    # 392193

echo "$NR_OFF" > "$MASK"; printf '0|916481\n' > "$T/st/lte_screenoff.saved"
sh "$L" restore
[ "$(cat "$MASK")" = "$NR_ON" ] || f "good record not restored: $(cat "$MASK")"
[ -f "$T/st/lte_screenoff.saved" ] && f "record kept after restore"

echo "$NR_OFF" > "$MASK"; printf 'garbage\n' > "$T/st/lte_screenoff.saved"
sh "$L" restore
[ "$(cat "$MASK")" = "$NR_ON" ] || f "unreadable record: NR not given back ($(cat "$MASK"))"

rm -f "$T/st/"*; echo "$NR_OFF" > "$MASK"
echo "10-08 01:07:30 restore: bad save file dropped" > "$T/st/lte_screenoff.log"
sh "$L" restore
[ "$(cat "$MASK")" = "$NR_ON" ] || f "dropped-record repair did not give 5G back"
echo "$NR_OFF" > "$MASK"; sh "$L" restore
[ "$(cat "$MASK")" = "$NR_OFF" ] || f "repair ran twice (a later user choice must stand)"
echo "$NR_OFF" > "$MASK"; [ "$(sh "$L" nr)" = no ] || f "nr does not report 5G missing"
echo "$NR_ON" > "$MASK"; [ "$(sh "$L" nr)" = yes ] || f "nr does not report 5G allowed"
grep -Fq 'asb_lte_screenoff.sh" nr' "$ROOT/action.sh" || f "action claims 5G allowed without checking"
[ "$fail" = 0 ] && echo "PASS lte screen-off restore runtime"
exit "$fail"
)

t_lte_screenoff_retry_runtime() (
# Runtime (fix86): a screen-off LTE apply skipped for a call or tethering re-arms itself
# instead of leaving 5G on for the rest of the night (OP15: skip at 03:12, nothing until 11:10).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
fail=0; f() { echo "FAIL lte retry: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/st" "$T/mod/config"
echo net_screen_off_lte=1 > "$T/mod/config/governor.conf"
echo screen=0 > "$T/state"
cat > "$T/bin/cmd" <<'S'
#!/bin/sh
case "$2" in
  get-allowed-network-types-for-users) cat "$MASK" ;;
  set-allowed-network-types-for-users) shift 2; [ "$1" = -s ] && shift 2; echo "$1" > "$MASK" ;;
esac
S
printf '#!/bin/sh\necho 1\n' > "$T/bin/settings"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
echo "id=1 simSlotIndex=0"
cat "$CALLF" 2>/dev/null
cat "$WAKEF" 2>/dev/null
S
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" MASK="$T/mask" MODDIR="$T/mod" ASB_LTE_STATE_DIR="$T/st" \
       ASB_STATE_FILE="$T/state" CALLF="$T/call" WAKEF="$T/wake" ASB_LTE_RETRY_S=3601 ASB_LTE_SETTLE_S=0
L="$ROOT/runtime/asb_lte_screenoff.sh"
NR_ON=11011111110000000001
echo "$NR_ON" > "$MASK"
echo "mCallState=2" > "$T/call"
sh "$L" apply
[ "$(cat "$T/st/lte_screenoff.retry" 2>/dev/null)" = 1 ] || f "skip did not count a retry"
[ -s "$T/st/lte_screenoff.pid" ] || f "skip did not re-arm a timer"
grep -q 'will retry every 3601s' "$T/st/lte_screenoff.log" || f "first skip not logged"
sh "$L" apply
[ "$(grep -c 'skipped' "$T/st/lte_screenoff.log")" = 1 ] || f "every retry is logged"
sh "$L" restore
[ -f "$T/st/lte_screenoff.retry" ] && f "screen-on did not clear the retry counter"
[ -f "$T/st/lte_screenoff.pid" ] && f "screen-on did not disarm the retry timer"
# call over: the apply goes through
echo "mCallState=0" > "$T/call"
sh "$L" apply
[ -f "$T/st/lte_screenoff.saved" ] || f "apply after the call did not happen"
sleep 0.3
ps -eo pid=,args= 2>/dev/null | grep "[s]leep 3601" >/dev/null && f "disarm left the timer sleep running"
# a stale state file (screen=1) must not block the apply when the power manager says asleep
sh "$L" restore; echo "$NR_ON" > "$MASK"; echo screen=1 > "$T/state"
echo "mWakefulness=Awake" > "$T/wake"; sh "$L" apply
[ -f "$T/st/lte_screenoff.saved" ] && f "applied while the screen is really on"
echo "mWakefulness=Asleep" > "$T/wake"; sh "$L" apply
[ -f "$T/st/lte_screenoff.saved" ] || f "stale screen=1 in the state file blocked the apply"
rm -rf "$T"
[ "$fail" = 0 ] && echo "PASS lte screen-off retries a skipped apply"
exit "$fail"
)

t_ltpo_contract() (
# Force-LTPO contract: the patch is device-local and fail-closed, the toggle defaults
# off, and every lifecycle owner (install, boot, late boot, uninstall, WebUI) reaches
# the one runtime script that owns the bind.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_ltpo_apply.sh"
WEB="$ROOT/webroot/index.html"
INSTALL="$ROOT/common/install.sh"
fail() { echo "FAIL ltpo contract: $*" >&2; exit 1; }

[ -f "$SRC" ] || fail 'runtime/asb_ltpo_apply.sh missing'
sh -n "$SRC"

# --- WebUI wiring: card, default-off, Display & Haptics group, own icon, honest reboot label ---
grep -q "key:'ltpo_force', type:'bool', def:'0'" "$WEB" || fail 'ltpo_force card missing or default not off'
grep -q "ltpo_force:'feel'" "$WEB" || fail 'ltpo_force not in the Display & Haptics category group'
grep -q "ltpo_force:'system'" "$WEB" || fail 'ltpo_force missing category colour mapping'
grep -q "ltpo_force:'ltpo'" "$WEB" || fail 'ltpo_force missing its icon mapping'
grep -q "ltpo: '<rect" "$WEB" || fail 'ltpo icon glyph missing from TECH_ICON_PATHS'
grep -q "ltpo_force:APPLY_REBOOT" "$WEB" || fail 'ltpo_force must honestly label as reboot-to-apply'
grep -q "'ltpo_force'," "$WEB" || fail 'ltpo_force missing from SNAP_KEYS (export/restore)'
grep -q "runtime/asb_ltpo_apply.sh apply" "$WEB" || fail 'cfgSet never calls the apply script'
grep -q "_ltpoStatus === 'ltpo_external_bind'" "$WEB" || fail 'external same-target owner has no honest WebUI badge'
grep -q 'actual low-rate selection is not exposed by this report' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag overclaims a mounted table as observed 1 Hz'
grep -q 'an external module owns the live LTPO table' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag does not recognize an external same-target owner'

# --- i18n: every shipped locale carries name + desc + external-owner status ---
for f in "$ROOT"/webroot/i18n/*.json; do
  python3 -c "
import json,sys
d=json.load(open('$f'))
c=d.get('cfg',{}).get('ltpo_force')
sys.exit(0 if (c and c.get('name') and c.get('desc') and d.get('st_ltpo_external')) else 1)
" || fail "ltpo_force i18n missing in $(basename "$f")"
done

# --- install-time staging ---
grep -q 'asb_prepare_ltpo_patch()' "$INSTALL" || fail 'install staging function missing'
grep -q '^asb_prepare_ltpo_patch$' "$INSTALL" || fail 'staging function never called'
grep -q 'ltpo_patched' "$INSTALL" || fail 'payload staging path missing'
grep -q 'ltpo_bind_manifest.txt' "$INSTALL" || fail 'manifest write missing'
# The installer no longer announces LTPO: the tweak ships off, and a "patch ready" line
# during install reads as if something had been switched on. Staging itself still runs and
# is asserted above; the WebUI card reports the state when the user goes looking.
! grep -q 'ASB_L_LTPO_READY' "$ROOT/common/install.sh" || fail 'installer still prints an LTPO line'
# The payload must NOT live under a magic-mountable module path: that would be always-on.
if grep -q 'MODPATH/my_product' "$INSTALL"; then
  fail 'payload staged under a magic-mount path - that bypasses the toggle'
fi

# --- install patcher key set: grown from a real OP15 table, telemetry cut, no mvt ---
grep -q 'pdfr' "$INSTALL" || fail 'patcher does not know the OP15 power-saving keys'
grep -q 'refreshrate_director' "$INSTALL" || fail 'patcher misses refreshrate_director'
grep -q 'limit_fps_when_app_exit' "$INSTALL" || fail 'patcher misses limit_fps_when_app_exit'
grep -q 'vrr_info_record' "$INSTALL" || fail 'patcher does not cut display telemetry'
grep -q 'big_data' "$INSTALL" || fail 'patcher does not cut big_data telemetry'
grep -q 're_cache_miss' "$INSTALL" || fail 'patcher does not cut re_cache_miss telemetry'
# mvt reshapes render division and touch_frame_change buys feel with power: neither may
# ever be force-flipped, so outside the comment block those names must not appear.
if sed -n '/^asb_prepare_ltpo_patch()/,/^}/p' "$INSTALL" | grep -v '^  #' | grep -q 'mvt\|touch_frame_change'; then
  fail 'patcher flips mvt/touch_frame_change - those are a power/feel trade, not a win'
fi

# --- lifecycle owners ---
grep -q 'asb_ltpo_apply.sh" apply' "$ROOT/post-fs-data.sh" || fail 'post-fs-data never applies'
grep -q 'asb_ltpo_apply.sh" apply' "$ROOT/service.sh" || fail 'service.sh never rebinds late'
grep -q 'asb_ltpo_apply.sh" remove' "$ROOT/uninstall.sh" || fail 'uninstall never drops the bind'
grep -q 'ltpo_bind_manifest.txt' "$ROOT/post-fs-data.sh" || fail 'bootloop fuse does not clear the ltpo manifest'

# --- runtime guard pins: fail-closed allowlist, payload prefix, JSON balance ---
grep -q '/my_product/etc/oplus_vrr_config.json|' "$SRC" || fail 'target allowlist missing'
grep -q '"\$STATE_DIR/ltpo_patched/"\*)' "$SRC" || fail 'payload prefix check missing'
grep -q "tr -cd '{'" "$SRC" || fail 'JSON brace balance check missing'
grep -q '_cfg ltpo_force)' "$SRC" || fail 'toggle gate missing'
grep -q 'nsenter -t 1 -m -- mount --bind' "$SRC" || fail 'global-namespace bind missing'
grep -q 'ASB_LTPO_PROC_MOUNTS:-/proc/mounts' "$SRC" || fail 'mounts table not injectable for fixtures'

# --- runtime fixture: mocked mount/umount/nsenter, no real radio or mount ---
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/mod/config" "$TMP/mod/runtime" "$TMP/bin" "$TMP/state" "$TMP/live/my_product/etc"
printf 'name=AutoSystemBoost\n' > "$TMP/mod/module.prop"
cp "$ROOT/runtime/asb_ltpo_lock.sh" "$TMP/mod/runtime/"

# A stock table with the OEM switches OFF, like the field device shipped.
cat > "$TMP/live/my_product/etc/oplus_vrr_config.json" <<'EOF'
[
    {
        "filter_name": "oplus_adfr_config"
    },
    {
        "touch_idle": true, "hw_enable": false, "sw_enable": false, "adfr_enable": false,
        "timeout": 2500, "darkmode_enable": true
    },
    {
        "cvt": true
    }
]
EOF

cat > "$TMP/bin/mount" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$ASB_LTPO_LOG"
EOF
cat > "$TMP/bin/umount" <<'EOF'
#!/bin/sh
printf 'umount %s\n' "$*" >> "$ASB_LTPO_LOG"
EOF
chmod 0755 "$TMP/bin/mount" "$TMP/bin/umount"
export PATH="$TMP/bin:$PATH"
export ASB_LTPO_LOG="$TMP/mount.log"
export ASB_LTPO_STATE_DIR="$TMP/state"
export ASB_LTPO_PROC_MOUNTS="$TMP/mounts"
export ASB_LTPO_LIVE_ROOT="$TMP/live"
export ASB_LTPO_MODULES_ROOT="$TMP/modules"
: > "$TMP/mounts"

LIVE="$TMP/live/my_product/etc/oplus_vrr_config.json"
# The manifest/payload live under the injected state dir, so build the payload there.
mkdir -p "$TMP/state/ltpo_patched$TMP/live/my_product/etc"
PAYLOAD="$TMP/state/ltpo_patched${LIVE}"
sed 's/"hw_enable": false/"hw_enable": true/; s/"sw_enable": false/"sw_enable": true/' \
    "$LIVE" > "$PAYLOAD"
printf '%s|%s\n' "$LIVE" "$PAYLOAD" > "$TMP/state/ltpo_bind_manifest.txt"

run() { MODDIR="$TMP/mod" sh "$SRC" "$@"; }

# Toggle off: nothing mounts, even with a valid manifest.
printf 'ltpo_force=0\n' > "$TMP/mod/config/governor.conf"
run apply
[ ! -s "$ASB_LTPO_LOG" ] || fail 'mounted while the toggle was off'

# Toggle on + valid manifest: bind happens and ownership is recorded.
printf 'ltpo_force=1\n' > "$TMP/mod/config/governor.conf"
run apply
grep -q -- "--bind $PAYLOAD $LIVE" "$ASB_LTPO_LOG" || fail 'valid manifest was not bound'
[ -f "$TMP/state/ltpo_bind.active" ] || fail 'active marker not written'

# Toggle off with an active bind: it is removed (simulate the kernel view of the bind).
printf "%s %s ext4 rw 0 0\n" "$PAYLOAD" "$LIVE" > "$TMP/mounts"
printf 'ltpo_force=0\n' > "$TMP/mod/config/governor.conf"
run apply
grep -q "umount $LIVE" "$ASB_LTPO_LOG" || fail 'toggle-off did not unbind'
[ ! -f "$TMP/state/ltpo_bind.active" ] || fail 'active marker not cleared'

# Fail-closed: a malformed manifest line must never mount.
printf '%s|%s|extra\n' "$LIVE" "$PAYLOAD" > "$TMP/state/ltpo_bind_manifest.txt"
: > "$ASB_LTPO_LOG"
printf 'ltpo_force=1\n' > "$TMP/mod/config/governor.conf"
run apply
[ ! -s "$ASB_LTPO_LOG" ] || fail 'malformed manifest was mounted'

# Fail-closed: a payload outside the state dir must never mount.
printf '%s|%s\n' "$LIVE" "/etc/passwd" > "$TMP/state/ltpo_bind_manifest.txt"
: > "$ASB_LTPO_LOG"
run apply
[ ! -s "$ASB_LTPO_LOG" ] || fail 'out-of-bounds payload was mounted'

# Fail-closed: a target outside the allowlist must never mount.
printf '%s|%s\n' "/system/etc/hosts" "$PAYLOAD" > "$TMP/state/ltpo_bind_manifest.txt"
: > "$ASB_LTPO_LOG"
run apply
[ ! -s "$ASB_LTPO_LOG" ] || fail 'out-of-allowlist target was mounted'

# Fail-closed: a brace-unbalanced payload must never mount.
printf '%s|%s\n' "$LIVE" "$PAYLOAD" > "$TMP/state/ltpo_bind_manifest.txt"
printf '{ "broken": ' > "$PAYLOAD"
: > "$ASB_LTPO_LOG"
run apply
[ ! -s "$ASB_LTPO_LOG" ] || fail 'unbalanced JSON payload was mounted'

# remove: unbinds regardless of the toggle state.
sed 's/{ "broken": /{ "fixed": true }/' "$PAYLOAD" > "$PAYLOAD.fixed"
mv "$PAYLOAD.fixed" "$PAYLOAD"
# Rebuild a valid payload.
sed 's/"hw_enable": false/"hw_enable": true/' "$LIVE" > "$PAYLOAD"
printf "%s %s ext4 rw 0 0\n" "$PAYLOAD" "$LIVE" > "$TMP/mounts"
: > "$TMP/state/ltpo_bind.active"
: > "$ASB_LTPO_LOG"
printf 'ltpo_force=1\n' > "$TMP/mod/config/governor.conf"
run remove
grep -q "umount $LIVE" "$ASB_LTPO_LOG" || fail 'remove did not unbind'
[ ! -f "$TMP/state/ltpo_bind.active" ] || fail 'remove kept the active marker'

# External touch-LTPO coexistence: explicit ASB enable takes priority (fix236).
# The default-off path is asserted separately below; disabling ASB hands ownership back.
EXT="$TMP/modules/OnePlus15-165HZ-LTPO"
mkdir -p "$EXT"
printf 'id=OnePlus15-165HZ-LTPO\n' > "$EXT/module.prop"
printf '#!/system/bin/sh\n' > "$EXT/vrrd.sh"
printf "%s %s ext4 rw 0 0\n" "$PAYLOAD" "$LIVE" > "$TMP/mounts"
: > "$TMP/state/ltpo_bind.active"
printf 'ltpo_force=1\n' > "$TMP/mod/config/governor.conf"
run apply
[ -f "$TMP/state/ltpo_bind.active" ] || fail 'explicit ASB priority did not retain its bind'
[ "$(run status)" != 'ltpo_external_owner' ] || fail 'explicit ASB priority still yields to the external writer'
: > "$EXT/disable"
run apply
grep -q -- "--bind $PAYLOAD $LIVE" "$ASB_LTPO_LOG" || fail 'ASB did not resume after external disable'
[ -f "$TMP/state/ltpo_bind.active" ] || fail 'ASB ownership did not resume after external disable'
run remove
rm -f "$EXT/disable"
run apply
[ -f "$TMP/state/ltpo_bind.active" ] || fail 'ASB priority did not resume after external re-enable'
run remove

# A separate Force-LTPO-style module can already own a bind on the SAME JSON target.
# ASB must neither stack its payload over that working table nor unmount it on off/remove.
EXT_PAY="$TMP/modules/ltpo/my_product/etc/oplus_vrr_config.json"
mkdir -p "$(dirname "$EXT_PAY")"
printf '[{"external_ltpo":true}]\n' > "$EXT_PAY"
printf '%s %s ext4 rw 0 0\n' "$EXT_PAY" "$LIVE" > "$TMP/mounts"
: > "$TMP/state/ltpo_bind.active"
: > "$ASB_LTPO_LOG"
printf 'ltpo_force=1\n' > "$TMP/mod/config/governor.conf"
run apply
[ "$(run status)" = 'ltpo_external_bind' ] || fail 'external same-target bind not reported'
grep -q -- "--bind $PAYLOAD $LIVE" "$ASB_LTPO_LOG" && fail 'ASB stacked its bind over an external owner'
grep -q "umount $LIVE" "$ASB_LTPO_LOG" && fail 'ASB unmounted an external owner on apply'
[ ! -f "$TMP/state/ltpo_bind.active" ] || fail 'external bind was claimed as ASB active'
run remove
grep -q "umount $LIVE" "$ASB_LTPO_LOG" && fail 'ASB remove unmounted an external owner'

# status vocabulary: default-off yields to an enabled external writer; without one it is off.
# Clear the preceding same-target bind so this assertion exercises the writer-only path.
: > "$TMP/mounts"
printf 'ltpo_force=0\n' > "$TMP/mod/config/governor.conf"
[ "$(run status)" = 'ltpo_external_owner' ] || fail 'default-off external ownership not reported'
: > "$EXT/disable"
: > "$TMP/mounts"
[ "$(run status)" = 'ltpo_off' ] || fail 'status off vocabulary changed'

# --- executable install-patcher fixture: the REAL staging function against fixture
# tables, with only the state root and live path rewritten to the sandbox ---
LT_DIR="$TMP/installer"
mkdir -p "$LT_DIR/asb" "$LT_DIR/live"
sed -n '/^asb_prepare_ltpo_patch()/,/^}/p' "$INSTALL" |
  sed "s|/data/adb/asb|$LT_DIR/asb|g; s|/my_product/etc/oplus_vrr_config.json|$LT_DIR/live/oplus_vrr_config.json|" \
  > "$LT_DIR/func.sh"
lt_patch() { # $1 = fixture table; prints the resulting ltpo_state
  rm -rf "$LT_DIR/asb"; mkdir -p "$LT_DIR/asb"
  cp "$1" "$LT_DIR/live/oplus_vrr_config.json"
  ( ui_print() { :; }; . "$LT_DIR/func.sh"; asb_prepare_ltpo_patch >/dev/null )
  cat "$LT_DIR/asb/ltpo_state" 2>/dev/null || echo missing
}
LT_PAY="$LT_DIR/asb/ltpo_patched$LT_DIR/live/oplus_vrr_config.json"

# OP15-style: every feature already on, telemetry on -> patch with ONLY telemetry cut.
cat > "$LT_DIR/case1.json" <<'JSON'
[
    { "filter_name": "oplus_adfr_config" },
    { "touch_idle": true, "hw_enable": true, "sw_enable": true, "adfr_enable": true, "pdfr": true },
    { "vrr_info_record": true },
    { "big_data": true, "re_cache_miss": true }
]
JSON
[ "$(lt_patch "$LT_DIR/case1.json")" = 'ready' ] || fail 'OP15-style table did not produce a telemetry-cut patch'
python3 - "$LT_PAY" <<'PY' || fail 'OP15-style payload is wrong'
import json, sys
d = json.load(open(sys.argv[1]))
flat = {}
[flat.update(e) for e in d if isinstance(e, dict)]
assert flat['hw_enable'] is True and flat['adfr_enable'] is True, 'features were changed'
assert flat['vrr_info_record'] is False, 'vrr_info_record not cut'
assert flat['big_data'] is False and flat['re_cache_miss'] is False, 'telemetry not cut'
PY

# Donor-style: features off, telemetry on -> everything lands in the right direction.
cat > "$LT_DIR/case2.json" <<'JSON'
[
    { "hw_enable": false, "sw_enable": false, "adfr_enable": false, "pdfr": false,
      "refreshrate_director": false, "limit_fps_when_app_exit": false, "feature_hybrid_acc" : false },
    { "hist_data_enable": true }
]
JSON
[ "$(lt_patch "$LT_DIR/case2.json")" = 'ready' ] || fail 'donor-style table was not patched'
python3 - "$LT_PAY" <<'PY' || fail 'donor-style payload is wrong'
import json, sys
d = json.load(open(sys.argv[1]))
flat = {}
[flat.update(e) for e in d if isinstance(e, dict)]
for k in ('hw_enable','sw_enable','adfr_enable','pdfr','refreshrate_director',
          'limit_fps_when_app_exit','feature_hybrid_acc'):
    assert flat[k] is True, f'{k} not enabled'
assert flat['hist_data_enable'] is False, 'hist_data_enable not cut'
PY

# Ideal table: features on AND telemetry off -> honestly "already", no manifest.
cat > "$LT_DIR/case3.json" <<'JSON'
[
    { "hw_enable": true, "sw_enable": true },
    { "vrr_info_record": false, "big_data": false }
]
JSON
[ "$(lt_patch "$LT_DIR/case3.json")" = 'already' ] || fail 'ideal table not reported as already'
[ ! -f "$LT_DIR/asb/ltpo_bind_manifest.txt" ] || fail 'ideal table still wrote a manifest'

# No table at all -> "unsupported".
rm -rf "$LT_DIR/asb"; mkdir -p "$LT_DIR/asb"; rm -f "$LT_DIR/live/oplus_vrr_config.json"
( ui_print() { :; }; . "$LT_DIR/func.sh"; asb_prepare_ltpo_patch >/dev/null )
[ "$(cat "$LT_DIR/asb/ltpo_state" 2>/dev/null)" = 'unsupported' ] || fail 'missing table not reported unsupported'

echo 'PASS: force-LTPO contract'
)

t_ltpo_range_runtime() (
# Runtime: ltpo_force=1 opens the Android refresh range at both ends (no floor, peak = the
# panel's highest mode), records what it found first, and gives exactly that back on off.
# A video lowering in progress is never recorded as the user's own peak.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL ltpo range: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime" "$T/d" "$T/s"
cp "$ROOT/runtime/asb_ltpo_apply.sh" "$ROOT/runtime/asb_ltpo_lock.sh" "$T/mod/runtime/"
touch "$T/mod/module.prop"
cat > "$T/disp" <<'X'
      DisplayMode{id=1, width=1272, height=2772, peakRefreshRate=60.000004, vsyncRate=60.000004, group=0}
      DisplayMode{id=2, width=1272, height=2772, peakRefreshRate=90.0, vsyncRate=90.0, group=0}
      DisplayMode{id=4, width=1272, height=2772, peakRefreshRate=144.00002, vsyncRate=144.00002, group=0}
      DisplayMode{id=5, width=1272, height=2772, peakRefreshRate=165.0, vsyncRate=165.0, group=0}
X
cat > "$T/bin/settings" <<'S'
#!/bin/sh
case "$1" in
  get) [ -f "$SD/$3" ] && cat "$SD/$3" || echo null ;;
  put) echo "$4" > "$SD/$3" ;;
  delete) rm -f "$SD/$3" ;;
esac
S
chmod +x "$T/bin/settings"
export PATH="$T/bin:$PATH" SD="$T/s" MODDIR="$T/mod" ASB_LTPO_STATE_DIR="$T/d" ASB_LTPO_DISPLAY_DUMP="$T/disp"
A="$T/mod/runtime/asb_ltpo_apply.sh"
echo 120.0 > "$T/s/peak_refresh_rate"; echo 60.0 > "$T/s/min_refresh_rate"

echo ltpo_force=1 > "$T/mod/config/governor.conf"; sh "$A" apply
[ "$(cat "$T/s/peak_refresh_rate")" = 165.0 ] || f "peak not raised to the panel maximum: $(cat "$T/s/peak_refresh_rate")"
[ -f "$T/s/min_refresh_rate" ] && f "refresh floor not removed"
grep -qx 'peak=120.0' "$T/d/ltpo_range.orig" && grep -qx 'min=60.0' "$T/d/ltpo_range.orig" || f "baseline not recorded"
# Re-apply must not overwrite the baseline with ASB's own values.
sh "$A" apply
grep -qx 'peak=120.0' "$T/d/ltpo_range.orig" || f "baseline overwritten on re-apply"

# The asbdiag diagnostic line: the deleted floor must read as the open range, and the
# recorded originals must not glue onto an empty value - the fix192 field report printed
# "min= recorded=peak=120.0 min=__unset" on two different devices (fix196).
_rng="$(sh "$A" range)"
case "$_rng" in
  "max_mode=165 peak=165.0 min=none (floor open) original: peak=120.0 min=60.0") : ;;
  *) f "range diagnostic garbled: $_rng" ;;
esac

echo ltpo_force=0 > "$T/mod/config/governor.conf"; sh "$A" apply
[ "$(cat "$T/s/peak_refresh_rate")" = 120.0 ] && [ "$(cat "$T/s/min_refresh_rate")" = 60.0 ] || f "off did not restore peak/min"
[ -f "$T/d/ltpo_range.orig" ] && f "baseline kept after restore"

# Unset values come back as unset, including a floor written by somebody else while
# ASB owned the range: __unset is a value to restore, not permission to leave a new floor.
rm -f "$T/s/peak_refresh_rate" "$T/s/min_refresh_rate"
echo ltpo_force=1 > "$T/mod/config/governor.conf"; sh "$A" apply
grep -qx 'peak=__unset' "$T/d/ltpo_range.orig" || f "unset peak not recorded as unset"
echo 90.0 > "$T/s/min_refresh_rate"
echo ltpo_force=0 > "$T/mod/config/governor.conf"; sh "$A" apply
[ -f "$T/s/peak_refresh_rate" ] && f "unset peak not deleted on restore"
[ -f "$T/s/min_refresh_rate" ] && f "unset min left a later 90 Hz floor behind"

# Booting into a lowered video peak: the video record's original is the user's peak.
echo 60.0 > "$T/s/peak_refresh_rate"
printf 'orig=144.0\nset=60.0\ncontent=30\nsince=1\n' > "$T/d/ltpo_video.lowered"
echo ltpo_force=1 > "$T/mod/config/governor.conf"; sh "$A" apply
grep -qx 'peak=144.0' "$T/d/ltpo_range.orig" || f "a lowered video peak was recorded as the user's"
[ "$(cat "$T/s/peak_refresh_rate")" = 60.0 ] || f "range fought the video watcher while lowered"
grep -qx 'orig=165.0' "$T/d/ltpo_video.lowered" || f "open peak not handed to the video record"

# The diagnostic stays readable with an unset baseline too (nothing was ever recorded).
rm -f "$T/d/ltpo_video.lowered"
_rng="$(sh "$A" range)"
case "$_rng" in
  "max_mode=165 peak=60.0 min=none (floor open) original: peak=144.0 min=__unset") : ;;
  *) f "range diagnostic with a video-held peak garbled: $_rng" ;;
esac

# External touch-LTPO with explicit ASB priority: ASB opens its own range and keeps
# the exact baseline for handback; the external writer no longer forces a yield.
mkdir -p "$T/modules/OnePlus15-165HZ-LTPO"
printf 'id=OnePlus15-165HZ-LTPO\n' > "$T/modules/OnePlus15-165HZ-LTPO/module.prop"
printf '#!/system/bin/sh\n' > "$T/modules/OnePlus15-165HZ-LTPO/vrrd.sh"
export ASB_LTPO_MODULES_ROOT="$T/modules"
echo ltpo_force=1 > "$T/mod/config/governor.conf"
sh "$A" apply
[ "$(cat "$T/s/peak_refresh_rate")" = 165.0 ] || f "ASB priority did not open the panel maximum"
[ -f "$T/d/ltpo_range.orig" ] || f "ASB priority discarded the exact range baseline"
[ "$(sh "$A" status)" != ltpo_external_owner ] || f "explicit ASB priority still reports an external owner"
: > "$T/modules/OnePlus15-165HZ-LTPO/disable"
sh "$A" apply
[ "$(cat "$T/s/peak_refresh_rate")" = 165.0 ] || f "ASB range did not resume after external disable"

[ "$fail" = 0 ] && echo "PASS ltpo range runtime"
exit "$fail"
)

t_ltpo_extreme_runtime() (
# Runtime (dev17): with Panel Maximum on Touch on, ASB unlocks OnePlus's extreme-refresh
# AVAILABILITY globals so the panel's top mode is reachable past the ROM's 120 Hz app cap,
# records what was there first, and hands it back exactly on Off or when the master goes off.
# It never writes a force-global-on key (that would pin the panel high and defeat on-touch).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL ltpo extreme: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime" "$T/d" "$T/s"
cp "$ROOT/runtime/asb_ltpo_apply.sh" "$ROOT/runtime/asb_ltpo_lock.sh" "$T/mod/runtime/"
touch "$T/mod/module.prop"
cat > "$T/disp" <<'X'
      DisplayMode{id=5, width=1272, height=2772, peakRefreshRate=165.0, vsyncRate=165.0, group=0}
X
cat > "$T/bin/settings" <<'S'
#!/bin/sh
case "$1" in
  get) [ -f "$SD/$3" ] && cat "$SD/$3" || echo null ;;
  put) echo "$4" > "$SD/$3" ;;
  delete) rm -f "$SD/$3" ;;
esac
S
chmod +x "$T/bin/settings"
export PATH="$T/bin:$PATH" SD="$T/s" MODDIR="$T/mod" ASB_LTPO_STATE_DIR="$T/d" ASB_LTPO_DISPLAY_DUMP="$T/disp"
A="$T/mod/runtime/asb_ltpo_apply.sh"
# One global already present (value 0), the other absent: both must be recorded as-found.
echo 0 > "$T/s/oost_extreme_refresh_165"

printf 'ltpo_force=1\nltpo_peak_force=1\n' > "$T/mod/config/governor.conf"; sh "$A" apply
[ "$(cat "$T/s/oost_settings_unlock_refresh_rate" 2>/dev/null)" = 1 ] || f "availability unlock not set"
[ "$(cat "$T/s/oost_extreme_refresh_165" 2>/dev/null)" = 1 ] || f "extreme 165 not set"
[ -f "$T/s/oost_settings_force_global_extreme_refresh_rate" ] && f "a force-global-on key must never be written"
grep -qx 'oost_settings_unlock_refresh_rate=__unset' "$T/d/ltpo_extreme.orig" || f "absent global not recorded as unset: $(cat "$T/d/ltpo_extreme.orig" 2>/dev/null)"
grep -qx 'oost_extreme_refresh_165=0' "$T/d/ltpo_extreme.orig" || f "prior value 0 not recorded"
case "$(sh "$A" peak)" in *extreme=on*) : ;; *) f "peak status does not report the unlock: $(sh "$A" peak)" ;; esac
# Re-apply keeps the baseline (never records ASB's own 1s as the user's values).
sh "$A" apply
grep -qx 'oost_extreme_refresh_165=0' "$T/d/ltpo_extreme.orig" || f "baseline overwritten on re-apply"

# Peak off, master still on: availability handed back exactly, record cleared.
printf 'ltpo_force=1\nltpo_peak_force=0\n' > "$T/mod/config/governor.conf"; sh "$A" apply
[ -f "$T/s/oost_settings_unlock_refresh_rate" ] && f "an absent global was left behind on restore"
[ "$(cat "$T/s/oost_extreme_refresh_165" 2>/dev/null)" = 0 ] || f "prior value not restored"
[ -f "$T/d/ltpo_extreme.orig" ] && f "record kept after restore"
case "$(sh "$A" peak)" in *extreme=off*) : ;; *) f "peak status still reports the unlock after restore" ;; esac

# Re-enable, then drop the master: the off path restores the unlock too.
printf 'ltpo_force=1\nltpo_peak_force=1\n' > "$T/mod/config/governor.conf"; sh "$A" apply
[ "$(cat "$T/s/oost_settings_unlock_refresh_rate" 2>/dev/null)" = 1 ] || f "unlock not re-set on re-enable"
echo ltpo_force=0 > "$T/mod/config/governor.conf"; sh "$A" apply
[ -f "$T/s/oost_settings_unlock_refresh_rate" ] && f "unlock not handed back when the master went off"
[ -f "$T/d/ltpo_extreme.orig" ] && f "record kept after master off"

# The source must not carry a force-global-on key at all.
grep -q 'force_global_extreme_refresh_rate' "$ROOT/runtime/asb_ltpo_apply.sh" && f "force-global-on key present in the runtime"

[ "$fail" = 0 ] && echo "PASS ltpo extreme runtime"
exit "$fail"
)

t_battery_fix_runtime() (
# Runtime (dev17): Infirmary Battery Fix. Offered only at 100% on charge; `run` arms a
# one-shot flag, `boot` (post-fs-data, next boot) deletes exactly the three batterystats
# files under /data/system and nothing else, then clears the flag. No battery claim here -
# this only resets Android's stored usage record.
# dev18: `run` also starts a background recompile whose progress (total/done/ok/fail/current
# app), stop, busy, interruption and failure are visible in `status`, and the reset reports
# whether Android has written a new record since.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL battery fix: $*" >&2; fail=1; }
A="$ROOT/runtime/asb_battery_fix.sh"
[ -f "$A" ] || { echo "FAIL battery fix: runtime missing" >&2; exit 1; }
mkdir -p "$T/d" "$T/sys"
export ASB_BFIX_STATE_DIR="$T/d" ASB_BFIX_SYSDIR="$T/sys" ASB_BFIX_NO_DEXOPT=1
# Seed the three real targets plus a decoy that must survive.
for b in batterystats.bin batterystats-checkin.bin batterystats-daily.xml packages.xml; do echo seed > "$T/sys/$b"; done

# Eligibility gate.
ASB_BFIX_FAKE_PLUGGED=0 ASB_BFIX_FAKE_LEVEL=100 sh "$A" eligible | grep 'eligible=0 reason=not_charging' >/dev/null || f "discharging at 100 not blocked"
ASB_BFIX_FAKE_PLUGGED=1 ASB_BFIX_FAKE_LEVEL=95  sh "$A" eligible | grep 'eligible=0 reason=not_full' >/dev/null || f "95% on charge not blocked"
ASB_BFIX_FAKE_PLUGGED=1 ASB_BFIX_FAKE_LEVEL=100 sh "$A" eligible | grep 'eligible=1' >/dev/null || f "100% on charge not eligible"

# run refused when not eligible: no flag armed.
ASB_BFIX_FAKE_PLUGGED=0 ASB_BFIX_FAKE_LEVEL=100 sh "$A" run | grep 'result=refused' >/dev/null || f "run not refused while discharging"
[ -f "$T/d/battery_fix.pending" ] && f "a refused run still armed the reset"

# run armed when eligible.
ASB_BFIX_FAKE_PLUGGED=1 ASB_BFIX_FAKE_LEVEL=100 sh "$A" run | grep 'result=armed reset_on=reboot' >/dev/null || f "eligible run did not arm"
[ -f "$T/d/battery_fix.pending" ] || f "armed run wrote no pending flag"
sh "$A" status | grep 'reset=pending' >/dev/null || f "status does not show the pending reset"

# Never report an armed reset if its state cannot be written.
printf blocked > "$T/not-a-dir"
ASB_BFIX_STATE_DIR="$T/not-a-dir" ASB_BFIX_FAKE_PLUGGED=1 ASB_BFIX_FAKE_LEVEL=100 sh "$A" run 2>/dev/null | grep 'result=failed reason=state_write' >/dev/null || f "unwritable state reported an armed reset"

# boot deletes exactly the three files, keeps the decoy, clears the flag.
sh "$A" boot
for b in batterystats.bin batterystats-checkin.bin batterystats-daily.xml; do
  [ -e "$T/sys/$b" ] && f "$b was not deleted at boot"
done
[ -e "$T/sys/packages.xml" ] || f "boot deleted a file it must never touch"
[ -f "$T/d/battery_fix.pending" ] && f "pending flag not cleared after boot"
sh "$A" status | grep 'reset=none' >/dev/null || f "status still pending after boot"
grep -q 'batterystats.bin' "$T/d/battery_fix.last" || f "last log did not record what was removed"

# boot is a no-op without a flag (idempotent across reboots).
echo keep > "$T/sys/batterystats.bin"
sh "$A" boot
[ -e "$T/sys/batterystats.bin" ] || f "a second boot deleted stats with no pending flag"

# cancel clears an armed reset.
ASB_BFIX_FAKE_PLUGGED=1 ASB_BFIX_FAKE_LEVEL=100 sh "$A" run >/dev/null
sh "$A" cancel | grep 'result=cancelled' >/dev/null || f "cancel did not report cancelled"
[ -f "$T/d/battery_fix.pending" ] && f "cancel left the pending flag"

# post-fs-data wires the one-shot boot, gated on the flag.
grep -q 'asb_battery_fix.sh" boot' "$ROOT/post-fs-data.sh" || f "post-fs-data never runs the boot reset"
grep -q 'battery_fix.pending' "$ROOT/post-fs-data.sh" || f "post-fs-data boot not gated by the pending flag"
grep -q 'rm -rf /data/adb/asb/battery_fix.lock' "$ROOT/post-fs-data.sh" || f "a lock left by a reboot mid-compile is never cleared"
grep -q 'battery_fix.pkgs\.\*' "$ROOT/post-fs-data.sh" || f "a reboot leaves the worker package list behind"
grep -q 'battery_fix.compile\.tmp\.\*' "$ROOT/post-fs-data.sh" || f "a reboot leaves an atomic progress temp behind"

# dev18: the recompile reports real progress. A scripted compiler stands in for
# `cmd package compile`; "Success" in its output is the only thing counted as success.
unset ASB_BFIX_NO_DEXOPT
export ASB_BFIX_NO_BGJOB=1 ASB_BFIX_FAKE_PLUGGED=1 ASB_BFIX_FAKE_LEVEL=100
cat > "$T/fc.sh" <<'EOF'
[ -n "${FC_SLEEP:-}" ] && sleep "$FC_SLEEP"
case "$1" in *bad*) echo 'Failure: compile error' ;; *) echo 'Success' ;; esac
EOF
export ASB_BFIX_COMPILE_CMD="sh $T/fc.sh"
st() { sh "$A" status; }
kv() { st | tr ' ' '\n' | sed -n "s/^$1=//p"; }
out="$(ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='a.one b.bad c.three' sh "$A" run)"
echo "$out" | grep 'result=armed reset_on=reboot compile=started' >/dev/null || f "eligible run did not start the recompile: $out"
[ "$(kv compile)" = done ] || f "finished recompile not reported done: $(st)"
[ "$(kv total)/$(kv done)/$(kv ok)/$(kv fail)" = 3/3/2/1 ] || f "progress counts wrong: $(st)"
[ "$(kv cur)" = - ] || f "a finished run still names a current app"
case "$(kv finished)" in ''|-|*[!0-9]*) f "finished time missing" ;; esac
[ -d "$T/d/battery_fix.lock" ] && f "the worker left its lock behind"
ls "$T/d"/battery_fix.pkgs.* >/dev/null 2>&1 && f "the worker left its package list behind"
for k in eligible reason level charging reset compile phase total done ok fail cur started finished now last_reset removed missing fresh; do
  st | grep "\(^\| \)$k=" >/dev/null || f "status lacks $k"
done

out="$(ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='' sh "$A" run)"
[ "$(kv compile)/$(kv phase)" = failed/no_packages ] || f "an empty app list was not reported as failed: $(st)"

FC_SLEEP=1 ASB_BFIX_FAKE_PKGS='p.1 p.2 p.3 p.4 p.5 p.6' sh "$A" run >/dev/null
i=0; while [ "$i" -lt 30 ] && [ "$(kv done)" != 1 ]; do sleep 0.2; i=$((i + 1)); done
[ "$(kv compile)" = running ] || f "a running recompile is not reported running: $(st)"
case "$(kv cur)" in p.*) : ;; *) f "the current app is not named: $(st)" ;; esac
[ "$(kv total)" = 6 ] || f "total not known while running"
sh "$A" run | grep 'compile=busy' >/dev/null || f "a second run started another worker"
sh "$A" stop | grep 'result=stopping' >/dev/null || f "stop not accepted while running"
i=0; while [ "$i" -lt 40 ] && [ "$(kv compile)" = running ]; do sleep 0.2; i=$((i + 1)); done
[ "$(kv compile)" = stopped ] || f "stop did not end the recompile: $(st)"
d="$(kv done)"; [ "$d" -ge 1 ] && [ "$d" -lt 6 ] || f "stop did not take effect after the current app: done=$d"
sh "$A" stop | grep 'result=idle' >/dev/null || f "stop reported work when nothing runs"
[ -f "$T/d/battery_fix.stop" ] && f "the stop request outlived the run"

# dev21: an externally terminated worker runs the same cleanup as normal Stop. Its last
# complete record remains visible as interrupted; no package list, atomic temp or lock stays.
FC_SLEEP=2 ASB_BFIX_FAKE_PKGS='term.one term.two term.three' sh "$A" run >/dev/null
i=0; while [ "$i" -lt 30 ] && [ "$(kv compile)" != running ]; do sleep 0.2; i=$((i + 1)); done
[ "$(kv compile)" = running ] || f "termination fixture never started: $(st)"
_term_pid="$(sed -n 's/^pid=//p' "$T/d/battery_fix.compile" | head -1)"
case "$_term_pid" in ''|*[!0-9]*) f "termination fixture has no worker pid" ;; *) kill -TERM "$_term_pid" 2>/dev/null ;; esac
i=0; while [ "$i" -lt 50 ] && [ "$(kv compile)" = running ]; do sleep 0.2; i=$((i + 1)); done
[ "$(kv compile)" = interrupted ] || f "a terminated worker is not reported interrupted: $(st)"
ls "$T/d"/battery_fix.pkgs.* "$T/d"/battery_fix.compile.tmp.* >/dev/null 2>&1 && f "a terminated worker left temporary files"
[ -d "$T/d/battery_fix.lock" ] && f "a terminated worker left its lock behind"
[ -f "$T/d/battery_fix.compile" ] || f "termination discarded the last useful progress evidence"

printf 'state=running\nphase=compile\ntotal=9\ndone=4\nok=4\nfail=0\ncur=x\nstarted=1\nfinished=-\npid=%s\nboot=old-boot\n' "$$" > "$T/d/battery_fix.compile"
[ "$(ASB_BFIX_BOOT_ID=new-boot sh "$A" status | tr ' ' '\n' | sed -n 's/^compile=//p')" = interrupted ] || f "a run from a previous boot still shows as running"
dead="$(sh -c 'echo $$')"
printf 'state=running\nphase=compile\ntotal=9\ndone=4\nok=4\nfail=0\ncur=x\nstarted=1\nfinished=-\npid=%s\nboot=same\n' "$dead" > "$T/d/battery_fix.compile"
[ "$(ASB_BFIX_BOOT_ID=same sh "$A" status | tr ' ' '\n' | sed -n 's/^compile=//p')" = interrupted ] || f "a dead worker still shows as running"

# test40 field report: a reboot in the middle of the recompile (120 of 975) reset the
# statistics anyway. The reset now waits for the recompile: a run cut short by a reboot keeps
# the reset scheduled (state persisted as interrupted), and it applies at the first boot after
# the recompile has ended.
echo keep > "$T/sys/batterystats.bin"
printf 'armed_at=1\nlevel=100\n' > "$T/d/battery_fix.pending"
ASB_BFIX_BOOT_ID=boot-after sh "$A" boot
[ -f "$T/d/battery_fix.pending" ] || f "a reboot mid-recompile applied the reset"
[ -e "$T/sys/batterystats.bin" ] || f "a reboot mid-recompile deleted the statistics"
grep -qx 'state=interrupted' "$T/d/battery_fix.compile" || f "the cut-short recompile was not kept as interrupted: $(cat "$T/d/battery_fix.compile")"
ASB_BFIX_BOOT_ID=boot-later sh "$A" boot
[ -f "$T/d/battery_fix.pending" ] && [ -e "$T/sys/batterystats.bin" ] || f "a second reboot before the recompile ended applied the reset"
sed -i 's/^state=interrupted$/state=done/' "$T/d/battery_fix.compile"

# The reset's outcome is read back: fresh=1 only once Android has written a new record.
sh "$A" boot
[ -e "$T/sys/batterystats.bin" ] && f "the reset did not apply once the recompile had ended"
echo old > "$T/sys/batterystats.bin"; touch -d '@1000' "$T/sys/batterystats.bin"
[ "$(kv fresh)" = 0 ] || f "an old record was reported as a fresh one: $(st)"
touch "$T/sys/batterystats.bin"
[ "$(kv fresh)" = 1 ] || f "a new record was not detected: $(st)"
[ "$(kv reset)" = none ] || f "the reset stayed pending after boot"

# dev49, from a user's export: "succeeded 0, failed 560" with no reason, a reset dated
# months back and "1 of 3 files removed". Every recompile refused now stops early and the
# first answer is kept; the fallback `pm compile` runs when `cmd` rejects the options.
cat > "$T/rf.sh" <<'EOF'
echo "$1" >> "$RF_LOG"
printf 'Error: Failed to compile package %s\nmore\n' "$1"
EOF
export RF_LOG="$T/rf.log"; : > "$RF_LOG"
ASB_BFIX_COMPILE_CMD="sh $T/rf.sh" ASB_BFIX_REFUSE_AFTER=4 ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='r.1 r.2 r.3 r.4 r.5 r.6 r.7 r.8' sh "$A" run >/dev/null
[ "$(kv compile)/$(kv done)/$(kv ok)/$(kv fail)" = refused/4/0/4 ] || f "uniform refusals did not stop early: $(st)"
[ "$(wc -l < "$RF_LOG" | tr -d ' ')" = 4 ] || f "the worker kept compiling after the refusal limit"
[ "$(st | sed -n 's/^err_text=//p')" = 'Error: Failed to compile package r.1' ] || f "first refusal reason not kept: $(st)"
[ "$(st | grep -c .)" = 2 ] || f "status should be one line plus the reason line"
ASB_BFIX_COMPILE_CMD="sh $T/fc.sh" ASB_BFIX_REFUSE_AFTER=2 ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='x.bad y.bad z.one' sh "$A" run >/dev/null
[ "$(kv compile)" = refused ] || f "two leading failures with limit 2 should stop: $(st)"
ASB_BFIX_COMPILE_CMD="sh $T/fc.sh" ASB_BFIX_REFUSE_AFTER=2 ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='z.one x.bad y.bad w.bad' sh "$A" run >/dev/null
[ "$(kv compile)/$(kv ok)/$(kv fail)" = done/1/3 ] || f "one success must keep the run going: $(st)"
st | grep '^err_text=Failure: compile error$' >/dev/null || f "a mixed run lost its first failure reason"
ASB_BFIX_COMPILE_CMD="sh $T/fc.sh" ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='a.ok' sh "$A" run >/dev/null
st | grep '^err_text=' >/dev/null && f "a clean run still shows a failure reason"
grep -q 'pm compile -m speed-profile -f "\$1"' "$A" || f "no pm fallback when cmd rejects the options or the Binder transaction fails"
mkdir -p "$T/bin"
cat > "$T/bin/cmd" <<'EOF'
#!/bin/sh
echo 'cmd: Failure calling service package: Failed transaction (2147483646)'
EOF
cat > "$T/bin/pm" <<'EOF'
#!/bin/sh
echo "$*" >> "$PM_FALLBACK_LOG"
echo 'Success'
EOF
chmod 0755 "$T/bin/cmd" "$T/bin/pm"
export PM_FALLBACK_LOG="$T/pm-fallback.log"
unset ASB_BFIX_COMPILE_CMD
PATH="$T/bin:$PATH" ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='binder.one' sh "$A" run >/dev/null
[ "$(kv compile)/$(kv ok)/$(kv fail)" = done/1/0 ] || f "pm fallback did not recover a Binder transaction failure: $(st)"
grep -qx 'compile -m speed-profile -f binder.one' "$PM_FALLBACK_LOG" || f "pm fallback lost the force flag: $(cat "$PM_FALLBACK_LOG" 2>/dev/null)"

# buildfix37: a generic cmd failure also reaches pm; if both forced requests fail,
# the ordinary package-scoped speed-profile request can still succeed without -f.
cat > "$T/bin/cmd" <<'EOF'
#!/bin/sh
printf 'cmd %s\n' "$*" >> "$PM_FALLBACK_LOG"
echo 'Failure: compile error'
exit 1
EOF
cat > "$T/bin/pm" <<'EOF'
#!/bin/sh
printf 'pm %s\n' "$*" >> "$PM_FALLBACK_LOG"
case "$*" in
  'compile -m speed-profile soft.one') echo 'Success'; exit 0 ;;
  *) echo 'Failure: compile error'; exit 1 ;;
esac
EOF
chmod 0755 "$T/bin/cmd" "$T/bin/pm"
: > "$PM_FALLBACK_LOG"
PATH="$T/bin:$PATH" ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='soft.one' sh "$A" run >/dev/null
[ "$(kv compile)/$(kv ok)/$(kv fail)" = done/1/0 ] || f "ordinary package-scoped fallback did not recover forced/generic failures: $(st)"
grep -qx 'pm compile -m speed-profile -f soft.one' "$PM_FALLBACK_LOG" && grep -qx 'pm compile -m speed-profile soft.one' "$PM_FALLBACK_LOG" \
  || f "forced pm and ordinary package-scoped requests were not both attempted: $(cat "$PM_FALLBACK_LOG")"
[ "$(grep -c 'compile .* -a' "$PM_FALLBACK_LOG")" = 0 ] || f "ordinary fallback used aggregate compile"

# dev66 buildfix9: Binder refusal is bounded and package-scoped. Android's aggregate
# compile operation is never called: its success cannot prove every requested package, and
# its own Failed transaction was the reported defect. Unprocessed packages stay uncounted.
cat > "$T/bin/cmd" <<'EOF'
#!/bin/sh
printf 'cmd %s\n' "$*" >> "$BINDER_LOG"
case "$*" in
  'package bg-dexopt-job') [ "${BG_JOB:-fail}" = success ] && exit 0 || { echo 'cmd: Failure calling service package: Failed transaction (2147483646)'; exit 1; } ;;
  'package compile -m speed-profile -f p.good') echo 'Success' ;;
  *) echo 'cmd: Failure calling service package: Failed transaction (2147483646)'; exit 1 ;;
esac
EOF
cat > "$T/bin/pm" <<'EOF'
#!/bin/sh
printf 'pm %s\n' "$*" >> "$BINDER_LOG"
case "$*" in
  'bg-dexopt-job') [ "${PM_BG_JOB:-fail}" = success ] && exit 0 ;;
esac
echo 'pm: Failure calling service package: Failed transaction (2147483646)'
exit 1
EOF
chmod 0755 "$T/bin/cmd" "$T/bin/pm"
export BINDER_LOG="$T/binder.log"
_binder_pkgs='binder.1 binder.2 binder.3 binder.4 binder.5 binder.6'
: > "$BINDER_LOG"
PATH="$T/bin:$PATH" BG_JOB=success ASB_BFIX_NO_BGJOB=0 ASB_BFIX_BINDER_REFUSE_AFTER=3 ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS="$_binder_pkgs" sh "$A" run >/dev/null
[ "$(kv compile)/$(kv done)/$(kv ok)/$(kv fail)" = scheduled/3/0/3 ] || f "uniform Binder refusal did not schedule honest background recovery: $(st)"
[ "$(grep -c '^cmd package compile .*binder\.' "$BINDER_LOG")" = 6 ] || f "Binder refusal did not stop after the configured package-scoped streak"
[ "$(grep -c '^pm compile .*binder\.' "$BINDER_LOG")" = 6 ] || f "package-scoped pm fallback count differs from the Binder streak"
[ "$(grep -c '^cmd package bg-dexopt-job$' "$BINDER_LOG")" = 1 ] || f "accepted background recovery was not requested exactly once"
[ "$(grep -c 'compile .* -a' "$BINDER_LOG")" = 0 ] || f "an aggregate compile call survived Binder recovery"
st | grep '^err_text=.*Failed transaction (2147483646)' >/dev/null || f "Binder refusal lost Android's answer: $(st)"
: > "$BINDER_LOG"
PATH="$T/bin:$PATH" BG_JOB=fail ASB_BFIX_NO_BGJOB=0 ASB_BFIX_BINDER_REFUSE_AFTER=3 ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS="$_binder_pkgs" sh "$A" run >/dev/null
[ "$(kv compile)/$(kv done)/$(kv ok)/$(kv fail)" = refused/3/0/3 ] || f "rejected background recovery was not reported as refused: $(st)"
: > "$BINDER_LOG"
PATH="$T/bin:$PATH" BG_JOB=fail PM_BG_JOB=success ASB_BFIX_NO_BGJOB=0 ASB_BFIX_BINDER_REFUSE_AFTER=3 ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS="$_binder_pkgs" sh "$A" run >/dev/null
[ "$(kv compile)/$(kv done)/$(kv ok)/$(kv fail)" = scheduled/3/0/3 ] || f "pm background recovery did not recover rejected cmd scheduling: $(st)"
[ "$(grep -c '^cmd package bg-dexopt-job$' "$BINDER_LOG")" = 1 ] || f "cmd background recovery was not tried first"
[ "$(grep -c '^pm bg-dexopt-job$' "$BINDER_LOG")" = 1 ] || f "pm background recovery was not tried exactly once"
[ "$(grep -c 'compile .* -a' "$BINDER_LOG")" = 0 ] || f "pm Binder recovery used aggregate compile"
: > "$BINDER_LOG"
PATH="$T/bin:$PATH" BG_JOB=fail PM_BG_JOB=fail ASB_BFIX_NO_BGJOB=0 ASB_BFIX_BINDER_REFUSE_AFTER=3 ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS="$_binder_pkgs" sh "$A" run >/dev/null
[ "$(kv compile)/$(kv done)/$(kv ok)/$(kv fail)" = refused/3/0/3 ] || f "rejected background recovery was not reported as refused: $(st)"
[ "$(grep -c '^pm bg-dexopt-job$' "$BINDER_LOG")" = 1 ] || f "both standard background channels were not attempted"
[ "$(grep -c 'compile .* -a' "$BINDER_LOG")" = 0 ] || f "failed Binder recovery used aggregate compile"
: > "$BINDER_LOG"
PATH="$T/bin:$PATH" ASB_BFIX_NO_BGJOB=1 ASB_BFIX_BINDER_REFUSE_AFTER=3 ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='p.good p.bad1 p.bad2 p.bad3 p.bad4 p.bad5' sh "$A" run >/dev/null
[ "$(kv compile)/$(kv total)/$(kv done)/$(kv ok)/$(kv fail)" = partial/6/4/1/3 ] || f "partial success was hidden or unprocessed apps were fabricated as done: $(st)"
[ "$(grep -c '^cmd package compile ' "$BINDER_LOG")" = 7 ] || f "partial Binder recovery did not stop after three failures following one success"
[ "$(grep -c 'compile .* -a' "$BINDER_LOG")" = 0 ] || f "partial recovery used aggregate compile"
! grep -Eq '(cmd package compile|pm compile).* -a' "$A" || f "runtime still contains an all-package compile writer"
! grep -Eq '_bf_compile_bulk|phase === .bulk|bfx_art_bulk' "$A" || f "runtime still contains aggregate recovery state"
! grep -Ei 'dalvik|dex2oat|art reset|art clear' "$A" || f "Battery Fix contains an unproven ART/Dalvik reset"
unset ASB_BFIX_COMPILE_CMD

# Files Android never created are absent, not failures; a boot clock earlier than the arm
# time is not written as the reset time; `settle` derives it later in the same boot.
rm -f "$T/sys/batterystats-checkin.bin" "$T/sys/batterystats-daily.xml"; echo x > "$T/sys/batterystats.bin"
printf 'armed_at=%s\nlevel=100\n' "$(( $(date +%s) + 100000 ))" > "$T/d/battery_fix.pending"
ASB_BFIX_BOOT_ID=bootA ASB_BFIX_UPTIME=20 sh "$A" boot
grep -qx 'done_at=' "$T/d/battery_fix.last" || f "a boot clock behind the arm time was recorded: $(cat "$T/d/battery_fix.last")"
grep -qx 'absent=batterystats-checkin.bin,batterystats-daily.xml' "$T/d/battery_fix.last" && grep -qx 'missing=-' "$T/d/battery_fix.last" \
  && grep -qx 'removed=batterystats.bin' "$T/d/battery_fix.last" || f "absent files counted as failures: $(cat "$T/d/battery_fix.last")"
[ "$(ASB_BFIX_BOOT_ID=bootA ASB_BFIX_UPTIME=30 sh "$A" status | tr ' ' '\n' | sed -n 's/^last_reset=//p')" = boot ] || f "an unsettled reset is not reported as boot"
sed -i "s/^armed_at=.*/armed_at=1000/" "$T/d/battery_fix.last"
ASB_BFIX_BOOT_ID=bootB ASB_BFIX_UPTIME=500 sh "$A" settle
grep -qx 'done_at=' "$T/d/battery_fix.last" || f "settle used uptime from another boot"
n0="$(date +%s)"
ASB_BFIX_BOOT_ID=bootA ASB_BFIX_UPTIME=500 sh "$A" settle
v="$(sed -n 's/^done_at=//p' "$T/d/battery_fix.last")"
case "$v" in ''|*[!0-9]*) f "settle did not derive the reset time" ;; *)
  d=$(( n0 - 480 - v )); [ "$d" -ge -2 ] && [ "$d" -le 2 ] || f "settled time is off by $d s" ;; esac
grep -q 'absent=' "$T/d/battery_fix.last" && grep -q 'removed=batterystats.bin' "$T/d/battery_fix.last" || f "settle lost the file accounting"
sed -i 's/^done_at=.*/done_at=1000/' "$T/d/battery_fix.last"
ASB_BFIX_BOOT_ID=bootA ASB_BFIX_UPTIME=500 sh "$A" settle
v2="$(sed -n 's/^done_at=//p' "$T/d/battery_fix.last")"
case "$v2" in ''|*[!0-9]*) f "rebuilt RTC timestamp is invalid: $v2" ;; *) d=$((v2-v)); [ "$d" -ge -2 ] && [ "$d" -le 2 ] || f "a wrong RTC reset timestamp was not rebuilt from uptime: before=$v after=$v2" ;; esac
st | tr ' ' '\n' | grep '^absent=batterystats-checkin.bin,batterystats-daily.xml$' >/dev/null || f "status lacks absent files"
grep -q "grep -q '^done_at=\$' /data/adb/asb/battery_fix.last" "$ROOT/service.sh" && grep -q 'asb_battery_fix.sh" settle' "$ROOT/service.sh" || f "service.sh never settles the reset time"
# The card shows the run from the tap on: `run` writes running/listing (lock held, no pid yet)
# before the worker reads the list of apps, so no "Reboot to finish" window opens.
rm -f "$T/d/battery_fix.compile" "$T/d/battery_fix.done" "$T/d/battery_fix.pending"
export ASB_BFIX_COMPILE_CMD="sh $T/fc.sh"
ASB_BFIX_FAKE_PKGS='l.one l.two' FC_SLEEP=1 sh "$A" run >/dev/null
[ "$(kv compile)" = running ] || f "right after run the recompile is not shown as running: $(st)"
[ "$(kv reset)" = pending ] || f "run did not schedule the reset"
i=0; while [ "$i" -lt 60 ] && [ "$(kv compile)" = running ]; do sleep 0.2; i=$((i + 1)); done
[ "$(kv compile)" = done ] || f "the listing run never finished: $(st)"
[ -f "$T/d/battery_fix.done" ] && f "a finished run left its list of attempted apps"

# Resume: a run cut short continues after the apps it already attempted, with the counts kept.
cat > "$T/fcl.sh" <<'FCL'
echo "$1" >> "$FC_LOG"
[ -n "${FC_SLEEP:-}" ] && sleep "$FC_SLEEP"
case "$1" in *bad*) echo 'Failure: compile error' ;; *) echo 'Success' ;; esac
FCL
printf '' > "$T/fc.log"
export FC_LOG="$T/fc.log" ASB_BFIX_COMPILE_CMD="sh $T/fcl.sh"
FC_SLEEP=1 ASB_BFIX_FAKE_PKGS='r.a r.bad r.c r.d r.e' sh "$A" run >/dev/null
i=0; while [ "$i" -lt 60 ] && [ "$(kv done)" != 2 ]; do sleep 0.1; i=$((i + 1)); done
_rp="$(sed -n 's/^pid=//p' "$T/d/battery_fix.compile" | head -1)"
case "$_rp" in ''|*[!0-9]*) f "resume fixture has no worker pid" ;; *) kill -TERM "$_rp" 2>/dev/null ;; esac
i=0; while [ "$i" -lt 50 ] && [ "$(kv compile)" = running ]; do sleep 0.2; i=$((i + 1)); done
[ "$(kv compile)" = interrupted ] || f "resume fixture: worker not interrupted: $(st)"
[ "$(kv resumable)" = 1 ] || f "an interrupted run is not offered to continue: $(st)"
_rd="$(kv done)"
ASB_BFIX_BOOT_ID=boot-r sh "$A" boot
[ -f "$T/d/battery_fix.pending" ] || f "resume fixture: the reset applied mid-recompile"
printf '' > "$T/fc.log"
out="$(ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='r.a r.bad r.c r.d r.e' sh "$A" run resume)"
printf '%s\n' "$out" | grep -q 'compile=resumed' || f "run resume did not resume: $out"
[ "$(kv compile)" = done ] || f "the resumed run did not finish: $(st)"
[ "$(kv total)" = 5 ] && [ "$(kv done)" = 5 ] && [ "$(kv ok)" = 4 ] && [ "$(kv fail)" = 1 ] || f "resumed counts are wrong: $(st)"
[ "$(kv base)" = "$_rd" ] || f "the resumed run lost its starting point for the time estimate: $(st)"
[ "$(grep -c . "$T/fc.log")" = $((5 - _rd)) ] || f "the resumed run compiled already attempted apps again: $(cat "$T/fc.log")"
grep -qx 'r.a' "$T/fc.log" && f "resume compiled the first app again"
[ -f "$T/d/battery_fix.done" ] && f "the resumed run left its list of attempted apps"
[ "$(kv resumable)" = 0 ] || f "a finished run is still offered to continue"
echo keep > "$T/sys/batterystats.bin"
ASB_BFIX_BOOT_ID=boot-r2 sh "$A" boot
[ -e "$T/sys/batterystats.bin" ] && f "the reset did not apply after the resumed recompile ended"
printf '' > "$T/fc.log"
out="$(ASB_BFIX_SYNC=1 ASB_BFIX_FAKE_PKGS='r.a r.c' sh "$A" run resume)"
printf '%s\n' "$out" | grep -q 'compile=started' || f "resume without an unfinished run did not start over: $out"
[ "$(grep -c . "$T/fc.log")" = 2 ] || f "a fresh run skipped apps"
unset ASB_BFIX_COMPILE_CMD FC_LOG

! grep -q '^[[:space:]]*#' <(tail -n +2 "$A") || f "comment lines in module shell code"

# V66 test36: field 02.12 (two OnePlus phones) - every compile call came back "Failed transaction"
# from a WebUI-started worker. The worker leaves the root manager's app cgroup before the loop
# (the cached-app freezer stops that group at 100 % on the charger) and every package-service
# call gets stdin /dev/null and a file for its answer instead of inherited pipes.
CGF="$T/cg"; printf '0::/uid_10123/pid_4242\n' > "$CGF"; : > "$T/roots"
cgout="$(ASB_CG_FILE="$CGF" ASB_CG_ROOTS="$T/roots" sh -c '. "$1"; asb_cgroup_detach 4242' _ "$ROOT/runtime/asb_cgroup.sh")"
[ -n "$cgout" ] || f "asb_cgroup_detach printed nothing"
sed -n '/^_bf_worker() {/,/^}/p' "$A" | grep -q 'asb_cgroup_detach \$\$' || f "the worker does not leave the app cgroup"
sed -n '/^_bf_worker() {/,/^}/p' "$A" | grep -n 'asb_cgroup_detach' | head -1 | grep -q . && \
  [ "$(sed -n '/^_bf_worker() {/,/^}/p' "$A" | grep -n 'asb_cgroup_detach' | head -1 | cut -d: -f1)" -lt "$(sed -n '/^_bf_worker() {/,/^}/p' "$A" | grep -n '_bf_compile_one' | head -1 | cut -d: -f1)" ] || f "the cgroup is left after the compile loop starts"
grep -q '"\$@" </dev/null >"\$_bs_f" 2>&1' "$A" || f "package-service calls still inherit the caller's stdio"
! grep -E '\$\((cmd|pm) (package )?(compile|bg-dexopt-job)' "$A" | grep -q . || f "a compile call bypasses _bf_svc"
grep -q "printf 'cgroup=%s" "$A" || f "the progress file does not record the cgroup result"
mkdir -p "$T/svc"; out="$(ASB_BFIX_TMP="$T/svc" sh -c 'STATE_DIR="$2"; eval "$(sed -n "/^_bf_svc() {/,/^}/p" "$1")"; _bf_svc sh -c "[ -t 0 ] && echo tty; read x && echo got:\$x || echo stdin-null; echo err >&2"' _ "$A" "$T/d")"
[ "$out" = "$(printf 'stdin-null\nerr')" ] || f "_bf_svc answer: $out"
[ -z "$(ls -A "$T/svc")" ] || f "_bf_svc left its answer file behind"
[ "$fail" = 0 ] && echo "PASS battery fix runtime"
exit "$fail"
)

t_bore_auto_dev65() (
# dev65: conservative Auto has one owner, no worker and a fail-closed evidence gate.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_kernel_controls.sh"
fail() { echo "FAIL BORE Auto dev65: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/mod/config" "$T/state" "$T/proc/sys/kernel" "$T/bin" "$T/data"
NODE="$T/proc/sys/kernel/sched_bore"
STATUS="$T/native-status"
CAP="$T/capacity"
SAFE="$T/safe-mode"
RECOVERY="$T/data/recovery_disabled"
cat > "$T/mod/config/governor.conf" <<'EOF'
kernel_bore=auto
auto_battery_low_pct=20
sustained_temp_enter=55
thermal_skin_c=47
EOF
cat > "$T/bin/settings" <<'SH'
#!/bin/sh
[ "${1:-} ${2:-} ${3:-}" = 'get global low_power' ] || exit 1
printf '%s\n' "${LOW_POWER:-0}"
SH
REAL_CAT="$(command -v cat)"
cat > "$T/bin/cat" <<'SH'
#!/bin/sh
if [ "${1:-}" = "$BORE_NODE" ] && [ -f "$CLAMP_FLAG" ]; then printf '0\n'; else exec "$REAL_CAT" "$@"; fi
SH
chmod 0755 "$T/bin/settings" "$T/bin/cat"
write_status() {
  _now="$(date +%s)"; _epoch=$((_now - EPOCH_OFFSET))
  printf '{"state":"%s","thermal":%s,"temp":%s,"temp_valid":%s,"temp_age_s":%s,"temp_read_epoch":%s,"skin_temp":%s,"surface_hotspot":%s,"board_temp":%s,"secondary_read_epoch":%s,"surface_independent":%s}\n' \
    "$STATE" "$THERMAL" "$TEMP" "$TEMP_VALID" "$AGE" "$_epoch" "$SKIN" "$SURFACE" "$BOARD" "$((_epoch - SECONDARY_OFFSET))" "$INDEPENDENT" > "$STATUS"
}
reset_fixture() {
  rm -f "$SAFE" "$RECOVERY" "$T/clamp" "$T/state/kernel_bore.prev" "$T/state/kernel_bore.prev.kid"
  PROFILE=performance; LOW_POWER=0; STATE=MODERATE; THERMAL=0; TEMP=40; TEMP_VALID=1
  AGE=0; EPOCH_OFFSET=0; SECONDARY_OFFSET=0; INDEPENDENT=1; SKIN=35; SURFACE=36; BOARD=37; TEST_PATH="$T/bin:/usr/bin:/bin"
  printf '90\n' > "$CAP"; chmod 0644 "$NODE" 2>/dev/null || :; printf '0\n' > "$NODE"; write_status
}
run() {
  PATH="$TEST_PATH" LOW_POWER="$LOW_POWER" REAL_CAT="$REAL_CAT" BORE_NODE="$NODE" CLAMP_FLAG="$T/clamp" \
  MODDIR="$T/mod" ASB_CONF="$T/mod/config/governor.conf" ASB_KERNEL_STATE_DIR="$T/state" \
  ASB_BORE_NODE="$NODE" ASB_KC_KERNEL_ID=k-auto ASB_SAFE_MODE_FILE="$SAFE" \
  ASB_RECOVERY_DISABLED_FILE="$RECOVERY" ASB_KC_BATTERY_CAPACITY="$CAP" \
  ASB_KC_NATIVE_STATUS="$STATUS" ASB_KC_BORE_STATUS_MAX_AGE_S=120 \
    sh "$S" apply kernel_bore '' "$PROFILE"
}
set_case() {
  case "$1" in
    battery|balanced|smart) PROFILE="$1" ;;
    battery_saver) LOW_POWER=1 ;;
    low_power_unknown) LOW_POWER=null ;;
    settings_missing) TEST_PATH=/usr/bin:/bin ;;
    low_charge) printf '20\n' > "$CAP" ;;
    missing_capacity) rm -f "$CAP" ;;
    invalid_capacity) printf 'unknown\n' > "$CAP" ;;
    safe_mode) : > "$SAFE" ;;
    watchdog) : > "$RECOVERY" ;;
    missing_status) rm -f "$STATUS" ;;
    stale_age) AGE=121; write_status ;;
    stale_epoch) EPOCH_OFFSET=121; write_status ;;
    future_epoch) EPOCH_OFFSET=-5; write_status ;;
    malformed_status) printf '{broken\n' > "$STATUS" ;;
    invalid_temp_valid) TEMP_VALID=0; write_status ;;
    hot_cpu) TEMP=55; write_status ;;
    hot_skin) SKIN=47; write_status ;;
    hot_surface) SURFACE=50; write_status ;;
    stale_skin) SECONDARY_OFFSET=180; write_status ;;
    derived_surface) INDEPENDENT=0; write_status ;;
    missing_board) BOARD=0; write_status ;;
    missing_skin) SKIN=0; write_status ;;
    missing_surface) SURFACE=0; write_status ;;
    hot_board) BOARD=50; write_status ;;
    thermal_cap) THERMAL=1; write_status ;;
    idle) STATE=DEEP_IDLE; write_status ;;
    light_idle) STATE=LIGHT_IDLE; write_status ;;
    gaming) STATE=GAMING; write_status ;;
    sustained) STATE=SUSTAINED; write_status ;;
    unknown_state) STATE=UNKNOWN; write_status ;;
    malformed_temp) TEMP=hot; write_status ;;
    *) fail "unknown fixture $1" ;;
  esac
}
want_applied() { [ "$out" = 'kernel_bore|applied|auto|1|0' ] && [ "$("$REAL_CAT" "$NODE")" = 1 ] && [ "$(head -n 1 "$T/state/kernel_bore.prev")" = 0 ] || fail "$1 apply: $out"; }
want_restored() { [ "$out" = 'kernel_bore|restored|auto|0|none' ] && [ "$("$REAL_CAT" "$NODE")" = 0 ] && [ ! -e "$T/state/kernel_bore.prev" ] || fail "$1 restore: $out"; }
want_unowned() { [ "$out" = 'kernel_bore|stock_unowned|auto|unknown|none' ] && [ "$("$REAL_CAT" "$NODE")" = 0 ] && [ ! -e "$T/state/kernel_bore.prev" ] || fail "$1 unowned: $out"; }
reset_fixture; out="$(run)"; want_applied initial
PROFILE=performance; STATE=HEAVY; write_status; out="$(run)"; want_applied heavy
for c in battery balanced smart battery_saver low_power_unknown settings_missing low_charge missing_capacity invalid_capacity \
         safe_mode watchdog missing_status stale_age stale_epoch future_epoch malformed_status invalid_temp_valid \
         stale_skin derived_surface missing_board missing_skin missing_surface hot_cpu hot_skin hot_surface hot_board thermal_cap idle light_idle gaming sustained unknown_state malformed_temp; do
  reset_fixture; out="$(run)"; want_applied "$c setup"
  set_case "$c"; out="$(run)"; want_restored "$c"
  reset_fixture; set_case "$c"; out="$(run)"; want_unowned "$c"
done
# A stock one is captured and restored just as exactly as the zero used above.
reset_fixture; printf '1\n' > "$NODE"; out="$(run)"
[ "$out" = 'kernel_bore|applied|auto|1|1' ] || fail "one baseline capture: $out"
PROFILE=battery; out="$(run)"
[ "$out" = 'kernel_bore|restored|auto|1|none' ] && [ "$("$REAL_CAT" "$NODE")" = 1 ] && [ ! -e "$T/state/kernel_bore.prev" ] || fail "one baseline restore: $out"
# Auto never turns missing, read-only or non-binary ABI into a successful write.
reset_fixture; rm -f "$NODE"; set +e; out="$(run 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_bore|not_exposed|auto|unknown|none' ] || fail "missing ABI: rc=$rc out=$out"
reset_fixture; chmod 0444 "$NODE"; set +e; out="$(run 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_bore|not_writable|auto|unknown|none' ] || fail "read-only ABI: rc=$rc out=$out"
reset_fixture; printf '2\n' > "$NODE"; set +e; out="$(run 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_bore|baseline_failed|auto|unknown|none' ] && [ "$("$REAL_CAT" "$NODE")" = 2 ] || fail "malformed ABI: rc=$rc out=$out"
# A clamped readback retains the baseline; a later successful restore consumes it.
reset_fixture; : > "$T/clamp"; set +e; out="$(run 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_bore|readback_mismatch|auto|0|0' ] && [ -f "$T/state/kernel_bore.prev" ] || fail "Auto readback mismatch: rc=$rc out=$out"
rm -f "$T/clamp"; PROFILE=battery; out="$(run)"; want_restored mismatch_recovery
! sed -n '/^asb_kc_bore_auto_hold() {/,/^}/p' "$S" | grep -E '^[[:space:]]*#' >/dev/null || fail 'new helper comment contract changed unexpectedly'
echo 'PASS BORE Auto dev65: Performance-only fresh MODERATE/HEAVY gate, all profile/thermal/battery/state/Safe-mode/watchdog holds, fail-closed ABI, exact baseline and readback cleanup'
)


t_zygisk_provider_dev63() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
H="$ROOT/runtime/asb_zygisk_info.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL Zygisk provider dev63: $*" >&2; exit 1; }
sh -n "$H" || fail 'syntax'
DATA="$T/data"; MODDIR="$T/mod"; PROC="$T/proc"; ASB_ZP_REGISTRY="$ROOT/runtime/asb_zygisk_providers.sh"
export DATA MODDIR PROC ASB_ZP_REGISTRY
_emit() { printf 'D\t%s\t%s\t%s\n' "$1" "$2" "$3"; }
_read() { [ -r "$1" ] && cat "$1" 2>/dev/null; }
. "$H"
mkdir -p "$DATA/modules" "$MODDIR" "$PROC"
probe() { _asb_zygisk_provider_info; }
val() { printf '%s\n' "$1" | awk -F '\t' -v k="$2" '$3==k {print $4; exit}'; }
mod() { mkdir -p "$DATA/modules/$2"; printf 'id=%s\nname=%s\nversion=%s\n' "$3" "$1" "$4" > "$DATA/modules/$2/module.prop"; }
for spec in 'NyaZygisk:nyazygisk:zygisksu:v2.5' 'NeoZygisk:neozygisk:zygisksu:v2.3' 'BreZygisk:bre:rezygisk:v1.0.0' 'ReZygisk:re:rezygisk:v1.0.0' 'Zygisk Next:next:zygisksu:1.5.3'; do
 rm -rf "$DATA/modules"; mkdir -p "$DATA/modules"
 IFS=: read -r name dir id ver <<EOF
$spec
EOF
 mod "$name" "$dir" "$id" "$ver"
 out="$(probe)"
 [ "$(val "$out" provider)" = "$name" ] || fail "$name identity: $out"
 [ "$(val "$out" version)" = "$ver" ] || fail "$name version"
 [ "$(val "$out" install_state)" = enabled ] || fail "$name state"
 [ "$(val "$out" runtime_state)" = 'not runtime-discoverable from module metadata alone' ] || fail "$name runtime overclaim"
done
# Disabled and remove markers remain installation evidence, never active-injection evidence.
: > "$DATA/modules/next/disable"; out="$(probe)"
[ "$(val "$out" install_state)" = disabled ] && [ "$(val "$out" provider)" = 'Zygisk Next' ] || fail "disabled: $out"
rm "$DATA/modules/next/disable"; : > "$DATA/modules/next/remove"; out="$(probe)"
[ "$(val "$out" install_state)" = pending_removal ] || fail "pending removal: $out"
# No metadata means unknown, not an unsupported/absent-runtime verdict.
rm -rf "$DATA/modules"; mkdir -p "$DATA/modules"; out="$(probe)"
[ "$(val "$out" provider)" = unknown ] && [ "$(val "$out" install_state)" = not_detected ] || fail "missing: $out"
# Shared IDs and duplicate enabled installations must not be resolved arbitrarily.
mod NyaZygisk zygisksu zygisksu v2.5; mod NeoZygisk other zygisksu v2.3; out="$(probe)"
[ "$(val "$out" provider)" = conflict ] && [ "$(val "$out" install_state)" = multiple_enabled ] || fail "ambiguous: $out"
[ "$(val "$out" enabled_count)" = 2 ] || fail 'enabled count'
# One enabled provider plus an old disabled one is unambiguous, with both installations shown.
: > "$DATA/modules/other/disable"; out="$(probe)"
[ "$(val "$out" provider)" = NyaZygisk ] && [ "$(val "$out" enabled_count)" = 1 ] || fail "enabled plus disabled: $out"
printf '%s\n' "$out" | grep 'NeoZygisk (disabled)' >/dev/null || fail 'disabled installation hidden'
# An unrelated/malformed module name is neither executed nor mistaken for a provider.
mod 'Other `x`;$(id)' other unknown test; out="$(probe)"
[ "$(val "$out" provider)" = NyaZygisk ] || fail 'unrelated metadata changed provider'
! grep -Fq 'innerHTML' "$H" || fail 'markup rendering in shell collector'
! grep -Eq 'cat .*(serial|imei)|getprop .*(serial|imei)|/data/(user|system)/.*(account|network)' "$H" || fail 'sensitive probe added'
echo 'PASS Zygisk provider dev63: Nya/Neo/Bre/Re/Zygisk Next by name, shared IDs, enabled/disabled/remove, missing and conflicts; no runtime overclaim'
)


# Restored unchanged buildfix20 regression coverage after the buildfix21 edits.

t_ltpo_video_runtime() (
# Runtime: ltpo_video lowers the peak refresh only during quiet video playback and gives
# it back at once - on the first touch, when playback stops, when switched off, and after
# a crash. Stubs replay the field formats (SurfaceFlinger requestedFrameRate, display
# modes) and a touchscreen that "touches" when a flag file appears.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
fail=0; f() { echo "FAIL ltpo video: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime" "$T/d" "$T/snd/card0/pcm0p/sub0" "$T/bl/panel0"
cp "$ROOT/runtime/asb_ltpo_video.sh" "$ROOT/runtime/asb_ltpo_lock.sh" "$T/mod/runtime/"
echo 900 > "$T/bl/panel0/brightness"
echo "state: RUNNING" > "$T/snd/card0/pcm0p/sub0/status"
printf 'screen=1\nstate=MODERATE\n' > "$T/rstate"
echo "165.0" > "$T/peak"
cat > "$T/sf" <<'X'
 │  └─ com.google.android.youtube/Shell$HomeActivity#3372 requestedFrameRate: {0.00 Hz FrameRateCompatibility::Default FrameRateCategory::NoPreference} pid=5401 uid=10658 z=0
 │     └─ 435dddb SurfaceView[com.google.andro[...]](BLAST)#3377 requestedFrameRate: {30.00 Hz FrameRateCompatibility::ExactOrMultiple FrameRateCategory::Default} pid=5401 uid=10658 z=0
 │  └─ StatusBar#105 requestedFrameRate: {0.00 Hz FrameRateCompatibility::Default FrameRateCategory::Normal} pid=10675 uid=10283 z=0
X
cat > "$T/disp" <<'X'
      DisplayMode{id=0, width=1272, height=2772, peakRefreshRate=120.00001, vsyncRate=120.00001, group=0}
      DisplayMode{id=1, width=1272, height=2772, peakRefreshRate=60.000004, vsyncRate=60.000004, group=0}
      DisplayMode{id=2, width=1272, height=2772, peakRefreshRate=90.0, vsyncRate=90.0, group=0}
      DisplayMode{id=5, width=1272, height=2772, peakRefreshRate=165.0, vsyncRate=165.0, group=0}
X
cat > "$T/bin/settings" <<'S'
#!/bin/sh
case "$1" in
  get) [ -f "$PEAK" ] && cat "$PEAK" || echo null ;;
  put) echo "$4" > "$PEAK" ;;
  delete) rm -f "$PEAK" ;;
esac
S
cat > "$T/bin/getevent" <<'S'
#!/bin/sh
if [ "$1" = -pl ]; then
  echo "add device 1: /dev/input/event9"; echo "    ABS (0003): ABS_MT_POSITION_X : value 0"; exit 0
fi
while [ ! -f "$TOUCH" ]; do sleep 0.1; done
rm -f "$TOUCH"
exit 0
S
cat > "$T/bin/getprop" <<'S'
#!/bin/sh
echo 1
S
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" PEAK="$T/peak" TOUCH="$T/touch" MODDIR="$T/mod" \
  ASB_LTPO_STATE_DIR="$T/d" ASB_LTPO_RSTATE="$T/rstate" ASB_LTPO_ASOUND="$T/snd" \
  ASB_LTPO_BACKLIGHT="$T/bl" ASB_LTPO_SF_DUMP="$T/sf" ASB_LTPO_DISPLAY_DUMP="$T/disp" ASB_LTPO_QUIET_S=1 \
  ASB_LTPO_REARM_QUIET_S=3
V="$T/mod/runtime/asb_ltpo_video.sh"
cleanup() { echo ltpo_video=0 > "$T/mod/config/governor.conf"; sh "$V" stop >/dev/null 2>&1; touch "$T/touch"; sleep 0.3; rm -rf "$T"; }
trap cleanup EXIT
wait_for() {   # $1 = expected peak, $2 = tenths of a second
  _i=0
  while [ "$_i" -lt "$2" ]; do
    [ "$(cat "$T/peak" 2>/dev/null)" = "$1" ] && return 0
    sleep 0.1; _i=$((_i + 1))
  done
  return 1
}

# Decision on the field formats.
[ "$(sh "$V" decide)" = 60 ] || f "30 fps ExactOrMultiple should pick 60 Hz, got $(sh "$V" decide)"
sed 's/30.00 Hz/24.00 Hz/' "$T/sf" > "$T/sf24"
[ "$(ASB_LTPO_SF_DUMP="$T/sf24" sh "$V" decide)" = none ] || f "24 fps must be left alone"
sed 's/FrameRateCategory::Normal/FrameRateCategory::High/' "$T/sf" > "$T/sfhi"
[ "$(ASB_LTPO_SF_DUMP="$T/sfhi" sh "$V" decide)" = veto_high ] || f "a High category must veto"

echo ltpo_video=1 > "$T/mod/config/governor.conf"
sh "$V" reconcile
wait_for 60.0 200 || f "did not lower during quiet playback (peak $(cat "$T/peak"))"
grep -q '^orig=165.0$' "$T/d/ltpo_video.lowered" 2>/dev/null || f "original not recorded before lowering"

# First touch: back at once, from the guard itself.
touch "$T/touch"
wait_for 165.0 10 || f "first touch did not restore within 1 s (peak $(cat "$T/peak"))"
# The guard writes the stamp right after the settings write the loop above saw; under a
# loaded parallel run that is a few milliseconds later - poll briefly instead of racing it.
_ta=0; while [ ! -s "$T/d/ltpo_video.touch_at" ] && [ "$_ta" -lt 20 ]; do sleep 0.05; _ta=$((_ta + 1)); done
[ -s "$T/d/ltpo_video.touch_at" ] || f "touch restore not time-stamped"
# fix136: right after a touch the next lower waits for the longer quiet (3 s here, 1 s
# otherwise), so reading comments under a video does not switch the panel every pause.
sleep 1.6
[ "$(cat "$T/peak")" = 165.0 ] || f "lowered again on the short quiet right after a touch"
# Quiet again: lowered again.
wait_for 60.0 200 || f "did not lower again after the touch went quiet"

# Playback stops: restored.
echo "state: SETUP" > "$T/snd/card0/pcm0p/sub0/status"
wait_for 165.0 150 || f "end of playback did not restore"
echo "state: RUNNING" > "$T/snd/card0/pcm0p/sub0/status"
wait_for 60.0 200 || f "did not lower when playback resumed"

# Someone else changes the peak while lowered: left as they set it.
echo "120.0" > "$T/peak"
sleep 2.5
[ "$(cat "$T/peak")" = 120.0 ] || f "a value set by someone else was overwritten"

# Switched off: stopped and restored.
_lp0="$(cat "$T/d/ltpo_video.pid" 2>/dev/null | tr -dc '0-9')"   # the watcher, before its pid file goes
echo ltpo_video=0 > "$T/mod/config/governor.conf"
sh "$V" reconcile
[ -f "$T/d/ltpo_video.lowered" ] && f "record kept after off"

# Crash/reboot mid-video: the record is repaired by reconcile without a watcher.
# "Without a watcher" is the premise (fix180): under a loaded regression host the stopped
# watcher could still be exiting - and restoring its own peak - when the record below was
# written, which failed this check once in a full run. Wait for it to be gone first.
# The pid file can be gone while the process is still restoring (fix184: the wait read the
# file and returned at once, and the check flaked again) - so wait on the pid taken before
# the switch-off as well.
_lw=0
while [ "$_lw" -lt 100 ] && _lp="$(cat "$T/d/ltpo_video.pid" 2>/dev/null | tr -dc '0-9')" && [ -n "$_lp" ] && kill -0 "$_lp" 2>/dev/null; do
  sleep 0.1; _lw=$((_lw + 1))
done
while [ "$_lw" -lt 100 ] && [ -n "$_lp0" ] && kill -0 "$_lp0" 2>/dev/null; do
  sleep 0.1; _lw=$((_lw + 1))
done
printf 'orig=144.0\nset=60.0\ncontent=30\nsince=1\n' > "$T/d/ltpo_video.lowered"
echo "60.0" > "$T/peak"
sh "$V" reconcile
[ "$(cat "$T/peak")" = 144.0 ] || f "reconcile did not repair a lowered peak left by a crash"

# Cost: while not lowered, the SurfaceFlinger dump only happens after the touchscreen was
# quiet (scrolling a feed must not dump SF every 10 s on its compositing thread), and the
# peak setting is cached rather than read through `settings` on every touch.
_ql="$(grep -n '^    _quiet "$_dev" "$_qs"$' "$ROOT/runtime/asb_ltpo_video.sh" | head -1 | cut -d: -f1)"
_dl="$(grep -n '_sf_rates="$(_video_rates)"' "$ROOT/runtime/asb_ltpo_video.sh" | head -1 | cut -d: -f1)"
[ -n "$_ql" ] && [ -n "$_dl" ] && [ "$_ql" -lt "$_dl" ] || f "SurfaceFlinger is dumped before the touch-quiet check"
grep -q 'if \[ \$(( _tnow - _cur_ts )) -ge 30 \]; then _cur="\$(_get)"' "$ROOT/runtime/asb_ltpo_video.sh" || f "peak setting not cached"
grep -q 'LOWERED_RECHECK_S="${ASB_LTPO_RECHECK_S:-30}"' "$ROOT/runtime/asb_ltpo_video.sh" || f "lowered re-check interval not 30 s"
# fix136: never lower on a pick older than the quiet wait, nor with the audio already gone.
grep -q '{ \[ -n "$_sf_pick" \] && \[ "$_sf_ts" -lt "$_qt0" \]; }' "$ROOT/runtime/asb_ltpo_video.sh" || f "a stale SurfaceFlinger pick can still lower"
grep -q '^    _audio_live || continue$' "$ROOT/runtime/asb_ltpo_video.sh" || f "lowers without re-checking the audio"

# dev20: the loop caches the peak for 30 s, and another writer (touch boost, the user) can
# set 60 Hz inside that window. A capture logged "lowered peak 60.0 -> 60 Hz" five times:
# counted as lowers, a touch guard armed, nothing changed. The lower re-reads the peak under
# the lock and does nothing when it is already at or below the target.
_lw=0
while [ "$_lw" -lt 100 ] && [ -f "$T/d/ltpo_video.pid" ] && kill -0 "$(cat "$T/d/ltpo_video.pid" 2>/dev/null | tr -dc '0-9')" 2>/dev/null; do
  sleep 0.1; _lw=$((_lw + 1))
done
rm -f "$T/d/ltpo_video.lowered" "$T/d/ltpo_video.touch_at"
_lowers0="$(cut -d'|' -f1 "$T/d/ltpo_video.stats" 2>/dev/null)"
echo "165.0" > "$T/peak"
echo ltpo_video=1 > "$T/mod/config/governor.conf"
sh "$V" reconcile
sleep 0.4
echo "60.0" > "$T/peak"
sleep 3
[ "$(cat "$T/peak")" = 60.0 ] || f "the peak someone set to 60 Hz was rewritten: $(cat "$T/peak")"
[ -f "$T/d/ltpo_video.lowered" ] && f "a lower was recorded although the peak was already 60 Hz"
[ "$(cut -d'|' -f1 "$T/d/ltpo_video.stats" 2>/dev/null)" = "$_lowers0" ] || f "a no-op lower was counted"
grep -q 'lowered peak 60.0 -> 60 Hz' "$T/d/ltpo_video.log" 2>/dev/null && f "a no-op lower was logged"

grep -q 'asb_ltpo_video.sh" stop' "$ROOT/uninstall.sh" || f "uninstall does not stop the watcher"
grep -q 'asb_ltpo_video.sh" reconcile' "$ROOT/service.sh" || f "boot does not reconcile the watcher"

[ "$fail" = 0 ] && echo "PASS ltpo video runtime"
exit "$fail"
)

t_mmfeed_contract() (
# Multimedia-telemetry-off contract: the patch is device-local and fail-closed, the
# toggle defaults off, and every lifecycle owner (install, boot, late boot, uninstall,
# WebUI) reaches the one runtime script that owns the bind. Same shape as the
# force-LTPO contract, for the XML sibling.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_mmfeed_apply.sh"
WEB="$ROOT/webroot/index.html"
INSTALL="$ROOT/common/install.sh"
fail() { echo "FAIL mmfeed contract: $*" >&2; exit 1; }

[ -f "$SRC" ] || fail 'runtime/asb_mmfeed_apply.sh missing'
sh -n "$SRC"

# --- WebUI wiring: card, default-off, system group, own icon, honest reboot label ---
grep -q "key:'mmfeed_off', type:'bool', def:'0'" "$WEB" || fail 'mmfeed_off card missing or default not off'
grep -q "mmfeed_off:'ui'" "$WEB" || fail 'mmfeed_off not in the System category group'
grep -q "mmfeed_off:'system'" "$WEB" || fail 'mmfeed_off missing category colour mapping'
grep -q "mmfeed_off:'mmfeed'" "$WEB" || fail 'mmfeed_off missing its icon mapping'
grep -q "mmfeed: '<path" "$WEB" || fail 'mmfeed icon glyph missing from TECH_ICON_PATHS'
grep -q "mmfeed_off:APPLY_REBOOT" "$WEB" || fail 'mmfeed_off must honestly label as reboot-to-apply'
grep -q "'mmfeed_off'," "$WEB" || fail 'mmfeed_off missing from SNAP_KEYS (export/restore)'
grep -q "runtime/asb_mmfeed_apply.sh apply" "$WEB" || fail 'cfgSet never calls the apply script'

# --- i18n: every shipped locale carries name + desc + the OEM-closed badge string ---
for f in "$ROOT"/webroot/i18n/*.json; do
  python3 -c "
import json,sys
d=json.load(open('$f'))
c=d.get('cfg',{}).get('mmfeed_off')
ok = c and c.get('name') and c.get('desc') and d.get('st_mmfeed_oem')
sys.exit(0 if ok else 1)
" || fail "mmfeed i18n missing in $(basename "$f")"
done

# --- install-time staging ---
grep -q 'asb_prepare_mmfeed_patch()' "$INSTALL" || fail 'install staging function missing'
grep -q '^asb_prepare_mmfeed_patch$' "$INSTALL" || fail 'staging function never called'
grep -q 'mmfeed_patched' "$INSTALL" || fail 'payload staging path missing'
grep -q 'mmfeed_bind_manifest.txt' "$INSTALL" || fail 'manifest write missing'
grep -q 'ASB_L_MMFEED_READY' "$ROOT/common/englishtext.sh" || fail 'English install string missing'
grep -q 'ASB_L_MMFEED_READY' "$ROOT/common/russiantext.sh" || fail 'Russian install string missing'
# The payload must NOT live under a magic-mountable module path: that would be always-on.
if grep -q 'MODPATH/my_product' "$INSTALL"; then
  fail 'payload staged under a magic-mount path - that bypasses the toggle'
fi

# --- lifecycle owners ---
grep -q 'asb_mmfeed_apply.sh" apply' "$ROOT/post-fs-data.sh" || fail 'post-fs-data never applies'
grep -q 'asb_mmfeed_apply.sh" apply' "$ROOT/service.sh" || fail 'service.sh never rebinds late'
grep -q 'asb_mmfeed_apply.sh" remove' "$ROOT/uninstall.sh" || fail 'uninstall never drops the bind'
grep -q 'mmfeed_bind_manifest.txt' "$ROOT/post-fs-data.sh" || fail 'bootloop fuse does not clear the mmfeed manifest'

# --- runtime guard pins: fail-closed allowlist, payload prefix, XML sanity ---
grep -q '/my_product/etc/Multimedia_Feedback_List.xml|' "$SRC" || fail 'target allowlist missing'
grep -q '"\$STATE_DIR/mmfeed_patched/"\*)' "$SRC" || fail 'payload prefix check missing'
grep -q '<isOpen>false</isOpen>' "$SRC" || fail 'isOpen sanity check missing'
grep -q '_cfg mmfeed_off)' "$SRC" || fail 'toggle gate missing'
grep -q 'nsenter -t 1 -m -- mount --bind' "$SRC" || fail 'global-namespace bind missing'
grep -q 'ASB_MMFEED_PROC_MOUNTS:-/proc/mounts' "$SRC" || fail 'mounts table not injectable for fixtures'

# --- runtime fixture: mocked mount/umount/nsenter, no real radio or mount ---
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/mod/config" "$TMP/bin" "$TMP/state" "$TMP/live/my_product/etc"
printf 'name=AutoSystemBoost\n' > "$TMP/mod/module.prop"

# A stock feedback list with the collector OPEN, like the field device shipped.
cat > "$TMP/live/my_product/etc/Multimedia_Feedback_List.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8" ?>
<filter-conf>
  <version>20240507</version>
  <isOpen>true</isOpen>
  <totalAudioLogs>20</totalAudioLogs>
  <filter-name>Multimedia_Feedback_List</filter-name>
</filter-conf>
EOF

cat > "$TMP/bin/mount" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$ASB_MMFEED_LOG"
EOF
cat > "$TMP/bin/umount" <<'EOF'
#!/bin/sh
printf 'umount %s\n' "$*" >> "$ASB_MMFEED_LOG"
EOF
chmod 0755 "$TMP/bin/mount" "$TMP/bin/umount"
export PATH="$TMP/bin:$PATH"
export ASB_MMFEED_LOG="$TMP/mount.log"
export ASB_MMFEED_STATE_DIR="$TMP/state"
export ASB_MMFEED_PROC_MOUNTS="$TMP/mounts"
export ASB_MMFEED_LIVE_ROOT="$TMP/live"
: > "$TMP/mounts"

LIVE="$TMP/live/my_product/etc/Multimedia_Feedback_List.xml"
# The manifest/payload live under the injected state dir, so build the payload there.
mkdir -p "$TMP/state/mmfeed_patched$TMP/live/my_product/etc"
PAYLOAD="$TMP/state/mmfeed_patched${LIVE}"
sed 's|<isOpen>true</isOpen>|<isOpen>false</isOpen>|' "$LIVE" > "$PAYLOAD"
printf '%s|%s\n' "$LIVE" "$PAYLOAD" > "$TMP/state/mmfeed_bind_manifest.txt"

run() { MODDIR="$TMP/mod" sh "$SRC" "$@"; }

# Toggle off: nothing mounts, even with a valid manifest.
printf 'mmfeed_off=0\n' > "$TMP/mod/config/governor.conf"
run apply
[ ! -s "$ASB_MMFEED_LOG" ] || fail 'mounted while the toggle was off'

# Toggle on + valid manifest: bind happens and ownership is recorded.
printf 'mmfeed_off=1\n' > "$TMP/mod/config/governor.conf"
run apply
grep -q -- "--bind $PAYLOAD $LIVE" "$ASB_MMFEED_LOG" || fail 'valid manifest was not bound'
[ -f "$TMP/state/mmfeed_bind.active" ] || fail 'active marker not written'

# Toggle off with an active bind: it is removed (simulate the kernel view of the bind).
printf "%s %s ext4 rw 0 0\n" "$PAYLOAD" "$LIVE" > "$TMP/mounts"
printf 'mmfeed_off=0\n' > "$TMP/mod/config/governor.conf"
run apply
grep -q "umount $LIVE" "$ASB_MMFEED_LOG" || fail 'toggle-off did not unbind'
[ ! -f "$TMP/state/mmfeed_bind.active" ] || fail 'active marker not cleared'

# Fail-closed: a malformed manifest line must never mount.
printf '%s|%s|extra\n' "$LIVE" "$PAYLOAD" > "$TMP/state/mmfeed_bind_manifest.txt"
: > "$ASB_MMFEED_LOG"
printf 'mmfeed_off=1\n' > "$TMP/mod/config/governor.conf"
run apply
[ ! -s "$ASB_MMFEED_LOG" ] || fail 'malformed manifest was mounted'

# Fail-closed: a payload outside the state dir must never mount.
printf '%s|%s\n' "$LIVE" "/etc/passwd" > "$TMP/state/mmfeed_bind_manifest.txt"
: > "$ASB_MMFEED_LOG"
run apply
[ ! -s "$ASB_MMFEED_LOG" ] || fail 'out-of-bounds payload was mounted'

# Fail-closed: a target outside the allowlist must never mount.
printf '%s|%s\n' "/system/etc/hosts" "$PAYLOAD" > "$TMP/state/mmfeed_bind_manifest.txt"
: > "$ASB_MMFEED_LOG"
run apply
[ ! -s "$ASB_MMFEED_LOG" ] || fail 'out-of-allowlist target was mounted'

# Fail-closed: a payload that still says isOpen=true must never mount (it would be a
# no-op mount at best, and it means the patch step silently failed).
printf '%s|%s\n' "$LIVE" "$PAYLOAD" > "$TMP/state/mmfeed_bind_manifest.txt"
cp "$LIVE" "$PAYLOAD"
: > "$ASB_MMFEED_LOG"
run apply
[ ! -s "$ASB_MMFEED_LOG" ] || fail 'unpatched (isOpen=true) payload was mounted'

# remove: unbinds regardless of the toggle state.
sed 's|<isOpen>true</isOpen>|<isOpen>false</isOpen>|' "$LIVE" > "$PAYLOAD"
printf "%s %s ext4 rw 0 0\n" "$PAYLOAD" "$LIVE" > "$TMP/mounts"
: > "$TMP/state/mmfeed_bind.active"
: > "$ASB_MMFEED_LOG"
run remove
grep -q "umount $LIVE" "$ASB_MMFEED_LOG" || fail 'remove did not unbind'
[ ! -f "$TMP/state/mmfeed_bind.active" ] || fail 'remove kept the active marker'

# status vocabulary stays stable for the WebUI/diag readers.
printf 'mmfeed_off=0\n' > "$TMP/mod/config/governor.conf"
[ "$(run status)" = 'mmfeed_off' ] || fail 'status off vocabulary changed'

# --- executable install-patcher fixture: the REAL staging function against fixture
# files, with only the state root and live path rewritten to the sandbox ---
MF_DIR="$TMP/installer"
mkdir -p "$MF_DIR/asb" "$MF_DIR/live"
sed -n '/^asb_prepare_mmfeed_patch()/,/^}/p' "$INSTALL" |
  sed "s|/data/adb/asb|$MF_DIR/asb|g; s|/my_product/etc/Multimedia_Feedback_List.xml|$MF_DIR/live/Multimedia_Feedback_List.xml|" \
  > "$MF_DIR/func.sh"
mf_patch() { # $1 = fixture file (or 'MISSING'); prints the resulting mmfeed_state
  rm -rf "$MF_DIR/asb"; mkdir -p "$MF_DIR/asb"
  if [ "$1" != 'MISSING' ]; then cp "$1" "$MF_DIR/live/Multimedia_Feedback_List.xml";
  else rm -f "$MF_DIR/live/Multimedia_Feedback_List.xml"; fi
  ( ui_print() { :; }; . "$MF_DIR/func.sh"; asb_prepare_mmfeed_patch >/dev/null )
  cat "$MF_DIR/asb/mmfeed_state" 2>/dev/null || echo missing
}
MF_PAY="$MF_DIR/asb/mmfeed_patched$MF_DIR/live/Multimedia_Feedback_List.xml"

# OP15-style: collector open -> ready, payload closed, root element intact.
cat > "$MF_DIR/caseA.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8" ?>
<filter-conf>
  <version>20240507</version>
  <isOpen>true</isOpen>
  <event id="10001" diagid="090001" ison="11" desc="audio adsp crash"/>
</filter-conf>
XML
[ "$(mf_patch "$MF_DIR/caseA.xml")" = 'ready' ] || fail 'open collector not patched'
grep -q '<isOpen>false</isOpen>' "$MF_PAY" || fail 'payload did not close the collector'
grep -q '</filter-conf>' "$MF_PAY" || fail 'payload lost the root element'
grep -q 'id="10001"' "$MF_PAY" || fail 'payload lost the event table'

# Already closed -> honestly "already", no manifest.
sed 's|<isOpen>true</isOpen>|<isOpen>false</isOpen>|' "$MF_DIR/caseA.xml" > "$MF_DIR/caseB.xml"
[ "$(mf_patch "$MF_DIR/caseB.xml")" = 'already' ] || fail 'closed list not reported as already'
[ ! -f "$MF_DIR/asb/mmfeed_bind_manifest.txt" ] || fail 'closed list still wrote a manifest'

# No isOpen tag at all -> unknown format, fail-closed "invalid".
cat > "$MF_DIR/caseC.xml" <<'XML'
<filter-conf><version>1</version></filter-conf>
XML
[ "$(mf_patch "$MF_DIR/caseC.xml")" = 'invalid' ] || fail 'formatless file not reported invalid'
[ ! -f "$MF_DIR/asb/mmfeed_bind_manifest.txt" ] || fail 'invalid file still wrote a manifest'

# No file at all -> "unsupported".
[ "$(mf_patch MISSING)" = 'unsupported' ] || fail 'missing file not reported unsupported'

echo 'PASS: multimedia-telemetry contract'
)

t_mobile_ifs_runtime() (
# Runtime (fix122): the governor counts mobile data on every rmnet_data* and ccmni* link,
# not a fixed rmnet_data0..2 + rmnet_ipa0 list - an OP15 moved its internet PDN to
# rmnet_data3 overnight and the radio went invisible; MediaTek names them ccmni*.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
M="$ROOT/src/asb_metrics.h"
fail() { echo "FAIL mobile ifs: $*" >&2; exit 1; }
grep -q '"rmnet_data0", "rmnet_data1", "rmnet_data2", "rmnet_ipa0"' "$M" && fail "fixed interface list still in use"
grep -q 'if (m->rmnet_rx_bps < 0) m->rmnet_rx_bps = 0;' "$M" || fail "a vanished link can make the rate negative"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS mobile ifs (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk() { mkdir -p "$T/net/$1/statistics"; echo "$2" > "$T/net/$1/statistics/rx_bytes"; echo "$3" > "$T/net/$1/statistics/tx_bytes"; }
mk rmnet_data0 100 200
mk rmnet_data3 5000000 70000
mk rmnet_ipa0 900000 900000          # transport underneath: must not be added
mk ccmni2 3000 4000
mk wlan0 99999999 99999999
mk r_rmnet_data0 7777 7777           # IWLAN reverse link: not a cellular data link
{
  cat <<X
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <dirent.h>
#define ASB_NET_CLASS_DIR "$T/net"
static long sysfs_read_long(const char *path, long def) {
    FILE *f = fopen(path, "r"); long v = def;
    if (!f) return def;
    if (fscanf(f, "%ld", &v) != 1) v = def;
    fclose(f); return v;
}
X
  awk '/^#ifndef ASB_NET_CLASS_DIR/{on=1} on{print} on&&/^static long rmnet_read_total/{f=1} f&&/^}/{exit}' "$M"
  cat <<'X'
int main(void) {
    long rx = rmnet_read_total("rx_bytes"), tx = rmnet_read_total("tx_bytes");
    if (rx != 100 + 5000000 + 3000) { printf("rx %ld\n", rx); return 1; }
    if (tx != 200 + 70000 + 4000)   { printf("tx %ld\n", tx); return 1; }
    return 0;
}
X
} > "$T/t.c"
"$CC" -O2 -Wall -Werror -o "$T/t" "$T/t.c" || fail "fixture did not compile"
"$T/t" || fail "wrong interfaces counted"
echo "PASS mobile data counted on every rmnet_data*/ccmni* link (not ipa0, not wlan)"
)

t_net_route_vpn_runtime() (
# Runtime: Android VPN owns the default route through tun0, while Wi-Fi/mobile defaults
# remain in per-interface tables. Route-window tuning must not rewrite that VPN's underlying
# paths. If ASB had already tuned them, entering the VPN hands their exact window attributes
# back without touching tun0. Reconnects must restore the current route, not a stale gateway.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL net route VPN: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/asb" "$T/net/wlan0" "$T/net/rmnet_data2" "$T/net/tun0"
for i in wlan0 rmnet_data2 tun0; do echo 1500 > "$T/net/$i/mtu"; done
echo up > "$T/net/wlan0/operstate"; echo 100 > "$T/net/wlan0/speed"
echo unknown > "$T/net/rmnet_data2/operstate"; echo 0x1003 > "$T/net/rmnet_data2/flags"
echo up > "$T/net/tun0/operstate"
echo '4096 87380 6291456' > "$T/tcp_rmem"
printf 'net_route_tune=auto\n' > "$T/mod/config/governor.conf"
cat > "$T/bin/ip" <<'X'
#!/bin/sh
fam=4
[ "${1:-}" = -6 ] && { fam=6; shift; }
[ "$fam" = 4 ] && file="$ROUTES4" || file="$ROUTES6"
case "${1:-} ${2:-}" in
  "route get") cat "$ACTIVE" ;;
  "route show")
    if [ "${3:-}" = table ] && [ "${4:-}" = all ]; then
      cat "$file" 2>/dev/null
    elif [ "${3:-}" = table ]; then
      grep -E " table ${4:-main}( |$)" "$file" 2>/dev/null
    fi ;;
  "route change")
    shift 2; new="$*"
    dev="$(printf '%s\n' "$new" | sed -n 's/.* dev \([^ ]*\).*/\1/p')"
    tbl="$(printf '%s\n' "$new" | sed -n 's/.* table \([^ ]*\).*/\1/p')"
    awk -v d="$dev" -v t="${tbl:-main}" '
      $0 ~ "^default" && $0 ~ " dev " d "( |$)" && $0 ~ " table " t "( |$)" { next }
      { print }' "$file" > "$file.new" 2>/dev/null || :
    printf '%s\n' "$new" >> "$file.new"
    mv "$file.new" "$file"
    printf '%s|%s\n' "$fam" "$new" >> "$CALLS" ;;
esac
exit 0
X
chmod 755 "$T/bin/ip"
ROUTES4="$T/routes4" ROUTES6="$T/routes6" ACTIVE="$T/active" CALLS="$T/calls"
export ROUTES4 ROUTES6 ACTIVE CALLS
: > "$ROUTES6"; : > "$CALLS"
sed -e "s#/data/adb/asb#$T/asb#g" -e "s#/sys/class/net#$T/net#g" \
    -e "s#/proc/sys/net/ipv4/tcp_rmem#$T/tcp_rmem#g" \
    "$ROOT/runtime/asb_net_routes.sh" > "$T/asb_net_routes.sh"
run() { MODDIR="$T/mod" ASB_IP="$T/bin/ip" sh "$T/asb_net_routes.sh" "${1:-apply}" >/dev/null; }
physical_routes() {
  printf '%s\n' \
    'default via 192.168.1.1 dev wlan0 table wlan0 proto static' \
    'default via 10.0.0.1 dev rmnet_data2 table rmnet_data2 proto static'
}
vpn_route() { printf '%s\n' 'default dev tun0 table tun0 proto static src 26.26.26.1 uid 0'; }
vpn_up() {
  { physical_routes; vpn_route; } > "$ROUTES4"
  printf '%s\n' '1.1.1.1 dev tun0 table tun0 src 26.26.26.1 uid 0' > "$ACTIVE"
}
vpn_down() {
  physical_routes > "$ROUTES4"
  printf '%s\n' '1.1.1.1 via 192.168.1.1 dev wlan0 table wlan0 src 192.168.1.2 uid 0' > "$ACTIVE"
}
no_windows() { ! grep -E 'initcwnd|initrwnd' "$ROUTES4"; }

# The field failure shape: VPN is already the selected default before the setting is enabled.
vpn_up
run apply
[ ! -s "$CALLS" ] || fail "active VPN still rewrote underlying routes: $(cat "$CALLS")"
no_windows || fail 'active VPN acquired route windows'
[ ! -e "$T/asb/net_routes_orig" ] || fail 'a no-op VPN apply captured a restore baseline'

# Ordinary non-VPN use still gets the feature; tun0 itself is never a route-window target.
vpn_down
run apply
grep -q 'dev wlan0 .*initcwnd 16 initrwnd 64' "$ROUTES4" || fail 'Wi-Fi window was not applied'
grep -q 'dev rmnet_data2 .*initcwnd 10 ' "$ROUTES4" || fail 'mobile window was not applied'

# VPN appearing after an apply must hand back only ASB windows, never rewrite the tunnel.
# Add the tunnel while retaining the tuned physical lines, as Android does during startup.
{ grep -v 'dev tun0 ' "$ROUTES4"; vpn_route; } > "$T/routes.with-vpn"
mv "$T/routes.with-vpn" "$ROUTES4"
printf '%s\n' '1.1.1.1 dev tun0 table tun0 src 26.26.26.1 uid 0' > "$ACTIVE"
: > "$CALLS"
run apply
no_windows || fail 'entering VPN did not restore physical route windows'
! grep -q 'dev tun0 ' "$CALLS" || fail 'restore rewrote the VPN tunnel route'

# A reconnect with the same interface/table but a new gateway gets its own baseline. Off must
# remove ASB windows from the CURRENT route, never resurrect the pre-reconnect gateway.
vpn_down
run apply
printf '%s\n' \
  'default via 192.168.77.1 dev wlan0 table wlan0 proto static' \
  'default via 10.0.0.1 dev rmnet_data2 table rmnet_data2 proto static' > "$ROUTES4"
printf '%s\n' '1.1.1.1 via 192.168.77.1 dev wlan0 table wlan0 src 192.168.77.2 uid 0' > "$ACTIVE"
run apply
printf 'net_route_tune=off\n' > "$T/mod/config/governor.conf"
run apply
no_windows || fail 'off left ASB windows after reconnect'
grep -q 'default via 192.168.77.1 dev wlan0 ' "$ROUTES4" || fail 'off restored a stale pre-reconnect gateway'
[ ! -e "$T/asb/net_routes_orig" ] || fail 'successful off kept the restore baseline'

# Uninstall uses the same restore entry point. Pre-existing window values are data too:
# restore them exactly, and do not erase a concurrent per-route congestion owner.
printf 'net_route_tune=auto\n' > "$T/mod/config/governor.conf"
printf '%s\n' \
  'default via 192.168.77.1 dev wlan0 table wlan0 proto static initcwnd 7 initrwnd 9' \
  'default via 10.0.0.1 dev rmnet_data2 table rmnet_data2 proto static congctl cubic' > "$ROUTES4"
run apply
run restore
grep -q 'dev wlan0 .*initcwnd 7 initrwnd 9' "$ROUTES4" || fail 'uninstall did not restore pre-existing window values'
grep -q 'dev rmnet_data2 .*initcwnd 10 ' "$ROUTES4" && fail 'uninstall left an ASB mobile window'
grep -q 'dev rmnet_data2 .*congctl cubic' "$ROUTES4" || fail 'window restore erased another owner congestion attribute'
grep -q 'default via 192.168.77.1 dev wlan0 ' "$ROUTES4" || fail 'uninstall restored a stale route'

# fix271: a per-app VPN does not cover uid 0, so root's own lookup answers through Wi-Fi
# while Android's tun table still carries the tunnel. Its transport rides the physical
# routes all the same: no window writes while any tun/ipsec/ppp default exists.
{ physical_routes; vpn_route; } > "$ROUTES4"
printf '%s\n' '1.1.1.1 via 192.168.1.1 dev wlan0 table wlan0 src 192.168.1.2 uid 0' > "$ACTIVE"
: > "$CALLS"
run apply
[ ! -s "$CALLS" ] || fail "per-app VPN still rewrote underlying routes: $(cat "$CALLS")"
no_windows || fail 'per-app VPN acquired route windows'
printf '%s\n' 'default via 192.168.1.1 dev wlan0 table wlan0 proto static' \
  'default dev ipsec1 table ipsec1 proto static' > "$ROUTES4"
run apply
[ ! -s "$CALLS" ] || fail "IKEv2 ipsec VPN still rewrote underlying routes: $(cat "$CALLS")"
vpn_down
run apply
grep -q 'dev wlan0 .*initcwnd 16 initrwnd 64' "$ROUTES4" || fail 'Wi-Fi window not applied after the VPN went away'

echo 'PASS net route VPN: no underlying writes with VPN (also per-app/IKEv2), exact handback, reconnect and uninstall restore'
)

t_net_mtu_probing_runtime() (
# Runtime: opt-in PMTUD black-hole recovery applies tcp_mtu_probing=1, captures the
# device's own 0/1/2 exactly once, restores it on stock/uninstall, and never writes
# when no trustworthy baseline can be recorded.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
HELPER="$ROOT/runtime/asb_net_mtu.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL net MTU probing: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
NODE="$T/tcp_mtu_probing"; STATE="$T/state/net_mtu_probing.prev"
export ASB_NET_MTU_SYSCTL="$NODE" ASB_NET_MTU_STATE="$STATE"
run() {
  printf 'net_mtu_probing=%s\n' "$1" > "$T/mod/config/governor.conf"
  MODDIR="$T/mod" sh "$HELPER" apply
}
restore() { MODDIR="$T/mod" sh "$HELPER" restore; }

sh -n "$HELPER" || fail 'helper shell syntax'
echo 0 > "$NODE"
[ "$(run on)" = 'mtu_probing=on' ] || fail 'on result missing'
[ "$(cat "$NODE")" = 1 ] || fail 'tcp_mtu_probing=1 not applied'
[ "$(cat "$STATE")" = 0 ] || fail 'initial 0 not captured'

# An outside change before another apply must not become ASB's baseline.
echo 2 > "$NODE"
run on >/dev/null
[ "$(cat "$NODE")" = 1 ] || fail 'reassert did not restore on=1'
[ "$(cat "$STATE")" = 0 ] || fail 'repeat apply overwrote the original baseline'
[ "$(run stock)" = 'mtu_probing=restored' ] || fail 'stock restore result missing'
[ "$(cat "$NODE")" = 0 ] || fail 'stock did not restore initial 0'
[ ! -e "$STATE" ] || fail 'successful restore kept stale baseline'

# 2 is a valid pre-existing kernel policy too: hand it back, never flatten it to 0.
echo 2 > "$NODE"
run on >/dev/null
[ "$(cat "$STATE")" = 2 ] || fail 'initial 2 not captured'
run stock >/dev/null
[ "$(cat "$NODE")" = 2 ] || fail 'stock did not restore initial 2'

# An initial or already-applied 1 is a true no-op: preserve the baseline contract and
# prove the fast path did not even rewrite the node (an old mtime must survive).
rm -f "$STATE"; echo 1 > "$NODE"; touch -d '@1000000000' "$NODE"
_mtu_mtime="$(stat -c %y "$NODE")"
run on >/dev/null
[ "$(stat -c %y "$NODE")" = "$_mtu_mtime" ] || fail 'already-enabled apply rewrote the sysctl'
[ "$(cat "$STATE")" = 1 ] || fail 'no-op apply lost the initial 1 baseline'
run on >/dev/null
[ "$(stat -c %y "$NODE")" = "$_mtu_mtime" ] || fail 'repeat enabled apply rewrote the sysctl'

# Uninstall calls the same restore path; exercise it directly with an initial 1.
[ "$(restore)" = 'mtu_probing=restored' ] || fail 'uninstall restore result missing'
[ "$(cat "$NODE")" = 1 ] || fail 'restore changed a pre-existing 1'

# Missing kernel node is unavailable, not a false success.
rm -f "$NODE" "$STATE"
if out="$(run on 2>/dev/null)"; then fail 'missing sysctl reported success'; fi
[ "$out" = 'mtu_probing=unavailable' ] || fail "missing sysctl verdict: $out"

# If the baseline cannot be persisted, the sysctl must remain untouched.
echo 0 > "$NODE"; echo file > "$T/not-a-dir"
export ASB_NET_MTU_STATE="$T/not-a-dir/net_mtu_probing.prev"
if out="$(run on 2>/dev/null)"; then fail 'uncaptured write reported success'; fi
[ "$out" = 'mtu_probing=FAILED' ] || fail "baseline failure verdict: $out"
[ "$(cat "$NODE")" = 0 ] || fail 'sysctl changed without a restorable baseline'
export ASB_NET_MTU_STATE="$STATE"

# Corrupt state is never replayed into procfs and remains available for diagnosis.
echo 2 > "$NODE"; mkdir -p "$T/state"; echo invalid > "$STATE"
if out="$(restore 2>/dev/null)"; then fail 'corrupt baseline reported restored'; fi
[ "$out" = 'mtu_probing=restore-FAILED' ] || fail "corrupt restore verdict: $out"
[ "$(cat "$NODE")" = 2 ] || fail 'corrupt baseline was written'
[ -f "$STATE" ] || fail 'failed restore discarded the only recovery record'
rm -f "$STATE"

# Integration pins: full apply owns the verdict; routes-only reconnects do not;
# stock/off cannot inherit a stale ok badge; removal invokes the same restore helper.
grep -qF 'sh "$MODDIR/runtime/asb_net_mtu.sh" apply' "$ROOT/runtime/asb_net_apply.sh" \
  || fail 'full network apply does not invoke MTU helper'
grep -qF "mtu_probing=stock|mtu_probing=restored)" "$ROOT/runtime/asb_net_apply.sh" \
  || fail 'stock result mapper missing'
grep -qF 'sh "$MODDIR/runtime/asb_net_mtu.sh" restore' "$ROOT/uninstall.sh" \
  || fail 'uninstall does not restore MTU probing'
grep -qF "key:'net_mtu_probing'" "$ROOT/webroot/index.html" || fail 'WebUI card missing'
grep -qF 'net_mtu_probing=stock' "$ROOT/config/governor.conf" || fail 'opt-in default missing'

echo 'PASS net MTU probing: opt-in apply, exact 0/1/2 handback, safe failure and uninstall restore'
)

t_net_congctl_probe_runtime() (
# Runtime (fix136): per-route congctl is decided on evidence, not on one probe.
#
# OP15 asbdiag on the fix133 build: "[N/A] net_congestion_wifi (no per-route congctl on this
# kernel)" above "link rmnet_data2: ... congctl=bbr" and "per-route congctl: SUPPORTED". The
# probe tried `ip route change ... congctl` on ONE default route; when that one route refused
# (being torn down, an attribute change will not take back), the whole kernel was filed as
# unsupported and the Wi-Fi choice was reported as impossible.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SRC="$ROOT/runtime/asb_net_apply.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "FAIL net congctl probe: $*" >&2; exit 1; }
{ sed -n '/^_defaults() {/p' "$SRC"
  sed -n '/^_active_dev() {/,/^}/p' "$SRC"
  sed -n '/^_congctl_ok=""$/,/^}$/p' "$SRC"; } > "$TMP/probe.sh"
grep -q '_probe_congctl()' "$TMP/probe.sh" || fail "probe not extracted"
cat > "$TMP/ip" <<'S'
#!/bin/sh
case "$*" in
  "route show table all") cat "$ROUTES" ;;
  "route get 1.1.1.1") echo "1.1.1.1 via 100.65.185.32 dev rmnet_data2 table rmnet_data2 src 100.65.185.31 uid 0" ;;
  "route change "*) echo "$*" >> "$CHG"
                    case "$*" in *"table good"*) exit 0 ;; *) exit 2 ;; esac ;;
esac
S
chmod +x "$TMP/ip"
echo bbr > "$TMP/cc"
probe() {   # prints the verdict
  ( set +e; ASB_IP="$TMP/ip"; ROUTES="$TMP/routes"; CHG="$TMP/chg"; export ROUTES CHG
    . "$TMP/probe.sh"
    # the probe reads the global algorithm from /proc; point it at a fixture
    cat() { if [ "$1" = /proc/sys/net/ipv4/tcp_congestion_control ]; then command cat "$TMP/cc"; else command cat "$@"; fi; }
    _probe_congctl; printf '%s\n' "$_congctl_ok" )
}

# 1. A default route already carrying congctl: supported, nothing rewritten.
printf '%s\n' 'default via 100.65.185.32 dev rmnet_data2 table rmnet_data2 proto static congctl bbr' \
  'default via 192.168.1.1 dev wlan0 table wlan0 proto static' > "$TMP/routes"
: > "$TMP/chg"
[ "$(probe)" = 1 ] || fail "existing congctl not taken as evidence"
[ -s "$TMP/chg" ] && fail "routes rewritten although the evidence was there"

# 2. The active link's route refuses, another one takes it: supported.
printf '%s\n' 'default via 100.65.185.32 dev rmnet_data2 table bad proto static' \
  'default via 192.168.1.1 dev wlan0 table good proto static' > "$TMP/routes"
: > "$TMP/chg"
[ "$(probe)" = 1 ] || fail "one refusing route filed the kernel as unsupported"
head -1 "$TMP/chg" | grep 'dev rmnet_data2' >/dev/null || fail "active link not tried first"

# 3. Every candidate refuses: unsupported, after at most three tries.
printf '%s\n' 'default via 1.1.1.1 dev rmnet_data2 table bad1' 'default via 1.1.1.2 dev rmnet_data1 table bad2' \
  'default via 1.1.1.3 dev wlan0 table bad3' 'default via 1.1.1.4 dev rmnet_data3 table bad4' > "$TMP/routes"
: > "$TMP/chg"
[ "$(probe)" = 0 ] || fail "all refusing routes not filed as unsupported"
[ "$(grep -c '' "$TMP/chg")" -le 3 ] || fail "more than three routes rewritten by the probe"

# 4. No route at all: unknown (fix131), never unsupported.
: > "$TMP/routes"
[ "$(probe)" = unknown ] || fail "no route was not unknown"

# 5. A stale "unsupported" on a link that is down becomes pending once per-route works.
grep -q "case \"\$_pv\" in ''|\*=unsupported) _out=\"\$_out cc\[\$_pk\]=\$_pw-pending\" ;; esac" "$SRC" || fail "stale unsupported verdict never cleared"
grep -qF 'cc\[wifi*-pending*)' "$SRC" || fail "mapper has no pending for Wi-Fi congestion"
w="$(grep -nF 'cc\[wifi*-pending*)' "$SRC" | cut -d: -f1)"; g="$(grep -nF 'cc\[wifi*)' "$SRC" | head -1 | cut -d: -f1)"
[ "$w" -lt "$g" ] || fail "pending line after the generic ok line"
grep -q 'filed as unsupported by an apply whose probe failed' "$ROOT/tools/asb_diag.sh" || fail "asbdiag still calls it N/A against the evidence"
echo "PASS net congctl probe: evidence first, three candidates, unknown without a route, stale verdict cleared"
)

t_net_txqueue_runtime() (
# Runtime (fix151): "transmit queue" really sets the Wi-Fi queue, and gives it back.
#
# Five asbdiag reports with net_txqueue=short or shorter, one of them on Wi-Fi: wlan0=1024
# every time. The script ran `ip link set dev wlan0 txqueuelen N` with whatever `ip` came
# first on PATH; the root manager's BusyBox applet knows the keyword as "qlen" only, the error
# went to /dev/null and the queue never moved. The REAL script now writes tx_queue_len in
# sysfs (Android's iproute2 as the fallback); here it runs on a fake sysfs with an `ip` that
# refuses the keyword like BusyBox does.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_net_offload.sh"
fail() { echo "FAIL net txqueue: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/config" "$T/bin"
for i in wlan0 rmnet_data0 lo; do
  mkdir -p "$T/net/$i/queues/rx-0"
  echo 0 > "$T/net/$i/queues/rx-0/rps_cpus"
done
echo 1024 > "$T/net/wlan0/tx_queue_len"; echo 1000 > "$T/net/rmnet_data0/tx_queue_len"; echo 1000 > "$T/net/lo/tx_queue_len"
cat > "$T/bin/ip" <<'X'
#!/bin/sh
case "$*" in *txqueuelen*) echo "ip: invalid argument 'txqueuelen'" >&2; exit 1 ;; esac
exit 0
X
chmod +x "$T/bin/ip"
run() {
  printf 'net_rps=stock\nnet_txqueue=%s\n' "$1" > "$T/mod/config/governor.conf"
  PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_NET_SYSFS="$T/net" ASB_NET_OFFLOAD_STATE="$T/prev" sh "$SRC" >/dev/null 2>&1 || true
}
run short
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 256 ] || fail "Wi-Fi queue not shortened: $(cat "$T/net/wlan0/tx_queue_len")"
[ "$(cat "$T/net/rmnet_data0/tx_queue_len")" = 1000 ] || fail "a mobile link was touched"
[ "$(cat "$T/net/lo/tx_queue_len")" = 1000 ] || fail "loopback was touched"
grep -qx 'TXQ:wlan0=1024' "$T/prev" || fail "the device's own value was not recorded"
run shorter
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 128 ] || fail "shorter not applied"
run stock
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 1024 ] || fail "stock did not give the queue back: $(cat "$T/net/wlan0/tx_queue_len")"
grep -qF '"$_tb" link set dev "$1" txqueuelen "$2"' "$SRC" || fail "no iproute2 fallback"
grep -q '^  for _tb in /system/bin/ip /system/xbin/ip /vendor/bin/ip; do$' "$SRC" || fail "fallback takes ip from PATH"
# test31: asbdiag resolves smart the way the script does (game phase of Smart, not safe mode)
# and says which length is live, instead of "(? on Wi-Fi)".
D="$ROOT/tools/asb_diag.sh"
grep -qF 'if [ "$_txq_pf" = smart ] && [ "$_txq_ph" = game ] && [ ! -e /dev/.asb/safe_mode ]; then' "$D" || fail "asbdiag does not resolve smart"
grep -qF 'if [ "$_profile" = smart ] && [ "$_phase" = game ] && [ ! -e "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ]; then' "$SRC" || fail "the script's smart rule changed; update asbdiag with it"
grep -qF '(${_txq_len:-driver default} on Wi-Fi)' "$D" || fail "asbdiag still prints ? for an unset length"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS net txqueue: Wi-Fi queue set through sysfs whatever ip is on PATH, mobile links untouched, stock restores, asbdiag resolves smart"
)

t_net_verdict_contract() (
# Congestion-verdict honesty contract: on a kernel without per-route congctl, a link kind
# whose request is satisfied by the GLOBAL knob must report ok, a kind asking for a
# different algorithm must report unsupported - and the verdict mapper must file both
# under the right WebUI key. Field case: OP15 day log showed net_congestion_mobile
# "not_applied" forever while mobile traffic genuinely ran the globally-applied bbr.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_net_apply.sh"
fail() { echo "FAIL net verdict contract: $*" >&2; exit 1; }

[ -f "$SRC" ] || fail 'runtime/asb_net_apply.sh missing'
sh -n "$SRC"

# --- source pins: the emission sites and the mapper lines exist ---
grep -qF 'cc[$_k2]=$_cc(global)' "$SRC" || fail 'global-cover per-kind ok token missing'
grep -qF 'cc[$_k2]=$_k2want-unsupported' "$SRC" || fail 'per-kind unsupported token missing'
grep -qF 'cc[$_akind:$_act]=$_want(global-fallback)' "$SRC" || fail 'fallback token must name the kind'
grep -qF 'cc\[mobile*-unsupported*)' "$SRC" || fail 'mapper: mobile unsupported line missing'
grep -qF 'cc\[wifi*-unsupported*)' "$SRC" || fail 'mapper: wifi unsupported line missing'
# The old anonymous "active" token must not come back: the mapper cannot key on it.
if grep -qF 'cc[active:' "$SRC"; then
  fail 'anonymous cc[active:...] token is back - the badge cannot map it'
fi

# --- ordering pin: specific unsupported/unavailable lines precede the generic ok line,
# or every token would be swallowed by the wildcard first ---
for kind in wifi mobile; do
  u="$(grep -nF "cc\[${kind}*-unsupported*)" "$SRC" | head -1 | cut -d: -f1)"
  g="$(grep -nF "cc\[${kind}*)" "$SRC" | head -1 | cut -d: -f1)"
  [ -n "$u" ] || fail "mapper: $kind unsupported line missing"
  [ -n "$g" ] || fail "mapper: $kind generic line missing"
  [ "$u" -lt "$g" ] || fail "mapper: $kind unsupported line must precede the generic ok line"
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# --- executable pin 1: the REAL emission loop, with only _cfg stubbed ---
sed -n '/# Per-link verdicts when the kernel cannot do per-route congctl/,/^          fi$/p' "$SRC" > "$TMP/emit.sh"
[ -s "$TMP/emit.sh" ] || fail 'emission block not found'
grep -qF 'cc[$_k2]=' "$TMP/emit.sh" || fail 'emission block extracted incomplete'

emit() { # $1 = applied global cc; $2 = cfg net_congestion_wifi; $3 = cfg net_congestion_mobile
  W="$2"; M="$3"
  ( _cc="$1"; _congctl_ok="${4:-0}"; _out="congestion=$1"
    _cfg() { case "$1" in
               net_congestion_wifi)   printf '%s' "$W" ;;
               net_congestion_mobile) printf '%s' "$M" ;;
             esac; }
    . "$TMP/emit.sh"
    printf '%s\n' "$_out" )
}

[ "$(emit bbr bbr bbr)" = 'congestion=bbr cc[wifi]=bbr(global) cc[mobile]=bbr(global)' ] \
  || fail 'matching per-link requests not credited to the global knob'
[ "$(emit bbr auto cubic)" = 'congestion=bbr cc[mobile]=cubic-unsupported' ] \
  || fail 'distinct per-link request not flagged unsupported (and auto must stay silent)'
[ "$(emit bbr '' '')" = 'congestion=bbr' ] \
  || fail 'unset per-link keys must not emit tokens'
# fix131: no route to probe = capability unknown - no "unsupported" filed for it.
[ "$(emit bbr cubic cubic unknown)" = 'congestion=bbr' ] \
  || fail 'an unprobed kernel was filed as having no per-route congctl'
grep -q '{ _congctl_ok=unknown; return 0; }' "$SRC" || fail 'probe without a route is not "unknown"'

# --- executable pin 2: the REAL verdict mapper against synthetic result lines ---
sed -n '/^  for _tok in \$_out; do$/,/^  done$/p' "$SRC" > "$TMP/map.sh"
[ -s "$TMP/map.sh" ] || fail 'verdict mapper block not found'
grep -q 'net_congestion_mobile' "$TMP/map.sh" || fail 'verdict mapper extracted incomplete'

map_verdicts() { ( _out="$1"; . "$TMP/map.sh" ); }

v="$(map_verdicts 'congestion=bbr cc[mobile]=bbr(global)')"
grep -qx 'net_congestion=ok' <<<"$v" || fail 'global congestion not ok'
grep -qx 'net_congestion_mobile=ok' <<<"$v" || fail 'global-covered mobile not ok'

v="$(map_verdicts 'congestion=bbr cc[mobile]=cubic-unsupported')"
grep -qx 'net_congestion_mobile=unsupported' <<<"$v" || fail 'unsupported mobile not mapped'

v="$(map_verdicts 'cc[mobile:rmnet_data3]=bbr(global-fallback)')"
grep -qx 'net_congestion_mobile=ok' <<<"$v" || fail 'fallback-served mobile not ok'

v="$(map_verdicts 'cc[wifi:wlan0]=bbr(global)')"
grep -qx 'net_congestion_wifi=ok' <<<"$v" || fail 'global-covered wifi not ok'

v="$(map_verdicts 'cc[wifi]=cubic-unavailable')"
grep -qx 'net_congestion_wifi=unavailable' <<<"$v" || fail 'unavailable wifi regressed'

v="$(map_verdicts 'qdisc[mobile:rmnet_data3]=fq_codel-noqueue-unsupported')"
grep -qx 'net_qdisc_mobile=unsupported' <<<"$v" || fail 'noqueue mobile not unsupported'

# Regression: the pre-V65-40 vocabulary must keep its meaning.
v="$(map_verdicts 'qdisc[mobile:rmnet_data3]=fq_codel-not-applied')"
grep -qx 'net_qdisc_mobile=failed' <<<"$v" || fail 'not-applied mobile regressed'
v="$(map_verdicts 'congestion=FAILED')"
grep -qx 'net_congestion=failed' <<<"$v" || fail 'global FAILED regressed'
v="$(map_verdicts 'qdisc=fq_codel-unavailable')"
grep -qx 'net_qdisc=unavailable' <<<"$v" || fail 'qdisc unavailable not mapped'

# --- tc binary resolution pins (CPH2745 field log: boot PATH gave a limited applet
# that rejected the qdisc grammar while /system/bin/tc worked) ---
grep -qF '_ASB_TC="${ASB_TC:-}"' "$SRC" || fail 'tc not injectable for fixtures'
grep -qF 'for _tcc in /system/bin/tc "$(command -v tc 2>/dev/null)"; do' "$SRC" \
  || fail 'tc resolution must prefer /system/bin/tc over PATH'
grep -qF '"$_ASB_TC" qdisc replace' "$SRC" || fail 'qdisc writes not using the resolved tc'
grep -qF '"$_ASB_TC" qdisc show' "$SRC" || fail 'qdisc reads not using the resolved tc'
grep -qF 'if [ -n "$_ASB_TC" ]; then' "$SRC" || fail 'qdisc section not gated on the resolved tc'
grep -qF 'qdisc=$_qd-unavailable' "$SRC" || fail 'missing-tc verdict missing'
grep -qF 'tc_binary_limited' "$SRC" || fail 'limited-tc classifier missing'
grep -qF 'qdisc=*-unavailable)' "$SRC" || fail 'mapper: qdisc unavailable line missing'
if grep -v '^[[:space:]]*#' "$SRC" | grep -E '(^|[^"A-Za-z_])tc qdisc (replace|show)' >/dev/null; then
  fail 'a bare tc call survived - every qdisc call must use the resolved binary'
fi
# profile_core must not be a second qdisc writer. The capability/read-back owner is
# asb_net_apply.sh, invoked once by apply_profile.sh after the profile pass.
PC="$ROOT/runtime/profile_core.sh"
! grep -qE 'qdisc[[:space:]]+replace' "$PC" || fail 'profile_core still writes qdisc directly'
grep -qF 'asb_net_apply.sh is its sole owner' "$PC" || fail 'qdisc ownership is undocumented'
grep -qF 'sh "$MODDIR/runtime/asb_net_apply.sh"' "$ROOT/apply_profile.sh" || fail 'the single qdisc owner is not invoked'

# Executable: the REAL tc selection block honours the fixture injector.
n="$(grep -nF '_ASB_TC="${ASB_TC:-}"' "$SRC" | head -1 | cut -d: -f1)"
[ -n "$n" ] || fail 'cannot locate tc selection block'
sed -n "${n},$((n + 6))p" "$SRC" > "$TMP/tcsel.sh"
grep -q '^fi$' "$TMP/tcsel.sh" || fail 'tc selection block extracted incomplete'
[ "$(ASB_TC=/bin/echo sh -c '. "$1"; printf %s "$_ASB_TC"' _ "$TMP/tcsel.sh")" = '/bin/echo' ] \
  || fail 'tc selection ignores the ASB_TC injector'

# --- verdict dedupe pins: one line per key, worst wins ---
grep -qF '# One line per key.' "$SRC" || fail 'verdict dedupe block missing'
sed -n '/# One line per key\./,/|| rm -f "\$_res_new\.d"/p' "$SRC" > "$TMP/dedupe.sh"
grep -q 'awk' "$TMP/dedupe.sh" || fail 'dedupe block extracted incomplete'
cat > "$TMP/res_in" <<'EOF'
net_congestion=ok
net_qdisc_mobile=failed
net_qdisc_mobile=ok
net_qdisc_mobile=failed
net_qdisc=ok
net_handover_active=off
EOF
( _res_new="$TMP/res_in"; . "$TMP/dedupe.sh"; cat "$TMP/res_in" ) > "$TMP/res_out"
cat > "$TMP/res_want" <<'EOF'
net_congestion=ok
net_qdisc_mobile=failed
net_qdisc=ok
net_handover_active=off
EOF
cmp -s "$TMP/res_want" "$TMP/res_out" || fail 'dedupe must keep one line per key, worst first-seen order'

# --- diag pins: a qdisc FAIL must SHOW the raw tc line, not point at a file the
# report does not contain; and the congestion N/A label must name the right mechanism ---
DIAG="$ROOT/system/bin/asbdiag"
grep -qF '_qraw="$(grep -m1 "want=${_nw} "' "$DIAG" || fail 'diag does not capture the raw qdisc failure line'
grep -qF 'qdisc_failures.log: $_qraw' "$DIAG" || fail 'diag does not print the raw qdisc failure line'
grep -qF 'net_congestion_*)' "$DIAG" || fail 'diag N/A branch does not split congestion from qdisc'
grep -qF 'no per-route congctl on this kernel' "$DIAG" || fail 'congestion N/A wording missing'
grep -qF 'tc_binary_limited)' "$DIAG" || fail 'diag limited-tc branch missing'
grep -qF 'no working tc binary found' "$DIAG" || fail 'diag qdisc-unavailable wording missing'
grep -qF 'tc binary:' "$DIAG" || fail 'diag tc identity line missing'
cmp -s "$DIAG" "$ROOT/tools/asb_diag.sh" || fail 'asbdiag and tools/asb_diag.sh diverged'

# Executable fixture: the REAL _qraw/_qw extraction against a synthetic failure log.
n="$(grep -n '_qraw=' "$DIAG" | head -1 | cut -d: -f1)"
[ -n "$n" ] || fail 'cannot locate _qraw extraction in diag'
sed -n "${n},$((n + 1))p" "$DIAG" | sed "s|/data/adb/asb|$TMP/asb|g" > "$TMP/raw.sh"
grep -q '_qraw=' "$TMP/raw.sh" && grep -q '_qw=' "$TMP/raw.sh" || fail 'raw extraction block incomplete'
mkdir -p "$TMP/asb"
cat > "$TMP/asb/qdisc_failures.log" <<'EOF'
2026-09-22 11:02:26 if=rmnet_ipa0 want=fq_codel why=tc_error err=RTNETLINK answers: Invalid argument
2026-09-22 11:02:27 if=wlan0 want=fq_codel why=root_qdisc_owned err=RTNETLINK answers: Device or resource busy
EOF
( _nw=fq_codel; . "$TMP/raw.sh"; printf '%s\n%s\n' "$_qraw" "$_qw" ) > "$TMP/raw.out"
head -1 "$TMP/raw.out" | grep 'if=rmnet_ipa0 .*why=tc_error' >/dev/null || fail 'raw line not captured verbatim'
[ "$(sed -n 2p "$TMP/raw.out")" = 'tc_error' ] || fail 'why not derived from the raw line'

echo 'net verdict contract: OK'
)

t_network_handover_contract() (
# Contract for explicit Wi-Fi -> mobile handover and the independent cellular/radio master.
# It locks the safety boundary ASB owns: profiles never imply a modem policy, LPM is the sole
# mobile_data_always_on writer, and save/night always outrank fast handover.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing $2 in ${1#$ROOT/}"; }

for f in "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped"; do
  need "$f" 'radio_policy_enable=0'
  need "$f" 'net_wifi_leave=off'
  need "$f" 'net_wifi_leave=off'
done

LPM="$ROOT/runtime/asb_lpm.sh"
FALLBACK="$ROOT/runtime/asb_wifi_fallback.sh"
GOV="$ROOT/src/asb_governor.c"
need "$LPM" '_radio_policy_enabled() { [ "$(_cfg radio_policy_enable)" = "1" ]; }'
need "$LPM" 'if ! _feat_on LPM || ! _radio_policy_enabled; then'
need "$LPM" 'if [ "$MODE" = "refresh" ]; then'
need "$LPM" 'case "$_saved_mode" in fast|normal|save|night)'
need "$LPM" 'case "$(_cfg net_wifi_leave)" in'
need "$LPM" 'case "$(_cfg net_wifi_leave)" in'
need "$LPM" 'HANDOVER_ACTIVE=1; HANDOVER_FAST=1'
need "$LPM" 'STATE_TAG="${MODE}|handover=${HANDOVER_FAST}|active=${HANDOVER_ACTIVE}"'
need "$LPM" '_sset mobile_data_always_on 0'
need "$LPM" '_sset mobile_data_always_on 1'
need "$FALLBACK" '_radio_policy_enabled() { [ "$(_cfg radio_policy_enable)" = 1 ]; }'
# fix134: every rung runs the leave watcher, cellular master or not.
need "$FALLBACK" '_enabled() { case "$(_cfg net_wifi_leave)" in weak|unusable|aggressive) return 0 ;; esac; return 1; }'
need "$FALLBACK" '_uses_validation() { case "$(_cfg net_wifi_leave)" in unusable|aggressive) return 0 ;; esac; return 1; }'
need "$FALLBACK" '_uses_validation || return 0'
need "$FALLBACK" 'RELEASE_MAX_S=300'
need "$FALLBACK" '_screen_on || return 0'
need "$FALLBACK" '_mobile_allowed || return 0'
need "$FALLBACK" '_wifi_default || return 0'
need "$FALLBACK" '_wifi_unvalidated || return 0'
need "$FALLBACK" 'RELEASE_S=30'
need "$FALLBACK" 'COOLDOWN_S=150'
need "$FALLBACK" '_valid_seconds "$_raw_interval" 1 120'
need "$FALLBACK" '_valid_seconds "$_raw_release" 1 120'
need "$FALLBACK" '_valid_seconds "$_raw_cooldown" 1 3600'

# Smart's economy bias must not re-enable a radio policy by itself. Confirmed games/camera can
# request fast only after the explicit master authorises LPM.
need "$GOV" 'int smart_battery_lean ='
need "$GOV" 'g_asb_cfg.smart_battery_bias >= 400'
need "$GOV" '!metrics.misc.camera_active && !metrics.bat.charging'
need "$GOV" 'g_smart_rt.app_hint < ASB_APP_GAMING'
need "$GOV" 'fsm.state == ASB_STATE_GAMING ||'
need "$GOV" '(fsm.state == ASB_STATE_HEAVY && !smart_battery_lean)'
need "$GOV" 'honours net_handover_fast inside asb_lpm.sh'

# No second helper may write mobile_data_always_on. The only intended owner is LPM; normal/fast/
# save/night capture and restore a single Android baseline.
writers="$(grep -RIl 'mobile_data_always_on' "$ROOT/runtime" --include='*.sh' | sort)"
printf '%s\n' "$writers" | grep -x "$LPM" >/dev/null || fail 'mobile_data_always_on has a writer outside asb_lpm.sh'

WEB="$ROOT/webroot/index.html"
need "$WEB" "key:'radio_policy_enable'"
need "$WEB" "key:'net_wifi_leave'"
need "$WEB" "key:'net_wifi_leave'"
need "$WEB" "radio_policy_enable:'cellular_controls'"
need "$WEB" "net_wifi_leave:'wifileave'"
need "$WEB" "key === 'radio_policy_enable' || key === 'net_wifi_leave'"
need "$WEB" "'radio_policy_enable',"
need "$WEB" 'radio_policy_enable:APPLY_LIVE'
need "$WEB" '/runtime/asb_lpm.sh refresh'
need "$WEB" "raw.split('|')[0]"
need "$ROOT/common/install.sh" 'wifi_scan_throttle radio_policy_enable net_wifi_leave haptic_touch_strength'
need "$ROOT/runtime/asb_net_apply.sh" 'radio_policy=off wifi_fallback=$_wf'
need "$ROOT/runtime/asb_net_apply.sh" '_abw_prev=/data/adb/asb/avoid_bad_wifi.prev'
need "$ROOT/uninstall.sh" 'settings delete global network_avoid_bad_wifi'
need "$ROOT/service.sh" '[ -f /data/adb/asb/avoid_bad_wifi.prev ] && _asb_net_any=1'
need "$ROOT/action.sh" 'cellular/radio controls: off · profiles leave Android radio policy untouched'
need "$ROOT/tools/asb_diag.sh" 'profiles leave Android mobile-data context and TCP keepalives untouched'

# Every user-facing card/warning must be present in all 13 shipped languages; English fallback is
# not an acceptable substitute for a radio policy that may cost mobile data or battery.
_locale_n=0
for _locale in "$ROOT"/webroot/i18n/*.json; do
  _locale_n=$((_locale_n + 1))
  need "$_locale" '"radio_policy_enable"'
  need "$_locale" '"wb_radio_policy"'
  need "$_locale" '"net_wifi_leave"'
  need "$_locale" '"theme_dark"'
  need "$_locale" '"theme_light"'
  need "$_locale" '"theme_glass"'
  need "$_locale" '"name"'
  need "$_locale" '"desc"'
done
[ "$_locale_n" -eq 13 ] || fail "expected 13 locale files, got $_locale_n"

# Run LPM in a private module/state tree. The no-SIM/master-off case must not even establish a
# baseline or write a radio/global TCP setting when a profile changes.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/mod/runtime" "$TMP/mod/config" "$TMP/mod/profiles" "$TMP/bin" "$TMP/state"
sed -e "s#/data/adb/asb#$TMP/state#g" -e "s#/dev/.asb#$TMP/state#g" \
  "$LPM" > "$TMP/mod/runtime/asb_lpm.sh"
cat > "$TMP/mod/features.conf" <<'EOF'
LPM=1
EOF
cat > "$TMP/mod/config/governor.conf" <<'EOF'
radio_policy_enable=0
net_wifi_leave=off
net_wifi_leave=off
EOF
cat > "$TMP/mod/profiles/balanced.sh" <<'EOF'
NET_TCP_KEEPIDLE=300
EOF
cat > "$TMP/bin/settings" <<'EOF'
#!/bin/sh
case "$1" in
  get) echo 0 ;;
  put) printf '%s %s %s\n' "$1" "$3" "$4" >> "$ASB_HANDOVER_LOG" ;;
esac
EOF
chmod 0755 "$TMP/bin/settings"
export PATH="$TMP/bin:$PATH" ASB_HANDOVER_LOG="$TMP/settings.log"
MODDIR="$TMP/mod" sh "$TMP/mod/runtime/asb_lpm.sh" normal
[ ! -e "$TMP/settings.log" ] || fail 'radio master OFF wrote mobile_data_always_on after profile transition'
[ ! -e "$TMP/state/lpm_base" ] || fail 'radio master OFF captured a modem baseline'

# Explicit master ON permits current LPM policy. Fast may warm context while awake; save wins.
printf 'radio_policy_enable=1\nnet_wifi_leave=weak\n' > "$TMP/mod/config/governor.conf"
MODDIR="$TMP/mod" sh "$TMP/mod/runtime/asb_lpm.sh" normal
tail -n 1 "$TMP/settings.log" | grep -x 'put mobile_data_always_on 1' >/dev/null || fail 'explicit radio master + fast handover did not warm mobile context'
MODDIR="$TMP/mod" sh "$TMP/mod/runtime/asb_lpm.sh" save
tail -n 1 "$TMP/settings.log" | grep -x 'put mobile_data_always_on 0' >/dev/null || fail 'save mode did not override fast handover'

# Turning the independent master OFF restores original Android baseline (mocked 0), removes LPM
# state and makes a later profile transition a no-op rather than a new implicit radio write.
printf 'radio_policy_enable=0\nnet_wifi_leave=1\nnet_wifi_leave=1\n' > "$TMP/mod/config/governor.conf"
MODDIR="$TMP/mod" sh "$TMP/mod/runtime/asb_lpm.sh" refresh
tail -n 1 "$TMP/settings.log" | grep -x 'put mobile_data_always_on 0' >/dev/null || fail 'radio master OFF did not restore captured Android baseline'
[ ! -e "$TMP/state/lpm_base" ] || fail 'radio master OFF retained LPM baseline state'
[ ! -e "$TMP/state/lpm_mode" ] || fail 'radio master OFF retained LPM mode state'
lines_before="$(wc -l < "$TMP/settings.log")"
MODDIR="$TMP/mod" sh "$TMP/mod/runtime/asb_lpm.sh" normal
[ "$(wc -l < "$TMP/settings.log")" -eq "$lines_before" ] || fail 'profile transition wrote radio setting with master OFF'

echo 'PASS: network handover and independent radio policy contract'
)

t_kernel_fixed_node_bindings_runtime() (
# dev34: Linux 6.12 migration batch is in debugfs and scheduler stats use sched_schedstats.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel fixed nodes: $*" >&2; exit 1; }
grep -Fq 'kernel_sched_nr_migrate) printf' "$K" || fail 'migration binding missing'
grep -Fq '${ASB_SCHED_NR_MIGRATE_NODE:-/sys/kernel/debug/sched/nr_migrate}' "$K" || fail 'migration default is not the Linux 6.12 debugfs node'
grep -Fq '${ASB_SCHED_STATS_NODE:-/proc/sys/kernel/sched_schedstats}' "$K" || fail 'stats default is not sched_schedstats'
_legacy="$(grep -nE '/proc/sys/kernel/(sched_nr_migrate|sched_stats)([^[:alnum:]_]|$)' \
  "$ROOT/service.sh" "$ROOT/post-fs-data.sh" "$ROOT/uninstall.sh" "$ROOT"/runtime/*.sh \
  "$ROOT/tools/asb_diag.sh" "$ROOT/tools/asb_device_info.sh" "$ROOT/system/bin/asbdiag" 2>/dev/null || true)"
[ -z "$_legacy" ] || fail "obsolete fixed node remains: $_legacy"
_direct="$(grep -RInE 'sysctlw kernel\.sched_schedstats|> */proc/sys/kernel/sched_schedstats' \
  "$ROOT/service.sh" "$ROOT/post-fs-data.sh" "$ROOT/uninstall.sh" "$ROOT"/runtime/*.sh "$ROOT"/profiles/*.sh 2>/dev/null || true)"
[ -z "$_direct" ] || fail "competing stats writer remains: $_direct"
[ "$(grep -c 'asb_kernel_controls.sh" apply kernel_sched_stats' "$ROOT/service.sh")" -eq 3 ] || fail 'boot/reinforce do not share the stats owner'
grep -Fq 'asb_kernel_controls.sh" restore' "$ROOT/uninstall.sh" || fail 'uninstall lost the bounded restore owner'
grep -Fq '_ss_node="$PROC/sys/kernel/sched_schedstats"' "$ROOT/tools/asb_device_info.sh" || fail 'device diagnostics use a different stats node'
grep -Fq 'if [ -r /proc/sys/kernel/sched_schedstats ]' "$ROOT/tools/asb_diag.sh" || fail 'standalone diagnostics use a different stats node'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'diagnostic copies diverged'
mkdir -p "$T/mod/config" "$T/state"
printf 'kernel_sched_nr_migrate=4\nkernel_sched_stats=stock\n' > "$T/mod/config/governor.conf"
printf '32\n' > "$T/nr"; printf '1\n' > "$T/stats"
run() {
  MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" \
    ASB_SCHED_NR_MIGRATE_NODE="$T/nr" ASB_SCHED_STATS_NODE="$T/stats" sh "$K" "$@"
}
# The preserved upgrade request 4 can now become effective; Stock stats must not write or own it.
out="$(run apply kernel_sched_nr_migrate; run apply kernel_sched_stats)"
printf '%s\n' "$out" | grep '^kernel_sched_nr_migrate|applied|4|4|32$' >/dev/null || fail "upgrade request did not apply: $out"
printf '%s\n' "$out" | grep '^kernel_sched_stats|stock_unowned|stock|unknown|none$' >/dev/null || fail "Stock stats was not inert: $out"
[ "$(cat "$T/nr")" = 4 ] && [ "$(cat "$T/stats")" = 1 ] || fail 'fixed-node apply wrote the wrong value'
[ "$(head -n 1 "$T/state/kernel_sched_nr_migrate.prev")" = 32 ] && [ ! -e "$T/state/kernel_sched_stats.prev" ] || fail 'upgrade baseline/stock ownership is wrong'
run apply kernel_sched_nr_migrate >/dev/null
[ "$(head -n 1 "$T/state/kernel_sched_nr_migrate.prev")" = 32 ] || fail 'repeat apply replaced the original migration baseline'
# A successful write with a different live value remains a failure and keeps restore evidence.
mkdir -p "$T/bin"; REAL_CAT="$(command -v cat)"
cat > "$T/bin/cat" <<'S'
#!/bin/sh
if [ -f "$CLAMP_FLAG" ] && [ "${1:-}" = "$CLAMP_NODE" ]; then printf '32\n'; exit 0; fi
exec "$REAL_CAT" "$@"
S
chmod +x "$T/bin/cat"; : > "$T/clamp"
set +e
out="$(PATH="$T/bin:$PATH" REAL_CAT="$REAL_CAT" CLAMP_FLAG="$T/clamp" CLAMP_NODE="$T/nr" run apply kernel_sched_nr_migrate 2>/dev/null)"
rc=$?
set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_sched_nr_migrate|readback_mismatch|4|32|32$' >/dev/null || fail "migration mismatch verdict: $out"
[ -f "$T/state/kernel_sched_nr_migrate.prev" ] || fail 'migration mismatch consumed baseline'
rm -f "$T/clamp"
printf 'kernel_sched_nr_migrate=stock\nkernel_sched_stats=stock\n' > "$T/mod/config/governor.conf"
out="$(run apply kernel_sched_nr_migrate)"
printf '%s\n' "$out" | grep '^kernel_sched_nr_migrate|restored|stock|32|none$' >/dev/null || fail "migration exact restore: $out"
[ "$(cat "$T/nr")" = 32 ] && [ ! -e "$T/state/kernel_sched_nr_migrate.prev" ] || fail 'migration restore left wrong value/state'
# Correct paths still report absence/access honestly rather than claiming success.
rm -f "$T/nr"; printf 'kernel_sched_nr_migrate=4\nkernel_sched_stats=stock\n' > "$T/mod/config/governor.conf"
out="$(run status kernel_sched_nr_migrate)"
printf '%s\n' "$out" | grep '^kernel_sched_nr_migrate|not_exposed|4|unknown|none$' >/dev/null || fail "missing debugfs status: $out"
set +e; out="$(run apply kernel_sched_nr_migrate 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ ! -e "$T/state/kernel_sched_nr_migrate.prev" ] || fail 'missing debugfs node created state or returned success'
chmod 444 "$T/stats"
out="$(run status kernel_sched_stats)"
printf '%s\n' "$out" | grep '^kernel_sched_stats|not_writable|stock|1|none$' >/dev/null || fail "read-only stats status: $out"
echo 'PASS kernel fixed nodes: debugfs/proc bindings, upgrade apply, inert Stock, stable baseline, mismatch, exact restore, honest access states and one owner'
)

t_kernel_sched_stats_runtime() (
# Runtime: opt-in sched_stats writes are guarded, idempotent and exactly reversible.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel sched_stats: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/mod/runtime"
cp "$ROOT/runtime/asb_kernel_controls.sh" "$T/mod/runtime/"
run() {
  printf 'kernel_sched_stats=%s\n' "$1" > "$T/mod/config/governor.conf"
  MODDIR="$T/mod" ASB_SCHED_STATS_NODE="$T/sched_stats" ASB_SCHED_STATS_PREV="$T/state/sched.prev" \
    sh "$ROOT/runtime/asb_kernel_controls.sh" apply kernel_sched_stats >/dev/null 2>&1 || true
}
printf '1\n' > "$T/sched_stats"
run off
[ "$(cat "$T/sched_stats")" = 0 ] || fail 'off did not write zero'
[ "$(head -n 1 "$T/state/sched.prev")" = 1 ] || fail 'original one was not captured'
run off
[ "$(head -n 1 "$T/state/sched.prev")" = 1 ] || fail 'repeat apply replaced the original baseline'
run stock
[ "$(cat "$T/sched_stats")" = 1 ] || fail 'stock did not restore original one'
[ ! -e "$T/state/sched.prev" ] || fail 'consumed baseline was not removed'
printf '0\n' > "$T/sched_stats"
run off; run stock
[ "$(cat "$T/sched_stats")" = 0 ] || fail 'original zero was not restored exactly'
run off
printf '9\n' > "$T/sched_stats"
run stock
[ "$(cat "$T/sched_stats")" = 0 ] || fail 'stock did not restore the captured pre-ASB value after an external change'
rm -f "$T/sched_stats"; printf '1\n' > "$T/state/sched.prev"
run off
[ "$(head -n 1 "$T/state/sched.prev")" = 1 ] || fail 'missing node destroyed evidence instead of leaving it for restore'
grep -Fq 'asb_kernel_controls.sh" restore' "$ROOT/uninstall.sh" || fail 'uninstall restore owner missing'
! grep -q '/proc/sys/kernel/sched_stats' "$ROOT/uninstall.sh" || fail 'legacy uninstall writer remains'
grep -Fq 'kernel_sched_stats = $(cfg kernel_sched_stats)' "$ROOT/tools/asb_diag.sh" || fail 'diagnostic live state missing'
grep -Fq '/proc/sys/kernel/sched_schedstats' "$ROOT/tools/asb_diag.sh" || fail 'diagnostic live path is obsolete'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'diagnostic copies diverged'
echo 'PASS kernel sched_stats: guarded opt-in, idempotent baseline, exact stock/uninstall restore'
)

t_kernel_controls_runtime() (
# Runtime: three standard-kernel controls are bounded, reversible and honestly reported.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel controls: $*" >&2; exit 1; }
mkdir -p "$T/mod/config"
printf 'mglru_mode=on\nkernel_timer_migration=off\nkernel_sched_nr_migrate=8\n' > "$T/mod/config/governor.conf"
printf '0x0001\n' > "$T/mglru"; printf '1\n' > "$T/timer"; printf '32\n' > "$T/nr"
run() {
  MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" \
    ASB_MGLRU_ENABLED_NODE="$T/mglru" ASB_TIMER_MIGRATION_NODE="$T/timer" \
    ASB_SCHED_NR_MIGRATE_NODE="$T/nr" sh "$K" "$@"
}
out="$(run apply)"
printf '%s\n' "$out" | grep '^mglru_mode|applied|on|7|0x0001$' >/dev/null || fail "MGLRU apply verdict: $out"
printf '%s\n' "$out" | grep '^kernel_timer_migration|applied|off|0|1$' >/dev/null || fail "timer apply verdict: $out"
printf '%s\n' "$out" | grep '^kernel_sched_nr_migrate|applied|8|8|32$' >/dev/null || fail "migration apply verdict: $out"
[ "$(cat "$T/mglru")" = 7 ] && [ "$(cat "$T/timer")" = 0 ] && [ "$(cat "$T/nr")" = 8 ] || fail 'allowlisted values were not written'
run apply >/dev/null
[ "$(head -n 1 "$T/state/mglru_mode.prev")" = 0x0001 ] || fail 'repeat apply replaced MGLRU baseline'
# The baseline filename is the full key, not a shortened display label.
[ -f "$T/state/kernel_timer_migration.prev" ] || fail 'timer baseline key path missing'
[ "$(head -n 1 "$T/state/kernel_timer_migration.prev")" = 1 ] || fail 'timer baseline changed'
[ "$(head -n 1 "$T/state/kernel_sched_nr_migrate.prev")" = 32 ] || fail 'migration baseline changed'
# Explicit Smart values are accepted only in Smart mode; a caller cannot turn manual off into 7.
printf 'mglru_mode=off\nkernel_timer_migration=off\nkernel_sched_nr_migrate=8\n' > "$T/mod/config/governor.conf"
run apply mglru_mode 7 >/dev/null
[ "$(cat "$T/mglru")" = 0 ] || fail 'manual off accepted a Smart override'
printf 'mglru_mode=smart\nkernel_timer_migration=off\nkernel_sched_nr_migrate=8\n' > "$T/mod/config/governor.conf"
run apply mglru_mode 7 >/dev/null
[ "$(cat "$T/mglru")" = 7 ] || fail 'Smart heavy request was not applied'
# dev48: lru_gen/enabled shows only the capabilities this hardware has. arm64 has no
# non-leaf PMD young bit (0x4), and a core without hardware access flags has no MM walk (0x2),
# so a 7 reads back 0x0003 or 0x0001. That is everything the kernel can keep, not a refusal:
# the dev47 owner's device logged a permanent readback_mismatch and the Smart tuner re-wrote 7
# on every heavy pass. A readback is accepted when it is a subset of the request that keeps the
# core bit; a dropped core bit or a bit that was not asked for is still a mismatch.
mkdir -p "$T/bin"
REAL_CAT="$(command -v cat)"
cat > "$T/bin/cat" <<'S'
#!/bin/sh
if [ -f "$CLAMP_FLAG" ] && [ "${1:-}" = "$CLAMP_NODE" ]; then printf '%s\n' "$(command -p cat "$CLAMP_FLAG")"; exit 0; fi
exec "$REAL_CAT" "$@"
S
chmod +x "$T/bin/cat"
clamped() { printf '%s\n' "$1" > "$T/clamp"; shift
  PATH="$T/bin:$PATH" REAL_CAT="$REAL_CAT" CLAMP_FLAG="$T/clamp" CLAMP_NODE="$T/mglru" run "$@" 2>/dev/null; }
set +e
out="$(clamped 0x0001 apply mglru_mode 7)"; rc=$?
set -e
[ "$rc" -eq 0 ] || fail "a hardware-limited MGLRU readback returned failure: $out"
printf '%s\n' "$out" | grep '^mglru_mode|applied|smart|0x0001|0x0001$' >/dev/null || fail "hardware-limited verdict wrong: $out"
out="$(clamped 0x0003 apply mglru_mode 7)"
printf '%s\n' "$out" | grep '^mglru_mode|applied|smart|0x0003|' >/dev/null || fail "arm64 0x0003 for 7 not accepted: $out"
set +e
out="$(clamped 0x0000 apply mglru_mode 7)"; rc=$?
set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^mglru_mode|readback_mismatch|smart|0x0000|' >/dev/null || fail "a dropped core bit was accepted: $out"
set +e
out="$(clamped 0x0003 apply mglru_mode 5)"; rc=$?
set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^mglru_mode|readback_mismatch|smart|0x0003|' >/dev/null || fail "a bit that was not requested was accepted: $out"
printf 'mglru_mode=on\nkernel_timer_migration=off\nkernel_sched_nr_migrate=8\n' > "$T/mod/config/governor.conf"
out="$(clamped 0x0003 apply mglru_mode)"
printf '%s\n' "$out" | grep '^mglru_mode|applied|on|0x0003|' >/dev/null || fail "mode on read back as a mismatch on an arm64 kernel: $out"
printf 'mglru_mode=smart\nkernel_timer_migration=off\nkernel_sched_nr_migrate=8\n' > "$T/mod/config/governor.conf"
[ -f "$T/state/mglru_mode.prev" ] || fail 'mismatch consumed restore evidence'
rm -f "$T/clamp"
# Stock restores the captured representation/value even after an external change.
printf '9\n' > "$T/nr"; printf 'mglru_mode=stock\nkernel_timer_migration=stock\nkernel_sched_nr_migrate=stock\n' > "$T/mod/config/governor.conf"
out="$(run apply)"
printf '%s\n' "$out" | grep '^mglru_mode|restored|stock|0x0001|none$' >/dev/null || fail "MGLRU restore verdict: $out"
[ "$(cat "$T/mglru")" = 0x0001 ] && [ "$(cat "$T/timer")" = 1 ] && [ "$(cat "$T/nr")" = 32 ] || fail 'exact baseline restore failed'
[ ! -e "$T/state/mglru_mode.prev" ] && [ ! -e "$T/state/kernel_timer_migration.prev" ] && [ ! -e "$T/state/kernel_sched_nr_migrate.prev" ] || fail 'verified restore retained state'
# A missing node keeps an existing baseline; malformed evidence blocks all writes.
printf '0x0001\n' > "$T/mglru"; printf 'mglru_mode=on\nkernel_timer_migration=off\nkernel_sched_nr_migrate=4\n' > "$T/mod/config/governor.conf"
run apply mglru_mode >/dev/null
rm -f "$T/mglru"
set +e; out="$(run apply mglru_mode 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ -f "$T/state/mglru_mode.prev" ] || fail 'missing node destroyed baseline'
printf '%s\n' "$out" | grep '^mglru_mode|not_exposed|' >/dev/null || fail "missing node verdict: $out"
printf '0x0001\n' > "$T/mglru"; printf 'garbage\n' > "$T/state/mglru_mode.prev"
set +e; out="$(run apply mglru_mode 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$(cat "$T/mglru")" = 0x0001 ] || fail 'invalid baseline permitted a write'
printf '%s\n' "$out" | grep '^mglru_mode|baseline_failed|' >/dev/null || fail "invalid baseline verdict: $out"
# Config writer has the same closed vocabulary, including upgrades where a key is initially absent.
mkdir -p "$T/cmod/config" "$T/cmod/runtime"
cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$T/cmod/config/"
cp "$ROOT/runtime/asb_config_safe.sh" "$T/cmod/runtime/"
set +e
MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set mglru_mode 3 >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -ne 0 ] || fail 'config writer accepted arbitrary MGLRU bitmask'
MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_sched_nr_migrate 16 >/dev/null
# One writer everywhere: no direct service/Smart writes can bypass the user's mode.
! grep -q 'sysctlw kernel.timer_migration' "$ROOT/service.sh" || fail 'direct timer writer remains'
! grep -q 'sysctlw kernel.sched_nr_migrate' "$ROOT/service.sh" || fail 'direct migration writer remains'
! grep -q 'writef /sys/kernel/mm/lru_gen/enabled' "$ROOT/runtime/smart_dynamic_tune.sh" || fail 'direct Smart MGLRU writer remains'
grep -Fq '[ "$(_cfg mglru_mode)" = smart ]' "$ROOT/runtime/smart_dynamic_tune.sh" || fail 'Smart MGLRU ownership guard missing'
grep -Fq 'asb_kernel_controls.sh" restore' "$ROOT/uninstall.sh" || fail 'uninstall does not restore controls'
grep -Fq 'asb_kernel_controls.sh" restore' "$ROOT/runtime/asb_stock_policy.sh" || fail 'Stock profile does not release controls'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'diagnostic copies diverged'
echo 'PASS kernel controls: allowlist, baseline, numeric readback, clamp rejection, Smart ownership, exact stock/uninstall restore'
)

t_kernel_scheduler_policy_controls_runtime() (
# dev33: two opt-in generic scheduler switches share the established bounded owner.
# Stock is the default; writes are fixed 0/1, reversible and verified against live readback.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL scheduler policy controls: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
printf '1\n' > "$T/autogroup"; printf '0\n' > "$T/child"
run() {
  if [ "$#" -eq 1 ]; then
    _rc=0
    MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_SCHED_AUTOGROUP_NODE="$T/autogroup" ASB_SCHED_CHILD_RUNS_FIRST_NODE="$T/child" sh "$K" "$1" kernel_sched_autogroup || _rc=1
    MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_SCHED_AUTOGROUP_NODE="$T/autogroup" ASB_SCHED_CHILD_RUNS_FIRST_NODE="$T/child" sh "$K" "$1" kernel_sched_child_runs_first || _rc=1
    return "$_rc"
  fi
  MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" \
    ASB_SCHED_AUTOGROUP_NODE="$T/autogroup" ASB_SCHED_CHILD_RUNS_FIRST_NODE="$T/child" \
    sh "$K" "$@"
}
mode() { printf 'kernel_sched_autogroup=%s\nkernel_sched_child_runs_first=%s\n' "$1" "$2" > "$T/mod/config/governor.conf"; }
# Defaults are genuinely inert: no baseline and no write when both controls are stock.
mode stock stock
out="$(run apply)"
printf '%s\n' "$out" | grep '^kernel_sched_autogroup|stock_unowned|stock|unknown|none$' >/dev/null || fail "stock autogroup: $out"
printf '%s\n' "$out" | grep '^kernel_sched_child_runs_first|stock_unowned|stock|unknown|none$' >/dev/null || fail "stock child-first: $out"
[ ! -d "$T/state" ] || [ -z "$(find "$T/state" -type f -print -quit)" ] || fail 'stock created restore evidence'
# Initial baselines survive a mode reversal and a repeated apply.
mode off on
out="$(run apply)"
printf '%s\n' "$out" | grep '^kernel_sched_autogroup|applied|off|0|1$' >/dev/null || fail "autogroup off: $out"
printf '%s\n' "$out" | grep '^kernel_sched_child_runs_first|applied|on|1|0$' >/dev/null || fail "child-first on: $out"
[ "$(cat "$T/autogroup")" = 0 ] && [ "$(cat "$T/child")" = 1 ] || fail 'requested scheduler values not written'
[ "$(head -n 1 "$T/state/kernel_sched_autogroup.prev")" = 1 ] || fail 'autogroup baseline not captured'
[ "$(head -n 1 "$T/state/kernel_sched_child_runs_first.prev")" = 0 ] || fail 'child-first baseline not captured'
mode on off
run apply >/dev/null
[ "$(head -n 1 "$T/state/kernel_sched_autogroup.prev")" = 1 ] && [ "$(head -n 1 "$T/state/kernel_sched_child_runs_first.prev")" = 0 ] || fail 'repeat apply replaced original baseline'
out="$(run status)"
printf '%s\n' "$out" | grep '^kernel_sched_autogroup|writable|on|1|1$' >/dev/null || fail "autogroup status: $out"
printf '%s\n' "$out" | grep '^kernel_sched_child_runs_first|writable|off|0|0$' >/dev/null || fail "child-first status: $out"
mode stock stock
out="$(run apply)"
printf '%s\n' "$out" | grep '^kernel_sched_autogroup|restored|stock|1|none$' >/dev/null || fail "autogroup restore: $out"
printf '%s\n' "$out" | grep '^kernel_sched_child_runs_first|restored|stock|0|none$' >/dev/null || fail "child-first restore: $out"
[ ! -e "$T/state/kernel_sched_autogroup.prev" ] && [ ! -e "$T/state/kernel_sched_child_runs_first.prev" ] || fail 'verified restore retained baselines'
# Missing, unreadable and read-only interfaces fail closed and do not capture/write a baseline.
rm -f "$T/autogroup"; mode off stock
set +e; out="$(run apply kernel_sched_autogroup 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_sched_autogroup|not_exposed|off|unknown|none$' >/dev/null || fail "missing autogroup: $out"
[ ! -e "$T/state/kernel_sched_autogroup.prev" ] || fail 'missing node created baseline'
printf '1\n' > "$T/autogroup"; chmod 000 "$T/autogroup"
set +e; out="$(run apply kernel_sched_autogroup 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_sched_autogroup|not_readable|off|unknown|none$' >/dev/null || fail "unreadable autogroup: $out"
chmod 444 "$T/autogroup"
out="$(run status kernel_sched_autogroup)"
printf '%s\n' "$out" | grep '^kernel_sched_autogroup|not_writable|off|1|none$' >/dev/null || fail "read-only status: $out"
set +e; out="$(run apply kernel_sched_autogroup 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_sched_autogroup|not_writable|off|unknown|none$' >/dev/null || fail "read-only apply: $out"
[ "$(cat "$T/autogroup")" = 1 ] && [ ! -e "$T/state/kernel_sched_autogroup.prev" ] || fail 'read-only node changed or captured baseline'
chmod 644 "$T/autogroup"
# A successful write syscall with different readback is a mismatch, and Stock can still restore.
printf '0\n' > "$T/autogroup"
mode on stock
mkdir -p "$T/bin"; REAL_CAT="$(command -v cat)"
cat > "$T/bin/cat" <<'S'
#!/bin/sh
if [ -f "$CLAMP_FLAG" ] && [ "${1:-}" = "$CLAMP_NODE" ]; then printf '0\n'; exit 0; fi
exec "$REAL_CAT" "$@"
S
chmod +x "$T/bin/cat"; : > "$T/clamp"
set +e
out="$(PATH="$T/bin:$PATH" REAL_CAT="$REAL_CAT" CLAMP_FLAG="$T/clamp" CLAMP_NODE="$T/autogroup" run apply kernel_sched_autogroup 2>/dev/null)"
rc=$?
set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_sched_autogroup|readback_mismatch|on|0|0$' >/dev/null || fail "mismatch verdict: $out"
[ -f "$T/state/kernel_sched_autogroup.prev" ] || fail 'mismatch consumed baseline'
rm -f "$T/clamp"; mode stock stock; run apply kernel_sched_autogroup >/dev/null
[ "$(cat "$T/autogroup")" = 0 ] && [ ! -e "$T/state/kernel_sched_autogroup.prev" ] || fail 'restore after mismatch failed'
# The safe config writer accepts only stock/off/on and preserves both keys across updates.
mkdir -p "$T/cmod/config" "$T/cmod/runtime"
cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$T/cmod/config/"
cp "$ROOT/runtime/asb_config_safe.sh" "$T/cmod/runtime/"
for key in kernel_sched_autogroup kernel_sched_child_runs_first; do
  for val in stock off on; do
    MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set "$key" "$val" >/dev/null
    grep -qx "$key=$val" "$T/cmod/config/governor.conf" || fail "safe writer lost $key=$val"
  done
  set +e
  MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set "$key" 2 >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "safe writer accepted $key=2"
  grep -qx "$key=stock" "$ROOT/config/governor.conf" || fail "$key default is not stock"
  grep -qx "$key=stock" "$ROOT/config/governor.conf.shipped" || fail "$key shipped default is not stock"
done
# Both opt-in switches must survive a reboot through the same bounded owner, in Smart and
# non-Smart profiles; a successful live WebUI write alone is not persistence evidence.
_kc_block="$(sed -n '/^_kc_helper=/,/^# --- MGLRU working-set protection/p' "$ROOT/runtime/asb_system_tweaks.sh")"
for key in mglru_mode kernel_timer_migration kernel_sched_nr_migrate kernel_sched_stats kernel_sched_autogroup kernel_sched_child_runs_first kernel_hrtimer_migration kernel_lpm_prediction kernel_usb_autosuspend kernel_rt_boost; do
  printf '%s\n' "$_kc_block" | grep -F "$key" >/dev/null || fail "$key not routed through profile/boot reapply"
done
printf '%s\n' "$_kc_block" | grep -F 'smart:smart) _kc_keys=' >/dev/null || fail 'Smart ownership branch missing'
printf '%s\n' "$_kc_block" | grep -F '*) _kc_keys="mglru_mode io_scheduler' >/dev/null || fail 'manual MGLRU/scheduler ownership branch missing'
grep -Fq 'sh "$MODDIR/runtime/asb_system_tweaks.sh" >/dev/null 2>&1' "$ROOT/service.sh" || fail 'post-boot system tweaks owner is not called'
_direct="$(grep -RInE '> */proc/sys/kernel/(sched_autogroup_enabled|sched_child_runs_first)|sysctlw kernel\.(sched_autogroup_enabled|sched_child_runs_first)' "$ROOT/service.sh" "$ROOT/post-fs-data.sh" "$ROOT/runtime" "$ROOT/profiles" "$ROOT/common" 2>/dev/null | grep -v 'runtime/asb_kernel_controls.sh' || true)"
[ -z "$_direct" ] || fail "competing direct scheduler writer: $_direct"
echo 'PASS scheduler policy controls: stock defaults, off/on, stable baselines, status/readback, exact restore, access/mismatch failures, safe config and single owner'
)

t_kernel_power_usb_controls_runtime() (
# dev41: Battery Auto requests two bounded low-power values; every other profile releases
# them exactly. USB autosuspend is independent, opt-in and supports the signed -1 value.
# dev57: the separate hrtimer switch follows Timer migration's Auto rule (0 only in
# Performance); a release under Auto reports the auto mode, not stock.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel power/USB controls: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
printf '1\n' > "$T/hrtimer"; printf '0\n' > "$T/lpm"; printf '%s\n' -1 > "$T/usb"
run() {
  MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" \
    ASB_HRTIMER_MIGRATION_NODE="$T/hrtimer" ASB_LPM_PREDICTION_NODE="$T/lpm" \
    ASB_TIMER_MIGRATION_NODE="$T/timer" ASB_USB_AUTOSUSPEND_NODE="$T/usb" sh "$K" "$@"
}
mode() { printf 'kernel_hrtimer_migration=%s\nkernel_lpm_prediction=%s\nkernel_usb_autosuspend=%s\n' "$1" "$2" "$3" > "$T/mod/config/governor.conf"; }
mode auto auto stock
out="$(run apply kernel_hrtimer_migration '' performance; run apply kernel_lpm_prediction '' battery)"
printf '%s\n' "$out" | grep '^kernel_hrtimer_migration|applied|auto|0|1$' >/dev/null || fail "Performance hrtimer Auto: $out"
printf '%s\n' "$out" | grep '^kernel_lpm_prediction|applied|auto|1|0$' >/dev/null || fail "Battery LPM Auto: $out"
[ "$(cat "$T/hrtimer")" = 0 ] && [ "$(cat "$T/lpm")" = 1 ] && [ "$(cat "$T/usb")" = -1 ] || fail 'Auto wrote an unintended value'
run apply kernel_hrtimer_migration '' performance >/dev/null; run apply kernel_lpm_prediction '' battery >/dev/null
[ "$(head -n 1 "$T/state/kernel_hrtimer_migration.prev")" = 1 ] && [ "$(head -n 1 "$T/state/kernel_lpm_prediction.prev")" = 0 ] || fail 'repeat Auto apply replaced a baseline'
out="$(run apply kernel_hrtimer_migration '' battery; run apply kernel_lpm_prediction '' balanced)"
printf '%s\n' "$out" | grep '^kernel_hrtimer_migration|restored|auto|1|none$' >/dev/null || fail "non-Performance hrtimer release: $out"
printf '%s\n' "$out" | grep '^kernel_lpm_prediction|restored|auto|0|none$' >/dev/null || fail "non-Battery LPM release: $out"
[ ! -e "$T/state/kernel_hrtimer_migration.prev" ] && [ ! -e "$T/state/kernel_lpm_prediction.prev" ] || fail 'Auto release retained ownership'
out="$(run apply kernel_hrtimer_migration '' battery; run apply kernel_lpm_prediction '' balanced)"
printf '%s\n' "$out" | grep 'stock_unowned|auto' >/dev/null || fail "unowned Auto was not inert: $out"
# Manual values override Auto/profile policy, while Stock still returns to the original values.
mode off on stock
run apply kernel_hrtimer_migration '' performance >/dev/null; run apply kernel_lpm_prediction '' performance >/dev/null
[ "$(cat "$T/hrtimer")" = 0 ] && [ "$(cat "$T/lpm")" = 1 ] || fail 'manual override ignored the requested values'
mode stock stock stock
run apply kernel_hrtimer_migration >/dev/null; run apply kernel_lpm_prediction >/dev/null
[ "$(cat "$T/hrtimer")" = 1 ] && [ "$(cat "$T/lpm")" = 0 ] || fail 'manual Stock did not restore exactly'
# Upstream Linux 6.12 has no independent hrtimer_migration sysctl. When the vendor
# node is absent, the general timer migration control owns the mechanism: report
# coverage, never create a second baseline and never write the general node again.
printf '1\n' > "$T/timer"; mv "$T/hrtimer" "$T/hrtimer.vendor"
mode auto auto stock
out="$(run apply kernel_hrtimer_migration '' battery; run status kernel_hrtimer_migration)"
printf '%s\n' "$out" | grep '^kernel_hrtimer_migration|covered_by_timer_migration|auto|1|none$' >/dev/null || fail "covered HR timer Auto/status: $out"
[ "$(cat "$T/timer")" = 1 ] && [ ! -e "$T/state/kernel_hrtimer_migration.prev" ] || fail 'covered HR timer wrote or captured a baseline'
mode off auto stock
out="$(run apply kernel_hrtimer_migration '' performance)"
printf '%s\n' "$out" | grep '^kernel_hrtimer_migration|covered_by_timer_migration|off|1|none$' >/dev/null || fail "covered HR timer manual Off: $out"
mode stock stock stock
out="$(run apply kernel_hrtimer_migration; run restore kernel_hrtimer_migration)"
printf '%s\n' "$out" | grep '^kernel_hrtimer_migration|covered_by_timer_migration|stock|1|none$' >/dev/null || fail "covered HR timer Stock/restore: $out"
[ "$(cat "$T/timer")" = 1 ] && [ ! -e "$T/state/kernel_hrtimer_migration.prev" ] || fail 'covered HR timer Stock changed ownership'
rm -f "$T/timer"; mode auto auto stock
set +e; out="$(run apply kernel_hrtimer_migration '' battery 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_hrtimer_migration|not_exposed|auto|unknown|none$' >/dev/null || fail "HR timer without either interface: $out"
mv "$T/hrtimer.vendor" "$T/hrtimer"; mode stock stock stock
# USB is inert by default; on=2, off=-1, repeated apply keeps the captured -1.
mode auto auto on
out="$(run apply kernel_usb_autosuspend)"
printf '%s\n' "$out" | grep '^kernel_usb_autosuspend|applied|on|2|-1$' >/dev/null || fail "USB on: $out"
[ "$(head -n 1 "$T/state/kernel_usb_autosuspend.prev")" = -1 ] || fail 'USB baseline lost its sign'
mode auto auto off
out="$(run apply kernel_usb_autosuspend; run apply kernel_usb_autosuspend)"
printf '%s\n' "$out" | grep '^kernel_usb_autosuspend|applied|off|-1|-1$' >/dev/null || fail "USB off/readback: $out"
[ "$(head -n 1 "$T/state/kernel_usb_autosuspend.prev")" = -1 ] || fail 'USB repeat apply replaced baseline'
out="$(run status kernel_usb_autosuspend)"
printf '%s\n' "$out" | grep '^kernel_usb_autosuspend|writable|off|-1|-1$' >/dev/null || fail "signed USB status: $out"
mode auto auto stock
out="$(run apply kernel_usb_autosuspend)"
printf '%s\n' "$out" | grep '^kernel_usb_autosuspend|restored|stock|-1|none$' >/dev/null || fail "USB exact restore: $out"
[ ! -e "$T/state/kernel_usb_autosuspend.prev" ] || fail 'USB restore retained ownership'
# Missing/read-only nodes fail closed. A kernel clamp is a mismatch, never a success.
mode auto auto on
rm -f "$T/usb"
set +e; out="$(run apply kernel_usb_autosuspend 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_usb_autosuspend|not_exposed|on|unknown|none$' >/dev/null || fail "missing USB node: $out"
printf '2\n' > "$T/usb"; chmod 444 "$T/usb"
set +e; out="$(run apply kernel_usb_autosuspend 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_usb_autosuspend|not_writable|on|unknown|none$' >/dev/null || fail "read-only USB node: $out"
chmod 644 "$T/usb"; mkdir -p "$T/bin"; REAL_CAT="$(command -v cat)"
cat > "$T/bin/cat" <<'S'
#!/bin/sh
if [ -f "$CLAMP_FLAG" ] && [ "${1:-}" = "$CLAMP_NODE" ]; then printf '%s\n' -1; exit 0; fi
exec "$REAL_CAT" "$@"
S
chmod +x "$T/bin/cat"; : > "$T/clamp"
set +e
out="$(PATH="$T/bin:$PATH" REAL_CAT="$REAL_CAT" CLAMP_FLAG="$T/clamp" CLAMP_NODE="$T/usb" run apply kernel_usb_autosuspend 2>/dev/null)"; rc=$?
set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_usb_autosuspend|readback_mismatch|on|-1|-1$' >/dev/null || fail "USB clamp verdict: $out"
rm -f "$T/clamp"; mode auto auto stock; run apply kernel_usb_autosuspend >/dev/null
[ "$(cat "$T/usb")" = -1 ] && [ ! -e "$T/state/kernel_usb_autosuspend.prev" ] || fail 'USB restore after mismatch failed'
# Safe config has the exact public vocabularies and preserves both shipped defaults.
mkdir -p "$T/cmod/config" "$T/cmod/runtime"
cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$T/cmod/config/"
cp "$ROOT/runtime/asb_config_safe.sh" "$T/cmod/runtime/"
for key in kernel_hrtimer_migration kernel_lpm_prediction; do
  for val in stock auto off on; do
    MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set "$key" "$val" >/dev/null
    grep -qx "$key=$val" "$T/cmod/config/governor.conf" || fail "safe writer lost $key=$val"
  done
  set +e; MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set "$key" 2 >/dev/null 2>&1; rc=$?; set -e
  [ "$rc" -ne 0 ] || fail "safe writer accepted $key=2"
  grep -qx "$key=auto" "$ROOT/config/governor.conf" || fail "$key default is not auto"
done
for val in stock off on; do
  MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_usb_autosuspend "$val" >/dev/null
  grep -qx "kernel_usb_autosuspend=$val" "$T/cmod/config/governor.conf" || fail "safe writer lost USB $val"
done
set +e; MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_usb_autosuspend -1 >/dev/null 2>&1; rc=$?; set -e
[ "$rc" -ne 0 ] || fail 'safe writer accepted a raw USB value instead of a mode'
grep -qx 'kernel_usb_autosuspend=stock' "$ROOT/config/governor.conf" || fail 'USB default is not stock'
for key in kernel_hrtimer_migration kernel_lpm_prediction kernel_usb_autosuspend; do
  [ "$(grep -c "asb_kernel_controls.sh\" apply $key" "$ROOT/service.sh")" -eq 3 ] || fail "$key missing from apply/reinforcement"
done
_direct="$(grep -RInE '> */proc/sys/kernel/hrtimer_migration|> */sys/module/(lpm_levels/parameters/lpm_prediction|usbcore/parameters/autosuspend)' "$ROOT/service.sh" "$ROOT/post-fs-data.sh" "$ROOT/runtime" "$ROOT/profiles" "$ROOT/common" 2>/dev/null | grep -v 'runtime/asb_kernel_controls.sh' || true)"
[ -z "$_direct" ] || fail "competing direct writer: $_direct"
echo 'PASS kernel power/USB controls: Battery Auto, exact profile release, manual override, signed USB values, stable baselines, failure states, safe config and one owner'
)

t_kernel_lpm_qcom_prediction_dev56() (
# dev56: Snapdragon kernels with the qcom-cpu-lpm cpuidle governor have no lpm_levels
# lpm_prediction switch, but the governor exposes the same choice inverted as
# /sys/devices/system/cpu/qcom_lpm/parameters/prediction_disabled (same file on the 5.15 and
# 6.6 vendor trees). The card now drives that node; status, readback and the baseline are
# reported in the card's own terms (1 = prediction on), and Stock writes back the raw value.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL qcom LPM prediction: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state" "$T/qcom"
N="$T/qcom/prediction_disabled"
printf '0\n' > "$N"
run() { MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_KC_KERNEL_ID=k1 ASB_LPM_LEVELS_NODE="$T/absent" ASB_QCOM_LPM_PREDICTION_NODE="$N" sh "$K" "$@"; }
cfg() { printf 'kernel_lpm_prediction=%s\n' "$1" > "$T/mod/config/governor.conf"; }
cfg stock
out="$(run status kernel_lpm_prediction)"
[ "$out" = 'kernel_lpm_prediction|writable|stock|1|none' ] || fail "status in card terms: $out"
cfg off
out="$(run apply kernel_lpm_prediction '' balanced)"
[ "$out" = 'kernel_lpm_prediction|applied|off|0|1' ] || fail "Off: $out"
[ "$(cat "$N")" = 1 ] && [ "$(head -n 1 "$T/state/kernel_lpm_prediction.prev")" = 0 ] || fail 'Off must write prediction_disabled=1 and keep the raw baseline'
cfg on
out="$(run apply kernel_lpm_prediction '' balanced)"
[ "$out" = 'kernel_lpm_prediction|applied|on|1|1' ] && [ "$(cat "$N")" = 0 ] || fail "On: $out / $(cat "$N")"
cfg auto
out="$(run apply kernel_lpm_prediction '' battery)"
[ "$out" = 'kernel_lpm_prediction|applied|auto|1|1' ] && [ "$(cat "$N")" = 0 ] || fail "Battery Auto: $out"
cfg off; run apply kernel_lpm_prediction '' balanced >/dev/null
cfg stock
out="$(run apply kernel_lpm_prediction)"
[ "$out" = 'kernel_lpm_prediction|restored|stock|1|none' ] && [ "$(cat "$N")" = 0 ] || fail "Stock restore: $out / $(cat "$N")"
[ ! -e "$T/state/kernel_lpm_prediction.prev" ] || fail 'baseline kept after restore'
printf '1\n' > "$T/levels"
out="$(MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_LPM_LEVELS_NODE="$T/levels" ASB_QCOM_LPM_PREDICTION_NODE="$N" sh "$K" status kernel_lpm_prediction)"
[ "$out" = 'kernel_lpm_prediction|writable|stock|1|none' ] || fail "lpm_levels must win when present: $out"
printf '0\n' > "$T/levels"
out="$(MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_LPM_LEVELS_NODE="$T/levels" ASB_QCOM_LPM_PREDICTION_NODE="$N" sh "$K" status kernel_lpm_prediction)"
[ "$out" = 'kernel_lpm_prediction|writable|stock|0|none' ] || fail "lpm_levels is not inverted: $out"
rm -f "$N"
out="$(run status kernel_lpm_prediction)"
[ "$out" = 'kernel_lpm_prediction|not_exposed|stock|unknown|none' ] || fail "absent governor node: $out"
grep -q '/sys/devices/system/cpu/qcom_lpm/parameters/prediction_disabled' "$K" || fail 'default qcom node path'
grep -q 'qcom_lpm/parameters' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag does not list the governor parameters'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
echo 'PASS qcom LPM prediction: qcom-cpu-lpm prediction_disabled driven inverted, card-terms status/readback/baseline, exact Stock restore, lpm_levels preferred, honest absence'
)

t_kernel_nr_migrate_debugfs_runtime() (
# dev49, from the owner's export: his kernel is built with CONFIG_DEBUG_FS=y and
# CONFIG_SCHED_DEBUG=y, yet "Scheduler migration batch" read "not exposed" - Android does not
# mount debugfs on user builds, so /sys/kernel/debug/sched/nr_migrate is never there. The
# owner now mounts debugfs on a private root-only directory for the one read or write and
# unmounts it at once (the value stays in the kernel); no debugfs is left mounted, no
# /proc/sys node is guessed, and a kernel without debugfs or without the node stays
# not_exposed with nothing written.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel nr_migrate debugfs: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/kernel"
printf '32\n' > "$T/kernel/nr"
printf 'nodev\tsysfs\nnodev\tdebugfs\nnodev\ttracefs\n' > "$T/fs"
cat > "$T/bin/mount" <<'S'
#!/bin/sh
echo "mount $*" >> "$LOG"
[ -f "$LOG.nomount" ] && exit 32
[ "$1 $2 $3" = "-t debugfs debugfs" ] || exit 1
mkdir -p "$4/sched" && [ -f "$KNR" ] && cp "$KNR" "$4/sched/nr_migrate"
exit 0
S
cat > "$T/bin/umount" <<'S'
#!/bin/sh
echo "umount $*" >> "$LOG"
[ -f "$1/sched/nr_migrate" ] && cp "$1/sched/nr_migrate" "$KNR"
rm -rf "$1/sched"
exit 0
S
chmod 0755 "$T/bin/"*
run() {
  PATH="$T/bin:$PATH" LOG="$T/log" KNR="$T/kernel/nr" MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" \
    ASB_KC_FILESYSTEMS="$T/fs" ASB_KC_DEBUGFS_MP="$T/mp" ASB_KC_DEBUGFS_DEFAULT="$T/absent" sh "$K" "$@"
}
printf 'kernel_sched_nr_migrate=8\n' > "$T/mod/config/governor.conf"
out="$(run status kernel_sched_nr_migrate)"
[ "$out" = 'kernel_sched_nr_migrate|writable|8|32|none' ] || fail "status through the private mount: $out"
[ ! -e "$T/mp" ] || fail 'status left the private debugfs mount point'
out="$(run apply kernel_sched_nr_migrate)"
[ "$out" = 'kernel_sched_nr_migrate|applied|8|8|32' ] || fail "apply through the private mount: $out"
[ "$(cat "$T/kernel/nr")" = 8 ] && [ "$(head -n 1 "$T/state/kernel_sched_nr_migrate.prev")" = 32 ] || fail 'value or baseline wrong'
[ ! -e "$T/mp" ] || fail 'apply left debugfs mounted'
[ "$(grep -c '^mount -t debugfs debugfs ' "$T/log")" = "$(grep -c '^umount ' "$T/log")" ] || fail "mounts and unmounts do not pair: $(cat "$T/log")"
out="$(run apply || true)"
printf '%s\n' "$out" | grep -x 'kernel_sched_nr_migrate|applied|8|8|32' >/dev/null || fail "the batch apply did not reach the node: $out"
[ "$(grep -c '^mount ' "$T/log")" = 3 ] || fail "debugfs was mounted for a key that does not need it: $(cat "$T/log")"
printf 'kernel_sched_nr_migrate=stock\n' > "$T/mod/config/governor.conf"
out="$(run apply kernel_sched_nr_migrate)"
[ "$out" = 'kernel_sched_nr_migrate|restored|stock|32|none' ] && [ "$(cat "$T/kernel/nr")" = 32 ] || fail "stock restore through the private mount: $out"
out="$(run restore || true)"; printf '%s\n' "$out" | grep '^kernel_sched_nr_migrate|stock_unowned|' >/dev/null || fail "restore-all: $out"
rm -f "$T/kernel/nr"; : > "$T/log"; printf 'kernel_sched_nr_migrate=4\n' > "$T/mod/config/governor.conf"
set +e; out="$(run apply kernel_sched_nr_migrate)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_sched_nr_migrate|not_exposed|4|unknown|none' ] || fail "debugfs without the node (no SCHED_DEBUG): $out"
[ ! -e "$T/mp" ] && [ ! -e "$T/state/kernel_sched_nr_migrate.prev" ] || fail 'a kernel without the node kept a mount or a baseline'
printf '32\n' > "$T/kernel/nr"; touch "$T/log.nomount"; : > "$T/log"
out="$(run status kernel_sched_nr_migrate)"
[ "$out" = 'kernel_sched_nr_migrate|not_exposed|4|unknown|none' ] && [ ! -e "$T/mp" ] || fail "a refused mount: $out"
rm -f "$T/log.nomount"; printf 'nodev\tsysfs\n' > "$T/fs"; : > "$T/log"
out="$(run status kernel_sched_nr_migrate)"
[ "$out" = 'kernel_sched_nr_migrate|not_exposed|4|unknown|none' ] && [ ! -s "$T/log" ] || fail "mounted without debugfs support: $out $(cat "$T/log")"
printf 'nodev\tdebugfs\n' > "$T/fs"; mkdir -p "$T/ready"; printf '16\n' > "$T/ready/nr"; : > "$T/log"
out="$(PATH="$T/bin:$PATH" LOG="$T/log" MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_KC_FILESYSTEMS="$T/fs" \
  ASB_KC_DEBUGFS_MP="$T/mp" ASB_KC_DEBUGFS_DEFAULT="$T/ready/nr" ASB_SCHED_NR_MIGRATE_NODE="$T/ready/nr" sh "$K" status kernel_sched_nr_migrate)"
[ "$out" = 'kernel_sched_nr_migrate|writable|4|16|none' ] && [ ! -s "$T/log" ] || fail "an already mounted debugfs was mounted again: $out"
! grep -q '^[[:space:]]*#' <(tail -n +2 "$K") || fail 'comment lines in module shell code'
echo "PASS kernel nr_migrate debugfs: private mount only for nr_migrate and only for one read/write, always unmounted, exact baseline/restore, honest not_exposed without debugfs, the node or a mount"
)

t_governor_sustained_reason_dev49() (
# dev49, from the owner's log: "enter_sustained: other actual_t=63degC (thresh=54)". The
# floor test compared the die temperature with the global threshold while the line printed
# the profile's; one profile threshold now feeds both, so a reading above the printed
# threshold can no longer be labelled "other".
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL governor sustained reason: $*" >&2; exit 1; }
b="$(sed -n '/const int _sus_thresh = asb_config_profile_sustained_temp_enter(&g_asb_cfg, fsm.profile_idx);/,/fsm.perf_hot_guard_active);/p' "$G")"
[ -n "$b" ] || fail 'the profile threshold is not computed once for the reason'
printf '%s\n' "$b" | grep '(metrics.therm.cpu_max_c >= _sus_thresh)' >/dev/null || fail 'the floor test does not use the profile threshold'
printf '%s\n' "$b" | grep 'g_asb_cfg.sustained_temp_enter' >/dev/null && fail 'the global threshold is still used for the reason'
printf '%s\n' "$b" | grep '^ *_sus_thresh,$' >/dev/null || fail 'the printed threshold is not the one tested'
echo "PASS governor sustained reason: one profile threshold feeds both the reason and the printed thresh"
)

t_kernel_controls_single_owner_runtime() (
# dev27. Three gaps in the dev24 single-owner contract:
#  - service.sh apply_vm still ran `echo 7 > /sys/kernel/mm/lru_gen/enabled` at boot, on
#    every profile apply and on the 5-minute reinforce. It undid mglru_mode=off/stock, fought
#    Smart's 5, and ran BEFORE asb_system_tweaks at boot, so the helper's "pre-ASB" baseline
#    was ASB's own 7 on kernels that keep it. apply_vm now routes through the helper and
#    leaves Smart+smart to the tuner; asb_system_tweaks does the same.
#  - fix138 (an OP15 node reads 0x0001 whatever is asked) was lost: the tuner re-wrote the
#    node and spawned the helper on every run. The per-boot readback memo is back.
#  - Smart without an explicit request now asks for 7, the value every non-Smart profile
#    had before dev24, instead of silently changing manual profiles to 5.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel controls single owner: $*" >&2; exit 1; }
_direct="$(grep -n '> */sys/kernel/mm/lru_gen/enabled' "$ROOT/service.sh" "$ROOT"/runtime/*.sh 2>/dev/null | grep -v 'asb_kernel_controls.sh' || true)"
[ -z "$_direct" ] || fail "a direct MGLRU writer bypasses the helper: $_direct"
grep -Fq 'smart:smart|:smart) : ;;' "$ROOT/service.sh" || fail 'apply_vm does not leave Smart+smart to the tuner'
grep -Fq 'asb_kernel_controls.sh" apply mglru_mode >/dev/null' "$ROOT/service.sh" || fail 'apply_vm does not route MGLRU through the helper'
grep -Fq 'smart:smart) _kc_keys=' "$ROOT/runtime/asb_system_tweaks.sh" || fail 'system tweaks stomp on the Smart tuner'
grep -Fq '*) _kc_keys="mglru_mode io_scheduler' "$ROOT/runtime/asb_system_tweaks.sh" || fail 'manual MGLRU is not applied by system tweaks'
! grep -q '^[[:space:]]*#' <(tail -n +2 "$ROOT/runtime/asb_kernel_controls.sh") || fail 'comment lines in the helper'
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/state" "$T/memo"
cp "$ROOT/runtime/asb_kernel_controls.sh" "$T/mod/runtime/"
printf 'mglru_mode=smart\n' > "$T/mod/config/governor.conf"
printf '0x0000\n' > "$T/node"
out="$(MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_MGLRU_ENABLED_NODE="$T/node" sh "$T/mod/runtime/asb_kernel_controls.sh" apply mglru_mode)"
printf '%s\n' "$out" | grep '^mglru_mode|applied|smart|7|0x0000$' >/dev/null || fail "Smart without a request is not 7: $out"
sed -n '/^if \[ "\$MODE" != manual \] && \[ "\$(_cfg mglru_mode)" = smart \]; then$/,/^fi$/p' "$ROOT/runtime/smart_dynamic_tune.sh" > "$T/block.sh"
[ "$(wc -l < "$T/block.sh")" -ge 8 ] || fail 'Smart MGLRU block not found'
cat > "$T/mod/runtime/asb_kernel_controls.sh" <<'S'
#!/bin/sh
echo "$*" >> "$KC_LOG"
printf '0x0001\n' > "$ASB_MGLRU_ENABLED_NODE"
printf 'mglru_mode|readback_mismatch|smart|0x0001|0x0000\n'
S
tune() {
  ( MODE=smart HINT="$1" MODDIR="$T/mod" ASB_CONF="$T/mod/config/governor.conf" \
    ASB_MGLRU_ENABLED_NODE="$T/node" ASB_MGLRU_MEMO_DIR="$T/memo" KC_LOG="$T/kc.log"
    export MODDIR ASB_CONF ASB_MGLRU_ENABLED_NODE KC_LOG
    _cfg() { grep -E "^[[:space:]]*$1=" "$ASB_CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'; }
    . "$T/block.sh" )
}
: > "$T/kc.log"
tune 1; tune 1; tune 1
[ "$(grep -c . "$T/kc.log")" -eq 1 ] || fail "a clamped node was rewritten on every run: $(cat "$T/kc.log")"
grep -qx 'apply mglru_mode 5' "$T/kc.log" || fail "idle request not 5: $(cat "$T/kc.log")"
tune 4; tune 4
[ "$(grep -c . "$T/kc.log")" -eq 2 ] && grep -qx 'apply mglru_mode 7' "$T/kc.log" || fail "heavy request handling wrong: $(cat "$T/kc.log")"
printf '0x0000\n' > "$T/node"
tune 1
[ "$(grep -c . "$T/kc.log")" -eq 3 ] || fail 'an external change was not corrected'
printf 'mglru_mode=off\n' > "$T/mod/config/governor.conf"
printf '0x0000\n' > "$T/node"
tune 4
[ "$(grep -c . "$T/kc.log")" -eq 3 ] || fail 'the tuner touched a manual MGLRU mode'
echo 'PASS kernel controls single owner: no direct MGLRU writer, apply_vm/tweaks leave Smart to the tuner, clamped node not rewritten per run, Smart default 7'
)

t_kernel_controls_transient_retry_runtime() (
# A failed first write must not poison the per-boot memo and suppress the retry.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL MGLRU transient retry: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/memo"
printf 'mglru_mode=smart\n' > "$T/mod/config/governor.conf"
printf '0x0000\n' > "$T/node"
sed -n '/^if \[ "\$MODE" != manual \] && \[ "\$(_cfg mglru_mode)" = smart \]; then$/,/^fi$/p' "$ROOT/runtime/smart_dynamic_tune.sh" > "$T/block.sh"
cat > "$T/mod/runtime/asb_kernel_controls.sh" <<'S'
#!/bin/sh
echo "$*" >> "$KC_LOG"
if [ ! -f "$KC_FAILED_ONCE" ]; then
  : > "$KC_FAILED_ONCE"
  printf 'mglru_mode|write_failed|smart|0x0000|0x0000\n'
  exit 1
fi
printf '5\n' > "$ASB_MGLRU_ENABLED_NODE"
printf 'mglru_mode|applied|smart|5|0x0000\n'
S
: > "$T/kc.log"
tune() {
  ( MODE=smart HINT=1 MODDIR="$T/mod" ASB_CONF="$T/mod/config/governor.conf"
    ASB_MGLRU_ENABLED_NODE="$T/node" ASB_MGLRU_MEMO_DIR="$T/memo"
    KC_LOG="$T/kc.log" KC_FAILED_ONCE="$T/failed-once"
    export MODDIR ASB_CONF ASB_MGLRU_ENABLED_NODE KC_LOG KC_FAILED_ONCE
    _cfg() { grep -E "^[[:space:]]*$1=" "$ASB_CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'; }
    . "$T/block.sh" )
}
tune
[ "$(cat "$T/node")" = 0x0000 ] && [ ! -e "$T/memo/lru_gen_took_5" ] || fail 'failure was memoized'
tune
[ "$(cat "$T/node")" = 5 ] && [ "$(cat "$T/memo/lru_gen_took_5")" = 5 ] || fail 'the retry did not apply and memoize 5'
tune
[ "$(grep -c . "$T/kc.log")" -eq 2 ] || fail "a stable success was not memoized: $(cat "$T/kc.log")"
echo 'PASS MGLRU transient retry: write_failed is not memoized, the second pass applies 5, the third is a no-op'
)

t_wakeup_blocker_runtime() (
# Emulate the bounded kernel command node while running the production shell owner.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/runtime/asb_wakeup_blocker.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL wakeup blocker: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/mod/runtime"
cp "$W" "$T/mod/runtime/"
: > "$T/mod/config/wakeup_blocklist.conf"
: > "$T/node"; : > "$T/state"; printf '0\n' > "$T/events"
cat > "$T/env.sh" <<'S'
printf() {
  if [ "${1:-}" = 'clear\n' ]; then
    : > "$WB_STATE"
    [ -n "${WB_CLEARS:-}" ] && command printf 'clear\n' >> "$WB_CLEARS"
    return 0
  fi
  case "${1:-}" in
    'add %s\n')
      if [ -n "${WB_FAIL_ON:-}" ] && [ "$2" = "$WB_FAIL_ON" ]; then return 1; fi
      command printf '%s\n' "$2" >> "$WB_STATE"
      return 0
      ;;
  esac
  command printf "$@"
}
cmp() {
  if [ "${3:-}" = "$ASB_WAKEUP_BLOCKLIST_NODE" ]; then
    command cmp -s "$2" "$WB_STATE"
  else
    command cmp "$@"
  fi
}
cat() {
  if [ "${1:-}" = "$ASB_WAKEUP_BLOCKLIST_NODE" ]; then
    command cat "$WB_STATE"
  else
    command cat "$@"
  fi
}
S
run() {
  BASH_ENV="$T/env.sh" WB_STATE="$T/state" WB_FAIL_ON="${WB_FAIL_ON:-}" WB_CLEARS="$T/clears" \
    MODDIR="$T/mod" ASB_WAKEUP_BLOCKLIST_NODE="$T/node" \
    ASB_WAKEUP_POLICY="$T/mod/config/wakeup_blocklist.conf" \
    ASB_WAKEUP_SLEEP_POLICY="$T/mod/config/wakeup_blocklist_sleep.conf" \
    ASB_WAKEUP_MODE_STATE="$T/mode_state" ASB_WAKEUP_SNAPSHOT="$T/snapshot" \
    ASB_WAKEUP_EVENTS_NODE="$T/events" bash "$W" "$@"
}
out="$(run apply)"
[ "$out" = 'wakeup_blocker|applied|0|unknown' ] && [ ! -s "$T/state" ] || fail "empty default apply: $out"
# dev48 (audit F2): an empty policy on an already empty kernel list writes nothing at boot.
[ ! -s "$T/clears" ] || fail 'an empty policy wrote clear to an already empty kernel list'
printf 'stale_rule\n' > "$T/state"
out="$(run apply)"
[ "$out" = 'wakeup_blocker|applied|0|unknown' ] && [ ! -s "$T/state" ] && [ -s "$T/clears" ] || fail "an empty policy left a live rule in place: $out"
: > "$T/clears"
printf 'wlan_wow_wl\nNETLINK\n' > "$T/mod/config/wakeup_blocklist.conf"
out="$(run apply)"
[ "$out" = 'wakeup_blocker|applied|2|unknown' ] || fail "apply verdict: $out"
printf 'wlan_wow_wl\nNETLINK\n' > "$T/expected"
cmp -s "$T/state" "$T/expected" || fail 'exact names were not applied in order'
printf 'wlan_wow_wl\nwlan_wow_wl\nNETLINK\n' > "$T/mod/config/wakeup_blocklist.conf"
out="$(run apply)"; [ "$out" = 'wakeup_blocker|applied|2|unknown' ] || fail 'duplicates were not bounded'
out="$(run set NETLINK wlan_wow_wl NETLINK)"
[ "$out" = 'wakeup_blocker|applied|2|unknown' ] || fail "bounded policy update failed: $out"
printf 'NETLINK\nwlan_wow_wl\n' > "$T/expected"
cmp -s "$T/mod/config/wakeup_blocklist.conf" "$T/expected" || fail 'policy update was not saved and deduplicated'
printf 'A|NETLINK\nA|wlan_wow_wl\n' > "$T/expected_snapshot"
cmp -s "$T/snapshot" "$T/expected_snapshot" || fail 'saved policy snapshot is incomplete'
out="$(run status)"
printf '%s\n' "$out" | grep 'node=writable|policy=ready|' >/dev/null && printf '%s\n' "$out" | grep 'saved_count=2|' >/dev/null && printf '%s\n' "$out" | grep 'current_count=2|' >/dev/null || fail "status lacks saved/live counts: $out"
[ "$(printf '%s\n' "$out" | grep -c '^wakeup_rule|saved|')" -eq 2 ] || fail 'saved policy readback missing'
[ "$(printf '%s\n' "$out" | grep -c '^wakeup_rule|current|')" -eq 2 ] || fail 'kernel rule readback missing'
set +e; out="$(run set bad/name)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'wakeup_blocker|invalid_name||' ] || fail 'unsafe policy update accepted'
cmp -s "$T/mod/config/wakeup_blocklist.conf" "$T/expected" || fail 'invalid update replaced the previous policy'
# Printable exact names may begin with '-'; grep must never consume one as an option.
out="$(run set -e -v NETLINK -e)"
[ "$out" = 'wakeup_blocker|applied|3|unknown' ] || fail "dash-led policy update failed: $out"
printf '%s\n' '-e' '-v' 'NETLINK' > "$T/expected"
cmp -s "$T/mod/config/wakeup_blocklist.conf" "$T/expected" || fail 'dash-led set was not saved exactly'
printf '%s\n' '-e' '-v' '-e' 'NETLINK' > "$T/mod/config/wakeup_blocklist.conf"
out="$(run apply)"; [ "$out" = 'wakeup_blocker|applied|3|unknown' ] || fail "dash-led apply/dedupe failed: $out"
cmp -s "$T/state" "$T/expected" || fail 'dash-led apply readback differs'
out="$(run set)"
[ "$out" = 'wakeup_blocker|applied|0|unknown' ] && [ ! -s "$T/mod/config/wakeup_blocklist.conf" ] && [ ! -s "$T/state" ] || fail 'empty policy update did not clear saved and live rules'
out="$(run set wlan_wow_wl NETLINK)"; [ "$out" = 'wakeup_blocker|applied|2|unknown' ] || fail 'policy update recovery failed'
printf 'bad/name\n' > "$T/mod/config/wakeup_blocklist.conf"
set +e; out="$(run apply)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'wakeup_blocker|invalid_name||' ] || fail "unsafe name accepted: $out"
printf 'wlan_wow_wl\nNETLINK\n' > "$T/mod/config/wakeup_blocklist.conf"
printf 'stale_before_failure\n' > "$T/state"
WB_FAIL_ON=NETLINK run apply >/dev/null 2>&1 && fail 'injected write failure returned success' || true
[ ! -s "$T/state" ] || fail 'a partial apply was not rolled back to empty'
out="$(run apply)"; [ "$out" = 'wakeup_blocker|applied|2|unknown' ] || fail 'recovery after rollback failed'
out="$(run clear)"; [ "$out" = 'wakeup_blocker|cleared|empty|' ] && [ ! -s "$T/state" ] || fail 'clear/readback failed'
# dev48: a sysfs attribute always reports a size (4096) whatever it holds, so the clear
# readback reads the content; "-s" failed every real clear as a readback mismatch.
head -c 4096 /dev/zero | tr '\0' 'x' > "$T/node"
out="$(run clear)"; [ "$out" = 'wakeup_blocker|cleared|empty|' ] || fail "a sized sysfs node failed the clear readback: $out"
printf 'left\n' > "$T/state"
cat > "$T/env2.sh" <<'S'
. "$WB_ENV1"
printf() { if [ "${1:-}" = 'clear\n' ]; then return 0; fi; command printf "$@"; }
S
set +e; out="$(WB_ENV1="$T/env.sh" BASH_ENV="$T/env2.sh" WB_STATE="$T/state" MODDIR="$T/mod" ASB_WAKEUP_BLOCKLIST_NODE="$T/node" \
  ASB_WAKEUP_POLICY="$T/mod/config/wakeup_blocklist.conf" ASB_WAKEUP_EVENTS_NODE="$T/events" bash "$W" clear)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'wakeup_blocker|readback_mismatch||' ] || fail "a rule the kernel kept was reported as cleared: $out"
: > "$T/state"; : > "$T/node"
printf '17\n' > "$T/events"; out="$(run status)"
printf '%s\n' "$out" | grep 'blocked_events=17' >/dev/null || fail "status omitted kernel counter: $out"
set +e; out="$(MODDIR="$T/mod" ASB_WAKEUP_BLOCKLIST_NODE="$T/missing" sh "$W" apply)"; rc=$?; set -e
[ "$rc" -eq 2 ] && [ "$out" = 'wakeup_blocker|not_exposed||' ] || fail "unsupported kernel was reported as applied: $rc $out"
i=0; : > "$T/mod/config/wakeup_blocklist.conf"
while [ "$i" -lt 17 ]; do printf 'rule%s\n' "$i" >> "$T/mod/config/wakeup_blocklist.conf"; i=$((i+1)); done
set +e; out="$(run apply)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'wakeup_blocker|too_many_rules||' ] || fail 'rule limit not enforced'
cp "$T/mod/config/wakeup_blocklist.conf" "$T/seventeen"
set +e; out="$(run set rule0 rule1 rule2 rule3 rule4 rule5 rule6 rule7 rule8 rule9 rule10 rule11 rule12 rule13 rule14 rule15 rule16)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'wakeup_blocker|too_many_rules||' ] || fail 'policy update rule limit not enforced'
cmp -s "$T/mod/config/wakeup_blocklist.conf" "$T/seventeen" || fail 'oversized update replaced the previous policy'
[ ! -s "$ROOT/config/wakeup_blocklist.conf" ] || fail 'shipped default policy is not empty'
grep -Fq 'asb_wakeup_blocker.sh" clear' "$ROOT/uninstall.sh" "$ROOT/runtime/asb_watchdog.sh" "$ROOT/service.sh" || fail 'Safe mode/uninstall clear path missing'
grep -Fq 'asb_wakeup_blocker.sh" apply' "$ROOT/service.sh" || fail 'boot apply path missing'
! grep -Eq '^[[:space:]]*sleep[[:space:]]|while[[:space:]]+true' "$W" || fail 'a polling worker appeared'

out="$(run set --always alpha shared --sleep shared night)"
[ "$out" = 'wakeup_blocker|applied|2|unknown' ] || fail "split policy update failed: $out"
printf 'alpha\nshared\n' > "$T/expected"; cmp -s "$T/mod/config/wakeup_blocklist.conf" "$T/expected" || fail 'Always policy was not saved separately'
printf 'shared\nnight\n' > "$T/expected"; cmp -s "$T/mod/config/wakeup_blocklist_sleep.conf" "$T/expected" || fail 'screen-off policy was not saved separately'
ASB_WAKEUP_SCREEN_STATE=on run apply auto >/dev/null
printf 'alpha\nshared\n' > "$T/expected"; cmp -s "$T/state" "$T/expected" || fail 'screen-on union includes a sleep-only rule'
out="$(ASB_WAKEUP_SCREEN_STATE=off run apply auto)"
[ "$out" = 'wakeup_blocker|applied|3|off' ] || fail "screen-off apply mode/count wrong: $out"
printf 'alpha\nshared\nnight\n' > "$T/expected"; cmp -s "$T/state" "$T/expected" || fail 'screen-off effective set is not a deduplicated union'
out="$(ASB_WAKEUP_SCREEN_STATE=unknown run apply auto)"
[ "$out" = 'wakeup_blocker|applied|2|unknown' ] || fail "unknown screen state was not fail-safe: $out"
cmp -s "$T/state" <(printf 'alpha\nshared\n') || fail 'unknown screen state activated sleep-only rules'
out="$(run status)"
printf '%s\n' "$out" | grep 'saved_count=2|sleep_count=2|current_count=2' >/dev/null || fail "split status counts missing: $out"
[ "$(printf '%s\n' "$out" | grep -c '^wakeup_rule|saved_sleep|')" -eq 2 ] || fail 'saved screen-off readback missing'
ASB_WAKEUP_SCREEN_STATE=off WB_FAIL_ON=night run apply >/dev/null 2>&1 && fail 'sleep-only partial write returned success' || true
[ ! -s "$T/state" ] || fail 'sleep-only partial write was not cleared fail-closed'
out="$(run set --always a0 a1 a2 a3 a4 a5 a6 a7 --sleep a7 b0 b1 b2 b3 b4 b5 b6 b7)"
[ "$out" = 'wakeup_blocker|applied|8|unknown' ] || fail "16-name deduplicated union rejected: $out"
set +e; out="$(run set --always a0 a1 a2 a3 a4 a5 a6 a7 --sleep a7 b0 b1 b2 b3 b4 b5 b6 b7 b8)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'wakeup_blocker|too_many_rules||' ] || fail '17-name effective union accepted'
grep -Fq 'asb_wakeup_blocker.sh" apply auto' "$ROOT/service.sh" || fail 'five-minute screen-state reconciliation missing'
# buildfix21: the bounded boot_completed waiter performs a second exact-list apply
# after Android is up, without Safe mode or another persistent worker.
boot_waiter="$(sed -n '/while \[ "$(getprop sys.boot_completed/,/^) &/p' "$ROOT/service.sh")"
grep -Fq 'asb_timeline_mark boot_completed_seen' <<< "$boot_waiter" || fail 'bounded boot_completed waiter missing'
grep -Fq 'asb_wakeup_blocker.sh" apply auto' <<< "$boot_waiter" || fail 'late exact-name wakeup restore missing'
grep -Fq '[ ! -f /dev/.asb/safe_mode ]' <<< "$boot_waiter" || fail 'late wakeup restore bypasses Safe mode'
# buildfix26: a first Save must persist the exact split lists, including this exact source.
out="$(run set --always pedometer_minute_lock --sleep qcom,rx)"
[ "$out" = 'wakeup_blocker|applied|1|unknown' ] || fail "first-try pedometer_minute_lock Save failed: $out"
printf 'pedometer_minute_lock\n' > "$T/expected"
cmp -s "$T/mod/config/wakeup_blocklist.conf" "$T/expected" || fail 'pedometer_minute_lock disappeared from Always policy'
printf 'qcom,rx\n' > "$T/expected"
cmp -s "$T/mod/config/wakeup_blocklist_sleep.conf" "$T/expected" || fail 'sleep policy was not saved on first attempt'
out="$(run status)"
printf '%s\n' "$out" | grep -Fqx 'wakeup_rule|saved_always|pedometer_minute_lock' || fail 'saved Always list readback missing'
printf '%s\n' "$out" | grep -Fqx 'wakeup_rule|saved_sleep|qcom,rx' || fail 'saved sleep list readback missing'
# A live owner gets an honest busy verdict and cannot overwrite the policy.
mkdir "${ASB_WAKEUP_POLICY:-$T/mod/config/wakeup_blocklist.conf}.lock" 2>/dev/null || mkdir "$T/mod/config/wakeup_blocklist.conf.lock"
printf '%s\n' "$$" > "$T/mod/config/wakeup_blocklist.conf.lock/pid"
set +e; out="$(run set --always overwritten --sleep)"; rc=$?; set -e
[ "$rc" -eq 75 ] && [ "$out" = 'wakeup_blocker|busy||' ] || fail "live lock owner was not busy: $rc $out"
printf 'pedometer_minute_lock\n' > "$T/expected"
cmp -s "$T/mod/config/wakeup_blocklist.conf" "$T/expected" || fail 'busy Save replaced policy'
# An interrupted owner's stale PID is reclaimed, after which Save works normally.
printf '999999\n' > "$T/mod/config/wakeup_blocklist.conf.lock/pid"
out="$(run set --always pedometer_minute_lock --sleep qcom,rx)"
[ "$out" = 'wakeup_blocker|applied|1|unknown' ] || fail "stale PID lock was not recovered: $out"
[ ! -e "$T/mod/config/wakeup_blocklist.conf.lock" ] || fail 'Save left its lock directory behind'
echo 'PASS wakeup blocker: first-try exact split Save/readback, live busy and stale-PID locking, screen-state unions, fail-closed writes, Safe mode and no worker'
)

t_wakeup_observation_runtime() (
# dev51: explicit idle-window deltas, not lifetime totals; no worker and no automatic policy.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/runtime/asb_wakeup_blocker.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL wakeup observation: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state" "$T/class/wakeup0" "$T/class/wakeup1" "$T/class/wakeup2" "$T/class/wakeup3"
: > "$T/node"; : > "$T/policy"; printf '9\n' > "$T/events"; printf '2\n' > "$T/abi"
printf 'radio\t12\nother\t3\n' > "$T/stats"
wk() { printf '%s\n' "$2" > "$T/class/$1/name"; printf '%s\n' "$3" > "$T/class/$1/active_count"; printf '%s\n' "$4" > "$T/class/$1/event_count"; printf '%s\n' "$5" > "$T/class/$1/total_time_ms"; }
wk wakeup0 radio 10 20 3000; wk wakeup1 other 5 7 900; wk wakeup2 unchanged 1 1 1
# Malformed/oversized kernel names never enter the UI protocol.
printf 'bad name\n' > "$T/class/wakeup3/name"; printf '1\n' > "$T/class/wakeup3/active_count"; printf '1\n' > "$T/class/wakeup3/event_count"; printf '1\n' > "$T/class/wakeup3/total_time_ms"
run() { MODDIR="$T/mod" ASB_WAKEUP_BLOCKLIST_NODE="$T/node" ASB_WAKEUP_POLICY="$T/policy" ASB_WAKEUP_EVENTS_NODE="$T/events" ASB_WAKEUP_ABI_NODE="$T/abi" ASB_WAKEUP_STATS_NODE="$T/stats" ASB_WAKEUP_CLASS="$T/class" ASB_WAKEUP_OBSERVE_DIR="$T/state" sh "$W" "$@"; }
out="$(run status)"
printf '%s\n' "$out" | grep 'abi=2|rule_stats=ready' >/dev/null || fail "ABI/status missing: $out"
printf '%s\n' "$out" | grep '^wakeup_rule|blocked|radio|12$' >/dev/null || fail 'per-rule counter missing'
printf '%s\n' "$out" | grep '^wakeup_observe|status|state=idle|' >/dev/null || fail 'initial state is not idle'
out="$(run observe_start)"
printf '%s\n' "$out" | grep 'state=measuring|.*sources=0|resets=0' >/dev/null || fail "start invented deltas: $out"
[ ! -s "$T/policy" ] || fail 'observation created a policy rule'
wk wakeup0 radio 13 26 3450; wk wakeup1 other 2 3 100; wk wakeup2 unchanged 1 1 1
mkdir -p "$T/class/wakeup4"; wk wakeup4 new_source 2 4 80
out="$(run status)"
printf '%s\n' "$out" | grep '^wakeup_source|radio|events=6|active=3|time_ms=450|reset=0|shared=1|new=0$' >/dev/null || fail "radio delta wrong: $out"
printf '%s\n' "$out" | grep '^wakeup_source|other|events=3|active=2|time_ms=100|reset=1|shared=1|new=0$' >/dev/null || fail "counter reset not bounded: $out"
printf '%s\n' "$out" | grep '^wakeup_source|new_source|events=4|active=2|time_ms=80|reset=0|shared=1|new=1$' >/dev/null || fail 'new source missing'
printf '%s\n' "$out" | grep '^wakeup_source|unchanged|' >/dev/null && fail 'unchanged lifetime counter listed as idle activity'
printf '%s\n' "$out" | grep '^wakeup_source|bad' >/dev/null && fail 'unsafe source name emitted'
printf '%s\n' "$out" | grep 'sources=3|resets=1' >/dev/null || fail 'summary counts wrong'
[ ! -s "$T/policy" ] || fail 'status automatically blocked a source'
out="$(run observe_clear)"; printf '%s\n' "$out" | grep 'state=idle|elapsed_ms=0|started=0|sources=0|resets=0' >/dev/null || fail 'clear did not reset observation'
# dev55: names are not unique in /sys/class/wakeup (every epoll instance with an EPOLLWAKEUP
# item registers its own "eventpoll"). dev54 keyed the window by name, so one eventpoll that
# woke once read as +96 right after the start. Snapshots are keyed by the wakeupN entry,
# deltas are summed per name and the number of same-named sources travels with the line;
# an entry id reused for another name is a new source, not a reset.
rm -rf "$T/class"; mkdir -p "$T/class/wakeup0" "$T/class/wakeup1" "$T/class/wakeup2" "$T/class/wakeup5"
wk wakeup0 eventpoll 100 100 500; wk wakeup1 eventpoll 5 5 20; wk wakeup2 alarmtimer 7 7 7; wk wakeup5 recycled 3 3 3
out="$(run observe_start)"
printf '%s\n' "$out" | grep 'state=measuring|.*sources=0|resets=0' >/dev/null || fail "duplicate names invented activity at the start: $out"
wk wakeup0 eventpoll 101 101 510; printf 'other_name\n' > "$T/class/wakeup5/name"
out="$(run status)"
printf '%s\n' "$out" | grep '^wakeup_source|eventpoll|events=1|active=1|time_ms=10|reset=0|shared=2|new=0$' >/dev/null || fail "same-named sources not kept apart: $out"
printf '%s\n' "$out" | grep '^wakeup_source|other_name|events=3|active=3|time_ms=3|reset=0|shared=1|new=1$' >/dev/null || fail "a reused entry id read as the old source: $out"
printf '%s\n' "$out" | grep '^wakeup_source|recycled|' >/dev/null && fail 'a vanished source was listed'
printf '%s\n' "$out" | grep '^wakeup_source|alarmtimer|' >/dev/null && fail 'an unchanged source was listed'
wk wakeup1 eventpoll 2 2 4
out="$(run status)"
printf '%s\n' "$out" | grep '^wakeup_source|eventpoll|events=3|active=3|time_ms=14|reset=1|shared=2|new=0$' >/dev/null || fail "a reset in one of two same-named sources: $out"
printf 'start_mono_ms=1\nstart_epoch=1\n' > "$T/state/meta"; printf 'eventpoll\t1\t1\t1\n' > "$T/state/baseline.tsv"
out="$(run status)"
printf '%s\n' "$out" | grep '^wakeup_observe|status|state=idle|' >/dev/null && [ ! -e "$T/state/baseline.tsv" ] || fail "a dev54 by-name window was compared as by-id: $out"
mkdir -p "$T/bin"; printf '#!/bin/sh\necho "$*" >> "%s"\nexec %s "$@"\n' "$T/cat.log" "$(command -v cat)" > "$T/bin/cat"; chmod 0755 "$T/bin/cat"
PATH="$T/bin:$PATH" run observe_start >/dev/null
! grep -q "$T/class" "$T/cat.log" 2>/dev/null || fail "the snapshot spawned one cat per counter ($(grep -c "$T/class" "$T/cat.log"))"
grep -q 'xargs grep -H' "$W" || fail 'the snapshot no longer reads all counters in one pass'
! grep -Eq '^[[:space:]]*sleep[[:space:]]|while[[:space:]]+true' "$W" || fail 'persistent observation worker appeared'
echo 'PASS wakeup observation: ABI 2, per-rule counters, per-entry deltas for same-named sources, reused ids, legacy windows reset, one-pass snapshot, no auto-block or worker'
)

t_phantom_stock_restore_runtime() (
# Runtime: phantom_procs strict/relaxed -> stock puts the original value back.
# The stock branch read profile_runtime_baseline.v1, but asb_settings_put records in
# baseline.txt, so the value was never found and the change was one-way.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL phantom restore: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime"
cp "$ROOT/runtime/asb_baseline.sh" "$T/mod/runtime/"
cat > "$T/bin/settings" <<'S'
#!/bin/sh
F="$SETF"
case "$1" in
  get) v="$(grep -m1 "^$2|$3|" "$F" 2>/dev/null | cut -d'|' -f3)"; echo "${v:-null}" ;;
  put) grep -v "^$2|$3|" "$F" > "$F.n" 2>/dev/null; echo "$2|$3|$4" >> "$F.n"; mv "$F.n" "$F" ;;
  delete) grep -v "^$2|$3|" "$F" > "$F.n" 2>/dev/null; mv "$F.n" "$F" ;;
esac
S
chmod +x "$T/bin/settings"
run() {
  echo "phantom_procs=$1" > "$T/mod/config/governor.conf"
  SETF="$T/set" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_BASELINE="$T/baseline.txt" \
    ASB_PROFILE_BASELINE="$T/pb" ASB_LEDGER="$T/ledger" sh "$ROOT/runtime/asb_system_tweaks.sh" >/dev/null 2>&1
}
echo "global|settings_enable_monitor_phantom_procs|true" > "$T/set"
run relaxed
grep -q '^global|settings_enable_monitor_phantom_procs|false$' "$T/set" || f "relaxed did not write false"
run stock
grep -q '^global|settings_enable_monitor_phantom_procs|true$' "$T/set" || f "stock did not restore the original value: $(cat "$T/set")"
# Unset before ASB -> stock deletes it again.
: > "$T/set"; rm -f "$T/baseline.txt"
run strict; run stock
grep -q 'settings_enable_monitor_phantom_procs' "$T/set" && f "stock left a key that was unset before ASB"
[ "$fail" = 0 ] && echo "PASS phantom stock restore"
exit "$fail"
)

t_logkit_recorder_overhead_runtime() (
# Runtime (field log 16729): the recorder held its own wakelock (asb_logkit_<pid>) through
# every stage of every tick, dumpsys dumps included, screen off or not - asbdiag listed it among
# the top kernel holders of the night - and every report filtered it out without a word.
# The REAL tick loop of asb_log_full_day.sh runs here for four ticks with its collectors faked:
#  * a screen-off tick holds the lock only around the sysfs/proc rows; dumpsys-type collectors
#    run without it; the OEM `settings` row, the report and the hourly snapshot wait;
#  * the tick where the screen comes on takes the lock again and runs what waited;
#  * the lock's held time and the ticks land in recorder_overhead.env, and the reports print a
#    "recorder overhead" line;
#  * one `dumpsys power` per tick serves phase detection, the display row and the live
#    wakelock row; the DSP column does not dump AudioFlinger on a quiet screen-off tick.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
C="$ROOT/tools/logkit/_asb_logkit_common.sh"; FD="$ROOT/tools/logkit/asb_log_full_day.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL logkit recorder overhead: $*" >&2; fail=1; }
mkdir -p "$T/out" "$T/bin" "$T/wk/wakeup0" "$T/wk/wakeup1"
awk '/^[a-z_][a-z0-9_]*\(\) *\{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$FD" > "$T/fns.sh"
sed -n '/^while : ; do$/,/^done$/p' "$FD" | sed '1s/.*/for _lk_tick in 1 2 3 4; do/' > "$T/loop.sh"
grep -q 'lk_tick_power_read' "$T/loop.sh" || f "tick loop not found"
cat > "$T/stubs.sh" <<'EOS'
up() { awk -v d="$1" '{ printf "%.2f 0\n", $1 + d }' "$T/uptime" > "$T/u2" && mv "$T/u2" "$T/uptime"; }
lg() { echo "$_lk_tick $1 wl=$LK_HAVE_WAKELOCK" >> "$T/calls"; }
for _s in lk_stage lk_sample_gpu_busy lk_codec_observe lk_stack_observe lk_phase_ledger_accumulate lk_phase_ledger_flush \
          lk_wakelock_kernel_snapshot lk_snapshot_audio lk_bt_reconnect_snapshot lk_phase_ledger_open lk_io_scheduler_capture \
          lk_capture_jank_row lk_smart_feedback_observe lk_capture_screenoff_class_row lk_capture_fsm_media_trace_row \
          lk_sysui_watch_row lk_throttle_row lk_config_watch_row lk_charge_trace_row lk_asb_feature_row lk_charge_idle_observe \
          lk_wifi_leave_collect lk_phase_ledger_live lk_zygisk_snapshot lk_emit_phase_summary lk_snapshot_state \
          lk_netstats_uid_capture lk_snapshot_kernel lk_snapshot_network lk_verify_caps lk_wakelock_batterystats_reset; do
  eval "$_s() { :; }"
done
lk_epoch_runtime_guard() { return 1; }
lk_status_json() { echo '{}'; }
lk_poll_for_phase() { echo 0; }
lk_capture_perf_trace_row() { lg perf_row; }
lk_capture_battery_trace_row() { lg battery_row; up 0.5; }
lk_tick_power_read() { lg dumpsys_power; up 2; LK_TICK_POWER_OK=1; }
lk_sample_audio() { lg dumpsys_audio; up 2; }
lk_capture_display_trace_row() { lg display_row; }
lk_wakelock_live_row() { lg wake_live_row; }
lk_oem_toggle_row() { lg settings_oem; up 1; }
lk_emit_full_day_report() { lg report; }
lk_wakelock_batterystats_dump() { lg batterystats; }
lk_detect_phase() {   # screen state per tick from the scenario
  LK_LAST_SCREEN="$(sed -n "${_lk_tick}p" "$T/screens")"
  case "$LK_LAST_SCREEN" in Awake) LK_PHASE_OUT=active ;; *) LK_PHASE_OUT=idle ;; esac
}
EOS
printf 'Awake\nAsleep\nAsleep\nAwake\n' > "$T/screens"
echo "1000.00 0" > "$T/uptime"; : > "$T/wl"; : > "$T/wul"; : > "$T/calls"
LK_OUT_DIR="$T/out" T="$T" ASB_LK_UPTIME_FILE="$T/uptime" ASB_LK_WAKE_LOCK="$T/wl" ASB_LK_WAKE_UNLOCK="$T/wul" \
  sh -c '
  . "$T/fns.sh"; . "$T/stubs.sh"
  LK_WAKELOCK_NAME=asb_logkit_123; LK_HAVE_WAKELOCK=0; LK_WAKE_LOCK_NODE="$ASB_LK_WAKE_LOCK"; LK_WAKE_UNLOCK_NODE="$ASB_LK_WAKE_UNLOCK"
  LK_WL_T0=""; LK_WL_HELD_CS=0; LK_WL_OFF_HELD_CS=0; LK_WL_TICKS=0; LK_WL_OFF_TICKS=0; LK_WL_DEFERRED=0
  LK_START_EPOCH=$(date +%s); LK_MAX_SEC=0; LK_TICK_COUNT=0; LK_LAST_SCREEN=unknown
  LK_WAKE_SNAP_S=99999; LK_REPORT_S=0; LK_SNAPSHOT_S=0; _phase=active
  _last_wakesnap=$(date +%s); _last_report=0; _last_snapshot=0
  . "$T/loop.sh"' > "$T/run.out" 2>&1 || f "the loop failed: $(cat "$T/run.out")"
calls="$(cat "$T/calls")"
# Tick 3 is the screen-off tick (the screen was off at tick 2 and stays off).
printf '%s\n' "$calls" | grep -qx '3 battery_row wl=1' && printf '%s\n' "$calls" | grep -qx '3 perf_row wl=1' || f "screen-off rows not under the lock: $calls"
for c in dumpsys_power dumpsys_audio wake_live_row display_row; do
  printf '%s\n' "$calls" | grep -qx "3 $c wl=0" || f "$c on the screen-off tick ran under the lock: $calls"
done
printf '%s\n' "$calls" | grep -q '^3 settings_oem' && f "the OEM settings row ran with the screen off: $calls"
printf '%s\n' "$calls" | grep -qE '^3 (report|batterystats)' && f "the report or the hourly snapshot ran on the screen-off tick: $calls"
# Tick 4: the screen came on - the lock is back and what waited runs.
for c in settings_oem report batterystats wake_live_row; do
  printf '%s\n' "$calls" | grep -qx "4 $c wl=1" || f "$c after the screen came on: $calls"
done
# Ticks 1/2 started with the screen on: everything under the lock, as before.
printf '%s\n' "$calls" | grep -qx '1 dumpsys_power wl=1' || f "screen-on tick changed: $calls"
[ "$(printf '%s\n' "$calls" | grep -c ' dumpsys_power ')" = 4 ] || f "dumpsys power is not read once per tick: $calls"
env="$(cat "$T/out/recorder_overhead.env" 2>/dev/null)"
# Ticks 3 and 4 both start with the screen off (it came on during tick 4): 2 x 0.5 s of rows.
printf '%s\n' "$env" | grep -qx 'ticks=4' && printf '%s\n' "$env" | grep -qx 'screen_off_ticks=2' || f "tick counts: $env"
printf '%s\n' "$env" | grep -qx 'screen_off_held_cs=100' || f "screen-off hold should be the 0.5 s of rows only: $env"
printf '%s\n' "$env" | grep -qx 'deferred=3' || f "deferred count (settings, report, snapshot): $env"
held="$(sed -n 's/^held_cs=//p' "$T/out/recorder_overhead.env")"
[ "${held:-0}" -gt 100 ] 2>/dev/null || f "screen-on hold not counted: $env"
[ "$(grep -c asb_logkit_123 "$T/wl")" -ge 1 ] && [ "$(grep -c asb_logkit_123 "$T/wul")" -ge 1 ] || f "lock nodes not written"
# The reports say what it cost, kernel total included where /sys/class/wakeup is readable.
echo asb_logkit_123 > "$T/wk/wakeup0/name"; echo 208920 > "$T/wk/wakeup0/total_time_ms"
echo PowerManagerService.WakeLocks > "$T/wk/wakeup1/name"; echo 458441 > "$T/wk/wakeup1/total_time_ms"
line="$(LK_OUT_DIR="$T/out" LK_WAKEUP_CLASS="$T/wk" sh -c '. "$0" >/dev/null 2>&1; lk_recorder_overhead_line' "$C")"
printf '%s\n' "$line" | grep -q '^recorder overhead: own wakelock asb_logkit_123 held .* over 4 ticks (screen off: 2 ticks, 1.0 s held' || f "overhead line: $line"
printf '%s\n' "$line" | grep -q '^recorder overhead: kernel wakeup source asb_logkit_\* total 3 min 28 s' || f "kernel total: $line"
printf 'Wake lock 1000 *alarm*: 5m 1ms (3 times) realtime\n' > "$T/raw"
LK_OUT_DIR="$T/out" LK_WAKEUP_CLASS="$T/wk" sh -c '. "$0" >/dev/null 2>&1; LK_WAKELOCK_NAME=asb_logkit_123; lk_wakelock_emit_report "$1"' "$C" "$T/raw" >/dev/null 2>&1
grep -q '^recorder overhead: own wakelock asb_logkit_123' "$T/out/_wakelock_report.txt" 2>/dev/null || f "_wakelock_report.txt has no overhead line"
grep -q '^    lk_recorder_overhead_line$' "$FD" || f "the full-day report has no overhead line"
# One dumpsys power per tick, shared; no AudioFlinger dump for the DSP column on a quiet screen-off tick.
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
echo "$1" >> "$DS_LOG"
case "$1" in
  power) printf '  mWakefulness=Asleep\nWake Locks: size=1\n  PARTIAL_WAKE_LOCK  '"'"'AudioMix'"'"' ACQ=-1s (uid=1041 ws=WorkSource{10658})\n\n' ;;
  media.audio_flinger) echo 'ASB Loudness' ;;
esac
S
printf '#!/bin/sh\necho 1\n' > "$T/bin/getprop"
chmod +x "$T/bin/dumpsys" "$T/bin/getprop"
: > "$T/ds"
out="$(PATH="$T/bin:$PATH" DS_LOG="$T/ds" LK_OUT_DIR="$T/out" sh -c '
  . "$0" >/dev/null 2>&1; . "$1"
  LK_WAKELOCK_NAME=asb_logkit_123; LK_SCREEN_OFF_SINCE=0; LK_LAST_SCREEN=Awake; LK_SCREENOFF_LONGEST_S=0
  LK_AUDIO_PLAY=0; LK_WOKE_AT=0; LK_GPU_NOW=0; LK_IN_GAMING=0
  lk_power_state() { echo battery; }
  lk_tick_power_read
  lk_detect_phase 1000; echo "phase=$LK_PHASE_OUT"
  lk_capture_display_trace_row idle
  lk_wakelock_live_row
  LK_TICK_OFF=1; LK_DSP_LIVE_LAST=1; lk_asb_feature_row
  LK_TICK_OFF=0; lk_asb_feature_row
' "$C" "$T/fns.sh" 2>&1)"
printf '%s\n' "$out" | grep -q '^phase=gap$' || f "phase from the shared read: $out"
[ "$(grep -c '^power$' "$T/ds")" = 1 ] || f "dumpsys power read $(grep -c '^power$' "$T/ds") times for one tick"
tail -n 1 "$T/out/display_trace.txt" | cut -d'|' -f10 | grep -qx Asleep || f "display row wakefulness: $(tail -n 1 "$T/out/display_trace.txt")"
grep -q 'AudioMix' "$T/out/wake_live.txt" || f "live wakelock row lost the shared Wake Locks section: $(cat "$T/out/wake_live.txt")"
[ "$(grep -c '^media.audio_flinger$' "$T/ds")" = 1 ] || f "AudioFlinger dumps for two feature rows (want 1, the screen-on one): $(cat "$T/ds")"
[ "$fail" = 0 ] && echo "PASS logkit recorder overhead: screen-off ticks hold the lock only for the sysfs rows, binder-heavy work waits for screen-on, one dumpsys power per tick, overhead counted and reported"
exit "$fail"
)

t_phase_drain_counter_runtime() (
# Runtime (field log 16729): the phase mA column averaged current_now samples that exist only
# while the recorder is awake - a night at 0.75 %/h read 261 mA. The ledger now carries the
# phase's drain from the charge counter over BOOTTIME (µAh or mAh, told by magnitude, checked
# against the level), else SOC x capacity, else the sampled mean; the summary and the night
# row read it, and the sampled mean stays in column 13 as context.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
C="$ROOT/tools/logkit/_asb_logkit_common.sh"; FD="$ROOT/tools/logkit/asb_log_full_day.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL phase drain counter: $*" >&2; fail=1; }
mkdir -p "$T/out" "$T/bat" "$T/bin"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/dumpsys"; chmod +x "$T/bin/dumpsys"
awk '/^[a-z_][a-z0-9_]*\(\) *\{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$FD" > "$T/fns.sh"
out="$(PATH="$T/bin:$PATH" LK_OUT_DIR="$T/out" LK_WAKEUP_CLASS="$T/none" sh -c '
  . "$0" >/dev/null 2>&1
  T="$1"; . "$T/fns.sh"
  LK_BAT_DIR="$T/bat"; LK_WAKELOCK_NAME=asb_logkit_1; LK_MAX_SEC=0
  lk_uptime_s() { cat "$T/up"; }
  lk_mono_s() { cat "$T/mono"; }
  lk_phase_rmnet_bytes() { echo "0 0"; }
  lk_activity_component() { :; }
  b() { echo "$1" > "$T/bat/capacity"; echo "$2" > "$T/bat/charge_counter"; echo "$3" > "$T/bat/charge_full"; }
  ph() { echo "$2" > "$T/up"; echo "$2" > "$T/mono"; lk_phase_ledger_open "$1"; }
  cl() { echo "$1" > "$T/up"; echo "$2" > "$T/mono"; LK_PH_MASUM=$3; LK_PH_MACNT=1; LK_PH_MASEEN=1; lk_phase_ledger_flush; }
  lk_fresh() { :; }
  printf "# ledger\n" > "$LK_OUT_DIR/phase_ledger.tsv"
  # 1. uAh counter: 108 mAh over 9 h of BOOTTIME (mostly suspended) = 12 mA, not the sampled 261.
  b 82 4078000 5000000; ph sleep 1000
  b 80 3970000 5000000; cl 33400 2700 261
  # 2. mAh counter on another gauge: 45 mAh over an hour.
  b 80 3600 4500; ph idle 33400
  b 79 3555 4500; cl 37000 36000 150
  # 3. A counter that disagrees with the level by 70 points is not used: SOC x capacity.
  b 80 500000 5000000; ph idle 37000
  b 78 490000 5000000; cl 44200 37500 150
  # 4. No counter and no level step: the sampled mean, marked as such.
  rm -f "$T/bat/charge_counter"; b 78 "" 5000000; rm -f "$T/bat/charge_counter"; ph active 44200
  cl 44800 44800 300
  # 5. The counter rose (a charger inside the phase): no discharge figure.
  b 78 3900000 5000000; ph idle 44800
  b 79 3950000 5000000; cl 48400 45000 90
  grep -v "^#" "$LK_OUT_DIR/phase_ledger.tsv" | cut -f1,13,17,18
  echo "--- summary"
  # The rows carry wall time; give them the spans the fake BOOTTIME had.
  awk -F"\t" -v OFS="\t" "BEGIN { split(\"1000 33400 33400 37000 37000 44200 44200 44800 44800 48400\", t, \" \") }
    /^#/ { print; next } { n++; \$2 = t[2 * n - 1]; \$3 = t[2 * n]; print }" "$LK_OUT_DIR/phase_ledger.tsv" > "$T/l" && mv "$T/l" "$LK_OUT_DIR/phase_ledger.tsv"
  LK_CUR_PHASE=""
  lk_emit_phase_summary
  cat "$LK_OUT_DIR/phase_summary.txt"
' "$C" "$T" 2>&1)"
led="$(printf '%s\n' "$out" | sed '/^--- summary/,$d')"
exp="$(printf 'sleep\t261\t12\tcc\nidle\t150\t45\tcc\nidle\t150\t50\tsoc\nactive\t300\t300\tsampled\nidle\t90\t0\tchg')"
[ "$led" = "$exp" ] || f "ledger columns 13/17/18: $led"
sum="$(printf '%s\n' "$out" | sed -n '/^--- summary/,$p')"
printf '%s\n' "$sum" | grep -E '^sleep +540\.0 +2 +0\.22~? +12 ' >/dev/null || f "summary mA is not the counter drain: $sum"
printf '%s\n' "$sum" | grep -E '^night\(longest\) +720\.0 +4 +0\.33 +21 ' >/dev/null || f "night row mA: $sum"
printf '%s\n' "$sum" | grep -F 'mA source by phase time: charge counter 600 min, battery % x capacity 120 min, sampled current_now 10 min' >/dev/null || f "source line: $sum"
printf '%s\n' "$sum" | grep -F 'charge counter over the phase' >/dev/null || f "legend: $sum"
[ "$fail" = 0 ] && echo "PASS phase drain counter: charge counter (uAh and mAh) over BOOTTIME first, SOC x capacity, then sampled current, charging marked; summary and night row read it"
exit "$fail"
)

t_phase_wakeholders_runtime() (
# Runtime (fix143): phase_wakeholders.txt names what held each screen-off phase awake INSIDE
# that phase, not batterystats' running totals.
#
# Capture 26147 printed "PowerManagerService.WakeLocks: 15m 2s" under a two-minute gap, with a
# header saying the figures were not the phase's own - and idle phases at 47-64% awake had no
# culprit. Apps: the step of batterystats' per-app partial wakelock timers (screen-off only)
# since the previous screen-off close. Kernel: /sys/class/wakeup at open and at close. The
# interim report's snapshot of the open phase no longer writes a block or dumps batterystats.
# The REAL ledger functions run here, with dumpsys and the wakeup class faked.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
C="$ROOT/tools/logkit/_asb_logkit_common.sh"
FD="$ROOT/tools/logkit/asb_log_full_day.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL phase wakeholders: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/out" "$T/wk/wakeup0" "$T/wk/wakeup1" "$T/wk/wakeup2"
: > "$T/dumpsys_calls"

cat > "$T/bin/dumpsys" <<'EOF'
#!/bin/sh
echo "$*" >> "$FAKE_DIR/dumpsys_calls"
[ "$1" = batterystats ] && cat "$FAKE_DIR/bs"
[ "$1" = activity ] && printf 'topResumedActivity=ActivityRecord{u0 com.example.app/.MainActivity t1}\n'
exit 0
EOF
chmod +x "$T/bin/dumpsys"

# Helpers the scenario steps call: the fake batterystats and the fake wakeup class.
cat > "$T/defs.sh" <<'EOF'
bs() {   # pedometer time, system *alarm* time
  cat > "$T/bs" <<EOB
All kernel wake locks:
  Kernel Wake lock PowerManagerService.WakeLocks: 15m 2s 250ms (4 times) realtime
All partial wake locks:
  Wake lock u0a493 PedometerLib:tag: $1 (5 times) max=79609 actual=425546 realtime
  Wake lock u0a691 *job*e/@androidx.work.systemjobscheduler@com.anthropic.claude/androidx.work.impl.background.systemjob.SystemJobService: 3m 27s 118ms (1 times) max=246955 actual=246955 realtime
  Wake lock 1000 *alarm*: $2 (29 times) realtime

  u0a493:
    Wake lock PedometerLib:tag: $1 partial (5 times) max=79609 realtime
EOB
}
wk() {   # pms_ms uart_ms own_ms
  echo PowerManagerService.WakeLocks > "$T/wk/wakeup0/name"; echo "$1" > "$T/wk/wakeup0/total_time_ms"
  echo 1994000.qcom,qup_uart > "$T/wk/wakeup1/name"; echo "$2" > "$T/wk/wakeup1/total_time_ms"
  echo asb_logkit_123 > "$T/wk/wakeup2/name"; echo "$3" > "$T/wk/wakeup2/total_time_ms"
}
ph() { echo "$2" > "$T/up"; echo "$3" > "$T/mono"; lk_phase_ledger_open "$1"; }
cl() { echo "$1" > "$T/up"; echo "$2" > "$T/mono"; lk_phase_ledger_flush; }
EOF

# The ledger functions, as the full-day recorder defines them.
awk '/^[a-z_][a-z0-9_]*\(\) *\{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$FD" > "$T/fns.sh"

out="$(PATH="$T/bin:$PATH" FAKE_DIR="$T" LK_OUT_DIR="$T/out" LK_WAKEUP_CLASS="$T/wk" sh -c '
  . "$0" >/dev/null 2>&1
  T="$1"
  . "$T/fns.sh"; . "$T/defs.sh"
  lk_uptime_s() { cat "$T/up"; }
  lk_mono_s() { cat "$T/mono"; }
  lk_phase_rmnet_bytes() { echo "0 0"; }
  LK_WAKELOCK_NAME=asb_logkit_123
  # 1. the first screen-off close of the capture: running totals, said so
  bs "4m 59s 837ms" "10s 0ms"; wk 900000 300000 5000
  ph gap 1000 1000
  bs "5m 41s 533ms" "12s 500ms"; wk 930000 301000 9000
  cl 1060 1040
  # 2. a screen-on phase: no batterystats read at its close
  ph active 1060 1040; cl 2000 1980
  echo "calls after active: $(grep -c '^batterystats' "$T/dumpsys_calls")"
  # 3. a screen-off stretch that turns out longer than a gap
  wk 2000000 400000 20000
  ph gap 2000 1980
  echo 2030 > "$T/up"; echo 2010 > "$T/mono"
  lk_phase_ledger_snapshot_open      # the interim report: no block, no dumpsys
  echo "calls after snapshot: $(grep -c '^batterystats' "$T/dumpsys_calls")"
  LK_PH_START=$(( $(date +%s) - 200 ))
  bs "7m 46s 533ms" "13s 0ms"; wk 2130000 440000 90000
  cl 2200 2100
  # 4. screen-off audio keeps the baseline current without printing
  ph audio_bt 2200 2100
  bs "8m 46s 533ms" "1m 13s 0ms"
  cl 2500 2490
  ph idle 2500 2490
  bs "8m 50s 533ms" "1m 13s 300ms"; wk 2200000 445000 99000
  cl 2700 2600
  echo "--- holders"; cat "$LK_OUT_DIR/phase_wakeholders.txt"
  echo "--- files"; ls -a "$LK_OUT_DIR"
' "$C" "$T" 2>&1)"

h="$(printf '%s\n' "$out" | sed -n '/^--- holders$/,/^--- files$/p')"
printf '%s\n' "$out" | grep '^calls after active: 1$' >/dev/null || f "a screen-on close read batterystats, or the first screen-off close did not: $out"
printf '%s\n' "$out" | grep '^calls after snapshot: 1$' >/dev/null || f "the interim snapshot read batterystats: $out"
[ "$(printf '%s\n' "$h" | grep -c '^phase=')" = 3 ] || f "expected three blocks (gap, idle-relabelled gap, idle; none for audio_bt or the snapshot): $h"
printf '%s\n' "$h" | grep 'dur=2s\|dur=30s' >/dev/null && f "a block for the phase still open: $h"
# 1: running totals, labelled.
printf '%s\n' "$h" | grep "^  app:    5m 41s  PedometerLib:tag  (u0a493)  since Android's last unplug - no earlier reading in this capture$" >/dev/null \
  || f "first close not labelled as running totals: $h"
printf '%s\n' "$h" | grep '^  kernel: +0m 30s  PowerManagerService.WakeLocks$' >/dev/null || f "kernel step of the first gap: $h"
printf '%s\n' "$h" | grep 'asb_logkit' >/dev/null && f "the capture's own lock listed: $h"
# 3: the 200-second "gap" is an idle, and its steps are its own.
blk="$(printf '%s\n' "$h" | awk '/^phase=/{n++} n==2')"
printf '%s\n' "$blk" | head -1 | grep '^phase=idle awake=60% dur=200s  (time gained inside this phase)$' >/dev/null || f "relabel or header: $blk"
printf '%s\n' "$blk" | grep '^  app:    +2m 05s  PedometerLib:tag  (u0a493)$' >/dev/null || f "app step in the idle stretch: $blk"
printf '%s\n' "$blk" | grep 'SystemJobService' >/dev/null && f "an app with no step listed: $blk"
printf '%s\n' "$blk" | grep '^  kernel: +2m 10s  PowerManagerService.WakeLocks$' >/dev/null || f "kernel step (open->close): $blk"
printf '%s\n' "$blk" | grep '^  kernel: +0m 40s  1994000.qcom,qup_uart$' >/dev/null || f "second kernel step: $blk"
# 4: after the audio phase the idle shows only its own 4 s, not the minute the audio phase added.
blk="$(printf '%s\n' "$h" | awk '/^phase=/{n++} n==3')"
printf '%s\n' "$blk" | grep '^  app:    +0m 04s  PedometerLib:tag  (u0a493)$' >/dev/null || f "baseline not carried through the audio phase: $blk"
printf '%s\n' "$blk" | grep '\*alarm\*' >/dev/null && f "a sub-second step listed: $blk"
printf '%s\n' "$out" | sed -n '/^--- files$/,$p' | grep '^\.wh_a_prev$' >/dev/null || f "baseline not kept: $out"
printf '%s\n' "$out" | sed -n '/^--- files$/,$p' | grep -E '^\.wh_(a|k)_now$' >/dev/null && f "scratch files left: $out"

[ "$fail" = 0 ] && echo "PASS phase wakeholders: app and kernel time gained inside each screen-off phase, no blocks from interim snapshots"
exit "$fail"
)

t_settings_rejected_runtime() (
# Runtime (fix129): a settings key the ROM refuses is not asked again on every boot.
#
# OP15 asbdiag: network_recommendations_enabled "not_writable (write rejected)" 16 times and
# cloud_dns_happy_eyeballs_priority_enabled 7 times - three `settings` calls each, every boot
# and every reinforce pass, for a write Android 16 will never take. The ledger now remembers
# the refusal per ROM build: the next attempt is recorded and skipped; a new install or an
# OTA tries again.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL settings rejected: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/state" "$T/s"
cat > "$T/bin/settings" <<'X'
#!/bin/sh
echo "$*" >> "$FAKE/calls"
case "$1" in
  get) cat "$FAKE/s/$2.$3" 2>/dev/null || echo null ;;
  put) case "$3" in network_recommendations_enabled) echo "java.lang.IllegalArgumentException: write rejected" >&2; exit 1 ;; esac
       printf '%s\n' "$4" > "$FAKE/s/$2.$3" ;;
esac
X
printf '#!/bin/sh\ncat "$FAKE/fp" 2>/dev/null\n' > "$T/bin/getprop"
chmod +x "$T/bin/settings" "$T/bin/getprop"
echo "OnePlus/CPH2745/OP611FL1:16/A" > "$T/fp"
export PATH="$T/bin:$PATH" FAKE="$T" ASB_CONFIG_STATE="$T/state"
run() { sh -c '. "$1"; asb_ledger_settings "$2" "$3" "$4"; echo "rc=$?"' x "$ROOT/runtime/asb_apply_ledger.sh" "$@"; }

r="$(run global network_recommendations_enabled 0)"
[ "$r" = rc=1 ] || fail "rejected write reported as success: $r"
grep -qx 'global|network_recommendations_enabled|0|OnePlus/CPH2745/OP611FL1:16/A|unsupported' "$T/state/settings_rejected" || fail "refusal not remembered with its class: $(cat "$T/state/settings_rejected")"
: > "$T/calls"
r="$(run global network_recommendations_enabled 0)"
[ "$r" = rc=1 ] || fail "skipped write reported as success: $r"
[ -s "$T/calls" ] && fail "settings called again for a known refusal: $(cat "$T/calls")"
tail -1 "$T/state/apply_ledger" | grep 'unsupported|key absent on this ROM - not retried' >/dev/null || fail "skip of an absent key not filed as unsupported: $(tail -1 "$T/state/apply_ledger")"
# V66 dev11: a refusal of a key that exists keeps its class on the skipped boots too, and a
# list written by an older build (four fields) still means "refused".
printf 'global|older_key|1|OnePlus/CPH2745/OP611FL1:16/A\nglobal|refused_key|0|OnePlus/CPH2745/OP611FL1:16/A|not_writable\n' >> "$T/state/settings_rejected"
: > "$T/calls"
run global older_key 1 >/dev/null; tail -1 "$T/state/apply_ledger" | grep 'not_writable|rejected before on this ROM build - not retried' >/dev/null || fail "an old-format entry was not honoured"
run global refused_key 0 >/dev/null; tail -1 "$T/state/apply_ledger" | grep 'not_writable|rejected before on this ROM build - not retried' >/dev/null || fail "a refusal lost its class"
[ -s "$T/calls" ] && fail "settings called for remembered keys: $(cat "$T/calls")"
# Other keys are unaffected.
r="$(run global wifi_scan_throttle_enabled 1)"
[ "$r" = rc=0 ] || fail "accepted write broken: $r"
# A different value, or a different ROM build, is tried again.
: > "$T/calls"; run global network_recommendations_enabled 1 >/dev/null
grep -q '^put global network_recommendations_enabled 1' "$T/calls" || fail "another value not tried"
echo "OnePlus/CPH2745/OP611FL1:16/B" > "$T/fp"
: > "$T/calls"; run global network_recommendations_enabled 0 >/dev/null
grep -q '^put global network_recommendations_enabled 0' "$T/calls" || fail "not retried after an OTA"
# fix221: the key that does not exist on the ROM (empty read-back before AND after the
# failed write - ColorOS 16 refuses to create unknown keys) is filed as unsupported,
# not as a refusal: it is not a permission problem, and asbdiag lists it apart.
tail -1 "$T/state/apply_ledger" | grep 'unsupported|key absent on this ROM' >/dev/null \
  || fail "absent key not filed as unsupported: $(tail -1 "$T/state/apply_ledger")"
# A key that EXISTS but refuses the write is still a refusal.
echo 1 > "$T/s/global.network_recommendations_enabled"
echo "OnePlus/CPH2745/OP611FL1:16/C" > "$T/fp"
run global network_recommendations_enabled 0 >/dev/null
tail -1 "$T/state/apply_ledger" | grep 'not_writable|write rejected' >/dev/null \
  || fail "existing-key refusal no longer filed as not_writable: $(tail -1 "$T/state/apply_ledger")"
rm -f "$T/s/global.network_recommendations_enabled"
# A value the ROM stored in another form did take: not remembered as a refusal.
cat > "$T/bin/settings" <<'X'
#!/bin/sh
echo "$*" >> "$FAKE/calls"
case "$1" in
  get) cat "$FAKE/s/$2.$3" 2>/dev/null || echo null ;;
  put) printf '%s\n' "${4%.0}" > "$FAKE/s/$2.$3"; [ "${4%.0}" = "$4" ] || exit 1 ;;
esac
X
chmod +x "$T/bin/settings"
run global some_scale 1.0 >/dev/null
grep -q '|some_scale|' "$T/state/settings_rejected" && fail "a normalised value was remembered as refused"
# A new install forgets the list.
grep -q '^rm -f /data/adb/asb/settings_rejected' "$ROOT/common/install.sh" || fail "install keeps old refusals"
echo "PASS settings rejected: a refused key is asked once per ROM build"
)

t_uevent_accounting_contract() (
# Uevent accounting contract: every drained uevent is bucketed by subsystem and exposed
# in the metrics file, so a 14258-event capture names its own source instead of leaving
# a 40x wake-rate anomaly unexplained (CPH2745 one-hour capture, V65).
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/src/asb_governor.c"
fail() { echo "FAIL uevent accounting contract: $*" >&2; exit 1; }

[ -f "$SRC" ] || fail 'src/asb_governor.c missing'

# --- source pins ---
grep -qF 'uevent_by_subsys=\"' "$SRC" || fail 'metrics line uevent_by_subsys missing'
grep -qF 'uevent_events_total=' "$SRC" || fail 'metrics line uevent_events_total missing'
grep -qF 'g_uev_by_src[cur != -1 ? ASB_UEV_DISPLAY : uevent_bucket(ubuf, un)]++' "$SRC" \
  || fail 'drain loop does not bucket by the parser verdict'
grep -qF 'drained < 64' "$SRC" || fail 'drain cap changed'
grep -qF '"display", "power_supply", "net", "sound", "usb", "thermal", "wakeup", "other"' "$SRC" \
  || fail 'bucket name table changed'
# The old recv-inside-parser shape must not come back: it discarded the source.
if grep -q 'parse_uevent_screen(' "$SRC"; then
  fail 'old parse_uevent_screen() is back - it threw the event source away'
fi

# --- executable C fixture: the REAL parser and bucket against synthetic uevents ---
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
{
  echo '#include <stdio.h>'
  echo '#include <string.h>'
  sed -n '/^\/\* Uevent bookkeeping: the epoll wake counter/,/^static unsigned long g_uev_events_total = 0;$/p' "$SRC"
  sed -n '/^static int parse_uevent_screen_buf(char \*buf, int n) {$/,/^}$/p' "$SRC"
  sed -n '/^static asb_uev_src_t uevent_bucket(const char \*buf, int n) {$/,/^}$/p' "$SRC"
} > "$TMP/extracted.c"
grep -q 'ASB_UEV_COUNT' "$TMP/extracted.c" || fail 'enum block not extracted'
grep -q 'parse_uevent_screen_buf' "$TMP/extracted.c" || fail 'parser not extracted'
grep -q 'uevent_bucket' "$TMP/extracted.c" || fail 'bucket not extracted'

cat >> "$TMP/extracted.c" <<'EOF'
static int fails = 0;
#define CHECK(cond, msg) do { if (!(cond)) { printf("FAIL: %s\n", msg); fails++; } } while (0)
int main(void) {
    /* The suspected storm source: fuel-gauge chatter. Not a screen event. */
    char e1[] = "change@/devices/platform/soc/power_supply\0ACTION=change\0SUBSYSTEM=power_supply\0POWER_SUPPLY_STATUS=Discharging\0";
    int n1 = sizeof(e1) - 1;
    CHECK(parse_uevent_screen_buf(e1, n1) < 0, "power_supply must not be a screen event");
    CHECK(uevent_bucket(e1, n1) == ASB_UEV_POWER, "power_supply bucket");

    /* Display on via drm. */
    char e2[] = "change@/devices/platform/soc/drm\0ACTION=change\0SUBSYSTEM=drm\0BLANK=0\0";
    int n2 = sizeof(e2) - 1;
    CHECK(parse_uevent_screen_buf(e2, n2) == 1, "drm BLANK=0 must be screen ON");
    CHECK(uevent_bucket(e2, n2) == ASB_UEV_DISPLAY, "drm bucket");

    /* Display off via backlight brightness. */
    char e3[] = "change@/x\0SUBSYSTEM=backlight\0brightness=0\0";
    int n3 = sizeof(e3) - 1;
    CHECK(parse_uevent_screen_buf(e3, n3) == 0, "backlight brightness=0 must be screen OFF");
    /* A display event with no power marker - the kind sent as the screen powers on - is
     * "changed, re-read" (-2), not "off": reading it as off is why screen ON was never seen. */
    {
        char e7[] = "change@/devices/platform/soc/drm/card0\0ACTION=change\0SUBSYSTEM=drm\0HOTPLUG=1\0";
        CHECK(parse_uevent_screen_buf(e7, sizeof(e7) - 1) == -2, "drm event without marker must be 'changed' (-2)");
        CHECK(uevent_bucket(e7, sizeof(e7) - 1) == ASB_UEV_DISPLAY, "unmarked drm event still buckets as display");
    }
    CHECK(uevent_bucket(e3, n3) == ASB_UEV_DISPLAY, "backlight bucket");

    /* A modem link appearing - the rmnet_data3 case from the field log. */
    char e4[] = "add@/devices/virtual/net/rmnet_data3\0ACTION=add\0SUBSYSTEM=net\0INTERFACE=rmnet_data3\0";
    CHECK(uevent_bucket(e4, sizeof(e4) - 1) == ASB_UEV_NET, "net bucket");
    CHECK(parse_uevent_screen_buf(e4, sizeof(e4) - 1) < 0, "net must not be a screen event");

    /* Unknown and missing subsystems land in OTHER, never crash, never display. */
    char e5[] = "add@/x\0SUBSYSTEM=rfkill\0";
    CHECK(uevent_bucket(e5, sizeof(e5) - 1) == ASB_UEV_OTHER, "rfkill -> other");
    char e6[] = "add@/x\0ACTION=add\0DEVPATH=/devices/foo\0";
    CHECK(uevent_bucket(e6, sizeof(e6) - 1) == ASB_UEV_OTHER, "no SUBSYSTEM -> other");
    CHECK(parse_uevent_screen_buf(e6, sizeof(e6) - 1) < 0, "no display marker -> not screen");

    /* The accounting shape itself: counters increment the way the drain loop does. */
    g_uev_by_src[uevent_bucket(e1, n1)]++;
    g_uev_events_total++;
    CHECK(g_uev_by_src[ASB_UEV_POWER] == 1, "bucket counter increments");
    CHECK(g_uev_events_total == 1, "total counter increments");

    for (int i = 0; i < ASB_UEV_COUNT; i++)
        CHECK(g_uev_src_name[i][0] != '\0', "every bucket has a name");

    if (fails) return 1;
    printf("uevent accounting fixture: OK\n");
    return 0;
}
EOF

CC="${CC:-}"
[ -n "$CC" ] || CC="$(command -v gcc || command -v clang)" || fail 'no host compiler'
"$CC" -O2 -Wall -Wextra -Werror -o "$TMP/uevfix" "$TMP/extracted.c" || fail 'fixture build failed'
"$TMP/uevfix" || fail 'fixture run failed'

echo 'uevent accounting contract: OK'
)

t_uevent_park_runtime() (
# Runtime (fix118): with Android's display state watched, the uevent socket stays parked.
#
# An OP15 night delivered 250-500 kernel uevents an hour to the governor (AOD pulses,
# battery, thermal, "other"), each one a wakeup to discard it. Once the display-state
# waiter is live it reports every wake, so the socket is parked with the screen off as well;
# the wake keys keep listening as the backstop and still leave epoll while the screen is
# on (the touch panel's node would wake the loop on every frame). Without the waiter the
# old behaviour is exact. Executable fixture: the REAL uev_park()/uev_unpark() and wake-key
# parking cut out of asb_governor.c, against a real epoll set.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL uevent park: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP uevent park: no C compiler"; exit 0; }
_a="$(grep -n '^static int           g_uev_parked = 0;' "$G" | cut -d: -f1)"
_b="$(awk '/^static void uev_unpark\(/{f=1} f&&/^}/{print NR; exit}' "$G")"
[ -n "$_a" ] && [ -n "$_b" ] || fail "park code not found"
sed -n "${_a},${_b}p" "$G" | sed -e '/^static void wake_keys_open(int epfd) {$/,/^}$/d' -e '/^static int touch_open(void) {$/,/^}$/d' > "$T/p.c"

cat > "$T/t.c" <<'X'
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <linux/input.h>
static volatile int g_disp_waiter_up = 0;
#include "p.c"
static int in_epoll(int ep, int fd) {
    struct epoll_event e; memset(&e, 0, sizeof(e)); e.events = EPOLLIN; e.data.fd = fd;
    if (epoll_ctl(ep, EPOLL_CTL_MOD, fd, &e) == 0) return 1;
    return errno != ENOENT ? -1 : 0;
}
int main(void) {
    int bad = 0;
    #define CHECK(c, msg) do { if (!(c)) { printf("%s\n", msg); bad = 1; } } while (0)
    int ep = epoll_create1(0);
    int u[2], k[2]; if (pipe2(u, O_NONBLOCK) || pipe2(k, O_NONBLOCK)) return 1;
    int ue = u[0];
    struct epoll_event e; memset(&e, 0, sizeof(e)); e.events = EPOLLIN;
    e.data.fd = ue; epoll_ctl(ep, EPOLL_CTL_ADD, ue, &e);
    g_wake_key_fd[0] = k[0]; g_wake_key_touch[0] = 1; g_wake_key_n = 1;
    e.data.fd = k[0]; epoll_ctl(ep, EPOLL_CTL_ADD, k[0], &e);

    /* no waiter: screen on parks both, screen off unparks both (old behaviour) */
    uev_park(ep, ue);
    CHECK(g_uev_parked == 1 && in_epoll(ep, ue) == 0 && in_epoll(ep, k[0]) == 0, "screen on did not park socket+keys");
    uev_unpark(ep, ue);
    CHECK(g_uev_parked == 0 && in_epoll(ep, ue) == 1 && in_epoll(ep, k[0]) == 1, "screen off did not unpark socket+keys");

    /* waiter live: screen on parks both; screen off brings back the keys only */
    g_disp_waiter_up = 2;
    uev_park(ep, ue);
    CHECK(g_uev_parked == 1 && in_epoll(ep, ue) == 0 && in_epoll(ep, k[0]) == 0, "screen on (waiter) did not park");
    uev_unpark(ep, ue);
    CHECK(g_uev_parked == 1 && in_epoll(ep, ue) == 0, "screen off unparked the uevent socket although the waiter is live");
    CHECK(in_epoll(ep, k[0]) == 1, "screen off (waiter) left the wake keys out");
    uev_park(ep, ue);
    CHECK(in_epoll(ep, k[0]) == 0, "screen on (waiter) left the touch panel's wake-key node in epoll");
    uev_unpark(ep, ue);
    /* waiter gone: the next screen-off path gives the socket back */
    g_disp_waiter_up = -1;
    uev_unpark(ep, ue);
    CHECK(g_uev_parked == 0 && in_epoll(ep, ue) == 1, "socket not given back after the waiter went away");
    return bad;
}
X
"$CC" -std=gnu99 -Wall -Wno-unused-function -o "$T/t" "$T/t.c" -I"$T" 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
echo "PASS uevent park: socket parked while Android reports wakes, keys as backstop"
)

t_uninstall_dsp_prop_cleanup_contract() (
# Contract: uninstalling the module removes its own persistent properties and nothing else.
#
# A field report on V64 found persist.vendor.asb.dsp.* surviving uninstall under
# /data/property, because asb_audio_apply.sh writes them with its own resetprop helpers
# that bypass asb_persist_safe - so baseline.txt never saw them and nothing deleted them.
# The fix deletes the persist.asb.* / persist.vendor.asb.* namespaces wholesale.
#
# This test extracts the sed selector straight from uninstall.sh (not a copy of it) and
# runs it against a representative getprop dump, so the test fails the moment the
# selector in the script stops matching the namespace - or starts matching anything wider.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
UNINSTALL="$ROOT/uninstall.sh"
fail() { echo "FAIL uninstall dsp cleanup: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }

[ -f "$UNINSTALL" ] || fail "uninstall.sh not found"

# The cleanup must exist, delete persistently (-p --delete, not just the in-memory value),
# and run while resetprop is still available.
need "$UNINSTALL" 'resetprop -p --delete'
need "$UNINSTALL" 'persist\.\(vendor\.\)'
need "$UNINSTALL" 'command -v resetprop'

# Pull the real selector line out of the script.
SED_LINE="$(grep -F 'sed -n' "$UNINSTALL" | grep -F 'persist' | head -1)"
[ -n "$SED_LINE" ] || fail "namespace selector sed line not found in uninstall.sh"
SED_EXPR="$(printf '%s\n' "$SED_LINE" | sed -n "s/.*sed -n '\([^']*\)'.*/\1/p")"
[ -n "$SED_EXPR" ] || fail "could not extract sed expression from: $SED_LINE"

# Representative getprop dump: both ASB namespaces, plus neighbours that must survive.
#  - persist.vendor.audio.*   : vendor audio props, restored via baseline, not ours to delete
#  - persist.asbd.evil        : a prop that merely starts with the same letters
#  - persist.sys.oplus.*      : OEM props handled by their own stale-prop list
DUMP='
[persist.asb.dsp.enable]: [1]
[persist.asb.dsp.route]: [bt]
[persist.asb.force_disableabsvol]: [1]
[persist.vendor.asb.dsp.gain_mb]: [2500]
[persist.vendor.asb.dsp.bass_db]: [4]
[persist.vendor.asb.dsp.comp_ratio_x10]: [60]
[persist.vendor.asb.dsp.ceiling_mb]: [1800]
[persist.vendor.audio.hifi]: [true]
[persist.vendor.audio.fluence.voicecall]: [true]
[persist.asbd.evil]: [1]
[persist.sys.oplus.athena.reclaim_enable]: [1]
[ro.build.fingerprint]: [x]
'
MATCHED="$(printf '%s\n' "$DUMP" | sed -n "$SED_EXPR")"

for _p in persist.asb.dsp.enable persist.asb.dsp.route persist.asb.force_disableabsvol \
          persist.vendor.asb.dsp.gain_mb persist.vendor.asb.dsp.bass_db \
          persist.vendor.asb.dsp.comp_ratio_x10 persist.vendor.asb.dsp.ceiling_mb; do
  printf '%s\n' "$MATCHED" | grep -Fx "$_p" >/dev/null || fail "selector misses ASB prop: $_p"
done
for _p in persist.vendor.audio.hifi persist.vendor.audio.fluence.voicecall \
          persist.asbd.evil persist.sys.oplus.athena.reclaim_enable; do
  printf '%s\n' "$MATCHED" | grep -F "$_p" >/dev/null && fail "selector wrongly catches foreign prop: $_p"
done

# Every selected name must carry the asb. marker after the optional vendor. segment -
# belt-and-braces against a future edit widening the pattern.
printf '%s\n' "$MATCHED" | while IFS= read -r _m; do
  [ -n "$_m" ] || continue
  case "$_m" in
    persist.asb.*|persist.vendor.asb.*) ;;
    *) echo "FAIL uninstall dsp cleanup: matched non-ASB prop: $_m" >&2; exit 1 ;;
  esac
done

echo "PASS uninstall dsp cleanup contract"
)

t_v65_efficiency_contract() (
# Contract: the V65 efficiency pass must keep expensive boot operations opt-in and
# must not reintroduce high-frequency screen-off polling.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SERVICE="$ROOT/service.sh"
GOV="$ROOT/src/asb_governor.c"
fail() { echo "FAIL V65 efficiency contract: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }
line_of() { grep -nF "$2" "$1" | head -1 | cut -d: -f1; }

# A full zram reset performs swapoff/writeback.  It must never run solely because
# the VM feature is enabled on a device that already owns a usable zram policy.
need "$SERVICE" 'allow_zram_rebuild'
zram_guard="$(line_of "$SERVICE" 'allow_zram_rebuild')"
zram_swapoff="$(line_of "$SERVICE" 'swapoff /dev/block/zram0')"
[ -n "$zram_guard" ] && [ -n "$zram_swapoff" ] && [ "$zram_guard" -lt "$zram_swapoff" ] \
  || fail 'zram rebuild is not guarded before swapoff'

# Destructive background trimming and init service stops can induce package/service
# restarts.  They must have explicit local opt-in gates.
need "$SERVICE" 'allow_disruptive_bg_trim'
need "$SERVICE" 'allow_service_stops'

# The observer must not run package-manager/dumpsys/appops work while the screen is
# on, and the screen-off interval must be at least an hour between expensive passes.
# Wall-clock gates (an awake-time sleep of 1800 s took ~12 h on a phone that sleeps well):
# watchdogs every 30 min, the expensive screen-off pass at most once per hour.
need "$SERVICE" '[ $(( _ho_now - _wd_last )) -ge 1800 ] 2>/dev/null || continue'
need "$SERVICE" '[ $(( _ho_now - _ho_last )) -ge 3600 ] 2>/dev/null || continue'

# DSP route correction is a fallback poll; normal setting changes still signal the
# attacher immediately.  A 60-second cadence prevents permanent 20-second IPC churn.
need "$SERVICE" 'sleep 60'
need "$SERVICE" 'pkill -USR1 -f asb_dsp_attach'

# The deferred core worker must avoid the broad profile fan-out and use only its
# narrow CPU setup path, preventing duplicate CPU/GPU/VM/network/Wi-Fi/UX writes.
core_start="$(line_of "$SERVICE" 'asb_apply_deferred_core_boot() {')"
core_end="$(line_of "$SERVICE" 'apply_doze() {')"
[ -n "$core_start" ] && [ -n "$core_end" ] || fail 'could not locate deferred core worker'
if sed -n "${core_start},${core_end}p" "$SERVICE" | grep -E '^[[:space:]]*asb_apply_profile_once([[:space:]]|$)' >/dev/null; then
  fail 'deferred core worker still uses broad profile fan-out'
fi
need "$SERVICE" 'asb_feature_enabled CPU && asb_cpu_cluster_init'
# On devices with the native Smart governor, boot must return after native ownership is
# confirmed; the legacy multi-write shell convergence is available only as an explicit opt-in.
need "$SERVICE" 'allow_boot_shell_policy'
need "$SERVICE" 'post_boot_core_policy_native_only'
boot_guard="$(line_of "$SERVICE" 'allow_boot_shell_policy')"
boot_load="$(sed -n "${core_start},${core_end}p" "$SERVICE" | grep -nE '^[[:space:]]*asb_load_profile([[:space:]]|$)' | head -1 | cut -d: -f1)"
[ -n "$boot_guard" ] && [ -n "$boot_load" ] || fail 'boot shell-policy guard missing'

# Native screen-off cadence must remain materially slower than the active loop.
# The 45-second deep-idle and 60-second verified Quiet Night intervals leave display/socket
# events epoll-driven; they must not regress to the older high-frequency idle sampling.
need "$GOV" '#define TIMER_IDLE_S   10'
need "$GOV" '#define TIMER_DEEP_S   45'
need "$ROOT/config/governor.conf" 'quiet_tick_s=60'
need "$GOV" 'screen-on, socket and display uevents remain independently epoll-driven'
need "$GOV" 'expected_samples = dur / (TIMER_DEEP_S'

echo 'PASS V65 efficiency contract'
)

t_screenoff_class_stretch_runtime() (
# Runtime (field log 16729), the screen-off classifier and the capture's copy of it:
#  * the rx baseline belongs to the current screen-off stretch - one left from before it (the
#    previous run, an hour earlier, screen-on traffic in between) is replaced, not compared;
#  * "noisy" uses the same awake bar as asbdiag and the phase table legend (> 15 %);
#  * the full-day recorder writes a class row once per classifier observation (ts= changes),
#    only when that observation lies inside the current screen-off stretch.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SC="$ROOT/runtime/asb_screenoff_class.sh"; FD="$ROOT/tools/logkit/asb_log_full_day.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL screen-off class stretch: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/net/rmnet_data0/statistics" "$T/ps/battery"
printf '#!/bin/sh\ncase "$1" in deviceidle) echo false ;; esac\nexit 0\n' > "$T/bin/dumpsys"; chmod +x "$T/bin/dumpsys"
echo 0 > "$T/ps/battery/online"
rx() { echo "$1" > "$T/net/rmnet_data0/statistics/rx_bytes"; }
cls() {   # awake window_min
  printf 'awake_pct_screenoff=%s\nawake_window_min=%s\n' "$1" "$2" > "$T/state"
  PATH="$T/bin:$PATH" ASB_SCREENOFF_OUT="$T/class" ASB_SCREENOFF_HIST="$T/hist" ASB_SCREENOFF_STATE="$T/state" \
    ASB_SCREENOFF_SUPPLY="$T/ps" ASB_SCREENOFF_NET="$T/net" ASB_SCREENOFF_RX="$T/rx" MODDIR="$T" sh "$SC" >/dev/null 2>&1
  sed -n 's/^class=//p' "$T/class"
}
now="$(date +%s)"
# A baseline from before this 30-minute stretch (an old one-number file, then one 2 h old):
# 600 MiB received meanwhile is not screen-off transfer.
rx 1000; echo 1000 > "$T/rx"
rx 629146600; [ "$(cls 3 30)" = quiet ] || f "an old-format baseline counted: $(cat "$T/class")"
echo "1000 $((now - 7200))" > "$T/rx"
[ "$(cls 3 30)" = quiet ] || f "a baseline older than the stretch counted: $(cat "$T/class")"
read -r b bt _bt < "$T/rx"; [ "$b" = 629146600 ] && [ "$bt" -ge "$now" ] 2>/dev/null || f "baseline not reset to this run: $(cat "$T/rx")"
# Inside the stretch, a megabyte or more is transfer.
rx 640000000; [ "$(cls 3 31)" = network ] || f "transfer inside the stretch missed: $(cat "$T/class")"
# Without the governor's window only a baseline within one classifier cadence is used.
echo "1000 $((now - 7200))" > "$T/rx"; rx 700000000
[ "$(cls 3 0)" != network ] || f "an unplaced baseline counted without a window"
# One awake bar: 15 % is still quiet, 16 % is noisy (the legend says > 15 %).
rx 700000000; echo "700000000 $now" > "$T/rx"
[ "$(cls 15 40)" = quiet ] || f "15 % awake is noisy: $(cat "$T/class")"
[ "$(cls 17 40)" = noisy ] || f "17 % awake is quiet (field log: 'valid night reference' at 17 %): $(cat "$T/class")"
grep -q '^ASB_SCREENOFF_NOISY_AWAKE_PCT=15$' "$SC" || f "classifier bar is not the shared 15"
# A VPN tunnel that is only up does not make the stretch "network" (proxy apps keep tun0 up all
# day); its own bytes do, and the reason still names an idle tunnel. Mobile-only data is "mobile".
mkdir -p "$T/net/tun0/statistics"; echo 5000 > "$T/net/tun0/statistics/rx_bytes"
rx 700000000; echo "700000000 $now 5000" > "$T/rx"
[ "$(cls 3 45)" = quiet ] || f "an idle tunnel labelled the stretch: $(cat "$T/class")"
grep -q '^reason=.*VPN tunnel up, idle$' "$T/class" && grep -q '^tunnel=1$' "$T/class" && grep -q '^network_kind=none$' "$T/class" || f "idle tunnel not named: $(cat "$T/class")"
[ "$(cls 20 46)" = noisy ] && grep -q 'VPN tunnel up, idle' "$T/class" || f "noisy with an idle tunnel: $(cat "$T/class")"
echo 9000000 > "$T/net/tun0/statistics/rx_bytes"; rx 712000000
[ "$(cls 3 47)" = network ] && grep -q '^network_kind=tunnel$' "$T/class" && grep -q '^reason=VPN tunnel moved data' "$T/class" || f "tunnel transfer: $(cat "$T/class")"
rx 730000000
[ "$(cls 3 48)" = network ] && grep -q '^network_kind=mobile$' "$T/class" && grep -q '^reason=active mobile transfer' "$T/class" || f "mobile transfer beside an idle tunnel: $(cat "$T/class")"
rm -rf "$T/net/tun0"
grep -q '>15% = something holds the CPU' "$FD" || f "phase legend bar changed without the classifier"

# The recorder's copy: functions as the full-day recorder defines them.
awk '/^[a-z_][a-z0-9_]*\(\) *\{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$FD" > "$T/fns.sh"
mkdir -p "$T/out"
out="$(LK_OUT_DIR="$T/out" ASB_LK_SCREENOFF_CLASS="$T/c" sh -c '
  set -u
  . "$0"; T="$1"; LK_START_EPOCH=100
  w() { printf "class=%s\nreason=r\nawake_pct=3\nwindow_min=%s\nts=%s\n" "$1" "$2" "$3" > "$T/c"; }
  lk_screenoff_class_trace_header
  n=$(date +%s)
  w quiet 50 $((n - 100))
  LK_SCREEN_LAST_ON_TS=$((n - 50))       # the screen was on after that reading: an earlier stretch
  lk_capture_screenoff_class_row sleep
  w quiet 50 $((n - 10))
  lk_capture_screenoff_class_row sleep; lk_capture_screenoff_class_row sleep; lk_capture_screenoff_class_row idle
  lk_capture_screenoff_class_row active  # never for a screen-on phase
  w network 60 $((n + 600))              # not in the future either
  lk_capture_screenoff_class_row sleep
  w network 61 $((n - 5))
  lk_capture_screenoff_class_row sleep
  LK_SC_LAST_TS=""                        # a restarted recorder reads its last reading back
  lk_capture_screenoff_class_row sleep
  grep -v "^#" "$LK_OUT_DIR/screenoff_class_trace.tsv"
' "$T/fns.sh" "$T" 2>&1)"
[ "$(printf '%s\n' "$out" | grep -c '|')" = 2 ] || f "rows (want one per observation inside the stretch): $out"
printf '%s\n' "$out" | head -1 | grep -qE '^[0-9]+\|sleep\|quiet\|3\|50\|\|r\|[0-9]+$' || f "row layout: $out"
printf '%s\n' "$out" | sed -n 2p | grep -q '|network|3|61|' || f "the next observation: $out"
[ "$fail" = 0 ] && echo "PASS screen-off class stretch: baseline per stretch, one 15 % awake bar, a tunnel counts by its bytes not its presence (tunnel/mobile kind), one capture row per classifier observation inside the stretch"
exit "$fail"
)

t_wakelock_bs_fallback_runtime() (
# Runtime (field log 16729): without debugfs, wakelock_top came from batterystats with the
# "(N times)" count dropped - asbdiag printed "0x" on every row - and the rows in dump order.
# The fallback now writes name|ms|times like the debugfs path, longest hold first, with the
# multicast total kept apart after the kernel sources and its missing count left empty.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock bs fallback: $*" >&2; fail=1; }
cat > "$T/bs" <<'B'
All kernel wake locks:
  Kernel Wake lock rmnet_ctl: 2m 28s 808ms (311 times) realtime
  Kernel Wake lock PowerManagerService.WakeLocks: 7m 38s 441ms (1204 times) realtime
  Kernel Wake lock hbp_ws: 41s 228ms (9 times) realtime
  Kernel Wake lock 1994000.qcom,qup_uart: 1h 2m 4s 217ms (1 time) realtime
  Kernel Wake lock PowerManagerService.WakeLocks: 1m 0s 1ms (3 times) realtime
  Total WiFi Multicast wakelock time: 2h 15m 7s 799ms
B
{ sed -n '/^_wl_bs_ms() {/,/^}/p' "$SRC"; sed -n '/^asb_wl_snapshot_bs() {/,/^}/p' "$SRC"; } > "$T/fns.sh"
grep -q '^asb_wl_snapshot_bs() {' "$T/fns.sh" || f "fallback functions not found"
( _has() { return 0; }; _wl_bs_dump() { cat "$T/bs"; }; D="$T"; STATE="$T/wakelock_top"
  . "$T/fns.sh"; asb_wl_snapshot_bs ) || f "fallback returned failure"
exp='1994000.qcom,qup_uart|3724217|1
PowerManagerService.WakeLocks|458441|1204
rmnet_ctl|148808|311
hbp_ws|41228|9
WiFi-Multicast|8107799|'
[ "$(cat "$T/wakelock_top" 2>/dev/null)" = "$exp" ] || f "rows: $(cat "$T/wakelock_top" 2>/dev/null)"
# asbdiag reads the same file: counts are shown, the empty multicast count is not a "0x".
D2="$ROOT/tools/asb_diag.sh"
body="$(sed -n '/^if \[ -s \/data\/adb\/asb\/wakelock_top \]; then/,/^fi/p' "$D2" | sed "s#/data/adb/asb/wakelock_top#$T/wakelock_top#g")"
out="$(P() { printf '%s\n' "$*"; }; NOTE() { :; }; eval "$body")"
printf '%s\n' "$out" | grep -qF 'PowerManagerService.WakeLocks  ·  458s  ·  1204x' || f "asbdiag row: $out"
printf '%s\n' "$out" | grep -F 'WiFi-Multicast' | grep -q '0x' && f "multicast printed with a count: $out"
printf '%s\n' "$out" | grep -qF 'WiFi-Multicast  ·  8107s' || f "multicast row: $out"
[ "$fail" = 0 ] && echo "PASS wakelock bs fallback: name|ms|times sorted by held time, counts kept, multicast without a fake 0x"
exit "$fail"
)

t_wakelock_fitness_runtime() (
# Runtime: wakelock_fitness=limit denies WAKE_LOCK to fitness apps seen holding one, and
# protect gives back exactly the mode each had before. Watch companions are never touched,
# and the choice works without wakelock_action and below the awake-share bar.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock fitness: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
case "$1" in
  batterystats) cat <<'B'
  All partial wake locks:
  Wake lock u0a493 PedometerLib:tag: 4m 4s 955ms (3 times) max=150727 actual=296015 realtime
  Wake lock u0a432 *job*e/@androidx.work.systemjobscheduler@com.duolingo/androidx.work.impl.background.systemjob.SystemJobService: 3m 10s 2ms (9 times) realtime
  Wake lock u0a700 SyncLoop: 1h 2m 0s 1ms (40 times) realtime
  Wake lock u0a800 Tiny: 30s 1ms (2 times) realtime
  Wake lock u0a147 CollectionLib-SigCollector: 9m 868ms (3 times) realtime
  Wake lock 1000 *alarm*: 5m 1ms (3 times) realtime
  Total WiFi Multicast wakelock time: 1h 2m 3s 4ms
B
  ;;
  power) cat <<'P'
    PARTIAL_WAKE_LOCK                 '*job*r/com.example.player/x.Job' ACQ=-2m2s223ms LONG (uid=1000 pid=6599 ws=WorkSource{ chains=WorkChain{(10901), (1000, JobScheduler)}})
    PARTIAL_WAKE_LOCK                 'Short' ACQ=-3s (uid=10800 pid=1)
P
  ;;
  activity) cat <<'A'
  #45: fg     TOP  LCMNFU  ---- 1234:com.android.launcher/u0a12
  #30: prcp   FGS  ----    ---- 4567:com.example.player/u0a901
  #20: cch+ 5 CEM  ----    ---- 5678:com.example.sync/u0a700
A
  ;;
  deviceidle) echo false ;;
  wifi) cat <<'W'
Multicast Locks held:
    Multicaster{mdns-discovery uid=10700}
    Multicaster{CastDiscovery uid=10950}
    Multicaster{NearbyMediums uid=1000}
W
  ;;
esac
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
cat <<'L'
package:com.sec.android.app.shealth uid:10493
package:com.duolingo uid:10432
package:com.example.sync uid:10700
package:com.example.tiny uid:10800
package:com.example.player uid:10901
package:com.example.cast uid:10950
L
S
cat > "$T/bin/am" <<'S'
#!/bin/sh
echo "$*" >> "$AM_LOG"
S
cat > "$T/bin/appops" <<'S'
#!/bin/sh
# Stateful: get answers what set stored, so the recorded "previous mode" is real.
echo "appops $*" >> "$AM_LOG"
case "$1" in
  get) m="$(sed -n "s/^$2 $3 //p" "$OPS" 2>/dev/null | tail -1)"
       if [ -n "$m" ]; then echo "$3: $m; time=+1h"; else echo "No operations."; fi ;;
  set) echo "$2 $3 $4" >> "$OPS" ;;
esac
S
chmod +x "$T/bin/"*
cat >> "$T/bin/pm" <<'S'
echo "package:com.google.android.apps.wearables.watch uid:10960"
echo "package:com.strava.idle uid:10961"
S
# A watch companion holding a long wakelock too.
sed -i 's/^  Wake lock u0a700 SyncLoop/  Wake lock u0a960 WatchSync: 5m 0s 1ms (4 times) realtime\n  Wake lock u0a700 SyncLoop/' "$T/bin/dumpsys"
run() {
  printf 'wakelock_action=0\nwakelock_fitness=%s\n' "$1" > "$T/mod/config/governor.conf"
  printf 'awake_pct_screenoff=5\nawake_window_min=90\n' > "$T/state"
  OPS="$T/ops" AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
    sh "$SRC" >/dev/null 2>&1
}
A="$T/d/wakelock_apps"

run protect
grep -q 'WAKE_LOCK' "$T/am.log" 2>/dev/null && f "protect touched WAKE_LOCK"
grep -q '^com.sec.android.app.shealth|244|0|protected$' "$A" || f "pedometer not protected under protect"

# The user had already set the pedometer to allow explicitly: that mode must come back.
echo "com.sec.android.app.shealth WAKE_LOCK allow" > "$T/ops"
run limit
grep -q 'appops set com.sec.android.app.shealth WAKE_LOCK ignore' "$T/am.log" || f "limit did not deny the pedometer"
# Proactive: an installed fitness app that held nothing is limited too.
grep -q 'appops set com.strava.idle WAKE_LOCK ignore' "$T/am.log" || f "installed fitness app not limited proactively"
grep -q '^com.sec.android.app.shealth|244|0|limited$' "$A" || f "verdict not limited"
grep -qx 'com.sec.android.app.shealth|allow' "$T/d/wakelock_fitness_limited" || f "previous mode not recorded"
grep -q 'wearables.watch WAKE_LOCK' "$T/am.log" && f "watch companion touched"
grep -q 'set-standby-bucket' "$T/am.log" && f "generic restriction ran with wakelock_action=0"
run limit
[ "$(grep -c 'set com.sec.android.app.shealth WAKE_LOCK ignore' "$T/am.log")" = 1 ] || f "denied twice"

: > "$T/am.log"
run protect
grep -q 'appops set com.sec.android.app.shealth WAKE_LOCK allow' "$T/am.log" || f "protect did not restore the recorded mode"
[ -f "$T/d/wakelock_fitness_limited" ] && f "record kept after protect"

# An app someone else already set to ignore is not ours to record or undo.
echo "com.sec.android.app.shealth WAKE_LOCK ignore" > "$T/ops"; : > "$T/am.log"
run limit
grep -q "^com.sec.android.app.shealth|" "$T/d/wakelock_fitness_limited" 2>/dev/null && f "recorded an app that was already ignored"
grep -q 'set com.sec.android.app.shealth WAKE_LOCK' "$T/am.log" && f "re-set an externally ignored app"

# Enforcement is verified. A lock PowerManager still honours (LONG, not DISABLED) after the
# op was set means the ROM ignores the op: reported as limit_ignored, never as "limited".
echo "com.sec.android.app.shealth WAKE_LOCK allow" > "$T/ops"; rm -f "$T/d/wakelock_fitness_limited" "$T/d/wakelock_fitness_ignored"
run limit
grep -q '^com.sec.android.app.shealth|244|0|limited$' "$A" || f "first pass after limiting must say limited"
sed -i "s/^    PARTIAL_WAKE_LOCK                 'Short'/    PARTIAL_WAKE_LOCK                 'PedometerLib:tag' ACQ=-17m49s LONG (uid=10493 pid=21501)\n    PARTIAL_WAKE_LOCK                 'Short'/" "$T/bin/dumpsys"
# A lock taken BEFORE the op was set proves nothing (the owner's test17 card said "ROM ignores
# it" seconds after Strict was chosen, for a 4-minute-old PedometerLib lock).
run limit
grep -q '^com.sec.android.app.shealth|244|1|limited$' "$A" || f "a lock older than the limit was taken as proof: $(grep shealth "$A")"
[ -s "$T/d/wakelock_fitness_ignored" ] && f "ignored recorded for a lock older than the limit"
# Set 30 minutes ago, the lock taken 17 minutes ago and still honoured: that is the proof.
awk -F'|' -v OFS='|' -v t="$(( $(date +%s) - 1800 ))" '{ $2 = t; print }' "$T/d/wakelock_fitness_reapply" > "$T/ra" && mv "$T/ra" "$T/d/wakelock_fitness_reapply"
run limit
grep -q '^com.sec.android.app.shealth|244|1|limit_ignored$' "$A" || f "a still-honoured lock after the op was not reported: $(grep shealth "$A")"
grep -qx 'com.sec.android.app.shealth' "$T/d/wakelock_fitness_ignored" || f "ignored state not recorded"
# A DISABLED lock does not hold the CPU and is not a holder.
sed -i "s/'PedometerLib:tag' ACQ=-17m49s LONG (uid=10493 pid=21501)/'PedometerLib:tag' ACQ=-17m49s LONG DISABLED (uid=10493 pid=21501)/" "$T/bin/dumpsys"
rm -f "$T/d/wakelock_fitness_ignored"
run limit
grep -q '^com.sec.android.app.shealth|244|0|limited$' "$A" || f "a DISABLED lock was counted as held: $(grep shealth "$A")"
# fix100: the system resets the op (app update, permission reset, boot sweep). The limit
# is re-asserted, the ORIGINAL mode stays on record, and a lock held while the op was
# lapsed is not taken as proof that Android ignores the op.
sed -i "s/'PedometerLib:tag' ACQ=-17m49s LONG DISABLED (uid=10493 pid=21501)/'PedometerLib:tag' ACQ=-17m49s LONG (uid=10493 pid=21501)/" "$T/bin/dumpsys"
echo "com.sec.android.app.shealth WAKE_LOCK default" >> "$T/ops"; : > "$T/am.log"
run limit
grep -q 'appops set com.sec.android.app.shealth WAKE_LOCK ignore' "$T/am.log" || f "lapsed limit not re-applied"
grep -qx 'com.sec.android.app.shealth|allow' "$T/d/wakelock_fitness_limited" || f "original mode lost on re-apply"
grep -q '^com.sec.android.app.shealth|244|1|limited$' "$A" || f "lapsed-op hold misread: $(grep shealth "$A")"
grep -qx 'com.sec.android.app.shealth' "$T/d/wakelock_fitness_ignored" 2>/dev/null && f "enforcement verdict drawn on a lapsed op"
run protect
[ -f "$T/d/wakelock_fitness_ignored" ] && f "ignored record kept after protect"
grep -q 'appops set com.sec.android.app.shealth WAKE_LOCK allow' "$T/am.log" || f "protect after re-apply did not restore allow"
# fix143: "fitness" mode, run by service.sh minutes after boot. OPlus' boot sweep reset the
# op; the limit comes back without the hourly pass, without batterystats, and a verdict
# drawn while the op had lapsed is shown as limited again.
run limit
grep -qx 'com.sec.android.app.shealth|allow' "$T/d/wakelock_fitness_limited" || f "setup: not limited"
echo "com.sec.android.app.shealth" > "$T/d/wakelock_fitness_ignored"
echo "com.sec.android.app.shealth|244|1|limit_ignored" > "$A"
echo "com.sec.android.app.shealth WAKE_LOCK default" >> "$T/ops"; : > "$T/am.log"
mkdir -p "$T/bin2"
printf '#!/bin/sh\necho "dumpsys $*" >> "$AM_LOG"\n' > "$T/bin2/dumpsys"; chmod +x "$T/bin2/dumpsys"
fit() {
  printf 'wakelock_action=0\nwakelock_fitness=%s\n' "$1" > "$T/mod/config/governor.conf"
  OPS="$T/ops" AM_LOG="$T/am.log" PATH="$T/bin2:$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
    sh "$SRC" fitness >/dev/null 2>&1
}
fit limit
grep -q 'appops set com.sec.android.app.shealth WAKE_LOCK ignore' "$T/am.log" || f "fitness mode did not re-assert the lapsed limit"
grep -q '^dumpsys' "$T/am.log" && f "fitness mode measured (dumpsys): $(cat "$T/am.log")"
grep -qx 'com.sec.android.app.shealth|allow' "$T/d/wakelock_fitness_limited" || f "fitness mode lost the original mode"
grep -qx 'com.sec.android.app.shealth' "$T/d/wakelock_fitness_ignored" 2>/dev/null && f "lapsed-op verdict kept after re-assert"
grep -qx 'com.sec.android.app.shealth|244|1|limited' "$A" || f "report verdict not corrected: $(cat "$A")"
[ -e "$T/d/wakelock_fitness_limited.reapplied" ] && f "reapplied marker left behind"
: > "$T/am.log"; fit limit
grep -q 'appops set' "$T/am.log" && f "fitness mode re-set an op already in force"
: > "$T/am.log"; fit protect
grep -q 'appops set' "$T/am.log" && f "fitness mode acted with wakelock_fitness=protect"
grep -q 'asb_wakelock_watch.sh" fitness' "$ROOT/service.sh" || f "service.sh does not run the fitness pass after boot"
run protect

grep -q 'limit_ignored)' "$ROOT/action.sh" || f "action has no wording for limit_ignored"
grep -q 'limit_ignored)' "$ROOT/tools/asb_diag.sh" || f "asbdiag has no wording for limit_ignored"
for _l in "$ROOT"/runtime/i18n/action_*.sh; do grep -q '^T_WLV_LIMIT_IGNORED=' "$_l" || f "$(basename "$_l") lacks T_WLV_LIMIT_IGNORED"; done

grep -q 'wakelock_fitness_limited' "$ROOT/uninstall.sh" || f "uninstall does not restore limited fitness apps"

[ "$fail" = 0 ] && echo "PASS wakelock fitness runtime"
exit "$fail"
)

t_wakelock_messenger_guard_runtime() (
# Runtime (fix136): the wakelock watcher never restricts a messenger or an app the user has
# exempted from battery optimisation, and gives back one an earlier pass restricted.
#
# The OP15 capture of this round carries org.thoughtcrime.securesms in wakelock_restricted:
# Signal, moved to the restricted standby bucket by ASB - its package id has no "signal" in
# it, so the protected-name list never matched, and a messenger lost timely delivery.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock messenger guard: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
case "$1:${2:-}" in
  batterystats:*) cat <<'B'
  All partial wake locks:
  Wake lock u0a291 WebSocket: 40m 1s 2ms (12 times) realtime
  Wake lock u0a700 SyncLoop: 1h 2m 0s 1ms (40 times) realtime
  Wake lock u0a750 Keepalive: 35m 0s 1ms (9 times) realtime
  Wake lock u0a760 ImapIdle: 20m 0s 1ms (9 times) realtime
B
  ;;
  power:*) : ;;
  activity:*) cat <<'A'
  #20: cch+ 5 CEM  ----    ---- 5678:com.example.sync/u0a700
  #19: cch+ 5 CEM  ----    ---- 5679:org.thoughtcrime.securesms/u0a291
  #18: cch+ 5 CEM  ----    ---- 5680:com.user.exempt/u0a750
  #17: cch+ 5 CEM  ----    ---- 5681:com.google.android.gm/u0a760
A
  ;;
  deviceidle:whitelist) cat <<'W'
system-excidle,com.android.providers.downloads,10035
system,com.google.android.gms,10146
user,com.user.exempt,10750
W
  ;;
  deviceidle:*) echo false ;;
  wifi:*) : ;;
esac
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
cat <<'L'
package:org.thoughtcrime.securesms uid:10291
package:com.example.sync uid:10700
package:com.user.exempt uid:10750
package:com.google.android.gm uid:10760
L
S
cat > "$T/bin/am" <<'S'
#!/bin/sh
echo "$*" >> "$AM_LOG"
S
cat > "$T/bin/appops" <<'S'
#!/bin/sh
echo "No operations."
S
chmod +x "$T/bin/"*
echo "wakelock_action=1" > "$T/mod/config/governor.conf"
printf 'awake_pct_screenoff=40\nawake_window_min=90\n' > "$T/state"
# What an earlier build left behind: Signal restricted.
echo org.thoughtcrime.securesms > "$T/d/wakelock_restricted"
AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
  sh "$SRC" > "$T/out" 2>&1

grep -qx 'set-standby-bucket org.thoughtcrime.securesms active' "$T/am.log" || f "Signal not given back"
grep -q 'set-standby-bucket org.thoughtcrime.securesms restricted' "$T/am.log" && f "Signal restricted again"
grep -q 'set-standby-bucket com.user.exempt restricted' "$T/am.log" && f "an app the user exempted from battery optimisation was restricted"
grep -q 'set-standby-bucket com.google.android.gm restricted' "$T/am.log" && f "Gmail restricted"
grep -qx 'set-standby-bucket com.example.sync restricted' "$T/am.log" || f "an ordinary cached holder was no longer restricted"
grep -qxF org.thoughtcrime.securesms "$T/d/wakelock_restricted" && f "Signal still on the restricted record"
grep -qxF com.example.sync "$T/d/wakelock_restricted" || f "the ordinary holder was not recorded for uninstall"
grep -q '^org.thoughtcrime.securesms|.*|protected$' "$T/d/wakelock_apps" || f "Signal not reported as protected"
grep -q '^com.user.exempt|.*|protected$' "$T/d/wakelock_apps" || f "exempt app not reported as protected"

# A pass that does not act (awake share under the bar) still releases a wrong restriction.
echo org.thoughtcrime.securesms > "$T/d/wakelock_restricted"; : > "$T/am.log"
printf 'awake_pct_screenoff=10\nawake_window_min=90\n' > "$T/state"
AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
  sh "$SRC" >/dev/null 2>&1
grep -qx 'set-standby-bucket org.thoughtcrime.securesms active' "$T/am.log" || f "not released on a quiet pass"
[ -e "$T/d/wakelock_restricted" ] && f "empty record left behind"

# fix137: restrictions made under the earlier, looser rule are handed back once - an ordinary
# app included - and the marker keeps it to once.
rm -f "$T/d/wakelock_rules_v137"; echo com.example.other > "$T/d/wakelock_restricted"; : > "$T/am.log"
AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
  sh "$SRC" >/dev/null 2>&1
grep -qx 'set-standby-bucket com.example.other active' "$T/am.log" || f "old-rule restriction not handed back"
[ -f "$T/d/wakelock_rules_v137" ] || f "migration marker not written"
echo com.example.other > "$T/d/wakelock_restricted"; : > "$T/am.log"
AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
  sh "$SRC" >/dev/null 2>&1
grep -q 'com.example.other active' "$T/am.log" && f "migration ran twice"

# fix141: apps installed on the OP15 of capture 2830 that the list missed, and Telegram
# clients without "telegram" in their id. A game or a shop stays restrictable.
sed -n '/^_wl_protected() {$/,/^}$/p' "$SRC" > "$T/prot.sh"
. "$T/prot.sh"
for p in com.mywickr.wickr2 com.truecaller com.exteragram.messenger com.radolyn.ayugram tw.nekomimi.nekogram \
         com.samsung.accessory.paranmgr com.sony.songpal.mdr com.tranzmate org.thoughtcrime.securesms; do
  _wl_protected "$p" || f "$p not protected"
done
for p in com.activision.callofduty.shooter com.alibaba.aliexpresshd com.anthropic.claude; do
  _wl_protected "$p" && f "$p protected (it is not a messenger, call, mail, map or wearable app)"
done

[ "$fail" = 0 ] || exit 1
echo "PASS wakelock messenger guard: Signal & co. and battery-exempt apps are never restricted, old restrictions released"
)

t_wakelock_trimmed_exempt_runtime() (
# Runtime (fix152): an app the Doze trim took off the exemption list is still the user's
# exempted app to the wakelock watcher.
#
# The watcher never restricts an app on Android's exemption list (fix136): the user put it
# there. The Doze trim removes exactly those apps from the list at night, so with both
# tweaks on, a VPN or a mail client the user had marked unrestricted lost that protection
# and could be moved to the restricted standby bucket - a much harsher state than Doze. The
# REAL watcher runs on mocked dumpsys / pm / am; the trim's record names the app. (A notes
# sync app, not a VPN: since fix177 a VPN is protected by name.)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock trimmed exempt: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
case "$1:${2:-}" in
  batterystats:*) cat <<'B'
  All partial wake locks:
  Wake lock u0a700 SyncLoop: 1h 2m 0s 1ms (40 times) realtime
  Wake lock u0a750 Tunnel: 55m 0s 1ms (9 times) realtime
B
  ;;
  power:*) : ;;
  activity:*) cat <<'A'
  #20: cch+ 5 CEM  ----    ---- 5678:com.example.sync/u0a700
  #18: cch+ 5 CEM  ----    ---- 5680:com.user.notesync/u0a750
A
  ;;
  deviceidle:whitelist) cat <<'W'
system-excidle,com.android.providers.downloads,10035
system,com.google.android.gms,10146
W
  ;;
  deviceidle:*) echo false ;;
  wifi:*) : ;;
esac
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
cat <<'L'
package:com.example.sync uid:10700
package:com.user.notesync uid:10750
L
S
cat > "$T/bin/am" <<'S'
#!/bin/sh
echo "$*" >> "$AM_LOG"
S
cat > "$T/bin/appops" <<'S'
#!/bin/sh
echo "No operations."
S
chmod +x "$T/bin/"*
echo "wakelock_action=1" > "$T/mod/config/governor.conf"
printf 'awake_pct_screenoff=40\nawake_window_min=90\n' > "$T/state"
printf '%s\n' com.user.notesync 'bad;name' > "$T/d/doze_whitelist_removed"
run() { AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" sh "$SRC" > "$T/out" 2>&1; }
run
grep -q 'set-standby-bucket com.user.notesync restricted' "$T/am.log" && f "an app the Doze trim took off the list was restricted"
grep -qx 'set-standby-bucket com.example.sync restricted' "$T/am.log" || f "an ordinary cached holder was no longer restricted"
echo com.user.notesync > "$T/d/wakelock_restricted"; : > "$T/am.log"
run
grep -qx 'set-standby-bucket com.user.notesync active' "$T/am.log" || f "an earlier restriction of a trimmed app was not given back"
rm -f "$T/d/doze_whitelist_removed"; : > "$T/am.log"; rm -f "$T/d/wakelock_restricted"
run
grep -q 'set-standby-bucket com.user.notesync restricted' "$T/am.log" || f "without the trim record the guard protects nothing - the test no longer tells the two apart"
[ "$fail" = 0 ] && echo "PASS wakelock trimmed exempt: apps the Doze trim removed keep the user's exemption in the wakelock watcher"
exit "$fail"
)

t_wakelock_netpath_fgs_runtime() (
# Runtime (fix177): a VPN / proxy and an app running a foreground service are never moved to
# the restricted bucket, and one an earlier pass restricted is given back.
#
# Capture 3970 (CPH2747, fix169): com.amurcanov.tgwsproxy - a Telegram WebSocket proxy - held
# its service wakelock in 78% of the screen-off samples and was restricted, under a report
# line saying "a proxy, a VPN" is left alone. The REAL watcher runs on mocked dumpsys/pm/am.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock net path / FGS: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
case "$1:${2:-}" in
  batterystats:*) cat <<'B'
  All partial wake locks:
  Wake lock u0a700 SyncLoop: 1h 2m 0s 1ms (40 times) realtime
  Wake lock u0a751 TgWsProxy::ServiceWakeLock: 32m 12s 1ms (9 times) realtime
  Wake lock u0a752 AudioMix: 40m 0s 1ms (3 times) realtime
B
  ;;
  power:*) : ;;
  activity:lru) cat <<'A'
  #20: cch+ 5 CEM  ----    ---- 5678:com.example.sync/u0a700
  #18: cch+ 5 CEM  ----    ---- 5680:com.amurcanov.tgwsproxy/u0a751
  #17: cch+ 5 CEM  ----    ---- 5681:com.badmanners.murglar2/u0a752
A
  ;;
  activity:services)
    [ "${3:-}" = com.badmanners.murglar2 ] && echo '    isForeground=true foregroundId=7 types=0x00000002'
    : ;;
  deviceidle:*) echo false ;;
  wifi:*) : ;;
esac
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
cat <<'L'
package:com.example.sync uid:10700
package:com.amurcanov.tgwsproxy uid:10751
package:com.badmanners.murglar2 uid:10752
L
S
printf '#!/bin/sh\necho "$*" >> "$AM_LOG"\n' > "$T/bin/am"
printf '#!/bin/sh\necho "No operations."\n' > "$T/bin/appops"
chmod +x "$T/bin/"*
echo "wakelock_action=1" > "$T/mod/config/governor.conf"
printf 'awake_pct_screenoff=40\nawake_window_min=90\n' > "$T/state"
run() { AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" sh "$SRC" > "$T/out" 2>&1; }
run
grep -q 'set-standby-bucket com.amurcanov.tgwsproxy restricted' "$T/am.log" && f "the proxy was restricted"
grep -q 'set-standby-bucket com.badmanners.murglar2 restricted' "$T/am.log" && f "an app with a running foreground service was restricted"
grep -qx 'set-standby-bucket com.example.sync restricted' "$T/am.log" || f "an ordinary cached holder was no longer restricted - the test tells nothing apart"
grep -q '^com.amurcanov.tgwsproxy|.*|protected$' "$T/d/wakelock_apps" || f "proxy verdict: $(grep tgws "$T/d/wakelock_apps")"
grep -q '^com.badmanners.murglar2|.*|in_use$' "$T/d/wakelock_apps" || f "FGS verdict: $(grep murglar "$T/d/wakelock_apps")"
# Given back: both were restricted by a fix169 pass.
printf '%s\n' com.amurcanov.tgwsproxy com.badmanners.murglar2 > "$T/d/wakelock_restricted"; : > "$T/am.log"
run
grep -qx 'set-standby-bucket com.amurcanov.tgwsproxy active' "$T/am.log" || f "the restricted proxy was not given back"
grep -qx 'set-standby-bucket com.badmanners.murglar2 active' "$T/am.log" || f "the restricted player with a foreground service was not given back"
for p in com.wireguard.android org.amnezia.vpn com.github.shadowsocks com.github.kr328.clash \
         org.torproject.android com.adguard.android io.nekohasekai.sfa app.hiddify.com \
         com.cloudflare.onedotonedotone com.romanvht.byedpi; do
  ( . /dev/null; sed -n '/^_wl_protected()/,/^}/p' "$SRC" > "$T/p.sh"; echo "_wl_protected $p" >> "$T/p.sh"; sh "$T/p.sh" ) \
    || f "$p is not protected"
done
for p in com.example.sync com.instagram.android ru.wildberries.partners; do
  ( sed -n '/^_wl_protected()/,/^}/p' "$SRC" > "$T/p.sh"; echo "_wl_protected $p" >> "$T/p.sh"; sh "$T/p.sh" ) \
    && f "$p is protected - the net-path list is too broad"
done
[ "$fail" = 0 ] && echo "PASS wakelock net path / FGS: proxies, VPNs and apps with a foreground service are never restricted, earlier restrictions given back"
exit "$fail"
)

t_wakelock_fitness_status_runtime() (
# Runtime (fix177): "no fitness apps" on a phone with Samsung Health and Renpho.
#
# The WebUI badge counted the two ledger files; with limit chosen and the ledger empty it read
# "no fitness apps". The watcher now answers fitness-status itself (installed, limit in force
# as Android reads it, ledger, ROM-ignored, refused), and reads the package's own WAKE_LOCK
# line: appops get prints a "Uid mode:" line FIRST when a per-uid mode is set, and that line
# was taken for the package's mode. A uid mode that overrides the limit is set too, on its own
# ledger, and handed back on protect and uninstall. The REAL watcher runs on a stateful appops.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock fitness status: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
printf '#!/bin/sh\ncase "$1" in deviceidle) echo false ;; esac\n' > "$T/bin/dumpsys"
cat > "$T/bin/pm" <<'S'
#!/bin/sh
cat <<'L'
package:com.sec.android.app.shealth uid:10493
package:com.renpho.health uid:10489
package:com.example.notes uid:10500
L
S
printf '#!/bin/sh\necho "$*" >> "$AM_LOG"\n' > "$T/bin/am"
cat > "$T/bin/appops" <<'S'
#!/bin/sh
# Stateful, with uid modes: "get" prints the uid line first, as AppOpsService does.
echo "appops $*" >> "$AM_LOG"
case "$1" in
  get) u="$(sed -n "s/^uid $2 $3 //p" "$OPS" 2>/dev/null | tail -1)"
       m="$(sed -n "s/^$2 $3 //p" "$OPS" 2>/dev/null | tail -1)"
       [ -n "$u" ] && echo "Uid mode: $3: $u"
       if [ -n "$m" ]; then echo "$3: $m; time=+1h"; elif [ -z "$u" ]; then echo "No operations."; fi ;;
  set) if [ "$2" = --uid ]; then echo "uid $3 $4 $5" >> "$OPS"; else echo "$2 $3 $4" >> "$OPS"; fi ;;
esac
S
chmod +x "$T/bin/"*
env_run() { OPS="$T/ops" AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" "$@"; }
st() { env_run sh "$SRC" fitness-status 2>/dev/null; }
fit() { printf 'wakelock_action=0\nwakelock_fitness=%s\n' "$1" > "$T/mod/config/governor.conf"; env_run sh "$SRC" fitness >/dev/null 2>&1; }
printf 'wakelock_action=0\nwakelock_fitness=limit\n' > "$T/mod/config/governor.conf"
: > "$T/ops"
o="$(st)"
printf '%s\n' "$o" | grep -x 'installed=2' >/dev/null || f "installed count: $o"
printf '%s\n' "$o" | grep -x 'preset=0' >/dev/null || f "preset count before limiting: $o"
printf '%s\n' "$o" | grep -x 'names=com.sec.android.app.shealth,com.renpho.health' >/dev/null || f "names: $o"
grep -q 'appops set' "$T/am.log" 2>/dev/null && f "fitness-status changed an app-op"
# A uid mode "allow" sits above the package line (the suspected owner's case).
printf 'uid com.sec.android.app.shealth WAKE_LOCK allow\n' > "$T/ops"; : > "$T/am.log"
fit limit
grep -qx 'com.sec.android.app.shealth|default' "$T/d/wakelock_fitness_limited" || f "a uid line hid the package mode / limit not recorded: $(cat "$T/d/wakelock_fitness_limited" 2>/dev/null)"
grep -q 'appops set --uid com.sec.android.app.shealth WAKE_LOCK ignore' "$T/am.log" || f "the overriding uid mode was left at allow"
grep -qx 'com.sec.android.app.shealth|allow' "$T/d/wakelock_fitness_uidmode" || f "uid mode not recorded for hand-back"
grep -qx 'com.renpho.health|default' "$T/d/wakelock_fitness_limited" || f "Renpho not limited"
o="$(st)"
printf '%s\n' "$o" | grep -x 'preset=0' >/dev/null || f "recorded apps counted as preset: $o"
printf '%s\n' "$o" | grep -x 'limited=2' >/dev/null || f "ledger count: $o"
: > "$T/am.log"; st >/dev/null
grep -q 'appops get com.sec.android.app.shealth' "$T/am.log" && f "fitness-status asked appops about a recorded app"
: > "$T/am.log"; fit limit
grep -q 'appops set' "$T/am.log" && f "re-set ops already in force"
# protect hands back both the package and the uid mode.
: > "$T/am.log"
printf 'wakelock_action=0\nwakelock_fitness=protect\n' > "$T/mod/config/governor.conf"
env_run sh "$SRC" >/dev/null 2>&1
grep -q 'appops set --uid com.sec.android.app.shealth WAKE_LOCK allow' "$T/am.log" || f "protect did not give the uid mode back"
grep -q 'appops set com.sec.android.app.shealth WAKE_LOCK default' "$T/am.log" || f "protect did not give the package mode back"
[ -e "$T/d/wakelock_fitness_uidmode" ] && f "uid ledger kept after protect"
# Already ignored by someone else: not recorded, not re-set - but counted as in force.
printf 'com.sec.android.app.shealth WAKE_LOCK ignore\ncom.renpho.health WAKE_LOCK ignore\n' > "$T/ops"; : > "$T/am.log"
fit limit
[ -s "$T/d/wakelock_fitness_limited" ] && f "recorded apps someone else had ignored"
grep -q 'appops set' "$T/am.log" && f "re-set an externally ignored app"
printf '%s\n' "$(st)" | grep -x 'preset=2' >/dev/null || f "an op in force with no record not counted: $(st)"
# A ROM that will not store the op: rolled back, said, counted as refused.
printf '#!/bin/sh\necho "appops $*" >> "$AM_LOG"\n[ "$1" = get ] && echo "No operations."\n:\n' > "$T/bin/appops"; chmod +x "$T/bin/appops"
rm -f "$T/d/wakelock_fitness_limited"; : > "$T/am.log"
fit limit
printf '%s\n' "$(st)" | grep -x 'refused=2' >/dev/null || f "refused not counted: $(st)"
grep -q 'appops set com.sec.android.app.shealth WAKE_LOCK default' "$T/am.log" || f "a refused op was not rolled back"
printf 'wakelock_action=0\nwakelock_fitness=protect\n' > "$T/mod/config/governor.conf"
env_run sh "$SRC" >/dev/null 2>&1
[ -e "$T/d/wakelock_fitness_refused" ] && f "refused record kept after protect"
grep -q 'wakelock_fitness_uidmode' "$ROOT/uninstall.sh" || f "uninstall does not hand back uid modes"
grep -q "appops set --uid \"\$_fp\" WAKE_LOCK" "$ROOT/uninstall.sh" || f "uninstall uid restore"
grep -q 'asb_wakelock_watch.sh fitness-status' "$ROOT/webroot/index.html" || f "WebUI badge does not ask the watcher"
grep -q "_wlFitProbed && _wlFitInstalled === 0" "$ROOT/webroot/index.html" || f "'no fitness apps' not tied to the installed count"
[ "$fail" = 0 ] && echo "PASS wakelock fitness status: installed apps are counted, a uid line no longer hides the package mode, refused ops are rolled back and said"
exit "$fail"
)

t_wakelock_fitness_strict_runtime() (
# Runtime: wakelock_fitness=strict and watch/band companions.
#
# On the owner's OnePlus 15 Samsung Health kept PedometerLib held (LONG, not DISABLED) with
# WAKE_LOCK=ignore in force - the ROM does not enforce that app-op. strict adds Android's own
# background restriction (RUN_ANY_IN_BACKGROUND=ignore, the "Restricted" battery setting) for
# exactly the apps the ROM was seen ignoring, records the old mode and hands it back. A tester
# with Mi Fitness (com.xiaomi.wearable) read "no fitness apps": a companion that keeps a watch
# connected is never limited, but it is now reported as such, and a companion already on the
# ledger (Fitbit) gets its wakelocks back.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock fitness strict: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
printf '#!/bin/sh\ncase "$1" in deviceidle) echo false ;; esac\n' > "$T/bin/dumpsys"
cat > "$T/bin/pm" <<'S'
#!/bin/sh
case "$1" in
  path) echo "package:/data/app/$2/base.apk" ;;
  *) cat <<'L'
package:com.sec.android.app.shealth uid:10681
package:com.xiaomi.wearable uid:10700
package:com.fitbit.FitbitMobile uid:10701
package:com.example.notes uid:10500
package:com.ftband.mono uid:10502
L
  ;;
esac
S
printf '#!/bin/sh\necho "$*" >> "$AM_LOG"\n' > "$T/bin/am"
cat > "$T/bin/appops" <<'S'
#!/bin/sh
echo "appops $*" >> "$AM_LOG"
case "$1" in
  get) m="$(sed -n "s/^$2 $3 //p" "$OPS" 2>/dev/null | tail -1)"
       if [ -n "$m" ]; then echo "$3: $m; time=+1h"; else echo "No operations."; fi ;;
  set) [ "$2" = --uid ] || echo "$2 $3 $4" >> "$OPS" ;;
esac
S
chmod +x "$T/bin/"*
env_run() { OPS="$T/ops" AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" "$@"; }
st() { env_run sh "$SRC" fitness-status 2>/dev/null; }
fit() { printf 'wakelock_action=0\nwakelock_fitness=%s\n' "$1" > "$T/mod/config/governor.conf"; env_run sh "$SRC" fitness >/dev/null 2>&1; }
: > "$T/ops"; : > "$T/am.log"
printf 'com.fitbit.FitbitMobile|default\n' > "$T/d/wakelock_fitness_limited"
printf 'com.fitbit.FitbitMobile WAKE_LOCK ignore\n' > "$T/ops"
fit limit
grep -qx 'com.sec.android.app.shealth|default' "$T/d/wakelock_fitness_limited" || f "Samsung Health not limited: $(cat "$T/d/wakelock_fitness_limited")"
grep -q 'xiaomi.wearable' "$T/d/wakelock_fitness_limited" && f "a watch companion was limited"
grep -q 'FitbitMobile' "$T/d/wakelock_fitness_limited" && f "a companion already on the ledger was not handed back"
grep -q 'appops set com.fitbit.FitbitMobile WAKE_LOCK default' "$T/am.log" || f "the companion's WAKE_LOCK mode was not restored"
grep -q 'RUN_ANY_IN_BACKGROUND' "$T/am.log" && f "limit touched the background restriction"
o="$(st)"
printf '%s\n' "$o" | grep -x 'installed=1' >/dev/null || f "installed: $o"
printf '%s\n' "$o" | grep -x 'companions=2' >/dev/null || f "companions not reported: $o"
printf '%s\n' "$o" | grep -q 'ftband' && f "a bank app (com.ftband.mono) was taken for a band companion: $o"
printf '%s\n' "$o" | grep -x 'companion_names=com.xiaomi.wearable,com.fitbit.FitbitMobile' >/dev/null || f "companion names: $o"
echo com.sec.android.app.shealth > "$T/d/wakelock_fitness_ignored"; : > "$T/am.log"
fit limit
grep -q 'RUN_ANY_IN_BACKGROUND' "$T/am.log" && f "limit escalated on its own"
fit strict
grep -q 'appops set com.sec.android.app.shealth RUN_ANY_IN_BACKGROUND ignore' "$T/am.log" || f "strict did not restrict the app the ROM ignored"
grep -q '^com.sec.android.app.shealth|default|[0-9]*$' "$T/d/wakelock_fitness_bg" || f "background mode not recorded: $(cat "$T/d/wakelock_fitness_bg" 2>/dev/null)"
[ -s "$T/d/wakelock_fitness_ignored" ] && f "the ignored verdict was kept after the stronger limit"
o="$(st)"
printf '%s\n' "$o" | grep -x 'strict=1' >/dev/null || f "strict count: $o"
printf '%s\n' "$o" | grep -x 'strict_names=com.sec.android.app.shealth' >/dev/null || f "strict names: $o"
printf 'com.sec.android.app.shealth RUN_ANY_IN_BACKGROUND default\n' >> "$T/ops"; : > "$T/am.log"
fit strict
grep -q 'appops set com.sec.android.app.shealth RUN_ANY_IN_BACKGROUND ignore' "$T/am.log" || f "a reset background restriction was not put back"
: > "$T/am.log"
fit limit
grep -q 'appops set com.sec.android.app.shealth RUN_ANY_IN_BACKGROUND default' "$T/am.log" || f "going back to limit did not lift the background restriction"
[ -e "$T/d/wakelock_fitness_bg" ] && f "background ledger kept after limit"
echo com.sec.android.app.shealth > "$T/d/wakelock_fitness_ignored"; fit strict; : > "$T/am.log"
printf 'wakelock_action=0\nwakelock_fitness=protect\n' > "$T/mod/config/governor.conf"
env_run sh "$SRC" >/dev/null 2>&1
grep -q 'appops set com.sec.android.app.shealth RUN_ANY_IN_BACKGROUND default' "$T/am.log" || f "protect did not lift the background restriction"
[ -e "$T/d/wakelock_fitness_bg" ] && f "background ledger kept after protect"
grep -q 'wakelock_fitness_bg' "$ROOT/uninstall.sh" && grep -q 'RUN_ANY_IN_BACKGROUND "${_fo:-default}"' "$ROOT/uninstall.sh" || f "uninstall does not hand the background mode back"
grep -q "grep -qiE '^(limit|strict)\$'" "$ROOT/service.sh" || f "the boot re-apply ignores strict"
grep -q "opts:\['protect','limit','strict'\]" "$ROOT/webroot/index.html" || f "WebUI has no strict option"
[ "$fail" = 0 ] && echo "PASS wakelock fitness strict: companions never limited and handed back, strict restricts only apps the ROM ignored, every mode is given back"
exit "$fail"
)

t_wakelock_watch_runtime() (
# Runtime: the wakelock watcher resolves holders by uid on current Android formats.
#
# dumpsys power writes "(uid=10493 pid=...)" and batterystats "Wake lock u0a493 Tag: ...";
# the parsers this guards once read the tag as a package and never matched anything.
# Stubs replay those exact formats and check the ranking, the protected classes, the
# in-use exemption, the WorkSource attribution and that nothing acts while switched off.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock runtime: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
[ -n "${DS_LOG:-}" ] && echo "$*" >> "$DS_LOG"
if [ "$1" = batterystats ] && [ "${2:-}" = --charged ] && [ "${BS_NOCHARGED:-0}" = 1 ]; then
  echo "Unknown option: --charged"; exit 0
fi
case "$1" in
  batterystats) cat <<'B'
  All partial wake locks:
  Wake lock u0a493 PedometerLib:tag: 4m 4s 955ms (3 times) max=150727 actual=296015 realtime
  Wake lock u0a432 *job*e/@androidx.work.systemjobscheduler@com.duolingo/androidx.work.impl.background.systemjob.SystemJobService: 3m 10s 2ms (9 times) realtime
  Wake lock u0a700 SyncLoop: 1h 2m 0s 1ms (40 times) realtime
  Wake lock u0a800 Tiny: 30s 1ms (2 times) realtime
  Wake lock u0a147 CollectionLib-SigCollector: 9m 868ms (3 times) realtime
  Wake lock 1000 *alarm*: 5m 1ms (3 times) realtime
  Total WiFi Multicast wakelock time: 1h 2m 3s 4ms
B
  ;;
  power) cat <<'P'
    PARTIAL_WAKE_LOCK                 '*job*r/com.example.player/x.Job' ACQ=-2m2s223ms LONG (uid=1000 pid=6599 ws=WorkSource{ chains=WorkChain{(10901), (1000, JobScheduler)}})
    PARTIAL_WAKE_LOCK                 'Short' ACQ=-3s (uid=10800 pid=1)
P
  ;;
  activity) if [ "${DS_SYNC_FG:-0}" = 1 ]; then
    cat <<'A'
  #45: fg     TOP  LCMNFU  ---- 1234:com.android.launcher/u0a12
  #30: prcp   FGS  ----    ---- 4567:com.example.player/u0a901
  #20: fg    TOP  LCMNFU  ---- 5678:com.example.sync/u0a700
A
  else
    cat <<'A'
  #45: fg     TOP  LCMNFU  ---- 1234:com.android.launcher/u0a12
  #30: prcp   FGS  ----    ---- 4567:com.example.player/u0a901
  #20: cch+ 5 CEM  ----    ---- 5678:com.example.sync/u0a700
A
  fi
  ;;
  deviceidle) echo false ;;
  wifi) if [ "${DS_NO_WIFI:-0}" != 1 ]; then cat <<'W'
Multicast Locks held:
    Multicaster{mdns-discovery uid=10700}
    Multicaster{CastDiscovery uid=10950}
    Multicaster{NearbyMediums uid=1000}
W
  fi
  ;;
esac
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
cat <<'L'
package:com.sec.android.app.shealth uid:10493
package:com.duolingo uid:10432
package:com.example.sync uid:10700
package:com.example.tiny uid:10800
package:com.example.player uid:10901
package:com.example.cast uid:10950
L
S
cat > "$T/bin/am" <<'S'
#!/bin/sh
# get-standby-bucket answers from a fixture (fix137: used-today apps are left alone);
# everything else is logged as an action.
if [ "$1" = get-standby-bucket ]; then
  sed -n "s/^$2 //p" "$AM_LOG.buckets" 2>/dev/null | head -1
  exit 0
fi
echo "$*" >> "$AM_LOG"
S
cat > "$T/bin/appops" <<'S'
#!/bin/sh
# Stateful (fix100): get answers what set stored, so a denial that is still in force is
# not re-asserted, and a reset one is.
echo "appops $*" >> "$AM_LOG"
case "$1" in
  get) m="$(sed -n "s/^$2 $3 //p" "$AM_LOG.ops" 2>/dev/null | tail -1)"
       if [ -n "$m" ]; then echo "$3: $m; time=+1h"; else echo "No operations."; fi ;;
  set) if [ "$2" = com.example.sync ] && [ "$3" = WIFI_MULTICAST ] && [ "$4" != ignore ] && [ "${DS_MC_RESTORE_FAIL:-0}" = 1 ]; then
         exit 1
       fi
       echo "$2 $3 $4" >> "$AM_LOG.ops" ;;
esac
S
chmod +x "$T/bin/"*
run() {
  echo "wakelock_action=$1" > "$T/mod/config/governor.conf"
  printf 'awake_pct_screenoff=%s\nawake_window_min=90\n' "$2" > "$T/state"
  AM_LOG="$T/am.log" DS_LOG="$T/ds.log" DS_NO_WIFI="${DS_NO_WIFI:-0}" DS_SYNC_FG="${DS_SYNC_FG:-0}" \
    DS_MC_RESTORE_FAIL="${DS_MC_RESTORE_FAIL:-0}" \
    PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
    sh "$SRC" >/dev/null 2>&1
}

# Switched off: ranks and reports, changes nothing.
: > "$T/ds.log"
run 0 60
A="$T/d/wakelock_apps"
# fix288: one batterystats read per hourly pass (it was up to four: two for the kernel
# wakelock fallback, one for the app ranking, one for multicast), without the history.
[ "$(grep -c '^batterystats' "$T/ds.log")" = 1 ] || f "fix288: the pass read batterystats more than once: $(grep '^batterystats' "$T/ds.log" | tr '\n' ';')"
grep -qx 'batterystats --charged' "$T/ds.log" || f "fix288: the pass did not ask for the since-charge statistics only"
[ -s "$A" ] || f "no wakelock_apps written while report-only"
[ ! -s "$T/am.log" ] || f "acted while wakelock_action=0"
head -1 "$A" | grep '^com.example.sync|3720|0|report$' >/dev/null || f "top row wrong: $(head -1 "$A")"
grep -q '^com.sec.android.app.shealth|244|0|protected$' "$A" || f "pedometer not ranked as protected"
grep -q '^com.duolingo|190|0|report$' "$A" || f "job wakelock not charged to its app"
grep -q '^com.example.player|0|1|in_use$' "$A" || f "WorkSource LONG holder not attributed or not exempt"
grep -q 'com.example.tiny' "$A" && f "a 30 s holder must not be listed"
grep -q 'gms\|1000' "$A" && f "system or non-third-party uid listed"

M="$T/d/wakelock_multicast"
grep -qx 'total|3723' "$M" || f "multicast total over an hour not parsed: $(head -1 "$M")"
grep -qx 'com.example.sync|report' "$M" || f "cached multicast holder not resolved by uid"
grep -qx 'com.example.cast|protected' "$M" || f "cast app not protected"
grep -qx 'uid 1000|system' "$M" || f "system multicast holder not named"

# Switched on, awake share below the 25% bar: still nothing.
run 1 20
[ ! -s "$T/am.log" ] || f "acted below the awake bar"

# Switched on and over the bar: only the eligible apps are restricted, once.
printf 'com.example.sync 40\ncom.duolingo 40\n' > "$T/am.log.buckets"
run 1 40
grep -q 'set-standby-bucket com.example.sync restricted' "$T/am.log" || f "cached heavy holder not restricted"
# fix137: a 3 m 10 s job is ordinary background work - named, not restricted.
grep -q 'set-standby-bucket com.duolingo restricted' "$T/am.log" && f "a three-minute job holder was restricted"
grep -q '^com.duolingo|190|0|report$' "$A" || f "short job holder not reported"
grep -q 'shealth\|player' "$T/am.log" && f "protected or in-use app restricted"
grep -q 'appops set com.example.sync WIFI_MULTICAST ignore' "$T/am.log" || f "cached multicast holder not denied"
grep -q 'appops set com.example.cast' "$T/am.log" && f "cast app denied multicast"
grep -qx 'com.example.sync|restricted' "$M" || f "multicast verdict not restricted"
run 1 40
[ "$(grep -c 'set-standby-bucket com.example.sync' "$T/am.log")" = 1 ] && [ "$(grep -c 'appops set com.example.sync' "$T/am.log")" = 1 ] || f "restricted the same app twice"
# The system resets the op: the next pass re-asserts the denial instead of trusting the record.
echo "com.example.sync WIFI_MULTICAST default" >> "$T/am.log.ops"
run 1 40
[ "$(grep -c 'appops set com.example.sync WIFI_MULTICAST ignore' "$T/am.log")" = 2 ] || f "reset multicast denial not re-applied"
grep -q '^com.example.sync|3720|0|restricted$' "$A" || f "verdict not updated to restricted"
grep -Eq '^com\.example\.sync\|[0-9]+\|[0-9]+\|default$' "$T/d/multicast_restricted" || f "multicast original mode/timestamps not recorded"

# A foreground app is released on the existing pass, without a timer or a polling worker.
DS_SYNC_FG=1 run 1 40
grep -q 'appops set com.example.sync WIFI_MULTICAST default' "$T/am.log" || f "foreground multicast restriction not restored to default"
[ ! -e "$T/d/multicast_restricted" ] || f "foreground app retained in multicast ledger"
grep -qx 'com.example.sync|in_use' "$M" || f "foreground multicast holder not reported in_use"
DS_SYNC_FG=0 run 1 40

# TTL is evaluated on demand. Twenty minutes without a current holder restores the exact
# original mode and drops the ledger; the next fresh cached-holder pass may requalify it.
DS_NO_WIFI=1 run 1 40
[ -e "$T/d/multicast_restricted" ] || f "fresh multicast ledger expired before 20 min"
awk -F'|' 'BEGIN{OFS="|"} {$3=$3-1201; print}' "$T/d/multicast_restricted" > "$T/d/mc.old"
mv "$T/d/mc.old" "$T/d/multicast_restricted"
DS_NO_WIFI=1 run 1 40
[ ! -e "$T/d/multicast_restricted" ] || f "expired multicast ledger retained"
DS_NO_WIFI=0 run 1 40
[ -s "$T/d/multicast_restricted" ] || f "fresh qualifying multicast holder not re-recorded"

# Aged but still observed: refresh in place, with no restore/restrict flap.
_mc_restore_n="$(grep -c 'appops set com.example.sync WIFI_MULTICAST default' "$T/am.log")"
awk -F'|' 'BEGIN{OFS="|"} {$3=$3-1201; print}' "$T/d/multicast_restricted" > "$T/d/mc.old"
mv "$T/d/mc.old" "$T/d/multicast_restricted"
run 1 40
[ "$(grep -c 'appops set com.example.sync WIFI_MULTICAST default' "$T/am.log")" = "$_mc_restore_n" ] || f "aged current holder was restored before refresh"
[ -s "$T/d/multicast_restricted" ] || f "aged current holder lost its ledger"

# A failed restore keeps the ASB-owned ledger and ignore; the next existing pass retries.
awk -F'|' 'BEGIN{OFS="|"} {$3=$3-1201; print}' "$T/d/multicast_restricted" > "$T/d/mc.old"
mv "$T/d/mc.old" "$T/d/multicast_restricted"
DS_NO_WIFI=1 DS_MC_RESTORE_FAIL=1 run 1 40
[ -s "$T/d/multicast_restricted" ] || f "failed multicast restore dropped the ownership ledger"
grep -q '^com.example.sync WIFI_MULTICAST ignore$' "$T/am.log.ops" || f "failed-restore fixture did not retain ignore"
DS_NO_WIFI=1 DS_MC_RESTORE_FAIL=0 run 1 40
[ ! -e "$T/d/multicast_restricted" ] || f "successful retry did not clear the multicast ledger"

# An externally changed mode is released from our ledger without a second write. An ignore
# that predates ASB is never adopted as ASB-owned either.
DS_NO_WIFI=0 run 1 40
[ -s "$T/d/multicast_restricted" ] || f "holder not re-recorded before external-mode case"
echo "com.example.sync WIFI_MULTICAST default" >> "$T/am.log.ops"
awk -F'|' 'BEGIN{OFS="|"} {$3=$3-1201; print}' "$T/d/multicast_restricted" > "$T/d/mc.old"
mv "$T/d/mc.old" "$T/d/multicast_restricted"
_mc_restore_n="$(grep -c 'appops set com.example.sync WIFI_MULTICAST default' "$T/am.log")"
DS_NO_WIFI=1 run 1 40
[ "$(grep -c 'appops set com.example.sync WIFI_MULTICAST default' "$T/am.log")" = "$_mc_restore_n" ] || f "external multicast mode was overwritten"
[ ! -e "$T/d/multicast_restricted" ] || f "external mode left a stale ASB ledger"
echo "com.example.sync WIFI_MULTICAST ignore" >> "$T/am.log.ops"
DS_NO_WIFI=0 run 1 40
[ ! -e "$T/d/multicast_restricted" ] || f "pre-existing external ignore was adopted"
echo "com.example.sync WIFI_MULTICAST default" >> "$T/am.log.ops"

# fix137: an app Android says was used today (active/working_set) is never restricted.
: > "$T/am.log"; rm -f "$T/d/wakelock_restricted"
printf 'com.example.sync 10\n' > "$T/am.log.buckets"
run 1 40
grep -q 'set-standby-bucket com.example.sync restricted' "$T/am.log" && f "an app used today was restricted"
grep -q '^com.example.sync|3720|0|used_today$' "$A" || f "used-today verdict not reported"
printf 'com.example.sync 40\n' > "$T/am.log.buckets"
run 1 40

# Switched off again: everything ASB restricted is handed back and the records cleared.
: > "$T/am.log"
run 0 40
grep -q 'set-standby-bucket com.example.sync active' "$T/am.log" || f "off did not release the restricted bucket"
grep -q 'appops set com.example.sync WIFI_MULTICAST default' "$T/am.log" || f "off did not restore multicast default"
[ -f "$T/d/wakelock_restricted" ] && f "restricted record kept after off"

# fix288: a ROM whose dumpsys does not know --charged: one plain read, same ranking.
: > "$T/ds.log"; rm -f "$T/d/wakelock_apps"
printf 'wakelock_action=0\n' > "$T/mod/config/governor.conf"
BS_NOCHARGED=1 AM_LOG="$T/am.log" DS_LOG="$T/ds.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" \
  sh "$SRC" >/dev/null 2>&1
[ "$(grep -c '^batterystats' "$T/ds.log")" = 2 ] && grep -qx 'batterystats' "$T/ds.log" || f "fix288: no plain read after --charged was refused: $(tr '\n' ';' < "$T/ds.log")"
grep -q '^com.example.sync|3720|' "$T/d/wakelock_apps" 2>/dev/null || f "fix288: the fallback read was not parsed"
[ "$fail" = 0 ] && echo "PASS wakelock watcher runtime"
exit "$fail"
)

t_wakelock_watch_safety_contract() (
# Contract: screen-off wake mitigation must remain conservative and must never silently
# restrict notification-bearing messaging packages observed in real wake-source context.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
fail() { echo "FAIL wakelock watcher safety: $*" >&2; exit 1; }
need() { grep -Fq -- "$2" "$1" || fail "missing [$2]"; }
absent() { ! grep -Eq -- "$2" "$1" || fail "unsafe pattern [$2]"; }

[ -f "$SRC" ] || fail 'missing runtime watcher'
sh -n "$SRC" || fail 'shell syntax'

# Measurement may run, but state-changing action remains opt-in and only after a truly long,
# demonstrably awake screen-off window; this excludes ordinary foreground/wake transients.
need "$SRC" 'case "$(_cfg wakelock_action)" in'
need "$SRC" '[ "${_win:-0}" -ge 45 ]'
need "$SRC" '[ "${_awake:-0}" -ge 25 ]'
need "$SRC" 'pm list packages -3'
need "$SRC" 'am set-standby-bucket "$_p" restricted'
absent "$SRC" 'am[[:space:]]+(force-stop|kill|crash)'

# A comment promises messaging protection. Match packages that do not literally contain
# "messaging" as well, including WhatsApp observed in Debug 6 and major common messengers.
for protected in '*whatsapp*' '*telegram*' '*signal*' '*viber*' '*discord*' '*wechat*'; do
  need "$SRC" "$protected"
done
need "$SRC" 'never auto-restrict them here'

# Kernel/system wake sources and multicast remain report-only; no attempt is made to release
# another component's wakelock directly.
need "$SRC" 'Never a kernel source, never a'
need "$SRC" 'asb_wl_relax_multicast'
absent "$SRC" 'wake_unlock'

echo 'PASS wakelock watcher safety contract'
)

t_webui_audio_release_runtime() (
# Runtime (fix130): the WebUI lets go of the audio output between sounds.
#
# The UI sounds shared one AudioContext that, once created, stayed running for the life of
# the page - an open output stream rendering silence while someone read the Monitor. An
# OP15 capture found AudioMix held for the root manager's WebView. The REAL sound block is
# cut out of index.html and run on a fake AudioContext and a fake clock: suspended 1.5 s
# after the last note, not before; a long sound (the saucer) holds it; a hidden page lets go
# at once; the next tap resumes.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/webroot/index.html"
fail() { echo "FAIL webui audio release: $*" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "SKIP webui audio release: no node"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_s="$(grep -n '^let _uiAudioCtx = null;$' "$W" | head -1 | cut -d: -f1)"
_e="$(grep -n '^  } catch (e) { /\* no WebAudio: stay silent \*/ }' "$W" | head -1 | cut -d: -f1)"
[ -n "$_s" ] && [ -n "$_e" ] || fail "sound block not found"
{ sed -n "${_s},${_e}p" "$W"; echo "}"; } > "$T/s.js"
grep -q 'uiAudioRelease(ctx, now + DUR + 1)' "$W" || fail "the saucer does not hold the context"
sed -n '/^const UI_SONIC = {/,/^};/p' "$W" > "$T/u.js"
[ -s "$T/u.js" ] || fail "UI_SONIC not found"
cat > "$T/run.js" <<'X'
const fs = require('fs');
let now = 0; const timers = [];
global.setTimeout = (fn, ms) => { const t = { at: now + ms / 1000, fn, live: true }; timers.push(t); return t; };
global.clearTimeout = (t) => { if (t) t.live = false; };
function advance(s) {
  const end = now + s;
  for (;;) {
    const due = timers.filter(t => t.live && t.at <= end).sort((a, b) => a.at - b.at)[0];
    if (!due) break;
    now = due.at; due.live = false; due.fn();
  }
  now = end;
}
const listeners = {};
global.document = { hidden: false, addEventListener: (k, f) => { listeners[k] = f; } };
let suspends = 0, resumes = 0;
class FakeCtx {
  constructor() { this.state = 'running'; this.destination = {}; }
  get currentTime() { return now; }
  suspend() { this.state = 'suspended'; suspends++; }
  resume() { this.state = 'running'; resumes++; }
  createOscillator() { return { frequency: { setValueAtTime() {}, exponentialRampToValueAtTime() {} }, connect() {}, start() {}, stop() {} }; }
  createGain() { return { gain: { setValueAtTime() {}, exponentialRampToValueAtTime() {} }, connect() {} }; }
}
global.window = { AudioContext: FakeCtx };
global.asbStartupLater = () => {};
eval(fs.readFileSync(process.argv[2], 'utf8') + fs.readFileSync(process.argv[3], 'utf8') +
  `
  const out = [];
  _uiOtherAudioAt = performance.now();
  uiSound('nav');
  advance(1.0); out.push('t1=' + suspends);
  advance(1.0); out.push('t2=' + suspends);
  uiSound('success'); out.push('resumed=' + resumes);
  uiAudioRelease(_uiAudioCtx, now + 11);
  uiSound('nav');
  advance(5); out.push('t3=' + suspends);
  advance(8); out.push('t4=' + suspends);
  uiSound('nav'); document.hidden = true; listeners.visibilitychange(); out.push('hidden=' + _uiAudioCtx.state);
  console.log(out.join(' '));
`);
X
r="$(node "$T/run.js" "$T/u.js" "$T/s.js")"
[ "$r" = "t1=0 t2=1 resumed=1 t3=1 t4=2 hidden=suspended" ] || fail "release timing wrong: $r"
echo "PASS webui audio release: suspended 1.5 s after the last sound, held for long sounds, released when hidden"
)

t_wifi_default_vpn_runtime() (
# Runtime (fix148): "leave bad Wi-Fi" sees Wi-Fi under a VPN.
#
# CPH2769 capture 13290: a proxy app held the default route all day ("1.1.1.1 dev tun0 table
# tun0"), Wi-Fi was up beneath it, and the watcher reported "waiting_for_wifi_default_route"
# the whole time - it never looked at the Wi-Fi it was meant to judge. The tunnel rides on the
# system default network, which netd names in its rule for unmarked local traffic with no uid
# range. The REAL function runs here against a stubbed ip(8).
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wifi default vpn: $*" >&2; fail=1; }
awk '/^_wifi_default\(\) \{/ { p = 1 } p { print } p && /^}/ { exit }' "$ROOT/runtime/asb_wifi_fallback.sh" > "$T/fn.sh"
[ -s "$T/fn.sh" ] || { echo "FAIL wifi default vpn: _wifi_default not found" >&2; exit 1; }
mkdir -p "$T/bin"
cat > "$T/bin/ip" <<'X'
#!/bin/sh
case "$1 $2" in
  "route get") cat "$T/route" ;;
  "rule show") cat "$T/rules" ;;
esac
X
chmod 0755 "$T/bin/ip"
case_() {   # route rules-file-content -> 0/1
  printf '%s\n' "$1" > "$T/route"; printf '%s\n' "$2" > "$T/rules"
  T="$T" PATH="$T/bin:$PATH" sh -c '. "$1"; _wifi_default' x "$T/fn.sh" && echo yes || echo no
}
RULES_WIFI='0:	from all lookup local
13000:	from all fwmark 0x0/0x20000 iif lo uidrange 0-99999 lookup tun0
16000:	from all fwmark 0x10064/0x1ffff iif lo lookup wlan0
22000:	from all fwmark 0x0/0x10000 lookup legacy_system
25000:	from all fwmark 0x0/0xffff iif lo uidrange 10500-10500 lookup rmnet_data2
31000:	from all fwmark 0x0/0xffff iif lo lookup wlan0
32000:	from all unreachable'
RULES_MOBILE="$(printf '%s\n' "$RULES_WIFI" | sed 's/^31000:.*/31000:	from all fwmark 0x0\/0xffff iif lo lookup rmnet_data2/')"
[ "$(case_ '1.1.1.1 via 192.168.1.1 dev wlan0 table wlan0 src 192.168.1.9' "$RULES_MOBILE")" = yes ] || f "plain Wi-Fi route"
[ "$(case_ '1.1.1.1 dev tun0 table tun0 src 26.26.26.1 uid 0' "$RULES_WIFI")" = yes ] || f "VPN over Wi-Fi not seen as Wi-Fi"
[ "$(case_ '1.1.1.1 dev tun0 table tun0 src 26.26.26.1 uid 0' "$RULES_MOBILE")" = no ] || f "VPN over mobile data taken for Wi-Fi"
[ "$(case_ '1.1.1.1 via 10.0.0.1 dev rmnet_data2 table rmnet_data2' "$RULES_WIFI")" = no ] || f "mobile route taken for Wi-Fi (the rule is only asked behind a tunnel)"
# A per-app default (uidrange) pointing at Wi-Fi is not the system default.
RULES_APP="$(printf '%s\n' "$RULES_MOBILE" | sed 's/uidrange 10500-10500 lookup rmnet_data2/uidrange 10500-10500 lookup wlan0/')"
[ "$(case_ '1.1.1.1 dev tun0 table tun0' "$RULES_APP")" = no ] || f "a per-app Wi-Fi default read as the system default"
# The 5G-only-when-needed / screen-off LTE check asks the same rule behind a tunnel: a Wi-Fi
# that is connected but not the default keeps a default route in its own table.
awk '/^_on_mobile\(\) \{/ { p = 1 } p { print } p && /^}/ { exit }' "$ROOT/runtime/asb_lte_screenoff.sh" > "$T/om.sh"
cat > "$T/bin/ip" <<'X'
#!/bin/sh
case "$1 $2" in
  "route get") cat "$T/route" ;;
  "rule show") cat "$T/rules" ;;
  "route show") printf '%s\n' 'default via 192.168.1.1 dev wlan0 table wlan0 proto static' 'default via 10.0.0.1 dev rmnet_data2 table rmnet_data2 proto static' ;;
esac
X
chmod 0755 "$T/bin/ip"
om() { printf '%s\n' "$1" > "$T/route"; printf '%s\n' "$2" > "$T/rules"
  T="$T" PATH="$T/bin:$PATH" sh -c '_IPB=ip; . "$1"; _on_mobile' x "$T/om.sh" && echo yes || echo no; }
[ "$(om '1.1.1.1 dev tun0 table tun0' "$RULES_MOBILE")" = yes ] || f "LTE check: VPN over mobile with Wi-Fi connected read as Wi-Fi"
[ "$(om '1.1.1.1 dev tun0 table tun0' "$RULES_WIFI")" = no ] || f "LTE check: VPN over Wi-Fi read as mobile"
[ "$fail" = 0 ] && echo "PASS wifi default vpn: Wi-Fi under a tunnel recognised from netd's default-network rule"
exit "$fail"
)

t_wifi_leave_fast_confirm_runtime() (
# Runtime (fix151): once Wi-Fi starts failing, the watcher looks again in 3 s, not 8.
#
# Tester on fix150: "it leaves Wi-Fi about 10 s sooner than before, but not all the way - it
# still holds a dead access point for about 10 s". Three weak passes 8 s apart are 16-24 s
# from the first weak reading to the release. The confirmation itself is unchanged (three
# readings in a row); only the wait between them is short once a streak has begun. A strong
# link that lost validation on "unusable" keeps the 8 s cadence: that is the captive-portal
# grace. The REAL watcher runs on mocked Android commands and a sleep that records its
# argument.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wifi_fallback.sh"
fail() { echo "FAIL wifi leave fast confirm: $*" >&2; exit 1; }
T="$(mktemp -d)"
REAL_SLEEP="$(command -v sleep)"
cleanup() { [ -n "${WPID:-}" ] && kill "$WPID" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
mkdir -p "$T/mod/runtime" "$T/mod/config" "$T/bin" "$T/state"
cp "$SRC" "$T/mod/runtime/asb_wifi_fallback.sh"
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
case "$1" in power) echo 'mWakefulness=Awake' ;; wifi) cat "$ASB_WIFI_DUMP" ;; esac
X
cat > "$T/bin/settings" <<'X'
#!/bin/sh
case "$1:$2:$3" in get:global:airplane_mode_on) echo 0 ;; get:global:mobile_data) echo 1 ;; get:*) echo null ;; esac
X
cat > "$T/bin/ip" <<'X'
#!/bin/sh
[ "$1" = route ] && [ "$2" = get ] && echo '1.1.1.1 via 192.168.1.1 dev wlan0 src 192.168.1.9'
X
cat > "$T/bin/svc" <<'X'
#!/bin/sh
printf '%s\n' "$*" >> "$ASB_SVC_LOG"
X
cat > "$T/bin/sleep" <<X
#!/bin/sh
printf '%s\n' "\$1" >> "$T/sleeps"
exec "$REAL_SLEEP" 0.02
X
chmod 0755 "$T/bin/"*
export PATH="$T/bin:$PATH" ASB_WIFI_DUMP="$T/wifi.dump" ASB_SVC_LOG="$T/svc.log"
export ASB_WIFI_FALLBACK_STATE_DIR="$T/state" ASB_GOV_STATE="$T/gov"
printf 'state=MODERATE\nscreen=1\n' > "$T/gov"
watch_until_disable() {   # rung dump-rssi dump-validated
  printf 'radio_policy_enable=0\nnet_wifi_leave=%s\nnet_wifi_leave_dbm=-80\n' "$1" > "$T/mod/config/governor.conf"
  printf 'mWifiInfo SSID: "home", RSSI: %s, Link speed: 6Mbps\nNetworkInfo: VALIDATED=%s\n' "$2" "$3" > "$T/wifi.dump"
  rm -f "$T/svc.log" "$T/sleeps" "$T/state/"wifi_fallback.* 2>/dev/null; rm -rf "$T/state/wifi_fallback.watch.lock"
  MODDIR="$T/mod" sh "$T/mod/runtime/asb_wifi_fallback.sh" watch </dev/null >/dev/null 2>&1 &
  WPID=$!
  if [ "$1" != weak ]; then
    printf 'mWifiInfo SSID: "home", RSSI: %s, Link speed: 6Mbps\nNetworkInfo: VALIDATED=true\n' "$2" > "$T/wifi.dump"
    n=0; while ! grep -q 'fallback armed' "$T/state/wifi_fallback.log" 2>/dev/null && [ "$n" -lt 200 ]; do "$REAL_SLEEP" 0.05; n=$((n + 1)); done
    : > "$T/sleeps"
    printf 'mWifiInfo SSID: "home", RSSI: %s, Link speed: 6Mbps\nNetworkInfo: VALIDATED=%s\n' "$2" "$3" > "$T/wifi.dump"
  fi
  n=0; while ! grep -qx 'wifi disable' "$T/svc.log" 2>/dev/null && [ "$n" -lt 300 ]; do "$REAL_SLEEP" 0.05; n=$((n + 1)); done
  kill "$WPID" 2>/dev/null; wait "$WPID" 2>/dev/null || true; WPID=""
  grep -qx 'wifi disable' "$T/svc.log" 2>/dev/null
}
# 1. Walking out of range: -85 dBm, still validated. Passes 3 s apart, then the release.
watch_until_disable weak -85 true || fail "weak rung did not leave a -85 dBm link"
[ "$(head -2 "$T/sleeps" | tr '\n' ' ')" = "3 3 " ] || fail "out-of-range passes not 3 s apart: $(tr '\n' ' ' < "$T/sleeps")"
grep -q 'out of range (rssi=-85) pass 2/3' "$T/state/wifi_fallback.log" || fail "the confirmation got shorter than three readings"
# 2. aggressive, strong link without internet: also 3 s apart.
watch_until_disable aggressive -50 false || fail "aggressive rung did not leave an unvalidated link"
grep -q 'unvalidated Wi-Fi pass 1/3' "$T/state/wifi_fallback.log" || fail "aggressive skipped its confirmation"
grep -qx 3 "$T/sleeps" || fail "aggressive confirmation not fast: $(tr '\n' ' ' < "$T/sleeps")"
# 3. unusable, strong link without internet (a captive portal, a dead router): the 8 s grace stays.
watch_until_disable unusable -50 false || fail "unusable rung did not leave an unvalidated link"
grep -qx 3 "$T/sleeps" && fail "unusable lost its captive-portal grace: $(tr '\n' ' ' < "$T/sleeps")"
echo "PASS wifi leave fast confirm: 3 s between failing readings (out of range, aggressive), 8 s grace on unusable"
)

t_wifi_leave_marginal_runtime() (
# Runtime (fix242): Wi-Fi that hangs on at a marginal signal is left.
#
# Field report (fix233, CPH2769, aggressive rung, a proxy VPN on): between two access points
# neither link works, the phone stays on Wi-Fi and mobile data never takes over - the user has
# to switch Wi-Fi off by hand. Three gaps: the out-of-range streak needed three readings IN A
# ROW, so a signal bobbing around -80 dBm reset it every other pass; a link at -74 dBm that no
# longer passes traffic still reads "validated" (Android re-validates only after a data stall);
# and behind a VPN the system default network was taken only from netd's rule text. The REAL
# watcher functions run here on mocked ip/ping/dumpsys/svc:
#   - three weak readings out of the last four leave, a lone weak reading does not;
#   - on unusable/aggressive, an access point that answered before and now stays silent twice
#     at a marginal signal is left; one that never answered (ICMP blocked) is never judged;
#     weak never probes;
#   - behind a tunnel, dumpsys connectivity naming Wi-Fi as the default network counts.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wifi leave marginal: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/state" "$T/mod/config"
sed '/^case "\${1:-reconcile}" in/,$d' "$ROOT/runtime/asb_wifi_fallback.sh" > "$T/lib.sh"
cat > "$T/bin/ip" <<'X'
#!/bin/sh
case "$1 $2" in
  "route get") cat "$T/route" ;;
  "rule show") cat "$T/rules" 2>/dev/null ;;
  "route show") [ "$4" = wlan0 ] && echo 'default via 192.168.1.1 dev wlan0 proto static' ;;
esac
X
cat > "$T/bin/ping" <<'X'
#!/bin/sh
echo "$*" >> "$T/pings"
exit "$(cat "$T/ping_rc")"
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
case "$1" in
  power) echo 'mWakefulness=Awake' ;;
  wifi) printf 'mWifiInfo SSID: "home", RSSI: %s, Link speed: 6Mbps\nNetworkInfo: VALIDATED=true\n' "$(cat "$T/rssi")" ;;
  connectivity) cat "$T/conn" 2>/dev/null ;;
esac
X
cat > "$T/bin/settings" <<'X'
#!/bin/sh
case "$1:$2:$3" in get:global:airplane_mode_on) echo 0 ;; get:global:mobile_data) echo 1 ;; *) echo null ;; esac
X
cat > "$T/bin/svc" <<'X'
#!/bin/sh
echo "$*" >> "$T/svc"
X
chmod 0755 "$T/bin/"*
printf 'state=MODERATE\nscreen=1\n' > "$T/gov"
echo '1.1.1.1 via 192.168.1.1 dev wlan0 table wlan0 src 192.168.1.9' > "$T/route"
run() {   # rung, then a sequence of rssi:ping_rc passes -> prints released|kept
  printf 'net_wifi_leave=%s\nnet_wifi_leave_dbm=-80\n' "$1" > "$T/mod/config/governor.conf"; shift
  rm -f "$T/svc" "$T/pings" "$T/state/"wifi_fallback.*
  T="$T" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WIFI_FALLBACK_STATE_DIR="$T/state" ASB_GOV_STATE="$T/gov" \
    sh -c '. "$1"; shift; for p in "$@"; do echo "${p%%:*}" > "$T/rssi"; echo "${p#*:}" > "$T/ping_rc"; _try_release; done' x "$T/lib.sh" "$@"
  grep -qx 'wifi disable' "$T/svc" 2>/dev/null && echo released || echo kept
}
[ "$(run weak -85:0 -78:0 -85:0 -85:0)" = released ] || f "three weak readings out of four did not leave (signal bobbing around the threshold)"
[ "$(run weak -85:0 -78:0 -78:0 -85:0 -78:0)" = kept ] || f "a lone weak reading among strong ones left Wi-Fi"
grep -q 'out of range (rssi=-85) - releasing' "$T/state/wifi_fallback.log" 2>/dev/null && f "release logged on a kept link"
[ "$(run aggressive -60:0 -75:1 -75:1)" = released ] || f "a silent access point at -75 dBm was kept on aggressive"
grep -q 'link dead (gateway 192.168.1.1 silent, rssi=-75) - releasing' "$T/state/wifi_fallback.log" || f "dead-link release not logged"
[ "$(run aggressive -75:1 -75:1 -75:1)" = kept ] || f "an access point that never answered (ICMP blocked) was judged dead"
[ "$(run aggressive -60:0 -75:1 -60:0 -75:1)" = kept ] || f "two silences separated by an answer counted as a dead link"
[ "$(run unusable -74:0 -75:1 -76:1)" = released ] || f "unusable did not leave a dead link"
[ "$(run aggressive -50:1 -50:1 -50:1)" = kept ] || f "a strong link was probed into a release"
run weak -75:1 -75:1 -75:1 >/dev/null
[ ! -s "$T/pings" ] || f "the weak rung probed the access point"
awk '/^_wifi_default\(\) \{/ { p = 1 } p { print } p && /^}/ { exit }' "$ROOT/runtime/asb_wifi_fallback.sh" > "$T/wd.sh"
vpn() { echo '1.1.1.1 dev tun0 table tun0 src 26.26.26.1 uid 0' > "$T/route"; printf '%s\n' "$1" > "$T/rules"; printf '%s\n' "$2" > "$T/conn"
  T="$T" PATH="$T/bin:$PATH" sh -c '. "$1"; _wifi_default' x "$T/wd.sh" && echo yes || echo no; }
CONN_WIFI='Active default network: 105
Current Networks:
  NetworkAgentInfo{network{104}  handle{1}  ni{MOBILE CONNECTED extra: internet}  lp{{InterfaceName: rmnet_data2 LinkAddresses: [ 10.1.1.2/30 ]}}
  NetworkAgentInfo{network{105}  handle{2}  ni{WIFI CONNECTED extra: }  lp{{InterfaceName: wlan0 LinkAddresses: [ 192.168.1.9/24 ]}}
  NetworkAgentInfo{network{106}  handle{3}  ni{VPN CONNECTED extra: }  lp{{InterfaceName: tun0 LinkAddresses: [ 26.26.26.1/30 ]}}'
CONN_MOBILE="$(printf '%s\n' "$CONN_WIFI" | sed 's/^Active default network: 105/Active default network: 104/')"
[ "$(vpn '0:	from all lookup local' "$CONN_WIFI")" = yes ] || f "VPN over Wi-Fi not recognised from dumpsys connectivity when the rule text differs"
[ "$(vpn '0:	from all lookup local' "$CONN_MOBILE")" = no ] || f "VPN over mobile data taken for Wi-Fi via dumpsys"
[ "$(vpn '0:	from all lookup local' '')" = no ] || f "no connectivity dump read as Wi-Fi"
[ "$fail" = 0 ] && echo "PASS wifi leave marginal: 3-of-4 weak readings leave, a silent access point at a marginal signal is left on unusable/aggressive, ICMP-blind routers are never judged, Wi-Fi under a VPN found through the default network"
exit "$fail"
)

t_wifi_leave_rungs_runtime() (
# Runtime (fix134): "Leave bad Wi-Fi" works on every rung, with or without the cellular master.
#
# Field report on V65-debug6: "leave bad Wi-Fi does not seem to work - tried different
# settings, it holds the Wi-Fi to the last". The watcher only ran on "aggressive" AND only
# with radio_policy_enable=1; "weak" (card: "leave when the signal falls below -80 dBm")
# never left anything, and "unusable" never even wrote Android's avoid-bad-Wi-Fi switch from
# the card. The REAL script runs here against mocked Android commands.
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wifi_fallback.sh"
fail() { echo "FAIL wifi leave rungs: $*" >&2; exit 1; }
TMP="$(mktemp -d)"
trap 'MODDIR="$TMP/mod" sh "$TMP/mod/runtime/asb_wifi_fallback.sh" stop >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/mod/runtime" "$TMP/mod/config" "$TMP/bin" "$TMP/state"
cp "$SRC" "$TMP/mod/runtime/asb_wifi_fallback.sh"
cat > "$TMP/bin/dumpsys" <<'EOF'
#!/bin/sh
case "$1" in
  power) printf '%s\n' 'mWakefulness=Awake' ;;
  wifi) cat "$ASB_WIFI_DUMP" ;;
esac
EOF
cat > "$TMP/bin/settings" <<'EOF'
#!/bin/sh
case "$1:$2:$3" in
  get:global:airplane_mode_on) echo 0 ;;
  get:global:mobile_data) echo 1 ;;
  get:*) echo null ;;
esac
EOF
cat > "$TMP/bin/ip" <<'EOF'
#!/bin/sh
[ "$1" = route ] && [ "$2" = get ] && printf '%s\n' '1.1.1.1 via 192.168.1.1 dev wlan0 src 192.168.1.9'
EOF
cat > "$TMP/bin/svc" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$ASB_SVC_LOG"
EOF
chmod 0755 "$TMP/bin/"*
export PATH="$TMP/bin:$PATH" ASB_WIFI_DUMP="$TMP/wifi.dump" ASB_SVC_LOG="$TMP/svc.log"
export ASB_WIFI_FALLBACK_STATE_DIR="$TMP/state" ASB_GOV_STATE="$TMP/gov_state"
run() {
  MODDIR="$TMP/mod" ASB_WIFI_FALLBACK_INTERVAL_S=1 ASB_WIFI_FALLBACK_RELEASE_S=2 \
    ASB_WIFI_FALLBACK_COOLDOWN_S=2 ASB_WIFI_FALLBACK_IDLE_INTERVAL_S=1 \
    sh "$TMP/mod/runtime/asb_wifi_fallback.sh" "$@"
}
count() { local c; c="$(grep -cx "$1" "$TMP/svc.log" 2>/dev/null || true)"; echo "${c:-0}"; }
wait_count() {   # line, at least n, tries (0.1 s)
  local n=0; while [ "$(count "$1")" -lt "$2" ] && [ "$n" -lt "${3:-150}" ]; do sleep 0.1; n=$((n + 1)); done
  [ "$(count "$1")" -ge "$2" ]
}
dump() { printf 'mWifiInfo SSID: "home", RSSI: %s, Link speed: 6Mbps\nNetworkInfo: VALIDATED=%s\n' "$1" "$2" > "$TMP/wifi.dump"; }
screen() { printf 'state=MODERATE\nscreen=%s\n' "$1" > "$TMP/gov_state"; }
# /proc/net/wireless on the host has no wlan line, so the RSSI comes from the dump fallback.

# 1. weak, cellular master OFF: a validated link at -85 dBm is left after three weak passes.
printf 'radio_policy_enable=0\nnet_wifi_leave=weak\nnet_wifi_leave_dbm=-80\n' > "$TMP/mod/config/governor.conf"
screen 1; dump -85 true
run reconcile
wait_count 'wifi disable' 1 || fail "weak rung with the master off never left a -85 dBm link"
wait_count 'wifi enable' 1 || fail "Wi-Fi not given back after the release window"
grep -q 'out of range (rssi=-85) - releasing Wi-Fi default route for 2s' "$TMP/state/wifi_fallback.log" \
  || fail "first release window is not RELEASE_S"

# 2. It comes straight back to the same weak link: the next window doubles.
wait_count 'wifi disable' 2 || fail "second release did not happen"
grep -q 'releasing Wi-Fi default route for 4s' "$TMP/state/wifi_fallback.log" || fail "release window did not double"

# 3. A new threshold applies without restarting the watcher (it was frozen at the first pass).
printf 'radio_policy_enable=0\nnet_wifi_leave=weak\nnet_wifi_leave_dbm=-90\n' > "$TMP/mod/config/governor.conf"
wait_count 'wifi enable' 2 || fail "second window not closed"
before="$(count 'wifi disable')"
sleep 4
[ "$(count 'wifi disable')" -eq "$before" ] || fail "-85 dBm released with the threshold at -90 (stale threshold)"

# 4. Screen off (governor says so): nothing is decided.
printf 'radio_policy_enable=0\nnet_wifi_leave=weak\nnet_wifi_leave_dbm=-80\n' > "$TMP/mod/config/governor.conf"
screen 0
sleep 4
[ "$(count 'wifi disable')" -eq "$before" ] || fail "released with the screen off"
# A stale governor state (older than 5 min) is not trusted: dumpsys answers (Awake).
touch -d '@1' "$TMP/gov_state" 2>/dev/null || touch -t 197001010000 "$TMP/gov_state"
wait_count 'wifi disable' $((before + 1)) || fail "a stale screen=0 kept the watcher blind"
screen 1

# 5. weak never reads validation; a strong link is kept.
run stop
rm -f "$TMP/svc.log" "$TMP/state/wifi_fallback.log"
dump -50 false
run reconcile
sleep 4
[ ! -s "$TMP/svc.log" ] || fail "weak rung acted on validation"
run stop

# 6. unusable, master OFF: an attachment that validated and then lost validation is released.
printf 'radio_policy_enable=0\nnet_wifi_leave=unusable\nnet_wifi_leave_dbm=-80\n' > "$TMP/mod/config/governor.conf"
rm -f "$TMP/svc.log" "$TMP/state/wifi_fallback.log"
dump -50 true
run reconcile
n=0; while ! grep -q 'fallback armed' "$TMP/state/wifi_fallback.log" 2>/dev/null && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
dump -50 false
wait_count 'wifi disable' 1 200 || fail "unusable rung did not release an unvalidated link"
# The watcher writes this line just after svc returns, so a loaded runner can read the log first.
n=0; while ! grep -q 'released unvalidated Wi-Fi default route' "$TMP/state/wifi_fallback.log" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
grep -q 'released unvalidated Wi-Fi default route' "$TMP/state/wifi_fallback.log" || fail "validation release not logged"

# 7. off stops the watcher.
printf 'radio_policy_enable=0\nnet_wifi_leave=off\n' > "$TMP/mod/config/governor.conf"
run reconcile
n=0; while [ -e "$TMP/state/wifi_fallback.pid" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
[ ! -e "$TMP/state/wifi_fallback.pid" ] || fail "off did not stop the watcher"
[ "$(run status)" = off ] || fail "status after off: $(run status)"
echo "PASS wifi leave rungs: weak/unusable work without the cellular master, windows escalate, threshold is live"
)

t_wifi_scan_rungs_contract() (
# Contract: the six wifi_scan_throttle rungs write a valid boolean plus an interval,
# and auto/unknown values write nothing.
#
# Field bug: the shipped default wifi_scan_throttle=2 fell into the "2|*)" branch, which
# wrote the rung number into the BOOLEAN key wifi_scan_throttle_enabled. A framework
# consumer reading getInt(...)==1 then saw throttling as disabled, so the default install
# ran Wi-Fi scanning unthrottled - the status screen on the reference device showed
# exactly that - while no wifi_scan_interval_ms was ever written for the rung either.
# A device that had previously been on rung 0 kept its day-long interval with throttling
# merely "on". Both keys must now be written together, per rung, and nothing at all for
# auto.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
NET="$ROOT/runtime/asb_net_apply.sh"
ACTION="$ROOT/action.sh"
CONF="$ROOT/config/governor.conf.shipped"
fail() { echo "FAIL wifi scan rungs: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in ${1#$ROOT/}"; }
absent() { grep -Fq "$2" "$1" && fail "forbidden [$2] in ${1#$ROOT/}" || true; }

[ -f "$NET" ] || fail "asb_net_apply.sh not found"

# Every rung writes the boolean and the interval together.
need "$NET" '_wt_write 1 86400000'   # 0: no background scanning
need "$NET" '_wt_write 1 600000'     # 1: every 10 minutes
need "$NET" '_wt_write 1 300000'     # 2: every 5 minutes (framework default)
need "$NET" '_wt_write 1 120000'     # 3: every 2 minutes
need "$NET" '_wt_write 0 300000'     # 4: unthrottled, interval reset for re-enable
need "$NET" '_wt_write 1 1800000'    # 5: every 30 minutes

# The rung number must never be written into the boolean key.
absent "$NET" 'wifi_scan_throttle_enabled "$_wt"'
absent "$NET" 'wifi_scan_throttle_enabled 2 '

# auto and unrecognised values touch nothing.
need "$NET" '*) : ;;'

# The write is verified by read-back, failures included.
need "$NET" 'scan_throttle=FAILED'
need "$NET" 'settings get global wifi_scan_throttle_enabled'

# The shipped default stays 2, and the documented scale matches the code.
need "$CONF" 'wifi_scan_throttle=2'
need "$CONF" '2 = every 5 minutes (framework default)'

# action.sh labels describe the rungs as they actually behave: 0 stops background
# scanning, 4 is the unthrottled one, 5 is the 30-minute battery rung, and the shipped default is named.
need "$ACTION" 'background scanning off'
need "$ACTION" 'every 5 min (framework default)'
need "$ACTION" 'unthrottled (roams sooner, costs battery)'
need "$ACTION" 'every 30 min (battery rung; slower network discovery)'
need "$ROOT/webroot/index.html" "key:'wifi_scan_throttle', type:'range', def:'2', min:0, max:5"
need "$ROOT/webroot/index.html" 'const m = { 1: 10, 2: 5, 3: 2, 5: 30 }[v];'

echo "PASS wifi scan rungs contract"
)

t_thermal_keepalive_runtime() (
# Runtime (fix166): a sleeping phone still reads its temperature now and then.
#
# Capture 29835: a 9 s face unlock at 06:20 left the die at 46 C, the screen-off cooldown engaged
# on that reading, and deep-idle economy then skipped every zone read - the state file said
# temp=46, temp_age_s=0 and thermal_cooldown=1 until 08:25 while the zones read 30-39 C, because
# the cooldown releases only on a reading. The REAL keepalive rule, cut from the governor, drives
# that night against the 40 C release: the cooldown ends within two minutes, a normal deep idle
# reads every five, never every tick; then the loop is checked to apply it after every skip rule
# and to publish the true age.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL thermal keepalive: $*" >&2; exit 1; }
awk '/asb_therm_keepalive_due\(time\(NULL\), g_last_thermal_read_ts, fsm.thermal_cooldown\)/{k=NR}
     /if \(fsm.plan.thermal_div > 1\) \{/{d=NR} /int deep_idle_economy = /{e=NR}
     /if \(g_quiet_wake_ramp >= 3\) \{ need_hr = 0; need_thermal = 0; \}/{r=NR}
     /metrics_read_all\(&metrics, need_hr, need_thermal\);/{m=NR}
     /metrics.therm.temp_age_s = \(int\)\(time\(NULL\) - g_last_thermal_read_ts\);/{a=NR}
     END{exit !(k && e && r && d && k > e && k > r && k > d && m > k && a > m)}' "$G" \
  || fail "the keepalive must follow every skip rule, precede the read, and the true age must follow it"
grep -q 'thermal_cooldown=%d\\ntherm_keepalive_reads=%lu\\ntemp_read_epoch=%ld\\n' "$G" || fail "keepalive reads not published"
CC=""; for c in ${HOST_CC:-} gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS thermal keepalive (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
awk '/^#define ASB_THERM_KEEPALIVE_S /{on=1} on{print} on&&/^static int asb_therm_keepalive_due\(/{f=1} f&&/^}$/{exit}' "$G" > "$T/k.c"
grep -q 'ASB_THERM_KEEPALIVE_COOL_S' "$T/k.c" || fail "keepalive block not found"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <time.h>
#include "k.c"
static int zone_at(long s) { return s < 60 ? 46 : (s < 1800 ? 37 : 33); }
int main(void) {
    int bad = 0;
    time_t t0 = 1792297246, last = t0, now;
    int cool = 1, reads = 0;
    long released = -1;
    for (now = t0 + 45; now <= t0 + 2 * 3600; now += 45) {
        if (!asb_therm_keepalive_due(now, last, cool)) continue;
        reads++; last = now;
        int c = zone_at((long)(now - t0));
        if (c >= 45) cool = 1; else if (c <= 40) cool = 0;
        if (!cool && released < 0) released = (long)(now - t0);
    }
    if (released < 0 || released > 120) { printf("cooldown released at %lds, want <= 120 s\n", released); bad = 1; }
    if (reads < 20 || reads > 30) { printf("%d reads in two hours of deep idle, want one per ~5 min\n", reads); bad = 1; }
    if (!asb_therm_keepalive_due(t0, 0, 0)) { printf("never read: not due\n"); bad = 1; }
    if (!asb_therm_keepalive_due(t0 - 10, t0, 0)) { printf("clock went back: not due\n"); bad = 1; }
    if (asb_therm_keepalive_due(t0 + 59, t0, 1) || !asb_therm_keepalive_due(t0 + 60, t0, 1)) { printf("cooldown cadence\n"); bad = 1; }
    if (asb_therm_keepalive_due(t0 + 299, t0, 0) || !asb_therm_keepalive_due(t0 + 300, t0, 0)) { printf("idle cadence\n"); bad = 1; }
    if (!bad) printf("ok\n");
    return bad;
}
X
"$CC" -O1 -Wall -Wno-unused-function -Wno-unused-variable -I"$T" -o "$T/t" "$T/t.c" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness did not compile"; }
out="$("$T/t")" || { printf '%s\n' "$out" >&2; fail "keepalive wrong"; }
echo "PASS thermal keepalive: the 29835 cooldown releases within two minutes, deep idle reads every five, the published age is the real one"
)

t_action_refused_summary_runtime() (
# Runtime (fix320): a successful governor pass must not hide a ROM-refused Android key.
# The REAL final Action block reads the latest result per domain/key, not a stale refusal.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/action.sh"
fail() { echo "FAIL action refused summary: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  echo '_bad=""; _f() { _fmt="$1"; shift; printf "$_fmt\\n" "$@"; }'
  sed -n '/^T_ALL_OK=/p; /^T_ALL_REFUSED=/p' "$A"
  sed -n '/^if \[ -n "\$_bad" \]; then$/,/^fi$/p' "$A"
} | sed "s#/data/adb/asb/apply_ledger#$T/ledger#g" > "$T/run.sh"
grep -q '_act_ref_rows=' "$T/run.sh" || fail 'real summary block not extracted'
run() { sh "$T/run.sh"; }
: > "$T/ledger"
out="$(run)"
printf '%s\n' "$out" | grep 'All configured tweaks verified applied' >/dev/null || fail "empty ledger not clean: $out"
cat > "$T/ledger" <<'L'
1790000000|settings|network_recommendations_enabled|0|1|fixture|not_writable
1790000000|settings|cloud_dns_happy_eyeballs_priority_enabled|0|1|fixture|not_writable
1790000000|settings|assisted_gps_enabled|0|1|fixture|unsupported
1790000000|settings|gps_xtra_server|0|1|fixture|not_writable
1790000000|settings|gps_xtra_server_1|0|1|fixture|not_writable
1790000000|settings|gps_xtra_server_2|0|1|fixture|not_writable
1790000000|settings|ntp_server|0|1|fixture|unsupported
1790000000|settings|ntp_server_2|0|1|fixture|not_writable
1790000000|settings|ntp_server_3|0|1|fixture|not_writable
1790000000|settings|ntp_server_4|0|1|fixture|not_writable
1790000001|settings|other_android_key|0|1|fixture|readback_mismatch
L
out="$(run)"
printf '%s\n' "$out" | grep 'Applied except 1 Android setting(s): settings/other_android_key' >/dev/null || fail "active refusal not reported or retired key still reported: $out"
printf '%s\n' "$out" | grep 'All configured tweaks verified applied' >/dev/null && fail 'refusal also printed the all-OK verdict'
cat > "$T/ledger" <<'L'
1790000000|settings|network_recommendations_enabled|0|1|fixture|not_writable
1790000010|settings|network_recommendations_enabled|0|1|fixture|applied
1790000011|reconcile|network_recommendations_enabled|0|1|fixture|not_writable
L
out="$(run)"
printf '%s\n' "$out" | grep 'All configured tweaks verified applied' >/dev/null || fail "recovered key or reconcile row poisoned summary: $out"
printf '%s\n' "$out" | grep 'Applied except' >/dev/null && fail "recovered key still listed: $out"
# Russian uses the same real block and must not silently fall back to the English claim.
{
  echo '_bad=""; _f() { _fmt="$1"; shift; printf "$_fmt\\n" "$@"; }'
  sed -n '/^T_ALL_OK=/p; /^T_ALL_REFUSED=/p' "$A"
  cat "$ROOT/runtime/i18n/action_ru.sh"
  sed -n '/^if \[ -n "\$_bad" \]; then$/,/^fi$/p' "$A"
} | sed "s#/data/adb/asb/apply_ledger#$T/ledger#g" > "$T/run-ru.sh"
printf '1790000000|settings|other_android_key|0|1|fixture|not_writable\n' > "$T/ledger"
out="$(sh "$T/run-ru.sh")"
printf '%s\n' "$out" | grep 'Применено всё, кроме настроек Android: 1' >/dev/null || fail "Russian refusal missing: $out"
for f in "$ROOT"/runtime/i18n/action_*.sh; do
  [ "$(grep -c '^T_ALL_REFUSED=' "$f")" = 1 ] || fail "T_ALL_REFUSED missing/duplicated in ${f##*/}"
  [ "$(sed -n 's/^T_ALL_REFUSED=//p' "$f" | grep -o '%s' | wc -l)" -eq 2 ] || fail "T_ALL_REFUSED placeholders in ${f##*/}"
done
echo 'PASS action refused summary: latest per-key ledger state, recovery, localized refusal and no false all-OK'
)

t_action_device_check_runtime() (
# Runtime: Action's "CHECKED ON THE DEVICE" matrix runs the REAL block (from the tally to the
# verdict) against a fixture device: per-category counts, wait vs bad for boot-only properties,
# not-supported names, ledger refusals that no longer hide behind other NOT APPLIED lines, the
# kernel verify rows, Russian strings, and the 12 locales.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/action.sh"
fail() { echo "FAIL action device check: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/asb"
build() {   # $1 = output script, $2 = optional locale file
  {
    printf 'MODDIR=%s\nPROFILE=balanced\n' "$T/mod"
    sed -n '/^_s() {/p; /^_f() {/p; /^_join() {/,/^}/p; /^_cfg() {/,/^}/p; /^_feat() {/,/^}/p' "$A"
    sed -n '/^T_BAD_HEAD=/p; /^T_ALL_OK=/p; /^T_ALL_REFUSED=/p; /^T_B_[A-Z_]*=/p; /^T_LC_[A-Z_]*=/p' "$A"
    [ -z "${2:-}" ] || cat "$2"
    cat <<'STUB'
getprop() { sed -n "s/^$1=//p" "$FIX/props" | head -1; }
pgrep() { grep -qE -- "$2" "$FIX/procs"; }
_asb_effect_files() { :; }
_a_prof=hifi; _a_loud=stock; _a_dsp=off; _blur=0; _c_lvl=0
_a_safe_state=SAFE_MEDIA_VOLUME_ACTIVE; _a_safe_prop=""
_a_rs=max; _a_rs_sb=179; _a_vs=stock; _zy_state=rejected
STUB
    sed -n '/^_bad=""$/,/^# The link, not the launch\./p' "$A"
  } | sed -e "s#/data/adb/asb/#$T/asb/#g" -e "s#/proc/sys/net/core/rps_sock_flow_entries#$T/rps#g" > "$1"
  grep -q '_lc_rows=' "$1" || fail 'matrix block not extracted'
}
build "$T/run.sh"
export FIX="$T"
cat > "$T/mod/config/governor.conf" <<'C'
ltpo_force=1
ltpo_video=1
net_rps=all
net_lte_light=1
CAMERA_PREVIEW_TNR=on
audio_remove_volume_limit=1
audio_resampler=max
bt_a2dp_offload=off
night_charge_enable=1
gms_freeze=safe
log_level=0
zygisk_enabled=1
C
: > "$T/mod/features.conf"
printf 'persist.audio.uhqa=1\npersist.camera.tnr.preview=1\npersist.bluetooth.a2dp_offload.disabled=true\npersist.log.tag=S\nro.audio.resampler.psd.stopband=140\n' > "$T/props"
printf 'asb_governor\nasb_ltpo_touch.sh\n' > "$T/procs"
echo 4096 > "$T/rps"
touch "$T/asb/lte_screenoff.unsupported"
printf 'state=not_exposed\n' > "$T/asb/night_charge.status"
printf 'com.google.x|1\n' > "$T/asb/gms_components_frozen"
printf 'net_congestion=ok\nnet_qdisc=failed\nnet_handover_active=1\nnet_qdisc=ok\nwifi_country=unavailable\nnet_mtu_probing=pending\n' > "$T/asb/net_apply_result"
cat > "$T/asb/apply_ledger" <<'L'
1|settings|window_animation_scale|0.5|1|x|applied
2|settings|pointer_speed|3|0|x|not_writable
3|settings|ntp_server|x|y|x|not_writable
4|reconcile|pointer_speed|3|0|x|applied
L
cat > "$T/mod/runtime/asb_kernel_controls.sh" <<'K'
[ "$1" = verify ] || exit 9
printf 'mglru_mode|holds|on|7|7\nkernel_bore|not_exposed|on|unknown|none\nkernel_sched_stats|drift|off|1|0\nkernel_rt_boost|stock|stock|unknown|none\n'
K
touch -d '2001-01-01' "$T/mod/config/governor.conf"
out="$(sh "$T/run.sh")"
want() { printf '%s\n' "$out" | grep -F -- "$1" >/dev/null || fail "missing [$1] in: $out"; }
want 'CHECKED ON THE DEVICE · 11 of 18 working'
want '⚠️  Display & Haptics  1/3'
want '⚠️  Network  2/3  ·  1 waiting for a connection  ·  2 not supported'
want '✅  Camera  1/1'
want '⚠️  Audio  2/4'
want '✅  Battery  2/2  ·  1 not supported'
want '⚠️  Kernel  1/2  ·  1 not supported'
want '⚠️  Zygisk  0/1'
want '✅  Interface  1/1'
want 'Not supported on this device: wifi_country, net_lte_light, night_charge, kernel_bore'
want '✅  System  1/1'
printf '%s\n' "$out" | grep -q 'Nothing enabled to check' && fail "idle line with every category in use: $out"
printf '%s\n' "$out" | grep -q 'governor is not running' && fail "running governor reported: $out"
want 'ltpo_video: enabled in WebUI, not active on the device'
want 'net_rps: enabled in WebUI, not active on the device'
want 'ro.audio.resampler.psd.stopband: should be 179, device has 140'
want 'kernel_sched_stats: should be 0, device has 1'
want 'pointer_speed: refused by the system (not_writable)'
want 'zygisk: refused by the system (rejected)'
want 'NOT APPLIED'
printf '%s\n' "$out" | grep -q 'ntp_server' && fail "retired ledger key counted: $out"
printf '%s\n' "$out" | grep -q 'net_handover_active' && fail "handover state counted as a setting: $out"
printf '%s\n' "$out" | grep -q 'All configured tweaks verified applied' && fail "all-OK printed next to failures: $out"
# A WebUI change after this boot: the read-only property waits for the reboot, it is not a failure.
touch "$T/mod/config/governor.conf"
out="$(sh "$T/run.sh")"
want '⚠️  Audio  2/3  ·  1 after reboot'
printf '%s\n' "$out" | grep -q 'psd.stopband: should be' && fail "boot-only property reported as failed before a reboot: $out"
# Nothing enabled: no matrix, the clean verdict stays.
: > "$T/mod/config/governor.conf"; : > "$T/asb/apply_ledger"; rm -f "$T/asb/net_apply_result"
sed -i -e 's/^_a_prof=hifi/_a_prof=stock/' -e 's/^_a_rs=max/_a_rs=stock/' "$T/run.sh"
printf 'asb_governor\n' > "$T/procs"
printf 'mglru_mode|stock|stock|unknown|none\n' > "$T/k"; printf '#!/bin/sh\ncat %s\n' "$T/k" > "$T/mod/runtime/asb_kernel_controls.sh"
out="$(sh "$T/run.sh")"
want 'CHECKED ON THE DEVICE · 1 of 1 working'
want '✅  Battery  1/1'
want 'Nothing enabled to check: Interface, Display & Haptics, Network, Camera, Audio, Kernel, Zygisk, System'
want 'All configured tweaks verified applied'
# mmfeed_off on a ROM that already ships the feedback collector closed (test51, OP15): ASB has
# nothing to bind, the tweak is in effect - not "enabled in WebUI, not active".
printf 'mmfeed_off=1\n' > "$T/mod/config/governor.conf"; touch -d '2001-01-01' "$T/mod/config/governor.conf"
echo already > "$T/asb/mmfeed_state"
out="$(sh "$T/run.sh")"
want '✅  System  1/1'
printf '%s\n' "$out" | grep -q 'mmfeed_off: enabled in WebUI' && fail "an OEM-closed collector reported as not active: $out"
echo unsupported > "$T/asb/mmfeed_state"
out="$(sh "$T/run.sh")"
want 'Not supported on this device: mmfeed_off'
echo invalid > "$T/asb/mmfeed_state"
out="$(sh "$T/run.sh")"
want 'mmfeed_off: enabled in WebUI, not active on the device'
rm -f "$T/asb/mmfeed_state"
# Russian strings, from the real locale file.
touch -d '2001-01-01' "$T/mod/config/governor.conf"; printf 'log_level=0\n' > "$T/mod/config/governor.conf"
build "$T/run-ru.sh" "$ROOT/runtime/i18n/action_ru.sh"
sed -i -e 's/^_a_prof=hifi/_a_prof=stock/' -e 's/^_a_rs=max/_a_rs=stock/' "$T/run-ru.sh"
out="$(sh "$T/run-ru.sh")"
want 'ПРОВЕРЕНО НА УСТРОЙСТВЕ · работает 2 из 2'
want '✅  Система  1/1'
for f in "$ROOT"/runtime/i18n/action_*.sh; do
  for k in HEAD:2 WAIT_N:1 NOSUP_N:1 NOSUP:1 IDLE:1 OFF:1 DRIFT:3 REFUSED:2 G_IFACE:0 G_FEEL:0 G_NET:0 G_CAMERA:0 G_AUDIO:0 G_BATTERY:0 G_KERNEL:0 G_ZYGISK:0 G_UI:0; do
    [ "$(grep -c "^T_LC_${k%:*}=" "$f")" = 1 ] || fail "T_LC_${k%:*} missing/duplicated in ${f##*/}"
    [ "$(sed -n "s/^T_LC_${k%:*}=//p" "$f" | grep -o '%s' | wc -l)" -eq "${k#*:}" ] || fail "T_LC_${k%:*} placeholders in ${f##*/}"
  done
done
echo 'PASS action device check: per-category enabled-vs-working matrix, after-reboot vs failed, not-supported names, ledger refusals listed beside other failures, kernel verify rows, retired keys skipped, Russian and 12 locales'
)

t_kernel_controls_verify_readonly_runtime() (
# Runtime: asb_kernel_controls.sh verify compares each control with the value apply would write
# and never writes a node, a baseline or a debugfs mount - under bash, busybox sh and mksh.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL kernel verify: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/n" "$T/m" "$T/st"
echo 7 > "$T/n/mglru"; echo 1 > "$T/n/tm"; echo 0 > "$T/n/ss"; echo 0 > "$T/n/pred"; echo 2 > "$T/n/usb"; echo 1000 > "$T/n/ttl"
printf 'mglru_mode=on\nkernel_timer_migration=off\nkernel_sched_stats=off\nkernel_sched_autogroup=stock\nkernel_lpm_prediction=on\nkernel_usb_autosuspend=on\nkernel_mglru_min_ttl=1000\nkernel_sched_nr_migrate=4\n' > "$T/m/governor.conf"
echo balanced > "$T/m/current_profile"
ran=0
for sh in bash "busybox sh" mksh; do
  command -v "${sh%% *}" >/dev/null 2>&1 || continue
  [ "$sh" != "busybox sh" ] || busybox sh -c : 2>/dev/null || continue
  out="$(MODDIR="$T/m" ASB_CONF="$T/m/governor.conf" ASB_KERNEL_STATE_DIR="$T/st" \
    ASB_MGLRU_ENABLED_NODE="$T/n/mglru" ASB_TIMER_MIGRATION_NODE="$T/n/tm" ASB_SCHED_STATS_NODE="$T/n/ss" \
    ASB_SCHED_AUTOGROUP_NODE="$T/n/x" ASB_LPM_PREDICTION_NODE="$T/n/pred" ASB_USB_AUTOSUSPEND_NODE="$T/n/usb" \
    ASB_MGLRU_MIN_TTL_NODE="$T/n/ttl" ASB_SCHED_NR_MIGRATE_NODE="$T/n/none" ASB_SCHED_CHILD_RUNS_FIRST_NODE="$T/n/x" \
    ASB_RT_BOOST_NODE="$T/n/x" ASB_HRTIMER_MIGRATION_NODE="$T/n/x" ASB_KC_FILESYSTEMS=/dev/null \
    $sh "$ROOT/runtime/asb_kernel_controls.sh" verify 2>&1)" || fail "$sh: verify exited non-zero: $out"
  for row in 'mglru_mode|holds|on|7|7' 'kernel_mglru_min_ttl|holds|1000|1000|1000' 'kernel_timer_migration|drift|off|1|0' \
             'kernel_sched_nr_migrate|unverified|4|' 'kernel_sched_stats|holds|off|0|0' 'kernel_sched_autogroup|stock|stock|' \
             'kernel_lpm_prediction|drift|on|0|1' 'kernel_usb_autosuspend|holds|on|2|2' 'kernel_bore|stock|stock|'; do
    printf '%s\n' "$out" | grep -F -- "$row" >/dev/null || fail "$sh: missing $row in: $out"
  done
  ran=$((ran + 1))
done
[ "$ran" -ge 1 ] || fail 'no shell ran'
[ -z "$(ls -A "$T/st")" ] || fail "verify wrote state: $(ls -A "$T/st")"
[ "$(cat "$T/n/tm")" = 1 ] && [ "$(cat "$T/n/pred")" = 0 ] || fail 'verify changed a node'
grep -q 'apply|restore|status|verify' "$ROOT/runtime/asb_kernel_controls.sh" || fail 'usage does not list verify'
echo "PASS kernel verify: read-only holds/drift/stock/unverified rows in $ran shell(s), nothing written"
)

t_action_stock_header_runtime() (
# Runtime (fix169): on Stock the action screen does not report governor settings as in force.
#
# Owner's Stock action log: "Battery tilt: 60%", "Throttling temperature: 64 C" and "night
# quiet: sensor polling slowed" - all three belong to the governor, which Stock stops. The
# REAL header and sleep lines run against a fixture config, in English and in Russian.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/action.sh"
fail() { echo "FAIL action stock header: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/config"
printf 'version=V65-test\n' > "$T/mod/module.prop"
printf 'smart_battery_bias=600\nsustained_temp_enter=64\nnight_quiet_enable=1\n' > "$T/mod/config/governor.conf"
for l in en ru; do
  for prof in stock balanced; do
    {
      echo "MODDIR='$T/mod'; PROFILE='$prof'; _smart_enabled=0; _rec_disabled=0; _rec_count=0"
      sed -n '/^T_[A-Z0-9_]*="[^"]*"$/p' "$A"
      [ "$l" = en ] || cat "$ROOT/runtime/i18n/action_$l.sh"
      sed -n '/^_s() {/p; /^_f() {/p' "$A"
      sed -n '/^_mver="/,/^_cfgrc="/p' "$A" | sed '$d'
      sed -n '/^\[ "\$PROFILE" = "stock" \] || case "\$(_cfg night_quiet_enable)" in$/,/^esac$/p' "$A"
    } > "$T/run.sh"
    out="$(sh "$T/run.sh" 2>&1)" || fail "$l/$prof: $out"
    case "$l/$prof" in
      en/stock)
        printf '%s\n' "$out" | grep 'Profile: stock — the ASB governor is stopped' >/dev/null || fail "no Stock line: $out"
        printf '%s\n' "$out" | grep 'Battery tilt\|Battery lean\|Throttling temperature\|sensor polling slowed' >/dev/null && fail "governor settings shown on Stock: $out" ;;
      en/balanced)
        printf '%s\n' "$out" | grep 'Profile: balanced (manual — Smart off)' >/dev/null || fail "manual line lost: $out"
        printf '%s\n' "$out" | grep 'Battery tilt: 60%' >/dev/null || fail "tilt lost off Stock: $out"
        printf '%s\n' "$out" | grep 'Throttling temperature: 64' >/dev/null || fail "throttling temperature lost off Stock: $out"
        printf '%s\n' "$out" | grep 'sensor polling slowed' >/dev/null || fail "night quiet lost off Stock: $out" ;;
      ru/stock)
        printf '%s\n' "$out" | grep 'регулятор ASB остановлен' >/dev/null || fail "no Russian Stock line: $out"
        printf '%s\n' "$out" | grep 'Уклон\|Температура троттлинга\|датчики опрашиваются' >/dev/null && fail "Russian Stock shows governor settings: $out" ;;
    esac
  done
done
for f in "$ROOT"/runtime/i18n/action_*.sh; do
  grep -q '^T_PROFILE_STOCK="[^"]*%s[^"]*"$' "$f" || fail "T_PROFILE_STOCK missing or without the profile in ${f##*/}"
done
echo "PASS action stock header: Stock names the stopped governor and drops its tilt, throttling temperature and night quiet, in every language"
)

t_action_also_lines_runtime() (
# Runtime (fix243): the action screen names the settings added since it was last reworked.
#
# Owner: "the action window misses many new tweaks, the DSP ones too". The governor line
# now carries the unlock-lift share (Battery lifts 4/5 of it), a performance ceiling, the
# ROM throttling point and the prime-lift timing; the DSP line the clarity, sub-bass cut and
# output headroom. The REAL blocks run against fixture configs, in English and Russian.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/action.sh"
fail() { echo "FAIL action also lines: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/config"
run() {
  {
    echo "MODDIR='$T/mod'; PROFILE='$2'; _a_dsp='$3'"
    sed -n '/^T_[A-Z0-9_]*="[^"]*"$/p' "$A"
    [ "$1" = en ] || cat "$ROOT/runtime/i18n/action_$1.sh"
    sed -n '/^_s() {/p; /^_f() {/p' "$A"
    sed -n '/^_cfg() {$/,/^}$/p; /^_join() {$/,/^}$/p' "$A"
    echo '_st() { [ "$1" = walt_window_owner ] && echo "${ST_WALT:-}"; return 0; }'
    sed -n '/^  _uls="\$(_cfg unlock_lift_s)"$/p' "$A"
    sed -n '/^  _gx=""$/,/^  \[ -n "\$_gx" \] && _f "       \$T_ALSO" "\$_gx"$/p' "$A"
    sed -n '/^if \[ "\$_a_dsp" != "off" \]; then$/{N;/\n  _ax=""$/!d;:l;N;/\n  _f "       \$T_A_DSPF" "\$_ax"\nfi$/!bl;p}' "$A"
  } > "$T/run.sh"
  sh "$T/run.sh" 2>&1
}
grep -q '^  _gx=""$' "$A" || fail "governor also block not found"
printf 'unlock_lift_pct=80\nunlock_lift_s=3\nperf_ceiling_pct=90\nsustained_temp_mode=stock\nheavy_prime_escape=1\nprime_escape_burst_s=10\nprime_escape_rest_s=60\ndsp_clarity=12\ndsp_rumble=50\ndsp_headroom=30\n' > "$T/mod/config/governor.conf"
out="$(run en battery on)"
printf '%s\n' "$out" | grep -F 'also: lift 64% of each cluster  ·  performance ceiling 90%  ·  throttling point: ROM  ·  prime lift 10 s, pause 60 s' >/dev/null || fail "Battery governor line: $out"
printf '%s\n' "$out" | grep -F 'DSP filters: clarity +4.0 dB above 6.5 kHz  ·  sub-bass cut below 50 Hz  ·  output headroom -0.30 dB' >/dev/null || fail "DSP filter line: $out"
out="$(run en smart on)"
printf '%s\n' "$out" | grep -F 'also: lift 80% of each cluster' >/dev/null || fail "Smart keeps the full lift share: $out"
out="$(run en performance off)"
printf '%s\n' "$out" | grep 'lift .* of each cluster' >/dev/null && fail "Performance shows a lift share: $out"
printf '%s\n' "$out" | grep 'DSP filters' >/dev/null && fail "DSP filters shown with the DSP off: $out"
printf 'unlock_lift_pct=55\nunlock_lift_s=3\n' > "$T/mod/config/governor.conf"
out="$(run en battery on)"
printf '%s\n' "$out" | grep -F 'also: lift 50% of each cluster' >/dev/null || fail "the Battery share keeps its 50% floor: $out"
printf '%s\n' "$out" | grep -F 'DSP filters: output headroom -0.15 dB' >/dev/null || fail "default headroom: $out"
printf 'unlock_lift_s=0\n' > "$T/mod/config/governor.conf"
out="$(run en battery off)"
[ -z "$out" ] || fail "nothing to add must print nothing: $out"
out="$(ST_WALT=rom run en smart off)"
printf '%s\n' "$out" | grep -F 'scheduler window: ROM, per refresh rate' >/dev/null || fail "the ROM-owned scheduler window is not named: $out"
printf 'unlock_lift_pct=80\nunlock_lift_s=3\ndsp_rumble=70\n' > "$T/mod/config/governor.conf"
out="$(run ru battery on)"
printf '%s\n' "$out" | grep '64%' >/dev/null || fail "Russian Battery share: $out"
printf '%s\n' "$out" | grep '70' >/dev/null || fail "Russian sub-bass cut: $out"
printf '%s\n' "$out" | grep 'lift\|DSP filters\|also:' >/dev/null && fail "English left in the Russian screen: $out"
echo "PASS action also lines: governor lift share (Battery 4/5, floor 50), ceiling, ROM throttling and prime-lift timing; DSP clarity, sub-bass cut and headroom; English and Russian"
)

t_eta_slot_meter_runtime() (
# Runtime (fix169): a slot estimate gives way to the screen-on drain measured in the profile.
#
# Owner's action log right after a governor start: "Time to 0% (estimate for this hour 5.0%/h)
# ~18 h 48 min with the screen on". This hour's learned drain averages whole sessions, the
# screen-off part included; Smart had measured 9-11 %/h with the screen on that same morning.
# The REAL forecast block of action.sh and the REAL WebUI helper run against fixtures.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/action.sh"
H="$ROOT/webroot/index.html"
fail() { echo "FAIL eta slot meter: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
run_eta() {
  {
    echo "PROFILE='$1'; _cap_uah=7300000"
    sed -n '/^T_[A-Z0-9_]*="[^"]*"$/p; /^U_PCTH=/p' "$A"
    sed -n '/^_s() {/p; /^_f() {/p' "$A"
    sed -n '/^_frx=\$(grep -m1 "\^forecast_rate_x10="/,/^_off_ma=\$(( _on_ma \/ 10 ))$/p' "$A" \
      | sed "s#/dev/.asb/state#$T/state#g; s#/dev/.asb_drain_meter#$T/dm#g; s#/data/adb/asb/drain_meter#$T/dm2#g"
    echo 'printf "%s|%s|%s\n" "$_eta_kind" "$_ewma_x10" "$_eta_note"'
  } > "$T/run.sh"
  sh "$T/run.sh"
}
printf 'forecast_rate_x10=50\nforecast_basis=slot\n' > "$T/state"
printf 'smart 3000 2800 0 0 0\nbalanced 0 0 0 0 0\ncurrent smart\n' > "$T/dm"
out="$(run_eta smart)"
[ "$out" = "meter|336|(average of this profile with the screen on: 33.6%/h over 50 min)" ] || fail "slot not replaced by the measured profile drain: $out"
out="$(run_eta balanced)"
[ "$out" = "slot|50|(estimate for this hour 5.0%/h)" ] || fail "a profile with no measurement must keep the slot estimate: $out"
printf 'smart 300 900 0 0 0\n' > "$T/dm"
out="$(run_eta smart)"
[ "${out%%|*}" = slot ] || fail "under 10 minutes measured is not a measurement: $out"
# fix279: one screen-on figure on every screen - the profile average leads wherever the
# meter has one (the WebUI tile and the profile card show the same), the live window and the
# estimates stand in only where it has none.
printf 'forecast_rate_x10=112\nforecast_basis=now\n' > "$T/state"
printf 'smart 3000 2800 0 0 0\n' > "$T/dm"
out="$(run_eta smart)"
[ "$out" = "meter|336|(average of this profile with the screen on: 33.6%/h over 50 min)" ] || fail "the profile average must lead over the live window: $out"
out="$(run_eta balanced)"
[ "$out" = "measured|112|(actual drain 11.2%/h)" ] || fail "without a profile average the live measurement must lead: $out"
printf 'forecast_rate_x10=94\nforecast_basis=recent\n' > "$T/state"
out="$(run_eta smart)"
[ "${out%%|*}" = meter ] || fail "the profile average must lead over recent sessions: $out"
out="$(run_eta balanced)"
[ "${out%%|*}" = average ] || fail "recent sessions without a profile average: $out"
for f in "$ROOT"/runtime/i18n/action_*.sh; do
  [ "$(sed -n 's/^T_ETA_METER=//p' "$f" | grep -o '%s' | wc -l)" -eq 2 ] || fail "T_ETA_METER missing or without both values in ${f##*/}"
done
command -v node >/dev/null 2>&1 || { echo "PASS eta slot meter (action only, no node)"; exit 0; }
{
  echo "function T(k, d) { return d; } let _selectedProfile = 'smart'; const _lvMeter = { p: {} };"
  for fn in lvSlotToMeter lvMeterTip; do sed -n "/^function $fn(/,/^}/p" "$H"; done
  cat <<'X'
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
let r = lvSlotToMeter(50, 'slot');
chk(r.basis === 'slot' && r.rate === 50, 'no meter: slot stays');
_lvMeter.p.smart = { on: 96, onMin: 47, off: 0, offN: 0 };
r = lvSlotToMeter(50, 'slot');
chk(r.basis === 'meter' && r.rate === 96 && r.min === 47, 'slot replaced by the meter: ' + JSON.stringify(r));
chk(lvSlotToMeter(112, 'now').basis === 'now' && lvSlotToMeter(94, 'recent').basis === 'recent', 'measured and recent stay');
_selectedProfile = 'battery';
chk(lvSlotToMeter(50, 'slot').basis === 'slot', 'another profile does not borrow Smart\'s figure');
chk(lvMeterTip(47).indexOf('over 47 min') > 0, 'tip names the window');
if (bad) process.exit(1);
console.log('ok');
X
} > "$T/t.js"
out="$(node "$T/t.js" 2>&1)" || fail "$out"
[ "$out" = ok ] || fail "$out"
grep -Fq "const _fPick = lvSlotToMeter(parseInt(kv.forecast_rate_x10 || '0', 10), String(kv.forecast_basis || ''));" "$H" || fail "the time to empty does not use it"
grep -Fq "const _fpk = lvSlotToMeter(parseInt(kv.forecast_rate_x10 || '0', 10), String(kv.forecast_basis || ''));" "$H" || fail "the drain tile does not use it"
python3 - "$ROOT/webroot/i18n" <<'P' || fail "eta_meter_tip"
import json, sys, pathlib
for p in sorted(pathlib.Path(sys.argv[1]).glob('*.json')):
    v = json.loads(p.read_text(encoding='utf-8')).get('eta_meter_tip', '')
    assert v.count('%s') == 1, p.name
P
echo "PASS eta slot meter: after a governor start the screen-on forecast uses the drain measured in this profile, not the slot's session average, on the action screen and in the WebUI"
)

t_logkit_screenoff_sleep_runtime() (
# Runtime (fix179): the report's "NIGHT / SCREEN-OFF CPU SLEEP" line needs ten minutes of
# screen-off time. A CPH2747 report ended seconds after an unplug and printed "0.0h realtime,
# CPU awake 0m -> awake 100.0%". The REAL function runs against a stub batterystats line.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
FULL="$ROOT/tools/logkit/asb_log_full_day.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL logkit screen-off sleep: $*" >&2; exit 1; }
sed -n '/^lk_emit_screenoff_sleep() {/,/^}/p' "$FULL" > "$T/f.sh"
grep -q 'awake' "$T/f.sh" || fail "function not found"
run() { ( BS="$1"; lk_dumpsys() { printf '%s\n' "$BS"; }; . "$T/f.sh"; lk_emit_screenoff_sleep ); }
out="$(run '  Time on battery screen off: 7h 36m 0s 0ms realtime, 4h 31m 0s 0ms uptime')"
printf '%s\n' "$out" | grep 'screen-off: 7.6h realtime, CPU awake 271m -> awake 59.4% (deep sleep 40.6%)' >/dev/null || fail "a real window: $out"
out="$(run '  Time on battery screen off: 2s 300ms realtime, 2s 500ms uptime')"
printf '%s\n' "$out" | grep 'awake 100' >/dev/null && fail "two seconds read as a phone that never slept: $out"
printf '%s\n' "$out" | grep 'only 2s of screen-off time' >/dev/null || fail "short window not named: $out"
out="$(run '  Time on battery screen off: 0ms realtime, 0ms uptime')"
printf '%s\n' "$out" | grep 'only' >/dev/null && fail "an empty window read as a short one: $out"
printf '%s\n' "$out" | grep 'night(longest)' >/dev/null || fail "no pointer to the overnight figure: $out"
echo "PASS logkit screen-off sleep: Android's screen-off window is read only from ten minutes up"
)

t_logkit_multicast_by_app_runtime() (
# Runtime (fix179): the capture names who held Wi-Fi multicast, from batterystats' per-uid
# blocks. A CPH2769 total read 3 h 49 min with no holder anywhere in the capture. The REAL
# lk_wakelock_batterystats_dump runs against a stub dump.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
COMMON="$ROOT/tools/logkit/_asb_logkit_common.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL logkit multicast by app: $*" >&2; exit 1; }
printf '10345 com.instagram.android\n10436 ru.vk.store\n' > "$T/uid_map.txt"
cat > "$T/dump" <<'D'
Statistics since last charge:
  Total WiFi Multicast wakelock time: 52m 58s 544ms
  1000:
    Wake lock *alarm* realtime
    WiFi Multicast Wakelock count = 12 time = 41m2s3ms
  u0a345:
    Wake lock AudioMix: 1m 2s realtime
    WiFi Multicast Wakelock count = 3 time = 11m56s541ms
  u0a999:
    Foreground services: 1s
D
out="$( ( set +u; LK_SCRIPT_DIR="$ROOT/tools/logkit"; . "$COMMON" >/dev/null 2>&1
          LK_OUT_DIR="$T"; LK_WAKELOCK_NAME=asb_logkit_test
          lk_have() { return 0; }; lk_dumpsys() { cat "$T/dump"; }; lk_wakelock_emit_report() { :; }
          lk_wakelock_batterystats_dump; cat "$T/wake_sources.txt" ) )"
sec="$(printf '%s\n' "$out" | sed -n '/^# --- Wi-Fi multicast by app/,/^$/p')"
[ -n "$sec" ] || fail "no multicast-by-app section: $out"
printf '%s\n' "$sec" | grep -x '1000 (system): WiFi Multicast Wakelock count = 12 time = 41m2s3ms' >/dev/null || fail "system uid: $sec"
printf '%s\n' "$sec" | grep -x 'u0a345 (com.instagram.android): WiFi Multicast Wakelock count = 3 time = 11m56s541ms' >/dev/null || fail "app uid: $sec"
printf '%s\n' "$sec" | grep 'Total\|u0a999' >/dev/null && fail "the total or an unrelated uid was listed: $sec"
echo "PASS logkit multicast by app: the capture names the Wi-Fi multicast holders per uid"
)

t_logkit_energy_model_runtime() (
# Runtime (fix179): the capture records the kernel's energy model - the power cost of every CPU
# step - so the screen-off race-to-idle floor can be judged against the silicon instead of
# argued. The REAL lk_energy_model_write runs against a fake debugfs tree.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
COMMON="$ROOT/tools/logkit/_asb_logkit_common.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL logkit energy model: $*" >&2; exit 1; }
for d in cpu0/ps:960000 cpu0/ps:1401600 cpu6/ps:537600; do
  mkdir -p "$T/em/$d"; f="${d##*:}"
  echo "$f" > "$T/em/$d/frequency"; echo $(( f / 4000 )) > "$T/em/$d/power"; echo $(( f / 1000 )) > "$T/em/$d/cost"
done
run() { ( set +u; LK_SCRIPT_DIR="$ROOT/tools/logkit"; . "$COMMON" >/dev/null 2>&1
          LK_OUT_DIR="$T"; ASB_LK_EM_ROOT="$1"; lk_energy_model_write; cat "$T/energy_model.txt" ); }
out="$(run "$T/em")"
[ "$(printf '%s\n' "$out" | sed -n 2p)" = 'cpu0|960000|240|960' ] || fail "first row (steps in kHz order): $out"
printf '%s\n' "$out" | grep -x 'cpu0|1401600|350|1401' >/dev/null || fail "second step: $out"
printf '%s\n' "$out" | grep -x 'cpu6|537600|134|537' >/dev/null || fail "second domain: $out"
out="$(run "$T/none")"
printf '%s\n' "$out" | grep -x 'unavailable' >/dev/null || fail "missing debugfs not said: $out"
grep -q '^  lk_energy_model_write$' "$COMMON" || fail "the capture start does not write the energy model"
echo "PASS logkit energy model: the per-step CPU power table is in the capture where the kernel exposes it"
)

t_logkit_audiomix_summary_runtime() (
# Runtime (fix181): the report's AudioMix holders are data rows only, and a shared system uid
# is named once. CPH2691 capture 8952 printed the header as a holder ("uid|package=
# worksource_uid|package") and uid 1000 as a list of every package sharing it.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
FULL="$ROOT/tools/logkit/asb_log_full_day.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL logkit audiomix summary: $*" >&2; exit 1; }
sed -n '/^lk_emit_audiomix_summary() {/,/^}/p' "$FULL" > "$T/f.sh"
grep -q 'AUDIOMIX LIVE ATTRIBUTION' "$T/f.sh" || fail "function not found"
grep -q '^  lk_emit_audiomix_summary$' "$FULL" || fail "the report does not print it"
cat > "$T/audio_wakelock_attribution.tsv" <<'D'
# AudioMix attribution — voluntary debug capture only
# epoch|iso_time|worksource_uid|package|power_manager_hold
1792445836|t|10596|com.google.android.youtube|PARTIAL_WAKE_LOCK 'AudioMix'
1792445883|t|10596|com.google.android.youtube|PARTIAL_WAKE_LOCK 'AudioMix'
1792445900|t|1000|android,com.android.DeviceAsWebcam,com.android.dynsystem|PARTIAL_WAKE_LOCK 'AudioMix'
1792445950|t|10088|com.a,com.b|PARTIAL_WAKE_LOCK 'AudioMix'
D
out="$( LK_OUT_DIR="$T"; . "$T/f.sh"; lk_emit_audiomix_summary )"
printf '%s\n' "$out" | grep 'worksource_uid' >/dev/null && fail "the header was counted: $out"
printf '%s\n' "$out" | grep -x 'samples=2  uid|package=10596|com.google.android.youtube' >/dev/null || fail "app row: $out"
printf '%s\n' "$out" | grep -x 'samples=1  uid|package=1000|system' >/dev/null || fail "system uid: $out"
printf '%s\n' "$out" | grep -x 'samples=1  uid|package=10088|com.a (shared uid)' >/dev/null || fail "shared app uid: $out"
printf '%s\n' "$out" | grep 'DeviceAsWebcam' >/dev/null && fail "the shared-uid package list was printed: $out"
head -2 "$T/audio_wakelock_attribution.tsv" > "$T/h"; mv "$T/h" "$T/audio_wakelock_attribution.tsv"
out="$( LK_OUT_DIR="$T"; . "$T/f.sh"; lk_emit_audiomix_summary )"
printf '%s\n' "$out" | grep 'no AudioMix partial wakelock observed' >/dev/null || fail "headers alone read as samples: $out"
echo "PASS logkit audiomix summary: data rows only, a shared system uid named once"
)

t_shell_caps_publish_runtime() (
# Runtime (fix182): the manual-profile caps service.sh writes are recorded for the governor,
# asbdiag and the logkit, and the screen-off rung is not left behind with the governor up.
# OP15 Battery capture 25307: the governor had no idea what the shell wrote and called the
# profile's own 1785600/1747200 a vendor clamp all day. The REAL functions are cut out of
# service.sh and run against a fake cpufreq tree.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/service.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL shell caps publish: $*" >&2; exit 1; }
{
  sed -n '/^asb_freq_pick_pct() {/,/^}/p' "$S"
  sed -n '/^asb_cap_want_for_policy() {/,/^}/p' "$S"
  sed -n '/^apply_cpufreq_caps() {/,/^}/p' "$S" | sed "s#/sys/devices/system/cpu/cpufreq#$T/cpufreq#g"
  sed -n '/^asb_shell_caps_publish() {/,/^}/p' "$S"
  sed -n '/^asb_cap_dev() {/,/^}/p' "$S"
  sed -n '/^asb_manual_cap_pct() {/,/^}/p' "$S"
  sed -n '/^asb_shell_caps_precompute() {/,/^}/p' "$S" | sed "s#/sys/devices/system/cpu/cpufreq#$T/cpufreq#g"
  sed -n '/^apply_screen_aware_caps() {/,/^}/p' "$S"
} > "$T/f.sh"
grep -q 'asb_shell_caps_precompute "$_dev"' "$T/f.sh" || fail "apply_screen_aware_caps does not precompute the manual rungs"
grep -q 'asb_shell_caps_publish "$_shcaps"' "$T/f.sh" || fail "apply_cpufreq_caps does not publish"
grep -q '_rung_note=' "$T/f.sh" || fail "no screen-off rung guard"
mk() {  # policy id, related_cpus, hw max, available
  d="$T/cpufreq/policy$1"; mkdir -p "$d"
  echo "$2" > "$d/related_cpus"; echo "$3" > "$d/cpuinfo_max_freq"; echo 300000 > "$d/cpuinfo_min_freq"
  echo "$4" > "$d/scaling_available_frequencies"; echo "$3" > "$d/scaling_max_freq"; echo 300000 > "$d/scaling_min_freq"
}
mk 0 "0 1 2 3 4 5" 3628800 "300000 1440000 1785600 1900800 3628800"
mk 6 "6 7" 4608000 "300000 1152000 1632000 1747200 1862400 4608000"
cat > "$T/stubs.sh" <<X
little_end=5
CPU_MIN_LITTLE=300000; CPU_MIN_BIG=300000
ASB_SHELL_CAPS_FILE="$T/shell_cpu_caps"
writef_retry() { printf '%s\n' "\$2" > "\$1"; [ -n "\${ROUND_UP:-}" ] && case "\$1" in *policy6/scaling_max_freq) echo 1862400 > "\$1" ;; esac; [ -n "\${CLAMP:-}" ] && case "\$1" in *policy0/scaling_max_freq) echo 1440000 > "\$1" ;; esac; if [ -n "\${HOLD:-}" ]; then case "\$1" in *policy0/scaling_max_freq) echo 1555200 > "\$1" ;; *policy6/scaling_max_freq) echo 1632000 > "\$1" ;; *) return 0 ;; esac; return 1; fi; return 0; }
asb_pick_nearest_freq() { echo "\$2"; }
asb_log() { echo "\$*" >> "$T/log"; }
asb_load_profile() { :; }
asb_feature_enabled() { return 0; }
getprop() { [ "\$1" = ro.board.platform ] && echo canoe; return 0; }
asb_screen_on() { [ "\${SCREEN:-1}" = 1 ]; }
asb_governor_running() { [ "\${GOV:-0}" = 1 ]; }
X
run() { ( . "$T/stubs.sh"; . "$T/f.sh"; ASB_PROFILE=battery; PROFILE=battery; apply_screen_aware_caps ) ; }
SCREEN=1 GOV=1 run
grep -qx 'profile=battery' "$T/shell_cpu_caps" || fail "profile not recorded: $(cat "$T/shell_cpu_caps")"
grep -qx 'screen_on=1' "$T/shell_cpu_caps" || fail "screen rung not recorded"
grep -qx 'policy0=1785600' "$T/shell_cpu_caps" || fail "main cap: $(cat "$T/shell_cpu_caps")"
grep -qx 'policy6=1747200' "$T/shell_cpu_caps" || fail "prime cap: $(cat "$T/shell_cpu_caps")"
ls "$T"/shell_cpu_caps.tmp.* >/dev/null 2>&1 && fail "temp file left behind"
# screen off with the governor running: the screen-on rung stays (nothing would restore it)
SCREEN=0 GOV=1 run
[ "$(cat "$T/cpufreq/policy6/scaling_max_freq")" = 1747200 ] || fail "screen-off rung written with the governor up: $(cat "$T/cpufreq/policy6/scaling_max_freq")"
tail -1 "$T/log" | grep 'governor is running and nothing would restore the screen-on rung' >/dev/null || fail "rung note not logged: $(tail -1 "$T/log")"
# screen off without the governor: reconcile follows the screen, so the rung applies
SCREEN=0 GOV=0 run
[ "$(cat "$T/cpufreq/policy6/scaling_max_freq")" = 1152000 ] || fail "screen-off rung (25 %) not applied without the governor: $(cat "$T/cpufreq/policy6/scaling_max_freq")"
grep -qx 'screen_on=0' "$T/shell_cpu_caps" || fail "screen-off rung not recorded"
# a kernel that rounds the request up: the read-back is ours
SCREEN=1 GOV=1 ROUND_UP=1 run
grep -qx 'policy6=1862400' "$T/shell_cpu_caps" || fail "rounded-up read-back not recorded: $(cat "$T/shell_cpu_caps")"
# a clamp already in place when the shell writes: the request is recorded, not the clamp
SCREEN=1 GOV=1 CLAMP=1 run
grep -qx 'policy0=1785600' "$T/shell_cpu_caps" || fail "a vendor clamp was recorded as the shell's cap: $(cat "$T/shell_cpu_caps")"
# fix189: an uncapped Balanced under the vendor's boot clamp - every write reads back lower and
# writef_retry gives up - still records the request. An empty record hid the precomputed rung
# from the governor, and Balanced kept 1555200/1862400 for a whole capture.
( . "$T/stubs.sh"; . "$T/f.sh"; ASB_PROFILE=balanced; PROFILE=balanced; SCREEN=1; GOV=1; HOLD=1; apply_screen_aware_caps )
grep -qx 'profile=balanced' "$T/shell_cpu_caps" && grep -qx 'policy0=3628800' "$T/shell_cpu_caps" && grep -qx 'policy6=4608000' "$T/shell_cpu_caps" \
  || fail "a request held lower by a clamp was not recorded: $(cat "$T/shell_cpu_caps")"
# fix183: every manual profile's screen-on rung is precomputed - also when Smart runs, and
# without writing a ceiling.
grep -qx 'policy6=1747200' "$T/shell_cpu_caps.battery" || fail "battery rung: $(cat "$T/shell_cpu_caps.battery" 2>&1)"
grep -qx 'policy0=3628800' "$T/shell_cpu_caps.balanced" || fail "OP15 balanced is uncapped on screen-on: $(cat "$T/shell_cpu_caps.balanced" 2>&1)"
rm -f "$T"/shell_cpu_caps*
echo 2400000 > "$T/cpufreq/policy0/scaling_max_freq"
( . "$T/stubs.sh"; . "$T/f.sh"; ASB_PROFILE=smart; PROFILE=smart; SCREEN=1; apply_screen_aware_caps )
[ -f "$T/shell_cpu_caps.battery" ] && [ -f "$T/shell_cpu_caps.balanced" ] || fail "Smart boot did not precompute the manual rungs"
[ -f "$T/shell_cpu_caps" ] && fail "Smart wrote a manual record"
[ "$(cat "$T/cpufreq/policy0/scaling_max_freq")" = 2400000 ] || fail "the precompute wrote a ceiling under Smart"
# the per-device tables (multi-device): OP13 battery 58/48, OP12 4 clusters with a MID rung
( . "$T/stubs.sh"; . "$T/f.sh"; asb_manual_cap_pct battery 1 op13; echo "$_P_CPUCAP_L/$_P_CPUCAP_B" ) | grep -x '58/48' >/dev/null || fail "OP13 battery table"
( . "$T/stubs.sh"; . "$T/f.sh"; asb_manual_cap_pct balanced 1 op15; echo "[$_P_CPUCAP_L/$_P_CPUCAP_B]" ) | grep -x '\[/\]' >/dev/null || fail "OP15 balanced screen-on must stay uncapped"
( . "$T/stubs.sh"; . "$T/f.sh"; asb_manual_cap_pct smart 1 op15 ) && fail "smart is not a shell-capped profile"
rm -rf "$T/cpufreq"
mk 0 "0 1" 2265600 "300000 1132800 1363200 2265600"
mk 2 "2 3 4" 3148800 "300000 1574400 2457600 2496000 3148800"
mk 5 "5 6" 2956800 "300000 1478400 2265600 2323200 2956800"
mk 7 "7" 3302400 "300000 1497600 1555200 3302400"
cat >> "$T/stubs.sh" <<'X'
little_end=1
getprop() { [ "$1" = ro.board.platform ] && echo pineapple; return 0; }
X
( . "$T/stubs.sh"; . "$T/f.sh"; ASB_PROFILE=smart; PROFILE=smart; SCREEN=1; apply_screen_aware_caps )
# OP12 battery 60/45, MID halfway: 60 + 40/2 = 80 %
grep -qx 'policy0=1363200' "$T/shell_cpu_caps.battery" || fail "OP12 little: $(cat "$T/shell_cpu_caps.battery")"
grep -qx 'policy2=2496000' "$T/shell_cpu_caps.battery" && grep -qx 'policy5=2323200' "$T/shell_cpu_caps.battery" || fail "OP12 mids (80 %): $(cat "$T/shell_cpu_caps.battery")"
grep -qx 'policy7=1497600' "$T/shell_cpu_caps.battery" || fail "OP12 prime (45 %): $(cat "$T/shell_cpu_caps.battery")"
echo "PASS shell caps publish: per-policy record, screen-off rung only where something lifts it again"
)

t_logkit_shell_cap_reference_runtime() (
# Runtime (fix182): in a manual profile the logkit measures throttling and cap_verify against
# what the shell wrote. OP15 Battery capture 25307 logged all 224 samples as throttled (the
# shell's 1747200 prime under the governor's unsent 1862400 rail) and cap_verify compared
# against a legacy 921600 nothing writes.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
FULL="$ROOT/tools/logkit/asb_log_full_day.sh"; COM="$ROOT/tools/logkit/_asb_logkit_common.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL logkit shell cap reference: $*" >&2; exit 1; }
{
  sed -n '/^lk_state_kv() {/,/^}/p' "$COM"
  sed -n '/^lk_cap_cause() {/,/^}/p' "$COM"
  sed -n '/^lk_throttle_row() {/,/^}/p' "$FULL" | sed "s#/sys/devices/system/cpu/cpufreq/policy0#$T/policy0#g"
  sed -n '/^lk_emit_cap_ownership_verdict() {/,/^}/p' "$FULL"
  sed -n '/^lk_verify_caps() {/,/^}/p' "$COM" | sed "s#/sys/devices/system/cpu/cpufreq#$T/cpufreq#g"
} > "$T/f.sh"
grep -q 'lk_throttle_row' "$T/f.sh" && grep -q 'lk_verify_caps' "$T/f.sh" || fail "functions not found"
mkdir -p "$T/policy0" "$T/policy6" "$T/cpufreq" "$T/mod/profiles"
ln -s "$T/policy0" "$T/cpufreq/policy0"; ln -s "$T/policy6" "$T/cpufreq/policy6"
echo "0 1 2 3 4 5" > "$T/policy0/related_cpus"; echo "6 7" > "$T/policy6/related_cpus"
echo 3628800 > "$T/policy0/cpuinfo_max_freq"; echo 4608000 > "$T/policy6/cpuinfo_max_freq"
echo battery > "$T/mod/current_profile"
printf 'CPU_CAP_BIG=921600\nCPU_CAP_LITTLE=921600\n' > "$T/mod/profiles/battery.sh"
cat > "$T/state" <<'D'
desired_cpu_max0=1555200
desired_cpu_maxp=1862400
desired_cpu_max_prime=1862400
requested_cpu_max0=0
requested_cpu_max_prime=0
cap_writer=shell
shell_cpu_max0=1785600
shell_cpu_max_prime=1747200
D
printf 'profile=battery\nscreen_on=1\nts=1\npolicy0=1785600\npolicy6=1747200\n' > "$T/shell_cpu_caps"
run() {
  ( LK_OUT_DIR="$T"; LK_PRIME_POL="$T/policy6"; LK_P0_HWMAX=3628800; LK_P6_HWMAX=4608000; LK_PH_THROTTLE=0
    MODDIR="$T/mod"; ASB_LK_STATE_FILE="$T/state"; ASB_SHELL_CAPS_FILE="$T/shell_cpu_caps"
    . "$T/f.sh"
    lk_status_json() { printf '{"temp":40,"surface_hotspot":38,"headroom_invalid_reason":"%s","cap_owner":"%s","perf_cap_p0":2361600,"perf_cap_p6":1632000,"cap_source_p0":"shell_applied","cap_source_p6":"%s"}' "${HIR:-ok}" "${OWN:-shell}" "${SRC:-shell_applied}"; }
    "$@" )
}
echo 1785600 > "$T/policy0/scaling_max_freq"; echo 1747200 > "$T/policy6/scaling_max_freq"
run lk_throttle_row active
[ -s "$T/throttle_trace.txt" ] && fail "the profile's own cap was logged as a throttle: $(cat "$T/throttle_trace.txt")"
echo 1632000 > "$T/policy6/scaling_max_freq"
OWN=vendor SRC=vendor_clamp run lk_throttle_row active
grep -q 'prime_by=vendor|writer=shell' "$T/throttle_trace.txt" || fail "a clamp under the shell cap: $(cat "$T/throttle_trace.txt")"
grep -q 'main_by=-' "$T/throttle_trace.txt" || fail "main at the shell cap is not under it: $(cat "$T/throttle_trace.txt")"
out="$(run lk_emit_cap_ownership_verdict)"
printf '%s\n' "$out" | grep 'sample(s) were taken in a manual profile' >/dev/null || fail "manual-profile note missing: $out"
# shell rows count as ASB's own, not foreign
printf '%s\n' "$(cut -d'|' -f1-6 "$T/throttle_trace.txt")|cap_owner=shell|main_by=vendor|prime_by=-|writer=shell" > "$T/x"
cat "$T/x" "$T/x" "$T/x" > "$T/throttle_trace.txt"
out="$(run lk_emit_cap_ownership_verdict)"
printf '%s\n' "$out" | grep 'foreign cap ownership dominated' >/dev/null && fail "the shell was counted as a foreign owner: $out"
# fix186: in Smart, ASB's own msm_performance registration under its scaling_max_freq is
# ASB's (headroom reason own_cap, node value == live), not the vendor's.
cat > "$T/state" <<'D'
desired_cpu_max0=1996800
desired_cpu_max_prime=1862400
requested_cpu_max0=1996800
requested_cpu_max_prime=1862400
cap_writer=asb
D
: > "$T/throttle_trace.txt"
echo 1996800 > "$T/policy0/scaling_max_freq"; echo 1632000 > "$T/policy6/scaling_max_freq"
HIR=own_cap OWN=asb SRC=asb_dynamic run lk_throttle_row active
grep -q 'prime_by=asb_msm|writer=asb' "$T/throttle_trace.txt" || fail "ASB's msm registration blamed on the vendor: $(cat "$T/throttle_trace.txt")"
: > "$T/throttle_trace.txt"
HIR=ok OWN=asb SRC=asb_dynamic run lk_throttle_row active
grep -q 'prime_by=vendor|writer=asb' "$T/throttle_trace.txt" || fail "a real foreign ceiling lost its owner: $(cat "$T/throttle_trace.txt")"
# cap_verify: the shell's values are the expectation, the legacy 921600 is not
cat > "$T/state" <<'D'
desired_cpu_max0=1555200
desired_cpu_maxp=1862400
desired_cpu_max_prime=1862400
requested_cpu_max0=0
requested_cpu_max_prime=0
cap_writer=shell
shell_cpu_max0=1785600
shell_cpu_max_prime=1747200
D
echo 1785600 > "$T/policy0/scaling_max_freq"
echo 1747200 > "$T/policy6/scaling_max_freq"
run lk_verify_caps
grep -q 'cap_writer: shell' "$T/cap_verify.txt" || fail "cap_verify does not say who writes: $(cat "$T/cap_verify.txt")"
grep -q 'policy0 (MAIN).*profile_expected=1785600.*ok (shell-applied)' "$T/cap_verify.txt" || fail "main: $(cat "$T/cap_verify.txt")"
grep -q 'policy6 (BIG(prime)).*profile_expected=1747200.*ok (shell-applied)' "$T/cap_verify.txt" || fail "prime: $(cat "$T/cap_verify.txt")"
grep -q 'DESYNC' "$T/cap_verify.txt" && fail "DESYNC against values nobody wrote: $(cat "$T/cap_verify.txt")"
echo "PASS logkit shell cap reference: manual-profile throttle and cap_verify use the shell's own ceilings"
)

t_lsposed_verbose_runtime() (
# Runtime (fix187, sweep added in fix197): LSPosed's verbose log, switched only on request.
#
# A user's LSPosed had 31 MB of verbose logs. The REAL C helper (asb --lspd, src/asb_lspd.h)
# runs against a real SQLite database laid out like LSPosed's modules_config.db (host
# libsqlite3 in place of Android's libsqlite.so), and the REAL runtime/asb_lsposed.sh drives
# it: off writes LSPosed's own Boolean false, keeps the newest verbose log and deletes the
# rest, empties the modules log (it has no switch - the sweep empties it again every ten
# minutes from service.sh's loop while the card says off), remembers what LSPosed had; keep
# puts that back (no row = LSPosed's default); a database of another layout is never
# touched; status says whether a write is still waiting for the reboot LSPosed needs.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL lsposed verbose: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP lsposed verbose: no C compiler"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP lsposed verbose: no python3"; exit 0; }
python3 -c 'import sqlite3' 2>/dev/null || { echo "SKIP lsposed verbose: no sqlite3 module"; exit 0; }
LIB="$(python3 -c 'import ctypes.util; print(ctypes.util.find_library("sqlite3") or "")')"
[ -n "$LIB" ] || { echo "SKIP lsposed verbose: no libsqlite3 on this host"; exit 0; }
G="$ROOT/src/asb_governor.c"
grep -Fq 'if (argc >= 3 && strcmp(argv[1], "--lspd") == 0) return asb_lspd_cli(argc - 2, argv + 2);' "$G" || fail "the governor binary does not answer --lspd"
grep -q '^lsposed_verbose=keep$' "$ROOT/config/governor.conf" || fail "not shipped as keep"
grep -q "if (key === 'lsposed_verbose') {" "$ROOT/webroot/index.html" || fail "the card does not run the script"
grep -qE 'asb_lsposed\.sh"?\s+apply\b' "$ROOT/service.sh" && fail "the switch must never run at boot"
# fix197: the setting is still never written at boot - what runs is the sweep loop, which
# only empties the logs, and only while the card says off.
grep -q 'asb_lsposed.sh" sweep' "$ROOT/service.sh" || fail "no modules-log sweep loop in service.sh"
cat > "$T/m.c" <<C
#define ASB_LSPD_SQLITE_LIB "$LIB"
#include "$ROOT/src/asb_lspd.h"
int main(int argc, char **argv) { if (argc >= 3 && strcmp(argv[1], "--lspd") == 0) return asb_lspd_cli(argc - 2, argv + 2); return 9; }
C
mkdir -p "$T/bin"; "$CC" -std=gnu11 -Wall -Werror -o "$T/bin/asb" "$T/m.c" -ldl || fail "helper does not compile"
mk_db() {
  python3 - "$1" "$2" <<'P'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
if sys.argv[2] == 'lspd':
    db.executescript("""
CREATE TABLE modules (mid integer PRIMARY KEY AUTOINCREMENT, module_pkg_name text NOT NULL UNIQUE, apk_path text NOT NULL, enabled BOOLEAN DEFAULT 0);
CREATE TABLE configs (module_pkg_name text NOT NULL, user_id integer NOT NULL, `group` text NOT NULL, `key` text NOT NULL, data blob NOT NULL,
  PRIMARY KEY (module_pkg_name, user_id, `group`, `key`));
INSERT INTO modules (module_pkg_name, apk_path, enabled) VALUES ('lspd', '/x', 1);
INSERT INTO configs VALUES ('lspd', 0, 'config', 'misc_path', X'ACED0005740004666F6F');
""")
else:
    db.executescript("CREATE TABLE settings (k text, v text); INSERT INTO settings VALUES ('enable_verbose_log', '1');")
db.commit()
P
}
row() { python3 -c "
import sqlite3,sys; db=sqlite3.connect('$1')
r=db.execute(\"SELECT hex(data) FROM configs WHERE module_pkg_name='lspd' AND user_id=0 AND \`group\`='config' AND \`key\`='enable_verbose_log'\").fetchone()
print(r[0] if r else 'none')"; }
D="$T/lspd/config/modules_config.db"; mkdir -p "$T/lspd/config" "$T/lspd/log" "$T/state" "$T/mod/config"
mk_db "$D" lspd
[ "$("$T/bin/asb" --lspd verbose-get "$D")" = "verbose=default_on
format=v1" ] || fail "no row is LSPosed's default (on, schema named)"
out="$("$T/bin/asb" --lspd verbose-set off "$D")"; printf '%s\n' "$out" | grep -x 'verbose=off' >/dev/null || fail "set off: $out"
printf '%s\n' "$out" | grep -x 'before=default_on' >/dev/null || fail "before: $out"
[ "$(row "$D")" = "ACED0005737200116A6176612E6C616E672E426F6F6C65616ECD207280D59CFAEE0200015A000576616C7565787000" ] || fail "not Java's Boolean false: $(row "$D")"
"$T/bin/asb" --lspd verbose-set on "$D" >/dev/null; [ "$("$T/bin/asb" --lspd verbose-get "$D")" = "verbose=on
format=v1" ] || fail "set on (schema named)"
"$T/bin/asb" --lspd verbose-unset "$D" >/dev/null; [ "$(row "$D")" = none ] || fail "unset left a row"
python3 -c "import sqlite3; db=sqlite3.connect('$D'); assert db.execute(\"SELECT count(*) FROM configs WHERE \`key\`='misc_path'\").fetchone()[0]==1" || fail "another row was touched"
mk_db "$T/other.db" other
out="$("$T/bin/asb" --lspd verbose-set off "$T/other.db" || true)"
printf '%s\n' "$out" | grep 'reason=unexpected_schema' >/dev/null || fail "another layout was not refused: $out"
python3 -c "import sqlite3; db=sqlite3.connect('$T/other.db'); assert db.execute('SELECT v FROM settings').fetchone()[0]=='1'" || fail "a foreign database was written"
out="$("$T/bin/asb" --lspd verbose-get "$T/none.db" || true)"; printf '%s\n' "$out" | grep 'reason=no_database' >/dev/null || fail "missing db: $out"
# The script, as the card runs it.
for i in 1 2 3; do head -c 2048 /dev/zero > "$T/lspd/log/verbose_2026-10-1${i}T10_00_00.log"; touch -d "2026-10-1${i} 10:00" "$T/lspd/log/verbose_2026-10-1${i}T10_00_00.log"; done
head -c 1024 /dev/zero > "$T/lspd/log/modules_2026-10-13T10_00_00.log"
mkdir -p "$T/lspd/log.old"; head -c 1024 /dev/zero > "$T/lspd/log.old/verbose_2026-10-10T10_00_00.log"
head -c 1024 /dev/zero > "$T/lspd/log.old/modules_2026-10-10T10_00_00.log"
run() { ( MODDIR="$T/mod" ASB_CONF="$T/mod/config/governor.conf" ASB_LSPD_DIR="$T/lspd" ASB_LSPD_PREV="$T/asb/prev" ASB_GOV_BIN="$T/bin/asb" sh "$ROOT/runtime/asb_lsposed.sh" "$@" ); }
echo 'lsposed_verbose=off' > "$T/mod/config/governor.conf"
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=off_after_reboot freed_kib=7$' >/dev/null || fail "apply off: $out"
[ -f "$T/lspd/log/verbose_2026-10-13T10_00_00.log" ] || fail "the newest verbose log (held open) was deleted"
# Emptied, not deleted (fix189): LSPosed deletes the eldest of this boot's files itself, and a
# file already gone stalls that for the rest of the boot.
[ -f "$T/lspd/log/verbose_2026-10-11T10_00_00.log" ] && [ ! -s "$T/lspd/log/verbose_2026-10-11T10_00_00.log" ] \
  && [ -f "$T/lspd/log/verbose_2026-10-12T10_00_00.log" ] && [ ! -s "$T/lspd/log/verbose_2026-10-12T10_00_00.log" ] || fail "old verbose logs not emptied in place"
[ -s "$T/lspd/log/verbose_2026-10-13T10_00_00.log" ] || fail "the newest verbose log was emptied"
[ ! -f "$T/lspd/log.old/verbose_2026-10-10T10_00_00.log" ] || fail "the previous boot's verbose log kept"
# fix197: the modules log has no switch in LSPosed, so off keeps it clean as well - every
# file emptied in place, the newest included (the daemon appends; a truncated file simply
# grows again), and the previous boot's deleted like the verbose ones.
[ -f "$T/lspd/log/modules_2026-10-13T10_00_00.log" ] && [ ! -s "$T/lspd/log/modules_2026-10-13T10_00_00.log" ] || fail "the modules log not emptied in place"
[ ! -f "$T/lspd/log.old/modules_2026-10-10T10_00_00.log" ] || fail "the previous boot's modules log kept"
[ "$(cat "$T/asb/prev")" = default_on ] || fail "LSPosed's earlier value not remembered"
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=already_off' >/dev/null || fail "second apply: $out"
[ "$(cat "$T/asb/prev")" = default_on ] || fail "the remembered value was overwritten by ASB's own"
mv "$T/bin/asb" "$T/bin/asb.real"
cat > "$T/bin/asb" <<X
#!/bin/sh
printf '%s\n' "\$*" >> "$T/lspd.calls"
exec "$T/bin/asb.real" "\$@"
X
chmod 755 "$T/bin/asb"
out="$(run status)"; printf '%s\n' "$out" | grep -x 'verbose=off' >/dev/null && printf '%s\n' "$out" | grep -x 'present=1' >/dev/null || fail "status: $out"
[ "$(grep -c 'verbose-get' "$T/lspd.calls")" = 1 ] || fail "status repeated the same database read: $(cat "$T/lspd.calls")"
rm -f "$T/bin/asb"; mv "$T/bin/asb.real" "$T/bin/asb"
# fix213 (audit K8): the status passes the parsed schema version through to the WebUI.
printf '%s\n' "$out" | grep -x 'format=v1' >/dev/null || fail "status does not name the schema: $out"
printf '%s\n' "$out" | grep -x 'modules_kib=0' >/dev/null && printf '%s\n' "$out" | grep -x 'oldlog_kib=0' >/dev/null || fail "the modules log is not reported apart: $out"
# Written during this boot: the daemon still runs with the old value, the card must say so.
printf '%s\n' "$out" | grep -x 'pending_reboot=1' >/dev/null || fail "a write from this boot is not reported as waiting for a reboot: $out"
echo 1000 > "$T/asb/prev_at"
run status | grep -x 'pending_reboot=0' >/dev/null || fail "a write from before this boot still reads as pending"
# Uninstall puts LSPosed's value back whatever the card says.
grep -q 'asb_lsposed.sh" restore' "$ROOT/uninstall.sh" || fail "uninstall leaves LSPosed's setting changed"
out="$(run restore)"; printf '%s\n' "$out" | grep '^result=restored prev=default_on' >/dev/null || fail "restore: $out"
[ "$(row "$D")" = none ] && [ ! -f "$T/asb/prev" ] || fail "restore did not put LSPosed's default back"
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=off_after_reboot' >/dev/null || fail "off again: $out"
echo 'lsposed_verbose=keep' > "$T/mod/config/governor.conf"
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=restored prev=default_on' >/dev/null || fail "keep: $out"
[ "$(row "$D")" = none ] && [ ! -f "$T/asb/prev" ] || fail "LSPosed's default not put back"
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=untouched' >/dev/null || fail "keep twice: $out"
# fix188: LSPosed's log already off (the OP15 user had switched it off in the manager): ASB
# writes nothing and records nothing, so nothing later claims ASB switched it off.
"$T/bin/asb" --lspd verbose-set off "$D" >/dev/null
echo 'lsposed_verbose=off' > "$T/mod/config/governor.conf"
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=already_off' >/dev/null || fail "already off: $out"
[ ! -f "$T/asb/prev" ] || fail "a value ASB never replaced was recorded as its earlier one"
run status | grep '^asb_changed=' >/dev/null && fail "status claims ASB changed LSPosed"
echo off > "$T/asb/prev"   # what fix187 left on such a phone
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=already_off' >/dev/null && [ ! -f "$T/asb/prev" ] || fail "fix187's 'off' record not cleared: $out"
echo off > "$T/asb/prev"; echo 'lsposed_verbose=keep' > "$T/mod/config/governor.conf"
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=untouched' >/dev/null || fail "keep after an already-off claims a restore: $out"
[ "$("$T/bin/asb" --lspd verbose-get "$D")" = "verbose=off
format=v1" ] || fail "keep changed a value ASB never wrote"
grep -q "LSPosed's log was already off when the card was set" "$ROOT/tools/asb_diag.sh" || fail "asbdiag still says ASB switched an already-off log"
# fix197: sweep - the command service.sh's loop runs every ten minutes. It empties the logs
# while the card says off and touches nothing else: no setting write, no record, and nothing
# at all on keep.
head -c 3072 /dev/zero > "$T/lspd/log/modules_2026-10-14T10_00_00.log"
echo 'lsposed_verbose=keep' > "$T/mod/config/governor.conf"
out="$(run sweep)"; printf '%s\n' "$out" | grep -x 'result=skip' >/dev/null || fail "sweep on keep: $out"
[ "$(wc -c < "$T/lspd/log/modules_2026-10-14T10_00_00.log")" = 3072 ] || fail "sweep touched the logs on keep"
echo 'lsposed_verbose=off' > "$T/mod/config/governor.conf"
out="$(run sweep)"; printf '%s\n' "$out" | grep -x 'result=swept freed_kib=3' >/dev/null || fail "sweep on off: $out"
[ ! -s "$T/lspd/log/modules_2026-10-14T10_00_00.log" ] || fail "sweep left the modules log full"
[ -s "$T/lspd/log/verbose_2026-10-13T10_00_00.log" ] || fail "sweep emptied the live verbose log the daemon holds open"
[ "$(row "$D")" = "ACED0005737200116A6176612E6C616E672E426F6F6C65616ECD207280D59CFAEE0200015A000576616C7565787000" ] || fail "sweep wrote LSPosed's setting"
[ ! -f "$T/asb/prev" ] || fail "sweep recorded a previous value it never replaced"
rm -rf "$T/lspd"; echo 'lsposed_verbose=off' > "$T/mod/config/governor.conf"
out="$(run apply)"; printf '%s\n' "$out" | grep '^result=absent' >/dev/null || fail "no LSPosed: $out"
out="$(run sweep)"; printf '%s\n' "$out" | grep -x 'result=absent' >/dev/null || fail "sweep without LSPosed: $out"
echo "PASS lsposed verbose: LSPosed's own switch written as Java's Boolean, remembered and put back; old logs and the modules log freed; sweep only while the card says off; foreign layouts untouched"
)

t_smart7_budget_data_runtime() (
# Runtime (V66, Smart V7 ideas 6 and 12 and the Battery profile's soft default): background
# budgets and background mobile data. A rarely opened app that keeps starting in the background
# goes to Android's "rare" standby bucket; one that moves mobile data in the background while
# unopened loses background data on metered networks. Both by tap, by an opted-in daily pass,
# and - for budgets only, with stricter limits - on the Battery profile. Protected classes are
# never touched; every change is journaled, undone and given back on uninstall. The REAL script
# runs over stubbed am/cmd/pm/dumpsys.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL smart7 budget/data: $*" >&2; exit 1; }
S="$ROOT/runtime/asb_smart7.sh"
sh -n "$S" || fail "syntax"
sed 1d "$S" | grep -E '^[[:space:]]*#' >/dev/null && fail "comments in module shell code"
mkdir -p "$T/bin" "$T/run" "$T/mod"
now=$(date +%s)
ts() { date -d "@$1" '+%Y-%m-%d %H:%M:%S'; }
printf 'com.game.idle 10\ncom.shop.rare 10\ncom.news.used 10\norg.telegram.messenger 10\ncom.feed.data 20\n' > "$T/buckets"
: > "$T/deny"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
printf 'package:com.game.idle uid:10301\npackage:com.shop.rare uid:10302\npackage:com.news.used uid:10303\npackage:org.telegram.messenger uid:10304\npackage:com.feed.data uid:10305\n'
X
cat > "$T/bin/am" <<'X'
#!/bin/sh
if [ "$1" = get-standby-bucket ]; then awk -v p="$2" '$1 == p { print $2 }' "$S7_T/buckets"; exit 0; fi
if [ "$1" = set-standby-bucket ]; then
  case "$3" in rare) v=40 ;; *) v=$3 ;; esac
  awk -v p="$2" -v v="$v" '$1 == p { $2 = v } { print }' "$S7_T/buckets" > "$S7_T/b.t" && mv "$S7_T/b.t" "$S7_T/buckets"; echo "set $2 $3" >> "$S7_T/am.log"
fi
X
cat > "$T/bin/cmd" <<'X'
#!/bin/sh
[ "$1" = netpolicy ] || exit 0
case "$2" in
  list) printf 'Restrict background blacklisted UIDs: %s\n' "$(tr '\n' ' ' < "$S7_T/deny")" ;;
  add) echo "$4" >> "$S7_T/deny" ;;
  remove) grep -vx "$4" "$S7_T/deny" > "$S7_T/d.t"; mv "$S7_T/d.t" "$S7_T/deny" ;;
esac
X
cat > "$T/bin/dumpsys" <<X
#!/bin/sh
if [ "\$1" = usagestats ]; then
  echo "    package=com.game.idle totalTimeUsed=\"00:01\" lastTimeUsed=\"$(ts $((now - 20 * 86400)))\""
  echo "    package=com.shop.rare totalTimeUsed=\"00:01\" lastTimeUsed=\"$(ts $((now - 9 * 86400)))\""
  echo "    package=com.news.used totalTimeUsed=\"00:30\" lastTimeUsed=\"$(ts $((now - 3600)))\""
  echo "    package=org.telegram.messenger totalTimeUsed=\"00:30\" lastTimeUsed=\"$(ts $((now - 30 * 86400)))\""
  echo "    package=com.feed.data totalTimeUsed=\"00:30\" lastTimeUsed=\"$(ts $((now - 5 * 86400)))\""
  exit 0
fi
if [ "\$1" = netstats ]; then
  echo "UID stats:"
  echo "  ident=[{type=0, ratType=13, metered=true}] uid=10305 set=DEFAULT tag=0x0"
  echo "    NetworkStatsHistory: bucketDuration=7200"
  echo "      st=$((now - 86400)) rb=40000000 rp=1 tb=8000000 tp=1 op=0"
  echo "  ident=[{type=0, ratType=13, metered=true}] uid=10305 set=FOREGROUND tag=0x0"
  echo "      st=$((now - 86400)) rb=900000000 rp=1 tb=1 tp=1 op=0"
  echo "  ident=[{type=0, ratType=13, metered=true}] uid=10304 set=DEFAULT tag=0x0"
  echo "      st=$((now - 86400)) rb=90000000 rp=1 tb=1 tp=1 op=0"
  echo "  ident=[{type=1, metered=false}] uid=10303 set=DEFAULT tag=0x0"
  echo "      st=$((now - 86400)) rb=90000000 rp=1 tb=1 tp=1 op=0"
  echo "Dev stats:"
fi
X
chmod +x "$T/bin/"*
printf 'L\tcom.game.idle\t20\t5\t0\t0\nL\tcom.shop.rare\t7\t1\t0\t0\nL\tcom.news.used\t30\t10\t5\t0\nL\torg.telegram.messenger\t40\t0\t0\t0\n' > "$T/run/state.arm64-v8a.tsv"
echo '86400.00 1.00' > "$T/up"; echo smart > "$T/mod/current_profile"
run() { PATH="$T/bin:$PATH" S7_T="$T" MODDIR="$T/mod" ASB_S7_DIR="$T/s7" ASB_ZYGISK_RUN_DIR="$T/run" ASB_S7_UPTIME="$T/up" \
  ASB_S7_KEEP="$T/keep" ASB_S7_NOTIF="$T/nf" ASB_S7_SYNC=1 sh "$S" "$@"; }
run tick; [ -d "$T/s7" ] && fail "a tick created state without the opt-in or the Battery profile"
out="$(run refresh)"; [ "$out" = result=started ] || fail "refresh: $out"
st="$(run status)"
printf '%s\n' "$st" | grep -x 'usage=ok' >/dev/null && printf '%s\n' "$st" | grep -x 'netstats=ok' >/dev/null && printf '%s\n' "$st" | grep -x 'ledger=1' >/dev/null || fail "status head: $st"
printf '%s\n' "$st" | grep -x 'cand|budget|com.game.idle|10301|20|25|0' >/dev/null || fail "budget candidate: $(printf '%s\n' "$st" | grep '^cand')"
printf '%s\n' "$st" | grep -qx 'cand|budget|com.shop.rare|10302|9|8|0' || fail "second budget candidate: $(printf '%s\n' "$st" | grep '^cand')"
printf '%s\n' "$st" | grep '^cand|[a-z]*|com.news.used|' >/dev/null && fail "a used app became a candidate"
printf '%s\n' "$st" | grep '^cand|[a-z]*|org.telegram.messenger|' >/dev/null && fail "a messenger became a candidate"
printf '%s\n' "$st" | grep -x 'cand|data|com.feed.data|10305|5|15|1' >/dev/null || fail "data candidate (background mobile only): $(printf '%s\n' "$st" | grep '^cand|data')"
out="$(run apply budget com.game.idle)"; [ "$out" = result=ok ] && grep -qx 'com.game.idle 40' "$T/buckets" || fail "apply budget: $out $(cat "$T/buckets")"
out="$(run apply data com.feed.data)"; [ "$out" = result=ok ] && grep -qx 10305 "$T/deny" || fail "apply data: $out"
run status | grep -q '^cand|budget|com.game.idle|' && fail "an applied app is still offered"
id="$(run status | awk -F'|' '$1 == "j" && $6 == "com.game.idle" { print $2 }')"
out="$(run undo "$id")"; [ "$out" = "$(printf 'restore=restored\nresult=ok')" ] && grep -qx 'com.game.idle 10' "$T/buckets" || fail "undo budget: $out $(cat "$T/buckets")"
out="$(run undo-all)"; printf '%s\n' "$out" | grep -x 'undone=1' >/dev/null && [ ! -s "$T/deny" ] || fail "undo-all: $out $(cat "$T/deny")"
out="$(run apply budget com.game.idle)"; [ "$out" = result=ok ] || fail "re-apply budget: $out"
sed -i 's/^com.game.idle 40$/com.game.idle 20/' "$T/buckets"
id="$(run status | awk -F'|' '$1 == "j" && $6 == "com.game.idle" && $9 == "active" { print $2 }')"
out="$(run undo "$id")"; [ "$out" = "$(printf 'restore=external\nresult=ok')" ] && grep -qx 'com.game.idle 20' "$T/buckets" || fail "undo over an external bucket change: $out $(cat "$T/buckets")"
grep -q "|budget|com.game.idle|10301|10|external\$" "$T/s7/journal" || fail "external handback not journaled: $(cat "$T/s7/journal")"
sed -i 's/^com.game.idle 20$/com.game.idle 10/' "$T/buckets"
# V66 dev14: undo-all counts what ASB put back apart from what another component had already
# changed (audit P2), and asbdiag summarises the journal the same way.
out="$(run apply budget com.game.idle)"; [ "$out" = result=ok ] || fail "re-apply for undo-all: $out"
out="$(run apply data com.feed.data)"; [ "$out" = result=ok ] || fail "re-apply data for undo-all: $out"
sed -i 's/^com.game.idle 40$/com.game.idle 20/' "$T/buckets"
out="$(run undo-all)"; printf '%s\n' "$out" | grep -x 'undone=1' >/dev/null && printf '%s\n' "$out" | grep -x 'external=1' >/dev/null || fail "undo-all does not separate an external change: $out"
sed -i 's/^com.game.idle 20$/com.game.idle 10/' "$T/buckets"
grep -q '_s7c="$(awk' "$ROOT/tools/asb_diag.sh" && grep -q 'left as another component had already changed them' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not summarise the Smart background/data journal"
for bad in 'com.x;id' '' 'x'; do out="$(run apply budget "$bad")"; [ "$out" = result=bad_request ] || fail "unsafe name accepted: $bad"; done
out="$(run apply nope com.game.idle)"; [ "$out" = result=bad_request ] || fail "unknown engine accepted"
run auto data on >/dev/null; rm -f "$T/s7/auto_at"; run tick
grep -qx 10305 "$T/deny" || fail "the opted-in data pass did not restrict the background data waker"
grep -q 'com.game.idle 40' "$T/buckets" && fail "budgets ran automatically without opt-in or Battery"
run undo-all >/dev/null
echo battery > "$T/mod/current_profile"; rm -f "$T/s7/auto_at"; run auto data off >/dev/null; run tick
grep -qx 'com.game.idle 40' "$T/buckets" || fail "the Battery profile's soft budget did not apply to a 20-day-idle busy app: $(cat "$T/buckets")"
grep -qx 'com.shop.rare 10' "$T/buckets" || fail "the soft budget used the full limits: $(cat "$T/buckets")"
[ -s "$T/deny" ] && fail "background data was restricted without its own opt-in"
n1="$(grep -c active "$T/s7/journal")"; run tick; [ "$(grep -c active "$T/s7/journal")" = "$n1" ] || fail "a second pass ran within a day"
run status | grep '^j|[0-9]*|[0-9]*|auto|budget|com.game.idle|10301|10|active$' >/dev/null || fail "automatic change not journaled: $(cat "$T/s7/journal")"
H="$ROOT/webroot/index.html"
if command -v node >/dev/null 2>&1; then
  run status > "$T/st.txt"
  printf 'version=1\nenabled=1\nlearn=1\nlearned_end=06:02\nunplug_samples=9\n' > "$T/nc.txt"
  { echo "const T = (k, d) => d;"; sed -n '/^function smart7Parse(/,/^}/p' "$H"; cat <<'JS'
const fs = require('fs');
const g = smart7Parse(fs.readFileSync(process.argv[2], 'utf8') + '\ncand|budget|x;y|1|1|1|1\nj|1|2|root|budget|com.a.b|1|10|active\nj|77|2|user|budget|com.ext.one|1|10|external\n', fs.readFileSync(process.argv[3], 'utf8'));
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
chk(g.ok && g.profile === 'battery' && g.usage === 'ok' && g.netstats === 'ok' && g.ledger, 'header: ' + JSON.stringify(g));
chk(g.journal.some(j => j.engine === 'budget' && j.pkg === 'com.game.idle' && j.kind === 'auto' && j.active), 'journal: ' + JSON.stringify(g.journal));
chk(!g.cands.some(c => c.pkg === 'x;y') && !g.journal.some(j => j.kind === 'root'), 'unsafe rows were taken');
chk(g.journal.some(j => j.id === '77' && j.external && !j.active), 'external handback not parsed: ' + JSON.stringify(g.journal));
chk(g.learn && g.learnedEnd === '06:02' && g.samples === 9 && g.ncEnabled, 'charge learn: ' + JSON.stringify(g));
process.exit(bad ? 1 : 0);
JS
  } > "$T/p.js"
  node "$T/p.js" "$T/st.txt" "$T/nc.txt" || fail "WebUI parse"
fi
grep -Fq "['s7', 'sh ' + shQuote(MD + '/runtime/asb_smart7.sh') + ' status']" "$H" && grep -Fq "args.map(function (v) { return ' ' + shQuote(String(v)); })" "$H" || fail "the WebUI does not read it or does not quote what it sends"
run restore-all; [ -d "$T/s7" ] && fail "uninstall left state"
grep -qx 'com.game.idle 10' "$T/buckets" || fail "uninstall did not give the bucket back"
grep -q 'asb_smart7.sh" restore-all' "$ROOT/uninstall.sh" && grep -q 'asb_smart7.sh" tick' "$ROOT/service.sh" || fail "not wired into service/uninstall"
grep -q 'runtime/asb_smart7.sh' "$ROOT/.github/workflows/build-test.yml" && grep -q 'runtime/asb_smart7.sh' "$ROOT/.github/workflows/build-release.yml" || fail "not in the workflow file lists"
echo "PASS smart7 budget/data: rarely used busy apps to the rare bucket, background mobile-data wakers restricted, by tap, opt-in daily pass and Battery soft limits; protected apps untouched; journal, undo, uninstall restore"
)

t_lsposed_lite_runtime() (
# Runtime (V66): a lighter LSPosed. The owner asked that ASB understand LSPosed modules - which
# are on, what they hook, which ones cost battery or smoothness - show it, and lighten the
# load, by tap with confirmation and as an opted-in automatic pass, with a journal and undo.
# The REAL C helper edits a database laid out like LSPosed's own; the REAL script decides
# from Android's usage history, the Zygisk start ledger and crash records whose stack passes
# through a module, and runs the two-phase A/B test over fake drain-meter and CPU counters.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL lsposed lite: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP lsposed lite: no C compiler"; exit 0; }
python3 -c 'import sqlite3' 2>/dev/null || { echo "SKIP lsposed lite: no sqlite3 module"; exit 0; }
LIB="$(python3 -c 'import ctypes.util; print(ctypes.util.find_library("sqlite3") or "")')"
[ -n "$LIB" ] || { echo "SKIP lsposed lite: no libsqlite3 on this host"; exit 0; }
S="$ROOT/runtime/asb_lsposed_lite.sh"
sh -n "$S" || fail "syntax"
sed 1d "$S" | grep -E '^[[:space:]]*#' >/dev/null && fail "comments in module shell code"
cat > "$T/m.c" <<CSRC
#define ASB_LSPD_SQLITE_LIB "$LIB"
#include "$ROOT/src/asb_lspd.h"
int main(int argc, char **argv) { if (argc >= 3 && strcmp(argv[1], "--lspd") == 0) return asb_lspd_cli(argc - 2, argv + 2); return 9; }
CSRC
mkdir -p "$T/gov" "$T/bin" "$T/run" "$T/lspd/config" "$T/asb" "$T/mod"
"$CC" -std=gnu11 -Wall -Wextra -Werror -o "$T/gov/asb" "$T/m.c" -ldl || fail "helper does not compile"
D="$T/lspd/config/modules_config.db"
python3 - "$D" <<'P'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.executescript("""
CREATE TABLE modules (mid integer PRIMARY KEY AUTOINCREMENT, module_pkg_name text NOT NULL UNIQUE, apk_path text NOT NULL, enabled BOOLEAN DEFAULT 0);
CREATE TABLE scope (mid integer, app_pkg_name text NOT NULL, user_id integer NOT NULL, PRIMARY KEY (mid, app_pkg_name, user_id));
INSERT INTO modules (module_pkg_name, apk_path, enabled) VALUES ('lspd', '/x', 1), ('com.mod.alpha', '/a', 1), ('com.mod.beta', '/b', 1), ('com.mod.off', '/c', 0);
INSERT INTO scope VALUES (2, 'system', 0), (2, 'com.android.systemui', 0), (2, 'com.mod.alpha', 0), (2, 'com.app.one', 0), (2, 'com.app.idle', 0),
  (2, 'com.app.two', 0), (2, 'com.app.gone', 0), (3, 'com.app.one', 0), (3, 'com.app.crash', 0), (4, 'com.app.idle', 0);
""")
db.commit()
P
rows() { python3 -c "
import sqlite3; db=sqlite3.connect('$D')
print(' '.join(m+':'+a for m,a in db.execute('SELECT m.module_pkg_name, s.app_pkg_name FROM scope s JOIN modules m ON m.mid=s.mid ORDER BY 1,2')))
print(' '.join(m+'='+str(e) for m,e in db.execute('SELECT module_pkg_name, enabled FROM modules ORDER BY 1')))"; }
orig="$(rows)"
now=$(date +%s)
ts() { date -d "@$1" '+%Y-%m-%d %H:%M:%S'; }
cat > "$T/bin/pm" <<X
#!/bin/sh
printf 'package:com.app.one uid:10101\npackage:com.app.idle uid:10102\npackage:com.app.two uid:10103\npackage:com.app.crash uid:10104\npackage:com.android.systemui uid:10050\npackage:com.mod.alpha uid:10200\n'
X
cat > "$T/bin/dumpsys" <<X
#!/bin/sh
if [ "\$1" = usagestats ]; then
  echo "In-memory yearly stats"
  echo "    package=com.app.one totalTimeUsed=\"00:10\" lastTimeUsed=\"$(ts $((now - 3600)))\" totalTimeVisible=\"00:11\""
  echo "    package=com.app.idle totalTimeUsed=\"00:00\" lastTimeUsed=\"$(ts $((now - 40 * 86400)))\""
  echo "    package=com.app.two totalTimeUsed=\"00:01\" lastTimeUsed=\"$(ts $((now - 30 * 86400)))\""
  echo "    package=com.app.crash totalTimeUsed=\"00:03\" lastTimeUsed=\"$(ts $((now - 7200)))\""
  exit 0
fi
if [ "\$1" = dropbox ] && [ "\$3" = data_app_crash ]; then
  i=0; while [ \$i -lt 6 ]; do
    printf 'Process: com.app.crash\nFlags: 0x1\njava.lang.NullPointerException\n    at com.mod.beta.Hook.after(Hook.java:10)\n    at android.app.Activity.onCreate(Activity.java:1)\n\n'
    i=\$((i + 1))
  done
  printf 'Process: com.app.one\njava.lang.IllegalStateException\n    at com.app.one.Main.run(Main.java:3)\n\n'
fi
exit 0
X
chmod +x "$T/bin/"*
printf 'L\tcom.app.idle\t30\t10\t0\t2\nL\tcom.app.one\t2\t9\t5\t0\nL\tcom.app.two\t8\t2\t0\t0\nL\tcom.app.crash\t1\t3\t3\t0\n' > "$T/run/state.arm64-v8a.tsv"
echo '86400.00 1000.00' > "$T/up"; echo boot-1 > "$T/bootid"; echo smart > "$T/mod/current_profile"
echo com.app.two > "$T/asb/keep"
echo 'smart 0 0 0 0 0' > "$T/dm"
printf '1000: 0 0\n10101: 0 0\n10102: 0 0\n10103: 0 0\n' > "$T/cpu"
run() { PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_LL_DIR="$T/ll" ASB_LSPD_DIR="$T/lspd" ASB_GOV_BIN="$T/gov/asb" ASB_ZYGISK_RUN_DIR="$T/run" \
  ASB_LL_BOOTID="$T/bootid" ASB_LL_UPTIME="$T/up" ASB_LL_DM="$T/dm" ASB_LL_UIDCPU="$T/cpu" ASB_LL_KEEP="$T/asb/keep" ASB_LL_NOTIF="$T/asb/nf" \
  ASB_LL_HEAVY_OUT="$T/run/heavy" ASB_LL_SYNC=1 ASB_LL_AB_H=0 ASB_LL_AB_OFF_S=20000 ASB_LL_AB_ON_S=3000 sh "$S" "$@"; }
st="$(run status)"
printf '%s\n' "$st" | grep -x 'database=ok' >/dev/null && printf '%s\n' "$st" | grep -x 'evidence_age=-1' >/dev/null || fail "status before evidence: $st"
[ -d "$T/ll" ] && fail "a status read created state"
out="$(run refresh)"; [ "$out" = result=started ] || fail "refresh: $out"
grep -q '^us=ok$' "$T/ll/evidence" && grep -q '^c|com.mod.beta|com.app.crash|6$' "$T/ll/evidence" && grep -q '^i|com.app.one|10101$' "$T/ll/evidence" \
  || fail "evidence: $(cat "$T/ll/evidence")"
grep -q 'com.app.one|' "$T/ll/evidence" | grep '^c|' >/dev/null && fail "a crash without a module frame was attributed"
st="$(run status)"
printf '%s\n' "$st" | grep '^mod|com.mod.alpha|1|7|framework|watch|framework,systemui,unused|' >/dev/null || fail "alpha row: $(printf '%s\n' "$st" | grep '^mod|com.mod.alpha')"
printf '%s\n' "$st" | grep '^mod|com.mod.beta|1|2|apps|heavy|crash|' >/dev/null || fail "beta row: $(printf '%s\n' "$st" | grep '^mod|com.mod.beta')"
printf '%s\n' "$st" | grep '^mod|com.mod.off|0|1|apps|off|' >/dev/null || fail "off row: $st"
[ "$(sort "$T/run/heavy" | tr '\n' ' ')" = 'com.app.crash com.app.one ' ] || fail "Smart's list of apps hooked by a costly module: $(cat "$T/run/heavy" 2>/dev/null)"
printf '%s\n' "$st" | grep -x 'heavy_apps=2' >/dev/null || fail "status does not count the hooked apps: $(printf '%s\n' "$st" | grep heavy_apps)"
rm -f "$T/run/heavy"; run tick; [ -s "$T/run/heavy" ] || fail "the tick did not write the list again after a reboot"
grep -q 'lsp_heavy_apps' "$ROOT/src/asb_governor.c" || fail "the governor does not read the list"
printf '%s\n' "$st" | grep '^cand|com.mod.alpha|com.app.idle|0|unused|40|40|0|1$' >/dev/null || fail "idle candidate: $(printf '%s\n' "$st" | grep '^cand')"
printf '%s\n' "$st" | grep '^cand|com.mod.alpha|com.app.two|0|unused|10|30|0|0$' >/dev/null || fail "a protected app was offered to the automatic pass: $(printf '%s\n' "$st" | grep '^cand')"
printf '%s\n' "$st" | grep '^cand|com.mod.beta|com.app.crash|0|crash|' >/dev/null || fail "crash candidate: $(printf '%s\n' "$st" | grep '^cand')"
printf '%s\n' "$st" | grep -E '^cand\|[^|]*\|(system|android|com.android.systemui|com.mod.alpha|com.app.one|com.app.gone)\|' >/dev/null && fail "a protected, used or missing scope became a candidate"
printf '%s\n' "$st" | grep '^cand|com.mod.off|' >/dev/null && fail "a disabled module got a candidate for the automatic pass"
out="$(run trim com.mod.alpha)"; printf '%s\n' "$out" | grep -x 'trimmed=2' >/dev/null || fail "trim: $out"
rows | sed -n 1p | grep 'com.mod.alpha:com.app.idle\|com.mod.alpha:com.app.two' >/dev/null && fail "trim left the unused scopes: $(rows)"
rows | sed -n 1p | grep 'com.mod.alpha:system' >/dev/null && rows | sed -n 1p | grep 'com.mod.alpha:com.android.systemui' >/dev/null && rows | sed -n 1p | grep 'com.mod.alpha:com.app.one' >/dev/null \
  || fail "trim removed a protected or used scope: $(rows)"
run status | grep -x 'pending_reboot=1' >/dev/null || fail "no reboot notice after a write"
id="$(run status | awk -F'|' '$1 == "j" && $7 == "com.app.two" { print $2 }')"
out="$(run undo "$id")"; [ "$out" = result=ok ] || fail "undo: $out"
rows | sed -n 1p | grep 'com.mod.alpha:com.app.two' >/dev/null || fail "undo did not put the scope back"
out="$(run disable com.mod.beta)"; [ "$out" = result=ok ] && rows | tail -1 | grep 'com.mod.beta=0' >/dev/null || fail "disable: $out $(rows)"
out="$(run undo-all)"; printf '%s\n' "$out" | grep -x 'undone=2' >/dev/null || fail "undo-all: $out"
[ "$(rows)" = "$orig" ] || fail "undo-all did not restore LSPosed exactly: $(rows)"
for bad in 'com.x;id' '../x' 'lspd' ''; do out="$(run trim "$bad")"; [ "$out" = result=bad_request ] || [ "$bad" = lspd ] || fail "unsafe name accepted: $bad"; done
out="$(run drop com.mod.alpha system 0)"; [ "$out" = result=bad_request ] && rows | sed -n 1p | grep 'com.mod.alpha:system' >/dev/null || fail "the framework scope could be dropped: $out"
out="$(run drop com.mod.alpha com.android.systemui 0)"; [ "$out" = result=failed ] && rows | sed -n 1p | grep 'com.mod.alpha:com.android.systemui' >/dev/null || fail "the SystemUI scope could be dropped: $out"
run auto on >/dev/null; run tick
rows | sed -n 1p | grep 'com.mod.alpha:com.app.idle' >/dev/null && fail "the automatic pass kept an unused, busy scope: $(rows)"
rows | sed -n 1p | grep 'com.mod.beta:com.app.crash' >/dev/null && fail "the automatic pass kept a crash-loop scope: $(rows)"
rows | sed -n 1p | grep 'com.mod.alpha:com.app.two' >/dev/null || fail "the automatic pass touched a protected app: $(rows)"
rows | tail -1 | grep 'com.mod.alpha=1 com.mod.beta=1' >/dev/null || fail "the automatic pass disabled a module: $(rows)"
n1="$(grep -c 'active$' "$T/ll/journal")"
run tick; [ "$(grep -c 'active$' "$T/ll/journal")" = "$n1" ] || fail "a second automatic pass ran within a day"
run status | grep '^j|[0-9]*|[0-9]*|auto|scope_del|com.mod.alpha|com.app.idle|0|1|active$' >/dev/null || fail "automatic change not journaled: $(cat "$T/ll/journal")"
run undo-all >/dev/null; [ "$(rows)" = "$orig" ] || fail "automatic changes not undone: $(rows)"
# A removed scope that comes back (the module or the user put it back; OP15 04.12) is named
# and never removed automatically again, so ASB and the module do not take turns.
rm -f "$T/ll/auto_at"; run tick
rows | sed -n 1p | grep 'com.mod.alpha:com.app.idle' >/dev/null && fail "setup: the automatic pass kept the idle scope"
python3 -c "import sqlite3; db=sqlite3.connect('$D'); db.execute(\"INSERT INTO scope VALUES (2, 'com.app.idle', 0)\"); db.commit()"
jb="$(awk -F'|' '$4 == "scope_del" && $6 == "com.app.idle" && $9 == "active" { print $1 }' "$T/ll/journal" | tail -1)"
st="$(run status)"
printf '%s\n' "$st" | grep -x "back|com.mod.alpha|com.app.idle|$jb" >/dev/null || fail "a returned scope is not named: $(printf '%s\n' "$st" | grep '^back\|^cand')"
# OP15 test58: the journal entry of a returned scope stays active (undo knows it), so status
# also says which active removals are no longer in effect - asbdiag stops calling them active.
printf '%s\n' "$st" | grep -x "jback|$jb" >/dev/null || fail "an active removal whose scope came back is not marked: $(printf '%s\n' "$st" | grep '^jback\|^j|')"
[ "$(printf '%s\n' "$st" | grep -c '^jback|')" = 1 ] || fail "a removal still in effect was marked as returned: $(printf '%s\n' "$st" | grep '^jback')"
printf '%s\n' "$st" | grep '^cand|com.mod.alpha|com.app.idle|0|unused|40|40|0|0$' >/dev/null || fail "a returned scope stays automatic: $(printf '%s\n' "$st" | grep '^cand')"
rm -f "$T/ll/auto_at"; run tick
rows | sed -n 1p | grep 'com.mod.alpha:com.app.idle' >/dev/null || fail "the automatic pass removed a returned scope again: $(rows)"
python3 -c "import sqlite3; db=sqlite3.connect('$D'); db.execute(\"DELETE FROM scope WHERE mid = 2 AND app_pkg_name = 'com.app.idle'\"); db.commit()"
run undo-all >/dev/null; [ "$(rows)" = "$orig" ] || fail "returned-scope case not undone: $(rows)"
run auto off >/dev/null
out="$(run ab-start com.mod.off)"; [ "$out" = result=not_enabled ] || fail "A/B on a disabled module: $out"
out="$(run ab-start com.mod.alpha)"; [ "$out" = result=started ] || fail "ab-start: $out"
grep -q '^uids=' "$T/ll/ab" && grep -q '^uids=.*1000' "$T/ll/ab" || fail "A/B reach: $(cat "$T/ll/ab")"
echo 'smart 4000 1000 30000 2000 3' > "$T/dm"; printf '1000: 90000000 10000000\n10101: 0 0\n10102: 0 0\n10103: 0 0\n' > "$T/cpu"
out="$(run trim com.mod.alpha)"; [ "$out" = result=busy_ab ] || fail "a trim ran during the A/B test: $out"
run tick
grep -q '^phase=b_wait$' "$T/ll/ab" && rows | tail -1 | grep 'com.mod.alpha=0' >/dev/null || fail "phase A did not end with the module off: $(cat "$T/ll/ab") $(rows)"
grep -q '^a_off=240$' "$T/ll/ab" || fail "phase A rate: $(cat "$T/ll/ab")"
run tick; grep -q '^phase=b_wait$' "$T/ll/ab" || fail "phase B started without a reboot"
echo boot-2 > "$T/bootid"; printf '1000: 0 0\n10101: 0 0\n' > "$T/cpu"; run tick
grep -q '^phase=b$' "$T/ll/ab" || fail "phase B did not start after the reboot: $(cat "$T/ll/ab")"
echo 'smart 8000 2000 60000 3000 6' > "$T/dm"; printf '1000: 1000000 0\n10101: 0 0\n' > "$T/cpu"; run tick
grep -q '^phase=done$' "$T/ll/ab" && grep -q '^result=worse$' "$T/ll/ab" && grep -q '^b_off=120$' "$T/ll/ab" || fail "A/B result: $(cat "$T/ll/ab")"
rows | tail -1 | grep 'com.mod.alpha=1' >/dev/null || fail "the module was not given back after the A/B test: $(rows)"
run status | grep '^mod|com.mod.alpha|1|7|framework|heavy|.*ab_worse' >/dev/null || fail "the A/B result does not reach the verdict: $(run status | grep '^mod|com.mod.alpha')"
H="$ROOT/webroot/index.html"
if command -v node >/dev/null 2>&1; then
  run status > "$T/st.txt"
  { echo "const T = (k, d) => d;"; sed -n '/^function lspLiteParse(/,/^}/p' "$H"; cat <<'JS'
const g = lspLiteParse(require('fs').readFileSync(process.argv[2], 'utf8') + '\nmod|bad;mod|1|1|apps|light|-|0|0|0\ncand|com.a.b|x y|0|unused|1|1|0|1\nj|1|2|root|scope_del|com.a.b|c.d|0|1|active\n');
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
chk(g.ok && g.lspd && g.db === 'ok' && g.usage === 'ok', 'header: ' + JSON.stringify(g));
const a = g.mods.filter(m => m.pkg === 'com.mod.alpha')[0];
chk(a && a.verdict === 'heavy' && a.reach === 'framework' && a.reasons.indexOf('ab_worse') >= 0 && a.apps === 7, 'alpha: ' + JSON.stringify(a));
chk(g.mods[0].verdict === 'heavy' && g.mods[g.mods.length - 1].verdict === 'off', 'order: ' + g.mods.map(m => m.verdict));
chk(g.cands.some(c => c.mod === 'com.mod.alpha' && c.app === 'com.app.idle' && c.why === 'unused' && c.auto && c.idle === 40), 'cands: ' + JSON.stringify(g.cands));
chk(g.ab.phase === 'done' && g.ab.result === 'worse' && g.ab.a_off === '240', 'ab: ' + JSON.stringify(g.ab));
chk(g.journal.length > 0 && g.journal.every(j => j.kind !== 'root'), 'journal: ' + JSON.stringify(g.journal));
chk(!g.mods.some(m => m.pkg === 'bad;mod') && !g.cands.some(c => c.app === 'x y'), 'unsafe rows were taken');
const gb = lspLiteParse('cand|com.m.a|com.app.x|0|unused|5|40|0|0\nback|com.m.a|com.app.x|7\nback|com.m.a|x;y|8\n');
chk(gb.cands[0].back === '7' && Object.keys(gb.back).length === 1, 'returned scope: ' + JSON.stringify(gb));
process.exit(bad ? 1 : 0);
JS
  } > "$T/p.js"
  node "$T/p.js" "$T/st.txt" || fail "WebUI parse"
fi
grep -Fq "['lsp', 'sh ' + shQuote(MD + '/runtime/asb_lsposed_lite.sh') + ' status']" "$H" || fail "the Zygisk page does not read it"
grep -Fq "(a1 !== undefined ? ' ' + shQuote(String(a1)) : '')" "$H" || fail "the WebUI does not quote what it sends"
sed -n '/^function lspLiteCard(/,/^}/p' "$H" | grep 'confirm(' >/dev/null && fail "a browser confirm() is used"
sed -n '/^function lspLiteButton(/,/^}/p' "$H" | grep 'lspLiteArmed(key)' >/dev/null || fail "no second-tap confirmation"
run ab-start com.mod.beta >/dev/null; run disable com.mod.alpha >/dev/null
run restore-all; [ -d "$T/ll" ] && fail "uninstall left state"
[ -f "$T/run/heavy" ] && fail "uninstall left the hooked-app list"
[ "$(rows)" = "$orig" ] || fail "uninstall did not give LSPosed back: $(rows)"
grep -q 'asb_lsposed_lite.sh" restore-all' "$ROOT/uninstall.sh" || fail "uninstall does not restore"
grep -q 'asb_lsposed_lite.sh" tick' "$ROOT/service.sh" || fail "no service tick"
grep -q 'runtime/asb_lsposed_lite.sh' "$ROOT/.github/workflows/build-test.yml" && grep -q 'runtime/asb_lsposed_lite.sh' "$ROOT/.github/workflows/build-release.yml" || fail "not in the workflow file lists"
grep -q 'came back: %s in %s after change' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not name a returned scope"
grep -q 'asb_lsposed_lite.sh" status' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show it"
echo "PASS lsposed lite: per-module reach and cost from usage history, start ledger and hook crash stacks; unused or crashing scopes lightened by tap and by the opted-in daily pass (never framework, SystemUI, self, used or protected apps, never a whole module); journal, undo and uninstall restore LSPosed exactly; two-phase A/B over a reboot measures and gives the module back"
)

t_lsposed_hooks_runtime() (
# Runtime (fix277): which LSPosed hooks run where, which ones show problems and which hooked
# apps cost battery - from evidence only. LSPosed exposes no per-hook call counter, and ASB
# adds no hook of its own. The REAL C helper reads the module/scope inventory read-only from a
# database laid out like LSPosed's; the REAL collector joins it with LSPosed's own logs,
# crash/ANR records whose stack passes through a hook, CPU time and the Zygisk start ledger.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL lsposed hooks: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP lsposed hooks: no C compiler"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP lsposed hooks: no python3"; exit 0; }
python3 -c 'import sqlite3' 2>/dev/null || { echo "SKIP lsposed hooks: no sqlite3 module"; exit 0; }
LIB="$(python3 -c 'import ctypes.util; print(ctypes.util.find_library("sqlite3") or "")')"
[ -n "$LIB" ] || { echo "SKIP lsposed hooks: no libsqlite3 on this host"; exit 0; }
C="$ROOT/runtime/asb_lsposed_info.sh"
sh -n "$C" || fail "collector syntax"
grep -q 'asb_lsposed_info.sh' "$ROOT/tools/asb_device_info.sh" || fail "the Device collector does not source it"
grep -q '"lsposed_hooks"' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not report it"
grep -qE 'appops set|pm (disable|clear|uninstall)|am (force-stop|kill)|rm -|> *"?\$_ls_' "$C" && fail "the collector must stay read-only"
cat > "$T/m.c" <<CSRC
#define ASB_LSPD_SQLITE_LIB "$LIB"
#define ASB_LSPD_TMP "$T/lsptmp"
#include "$ROOT/src/asb_lspd.h"
int main(int argc, char **argv) { if (argc >= 3 && strcmp(argv[1], "--lspd") == 0) return asb_lspd_cli(argc - 2, argv + 2); return 9; }
CSRC
mkdir -p "$T/gov" "$T/fb" "$T/run" "$T/lspd/config" "$T/lspd/log" "$T/lsptmp"
"$CC" -std=gnu11 -Wall -Werror -o "$T/gov/asb" "$T/m.c" -ldl || fail "helper does not compile"
D="$T/lspd/config/modules_config.db"
python3 - "$D" <<'P'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.executescript("""
CREATE TABLE modules (mid integer PRIMARY KEY AUTOINCREMENT, module_pkg_name text NOT NULL UNIQUE, apk_path text NOT NULL, enabled BOOLEAN DEFAULT 0);
CREATE TABLE scope (mid integer, app_pkg_name text NOT NULL, user_id integer NOT NULL, PRIMARY KEY (mid, app_pkg_name, user_id));
CREATE TABLE configs (module_pkg_name text NOT NULL, user_id integer NOT NULL, `group` text NOT NULL, `key` text NOT NULL, data blob NOT NULL,
  PRIMARY KEY (module_pkg_name, user_id, `group`, `key`));
INSERT INTO modules (module_pkg_name, apk_path, enabled) VALUES ('lspd', '/x', 1), ('com.mod.alpha', '/a', 1), ('com.mod.beta', '/b', 1),
  ('com.mod.off', '/c', 0), ('bad;mod', '/d', 1);
INSERT INTO scope VALUES (2, 'system', 0), (2, 'com.app.one', 0), (2, 'com.app.two', 0), (3, 'com.app.one', 0), (4, 'com.app.three', 0),
  (5, 'com.app.four', 0), (2, 'bad app', 0);
""")
db.commit()
P
sum0="$(cksum < "$D")"
out="$("$T/gov/asb" --lspd modules "$D")"
[ "$out" = "format=v1
layout=standard
module|com.mod.alpha|1|4
module|com.mod.beta|1|1
module|com.mod.off|0|1
scope|com.mod.alpha|com.app.one|0
scope|com.mod.alpha|com.app.two|0
scope|com.mod.alpha|system|0
scope|com.mod.beta|com.app.one|0
scope|com.mod.off|com.app.three|0
modules=3
scopes=5" ] || fail "inventory: $out"
[ "$(cksum < "$D")" = "$sum0" ] || fail "reading the inventory changed LSPosed's database"
out="$("$T/gov/asb" --lspd modules "$T/none.db" || true)"; printf '%s\n' "$out" | grep -x 'reason=no_database' >/dev/null || fail "missing db: $out"
python3 -c "import sqlite3; db=sqlite3.connect('$T/other.db'); db.execute('CREATE TABLE settings (k text)'); db.commit()"
out="$("$T/gov/asb" --lspd modules "$T/other.db" || true)"; printf '%s\n' "$out" | grep -x 'reason=unexpected_schema' >/dev/null || fail "foreign layout: $out"
# dev49: a user's LSPosed card read "unexpected_schema" with nothing else to go on. Forks that
# rename the columns (id/pkg_name/enable, a "scopes" table, a scope keyed by package) are now
# mapped from PRAGMA table_info and read as an adapted layout; a database matching nothing
# names its tables and columns (identifiers only) so the next report can add it; an empty
# file says so. Writes (verbose switch, scope edits) stay limited to the standard layout.
python3 - "$T" <<'PYDB'
import sqlite3, sys
t = sys.argv[1]
db = sqlite3.connect(t + '/alt.db')
db.executescript("""
CREATE TABLE modules (id integer PRIMARY KEY, pkg_name text, enable integer);
CREATE TABLE scopes (module_id integer, app_pkg text, user integer);
INSERT INTO modules VALUES (1, 'com.a.mod', 1), (2, 'com.b.mod', 0);
INSERT INTO scopes VALUES (1, 'com.app.one', 0), (2, 'com.app.two', 10);
"""); db.commit(); db.close()
db = sqlite3.connect(t + '/pkgref.db')
db.executescript("""
CREATE TABLE modules (module_pkg_name text PRIMARY KEY, enabled integer);
CREATE TABLE scope (module_pkg_name text, app_pkg_name text, user_id integer);
INSERT INTO modules VALUES ('com.a.mod', 1);
INSERT INTO scope VALUES ('com.a.mod', 'com.app.one', 0);
"""); db.commit(); db.close()
db = sqlite3.connect(t + '/foreign.db')
db.executescript("CREATE TABLE settings (k text, v text); CREATE TABLE app_list (name text);"); db.commit(); db.close()
sqlite3.connect(t + '/empty.db').close()
PYDB
for _db in alt pkgref foreign; do cp "$T/$_db.db" "$T/$_db.orig"; done
out="$("$T/gov/asb" --lspd modules "$T/alt.db")"
[ "$out" = "format=v1
layout=adapted
module|com.a.mod|1|1
module|com.b.mod|0|1
scope|com.a.mod|com.app.one|0
scope|com.b.mod|com.app.two|10
modules=2
scopes=2" ] || fail "renamed columns not mapped: $out"
out="$("$T/gov/asb" --lspd modules "$T/pkgref.db")"
printf '%s\n' "$out" | grep -x 'layout=adapted' >/dev/null && printf '%s\n' "$out" | grep -x 'module|com.a.mod|1|1' >/dev/null && printf '%s\n' "$out" | grep -x 'scope|com.a.mod|com.app.one|0' >/dev/null || fail "scope keyed by package not mapped: $out"
out="$("$T/gov/asb" --lspd modules "$T/foreign.db" || true)"
printf '%s\n' "$out" | grep -x 'reason=unexpected_schema' >/dev/null && printf '%s\n' "$out" | grep -x 'schema=app_list(name);settings(k,v)' >/dev/null || fail "a foreign layout does not name its tables: $out"
out="$("$T/gov/asb" --lspd modules "$T/empty.db" || true)"
printf '%s\n' "$out" | grep -x 'schema=no_tables' >/dev/null || fail "an empty database is not named: $out"
out="$("$T/gov/asb" --lspd verbose-get "$T/alt.db" || true)"
printf '%s\n' "$out" | grep -x 'reason=no_verbose_switch' >/dev/null && printf '%s\n' "$out" | grep '^schema=modules(id,pkg_name,enable);scopes(' >/dev/null || fail "a database without configs reported something else: $out"
out="$("$T/gov/asb" --lspd verbose-set off "$T/alt.db" || true)"
printf '%s\n' "$out" | grep -x 'reason=unexpected_schema' >/dev/null || fail "a write was attempted on an adapted layout: $out"
for _db in alt pkgref foreign; do cmp -s "$T/$_db.db" "$T/$_db.orig" || fail "reading the $_db layout changed it"; done
grep -q 'db_schema=' "$ROOT/runtime/asb_lsposed_lite.sh" && grep -q '_emit lsposed_hooks db_layout' "$ROOT/runtime/asb_lsposed_info.sh" || fail "the schema evidence does not reach the card or the Device page"
grep -q 'no known layout' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show the schema evidence"
cp "$D" "$T/locked.db"
python3 -c "
import sqlite3, time, sys
db = sqlite3.connect(sys.argv[1], isolation_level=None); db.execute('BEGIN EXCLUSIVE'); db.execute('UPDATE modules SET enabled = enabled')
open(sys.argv[2], 'w').close(); time.sleep(6)" "$T/locked.db" "$T/locked.ready" &
_lk=$!; for _i in 1 2 3 4 5 6 7 8 9 10; do [ -f "$T/locked.ready" ] && break; sleep 0.2; done
out="$("$T/gov/asb" --lspd modules "$T/locked.db" || true)"; wait "$_lk" || :
printf '%s\n' "$out" | grep -x 'reason=read_failed' >/dev/null || fail "a locked database read as a foreign layout or an empty inventory: $out"
# V66 dev13: Vector (the maintained LSPosed fork) runs the database in WAL mode. Once its daemon
# has closed the file there is no -shm index, and a read-only connection that may not create one
# fails (SQLITE_READONLY / CANTOPEN) - two Android 17 users read that as "unexpected_schema". The
# inventory and the verbose switch are then read from a private copy; LSPosed's directory is not
# written and the copy is gone afterwards. A non-root run is needed for the directory to refuse.
if [ "$(id -u)" != 0 ]; then
  mkdir -p "$T/wal/config"
  python3 - "$T/wal/config/modules_config.db" <<'P'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("PRAGMA journal_mode=WAL")
db.executescript("""
CREATE TABLE modules (mid integer PRIMARY KEY AUTOINCREMENT, module_pkg_name text NOT NULL UNIQUE, apk_path text NOT NULL, enabled BOOLEAN DEFAULT 0);
CREATE TABLE scope (mid integer, app_pkg_name text NOT NULL, user_id integer NOT NULL, PRIMARY KEY (mid, app_pkg_name, user_id));
CREATE TABLE configs (module_pkg_name text NOT NULL, user_id integer NOT NULL, `group` text NOT NULL, `key` text NOT NULL, data blob NOT NULL,
  PRIMARY KEY (module_pkg_name, user_id, `group`, `key`));
INSERT INTO modules (module_pkg_name, apk_path, enabled) VALUES ('lspd', '/x', 1), ('com.mod.alpha', '/a', 1);
INSERT INTO scope VALUES (2, 'com.app.one', 0);
""")
db.commit(); db.close()
P
  chmod 555 "$T/wal/config"
  out="$("$T/gov/asb" --lspd modules "$T/wal/config/modules_config.db" || true)"
  printf '%s\n' "$out" | grep -x 'module|com.mod.alpha|1|1' >/dev/null || { chmod 755 "$T/wal/config"; fail "a WAL database that cannot be read in place was not read from a copy: $out"; }
  printf '%s\n' "$out" | grep -x 'read_from=copy' >/dev/null && printf '%s\n' "$out" | grep '^sqlite_rc=' >/dev/null || { chmod 755 "$T/wal/config"; fail "the copy and its cause are not named: $out"; }
  out="$("$T/gov/asb" --lspd verbose-get "$T/wal/config/modules_config.db" || true)"
  printf '%s\n' "$out" | grep -x 'verbose=default_on' >/dev/null || { chmod 755 "$T/wal/config"; fail "verbose switch not read from the copy: $out"; }
  [ "$(ls "$T/wal/config")" = modules_config.db ] || { chmod 755 "$T/wal/config"; fail "LSPosed's directory was written: $(ls "$T/wal/config")"; }
  [ -z "$(ls -A "$T/lsptmp")" ] || { chmod 755 "$T/wal/config"; fail "the private copy was left behind: $(ls -A "$T/lsptmp")"; }
  chmod 755 "$T/wal/config"
fi
# V66 dev46: the old sqlite_master probe could succeed while the real configs/modules/scope
# SELECT failed. This wrapper reproduces exactly that split without relying on host permissions:
# direct real queries return CANTOPEN(14), the private copy uses the host SQLite normally.
cat > "$T/probe_sqlite.c" <<CSRC
#include <dlfcn.h>
#include <string.h>
typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;
static void *real_lib;
static int direct_db;
static void *sym(const char *name) {
    if (!real_lib) real_lib = dlopen("$LIB", RTLD_NOW | RTLD_LOCAL);
    return real_lib ? dlsym(real_lib, name) : 0;
}
int sqlite3_open_v2(const char *path, sqlite3 **db, int flags, const char *vfs) {
    static int (*fn)(const char *, sqlite3 **, int, const char *);
    if (!fn) fn = (int (*)(const char *, sqlite3 **, int, const char *))sym("sqlite3_open_v2");
    direct_db = strstr(path, "/lspd_ro.") == 0;
    return fn ? fn(path, db, flags, vfs) : 14;
}
int sqlite3_prepare_v2(sqlite3 *db, const char *sql, int n, sqlite3_stmt **st, const char **tail) {
    static int (*fn)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
    if (st) *st = 0;
    if (direct_db && (strstr(sql, "FROM configs") || strstr(sql, "FROM modules") || strstr(sql, "FROM scope"))) return 14;
    if (!fn) fn = (int (*)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **))sym("sqlite3_prepare_v2");
    return fn ? fn(db, sql, n, st, tail) : 14;
}
int sqlite3_close(sqlite3 *db) { static int (*fn)(sqlite3 *); if (!fn) fn = (int (*)(sqlite3 *))sym("sqlite3_close"); return fn ? fn(db) : 0; }
int sqlite3_busy_timeout(sqlite3 *db, int ms) { static int (*fn)(sqlite3 *, int); if (!fn) fn = (int (*)(sqlite3 *, int))sym("sqlite3_busy_timeout"); return fn ? fn(db, ms) : 0; }
int sqlite3_exec(sqlite3 *db, const char *sql, int (*cb)(void *, int, char **, char **), void *arg, char **err) {
    static int (*fn)(sqlite3 *, const char *, int (*)(void *, int, char **, char **), void *, char **);
    if (!fn) fn = (int (*)(sqlite3 *, const char *, int (*)(void *, int, char **, char **), void *, char **))sym("sqlite3_exec");
    return fn ? fn(db, sql, cb, arg, err) : 14;
}
int sqlite3_step(sqlite3_stmt *st) { static int (*fn)(sqlite3_stmt *); if (!fn) fn = (int (*)(sqlite3_stmt *))sym("sqlite3_step"); return fn ? fn(st) : 14; }
const void *sqlite3_column_blob(sqlite3_stmt *st, int col) { static const void *(*fn)(sqlite3_stmt *, int); if (!fn) fn = (const void *(*)(sqlite3_stmt *, int))sym("sqlite3_column_blob"); return fn ? fn(st, col) : 0; }
int sqlite3_column_bytes(sqlite3_stmt *st, int col) { static int (*fn)(sqlite3_stmt *, int); if (!fn) fn = (int (*)(sqlite3_stmt *, int))sym("sqlite3_column_bytes"); return fn ? fn(st, col) : 0; }
const unsigned char *sqlite3_column_text(sqlite3_stmt *st, int col) { static const unsigned char *(*fn)(sqlite3_stmt *, int); if (!fn) fn = (const unsigned char *(*)(sqlite3_stmt *, int))sym("sqlite3_column_text"); return fn ? fn(st, col) : 0; }
int sqlite3_column_int(sqlite3_stmt *st, int col) { static int (*fn)(sqlite3_stmt *, int); if (!fn) fn = (int (*)(sqlite3_stmt *, int))sym("sqlite3_column_int"); return fn ? fn(st, col) : 0; }
int sqlite3_finalize(sqlite3_stmt *st) { static int (*fn)(sqlite3_stmt *); if (!fn) fn = (int (*)(sqlite3_stmt *))sym("sqlite3_finalize"); return fn ? fn(st) : 0; }
void sqlite3_free(void *p) { static void (*fn)(void *); if (!fn) fn = (void (*)(void *))sym("sqlite3_free"); if (fn) fn(p); }
CSRC
"$CC" -std=gnu11 -Wall -Werror -shared -fPIC -o "$T/libprobe_sqlite.so" "$T/probe_sqlite.c" -ldl || fail "SQLite probe fixture does not compile"
cat > "$T/probe.c" <<CSRC
#define ASB_LSPD_SQLITE_LIB "$T/libprobe_sqlite.so"
#define ASB_LSPD_TMP "$T/lsptmp"
#include "$ROOT/src/asb_lspd.h"
int main(int argc, char **argv) { if (argc >= 3 && strcmp(argv[1], "--lspd") == 0) return asb_lspd_cli(argc - 2, argv + 2); return 9; }
CSRC
"$CC" -std=gnu11 -Wall -Werror -o "$T/gov/asb_probe" "$T/probe.c" -ldl || fail "probe helper does not compile"
sum0="$(cksum < "$D")"
out="$("$T/gov/asb_probe" --lspd modules "$D" || true)"
printf '%s\n' "$out" | grep -x 'module|com.mod.alpha|1|4' >/dev/null && printf '%s\n' "$out" | grep -x 'read_from=copy' >/dev/null && printf '%s\n' "$out" | grep -x 'sqlite_rc=14' >/dev/null || fail "real module SQL did not retry from the copy: $out"
out="$("$T/gov/asb_probe" --lspd verbose-get "$D" || true)"
printf '%s\n' "$out" | grep -x 'verbose=default_on' >/dev/null && printf '%s\n' "$out" | grep -x 'read_from=copy' >/dev/null && printf '%s\n' "$out" | grep -x 'sqlite_rc=14' >/dev/null || fail "real verbose SQL did not retry from the copy: $out"
[ "$(cksum < "$D")" = "$sum0" ] || fail "the query-fallback fixture changed the original database"
[ -z "$(ls -A "$T/lsptmp")" ] || fail "query-fallback copies were left behind"
cat > "$T/fb/pm" <<'S'
#!/bin/sh
printf 'package:com.app.one uid:10100\npackage:com.app.two uid:10101\npackage:com.mod.alpha uid:10200\n'
S
cat > "$T/fb/dumpsys" <<'S'
#!/bin/sh
[ "$1" = dropbox ] || exit 0
case "$3" in
  data_app_crash) cat <<'X'
========================================
2026-10-30 12:00:00 data_app_crash (text, 1234 bytes)
Process: com.app.one
java.lang.NullPointerException: boom
	at com.mod.alpha.Hooks.after(Hooks.java:12)
	at LSPHooker_.callback(Unknown Source)
========================================
2026-10-30 12:01:00 data_app_crash (text, 1234 bytes)
Process: com.app.two
java.lang.IllegalStateException: an ordinary crash with no hook frame
	at com.app.two.Main.run(Main.java:5)
X
  ;;
esac
S
cat > "$T/fb/ps" <<'S'
#!/bin/sh
printf 'UID TIME NAME\n10100 00:01:40 com.app.one\n1010100 00:00:20 com.app.one:remote\n10101 1-00:00:01 com.app.two\n0 05:00:00 init\n'
S
chmod 755 "$T/fb/"*
python3 - "$T/lspd/log/modules_2026-10-31T23_50_00.log" <<'P'
import datetime, sys
t = datetime.datetime(2026, 10, 31, 23, 50, 0); out = []
for i in range(5):
    out.append('[ 1970-01-01T00:00:%02d.000    10100:  1234:  1234 I/LSPosed-Bridge  ] before the clock was set' % (i * 2))
for i in range(5):
    out.append('[ 2026-10-30T08:00:%02d.000    10100:  1234:  1234 I/LSPosed-Bridge  ] an older session of the same file' % (i * 2))
for i in range(400):
    ts = (t + datetime.timedelta(seconds=i * 3)).strftime('%Y-%m-%dT%H:%M:%S') + '.123'
    if i % 10 == 0:
        out += ['[ %s    10100:  1234:  1234 E/LSPosed-Bridge  ] java.lang.RuntimeException: x' % ts,
                '\tat com.mod.alpha.Hooks.after(Hooks.java:12)', '\tat com.mod.alpha.Hooks.other(Hooks.java:13)']
    else:
        out.append('[ %s    10101:123456:123456 I/LSPosed-Bridge  ] ' % ts + 'x' * 600)
open(sys.argv[1], 'w').write('\n'.join(out) + '\n')
P
printf 'L\tcom.app.one\t9\t1\t1\t7\nL\tcom.app.two\t2\t0\t0\t1\nL\tcom.unhooked\t50\t0\t0\t30\n' > "$T/run/state.arm64-v8a.tsv"
cat > "$T/h.sh" <<'S'
_emit() { printf '%s\t%s\t%s\n' "$1" "$2" "$3"; }
DATA=/nonexistent; MODDIR=/nonexistent
. "$1"; _asb_lsposed_info
S
ls -lR "$T/lspd" > "$T/before"
run() { PATH="$T/fb:$PATH" ASB_LSPD_DIR="$T/lspd" ASB_GOV_BIN="$T/gov/asb" ASB_ZYGISK_RUN_DIR="$T/run" sh "$T/h.sh" "$C"; }
out="$(run)"
want() { printf '%s\n' "$out" | grep -Fx "lsposed_hooks	$1	$2" >/dev/null || fail "missing $1=$2 in: $out"; }
want present 1; want database ok; want modules_enabled 2; want hooked_apps 2
want modules 'com.mod.alpha 3 targets, com.mod.beta 1 targets'
want system_scope 'com.mod.alpha: system'
want multi_hooked 'com.app.one 2 modules'
want log_window_min 19
want error_modules 'com.mod.alpha 40'
want crash_hooked 'com.app.one x1 (com.mod.alpha)'
want cpu_hooked_top 'com.app.two 86401 s, com.app.one 120 s'
want churn_hooked_top 'com.app.one 9/1 burst 7/5min, com.app.two 2/0'
want findings 4
want findings_detail 'log_spam:com.app.two errors:com.mod.alpha crash:com.app.one loop:com.app.one'
printf '%s\n' "$out" | grep 'com.mod.off\|com.app.three\|bad;mod\|bad app\|com.unhooked' >/dev/null && fail "disabled, malformed or unhooked data leaked: $out"
printf '%s\n' "$out" | grep 'per-hook call counts' >/dev/null || fail "the basis does not say what LSPosed cannot expose"
mkdir -p "$T/tomb"
for i in 0 1 2; do
  _p=com.app.one; [ "$i" = 2 ] && _p=com.app.two
  printf 'Cmdline: %s\nbacktrace:\n      #00 pc 01  /apex/com.android.runtime/lib64/bionic/libc.so (abort+164)\n      #01 pc 02  /data/app/~~A==/com.mod.native-B==/base.apk!libmod.so (offset 0x1000) (mod::f+1)\n\n' "$_p" > "$T/tomb/tombstone_0$i"
done
printf 'Cmdline: com.app.one\nbacktrace:\n      #00 pc 01  /system/lib64/libfoo.so (bar+1)\n      #01 pc 02  /data/app/~~A==/com.app.one-B==/base.apk (com.mod.alpha.Hooks.after+4)\n\n' > "$T/tomb/tombstone_03"
printf 'Cmdline: com.app.two\nbacktrace:\n      #00 pc 01  /data/app/~~A==/com.app.two-B==/base.apk!libown.so (own+1)\n\n' > "$T/tomb/tombstone_04"
out2="$(PATH="$T/fb:$PATH" ASB_LSPD_DIR="$T/lspd" ASB_GOV_BIN="$T/gov/asb" ASB_ZYGISK_RUN_DIR="$T/run" ASB_TOMBSTONE_DIR="$T/tomb" sh "$T/h.sh" "$C")"
printf '%s\n' "$out2" | grep '^lsposed_hooks	tombstone_hooked	com.mod.native x3 (.*com.app.one 2.*); com.mod.alpha x1 (com.app.one 1)$' >/dev/null || fail "native crashes per module: $(printf '%s\n' "$out2" | grep tombstone)"
printf '%s\n' "$out2" | grep -q '^lsposed_hooks	findings_detail	.* native:com.mod.native' || fail "repeated native crashes of a module are not a finding: $(printf '%s\n' "$out2" | grep findings)"
printf '%s\n' "$out2" | grep 'native:com.mod.alpha' >/dev/null && fail "a single crash became a finding"
printf '%s\n' "$out2" | grep 'com.app.two x' >/dev/null && fail "an app crashing in its own library was attributed to a module"
ls -lR "$T/lspd" > "$T/after"; cmp -s "$T/before" "$T/after" || fail "the collector changed LSPosed's directory"
out="$(PATH="$T/fb:$PATH" ASB_LSPD_DIR="$T/nolspd" ASB_GOV_BIN="$T/gov/asb" sh "$T/h.sh" "$C")"
want present 0
printf '%s\n' "$out" | awk -F '\t' '$2 == "database" { f = 1 } END { exit !f }' && fail "absent LSPosed still probed: $out"
out="$(PATH="$T/fb:$PATH" ASB_LSPD_DIR="$T/lspd" ASB_GOV_BIN="$T/gov/missing" ASB_ZYGISK_RUN_DIR="$T/run" sh "$T/h.sh" "$C")"
want database no_governor
printf '%s\n' "$out" | awk -F '\t' '$2 == "modules_enabled" { f = 1 } END { exit !f }' && fail "an inventory was claimed without the helper: $out"
if command -v node >/dev/null 2>&1; then
  python3 - "$ROOT/webroot/index.html" "$T/f.js" <<'P'
import re, sys
h = open(sys.argv[1], encoding='utf-8').read()
def fn(n):
    m = re.search(r'^function ' + re.escape(n) + r'\([^\n]*\) \{.*?^\}', h, re.M | re.S)
    assert m, n
    return m.group(0)
open(sys.argv[2], 'w').write('\n'.join(["function T(k,d){return d}", fn('deviceFallbackLabel'), fn('deviceLsposedFindings'),
    "const r=deviceLsposedFindings('log_spam:com.app.two errors:com.mod.alpha bad;x crash:com.app.one loop:com.app.one');",
    "if(r!=='Log Spam: com.app.two · Errors: com.mod.alpha · Crash: com.app.one · Loop: com.app.one') throw Error(r);",
    "if(deviceLsposedFindings('—')!=='') throw Error('placeholder parsed');",
    "console.log('ok');"]))
P
  [ "$(node "$T/f.js" 2>&1)" = ok ] || fail "WebUI finding labels: $(node "$T/f.js" 2>&1)"
fi
for k in dev_sec_lsposed_hooks dev_lsposed_db_read_failed dev_lsposed_find_crash dev_insight_lsposed dev_insight_restart_loops; do
  grep -q "\"$k\"" "$ROOT/webroot/i18n/en.json" || fail "missing string $k"
done
echo 'PASS lsposed hooks: read-only module/scope inventory, log volume/errors, hook crashes, hooked-app CPU and restart loops, honest basis'
)

t_asbdiag_large_audio_dump_runtime() (
# Runtime (fix320): dumpsys audio may exceed MAX_ARG_STRLEN. The real route parser must
# accept it through awk stdin rather than an external printf argument, and still stop at
# the next stream so a later Bluetooth route cannot be mistaken for STREAM_MUSIC.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
D="$ROOT/tools/asb_diag.sh"
fail() { echo "FAIL asbdiag large audio dump: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  awk 'BEGIN { for (i = 0; i < 12000; i++) print "  filler audio record 0123456789abcdefghij" }'
  cat <<'A'
- STREAM_MUSIC:
   Devices: bt_a2dp
A
  awk 'BEGIN { for (i = 0; i < 12000; i++) print "  trailing audio record 0123456789abcdefghij" }'
  cat <<'A'
- STREAM_RING:
   Devices: speaker
A
} > "$T/audio.dump"
[ "$(wc -c < "$T/audio.dump")" -gt 262144 ] || fail 'fixture is not larger than the per-argument limit'
{
  echo '_ap="$(cat "$1")"'
  sed -n '/^_lr_d="\$(awk /,/^)"$/p' "$D"
  echo 'printf "%s\\n" "$_lr_d"'
} > "$T/run.sh"
grep -q '<<EOF' "$T/run.sh" || fail 'real awk here-document not extracted'
out="$(sh "$T/run.sh" "$T/audio.dump")" || fail "large dump aborted: $out"
[ "$out" = '   Devices: bt_a2dp' ] || fail "wrong route parsed: $out"
! grep -Fq 'printf '\''%s\n'\'' "${_ap:-}"' "$D" || fail 'whole dump still passed to external printf'
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
echo 'PASS asbdiag large audio dump: >256 KiB parsed via stdin with the correct stream route'
)

t_asbdiag_lsposed_modlog_runtime() (
# Runtime (fix189): asbdiag tells the modules log apart from the verbose log and names who
# fills it. An OP15 with LSPosed's verbose log off showed 20 MB an hour after boot - the
# modules log, which LSPosed has no switch for - and the card read "log off" beside it.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL asbdiag lsposed modlog: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^_asb_lsp_modlog() {$/,/^}$/p' "$ROOT/tools/asb_diag.sh" > "$T/fn.sh"
[ -s "$T/fn.sh" ] || fail "function not found"
grep -q '^  _asb_lsp_modlog$' "$ROOT/tools/asb_diag.sh" || fail "section 0f does not call it"
mkdir -p "$T/log"
i=0; while [ $i -lt 30 ]; do i=$((i + 1))
  printf '[ 2026-10-20T17:30:%02d.123    10179:  1234:  1240 I/LSPosed-Bridge  ] LuckyTool: hook statusbar clock %d\n' $((i % 60)) "$i"
done > "$T/log/modules_2026-10-20T17_00_00.log"
printf '[ 2026-10-20T17:31:01.125     1000:   999:   999 I/LSPosed-Bridge  ] OtherMod: hooked\n' >> "$T/log/modules_2026-10-20T17_00_00.log"
printf 'old\n' > "$T/log/modules_2026-10-20T16_00_00.log"; touch -d '2026-10-20 16:00' "$T/log/modules_2026-10-20T16_00_00.log"
printf 'com.android.systemui 10179 0 /data/user/0/com.android.systemui platform 3003\n' > "$T/pk"
out="$( NOTE() { echo "NOTE $*"; }; . "$T/fn.sh"; ASB_LSPD_LOG="$T/log" ASB_PKG_LIST="$T/pk" _asb_lsp_modlog )"
printf '%s\n' "$out" | grep 'in 2 file(s) this boot' >/dev/null || fail "size/count line: $out"
printf '%s\n' "$out" | grep 'not the verbose log' >/dev/null || fail "not told apart from the verbose log: $out"
printf '%s\n' "$out" | sed -n 2p | grep '96% of the newest file (30 lines): com.android.systemui | LuckyTool: hook statusbar clock #$' >/dev/null || fail "top writer not named: $out"
printf '%s\n' "$out" | grep 'system | OtherMod: hooked' >/dev/null || fail "uid 1000 not named system: $out"
out="$( NOTE() { echo "NOTE $*"; }; . "$T/fn.sh"; ASB_LSPD_LOG="$T/none" _asb_lsp_modlog )"
[ -z "$out" ] || fail "printed something without a modules log: $out"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS asbdiag lsposed modlog: the modules log is reported apart, with the app and message that fill it"
)

t_ltpo_touch_runtime() (
# Integrated LTPO: event-driven active/idle transitions, advertised stepped decay,
# guards, video ownership and fatal-input handling.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/runtime/asb_ltpo_touch.sh"
fail() { echo "FAIL LTPO touch runtime: $*" >&2; exit 1; }
sh -n "$W" || fail 'shell syntax'
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime" "$T/state"
cp "$ROOT/runtime/asb_ltpo_lock.sh" "$T/mod/runtime/"
: > "$T/event0"
printf 'ltpo_force=1\nltpo_idle_s=2\nltpo_idle_step_s=1\nltpo_idle_rate=60\n' > "$T/mod/config/governor.conf"
printf 'mDisplayState=ON DisplayMode{id=1, width=1440, peakRefreshRate=165.0}\n' > "$T/display"
cat > "$T/bin/getevent" <<'X'
#!/bin/sh
if [ "$1" = "-pl" ]; then echo 'ABS_MT_POSITION_X'; exit 0; fi
n=0; [ ! -f "$ASB_TEST_COUNT" ] || n="$(cat "$ASB_TEST_COUNT")"
n=$((n + 1)); printf '%s\n' "$n" > "$ASB_TEST_COUNT"
case "${ASB_TEST_MODE:-normal}:$n" in
  normal:1|normal:3|video:1|video:3|guard:1|flat:1|idleerr:1) exit 42 ;;
  normal:2|video:2|steps:2) exit 0 ;;
  steps:1|steps:3|steps:4|steps:5|stepsvideo:1|stepsvideo:2|stepsvideo:3) exit 42 ;;
  midguard:1) exit 42 ;;
  midguard:2) printf 'camera_hold=1\nstate=LIGHT_IDLE\n' > "$ASB_LTPO_RSTATE"; exit 42 ;;
  normal:4|video:4|guard:2|steps:6|stepsvideo:4|flat:2|midguard:3)
    : > "$ASB_LTPO_STATE_DIR/ltpo_touch.stop"; exit 1 ;;
esac
exit 1
X
cat > "$T/bin/timeout" <<'X'
#!/bin/sh
shift
"$@"; rc=$?
[ "$rc" != 42 ] || exit 124
exit "$rc"
X
cat > "$T/bin/settings" <<'X'
#!/bin/sh
if [ "$1" = get ]; then cat "$ASB_TEST_CURRENT" 2>/dev/null || echo null; exit 0; fi
if [ "$1" = put ]; then
  printf '%s\n' "$4" > "$ASB_TEST_CURRENT"
  printf '%s=%s\n' "$3" "$4" >> "$ASB_TEST_WRITES"
fi
X
cat > "$T/bin/sleep" <<'X'
#!/bin/sh
case "$1" in *.*) [ "${ASB_TEST_FRACTIONAL:-1}" = 1 ] || exit 1 ;; esac
exit 0
X
chmod +x "$T/bin/"*
run_case() {
  mode="$1"
  rm -rf "$T/state"; mkdir -p "$T/state"
  : > "$T/current"; : > "$T/writes"; : > "$T/count"; : > "$T/rstate"
  case "$mode" in guard) printf 'camera_hold=1\nstate=LIGHT_IDLE\n' > "$T/rstate" ;; esac
  case "$mode" in video|stepsvideo) printf 'orig=165.0\nowner=fixture\n' > "$T/state/ltpo_video.lowered" ;; esac
  case "$mode" in
    steps|stepsvideo|midguard)
      cat > "$T/display" <<'MODES'
mDisplayState=ON DisplayMode{id=1, width=1440, peakRefreshRate=165.0}
DisplayMode{id=2, width=1440, peakRefreshRate=120.0}
DisplayMode{id=3, width=1440, peakRefreshRate=90.0}
DisplayMode{id=4, width=1440, peakRefreshRate=60.0}
DisplayMode{id=5, width=1440, peakRefreshRate=120.0}
MODES
      ;;
    flat)
      printf 'DisplayMode{id=1, peakRefreshRate=165.0}\nDisplayMode{id=2, peakRefreshRate=60.0}\n' > "$T/display"
      ;;
    *) printf 'mDisplayState=ON DisplayMode{id=1, width=1440, peakRefreshRate=165.0}\n' > "$T/display" ;;
  esac
  ASB_TEST_MODE="$mode" ASB_TEST_COUNT="$T/count" ASB_TEST_CURRENT="$T/current" \
    ASB_TEST_WRITES="$T/writes" ASB_LTPO_TOUCH_DEVICE="$T/event0" \
    ASB_LTPO_STATE_DIR="$T/state" ASB_LTPO_RSTATE="$T/rstate" \
    ASB_LTPO_DISPLAY_DUMP="$T/display" MODDIR="$T/mod" PATH="$T/bin:$PATH" \
    sh "$W"
}
run_case normal || fail 'normal watcher exited unsuccessfully'
[ "$(cat "$T/count")" = 4 ] || fail 'normal case did not block on exactly four input events'
printf 'peak_refresh_rate=165.0\npeak_refresh_rate=60.0\npeak_refresh_rate=165.0\npeak_refresh_rate=60.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || { cat "$T/writes"; fail 'active/idle write sequence is wrong'; }
[ ! -e "$T/state/ltpo_touch.pid" ] && [ ! -e "$T/state/ltpo_touch.stop" ] && [ ! -e "$T/state/ltpo_touch.heartbeat" ] || fail 'cleanup left lifecycle files'
[ ! -e "$T/state/ltpo_video.lock" ] || fail 'touch left the video ownership lock held'
run_case guard || fail 'guard watcher exited unsuccessfully'
printf 'peak_refresh_rate=165.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || fail 'camera guard lowered the panel'
[ "$(cat "$T/count")" = 2 ] || fail 'camera guard did not return to blocking input wait'
run_case video || fail 'video watcher exited unsuccessfully'
[ ! -s "$T/writes" ] || fail 'touch watcher fought the video owner through Settings'
grep -q '^orig=60.0$' "$T/state/ltpo_video.lowered" || fail 'video restore target did not follow idle state'
grep -q '^owner=fixture$' "$T/state/ltpo_video.lowered" || fail 'video ownership metadata was damaged'
printf 'peak_refresh_rate=165.0\npeak_refresh_rate=60.0\npeak_refresh_rate=165.0\npeak_refresh_rate=60.0\n' > "$T/expect"
ASB_TEST_FRACTIONAL=0 run_case normal || fail 'fallback watcher exited unsuccessfully'
cmp -s "$T/writes" "$T/expect" || fail 'fractional-sleep fallback changed active/idle transitions'
[ ! -e "$T/state/ltpo_touch.heartbeat" ] || fail 'fallback case left heartbeat behind'

# A touch in the middle of decay returns to MAX immediately; after quiet, only unique
# advertised intermediate modes are used, then IDLE. No invented 90/120 on a flat panel.
run_case steps || fail 'stepped watcher exited unsuccessfully'
printf 'peak_refresh_rate=165.0\npeak_refresh_rate=120.0\npeak_refresh_rate=165.0\npeak_refresh_rate=120.0\npeak_refresh_rate=90.0\npeak_refresh_rate=60.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || { cat "$T/writes"; fail 'advertised stepped decay/mid-touch restore is wrong'; }
[ "$(cat "$T/count")" = 6 ] || fail 'stepped case did not use bounded event waits'
run_case flat || fail 'flat-panel watcher exited unsuccessfully'
printf 'peak_refresh_rate=165.0\npeak_refresh_rate=60.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || fail 'flat panel received an unadvertised intermediate mode'
run_case stepsvideo || fail 'stepped video watcher exited unsuccessfully'
[ ! -s "$T/writes" ] || fail 'stepped decay fought the video owner through Settings'
grep -q '^orig=60.0$' "$T/state/ltpo_video.lowered" || fail 'stepped video restore target is wrong'
grep -q '^owner=fixture$' "$T/state/ltpo_video.lowered" || fail 'stepped video metadata was damaged'
run_case midguard || fail 'mid-decay guard watcher exited unsuccessfully'
printf 'peak_refresh_rate=165.0\npeak_refresh_rate=120.0\npeak_refresh_rate=165.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || fail 'camera starting mid-decay did not restore MAX'

# A broken input command is not inactivity and cannot cause a tight idle retry loop.
run_case inputerr && fail 'active input failure returned success'
printf 'peak_refresh_rate=165.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || fail 'active input failure caused a false idle write'
run_case idleerr && fail 'idle input failure returned success'
printf 'peak_refresh_rate=165.0\npeak_refresh_rate=60.0\npeak_refresh_rate=165.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || fail 'idle input failure did not restore MAX exactly once'
[ "$(cat "$T/count")" = 2 ] || fail 'idle input failure caused a retry loop'
[ ! -e "$T/state/ltpo_touch.pid" ] && [ ! -e "$T/state/ltpo_touch.stop" ] && [ ! -e "$T/state/ltpo_touch.heartbeat" ] || fail 'input-error cleanup left lifecycle files'

# Preflight refuses to claim ownership when quiet timeouts are unavailable.
mkdir -p "$T/no-timeout"
for _cmd in grep tail cut tr mkdir rm; do cp "$(command -v "$_cmd")" "$T/no-timeout/$_cmd"; done
: > "$T/current"; : > "$T/writes"; : > "$T/count"
ASB_TEST_MODE=normal ASB_TEST_COUNT="$T/count" ASB_TEST_CURRENT="$T/current" \
  ASB_TEST_WRITES="$T/writes" ASB_LTPO_TOUCH_DEVICE="$T/event0" \
  ASB_LTPO_STATE_DIR="$T/state" ASB_LTPO_RSTATE="$T/rstate" \
  ASB_LTPO_DISPLAY_DUMP="$T/display" MODDIR="$T/mod" PATH="$T/no-timeout" \
  /bin/sh "$W" && fail 'watcher started without timeout'
[ ! -s "$T/writes" ] || fail 'missing timeout caused a Settings write'
echo "PASS LTPO touch runtime: advertised steps, instant touch restore, guards, ownership and fatal-input handling"
)

t_ltpo_idle_speed_dev63() (
# dev63: user-visible idle-drop presets drive the existing event wait, never a synthetic
# Android 1 Hz mode. Different advertised mode ladders and legacy configs stay valid.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/runtime/asb_ltpo_touch.sh"
fail() { echo "FAIL LTPO idle speed dev63: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/bin" "$T/mod/config" "$T/mod/runtime" "$T/state"
cp "$ROOT/runtime/asb_ltpo_lock.sh" "$T/mod/runtime/"
: > "$T/event0"
cat > "$T/bin/getevent" <<'SH'
#!/bin/sh
n=0; [ ! -f "$ASB_TEST_COUNT" ] || n="$(cat "$ASB_TEST_COUNT")"
n=$((n + 1)); printf '%s\n' "$n" > "$ASB_TEST_COUNT"
case "${ASB_TEST_KIND:-flat}:$n" in
  flat:1|touch:1|touch:3|steps:1|steps:2|steps:3) exit 42 ;;
  touch:2) exit 0 ;;
  flat:2|touch:4|steps:4) : > "$ASB_LTPO_STATE_DIR/ltpo_touch.stop"; exit 1 ;;
esac
exit 1
SH
cat > "$T/bin/timeout" <<'SH'
#!/bin/sh
printf '%s\n' "$1" >> "$ASB_TEST_TIMEOUTS"
shift
"$@"; rc=$?
[ "$rc" != 42 ] || exit 124
exit "$rc"
SH
cat > "$T/bin/settings" <<'SH'
#!/bin/sh
if [ "$1" = get ]; then cat "$ASB_TEST_CURRENT" 2>/dev/null || echo null; exit 0; fi
if [ "$1" = put ]; then
  printf '%s\n' "$4" > "$ASB_TEST_CURRENT"
  printf '%s=%s\n' "$3" "$4" >> "$ASB_TEST_WRITES"
fi
SH
cat > "$T/bin/sleep" <<'SH'
#!/bin/sh
exit 0
SH
chmod 0755 "$T/bin/"*
run_case() {
  kind="$1"; preset="$2"; legacy="$3"
  rm -rf "$T/state"; mkdir -p "$T/state"
  : > "$T/current"; : > "$T/writes"; : > "$T/count"; : > "$T/timeouts"; : > "$T/rstate"
  {
    echo 'ltpo_force=1'; echo 'ltpo_idle_rate=60'
    if [ "$legacy" = yes ]; then
      echo 'ltpo_idle_s=7'; echo 'ltpo_idle_step_s=4'
    else
      echo 'ltpo_idle_s=9'; echo 'ltpo_idle_step_s=4'; echo "ltpo_idle_speed=$preset"
    fi
  } > "$T/mod/config/governor.conf"
  if [ "$kind" = steps ]; then
    cat > "$T/display" <<'MODES'
DisplayMode{id=1, width=1440, peakRefreshRate=165.0}
DisplayMode{id=2, width=1440, peakRefreshRate=120.0}
DisplayMode{id=3, width=1440, peakRefreshRate=90.0}
DisplayMode{id=4, width=1440, peakRefreshRate=60.0}
MODES
  elif [ "$kind" = panel90 ]; then
    printf 'DisplayMode{id=1, peakRefreshRate=90.0}\nDisplayMode{id=2, peakRefreshRate=60.0}\n' > "$T/display"
    kind=flat
  else
    printf 'DisplayMode{id=1, peakRefreshRate=165.0}\nDisplayMode{id=2, peakRefreshRate=60.0}\n' > "$T/display"
  fi
  ASB_TEST_KIND="$kind" ASB_TEST_COUNT="$T/count" ASB_TEST_CURRENT="$T/current" \
    ASB_TEST_WRITES="$T/writes" ASB_TEST_TIMEOUTS="$T/timeouts" \
    ASB_LTPO_TOUCH_DEVICE="$T/event0" ASB_LTPO_STATE_DIR="$T/state" \
    ASB_LTPO_RSTATE="$T/rstate" ASB_LTPO_DISPLAY_DUMP="$T/display" \
    MODDIR="$T/mod" PATH="$T/bin:$PATH" sh "$W"
}
for spec in 'fast 1' 'balanced 2' 'gentle 5' 'invalid 2'; do
  set -- $spec
  run_case flat "$1" no || fail "flat/$1 exited unsuccessfully"
  [ "$(cat "$T/timeouts")" = "$2" ] || fail "$1 initial delay: $(cat "$T/timeouts")"
  printf 'peak_refresh_rate=165.0\npeak_refresh_rate=60.0\n' > "$T/expect"
  cmp -s "$T/writes" "$T/expect" || fail "$1 changed the advertised flat-panel sequence"
  ! grep -q '=1\.0$' "$T/writes" || fail "$1 wrote a synthetic 1 Hz Android mode"
done
run_case flat '' yes || fail 'legacy config failed'
[ "$(cat "$T/timeouts")" = 7 ] || fail "legacy delay was overridden: $(cat "$T/timeouts")"
run_case steps gentle no || fail 'stepped gentle failed'
printf '5\n3\n3\n' > "$T/expect"
cmp -s "$T/timeouts" "$T/expect" || { cat "$T/timeouts"; fail 'gentle step delays are wrong'; }
printf 'peak_refresh_rate=165.0\npeak_refresh_rate=120.0\npeak_refresh_rate=90.0\npeak_refresh_rate=60.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || fail 'gentle used an unadvertised step'
run_case touch fast no || fail 'touch restore failed'
printf '1\n1\n' > "$T/expect"
cmp -s "$T/timeouts" "$T/expect" || fail 'fast active delays are wrong'
printf 'peak_refresh_rate=165.0\npeak_refresh_rate=60.0\npeak_refresh_rate=165.0\npeak_refresh_rate=60.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || fail 'touch did not restore maximum immediately'
run_case panel90 fast no || fail '90 Hz panel failed'
printf 'peak_refresh_rate=90.0\npeak_refresh_rate=60.0\n' > "$T/expect"
cmp -s "$T/writes" "$T/expect" || fail '90 Hz panel received an unsupported mode'
# Strict writer schema and update/snapshot ownership.
mkdir -p "$T/cmod/runtime" "$T/cmod/config"
cp "$ROOT/runtime/asb_config_safe.sh" "$T/cmod/runtime/"
cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$T/cmod/config/"
for v in fast balanced gentle balanced; do
  MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set ltpo_idle_speed "$v" >/dev/null || fail "safe writer refused $v"
done
for v in stock auto 1 aggressive ''; do
  set +e; MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set ltpo_idle_speed "$v" >/dev/null 2>&1; rc=$?; set -e
  [ "$rc" -ne 0 ] || fail "safe writer accepted '$v'"
done
for f in governor.conf governor.conf.shipped; do grep -qx 'ltpo_idle_speed=balanced' "$ROOT/config/$f" || fail "$f default"; done
grep -qx 'ltpo_idle_speed|user|webui_standard|shell' "$ROOT/config/key_ownership.tsv" || fail 'ownership row'
[ "$(grep -c 'ltpo_force ltpo_idle_speed mmfeed_off' "$ROOT/common/install.sh")" = 2 ] || fail 'install carry-over/snapshot lists'
echo 'PASS LTPO idle speed dev63: fast/balanced/gentle timing, legacy fallback, advertised 165/90 ladders, instant touch restore, no synthetic 1 Hz write, safe writer and update ownership'
)

t_ltpo_lock_runtime() (
# Shared ownership lock: concurrent record editors are serialized, stale locks are
# reclaimed, and orig replacement is atomic and preserves unrelated metadata.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL LTPO ownership lock: $*" >&2; exit 1; }
L="$ROOT/runtime/asb_ltpo_lock.sh"
sh -n "$L" || fail 'helper shell syntax'
export STATE_DIR="$T/state" ASB_LTPO_LOCK_DIR="$T/state/ltpo_video.lock"
mkdir -p "$STATE_DIR"
printf 'orig=165.0\nset=60.0\nowner=fixture\n' > "$STATE_DIR/ltpo_video.lowered"
(
  . "$L"
  asb_ltpo_lock || exit 1
  asb_ltpo_set_orig "$STATE_DIR/ltpo_video.lowered" 144.0 || exit 1
  asb_ltpo_unlock
) || fail 'basic lock/edit/unlock'
grep -qx 'orig=144.0' "$STATE_DIR/ltpo_video.lowered" || fail 'restore target not replaced'
grep -qx 'owner=fixture' "$STATE_DIR/ltpo_video.lowered" || fail 'metadata not preserved'
[ ! -e "$ASB_LTPO_LOCK_DIR" ] || fail 'lock not released'
printf '0\n' > "$T/count"
# The old rm(pid)+rmdir release and separately published pid could lose updates on a
# loaded runner. Four hundred competing critical sections exercise the complete lock;
# ownership must be present atomically when the slot first appears.
grep -Fq 'ln -s "$$" "$ASB_LTPO_LOCK_DIR"' "$L" || fail 'acquisition does not publish its owner atomically'
grep -Fq 'mv "$ASB_LTPO_LOCK_DIR" "$_al_release"' "$L" || fail 'release is not an atomic whole-lock rename'
# Delay the first competing acquisition after the real mkdir/ln has succeeded but before
# the command returns. The legacy directory format is reclaimed here and loses mutual
# exclusion; an atomic owner symlink remains live and attributable throughout the delay.
REAL_MKDIR="$(command -v mkdir)"; REAL_LN="$(command -v ln)"
mkdir -p "$T/bin"
for _cmd in mkdir ln; do
  case "$_cmd" in mkdir) _real="$REAL_MKDIR" ;; ln) _real="$REAL_LN" ;; esac
  cat > "$T/bin/$_cmd" <<EOF_DELAY
#!/bin/sh
"$_real" "\$@"; _rc=\$?
for _last do :; done
if [ "\$_rc" = 0 ] && [ "\$_last" = "\$ASB_LTPO_LOCK_DIR" ] && [ -e "$T/delay.armed" ] && [ ! -e "$T/delay.once" ]; then
  : > "$T/delay.once"
  sleep 0.5
fi
exit "\$_rc"
EOF_DELAY
  chmod 0755 "$T/bin/$_cmd"
done
: > "$T/delay.armed"
PATH="$T/bin:$PATH"; export PATH
worker() (
  . "$L"
  i=0
  while [ "$i" -lt 100 ]; do
    asb_ltpo_lock || exit 1
    n="$(cat "$T/count")"
    printf '%s\n' "$((n + 1))" > "$T/count"
    asb_ltpo_unlock
    i=$((i + 1))
  done
)
worker & p1=$!
worker & p2=$!
worker & p3=$!
worker & p4=$!
wait "$p1"; wait "$p2"; wait "$p3"; wait "$p4"
[ -e "$T/delay.once" ] || fail 'delayed-publication fixture did not run'
[ "$(cat "$T/count")" = 400 ] || fail "concurrent critical sections lost updates: $(cat "$T/count")"
sh -c 'exit 0' & dead=$!
wait "$dead" 2>/dev/null || true
ln -s "$dead" "$ASB_LTPO_LOCK_DIR"
( . "$L"; asb_ltpo_lock && asb_ltpo_unlock ) || fail 'dead owner symlink lock was not reclaimed'
# A dead directory lock from the previous release remains recoverable during an update.
mkdir -p "$ASB_LTPO_LOCK_DIR"
sh -c 'exit 0' & dead=$!
wait "$dead" 2>/dev/null || true
printf '%s\n' "$dead" > "$ASB_LTPO_LOCK_DIR/pid"
( . "$L"; asb_ltpo_lock && asb_ltpo_unlock ) || fail 'legacy dead owner lock was not reclaimed'
echo 'PASS LTPO ownership lock: atomic owner publication, mutual exclusion, orig update and stale recovery'
)

t_ltpo_external_fallback_runtime() (
# If ASB's touch controller cannot initialise, the verified external writer must survive.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL LTPO external fallback: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'kill "${EPID:-0}" 2>/dev/null || true; rm -rf "$T"' EXIT
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/state" "$T/bin" \
  "$T/modules/OnePlus15-165HZ-LTPO"
cp "$ROOT/runtime/asb_ltpo_apply.sh" "$ROOT/runtime/asb_ltpo_lock.sh" "$T/mod/runtime/"
: > "$T/mod/module.prop"
printf 'ltpo_force=1\n' > "$T/mod/config/governor.conf"
printf 'DisplayMode{id=1, peakRefreshRate=165.0}\n' > "$T/display"
EXT="$T/modules/OnePlus15-165HZ-LTPO"
printf 'id=OnePlus15-165HZ-LTPO\n' > "$EXT/module.prop"
cat > "$EXT/vrrd.sh" <<'X'
#!/bin/sh
sleep 30
X
cat > "$EXT/service.sh" <<'X'
#!/bin/sh
printf 'resumed\n' > "$ASB_TEST_RESUME_MARK"
X
chmod +x "$EXT/vrrd.sh" "$EXT/service.sh"
sh "$EXT/vrrd.sh" & EPID=$!
printf '%s\n' "$EPID" > "$EXT/.vrrd.pid"
cat > "$T/bin/settings" <<'X'
#!/bin/sh
case "$1" in get) echo null ;; put|delete) exit 0 ;; esac
X
chmod +x "$T/bin/settings"
export MODDIR="$T/mod" ASB_LTPO_STATE_DIR="$T/state" \
  ASB_LTPO_MODULES_ROOT="$T/modules" ASB_LTPO_DISPLAY_DUMP="$T/display" \
  ASB_TEST_RESUME_MARK="$T/resumed" PATH="$T/bin:$PATH"
# There is deliberately no asb_ltpo_touch.sh in this module. The old order paused the
# external PID first and only then discovered that ASB had no live controller.
sh "$T/mod/runtime/asb_ltpo_apply.sh" apply
kill -0 "$EPID" 2>/dev/null || fail 'external writer was paused without a live ASB replacement'
[ ! -e "$T/state/ltpo_external.paused" ] || fail 'pause marker left without a pause'
# A marker from an earlier successful ASB handover is resumed on a later startup failure.
: > "$T/state/ltpo_external.paused"
sh "$T/mod/runtime/asb_ltpo_apply.sh" apply
i=0; while [ ! -f "$T/resumed" ] && [ "$i" -lt 20 ]; do sleep 0.05; i=$((i + 1)); done
[ -f "$T/resumed" ] || fail 'previous external pause was not resumed after watcher failure'
[ ! -e "$T/state/ltpo_external.paused" ] || fail 'resume marker was not cleared'
awk '/if _ltpo_touch_start; then/{s=NR} /_ltpo_external_pause$/{if(s && !p)p=NR} END{exit !(s && p && p>s)}' \
  "$ROOT/runtime/asb_ltpo_apply.sh" || fail 'external pause still precedes watcher readiness'
echo "PASS LTPO external fallback: no handover before watcher readiness; previous pause is resumed"
)

t_dsp_advanced_v1_runtime() (
# buildfix37: numerical evidence for the shared advanced-v1 core and the runtime mirror.
# This is host DSP validation, not an audibility, codec, analogue-output or field-power claim.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL dsp advanced-v1: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP dsp advanced-v1: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/a.c" <<'X'
#include "asb_dsp_core.h"
#include <stdio.h>
#include <string.h>
#define N 48000
#define R 48000u
static float in[N], out[N], ref[N];
static int16_t si[N], so[N];
static void cfg(asb_core_t *c, int enabled, int gain, int ceil, int soft) {
    memset(c,0,sizeof(*c));
    asb_core_configure_ex(c,enabled,gain,ceil,0,60,-2400,1,R,1,soft,300);
    asb_core_set_rumble(c,0,R); asb_core_set_bass(c,0,R); asb_core_set_voice(c,0,R);
    asb_core_set_clarity(c,0,R); asb_core_set_width(c,0,R);
    asb_core_set_advanced(c,0,0,0,R);
    for(int b=0;b<ASB_EQ_BANDS;b++) asb_core_set_eq(c,b,b==0?100:(b==1?1000:8000),100,0,R);
    asb_core_reset(c);
}
static void sine(float hz,float amp,int n) {
    for(int i=0;i<n;i++) in[i]=amp*sinf(2.0f*3.14159265358979323846f*hz*(float)i/(float)R);
}
static double rms(const float *x,int n) { double s=0;for(int i=n/2;i<n;i++)s+=(double)x[i]*x[i];return sqrt(s/(n/2)); }
static float response(float hz,int dc,int gain_mb) {
    asb_core_t a,b; sine(hz,0.005f,N);
    cfg(&a,1,1,-100,0);cfg(&b,1,1,-100,0);
    asb_core_set_advanced(&b,0,0,dc,R);asb_core_set_eq(&b,0,1000,100,gain_mb,R);
    asb_core_process_f32(&a,in,ref,N,0);asb_core_process_f32(&b,in,out,N,0);
    return (float)(20.0*log10(rms(out,N)/rms(ref,N)));
}
static float peak(const float *x,int n) { float p=0;for(int i=0;i<n;i++)if(fabsf(x[i])>p)p=fabsf(x[i]);return p; }
int main(void) {
    int bad=0;asb_core_t a,b;
    /* Disabled processing remains bit-exact even with every advanced stage requested. */
    sine(997,0.2f,2048);for(int i=0;i<2048;i++)si[i]=(int16_t)(in[i]*30000.0f);
    cfg(&a,0,0,-100,0);asb_core_set_advanced(&a,1,5,1,R);asb_core_set_eq(&a,0,1000,100,600,R);
    asb_core_process_f32(&a,in,out,2048,0);asb_core_process_s16(&a,si,so,2048,0);
    if(memcmp(in,out,2048*sizeof(float))||memcmp(si,so,2048*sizeof(int16_t))){puts("FAIL advanced bypass");bad++;}
    /* Zero-gain bands do not enter the chain and are bit-identical to no PEQ. */
    cfg(&a,1,100,-100,0);cfg(&b,1,100,-100,0);
    for(int j=0;j<3;j++)asb_core_set_eq(&b,j,100+j*1000,100,0,R);
    asb_core_process_f32(&a,in,ref,2048,0);asb_core_process_f32(&b,in,out,2048,0);
    if(b.eq_mask||memcmp(ref,out,2048*sizeof(float))){puts("FAIL zero PEQ");bad++;}
    /* A 5 ms request is exactly 240 frames at 48 kHz, with deterministic zero priming. */
    cfg(&a,1,100,-100,0);asb_core_set_advanced(&a,0,5,0,R);asb_core_process_f32(&a,in,out,2048,0);
    if(a.la_frames!=240||a.la_fallback){puts("FAIL look-ahead configuration");bad++;}
    for(int i=0;i<2048;i++){
        float want=i<240?0.0f:in[i-240]*a.gain;
        if(memcmp(&out[i],&want,sizeof(float))){printf("FAIL exact delay at %d\n",i);bad++;break;}
    }
    cfg(&a,1,100,-100,0);asb_core_set_advanced(&a,0,0,0,R);asb_core_process_f32(&a,in,out,2048,0);
    for(int i=0;i<2048;i++){float want=in[i]*a.gain;if(memcmp(&out[i],&want,sizeof(float))){puts("FAIL zero latency");bad++;break;}}
    cfg(&a,1,100,-100,0);asb_core_set_advanced(&a,0,5,0,480000u);
    if(!a.la_fallback||a.la_frames!=0){puts("FAIL fixed-ring fallback");bad++;}
    asb_core_process_f32(&a,in,out,2048,0);
    for(int i=0;i<2048;i++){float want=in[i]*a.gain;if(memcmp(&out[i],&want,sizeof(float))){puts("FAIL fallback added latency");bad++;break;}}
    /* fs/4 sampled at 45 degrees: reconstructed peaks exceed every sampled peak. */
    cfg(&a,1,1,-30,0);asb_core_set_advanced(&a,1,0,0,R);
    for(int i=0;i<4096;i++)in[i]=0.5f*sinf(2.0f*3.14159265358979323846f*12000.0f*(float)i/(float)R+0.7853981634f);
    float sp=peak(in,4096);asb_core_process_f32(&a,in,out,4096,0);
    printf("true_peak sample=%.6f reconstructed=%.6f\n",sp,a.max_detected_peak);
    if(a.max_detected_peak<sp*1.15f){puts("FAIL inter-sample detection");bad++;}
    /* Peaking direction and centre frequency, plus DC rejection and passband. */
    float boost=response(1000,0,600),cut=response(1000,0,-600),off=response(100,0,600);
    float dcdc=response(5,1,0),dchi=response(1000,1,0);
    printf("peq boost=%.3f cut=%.3f off100=%.3f dc5=%.3f dc1k=%.3f\n",boost,cut,off,dcdc,dchi);
    if(boost<5.8f||boost>6.2f||cut<-6.2f||cut>-5.8f||fabsf(off)>1.5f){puts("FAIL PEQ response");bad++;}
    if(dcdc>-15.0f||fabsf(dchi)>0.15f){puts("FAIL DC protection response");bad++;}
    for(int i=0;i<N;i++)in[i]=0.1f;
    cfg(&a,1,1,-100,0);asb_core_set_advanced(&a,0,0,1,R);asb_core_process_f32(&a,in,out,N,0);
    if(fabsf(out[N-1])>0.0002f){printf("FAIL constant DC tail %.7f\n",out[N-1]);bad++;}
    /* Final sample ceiling and diagnostics on both PCM formats. */
    sine(1000,0.9f,N);for(int i=0;i<N;i++)si[i]=(int16_t)(in[i]*32767.0f);
    cfg(&a,1,3000,-100,0);asb_core_set_advanced(&a,1,0,1,R);asb_core_process_f32(&a,in,out,N,0);
    float lim=asb_core_mb_to_lin(-100);
    if(peak(out,N)>lim+0.0002f||a.frames!=N||!a.limited_frames||a.max_detected_peak<=lim){puts("FAIL f32 ceiling/counters");bad++;}
    cfg(&a,1,3000,-100,0);asb_core_set_advanced(&a,1,0,1,R);asb_core_process_s16(&a,si,so,N,0);
    int sl=(int)lrintf(lim*32767.0f)+1;
    for(int i=0;i<N;i++)if(so[i]>sl||so[i]<-sl){puts("FAIL s16 ceiling");bad++;break;}
    if(a.frames!=N||!a.limited_frames){puts("FAIL s16 counters");bad++;}
    /* ACCUMULATE adds, including the shared softclip/advanced final path. */
    for(int i=0;i<2048;i++){in[i]=0.001f;out[i]=0.01f;si[i]=1000;so[i]=1000;}
    cfg(&a,1,100,-100,0);asb_core_process_f32(&a,in,out,2048,1);asb_core_process_s16(&a,si,so,2048,1);
    for(int i=0;i<2048;i++){
        float wf=0.01f+0.001f*a.gain;
        int32_t q=(int32_t)lrintf(((float)si[i]/32768.0f)*a.gain*32767.0f)+1000;
        if(memcmp(&out[i],&wf,sizeof(float))||so[i]!=q){puts("FAIL accumulate");bad++;break;}
    }
    /* Softclip also honours look-ahead/counters; RESET never leaks primed old audio. */
    sine(1000,0.1f,2048);cfg(&a,1,600,-100,1);asb_core_set_advanced(&a,1,5,0,R);asb_core_process_f32(&a,in,out,2048,0);
    if(a.frames!=2048||a.la_frames!=240||peak(out,240)!=0.0f||peak(out+240,2048-240)==0.0f){puts("FAIL softclip advanced path");bad++;}
    asb_core_reset(&a);for(int i=0;i<2048;i++)in[i]=0;asb_core_process_f32(&a,in,out,2048,0);
    if(peak(out,2048)!=0.0f||a.frames!=2048){puts("FAIL look-ahead reset");bad++;}
    for(int i=0;i<2048;i++){si[i]=0;so[i]=1000;}asb_core_process_s16(&a,si,so,2048,1);
    for(int i=0;i<2048;i++)if(so[i]!=1000){puts("FAIL softclip s16 accumulate");bad++;break;}
    if(bad)return 1;
    puts("ADVANCED_DSP_HOST_TEST_PASS");return 0;
}
X
_san=""
printf 'int main(void){return 0;}\n' > "$T/probe.c"
if "$CC" -fsanitize=address,undefined "$T/probe.c" -o "$T/probe" >/dev/null 2>&1 && "$T/probe" >/dev/null 2>&1; then _san="-fsanitize=address,undefined -fno-sanitize-recover=all"; fi
# shellcheck disable=SC2086
"$CC" -std=c99 -O1 -g -Wall -Wextra -Werror $_san -I"$ROOT/src/DSP_AIDL" "$T/a.c" -lm -o "$T/a"
"$T/a" || fail 'advanced numerical core fixture'
# Mirror must derive advanced values from config, select only the active output's PEQ,
# convert UI units, mirror both namespaces and wake the existing one-shot attacher.
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/bin"
cp "$ROOT/runtime/asb_audio_apply.sh" "$ROOT/runtime/asb_dsp_thermal.sh" "$ROOT/runtime/asb_dsp_live.sh" "$T/mod/runtime/"
cat > "$T/mod/config/governor.conf" <<'X'
dsp_loudness=5
dsp_bass=0
dsp_voice=0
dsp_width=0
dsp_headroom=15
dsp_true_peak=0
dsp_lookahead=10
dsp_dc_protect=0
dsp_eq_target=bt
dsp_eq_speaker_b0_f=100
dsp_eq_speaker_b0_q=10
dsp_eq_speaker_b0_g=0
dsp_eq_bt_b0_f=125
dsp_eq_bt_b0_q=14
dsp_eq_bt_b0_g=-25
dsp_eq_bt_b1_f=1000
dsp_eq_bt_b1_q=10
dsp_eq_bt_b1_g=0
dsp_eq_bt_b2_f=8000
dsp_eq_bt_b2_q=10
dsp_eq_bt_b2_g=0
X
PROPS="$T/props"; export PROPS; printf 'persist.asb.dsp.route=bt\n' > "$PROPS"
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
grep -m1 "^$1=" "$PROPS" 2>/dev/null | cut -d= -f2-
X
cat > "$T/bin/resetprop" <<'X'
#!/bin/sh
[ "$1" = "-n" ] && shift
grep -v "^$1=" "$PROPS" > "$PROPS.t" 2>/dev/null || true
printf '%s=%s\n' "$1" "$2" >> "$PROPS.t"; mv "$PROPS.t" "$PROPS"
X
cp "$T/bin/resetprop" "$T/bin/setprop"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$ASB_TEST_PKILL"\n' > "$T/bin/pkill"
chmod 755 "$T/bin"/*
ASB_TEST_PKILL="$T/pkill"; export ASB_TEST_PKILL; : > "$ASB_TEST_PKILL"
MODDIR="$T/mod" PATH="$T/bin:$PATH" sh "$T/mod/runtime/asb_audio_apply.sh" mirror >/dev/null 2>&1
for kv in persist.asb.dsp.true_peak=0 persist.vendor.asb.dsp.true_peak=0 persist.vendor.asb.dsp.lookahead_ms=10 persist.vendor.asb.dsp.dc_protect=0 persist.vendor.asb.dsp.eq_b0_f=125 persist.vendor.asb.dsp.eq_b0_q_x100=140 persist.vendor.asb.dsp.eq_b0_gain_mb=-250; do
  grep -qx "$kv" "$PROPS" || fail "runtime mirror missing $kv"
done
grep -q -- '-USR1' "$ASB_TEST_PKILL" || fail 'advanced mirror did not wake attacher'
grep -q 'dsp_advanced_v1=true_peak4x_lookahead_peq3_dc_diag' "$ROOT/tools/asb_diag.sh" || fail 'diagnostic capability marker absent'
echo 'PASS dsp advanced-v1: bypass, zero PEQ, 4x inter-sample detection, exact/fallback look-ahead, DC/PEQ responses, float/PCM16 ceiling, accumulate, counters/reset and route-aware mirror'
)

t_dsp_tone_filters_runtime() (
# fix238: Clarity and the fourth-order sub-bass filter run in the same core for AIDL,
# legacy, float and PCM16. The host test measures their responses, bit-exact bypass and
# final sample ceiling; the runtime fixture checks live mirroring and attacher wake-up.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL dsp tone filters: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP dsp tone filters: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
grep -q 'asb_core_set_clarity(&mCore, clarity, (uint32_t)rate);' "$ROOT/src/DSP_AIDL/asb_effect_aidl.cpp" || fail 'AIDL clarity not applied'
grep -q 'asb_core_set_rumble(&mCore, rumble, (uint32_t)rate);' "$ROOT/src/DSP_AIDL/asb_effect_aidl.cpp" || fail 'AIDL rumble not applied'
grep -q 'asb_core_set_clarity(&c->core, asb_dsp_prop("clarity", 0), rate);' "$ROOT/src/DSP/asb_dsp.c" || fail 'legacy clarity not applied'
grep -q 'asb_core_set_rumble(&c->core, asb_dsp_prop("rumble_hz", 0), rate);' "$ROOT/src/DSP/asb_dsp.c" || fail 'legacy rumble not applied'
grep -q '__system_property_get("persist.asb.dsp.clarity", j);' "$ROOT/src/DSP_AIDL/asb_dsp_attach.cpp" || fail 'clarity does not wake the attacher'
grep -q '__system_property_get("persist.asb.dsp.rumble_hz", r);' "$ROOT/src/DSP_AIDL/asb_dsp_attach.cpp" || fail 'rumble does not wake the attacher'
grep -q '" clarity=" " rumble_hz="' "$ROOT/src/build_ndk_release.sh" || fail 'AIDL freshness gate lacks tone filters'
cat > "$T/t.c" <<'X'
#include "asb_dsp_core.h"
#include <stdio.h>
#include <string.h>
#define N 48000
#define R 48000u
static float in[N], out[N], ref[N];
static int16_t sin16[N], sout16[N], sref16[N];
static void cfg(asb_core_t *c, int enabled, int gain, int clarity, int rumble) {
    memset(c, 0, sizeof(*c));
    asb_core_configure_ex(c, enabled, gain, -100, 0, 60, -2400, 1, R, 1, 0, 300);
    asb_core_set_bass(c, 0, R); asb_core_set_voice(c, 0, R);
    asb_core_set_width(c, 0, R); asb_core_set_clarity(c, clarity, R);
    asb_core_set_rumble(c, rumble, R); asb_core_reset(c);
}
static void sine(float hz, float amp) {
    for (int i=0;i<N;i++) in[i]=amp*sinf(2.0f*3.14159265358979323846f*hz*(float)i/(float)R);
}
static double rms(const float *x) { double s=0; for(int i=N/2;i<N;i++) s+=(double)x[i]*x[i]; return sqrt(s/(N/2)); }
static float response(int pcm, float hz, int clarity, int rumble) {
    asb_core_t a,b; sine(hz,0.005f);
    cfg(&a,1,1,0,0); cfg(&b,1,1,clarity,rumble);
    if (!pcm) {
        asb_core_process_f32(&a,in,ref,N,0); asb_core_process_f32(&b,in,out,N,0);
        return (float)(20.0*log10(rms(out)/rms(ref)));
    }
    for(int i=0;i<N;i++) sin16[i]=(int16_t)(in[i]*32768.0f);
    asb_core_process_s16(&a,sin16,sref16,N,0); asb_core_process_s16(&b,sin16,sout16,N,0);
    for(int i=0;i<N;i++){ref[i]=(float)sref16[i]/32768.0f;out[i]=(float)sout16[i]/32768.0f;}
    return (float)(20.0*log10(rms(out)/rms(ref)));
}
int main(void) {
    int bad=0; asb_core_t a;
    for(int pcm=0;pcm<2;pcm++) {
        float c=response(pcm,10000.0f,8,0), lo=response(pcm,20.0f,0,50), hi=response(pcm,1000.0f,0,50);
        printf("pcm=%d clarity10k=%.2fdB rumble20Hz=%.2fdB rumble1k=%.2fdB\n",pcm,c,lo,hi);
        if(c<3.0f||c>3.7f){puts("FAIL clarity response");bad++;}
        if(lo>-15.0f){puts("FAIL sub-bass attenuation");bad++;}
        if(hi<-0.3f||hi>0.3f){puts("FAIL high-pass passband");bad++;}
    }
    sine(1000.0f,0.2f); for(int i=0;i<N;i++) sin16[i]=(int16_t)(in[i]*30000.0f);
    cfg(&a,0,0,8,70); asb_core_process_f32(&a,in,out,2048,0); asb_core_process_s16(&a,sin16,sout16,2048,0);
    if(memcmp(in,out,2048*sizeof(float))||memcmp(sin16,sout16,2048*sizeof(int16_t))){puts("FAIL bypass not bit-exact");bad++;}
    cfg(&a,1,2500,8,70); asb_core_process_f32(&a,in,out,N,0);
    float peak=0;for(int i=0;i<N;i++)if(fabsf(out[i])>peak)peak=fabsf(out[i]);
    if(peak>asb_core_mb_to_lin(-100)+0.0002f){printf("FAIL sample ceiling %.6f\n",peak);bad++;}
    cfg(&a,1,1,99,99); if(!a.clarity_on||a.rumble_on){puts("FAIL effect clamp/validation");bad++;}
    if(bad)return 1;
    puts("NEW_DSP_HOST_TEST_PASS"); return 0;
}
X
"$CC" -std=c99 -O2 -Wall -Wextra -I"$ROOT/src/DSP_AIDL" "$T/t.c" -lm -o "$T/t"
"$T/t" || fail 'host DSP response/bypass/ceiling test'
# Runtime mirror: both property namespaces receive both controls and one USR1 wake.
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/bin"
cp "$ROOT/runtime/asb_audio_apply.sh" "$ROOT/runtime/asb_dsp_thermal.sh" "$ROOT/runtime/asb_dsp_live.sh" "$T/mod/runtime/"
printf 'dsp_loudness=5\ndsp_bass=0\ndsp_voice=0\ndsp_width=0\ndsp_headroom=15\ndsp_clarity=6\ndsp_rumble=50\n' > "$T/mod/config/governor.conf"
PROPS="$T/props"; export PROPS; : > "$PROPS"
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
grep -m1 "^$1=" "$PROPS" 2>/dev/null | cut -d= -f2-
X
cat > "$T/bin/resetprop" <<'X'
#!/bin/sh
[ "$1" = "-n" ] && shift
grep -v "^$1=" "$PROPS" > "$PROPS.t" 2>/dev/null || true
printf '%s=%s\n' "$1" "$2" >> "$PROPS.t"; mv "$PROPS.t" "$PROPS"
X
cp "$T/bin/resetprop" "$T/bin/setprop"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$ASB_TEST_PKILL"\n' > "$T/bin/pkill"
chmod 755 "$T/bin"/*
ASB_TEST_PKILL="$T/pkill"; export ASB_TEST_PKILL; : > "$ASB_TEST_PKILL"
MODDIR="$T/mod" PATH="$T/bin:$PATH" sh "$T/mod/runtime/asb_audio_apply.sh" mirror >/dev/null 2>&1
for kv in persist.asb.dsp.clarity=6 persist.vendor.asb.dsp.clarity=6 persist.asb.dsp.rumble_hz=50 persist.vendor.asb.dsp.rumble_hz=50; do
  grep -qx "$kv" "$PROPS" || fail "mirror missing $kv"
done
grep -q -- '-USR1' "$ASB_TEST_PKILL" || fail 'tone edit did not wake the attacher'
# V66 test31 field fix: the WebUI (no argument), "dsp" and boot ("boot") never run mirror, and
# clarity/rumble used to be published only there - field diags read both back empty.
for mode in '' dsp boot; do
  : > "$PROPS"; : > "$ASB_TEST_PKILL"
  MODDIR="$T/mod" PATH="$T/bin:$PATH" sh "$T/mod/runtime/asb_audio_apply.sh" $mode >/dev/null 2>&1
  for kv in persist.asb.dsp.clarity=6 persist.vendor.asb.dsp.clarity=6 persist.asb.dsp.rumble_hz=50 persist.vendor.asb.dsp.rumble_hz=50; do
    grep -qx "$kv" "$PROPS" || fail "mode '${mode:-default}' missing $kv"
  done
done
# Off and out of range publish 0, never a stale value.
printf 'dsp_loudness=5\ndsp_clarity=off\ndsp_rumble=40\n' > "$T/mod/config/governor.conf"
printf 'persist.asb.dsp.clarity=6\npersist.asb.dsp.rumble_hz=50\n' > "$PROPS"
MODDIR="$T/mod" PATH="$T/bin:$PATH" sh "$T/mod/runtime/asb_audio_apply.sh" dsp >/dev/null 2>&1
grep -qx 'persist.asb.dsp.clarity=0' "$PROPS" && grep -qx 'persist.asb.dsp.rumble_hz=0' "$PROPS" || fail 'off/out-of-range tone filters were not reset to 0'
echo 'PASS dsp tone filters: float/PCM16 responses, bypass, sample ceiling, published in every apply mode, live wake'
)

t_wakelock_manual_runtime() (
# fix276: explicit per-package WAKE_LOCK freeze is evidence-ranked, user-only, read-back
# verified, persistent across ROM resets and exactly reversible (package AND uid modes).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock manual: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
printf 'wakelock_action=0\nwakelock_fitness=protect\n' > "$T/mod/config/governor.conf"
cat > "$T/bin/pm" <<'S'
#!/bin/sh
echo "pm $*" >> "${AM_LOG:-/dev/null}"
cat <<'L'
package:com.example.sync uid:10700
package:org.thoughtcrime.securesms uid:10291
package:com.example.notes uid:10701
L
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
case "$1" in
  batterystats) if [ -n "${BS_FILE:-}" ]; then cat "$BS_FILE" 2>/dev/null; else cat <<'B'
  Wake lock u0a700 SyncLoop: 1h 2m 0s 1ms (40 times) realtime
  Wake lock u0a291 WebSocket: 29s 1ms (8 times) realtime
B
  fi
  ;;
  power) : ;;
esac
S
cat > "$T/bin/appops" <<'S'
#!/bin/sh
echo "appops $*" >> "$AM_LOG"
case "$1" in
  get) u="$(sed -n "s/^uid $2 $3 //p" "$OPS" 2>/dev/null | tail -1)"
       m="$(sed -n "s/^$2 $3 //p" "$OPS" 2>/dev/null | tail -1)"
       [ -n "$u" ] && echo "Uid mode: $3: $u"
       if [ -n "$m" ]; then echo "$3: $m; time=+1m"; elif [ -z "$u" ]; then echo "No operations."; fi ;;
  set) [ "${OPS_REFUSE:-0}" = 1 ] && exit 0
       if [ "$2" = --uid ]; then echo "uid $3 $4 $5" >> "$OPS"; else echo "$2 $3 $4" >> "$OPS"; fi ;;
esac
S
chmod +x "$T/bin/"*
: > "$T/ops"; : > "$T/am.log"
run() { OPS="$T/ops" AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" "$@"; }
out="$(run sh "$SRC" manual-status)"
printf '%s\n' "$out" | grep -x 'scan=ok' >/dev/null || f "scan failed: $out"
printf '%s\n' "$out" | grep -x 'row|com.example.sync|3720|0|0|default|0|3720' >/dev/null || f "candidate/rank state wrong: $out"
# fix287: every other user app is offered for an explicit choice, without an AppOps read each.
printf '%s\n' "$out" | grep -x 'app|com.example.notes' >/dev/null && printf '%s\n' "$out" | grep -x 'app|org.thoughtcrime.securesms' >/dev/null \
  || f "other user apps not offered: $out"
printf '%s\n' "$out" | grep -x 'app|com.example.sync' >/dev/null && f 'a ranked app was listed twice'
[ "$(grep -c 'appops get' "$T/am.log")" -le 2 ] || f "AppOps read for every listed app: $(grep -c 'appops get' "$T/am.log")"
# fix287: a 7-day history survives Android's counter reset (a charge, a restart) and a night on
# the charger, where batterystats counts nothing; older entries fall out of the window.
printf '  Wake lock u0a700 SyncLoop: 10m 0s 1ms (4 times) realtime\n' > "$T/bs"
out="$(BS_FILE="$T/bs" run sh "$SRC" manual-status)"
printf '%s\n' "$out" | grep -x 'row|com.example.sync|600|0|0|default|0|4320' >/dev/null || f "reset counter not added to the history: $out"
: > "$T/bs"
out="$(BS_FILE="$T/bs" run sh "$SRC" manual-status)"
printf '%s\n' "$out" | grep -x 'row|com.example.sync|0|0|0|default|0|4320' >/dev/null || f "history lost after a charge: $out"
printf '%s\n' "$out" | grep -x 'scan=ok' >/dev/null || f "an empty batterystats window is not a failed scan: $out"
awk -F'|' -v OFS='|' '{ $1 = $1 - 8 * 86400; print }' "$T/d/wakelock_hist" > "$T/h.old" && mv "$T/h.old" "$T/d/wakelock_hist"
out="$(BS_FILE="$T/bs" run sh "$SRC" manual-status)"
printf '%s\n' "$out" | grep '^row|com.example.sync|' >/dev/null && f "an 8-day-old hold still ranked: $out"
printf '%s\n' "$out" | grep -x 'app|com.example.sync' >/dev/null || f "an app that fell out of the window is not offered: $out"
printf '  Wake lock u0a700 SyncLoop: 15m 0s 1ms (4 times) realtime\n' > "$T/bs"
BS_FILE="$T/bs" run sh "$SRC" >/dev/null 2>&1
grep -q '|com.example.sync|900$' "$T/d/wakelock_hist" || f "the hourly pass does not add to the history: $(cat "$T/d/wakelock_hist" 2>/dev/null)"
rm -f "$T/d/wakelock_hist" "$T/d/wakelock_hist_base"; : > "$T/am.log"
printf '%s\n' "$out" | grep '^row|org.thoughtcrime.securesms' >/dev/null && f "29-second row should be below the ranking floor: $out"
grep -q 'appops set' "$T/am.log" && f 'read-only status changed AppOps'
# A protected class remains manually selectable only by explicit command, and is labelled.
out="$(run sh "$SRC" manual-set org.thoughtcrime.securesms ignore)"
printf '%s\n' "$out" | grep -x 'result=limited' >/dev/null || f "explicit protected-class choice refused: $out"
grep -qx 'org.thoughtcrime.securesms|default|default' "$T/d/wakelock_manual" || f 'original defaults not recorded'
out="$(run sh "$SRC" manual-status)"
printf '%s\n' "$out" | grep 'row|org.thoughtcrime.securesms|0|0|1|ignore|1' >/dev/null || f "selected protected row absent: $out"
# Original non-default modes survive a later OPlus-style reset and reapply.
run sh "$SRC" manual-set org.thoughtcrime.securesms restore >/dev/null
printf 'com.example.sync WAKE_LOCK allow\nuid com.example.sync WAKE_LOCK allow\n' > "$T/ops"
out="$(run sh "$SRC" manual-set com.example.sync ignore)"
printf '%s\n' "$out" | grep -x 'result=limited' >/dev/null || f "non-default limit failed: $out"
grep -qx 'com.example.sync|allow|allow' "$T/d/wakelock_manual" || f 'package/uid originals not recorded'
printf 'com.example.sync WAKE_LOCK default\nuid com.example.sync WAKE_LOCK default\n' > "$T/ops"
run sh "$SRC" manual-reapply >/dev/null
grep -q 'com.example.sync WAKE_LOCK ignore' "$T/ops" || f 'package limit not reapplied'
grep -q 'uid com.example.sync WAKE_LOCK ignore' "$T/ops" || f 'uid limit not reapplied'
grep -qx 'com.example.sync|allow|allow' "$T/d/wakelock_manual" || f 'reapply overwrote originals'
out="$(run sh "$SRC" manual-set com.example.sync restore)"
printf '%s\n' "$out" | grep -x 'result=restored' >/dev/null || f "restore failed: $out"
grep -q '^com.example.sync WAKE_LOCK allow' "$T/ops" || f 'package original not restored'
grep -q '^uid com.example.sync WAKE_LOCK allow' "$T/ops" || f 'uid original not restored'
[ ! -s "$T/d/wakelock_manual" ] || f 'restored entry retained'
# External ignore is not adopted and can never be undone by this ledger.
printf 'com.example.notes WAKE_LOCK ignore\n' > "$T/ops"
out="$(run sh "$SRC" manual-set com.example.notes ignore)"
printf '%s\n' "$out" | grep -x 'result=external_ignore' >/dev/null || f "external ignore reported as a failure: $out"
grep -q '^com.example.notes|' "$T/d/wakelock_manual" 2>/dev/null && f 'external ignore adopted'
# fix277: an uninstalled package is dropped instead of leaving a Restore that can never succeed,
# and one reapply pass lists packages once instead of once per entry.
printf 'com.example.gone|allow|default\ncom.example.sync|default|default\norg.thoughtcrime.securesms|default|default\n' > "$T/d/wakelock_manual"
: > "$T/ops"; : > "$T/am.log"
run sh "$SRC" manual-reapply >/dev/null
[ "$(grep -c '^pm list packages -3' "$T/am.log")" = 1 ] || f "reapply listed packages per entry: $(cat "$T/am.log")"
grep -q 'com.example.gone' "$T/am.log" && f 'reapply touched an uninstalled package'
grep -q '^com.example.gone|' "$T/d/wakelock_manual" && f 'uninstalled entry kept by reapply'
grep -q '^com.example.sync|default|default$' "$T/d/wakelock_manual" || f 'reapply dropped an installed entry'
grep -q 'com.example.sync WAKE_LOCK ignore' "$T/ops" || f 'installed entry not reapplied'
printf 'com.example.gone|allow|default\n' >> "$T/d/wakelock_manual"
out="$(run sh "$SRC" manual-set com.example.gone restore)"
printf '%s\n' "$out" | grep -x 'result=uninstalled' >/dev/null || f "uninstalled restore not resolved: $out"
grep -q '^com.example.gone|' "$T/d/wakelock_manual" && f 'uninstalled entry kept by restore'
: > "$T/d/wakelock_manual"; : > "$T/ops"
# Malformed/system targets and refused writes never leave a partial restriction.
run sh "$SRC" manual-set 'bad;name' ignore >/dev/null && f 'malformed package accepted'
run sh "$SRC" manual-set android ignore >/dev/null && f 'non-user package accepted'
printf 'com.example.notes WAKE_LOCK allow\n' > "$T/ops"
out="$(OPS_REFUSE=1; export OPS_REFUSE; run sh "$SRC" manual-set com.example.notes ignore)"
printf '%s\n' "$out" | grep -x 'result=not_enforced' >/dev/null || f "refusal not reported: $out"
grep -q '^com.example.notes|' "$T/d/wakelock_manual" 2>/dev/null && f 'refused write recorded'
grep -q 'asb_wakelock_watch.sh" manual-reapply' "$ROOT/service.sh" || f 'existing boot pass lacks manual reapply'
grep -q 'wakelock_manual' "$ROOT/uninstall.sh" || f 'uninstall lacks exact manual restore'
grep -q 'wlManualOpen' "$ROOT/webroot/index.html" || f 'Battery WebUI has no manual manager'
[ "$fail" = 0 ] && echo 'PASS wakelock manual: user-only ranked candidates, confirmed AppOps, boot persistence and exact restore'
exit "$fail"
)

t_wakelock_service_runtime() (
# fix319: service-level control is component disabling, never package/process freezing.
# Exercise the real runtime with Android-like stateful pm/dumpsys fixtures, including exact
# default/enabled restore, refusal rollback, external-state ownership and uninstall cleanup.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock service: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
printf 'wakelock_action=0\n' > "$T/mod/config/governor.conf"
cat > "$T/bin/pm" <<'S'
#!/bin/sh
echo "pm $*" >> "$PM_LOG"
if [ "$1" = list ] && [ "$2" = packages ]; then
  if [ "${3:-}" = -3 ]; then
    printf 'package:com.example.sync\npackage:com.example.notes\npackage:ru.vk.store\n'
  else
    printf 'package:com.example.sync\npackage:com.example.notes\npackage:ru.vk.store\npackage:com.android.settings\n'
  fi
  exit 0
fi
for c in "$@"; do :; done
case "$1" in disable|enable|default-state) ;; *) exit 1 ;; esac
[ "${PM_REFUSE:-0}" = 1 ] && exit 1
case "$1" in disable) s=disabled ;; enable) s=enabled ;; default-state) s=default ;; esac
awk -F'|' -v c="$c" -v s="$s" 'BEGIN{found=0} $1==c {$2=s;found=1} {print} END{if(!found) print c "|" s}' OFS='|' "$PM_STATE" > "$PM_STATE.t" && mv "$PM_STATE.t" "$PM_STATE"
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
if [ "$1 $2" = "activity services" ]; then
  while IFS= read -r c; do [ -n "$c" ] && printf '  * ServiceRecord{abc u0 %s}\n    intent={cmp=%s}\n' "$c" "$c"; done < "$RUNNING"
  exit 0
fi
if [ "$1 $2" = "activity activities" ]; then
  while IFS= read -r c; do [ -n "$c" ] && printf '  * ActivityRecord{abc u0 %s}\n    intent={cmp=%s}\n' "$c" "$c"; done < "$RUNNING_ACT"
  exit 0
fi
if [ "$1" = batterystats ]; then cat "$JOB_HISTORY"; exit 0; fi
[ "$1" = package ] || exit 0
printf 'Package [%s]\n' "$2"
cat "$DECLARED"
printf '  enabledComponents:\n'
awk -F'|' -v p="$2" '$2=="enabled" && index($1,p "/")==1 {print "    " $1}' "$PM_STATE"
printf '  disabledComponents:\n'
[ "${DUMP_HIDE_DISABLED:-0}" = 1 ] || awk -F'|' -v p="$2" '$2=="disabled" && index($1,p "/")==1 {print "    " $1}' "$PM_STATE"
printf '  Queries:\n'
S
cat > "$T/bin/appops" <<'S'
#!/bin/sh
echo "appops $*" >> "$PM_LOG"
exit 0
S
chmod +x "$T/bin/"*
: > "$T/state"; : > "$T/pm.log"; : > "$T/running"; : > "$T/running_act"; : > "$T/jobs"; : > "$T/declared"
run() { PM_STATE="$T/state" RUNNING="$T/running" RUNNING_ACT="$T/running_act" JOB_HISTORY="$T/jobs" DECLARED="$T/declared" PM_LOG="$T/pm.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" "$@"; }
a='com.example.sync/com.example.sync.SyncService'; b='com.example.sync/com.example.sync.MediaService'
printf '%s\n%s\n' "$a" "$b" > "$T/running"
out="$(run sh "$SRC" service-list com.example.sync)"
printf '%s\n' "$out" | grep -x 'scan=ok' >/dev/null || f "service scan failed: $out"
printf '%s\n' "$out" | grep -x "service|$a|0|default|1" >/dev/null || f "running default service missing: $out"
printf '%s\n' "$out" | grep -x "service|$b|0|default|1" >/dev/null || f "second running service missing: $out"
out="$(run sh "$SRC" service-set com.example.sync disable "$a")"
printf '%s\n' "$out" | grep -x 'result=disabled' >/dev/null || f "default disable failed: $out"
grep -qx "com.example.sync|$a|default" "$T/d/wakelock_services" || f 'default original not recorded'
grep -qx "$a|disabled" "$T/state" || f 'component not disabled'
: > "$T/running"
out="$(run sh "$SRC" service-list com.example.sync)"
printf '%s\n' "$out" | grep -x "service|$a|1|disabled|0" >/dev/null || f "selected stopped service cannot be restored: $out"
out="$(run sh "$SRC" service-set com.example.sync restore "$a")"
printf '%s\n' "$out" | grep -x 'result=restored' >/dev/null || f "default restore failed: $out"
grep -qx "$a|default" "$T/state" || f 'default-state not restored'
[ ! -s "$T/d/wakelock_services" ] || f 'restored service ledger entry retained'
# Explicit enabled must never be restored to default.
printf '%s|enabled\n' "$b" > "$T/state"; printf '%s\n' "$b" > "$T/running"
run sh "$SRC" service-set com.example.sync disable "$b" >/dev/null
grep -qx "com.example.sync|$b|enabled" "$T/d/wakelock_services" || f 'enabled original not recorded'
run sh "$SRC" service-set com.example.sync restore "$b" >/dev/null
grep -qx "$b|enabled" "$T/state" || f 'enabled original restored as another state'
# Externally disabled and non-running components are not adopted.
c='com.example.sync/com.example.sync.ExternalService'
printf '%s|disabled\n' "$c" >> "$T/state"
out="$(run sh "$SRC" service-set com.example.sync disable "$c")"
printf '%s\n' "$out" | grep -x 'result=external_disabled' >/dev/null || f "external disabled state adopted: $out"
grep -q "|$c|" "$T/d/wakelock_services" 2>/dev/null && f 'external component recorded'
printf '%s|default\n' "$c" > "$T/state"; : > "$T/running"
out="$(run sh "$SRC" service-set com.example.sync disable "$c")"
printf '%s\n' "$out" | grep -x 'result=not_running' >/dev/null || f "non-running default component accepted: $out"
grep -qx "$c|default" "$T/state" || f 'non-running component changed'
# Refused write and false-success read-back both roll back and never record success.
printf '%s|default\n' "$a" > "$T/state"; printf '%s\n' "$a" > "$T/running"
out="$(PM_REFUSE=1; export PM_REFUSE; run sh "$SRC" service-set com.example.sync disable "$a")"
printf '%s\n' "$out" | grep -x 'result=not_enforced' >/dev/null || f "refusal not reported: $out"
grep -q "|$a|" "$T/d/wakelock_services" 2>/dev/null && f 'refused disable recorded'
out="$(DUMP_HIDE_DISABLED=1; export DUMP_HIDE_DISABLED; run sh "$SRC" service-set com.example.sync disable "$a")"
printf '%s\n' "$out" | grep -x 'result=not_enforced' >/dev/null || f "false read-back accepted: $out"
grep -qx "$a|default" "$T/state" || f 'unconfirmed component not rolled back'
grep -q "|$a|" "$T/d/wakelock_services" 2>/dev/null && f 'unconfirmed disable recorded'
# Malformed/system requests never reach pm; uninstalled selected entries are cleaned up.
: > "$T/pm.log"
run sh "$SRC" service-set com.example.sync disable 'bad;component' >/dev/null && f 'malformed component accepted'
run sh "$SRC" service-set android disable android/.SystemService >/dev/null && f 'system package accepted'
grep -Eq 'disable.*bad;component|disable.*android' "$T/pm.log" && f 'invalid target reached pm'
printf 'com.example.gone|com.example.gone/com.example.gone.SyncService|default\n' > "$T/d/wakelock_services"
out="$(run sh "$SRC" service-set com.example.gone restore com.example.gone/com.example.gone.SyncService)"
printf '%s\n' "$out" | grep -x 'result=uninstalled' >/dev/null || f "uninstalled service not resolved: $out"
[ ! -s "$T/d/wakelock_services" ] || f 'uninstalled service ledger entry retained'
act='com.example.sync/com.example.sync.MainActivity'
job='com.example.sync/androidx.work.impl.background.systemjob.SystemJobService'
printf '%s\n' "$act" > "$T/running_act"; printf '%s\n' "$job" > "$T/running"
out="$(run sh "$SRC" component-list com.example.sync)"
printf '%s\n' "$out" | grep -x "component|activity|$act|0|default|1|running|1" >/dev/null || f "Activity discovery failed: $out"
printf '%s\n' "$out" | grep -x "component|service|$job|0|default|1|running|1" >/dev/null || f "Service discovery failed: $out"
out="$(run sh "$SRC" component-set com.example.sync disable "$act" activity)"
printf '%s\n' "$out" | grep -x 'result=disabled' >/dev/null || f "Activity disable failed: $out"
grep -qx "com.example.sync|$act|default|activity" "$T/d/wakelock_services" || f 'Activity original state/kind not recorded'
: > "$T/running_act"
out="$(run sh "$SRC" component-list com.example.sync)"
printf '%s\n' "$out" | grep -x "component|activity|$act|1|disabled|0|saved|1" >/dev/null || f "selected stopped Activity is not restorable: $out"
out="$(run sh "$SRC" component-set com.example.sync restore "$act")"
printf '%s\n' "$out" | grep -x 'result=restored' >/dev/null || f "Activity exact restore failed: $out"
grep -qx "$act|default" "$T/state" || f 'Activity default-state not restored'
! grep -Eq '^pm disable --user 0 com.example.sync$' "$T/pm.log" || f 'component operation disabled the whole package'
grep -q 'wl_component_systemjob_warning' "$ROOT/webroot/index.html" || f 'SystemJobService package-wide WorkManager warning missing'
# The component path has no process/package freezer and needs no periodic reapply worker.
sed -n '/individual service control (fix319)/,/if \[ "${1:-}" = manual-status \]/p' "$SRC" | grep -E 'force-stop|pkill|kill|appops|sleep ' && f 'service manager contains package/process control or polling'
grep -q 'wakelock_services' "$ROOT/uninstall.sh" || f 'uninstall lacks component restore'
grep -q 'default-state --user 0' "$ROOT/uninstall.sh" || f 'uninstall cannot restore default state'
grep -q 'wlServiceOpen' "$ROOT/webroot/index.html" || f 'WebUI has no individual service manager'
# RuStore regression: no current Activity/Service record, but Android's exact job tag
# proves the shared SystemJobService. The Worker is evidence, never a fabricated class.
: > "$T/running"; : > "$T/running_act"
rjob='ru.vk.store/androidx.work.impl.background.systemjob.SystemJobService'
ract='ru.vk.store/one.me.android.MainActivity'
printf '%s\n' '  Wake lock u0a691 *job*r/#OneTimePushReceiveWorker#@androidx.work.systemjobscheduler@ru.vk.store/androidx.work.impl.background.systemjob.SystemJobService: 2m 1s (1 times) realtime' > "$T/jobs"
printf '%s\n' '  Activity Resolver:' "    $ract" '  Service Resolver:' "    $rjob" > "$T/declared"
out="$(run sh "$SRC" component-list ru.vk.store)"
printf '%s\n' "$out" | grep -x "component|service|$rjob|0|default|0|job_history|1" >/dev/null || f "RuStore SystemJobService job evidence missing: $out"
printf '%s\n' "$out" | grep -x "component|activity|$ract|0|default|0|declared|0" >/dev/null || f "declared Activity is not read-only: $out"
printf '%s\n' "$out" | grep -q 'OneTimePushReceiveWorker|' && f 'Worker was fabricated as a Service component'
# V66 test30: the Worker is named as evidence of the host it ran in, on a line of its own -
# never a component line (so it can never be selected or disabled by itself).
printf '%s\n' "$out" | grep -x "worker|$rjob|OneTimePushReceiveWorker" >/dev/null || f "the Worker is not mapped to its host: $out"
printf '%s\n' "$out" | grep '^component|' | grep -q 'OneTimePushReceiveWorker' && f 'a Worker appears on a component line'
out="$(run sh "$SRC" component-set ru.vk.store disable "$ract" activity)"
printf '%s\n' "$out" | grep -x 'result=not_running' >/dev/null || f "declared-only Activity became writable: $out"
out="$(run sh "$SRC" component-set ru.vk.store disable "$rjob" service)"
printf '%s\n' "$out" | grep -x 'result=disabled' >/dev/null || f "job-observed SystemJobService cannot be disabled with read-back: $out"
grep -qx "ru.vk.store|$rjob|default|service" "$T/d/wakelock_services" || f 'RuStore original state was not recorded'
: > "$T/jobs"; : > "$T/declared"
out="$(run sh "$SRC" component-list ru.vk.store)"
printf '%s\n' "$out" | grep -x "component|service|$rjob|1|disabled|0|saved|1" >/dev/null || f "RuStore Restore entry disappeared with volatile evidence: $out"
out="$(run sh "$SRC" component-set ru.vk.store restore "$rjob")"
printf '%s\n' "$out" | grep -x 'result=restored' >/dev/null || f "RuStore SystemJobService Restore failed: $out"
# Android 17 / installed system package: modern Resolver Table declarations are
# discoverable, while only exact running/job-observed components are writable.
# The broader component check must not leak into package-wide WAKE_LOCK AppOps.
: > "$T/running"; : > "$T/running_act"; : > "$T/jobs"; : > "$T/pm.log"
sysact='com.android.settings/com.android.settings.Settings'
syssvc='com.android.settings/com.android.settings.AsbFixtureService'
printf '%s\n' "$syssvc" > "$T/running"
printf '%s\n' '  Activity Resolver Table:' "    $sysact" '  Service Resolver Table:' "    $syssvc" > "$T/declared"
out="$(run sh "$SRC" component-list com.android.settings)"
printf '%s\n' "$out" | grep -x "component|activity|$sysact|0|default|0|declared|0" >/dev/null || f "Android 17 declared Activity missing: $out"
printf '%s\n' "$out" | grep -x "component|service|$syssvc|0|default|1|running|1" >/dev/null || f "installed system Service missing: $out"
out="$(run sh "$SRC" component-set com.android.settings disable "$sysact" activity)"
printf '%s\n' "$out" | grep -x 'result=not_running' >/dev/null || f "system declared-only Activity became writable: $out"
out="$(run sh "$SRC" component-set com.android.settings disable "$syssvc" service)"
printf '%s\n' "$out" | grep -x 'result=disabled' >/dev/null || f "exact system Service disable failed: $out"
grep -qx "com.android.settings|$syssvc|default|service" "$T/d/wakelock_services" || f 'system component original state/kind not recorded'
grep -qx "$syssvc|disabled" "$T/state" || f 'system component disable read-back missing'
: > "$T/running"; : > "$T/declared"
out="$(run sh "$SRC" component-list com.android.settings)"
printf '%s\n' "$out" | grep -x "component|service|$syssvc|1|disabled|0|saved|1" >/dev/null || f "saved system Restore row missing: $out"
out="$(run sh "$SRC" component-set com.android.settings restore "$syssvc")"
printf '%s\n' "$out" | grep -x 'result=restored' >/dev/null || f "system original-state Restore failed: $out"
grep -qx "$syssvc|default" "$T/state" || f 'system default-state not restored'
out="$(run sh "$SRC" manual-set com.android.settings ignore)"
printf '%s\n' "$out" | grep -x 'result=not_user_app' >/dev/null || f "system package reached package-wide WAKE_LOCK controls: $out"
! grep -Eq '^appops .*com.android.settings' "$T/pm.log" || f 'system package AppOps restriction attempted'
# buildfix28: the Infirmary may explicitly add a declared-only exact component. Ordinary
# report rows stay read-only, while the manual flag still requires Package Manager proof,
# exact read-back and the same ledger. The global ledger survives volatile evidence loss.
: > "$T/running"; : > "$T/running_act"; : > "$T/jobs"; : > "$T/d/wakelock_services"
mact='com.example.sync/com.example.sync.MainActivity'
printf '%s\n' '  Activity Resolver Table:' "    $mact" > "$T/declared"
out="$(run sh "$SRC" component-set com.example.sync disable "$mact" activity)"
printf '%s\n' "$out" | grep -x 'result=not_running' >/dev/null || f "ordinary declared-only row became writable: $out"
out="$(run sh "$SRC" component-set com.example.sync disable "$mact" activity manual)"
printf '%s\n' "$out" | grep -x 'result=disabled' >/dev/null || f "manual declared Activity was not disabled: $out"
grep -qx "com.example.sync|$mact|default|activity" "$T/d/wakelock_services" || f 'manual component original state/kind not recorded'
: > "$T/declared"
out="$(run sh "$SRC" component-ledger)"
printf '%s\n' "$out" | grep -x "component|activity|$mact|1|disabled|0|saved|1" >/dev/null || f "shared Infirmary/Infinite Log ledger row missing: $out"
out="$(run sh "$SRC" component-set com.example.sync restore "$mact")"
printf '%s\n' "$out" | grep -x 'result=restored' >/dev/null || f "manual component exact restore failed: $out"
[ ! -s "$T/d/wakelock_services" ] || f 'restored manual component ledger entry retained'
unknown='com.example.sync/com.example.sync.NotDeclared'
out="$(run sh "$SRC" component-set com.example.sync disable "$unknown" service manual)"
printf '%s\n' "$out" | grep -x 'result=not_running' >/dev/null || f "undeclared manual component accepted: $out"
grep -q "$unknown" "$T/state" && f 'undeclared manual component reached state'
[ "$fail" = 0 ] && echo 'PASS wakelock components: current + declared + exact job evidence, Android 17/system Resolver Table rows, shared Infirmary ledger, reversible manual entries and no polling'
exit "$fail"
)

t_notif_fix_runtime() (
# Runtime (fix279): the notification fix. The owner picks the apps whose notifications are
# late; ASB exempts exactly those from Doze, background and data restrictions, keeps its own
# trimming/wakelock policies off them, records every original state first and gives it back
# when an app is unticked or the module is removed. The REAL script runs against stubs that
# keep Android's state in files.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_notif_fix.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL notif fix: $*" >&2; exit 1; }
sh -n "$S" || fail "syntax"
mkdir -p "$T/bin" "$T/st" "$T/d" "$T/mod/config" "$T/mod/runtime"
cp "$ROOT/runtime/asb_appops.sh" "$T/mod/runtime/"
printf 'gms_trim=strict\ndoze_level=aggressive\nathena_service=stock\nheytap_mcs=stock\n' > "$T/mod/config/governor.conf"
cat > "$T/mod/runtime/asb_wakelock_watch.sh" <<'X'
echo "$*" >> "$NF_ST/wlcalls"
X
printf 'org.telegram.messenger 10234\ncom.whatsapp 10300\n' > "$T/st/pkgs"
printf 'org.telegram.messenger|RUN_ANY_IN_BACKGROUND|ignore|default\norg.telegram.messenger|WAKE_LOCK|default|ignore\norg.telegram.messenger|POST_NOTIFICATION|ignore|default\n' > "$T/st/ops"
printf 'system,com.google.android.gms,10120\nuser,com.whatsapp,10300\n' > "$T/st/wl"
printf '10234\n' > "$T/st/deny"; : > "$T/st/allow"; echo enabled > "$T/st/saver"; echo 0 > "$T/st/lowpower"
printf 'com.whatsapp\n' > "$T/d/doze_whitelist_keep"
printf 'org.telegram.messenger|default|default\n' > "$T/d/wakelock_manual"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
case "$*" in
  "list packages -3 -U") sed 's/^\([^ ]*\) \(.*\)$/package:\1 uid:\2/' "$NF_ST/pkgs" ;;
  "list packages com.google.android.gms") echo package:com.google.android.gms ;;
esac
X
cat > "$T/bin/appops" <<'X'
#!/bin/sh
f="$NF_ST/ops"
if [ "$1" = get ]; then
  awk -F'|' -v p="$2" '$1 == p { if ($4 != "default") print "Uid mode: " $2 ": " $4; if ($3 != "default") print $2 ": " $3 "; time=+1h" }' "$f"
  exit 0
fi
[ "$1" = set ] || exit 1
shift; u=0; [ "$1" = --uid ] && { u=1; shift; }
p="$1"; op="$2"; m="$3"
grep -q "^$p|$op|" "$f" || echo "$p|$op|default|default" >> "$f"
awk -F'|' -v OFS='|' -v p="$p" -v o="$op" -v m="$m" -v u="$u" '$1 == p && $2 == o { if (u) $4 = m; else $3 = m } { print }' "$f" > "$f.t" && mv "$f.t" "$f"
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "$1 $2" = "deviceidle whitelist" ] || exit 0
case "${3:-}" in
  '') cat "$NF_ST/wl" ;;
  +*) p="${3#+}"; u="$(awk -v p="$p" '$1 == p { print $2 }' "$NF_ST/pkgs")"; echo "user,$p,$u" >> "$NF_ST/wl" ;;
  -*) p="${3#-}"; grep -v "^user,$p," "$NF_ST/wl" > "$NF_ST/wl.t"; mv "$NF_ST/wl.t" "$NF_ST/wl" ;;
esac
X
cat > "$T/bin/cmd" <<'X'
#!/bin/sh
[ "$1" = netpolicy ] || exit 0
case "$2 $3" in
  "get restrict-background") echo "Restrict background status: $(cat "$NF_ST/saver")" ;;
  "list restrict-background-blacklist") echo "Restrict background blacklisted UIDs: $(tr '\n' ' ' < "$NF_ST/deny")" ;;
  "list restrict-background-whitelist") echo "Restrict background whitelisted UIDs: $(tr '\n' ' ' < "$NF_ST/allow")" ;;
  "add restrict-background-blacklist") echo "$4" >> "$NF_ST/deny" ;;
  "add restrict-background-whitelist") echo "$4" >> "$NF_ST/allow" ;;
  "remove restrict-background-blacklist") grep -vx "$4" "$NF_ST/deny" > "$NF_ST/t"; mv "$NF_ST/t" "$NF_ST/deny" ;;
  "remove restrict-background-whitelist") grep -vx "$4" "$NF_ST/allow" > "$NF_ST/t"; mv "$NF_ST/t" "$NF_ST/allow" ;;
  *) echo "Error: unknown command" ;;
esac
X
cat > "$T/bin/am" <<'X'
#!/bin/sh
case "$1" in
  get-standby-bucket) cat "$NF_ST/bucket.$2" 2>/dev/null || echo 40 ;;
  set-standby-bucket) case "$3" in working_set) echo 20 > "$NF_ST/bucket.$2" ;; *) echo "$3" > "$NF_ST/bucket.$2" ;; esac ;;
esac
X
cat > "$T/bin/settings" <<'X'
#!/bin/sh
cat "$NF_ST/lowpower"
X
chmod +x "$T/bin/"*
run() { PATH="$T/bin:$PATH" NF_ST="$T/st" MODDIR="$T/mod" ASB_NF_DIR="$T/d" sh "$S" "$@"; }
mode() { awk -F'|' -v p="$1" -v o="$2" '$1 == p && $2 == o { print $3 "/" $4 }' "$T/st/ops"; }
out="$(run apps)"
printf '%s\n' "$out" | grep -x 'A org.telegram.messenger' >/dev/null && printf '%s\n' "$out" | grep -x 'A com.whatsapp' >/dev/null || fail "apps: $out"
out="$(run set org.telegram.messenger com.whatsapp 'bad;pkg' com.not.installed)"
printf '%s\n' "$out" | grep -x 'result=ok' >/dev/null && printf '%s\n' "$out" | grep -x 'selected=2' >/dev/null || fail "set: $out"
printf '%s\n' "$out" | grep -x 'row|org.telegram.messenger|0|user|allow|default|allow|ignore|20|ok|-|na' >/dev/null || fail "telegram not fixed (rare bucket must be lifted): $out"
echo 45 > "$T/st/bucket.com.whatsapp.probe"
printf '%s\n' "$out" | grep '^row|com.whatsapp|1|user|' >/dev/null || fail "whatsapp: $out"
grep -qx 'user,org.telegram.messenger,10234' "$T/st/wl" || fail "no Doze exemption"
[ "$(mode org.telegram.messenger RUN_ANY_IN_BACKGROUND)" = allow/default ] || fail "background restriction kept: $(mode org.telegram.messenger RUN_ANY_IN_BACKGROUND)"
[ "$(mode org.telegram.messenger WAKE_LOCK)" = default/allow ] || fail "uid WAKE_LOCK ignore kept: $(mode org.telegram.messenger WAKE_LOCK)"
[ "$(mode org.telegram.messenger POST_NOTIFICATION)" = ignore/default ] || fail "the notification permission is the owner's: it must be reported, never changed"
grep -qx 10234 "$T/st/deny" && fail "background data still denied"
grep -qx 10234 "$T/st/allow" && grep -qx 10300 "$T/st/allow" || fail "Data Saver allowlist: $(cat "$T/st/allow")"
grep -qx org.telegram.messenger "$T/d/doze_whitelist_keep" || fail "not kept from ASB's own trimming"
grep -qx 'manual-set org.telegram.messenger restore' "$T/st/wlcalls" || fail "ASB's wakelock limit not lifted"
grep -q 'bad;pkg\|com.not.installed' "$T/d/notif_fix" && fail "invalid package recorded"
mkdir -p "$T/zrun"; printf 'L\torg.telegram.messenger\t7\t2\t1\t3\n' > "$T/zrun/state.arm64-v8a.tsv"; printf 'L\torg.telegram.messenger\t2\t0\t0\t1\n' > "$T/zrun/state.armeabi-v7a.tsv"
out="$(ASB_ZYGISK_RUN_DIR="$T/zrun" run status)"
printf '%s\n' "$out" | grep '^row|org.telegram.messenger|0|.*|9|na$' >/dev/null || fail "Zygisk screen-off starts not joined: $(printf '%s\n' "$out" | grep telegram)"
printf '%s\n' "$out" | grep -q '^row|com.whatsapp|.*|-|na$' || fail "an app without ledger rows must read '-'"
printf '%s\n' "$out" | grep -qx 'findings=gms_strict doze_aggressive athena_on data_saver' || fail "findings: $(printf '%s\n' "$out" | grep findings)"
printf '%s\n' "$out" | grep -x 'selected=2' >/dev/null || fail "status count: $out"
printf 'org.telegram.messenger|RUN_ANY_IN_BACKGROUND|ignore|default\n' >> "$T/st/ops.x"
awk -F'|' -v OFS='|' '$1 == "org.telegram.messenger" && $2 == "RUN_ANY_IN_BACKGROUND" { $3 = "ignore" } { print }' "$T/st/ops" > "$T/st/o" && mv "$T/st/o" "$T/st/ops"
run reapply
[ "$(mode org.telegram.messenger RUN_ANY_IN_BACKGROUND)" = allow/default ] || fail "a reset restriction was not re-applied"
: > "$T/st/wlcalls"
out="$(run set com.whatsapp)"
printf '%s\n' "$out" | grep -x 'selected=1' >/dev/null || fail "untick: $out"
[ "$(mode org.telegram.messenger RUN_ANY_IN_BACKGROUND)" = ignore/default ] || fail "background mode not restored: $(mode org.telegram.messenger RUN_ANY_IN_BACKGROUND)"
[ "$(mode org.telegram.messenger WAKE_LOCK)" = default/ignore ] || fail "uid WAKE_LOCK not restored: $(mode org.telegram.messenger WAKE_LOCK)"
grep -q '^user,org.telegram.messenger,' "$T/st/wl" && fail "the Doze exemption ASB gave was not withdrawn"
grep -qx 10234 "$T/st/deny" || fail "background data denial not restored"
grep -qx 10234 "$T/st/allow" && fail "Data Saver allowlist entry not withdrawn"
grep -qx org.telegram.messenger "$T/d/doze_whitelist_keep" && fail "keep-list entry ASB added was left"
grep -qx com.whatsapp "$T/d/doze_whitelist_keep" || fail "the owner's own keep-list entry was removed"
grep -qx 'manual-set org.telegram.messenger ignore' "$T/st/wlcalls" || fail "the owner's wakelock limit was not given back"
grep -q '^user,com.whatsapp,' "$T/st/wl" || fail "an exemption the owner had was touched"
run set org.telegram.messenger com.whatsapp >/dev/null
grep -v '^org.telegram.messenger ' "$T/st/pkgs" > "$T/st/p" && mv "$T/st/p" "$T/st/pkgs"
run reapply
grep -q '^org.telegram.messenger|' "$T/d/notif_fix" && fail "an uninstalled app stayed in the ledger"
grep -qx org.telegram.messenger "$T/d/doze_whitelist_keep" && fail "an uninstalled app stayed in the keep list"
out="$(run status)"; printf '%s\n' "$out" | grep -x 'selected=1' >/dev/null || fail "status after uninstall: $out"
PATH="$T/bin:$PATH" NF_ST="$T/st" MODDIR="$T/mod" ASB_NF_DIR="$T/d" ASB_NF_UNINSTALL=1 sh "$S" restore-all
[ -e "$T/d/notif_fix" ] && fail "restore-all kept the ledger"
grep -qx 10300 "$T/st/allow" && fail "restore-all left the Data Saver allowlist entry"
grep -q '^user,com.whatsapp,' "$T/st/wl" || fail "restore-all removed an exemption the owner had"
grep -q 'asb_notif_fix.sh" reapply' "$ROOT/service.sh" || fail "no boot/periodic re-apply"
grep -q 'asb_notif_fix.sh" restore-all' "$ROOT/uninstall.sh" || fail "uninstall does not restore"
grep -Fq "shQuote(NF_SCRIPT) + ' set'" "$ROOT/webroot/index.html" || fail "the WebUI does not apply the selection"
echo "PASS notif fix: chosen apps get Doze, background, data and ASB-policy exemptions with read-back; untick, uninstall and removal give back exactly what was there"
)

t_zygisk_guard_runtime() (
# Runtime (fix280): the restart-loop guard turns the Zygisk start ledger into an action. With
# the screen off, a user app whose screen-off process starts grow by 6+ in 5 minutes between two
# service ticks gets RUN_ANY_IN_BACKGROUND=ignore, recorded with its previous mode; screen-on,
# disabling and uninstall give it back. Protected classes, the Doze keep list, notification-fix
# apps, user-exempted apps and system apps are never touched. The REAL script runs on stubs.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_zygisk_guard.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL zygisk guard: $*" >&2; exit 1; }
sh -n "$S" || fail "syntax"
mkdir -p "$T/bin" "$T/d" "$T/run" "$T/tmp"
printf 'com.loop.app\ncom.whatsapp\ncom.keep.app\ncom.nf.app\ncom.already.app\ncom.exact.app\ncom.fgs.app\ncom.nl.app\n' > "$T/users"
printf 'com.keep.app\n' > "$T/d/doze_whitelist_keep"
printf 'com.nf.app|10400|0|default|default|default|default|default|default|0|0|0|1\n' > "$T/d/notif_fix"
printf 'com.already.app|RUN_ANY_IN_BACKGROUND|ignore|default\ncom.exact.app|SCHEDULE_EXACT_ALARM|allow|default\n' > "$T/ops"
printf 'system,com.google.android.gms,10120\n' > "$T/wl"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
sed 's/^/package:/' "$ZG_T/users"
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "$1 $2" = "deviceidle whitelist" ] && cat "$ZG_T/wl"
[ "$1 $2 $3" = "activity services com.fgs.app" ] && printf 'isForeground=true foregroundServiceType=8\n'
X
cat > "$T/bin/settings" <<'X'
#!/bin/sh
[ "$1 $2 $3" = "get secure enabled_notification_listeners" ] && printf 'com.nl.app/com.nl.app.Listener\n'
[ "$1 $2 $3" = "get secure enabled_notification_policy_access_packages" ] && printf 'null\n'
X
cat > "$T/bin/appops" <<'X'
#!/bin/sh
f="$ZG_T/ops"
if [ "$1" = get ]; then
  awk -F'|' -v p="$2" '$1 == p { if ($4 != "default") print "Uid mode: " $2 ": " $4; if ($3 != "default") print $2 ": " $3 }' "$f"; exit 0
fi
shift; u=0; [ "$1" = --uid ] && { u=1; shift; }
grep -q "^$1|$2|" "$f" || echo "$1|$2|default|default" >> "$f"
awk -F'|' -v OFS='|' -v p="$1" -v o="$2" -v m="$3" -v u="$u" '$1 == p && $2 == o { if (u) $4 = m; else $3 = m } { print }' "$f" > "$f.t" && mv "$f.t" "$f"
X
chmod +x "$T/bin/"*
ledger() { printf 'L\tcom.loop.app\t%s\t0\t0\t1\nL\tcom.whatsapp\t%s\t0\t0\t1\nL\tcom.keep.app\t%s\t0\t0\t1\nL\tcom.nf.app\t%s\t0\t0\t1\nL\tcom.sys.app\t%s\t0\t0\t1\nL\tcom.already.app\t%s\t0\t0\t1\nL\tcom.exact.app\t%s\t0\t0\t1\nL\tcom.fgs.app\t%s\t0\t0\t1\nL\tcom.nl.app\t%s\t0\t0\t1\nL\tcom.loop.app_zygote\t%s\t0\t0\t1\n' "$1" "$1" "$1" "$1" "$1" "$1" "$1" "$1" "$1" "$1" > "$T/run/state.arm64-v8a.tsv"; }
sleep 3600 & _gov=$!; echo "$_gov" > "$T/govpid"
trap 'kill $_gov 2>/dev/null; rm -rf "$T"' EXIT
run() { PATH="$T/bin:$PATH" ZG_T="$T" MODDIR="$T/mod" ASB_ZG_DIR="$T/d" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZG_TMP="$T/tmp" ASB_ZG_STATE="$T/state" ASB_ZG_GOVPID="$T/govpid" sh "$S" "$@"; }
mode() { awk -F'|' -v p="$1" '$1 == p && $2 == "RUN_ANY_IN_BACKGROUND" { print $3 }' "$T/ops"; }
age_prev() { sed -i "1s/^t .*/t $(( $(date +%s) - $1 ))/" "$T/tmp/zygisk_guard.prev"; }
echo screen=0 > "$T/state"; ledger 10
run tick; [ -e "$T/tmp/zygisk_guard.prev" ] && fail "a disabled guard sampled the ledger"
out="$(run enable)"; [ "$out" = result=enabled ] || fail "enable: $out"
# A history row an older build kept for an app zygote is dropped at the next update.
printf 'b none 1\ncom.old.app_zygote 40 40 0 0 0 0\n' > "$T/d/zygisk_guard_hist"
run tick; [ -s "$T/d/zygisk_guard_active" ] && fail "the first sample acted"
grep -q '_zygote' "$T/d/zygisk_guard_hist" && fail "a stored app-zygote history row survived: $(cat "$T/d/zygisk_guard_hist")"
ledger 13; age_prev 300; run tick
[ -s "$T/d/zygisk_guard_active" ] && fail "3 starts in 5 minutes were treated as a loop"
ledger 23; age_prev 300; run tick
[ "$(mode com.loop.app)" = ignore ] && fail "one session restricted an app without confirmation"
run status | grep -x 'pending|com.loop.app|1|10|loop|0' >/dev/null || fail "dry-run proposal missing: $(run status | grep '^pending')"
run status | grep -F '|com.loop.app_zygote|' >/dev/null && fail "an app zygote was proposed for restriction: $(run status | grep _zygote)"
[ "$(run approve com.loop.app)" = result=approved ] || fail 'per-package confirmation failed'
for p in com.exact.app com.fgs.app com.nl.app; do
  run approve "$p" >/dev/null || fail "safety fixture approval failed: $p"
  [ "$(mode "$p")" = ignore ] && fail "confirmation alone restricted $p"
done
[ "$(mode com.loop.app)" = ignore ] && fail 'confirmation alone changed AppOps without a second session'
echo screen=1 > "$T/state"; run tick; echo screen=0 > "$T/state"; run tick
# Distinct evidence sessions must not collapse merely because a fast fixture crosses screen edges
# within one wall-clock second. The production session marker is the screen-off baseline time.
sed -i "1s/^t .*/t $(( $(date +%s) - 300 ))/" "$T/tmp/zygisk_guard.base"
ledger 30; age_prev 300; run tick
[ "$(mode com.loop.app)" = ignore ] || fail "a confirmed two-session looping app was not restricted"
for p in com.exact.app com.fgs.app com.nl.app; do
  [ "$(mode "$p")" = ignore ] && fail "positive runtime safety evidence ignored for $p"
done
grep -q '|com.exact.app|7|protected_alarm|$' "$T/d/zygisk_guard_log" || fail 'exact-alarm protection not logged'
grep -q '|com.fgs.app|7|protected_fgs|$' "$T/d/zygisk_guard_log" || fail 'foreground-service protection not logged'
grep -q '|com.nl.app|7|protected_notifications|$' "$T/d/zygisk_guard_log" || fail 'notification-access protection not logged'
grep -q '^com.loop.app|default|default|' "$T/d/zygisk_guard_active" || fail "previous mode not recorded: $(cat "$T/d/zygisk_guard_active" 2>/dev/null)"
for p in com.whatsapp com.keep.app com.nf.app com.sys.app; do
  [ "$(mode "$p")" = ignore ] && fail "$p was restricted"
done
grep -q '|com.whatsapp|10|protected|$' "$T/d/zygisk_guard_log" && grep -q '|com.keep.app|10|protected|$' "$T/d/zygisk_guard_log" \
  && grep -q '|com.nf.app|10|protected|$' "$T/d/zygisk_guard_log" || fail "protected apps not logged: $(cat "$T/d/zygisk_guard_log")"
grep -q 'com.sys.app' "$T/d/zygisk_guard_log" && fail "a system app was considered"
[ "$(mode com.already.app)" = ignore ] || fail "the owner's restriction was changed before guard admission"
grep -q '^com.already.app|' "$T/d/zygisk_guard_active" && fail "an external restriction was recorded as the guard's"
out="$(run status)"
printf '%s\n' "$out" | grep '^active|com.loop.app|[0-9]*|7|loop|0|0$' >/dev/null && printf '%s\n' "$out" | grep -x 'ledger=1' >/dev/null || fail "status: $out"
ledger 40; age_prev 4000; run tick
[ "$(grep -c '|limited|loop$' "$T/d/zygisk_guard_log")" = 1 ] || fail "a stale sample acted or an app was limited twice"
echo screen=1 > "$T/state"; run tick
[ "$(mode com.loop.app)" = default ] || fail "screen-on did not give the background back"
[ -e "$T/d/zygisk_guard_active" ] && fail "the active list survived screen-on"
grep -q '|com.loop.app|7|lifted_screen_on|10$' "$T/d/zygisk_guard_log" || fail "lift not logged"
[ "$(mode com.already.app)" = ignore ] || fail "the owner's own restriction was lifted"
echo screen=0 > "$T/state"; run tick; printf 'com.loop.app|1|0|0|loop|0|0\n' > "$T/tmp/zygisk_guard.pending"; ledger 60; age_prev 300; run tick
[ "$(mode com.loop.app)" = ignore ] || fail "second loop not restricted"
[ "$(run release com.loop.app)" = result=released ] && [ "$(mode com.loop.app)" = default ] || fail 'emergency per-package release failed'
run screen_on; [ "$(mode com.loop.app)" = default ] || fail "screen_on hook did not lift"
run tick; printf 'com.loop.app|1|0|0|loop|0|0\n' > "$T/tmp/zygisk_guard.pending"; run approve com.loop.app >/dev/null; ledger 80; age_prev 300; run tick; [ "$(mode com.loop.app)" = ignore ] || fail "third loop"
out="$(run disable)"; [ "$out" = result=disabled ] && [ "$(mode com.loop.app)" = default ] && [ ! -e "$T/d/zygisk_guard" ] || fail "disable: $out"
run enable >/dev/null; run tick; printf 'com.loop.app|1|0|0|loop|0|0\n' > "$T/tmp/zygisk_guard.pending"; ledger 100; age_prev 300; run tick; [ "$(mode com.loop.app)" = ignore ] || fail "fourth loop"
echo 999999 > "$T/govpid"; run tick
[ "$(mode com.loop.app)" = default ] || fail "with the governor stopped (Stock) its last screen state kept a restriction"
echo "$_gov" > "$T/govpid"; run tick; printf 'com.loop.app|1|0|0|loop|0|0\n' > "$T/tmp/zygisk_guard.pending"; ledger 120; age_prev 300; run tick; [ "$(mode com.loop.app)" = ignore ] || fail "fifth loop"
run restore-all; [ "$(mode com.loop.app)" = default ] || fail "uninstall left a restriction"
[ -e "$T/d/zygisk_guard" ] || [ -e "$T/d/zygisk_guard_active" ] || [ -e "$T/d/zygisk_guard_log" ] && fail "uninstall left guard files"
grep -q 'asb_zygisk_guard.sh" tick' "$ROOT/service.sh" || fail "no service tick"
grep -q 'asb_zygisk_guard.sh screen_on' "$ROOT/runtime/smart_dynamic_tune.sh" || fail "no screen-on lift"
grep -q 'asb_zygisk_guard.sh" restore-all' "$ROOT/uninstall.sh" || fail "uninstall does not restore"
grep -q 'function zygiskGuardCard()' "$ROOT/webroot/index.html" || fail "no guard card on the Zygisk page"
echo "PASS zygisk guard: screen-off loops from the start ledger are restrained until screen-on, protected and owner-restricted apps untouched, every restriction given back"
)

t_zygisk_guard_wakers_runtime() (
# Runtime (fix282): the guard's second level. With "wakers", a user app whose process starts 8+
# times during ONE screen-off period (summed from the first screen-off sample, at any rate) is
# restricted the same way as a loop until screen-on. Each restriction records the ledger count
# at that moment, so status and the lift event say how many starts happened while restricted;
# every screen-off period of 15 min or more leaves a summary (duration, process starts, how many
# apps were restricted, top three). Protected apps are logged once per period, not every tick.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_zygisk_guard.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL zygisk guard wakers: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/d" "$T/run" "$T/tmp"
printf 'com.feed.app\ncom.slow.app\ncom.whatsapp\n' > "$T/users"
: > "$T/ops"; : > "$T/wl"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
sed 's/^/package:/' "$ZG_T/users"
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "$1 $2" = "deviceidle whitelist" ] && cat "$ZG_T/wl"
X
cat > "$T/bin/appops" <<'X'
#!/bin/sh
f="$ZG_T/ops"
if [ "$1" = get ]; then
  awk -F'|' -v p="$2" '$1 == p { if ($4 != "default") print "Uid mode: " $2 ": " $4; if ($3 != "default") print $2 ": " $3 }' "$f"; exit 0
fi
shift; u=0; [ "$1" = --uid ] && { u=1; shift; }
grep -q "^$1|$2|" "$f" || echo "$1|$2|default|default" >> "$f"
awk -F'|' -v OFS='|' -v p="$1" -v o="$2" -v m="$3" -v u="$u" '$1 == p && $2 == o { if (u) $4 = m; else $3 = m } { print }' "$f" > "$f.t" && mv "$f.t" "$f"
X
chmod +x "$T/bin/"*
sleep 3600 & _gov=$!; echo "$_gov" > "$T/govpid"
trap 'kill $_gov 2>/dev/null; rm -rf "$T"' EXIT
led() { printf 'L\tcom.feed.app\t%s\t5\t2\t1\nL\tcom.slow.app\t%s\t1\t0\t1\nL\tcom.whatsapp\t%s\t9\t3\t1\nL\tcom.oem.sys\t%s\t0\t0\t1\n' "$1" "$2" "$3" "$4" > "$T/run/state.arm64-v8a.tsv"; }
run() { PATH="$T/bin:$PATH" ZG_T="$T" MODDIR="$T/mod" ASB_ZG_DIR="$T/d" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZG_TMP="$T/tmp" ASB_ZG_STATE="$T/state" ASB_ZG_GOVPID="$T/govpid" sh "$S" "$@"; }
mode() { awk -F'|' -v p="$1" '$1 == p && $2 == "RUN_ANY_IN_BACKGROUND" { print $3 }' "$T/ops"; }
age() { sed -i "1s/^t .*/t $(( $(date +%s) - $2 ))/" "$T/tmp/zygisk_guard.$1"; }
[ "$(run enable sometimes)" = result=bad_request ] || fail "an unknown level was accepted"
[ "$(run enable loops)" = result=enabled ] && run status | grep -x 'level=loops' >/dev/null || fail "loops level"
echo screen=0 > "$T/state"; led 10 3 10 50; run tick
led 14 4 14 52; age prev 900; run tick; led 19 5 19 54; age prev 900; run tick
[ "$(mode com.feed.app)" = ignore ] && fail "the loops level restricted a slow waker"
echo screen=1 > "$T/state"; run tick; [ -e "$T/tmp/zygisk_guard.base" ] && fail "the screen-off baseline survived screen-on"
[ "$(run enable wakers)" = result=enabled ] && run status | grep -x 'level=wakers' >/dev/null && run status | grep -x 'waker_min=8' >/dev/null || fail "wakers level"
echo screen=0 > "$T/state"; led 20 5 20 60; run tick
[ -s "$T/tmp/zygisk_guard.base" ] || fail "no baseline at the first screen-off sample"
printf 'com.feed.app|1|0|0|waker|0|0\n' > "$T/tmp/zygisk_guard.pending"; run approve com.feed.app >/dev/null
led 24 6 24 70; age prev 1200; run tick
[ "$(mode com.feed.app)" = ignore ] && fail "4 starts in a screen-off period were treated as a waker"
led 28 7 28 90; age prev 1200; run tick
[ "$(mode com.feed.app)" = ignore ] || fail "8 starts in one screen-off period: not restricted"
grep -q '^com.feed.app|default|default|[0-9]*|8|waker|28|0$' "$T/d/zygisk_guard_active" || fail "waker record: $(cat "$T/d/zygisk_guard_active")"
grep -q '|com.feed.app|8|limited|waker$' "$T/d/zygisk_guard_log" || fail "waker event: $(cat "$T/d/zygisk_guard_log")"
[ "$(mode com.slow.app)" = ignore ] && fail "an app with 2 starts was restricted"
[ "$(mode com.oem.sys)" = ignore ] && fail "a system app was restricted"
[ "$(grep -c '|com.whatsapp|8|protected|$' "$T/d/zygisk_guard_log")" = 1 ] || fail "protected app not logged: $(cat "$T/d/zygisk_guard_log")"
led 30 7 33 95; age prev 1200; run tick
[ "$(grep -c 'com.whatsapp' "$T/d/zygisk_guard_log")" = 1 ] || fail "a protected app was logged on every tick"
[ "$(grep -c '|limited|' "$T/d/zygisk_guard_log")" = 1 ] || fail "an app was restricted twice"
run status | grep -x 'active|com.feed.app|[0-9]*|8|waker|2|0' >/dev/null || fail "starts while restricted: $(run status | grep '^active')"
age base 5400
echo screen=1 > "$T/state"; led 31 7 34 99; run screen_on
[ "$(mode com.feed.app)" = default ] || fail "screen-on did not give the background back"
grep -q '|com.feed.app|8|lifted_screen_on|3$' "$T/d/zygisk_guard_log" || fail "lift event without the starts while restricted: $(tail -2 "$T/d/zygisk_guard_log")"
n="$(cat "$T/d/zygisk_guard_night")"
printf '%s\n' "$n" | grep -Eq '^[0-9]+\|[0-9]+\|60\|1\|com.oem.sys:35,com.whatsapp:13,com.feed.app:10$' || fail "night summary: $n"
st="$(printf '%s' "$n" | cut -d'|' -f1)"; en="$(printf '%s' "$n" | cut -d'|' -f2)"
[ $(( en - st )) -ge 5000 ] && [ $(( en - st )) -le 5500 ] || fail "night duration from the last screen-off sample: $((en - st))"
run status | grep -E '^night\|[0-9]+\|[0-9]+\|60\|1\|com.oem.sys:35,' >/dev/null || fail "night not in status"
[ -e "$T/tmp/zygisk_guard.base" ] || [ -e "$T/tmp/zygisk_guard.seen" ] && fail "per-period files survived screen-on"
echo screen=0 > "$T/state"; run tick; led 40 7 43 120; age prev 600; run tick
echo screen=1 > "$T/state"; run tick
[ "$(grep -c '|' "$T/d/zygisk_guard_night")" = 1 ] || fail "a 10-minute screen-off period was summarised"
grep -c '|com.whatsapp|' "$T/d/zygisk_guard_log" | grep -x 2 >/dev/null || fail "a new period did not log the protected app once again"
i=0; while [ $i -lt 9 ]; do
  echo screen=0 > "$T/state"; run tick; led $((41 + i)) 7 41 121; age prev 600; age base 1800; run tick
  echo screen=1 > "$T/state"; run tick; i=$((i + 1))
done
[ "$(grep -c '|' "$T/d/zygisk_guard_night")" = 7 ] || fail "night history not bounded to 7: $(grep -c '|' "$T/d/zygisk_guard_night")"
run restore-all; [ -e "$T/d/zygisk_guard_night" ] && fail "uninstall left the night history"
grep -q 'zygisk_guard_night' "$ROOT/uninstall.sh" || fail "uninstall.sh does not remove the night history"
H="$ROOT/webroot/index.html"
{
  echo "const T = (k, d) => d; const logReportDur = m => Math.round(m) + ' min'; const logReportRow = (k, v) => ({ k: k, v: v });"
  for fn in dozePkgOk zygiskGuardParse zygiskGuardClock zygiskGuardDay zygiskGuardWhy zygiskGuardNightRow; do sed -n "/^function $fn(/,/^}/p" "$H"; done
  cat <<'EOF'
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
const g = zygiskGuardParse(['version=1', 'enabled=1', 'level=wakers', 'ledger=1', 'threshold=6', 'waker_min=8', 'sessions_required=2',
  'pending|com.feed.app|1|8|waker|0', 'pending|com.old.app|2|11|loop|1', 'pending|bad pkg|2|11|loop|1', 'pending|com.bad.app|x|11|loop|0',
  'active|com.feed.app|1793490000|8|waker|2', 'active|com.old.app|1793490000|11',
  'event|1793490000|com.feed.app|8|limited|waker', 'event|1793490100|com.old.app|11|lifted_screen_on',
  'event|1793490200|com.feed.app|8|lifted_screen_on|3', 'event|1793490300|bad pkg|1|limited|',
  'night|1793460000|1793486000|60|1|com.oem.sys:35,com.whatsapp:13,bad pkg:9', 'night|x|1|2|3|-'].join('\n'));
chk(g.ok && g.enabled && g.level === 'wakers' && g.wakerMin === 8 && g.sessionsRequired === 2, 'head: ' + JSON.stringify(g));
chk(g.pending.length === 2 && g.pending[0].pkg === 'com.feed.app' && g.pending[0].sessions === 1 && !g.pending[0].approved && g.pending[1].approved, 'pending dry-run rows: ' + JSON.stringify(g.pending));
chk(g.active.length === 2 && g.active[0].why === 'waker' && g.active[0].after === 2 && g.active[1].why === 'loop' && g.active[1].after === -1, 'active rows, old and new: ' + JSON.stringify(g.active));
chk(g.events.length === 3 && g.events[0].extra === 'waker' && g.events[1].extra === '' && g.events[2].extra === '3', 'events: ' + JSON.stringify(g.events));
chk(g.nights.length === 1 && g.nights[0].total === 60 && g.nights[0].top.length === 2 && g.nights[0].top[0].pkg === 'com.oem.sys', 'nights: ' + JSON.stringify(g.nights));
const row = zygiskGuardNightRow(g.nights[0], p => p);
chk(/^\d\d\.\d\d \d\d:\d\d–\d\d:\d\d · 433 min$/.test(row.k) && row.v === '60 process starts · 1 restricted · most: com.oem.sys 35, com.whatsapp 13', 'night row: ' + JSON.stringify(row));
chk(zygiskGuardParse('version=1\nenabled=1\nthreshold=6').level === 'loops', 'an old status without a level reads as loops');
process.exit(bad ? 1 : 0);
EOF
} > "$T/g.js"
node "$T/g.js" || fail "WebUI parse/format"
echo "PASS zygisk guard wakers: 8+ starts in one screen-off period restrained until screen-on, starts while restricted recorded, bounded night summaries, protected apps logged once per period"
)

t_zygisk_guard_screen_on_runtime() (
# Runtime (fix283): the guard while the screen is on, and apps that run in the background but
# are never opened. (1) A user app whose BACKGROUND process starts (screen-on starts minus
# top-app starts) grow by 6+ in 5 minutes while nothing of it is visible is restricted for 30
# minutes - lifted early when the app comes into use, never by the screen-on/off edges.
# (2) Start counts are kept across boots; after 3 days an app with 30+ background starts, no
# top-app start and Android calling it idle is suggested; one tap restricts it until the user
# opens it, releases it or switches the guard off, and the background starts per day before and
# after are reported. Real script and real procstate helper on stubs.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_zygisk_guard.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL zygisk guard screen-on: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/d" "$T/run" "$T/tmp" "$T/mod/runtime"
cp "$ROOT/runtime/asb_procstate.sh" "$T/mod/runtime/"
printf 'com.spin.app\ncom.seen.app\ncom.open.app\ncom.ghost.app\ncom.busy.app\ncom.whatsapp\ncom.own.app\n' > "$T/users"
: > "$T/ops"; : > "$T/wl"; echo boot-1 > "$T/bootid"
printf '  #1: fg     TOP  LCM 2001:com.seen.app/u0a301 act:activities\n  #5: cch+5 CEM ---- 2002:com.spin.app/u0a302\n  #6: cch+5 CEM ---- 2003:com.whatsapp/u0a303\n' > "$T/lru"
printf 'com.ghost.app true\ncom.busy.app false\ncom.whatsapp true\ncom.own.app true\n' > "$T/idle"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
sed 's/^/package:/' "$ZG_T/users"
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "$1 $2" = "deviceidle whitelist" ] && cat "$ZG_T/wl"
[ "$1 $2" = "activity lru" ] && cat "$ZG_T/lru"
exit 0
X
cat > "$T/bin/am" <<'X'
#!/bin/sh
[ "$1" = get-inactive ] && echo "Idle=$(awk -v p="$2" '$1 == p { print $2 }' "$ZG_T/idle")"
X
cat > "$T/bin/appops" <<'X'
#!/bin/sh
f="$ZG_T/ops"
if [ "$1" = get ]; then
  awk -F'|' -v p="$2" '$1 == p { if ($4 != "default") print "Uid mode: " $2 ": " $4; if ($3 != "default") print $2 ": " $3 }' "$f"; exit 0
fi
shift; u=0; [ "$1" = --uid ] && { u=1; shift; }
grep -q "^$1|$2|" "$f" || echo "$1|$2|default|default" >> "$f"
awk -F'|' -v OFS='|' -v p="$1" -v o="$2" -v m="$3" -v u="$u" '$1 == p && $2 == o { if (u) $4 = m; else $3 = m } { print }' "$f" > "$f.t" && mv "$f.t" "$f"
X
chmod +x "$T/bin/"*
sleep 3600 & _gov=$!; echo "$_gov" > "$T/govpid"
trap 'kill $_gov 2>/dev/null; rm -rf "$T"' EXIT
led() { printf 'L\tcom.spin.app\t0\t%s\t0\t0\nL\tcom.seen.app\t0\t%s\t0\t0\nL\tcom.open.app\t0\t%s\t%s\t0\nL\tcom.whatsapp\t0\t%s\t0\t0\nL\tcom.ghost.app\t%s\t%s\t0\t0\nL\tcom.busy.app\t%s\t%s\t0\t0\nL\tcom.own.app\t0\t%s\t0\t0\n' "$@" > "$T/run/state.arm64-v8a.tsv"; }
run() { PATH="$T/bin:$PATH" ZG_T="$T" MODDIR="$T/mod" ASB_ZG_DIR="$T/d" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZG_TMP="$T/tmp" ASB_ZG_STATE="$T/state" ASB_ZG_GOVPID="$T/govpid" ASB_ZG_BOOTID="$T/bootid" ASB_ZG_GHOST_EVERY_S=0 sh "$S" "$@"; }
mode() { awk -F'|' -v p="$1" '$1 == p && $2 == "RUN_ANY_IN_BACKGROUND" { print $3 }' "$T/ops"; }
age() { sed -i "1s/^t .*/t $(( $(date +%s) - $2 ))/" "$T/tmp/zygisk_guard.$1"; }
[ "$(run ghost-restrict com.ghost.app)" = result=disabled ] || fail "a ghost was restricted with the guard off"
run enable loops >/dev/null
echo screen=1 > "$T/state"
led 2 2 2 2 2 1 1 1 1 2; run tick
[ -s "$T/tmp/zygisk_guard.prev_on" ] || fail "no screen-on sample"
printf 'com.spin.app|1|0|0|loop_on|0|0\ncom.own.app|1|0|0|loop_on|0|0\n' > "$T/tmp/zygisk_guard.pending"
run approve com.spin.app >/dev/null; run approve com.own.app >/dev/null
led 10 10 12 12 9 1 1 1 1 9; age prev_on 300; run tick
[ "$(mode com.spin.app)" = ignore ] || fail "a background restart loop with the screen on was not restricted"
grep -Eq '^com.spin.app\|default\|default\|[0-9]+\|8\|loop_on\|10\|[0-9]+$' "$T/d/zygisk_guard_active" || fail "screen-on loop record: $(cat "$T/d/zygisk_guard_active")"
until_s="$(grep '^com.spin.app|' "$T/d/zygisk_guard_active" | cut -d'|' -f8)"; [ $(( until_s - $(date +%s) )) -ge 1700 ] || fail "hold shorter than 30 min"
[ "$(mode com.seen.app)" = ignore ] && fail "an app the user can see was restricted"
[ "$(mode com.open.app)" = ignore ] && fail "an app the user keeps opening was restricted (top starts are not background)"
grep -q '|com.whatsapp|7|protected|$' "$T/d/zygisk_guard_log" || fail "protected app not logged: $(cat "$T/d/zygisk_guard_log")"
[ "$(mode com.own.app)" = ignore ] || fail "a looping unprotected app was skipped"
run status | grep -Ex 'active\|com.spin.app\|[0-9]+\|8\|loop_on\|0\|[0-9]+' >/dev/null || fail "status row: $(run status | grep '^active')"
led 13 10 12 12 12 1 1 1 1 9; age prev_on 4000; run tick
[ "$(grep -c '|limited|loop_on$' "$T/d/zygisk_guard_log")" = 2 ] || fail "a stale screen-on sample acted"
echo screen=0 > "$T/state"; run tick
[ "$(mode com.spin.app)" = ignore ] || fail "the screen-off edge lifted a screen-on hold"
echo screen=1 > "$T/state"; run screen_on; run tick
[ "$(mode com.spin.app)" = ignore ] || fail "the screen-on edge lifted a screen-on hold"
printf '  #1: fg     TOP  LCM 2002:com.spin.app/u0a302 act:activities\n' > "$T/lru"; run tick
[ "$(mode com.spin.app)" = default ] || fail "an app that came into use stayed restricted"
grep -q '|com.spin.app|8|lifted_in_use|3$' "$T/d/zygisk_guard_log" || fail "in-use lift: $(tail -3 "$T/d/zygisk_guard_log")"
awk -F'|' -v OFS='|' '$1 == "com.own.app" { $8 = 1 } { print }' "$T/d/zygisk_guard_active" > "$T/a" && mv "$T/a" "$T/d/zygisk_guard_active"
run tick; [ "$(mode com.own.app)" = default ] && grep -q '|com.own.app|7|lifted_expired|' "$T/d/zygisk_guard_log" || fail "the 30-minute hold did not expire"
[ -e "$T/d/zygisk_guard_active" ] && fail "active list not emptied"
h="$T/d/zygisk_guard_hist"
grep -q '^com.ghost.app 1 1 0 1 1 0$' "$h" || fail "history row: $(grep ghost "$h")"
echo boot-2 > "$T/bootid"; led 1 1 1 1 1 20 25 20 25 1; run tick
grep -q '^com.ghost.app 21 26 0 20 25 0$' "$h" && grep -q '^com.busy.app 21 26 0 20 25 0$' "$h" || fail "history across boots: $(grep -E 'ghost|busy' "$h")"
run tick; grep -q '^com.ghost.app 21 26 0 20 25 0$' "$h" || fail "the same boot counted twice"
run status | grep '^suggest|' >/dev/null && fail "suggested before 3 days of history"
sed -i "1s/ [0-9]*\$/ $(( $(date +%s) - 4 * 86400 ))/" "$h"; run tick
out="$(run status)"
printf '%s\n' "$out" | grep -x 'suggest|com.ghost.app|47|40' >/dev/null || fail "ghost not suggested: $out"
printf '%s\n' "$out" | grep 'suggest|com.busy.app' >/dev/null && fail "an app Android calls in use was suggested"
printf '%s\n' "$out" | grep 'suggest|com.whatsapp' >/dev/null && fail "a protected app was suggested"
printf '%s\n' "$out" | grep 'suggest|com.open.app' >/dev/null && fail "an app with top-app starts was suggested"
printf '%s\n' "$out" | grep -x 'bg|com.ghost.app|47|21|26|0' >/dev/null || fail "background history line: $out"
ZG_T="$T" "$T/bin/appops" set com.own.app RUN_ANY_IN_BACKGROUND ignore
[ "$(run ghost-restrict com.own.app)" = result=already_restricted ] && [ "$(mode com.own.app)" = ignore ] || fail "the owner's restriction was taken over"
awk -F'|' -v OFS='|' '$1 == "com.own.app" { $3 = "default" } { print }' "$T/ops" > "$T/o" && mv "$T/o" "$T/ops"
[ "$(run ghost-restrict com.whatsapp)" = result=protected ] && [ "$(run ghost-restrict com.oem.sys)" = result=not_user_app ] && [ "$(run ghost-restrict 'a;b')" = result=bad_request ] || fail "unsafe ghost requests"
[ "$(run ghost-restrict com.ghost.app)" = result=restricted ] && [ "$(mode com.ghost.app)" = ignore ] || fail "ghost restrict"
grep -Eq '^com.ghost.app\|default\|default\|[0-9]+\|47\|4[0-9]\|0$' "$T/d/zygisk_guard_ghost" || fail "ghost record: $(cat "$T/d/zygisk_guard_ghost")"
run status | grep '^suggest|com.ghost.app' >/dev/null && fail "a restricted ghost is still suggested"
run status | grep -Ex 'held\|com.ghost.app\|[0-9]+\|11[0-9]\|-1\|0' >/dev/null || fail "held line: $(run status | grep '^held')"
awk -F'|' -v OFS='|' '$1 == "com.ghost.app" { $4 = $4 - 86400 } { print }' "$T/d/zygisk_guard_ghost" > "$T/g" && mv "$T/g" "$T/d/zygisk_guard_ghost"
led 1 1 1 1 1 23 28 20 25 1; run tick
run status | grep -Ex 'held\|com.ghost.app\|[0-9]+\|11[0-9]\|60\|10' >/dev/null || fail "after-rate: $(run status | grep '^held')"
echo screen=0 > "$T/state"; run tick; echo screen=1 > "$T/state"; run screen_on; run tick
[ "$(mode com.ghost.app)" = ignore ] || fail "a screen edge released a ghost"
led 1 1 1 1 1 23 28 20 25 1; sed -i 's/^\(L\tcom.ghost.app\t23\t28\t\)0/\11/' "$T/run/state.arm64-v8a.tsv"; run tick
[ "$(mode com.ghost.app)" = default ] && grep -q '|com.ghost.app|47|lifted_opened|5$' "$T/d/zygisk_guard_log" || fail "opening the app did not release it: $(tail -2 "$T/d/zygisk_guard_log")"
[ "$(run ghost-restrict com.busy.app)" = result=restricted ] || fail "manual restrict of an unsuggested user app"
[ "$(run ghost-release com.busy.app)" = result=released ] && [ "$(mode com.busy.app)" = default ] || fail "ghost release"
[ "$(run ghost-release com.busy.app)" = result=not_held ] || fail "double release"
run ghost-restrict com.busy.app >/dev/null; out="$(run disable)"
[ "$out" = result=disabled ] && [ "$(mode com.busy.app)" = default ] && [ ! -e "$T/d/zygisk_guard_ghost" ] || fail "disable kept a ghost restriction"
run enable wakers >/dev/null; run ghost-restrict com.busy.app >/dev/null; run restore-all
[ "$(mode com.busy.app)" = default ] || fail "uninstall left a ghost restriction"
ls "$T/d" | grep zygisk_guard >/dev/null && fail "uninstall left files: $(ls "$T/d")"
grep -q 'zygisk_guard_hist' "$ROOT/uninstall.sh" && grep -q 'zygisk_guard_ghost' "$ROOT/uninstall.sh" || fail "uninstall.sh does not remove the history and ghost files"
H="$ROOT/webroot/index.html"
{
  echo "const T = (k, d) => d;"
  for fn in dozePkgOk zygiskGuardParse zygiskGuardClock zygiskGuardDay zygiskGuardTenth zygiskGuardWhy zygiskGuardHeldText; do sed -n "/^function $fn(/,/^}/p" "$H"; done
  cat <<'EOF'
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
const g = zygiskGuardParse(['version=1', 'enabled=1', 'level=loops', 'ghost_min=30', 'ghost_days=3', 'history_days10=41',
  'active|com.spin.app|1793490000|8|loop_on|0|1793491800', 'bg|com.ghost.app|47|21|26|0', 'bg|x y|1|1|1|1',
  'suggest|com.ghost.app|47|40', 'suggest|com.ghost.app;rm|47|40',
  'held|com.busy.app|1793400000|117|60|10', 'held|com.new.app|1793480000|90|-1|2', 'event|1793490000|com.busy.app|47|limited|ghost'].join('\n'));
chk(g.histDays10 === 41 && g.ghostMin === 30 && g.ghostDays === 3, 'head: ' + JSON.stringify(g));
chk(g.active.length === 1 && g.active[0].why === 'loop_on' && g.active[0].until === 1793491800, 'loop_on row: ' + JSON.stringify(g.active));
chk(g.bg.length === 1 && g.bg[0].n === 47 && g.bg[0].off === 21 && g.bg[0].on === 26, 'bg: ' + JSON.stringify(g.bg));
chk(g.suggest.length === 1 && g.suggest[0].days10 === 40, 'suggest: ' + JSON.stringify(g.suggest));
chk(g.held.length === 2 && g.held[1].post10 === -1, 'held: ' + JSON.stringify(g.held));
chk(g.events[0].extra === 'ghost' && zygiskGuardWhy('ghost') === 'app you never open' && zygiskGuardWhy('loop_on') === 'background loop, screen on', 'why');
const t1 = zygiskGuardHeldText(g.held[0]), t2 = zygiskGuardHeldText(g.held[1]);
chk(/11\.7\/day before → 6\/day after$/.test(t1) && /9\/day before · after: still counting$/.test(t2), 'held text: ' + t1 + ' | ' + t2);
process.exit(bad ? 1 : 0);
EOF
} > "$T/g.js"
node "$T/g.js" || fail "WebUI parse/format"
grep -Fq "' ghost-restrict ' : ' ghost-release ') + shQuote(p)" "$H" || fail "the WebUI does not quote the package it sends"
echo "PASS zygisk guard screen-on: background restart loops held 30 min while unseen, lifted on use or expiry and not by screen edges; cross-boot history, never-opened idle apps suggested, one-tap restriction released on open, release, off or uninstall"
)

t_zygisk_aot_runtime() (
# Runtime (fix281): faster app starts from the Zygisk start ledger. The REAL script ranks the
# apps the user opens (top-app starts in the ledger, summed across boots; launches from
# Android's launch log otherwise), reads their ART state, and compiles only the ones without
# AOT code - with bg-dexopt, while charging, screen off and the battery cool - recording the
# cold-start median before and after from the events buffer. Stubs stand in for Android.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_zygisk_aot.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL zygisk aot: $*" >&2; exit 1; }
sh -n "$S" || fail "syntax"
mkdir -p "$T/bin" "$T/d" "$T/run" "$T/pw"
printf 'com.ig.app verify install\ncom.yt.app speed-profile bg-dexopt\ncom.np.app verify install\ncom.mail.app quicken -\n' > "$T/dex"
printf 'com.ig.app\ncom.mail.app\n' > "$T/prof"
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
if [ "$1" = power ]; then echo "  mWakefulness=$(cat "$ZA_T/wake" 2>/dev/null || echo Awake)"; exit 0; fi
if [ "$1" = package ]; then
  echo "Packages:"; echo "  Package [$2] (abc):"
  l="$(grep "^$2 " "$ZA_T/dex")"; [ -n "$l" ] || exit 0
  set -- $l
  echo ""; echo "Dexopt state:"; echo "  [$1]"; echo "    path: /data/app/~~x==/$1-y==/base.apk"
  echo "      arm: [status=run-from-apk] [reason=unknown]"
  echo "      arm64: [status=$2] [reason=$3] [primary-abi]"
  echo "        [location is /data/app/~~x==/$1-y==/oat/arm64/base.odex]"
  echo ""; echo "Compiler stats:"
fi
X
cat > "$T/bin/pm" <<'X'
#!/bin/sh
echo "pm $*" >> "$ZA_T/pm.log"
if [ "$1" = compile ]; then
  for p in "$@"; do :; done
  if grep -qx "$p" "$ZA_T/prof"; then
    awk -v p="$p" '$1 == p { $2 = "speed-profile"; $3 = "cmdline" } { print }' "$ZA_T/dex" > "$ZA_T/dex.t" && mv "$ZA_T/dex.t" "$ZA_T/dex"
  fi
  echo Success
fi
exit 0
X
cat > "$T/bin/logcat" <<'X'
#!/bin/sh
case "$*" in *"-b events"*) cat "$ZA_T/events" 2>/dev/null ;; *) cat "$ZA_T/main" 2>/dev/null ;; esac
X
chmod +x "$T/bin/"*
echo Discharging > "$T/pw/status"; echo 310 > "$T/pw/temp"; echo boot-1 > "$T/bootid"
sleep 3600 & _gov=$!; echo "$_gov" > "$T/govpid"
trap 'kill $_gov 2>/dev/null; rm -rf "$T"' EXIT
echo screen=1 > "$T/state"
led() { printf 'L\tcom.ig.app\t3\t9\t%s\t1\nL\tcom.yt.app\t0\t4\t%s\t0\nL\tcom.np.app\t0\t2\t%s\t0\nL\tcom.mail.app\t1\t1\t%s\t0\nL\tcom.once.app\t0\t1\t1\t0\nL\tcom.ig.app_zygote\t0\t0\t9\t0\n' "$1" "$2" "$3" "$4" > "$T/run/state.arm64-v8a.tsv"; }
run() { PATH="$T/bin:$PATH" ZA_T="$T" MODDIR="$T/mod" ASB_ZA_DIR="$T/d" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZA_POWER="$T/pw" ASB_ZA_BOOTID="$T/bootid" ASB_ZA_STATE="$T/state" ASB_ZA_GOVPID="$T/govpid" ASB_ZA_SYNC=1 sh "$S" "$@"; }
row() { grep "^$1|" "$T/d/zygisk_aot_apps"; }
pmn() { if [ -f "$T/pm.log" ]; then grep -c compile "$T/pm.log"; else echo 0; fi; }
now=$(date +%s)
cat > "$T/events" <<E
$((now-900)).100  1000  1500 I am_proc_start: [0,4001,10201,com.ig.app,next-top-activity,{com.ig.app/com.ig.app.Main}]
$((now-899)).400  1000  1500 I wm_activity_launch_time: [0,111,com.ig.app/.Main,820]
$((now-800)).100  1000  1500 I wm_activity_launch_time: [0,112,com.ig.app/.Main,240]
$((now-700)).100  1000  1500 I am_proc_start: [0,4002,10201,com.ig.app,top-activity,{com.ig.app/com.ig.app.Main}]
$((now-699)).300  1000  1500 I wm_activity_launch_time: [0,113,com.ig.app/.Main,780]
$((now-600)).100  1000  1500 I am_proc_start: [0,4003,10202,com.yt.app,next-top-activity,{com.yt.app/.Home}]
$((now-598)).300  1000  1500 I wm_activity_launch_time: [0,114,com.yt.app/.Home,650]
$((now-500)).100  1000  1500 I am_proc_start: [0,4004,10203,com.svc.app:push,service,{com.svc.app/.Push}]
$((now-499)).100  1000  1500 I wm_activity_launch_time: [0,115,com.svc.app/.Main,90000]
E
led 2 3 2 2
run tick; [ -e "$T/d/zygisk_aot_apps" ] || [ -e "$T/d/zygisk_aot_launch" ] && fail "a disabled tick collected data"
printf 'b boot-1\ncom.old.app_zygote 50 50\n' > "$T/d/zygisk_aot_count"
out="$(run enable)"; [ "$out" = result=enabled ] || fail "enable: $out"
grep -qx "$((now-899))|com.ig.app|820|1" "$T/d/zygisk_aot_launch" && grep -qx "$((now-800))|com.ig.app|240|0" "$T/d/zygisk_aot_launch" \
  && grep -qx "$((now-699))|com.ig.app|780|1" "$T/d/zygisk_aot_launch" || fail "cold/warm launches: $(cat "$T/d/zygisk_aot_launch")"
grep -q 'com.svc.app' "$T/d/zygisk_aot_launch" && fail "a service start or an absurd time was taken as a launch"
[ "$(sed -n 1p "$T/d/zygisk_aot_apps" | cut -d'|' -f1)" = com.yt.app ] || [ "$(sed -n 1p "$T/d/zygisk_aot_apps" | cut -d'|' -f1)" = com.ig.app ] || fail "ranking: $(cat "$T/d/zygisk_aot_apps")"
row com.once.app >/dev/null && fail "an app opened once was listed"
# An app zygote ("<pkg>_zygote", unflagged by the provider) is not an app: neither the live
# ledger row nor a count kept from an older build ranks it.
row com.ig.app_zygote >/dev/null && fail "an app zygote was ranked as an app: $(cat "$T/d/zygisk_aot_apps")"
row com.old.app_zygote >/dev/null && fail "a stored app-zygote count was ranked"
grep -q '_zygote' "$T/d/zygisk_aot_count" && fail "app-zygote count kept: $(cat "$T/d/zygisk_aot_count")"
row com.ig.app | grep '^com.ig.app|3|verify|install|' >/dev/null || fail "ART state of a listed app (2 cold starts, 3 launches in Android's log): $(row com.ig.app)"
row com.yt.app | grep '^com.yt.app|3|speed-profile|bg-dexopt|' >/dev/null || fail "primary-ABI state not preferred: $(row com.yt.app)"
out="$(run status)"
printf '%s\n' "$out" | grep -x 'enabled=1' >/dev/null && printf '%s\n' "$out" | grep -x 'ledger=1' >/dev/null && printf '%s\n' "$out" | grep -x 'launches=4' >/dev/null || fail "status head: $out"
# buildfix45: without ASB_ZA_SYNC the switch answers before the launch scan and ART reads,
# which run detached and still fill the list.
mkdir -p "$T/async/d"; cp "$T/bootid" "$T/async/bootid"
cat > "$T/bin/slowlogcat" <<'X'
#!/bin/sh
sleep 3; exec "$ZA_T/bin/logcat" "$@"
X
chmod +x "$T/bin/slowlogcat"; mkdir -p "$T/async/bin"; ln -s "$T/bin/slowlogcat" "$T/async/bin/logcat"
for f in dumpsys pm; do ln -s "$T/bin/$f" "$T/async/bin/$f"; done
_t0=$(date +%s)
aout="$(PATH="$T/async/bin:$T/bin:$PATH" ZA_T="$T" MODDIR="$T/mod" ASB_ZA_DIR="$T/async/d" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZA_POWER="$T/pw" ASB_ZA_BOOTID="$T/async/bootid" ASB_ZA_STATE="$T/state" ASB_ZA_GOVPID="$T/govpid" sh "$S" enable)"
_t1=$(date +%s)
[ "$aout" = result=enabled ] && [ -f "$T/async/d/zygisk_aot" ] || fail "async enable: $aout"
[ $((_t1 - _t0)) -le 2 ] || fail "async enable waited for the launch scan ($((_t1 - _t0)) s)"
i=0; while [ $i -lt 40 ] && [ ! -s "$T/async/d/zygisk_aot_apps" ]; do sleep 0.25; i=$((i+1)); done
[ -s "$T/async/d/zygisk_aot_apps" ] || fail "the detached refresh did not fill the list"
grep -q '^com.ig.app|' "$T/async/d/zygisk_aot_apps" || fail "detached refresh list: $(cat "$T/async/d/zygisk_aot_apps")"
printf '%s\n' "$out" | grep -x 'app|com.ig.app|3|verify|install|0|-|0|-|2|800|0|0|0|0' >/dev/null || fail "status app row: $out"
run tick; [ "$(pmn)" = 0 ] || fail "compiled with the screen on and no charger"
echo screen=0 > "$T/state"; run tick; [ "$(pmn)" = 0 ] || fail "compiled without a charger"
echo Charging > "$T/pw/status"; rm -f "$T/pw/temp"; run tick; [ "$(pmn)" = 0 ] || fail "compiled with unknown battery temperature"
echo 420 > "$T/pw/temp"; run tick; [ "$(pmn)" = 0 ] || fail "compiled on a warm battery"
mkdir "$T/d/zygisk_aot.lock"; echo "$_gov" > "$T/d/zygisk_aot.lock/pid"; echo 300 > "$T/pw/temp"
run tick; [ "$(pmn)" = 0 ] || fail "a second compile ran beside a live one"
echo 999999 > "$T/d/zygisk_aot.lock/pid"
run tick
grep -qx 'pm compile -r bg-dexopt com.ig.app' "$T/pm.log" && grep -qx 'pm compile -r bg-dexopt com.np.app' "$T/pm.log" \
  && grep -qx 'pm compile -r bg-dexopt com.mail.app' "$T/pm.log" || fail "weak apps not compiled at background priority: $(cat "$T/pm.log")"
grep -q 'com.yt.app' "$T/pm.log" && fail "an app with AOT code was recompiled"
[ -d "$T/d/zygisk_aot.lock" ] && fail "the lock was left behind"
row com.ig.app | grep '^com.ig.app|3|speed-profile|cmdline|[0-9]*|[0-9]*|compiled|[1-9][0-9]*|verify$' >/dev/null || fail "compiled row: $(row com.ig.app)"
row com.np.app | grep '|no_profile|0|verify$' >/dev/null || fail "no-profile row: $(row com.np.app)"
grep -q '|com.ig.app|compiled|verify>speed-profile$' "$T/d/zygisk_aot_log" && grep -q '|com.np.app|no_profile|verify$' "$T/d/zygisk_aot_log" || fail "events: $(cat "$T/d/zygisk_aot_log")"
n1="$(pmn)"; run tick; [ "$(pmn)" = "$n1" ] || fail "a no-profile app was retried before 7 days"
ASB_ZA_RETRY_S=0 run tick >/dev/null; [ "$(pmn)" = "$n1" ] || fail "a second package batch ran in the same charging session"
echo Discharging > "$T/pw/status"; run tick
echo Charging > "$T/pw/status"; ASB_ZA_RETRY_S=0 run tick >/dev/null; [ "$(pmn)" -gt "$n1" ] || fail "no retry in a new charging session after the retry window"
ca="$(row com.ig.app | cut -d'|' -f8)"
printf '%s\n' "$((ca+5)).100  1000  1500 I am_proc_start: [0,4009,10201,com.ig.app,next-top-activity,{com.ig.app/com.ig.app.Main}]" \
  "$((ca+6)).100  1000  1500 I wm_activity_launch_time: [0,119,com.ig.app/.Main,600]" >> "$T/events"
echo screen=1 > "$T/state"; run tick
run status | grep -x "app|com.ig.app|3|speed-profile|cmdline|[0-9]*|compiled|$ca|verify|3|780|2|800|1|600" >/dev/null || fail "before/after medians: $(run status | grep '^app|com.ig')"
echo boot-1 > "$T/bootid"; run tick; grep -qx 'com.ig.app 2 2' "$T/d/zygisk_aot_count" || fail "the same boot was counted twice: $(cat "$T/d/zygisk_aot_count")"
echo boot-2 > "$T/bootid"; led 1 0 0 0; run tick
grep -qx 'com.ig.app 3 1' "$T/d/zygisk_aot_count" && grep -qx 'b boot-2' "$T/d/zygisk_aot_count" || fail "launches across boots: $(cat "$T/d/zygisk_aot_count")"
: > "$T/events"; rm -f "$T/d/zygisk_aot_scan"
printf '%s\n' "$((now+50)).000  1000  1500 I ActivityManager: Start proc 5001:com.main.app/u0a301 for next-top-activity {com.main.app/com.main.app.Home}" \
  "$((now+51)).000  1000  1500 I ActivityTaskManager: Displayed com.main.app/.Home for user 0: +1s20ms" \
  "$((now+90)).000  1000  1500 I ActivityTaskManager: Displayed com.main.app/.Home for user 0: +310ms" > "$T/main"
run tick
grep -qx "$((now+51))|com.main.app|1020|1" "$T/d/zygisk_aot_launch" && grep -qx "$((now+90))|com.main.app|310|0" "$T/d/zygisk_aot_launch" || fail "main-log fallback: $(tail -3 "$T/d/zygisk_aot_launch")"
printf 'com.warm.app 1 1\n' >> "$T/d/zygisk_aot_count"
printf '%s|com.warm.app|300|0\n%s|com.warm.app|280|0\n' "$((now+60))" "$((now+70))" >> "$T/d/zygisk_aot_launch"
ASB_ZA_REFRESH_S=0 run tick
row com.warm.app | grep '^com.warm.app|2|unknown|-|' >/dev/null || fail "an app opened warm twice with one cold start was not ranked by its launches: $(cat "$T/d/zygisk_aot_apps")"
mkdir -p "$T/mod/zygisk"; printf 'v=1\nslow=com.np.app\n' > "$T/mod/zygisk/classes"
ASB_ZA_REFRESH_S=0 run tick
[ "$(sed -n 1p "$T/d/zygisk_aot_apps" | cut -d'|' -f1)" = com.np.app ] || fail "fix286: a slow-starting app is not compiled first: $(cat "$T/d/zygisk_aot_apps")"
row com.np.app | grep '^com.np.app|2|' >/dev/null || fail "fix286: the slow class changed the launch count shown: $(row com.np.app)"
rm -f "$T/mod/zygisk/classes"
echo 999999 > "$T/govpid"; echo screen=1 > "$T/state"; echo Asleep > "$T/wake"
run status | grep -x 'screen=0' >/dev/null || fail "with the governor stopped the screen state did not come from the power service"
out="$(run disable)"; [ "$out" = result=disabled ] && [ ! -e "$T/d/zygisk_aot" ] || fail "disable: $out"
n2="$(pmn)"; ASB_ZA_RETRY_S=0 run tick; [ "$(pmn)" = "$n2" ] || fail "a disabled feature compiled"
printf '%s\n' "$((now+200)).000  1000  1500 I ActivityManager: Start proc 5002:com.scan.app/u0a302 for next-top-activity {com.scan.app/com.scan.app.Home}" \
  "$((now+201)).000  1000  1500 I ActivityTaskManager: Displayed com.scan.app/.Home for user 0: +450ms" > "$T/main"
run scan; grep -qx "$((now+201))|com.scan.app|450|1" "$T/d/zygisk_aot_launch" || fail "fix286: the launch log scan does not run on its own: $(tail -2 "$T/d/zygisk_aot_launch")"
[ "$(pmn)" = "$n2" ] || fail "fix286: the scan compiled"
run restore-all; ls "$T/d" | grep zygisk_aot >/dev/null && fail "uninstall left files: $(ls "$T/d")"
grep -q 'asb_zygisk_aot.sh" tick' "$ROOT/service.sh" || fail "no service tick"
grep -q 'asb_zygisk_aot.sh" restore-all' "$ROOT/uninstall.sh" || fail "uninstall does not clean up"
grep -q 'runtime/asb_zygisk_aot.sh' "$ROOT/.github/workflows/build-test.yml" && grep -q 'runtime/asb_zygisk_aot.sh' "$ROOT/.github/workflows/build-release.yml" || fail "not in the workflow file lists"
grep -q 'launch_art :' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show it"
grep -Fq "const aot = zygiskAotCard(); aot.id = 'zy-aot'; body.appendChild(aot);" "$ROOT/webroot/index.html" && grep -Fq "['aot', 'sh ' + shQuote(MD + '/runtime/asb_zygisk_aot.sh') + ' status']" "$ROOT/webroot/index.html" || fail "the Zygisk page does not read or show it"
H="$ROOT/webroot/index.html"
{
  echo "const T = (k, d) => d;"
  for fn in dozePkgOk zygiskAotParse zygiskAotStrong zygiskAotWeak zygiskAotValue; do sed -n "/^function $fn(/,/^}/p" "$H"; done
  cat <<'EOF'
const out = require('fs').readFileSync(process.argv[2], 'utf8');
const g = zygiskAotParse(out);
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
chk(g.ok && g.enabled === false && g.apps.length >= 3, 'parse: ' + JSON.stringify(g));
const ig = g.apps.filter(a => a.pkg === 'com.ig.app')[0];
chk(ig && ig.filter === 'speed-profile' && ig.result === 'compiled' && ig.pre === 800 && ig.post === 600 && ig.preN === 2, 'compiled app: ' + JSON.stringify(ig));
const v = zygiskAotValue(ig);
chk(/800 → 600/.test(v) && /speed‑profile/.test(v) && !/%\d?s?/.test(v), 'value line: ' + v);
chk(zygiskAotParse('version=1\napp|bad pkg|1|verify|x|0|-|0|-|0|0|0|0|0|0\napp|com.x.y|1|ver;ify|x|0|-|0|-|0|0|0|0|0|0').apps.length === 0, 'unsafe rows rejected');
process.exit(bad ? 1 : 0);
EOF
} > "$T/aot.js"
{ printf 'version=1\nenabled=0\nledger=1\n'; printf 'app|com.ig.app|2|speed-profile|cmdline|%s|compiled|%s|verify|3|780|2|800|1|600\n' "$ca" "$ca"
  printf 'app|com.yt.app|3|speed-profile|bg-dexopt|0|-|0|-|1|650|0|0|0|0\napp|com.np.app|2|verify|install|%s|no_profile|0|verify|0|0|0|0|0|0\n' "$ca"; } > "$T/st.txt"
node "$T/aot.js" "$T/st.txt" || fail "WebUI parse/format"
echo "PASS zygisk aot: ledger-ranked apps without AOT code compiled at background priority only on a cool charger with the screen off, cold-start medians before and after from Android's launch log, bounded retries, clean uninstall"
)

t_zygisk_aot_exclude_runtime() (
# Runtime (V66): a banking app hung on its logo after every night the launch-ART feature compiled
# it on the charger, and the owner asked how to take one app out. The REAL script keeps an owner
# exclusion list: an excluded app is never ranked or compiled again, and if ASB compiled it, its
# compile state is reset to the one Android installed it with. Stubs stand in for Android.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_zygisk_aot.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL zygisk aot exclude: $*" >&2; exit 1; }
sh -n "$S" || fail "syntax"
mkdir -p "$T/bin" "$T/d" "$T/run" "$T/pw" "$T/mod/runtime" "$T/mod/config" "$T/mod/zygisk"
cp "$ROOT/runtime/asb_zygisk.sh" "$T/mod/runtime/asb_zygisk.sh"
printf 'zygisk_enabled=1\nzygisk_mode=observer\nzygisk_hints=0\nzygisk_launch=1\nzygisk_ledger=1\n' > "$T/mod/config/governor.conf"
printf 'com.bank.app verify install\ncom.yt.app speed-profile bg-dexopt\ncom.mail.app quicken -\ncom.np.app verify install\n' > "$T/dex"
printf 'com.bank.app\ncom.mail.app\ncom.np.app\n' > "$T/prof"
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
if [ "$1" = power ]; then echo "  mWakefulness=Asleep"; exit 0; fi
if [ "$1" = package ]; then
  l="$(grep "^$2 " "$ZA_T/dex")"; [ -n "$l" ] || exit 0
  set -- $l
  echo "Dexopt state:"; echo "  [$1]"; echo "      arm64: [status=$2] [reason=$3] [primary-abi]"; echo "Compiler stats:"
fi
X
cat > "$T/bin/pm" <<'X'
#!/bin/sh
echo "pm $*" >> "$ZA_T/pm.log"
if [ "$1" = compile ] && [ "$2" = --reset ]; then
  if grep -qx "$3" "$ZA_T/refuse" 2>/dev/null; then echo "Failure: $3"; exit 1; fi
  awk -v p="$3" '$1 == p { $2 = "verify"; $3 = "install" } { print }' "$ZA_T/dex" > "$ZA_T/dex.t" && mv "$ZA_T/dex.t" "$ZA_T/dex"
  echo Success; exit 0
fi
if [ "$1" = compile ]; then
  for p in "$@"; do :; done
  if grep -qx "$p" "$ZA_T/prof"; then
    awk -v p="$p" '$1 == p { $2 = "speed-profile"; $3 = "cmdline" } { print }' "$ZA_T/dex" > "$ZA_T/dex.t" && mv "$ZA_T/dex.t" "$ZA_T/dex"
  fi
  echo Success
fi
exit 0
X
printf '#!/bin/sh\nexit 0\n' > "$T/bin/logcat"
chmod +x "$T/bin/"*
echo Charging > "$T/pw/status"; echo 300 > "$T/pw/temp"; echo boot-1 > "$T/bootid"; echo screen=0 > "$T/state"
sleep 3600 & _gov=$!; echo "$_gov" > "$T/govpid"
trap 'kill $_gov 2>/dev/null; rm -rf "$T"' EXIT
printf 'L\tcom.bank.app\t3\t9\t6\t1\nL\tcom.yt.app\t0\t4\t5\t0\nL\tcom.mail.app\t1\t1\t4\t0\nL\tcom.np.app\t0\t2\t3\t0\n' > "$T/run/state.arm64-v8a.tsv"
run() { PATH="$T/bin:$PATH" ZA_T="$T" MODDIR="$T/mod" ASB_ZA_DIR="$T/d" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZA_POWER="$T/pw" ASB_ZA_BOOTID="$T/bootid" ASB_ZA_STATE="$T/state" ASB_ZA_GOVPID="$T/govpid" ASB_ZA_SYNC=1 sh "$S" "$@"; }
compiles() { grep -c "^pm compile -r bg-dexopt $1\$" "$T/pm.log" 2>/dev/null || true; }
newcharge() { echo Discharging > "$T/pw/status"; run tick; echo Charging > "$T/pw/status"; ASB_ZA_RETRY_S=0 ASB_ZA_REFRESH_S=0 run tick; }
run enable >/dev/null
echo com.np.app > "$T/d/zygisk_aot_exclude"
run tick
[ "$(compiles com.bank.app)" = 1 ] && [ "$(compiles com.mail.app)" = 1 ] || fail "the batch before any owner exclusion: $(cat "$T/pm.log")"
[ "$(compiles com.np.app)" = 0 ] || fail "an app on the exclusion list was compiled"
grep -q '|com.np.app|' "$T/d/zygisk_aot_apps" && fail "an excluded app took a ranking slot: $(cat "$T/d/zygisk_aot_apps")"
grep -q '^com.bank.app|[0-9]*|speed-profile|' "$T/d/zygisk_aot_apps" || fail "compiled row: $(cat "$T/d/zygisk_aot_apps")"
out="$(run exclude com.bank.app)"
printf '%s\n' "$out" | grep -x 'reset=ok' >/dev/null && printf '%s\n' "$out" | grep -x 'observer_policy=synced' >/dev/null && printf '%s\n' "$out" | grep -x 'result=excluded' >/dev/null || fail "exclude of an app ASB compiled: $out"
grep -qx 'xpkg=com.bank.app' "$T/mod/zygisk/policy" || fail "owner exclusion did not reach the native policy: $(cat "$T/mod/zygisk/policy")"
grep -qx 'pm compile --reset com.bank.app' "$T/pm.log" || fail "the compile state was not reset: $(cat "$T/pm.log")"
grep -q '|com.bank.app|reset|speed-profile>verify$' "$T/d/zygisk_aot_log" || fail "reset event: $(cat "$T/d/zygisk_aot_log")"
grep -q '^com.bank.app|' "$T/d/zygisk_aot_apps" && fail "the excluded app stayed in the list"
st="$(run status)"
printf '%s\n' "$st" | grep -x 'exclude|com.bank.app' >/dev/null && printf '%s\n' "$st" | grep -x 'exclude|com.np.app' >/dev/null || fail "status exclusions: $st"
printf '%s\n' "$st" | grep '^event|[0-9]*|com.bank.app|reset|speed-profile>verify$' >/dev/null || fail "status reset event: $st"
newcharge
[ "$(compiles com.bank.app)" = 1 ] || fail "an excluded app was compiled again in a later charging session: $(cat "$T/pm.log")"
grep -q '^com.bank.app|' "$T/d/zygisk_aot_apps" && fail "a refresh brought the excluded app back"
out="$(run exclude com.yt.app)"
printf '%s\n' "$out" | grep -x 'reset=skipped' >/dev/null || fail "an app ASB never compiled was reset: $out"
grep -q -- '--reset com.yt.app' "$T/pm.log" && fail "Android's own compile was undone"
[ "$(grep -c '^com.bank.app$' "$T/d/zygisk_aot_exclude")" = 1 ] || fail "a duplicate exclusion"
run exclude com.bank.app >/dev/null; [ "$(grep -c '^com.bank.app$' "$T/d/zygisk_aot_exclude")" = 1 ] || fail "excluding twice duplicated the entry"
for badp in '' 'com.x;reboot' '../etc' 'com..x' 'nopkg' '$(id)'; do
  out="$(run exclude "$badp")"; rc=$?
  [ "$rc" = 2 ] && [ "$out" = result=bad_request ] || fail "an unsafe package name was accepted: '$badp' -> $rc $out"
done
out="$(run reset 'com.a;b')"; [ $? = 2 ] && [ "$out" = result=bad_request ] || fail "reset took an unsafe name: $out"
grep -qv '^[A-Za-z0-9_.]*$' "$T/d/zygisk_aot_exclude" && fail "the exclusion list holds an unsafe line: $(cat "$T/d/zygisk_aot_exclude")"
echo com.mail.app > "$T/refuse"
out="$(run exclude com.mail.app)"
printf '%s\n' "$out" | grep -x 'reset=failed' >/dev/null && printf '%s\n' "$out" | grep -x 'result=excluded' >/dev/null || fail "a refused reset: $out"
grep -q '|com.mail.app|reset_failed|speed-profile>speed-profile$' "$T/d/zygisk_aot_log" || fail "refused reset event: $(cat "$T/d/zygisk_aot_log")"
out="$(run include com.bank.app)"
printf '%s\n' "$out" | grep -x 'observer_policy=synced' >/dev/null && printf '%s\n' "$out" | grep -x 'result=included' >/dev/null || fail "include: $out"
grep -qx com.bank.app "$T/d/zygisk_aot_exclude" && fail "include left the entry"
grep -qx 'xpkg=com.bank.app' "$T/mod/zygisk/policy" && fail "include left the native exclusion"
newcharge
[ "$(compiles com.bank.app)" = 2 ] || fail "an app allowed again was not compiled in the next charging session: $(cat "$T/pm.log")"
for p in com.np.app com.yt.app com.mail.app; do run include "$p" >/dev/null; done
[ -e "$T/d/zygisk_aot_exclude" ] && fail "an empty exclusion list was left behind"
# dev46: saving the owner list is not enough. A failed or missing policy writer is an
# explicit partial result, never a success toast; a later successful retry closes the gap.
cp "$T/mod/runtime/asb_zygisk.sh" "$T/zygisk policy.real"
printf '#!/bin/sh\nexit 1\n' > "$T/mod/runtime/asb_zygisk.sh"
out="$(run exclude com.example.policy)"; rc=$?
[ "$rc" = 1 ] && printf '%s\n' "$out" | grep -x 'observer_policy=failed' >/dev/null && printf '%s\n' "$out" | grep -x 'result=partial reason=observer_policy' >/dev/null || fail "policy failure was masked: rc=$rc $out"
grep -qx 'com.example.policy' "$T/d/zygisk_aot_exclude" || fail 'partial result lost the saved owner exclusion'
cp "$T/zygisk policy.real" "$T/mod/runtime/asb_zygisk.sh"
out="$(run exclude com.example.policy)"
printf '%s\n' "$out" | grep -x 'observer_policy=synced' >/dev/null && printf '%s\n' "$out" | grep -x 'result=excluded' >/dev/null || fail "policy retry did not recover: $out"
grep -qx 'xpkg=com.example.policy' "$T/mod/zygisk/policy" || fail 'retry did not publish the exclusion'
run include com.example.policy >/dev/null || fail 'cleanup after policy retry'
mv "$T/mod/runtime/asb_zygisk.sh" "$T/zygisk policy.offline"
out="$(run exclude com.example.missing)"; rc=$?
[ "$rc" = 1 ] && printf '%s\n' "$out" | grep -x 'observer_policy=unavailable' >/dev/null && printf '%s\n' "$out" | grep -x 'result=partial reason=observer_policy' >/dev/null || fail "missing policy writer was masked: rc=$rc $out"
mv "$T/zygisk policy.offline" "$T/mod/runtime/asb_zygisk.sh"
run include com.example.missing >/dev/null || fail 'cleanup after missing policy writer'
run exclude com.np.app >/dev/null
run restore-all; ls "$T/d" | grep zygisk_aot >/dev/null && fail "uninstall left files: $(ls "$T/d")"
grep -q '/data/adb/asb/zygisk_aot_exclude' "$ROOT/uninstall.sh" || fail "uninstall does not remove the exclusion list"
grep -q 'excluded by the owner' "$ROOT/tools/asb_diag.sh" && grep -q 'compile state reset for' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show exclusions and resets"
H="$ROOT/webroot/index.html"
grep -Fq "' ' + action + ' ' + shQuote(pkg)]" "$H" && grep -Fq "zygiskAotPackage('exclude', a.pkg)" "$H" && grep -Fq "zygiskAotPackage('include', p)" "$H" || fail "the WebUI does not offer exclusion with a quoted package"
grep -Fq 'result=partial reason=observer_policy|observer_policy=(failed|unavailable)' "$H" && grep -Fq 'result=(excluded|included)/.test(out) && !policyFailed' "$H" || fail 'the WebUI can still turn a policy partial into a success toast'
{
  echo "const T = (k, d) => d;"
  for fn in dozePkgOk zygiskAotParse; do sed -n "/^function $fn(/,/^}/p" "$H"; done
  cat <<'EOF2'
const g = zygiskAotParse('version=1\nexclude|com.bank.app\nexclude|com.bank.app\nexclude|com.x;y\nexclude|com.a.b|extra\nevent|1700000000|com.bank.app|reset|speed-profile>verify\n');
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
chk(JSON.stringify(g.excluded) === '["com.bank.app"]', 'exclusions parsed once, unsafe rows dropped: ' + JSON.stringify(g.excluded));
chk(g.events.length === 1 && g.events[0].what === 'reset' && g.events[0].detail === 'speed-profile>verify', 'reset event: ' + JSON.stringify(g.events));
process.exit(bad ? 1 : 0);
EOF2
} > "$T/aotx.js"
node "$T/aotx.js" || fail "WebUI parse"
echo "PASS zygisk aot exclude: owner exclusion reaches native policy and is never ranked or compiled again, ASB's own compile is reset (Android's is left alone), failed/missing policy sync is partial and retryable, refused resets are recorded, names are validated, allow-again restores compilation, clean uninstall"
)

t_junk_cleanup_runtime() (
# dev32: the Infirmary cleanup is a fixed, manual owner. It previews metadata and deletes only
# bounded residue classes; ASB temporary reports are never cleanup targets.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/runtime/asb_junk_cleanup.sh"
fail() { echo "FAIL junk cleanup runtime: $*" >&2; exit 1; }
sh -n "$A" || fail "syntax"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
R="$T/root"; S="$T/state"
mkdir -p "$R/data/system/dropbox/sub" "$R/data/tombstones" "$R/data/anr" \
  "$R/cache/environment/sub" "$R/data/system/package_cache" \
  "$R/data/log/gaia/gaialog_history/sub" "$R/cache" "$R/data/backup/pending" \
  "$R/data/local/tmp/google_shelf_controller" "$R/storage/emulated/0/.trash-storage/sub" \
  "$R/storage/emulated/0/Pictures/Screenshots" "$R/storage/emulated/0/ColorOS/ThemeStore" "$T/bin"
printf x > "$R/data/system/dropbox/sub/event.txt"
printf xx > "$R/data/tombstones/tombstone_00"
printf keep > "$R/data/tombstones/other"
printf xxx > "$R/data/anr/traces.txt"
printf xxxx > "$R/cache/environment/sub/env.bin"
printf x > "$R/data/system/package_cache/package.bin"
printf xx > "$R/data/log/gaia/gaialog_history/sub/history.log"
printf xxx > "$R/cache/magisk.log"
printf xxxx > "$R/data/backup/pending/journal1.tmp"
touch -d '2 days ago' "$R/data/backup/pending/journal1.tmp"
printf recent > "$R/data/backup/pending/journal2.tmp"
# dev48 (audit F3): toybox find, which the WebUI's shell uses, compares -mtime +0 as "older
# than 0 seconds" (N x 86400 against raw seconds); GNU and busybox round to whole days. The
# 24-hour barrier is -mmin +1440 in every find; a 23-hour journal must survive on this host too.
printf day > "$R/data/backup/pending/journal3.tmp"
touch -d '23 hours ago' "$R/data/backup/pending/journal3.tmp"
! grep -Eq -- '-(m|a|c)time [+-]?[0-9]+( |$)' "$A" || fail 'a day-unit find test is back; toybox reads it in seconds'
[ "$(grep -c -- "-name 'journal\*.tmp' -mmin +1440 -type f" "$A")" -eq 2 ] || fail 'backup scan and delete do not share the 24-hour barrier'
for n in asb_diag_report.txt asb_full_day.out uninstall.log soterfix.log webui_info.txt google_shelf_ui.html; do
  printf z > "$R/data/local/tmp/$n"
done
printf z > "$R/data/local/tmp/google_shelf_controller/controller.log"
printf keep > "$R/data/local/tmp/oost_test.flag"
printf keep > "$R/data/local/tmp/unknown.bin"
printf keep > "$R/data/local/tmp/google_shelf_controller/settings.conf"
printf x > "$R/storage/emulated/0/.trash-storage/sub/item"
printf xx > "$R/storage/emulated/0/Pictures/Screenshots/.trashed-one"
printf keep > "$R/storage/emulated/0/Pictures/Screenshots/normal.jpg"
printf xxx > "$R/storage/emulated/0/ColorOS/ui crash@2026.txt"
printf xxxx > "$R/storage/emulated/0/ColorOS/system crash@2026.txt.gz"
printf keep > "$R/storage/emulated/0/ColorOS/ThemeStore/settings"
run() { ASB_JUNK_ROOT="$R" ASB_JUNK_STATE_DIR="$S" sh "$A" "$@"; }
out="$(run status)"
grep -Fqx 'junk_cleanup|status|total_count=12|total_bytes=30|failed_categories=0' <<<"$out" || fail "scan total: $out"
[ "$(grep -c '^junk_category|' <<<"$out")" = 10 ] || fail "not all ten categories were returned"
grep -Fq 'junk_category|backup|count=1|bytes=4|state=ready' <<<"$out" || fail "recent journal was not excluded"
! grep -Fq 'junk_category|local|' <<<"$out" || fail "ASB temporary reports reappeared in scan: $out"
grep -Fq 'junk_category|installer|count=1|bytes=1|state=ready' <<<"$out" || fail "package_cache missing: $out"
grep -Fq 'junk_category|dropbox|count=1|bytes=1|state=ready' <<<"$out" || fail "DropBox missing: $out"
grep -Fq 'junk_category|tombstones|count=1|bytes=2|state=ready' <<<"$out" || fail "tombstones missing: $out"
[ -d "$S" ] && fail "a read-only scan created state or a lock"
out="$(run run)"
grep -Fqx 'junk_cleanup|result|state=cleaned|removed_count=12|freed_bytes=30|failed_categories=0' <<<"$out" || fail "cleanup result: $out"
[ "$(grep -c '^junk_category|.*|state=cleaned$' <<<"$out")" = 10 ] || fail "a category did not report cleaned: $out"
for f in \
  data/tombstones/other data/backup/pending/journal2.tmp data/backup/pending/journal3.tmp data/local/tmp/oost_test.flag \
  data/local/tmp/unknown.bin data/local/tmp/google_shelf_controller/settings.conf \
  data/local/tmp/asb_diag_report.txt data/local/tmp/asb_full_day.out data/local/tmp/uninstall.log \
  data/local/tmp/soterfix.log data/local/tmp/webui_info.txt data/local/tmp/google_shelf_ui.html \
  data/local/tmp/google_shelf_controller/controller.log \
  storage/emulated/0/Pictures/Screenshots/normal.jpg storage/emulated/0/ColorOS/ThemeStore/settings; do
  [ -f "$R/$f" ] || fail "protected file removed: $f"
done
for f in data/system/dropbox/sub/event.txt data/tombstones/tombstone_00 data/anr/traces.txt \
  cache/environment/sub/env.bin data/system/package_cache/package.bin cache/magisk.log \
  data/backup/pending/journal1.tmp storage/emulated/0/.trash-storage/sub/item \
  storage/emulated/0/Pictures/Screenshots/.trashed-one 'storage/emulated/0/ColorOS/ui crash@2026.txt' \
  'storage/emulated/0/ColorOS/system crash@2026.txt.gz'; do
  [ ! -e "$R/$f" ] || fail "target survived: $f"
done
out="$(run run)"
grep -Fqx 'junk_cleanup|result|state=empty|removed_count=0|freed_bytes=0|failed_categories=0' <<<"$out" || fail "second run not idempotent: $out"
[ ! -d "$S/run.lock" ] || fail "run lock was not released"

# A pre-existing lock is busy, not a second deletion pass; lock creation failure is explicit.
mkdir -p "$S/run.lock"
printf x > "$R/cache/magisk.log"
out="$(run run)"
grep -Fqx 'junk_cleanup|result|state=busy' <<<"$out" || fail "busy state: $out"
[ -f "$R/cache/magisk.log" ] || fail "busy run still deleted"
rmdir "$S/run.lock"
printf x > "$T/not-a-dir"
out="$(ASB_JUNK_ROOT="$R" ASB_JUNK_STATE_DIR="$T/not-a-dir" sh "$A" run)"
grep -Fqx 'junk_cleanup|result|state=lock_error' <<<"$out" || fail "lock error: $out"
run run >/dev/null

# Force only rm of magisk.log to fail. Other categories must still run and the result must
# name one failed category instead of claiming complete success.
printf x > "$R/data/system/dropbox/new-event"
printf xx > "$R/cache/magisk.log"
cat > "$T/bin/rm" <<'X'
#!/bin/sh
for p in "$@"; do case "$p" in */cache/magisk.log) exit 1 ;; esac; done
exec /bin/rm "$@"
X
chmod +x "$T/bin/rm"
out="$(PATH="$T/bin:$PATH" run run)"
grep -Fqx 'junk_cleanup|result|state=partial|removed_count=1|freed_bytes=1|failed_categories=1' <<<"$out" || fail "partial result: $out"
grep -Fq 'junk_category|logs|removed=0|freed=0|remaining=1|state=partial' <<<"$out" || fail "failed exact file not counted: $out"
[ -f "$R/cache/magisk.log" ] && [ ! -e "$R/data/system/dropbox/new-event" ] || fail "partial fixture result wrong"
run run >/dev/null

# A symlinked category root may not widen deletion to its target.
printf outside > "$T/outside"
mkdir -p "$T/external"
printf outside > "$T/external/event"
ln -s "$T/external" "$R/data/system/dropbox-link"
# Replace a real fixed root with a symlink after its previous successful cleanup.
rmdir "$R/data/system/dropbox/sub" 2>/dev/null || true
rmdir "$R/data/system/dropbox" 2>/dev/null || true
ln -s "$T/external" "$R/data/system/dropbox"
out="$(run status)"
grep -Fq 'junk_category|dropbox|count=0|bytes=0|state=not_readable' <<<"$out" || fail "symlink root not rejected: $out"
out="$(run run)"
grep -Fq 'junk_cleanup|result|state=partial|' <<<"$out" || fail "symlink run not partial: $out"
[ "$(cat "$T/outside")" = outside ] && [ "$(cat "$T/external/event")" = outside ] || fail "symlink target was deleted"
[ -L "$R/data/system/dropbox" ] || fail "symlink itself was removed"
[ "$(cat "$R/data/local/tmp/asb_diag_report.txt")" = z ] || fail "ASB report removed during symlink run"

set +e
out="$(run 'status; rm -rf /' 2>&1)"; rc=$?
set -e
[ "$rc" = 2 ] && grep -Fqx 'junk_cleanup|error|state=unknown_command' <<<"$out" || fail "unknown command was accepted: rc=$rc $out"
for f in service.sh post-fs-data.sh action.sh; do
  grep -Fq 'asb_junk_cleanup' "$ROOT/$f" && fail "persistent/boot integration appeared in $f"
done
python3 - "$A" "$ROOT/webroot/index.html" <<'PY2' || fail "fixed find boundary missing"
import sys
s=open(sys.argv[1], encoding='utf-8').read()
assert 'set -- $' in s  # fixed numeric protocol only; no predicate is evaluated as shell text
assert 'eval ' not in s and 'cat ' not in s and 'grep ' not in s
for token in ('all)', 'tombstones)', 'backup)', 'screenshots)', 'coloros)'):
    assert token in s
for path in ('$R/data/system/package_cache', '$R/data/tombstones', '$R/data/system/dropbox'):
    assert path in s
assert '/data/local/tmp' not in s and '_jc_file_group_begin local' not in s
ui=open(sys.argv[2], encoding='utf-8').read()
assert "'backup','local','trash'" not in ui and "'backup','trash'" in ui
assert s.count('-xdev') >= 11 and "-mmin +1440" in s and "-mtime" not in s
PY2
echo "PASS junk cleanup runtime: ten bounded categories, 12-file scan/delete with exact byte accounting, 24-hour journal barrier, protected files, idempotence, busy/lock/partial states, symlink and unknown-command safety, no worker"
)

t_soter_fix_runtime() (
# dev47: runtime/asb_soter_fix.sh. Status reads the package list and the ROM's init.svc.*soter*
# services; run stops those services, clears only com.tencent.soter.soterserver, starts them
# and reads their state back. Every outcome has its own word; a second run is refused while
# one holds the lock; nothing is written for a status call; no comments in module shell code.
# dev49: the owner saw the repair take effect only on the second run, so one run now makes
# two passes (force-stop, stop and wait stopped, clear, start and wait running), stopping
# early on a refused clear or a service that does not come back. An opt-in flag
# (`auto on|off`) lets service.sh run the same repair once per boot (`boot`).
# dev50: a transient `running` sample is not completion. Each pass now requires a bounded
# run of consecutive running samples, and a crash/restart during stabilization fails honestly.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_soter_fix.sh"
fail() { echo "FAIL soter fix: $*" >&2; exit 1; }
[ -x "$S" ] && [ -x "$ROOT/runtime/asb_pressure_snapshot.sh" ] || fail 'new dev47 helpers lost their executable mode'
for _wf in "$ROOT/.github/workflows/build-test.yml" "$ROOT/.github/workflows/build-release.yml"; do
  for _f in asb_soter_fix.sh asb_pressure_snapshot.sh; do
    [ "$(sed -n '/- name: Normalize executable source script modes/,/- name: Validate required source files/p' "$_wf" | grep -c "runtime/$_f")" -ge 1 ] \
      || fail "$_wf does not restore the executable mode of $_f"
    grep -Fq "\"runtime/$_f\"" "$_wf" || fail "$_wf does not require $_f"
  done
done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/bin" "$T/props"
cat > "$T/bin/getprop" <<'SH'
#!/bin/sh
if [ $# -eq 0 ]; then
  for f in "$PROPS"/init.svc.*; do [ -f "$f" ] && printf '[%s]: [%s]\n' "${f##*/}" "$(cat "$f")"; done
  printf '[ro.build.version.sdk]: [35]\n'
else
  cat "$PROPS/$1" 2>/dev/null
fi
SH
cat > "$T/bin/stop" <<'SH'
#!/bin/sh
echo "stop $1" >> "$LOG"; printf 'stopped' > "$PROPS/init.svc.$1"
SH
cat > "$T/bin/start" <<'SH'
#!/bin/sh
echo "start $1" >> "$LOG"; [ -f "$LOG.nostart" ] || printf 'running' > "$PROPS/init.svc.$1"
SH
cat > "$T/bin/pm" <<'SH'
#!/bin/sh
echo "pm $*" >> "$LOG"
case "$1" in clear) [ -f "$LOG.clearfail" ] && { echo 'Failed'; exit 1; }; echo 'Success' ;; path) echo 'package:/x.apk' ;; esac
SH
cat > "$T/bin/sleep" <<'SH'
#!/bin/sh
if [ -f "$LOG.transient" ] && [ ! -f "$LOG.crashed" ]; then
  printf 'stopped' > "$PROPS/init.svc.vendor.soter"; : > "$LOG.crashed"
fi
exit 0
SH
cat > "$T/bin/am" <<'SH'
#!/bin/sh
echo "am $*" >> "$LOG"
SH
chmod 0755 "$T/bin/"*
printf '1' > "$T/props/sys.boot_completed"; printf 'true' > "$T/props/sys.user.0.ce_available"
printf 'boot-a\n' > "$T/boot_id"; printf '123.45 99.0\n' > "$T/uptime"
export PATH="$T/bin:$PATH" PROPS="$T/props" LOG="$T/log" ASB_SOTER_STATE_DIR="$T/state" ASB_SOTER_PACKAGES_LIST="$T/packages.list" ASB_SOTER_WAIT_STEPS=3 ASB_SOTER_READY_STEPS=2 ASB_SOTER_BOOT_ID="$T/boot_id" ASB_SOTER_UPTIME="$T/uptime" ASB_SOTER_CE_ROOT="$T/ce"
! grep -q '^[[:space:]]*#' <(tail -n +2 "$S") || fail 'comment lines in module shell code'
printf 'com.android.shell 2000 0 /data/user_de/0/com.android.shell\n' > "$T/packages.list"
OUT="$(sh "$S" status)"
[ "$OUT" = 'soter|status|installed=0|services=none|last_time=0|last_result=none|last_trigger=manual|auto=0|boot_state=off|boot_result=none|boot_unlock=0|boot_via=none|boot_time=0|boot_first=none|key_status=unverified|after_sale=required|notify_lang=none' ] || fail "absent status: $OUT"
[ ! -e "$T/state" ] || fail 'status wrote state'
OUT="$(sh "$S" run)"
grep -q '^soter|result|state=not_installed|cleared=0|' <<<"$OUT" || fail "absent run: $OUT"
! grep -q '^pm clear' "$LOG" 2>/dev/null || fail 'cleared an absent package'
printf 'com.tencent.soter.soterserver 10123 0 /data/user/0/com.tencent.soter.soterserver\n' >> "$T/packages.list"
printf 'running' > "$T/props/init.svc.vendor.soter"
OUT="$(sh "$S" status)"
grep -q '^soter|status|installed=1|services=vendor.soter:running|last_time=[0-9]*|last_result=not_installed|last_trigger=manual|auto=0|boot_state=off|' <<<"$OUT" || fail "present status: $OUT"
: > "$LOG"
OUT="$(sh "$S" run)"
[ "$OUT" = 'soter|result|state=done|cleared=1|passes=2|services=vendor.soter:running|key_status=unverified|after_sale=required' ] || fail "done run: $OUT"
_pass1="$(printf 'am force-stop com.tencent.soter.soterserver\nstop vendor.soter\npm clear com.tencent.soter.soterserver\nstart vendor.soter')"
[ "$(grep -v '^pidof' "$LOG")" = "$(printf '%s\n%s' "$_pass1" "$_pass1")" ] || fail "wrong sequence: $(cat "$LOG")"
grep -q ' run trigger=manual result=done passes=2 took=[0-9]*s clear=\[Success\] before=\[services=vendor.soter:running proc=- files=locked\] after=\[services=vendor.soter:running ' "$T/state/log" || fail "run not logged: $(cat "$T/state/log")"
grep -q '^[0-9-]* [0-9:]* up=123s ' "$T/state/log" || fail 'log line lacks time and uptime'
grep -qx 'result=done' "$T/state/last" && grep -qx 'trigger=manual' "$T/state/last" && grep -qx 'passes=2' "$T/state/last" || fail 'result not recorded'
grep -qx 'key_status=unverified' "$T/state/last" && grep -qx 'after_sale=required' "$T/state/last" || fail 'clear was recorded as physical key evidence'
! grep -Eiq 'key_status=(pass|passed|ok)|after_sale=(pass|passed|not_required)' "$S" || fail 'runtime fabricates physical PASS'
[ ! -d "$T/state/run.lock" ] || fail 'lock left behind'
: > "$LOG"; touch "$LOG.clearfail"; OUT="$(sh "$S" run)"; rm -f "$LOG.clearfail"
grep -q '^soter|result|state=clear_failed|cleared=0|passes=1|services=vendor.soter:running|key_status=unverified|after_sale=required$' <<<"$OUT" || fail "clear failure: $OUT"
[ "$(grep -c '^pm clear' "$LOG")" = 1 ] || fail 'a refused clear was repeated'
touch "$LOG.nostart"; OUT="$(sh "$S" run)"; rm -f "$LOG.nostart"
grep -q '^soter|result|state=service_down|cleared=1|passes=1|services=vendor.soter:stopped|key_status=unverified|after_sale=required$' <<<"$OUT" || fail "service down: $OUT"
printf 'running' > "$T/props/init.svc.vendor.soter"; : > "$LOG"; touch "$LOG.transient"
OUT="$(sh "$S" run)"; rm -f "$LOG.transient" "$LOG.crashed"
grep -q '^soter|result|state=service_down|cleared=1|passes=1|services=vendor.soter:stopped|key_status=unverified|after_sale=required$' <<<"$OUT" || fail "transient running was accepted as stable: $OUT"
[ "$(grep -c '^pm clear' "$LOG")" = 1 ] || fail 'an unstable service was silently cleared again'
printf 'running' > "$T/props/init.svc.vendor.soter"
: > "$LOG"; OUT="$(ASB_SOTER_PASSES=1 sh "$S" run)"
[ "$OUT" = 'soter|result|state=done|cleared=1|passes=1|services=vendor.soter:running|key_status=unverified|after_sale=required' ] && [ "$(grep -c '^pm clear' "$LOG")" = 1 ] || fail "single pass: $OUT"
OUT="$(sh "$S" boot)"
grep -q '^soter|result|state=auto_off|cleared=0|passes=0|' <<<"$OUT" || fail "boot ran without the opt-in: $OUT"
[ "$(grep -c '^pm clear' "$LOG")" = 1 ] || fail 'boot without the opt-in cleared data'
[ "$(sh "$S" auto on)" = 'soter|auto|state=1' ] && [ -f "$T/state/auto" ] || fail 'auto on'
grep -q '|auto=1|boot_state=none|' <<<"$(sh "$S" status)" || fail 'status does not show the opt-in'
rm -f "$T/state/last"
: > "$LOG"; OUT="$(sh "$S" boot)"
[ "$(printf '%s\n' "$OUT" | tail -n 1)" = 'soter|result|state=done|cleared=1|passes=2|services=vendor.soter:running|key_status=unverified|after_sale=required' ] || fail "boot run: $OUT"
grep -qx 'trigger=boot' "$T/state/last" || fail 'boot trigger not recorded'
grep -q '|last_result=done|last_trigger=boot|auto=1|boot_state=done|boot_result=done|boot_unlock=0|boot_via=ce_available|' <<<"$(sh "$S" status)" || fail "status lacks the boot trigger: $(sh "$S" status)"
printf 'boot-b\n' > "$T/boot_id"
grep -q '|auto=1|boot_state=none|boot_result=none|' <<<"$(sh "$S" status)" || fail 'a record of an earlier boot is shown as this boot'
printf 'boot-a\n' > "$T/boot_id"
[ "$(sh "$S" auto off)" = 'soter|auto|state=0' ] && [ ! -e "$T/state/auto" ] || fail 'auto off'
set +e; OUT="$(sh "$S" auto maybe)"; rc=$?; set -e
[ "$rc" = 2 ] || fail 'bad auto value accepted'
grep -q 'soter_fix/auto' "$ROOT/service.sh" && grep -q 'asb_soter_fix.sh" boot' "$ROOT/service.sh" || fail 'service.sh does not run the opted-in boot repair'
rm -f "$T/props/init.svc.vendor.soter"; : > "$LOG"
OUT="$(sh "$S" run)"
[ "$OUT" = 'soter|result|state=done_no_service|cleared=1|passes=2|services=none|key_status=unverified|after_sale=required' ] || fail "no service: $OUT"
! grep -q '^st' "$LOG" || fail 'started or stopped a service the ROM does not declare'
mkdir "$T/state/run.lock"; touch "$T/state/run.lock"; OUT="$(sh "$S" run)"
grep -q '^soter|result|state=busy|' <<<"$OUT" || fail "busy: $OUT"
[ -d "$T/state/run.lock" ] || fail 'a busy run removed the holder lock'
touch -d '@1000' "$T/state/run.lock" 2>/dev/null || touch -t 197001010100 "$T/state/run.lock"
OUT="$(sh "$S" run)"
grep -q '^soter|result|state=done_no_service|' <<<"$OUT" || fail "a lock older than 10 minutes blocked the repair: $OUT"
grep -q 'lock older than 10 min removed' "$T/state/log" || fail 'stale lock removal not logged'
[ ! -d "$T/state/run.lock" ] || fail 'lock left behind after the stale-lock run'
rm -f "$T/packages.list"; OUT="$(sh "$S" status)"
grep -q '^soter|status|installed=1|' <<<"$OUT" || fail "pm fallback: $OUT"
set +e; OUT="$(sh "$S" bogus)"; rc=$?; set -e
[ "$rc" = 2 ] && [ "$OUT" = 'soter|error|unknown_command' ] || fail 'unknown command accepted'
grep -q 'soter_fix/run.lock' "$ROOT/post-fs-data.sh" && grep -q 'junk_cleanup/run.lock' "$ROOT/post-fs-data.sh" || fail 'a reboot mid-run leaves a stale lock'
grep -q '^soter|log|empty$' <<<"$(ASB_SOTER_STATE_DIR="$T/none" sh "$S" log)" || fail 'empty log not reported'
[ "$(sh "$S" log 2 | wc -l | tr -d ' ')" = 2 ] || fail 'log tail is not bounded'
echo "PASS soter fix: absent/present status, persistent per-run log, stale-lock recovery, two-pass force-stop/stop/clear/start sequence, bounded service stabilization, transient crash rejection, early stop on refusal or a dead service, opt-in boot repair, done/no-service/down/refused/busy/unknown states, no writes on status, boot-time stale lock removal"
)

t_appops_transport_fallback() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL appops transport fallback: $*" >&2; exit 1; }
mkdir -p "$T/bin"
cat > "$T/bin/appops" <<'SH'
#!/bin/sh
echo 'cmd: Failure calling service appops: Failed transaction (2147483646)'
exit 0
SH
cat > "$T/bin/cmd" <<'SH'
#!/bin/sh
[ "$1" = appops ] || exit 2
shift
printf '%s\n' "$*" >> "$CMD_LOG"
if [ "${1:-}" = get ]; then echo 'WAKE_LOCK: ignore; time=+1m'; else exit 0; fi
SH
chmod 0755 "$T/bin/appops" "$T/bin/cmd"
out="$(PATH="$T/bin:$PATH" CMD_LOG="$T/cmd.log" sh -c '. "$1"; asb_appops get com.example.fitness WAKE_LOCK' sh "$ROOT/runtime/asb_appops.sh")"
[ "$out" = 'WAKE_LOCK: ignore; time=+1m' ] || fail "fallback output: $out"
grep -qx 'get com.example.fitness WAKE_LOCK' "$T/cmd.log" || fail 'cmd appops was not used'
cat > "$T/bin/cmd" <<'SH'
#!/bin/sh
echo 'cmd: Failure calling service appops: Failed transaction (2147483646)'
exit 0
SH
chmod 0755 "$T/bin/cmd"
if PATH="$T/bin:$PATH" sh -c '. "$1"; asb_appops get com.example.fitness WAKE_LOCK' sh "$ROOT/runtime/asb_appops.sh" >/dev/null 2>&1; then
  fail 'two transport failures were parsed as an empty/default op'
fi
grep -Fq 'appops transport unavailable - current WAKE_LOCK mode is unknown' "$ROOT/tools/asb_diag.sh" || fail 'diag still calls transport failure a lapse'
echo 'PASS appops transport: failed Java client falls back to cmd appops; double failure returns unknown instead of default'
)

t_wakelock_fitness_reapply_evidence_runtime() (
# dev48: every asbdiag the owner sent (30 min to 10 h after boot) read "limit lapsed" for all
# three fitness apps, with the same "ASB puts it back 5-10 min after boot" sentence. Whether
# the re-apply ran and was reset later, or this ROM never kept the op, was not recorded. Each
# (re)apply now writes pkg|time|read-back|raw appops line, the diagnostic says which case it is,
# and fitness-status reports how many were not kept so the card stops saying "Enabled".
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL wakelock fitness reapply: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
printf '#!/bin/sh\ncase "$1" in deviceidle) echo false ;; esac\n' > "$T/bin/dumpsys"
printf '#!/bin/sh\nprintf "package:com.renpho.health uid:10489\\n"\n' > "$T/bin/pm"
printf '#!/bin/sh\necho "$*" >> "$AM_LOG"\n' > "$T/bin/am"
cat > "$T/bin/appops" <<'A'
#!/bin/sh
echo "appops $*" >> "$AM_LOG"
case "$1" in
  get) m="$(sed -n "s/^$2 $3 //p" "$OPS" 2>/dev/null | tail -1)"
       if [ -n "$m" ]; then echo "$3: $m; time=+1m"; else echo "No operations."; fi ;;
  set) [ -f "$REFUSE" ] || echo "$2 $3 $4" >> "$OPS" ;;
esac
A
chmod +x "$T/bin/"*
env_run() { OPS="$T/ops" REFUSE="$T/refuse" AM_LOG="$T/am.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" ASB_WL_STATE="$T/state" "$@"; }
fit() { env_run sh "$SRC" fitness >/dev/null 2>&1; }
st() { env_run sh "$SRC" fitness-status 2>/dev/null; }
printf 'wakelock_action=0\nwakelock_fitness=limit\n' > "$T/mod/config/governor.conf"
: > "$T/ops"
fit
grep -qx 'com.renpho.health|default' "$T/d/wakelock_fitness_limited" || f 'first limit not recorded'
grep -Eq '^com\.renpho\.health\|[0-9]+\|ignore\|WAKE_LOCK: ignore; time=\+1m$' "$T/d/wakelock_fitness_reapply" || f "first set not noted: $(cat "$T/d/wakelock_fitness_reapply" 2>/dev/null)"
st | grep -x 'not_kept=0' >/dev/null || f "a kept limit counted as not kept: $(st)"
: > "$T/ops"
fit
grep -Eq '^com\.renpho\.health\|[0-9]+\|ignore\|' "$T/d/wakelock_fitness_reapply" || f 'a successful re-apply after a reset was not noted'
[ "$(grep -c . "$T/d/wakelock_fitness_reapply")" = 1 ] || f 'the evidence file grows instead of keeping one line per app'
: > "$T/ops"; : > "$T/refuse"
fit
grep -Eq '^com\.renpho\.health\|[0-9]+\|default\|No operations\.$' "$T/d/wakelock_fitness_reapply" || f "a re-apply the ROM did not keep was not noted: $(cat "$T/d/wakelock_fitness_reapply")"
st | grep -x 'not_kept=1' >/dev/null || f "not-kept count missing: $(st)"
: > "$T/am.log"; st >/dev/null
grep -q 'appops get com.renpho.health' "$T/am.log" && f 'fitness-status started an appops client for a recorded app'
printf 'wakelock_action=0\nwakelock_fitness=protect\n' > "$T/mod/config/governor.conf"
env_run sh "$SRC" >/dev/null 2>&1
[ -e "$T/d/wakelock_fitness_reapply" ] && f 'evidence kept after protect'
grep -q '/data/adb/asb/wakelock_fitness_reapply' "$ROOT/uninstall.sh" || f 'uninstall leaves the evidence file'
D="$ROOT/tools/asb_diag.sh"
grep -Fq 'limit lapsed again - ASB last put it back at' "$D" && grep -Fq 'not kept by Android - right after ASB set it at' "$D" && grep -Fq 'appops reads now:' "$D" || f 'asbdiag does not tell a later reset from a refused op'
cmp -s "$D" "$ROOT/system/bin/asbdiag" || f 'asbdiag copies differ'
H="$ROOT/webroot/index.html"
grep -Fq "notKept: parseInt(kv.not_kept, 10) || 0," "$H" && grep -Fq "if (_wlFitNotKept > 0) return { cls:'warn', text: T('st_wlf_not_kept', 'ROM does not keep it') };" "$H" || f 'the card still says Enabled for a limit Android did not keep'
[ "$fail" = 0 ] && echo "PASS wakelock fitness reapply: each (re)apply is noted with its read-back, a refused re-apply is counted without an extra appops client, asbdiag tells reset from refusal, protect and uninstall clean up"
exit "$fail"
)

t_kernel_mglru_ttl_runtime() (
# Runtime: the exposed MGLRU generation TTL has one bounded, reversible owner.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel MGLRU TTL: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
printf '2000\n' > "$T/ttl"
run() {
  MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_MGLRU_MIN_TTL_NODE="$T/ttl" sh "$K" "$@"
}
printf 'kernel_mglru_min_ttl=1000\n' > "$T/mod/config/governor.conf"
out="$(run apply kernel_mglru_min_ttl)"
printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|applied|1000|1000|2000' >/dev/null || fail "bounded apply/readback: $out"
[ "$(cat "$T/ttl")" = 1000 ] && [ "$(head -n 1 "$T/state/kernel_mglru_min_ttl.prev")" = 2000 ] || fail 'value or original baseline is wrong'
printf 'kernel_mglru_min_ttl=5000\n' > "$T/mod/config/governor.conf"
set +e; out="$(run apply kernel_mglru_min_ttl)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|invalid_value|5000|unknown|none' >/dev/null || fail "legacy 5000 was not rejected explicitly: $out"
[ "$(cat "$T/ttl")" = 1000 ] && [ "$(head -n 1 "$T/state/kernel_mglru_min_ttl.prev")" = 2000 ] || fail 'rejected TTL changed the live value or original baseline'
set +e; out="$(run status kernel_mglru_min_ttl)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|invalid_value|5000|unknown|none' >/dev/null || fail "invalid TTL status was hidden: $out"
printf '9\n' > "$T/ttl"
printf 'kernel_mglru_min_ttl=stock\n' > "$T/mod/config/governor.conf"
out="$(run apply kernel_mglru_min_ttl)"
printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|restored|stock|2000|none' >/dev/null || fail "exact Stock restore: $out"
[ "$(cat "$T/ttl")" = 2000 ] && [ ! -e "$T/state/kernel_mglru_min_ttl.prev" ] || fail 'restore left the wrong value or baseline'
printf 'kernel_mglru_min_ttl=1000\n' > "$T/mod/config/governor.conf"
rm -f "$T/ttl"
set +e; out="$(run apply kernel_mglru_min_ttl 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_mglru_min_ttl|not_exposed|' >/dev/null || fail "missing interface verdict: $out"
[ ! -e "$T/state/kernel_mglru_min_ttl.prev" ] || fail 'missing interface created restore state'
# The retired mglru_hold path cannot write 0 or bypass the registered owner.
! grep -Eq '(echo|printf).*min_ttl_ms|min_ttl_ms.*(echo|printf)' "$ROOT/runtime/asb_system_tweaks.sh" || fail 'legacy direct min_ttl writer remains'
grep -Fq 'kernel_mglru_min_ttl' "$ROOT/service.sh" || fail 'reinforce path lost the TTL owner'
grep -Fq 'asb_kernel_controls.sh" restore' "$ROOT/uninstall.sh" || fail 'uninstall lost the common exact-restore owner'
mkdir -p "$T/cmod/config" "$T/cmod/runtime"
cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$T/cmod/config/"
cp "$ROOT/runtime/asb_config_safe.sh" "$T/cmod/runtime/"
before="$(sha256sum "$T/cmod/config/governor.conf" | cut -d' ' -f1)"
set +e
MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_mglru_min_ttl 5000 >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -ne 0 ] || fail 'config writer accepted legacy 5000'
[ "$before" = "$(sha256sum "$T/cmod/config/governor.conf" | cut -d' ' -f1)" ] || fail 'rejected legacy 5000 changed config'
set +e
MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_mglru_min_ttl 1 >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -ne 0 ] || fail 'config writer accepted an arbitrary TTL'
python3 - "$ROOT/webroot" <<'PY' || fail 'WebUI still exposes a coerced TTL'
import json, pathlib, sys
w = pathlib.Path(sys.argv[1])
h = (w / 'index.html').read_text(encoding='utf-8')
a = h.index("{ key:'kernel_mglru_min_ttl'")
b = h.index("{ key:'kernel_timer_migration'", a)
assert "opts:['stock','1000','2000']" in h[a:b]
en = json.loads((w / 'i18n' / 'en.json').read_text(encoding='utf-8'))
def find(x, key):
    if isinstance(x, dict):
        if key in x: return x[key]
        for v in x.values():
            r = find(v, key)
            if r is not None: return r
    return None
assert set(en['optFor']['kernel_mglru_min_ttl']) == {'stock', '1000', '2000'}
PY
echo 'PASS kernel MGLRU TTL: fixed node, strict bounded values, stable baseline, exact restore, explicit invalid_value and no legacy direct writer'
)

t_kernel_controls_kernel_bound_baseline_dev55() (
# dev55: a captured kernel baseline belongs to the kernel build it was read from (uname -r and -v
# in a .kid sidecar). After a kernel flash the old value is not written into the new kernel:
# the next apply re-captures this kernel's own value, and Stock with only a foreign baseline is
# reported as stock_unowned without a write. A pre-dev55 baseline without a sidecar is adopted.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel-bound baseline: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
run() { MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_MGLRU_MIN_TTL_NODE="$T/ttl" ASB_KC_KERNEL_ID="$KID" sh "$K" "$@"; }
P="$T/state/kernel_mglru_min_ttl.prev"
KID='6.12.23-a|#1 SMP PREEMPT Mon Nov 10'
printf '2000\n' > "$T/ttl"; printf 'kernel_mglru_min_ttl=1000\n' > "$T/mod/config/governor.conf"
out="$(run apply kernel_mglru_min_ttl)"
printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|applied|1000|1000|2000' >/dev/null || fail "first capture: $out"
[ "$(head -n 1 "$P")" = 2000 ] && [ "$(sed -n '2p' "$P")" = "$KID" ] || fail 'baseline or kernel id not recorded'
KID='6.12.23-b|#1 SMP PREEMPT Fri Nov 14'
printf '0\n' > "$T/ttl"
out="$(run status kernel_mglru_min_ttl)"
printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|writable|1000|0|none' >/dev/null || fail "status shows a foreign baseline: $out"
out="$(run apply kernel_mglru_min_ttl)"
printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|applied|1000|1000|0' >/dev/null || fail "new kernel not re-captured: $out"
[ "$(head -n 1 "$P")" = 0 ] && [ "$(sed -n '2p' "$P")" = "$KID" ] || fail 'baseline not bound to the new kernel'
printf 'kernel_mglru_min_ttl=stock\n' > "$T/mod/config/governor.conf"
out="$(run apply kernel_mglru_min_ttl)"
printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|restored|stock|0|none' >/dev/null || fail "same-kernel restore: $out"
[ ! -e "$P" ] && [ ! -e "$P.kid" ] || fail 'restore left state behind'
printf 'kernel_mglru_min_ttl=2000\n' > "$T/mod/config/governor.conf"
run apply kernel_mglru_min_ttl >/dev/null
KID='6.12.23-c|#2 SMP PREEMPT Sat Nov 15'
printf '7\n' > "$T/ttl"
printf 'kernel_mglru_min_ttl=stock\n' > "$T/mod/config/governor.conf"
out="$(run apply kernel_mglru_min_ttl)"
printf '%s\n' "$out" | grep -x 'kernel_mglru_min_ttl|stock_unowned|stock|unknown|none' >/dev/null || fail "foreign baseline restored: $out"
[ "$(cat "$T/ttl")" = 7 ] || fail 'a baseline from another kernel was written into this one'
[ ! -e "$P" ] && [ ! -e "$P.kid" ] || fail 'foreign baseline kept'
printf '2000\n' > "$P"
KID='6.12.23-d|#1'
printf 'kernel_mglru_min_ttl=1000\n' > "$T/mod/config/governor.conf"
if run apply kernel_mglru_min_ttl > "$T/unbound"; then fail 'untagged baseline accepted'; fi
[ "$(cat "$T/ttl")" = 7 ] || fail 'untagged baseline changed live state'
printf '2000\n' > "$T/ttl"; rm -f "$P" "$P.kid"; out="$(MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_MGLRU_MIN_TTL_NODE="$T/ttl" sh "$K" apply kernel_mglru_min_ttl)"
[ -s "$P" ] && grep -Fq "$(uname -r)" "$P" || fail "default kernel id is not uname-based: $(sed -n '2p' "$P" 2>/dev/null)"
echo 'PASS kernel-bound baseline: kernel id sidecar, re-capture after a kernel change, no foreign restore, legacy baseline adopted, status hides a foreign value'
)

t_diag_kernel_controls_readable_runtime() (
# dev48 (audit F1): asbdiag printed the helper's raw pipe records, so the hrtimer row ("covered
# by timer migration") read like a second, separate control. Each control is one readable line
# now; the covered row says it is the same mechanism with one write. Section 10 no longer offers
# the OP12 tuning hint for shipped rails that device-adaptive bounds replaced at start.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
D="$ROOT/tools/asb_diag.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL diag kernel controls: $*" >&2; exit 1; }
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
{
  printf '%s\n' 'NOTE() { printf "%s\n" "$*"; }'
  sed -n "/^  while IFS='|' read -r _kc_k _kc_s _kc_m _kc_l _kc_b; do\$/,/^  done <<EOF_KC_DIAG\$/p" "$D" | sed '$d'
  printf '%s\n' '  done <<EOF_KC_DIAG' 'mglru_mode|writable|smart|0x0003|0x0003' 'kernel_hrtimer_migration|covered_by_timer_migration|auto|0|none' \
    'kernel_sched_nr_migrate|not_exposed|4|unknown|none' 'kernel_usb_autosuspend|readback_mismatch|on|5|2' 'EOF_KC_DIAG'
} > "$T/kc.sh"
[ "$(grep -c 'kernel_control' "$T/kc.sh")" -ge 4 ] || fail 'diagnostic block not found'
OUT="$(sh "$T/kc.sh")"
printf '%s\n' "$OUT" | grep -x 'kernel_control: mglru_mode = smart  ·  kernel: 0x0003  ·  ASB baseline: 0x0003' >/dev/null || fail "writable line: $OUT"
printf '%s\n' "$OUT" | grep '^kernel_control: kernel_hrtimer_migration = auto  ·  no separate node on this kernel - the timer migration control above is the one mechanism and the one write' >/dev/null || fail "covered line: $OUT"
printf '%s\n' "$OUT" | grep -x 'kernel_control: kernel_sched_nr_migrate = 4  ·  interface not exposed by this kernel - nothing written' >/dev/null || fail "not exposed line: $OUT"
printf '%s\n' "$OUT" | grep -x 'kernel_control: kernel_usb_autosuspend = on  ·  readback_mismatch  ·  kernel: 5  ·  ASB baseline: 2' >/dev/null || fail "other state line: $OUT"
! printf '%s\n' "$OUT" | grep '|' >/dev/null || fail "raw pipe records still printed: $OUT"
grep -Fq 'not in force on this phone: the governor loaded ${_dba} device-adaptive value(s) at start' "$D" || fail 'shipped rails are still presented as the live caps'
echo "PASS diag kernel controls: one readable line per control, hrtimer explained as the same mechanism, shipped rails marked as fallback when device bounds are live"
)

t_soter_boot_sequence_dev59() (
# dev57: the opted-in boot repair waits for the first unlock instead of running 45 s after
# boot_completed (the SOTER server app is not direct-boot aware). dev59: the owner still had
# to press the button after every reboot, and nothing on the phone said whether the boot run
# had happened. The whole boot sequence now lives in asb_soter_fix.sh `boot` and leaves
# evidence: a persistent per-boot record (boot_id) shown by `status`, a log line for every
# phase, a verification pass a few minutes later (stopped services restarted, SOTER logcat
# lines kept), and a notification text the WebUI stores in the user's language. The unlock is
# detected by sys.user.0.ce_available or (every 60 s) by RUNNING_UNLOCKED. A pre-existing
# credential-encrypted data directory alone is not unlock evidence and must not start repair.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_soter_fix.sh"
fail() { echo "FAIL soter boot sequence: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/bin" "$T/props" "$T/ce"
cat > "$T/bin/getprop" <<'SH'
#!/bin/sh
if [ $# -eq 0 ]; then
  for f in "$PROPS"/init.svc.*; do [ -f "$f" ] && printf '[%s]: [%s]\n' "${f##*/}" "$(cat "$f")"; done
  exit 0
fi
if [ "$1" = sys.user.0.ce_available ] && [ -f "$Q/unlock_at" ]; then
  n=$(cat "$Q/polls" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$Q/polls"
  [ "$n" -ge "$(cat "$Q/unlock_at")" ] && { echo true; exit 0; }
  exit 0
fi
cat "$PROPS/$1" 2>/dev/null
SH
cat > "$T/bin/sleep" <<'SH'
#!/bin/sh
echo "sleep $1" >> "$Q/log"
if [ "$1" = "$VERIFY" ] && [ -f "$Q/crash_before_verify" ]; then printf 'stopped' > "$PROPS/init.svc.vendor.soter"; fi
if [ "$1" = "${ASB_SOTER_SETTLE:-90}" ] && [ -f "$Q/relock_during_settle" ]; then printf '9999
' > "$Q/unlock_at"; rm -f "$Q/am_unlocked"; fi
if [ "$1" = "${ASB_SOTER_RETRY_WAIT:-60}" ]; then
  [ -f "$Q/auto_off_between" ] && rm -f "$Q/state/auto"
  if [ -f "$Q/relock_between" ]; then printf '9999\n' > "$Q/unlock_at"; rm -f "$Q/am_unlocked"; fi
fi
if [ -f "$Q/dir_at" ]; then
  n=$(cat "$Q/sleeps" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$Q/sleeps"
  [ "$n" -ge "$(cat "$Q/dir_at")" ] && mkdir -p "$CE/com.tencent.soter.soterserver/shared_prefs"
fi
exit 0
SH
cat > "$T/bin/am" <<'SH'
#!/bin/sh
echo "am $*" >> "$Q/log"
[ "$1" = get-started-user-state ] && [ -f "$Q/am_unlocked" ] && echo 'RUNNING_UNLOCKED'
exit 0
SH
cat > "$T/bin/pm" <<'SH'
#!/bin/sh
echo "pm $*" >> "$Q/log"
case "$1" in clear)
  r="$(head -n 1 "$Q/clear" 2>/dev/null)"; sed -i 1d "$Q/clear" 2>/dev/null
  [ "$r" = fail ] && { echo 'Failed'; exit 1; }; echo 'Success' ;;
esac
SH
cat > "$T/bin/stop" <<'SH'
#!/bin/sh
echo "stop $1" >> "$Q/log"; printf 'stopped' > "$PROPS/init.svc.$1"
SH
cat > "$T/bin/start" <<'SH'
#!/bin/sh
echo "start $1" >> "$Q/log"; printf 'running' > "$PROPS/init.svc.$1"
SH
cat > "$T/bin/cmd" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$Q/notify"
SH
cat > "$T/bin/logcat" <<'SH'
#!/bin/sh
printf '11-15 10:00:01.000  1234  1240 E Soter   : ask generation failed|code=-1\n11-15 10:00:02.000  1234  1240 I Other   : unrelated\n'
SH
cat > "$T/bin/pidof" <<'SH'
#!/bin/sh
echo 4321
SH
chmod 0755 "$T/bin/"*
printf 'com.tencent.soter.soterserver 10123 0 /data/user/0/com.tencent.soter.soterserver\n' > "$T/packages.list"
printf 'boot-1\n' > "$T/boot_id"; printf '88.2 1.0\n' > "$T/uptime"
export PATH="$T/bin:$PATH" PROPS="$T/props" Q="$T" CE="$T/ce" VERIFY=7 \
  ASB_SOTER_STATE_DIR="$T/state" ASB_SOTER_PACKAGES_LIST="$T/packages.list" ASB_SOTER_CE_ROOT="$T/ce" \
  ASB_SOTER_BOOT_ID="$T/boot_id" ASB_SOTER_UPTIME="$T/uptime" ASB_SOTER_WAIT_STEPS=2 ASB_SOTER_READY_STEPS=1 \
  ASB_SOTER_SETTLE=5 ASB_SOTER_RETRY_WAIT=6 ASB_SOTER_VERIFY_WAIT=7 ASB_SOTER_UNLOCK_STEP=5 ASB_SOTER_UNLOCK_MAX=120
! grep -q '^[[:space:]]*#' <(tail -n +2 "$S") || fail 'comment lines in module shell code'
reset_case() {
  rm -rf "$T/state" "$T/ce"; mkdir -p "$T/state" "$T/ce"; : > "$T/state/auto"
  rm -f "$T/log" "$T/notify" "$T/polls" "$T/sleeps" "$T/unlock_at" "$T/dir_at" "$T/am_unlocked" "$T/crash_before_verify" "$T/relock_during_settle" "$T/auto_off_between" "$T/relock_between" "$T/clear"
  printf '1' > "$T/props/sys.boot_completed"; printf 'running' > "$T/props/init.svc.vendor.soter"; : > "$T/log"
}
reset_case; printf '4\n' > "$T/unlock_at"
OUT="$(sh "$S" boot)"
[ "$(printf '%s\n' "$OUT" | tail -n 1)" = 'soter|result|state=done|cleared=1|passes=2|services=vendor.soter:running|key_status=unverified|after_sale=required' ] || fail "prop unlock: $OUT"
[ "$(grep -c '^pm clear' "$T/log")" = 4 ] || fail 'successful boot did not make two bounded two-clear passes'
[ "$(grep -c '^sleep 5$' "$T/log")" -ge 4 ] || fail "settle/polls: $(cat "$T/log")"
awk '/^sleep 5$/{s=NR} /^pm clear/{if(!c)c=NR} END{exit !(s && c && s < c)}' "$T/log" || fail 'repair ran before the settle'
grep -q 'boot: unlocked 15s after boot_completed (via ce_available); repair in 5s' "$T/state/log" || fail "unlock log: $(cat "$T/state/log")"
[ "$(grep -c 'run trigger=boot result=done passes=2' "$T/state/log")" = 2 ] || fail 'two automatic boot passes not logged'
grep -q 'boot: first automatic pass done, second pass in 6s; key_status=unverified' "$T/state/log" || fail 'second automatic pass not scheduled honestly'
grep -q 'boot: verify 7s later services=vendor.soter:running proc=4321 files=' "$T/state/log" || fail "verify log: $(cat "$T/state/log")"
grep -q 'logcat: 11-15 10:00:01.000  1234  1240 E Soter   : ask generation failed code=-1' "$T/state/log" || fail 'SOTER logcat line not kept (or the separator survived)'
! grep -q 'unrelated' "$T/state/log" || fail 'unrelated logcat lines kept'
grep -qx 'boot_id=boot-1' "$T/state/boot" && grep -qx 'state=done' "$T/state/boot" && grep -qx 'result=done' "$T/state/boot" || fail "boot record: $(cat "$T/state/boot")"
grep -q '|boot_state=done|boot_result=done|boot_unlock=15|boot_via=ce_available|boot_time=[0-9]*|boot_first=done|key_status=unverified|after_sale=required|' <<<"$(sh "$S" status)" || fail "status boot fields: $(sh "$S" status)"
grep -q '^notification post -S bigtext -t SOTER asb_soter The automatic SOTER reset and service restart completed, but the physical key is unverified. Check AfterSale, Key Status, SOTER key.' "$T/notify" || fail "default notification: $(cat "$T/notify" 2>/dev/null)"
grep -q 'trigger=boot' "$T/state/last" || fail 'trigger not recorded'
reset_case; mkdir -p "$T/ce/com.tencent.soter.soterserver/shared_prefs"; printf '3\n' > "$T/dir_at"; touch "$T/am_unlocked"
OUT="$(sh "$S" texts ru 'Ремонт SOTER' 'SOTER восстановлен|снова' 'Не удалось')"
[ "$OUT" = 'soter|texts|state=1' ] || fail "texts: $OUT"
grep -q '|notify_lang=ru$' <<<"$(sh "$S" status)" || fail 'stored language not reported'
OUT="$(sh "$S" boot)"
grep -q 'via user_state' "$T/state/log" || fail "authoritative unlock not detected with a pre-existing CE directory: $(cat "$T/state/log")"
! grep -q 'via ce_storage' "$T/state/log" || fail 'CE directory existence was still treated as unlock evidence'
grep -q 'unlocked 60s after' "$T/state/log" || fail 'CE directory existence started the settle before authoritative unlock'
grep -qx 'notification post -S bigtext -t Ремонт SOTER asb_soter SOTER восстановлен снова' "$T/notify" || fail "localized notification: $(cat "$T/notify")"
reset_case; printf '1\n' > "$T/unlock_at"; printf 'fail\nok\nok\n' > "$T/clear"
OUT="$(sh "$S" boot)"
[ "$(printf '%s\n' "$OUT" | tail -n 1)" = 'soter|result|state=done|cleared=1|passes=2|services=vendor.soter:running|key_status=unverified|after_sale=required' ] || fail "retry result: $OUT"
grep -q 'boot: first automatic pass clear_failed, second pass in 6s; key_status=unverified' "$T/state/log" && grep -qx 'sleep 6' "$T/log" || fail 'no bounded retry'
grep -qx 'first=clear_failed' "$T/state/boot" || fail 'first try not recorded'
reset_case; printf '1\n' > "$T/unlock_at"; printf 'fail\nfail\n' > "$T/clear"
OUT="$(sh "$S" boot)"
[ "$(grep -c '^pm clear' "$T/log")" = 2 ] || fail 'retry is not bounded to one'
grep -q 'asb_soter The automatic SOTER repair did not finish' "$T/notify" || fail 'failure notification missing'
reset_case; printf '1\n' > "$T/unlock_at"; touch "$T/auto_off_between"
OUT="$(sh "$S" boot)"
[ "$(grep -c '^pm clear' "$T/log")" = 2 ] || fail 'second pass ran after automatic repair was switched off'
grep -q 'second pass skipped because automatic repair was switched off' "$T/state/log" || fail 'auto-off second-pass guard not logged'
reset_case; printf '1\n' > "$T/unlock_at"; touch "$T/relock_between"
OUT="$(sh "$S" boot)"
[ "$(grep -c '^pm clear' "$T/log")" = 2 ] || fail 'second pass ran after CE storage was locked again'
grep -q 'second pass skipped because CE storage was locked again' "$T/state/log" || fail 'relock second-pass guard not logged'
reset_case; printf '9999\n' > "$T/unlock_at"; touch "$T/am_unlocked"
OUT="$(sh "$S" boot)"
grep -q 'via user_state' "$T/state/log" && grep -q '^am get-started-user-state 0$' "$T/log" || fail "activity-manager unlock: $(cat "$T/state/log")"
grep -q 'unlocked 60s after' "$T/state/log" || fail 'activity manager not asked once a minute'
reset_case; printf '9999\n' > "$T/unlock_at"
OUT="$(sh "$S" boot)"
grep -q '^soter|result|state=no_unlock|' <<<"$OUT" || fail "give-up: $OUT"
! grep -q '^pm clear' "$T/log" || fail 'repaired while the phone stayed locked'
grep -qx 'state=skipped' "$T/state/boot" && grep -qx 'result=no_unlock' "$T/state/boot" || fail 'skip not recorded'
reset_case; printf '1\n' > "$T/unlock_at"; touch "$T/crash_before_verify"
OUT="$(sh "$S" boot)"
grep -q 'restarted stopped service(s) vendor.soter' "$T/state/log" && [ "$(cat "$T/props/init.svc.vendor.soter")" = running ] || fail 'verify did not restart a stopped service'
reset_case; rm -f "$T/state/auto"; printf '1\n' > "$T/unlock_at"
OUT="$(sh "$S" boot)"
grep -q '^soter|result|state=auto_off|' <<<"$OUT" && [ ! -s "$T/log" ] || fail 'ran without the opt-in'
python3 - "$ROOT/service.sh" <<'PY' || fail 'service.sh boot block'
import sys
s = open(sys.argv[1], encoding='utf-8').read()
a = s.index('(\n  [ -f /data/adb/asb/soter_fix/auto ]')
b = s.index('\n) &\n', a)
blk = s[a:b]
assert 'asb_soter_fix.sh" boot' in blk and 'sleep' not in blk and 'getprop' not in blk, blk
PY
python3 - "$ROOT/webroot/i18n" <<'PY' || fail 'note does not say the repair waits for the unlock'
import json, sys, pathlib
en = json.load(open(pathlib.Path(sys.argv[1]) / 'en.json', encoding='utf-8'))
assert 'unlock' in en['soter_auto_note'], en['soter_auto_note']
ru = json.load(open(pathlib.Path(sys.argv[1]) / 'ru.json', encoding='utf-8'))
assert 'разблокир' in ru['soter_auto_note'], ru['soter_auto_note']
PY
# buildfix12: start the first bounded automatic pass 90 s after unlock instead of making the
# user wait ten minutes and then repair manually. A second automatic pass follows after 60 s;
# neither clear nor a running service is represented as a physical AfterSale PASS.
reset_case; printf '1\n' > "$T/unlock_at"
( unset ASB_SOTER_SETTLE; sh "$S" boot >/dev/null )
grep -qx 'sleep 90' "$T/log" || fail "default settle after the unlock is not 90 s: $(grep '^sleep' "$T/log" | tr '\n' ' ')"
grep -q 'repair in 90s' "$T/state/log" || fail 'the boot log does not say when the repair runs'
grep -q '^SETTLE="${ASB_SOTER_SETTLE:-90}"$' "$S" || fail 'settle default'
reset_case; printf '1\n' > "$T/unlock_at"
sh "$S" run >/dev/null
: > "$T/log"
OUT="$(sh "$S" boot)"
grep -q '^soter|result|state=skipped_recent_manual|' <<<"$OUT" || fail "manual repair did not supersede the pending boot repair: $OUT"
! grep -q '^pm clear' "$T/log" || fail 'boot repair cleared SOTER again after a manual repair in the same boot'
grep -q '|boot_state=skipped|boot_result=recent_manual|' <<<"$(sh "$S" status)" || fail 'manual-skip boot state is not visible'
grep -q '^boot_id=boot-1$' "$T/state/last" && grep -q '^up=' "$T/state/last" || fail 'manual repair lacks same-boot evidence'
echo 'PASS soter boot sequence: first unlock gates two bounded automatic passes (90 s settle, 60 s separation), auto-off/relock guards before pass two, clear/service completion kept distinct from unverified physical AfterSale PASS, per-boot evidence, bounded verification and localized notification'
)

t_camera_tools_flags_dev60() (
# dev60: the Config hub counts the two Camera Tools cards. `flags` answers from the two state
# files only, without probing USB, packages or ART, so the hub can ask it on every open.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_camera_tools.sh"
fail() { echo "FAIL camera tools flags: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
f() { env -i PATH="$T/none" ASB_CAMTOOLS_STATE="$T/state" ASB_CAMTOOLS_RUN="$T/run" /bin/sh "$S" flags; }
[ "$(f)" = 'camtools|flags|webcam=0|launch=0' ] || fail "no state dir: $(f)"
mkdir -p "$T/state"; touch "$T/state/webcam"
[ "$(f)" = 'camtools|flags|webcam=1|launch=0' ] || fail "webcam: $(f)"
touch "$T/state/launch"; rm -f "$T/state/webcam"
[ "$(f)" = 'camtools|flags|webcam=0|launch=1' ] || fail "launch: $(f)"
[ ! -e "$T/run" ] && [ ! -e "$T/state/log" ] || fail 'flags wrote state'
grep -q "'sh ' + shQuote(CAMTOOLS_SCRIPT) + ' flags'" "$ROOT/webroot/index.html" || fail 'the hub does not ask for the flags'
echo 'PASS camera tools flags: state-file answer for the hub count, no probes, no writes'
)

t_camera_tools_dev59() (
# dev59: Camera Tools. runtime/asb_camera_tools.sh owns two opt-in features. USB webcam:
# Android's own webcam service streams through the kernel's UVC gadget driver once
# ro.usb.uvc.enabled is true (set from post-fs-data) and a uvc.0 function with descriptors
# exists in the USB gadget; start/stop switch the USB functions and restore the previous ones.
# Fast camera start: ART speed compilation of the app the camera intent resolves to, a reset
# back to Android's default, a boot re-check after app updates, and a cold-launch measurement
# (am start -W -S) kept as history. No comments in module shell code.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_camera_tools.sh"
fail() { echo "FAIL camera tools: $*" >&2; exit 1; }
[ -x "$S" ] || fail 'not executable'
! grep -q '^[[:space:]]*#' <(tail -n +2 "$S") || fail 'comment lines in module shell code'
T="$(mktemp -d)"; trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/bin" "$T/props" "$T/cfg/g1/functions/mtp.gs0" "$T/state" "$T/run"
: > "$T/cfg/g1/UDC"; printf 'a600000.dwc3\n' > "$T/cfg/g1/UDC"
cat > "$T/bin/getprop" <<'SH'
#!/bin/sh
cat "$PROPS/$1" 2>/dev/null
SH
cat > "$T/bin/resetprop" <<'SH'
#!/bin/sh
echo "resetprop $*" >> "$Q/log"
case "$1" in
  -n) printf '%s' "$3" > "$PROPS/$2" ;;
  --delete) rm -f "$PROPS/$2" ;;
esac
SH
cat > "$T/bin/pm" <<'SH'
#!/bin/sh
echo "pm $*" >> "$Q/log"
case "$1 $2" in
  'list packages') [ "${3:-}" = -d ] && [ -f "$Q/app_disabled" ] && echo 'package:com.android.DeviceAsWebcam'; exit 0 ;;
  'art dump') printf '[%s]\n  path: /x/base.apk\n    arm64: [status=%s] [reason=x]\n' "$3" "$(cat "$Q/filter")"; exit 0 ;;
esac
case "$1" in enable) rm -f "$Q/app_disabled" ;; disable-user) : > "$Q/app_disabled" ;; esac
exit 0
SH
cat > "$T/bin/svc" <<'SH'
#!/bin/sh
echo "svc $*" >> "$Q/log"
case "$2" in
  getFunctions) cat "$Q/usb" ;;
  setFunctions) if [ "${3:-}" = uvc ] && [ -f "$Q/hal_refuses" ]; then :; else printf '%s\n' "${3:-none}" > "$Q/usb"; fi ;;
esac
SH
cat > "$T/bin/cmd" <<'SH'
#!/bin/sh
echo "cmd $*" >> "$Q/log"
case "$*" in
  'package resolve-activity --brief -a android.media.action.STILL_IMAGE_CAMERA') printf 'priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true\ncom.oplus.camera/.Camera\n' ;;
  'package compile -m speed -f com.oplus.camera') [ -f "$Q/compile_fails" ] && { echo 'Failure: x'; exit 1; }; printf 'speed' > "$Q/filter"; echo Success ;;
  'package compile --reset com.oplus.camera') printf 'speed-profile' > "$Q/filter"; echo Success ;;
esac
SH
cat > "$T/bin/am" <<'SH'
#!/bin/sh
echo "am $*" >> "$Q/log"
printf 'Starting: Intent { cmp=com.oplus.camera/.Camera }\nStatus: ok\nLaunchState: COLD\nActivity: com.oplus.camera/.Camera\nTotalTime: %s\nWaitTime: 900\nComplete\n' "$(cat "$Q/ms")"
SH
cat > "$T/bin/sleep" <<'SH'
#!/bin/sh
exit 0
SH
chmod 0755 "$T/bin/"*
printf 'com.android.shell 2000 0 /x\n' > "$T/packages.list"
printf 'speed-profile' > "$T/filter"; printf 'mtp\n' > "$T/usb"; printf '812' > "$T/ms"; printf '1' > "$T/props/sys.boot_completed"
export PATH="$T/bin:$PATH" PROPS="$T/props" Q="$T" ASB_CAMTOOLS_STATE="$T/state" ASB_CAMTOOLS_RUN="$T/run" \
  ASB_CAMTOOLS_GADGET_ROOT="$T/cfg" ASB_CAMTOOLS_PACKAGES_LIST="$T/packages.list" ASB_CAMTOOLS_BOOT_DELAY=0
OUT="$(sh "$S" status)"
grep -qx 'camtools|webcam|enabled=0|app=0|app_enabled=0|prop=unset|kernel=ok|function=missing|gadget=g1|udc=a600000.dwc3|usb=mtp|last=-' <<<"$OUT" || fail "status without the app: $OUT"
grep -qx 'camtools|launch|enabled=0|pkg=com.oplus.camera|filter=speed-profile|state=idle|state_time=0|history=-' <<<"$OUT" || fail "launch status: $OUT"
[ ! -d "$T/cfg/g1/functions/uvc.asbprobe" ] && [ "$(cat "$T/run/kernel_uvc")" = ok ] || fail 'the kernel probe was not cleaned up or cached'
[ "$(sh "$S" webcam on)" = 'camtools|webcam_set|state=no_app' ] && [ ! -f "$T/state/webcam" ] || fail 'switched on without the webcam service'
printf 'com.android.DeviceAsWebcam 10200 0 /x\n' >> "$T/packages.list"; : > "$T/app_disabled"
OUT="$(sh "$S" webcam on)"
[ "$OUT" = 'camtools|webcam_set|state=on|function=created|reboot=1' ] || fail "webcam on: $OUT"
grep -qx 'pm enable com.android.DeviceAsWebcam' "$T/log" && [ -f "$T/state/webcam.app_enabled_by_asb" ] || fail 'disabled webcam service not enabled'
[ "$(cat "$T/props/ro.usb.uvc.enabled")" = true ] || fail 'webcam switch not set'
F="$T/cfg/g1/functions/uvc.0"
[ "$(cat "$F/function_name")" = 'Android Webcam' ] || fail 'function name'
for fr in 1080p:1920:1080:4147200 720p:1280:720:1843200 480p:640:480:614400; do
  n="${fr%%:*}"; r="${fr#*:}"; w="${r%%:*}"; r="${r#*:}"; h="${r%%:*}"; b="${r#*:}"
  [ "$(cat "$F/streaming/mjpeg/m/$n/wWidth")" = "$w" ] && [ "$(cat "$F/streaming/mjpeg/m/$n/wHeight")" = "$h" ] \
    && [ "$(cat "$F/streaming/mjpeg/m/$n/dwMaxVideoFrameBufferSize")" = "$b" ] \
    && [ "$(cat "$F/streaming/mjpeg/m/$n/dwFrameInterval")" = 333333 ] || fail "frame $n"
done
[ "$(readlink "$F/streaming/header/h/m")" = "$F/streaming/mjpeg/m" ] || fail 'format not linked into the streaming header'
for c in fs hs ss; do [ "$(readlink "$F/streaming/class/$c/h")" = "$F/streaming/header/h" ] || fail "streaming class $c"; done
for c in fs ss; do [ "$(readlink "$F/control/class/$c/h")" = "$F/control/header/h" ] || fail "control class $c"; done
grep -q '^camtools|webcam|enabled=1|app=1|app_enabled=1|prop=true|kernel=ok|function=created|' <<<"$(sh "$S" status)" || fail "status after on: $(sh "$S" status)"
[ "$(sh "$S" webcam prepare)" = 'camtools|webcam_prepare|state=present' ] || fail 'prepare is not idempotent'
OUT="$(sh "$S" webcam start)"
[ "$OUT" = 'camtools|webcam_start|state=active|usb=uvc' ] && [ "$(cat "$T/state/webcam.before")" = mtp ] || fail "start: $OUT"
OUT="$(sh "$S" webcam stop)"
[ "$OUT" = 'camtools|webcam_stop|state=done|usb=mtp' ] || fail "stop did not restore the previous USB mode: $OUT"
: > "$T/hal_refuses"
OUT="$(sh "$S" webcam start)"; rm -f "$T/hal_refuses"
[ "$OUT" = 'camtools|webcam_start|state=refused|usb=mtp' ] && grep -q '|last=refused$' <<<"$(sh "$S" status | sed -n '1p')" || fail "refusal: $OUT"
rm -f "$T/props/ro.usb.uvc.enabled"
[ "$(sh "$S" webcam start)" = 'camtools|webcam_start|state=needs_reboot' ] || fail 'started before the switch was live'
sh "$S" webcam prop; [ "$(cat "$T/props/ro.usb.uvc.enabled")" = true ] || fail 'post-fs-data prop'
OUT="$(sh "$S" webcam off)"
[ "$OUT" = 'camtools|webcam_set|state=off|reboot=1' ] && [ ! -f "$T/props/ro.usb.uvc.enabled" ] && [ -f "$T/app_disabled" ] || fail "off did not hand back the ROM state: $OUT"
sh "$S" webcam prop; [ ! -f "$T/props/ro.usb.uvc.enabled" ] || fail 'prop set while off'
OUT="$(sh "$S" launch-worker com.oplus.camera compile)"
grep -qx 'cmd package compile -m speed -f com.oplus.camera' "$T/log" && grep -qx 'state=compile_done' "$T/state/launch.state" && [ "$(cat "$T/state/launch.pkg")" = com.oplus.camera ] || fail 'compile worker'
grep -q '|filter=speed|state=compile_done|' <<<"$(sh "$S" status)" || fail 'status after compile'
OUT="$(sh "$S" launch measure)"
[ "$OUT" = 'camtools|measure|state=done|ms=812|launch=COLD|filter=speed' ] || fail "measure: $OUT"
grep -qx 'am start -W -S -n com.oplus.camera/.Camera' "$T/log" || fail 'not a cold start of the resolved component'
grep -q '|history=[0-9]*:812:speed$' <<<"$(sh "$S" status)" || fail 'history not reported'
sh "$S" launch-worker com.oplus.camera reset >/dev/null
grep -qx 'state=reset_done' "$T/state/launch.state" && [ ! -f "$T/state/launch.pkg" ] || fail 'reset'
: > "$T/compile_fails"; sh "$S" launch-worker com.oplus.camera compile >/dev/null; rm -f "$T/compile_fails"
grep -qx 'state=compile_failed' "$T/state/launch.state" || fail 'a refused compile was reported as done'
OUT="$(sh "$S" launch on)"
grep -q '^camtools|launch_compile|state=started|pkg=com.oplus.camera$' <<<"$OUT" && [ -f "$T/state/launch" ] || fail "launch on: $OUT"
i=0; while [ "$i" -lt 50 ] && ! grep -qx 'state=compile_done' "$T/state/launch.state"; do /bin/sleep 0.1; i=$((i + 1)); done
grep -qx 'state=compile_done' "$T/state/launch.state" || fail 'background worker did not finish'
# dev60: the worker writes compile_done and then leaves through its EXIT trap, which removes
# the lock; on a loaded CI runner the next line could run in between (mkdir: File exists).
i=0; while [ "$i" -lt 50 ] && [ -d "$T/run/compile.lock" ]; do /bin/sleep 0.1; i=$((i + 1)); done
[ ! -d "$T/run/compile.lock" ] || fail 'background worker kept its lock after finishing'
mkdir "$T/run/compile.lock"
[ "$(sh "$S" launch measure)" = 'camtools|measure|state=busy' ] || fail 'measured during a compilation'
printf 'state=running\ntime=1\n' > "$T/state/launch.state"; rmdir "$T/run/compile.lock"
grep -q '|state=interrupted|' <<<"$(sh "$S" status)" || fail 'a running state without its lock is not reported as interrupted'
printf 'speed-profile' > "$T/filter"; : > "$T/log"
sh "$S" boot
grep -qx 'cmd package compile -m speed -f com.oplus.camera' "$T/log" || fail 'boot check did not compile after an update'
: > "$T/log"; sh "$S" boot
! grep -q 'package compile' "$T/log" || fail 'boot check compiled an already compiled app'
set +e; sh "$S" launch-worker 'x;y' compile; rc=$?; set -e
[ "$rc" = 2 ] || fail 'worker accepted an unsafe package name'
rm -rf "$F"; chmod 0555 "$T/cfg/g1/functions"; rm -f "$T/run/kernel_uvc"
grep -q '|kernel=absent|' <<<"$(sh "$S" status)" || fail 'kernel refusal not reported'
chmod 0755 "$T/cfg/g1/functions"
grep -q 'camera_tools/webcam' "$ROOT/post-fs-data.sh" && grep -q 'asb_camera_tools.sh" webcam prop' "$ROOT/post-fs-data.sh" || fail 'post-fs-data hook'
grep -q 'asb_camera_tools.sh" boot' "$ROOT/service.sh" || fail 'service.sh hook'
grep -q 'webcam.app_enabled_by_asb' "$ROOT/uninstall.sh" && grep -q 'camera_tools/launch.pkg' "$ROOT/uninstall.sh" || fail 'uninstall does not hand back the webcam service or the compilation'
for _wf in "$ROOT/.github/workflows/build-test.yml" "$ROOT/.github/workflows/build-release.yml"; do
  grep -Fq '"runtime/asb_camera_tools.sh"' "$_wf" || fail "$_wf does not require the helper"
done
echo 'PASS camera tools: webcam readiness (service app, kernel UVC probe, gadget function, switch), descriptor tree, start/stop with restore, HAL refusal, off hands back the ROM state, speed compile/reset worker, boot re-check, cold-launch measurement history, busy/interrupted states'
)

t_camera_preview_tnr_buildfix11() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_camera_tools.sh"
fail() { echo "FAIL camera preview TNR: $*" >&2; exit 1; }
sh -n "$S" || fail 'syntax'
[ -x "$S" ] || fail 'not executable'
! grep -q '^[[:space:]]*#' <(tail -n +2 "$S") || fail 'comment lines in module shell code'
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/bin" "$T/props" "$T/mod/config"
cat > "$T/bin/getprop" <<'SH'
#!/bin/sh
cat "$PROPS/$1" 2>/dev/null
SH
cat > "$T/bin/resetprop" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$Q/calls"
case "$1" in
  -n)
    [ ! -f "$Q/refuse" ] || [ "$2" != persist.vendor.camera.tnr.preview ] || exit 0
    printf '%s' "$3" > "$PROPS/$2" ;;
  --delete) rm -f "$PROPS/$2" ;;
  *) exit 1 ;;
esac
SH
chmod 0755 "$T/bin/"*
printf '1' > "$T/props/persist.camera.tnr.preview"
printf 'CAMERA_PREVIEW_TNR=stock\n' > "$T/mod/config/governor.conf"
export PATH="$T/bin:$PATH" PROPS="$T/props" Q="$T" MODDIR="$T/mod" ASB_CAMTOOLS_STATE="$T/state"
out="$(sh "$S" preview status)"
[ "$out" = 'camtools|preview|mode=stock|state=ready|owned=0|camera=1|vendor=unset' ] || fail "initial status: $out"
[ ! -e "$T/state" ] || fail 'status wrote state'
printf 'CAMERA_PREVIEW_TNR=off\n' > "$T/mod/config/governor.conf"
out="$(sh "$S" preview apply)"
[ "$out" = 'camtools|preview|mode=off|state=applied|camera=0|vendor=0' ] || fail "off: $out"
[ "$(cat "$T/state/preview.persist_camera_tnr_preview.base")" = 1 ] || fail 'existing baseline not exact'
[ "$(cat "$T/state/preview.persist_vendor_camera_tnr_preview.base")" = __ASB_UNSET__ ] || fail 'unset baseline not exact'
printf 'CAMERA_PREVIEW_TNR=on\n' > "$T/mod/config/governor.conf"
out="$(sh "$S" preview apply)"
[ "$out" = 'camtools|preview|mode=on|state=applied|camera=1|vendor=1' ] || fail "on: $out"
[ "$(cat "$T/state/preview.persist_camera_tnr_preview.base")" = 1 ] || fail 'baseline was recaptured'
printf 'CAMERA_PREVIEW_TNR=stock\n' > "$T/mod/config/governor.conf"
out="$(sh "$S" preview apply)"
[ "$out" = 'camtools|preview|mode=stock|state=restored|camera=1|vendor=unset' ] || fail "stock restore: $out"
[ ! -e "$T/state/preview.persist_camera_tnr_preview.base" ] && [ ! -e "$T/state/preview.persist_vendor_camera_tnr_preview.base" ] || fail 'baseline survived successful restore'
out="$(sh "$S" preview apply)"
[ "$out" = 'camtools|preview|mode=stock|state=stock_unowned|camera=1|vendor=unset' ] || fail "unowned stock: $out"
printf 'CAMERA_PREVIEW_TNR=off\n' > "$T/mod/config/governor.conf"
sh "$S" preview apply >/dev/null
out="$(sh "$S" preview restore)"
[ "$out" = 'camtools|preview|mode=stock|state=restored|camera=1|vendor=unset' ] || fail "explicit restore: $out"
printf 'CAMERA_PREVIEW_TNR=off\n' > "$T/mod/config/governor.conf"
: > "$T/refuse"
out="$(sh "$S" preview apply)"
[ "$out" = 'camtools|preview|mode=off|state=write_failed|camera=0|vendor=unset' ] || fail "readback failure: $out"
[ -f "$T/state/preview.persist_camera_tnr_preview.base" ] && [ -f "$T/state/preview.persist_vendor_camera_tnr_preview.base" ] || fail 'failed write discarded baselines'
rm -f "$T/refuse"
out="$(sh "$S" preview restore)"
[ "$out" = 'camtools|preview|mode=stock|state=restored|camera=1|vendor=unset' ] || fail "failure recovery: $out"
printf 'CAMERA_PREVIEW_TNR=invalid\n' > "$T/mod/config/governor.conf"
out="$(sh "$S" preview apply)"
[ "$out" = 'camtools|preview|mode=invalid|state=config_invalid' ] || fail "invalid vocabulary: $out"
set +e; sh "$S" preview 'apply;id' >/dev/null 2>&1; rc=$?; set -e
[ "$rc" = 2 ] || fail 'unknown preview command accepted'
for v in stock off on; do
  sed "s/^CAMERA_PREVIEW_TNR=.*/CAMERA_PREVIEW_TNR=$v/" "$ROOT/config/governor.conf" > "$T/governor.conf"
  MODDIR="$T/mod" ASB_CONFIG_STATE="$T/cfgstate" sh "$ROOT/runtime/asb_config_safe.sh" validate "$T/governor.conf" >/dev/null || fail "safe writer refused $v"
done
sed 's/^CAMERA_PREVIEW_TNR=.*/CAMERA_PREVIEW_TNR=invalid/' "$ROOT/config/governor.conf" > "$T/governor.conf"
set +e; MODDIR="$T/mod" ASB_CONFIG_STATE="$T/cfgstate" sh "$ROOT/runtime/asb_config_safe.sh" validate "$T/governor.conf" >/dev/null 2>&1; rc=$?; set -e
[ "$rc" -ne 0 ] || fail 'safe writer accepted invalid value'
! grep -R 'persist\.\(vendor\.\)\{0,1\}camera\.tnr\.preview' "$ROOT/runtime/asb_managed.props" "$ROOT/service.sh" >/dev/null || fail 'competing preview writer remains'
grep -Fq 'asb_camera_tools.sh" preview apply' "$ROOT/service.sh" || fail 'boot owner missing'
grep -Fq 'asb_camera_tools.sh" preview restore' "$ROOT/uninstall.sh" || fail 'uninstall restore missing'
grep -Fq "key === 'CAMERA_PREVIEW_TNR'" "$ROOT/webroot/index.html" || fail 'live WebUI owner missing'
grep -Fq 'CAMERA_PREVIEW_TNR' "$ROOT/common/install.sh" || fail 'settings carry-over missing'
echo 'PASS camera preview TNR buildfix11: closed Stock/Off/On schema, two existing preview properties, exact baselines including unset, live readback, failure retention, Stock/uninstall restore, no competing writer'
)

t_kernel_profile_follow_dev57() (
# dev57: kernel controls follow the power profile. Auto values: Timer migration 0 only in
# Performance; scheduler migration batch Battery 2 / Balanced and Smart 4 / Performance 8;
# real-time boost floor (sched_util_clamp_min_rt_default) Battery 0 / Performance 256; every
# other profile, and Stock, gets the exact captured baseline back. A profile switch re-applies
# them through apply_profile.sh (`follow`), so a change no longer waits for the next boot,
# and leaving Stock puts every control back. The RT baseline is never captured while the
# vendor post-boot script that lowers 1024 to 0 may still be running.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL kernel profile follow: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
printf '1\n' > "$T/timer"; printf '32\n' > "$T/nr"; printf '0\n' > "$T/rt"; printf '0\n' > "$T/lpm"
cat > "$T/mod/config/governor.conf" <<'EOF'
mglru_mode=smart
kernel_timer_migration=auto
kernel_sched_nr_migrate=auto
kernel_rt_boost=auto
kernel_lpm_prediction=auto
kernel_hrtimer_migration=auto
EOF
run() {
  MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_KC_KERNEL_ID=k57 ASB_KC_RT_READY="${RTREADY:-1}" \
    ASB_TIMER_MIGRATION_NODE="$T/timer" ASB_SCHED_NR_MIGRATE_NODE="$T/nr" ASB_RT_BOOST_NODE="$T/rt" \
    ASB_LPM_PREDICTION_NODE="$T/lpm" ASB_HRTIMER_MIGRATION_NODE="$T/no-hrtimer" \
    ASB_MGLRU_ENABLED_NODE="$T/no-mglru" ASB_MGLRU_MIN_TTL_NODE="$T/no-ttl" ASB_SCHED_STATS_NODE="$T/no-stats" \
    ASB_SCHED_AUTOGROUP_NODE="$T/no-ag" ASB_SCHED_CHILD_RUNS_FIRST_NODE="$T/no-crf" ASB_USB_AUTOSUSPEND_NODE="$T/no-usb" \
    sh "$K" "$@"
}
nodes() { printf '%s %s %s %s' "$(cat "$T/timer")" "$(cat "$T/nr")" "$(cat "$T/rt")" "$(cat "$T/lpm")"; }
out="$(run follow performance || true)"
[ "$(nodes)" = '0 8 256 0' ] || fail "Performance: $(nodes) / $out"
printf '%s\n' "$out" | grep -x 'kernel_rt_boost|applied|auto|256|0' >/dev/null || fail "RT Performance verdict: $out"
printf '%s\n' "$out" | grep '^mglru_mode|' >/dev/null || fail 'non-Smart profile skipped the MGLRU mode'
out="$(run follow smart || true)"
[ "$(nodes)" = '1 4 0 0' ] || fail "Smart: $(nodes)"
printf '%s\n' "$out" | grep -x 'kernel_timer_migration|restored|auto|1|none' >/dev/null || fail "Auto release reports auto: $out"
! printf '%s\n' "$out" | grep '^mglru_mode|' >/dev/null || fail 'Smart profile with Smart MGLRU must leave the mode to the governor'
run follow battery >/dev/null || true
[ "$(nodes)" = '1 2 0 1' ] || fail "Battery: $(nodes)"
run follow balanced >/dev/null || true
[ "$(nodes)" = '1 4 0 0' ] || fail "Balanced: $(nodes)"
out="$(run follow stock; echo "rc=$?")"
[ "$out" = 'rc=0' ] || fail "follow must be inert for Stock: $out"
for k in kernel_timer_migration kernel_sched_nr_migrate kernel_rt_boost; do
  run apply "$k" '' stock >/dev/null
done
[ "$(nodes)" = '1 32 0 0' ] || fail "Auto under Stock must restore: $(nodes)"
ls "$T/state" | grep '\.prev$' >/dev/null && fail "Stock left a baseline: $(ls "$T/state")"
# The kernel boots with 1024; a Snapdragon post-boot script lowers it to 0. Before that has
# finished nothing is captured or written, and the next pass applies normally.
printf '1024\n' > "$T/rt"
out="$(RTREADY=0 run apply kernel_rt_boost '' performance)"
[ "$out" = 'kernel_rt_boost|deferred|auto|1024|none' ] && [ ! -e "$T/state/kernel_rt_boost.prev" ] && [ "$(cat "$T/rt")" = 1024 ] || fail "early capture: $out"
printf '0\n' > "$T/rt"
out="$(run apply kernel_rt_boost '' performance)"
[ "$out" = 'kernel_rt_boost|applied|auto|256|0' ] || fail "after post-boot: $out"
out="$(RTREADY=0 run apply kernel_rt_boost '' battery)"
[ "$out" = 'kernel_rt_boost|applied|auto|0|0' ] || fail "an existing baseline does not wait: $out"
for v in 0 128 256 512; do
  sed -i "s/^kernel_rt_boost=.*/kernel_rt_boost=$v/" "$T/mod/config/governor.conf"
  run apply kernel_rt_boost '' smart >/dev/null
  [ "$(cat "$T/rt")" = "$v" ] || fail "manual $v"
done
for bad in 1024 2000 -1 abc; do
  sed -i "s/^kernel_rt_boost=.*/kernel_rt_boost=$bad/" "$T/mod/config/governor.conf"
  out="$(run apply kernel_rt_boost '' performance)"
  printf '%s\n' "$out" | grep -E '^kernel_rt_boost\|(restored|stock_unowned)\|stock\|' >/dev/null && [ "$(cat "$T/rt")" = 0 ] || fail "invalid $bad is not treated as Stock: $out"
done
printf '9999\n' > "$T/state/kernel_rt_boost.prev"; printf 'k57\n' > "$T/state/kernel_rt_boost.prev.kid"
set +e; out="$(run restore kernel_rt_boost)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep '^kernel_rt_boost|baseline_invalid|' >/dev/null || fail "out-of-range baseline restored: $out"
rm -f "$T/state/kernel_rt_boost.prev" "$T/state/kernel_rt_boost.prev.kid"
# The safe config writer accepts exactly the card's options.
mkdir -p "$T/cmod/config" "$T/cmod/runtime"
cp "$ROOT/runtime/asb_config_safe.sh" "$T/cmod/runtime/"
cp "$ROOT/config/governor.conf" "$T/cmod/config/governor.conf"
for kv in kernel_rt_boost:stock kernel_rt_boost:auto kernel_rt_boost:0 kernel_rt_boost:512 kernel_timer_migration:auto kernel_sched_nr_migrate:auto; do
  MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set "${kv%%:*}" "${kv#*:}" >/dev/null || fail "safe writer refused $kv"
done
for kv in kernel_rt_boost:1024 kernel_rt_boost:64 kernel_timer_migration:smart kernel_sched_nr_migrate:32; do
  set +e; MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set "${kv%%:*}" "${kv#*:}" >/dev/null 2>&1; rc=$?; set -e
  [ "$rc" -ne 0 ] || fail "safe writer accepted $kv"
done
# Defaults, ownership, persistence lists and every caller.
for f in governor.conf governor.conf.shipped; do
  for kv in kernel_timer_migration=auto kernel_sched_nr_migrate=auto kernel_rt_boost=auto; do
    grep -qx "$kv" "$ROOT/config/$f" || fail "$f lacks $kv"
  done
done
grep -qx 'kernel_rt_boost|advanced|webui_sensitive|shell' "$ROOT/config/key_ownership.tsv" || fail 'ownership row'
[ "$(grep -c 'kernel_usb_autosuspend kernel_rt_boost' "$ROOT/common/install.sh")" = 2 ] || fail 'install carry-over/snapshot lists'
grep -Fq 'kernel_usb_autosuspend kernel_rt_boost kernel_bore" ;;' "$ROOT/runtime/asb_system_tweaks.sh" || fail 'post-boot owner list'
[ "$(grep -c 'apply kernel_rt_boost "" "$ASB_PROFILE"' "$ROOT/service.sh")" = 3 ] || fail 'service.sh reinforce passes'
[ "$(grep -c 'sys.boot_completed 2>/dev/null)" = "1" ] && sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_rt_boost' "$ROOT/service.sh")" = 3 ] || fail 'RT apply is not gated on boot completion'
python3 - "$ROOT/apply_profile.sh" <<'PY' || fail 'profile worker does not re-apply the kernel controls'
import sys
s = open(sys.argv[1], encoding='utf-8').read()
w = s[s.index('run_worker() {'):s.index('\n}\n', s.index('run_worker() {'))]
i = w.index('asb_kernel_controls.sh" follow "$PROFILE"')
assert w.index('profile_epoch_current', w.rindex('_passes', 0, i)) < i
assert 'asb_feature_enabled KERNEL' in w[w.rindex('if ', 0, i):i]
assert '"$PROFILE" != "stock"' in w[w.rindex('if ', 0, i):i]
assert w.index('done\n') < i < w.index('exit $_rc')
PY
# The schema-4 migration turns only the former shipped defaults into Auto.
sed -n '/^asb_preserve_user_config() {/,/^}/p' "$ROOT/common/install.sh" | sed "s|/data/adb/asb|$T/mig|g" > "$T/fn.sh"
grep -q 'kernel_timer_migration:off|kernel_sched_nr_migrate:4)' "$T/fn.sh" || fail 'migration case missing'
grep -q 'echo 4 > ' "$T/fn.sh" || fail 'schema not bumped to 4'
echo 'PASS kernel profile follow: Auto values per profile, exact release elsewhere and under Stock, one-process follow on profile switches, Smart MGLRU left to the governor, RT baseline deferred until post-boot, bounded RT values, safe writer, defaults, lists and schema-4 migration'
)

t_smart_kernel_scenarios_buildfix11() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL Smart kernel scenarios: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
printf '1\n' > "$T/timer"; printf '1\n' > "$T/hrtimer"; printf '32\n' > "$T/nr"
printf '1\n' > "$T/stats"; printf '0\n' > "$T/lpm"; printf '0\n' > "$T/rt"
cat > "$T/mod/config/governor.conf" <<'EOF'
kernel_timer_migration=auto
kernel_sched_nr_migrate=auto
kernel_sched_stats=auto
kernel_hrtimer_migration=auto
kernel_lpm_prediction=auto
kernel_rt_boost=auto
mglru_mode=stock
EOF
run() {
  MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_KC_KERNEL_ID=k66 ASB_KC_RT_READY=1 \
    ASB_SAFE_MODE_FILE="$T/safe_mode" ASB_RECOVERY_DISABLED_FILE="$T/recovery_disabled" \
    ASB_TIMER_MIGRATION_NODE="$T/timer" ASB_HRTIMER_MIGRATION_NODE="$T/hrtimer" \
    ASB_SCHED_NR_MIGRATE_NODE="$T/nr" ASB_SCHED_STATS_NODE="$T/stats" \
    ASB_LPM_PREDICTION_NODE="$T/lpm" ASB_RT_BOOST_NODE="$T/rt" sh "$K" "$@"
}
nodes() { for n in timer nr stats hrtimer lpm rt; do printf '%s ' "$(cat "$T/$n")"; done; }
want() { [ "$(nodes)" = "$1 " ] || fail "$2: $(nodes)"; }
out="$(run smart 2 0 1)"
printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=light|state=applied' || fail "light: $out"
want '1 4 0 1 1 128' light
for k in kernel_timer_migration kernel_sched_nr_migrate kernel_sched_stats kernel_hrtimer_migration kernel_lpm_prediction kernel_rt_boost; do
  [ -f "$T/state/$k.prev" ] || fail "$k baseline missing"
done
out="$(run smart 4 0 1)"
printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=heavy|state=applied' || fail "heavy: $out"
want '0 8 0 0 0 256' heavy
[ "$(head -n 1 "$T/state/kernel_sched_nr_migrate.prev")" = 32 ] && [ "$(head -n 1 "$T/state/kernel_lpm_prediction.prev")" = 0 ] || fail 'scenario transition replaced a baseline'
run smart 4 1 1 >/dev/null; want '1 4 0 1 1 128' warm-heavy
run smart 4 2 1 >/dev/null; want '1 2 0 1 1 0' hot
run smart 4 0 0 >/dev/null; want '1 2 0 1 1 0' screen-off
run smart 0 0 1 >/dev/null; want '1 2 0 1 1 0' idle
before="$(nodes)"; : > "$T/safe_mode"
out="$(run smart 4 0 1)"
[ "$out" = 'smart_kernel|state=safe_mode' ] && [ "$(nodes)" = "$before" ] || fail "Safe mode wrote: $out $(nodes)"
rm -f "$T/safe_mode"; : > "$T/recovery_disabled"
out="$(run smart 4 0 1)"
[ "$out" = 'smart_kernel|state=safe_mode' ] && [ "$(nodes)" = "$before" ] || fail "recovery-disabled wrote: $out $(nodes)"
rm -f "$T/recovery_disabled"
for args in '9 0 1' '2 9 1' '2 0 9'; do
  set +e; out="$(run smart $args)"; rc=$?; set -e
  [ "$rc" = 2 ] && [ "$out" = 'smart_kernel|state=invalid' ] && [ "$(nodes)" = "$before" ] || fail "invalid input accepted: $args $out"
done
run smart 2 0 1 >/dev/null
printf '32\n' > "$T/nr"; printf '0\n' > "$T/lpm"
run apply kernel_sched_nr_migrate '' smart >/dev/null; run apply kernel_lpm_prediction '' smart >/dev/null
want '1 4 0 1 1 128' reinforcement-with-plan
cat > "$T/mod/config/governor.conf" <<'EOF'
kernel_timer_migration=off
kernel_sched_nr_migrate=16
kernel_sched_stats=off
kernel_hrtimer_migration=on
kernel_lpm_prediction=off
kernel_rt_boost=512
mglru_mode=stock
EOF
for k in kernel_timer_migration kernel_sched_nr_migrate kernel_sched_stats kernel_hrtimer_migration kernel_lpm_prediction kernel_rt_boost; do
  run apply "$k" '' smart >/dev/null
done
want '0 16 0 1 0 512' manual-applied
run smart 4 0 1 >/dev/null; want '0 16 0 1 0 512' manual-values
cat > "$T/mod/config/governor.conf" <<'EOF'
kernel_timer_migration=auto
kernel_sched_nr_migrate=auto
kernel_sched_stats=auto
kernel_hrtimer_migration=auto
kernel_lpm_prediction=auto
kernel_rt_boost=auto
mglru_mode=stock
EOF
out="$(run follow balanced)" || fail "Balanced follow failed: $out"
want '1 4 1 1 0 0' leaving-smart
[ ! -e "$T/state/smart.plan" ] || fail 'non-Smart retained a dynamic plan'
out="$(run smart 2 0 1)"; want '1 4 0 1 1 128' smart-return
rm -f "$T/nr"
set +e; out="$(run smart 4 0 1)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q '^kernel_sched_nr_migrate|not_exposed|auto|' && printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=heavy|state=degraded' || fail "missing node overclaimed: $out"
printf '32\n' > "$T/nr"; run smart 2 0 1 >/dev/null
out="$(run restore || true)"
want '1 32 1 1 0 0' exact-restore
[ ! -e "$T/state/smart.plan" ] || fail 'restore retained dynamic plan'
for k in kernel_timer_migration kernel_sched_nr_migrate kernel_sched_stats kernel_hrtimer_migration kernel_lpm_prediction kernel_rt_boost; do
  [ ! -e "$T/state/$k.prev" ] || fail "$k baseline retained after restore"
done
mkdir -p "$T/cmod/config" "$T/cmod/runtime"
cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$T/cmod/config/"
cp "$ROOT/runtime/asb_config_safe.sh" "$T/cmod/runtime/"
for v in stock auto off; do
  MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_sched_stats "$v" >/dev/null || fail "safe stats $v"
done
set +e; MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_sched_stats on >/dev/null 2>&1; rc=$?; set -e
[ "$rc" -ne 0 ] || fail 'safe writer accepted stats=on'
for f in governor.conf governor.conf.shipped; do grep -qx 'kernel_sched_stats=auto' "$ROOT/config/$f" || fail "$f stats default"; done
grep -Fq 'asb_kernel_controls.sh" smart "$HINT" "$THERM" "$SCREEN"' "$ROOT/runtime/smart_dynamic_tune.sh" || fail 'Smart tuner does not call the registered owner'
! grep -E 'writef .*kernel/(timer_migration|sched_nr_migrate|sched_schedstats|hrtimer_migration)|writef .*sched_util_clamp_min_rt_default' "$ROOT/runtime/smart_dynamic_tune.sh" >/dev/null || fail 'Smart tuner bypassed the owner'
echo 'PASS Smart kernel scenarios buildfix11: light/heavy/idle/hot/screen-off policy, warm derating, Safe/recovery holds, closed inputs, manual exclusions, plan reinforcement, profile handoff, exact restore and honest missing-node result'
)

t_bore_smart_scenarios_buildfix12() (
# buildfix12: Smart Auto follows the selected scenario through the registered kernel owner.
# The interface must really exist and read back; no build-config evidence authorizes a write.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
K="$ROOT/runtime/asb_kernel_controls.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL Smart BORE scenarios: $*" >&2; exit 1; }
mkdir -p "$T/mod/config" "$T/state"
printf '0\n' > "$T/bore"
cat > "$T/mod/config/governor.conf" <<'EOF'
kernel_timer_migration=stock
kernel_sched_nr_migrate=stock
kernel_sched_stats=stock
kernel_hrtimer_migration=stock
kernel_lpm_prediction=stock
kernel_rt_boost=stock
kernel_bore=auto
mglru_mode=stock
EOF
run() {
  MODDIR="$T/mod" ASB_KERNEL_STATE_DIR="$T/state" ASB_KC_KERNEL_ID=k66 \
    ASB_SAFE_MODE_FILE="$T/safe_mode" ASB_RECOVERY_DISABLED_FILE="$T/recovery_disabled" \
    ASB_BORE_NODE="$T/bore" sh "$K" "$@"
}
want() {
  [ "$(cat "$T/bore")" = "$1" ] || fail "$2: node=$(cat "$T/bore")"
  [ "$(head -n 1 "$T/state/kernel_bore.prev")" = 0 ] || fail "$2: original baseline changed"
}
out="$(run smart 0 0 1)"; printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=idle|state=applied' || fail "idle: $out"; want 0 idle
out="$(run smart 2 0 1)"; printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=light|state=applied' || fail "light: $out"; want 1 light
out="$(run smart 4 0 1)"; printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=heavy|state=applied' || fail "heavy: $out"; want 1 heavy
out="$(run smart 4 2 1)"; printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=conserve|state=applied' || fail "hot: $out"; want 0 conserve
out="$(run smart 4 0 0)"; printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=conserve|state=applied' || fail "screen off: $out"; want 0 screen-off
rm -f "$T/bore"
set +e; out="$(run smart 2 0 1 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -qx 'kernel_bore|not_exposed|auto|unknown|0' && printf '%s\n' "$out" | grep -qx 'smart_kernel|scenario=light|state=degraded' || fail "missing interface overclaimed: rc=$rc $out"
printf '1\n' > "$T/bore"
set +e; out="$(run restore 2>/dev/null)"; rc=$?; set -e
[ "$rc" -eq 0 ] && [ "$(cat "$T/bore")" = 0 ] && [ ! -e "$T/state/kernel_bore.prev" ] && [ ! -e "$T/state/smart.plan" ] || fail "exact restore: rc=$rc $out"
echo 'PASS Smart BORE scenarios buildfix12: light/heavy=1, idle/conserve=0, fixed runtime interface, stable baseline, degraded not_exposed and exact restore'
)

t_bore_controls_dev63() (
# dev63: BORE is an opt-in, fixed-node control. Build evidence alone never authorizes a write.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_kernel_controls.sh"
fail() { echo "FAIL BORE controls dev63: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT HUP INT TERM
mkdir -p "$T/mod/config" "$T/state" "$T/proc/sys/kernel" "$T/bin" "$T/cmod/config" "$T/cmod/runtime"
printf '1\n' > "$T/proc/sys/kernel/sched_bore"
printf 'kernel_bore=off\n' > "$T/mod/config/governor.conf"
run() {
  MODDIR="$T/mod" ASB_CONF="$T/mod/config/governor.conf" ASB_KERNEL_STATE_DIR="$T/state" \
  ASB_BORE_NODE="$T/proc/sys/kernel/sched_bore" ASB_KC_KERNEL_ID="${KID:-k1}" sh "$S" "$@"
}
mode() { printf 'kernel_bore=%s\n' "$1" > "$T/mod/config/governor.conf"; }
out="$(run status kernel_bore)"
[ "$out" = 'kernel_bore|writable|off|1|none' ] || fail "initial status: $out"
out="$(run apply kernel_bore)"
[ "$out" = 'kernel_bore|applied|off|0|1' ] && [ "$(cat "$T/proc/sys/kernel/sched_bore")" = 0 ] || fail "off/readback: $out"
[ "$(head -n 1 "$T/state/kernel_bore.prev")" = 1 ] || fail 'initial baseline was not captured'
mode on; out="$(run apply kernel_bore)"
[ "$out" = 'kernel_bore|applied|on|1|1' ] && [ "$(head -n 1 "$T/state/kernel_bore.prev")" = 1 ] || fail "repeat apply replaced baseline: $out"
mode stock; out="$(run apply kernel_bore)"
[ "$out" = 'kernel_bore|restored|stock|1|none' ] && [ "$(cat "$T/proc/sys/kernel/sched_bore")" = 1 ] && [ ! -e "$T/state/kernel_bore.prev" ] || fail "exact Stock restore: $out"
# A baseline belongs to one kernel identity. A new kernel must not receive the old one's value.
mode off; run apply kernel_bore >/dev/null
KID=k2; export KID
out="$(run restore kernel_bore)"
[ "$out" = 'kernel_bore|stock_unowned|stock|unknown|none' ] && [ "$(cat "$T/proc/sys/kernel/sched_bore")" = 0 ] && [ ! -e "$T/state/kernel_bore.prev" ] || fail "stale kernel baseline used: $out"
unset KID
mode on; out="$(run apply kernel_bore)"
[ "$out" = 'kernel_bore|applied|on|1|0' ] || fail "new-kernel baseline: $out"
mode stock; run apply kernel_bore >/dev/null
[ "$(cat "$T/proc/sys/kernel/sched_bore")" = 0 ] || fail 'new-kernel Stock did not restore its own zero'
# Missing, read-only and malformed nodes are honest failures, never applied success.
rm -f "$T/proc/sys/kernel/sched_bore"; mode on
set +e; out="$(run apply kernel_bore 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_bore|not_exposed|on|unknown|none' ] || fail "missing node: rc=$rc out=$out"
printf '1\n' > "$T/proc/sys/kernel/sched_bore"; chmod 0444 "$T/proc/sys/kernel/sched_bore"
set +e; out="$(run apply kernel_bore 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_bore|not_writable|on|unknown|none' ] || fail "read-only node: rc=$rc out=$out"
chmod 0644 "$T/proc/sys/kernel/sched_bore"; printf '2\n' > "$T/proc/sys/kernel/sched_bore"
set +e; out="$(run apply kernel_bore 2>/dev/null)"; rc=$?; set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_bore|baseline_failed|on|unknown|none' ] && [ "$(cat "$T/proc/sys/kernel/sched_bore")" = 2 ] || fail "invalid live value: $out"
# A clamped readback retains the baseline and cannot be reported as applied.
printf '0\n' > "$T/proc/sys/kernel/sched_bore"; REAL_CAT="$(command -v cat)"
cat > "$T/bin/cat" <<'SH'
#!/bin/sh
if [ "$1" = "$BORE_NODE" ] && [ -f "$CLAMP_FLAG" ]; then printf '0\n'; else exec "$REAL_CAT" "$@"; fi
SH
chmod 0755 "$T/bin/cat"; : > "$T/clamp"
set +e
out="$(PATH="$T/bin:$PATH" REAL_CAT="$REAL_CAT" BORE_NODE="$T/proc/sys/kernel/sched_bore" CLAMP_FLAG="$T/clamp" run apply kernel_bore 2>/dev/null)"; rc=$?
set -e
[ "$rc" -ne 0 ] && [ "$out" = 'kernel_bore|readback_mismatch|on|0|0' ] || fail "readback mismatch: rc=$rc out=$out"
[ -f "$T/state/kernel_bore.prev" ] || fail 'mismatch consumed baseline'
rm -f "$T/clamp"; mode stock; run apply kernel_bore >/dev/null
[ "$(cat "$T/proc/sys/kernel/sched_bore")" = 0 ] && [ ! -e "$T/state/kernel_bore.prev" ] || fail 'restore after mismatch failed'
# Strict safe-writer validation and zero-change shipped default.
cp "$ROOT/runtime/asb_config_safe.sh" "$T/cmod/runtime/"
cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$T/cmod/config/"
for v in stock auto off on stock; do
  MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_bore "$v" >/dev/null || fail "safe writer refused $v"
done
for v in 2 yes; do
  set +e; MODDIR="$T/cmod" ASB_CONFIG_STATE="$T/cfgstate" sh "$T/cmod/runtime/asb_config_safe.sh" set kernel_bore "$v" >/dev/null 2>&1; rc=$?; set -e
  [ "$rc" -ne 0 ] || fail "safe writer accepted $v"
done
for f in governor.conf governor.conf.shipped; do grep -qx 'kernel_bore=stock' "$ROOT/config/$f" || fail "$f default"; done
grep -qx 'kernel_bore|advanced|webui_sensitive|shell' "$ROOT/config/key_ownership.tsv" || fail 'ownership row'
[ "$(grep -c 'kernel_rt_boost kernel_bore' "$ROOT/common/install.sh")" = 2 ] || fail 'install carry-over/snapshot lists'
[ "$(grep -c 'apply kernel_bore' "$ROOT/service.sh")" = 3 ] || fail 'boot/reinforce passes'
grep -Fq 'kernel_usb_autosuspend kernel_bore"' "$ROOT/runtime/asb_kernel_controls.sh" || fail 'profile follow list'
echo 'PASS BORE controls dev63: fixed node, Stock/Auto/off/on, exact baseline, kernel-change guard, access failures, readback, safe writer and boot/profile ownership'
)

t_large_dump_argv_runtime() (
# On Android /system/bin/sh is mksh, whose printf is an external toybox binary. Handing it
# a whole `dumpsys package`/`batterystats` dump or LSPosed log as ONE argument fails with
# E2BIG past 128 KiB (MAX_ARG_STRLEN), and the reader silently sees nothing. Dumps of that
# size are ordinary (Google Play services, a day of batterystats). These paths now read
# through a here-document or a pipe; the fixtures are well past the limit so the test is
# meaningful under mksh. Core framework packages also refuse a component disable.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; SRC="$ROOT/runtime/asb_wakelock_watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL large dump argv: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/mod/config" "$T/d"
printf 'wakelock_action=0\n' > "$T/mod/config/governor.conf"
awk 'BEGIN { for (i = 0; i < 6000; i++) printf "    filler line %06d with some padding to make the dump large\n", i }' > "$T/filler"
[ "$(wc -c < "$T/filler")" -gt 300000 ] || f 'fixture is not past the argv limit'
cat > "$T/bin/pm" <<'S'
#!/bin/sh
echo "pm $*" >> "$PM_LOG"
if [ "$1" = list ] && [ "$2" = packages ]; then printf 'package:com.example.big\npackage:com.android.systemui\n'; exit 0; fi
for c in "$@"; do :; done
case "$1" in disable) printf '%s\n' "$c" >> "$PM_STATE" ;; default-state|enable) : > "$PM_STATE" ;; *) exit 1 ;; esac
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
if [ "$1 $2" = "activity services" ]; then printf '  * ServiceRecord{abc u0 %s}\n' "$RUN_CMP"; exit 0; fi
if [ "$1 $2" = "activity activities" ]; then exit 0; fi
if [ "$1" = batterystats ]; then cat "$FILLER"; printf '  Wake lock u0a1 bigtag: 1m 0s (3 times) realtime\n'; exit 0; fi
[ "$1" = package ] || exit 0
printf 'Package [%s]\n' "$2"; cat "$FILLER"
printf '  Service Resolver Table:\n    %s\n' "$RUN_CMP"
printf '  disabledComponents:\n'; while IFS= read -r c; do printf '    %s\n' "$c"; done < "$PM_STATE"
printf '  Queries:\n'
S
printf '#!/bin/sh\nexit 0\n' > "$T/bin/appops"
chmod +x "$T/bin/"*
: > "$T/state"; : > "$T/pm.log"
cmp='com.example.big/com.example.big.SyncService'
run() { FILLER="$T/filler" RUN_CMP="$cmp" PM_STATE="$T/state" PM_LOG="$T/pm.log" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_WL_DIR="$T/d" "$@"; }
out="$(run sh "$SRC" component-list com.example.big)"
printf '%s\n' "$out" | grep -x "component|service|$cmp|0|default|1|running|1" >/dev/null || f "a large package dump hid the running service: $out"
out="$(run sh "$SRC" component-set com.example.big disable "$cmp" service)"
printf '%s\n' "$out" | grep -x 'result=disabled' >/dev/null || f "a large package dump broke the disable read-back: $out"
out="$(run sh "$SRC" component-set com.example.big restore "$cmp")"
printf '%s\n' "$out" | grep -x 'result=restored' >/dev/null || f "restore after a large dump failed: $out"
: > "$T/pm.log"
out="$(RUN_CMP='com.android.systemui/com.android.systemui.SystemUIService'; export RUN_CMP; run sh "$SRC" component-set com.android.systemui disable com.android.systemui/com.android.systemui.SystemUIService service)"
printf '%s\n' "$out" | grep -x 'result=protected' >/dev/null || f "a core framework component was not protected: $out"
grep -q 'disable' "$T/pm.log" && f 'a protected component reached pm'
grep -q '_wl_cmp_core "$_sp" && { printf' "$SRC" || f 'disable path lost the core-package guard'
for p in "$ROOT/runtime/asb_wakelock_watch.sh" "$ROOT/runtime/asb_lsposed_info.sh" "$ROOT/runtime/asb_zygisk_aot.sh"; do
  grep -nE "printf '%s\\\\n' \"\\\$(_br|_WL_BSRAW|_ls_logs|_ev)\"" "$p" && f "${p##*/} still passes a whole dump to printf"
done
grep -q 'printf .%s\\n. "${1:-}" | awk -v c=' "$SRC" && f '_wl_svc_state still pipes the dump through printf'
[ "$fail" = 0 ] && echo 'PASS large dump argv: 300 KB package/batterystats dumps survive mksh (no printf argv), core framework components refuse disable'
exit "$fail"
)

t_wakeup_update_migration() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
NVBASE="$T/adb"; MODID=AutoSystemBoost; MODPATH="$NVBASE/modules_update/$MODID"
mkdir -p "$NVBASE/modules/$MODID/config" "$MODPATH/config" "$T/state"
sed -n '/^asb_preserve_wakeup_rules() {/,/^}/p' "$ROOT/common/install.sh" | sed "s|/data/adb/asb|$T/state|g" > "$T/fn.sh"
. "$T/fn.sh"
printf 'legacy_rule\n' > "$NVBASE/modules/$MODID/config/wakeup_blocklist.conf"
printf 'sleep_rule\n' > "$NVBASE/modules/$MODID/config/wakeup_blocklist_sleep.conf"
printf 'A|stale\n' > "$T/state/wakeup_blocklist.snapshot"
asb_preserve_wakeup_rules
cmp "$NVBASE/modules/$MODID/config/wakeup_blocklist.conf" "$MODPATH/config/wakeup_blocklist.conf"
cmp "$NVBASE/modules/$MODID/config/wakeup_blocklist_sleep.conf" "$MODPATH/config/wakeup_blocklist_sleep.conf"
: > "$NVBASE/modules/$MODID/config/wakeup_blocklist.conf"
asb_preserve_wakeup_rules
[ ! -s "$MODPATH/config/wakeup_blocklist.conf" ] || { echo 'empty policy resurrected' >&2; exit 1; }
rm -rf "$NVBASE/modules/$MODID"
printf 'A|backup_rule\nS|backup_sleep\n' > "$T/state/wakeup_blocklist.snapshot"
asb_preserve_wakeup_rules
[ "$(cat "$MODPATH/config/wakeup_blocklist.conf")" = backup_rule ]
[ "$(cat "$MODPATH/config/wakeup_blocklist_sleep.conf")" = backup_sleep ]
echo 'PASS wakeup policy migration: active, empty and snapshot recovery'
)

t_managed_props_boot_optout() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/runtime" "$T/bin" "$T/state"
: > "$T/mod/module.prop"
printf 'BT=1\nDISPLAY=1\n' > "$T/mod/features.conf"
printf 'asb_device_pack_allows() { return 0; }\n' > "$T/mod/runtime/asb_device_tier.sh"
cat > "$T/mod/runtime/asb_managed.props" <<'EOF'
# ASB:BT:BEGIN
persist.bt.present=old
persist.bt.absent=old
persist.bt.empty=old
# ASB:BT:END
# ASB:DISPLAY:BEGIN
persist.example.changed=1
# ASB:DISPLAY:END
EOF
cat > "$T/bin/getprop" <<'EOF'
#!/bin/sh
[ "${SNAP_FAIL:-0}" = 1 ] && exit 1
printf '%s\n' '[persist.bt.present]: [yes]' '[persist.bt.empty]: []'
EOF
cat > "$T/bin/resetprop" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$CALLS"
EOF
chmod +x "$T/bin/getprop" "$T/bin/resetprop"
export PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_CONFIG_STATE="$T/state" CALLS="$T/calls"
sh "$ROOT/runtime/asb_apply_managed_props.sh"
grep -Fx -- '--delete persist.bt.present' "$CALLS" >/dev/null
grep -Fx -- '--delete persist.bt.empty' "$CALLS" >/dev/null
! grep -Fq 'persist.bt.absent' "$CALLS"
grep -Fx -- '-n persist.example.changed 1' "$CALLS" >/dev/null
: > "$CALLS"; SNAP_FAIL=1; export SNAP_FAIL
sh "$ROOT/runtime/asb_apply_managed_props.sh"
grep -Fx -- '--delete persist.bt.absent' "$CALLS" >/dev/null
printf 'PASS managed properties: absent Bluetooth deletes skipped, empty values and failed snapshot handled safely\n'
)

t_managed_props_dc_gate() (
# test49: the DC-backlight properties and CABL follow the DC Dimming card instead of being
# forced together on every validated build.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/runtime" "$T/mod/config" "$T/bin" "$T/state"
: > "$T/mod/module.prop"
printf 'DISPLAY=1\n' > "$T/mod/features.conf"
printf 'asb_device_pack_allows() { return 0; }\n' > "$T/mod/runtime/asb_device_tier.sh"
cat > "$T/mod/runtime/asb_managed.props" <<'EOF'
# ASB:DISPLAY:BEGIN
ro.qualcomm.cabl=1
vendor.display.enable_cabl=1
persist.displayfeature.dc_backlight.enable=true
persist.vendor.dc_backlight.enable=true
vendor.display.enable_spr=1
# ASB:DISPLAY:END
EOF
cat > "$T/bin/getprop" <<'EOF'
#!/bin/sh
case "${1:-}" in persist.displayfeature.dc_backlight.enable) echo true ;; persist.vendor.dc_backlight.enable) echo '' ;; esac
EOF
cat > "$T/bin/resetprop" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$CALLS"
EOF
chmod +x "$T/bin/getprop" "$T/bin/resetprop"
export PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_CONFIG_STATE="$T/state" CALLS="$T/calls"
for mode in stock off; do
  : > "$CALLS"; printf 'feel_dc_dimming=%s\n' "$mode" > "$T/mod/config/governor.conf"
  sh "$ROOT/runtime/asb_apply_managed_props.sh"
  grep -Fx -- '-n ro.qualcomm.cabl 1' "$CALLS" >/dev/null || { echo "FAIL dc gate: CABL not applied on $mode" >&2; exit 1; }
  grep -Fx -- '-n vendor.display.enable_spr 1' "$CALLS" >/dev/null || { echo "FAIL dc gate: unrelated display key lost" >&2; exit 1; }
  ! grep -Fq -- '-n persist.displayfeature.dc_backlight.enable' "$CALLS" || { echo "FAIL dc gate: DC forced on $mode" >&2; exit 1; }
  grep -Fx -- '--delete persist.displayfeature.dc_backlight.enable' "$CALLS" >/dev/null || { echo "FAIL dc gate: stale DC true kept on $mode" >&2; exit 1; }
  ! grep -Fq 'persist.vendor.dc_backlight.enable' "$CALLS" || { echo "FAIL dc gate: absent DC key touched" >&2; exit 1; }
  grep -q 'dc=' "$T/state/managed_props.state"
done
: > "$CALLS"; printf 'feel_dc_dimming=on\n' > "$T/mod/config/governor.conf"
sh "$ROOT/runtime/asb_apply_managed_props.sh"
grep -Fx -- '-n persist.vendor.dc_backlight.enable true' "$CALLS" >/dev/null || { echo "FAIL dc gate: DC not applied when on" >&2; exit 1; }
! grep -Fq 'cabl' "$CALLS" || { echo "FAIL dc gate: CABL forced beside DC dimming" >&2; exit 1; }
printf 'PASS managed properties: DC backlight and CABL follow the DC Dimming card, stale DC true removed\n'
)

t_smart_network_queue() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/config" "$T/net/wlan0/queues/rx-0" "$T/net/rmnet_data0/queues/rx-0"
printf '0\n' > "$T/net/wlan0/queues/rx-0/rps_cpus"
printf '0\n' > "$T/net/rmnet_data0/queues/rx-0/rps_cpus"
printf '1000\n' > "$T/net/wlan0/tx_queue_len"
printf '1100\n' > "$T/net/rmnet_data0/tx_queue_len"
printf 'net_rps=stock\nnet_txqueue=smart\n' > "$T/mod/config/governor.conf"
printf 'smart\n' > "$T/mod/current_profile"
run_net() { MODDIR="$T/mod" ASB_NET_SYSFS="$T/net" ASB_NET_OFFLOAD_STATE="$T/prev" ASB_NET_SMART_PHASE_FILE="$T/phase" ASB_SAFE_MODE_FILE="$T/safe" sh "$ROOT/runtime/asb_net_offload.sh" >/dev/null 2>&1; }
printf 'game\n' > "$T/phase"
# An unwritable baseline must never cause an un-restorable queue write.
mkdir -p "$T/bad-baseline"
if MODDIR="$T/mod" ASB_NET_SYSFS="$T/net" ASB_NET_OFFLOAD_STATE="$T/bad-baseline" ASB_NET_SMART_PHASE_FILE="$T/phase" ASB_SAFE_MODE_FILE="$T/safe" sh "$ROOT/runtime/asb_net_offload.sh" >/dev/null 2>&1; then exit 1; fi
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 1000 ]
run_net
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 256 ]
[ "$(cat "$T/net/rmnet_data0/tx_queue_len")" = 1100 ]
printf 'idle\n' > "$T/phase"; run_net
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 1000 ]
printf 'game\n' > "$T/phase"; run_net
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 256 ]
touch "$T/safe"; run_net
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 1000 ]
rm "$T/safe"; printf 'battery\n' > "$T/mod/current_profile"; run_net
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 1000 ]
printf 'net_rps=stock\nnet_txqueue=shorter\n' > "$T/mod/config/governor.conf"; run_net
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 128 ]
printf 'net_rps=stock\nnet_txqueue=stock\n' > "$T/mod/config/governor.conf"; run_net
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 1000 ]
# Exercise the actual Smart transition hook, including a same-phase no-op.
mkdir -p "$T/mod/runtime"
cp "$ROOT/runtime/asb_net_offload.sh" "$T/mod/runtime/asb_net_offload.sh"
printf 'net_rps=stock\nnet_txqueue=smart\n' > "$T/mod/config/governor.conf"
printf 'smart\n' > "$T/mod/current_profile"
cat > "$T/hook" <<'HOOK'
#!/bin/sh
_cfg() { sed -n "s/^$1=//p" "$ASB_CONF" | head -1; }
HOOK
sed -n '/^# Only an explicit Smart network-queue/,/^# The camera guard owns the VM knobs/{ /^# The camera guard owns the VM knobs/d; p; }' "$ROOT/runtime/smart_dynamic_tune.sh" >> "$T/hook"
run_hook() { MODDIR="$T/mod" ASB_CONF="$T/mod/config/governor.conf" ASB_NET_SYSFS="$T/net" ASB_NET_OFFLOAD_STATE="$T/prev" ASB_NET_SMART_PHASE_FILE="$T/phase" ASB_SAFE_MODE_FILE="$T/safe" HINT="$1" THERM="$2" SCREEN="$3" MODE="$4" sh "$T/hook"; }
printf 'idle\n' > "$T/phase"; run_hook 4 0 1 smart
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 256 ]
run_hook 4 1 1 smart
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 1000 ]
run_hook 4 0 1 smart; run_hook 4 0 0 smart
[ "$(cat "$T/net/wlan0/tx_queue_len")" = 1000 ]
echo 'PASS smart network queue: game, idle, thermal and screen transitions, safe mode, profile, manual and cellular'
)

t_battery_fix_package_list_fallback() (
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/state"
cat > "$T/bin/cmd" <<'EOF'
#!/bin/sh
case "$*" in
  'package list packages') echo 'Failure calling service package: Failed transaction'; exit 0 ;;
  'package compile '* ) echo Success ;;
  *) exit 1 ;;
esac
EOF
cat > "$T/bin/pm" <<'EOF'
#!/bin/sh
case "$*" in 'list packages') echo 'package:com.example.one';; *) exit 1;; esac
EOF
chmod +x "$T/bin/cmd" "$T/bin/pm"
export PATH="$T/bin:$PATH" ASB_BFIX_STATE_DIR="$T/state" ASB_BFIX_FAKE_PLUGGED=1 ASB_BFIX_FAKE_LEVEL=100 ASB_BFIX_NO_BGJOB=1 ASB_BFIX_SYNC=1
unset ASB_BFIX_FAKE_PKGS ASB_BFIX_NO_DEXOPT ASB_BFIX_COMPILE_CMD
sh "$ROOT/runtime/asb_battery_fix.sh" run >/dev/null
grep -qx 'total=1' "$T/state/battery_fix.compile"
grep -qx 'ok=1' "$T/state/battery_fix.compile"
echo 'PASS battery fix package listing: recover from a zero-exit Binder error'
)

t_action_active_bluetooth_codec_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/dumpsys" <<'EOF'
#!/bin/sh
[ "$1" = bluetooth_manager ] && cat "$ASB_TEST_AUDIO_DUMP"
EOF
chmod +x "$T/bin/dumpsys"
python3 - "$ROOT/action.sh" "$T/parse.sh" <<'PY'
import pathlib, sys
s = pathlib.Path(sys.argv[1]).read_text()
a = s.index('_a_link="$(dumpsys bluetooth_manager ')
b = s.index('\nif [ -n "$_a_link" ]', a)
pathlib.Path(sys.argv[2]).write_text(s[a:b] + '\n')
PY
printf '%s\n' 'printf "%s\n" "$_a_link"' >> "$T/parse.sh"
export PATH="$T/bin:$PATH" ASB_TEST_AUDIO_DUMP="$T/dump"
cat > "$T/dump" <<'EOF'
=== A2dpStateMachine for inactive ===
mCodecConfig: {codecName:SBC,mSampleRate:0x1(44100),mBitsPerSample:0x1(16)}
=== A2dpStateMachine for active (Active) ===
mCodecConfig: {codecName:LDAC,mSampleRate:0x4(96000),mBitsPerSample:0x2(24)}
EOF
[ "$(sh "$T/parse.sh")" = 'LDAC · 96000 Hz · 24-bit' ] || { echo 'FAIL active codec'; exit 1; }
sed 's/ (Active)//' "$T/dump" > "$T/no-active"; mv "$T/no-active" "$T/dump"
[ -z "$(sh "$T/parse.sh")" ] || { echo 'FAIL inactive codec was presented'; exit 1; }
echo 'PASS action audio: active A2DP codec and link format only'
)

t_action_active_audio_output_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/dumpsys" <<'EOF'
#!/bin/sh
[ "$*" = '-t 3 media.audio_flinger' ] && cat "$ASB_TEST_AUDIO_DUMP"
EOF
chmod +x "$T/bin/dumpsys"
python3 - "$ROOT/action.sh" "$T/parse.sh" <<'PY'
import pathlib, sys
s = pathlib.Path(sys.argv[1]).read_text()
a = s.index('_a_output="$(dumpsys -t 3 media.audio_flinger ')
b = s.index('\nif [ -n "$_a_output" ]', a)
pathlib.Path(sys.argv[2]).write_text(s[a:b] + '\nprintf "%s\\n" "$_a_output"\n')
PY
export PATH="$T/bin:$PATH" ASB_TEST_AUDIO_DUMP="$T/dump"
cat > "$T/dump" <<'EOF'
Output thread inactive (MIXER):
  Sample rate: 44100 Hz
  Standby: yes
Output thread active (MIXER):
  Sample rate: 48000 Hz
  Format: AUDIO_FORMAT_PCM_24_BIT_PACKED
  Standby: no
Input thread microphone (RECORD):
  Sample rate: 16000 Hz
  Standby: no
EOF
[ "$(sh "$T/parse.sh")" = '48000 Hz · 24-bit PCM' ] || { echo 'FAIL active audio output'; exit 1; }
cp "$T/dump" "$T/one-output"
printf 'Output thread unknown (DIRECT):\n  Sample rate: 96000 Hz\n' >> "$T/dump"
[ -z "$(sh "$T/parse.sh")" ] || { echo 'FAIL unknown standby presented'; exit 1; }
cp "$T/one-output" "$T/dump"
printf 'Output thread another (DIRECT):\n  Sample rate: 96000 Hz\n  Standby: no\n' >> "$T/dump"
[ -z "$(sh "$T/parse.sh")" ] || { echo 'FAIL ambiguous output presented'; exit 1; }
echo 'PASS action audio output: one active output only; input and ambiguous routes excluded'
)

t_forever_log_codec_stack_runtime() (
# Owner request (V66 test36): the infinite log keeps the Bluetooth codec / sample-rate timeline
# (the "192 kHz does not always hold" report) and the KRILIKD + KriZygisk stack per boot.
# The REAL tools/logkit/asb_log_stack.sh is sourced with fake helper state, ledger, /proc,
# dumpsys and dmesg: a row only on change, the stack's own readout only on a Bluetooth change,
# ledger lines copied once each with their boot, a reboot and a dead helper visible, the report
# naming the episode below the link maximum and the rearm outcomes; the stack snapshot taken at
# start and on a change only.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL forever log codec/stack: $*" >&2; fail=1; }
mkdir -p "$T/out" "$T/proc/sys/kernel/random" "$T/proc/4242" "$T/bin" "$T/kzw" "$T/kzd/diag" "$T/kzm"
echo "aaaaaaaa-1111" > "$T/proc/sys/kernel/random/boot_id"; echo "7000.5 50" > "$T/proc/uptime"
# A /proc/version longer than 300 bytes: the whole first line is kept (field log 16729 lost the date).
printf 'Linux version 6.6.0-KRILIKD (kleaf@build-host) (Android (14043575, +pgo, +bolt, +lto, +mlgo, based on r536225) clang version 19.0.1 (https://android.googlesource.com/toolchain/llvm-project b3a530ec6537146650e42be89f1089e9a3588460), LLD 19.0.1) #1 SMP PREEMPT Thu Mar 05 04:20:00 UTC 2026\nsecond line\n' > "$T/proc/version"
# The helper as runtime/asb_bt_codec.sh starts it: --nice-name=asb_btcodec, and a pid file of
# pid|want|rate|born (born = field 22 of /proc/<pid>/stat).
printf 'asb_btcodec\0' > "$T/proc/4242/cmdline"; echo "4242 (asb_btcodec) S 1 1 0 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 5555 0 0" > "$T/proc/4242/stat"
echo '4242|max|max|5555' > "$T/bt.pid"; printf 'bt_ldac_rate=max\n' > "$T/config.prop"
cat > "$T/bin/dumpsys" <<'SH'
#!/bin/sh
echo dumpsys >> "$DS_COUNT"
echo "  A2dpStateMachine for XX (Active)"
echo "    mCodecConfig: {codecName:LHDC V5, mCodecType:19, mSampleRate:16(${DS_RATE:-192000}), mBitsPerSample:4(24)}"
SH
printf '#!/bin/sh\necho "[1.0] krizygisk: monitor started"\necho "[2.0] unrelated"\n' > "$T/bin/dmesg"
chmod +x "$T/bin/dumpsys" "$T/bin/dmesg"
printf 'name=-KriZygisk\nversion=v2.7\nversionCode=456\n' > "$T/kzm/module.prop"
printf 'monitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$T/kzw/module.prop"
echo exec_gate > "$T/kzw/monitor_mode"; printf 'enabled=1\n' > "$T/kzw/crash_protection.status"
st() { printf 'codec=LHDC/19\ncaps_rates_list=192000,96000,48000\nquality=32777\nrate=%s\nplayback_active=%s\noutcome=%s\nrearm_state=%s\nrearm_count=%s\nlast_event_action=%s\n' "$1" "$2" "$3" "$4" "$5" "$6" > "$T/bt.state"; }
export DS_COUNT="$T/ds.count" PATH="$T/bin:$PATH"
export ASB_LKS_BT_STATE="$T/bt.state" ASB_LKS_BT_PID="$T/bt.pid" ASB_LKS_KZ_WORK="$T/kzw" ASB_LKS_KZ_DIAG="$T/kzd" \
  ASB_LKS_KZ_MOD="$T/kzm" ASB_LKS_GATE="$T/gate" ASB_LKS_PROC="$T/proc" ASB_LKS_STACK_MIN_S=0 ASB_LKS_CONFIG="$T/config.prop" \
  ASB_LKS_CAPS="$T/caps"
# KRILIKD caps (contract C1) with hostile bytes: only digits, A-Z tokens and the id survive.
printf 'contract=1x\ntokens=BORE SUSFS $(id);\nstack_id=k-0123456789ab/..\nfuture=ignored\n' > "$T/caps"
LK_OUT_DIR="$T/out"
. "$ROOT/tools/logkit/asb_log_stack.sh"
rows() { grep -vc '^#' "$T/out/codec_timeline.tsv"; }
: > "$T/gate"
LK_AUDIO_ROUTE=bt; st 192000 0 retained not_needed 0 followup
lk_codec_observe 1000; lk_codec_observe 1030
[ "$(rows)" = 1 ] || f "an unchanged state wrote $(rows) rows"
tail -n 1 "$T/out/codec_timeline.tsv" | awk -F'\t' '{ exit !($15 == 1) }' || f "a running helper with a pid|want|rate|born file read as not running: $(tail -n 1 "$T/out/codec_timeline.tsv")"
[ "$(lks_helper_alive)" = 1 ] || f "helper alive check"
echo '4242|max|max|9999' > "$T/bt.pid"; [ "$(lks_helper_alive)" = 0 ] || f "a reused pid (other start time) read as the helper"
echo '4242|max|max|5555' > "$T/bt.pid"; printf 'sh\0' > "$T/proc/4242/cmdline"; [ "$(lks_helper_alive)" = 0 ] || f "another process read as the helper"
printf 'asb_btcodec\0' > "$T/proc/4242/cmdline"
# Playback starts and the stack lands on 96 kHz; the helper's ledger records it.
st 96000 1 retained pending 0 playback
printf 'u=6111 t=playback req=abr@max out=retained sent=32777@96000 read=32777@192000 w=2 rearm=pending pb=1\n' > "$T/bt.state.ledger"
DS_RATE=96000 lk_codec_observe 1060
[ "$(rows)" = 2 ] || f "the playback change wrote no row"
tail -n 1 "$T/out/codec_timeline.tsv" | grep -q 'LHDC V5 96000 24' || f "the stack readout is missing: $(tail -n 1 "$T/out/codec_timeline.tsv")"
st 192000 1 applied success 1 playback
L1='u=6111 t=playback req=abr@max out=retained sent=32777@96000 read=32777@192000 w=2 rearm=pending pb=1'
L2='u=6113 t=playback req=abr@max out=retained sent=32777@192000 read=32777@96000 w=3 rearm=intermediate_applied pb=1'
L3='u=6114 t=playback req=abr@max out=applied sent=32777@192000 read=32777@192000 w=3 rearm=success pb=1'
L4='u=6118 t=playback req=abr@max out=retained sent=32777@192000 read=32777@192000 w=3 rearm=success pb=1'
printf '%s\n' "$L1" "$L2" "$L3" > "$T/bt.state.ledger"
lk_codec_observe 1090; lk_codec_observe 1120
[ "$(grep -vc '^#' "$T/out/codec_ledger.tsv")" = 3 ] || f "ledger lines copied $(grep -vc '^#' "$T/out/codec_ledger.tsv") times, want 3"
# The previous boot writes one more (sticky success) line after the last poll, then a reboot: new
# boot id, uptime restarts, the helper's persistent ledger keeps the old lines and appends a
# u=69 line of the new boot; its pid is now stale.
printf '%s\n' "$L1" "$L2" "$L3" "$L4" > "$T/bt.state.ledger"
echo "bbbbbbbb-2222" > "$T/proc/sys/kernel/random/boot_id"; echo "120.0 5" > "$T/proc/uptime"; echo '5|max|max|1' > "$T/bt.pid"
printf '%s\n' "$L1" "$L2" "$L3" "$L4" 'u=69 t=a2dp_output_added req=abr@max out=applied sent=32777@192000 read=32777@192000 w=1 rearm=not_needed pb=0' > "$T/bt.state.ledger"
st 192000 0 applied not_needed 0 a2dp_output_added
lk_codec_observe 2000; lk_codec_observe 2030
tail -n 1 "$T/out/codec_timeline.tsv" | awk -F'\t' '{ exit !($3 == "bbbbbbbb" && $15 == 0) }' || f "the reboot / dead helper is not in the row: $(tail -n 1 "$T/out/codec_timeline.tsv")"
grep -q $'\tbbbbbbbb\tu=69 ' "$T/out/codec_ledger.tsv" || f "the new boot's ledger line was not copied"
grep -q $'\taaaaaaaa\tu=6118 ' "$T/out/codec_ledger.tsv" || f "the line the old boot wrote after the last poll is not kept with its boot"
grep -qE $'\tbbbbbbbb\tu=6[0-9]{3} ' "$T/out/codec_ledger.tsv" && f "an earlier boot's line was attributed to the new boot: $(cat "$T/out/codec_ledger.tsv")"
[ "$(grep -vc '^#' "$T/out/codec_ledger.tsv")" = 5 ] || f "ledger lines after the reboot: $(cat "$T/out/codec_ledger.tsv")"
rep="$(lk_emit_codec_report)"
printf '%s\n' "$rep" | grep -q 'below the link maximum: .* at 96000 (link max 192000)' || f "no episode below the link maximum: $rep"
printf '%s\n' "$rep" | grep -q 'over 2 boot(s)' || f "boots not counted: $rep"
# One pending -> success episode; the sticky rearm=success on L3 and L4 is not two more.
printf '%s\n' "$rep" | grep -q 'forced renegotiations (episodes, not lines): success 1, in progress 0, failed 0' || f "rearm episodes not counted: $rep"
# The window below the maximum timed by the ledger (u=6113..6114), not by the 30 s poll.
printf '%s\n' "$rep" | grep -q 'below the link maximum (helper ledger): boot aaaaaaaa u=6113..6114, 1s at 96000' || f "ledger-timed window: $rep"
printf '%s\n' "$rep" | grep -q 'below the link maximum: 1s in 1 episode(s) (helper ledger)' || f "headline does not use the ledger timing: $rep"
# Stack: one snapshot at start, none while nothing changes, one on a change.
lk_stack_snapshot start; lk_stack_observe; lk_stack_observe
[ "$(grep -c '^===== STACK' "$T/out/stack_timeline.txt")" = 1 ] || f "an unchanged stack wrote a snapshot"
grep -q '^krilikd_marker=yes' "$T/out/stack_timeline.txt" && grep -q '^exec_gate_node=present' "$T/out/stack_timeline.txt" \
  && grep -q '^krizygisk_module=-KriZygisk v2.7 code=456' "$T/out/stack_timeline.txt" && grep -q 'krizygisk: monitor started' "$T/out/stack_timeline.txt" \
  || f "stack snapshot fields: $(cat "$T/out/stack_timeline.txt")"
grep -q 'unrelated' "$T/out/stack_timeline.txt" && f "unrelated kernel lines copied"
grep -qx 'krilikd_caps_contract=1' "$T/out/stack_timeline.txt" && grep -qx 'krilikd_tokens=BORE SUSFS' "$T/out/stack_timeline.txt" \
  && grep -qx 'krilikd_stack_id=k-0123456789ab' "$T/out/stack_timeline.txt" && ! grep -q 'future\|(id)' "$T/out/stack_timeline.txt" \
  || f "C1 caps fields: $(grep '^krilikd_' "$T/out/stack_timeline.txt")"
printf 'monitor_status=stopped\nzygote_64_status=not_injected\n' > "$T/kzw/module.prop"
lk_stack_observe
[ "$(grep -c '^===== STACK change' "$T/out/stack_timeline.txt")" = 1 ] || f "a stack change was not snapshotted"
srep="$(lk_emit_stack_report)"
printf '%s\n' "$srep" | grep -q 'with a Zygote not injected: 1' || f "stack report: $srep"
printf '%s\n' "$srep" | grep -q '^KRILIKD caps: BORE SUSFS; stack k-0123456789ab$' || f "stack report caps line: $srep"
dg="$(lks_digest "$T/out")"
printf '%s\n' "$dg" | grep -q $'^btcodec\trows=4\tboots=2\t' || f "digest btcodec row: $dg"
printf '%s\n' "$dg" | grep -q $'\tlow_s=1\tlow_eps=1\t' || f "digest below-maximum time from the ledger: $dg"
printf '%s\n' "$dg" | grep -q $'\trearm_ok=1\trearm_wait=0\trearm_fail=0\tlow_src=ledger' || f "digest rearm episodes: $dg"
grep -q '^kernel_version=.*UTC 2026$' "$T/out/stack_timeline.txt" || f "kernel_version cut short: $(grep '^kernel_version=' "$T/out/stack_timeline.txt")"
grep -q 'second line' "$T/out/stack_timeline.txt" && f "kernel_version took more than the first line"
# A capture that starts with only an earlier boot's lines in the ledger copies none of them:
# u above this boot's uptime, or a file not written since this boot began.
mkdir -p "$T/out2"; LK_OUT_DIR="$T/out2"
printf '%s\n' "$L1" "$L2" "$L3" "$L4" > "$T/bt.state.ledger"
lk_codec_observe 2100
[ "$(grep -vc '^#' "$T/out2/codec_ledger.tsv")" = 0 ] || f "a fresh capture copied an earlier boot's lines: $(cat "$T/out2/codec_ledger.tsv")"
echo "9000.0 5" > "$T/proc/uptime"; printf '%s\n' 'u=69 t=a2dp_output_added req=abr@max out=applied sent=32777@192000 read=32777@192000 w=1 rearm=not_needed pb=0' > "$T/bt.state.ledger"
touch -d @1000 "$T/bt.state.ledger" 2>/dev/null || touch -t 197001010016 "$T/bt.state.ledger"
rm -rf "$T/out2"; mkdir -p "$T/out2"
lk_codec_observe "$(date +%s)"
[ "$(grep -vc '^#' "$T/out2/codec_ledger.tsv")" = 0 ] || f "a ledger last written before this boot was copied as this boot's: $(cat "$T/out2/codec_ledger.tsv")"
# The field ledger at the start of capture 16729 (uptime 102 s): six lines of an earlier boot
# (u=72..938) before this boot's u=69 and u=72. Only the last two are this boot's.
rm -rf "$T/out2"; mkdir -p "$T/out2"
cp "$ROOT/tests/fixtures/logkit/field16729_bt_ldac.state.ledger" "$T/bt.state.ledger"
echo "102.37 50" > "$T/proc/uptime"; echo "46890b46-b6e5" > "$T/proc/sys/kernel/random/boot_id"
lk_codec_observe "$(date +%s)"
[ "$(grep -v '^#' "$T/out2/codec_ledger.tsv" | cut -f2,3 | cut -d' ' -f1,2 | tr '\t\n' ' ;')" = "46890b46 u=69 t=a2dp_output_added;46890b46 u=72 t=followup;" ] \
  || f "field ledger at capture start: $(cat "$T/out2/codec_ledger.tsv")"
# A capture resumed from the previous build: its newest .codec_ledger_seen pair is the mark.
rm -rf "$T/out2"; mkdir -p "$T/out2"
printf '46890b46|%s\n' "$(sed -n 7p "$T/bt.state.ledger")" > "$T/out2/.codec_ledger_seen"
lk_codec_observe "$(date +%s)"
[ "$(grep -vc '^#' "$T/out2/codec_ledger.tsv")" = 1 ] && grep -q $'\t46890b46\tu=72 t=followup' "$T/out2/codec_ledger.tsv" \
  || f "legacy seen file not used as the mark: $(cat "$T/out2/codec_ledger.tsv")"
LK_OUT_DIR="$T/out"
printf '%s\n' "$dg" | grep -q $'^stackx\tsnaps=2\tboots=1\tkrilikd=yes\tgate=2\tmode=exec_gate\tkz=-KriZygisk v2.7 code=456\tnoinj=1' || f "digest stackx row: $dg"
[ "$fail" = 0 ] || exit 1
echo 'PASS forever log codec/stack: codec rows only on change with the stack readout on Bluetooth changes, helper liveness from its pid|want|rate|born file, ledger lines once each with the boot that wrote them (none of an earlier boot as this one), reboot and dead helper visible, report names the 96 kHz episode, rearm episodes (not sticky lines) and the ledger-timed window; whole kernel version line; stack snapshot at start and on change only'
)

t_forever_log_finalize_parallel_runtime() (
# Field 03.12: stopping the infinite log took long because every end capture ran in sequence.
# The state/netstats/RAM probe group and the Bluetooth/Zygisk/stack group now run beside the
# ledger and wakelock work; the report still waits for what it reads, and lk_finalize returns
# only when every capture is written. Proven by handshakes, not by timing.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL forever log finalize: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
F="$ROOT/tools/logkit/asb_log_full_day.sh"
{ sed -n '/^lk_finalize_mark() {/,/^}/p' "$F"; sed -n '/^lk_finalize() {/,/^}/p' "$F"; } > "$T/fin.sh"
grep -q '^lk_finalize() {' "$T/fin.sh" && grep -q '^lk_finalize_mark() {' "$T/fin.sh" || fail 'lk_finalize not found'
cat > "$T/stubs.sh" <<'SH'
ev() { echo "$1" >> "$LK_OUT_DIR/events"; }
await() { _n=0; while [ ! -e "$LK_OUT_DIR/$1" ] && [ "$_n" -lt 25 ]; do sleep 0.1; _n=$((_n + 1)); done; [ -e "$LK_OUT_DIR/$1" ] || ev "TIMEOUT $1"; }
lk_stage() { echo "$1" >> "$LK_OUT_DIR/stages"; }
lk_smart_feedback_clear() { ev clear; }
lk_wl_release() { ev wl_release; }
lk_snapshot_state() { : > "$LK_OUT_DIR/state.started"; lk_stage must_not_be_written; await report.done; : > "$LK_OUT_DIR/$1.txt"; ev state; }
lk_netstats_uid_capture() { : > "$LK_OUT_DIR/netstats_uid_$1.txt"; ev netstats; }
lk_oem_ram_expand_probe() { : > "$LK_OUT_DIR/oem.txt"; ev oem; }
lk_bt_reconnect_snapshot() { : > "$LK_OUT_DIR/bt.started"; await bstats.started; ev bt_snapshot; }
lk_zygisk_snapshot() { ev zygisk; }
lk_codec_observe() { ev codec; }
lk_stack_snapshot() { ev stack; : > "$LK_OUT_DIR/stack.done"; }
lk_bt_reconnect_stop() { [ -e "$LK_OUT_DIR/stack.done" ] || ev 'ORDER bt_stop_before_snapshot'; ev bt_stop; }
lk_phase_ledger_accumulate() { ev ledger; }
lk_phase_ledger_flush() { ev flush; }
lk_wakelock_kernel_snapshot() { ev wl_kernel; }
lk_wakelock_kernel_delta() { ev wl_delta; }
lk_wakelock_batterystats_dump() { : > "$LK_OUT_DIR/bstats.started"; await bt.started; ev bstats; }
lk_wifi_leave_collect() { ev wifi; }
lk_emit_phase_summary() { ev summary; }
lk_emit_full_day_report() {
  [ -e "$LK_OUT_DIR/stack.done" ] || ev 'ORDER report_before_stack'
  grep -qx bstats "$LK_OUT_DIR/events" || ev 'ORDER report_before_bstats'
  [ -e "$LK_OUT_DIR/state.started" ] || ev 'ORDER state_not_started'
  ev report; : > "$LK_OUT_DIR/report.done"
}
lk_emit_drift_summary() { ev drift; }
SH
run() {
  rm -rf "$T/out"; mkdir -p "$T/out"
  LK_OUT_DIR="$T/out" sh -c '. "$1"; . "$2"; lk_finalize; echo returned >> "$LK_OUT_DIR/events"; lk_finalize; echo second >> "$LK_OUT_DIR/events"' _ "$T/stubs.sh" "$1"
}
run "$T/fin.sh"
E="$T/out/events"
grep -q '^TIMEOUT\|^ORDER' "$E" && fail "$(grep '^TIMEOUT\|^ORDER' "$E" | tr '\n' ' ')"
for s in clear wl_release state netstats oem bt_snapshot zygisk codec stack bt_stop ledger flush wl_kernel wl_delta bstats wifi summary report drift; do
  [ "$(grep -cx "$s" "$E")" = 1 ] || fail "step $s ran $(grep -cx "$s" "$E") times: $(tr '\n' ' ' < "$E")"
done
awk '$0 == "oem" { o = NR } $0 == "returned" { r = NR } END { exit !(o && r && o < r) }' "$E" || fail 'lk_finalize returned before the state group was written'
[ -e "$T/out/after.txt" ] && [ -e "$T/out/netstats_uid_end.txt" ] || fail 'end captures missing'
[ "$(tr '\n' ' ' < "$T/out/stages")" = 'finalize ' ] || fail "a background group wrote the heartbeat: $(tr '\n' ' ' < "$T/out/stages")"
for m in begin state_done stack_done wakelocks_done report_done end; do
  [ "$(grep -c "^$m	[0-9]" "$T/out/finalize_trace.tsv")" = 1 ] || fail "finalize trace lacks $m: $(tr '\n' ' ' < "$T/out/finalize_trace.tsv")"
done
[ "$(tail -n 1 "$T/out/finalize_trace.tsv" | cut -f1)" = end ] || fail 'the trace does not end with end'
sed 's/^  ) &$/  )/' "$T/fin.sh" > "$T/seq.sh"
cmp -s "$T/fin.sh" "$T/seq.sh" && fail 'mutation did not change the function'
run "$T/seq.sh"
grep -q '^TIMEOUT' "$T/out/events" || fail 'a sequential finalize passes the handshakes: the test proves nothing'
echo 'PASS forever log finalize: the state/netstats/RAM group and the Bluetooth/Zygisk/stack group run beside the ledger and wakelock work, the report waits for the stack group and batterystats but not for the state snapshot, every capture is written before lk_finalize returns, one run only, no heartbeat from the background groups, stage trace written; a sequential finalize is caught'
)

t_asbdiag_krilikd_caps() (
# Plan 3 contract C1: asbdiag prints the KRILIKD capability file in its header, read-only and
# sanitized (digits, A-Z tokens, the id), and prints nothing at all when the file is absent
# (another kernel or an older KRILIKD build is not an error).
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL asbdiag C1 caps: $*"; exit 1; }
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'system/bin/asbdiag is not a byte copy of tools/asb_diag.sh'
awk '/^_kcaps=/ { on = 1 } on { print } on && /^fi$/ { exit }' "$ROOT/tools/asb_diag.sh" > "$T/block.sh"
grep -q 'KRILIKD :' "$T/block.sh" || fail 'caps block not found in tools/asb_diag.sh'
run() { ASB_KRILIKD_CAPS="$T/caps" sh -c 'P() { printf "%s\n" "$*"; }; . "$1"' sh "$T/block.sh"; }
printf 'contract=1\ntokens=BORE ADIOS AWL SUSFS\nstack_id=k-0123456789ab\n' > "$T/caps"
[ "$(run)" = ' KRILIKD : contract 1 | BORE ADIOS AWL SUSFS | stack k-0123456789ab' ] || fail "plain: $(run)"
printf 'contract=2;reboot\ntokens= $(id) `x`\nstack_id=k-ab;rm\nnew_key=1\n' > "$T/caps"
[ "$(run)" = ' KRILIKD : contract 2 | no components | stack k-abrm' ] || fail "hostile: $(run)"
rm -f "$T/caps"
[ -z "$(run)" ] || fail "absent file printed: $(run)"
echo 'PASS asbdiag C1 caps: header line from /sys/kernel/krilikd/caps, sanitized, silent without the file, asbdiag byte copy'
)

t_infirmary_probe_plan4() (
# Plan 4 stage 1 (owner 04.12): runtime/asb_infirmary_probe.sh reads the symptoms behind the
# push, calls-without-3G and slow-GPS candidates, read-only and without identifiers, and asbdiag
# renders them in section 3a.
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL infirmary probe: $*"; exit 1; }
mkdir -p "$T/bin" "$T/gnss/etc/certs"
cat > "$T/bin/getprop" <<'S'
#!/bin/sh
case "$1" in ro.build.version.oplusrom.display) echo 'V17.0.1;rm' ;; ro.vendor.oplus.regionmark) echo CN ;; esac
S
cat > "$T/bin/dumpsys" <<'S'
#!/bin/sh
case "$1" in
  deviceidle) cat "$FX/idle" 2>/dev/null ;;
  phone) cat "$FX/phone" 2>/dev/null ;;
  location) cat "$FX/location" 2>/dev/null ;;
esac
S
cat > "$T/bin/am" <<'S'
#!/bin/sh
echo 40
S
cat > "$T/bin/pm" <<'S'
#!/bin/sh
[ -e "$FX/fcmfix" ] && echo 'package:/data/app/x/base.apk'
exit 0
S
cat > "$T/bin/content" <<'S'
#!/bin/sh
cat "$FX/siminfo" 2>/dev/null
S
chmod +x "$T/bin/"*
export FX="$T" PATH="$T/bin:$PATH" ASB_GNSS_ROOT="$T/gnss"
printf 'XTRA_CA_PATH=/usr/lib/ssl/certs\nXTRA_SERVER_1=https://example.invalid/xtra3.bin\n' > "$T/gps.conf"
export ASB_GPS_CONFS="$T/gps.conf" ASB_GPS_DEBUG_CONFS="$T/none"
printf 'system-excidle,com.google.android.gms,10123\nsystem,com.google.android.gsf,10124\nuser,com.example.chat,10300\n' > "$T/idle"
printf 'Row: 0 sim_id=0, allowed_network_types_for_reasons=user=1048575,enable_2g=1015804\nRow: 1 sim_id=-1, allowed_network_types_for_reasons=enable_2g=0\nRow: 2 sim_id=1, allowed_network_types_for_reasons=user=1048575\n' > "$T/siminfo"
printf 'ImsPhone: mImsRegistered = false iccid=8901000000000000001\n' > "$T/phone"
printf 'GNSS Metrics\n  Mean TTFF(s): 53.6 at lat 55.75 lon 37.61\n  Number of TTFF samples: 12\n' > "$T/location"
out="$(sh "$ROOT/runtime/asb_infirmary_probe.sh" show)"
v() { printf '%s\n' "$out" | sed -n "s/^$1=//p"; }
[ "$(v rom_version)" = 'V17.0.1rm' ] && [ "$(v rom_region)" = CN ] || fail "rom: $out"
[ "$(v push_gms_idle)" = excidle_only ] && [ "$(v push_gsf_idle)" = system ] && [ "$(v push_vending_idle)" = absent ] \
  && [ "$(v push_symptom)" = yes ] && [ "$(v push_gms_bucket)" = 40 ] && [ "$(v push_fcmfix)" = absent ] || fail "push: $out"
[ "$(v calls_slot0_2g)" = blocked ] && [ "$(v calls_slot1_2g)" = default_allowed ] && ! printf '%s\n' "$out" | grep -q 'slot-1' \
  && [ "$(v calls_ims)" = not_registered ] && [ "$(v calls_symptom)" = yes ] || fail "calls: $out"
[ "$(v gnss_xtra_ca_path)" = /usr/lib/ssl/certs ] && [ "$(v gnss_xtra_ca_exists)" = no ] && [ "$(v gnss_psds_servers)" = 1 ] \
  && [ "$(v gnss_ttff_mean_s)" = 53.6 ] && [ "$(v gnss_ttff_samples)" = 12 ] && [ "$(v gnss_symptom)" = yes ] || fail "gnss: $out"
printf '%s\n' "$out" | grep -qE '10123|8901|55\.75|37\.61|com\.example|example\.invalid' && fail "an identifier or position leaked: $out"
# Healthy phone: GMS exempt, 2G allowed, IMS up, CA path present, fast fixes.
printf 'system,com.google.android.gms,10123\n' > "$T/idle"; : > "$T/fcmfix"
printf 'Row: 0 sim_id=0, allowed_network_types_for_reasons=enable_2g=1048575\n' > "$T/siminfo"
printf 'mImsRegistered=true\n' > "$T/phone"
printf 'XTRA_CA_PATH=/etc/certs\n' > "$T/gps.conf"; mkdir -p "$T/gnss/etc/certs"; : > "$T/gnss/etc/certs/a.0"; : > "$T/gnss/etc/certs/b.0"
printf '  Mean TTFF(s): 4.2\n  Number of TTFF samples: 3\n' > "$T/location"
out="$(sh "$ROOT/runtime/asb_infirmary_probe.sh" show)"
[ "$(v push_symptom)" = no ] && [ "$(v push_fcmfix)" = installed ] && [ "$(v calls_slot0_2g)" = allowed ] && [ "$(v calls_symptom)" = no ] \
  && [ "$(v gnss_xtra_ca_exists)" = yes ] && [ "$(v gnss_xtra_ca_certs)" = 2 ] && [ "$(v gnss_symptom)" = no ] || fail "healthy: $out"
# Nothing readable: unknown, never a guess.
rm -f "$T/idle" "$T/siminfo" "$T/phone" "$T/location" "$T/gps.conf"
out="$(sh "$ROOT/runtime/asb_infirmary_probe.sh" show)"
[ "$(v push_symptom)" = unknown ] && [ "$(v calls_symptom)" = unknown ] && [ "$(v gnss_symptom)" = unknown ] && [ "$(v gnss_xtra_ca_path)" = unset ] || fail "unreadable: $out"
grep -qE '(^|[^_])(settings put|cmd phone set|deviceidle (whitelist|sys-whitelist) \+|setprop|resetprop)' "$ROOT/runtime/asb_infirmary_probe.sh" && fail 'the probe writes'
grep -q 'SEC "3a. ONEPLUS SYMPTOMS' "$ROOT/tools/asb_diag.sh" && grep -q 'runtime/asb_infirmary_probe.sh" show' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag section 3a missing'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copy differs'
echo 'PASS infirmary probe (plan 4 stage 1): push Doze class + bucket + FCMFix, 2G per inserted slot + IMS, XTRA CA path + PSDS + TTFF; unknown when unreadable; no identifiers or positions; read-only; asbdiag section 3a'
)

t_notif_push_fix_plan4() (
# Plan 4 L1 (owner 04.12): one tap exempts Google Play services, GSF and Play Store from Doze
# where they have no exemption, reads it back, keeps them on ASB's own keep list, and Undo /
# uninstall gives back exactly what ASB added. On Chinese ColorOS without FCMFix the card names it.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_notif_fix.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL push fix: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/st" "$T/d" "$T/mod/config" "$T/mod/runtime"
cp "$ROOT/runtime/asb_appops.sh" "$T/mod/runtime/"
printf 'gms_trim=lite\n' > "$T/mod/config/governor.conf"
printf 'com.google.android.gms\ncom.google.android.gsf\ncom.android.vending\n' > "$T/st/inst"
printf 'system,com.google.android.gsf,10121\nuser,com.whatsapp,10300\n' > "$T/st/wl"
printf 'com.google.android.gms\n' > "$T/d/doze_whitelist_keep"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
case "$*" in
  "list packages -3 -U") : ;;
  "list packages "*) grep -qx "$3" "$NF_ST/inst" && echo "package:$3" ;;
esac
exit 0
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "$1 $2" = "deviceidle whitelist" ] || exit 0
case "${3:-}" in
  '') cat "$NF_ST/wl" ;;
  +*) [ -e "$NF_ST/refuse" ] || echo "user,${3#+},10000" >> "$NF_ST/wl" ;;
  -*) grep -v "^user,${3#-}," "$NF_ST/wl" > "$NF_ST/wl.t"; mv "$NF_ST/wl.t" "$NF_ST/wl" ;;
esac
X
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
[ "$1" = ro.vendor.oplus.regionmark ] && cat "$NF_ST/region" 2>/dev/null
exit 0
X
printf '#!/bin/sh\nexit 0\n' > "$T/bin/appops"; cp "$T/bin/appops" "$T/bin/cmd"; cp "$T/bin/appops" "$T/bin/am"; cp "$T/bin/appops" "$T/bin/settings"
chmod +x "$T/bin/"*
r() { PATH="$T/bin:$PATH" NF_ST="$T/st" MODDIR="$T/mod" ASB_NF_DIR="$T/d" sh "$S" "$@"; }
f() { r status | sed -n 's/^findings=//p'; }
case " $(f) " in *" gms_not_exempt "*) : ;; *) fail "GMS without exemption is not a finding: $(f)" ;; esac
case " $(f) " in *fcmfix_cn*|*push_fix_on*) fail "unexpected finding: $(f)" ;; esac
o="$(r push-fix)"
printf '%s\n' "$o" | grep -qx 'result=ok' || fail "push-fix: $o"
printf '%s\n' "$o" | grep -qx 'push|com.google.android.gms|user' && printf '%s\n' "$o" | grep -qx 'push|com.google.android.gsf|system' \
  && printf '%s\n' "$o" | grep -qx 'push|com.android.vending|user' || fail "readback rows: $o"
grep -c '^user,com.google.android.gms,' "$T/st/wl" | grep -qx 1 || fail "GMS not added once"
grep -q 'com.google.android.gsf' "$T/d/notif_push_fix" && fail "a system-exempt package was recorded as ASB's"
grep -qx 'com.android.vending' "$T/d/doze_whitelist_keep" || fail "Play Store not kept off the Doze trim"
r push-fix >/dev/null; [ "$(grep -c . "$T/d/notif_push_fix")" = 2 ] || fail "a second tap recorded twice"
case " $(f) " in *" push_fix_on "*) : ;; *) fail "applied fix not shown: $(f)" ;; esac
case " $(f) " in *gms_not_exempt*) fail "GMS still reported without exemption" ;; esac
r push-undo | grep -qx 'result=ok' || fail "undo"
grep -q '^user,com.google.android.gms,\|^user,com.android.vending,' "$T/st/wl" && fail "undo left an exemption"
grep -q '^system,com.google.android.gsf,' "$T/st/wl" && grep -q '^user,com.whatsapp,' "$T/st/wl" || fail "undo touched what ASB did not add"
grep -qx 'com.google.android.gms' "$T/d/doze_whitelist_keep" || fail "undo removed a keep entry ASB did not add"
grep -qx 'com.android.vending' "$T/d/doze_whitelist_keep" && fail "undo left ASB's keep entry"
[ -e "$T/d/notif_push_fix" ] && fail "undo left its record"
# The ROM refuses the write: reported, never claimed as done.
: > "$T/st/refuse"; r push-fix | grep -qx 'result=readback_failed' || fail "a refused write was reported ok"; rm -f "$T/st/refuse"
r push-undo >/dev/null
# Uninstall gives it back too; strict GMS trim is refused (it owns the GMS exemption).
r push-fix >/dev/null; ASB_NF_UNINSTALL=1 r restore-all; grep -q '^user,com.google.android.gms,' "$T/st/wl" && fail "uninstall left the exemption"
grep -q 'notif_push_fix' "$ROOT/uninstall.sh" || fail "uninstall does not look for the push fix"
printf 'gms_trim=strict\n' > "$T/mod/config/governor.conf"; r push-fix | grep -qx 'result=gms_strict' || fail "strict trim not refused"
printf 'gms_trim=lite\n' > "$T/mod/config/governor.conf"
# Chinese ColorOS without FCMFix: named; with FCMFix: not.
echo CN > "$T/st/region"; case " $(f) " in *" fcmfix_cn "*) : ;; *) fail "no FCMFix hint on CN: $(f)" ;; esac
# The ColorOS fork has its own package (io.github.artifical0.fcmfix.coloros).
echo io.github.artifical0.fcmfix.coloros >> "$T/st/inst"; case " $(f) " in *fcmfix_cn*) fail "FCMFix hint with the ColorOS FCMFix installed" ;; esac
sed -i '/fcmfix/d' "$T/st/inst"
echo com.kooritea.fcmfix >> "$T/st/inst"; case " $(f) " in *fcmfix_cn*) fail "FCMFix hint with FCMFix installed" ;; esac
H="$ROOT/webroot/index.html"
grep -q "gms_not_exempt: \['@push-fix'" "$H" && grep -q "push_fix_on: \['@push-undo'" "$H" && grep -q "fcmfix_cn: T('nf_f_fcmfix_cn'" "$H" || fail "WebUI wiring"
for l in "$ROOT"/webroot/i18n/*.json; do
  for k in nf_f_push_fix nf_f_push_undo nf_f_push_on nf_f_fcmfix_cn nf_f_push_done nf_f_push_undone; do
    grep -q "\"$k\"" "$l" || fail "$k missing in ${l##*/}"
  done
done
echo 'PASS push fix (plan 4 L1): GMS/GSF/Play Store exempted only where absent, readback, keep list, Undo and uninstall give back exactly what ASB added, refused write reported, strict trim refused, FCMFix hint on CN ColorOS, WebUI + 13 locales'
)

t_calls_2g_plan4() (
# Plan 4 L2 (owner 04.12): with net_calls_2g on, 2G is allowed for the enable-2G reason on each
# active SIM whose mask lacks it; the original mask is saved once, the write is read back, and
# restore (option off, uninstall) writes exactly the saved mask. No phone identifiers are read.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_calls_2g.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL calls 2g: $*" >&2; exit 1; }
mkdir -p "$T/st" "$T/d" "$T/mod/config" "$T/mod/bin"
: > "$T/mod/bin/asb_btcodec.dex"
printf 'net_calls_2g=1\n' > "$T/mod/config/governor.conf"
printf '1 0\n2 1\n' > "$T/st/subs"
printf '0\n' > "$T/st/m1"; printf '32771\n' > "$T/st/m2"
cat > "$T/ap" <<'X'
#!/bin/sh
[ "$1 $2" = "/system/bin asb.Net2g" ] || { echo "result=bad_request"; exit 2; }
[ "${CLASSPATH:-}" != "" ] || exit 9
echo "$3 ${4:-} ${5:-}" >> "$C2_ST/calls"
case "$3" in
  subs) while read -r s l; do echo "sub=$s slot=$l"; done < "$C2_ST/subs" ;;
  get) [ -f "$C2_ST/m$4" ] || { echo "result=error reason=X"; exit 1; }; echo "mask=$(cat "$C2_ST/m$4")" ;;
  set) [ -e "$C2_ST/refuse" ] || echo "$5" > "$C2_ST/m$4"
       now="$(cat "$C2_ST/m$4")"
       if [ "$now" = "$5" ]; then echo "result=ok mask=$now"; else echo "result=readback mask=$now"; exit 3; fi ;;
esac
X
chmod +x "$T/ap"
run() { C2_ST="$T/st" MODDIR="$T/mod" ASB_C2G_DIR="$T/d" ASB_C2G_APP_PROCESS="$T/ap" sh "$S" "$@"; }

o="$(run status)"
printf '%s\n' "$o" | grep -qx 'enabled=1' || fail "status enabled: $o"
printf '%s\n' "$o" | grep -qx 'helper=ok' || fail "status helper: $o"
printf '%s\n' "$o" | grep -qx 'slot0=blocked asb=no' || fail "slot0 blocked: $o"
printf '%s\n' "$o" | grep -qx 'slot1=allowed asb=no' || fail "slot1 allowed: $o"

[ "$(run apply)" = "result=ok" ] || fail 'apply result'
[ "$(cat "$T/st/m1")" = 32843 ] || fail "sub 1 mask after apply: $(cat "$T/st/m1")"
[ "$(cat "$T/st/m2")" = 32771 ] || fail 'sub 2 already allowed was written'
[ "$(cat "$T/d/calls_2g.save")" = '1|0' ] || fail "save file: $(cat "$T/d/calls_2g.save")"
grep -q '^set 2 ' "$T/st/calls" && fail 'set issued for a SIM that already allows 2G'
run status | grep -qx 'slot0=allowed asb=yes' || fail 'status after apply'

# A second apply after the ROM put the block back saves nothing new: the original stays.
printf '0\n' > "$T/st/m1"; run apply >/dev/null
[ "$(cat "$T/d/calls_2g.save")" = '1|0' ] || fail 'original saved twice'
printf '8\n' > "$T/st/m1"; run apply >/dev/null
[ "$(cat "$T/d/calls_2g.save")" = '1|0' ] || fail 'later mask replaced the saved original'
[ "$(cat "$T/st/m1")" = 32843 ] || fail "8|2G mask: $(cat "$T/st/m1")"

# A write the phone does not keep is reported, not claimed.
printf '0\n' > "$T/st/m1"; : > "$T/st/refuse"
[ "$(run apply)" = "result=partial" ] || fail 'refused write not partial'
grep -q 'write not kept' "$T/d/calls_2g.log" || fail 'refused write not logged'

# Restore keeps a line it could not write, then gives back exactly the saved mask.
printf '32843\n' > "$T/st/m1"
[ "$(run restore)" = "result=partial" ] || fail 'refused restore not partial'
[ -s "$T/d/calls_2g.save" ] || fail 'save dropped after a failed restore'
rm -f "$T/st/refuse"; printf '32843\n' > "$T/st/m1"
[ "$(run restore)" = "result=ok" ] || fail 'restore result'
[ "$(cat "$T/st/m1")" = 0 ] || fail "restored mask: $(cat "$T/st/m1")"
[ ! -e "$T/d/calls_2g.save" ] || fail 'save left after restore'
[ "$(run restore)" = "result=ok" ] || fail 'restore without save'

# Off: apply does nothing; no SIM; helper missing.
printf 'net_calls_2g=0\n' > "$T/mod/config/governor.conf"
: > "$T/st/calls"
[ "$(run apply)" = "result=off" ] || fail 'apply while off'
[ ! -s "$T/st/calls" ] || fail 'helper started while off'
printf 'net_calls_2g=1\n' > "$T/mod/config/governor.conf"
: > "$T/st/subs"
[ "$(run apply)" = "result=no_sim" ] || fail 'no SIM'
run status | grep -qx 'sims=none' || fail 'status without SIM'
rm -f "$T/mod/bin/asb_btcodec.dex"
[ "$(run apply)" = "result=unavailable" ] || fail 'missing dex'
run status | grep -qx 'helper=missing' || fail 'status helper missing'
run bogus >/dev/null && fail 'bad request exit status'

# No identifiers: neither the script nor the helper asks for numbers, ICCID, IMSI or IMEI.
grep -Eq 'getLine1Number|getSubscriberId|getIccId|getImei|getDeviceId' "$ROOT/src/btcodec/asb/Net2g.java" && fail 'identifier API in helper'

# Wiring: boot pass, uninstall restore, config, workflows, diag copy, WebUI, locales.
grep -q 'net_calls_2g=1' "$ROOT/service.sh" && grep -q 'asb_calls_2g.sh" apply' "$ROOT/service.sh" || fail 'boot pass'
grep -q 'asb_calls_2g.sh" restore' "$ROOT/uninstall.sh" || fail 'uninstall restore'
grep -qx 'net_calls_2g=0' "$ROOT/config/governor.conf" || fail 'default off'
grep -qx 'net_calls_2g=0' "$ROOT/config/governor.conf.shipped" || fail 'shipped default'
for w in build-test build-release; do
  [ "$(grep -c '"runtime/asb_calls_2g.sh"' "$ROOT/.github/workflows/$w.yml")" = 2 ] || fail "$w lists"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copy'
grep -q 'asb_calls_2g.sh" status' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag line'
grep -q "key:'net_calls_2g', type:'bool', def:'0'" "$ROOT/webroot/index.html" || fail 'WebUI item'
grep -q 'function cfgRenderCallsHint' "$ROOT/webroot/index.html" || fail 'Infirmary hint'
for l in "$ROOT"/webroot/i18n/*.json; do
  python3 - "$l" <<'P' || fail "locale ${l##*/}"
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
c = d['cfg']['net_calls_2g']
assert c['name'] and c['desc'] and c['descOpt']['0'] and c['descOpt']['1']
for k in ('con_grp_calls', 't_cfg_c2g_partial', 'inf_calls_title', 'inf_calls_hint', 'inf_calls_still'):
    assert d.get(k), k
P
done
echo 'PASS calls without 3G (plan 4 L2): 2G allowed only where blocked, original saved once, readback, refused write reported, exact restore, off/no SIM/no helper, no identifiers, boot/uninstall/diag/WebUI + 13 locales'
)

t_gnss_xtra_plan4() (
# Plan 4 L3 (owner 04.12): the XTRA certificate path experiment. Offered only on an Oppo-family
# ROM whose gps.conf names a missing directory; start records the boot's TTFF numbers; from the
# next boot post-fs-data binds a copy with only that value replaced (fuse, stale and readback
# checks); undo and the installer give the recorded value back.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_gnss_xtra.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL gnss xtra: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/odm" "$T/root/system/etc/security/cacerts" "$T/mod/system/odm/etc" "$T/d"
: > "$T/root/system/etc/security/cacerts/a.0"; : > "$T/root/system/etc/security/cacerts/b.0"
printf 'DEBUG_LEVEL = 0\nXTRA_CA_PATH=/usr/lib/ssl/certs\nXTRA_SERVER_1=https://x.invalid/a\n' > "$T/odm/gps.conf"
cp "$T/odm/gps.conf" "$T/mod/system/odm/etc/gps.conf"
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
[ "$1" = ro.build.version.oplusrom ] && [ -e "$GX_ST/oplus" ] && echo V17.0.1
exit 0
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "$1" = location ] || exit 0
cat "$GX_ST/loc" 2>/dev/null
X
cat > "$T/bin/fakemount" <<'X'
#!/bin/sh
[ "$1" = --bind ] || exit 1
[ -e "$GX_ST/mountfail" ] && exit 1
cat "$2" > "$3"
X
chmod +x "$T/bin/"*
: > "$T/oplus"
printf '  Number of TTFF reports: 12\n  TTFF mean (sec): 53.6\n  Percentage location failure: 25.0\n' > "$T/loc"
run() { GX_ST="$T" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_GX_DIR="$T/d" ASB_GPS_CONFS="$T/odm/gps.conf" \
  ASB_GNSS_ROOT="$T/root" ASB_GX_CA_LIST="/system/etc/security/cacerts" ASB_GX_MOUNT="$T/bin/fakemount" sh "$S" "$@"; }

o="$(run status)"
for w in rom=oplus ca_path=/usr/lib/ssl/certs ca_exists=no ca_new=/system/etc/security/cacerts state=off offer=yes; do
  printf '%s\n' "$o" | grep -qx "$w" || fail "status lacks $w: $o"
done
# Not offered: another ROM, or the directory exists.
rm -f "$T/oplus"; run status | grep -qx 'offer=no' || fail 'offered on another ROM'
[ "$(run apply)" = result=not_oplus ] || fail 'applied on another ROM'; : > "$T/oplus"
mkdir -p "$T/root/usr/lib/ssl/certs"; run status | grep -qx 'offer=no' || fail 'offered with the directory present'
[ "$(run apply)" = result=not_needed ] || fail 'applied with the directory present'; rm -rf "$T/root/usr"

[ "$(run apply)" = 'result=ok reboot=1' ] || fail 'apply'
grep -qx 'a_mean=53.6' "$T/d/state" && grep -qx 'a_samples=12' "$T/d/state" && grep -qx 'a_fail=25.0' "$T/d/state" || fail "before numbers: $(cat "$T/d/state")"
grep -qx 'XTRA_CA_PATH=/system/etc/security/cacerts' "$T/mod/system/odm/etc/gps.conf" || fail 'module copy not changed'
grep -qx 'XTRA_SERVER_1=https://x.invalid/a' "$T/mod/system/odm/etc/gps.conf" || fail 'module copy lost a line'
grep -qx 'XTRA_CA_PATH=/usr/lib/ssl/certs' "$T/odm/gps.conf" || fail 'live file written by apply'
run status | grep -qx 'state=after_reboot' || fail 'state after apply'
[ "$(run apply)" = result=already ] || fail 'second apply'

# Boot: bind a fresh copy, only the one value differs; pending fuse set until booted.
run boot
grep -qx 'XTRA_CA_PATH=/system/etc/security/cacerts' "$T/odm/gps.conf" || fail 'boot bind'
[ "$(grep -vc XTRA_CA_PATH "$T/odm/gps.conf")" = 2 ] || fail 'other lines changed'
[ -f "$T/d/pending" ] || fail 'fuse not armed'
run status | grep -qx 'state=active' || fail 'state active'
printf '  Number of TTFF reports: 4\n  TTFF mean (sec): 7.5\n' > "$T/loc"
run status | grep -qx 'now_mean=7.5 now_samples=4 now_fail=unknown' || fail 'after numbers'
run booted; [ ! -f "$T/d/pending" ] || fail 'fuse not cleared'

# Fuse: a boot with the bind that never completed skips the next one.
printf 'DEBUG_LEVEL = 0\nXTRA_CA_PATH=/usr/lib/ssl/certs\nXTRA_SERVER_1=https://x.invalid/a\n' > "$T/odm/gps.conf"
: > "$T/d/pending"; run boot
grep -qx 'XTRA_CA_PATH=/usr/lib/ssl/certs' "$T/odm/gps.conf" || fail 'bound despite the fuse'
run status | grep -qx 'state=fused' || fail 'state fused'
# Boot protection blocked vendor overlays: no bind, reported as skipped.
rm -f "$T/d/fused"; : > "$T/blocked"
ASB_GX_BLOCK="$T/blocked" run boot
grep -qx 'XTRA_CA_PATH=/usr/lib/ssl/certs' "$T/odm/gps.conf" || fail 'bound while overlays are blocked'
[ -f "$T/d/pending" ] && fail 'fuse set while overlays are blocked'
ASB_GX_BLOCK="$T/blocked" run status | grep -qx 'state=fused' || fail 'blocked overlays not reported'
rm -f "$T/blocked"
# Stale: the live file no longer holds the recorded value (system update).
sed -i 's#^XTRA_CA_PATH=.*#XTRA_CA_PATH=/vendor/etc/certs#' "$T/odm/gps.conf"
run boot; grep -qx 'XTRA_CA_PATH=/vendor/etc/certs' "$T/odm/gps.conf" || fail 'bound over a changed file'
run status | grep -qx 'state=stale' || fail 'state stale'
# A bind that does not show is not claimed and leaves no fuse.
rm -f "$T/d/stale"; sed -i 's#^XTRA_CA_PATH=.*#XTRA_CA_PATH=/usr/lib/ssl/certs#' "$T/odm/gps.conf"; : > "$T/mountfail"
run boot; [ ! -f "$T/d/pending" ] || fail 'fuse left after a failed bind'
grep -q 'did not show' "$T/d/log" || fail 'failed bind not logged'; rm -f "$T/mountfail"

# Installer: a copy taken from the bound file is given back after undo, and kept while on.
printf 'XTRA_CA_PATH=/usr/lib/ssl/certs\n' > "$T/copy"; run fixfile "$T/copy"
grep -qx 'XTRA_CA_PATH=/system/etc/security/cacerts' "$T/copy" || fail 'installer copy while on'
[ "$(run undo)" = 'result=ok reboot=1' ] || fail 'undo'
grep -qx 'XTRA_CA_PATH=/usr/lib/ssl/certs' "$T/mod/system/odm/etc/gps.conf" || fail 'module copy not given back'
run fixfile "$T/copy"; grep -qx 'XTRA_CA_PATH=/usr/lib/ssl/certs' "$T/copy" || fail 'installer copy after undo'
run status | grep -qx 'state=off' || fail 'state after undo'
run boot; grep -qx 'XTRA_CA_PATH=/usr/lib/ssl/certs' "$T/odm/gps.conf" || fail 'bound after undo'
run bogus >/dev/null && fail 'bad request'

# No positions: the script never asks the location dump for anything but the TTFF lines.
grep -Eq 'getLastLocation|Location\[|lat(itude)?=' "$S" && fail 'reads a position'
# Wiring.
grep -q 'asb_gnss_xtra.sh" boot' "$ROOT/post-fs-data.sh" || fail 'post-fs-data hook'
grep -q 'asb_gnss_xtra.sh" booted' "$ROOT/service.sh" || fail 'service hook'
grep -q 'asb_gnss_xtra.sh" fixfile' "$ROOT/common/install.sh" || fail 'installer hook'
grep -q 'gnss_xtra' "$ROOT/uninstall.sh" || fail 'uninstall'
for w in build-test build-release; do
  [ "$(grep -c '"runtime/asb_gnss_xtra.sh"' "$ROOT/.github/workflows/$w.yml")" = 2 ] || fail "$w lists"
done
grep -q 'asb_gnss_xtra.sh" status' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag line'
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copy'
grep -q 'function cfgRenderGnssXtraCard' "$ROOT/webroot/index.html" || fail 'Infirmary card'
for l in "$ROOT"/webroot/i18n/*.json; do
  python3 - "$l" <<'P' || fail "locale ${l##*/}"
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
for k in ('inf_gnss_title', 'inf_gnss_offer', 'inf_gnss_after', 'inf_gnss_active', 'inf_gnss_stale', 'inf_gnss_fused',
          'inf_gnss_before', 'inf_gnss_now', 'inf_gnss_start', 'inf_gnss_undo', 'inf_gnss_started', 'inf_gnss_undone'):
    assert d.get(k), k
for k in ('inf_gnss_offer',): assert '%1' in d[k] and '%2' in d[k], k
for k in ('inf_gnss_before', 'inf_gnss_now'): assert '%1' in d[k] and '%2' in d[k] and '%3' in d[k], k
P
done
echo 'PASS GPS XTRA experiment (plan 4 L3): offered only on Oppo ROMs with a missing CA dir, before numbers recorded, one-line copy bound at post-fs-data, fuse/stale/failed bind, undo + installer give the value back, WebUI + 13 locales'
)

t_aa_wifi_plan4() (
# Plan 4 L4 (owner 04.12): wireless Android Auto. While car mode is on, Wi-Fi scan throttling
# is off; the value from before comes back when it ends, unless something else changed it.
# Runs on route events and the half-hour pass only; ASB's own scan-throttle writers keep off
# while it holds and hand their value to it instead.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_aa_wifi.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL aa wifi: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/d"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
[ "$1" = path ] && [ -e "$AA_ST/aa" ] && echo "package:/data/app/x/base.apk"
exit 0
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "$1" = uimode ] || exit 0
n=$(( $(cat "$AA_ST/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$AA_ST/n"
c=false; [ -e "$AA_ST/car" ] && c=true
[ -e "$AA_ST/car_at" ] && [ "$n" -ge "$(cat "$AA_ST/car_at")" ] && c=true
[ -e "$AA_ST/off_at" ] && [ "$n" -ge "$(cat "$AA_ST/off_at")" ] && c=false
echo "  mCarModeEnabled=$c mCarModeEnableFlags=0"
X
cat > "$T/bin/settings" <<'X'
#!/bin/sh
f="$AA_ST/settings"; touch "$f"
case "$1" in
  get) v="$(sed -n "s/^$3=//p" "$f")"; echo "${v:-null}" ;;
  put) grep -v "^$3=" "$f" > "$f.t"; echo "$3=$4" >> "$f.t"; mv "$f.t" "$f" ;;
  delete) grep -v "^$3=" "$f" > "$f.t"; mv "$f.t" "$f" ;;
esac
X
printf '#!/bin/sh\nexit 1\n' > "$T/bin/pgrep"
chmod +x "$T/bin/"*
run() { AA_ST="$T" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_AA_DIR="$T/d" ASB_AA_STEP=0 sh "$S" "$@"; }
thr() { sed -n 's/^wifi_scan_throttle_enabled=//p' "$T/settings"; }

echo 'wifi_scan_throttle_enabled=1' > "$T/settings"
o="$(run status)"; for w in installed=no on=0 car=no active=no throttle=1 watch=no; do
  printf '%s\n' "$o" | grep -qx "$w" || fail "status lacks $w: $o"; done
[ "$(run enable)" = result=not_installed ] || fail 'enabled without Android Auto'
: > "$T/aa"
[ "$(run enable)" = result=ok ] || fail enable
[ -f "$T/d/on" ] || fail 'on not recorded'
[ "$(thr)" = 1 ] || fail 'changed without car mode'
# Car mode on: throttling off, the old value kept; off again: it comes back.
: > "$T/car"; run check
[ "$(thr)" = 0 ] || fail 'not off in the car'
[ "$(cat "$T/d/active")" = 1 ] || fail 'old value not kept'
run status | grep -qx 'active=yes' || fail 'status active'
run check; [ "$(cat "$T/d/active")" = 1 ] || fail 'second pass overwrote the kept value'
rm -f "$T/car"; run check
[ "$(thr)" = 1 ] || fail 'not given back'
[ -f "$T/d/active" ] && fail 'active left'
# Someone else changed it while in the car: left as it is.
: > "$T/car"; run check; echo 'wifi_scan_throttle_enabled=1' > "$T/settings"
rm -f "$T/car"; run check
[ "$(thr)" = 1 ] || fail 'foreign value overwritten'
grep -q 'not ours' "$T/d/log" || fail 'foreign value not logged'
# No value before (key unset): deleted again afterwards.
: > "$T/settings"; : > "$T/car"; run check; [ "$(thr)" = 0 ] || fail 'unset: not off'
rm -f "$T/car"; run check; grep -q '^wifi_scan_throttle_enabled=' "$T/settings" && fail 'unset value not deleted'
# Route event: projection starts a few looks later - caught within the bounded wait.
echo 'wifi_scan_throttle_enabled=1' > "$T/settings"; echo 0 > "$T/n"; echo 3 > "$T/car_at"
ASB_AA_TRIES=5 run route; [ "$(thr)" = 0 ] || fail 'route: start not caught'
[ "$(cat "$T/n")" = 3 ] || fail "route: kept looking after the start ($(cat "$T/n"))"
# ... and ends a few looks after the car's Wi-Fi left.
echo 0 > "$T/n"; rm -f "$T/car_at"; : > "$T/car"; echo 2 > "$T/off_at"
ASB_AA_TRIES=5 run route; [ "$(thr)" = 1 ] || fail 'route: end not caught'
rm -f "$T/car" "$T/off_at"
# Bounded: no car mode at all ends after the tries.
echo 0 > "$T/n"; ASB_AA_TRIES=4 run route; [ "$(cat "$T/n")" = 5 ] || fail "route: not bounded ($(cat "$T/n"))"
[ -d "$T/d/busy" ] && fail 'busy left'
# A second route event while one waits does nothing.
mkdir "$T/d/busy"; echo 0 > "$T/n"; run route; [ "$(cat "$T/n")" = 0 ] || fail 'parallel route pass'
rmdir "$T/d/busy"
# Disable while in the car gives the value back; uninstall too.
: > "$T/car"; run check; [ "$(thr)" = 0 ] || fail 'pre-disable'
[ "$(run disable)" = result=ok ] || fail disable
[ "$(thr)" = 1 ] || fail 'disable did not give back'; [ -f "$T/d/on" ] && fail 'on left'
run check; [ "$(thr)" = 1 ] || fail 'acted while off'
run enable >/dev/null; [ "$(thr)" = 0 ] || fail 'enable in the car'
run uninstall; [ "$(thr)" = 1 ] || fail 'uninstall did not give back'; [ -d "$T/d" ] && fail 'state left'
rm -f "$T/car"

# ASB's own writers hand their value over while it holds.
grep -q 'aa_wifi}/active' "$ROOT/runtime/asb_net_apply.sh" || fail 'net apply does not defer'
grep -q 'aa_wifi}/active' "$ROOT/runtime/asb_bt_link_watch.sh" || fail 'bt link watch does not defer'
grep -q 'asb_aa_wifi.sh" route' "$ROOT/runtime/asb_net_routes.sh" || fail 'route hook'
grep -q 'asb_aa_wifi.sh" check' "$ROOT/service.sh" || fail 'service hook'
grep -q 'aa_wifi/on' "$ROOT/service.sh" || fail 'watcher not started for it'
grep -q 'asb_aa_wifi.sh" uninstall' "$ROOT/uninstall.sh" || fail 'uninstall hook'
for wf in build-test.yml build-release.yml; do
  [ "$(grep -c '"runtime/asb_aa_wifi.sh"' "$ROOT/.github/workflows/$wf")" -ge 2 ] || fail "workflow $wf"
done
grep -q 'cfgRenderAaWifiCard(list)' "$ROOT/webroot/index.html" || fail 'card not rendered'
python3 - "$ROOT" <<'PY' || fail 'locales'
import json, sys, os
d = os.path.join(sys.argv[1], 'webroot', 'i18n')
for loc in 'en ru uk de es fr it pt tr id hy ar zh'.split():
    j = json.load(open(os.path.join(d, loc + '.json'), encoding='utf-8'))
    for k in ('inf_aa_title', 'inf_aa_hint', 'inf_aa_active', 'inf_aa_nowatch', 'inf_aa_wait', 'inf_aa_chip_car',
              'inf_aa_on', 'inf_aa_off', 'inf_aa_done_on', 'inf_aa_done_off'):
        assert j.get(k), (loc, k)
PY
echo 'PASS Android Auto Wi-Fi (plan 4 L4): scan throttling off only while car mode is on, old value back after (unless changed), route events with a bounded wait, no parallel pass, disable/uninstall give back, ASB writers defer, WebUI + 13 locales'
)

t_cn_gms_plan4() (
# Plan 4 L6 (owner 04.12): Google features on a Chinese ColorOS build. Offered only on a CN
# region build whose permissions XML declares the China-mode feature as plain self-closing
# lines; from the next boot post-fs-data binds a copy without exactly those lines (fuse,
# stale, overlay-block and readback checks); undo binds nothing again.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_cn_gms.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL cn gms: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/p" "$T/d"
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
[ "$1" = ro.vendor.oplus.regionmark ] && cat "$CG_ST/region" 2>/dev/null
exit 0
X
cat > "$T/bin/pm" <<'X'
#!/bin/sh
[ "$1 $2" = "has-feature cn.google.services" ] || exit 0
grep -q 'cn.google.services' "$CG_ST/p/f.xml" && echo true || echo false
X
cat > "$T/bin/fakemount" <<'X'
#!/bin/sh
[ "$1" = --bind ] || exit 1
[ -e "$CG_ST/mountfail" ] && exit 1
cat "$2" > "$3"
X
chmod +x "$T/bin/"*
stock() {
  printf '<?xml version="1.0" encoding="utf-8"?>\n<permissions>\n    <feature name="cn.google.services" />\n    <feature name="com.google.android.feature.services_updater"/>\n    <feature name="com.google.android.feature.GOOGLE_BUILD" />\n</permissions>\n' > "$T/p/f.xml"
}
stock; cp "$T/p/f.xml" "$T/stock.xml"
echo CN > "$T/region"
run() { CG_ST="$T" PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_CG_DIR="$T/d" ASB_CG_FILES="$T/p/none.xml $T/p/f.xml" \
  ASB_CG_BLOCK="$T/blocked" ASB_CG_MOUNT="$T/bin/fakemount" sh "$S" "$@"; }

o="$(run status)"
for w in rom_cn=yes feature=yes "target=$T/p/f.xml" state=off offer=yes; do
  printf '%s\n' "$o" | grep -qx "$w" || fail "status lacks $w: $o"
done
# Not offered: a global build; a file that names the feature in another form.
echo EUEX > "$T/region"; run status | grep -qx offer=no || fail 'offered on a global build'
[ "$(run apply)" = result=not_cn ] || fail 'applied on a global build'
echo CN > "$T/region"
printf '<permissions>\n  <feature name="cn.google.services"\n     />\n</permissions>\n' > "$T/p/f.xml"
run status | grep -qx offer=no || fail 'offered for a multi-line element'
[ "$(run apply)" = result=unsupported ] || fail 'applied to a multi-line element'
[ -f "$T/d/state" ] && fail 'state written for an unsupported file'
stock

# Start, then boot: only the two feature lines go, everything else byte for byte.
[ "$(run apply)" = 'result=ok reboot=1' ] || fail apply
run status | grep -qx state=after_reboot || fail 'state after apply'
[ "$(run apply)" = result=already ] || fail 'second apply'
run boot
grep -Eq 'cn\.google\.services|services_updater' "$T/p/f.xml" && fail 'lines not removed'
grep -q 'GOOGLE_BUILD' "$T/p/f.xml" || fail 'other feature removed'
[ "$(grep -Ev 'cn\.google\.services|services_updater' "$T/stock.xml" | cksum)" = "$(cksum < "$T/p/f.xml")" ] || fail 'other lines changed'
[ -f "$T/d/pending" ] || fail 'fuse not set'
run status | grep -qx state=active || fail 'state active'
run booted; [ -f "$T/d/pending" ] && fail 'fuse not cleared'
# Fuse: a boot with the bind that did not complete skips the next one.
stock; : > "$T/d/pending"; run boot
grep -q 'cn.google.services' "$T/p/f.xml" || fail 'bound despite the fuse'
run status | grep -qx state=fused || fail 'state fused'
rm -f "$T/d/fused"
# Overlays blocked by boot protection: skipped, reported.
: > "$T/blocked"; run boot
grep -q 'cn.google.services' "$T/p/f.xml" || fail 'bound while overlays are blocked'
run status | grep -qx state=fused || fail 'blocked overlays not reported'
rm -f "$T/blocked"
# Stale: the system file changed form (update).
printf '<permissions>\n  <feature name="cn.google.services"\n     />\n</permissions>\n' > "$T/p/f.xml"
run boot; grep -q '<feature name="cn.google.services"$' "$T/p/f.xml" || fail 'bound over a changed file'
run status | grep -qx state=stale || fail 'state stale'
# A refused bind leaves no fuse behind.
stock; rm -f "$T/d/stale"; : > "$T/mountfail"; run boot
[ -f "$T/d/pending" ] && fail 'fuse left after a failed bind'
rm -f "$T/mountfail"
# Undo: nothing bound from the next boot.
[ "$(run undo)" = 'result=ok reboot=1' ] || fail undo
run status | grep -qx state=off || fail 'state after undo'
run boot; grep -q 'cn.google.services' "$T/p/f.xml" || fail 'bound after undo'

grep -q 'asb_cn_gms.sh" boot' "$ROOT/post-fs-data.sh" || fail 'post-fs-data hook'
grep -q 'asb_cn_gms.sh" booted' "$ROOT/service.sh" || fail 'service hook'
grep -q 'data/adb/asb/cn_gms' "$ROOT/uninstall.sh" || fail 'uninstall cleanup'
for wf in build-test.yml build-release.yml; do
  [ "$(grep -c '"runtime/asb_cn_gms.sh"' "$ROOT/.github/workflows/$wf")" -ge 2 ] || fail "workflow $wf"
done
grep -q 'cfgRenderCnGmsCard(list)' "$ROOT/webroot/index.html" || fail 'card not rendered'
python3 - "$ROOT" <<'PY' || fail 'locales'
import json, sys, os
d = os.path.join(sys.argv[1], 'webroot', 'i18n')
for loc in 'en ru uk de es fr it pt tr id hy ar zh'.split():
    j = json.load(open(os.path.join(d, loc + '.json'), encoding='utf-8'))
    for k in ('inf_cng_title', 'inf_cng_offer', 'inf_cng_after', 'inf_cng_active', 'inf_cng_stale', 'inf_cng_started', 'inf_cng_undone'):
        assert j.get(k), (loc, k)
PY
echo 'PASS Google features on CN ColorOS (plan 4 L6): offered only on CN builds with plain feature lines, copy without exactly those lines bound at post-fs-data, fuse/overlay block/stale/failed bind, undo, WebUI + 13 locales'
)

t_lsp_catalog_plan4() (
# Plan 4 L7 (owner 04.12): the Infirmary's catalogue of checked LSPosed fixes for ColorOS.
# Read-only: installed / enabled / scoped as the author says, from Package Manager and the
# same LSPosed inventory asbdiag reads. ASB ships and installs none of them.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_lsp_catalog.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL lsp catalog: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/lspd/config"
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
case "$1" in
  ro.build.version.oplusrom) cat "$LC_ST/rom" 2>/dev/null ;;
  ro.vendor.oplus.regionmark) echo CN ;;
esac
exit 0
X
cat > "$T/bin/pm" <<'X'
#!/bin/sh
case "$1" in
  path) grep -qx "$2" "$LC_ST/pkgs" && echo "package:/data/app/$2/base.apk" ;;
  list) [ "$2" = packages ] && grep -i "$3" "$LC_ST/pkgs" | sed 's/^/package:/' ;;
esac
exit 0
X
cat > "$T/bin/gov" <<'X'
#!/bin/sh
[ "$1 $2" = "--lspd modules" ] || exit 1
cat "$LC_ST/inv"
X
chmod +x "$T/bin/"*
run() { LC_ST="$T" PATH="$T/bin:$PATH" ASB_LSPD_DIR="$T/lspd" ASB_GOV_BIN="$T/bin/gov" sh "$S" status; }
echo V17.0.1 > "$T/rom"
printf 'io.github.artifical0.fcmfix.coloros\nio.github.makish003.aodnotify\ncom.example.FKColorOS\n' > "$T/pkgs"
cat > "$T/inv" <<'X'
format=v1
module|io.github.artifical0.fcmfix.coloros|1|2
scope|io.github.artifical0.fcmfix.coloros|system|0
scope|io.github.artifical0.fcmfix.coloros|com.oplus.battery|0
module|io.github.makish003.aodnotify|1|1
scope|io.github.makish003.aodnotify|com.android.systemui|0
module|com.example.FKColorOS|0|1
X
o="$(run)"
for w in rom=oplus major=17 cn=yes lsposed=yes db=ok mod_fcmfix=enabled mod_aodnotify=scope miss_aodnotify=com.oplus.aod mod_fkcoloros=disabled; do
  printf '%s\n' "$o" | grep -qx "$w" || fail "lacks $w: $o"
done
# The old upstream package counts too; an app LSPosed does not list is "installed".
printf 'com.kooritea.fcmfix\n' > "$T/pkgs"; printf 'format=v1\n' > "$T/inv"
o="$(run)"
printf '%s\n' "$o" | grep -qx mod_fcmfix=installed || fail "upstream package: $o"
printf '%s\n' "$o" | grep -qx mod_aodnotify=missing || fail "missing: $o"
printf '%s\n' "$o" | grep -qx mod_fkcoloros=missing || fail "missing pattern: $o"
# "android" stands for the framework on older LSPosed.
printf 'com.kooritea.fcmfix\n' > "$T/pkgs"
printf 'format=v1\nmodule|com.kooritea.fcmfix|1|2\nscope|com.kooritea.fcmfix|android|0\nscope|com.kooritea.fcmfix|com.oplus.battery|0\n' > "$T/inv"
run | grep -qx mod_fcmfix=enabled || fail 'android scope not taken for system'
# No LSPosed, another ROM.
rm -rf "$T/lspd"; : > "$T/rom"
o="$(run)"
for w in rom=other lsposed=no db=none; do printf '%s\n' "$o" | grep -qx "$w" || fail "lacks $w: $o"; done
# Read-only: nothing but the inventory read and package queries.
grep -Eq 'scope-add|scope-del|module-set|settings put|pm (install|enable|disable)' "$S" && fail 'writes something'
for wf in build-test.yml build-release.yml; do
  [ "$(grep -c '"runtime/asb_lsp_catalog.sh"' "$ROOT/.github/workflows/$wf")" -ge 2 ] || fail "workflow $wf"
done
grep -q 'cfgRenderLspCatalogCard(list)' "$ROOT/webroot/index.html" || fail 'card not rendered'
python3 - "$ROOT" <<'PY' || fail 'locales'
import json, sys, os
d = os.path.join(sys.argv[1], 'webroot', 'i18n')
for loc in 'en ru uk de es fr it pt tr id hy ar zh'.split():
    j = json.load(open(os.path.join(d, loc + '.json'), encoding='utf-8'))
    for k in ('inf_lsp_title', 'inf_lsp_hint', 'inf_lsp_nolsp', 'inf_lsp_st_on', 'inf_lsp_st_scope', 'inf_lsp_st_off',
              'inf_lsp_st_none', 'inf_lsp_open', 'inf_lsp_fcm', 'inf_lsp_aod', 'inf_lsp_fk'):
        assert j.get(k), (loc, k)
    assert '%1' in j['inf_lsp_st_scope'], loc
PY
echo 'PASS LSPosed catalogue (plan 4 L7): installed / enabled / scope per module from PM + the LSPosed inventory, upstream and ColorOS FCMFix packages, read-only, WebUI + 13 locales'
)

t_athena_nofrozen_plan4() (
# Plan 4 L5 (owner 04.12): a chosen app goes on Athena's no-freeze list (secure no_frozen) next
# to its Doze exemption, only where Athena is installed; restore takes out only what ASB added;
# Athena dropping an entry shows as "needs attention" and the boot reapply puts it back.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
S="$ROOT/runtime/asb_notif_fix.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL athena no_frozen: $*" >&2; exit 1; }
mkdir -p "$T/bin" "$T/st" "$T/d" "$T/mod/config" "$T/mod/runtime"
cp "$ROOT/runtime/asb_appops.sh" "$ROOT/runtime/asb_settings.sh" "$T/mod/runtime/"
printf 'athena_service=stock\n' > "$T/mod/config/governor.conf"
printf 'org.telegram.messenger 10234\ncom.whatsapp 10300\n' > "$T/st/pkgs"
: > "$T/st/ops"; printf 'system,com.google.android.gms,10120\n' > "$T/st/wl"; : > "$T/st/athena"
printf 'com.whatsapp,com.oplus.ota' > "$T/st/nfz"
cat > "$T/bin/pm" <<'X'
#!/bin/sh
case "$*" in
  "list packages -3 -U") sed 's/^\([^ ]*\) \(.*\)$/package:\1 uid:\2/' "$NF_ST/pkgs" ;;
  "path com.oplus.athena") [ -e "$NF_ST/athena" ] && echo package:/system_ext/priv-app/Athena/Athena.apk ;;
esac
exit 0
X
cat > "$T/bin/appops" <<'X'
#!/bin/sh
exit 0
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
[ "$1 $2" = "deviceidle whitelist" ] || exit 0
case "${3:-}" in
  '') cat "$NF_ST/wl" ;;
  +*) echo "user,${3#+},1" >> "$NF_ST/wl" ;;
  -*) grep -v "^user,${3#-}," "$NF_ST/wl" > "$NF_ST/wl.t"; mv "$NF_ST/wl.t" "$NF_ST/wl" ;;
esac
X
cat > "$T/bin/cmd" <<'X'
#!/bin/sh
case "$2 $3" in "get restrict-background") echo "Restrict background status: disabled" ;; esac
exit 0
X
cat > "$T/bin/am" <<'X'
#!/bin/sh
[ "$1" = get-standby-bucket ] && echo 10
exit 0
X
cat > "$T/bin/settings" <<'X'
#!/bin/sh
[ "${1:-}" = --user ] && shift 2
case "$1 $2 $3" in
  "get secure no_frozen") if [ -e "$NF_ST/nfz" ]; then cat "$NF_ST/nfz"; echo; else echo null; fi ;;
  "put secure no_frozen") [ -e "$NF_ST/refuse" ] || printf '%s' "$4" > "$NF_ST/nfz" ;;
  "delete secure no_frozen") rm -f "$NF_ST/nfz" ;;
  "get global low_power") echo 0 ;;
  "get system screen_off_timeout") echo 30000 ;;
  *) echo null ;;
esac
X
cat > "$T/bin/content" <<'X'
#!/bin/sh
exit 1
X
chmod +x "$T/bin/"*
run() { PATH="$T/bin:$PATH" NF_ST="$T/st" MODDIR="$T/mod" ASB_NF_DIR="$T/d" sh "$S" "$@"; }
out="$(run set org.telegram.messenger com.whatsapp)"
printf '%s\n' "$out" | grep -qx 'result=ok' || fail "set: $out"
[ "$(cat "$T/st/nfz")" = 'com.whatsapp,com.oplus.ota,org.telegram.messenger' ] || fail "list after set: $(cat "$T/st/nfz")"
printf '%s\n' "$out" | grep -q '^row|org.telegram.messenger|1|.*|yes$' || fail "row: $out"
[ "$(awk -F'|' '$1 == "org.telegram.messenger" { print $14 }' "$T/d/notif_fix")" = 1 ] || fail 'ASB-added flag'
[ "$(awk -F'|' '$1 == "com.whatsapp" { print $14 }' "$T/d/notif_fix")" = 0 ] || fail 'owner entry flagged as ASB'
grep -q '^user,org.telegram.messenger,' "$T/st/wl" || fail 'Doze exemption missing'
out="$(run status)"
printf '%s\n' "$out" | grep -q 'findings=.*athena_nofrozen' || fail "finding: $out"
# Athena drops the entry: status says so, the boot reapply puts it back.
printf 'com.whatsapp,com.oplus.ota' > "$T/st/nfz"
run status | grep -q '^row|org.telegram.messenger|0|.*|no$' || fail 'dropped entry not reported'
run reapply
tr ',' '\n' < "$T/st/nfz" | grep -qx org.telegram.messenger || fail 'reapply did not put it back'
# Untick: only what ASB added goes; the owner's own entries stay.
run set >/dev/null
[ "$(cat "$T/st/nfz")" = 'com.whatsapp,com.oplus.ota' ] || fail "restore: $(cat "$T/st/nfz")"
# A list that held only ASB's entry is deleted, not left as an empty string.
rm -f "$T/st/nfz"; run set org.telegram.messenger >/dev/null
[ "$(cat "$T/st/nfz")" = org.telegram.messenger ] || fail 'add to an absent list'
run restore-all; [ ! -e "$T/st/nfz" ] || fail "empty list left: '$(cat "$T/st/nfz")'"
# No Athena: nothing is written, the column reads na, the old finding stays.
rm -f "$T/st/athena"; printf 'x' > "$T/st/nfz"
out="$(run set org.telegram.messenger)"
[ "$(cat "$T/st/nfz")" = x ] || fail 'written without Athena'
printf '%s\n' "$out" | grep -q '^row|org.telegram.messenger|1|.*|na$' || fail "na row: $out"
run status | grep -q 'findings=.*athena_on' || fail 'athena_on finding without Athena'
# A record from before L5 (13 fields) restores without touching the list.
run restore-all; : > "$T/st/athena"; printf 'org.telegram.messenger' > "$T/st/nfz"
printf 'org.telegram.messenger|10234|0|default|default|default|default|default|default|0|0|0|1\n' > "$T/d/notif_fix"
run restore-all; [ "$(cat "$T/st/nfz")" = org.telegram.messenger ] || fail 'old record removed an entry it never added'
grep -q "nfz: f\[11\]" "$ROOT/webroot/index.html" && grep -q "athena_nofrozen: T('nf_f_athena_nofrozen'" "$ROOT/webroot/index.html" || fail 'WebUI'
for l in "$ROOT"/webroot/i18n/*.json; do
  grep -q '"nf_part_frozen"' "$l" && grep -q '"nf_f_athena_nofrozen"' "$l" || fail "locale ${l##*/}"
done
echo 'PASS Athena no_frozen (plan 4 L5): chosen apps added only with Athena installed, owner entries untouched, dropped entry reported and re-added at boot, empty list deleted, old records safe, WebUI + 13 locales'
)

t_audio_dac_class_runtime() (
# Group suggestion (04.12): the Hi-Fi DAC switch becomes a choice of the headphone amplifier
# class. audio_dac_hifi=1 keeps the class H Hi-Fi mode, 2 sets class AB Hi-Fi in every headphone
# path; both turn the headphone companders off, 0 leaves the mixer file alone. The legacy
# spellings still mean class H, and asbdiag checks the class that was chosen.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL audio dac class: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
printf '<ctl name="RX HPH Mode" value="CLS_H_ULP" />\n<ctl name="RX HPH Mode" value="CLS_H_LOHIFI" />\n<ctl name="HPHL Compander" value="1" />\n<ctl name="HPHR Compander" value="1" />\n' > "$T/m.xml"
for c in "0 0 CLS_H_ULP,CLS_H_LOHIFI 1" "1 1 CLS_H_HIFI,CLS_H_HIFI 0" "on 1 CLS_H_HIFI,CLS_H_HIFI 0" "2 2 CLS_AB_HIFI,CLS_AB_HIFI 0" "junk 0 CLS_H_ULP,CLS_H_LOHIFI 1"; do
  set -- $c
  printf 'audio_dac_hifi=%s\n' "$1" > "$T/c.conf"; cp "$T/m.xml" "$T/t.xml"
  r="$(sh -c '. "$1/runtime/asb_tweaks.sh" >/dev/null 2>&1; m="$(asb_tw_dac_mode "$2")"; [ "$m" = 0 ] || asb_tw_aggr_audio "$3" "$m"; echo "$m"' _ "$ROOT" "$T/c.conf" "$T/t.xml")"
  [ "$r" = "$2" ] || fail "audio_dac_hifi=$1 read as $r"
  got="$(sed -n 's/.*RX HPH Mode" value="\([A-Z_]*\)".*/\1/p' "$T/t.xml" | paste -sd, -)"
  [ "$got" = "$3" ] || fail "audio_dac_hifi=$1 wrote $got"
  [ "$(grep -c 'Compander" value="1"' "$T/t.xml")" = "$(( $4 * 2 ))" ] || fail "audio_dac_hifi=$1 companders"
done
printf 'AUDIO_AGGRESSIVE=1\n' > "$T/c.conf"
[ "$(sh -c '. "$1/runtime/asb_tweaks.sh" >/dev/null 2>&1; asb_tw_dac_mode "$2"' _ "$ROOT" "$T/c.conf")" = 1 ] || fail "legacy AUDIO_AGGRESSIVE no longer means class H"
grep -q 'case "${_aud_aggr:-0}" in 1|on|aggressive) _aud_aggr=1; _aud_cls=CLS_H_HIFI ;; 2) _aud_cls=CLS_AB_HIFI ;;' "$ROOT/tools/asb_diag.sh" \
  && grep -q 'V "Aggressive: RX HPH Mode = $_aud_cls"' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not check the chosen class"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
grep -q '2) _audio_l="$(_join "$_audio_l" "$T_A_DAC (AB)")"' "$ROOT/action.sh" || fail "Action does not name class AB"
for f in "$ROOT"/common/*text.sh; do grep -q '^ASB_D_MIXER_AB=' "$f" || fail "installer line missing in ${f##*/}"; done
echo "PASS audio dac class: 0 leaves the mixer alone, 1/on/legacy = class H Hi-Fi, 2 = class AB Hi-Fi in every headphone path, companders off in both, asbdiag checks the chosen class, Action and installer name it"
)

t_dsp_follow_runtime() (
# V66 test35: +30 dB on LHDC 192 kHz made no difference, DSP on or off. The global effect sat on
# the 48 kHz mixer (state STARTING, "registered, enabled, not suspended") while Bluetooth played
# on an output of its own, and the action screen still said "processed". Checked here:
#  - asb_dsp_live_where tells on_music / stranded / direct / idle / none from a real-format dump,
#    by the route's device (a notification on the speaker is not the music on Bluetooth), with a
#    numeric thread type too, and input threads ignored;
#  - asb_dsp_follow.sh restarts the attacher only when stranded (twice, 4 s apart), records the
#    result, keeps to its hourly limit, and never restarts for a direct output, a playing effect
#    or nothing playing;
#  - the route watcher asks for one look on playback start or a route change (filtered) and on
#    a new stream (outputs=all), and the action screen and asbdiag stop calling a stranded or
#    direct effect "processed", in 13 languages.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL dsp follow: $*" >&2; fail=1; }
TB="$(printf '\t')"
mk() { # $1 file $2 effect thread type $3 bt thread type $4 bt standby $5 speaker standby
  {
    printf '%s\n' "Output thread 0xa, name AudioOut_25, tid 1, type 0 (MIXER):" "  Standby: $5" "  Sample rate: 48000 Hz" "  Output devices: 0x2 (AUDIO_DEVICE_OUT_SPEAKER)"
    [ "$2" = spk ] && printf '%s\n' "${TB}Effect ID 7:" "${TB}${TB}Session State Registered Internal Enabled Suspended:" "${TB}${TB}0       2     y          n        y       n" "${TB}${TB}- UUID: a5b10001-7e55-4c60-9f21-415342445350"
    printf '%s\n' "Output thread 0xb, name AudioOut_9D, tid 2, type $3:" "  Standby: $4" "  Sample rate: 192000 Hz" "  Output devices: 0x80 (AUDIO_DEVICE_OUT_BLUETOOTH_A2DP)"
    [ "$2" = bt ] && printf '%s\n' "${TB}Effect ID 9:" "${TB}${TB}Session State Registered Internal Enabled Suspended:" "${TB}${TB}0       3     y          n        y       n" "${TB}${TB}- UUID: a5b10001-7e55-4c60-9f21-415342445350"
    printf '%s\n' "Input thread 0xc, name AudioIn_3, tid 3, type 3 (RECORD):" "  Standby: no"
  } > "$1"
}
mk "$T/stranded" spk '0 (MIXER)' no yes
mk "$T/direct" spk '1 (DIRECT)' no yes
mk "$T/bitp" spk '8' no yes
mk "$T/onmusic" bt '0 (MIXER)' no yes
mk "$T/idle" spk '0 (MIXER)' yes yes
mk "$T/notif" spk '0 (MIXER)' yes no
mk "$T/none" x '0 (MIXER)' no yes
. "$ROOT/runtime/asb_dsp_live.sh"
w() { asb_dsp_live_where "$T/$1" "$2"; }
case "$(w stranded bt)" in "where=stranded eff=AudioOut_25 eff_type=MIXER play=AudioOut_9D play_type=MIXER play_rate=192000") ;; *) f "stranded: $(w stranded bt)" ;; esac
case "$(w direct bt)" in where=direct*play_type=DIRECT*) ;; *) f "direct: $(w direct bt)" ;; esac
case "$(w bitp bt)" in where=direct*play_type=BIT_PERFECT*) ;; *) f "numeric bit-perfect type: $(w bitp bt)" ;; esac
case "$(w onmusic bt)" in where=on_music*) ;; *) f "on music: $(w onmusic bt)" ;; esac
case "$(w idle bt)" in where=idle*) ;; *) f "idle: $(w idle bt)" ;; esac
case "$(w notif bt)" in where=idle*) ;; *) f "a speaker sound counted as the Bluetooth music: $(w notif bt)" ;; esac
case "$(w notif speaker)" in where=on_music*) ;; *) f "speaker route: $(w notif speaker)" ;; esac
case "$(w none bt)" in where=none) ;; *) f "no effect: $(w none bt)" ;; esac

# The follow look, with the framework stubbed.
run() { # $1 phase before the restart, $2 phase the new attacher leaves, $3 restarts already this hour
  S="$T/run_$1_$2_$3"; mkdir -p "$S/bin" "$S/mod/runtime" "$S/dev"
  cp "$ROOT/runtime/asb_dsp_live.sh" "$ROOT/runtime/asb_dsp_follow.sh" "$S/mod/runtime/"
  echo "$1" > "$S/phase"
  printf '#!/bin/sh\ncat "%s/$(cat %s/phase)"\n' "$T" "$S" > "$S/bin/dumpsys"
  printf '#!/bin/sh\necho "$*" >> %s/pkill\n' "$S" > "$S/bin/pkill"
  printf '#!/bin/sh\nexec %s 0.2\n' "$(command -v sleep)" > "$S/bin/sleep"
  printf '#!/bin/sh\nexit 0\n' > "$S/bin/killall"
  printf '#!/bin/sh\necho bt\n' > "$S/bin/getprop"
  printf '#!/bin/sh\necho launched >> %s/launch\necho %s > %s/phase\n' "$S" "$2" "$S" > "$S/att"
  chmod +x "$S/bin/"* "$S/att"
  if [ "$3" -gt 0 ]; then printf 'restarts=%s\nwin=%s\n' "$3" "$(date +%s)" > "$S/dev/follow"; fi
  PATH="$S/bin:$PATH" MODDIR="$S/mod" ASB_DSP_FOLLOW_STATE="$S/dev/follow" ASB_DSP_ATTACH_BIN="$S/att" \
    ASB_DSP_FOLLOW_LOG="$S/events" sh "$S/mod/runtime/asb_dsp_follow.sh" bt >/dev/null 2>&1
  wait
}
st() { sed -n "s/^$2=//p" "$T/run_$1/dev/follow" 2>/dev/null; }
run stranded onmusic 0
[ -s "$T/run_stranded_onmusic_0/launch" ] || f "stranded: the attacher was not restarted"
grep -q asb_dsp_attach "$T/run_stranded_onmusic_0/pkill" 2>/dev/null || f "stranded: the old attacher was not stopped"
[ "$(st stranded_onmusic_0 result)" = reattached_on_music ] || f "stranded: result $(st stranded_onmusic_0 result)"
[ "$(st stranded_onmusic_0 restarts)" = 1 ] || f "stranded: restarts $(st stranded_onmusic_0 restarts)"
grep -q 'action=dsp_follow from=AudioOut_25 play=AudioOut_9D/MIXER/192000 result=reattached_on_music' "$T/run_stranded_onmusic_0/events" 2>/dev/null || f "stranded: no event line"
[ -d "$T/run_stranded_onmusic_0/dev/follow.lock" ] && f "the lock was left behind"
run stranded stranded 4
[ -s "$T/run_stranded_stranded_4/launch" ] && f "restarted past the hourly limit"
[ "$(st stranded_stranded_4 result)" = limit ] || f "limit: result $(st stranded_stranded_4 result)"
run stranded stranded 1
[ "$(st stranded_stranded_1 result)" = reattached_still_stranded ] || f "still stranded: result $(st stranded_stranded_1 result)"
for ph in direct onmusic idle none; do
  run "$ph" onmusic 0
  [ -s "$T/run_${ph}_onmusic_0/launch" ] && f "$ph: the attacher was restarted"
done
[ "$(st direct_onmusic_0 result)" = direct_output ] || f "direct: result $(st direct_onmusic_0 result)"
[ "$(st direct_onmusic_0 play_rate)" = 192000 ] || f "direct: rate not recorded"
[ "$(st onmusic_onmusic_0 result)" = ok ] || f "on music: result $(st onmusic_onmusic_0 result)"

# Wiring.
SVC="$ROOT/service.sh"
grep -q '_dsp_follow_ask() {' "$SVC" || f "service.sh has no follow ask"
grep -q 'case "+$_f+" in \*"+$_now+"\*) _dsp_follow_ask "$_now" ;; esac' "$SVC" || f "the filtered watcher does not ask on playback start / route change"
grep -q '\[ "$_aa_sig" != "$_all_sig" \] && _dsp_follow_ask ""' "$SVC" || f "outputs=all never asks"
grep -q 'where=stranded\*) _f "       $T_A_ON_STRAND"' "$ROOT/action.sh" || f "action.sh still says processed for a stranded effect"
grep -q 'where=direct\*) _f "       $T_A_ON_DIRECT"' "$ROOT/action.sh" || f "action.sh still says processed for a direct output"
grep -q 'effect vs music output: $_dsp_wh' "$ROOT/tools/asb_diag.sh" || f "asbdiag does not show where the effect is"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || f "system/bin/asbdiag differs from tools/asb_diag.sh"
for k in T_A_ON_STRAND T_A_ON_DIRECT; do
  want=5; [ "$k" = T_A_ON_DIRECT ] && want=4
  for fl in "$ROOT/action.sh" "$ROOT"/runtime/i18n/action_*.sh; do
    line="$(grep -m1 "^$k=" "$fl")"
    [ -n "$line" ] || { f "$k missing in ${fl##*/}"; continue; }
    n="$(printf '%s' "$line" | grep -o '%s' | wc -l)"; [ "$n" = "$want" ] || f "$k in ${fl##*/}: $n placeholders, want $want"
  done
done
for wf in build-test build-release; do
  [ "$(grep -c 'runtime/asb_dsp_follow.sh' "$ROOT/.github/workflows/$wf.yml")" -ge 2 ] || f "$wf.yml does not ship asb_dsp_follow.sh"
done
[ "$fail" = 0 ] && echo "PASS dsp follow: a stranded effect (music on Bluetooth 192 kHz, effect on the silent 48 kHz mixer) is found and re-attached within the hourly limit, a direct output is reported and left alone, and the action screen and asbdiag stop calling either processed (13 languages)"
exit "$fail"
)

t_dsp_route_eq_runtime() (
# V66 test36 (a tester's proposal, test34-ring-eq3): the EQ of the output the music moves to.
# The per-output EQ bands (speaker / wired / bt) were published only by a settings apply, from
# whatever route was current then. Speaker -> USB DAC -> Bluetooth kept the first output's
# EQ until the WebUI was opened; with dsp_outputs=all the route was not followed at all.
#  1. the REAL asb_audio_apply.sh "route-eq <route>" publishes that output's three bands in both
#     namespaces, leaves them for the call link, and says whether a band moved;
#  2. the REAL watcher loop (virtual time) with outputs=all publishes the new route and asks for
#     its EQ once per stream event - within 10 s when the outputs' EQs differ, within the
#     minute when they do not - and the filtered watcher asks on every route change too.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL dsp route eq: $*" >&2; fail=1; }
# ---- 1. route-eq ----------------------------------------------------------------------------
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/bin"
cp "$ROOT/runtime/asb_audio_apply.sh" "$ROOT/runtime/asb_dsp_thermal.sh" "$T/mod/runtime/"
cat > "$T/mod/config/governor.conf" <<'X'
dsp_loudness=5
dsp_outputs=all
dsp_eq_speaker_b0_f=100
dsp_eq_speaker_b0_q=10
dsp_eq_speaker_b0_g=0
dsp_eq_wired_b0_f=60
dsp_eq_wired_b0_q=7
dsp_eq_wired_b0_g=30
dsp_eq_wired_b2_f=9000
dsp_eq_wired_b2_q=10
dsp_eq_wired_b2_g=-15
dsp_eq_bt_b0_f=125
dsp_eq_bt_b0_q=14
dsp_eq_bt_b0_g=-25
X
PROPS="$T/props"; export PROPS; printf 'persist.asb.dsp.route=speaker\n' > "$PROPS"
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
grep -m1 "^$1=" "$PROPS" 2>/dev/null | cut -d= -f2-
X
cat > "$T/bin/resetprop" <<'X'
#!/bin/sh
[ "$1" = "-n" ] && shift
grep -v "^$1=" "$PROPS" > "$PROPS.t" 2>/dev/null || true
printf '%s=%s\n' "$1" "$2" >> "$PROPS.t"; mv "$PROPS.t" "$PROPS"
X
cp "$T/bin/resetprop" "$T/bin/setprop"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$ASB_TEST_PKILL"\n' > "$T/bin/pkill"
chmod 755 "$T/bin"/*
ASB_TEST_PKILL="$T/pkill"; export ASB_TEST_PKILL; : > "$ASB_TEST_PKILL"
re() { MODDIR="$T/mod" ASB_DSP_ENABLE_FILE="$T/dsp_enable" PATH="$T/bin:$PATH" sh "$T/mod/runtime/asb_audio_apply.sh" route-eq "$1" >/dev/null 2>&1; }
p() { grep -m1 "^$1=" "$PROPS" | cut -d= -f2-; }
re wired; rc=$?
[ "$rc" = 0 ] || f "route-eq wired: exit $rc with bands moving"
for kv in eq_b0_f=60 eq_b0_q_x100=70 eq_b0_gain_mb=300 eq_b1_f=1000 eq_b1_gain_mb=0 eq_b2_f=9000 eq_b2_gain_mb=-150; do
  [ "$(p "persist.asb.dsp.${kv%%=*}")" = "${kv#*=}" ] || f "wired: persist.asb.dsp.${kv%%=*}=$(p "persist.asb.dsp.${kv%%=*}"), want ${kv#*=}"
  [ "$(p "persist.vendor.asb.dsp.${kv%%=*}")" = "${kv#*=}" ] || f "wired: vendor ${kv%%=*} not published"
done
re wired; rc=$?
[ "$rc" = 1 ] || f "route-eq wired again: exit $rc, want 1 (nothing moved)"
re call
[ "$(p persist.asb.dsp.eq_b0_f)" = 60 ] || f "the call link replaced the media EQ"
re bt
[ "$(p persist.vendor.asb.dsp.eq_b0_gain_mb)" = -250 ] && [ "$(p persist.vendor.asb.dsp.eq_b2_gain_mb)" = 0 ] || f "bt bands not published"
re speaker
[ "$(p persist.asb.dsp.eq_b0_gain_mb)" = 0 ] && [ "$(p persist.asb.dsp.eq_b0_f)" = 100 ] || f "speaker bands not published"
[ ! -e "$T/mod/../audio_user_policy_enabled" ] || f "route-eq recorded user consent"
grep -q 'route-eq' "$T/pkill" && f "route-eq woke the attacher itself"
[ "$(p persist.asb.dsp.route)" = speaker ] || f "route-eq changed the published route"
# ---- 2. the watcher ---------------------------------------------------------------------------
SVC="$ROOT/service.sh"
body="$T/watch.sh"
awk '/^  _prev_route=""$/ { on = 1 } on && /^\) >\/dev\/null 2>&1 &$/ { exit } on { print }' "$SVC" > "$body"
grep -q '_route_publish "$_now" all' "$body" || { echo "FAIL dsp route eq: watcher block not found" >&2; exit 1; }
# $1 scenario: differ | same | filtered. Timeline: t=300 speaker playback, t=600 Bluetooth,
# t=900 USB DAC, t=1200 a VoIP call (bt_sco).
run() {
  S="$T/w_$1"; mkdir -p "$S/mod/config" "$S/mod/runtime" "$S/props" "$S/asb" "$S/snd"
  cp "$ROOT/runtime/asb_audio_activity.sh" "$S/mod/runtime/"
  for n in 0 1 2 3; do mkdir -p "$S/snd/card0/pcm${n}p/sub0"; echo closed > "$S/snd/card0/pcm${n}p/sub0/status"; done
  case "$1" in
    differ) printf 'dsp_outputs=all\ndsp_eq_bt_b0_g=-25\ndsp_eq_wired_b0_g=30\n' > "$S/mod/config/governor.conf" ;;
    same) printf 'dsp_outputs=all\ndsp_eq_speaker_b0_f=200\ndsp_eq_wired_b0_f=300\ndsp_eq_bt_b1_g=0\n' > "$S/mod/config/governor.conf" ;;
    filtered) printf 'dsp_outputs=bt+wired\ndsp_eq_bt_b0_g=-25\n' > "$S/mod/config/governor.conf" ;;
  esac
  cat > "$S/mod/runtime/asb_audio_apply.sh" <<'X'
echo "$(cat "$MODDIR/../now") $*" >> "$MODDIR/../eq"
X
  echo 1 > "$S/props/persist.asb.dsp.enable"; echo 1 > "$S/asb/dsp_enable"; touch -d "@$(( $(date +%s) + 5 ))" "$S/asb/dsp_enable"
  echo speaker > "$S/props/persist.asb.dsp.route"; echo "screen=1" > "$S/state"
  {
    echo "S='$S'; MODDIR=\"\$S/mod\"; ASB_DSP_ROUTE_SEEN=\"\$S/asb/seen\"; ASB_DSP_ENABLE_FILE=\"\$S/asb/dsp_enable\""
    echo "ASB_DSP_TH_STATE=\"\$S/asb/th\"; ASB_DSP_TH_BAT=\"\$S/nobat\"; ASB_AUDIO_ASOUND=\"\$S/snd\"; ASB_AUDIO_STATE=\"\$S/state\""
    echo "ASB_AUDIO_PROC=\"\$S/proc\"; export ASB_AUDIO_ASOUND ASB_AUDIO_STATE ASB_AUDIO_PROC"
    cat <<'X'
unset SECONDS; SECONDS=0
_out() { if [ "$SECONDS" -ge 1200 ]; then echo 3; elif [ "$SECONDS" -ge 900 ]; then echo 2; elif [ "$SECONDS" -ge 600 ]; then echo 1; elif [ "$SECONDS" -ge 300 ]; then echo 0; else echo ""; fi; }
_world() {
  echo "$SECONDS" > "$S/now"
  for n in 0 1 2 3; do echo closed > "$S/snd/card0/pcm${n}p/sub0/status"; done
  o="$(_out)"; [ -n "$o" ] && printf 'state: RUNNING\n' > "$S/snd/card0/pcm${o}p/sub0/status"
  return 0
}
sleep() { _s=$1; while [ "$_s" -gt 0 ]; do SECONDS=$((SECONDS + 1)); _s=$((_s - 1)); _world; done; [ "$SECONDS" -gt 1500 ] && exit 0; return 0; }
getprop() { cat "$S/props/$1" 2>/dev/null; }
resetprop() { [ "$1" = -n ] && shift; printf '%s' "$2" > "$S/props/$1"; [ "$1" = persist.asb.dsp.route ] && echo "$SECONDS $2" >> "$S/routes"; return 0; }
setprop() { resetprop -n "$@"; }
pkill() { echo "$SECONDS" >> "$S/wakes"; return 0; }
killall() { return 0; }
asb_log() { :; }
asb_screen_state() { echo true; }
dumpsys() {
  echo "$SECONDS" >> "$S/dumps"
  [ "$1" = audio ] || return 0
  case "$(_out)" in
    1) d='bt_a2dp(80)' ;; 2) d='usb_headset(4000000)' ;; 3) d='bt_sco(16)' ;; *) d='speaker(2)' ;;
  esac
  printf '%s\n' '- STREAM_VOICE_CALL:' '   Devices: earpiece(1)' '- STREAM_MUSIC:' "   Devices: $d" '- STREAM_ALARM:' '   Devices: speaker(2)'
  [ -n "$(_out)" ] && printf '%s\n' '  AudioPlaybackConfiguration piid:1 type:android.media.AudioTrack state:started'
  return 0
}
_world
X
    cat "$body"
  } > "$S/run.sh"
  : > "$S/routes"; : > "$S/eq"; : > "$S/dumps"
  sh "$S/run.sh" >/dev/null 2>&1
}
at() { awk -v r="$3" -v a="$4" '$2 == r && $1 >= a { print $1; exit }' "$T/w_$1/$2" 2>/dev/null; }
run differ
t="$(at differ routes bt 600)"; [ -n "$t" ] && [ "$t" -le 612 ] || f "outputs=all, EQs differ: Bluetooth published at ${t:-never}, want by 612"
t="$(at differ eq 'route-eq' 600)"
grep -q '^6[01][0-9] route-eq bt$' "$T/w_differ/eq" || f "outputs=all: the Bluetooth EQ was not asked for within 12 s ($(tr '\n' ';' < "$T/w_differ/eq"))"
grep -q '^9[01][0-9] route-eq wired$' "$T/w_differ/eq" || f "outputs=all: the USB DAC's EQ was not asked for ($(tr '\n' ';' < "$T/w_differ/eq"))"
grep -q 'route-eq call$' "$T/w_differ/eq" || f "outputs=all: the call link was not published"
grep -q 'route-eq speaker$' "$T/w_differ/eq" && f "outputs=all: speaker EQ asked for although the route never left the speaker before Bluetooth"
n="$(wc -l < "$T/w_differ/eq")"; [ "$n" = 3 ] || f "outputs=all: $n EQ asks for 3 route changes"
n="$(awk '$1 >= 0 && $1 < 300' "$T/w_differ/dumps" | wc -l)"; [ "$n" = 0 ] || f "outputs=all: $n audio dumps with nothing playing"
n="$(wc -l < "$T/w_differ/dumps")"; [ "$n" -le 4 ] || f "outputs=all: $n audio dumps for 4 stream events"
w="$(awk '$1 >= 600 && $1 <= 615' "$T/w_differ/wakes" | wc -l)"; [ "$w" -ge 1 ] || f "outputs=all: the attacher was not woken for the new EQ"
[ "$(cat "$T/w_differ/props/persist.asb.dsp.route_allowed" 2>/dev/null)" = 0 ] && [ "$(cat "$T/w_differ/props/persist.asb.dsp.inactive_reason")" = route_call_not_in_all ] || f "outputs=all: the call link reads as processed"
run same
t="$(at same routes bt 600)"; [ -n "$t" ] && [ "$t" -le 660 ] || f "outputs=all, equal EQs: Bluetooth published at ${t:-never}, want within the minute"
grep -q 'route-eq bt$' "$T/w_same/eq" || f "outputs=all, equal EQs: the route EQ was not asked for"
run filtered
grep -q 'route-eq bt$' "$T/w_filtered/eq" && grep -q 'route-eq wired$' "$T/w_filtered/eq" || f "filtered watcher: the route EQ was not asked for on route changes ($(tr '\n' ';' < "$T/w_filtered/eq"))"
[ "$(cat "$T/w_filtered/props/persist.asb.dsp.inactive_reason")" = route_call_not_in_bt+wired ] || f "filtered watcher: inactive_reason $(cat "$T/w_filtered/props/persist.asb.dsp.inactive_reason")"
[ "$fail" = 0 ] && echo "PASS dsp route eq: speaker, USB DAC and Bluetooth each get their own EQ when the music moves, with outputs=all (within 10 s when the EQs differ, one dump per stream event) and with a filter; the call link keeps the media EQ"
exit "$fail"
)

t_dsp_ring_runtime() (
# V66 test36 (owner: "Сделай работающий вариант"): DSP for the ringtone. The global instance
# sits where Android puts music effects; ringtones, notifications and system sounds play on the
# primary output, so the attacher holds a second instance there (state in /dev/.asb/dsp_ring).
#  - asb_dsp_live_where leaves the ring instance out of eff= and says ring=ok / moved / shared,
#    and prints exactly the old line while the option is off;
#  - asb_dsp_follow.sh restarts the attacher when the policy carried the instance off (moved)
#    or the music came onto it (shared), and records the ring result;
#  - every apply mode publishes off/3/6 as ring_gain_mb 0/300/600 and never more;
#  - the option is registered in governor.conf, install.sh, the WebUI, asbdiag and 13 locales,
#    and the attacher source creates the instance on the primary output by its handle.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL dsp ring: $*" >&2; fail=1; }
TB="$(printf '\t')"
fx() { printf '%s\n' "${TB}Effect ID $1:" "${TB}${TB}Session State Registered Internal Enabled Suspended:" "${TB}${TB}0       2     y          n        y       n" "${TB}${TB}- UUID: a5b10001-7e55-4c60-9f21-415342445350"; }
mk() { # $1 file, $2 ASB effects on the primary (speaker) thread, $3 on the Bluetooth thread
  {
    printf '%s\n' "Output thread 0xa, name AudioOut_25, tid 1, type 0 (MIXER):" "  Standby: yes" "  Sample rate: 48000 Hz" "  Output devices: 0x2 (AUDIO_DEVICE_OUT_SPEAKER)"
    i=0; while [ "$i" -lt "$2" ]; do fx "1$i"; i=$((i + 1)); done
    printf '%s\n' "Output thread 0xb, name AudioOut_9D, tid 2, type 0 (MIXER):" "  Standby: no" "  Sample rate: 96000 Hz" "  Output devices: 0x80 (AUDIO_DEVICE_OUT_BLUETOOTH_A2DP)"
    i=0; while [ "$i" -lt "$3" ]; do fx "2$i"; i=$((i + 1)); done
  } > "$1"
}
mk "$T/ok" 1 1
mk "$T/moved" 0 2
mk "$T/shared" 2 0
mk "$T/plain" 0 1
printf 'state=on io=37 gain_mb=600\n' > "$T/ring_on"
printf 'state=off io=0 gain_mb=0\n' > "$T/ring_off"
printf 'state=music_on_primary io=37 gain_mb=300\n' > "$T/ring_mop"
. "$ROOT/runtime/asb_dsp_live.sh"
w() { ASB_DSP_RING_STATE="$T/$1" asb_dsp_live_where "$T/$2" bt; }
[ "$(ASB_DSP_RING_STATE="$T/ring_on" asb_dsp_live_ring_thread)" = AudioOut_25 ] || f "io 37 is not AudioOut_25"
[ "$(w ring_on ok)" = "where=on_music eff=AudioOut_9D eff_type=MIXER play=AudioOut_9D play_type=MIXER play_rate=96000 ring=ok ring_th=AudioOut_25" ] || f "ok: $(w ring_on ok)"
case "$(w ring_on moved)" in "where=on_music eff=AudioOut_9D "*" ring=moved ring_th=AudioOut_25") ;; *) f "moved: $(w ring_on moved)" ;; esac
case "$(w ring_on shared)" in "where=stranded eff=AudioOut_25 "*" ring=shared ring_th=AudioOut_25") ;; *) f "shared: $(w ring_on shared)" ;; esac
[ "$(w ring_off plain)" = "where=on_music eff=AudioOut_9D eff_type=MIXER play=AudioOut_9D play_type=MIXER play_rate=96000" ] || f "off changed the line: $(w ring_off plain)"
[ "$(w ring_mop plain)" = "$(w ring_off plain)" ] || f "music_on_primary changed the line: $(w ring_mop plain)"
[ "$(w ring_off ok)" = "where=stranded eff=AudioOut_25 eff_type=MIXER play=AudioOut_9D play_type=MIXER play_rate=96000" ] || f "without the option the first instance is the music's: $(w ring_off ok)"
[ "$(w ring_on missing_dump)" = "where=none ring=moved ring_th=AudioOut_25" ] || f "no dump: $(w ring_on missing_dump)"

# The follow look, with the framework stubbed (the dump switches once the attacher restarts).
run() { # $1 dump before the restart, $2 dump after
  S="$T/run_$1_$2"; mkdir -p "$S/bin" "$S/mod/runtime" "$S/dev"
  cp "$ROOT/runtime/asb_dsp_live.sh" "$ROOT/runtime/asb_dsp_follow.sh" "$S/mod/runtime/"
  echo "$1" > "$S/phase"
  printf '#!/bin/sh\ncat "%s/$(cat %s/phase)"\n' "$T" "$S" > "$S/bin/dumpsys"
  printf '#!/bin/sh\necho "$*" >> %s/pkill\n' "$S" > "$S/bin/pkill"
  printf '#!/bin/sh\nexec %s 0.2\n' "$(command -v sleep)" > "$S/bin/sleep"
  printf '#!/bin/sh\nexit 0\n' > "$S/bin/killall"
  printf '#!/bin/sh\necho bt\n' > "$S/bin/getprop"
  printf '#!/bin/sh\necho launched >> %s/launch\necho %s > %s/phase\n' "$S" "$2" "$S" > "$S/att"
  chmod +x "$S/bin/"* "$S/att"
  PATH="$S/bin:$PATH" MODDIR="$S/mod" ASB_DSP_FOLLOW_STATE="$S/dev/follow" ASB_DSP_ATTACH_BIN="$S/att" \
    ASB_DSP_RING_STATE="$T/ring_on" ASB_DSP_FOLLOW_LOG="$S/events" sh "$S/mod/runtime/asb_dsp_follow.sh" bt >/dev/null 2>&1
  wait
}
st() { sed -n "s/^$2=//p" "$T/run_$1/dev/follow" 2>/dev/null; }
run moved ok
[ -s "$T/run_moved_ok/launch" ] || f "moved: the attacher was not restarted"
[ "$(st moved_ok result)" = reattached_on_music_ring_ok ] || f "moved: result $(st moved_ok result)"
run shared moved
[ -s "$T/run_shared_moved/launch" ] || f "shared: the attacher was not restarted"
[ "$(st shared_moved result)" = reattached_on_music_ring_moved ] || f "shared: result $(st shared_moved result)"
run ok ok
[ -s "$T/run_ok_ok/launch" ] && f "ok: the attacher was restarted"
[ "$(st ok_ok result)" = ok ] || f "ok: result $(st ok_ok result)"

# Apply: off/3/6 -> 0/300/600 in every mode, junk -> 0.
mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/bin"
cp "$ROOT/runtime/asb_audio_apply.sh" "$ROOT/runtime/asb_dsp_thermal.sh" "$ROOT/runtime/asb_dsp_live.sh" "$T/mod/runtime/"
PROPS="$T/props"; export PROPS; true > "$PROPS"
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
grep -m1 "^$1=" "$PROPS" 2>/dev/null | cut -d= -f2-
X
cat > "$T/bin/resetprop" <<'X'
#!/bin/sh
[ "$1" = "-n" ] && shift
grep -v "^$1=" "$PROPS" > "$PROPS.t" 2>/dev/null || true
printf '%s=%s\n' "$1" "$2" >> "$PROPS.t"; mv "$PROPS.t" "$PROPS"
X
cp "$T/bin/resetprop" "$T/bin/setprop"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$ASB_TEST_PKILL"\n' > "$T/bin/pkill"
chmod 755 "$T/bin"/*
ASB_TEST_PKILL="$T/pkill"; export ASB_TEST_PKILL
for c in off:0 3:300 6:600 9:0 -6:0 x:0; do
  for mode in '' dsp boot mirror; do
    printf 'dsp_loudness=5\ndsp_ring=%s\n' "${c%%:*}" > "$T/mod/config/governor.conf"
    printf 'persist.asb.dsp.ring_gain_mb=450\n' > "$PROPS"; true > "$ASB_TEST_PKILL"
    MODDIR="$T/mod" ASB_DSP_ENABLE_FILE="$T/dsp_enable" PATH="$T/bin:$PATH" sh "$T/mod/runtime/asb_audio_apply.sh" $mode >/dev/null 2>&1
    grep -qx "persist.asb.dsp.ring_gain_mb=${c#*:}" "$PROPS" || f "dsp_ring=${c%%:*} mode '${mode:-default}': $(grep ring_gain "$PROPS")"
    grep -q -- '-USR1' "$ASB_TEST_PKILL" || f "dsp_ring=${c%%:*} mode '${mode:-default}': the attacher was not woken"
  done
done

# Registration.
grep -qx 'dsp_ring=off' "$ROOT/config/governor.conf" || f "governor.conf has no dsp_ring=off"
[ "$(grep -c 'dsp_headroom dsp_ring ' "$ROOT/common/install.sh")" = 2 ] || f "install.sh does not keep the user's dsp_ring in both key lists"
UI="$ROOT/webroot/index.html"
grep -q "{ key:'dsp_ring', type:'seg', def:'off', stock:'off', opts:\['off','3','6'\]" "$UI" || f "WebUI item"
grep -q "\['dsp_grp_route', 'Output', \['dsp_outputs', 'dsp_ring'\]\]" "$UI" || f "WebUI console group"
grep -q "dsp_ring:APPLY_LIVE" "$UI" || f "WebUI apply class"
for v in AUDIO_LIVE_KEYS AUDIO_DSP_KEYS; do grep -q "var $v = \[.*'dsp_ring'" "$UI" || f "$v"; done
grep -q "{ key:'dsp_ring', on:function" "$UI" || f "WebUI dependency on DSP Loudness"
for fl in "$ROOT"/webroot/i18n/*.json; do
  python3 -c 'import json,sys; c=json.load(open(sys.argv[1]))["cfg"]["dsp_ring"]; assert c["name"] and c["desc"]' "$fl" 2>/dev/null || f "i18n ${fl##*/}"
done
grep -q 'dsp_ring = ' "$ROOT/tools/asb_diag.sh" || f "asbdiag does not show the ring state"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || f "system/bin/asbdiag differs from tools/asb_diag.sh"
SRC="$ROOT/src/DSP_AIDL/asb_dsp_attach.cpp"
grep -q 'persist.asb.dsp.ring_gain_mb' "$SRC" || f "attacher does not read ring_gain_mb"
grep -q 'AUDIO_SESSION_OUTPUT_MIX, prim);' "$SRC" || f "attacher does not place the instance on the primary output"
grep -q 'getOutputForEffect(&d) == prim' "$SRC" || f "attacher does not refuse the music's own output"
grep -q 'if (gain > 600) gain = 600;' "$SRC" || f "attacher does not cap the gain at +6 dB"
[ "$fail" = 0 ] && echo "PASS dsp ring: the ringtone instance on the primary output is told apart from the music's (ok/moved/shared), a moved or doubled one is placed again by the follow look, off/3/6 publish 0/300/600 in every apply mode, and the option is registered everywhere (13 languages)"
exit "$fail"
)

_asb_tests() { declare -F | awk '$3 ~ /^t_/ { print substr($3, 3) }'; }
case "${1:-}" in
  --list) _asb_tests ;;
  --source) "_c_${2:?fixture name}" ;;
  *)
    _asb_failed=0
    for _asb_t in ${*:-$(_asb_tests)}; do
      "t_$_asb_t"
      [ $? -eq 0 ] || { printf 'FAILED: %s\n' "$_asb_t" >&2; _asb_failed=$((_asb_failed + 1)); }
    done
    [ "$_asb_failed" -eq 0 ]
    ;;
esac
