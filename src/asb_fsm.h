#pragma once

#include <time.h>
#include <string.h>
#include "asb_metrics.h"
#include "asb_config.h"
#include "asb_fsm_bounds.generated.h"  /* bounds from config/profile_bounds.conf */
/* For ASB_APP_GAMING, used by the gaming GPU gate below.
 *
 * The gate was written as a bare 4 with a comment explaining that the constant could not
 * be reached from here. It can: asb_smart_defs.h has an include guard and depends on
 * nothing but stdint.h, so there is no cycle to avoid. A literal that must be kept in step
 * with an enum in another file is the kind of thing that stays correct right up until
 * someone inserts a value above it. */
#include "asb_smart_defs.h"

extern asb_runtime_config_t g_asb_cfg;

typedef enum {
    ASB_STATE_DEEP_IDLE  = 0,
    ASB_STATE_LIGHT_IDLE = 1,
    ASB_STATE_MODERATE   = 2,
    ASB_STATE_HEAVY      = 3,
    ASB_STATE_SUSTAINED  = 4,
    ASB_STATE_GAMING     = 5,
    ASB_STATE_COUNT      = 6
} asb_state_t;

static const char *asb_state_names[] = {
    "DEEP_IDLE", "LIGHT_IDLE", "MODERATE", "HEAVY", "SUSTAINED", "GAMING"
};

typedef struct {
    int cpu_max[3];
    int cpu_min[3];
    int gpu_max_pct;
    int gpu_min_pct;
    int ravg_ticks;
    int idle_enough;
    int uclamp_top_max;
    int uclamp_bg_max;
} asb_profile_caps_t;

typedef struct {
    asb_profile_caps_t floor; 
    asb_profile_caps_t ceil;
} asb_profile_bounds_t;

/*
 * Was `const`: now a mutable copy initialised from the compile-time values below.
 * If the override file is absent, malformed, or the flag is off, these values stand unchanged
 * — i.e.
 */
static asb_profile_bounds_t g_profile_bounds[3] = {
    /*
     * ALL THREE profile bounds realigned with their .sh scripts.
     */

    /*
     * PROFILE_BATTERY: Caps tuned for Snapdragon 8 Elite Gen 5 (4.6GHz P-cluster, 1200MHz
     * GPU).
     */
    {
        .floor = {
            .cpu_max    = { ASB_BATTERY_FLOOR_CPU_MAX_LITTLE, ASB_BATTERY_FLOOR_CPU_MAX_BIG, 0 },
            .cpu_min    = { ASB_BATTERY_FLOOR_CPU_MIN_LITTLE, ASB_BATTERY_FLOOR_CPU_MIN_BIG, 0 },
            /*
             * GPU floor raised to 45%: SM8850 vendor PowerHAL clamps GPU max_pwrlevel to 17
             * (160 MHz) when it sees low FSM cpu_max + LIGHT_IDLE.
             * Raising GPU max floor to 45% (540 MHz target) breaks that heuristic and stops
             * stutter during shelf/menu scrolling.
             */
            .gpu_max_pct = ASB_BATTERY_FLOOR_GPU_MAX_PCT, .gpu_min_pct = ASB_BATTERY_FLOOR_GPU_MIN_PCT,
            .ravg_ticks = ASB_BATTERY_FLOOR_RAVG_TICKS, .idle_enough = ASB_BATTERY_FLOOR_IDLE_ENOUGH,
            .uclamp_top_max = ASB_BATTERY_FLOOR_UCLAMP_TOP, .uclamp_bg_max = ASB_BATTERY_FLOOR_UCLAMP_BG
        },
        .ceil = {
            .cpu_max    = { ASB_BATTERY_CEIL_CPU_MAX_LITTLE, ASB_BATTERY_CEIL_CPU_MAX_BIG, 0 },
            .cpu_min    = { ASB_BATTERY_CEIL_CPU_MIN_LITTLE, ASB_BATTERY_CEIL_CPU_MIN_BIG, 0 },
            .gpu_max_pct = ASB_BATTERY_CEIL_GPU_MAX_PCT, .gpu_min_pct = ASB_BATTERY_CEIL_GPU_MIN_PCT,
            .ravg_ticks = ASB_BATTERY_CEIL_RAVG_TICKS, .idle_enough = ASB_BATTERY_CEIL_IDLE_ENOUGH,
            .uclamp_top_max = ASB_BATTERY_CEIL_UCLAMP_TOP, .uclamp_bg_max = ASB_BATTERY_CEIL_UCLAMP_BG
        }
    },

    /* PROFILE_BALANCED */
    {
        .floor = {
            .cpu_max    = { ASB_BALANCED_FLOOR_CPU_MAX_LITTLE, ASB_BALANCED_FLOOR_CPU_MAX_BIG, 0 },
            .cpu_min    = { ASB_BALANCED_FLOOR_CPU_MIN_LITTLE, ASB_BALANCED_FLOOR_CPU_MIN_BIG, 0 },
            .gpu_max_pct = ASB_BALANCED_FLOOR_GPU_MAX_PCT, .gpu_min_pct = ASB_BALANCED_FLOOR_GPU_MIN_PCT,
            .ravg_ticks = ASB_BALANCED_FLOOR_RAVG_TICKS, .idle_enough = ASB_BALANCED_FLOOR_IDLE_ENOUGH,
            .uclamp_top_max = ASB_BALANCED_FLOOR_UCLAMP_TOP, .uclamp_bg_max = ASB_BALANCED_FLOOR_UCLAMP_BG
        },
        .ceil = {
            .cpu_max    = { ASB_BALANCED_CEIL_CPU_MAX_LITTLE, ASB_BALANCED_CEIL_CPU_MAX_BIG, 0 },
            .cpu_min    = { ASB_BALANCED_CEIL_CPU_MIN_LITTLE, ASB_BALANCED_CEIL_CPU_MIN_BIG, 0 },
            .gpu_max_pct = ASB_BALANCED_CEIL_GPU_MAX_PCT, .gpu_min_pct = ASB_BALANCED_CEIL_GPU_MIN_PCT,
            .ravg_ticks = ASB_BALANCED_CEIL_RAVG_TICKS, .idle_enough = ASB_BALANCED_CEIL_IDLE_ENOUGH,
            .uclamp_top_max = ASB_BALANCED_CEIL_UCLAMP_TOP, .uclamp_bg_max = ASB_BALANCED_CEIL_UCLAMP_BG
        }
    },

    /*
     * PROFILE_PERFORMANCE — sustained-optimized for COD Mobile and similar.
     */
    {
        .floor = {
            .cpu_max    = { ASB_PERFORMANCE_FLOOR_CPU_MAX_LITTLE, ASB_PERFORMANCE_FLOOR_CPU_MAX_BIG, 0 },
            .cpu_min    = { ASB_PERFORMANCE_FLOOR_CPU_MIN_LITTLE, ASB_PERFORMANCE_FLOOR_CPU_MIN_BIG, 0 },
            .gpu_max_pct = ASB_PERFORMANCE_FLOOR_GPU_MAX_PCT, .gpu_min_pct = ASB_PERFORMANCE_FLOOR_GPU_MIN_PCT,
            .ravg_ticks = ASB_PERFORMANCE_FLOOR_RAVG_TICKS, .idle_enough = ASB_PERFORMANCE_FLOOR_IDLE_ENOUGH,
            .uclamp_top_max = ASB_PERFORMANCE_FLOOR_UCLAMP_TOP, .uclamp_bg_max = ASB_PERFORMANCE_FLOOR_UCLAMP_BG
        },
        .ceil = {
            .cpu_max    = { ASB_PERFORMANCE_CEIL_CPU_MAX_LITTLE, ASB_PERFORMANCE_CEIL_CPU_MAX_BIG, 0 },
            .cpu_min    = { ASB_PERFORMANCE_CEIL_CPU_MIN_LITTLE, ASB_PERFORMANCE_CEIL_CPU_MIN_BIG, 0 },
            .gpu_max_pct = ASB_PERFORMANCE_CEIL_GPU_MAX_PCT, .gpu_min_pct = ASB_PERFORMANCE_CEIL_GPU_MIN_PCT,
            .ravg_ticks = ASB_PERFORMANCE_CEIL_RAVG_TICKS, .idle_enough = ASB_PERFORMANCE_CEIL_IDLE_ENOUGH,
            .uclamp_top_max = ASB_PERFORMANCE_CEIL_UCLAMP_TOP, .uclamp_bg_max = ASB_PERFORMANCE_CEIL_UCLAMP_BG
        }
    }
};

#define PROFILE_BATTERY     0
static int fsm_profile_is_battery = 0;
/*
 * V50: smart profile spends most of a night exactly like battery, but the idle telemetry below
 * only accumulated under PROFILE_BATTERY.
 * With all counters stuck at zero, idle_quality read 0, classify_environment() reported
 * hostile for flawless nights, clean-night reward was unreachable and the next session was
 * primed IDLE_NOISY.
 */
static int fsm_profile_is_smart = 0;
/* Screen state, for the writer.
 *
 * The writer clamps cgroups and has never known whether anyone is looking at the phone -
 * which is the difference between "background work" and "the work the user is waiting
 * on". Set from the same place the profile flags are set. */
static int fsm_screen_is_on = 0;
static int fsm_profile_is_performance = 0;
#define fsm_profile_tracks_idle (fsm_profile_is_battery || fsm_profile_is_smart)
static int fsm_profile_is_balanced = 0;
/* fix183: the screen-off cooldown clamp is holding (fsm->thermal_cooldown, mirrored for the
 * writer, which has no fsm). In battery/balanced it is one of the two cases where the
 * governor writes the CPU ceilings itself - the other is a thermal cap. */
static int g_fsm_cooldown_active = 0;
#define PROFILE_BALANCED    1
#define PROFILE_PERFORMANCE 2
#define PROFILE_SMART       3
#define ASB_PROFILE_COUNT   4

/*
 * --------------------------------------------------------------------------- Per-device
 * bounds override (Phase 2 of device-adaptive tuning).
 */
#define ASB_DEVICE_BOUNDS_FILE "/data/adb/asb/device_bounds.env"

/* Apply one KEY=val pair to g_profile_bounds if KEY is in the allow-list and
 * val passes range validation. Returns 1 if applied, 0 otherwise. */
static int asb_device_bounds_apply_kv(const char *key, long val) {
    /*
     * Range guard: CPU freqs are in kHz.
     */
    if (val <= 0 || val > 6000000) return 0;

    struct { const char *name; int prof; int is_ceil; int field; int slot; } map[] = {
        /*
         * field: 0=cpu_max, 1=cpu_min ; slot: 0=little, 1=big/mid, 2=prime.
         * On a 3/4-cluster SoC (OP12) it emits *_MID -> slot 1 (the strongest middle, which
         * the writer also mirrors onto the other middles) and *_PRIME -> slot 2 (the
         * last/prime cluster, which is otherwise left at the compiled 0 = unmanaged).
         */
        { "BATTERY_CPU_MAX_LITTLE",     PROFILE_BATTERY,     1, 0, 0 },
        { "BATTERY_CPU_MAX_BIG",        PROFILE_BATTERY,     1, 0, 1 },
        { "BATTERY_CPU_MAX_MID",        PROFILE_BATTERY,     1, 0, 1 },
        { "BATTERY_CPU_MAX_PRIME",      PROFILE_BATTERY,     1, 0, 2 },
        { "BATTERY_CPU_CAP_LITTLE",     PROFILE_BATTERY,     0, 0, 0 },
        { "BATTERY_CPU_CAP_BIG",        PROFILE_BATTERY,     0, 0, 1 },
        { "BATTERY_CPU_CAP_MID",        PROFILE_BATTERY,     0, 0, 1 },
        { "BATTERY_CPU_MIN_LITTLE",     PROFILE_BATTERY,     0, 1, 0 },
        { "BATTERY_CPU_MIN_BIG",        PROFILE_BATTERY,     0, 1, 1 },
        { "BATTERY_CPU_MIN_MID",        PROFILE_BATTERY,     0, 1, 1 },
        { "BALANCED_CPU_MAX_LITTLE",    PROFILE_BALANCED,    1, 0, 0 },
        { "BALANCED_CPU_MAX_BIG",       PROFILE_BALANCED,    1, 0, 1 },
        { "BALANCED_CPU_MAX_MID",       PROFILE_BALANCED,    1, 0, 1 },
        /*
         * BALANCED_CPU_MAX_PRIME and PERFORMANCE_CPU_MAX_PRIME are deliberately absent.
         * Filtering here rather than only in the synthesiser matters: device_bounds.env lives
         * in /data/adb/asb and outlives module updates, and the synthesiser itself is not
         * shipped in release builds - so a file written once by a debug build would otherwise
         * keep capping the prime forever, with nothing able to rewrite it.
         */
        { "BALANCED_CPU_CAP_LITTLE",    PROFILE_BALANCED,    0, 0, 0 },
        { "BALANCED_CPU_CAP_BIG",       PROFILE_BALANCED,    0, 0, 1 },
        { "BALANCED_CPU_CAP_MID",       PROFILE_BALANCED,    0, 0, 1 },
        { "BALANCED_CPU_MIN_LITTLE",    PROFILE_BALANCED,    0, 1, 0 },
        { "BALANCED_CPU_MIN_BIG",       PROFILE_BALANCED,    0, 1, 1 },
        { "BALANCED_CPU_MIN_MID",       PROFILE_BALANCED,    0, 1, 1 },
        { "PERFORMANCE_CPU_MAX_LITTLE", PROFILE_PERFORMANCE, 1, 0, 0 },
        { "PERFORMANCE_CPU_MAX_BIG",    PROFILE_PERFORMANCE, 1, 0, 1 },
        { "PERFORMANCE_CPU_MAX_MID",    PROFILE_PERFORMANCE, 1, 0, 1 },
        { "PERFORMANCE_CPU_CAP_LITTLE", PROFILE_PERFORMANCE, 0, 0, 0 },
        { "PERFORMANCE_CPU_CAP_BIG",    PROFILE_PERFORMANCE, 0, 0, 1 },
        { "PERFORMANCE_CPU_CAP_MID",    PROFILE_PERFORMANCE, 0, 0, 1 },
        { "PERFORMANCE_CPU_MIN_LITTLE", PROFILE_PERFORMANCE, 0, 1, 0 },
        { "PERFORMANCE_CPU_MIN_BIG",    PROFILE_PERFORMANCE, 0, 1, 1 },
        { "PERFORMANCE_CPU_MIN_MID",    PROFILE_PERFORMANCE, 0, 1, 1 },
    };
    for (unsigned i = 0; i < sizeof(map)/sizeof(map[0]); i++) {
        if (strcmp(key, map[i].name) != 0) continue;
        asb_profile_bounds_t *b = &g_profile_bounds[map[i].prof];
        asb_profile_caps_t *cs = map[i].is_ceil ? &b->ceil : &b->floor;
        if (map[i].field == 0) {
            cs->cpu_max[map[i].slot] = (int)val;
            /* Shipped CAP and the peak-state minimum are the same rail. Keep that
             * invariant when CAP is synthesized; otherwise the native governor would
             * retain a literal reference-device peak minimum on new hardware. */
            if (!map[i].is_ceil) b->ceil.cpu_min[map[i].slot] = (int)val;
        } else cs->cpu_min[map[i].slot] = (int)val;
        return 1;
    }
    return 0;
}

static char g_device_bounds_status[16] = "disabled";
static char g_device_bounds_reason[32] = "off";

static void asb_device_bounds_set_result(const char *status, const char *reason) {
    snprintf(g_device_bounds_status, sizeof(g_device_bounds_status), "%s", status);
    snprintf(g_device_bounds_reason, sizeof(g_device_bounds_reason), "%s", reason);
}

/* ro.build.fingerprint is a LONG property on current OnePlus builds (fix240).
 *
 * __system_property_get() returns at most PROP_VALUE_MAX - 1 = 91 characters, and for a
 * read-only property longer than that bionic does not truncate: it hands back the fixed text
 * "Must use __system_property_read_callback() to read". The OP15 fingerprint is 92
 * characters (OnePlus/CPH2745IN/OP611FL1:16/BP2A.250605.015/B.R4T3.1abf132_aeee51_aea830:
 * user/release-keys), so the governor compared that text with the file and logged
 * "device_bounds: stale/fingerprint" on every start, while the shell, reading the same
 * property through getprop, accepted the file - the shell rails and the governor's rails
 * came from two different tables on every device the bounds exist for. The callback reader
 * returns the whole value; it is looked up at run time because the build targets API 24 and
 * the call arrived in API 26. Without it the short reader is used, as before. */
#if !defined(ASB_DEVICE_BOUNDS_PROPERTY_GET) && defined(__ANDROID__)
#include <dlfcn.h>
#include <stdint.h>
typedef void (*asb_prop_value_cb_t)(void *cookie, const char *name, const char *value, uint32_t serial);
typedef void (*asb_prop_read_cb_fn_t)(const prop_info *pi, asb_prop_value_cb_t cb, void *cookie);
struct asb_prop_sink { char *out; size_t size; };
static void asb_prop_sink_copy(void *cookie, const char *name, const char *value, uint32_t serial) {
    struct asb_prop_sink *s = (struct asb_prop_sink *)cookie;
    (void)name; (void)serial;
    if (s && s->out && s->size) snprintf(s->out, s->size, "%s", value ? value : "");
}
static int asb_device_bounds_property_read(const char *key, char *out, size_t out_size) {
    if (!out || out_size < 2) return 0;
    out[0] = '\0';
    const prop_info *pi = __system_property_find(key);
    if (!pi) return 0;
    asb_prop_read_cb_fn_t fn = (asb_prop_read_cb_fn_t)dlsym(RTLD_DEFAULT, "__system_property_read_callback");
    if (fn) {
        struct asb_prop_sink sink = { out, out_size };
        fn(pi, asb_prop_sink_copy, &sink);
        return (int)strlen(out);
    }
    char v[PROP_VALUE_MAX];
    v[0] = '\0';
    int n = __system_property_get(key, v);
    if (n > 0) snprintf(out, out_size, "%s", v);
    return n > 0 ? (int)strlen(out) : 0;
}
#endif

static int asb_device_bounds_current_fingerprint(char *out, size_t out_size) {
    if (!out || out_size < 2) return 0;
    out[0] = '\0';
#if defined(ASB_DEVICE_BOUNDS_PROPERTY_GET)
    int n = ASB_DEVICE_BOUNDS_PROPERTY_GET("ro.build.fingerprint", out);
#elif defined(__ANDROID__)
    int n = asb_device_bounds_property_read("ro.build.fingerprint", out, out_size);
#else
    int n = 0;
#endif
    out[out_size - 1] = '\0';
    return n > 0 && out[0] != '\0';
}

/* Complete physical topology shared with the shell validator and bounds synthesis.
 * cluster_signature is retained for diagnostics; policy_map is the provenance contract.
 * It covers every policy the writer can touch, its logical slot and its exposed OPP shape. */
typedef struct {
    int count;
    char signature[96];
    char full_signature[256];
    char logical_roles[128];
    char policy_map[512];
} asb_device_topology_t;

static int asb_device_bounds_append(char *out, size_t out_size, const char *piece) {
    size_t have = strlen(out), add = strlen(piece);
    if (have >= out_size || add >= out_size - have) return 0;
    memcpy(out + have, piece, add + 1);
    return 1;
}

#ifndef ASB_DEVICE_BOUNDS_CPUFREQ_ROOT
#define ASB_DEVICE_BOUNDS_CPUFREQ_ROOT "/sys/devices/system/cpu/cpufreq"
#endif

static void asb_device_bounds_read_opp(int policy_id, int *count, long *min, long *max) {
    char path[192];
    *count = 0; *min = 0; *max = 0;
    snprintf(path, sizeof(path),
             "%s/policy%d/scaling_available_frequencies", ASB_DEVICE_BOUNDS_CPUFREQ_ROOT, policy_id);
    FILE *f = fopen(path, "r");
    if (!f) return;
    long fr = 0;
    while (fscanf(f, "%ld", &fr) == 1) {
        if (fr <= 0) continue;
        (*count)++;
        if (*min == 0 || fr < *min) *min = fr;
        if (fr > *max) *max = fr;
    }
    fclose(f);
}

static int asb_device_bounds_current_topology(asb_device_topology_t *topo) {
    if (!topo) return 0;
    memset(topo, 0, sizeof(*topo));
    cpu_topology_discover();
    int physical = g_cpu_all_count;
    if (physical < 2 || physical > 4) return 0;
    int big_slot = physical > 2 ? 2 : 1;
    int little_id = g_cpu_policy_ids[0];
    int big_id = g_cpu_policy_ids[big_slot];
    int mid_id = physical > 2 ? g_cpu_policy_ids[1] : -1;
    if (little_id < 0 || big_id < 0 || g_cpu_slot_hwmax[0] <= 0 ||
        g_cpu_slot_hwmax[big_slot] <= 0) return 0;
    if (physical > 2 && (mid_id < 0 || g_cpu_slot_hwmax[1] <= 0)) return 0;
    char mid_label[16], extra[48] = {0}, entry[192];
    if (physical > 2) snprintf(mid_label, sizeof(mid_label), "%d", mid_id);
    else snprintf(mid_label, sizeof(mid_label), "none");
    int n = snprintf(topo->signature, sizeof(topo->signature), "%d:%d>%s:%d>%d:%d",
                     little_id, g_cpu_slot_hwmax[0], mid_label,
                     physical > 2 ? g_cpu_slot_hwmax[1] : 0, big_id, g_cpu_slot_hwmax[big_slot]);
    if (n <= 0 || (size_t)n >= sizeof(topo->signature)) return 0;

    /* Directory order is hardware-ceiling order after discovery. Canonical provenance is
     * instead sorted by numeric policy id, exactly as in the two shell implementations. */
    for (int id = 0; id < 16; id++) {
        int found = -1;
        for (int i = 0; i < physical; i++) if (g_cpu_all_ids[i] == id) { found = i; break; }
        if (found < 0) continue;
        long hw = g_cpu_all_hwmax[found];
        if (hw <= 0) return 0;
        int slot = g_cpu_all_slot[found];
        if (slot < 0 || slot > 2) return 0;
        if (physical > 2 && slot == 1 && id != mid_id) {
            snprintf(entry, sizeof(entry), "%s%d", extra[0] ? "," : "", id);
            if (!asb_device_bounds_append(extra, sizeof(extra), entry)) return 0;
        }
        int opp_count = 0; long opp_min = 0, opp_max = 0;
        asb_device_bounds_read_opp(id, &opp_count, &opp_min, &opp_max);
        snprintf(entry, sizeof(entry), "%s%d:%ld", topo->full_signature[0] ? "," : "", id, hw);
        if (!asb_device_bounds_append(topo->full_signature, sizeof(topo->full_signature), entry)) return 0;
        snprintf(entry, sizeof(entry), "%s%d:%d:%ld:%d:%ld:%ld",
                 topo->policy_map[0] ? "," : "", id, slot, hw, opp_count, opp_min, opp_max);
        if (!asb_device_bounds_append(topo->policy_map, sizeof(topo->policy_map), entry)) return 0;
    }
    snprintf(topo->logical_roles, sizeof(topo->logical_roles),
             "little:%d,mid:%s,big:%d,extra:%s", little_id, mid_label, big_id,
             extra[0] ? extra : "none");
    topo->count = physical;
    return 1;
}

static void asb_device_bounds_trim(char *s) {
    size_t n = strlen(s);
    while (n > 0 && (s[n - 1] == '\n' || s[n - 1] == '\r' ||
                     s[n - 1] == ' ' || s[n - 1] == '\t')) s[--n] = '\0';
}

/*
 * Validate the complete provenance first, then apply values in a second pass. A stale OTA
 * file must not leave a partially modified g_profile_bounds behind.
 */
static int asb_load_device_bounds_override(int enabled,
                                           const asb_profile_bounds_t *defaults) {
    if (!enabled) {
        asb_device_bounds_set_result("disabled", "off");
        return 0;
    }
    FILE *f = fopen(ASB_DEVICE_BOUNDS_FILE, "r");
    if (!f) {
        asb_device_bounds_set_result("skipped", "missing");
        return 0;
    }
    int schema = 0;
    int confidence_high = 0;
    int source_measured = 0;
    long file_policy_count = 0;
    char file_fingerprint[256] = {0};
    char file_signature[96] = {0};
    char file_full_signature[256] = {0};
    char file_logical_roles[128] = {0};
    char file_policy_map[512] = {0};
    char line[1024];
    while (fgets(line, sizeof(line), f)) {
        if (line[0] == '#' || line[0] == '\n') continue;
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = '\0';
        char *key = line;
        char *valstr = eq + 1;
        asb_device_bounds_trim(key);
        asb_device_bounds_trim(valstr);
        if (!strcmp(key, "schema")) schema = atoi(valstr);
        else if (!strcmp(key, "confidence")) confidence_high = !strcmp(valstr, "high");
        else if (!strcmp(key, "source")) source_measured = !strcmp(valstr, "measured");
        else if (!strcmp(key, "policy_count")) file_policy_count = atol(valstr);
        else if (!strcmp(key, "fingerprint"))
            snprintf(file_fingerprint, sizeof(file_fingerprint), "%s", valstr);
        else if (!strcmp(key, "cluster_signature"))
            snprintf(file_signature, sizeof(file_signature), "%s", valstr);
        else if (!strcmp(key, "cluster_signature_full"))
            snprintf(file_full_signature, sizeof(file_full_signature), "%s", valstr);
        else if (!strcmp(key, "logical_roles"))
            snprintf(file_logical_roles, sizeof(file_logical_roles), "%s", valstr);
        else if (!strcmp(key, "policy_map"))
            snprintf(file_policy_map, sizeof(file_policy_map), "%s", valstr);
    }
    fclose(f);

    if (schema != 3) {
        asb_device_bounds_set_result("skipped", "schema");
        return 0;
    }
    if (!confidence_high) {
        asb_device_bounds_set_result("skipped", "confidence");
        return 0;
    }
    if (!source_measured) {
        asb_device_bounds_set_result("skipped", "source");
        return 0;
    }
    char current_fingerprint[256];
    if (!file_fingerprint[0] ||
        !asb_device_bounds_current_fingerprint(current_fingerprint, sizeof(current_fingerprint)) ||
        strcmp(file_fingerprint, current_fingerprint) != 0) {
        asb_device_bounds_set_result("stale", "fingerprint");
        return 0;
    }
    if (file_policy_count < 2 || file_policy_count > 4) {
        asb_device_bounds_set_result("skipped", "policy_count");
        return 0;
    }
    asb_device_topology_t current;
    if (!asb_device_bounds_current_topology(&current)) {
        asb_device_bounds_set_result("skipped", "topology");
        return 0;
    }
    if (file_policy_count != (long)current.count) {
        asb_device_bounds_set_result("stale", "policy_count");
        return 0;
    }
    if (!file_signature[0] || strcmp(file_signature, current.signature) != 0) {
        asb_device_bounds_set_result("stale", "cluster_signature");
        return 0;
    }
    if (!file_full_signature[0] || strcmp(file_full_signature, current.full_signature) != 0) {
        asb_device_bounds_set_result("stale", "cluster_signature_full");
        return 0;
    }
    if (!file_logical_roles[0] || strcmp(file_logical_roles, current.logical_roles) != 0) {
        asb_device_bounds_set_result("stale", "logical_roles");
        return 0;
    }
    if (!file_policy_map[0] || strcmp(file_policy_map, current.policy_map) != 0) {
        asb_device_bounds_set_result("stale", "policy_map");
        return 0;
    }

    int applied = 0;
    f = fopen(ASB_DEVICE_BOUNDS_FILE, "r");
    if (!f) {
        asb_device_bounds_set_result("skipped", "missing");
        return 0;
    }
    while (fgets(line, sizeof(line), f)) {
        if (line[0] == '#' || line[0] == '\n') continue;
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = '\0';
        char *key = line;
        char *valstr = eq + 1;
        asb_device_bounds_trim(key);
        long val = atol(valstr);
        applied += asb_device_bounds_apply_kv(key, val);
    }
    fclose(f);
    /* Post-validate the complete range on every slot. Old schema-2 files contained
     * only MAX; new files also carry MIN/CAP. Clamp a stale absolute reference floor
     * DOWN instead of letting it exceed a smaller device's synthesized ceiling. Zero
     * retains its established "unmanaged slot" meaning; negative values invalidate
     * the whole profile as before. */
    for (int p = 0; p < 3; p++) {
        int corrupt = 0;
        for (int s = 0; s < 3; s++) {
            asb_profile_caps_t *fl = &g_profile_bounds[p].floor;
            asb_profile_caps_t *ce = &g_profile_bounds[p].ceil;
            if (fl->cpu_min[s] < 0 || fl->cpu_max[s] < 0 ||
                ce->cpu_min[s] < 0 || ce->cpu_max[s] < 0) { corrupt = 1; break; }
            if (ce->cpu_max[s] > 0 && fl->cpu_max[s] > ce->cpu_max[s])
                fl->cpu_max[s] = ce->cpu_max[s];
            if (ce->cpu_max[s] > 0 && ce->cpu_min[s] > ce->cpu_max[s])
                ce->cpu_min[s] = ce->cpu_max[s];
            if (fl->cpu_max[s] > 0 && fl->cpu_min[s] > fl->cpu_max[s])
                fl->cpu_min[s] = fl->cpu_max[s];
        }
        if (corrupt) g_profile_bounds[p] = defaults[p];
    }
    if (applied > 0) asb_device_bounds_set_result("applied", "ok");
    else asb_device_bounds_set_result("skipped", "no_values");
    return applied;
}


/*
 * Smart Mode runtime bounds (mutable, written by smart blend math).
 */
static asb_profile_bounds_t g_smart_bounds;
static int g_smart_bounds_initialized = 0;

/*
 * Dispatch profile_idx to its bounds source.
 */
static inline const asb_profile_bounds_t *asb_profile_bounds_for(int profile_idx) {
    if (profile_idx == PROFILE_SMART) {
        if (g_smart_bounds_initialized) return &g_smart_bounds;
        return &g_profile_bounds[PROFILE_BALANCED];
    }
    if (profile_idx < 0 || profile_idx >= 3) return &g_profile_bounds[PROFILE_BALANCED];
    return &g_profile_bounds[profile_idx];
}

/* Single source of truth: profile_idx → human-readable name string.
 * Used by logging, JSON output, and profile-name display sites. */
static inline const char *asb_profile_name(int profile_idx) {
    switch (profile_idx) {
        case PROFILE_BATTERY:     return "battery";
        case PROFILE_BALANCED:    return "balanced";
        case PROFILE_PERFORMANCE: return "performance";
        case PROFILE_SMART:       return "smart";
        default:                  return "balanced";
    }
}

/* Minimum 1-minute load average before high GPU counts as gaming.
 *
 * 2.0 on an 8-core phone is roughly a quarter of the cores busy - well below what any
 * real game produces, and well above a feed scrolling with hardware-decoded video, which
 * typically sits under 1.0 because the decode never touches the CPU.
 *
 * Chosen to reject the reported false positive with room to spare rather than to sit
 * tightly between the two: a game misclassified as HEAVY loses a little headroom, while a
 * feed misclassified as GAMING runs the phone flat out for as long as the user scrolls.
 * The costs are not symmetric, so the threshold does not sit in the middle.
 */
/* Load thresholds are per-core, not absolute.
 *
 * These were written as raw load1 figures - 2.0 for gaming, 1.2 for a GPU-led escalation -
 * which quietly assumes a small machine. On an eight-core phone load1 is eight when every
 * core is busy, and field traces from an OnePlus 15 show a median of 6.8 while the screen
 * is OFF and 9.4 while scrolling a feed. Against those numbers a threshold of 2.0 is not a
 * gate at all: it is true essentially always, so every GPU flicker could promote the phone
 * to GAMING or HEAVY and hold the higher rails there.
 *
 * Expressed per core the same constants mean what they were meant to mean: 0.25 is a
 * quarter of the machine busy, 0.15 is a GPU-led hint with some CPU behind it. The numbers
 * below reproduce the original intent on a 8-core device, so nothing changes there, while
 * a 4-core or 12-core chip finally gets a gate scaled to itself.
 */
#define ASB_GAMING_MIN_LOAD1_PER_CORE 0.25f
#define ASB_HEAVY_GPU_MIN_LOAD1_PER_CORE 0.15f
/* fix214: both constants are FALLBACKS now, used only until the device has learned its
 * screen-on quiet floor - see asb_cpu_participates(). On an OP15-class phone whose run
 * queue rests at 6-9, the per-core figures are true essentially always, so the learned
 * floor with the burst margin is the gate that actually decides. */
static float asb_load_per_core(const asb_metrics_t *m) {
    /* Core count read once. asb_metrics_t does not carry it and adding a field would touch
     * every producer of the struct for a number that cannot change while the process runs.
     * Falls back to 8 - the count on every device this module currently targets - so a
     * failed read behaves exactly as the old absolute thresholds did rather than producing
     * a wild ratio. */
    static int _n = 0;
    if (_n == 0) {
        long c = sysconf(_SC_NPROCESSORS_CONF);
        _n = (c > 0 && c <= 64) ? (int)c : 8;
    }
    return m->cpu.load1 / (float)_n;
}
#define ASB_GAMING_MIN_LOAD1 2.0f

/* Minimum load1 before a busy GPU alone may escalate to HEAVY.
 *
 * Lower than the gaming gate because HEAVY is a much smaller commitment than GAMING - it
 * is the difference between "give this some headroom" and "hold nothing back". 1.2 on an
 * eight-core phone is roughly one core saturated: enough to say the CPU is participating,
 * low enough that anything genuinely interactive passes.
 */
#define ASB_HEAVY_GPU_MIN_LOAD1 1.2f

/* Minimum load1 before battery current may corroborate an escalation.
 *
 * Low on purpose - 0.5 is a fraction of one core. This is not asking the CPU to be busy,
 * only to be doing something, so that "current is high because the screen is on" no longer
 * counts as a reason to raise clocks. Anything a person is actively interacting with
 * clears it easily; a paused screen showing static content does not.
 */
#define ASB_CURRENT_MIN_LOAD1 0.5f

/* How long after the screen lights up the battery profile skips LIGHT_IDLE.
 * Covers the vendor GPU clamp that makes the first scroll stutter, without keeping the
 * phone out of idle for the whole time the screen is on. */
#define ASB_BAT_SCREENON_GRACE_S 4

/* When the screen last came on. File-scope like g_gaming_confirm_streak, because the
 * state classifier is a pure function of the metrics and does not receive the fsm. */
static time_t g_screen_on_since = 0;

/* GPU-bound rendering without the package table (V66 dev13, see fsm_desired_base). */
#define ASB_GPU_BOUND_PCT   90
#define ASB_GPU_BOUND_TICKS 3
static int           g_gpu_bound_streak = 0;
static unsigned long g_gpu_bound_entries = 0;
/* V66 dev15: ticks the latch needs now (3, doubled up to 24 after latches that fell apart at
 * once), ticks the current latch has held, and when the last one cleared. */
#define ASB_GPU_BOUND_NEED_MAX 24
#define ASB_GPU_BOUND_DECAY_S  600
static int           g_gpu_bound_need = ASB_GPU_BOUND_TICKS;
static int           g_gpu_bound_held = 0;
static time_t        g_gpu_bound_cleared = 0;
static unsigned long g_gpu_bound_backoffs = 0;

static const float g_state_level[ASB_STATE_COUNT] = {
    [ASB_STATE_DEEP_IDLE]  = 0.0f,
    [ASB_STATE_LIGHT_IDLE] = 0.15f,
    [ASB_STATE_MODERATE]   = 0.45f,
    [ASB_STATE_HEAVY]      = 0.72f,
    [ASB_STATE_SUSTAINED]  = 0.84f,
    [ASB_STATE_GAMING]     = 1.0f
};

#define ASB_SMART_SCREEN_IDLE_ENOUGH 30

static inline int lerp_int(int a, int b, float t) {
    return (int)(a + (b - a) * t + 0.5f);
}

/* GPU ceiling with the screen off, as a percentage of hardware maximum.
 *
 * 15% leaves room for AOD composition and the wake path while removing the headroom the
 * profile envelope grants for a screen that is on. Chosen above the hardware floor on
 * purpose: the first frame after unlock is drawn from this state, and starving it trades
 * a little heat for a visible stutter every single unlock. */
#define ASB_DEEP_IDLE_GPU_MAX_PCT 15

/* Smart proactive thermal ceiling for canoe/SM8850.  The fresh capture repeatedly showed
 * vendor caps around p0=1.99-2.23GHz and p6=1.50-1.63GHz while Smart still requested higher
 * sustained envelopes.  These are real OPPs from the discovered table, one step below the
 * common vendor thermal ceiling.  They apply only from MODERATE through SUSTAINED: Gaming is
 * intentionally left to its own QoS/thermal path, and manual profiles remain untouched. */
/* Load that counts as a game genuinely working, for the proactive-guard stand-down.
 * 2.0 is roughly two busy cores - a loading screen sits well above it, a game idling on
 * a menu well below. */
#define ASB_PROACTIVE_CPU_BUSY 2.0f

/* Degrees under the SUSTAINED entry point a busy known game must reach before it may go
 * back to GAMING (see the exit path in fsm_update). */
#define ASB_GAME_SUS_HYST_C 3

#define ASB_SMART_PROACTIVE_P0_MODERATE_MAX 1996800
#define ASB_SMART_PROACTIVE_P6_MODERATE_MAX 1632000
#define ASB_SMART_PROACTIVE_P0_SUSTAINED_MAX 1785600
#define ASB_SMART_PROACTIVE_P6_SUSTAINED_MAX 1382400

/* Smart's ceiling for the PRIME core of a 3/4-cluster phone (OP12 / Ace 5 class:
 * every part whose prime sits in its own slot 2).
 *
 * The proactive guard below holds slot 0 and slot 1 during ordinary work. On a 6+2 part
 * slot 1 is the whole big side, so that is the prime. On a 1+3+2+1 part slot 2 is a single
 * prime core with nothing holding it: no compiled rail (Balanced and Performance leave it
 * unmanaged on purpose), so the Smart blend yields 0 = "run to the vendor limit". A field
 * OP12 diag in Smart: "prime ceiling: none from ASB", policy7 at 2496000 of 3302400 while
 * little and middle sat at 40-57%. The prime is the least efficient core on the die; a
 * scheduler that wakes it for a burst runs it at the top of its curve.
 *
 * So Smart gives it the same kind of restraint the 2-cluster parts already have - as a
 * share of its own maximum, kept above the middle cores' MODERATE share (58%) so it is
 * still the fastest core in the phone:
 *   LIGHT_IDLE (screen on)   55%
 *   MODERATE / HEAVY         62%   (HEAVY prime escape still lifts it when pinned)
 *   SUSTAINED                50%   (the cooling state)
 * Nothing on a 2-cluster part (returns 0).
 *
 * "Nothing" may never be 0 here (fix181). 0 is "unmanaged" and the writer skips an unmanaged
 * slot - it does not give it back - so whatever was written last stayed. CPH2691 capture 8952:
 * in 106 of 126 screen-off DEEP_IDLE samples the prime ceiling was the 2035200 that MODERATE
 * had written (62%), with desired_cpu_max_prime=0; the screen-off prime cap and the screen-off
 * cooldown both only ever LOWER a non-zero cap, so neither touched it. GAMING and a busy game
 * had the same fault the other way: meant to run free, they kept the last MODERATE ceiling.
 *   DEEP_IDLE / LIGHT_IDLE   55%   (screen off, the screen-off prime cap and the cooldown
 *                                   lower it further from here)
 *   GAMING, a busy game      100%  (the cap ASB wrote before is lifted, not kept) */
static int asb_smart_prime_slot_cap_khz(int state, int hw_prime_khz, int policy_count,
                                        int game_busy, int screen_on) {
    (void)screen_on;
    if (policy_count < 3 || hw_prime_khz <= 0) return 0;
    if (game_busy) return hw_prime_khz;
    int pct = 0;
    switch (state) {
        case ASB_STATE_DEEP_IDLE:
        case ASB_STATE_LIGHT_IDLE: pct = 55; break;
        case ASB_STATE_MODERATE:
        case ASB_STATE_HEAVY:      pct = 62; break;
        case ASB_STATE_SUSTAINED:  pct = 50; break;
        case ASB_STATE_GAMING:     pct = 100; break;
        default:                   pct = 0;  break;
    }
    if (pct <= 0) return 0;
    return (int)((long)hw_prime_khz * pct / 100);
}

static void fsm_interpolate_caps(
    const asb_profile_bounds_t *bounds, int profile_idx, asb_state_t state,
    /* App class and CPU load, so the proactive guard can stand down while a known game
     * is loading - see the guard below. Pass 0 for both where they are unknown; that
     * reproduces the previous behaviour exactly. */
    int m_app_hint, float cpu_load1,
    asb_profile_caps_t *out)
{
    float t = (state == ASB_STATE_SUSTAINED)
              ? asb_config_profile_sustained_level(&g_asb_cfg, profile_idx)
              : g_state_level[state];
    const asb_profile_caps_t *f = &bounds->floor;
    const asb_profile_caps_t *c = &bounds->ceil;

    for (int i = 0; i < 3; i++) {
        /* Scale the ceiling in proportion to how much performance the state is asking
         * for, not by the same factor everywhere.
         *
         * asb_bounds_scale exists so a faster chip may peak higher, which is right at the
         * top of the ladder. Applied flat it also raises the IDLE ceiling: on an OP15 the
         * LIGHT_IDLE cap of 1190400 became 2122505, so a phone doing nothing was permitted
         * twice the clock it needed. That is heat and drain during ordinary use - the part
         * users describe as "no improvement during the day", separate from the floor bug
         * that dominated the night.
         *
         * t is already the state's position on the ladder: 0 at deep idle, 1 at gaming.
         * Weighting the scale by t means idle keeps the reference numbers, peaks get the
         * full hardware benefit, and everything between moves smoothly.
         */
        {
            int _raw = lerp_int(f->cpu_max[i], c->cpu_max[i], t);
            int _scaled = asb_bounds_scale(i, _raw);
            /* Weight by the ladder position, except in SUSTAINED.
             *
             * SUSTAINED is the cooling state - it is entered because the phone is too hot.
             * Its level sits at 0.62 (0.84 in the compiled table), above MODERATE's 0.45,
             * because the ladder measures how much work is being asked of the phone rather
             * than how much it should be allowed. That ordering is deliberate for the
             * interpolation itself, but it must not also buy extra hardware scaling: a
             * device that has thermally escalated would be handed a HIGHER ceiling than the
             * same device running normally, which is the opposite of what the state exists
             * to do.
             *
             * Capped at MODERATE's weight there: the scaling follows the reference numbers
             * while the interpolation keeps its own shape.
             */
            float _w = t;
            if (state == ASB_STATE_SUSTAINED && _w > 0.45f) _w = 0.45f;
            out->cpu_max[i] = _raw + (int)((_scaled - _raw) * _w);
        }
        /* Floors are NOT scaled by the cluster ceiling.
         *
         * asb_bounds_scale multiplies a reference value by hw_max/ref, which is right for
         * a ceiling: a chip that peaks higher should be allowed to peak higher. It is
         * wrong for a floor, because idle frequency does not rise with peak frequency -
         * SM8650's lowest step is ~300 MHz and SM8850's is ~364 MHz, near-identical, while
         * their ceilings differ by 1.78x.
         *
         * So the scaling turned a 787200 floor into 1549800 on an OP15: six cores forbidden
         * from ever dropping below 1.55 GHz, including with the screen off. Field logs from
         * two different devices show it - min=1555200 on one, min=1747200 on another, both
         * far above anything the profiles ask for. This is the single largest idle drain
         * the module was causing, and it looked like a vendor override in every capture.
         *
         * The floor is clamped to the cluster's real minimum instead, so a device whose
         * lowest step happens to be higher than the reference still gets a legal value.
         */
        out->cpu_min[i] = asb_bounds_clamp_floor(i, lerp_int(f->cpu_min[i], c->cpu_min[i], t));
    }
    out->gpu_max_pct    = lerp_int(f->gpu_max_pct,    c->gpu_max_pct,    t);
    out->gpu_min_pct    = lerp_int(f->gpu_min_pct,    c->gpu_min_pct,    t);
    if (fsm_profile_is_battery &&
        state == ASB_STATE_LIGHT_IDLE &&
        g_asb_cfg.bat_light_idle_gpu >= 0 &&
        out->gpu_max_pct > g_asb_cfg.bat_light_idle_gpu)
        out->gpu_max_pct = g_asb_cfg.bat_light_idle_gpu;
    /* GAMING is the state where the GPU IS the work (a known game, or the GPU-bound latch).
     * Smart's ceiling here is the Battery/Balanced blend - 48..60 % at alpha 600..900 - so the
     * latch that exists to free a saturated GPU left it at half clock. Outside Battery the
     * ASB ceiling steps aside; the vendor's own thermal limits (kgsl thermal_pwrlevel, the
     * thermal HAL) are untouched and still apply, as do ASB's thermal_cap/SUSTAINED trims
     * that run after this. */
    if (state == ASB_STATE_GAMING && !fsm_profile_is_battery)
        out->gpu_max_pct = 100;

    /* DEEP_IDLE means the screen is off. There is nothing to draw.
     *
     * The ceiling here comes out of the profile envelope at 40-42% - a number sized for a
     * lit screen that happens to be idle. With the panel off, the only GPU work left is
     * whatever a background process asks for, and none of it is being looked at.
     *
     * This applies on every profile, not just Battery, because the reasoning does not
     * depend on the profile: Performance does not mean "render faster for nobody". The
     * existing LIGHT_IDLE clamp above stays profile-gated, since there the screen IS on
     * and the trade is real.
     *
     * Never zero: composition still runs for always-on display and for the wake path, and
     * a GPU pinned to its floor makes the first frame after unlock visibly late - which
     * users read as the module being slow, not as it being careful.
     */
    if (state == ASB_STATE_DEEP_IDLE &&
        out->gpu_max_pct > ASB_DEEP_IDLE_GPU_MAX_PCT)
        out->gpu_max_pct = ASB_DEEP_IDLE_GPU_MAX_PCT;
    /* The background tier gets the same treatment as the GPU in DEEP_IDLE.
     *
     * DEEP_IDLE is the second-largest phase in every capture - 73 of 214 samples at
     * 140 mA. The GPU is already pinned there and the CPU rails are low, but the
     * background uclamp tier still carries the profile value (29% on this device),
     * so a sync job or a cached app that wakes up may ask the scheduler for nearly a
     * third of peak capacity while the screen is off and nothing is waiting on it.
     *
     * 18, not 0: an empty uclamp tells the scheduler the task needs no CPU at all and
     * work stops - the defect already fixed once in the profile rails. This leaves a
     * working floor, and top-app and foreground are untouched, so unlocking the phone
     * is exactly as fast as before.
     */
    if (state == ASB_STATE_DEEP_IDLE && out->uclamp_bg_max > 18)
        out->uclamp_bg_max = 18;
    /* Smart must start shedding heat before the vendor thermal HAL has to clamp it.  Without
     * this guard the blended Smart ceiling can sit above the vendor's usual 1.50-1.63GHz
     * prime-cluster ceiling; the vendor then wins, and the writer records a clamp/write-war
     * rather than a clean ASB-owned cap.  Keep the guard out of GAMING so this is not a hidden
     * performance-profile replacement. */
    /* Stand down while a known game is loading.
     *
     * A loading screen is CPU-bound: unpacking assets, decompressing, reading from disk.
     * The GPU sits at 10-15%, so GAMING is not entered even with the lowered gate - the
     * state is HEAVY, and this proactive guard cuts the little cluster to 55%. That is
     * exactly the phase a user notices: "every load in Smart is like a ten-year-old
     * phone, Performance and it flies".
     *
     * The guard exists to stop Smart chasing the peak during ordinary work. A game asking
     * for CPU is not ordinary work, and it is bounded: loads end. Leaving the ceiling
     * alone there costs seconds of full clock and buys back the whole complaint.
     *
     * Requires BOTH the app hint and real CPU demand, so a game sitting on a menu at idle
     * load still gets the guard. */
    int _game_busy = (m_app_hint >= ASB_APP_GAMING && cpu_load1 >= ASB_PROACTIVE_CPU_BUSY);

    if (profile_idx == PROFILE_SMART && !_game_busy &&
        state >= ASB_STATE_MODERATE && state < ASB_STATE_GAMING) {
        int _p0 = (state == ASB_STATE_SUSTAINED)
                    ? ASB_SMART_PROACTIVE_P0_SUSTAINED_MAX
                    : ASB_SMART_PROACTIVE_P0_MODERATE_MAX;
        int _p6 = (state == ASB_STATE_SUSTAINED)
                    ? ASB_SMART_PROACTIVE_P6_SUSTAINED_MAX
                    : ASB_SMART_PROACTIVE_P6_MODERATE_MAX;
        /* Express the proactive cap as a share of what the cluster can do.
         *
         * These constants are absolute kHz picked on an OP15, where 1632000 on the big
         * cluster is 35% of 4608000 - a sensible "do not chase the peak during ordinary
         * work" limit. On a different topology the same number means something else
         * entirely: on an Ace 5 slot 1 is the MIDDLE pair at 3014400, so the identical cap
         * lands at 54% there, and slot 1 is that phone's main working cluster rather than
         * its boost cluster.
         *
         * A field capture from that device shows policy2 and policy5 both pinned at
         * 1190400 of 3014400 - 39% - while the prime core ran free at 3302400. The user
         * reported the phone as "very sluggish", which is what happens when the cores that
         * do the ordinary work are held at a third of their capability and everything has
         * to wait for the single prime core.
         *
         * Converting to a percentage keeps the OP15 behaviour identical (35% and 55% are
         * what those constants already mean there) while giving every other topology the
         * same INTENT instead of the same number.
         */
        int _hw0 = g_cpu_slot_hwmax[0];
        int _hw1 = g_cpu_slot_hwmax[1];
        if (_hw0 > 0) {
            int _pct0 = (state == ASB_STATE_SUSTAINED) ? 49 : 55;
            int _lim0 = (int)((long)_hw0 * _pct0 / 100);
            /* Take the share, not the larger of the two.
             *
             * "never stricter than the OP15 baseline" reads as safe and is the opposite:
             * the constant is 55% of an OP15 little cluster and 99% of an Ace 5 one, so
             * keeping whichever is higher means the proactive cap simply does not exist on
             * the smaller part. Same on an OP12 at 90%.
             *
             * The intent of this cap is "do not chase the peak during ordinary work", and
             * that is a proportion of the silicon, not a frequency. Using the share
             * everywhere gives every device the same restraint the OP15 was tuned for -
             * which on the OP15 itself is the identical number it always was.
             */
            _p0 = _lim0;
        }
        if (_hw1 > 0) {
            /* What slot 1 IS depends on the topology, and the cap has to follow.
             *
             * On a 2-cluster phone (OP15: policy0 + policy6) slot 1 is the boost cluster.
             * Holding it at 35% during ordinary work is the whole point - the little cores
             * carry the load and the big ones stay out of it.
             *
             * On a 3- or 4-cluster phone (Ace 5: policy0/2/5/7) slot 1 is the MIDDLE pair,
             * which is where ordinary work actually runs; the prime core is a separate
             * slot. Capping the middle at a boost-cluster fraction leaves the phone with
             * two slow pairs and one fast core, and everything queues behind that core.
             * The capture shows the result: policy2 and policy5 both at 39% while policy7
             * ran free, on a phone reported as very sluggish.
             */
            int _pct1 = (state == ASB_STATE_SUSTAINED) ? 30 : 35;
            if (g_cpu_policy_count >= 3) {
                /* Middle cores do the work: give them room, not boost-cluster restraint. */
                _pct1 = (state == ASB_STATE_SUSTAINED) ? 50 : 58;
            }
            int _lim1 = (int)((long)_hw1 * _pct1 / 100);
            _p6 = _lim1;
        }
        if (out->cpu_max[0] > _p0) out->cpu_max[0] = _p0;
        if (out->cpu_max[1] > _p6) out->cpu_max[1] = _p6;
    }
    /* The separate prime core of a 3/4-cluster part (see asb_smart_prime_slot_cap_khz).
     * 0 in out->cpu_max means "unmanaged", so a cap replaces it outright. */
    if (profile_idx == PROFILE_SMART) {
        int _pc = asb_smart_prime_slot_cap_khz((int)state, g_cpu_slot_hwmax[2],
                                               g_cpu_policy_count, _game_busy, fsm_screen_is_on);
        if (_pc > 0 && (out->cpu_max[2] <= 0 || out->cpu_max[2] > _pc))
            out->cpu_max[2] = _pc;
    }

    out->ravg_ticks     = lerp_int(f->ravg_ticks,     c->ravg_ticks,     t > 0.5f ? 1.0f : 0.0f);
    out->idle_enough    = lerp_int(f->idle_enough,    c->idle_enough,    t);
    /* fix244: Smart packs like the stock kernel while the screen is on.
     *
     * Smart ran with no packing at all until fix244 (the blend above never set it) and its
     * smoothness is the reference the other profiles are measured against. Screen-off states
     * now get the blended rail - battery-like packing where nobody is looking - while on
     * screen the threshold stays at WALT's own default rather than jumping to the rail. */
    if (profile_idx == PROFILE_SMART && fsm_screen_is_on && out->idle_enough > ASB_SMART_SCREEN_IDLE_ENOUGH)
        out->idle_enough = ASB_SMART_SCREEN_IDLE_ENOUGH;
    out->uclamp_top_max = lerp_int(f->uclamp_top_max, c->uclamp_top_max, t);
    out->uclamp_bg_max  = lerp_int(f->uclamp_bg_max,  c->uclamp_bg_max,  t);

    /* Performance: the whole chip from MODERATE up while the screen is on (test38).
     *
     * The ladder left Performance under the hardware even when the work asked for more: on a
     * Snapdragon 8 Elite about 91 % of the CPU maximum in MODERATE, the GPU at 92-96 % in
     * MODERATE and HEAVY, and top-app uclamp.max at 75-80 there - under the 82 floor profiles/
     * performance.sh itself sets for top-app (UCL_TOP_MIN), so the kernel clipped the profile's
     * own floor. Field reports had Geekbench and AnTuTu within noise in Performance, Balanced
     * and Battery; this is the part of that gap the ladder itself made.
     *
     * MODERATE, HEAVY and GAMING with the screen on: every managed CPU slot at its hardware
     * maximum, the GPU at 100 %, top-app uclamp.max at 100. No new floor - performance.sh's
     * UCL_TOP_MIN already is one, and it now applies as written. A ceiling only permits: the
     * scheduler still asks for what the load needs, so a quiet MODERATE costs little more.
     * Untouched: idle states and anything with the screen off (battery), SUSTAINED (ASB's own
     * last-resort cooling state), an unmanaged slot (0 stays 0, the writer gives it back), a
     * cluster whose maximum was not read, and every thermal trim that runs after this - the
     * overlay, the hot guard, the budget and the vendor's own limits all still apply. */
    if (profile_idx == PROFILE_PERFORMANCE && fsm_screen_is_on &&
        (state == ASB_STATE_MODERATE || state == ASB_STATE_HEAVY || state == ASB_STATE_GAMING)) {
        for (int i = 0; i < 3; i++)
            if (out->cpu_max[i] > 0 && g_cpu_slot_hwmax[i] > out->cpu_max[i])
                out->cpu_max[i] = g_cpu_slot_hwmax[i];
        out->gpu_max_pct = 100;
        out->uclamp_top_max = 100;
    }
}

typedef struct {
    asb_state_t     state;
    asb_state_t     pending;
    int             profile_idx;
    int             thermal_cap;

    int             prev_temp; 
    /* Die temperature at the start of the current warm stretch, for the net-rise view
     * of the thermal trend. Reset whenever the phone is cool again, and moved up to the
     * plateau once the climb has stopped (asb_slow_climb_trend). */
    int             warm_anchor_c;
    int             warm_peak_c;            /* highest reading of the climb being measured */
    long            warm_peak_s;            /* boottime seconds of that reading */
    int             warm_lull_c;            /* highest reading since then */
    /* Set while the screen-off cooldown clamp holds the caps down. Reported only - nothing
       reads it back to make a decision. Named thermal_cooldown, not cooldown_active: that
       name is already a local in the gaming-retry logic and shadowing it would compile
       cleanly while meaning something else entirely. */
    int             thermal_cooldown;
    /* 1 = just entered cooldown, -1 = just left, 0 = no change this tick. Consumed and
       cleared by the governor, which owns logging. */
    int             cooldown_edge;
    int             cooldown_die_c;
    /* HEAVY prime escape (Smart): 1 while the prime ceiling is lifted, edge as above,
       count of bursts this session. Reported; the escape itself lives in fsm_update. */
    int             prime_escape;
    int             prime_escape_edge;
    unsigned long   prime_escape_count;
    int             prime_escape_mid;   /* 1 while the burst also lifts the middle cluster */
    int             thermal_trend;
    int             trend_buf[3];
    int             trend_idx;

    int             pending_ticks;
    int             up_window;
    int             down_window;

    struct timespec last_transition;
    asb_profile_caps_t current_caps;

    int             caps_changed;
    int             state_changed;
    asb_state_t     prev_state;
    int             gaming_gap_ticks_count;
    time_t          gaming_retry_until;
    int             sustained_reason;
    time_t          sustained_reentry_until;
    /* SUSTAINED edges, recorded where the transitions really happen (fix181): when it was
     * last left, and how many times in a row it was re-entered soon after. */
    time_t          sus_last_exit;
    int             sus_repeat;

    int             ses_gaming_entries;
    int             ses_sustained_entries;
    int             ses_thermal_entries;
    int             ses_unreachable_entries;

    long            ses_time_heavy_sec;
    long            ses_time_gaming_sec;
    long            ses_time_sustained_sec;

    long            ses_gap_p0_sum;
    long            ses_gap_p1_sum;
    int             ses_gap_samples;
    int             ses_max_gap_p0;
    int             ses_max_gap_p1;
    int             ses_max_temp;
    /* Session peak of a ~4-tick moving average of the die temperature (fix110). What the
     * Smart learner is taught; ses_max_temp stays the raw single-sample maximum for the
     * safety thresholds and reports. */
    int             ses_max_temp_sm;
    int             ses_temp_ema_x10;
    int             ses_max_skin_temp;
    int             ses_max_surface_temp;  /* surface hotspot (ghost hotspot channel) */
    int             ses_max_board_temp;    /* board_temp peak for long-gaming heat analysis */
    /* track sensor health across the session for release-quality diagnostics */
    int             ses_temp_invalid_count; /* number of read cycles where temp_valid=0 */
    char            ses_last_temp_reason[16]; /* last value of temp_invalid_reason seen this session */

    struct timespec ses_state_enter;
    int             ses_auto_degraded;

    long            ses_time_to_first_sus;
    long            ses_time_to_first_gaming;
    long            ses_time_to_first_thermal;
    int             ses_sustained_efficiency;
    int             ses_recovery_count;
    time_t          ses_start_ts;

    long            bat_time_deep_idle_sec;
    long            bat_time_light_idle_sec;
    long            bat_time_moderate_sec;
    int             bat_wake_cycles;
    /* Wake Attribution -- track what causes wakes */
    int             bat_wake_screen;    /* wakes due to screen ON */
    int             bat_wake_bg;        /* background wakes (no screen) */
    /* radio-aware -- count ticks with heavy mobile data during battery screen-off */
    int             bat_radio_active_ticks;
    /*
     * V56: peak memory-pressure (PSI some avg10, x100) seen during the session, and count of
     * ticks under meaningful pressure.
     */
    int             mem_psi_peak_x100;
    int             mem_pressure_ticks;
    int             bat_gaming_suppressed;
    int             bat_screen_off_count;
    long            bat_time_to_first_deep;

    int             ses_intent;
    int             ses_intent_locked;
    long            ses_degrade_at_age;

    long            ses_headroom_sum;       /* accumulator for avg */
    int             ses_headroom_samples;
    int             ses_headroom_min;       /* min headroom seen */
    int             ses_headroom_below70;   /* ticks with headroom<70% */
    int             ses_headroom_below50;   /* ticks with headroom<50% */

    int             ses_mid_tune_count;     /* number of mid-tune adjustments */
    int             ses_mid_tune_dir;       /* net direction: +1 up, -1 down, 0 mixed */

    int             clamp_hold;             /* 1 = gap-triggered sustained suppressed */
    int             had_clamp_hold;         /* session-latched -- was clamp_hold ever set? */
    int             had_futility;           /* session-latched -- was futility ever triggered? */
    int             throttle_cap_ticks;     /* consecutive ticks with thermal_cap=1 */
    /* Consecutive ticks at or above OUR sustained_temp_enter while under real load.
     * Separate from throttle_cap_ticks, which counts the vendor's signal - the two answer
     * different questions and sharing a counter would let one reset the other. */
    int             own_temp_ticks;
    time_t          own_temp_read_ts;       /* g_last_thermal_read_ts of the reading counted last */
    int             sus_by_trend;           /* this tick's SUSTAINED came from the trend path; for the log line */
    int             gpu_video_ticks;        /* consecutive ticks of sustained-high GPU at low CPU load = likely video; gates GPU-ceiling trim */
    time_t          recovery_cautious_until; /* after clamp lift, stay cautious */
    int             perf_hot_guard_ticks;
    int             perf_hot_guard_active;
    /*
     * multi-sensor advisory (skin/surface/board contribute to soft hot-guard, NOT hard panic).
     */
    int             cold_baseline_skin;
    int             cold_baseline_surface;
    int             cold_baseline_board;
    int             cold_baseline_ticks;    /* >= 30: baseline captured */
    int             cold_baseline_sum_skin;
    int             cold_baseline_sum_surface;
    int             cold_baseline_sum_board;
    int             thermal_advisory_score;     /* 0-90 weighted */
    int             thermal_advisory_ticks;     /* consecutive ticks > 50 */
    int             thermal_advisory_active;
    /* P2 observe-only: per-zone vote breakdown + would-bias flag. */
    int             thermal_vote_skin;          /* 0-100 per-zone */
    int             thermal_vote_surface;
    int             thermal_vote_board;
    int             would_bias_exit_gaming;     /* criterion: PERFORMANCE + GAMING + advisory (never fires in field) */
    int             would_bias_mode_a;
    int             would_bias_mode_b;
    int             would_bias_mode_a_count;    /* lifetime fire count (session-level) */
    int             would_bias_mode_b_count;
    int             adv_score_high_streak;      /* consecutive ticks adv_score>=70 (for mode A) */
    /* Ceiling-Adaptive Reshaping -- governor sets these from observed freq */
    int             virtual_ceiling_p0;
    int             virtual_ceiling_p1;

    /* session plan -- pre-computed policy decisions (rebuilt on events, not per-tick) */
    struct {
        uint8_t sensor_tier;    /* 0=FULL 1=REDUCED 2=SPARSE */
        uint8_t thermal_div;    /* thermal read every N ticks (1=every, 3=sparse) */
        uint8_t allow_hr;       /* allow headroom reads */
        uint8_t ac_eligible;    /* anti-clamp allowed */
        uint8_t deep_sleep;     /* use extended tick interval */
        /* Screen off, but the state is above LIGHT_IDLE: background work is running and
         * nobody is watching. Between the idle and deep tiers - slower than "user might
         * come back any second", faster than "verified deep idle". */
        uint8_t idle_noisy_slow;
        uint8_t ac_prearm;      /* skip first detection delay on clamp (perf only) */
        uint8_t ac_budget;      /* max anti-clamp windows per session */
        uint8_t ac_used;        /* consumed anti-clamp budget (runtime) */
        uint8_t quarantine;     /* 1 = user-switch quarantine active */
        uint8_t plan_class;
        uint8_t sensor_budget;
        uint8_t sensor_used;
    } plan;

    /*
     * low-battery auto-switch state.
     */
    int             auto_battery_active;       /* 1 if auto-switch triggered, 0 otherwise */
    int             auto_battery_restore_idx;  /* profile to restore (-1 if none) */
    time_t          auto_battery_last_action;  /* rate limit: min interval between switches */
    /* reason + timestamp of last auto-battery state transition.
     * Reasons: "none", "low_pct", "high_pct_restore", "manual_clear"
     * Used by status JSON and audit logs. */
    char            auto_battery_reason[24];
    time_t          auto_battery_since;
} asb_fsm_t;

static inline long fsm_elapsed_sec(const asb_fsm_t *fsm) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (long)(now.tv_sec - fsm->last_transition.tv_sec);
}

/* Run-queue floor for treating GPU activity as user-driven UI work.
 *
 * 0.7 is below a scroll (which moves several runnables at once) and above idle
 * compositing, where the GPU is busy but the CPU has nothing queued. Deliberately lower
 * than the gaming and heavy thresholds: this state is cheap to enter and the cost of
 * missing a real burst is a visible stutter, while the cost of entering it needlessly is
 * only a slightly higher ceiling. */
/* The quiet-load baseline is learned per device, not written down.
 *
 * A fixed 0.7 was wrong twice over: it is an absolute load1, so it means different things
 * on 4, 8 and 12 cores, and it assumes every phone idles near zero. Field data says
 * otherwise - a CPH2769 never reads below 6.9 with the screen on, so the gate was true on
 * 299 of 299 samples and LIGHT_IDLE became unreachable. On a CPH2691 the same constant did
 * fire and cut the listening phase from 24.66 to 7.74 %/h. One number, opposite outcomes,
 * for reasons that have nothing to do with what the user is doing.
 *
 * There is no constant that fits both, because "idle" is a property of the device and its
 * ROM, not of the workload. So measure it: track the lowest load this phone actually
 * reaches while its screen is on, and treat anything close to that as compositing rather
 * than work.
 *
 * The floor falls fast (a new low is believed at once) and rises slowly (one part in
 * sixteen per tick), so a long busy stretch cannot drag the baseline up and quietly disable
 * the gate - the failure mode that would be hardest to notice.
 */
#define ASB_UI_BURST_MARGIN_PCT 35   /* how far above the learned floor still counts as idle */

/* Split into update and read: the floor must move once per tick, not once per caller.
 *
 * Two call sites now consult it - the GPU shortcut and the burst gate below - and the
 * original single function both updated and returned. Called twice in one tick it applied
 * the 1/16 rise twice, so the baseline climbed at double the intended rate and would
 * eventually drift above the real idle level, silently switching the gate off. */
static float g_ui_quiet_floor = -1.0f;

static void asb_ui_quiet_floor_update(const asb_metrics_t *m) {
    float now = m->cpu.load1;
    if (now < 0.0f) return;
    /* Learn only while the screen is on.
     *
     * The floor is meant to answer "what does the run queue look like when this phone is
     * displaying something but the user is not driving it" - the baseline a UI burst has
     * to rise above. Screen-off ticks are a different world: a sleeping phone runs at a
     * load nothing on screen ever matches, and folding those samples in drags the floor
     * toward zero.
     *
     * A floor near zero makes the +35% margin meaningless, so the GPU>=12 check goes back
     * to being GPU-only in practice. A capture shows the consequence: 15 of 40 audio
     * phases sat above that threshold at 465 mA average, with the GPU at 14% - music with
     * a lit screen held at MODERATE for the whole session, which is the case the margin
     * was added to catch.
     */
    if (!m->misc.screen_on) return;
    /* Hold the observed minimum; let it expire slowly rather than chase the average.
     *
     * The 1/16 rise was far too eager. Replaying a real capture through it, a floor that
     * should have settled at the observed minimum of 6.3 drifted to 8.03 - close enough to
     * the median of 8.9 that the margin swallowed almost everything and 210 of 221 samples
     * came out LIGHT_IDLE. Tuning the divisor fixes that one log and nothing else: every
     * value from 1/64 to 1/1024 gives a different split on the same data, which is the
     * signature of fitting noise.
     *
     * So do not average at all. Keep the lowest load seen, and let it age out over a long
     * window so a genuine change in the device's resting level is still picked up - a ROM
     * update, a new always-on service - without a busy afternoon moving it at all.
     *
     * 0.1% per tick is roughly a 10% rise per thousand ticks; at a 2 s screen-on tick that
     * is about half an hour to move the floor a tenth. Slow enough to ignore workload,
     * fast enough that a permanent change is absorbed within a day. */
    if (g_ui_quiet_floor < 0.0f)      g_ui_quiet_floor = now;
    else if (now < g_ui_quiet_floor)  g_ui_quiet_floor = now;
    else                              g_ui_quiet_floor *= 1.001f;
}

static float asb_ui_quiet_floor(const asb_metrics_t *m) {
    (void)m;
    return g_ui_quiet_floor;
}

/* "Is the CPU actually participating" behind a busy GPU (fix214).
 *
 * The fixed per-core bars this replaces (0.15/0.25, i.e. load1 1.2/2.0 on eight cores)
 * were calibrated on a phone that idles near zero. Field traces from the OP15 family show
 * the screen-on run queue resting at 6.3-9.4 - so the bars were true essentially always,
 * and every GPU flicker (an app launch, a scroll fling, a video compositing pass)
 * qualified as "CPU-backed" and could promote the phone to HEAVY. A capture shows it:
 * HEAVY entries at GPU 36-38% with load1 6.5 while music played with the screen on.
 *
 * Where the device has learned its own quiet level, the bar is that floor with the usual
 * burst margin - the same ruler the GPU-shortcut and burst gates already use, so "the CPU
 * is doing something" means the same thing in every branch. Before any floor is learned
 * the per-core constant stands, which keeps devices that idle near zero exactly where
 * they were. */
static int asb_cpu_participates(const asb_metrics_t *m, float per_core_fallback) {
    float qf = asb_ui_quiet_floor(m);
    if (qf > 0.0f)
        return m->cpu.load1 >= qf * (1.0f + (float)ASB_UI_BURST_MARGIN_PCT / 100.0f);
    return asb_load_per_core(m) >= per_core_fallback;
}

/* The load at which battery current may stand in for a CPU that load1 under-reports (fix179).
 *
 * The corroboration below fires at 60% of the MODERATE threshold - 8.4 of 14 - a number
 * taken from a phone that idles near zero. A CPH2769 idles with the screen on at 6.3-8.3
 * (p1 6.27, median 8.34 in capture 30423; 5.86 / 8.42 in 13290), and a lit OP15 draws more
 * than 250 mA on any content, so the pair held on an idle screen: it was the only reason for
 * MODERATE in 240 of 535 quiet screen-on samples (load under 14, GPU under 12%) - 45% - and
 * in 157 of 439 (36%) of the other capture. Smart sat in MODERATE for 87% of screen-on time.
 * A CPH2747 gauge reads a third to a half of that current, so there the same rule fired
 * twice in 247: one profile, two behaviours, from a sensor scale.
 *
 * Measured from the device's own quiet level instead: 60% of the way from where this phone
 * idles with the screen on (the learned floor the GPU and burst gates already use) to the
 * MODERATE threshold. On a phone idling near zero that is the old bar (0.5 -> 8.6); on the
 * CPH2769 it is about 10.6-10.9, which the same quiet samples reach 25 times in 535, not 240.
 * Never below the old bar, so no device gains MODERATE from this; no floor learned yet - the
 * old bar. Touch, the GPU branch and the pinned-core escalation still lift LIGHT_IDLE at once. */
static float asb_current_corroboration_bar(float mod_thr, float quiet_floor) {
    float bar = mod_thr * 0.6f;
    if (quiet_floor > 0.0f && quiet_floor < mod_thr) {
        float rel = quiet_floor + 0.6f * (mod_thr - quiet_floor);
        if (rel > bar) bar = rel;
    }
    return bar;
}


static inline int fsm_min_dwell_for_state(asb_state_t st) {
    switch (st) {
        case ASB_STATE_HEAVY: return g_asb_cfg.heavy_min_dwell_s;
        case ASB_STATE_SUSTAINED: return g_asb_cfg.sustained_min_dwell_s;
        case ASB_STATE_GAMING: return g_asb_cfg.gaming_min_dwell_s;
        /* The light states had no dwell at all, and it shows in the trace.
         *
         * A capture with ASB owning the caps has 78 ceiling changes across 288 samples,
         * cycling 1440000 -> 1785600 -> 1555200 -> 1785600 with a mean temperature delta of
         * 2.4 C. Every one of those values maps to LIGHT_IDLE or MODERATE, so the ladder
         * was not climbing under load - it was oscillating between two adjacent rungs on
         * noise.
         *
         * Each change is a write, a re-plan, and a cluster ramping to a new ceiling for a
         * few seconds before the next tick moves it again. That costs more energy than
         * either ceiling saves.
         *
         * Four seconds is short enough that a real burst still gets through on the next
         * tick - the screen-on cadence is 2 to 6 seconds - and long enough that a single
         * noisy sample cannot flip the state on its own. Deliberately smaller than the
         * heavy tiers: entering MODERATE is cheap and leaving it late is cheaper still.
         */
        case ASB_STATE_MODERATE:
        case ASB_STATE_LIGHT_IDLE: return 4;
        default: return 0;
    }
}

static inline void fsm_flush_state_time(asb_fsm_t *fsm) {
    struct timespec now_ts;
    clock_gettime(CLOCK_MONOTONIC, &now_ts);
    long spent = (long)(now_ts.tv_sec - fsm->ses_state_enter.tv_sec);
    if (spent <= 0) return;
    switch (fsm->state) {
        case ASB_STATE_HEAVY:     fsm->ses_time_heavy_sec     += spent; break;
        case ASB_STATE_GAMING:    fsm->ses_time_gaming_sec    += spent; break;
        case ASB_STATE_SUSTAINED: fsm->ses_time_sustained_sec += spent; break;
        case ASB_STATE_DEEP_IDLE:
            if (fsm_profile_tracks_idle) { fsm->bat_time_deep_idle_sec  += spent; }
            break;
        case ASB_STATE_LIGHT_IDLE:
            if (fsm_profile_tracks_idle) { fsm->bat_time_light_idle_sec += spent; }
            break;
        case ASB_STATE_MODERATE:
            if (fsm_profile_tracks_idle) { fsm->bat_time_moderate_sec   += spent; }
            break;
        default: break;
    }
    fsm->ses_state_enter = now_ts;
}

static void fsm_init(asb_fsm_t *fsm, int profile_idx) {
    memset(fsm, 0, sizeof(*fsm));
    fsm->state       = ASB_STATE_LIGHT_IDLE;
    fsm->pending     = ASB_STATE_LIGHT_IDLE;
    fsm->profile_idx = profile_idx;
    fsm->up_window   = 2;
    fsm->down_window = 5;
    fsm->plan.thermal_div = 1;  /* safe default: read every tick */
    fsm->auto_battery_restore_idx = -1;
    fsm->auto_battery_active = 0;
    fsm->auto_battery_last_action = 0;
    /* */
    strncpy(fsm->auto_battery_reason, "none", sizeof(fsm->auto_battery_reason) - 1);
    fsm->auto_battery_reason[sizeof(fsm->auto_battery_reason) - 1] = '\0';
    fsm->auto_battery_since = 0;
    {
        FILE *_abf = fopen("/data/adb/asb/auto_battery_state", "r");
        if (_abf) {
            int _act = 0, _ridx = -1;
            if (fscanf(_abf, "%d %d", &_act, &_ridx) == 2) {
                if (_act == 1 && _ridx >= 0 && _ridx < ASB_PROFILE_COUNT && _ridx != PROFILE_BATTERY) {
                    fsm->auto_battery_active = 1;
                    fsm->auto_battery_restore_idx = _ridx;
                } else if (_act == 1) {
                    /* Active, but the target did not survive. Recover it by name from
                     * auto_battery_origin rather than starting with -1 and letting the
                     * restore path fall back to BALANCED - which is how a Smart user came
                     * back from a charge cycle on the wrong profile. */
                    fsm->auto_battery_active = 1;
                    FILE *_orf = fopen("/data/adb/asb/auto_battery_origin", "r");
                    if (_orf) {
                        char _on[24] = {0};
                        if (fgets(_on, sizeof(_on), _orf)) {
                            size_t _ol = strlen(_on);
                            while (_ol > 0 && (_on[_ol-1] == '\n' || _on[_ol-1] == '\r' ||
                                               _on[_ol-1] == ' ')) _on[--_ol] = '\0';
                            if      (!strcmp(_on, "balanced"))    fsm->auto_battery_restore_idx = PROFILE_BALANCED;
                            else if (!strcmp(_on, "performance")) fsm->auto_battery_restore_idx = PROFILE_PERFORMANCE;
                            else if (!strcmp(_on, "smart"))       fsm->auto_battery_restore_idx = PROFILE_SMART;
                        }
                        fclose(_orf);
                    }
                }
            }
            fclose(_abf);
        }
    }
    clock_gettime(CLOCK_MONOTONIC, &fsm->last_transition);
    clock_gettime(CLOCK_MONOTONIC, &fsm->ses_state_enter);
    fsm_interpolate_caps(asb_profile_bounds_for(profile_idx),
                         profile_idx, fsm->state,
                         0, 0.0f, &fsm->current_caps);
}

static inline void fsm_auto_battery_persist(const asb_fsm_t *fsm) {
    FILE *f = fopen("/data/adb/asb/auto_battery_state", "w");
    if (!f) return;
    fprintf(f, "%d %d\n", fsm->auto_battery_active, fsm->auto_battery_restore_idx);
    fclose(f);
}

static inline void fsm_session_reset(asb_fsm_t *fsm) {
    fsm->ses_gaming_entries      = 0;
    fsm->ses_sustained_entries   = 0;
    fsm->ses_thermal_entries     = 0;
    fsm->ses_unreachable_entries = 0;
    fsm->ses_time_heavy_sec      = 0;
    fsm->ses_time_gaming_sec     = 0;
    fsm->ses_time_sustained_sec  = 0;
    fsm->ses_gap_p0_sum          = 0;
    fsm->ses_gap_p1_sum          = 0;
    fsm->ses_gap_samples         = 0;
    fsm->ses_max_gap_p0          = 0;
    fsm->ses_max_gap_p1          = 0;
    fsm->ses_max_temp            = 0;
    fsm->ses_max_temp_sm         = 0;
    fsm->ses_temp_ema_x10        = 0;
    fsm->ses_max_skin_temp       = 0;
    fsm->ses_max_surface_temp    = 0;
    fsm->ses_max_board_temp      = 0;
    fsm->ses_temp_invalid_count  = 0;
    fsm->ses_last_temp_reason[0] = '\0';
    clock_gettime(CLOCK_MONOTONIC, &fsm->ses_state_enter);
    clock_gettime(CLOCK_MONOTONIC, &fsm->last_transition);  /* prevent idle_boundary re-fire */
    fsm->ses_auto_degraded      = 0;
    fsm->bat_time_deep_idle_sec  = 0;
    fsm->bat_time_light_idle_sec = 0;
    fsm->bat_time_moderate_sec   = 0;
    fsm->bat_wake_cycles         = 0;
    fsm->bat_wake_screen         = 0;
    fsm->bat_wake_bg             = 0;
    fsm->bat_radio_active_ticks  = 0;
    fsm->mem_psi_peak_x100       = 0;
    fsm->mem_pressure_ticks      = 0;
    fsm->bat_gaming_suppressed   = 0;
    fsm->bat_screen_off_count    = 0;
    fsm->bat_time_to_first_deep  = 0;
    fsm->ses_time_to_first_sus    = 0;
    fsm->ses_time_to_first_gaming = 0;
    fsm->ses_time_to_first_thermal= 0;
    fsm->ses_sustained_efficiency = -1;
    fsm->ses_recovery_count       = 0;
    fsm->ses_start_ts             = time(NULL);
    fsm->ses_intent               = 0;
    fsm->ses_intent_locked        = 0;
    fsm->ses_degrade_at_age       = 0;
    fsm->ses_headroom_sum         = 0;
    fsm->ses_headroom_samples     = 0;
    fsm->ses_headroom_min         = 100;
    fsm->ses_headroom_below70     = 0;
    fsm->ses_headroom_below50     = 0;
    fsm->clamp_hold               = 0;
    fsm->had_clamp_hold           = 0;
    fsm->had_futility             = 0;
    fsm->throttle_cap_ticks       = 0;
    fsm->recovery_cautious_until  = 0;
    fsm->perf_hot_guard_ticks      = 0;
    fsm->perf_hot_guard_active     = 0;
    fsm->cold_baseline_skin        = 0;
    fsm->cold_baseline_surface     = 0;
    fsm->cold_baseline_board       = 0;
    fsm->cold_baseline_ticks       = 0;
    fsm->cold_baseline_sum_skin    = 0;
    fsm->cold_baseline_sum_surface = 0;
    fsm->cold_baseline_sum_board   = 0;
    fsm->thermal_advisory_score    = 0;
    fsm->thermal_advisory_ticks    = 0;
    fsm->thermal_advisory_active   = 0;
    fsm->thermal_vote_skin         = 0;
    fsm->thermal_vote_surface      = 0;
    fsm->thermal_vote_board        = 0;
    fsm->would_bias_exit_gaming    = 0;
    fsm->would_bias_mode_a         = 0;
    fsm->would_bias_mode_b         = 0;
    fsm->would_bias_mode_a_count   = 0;
    fsm->would_bias_mode_b_count   = 0;
    fsm->adv_score_high_streak     = 0;
    fsm->virtual_ceiling_p0       = 0;
    fsm->virtual_ceiling_p1       = 0;
}

static int g_gaming_confirm_streak = 0;
static int g_heavy_confirm_streak = 0;

/* LIGHT_IDLE -> MODERATE when the main cores are pinned at the light-idle ceiling
 * (see the end of fsm_desired_base). Held this long after the last sign of need. */
/* 40 s, not 20 (fix113). The OP15 capture after fix109 shows the escalation working - 51
 * times in ~100 min of screen-on - but a 20 s hold let the state drop back and re-escalate
 * about every two minutes: two FSM transitions and a rewrite of every cap node each time,
 * which took ASB's own writes from 265/h to 363/h and transitions from 21/h to 50/h. The
 * main cores were pinned again almost as soon as the hold ended; a longer hold costs one
 * cap step for twenty more seconds and saves the churn. */
#define ASB_LI_PIN_HOLD_S 40
static unsigned long g_li_pin_escalations = 0;

/* Screen-on touch (fix117), fed by the governor's sampled touchscreen watch.
 * g_touch_last_ts: last time a touch was seen; g_touch_kick: a touch began after a quiet
 * spell and this tick should answer it at once. Battery and the camera are left alone. */
#define ASB_TOUCH_RECENT_S 3
static time_t        g_touch_last_ts = 0;
static int           g_touch_kick = 0;
static unsigned long g_touch_lifts = 0;
/* fix220: the power key with the screen on (the lock press) - the governor keeps the pure
 * key devices in epoll while the screen is on and raises this, so the screen-off animation
 * gets the same lift a wake gets. */
static int           g_lock_key_kick = 0;

/* Prime escape gates (fix126).
 *
 * g_fsm_slot_req_khz: the ceiling ASB last wrote and kept for each slot (the writer sets it
 * next to its own cache). With it the escape can tell a prime pinned at ASB's ceiling - the
 * case it exists for - from one pinned at a lower ceiling somebody else holds, where lifting
 * ASB's request changes nothing but costs two writes and a rest period.
 *
 * ASB_ESC_ENTRY_MARGIN_C: a burst opens only this far under the sustained-exit mark that
 * ends it. The OP15 fix124 capture has a lift at 46 C and its release at 48 C in the same
 * second (Smart exits at 48): the prime went to the escape rail on a die already rising,
 * and the lowering write had to chase it. */
#define ASB_ESC_ENTRY_MARGIN_C 3
static int           g_fsm_slot_req_khz[3] = {0, 0, 0};
static unsigned long g_esc_skip_warm = 0;     /* bursts not opened: die within the margin */
static unsigned long g_esc_skip_foreign = 0;  /* bursts not opened: a lower foreign ceiling */

/* 1 when the slot's live ceiling (MHz) sits clearly below what ASB last wrote (kHz):
 * someone else holds it, and the cores pinned there are pinned at THEIR limit. One MHz of
 * slack covers the MHz truncation of the live value. No request recorded = unknown = 0. */
static int asb_esc_ceiling_foreign(const asb_metrics_t *m, int slot) {
    if (slot < 0 || slot > 2) return 0;
    int req = g_fsm_slot_req_khz[slot];
    if (req <= 0 || m->cpu.max_freq[slot] <= 0) return 0;
    return (long)m->cpu.max_freq[slot] * 1000L + 1000L < (long)req;
}

/* On-screen playback hold (V67 field: CPH2769, three captures 19-20.12).
 *
 * A fullscreen video with nobody touching the glass reads exactly like a lit idle screen to
 * every gate below: the decode is dedicated silicon, load1 sits at the device's quiet floor,
 * and the GPU only composites - so the quiet-floor answer was LIGHT_IDLE while the app drew
 * 60 frames a second. The captures show what that costs: YouTube in no-touch LIGHT_IDLE at
 * 11.3 % late frames against 3.6-4.1 % in MODERATE, the lateness on the CPU side
 * (RenderThread slow issuing draw commands in 97 % of the late frames - the light-idle CPU
 * envelope, not the GPU ceiling, which was the same level 13 in both states), and 8.5-12.5 %
 * janky across every LIGHT_IDLE second of the three days.
 *
 * What separates a playing video from the music-with-screen-on case that LIGHT_IDLE is FOR
 * (album art is static; those sessions sit at 13-19 % GPU) is sustained compositing: the
 * same GPU band the video-aware ceiling trim already keys on (gpu_video_busy_min, 40 %).
 * While the screen is on, a playback stream reports RUNNING and the GPU holds that band,
 * the floor is MODERATE. Hysteresis keeps it from flapping at the band's edge once the
 * MODERATE ceilings lift busy%: engaged, it holds down to 25/40 of the band until the audio
 * stops or the compositing falls away. The PCM probe (a handful of small /proc reads)
 * runs only on ticks already inside the GPU band, at most once a tick. Thermal
 * exits, SUSTAINED and the camera paths all still decide downstream; this never raises
 * anything above MODERATE. */
static int           g_media_scr_hold = 0;
static unsigned long g_media_scr_holds = 0;
static int fsm_media_on_screen(const asb_metrics_t *m) {
    if (!m->misc.screen_on || !m->gpu.load_valid || m->misc.camera_active) {
        g_media_scr_hold = 0;
        return 0;
    }
    int vid_gpu = g_asb_cfg.gpu_video_busy_min > 0 ? g_asb_cfg.gpu_video_busy_min : 40;
    int gate = g_media_scr_hold ? vid_gpu * 25 / 40 : vid_gpu;
    if (gate < 5) gate = 5;
    if (m->gpu.load_pct < gate) {
        g_media_scr_hold = 0;
        return 0;
    }
    if (metrics_pcm_playing() != 1) {
        g_media_scr_hold = 0;
        return 0;
    }
    if (!g_media_scr_hold) {
        g_media_scr_hold = 1;
        g_media_scr_holds++;
    }
    return 1;
}

static asb_state_t fsm_desired_base(const asb_metrics_t *m) {
    /* Move the learned idle baseline exactly once per evaluation. */
    asb_ui_quiet_floor_update(m);
    /* The streak counts CONSECUTIVE qualifying ticks, so it must clear whenever this
       evaluation does not reach the HEAVY gate. Cleared here and re-incremented below;
       without this it would only ever grow and the second tick would be meaningless. */
    int _heavy_streak_prev = g_heavy_confirm_streak;
    g_heavy_confirm_streak = 0;
    if (!m->misc.screen_on) { g_screen_on_since = 0; return ASB_STATE_DEEP_IDLE; }
    if (g_screen_on_since == 0) g_screen_on_since = time(NULL);

    int ma_valid = (m->bat.current_ma > 0 && !m->bat.charging);

    /* A known game counts as gaming, whatever the GPU is doing.
     *
     * The only way into GAMING was GPU load past gaming_gpu_enter, which is 55%. A field
     * log shows why that is not enough: the phone peaked at 27% across the whole capture
     * while the user was playing, so GAMING was unreachable and they switched to
     * Performance by hand. Plenty of games are CPU-bound, capped to 60fps, or simply
     * efficient on a newer GPU - none of them push 55%.
     *
     * The Smart package table already identifies games by name. Using it lowers the GPU
     * bar for those apps rather than removing it: a game still has to be doing something
     * (the reduced threshold), so a title sitting on a menu does not pin the phone at the
     * gaming ceiling.
     */
    int _gpu_gate = g_asb_cfg.gaming_gpu_enter;
/* A known game relaxes the GPU gate: many are CPU-bound and never push it high. */
    if (m->misc.app_hint >= ASB_APP_GAMING && _gpu_gate > 25) _gpu_gate = 25;

    /* A GPU that stays saturated is rendering, whatever the package table says (V66 dev13).
     *
     * GAMING needed the package table's agreement and a CPU above this phone's quiet level,
     * so a game missing from the table, or one that leaves the CPU light, was read as
     * "GPU busy, CPU idle = video" and held at MODERATE. An OP15 day on dev12 shows it with a
     * 3D benchmark scene: the GPU at 93-99 % busy, pinned at 500-646 MHz of its 1200 MHz,
     * for minutes, with load1 6-8 (this phone's resting level) - MODERATE throughout, and the
     * GPU score at about 70 % of the phone's published result.
     *
     * Video cannot do this: decoding is fixed-function, and the GPU only composites its
     * output - a feed with autoplay reaches about 60 %, and in the two OP15 day logs on file
     * nothing but the benchmark's 3D scenes got to 80 %. Three ticks in a row at 90 % or more latch the workload as GPU-bound; it stays latched
     * while the GPU stays above the gaming exit mark, so a game whose busy share falls once
     * the clock is lifted keeps its state, and the first drop below that mark (a menu, a
     * loading screen, a scene change) clears it. The camera is never a game, and Battery's
     * suppress_gaming still applies. Everything GAMING carries comes with it - the gaming
     * CPU ceiling, cool_gaming, the gap and temperature exits to SUSTAINED. */
    /* V66 dev15: a latch that falls apart within two ticks was light work starved by
     * a low GPU ceiling - a video composited at the lowest step, say: once the ceiling lifts,
     * the busy share drops under the exit mark at once. Re-latching it every half minute would
     * swing the GPU up and down for as long as it plays, so the next latch needs twice as many
     * saturated ticks (up to 24). A latch that holds - a game, a benchmark scene - resets the
     * count to 3, and so do ten minutes without one. */
    {
        time_t _gb_now = time(NULL);
        if (g_gpu_bound_need > ASB_GPU_BOUND_TICKS && g_gpu_bound_streak == 0 && g_gpu_bound_cleared > 0 &&
            (_gb_now - g_gpu_bound_cleared >= ASB_GPU_BOUND_DECAY_S || _gb_now < g_gpu_bound_cleared))
            g_gpu_bound_need = ASB_GPU_BOUND_TICKS;
        /* An app the package table names as light work (messengers, feeds) or a root-manager
         * WebUI can saturate a low GPU step with animation; that is not a game. */
        if (m->misc.screen_on && !m->misc.camera_active && m->gpu.load_valid &&
            m->misc.app_hint != ASB_APP_LIGHT && !m->misc.app_no_gpu_latch &&
            m->gpu.load_pct >= ASB_GPU_BOUND_PCT) {
            if (g_gpu_bound_streak < 10000 && ++g_gpu_bound_streak == g_gpu_bound_need) g_gpu_bound_entries++;
        } else if (!m->misc.screen_on || m->misc.camera_active || m->misc.app_hint == ASB_APP_LIGHT ||
                   m->misc.app_no_gpu_latch ||
                   m->gpu.load_pct < g_asb_cfg.gaming_gpu_exit) {
            if (g_gpu_bound_streak >= g_gpu_bound_need) {
                if (g_gpu_bound_held <= 2) {
                    g_gpu_bound_need = g_gpu_bound_need * 2 > ASB_GPU_BOUND_NEED_MAX ? ASB_GPU_BOUND_NEED_MAX : g_gpu_bound_need * 2;
                    g_gpu_bound_backoffs++;
                } else {
                    g_gpu_bound_need = ASB_GPU_BOUND_TICKS;
                }
                g_gpu_bound_cleared = _gb_now;
            }
            g_gpu_bound_streak = 0;
            g_gpu_bound_held = 0;
        }
    }
    if (g_gpu_bound_streak >= g_gpu_bound_need &&
        !(g_asb_cfg.bat_suppress_gaming && fsm_profile_is_battery)) {
        g_gpu_bound_held++;
        return ASB_STATE_GAMING;
    }

    if (m->gpu.load_pct >= _gpu_gate) {
        if (g_gaming_confirm_streak < 10000) g_gaming_confirm_streak++;
    } else if (m->gpu.load_pct < g_asb_cfg.gaming_gpu_exit) {
        g_gaming_confirm_streak = 0;
    }

if (m->gpu.load_pct >= _gpu_gate) {
        /* bat_suppress_gaming still keeps Battery out of GAMING - but it no longer lands
         * on HEAVY directly (fix214). One tick past the GPU gate is an app launch, a
         * scroll fling or a video compositing spike, not a workload: on a ~48 s tick a
         * single spike held HEAVY - and its looser rails - for a minute at a time, which
         * is the "FSM sits at HEAVY with two light apps open" report. The escalation now
         * passes the same two-tick, CPU-backed gate as every other GPU-led HEAVY below;
         * a real game clears it one tick later and loses nothing. */
        int suppress_gaming = (g_asb_cfg.bat_suppress_gaming && fsm_profile_is_battery);
        /* GPU load alone does not mean a game.
         *
         * Reported: FSM stuck in GAMING while scrolling Instagram, Facebook and Threads.
         * Autoplaying video in a feed drives the GPU past this threshold easily -
         * compositing plus scroll animation plus decode output - and the state that was
         * meant for games unlocked full clocks for a social feed. That is heat and drain
         * paid for nothing, and it fires on the most common thing anyone does with a phone.
         *
         * What separates them is the CPU. A game runs its own simulation, physics and draw
         * calls on the CPU every frame; feed video is decoded by dedicated silicon and
         * leaves the CPU nearly idle. So require both to be busy, not just the GPU.
         *
         * The threshold is deliberately low - this rejects "GPU busy, CPU idle", it does not
         * try to grade how hard the game works. Anything genuinely interactive clears it.
         */
        int cpu_busy_enough = asb_cpu_participates(m, ASB_GAMING_MIN_LOAD1_PER_CORE);
        /* A game must be confirmed by the package, not by GPU load alone.
         *
         * GPU load and a busy CPU describe video playback, map rendering and a heavily
         * animated feed just as well as a game. A capture with no game running shows one
         * GAMING sample at GPU 100% and load 1.3 per core - enough to pass both gates.
         *
         * GAMING carries the loosest rails in the ladder, so a false positive spends power on
         * a workload that never asked for it. The Smart package table already classifies the
         * foreground app; requiring its agreement costs nothing and removes the whole class.
         *
         * Where the hint is unavailable (hint 0) the old behaviour stands: the GPU and CPU
         * gates alone decide, so a device without package detection is no worse off.
         */
        int pkg_agrees = (m->misc.app_hint == 0 || m->misc.app_hint >= ASB_APP_GAMING);
        if (!suppress_gaming &&
            g_gaming_confirm_streak >= g_asb_cfg.gaming_confirm_ticks && cpu_busy_enough &&
            pkg_agrees)
            return ASB_STATE_GAMING;
        /* Above the gaming GPU threshold but the CPU is not participating: this fell
         * through to HEAVY, which is the same mistake one step down. A feed of autoplaying
         * video reaches 60% GPU with the CPU under 1.0, and HEAVY's clocks do nothing for
         * it - the decode is already in hardware. Graded by what the CPU is doing, like
         * every other branch here. */
        if (asb_cpu_participates(m, ASB_HEAVY_GPU_MIN_LOAD1_PER_CORE))
            /* Two consecutive ticks before entering HEAVY.
             *
             * A capture shows 11 HEAVY episodes of which 8 lasted a single tick - roughly 47
             * seconds each - and HEAVY->MODERATE fired 9 times against 5 the other way. The
             * state was being entered on a momentary spike and abandoned immediately, and every
             * round trip costs a full set of rail writes.
             *
             * heavy_min_dwell_s is 8 seconds, far below the tick period, so it cannot filter
             * anything here. A second confirming tick can: sustained load still reaches HEAVY
             * one tick later, while a spike that has already passed never gets there.
             *
             * Leaving HEAVY is deliberately not gated - backing off from a high state must stay
             * immediate, or a finished workload keeps its loose rails. */
            /* fsm_desired_base sees only metrics, so "already in HEAVY" is tracked by the
                     * streak itself: it is reset wherever the ladder leaves HEAVY below. */
                    if ((g_heavy_confirm_streak = _heavy_streak_prev + 1) >= 2) return ASB_STATE_HEAVY;
        return ASB_STATE_MODERATE;
    }

    /* 3-tier load thresholds: battery > balanced > global(performance)
     * Battery uses bat_*, balanced uses balanced_*, performance uses global */
    float heavy_thr = g_asb_cfg.heavy_load_enter;
    float mod_thr   = g_asb_cfg.moderate_load_enter;
    if (fsm_profile_is_battery && g_asb_cfg.bat_heavy_load_enter > 0) {
        heavy_thr = g_asb_cfg.bat_heavy_load_enter;
        mod_thr   = g_asb_cfg.bat_moderate_load_enter > 0
                    ? g_asb_cfg.bat_moderate_load_enter : mod_thr;
    } else if (fsm_profile_is_balanced) {
        if (g_asb_cfg.balanced_heavy_load_enter > 0)
            heavy_thr = g_asb_cfg.balanced_heavy_load_enter;
        if (g_asb_cfg.balanced_moderate_load_enter > 0)
            mod_thr = g_asb_cfg.balanced_moderate_load_enter;
    }
    /* Safety: heavy must be above moderate */
    if (heavy_thr <= mod_thr) heavy_thr = mod_thr + 0.5f;

    /* HEAVY needs more than a busy GPU - same reasoning as the gaming gate above.
     *
     * heavy_gpu_enter is 35%, which video playback clears without effort: the decoder is
     * dedicated silicon and what shows up here is only the compositing of its output. So
     * watching a clip, or scrolling a feed that autoplays them, was landing in HEAVY and
     * being handed HEAVY's clocks - for work the CPU was not doing.
     *
     * MODERATE already carries enough GPU allowance for smooth video and scrolling. What
     * HEAVY adds is CPU headroom, so it should be reached when the CPU is actually the
     * thing under pressure.
     *
     * A busy CPU on its own still qualifies: compiling, unpacking or a heavy web page have
     * no GPU signature at all, and refusing them HEAVY would be the mirror of this bug.
     */
    int gpu_says_heavy = (m->gpu.load_pct >= g_asb_cfg.heavy_gpu_enter);
    int cpu_says_heavy = (m->cpu.load1 >= heavy_thr);
    if (cpu_says_heavy ||
        (gpu_says_heavy && asb_cpu_participates(m, ASB_HEAVY_GPU_MIN_LOAD1_PER_CORE))) {
        if (!ma_valid || m->bat.current_ma >= 150)
            return ASB_STATE_HEAVY;
    }
    /* GPU busy but CPU quiet: video, or an animation. MODERATE, not HEAVY -
     * unless the CPU is at this device's own resting level, in which case the GPU is
     * compositing and LIGHT_IDLE is the honest answer.
     *
     * This returned MODERATE on GPU alone and sat above the quiet-floor gate below, so it
     * decided first and that gate never ran. A v17 capture shows the cost precisely: 124
     * samples were at or under the learned floor and should have been LIGHT_IDLE; 112 of
     * them came out MODERATE here, and LIGHT_IDLE appeared 6 times in 241. The whole
     * mechanism was unreachable on a device whose GPU idles above 35%.
     *
     * Same test as the gate below, applied before this shortcut rather than after it. */
    if (gpu_says_heavy) {
        /* A saturated GPU is not a quiet compositor, even when the CPU is at its learned
         * resting level. Returning LIGHT_IDLE here lowered the very ceiling the renderer
         * needed: the dev63 OP15 report had Telegram at 76.9% late frames in LIGHT_IDLE,
         * mostly GPU-side, against 2.0% in MODERATE. Give the first saturated ticks the
         * MODERATE envelope; the established GPU-bound latch above may still promote a
         * genuinely sustained 3D workload to GAMING, and all thermal exits remain downstream. */
        if (m->gpu.load_valid && m->gpu.load_pct >= ASB_GPU_BOUND_PCT)
            return ASB_STATE_MODERATE;
        float qf_g = asb_ui_quiet_floor(m);
        if (qf_g > 0.0f &&
            m->cpu.load1 < qf_g * (1.0f + (float)ASB_UI_BURST_MARGIN_PCT / 100.0f)) {
            /* The CPU is at its quiet floor BECAUSE the work is a hardware decode being
             * composited - a playing video, not a quiet compositor. See the hold above. */
            if (fsm_media_on_screen(m))
                return ASB_STATE_MODERATE;
            return ASB_STATE_LIGHT_IDLE;
        }
        return ASB_STATE_MODERATE;
    }

    if (m->cpu.load1 >= mod_thr)
        return ASB_STATE_MODERATE;
    /* Battery current is not a CPU-demand signal.
     *
     * The display dominates it: a screen at minimum brightness already draws 250-400 mA,
     * against a 120 mA threshold. So this line read "screen is on" and answered "give the
     * CPU more headroom", which are unrelated statements. Music with the screen on showed
     * 19.9%/h at 63 C with the GPU at 7% - the phone held MODERATE clocks for an hour
     * while the actual work was being done by the audio offload path.
     *
     * Current still tells us something real, just not on its own: high current WITH some
     * CPU activity is a genuinely busy phone, while high current with an idle CPU is a lit
     * screen. Keep it as corroboration, drop it as a trigger.
     */
    /* Corroborate against THIS device's quiet level, not a fixed 0.5.
     *
     * The pair was meant to separate "busy phone" from "lit screen", but both halves are
     * satisfied by an idle phone with the display on: 120 mA is what a panel costs, and
     * load1 >= 0.5 is background noise on Android. A capture bears it out - 128 of 133
     * screen-on samples cleared the bar, MODERATE held 85% of screen time and LIGHT_IDLE
     * 2%, on a phone being used for reading and messaging. Smart never got to relax.
     *
     * asb_ui_quiet_floor is the load this device actually idles at with the screen on,
     * learned per device; the same margin is already used for the GPU branch above. Above
     * that floor there is real work; below it there is a lit screen. The current bar moves
     * to 250 mA for the same reason - 120 mA does not distinguish anything.
     *
     * Falls back to the old constant where no floor has been learned yet. */
    {
        /* Near the profile's own MODERATE threshold, not near idle.
         *
         * The corroboration is meant for work that load1 under-reports - audio offload,
         * for instance - so it should fire just BELOW the real threshold, not anywhere
         * above idle. Measured against a capture of reading and messaging, where the
         * honest threshold (14.0) was reached in 7% of screen-on samples:
         *
         *   current >= 120 and load >= 0.5   96% of samples  (what shipped)
         *   current >= 250 and load >= floor 52%
         *   current >= 250 and load >= 60%   30%             (this)
         *
         * Tying it to mod_thr also travels: a device with a different threshold gets a
         * proportional bar instead of one derived from an unrelated idle floor. */
        if (ma_valid && m->bat.current_ma >= 250 &&
            m->cpu.load1 >= asb_current_corroboration_bar(mod_thr, asb_ui_quiet_floor(m)))
            return ASB_STATE_MODERATE;
    }
    /*
     * UI-burst escalation: GPU > 12% with screen on = active UI work (scrolling shelf, app
     * menu, transitions).
     *
     * GPU load alone is not that work, and this is the third place that had to learn it -
     * after the GAMING and HEAVY entries in V63. Compositing the status bar, decoding an
     * album cover and running a progress animation together push past 12% with nobody
     * touching the phone. A capture shows it plainly: audio_spk_scr phases sitting at
     * 13-19% GPU while music plays, each one held at MODERATE (ladder 0.45) instead of
     * LIGHT_IDLE (0.15) for the whole listening session.
     *
     * Requiring some CPU alongside it keeps every real case - a scroll, a menu, a
     * transition all move the run queue - and drops the one where the screen is simply on.
     */
    if (m->misc.screen_on && m->gpu.load_pct >= 12) {
        float qf = asb_ui_quiet_floor(m);
        /* Above the learned floor by a clear margin means the run queue really moved:
           a scroll, a menu, a transition. Within the margin the GPU is busy on its own
           and the CPU is only compositing, which is what LIGHT_IDLE is for. */
        if (qf < 0.0f ||
            m->cpu.load1 >= qf * (1.0f + (float)ASB_UI_BURST_MARGIN_PCT / 100.0f))
            return ASB_STATE_MODERATE;
    }

    /*
     * Battery profile + screen on: skip LIGHT_IDLE entirely.
     * Deploy logs showed vendor PowerHAL clamps GPU max_pwrlevel to 17 (160MHz) ONLY when
     * state=LIGHT_IDLE on battery — this caused unlock→shelf scroll stutter for the 1-2
     * seconds before UI-burst escalation kicked in.
     * fix240: the 160 MHz step was never the vendor's - it is ASB's own LIGHT_IDLE GPU
     * ceiling on Battery (bat_light_idle_gpu=10). See the touch floor below.
     */
    /* Time-bounded, not permanent.
     *
     * The stutter this fixes is real - the vendor PowerHAL drops GPU max_pwrlevel to
     * 160 MHz in LIGHT_IDLE on battery, so the first scroll after unlock jerks. But the
     * cure was "battery profile never idles while the screen is on", which means reading a
     * static page, or a paused video, or a form you are thinking about, all sat at
     * MODERATE for as long as the screen stayed lit. On the profile whose entire purpose
     * is spending less.
     *
     * The problem lasts a second or two after the screen comes on; the fix now lasts the
     * same. After that, a genuinely idle screen is allowed to be idle, and UI-burst above
     * still catches any real scrolling within one tick.
     */
    if (fsm_profile_is_battery && m->misc.screen_on) {
        if (g_screen_on_since > 0 &&
            (time(NULL) - g_screen_on_since) <= ASB_BAT_SCREENON_GRACE_S)
            return ASB_STATE_MODERATE;
    }

    /* A finger on the glass is interaction (fix117).
     *
     * Everything above decides from load and GPU sampled every 2-6 s, and light idle is
     * left only after two ticks agree - so the first seconds of a scroll that starts from
     * a calm screen ran on light-idle ceilings: up to 6 s to notice on the calm cadence,
     * and the pin escalation below wants a second pinned tick on top. An OP15 day counted
     * 51 such escalations. While the panel reports touches (and 3 s after the last one) the
     * floor is MODERATE; the governor also answers the first touch with an immediate tick.
     *
     * fix240: Battery too. It was left out on the reasoning that its CPU ceilings are the
     * shell's static caps, so the state would not change a scroll. The GPU ceiling is not
     * static: in Battery LIGHT_IDLE the governor itself writes bat_light_idle_gpu (10 % of
     * the GPU maximum - the lowest pwrlevel, 160 MHz on SM8850), the "vendor clamp to 17"
     * the grace above was written against. A launcher page swipe, the shade, the app drawer
     * and every open/close animation that started from a calm screen were drawn at that
     * step until a later tick left light idle - the first seconds of stutter on an OP15 on
     * ColorOS 17. While a finger is on the glass Battery now draws at its own MODERATE
     * envelope (GPU ceiling ~42 %, still under every other profile); quiet reading returns
     * to light idle through Battery's usual down window once the touches stop. */
    if (m->misc.screen_on && !m->misc.camera_active &&
        g_touch_last_ts > 0 && time(NULL) - g_touch_last_ts <= ASB_TOUCH_RECENT_S)
        return ASB_STATE_MODERATE;

    /* The light-idle ceiling is binding: the main cores sit at it while the screen is on.
     *
     * load1 is a one-minute average and on an OP15 it idles near 7 of the 14 MODERATE needs,
     * so ordinary interaction - scrolling a feed with music playing - stays LIGHT_IDLE. An
     * OP15 day shows what that costs: in 323 screen-on LIGHT_IDLE samples the six main cores
     * ran AT their 1440 MHz ceiling in 169 (52%), i.e. the scheduler wanted more and every
     * touch boost was clipped. That is the "a bit laggy in Smart" feeling, and work held
     * at a ceiling also takes longer to finish.
     *
     * The live clock against the live limit is the direct signal. Two consecutive pinned
     * ticks ask for MODERATE; the request then holds while the cores still run at or above
     * the light-idle ceiling they were pinned at (MODERATE's higher ceiling means they no
     * longer touch it, so "still needs more than light idle gives" is the right test), and
     * for ASB_LI_PIN_HOLD_S after that, so the state does not bounce. Battery keeps its
     * light idle; the camera and GAMING paths are elsewhere. */
    if (m->misc.screen_on && !fsm_profile_is_battery && !m->misc.camera_active) {
        static int    _li_pin_streak = 0;
        static int    _li_pin_cap = 0;        /* ceiling (MHz) the watched cores were pinned at */
        static int    _li_pin_slot = -1;      /* which slot that was */
        static time_t _li_pin_until = 0;
        time_t _now = time(NULL);
        /* The wall clock was set back: the hold is no longer than its own length. */
        if (_li_pin_until > _now + ASB_LI_PIN_HOLD_S) _li_pin_until = _now + ASB_LI_PIN_HOLD_S;
        /* Which cores carry the UI (fix109).
         *
         * Slot 0 is right on a 2-cluster part (OP13/OP15/Ace 5 Pro: six main cores). On a
         * 3/4-cluster part (OP12, 13R, Ace 3/5: SM8650 0/2/5/7) slot 0 is the pair of A520
         * efficiency cores, where UI threads do not run - the 13R capture (2798) has the
         * PRIME core at its light-idle ceiling in 85% of screen-on LIGHT_IDLE samples while
         * the little pair was pinned in 36%, so this escalation was watching the wrong cores
         * on every 4-cluster OnePlus. There it watches the mid cluster and the prime. */
        int _multi = (g_cpu_policy_ids[2] >= 0 && g_cpu_policy_ids[1] >= 0);
        int _cand[2] = { _multi ? 1 : 0, _multi ? 2 : -1 };
        int _sl = -1;
        for (int _k = 0; _k < 2 && _sl < 0; _k++) {
            int _c = _cand[_k];
            if (_c < 0) continue;
            int _cc = m->cpu.cur_freq[_c], _cm = m->cpu.max_freq[_c];
            if (_cm > 0 && _cc > 0 && _cc * 100 >= _cm * 98) _sl = _c;
        }
        int _max = (_sl >= 0) ? m->cpu.max_freq[_sl] : 0;
        int _pinned = (_sl >= 0) && (_li_pin_slot < 0 || _li_pin_slot == _sl);
        int _wcur = (_li_pin_slot >= 0) ? m->cpu.cur_freq[_li_pin_slot] : 0;
        int _need_more = (_li_pin_cap > 0 && _wcur * 100 >= _li_pin_cap * 98);
        if (_pinned && (_li_pin_cap == 0 || _max <= _li_pin_cap)) {
            if (++_li_pin_streak >= 2) {
                _li_pin_cap = _max;
                _li_pin_slot = _sl;
                _li_pin_until = _now + ASB_LI_PIN_HOLD_S;
            }
        } else {
            _li_pin_streak = 0;
        }
        if (_li_pin_until > 0 && _need_more) _li_pin_until = _now + ASB_LI_PIN_HOLD_S;
        if (_li_pin_until > 0 && _now < _li_pin_until) {
            g_li_pin_escalations += (_li_pin_streak == 2);
            return ASB_STATE_MODERATE;
        }
        if (_li_pin_until > 0 && _now >= _li_pin_until) { _li_pin_until = 0; _li_pin_cap = 0; _li_pin_slot = -1; }
    }

    /* Everything above read this tick as a lit idle screen. A playing video reads exactly
     * that way - quiet CPU, no touch - while the app still draws every frame; it gets the
     * MODERATE envelope (see fsm_media_on_screen above the function). */
    if (fsm_media_on_screen(m))
        return ASB_STATE_MODERATE;

    return ASB_STATE_LIGHT_IDLE;
}

/*
 * Camera floor.
 * Holding at HEAVY for as long as the pipeline streams is the difference between a smooth 4K60
 * capture and a dropped-frame one; it never lowers a state, so GAMING and SUSTAINED are
 * untouched, and the thermal guards downstream still apply normally.
 */
/*
 * Camera hold is BOUNDED - by time and by temperature.
 *
 * Forcing HEAVY while the camera streams stops a dropped frame in a burst or in 4K60
 * recording. Those last seconds to a few minutes. A video call streams the camera exactly
 * the same way for forty minutes, and the hold had no limit at all: it pinned interactive
 * caps, full sensor polling and the anti-clamp for the whole call. A OnePlus 13 owner
 * reported the phone getting hot on video calls, which is this and nothing else.
 *
 * Past a couple of minutes the situation is no longer a burst - it is a sustained session,
 * and sustained sessions are what the thermal path exists to manage. Holding interactive
 * caps through one does not prevent dropped frames either: the vendor thermal engine
 * throttles anyway, and ASB re-raising its limits is the write war seen in the field logs.
 *
 * Two releases, whichever comes first:
 *   - camera_hold_max_s of continuous streaming (0 = keep the old unbounded behaviour)
 *   - the CPU reaching the profile's own throttle point, where holding is counter-productive
 *
 * Released only means "stop FORCING heavy". Real load still raises the state on its own,
 * so a recording that genuinely needs the clocks keeps them.
 */
/* Separate flag rather than a 0 sentinel: 0 is a legitimate timestamp at boot, and using
 * it to mean "not started" restarts the clock on the next tick instead - which quietly
 * extends the hold past its limit. Caught by a unit test, not on a device. */
static long cam_hold_start = 0;
static int  cam_hold_running = 0;

static asb_state_t fsm_desired(const asb_metrics_t *m) {
    asb_state_t s = fsm_desired_base(m);
    /* The clock is the camera session's: it starts with the stream and stops with it or with
     * the screen. It used to be cleared on every tick the base state was already HEAVY, so a
     * call whose own load touched HEAVY now and then was handed a new camera_hold_max_s each
     * time and the limit never came. */
    int cam_on = g_asb_cfg.camera_hold_enable && m->misc.camera_active && m->misc.screen_on;
    if (!cam_on) cam_hold_running = 0;   /* not streaming: the next session starts its own clock */
    else if (!cam_hold_running) { cam_hold_start = (long)m->ts.tv_sec; cam_hold_running = 1; }
    if (cam_on && s < ASB_STATE_HEAVY) {

        long now_s = (long)m->ts.tv_sec;

        int hold_ok = 1;
        int max_s = g_asb_cfg.camera_hold_max_s;
        if (max_s > 0 && (now_s - cam_hold_start) >= max_s)
            hold_ok = 0;

        int trip = asb_config_profile_sustained_temp_enter(&g_asb_cfg, 1);
        if (trip > 0 && m->therm.cpu_max_c >= trip)
            hold_ok = 0;

        if (hold_ok) s = ASB_STATE_HEAVY;
    }
    return s;
}
/* A camera app has come in front of another one inside the same camera session: the guard
 * starts over there (writer_camera_guard), and so does this clock - without it a recording
 * right after a video call got its ceilings back and not the state. The temperature
 * release above is untouched. */
static void asb_cam_hold_restart(void) { cam_hold_running = 0; }

/* SUSTAINED that keeps coming back stays longer each time (fix181).
 *
 * CPH2691 capture 8952, messaging on mobile data with the battery at 38-40 C: eight entries
 * into SUSTAINED in 22 minutes, each left after 20-153 s (median under 40) and re-entered
 * 16-302 s later. The die - the sensor the exit reads - drops under the exit mark within
 * half a minute of the lower ceilings, while skin (38-42 C) and battery stayed hot; back on
 * MODERATE ceilings the die climbs again and the trend path re-enters. A limit cycle: the
 * body never got the cooling the state exists for, and every turn rewrote every cap.
 *
 * Re-entered within five minutes of leaving, the minimum dwell doubles - 24, 48, 96, then
 * 180 s at most - and resets once five minutes pass without SUSTAINED. A single entry is
 * held exactly as before; screen off and a die above the entry point still release at once. */
#define ASB_SUS_REPEAT_WINDOW_S 300
#define ASB_SUS_DWELL_MAX_S     180
static int asb_sustained_dwell_s(int base, int repeat) {
    if (base <= 0 || repeat <= 0) return base;
    long d = base;
    for (int i = 0; i < repeat && d < ASB_SUS_DWELL_MAX_S; i++) d *= 2;
    return (int)(d > ASB_SUS_DWELL_MAX_S ? ASB_SUS_DWELL_MAX_S : d);
}

/* Arms the SUSTAINED cooldowns and counts quick re-entries, after every transition of the
 * tick has happened - the forced screen-on/off moves included. */
static void fsm_sustained_edges(asb_fsm_t *fsm, time_t now) {
    if (!fsm->state_changed || fsm->prev_state == fsm->state) return;
    if (fsm->prev_state == ASB_STATE_SUSTAINED) {
        fsm->sus_last_exit = now;
        if (g_asb_cfg.gaming_retry_cooldown_s > 0)
            fsm->gaming_retry_until = now + g_asb_cfg.gaming_retry_cooldown_s;
        if (g_asb_cfg.sustained_reentry_cooldown_s > 0) {
            int cd = g_asb_cfg.sustained_reentry_cooldown_s;
            if (fsm->clamp_hold) cd *= 2;
            else if (fsm->recovery_cautious_until > 0 && now < fsm->recovery_cautious_until)
                cd = (int)(cd * 1.5f);
            fsm->sustained_reentry_until = now + cd;
        }
    } else if (fsm->state == ASB_STATE_SUSTAINED) {
        if (fsm->sus_last_exit > 0 && now - fsm->sus_last_exit < ASB_SUS_REPEAT_WINDOW_S) {
            if (fsm->sus_repeat < 3) fsm->sus_repeat++;
        } else {
            fsm->sus_repeat = 0;
        }
    }
}

/* Smart V7 (V66), Performance: the trip point looks two minutes ahead.
 *
 * Smart's lean already projects the die's slope; Performance had only the measured reading,
 * so on a phone heating fast it reached SUSTAINED at the trip point and then spent the session
 * climbing down, or met the vendor's own, harsher throttle first. Here the die's slope over
 * 30 s windows (halved into the last value, as Smart does) projects the reading two minutes
 * on; at 1.5 C/min or faster, and within six degrees of the trip point, the trip point moves
 * down by the projected rise, at most four degrees, the same lead a known-hot app gets. The
 * two leads do not add up. The two-tick debounce, the HEAVY-or-above condition and the exit
 * temperature are unchanged, and a phone that is not heating fast is untouched. */
#define ASB_PERF_PROJ_WINDOW_S   30
#define ASB_PERF_PROJ_STALE_S    180
#define ASB_PERF_PROJ_MIN_SLOPE  1500
#define ASB_PERF_PROJ_NEAR_C     6
#define ASB_PERF_PROJ_MAX_LEAD_C 4
static int g_perf_proj_prev_c = 0;
static time_t g_perf_proj_prev_ts = 0;
static int g_perf_proj_slope = 0;
static int g_perf_proj_lead_c = 0;
static unsigned long g_perf_proj_early_ticks = 0;
static int asb_perf_thermal_lead(int cpu_c, int enter_c, time_t now) {
    if (cpu_c <= 0 || enter_c <= 0) { g_perf_proj_prev_ts = 0; g_perf_proj_slope = 0; return 0; }
    if (g_perf_proj_prev_ts == 0 || now < g_perf_proj_prev_ts ||
        (long)(now - g_perf_proj_prev_ts) > ASB_PERF_PROJ_STALE_S) {
        g_perf_proj_prev_c = cpu_c; g_perf_proj_prev_ts = now; g_perf_proj_slope = 0;
        return 0;
    }
    long dt = (long)(now - g_perf_proj_prev_ts);
    if (dt >= ASB_PERF_PROJ_WINDOW_S) {
        long raw = ((long)(cpu_c - g_perf_proj_prev_c) * 60000L) / dt;
        if (raw > 60000L) raw = 60000L;
        if (raw < -60000L) raw = -60000L;
        g_perf_proj_slope = (g_perf_proj_slope + (int)raw) / 2;
        g_perf_proj_prev_c = cpu_c; g_perf_proj_prev_ts = now;
    }
    if (g_perf_proj_slope < ASB_PERF_PROJ_MIN_SLOPE || cpu_c < enter_c - ASB_PERF_PROJ_NEAR_C) return 0;
    int lead = (g_perf_proj_slope * 2) / 1000;
    if (lead > ASB_PERF_PROJ_MAX_LEAD_C) lead = ASB_PERF_PROJ_MAX_LEAD_C;
    return lead > 0 ? lead : 0;
}

/* The idle GPU trim lowers the GPU ceiling, which by itself raises the load percentage of the
 * same work. With a single 12 % threshold a light animation sitting near it could flip the trim
 * off (load 12-13 % at the trimmed ceiling), then back on once the full ceiling brought the load
 * under 12 %, every poll. Once a poll has seen 12 %, the work counts as interactive until the
 * load falls below 9 % or 10 s pass without another 12 % poll. */
#define ASB_GPU_TRIM_BUSY_PCT     12
#define ASB_GPU_TRIM_RELEASE_PCT   9
#define ASB_GPU_TRIM_HOLD_S       10
static time_t g_gpu_trim_busy_ts = 0;

static int asb_gpu_idle_trim_interactive(const asb_metrics_t *m) {
    if (!m->misc.screen_on || m->misc.camera_active) return 0;
    time_t now = time(NULL);
    if (m->gpu.load_pct >= ASB_GPU_TRIM_BUSY_PCT) { g_gpu_trim_busy_ts = now; return 1; }
    if (g_gpu_trim_busy_ts > 0 && m->gpu.load_pct >= ASB_GPU_TRIM_RELEASE_PCT &&
        now - g_gpu_trim_busy_ts <= ASB_GPU_TRIM_HOLD_S) return 1;
    return g_touch_last_ts > 0 && now - g_touch_last_ts <= ASB_TOUCH_RECENT_S;
}

/* Performance waits for its own skin line before the skin gate counts as throttling (test38).
 *
 * With the skin gate on, metrics sets therm.throttling from the skin alone (thermal_skin_c, 47)
 * or the junction guard, in every profile. In Performance that one flag meant SUSTAINED (die
 * over the 42 C exit) and the 18 % thermal overlay everywhere else - at a skin temperature a
 * benchmark reaches in minutes while the vendor thermal engine is still idle. Between 47 C and
 * the Performance line (asb_config_profile_skin_line_c, 50) a skin-only flag is not taken as
 * throttling in Performance with the screen on. The junction guard, a die over
 * thermal_throttle_temp without a usable skin sensor, the vendor's hard clamp, the screen-off
 * path and every other profile are exactly as before. */
static int fsm_perf_skin_deferred(int profile_idx, const asb_metrics_t *m) {
    if (profile_idx != PROFILE_PERFORMANCE || !m || !m->therm.throttling) return 0;
    /* Screen off nothing is waiting on the speed: the 47 C line stays (battery first). */
    if (!m->misc.screen_on) return 0;
    if (asb_therm_skin_engage(&g_asb_cfg, m->therm.cpu_max_c, m->therm.skin_temp_c) != 1) return 0;
    if (m->therm.cpu_max_c >= g_asb_cfg.thermal_junction_hard_c) return 0;
    return m->therm.skin_temp_c < asb_config_profile_skin_line_c(&g_asb_cfg, profile_idx);
}

/* A fast trend on a cool body is a burst, not heat (fix160).
 *
 * The trend sums the last rises of the hottest CPU sensor, and that hotspot follows load, not
 * the phone: an app launch, a camera start or a feed full of video lifts it past the warm mark
 * in a couple of ticks and lets it fall just as fast. Trims taken on it cut the CPU and GPU
 * ceilings by a third exactly while the burst wanted them. The trend exists to get ahead of
 * heat the user will feel, so it also needs the skin in the same pre-lean band the light
 * headroom stage uses: within 8 C of thermal_skin_c. A die that really runs away is still
 * caught by the own-temperature entry, the hot guard, the junction guard and the headroom
 * stages, none of which read this. No usable skin keeps the trend-only behaviour.
 *
 * A winter phone is a usable skin too: 0 is what an unread zone gives, anything from 5 C up
 * is a real, cold body.
 *
 * Asked by the thermal budget (asb_governor.c) and by the trend entry into SUSTAINED below. */
static int asb_trend_body_cool(int temp_valid, int skin_c, int skin_limit_c) {
    if (!temp_valid || skin_c < 5 || skin_c >= 70 || skin_limit_c <= 0) return 0;
    return skin_c < skin_limit_c - 8;
}
static unsigned long g_sus_trend_held_cool = 0;   /* SUSTAINED entries it held back, in ticks */

/* Where the trend may enter SUSTAINED: up to five degrees early, never within three of the
 * mark that releases it (ASB_GAME_SUS_HYST_C, the same band a game leaves by). With the known-hot
 * lead, or on a model whose whole band is shifted, enter - 5 lands on the exit mark or under
 * it, and the state was entered and left again every half minute at the same temperature. */
static int asb_trend_enter_c(int enter_c, int exit_c) {
    int t = enter_c - 5;
    if (t < exit_c + ASB_GAME_SUS_HYST_C) t = exit_c + ASB_GAME_SUS_HYST_C;
    return t > enter_c ? enter_c : t;
}

/* A slow climb is still a climb - and it ends when the die stops climbing.
 *
 * The trend sums three consecutive deltas, so it only sees heat that arrives fast: 1 C per
 * tick sums to 3 and never reaches the threshold of 6, however long it continues. A capture
 * shows the cost - 62 upward steps across an evening, 45 C to 63 C, with the trend never
 * firing on the climb itself.
 *
 * Second view: how far the die has risen since this warm stretch began. Once the phone is
 * warm at all, a 6 C net rise counts the same as a fast one - it is heading somewhere hot
 * either way, and reacting at 55 on the way up costs far less than reacting at 63 on arrival.
 *
 * Without an end the rule stayed on for as long as the phone was warm: the anchor went back
 * only at 45 C, so a die that had risen to 56 C and then sat there read as a rising trend for
 * hours, and SUSTAINED was entered on it again after every exit. So the rise counts only while
 * the die still makes new highs (one in the last ASB_CLIMB_STALL_S) and is not falling back
 * from its peak. When the highs stop, the anchor moves to the highest reading of the stalled
 * stretch - not to the current one, which in the dip of an uneven load would turn the return
 * to the same plateau into a new climb. A plateau that is too hot in itself is the
 * own-temperature entry's to catch.
 *
 * The anchor resets whenever the phone is genuinely cool, so an ordinary warm-up from cold
 * does not carry a stale baseline into the next session. now_s is boottime; 0 (no clock)
 * leaves the climb without an end, as it was. */
#define ASB_CLIMB_STALL_S  45
#define ASB_CLIMB_FALL_C    3
static int asb_slow_climb_trend(int die_c, long now_s, int trend,
                                int *anchor, int *peak, long *peak_s, int *lull) {
    if (die_c <= 0) return trend;
    if (die_c <= 45 || *anchor <= 0) {
        *anchor = *peak = die_c;
        *peak_s = now_s;
        *lull = 0;
        return trend;
    }
    if (die_c > *peak) {
        *peak = die_c;
        *peak_s = now_s;
        *lull = 0;
    } else {
        if (die_c > *lull) *lull = die_c;
        if (now_s - *peak_s >= ASB_CLIMB_STALL_S) {
            *anchor = *peak = *lull;
            *peak_s = now_s;
            *lull = 0;
        }
    }
    if (die_c >= 50 && die_c - *anchor >= 6 && die_c > *peak - ASB_CLIMB_FALL_C && trend < 6)
        return 6;
    return trend;
}

/* A Smart refresh recomputes the caps from the raw rail between two fsm_update() passes. While
 * the phone is throttled it may lower what fsm_update() just decided, never raise it: the hot
 * ceiling memory and its step live there, and without this every refresh wrote the full
 * SUSTAINED rail to a hot phone for one pass. */
static void fsm_hot_refresh_clamp(const asb_fsm_t *fsm, asb_profile_caps_t *caps) {
    if (!fsm->thermal_cap) return;
    for (int i = 0; i < 3; i++) {
        int held = fsm->current_caps.cpu_max[i];
        if (held > 0 && caps->cpu_max[i] > held) caps->cpu_max[i] = held;
    }
    if (fsm->current_caps.gpu_max_pct > 0 && caps->gpu_max_pct > fsm->current_caps.gpu_max_pct)
        caps->gpu_max_pct = fsm->current_caps.gpu_max_pct;
}

static int fsm_update(asb_fsm_t *fsm, const asb_metrics_t *m) {
    fsm->state_changed = 0;
    fsm->caps_changed  = 0;
    fsm->prev_state    = fsm->state;

    /* Screen off is not the same as idle.
     *
     * This forced DEEP_IDLE the moment the screen went off, whatever the phone was doing.
     * A capture of Bluetooth playback with the screen off shows the cost: the state reads
     * DEEP_IDLE while load1 sits at 18.9, 13.9, 13.2 - real work, running on the deepest
     * rails the module has. Capping work that has to happen anyway does not save energy,
     * it stretches it: the phase drew 165 mA against 59 for actual sleep, and stayed awake
     * 99.8% of its 35 minutes because the work never got to finish.
     *
     * With genuine load the state settles at LIGHT_IDLE instead - still far below anything
     * screen-on, but high enough to let a decode finish and the core go quiet. An idle
     * phone is unaffected: load below the threshold still goes straight to DEEP_IDLE.
     */
    /* Sustained load, not a single tick - and not the module's own footprint.
     *
     * The rule was "screen off and load1 >= 8 means real work is running". True for a
     * decode or a sync, false for the module's own housekeeping: the 15-minute maintenance
     * pass runs about two dozen dumpsys, pm list and appops calls, which is easily enough
     * to push load1 past 8 for a tick or two. The FSM then read its own noise as user work
     * and promoted the phone out of DEEP_IDLE - so the polling raised the caps, the higher
     * caps cost current, and the next pass measured a busier phone. A feedback loop with
     * the module on both ends of it.
     *
     * Three consecutive ticks required. A real background job easily holds load for a
     * minute; a burst of shell commands does not. The counter resets the moment load falls
     * back, so nothing accumulates across unrelated wakeups.
     */
    /* And the CPU has to have been awake for it. loadavg alone stayed above 8 all night on
     * a suspended OnePlus 15 (40-112, uninterruptible waiters and a value frozen across
     * suspend), which held LIGHT_IDLE for hours. Real screen-off work - a decode, a sync -
     * keeps the CPU up; a phone that slept through most of the tick did no such work.
     * Unknown (-1, first tick) keeps the old load-only rule. */
    static int _off_busy_streak = 0;
    int _awake_ok = (m->cpu.awake_tick_pct < 0 || m->cpu.awake_tick_pct >= 50);
    if (m->cpu.load1 >= 8.0f && _awake_ok) {
        if (_off_busy_streak < 3) _off_busy_streak++;
    } else {
        _off_busy_streak = 0;
    }
    int _off_busy = (_off_busy_streak >= 3);
    if (!m->misc.screen_on && _off_busy && fsm->state != ASB_STATE_LIGHT_IDLE &&
        fsm->state != ASB_STATE_MODERATE) {
        fsm->state   = ASB_STATE_LIGHT_IDLE;
        fsm->pending = ASB_STATE_LIGHT_IDLE;
        fsm->pending_ticks = 0;
        fsm->state_changed = 1;
        g_gaming_confirm_streak = 0;
    }
    else if (!m->misc.screen_on && !_off_busy && fsm->state != ASB_STATE_DEEP_IDLE) {
        fsm->state   = ASB_STATE_DEEP_IDLE;
        fsm->pending = ASB_STATE_DEEP_IDLE;
        fsm->pending_ticks = 0;
        fsm->state_changed = 1;
        g_gaming_confirm_streak = 0;
    }
    else if (m->misc.screen_on && fsm->state == ASB_STATE_DEEP_IDLE) {
        fsm->state   = ASB_STATE_MODERATE;
        fsm->pending = ASB_STATE_MODERATE;
        fsm->pending_ticks = 0;
        fsm->state_changed = 1;
    }
    /* The first touch after a calm spell lifts light idle now, not after the usual two
     * confirming ticks (fix117). Leaving MODERATE again goes through the normal down window.
     * fix240: on Battery as well - see the touch floor in fsm_desired_base. */
    else if (m->misc.screen_on && g_touch_kick && fsm->state == ASB_STATE_LIGHT_IDLE &&
             !m->misc.camera_active) {
        fsm->state   = ASB_STATE_MODERATE;
        fsm->pending = ASB_STATE_MODERATE;
        fsm->pending_ticks = 0;
        fsm->state_changed = 1;
        g_touch_lifts++;
    }
    else {
        asb_state_t desired = fsm_desired(m);

        /*
         * comfort-first battery brain -- when battery + screen on + device warm, prevent
         * pushing into SUSTAINED/GAMING heat targets.
         */
        if (fsm_profile_is_battery && m->misc.screen_on &&
            m->therm.cpu_max_c >= g_asb_cfg.bat_comfort_temp && desired > ASB_STATE_HEAVY) {
            /* log first time this fires per minute for visibility */
            static time_t g_last_comfort_log = 0;
            time_t _now = time(NULL);
            if (_now - g_last_comfort_log >= 60 && g_asb_cfg.log_level >= 1) {
                FILE *tef = fopen("/dev/.asb/thermal_events", "a");
                if (tef) {
                    fprintf(tef, "ts=%ld event=bat_comfort_cap temp=%d threshold=%d "
                                 "desired_was=%s capped_to=HEAVY\n",
                            (long)_now, m->therm.cpu_max_c, g_asb_cfg.bat_comfort_temp,
                            asb_state_names[desired]);
                    fclose(tef);
                }
                g_last_comfort_log = _now;
            }
            desired = ASB_STATE_HEAVY;
        }

        if (desired != fsm->pending) {
            fsm->pending       = desired;
            fsm->pending_ticks = 0;
        } else {
            fsm->pending_ticks++;
        }

        int thermal_to_sustained = 0;
        int gap_to_sustained = 0;
        int sustained_temp_enter = asb_config_profile_sustained_temp_enter(&g_asb_cfg, fsm->profile_idx);

        /* Anticipate a known-hot app instead of waiting for the heat.
         *
         * The module already records which apps make this phone hot - appheat has been
         * feeding the learner's battery lean for releases. The thermal path never used it:
         * SUSTAINED engaged strictly on temperature, so the governor always arrived after
         * the phone was already at the trip point and then spent the session climbing back
         * down. That is the whole shape of "heats up fast, cools down slowly".
         *
         * For an app this device has repeatedly run hot on, the trip point moves down by
         * four degrees. Nothing else changes: same state, same rails, same exit condition -
         * it simply starts sooner, while there is still thermal headroom to spend. An app
         * with no history is untouched, so a phone that has learnt nothing behaves exactly
         * as before.
         *
         * Four degrees is deliberately small. The point is to be early, not to be strict:
         * a large shift would make a known-hot app feel slower than an unknown one, which
         * users would notice long before they noticed the temperature.
         */
        int _heat_lead = (g_asb_appheat_hot && sustained_temp_enter > 48) ? 4 : 0;
        g_perf_proj_lead_c = 0;
        if (fsm->profile_idx == PROFILE_PERFORMANCE) {
            int _pl = asb_perf_thermal_lead(m->therm.cpu_max_c, sustained_temp_enter, time(NULL));
            if (_pl > _heat_lead && sustained_temp_enter > 48) {
                g_perf_proj_lead_c = _pl;
                if (m->therm.cpu_max_c >= sustained_temp_enter - _pl && m->therm.cpu_max_c < sustained_temp_enter)
                    g_perf_proj_early_ticks++;
                _heat_lead = _pl;
            }
        }
        sustained_temp_enter -= _heat_lead;

        int sustained_temp_exit = asb_config_profile_sustained_temp_exit(&g_asb_cfg, fsm->profile_idx);
        int perf_hot_guard_temp = asb_config_profile_hot_guard_temp(&g_asb_cfg, fsm->profile_idx);
        int perf_hot_guard_tick_req = asb_config_profile_hot_guard_ticks(&g_asb_cfg, fsm->profile_idx);

        int sustained_reentry_blocked = (fsm->sustained_reentry_until > 0 &&
                                         time(NULL) < fsm->sustained_reentry_until);
        int thermal_floor = (fsm->profile_idx == PROFILE_PERFORMANCE) ? sustained_temp_exit : 40;

        /* throttle signal = real thermal OR hard vendor clamp.
         * soft_clamp (headroom < 70%) is advisory only -- reduces aggression
         * but does NOT trigger sustained entry. */
        int throttle_signal = (m->therm.throttling && !fsm_perf_skin_deferred(fsm->profile_idx, m)) ||
                              m->therm.hard_clamp;

        /* Our own threshold is a trigger, not just a filter.
         *
         * sustained_temp_enter was only ever consulted to qualify a signal the VENDOR
         * raised - so if the vendor HAL stayed quiet, ASB never entered SUSTAINED no
         * matter how hot the SoC got. A day capture with the slider at 60 C shows peaks of
         * 69 C and throttle=0 in every phase: the setting the user reached for, named
         * "Throttling Temperature", never once did what its name says.
         *
         * Vendor thresholds sit well above ours by design - they protect the silicon, not
         * the person holding it. Waiting for them makes this control decorative.
         *
         * Debounced by two consecutive ticks: a single sample above the line is as likely
         * to be one core spiking as the phone genuinely running hot, and entering
         * SUSTAINED on noise costs performance for no thermal reason. Only for a state
         * that would otherwise be HEAVY or above - throttling an idle phone because a
         * sensor read high once helps nobody.
         */
        /* The two ticks have to be two readings of the same heat. The count used to go back only
         * under the exit mark, so one spike and another one minutes later, with the die well
         * under the threshold in between, made a pair; now a reading three degrees under the
         * threshold starts over (a die wavering right at it still counts). And a pass that did
         * not read the zones again - some skip them, some follow another within the second -
         * holds the first reading, not a second one: the read time tells them apart. */
        if (sustained_temp_enter > 0 && m->therm.cpu_max_c >= sustained_temp_enter
            && desired >= ASB_STATE_HEAVY) {
            if (fsm->own_temp_ticks == 0 || g_last_thermal_read_ts == 0 ||
                g_last_thermal_read_ts != fsm->own_temp_read_ts)
                fsm->own_temp_ticks++;
            fsm->own_temp_read_ts = g_last_thermal_read_ts;
            if (fsm->own_temp_ticks >= 2) throttle_signal = 1;
        } else if (m->therm.cpu_max_c < sustained_temp_exit ||
                   m->therm.cpu_max_c <= sustained_temp_enter - 3) {
            fsm->own_temp_ticks = 0;
        }

        /* track consecutive throttle ticks for debounce */
        if (throttle_signal) {
            fsm->throttle_cap_ticks++;
        } else {
            fsm->throttle_cap_ticks = 0;
        }
        int throttle_confirmed = throttle_signal;
        /* performance requires 2+ consecutive throttle ticks OR temp already high */
        if (fsm->profile_idx == PROFILE_PERFORMANCE && throttle_confirmed) {
            if (fsm->throttle_cap_ticks < 2 && m->therm.cpu_max_c < sustained_temp_enter)
                throttle_confirmed = 0;
        }
        /* balanced requires 2+ ticks when entry is from hard_clamp only (not real thermal).
         * Also raise thermal floor to 48C for balanced to filter vendor advisory noise. */
        if (fsm->profile_idx == PROFILE_BALANCED && throttle_confirmed) {
            if (!m->therm.throttling) {
                /* Entry from hard_clamp only -- stricter gate */
                thermal_floor = 48;
                if (fsm->throttle_cap_ticks < 2) throttle_confirmed = 0;
            }
        }
        /* Smart had no guard here, and it needs a stricter one than Balanced.
         *
         * hard_clamp fires when the vendor's LITTLE cap falls under 45% of hardware max. On
         * the OnePlus 15 the vendor routinely holds LITTLE at 1440-1785 MHz of 3628 MHz in
         * ordinary daytime use - its own power policy, at 41-51 C, nothing thermal about it.
         * A capture shows the vendor clamping LITTLE on 98% of ticks. With thermal_floor at
         * 40 every burst that reached HEAVY then became SUSTAINED: ASB piled its own clamp on
         * top of the vendor's exactly while the user needed the performance - 11 SUSTAINED
         * episodes, almost all one or two minutes long.
         *
         * They were that short for a reason. SUSTAINED cannot be left while the CPU is at or
         * above sustained_temp_exit, and here it was entered BELOW it - so its thermal hold
         * was empty and it let go the moment the burst ended. Entering a thermal state under
         * the temperature at which it releases itself is a contradiction, so when the signal
         * is headroom alone the floor is the exit temperature. A real thermal signal
         * (m->therm.throttling: CPU over thermal_throttle_temp, or skin engagement) is
         * untouched and still enters at once; so does the own-temperature path at 65 C. */
        if (fsm->profile_idx == PROFILE_SMART && throttle_confirmed && !m->therm.throttling) {
            if (sustained_temp_exit > thermal_floor) thermal_floor = sustained_temp_exit;
            if (fsm->throttle_cap_ticks < 2) throttle_confirmed = 0;
        }
        /* warmup grace -- don't rush into sustained after session start.
         * Exception: temp >= 60C or headroom < 40% (real emergency). */
        int warmup_grace = 0;
        if (fsm->ses_start_ts > 0 &&
            (time(NULL) - fsm->ses_start_ts) < g_asb_cfg.balanced_warmup_grace_s &&
            fsm->profile_idx == PROFILE_BALANCED) {
            int bypass_temp = (g_asb_cfg.balanced_warmup_bypass_temp > 0)
                              ? g_asb_cfg.balanced_warmup_bypass_temp : 60;
            int bypass_headroom = (g_asb_cfg.balanced_warmup_bypass_headroom > 0)
                                  ? g_asb_cfg.balanced_warmup_bypass_headroom : 40;
            if (m->therm.cpu_max_c < bypass_temp && m->therm.headroom_pct >= bypass_headroom)
                warmup_grace = 1;
        }
        if (warmup_grace) throttle_confirmed = 0;

        if (fsm->profile_idx == PROFILE_PERFORMANCE && perf_hot_guard_temp > 0) {
            if (m->therm.cpu_max_c >= perf_hot_guard_temp && desired >= ASB_STATE_HEAVY) {
                fsm->perf_hot_guard_ticks++;
            } else if (m->therm.cpu_max_c <= sustained_temp_exit) {
                fsm->perf_hot_guard_ticks = 0;
                fsm->perf_hot_guard_active = 0;
            } else if (fsm->perf_hot_guard_ticks > 0 && m->therm.cpu_max_c < perf_hot_guard_temp) {
                fsm->perf_hot_guard_ticks--;
            }

            if (perf_hot_guard_tick_req > 0 && fsm->perf_hot_guard_ticks >= perf_hot_guard_tick_req) {
                fsm->perf_hot_guard_active = 1;
                desired = ASB_STATE_SUSTAINED;
                thermal_to_sustained = 1;
                throttle_confirmed = 1;
                fsm->sustained_reason = 0;
            }

            /* The votes measure the RISE over the cold baseline (8 C of skin, 10 C of surface
             * for a full vote), not the level: from a 30 C start, vote 80 is a 36 C back - under
             * the 47 C line every other profile waits for - and the guard then held the prime
             * at 3.52 GHz and the GPU at 90 % through any benchmark. The rise still decides, but
             * only once the skin has also reached Performance's own line (test38). */
            if (g_asb_cfg.perf_skin_hot_thresh > 0 &&
                desired >= ASB_STATE_HEAVY &&
                m->therm.skin_temp_c >= asb_config_profile_skin_line_c(&g_asb_cfg, fsm->profile_idx) &&
                fsm->thermal_vote_skin >= g_asb_cfg.perf_skin_hot_thresh &&
                fsm->thermal_vote_surface >= g_asb_cfg.perf_skin_hot_thresh) {
                fsm->perf_hot_guard_active = 1;
                desired = ASB_STATE_SUSTAINED;
                thermal_to_sustained = 1;
                throttle_confirmed = 1;
                fsm->sustained_reason = 0;
            }
        }

        /* V66 dev12: the surface's cold baseline was averaged while a pinned zone still read
         * 40 C; once the surface follows the board, a 40 C baseline would mute the surface vote
         * until the board passed 40. A change of verdict takes the board's baseline. */
        {
            static int s_pin_seen = 0;
            if (g_surface_pinned != s_pin_seen) {
                s_pin_seen = g_surface_pinned;
                if (fsm->cold_baseline_ticks >= 30 && fsm->cold_baseline_board > 0)
                    fsm->cold_baseline_surface = fsm->cold_baseline_board;
            }
        }
        if (fsm->cold_baseline_ticks < 30) {
            if (m->therm.skin_temp_c > 0)
                fsm->cold_baseline_sum_skin += m->therm.skin_temp_c;
            if (m->therm.surface_hotspot_c > 0)
                fsm->cold_baseline_sum_surface += m->therm.surface_hotspot_c;
            if (m->therm.board_temp_c > 0)
                fsm->cold_baseline_sum_board += m->therm.board_temp_c;
            fsm->cold_baseline_ticks++;
            if (fsm->cold_baseline_ticks == 30) {
                fsm->cold_baseline_skin    = fsm->cold_baseline_sum_skin / 30;
                fsm->cold_baseline_surface = fsm->cold_baseline_sum_surface / 30;
                fsm->cold_baseline_board   = fsm->cold_baseline_sum_board / 30;
            }
        } else {
            int score = 0;
            int vote_skin = 0, vote_surface = 0, vote_board = 0;
            if (m->therm.skin_temp_c > 0 && fsm->cold_baseline_skin > 0) {
                int delta = m->therm.skin_temp_c - fsm->cold_baseline_skin;
                if (delta > 0) {
                    int s = (delta * 100) / 8;
                    if (s > 100) s = 100;
                    vote_skin = s;
                    score += (s * 30) / 100;
                }
            }
            if (m->therm.surface_hotspot_c > 0 && fsm->cold_baseline_surface > 0) {
                int delta = m->therm.surface_hotspot_c - fsm->cold_baseline_surface;
                if (delta > 0) {
                    int s = (delta * 100) / 10;
                    if (s > 100) s = 100;
                    vote_surface = s;
                    score += (s * 40) / 100;
                }
            }
            if (m->therm.board_temp_c > 0 && fsm->cold_baseline_board > 0) {
                int delta = m->therm.board_temp_c - fsm->cold_baseline_board;
                if (delta > 0) {
                    int s = (delta * 100) / 10;
                    if (s > 100) s = 100;
                    vote_board = s;
                    score += (s * 20) / 100;
                }
            }
            if (score > 90) score = 90;
            fsm->thermal_advisory_score = score;
            fsm->thermal_vote_skin    = vote_skin;
            fsm->thermal_vote_surface = vote_surface;
            fsm->thermal_vote_board   = vote_board;

            if (score > 50) {
                fsm->thermal_advisory_ticks++;
                if (fsm->thermal_advisory_ticks >= 20) {
                    fsm->thermal_advisory_active = 1;
                    if (fsm->profile_idx == PROFILE_PERFORMANCE &&
                        desired == ASB_STATE_GAMING) {
                        fsm->would_bias_exit_gaming = 1;
                    }
                }
            } else if (score < 30) {
                if (fsm->thermal_advisory_ticks > 0)
                    fsm->thermal_advisory_ticks--;
                if (fsm->thermal_advisory_ticks == 0) {
                    fsm->thermal_advisory_active = 0;
                    fsm->would_bias_exit_gaming = 0;
                }
            }

            /* Mode A: sustained high advisory + significant gaming time, any profile.
             * Captures "device been gaming a while AND secondary zones hot". */
            if (score >= 70) {
                fsm->adv_score_high_streak++;
            } else {
                fsm->adv_score_high_streak = 0;
            }
            int prev_mode_a = fsm->would_bias_mode_a;
            if (fsm->adv_score_high_streak >= 3 &&
                fsm->ses_time_gaming_sec > 300) {  /* >5 min gaming this session */
                fsm->would_bias_mode_a = 1;
                if (!prev_mode_a) {
                    fsm->would_bias_mode_a_count++;
                }
            } else if (fsm->adv_score_high_streak == 0) {
                fsm->would_bias_mode_a = 0;
            }

            /*
             * Mode B: "hot in hand without CPU panic" — skin and surface both warm but CPU is
             * cool.
             */
            int prev_mode_b = fsm->would_bias_mode_b;
            if (vote_skin >= 75 && vote_surface >= 75 &&
                m->therm.cpu_max_c > 0 && m->therm.cpu_max_c < 60) {
                fsm->would_bias_mode_b = 1;
                if (!prev_mode_b) {
                    fsm->would_bias_mode_b_count++;
                }
            } else if (vote_skin < 60 || vote_surface < 60) {
                fsm->would_bias_mode_b = 0;
            }
        }

        if (!sustained_reentry_blocked &&
            throttle_confirmed &&
            m->therm.cpu_max_c >= thermal_floor &&
            !(fsm->clamp_hold && m->therm.cpu_max_c < sustained_temp_enter) &&
            fsm->state >= ASB_STATE_HEAVY &&
            desired >= ASB_STATE_HEAVY)
        {
            desired = ASB_STATE_SUSTAINED;
            thermal_to_sustained = 1;
            fsm->sustained_reason = 0;
        }
        /* The early, trend-based entry is for workloads that are about to get hot. A known
         * game that is busy already has its own rule - it may stay out of SUSTAINED until
         * the entry temperature itself (the exception in the exit path below) - so the trend
         * path must not pull it in five degrees earlier: the two together are the
         * GAMING/SUSTAINED ping-pong. Above the entry point the game is handled exactly as
         * before. */
        int _trend_game_exempt = (desired == ASB_STATE_GAMING &&
                                  m->misc.app_hint >= ASB_APP_GAMING &&
                                  sustained_temp_enter > 0 &&
                                  m->therm.cpu_max_c < sustained_temp_enter);
        fsm->sus_by_trend = 0;
        if (!thermal_to_sustained && !sustained_reentry_blocked &&
            !_trend_game_exempt &&
            fsm->thermal_trend >= 6 &&
            m->therm.cpu_max_c >= asb_trend_enter_c(sustained_temp_enter, sustained_temp_exit) &&
            fsm->state >= ASB_STATE_HEAVY &&
            desired >= ASB_STATE_HEAVY)
        {
            /* Early means before the threshold, and on a cool body there is nothing to be early
             * for: a phone whose die runs 45-60 C on every app start was sent to SUSTAINED by
             * ordinary bursts. At the threshold itself the skin has no say. */
            if (m->therm.cpu_max_c < sustained_temp_enter &&
                asb_trend_body_cool(m->therm.temp_valid, m->therm.skin_temp_c,
                                    g_asb_cfg.thermal_skin_c)) {
                if (fsm->state != ASB_STATE_SUSTAINED) g_sus_trend_held_cool++;
            } else {
                desired = ASB_STATE_SUSTAINED;
                thermal_to_sustained = 1;
                fsm->sus_by_trend = 1;
                fsm->sustained_reason = 0;
            }
        }
        /* removed legacy headroom<50 shortcut.
         * All SUSTAINED entries go through unified path:
         * throttle_signal -> throttle_confirmed -> warmup_grace -> debounce. */

        if (!thermal_to_sustained && !sustained_reentry_blocked &&
            !fsm->clamp_hold &&
            fsm->state == ASB_STATE_GAMING &&
            g_asb_cfg.gaming_gap_thresh > 0)
        {
            int cur_max_p0 = sysfs_read_int(cpu_policy_path(0, "scaling_max_freq"), 0);
            int cur_gap    = (cur_max_p0 > 0)
                             ? (fsm->current_caps.cpu_max[0] - cur_max_p0)
                             : 0;
            if (cur_gap > g_asb_cfg.gaming_gap_thresh) {
                fsm->gaming_gap_ticks_count++;
            } else {
                fsm->gaming_gap_ticks_count = 0;
            }

            if (fsm->gaming_gap_ticks_count >= g_asb_cfg.gaming_gap_ticks &&
                desired >= ASB_STATE_HEAVY)
            {
                desired = ASB_STATE_SUSTAINED;
                gap_to_sustained = 1;
                fsm->gaming_gap_ticks_count = 0;
                fsm->sustained_reason = 1;
            }
        } else if (fsm->state != ASB_STATE_GAMING) {
            fsm->gaming_gap_ticks_count = 0;
        }

        if (!thermal_to_sustained && !gap_to_sustained &&
            desired == ASB_STATE_GAMING)
        {
            /*
             * ceiling_lock -- if virtual ceiling on big cluster is below 1.5GHz, GAMING is
             * pointless.
             */
            /* "GAMING is pointless below this ceiling" is a proportion, not a frequency.
             *
             * 1500000 is 32% of an OP15 big cluster and 49% of an Ace 5 middle pair, so
             * the same line drops GAMING on one device at a ceiling the other still
             * considers usable. A phone kicked out of GAMING gets none of the gaming
             * thermal handling either, which is the expensive half of that decision.
             */
            int _gp_hw = g_cpu_slot_hwmax[1];
            int _gp_min = (_gp_hw > 0) ? (int)((long)_gp_hw * 32 / 100) : 1500000;
            if (fsm->virtual_ceiling_p1 > 0 && fsm->virtual_ceiling_p1 < _gp_min) {
                desired = ASB_STATE_HEAVY;
            }

            time_t now_t = time(NULL);
            int cooldown_active = (fsm->gaming_retry_until > 0 &&
                                   now_t < fsm->gaming_retry_until);
            int temp_max = g_asb_cfg.gaming_retry_temp_max;
            if (temp_max > 0 && fsm->ses_recovery_count >= 2)
                temp_max -= 5;
            if (temp_max < 30) temp_max = 30;
            int too_hot = (g_asb_cfg.gaming_retry_temp_max > 0 &&
                           m->therm.cpu_max_c > temp_max &&
                           fsm->gaming_retry_until > 0);
            if (cooldown_active || too_hot) {
                /* Too hot must not mean "allow more".
                 *
                 * This is the gaming-retry cooldown: after leaving GAMING it holds the
                 * state down so the phone does not immediately climb back. HEAVY is the
                 * right answer for the cooldown case - it is below GAMING.
                 *
                 * But SUSTAINED sits at 0.62 on the cap ladder, BELOW HEAVY at 0.72, and
                 * this branch runs for too_hot as well. So a phone that had thermally
                 * escalated into SUSTAINED was pushed back up to HEAVY precisely because
                 * it was too hot: the hotter it got, the more it was allowed. A capture
                 * shows 88 C during a game with 65 seconds of SUSTAINED in the whole
                 * session, which is this loop letting go as soon as it engaged.
                 *
                 * Only lower, never raise. If the state is already at or below HEAVY,
                 * leave it where the thermal logic put it.
                 */
                if (desired > ASB_STATE_HEAVY) desired = ASB_STATE_HEAVY;
            } else {
                fsm->gaming_retry_until = 0;
            }
        }
        /* The re-entry and gaming-retry cooldowns are armed in fsm_sustained_edges(), after
         * the transitions below (fix181). Armed here they never were: state_changed is reset
         * at the top of fsm_update and the ladder moves further down, so this branch could
         * not see a SUSTAINED exit - an OP12 re-entered SUSTAINED 16 s after leaving it,
         * under a 24 s cooldown. */

        int window = (desired > fsm->state)
                     ? fsm->up_window
                     : fsm->down_window;
        /* MODERATE <-> HEAVY needs more confirmation than the rest of the ladder.
         *
         * A snapshot audit of one session counted 20 transitions, of which 14 were this one
         * pair going back and forth - seven each way. CPU load sat near 8.9% throughout while
         * GPU swung between 0 and 61%, so the phone was not alternating between two workloads;
         * it was tracking a metric that crosses its threshold on its own.
         *
         * Each transition costs a caps recompute, a round of sysfs writes, a vendor ownership
         * check and a ledger entry - about 4.5 writes apiece, 98 across that window. A short
         * hop to a higher ceiling delivers no useful performance while still raising voltage
         * and heat, which is the opposite of what either state is for.
         *
         * Three ticks instead of the default: long enough to ignore a wobbling metric, short
         * enough to follow a real workload change within seconds. Anything urgent bypasses it -
         * thermal escalation sets window to 1 on the next line, and GAMING and camera have
         * their own paths entirely. */
        if ((fsm->state == ASB_STATE_MODERATE && desired == ASB_STATE_HEAVY) ||
            (fsm->state == ASB_STATE_HEAVY && desired == ASB_STATE_MODERATE)) {
            if (window < 3) window = 3;
        }
        /* MODERATE <-> SUSTAINED needs the same treatment, for the same reason.
         *
         * A later capture counted 99 screen-on transitions: 39 were MODERATE/HEAVY, covered
         * by the window above, and 20 more were MODERATE/SUSTAINED. Their temperature ranges
         * overlap heavily - MODERATE spans 32-50 degC and SUSTAINED 40-62 - so between 40 and
         * 50 the die can cross the entry threshold on its own drift, with no change in what
         * the user is doing.
         *
         * Thermal escalation stays exempt: thermal_to_sustained sets window to 1 just below,
         * so a phone genuinely getting hot still moves on the next tick. This slows only the
         * ordinary load-driven crossing. */
        if ((fsm->state == ASB_STATE_MODERATE && desired == ASB_STATE_SUSTAINED) ||
            (fsm->state == ASB_STATE_SUSTAINED && desired == ASB_STATE_MODERATE)) {
            if (window < 3) window = 3;
        }
        /* A disputed sensor buys more confirmation, never less safety.
         *
         * A field snapshot reports the control sensor at confidence 1 of 2: socd was rejected
         * outright (raw value 3, not a temperature) and three peers sat across 35-41 degC while
         * the chosen zone read 56. Acting on a single uncorroborated number as though it were
         * measured is how a state machine ends up chasing a sensor rather than the die.
         *
         * One extra tick, applied only to load-driven moves. The thermal escalation path below
         * still sets window to 1, so a phone that is genuinely hot is not slowed down by our
         * uncertainty about which sensor to believe - the doubt costs latency, not protection.
         */
        if (m->therm.source_confidence == 1 && !thermal_to_sustained) window += 1;
        if (thermal_to_sustained) window = 1;
        /*
         * UI-burst fast escalation: when desired bumped up by gpu.load_pct≥12 on screen-on,
         * bypass the battery up_window×2 doubling.
         */
        int ui_burst_path = (m->misc.screen_on && m->gpu.load_pct >= 12 &&
                             desired == ASB_STATE_MODERATE &&
                             fsm->state == ASB_STATE_LIGHT_IDLE);
        /* fix240: a finger still on the glass while Battery sits in light idle (touches the
         * sampled watch saw without a fresh kick) leaves it on this tick: the doubled Battery
         * up window is for load drifting upwards, not for someone scrolling. */
        int touch_path = (fsm_profile_is_battery && m->misc.screen_on &&
                          !m->misc.camera_active &&
                          desired == ASB_STATE_MODERATE &&
                          fsm->state == ASB_STATE_LIGHT_IDLE &&
                          g_touch_last_ts > 0 &&
                          time(NULL) - g_touch_last_ts <= ASB_TOUCH_RECENT_S);
        if (touch_path) {
            window = 0;
        } else if (ui_burst_path) {
            window = 1;
        } else if (fsm_profile_is_battery && desired > fsm->state &&
            desired >= ASB_STATE_MODERATE &&
            fsm->state <= ASB_STATE_LIGHT_IDLE) {
            window = fsm->up_window * 2;
        }
        if (fsm_profile_is_battery && desired < fsm->state &&
            fsm->state >= ASB_STATE_MODERATE) {
            int bat_dw = fsm->down_window / 2;
            if (bat_dw < 2) bat_dw = 2;
            if (bat_dw < window) window = bat_dw;
        }
        if (m->misc.screen_on && m->gpu.load_pct >= 5 &&
            desired < ASB_STATE_MODERATE && fsm->state >= ASB_STATE_MODERATE) {
            int ui_hold = fsm->down_window * 3;
            if (ui_hold > window) window = ui_hold;
        }
        if (fsm_profile_is_battery &&
            g_asb_cfg.bat_fast_idle_s > 0 &&
            fsm->state == ASB_STATE_LIGHT_IDLE &&
            desired == ASB_STATE_DEEP_IDLE) {
            int fast_w = g_asb_cfg.bat_fast_idle_s / 2;
            if (fast_w < 1) fast_w = 1;
            if (fast_w < window) window = fast_w;
        }

        if (fsm->pending_ticks >= window && desired != fsm->state) {
            int can_leave = 1;
            if (fsm->state == ASB_STATE_SUSTAINED &&
                sustained_temp_exit > 0 &&
                m->therm.cpu_max_c >= sustained_temp_exit)
            {
                can_leave = 0;
            }
                /* A confirmed game may leave SUSTAINED while it is still below the throttle point.
                 *
                 * A gaming capture shows the problem: 168 of 177 samples in SUSTAINED and none in
                 * GAMING, with GPU at 100% for 156 of them and CPU load at 1.40 per core against a
                 * 0.25 threshold. Both entry conditions were met by a wide margin - but a game heats
                 * the phone, SUSTAINED is reached first, and this guard then holds it there for the
                 * rest of the session. The prime cluster sat at 37% of hardware while the user played.
                 *
                 * The guard is right in general: SUSTAINED exists so a long load does not cook the
                 * device. But it was written for the case where the phone is ALREADY too hot, and
                 * sustained_temp_exit sits well below the throttle point - so a game that is warm but
                 * not overheating gets held down for no thermal reason.
                 *
                 * Narrow exception: the app must be a known game (package match, not GPU load, which
                 * a video would also produce), and the die must still be under the profile's own
                 * throttle point. Above that, the guard stands exactly as before - protection follows
                 * the temperature, not the label on the workload. */
                /* With real hysteresis: three degrees under the entry point, not one.
                 *
                 * "Below the throttle point" was literally one degree below it, and every
                 * re-entry path fires at or under that same point (own temperature at the
                 * entry threshold, the trend path five degrees below it). A PLQ110 game
                 * session shows the loop: enter at 50-52 C, leave at 49 C a few seconds
                 * later, back in after the 24 s re-entry cooldown - twenty-odd round trips
                 * in 40 minutes, each one a full cap rewrite in the middle of a game, which
                 * is felt as a stutter every half minute. */
                if (!can_leave && desired == ASB_STATE_GAMING &&
                    m->misc.app_hint >= ASB_APP_GAMING &&
                    sustained_temp_enter > 0 &&
                    m->therm.cpu_max_c <= sustained_temp_enter - ASB_GAME_SUS_HYST_C)
                    can_leave = 1;
if (!can_leave &&
                fsm->state == ASB_STATE_SUSTAINED &&
                fsm->profile_idx == PROFILE_PERFORMANCE &&
                fsm_elapsed_sec(fsm) >= 180 &&
                sustained_temp_enter > 0 &&
                m->therm.cpu_max_c <= sustained_temp_enter - 3 &&
                fsm->thermal_trend <= 3)
            {
                can_leave = 1;
                /* Mark for logging via sustained_reason — this is an
                 * informational exit not a real temp_dropped exit. */
                fsm->sustained_reason = 2;  /* 2 = time_based_escape */
            }
            if (can_leave && desired < fsm->state) {
                int min_dwell = fsm_min_dwell_for_state(fsm->state);

                /* Two cases where holding the higher state costs more than the chattering
                 * the dwell timer exists to prevent.
                 *
                 * The timer is right in the ordinary case: a user who alt-tabs out of a
                 * game for three seconds should not have the phone drop and re-climb, which
                 * is both slower and hotter than staying put. But it applies the same 8-25
                 * seconds regardless of what those seconds cost.
                 *
                 * 1. Screen off. Nothing on the other side of the glass can perceive a
                 *    frequency change, so there is no jank to protect against - and the
                 *    phone is in a pocket, where the heat has nowhere to go. Field logs
                 *    show the screen-off transition arriving straight from active use, so
                 *    this is every unlock-use-lock cycle, not an edge case.
                 *
                 * 2. Genuinely hot. Above the throttle point the phone is already in the
                 *    territory the whole thermal system exists to leave. Spending another
                 *    25 seconds at gaming clocks on a workload that has ENDED is the
                 *    opposite of cooling down - and it is what users describe as
                 *    "it takes forever to cool off after a game".
                 *
                 * Only ever skips the wait on the way DOWN. Nothing here lets a state rise
                 * faster, so neither branch can be used to grant more performance.
                 */
                int hot_now = (g_asb_cfg.sustained_temp_enter > 0 &&
                               m->therm.cpu_max_c >= g_asb_cfg.sustained_temp_enter);
                if (fsm->state == ASB_STATE_SUSTAINED)
                    min_dwell = asb_sustained_dwell_s(min_dwell, fsm->sus_repeat);
                if (!m->misc.screen_on || hot_now) min_dwell = 0;

                if (min_dwell > 0 && fsm_elapsed_sec(fsm) < min_dwell)
                    can_leave = 0;
            }
            if (can_leave) {
                fsm->state         = desired;
                fsm->pending_ticks = 0;
                fsm->state_changed = 1;
                clock_gettime(CLOCK_MONOTONIC, &fsm->last_transition);
            }
        }
    }
    fsm_sustained_edges(fsm, time(NULL));

    /* thermal_cap = real thermal OR hard vendor clamp.
     * soft_clamp (headroom 50-70%) does not set thermal_cap. */
    int new_thermal = (m->therm.throttling && !fsm_perf_skin_deferred(fsm->profile_idx, m)) ||
                      m->therm.hard_clamp;
    if (new_thermal != fsm->thermal_cap) {
        fsm->thermal_cap  = new_thermal;
        fsm->caps_changed = 1;
    }

    asb_profile_caps_t new_caps;
    fsm_interpolate_caps(asb_profile_bounds_for(fsm->profile_idx),
                         fsm->profile_idx, fsm->state,
                         m->misc.app_hint, m->cpu.load1, &new_caps);
    
    /* SUSTAINED gets a cap that deepens with temperature.
     *
     * The overlay below deliberately skipped SUSTAINED, on the reasoning that its rail is
     * already the thermal answer. Measurement says otherwise: across a full day of logs the
     * prime ceiling was 2064577 at 40-49 degC, 1875495 at 60-69 and 1866290 at 80-89 - i.e.
     * once past the trip point, getting 20 degrees hotter bought no further clamping at
     * all, which is exactly the "heats up and cools down slowly" the field reports describe.
     *
     * One step of the rail per 4 degC above the trip point, no more than four steps. Small
     * on purpose: SUSTAINED is a state a phone can sit in for an hour of gaming, so the
     * response has to be gradual enough that nobody notices a cliff, and bounded so it can
     * never collapse the clock to something unusable. The CPU step holds its deepest value
     * until thermal_cap clears (see _hot_steps); the GPU one unwinds with the temperature.
     */
    /* While hot, the cap may fall but never rise.
     *
     * SUSTAINED sits below HEAVY on the ladder, but ABOVE MODERATE - so a phone that had
     * settled at the MODERATE rail and then crossed the trip point was handed a HIGHER
     * ceiling than it had a second earlier. The trace shows it plainly: the median prime
     * cap is 1017600 at 50-54 degC, 1132800 at 55-59, and 1862400 at 60-64. Getting hotter
     * bought more clock, which is the opposite of what entering a thermal state means, and
     * it is why SUSTAINED drew 650 mA in this capture against 608 for GAMING.
     *
     * Remembering the last cap and refusing to exceed it makes the thermal path monotonic:
     * once the phone is hot, the only direction is down until it cools and thermal_cap
     * clears, which resets the memory. */
    /* Seeded from the cap that was in force BEFORE the phone went hot.
     *
     * The memory used to start empty, so the first tick inside the thermal state accepted
     * whatever SUSTAINED's rail offered and only then began refusing rises. That left the
     * entry itself free to raise the ceiling - which is precisely where the jump happens.
     * A gaming capture on this build shows it with 35 samples: the median prime cap is
     * 1017600 at 55-59 degC and 1862400 at 60-64, and SUSTAINED still drew 684 mA against
     * 593 for GAMING.
     *
     * Remembering the cool cap on every tick and seeding from it closes that gap: crossing
     * the trip point can now only lower the ceiling, never raise it. */
    static int _hot_cap_p0 = 0, _hot_cap_p1 = 0;
    static int _cool_cap_p0 = 0, _cool_cap_p1 = 0;
    /* The deepest proportional step of this hot spell: the ceiling's other half of "may fall
     * but never rise". Applied once per pass to the remembered rail, so it is a cut of at
     * most 24 % however long the spell lasts. */
    static int _hot_steps = 0;
    if (!fsm->thermal_cap) {
        _hot_cap_p0 = 0; _hot_cap_p1 = 0; _hot_steps = 0;
        if (new_caps.cpu_max[0] > 0) _cool_cap_p0 = new_caps.cpu_max[0];
        if (new_caps.cpu_max[1] > 0) _cool_cap_p1 = new_caps.cpu_max[1];
    }
    else {
        /* Seed AND clamp on the same tick.
         *
         * The seed used to sit in an "else if", which by construction excluded the clamp
         * below it: the first hot tick inherited the cool ceiling into memory and then let
         * the SUSTAINED rail through unclamped, after which the proportional step
         * overwrote the memory with that higher value. So the one tick the whole mechanism
         * exists to catch was the one tick it skipped - an independent review caught this,
         * and the field data agrees: median current in SUSTAINED rises from 538 mA below
         * 55 degC to 723 mA at 60-64.
         *
         * Sequential, not alternative: fill the memory if it is empty, then apply it.
         */
        if (_hot_cap_p0 == 0) _hot_cap_p0 = _cool_cap_p0;
        if (_hot_cap_p1 == 0) _hot_cap_p1 = _cool_cap_p1;
        if (_hot_cap_p0 > 0 && new_caps.cpu_max[0] > _hot_cap_p0)
            new_caps.cpu_max[0] = _hot_cap_p0;
        if (_hot_cap_p1 > 0 && new_caps.cpu_max[1] > _hot_cap_p1)
            new_caps.cpu_max[1] = _hot_cap_p1;
        /* Recorded BEFORE the proportional step below, and only ever downwards.
         *
         * Only downwards: a rail change mid-spell must not raise the ceiling for every tick
         * that follows. Before the step: the next pass clamps to this memory and then applies
         * the step again, so remembering the stepped value multiplied the reduction by itself
         * on every pass - a steady hot phone was at the hardware minimum within a minute, and
         * at zero (which the writer reads as "not managed", i.e. full clock) after that. The
         * step has its own memory, _hot_steps. */
        if (_hot_cap_p0 <= 0 || new_caps.cpu_max[0] < _hot_cap_p0)
            _hot_cap_p0 = new_caps.cpu_max[0];
        if (_hot_cap_p1 <= 0 || new_caps.cpu_max[1] < _hot_cap_p1)
            _hot_cap_p1 = new_caps.cpu_max[1];
    }

    if (fsm->thermal_cap && fsm->state == ASB_STATE_SUSTAINED) {
        /* Steps count from Balanced's trip point (54) - except in Performance, whose own trip
         * point is the generic 65 (test38): counted from 54, a Performance SUSTAINED entered at
         * 65 started two steps (12 %) down and was at the 76 % floor by 70. Every other profile
         * keeps the Balanced reference. */
        int trip = asb_config_profile_sustained_temp_enter(&g_asb_cfg,
                       fsm->profile_idx == PROFILE_PERFORMANCE ? PROFILE_PERFORMANCE : PROFILE_BALANCED);
        int over = (trip > 0) ? (m->therm.cpu_max_c - trip) : 0;
        int steps = (over > 0) ? over / 4 : 0;
        if (steps > 4) steps = 4;
        if (steps > _hot_steps) _hot_steps = steps;
        /* 6% per step: roughly one frequency step on the tables these chips ship,
           applied as a ratio so it lands sanely whatever the rail happens to be. */
        int keep_pct = 100 - _hot_steps * 6;
        for (int i = 0; i < 3; i++)
            new_caps.cpu_max[i] = (int)((long)new_caps.cpu_max[i] * keep_pct / 100);
        /* The GPU has no ratchet: its ceiling follows the temperature back down. */
        if (steps > 0 && new_caps.gpu_max_pct > 0) {
            int g = new_caps.gpu_max_pct - steps * 5;
            new_caps.gpu_max_pct = (g < 30) ? 30 : g;
        }
    }

    if (fsm->thermal_cap && fsm->state != ASB_STATE_SUSTAINED) {
        float keep = (100 - g_asb_cfg.thermal_overlay_pct) / 100.0f;
        /* Leaving SUSTAINED while still hot must not hand back what its step took. */
        if (_hot_steps * 6 > g_asb_cfg.thermal_overlay_pct)
            keep = (float)(100 - _hot_steps * 6) / 100.0f;
        for (int i = 0; i < 3; i++)
            new_caps.cpu_max[i] = (int)(new_caps.cpu_max[i] * keep);
        int gpu_drop = g_asb_cfg.thermal_overlay_pct;
        new_caps.gpu_max_pct = new_caps.gpu_max_pct > gpu_drop
                               ? new_caps.gpu_max_pct - gpu_drop : 0;
    }

    if (fsm->profile_idx == PROFILE_PERFORMANCE && fsm->perf_hot_guard_active) {
        if (new_caps.cpu_max[1] > 3520000) new_caps.cpu_max[1] = 3520000;
        if (new_caps.gpu_max_pct > 90) new_caps.gpu_max_pct = 90;
    }

    /*
     * ── Video-aware GPU ceiling trim (battery/heat saver) ──────────────── A full-day capture
     * showed the GPU is the dominant power/heat driver (~728 mA at >40% busy vs ~231 mA near
     * idle) and that high-GPU moments split into two kinds: video playback (high GPU + LOW cpu
     * load) and gaming (high GPU + high cpu load / GAMING state).
     */
    {
        int vid_gpu = g_asb_cfg.gpu_video_busy_min > 0
                      ? g_asb_cfg.gpu_video_busy_min : 40;   /* GPU% that counts as "media-heavy" */
        /* video heuristic: GPU busy high AND cpu load low (not gaming-like) */
        int load_x100 = (int)(m->cpu.load1 * 100.0f);
        int low_cpu   = load_x100 < 1200;                    /* load < 12.0 */
        if (m->gpu.load_pct >= vid_gpu && low_cpu &&
            fsm->state != ASB_STATE_GAMING) {
            if (fsm->gpu_video_ticks < 1000) fsm->gpu_video_ticks++;
        } else {
            fsm->gpu_video_ticks = 0;
        }
        int video_active = fsm->gpu_video_ticks >= 2;        /* ~2 polls sustained */

        int trim = g_asb_cfg.gpu_idle_trim_pct;              /* 0 disables (default set below) */
        if (trim > 0 &&
            fsm->profile_idx != PROFILE_PERFORMANCE &&
            !video_active &&
            !fsm->thermal_cap &&
            !asb_gpu_idle_trim_interactive(m) &&
            (fsm->state == ASB_STATE_LIGHT_IDLE ||
             fsm->state == ASB_STATE_MODERATE)) {
            int floor_gpu = g_asb_cfg.gpu_idle_trim_floor > 0
                            ? g_asb_cfg.gpu_idle_trim_floor : 55;
            int trimmed = new_caps.gpu_max_pct - trim;
            if (trimmed < floor_gpu) trimmed = floor_gpu;    /* never below a usable floor */
            if (trimmed < new_caps.gpu_max_pct) new_caps.gpu_max_pct = trimmed;
        }

        /*
         * Video playback gets its own, gentler GPU ceiling.
         *
         * The trim above is skipped while video is active, and that was the whole of the
         * handling: the phase the comment itself calls the dominant power driver (~728 mA
         * at >40% GPU busy) was the one phase left at the full ceiling. A field capture
         * bears it out - playback with the screen on drained 25.4 %/h against 14.2 %/h for
         * gaming on the same device, with the GPU at 55% and the CPU nearly idle.
         *
         * Skipping the idle trim was right: that trim is aimed at an idle GPU and would
         * cut into a decoder mid-frame. But "do not trim aggressively" is not the same as
         * "do not cap at all". Playback is steady-state and predictable - the decode block
         * does the work and the GPU only composites - so a ceiling well above what
         * compositing needs still saves the ramp to maximum that nothing was asking for.
         *
         * Deliberately conservative: only below the profile's own ceiling, never in
         * PERFORMANCE, never on top of a thermal cap, and 0 disables it outright.
         */
        int vmax = g_asb_cfg.gpu_video_max_pct;
        if (vmax > 0 && video_active &&
            fsm->profile_idx != PROFILE_PERFORMANCE &&
            !fsm->thermal_cap &&
            new_caps.gpu_max_pct > vmax) {
            new_caps.gpu_max_pct = vmax;
        }
    }

    /* Active cooldown: a phone that fell asleep hot gets pushed below its idle rail.
     *
     * A field night shows the cost of not doing this. The phone went to sleep at 63 degC
     * after 22 minutes of heavy use and spent the whole night shedding it:
     *
     *   48 -> 48 -> 48 -> 41 -> 41 -> 41 -> 39 degC
     *
     * It drew 1.32 %/h against 0.56 on the same phone starting cool. Extra wakefulness
     * accounts for barely a seventh of that; the rest is leakage current, which rises
     * steeply with die temperature. The night was expensive because it started hot.
     *
     * DEEP_IDLE already gives the profile floor rail - but that rail is sized for a cool
     * phone doing nothing, not for one trying to lose heat. The silicon goes lower: a
     * captured OP13 reports 787200 on the prime and 499200 on the little cluster against
     * an 883200 rail. Those steps are available and unused.
     *
     * So while the screen is off and the die is still warm, clamp to the hardware minimum
     * and let it cool faster. Releases at 40 degC with hysteresis, so a phone that went to
     * bed cool never enters this at all and a normal night is untouched.
     *
     * Nothing is lost: at these temperatures with the screen off there is no work whose
     * completion time anyone can observe. This is the one case where a lower ceiling really
     * does mean less energy, because the thing being reduced is leakage, not throughput.
     */
    {
        static int _cool_active = 0;
        int _t = m->therm.cpu_max_c;
        /* Screen-on clears the clamp, and that is an EXIT edge like any other.
         *
         * This reset the flag silently, so a night that engaged the clamp, was interrupted by
         * a screen-on, and cooled again logged "cooldown: enter" twice with no exit between -
         * a field capture shows exactly that, six seconds apart. Reading the log literally,
         * the clamp looked like it was thrashing; it was not, the exit was simply never
         * recorded.
         *
         * Publishing the edge here keeps every enter paired with an exit, which is what makes
         * the log answer "how long did it hold" instead of only "did it fire".
         */
        /* The flag and the edge are rewritten on every tick.
         *
         * Both used to be set only inside the screen-off branch. A screen-on cleared the
         * local _cool_active but left fsm->thermal_cooldown at 1, so the state file said
         * "cooldown ACTIVE (screen off)" for the whole of the next screen-on session - a
         * diag taken with the phone in hand showed exactly that - and the logkit counted
         * those ticks as cooled time in active phases. The edge was never cleared either,
         * so one exit was replayed as "cooldown: exit" on every later state change. The
         * caps themselves were right; only what the module reported about them was not. */
        fsm->cooldown_edge = 0;
        if (m->misc.screen_on || _t <= 0) {
            if (_cool_active) {
                fsm->cooldown_edge = -1;
                fsm->cooldown_die_c = _t;
            }
            _cool_active = 0;
            fsm->thermal_cooldown = 0;
            g_fsm_cooldown_active = 0;
        } else {
            /* Log the edges, not the state: thermal_cooldown is published every tick, so a
               morning diag shows what is true now - the night capture has no record of when
               the clamp engaged or how long it held. */
            int _cool_was = _cool_active;
            if (_t >= 45)      _cool_active = 1;
            else if (_t <= 40) _cool_active = 0;
            /* asb_log is declared in asb_governor.c, which includes this header - not reachable
               from here. Publish the edge as a field instead and let the governor log it, which
               also keeps the logging decision (level, rate limit) in one place. */
            fsm->cooldown_edge = (_cool_active != _cool_was)
                                 ? (_cool_active ? 1 : -1) : 0;
            fsm->cooldown_die_c = _t;
            /* Screen off and only background work: the prime cluster is not needed.
             *
             * Across every capture this session the costliest screen-off phase is audio playback:
             * 29.8 %/h on Bluetooth, 100% awake, prime sitting at 1.6-1.7 GHz. Decoding a stream
             * does not need prime cores - it is a steady, small workload that the little cluster
             * handles, and the scheduler puts it there anyway. The high cap simply allows a
             * migration that costs energy and heat whenever anything briefly spikes.
             *
             * MODERATE with the screen off IS that background work: DEEP_IDLE covers true idle,
             * and anything the user is watching would have the screen on. Capped to the slot's
             * own idle rail rather than a fixed number, so a device with different silicon gets
             * its own floor.
             *
             * Little and mid are left alone: they carry the decode, and squeezing them is how an
             * audio module produces stutter. Only the prime slot is touched.
             */
            /* Also require the run queue to be quiet - state alone is not enough.
             *
             * Checking the capture that motivated this: every MODERATE sample with the screen off
             * had load1 at 1.32 per core, none below 0.5. So screen-off MODERATE is NOT reliably
             * background audio on this device - it also covers sync bursts and app wake-ups that
             * genuinely want the prime cluster. Capping on state alone would have slowed those.
             *
             * The load gate keeps the saving for the case it was built for and leaves busy
             * screen-off work untouched. Same quiet floor the calm tick cadence uses, so the two
             * cannot disagree about what "quiet" means. */
    /* Trim the GPU once the die is hot, before the thermal ladder engages.
     *
     * A capture shows screen-on samples at 55 C or above drawing 833 mA against 262 mA
     * below 45 C - three times the cost - and ASB does nothing in that band: the
     * SUSTAINED throttle point sits at 64 C, so 20 MODERATE samples ran hot and
     * unmanaged.
     *
     * The CPU is not the lever there: load was 1.60 per core, genuine work that would
     * only take longer if slowed. The GPU is: it sat at 65% median with headroom to
     * spare, and it shares the die with the cores that are already too warm.
     *
     * 85% at 55 C is a nudge, not a clamp - enough to shed heat before the vendor or the
     * ladder has to act, small enough that a frame budget at 65% utilisation is untouched.
     * Above 60 C the existing thermal paths take over and this stops mattering.
     */
    /* GPU trim removed: the load it was built on was misread.
     *
     * I justified two trim rungs with "GPU sits at 55-65% with headroom to spare",
     * taken from column 18 of the battery trace. Column 18 is bat_wake. The real gpu%
     * column of the phase table reads 10-16% across every phase of the same capture.
     *
     * A GPU at 14% is not what heats this phone, and capping it at 70% would cost
     * frames in exchange for nothing. The thermal band 55-64 C is still unmanaged and
     * still worth addressing - but with a lever the data actually supports, which this
     * capture does not yet identify. */
            if (!m->misc.screen_on && !_cool_active &&
                (fsm->state == ASB_STATE_MODERATE || fsm->state == ASB_STATE_LIGHT_IDLE ||
     fsm->state == ASB_STATE_DEEP_IDLE) &&
                /* 0.9 per core, not 0.5 - load1 is a one-minute average and does not fall that
       far during sleep. Across a release capture not one screen-off sample was below
       0.5, including DEEP_IDLE at a median of 0.72, so the gate never opened and the
       prime cap was never applied. DEEP_IDLE sits at 0.72 and busier screen-off work
       at 1.26, which puts the dividing line just under 0.9. */
    /* ...or the phone slept through most of the tick: loadavg is frozen across suspend and
     * counts idle waiters, so a sleeping SM8850 can read 5-14 per core and keep this gate
     * shut all night. A CPU that was suspended did no work worth protecting. */
    (asb_load_per_core(m) < 0.9f ||
     (m->cpu.awake_tick_pct >= 0 && m->cpu.awake_tick_pct < 50)) &&
    /* And no bulk transfer in flight.
     *
     * A capture shows 1037 MiB of mobile traffic inside DEEP_IDLE - traffic in every
     * single sample - and the phase drew 120 mA against 42-50 mA in earlier captures.
     * That is a download running with the screen off, not an idle phone.
     *
     * Capping the prime cluster there makes the transfer take longer at the same radio
     * power, which costs more energy than it saves. The metric was already collected
     * and never consulted; 1 Mbit/s is well above keepalive chatter and well below any
     * real download. */
    m->misc.rmnet_rx_bps < 125000L &&
    /* The same background download can use Wi-Fi, with no mobile traffic at all. */
    m->misc.wlan_rx_bps < 125000L) {
                /* The prime is the HIGHEST populated slot, not slot 2.
                 *
                 * This hardcoded slot 2. cpu_topology_discover puts a two-cluster phone's prime in
                 * slot 1 and leaves slot 2 empty, so on the OnePlus 15 prime_lo read the empty slot
                 * as 0, the cap was written to a slot with no policy, and the writer skipped it. The
                 * whole screen-off prime cap was a no-op on every two-cluster device - which is why
                 * the 1665 -> 1401 reduction never appeared in a single capture.
                 *
                 * A single-cluster device has no separate prime to lower, so it is left alone. */
                int _ps = (g_cpu_policy_ids[2] >= 0) ? 2 : ((g_cpu_policy_ids[1] >= 0) ? 1 : -1);
                if (_ps >= 1) {
                    int prime_lo = g_cpu_slot_hwmin[_ps];
                /* x1.4, not x2: the prime lowest OPP here is 1017 MHz, so x2 lands at 2035 and
                   snaps down to 1689 - above the 1665 the phase already ran at, changing nothing.
                   x1.4 gives 1424, which snaps to 1401: a real 15% reduction. */
                    /* Note: on the OnePlus 15 this cap never reaches the kernel. The writer's
                     * cpu_floor_ceiling refuses any ceiling below 40% of hardware max (race to
                     * idle) and lifts 1401 MHz back to 1747 MHz, so the prime ceiling in screen-off
                     * idle is 1747 regardless of this line. It still matters on a SoC whose
                     * 1.4 x hw-min sits above 40% of hw-max. Kept for those; do not read a
                     * 1401 MHz prime ceiling into a capture from this device - the published
                     * desired_cpu_maxp is post-guard and shows what is really requested. */
                    int prime_cap = prime_lo + (prime_lo * 2 / 5);
                    if (prime_lo > 0 && new_caps.cpu_max[_ps] > prime_cap)
                        new_caps.cpu_max[_ps] = prime_cap;
                }
            }
            if (_cool_active) {
                for (int i = 0; i < 3; i++) {
                    int lo = g_cpu_slot_hwmin[i];
                    if (lo <= 0 || new_caps.cpu_max[i] <= 0) continue;
                    if (new_caps.cpu_max[i] > lo) new_caps.cpu_max[i] = lo;
                }
                /* The GPU shares the die and the same heat budget.
                 *
                 * Clamping only the CPU leaves half the source running. With the screen off nothing
                 * is being rendered, so a 15% ceiling costs nothing observable and removes the GPU
                 * contribution to the load we are shedding. Not zero: the compositor still services
                 * the occasional notification or always-on surface. */
                if (new_caps.gpu_max_pct > 15) new_caps.gpu_max_pct = 15;
            /* Background tiers go below the profile floor while we are cooling.
             *
             * bg and system-bg interpolate between the profile's floor and ceiling, and the
             * floor is sized for a phone sitting idle with the screen on - not for one
             * shedding heat with nobody watching. Whatever background work runs here has no
             * observable deadline, and letting it pull cores up is the opposite of what the
             * clamp is for.
             *
             * 18 rather than 0: a hard floor of zero is the bug we fixed in the profile
             * rails, where an empty uclamp told the scheduler the task needed no CPU at all
             * and work simply stopped. This leaves a working floor. */
            if (new_caps.uclamp_bg_max > 18) new_caps.uclamp_bg_max = 18;
            }
            /* Publish it: a cooldown that silently does nothing looks identical to one that
               worked, and only the recorded state tells them apart in a capture. */
            fsm->thermal_cooldown = _cool_active;
            g_fsm_cooldown_active = _cool_active;
        }
    }
    
    /* HEAVY prime escape (Smart only): brief, bounded headroom for work that is plainly
     * waiting on the prime.
     *
     * Smart with a battery lean rides a HEAVY prime ceiling well under Balanced's - on the
     * captures 1.25-1.75 GHz against hardware maxima of 3.4-4.4 GHz. For steady load that is
     * the point. For a short burst it is not: an app launch, a heavy page or a photo export
     * pins the prime at its ceiling, the frame budget is missed, and the work simply takes
     * longer with the screen lit - which costs the energy the cap was meant to save.
     *
     * So when the prime has sat AT its ceiling for two ticks in HEAVY, on a cool phone, the
     * ceiling is lifted - never above what Balanced itself would allow in HEAVY, so Smart can
     * never out-run the profile it blends from. It holds for at most 20 s, then rests 40 s
     * whatever happens, so a long job cannot turn a burst allowance into a new rail.
     *
     * Everything thermal stays in charge: the escape is refused when thermal_cap is set, the
     * die is at or above the sustained-exit mark, the skin is inside the 8 C pre-lean band,
     * the phone is charging, the camera is open or a game is running (those have their own
     * paths), and the thermal budget is applied after this, so a rising trend still trims
     * the lifted ceiling. heavy_prime_escape=0 turns it off. */
    {
        static int    _esc_streak = 0;
        static time_t _esc_since  = 0;
        static time_t _esc_rest_until = 0;
        int _was = fsm->prime_escape;
        int _ps = (g_cpu_policy_ids[2] >= 0) ? 2 : ((g_cpu_policy_ids[1] >= 0) ? 1 : -1);
        /* The middle cluster, which only exists on 3+ cluster SoCs (SM8650: OnePlus 12,
         * Ace 5 - 1+3+2+... where slot 1 governs every mid policy).
         *
         * The burst was written on a 6+2 part, where "the prime" is the whole big side. On a
         * 4-cluster SoC the heavy part of an app launch or a page render lands on the five
         * mid cores first, and those stayed at the Smart rail while only the single prime
         * core was lifted - the escape helped one core in eight. Two-cluster devices have no
         * slot here and are unchanged. */
        int _ms = (g_cpu_policy_ids[2] >= 0 && g_cpu_policy_ids[1] >= 0) ? 1 : -1;
        time_t _now = time(NULL);
        /* Burst and rest are user settings now (WebUI); clamped so a typo cannot turn the
         * burst into a rail (burst <= 60 s) or make the rest meaningless (>= 10 s). */
        int _esc_burst = g_asb_cfg.prime_escape_burst_s;
        int _esc_rest  = g_asb_cfg.prime_escape_rest_s;
        if (_esc_burst < 5) _esc_burst = 5;
        if (_esc_burst > 60) _esc_burst = 60;
        if (_esc_rest < 10) _esc_rest = 10;
        if (_esc_rest > 300) _esc_rest = 300;
        /* The wall clock was set back: neither the burst nor the rest may outlast its length. */
        if (_esc_since > _now) _esc_since = _now;
        if (_esc_rest_until > _now + _esc_rest) _esc_rest_until = _now + _esc_rest;
        int _skin = m->therm.skin_temp_c;
        int _skin_ok = !(_skin > 20 && _skin < 70) || (_skin < g_asb_cfg.thermal_skin_c - 8);
        int _ok = g_asb_cfg.heavy_prime_escape &&
                  fsm->profile_idx == PROFILE_SMART && _ps >= 1 &&
                  (fsm->state == ASB_STATE_HEAVY || fsm->state == ASB_STATE_MODERATE) &&
                  m->misc.screen_on &&
                  !fsm->thermal_cap && !m->bat.charging && !m->misc.camera_active &&
                  m->misc.app_hint < ASB_APP_GAMING &&
                  m->therm.temp_valid &&
                  m->therm.cpu_max_c < asb_config_profile_sustained_temp_exit(&g_asb_cfg, fsm->profile_idx) &&
                  _skin_ok && _now >= _esc_rest_until;
        /* "At its ceiling": the live clock within one step-ish (2%) of the live limit.
         * Both values are MHz here; a zero limit means the node was unreadable. */
        int _pinned_prime = (_ps >= 1 && m->cpu.max_freq[_ps] > 0 &&
                       m->cpu.cur_freq[_ps] * 100 >= m->cpu.max_freq[_ps] * 98);
        int _pinned_mid = (_ms >= 1 && m->cpu.max_freq[_ms] > 0 &&
                       m->cpu.cur_freq[_ms] * 100 >= m->cpu.max_freq[_ms] * 98);
        /* Pinned at ASB's own ceiling, not at a lower one held by the vendor (fix126): the
         * OP15 fix124 capture has the prime under a 1632000 vendor ceiling against ASB's
         * 1862400 for the last 25 minutes - a burst there lifts a request that is not the
         * one in force. */
        int _pinned_any = _pinned_prime || _pinned_mid;
        int _pinned = (_pinned_prime && !asb_esc_ceiling_foreign(m, _ps)) ||
                      (_pinned_mid && !asb_esc_ceiling_foreign(m, _ms));
        static int _esc_fstreak = 0, _esc_warm_held = 0;
        if (!_ok) {
            _esc_streak = 0;
            _esc_fstreak = 0;
            _esc_warm_held = 0;
            if (_was) _esc_rest_until = _now + _esc_rest;
            fsm->prime_escape = 0;
        } else if (_was) {
            if (_now - _esc_since >= _esc_burst) {   /* burst budget spent: rest */
                fsm->prime_escape = 0;
                _esc_streak = 0;
                _esc_rest_until = _now + _esc_rest;
            }
        } else {
            /* MODERATE needs one more pinned tick than HEAVY (fix105): it is where most
             * screen time is spent, so a single busy frame must not open a burst. */
            int _need = (fsm->state == ASB_STATE_MODERATE ? 3 : 2);
            _esc_streak = _pinned ? _esc_streak + 1 : 0;
            if (_esc_streak > 1000) _esc_streak = 1000;
            if (!_pinned) _esc_warm_held = 0;
            /* One count per spell pinned at a foreign ceiling, not one per tick. */
            _esc_fstreak = (!_pinned && _pinned_any) ? _esc_fstreak + 1 : 0;
            if (_esc_fstreak == _need) g_esc_skip_foreign++;
            if (_esc_streak >= _need) {
                /* Opens only with room under the mark that would close it (fix126). The
                 * streak is kept, so the burst opens on the first cooler tick that is still
                 * pinned instead of needing a fresh streak. */
                int _exit_c = asb_config_profile_sustained_temp_exit(&g_asb_cfg, fsm->profile_idx);
                if (m->therm.cpu_max_c > _exit_c - ASB_ESC_ENTRY_MARGIN_C) {
                    if (!_esc_warm_held) { g_esc_skip_warm++; _esc_warm_held = 1; }
                } else {
                    fsm->prime_escape = 1;
                    _esc_since = _now;
                    _esc_streak = 0;
                    _esc_warm_held = 0;
                    fsm->prime_escape_count++;
                }
            }
        }
        fsm->prime_escape_mid = 0;
        if (fsm->prime_escape && _ps >= 1) {
            /* Same bound for every lifted slot: Balanced's own HEAVY rail for THAT slot,
             * never above its hardware maximum. Thermal budget still trims afterwards. */
            const asb_profile_bounds_t *_bb = &g_profile_bounds[PROFILE_BALANCED];
            int _slots[2] = { _ps, _ms };
            for (int _k = 0; _k < 2; _k++) {
                int _sl = _slots[_k];
                if (_sl < 0) continue;
                /* MODERATE escape (fix105).
                 *
                 * The HEAVY-only escape missed where the time actually goes. The OP15 24770
                 * capture has the prime AT its 1747 MHz Smart ceiling in nearly every
                 * MODERATE sample at 36-48 C (and the main cores at theirs in about half):
                 * the scheduler asking for more on a cool phone, every touch clipped - the
                 * "Smart feels a bit laggy" reports from OP12/OP13/OP15 alike. A MODERATE
                 * burst lifts only to Balanced's own MODERATE rail, not HEAVY, under the
                 * same burst/rest budget and every thermal refusal above. */
                int _lvl_state = (fsm->state == ASB_STATE_MODERATE) ? ASB_STATE_MODERATE
                                                                      : ASB_STATE_HEAVY;
                int _lim = lerp_int(_bb->floor.cpu_max[_sl], _bb->ceil.cpu_max[_sl],
                                    g_state_level[_lvl_state]);
                int _hw = g_cpu_slot_hwmax[_sl];
                /* Balanced leaves a separate prime core unmanaged (0): its HEAVY rail is
                 * then the hardware maximum, and the Smart prime cap must lift to it. */
                if (_lim <= 0) _lim = _hw;
                if (_hw > 0 && _lim > _hw) _lim = _hw;
                if (_lim > 0 && new_caps.cpu_max[_sl] > 0 && new_caps.cpu_max[_sl] < _lim) {
                    new_caps.cpu_max[_sl] = _lim;
                    if (_sl == _ms) fsm->prime_escape_mid = 1;
                }
            }
        }
        fsm->prime_escape_edge = (fsm->prime_escape != _was) ? (fsm->prime_escape ? 1 : -1) : 0;
    }

    /* Interactive floor: a screen-on phone never gets less than a third of its prime.
     *
     * Settings compose, and nothing checked what they compose into. A field device running
     * smart_battery_bias=600 with perf_ceiling_pct=70 ended up holding the prime cluster at
     * 1382400 of 4608000 - thirty percent - while scrolling a feed, and its user reported
     * exactly what that produces: heat and drain. Capping a phone below what the work needs
     * does not save energy, it stretches the work. The job still finishes, just later, with
     * the screen lit and the radio awake for all of it.
     *
     * A third of hardware maximum is deliberately low - it is a floor against
     * misconfiguration, not a performance target. Deep idle, light idle and any thermal
     * clamp are exempt: when the phone is asleep or genuinely too hot, low is correct.
     */
    if (m->misc.screen_on && !fsm->thermal_cap &&
        fsm->state != ASB_STATE_DEEP_IDLE && fsm->state != ASB_STATE_LIGHT_IDLE) {
        for (int i = 0; i < 3; i++) {
            int hw = g_cpu_slot_hwmax[i];
            if (hw <= 0 || new_caps.cpu_max[i] <= 0) continue;
            /* Never below the profile's own idle rail.
             *
             * The reductions in this file multiply: the ladder interpolates floor to ceiling,
             * thermal_budget trims a percentage of that, the proportional SUSTAINED step trims
             * again, and each is written as though it were the only one. A field device landed at
             * 1267200 of 4608000 - 27% - while scrolling a feed, below what any single stage
             * would have produced on its own.
             *
             * bounds->floor.cpu_max is what the profile itself calls enough for an idle phone.
             * Nothing stacked on top should land under it while the screen is on: past that point
             * the work just takes longer, and a task needing 100 ms at full clock spends 330 ms
             * with the cores, display and radio all awake. That is the mechanism behind "I did
             * not load it at all and it got hot".
             */
            /* g_profile_bounds is the same table the ladder interpolates from; index by the
   active profile so the floor tracks whatever profile the user selected. */
int _pi = fsm->profile_idx;
if (_pi < 0 || _pi > 2) _pi = 0;
/* The floor for a screen-on phone is the LIGHT_IDLE rail, not the idle rail.
 *
 * Using floor.cpu_max was too weak to bite: on balanced/big that rail is 883200, while the
 * observed cap during feed scrolling was 1267200 - already above it, so the guard never
 * fired. Working back through the ladder, 1267200 corresponds to t=0.12, which sits BELOW
 * LIGHT_IDLE (0.15). A phone in the user's hand was being given a rail meant for a phone
 * doing nothing, at 51.7 degC - not hot, just quietly starved.
 *
 * LIGHT_IDLE is the right reference: it is the least the ladder ever grants a state that
 * is awake at all. Anything under that during interaction is the composition bug this
 * guard exists to catch, not a decision any single stage intended.
 */
int floor_hz = lerp_int(g_profile_bounds[_pi].floor.cpu_max[i],
                        g_profile_bounds[_pi].ceil.cpu_max[i],
                        g_state_level[ASB_STATE_LIGHT_IDLE]);
if (floor_hz <= 0) floor_hz = hw / 3;
            if (floor_hz > hw) floor_hz = hw;
            if (new_caps.cpu_max[i] < floor_hz) new_caps.cpu_max[i] = floor_hz;
        }
    }
    
    if (fsm->state_changed ||
        memcmp(&new_caps, &fsm->current_caps, sizeof(new_caps)) != 0)
    {
        fsm->current_caps = new_caps;
        fsm->caps_changed = 1;
    }

    if (m->therm.cpu_max_c > fsm->ses_max_temp)
        fsm->ses_max_temp = m->therm.cpu_max_c;
    /* Smoothed peak for the learner (fix110).
     *
     * The bucket's "typical peak" was the average of each session's single hottest sample.
     * On current OnePlus dies that sample is a launch or dexopt spike lasting one tick:
     * an OP15 session opened at 94 C right after boot (load 43) and the 24770 capture read
     * 61-66 C for the first minute only. The slot then learned 63.6 C against a phone norm
     * of 46-54 C and Smart sat at a 876/1000 battery lean in ordinary use - clipped ceilings
     * for the whole slot, earned by a few seconds of heat. An EMA over about four ticks
     * (8-25 s at screen-on cadence) keeps any heat that lasts and drops the blips. */
    /* Not during the first five minutes after the governor starts (fix113): that is boot -
     * dexopt, app restore, the media scanner - and its heat is not this slot's. The startup
     * quarantine only drops a session that ENDS inside the window; the session that begins
     * at boot runs on for twenty minutes and carried the boot peak into learning (OP15
     * fix112 capture: "current session peak: raw 74C, smoothed 74C" 82 s after boot). The
     * raw peak still records it for the safety paths. */
    static time_t _sm_t0 = 0;
    time_t _sm_now = time(NULL);
    if (_sm_t0 == 0) _sm_t0 = _sm_now;
    int _sm_boot = ((long)(_sm_now - _sm_t0) < 300);
    if (!_sm_boot && m->therm.temp_valid && m->therm.cpu_max_c > 0 && m->therm.cpu_max_c < 130) {
        int _t10 = m->therm.cpu_max_c * 10;
        fsm->ses_temp_ema_x10 = (fsm->ses_temp_ema_x10 <= 0)
            ? _t10 : fsm->ses_temp_ema_x10 + (_t10 - fsm->ses_temp_ema_x10) / 4;
        int _sm = (fsm->ses_temp_ema_x10 + 5) / 10;
        if (_sm > fsm->ses_max_temp_sm) fsm->ses_max_temp_sm = _sm;
    }
    if (m->therm.skin_temp_c > fsm->ses_max_skin_temp)
        fsm->ses_max_skin_temp = m->therm.skin_temp_c;
    if (m->therm.surface_hotspot_c > fsm->ses_max_surface_temp)
        fsm->ses_max_surface_temp = m->therm.surface_hotspot_c;
    if (m->therm.board_temp_c > fsm->ses_max_board_temp)
        fsm->ses_max_board_temp = m->therm.board_temp_c;
    /* sensor health tracking for session-level visibility */
    if (!m->therm.temp_valid) {
        fsm->ses_temp_invalid_count++;
        if (m->therm.temp_invalid_reason[0]) {
            snprintf(fsm->ses_last_temp_reason,
                     sizeof(fsm->ses_last_temp_reason),
                     "%s", m->therm.temp_invalid_reason);
        }
    }
    
    {
        /* A trend is degrees per TICK, and ticks are not evenly spaced: 2-6 s with the
         * screen on, 45 s or a whole suspended stretch with it off. Two consequences seen
         * in a OnePlus 15 day:
         *  - the first tick after unlock compared a die cooled in sleep against the unlock
         *    burst (40 -> 50 C) and summed it as a fast climb: thermal_trend_fast, a 34%
         *    trim at the exact moment the user starts touching the phone, gone as "cool"
         *    30 s later. Four of five trend-triggered trims in the capture were this shape.
         *  - the warm anchor, seeded while asleep, read the same burst as a 6 C net rise.
         * So a delta over a long gap is scaled down to what it would be over a normal
         * screen-on tick (never scaled UP - short ticks keep their existing tuning), and
         * the screen-on edge starts a fresh trend and a fresh anchor. Absolute limits
         * (sustained entry, hot guard, junction) are untouched; this only stops the
         * PRE-emptive budget from firing on a transient. Boottime, because monotonic time
         * stops in suspend and would make a night look like a 45 s gap. */
        static long _tr_last_s = 0;
        static int  _tr_prev_screen = -1;
        long _tr_now_s = 0;
        {
            struct timespec _tts;
            if (clock_gettime(CLOCK_BOOTTIME, &_tts) == 0) _tr_now_s = (long)_tts.tv_sec;
        }
        long _tr_gap = (_tr_last_s > 0 && _tr_now_s > _tr_last_s) ? (_tr_now_s - _tr_last_s) : 0;
        _tr_last_s = _tr_now_s;
        int _tr_wake = (m->misc.screen_on && _tr_prev_screen == 0);
        _tr_prev_screen = m->misc.screen_on ? 1 : 0;
        if (_tr_wake && m->therm.cpu_max_c > 0) {
            fsm->trend_buf[0] = fsm->trend_buf[1] = fsm->trend_buf[2] = 0;
            fsm->thermal_trend = 0;
            fsm->prev_temp = m->therm.cpu_max_c;
            fsm->warm_anchor_c = m->therm.cpu_max_c;
            fsm->warm_peak_c = m->therm.cpu_max_c;
            fsm->warm_peak_s = _tr_now_s;
            fsm->warm_lull_c = 0;
        } else if (fsm->prev_temp == 0) {
            fsm->prev_temp = m->therm.cpu_max_c;
        } else {
            int delta = m->therm.cpu_max_c - fsm->prev_temp;
            if (_tr_gap > 6) delta = (int)((long)delta * 6L / _tr_gap);
            fsm->prev_temp = m->therm.cpu_max_c;
            fsm->trend_buf[fsm->trend_idx % 3] = delta;
            fsm->trend_idx++;
            fsm->thermal_trend = fsm->trend_buf[0] + fsm->trend_buf[1] + fsm->trend_buf[2];

            fsm->thermal_trend = asb_slow_climb_trend(m->therm.cpu_max_c, _tr_now_s,
                fsm->thermal_trend, &fsm->warm_anchor_c, &fsm->warm_peak_c,
                &fsm->warm_peak_s, &fsm->warm_lull_c);
        }
    }

    if (fsm->state == ASB_STATE_GAMING) {
        int cur_max_p0 = sysfs_read_int(cpu_policy_path(0, "scaling_max_freq"), 0);
        int cur_max_p1 = sysfs_read_int(cpu_policy_path(1, "scaling_max_freq"), 0);
        if (cur_max_p0 > 0) {
            /* Ceiling-Adaptive Reshaping -- when virtual ceiling is set,
             * measure gap relative to observed ceiling, not target caps.
             * This reflects real efficiency within the available headroom. */
            int ref_p0 = (fsm->virtual_ceiling_p0 > 0) ? fsm->virtual_ceiling_p0
                         : fsm->current_caps.cpu_max[0];
            int ref_p1 = (fsm->virtual_ceiling_p1 > 0) ? fsm->virtual_ceiling_p1
                         : fsm->current_caps.cpu_max[1];
            int g0 = ref_p0 - cur_max_p0;
            int g1 = (cur_max_p1 > 0) ? (ref_p1 - cur_max_p1) : 0;
            if (g0 > 0) {
                fsm->ses_gap_p0_sum += g0;
                fsm->ses_gap_p1_sum += g1;
                fsm->ses_gap_samples++;
                if (g0 > fsm->ses_max_gap_p0) fsm->ses_max_gap_p0 = g0;
                if (g1 > fsm->ses_max_gap_p1) fsm->ses_max_gap_p1 = g1;
            }
        }
    }

    if (fsm->state_changed) {
        struct timespec now_ts;
        clock_gettime(CLOCK_MONOTONIC, &now_ts);
        long spent = (long)(now_ts.tv_sec - fsm->ses_state_enter.tv_sec);
        switch (fsm->prev_state) {
            case ASB_STATE_HEAVY:    fsm->ses_time_heavy_sec    += spent; break;
            case ASB_STATE_GAMING:   fsm->ses_time_gaming_sec   += spent; break;
            case ASB_STATE_SUSTAINED:fsm->ses_time_sustained_sec+= spent; break;
            case ASB_STATE_DEEP_IDLE:
                if (fsm_profile_tracks_idle) { fsm->bat_time_deep_idle_sec  += spent; } break;
            case ASB_STATE_LIGHT_IDLE:
                if (fsm_profile_tracks_idle) { fsm->bat_time_light_idle_sec += spent; } break;
            case ASB_STATE_MODERATE:
                if (fsm_profile_tracks_idle) { fsm->bat_time_moderate_sec   += spent; } break;
            default: break;
        }
        if (fsm_profile_tracks_idle &&
            fsm->prev_state == ASB_STATE_DEEP_IDLE &&
            fsm->state != ASB_STATE_DEEP_IDLE) {
            fsm->bat_wake_cycles++;
            /* Wake Attribution */
            if (m->misc.screen_on)
                fsm->bat_wake_screen++;
            else
                fsm->bat_wake_bg++;
        }
        if (fsm_profile_tracks_idle &&
            fsm->state == ASB_STATE_DEEP_IDLE &&
            fsm->bat_time_to_first_deep == 0 &&
            fsm->ses_start_ts > 0)
            fsm->bat_time_to_first_deep = time(NULL) - fsm->ses_start_ts;
        fsm->ses_state_enter = now_ts;

        if (fsm->state == ASB_STATE_GAMING) {
            fsm->ses_gaming_entries++;
            if (fsm->ses_time_to_first_gaming == 0 && fsm->ses_start_ts > 0)
                fsm->ses_time_to_first_gaming = time(NULL) - fsm->ses_start_ts;
        }
        if (fsm->state == ASB_STATE_SUSTAINED) {
            fsm->ses_sustained_entries++;
            if (fsm->ses_time_to_first_sus == 0 && fsm->ses_start_ts > 0)
                fsm->ses_time_to_first_sus = time(NULL) - fsm->ses_start_ts;
        }
        if (fsm_profile_is_battery &&
            g_asb_cfg.bat_suppress_gaming &&
            fsm->state == ASB_STATE_HEAVY &&
            fsm->prev_state != ASB_STATE_GAMING)
        {
        }
    }

    return fsm->caps_changed;
}
