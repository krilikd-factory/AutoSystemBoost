/* Smart V8 (G6): the states in which Smart does not experiment.
 *
 * The records and the lab already stood aside while charging, under a thermal cap or veto, in
 * the cooldown, on low battery and in heavy use (camera included). What they did not see: a
 * call, navigation, a screen recording, a hotspot, and the day after a firmware update - a
 * block measured then is about the call or the new firmware's first-day indexing, not about the
 * setting under test. This is one shared gate: the records, the lab and every experiment that
 * comes later ask the same function and get one reason. The Evolution night sampler
 * (asb_evonight.h) is measuring code under measure_gen (E13): gating it changes the hash and
 * would start a new measurement generation, which keeps the Evaluator from comparing the pairs
 * already collected - left out until a measure_gen change is made for another reason.
 *
 * Every signal is cheap and local - no dumpsys, no new worker:
 *  - call: a dialer / in-call screen is the app in front;
 *  - microphone: an ALSA capture stream runs (/proc/asound/.../pcmNc/subN/status RUNNING) -
 *    a call in the background, a voice chat, a recording with sound. A stream that runs for
 *    more than ASB_NOEXP_MIC_STUCK_S without a break is taken for an always-on one (a hotword
 *    or echo-reference path on some ROMs) and no longer holds the experiments back. A kernel
 *    without those files is asked through audioserver's input threads (asb_audiothreads.h);
 *  - navigation: a navigation app is in front;
 *  - camera: the camera is open (the governor's own detector);
 *  - screen recording: the ROM's recorder process runs at foreground-service priority
 *    (oom_score_adj under 250) - the AOSP recorder inside SystemUI is not seen;
 *  - tethering: a hotspot / USB / Bluetooth tethering interface is up;
 *  - battery under 10 %, a thermal cap, veto or cooldown;
 *  - unusual day: U12 (src/asb_unusual.h) sets it for the rest of a day it found unusual;
 *  - new firmware: the first 24 h after ro.build.fingerprint / version.incremental changed;
 *  - commute: U4 (src/asb_habits.h) - a trusted commute habit runs now or starts within 15 min.
 * Background navigation with the screen off is not detected (it would need a location dump);
 * the plan accepts that, it says so in asbdiag. */
#ifndef ASB_NOEXP_H
#define ASB_NOEXP_H

#include <dirent.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include "asb_pidscan.h"
#include "asb_audiothreads.h"

#ifndef ASB_NOEXP_FW_FILE
#define ASB_NOEXP_FW_FILE  "/data/adb/asb/smart_firmware.txt"
#endif
#ifndef ASB_NOEXP_ASOUND
#define ASB_NOEXP_ASOUND   "/proc/asound"
#endif
#ifndef ASB_NOEXP_NET
#define ASB_NOEXP_NET      "/sys/class/net"
#endif
#define ASB_NOEXP_FW_HOLD_S  86400L
#define ASB_NOEXP_SOC_MIN    10
#define ASB_NOEXP_POLL_S     10      /* the microphone / tethering reads, at most this often */
#define ASB_NOEXP_REC_ADJ    250
#define ASB_NOEXP_MIC_STUCK_S (3L * 3600)
#define ASB_NOEXP_CAPTURE_SETTLE_S 600L   /* the capture's first full snapshot, or its final report */

enum { NOEXP_NONE = 0, NOEXP_CALL, NOEXP_MIC, NOEXP_NAV, NOEXP_CAMERA, NOEXP_SCREENREC, NOEXP_TETHER,
       NOEXP_LOWBAT, NOEXP_THERMAL, NOEXP_UNUSUAL, NOEXP_FIRMWARE, NOEXP_COMMUTE, NOEXP_CAPTURE, NOEXP_N };
static const char *const g_noexp_names[NOEXP_N] = {
    "-", "call", "microphone", "navigation", "camera", "screen_recording", "tethering",
    "battery_low", "thermal", "unusual_day", "new_firmware", "commute", "capture"
};

typedef struct {
    const char *pkg;     /* the app in front, NULL / "" none */
    int  screen_on, camera, charging, soc, thermal;
    int  nav_bg;         /* Smart V8 (T8): a navigation app on screen next to another one */
    int  capture;        /* V67: ASB's own full-day debug capture just started or ended
                          * (asb_noexp_capture): while it runs steadily its load is in both halves
                          * of every pair and the experiments go on */
    long wall;
} asb_noexp_in_t;

static int  g_noexp_unusual = 0;                 /* U12 (src/asb_unusual.h): today is unusual */
static int  g_noexp_commute = 0;                 /* U4 (src/asb_habits.h): a trusted commute habit, now or soon */
static int  g_noexp_now = NOEXP_NONE;            /* the last answer */
static unsigned long g_noexp_ticks[NOEXP_N];     /* ticks per answer, this run */
static long g_noexp_fw_since = 0;                /* when this firmware was first seen; 0 = not new */
static uint32_t g_noexp_fw_hash = 0;
static int  g_noexp_fw_loaded = 0;
static long g_noexp_poll_ts = 0;
static int  g_noexp_mic = 0, g_noexp_tether = 0;
static long g_noexp_mic_since = 0;               /* the capture stream runs since (0 = not running) */
/* test hooks: the slow reads behind function pointers */
static int (*g_noexp_mic_fn)(void) = NULL;
static int (*g_noexp_tether_fn)(void) = NULL;
static int (*g_noexp_rec_fn)(long wall) = NULL;

static int asb_noexp_has(const char *p, const char *const *list) {
    if (!p || !*p) return 0;
    for (int i = 0; list[i]; i++) {
        size_t n = strlen(list[i]);
        if (strncmp(p, list[i], n) == 0 && (p[n] == 0 || p[n] == ':')) return 1;
    }
    return 0;
}
static int asb_noexp_pkg_call(const char *p) {
    static const char *const l[] = { "com.android.incallui", "com.android.dialer", "com.google.android.dialer",
        "com.oplus.incallui", "com.oneplus.dialer", "com.coloros.incallui", "com.android.server.telecom",
        "com.samsung.android.incallui", NULL };
    return asb_noexp_has(p, l);
}
static int asb_noexp_pkg_nav(const char *p) {
    static const char *const l[] = { "com.google.android.apps.maps", "com.waze", "ru.yandex.yandexnavi",
        "ru.yandex.yandexmaps", "ru.dublgis.dgismobile", "net.osmand", "net.osmand.plus", "com.sygic.aura",
        "com.here.app.maps", "com.autonavi.minimap", "com.baidu.BaiduMap", "com.tencent.map",
        "cz.seznam.mapy", "app.organicmaps", "com.mapswithme.maps.pro", NULL };
    return asb_noexp_has(p, l);
}

/* An ALSA capture substream runs - or, where the kernel lists none, an input thread does. */
static int asb_noexp_mic_impl(void) {
    DIR *dc = opendir(ASB_NOEXP_ASOUND);
    if (!dc) return asb_at_active(ASB_AT_IN, 0, ASB_AT_NOW()) == 1;
    int on = 0, listed = 0;
    struct dirent *ec;
    while (!on && (ec = readdir(dc)) != NULL) {
        if (strncmp(ec->d_name, "card", 4) != 0 || ec->d_name[4] < '0' || ec->d_name[4] > '9') continue;
        char cdir[96];
        snprintf(cdir, sizeof(cdir), ASB_NOEXP_ASOUND "/%.16s", ec->d_name);
        DIR *dp = opendir(cdir);
        if (!dp) continue;
        struct dirent *ep;
        while (!on && (ep = readdir(dp)) != NULL) {
            size_t ln = strlen(ep->d_name);
            if (strncmp(ep->d_name, "pcm", 3) != 0 || ln < 5 || ep->d_name[ln - 1] != 'c') continue;
            char pdir[160];
            snprintf(pdir, sizeof(pdir), "%s/%.24s", cdir, ep->d_name);
            DIR *ds = opendir(pdir);
            if (!ds) continue;
            struct dirent *es;
            while (!on && (es = readdir(ds)) != NULL) {
                if (strncmp(es->d_name, "sub", 3) != 0) continue;
                char sp[224], buf[48];
                snprintf(sp, sizeof(sp), "%s/%.12s/status", pdir, es->d_name);
                if (asb_ps_read(sp, buf, sizeof(buf)) <= 0) continue;
                listed = 1;
                if (strstr(buf, "RUNNING")) on = 1;
            }
            closedir(ds);
        }
        closedir(dp);
    }
    closedir(dc);
    return listed ? on : asb_at_active(ASB_AT_IN, 0, ASB_AT_NOW()) == 1;
}

/* A tethering interface is up: Wi-Fi hotspot, USB (RNDIS/NCM) or Bluetooth PAN. */
static int asb_noexp_tether_impl(void) {
    static const char *const ifs[] = { "ap0", "ap1", "swlan0", "softap0", "rndis0", "ncm0", "usb0", "bt-pan", NULL };
    for (int i = 0; ifs[i]; i++) {
        char p[128], b[16];
        snprintf(p, sizeof(p), ASB_NOEXP_NET "/%s/operstate", ifs[i]);
        if (asb_ps_read(p, b, sizeof(b)) > 0 && strncmp(b, "up", 2) == 0) return 1;
    }
    return 0;
}

/* The ROM's recorder runs a foreground service (a recording in progress). */
static int asb_noexp_rec_impl(long wall) {
    static const char *const r[] = { "com.oplus.screenrecorder", "com.coloros.screenrecorder", "com.oneplus.screenrecord", NULL };
    for (int i = 0; r[i]; i++) {
        int pid = asb_ps_pid(r[i], wall);
        if (pid <= 0) continue;
        char p[64], b[24];
        snprintf(p, sizeof(p), ASB_PS_PROC "/%d/oom_score_adj", pid);
        if (asb_ps_read(p, b, sizeof(b)) > 0 && atoi(b) < ASB_NOEXP_REC_ADJ) return 1;
    }
    return 0;
}

static uint32_t asb_noexp_hash(const char *s) {
    uint32_t h = 2166136261u;
    for (; s && *s; s++) { h ^= (unsigned char)*s; h *= 16777619u; }
    return h;
}

/* The firmware the phone runs now (fingerprint + incremental, from the governor). The first
 * time ever it is only recorded - nothing says it is new; a change starts a 24 h hold. */
static void asb_noexp_fw_check(const char *fwid, long wall) {
    g_noexp_fw_loaded = 1;
    if (!fwid || !*fwid) return;
    uint32_t h = asb_noexp_hash(fwid);
    unsigned int old = 0;
    long since = 0;
    int have = 0;
    FILE *f = fopen(ASB_NOEXP_FW_FILE, "r");
    if (f) {
        have = fscanf(f, "fw1 %x %ld", &old, &since) == 2;
        fclose(f);
    }
    if (have && (uint32_t)old == h) {
        g_noexp_fw_hash = h;
        g_noexp_fw_since = since;
        return;
    }
    g_noexp_fw_hash = h;
    g_noexp_fw_since = have ? wall : 0;
    char tmp[200];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_NOEXP_FW_FILE);
    f = fopen(tmp, "w");
    if (!f) return;
    int ok = fprintf(f, "fw1 %08x %ld\n", (unsigned)h, g_noexp_fw_since) > 0;
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_NOEXP_FW_FILE) != 0) remove(tmp);
}

static int asb_noexp_fw_new(long wall) {
    return g_noexp_fw_since > 0 && wall >= g_noexp_fw_since && wall - g_noexp_fw_since < ASB_NOEXP_FW_HOLD_S;
}

/* The full-day capture. Until V67-test9 it held every experiment for as long as it ran, and an
 * endless log runs for days: two owners kept one on and their phones measured nothing at all
 * (0 blocks, 0 pairs, "capture" on every tick). The capture is a steady load of about a tenth of
 * one core, the same under both settings of a pair - it makes a saving look slightly smaller,
 * never larger. What does spoil a pair is one block with the capture and one without: so the
 * gate closes for ten minutes at each start and end, and *flip asks the caller to forget the
 * blocks still waiting for their partner. */
static int  g_noexp_cap_prev = -1;
static long g_noexp_cap_ts = 0;
static int asb_noexp_capture(int live, long wall, int *flip) {
    live = live ? 1 : 0;
    if (flip) *flip = 0;
    if (live != g_noexp_cap_prev) {
        if (live || g_noexp_cap_prev == 1) { g_noexp_cap_ts = wall > 0 ? wall : 1; if (flip) *flip = 1; }
        g_noexp_cap_prev = live;
    }
    if (g_noexp_cap_ts && (wall < g_noexp_cap_ts || wall - g_noexp_cap_ts >= ASB_NOEXP_CAPTURE_SETTLE_S)) g_noexp_cap_ts = 0;
    return g_noexp_cap_ts != 0;
}

/* The one gate: NOEXP_NONE when an experiment may run (or count), else the reason. */
static int asb_noexp_reason(const asb_noexp_in_t *in) {
    if (!in) return NOEXP_NONE;
    if (g_noexp_poll_ts == 0 || in->wall - g_noexp_poll_ts >= ASB_NOEXP_POLL_S || in->wall < g_noexp_poll_ts) {
        g_noexp_poll_ts = in->wall > 0 ? in->wall : 1;
        g_noexp_mic = (g_noexp_mic_fn ? g_noexp_mic_fn : asb_noexp_mic_impl)();
        if (!g_noexp_mic || in->wall < g_noexp_mic_since) g_noexp_mic_since = g_noexp_mic ? in->wall : 0;
        else if (!g_noexp_mic_since) g_noexp_mic_since = in->wall;
        if (g_noexp_mic && in->wall - g_noexp_mic_since > ASB_NOEXP_MIC_STUCK_S) g_noexp_mic = 0;
        g_noexp_tether = (g_noexp_tether_fn ? g_noexp_tether_fn : asb_noexp_tether_impl)();
    }
    int r = NOEXP_NONE;
    const char *p = (in->screen_on && in->pkg) ? in->pkg : NULL;
    if (asb_noexp_pkg_call(p)) r = NOEXP_CALL;
    else if (g_noexp_mic) r = NOEXP_MIC;
    else if (asb_noexp_pkg_nav(p) || (in->screen_on && in->nav_bg)) r = NOEXP_NAV;
    else if (in->camera) r = NOEXP_CAMERA;
    else if (in->screen_on && (g_noexp_rec_fn ? g_noexp_rec_fn : asb_noexp_rec_impl)(in->wall)) r = NOEXP_SCREENREC;
    else if (g_noexp_tether) r = NOEXP_TETHER;
    else if (in->capture) r = NOEXP_CAPTURE;
    else if (!in->charging && in->soc > 0 && in->soc < ASB_NOEXP_SOC_MIN) r = NOEXP_LOWBAT;
    else if (in->thermal) r = NOEXP_THERMAL;
    else if (g_noexp_unusual) r = NOEXP_UNUSUAL;
    else if (asb_noexp_fw_new(in->wall)) r = NOEXP_FIRMWARE;
    else if (g_noexp_commute) r = NOEXP_COMMUTE;
    g_noexp_now = r;
    g_noexp_ticks[r]++;
    return r;
}

static void asb_noexp_state(FILE *f, long wall) {
    fprintf(f, "no_experiment=%s\n", g_noexp_names[g_noexp_now >= 0 && g_noexp_now < NOEXP_N ? g_noexp_now : 0]);
    fprintf(f, "no_experiment_ticks=\"");
    for (int i = 1; i < NOEXP_N; i++) fprintf(f, "%s%s:%lu", i > 1 ? "," : "", g_noexp_names[i], g_noexp_ticks[i]);
    fprintf(f, "\"\nno_experiment_free_ticks=%lu\n", g_noexp_ticks[NOEXP_NONE]);
    long left = asb_noexp_fw_new(wall) ? ASB_NOEXP_FW_HOLD_S - (wall - g_noexp_fw_since) : 0;
    fprintf(f, "no_experiment_firmware_hold_s=%ld\n", left);
}

#endif
