/* asb_evonight.h - Evolution plan E5 (a night as the unit of an experiment) and E4 (the kernel's
 * split of a night into the cost of sleep and the cost of being awake).
 *
 * The lab's blocks are 20-40 minutes; a setting that only shows over a whole night (the radio
 * with the screen off, Wi-Fi power save, the write-back interval) needs the night itself as the
 * sample. This file only measures: it adds up the screen-off, unplugged time between 00:00 and
 * 06:00 local time, the charge spent in it, the share of it awake, the mobile traffic, the
 * finished suspends and the battery temperature, and when the window is over it appends one line
 * to nights.tsv. The planner (runtime/asb_evolution_night.sh) decides what the next night runs,
 * and the screen-off tuner applies it; neither runs from here except one "close" request after a
 * night was written, within the fork budget, when night experiments are on.
 *
 * With a KRILIKD kernel that publishes /sys/kernel/krilikd/energy (token ENERGY) the night also
 * carries the kernel's own split: charge and time spent asleep and awake, read at each suspend and
 * resume. Without it the awake share is the governor's own count of busy ticks and the split is
 * not given. Nothing is estimated in its place.
 *
 * Reads only: the charge counter, /sys/power/suspend_stats/success (never wakeup_count, whose read
 * can block), the KRILIKD file. Writes: nights.tsv (append), /dev/.asb/evo_night.txt (status) and
 * /dev/.asb/evo_night.state (a half-made night, so a governor restart does not lose it). */
#ifndef ASB_EVONIGHT_H
#define ASB_EVONIGHT_H

#ifndef ASB_EVN_DIR
#define ASB_EVN_DIR      "/data/adb/asb/evolution"
#endif
#define ASB_EVN_FILE     ASB_EVN_DIR "/nights.tsv"
#define ASB_EVN_ARM      ASB_EVN_DIR "/night_arm"
#define ASB_EVN_ON       ASB_EVN_DIR "/night_on"
#ifndef ASB_EVN_RUN
#define ASB_EVN_RUN      "/dev/.asb"
#endif
#define ASB_EVN_APPLIED  ASB_EVN_RUN "/evo_night_applied"
#define ASB_EVN_STATUS   ASB_EVN_RUN "/evo_night.txt"
#define ASB_EVN_STATE    ASB_EVN_RUN "/evo_night.state"
#ifndef ASB_KENERGY_PATH
#define ASB_KENERGY_PATH "/sys/kernel/krilikd/energy"
#endif
#ifndef ASB_SUSPENDS_PATH
#define ASB_SUSPENDS_PATH "/sys/power/suspend_stats/success"
#endif
#define ASB_EVN_TO_H     6            /* the window is [00:00, 06:00) local time */
#define ASB_EVN_MIN_S    (3L * 3600)  /* a night with less screen-off time in it is not written */
#define ASB_EVN_SEG_MIN  60           /* a screen-off stretch shorter than this is not counted */
#define ASB_EVN_MAGIC    0x314e5645u

typedef struct {
    int ok;                         /* contract 1 and source=battery */
    long long suspends, sleep_ms, awake_ms, sleep_uah, awake_uah;
    long long sleep_vms, awake_vms;  /* time of the stretches whose charge was counted */
} asb_kenergy_t;

typedef struct {
    uint32_t magic;
    int      date;                  /* yyyymmdd of the morning the window ends on; 0 = none */
    long     off_s, cc_s;           /* counted screen-off seconds; of them, with a charge reading */
    long long uah, net;             /* charge spent; mobile bytes */
    double   v_sum; long v_n;
    long     ticks, busy, music_s;
    long long t_sum; long t_n;      /* battery temperature, tenths of a degree */
    int      soc0, soc1, segs, applied, mixed;
    long long susp;                 /* finished suspends in the counted stretches, -1 unknown */
    int      k_ok;                  /* every stretch had the kernel split */
    long long k_sleep_ms, k_awake_ms, k_sleep_uah, k_awake_uah, k_sleep_vms, k_awake_vms;
    char     exp[24], knob[24], arm[8];
    /* the stretch under way */
    int      seg, s_chk, s_app;     /* s_app: the tuner's file showed this night's arm in the stretch */
    long     s_t0, s_last;
    long     s_cc0;
    long long s_net0, s_susp0;
    asb_kenergy_t s_k0;
} asb_evn_t;

static asb_evn_t g_evn;
static int  g_evn_loaded = 0;
static int  g_evn_close_ask = 0;    /* the governor runs the planner's "close" once */
static long g_evn_written = 0;      /* nights written this run */
static long g_evn_last_ts = 0;

static int asb_kenergy_read(asb_kenergy_t *e) {
    memset(e, 0, sizeof(*e));
    FILE *f = fopen(ASB_KENERGY_PATH, "re");
    if (!f) return -1;
    char line[96];
    int contract = 0, battery = 0, have = 0;
    while (fgets(line, sizeof(line), f)) {
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = 0;
        const char *v = eq + 1;
        long long n = strtoll(v, NULL, 10);
        if (!strcmp(line, "contract")) contract = (int)n;
        else if (!strcmp(line, "source")) battery = !strncmp(v, "battery", 7);
        else if (!strcmp(line, "suspends")) { e->suspends = n; have |= 1; }
        else if (!strcmp(line, "sleep_ms")) { e->sleep_ms = n; have |= 2; }
        else if (!strcmp(line, "awake_ms")) { e->awake_ms = n; have |= 4; }
        else if (!strcmp(line, "sleep_uah")) { e->sleep_uah = n; have |= 8; }
        else if (!strcmp(line, "awake_uah")) { e->awake_uah = n; have |= 16; }
        else if (!strcmp(line, "sleep_valid_ms")) { e->sleep_vms = n; have |= 32; }
        else if (!strcmp(line, "awake_valid_ms")) { e->awake_vms = n; have |= 64; }
    }
    fclose(f);
    /* The first contract had no *_valid_ms: then all the time counts. */
    if (!(have & 32)) e->sleep_vms = e->sleep_ms;
    if (!(have & 64)) e->awake_vms = e->awake_ms;
    have &= 31;
    e->ok = contract == 1 && battery && have == 31;
    return e->ok ? 0 : -1;
}

static long long asb_evn_suspends(void) {
    FILE *f = fopen(ASB_SUSPENDS_PATH, "re");
    if (!f) return -1;
    long long v = -1;
    if (fscanf(f, "%lld", &v) != 1) v = -1;
    fclose(f);
    return v;
}

/* The night's plan as the planner left it: night1|exp=..|knob=..|arm=A|... */
static void asb_evn_read_arm(char *exp, size_t el, char *knob, size_t kl, char *arm, size_t al) {
    snprintf(exp, el, "-"); snprintf(knob, kl, "-"); snprintf(arm, al, "-");
    FILE *f = fopen(ASB_EVN_ARM, "re");
    if (!f) return;
    char line[256];
    if (fgets(line, sizeof(line), f) && !strncmp(line, "night1|", 7)) {
        char *save = NULL;
        for (char *t = strtok_r(line + 7, "|\n", &save); t; t = strtok_r(NULL, "|\n", &save)) {
            if (!strncmp(t, "exp=", 4)) snprintf(exp, el, "%.23s", t + 4);
            else if (!strncmp(t, "knob=", 5)) snprintf(knob, kl, "%.23s", t + 5);
            else if (!strncmp(t, "arm=", 4)) snprintf(arm, al, "%.7s", t + 4);
        }
    }
    fclose(f);
}

/* Is this night's arm applied now? The tuner writes "exp=<id>|arm=<A|B>|ts=<epoch>" at every
 * screen-off inside the night's window and removes it when the screen comes on, so the file seen
 * a minute into a stretch tells whether that stretch ran the arm. */
static int asb_evn_applied(long t0) {
    FILE *f = fopen(ASB_EVN_APPLIED, "re");
    if (!f) return 0;
    char line[128], exp[24] = "", arm[8] = "";
    long ts = 0;
    int ok = 0;
    if (fgets(line, sizeof(line), f) &&
        sscanf(line, "exp=%23[^|]|arm=%7[^|]|ts=%ld", exp, arm, &ts) == 3)
        ok = !strcmp(exp, g_evn.exp) && !strcmp(arm, g_evn.arm) && ts >= t0 - 86400 && ts <= t0 + 86400;
    fclose(f);
    return ok;
}

static void asb_evn_save_state(void) {
    FILE *f = fopen(ASB_EVN_STATE ".tmp", "wb");
    if (!f) return;
    size_t n = fwrite(&g_evn, 1, sizeof(g_evn), f);
    if (fclose(f) == 0 && n == sizeof(g_evn)) rename(ASB_EVN_STATE ".tmp", ASB_EVN_STATE);
    else unlink(ASB_EVN_STATE ".tmp");
}

static void asb_evn_load_state(void) {
    g_evn_loaded = 1;
    memset(&g_evn, 0, sizeof(g_evn));
    FILE *f = fopen(ASB_EVN_STATE, "rb");
    if (!f) return;
    asb_evn_t t;
    size_t n = fread(&t, 1, sizeof(t), f);
    fclose(f);
    if (n == sizeof(t) && t.magic == ASB_EVN_MAGIC) {
        t.seg = 0;                  /* the stretch under way at the restart is not counted */
        g_evn = t;
    }
}

static void asb_evn_reset(int date, int soc) {
    memset(&g_evn, 0, sizeof(g_evn));
    g_evn.magic = ASB_EVN_MAGIC;
    g_evn.date = date;
    g_evn.soc0 = g_evn.soc1 = soc;
    g_evn.k_ok = 1;
    asb_evn_read_arm(g_evn.exp, sizeof(g_evn.exp), g_evn.knob, sizeof(g_evn.knob), g_evn.arm, sizeof(g_evn.arm));
}

static void asb_evn_seg_end(long wall, int soc) {
    if (!g_evn.seg) return;
    g_evn.seg = 0;
    long dur = wall - g_evn.s_t0;
    if (dur < ASB_EVN_SEG_MIN) return;
    g_evn.off_s += dur;
    g_evn.segs++;
    g_evn.soc1 = soc;
    long cc1 = g_lab_read_cc ? g_lab_read_cc() : -1;
    if (g_evn.s_cc0 > 0 && cc1 > 0 && cc1 < g_evn.s_cc0) { g_evn.uah += g_evn.s_cc0 - cc1; g_evn.cc_s += dur; }
    if (g_lab_read_net && g_evn.s_net0 >= 0) {
        long long n1 = g_lab_read_net();
        if (n1 >= g_evn.s_net0) g_evn.net += n1 - g_evn.s_net0;
    }
    long long s1 = asb_evn_suspends();
    if (g_evn.susp >= 0 && g_evn.s_susp0 >= 0 && s1 >= g_evn.s_susp0) g_evn.susp += s1 - g_evn.s_susp0;
    else g_evn.susp = -1;
    asb_kenergy_t k1;
    if (g_evn.s_k0.ok && asb_kenergy_read(&k1) == 0 && k1.sleep_ms >= g_evn.s_k0.sleep_ms && k1.awake_ms >= g_evn.s_k0.awake_ms) {
        g_evn.k_sleep_ms += k1.sleep_ms - g_evn.s_k0.sleep_ms;
        g_evn.k_awake_ms += k1.awake_ms - g_evn.s_k0.awake_ms;
        g_evn.k_sleep_uah += k1.sleep_uah - g_evn.s_k0.sleep_uah;
        g_evn.k_awake_uah += k1.awake_uah - g_evn.s_k0.awake_uah;
        g_evn.k_sleep_vms += k1.sleep_vms - g_evn.s_k0.sleep_vms;
        g_evn.k_awake_vms += k1.awake_vms - g_evn.s_k0.awake_vms;
    } else {
        g_evn.k_ok = 0;
    }
    if (strcmp(g_evn.arm, "-") && (g_evn.s_app || (!g_evn.s_chk && asb_evn_applied(g_evn.s_t0)))) g_evn.applied++;
    asb_evn_save_state();
}

static void asb_evn_status(long wall) {
    FILE *f = fopen(ASB_EVN_STATUS ".tmp", "w");
    if (!f) return;
    asb_kenergy_t k;
    int kok = asb_kenergy_read(&k) == 0;
    fprintf(f, "nnow|date=%d|off_s=%ld|segs=%d|seg=%d|exp=%s|knob=%s|arm=%s|applied=%d|written=%ld|last=%ld|on=%d\n",
            g_evn.date, g_evn.off_s, g_evn.segs, g_evn.seg, g_evn.exp, g_evn.knob, g_evn.arm, g_evn.applied,
            g_evn_written, g_evn_last_ts, access(ASB_EVN_ON, F_OK) == 0);
    if (kok)
        fprintf(f, "kenergy|src=krilikd|suspends=%lld|sleep_ms=%lld|awake_ms=%lld|sleep_uah=%lld|awake_uah=%lld\n",
                k.suspends, k.sleep_ms, k.awake_ms, k.sleep_uah, k.awake_uah);
    else
        fprintf(f, "kenergy|src=none\n");
    (void)wall;
    if (fclose(f) == 0) rename(ASB_EVN_STATUS ".tmp", ASB_EVN_STATUS);
}

/* The night is over: one line when it had enough screen-off time in it. */
static void asb_evn_close(long wall) {
    if (g_evn.date && g_evn.off_s >= ASB_EVN_MIN_S) {
        double h = (double)g_evn.off_s / 3600.0;
        double mw = -1.0;
        if (g_evn.cc_s >= g_evn.off_s / 2 && g_evn.v_n > 0 && g_evn.uah > 0) {
            double ma = ((double)g_evn.uah / 1000.0) / ((double)g_evn.cc_s / 3600.0);
            mw = ma * ((g_evn.v_sum / (double)g_evn.v_n) / 1e6);
        }
        int awake_x1000, ksrc = g_evn.k_ok && (g_evn.k_sleep_ms + g_evn.k_awake_ms) > 0;
        if (ksrc) awake_x1000 = (int)(g_evn.k_awake_ms * 1000 / (g_evn.k_sleep_ms + g_evn.k_awake_ms));
        else awake_x1000 = g_evn.ticks > 0 ? (int)(g_evn.busy * 1000 / g_evn.ticks) : -1;
        double kibps = (double)g_evn.net / 1024.0 / (double)g_evn.off_s;
        mkdir(ASB_EVN_DIR, 0700);
        FILE *f = fopen(ASB_EVN_FILE, "ae");
        if (f) {
            fprintf(f, "n1|date=%d|exp=%s|knob=%s|arm=%s|h_x100=%d|mw=%.0f|pph_x100=%d|awake_x1000=%d|kibps_x10=%d|"
                       "suspends=%lld|temp_dc=%lld|soc0=%d|soc1=%d|segs=%d|applied=%d|music_s=%ld|ksrc=%s|"
                       "ksleep_ms=%lld|kawake_ms=%lld|ksleep_uah=%lld|kawake_uah=%lld|ksleep_vms=%lld|kawake_vms=%lld\n",
                    g_evn.date, g_evn.exp, g_evn.knob, g_evn.mixed ? "mixed" : g_evn.arm, (int)(h * 100.0), mw,
                    (int)((double)(g_evn.soc0 - g_evn.soc1) * 100.0 / h), awake_x1000, (int)(kibps * 10.0),
                    g_evn.susp, g_evn.t_n ? g_evn.t_sum / g_evn.t_n : -1, g_evn.soc0, g_evn.soc1, g_evn.segs,
                    g_evn.applied, g_evn.music_s, ksrc ? "krilikd" : "none",
                    ksrc ? g_evn.k_sleep_ms : -1, ksrc ? g_evn.k_awake_ms : -1,
                    ksrc ? g_evn.k_sleep_uah : -1, ksrc ? g_evn.k_awake_uah : -1,
                    ksrc ? g_evn.k_sleep_vms : -1, ksrc ? g_evn.k_awake_vms : -1);
            if (fclose(f) == 0) {
                g_evn_written++;
                g_evn_last_ts = wall;
                if (access(ASB_EVN_ON, F_OK) == 0) g_evn_close_ask = 1;
            }
        }
    }
    memset(&g_evn, 0, sizeof(g_evn));
    unlink(ASB_EVN_STATE);
}

/* Once per governor tick, after the lab. */
static void asb_evn_tick(const asb_lab_in_t *in) {
    if (!g_evn_loaded) asb_evn_load_state();
    if (in->wall <= 0) return;
    time_t t = (time_t)in->wall;
    struct tm tmv;
    if (!localtime_r(&t, &tmv)) return;
    int date = (tmv.tm_year + 1900) * 10000 + (tmv.tm_mon + 1) * 100 + tmv.tm_mday;
    int in_win = tmv.tm_hour < ASB_EVN_TO_H;
    /* A night from another window (the phone was off at 06:00, or the clock jumped) is closed
     * before anything else; it is written only if it had its hours. */
    if (g_evn.date && (g_evn.date != date || !in_win)) {
        asb_evn_seg_end(in->wall, in->soc);
        asb_evn_close(in->wall);
        asb_evn_status(in->wall);
    }
    int seg_ok = in_win && !in->screen_on && !in->charging;
    if (g_evn.seg && (!seg_ok || in->wall < g_evn.s_last)) {
        asb_evn_seg_end(in->wall, in->soc);
        asb_evn_status(in->wall);
    }
    if (!seg_ok) return;
    if (!g_evn.date) asb_evn_reset(date, in->soc);
    if (!g_evn.seg) {
        char exp[24], knob[24], arm[8];
        asb_evn_read_arm(exp, sizeof(exp), knob, sizeof(knob), arm, sizeof(arm));
        if (strcmp(exp, g_evn.exp) || strcmp(arm, g_evn.arm)) g_evn.mixed = 1;
        g_evn.seg = 1; g_evn.s_chk = 0; g_evn.s_app = 0;
        g_evn.s_t0 = g_evn.s_last = in->wall;
        g_evn.s_cc0 = g_lab_read_cc ? g_lab_read_cc() : -1;
        g_evn.s_net0 = g_lab_read_net ? g_lab_read_net() : -1;
        g_evn.s_susp0 = asb_evn_suspends();
        if (asb_kenergy_read(&g_evn.s_k0) != 0) g_evn.k_ok = 0;
        return;
    }
    long dt = in->wall - g_evn.s_last;
    g_evn.s_last = in->wall;
    if (!g_evn.s_chk && in->wall - g_evn.s_t0 >= 60) { g_evn.s_chk = 1; g_evn.s_app = asb_evn_applied(g_evn.s_t0); }
    g_evn.ticks++;
    if (in->idle_busy) g_evn.busy++;
    if (in->music && dt > 0 && dt <= 120) g_evn.music_s += dt;
    if (in->voltage_uv > 3000000 && in->voltage_uv < 4800000) { g_evn.v_sum += in->voltage_uv; g_evn.v_n++; }
    g_evn.t_sum += in->bat_temp_dc; g_evn.t_n++;
}

#endif
