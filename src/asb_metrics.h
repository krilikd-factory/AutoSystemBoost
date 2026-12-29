#pragma once

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/utsname.h>
#include <errno.h>
#include <time.h>
#include <math.h>
#include <dirent.h>
#include <ctype.h>
#include <sys/types.h>
#if defined(__ANDROID__)
#include <sys/system_properties.h>
#endif
#include "asb_config.h"
#include "asb_audiothreads.h"
extern asb_runtime_config_t g_asb_cfg;

#define PATH_BATT_CURRENT   "/sys/class/power_supply/battery/current_now"
#define PATH_BATT_VOLTAGE   "/sys/class/power_supply/battery/voltage_now"
#define PATH_BATT_CAPACITY  "/sys/class/power_supply/battery/capacity"
#define PATH_BATT_STATUS    "/sys/class/power_supply/battery/status"
#define PATH_BATT_TEMP      "/sys/class/power_supply/battery/temp"

#define PATH_GPU_LOAD       "/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage"
#define PATH_GPU_FREQ       "/sys/class/kgsl/kgsl-3d0/devfreq/cur_freq"
#define PATH_GPU_MAXFREQ    "/sys/class/kgsl/kgsl-3d0/devfreq/max_freq"

#define PATH_LOADAVG        "/proc/loadavg"
#define PATH_MEMINFO        "/proc/meminfo"

#define PATH_SCREEN_STATUS  "/sys/kernel/oplus_display/panel_power_status"
#define PATH_SCREEN_STATUS2 "/sys/kernel/oplus_display/disp_on_notify"
#define PATH_BACKLIGHT      "/sys/class/backlight/panel0-backlight/brightness"

#define PATH_CPU_POLICY0    "/sys/devices/system/cpu/cpufreq/policy0"
#define PATH_CPU_POLICY4    "/sys/devices/system/cpu/cpufreq/policy4"
#define PATH_CPU_POLICY6    "/sys/devices/system/cpu/cpufreq/policy6"
#define PATH_CPU_POLICY7    "/sys/devices/system/cpu/cpufreq/policy7"

#define PATH_CPU_POLICIES_DEFAULT "0,6"

/* Host fixtures may override only the base directory at compile time; device builds retain
 * the Android thermal sysfs default unchanged. */
#ifndef THERMAL_BASE
#define THERMAL_BASE        "/sys/class/thermal"
#endif
#define THERMAL_MAX_ZONES   128

#define PATH_WALT_RAVG      "/proc/sys/walt/sched_ravg_window_nr_ticks"
#define PATH_WALT_IDLE      "/proc/sys/walt/sched_idle_enough"

#define PATH_WLAN_TX        "/sys/class/net/wlan0/statistics/tx_bytes"
#define PATH_WLAN_RX        "/sys/class/net/wlan0/statistics/rx_bytes"
static long sysfs_read_long(const char *path, long def);

/* Mobile data interfaces, found by name (fix122).
 *
 * This read a fixed list - rmnet_data0..2 plus rmnet_ipa0. The internet PDN is not always on
 * those: an OP15 night (24123) moved it from rmnet_data2 to rmnet_data3 after a reconnect,
 * and from then on every byte of mobile data was invisible here - the DEEP_IDLE "download in
 * flight" gate, the screen-off radio ticks and the learner's radio share all read an idle
 * radio. MediaTek names the same interfaces ccmni*, so on a Dimensity phone none of it ever
 * saw anything. rmnet_ipa0 is the transport underneath the rmnet_data* links, not a link of
 * its own: adding it counted part of the traffic twice.
 *
 * Every rmnet_data* and ccmni* under /sys/class/net, then; the list is refreshed once a
 * minute (a directory read), and a link that goes away cannot make the rate negative. */
#ifndef ASB_NET_CLASS_DIR
#define ASB_NET_CLASS_DIR "/sys/class/net"
#endif
#define ASB_MOBILE_IF_MAX 16
static char   g_mobile_ifs[ASB_MOBILE_IF_MAX][32];
static int    g_mobile_ifs_n = 0;
static time_t g_mobile_ifs_scan = 0;
static void mobile_ifs_refresh(void) {
    time_t now = time(NULL);
    if (g_mobile_ifs_scan > 0 && now >= g_mobile_ifs_scan && now - g_mobile_ifs_scan < 60) return;
    g_mobile_ifs_scan = now;
    DIR *d = opendir(ASB_NET_CLASS_DIR);
    if (!d) return;                       /* keep the last list */
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL && n < ASB_MOBILE_IF_MAX) {
        const char *nm = e->d_name;
        if (strncmp(nm, "rmnet_data", 10) != 0 && strncmp(nm, "ccmni", 5) != 0) continue;
        size_t _ln = strlen(nm);
        if (_ln >= sizeof(g_mobile_ifs[0])) continue;
        memcpy(g_mobile_ifs[n], nm, _ln + 1);
        n++;
    }
    closedir(d);
    g_mobile_ifs_n = n;
}

static long rmnet_read_total(const char *direction) {
    /* direction = "tx_bytes" or "rx_bytes" */
    long total = 0;
    char path[256];
    mobile_ifs_refresh();
    for (int i = 0; i < g_mobile_ifs_n; i++) {
        snprintf(path, sizeof(path), ASB_NET_CLASS_DIR "/%.31s/statistics/%.15s", g_mobile_ifs[i], direction);
        long v = sysfs_read_long(path, 0);
        if (v > 0) total += v;
    }
    return total;
}

typedef struct {
    int     current_ua;
    int     voltage_uv;
    int     capacity_pct;
    int     temp_dC;
    int     charging;
    int     current_ma;
} asb_battery_t;

typedef struct {
    int     load_pct;
    int     load_valid;          /* 1 only when a backend reports a 0..100 utilisation value */
    long    cur_freq_hz;
    long    max_freq_hz;
} asb_gpu_t;

typedef struct {
    float   load1;
    float   load5;
    int     cur_freq[3];
    int     max_freq[3];
    /* Share of the time since the previous tick that the CPU was NOT suspended, 0-100
     * (CLOCK_MONOTONIC delta over CLOCK_BOOTTIME delta). -1 until two ticks exist. */
    int     awake_tick_pct;
} asb_cpu_t;

typedef struct {
    int     cpu_max_c;
    int     gpu_temp_c;
    int     skin_temp_c;           /* literal shell (front/frame/back) */
    int     surface_hotspot_c;     /* hottest body-adjacent zone (sys-therm-6 etc) */
    int     board_temp_c;          /* explicit board_temp for long-gaming heat analysis */
    time_t  secondary_read_epoch; /* all three secondary channels sampled in one pass */
    int     independent_surface;
    int     throttling;     /* real thermal: temp >= threshold */
    int     soft_clamp;     /* vendor advisory: headroom < soft_pct */
    int     hard_clamp;     /* vendor actionable: headroom < hard_pct */
    int     temp_valid;     /* 1=fresh read, 0=stale/skipped */
    int     temp_age_s;     /* seconds since last real thermal read */
    /* when temp_valid=0, this records WHY for diagnostic clarity.
     * Values: "ok", "no_zone", "read_fail", "stale", "raw_too_low", "init", "fb_used" */
    char    temp_invalid_reason[16];
    int     perf_cap_p0;    /* kernel-allowed max freq for policy0 (kHz) */
    int     perf_cap_p6;    /* kernel-allowed max freq for policy6 (kHz) */
    int     headroom_pct;   /* thermal headroom: 100=full, 0=fully throttled */
    int     headroom_valid; /* 1=real read, 0=skipped or failed */
    char    headroom_invalid_reason[16];  /* "ok","stuck_100","read_fail","no_iface" */
    int     used_fallback;  /* 1 if this tick used fallback CPU zone instead of primary */
    int     fallback_just_flipped; /* 1 for one tick when used_fallback state flips */
    /*
     * GPU vendor thermal cap (KGSL pwrlevel).
     */
    int     gpu_thermal_pwrlevel;
    int     gpu_thermal_pwrlevel_active;  /* 1 = vendor capping above our write */
    /* How much the control sensor can be trusted: 2 = corroborated by peers, 1 = the only
       reading we have, 0 = none. Published so the FSM can slow down rather than act on a
       disputed number - a field snapshot shows confidence 1/2 with socd rejected as
       nonsense (raw value 3) and three peers spread over 35-41 degC. */
    int     source_confidence;
} asb_thermal_t;

typedef struct {
    int     screen_on;
    long    wlan_tx_bps;
    long    wlan_rx_bps;
    /* radio-aware -- mobile data activity */
    long    rmnet_tx_bps;
    long    rmnet_rx_bps;
    /* 1 = the camera pipeline is streaming (preview, capture or video).
     * Derived from the camera HAL provider's own CPU time, so it covers every
     * camera app rather than a package list, and it needs no permissions. */
    int     camera_active;
    /* What kind of app is in front, as classified by the Smart package table. Filled by
     * the governor each tick; 0 when package detection is unavailable. */
    int     app_hint;
    /* 1 = a root manager / WebUI host is in front: its animated pages never count as a game. */
    int     app_no_gpu_latch;
} asb_misc_t;

typedef struct {
    asb_battery_t   bat;
    asb_gpu_t       gpu;
    asb_cpu_t       cpu;
    asb_thermal_t   therm;
    asb_misc_t      misc;
    struct timespec ts;
} asb_metrics_t;

static inline int sysfs_read_int(const char *path, int def) {
    char buf[32];
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return def;
    int n = (int)read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return def;
    buf[n] = '\0';
    return (int)strtol(buf, NULL, 10);
}

/* Read a cgroup cpu.uclamp.max / cpu.uclamp.min node as a whole percentage.
 *
 * These nodes are not plain integers. The kernel prints "35.00" for a set value and the
 * literal word "max" for 100 - including right after a write of 100. sysfs_read_int runs
 * strtol, which parses no digits from "max" and returns 0, not the default. Anything that
 * saved a uclamp value that way and wrote it back later restored 0: an empty clamp, which
 * tells the scheduler the tasks may request no CPU at all.
 *
 * The camera guard saves all three tiers on entry and restores them on exit, so a tier
 * that read "max" when the camera opened (a performance profile, or any tier left at 100)
 * was written to 0 when the camera closed. This returns 100 for "max", the integer part
 * of "35.00", and def when the node is missing or unreadable. */
static inline int uclamp_read_pct(const char *path, int def) {
    char buf[32];
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return def;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return def;
    buf[n] = '\0';
    const char *q = buf;
    while (*q == ' ' || *q == '\t') q++;
    if (strncmp(q, "max", 3) == 0) return 100;
    if (*q < '0' || *q > '9') return def;
    long v = strtol(q, NULL, 10);
    if (v < 0 || v > 100) return def;
    return (int)v;
}

static inline long sysfs_read_long(const char *path, long def) {
    char buf[32];
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return def;
    int n = (int)read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return def;
    buf[n] = '\0';
    return strtol(buf, NULL, 10);
}

static inline int sysfs_read_str(const char *path, char *out, int maxlen) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    int n = (int)read(fd, out, (size_t)(maxlen - 1));
    close(fd);
    if (n > 0) {
        out[n] = '\0';
        /* strip trailing newline/CR/space. sysfs text nodes almost
         * always end with '\n' which breaks JSON embedding downstream. */
        while (n > 0 && (out[n-1] == '\n' || out[n-1] == '\r' || out[n-1] == ' ')) {
            out[--n] = '\0';
        }
        return n;
    }
    return -1;
}

static const char *g_batt_current_paths[] = {
    "/sys/class/power_supply/battery/current_now",
    "/sys/class/power_supply/bms/current_now",
    "/sys/class/power_supply/Battery/current_now",
    NULL
};
static int g_batt_current_path_idx = -1;

static int metrics_find_batt_current_path(void) {
    if (g_batt_current_path_idx >= 0) return g_batt_current_path_idx;
    for (int i = 0; g_batt_current_paths[i]; i++) {
        int fd = open(g_batt_current_paths[i], O_RDONLY | O_CLOEXEC);
        if (fd >= 0) { close(fd); g_batt_current_path_idx = i; return i; }
    }
    return -1;
}

static int g_batt_cur_unit = 0;
static int g_batt_cur_samples = 0;
static long g_batt_cur_peak = 0;

static int asb_batt_current_to_ma(long raw) {
    long a = labs(raw);
    if (g_batt_cur_unit == 0) {
        if (a > g_batt_cur_peak) g_batt_cur_peak = a;
        if (a >= 100000) g_batt_cur_unit = 1;
        else {
            g_batt_cur_samples++;
            /* A low peak is not proof of milliamps.
             *
             * 50000 was chosen as "no phone draws less than 50 mA", and that is true of a
             * phone in use - but not of one asleep, which sits at 10-30 mA. A module that
             * starts while the phone is idle sees thirty samples under the threshold and
             * concludes the node reports milliamps. From then on 20000 uA is read as
             * 20000 mA: three battery capacities per hour, on a device drawing 20.
             *
             * The extra condition is a sanity check on the CONCLUSION rather than on the
             * samples. If these really were milliamps, the peak would be a plausible
             * current for a phone - tens to hundreds. A peak of 20000 in milliamps is
             * 20 amps, which no phone draws, so the milliamp reading must be wrong.
             *
             * 5000 as the ceiling: a phone can pull 5 A while fast-charging, and nothing
             * legitimate goes above that. */
            if (g_batt_cur_samples >= 30 && g_batt_cur_peak > 0 &&
                g_batt_cur_peak < 50000 && g_batt_cur_peak <= 5000) {
                g_batt_cur_unit = 2;
            }
        }
    }
    if (g_batt_cur_unit == 2) return (int)(a > 100000 ? 0 : a);
    return (int)(a / 1000);
}

/* Set by the governor while Quiet Night is economising a tick. Declared here because the
 * probes it guards live in this header; defined in asb_governor.c. */
extern int g_qn_skip_this_tick;

/* Which power_supply node supplied the current reading this tick. */
static char g_batt_current_source[24] = "unknown";

/* 1 when any external supply reports online: USB, mains, wireless. The node set is found
 * once and cached, so a tick costs one or two small reads - and only on devices whose
 * battery status is unusable, since an explicit status is checked first. */
static int asb_supply_online(void) {
    static const char *cand[] = {
        "/sys/class/power_supply/usb/online",
        "/sys/class/power_supply/ac/online",
        "/sys/class/power_supply/dc/online",
        "/sys/class/power_supply/wireless/online",
        "/sys/class/power_supply/wls/online",
        "/sys/class/power_supply/pc_port/online",
        NULL
    };
    static int  probed = 0;
    static int  have[8];
    if (!probed) {
        for (int i = 0; cand[i]; i++) have[i] = (access(cand[i], R_OK) == 0);
        probed = 1;
    }
    for (int i = 0; cand[i]; i++)
        if (have[i] && sysfs_read_int(cand[i], 0) == 1) return 1;
    return 0;
}

static void metrics_read_battery(asb_battery_t *b) {
    /* Quiet Night: reuse last tick's numbers instead of touching power_supply.
     *
     * Four sysfs reads per tick, on a phone that is asleep and whose battery state cannot
     * have moved meaningfully in five seconds. The previous values stay in *b because the
     * caller keeps the struct between ticks, so consumers see a slightly stale figure
     * rather than a zeroed one - which matters, since zero here reads as "on charger".
     */
    if (g_qn_skip_this_tick) return;

    int idx = metrics_find_batt_current_path();
    if (idx >= 0) {
        b->current_ua = sysfs_read_int(g_batt_current_paths[idx], 0);
        /* P0-4: remember WHICH source answered.
         *
         * The paths are tried in order and differ in meaning: current_now is instantaneous
         * and noisy, current_avg is already smoothed by the gauge, and a vendor bms node
         * may be either. A %/h figure derived from one is not the same claim as the same
         * figure derived from another, and the report presented them identically. */
        snprintf(g_batt_current_source, sizeof(g_batt_current_source), "%s",
                 strstr(g_batt_current_paths[idx], "current_avg") ? "current_avg" :
                 strstr(g_batt_current_paths[idx], "bms")         ? "vendor_bms"  :
                                                                    "current_now");
    } else {
        b->current_ua = 0;
    }
    b->voltage_uv   = sysfs_read_int(PATH_BATT_VOLTAGE, 3800000);
    b->capacity_pct = sysfs_read_int(PATH_BATT_CAPACITY, 50);
    b->temp_dC      = sysfs_read_int(PATH_BATT_TEMP, 250);
    b->current_ma   = asb_batt_current_to_ma(b->current_ua);

    char st[16] = {0};
    sysfs_read_str(PATH_BATT_STATUS, st, sizeof(st));
    /* Charging state that survives a battery driver which does not report it.
     *
     * This read only st[0] == 'C'. On OxygenOS 16 / OnePlus 15 the battery status node
     * reads "Unknown" in every state, so charging was ALWAYS 0: the governor never knew
     * the phone was on a charger. And because asb_batt_current_to_ma keeps only the
     * magnitude of the current, every "ma_valid = current_ma > 0 && !charging" test then
     * treated the CHARGING current as DISCHARGE current - Smart's drain model and the
     * high-current comfort logic would both have run on charger current.
     *
     * "Full" was also read as not charging, though it means plugged in with a full battery.
     *
     * Order: an explicit status wins (Charging/Full -> 1, Discharging -> 0); only when the
     * driver says nothing useful are the supplies asked directly. A device with neither
     * keeps the old result, 0, so nothing regresses.
     *
     * "Not charging" asks the supplies too (fix148): it is what OnePlus battery protection
     * reports while it parks the level at 80% with the cable in. Read as "on battery", a
     * CPH2769 night held at 80% for 209 minutes at 0 mA was a screen-off window with no
     * drain - the off-screen learner averages exactly such windows into its idle figure. */
    if (st[0] == 'C' || st[0] == 'F')      b->charging = 1;
    else if (st[0] == 'D')                 b->charging = 0;
    else                                   b->charging = asb_supply_online();
}

static char g_metrics_gpu_freq_path[160]    = {0};
static char g_metrics_gpu_maxfreq_path[160] = {0};
static char g_metrics_gpu_load_path[160]    = {0};
static int  g_metrics_gpu_paths_ready       = 0;

/* Only inspect generic devfreq directories whose own name identifies a graphics device.
 * Never guess from an arbitrary devfreq node: memory, ISP and NPU nodes expose the same
 * max_freq filenames but must not be reported as GPU telemetry. */
static int metrics_gpu_devfreq_name_is_graphics(const char *name) {
    if (!name || !*name) return 0;
    char lower[128]; size_t n = strlen(name);
    if (n >= sizeof(lower)) n = sizeof(lower) - 1;
    for (size_t i = 0; i < n; i++) lower[i] = (char)tolower((unsigned char)name[i]);
    lower[n] = '\0';
    return strstr(lower, "gpu") || strstr(lower, "mali") ||
           strstr(lower, "kgsl") || strstr(lower, "adreno") ||
           strstr(lower, "powervr") || strstr(lower, "xclipse");
}

static void metrics_discover_generic_gpu_devfreq(void) {
    DIR *dir = opendir("/sys/class/devfreq");
    if (!dir) return;
    struct dirent *de;
    while ((de = readdir(dir)) != NULL) {
        if (de->d_name[0] == '.' || !metrics_gpu_devfreq_name_is_graphics(de->d_name)) continue;
        char cur[160], max[160], load[160];
        if (snprintf(cur, sizeof(cur), "/sys/class/devfreq/%s/cur_freq", de->d_name) >= (int)sizeof(cur)) continue;
        if (snprintf(max, sizeof(max), "/sys/class/devfreq/%s/max_freq", de->d_name) >= (int)sizeof(max)) continue;
        if (snprintf(load, sizeof(load), "/sys/class/devfreq/%s/load", de->d_name) >= (int)sizeof(load)) continue;
        if (!g_metrics_gpu_freq_path[0] && access(cur, R_OK) == 0)
            snprintf(g_metrics_gpu_freq_path, sizeof(g_metrics_gpu_freq_path), "%s", cur);
        if (!g_metrics_gpu_maxfreq_path[0] && access(max, R_OK) == 0)
            snprintf(g_metrics_gpu_maxfreq_path, sizeof(g_metrics_gpu_maxfreq_path), "%s", max);
        if (!g_metrics_gpu_load_path[0] && access(load, R_OK) == 0)
            snprintf(g_metrics_gpu_load_path, sizeof(g_metrics_gpu_load_path), "%s", load);
        if (g_metrics_gpu_freq_path[0] && g_metrics_gpu_maxfreq_path[0]) break;
    }
    closedir(dir);
}

static void metrics_discover_gpu_paths(void) {
    if (g_metrics_gpu_paths_ready) return;

    /* MediaTek GED (fix123): a Mali devfreq node has no load file, so on a Dimensity
     * OnePlus the GPU read 0% busy forever - no HEAVY or GAMING by GPU, a game held on
     * the CPU ladder. GED publishes the same figure: "loading idle block" (the first
     * number is the busy share) or a bare percentage in the module parameter. */
    static const char *load_candidates[] = {
        "/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage",
        "/sys/kernel/ged/hal/gpu_utilization",
        "/sys/module/ged/parameters/gpu_loading",
        NULL
    };
    static const char *cur_freq_candidates[] = {
        "/sys/class/kgsl/kgsl-3d0/devfreq/cur_freq",
        "/sys/class/devfreq/3d00000.qcom,kgsl-3d0/cur_freq",
        "/sys/class/devfreq/3d00000.qcom,gpu/cur_freq",
        "/sys/class/kgsl/kgsl-3d0/gpuclk",
        NULL
    };
    static const char *max_freq_candidates[] = {
        "/sys/class/kgsl/kgsl-3d0/devfreq/max_freq",
        "/sys/class/devfreq/3d00000.qcom,kgsl-3d0/max_freq",
        "/sys/class/devfreq/3d00000.qcom,gpu/max_freq",
        "/sys/class/kgsl/kgsl-3d0/max_gpuclk",
        NULL
    };

    for (int i = 0; load_candidates[i]; i++) {
        if (access(load_candidates[i], R_OK) == 0) {
            snprintf(g_metrics_gpu_load_path, sizeof(g_metrics_gpu_load_path),
                     "%s", load_candidates[i]);
            break;
        }
    }
    for (int i = 0; cur_freq_candidates[i]; i++) {
        int fd = open(cur_freq_candidates[i], O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            close(fd);
            snprintf(g_metrics_gpu_freq_path, sizeof(g_metrics_gpu_freq_path),
                     "%s", cur_freq_candidates[i]);
            break;
        }
    }
    for (int i = 0; max_freq_candidates[i]; i++) {
        int fd = open(max_freq_candidates[i], O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            close(fd);
            snprintf(g_metrics_gpu_maxfreq_path, sizeof(g_metrics_gpu_maxfreq_path),
                     "%s", max_freq_candidates[i]);
            break;
        }
    }
    /* Standard devfreq GPUs (Mali, PowerVR, Xclipse and vendor-neutral nodes) are
     * discovered only by an explicit graphics name. KGSL stays preferred above. */
    if (!g_metrics_gpu_freq_path[0] || !g_metrics_gpu_maxfreq_path[0])
        metrics_discover_generic_gpu_devfreq();
    g_metrics_gpu_paths_ready = 1;
}

static void metrics_read_gpu(asb_gpu_t *g) {
    metrics_discover_gpu_paths();
    int load = g_metrics_gpu_load_path[0]
               ? sysfs_read_int(g_metrics_gpu_load_path, -1) : -1;
    g->load_valid = (load >= 0 && load <= 100) ? 1 : 0;
    g->load_pct = g->load_valid ? load : 0;
    g->cur_freq_hz = g_metrics_gpu_freq_path[0]
                     ? sysfs_read_long(g_metrics_gpu_freq_path, 0) : 0;
    g->max_freq_hz = g_metrics_gpu_maxfreq_path[0]
                     ? sysfs_read_long(g_metrics_gpu_maxfreq_path, 0) : 0;
    if (g->cur_freq_hz < 0) g->cur_freq_hz = 0;
    if (g->max_freq_hz < 0) g->max_freq_hz = 0;
}

static int g_cpu_policy_ids[3]   = {0, 6, -1};
/*
 * Every physical cpufreq policy id discovered (OP12 has 4: 0,2,5,7), plus the slot
 * (0=little,1=big,2=prime) each one is governed by.
 * Lets the writer apply a slot's cap to ALL clusters that belong to it, not just the
 * representative one — without this, OP12's second big cluster (policy2 or policy5) stays
 * unmanaged and pinned low in battery mode.
 */
static int g_cpu_all_ids[16];
static int g_cpu_all_slot[16];
static int g_cpu_all_hwmax[16];
static int g_cpu_all_count = 0;
static int g_cpu_policy_count    = 0;
/*
 * Real cpuinfo_max_freq (kHz) for each of the 3 logical slots, captured during topology
 * discovery.
 * the battery FLOOR of 921600 is 21% of OP13's prime, so when smart mode or the thermal net
 * pulls to the floor the UI freezes.
 */
static int g_cpu_slot_hwmax[3] = {0, 0, 0};
/* Lowest frequency each cluster can actually run.
 *
 * Needed for the cooldown clamp: a phone that goes to sleep hot spends the night shedding
 * heat, and the idle rail - sized for a cool phone - is nowhere near the floor the silicon
 * offers. A captured OP13 reports policy7 min=787200 against an idle rail of 883200, and
 * the little cluster can reach 499200. Reading the real minimum means the clamp asks for
 * something the hardware will accept rather than a number we invented. */
static int g_cpu_slot_hwmin[3] = {0, 0, 0};
#define ASB_BOUNDS_REF_HWMAX_LITTLE 2035200  /* SM8650 policy0 reference */
#define ASB_BOUNDS_REF_HWMAX_BIG    3302400  /* SM8650 policy7 reference */
static void cpu_capture_slot_hwmax(void);

static void cpu_topology_discover(void) {
    if (g_cpu_policy_count > 0) return;

    /*
     * Dynamically enumerate the real cpufreq policies instead of assuming a fixed layout.
     * The old code only knew policy6 (->{0,6}) or a {0,4,7} fallback — neither matches OP12,
     * so its big clusters policy2 and policy5 were never managed and stayed pinned near their
     * minimum in the battery profile, which is exactly the "phone is unusable in battery mode"
     * sluggishness.
     */
    int found[16]; int nf = 0;
    for (int p = 0; p < 16 && nf < 16; p++) {
        char path[128];
        snprintf(path, sizeof(path),
                 "/sys/devices/system/cpu/cpufreq/policy%d/scaling_max_freq", p);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) { close(fd); found[nf++] = p; }
    }

    /* Policy IDs are CPU-number based implementation details, not a portable little→prime
     * ordering contract. Classify the discovered policies by their actual hardware ceiling
     * before assigning logical ASB slots; this covers SoCs whose cpufreq policy directories
     * are exposed in a non-frequency order. */
    int found_hwmax[16] = {0};
    for (int i = 0; i < nf; i++) {
        char path[128], b[32] = {0};
        snprintf(path, sizeof(path),
                 "/sys/devices/system/cpu/cpufreq/policy%d/cpuinfo_max_freq", found[i]);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            ssize_t n = read(fd, b, sizeof(b) - 1);
            close(fd);
            if (n > 0) found_hwmax[i] = atoi(b);
        }
        if (found_hwmax[i] <= 0) {
            snprintf(path, sizeof(path),
                     "/sys/devices/system/cpu/cpufreq/policy%d/scaling_max_freq", found[i]);
            fd = open(path, O_RDONLY | O_CLOEXEC);
            if (fd >= 0) {
                ssize_t n = read(fd, b, sizeof(b) - 1);
                close(fd);
                if (n > 0) found_hwmax[i] = atoi(b);
            }
        }
    }
    for (int i = 0; i < nf - 1; i++) {
        for (int j = i + 1; j < nf; j++) {
            if (found_hwmax[j] < found_hwmax[i] ||
                (found_hwmax[j] == found_hwmax[i] && found[j] < found[i])) {
                int ti = found[i]; found[i] = found[j]; found[j] = ti;
                ti = found_hwmax[i]; found_hwmax[i] = found_hwmax[j]; found_hwmax[j] = ti;
            }
        }
    }

    if (nf <= 0) {
        /* nothing found — keep the old safe default */
        g_cpu_policy_ids[0] = 0;
        g_cpu_policy_ids[1] = 6;
        g_cpu_policy_ids[2] = -1;
        g_cpu_policy_count  = 2;
        cpu_capture_slot_hwmax();
        return;
    }
    if (nf == 1) {
        g_cpu_policy_ids[0] = found[0];
        g_cpu_policy_ids[1] = -1;
        g_cpu_policy_ids[2] = -1;
        g_cpu_policy_count  = 1;
        cpu_capture_slot_hwmax();
        return;
    }
    if (nf == 2) {
        g_cpu_policy_ids[0] = found[0];
        g_cpu_policy_ids[1] = found[1];
        g_cpu_policy_ids[2] = -1;
        g_cpu_policy_count  = 2;
        g_cpu_all_ids[0] = found[0]; g_cpu_all_slot[0] = 0; g_cpu_all_hwmax[0] = found_hwmax[0];
        g_cpu_all_ids[1] = found[1]; g_cpu_all_slot[1] = 1; g_cpu_all_hwmax[1] = found_hwmax[1];
        g_cpu_all_count = 2;
        cpu_capture_slot_hwmax();
        return;
    }
    /*
     * 3+ clusters (OP12 has 4): policies have already been ordered by hardware max, so
     * slot0=little(first), slot2=prime(last), slot1=the strongest middle cluster. This keeps
     * the logical mapping correct even when policy directory numbers are not ordered by OPP.
     */
    int first = found[0];
    int last  = found[nf - 1];
    int mid   = found[1];
    int mid_best = -1;
    for (int i = 1; i < nf - 1; i++) {
        char path[128];
        snprintf(path, sizeof(path),
                 "/sys/devices/system/cpu/cpufreq/policy%d/cpuinfo_max_freq",
                 found[i]);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        char b[32] = {0};
        int n = (int)read(fd, b, sizeof(b) - 1); close(fd);
        if (n > 0) { int v = atoi(b); if (v > mid_best) { mid_best = v; mid = found[i]; } }
    }
    g_cpu_policy_ids[0] = first;
    g_cpu_policy_ids[1] = mid;
    g_cpu_policy_ids[2] = last;
    g_cpu_policy_count  = 3;

    /*
     * Record EVERY physical policy and which slot governs it, so the writer can mirror a
     * slot's cap onto all clusters it represents.
     */
    g_cpu_all_count = 0;
    for (int i = 0; i < nf && g_cpu_all_count < 16; i++) {
        int slot;
        if (found[i] == first)      slot = 0;
        else if (found[i] == last)  slot = 2;
        else                        slot = 1;
        g_cpu_all_ids[g_cpu_all_count]  = found[i];
        g_cpu_all_slot[g_cpu_all_count] = slot;
        g_cpu_all_hwmax[g_cpu_all_count] = found_hwmax[i];
        g_cpu_all_count++;
    }
    cpu_capture_slot_hwmax();
}

/* Fill g_cpu_slot_hwmax[] from each slot's representative policy. Safe to call
 * after g_cpu_policy_ids[] is set. */
static void cpu_capture_slot_hwmax(void) {
    for (int s = 0; s < 3; s++) {
        g_cpu_slot_hwmax[s] = 0;
        if (g_cpu_policy_ids[s] < 0) continue;
        char path[128];
        snprintf(path, sizeof(path),
                 "/sys/devices/system/cpu/cpufreq/policy%d/cpuinfo_max_freq",
                 g_cpu_policy_ids[s]);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        char b[32] = {0};
        int n = (int)read(fd, b, sizeof(b) - 1); close(fd);
        if (n > 0) g_cpu_slot_hwmax[s] = atoi(b);
    
    /* Lowest OPP the cluster offers, read in the same pass.
     *
     * One extra open per cluster, once per boot, and it is what makes an active cooldown
     * possible: the idle rail is sized for a cool phone, while the silicon on a captured
     * OP13 reaches 787200 on the prime and 499200 on the little cluster. Without the real
     * number a cooldown clamp would be guessing at a frequency the hardware may refuse. */
    g_cpu_slot_hwmin[s] = 0;
    snprintf(path, sizeof(path),
             "/sys/devices/system/cpu/cpufreq/policy%d/cpuinfo_min_freq",
             g_cpu_policy_ids[s]);
    fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
      char lb[32] = {0};
      int ln = (int)read(fd, lb, sizeof(lb) - 1); close(fd);
      if (ln > 0) {
        int lo = atoi(lb);
        if (lo > 0 && lo < g_cpu_slot_hwmax[s]) g_cpu_slot_hwmin[s] = lo;
      }
    }
    }
}

/* What ASB itself last registered with msm_performance, per slot. Filled by the writer
 * (asb_writer.h is included after this file). The headroom reader below needs it: the
 * msm_performance node holds ASB's OWN boost-time ceilings as well as the vendor's, and a
 * headroom computed from our own cap is not a "kernel thermal cap". */
static int g_asb_msm_written[3] = {0, 0, 0};

/* Linux CPU -> ASB slot (0 little, 1 big/mid, 2 prime), from every discovered policy's
 * related_cpus. -1 = not part of any managed policy. Built once, after topology discovery. */
static int g_cpu_to_slot[16];
static int g_cpu_to_slot_ready = 0;
static void cpu_to_slot_build(void) {
    int any = 0;
    for (int c = 0; c < 16; c++) g_cpu_to_slot[c] = -1;
    for (int i = 0; i < g_cpu_all_count && i < 16; i++) {
        char path[128], buf[128] = {0};
        snprintf(path, sizeof(path),
                 "/sys/devices/system/cpu/cpufreq/policy%d/related_cpus", g_cpu_all_ids[i]);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        ssize_t n = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (n <= 0) continue;
        char *p = buf;
        while (*p) {
            char *end = NULL;
            long id = strtol(p, &end, 10);
            if (end == p) { p++; continue; }
            if (id >= 0 && id < 16 && g_cpu_all_slot[i] >= 0 && g_cpu_all_slot[i] <= 2) {
                g_cpu_to_slot[id] = g_cpu_all_slot[i];
                any = 1;
            }
            p = end;
        }
    }
    g_cpu_to_slot_ready = any;
}
static int cpu_slot_of(int cpu) {
    if (cpu < 0 || cpu >= 16) return -1;
    if (!g_cpu_to_slot_ready) cpu_to_slot_build();
    return g_cpu_to_slot_ready ? g_cpu_to_slot[cpu] : -1;
}

/* msm_performance reports caps by Linux CPU number, not logical ASB slot. Never
 * divide a CPU-0 cap by slot-0 max until the discovered policy confirms that CPU 0
 * actually belongs there; policy numbering is not a portable topology contract. */
static int cpu_slot_contains_cpu(int slot, int cpu) {
    if (slot < 0 || slot > 2 || cpu < 0 || g_cpu_policy_ids[slot] < 0) return 0;
    char path[128], buf[128] = {0};
    snprintf(path, sizeof(path),
             "/sys/devices/system/cpu/cpufreq/policy%d/related_cpus",
             g_cpu_policy_ids[slot]);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return 0;
    char *p = buf;
    while (*p) {
        char *end = NULL;
        long id = strtol(p, &end, 10);
        if (end != p && id == cpu) return 1;
        if (end == p) p++;
        else p = end;
    }
    return 0;
}

static int metrics_headroom_pct_from_cap(int cap_khz, int hwmax_khz, int *out_pct) {
    if (!out_pct || cap_khz <= 0 || hwmax_khz <= 0) return -1;
    long pct = (long)cap_khz * 100L / hwmax_khz;
    if (pct < 0) pct = 0;
    if (pct > 100) pct = 100;
    *out_pct = (int)pct;
    return 0;
}

/*
 * Scale an absolute bound (authored against the SM8650 reference) to this device's real
 * silicon for the given slot.
 */
/* Clamp a floor into what this cluster can actually do, without scaling it.
 *
 * Counterpart to asb_bounds_scale: ceilings scale with the hardware, floors do not. The
 * only per-device adjustment a floor needs is "not below the lowest step that exists" -
 * and cpufreq would round it up anyway, so stating it here keeps the request honest. */
static int asb_bounds_clamp_floor(int slot, int kHz) {
    if (kHz <= 0 || slot < 0 || slot > 2) return kHz;
    int hw = g_cpu_slot_hwmax[slot];
    /* Never above the cluster ceiling: a floor that exceeds hw_max is meaningless and the
     * kernel would silently pin it there. */
    if (hw > 0 && kHz > hw) kHz = hw;
    return kHz;
}

static int asb_bounds_scale(int slot, int kHz) {
    if (kHz <= 0 || slot < 0 || slot > 2) return kHz;
    int hw = g_cpu_slot_hwmax[slot];
    if (hw <= 0) return kHz;
    int ref = (slot == 0) ? ASB_BOUNDS_REF_HWMAX_LITTLE : ASB_BOUNDS_REF_HWMAX_BIG;
    if (ref <= 0) return kHz;
    long scaled = (long)kHz * hw / ref;
    if (scaled > hw) scaled = hw;          /* never exceed the cluster ceiling */
    if (scaled < 300000) scaled = 300000;  /* never below a sane floor */
    return (int)scaled;
}

static const char *cpu_policy_path(int slot, const char *file) {
    /* Eight slots, not four.
     *
     * The caller gets a pointer into a rotating buffer, so every result stays valid only
     * until the ring wraps. With four slots, four calls in one expression fill it exactly -
     * and asb_governor.c:2318 does precisely that. One more call anywhere in the same
     * statement, on any device with more clusters than the one it was written for, and the
     * first pointer starts reading a path built for a different policy.
     *
     * Nothing about that fails loudly: it produces a valid path to the wrong node. Eight
     * gives room for the widest expression in the tree plus the same again. */
    static char buf[8][128];
    static int idx = 0;
    idx = (idx + 1) & 7;
    if (g_cpu_policy_ids[slot] < 0) { buf[idx][0] =  0;    return buf[idx]; }
    snprintf(buf[idx], sizeof(buf[idx]),
             "/sys/devices/system/cpu/cpufreq/policy%d/%s",
             g_cpu_policy_ids[slot], file);
    return buf[idx];
}

static void metrics_read_cpu(asb_cpu_t *c) {
    cpu_topology_discover();

    char buf[64] = {0};
    sysfs_read_str(PATH_LOADAVG, buf, sizeof(buf));
    sscanf(buf, "%f %f", &c->load1, &c->load5);

    /* Was the CPU actually up since the last tick?
     *
     * loadavg cannot answer that on these kernels: it counts tasks in uninterruptible sleep
     * (modem, IPC and storage waiters that never use a cycle) and it is frozen across
     * suspend, so it reads whatever it was at the last wake. A OnePlus 15 night capture had
     * load1 at 40-112 while the phone was suspended 96% of the time, and the screen-off
     * "real work" rule promoted DEEP_IDLE to LIGHT_IDLE on that number for hours. Idle
     * loadavg also differs per kernel (5-15 on SM8650, 4-25 on SM8850), so a fixed
     * threshold alone is not portable. Monotonic time stops in suspend and boottime does
     * not; their ratio is the awake share, the same measure the night awake% uses. */
    {
        static long _last_mono = 0, _last_boot = 0;
        struct timespec _ts;
        long _mono = 0, _boot = 0;
        if (clock_gettime(CLOCK_MONOTONIC, &_ts) == 0) _mono = (long)_ts.tv_sec * 1000L + _ts.tv_nsec / 1000000L;
        if (clock_gettime(CLOCK_BOOTTIME, &_ts) == 0)  _boot = (long)_ts.tv_sec * 1000L + _ts.tv_nsec / 1000000L;
        c->awake_tick_pct = -1;
        if (_last_boot > 0 && _boot > _last_boot && _mono >= _last_mono) {
            long _db = _boot - _last_boot, _dm = _mono - _last_mono;
            if (_db >= 1000) {   /* a sub-second gap says nothing about suspend */
                long _p = (_dm * 100L) / _db;
                c->awake_tick_pct = (int)(_p > 100 ? 100 : _p);
            }
        }
        _last_mono = _mono; _last_boot = _boot;
    }

    const char *cur_paths[3] = {
        cpu_policy_path(0, "scaling_cur_freq"),
        cpu_policy_path(1, "scaling_cur_freq"),
        (g_cpu_policy_ids[2] >= 0) ? cpu_policy_path(2, "scaling_cur_freq") : "",
    };
    const char *max_paths[3] = {
        cpu_policy_path(0, "scaling_max_freq"),
        cpu_policy_path(1, "scaling_max_freq"),
        (g_cpu_policy_ids[2] >= 0) ? cpu_policy_path(2, "scaling_max_freq") : "",
    };
    for (int i = 0; i < 3; i++) {
        int v = sysfs_read_int(cur_paths[i], 0);
        c->cur_freq[i] = v / 1000;
        v = sysfs_read_int(max_paths[i], 0);
        c->max_freq[i] = v / 1000;
    }
}

/* How far above the per-core median socd may read before it is treated as a scale
 * mismatch rather than a hotspot.
 *
 * A die sensor legitimately runs hotter than the cores around it - 10-15C under sustained
 * load is normal, and rejecting that would throw away the earliest warning the phone has.
 * 25C sits above any plausible hotspot delta and far below the 55C gap seen in the capture
 * that prompted this, so a real hotspot is never mistaken for a broken sensor.
 */
#define ASB_SOCD_MAX_ABOVE_PEERS_C 25

/* Confidence in the current thermal control source: 0 unknown, 1 low (derived or
 * unvalidated), 2 cross-checked against peers. */
static int g_thermal_source_confidence = 0;
/* CPU peer zones of the last discovery, for the runtime confidence re-check (fix129). */
static int g_thermal_cpu_peer_z[24];
static int g_thermal_cpu_peer_n = 0;
static time_t g_thermal_conf_recheck_ts = 0;
static unsigned long g_thermal_conf_promotions = 0;

static int g_thermal_cpu_zone     = -1;
static int g_thermal_skin_zone    = -1;  /* literal shell_front/frame/back only */
static int g_thermal_surface_zone = -1;  /* hottest body-adjacent zone (sys-therm-6 etc) */
static int g_surface_from_skin = 0;        /* 1 = no surface/board zone, shell sensor stands in */
/* V66 dev12: a surface zone that never moves, remembered across boots (see the reader). */
#ifndef ASB_SURFACE_PIN_FILE
#define ASB_SURFACE_PIN_FILE "/data/adb/asb/surface_pinned"
#endif
/* P7: the control (CPU) zone the autoselect settled on, remembered per build so the same
 * enter point is enforced against the same zone across boots. Keyed exactly like the surface
 * pin (asb_build_hash() = kernel release + ROM fingerprint, plus the zone count). */
#ifndef ASB_CPU_PIN_FILE
#define ASB_CPU_PIN_FILE "/data/adb/asb/cpu_zone_pinned"
#endif
static int g_cpu_pin_checked = 0;                   /* the pin is read once per daemon start */
static unsigned long g_thermal_cpu_pin_changes = 0; /* autoselect differed from the pin this session */
static char g_thermal_surface_type[32] = "";
static int g_thermal_zones_seen = 0;       /* zones with a readable type at the last discovery */
static int g_thermal_surface_named = 0;    /* of those, zones carrying a surface-channel name (read or not) */
static int g_surface_pinned = 0;           /* 1 = the zone is pinned: the surface follows the board */
static int g_surface_pin_c = 0;            /* the value it sits at */
static int g_surface_pin_boot = 0;         /* 1 = known from an earlier boot, not re-learned */
static unsigned long g_surface_pin_revived = 0;
static int    g_surf_lo = 1000, g_surf_hi = -1000, g_surf_blo = 1000, g_surf_bhi = -1000;
static int    g_surf_ticks = 0, g_surf_boot_checked = 0;
static time_t g_surf_t0 = 0;
/* The build a learned verdict belongs to: the kernel release, and the ROM's fingerprint when
 * the governor has handed over its reader (it is a long property on OnePlus builds and needs
 * the callback reader in asb_fsm.h). An OTA or another kernel may keep a zone's name and change
 * what feeds it, so a verdict from another build is learned again rather than applied on the
 * first tick (V66 dev13 kernel, dev14 fingerprint). */
static int (*g_asb_fingerprint_fn)(char *out, size_t out_size) = NULL;
static unsigned long asb_build_hash(void) {
    struct utsname u;
    unsigned long h = 2166136261UL;
    if (uname(&u) == 0)
        for (const char *c = u.release; *c; c++) { h ^= (unsigned char)*c; h = (h * 16777619UL) & 0xffffffffUL; }
    if (g_asb_fingerprint_fn) {
        char fp[256] = "";
        if (g_asb_fingerprint_fn(fp, sizeof(fp)) > 0)
            for (const char *c = fp; *c; c++) { h ^= (unsigned char)*c; h = (h * 16777619UL) & 0xffffffffUL; }
    }
    return h;
}
/* Smart lab verdicts depend on the ROM and on the kernel version, not on the local build
 * suffix of a custom kernel (-g<sha>, build number, date). Rebuilding the same kernel version
 * no longer reopens every decided setting; a new kernel version or ROM fingerprint still does. */
static unsigned long asb_lab_build_hash(void) {
    struct utsname u;
    unsigned long h = 2166136261UL;
    if (uname(&u) == 0)
        for (const char *c = u.release; *c && *c != '-' && *c != '+' && *c != '_'; c++) { h ^= (unsigned char)*c; h = (h * 16777619UL) & 0xffffffffUL; }
    if (g_asb_fingerprint_fn) {
        char fp[256] = "";
        if (g_asb_fingerprint_fn(fp, sizeof(fp)) > 0)
            for (const char *c = fp; *c; c++) { h ^= (unsigned char)*c; h = (h * 16777619UL) & 0xffffffffUL; }
    }
    return h;
}
static unsigned long asb_surface_pin_build(void) { return asb_build_hash(); }
/* What a fresh daemon start sees; the file is the only thing carried over. */
static inline void asb_surface_pin_reset(void) {
    g_surface_pinned = 0; g_surface_pin_c = 0; g_surface_pin_boot = 0;
    g_surf_lo = g_surf_blo = 1000; g_surf_hi = g_surf_bhi = -1000;
    g_surf_ticks = 0; g_surf_boot_checked = 0; g_surf_t0 = 0;
}
static int g_thermal_board_zone  = -1;
static int g_thermal_cpu_fallback_zone = -1;
static char g_thermal_cpu_fallback_type[64] = "";
static char g_thermal_cpu_type[64] = "";
static char g_thermal_cpu_reason[256] = "uninitialized";

/* P0-2 provenance: what was rejected, and what it actually read.
 *
 * The report used to show one temperature with no indication of where it came from or
 * what was discarded to get it. When socd is thrown out for reading 92 against a 36C peer
 * median, that 92 is still evidence - it says the sensor exists and is broken - but it
 * must never appear next to a degree sign, because it is not degrees.
 *
 * Kept as a raw integer with a separate type field so every consumer has to decide how to
 * present it, rather than inheriting a formatted string that looks like a temperature.
 */
static char g_thermal_rejected_type[64] = "";
static int  g_thermal_rejected_raw = 0;      /* raw sysfs value, NOT degrees */

/* Consensus v2 state.
 *
 * Thresholds are asymmetric on purpose. A die sensor sitting 20C above the shell is
 * normal under load; one sitting 12C BELOW a peer that reads hot means it is blind to
 * something, and that is the direction that burns the user. */
#define ASB_CONSENSUS_MAX_ABOVE_C 30
#define ASB_CONSENSUS_MAX_BELOW_C 12
static char g_thermal_consensus_note[192] = "";
static int  g_thermal_peer_hi = 0;
static int  g_thermal_peer_lo = 0;
static int  g_thermal_peer_n  = 0;

/* One-tick upward-spike evidence. A hold is deliberately session-local: it tells the
 * diagnostic that an isolated candidate was deferred, not that the sensor is broken. */
static int           g_thermal_spike_hold_active = 0;
static unsigned long g_thermal_spike_holds = 0;
static int           g_thermal_spike_last_c = 0;
static int           g_thermal_spike_last_peer_hi = 0;
static int           g_thermal_spike_last_peer_n = 0;
static time_t        g_thermal_spike_last_ts = 0;

static inline int thermal_raw_to_c(int raw) {
    if (raw <= 0) return 0;
    return (raw > 200) ? (raw / 1000) : raw;
}

static int thermal_sensor_validate(int zone) {
    char path[128];
    snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d/temp", zone);
    int v1 = sysfs_read_int(path, -999);
    if (v1 <= 0 || v1 == -999) return 0;          /* dead or unreadable */
    int c = thermal_raw_to_c(v1);
    if (c <= 0 || c > 120) return 0;               /* out of sane range */
    /* Quick flat check: read again, if identical raw value = suspicious */
    int v2 = sysfs_read_int(path, -999);
    int v3 = sysfs_read_int(path, -999);
    if (v1 == v2 && v2 == v3 && (c > 90 || c < 5)) return 0;  /* flat + extreme = dead */
    return 1;  /* sensor is alive */
}

/* Read independent CPU evidence only when the control candidate is already suspicious.
 * The hottest valid peer is used, not an average: one other hot core must be enough to
 * leave the candidate alone. The selected zone is excluded so it cannot validate itself. */
static int thermal_spike_peer_high(int *hi_out, int *n_out) {
    char path[128];
    int hi = 0, n = 0, fallback_seen = 0;
    for (int i = 0; i < g_thermal_cpu_peer_n && i < 24; i++) {
        int z = g_thermal_cpu_peer_z[i];
        if (z < 0 || z == g_thermal_cpu_zone) continue;
        if (z == g_thermal_cpu_fallback_zone) fallback_seen = 1;
        snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d/temp", z);
        int raw = sysfs_read_int(path, 0);
        int c = thermal_raw_to_c(raw);
        if (c <= 10 || c >= 120) continue;
        if (c > hi) hi = c;
        n++;
    }
    /* Preserve the old single-fallback cross-check on small sensor tables. Discovery may
     * clear that fallback after socd rejection; the peer list above still remains usable. */
    if (!fallback_seen && g_thermal_cpu_fallback_zone >= 0 &&
        g_thermal_cpu_fallback_zone != g_thermal_cpu_zone) {
        snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d/temp",
                 g_thermal_cpu_fallback_zone);
        int raw = sysfs_read_int(path, 0);
        int c = thermal_raw_to_c(raw);
        if (c > 10 && c < 120) {
            if (c > hi) hi = c;
            n++;
        }
    }
    *hi_out = hi;
    *n_out = n;
    return n;
}

static void thermal_discover(void) {
    char path[128], type[64];
    int best_cpu_prio = 99;
    int best_skin_prio = 99;
    int best_surface_prio = 99;
int preserve_cpu = (g_thermal_cpu_zone >= 0 && g_thermal_cpu_type[0] != '\0');
    if (!preserve_cpu) {
        g_thermal_cpu_zone = -1;
        g_thermal_cpu_type[0] = '\0';
        snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason), "%s", "no validated cpu thermal source");
    } else {
        /* Keep current best_cpu_prio as high so no new candidate beats the
         * already-validated one just because it happens to read fine now. */
        best_cpu_prio = 0;
    }
    g_thermal_skin_zone = -1;
    g_thermal_surface_zone = -1;
    g_thermal_board_zone = -1;

    g_thermal_zones_seen = 0;
    g_thermal_surface_named = 0;
    for (int z = 0; z < THERMAL_MAX_ZONES; z++) {
        snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d/type", z);
        if (sysfs_read_str(path, type, sizeof(type)) < 0) continue;
        g_thermal_zones_seen++;
        /* strip trailing newline. sysfs reads return "socd\n" not "socd",
         * and the embedded \n later breaks JSON parsing when thermal_cpu_type is
         * emitted into the status payload. */
        {
            int _tl = (int)strlen(type);
            while (_tl > 0 && (type[_tl-1] == '\n' || type[_tl-1] == '\r' || type[_tl-1] == ' ')) {
                type[--_tl] = '\0';
            }
        }
int cpu_prio = -1;
        const char *cpu_reason = NULL;
        if (strcmp(type, "socd") == 0) {
            cpu_prio = 1;
            cpu_reason = "priority=1 socd die hotspot (real peak)";
        } else if (strstr(type, "cpu-1-1-")) {
            /* The name is cluster-core, and what cluster 1 is depends on the chip: the prime
             * pair on an 8 Elite, the middle cores on an 8 Gen 3. It is one fixed core either
             * way, not the die's peak; the comfort thresholds are calibrated to it. */
            cpu_prio = 2;
            cpu_reason = "priority=2 cpu-1-1-* control core";
        } else if (strstr(type, "cpu-0-5-")) {
            cpu_prio = 3;
            cpu_reason = "priority=3 cpu-0-5-* top perf core";
        } else if (strstr(type, "cpuss-0") || strcmp(type, "cpu-1-1") == 0) {
            /* Legacy pre-OP15 fallback for other SoCs that do have these */
            cpu_prio = 4;
            cpu_reason = "priority=4 legacy cluster aggregate";
        } else if (strstr(type, "cpullc-0")) {
            cpu_prio = 5;
            cpu_reason = "priority=5 cpullc-0 little cluster fallback";
        }
        /* MediaTek names (fix123).
         *
         * Every name above is Qualcomm's. A Dimensity kernel (LVTS) calls the same sensors
         * cpu_big0/cpu_mid0/cpu_little0 and adds soc_max; Helio parts have one mtktscpu. None
         * of them matched - not even the "cpu-" last resort, which needs a hyphen - so on an
         * MTK OnePlus (Nord CE5, Ace 5 Racing/Ultra, Pad Go) the governor had no CPU thermal
         * source at all: temp_valid=0, and every thermal rule, the sustained clamp included,
         * stood down. Same ladder as above: the big cores first, the SoC aggregate as their
         * fallback, the little cores last. Qualcomm zones keep their priorities, so on a
         * Snapdragon phone nothing here can win. */
        else if (strstr(type, "cpu_big") || strstr(type, "cpu-big")) {
            cpu_prio = 2;
            cpu_reason = "priority=2 MediaTek big-core sensor";
        } else if (strstr(type, "cpu_mid") || strstr(type, "cpu_med") ||
                   strstr(type, "cpu-mid") || strstr(type, "cpu-med")) {
            cpu_prio = 3;
            cpu_reason = "priority=3 MediaTek mid-core sensor";
        } else if (strcmp(type, "soc_max") == 0 || strcmp(type, "mtktscpu") == 0) {
            cpu_prio = 4;
            cpu_reason = "priority=4 MediaTek SoC/CPU aggregate";
        } else if (strstr(type, "cpu_little") || strstr(type, "cpu-little")) {
            cpu_prio = 5;
            cpu_reason = "priority=5 MediaTek little-core sensor";
        }
        /* Google Tensor (Pixel) names its CPU sensors BIG / MID / LITTLE, upper case and
         * nothing else (07.12 field log, a Pixel with thermal_zone0..2 = BIG, MID, LITTLE):
         * nothing above matched and the governor had no CPU source. Exact names only, so no
         * other SoC's zone can land here; the same ladder as above. */
        else if (strcmp(type, "BIG") == 0) {
            cpu_prio = 2;
            cpu_reason = "priority=2 Tensor BIG-core sensor";
        } else if (strcmp(type, "MID") == 0) {
            cpu_prio = 3;
            cpu_reason = "priority=3 Tensor MID-core sensor";
        } else if (strcmp(type, "LITTLE") == 0) {
            cpu_prio = 5;
            cpu_reason = "priority=5 Tensor LITTLE-core sensor";
        } else if (strstr(type, "cpu-") || strncmp(type, "cpu_", 4) == 0) {
            cpu_prio = 6;
            cpu_reason = "priority=6 generic cpu-* last resort";
        }

        if (cpu_prio > 0 && cpu_prio <= best_cpu_prio) {
            /*
             * when same priority (e.g.
             */
            int dominated = 0;
            if (cpu_prio == best_cpu_prio && g_thermal_cpu_zone >= 0) {
                char cp1[128], cp2[128];
                snprintf(cp1, sizeof(cp1), THERMAL_BASE "/thermal_zone%d/temp", z);
                snprintf(cp2, sizeof(cp2), THERMAL_BASE "/thermal_zone%d/temp", g_thermal_cpu_zone);
                int c1 = thermal_raw_to_c(sysfs_read_int(cp1, 0));
                int c2 = thermal_raw_to_c(sysfs_read_int(cp2, 0));
                if (c1 <= c2) dominated = 1;  /* existing is hotter or equal, skip */
            }
            if (!dominated) {
            int sensor_ok = thermal_sensor_validate(z);
            /* first pass — accept socd tentatively if the basic sanity floor
             * (c > 10) passes. Cross-reference against peer CPU sensors
             * happens in a second pass after the whole zone table is scanned
             * so we can actually compare values. */
            if (sensor_ok && strcmp(type, "socd") == 0) {
                char vp[128];
                snprintf(vp, sizeof(vp), THERMAL_BASE "/thermal_zone%d/temp", z);
                int raw_now = sysfs_read_int(vp, 0);
                int c_now = thermal_raw_to_c(raw_now);
                if (c_now > 0 && c_now <= 10) {
                    sensor_ok = 0;
                    snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason),
                        "socd rejected: read %dC <= 10C sanity floor (firmware reports garbage)", c_now);
                }
            }
            if (sensor_ok) {
                g_thermal_cpu_zone = z;
                best_cpu_prio = cpu_prio;
                snprintf(g_thermal_cpu_type, sizeof(g_thermal_cpu_type), "%s", type);
                snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason), "%s validated at zone%d", cpu_reason, z);
            } else if (strcmp(type, "socd") == 0) {
                /* A static extreme socd can fail basic validation before the post-scan
                 * peer comparison runs. Preserve the same provenance contract for that
                 * path so a real CPU fallback is never reported as an unexplained primary. */
                char vp[128];
                snprintf(vp, sizeof(vp), THERMAL_BASE "/thermal_zone%d/temp", z);
                int raw_now = sysfs_read_int(vp, 0);
                int c_now = thermal_raw_to_c(raw_now);
                if (raw_now > 0) {
                    snprintf(g_thermal_rejected_type, sizeof(g_thermal_rejected_type), "socd");
                    g_thermal_rejected_raw = raw_now;
                    g_thermal_source_confidence = 1;
                    snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason),
                             "socd rejected during basic validation (raw=%d, normalized=%dC)",
                             raw_now, c_now);
                }
            }
            } /* end if (!dominated) */
        }

        /*
         * skin_temp = LITERAL shell sensors only.
         */
        int skin_prio = -1;
        if (strcmp(type, "shell_frame") == 0)
            skin_prio = 1;
        else if (strcmp(type, "shell_front") == 0 || strcmp(type, "shell_back") == 0)
            skin_prio = 2;
        else if (strstr(type, "shell_"))
            skin_prio = 3;
        else if (strstr(type, "skin-virt") || strstr(type, "skin-msm"))
            skin_prio = 4;  /* legacy names for other SoCs */
        else if (strcmp(type, "skin") == 0 || strstr(type, "back-therm"))
            skin_prio = 5;
        else if (strcmp(type, "neutral_therm") == 0)
            skin_prio = 6;  /* Tensor (Pixel): no shell_* zones; the board NTCs instead */
        else if (strcmp(type, "quiet_therm") == 0)
            skin_prio = 7;

        if (skin_prio > 0 && skin_prio < best_skin_prio) {
            if (thermal_sensor_validate(z)) {
                g_thermal_skin_zone = z;
                best_skin_prio = skin_prio;
            }
        }

        /*
         * SURFACE HOTSPOT priority (surface_hotspot_c channel).
         * We EXCLUDE pmic/pmih010x and svooc zones because those reflect power draw / charging
         * IC, not surface heat.
         */
        int surface_prio = -1;
        if (strcmp(type, "sys-therm-6") == 0)
            surface_prio = 1;
        else if (strcmp(type, "board_temp") == 0)
            surface_prio = 2;
        else if (strstr(type, "sys-therm-"))
            surface_prio = 3;  /* any sys-therm as fallback */
        else if (strcmp(type, "ap_ntc") == 0)
            surface_prio = 4;  /* MediaTek: the AP board thermistor (fix123) */
        else if (strcmp(type, "disp_therm") == 0)
            surface_prio = 5;  /* Tensor (Pixel): the display thermistor */

        if (surface_prio > 0) g_thermal_surface_named++;
        if (surface_prio > 0 && surface_prio < best_surface_prio) {
            if (thermal_sensor_validate(z)) {
                g_thermal_surface_zone = z;
                best_surface_prio = surface_prio;
                snprintf(g_thermal_surface_type, sizeof(g_thermal_surface_type), "%s", type);
            }
        }
        /* track board_temp zone separately for surface_hotspot = max(sys-therm-6, board_temp) */
        if (strcmp(type, "board_temp") == 0 && thermal_sensor_validate(z)) {
            g_thermal_board_zone = z;
        }
    }

    /*
     * Post-scan socd validation. This runs only after every zone is known, so the
     * primary source is evaluated against a complete peer set rather than against
     * whichever zone happened to be visited first. A rejected socd is rebound to a
     * real validated CPU zone; it never becomes a synthetic "cpu-median" with no
     * sysfs path behind it.
     */
    {
        int peer_c[24], np = 0;
        int peers_milli = 0;   /* at least one CPU peer reports millidegrees */
        int fallback_zone = -1;
        int fallback_prio = 99;
        char fallback_type[64] = "";

        for (int z = 0; z < THERMAL_MAX_ZONES && np < 24; z++) {
            char tp[128], tt[64], vp[128];
            snprintf(tp, sizeof(tp), THERMAL_BASE "/thermal_zone%d/type", z);
            if (sysfs_read_str(tp, tt, sizeof(tt)) < 0) continue;
            int tl = (int)strlen(tt);
            while (tl > 0 && (tt[tl - 1] == '\n' || tt[tl - 1] == '\r' || tt[tl - 1] == ' '))
                tt[--tl] = '\0';

            int prio = -1;
            if (strstr(tt, "cpu-1-1-")) prio = 2;
            else if (strstr(tt, "cpu-0-5-")) prio = 3;
            else if (strstr(tt, "cpuss-0")) prio = 4;
            else if (strstr(tt, "cpullc-0")) prio = 5;
            if (prio < 0) continue;

            snprintf(vp, sizeof(vp), THERMAL_BASE "/thermal_zone%d/temp", z);
            int raw = sysfs_read_int(vp, 0);
            int c = thermal_raw_to_c(raw);
            if (c <= 10 || c >= 120) continue;
            if (raw >= 1000) peers_milli = 1;

            peer_c[np] = c;
            g_thermal_cpu_peer_z[np] = z;
            np++;
            if (prio < fallback_prio && thermal_sensor_validate(z)) {
                fallback_zone = z;
                fallback_prio = prio;
                snprintf(fallback_type, sizeof(fallback_type), "%s", tt);
            }
        }

        g_thermal_cpu_peer_n = np;
        g_thermal_cpu_fallback_zone = fallback_zone;
        snprintf(g_thermal_cpu_fallback_type, sizeof(g_thermal_cpu_fallback_type),
                 "%s", fallback_type);

        if (g_thermal_cpu_zone >= 0 && strcmp(g_thermal_cpu_type, "socd") == 0) {
            char sp[128];
            snprintf(sp, sizeof(sp), THERMAL_BASE "/thermal_zone%d/temp", g_thermal_cpu_zone);
            int socd_raw = sysfs_read_int(sp, 0);
            int socd_c = thermal_raw_to_c(socd_raw);

            /* V66 dev20: right after boot the core zones are not all readable yet, so fewer
             * than three peers exist and socd was kept. On the OP15 it is a percentage, not a
             * temperature: a boot session logged "cpu=socd ... 46C" while the cores were at
             * 80 C, and the governor controlled on it until the next rescan a minute later.
             * Scale alone settles it whenever any other sensor reports millidegrees - the
             * board, skin or surface zone found in this same pass - and a live core zone is
             * there to take over. */
            int sys_milli = peers_milli;
            if (!sys_milli) {
                int oz[3] = { g_thermal_board_zone, g_thermal_skin_zone, g_thermal_surface_zone };
                for (int i = 0; i < 3 && !sys_milli; i++) {
                    char op[128];
                    if (oz[i] < 0) continue;
                    snprintf(op, sizeof(op), THERMAL_BASE "/thermal_zone%d/temp", oz[i]);
                    if (sysfs_read_int(op, 0) >= 1000) sys_milli = 1;
                }
            }
            if (np < 3 && socd_raw > 0 && socd_raw < 1000 && sys_milli && fallback_zone >= 0) {
                snprintf(g_thermal_rejected_type, sizeof(g_thermal_rejected_type), "socd");
                g_thermal_rejected_raw = socd_raw;
                g_thermal_cpu_zone = fallback_zone;
                snprintf(g_thermal_cpu_type, sizeof(g_thermal_cpu_type), "%s", fallback_type);
                snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason),
                         "socd rejected (scale: raw %d beside millidegree zones, %d CPU peers); live fallback %s at zone%d",
                         socd_raw, np, fallback_type, fallback_zone);
                g_thermal_source_confidence = 1;
                g_thermal_cpu_fallback_zone = -1;
                g_thermal_cpu_fallback_type[0] = '\0';
            } else if (np < 3) {
                g_thermal_source_confidence = 1;
                snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason),
                         "socd=%dC retained: only %d validated CPU peers for cross-check", socd_c, np);
            } else {
                int ordered[24];
                for (int i = 0; i < np; i++) ordered[i] = peer_c[i];
                for (int a = 0; a < np - 1; a++)
                    for (int b = a + 1; b < np; b++)
                        if (ordered[b] < ordered[a]) { int t = ordered[a]; ordered[a] = ordered[b]; ordered[b] = t; }
                int median = ordered[np / 2];
                int high_gap = socd_c - median;
                int low_gap = median - socd_c;

                /* Different scale from the cores = not a temperature.
                 *
                 * On the OnePlus devices in the field socd reads 22-27 raw while every core
                 * zone reports millidegrees (35000+). thermal_raw_to_c passes small values
                 * through as degrees, so on a cold boot - cores near 30 C - "25 C" sat inside
                 * the 12 C agreement band and socd was accepted as the control source. It is a
                 * percentage: it would have stayed at ~25 while the die heated, until a rescan
                 * up to 60 s later noticed the gap. A raw value two orders of magnitude off its
                 * peers is rejected on scale alone, whatever the temperature happens to be. */
                int scale_bad = (socd_raw > 0 && socd_raw < 1000 && peers_milli);
                if (scale_bad || high_gap > ASB_SOCD_MAX_ABOVE_PEERS_C || low_gap >= 12) {
                    const char *kind = scale_bad ? "scale" :
                                       (high_gap > ASB_SOCD_MAX_ABOVE_PEERS_C) ? "high" : "low";
                    int gap = (high_gap > ASB_SOCD_MAX_ABOVE_PEERS_C) ? high_gap : low_gap;
                    /* Publish rejection even when no validated fallback exists: the
                     * retained socd then has conservative semantics, not validation. */
                    snprintf(g_thermal_rejected_type, sizeof(g_thermal_rejected_type), "socd");
                    g_thermal_rejected_raw = socd_raw;
                    if (fallback_zone >= 0) {
                        int old_zone = g_thermal_cpu_zone;
                        g_thermal_cpu_zone = fallback_zone;
                        snprintf(g_thermal_cpu_type, sizeof(g_thermal_cpu_type), "%s", fallback_type);
                        snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason),
                                 "socd rejected (%s divergence: %dC vs CPU median %dC, gap=%dC); live fallback %s at zone%d",
                                 kind, socd_c, median, gap, fallback_type, fallback_zone);
                        g_thermal_source_confidence = 1;
                        /* The selected zone is now the control source; do not retain a
                         * self-fallback that would add needless reads or confuse spike logic. */
                        g_thermal_cpu_fallback_zone = -1;
                        g_thermal_cpu_fallback_type[0] = '\0';
                        (void)old_zone;
                    } else {
                        g_thermal_source_confidence = 1;
                        snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason),
                                 "socd %s divergence (%dC vs CPU median %dC, gap=%dC) but no validated CPU fallback",
                                 kind, socd_c, median, gap);
                    }
                } else {
                    /* A periodically revalidated socd can recover after a transient
                     * firmware-scale fault. Do not keep stale rejected provenance once
                     * the current source has passed the complete peer cross-check. */
                    g_thermal_source_confidence = 2;
                    g_thermal_rejected_type[0] = '\0';
                    g_thermal_rejected_raw = 0;
                }
            }
        } else if (g_thermal_cpu_zone >= 0) {
            /* A CPU peer selected after basic socd rejection is the control source;
             * do not leave a self-fallback that runtime drift logic could misread. */
            if (g_thermal_rejected_type[0]) {
                g_thermal_cpu_fallback_zone = -1;
                g_thermal_cpu_fallback_type[0] = '\0';
            }
            /* It is safe to use, but provenance remains low-confidence because socd
             * was unusable during this discovery pass. */
            g_thermal_source_confidence = g_thermal_rejected_type[0] ? 1 : 2;
        } else if (g_thermal_rejected_type[0]) {
            /* No fallback must never look like a validated source. The caller keeps
             * thermal behaviour conservative until a later rescan finds a real zone. */
            g_thermal_source_confidence = 1;
        }

        /* A rejected socd does not make a CPU zone that agrees with its peers doubtful.
         *
         * On every OnePlus in the captures socd is not a temperature at all - it reads 22-27
         * raw, a percentage - so it is rejected on every boot and the control moves to a real
         * core sensor (cpu-1-1-0). That fallback was then marked confidence 1 forever, only
         * because something else had been rejected. Confidence 1 adds a confirmation tick to
         * every load-driven state change: ~2 s of extra latency on each ramp-up, on every
         * device, for a sensor that is in fact fine.
         *
         * So the fallback earns full confidence when it is itself a CPU zone and sits within
         * 6 C of the median of at least three CPU peers - the same kind of cross-check socd
         * would have had to pass. One that disagrees, or has too few peers, stays at 1. */
        /* Only when what was rejected was not a temperature at all (raw under 1000: a
         * percentage, not millidegrees). A socd that reads like a real 70 C and disagrees
         * with the cores is a genuine dispute, and that one keeps its extra tick. */
        if (g_thermal_source_confidence == 1 && g_thermal_cpu_zone >= 0 && np >= 3 &&
            strcmp(g_thermal_cpu_type, "socd") != 0 &&
            strcmp(g_thermal_rejected_type, "socd") == 0 &&
            g_thermal_rejected_raw >= 0 && g_thermal_rejected_raw < 1000) {
            char cp[128];
            snprintf(cp, sizeof(cp), THERMAL_BASE "/thermal_zone%d/temp", g_thermal_cpu_zone);
            int cur_c = thermal_raw_to_c(sysfs_read_int(cp, 0));
            int ordered[24];
            for (int i = 0; i < np; i++) ordered[i] = peer_c[i];
            for (int a = 0; a < np - 1; a++)
                for (int b = a + 1; b < np; b++)
                    if (ordered[b] < ordered[a]) { int t = ordered[a]; ordered[a] = ordered[b]; ordered[b] = t; }
            int med = ordered[np / 2];
            int gap = cur_c - med; if (gap < 0) gap = -gap;
            if (cur_c > 10 && cur_c < 120 && gap <= 6 &&
                (strncmp(g_thermal_cpu_type, "cpu", 3) == 0))
                g_thermal_source_confidence = 2;
        }
    }

    /* P7: pin the control zone per build and prefer the zone an earlier boot settled on, so
     * the same enter point is enforced against the same zone across boots. Equal-priority CPU
     * zones were chosen by whichever read hotter at that instant, which drifts run to run on
     * one model; peer agreement then reported 2/2 regardless. Fail-closed: any read/parse
     * problem leaves this boot's own autoselect untouched, and the pin just (re)seeds. */
    if (!g_cpu_pin_checked && g_thermal_cpu_zone >= 0 && g_thermal_cpu_type[0]) {
        g_cpu_pin_checked = 1;
        char pty[64] = ""; int pz = -1, pseen = -1; unsigned long pk = 0;
        int have_pin = 0;
        FILE *pf = fopen(ASB_CPU_PIN_FILE, "re");
        if (pf) {
            if (fscanf(pf, "%63s %d %d %lx", pty, &pz, &pseen, &pk) == 4 &&
                pk == asb_build_hash() && pseen == g_thermal_zones_seen && pz >= 0 && pty[0])
                have_pin = 1;
            fclose(pf);
        }
        int rewrite = 1;
        if (have_pin && (pz != g_thermal_cpu_zone || strcmp(pty, g_thermal_cpu_type) != 0)) {
            /* This boot's autoselect disagrees with the remembered zone: flag the instability. */
            g_thermal_cpu_pin_changes++;
            /* Guardrail: keep the pinned zone only if it still exists with its remembered type
             * and reads in range; otherwise let this boot's autoselect stand and re-pin. */
            int ok = 0; char tp[128], tt[64];
            snprintf(tp, sizeof(tp), THERMAL_BASE "/thermal_zone%d/type", pz);
            if (sysfs_read_str(tp, tt, sizeof(tt)) >= 0) {
                int tl = (int)strlen(tt);
                while (tl > 0 && (tt[tl-1] == '\n' || tt[tl-1] == '\r' || tt[tl-1] == ' ')) tt[--tl] = '\0';
                if (strcmp(tt, pty) == 0) {
                    char vp[128]; snprintf(vp, sizeof(vp), THERMAL_BASE "/thermal_zone%d/temp", pz);
                    int c = thermal_raw_to_c(sysfs_read_int(vp, 0));
                    if (c > 10 && c < 120) ok = 1;
                }
            }
            if (ok) {
                g_thermal_cpu_zone = pz;
                snprintf(g_thermal_cpu_type, sizeof(g_thermal_cpu_type), "%s", pty);
                snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason),
                         "control zone kept at pinned %s zone%d (autoselect differed this boot)", pty, pz);
                rewrite = 0;
            }
        } else if (have_pin) {
            rewrite = 0; /* identical to the pin: nothing to do */
        }
        if (rewrite) {
            FILE *wf = fopen(ASB_CPU_PIN_FILE ".tmp", "we");
            if (wf) {
                int wok = fprintf(wf, "%s %d %d %lx\n", g_thermal_cpu_type, g_thermal_cpu_zone,
                                  g_thermal_zones_seen, asb_build_hash()) > 0;
                if (fclose(wf) != 0) wok = 0;
                if (wok) rename(ASB_CPU_PIN_FILE ".tmp", ASB_CPU_PIN_FILE);
                else unlink(ASB_CPU_PIN_FILE ".tmp");
            }
        }
    }

    if (g_thermal_cpu_zone < 0) {
        snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason), "%s", "no validated cpu thermal source found");
    }
}

static time_t g_last_thermal_read_ts = 0;  /* when we last actually read temp */
static int    g_last_thermal_value = 0;     /* cached last real temp */
static time_t g_last_thermal_rescan = 0;    /* periodic rescan if skin zone missing */
/* Rescans in a row that changed nothing on a phone with no surface zone (see the rescan). */
static int    g_thermal_rescan_quiet = 0;

/* Re-earn full confidence at runtime (fix129).
 *
 * The promotion of a core-zone fallback (socd rejected as "not a temperature") is decided
 * once, at discovery: within 6 C of the CPU peers' median, or confidence stays 1. Discovery
 * runs at boot, when one prime core can sit 10 C above the median - an OP15 diag two minutes
 * after a boot: control cpu-1-1-0 at confidence 1/2, peers 32..45 C; the boot before it had
 * passed. Confidence 1 adds a confirmation tick to every load-driven state change for the
 * rest of the session, so whether the phone ramps up 2-6 s later all day was decided by how
 * busy the boot happened to be. The same check is now repeated every 30 s, on the zones
 * discovery recorded, until it passes; a genuine dispute keeps failing it and keeps the tick. */
static void thermal_conf_recheck(time_t now) {
    if (g_thermal_source_confidence != 1 || g_thermal_cpu_zone < 0) return;
    if (strcmp(g_thermal_rejected_type, "socd") != 0) return;
    if (g_thermal_rejected_raw < 0 || g_thermal_rejected_raw >= 1000) return;
    if (strncmp(g_thermal_cpu_type, "cpu", 3) != 0 || g_thermal_cpu_peer_n < 3) return;
    if (g_thermal_conf_recheck_ts != 0 && now - g_thermal_conf_recheck_ts < 30 &&
        now >= g_thermal_conf_recheck_ts) return;
    g_thermal_conf_recheck_ts = now;
    char p[128];
    snprintf(p, sizeof(p), THERMAL_BASE "/thermal_zone%d/temp", g_thermal_cpu_zone);
    int cur_c = thermal_raw_to_c(sysfs_read_int(p, 0));
    if (cur_c <= 10 || cur_c >= 120) return;
    int v[24], n = 0;
    for (int i = 0; i < g_thermal_cpu_peer_n && i < 24; i++) {
        snprintf(p, sizeof(p), THERMAL_BASE "/thermal_zone%d/temp", g_thermal_cpu_peer_z[i]);
        int c = thermal_raw_to_c(sysfs_read_int(p, 0));
        if (c > 10 && c < 120) v[n++] = c;
    }
    if (n < 3) return;
    for (int a = 0; a < n - 1; a++)
        for (int b = a + 1; b < n; b++)
            if (v[b] < v[a]) { int t = v[a]; v[a] = v[b]; v[b] = t; }
    int gap = cur_c - v[n / 2]; if (gap < 0) gap = -gap;
    if (gap <= 6) {
        g_thermal_source_confidence = 2;
        g_thermal_conf_promotions++;
    }
}

static void metrics_read_thermal(asb_thermal_t *t, int need_headroom) {
    (void)need_headroom;   /* kept for callers; headroom is now always read */
    char path[128];

    /*
     * if any of the three thermal zones (cpu / skin / surface) wasn't found at startup
     * (validate failed on a transient read), retry every 60 seconds.
     */
    /* Revalidate tentative socd periodically even when all zones exist. A vendor
     * source can become implausible after boot; actual fallback zones remain stable. */
    {
        time_t now = time(NULL);
        /* V66 dev20: the boot-time source is provisional while socd still controls, or while
         * it was rejected with fewer than three core peers (the fallback cannot earn full
         * confidence without them, and no other condition would ever rescan). In the first
         * five minutes - the core zones come up during boot - look again every 10 s. */
        int early_src = strcmp(g_thermal_cpu_type, "socd") == 0 ||
                        (g_thermal_source_confidence == 1 && g_thermal_cpu_peer_n < 3 &&
                         strcmp(g_thermal_rejected_type, "socd") == 0);
        int need_rescan = (g_thermal_skin_zone < 0 || g_thermal_cpu_zone < 0 ||
                           g_thermal_surface_zone < 0 || early_src);
        static time_t s_first_read = 0;
        if (s_first_read == 0) s_first_read = now;
        int rescan_s = (early_src && now - s_first_read < 300) ? 10 : 60;
        /* A phone without a surface zone is not waiting for one. The retry above is for a
         * zone that failed one read at boot; a CPH2691 (SM8650) has 105 zones and none with
         * a surface name, so the minute's rescan - every type file, then the core peers
         * again - ran for as long as the governor did (surface_zone=-1 in all 191 rows of
         * its trace). When the die and the skin are found, no zone even carries a surface name
         * and a rescan finds the same number of zones as before, the next one waits five
         * minutes and the ones after that an hour. A zone count that moved (sensors still
         * registering), a surface zone that exists but did not read, or any other channel
         * missing keeps the minute. No other zone is taken for the surface. */
        int surf_absent = !early_src && g_thermal_cpu_zone >= 0 && g_thermal_skin_zone >= 0 &&
                          g_thermal_surface_zone < 0 && g_thermal_surface_named == 0;
        if (!surf_absent) g_thermal_rescan_quiet = 0;
        else if (g_thermal_rescan_quiet >= 2) rescan_s = 3600;
        else if (g_thermal_rescan_quiet == 1) rescan_s = 300;
        if (need_rescan && (now - g_last_thermal_rescan >= rescan_s || now < g_last_thermal_rescan)) {
            int zones_before = g_thermal_zones_seen;
            /* The first read rescans at once (the stamp starts at 0): that one waited for
             * nothing and does not count as a quiet minute. */
            int waited = g_last_thermal_rescan != 0;
            g_last_thermal_rescan = now;
            thermal_discover();
            if (g_thermal_zones_seen != zones_before) g_thermal_rescan_quiet = 0;
            else if (surf_absent && waited && g_thermal_rescan_quiet < 2) g_thermal_rescan_quiet++;
        }
        thermal_conf_recheck(now);
    }

    t->cpu_max_c  = 0;
    t->gpu_temp_c = 0;
    t->skin_temp_c = 0;
    t->surface_hotspot_c = 0;
    t->board_temp_c = 0;
    t->secondary_read_epoch = 0;
    t->independent_surface = 0;
    t->throttling  = 0;
    t->soft_clamp  = 0;
    t->hard_clamp  = 0;
    t->temp_valid  = 0;
    t->temp_age_s  = 0;
    snprintf(t->temp_invalid_reason, sizeof(t->temp_invalid_reason), "init");
    /* Keep the last known registration when a read fails.
     *
     * These were zeroed at the top of every tick and refilled only if the msm_performance
     * node opened and parsed cleanly. A single failed read - the node busy, a short read, a
     * transient EAGAIN - therefore published "governor registered no cap" for that tick,
     * and the classifier duly recorded cap_owner=shell. On one capture that was 173 samples
     * out of 301, which is not a governor losing ownership but a governor whose ownership
     * could not be read.
     *
     * A stale value is the honest answer here: the registration does not evaporate because
     * one read missed, and the next successful parse overwrites it anyway. */
    static int _last_perf_cap_p0 = 0, _last_perf_cap_p6 = 0;
    t->perf_cap_p0 = _last_perf_cap_p0;
    t->perf_cap_p6 = _last_perf_cap_p6;
    t->headroom_pct = 100;
    t->headroom_valid = 0;
    t->used_fallback = 0;
    t->fallback_just_flipped = 0;
    snprintf(t->headroom_invalid_reason, sizeof(t->headroom_invalid_reason), "no_iface");

    if (g_thermal_cpu_zone >= 0) {
        snprintf(path, sizeof(path),
            THERMAL_BASE "/thermal_zone%d/temp", g_thermal_cpu_zone);
        int v = sysfs_read_int(path, 0);
        if (v > 0) {
            int c_now = thermal_raw_to_c(v);
            /*
             * runtime socd drift detection.
             */
            int used_fallback = 0;
            int fb_c = 0;
            if (strcmp(g_thermal_cpu_type, "socd") == 0 &&
                g_thermal_cpu_fallback_zone >= 0) {
                char fbp[128];
                snprintf(fbp, sizeof(fbp),
                    THERMAL_BASE "/thermal_zone%d/temp", g_thermal_cpu_fallback_zone);
                int fbv = sysfs_read_int(fbp, 0);
                if (fbv > 0) {
                    fb_c = thermal_raw_to_c(fbv);
                    if (fb_c > c_now && (fb_c - c_now) >= 10) {
                        /* Fallback is >=10C hotter — use it instead */
                        c_now = fb_c;
                        used_fallback = 1;
                    }
                }
            }
            /* expose flip detection to governor.c so it can log the
             * transition without needing asb_log linkage from this header. */
            t->used_fallback = used_fallback;
            {
                static int prev_used_fallback = -1;
                t->fallback_just_flipped = (prev_used_fallback != -1 &&
                                            prev_used_fallback != used_fallback) ? 1 : 0;
                prev_used_fallback = used_fallback;
            }

            /* explicit guard for "looks alive but reports nonsense" sensors
             * like socd on broken firmware. If validate accepted the zone but
             * a live read is now <=10C while the rest of the system is hot,
             * treat as invalid for THIS read but keep the zone bound. */
            static int raw_too_low_streak = 0;
            int rebound_this_tick = 0;
            if (c_now > 0 && c_now <= 10) {
                /*
                 * RC9: runtime socd rebind.
                 * New behavior: if primary is socd AND raw_too_low happens for >= 5
                 * consecutive ticks AND fallback is available AND fallback reads a plausible
                 * temperature, permanently rebind primary to fallback for the rest of this
                 * session.
                 */
                raw_too_low_streak++;
                if (raw_too_low_streak >= 5 &&
                    strcmp(g_thermal_cpu_type, "socd") == 0 &&
                    g_thermal_cpu_fallback_zone >= 0 &&
                    g_thermal_cpu_fallback_type[0] != '\0')
                {
                    /* Verify fallback is still plausible before rebinding. */
                    char fbp[128];
                    snprintf(fbp, sizeof(fbp), THERMAL_BASE "/thermal_zone%d/temp",
                             g_thermal_cpu_fallback_zone);
                    int fb_raw = sysfs_read_int(fbp, 0);
                    int fb_c = (fb_raw > 0) ? thermal_raw_to_c(fb_raw) : 0;
                    if (fb_c > 15 && fb_c < 120) {
                        int old_zone = g_thermal_cpu_zone;
                        g_thermal_cpu_zone = g_thermal_cpu_fallback_zone;
                        snprintf(g_thermal_cpu_type, sizeof(g_thermal_cpu_type),
                                 "%s", g_thermal_cpu_fallback_type);
                        snprintf(g_thermal_cpu_reason, sizeof(g_thermal_cpu_reason),
                                 "socd runtime rebind (streak=%d, old_zone=%d -> %s at zone%d, fb_now=%dC)",
                                 raw_too_low_streak, old_zone,
                                 g_thermal_cpu_type, g_thermal_cpu_zone, fb_c);
                        g_thermal_cpu_fallback_zone = -1;
                        g_thermal_cpu_fallback_type[0] = '\0';
                        c_now = fb_c;
                        t->cpu_max_c = c_now;
                        /* Carry the trust level alongside the reading it applies to. */
                        t->source_confidence = g_thermal_source_confidence;
                        t->temp_valid = 1;
                        snprintf(t->temp_invalid_reason, sizeof(t->temp_invalid_reason), "rebind");
                        g_last_thermal_read_ts = time(NULL);
                        g_last_thermal_value = c_now;
                        g_thermal_spike_hold_active = 0;
                        if (c_now > g_asb_cfg.thermal_throttle_temp) t->throttling = 1;
                        raw_too_low_streak = 0;
                        rebound_this_tick = 1;
                    }
                }
                if (!rebound_this_tick) {
                    t->cpu_max_c = g_last_thermal_value;
                    t->temp_valid = 0;
                    snprintf(t->temp_invalid_reason, sizeof(t->temp_invalid_reason), "raw_too_low");
                }
            } else {
                /* Plausible reading — reset the streak */
                raw_too_low_streak = 0;
                int spike_detected = 0;
                int sudden_rise = (g_last_thermal_value > 0 &&
                                   c_now >= g_last_thermal_value + 25);
                int first_extreme = (g_last_thermal_value <= 0 &&
                    c_now >= (g_asb_cfg.thermal_throttle_temp > 0 ?
                              g_asb_cfg.thermal_throttle_temp : 60));
                /* A spike gets exactly one deferred read. If the high value repeats, it is
                 * repeated heat evidence as far as this collector can tell and MUST be
                 * accepted. The old fallback-only path could keep rejecting it forever. */
                if (!g_thermal_spike_hold_active && !used_fallback &&
                    (sudden_rise || first_extreme)) {
                    int peer_hi = 0, peer_n = 0;
                    thermal_spike_peer_high(&peer_hi, &peer_n);
                    int enough_peers = (peer_n >= 2 ||
                        (g_thermal_cpu_fallback_zone >= 0 && peer_n >= 1));
                    if (enough_peers && peer_hi > 0 && c_now >= peer_hi + 25) {
                        spike_detected = 1;
                        g_thermal_spike_hold_active = 1;
                        g_thermal_spike_holds++;
                        g_thermal_spike_last_c = c_now;
                        g_thermal_spike_last_peer_hi = peer_hi;
                        g_thermal_spike_last_peer_n = peer_n;
                        g_thermal_spike_last_ts = time(NULL);
                    }
                }
                if (spike_detected) {
                    /* Hold only the last good value and do not advance throttling this tick.
                     * With no previous value the candidate is unknown, never a valid 0 C. */
                    t->cpu_max_c = g_last_thermal_value;
                    t->temp_valid = (g_last_thermal_value > 0) ? 1 : 0;
                    snprintf(t->temp_invalid_reason, sizeof(t->temp_invalid_reason), "spike");
                } else {
                    g_thermal_spike_hold_active = 0;
                    t->cpu_max_c = c_now;
                    t->temp_valid = 1;
                    snprintf(t->temp_invalid_reason, sizeof(t->temp_invalid_reason),
                             used_fallback ? "fb_used" : "ok");
                    g_last_thermal_read_ts = time(NULL);
                    g_last_thermal_value = t->cpu_max_c;
                    /* throttling = ONLY real temperature exceeding threshold */
                    if (t->cpu_max_c > g_asb_cfg.thermal_throttle_temp) t->throttling = 1;
                }
            }
        } else {
            /* Read failed -- use cached value, mark as stale */
            t->cpu_max_c = g_last_thermal_value;
            t->temp_valid = 0;
            snprintf(t->temp_invalid_reason, sizeof(t->temp_invalid_reason), "read_fail");
        }
    } else {
        /* No thermal zone -- use cached */
        t->cpu_max_c = g_last_thermal_value;
        t->temp_valid = 0;
        snprintf(t->temp_invalid_reason, sizeof(t->temp_invalid_reason), "no_zone");
    }

    /* compute staleness */
    if (g_last_thermal_read_ts > 0) {
        t->temp_age_s = (int)(time(NULL) - g_last_thermal_read_ts);
        /* Mark stale if age exceeds configurable threshold */
        if (g_asb_cfg.thermal_stale_after_s > 0 &&
            t->temp_age_s > g_asb_cfg.thermal_stale_after_s) {
            t->temp_valid = 0;
        }
    }

    if (g_thermal_skin_zone >= 0) {
        snprintf(path, sizeof(path),
            THERMAL_BASE "/thermal_zone%d/temp", g_thermal_skin_zone);
        int sv = sysfs_read_int(path, 0);
        t->skin_temp_c = thermal_raw_to_c(sv);
    }

    /*
     * Re-decide throttling on the skin-anchored gate now that the shell sensor has been read
     * this tick.
     */
    {
        int _se = asb_therm_skin_engage(&g_asb_cfg, t->cpu_max_c, t->skin_temp_c);
        if (_se >= 0) t->throttling = _se;
    }

    /*
     * surface_hotspot = max(sys-therm-6, board_temp).
     */
    if (g_thermal_surface_zone >= 0) {
        snprintf(path, sizeof(path),
            THERMAL_BASE "/thermal_zone%d/temp", g_thermal_surface_zone);
        int sv = sysfs_read_int(path, 0);
        t->surface_hotspot_c = thermal_raw_to_c(sv);
    }
    int _surf_raw = t->surface_hotspot_c;

    /* Board must be read before consensus as well. Using last tick's board value in a
     * current-tick decision is exactly the kind of near-miss that makes a guard look like
     * it works while quietly using stale evidence. */
    if (g_thermal_board_zone >= 0) {
        snprintf(path, sizeof(path),
            THERMAL_BASE "/thermal_zone%d/temp", g_thermal_board_zone);
        int bv = sysfs_read_int(path, 0);
        int bc = thermal_raw_to_c(bv);
        t->board_temp_c = bc;
        if (bc > t->surface_hotspot_c) t->surface_hotspot_c = bc;
    }
    /* A surface zone that never moves is not a measurement.
     *
     * On the OnePlus 15 sys-therm-6 reads 40-41 C in every state - board 30-48, skin 28-37,
     * the same zone pinned at 40 across separate captures. surface_hotspot is max(that,
     * board), so it could never fall below 40: the phase reports printed surfT=40 for
     * everything, and the thermal advisory's heaviest vote (surface, 40% of the score) was
     * measured against a baseline the surface never left.
     *
     * Range is tracked over a long window, using the board value just read. If the zone
     * stays within 1 C while the board moves by 4 C or more, it is dropped and the surface
     * follows the board. A live sensor moves with the board, so it is never dropped.
     *
     * V66 dev12: the verdict needed 300 ticks, and screen-off ticks are sparse: an OP15 boot
     * at 04:00 read "surface 40 C" all night beside a 24 C board and dropped the zone only at
     * 09:17, after the morning's first use - every boot again. Now 60 ticks over 90 minutes
     * are enough too, and the verdict is kept in ASB_SURFACE_PIN_FILE (zone type and value):
     * the next boot starts with the zone dropped if it reads that value, and a zone that
     * moves 3 C away from it is live again (the file goes). V66 dev13: the file also names
     * the kernel release and the number of thermal zones, and a verdict from another build
     * is learned again instead of applied; V66 dev14 adds the ROM fingerprint to that hash. */
    {
        time_t s_now = time(NULL);
        if (!g_surf_boot_checked && g_thermal_surface_zone >= 0 && _surf_raw > 0 && g_thermal_surface_type[0]) {
            g_surf_boot_checked = 1;
            FILE *pf = fopen(ASB_SURFACE_PIN_FILE, "re");
            if (pf) {
                char pty[32] = "";
                int pv = 0, pz = -1;
                unsigned long pk = 0;
                if (fscanf(pf, "%31s %d %d %lx", pty, &pv, &pz, &pk) == 4 && strcmp(pty, g_thermal_surface_type) == 0 &&
                    pz == g_thermal_zones_seen && pk == asb_surface_pin_build() &&
                    _surf_raw - pv <= 1 && pv - _surf_raw <= 1) {
                    g_surface_pinned = 1; g_surface_pin_c = pv; g_surface_pin_boot = 1;
                }
                fclose(pf);
            }
        }
        if (g_surface_pinned) {
            if (_surf_raw > 0 && (_surf_raw - g_surface_pin_c >= 3 || g_surface_pin_c - _surf_raw >= 3)) {
                g_surface_pinned = 0; g_surface_pin_boot = 0; g_surface_pin_revived++;
                unlink(ASB_SURFACE_PIN_FILE);
                g_surf_lo = g_surf_blo = 1000; g_surf_hi = g_surf_bhi = -1000; g_surf_ticks = 0; g_surf_t0 = 0;
            }
        } else if (_surf_raw > 0 && t->board_temp_c > 0) {
            if (!g_surf_t0 || s_now < g_surf_t0) g_surf_t0 = s_now;
            if (_surf_raw < g_surf_lo) g_surf_lo = _surf_raw;
            if (_surf_raw > g_surf_hi) g_surf_hi = _surf_raw;
            if (t->board_temp_c < g_surf_blo) g_surf_blo = t->board_temp_c;
            if (t->board_temp_c > g_surf_bhi) g_surf_bhi = t->board_temp_c;
            ++g_surf_ticks;
            if ((g_surf_hi - g_surf_lo) <= 1 && (g_surf_bhi - g_surf_blo) >= 4 &&
                (g_surf_ticks >= 300 || (g_surf_ticks >= 60 && s_now - g_surf_t0 >= 5400))) {
                g_surface_pinned = 1; g_surface_pin_c = g_surf_lo; g_surface_pin_boot = 0;
                FILE *pf = fopen(ASB_SURFACE_PIN_FILE ".tmp", "we");
                if (pf) {
                    int ok = fprintf(pf, "%s %d %d %lx\n", g_thermal_surface_type[0] ? g_thermal_surface_type : "zone", g_surf_lo,
                                     g_thermal_zones_seen, asb_surface_pin_build()) > 0;
                    if (fclose(pf) != 0) ok = 0;
                    if (ok) rename(ASB_SURFACE_PIN_FILE ".tmp", ASB_SURFACE_PIN_FILE);
                    else unlink(ASB_SURFACE_PIN_FILE ".tmp");
                }
            }
        }
        if (g_surface_pinned && t->board_temp_c > 0) t->surface_hotspot_c = t->board_temp_c;
    }
    /* No sys-therm and no board_temp zone at all: use the shell sensor.
     *
     * The OnePlus 12 (SM8650) exposes shell_front/shell_frame/shell_back but neither of
     * the zones the surface channel looks for, so surface_hotspot stayed 0 for the whole
     * session. Everything that reads it went quiet on that phone without saying so: the
     * screen-on surface-comfort trim never engaged, the thermal advisory lost its heaviest
     * vote, and capture reports printed surfT 0. A shell sensor IS the body temperature,
     * just read through the vendor's estimator, so it is a fair stand-in - and a
     * conservative one, because shell readings sit below the board, so the 46 C comfort
     * mark is reached later rather than sooner. Published as surface_source so a report
     * can say which it was. */
    g_surface_from_skin = 0;
    if (g_thermal_surface_zone < 0 && g_thermal_board_zone < 0 &&
        t->skin_temp_c > 20 && t->skin_temp_c < 70) {
        t->surface_hotspot_c = t->skin_temp_c;
        g_surface_from_skin = 1;
    }

    t->secondary_read_epoch = time(NULL);
    t->independent_surface = _surf_raw > 0 && !g_surface_pinned &&
        g_thermal_surface_zone != g_thermal_skin_zone &&
        g_thermal_surface_zone != g_thermal_board_zone;

    /* Consensus runs only after all current-tick non-CPU evidence is available. */
    /* Thermal consensus v2: cross-check the control temperature against the other
     * sources before anything acts on it.
     *
     * V63 closed the socd case - a sensor whose scale was wrong. This is the next class:
     * a sensor whose scale is fine but whose reading has drifted away from everything
     * else on the device. Firmware differs in what CPU, battery, skin and board zones
     * mean, and a control value that disagrees with all of them is not more accurate for
     * being more specific.
     *
     * The rule is deliberately one-directional and conservative:
     *   - a control temperature far ABOVE every peer causes throttling nobody needs, so
     *     confidence drops and the report says why
     *   - a control temperature far BELOW every peer is the dangerous direction: it hides
     *     real heat. There the more conservative peer wins outright.
     *
     * What this does NOT do, and the plan is explicit about it: no blind averaging of
     * incomparable zones, and no substituting a vendor trip point. Battery and skin are
     * compared as sanity peers, never promoted to control - they lag the die by minutes
     * and driving frequency off them would throttle late every time.
     */
    {
        /* Never report last tick's consensus as current evidence when a peer disappears.
         * These globals feed both state and JSON diagnostics. */
        g_thermal_peer_hi = 0;
        g_thermal_peer_lo = 0;
        g_thermal_peer_n  = 0;
        g_thermal_consensus_note[0] = '\0';

        /* Battery temperature is deliberately absent: it lives in asb_battery_t, which
         * this function does not receive, and reaching across for it would couple two
         * collectors that are otherwise independent. Skin, board and surface are evidence
         * of the wider thermal envelope, never replacement CPU sensors. */
        int peer[4], np = 0;
        if (t->skin_temp_c        > 10 && t->skin_temp_c        < 90) peer[np++] = t->skin_temp_c;
        if (t->board_temp_c       > 10 && t->board_temp_c       < 90) peer[np++] = t->board_temp_c;
        /* A surface borrowed from the shell sensor is the same reading as skin: counting it
         * twice would give one sensor two votes in the consensus. */
        if (!g_surface_from_skin &&
            t->surface_hotspot_c  > 10 && t->surface_hotspot_c  < 90) peer[np++] = t->surface_hotspot_c;

        if (np >= 2 && t->cpu_max_c > 0) {
            int hi = peer[0], lo = peer[0];
            for (int i = 1; i < np; i++) {
                if (peer[i] > hi) hi = peer[i];
                if (peer[i] < lo) lo = peer[i];
            }
            /* A CPU die normally runs hotter than the shell/board. These peers can warn
             * that the wider device envelope is hot or that the CPU source is unusual, but
             * they are not interchangeable with a CPU die sensor and must never overwrite
             * cpu_max_c. Platform thermal mitigation remains the hard safety authority. */
            if (t->cpu_max_c > hi + ASB_CONSENSUS_MAX_ABOVE_C) {
                snprintf(g_thermal_consensus_note, sizeof(g_thermal_consensus_note),
                         "CPU control %dC is %dC above hottest non-CPU peer (%dC); source retained, review evidence",
                         t->cpu_max_c, t->cpu_max_c - hi, hi);
            } else if (hi > t->cpu_max_c + ASB_CONSENSUS_MAX_BELOW_C) {
                snprintf(g_thermal_consensus_note, sizeof(g_thermal_consensus_note),
                         "non-CPU peer is hot (%dC vs CPU control %dC); CPU source retained, platform safety may override",
                         hi, t->cpu_max_c);
            }
            g_thermal_peer_hi = hi;
            g_thermal_peer_lo = lo;
            g_thermal_peer_n  = np;
        }
    }

    /* Read the registered caps every tick, not only when headroom is wanted.
     *
     * This sat inside `if (need_headroom)`, and need_headroom follows the session plan -
     * it is 0 on most ticks and always 0 in deep-idle economy. But the cap-source
     * classifier runs EVERY tick and treats perf_cap == 0 as "the governor never
     * registered a ceiling", so on every skipped tick it published cap_owner=shell.
     *
     * That is the whole mystery: three devices reporting ASB ownership of 0-11%, a capture
     * where 173 of 301 samples said shell, and a diag where the kernel node plainly holds
     * 0:2117148 ... 6:2037688 while the module records perf_cap_p0=0. The governor was
     * registering its caps all along. Nobody was reading the answer.
     *
     * The read is one open, one 256-byte read, one close of a sysfs node - cheaper than the
     * thermal zone scan that already runs unconditionally beside it, and far cheaper than
     * the wrong decisions taken downstream from a false zero.
     */
    {
        char buf[256];
        int fd = open("/sys/kernel/msm_performance/parameters/cpu_max_freq",
                       O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            int n = (int)read(fd, buf, sizeof(buf) - 1);
            close(fd);
            if (n > 0) {
                buf[n] = '\0';
                /* Two passes: find the highest CPU the node lists, then read its frequency.
                   _prime_cpu is cached because topology cannot change at runtime. */
                static int _prime_cpu = -1;
                int _seen_max_cpu = -1;
                char *p = buf;
                while (*p) {
                    int cpu = -1, freq = 0;
                    if (sscanf(p, "%d:%d", &cpu, &freq) == 2) {
                        /* Prime CPU by topology, not by the number 6.
                         *
                         * msm_performance lists every CPU. Hardcoding 6 works on a 6+2 like
                         * canoe or sun and fails on pineapple, whose clusters are numbered
                         * 0/2/5/7 - there is no cpu 6, so perf_cap_p6 stayed zero forever.
                         * Zero means "governor never registered a cap", which sends the
                         * classifier down its shell-only branch and makes every sample read
                         * as cap_owner=shell. Three devices reported ASB owning the ceiling
                         * 0-11% of the time; this is why.
                         *
                         * The prime is the highest-numbered CPU the node reports, which is
                         * true on every Qualcomm layout in use. */
                        if (cpu > _seen_max_cpu) _seen_max_cpu = cpu;
                        if (cpu == 0 && freq > 0) t->perf_cap_p0 = freq;
                        if (cpu == _prime_cpu && freq > 0) t->perf_cap_p6 = freq;
                    }
                    while (*p && *p != ' ' && *p != '\n' && *p != '\t') p++;
                    while (*p == ' ' || *p == '\n' || *p == '\t' || *p == '\r') p++;
                }
                /* First tick: learn the prime index, then re-parse so this tick already has a
                   value instead of publishing a zero the classifier reads as "no registration".
                
                   This block was previously spliced into an unrelated else-branch of the headroom
                   recovery logic, several levels away from the loop whose variables it uses. It
                   compiled - the names were still in scope - and simply never ran, so perf_cap_p6
                   stayed 0 on a device whose node plainly lists 6:1671109, and every sample kept
                   reporting cap_owner=shell. */
                if (_prime_cpu < 0 && _seen_max_cpu > 0) {
                    _prime_cpu = _seen_max_cpu;
                    p = buf;
                    while (*p) {
                        int cpu2 = -1, freq2 = 0;
                        if (sscanf(p, "%d:%d", &cpu2, &freq2) == 2) {
                            if (cpu2 == _prime_cpu && freq2 > 0) t->perf_cap_p6 = freq2;
                        }
                        while (*p && *p != ' ' && *p != '\n' && *p != '\t') p++;
                        while (*p == ' ' || *p == '\n' || *p == '\t' || *p == '\r') p++;
                    }
                }
                /* Remember what parsed, for a later tick that cannot read the node. */
                if (t->perf_cap_p0 > 0) _last_perf_cap_p0 = t->perf_cap_p0;
                if (t->perf_cap_p6 > 0) _last_perf_cap_p6 = t->perf_cap_p6;
                /* Our own boost-time registration is not headroom lost to the kernel.
                 *
                 * In HEAVY/GAMING the writer registers ASB's ceilings with msm_performance,
                 * and the node keeps them afterwards. Read back here, they became "headroom
                 * 34%" -> hard_clamp -> thermal_cap and SUSTAINED, logged on an OP12 as
                 * "kernel thermal cap detected before temp threshold" (perf_cap p0=787200
                 * p6=1075200) at 49 C. A cap equal to what ASB wrote says nothing about the
                 * vendor; headroom stays at its "unknown" default for that tick. */
                int _own_msm = (t->perf_cap_p0 > 0 && g_asb_msm_written[0] > 0 &&
                                t->perf_cap_p0 == g_asb_msm_written[0]);
                if (_own_msm) {
                    snprintf(t->headroom_invalid_reason, sizeof(t->headroom_invalid_reason), "own_cap");
                } else
                if (t->perf_cap_p0 > 0 && cpu_slot_contains_cpu(0, 0) &&
                    metrics_headroom_pct_from_cap(t->perf_cap_p0, g_cpu_slot_hwmax[0],
                                                  &t->headroom_pct) == 0) {
                    /* split into soft/hard clamp instead of blunt throttling.
                     * soft_clamp = advisory (reduce aggression, no SUSTAINED)
                     * hard_clamp = actionable (can lead to SUSTAINED if confirmed) */
                    int soft_pct = (g_asb_cfg.soft_clamp_headroom_pct > 0)
                                   ? g_asb_cfg.soft_clamp_headroom_pct : 70;
                    int hard_pct = (g_asb_cfg.hard_clamp_headroom_pct > 0)
                                   ? g_asb_cfg.hard_clamp_headroom_pct : 45;
                    if (t->headroom_pct < soft_pct) t->soft_clamp = 1;
                    if (t->headroom_pct < hard_pct) t->hard_clamp = 1;
                    t->headroom_valid = 1;
                    snprintf(t->headroom_invalid_reason, sizeof(t->headroom_invalid_reason), "ok");
                    /*
                     * detect "dead" headroom signal on SoCs like SM8850 where msm_performance
                     * always reports max freq → headroom permanently 100%.
                     */
                    {
                        static int headroom_100_streak = 0;
                        static int headroom_dead_session = 0;
                        static int implausible_hot_streak = 0;
                        static int headroom_recover_streak = 0;
                        if (headroom_dead_session) {
                            /*
                             * Previously latched as a dead/stuck msm_performance interface.
                             */
                            if (t->headroom_pct < 100 &&
                                !(t->cpu_max_c >= 60 && t->headroom_pct >= 95)) {
                                headroom_recover_streak++;
                                if (headroom_recover_streak >= 5) {
                                    headroom_dead_session = 0;
                                    headroom_100_streak = 0;
                                    implausible_hot_streak = 0;
                                    headroom_recover_streak = 0;
                                    t->headroom_valid = 1;
                                    snprintf(t->headroom_invalid_reason,
                                             sizeof(t->headroom_invalid_reason), "ok");
                                } else {
                                    t->headroom_valid = 0;
                                    snprintf(t->headroom_invalid_reason,
                                             sizeof(t->headroom_invalid_reason), "dead_iface");
                                }
                            } else {
                                headroom_recover_streak = 0;
                                t->headroom_valid = 0;
                                snprintf(t->headroom_invalid_reason,
                                         sizeof(t->headroom_invalid_reason), "dead_iface");
                            }
                        } else if (t->headroom_pct >= 100) {
                            headroom_100_streak++;
                            /*
                             * implausible_hot_100 detector — chatgpt review flagged that
                             * headroom=100 while CPU=60-69°C is physically wrong.
                             */
                            if (t->cpu_max_c >= 60 && t->headroom_pct >= 95) {
                                implausible_hot_streak++;
                                if (implausible_hot_streak >= 3) {
                                    t->headroom_valid = 0;
                                    snprintf(t->headroom_invalid_reason,
                                             sizeof(t->headroom_invalid_reason),
                                             "implausible_hot");
                                    goto headroom_status_done;
                                }
                            } else {
                                implausible_hot_streak = 0;
                            }
                            if (headroom_100_streak >= 60) {
                                /* msm_performance is permanently broken on this device;
                                 * don't keep paying the cost of reads + don't keep
                                 * re-evaluating. */
                                headroom_dead_session = 1;
                                t->headroom_valid = 0;
                                snprintf(t->headroom_invalid_reason,
                                         sizeof(t->headroom_invalid_reason), "dead_iface");
                            } else if (headroom_100_streak >= 10) {
                                t->headroom_valid = 0;  /* advisory-only */
                                snprintf(t->headroom_invalid_reason,
                                         sizeof(t->headroom_invalid_reason), "stuck_100");
                            }
                        } else {
                            headroom_100_streak = 0;
                            implausible_hot_streak = 0;
                        }
                    headroom_status_done: ;
                    }
                } else if (t->perf_cap_p0 > 0) {
                    t->headroom_valid = 0;
                    if (g_cpu_slot_hwmax[0] <= 0)
                        snprintf(t->headroom_invalid_reason, sizeof(t->headroom_invalid_reason), "topology_absent");
                    else if (!cpu_slot_contains_cpu(0, 0))
                        snprintf(t->headroom_invalid_reason, sizeof(t->headroom_invalid_reason), "cpu0_not_slot0");
                    else
                        snprintf(t->headroom_invalid_reason, sizeof(t->headroom_invalid_reason), "invalid_cap");
                }
            }
        }
    }
}

/* Which source answered last, for diagnostics.
 *
 * A field capture shows the cost of not knowing: the active tick did not fire once
 * across an hour of screen-ON use, so the module ran the whole session on the 10 s idle
 * cadence - slow reactions on a phone someone was actively using. The report said
 * "screen_on=?" and there was no way to tell whether the vendor node was missing, the
 * generic fallback answered, or nothing was readable at all.
 *
 * 0 = unknown, 1..3 = vendor paths, 4 = generic backlight, 5 = default,
 * 6 = Android display state said doze (always-on display: screen off, fix115),
 * 7 = Android display state just switched ON (fix116). */
static int g_screen_src = 0;

/* Read accessor for the screen-source tag. */
static int metrics_screen_src(void) { return g_screen_src; }

/* Android's own display power state (fix115).
 *
 * The framework publishes android.view.Display.STATE_* in debug.tracing.screen_state on
 * every display transition - the property perfetto's display-state probe reads: 1 OFF,
 * 2 ON, 3 DOZE, 4 DOZE_SUSPEND, 5 VR, 6 ON_SUSPEND. -1 = not available (host build,
 * property absent, or not a single digit). A shared-memory read, no fork, no binder. */
#ifndef ASB_DISPLAY_STATE_FIXTURE
static int asb_display_state_read(void) {
#if defined(__ANDROID__)
    char v[PROP_VALUE_MAX];
    v[0] = 0;
    if (__system_property_get("debug.tracing.screen_state", v) <= 0) return -1;
    if (v[0] < '0' || v[0] > '9' || v[1] != 0) return -1;
    return v[0] - '0';
#else
    return -1;
#endif
}
#endif

/* Last state read, and how long a lit panel was really the always-on display. */
static int    g_display_state = -1;
static long   g_scr_aod_s = 0;
static time_t g_scr_aod_last = 0;
/* When the display-state waiter (fix116) last saw Android switch the display ON. */
static time_t g_disp_prop_on_ts = 0;

static int metrics_screen_on(void) {
    /* An always-on display is a screen that is OFF.
     *
     * Every OnePlus in the field captures answers this question from panel0-backlight
     * (screen_src=3): the oplus_display nodes are not there. An always-on display keeps
     * that backlight lit - an OnePlus 13R capture had it at 493/4094 for 43 minutes of a
     * night, Android itself "Dozing" - so the governor ran screen-ON: LIGHT_IDLE ceilings
     * instead of deep idle, the 2-6 s active tick, no quiet night, the tuner's screen-on
     * branch, and Smart learning those hours as screen time. 247 of 379 screen-off samples
     * on that phone looked like this; the sleep phase stayed 64% awake.
     *
     * Only DOZE / DOZE_SUSPEND decide here, and only towards "off": the framework sets
     * them for the always-on and ambient displays, which take no input. Everything else
     * (property missing, OFF, ON) goes on to the panel nodes exactly as before, so a ROM
     * without the property behaves as it did. */
    int ds = asb_display_state_read();
    g_display_state = ds;
    if (ds == 3 || ds == 4) {
        time_t now = time(NULL);
        if (g_scr_aod_last > 0 && now > g_scr_aod_last && now - g_scr_aod_last <= 300)
            g_scr_aod_s += (long)(now - g_scr_aod_last);
        g_scr_aod_last = now;
        g_screen_src = 6;
        return 0;
    }
    g_scr_aod_last = 0;
    /* Android switched the display ON within the last 3 s (fix116): on, even while the
     * backlight is still at 0 - it rises a few hundred ms after the state, and that gap is
     * what sent unlocks through re-check chains or, missed, a 45 s deep-idle tick. Only a
     * fresh transition counts; after 3 s the panel nodes decide again, so a property that
     * stopped moving can never hold the phone on screen-on rails. */
    if (ds == 2 && g_disp_prop_on_ts > 0) {
        time_t now = time(NULL);
        if (now >= g_disp_prop_on_ts && now - g_disp_prop_on_ts <= 3) { g_screen_src = 7; return 1; }
    }
    const char *paths[] = { PATH_SCREEN_STATUS, PATH_SCREEN_STATUS2, NULL };
    for (int i = 0; paths[i]; i++) {
        int v = sysfs_read_int(paths[i], -1);
        if (v == 1) { g_screen_src = i + 1; return 1; }
        if (v == 0) { g_screen_src = i + 1; return 0; }
    }
    int bl = sysfs_read_int(PATH_BACKLIGHT, -1);
    if (bl > 0)  { g_screen_src = 3; return 1; }
    if (bl == 0) { g_screen_src = 3; return 0; }

    /* All three sources above are OPlus paths. A ROM that names them differently reached
     * the fallback and got "screen on" forever - which means DEEP_IDLE is never entered,
     * the tick cadence never drops to its idle tiers, and quiet night never arms. The
     * module runs at screen-on cost around the clock on a phone that is asleep.
     *
     * The generic backlight class is the portable spelling of the same thing: any device
     * with a panel exposes at least one entry under /sys/class/backlight. Trying it before
     * giving up covers ROMs the vendor paths do not.
     */
    {
        static const char *generic_bl[] = {
            "/sys/class/backlight/panel-backlight/brightness",
            "/sys/class/backlight/backlight/brightness",
            "/sys/class/leds/lcd-backlight/brightness",
            NULL
        };
        for (int i = 0; generic_bl[i]; i++) {
            int g = sysfs_read_int(generic_bl[i], -1);
            if (g > 0)  { g_screen_src = 4; return 1; }
            if (g == 0) { g_screen_src = 4; return 0; }
        }
    }

    /* Still nothing readable. "On" remains the safe default - treating an unknown screen
     * as off would let the module apply screen-off ceilings while someone is using the
     * phone, and a stutter is worse than a missed saving. */
    g_screen_src = 5; return 1;
}

static long g_wlan_tx_prev = 0, g_wlan_rx_prev = 0;
static long g_rmnet_tx_prev = 0, g_rmnet_rx_prev = 0;
static struct timespec g_wlan_ts_prev = {0};

static void metrics_read_network(asb_misc_t *m, const struct timespec *now) {
    long tx = sysfs_read_long(PATH_WLAN_TX, 0);
    long rx = sysfs_read_long(PATH_WLAN_RX, 0);
    long mtx = rmnet_read_total("tx_bytes");
    long mrx = rmnet_read_total("rx_bytes");
    if (g_wlan_ts_prev.tv_sec > 0) {
        double dt = (double)(now->tv_sec - g_wlan_ts_prev.tv_sec) +
                    (double)(now->tv_nsec - g_wlan_ts_prev.tv_nsec) * 1e-9;
        if (dt > 0.1) {
            m->wlan_tx_bps = (long)((double)(tx - g_wlan_tx_prev) / dt);
            m->wlan_rx_bps = (long)((double)(rx - g_wlan_rx_prev) / dt);
            m->rmnet_tx_bps = (long)((double)(mtx - g_rmnet_tx_prev) / dt);
            m->rmnet_rx_bps = (long)((double)(mrx - g_rmnet_rx_prev) / dt);
            /* Interface resets and roaming can decrease either set of counters. */
            if (m->wlan_tx_bps < 0) m->wlan_tx_bps = 0;
            if (m->wlan_rx_bps < 0) m->wlan_rx_bps = 0;
            /* A link that went away takes its counters with it (fix122): no negative rate. */
            if (m->rmnet_tx_bps < 0) m->rmnet_tx_bps = 0;
            if (m->rmnet_rx_bps < 0) m->rmnet_rx_bps = 0;
        }
    }
    g_wlan_tx_prev = tx;
    g_wlan_rx_prev = rx;
    g_rmnet_tx_prev = mtx;
    g_rmnet_rx_prev = mrx;
    g_wlan_ts_prev = *now;
}

/*
 * --------------------------------------------------------------------------- Camera activity.
 * Busy provider = camera streaming, and that is true for the OEM camera app, third-party apps
 * and any HAL client alike.
 */
#define ASB_CAM_RESCAN_COOLDOWN_S 30
/* Screen on: the camera can be opened at any moment, so the guard has to be able to
 * arrive within a few seconds rather than up to half a minute. */
#define ASB_CAM_RESCAN_SCREEN_ON_S 5

static pid_t             g_cam_pid = 0;      /* first match; 0 = rescan needed */
/* Every camera process, not only the first one /proc lists (fix102).
 *
 * cameraserver, the vendor provider and OPlus' camerahalext all match, and which comes first
 * is pid order - different on every model and every boot. When that first one was the
 * framework's cameraserver (a few % while recording) or an idle secondary provider, the
 * provider doing the real work was never measured and the camera guard never engaged on
 * that phone. The load is now the sum over all of them. */
#define ASB_CAM_PID_MAX 8
static pid_t             g_cam_pids[ASB_CAM_PID_MAX];
static int               g_cam_npid = 0;
static int               g_cam_set_stale = 0; /* a member exited; discover its replacement */
static time_t            g_cam_scan_ts = 0;
static unsigned long long g_cam_jif_prev = 0;
static struct timespec   g_cam_ts_prev = {0};
static time_t            g_cam_hold_until = 0;
/* When the screen last turned on, and whether it was on at the previous sample. Set in the
 * metrics pass right before camera activity is read, so metrics_camera_active can tell a
 * face-unlock burst from a camera session - see the grace note there. */
static time_t            g_cam_scr_on_since = 0;
static int               g_cam_scr_prev     = 0;
#define ASB_CAM_UNLOCK_WINDOW_S 5

static int cam_cmdline_matches(pid_t pid) {
    char path[64], buf[288];
    snprintf(path, sizeof(path), "/proc/%d/cmdline", (int)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    int n = (int)read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return 0;
    for (int i = 0; i < n; i++) if (buf[i] == '\0') buf[i] = ' ';
    buf[n] = '\0';
    if (strstr(buf, "camera.provider"))  return 1;
    if (strstr(buf, "camerahalserver"))  return 1;
    if (strstr(buf, "camerahalservice")) return 1;
    if (strstr(buf, "camerahalext"))     return 1;
    if (strstr(buf, "/cameraserver"))    return 1;
    return 0;
}

static pid_t cam_find_pid(void) {
    DIR *d = opendir("/proc");
    if (!d) return 0;
    struct dirent *e;
    pid_t found = 0;
    g_cam_npid = 0;
    g_cam_set_stale = 0;
    while ((e = readdir(d)) != NULL) {
        const char *nm = e->d_name;
        if (nm[0] < '1' || nm[0] > '9') continue;
        int numeric = 1;
        for (const char *q = nm; *q; q++) {
            if (*q < '0' || *q > '9') { numeric = 0; break; }
        }
        if (!numeric) continue;
        pid_t pid = (pid_t)atoi(nm);
        if (cam_cmdline_matches(pid)) {
            if (!found) found = pid;
            g_cam_pids[g_cam_npid++] = pid;
            if (g_cam_npid >= ASB_CAM_PID_MAX) break;
        }
    }
    closedir(d);
    return found;
}

static unsigned long long cam_read_jiffies(pid_t pid) {
    char path[64], buf[640];
    snprintf(path, sizeof(path), "/proc/%d/stat", (int)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0ULL;
    int n = (int)read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return 0ULL;
    buf[n] = '\0';
    /* comm can itself contain spaces and parentheses -- start after the LAST
     * ')' so the field walk below can never be thrown off by the process name. */
    char *rest = strrchr(buf, ')');
    if (!rest) return 0ULL;
    rest++;
    unsigned long long ut = 0ULL, st = 0ULL;
    int field = 2;
    char *save = NULL;
    for (char *tok = strtok_r(rest, " ", &save); tok; tok = strtok_r(NULL, " ", &save)) {
        field++;
        if (field == 14) ut = strtoull(tok, NULL, 10);
        else if (field == 15) { st = strtoull(tok, NULL, 10); break; }
    }
    return ut + st;
}

/* Sum over every camera process found at the last scan. 0 only when ALL of them are gone.
 * One exited helper does not throw away the survivors' CPU time, but it DOES make the set
 * stale: cameraserver often survives a vendor-provider restart, so without this signal the
 * replacement provider would be absent from the sum until the five-minute refresh. */
static unsigned long long cam_read_jiffies_all(void) {
    unsigned long long sum = 0ULL;
    int alive = 0;
    g_cam_set_stale = 0;
    for (int i = 0; i < g_cam_npid; i++) {
        unsigned long long j = cam_read_jiffies(g_cam_pids[i]);
        if (j) { sum += j; alive++; }
        else g_cam_set_stale = 1;
    }
    return alive ? sum : 0ULL;
}

static int metrics_camera_active(const struct timespec *now) {
    if (!g_asb_cfg.camera_hold_enable) {
        g_cam_hold_until = 0;
        return 0;
    }
    /* No camera guard while the screen is off (fix141).
     *
     * The guard exists for preview, focus and the shot - things someone is looking at. OP15
     * capture 2830 recorded camera_hold=1 three times, every one with the screen off or in
     * always-on doze (23:10:44, 00:42:09, 00:42:55), and the earlier OP15 and CPH2747
     * captures show the same: a face-unlock burst at a wake that ran past the 5 s unlock
     * window, then the 20 s grace carried uclamp 100 on every tier, all cores open and
     * swappiness 10 into the dark. Android stops a camera app when the screen goes off, so
     * nothing a user could see is lost. Dropping the hold here also ends the tail at once,
     * and the provider is not sampled at all with the screen off - not a /proc walk on a
     * sleeping phone. g_cam_scr_prev is this tick's screen state (set just before the
     * call in metrics_read_all). */
    if (!g_cam_scr_prev) {
        g_cam_hold_until = 0;
        g_cam_jif_prev = 0ULL;
        return 0;
    }
    time_t wall = time(NULL);
    /* The set is refreshed every five minutes even while one member lives: cameraserver
     * outlives a provider that crashed and restarted under a new pid, and the sum would
     * otherwise keep measuring only the survivors. Not mid-session (busy hold active). */
    if (g_cam_pid > 0 && wall - g_cam_scan_ts >= 300 && wall >= g_cam_hold_until) {
        g_cam_pid = 0; g_cam_npid = 0; g_cam_jif_prev = 0ULL;
    }
    if (g_cam_pid <= 0) {
        /* Rescan sooner while the screen is on.
         *
         * The /proc walk is throttled because it is expensive, and 30 s is a reasonable
         * price when nothing is happening. But it also means a camera opened one second
         * after the last scan runs unguarded for the next twenty-nine - and those are
         * exactly the seconds that matter: preview bring-up, autofocus, exposure
         * convergence, the first frames. Users report the camera as slow to open and
         * stuttery while shooting, which is what an unguarded bring-up looks like.
         *
         * Nobody opens the camera with the screen off, so the long interval is only ever
         * right in that case - and that is where the saving actually matters, since a
         * sleeping phone should not be walking /proc at all. With the screen on, five
         * seconds costs a few hundred directory entries and buys a guard that arrives
         * before the shot instead of after it.
         *
         * screen_on is read directly here rather than taken from the metrics struct,
         * because this function runs before that field is filled this tick.
         */
        int _cam_cooldown = ASB_CAM_RESCAN_COOLDOWN_S;
        if (metrics_screen_on()) _cam_cooldown = ASB_CAM_RESCAN_SCREEN_ON_S;
        if (wall - g_cam_scan_ts < _cam_cooldown)
            return (wall < g_cam_hold_until) ? 1 : 0;
        g_cam_scan_ts  = wall;
        g_cam_pid      = cam_find_pid();
        g_cam_jif_prev = 0ULL;
    }
    if (g_cam_pid <= 0) return 0;

    unsigned long long jif = g_cam_npid > 0 ? cam_read_jiffies_all() : cam_read_jiffies(g_cam_pid);
    /* A surviving cameraserver must not hide a provider that exited and restarted. Refresh
       on that process-exit/read-loss event and only outside an active hold: no additional
       periodic /proc walk and no mid-session baseline change. The existing five-second
       screen-on cooldown also bounds the pathological case of a persistently unreadable or
       zero-jiffies member; the next tick baselines the new set before judging its CPU delta. */
    if (g_cam_set_stale && wall >= g_cam_hold_until) {
        if (wall - g_cam_scan_ts >= ASB_CAM_RESCAN_SCREEN_ON_S) {
            g_cam_scan_ts = wall;
            g_cam_pid = cam_find_pid();
            g_cam_jif_prev = 0ULL;
            return 0;
        }
    }
    if (jif == 0ULL) {
        g_cam_pid      = 0;
        g_cam_jif_prev = 0ULL;
        return (wall < g_cam_hold_until) ? 1 : 0;
    }

    int busy = 0;
    if (g_cam_jif_prev > 0ULL && g_cam_ts_prev.tv_sec > 0 && jif >= g_cam_jif_prev) {
        double dt = (double)(now->tv_sec - g_cam_ts_prev.tv_sec) +
                    (double)(now->tv_nsec - g_cam_ts_prev.tv_nsec) * 1e-9;
        if (dt > 0.2) {
            long hz = sysconf(_SC_CLK_TCK);
            if (hz <= 0) hz = 100;
            double pct = ((double)(jif - g_cam_jif_prev) / (double)hz) / dt * 100.0;
            if (pct >= (double)g_asb_cfg.camera_busy_pct) busy = 1;
        }
    }
    g_cam_jif_prev = jif;
    g_cam_ts_prev  = *now;

    if (busy) {
        int grace = g_asb_cfg.camera_hold_grace_s;
        if (grace < 0) grace = 0;
        /* No 20 s tail for a burst in the first seconds after the screen turns on.
         *
         * Detection is the camera provider's CPU load and nothing else, and face unlock
         * drives that same provider. So every unlock engaged the guard - uclamp 100 on
         * top-app, foreground AND background, every core open, swappiness 10 - and the
         * grace then held it for camera_hold_grace_s after the burst ended. A field capture
         * shows the foreground tier reading "max" at the wake boundary again and again, with
         * camera_hold=0: 30 wakes in 289 minutes, roughly 11 minutes of full camera rails,
         * landing exactly when apps resync after sleep and a background tier at 100 lets
         * them run uncapped on the big cores.
         *
         * The guard itself is unchanged: while the provider is busy it stays engaged, so a
         * real camera session - including one launched straight from the lock screen - is
         * boosted as before, because preview keeps the provider busy continuously. Only the
         * tail after a SHORT burst right after screen-on is dropped. A camera closed later in
         * the session still gets the full grace. */
        if (g_cam_scr_on_since > 0 && (wall - g_cam_scr_on_since) < ASB_CAM_UNLOCK_WINDOW_S)
            grace = 0;
        g_cam_hold_until = wall + grace;
        return 1;
    }
    return (wall < g_cam_hold_until) ? 1 : 0;
}

/* Is any playback stream running right now? (fix141)
 *
 * 1 = a playback substream reports RUNNING, 0 = none does, -1 = cannot tell. The kernel's
 * own PCM state - the same signal service.sh's DSP route watcher uses - so it covers the
 * speaker, wired and the Bluetooth offload path alike without a dumpsys.
 * The status paths are listed once and re-listed every ten minutes (cards and PCM devices do
 * not come and go during a session); a call then costs one small read per playback
 * substream. Used by the screen-off drain tracker to tell an idle stretch from music
 * playing with the screen off.
 *
 * A kernel that lists no such substream, or lists some and lets none be read, has not said that
 * nothing plays - it says nothing at all. There the output threads of audioserver answer
 * (asb_audiothreads.h). */
#ifndef ASOUND_BASE
#define ASOUND_BASE "/proc/asound"
#endif
#define ASB_PCM_PATHS_MAX 96
static char   g_pcm_paths[ASB_PCM_PATHS_MAX][112];
static int    g_pcm_npaths = -1;      /* -1 = never listed */
static time_t g_pcm_list_ts = 0;
/* What answered last, published as pcm_probe. The state file can be read before the first
 * look, and "none" there would claim a look that failed. */
static const char *g_pcm_probe = "unasked";
static void metrics_pcm_list(void) {
    g_pcm_npaths = 0;
    DIR *dc = opendir(ASOUND_BASE);
    if (!dc) { g_pcm_npaths = -1; return; }
    struct dirent *ec;
    while ((ec = readdir(dc)) != NULL && g_pcm_npaths < ASB_PCM_PATHS_MAX) {
        if (strncmp(ec->d_name, "card", 4) != 0 || !isdigit((unsigned char)ec->d_name[4])) continue;
        char cdir[48];
        snprintf(cdir, sizeof(cdir), ASOUND_BASE "/%.16s", ec->d_name);
        DIR *dp = opendir(cdir);
        if (!dp) continue;
        struct dirent *ep;
        while ((ep = readdir(dp)) != NULL && g_pcm_npaths < ASB_PCM_PATHS_MAX) {
            size_t ln = strlen(ep->d_name);
            /* pcmNp only: capture streams (pcmNc) are microphones, not playback. */
            if (strncmp(ep->d_name, "pcm", 3) != 0 || ln < 5 || ep->d_name[ln - 1] != 'p') continue;
            char pdir[80];
            snprintf(pdir, sizeof(pdir), "%s/%.24s", cdir, ep->d_name);
            DIR *ds = opendir(pdir);
            if (!ds) continue;
            struct dirent *es;
            while ((es = readdir(ds)) != NULL && g_pcm_npaths < ASB_PCM_PATHS_MAX) {
                if (strncmp(es->d_name, "sub", 3) != 0 || !isdigit((unsigned char)es->d_name[3])) continue;
                snprintf(g_pcm_paths[g_pcm_npaths], sizeof(g_pcm_paths[0]), "%s/%.8s/status", pdir, es->d_name);
                g_pcm_npaths++;
            }
            closedir(ds);
        }
        closedir(dp);
    }
    closedir(dc);
}
static int metrics_pcm_playing(void) {
    time_t now = time(NULL);
    if (g_pcm_npaths < 0 || now - g_pcm_list_ts >= 600 || now < g_pcm_list_ts) {
        g_pcm_list_ts = now;
        metrics_pcm_list();
    }
    int answered = 0;
    for (int i = 0; i < g_pcm_npaths; i++) {
        int fd = open(g_pcm_paths[i], O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        char buf[40];
        int n = (int)read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (n <= 0) continue;
        buf[n] = '\0';
        answered = 1;
        if (strstr(buf, "RUNNING")) { g_pcm_probe = "pcm"; return 1; }
    }
    if (answered) { g_pcm_probe = "pcm"; return 0; }
    int r = asb_at_active(ASB_AT_OUT, g_cam_scr_prev, ASB_AT_NOW());
    g_pcm_probe = g_at_n > 0 ? "threads" : "none";
    return r;
}

static void metrics_read_all(asb_metrics_t *m, int need_headroom, int need_thermal) {
    clock_gettime(CLOCK_MONOTONIC, &m->ts);
    metrics_read_battery(&m->bat);
    metrics_read_gpu(&m->gpu);
    metrics_read_cpu(&m->cpu);
    if (need_thermal)
        metrics_read_thermal(&m->therm, need_headroom);
    m->misc.screen_on = metrics_screen_on();
    if (m->misc.screen_on && !g_cam_scr_prev) g_cam_scr_on_since = time(NULL);
    g_cam_scr_prev = m->misc.screen_on;
    m->misc.camera_active = metrics_camera_active(&m->ts);
    metrics_read_network(&m->misc, &m->ts);
}
