/* Smart V8 (U2/A1): the glance predictor.
 *
 * Field (test37, OnePlus 15): screen-on sessions under 90 s cost 4243 mW against 3112 mW for
 * media - the wake lift and the first frames of the lock screen land on every one of them, and
 * 24.6 of them a day were about 34 s long. Most of a day's glances fall into the same half
 * hours (a clock check at night, the commute), so the half hour of the day says a lot about
 * whether the coming session is one.
 *
 * At every screen-on the predictor says "glance" when, for this half hour, at least
 * ASB_GL_MIN_N sessions were seen (decayed counts) and at least ASB_GL_P_GLANCE of them were
 * shorter than ASB_GL_GLANCE_S; a glance that ended under ASB_GL_RECENT_S ago adds weight.
 * At screen-off it learns the session's length and scores the prediction.
 *
 * Shadow first: until ASB_GL_TRUST_N "glance" predictions were scored with a precision of at
 * least ASB_GL_TRUST_PREC, nothing changes. Past that, a Smart wake predicted as a glance gets
 * a smaller and shorter lift (cheap glance, A1); the first touch, an app switch, a cold start
 * or the lock key re-arm the full one, so a wrong prediction costs at most the first frames of
 * the lock screen. Precision falling under the bar (it keeps being scored) takes it back to
 * shadow. No percent of energy is claimed here: whether it saves anything is for the records
 * and a capture to show. */
#ifndef ASB_GLANCE_H
#define ASB_GLANCE_H

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#ifndef ASB_GL_FILE
#define ASB_GL_FILE         "/data/adb/asb/smart_glance.bin"
#endif
#define ASB_GL_MAGIC        0x41534731u   /* "ASG1" */
#define ASB_GL_SLOTS        48
#define ASB_GL_GLANCE_S     90            /* a session shorter than this is a glance */
#define ASB_GL_RECENT_S     900           /* a glance this recent makes the next one likelier */
#define ASB_GL_MIN_N        6.0f
#define ASB_GL_P_GLANCE     0.70f
#define ASB_GL_DECAY        0.97f         /* per session seen in the slot: about a month of habit */
#define ASB_GL_TRUST_N      40u
#define ASB_GL_TRUST_PREC   0.85
#define ASB_GL_CHEAP_DROP   20            /* cheap glance: lift share 20 points lower (floor 50 %) */
#define ASB_GL_CHEAP_MS     2000L         /* and 2 s instead of unlock_lift_s */

typedef struct {
    uint32_t magic, size;
    float    g[ASB_GL_SLOTS], n[ASB_GL_SLOTS];  /* decayed glances / sessions per half hour */
    uint32_t tp, fp, tn, fn;                    /* scored predictions, all time (halved past 2000) */
    uint32_t cheap;                             /* wakes that got the cheap lift */
    uint32_t cheap_rearmed;                     /* of them, re-armed in full by a touch/app */
} asb_gl_store_t;

static asb_gl_store_t g_gl;
static int  g_gl_loaded = 0, g_gl_dirty = 0;
static long g_gl_saved_ts = 0;
static int  g_gl_pred = -1;            /* this session: 1 glance, 0 not, -1 no prediction */
static long g_gl_on_wall = 0;          /* when this session began (wall), 0 = screen off */
static long g_gl_last_glance_end = 0;  /* wall time the last glance ended */
static int  g_gl_cheap_now = 0;        /* this wake's lift is the cheap one */

static int asb_gl_slot(long wall) {
    time_t t = (time_t)wall;
    struct tm tm;
    if (!localtime_r(&t, &tm)) return 0;
    return (tm.tm_hour * 2 + (tm.tm_min >= 30 ? 1 : 0)) % ASB_GL_SLOTS;
}

static void asb_gl_load(void) {
    if (g_gl_loaded) return;
    g_gl_loaded = 1;
    FILE *f = fopen(ASB_GL_FILE, "rb");
    asb_gl_store_t s;
    if (f && fread(&s, sizeof(s), 1, f) == 1 && s.magic == ASB_GL_MAGIC && s.size == sizeof(s)) g_gl = s;
    else { memset(&g_gl, 0, sizeof(g_gl)); g_gl.magic = ASB_GL_MAGIC; g_gl.size = sizeof(g_gl); }
    if (f) fclose(f);
}

static void asb_gl_save(long wall) {
    if (!g_gl_dirty || (g_gl_saved_ts && wall - g_gl_saved_ts < 3600 && wall >= g_gl_saved_ts)) return;
    char tmp[160];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_GL_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return;
    int ok = fwrite(&g_gl, sizeof(g_gl), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (ok && rename(tmp, ASB_GL_FILE) == 0) { g_gl_dirty = 0; g_gl_saved_ts = wall; }
    else remove(tmp);
}

/* Shadow scoring says the "glance" call can be trusted. */
static int asb_gl_trusted(void) {
    uint32_t n = g_gl.tp + g_gl.fp;
    return n >= ASB_GL_TRUST_N && (double)g_gl.tp >= ASB_GL_TRUST_PREC * (double)n;
}

/* The prediction for a session starting now: 1 glance, 0 not, -1 too little seen. */
static int asb_gl_predict(long wall) {
    int s = asb_gl_slot(wall);
    float n = g_gl.n[s], g = g_gl.g[s];
    if (n < ASB_GL_MIN_N) return -1;
    float p = g / n;
    if (g_gl_last_glance_end > 0 && wall - g_gl_last_glance_end >= 0 && wall - g_gl_last_glance_end < ASB_GL_RECENT_S)
        p = p + (1.0f - p) * 0.25f;
    return p >= ASB_GL_P_GLANCE ? 1 : 0;
}

/* Screen on: predict. Returns 1 when this wake should get the cheap lift. */
static int asb_gl_screen_on(long wall, int smart) {
    asb_gl_load();
    g_gl_on_wall = wall;
    g_gl_pred = asb_gl_predict(wall);
    g_gl_cheap_now = (smart && g_gl_pred == 1 && asb_gl_trusted()) ? 1 : 0;
    if (g_gl_cheap_now) { g_gl.cheap++; g_gl_dirty = 1; }
    return g_gl_cheap_now;
}

/* A touch, an app switch, a cold start or the lock key wanted the full lift. */
static void asb_gl_rearmed(void) {
    if (g_gl_cheap_now) { g_gl_cheap_now = 0; g_gl.cheap_rearmed++; g_gl_dirty = 1; }
}

/* Screen off: learn the session and score the prediction. */
static void asb_gl_screen_off(long wall) {
    if (!g_gl_loaded || g_gl_on_wall <= 0) { g_gl_on_wall = 0; return; }
    long dur = wall - g_gl_on_wall;
    g_gl_on_wall = 0;
    g_gl_cheap_now = 0;
    if (dur < 0 || dur > 86400) { g_gl_pred = -1; return; }
    int glance = dur < ASB_GL_GLANCE_S;
    int s = asb_gl_slot(wall - dur);
    g_gl.g[s] = g_gl.g[s] * ASB_GL_DECAY + (glance ? 1.0f : 0.0f);
    g_gl.n[s] = g_gl.n[s] * ASB_GL_DECAY + 1.0f;
    if (g_gl_pred == 1) { if (glance) g_gl.tp++; else g_gl.fp++; }
    else if (g_gl_pred == 0) { if (glance) g_gl.fn++; else g_gl.tn++; }
    if (g_gl.tp + g_gl.fp + g_gl.tn + g_gl.fn > 2000) {
        g_gl.tp /= 2; g_gl.fp /= 2; g_gl.tn /= 2; g_gl.fn /= 2;
    }
    if (glance) g_gl_last_glance_end = wall;
    g_gl_pred = -1;
    g_gl_dirty = 1;
    asb_gl_save(wall);
}

/* One line for the state file. */
static void asb_gl_state(FILE *f) {
    uint32_t pg = g_gl.tp + g_gl.fp;
    fprintf(f, "glance_mode=%s\nglance_scored=%u\nglance_tp=%u\nglance_fp=%u\nglance_tn=%u\nglance_fn=%u\n"
               "glance_cheap=%u\nglance_cheap_rearmed=%u\nglance_precision_pct=%d\n",
            asb_gl_trusted() ? "applied" : "shadow", g_gl.tp + g_gl.fp + g_gl.tn + g_gl.fn,
            g_gl.tp, g_gl.fp, g_gl.tn, g_gl.fn, g_gl.cheap, g_gl.cheap_rearmed,
            pg ? (int)(100.0 * g_gl.tp / pg + 0.5) : -1);
}

#endif
