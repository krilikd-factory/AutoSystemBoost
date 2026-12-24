/* Smart V8 stage 6 (T6, T7, T10): the kernel's night recompression, the cached-process limit by
 * RAM size and the warm start by prediction. Smart chooses and judges; the owners act.
 *
 *  - T6 NIGHT ZRAM RECOMPRESSION. On a kernel whose zram has a secondary (denser) algorithm set up
 *    at boot (recomp_algorithm lists "#1: ... [algo]"; the algorithm cannot be set once zram is
 *    initialised, so it is only probed) with the recompress and idle nodes, the cold pages can be
 *    recompressed at night: the pages are marked idle 30 minutes into the learned sleep window and
 *    two hours later those still idle - the cold ones - are recompressed with the denser algorithm,
 *    bounded by max_pages, on the charger or with the screen off, once a night, ending 45 minutes
 *    before the learned wake. The owner is runtime/asb_zram_recomp.sh (the desk runs it in its
 *    five-minute pass inside the window; mm_stat before and after give the KiB it saved). Owner's
 *    decision: the KRILIKD kernel only (/sys/kernel/krilikd/caps); on any other kernel, or without
 *    the nodes, the lever is hidden (G7). Desk class "zram" (smart_zram_recomp): report, then ask.
 *  - T7 CACHED PROCESSES BY RAM. Android keeps a fixed number of cached processes (32 by
 *    default). By the RAM size Smart chooses a higher limit - 48 on 12 GB phones, 64 on 16 GB and
 *    more; at 8 GB and under the default fits and nothing is proposed. The owner,
 *    runtime/asb_cached_procs.sh, writes it with `cmd device_config put activity_manager
 *    max_cached_processes`, keeps the original value, reads it back, and the desk checks on every
 *    pass that it holds: overridden twice (ColorOS may reset it) the original goes back, the lever
 *    is hidden and asbdiag says "does not hold". Desk class "cached" (smart_cached_procs): report,
 *    then ask.
 *  - T10 WARM START BY PREDICTION. On the screen coming on or the charger being plugged in, the
 *    trusted next-app prediction (U3, asb_nextapp.h; nothing before its shadow period proved it)
 *    gives up to three apps; their package files are read into the file cache by the morning
 *    prefetch's own routine (runtime/asb_morning_prefetch.sh apps a:b:c). Never a process start.
 *    At most every 20 minutes, an app at most once an hour, never the app in front, never hot or on
 *    a low battery. Measured by the per-app cold-start median already recorded
 *    (/data/adb/asb/zygisk_aot_launch): cold starts within 30 minutes after a prefetch against the
 *    same apps' other cold starts (asb_morning_prefetch.sh effect). Desk class "warm"
 *    (smart_warm_start): report for 14 days, then autopilot.
 * Guards (G3, asb_guard.h): zram and cached are memory levers (warm returns, jank right after a
 * switch); warm is a lift (launch time: the cold starts after a prefetch may not be 15 % slower).
 * A breach writes "guard|<class>|<target>|<guard>" to the summary; the desk rolls the grant back
 * and holds it 14 days. Depends on asb_memory.h and asb_nextapp.h being included first. */
#ifndef ASB_MEMNIGHT_H
#define ASB_MEMNIGHT_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/stat.h>
#include "asb_guard.h"

#ifndef ASB_MN_FILE
#define ASB_MN_FILE "/data/adb/asb/smart_memnight.bin"
#endif
#ifndef ASB_MN_DESK
#define ASB_MN_DESK "/data/adb/asb/smart_auth/granted"
#endif
#ifndef ASB_MN_ZRAM
#define ASB_MN_ZRAM "/sys/block/zram0"
#endif
#ifndef ASB_MN_EFFECT
#define ASB_MN_EFFECT "/dev/.asb/smart_warm_effect.txt"
#endif
#define ASB_MN_MAGIC       0x4e4d5341u   /* "ASMN" */
#define ASB_MN_VERSION     1u
#define ASB_MN_PROBE_S     21600
#define ASB_MN_READ_S      60
#define ASB_MN_JUDGE_S     300
#define ASB_MN_SAVE_S      1800
#define ASB_MN_HOLD_S      (14L * 86400)
#define ASB_WARM_GAP_S     1200
#define ASB_WARM_APP_S     3600
#define ASB_WARM_MIN_N     5
#define ASB_WARM_RECENT    8
#define ASB_WARM_EFFECT_S  300

enum { MNL_ZRAM = 0, MNL_CACHED, MNL_WARM, MNL_N };
static const char *const g_mn_names[MNL_N] = { "zram", "cached", "warm" };
static const char *const g_mn_targets[MNL_N] = { "night", "procs", "apps" };

typedef struct {
    uint32_t grant_ts, guard_ts;
    int32_t  guard;               /* the G3 guard that fired, -1 none */
    uint32_t pad;
    asb_mem_cnt_t at;             /* T1 counters when the grant began (memory class) */
} asb_mn_lever_t;

typedef struct {
    uint32_t magic, version, size, pad;
    asb_mn_lever_t lv[MNL_N];
    uint32_t warm_runs, warm_would, warm_apps, warm_last_ts, warm_failed, pad2;
    uint64_t warm_hash[ASB_WARM_RECENT];
    uint32_t warm_ts[ASB_WARM_RECENT];
    char     warm_last[160];
} asb_mn_store_t;

typedef struct {
    int      cfg_zram, cfg_cached, cfg_warm;
    int      smart, screen_on, charging, thermal, lowbat;
    uint64_t front_hash;
    long     wall;
} asb_mn_in_t;

static asb_mn_store_t g_mn;
static int  g_mn_loaded = 0, g_mn_dirty = 0, g_mn_sum_dirty = 1;
static long g_mn_saved_ts = 0, g_mn_probe_ts = 0, g_mn_read_ts = 0, g_mn_judge_ts = 0, g_mn_eff_ts = 0;
static long g_mn_desk_sig = -1, g_mn_eff_sig = -1;
static int  g_mn_g3[MNL_N] = { -1, -1, -1 };
static int  g_mn_granted[MNL_N];
static int  g_mn_cfg[MNL_N] = { 2, 2, 3 };
static int  g_mn_zram_sup = -1;          /* -1 not probed, 0 hidden, 1 supported */
static const char *g_mn_zram_why = "not_probed";
static char g_mn_zram_algo[24] = "-";
static int  g_mn_cached_choice = 0;
static char g_mn_cached_why[32] = "ram_unknown";
static long g_mn_ram_kb = -1;
static int  g_mn_prev_screen = -1, g_mn_prev_chg = -1;
static int  g_mn_eff_after_n = -1, g_mn_eff_after_ms = -1, g_mn_eff_other_n = -1, g_mn_eff_other_ms = -1;
static char g_mn_eff_verdict[32] = "needs_launch_data";
static char g_mn_event[200];
static int  g_mn_event_new = 0;
/* the governor's hook: start the prefetch owner (returns 1 when started) */
static int (*g_mn_run_fn)(const char *args, long wall) = NULL;

/* ---- the store -------------------------------------------------------------------------------- */
static void asb_mn_init(void) {
    memset(&g_mn, 0, sizeof(g_mn));
    g_mn.magic = ASB_MN_MAGIC; g_mn.version = ASB_MN_VERSION; g_mn.size = (uint32_t)sizeof(g_mn);
    for (int i = 0; i < MNL_N; i++) g_mn.lv[i].guard = -1;
    snprintf(g_mn.warm_last, sizeof(g_mn.warm_last), "-");
}
static void asb_mn_zram_probe(void);
static void asb_mn_cached_choose(void);
static int asb_mn_load(void) {
    if (g_mn_loaded) return 0;
    g_mn_loaded = 1;
    int rc = 1;
    FILE *f = fopen(ASB_MN_FILE, "rb");
    if (f) {
        static asb_mn_store_t t;
        if (fread(&t, 1, sizeof(t), f) == sizeof(t) && t.magic == ASB_MN_MAGIC && t.version == ASB_MN_VERSION && t.size == sizeof(t)) {
            g_mn = t;
            g_mn.warm_last[sizeof(g_mn.warm_last) - 1] = 0;
            rc = 0;
        } else rc = 2;
        fclose(f);
    }
    if (rc) { asb_mn_init(); g_mn_dirty = 1; }
    /* test14: a warm-return guard held from before the guard learned the scatter of a few returns
     * (asb_guard.h) is let go once; `pad` is the store's own note that it was done */
    if (g_mn.pad < 1) {
        for (int i = MNL_ZRAM; i <= MNL_CACHED; i++) if (g_mn.lv[i].guard == G3_WARM_RETURN) { g_mn.lv[i].guard = -1; g_mn.lv[i].guard_ts = 0; }
        g_mn.pad = 1; g_mn_dirty = 1;
    }
    g_mn_g3[MNL_ZRAM] = asb_g3_lever("zram_recomp", G3C_MEMORY);
    g_mn_g3[MNL_CACHED] = asb_g3_lever("cached_procs", G3C_MEMORY);
    g_mn_g3[MNL_WARM] = asb_g3_lever("warm_start", G3C_LIFT);
    asb_mn_zram_probe();
    asb_mn_cached_choose();
    return rc;
}
static int asb_mn_save(long wall, int force) {
    if (!g_mn_loaded) return -1;
    if (!force && (!g_mn_dirty || (g_mn_saved_ts && wall - g_mn_saved_ts < ASB_MN_SAVE_S && wall >= g_mn_saved_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_MN_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_mn, sizeof(g_mn), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_MN_FILE) != 0) { remove(tmp); return -1; }
    g_mn_dirty = 0; g_mn_saved_ts = wall;
    return 0;
}

/* ---- T6: the probe (G7) ----------------------------------------------------------------------- */
static void asb_mn_zram_probe(void) {
    int was = g_mn_zram_sup;
    g_mn_zram_sup = 0;
    snprintf(g_mn_zram_algo, sizeof(g_mn_zram_algo), "-");
    char p[256], line[256];
    if (access(ASB_MEM_KRILIKD, F_OK) != 0) g_mn_zram_why = "stock_kernel";
    else {
        snprintf(p, sizeof(p), "%s/recomp_algorithm", ASB_MN_ZRAM);
        FILE *f = fopen(p, "r");
        if (!f) g_mn_zram_why = "no_recomp_node";
        else {
            while (fgets(line, sizeof(line), f)) {
                char *h = strchr(line, '#'), *a = strchr(line, '['), *b = a ? strchr(a, ']') : NULL;
                if (!h || !a || !b || b - a < 2 || b - a > (long)sizeof(g_mn_zram_algo)) continue;
                memcpy(g_mn_zram_algo, a + 1, (size_t)(b - a - 1));
                g_mn_zram_algo[b - a - 1] = 0;
                break;
            }
            fclose(f);
            int bad = 0;
            for (char *c = g_mn_zram_algo; *c; c++) if (!((*c >= 'a' && *c <= 'z') || (*c >= '0' && *c <= '9') || *c == '-' || *c == '_')) bad = 1;
            if (bad || !strcmp(g_mn_zram_algo, "-")) { g_mn_zram_why = "no_secondary_algorithm"; snprintf(g_mn_zram_algo, sizeof(g_mn_zram_algo), "-"); }
            else {
                char q[256];
                snprintf(p, sizeof(p), "%s/recompress", ASB_MN_ZRAM);
                snprintf(q, sizeof(q), "%s/idle", ASB_MN_ZRAM);
                if (access(p, W_OK) != 0 || access(q, W_OK) != 0) g_mn_zram_why = "no_recompress_or_idle_node";
                else { g_mn_zram_sup = 1; g_mn_zram_why = "ok"; }
            }
        }
    }
    if (was != g_mn_zram_sup) g_mn_sum_dirty = 1;
}

/* ---- T7: the limit for this RAM size ---------------------------------------------------------- */
static void asb_mn_cached_choose(void) {
    long kb = asb_mem_total_kb();
    g_mn_ram_kb = kb;
    int c = 0;
    if (kb <= 0) snprintf(g_mn_cached_why, sizeof(g_mn_cached_why), "ram_unknown");
    else {
        double gib = (double)kb / (1024.0 * 1024.0);
        if (gib < 5.0) snprintf(g_mn_cached_why, sizeof(g_mn_cached_why), "ram_under_6gb");
        else if (gib < 9.0) snprintf(g_mn_cached_why, sizeof(g_mn_cached_why), "default_fits_ram_%dgib", (int)(gib + 0.5));
        else { c = gib < 13.0 ? 48 : 64; snprintf(g_mn_cached_why, sizeof(g_mn_cached_why), "ram_%dgib", (int)(gib + 0.5)); }
    }
    if (c != g_mn_cached_choice) { g_mn_cached_choice = c; g_mn_sum_dirty = 1; }
}

/* ---- the desk's grants: "zram|night|...", "cached|procs|...", "warm|apps|..." -------------- */
static void asb_mn_read_desk(long wall) {
    if (g_mn_read_ts && wall - g_mn_read_ts < ASB_MN_READ_S && wall >= g_mn_read_ts) return;
    g_mn_read_ts = wall;
    struct stat st;
    long sig = stat(ASB_MN_DESK, &st) == 0 ? (long)st.st_mtime * 131L + (long)st.st_size : 0;
    if (sig == g_mn_desk_sig) return;
    g_mn_desk_sig = sig;
    int got[MNL_N] = { 0, 0, 0 };
    FILE *f = fopen(ASB_MN_DESK, "r");
    if (f) {
        char line[256], want[40];
        while (fgets(line, sizeof(line), f))
            for (int i = 0; i < MNL_N; i++) {
                snprintf(want, sizeof(want), "%s|%s|", g_mn_names[i], g_mn_targets[i]);
                if (!strncmp(line, want, strlen(want))) got[i] = 1;
            }
        fclose(f);
    }
    for (int i = 0; i < MNL_N; i++) {
        if (got[i] == g_mn_granted[i]) continue;
        g_mn_granted[i] = got[i];
        asb_mn_lever_t *l = &g_mn.lv[i];
        if (got[i]) { l->grant_ts = (uint32_t)wall; l->at = asb_mem_cnt_now(0); }
        else l->grant_ts = 0;
        g_mn_dirty = 1; g_mn_sum_dirty = 1;
    }
}

static void asb_mn_guard(int i, int g, long wall) {
    asb_mn_lever_t *l = &g_mn.lv[i];
    l->guard = g; l->guard_ts = (uint32_t)wall;
    g_mn_dirty = 1; g_mn_sum_dirty = 1;
    snprintf(g_mn_event, sizeof(g_mn_event), "smart %s: guard %s fired - the desk puts it back and holds it 14 days",
             g_mn_names[i], g >= 0 && g < G3_N ? g_g3_names[g] : "?");
    g_mn_event_new = 1;
}
static int asb_mn_guarded(int i, long wall) {
    asb_mn_lever_t *l = &g_mn.lv[i];
    if (l->guard < 0) return 0;
    if (wall - (long)l->guard_ts >= ASB_MN_HOLD_S || wall < (long)l->guard_ts) { l->guard = -1; g_mn_dirty = 1; g_mn_sum_dirty = 1; return 0; }
    return 1;
}

/* ---- T10: the measured effect (asb_morning_prefetch.sh effect) -------------------------------- */
static int asb_mn_kv(const char *line, const char *key) {
    char k[40];
    snprintf(k, sizeof(k), "|%s=", key);
    const char *p = strstr(line, k);
    if (!p) return -1;
    p += strlen(k);
    if (*p < '0' || *p > '9') return -1;
    return atoi(p);
}
static void asb_mn_effect_read(long wall) {
    if (g_mn_eff_ts && wall - g_mn_eff_ts < ASB_WARM_EFFECT_S && wall >= g_mn_eff_ts) return;
    g_mn_eff_ts = wall;
    struct stat st;
    long sig = stat(ASB_MN_EFFECT, &st) == 0 ? (long)st.st_mtime * 131L + (long)st.st_size : 0;
    if (sig == g_mn_eff_sig) return;
    g_mn_eff_sig = sig;
    FILE *f = fopen(ASB_MN_EFFECT, "r");
    if (!f) return;
    char line[512];
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "effect|", 7) != 0) continue;
        g_mn_eff_after_n = asb_mn_kv(line, "after_n"); g_mn_eff_after_ms = asb_mn_kv(line, "after_ms");
        g_mn_eff_other_n = asb_mn_kv(line, "other_n"); g_mn_eff_other_ms = asb_mn_kv(line, "other_ms");
        const char *v = strstr(line, "|verdict=");
        if (v) {
            v += 9;
            size_t n = strcspn(v, "|\r\n");
            if (n >= sizeof(g_mn_eff_verdict)) n = sizeof(g_mn_eff_verdict) - 1;
            memcpy(g_mn_eff_verdict, v, n); g_mn_eff_verdict[n] = 0;
        }
        g_mn_sum_dirty = 1;
        /* the guard: once granted and both sides have five cold starts */
        if (g_mn_granted[MNL_WARM] && !asb_mn_guarded(MNL_WARM, wall) && g_mn_g3[MNL_WARM] >= 0 &&
            g_mn_eff_after_n >= ASB_WARM_MIN_N && g_mn_eff_other_n >= ASB_WARM_MIN_N && g_mn_eff_after_ms > 0 && g_mn_eff_other_ms > 0) {
            asb_g3_read_t b, n;
            asb_g3_unknown(&b); asb_g3_unknown(&n);
            b.launch_ms = g_mn_eff_other_ms; n.launch_ms = g_mn_eff_after_ms;
            int g = asb_g3_judge(g_mn_g3[MNL_WARM], &b, &b, &n, wall);
            if (g >= 0) asb_mn_guard(MNL_WARM, g, wall);
        }
        break;
    }
    fclose(f);
}

/* ---- T10: the trigger ------------------------------------------------------------------------- */
static void asb_mn_warm_tick(const asb_mn_in_t *in) {
    long wall = in->wall;
    int edge = (in->screen_on && g_mn_prev_screen == 0) || (in->charging && g_mn_prev_chg == 0);
    g_mn_prev_screen = in->screen_on; g_mn_prev_chg = in->charging;
    if (!edge || in->cfg_warm <= 0 || !in->smart || in->thermal || in->lowbat || asb_mn_guarded(MNL_WARM, wall)) return;
    if (g_mn.warm_last_ts && wall - (long)g_mn.warm_last_ts < ASB_WARM_GAP_S && wall >= (long)g_mn.warm_last_ts) return;
    uint64_t h[ASB_NX_TOP];
    const char *p[ASB_NX_TOP];
    int n = asb_next_top3(h, p, 1);
    if (n <= 0) return;
    char list[200] = "";
    uint64_t pick[ASB_NX_TOP];
    int k = 0;
    for (int i = 0; i < n; i++) {
        if (!h[i] || h[i] == in->front_hash || !asb_mem_pkg_ok(p[i])) continue;
        int recent = 0;
        for (int j = 0; j < ASB_WARM_RECENT; j++)
            if (g_mn.warm_hash[j] == h[i] && wall - (long)g_mn.warm_ts[j] < ASB_WARM_APP_S && wall >= (long)g_mn.warm_ts[j]) recent = 1;
        if (recent) continue;
        size_t L = strlen(list);
        snprintf(list + L, sizeof(list) - L, "%s%s", k ? ":" : "", p[i]);
        pick[k++] = h[i];
    }
    if (!k) return;
    g_mn.warm_last_ts = (uint32_t)wall;
    g_mn_dirty = 1; g_mn_sum_dirty = 1;
    if (!g_mn_granted[MNL_WARM]) { g_mn.warm_would++; return; }
    char args[240];
    snprintf(args, sizeof(args), "apps %s", list);
    if (!g_mn_run_fn || !g_mn_run_fn(args, wall)) { g_mn.warm_failed++; return; }
    g_mn.warm_runs++; g_mn.warm_apps += (uint32_t)k;
    snprintf(g_mn.warm_last, sizeof(g_mn.warm_last), "%s", list);
    for (int i = 0; i < k; i++) {
        int s = 0;
        for (int j = 1; j < ASB_WARM_RECENT; j++) if (g_mn.warm_ts[j] < g_mn.warm_ts[s]) s = j;
        for (int j = 0; j < ASB_WARM_RECENT; j++) if (g_mn.warm_hash[j] == pick[i]) s = j;
        g_mn.warm_hash[s] = pick[i]; g_mn.warm_ts[s] = (uint32_t)wall;
    }
}

/* ---- the tick ---------------------------------------------------------------------------------- */
static void asb_mn_tick(const asb_mn_in_t *in) {
    if (!g_mn_loaded || !in) return;
    long wall = in->wall;
    g_mn_cfg[MNL_ZRAM] = in->cfg_zram; g_mn_cfg[MNL_CACHED] = in->cfg_cached; g_mn_cfg[MNL_WARM] = in->cfg_warm;
    if (!g_mn_probe_ts || wall - g_mn_probe_ts >= ASB_MN_PROBE_S || wall < g_mn_probe_ts) {
        g_mn_probe_ts = wall;
        asb_mn_zram_probe();
    }
    asb_mn_read_desk(wall);
    asb_mn_warm_tick(in);
    asb_mn_effect_read(wall);
    /* the memory guards of a granted zram / cached lever: warm returns and post-switch jank since the
     * grant against the T1 counters before it */
    if (!g_mn_judge_ts || wall - g_mn_judge_ts >= ASB_MN_JUDGE_S || wall < g_mn_judge_ts) {
        g_mn_judge_ts = wall;
        for (int i = MNL_ZRAM; i <= MNL_CACHED; i++) {
            if (!g_mn_granted[i] || asb_mn_guarded(i, wall) || g_mn_g3[i] < 0) continue;
            asb_mem_cnt_t now = asb_mem_cnt_now(0);
            asb_g3_read_t b, a, n;
            asb_mem_g3_read(&b, &g_mn.lv[i].at, -1);
            asb_mem_g3_read(&a, &g_mn.lv[i].at, -1);
            asb_mem_g3_read(&n, &now, -1);
            int g = asb_g3_judge(g_mn_g3[i], &b, &a, &n, wall);
            if (g >= 0) asb_mn_guard(i, g, wall);
        }
    }
}

/* ---- what asbdiag, the WebUI and the desk read --------------------------------------------- */
static const char *asb_mn_guard_name(int i) {
    int g = g_mn.lv[i].guard;
    return g >= 0 && g < G3_N ? g_g3_names[g] : "-";
}
static void asb_mn_lines(FILE *f, long wall) {
    int kr = access(ASB_MEM_KRILIKD, F_OK) == 0;
    fprintf(f, "zram|supported=%d|why=%s|algo=%s|kernel=%s|level=%d|granted=%d|guard=%s\n", g_mn_zram_sup > 0, g_mn_zram_why,
            g_mn_zram_algo, kr ? "krilikd" : "stock", g_mn_cfg[MNL_ZRAM], g_mn_granted[MNL_ZRAM], asb_mn_guard_name(MNL_ZRAM));
    fprintf(f, "cached|ram_kb=%ld|choice=%d|why=%s|level=%d|granted=%d|guard=%s\n", g_mn_ram_kb, g_mn_cached_choice, g_mn_cached_why,
            g_mn_cfg[MNL_CACHED], g_mn_granted[MNL_CACHED], asb_mn_guard_name(MNL_CACHED));
    fprintf(f, "warm|level=%d|trusted=%d|runs=%u|would=%u|apps=%u|failed=%u|granted=%d|guard=%s|last_at=%u|last=%s|after_n=%d|after_ms=%d|"
               "other_n=%d|other_ms=%d|verdict=%s\n",
            g_mn_cfg[MNL_WARM], g_nx_loaded && asb_nx_trusted(), g_mn.warm_runs, g_mn.warm_would, g_mn.warm_apps, g_mn.warm_failed,
            g_mn_granted[MNL_WARM], asb_mn_guard_name(MNL_WARM), g_mn.warm_last_ts, g_mn.warm_last[0] ? g_mn.warm_last : "-",
            g_mn_eff_after_n, g_mn_eff_after_ms, g_mn_eff_other_n, g_mn_eff_other_ms, g_mn_eff_verdict);
    if (g_mn_cfg[MNL_ZRAM] > 0 && g_mn_zram_sup > 0) {
        if (asb_mn_guarded(MNL_ZRAM, wall)) fprintf(f, "guard|zram|night|%s\n", asb_mn_guard_name(MNL_ZRAM));
        else fprintf(f, "want|zram|night|recompress|secondary_%s\n", g_mn_zram_algo);
    }
    if (g_mn_cfg[MNL_CACHED] > 0 && g_mn_cached_choice > 0) {
        if (asb_mn_guarded(MNL_CACHED, wall)) fprintf(f, "guard|cached|procs|%s\n", asb_mn_guard_name(MNL_CACHED));
        else fprintf(f, "want|cached|procs|%d|%s\n", g_mn_cached_choice, g_mn_cached_why);
    }
    if (g_mn_cfg[MNL_WARM] > 0) {
        if (asb_mn_guarded(MNL_WARM, wall)) fprintf(f, "guard|warm|apps|%s\n", asb_mn_guard_name(MNL_WARM));
        else if (g_nx_loaded && asb_nx_trusted()) fprintf(f, "want|warm|apps|prefetch|trusted_next_app\n");
    }
}
static void asb_mn_state(FILE *f) {
    fprintf(f, "mn_zram=%s\nmn_zram_algo=%s\nmn_cached_choice=%d\nmn_warm_runs=%u\nmn_warm_would=%u\nmn_warm_verdict=%s\n",
            g_mn_zram_sup > 0 ? "supported" : g_mn_zram_why, g_mn_zram_algo, g_mn_cached_choice, g_mn.warm_runs, g_mn.warm_would,
            g_mn_eff_verdict);
}

#endif
