/* Smart V8 (U3): the next-app predictor, in shadow (G2).
 *
 * Multitasking (T2 working set, T10 file-cache prefetch) and the lifts need to know which app
 * comes next. A first-order chain of foreground switches between the apps used most, with an
 * hour-of-day correction, gives the three likeliest:
 *
 *   score(j | i, hour) = (T[i][j] + 0.5 * u_j / U) / (R_i + 0.5)  x  h_j(hour)
 *
 * T[i][j] decayed switches from app i to app j (x0.98 per switch out of i, about the last 50),
 * R_i their sum, u_j / U the share of entries into j (the prior that fills a thin row), and
 * h_j(hour) how much likelier j is in this two-hour bucket than on its average (0.5 .. 2).
 * SystemUI, launchers and keyboards are not apps here: A -> launcher -> B is a switch A -> B.
 *
 * Bounded: ASB_NX_APPS apps (the least used one gives its slot to a new app; its row and column
 * are cleared), package names kept for the consumers, nothing else about the app.
 *
 * Shadow first: at every entry into an app the three likeliest next apps are written down; the
 * next switch scores hit@1 / hit@3. Only once ASB_NX_TRUST_N switches were scored with hit@3 of
 * at least ASB_NX_TRUST_HIT does asb_next_top3(..., 1) answer; precision falling under the bar
 * (it keeps being scored, halved past 4000 so it follows the recent weeks) takes it back. Nothing
 * acts on it in this stage: the T2/T10 consumers come later and must ask for trusted answers. */
#ifndef ASB_NEXTAPP_H
#define ASB_NEXTAPP_H

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#ifndef ASB_NX_FILE
#define ASB_NX_FILE        "/data/adb/asb/smart_next.bin"
#endif
#define ASB_NX_MAGIC       0x41534e31u   /* "ASN1" */
#define ASB_NX_APPS        32
#define ASB_NX_HB          12            /* two-hour buckets */
#define ASB_NX_DECAY       0.98f
#define ASB_NX_USE_DECAY   0.995f
#define ASB_NX_MIN_ROW     3.0f          /* a prediction needs this many switches out of the app */
#define ASB_NX_TRUST_N     100u
#define ASB_NX_TRUST_HIT   0.60
#define ASB_NX_TOP         3

typedef struct {
    uint32_t magic, size;
    uint64_t hash[ASB_NX_APPS];
    char     pkg[ASB_NX_APPS][64];
    float    use[ASB_NX_APPS];
    float    hour[ASB_NX_APPS][ASB_NX_HB];
    float    tr[ASB_NX_APPS][ASB_NX_APPS];
    uint32_t scored, hit1, hit3, nopred, switches, evicted;
} asb_nx_store_t;

static asb_nx_store_t g_nx;
static int  g_nx_loaded = 0, g_nx_dirty = 0;
static long g_nx_saved_ts = 0;
static int  g_nx_cur = -1;                      /* slot of the app in front */
static uint64_t g_nx_pred[ASB_NX_TOP];          /* hashes predicted at the entry into g_nx_cur */
static int  g_nx_pred_n = 0;

static int asb_nx_bucket(long wall) {
    time_t t = (time_t)wall;
    struct tm tm;
    if (!localtime_r(&t, &tm)) return 0;
    return (tm.tm_hour / 2) % ASB_NX_HB;
}

static void asb_nx_load(void) {
    if (g_nx_loaded) return;
    g_nx_loaded = 1;
    static asb_nx_store_t s;
    FILE *f = fopen(ASB_NX_FILE, "rb");
    if (f && fread(&s, sizeof(s), 1, f) == 1 && s.magic == ASB_NX_MAGIC && s.size == sizeof(s)) {
        g_nx = s;
        for (int i = 0; i < ASB_NX_APPS; i++) g_nx.pkg[i][sizeof(g_nx.pkg[i]) - 1] = 0;
    } else {
        memset(&g_nx, 0, sizeof(g_nx));
        g_nx.magic = ASB_NX_MAGIC;
        g_nx.size = sizeof(g_nx);
    }
    if (f) fclose(f);
}

static void asb_nx_save(long wall, int force) {
    if (!g_nx_loaded || !g_nx_dirty) return;
    if (!force && g_nx_saved_ts && wall - g_nx_saved_ts < 3600 && wall >= g_nx_saved_ts) return;
    char tmp[200];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_NX_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return;
    int ok = fwrite(&g_nx, sizeof(g_nx), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (ok && rename(tmp, ASB_NX_FILE) == 0) { g_nx_dirty = 0; g_nx_saved_ts = wall; }
    else remove(tmp);
}

static int asb_nx_find(uint64_t h) {
    if (!h) return -1;
    for (int i = 0; i < ASB_NX_APPS; i++) if (g_nx.hash[i] == h) return i;
    return -1;
}

/* The slot of an app, taking the least used one (never the app in front) when it is new. */
static int asb_nx_slot(uint64_t h, const char *pkg) {
    int s = asb_nx_find(h);
    if (s >= 0) return s;
    int pick = -1;
    for (int i = 0; i < ASB_NX_APPS; i++) {
        if (!g_nx.hash[i]) { pick = i; break; }
        if (i == g_nx_cur) continue;
        if (pick < 0 || g_nx.use[i] < g_nx.use[pick]) pick = i;
    }
    if (pick < 0) return -1;
    if (g_nx.hash[pick]) g_nx.evicted++;
    g_nx.hash[pick] = h;
    snprintf(g_nx.pkg[pick], sizeof(g_nx.pkg[pick]), "%s", pkg ? pkg : "");
    g_nx.use[pick] = 0.0f;
    memset(g_nx.hour[pick], 0, sizeof(g_nx.hour[pick]));
    memset(g_nx.tr[pick], 0, sizeof(g_nx.tr[pick]));
    for (int i = 0; i < ASB_NX_APPS; i++) g_nx.tr[i][pick] = 0.0f;
    return pick;
}

/* The likeliest next apps after app `from` in this bucket: their slots, best first. */
static int asb_nx_predict(int from, int bucket, int out[ASB_NX_TOP]) {
    if (from < 0 || from >= ASB_NX_APPS) return 0;
    float row = 0.0f, utot = 0.0f;
    for (int j = 0; j < ASB_NX_APPS; j++) { row += g_nx.tr[from][j]; utot += g_nx.use[j]; }
    if (row < ASB_NX_MIN_ROW || utot <= 0.0f) return 0;
    float best[ASB_NX_TOP] = { 0.0f, 0.0f, 0.0f };
    int n = 0;
    for (int j = 0; j < ASB_NX_APPS; j++) {
        if (j == from || !g_nx.hash[j]) continue;
        float p = (g_nx.tr[from][j] + 0.5f * g_nx.use[j] / utot) / (row + 0.5f);
        float ht = 0.0f;
        for (int b = 0; b < ASB_NX_HB; b++) ht += g_nx.hour[j][b];
        float hf = (g_nx.hour[j][bucket] + 0.5f) / (ht / ASB_NX_HB + 0.5f);
        if (hf < 0.5f) hf = 0.5f;
        if (hf > 2.0f) hf = 2.0f;
        float sc = p * hf;
        if (sc <= 0.0f) continue;
        int at = n < ASB_NX_TOP ? n : ASB_NX_TOP;
        while (at > 0 && best[at - 1] < sc) at--;
        if (at >= ASB_NX_TOP) continue;
        for (int k = (n < ASB_NX_TOP ? n : ASB_NX_TOP - 1); k > at; k--) { best[k] = best[k - 1]; out[k] = out[k - 1]; }
        best[at] = sc; out[at] = j;
        if (n < ASB_NX_TOP) n++;
    }
    return n;
}

/* Shadow scoring says the top-3 can be trusted (G2). */
static int asb_nx_trusted(void) {
    return g_nx.scored >= ASB_NX_TRUST_N && (double)g_nx.hit3 >= ASB_NX_TRUST_HIT * (double)g_nx.scored;
}

/* An app came to the front (SystemUI / launchers / keyboards are filtered by the caller). */
static void asb_nx_front(uint64_t h, const char *pkg, long wall) {
    if (!h) return;
    asb_nx_load();
    int j = asb_nx_slot(h, pkg);
    if (j < 0 || j == g_nx_cur) return;
    if (g_nx_cur >= 0 && g_nx.hash[g_nx_cur]) {
        if (g_nx_pred_n > 0) {
            g_nx.scored++;
            for (int k = 0; k < g_nx_pred_n; k++) if (g_nx_pred[k] == h) { g_nx.hit3++; if (k == 0) g_nx.hit1++; break; }
        } else {
            g_nx.nopred++;
        }
        for (int k = 0; k < ASB_NX_APPS; k++) g_nx.tr[g_nx_cur][k] *= ASB_NX_DECAY;
        g_nx.tr[g_nx_cur][j] += 1.0f;
        g_nx.switches++;
    }
    int b = asb_nx_bucket(wall);
    for (int k = 0; k < ASB_NX_APPS; k++) g_nx.use[k] *= ASB_NX_USE_DECAY;
    g_nx.use[j] += 1.0f;
    for (int k = 0; k < ASB_NX_HB; k++) g_nx.hour[j][k] *= ASB_NX_USE_DECAY;
    g_nx.hour[j][b] += 1.0f;
    if (g_nx.scored > 4000) { g_nx.scored /= 2; g_nx.hit1 /= 2; g_nx.hit3 /= 2; g_nx.nopred /= 2; }
    g_nx_cur = j;
    int out[ASB_NX_TOP] = { 0, 0, 0 };
    g_nx_pred_n = asb_nx_predict(j, b, out);
    for (int k = 0; k < g_nx_pred_n; k++) g_nx_pred[k] = g_nx.hash[out[k]];
    g_nx_dirty = 1;
    asb_nx_save(wall, 0);
}

/* The API for the stage-3/6 consumers (T2 working set, T10 prefetch): the three likeliest next
 * apps after the one in front, best first - hashes and package names (pointers into the store,
 * valid until the next asb_nx_front). need_trusted = 1 answers only after the shadow period
 * proved the predictions (G2); a consumer that acts must pass 1. Returns how many (0..3). */
__attribute__((unused))
static int asb_next_top3(uint64_t hashes[ASB_NX_TOP], const char *pkgs[ASB_NX_TOP], int need_trusted) {
    if (!g_nx_loaded || (need_trusted && !asb_nx_trusted())) return 0;
    int n = 0;
    for (int k = 0; k < g_nx_pred_n && n < ASB_NX_TOP; k++) {
        int s = asb_nx_find(g_nx_pred[k]);
        if (s < 0) continue;
        if (hashes) hashes[n] = g_nx.hash[s];
        if (pkgs) pkgs[n] = g_nx.pkg[s];
        n++;
    }
    return n;
}

static void asb_nx_state(FILE *f) {
    int apps = 0;
    for (int i = 0; i < ASB_NX_APPS; i++) if (g_nx.hash[i]) apps++;
    fprintf(f, "next_mode=%s\nnext_scored=%u\nnext_hit1=%u\nnext_hit3=%u\nnext_hit3_pct=%d\nnext_nopred=%u\n"
               "next_switches=%u\nnext_apps=%d\nnext_evicted=%u\nnext_pred_now=%d\n",
            asb_nx_trusted() ? "trusted" : "shadow", g_nx.scored, g_nx.hit1, g_nx.hit3,
            g_nx.scored ? (int)(100.0 * g_nx.hit3 / g_nx.scored + 0.5) : -1, g_nx.nopred,
            g_nx.switches, apps, g_nx.evicted, g_nx_pred_n);
}

#endif
