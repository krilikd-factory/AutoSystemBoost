/* Smart V8 stage 3 (T8, T9, T11): two apps on screen, background windows, restart loops.
 *
 *  - T8 COMPOUND SCENARIOS: split screen, a floating (freeform) window, picture in picture.
 *    The top-app cgroup already tells when it holds more than one app (asb_smart.h records the
 *    packages when it cannot name a single owner); only then, on that app switch and at most
 *    every ten minutes, within the fork budget, `asb_multitask.sh win` reads the visible tasks
 *    from dumpsys once and says which kind it is. Nothing polls. The situation layer gets a
 *    kind of its own (RK_MULTI "multi_window", asb_recipe.h) with the more demanding of the
 *    two apps; a navigation app on screen next to another one counts as navigation for the
 *    no-experiment gate; music playing with two apps on screen is shown. Device check pending:
 *    a PiP window whose app is not in top-app is not seen.
 *  - T9 BACKGROUND WINDOWS: a heavy app in front (a game, the camera, a sustained load) - the
 *    background tier would get less CPU (uclamp.max 20, never below the 18 the writer itself
 *    keeps as a working floor); charging with the screen off while a dexopt job compiles - the
 *    deep-idle clamp of the background tier would open to the profiles' own floor (25), so the
 *    job finishes on the charger instead of later on battery. Nothing is started. The writer is
 *    the only owner of cpu.uclamp.max: Smart chooses the value, the governor's caps carry it, the
 *    writer writes and reads it back. Class "background", authority ASK: report only for 14
 *    days, then smart_background=2 is the user's yes. Never raised under a thermal cap or the
 *    cooldown. Guard (G3): warm returns must not drop - a breach stops it for 14 days.
 *  - T11 RESTART LOOPS: the background starts the Zygisk guard already counts (its history
 *    file, the ledger) - `asb_multitask.sh loops` (also inside the rare screen-off scan) lists
 *    the apps that start themselves in the background most. User apps outside the working set
 *    become R5 candidates (stage 4) through asb_bl_candidate() and /dev/.asb/smart_r5_candidates;
 *    system apps are only shown. Report only: nothing here restricts anything. */
#ifndef ASB_COMPOUND_H
#define ASB_COMPOUND_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "asb_guard.h"
#include "asb_memory.h"
#include "asb_noexp.h"

#ifndef ASB_CP_WIN_FILE
#define ASB_CP_WIN_FILE    "/dev/.asb/mt_win.txt"
#endif
#ifndef ASB_BL_FILE
#define ASB_BL_FILE        "/data/adb/asb/smart_bg_loops.txt"
#endif
#ifndef ASB_BL_R5_FILE
#define ASB_BL_R5_FILE     "/dev/.asb/smart_r5_candidates"
#endif
#ifndef ASB_BG_FILE
#define ASB_BG_FILE        "/data/adb/asb/smart_background.bin"
#endif
#ifndef ASB_BG_SUMMARY
#define ASB_BG_SUMMARY     "/dev/.asb/smart_background.txt"
#endif

#define ASB_BG_MAGIC       0x41534247u   /* "ASBG" */
#define ASB_BG_VERSION     1u
#define ASB_BG_SAVE_S      3600
#define ASB_BG_SUM_S       60
#define ASB_CP_ASK_GAP_S   600           /* one dumpsys read at most every ten minutes */
#define ASB_CP_WIN_FRESH_S 900
#define ASB_CP_SEEN_S      30            /* the cgroup's multi answer counts this long */
#define ASB_BW_CAP         20            /* heavy app in front: the background tier's ceiling */
#define ASB_BW_LIFT        25            /* charging, screen off, a job runs: the profiles' own floor */
#define ASB_BW_JOB_S       60            /* the dexopt check at most once a minute */
#define ASB_BW_HOLD_S      (14L * 86400)
#define ASB_BL_MAX         8
#define ASB_BL_MIN         30            /* background starts before an app is a loop candidate ... */
#define ASB_BL_DAY_X10     100           /* ... and at least 10 a day */
#define ASB_BL_READ_S      60

enum { CP_NONE = 0, CP_SPLIT, CP_FREEFORM, CP_PIP, CP_MULTI, CP_N };
static const char *const g_cp_names[CP_N] = { "none", "split", "freeform", "pip", "multi" };
enum { BW_NONE = 0, BW_HEAVY_FG, BW_LET_FINISH, BW_N };
static const char *const g_bw_names[BW_N] = { "none", "heavy_foreground", "let_finish" };

typedef struct {
    uint32_t magic, version, size, created_ts;
    uint32_t days, last_day, act_since, hold_until;
    int32_t  guard, pad0;
    uint32_t guard_ts, pad1;
    asb_mem_cnt_t base;                       /* T1 counters when T9 first acted */
    uint32_t cp_events[CP_N], cp_secs[CP_N], cp_audio_s, cp_nav_s, cp_asks, cp_wins;
    uint32_t bw_would_s[BW_N], bw_acted_s[BW_N], bw_events[BW_N], bw_jobs;
    uint32_t bl_reads, bl_cands;
} asb_bg_store_t;

/* T8 input (the governor fills it from asb_smart.h's record of the cgroup). */
typedef struct {
    int         screen_on, music;
    const char *front_pkg;
    uint64_t    front_hash;
    unsigned long multi_seq, one_seq;         /* g_topapp_multi_seq / g_topapp_one_seq */
    int         multi_n;
    const char *multi_pkg[3];
    long        wall;
} asb_cp_in_t;

/* T9 input. */
typedef struct {
    int  cfg, smart, screen_on, charging, thermal;
    int  heavy_fg;          /* a game, the camera, or a heavy / sustained load in front */
    int  deep_idle;         /* the governor's deep idle (the writer clamps the background tier) */
    int  bg_now;            /* the background tier the profile gives now (uclamp.max %) */
    int  ahead;             /* Smart V8 stage 5: a heavy habit is due (U4) or the morning window (A10) -
                             * background work is let finish with the screen off, charger or not */
    long wall;
} asb_bw_in_t;

static asb_bg_store_t g_bg;
static int  g_bg_loaded = 0, g_bg_dirty = 0, g_bg_sum_dirty = 1;
static long g_bg_saved_ts = 0, g_bg_sum_ts = 0;
/* T8 */
static int  g_cp_kind = CP_NONE, g_cp_n = 0, g_cp_audio = 0, g_cp_nav = 0, g_cp_last_multi = 0;
static char g_cp_pkg[4][64], g_cp_demanding[64];
static unsigned long g_cp_mseq = 0, g_cp_oseq = 0;
static long g_cp_multi_wall = 0, g_cp_tick_wall = 0, g_cp_ask_ts = 0, g_cp_win_mtime = -1, g_cp_win_at = 0;
static uint64_t g_cp_front = 0;
static int  g_cp_win_kind = CP_NONE, g_cp_win_n = 0;
static char g_cp_win_pkg[4][64];
static void (*g_cp_ask)(const char *args) = NULL;          /* the governor: asb_multitask.sh, fork budget */
static int  (*g_cp_hint_fn)(const char *pkg) = NULL;       /* the governor: asb_smart_app_hint_from_pkg */
/* T9 */
static int  g_bw_cfg = 1, g_bw_mode_now = MM_REPORT, g_bw_state = BW_NONE, g_bw_apply = BW_NONE, g_bw_value = 0;
static int  g_bw_changed = 0, g_bw_job = 0;
static long g_bw_tick_wall = 0, g_bw_job_ts = 0;
static int  (*g_bw_job_fn)(long wall) = NULL;              /* a dexopt compile running (asb_pidscan.h) */
static int  g_bw_g3 = -1;
/* T11 */
typedef struct { char pkg[64]; long bg; long days10; int system; int why; } asb_bl_ent_t;
enum { BL_CAND = 0, BL_SYSTEM, BL_WS, BL_BELOW };
static const char *const g_bl_why[4] = { "candidate", "system_app", "working_set", "below_threshold" };
static asb_bl_ent_t g_bl[ASB_BL_MAX];
static int  g_bl_n = 0, g_bl_cands = 0;
static long g_bl_mtime = -1, g_bl_read_ts = 0, g_bl_at = 0;
static char g_bl_src[16] = "none";

/* ---- store ------------------------------------------------------------------------------------ */
static void asb_bg_init(long wall) {
    memset(&g_bg, 0, sizeof(g_bg));
    g_bg.magic = ASB_BG_MAGIC; g_bg.version = ASB_BG_VERSION; g_bg.size = (uint32_t)sizeof(g_bg);
    g_bg.created_ts = (uint32_t)(wall > 0 ? wall : 0);
    g_bg.guard = -1;
}
static int asb_bg_save(long wall, int force) {
    if (!g_bg_loaded) return -1;
    if (!force && (!g_bg_dirty || (g_bg_saved_ts && wall - g_bg_saved_ts < ASB_BG_SAVE_S && wall >= g_bg_saved_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_BG_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_bg, sizeof(g_bg), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_BG_FILE) != 0) { remove(tmp); return -1; }
    g_bg_dirty = 0; g_bg_saved_ts = wall;
    return 0;
}
static int asb_bg_load(long wall) {
    if (g_bg_loaded) return 0;
    g_bg_loaded = 1;
    static asb_bg_store_t s;
    FILE *f = fopen(ASB_BG_FILE, "rb");
    int rc = 1;
    if (f) {
        if (fread(&s, sizeof(s), 1, f) == 1 && s.magic == ASB_BG_MAGIC && s.version == ASB_BG_VERSION && s.size == sizeof(s)) {
            g_bg = s; rc = 0;
        } else rc = 2;
        fclose(f);
    }
    if (rc) { asb_bg_init(wall); g_bg_dirty = 1; }
    g_bw_g3 = asb_g3_lever("background_windows", G3C_BACKGROUND);
    return rc;
}

/* ---- T8: two apps on screen ------------------------------------------------------------------- */
static int asb_cp_mode_of(const char *m) {
    if (!strcmp(m, "split")) return CP_SPLIT;
    if (!strcmp(m, "freeform")) return CP_FREEFORM;
    if (!strcmp(m, "pip")) return CP_PIP;
    return CP_NONE;
}
/* The answer of `asb_multitask.sh win`: "at=<epoch>" and "task|<mode>|<pkg>" (visible tasks). */
static void asb_cp_win_read(void) {
    struct stat st;
    if (stat(ASB_CP_WIN_FILE, &st) != 0) { g_cp_win_mtime = -1; g_cp_win_kind = CP_NONE; g_cp_win_n = 0; g_cp_win_at = 0; return; }
    if ((long)st.st_mtime == g_cp_win_mtime) return;
    g_cp_win_mtime = (long)st.st_mtime;
    g_cp_win_kind = CP_NONE; g_cp_win_n = 0; g_cp_win_at = 0;
    FILE *f = fopen(ASB_CP_WIN_FILE, "r");
    if (!f) return;
    char line[160];
    int has[CP_N] = { 0 };
    while (fgets(line, sizeof(line), f)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!strncmp(line, "at=", 3)) { g_cp_win_at = strtol(line + 3, NULL, 10); continue; }
        if (strncmp(line, "task|", 5)) continue;
        char *m = line + 5, *p = strchr(m, '|');
        if (!p) continue;
        *p++ = 0;
        if (!asb_mem_pkg_ok(p)) continue;
        int k = asb_cp_mode_of(m);
        has[k]++;
        if (g_cp_win_n < 4) asb_mm_cpy(g_cp_win_pkg[g_cp_win_n++], p, sizeof(g_cp_win_pkg[0]));
    }
    fclose(f);
    g_cp_win_kind = has[CP_PIP] ? CP_PIP : has[CP_FREEFORM] ? CP_FREEFORM : has[CP_SPLIT] ? CP_SPLIT : CP_NONE;
}
static int asb_cp_has(const char *p) {
    for (int i = 0; i < g_cp_n; i++) if (!strcmp(g_cp_pkg[i], p)) return 1;
    return 0;
}
static void asb_cp_add(const char *p) {
    if (!p || !asb_mem_pkg_ok(p) || asb_cp_has(p) || g_cp_n >= 4) return;
    asb_mm_cpy(g_cp_pkg[g_cp_n++], p, sizeof(g_cp_pkg[0]));
}

static void asb_cp_tick(const asb_cp_in_t *in) {
    if (!in) return;
    long wall = in->wall;
    long dt = g_cp_tick_wall > 0 && wall >= g_cp_tick_wall ? wall - g_cp_tick_wall : 0;
    if (dt > 10) dt = 10;
    g_cp_tick_wall = wall;
    /* which answer the cgroup gave last: several packages, or one owner */
    int mchg = in->multi_seq != g_cp_mseq, ochg = in->one_seq != g_cp_oseq;
    g_cp_mseq = in->multi_seq; g_cp_oseq = in->one_seq;
    if (mchg && !ochg) { g_cp_last_multi = 1; g_cp_multi_wall = wall; }
    else if (ochg && !mchg) g_cp_last_multi = 0;
    else if (mchg) g_cp_multi_wall = wall;
    int prev = g_cp_kind;
    int multi = in->screen_on && g_cp_last_multi && in->multi_n >= 2 && g_cp_multi_wall > 0 && wall - g_cp_multi_wall <= ASB_CP_SEEN_S;
    g_cp_n = 0;
    if (multi) {
        for (int i = 0; i < in->multi_n && i < 3; i++) asb_cp_add(in->multi_pkg[i]);
        if (in->front_pkg && *in->front_pkg) asb_cp_add(in->front_pkg);
        int kind = CP_MULTI;
        asb_cp_win_read();
        if (g_cp_win_kind != CP_NONE && g_cp_win_at > 0 && wall >= g_cp_win_at && wall - g_cp_win_at <= ASB_CP_WIN_FRESH_S) {
            int ov = 0;
            for (int i = 0; i < g_cp_win_n; i++) ov |= asb_cp_has(g_cp_win_pkg[i]);
            if (ov) kind = g_cp_win_kind;
        }
        /* one dumpsys read when the compound appears or the app in front changes, rarely */
        if ((prev == CP_NONE || in->front_hash != g_cp_front) && g_cp_ask &&
            (!g_cp_ask_ts || wall - g_cp_ask_ts >= ASB_CP_ASK_GAP_S || wall < g_cp_ask_ts)) {
            g_cp_ask_ts = wall;
            g_cp_ask("win");
            g_bg.cp_asks++; g_bg_dirty = 1;
        }
        g_cp_kind = kind;
    } else g_cp_kind = CP_NONE;
    g_cp_front = in->front_hash;
    /* the more demanding app (its hint; the app in front on a tie) */
    g_cp_demanding[0] = 0;
    g_cp_nav = 0;
    if (g_cp_kind != CP_NONE) {
        int best = -1;
        for (int i = 0; i < g_cp_n; i++) {
            int h = g_cp_hint_fn ? g_cp_hint_fn(g_cp_pkg[i]) : 0;
            int front = in->front_pkg && !strcmp(in->front_pkg, g_cp_pkg[i]);
            if (h > best || (h == best && front)) { best = h; asb_mm_cpy(g_cp_demanding, g_cp_pkg[i], sizeof(g_cp_demanding)); }
            if (asb_noexp_pkg_nav(g_cp_pkg[i])) g_cp_nav = 1;
        }
    }
    g_cp_audio = g_cp_kind != CP_NONE && in->music;
    if (g_cp_kind != prev) {
        if (g_cp_kind != CP_NONE) g_bg.cp_events[g_cp_kind]++;
        g_bg_dirty = 1; g_bg_sum_dirty = 1;
    }
    if (in->screen_on && dt > 0) {
        g_bg.cp_secs[g_cp_kind] += (uint32_t)dt;
        if (g_cp_audio) g_bg.cp_audio_s += (uint32_t)dt;
        if (g_cp_nav) g_bg.cp_nav_s += (uint32_t)dt;
    }
}
/* For the recipe layer: the compound kind (0 none) and the more demanding app. */
__attribute__((unused))
static int asb_cp_kind(void) { return g_cp_kind; }

/* ---- T9: background windows -------------------------------------------------------------------- */
static int asb_bw_mode(int cfg) {
    if (cfg <= 0) return MM_OFF;
    if (g_bg.days < ASB_MEM_REPORT_DAYS) return MM_REPORT;
    return cfg >= 2 ? MM_ACT : MM_ASK;
}
static void asb_bw_tick(const asb_bw_in_t *in) {
    if (!g_bg_loaded || !in) return;
    long wall = in->wall;
    long dt = g_bw_tick_wall > 0 && wall >= g_bw_tick_wall ? wall - g_bw_tick_wall : 0;
    if (dt > 10) dt = 10;
    g_bw_tick_wall = wall;
    g_bw_cfg = in->cfg;
    if (in->cfg > 0 && in->smart) {
        uint32_t d = asb_mem_day(wall);
        if (d != g_bg.last_day) { g_bg.last_day = d; g_bg.days++; g_bg_dirty = 1; g_bg_sum_dirty = 1; }
    }
    int mode = asb_bw_mode(in->cfg);
    if (mode != g_bw_mode_now) { g_bw_mode_now = mode; g_bg_sum_dirty = 1; }
    /* a dexopt compile: looked for only while it could matter, at most once a minute */
    if (!in->screen_on && ((in->charging && in->deep_idle) || in->ahead)) {
        if (!g_bw_job_ts || wall - g_bw_job_ts >= ASB_BW_JOB_S || wall < g_bw_job_ts) {
            g_bw_job_ts = wall;
            int j = g_bw_job_fn ? g_bw_job_fn(wall) : 0;
            if (j && !g_bw_job) { g_bg.bw_jobs++; g_bg_dirty = 1; }
            g_bw_job = j;
        }
    } else g_bw_job = 0;
    int st = BW_NONE, val = 0;
    if (in->cfg > 0 && in->smart) {
        if (in->screen_on && in->heavy_fg && in->bg_now > ASB_BW_CAP) { st = BW_HEAVY_FG; val = ASB_BW_CAP; }
        else if (!in->screen_on && ((in->charging && in->deep_idle) || in->ahead) && g_bw_job && !in->thermal && in->bg_now > 0 && in->bg_now < ASB_BW_LIFT) {
            st = BW_LET_FINISH; val = ASB_BW_LIFT;
        }
    }
    if (g_bg.hold_until && (wall >= (long)g_bg.hold_until || (long)g_bg.hold_until - wall > ASB_BW_HOLD_S)) {
        g_bg.hold_until = 0; g_bg.base = asb_mem_cnt_now(0); g_bg_dirty = 1;
    }
    int held = g_bg.hold_until != 0;
    if (st != g_bw_state) {
        if (st != BW_NONE) g_bg.bw_events[st]++;
        g_bw_state = st; g_bg_dirty = 1; g_bg_sum_dirty = 1;
    }
    int act = st != BW_NONE && mode == MM_ACT && !held;
    if (act && !g_bg.act_since) { g_bg.act_since = (uint32_t)wall; g_bg.base = asb_mem_cnt_now(0); g_bg_dirty = 1; }
    int ap = act ? st : BW_NONE, av = act ? val : 0;
    if (ap != g_bw_apply || av != g_bw_value) { g_bw_apply = ap; g_bw_value = av; g_bw_changed = 1; }
    if (dt > 0 && st != BW_NONE) {
        g_bg.bw_would_s[st] += (uint32_t)dt;
        if (act) g_bg.bw_acted_s[st] += (uint32_t)dt;
    }
    /* G3 once it has acted: warm returns since against everything before */
    if (g_bg.act_since && !held && (g_bg.bw_acted_s[BW_HEAVY_FG] + g_bg.bw_acted_s[BW_LET_FINISH]) > 0) {
        asb_g3_read_t b, n;
        asb_g3_unknown(&b); asb_g3_unknown(&n);
        asb_mem_cnt_t c = asb_mem_cnt_now(0);
        b.warm = (long)g_bg.base.warm; b.cold = (long)g_bg.base.cold;
        n.warm = (long)c.warm; n.cold = (long)c.cold;
        int g = asb_g3_judge(g_bw_g3, &b, &b, &n, wall);
        if (g >= 0) {
            g_bg.guard = g; g_bg.guard_ts = (uint32_t)wall; g_bg.hold_until = (uint32_t)(wall + ASB_BW_HOLD_S);
            g_bw_apply = BW_NONE; g_bw_value = 0; g_bw_changed = 1;
            g_bg_dirty = 1; g_bg_sum_dirty = 1;
        }
    }
}

/* ---- T11: restart loops ------------------------------------------------------------------------- */
/* The list `asb_multitask.sh loops` writes: "at=", "src=", "days10=", "loop|pkg|bg_starts|system". */
static void asb_bl_r5_write(void) {
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_BL_R5_FILE);
    if (!g_bl_cands) { remove(ASB_BL_R5_FILE); return; }
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    for (int i = 0; i < g_bl_n; i++)
        if (g_bl[i].why == BL_CAND) fprintf(f, "%s|%ld|%ld\n", g_bl[i].pkg, g_bl[i].bg, g_bl[i].days10 > 0 ? g_bl[i].bg * 100 / g_bl[i].days10 : -1);
    if (fclose(f) != 0 || rename(tmp, ASB_BL_R5_FILE) != 0) remove(tmp);
}
static void asb_bl_classify(void) {
    g_bl_cands = 0;
    for (int i = 0; i < g_bl_n; i++) {
        asb_bl_ent_t *e = &g_bl[i];
        long per_day_x10 = e->days10 > 0 ? e->bg * 100 / e->days10 : -1;
        if (e->system) e->why = BL_SYSTEM;
        else if (asb_ws_member(e->pkg)) e->why = BL_WS;
        else if (e->bg < ASB_BL_MIN || (per_day_x10 >= 0 && per_day_x10 < ASB_BL_DAY_X10)) e->why = BL_BELOW;
        else { e->why = BL_CAND; g_bl_cands++; }
    }
}
static void asb_bl_read(long wall) {
    if (g_bl_read_ts && wall - g_bl_read_ts < ASB_BL_READ_S && wall >= g_bl_read_ts) return;
    g_bl_read_ts = wall > 0 ? wall : 1;
    struct stat st;
    long mt = stat(ASB_BL_FILE, &st) == 0 ? (long)st.st_mtime : -1;
    int old = g_bl_cands;
    char oldc[ASB_BL_MAX][64];
    for (int i = 0; i < ASB_BL_MAX; i++) oldc[i][0] = 0;
    for (int i = 0, k = 0; i < g_bl_n; i++) if (g_bl[i].why == BL_CAND) asb_mm_cpy(oldc[k++], g_bl[i].pkg, 64);
    int reread = mt != g_bl_mtime;
    if (reread) {
        g_bl_mtime = mt;
        g_bl_n = 0; g_bl_at = 0;
        snprintf(g_bl_src, sizeof(g_bl_src), "none");
        long days10 = 0;
        FILE *f = mt >= 0 ? fopen(ASB_BL_FILE, "r") : NULL;
        if (f) {
            char line[200];
            while (fgets(line, sizeof(line), f)) {
                line[strcspn(line, "\r\n")] = 0;
                if (!strncmp(line, "at=", 3)) { g_bl_at = strtol(line + 3, NULL, 10); continue; }
                if (!strncmp(line, "src=", 4)) {
                    const char *v = line + 4;
                    if (!strcmp(v, "history") || !strcmp(v, "ledger") || !strcmp(v, "none")) asb_mm_cpy(g_bl_src, v, sizeof(g_bl_src));
                    continue;
                }
                if (!strncmp(line, "days10=", 7)) { days10 = strtol(line + 7, NULL, 10); continue; }
                if (strncmp(line, "loop|", 5) || g_bl_n >= ASB_BL_MAX) continue;
                char *p = line + 5, *b = strchr(p, '|');
                if (!b) continue;
                *b++ = 0;
                char *sy = strchr(b, '|');
                if (!sy || !asb_mem_pkg_ok(p)) continue;
                *sy++ = 0;
                asb_bl_ent_t *e = &g_bl[g_bl_n++];
                asb_mm_cpy(e->pkg, p, sizeof(e->pkg));
                e->bg = strtol(b, NULL, 10);
                e->days10 = days10;
                e->system = atoi(sy) ? 1 : 0;
            }
            fclose(f);
            g_bg.bl_reads++; g_bg_dirty = 1;
        }
    }
    asb_bl_classify();
    int same = old == g_bl_cands;
    for (int i = 0, k = 0; same && i < g_bl_n; i++) if (g_bl[i].why == BL_CAND) same = !strcmp(oldc[k++], g_bl[i].pkg);
    if (!same || reread) { g_bg.bl_cands = (uint32_t)g_bl_cands; g_bg_sum_dirty = 1; }
    if (!same) asb_bl_r5_write();
}
/* R5's query (stage 4): 1 when the app restarts itself in the background often enough to be a
 * candidate - a user app outside the working set. Never a decision by itself. */
__attribute__((unused))
static int asb_bl_candidate(const char *pkg) {
    if (!pkg) return 0;
    for (int i = 0; i < g_bl_n; i++) if (g_bl[i].why == BL_CAND && !strcmp(g_bl[i].pkg, pkg)) return 1;
    return 0;
}

/* ---- one tick, the summary, the state ------------------------------------------------------------ */
static void asb_bg_summary_write(long wall);
static void asb_bg_tick(const asb_cp_in_t *cp, const asb_bw_in_t *bw) {
    if (!g_bg_loaded) return;
    long wall = bw ? bw->wall : cp ? cp->wall : 0;
    if (cp) asb_cp_tick(cp);
    if (bw) asb_bw_tick(bw);
    asb_bl_read(wall);
    asb_bg_save(wall, 0);
    if (g_bg_sum_dirty && (!g_bg_sum_ts || wall - g_bg_sum_ts >= ASB_BG_SUM_S || wall < g_bg_sum_ts)) {
        asb_bg_summary_write(wall);
        g_bg_sum_dirty = 0; g_bg_sum_ts = wall;
    }
}

static void asb_bg_summary_write(long wall) {
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_BG_SUMMARY);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    fprintf(f, "# Smart V8 stage 3: two apps on screen (T8), background windows (T9), restart loops (T11); report first\n");
    fprintf(f, "compound|now=%s|apps=", g_cp_names[g_cp_kind]);
    for (int i = 0; i < g_cp_n && g_cp_kind != CP_NONE; i++) fprintf(f, "%s%s", i ? "," : "", g_cp_pkg[i]);
    fprintf(f, "%s|demanding=%s|audio=%d|nav=%d|asks=%u|events=", g_cp_kind == CP_NONE ? "-" : "", g_cp_demanding[0] ? g_cp_demanding : "-",
            g_cp_audio, g_cp_nav, g_bg.cp_asks);
    for (int k = 1; k < CP_N; k++) fprintf(f, "%s%s:%u", k > 1 ? "," : "", g_cp_names[k], g_bg.cp_events[k]);
    fprintf(f, "|secs=");
    for (int k = 0; k < CP_N; k++) fprintf(f, "%s%s:%u", k ? "," : "", g_cp_names[k], g_bg.cp_secs[k]);
    fprintf(f, "|audio_s=%u|nav_s=%u\n", g_bg.cp_audio_s, g_bg.cp_nav_s);
    fprintf(f, "bw|mode=%s|cfg=%d|days=%u|need_days=%u|now=%s|apply=%s|value=%d|cap=%d|lift=%d|jobs=%u|guard=%s|guard_ts=%u|hold_until=%u\n",
            g_mm_names[g_bw_mode_now & 3], g_bw_cfg, g_bg.days, ASB_MEM_REPORT_DAYS, g_bw_names[g_bw_state], g_bw_names[g_bw_apply], g_bw_value,
            ASB_BW_CAP, ASB_BW_LIFT, g_bg.bw_jobs, g_bg.guard >= 0 && g_bg.guard < G3_N ? g_g3_names[g_bg.guard] : "-", g_bg.guard_ts, g_bg.hold_until);
    for (int k = 1; k < BW_N; k++)
        fprintf(f, "bwsec|%s|events=%u|would_s=%u|acted_s=%u\n", g_bw_names[k], g_bg.bw_events[k], g_bg.bw_would_s[k], g_bg.bw_acted_s[k]);
    fprintf(f, "loops|src=%s|at=%ld|n=%d|candidates=%d|min=%d|per_day=%d\n", g_bl_src, g_bl_at, g_bl_n, g_bl_cands, ASB_BL_MIN, ASB_BL_DAY_X10 / 10);
    for (int i = 0; i < g_bl_n; i++)
        fprintf(f, "loop|%s|%ld|%ld|%d|%s\n", g_bl[i].pkg, g_bl[i].bg, g_bl[i].days10, g_bl[i].system, g_bl_why[g_bl[i].why & 3]);
    (void)wall;
    fclose(f);
    rename(tmp, ASB_BG_SUMMARY);
}

static void asb_bg_state(FILE *f) {
    fprintf(f, "cp_kind=%s\ncp_apps=%d\ncp_demanding=%s\ncp_audio=%d\ncp_nav=%d\ncp_asks=%u\n", g_cp_names[g_cp_kind],
            g_cp_kind != CP_NONE ? g_cp_n : 0, g_cp_demanding[0] ? g_cp_demanding : "-", g_cp_audio, g_cp_nav, g_bg.cp_asks);
    fprintf(f, "bw_mode=%s\nbw_days=%u\nbw_now=%s\nbw_apply=%s\nbw_value=%d\nbw_would_s=%u\nbw_acted_s=%u\nbw_hold_until=%u\n",
            g_mm_names[g_bw_mode_now & 3], g_bg.days, g_bw_names[g_bw_state], g_bw_names[g_bw_apply], g_bw_value,
            g_bg.bw_would_s[BW_HEAVY_FG] + g_bg.bw_would_s[BW_LET_FINISH], g_bg.bw_acted_s[BW_HEAVY_FG] + g_bg.bw_acted_s[BW_LET_FINISH],
            g_bg.hold_until);
    fprintf(f, "bl_src=%s\nbl_loops=%d\nbl_candidates=%d\n", g_bl_src, g_bl_n, g_bl_cands);
}

#endif
