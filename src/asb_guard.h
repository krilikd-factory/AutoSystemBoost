/* Smart V8 stage 3 (G3): the guards of each lever class, in one table and one API.
 *
 * The more Smart may change, the more its mistakes cost. Every lever class has the guards that
 * cancel a change when they get worse (plan G3):
 *
 *   lifts, ceilings, frame threads   late frames, launch time, heat
 *   refresh rate                     late frames, the user switching the rate by hand
 *   background apps, Doze            notification delay, the user opening the app, warm returns
 *   memory                           warm returns, jank right after a switch, memory stalls
 *   radio, Wi-Fi                     a call, tethering, the link dropping
 *   charging                         charge under the target when the charger comes off
 *
 * A lever takes three readings: BASE (what the guards read before the change - the baseline it
 * is judged against), AT (the counters when the change began) and NOW. What happened since the
 * change is NOW - AT; it is compared with BASE. Counts of returns and frames are cumulative (the
 * T1 store's own), so the comparison is between rates, never between totals.
 *
 * Nothing is judged on thin evidence: a warm-return verdict needs ASB_G3_MIN_RET classified
 * returns on both sides and a drop beyond their own scatter, a jank verdict ASB_G3_MIN_FR
 * frames; until then the answer is "not judged yet" (-2). A guard nobody can measure on this phone (notification delay has no cheap
 * local signal) is listed but never fires; asbdiag says so. Every check, breach and revert is
 * counted per lever with the guard that fired and when, for asbdiag and the state file; the
 * lever itself puts its old value back and keeps its own persistent record of why. */
#ifndef ASB_GUARD_H
#define ASB_GUARD_H

#include <stdint.h>
#include <stdio.h>
#include <string.h>

enum { G3C_LIFT = 0, G3C_REFRESH, G3C_BACKGROUND, G3C_MEMORY, G3C_RADIO, G3C_CHARGING, G3C_N };
static const char *const g_g3_class_names[G3C_N] = { "lift", "refresh_rate", "background", "memory", "radio", "charging" };
enum { G3_JANK = 0, G3_LAUNCH, G3_HEAT, G3_MANUAL_REFRESH, G3_NOTIF_DELAY, G3_USER_OPEN, G3_WARM_RETURN,
       G3_POST_SWITCH_JANK, G3_MEM_STALL, G3_CALL, G3_TETHER, G3_LINK_DROP, G3_CHARGE_TARGET, G3_N };
static const char *const g_g3_names[G3_N] = {
    "jank", "launch_time", "heat", "manual_refresh", "notification_delay", "user_open", "warm_returns",
    "post_switch_jank", "memory_stalls", "call", "tethering", "link_drop", "charge_target"
};
#define G3B(x) (1u << (x))
static const uint32_t g_g3_class_guards[G3C_N] = {
    G3B(G3_JANK) | G3B(G3_LAUNCH) | G3B(G3_HEAT),                         /* lift */
    G3B(G3_JANK) | G3B(G3_MANUAL_REFRESH),                                /* refresh rate */
    G3B(G3_NOTIF_DELAY) | G3B(G3_USER_OPEN) | G3B(G3_WARM_RETURN),        /* background, Doze */
    G3B(G3_WARM_RETURN) | G3B(G3_POST_SWITCH_JANK) | G3B(G3_MEM_STALL),   /* memory */
    G3B(G3_CALL) | G3B(G3_TETHER) | G3B(G3_LINK_DROP),                    /* radio, Wi-Fi */
    G3B(G3_CHARGE_TARGET)                                                 /* charging */
};
/* What no local signal measures yet: listed for the class, never fires. */
static const uint32_t g_g3_unmeasured = G3B(G3_NOTIF_DELAY);

#define ASB_G3_MIN_RET     8      /* classified returns on each side before warm returns are judged */
#define ASB_G3_WARM_DROP   10     /* points: the warm share may not fall by this much */
#define ASB_G3_MIN_FR      240    /* post-switch frames (about three sampled windows) */
#define ASB_G3_JANK_RISE   20     /* tenths of a point: post-switch janky share may not rise by 2.0 */
#define ASB_G3_Z2          6.63   /* (z 2.58) squared: how far beyond its own scatter a share must move */
#define ASB_G3_JANK_RUN    4.0    /* late frames come in runs: this many frames make one independent one */
#define ASB_G3_PSI_RISE    500    /* memory PSI some avg10 x100: 5 points more stalled time ... */
#define ASB_G3_PSI_FLOOR   1000   /* ... and at least the jank diagnosis's own memory threshold */
#define ASB_G3_JANK_X10    20     /* lift class: janky share may not rise by 2.0 points */
#define ASB_G3_LAUNCH_REL  0.15   /* lift class: launch time may not grow by 15 % */
#define ASB_G3_HEAT_DC     15     /* lift class: 1.5 C warmer */

/* One reading of what the guards watch; -1 = not known. Counts are cumulative. */
typedef struct {
    long warm, cold;                 /* T1: returns after >= 30 min away, classified warm / cold */
    long jank_frames, jank_janky;    /* T1: frames of the sampled post-switch windows */
    int  psi_some_x100;              /* memory PSI some avg10 x100 (an average over the span) */
    int  jank_x10, launch_ms, heat_dc;   /* lift class */
    long user_open, manual_refresh, call, tether, link_drop, charge_short;   /* event counters */
} asb_g3_read_t;

static void asb_g3_unknown(asb_g3_read_t *r) {
    if (!r) return;
    r->warm = r->cold = r->jank_frames = r->jank_janky = -1;
    r->psi_some_x100 = r->jank_x10 = r->launch_ms = r->heat_dc = -1;
    r->user_open = r->manual_refresh = r->call = r->tether = r->link_drop = r->charge_short = -1;
}

static int asb_g3_ev(long at, long now) { return at >= 0 && now > at; }

/* The first guard of class `cls` the change broke: what happened since AT (NOW - AT) against
 * BASE. -1 none broken, -2 nothing could be judged yet (too little evidence on either side). */
static int asb_g3_check(int cls, const asb_g3_read_t *base, const asb_g3_read_t *at, const asb_g3_read_t *now) {
    if (cls < 0 || cls >= G3C_N || !base || !at || !now) return -2;
    uint32_t m = g_g3_class_guards[cls] & ~g_g3_unmeasured;
    int judged = 0;
    if (m & G3B(G3_USER_OPEN)) { if (asb_g3_ev(at->user_open, now->user_open)) return G3_USER_OPEN; if (now->user_open >= 0) judged = 1; }
    if (m & G3B(G3_CALL))      { if (asb_g3_ev(at->call, now->call)) return G3_CALL; if (now->call >= 0) judged = 1; }
    if (m & G3B(G3_TETHER))    { if (asb_g3_ev(at->tether, now->tether)) return G3_TETHER; if (now->tether >= 0) judged = 1; }
    if (m & G3B(G3_LINK_DROP)) { if (asb_g3_ev(at->link_drop, now->link_drop)) return G3_LINK_DROP; if (now->link_drop >= 0) judged = 1; }
    if (m & G3B(G3_MANUAL_REFRESH)) { if (asb_g3_ev(at->manual_refresh, now->manual_refresh)) return G3_MANUAL_REFRESH; if (now->manual_refresh >= 0) judged = 1; }
    if (m & G3B(G3_CHARGE_TARGET)) { if (asb_g3_ev(at->charge_short, now->charge_short)) return G3_CHARGE_TARGET; if (now->charge_short >= 0) judged = 1; }
    if ((m & G3B(G3_WARM_RETURN)) && base->warm >= 0 && base->cold >= 0 && at->warm >= 0 && now->warm >= at->warm &&
        at->cold >= 0 && now->cold >= at->cold) {
        long bn = base->warm + base->cold, sw = now->warm - at->warm, sn = sw + (now->cold - at->cold);
        if (bn >= ASB_G3_MIN_RET && sn >= ASB_G3_MIN_RET) {
            judged = 1;
            double bp = 100.0 * (double)base->warm / (double)bn, sp = 100.0 * (double)sw / (double)sn;
            /* ... and by more than that many returns scatter by themselves. Eight returns of a
             * 65 % share scatter by 17 points, so the bare 10 points stopped the cached-process
             * lever on both phones that granted it. The guard is asked again at every return, and
             * a line that is right for one look is wrong for a hundred: at the one-sided 5 % line
             * (z 1.64) a lever that changed nothing was still stopped in 24 of 100 grants within
             * its first hundred returns. At z 2.58 that is 4-7, and a real drop of 20 points is
             * still caught within about thirty returns (ASB_G3_Z2 = z squared). */
            double pp = (double)(base->warm + sw) / (double)(bn + sn);
            double var = 10000.0 * pp * (1.0 - pp) * (1.0 / (double)bn + 1.0 / (double)sn);
            if (sp <= bp - ASB_G3_WARM_DROP && (bp - sp) * (bp - sp) >= ASB_G3_Z2 * var) return G3_WARM_RETURN;
        }
    }
    if ((m & G3B(G3_POST_SWITCH_JANK)) && base->jank_frames > 0 && base->jank_janky >= 0 && at->jank_frames >= 0 &&
        now->jank_frames >= at->jank_frames && at->jank_janky >= 0 && now->jank_janky >= at->jank_janky) {
        long sf = now->jank_frames - at->jank_frames, sj = now->jank_janky - at->jank_janky;
        if (base->jank_frames >= ASB_G3_MIN_FR && sf >= ASB_G3_MIN_FR) {
            judged = 1;
            double bp = 1000.0 * (double)base->jank_janky / (double)base->jank_frames, sp = 1000.0 * (double)sj / (double)sf;
            /* The same question as above: late frames come in runs (one heavy switch is a whole
             * window of them), so a window counts as far fewer independent frames than it has -
             * ASB_G3_JANK_RUN of them per independent one. One bad window out of three is not a
             * lever's doing; a rise that holds over many windows is. */
            double jp = (double)(base->jank_janky + sj) / (double)(base->jank_frames + sf);
            double jvar = 1000000.0 * jp * (1.0 - jp) * (1.0 / (double)base->jank_frames + 1.0 / (double)sf) * ASB_G3_JANK_RUN;
            if (sp >= bp + ASB_G3_JANK_RISE && (sp - bp) * (sp - bp) >= ASB_G3_Z2 * jvar) return G3_POST_SWITCH_JANK;
        }
    }
    if ((m & G3B(G3_MEM_STALL)) && base->psi_some_x100 >= 0 && now->psi_some_x100 >= 0) {
        judged = 1;
        if (now->psi_some_x100 >= ASB_G3_PSI_FLOOR && now->psi_some_x100 >= base->psi_some_x100 + ASB_G3_PSI_RISE) return G3_MEM_STALL;
    }
    if ((m & G3B(G3_JANK)) && base->jank_x10 >= 0 && now->jank_x10 >= 0) {
        judged = 1;
        if (now->jank_x10 >= base->jank_x10 + ASB_G3_JANK_X10) return G3_JANK;
    }
    if ((m & G3B(G3_LAUNCH)) && base->launch_ms > 0 && now->launch_ms > 0) {
        judged = 1;
        if ((double)now->launch_ms > (double)base->launch_ms * (1.0 + ASB_G3_LAUNCH_REL)) return G3_LAUNCH;
    }
    if ((m & G3B(G3_HEAT)) && base->heat_dc > -300 && now->heat_dc > -300 && base->heat_dc >= 0) {
        judged = 1;
        if (now->heat_dc >= base->heat_dc + ASB_G3_HEAT_DC) return G3_HEAT;
    }
    return judged ? -1 : -2;
}

/* ---- the record per lever (RAM; each lever keeps its own persistent verdict) ------------------ */
#define ASB_G3_LEVERS 12   /* Smart V8 stage 6 adds thermal_point, zram_recomp, cached_procs, warm_start */
typedef struct {
    char     name[24];
    int      cls;
    unsigned long checks, judged, breaches;
    int      last_guard;               /* -1 none */
    long     last_ts;
    char     why[64];
} asb_g3_lever_t;
static asb_g3_lever_t g_g3[ASB_G3_LEVERS];
static int g_g3_n = 0;

/* The lever's slot (registered once by name). */
static int asb_g3_lever(const char *name, int cls) {
    if (!name || !*name || cls < 0 || cls >= G3C_N) return -1;
    for (int i = 0; i < g_g3_n; i++) if (!strcmp(g_g3[i].name, name)) return i;
    if (g_g3_n >= ASB_G3_LEVERS) return -1;
    asb_g3_lever_t *l = &g_g3[g_g3_n];
    memset(l, 0, sizeof(*l));
    snprintf(l->name, sizeof(l->name), "%s", name);
    l->cls = cls;
    l->last_guard = -1;
    return g_g3_n++;
}

/* Check a lever in force: returns the guard that broke (the caller reverts and records it in its
 * own store), -1 none, -2 not judged yet. */
static int asb_g3_judge(int lever, const asb_g3_read_t *base, const asb_g3_read_t *at, const asb_g3_read_t *now, long wall) {
    if (lever < 0 || lever >= g_g3_n) return -2;
    asb_g3_lever_t *l = &g_g3[lever];
    l->checks++;
    int g = asb_g3_check(l->cls, base, at, now);
    if (g != -2) l->judged++;
    if (g >= 0) {
        l->breaches++;
        l->last_guard = g;
        l->last_ts = wall;
        snprintf(l->why, sizeof(l->why), "%s guard: %s", g_g3_class_names[l->cls], g_g3_names[g]);
    }
    return g;
}

static void asb_g3_state(FILE *f) {
    fprintf(f, "g3_levers=%d\n", g_g3_n);
    for (int i = 0; i < g_g3_n; i++) {
        const asb_g3_lever_t *l = &g_g3[i];
        fprintf(f, "g3_%s=%s:%lu:%lu:%lu:%s:%ld\n", l->name, g_g3_class_names[l->cls], l->checks, l->judged, l->breaches,
                l->last_guard >= 0 ? g_g3_names[l->last_guard] : "-", l->last_ts);
    }
}

/* "class=guard,guard;..." for the summary files. */
static void asb_g3_table_line(FILE *f) {
    fprintf(f, "g3table");
    for (int c = 0; c < G3C_N; c++) {
        fprintf(f, "|%s=", g_g3_class_names[c]);
        int first = 1;
        for (int g = 0; g < G3_N; g++) {
            if (!(g_g3_class_guards[c] & G3B(g))) continue;
            fprintf(f, "%s%s%s", first ? "" : ",", g_g3_names[g], (g_g3_unmeasured & G3B(g)) ? "(unmeasured)" : "");
            first = 0;
        }
    }
    fprintf(f, "\n");
}

#endif
