/* Smart V8 stage 5 (U4, A10): habits by half-hour, and the morning.
 *
 * The night and the usual charge were already learned. Three more habits, per half-hour slot of
 * the week (weekday / weekend x 48), each as a decayed share of the days the slot was observed
 * (ASB_HB_DECAY a day, so an old habit fades within weeks):
 *   heavy    ASB_HB_HIT_S or more of a game, the camera or heavy use in front in the slot;
 *   commute  ASB_HB_HIT_S or more on mobile data with Wi-Fi down (the signal strength itself is
 *            not read: no local source without a radio dump - it says so, "weak_signal=unmeasured");
 *   away     the slot passed without a charger.
 * A slot counts when it was watched for ASB_HB_OBS_S. A slot is predicted when its share is
 * ASB_HB_PRED_PCT % or more over ASB_HB_MIN_DAYS days or more.
 *
 * G2, the shadow: every prediction is scored when its slot ends (was the habit there?). A habit
 * acts only while its precision is ASB_HB_TRUST_PCT % or more over ASB_HB_TRUST_N predictions
 * (decayed, so a habit that stops being true falls back into the shadow by itself). Acting:
 *   heavy    ASB_HB_AHEAD_MIN minutes before a predicted heavy half-hour: room before the heavy
 *            start (T4, asb_mem_heavy_ahead("habit")) and background work let finish with the
 *            screen off (T9) - before the game, not during it;
 *   commute  from ASB_HB_COMMUTE_MIN minutes before a predicted commute to its end: no experiment
 *            starts (G6 reason "commute");
 *   away     a run of predicted away slots of ASB_HB_LONG_DAY_H hours or more from now is a long
 *            day: the budget (A3) plans to its end and starts its economy earlier.
 *
 * The morning (A10): the first apps of the day - up to three distinct apps in the first hour after
 * the first screen-on near the learned wake - are learned per app (decayed per morning). Scored in
 * the shadow like the next-app predictor: was the first app of the morning among the three
 * predicted? Trusted at ASB_HB_MORNING_HIT % over ASB_HB_MORNING_N mornings. The governor's
 * morning window (on the charger, screen off, wake - 30 .. wake - 5 min) lets background work
 * finish (T9) and keeps the memory compression (T3) out of the way; the desk's morning class reads
 * the predicted apps from the summary and asks for the file-cache prefetch (T10, files only - no
 * process is ever started). */
#ifndef ASB_HABITS_H
#define ASB_HABITS_H

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#ifndef ASB_HB_FILE
#define ASB_HB_FILE "/data/adb/asb/smart_habits.bin"
#endif
#define ASB_HB_MAGIC        0x42485341u   /* "ASHB" */
#define ASB_HB_VERSION      1u
#define ASB_HB_SLOTS        48
#define ASB_HB_DECAY        0.97f
#define ASB_HB_OBS_S        1200
#define ASB_HB_HIT_S        600
#define ASB_HB_MIN_DAYS     5.0f
#define ASB_HB_PRED_PCT     50
#define ASB_HB_TRUST_N      8.0f
#define ASB_HB_TRUST_PCT    70
#define ASB_HB_SCORE_DECAY  0.98f
#define ASB_HB_AHEAD_MIN    10
#define ASB_HB_COMMUTE_MIN  15
/* V67-test14: a commute is a stretch between two places - at most two hours in a row, and six
 * hours of such stretches in a day. Mobile data with no Wi-Fi for longer is where the phone lives
 * (no Wi-Fi at home, or at work), not the road. An owner's phone on mobile data all day had 37
 * "commute" half hours predicted at 98 % precision, and the experiments were held on every tick
 * of every day: "ticks held by ... commute:4213" of 4244, no block begun, an accuracy check that
 * never got a window. */
#define ASB_HB_COMMUTE_RUN  4
#define ASB_HB_COMMUTE_DAY  12
#define ASB_HB_LONG_DAY_H   8
#define ASB_HB_APPS         16
#define ASB_HB_MORNING_APPS 3
#define ASB_HB_MORNING_N    7.0f
#define ASB_HB_MORNING_HIT  60
#define ASB_HB_MORNING_S    3600
#define ASB_HB_SAVE_S       1800

enum { HB_HEAVY = 0, HB_COMMUTE, HB_AWAY, HB_KINDS };
static const char *const g_hb_names[HB_KINDS] = { "heavy", "commute", "away" };

typedef struct { uint64_t hash; char pkg[48]; float score; uint32_t last_ts; } asb_hb_app_t;
typedef struct {
    uint32_t magic, version, size, pad;
    float n[2][ASB_HB_SLOTS];                    /* observed days per slot (decayed) */
    float hit[HB_KINDS][2][ASB_HB_SLOTS];        /* days the habit was there */
    float yes[HB_KINDS], ok[HB_KINDS];           /* G2: predictions scored, right ones (decayed) */
    asb_hb_app_t app[ASB_HB_APPS];
    float m_scored, m_hit3, mornings;
    uint32_t m_day;                              /* the local day the last morning was learned */
} asb_hb_store_t;

typedef struct {
    int  screen_on, charging;
    int  heavy;                 /* a game, the camera, heavy use in front */
    int  mobile_only;           /* mobile data is the route and Wi-Fi is down */
    int  night_ready, wake_min; /* the learned wake, minutes of the day */
    uint64_t front_hash;        /* a real app in front (0 none) */
    const char *front_pkg;
    long wall;
} asb_hb_in_t;

static asb_hb_store_t g_hb;
static int  g_hb_loaded = 0, g_hb_dirty = 0, g_hb_sum_dirty = 1;
static long g_hb_saved_ts = 0, g_hb_tick_wall = 0;
static int  g_hb_slot = -1, g_hb_we = 0;
static long g_hb_obs_s = 0, g_hb_acc[HB_KINDS];
static int  g_hb_pred[HB_KINDS];               /* the prediction made at this slot's start */
/* outputs */
static int  g_hb_heavy_ahead = 0;              /* a predicted heavy half-hour starts within ASB_HB_AHEAD_MIN */
static int  g_hb_commute = 0;                  /* inside or just before a predicted commute */
static int  g_hb_away_min = -1;                /* a trusted long day: minutes of predicted away from now, else -1 */
static int  g_hb_ahead_slot = -1;
static unsigned long g_hb_ahead_n = 0, g_hb_commute_n = 0, g_hb_long_n = 0;
/* the morning */
static int  g_hb_m_on = 0, g_hb_m_n = 0, g_hb_m_scored_today = 0;
static long g_hb_m_t0 = 0;
static uint64_t g_hb_m_seen[ASB_HB_MORNING_APPS];
static int  g_hb_m_pred[ASB_HB_MORNING_APPS], g_hb_m_npred = 0;

static void asb_hb_init(void) {
    memset(&g_hb, 0, sizeof(g_hb));
    g_hb.magic = ASB_HB_MAGIC; g_hb.version = ASB_HB_VERSION; g_hb.size = sizeof(g_hb);
}
static int asb_hb_load(void) {
    if (g_hb_loaded) return 0;
    g_hb_loaded = 1;
    int rc = 1;
    FILE *f = fopen(ASB_HB_FILE, "rb");
    if (f) {
        asb_hb_store_t t;
        if (fread(&t, 1, sizeof(t), f) == sizeof(t) && t.magic == ASB_HB_MAGIC && t.version == ASB_HB_VERSION && t.size == sizeof(t)) { g_hb = t; rc = 0; }
        fclose(f);
    }
    if (rc) { asb_hb_init(); g_hb_dirty = 1; }
    return rc;
}
static int asb_hb_save(long wall, int force) {
    if (!g_hb_loaded) return -1;
    if (!force && (!g_hb_dirty || (g_hb_saved_ts && wall - g_hb_saved_ts < ASB_HB_SAVE_S && wall >= g_hb_saved_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_HB_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_hb, 1, sizeof(g_hb), f) == sizeof(g_hb);
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_HB_FILE) != 0) { remove(tmp); return -1; }
    g_hb_dirty = 0; g_hb_saved_ts = wall;
    return 0;
}

static void asb_hb_local(long wall, int *we, int *slot, int *mod, uint32_t *day) {
    struct tm tmv;
    time_t t = (time_t)wall;
    if (!localtime_r(&t, &tmv)) { *we = 0; *slot = 0; *mod = 0; if (day) *day = (uint32_t)(wall / 86400L); return; }
    *we = (tmv.tm_wday == 0 || tmv.tm_wday == 6) ? 1 : 0;
    *mod = tmv.tm_hour * 60 + tmv.tm_min;
    *slot = *mod / 30;
    if (day) *day = (uint32_t)((wall + (long)tmv.tm_gmtoff) / 86400L);
}
/* The share of days the habit was there in a slot, %; -1 too few days. */
static int asb_hb_share(int kind, int we, int slot) {
    if (kind < 0 || kind >= HB_KINDS || slot < 0 || slot >= ASB_HB_SLOTS) return -1;
    float n = g_hb.n[we][slot];
    if (n < ASB_HB_MIN_DAYS) return -1;
    return (int)(100.0f * g_hb.hit[kind][we][slot] / n + 0.5f);
}
static int asb_hb_predicts(int kind, int we, int slot) { int s = asb_hb_share(kind, we, slot); return s >= ASB_HB_PRED_PCT; }
static int asb_hb_trusted(int kind) {
    return g_hb.yes[kind] >= ASB_HB_TRUST_N && g_hb.ok[kind] * 100.0f >= (float)ASB_HB_TRUST_PCT * g_hb.yes[kind];
}
static int asb_hb_precision(int kind) { return g_hb.yes[kind] > 0.0f ? (int)(100.0f * g_hb.ok[kind] / g_hb.yes[kind] + 0.5f) : -1; }

/* the slot that just ended: book it, score its predictions */
static void asb_hb_close_slot(void) {
    if (g_hb_slot < 0 || g_hb_obs_s < ASB_HB_OBS_S) return;
    int we = g_hb_we, s = g_hb_slot;
    int got[HB_KINDS] = { g_hb_acc[HB_HEAVY] >= ASB_HB_HIT_S, g_hb_acc[HB_COMMUTE] >= ASB_HB_HIT_S, g_hb_acc[HB_AWAY] == 0 };
    g_hb.n[we][s] = g_hb.n[we][s] * ASB_HB_DECAY + 1.0f;
    for (int k = 0; k < HB_KINDS; k++) {
        g_hb.hit[k][we][s] = g_hb.hit[k][we][s] * ASB_HB_DECAY + (got[k] ? 1.0f : 0.0f);
        if (g_hb_pred[k]) {
            g_hb.yes[k] = g_hb.yes[k] * ASB_HB_SCORE_DECAY + 1.0f;
            g_hb.ok[k] = g_hb.ok[k] * ASB_HB_SCORE_DECAY + (got[k] ? 1.0f : 0.0f);
        }
    }
    g_hb_dirty = 1; g_hb_sum_dirty = 1;
}

/* the morning's top apps, best first; returns how many */
static int asb_hb_morning_top(int out[ASB_HB_MORNING_APPS]) {
    int n = 0;
    for (int k = 0; k < ASB_HB_MORNING_APPS; k++) {
        int best = -1;
        for (int i = 0; i < ASB_HB_APPS; i++) {
            if (!g_hb.app[i].hash || g_hb.app[i].score < 0.5f) continue;
            int dup = 0;
            for (int j = 0; j < n; j++) if (out[j] == i) dup = 1;
            if (dup) continue;
            if (best < 0 || g_hb.app[i].score > g_hb.app[best].score) best = i;
        }
        if (best < 0) break;
        out[n++] = best;
    }
    return n;
}
static int asb_hb_morning_trusted(void) {
    return g_hb.m_scored >= ASB_HB_MORNING_N && g_hb.m_hit3 * 100.0f >= (float)ASB_HB_MORNING_HIT * g_hb.m_scored;
}
static void asb_hb_morning_end(long wall) {
    if (!g_hb_m_on) return;
    g_hb_m_on = 0;
    if (!g_hb_m_n) return;
    for (int i = 0; i < ASB_HB_APPS; i++) g_hb.app[i].score *= 0.9f;
    g_hb.mornings = g_hb.mornings * 0.95f + 1.0f;
    g_hb_dirty = 1; g_hb_sum_dirty = 1;
    (void)wall;
}
static void asb_hb_morning_app(uint64_t hash, const char *pkg, long wall) {
    for (int j = 0; j < g_hb_m_n; j++) if (g_hb_m_seen[j] == hash) return;
    if (g_hb_m_n >= ASB_HB_MORNING_APPS) return;
    if (g_hb_m_n == 0 && !g_hb_m_scored_today) {
        int hit = 0;
        for (int j = 0; j < g_hb_m_npred; j++) if (g_hb.app[g_hb_m_pred[j]].hash == hash) hit = 1;
        if (g_hb_m_npred > 0) {
            g_hb.m_scored = g_hb.m_scored * ASB_HB_SCORE_DECAY + 1.0f;
            g_hb.m_hit3 = g_hb.m_hit3 * ASB_HB_SCORE_DECAY + (hit ? 1.0f : 0.0f);
        }
        g_hb_m_scored_today = 1;
    }
    g_hb_m_seen[g_hb_m_n++] = hash;
    int slot = -1, low = 0;
    for (int i = 0; i < ASB_HB_APPS; i++) {
        if (g_hb.app[i].hash == hash) { slot = i; break; }
        if (g_hb.app[i].score < g_hb.app[low].score) low = i;
    }
    if (slot < 0) {
        slot = low;
        memset(&g_hb.app[slot], 0, sizeof(g_hb.app[slot]));
        g_hb.app[slot].hash = hash;
        snprintf(g_hb.app[slot].pkg, sizeof(g_hb.app[slot].pkg), "%.47s", pkg ? pkg : "");
    }
    g_hb.app[slot].score += 1.0f;
    g_hb.app[slot].last_ts = (uint32_t)wall;
    g_hb_dirty = 1; g_hb_sum_dirty = 1;
    if (g_hb_m_n >= ASB_HB_MORNING_APPS) asb_hb_morning_end(wall);
}

/* Whether the predicted mobile-only half hour `slot` of day type `we` is a road and not the place
 * the phone stays in: its run of predicted slots and the day's total are both short. */
static int asb_hb_commute_is_road(int we, int slot) {
    int day = 0, run = 1;
    for (int i = 0; i < ASB_HB_SLOTS; i++) if (asb_hb_predicts(HB_COMMUTE, we, i)) day++;
    if (day > ASB_HB_COMMUTE_DAY) return 0;
    for (int i = 1; i < ASB_HB_SLOTS && asb_hb_predicts(HB_COMMUTE, we, (slot + i) % ASB_HB_SLOTS); i++) run++;
    for (int i = 1; i < ASB_HB_SLOTS && asb_hb_predicts(HB_COMMUTE, we, (slot - i + ASB_HB_SLOTS) % ASB_HB_SLOTS); i++) run++;
    return run <= ASB_HB_COMMUTE_RUN;
}
static void asb_hb_tick(const asb_hb_in_t *in) {
    if (!g_hb_loaded || !in) return;
    long wall = in->wall;
    long dt = g_hb_tick_wall > 0 && wall >= g_hb_tick_wall ? wall - g_hb_tick_wall : 0;
    if (dt > 60) dt = 60;
    g_hb_tick_wall = wall;
    int we, slot, mod;
    uint32_t day;
    asb_hb_local(wall, &we, &slot, &mod, &day);
    if (slot != g_hb_slot || we != g_hb_we) {
        asb_hb_close_slot();
        g_hb_slot = slot; g_hb_we = we; g_hb_obs_s = 0;
        memset(g_hb_acc, 0, sizeof(g_hb_acc));
        for (int k = 0; k < HB_KINDS; k++) g_hb_pred[k] = asb_hb_predicts(k, we, slot);
        g_hb_sum_dirty = 1;
    }
    g_hb_obs_s += dt;
    if (in->heavy && in->screen_on) g_hb_acc[HB_HEAVY] += dt;
    if (in->mobile_only) g_hb_acc[HB_COMMUTE] += dt;
    if (in->charging) g_hb_acc[HB_AWAY] += dt;
    /* the next slot (the week wraps at the weekday/weekend line the same way the slots do) */
    int ns = (slot + 1) % ASB_HB_SLOTS, nwe = we;
    int to_next = (slot + 1) * 30 - mod;
    /* heavy: room and background work before a predicted heavy half-hour that does not run yet */
    int ahead = asb_hb_trusted(HB_HEAVY) && to_next <= ASB_HB_AHEAD_MIN && asb_hb_predicts(HB_HEAVY, nwe, ns) &&
                !asb_hb_predicts(HB_HEAVY, we, slot);
    if (ahead && g_hb_ahead_slot != ns) { g_hb_ahead_slot = ns; g_hb_ahead_n++; g_hb_sum_dirty = 1; }
    g_hb_heavy_ahead = ahead;
    /* commute: no experiment starts in it or just before it */
    int cs = asb_hb_predicts(HB_COMMUTE, we, slot) ? slot :
             (to_next <= ASB_HB_COMMUTE_MIN && asb_hb_predicts(HB_COMMUTE, nwe, ns)) ? ns : -1;
    int cm = asb_hb_trusted(HB_COMMUTE) && cs >= 0 && asb_hb_commute_is_road(we, cs);
    if (cm && !g_hb_commute) { g_hb_commute_n++; g_hb_sum_dirty = 1; }
    g_hb_commute = cm;
    /* away: the run of predicted away slots from now */
    int away = -1;
    if (asb_hb_trusted(HB_AWAY) && !in->charging && asb_hb_predicts(HB_AWAY, we, slot)) {
        int run = to_next, s = slot;
        for (int i = 1; i < ASB_HB_SLOTS && asb_hb_predicts(HB_AWAY, we, (s + i) % ASB_HB_SLOTS); i++) run += 30;
        if (run >= ASB_HB_LONG_DAY_H * 60) away = run;
    }
    if (away >= 0 && g_hb_away_min < 0) { g_hb_long_n++; g_hb_sum_dirty = 1; }
    g_hb_away_min = away;
    /* the morning: the first screen-on near the learned wake starts it */
    if (in->night_ready && in->wake_min >= 0 && day != g_hb.m_day && in->screen_on && !g_hb_m_on) {
        int d = mod - in->wake_min;
        if (d < -720) d += 1440;
        if (d > 720) d -= 1440;
        if (d >= -60 && d <= 120) {
            g_hb.m_day = day; g_hb_m_on = 1; g_hb_m_n = 0; g_hb_m_t0 = wall; g_hb_m_scored_today = 0;
            g_hb_m_npred = asb_hb_morning_top(g_hb_m_pred);
            g_hb_dirty = 1;
        }
    }
    if (g_hb_m_on) {
        if (wall - g_hb_m_t0 > ASB_HB_MORNING_S || wall < g_hb_m_t0) asb_hb_morning_end(wall);
        else if (in->screen_on && in->front_hash && in->front_pkg && in->front_pkg[0]) asb_hb_morning_app(in->front_hash, in->front_pkg, wall);
    }
}

/* The morning window of the governor (A10): on the charger, screen off, wake - 30 .. wake - 5. */
static int asb_hb_morning_window(int night_ready, int wake_min, int mod, int charging, int screen_on) {
    if (!night_ready || wake_min < 0 || !charging || screen_on) return 0;
    int d = wake_min - mod;
    if (d < 0) d += 1440;
    return d >= 5 && d <= 30;
}

static void asb_hb_state(FILE *f) {
    for (int k = 0; k < HB_KINDS; k++)
        fprintf(f, "habit_%s=%s:%d:%d\n", g_hb_names[k], asb_hb_trusted(k) ? "trusted" : "shadow", (int)(g_hb.yes[k] + 0.5f), asb_hb_precision(k));
    fprintf(f, "habit_heavy_ahead=%d\nhabit_commute=%d\nhabit_away_min=%d\nhabit_morning=%s:%d:%d\n",
            g_hb_heavy_ahead, g_hb_commute, g_hb_away_min, asb_hb_morning_trusted() ? "trusted" : "shadow",
            (int)(g_hb.m_scored + 0.5f), g_hb.m_scored > 0.0f ? (int)(100.0f * g_hb.m_hit3 / g_hb.m_scored + 0.5f) : -1);
}
static void asb_hb_lines(FILE *f, long wall) {
    int we, slot, mod;
    asb_hb_local(wall, &we, &slot, &mod, NULL);
    for (int k = 0; k < HB_KINDS; k++) {
        int next = -1;
        for (int i = 0; i < ASB_HB_SLOTS && next < 0; i++) if (asb_hb_predicts(k, we, (slot + i) % ASB_HB_SLOTS)) next = (slot + i) % ASB_HB_SLOTS;
        int slots = 0;
        for (int w = 0; w < 2; w++) for (int i = 0; i < ASB_HB_SLOTS; i++) if (asb_hb_predicts(k, w, i)) slots++;
        fprintf(f, "habit|kind=%s|state=%s|scored=%d|precision=%d|need_scored=%d|need_pct=%d|slots=%d|next=", g_hb_names[k],
                asb_hb_trusted(k) ? "trusted" : "shadow", (int)(g_hb.yes[k] + 0.5f), asb_hb_precision(k), (int)ASB_HB_TRUST_N, ASB_HB_TRUST_PCT, slots);
        if (next >= 0) fprintf(f, "%02d:%02d", next / 2, (next % 2) * 30); else fprintf(f, "-");
        if (k == HB_HEAVY) fprintf(f, "|ahead=%d|ahead_n=%lu", g_hb_heavy_ahead, g_hb_ahead_n);
        if (k == HB_COMMUTE) {
            /* road: the predicted half hours that are a road by the rule above, both day types */
            int road = 0;
            for (int w = 0; w < 2; w++) for (int i = 0; i < ASB_HB_SLOTS; i++)
                if (asb_hb_predicts(k, w, i) && asb_hb_commute_is_road(w, i)) road++;
            fprintf(f, "|now=%d|n=%lu|weak_signal=unmeasured|road=%d", g_hb_commute, g_hb_commute_n, road);
        }
        if (k == HB_AWAY) fprintf(f, "|long_day_min=%d|n=%lu", g_hb_away_min, g_hb_long_n);
        fprintf(f, "\n");
    }
}
/* The morning line the desk and the prefetch owner read: predicted apps only once trusted. */
static void asb_hb_morning_line(FILE *f, int night_ready, int wake_min, int window) {
    int top[ASB_HB_MORNING_APPS], n = asb_hb_morning_top(top), tr = asb_hb_morning_trusted();
    fprintf(f, "morning|ready=%d|wake=", night_ready && wake_min >= 0);
    if (night_ready && wake_min >= 0) fprintf(f, "%02d:%02d", wake_min / 60, wake_min % 60); else fprintf(f, "-");
    fprintf(f, "|window=%d|trusted=%d|scored=%d|hit3=%d|apps=", window, tr, (int)(g_hb.m_scored + 0.5f),
            g_hb.m_scored > 0.0f ? (int)(100.0f * g_hb.m_hit3 / g_hb.m_scored + 0.5f) : -1);
    int any = 0;
    for (int i = 0; i < n && tr; i++) { fprintf(f, "%s%s", any ? ":" : "", g_hb.app[top[i]].pkg); any = 1; }
    if (!any) fprintf(f, "-");
    fprintf(f, "\n");
}

#endif
