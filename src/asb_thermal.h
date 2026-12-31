/* Smart V8 stage 6 (A6/R10, A7): the sustainable point of each game, and the thermal budget.
 *
 * A6/R10 THE SUSTAINABLE POINT. A game that runs flat out heats the phone until the thermal veto
 * (or the vendor's own limit) cuts in - usually in the second half of the session, where the
 * frame rate then falls in steps. Running a little under the profile's own ceiling from the start
 * can hold the temperature for the whole session instead, with the same average frame rate and
 * fewer drops. Per game (a game of the table in asb_smart.h, or two minutes in the GAMING state)
 * this layer learns:
 *   - its habitual session length (decayed per session; until three sessions the trusted U4 heavy
 *     habit's run of half-hours from now, else 30 minutes);
 *   - per point (0 = the profile's own ceiling, 1..3 = 8 % lower CPU ceilings and GPU ceiling per
 *     step, never under the floors in force) the sessions, those cut by the thermal veto, the share
 *     of frame-rate drops in the first and the second half of the session (a sample under 85 % of
 *     the session's own 90th percentile, from the panel's measured_fps every 5 s), the mean frame
 *     rate and the peak temperature;
 *   - the point it wants: a session the veto cut before the habitual length (or whose thermal
 *     budget fell short of the rest of the habit) asks one step lower; three cool sessions in a
 *     row (peak 4 C under the line, not on a hot day) one step back up - never above the
 *     profile's own ceiling.
 * The verdict (R10) compares the point with the profile's own ceiling once each has three
 * sessions: "fewer_drops_same_average" (the mean within 5 % and 2.0 points fewer drops in the
 * second half), "lower_average" (the point costs frames: it steps back), "no_difference", or
 * "needs_sessions". Nothing claims a gain before that.
 * The decided point is kept in the game's own recipe (asb_recipe.h, the app's `tpoint`, no new
 * store layout) and in this layer's table for the learning; the writer gets it as a min() on the
 * caps in force after every other trim - it only ever LOWERS, never under a floor, never raises
 * anything, and the thermal veto, the cap and the cooldown keep doing their own work on top.
 * Authority (desk class "thermal", smart_thermal_point): report only for 14 days, then autopilot
 * per game within the G4 daily limit; once a game is granted the point moves inside 0..3 by
 * itself and every move is journaled by the desk ("point|thermal|<pkg>|<lvl>|<why>|<ts>").
 * Guard (G3, lift class): drops in the second half may not rise by 2 points, the peak may not
 * rise by 1.5 C - a breach puts the game back on the profile's own ceiling and the desk rolls the
 * grant back (held 14 days).
 *
 * A7 THE ENVIRONMENT AND THE THERMAL BUDGET. The resting battery temperature (screen off for ten
 * minutes, not charging) is the room the phone lives in: an EWMA against U12's learned norm says
 * cool / normal / warm (+3 C) / hot (+5 C, or 38 C absolute); stale after three hours. A hot
 * environment for 20 minutes makes the day unusual (U12 "hot_env": no experiment counts that day,
 * G6); warm and hot shift the soft pre-lean band 2 / 4 C earlier (the veto line itself never
 * moves), the session learner raises its hot verdicts by the same amount (the room, not the
 * setting, made the session hot) and no point relaxes. The thermal budget: the veto's own sensor
 * and line, its rise over the last five minutes; minutes = (line - now) / rise, "holds" with no
 * rise. During a long session (a game, or heavy use) the rest of the habit is set against it:
 * "short" when the budget ends first. State th_*, the summary /dev/.asb/smart_heat.txt
 * (asb_stage6.h), asbdiag and the WebUI show it.
 *
 * Depends on asb_recipe.h, asb_memory.h and asb_fsm.h being included first (asb_governor.c). */
#ifndef ASB_THERMAL_H
#define ASB_THERMAL_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/stat.h>
#include "asb_guard.h"
#include "asb_habits.h"
#include "asb_unusual.h"

#ifndef ASB_TH_FILE
#define ASB_TH_FILE "/data/adb/asb/smart_thermal.bin"
#endif
#ifndef ASB_TH_DESK
#define ASB_TH_DESK "/data/adb/asb/smart_auth/granted"
#endif
#define ASB_TH_MAGIC          0x48545341u   /* "ASTH" */
#define ASB_TH_VERSION        1u
#define ASB_TH_GAMES          12
#define ASB_TH_LEVELS         4             /* 0 = the profile's own ceiling, 1..3 lower */
#define ASB_TH_STEP_PCT       8
#define ASB_TH_MIN_SES_S      600           /* a session the point learns from */
#define ASB_TH_LEN_SES_S      300           /* a session the habitual length learns from */
#define ASB_TH_GAP_S          60            /* this long away from the game ends its session */
#define ASB_TH_STATE_S        120           /* the GAMING state this long makes an app a game */
#define ASB_TH_GS_GAP_S       45            /* ticks this far apart are not one sitting (the phone slept) */
#define ASB_TH_FPS_S          5
#define ASB_TH_RING           128
#define ASB_TH_MIN_SAMPLES    24
#define ASB_TH_DROP_PCT       85
#define ASB_TH_COOL_DC        40            /* a cool session: peak 4 C under the line */
#define ASB_TH_COOL_SESSIONS  3
#define ASB_TH_VERDICT_N      3
#define ASB_TH_SAME_AVG_PCT   5
#define ASB_TH_FEWER_X10      20            /* 2.0 points fewer drops in the second half */
#define ASB_TH_DEFAULT_LEN    30
#define ASB_TH_LEN_N          3
#define ASB_TH_SLOPE_S        60
#define ASB_TH_SLOPE_N        6             /* five minutes of one-minute samples */
#define ASB_TH_SLOPE_MIN_X10  10            /* 0.1 C a minute: less is "holds" */
#define ASB_TH_BUDGET_MAX     600
#define ASB_TH_PV_MIN_S       600           /* a predicted veto counts after ten minutes ... */
#define ASB_TH_PV_STREAK      3             /* ... and three short readings in a row */
#define ASB_TH_REST_S         600
#define ASB_TH_ENV_TAU_S      1800
#define ASB_TH_ENV_STALE_S    (3L * 3600)
#define ASB_TH_ENV_WARM_DC    30
#define ASB_TH_ENV_HOT_DC     50
#define ASB_TH_ENV_HOT_ABS_DC 380
#define ASB_TH_ENV_COOL_DC    30
#define ASB_TH_ENV_HEAT_S     1200
#define ASB_TH_ENV_COOLING_DC 10     /* 1 C lower over the window: the phone's own heat leaving, not the room */
#define ASB_TH_ENV_COOL_DC2   20     /* a rest this far under the hot line... */
#define ASB_TH_ENV_COOL_S     600    /* ...for this long: the hot spell is over, the day is usual again */
#define ASB_TH_READ_S         60
#define ASB_TH_SAVE_S         1800
#define ASB_TH_HOLD_S         (14L * 86400)

enum { TH_ENV_UNKNOWN = 0, TH_ENV_COOL, TH_ENV_NORMAL, TH_ENV_WARM, TH_ENV_HOT };
static const char *const g_th_env_names[5] = { "unknown", "cool", "normal", "warm", "hot" };
enum { TH_LEN_DEFAULT = 0, TH_LEN_HABIT, TH_LEN_GAME };
static const char *const g_th_len_names[3] = { "default", "habit", "game" };
enum { THV_NEEDS = 0, THV_FEWER, THV_LOWER_AVG, THV_NODIFF };
static const char *const g_th_verdict_names[4] = { "needs_sessions", "fewer_drops_same_average", "lower_average", "no_difference" };
enum { THW_NONE = 0, THW_VETO, THW_BUDGET, THW_COOL, THW_LOWER_AVG, THW_GRANTED, THW_REVOKED, THW_GUARD };
static const char *const g_th_why_names[8] = { "-", "veto_before_habit", "budget_short", "cool_sessions", "lower_average",
                                               "granted", "revoked", "guard" };
#define TH_F_GUARD 1u

typedef struct {
    uint32_t n, vetoes, pv;              /* sessions at this point; cut by the veto; predicted cut */
    float    d1, d2, fps, peak;          /* sums: drop share first / second half x1000, mean fps x10, peak dC */
} asb_th_lvl_t;

typedef struct {
    uint64_t hash;
    char     pkg[48];
    uint32_t last_ts, sessions;
    uint8_t  applied, want, cool, flags;
    uint8_t  why, granted, pad[2];
    uint16_t len_min, len_n;             /* habitual session length (decayed), sessions it learned from */
    uint32_t guard_ts, point_ts;
    int32_t  guard;                      /* the G3 guard that fired, -1 none */
    asb_th_lvl_t lv[ASB_TH_LEVELS];
} asb_th_game_t;

typedef struct {
    uint32_t magic, version, size, pad;
    asb_th_game_t g[ASB_TH_GAMES];
    float    env_dc;                     /* resting battery temperature, EWMA */
    uint32_t env_ts;                     /* when it was last fed */
    uint32_t heat_days, heat_day, sessions, vetoes, guards, points, would;
} asb_th_store_t;

typedef struct {
    int         cfg;            /* smart_thermal_point: 0 off, 1 report, 2 ask, 3 autopilot */
    int         smart;          /* Smart is the profile and running */
    int         hold;           /* a proof holdout session: the default recipes only */
    int         screen_on, charging;
    int         game_hint;      /* the app in front is a game of the table */
    int         inferred;       /* ...or only looks like one (heat and a busy GPU): a guess, like the state below */
    int         gaming_state;   /* the FSM is in its GAMING state */
    int         heavy;          /* heavy use in front (the budget's long session) */
    uint64_t    hash;           /* the real app in front, 0 none */
    const char *pkg;
    int         veto;           /* thermal veto, cap, cooldown or the vendor's GPU cap */
    int         temp_dc, line_dc;   /* the veto's own sensor and line, -1 unknown */
    int         skin;           /* the sensor is the skin (else the die) */
    int         bat_dc;         /* battery temperature */
    int         norm_rest_dc;   /* U12's learned resting temperature, -1 not learned */
    long        wall;
} asb_th_in_t;

static asb_th_store_t g_th;
static int  g_th_loaded = 0, g_th_dirty = 0, g_th_sum_dirty = 1;
static long g_th_saved_ts = 0, g_th_tick_wall = 0;
static int  g_th_g3 = -1;
/* the session of the game in front */
static int  g_th_cur = -1, g_th_ses_lvl = 0, g_th_mixed = 0, g_th_pv = 0, g_th_pv_streak = 0;
static long g_th_t0 = 0, g_th_last_in = 0, g_th_on_s = 0, g_th_chg_s = 0, g_th_veto_at = -1, g_th_fps_ts = 0;
static int  g_th_peak = -10000, g_th_line = -1;
static int16_t g_th_ring[ASB_TH_RING];
static int  g_th_rn = 0, g_th_rstep = 1, g_th_acc_n = 0;
static long g_th_acc = 0;
static uint64_t g_th_gs_hash = 0;
static long g_th_gs_since = 0;
static int  g_th_fps_now = -1;
/* what acts now */
static int  g_th_lower = 0;              /* the point in force for the game in front (0 none) */
static int  g_th_changed = 0;            /* the caps need writing again */
static int  g_th_cfg = 3;
/* the environment (A7) */
static int  g_th_env = TH_ENV_UNKNOWN, g_th_heat_today = 0, g_th_norm_dc = -1;
static long g_th_rest_since = 0, g_th_hot_since = 0, g_th_cool_since = 0;
static uint32_t g_th_heat_counted = 0;    /* the last day counted as hot (it can end and return) */
static int  g_th_hot_dc0 = 0;
/* the thermal budget (A7) */
static int  g_th_tring[ASB_TH_SLOPE_N];
static int  g_th_tn = 0, g_th_tskin = -1, g_th_slope_x10 = 0, g_th_budget = -2, g_th_left = -1, g_th_short = 0;
static int  g_th_temp_now = -1, g_th_line_now = -1;
static long g_th_t_ts = 0;
/* the desk */
static long g_th_desk_sig = -1, g_th_read_ts = 0;
static char g_th_event[200];
static int  g_th_event_new = 0;
/* test hook: the frame-rate reader (fps x10, -1 none) */
static int (*g_th_fps_fn)(void) = NULL;

static uint32_t asb_th_day(long wall) { return asb_un_day(wall); }

/* ---- the store -------------------------------------------------------------------------------- */
static void asb_th_init(void) {
    memset(&g_th, 0, sizeof(g_th));
    g_th.magic = ASB_TH_MAGIC; g_th.version = ASB_TH_VERSION; g_th.size = (uint32_t)sizeof(g_th);
    for (int i = 0; i < ASB_TH_GAMES; i++) g_th.g[i].guard = -1;
}
/* test39: a root manager, an app store or an app the package table calls light is never a game.
 * An owner's table still held the KernelSU Next manager and Telegram from before the GPU-latch
 * exclusion (asb_smart_pkg_no_gpu_latch); they showed as games in asbdiag for good. */
/* The system's own apps (Settings, the installer, the Google app, the maker's tools) are never a
 * game by a guess either: an owner's table held twelve of them and of plain apps, none with a
 * session, after the heat of the app before them was read as theirs. A game the table names is
 * not asked here. */
static int asb_th_system_pkg(const char *pkg) {
    static const char *const P[] = { "com.android.", "com.google.android.", "com.oplus.", "com.coloros.", "com.oneplus.",
                                     "com.heytap.", "com.nearme.", "com.qualcomm.", "com.qti.", "com.miui.", "com.xiaomi.",
                                     "com.samsung.android.", "com.sec.android.", "android", NULL };
    for (int i = 0; P[i]; i++) if (!strncmp(pkg, P[i], strlen(P[i]))) return 1;
    return 0;
}
static int asb_th_never_game(const char *pkg) {
    return pkg && *pkg && (asb_smart_pkg_no_gpu_latch(pkg) || asb_smart_is_ime_pkg(pkg) || asb_smart_app_hint_from_pkg(pkg) <= ASB_APP_LIGHT ||
                           (asb_smart_app_hint_from_pkg(pkg) < ASB_APP_GAMING && asb_th_system_pkg(pkg)));
}
/* A slot that taught nothing: no counted session, no session long enough for the habit, no point,
 * no grant, no guard. Such a slot is not shown as a game and does not survive a restart. */
static int asb_th_slot_empty(const asb_th_game_t *x) {
    return !x->sessions && !x->len_n && !x->applied && !x->granted && !(x->flags & TH_F_GUARD);
}
static int g_th_purged = 0;
static int asb_th_load(void) {
    if (g_th_loaded) return 0;
    g_th_loaded = 1;
    int rc = 1;
    FILE *f = fopen(ASB_TH_FILE, "rb");
    if (f) {
        static asb_th_store_t t;
        if (fread(&t, 1, sizeof(t), f) == sizeof(t) && t.magic == ASB_TH_MAGIC && t.version == ASB_TH_VERSION && t.size == sizeof(t)) {
            g_th = t;
            for (int i = 0; i < ASB_TH_GAMES; i++) {
                g_th.g[i].pkg[sizeof(g_th.g[i].pkg) - 1] = 0;
                if (g_th.g[i].applied >= ASB_TH_LEVELS) g_th.g[i].applied = 0;
                if (g_th.g[i].want >= ASB_TH_LEVELS) g_th.g[i].want = 0;
                g_th.g[i].granted = 0;           /* re-read from the desk */
                /* test39: stale slots of apps that are never a game go, unless a point is applied or a guard holds;
                 * so does a slot that taught nothing (a real game takes its place again in two minutes) */
                if (g_th.g[i].hash && ((asb_th_never_game(g_th.g[i].pkg) && !g_th.g[i].applied && !(g_th.g[i].flags & TH_F_GUARD)) ||
                                       asb_th_slot_empty(&g_th.g[i]))) {
                    memset(&g_th.g[i], 0, sizeof(g_th.g[i]));
                    g_th.g[i].guard = -1;
                    g_th_purged++;
                    g_th_dirty = 1; g_th_sum_dirty = 1;
                }
            }
            rc = 0;
        } else rc = 2;
        fclose(f);
    }
    if (rc) { asb_th_init(); g_th_dirty = 1; }
    g_th_g3 = asb_g3_lever("thermal_point", G3C_LIFT);
    return rc;
}
static int asb_th_save(long wall, int force) {
    if (!g_th_loaded) return -1;
    if (!force && (!g_th_dirty || (g_th_saved_ts && wall - g_th_saved_ts < ASB_TH_SAVE_S && wall >= g_th_saved_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_TH_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_th, sizeof(g_th), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_TH_FILE) != 0) { remove(tmp); return -1; }
    g_th_dirty = 0; g_th_saved_ts = wall;
    return 0;
}

/* ---- the panel's measured frame rate --------------------------------------------------------- */
static int asb_th_fps_parse(const char *buf) {
    const char *q = strstr(buf, "fps:");
    q = q ? q + 4 : buf;
    while (*q == ' ' || *q == '\t') q++;
    char *end = NULL;
    double v = strtod(q, &end);
    if (end == q || v < 0.0 || v > 1000.0) return -1;
    return (int)(v * 10.0 + 0.5);
}
static int asb_th_fps_read(void) {
    if (g_th_fps_fn) return g_th_fps_fn();
#ifdef ASB_TH_FPS_NODE
    static const char *const paths[] = { ASB_TH_FPS_NODE, NULL };
#else
    static const char *const paths[] = { "/sys/class/drm/sde-crtc-0/measured_fps", "/sys/class/graphics/fb0/measured_fps",
                                         "/sys/class/drm/card0-DSI-1/measured_fps", NULL };
#endif
    for (int i = 0; paths[i]; i++) {
        FILE *f = fopen(paths[i], "r");
        if (!f) continue;
        char buf[96] = { 0 };
        int ok = fgets(buf, sizeof(buf), f) != NULL;
        fclose(f);
        if (!ok) continue;
        int v = asb_th_fps_parse(buf);
        if (v >= 0) return v;
    }
    return -1;
}

/* ---- the games -------------------------------------------------------------------------------- */
static int asb_th_find(uint64_t h) {
    if (!h) return -1;
    for (int i = 0; i < ASB_TH_GAMES; i++) if (g_th.g[i].hash == h) return i;
    return -1;
}
/* A place for a game: its own, a free one, or the one seen least recently that has no point and
 * no grant (a decided game is never pushed out by a new one). A slot that taught nothing goes
 * before any that did, however recent it is. */
static int asb_th_slot(uint64_t h, const char *pkg, long wall) {
    int i = asb_th_find(h);
    if (i >= 0 || !h || !pkg || !*pkg) return i;
    int pick = -1;
    for (int j = 0; j < ASB_TH_GAMES && pick < 0; j++) if (!g_th.g[j].hash) pick = j;
    for (int j = 0; j < ASB_TH_GAMES; j++) {
        const asb_th_game_t *x = &g_th.g[j];
        if (pick >= 0 && !g_th.g[pick].hash) break;
        if (x->applied || x->granted || (x->flags & TH_F_GUARD)) continue;
        if (pick < 0) { pick = j; continue; }
        int xe = asb_th_slot_empty(x), pe = asb_th_slot_empty(&g_th.g[pick]);
        if (xe != pe ? xe : x->last_ts < g_th.g[pick].last_ts) pick = j;
    }
    if (pick < 0) return -1;
    memset(&g_th.g[pick], 0, sizeof(g_th.g[pick]));
    g_th.g[pick].hash = h;
    snprintf(g_th.g[pick].pkg, sizeof(g_th.g[pick].pkg), "%s", pkg);
    g_th.g[pick].last_ts = (uint32_t)wall;
    g_th.g[pick].guard = -1;
    g_th_dirty = 1; g_th_sum_dirty = 1;
    return pick;
}

/* The game's point through its recipe (asb_recipe.h): the app's recipe carries the decided point
 * when the game has a place there; the table is the learner's copy. */
static void asb_th_recipe_put(const asb_th_game_t *x, long wall) {
    if (!g_rcp_loaded) return;
    int a = asb_rcp_app_find(x->hash);
    if (a < 0 && x->applied) {
        a = asb_rcp_app_slot(x->hash, x->pkg, wall);
        if (a >= 0) g_rcp.app[a].kind = RK_GAME;
    }
    if (a < 0 || strcmp(g_rcp.app[a].pkg, x->pkg) != 0) return;
    if (g_rcp.app[a].tpoint != x->applied) { g_rcp.app[a].tpoint = x->applied; g_rcp_dirty = 1; g_rcp_sum_dirty = 1; }
}
static int asb_th_point_of(const asb_th_game_t *x, long wall) {
    asb_th_recipe_put(x, wall);
    if (g_rcp_loaded) {
        int a = asb_rcp_app_find(x->hash);
        if (a >= 0 && !strcmp(g_rcp.app[a].pkg, x->pkg) && g_rcp.app[a].tpoint < ASB_TH_LEVELS) return g_rcp.app[a].tpoint;
    }
    return x->applied;
}

static void asb_th_set_point(asb_th_game_t *x, int lvl, int why, long wall) {
    if (lvl < 0) lvl = 0;
    if (lvl >= ASB_TH_LEVELS) lvl = ASB_TH_LEVELS - 1;
    if (x->applied == lvl) return;
    x->applied = (uint8_t)lvl;
    x->why = (uint8_t)why;
    x->point_ts = (uint32_t)wall;
    g_th.points++;
    g_th_dirty = 1; g_th_sum_dirty = 1;
    if (x == &g_th.g[g_th_cur >= 0 ? g_th_cur : 0] && g_th_cur >= 0) g_th_mixed = 1;
    asb_th_recipe_put(x, wall);
    snprintf(g_th_event, sizeof(g_th_event), "smart thermal point: %s now %d step(s) under the profile's ceiling (%s)",
             x->pkg, lvl, g_th_why_names[why & 7]);
    g_th_event_new = 1;
}

/* The habitual session length: the game's own, else the trusted heavy habit's run, else 30 min. */
static int asb_th_len(const asb_th_game_t *x, long wall, int *src) {
    if (x && x->len_n >= ASB_TH_LEN_N && x->len_min > 0) { if (src) *src = TH_LEN_GAME; return x->len_min; }
    if (g_hb_loaded && asb_hb_trusted(HB_HEAVY)) {
        int we, slot, mod, run = 0;
        asb_hb_local(wall, &we, &slot, &mod, NULL);
        for (int k = 0; k < 8; k++) {
            int s = slot + k;
            if (s >= ASB_HB_SLOTS) break;
            if (!asb_hb_predicts(HB_HEAVY, we, s)) break;
            run++;
        }
        if (run > 0) { if (src) *src = TH_LEN_HABIT; return run * 30; }
    }
    if (src) *src = TH_LEN_DEFAULT;
    return ASB_TH_DEFAULT_LEN;
}

/* R10: the point against the profile's own ceiling. */
static int asb_th_verdict(const asb_th_game_t *x, int lvl) {
    if (lvl <= 0 || lvl >= ASB_TH_LEVELS) return THV_NEEDS;
    const asb_th_lvl_t *a = &x->lv[0], *b = &x->lv[lvl];
    if (a->n < ASB_TH_VERDICT_N || b->n < ASB_TH_VERDICT_N) return THV_NEEDS;
    float fa = a->fps / (float)a->n, fb = b->fps / (float)b->n;
    float da = a->d2 / (float)a->n, db = b->d2 / (float)b->n;
    if (fa > 0.0f && fb < fa * (100 - ASB_TH_SAME_AVG_PCT) / 100.0f) return THV_LOWER_AVG;
    if (db + ASB_TH_FEWER_X10 <= da) return THV_FEWER;
    return THV_NODIFF;
}

static void asb_th_ring_reset(void) { g_th_rn = 0; g_th_rstep = 1; g_th_acc = 0; g_th_acc_n = 0; }
static void asb_th_ring_add(int v) {
    g_th_acc += v; g_th_acc_n++;
    if (g_th_acc_n < g_th_rstep) return;
    if (g_th_rn >= ASB_TH_RING) {
        for (int i = 0; i < ASB_TH_RING / 2; i++) g_th_ring[i] = (int16_t)((g_th_ring[2 * i] + g_th_ring[2 * i + 1]) / 2);
        g_th_rn = ASB_TH_RING / 2;
        g_th_rstep *= 2;
    }
    g_th_ring[g_th_rn++] = (int16_t)(g_th_acc / g_th_acc_n);
    g_th_acc = 0; g_th_acc_n = 0;
}

static void asb_th_ses_begin(int idx, long wall) {
    g_th_cur = idx; g_th_t0 = wall; g_th_last_in = wall; g_th_on_s = 0; g_th_chg_s = 0;
    g_th_veto_at = -1; g_th_pv = 0; g_th_pv_streak = 0; g_th_peak = -10000; g_th_line = -1; g_th_mixed = 0;
    g_th_ses_lvl = g_th.g[idx].applied;
    g_th_fps_ts = 0;
    asb_th_ring_reset();
}

/* A session ended: what it teaches. */
static void asb_th_ses_end(long wall) {
    int c = g_th_cur;
    g_th_cur = -1;
    if (c < 0 || c >= ASB_TH_GAMES) return;
    asb_th_game_t *x = &g_th.g[c];
    long dur = g_th_on_s;
    x->last_ts = (uint32_t)wall;
    if (dur >= ASB_TH_LEN_SES_S) {
        int m = (int)(dur / 60);
        x->len_min = (uint16_t)(x->len_n ? (x->len_min * 3 + m + 2) / 4 : m);   /* rounded, not floored */
        if (x->len_n < 1000) x->len_n++;
        g_th_dirty = 1; g_th_sum_dirty = 1;
    }
    if (dur < ASB_TH_MIN_SES_S || g_th_rn < ASB_TH_MIN_SAMPLES || g_th_chg_s * 2 >= dur || g_th_mixed) return;
    /* the drops: a sample under 85 % of the session's own 90th percentile */
    int tmp[ASB_TH_RING], n = g_th_rn;
    for (int i = 0; i < n; i++) tmp[i] = g_th_ring[i];
    for (int i = 1; i < n; i++) { int v = tmp[i], j = i; while (j > 0 && tmp[j - 1] > v) { tmp[j] = tmp[j - 1]; j--; } tmp[j] = v; }
    int p90 = tmp[(n * 9) / 10 < n ? (n * 9) / 10 : n - 1];
    int thr = p90 * ASB_TH_DROP_PCT / 100;
    int h = n / 2, d1 = 0, d2 = 0;
    long sum = 0;
    for (int i = 0; i < n; i++) {
        sum += g_th_ring[i];
        if (g_th_ring[i] < thr) { if (i < h) d1++; else d2++; }
    }
    float s1 = h ? 1000.0f * (float)d1 / (float)h : 0.0f, s2 = (n - h) ? 1000.0f * (float)d2 / (float)(n - h) : 0.0f;
    int lvl = g_th_ses_lvl < ASB_TH_LEVELS ? g_th_ses_lvl : 0;
    asb_th_lvl_t *lv = &x->lv[lvl];
    if (lv->n >= 40) { lv->n /= 2; lv->vetoes /= 2; lv->pv /= 2; lv->d1 /= 2; lv->d2 /= 2; lv->fps /= 2; lv->peak /= 2; }
    lv->n++; lv->d1 += s1; lv->d2 += s2; lv->fps += (float)sum / (float)n; lv->peak += (float)g_th_peak;
    if (g_th_veto_at >= 0) { lv->vetoes++; g_th.vetoes++; }
    if (g_th_pv) lv->pv++;
    x->sessions++; g_th.sessions++;
    g_th_dirty = 1; g_th_sum_dirty = 1;
    /* what the point should be */
    int src, len = asb_th_len(x, wall, &src);
    int hot = g_th_env >= TH_ENV_WARM;
    int want = x->want, why = x->why;
    if ((g_th_veto_at >= 0 && g_th_veto_at / 60 < len) || g_th_pv) {
        if (want < ASB_TH_LEVELS - 1 && want <= lvl) { want = lvl + 1; why = g_th_veto_at >= 0 ? THW_VETO : THW_BUDGET; }
        x->cool = 0;
    } else if (!hot && g_th_line > 0 && g_th_peak > -10000 && g_th_peak <= g_th_line - ASB_TH_COOL_DC) {
        if (++x->cool >= ASB_TH_COOL_SESSIONS) {
            x->cool = 0;
            if (want > 0) { want--; why = THW_COOL; }
        }
    } else {
        x->cool = 0;
    }
    /* R10 and the guard, once the point and the profile's own ceiling have sessions each */
    if (lvl > 0) {
        if (asb_th_verdict(x, lvl) == THV_LOWER_AVG && want >= lvl) { want = lvl - 1; why = THW_LOWER_AVG; }
        if (g_th_g3 >= 0 && x->lv[0].n >= ASB_TH_VERDICT_N && lv->n >= ASB_TH_VERDICT_N) {
            asb_g3_read_t b, nw;
            asb_g3_unknown(&b); asb_g3_unknown(&nw);
            b.jank_x10 = (int)(x->lv[0].d2 / (float)x->lv[0].n + 0.5f);
            nw.jank_x10 = (int)(lv->d2 / (float)lv->n + 0.5f);
            b.heat_dc = (int)(x->lv[0].peak / (float)x->lv[0].n);
            nw.heat_dc = (int)(lv->peak / (float)lv->n);
            int gd = asb_g3_judge(g_th_g3, &b, &b, &nw, wall);
            if (gd >= 0) {
                x->flags |= TH_F_GUARD; x->guard = gd; x->guard_ts = (uint32_t)wall; g_th.guards++;
                want = 0; why = THW_GUARD;
                asb_th_set_point(x, 0, THW_GUARD, wall);
            }
        }
    }
    if (want != x->want || why != x->why) { x->want = (uint8_t)want; x->why = (uint8_t)why; g_th_dirty = 1; g_th_sum_dirty = 1; }
    /* a granted game follows its own point; otherwise the desk only counts what it would do */
    if (x->granted && !(x->flags & TH_F_GUARD)) asb_th_set_point(x, x->want, why, wall);
    else if (x->want > 0 && !(x->flags & TH_F_GUARD)) { g_th.would++; g_th_dirty = 1; }
}

/* The desk's grants: "thermal|<pkg>|<point>|..." in granted. Re-read when the file changed. */
static void asb_th_read_desk(long wall) {
    if (g_th_read_ts && wall - g_th_read_ts < ASB_TH_READ_S && wall >= g_th_read_ts) return;
    g_th_read_ts = wall;
    struct stat st;
    long sig = stat(ASB_TH_DESK, &st) == 0 ? (long)st.st_mtime * 131L + (long)st.st_size : 0;
    if (sig == g_th_desk_sig) return;
    g_th_desk_sig = sig;
    int got[ASB_TH_GAMES];
    for (int i = 0; i < ASB_TH_GAMES; i++) got[i] = 0;
    FILE *f = fopen(ASB_TH_DESK, "r");
    if (f) {
        char line[256];
        while (fgets(line, sizeof(line), f)) {
            if (strncmp(line, "thermal|", 8) != 0) continue;
            char *p = line + 8, *e = strchr(p, '|');
            if (!e) continue;
            *e = 0;
            int v = atoi(e + 1);
            for (int i = 0; i < ASB_TH_GAMES; i++)
                if (g_th.g[i].hash && !strcmp(g_th.g[i].pkg, p)) got[i] = v < 1 ? 1 : (v >= ASB_TH_LEVELS ? ASB_TH_LEVELS - 1 : v);
        }
        fclose(f);
    }
    for (int i = 0; i < ASB_TH_GAMES; i++) {
        asb_th_game_t *x = &g_th.g[i];
        if (!x->hash) continue;
        int was = x->granted;
        x->granted = (uint8_t)(got[i] > 0);
        if (x->granted && !was) {
            if (x->flags & TH_F_GUARD) continue;
            if (!x->applied) {
                /* the learner goes on from the point the user allowed */
                int p = x->want > 0 ? x->want : got[i];
                if (x->want != p) { x->want = (uint8_t)p; g_th_dirty = 1; }
                asb_th_set_point(x, p, THW_GRANTED, wall);
            }
        } else if (!x->granted && was) {
            if (x->applied) asb_th_set_point(x, 0, THW_REVOKED, wall);
        }
        if (x->granted != was) g_th_sum_dirty = 1;
    }
}

/* ---- the environment and the budget (A7) ------------------------------------------------------ */
static void asb_th_env_tick(const asb_th_in_t *in, long dt) {
    long wall = in->wall;
    int rest = !in->screen_on && !in->charging && in->bat_dc > -300 && in->bat_dc < 800;
    if (rest) {
        if (!g_th_rest_since) g_th_rest_since = wall;
        if (wall - g_th_rest_since >= ASB_TH_REST_S && dt > 0) {
            if (!g_th.env_ts || wall - (long)g_th.env_ts > ASB_TH_ENV_STALE_S) g_th.env_dc = (float)in->bat_dc;
            else {
                float a = (float)dt / (float)ASB_TH_ENV_TAU_S;
                if (a > 1.0f) a = 1.0f;
                g_th.env_dc += ((float)in->bat_dc - g_th.env_dc) * a;
            }
            g_th.env_ts = (uint32_t)wall;
        }
    } else g_th_rest_since = 0;
    g_th_norm_dc = in->norm_rest_dc;
    int env = TH_ENV_UNKNOWN;
    if (g_th.env_ts && wall - (long)g_th.env_ts <= ASB_TH_ENV_STALE_S && wall >= (long)g_th.env_ts) {
        int t = (int)(g_th.env_dc + 0.5f), nr = in->norm_rest_dc;
        if (t >= ASB_TH_ENV_HOT_ABS_DC || (nr > 0 && t - nr >= ASB_TH_ENV_HOT_DC)) env = TH_ENV_HOT;
        else if (nr > 0 && t - nr >= ASB_TH_ENV_WARM_DC) env = TH_ENV_WARM;
        else if (nr > 0 && nr - t >= ASB_TH_ENV_COOL_DC) env = TH_ENV_COOL;
        else env = TH_ENV_NORMAL;
    }
    if (env != g_th_env) { g_th_env = env; g_th_sum_dirty = 1; }
    uint32_t day = asb_th_day(wall);
    if (day != g_th.heat_day) { g_th.heat_day = day; g_th_heat_today = 0; g_th_hot_since = 0; g_th_dirty = 1; }
    /* 30.12 (owner log): a phone that lay warm for two hours (35 C) rested at 24 C from 07:47 on, yet
     * the whole day stayed unusual: no experiment counted and Smart leaned harder. 29.12: the slow
     * average still said "hot" while the phone was in use, and its own heat latched the day four
     * times. So the window runs only on a battery resting over the line now, and a cool rest takes
     * the day back - the rule asb_unusual.h has for "hot at rest". */
    int line = ASB_TH_ENV_HOT_ABS_DC;
    if (in->norm_rest_dc > 0 && in->norm_rest_dc + ASB_TH_ENV_HOT_DC < line) line = in->norm_rest_dc + ASB_TH_ENV_HOT_DC;
    if (rest && in->bat_dc <= line - ASB_TH_ENV_COOL_DC2) {
        if (!g_th_cool_since) g_th_cool_since = wall;
        if (g_th_heat_today && wall - g_th_cool_since >= ASB_TH_ENV_COOL_S) {
            g_th_heat_today = 0; g_th_sum_dirty = 1;
            snprintf(g_th_event, sizeof(g_th_event), "smart environment: the phone rests cool again (%d dC) - the hot day is over", in->bat_dc);
            g_th_event_new = 1;
        }
    } else g_th_cool_since = 0;
    if (env == TH_ENV_HOT && rest && in->bat_dc >= line) {
        if (!g_th_hot_since) { g_th_hot_since = wall; g_th_hot_dc0 = in->bat_dc; }
        /* 14.12 (owner log): a battery still warm from use or charging read as a hot room and held
         * every experiment for the whole day; a room keeps the battery level, its own heat falls. */
        if (!g_th_heat_today && wall - g_th_hot_since >= ASB_TH_ENV_HEAT_S && in->bat_dc + ASB_TH_ENV_COOLING_DC <= g_th_hot_dc0) {
            g_th_hot_since = wall; g_th_hot_dc0 = in->bat_dc;
        } else if (!g_th_heat_today && wall - g_th_hot_since >= ASB_TH_ENV_HEAT_S) {
            g_th_heat_today = 1; if (g_th_heat_counted != day) { g_th.heat_days++; g_th_heat_counted = day; } g_th_dirty = 1; g_th_sum_dirty = 1;
            snprintf(g_th_event, sizeof(g_th_event), "smart environment: hot for 20 minutes (resting battery %d dC) - "
                     "today is unusual, no experiment counts", (int)(g_th.env_dc + 0.5f));
            g_th_event_new = 1;
        }
    } else g_th_hot_since = 0;
    int sh = env == TH_ENV_HOT ? 4 : env == TH_ENV_WARM ? 2 : 0;
    if (sh != g_smart_env_shift_c) { g_smart_env_shift_c = sh; g_th_sum_dirty = 1; }
}

static void asb_th_budget_tick(const asb_th_in_t *in) {
    long wall = in->wall;
    g_th_temp_now = in->temp_dc; g_th_line_now = in->line_dc;
    if (!in->screen_on || in->temp_dc < 0 || in->line_dc <= 0) {
        g_th_tn = 0; g_th_t_ts = 0; g_th_budget = -2; g_th_slope_x10 = 0;
        return;
    }
    if (in->skin != g_th_tskin) { g_th_tskin = in->skin; g_th_tn = 0; g_th_t_ts = 0; }
    if (!g_th_t_ts || wall - g_th_t_ts >= ASB_TH_SLOPE_S || wall < g_th_t_ts) {
        g_th_t_ts = wall;
        if (g_th_tn >= ASB_TH_SLOPE_N) { memmove(g_th_tring, g_th_tring + 1, sizeof(int) * (ASB_TH_SLOPE_N - 1)); g_th_tn = ASB_TH_SLOPE_N - 1; }
        g_th_tring[g_th_tn++] = in->temp_dc;
        int b = -2;
        if (in->veto || in->temp_dc >= in->line_dc) b = 0;
        else if (g_th_tn >= ASB_TH_SLOPE_N) {
            g_th_slope_x10 = (g_th_tring[ASB_TH_SLOPE_N - 1] - g_th_tring[0]) * 10 / (ASB_TH_SLOPE_N - 1);
            if (g_th_slope_x10 >= ASB_TH_SLOPE_MIN_X10) {
                b = (in->line_dc - in->temp_dc) * 10 / g_th_slope_x10;
                if (b > ASB_TH_BUDGET_MAX) b = ASB_TH_BUDGET_MAX;
            } else b = -1;
        }
        if (b != g_th_budget) { g_th_budget = b; g_th_sum_dirty = 1; }
        /* the long session: the rest of the habit against the budget */
        int left = -1;
        if (g_th_cur >= 0) {
            int len = asb_th_len(&g_th.g[g_th_cur], wall, NULL);
            left = len - (int)(g_th_on_s / 60);
            if (left < 0) left = 0;
        } else if (in->heavy) {
            left = asb_th_len(NULL, wall, NULL);
        }
        int sh = left >= 0 && g_th_budget >= 0 && g_th_budget < left;
        if (left != g_th_left || sh != g_th_short) { g_th_left = left; g_th_short = sh; g_th_sum_dirty = 1; }
        if (g_th_cur >= 0 && g_th_on_s >= ASB_TH_PV_MIN_S) {
            g_th_pv_streak = sh ? g_th_pv_streak + 1 : 0;
            if (g_th_pv_streak >= ASB_TH_PV_STREAK) g_th_pv = 1;
        }
    }
}

/* ---- the tick ---------------------------------------------------------------------------------- */
static void asb_th_tick(const asb_th_in_t *in) {
    if (!g_th_loaded || !in) return;
    long wall = in->wall;
    long dt = g_th_tick_wall > 0 && wall >= g_th_tick_wall ? wall - g_th_tick_wall : 0;
    long gap = dt;
    if (dt > 60) dt = 60;
    g_th_tick_wall = wall;
    g_th_cfg = in->cfg;
    asb_th_env_tick(in, dt);
    /* which app is a game: the table's at once; a guess (the heat inference, the GAMING state) only
     * after two minutes of the same app in front, since the heat may be the app's before it */
    int game = 0;
    int front = in->screen_on && in->hash && in->pkg && *in->pkg;
    int named = front && in->game_hint && !in->inferred;
    int guess = front && !named && (in->gaming_state || in->game_hint);
    /* The two minutes are minutes in front, in one sitting: another app, a named game, the
     * launcher, the screen off or a pause of the ticks starts them again. The count used to
     * survive all of those, so an app seen for one tick after a game - with the game's GAMING
     * state still standing - was a game at once when it came back five minutes later. */
    if (!guess || g_th_gs_hash != in->hash || gap > ASB_TH_GS_GAP_S || wall < g_th_gs_since) {
        g_th_gs_hash = guess ? in->hash : 0;
        g_th_gs_since = guess ? wall : 0;
    }
    if (front) {
        if (named) game = 1;
        else if (guess && wall - g_th_gs_since >= ASB_TH_STATE_S) game = 1;
        if (!game && asb_th_find(in->hash) >= 0 && g_th_cur >= 0 && g_th.g[g_th_cur].hash == in->hash) game = 1;
        if (game && !named && asb_th_never_game(in->pkg)) game = 0;   /* test39 */
    }
    if (in->cfg <= 0) {
        if (g_th_cur >= 0) g_th_cur = -1;
        if (g_th_lower) { g_th_lower = 0; g_th_changed = 1; }
        asb_th_budget_tick(in);
        return;
    }
    asb_th_read_desk(wall);
    /* the session */
    if (game) {
        int idx = asb_th_slot(in->hash, in->pkg, wall);
        if (idx >= 0 && idx != g_th_cur) {
            if (g_th_cur >= 0) asb_th_ses_end(wall);
            asb_th_ses_begin(idx, wall);
        }
        if (g_th_cur >= 0) {
            g_th_last_in = wall;
            g_th_on_s += dt;
            if (in->charging) g_th_chg_s += dt;
            if (!in->smart || in->hold) g_th_mixed = 1;
            if (in->veto && g_th_veto_at < 0) g_th_veto_at = g_th_on_s;
            if (in->temp_dc > g_th_peak) g_th_peak = in->temp_dc;
            if (in->line_dc > 0) g_th_line = in->line_dc;
            if (!g_th_fps_ts || wall - g_th_fps_ts >= ASB_TH_FPS_S || wall < g_th_fps_ts) {
                g_th_fps_ts = wall;
                int v = asb_th_fps_read();
                g_th_fps_now = v;
                if (v > 0) asb_th_ring_add(v);
            }
        }
    } else if (g_th_cur >= 0 && (wall - g_th_last_in >= ASB_TH_GAP_S || wall < g_th_last_in)) {
        asb_th_ses_end(wall);
    }
    asb_th_budget_tick(in);
    /* the guard's hold ends */
    for (int i = 0; i < ASB_TH_GAMES; i++) {
        asb_th_game_t *x = &g_th.g[i];
        if ((x->flags & TH_F_GUARD) && wall - (long)x->guard_ts >= ASB_TH_HOLD_S) { x->flags &= (uint8_t)~TH_F_GUARD; x->guard = -1; g_th_dirty = 1; g_th_sum_dirty = 1; }
    }
    /* what acts now: the point of the game in front, once granted - only on Smart, the screen on,
     * and never in a proof holdout (the default recipes) */
    int low = 0;
    if (game && g_th_cur >= 0 && in->smart && !in->hold) {
        asb_th_game_t *x = &g_th.g[g_th_cur];
        if (x->granted && !(x->flags & TH_F_GUARD)) low = asb_th_point_of(x, wall);
    }
    if (low != g_th_lower) { g_th_lower = low; g_th_changed = 1; g_th_sum_dirty = 1; }
}

/* The point on the caps in force: a min() after every other trim. It only lowers - never under a
 * floor in force, never anything up. */
static void asb_th_apply_caps(asb_profile_caps_t *c) {
    int l = g_th_lower;
    if (!c || l <= 0) return;
    if (l >= ASB_TH_LEVELS) l = ASB_TH_LEVELS - 1;
    int pct = 100 - ASB_TH_STEP_PCT * l;
    for (int i = 0; i < 3; i++) {
        if (c->cpu_max[i] <= 0) continue;
        long t = (long)c->cpu_max[i] * pct / 100;
        if (t < c->cpu_min[i]) t = c->cpu_min[i];
        if (t < c->cpu_max[i]) c->cpu_max[i] = (int)t;
    }
    if (c->gpu_max_pct > 0) {
        int t = c->gpu_max_pct * pct / 100;
        if (t < c->gpu_min_pct) t = c->gpu_min_pct;
        if (t < c->gpu_max_pct) c->gpu_max_pct = t;
    }
}

/* ---- what asbdiag, the WebUI and the desk read --------------------------------------------- */
static void asb_th_lv_str(const asb_th_lvl_t *v, char *b, size_t n) {
    if (!v->n) { snprintf(b, n, "0"); return; }
    float k = (float)v->n;
    snprintf(b, n, "%u:%u:%d:%d:%d:%d", v->n, v->vetoes, (int)(v->d1 / k + 0.5f), (int)(v->d2 / k + 0.5f),
             (int)(v->fps / k + 0.5f), (int)(v->peak / k));
}
static int asb_th_shown_lvl(const asb_th_game_t *x) {
    int best = 0;
    if (x->applied) return x->applied;
    for (int l = 1; l < ASB_TH_LEVELS; l++) if (x->lv[l].n > x->lv[best].n || (best == 0 && x->lv[l].n)) best = l;
    return best;
}
static void asb_th_lines(FILE *f, long wall) {
    char bud[16];
    if (g_th_budget >= 0) snprintf(bud, sizeof(bud), "%d", g_th_budget);
    else snprintf(bud, sizeof(bud), "%s", g_th_budget == -1 ? "holds" : "unknown");
    int src = TH_LEN_DEFAULT, len = g_th_cur >= 0 ? asb_th_len(&g_th.g[g_th_cur], wall, &src) : -1;
    fprintf(f, "thermal|level=%d|env=%s|rest_dc=%d|norm_dc=%d|shift_c=%d|heat_day=%d|heat_days=%u|sensor=%s|now_dc=%d|line_dc=%d|"
               "rise_x10=%d|budget_min=%s|left_min=%d|short=%d|game=%s|len_min=%d|len_src=%s|lower=%d|fps_x10=%d|sessions=%u|vetoes=%u|"
               "guards=%u|points=%u|would=%u\n",
            g_th_cfg, g_th_env_names[g_th_env], g_th.env_ts ? (int)(g_th.env_dc + 0.5f) : -1, g_th_norm_dc, g_smart_env_shift_c,
            g_th_heat_today, g_th.heat_days, g_th_tskin == 1 ? "skin" : g_th_tskin == 0 ? "die" : "-", g_th_temp_now, g_th_line_now,
            g_th_slope_x10, bud, g_th_left, g_th_short, g_th_cur >= 0 ? g_th.g[g_th_cur].pkg : "-", len,
            g_th_cur >= 0 ? g_th_len_names[src] : "-", g_th_lower, g_th_cur >= 0 ? g_th_fps_now : -1, g_th.sessions, g_th.vetoes,
            g_th.guards, g_th.points, g_th.would);
    for (int i = 0; i < ASB_TH_GAMES; i++) {
        const asb_th_game_t *x = &g_th.g[i];
        if (!x->hash || (asb_th_slot_empty(x) && i != g_th_cur)) continue;
        char l0[64], l1[64], l2[64], l3[64];
        asb_th_lv_str(&x->lv[0], l0, sizeof(l0)); asb_th_lv_str(&x->lv[1], l1, sizeof(l1));
        asb_th_lv_str(&x->lv[2], l2, sizeof(l2)); asb_th_lv_str(&x->lv[3], l3, sizeof(l3));
        int ls, ln = asb_th_len(x, wall, &ls);
        int sl = asb_th_shown_lvl(x);
        fprintf(f, "game|%s|applied=%d|want=%d|granted=%d|len_min=%d|len_src=%s|sessions=%u|l0=%s|l1=%s|l2=%s|l3=%s|verdict=%s|vs=%d|guard=%s|why=%s\n",
                x->pkg, x->applied, x->want, x->granted, ln, g_th_len_names[ls], x->sessions, l0, l1, l2, l3,
                g_th_verdict_names[asb_th_verdict(x, sl)], sl, (x->flags & TH_F_GUARD) && x->guard >= 0 && x->guard < G3_N ? g_g3_names[x->guard] : "-",
                g_th_why_names[x->why & 7]);
    }
    if (g_th_cfg <= 0) return;
    for (int i = 0; i < ASB_TH_GAMES; i++) {
        const asb_th_game_t *x = &g_th.g[i];
        if (!x->hash) continue;
        if (x->flags & TH_F_GUARD) fprintf(f, "guard|thermal|%s|%s\n", x->pkg, x->guard >= 0 && x->guard < G3_N ? g_g3_names[x->guard] : "guard");
        else if (x->want > 0 && !x->granted) fprintf(f, "want|thermal|%s|%d|%s\n", x->pkg, x->want, g_th_why_names[x->why & 7]);
        if (x->point_ts) fprintf(f, "point|thermal|%s|%d|%s|%u\n", x->pkg, x->applied, g_th_why_names[x->why & 7], x->point_ts);
    }
}
static void asb_th_state(FILE *f) {
    int games = 0, points = 0;
    for (int i = 0; i < ASB_TH_GAMES; i++) if (g_th.g[i].hash && (!asb_th_slot_empty(&g_th.g[i]) || i == g_th_cur)) { games++; if (g_th.g[i].applied) points++; }
    fprintf(f, "th_env=%s\nth_rest_dc=%d\nth_shift_c=%d\nth_heat_day=%d\nth_budget_min=%d\nth_left_min=%d\nth_short=%d\n"
               "th_lower=%d\nth_game=%s\nth_games=%d\nth_points=%d\n",
            g_th_env_names[g_th_env], g_th.env_ts ? (int)(g_th.env_dc + 0.5f) : -1, g_smart_env_shift_c, g_th_heat_today,
            g_th_budget, g_th_left, g_th_short, g_th_lower, g_th_cur >= 0 ? g_th.g[g_th_cur].pkg : "-", games, points);
}

#endif
