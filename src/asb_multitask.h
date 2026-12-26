/* Smart V8 (T1): four multitasking metrics, measured only.
 *
 * Field (63 captures, five models): not one number said how often an app the user came back to
 * had to start again. Before Smart touches memory or the background (stage 3), it measures:
 *
 *  (a) warm returns - an app comes back to the front after 30 min / 4 h / 24 h away: was its
 *      process still alive (warm) or new (cold)? The app's main process is found in the top-app
 *      cgroup (the same files the app lookup reads) and its age is read from /proc/<pid>/stat
 *      against /proc/uptime: younger than ASB_MT_COLD_S at the moment the switch is seen = a
 *      cold start. No process found = unknown, never guessed;
 *  (b) exit reasons - runtime/asb_multitask.sh reads `dumpsys activity exit-info` at most every
 *      six hours, two minutes into a screen-off, and counts the exits since its last read by
 *      class: low memory, cached-process limit, freezer, other system kills, user, crash, own
 *      exit (nothing else leaves the script);
 *  (c) jank right after a return - Android's frame counters (graphicsstats, the probe the
 *      smoothness test uses, into a file of its own) read when the switch is seen and once more
 *      about two seconds later, at most once per ten minutes. The switch is seen up to one app
 *      refresh late (10 s without the Zygisk observer), so this is "the first seconds after the
 *      switch was seen", not a frame-exact two seconds: the sampled window length is published;
 *  (d) switch time - the same screen-off pass reads the activity launch times Android logs
 *      (wm_activity_launch_time, as asb_launch_probe.sh does) and keeps the medians of the last
 *      200 launches, split warm / cold (a process start for the app within 15 s before it).
 *
 * Stage 3 turns these into guards; the C API is asb_mt_warm_pct(), asb_mt_jank_pct_x10(),
 * asb_mt_exit_lowmem(), asb_mt_switch_med_ms(); the shell one is `asb_multitask.sh status`. */
#ifndef ASB_MULTITASK_H
#define ASB_MULTITASK_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef ASB_MT_FILE
#define ASB_MT_FILE        "/data/adb/asb/smart_multitask.bin"
#endif
#ifndef ASB_MT_SCAN_FILE
#define ASB_MT_SCAN_FILE   "/data/adb/asb/multitask_scan.txt"
#endif
#ifndef ASB_MT_GFX_FILE
#define ASB_MT_GFX_FILE    "/dev/.asb/mt_gfx.txt"
#endif
#ifndef ASB_MT_PROC
#define ASB_MT_PROC        "/proc"
#endif
#ifndef ASB_MT_TOPAPP_A
#define ASB_MT_TOPAPP_A    "/dev/cpuset/top-app/cgroup.procs"
#endif
#ifndef ASB_MT_TOPAPP_B
#define ASB_MT_TOPAPP_B    "/dev/cpuctl/top-app/cgroup.procs"
#endif
#define ASB_MT_MAGIC       0x41534d31u   /* "ASM1" */
#define ASB_MT_APPS        48
#define ASB_MT_COLD_S      45            /* a main process younger than this at the switch = cold */
#define ASB_MT_JANK_GAP_S  600
#define ASB_MT_JANK_WIN_MS 2000L
#define ASB_MT_JANK_TO_MS  15000L
#define ASB_MT_SCAN_GAP_S  (6L * 3600)
#define ASB_MT_SCAN_OFF_S  120

static const long g_mt_away_s[3] = { 1800L, 4L * 3600, 24L * 3600 };

typedef struct { uint64_t hash; uint32_t last_front; } asb_mt_app_t;
typedef struct {
    uint32_t magic, size;
    asb_mt_app_t app[ASB_MT_APPS];
    uint32_t ret[3], warm[3], cold[3], unknown[3];   /* returns after >30 min, >4 h, >24 h away */
    uint32_t jank_n, jank_win_ms_sum;                /* sampled post-switch windows */
    uint64_t jank_frames, jank_janky;
    uint32_t scan_asked;                             /* wall time the screen-off pass was last asked for */
    uint32_t pad;
} asb_mt_store_t;

static asb_mt_store_t g_mt;
static int  g_mt_loaded = 0, g_mt_dirty = 0;
static long g_mt_saved_ts = 0;
static uint64_t g_mt_front = 0;                    /* the app in front, as last seen */
/* (c) the post-switch probe: 0 idle, 1 first read asked, 2 waiting the window, 3 second read asked */
static int  g_mt_js = 0;
static char g_mt_jpkg[64];
static long long g_mt_jt_ms = 0, g_mt_ja_ms = 0;
/* Smart V8 (U5): each post-return sample also goes to the jank diagnosis (asb_recipe.h). */
static void (*g_mt_jank_cb)(const char *pkg, long df, long dj) = NULL;
static long g_mt_jask_wall = 0, g_mt_jlast_wall = 0, g_mt_jgfx_seen = 0;
static long g_mt_jfr = -1, g_mt_jjk = -1;
static unsigned long g_mt_jprobes = 0, g_mt_jdropped = 0;
/* (b)/(d) from the screen-off pass */
static long g_mt_scan_mtime = 0;
/* lowmem, system, user, crash, self, scans, cached, freezer */
static long g_mt_exit[8] = { -1, -1, -1, -1, -1, -1, -1, -1 };
static long g_mt_sw[6] = { -1, -1, -1, -1, -1, -1 };     /* n, med, warm n, warm med, cold n, cold med */
static long g_mt_scan_at = 0;
static long g_mt_off_since = 0;
/* Smart V8 stage 3 (T2): every switch into an app seen before, at least a minute away - the
 * working set counts how often the user comes back. cls: 1 warm, 0 cold, -1 not classified
 * (under 30 min away, or no process found). */
static void (*g_mt_return_cb)(uint64_t h, const char *pkg, long away_s, int cls, long wall) = NULL;
/* wired by the governor: spawn the runtime script with these arguments (budgeted); tests mock */
static void (*g_mt_ask)(const char *args) = NULL;
/* the age in seconds of the app's main process, -1 not found; tests mock */
static long (*g_mt_age_fn)(const char *pkg) = NULL;

static void asb_mt_load(void) {
    if (g_mt_loaded) return;
    g_mt_loaded = 1;
    static asb_mt_store_t s;
    FILE *f = fopen(ASB_MT_FILE, "rb");
    if (f && fread(&s, sizeof(s), 1, f) == 1 && s.magic == ASB_MT_MAGIC && s.size == sizeof(s)) g_mt = s;
    else { memset(&g_mt, 0, sizeof(g_mt)); g_mt.magic = ASB_MT_MAGIC; g_mt.size = sizeof(g_mt); }
    if (f) fclose(f);
}

static void asb_mt_save(long wall, int force) {
    if (!g_mt_loaded || !g_mt_dirty) return;
    if (!force && g_mt_saved_ts && wall - g_mt_saved_ts < 3600 && wall >= g_mt_saved_ts) return;
    char tmp[200];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_MT_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return;
    int ok = fwrite(&g_mt, sizeof(g_mt), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (ok && rename(tmp, ASB_MT_FILE) == 0) { g_mt_dirty = 0; g_mt_saved_ts = wall; }
    else remove(tmp);
}

static int asb_mt_small(const char *path, char *buf, size_t cap) {
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    size_t n = fread(buf, 1, cap - 1, f);
    fclose(f);
    buf[n] = 0;
    return (int)n;
}

/* The age of the app's main process: the top-app pid whose cmdline is exactly the package. */
static long asb_mt_age_impl(const char *pkg) {
    if (!pkg || !*pkg) return -1;
    char pids[2048];
    int n = asb_mt_small(ASB_MT_TOPAPP_A, pids, sizeof(pids));
    if (n <= 0) n = asb_mt_small(ASB_MT_TOPAPP_B, pids, sizeof(pids));
    if (n <= 0) return -1;
    char up[64];
    if (asb_mt_small(ASB_MT_PROC "/uptime", up, sizeof(up)) <= 0) return -1;
    double upt = atof(up);
    long hz = sysconf(_SC_CLK_TCK);
    if (hz <= 0) hz = 100;
    char *cur = pids;
    while (*cur) {
        char *end = NULL;
        long pid = strtol(cur, &end, 10);
        if (end == cur) { cur++; continue; }
        cur = end;
        if (pid <= 1) continue;
        char path[96], buf[512];
        snprintf(path, sizeof(path), ASB_MT_PROC "/%ld/cmdline", pid);
        if (asb_mt_small(path, buf, sizeof(buf)) <= 0 || strcmp(buf, pkg) != 0) continue;
        snprintf(path, sizeof(path), ASB_MT_PROC "/%ld/stat", pid);
        if (asb_mt_small(path, buf, sizeof(buf)) <= 0) continue;
        char *rp = strrchr(buf, ')');
        if (!rp) continue;
        /* after ") " come state (field 3) ... starttime is field 22 */
        char *p = rp + 2;
        int field = 3;
        while (*p && field < 22) { if (*p == ' ') field++; p++; }
        if (field != 22) continue;
        double st = strtod(p, NULL) / (double)hz;
        long age = (long)(upt - st);
        return age < 0 ? 0 : age;
    }
    return -1;
}

static asb_mt_app_t *asb_mt_app(uint64_t h, int create) {
    int lru = -1;
    for (int i = 0; i < ASB_MT_APPS; i++) {
        if (g_mt.app[i].hash == h) return &g_mt.app[i];
        if (lru < 0 || g_mt.app[i].last_front < g_mt.app[lru].last_front) lru = i;
    }
    if (!create || lru < 0) return NULL;
    g_mt.app[lru].hash = h;
    g_mt.app[lru].last_front = 0;
    return &g_mt.app[lru];
}

/* One tick with an app in front (SystemUI / launchers / keyboards filtered by the caller).
 * Returns 1 when this tick saw the app come back after at least 30 min away. */
static int asb_mt_front(uint64_t h, const char *pkg, long wall) {
    if (!h || wall <= 0) return 0;
    asb_mt_load();
    int ret = 0;
    asb_mt_app_t *a = asb_mt_app(h, 1);
    if (h != g_mt_front) {
        long away = (a && a->last_front > 0 && wall >= (long)a->last_front) ? wall - (long)a->last_front : -1;
        int rcls = -1;
        if (away >= g_mt_away_s[0]) {
            long age = (g_mt_age_fn ? g_mt_age_fn : asb_mt_age_impl)(pkg);
            rcls = age < 0 ? -1 : (age <= ASB_MT_COLD_S ? 0 : 1);
            for (int b = 0; b < 3; b++) {
                if (away < g_mt_away_s[b]) break;
                g_mt.ret[b]++;
                if (age < 0) g_mt.unknown[b]++;
                else if (age <= ASB_MT_COLD_S) g_mt.cold[b]++;
                else g_mt.warm[b]++;
            }
            ret = 1;
        }
        if (g_mt_return_cb && away >= 60) g_mt_return_cb(h, pkg, away, rcls, wall);
        /* (c) sample the first seconds after a switch into an app seen before */
        if (a && a->last_front > 0 && g_mt_js == 0 && g_mt_ask && pkg && *pkg &&
            (g_mt_jlast_wall == 0 || wall - g_mt_jlast_wall >= ASB_MT_JANK_GAP_S || wall < g_mt_jlast_wall)) {
            int ok = 1;
            for (const char *c = pkg; *c && ok; c++)
                ok = (*c >= 'a' && *c <= 'z') || (*c >= 'A' && *c <= 'Z') || (*c >= '0' && *c <= '9') || *c == '.' || *c == '_';
            if (ok && strlen(pkg) < sizeof(g_mt_jpkg)) {
                char args[96];
                snprintf(g_mt_jpkg, sizeof(g_mt_jpkg), "%s", pkg);
                snprintf(args, sizeof(args), "gfx %s", pkg);
                g_mt_jlast_wall = wall;
                g_mt_jask_wall = wall;
                g_mt_js = 1;
                g_mt_jfr = g_mt_jjk = -1;
                g_mt_jprobes++;
                g_mt_ask(args);
            }
        }
        g_mt_front = h;
    }
    if (a) a->last_front = (uint32_t)wall;
    g_mt_dirty = 1;
    return ret;
}

/* "package frames janky" of the post-switch probe file. */
static int asb_mt_gfx_read(const char *pkg, long *fr, long *jk) {
    char buf[1024];
    if (asb_mt_small(ASB_MT_GFX_FILE, buf, sizeof(buf)) <= 0) return -1;
    size_t pl = strlen(pkg);
    for (char *l = buf; l && *l; ) {
        char *nl = strchr(l, '\n');
        if (nl) *nl = 0;
        if (strncmp(l, pkg, pl) == 0 && l[pl] == ' ' && sscanf(l + pl + 1, "%ld %ld", fr, jk) == 2 && *fr >= 0 && *jk >= 0)
            return 0;
        l = nl ? nl + 1 : NULL;
    }
    return -1;
}

/* Every tick: drive the post-switch probe and pick up a finished screen-off pass. */
static void asb_mt_tick(int screen_on, const char *front_pkg, long wall, long long now_ms) {
    asb_mt_load();
    if (!screen_on) g_mt_front = 0;   /* the first app after a wake is an entry (away = the screen-off) */
    if (g_mt_js) {
        int same = screen_on && front_pkg && !strcmp(front_pkg, g_mt_jpkg);
        if (g_mt_js == 1 && !g_mt_jt_ms) g_mt_jt_ms = now_ms > 0 ? now_ms : 1;
        struct stat st;
        int fresh = stat(ASB_MT_GFX_FILE, &st) == 0 && (long)st.st_mtime >= g_mt_jask_wall &&
                    (long)st.st_mtime != g_mt_jgfx_seen;
        if (!same || now_ms - (g_mt_js == 2 ? g_mt_ja_ms : g_mt_jt_ms) > ASB_MT_JANK_TO_MS) {
            g_mt_jdropped++;
            g_mt_js = 0; g_mt_jt_ms = 0;
        } else if (g_mt_js == 1) {
            long fr, jk;
            if (fresh && asb_mt_gfx_read(g_mt_jpkg, &fr, &jk) == 0) {
                g_mt_jgfx_seen = (long)st.st_mtime;
                g_mt_jfr = fr; g_mt_jjk = jk; g_mt_ja_ms = now_ms; g_mt_js = 2;
            }
        } else if (g_mt_js == 2) {
            if (now_ms - g_mt_ja_ms >= ASB_MT_JANK_WIN_MS && g_mt_ask) {
                char args[96];
                snprintf(args, sizeof(args), "gfx %s", g_mt_jpkg);
                g_mt_jask_wall = wall;
                g_mt_jt_ms = now_ms;
                g_mt_js = 3;
                g_mt_jprobes++;
                g_mt_ask(args);
            }
        } else if (g_mt_js == 3) {
            long fr, jk;
            if (fresh && asb_mt_gfx_read(g_mt_jpkg, &fr, &jk) == 0) {
                g_mt_jgfx_seen = (long)st.st_mtime;
                long df = fr - g_mt_jfr, dj = jk - g_mt_jjk;
                if (df >= 1 && df <= 2000 && dj >= 0 && dj <= df) {
                    if (g_mt_jank_cb) g_mt_jank_cb(g_mt_jpkg, df, dj);   /* Smart V8 (U5): the wake-path cause */
                    g_mt.jank_n++;
                    g_mt.jank_frames += (uint64_t)df;
                    g_mt.jank_janky += (uint64_t)dj;
                    long win = (long)(now_ms - g_mt_ja_ms);
                    g_mt.jank_win_ms_sum += (uint32_t)(win > 0 && win < 60000 ? win : 0);
                    g_mt_dirty = 1;
                } else {
                    g_mt_jdropped++;
                }
                g_mt_js = 0; g_mt_jt_ms = 0;
            }
        }
    }
    /* (b)/(d): two minutes into a screen-off, at most every six hours (persisted). */
    if (screen_on) g_mt_off_since = 0;
    else if (!g_mt_off_since) g_mt_off_since = wall;
    if (!screen_on && g_mt_ask && g_mt_off_since && wall - g_mt_off_since >= ASB_MT_SCAN_OFF_S &&
        (g_mt.scan_asked == 0 || wall - (long)g_mt.scan_asked >= ASB_MT_SCAN_GAP_S || wall < (long)g_mt.scan_asked)) {
        g_mt.scan_asked = (uint32_t)wall;
        g_mt_dirty = 1;
        g_mt_ask("scan");
        asb_mt_save(wall, 1);
    }
    struct stat ss;
    if (stat(ASB_MT_SCAN_FILE, &ss) == 0 && (long)ss.st_mtime != g_mt_scan_mtime) {
        g_mt_scan_mtime = (long)ss.st_mtime;
        FILE *f = fopen(ASB_MT_SCAN_FILE, "r");
        if (f) {
            static const char *const ek[8] = { "exit_lowmem", "exit_system", "exit_user", "exit_crash", "exit_self", "exit_scans",
                                               "exit_cached", "exit_freezer" };
            static const char *const sk[6] = { "switch_n", "switch_med_ms", "switch_warm_n", "switch_warm_med_ms", "switch_cold_n", "switch_cold_med_ms" };
            char line[160];
            /* A file from before the cached and freezer classes has neither key: they read
             * "not known" until the next pass, not the last file's numbers. */
            g_mt_exit[6] = g_mt_exit[7] = -1;
            while (fgets(line, sizeof(line), f)) {
                char *eq = strchr(line, '=');
                if (!eq) continue;
                *eq = 0;
                long v = strtol(eq + 1, NULL, 10);
                if (v < 0) v = -1;
                for (int i = 0; i < 8; i++)
                    if (!strcmp(line, ek[i])) g_mt_exit[i] = v;
                for (int i = 0; i < 6; i++)
                    if (!strcmp(line, sk[i])) g_mt_sw[i] = v;
                if (!strcmp(line, "scan_at")) g_mt_scan_at = v;
            }
            fclose(f);
        }
    }
    asb_mt_save(wall, 0);
}

/* ---- the API for the stage-3 guards ---- */
/* Warm share of the returns after 30 min (b=0), 4 h (1), 24 h (2): percent, -1 = none classified. */
__attribute__((unused))
static int asb_mt_warm_pct(int b) {
    if (b < 0 || b > 2) return -1;
    uint32_t k = g_mt.warm[b] + g_mt.cold[b];
    return k ? (int)(100.0 * g_mt.warm[b] / k + 0.5) : -1;
}
/* Janky share of the sampled post-switch windows, x10 (tenths of a percent), -1 = none. */
static int asb_mt_jank_pct_x10(void) {
    return g_mt.jank_frames ? (int)(1000.0 * (double)g_mt.jank_janky / (double)g_mt.jank_frames + 0.5) : -1;
}
/* Low-memory exits counted by the screen-off passes, -1 = never read. */
__attribute__((unused))
static long asb_mt_exit_lowmem(void) { return g_mt_exit[0]; }
/* Median switch time in ms: cls 0 all, 1 warm, 2 cold; -1 = not known. */
__attribute__((unused))
static long asb_mt_switch_med_ms(int cls) {
    return (cls >= 0 && cls <= 2) ? g_mt_sw[cls * 2 + 1] : -1;
}

static void asb_mt_state(FILE *f) {
    static const char *const bn[3] = { "30m", "4h", "24h" };
    for (int b = 0; b < 3; b++) {
        uint32_t k = g_mt.warm[b] + g_mt.cold[b];
        fprintf(f, "mt_ret_%s=%u\nmt_warm_%s=%u\nmt_cold_%s=%u\nmt_unknown_%s=%u\nmt_warm_pct_%s=%d\n",
                bn[b], g_mt.ret[b], bn[b], g_mt.warm[b], bn[b], g_mt.cold[b], bn[b], g_mt.unknown[b],
                bn[b], k ? (int)(100.0 * g_mt.warm[b] / k + 0.5) : -1);
    }
    fprintf(f, "mt_jank_samples=%u\nmt_jank_frames=%llu\nmt_jank_janky=%llu\nmt_jank_pct_x10=%d\nmt_jank_win_ms=%d\n"
               "mt_jank_probes=%lu\nmt_jank_dropped=%lu\n",
            g_mt.jank_n, (unsigned long long)g_mt.jank_frames, (unsigned long long)g_mt.jank_janky,
            asb_mt_jank_pct_x10(), g_mt.jank_n ? (int)(g_mt.jank_win_ms_sum / g_mt.jank_n) : -1,
            g_mt_jprobes, g_mt_jdropped);
    fprintf(f, "mt_exit_lowmem=%ld\nmt_exit_system=%ld\nmt_exit_user=%ld\nmt_exit_crash=%ld\nmt_exit_self=%ld\nmt_exit_scans=%ld\n"
               "mt_exit_cached=%ld\nmt_exit_freezer=%ld\n",
            g_mt_exit[0], g_mt_exit[1], g_mt_exit[2], g_mt_exit[3], g_mt_exit[4], g_mt_exit[5], g_mt_exit[6], g_mt_exit[7]);
    fprintf(f, "mt_switch_n=%ld\nmt_switch_med_ms=%ld\nmt_switch_warm_n=%ld\nmt_switch_warm_med_ms=%ld\n"
               "mt_switch_cold_n=%ld\nmt_switch_cold_med_ms=%ld\nmt_scan_at=%ld\n",
            g_mt_sw[0], g_mt_sw[1], g_mt_sw[2], g_mt_sw[3], g_mt_sw[4], g_mt_sw[5], g_mt_scan_at);
}

#endif
