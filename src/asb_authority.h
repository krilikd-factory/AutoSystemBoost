/* Smart V8 stage 4 (R1, R5/R6/R9 guards, G4, G5): the governor's choice points of the new authority.
 *
 * Stage 4 lives mostly in runtime/asb_smart_authority.sh (the "desk": authority per class, the
 * proposals the user accepts or declines, the daily limit of automatic changes, the journal and
 * its undo, "don't touch this app"). The governor adds only what needs the frame windows and the
 * app in front:
 *
 *  - R1, a refresh ceiling per app and kind of use. Reading (an app of the "light" kind) and video
 *    (a feed app while audio plays) may run below the panel's top rate; scrolling feeds, heavy apps
 *    and games keep it. An app of the eight recipe apps that shows ASB_AU_QUAL clean windows of one
 *    such kind becomes a candidate ("want" line); the desk grants the test by itself on autopilot
 *    (smart_refresh=3, after the class's report period) or after the user's yes (ask). The test is
 *    the R4 pattern: the smoothness probe's three-minute windows alternate the full rate (arm 0)
 *    and the ceiling (arm 1); a window counts only when its arm, its kind of use and the app held
 *    from start to end, with no thermal cap or veto, no no-experiment state (G6) and the video
 *    owner not holding the rate. The ceiling is kept when both arms have ASB_AU_MIN_WIN windows
 *    and ASB_AU_MIN_FR frames, the ceiling's mean power is at least ASB_AU_KEEP_REL lower and the
 *    G3 refresh guard (late frames) holds; after ASB_AU_MAX_WIN windows each it is "no difference".
 *    The kept value lives in the app's recipe (RL_REFRESH, source refresh_pairs) and is re-checked
 *    after 21 days. The governor never writes the rate: it writes its CHOICE
 *    (/dev/.asb/smart_refresh_choice) and the owner, runtime/asb_ltpo_touch.sh (ltpo_force=1),
 *    applies it at the next touch. Without that owner R1 stays off and says why.
 *  - Guards (G3 class refresh_rate): late frames (in the test and in every kept window after it)
 *    and the user's own choice - the owner counts every time it finds the rate changed by someone
 *    else while a ceiling is in force (/dev/.asb/smart_refresh_manual); such a change ends the
 *    ceiling for that app for ASB_AU_HOLD_S. The user's choice always wins.
 *  - R5's guard "the user opened the app": the apps the desk restricted are watched as the app in
 *    front; each opening is a line in the summary, the desk lifts the restriction from it.
 *  - The desk's undo and "don't touch" reach the governor through its files (re-read only when
 *    they change, at most every ASB_AU_READ_S): an undone or untouchable app gets no ceiling.
 *
 * Nothing here claims a saving: the kept ceiling's power figures are the measured ones. */
#ifndef ASB_AUTHORITY_H
#define ASB_AUTHORITY_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "asb_guard.h"
#include "asb_recipe.h"

#ifndef ASB_AU_FILE
#define ASB_AU_FILE        "/data/adb/asb/smart_authority.bin"
#endif
#ifndef ASB_AU_SUMMARY
#define ASB_AU_SUMMARY     "/dev/.asb/smart_authority.txt"
#endif
#ifndef ASB_AU_DIR
#define ASB_AU_DIR         "/data/adb/asb/smart_auth"
#endif
#ifndef ASB_AU_CHOICE
#define ASB_AU_CHOICE      "/dev/.asb/smart_refresh_choice"
#endif
#ifndef ASB_AU_MANUAL
#define ASB_AU_MANUAL      "/dev/.asb/smart_refresh_manual"
#endif
#ifndef ASB_AU_MODES
#define ASB_AU_MODES       "/data/adb/asb/ltpo_touch.modes"
#endif
#ifndef ASB_AU_TOUCH_PID
#define ASB_AU_TOUCH_PID   "/data/adb/asb/ltpo_touch.pid"
#endif
#ifndef ASB_AU_VIDEO_HELD
#define ASB_AU_VIDEO_HELD  "/data/adb/asb/ltpo_video.lowered"
#endif

#define ASB_AU_MAGIC       0x41535541u   /* "ASUA" */
#define ASB_AU_VERSION     1u
#define ASB_AU_APPS        16
#define ASB_AU_QUAL        6             /* clean windows of one kind before an app is a candidate */
#define ASB_AU_MIN_WIN     4             /* windows per arm before a verdict */
#define ASB_AU_MAX_WIN     8             /* windows per arm before "no difference" */
#define ASB_AU_MIN_FR      3000          /* frames per arm before a verdict */
#define ASB_AU_KEEP_REL    0.03          /* the ceiling's mean power must be this much lower to be kept */
#define ASB_AU_MIN_CAP     60            /* never below this rate */
#define ASB_AU_RECHECK_S   (21L * 86400)
#define ASB_AU_HOLD_S      (14L * 86400) /* a guard ends the ceiling of that app this long */
#define ASB_AU_UNDO_S      (30L * 86400) /* an undone app is not proposed again for this long */
#define ASB_AU_READ_S      30
#define ASB_AU_SAVE_S      600
#define ASB_AU_SUM_S       60
#define ASB_AU_NOTOUCH     32
#define ASB_AU_WATCH       16            /* R5: restricted apps watched for an opening */
#define ASB_AU_OPENED      8

enum { AUC_READ = 0, AUC_VIDEO, AUC_N };
static const char *const g_au_cls_names[AUC_N] = { "reading", "video" };
enum { AU_NONE = 0, AU_WANT, AU_TESTING, AU_KEPT, AU_NODIFF, AU_GUARD, AU_UNDONE, AU_N };
static const char *const g_au_state_names[AU_N] = { "-", "waiting", "testing", "kept", "no_difference", "guard", "undone" };
enum { AUO_OFF = 0, AUO_NO_OWNER, AUO_NO_MODES, AUO_LIVE };
static const char *const g_au_owner_names[4] = { "off", "no_owner", "no_lower_mode", "live" };

typedef struct {
    uint64_t key;
    char     pkg[64];
    uint8_t  cls, state, arm, guard;     /* guard: the G3 guard that ended it + 1, 0 none */
    uint16_t cap, qual;
    uint32_t ts;                         /* when the state began */
    uint32_t grant_ts;                   /* the desk's grant the test runs under */
    uint32_t win[2], fr[2], jk[2];
    float    mw[2];
    uint32_t kwin, kfr, kjk;             /* windows under the kept ceiling (the late-frame guard) */
} asb_au_app_t;

typedef struct {
    uint32_t magic, version, size;
    uint32_t tests, kept, nodiff, guards, undone, manual;
    asb_au_app_t app[ASB_AU_APPS];
} asb_au_store_t;

typedef struct {
    int         cfg;          /* smart_refresh: 0 off, 1 report, 2 ask, 3 autopilot */
    int         smart;        /* Smart profile, enabled */
    int         screen_on;
    int         kind;         /* g_rcp_kind */
    int         audio;        /* audio playing */
    int         thermal;      /* a thermal cap, veto or cooldown */
    int         noexp;        /* a no-experiment state (G6) */
    uint64_t    hash;         /* the app in front, 0 none */
    const char *pkg;
    long        wall;
} asb_au_in_t;

static asb_au_store_t g_au;
static int  g_au_loaded = 0, g_au_dirty = 0, g_au_sum_dirty = 1;
static long g_au_saved_ts = 0, g_au_sum_ts = 0, g_au_read_ts = 0;
static int  g_au_cfg = 0, g_au_owner = AUO_OFF, g_au_max = 0, g_au_cand_cap = 0;
static int  g_au_choice = 0;                 /* the ceiling written now, 0 none */
static char g_au_choice_pkg[64];
static int  g_au_choice_written = -1;
static long g_au_choice_ts = 0;
static long g_au_manual_seen = -1;           /* the owner's counter as last read */
static int  g_au_front = -1, g_au_front_cls = -1;
static int  g_au_g3 = -1;
/* the desk's files */
static struct { char pkg[64]; long ts; } g_au_grant[ASB_AU_APPS];
static int  g_au_ngrant = 0;
static char g_au_notouch[ASB_AU_NOTOUCH][64];
static int  g_au_nnotouch = 0;
static struct { char pkg[64]; long ts; } g_au_undo[ASB_AU_APPS];
static int  g_au_nundo = 0;
static char g_au_watch[ASB_AU_WATCH][64];
static int  g_au_nwatch = 0;
static long g_au_desk_sig = -1;
/* R5: openings of restricted apps (newest last) */
static struct { char pkg[64]; long ts; } g_au_opened[ASB_AU_OPENED];
static int  g_au_nopened = 0;
static char g_au_prev_pkg[64];
/* the window in progress */
static int  g_au_w_n = 0, g_au_w_arm = -1, g_au_w_cls = -1, g_au_w_bad = 0;
static int  g_au_held_video = 0;
static char g_au_event[200];
static int  g_au_event_new = 0;

static void asb_au_init(void) {
    memset(&g_au, 0, sizeof(g_au));
    g_au.magic = ASB_AU_MAGIC; g_au.version = ASB_AU_VERSION; g_au.size = (uint32_t)sizeof(g_au);
}

static int asb_au_load(void) {
    if (g_au_loaded) return 0;
    g_au_loaded = 1;
    static asb_au_store_t s;
    int rc = 1;
    FILE *f = fopen(ASB_AU_FILE, "rb");
    if (f) {
        if (fread(&s, sizeof(s), 1, f) == 1 && s.magic == ASB_AU_MAGIC && s.version == ASB_AU_VERSION && s.size == sizeof(s)) {
            g_au = s;
            for (int i = 0; i < ASB_AU_APPS; i++) {
                g_au.app[i].pkg[sizeof(g_au.app[i].pkg) - 1] = 0;
                if (g_au.app[i].state >= AU_N) g_au.app[i].state = AU_NONE;
                if (g_au.app[i].cls >= AUC_N) g_au.app[i].cls = AUC_READ;
                g_au.app[i].arm &= 1;
            }
            rc = 0;
        } else rc = 2;
        fclose(f);
    }
    if (rc) { asb_au_init(); g_au_dirty = 1; }
    g_au_g3 = asb_g3_lever("refresh_rate", G3C_REFRESH);
    return rc;
}

static int asb_au_save(long wall, int force) {
    if (!g_au_loaded) return -1;
    if (!force && (!g_au_dirty || (g_au_saved_ts && wall - g_au_saved_ts < ASB_AU_SAVE_S && wall >= g_au_saved_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_AU_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_au, sizeof(g_au), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_AU_FILE) != 0) { remove(tmp); return -1; }
    g_au_dirty = 0; g_au_saved_ts = wall;
    return 0;
}

static int asb_au_pkgok(const char *p) {
    if (!p || !*p || strlen(p) >= 64) return 0;
    int dot = 0;
    for (const char *c = p; *c; c++) {
        if (*c == '.') dot = 1;
        else if (!((*c >= 'a' && *c <= 'z') || (*c >= 'A' && *c <= 'Z') || (*c >= '0' && *c <= '9') || *c == '_')) return 0;
    }
    return dot;
}

/* ---- the desk's files: granted (class|target|value|by|ts|seq), notouch (one app a line),
 * undo (class|target|ts). Read only when one of them changed. ---------------------------------- */
static long asb_au_sig1(const char *path) {
    struct stat st;
    if (stat(path, &st) != 0) return 0;
    return (long)st.st_mtime * 131L + (long)st.st_size * 7L + (long)(st.st_ino & 0xffff);
}
static void asb_au_read_desk(void) {
    char p[300], line[256];
    long sig = 0;
    snprintf(p, sizeof(p), "%s/granted", ASB_AU_DIR); sig += asb_au_sig1(p);
    snprintf(p, sizeof(p), "%s/notouch", ASB_AU_DIR); sig += 3 * asb_au_sig1(p);
    snprintf(p, sizeof(p), "%s/undo", ASB_AU_DIR); sig += 5 * asb_au_sig1(p);
    if (sig == g_au_desk_sig) return;
    g_au_desk_sig = sig;
    g_au_ngrant = g_au_nnotouch = g_au_nundo = g_au_nwatch = 0;
    snprintf(p, sizeof(p), "%s/granted", ASB_AU_DIR);
    FILE *f = fopen(p, "r");
    if (f) {
        while (fgets(line, sizeof(line), f)) {
            char *fl[6] = {0}; int n = 0; char *s = line;
            line[strcspn(line, "\r\n")] = 0;
            while (n < 6) { fl[n++] = s; char *b = strchr(s, '|'); if (!b) break; *b = 0; s = b + 1; }
            if (n < 5 || !asb_au_pkgok(fl[1])) continue;
            if (!strcmp(fl[0], "refresh") && g_au_ngrant < ASB_AU_APPS) {
                snprintf(g_au_grant[g_au_ngrant].pkg, 64, "%.63s", fl[1]);
                g_au_grant[g_au_ngrant++].ts = atol(fl[4]);
            } else if (!strcmp(fl[0], "background") && g_au_nwatch < ASB_AU_WATCH) {
                snprintf(g_au_watch[g_au_nwatch++], 64, "%.63s", fl[1]);
            }
        }
        fclose(f);
    }
    snprintf(p, sizeof(p), "%s/notouch", ASB_AU_DIR);
    if ((f = fopen(p, "r"))) {
        while (fgets(line, sizeof(line), f) && g_au_nnotouch < ASB_AU_NOTOUCH) {
            line[strcspn(line, "\r\n")] = 0;
            if (asb_au_pkgok(line)) snprintf(g_au_notouch[g_au_nnotouch++], 64, "%.63s", line);
        }
        fclose(f);
    }
    snprintf(p, sizeof(p), "%s/undo", ASB_AU_DIR);
    if ((f = fopen(p, "r"))) {
        while (fgets(line, sizeof(line), f) && g_au_nundo < ASB_AU_APPS) {
            char *fl[3] = {0}; int n = 0; char *s = line;
            line[strcspn(line, "\r\n")] = 0;
            while (n < 3) { fl[n++] = s; char *b = strchr(s, '|'); if (!b) break; *b = 0; s = b + 1; }
            if (n < 3 || strcmp(fl[0], "refresh") || !asb_au_pkgok(fl[1])) continue;
            snprintf(g_au_undo[g_au_nundo].pkg, 64, "%.63s", fl[1]);
            g_au_undo[g_au_nundo++].ts = atol(fl[2]);
        }
        fclose(f);
    }
    g_au_sum_dirty = 1;
}
static long asb_au_granted(const char *pkg) {
    for (int i = 0; i < g_au_ngrant; i++) if (!strcmp(g_au_grant[i].pkg, pkg)) return g_au_grant[i].ts > 0 ? g_au_grant[i].ts : 1;
    return 0;
}
static int asb_au_notouch(const char *pkg) {
    for (int i = 0; i < g_au_nnotouch; i++) if (!strcmp(g_au_notouch[i], pkg)) return 1;
    return 0;
}
static long asb_au_undone(const char *pkg) {
    for (int i = 0; i < g_au_nundo; i++) if (!strcmp(g_au_undo[i].pkg, pkg)) return g_au_undo[i].ts > 0 ? g_au_undo[i].ts : 1;
    return 0;
}
static int asb_au_watched(const char *pkg) {
    for (int i = 0; i < g_au_nwatch; i++) if (!strcmp(g_au_watch[i], pkg)) return 1;
    return 0;
}

/* ---- the owner: the panel's modes it published, and whether it runs ------------------------ */
static void asb_au_read_panel(void) {
    g_au_max = 0; g_au_cand_cap = 0;
    if (access(ASB_AU_TOUCH_PID, F_OK) != 0) { g_au_owner = AUO_NO_OWNER; return; }
    FILE *f = fopen(ASB_AU_MODES, "r");
    if (!f) { g_au_owner = AUO_NO_OWNER; return; }
    char line[160];
    int modes[12], nm = 0;
    while (fgets(line, sizeof(line), f)) {
        int v;
        if (sscanf(line, "max=%d", &v) == 1 && v >= 30 && v <= 480) g_au_max = v;
        else if (!strncmp(line, "modes=", 6)) {
            char *s = line + 6;
            while (*s && nm < 12) {
                char *e;
                long m = strtol(s, &e, 10);
                if (e == s) { s++; continue; }
                if (m >= 30 && m <= 480) modes[nm++] = (int)m;
                s = e;
            }
        }
    }
    fclose(f);
    /* the candidate: the highest panel mode under the top one, not below ASB_AU_MIN_CAP */
    for (int i = 0; i < nm; i++)
        if (modes[i] < g_au_max && modes[i] >= ASB_AU_MIN_CAP && modes[i] > g_au_cand_cap) g_au_cand_cap = modes[i];
    g_au_owner = (g_au_max > 0 && g_au_cand_cap > 0) ? AUO_LIVE : AUO_NO_MODES;
}
static long asb_au_read_manual(void) {
    FILE *f = fopen(ASB_AU_MANUAL, "r");
    if (!f) return 0;
    long v = 0;
    if (fscanf(f, "%ld", &v) != 1 || v < 0) v = 0;
    fclose(f);
    return v;
}

static int asb_au_find(uint64_t key) {
    if (!key) return -1;
    for (int i = 0; i < ASB_AU_APPS; i++) if (g_au.app[i].key == key) return i;
    return -1;
}
static int asb_au_slot(uint64_t key, const char *pkg, long wall) {
    int i = asb_au_find(key);
    if (i >= 0 || !key || !asb_au_pkgok(pkg)) return i;
    int pick = -1;
    for (int j = 0; j < ASB_AU_APPS && pick < 0; j++) if (!g_au.app[j].key) pick = j;
    /* else the oldest entry that holds nothing (no test, no ceiling, no hold) */
    long oldest = 0;
    for (int j = 0; j < ASB_AU_APPS; j++) {
        asb_au_app_t *a = &g_au.app[j];
        if (pick >= 0) break;
        if (a->state != AU_NONE && a->state != AU_WANT && a->state != AU_NODIFF) continue;
        if (oldest == 0 || (long)a->ts < oldest) { oldest = (long)a->ts; pick = j; }
    }
    if (pick < 0) return -1;
    memset(&g_au.app[pick], 0, sizeof(g_au.app[pick]));
    g_au.app[pick].key = key;
    snprintf(g_au.app[pick].pkg, sizeof(g_au.app[pick].pkg), "%s", pkg);
    g_au.app[pick].ts = (uint32_t)wall;
    g_au_dirty = 1; g_au_sum_dirty = 1;
    return pick;
}

/* The kind of use R1 knows: reading (a "light" app), video (a feed app while audio plays). */
static int asb_au_class_of(int kind, int audio) {
    if (kind == RK_LIGHT) return AUC_READ;
    if (kind == RK_FEED && audio) return AUC_VIDEO;
    return -1;
}

static void asb_au_recipe(const asb_au_app_t *a, int v, long wall) {
    int ai = asb_rcp_app_find(a->key);
    if (ai < 0) return;
    asb_rcp_set(&g_rcp.app[ai].v[RL_REFRESH], v, RS_REFRESH, 1, (uint32_t)wall,
                (uint32_t)(a->win[0] + a->win[1]), a->cls, 0);
}

static void asb_au_set(asb_au_app_t *a, int st, long wall) {
    if (a->state == st) return;
    a->state = (uint8_t)st; a->ts = (uint32_t)wall;
    g_au_dirty = 1; g_au_sum_dirty = 1;
}
static void asb_au_reset_test(asb_au_app_t *a) {
    memset(a->win, 0, sizeof(a->win)); memset(a->fr, 0, sizeof(a->fr)); memset(a->jk, 0, sizeof(a->jk));
    memset(a->mw, 0, sizeof(a->mw));
    a->kwin = a->kfr = a->kjk = 0;
    a->arm = 0;
}

/* A guard fired: the ceiling ends for this app (the desk journals it as a rollback). */
static void asb_au_guard(asb_au_app_t *a, int g, long wall) {
    a->guard = (uint8_t)(g + 1);
    asb_au_set(a, AU_GUARD, wall);
    asb_au_recipe(a, 0, wall);
    g_au.guards++;
    snprintf(g_au_event, sizeof(g_au_event), "refresh ceiling: %.47s - %s guard (%s), back to the full rate",
             a->pkg, g_g3_class_names[G3C_REFRESH], g >= 0 && g < G3_N ? g_g3_names[g] : "-");
    g_au_event_new = 1;
}

/* ---- the verdict of a test ------------------------------------------------------------------ */
static void asb_au_verdict(asb_au_app_t *a, long wall) {
    int enough = a->win[0] >= ASB_AU_MIN_WIN && a->win[1] >= ASB_AU_MIN_WIN &&
                 a->fr[0] >= ASB_AU_MIN_FR && a->fr[1] >= ASB_AU_MIN_FR;
    int full = a->win[0] >= ASB_AU_MAX_WIN && a->win[1] >= ASB_AU_MAX_WIN;
    if (!enough && !full) return;
    double m0 = a->win[0] ? (double)a->mw[0] / (double)a->win[0] : 0.0, m1 = a->win[1] ? (double)a->mw[1] / (double)a->win[1] : 0.0;
    asb_g3_read_t base, at, now;
    asb_g3_unknown(&base); asb_g3_unknown(&at); asb_g3_unknown(&now);
    base.jank_x10 = a->fr[0] ? (int)(1000.0 * a->jk[0] / a->fr[0]) : -1;
    now.jank_x10 = a->fr[1] ? (int)(1000.0 * a->jk[1] / a->fr[1]) : -1;
    int g = asb_g3_judge(g_au_g3, &base, &at, &now, wall);
    if (g >= 0) { asb_au_guard(a, g, wall); return; }
    if (enough && m0 > 0.0 && m1 > 0.0 && m1 <= m0 * (1.0 - ASB_AU_KEEP_REL)) {
        asb_au_set(a, AU_KEPT, wall);
        a->kwin = a->kfr = a->kjk = 0;
        g_au.kept++;
        asb_au_recipe(a, a->cap, wall);
        snprintf(g_au_event, sizeof(g_au_event), "refresh ceiling: %.47s %s at %d Hz kept (%.0f -> %.0f mW, late frames %.1f %% -> %.1f %%)",
                 a->pkg, g_au_cls_names[a->cls], a->cap, m0, m1, base.jank_x10 / 10.0, now.jank_x10 / 10.0);
        g_au_event_new = 1;
    } else if (full) {
        asb_au_set(a, AU_NODIFF, wall);
        g_au.nodiff++;
        asb_au_recipe(a, 0, wall);
        snprintf(g_au_event, sizeof(g_au_event), "refresh ceiling: %.47s %s at %d Hz - no difference (%.0f -> %.0f mW), full rate",
                 a->pkg, g_au_cls_names[a->cls], a->cap, m0, m1);
        g_au_event_new = 1;
    }
}

/* Every tick of a smoothness window (after asb_jd_feed): what was in force this tick. A window
 * counts for R1 only if every one of its ticks was. */
static void asb_au_sample(int noexp, int thermal) {
    if (!g_au_loaded) return;
    if (g_jd_n <= 1) { g_au_w_n = 0; g_au_w_arm = -1; g_au_w_cls = -1; g_au_w_bad = 0; }
    int arm = g_au_choice > 0 ? 1 : 0;
    g_au_w_n++;
    if (g_au_w_arm == -1) g_au_w_arm = arm; else if (g_au_w_arm != arm) g_au_w_arm = -2;
    if (g_au_w_cls == -1) g_au_w_cls = g_au_front_cls; else if (g_au_w_cls != g_au_front_cls) g_au_w_cls = -2;
    if (noexp || thermal || g_au_held_video) g_au_w_bad = 1;
}

/* One finished frame window of the app in front - called BEFORE asb_jd_window, which resets the
 * window's power figures. */
static void asb_au_window(uint64_t hash, const char *pkg, long df, long dj, long wall) {
    if (!g_au_loaded || !hash || !asb_au_pkgok(pkg) || df <= 0 || dj < 0 || dj > df) return;
    int ok = g_au_w_n > 0 && g_au_w_n == g_jd_n && g_au_w_cls >= 0 && !g_au_w_bad && !g_jd_therm;
    double mw = g_jd_mw_n ? g_jd_mw_sum / g_jd_mw_n : 0.0;
    int i = asb_au_find(hash);
    int recipe = asb_rcp_app_find(hash);
    if (i < 0) {
        if (!ok || g_au_cfg <= 0 || recipe < 0 || (g_rcp.app[recipe].v[RL_LEAN].flags & RF_LIVE)) return;
        i = asb_au_slot(hash, pkg, wall);
        if (i < 0) return;
        g_au.app[i].cls = (uint8_t)g_au_w_cls;
    }
    asb_au_app_t *a = &g_au.app[i];
    g_au_dirty = 1;
    switch (a->state) {
    case AU_NONE:
        if (!ok || g_au_cfg <= 0 || recipe < 0) break;
        if ((int)a->cls != g_au_w_cls) { a->cls = (uint8_t)g_au_w_cls; a->qual = 0; }
        if (a->qual < 60000) a->qual++;
        if (a->qual >= ASB_AU_QUAL && g_au_owner == AUO_LIVE && !asb_au_notouch(pkg)) {
            a->cap = (uint16_t)g_au_cand_cap;
            asb_au_set(a, AU_WANT, wall);
        }
        break;
    case AU_TESTING: {
        if (!ok || (int)a->cls != g_au_w_cls || g_au_w_arm < 0 || g_au_w_arm != (int)a->arm || mw <= 0.0) break;
        int arm = a->arm;
        a->win[arm]++; a->fr[arm] += (uint32_t)df; a->jk[arm] += (uint32_t)dj; a->mw[arm] += (float)mw;
        a->arm ^= 1;
        asb_au_verdict(a, wall);
        break;
    }
    case AU_KEPT:
        /* the late-frame guard keeps watching every window under the kept ceiling */
        if (!ok || (int)a->cls != g_au_w_cls || g_au_w_arm != 1) break;
        a->kwin++; a->kfr += (uint32_t)df; a->kjk += (uint32_t)dj;
        if (a->kwin >= ASB_AU_MIN_WIN && a->kfr >= ASB_AU_MIN_FR && a->fr[0] > 0) {
            asb_g3_read_t base, at, now;
            asb_g3_unknown(&base); asb_g3_unknown(&at); asb_g3_unknown(&now);
            base.jank_x10 = (int)(1000.0 * a->jk[0] / a->fr[0]);
            now.jank_x10 = (int)(1000.0 * a->kjk / a->kfr);
            int g = asb_g3_judge(g_au_g3, &base, &at, &now, wall);
            if (g >= 0) asb_au_guard(a, g, wall);
            else { a->kwin = a->kfr = a->kjk = 0; }
        }
        break;
    default:
        break;
    }
}

/* ---- every tick ------------------------------------------------------------------------------- */
static void asb_au_write_choice(int cap, const char *pkg, long wall) {
    if (cap == g_au_choice_written && (cap == 0 || !strcmp(g_au_choice_pkg, pkg ? pkg : ""))) return;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_AU_CHOICE);
    if (cap <= 0) {
        remove(ASB_AU_CHOICE);
    } else {
        FILE *f = fopen(tmp, "w");
        if (!f) return;
        fprintf(f, "cap=%d\npkg=%s\nts=%ld\n", cap, pkg ? pkg : "-", wall);
        if (fclose(f) != 0 || rename(tmp, ASB_AU_CHOICE) != 0) { remove(tmp); return; }
    }
    g_au_choice_written = cap;
    snprintf(g_au_choice_pkg, sizeof(g_au_choice_pkg), "%s", cap > 0 && pkg ? pkg : "");
    g_au_choice_ts = wall;
    g_au_sum_dirty = 1;
}

static void asb_au_summary_write(long wall);

static void asb_au_tick(const asb_au_in_t *in) {
    if (!g_au_loaded) return;
    long wall = in->wall;
    g_au_cfg = in->cfg;
    if (!g_au_read_ts || wall - g_au_read_ts >= ASB_AU_READ_S || wall < g_au_read_ts) {
        g_au_read_ts = wall;
        asb_au_read_desk();
        { int o = (int)g_au_owner, m0 = g_au_max, c0 = g_au_cand_cap;
          asb_au_read_panel();
          /* the touch watcher starts after the governor: the first summary kept "no owner" for hours */
          if ((int)g_au_owner != o || g_au_max != m0 || g_au_cand_cap != c0) g_au_sum_dirty = 1; }
        g_au_held_video = access(ASB_AU_VIDEO_HELD, F_OK) == 0;
        long m = asb_au_read_manual();
        /* G3 refresh guard: the user changed the rate while a ceiling was in force (or just was) */
        if (g_au_manual_seen >= 0 && m > g_au_manual_seen && g_au_choice_pkg[0]) {
            g_au.manual++;
            for (int i = 0; i < ASB_AU_APPS; i++) {
                asb_au_app_t *a = &g_au.app[i];
                if (!a->key || strcmp(a->pkg, g_au_choice_pkg) || (a->state != AU_TESTING && a->state != AU_KEPT)) continue;
                asb_g3_read_t base, at, now;
                asb_g3_unknown(&base); asb_g3_unknown(&at); asb_g3_unknown(&now);
                at.manual_refresh = g_au_manual_seen; now.manual_refresh = m;
                int g = asb_g3_judge(g_au_g3, &base, &at, &now, wall);
                if (g >= 0) asb_au_guard(a, g, wall);
            }
        }
        g_au_manual_seen = m;
    }
    /* undo, don't touch, the hold and the re-check */
    for (int i = 0; i < ASB_AU_APPS; i++) {
        asb_au_app_t *a = &g_au.app[i];
        if (!a->key) continue;
        long u = asb_au_undone(a->pkg);
        if (u && (long)a->grant_ts && u >= (long)a->grant_ts && a->state != AU_UNDONE) {
            asb_au_set(a, AU_UNDONE, wall); asb_au_recipe(a, 0, wall); g_au.undone++; continue;
        }
        if (asb_au_notouch(a->pkg) && a->state != AU_NONE && a->state != AU_UNDONE && a->state != AU_GUARD) {
            asb_au_set(a, AU_NONE, wall); asb_au_recipe(a, 0, wall); asb_au_reset_test(a); a->qual = 0; continue;
        }
        long age = wall - (long)a->ts;
        if (age < 0) continue;
        if ((a->state == AU_GUARD && age >= ASB_AU_HOLD_S) || (a->state == AU_UNDONE && age >= ASB_AU_UNDO_S) ||
            (a->state == AU_NODIFF && age >= ASB_AU_RECHECK_S)) {
            asb_au_set(a, AU_NONE, wall); a->qual = 0; a->guard = 0; asb_au_reset_test(a);
        } else if (a->state == AU_KEPT && age >= ASB_AU_RECHECK_S) {
            asb_au_reset_test(a); asb_au_set(a, AU_TESTING, wall); g_au.tests++;   /* the 21-day re-check, same grant */
        } else if (a->state == AU_WANT) {
            long gts = asb_au_granted(a->pkg);
            if (gts && g_au_owner == AUO_LIVE && in->cfg >= 2) {
                /* one test at a time (G4: one experiment per situation) */
                int busy = 0;
                for (int j = 0; j < ASB_AU_APPS; j++) if (j != i && g_au.app[j].state == AU_TESTING) busy = 1;
                if (!busy) {
                    a->grant_ts = (uint32_t)gts; a->cap = (uint16_t)(g_au_cand_cap ? g_au_cand_cap : a->cap);
                    asb_au_reset_test(a); asb_au_set(a, AU_TESTING, wall); g_au.tests++;
                    snprintf(g_au_event, sizeof(g_au_event), "refresh ceiling: %.47s %s - testing %d Hz against the full rate",
                             a->pkg, g_au_cls_names[a->cls], a->cap);
                    g_au_event_new = 1;
                }
            }
        } else if ((a->state == AU_TESTING || a->state == AU_KEPT) && !asb_au_granted(a->pkg) && !asb_au_undone(a->pkg)) {
            /* the grant is gone (the class was turned down or the desk withdrew it) */
            asb_au_set(a, AU_NONE, wall); asb_au_recipe(a, 0, wall); asb_au_reset_test(a); a->qual = 0;
        }
    }
    /* the app in front */
    g_au_front = in->screen_on ? asb_au_find(in->hash) : -1;
    g_au_front_cls = in->screen_on ? asb_au_class_of(in->kind, in->audio) : -1;
    int cap = 0;
    if (in->cfg >= 2 && in->smart && g_au_owner == AUO_LIVE && g_au_front >= 0 && g_au_front_cls >= 0 && !g_au_held_video) {
        asb_au_app_t *a = &g_au.app[g_au_front];
        if ((int)a->cls == g_au_front_cls && a->cap >= ASB_AU_MIN_CAP && a->cap < g_au_max) {
            if (a->state == AU_TESTING && a->arm == 1) cap = a->cap;
            else if (a->state == AU_KEPT) cap = a->cap;
        }
    }
    g_au_choice = cap;
    asb_au_write_choice(cap, cap ? g_au.app[g_au_front].pkg : NULL, wall);
    /* R5: an opening of a restricted app */
    const char *pk = in->screen_on && in->pkg ? in->pkg : "";
    if (strcmp(pk, g_au_prev_pkg)) {
        snprintf(g_au_prev_pkg, sizeof(g_au_prev_pkg), "%s", pk);
        if (*pk && asb_au_watched(pk)) {
            if (g_au_nopened == ASB_AU_OPENED) { memmove(&g_au_opened[0], &g_au_opened[1], sizeof(g_au_opened[0]) * (ASB_AU_OPENED - 1)); g_au_nopened--; }
            snprintf(g_au_opened[g_au_nopened].pkg, 64, "%.63s", pk);
            g_au_opened[g_au_nopened++].ts = wall;
            g_au_sum_dirty = 1;
            asb_au_summary_write(wall);   /* the desk reads it at its next pass */
        }
    }
    if (g_au_sum_dirty && (!g_au_sum_ts || wall - g_au_sum_ts >= ASB_AU_SUM_S || wall < g_au_sum_ts)) asb_au_summary_write(wall);
    asb_au_save(wall, 0);
}

/* ---- what the desk, asbdiag and the WebUI read ---------------------------------------------- */
static void asb_au_summary_write(long wall) {
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_AU_SUMMARY);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    fprintf(f, "# Smart V8 stage 4: the governor's choice points (R1 refresh ceiling per app and kind of use, R5 openings)\n");
    fprintf(f, "au|version=1|refresh_cfg=%d|owner=%s|max=%d|candidate=%d|choice=%d|choice_app=%s|video_owner_holds=%d|tests=%u|kept=%u|no_difference=%u|guards=%u|undone=%u|manual=%u\n",
            g_au_cfg, g_au_owner_names[g_au_owner & 3], g_au_max, g_au_cand_cap, g_au_choice, g_au_choice_pkg[0] ? g_au_choice_pkg : "-",
            g_au_held_video, g_au.tests, g_au.kept, g_au.nodiff, g_au.guards, g_au.undone, g_au.manual);
    for (int i = 0; i < ASB_AU_APPS; i++) {
        const asb_au_app_t *a = &g_au.app[i];
        if (!a->key) continue;
        double m0 = a->win[0] ? (double)a->mw[0] / (double)a->win[0] : 0.0, m1 = a->win[1] ? (double)a->mw[1] / (double)a->win[1] : 0.0;
        fprintf(f, "r1|%s|%s|%s|cap=%d|qual=%u|win=%u/%u|frames=%u/%u|late_x10=%d/%d|mw=%.0f/%.0f|since=%u|grant=%u|guard=%s\n",
                a->pkg, g_au_cls_names[a->cls < AUC_N ? a->cls : 0], g_au_state_names[a->state < AU_N ? a->state : 0], a->cap, a->qual,
                a->win[0], a->win[1], a->fr[0], a->fr[1],
                a->fr[0] ? (int)(1000.0 * a->jk[0] / a->fr[0]) : -1, a->fr[1] ? (int)(1000.0 * a->jk[1] / a->fr[1]) : -1,
                m0, m1, a->ts, a->grant_ts, a->guard ? g_g3_names[(a->guard - 1) < G3_N ? a->guard - 1 : 0] : "-");
        if (a->state == AU_WANT)
            fprintf(f, "want|refresh|%s|%s|%d\n", a->pkg, g_au_cls_names[a->cls < AUC_N ? a->cls : 0], a->cap);
        if (a->state == AU_KEPT || a->state == AU_NODIFF || a->state == AU_GUARD)
            fprintf(f, "verdict|refresh|%s|%s|%u|cap=%d,mw=%.0f/%.0f,late_x10=%d/%d,windows=%u/%u%s%s\n", a->pkg,
                    g_au_state_names[a->state], a->ts, a->cap, m0, m1,
                    a->fr[0] ? (int)(1000.0 * a->jk[0] / a->fr[0]) : -1, a->fr[1] ? (int)(1000.0 * a->jk[1] / a->fr[1]) : -1,
                    a->win[0], a->win[1], a->guard ? ",guard=" : "", a->guard ? g_g3_names[(a->guard - 1) < G3_N ? a->guard - 1 : 0] : "");
    }
    for (int i = 0; i < g_au_nopened; i++) fprintf(f, "opened|%s|%ld\n", g_au_opened[i].pkg, g_au_opened[i].ts);
    asb_g3_table_line(f);
    fprintf(f, "updated=%ld\n", wall);
    if (fclose(f) != 0 || rename(tmp, ASB_AU_SUMMARY) != 0) { remove(tmp); return; }
    g_au_sum_dirty = 0; g_au_sum_ts = wall;
}

static void asb_au_state(FILE *f) {
    int n[AU_N] = {0};
    for (int i = 0; i < ASB_AU_APPS; i++) if (g_au.app[i].key) n[g_au.app[i].state < AU_N ? g_au.app[i].state : 0]++;
    fprintf(f, "au_refresh_cfg=%d\nau_refresh_owner=%s\nau_refresh_candidate=%d\nau_refresh_choice=%d\n"
               "au_r1_waiting=%d\nau_r1_testing=%d\nau_r1_kept=%d\nau_r1_no_difference=%d\nau_r1_guard=%d\nau_r1_undone=%d\n"
               "au_r1_manual=%u\nau_r5_watched=%d\nau_r5_opened=%d\n",
            g_au_cfg, g_au_owner_names[g_au_owner & 3], g_au_cand_cap, g_au_choice,
            n[AU_WANT], n[AU_TESTING], n[AU_KEPT], n[AU_NODIFF], n[AU_GUARD], n[AU_UNDONE], g_au.manual, g_au_nwatch, g_au_nopened);
}

static void asb_au_shutdown(long wall) {
    asb_au_write_choice(0, NULL, wall);
    asb_au_save(wall, 1);
}

#endif
