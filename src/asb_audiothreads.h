/* Playback and microphone use on a kernel that publishes no PCM state.
 *
 * /proc/asound/cardN/pcmNp/subN/status names a running stream, and it is what every audio probe
 * of the governor read. AudioReach kernels (OnePlus 13, 15 and their relatives) have the cards
 * but not those files: the probes found nothing to read and answered "nothing plays", so music
 * with the screen off counted as idle drain, a video with sound was a lit idle screen and an
 * experiment ran through a voice message. The shell watchers have had an answer for these
 * phones for a while (runtime/asb_audio_activity.sh): the threads of audioserver. Each output
 * and input has one, named AudioOut_* and AudioIn_*; it sleeps without a wakeup in standby and
 * runs many times a second while a stream is open. This is the same signal for the C side.
 *
 * What it costs: one stat() and one small schedstat read per audio thread and sample, samples
 * at least ASB_AT_GAP_S apart however often the answer is asked for. The names of the threads
 * are read again when their number changed (a microphone thread lives only as long as its
 * recording, a Bluetooth output appears with the headset) and otherwise once a minute, once in
 * five minutes while the screen is off and nothing plays; the walk over /proc that finds
 * audioserver happens only when it is not known. No timer of its own: it runs on the governor's
 * ticks and never wakes the phone. A phone with PCM state never gets here.
 *
 * A counter tells what happened BETWEEN two samples, not what happens now, and that needs care:
 *  - a message sound of two seconds makes a whole 45 s interval look busy, and one such answer
 *    would drop a night from the idle figure. Playback is therefore reported only once it is
 *    known to have run for ASB_AT_HOLD_S without a break: from the end of the first busy
 *    interval to the start of the last one, which takes at least three in a row;
 *  - the sample taken as the screen goes off covers the video that was just closed. The run
 *    starts again there, so what counts with the screen off was played with the screen off;
 *  - an interval longer than ASB_AT_STALE_S (the phone slept) says nothing when busy;
 *  - a thread that has not had one quiet interval in ASB_AT_STUCK_S is an always-on path, not
 *    music, and is left out until it rests once.
 * The microphone needs none of the first two: its only user holds experiments back, where an
 * answer that comes early is the safe one. */
#ifndef ASB_AUDIOTHREADS_H
#define ASB_AUDIOTHREADS_H

#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifndef ASB_AT_PROC
#define ASB_AT_PROC "/proc"
#endif
#define ASB_AT_MAX        24     /* audio threads followed at once */
#define ASB_AT_GAP_S      3L
#define ASB_AT_STALE_S    120L
#define ASB_AT_HOLD_S     8L
#define ASB_AT_STUCK_S    (3L * 3600)
#define ASB_AT_LIST_S     60L
#define ASB_AT_LIST_OFF_S 300L
#define ASB_AT_FIND_S     60L    /* audioserver not known: the first retries, then the slow ones */
#define ASB_AT_FIND_SLOW_S 600L

enum { ASB_AT_OUT = 0, ASB_AT_IN = 1 };
typedef struct {
    int           tid, dir;
    int           seen;          /* listed in the last pass over task/ */
    long long     runs;          /* times it was put on a CPU at the last sample, -1 = no sample */
    long          busy_since;    /* busy in every interval since, 0 = the last one was quiet */
} asb_at_thread_t;
static asb_at_thread_t g_at_th[ASB_AT_MAX];
static int  g_at_n = 0, g_at_pid = 0, g_at_finds = 0;
static long g_at_list_ts = 0, g_at_find_ts = 0;
static unsigned long g_at_links = 0;    /* links of task/: procfs counts the threads there */
typedef struct { long ts, first_end, last_start; int ans, screen; } asb_at_dir_t;
static asb_at_dir_t g_at_dir[2] = { { 0, 0, 0, -1, -1 }, { 0, 0, 0, -1, -1 } };

static int asb_at_read(const char *path, char *buf, size_t cap) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    ssize_t n = read(fd, buf, cap - 1);
    close(fd);
    if (n <= 0) return 0;
    buf[n] = 0;
    return 1;
}

static int asb_at_is_server(int pid) {
    char p[64], b[24];
    snprintf(p, sizeof(p), ASB_AT_PROC "/%d/comm", pid);
    return pid > 0 && asb_at_read(p, b, sizeof(b)) && strcmp(b, "audioserver\n") == 0;
}

static void asb_at_forget(void) {
    g_at_pid = 0; g_at_n = 0; g_at_list_ts = 0; g_at_links = 0;
    for (int i = 0; i < 2; i++) { g_at_dir[i].ts = 0; g_at_dir[i].first_end = 0; }
}

/* The third field of schedstat; -1 when the thread is gone or the kernel keeps no such count. */
static long long asb_at_runs(int tid) {
    char p[80], b[96];
    long long a = 0, w = 0, r = 0;
    snprintf(p, sizeof(p), ASB_AT_PROC "/%d/task/%d/schedstat", g_at_pid, tid);
    if (!asb_at_read(p, b, sizeof(b)) || sscanf(b, "%lld %lld %lld", &a, &w, &r) != 3 || r < 0) return -1;
    return r;
}

static unsigned long asb_at_task_links(void) {
    char p[64];
    struct stat st;
    snprintf(p, sizeof(p), ASB_AT_PROC "/%d/task", g_at_pid);
    return stat(p, &st) == 0 ? (unsigned long)st.st_nlink : 0;
}

/* The threads of audioserver that carry a stream. One that is still there keeps its history;
 * one that is new since the last pass did all of its runs since then, so it counts from 0. */
static void asb_at_list(long now) {
    char p[80], b[24];
    long long from = g_at_links ? 0 : -1;
    g_at_list_ts = now;
    g_at_links = asb_at_task_links();
    snprintf(p, sizeof(p), ASB_AT_PROC "/%d/task", g_at_pid);
    DIR *d = opendir(p);
    if (!d) { asb_at_forget(); return; }
    for (int i = 0; i < g_at_n; i++) g_at_th[i].seen = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        int tid = atoi(e->d_name), i = 0;
        if (tid <= 0) continue;
        snprintf(p, sizeof(p), ASB_AT_PROC "/%d/task/%d/comm", g_at_pid, tid);
        if (!asb_at_read(p, b, sizeof(b))) continue;
        int dir = strncmp(b, "AudioOut_", 9) == 0 ? ASB_AT_OUT : strncmp(b, "AudioIn_", 8) == 0 ? ASB_AT_IN : -1;
        if (dir < 0) continue;
        while (i < g_at_n && !(g_at_th[i].tid == tid && g_at_th[i].dir == dir)) i++;
        if (i == g_at_n) {
            if (g_at_n >= ASB_AT_MAX) continue;
            g_at_n++;
            g_at_th[i].tid = tid; g_at_th[i].dir = dir;
            g_at_th[i].runs = from; g_at_th[i].busy_since = 0;
        }
        g_at_th[i].seen = 1;
    }
    closedir(d);
    int k = 0;
    for (int i = 0; i < g_at_n; i++) if (g_at_th[i].seen) g_at_th[k++] = g_at_th[i];
    g_at_n = k;
}

static int asb_at_find(long now) {
    long wait = g_at_finds < 5 ? ASB_AT_FIND_S : ASB_AT_FIND_SLOW_S;
    if (g_at_find_ts && now >= g_at_find_ts && now - g_at_find_ts < wait) return 0;
    g_at_find_ts = now; g_at_finds++;
    DIR *d = opendir(ASB_AT_PROC);
    if (!d) return 0;
    struct dirent *e;
    while (!g_at_pid && (e = readdir(d)) != NULL) {
        int pid = atoi(e->d_name);
        if (asb_at_is_server(pid)) g_at_pid = pid;
    }
    closedir(d);
    if (g_at_pid) g_at_finds = 0;
    return g_at_pid > 0;
}

/* 1 = a stream of this direction runs, 0 = none does, -1 = cannot tell (yet). `now` is a clock
 * that counts sleep, in seconds. */
static int asb_at_active(int dir, int screen_on, long now) {
    asb_at_dir_t *s = &g_at_dir[dir];
    int went_off = s->screen == 1 && !screen_on;
    s->screen = screen_on ? 1 : 0;
    if (s->ts && now >= s->ts && now - s->ts < ASB_AT_GAP_S && !went_off) return s->ans;
    if (!g_at_pid && !asb_at_find(now)) return s->ans = -1;
    long every = g_at_dir[ASB_AT_OUT].screen == 0 && g_at_dir[ASB_AT_OUT].ans != 1 ? ASB_AT_LIST_OFF_S : ASB_AT_LIST_S;
    if (!g_at_list_ts || now < g_at_list_ts || now - g_at_list_ts >= every || asb_at_task_links() != g_at_links) {
        if (!asb_at_is_server(g_at_pid)) { asb_at_forget(); return s->ans = -1; }
        asb_at_list(now);
        if (!g_at_pid) return s->ans = -1;
    }
    long dt = s->ts ? now - s->ts : 0;
    int busy = 0, known = 0, gone = 0;
    for (int i = 0; i < g_at_n; i++) {
        asb_at_thread_t *t = &g_at_th[i];
        if (t->dir != dir) continue;
        long long r = asb_at_runs(t->tid), was = t->runs;
        t->runs = r;
        if (r < 0) { t->busy_since = 0; gone = 1; continue; }
        known++;
        if (was < 0 || dt <= 0) continue;
        /* two runs in five seconds, the shell probe's rule: a compressed offload stream wakes
         * its thread about once a second, a mixer 25 times and more */
        if (r - was < 2 || (r - was) * 5 < dt * 2) { t->busy_since = 0; continue; }
        if (!t->busy_since) t->busy_since = s->ts;
        if (now - t->busy_since < ASB_AT_STUCK_S) busy = 1;
    }
    if (gone) g_at_list_ts = 0;           /* a closed output, or audioserver restarted */
    long start = s->ts;
    s->ts = now;
    /* An output exists from boot on; an input only while something records. */
    if (!known) { s->first_end = 0; return s->ans = (dir == ASB_AT_IN && !gone) ? 0 : -1; }
    if (dt <= 0) { s->first_end = 0; return s->ans = -1; }
    if (!busy) { s->first_end = 0; return s->ans = 0; }
    if (dir == ASB_AT_IN) return s->ans = 1;
    if (went_off || dt > ASB_AT_STALE_S) { s->first_end = 0; return s->ans = -1; }
    if (!s->first_end) s->first_end = now;
    s->last_start = start;
    return s->ans = (s->last_start - s->first_end >= ASB_AT_HOLD_S) ? 1 : -1;
}

static long asb_at_now(void) {
    struct timespec t;
    return clock_gettime(CLOCK_BOOTTIME, &t) == 0 ? (long)t.tv_sec + 1 : 0;
}
#ifndef ASB_AT_NOW               /* host tests drive the clock */
#define ASB_AT_NOW() asb_at_now()
#endif

#endif
