/* Smart V8 stage 5 (U12): the unusual day.
 *
 * Smart notices that today is not like the others, from three local signals:
 *  - an app holds the CPU for hours: every ASB_UN_SCAN_S one bounded walk of /proc (app uids
 *    only, the stat line, at most ASB_UN_PIDS processes); a process at ASB_UN_HOG_PCT % of a core
 *    or more for ASB_UN_HOG_SCANS scans in a row while it is not the app in front;
 *  - the screen-off drain today is twice its own norm: the charge points lost with the screen off
 *    and no charger, over at least ASB_UN_OFF_MIN_S today, against the mean of the earlier days
 *    (ASB_UN_NORM_DAYS of them at least, each with that much screen-off time);
 *  - the phone is hot at rest: the battery at ASB_UN_HOT_DC or ASB_UN_HOT_OVER_DC above its own
 *    resting norm, screen off and no charger, for ASB_UN_HOT_S and not cooling down.
 * A signal marks the rest of the local day as unusual. On such a day no experiment starts or
 * counts (G6 reason "unusual_day"), the proof (U10) takes no holdout and its learned sessions are
 * not paired.
 *
 * The reaction goes up the authority ladder through the desk (runtime/asb_smart_authority.sh,
 * class "unusual", smart_unusual): the governor writes "want|unusual|<day>|<why>"; report only
 * (and the class's first 14 days whatever the level) counts what it would do; ask proposes to hold
 * back for the day; autopilot holds back by itself within the daily limit (G4). Held back means a
 * battery lean (ASB_UN_LEAN, a share of the headroom like the goal's) for that day only; the
 * thermal layers still decide over it. G3 (class lift): janky frames while it holds against
 * before - a rise beyond the guard ends it for the day ("guard|unusual|<day>|jank", the desk
 * rolls the grant back). */
#ifndef ASB_UNUSUAL_H
#define ASB_UNUSUAL_H

#include <dirent.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "asb_guard.h"

#ifndef ASB_UN_FILE
#define ASB_UN_FILE      "/data/adb/asb/smart_unusual.bin"
#endif
#ifndef ASB_UN_PROC
#define ASB_UN_PROC      "/proc"
#endif
#ifndef ASB_UN_DESK
#define ASB_UN_DESK      "/data/adb/asb/smart_auth/granted"
#endif
#define ASB_UN_MAGIC       0x4e555341u   /* "ASUN" */
#define ASB_UN_VERSION     1u
#define ASB_UN_SCAN_S      1800
#define ASB_UN_PIDS        1500
#define ASB_UN_TRACK       48
#define ASB_UN_HOG_PCT     25
#define ASB_UN_HOG_SCANS   4
#define ASB_UN_HZ          100
#define ASB_UN_OFF_MIN_S   7200
#define ASB_UN_OFF_MIN_PTS 4
#define ASB_UN_NORM_DAYS   5
#define ASB_UN_X_NORM      2
#define ASB_UN_OVER_X10    15     /* under 1.5 times the norm again: the drain no longer marks the day */
#define ASB_UN_HOT_DC      400
#define ASB_UN_HOT_OVER_DC 80
#define ASB_UN_HOT_S       1200
#define ASB_UN_COOLING_DC  10     /* 1 C lower over the window: the phone's own heat leaving */
#define ASB_UN_COOL_DC     20     /* this far under the limit... */
#define ASB_UN_COOL_S      600    /* ...for this long at rest: it was not a hot day */
#define ASB_UN_LEAN        300
#define ASB_UN_READ_S      60
#define ASB_UN_SAVE_S      1800

/* UNW_HOG_SEEN is saved and is not a reason: an app held the CPU earlier today, so the day stays
 * out of the norms after the reason itself is gone. */
enum { UNW_HOG = 1, UNW_OFFDRAIN = 2, UNW_HOT = 4, UNW_HEAT = 8, UNW_HOG_SEEN = 16 };   /* UNW_HEAT: Smart V8 stage 6 (A7), a hot environment */

typedef struct {
    uint32_t magic, version, size, day;
    float norm_offdrain_x100;    /* mean screen-off drain of the earlier days, %/h x100 */
    float norm_rest_dc;          /* mean resting battery temperature of the earlier days */
    uint32_t norm_days, temp_days;
    /* today so far */
    float off_s, off_pts, rest_s, rest_dc_sum;
    uint32_t why, held_days, unusual_days, guards;   /* the two day counts are packed, see asb_un_count */
} asb_un_store_t;

typedef struct {
    int  cfg, screen_on, charging, soc, bat_temp_dc;
    int  front_uid;              /* the app in front, -1 unknown */
    const char *front_pkg;
    long wall;
} asb_un_in_t;

typedef struct { int pid; unsigned long long ticks; int streak; } asb_un_pid_t;

static asb_un_store_t g_un;
static int  g_un_loaded = 0, g_un_dirty = 0, g_un_sum_dirty = 1;
static long g_un_saved_ts = 0, g_un_tick_wall = 0, g_un_scan_ts = 0, g_un_read_ts = 0;
static asb_un_pid_t g_un_pid[ASB_UN_TRACK];
static int  g_un_npid = 0;
static char g_un_hog_pkg[64] = "-";
static const char *g_un_front = NULL;    /* the app in front during a scan: never a hog */
static int  g_un_hog_clean = -1;         /* scans in a row without a hog; -1 = the next scan is only a baseline */
static int  g_un_prev_soc = -1;
static long g_un_hot_since = 0, g_un_cool_since = 0;
static int  g_un_hot_dc0 = 0;            /* the battery when the hot window began */
static int  g_un_today = 0;              /* today is unusual */
static int  g_un_held = 0;               /* the desk granted holding back today */
static int  g_un_guarded = 0;            /* a G3 guard ended the hold today */
static int  g_un_g3 = -1;
static long g_un_fr0 = 0, g_un_jk0 = 0, g_un_fr = 0, g_un_jk = 0;   /* janky frames before / during the hold */
static long g_un_desk_sig = -1;
static char g_un_event[160];
static int  g_un_event_new = 0;
/* Smart V8 stage 6 (A7, asb_thermal.h): reasons found elsewhere today (UNW_HEAT) */
static uint32_t g_un_ext_why = 0;
/* test hook: the /proc walk */
static int (*g_un_scan_fn)(long wall) = NULL;

static uint32_t asb_un_day(long wall) {
    struct tm tmv;
    time_t t = (time_t)wall;
    if (!localtime_r(&t, &tmv)) return (uint32_t)(wall / 86400L);
    return (uint32_t)((wall + (long)tmv.tm_gmtoff) / 86400L);
}
static void asb_un_init(void) {
    memset(&g_un, 0, sizeof(g_un));
    g_un.magic = ASB_UN_MAGIC; g_un.version = ASB_UN_VERSION; g_un.size = sizeof(g_un);
}
/* V67: a day is counted once, whatever ends and returns inside it and however often the governor
 * restarts (an owner's phone showed 178 held days out of 18). The day last counted lives in the
 * upper half of the counter, so the file keeps its size and the learned norms stay. */
#define ASB_UN_COUNT(v) ((unsigned)((v) & 0xffffu))
static void asb_un_count(uint32_t *v, uint32_t day) {
    if ((*v >> 16) == (day & 0xffffu)) return;
    uint32_t n = ASB_UN_COUNT(*v);
    *v = (day << 16) | (n < 0xffffu ? n + 1u : n);
}
static int asb_un_load(void) {
    if (g_un_loaded) return 0;
    g_un_loaded = 1;
    int rc = 1;
    FILE *f = fopen(ASB_UN_FILE, "rb");
    if (f) {
        asb_un_store_t t;
        if (fread(&t, 1, sizeof(t), f) == sizeof(t) && t.magic == ASB_UN_MAGIC && t.version == ASB_UN_VERSION && t.size == sizeof(t)) { g_un = t; rc = 0; }
        if (!rc && !(g_un.held_days >> 16) && ASB_UN_COUNT(g_un.held_days) > ASB_UN_COUNT(g_un.unusual_days)) {
            g_un.held_days = ASB_UN_COUNT(g_un.unusual_days); g_un_dirty = 1;   /* counted by an older build */
        }
        fclose(f);
    }
    if (rc) { asb_un_init(); g_un_dirty = 1; }
    g_un_hog_clean = -1;
    g_un_g3 = asb_g3_lever("unusual_hold", G3C_LIFT);
    return rc;
}
static int asb_un_save(long wall, int force) {
    if (!g_un_loaded) return -1;
    if (!force && (!g_un_dirty || (g_un_saved_ts && wall - g_un_saved_ts < ASB_UN_SAVE_S && wall >= g_un_saved_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_UN_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_un, 1, sizeof(g_un), f) == sizeof(g_un);
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_UN_FILE) != 0) { remove(tmp); return -1; }
    g_un_dirty = 0; g_un_saved_ts = wall;
    return 0;
}

static int asb_un_rd(const char *p, char *b, size_t n) {
    FILE *f = fopen(p, "re");
    if (!f) return -1;
    size_t r = fread(b, 1, n - 1, f);
    fclose(f);
    b[r] = 0;
    return (int)r;
}
/* One walk of /proc: CPU ticks per app process since the last walk. Returns the hog's pid or 0. */
static int asb_un_scan_impl(long wall) {
    (void)wall;
    DIR *d = opendir(ASB_UN_PROC);
    if (!d) return 0;
    asb_un_pid_t next[ASB_UN_TRACK];
    int nn = 0, seen = 0, hog = 0;
    unsigned long long need = (unsigned long long)ASB_UN_SCAN_S * ASB_UN_HZ * ASB_UN_HOG_PCT / 100ull;
    struct dirent *e;
    while ((e = readdir(d)) != NULL && seen < ASB_UN_PIDS) {
        if (e->d_name[0] < '1' || e->d_name[0] > '9') continue;
        int pid = atoi(e->d_name);
        seen++;
        char p[96], b[512];
        snprintf(p, sizeof(p), ASB_UN_PROC "/%d/stat", pid);
        if (asb_un_rd(p, b, sizeof(b)) <= 0) continue;
        char *r = strrchr(b, ')');
        if (!r) continue;
        unsigned long long ut = 0, st = 0;
        /* after ")": state ppid pgrp session tty tpgid flags minflt cminflt majflt cmajflt utime stime */
        if (sscanf(r + 2, "%*c %*d %*d %*d %*d %*d %*u %*u %*u %*u %*u %llu %llu", &ut, &st) != 2) continue;
        unsigned long long t = ut + st;
        int prev = -1;
        for (int i = 0; i < g_un_npid; i++) if (g_un_pid[i].pid == pid) { prev = i; break; }
        int busy = prev >= 0 && t >= g_un_pid[prev].ticks && t - g_un_pid[prev].ticks >= need;
        if (prev < 0 && t < need) continue;         /* a quiet process is not tracked */
        /* app uids only: the Uid line of status */
        snprintf(p, sizeof(p), ASB_UN_PROC "/%d/status", pid);
        if (asb_un_rd(p, b, sizeof(b)) <= 0) continue;
        char *u = strstr(b, "\nUid:");
        if (!u || atoi(u + 5) < 10000) continue;
        if (nn < ASB_UN_TRACK) {
            next[nn].pid = pid; next[nn].ticks = t;
            next[nn].streak = busy ? (prev >= 0 ? g_un_pid[prev].streak : 0) + 1 : 0;
            if (next[nn].streak >= ASB_UN_HOG_SCANS && !hog) {
                char c[128];
                snprintf(p, sizeof(p), ASB_UN_PROC "/%d/cmdline", pid);
                int named = asb_un_rd(p, c, sizeof(c)) > 0 && c[0];
                if (!named || !g_un_front || strncmp(c, g_un_front, 63)) {
                    hog = pid;
                    if (named) snprintf(g_un_hog_pkg, sizeof(g_un_hog_pkg), "%.63s", c);
                    else snprintf(g_un_hog_pkg, sizeof(g_un_hog_pkg), "pid%d", pid);
                }
            }
            nn++;
        }
    }
    closedir(d);
    memcpy(g_un_pid, next, sizeof(next[0]) * (size_t)nn);
    g_un_npid = nn;
    return hog;
}

/* The janky frames of the sampled windows (the smoothness probe), for the G3 guard of the hold. */
static void asb_un_frames(long fr, long jk) {
    if (fr <= 0 || jk < 0 || jk > fr) return;
    if (g_un_held && !g_un_guarded) { g_un_fr += fr; g_un_jk += jk; }
    else { g_un_fr0 = g_un_fr0 / 2 + fr; g_un_jk0 = g_un_jk0 / 2 + jk; }   /* a running baseline */
}

/* The desk's grant for today: "unusual|<day>|..." in granted. Re-read when the file changed. */
static void asb_un_read_desk(long wall) {
    if (g_un_read_ts && wall - g_un_read_ts < ASB_UN_READ_S && wall >= g_un_read_ts) return;
    g_un_read_ts = wall;
    struct stat st;
    long sig = stat(ASB_UN_DESK, &st) == 0 ? (long)st.st_mtime * 131L + (long)st.st_size : 0;
    if (sig == g_un_desk_sig) return;
    g_un_desk_sig = sig;
    int held = 0;
    FILE *f = fopen(ASB_UN_DESK, "r");
    if (f) {
        char line[200], want[40];
        snprintf(want, sizeof(want), "unusual|%u|", g_un.day);
        while (fgets(line, sizeof(line), f)) if (!strncmp(line, want, strlen(want))) held = 1;
        fclose(f);
    }
    if (held != g_un_held) {
        g_un_held = held; g_un_sum_dirty = 1;
        if (held) { asb_un_count(&g_un.held_days, g_un.day); g_un_fr = g_un_jk = 0; g_un_dirty = 1; }
    }
}

static void asb_un_tick(const asb_un_in_t *in) {
    if (!g_un_loaded || !in) return;
    long wall = in->wall;
    long dt = g_un_tick_wall > 0 && wall >= g_un_tick_wall ? wall - g_un_tick_wall : 0;
    if (dt > 60) dt = 60;
    g_un_tick_wall = wall;
    uint32_t day = asb_un_day(wall);
    if (day != g_un.day) {
        /* The day that ended joins the norms; a day an app held the CPU does not. An unusual day
         * joins with a capped figure: one odd day barely moves the norm, a lasting change (season,
         * new habit, new ROM) becomes the norm in a few weeks. Left out altogether, such days kept
         * the norm frozen and every next day unusual (owner log 01.01: 19 unusual days beside 17 usual ones). */
        if (g_un.day && !(g_un.why & (UNW_HOG | UNW_HOG_SEEN))) {
            if (g_un.off_s >= ASB_UN_OFF_MIN_S) {
                float r = g_un.off_pts * 3600.0f * 100.0f / g_un.off_s;
                if (g_un.why && g_un.norm_days && r * 10.0f > ASB_UN_OVER_X10 * g_un.norm_offdrain_x100) r = ASB_UN_OVER_X10 * g_un.norm_offdrain_x100 / 10.0f;
                g_un.norm_offdrain_x100 = g_un.norm_days ? (g_un.norm_offdrain_x100 * (float)(g_un.norm_days < 14 ? g_un.norm_days : 14) + r) /
                                                           (float)((g_un.norm_days < 14 ? g_un.norm_days : 14) + 1) : r;
                g_un.norm_days++;
            }
            if (g_un.rest_s >= 1800.0f) {
                float t = g_un.rest_dc_sum / g_un.rest_s;
                if (g_un.why && g_un.temp_days && t > g_un.norm_rest_dc + ASB_UN_HOT_OVER_DC / 2) t = g_un.norm_rest_dc + ASB_UN_HOT_OVER_DC / 2;
                g_un.norm_rest_dc = g_un.temp_days ? (g_un.norm_rest_dc * (float)(g_un.temp_days < 14 ? g_un.temp_days : 14) + t) /
                                                     (float)((g_un.temp_days < 14 ? g_un.temp_days : 14) + 1) : t;
                g_un.temp_days++;
            }
        }
        g_un.day = day; g_un.off_s = g_un.off_pts = g_un.rest_s = g_un.rest_dc_sum = 0.0f; g_un.why = 0; g_un_ext_why = 0;
        g_un_today = 0; g_un_held = 0; g_un_guarded = 0; g_un_desk_sig = -1; g_un_read_ts = 0;
        snprintf(g_un_hog_pkg, sizeof(g_un_hog_pkg), "-");
        g_un_dirty = 1; g_un_sum_dirty = 1;
    }
    if (in->cfg <= 0) { g_un_today = 0; g_un_held = 0; return; }
    /* screen-off drain and the resting temperature */
    int rest = !in->screen_on && !in->charging;
    if (rest && in->soc > 0) {
        g_un.off_s += (float)dt;
        if (g_un_prev_soc > 0 && in->soc < g_un_prev_soc && g_un_prev_soc - in->soc <= 5) g_un.off_pts += (float)(g_un_prev_soc - in->soc);
        if (in->bat_temp_dc > -300 && in->bat_temp_dc < 800) { g_un.rest_s += (float)dt; g_un.rest_dc_sum += (float)dt * (float)in->bat_temp_dc; }
    }
    g_un_prev_soc = (in->soc > 0 && !in->charging) ? in->soc : -1;
    /* UNW_HEAT follows A7's verdict instead of latching: A7 keeps its heat day only until a reboot,
     * and a latched bit outlived it (owner log 14.12: a false hot day from before the test60 fix
     * held every experiment until midnight while A7 already said "hot day 0"). */
    uint32_t why = (g_un.why & ~(uint32_t)UNW_HEAT) | g_un_ext_why;
    if (g_un.norm_days >= ASB_UN_NORM_DAYS && g_un.norm_offdrain_x100 > 0.0f && g_un.off_s >= ASB_UN_OFF_MIN_S &&
        g_un.off_pts >= ASB_UN_OFF_MIN_PTS && g_un.off_pts * 3600.0f * 100.0f / g_un.off_s >= ASB_UN_X_NORM * g_un.norm_offdrain_x100)
        why |= UNW_OFFDRAIN;
    /* The rate is the whole day's so far, so one dear stretch early in the day fades as the phone
     * rests. Without a way back the reason held until midnight: an owner's log read 1.66 %/h on a
     * norm of 1.16 and "twice the usual", and no experiment ran for seven hours. */
    else if ((why & UNW_OFFDRAIN) && g_un.off_s >= ASB_UN_OFF_MIN_S &&
             g_un.off_pts * 3600.0f * 100.0f / g_un.off_s * 10.0f < ASB_UN_OVER_X10 * g_un.norm_offdrain_x100)
        why &= ~(uint32_t)UNW_OFFDRAIN;
    int hot_lim = ASB_UN_HOT_DC;
    if (g_un.temp_days >= ASB_UN_NORM_DAYS && (int)g_un.norm_rest_dc + ASB_UN_HOT_OVER_DC < hot_lim) hot_lim = (int)g_un.norm_rest_dc + ASB_UN_HOT_OVER_DC;
    if (rest && in->bat_temp_dc >= hot_lim && in->bat_temp_dc < 800) {
        /* The norm comes from the nights, so a battery still warm from use sat over it for 20
         * minutes after every long session and the whole day read "unusual" (field: 101 held
         * days, a phone resting at 24.5 C on a 24.3 C norm). A battery that keeps cooling is
         * giving off its own heat - the rule asb_thermal.h has for a hot room. */
        if (!g_un_hot_since) { g_un_hot_since = wall; g_un_hot_dc0 = in->bat_temp_dc; }
        if (wall - g_un_hot_since >= ASB_UN_HOT_S) {
            if (in->bat_temp_dc + ASB_UN_COOLING_DC <= g_un_hot_dc0) { g_un_hot_since = wall; g_un_hot_dc0 = in->bat_temp_dc; }
            else why |= UNW_HOT;
        }
    } else g_un_hot_since = 0;
    /* A phone that rests cool again takes the day back: what is measured from here is usual. */
    if (rest && in->bat_temp_dc > -300 && in->bat_temp_dc <= hot_lim - ASB_UN_COOL_DC) {
        if (!g_un_cool_since) g_un_cool_since = wall;
        if (wall - g_un_cool_since >= ASB_UN_COOL_S) why &= ~(uint32_t)UNW_HOT;
    } else g_un_cool_since = 0;
    if (!g_un_scan_ts || wall - g_un_scan_ts >= ASB_UN_SCAN_S || wall < g_un_scan_ts) {
        g_un_scan_ts = wall;
        g_un_front = in->screen_on ? in->front_pkg : NULL;
        int hog = (g_un_scan_fn ? g_un_scan_fn : asb_un_scan_impl)(wall);
        g_un_front = NULL;
        if (hog) why |= UNW_HOG;
        /* The way back: as many scans without one as it takes to call an app a hog, the baseline
         * scan of a fresh start not counted. Without it a saved bit held until midnight: a phone
         * restarted at 03:10 ran no experiment until at least 13:43 though the app was gone. */
        if (why & UNW_HOG) why |= UNW_HOG_SEEN;
        if (hog) g_un_hog_clean = 0;
        else if (g_un_hog_clean < 0) g_un_hog_clean = 0;
        else if (++g_un_hog_clean >= ASB_UN_HOG_SCANS) { g_un_hog_clean = ASB_UN_HOG_SCANS; why &= ~(uint32_t)UNW_HOG; }
    }
    if (why != g_un.why) {
        if (!g_un.why) asb_un_count(&g_un.unusual_days, g_un.day);
        g_un.why = why; g_un_dirty = 1; g_un_sum_dirty = 1;
        snprintf(g_un_event, sizeof(g_un_event), "unusual day:%s%s%s%s%s%s", (why & UNW_HOG) ? " an app holds the CPU (" : "",
                 (why & UNW_HOG) ? g_un_hog_pkg : "", (why & UNW_HOG) ? ")" : "",
                 (why & UNW_OFFDRAIN) ? " screen-off drain twice its norm" : "", (why & UNW_HOT) ? " hot at rest" : "",
                 (why & UNW_HEAT) ? " hot environment" : "");
        if (!(why & ~(uint32_t)UNW_HOG_SEEN)) snprintf(g_un_event, sizeof(g_un_event), "unusual day: over, the phone rests as usual again");
        g_un_event_new = 1;
    }
    g_un_today = (g_un.why & ~(uint32_t)UNW_HOG_SEEN) != 0;
    if (g_un_today) asb_un_read_desk(wall); else g_un_held = 0;
    /* G3 while holding back: janky frames against before */
    if (g_un_held && !g_un_guarded && g_un_g3 >= 0 && g_un_fr >= ASB_G3_MIN_FR && g_un_fr0 >= ASB_G3_MIN_FR) {
        asb_g3_read_t b, n;
        asb_g3_unknown(&b); asb_g3_unknown(&n);
        b.jank_x10 = (int)(g_un_jk0 * 1000 / g_un_fr0); n.jank_x10 = (int)(g_un_jk * 1000 / g_un_fr);
        if (asb_g3_judge(g_un_g3, &b, &b, &n, wall) >= 0) { g_un_guarded = 1; g_un.guards++; g_un_dirty = 1; g_un_sum_dirty = 1; }
    }
}
/* The lean the hold adds (x1000 share of the headroom), 0 when not holding. */
static int asb_un_lean(void) { return (g_un_today && g_un_held && !g_un_guarded) ? ASB_UN_LEAN : 0; }

static void asb_un_why(char *b, size_t n, uint32_t why) {
    snprintf(b, n, "%s%s%s%s%s%s%s", (why & UNW_HOG) ? "cpu_hog" : "", (why & UNW_HOG) && (why & (UNW_OFFDRAIN | UNW_HOT | UNW_HEAT)) ? "," : "",
             (why & UNW_OFFDRAIN) ? "offdrain_x2" : "", (why & UNW_OFFDRAIN) && (why & (UNW_HOT | UNW_HEAT)) ? "," : "", (why & UNW_HOT) ? "hot" : "",
             (why & UNW_HOT) && (why & UNW_HEAT) ? "," : "", (why & UNW_HEAT) ? "hot_env" : "");
    if (!b[0]) snprintf(b, n, "-");
}
static void asb_un_state(FILE *f) {
    char w[48];
    asb_un_why(w, sizeof(w), g_un.why);
    fprintf(f, "unusual_today=%d\nunusual_why=%s\nunusual_held=%d\nunusual_guard=%d\nunusual_days=%u\n",
            g_un_today, w, asb_un_lean() > 0, g_un_guarded, ASB_UN_COUNT(g_un.unusual_days));
}
static void asb_un_lines(FILE *f, int cfg) {
    char w[48];
    asb_un_why(w, sizeof(w), g_un.why);
    int norm = g_un.norm_days >= ASB_UN_NORM_DAYS ? (int)(g_un.norm_offdrain_x100 + 0.5f) : -1;
    int today = g_un.off_s >= ASB_UN_OFF_MIN_S ? (int)(g_un.off_pts * 3600.0f * 100.0f / g_un.off_s + 0.5f) : -1;
    fprintf(f, "unusual|today=%d|why=%s|hog=%s|offdrain_x100=%d|norm_x100=%d|norm_days=%u|rest_norm_dc=%d|held=%d|guard=%d|days=%u|held_days=%u|level=%d|day=%u\n",
            g_un_today, w, (g_un.why & UNW_HOG) ? g_un_hog_pkg : "-", today, norm, g_un.norm_days,
            g_un.temp_days >= ASB_UN_NORM_DAYS ? (int)(g_un.norm_rest_dc + 0.5f) : -1, asb_un_lean() > 0, g_un_guarded,
            ASB_UN_COUNT(g_un.unusual_days), ASB_UN_COUNT(g_un.held_days), cfg, g_un.day);
    if (cfg > 0 && g_un_today && !g_un_guarded) fprintf(f, "want|unusual|%u|%s\n", g_un.day, w);
    if (g_un_guarded) fprintf(f, "guard|unusual|%u|jank\n", g_un.day);
}

#endif
