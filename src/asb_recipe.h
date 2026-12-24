/* Smart V8 stage 2 (U1, U5, A2, R4, R11, G8): situations and recipes.
 *
 * Until V8 Smart decided by the hour: twelve cells (six parts of the day, weekdays and weekends)
 * held one lean each, and the lab and the records added their own settings on top. The field
 * says the hour is the wrong key: a glance and a minute of a feed differ by 21-87 % at the same
 * hour, and of the lab's knobs only the wake lift and the per-app lean ever won. This layer adds
 * the key that matters - what the phone is being used for - without taking the core apart:
 *
 *  - A SITUATION is the kind of use (glance, light, feed/video, heavy, game, camera, call,
 *    navigation, audio with the screen off, sleep, standby by day) x the app in front when it is
 *    one of the eight top apps x the conditions (charging, battery band, Wi-Fi/mobile, thermal
 *    band). It is computed every tick, printed in asbdiag and the state file.
 *  - A RECIPE holds the values of the levers Smart already controls for a situation - the lean,
 *    the wake lift's height and length, the GPU floor, the frame-thread boost, the screen-off
 *    ceilings and memory bus - plus a slot for the refresh rate (a later stage). Each value
 *    carries its provenance: what confirmed it (the lab, the records, the GPU test, the jank
 *    diagnosis, a trusted predictor, the configuration), when, on how much evidence, and whether
 *    it was taken over from the older stores (G8).
 *  - The LOOKUP LADDER is the cells' one: the app's recipe, then its kind of use, then the general
 *    recipe, then safe (the profile's own value, nothing from a recipe). The twelve cells stay -
 *    they ARE the general fallback, and the hour remains a hint for the predictors - but they are
 *    no longer the only key. When no recipe answers, the core decides exactly as before.
 *
 * What acts (every value Smart chooses is written by the lever's existing owner):
 *  - A2: eight apps get their own lean instead of three. The lab keeps its three experiment slots;
 *    a slot whose app is decided hands its verdict to the app's recipe and moves on to the next of
 *    the top eight apps without one. A decided app keeps its lean from the recipe (the FSM bounds
 *    apply it, as for a lab app), and comes back to a lab slot for its 21-day re-check, starting
 *    from the lean it had.
 *  - U5: the janky frame windows of each app are diagnosed by cause instead of one answer (more
 *    CPU): the cores at their ceiling (CPU), the GPU busy (render), memory stalls (PSI), only right
 *    after a wake or a return (wake path), a vendor thermal cap (heat), an LSPosed-hooked app or
 *    jank that more headroom did not fix (the app itself), or unclear. The smoothness check no
 *    longer spends headroom on an app whose jank the diagnosis puts elsewhere, and the frame boost
 *    of an app switch skips an app whose jank is its own.
 *  - R4: a GPU floor per app, only where the diagnosis says "render". Report only first (7 days
 *    and 20 render windows), then by itself: three-minute windows alternate the profile's floor
 *    and ASB_RCP_GPU_FLOOR_PCT; the floor is kept when it cuts the janky share by a quarter and
 *    1.5 points without costing 15 % more power or warming 1.5 C/h faster. Never under a thermal
 *    cap, a veto, the cooldown, a vendor GPU cap or under 20 % battery; the writer applies it
 *    with the rest of the caps; re-checked after 21 days.
 *  - R11: Battery and Balanced take the confirmed glance and lift recipes - the lab's lower wake
 *    lift once it won, and the trusted glance predictor's shorter, lower glance lift - only where
 *    that is below their own value, never exploring under those profiles. The same way Balanced
 *    already replays the screen-off setting Smart won. Report only first (7 days, 50 wakes).
 *  - G8: the recipes are built from what the lab and the records already decided: at the first
 *    start the lab's wins (wake lift, app leans, the bus caps) and the records' verdicts become
 *    ready recipes of their situations, marked "migrated". The older stores are not rewritten -
 *    the measurements stay where they are and every conclusion is recomputed from them at each
 *    start; only what the recipes add (apps that left a lab slot, the diagnosis, the GPU tests,
 *    the report counts) lives in this file.
 *
 * Nothing here claims a saving: what the GPU floor costs is measured per app, and whether the
 * recipes save anything is for the records, the lab and a capture to show. */
#ifndef ASB_RECIPE_H
#define ASB_RECIPE_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#ifndef ASB_RCP_FILE
#define ASB_RCP_FILE        "/data/adb/asb/smart_recipes.bin"
#endif
#ifndef ASB_RCP_SUMMARY
#define ASB_RCP_SUMMARY     "/dev/.asb/smart_recipes.txt"
#endif
#define ASB_RCP_MAGIC       0x41535250u   /* "ASRP" */
#define ASB_RCP_VERSION     2             /* 2: Smart V8 stage 3 added the multi_window kind (T8); 1 migrates */
#define ASB_RCP_APPS        8             /* A2: eight apps with their own recipe (the lab had three) */
#define ASB_RCP_DIAG        16
#define ASB_RCP_RECHECK_S   (21L * 24 * 3600)
#define ASB_RCP_APP_STALE_S (30L * 24 * 3600)
#define ASB_RCP_GLANCE_S    90
#define ASB_RCP_SAVE_S      3600
#define ASB_RCP_SUMMARY_S   60
/* The report period of a new lever class (owner's decision): distinct days and events. */
#define ASB_RCP_REPORT_DAYS 7u
#define ASB_RCP_R4_MIN      20u
#define ASB_RCP_R11_MIN     50u
/* R4: the floor tried - the GPU floor this project gives Performance at its ceiling state, an
 * existing value, not a new one. */
#ifdef ASB_PERFORMANCE_CEIL_GPU_MIN_PCT
#define ASB_RCP_GPU_FLOOR_PCT ASB_PERFORMANCE_CEIL_GPU_MIN_PCT
#else
#define ASB_RCP_GPU_FLOOR_PCT 20
#endif
#define ASB_RCP_GPU_SOC_MIN 20
#define ASB_RCP_GPU_MIN_WIN 3
#define ASB_RCP_GPU_MAX_WIN 6
#define ASB_RCP_GPU_MIN_FR  4000u
#define ASB_RCP_GPU_GAIN_REL 0.25
#define ASB_RCP_GPU_GAIN_ABS 0.015
#define ASB_RCP_GPU_POWER   0.15          /* at most 15 % more power in the floor's windows */
#define ASB_RCP_GPU_HEAT    15.0          /* at most 1.5 C/h faster warming (tenths of a degree) */
/* U5: what makes a window janky, and what makes its cause. */
#define ASB_JD_MIN_FRAMES   300
#define ASB_JD_JANKY        0.05          /* the smoothness check's own trigger */
#define ASB_JD_THERM_SHARE  0.30
#define ASB_JD_PSI_SOME     1000          /* PSI memory some avg10 x100: 10 % of the time stalled */
#define ASB_JD_PSI_FULL     300           /* ... full avg10 x100: 3 % with every task waiting */
#define ASB_JD_GPU_BUSY     70
/* The load is an average over seconds and stays low on an app that draws 60 frames a second, while
 * each of those frames can still wait for a GPU left at its lowest clock. OP15R 23.12: YouTube, GPU
 * at 195 MHz, 29-40 % of its frames with 8 ms or more of GPU work, 242 of 313 windows janky - and
 * not one put down to the GPU. So the per-frame GPU times decide first where Android keeps them. */
#define ASB_JD_GPU_GE8      0.20
#define ASB_JD_RECENT       60u           /* causes remembered per app: older ones fade */
#define ASB_JD_CEIL_SHARE   0.25
#define ASB_JD_VERDICT_MIN  3
#define ASB_JD_EARLY_MIN_FR 20

/* RK_MULTI (Smart V8 stage 3, T8): two apps on screen - split screen, a floating window, picture
 * in picture. Appended last so the kinds stored in version 1 keep their numbers. */
enum { RK_GLANCE = 0, RK_LIGHT, RK_FEED, RK_HEAVY, RK_GAME, RK_CAMERA, RK_CALL, RK_NAV, RK_AUDIO, RK_SLEEP,
       RK_STANDBY, RK_MULTI, RK_N };
static const char *const g_rcp_kind_names[RK_N] = {
    "glance", "light", "feed", "heavy", "game", "camera", "call", "navigation", "audio_off", "sleep", "standby",
    "multi_window"
};
enum { RL_LEAN = 0, RL_LIFT_PCT, RL_LIFT_MS, RL_GPU_FLOOR, RL_FRAME_BOOST, RL_REFRESH, RL_OFF_SCALE, RL_BUS, RL_N };
static const char *const g_rcp_lever_names[RL_N] = {
    "lean", "lift_pct", "lift_ms", "gpu_floor", "frame_boost", "refresh_hz", "off_scale", "bus"
};
/* RS_REFRESH (Smart V8 stage 4, R1): the refresh ceiling an A/B pair of windows kept (asb_authority.h).
 * Appended last so the sources stored before keep their numbers. */
enum { RS_NONE = 0, RS_LAB, RS_RECORDS, RS_GPU, RS_DIAG, RS_RULE, RS_CONFIG, RS_REFRESH, RS_N };
static const char *const g_rcp_src_names[RS_N] = { "-", "lab", "records", "gpu_test", "diagnosis", "rule", "config", "refresh_pairs" };
#define RF_CONFIRMED 1u   /* a verdict stands behind it (measured, or a trusted predictor) */
#define RF_MIGRATED  2u   /* taken over from the lab / records stores at the first start (G8) */
#define RF_LIVE      4u   /* a lab slot owns this app now: the lab applies its own value */
enum { RLV_SAFE = 0, RLV_GENERAL, RLV_KIND, RLV_APP };
static const char *const g_rcp_level_names[4] = { "safe", "general", "kind", "app" };
enum { JD_CPU = 0, JD_RENDER, JD_MEMORY, JD_WAKE, JD_THERMAL, JD_APP, JD_UNCLEAR, JD_N };
static const char *const g_jd_names[JD_N] = { "cpu", "render", "memory", "wake", "thermal", "app", "unclear" };
#define JD_NONE 255
enum { GS_NONE = 0, GS_TESTING, GS_KEPT, GS_NOT_HELPED, GS_GUARD };
static const char *const g_gs_names[5] = { "-", "testing", "kept", "not_helped", "guard" };

typedef struct {
    int16_t  v;
    uint8_t  src, flags;
    uint32_t ts;              /* when it was confirmed (or last set) */
    uint16_t n;               /* evidence: wins, pairs, windows, scored calls */
    uint16_t cond;            /* the condition it was confirmed under (records: brightness band) */
} asb_rcp_val_t;

typedef struct {
    uint64_t key;
    char     pkg[48];
    uint32_t seen_ts;         /* last time it was among the top apps */
    uint8_t  kind, rank;
    uint8_t  tpoint;          /* Smart V8 stage 6 (A6): a game's sustainable point, steps under the profile's ceiling (asb_thermal.h) */
    uint8_t  pad1;
    asb_rcp_val_t v[RL_N];
} asb_rcp_app_t;

typedef struct { asb_rcp_val_t v[RL_N]; } asb_rcp_set_t;

typedef struct {
    uint64_t hash;
    char     pkg[48];
    uint32_t last_ts;
    uint32_t windows, janky;
    uint16_t cause[JD_N];
    uint8_t  verdict, lsp, gstate, garm;
    uint32_t g_fr[2], g_jk[2];
    uint16_t g_win[2], early_n, early_janky;
    float    g_mw[2], g_heat[2];
    uint32_t g_ts;
} asb_jd_app_t;

typedef struct { uint32_t days, last_day, would, acted, auto_since; } asb_rcp_ladder_t;

typedef struct {
    uint32_t magic, version, size, migrated_ts;
    uint16_t mig_lab, mig_rec;
    uint32_t pad;
    asb_rcp_app_t app[ASB_RCP_APPS];
    asb_rcp_set_t kind[RK_N];
    asb_rcp_set_t general;
    asb_jd_app_t jd[ASB_RCP_DIAG];
    uint32_t jd_total[JD_N];
    asb_rcp_ladder_t r4, r11;
    uint32_t r4_tests, r4_kept, r4_not, r4_guard_power, r4_guard_heat;
    uint32_t r11_lift, r11_glance, smooth_held, fb_skipped, rechecks;
} asb_rcp_store_t;

/* One tick of input (the governor fills it). */
typedef struct {
    int         smart;        /* Smart is the profile and running */
    int         lab_on;       /* smart_lab: the app leans the lab decided may act */
    int         bb;           /* Battery or Balanced is the profile */
    int         screen_on, charging, soc;
    int         net;          /* 0 none known, 1 Wi-Fi, 2 mobile */
    int         thermal;      /* thermal cap, veto, cooldown or a vendor GPU cap */
    int         warm;         /* the vendor's soft clamp: warm but not capped */
    int         music, night, call, nav, camera, hint, heavy;
    int         multi;        /* T8: a compound kind from asb_compound.h (0 none) */
    const char *multi_pkg;    /* T8: the more demanding of the apps on screen */
    uint64_t    app_hash;
    const char *app_pkg;
    int         app_real;     /* an app the user runs (not SystemUI, a launcher or a keyboard) */
    int         app_base_x1000;
    int         lift_cfg_pct, lift_s, fb_cfg, fb_auto, gpu_cfg, transfer_cfg;
    long        wall;
} asb_rcp_in_t;

static asb_rcp_store_t g_rcp;
static int  g_rcp_loaded = 0, g_rcp_dirty = 0, g_rcp_sum_dirty = 1;
static long g_rcp_saved_ts = 0, g_rcp_sum_ts = 0;
static int  g_rcp_load_rc = -1;           /* 0 loaded, 1 migrated (no file), 2 unreadable: rebuilt */
/* the situation now */
static int  g_rcp_kind = -1, g_rcp_app_idx = -1, g_rcp_level = RLV_SAFE;
static unsigned g_rcp_cond = 0;
static long g_rcp_on_wall = 0;
static int  g_rcp_prev_on = -1;
/* what acts now */
static int  g_rcp_app_front = 0, g_rcp_app_offset = 0;   /* A2: lean of a recipe app in front (x1000, with the situation's base) */
static int  g_rcp_gpu_floor = 0;          /* R4: GPU floor % for the writer, 0 none */
static int  g_rcp_gpu_changed = 0;
static int  g_rcp_gpu_arm_now = 0;        /* the R4 arm in force for the app in front (window bookkeeping) */
/* U5: the window being measured (between two frame probes) */
static int    g_jd_n = 0, g_jd_ceil = 0, g_jd_therm = 0, g_jd_gpu_n = 0, g_jd_psi_n = 0, g_jd_mw_n = 0;
static long   g_jd_gpu_sum = 0, g_jd_psi_some = 0, g_jd_psi_full = 0;
static double g_jd_mw_sum = 0.0;
static long   g_jd_hn = 0, g_jd_h8 = 0;   /* the window's frames with a GPU time, and those of 8 ms or more */
static int    g_jd_t0_dc = -10000, g_jd_tl_dc = -10000, g_jd_arm = -1;
static long   g_jd_t0 = 0, g_jd_tl = 0;
static int    g_jd_cfg_gpu = 1, g_jd_cfg_smart = 0, g_jd_soc = 100, g_rcp_transfer_cfg = 1;
static long   g_rcp_now = 0;            /* the wall time of the last tick / top-app pick */
static const char *const g_rcp_multi_names[5] = { "-", "split", "freeform", "pip", "multi" };
static int    g_rcp_multi = 0;          /* T8: the compound kind of the situation now */
static char   g_rcp_multi_pkg[64];
static char   g_rcp_event[200];
static int    g_rcp_event_new = 0;

static uint32_t asb_rcp_day(long wall) {
    time_t t = (time_t)wall;
    struct tm tm;
    if (!localtime_r(&t, &tm)) return 0;
    return (uint32_t)((tm.tm_year + 1900) * 1000 + tm.tm_yday);
}

/* ---- the authority ladder of a new lever class: report only, then by itself ---------------- */
static int asb_rcp_auto(const asb_rcp_ladder_t *l) { return l->auto_since != 0; }
static void asb_rcp_would(asb_rcp_ladder_t *l, long wall, uint32_t need) {
    uint32_t d = asb_rcp_day(wall);
    if (d != l->last_day) { l->last_day = d; l->days++; }
    l->would++;
    if (!l->auto_since && l->days >= ASB_RCP_REPORT_DAYS && l->would >= need) l->auto_since = (uint32_t)wall;
    g_rcp_dirty = 1;
}
static const char *asb_rcp_mode(const asb_rcp_ladder_t *l, int cfg) {
    return cfg <= 0 ? "off" : asb_rcp_auto(l) ? "auto" : "report";
}

/* ---- store ---------------------------------------------------------------------------------- */
static void asb_rcp_init(void) {
    memset(&g_rcp, 0, sizeof(g_rcp));
    g_rcp.magic = ASB_RCP_MAGIC; g_rcp.version = ASB_RCP_VERSION; g_rcp.size = (uint32_t)sizeof(g_rcp);
    for (int i = 0; i < ASB_RCP_DIAG; i++) g_rcp.jd[i].verdict = JD_NONE;
}

static int asb_rcp_save(long wall, int force) {
    if (!g_rcp_loaded) return -1;
    if (!force && (!g_rcp_dirty || (g_rcp_saved_ts && wall - g_rcp_saved_ts < ASB_RCP_SAVE_S && wall >= g_rcp_saved_ts)))
        return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_RCP_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_rcp, sizeof(g_rcp), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_RCP_FILE) != 0) { remove(tmp); return -1; }
    g_rcp_dirty = 0; g_rcp_saved_ts = wall;
    return 0;
}

static void asb_rcp_set(asb_rcp_val_t *x, int v, int src, int confirmed, uint32_t ts, uint32_t n, int cond, int migrate) {
    uint8_t fl = (uint8_t)((confirmed ? RF_CONFIRMED : 0) | (x->flags & RF_LIVE));
    /* the migration mark stays on a value as long as the value is the one taken over */
    if (migrate || ((x->flags & RF_MIGRATED) && x->v == v && x->src == src)) fl |= RF_MIGRATED;
    uint16_t nn = (uint16_t)(n > 65535u ? 65535u : n);
    if (x->v == v && x->src == src && x->flags == fl && x->ts == ts && x->n == nn && x->cond == (uint16_t)cond) return;
    x->v = (int16_t)v; x->src = (uint8_t)src; x->flags = fl; x->ts = ts; x->n = nn; x->cond = (uint16_t)cond;
    g_rcp_dirty = 1; g_rcp_sum_dirty = 1;
}

static int asb_rcp_app_find(uint64_t key) {
    if (!key) return -1;
    for (int i = 0; i < ASB_RCP_APPS; i++) if (g_rcp.app[i].key == key) return i;
    return -1;
}
/* A place for an app: its own, a free one, or the one seen least recently once it is stale. */
static int asb_rcp_app_slot(uint64_t key, const char *pkg, long wall) {
    int i = asb_rcp_app_find(key);
    if (i >= 0 || !key || !pkg || !*pkg) return i;
    int pick = -1;
    for (int j = 0; j < ASB_RCP_APPS && pick < 0; j++) if (!g_rcp.app[j].key) pick = j;
    for (int j = 0; j < ASB_RCP_APPS && pick < 0; j++)
        if (!(g_rcp.app[j].v[RL_LEAN].flags & RF_LIVE) && wall - (long)g_rcp.app[j].seen_ts >= ASB_RCP_APP_STALE_S) pick = j;
    if (pick < 0) return -1;
    memset(&g_rcp.app[pick], 0, sizeof(g_rcp.app[pick]));
    g_rcp.app[pick].key = key;
    snprintf(g_rcp.app[pick].pkg, sizeof(g_rcp.app[pick].pkg), "%s", pkg);
    g_rcp.app[pick].seen_ts = (uint32_t)wall;
    g_rcp.app[pick].kind = RK_FEED;
    g_rcp_dirty = 1; g_rcp_sum_dirty = 1;
    return pick;
}

/* The top apps by cost with the screen on (dearest first, at most eight): each keeps or gets a
 * place for its recipe. Called where the lab picks its apps. */
static void asb_rcp_top_apps(const uint64_t *keys, const char *const *pkgs, int n, long wall) {
    if (!g_rcp_loaded) return;
    g_rcp_now = wall;
    if (n > ASB_RCP_APPS) n = ASB_RCP_APPS;
    for (int i = 0; i < ASB_RCP_APPS; i++) g_rcp.app[i].rank = 0;
    for (int i = 0; i < n; i++) {
        int s = asb_rcp_app_slot(keys[i], pkgs[i], wall);
        if (s < 0) continue;
        g_rcp.app[s].seen_ts = (uint32_t)wall;
        g_rcp.app[s].rank = (uint8_t)(i + 1);
    }
}

/* ---- the lab and the records, read into recipes (G8: recomputed at every start) ------------ */
#ifdef LAB_N_OLD
/* A lab knob's verdict stands: no trial runs, it is decided or its best won, and it is not in its
 * canary (the old setting beside it) nor waiting for a confirmation. */
static int asb_rcp_lab_confirmed(int k) {
    const asb_lab_knob_t *kn = &g_lab.k[k];
    const asb_labx_knob_t *x = &g_labx.k[k];
    return kn->challenger == kn->champion && (kn->converged || kn->wins > 0) && x->watch != 1 && !x->await;
}
#endif
#ifdef ASB_REC_ARMS
static int asb_rcp_rec_confirmed(const asb_rec_ctx_t *c) {
    return c->challenger == c->champion && !c->confirming && (c->converged || c->wins > 0);
}
#endif

typedef struct { int lift_cfg_pct, lift_s, fb_cfg, fb_auto; } asb_rcp_cfg_t;

static void asb_rcp_sync(const asb_rcp_cfg_t *cf, long wall, int migrate) {
    int ml = 0, mr = 0;
    asb_rcp_set_t *g = &g_rcp.general;
    /* general: the core as it is - the cells' lean, the configured lift, the frame boost */
    asb_rcp_set(&g->v[RL_LEAN], 0, RS_RULE, 1, 0, 0, 0, 0);
    asb_rcp_set(&g->v[RL_LIFT_PCT], cf->lift_cfg_pct, RS_CONFIG, 1, 0, 0, 0, 0);
    asb_rcp_set(&g->v[RL_LIFT_MS], cf->lift_s * 1000, RS_CONFIG, 1, 0, 0, 0, 0);
    asb_rcp_set(&g->v[RL_FRAME_BOOST], (cf->fb_cfg > 0 && cf->fb_auto) ? 1 : 0, RS_RULE, cf->fb_auto, 0, 0, 0, 0);
#ifdef LAB_N_OLD
    if (g_lab_loaded) {
        /* glance: the wake lift the lab measured over glances */
        const asb_lab_knob_t *lk = &g_lab.k[LAB_LIFT];
        int lc = asb_rcp_lab_confirmed(LAB_LIFT);
        if (lc || lk->wins || lk->trials) {
            asb_rcp_set(&g_rcp.kind[RK_GLANCE].v[RL_LIFT_PCT], asb_lab_lift_value(lk->champion, cf->lift_cfg_pct),
                        RS_LAB, lc, lk->conv_ts, lk->wins, lk->champion, migrate && lc);
            ml += migrate && lc;
        }
        /* the memory bus: screen-on calm (light and feeds), screen off, music */
        static const int bk[3] = { LAB_MEM_ON, LAB_MEM_OFF, LAB_MEM_MUS };
        static const int bkind[3][2] = { { RK_LIGHT, RK_FEED }, { RK_SLEEP, RK_STANDBY }, { RK_AUDIO, RK_AUDIO } };
        for (int i = 0; i < 3; i++) {
            const asb_lab_knob_t *kn = &g_lab.k[bk[i]];
            int c = asb_rcp_lab_confirmed(bk[i]);
            if (!c && !kn->trials) continue;
            int v = asb_lab_value(bk[i], kn->champion, NULL);
            for (int j = 0; j < 2; j++)
                asb_rcp_set(&g_rcp.kind[bkind[i][j]].v[RL_BUS], v, RS_LAB, c, kn->conv_ts, kn->wins, 0, migrate && c);
            ml += migrate && c;
        }
        /* the app slots: a decided lean becomes the app's own recipe; the slot's app is "live" */
        uint8_t live0[ASB_RCP_APPS];
        for (int i = 0; i < ASB_RCP_APPS; i++) { live0[i] = g_rcp.app[i].v[RL_LEAN].flags & RF_LIVE; g_rcp.app[i].v[RL_LEAN].flags &= (uint8_t)~RF_LIVE; }
        for (int s = 0; s < LAB_APPS; s++) {
            const asb_lab_knob_t *kn = &g_lab.k[LAB_APP0 + s];
            if (!kn->key || !kn->pkg[0]) continue;
            int a = asb_rcp_app_slot(kn->key, kn->pkg, wall);
            if (a < 0) continue;
            asb_rcp_app_t *ap = &g_rcp.app[a];
            ap->v[RL_LEAN].flags |= RF_LIVE;
            if (asb_rcp_lab_confirmed(LAB_APP0 + s)) {
                asb_rcp_set(&ap->v[RL_LEAN], g_lab_app_arm[kn->champion], RS_LAB, 1,
                            kn->conv_ts ? kn->conv_ts : (uint32_t)wall, kn->wins, 0, migrate);
                ml += migrate;
            }
        }
        for (int i = 0; i < ASB_RCP_APPS; i++)
            if ((g_rcp.app[i].v[RL_LEAN].flags & RF_LIVE) != live0[i]) { g_rcp_dirty = 1; g_rcp_sum_dirty = 1; }
    }
#endif
#ifdef ASB_REC_ARMS
    if (g_rec_loaded) {
        /* screen off: the ceilings by night (sleep) and by day (standby) */
        static const int oc[2] = { ASB_REC_OFF_NIGHT, ASB_REC_OFF_DAY }, ok[2] = { RK_SLEEP, RK_STANDBY };
        for (int i = 0; i < 2; i++) {
            const asb_rec_ctx_t *c = &g_rec.ctx[oc[i]];
            int cf2 = asb_rcp_rec_confirmed(c);
            if (!cf2 && !c->trials) continue;
            asb_rcp_set(&g_rcp.kind[ok[i]].v[RL_OFF_SCALE], asb_rec_arm_value(oc[i], c->champion), RS_RECORDS, cf2,
                        c->converged_ts, c->wins, 0, migrate && cf2);
            mr += migrate && cf2;
        }
        /* screen on: light and feeds, the brightness band decided last */
        static const int on[2][2] = { { ASB_REC_ON_LIGHT_DIM, ASB_REC_ON_LIGHT_BRIGHT }, { ASB_REC_ON_MEDIUM_DIM, ASB_REC_ON_MEDIUM_BRIGHT } };
        static const int onk[2] = { RK_LIGHT, RK_FEED };
        for (int i = 0; i < 2; i++) {
            int pick = -1;
            for (int b = 0; b < 2; b++) {
                const asb_rec_ctx_t *c = &g_rec.ctx[on[i][b]];
                if (!asb_rcp_rec_confirmed(c)) continue;
                if (pick < 0 || c->converged_ts > g_rec.ctx[on[i][pick]].converged_ts) pick = b;
            }
            if (pick < 0) continue;
            const asb_rec_ctx_t *c = &g_rec.ctx[on[i][pick]];
            asb_rcp_set(&g_rcp.kind[onk[i]].v[RL_LEAN], asb_rec_arm_value(on[i][pick], c->champion), RS_RECORDS, 1,
                        c->converged_ts, c->wins, pick, migrate);
            mr += migrate;
        }
    }
#endif
#ifdef ASB_GL_CHEAP_MS
    /* glance: the trusted predictor's shorter lift (a precision verdict, not an energy one) */
    if (g_gl_loaded) {
        int t = asb_gl_trusted();
        asb_rcp_set(&g_rcp.kind[RK_GLANCE].v[RL_LIFT_MS], t ? (int)ASB_GL_CHEAP_MS : cf->lift_s * 1000, t ? RS_RULE : RS_CONFIG,
                    t, 0, g_gl.tp, 0, 0);
    }
#endif
    if (migrate) {
        g_rcp.migrated_ts = (uint32_t)wall; g_rcp.mig_lab = (uint16_t)ml; g_rcp.mig_rec = (uint16_t)mr;
        g_rcp_dirty = 1;
        snprintf(g_rcp_event, sizeof(g_rcp_event), "recipes: built from the older stores - %d lab and %d records verdict(s) became recipes", ml, mr);
        g_rcp_event_new = 1;
    }
}

/* Load; with no file (or one that does not read) the recipes are built from the lab and the
 * records, which must be loaded first. Returns 0 loaded, 1 migrated, 2 rebuilt. */
static int asb_rcp_load(const asb_rcp_cfg_t *cf, long wall) {
    g_rcp_loaded = 1;
    asb_rcp_init();
    FILE *f = fopen(ASB_RCP_FILE, "rb");
    int rc = 1;
    if (f) {
        asb_rcp_store_t s;
        size_t n = fread(&s, 1, sizeof(s), f);
        fclose(f);
        /* version 1 (before the multi_window kind): the same layout with one kind set less, at the
         * end of the kinds - the set is 96 bytes, so everything after it moves by exactly that */
        size_t v1 = sizeof(s) - sizeof(asb_rcp_set_t), cut = offsetof(asb_rcp_store_t, kind) + (size_t)RK_MULTI * sizeof(asb_rcp_set_t);
        if (n == v1 && s.magic == ASB_RCP_MAGIC && s.version == 1 && s.size == (uint32_t)v1) {
            memmove((char *)&s + cut + sizeof(asb_rcp_set_t), (char *)&s + cut, v1 - cut);
            memset((char *)&s + cut, 0, sizeof(asb_rcp_set_t));
            s.version = ASB_RCP_VERSION; s.size = (uint32_t)sizeof(s);
            n = sizeof(s);
            g_rcp_dirty = 1;
        }
        if (n == sizeof(s) && s.magic == ASB_RCP_MAGIC && s.version == ASB_RCP_VERSION && s.size == sizeof(s)) {
            g_rcp = s;
            for (int i = 0; i < ASB_RCP_APPS; i++) g_rcp.app[i].pkg[sizeof(g_rcp.app[i].pkg) - 1] = 0;
            for (int i = 0; i < ASB_RCP_DIAG; i++) g_rcp.jd[i].pkg[sizeof(g_rcp.jd[i].pkg) - 1] = 0;
            rc = 0;
        } else {
            rc = 2;
        }
    }
    asb_rcp_sync(cf, wall, rc != 0);
    if (rc != 0) { g_rcp_dirty = 1; asb_rcp_save(wall, 1); }
    g_rcp_load_rc = rc;
    return rc;
}

/* ---- the ladder ---------------------------------------------------------------------------- */
static int asb_rcp_usable(const asb_rcp_val_t *x) { return x->src != RS_NONE && (x->flags & RF_CONFIRMED); }
/* The app's recipe, then its kind of use, then the general one; RLV_SAFE: nothing answers. */
static int asb_rcp_lookup(int app_idx, int kind, int lever, asb_rcp_val_t *out) {
    if (lever < 0 || lever >= RL_N) return RLV_SAFE;
    if (app_idx >= 0 && app_idx < ASB_RCP_APPS && g_rcp.app[app_idx].key && asb_rcp_usable(&g_rcp.app[app_idx].v[lever])) {
        if (out) *out = g_rcp.app[app_idx].v[lever];
        return RLV_APP;
    }
    if (kind >= 0 && kind < RK_N && asb_rcp_usable(&g_rcp.kind[kind].v[lever])) {
        if (out) *out = g_rcp.kind[kind].v[lever];
        return RLV_KIND;
    }
    if (asb_rcp_usable(&g_rcp.general.v[lever])) { if (out) *out = g_rcp.general.v[lever]; return RLV_GENERAL; }
    if (out) memset(out, 0, sizeof(*out));
    return RLV_SAFE;
}

/* A2: whether this app in front is steered by its recipe's lean (decided, not in a lab slot). */
static int asb_rcp_lean_front(uint64_t hash, const char *pkg) {
    int a = asb_rcp_app_find(hash);
    if (a < 0 || !pkg || strcmp(pkg, g_rcp.app[a].pkg) != 0) return 0;
    const asb_rcp_val_t *x = &g_rcp.app[a].v[RL_LEAN];
    return asb_rcp_usable(x) && !(x->flags & RF_LIVE);
}
/* The lab: this app's decided lean is kept as a recipe and its re-check is not due - it does not
 * need an experiment slot. */
static int asb_rcp_lab_banked(uint64_t hash) {
    int a = asb_rcp_app_find(hash);
    if (a < 0) return 0;
    const asb_rcp_val_t *x = &g_rcp.app[a].v[RL_LEAN];
    if (!asb_rcp_usable(x) || x->src != RS_LAB) return 0;
    long now = g_rcp_now > 0 ? g_rcp_now : (long)time(NULL);
    return (long)x->ts > 0 && now >= (long)x->ts && now - (long)x->ts < ASB_RCP_RECHECK_S;
}
/* The lab: the arm to start a re-check from (the recipe's lean), 0 = from the default. */
static int asb_rcp_lab_seed(uint64_t hash) {
    int a = asb_rcp_app_find(hash);
    if (a < 0 || !asb_rcp_usable(&g_rcp.app[a].v[RL_LEAN])) return 0;
    int v = g_rcp.app[a].v[RL_LEAN].v;
    g_rcp.rechecks++; g_rcp_dirty = 1;
    return v > 0 ? 1 : (v < 0 ? 2 : 0);
}

/* ---- U5: the jank diagnosis ---------------------------------------------------------------- */
static asb_jd_app_t *asb_jd_find(uint64_t hash, const char *pkg, long wall, int create) {
    asb_jd_app_t *lru = NULL;
    for (int i = 0; i < ASB_RCP_DIAG; i++) {
        asb_jd_app_t *a = &g_rcp.jd[i];
        if (hash ? a->hash == hash : (a->hash && pkg && !strcmp(a->pkg, pkg))) return a;
        if (!lru || (lru->hash && (!a->hash || a->last_ts < lru->last_ts))) lru = a;
    }
    if (!create || !lru || !hash || !pkg || !*pkg) return NULL;
    memset(lru, 0, sizeof(*lru));
    lru->hash = hash; lru->verdict = JD_NONE; lru->last_ts = (uint32_t)wall;
    snprintf(lru->pkg, sizeof(lru->pkg), "%s", pkg);
    g_rcp_dirty = 1;
    return lru;
}

static void asb_jd_verdict(asb_jd_app_t *a) {
    uint8_t old = a->verdict;
    if (a->lsp) { a->verdict = JD_APP; }
    else {
        unsigned tot = 0, best = 0; int bi = -1;
        for (int c = 0; c < JD_N; c++) { tot += a->cause[c]; if (a->cause[c] > best) { best = a->cause[c]; bi = c; } }
        if (tot < ASB_JD_VERDICT_MIN || bi < 0) a->verdict = JD_NONE;
        else if (best * 10u < tot * 4u) a->verdict = JD_UNCLEAR;      /* no cause has 40 %: mixed */
        else a->verdict = (uint8_t)bi;
    }
    if (a->verdict != old) {
        g_rcp_sum_dirty = 1; g_rcp_dirty = 1;
        if (a->verdict != JD_NONE) {
            snprintf(g_rcp_event, sizeof(g_rcp_event), "jank diagnosis: %.47s - %s (%u janky window(s) of %u)",
                     a->pkg, g_jd_names[a->verdict], a->janky, a->windows);
            g_rcp_event_new = 1;
        }
        /* the frame boost of a switch: off for an app whose jank is its own */
        int ai = asb_rcp_app_find(a->hash);
        if (ai >= 0) {
            if (a->verdict == JD_APP) asb_rcp_set(&g_rcp.app[ai].v[RL_FRAME_BOOST], 0, RS_DIAG, 1, a->last_ts, a->janky, 0, 0);
            else if (g_rcp.app[ai].v[RL_FRAME_BOOST].src == RS_DIAG) memset(&g_rcp.app[ai].v[RL_FRAME_BOOST], 0, sizeof(asb_rcp_val_t));
        }
    }
}

/* The smoothness check asks before it tests more headroom: not where the jank is elsewhere. */
static int asb_jd_headroom_veto(uint64_t hash) {
    asb_jd_app_t *a = asb_jd_find(hash, NULL, 0, 0);
    if (!a || a->verdict == JD_NONE || a->verdict == JD_CPU || a->verdict == JD_UNCLEAR) return 0;
    g_rcp.smooth_held++; g_rcp_dirty = 1;
    return 1;
}
/* The frame boost asks at an app switch: skip an app whose jank is its own. */
static int asb_jd_fb_skip(const char *pkg) {
    if (!pkg || !*pkg) return 0;
    for (int i = 0; i < ASB_RCP_APPS; i++) {
        const asb_rcp_app_t *ap = &g_rcp.app[i];
        if (ap->key && !strcmp(ap->pkg, pkg) && ap->v[RL_FRAME_BOOST].src == RS_DIAG && ap->v[RL_FRAME_BOOST].v == 0) {
            g_rcp.fb_skipped++; g_rcp_dirty = 1;
            return 1;
        }
    }
    return 0;
}
/* An LSPosed module rated costly hooks this app: its jank is the hook's. Once per app. */
static void asb_jd_mark_lsp(uint64_t hash, const char *pkg, long wall) {
    asb_jd_app_t *a = asb_jd_find(hash, pkg, wall, 1);
    if (!a || a->lsp) return;
    a->lsp = 1; a->last_ts = (uint32_t)wall;
    g_rcp.jd_total[JD_APP]++;
    asb_jd_verdict(a);
}

static void asb_jd_reset(void) {
    g_jd_n = g_jd_ceil = g_jd_therm = g_jd_gpu_n = g_jd_psi_n = g_jd_mw_n = 0;
    g_jd_gpu_sum = g_jd_psi_some = g_jd_psi_full = 0;
    g_jd_mw_sum = 0.0;
    g_jd_hn = g_jd_h8 = 0;
    g_jd_t0_dc = g_jd_tl_dc = -10000; g_jd_t0 = g_jd_tl = 0;
    g_jd_arm = -1;
}

/* Every tick of a window: the app in front is the one the frames are read for. gpu -1 = no load
 * figure, psi -1 = no PSI. */
static void asb_jd_sample(int at_ceiling, int gpu, int psi_some, int psi_full, int thermal, double mw, int bat_dc, long wall) {
    g_jd_n++;
    if (at_ceiling) g_jd_ceil++;
    if (thermal) g_jd_therm++;
    if (gpu >= 0 && gpu <= 100) { g_jd_gpu_n++; g_jd_gpu_sum += gpu; }
    if (psi_some >= 0) { g_jd_psi_n++; g_jd_psi_some += psi_some; g_jd_psi_full += psi_full > 0 ? psi_full : 0; }
    if (mw > 0.0) { g_jd_mw_n++; g_jd_mw_sum += mw; }
    if (bat_dc > -300 && bat_dc < 800) {
        if (g_jd_t0_dc == -10000) { g_jd_t0_dc = bat_dc; g_jd_t0 = wall; }
        g_jd_tl_dc = bat_dc; g_jd_tl = wall;
    }
    if (g_jd_arm == -1) g_jd_arm = g_rcp_gpu_arm_now;
    else if (g_jd_arm != g_rcp_gpu_arm_now) g_jd_arm = -2;
}

/* The window's GPU histogram, given just before asb_jd_window. */
static void asb_jd_gpu_frames(long n, long ge8) {
    if (n < 0 || ge8 < 0 || ge8 > n) return;
    g_jd_hn = n; g_jd_h8 = ge8;
}
/* One cause for an app: the last ASB_JD_RECENT or so decide, so a verdict can still change. */
static void asb_jd_count(asb_jd_app_t *a, int c) {
    a->cause[c]++;
    g_rcp.jd_total[c]++;
    for (;;) {
        unsigned tot = 0;
        for (int i = 0; i < JD_N; i++) tot += a->cause[i];
        if (tot <= ASB_JD_RECENT) break;
        for (int i = 0; i < JD_N; i++) a->cause[i] /= 2;
    }
}

static int asb_jd_cause(int smooth_state) {
    double n = g_jd_n > 0 ? (double)g_jd_n : 1.0;
    if (g_jd_therm / n >= ASB_JD_THERM_SHARE) return JD_THERMAL;
    if (g_jd_psi_n > 0 && (g_jd_psi_some / g_jd_psi_n >= ASB_JD_PSI_SOME || g_jd_psi_full / g_jd_psi_n >= ASB_JD_PSI_FULL))
        return JD_MEMORY;
    if (g_jd_hn >= ASB_JD_MIN_FRAMES && (double)g_jd_h8 >= ASB_JD_GPU_GE8 * (double)g_jd_hn) return JD_RENDER;
    if (g_jd_gpu_n * 2 >= g_jd_n && g_jd_gpu_n > 0 && g_jd_gpu_sum / g_jd_gpu_n >= ASB_JD_GPU_BUSY) return JD_RENDER;
    int c = (g_jd_ceil / n >= ASB_JD_CEIL_SHARE) ? JD_CPU : JD_UNCLEAR;
    /* more headroom was tested and did not help: what is left is the app's own */
    if (smooth_state == 3) c = JD_APP;
    return c;
}

/* R4: one counted window of a GPU-floor test for this app. */
static void asb_rcp_gpu_window(asb_jd_app_t *a, long df, long dj, long wall) {
    if (a->gstate != GS_TESTING || g_jd_arm < 0 || g_jd_arm != (int)a->garm || g_jd_therm) return;
    int arm = a->garm;
    double mw = g_jd_mw_n ? g_jd_mw_sum / g_jd_mw_n : 0.0;
    double heat = 0.0;
    if (g_jd_t0_dc != -10000 && g_jd_tl > g_jd_t0 + 60) heat = (double)(g_jd_tl_dc - g_jd_t0_dc) * 3600.0 / (double)(g_jd_tl - g_jd_t0);
    a->g_fr[arm] += (uint32_t)df; a->g_jk[arm] += (uint32_t)dj; a->g_win[arm]++;
    a->g_mw[arm] += (float)mw; a->g_heat[arm] += (float)heat;
    a->garm ^= 1;
    g_rcp_dirty = 1;
    int enough = a->g_win[0] >= ASB_RCP_GPU_MIN_WIN && a->g_win[1] >= ASB_RCP_GPU_MIN_WIN &&
                 a->g_fr[0] >= ASB_RCP_GPU_MIN_FR && a->g_fr[1] >= ASB_RCP_GPU_MIN_FR;
    int full = a->g_win[0] >= ASB_RCP_GPU_MAX_WIN && a->g_win[1] >= ASB_RCP_GPU_MAX_WIN;
    if (!enough && !full) return;
    double j0 = a->g_fr[0] ? (double)a->g_jk[0] / a->g_fr[0] : 0.0, j1 = a->g_fr[1] ? (double)a->g_jk[1] / a->g_fr[1] : 0.0;
    double m0 = a->g_mw[0] / a->g_win[0], m1 = a->g_mw[1] / a->g_win[1];
    double h0 = a->g_heat[0] / a->g_win[0], h1 = a->g_heat[1] / a->g_win[1];
    int helps = enough && j1 <= j0 * (1.0 - ASB_RCP_GPU_GAIN_REL) && j0 - j1 >= ASB_RCP_GPU_GAIN_ABS;
    int ai = asb_rcp_app_find(a->hash);
    const char *why;
    if (helps && m0 > 0.0 && m1 > m0 * (1.0 + ASB_RCP_GPU_POWER)) { a->gstate = GS_GUARD; g_rcp.r4_guard_power++; why = "costs too much power"; }
    else if (helps && h1 - h0 > ASB_RCP_GPU_HEAT) { a->gstate = GS_GUARD; g_rcp.r4_guard_heat++; why = "warms too fast"; }
    else if (helps) { a->gstate = GS_KEPT; g_rcp.r4_kept++; why = "kept"; }
    else if (full) { a->gstate = GS_NOT_HELPED; g_rcp.r4_not++; why = "does not help"; }
    else return;
    a->g_ts = (uint32_t)wall;
    if (ai >= 0) {
        if (a->gstate == GS_KEPT)
            asb_rcp_set(&g_rcp.app[ai].v[RL_GPU_FLOOR], ASB_RCP_GPU_FLOOR_PCT, RS_GPU, 1, (uint32_t)wall,
                        (uint32_t)(a->g_win[0] + a->g_win[1]), 0, 0);
        else
            asb_rcp_set(&g_rcp.app[ai].v[RL_GPU_FLOOR], 0, RS_GPU, 1, (uint32_t)wall, (uint32_t)(a->g_win[0] + a->g_win[1]), 0, 0);
    }
    snprintf(g_rcp_event, sizeof(g_rcp_event), "gpu floor: %.47s - %d %% %s (janky %.1f %% -> %.1f %%, %.0f -> %.0f mW)",
             a->pkg, ASB_RCP_GPU_FLOOR_PCT, why, 100.0 * j0, 100.0 * j1, m0, m1);
    g_rcp_event_new = 1;
    g_rcp_sum_dirty = 1;
}

/* One finished frame window of the app in front (the smoothness probe's: df frames, dj janky),
 * with the smoothness check's state for it (3 = more headroom did not help). */
static void asb_jd_window(uint64_t hash, const char *pkg, long df, long dj, int smooth_state, long wall) {
    if (!g_rcp_loaded || !hash || !pkg || !*pkg || df < ASB_JD_MIN_FRAMES || dj < 0 || dj > df) { asb_jd_reset(); return; }
    asb_jd_app_t *a = asb_jd_find(hash, pkg, wall, 1);
    if (!a) { asb_jd_reset(); return; }
    a->last_ts = (uint32_t)wall;
    a->windows++;
    /* R4 re-check after 21 days */
    if (a->gstate >= GS_KEPT && wall - (long)a->g_ts >= ASB_RCP_RECHECK_S) {
        a->gstate = GS_NONE;
        int ai = asb_rcp_app_find(hash);
        if (ai >= 0) memset(&g_rcp.app[ai].v[RL_GPU_FLOOR], 0, sizeof(asb_rcp_val_t));
    }
    asb_rcp_gpu_window(a, df, dj, wall);
    if ((double)dj >= ASB_JD_JANKY * (double)df) {
        int c = asb_jd_cause(smooth_state);
        a->janky++;
        asb_jd_count(a, c);
        if (a->janky > 4000) { a->janky /= 2; a->windows /= 2; }
        asb_jd_verdict(a);
        /* R4: a render window of a recipe app. Report: count it. Auto: start the test. */
        if (c == JD_RENDER && a->verdict == JD_RENDER && a->gstate == GS_NONE && g_jd_cfg_gpu && g_jd_cfg_smart &&
            asb_rcp_app_find(hash) >= 0 && smooth_state != 1) {
            if (!asb_rcp_auto(&g_rcp.r4)) asb_rcp_would(&g_rcp.r4, wall, ASB_RCP_R4_MIN);
            else if (!g_jd_therm && g_jd_soc >= ASB_RCP_GPU_SOC_MIN) {
                a->gstate = GS_TESTING; a->garm = 1;
                memset(a->g_fr, 0, sizeof(a->g_fr)); memset(a->g_jk, 0, sizeof(a->g_jk)); memset(a->g_win, 0, sizeof(a->g_win));
                memset(a->g_mw, 0, sizeof(a->g_mw)); memset(a->g_heat, 0, sizeof(a->g_heat));
                g_rcp.r4_tests++; g_rcp.r4.acted++;
                snprintf(g_rcp_event, sizeof(g_rcp_event), "gpu floor: %.47s jank is render - testing a %d %% GPU floor",
                         a->pkg, ASB_RCP_GPU_FLOOR_PCT);
                g_rcp_event_new = 1;
            }
        }
    }
    g_rcp_dirty = 1; g_rcp_sum_dirty = 1;
    asb_jd_reset();
}

/* The window was not one (another app, the screen off, the probe not read): start again. */
static void asb_jd_window_drop(void) { asb_jd_reset(); }

/* A post-return sample (multitasking T1): frames right after the app came back. Janky there while
 * the app's own windows are clean puts the jank on the wake / switch path. */
static void asb_jd_early(const char *pkg, long df, long dj) {
    if (!g_rcp_loaded || !pkg || !*pkg || df < ASB_JD_EARLY_MIN_FR || dj < 0 || dj > df) return;
    asb_jd_app_t *a = asb_jd_find(0, pkg, 0, 0);
    if (!a) return;
    a->early_n++;
    if ((double)dj < ASB_JD_JANKY * (double)df) { g_rcp_dirty = 1; return; }
    a->early_janky++;
    /* the steady windows mostly clean: under a quarter janky over three or more */
    if (a->windows >= 3 && a->janky * 4u < a->windows) {
        asb_jd_count(a, JD_WAKE);
        asb_jd_verdict(a);
    }
    g_rcp_dirty = 1; g_rcp_sum_dirty = 1;
}

/* ---- R11: Battery and Balanced take the confirmed glance and lift recipes ------------------- */
/* The lab's won lower wake lift (its champion is the "-15" setting and the verdict stands) when it
 * is below the profile's own share; else the profile's own. */
static int asb_rcp_r11_cand(int own) {
    if (!g_rcp_loaded) return own;
    const asb_rcp_val_t *x = &g_rcp.kind[RK_GLANCE].v[RL_LIFT_PCT];
    if (x->src != RS_LAB || !asb_rcp_usable(x) || x->cond != 1 || x->v <= 0 || x->v >= own) return own;
    return x->v;
}
/* The lift share under Battery/Balanced (auto only). */
static int asb_rcp_r11_lift_pct(int bb, int own, int cfg) {
    if (!bb || cfg <= 0 || !asb_rcp_auto(&g_rcp.r11)) return own;
    return asb_rcp_r11_cand(own);
}
/* Whether Battery/Balanced may take the trusted glance predictor's cheap lift now (auto only). */
static int asb_rcp_r11_glance_ok(int bb, int cfg) {
    return bb && cfg > 0 && g_rcp_loaded && asb_rcp_auto(&g_rcp.r11);
}
/* At a Battery/Balanced wake: what would be (report) or was (auto) taken, counted. */
static void asb_rcp_r11_wake(int bb, int cfg, int own_pct, int glance_pred, int glance_trusted, long wall) {
    if (!bb || cfg <= 0 || !g_rcp_loaded) return;
    int lift = asb_rcp_r11_cand(own_pct) < own_pct;
    int gl = glance_pred == 1 && glance_trusted;
    if (!lift && !gl) return;
    if (!asb_rcp_auto(&g_rcp.r11)) { asb_rcp_would(&g_rcp.r11, wall, ASB_RCP_R11_MIN); return; }
    g_rcp.r11.acted++;
    if (lift) g_rcp.r11_lift++;
    if (gl) g_rcp.r11_glance++;
    g_rcp_dirty = 1; g_rcp_sum_dirty = 1;
}

/* ---- the tick --------------------------------------------------------------------------------- */
static unsigned asb_rcp_cond_of(const asb_rcp_in_t *in) {
    unsigned bat = in->soc < 20 ? 0u : (in->soc < 60 ? 1u : 2u);
    unsigned th = in->thermal ? 2u : (in->warm ? 1u : 0u);
    return (in->charging ? 1u : 0u) | (bat << 1) | ((unsigned)(in->net & 3) << 3) | (th << 5);
}
static int asb_rcp_kind_of(const asb_rcp_in_t *in) {
    if (!in->screen_on) return in->music ? RK_AUDIO : (in->night ? RK_SLEEP : RK_STANDBY);
    if (in->call) return RK_CALL;
    if (in->nav) return RK_NAV;
    if (in->camera) return RK_CAMERA;
    if (in->multi > 0) return RK_MULTI;
    if (in->hint >= 4) return RK_GAME;
    if (in->heavy || in->hint == 3) return RK_HEAVY;
    if (!in->app_real && g_rcp_on_wall > 0 && in->wall - g_rcp_on_wall < ASB_RCP_GLANCE_S) return RK_GLANCE;
    return in->hint == 2 ? RK_FEED : RK_LIGHT;
}

static void asb_rcp_summary_write(long wall);

static void asb_rcp_tick(const asb_rcp_in_t *in) {
    if (!g_rcp_loaded) return;
    g_rcp_now = in->wall;
    asb_rcp_cfg_t cf = { in->lift_cfg_pct, in->lift_s, in->fb_cfg, in->fb_auto };
    asb_rcp_sync(&cf, in->wall, 0);
    g_jd_cfg_gpu = in->gpu_cfg; g_jd_cfg_smart = in->smart; g_jd_soc = in->soc; g_rcp_transfer_cfg = in->transfer_cfg;
    if (in->screen_on && g_rcp_prev_on != 1) g_rcp_on_wall = in->wall;
    if (!in->screen_on) g_rcp_on_wall = 0;
    g_rcp_prev_on = in->screen_on ? 1 : 0;
    /* the situation */
    g_rcp_kind = asb_rcp_kind_of(in);
    g_rcp_cond = asb_rcp_cond_of(in);
    g_rcp_app_idx = -1;
    int multi = g_rcp_kind == RK_MULTI ? (in->multi > 0 && in->multi < 5 ? in->multi : 4) : 0;
    if (multi != g_rcp_multi || (multi && strcmp(g_rcp_multi_pkg, in->multi_pkg ? in->multi_pkg : ""))) {
        g_rcp_multi = multi;
        snprintf(g_rcp_multi_pkg, sizeof(g_rcp_multi_pkg), "%s", multi && in->multi_pkg ? in->multi_pkg : "");
        g_rcp_sum_dirty = 1;
    }
    /* T8: an app's own recipe was measured with the app alone on screen - with two apps the
     * ladder starts at the multi_window kind, and the app's stored kind stays its own */
    if (in->screen_on && in->app_real && in->app_hash && !multi) {
        int a = asb_rcp_app_find(in->app_hash);
        if (a >= 0 && in->app_pkg && !strcmp(in->app_pkg, g_rcp.app[a].pkg)) {
            g_rcp_app_idx = a;
            if (g_rcp_kind != RK_GLANCE && g_rcp.app[a].kind != (uint8_t)g_rcp_kind) { g_rcp.app[a].kind = (uint8_t)g_rcp_kind; g_rcp_sum_dirty = 1; }
        }
    }
    asb_rcp_val_t lv;
    g_rcp_level = asb_rcp_lookup(g_rcp_app_idx, g_rcp_kind, in->screen_on ? RL_LEAN : RL_OFF_SCALE, &lv);
    /* A2: the lean of a decided app outside the lab slots (Smart only) */
    g_rcp_app_front = 0; g_rcp_app_offset = 0;
    if (in->smart && in->lab_on && in->screen_on && g_rcp_level == RLV_APP && !(lv.flags & RF_LIVE)) {
        g_rcp_app_front = 1;
        g_rcp_app_offset = in->app_base_x1000 + lv.v;
    }
    /* R4: the GPU floor for the app in front */
    int gf = 0, arm = 0;
    if (in->smart && in->screen_on && in->gpu_cfg && g_rcp_app_idx >= 0 && !in->thermal && in->soc >= ASB_RCP_GPU_SOC_MIN &&
        asb_rcp_auto(&g_rcp.r4)) {
        asb_jd_app_t *a = asb_jd_find(in->app_hash, NULL, 0, 0);
        if (a && a->gstate == GS_TESTING) { arm = a->garm; gf = arm ? ASB_RCP_GPU_FLOOR_PCT : 0; }
        else {
            asb_rcp_val_t gv;
            if (asb_rcp_lookup(g_rcp_app_idx, -1, RL_GPU_FLOOR, &gv) == RLV_APP && gv.v > 0) gf = gv.v;
        }
    }
    g_rcp_gpu_arm_now = arm;
    if (gf != g_rcp_gpu_floor) { g_rcp_gpu_floor = gf; g_rcp_gpu_changed = 1; }
    asb_rcp_save(in->wall, 0);
    if (g_rcp_sum_dirty && (g_rcp_sum_ts == 0 || in->wall - g_rcp_sum_ts >= ASB_RCP_SUMMARY_S || in->wall < g_rcp_sum_ts)) {
        asb_rcp_summary_write(in->wall);
        g_rcp_sum_dirty = 0; g_rcp_sum_ts = in->wall;
    }
}

/* ---- what asbdiag and the WebUI read ---------------------------------------------------------- */
static void asb_rcp_val_str(const asb_rcp_val_t *x, char *b, size_t n) {
    if (x->src == RS_NONE) { snprintf(b, n, "-"); return; }
    snprintf(b, n, "%d:%s:%s%s%s:%u:%u", x->v, g_rcp_src_names[x->src < RS_N ? x->src : 0],
             (x->flags & RF_CONFIRMED) ? "confirmed" : "open", (x->flags & RF_MIGRATED) ? "+migrated" : "",
             (x->flags & RF_LIVE) ? "+lab_live" : "", x->ts, x->n);
}
static void asb_rcp_set_line(FILE *f, const char *what, const char *name, const asb_rcp_set_t *s) {
    char b[64];
    int any = 0;
    for (int l = 0; l < RL_N; l++) any |= s->v[l].src != RS_NONE;
    if (!any) return;
    fprintf(f, "recipe|%s|%s", what, name);
    for (int l = 0; l < RL_N; l++) {
        if (s->v[l].src == RS_NONE) continue;
        asb_rcp_val_str(&s->v[l], b, sizeof(b));
        fprintf(f, "|%s=%s", g_rcp_lever_names[l], b);
    }
    fprintf(f, "\n");
}
static int asb_rcp_apps_own(int confirmed_only) {
    int n = 0;
    for (int i = 0; i < ASB_RCP_APPS; i++) {
        const asb_rcp_app_t *ap = &g_rcp.app[i];
        if (!ap->key) continue;
        int has = 0;
        for (int l = 0; l < RL_N; l++)
            if (ap->v[l].src != RS_NONE && (!confirmed_only || (ap->v[l].flags & RF_CONFIRMED))) has = 1;
        /* an app in a lab slot has its own recipe being measured */
        if (!confirmed_only && (ap->v[RL_LEAN].flags & RF_LIVE)) has = 1;
        n += has;
    }
    return n;
}
static int asb_rcp_kinds_with(void) {
    int n = 0;
    for (int k = 0; k < RK_N; k++) {
        int has = 0;
        for (int l = 0; l < RL_N; l++) has |= asb_rcp_usable(&g_rcp.kind[k].v[l]);
        n += has;
    }
    return n;
}
static void asb_rcp_cond_str(unsigned c, char *b, size_t n) {
    static const char *const bat[3] = { "low", "mid", "high" }, *const net[4] = { "none", "wifi", "mobile", "?" },
                      *const th[4] = { "cool", "warm", "hot", "?" };
    snprintf(b, n, "charging=%u,battery=%s,net=%s,thermal=%s", c & 1u, bat[((c >> 1) & 3u) < 3 ? (c >> 1) & 3u : 2],
             net[(c >> 3) & 3u], th[(c >> 5) & 3u]);
}

static unsigned long asb_rcp_rotations(void) {
#ifdef LAB_N_OLD
    return g_lab_app_rotations;
#else
    return 0;
#endif
}
static void asb_rcp_summary_write(long wall) {
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_RCP_SUMMARY);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    char cs[96];
    asb_rcp_cond_str(g_rcp_cond, cs, sizeof(cs));
    fprintf(f, "# Smart V8 situations and recipes: value:source:confirmed[+migrated][+lab_live]:when:evidence\n");
    fprintf(f, "situation|kind=%s|app=%d|%s|level=%s|multi=%s|demanding=%s\n", g_rcp_kind >= 0 ? g_rcp_kind_names[g_rcp_kind] : "-",
            g_rcp_app_idx, cs, g_rcp_level_names[g_rcp_level & 3], g_rcp_multi_names[g_rcp_multi > 0 && g_rcp_multi < 5 ? g_rcp_multi : 0],
            g_rcp_multi && g_rcp_multi_pkg[0] ? g_rcp_multi_pkg : "-");
    fprintf(f, "rsum|apps_own=%d|apps_confirmed=%d|kinds=%d|migrated_ts=%u|migrated_lab=%u|migrated_records=%u|load=%d|rotated=%lu|rechecks=%u|smooth_held=%u|fb_skipped=%u\n",
            asb_rcp_apps_own(0), asb_rcp_apps_own(1), asb_rcp_kinds_with(), g_rcp.migrated_ts, g_rcp.mig_lab, g_rcp.mig_rec,
            g_rcp_load_rc, asb_rcp_rotations(), g_rcp.rechecks, g_rcp.smooth_held, g_rcp.fb_skipped);
    for (int i = 0; i < ASB_RCP_APPS; i++) {
        const asb_rcp_app_t *ap = &g_rcp.app[i];
        if (!ap->key) continue;
        char nm[96];
        snprintf(nm, sizeof(nm), "%s#%u#%s", ap->pkg, (unsigned)ap->rank, ap->kind < RK_N ? g_rcp_kind_names[ap->kind] : "-");
        asb_rcp_set_t s;
        memcpy(s.v, ap->v, sizeof(s.v));
        int any = 0;
        for (int l = 0; l < RL_N; l++) any |= s.v[l].src != RS_NONE;
        if (any) asb_rcp_set_line(f, "app", nm, &s);
        else fprintf(f, "recipe|app|%s|lean=%s\n", nm, (ap->v[RL_LEAN].flags & RF_LIVE) ? "measuring:lab:open+lab_live:0:0" : "-");
    }
    for (int i = 0; i < ASB_RCP_APPS; i++)
        if (g_rcp.app[i].key && g_rcp.app[i].tpoint) fprintf(f, "tpoint|%s|%u\n", g_rcp.app[i].pkg, (unsigned)g_rcp.app[i].tpoint);
    for (int k = 0; k < RK_N; k++) asb_rcp_set_line(f, "kind", g_rcp_kind_names[k], &g_rcp.kind[k]);
    asb_rcp_set_line(f, "general", "cells", &g_rcp.general);
    for (int i = 0; i < ASB_RCP_DIAG; i++) {
        const asb_jd_app_t *a = &g_rcp.jd[i];
        if (!a->hash) continue;
        fprintf(f, "jdiag|%s|windows=%u|janky=%u", a->pkg, a->windows, a->janky);
        for (int c = 0; c < JD_N; c++) fprintf(f, "|%s=%u", g_jd_names[c], a->cause[c]);
        fprintf(f, "|early=%u/%u|lsposed=%u|verdict=%s|gpu=%s\n", a->early_janky, a->early_n, a->lsp,
                a->verdict < JD_N ? g_jd_names[a->verdict] : "-", g_gs_names[a->gstate < 5 ? a->gstate : 0]);
    }
    fprintf(f, "jdtotal");
    for (int c = 0; c < JD_N; c++) fprintf(f, "|%s=%u", g_jd_names[c], g_rcp.jd_total[c]);
    fprintf(f, "\n");
    fprintf(f, "r4|mode=%s|days=%u|would=%u|tests=%u|kept=%u|not_helped=%u|guard_power=%u|guard_heat=%u|floor_pct=%d|now=%d\n",
            asb_rcp_mode(&g_rcp.r4, g_jd_cfg_gpu), g_rcp.r4.days, g_rcp.r4.would, g_rcp.r4_tests, g_rcp.r4_kept, g_rcp.r4_not,
            g_rcp.r4_guard_power, g_rcp.r4_guard_heat, ASB_RCP_GPU_FLOOR_PCT, g_rcp_gpu_floor);
    fprintf(f, "r11|mode=%s|days=%u|would=%u|acted=%u|lift=%u|glance=%u\n", asb_rcp_mode(&g_rcp.r11, g_rcp_transfer_cfg),
            g_rcp.r11.days, g_rcp.r11.would, g_rcp.r11.acted, g_rcp.r11_lift, g_rcp.r11_glance);
    if (g_rcp_event[0]) fprintf(f, "last=%s\n", g_rcp_event);
    (void)wall;
    fclose(f);
    rename(tmp, ASB_RCP_SUMMARY);
}

/* The governor's state file. */
static void asb_rcp_state(FILE *f, int gpu_cfg, int transfer_cfg) {
    char cs[96];
    asb_rcp_cond_str(g_rcp_cond, cs, sizeof(cs));
    fprintf(f, "rcp_kind=%s\nrcp_app=%d\nrcp_cond=%s\nrcp_level=%s\nrcp_apps_own=%d\nrcp_apps_confirmed=%d\nrcp_kinds=%d\n"
               "rcp_app_front=%d\nrcp_app_offset=%d\nrcp_migrated_ts=%u\nrcp_load=%d\n",
            g_rcp_kind >= 0 ? g_rcp_kind_names[g_rcp_kind] : "-", g_rcp_app_idx, cs, g_rcp_level_names[g_rcp_level & 3],
            asb_rcp_apps_own(0), asb_rcp_apps_own(1), asb_rcp_kinds_with(), g_rcp_app_front, g_rcp_app_offset,
            g_rcp.migrated_ts, g_rcp_load_rc);
    fprintf(f, "rcp_multi=%s\n", g_rcp_multi_names[g_rcp_multi > 0 && g_rcp_multi < 5 ? g_rcp_multi : 0]);
    fprintf(f, "jd_total=");
    for (int c = 0; c < JD_N; c++) fprintf(f, "%s%s:%u", c ? "," : "", g_jd_names[c], g_rcp.jd_total[c]);
    fprintf(f, "\njd_smooth_held=%u\njd_fb_skipped=%u\n", g_rcp.smooth_held, g_rcp.fb_skipped);
    fprintf(f, "gpu_floor_mode=%s\ngpu_floor_days=%u\ngpu_floor_would=%u\ngpu_floor_tests=%u\ngpu_floor_kept=%u\ngpu_floor_now=%d\n",
            asb_rcp_mode(&g_rcp.r4, gpu_cfg), g_rcp.r4.days, g_rcp.r4.would, g_rcp.r4_tests, g_rcp.r4_kept, g_rcp_gpu_floor);
    fprintf(f, "recipe_transfer_mode=%s\nrecipe_transfer_days=%u\nrecipe_transfer_would=%u\nrecipe_transfer_acted=%u\n",
            asb_rcp_mode(&g_rcp.r11, transfer_cfg), g_rcp.r11.days, g_rcp.r11.would, g_rcp.r11.acted);
}

#endif
