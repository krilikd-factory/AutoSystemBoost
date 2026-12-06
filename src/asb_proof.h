/* Smart V8 stage 5 (U10): the proof of benefit - "what Smart learned saves N % +- M a day".
 *
 * About every ASB_PROOF_EVERY-th screen-on session runs on the default recipes: the learned
 * bucket is replaced by the seeded one of a fresh install (the same time of day, no confidence),
 * and nothing learned is added on top - no records or lab lean, no smoothness lean, no app recipe
 * step, no lab wake-lift test or cheap-glance drop, no GPU floor per app, no lab bus cap; no
 * experiment runs in it (the G6 gate is closed for it). What stays is what is not learned: the
 * profile, the user's own goal (its lean applies the same way), the thermal layers, the desk's
 * grants (a refresh ceiling the user accepted stays in force).
 *
 * The session's measured power (the energy table's own figure, joules over measured seconds - no
 * new meter) is paired with the learned sessions of the same kind of use (glance, light, media,
 * heavy, game) within ASB_PROOF_PAIR_S before and after it; the pair gives the learned share
 * saved, (holdout - learned) / holdout, winsorised at +-ASB_PROOF_WINSOR. Per kind a running mean
 * and variance; the day's figure weights each kind by its share of screen-on time (the energy
 * table's) and its 95 % interval comes from the same variances. Fewer than ASB_PROOF_MIN_PAIRS
 * pairs: "needs device data". An interval that holds zero: "no difference from zero" - said so,
 * not rounded into a saving. The figure is the share of the screen-on energy of a day; it is
 * measured, never assumed.
 *
 * Never on an unusual day (U12), in a no-experiment state (G6: a call, navigation, the camera,
 * low battery, a thermal cap/veto/cooldown, new firmware, the commute), on the charger, nor more
 * than ASB_PROOF_DAY_MAX times a day. A thermal limit or a G6 state that appears during the
 * holdout ends it at once (back to the learned values) and the session is not counted. */
#ifndef ASB_PROOF_H
#define ASB_PROOF_H

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#ifndef ASB_PROOF_FILE
#define ASB_PROOF_FILE "/data/adb/asb/smart_proof.bin"
#endif
#define ASB_PROOF_MAGIC      0x46505341u   /* "ASPF" */
#define ASB_PROOF_VERSION    1u
#define ASB_PROOF_EVERY      20            /* one holdout per this many counted sessions */
#define ASB_PROOF_DAY_MAX    4
#define ASB_PROOF_MIN_S      60.0f         /* measured seconds a session needs to count */
#define ASB_PROOF_PAIR_S     (6L * 3600)
#define ASB_PROOF_WINSOR     0.5
#define ASB_PROOF_MIN_PAIRS  6u
#define ASB_PROOF_RING       48
#define ASB_PROOF_PEND       8
#define ASB_PROOF_CLASSES    5             /* the energy table's kinds of use */
#define ASB_PROOF_SAVE_S     900

typedef struct { uint32_t ts; int8_t cls; uint8_t pad[3]; float mw; } asb_proof_ses_t;
typedef struct { uint32_t n; float pad; double mean, m2; } asb_proof_cls_t;
typedef struct {
    uint32_t magic, version, size, day;
    uint32_t since, armed, holds_today, holds, invalid, unpaired, ring_head, pad;
    asb_proof_ses_t ring[ASB_PROOF_RING];
    asb_proof_ses_t pend[ASB_PROOF_PEND];
    asb_proof_cls_t cls[ASB_PROOF_CLASSES];
} asb_proof_store_t;

typedef struct {
    int  cfg, smart, screen_on, charging, noexp, thermal, unusual;
    unsigned ses_seq;                 /* the energy table's session counter */
    float ses_s, ses_j, ses_dur;      /* the session that just closed */
    int  ses_cls;                     /* its kind of use, -1 unknown */
    const float *cls_s;               /* screen-on seconds per kind (weights), NULL = equal */
    long wall;
} asb_proof_in_t;

static asb_proof_store_t g_pf;
static int  g_pf_loaded = 0, g_pf_dirty = 0, g_pf_sum_dirty = 1;
static long g_pf_saved_ts = 0;
static int  g_proof_hold = 0;          /* the session now runs on the default recipes */
static int  g_pf_hold_bad = 0, g_pf_was_on = -1, g_pf_learn_bad = 0, g_pf_hold_on = 0;
static unsigned g_pf_seq_seen = 0, g_pf_hold_seq = 0;
static int  g_pf_seq_init = 0;
static char g_pf_event[160];
static int  g_pf_event_new = 0;
/* the figure, recomputed on every resolved pair */
static double g_pf_n = 0.0, g_pf_m = 0.0;
static unsigned g_pf_pairs = 0;
enum { PFV_NEED = 0, PFV_SAVES, PFV_COSTS, PFV_ZERO };
static const char *const g_pf_vnames[4] = { "needs_device_data", "saves", "costs", "no_difference" };
static int g_pf_verdict = PFV_NEED;

static void asb_proof_init(void) {
    memset(&g_pf, 0, sizeof(g_pf));
    g_pf.magic = ASB_PROOF_MAGIC; g_pf.version = ASB_PROOF_VERSION; g_pf.size = sizeof(g_pf);
}
static void asb_proof_estimate(const float *cls_s) {
    double wsum = 0.0, n = 0.0, var = 0.0;
    unsigned pairs = 0;
    for (int c = 0; c < ASB_PROOF_CLASSES; c++) {
        const asb_proof_cls_t *k = &g_pf.cls[c];
        if (k->n < 2) continue;
        double w = (cls_s && cls_s[c] > 0.0f) ? (double)cls_s[c] : (double)k->n;
        wsum += w; pairs += k->n;
    }
    g_pf_pairs = pairs;
    if (wsum <= 0.0 || pairs < ASB_PROOF_MIN_PAIRS) { g_pf_verdict = PFV_NEED; g_pf_n = g_pf_m = 0.0; return; }
    for (int c = 0; c < ASB_PROOF_CLASSES; c++) {
        const asb_proof_cls_t *k = &g_pf.cls[c];
        if (k->n < 2) continue;
        double w = ((cls_s && cls_s[c] > 0.0f) ? (double)cls_s[c] : (double)k->n) / wsum;
        n += w * k->mean;
        var += w * w * (k->m2 / (double)(k->n - 1)) / (double)k->n;
    }
    g_pf_n = n; g_pf_m = 1.96 * sqrt(var > 0.0 ? var : 0.0);
    g_pf_verdict = fabs(n) <= g_pf_m ? PFV_ZERO : (n > 0.0 ? PFV_SAVES : PFV_COSTS);
}
static int asb_proof_load(void) {
    if (g_pf_loaded) return 0;
    g_pf_loaded = 1;
    int rc = 1;
    FILE *f = fopen(ASB_PROOF_FILE, "rb");
    if (f) {
        asb_proof_store_t t;
        if (fread(&t, 1, sizeof(t), f) == sizeof(t) && t.magic == ASB_PROOF_MAGIC && t.version == ASB_PROOF_VERSION && t.size == sizeof(t)) {
            g_pf = t; rc = 0;
        }
        fclose(f);
    }
    if (rc) { asb_proof_init(); g_pf_dirty = 1; }
    asb_proof_estimate(NULL);
    return rc;
}
static int asb_proof_save(long wall, int force) {
    if (!g_pf_loaded) return -1;
    if (!force && (!g_pf_dirty || (g_pf_saved_ts && wall - g_pf_saved_ts < ASB_PROOF_SAVE_S && wall >= g_pf_saved_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_PROOF_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_pf, 1, sizeof(g_pf), f) == sizeof(g_pf);
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_PROOF_FILE) != 0) { remove(tmp); return -1; }
    g_pf_dirty = 0; g_pf_saved_ts = wall;
    return 0;
}

/* A holdout older than the pairing span is set against the learned sessions of its kind around it. */
static void asb_proof_resolve(long wall, const float *cls_s) {
    for (int i = 0; i < ASB_PROOF_PEND; i++) {
        asb_proof_ses_t *p = &g_pf.pend[i];
        if (!p->ts || wall - (long)p->ts < ASB_PROOF_PAIR_S) continue;
        double sum = 0.0; int n = 0;
        for (int j = 0; j < ASB_PROOF_RING; j++) {
            const asb_proof_ses_t *r = &g_pf.ring[j];
            if (!r->ts || r->cls != p->cls || r->mw <= 0.0f) continue;
            long d = (long)r->ts - (long)p->ts;
            if (d < 0) d = -d;
            if (d <= ASB_PROOF_PAIR_S) { sum += r->mw; n++; }
        }
        if (n > 0 && p->mw > 0.0f && p->cls >= 0 && p->cls < ASB_PROOF_CLASSES) {
            double rel = ((double)p->mw - sum / n) / (double)p->mw;
            if (rel > ASB_PROOF_WINSOR) rel = ASB_PROOF_WINSOR;
            if (rel < -ASB_PROOF_WINSOR) rel = -ASB_PROOF_WINSOR;
            asb_proof_cls_t *k = &g_pf.cls[(int)p->cls];
            k->n++;
            double d = rel - k->mean;
            k->mean += d / (double)k->n;
            k->m2 += d * (rel - k->mean);
            snprintf(g_pf_event, sizeof(g_pf_event), "proof: a default-recipe session paired with %d learned one(s): learned %+.1f %%", n, rel * 100.0);
            g_pf_event_new = 1;
        } else g_pf.unpaired++;
        memset(p, 0, sizeof(*p));
        g_pf_dirty = 1; g_pf_sum_dirty = 1; g_pf_saved_ts = 0;
        asb_proof_estimate(cls_s);
    }
}

static void asb_proof_tick(const asb_proof_in_t *in) {
    if (!g_pf_loaded || !in) return;
    long wall = in->wall;
    uint32_t day = (uint32_t)(wall / 86400L);
    if (day != g_pf.day) { g_pf.day = day; g_pf.holds_today = 0; g_pf_dirty = 1; }
    if (!g_pf_seq_init) { g_pf_seq_init = 1; g_pf_seq_seen = in->ses_seq; }
    /* a session closed: a holdout goes to the pending list, a learned one to the ring */
    if (in->ses_seq != g_pf_seq_seen) {
        int held = g_pf_hold_on && in->ses_seq == g_pf_hold_seq + 1;
        int ok = in->ses_s >= ASB_PROOF_MIN_S && in->ses_j > 0.0f && in->ses_cls >= 0 && in->ses_cls < ASB_PROOF_CLASSES;
        float mw = ok ? in->ses_j / in->ses_s * 1000.0f : 0.0f;
        if (held) {
            if (ok && !g_pf_hold_bad) {
                int slot = 0;
                for (int i = 0; i < ASB_PROOF_PEND; i++) if (!g_pf.pend[i].ts) { slot = i; break; } else if (g_pf.pend[i].ts < g_pf.pend[slot].ts) slot = i;
                g_pf.pend[slot].ts = (uint32_t)wall; g_pf.pend[slot].cls = (int8_t)in->ses_cls; g_pf.pend[slot].mw = mw;
                g_pf.holds++;
                snprintf(g_pf_event, sizeof(g_pf_event), "proof: a session on the default recipes measured %.0f mW (%s)", mw, "pairing in 6 h");
                g_pf_event_new = 1;
            } else g_pf.invalid++;
        } else if (ok && !g_pf_learn_bad) {
            asb_proof_ses_t *r = &g_pf.ring[g_pf.ring_head % ASB_PROOF_RING];
            r->ts = (uint32_t)wall; r->cls = (int8_t)in->ses_cls; r->mw = mw;
            g_pf.ring_head = (g_pf.ring_head + 1) % ASB_PROOF_RING;
            if (in->cfg && in->smart) g_pf.since++;
        }
        g_pf_seq_seen = in->ses_seq;
        g_pf_hold_seq = 0; g_pf_hold_on = 0; g_proof_hold = 0; g_pf_hold_bad = 0; g_pf_learn_bad = 0;
        g_pf_dirty = 1; g_pf_sum_dirty = 1;
    }
    if (g_pf.since >= ASB_PROOF_EVERY && !g_pf.armed) { g_pf.armed = 1; g_pf_dirty = 1; g_pf_sum_dirty = 1; }
    int bad_now = in->noexp || in->thermal || in->charging || in->unusual || !in->cfg || !in->smart;
    /* the screen came on: a due holdout starts with this session, if nothing holds it back */
    if (in->screen_on && g_pf_was_on == 0) {
        g_pf_learn_bad = 0;
        if (g_pf.armed && !bad_now && g_pf.holds_today < ASB_PROOF_DAY_MAX) {
            g_proof_hold = 1; g_pf_hold_on = 1; g_pf_hold_bad = 0; g_pf_hold_seq = in->ses_seq;
            g_pf.armed = 0; g_pf.since = 0; g_pf.holds_today++;
            g_pf_dirty = 1; g_pf_sum_dirty = 1;
        }
    }
    if (in->screen_on) {
        if (g_proof_hold && bad_now) { g_proof_hold = 0; g_pf_hold_bad = 1; g_pf_sum_dirty = 1; }   /* the thermal limit or the state wins */
        if (!g_proof_hold && (in->thermal || in->unusual)) g_pf_learn_bad = 1;
    } else if (g_proof_hold && g_pf_was_on == 1) {
        g_proof_hold = 0;      /* the session is over; it is booked when the energy table closes it */
    }
    g_pf_was_on = in->screen_on ? 1 : 0;
    asb_proof_resolve(wall, in->cls_s);
}

static void asb_proof_state(FILE *f) {
    fprintf(f, "proof_hold=%d\nproof_armed=%u\nproof_since=%u\nproof_pairs=%u\nproof_holds=%u\nproof_invalid=%u\nproof_unpaired=%u\n"
               "proof_verdict=%s\nproof_pct_x10=%d\nproof_ci_x10=%d\n",
            g_proof_hold, g_pf.armed, g_pf.since, g_pf_pairs, g_pf.holds, g_pf.invalid, g_pf.unpaired,
            g_pf_vnames[g_pf_verdict], (int)lround(g_pf_n * 1000.0), (int)lround(g_pf_m * 1000.0));
}
static void asb_proof_line(FILE *f, int cfg) {
    int pend = 0;
    for (int i = 0; i < ASB_PROOF_PEND; i++) if (g_pf.pend[i].ts) pend++;
    fprintf(f, "proof|state=%s|verdict=%s|pct_x10=%d|ci_x10=%d|pairs=%u|need_pairs=%u|holds=%u|pending=%d|invalid=%u|unpaired=%u|"
               "since=%u|every=%d|hold_now=%d|unit=screen_on_energy_per_day",
            !cfg ? "off" : (g_proof_hold ? "holdout" : (g_pf.armed ? "armed" : "collecting")), g_pf_vnames[g_pf_verdict],
            (int)lround(g_pf_n * 1000.0), (int)lround(g_pf_m * 1000.0), g_pf_pairs, ASB_PROOF_MIN_PAIRS, g_pf.holds, pend,
            g_pf.invalid, g_pf.unpaired, g_pf.since, ASB_PROOF_EVERY, g_proof_hold);
    static const char *const cn[ASB_PROOF_CLASSES] = { "glance", "light", "media", "heavy", "game" };
    for (int c = 0; c < ASB_PROOF_CLASSES; c++)
        if (g_pf.cls[c].n) fprintf(f, "|%s=%u:%d", cn[c], g_pf.cls[c].n, (int)lround(g_pf.cls[c].mean * 1000.0));
    fprintf(f, "\n");
}

#endif
