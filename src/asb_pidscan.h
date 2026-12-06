/* Smart V8: where a few named processes live, without a poller.
 *
 * The frame-thread boost (asb_frameboost.h) needs the pids of SystemUI and the launcher, and
 * the no-experiment gate (asb_noexp.h) wants to know whether the ROM's screen recorder runs a
 * foreground service. Neither may walk /proc on every tick: a phone has 600-900 processes.
 *
 * So a small cache: a name that is asked for is looked up in the cache first and the cached pid
 * is checked against its own /proc/<pid>/cmdline (one small read). Only when that fails, and
 * the last full walk is at least ASB_PS_RESCAN_S old, /proc is walked once and every watched
 * name found on the way is cached. A process that does not exist costs one walk per ten
 * minutes at most. Nothing here writes anything. */
#ifndef ASB_PIDSCAN_H
#define ASB_PIDSCAN_H

#include <ctype.h>
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifndef ASB_PS_PROC
#define ASB_PS_PROC "/proc"
#endif
#define ASB_PS_RESCAN_S 600
#define ASB_PS_SLOTS    12

static const char *const g_ps_watch[] = {
    "com.android.systemui",
    /* launchers (the same names Smart treats as scaffold, plus AOSP's) */
    "com.oplus.launcher", "com.oneplus.launcher", "com.android.launcher", "com.android.launcher3",
    "com.google.android.apps.nexuslauncher",
    /* the ROM's screen recorders */
    "com.oplus.screenrecorder", "com.coloros.screenrecorder", "com.oneplus.screenrecord",
    /* Smart V8 (T9): the compiler a background dexopt job runs */
    "/apex/com.android.art/bin/dex2oat64", "/apex/com.android.art/bin/dex2oat32",
    NULL
};
typedef struct { int pid; long seen; } asb_ps_slot_t;
static asb_ps_slot_t g_ps[ASB_PS_SLOTS];
static long g_ps_scan_ts = 0;
static unsigned long g_ps_scans = 0;

static int asb_ps_read(const char *path, char *buf, size_t cap) {
    if (!buf || cap < 2) return -1;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, cap - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = 0;
    return (int)n;
}

/* 1 when /proc/<pid>/cmdline is exactly this process name (an app's main process). */
static int asb_ps_is(int pid, const char *name) {
    if (pid <= 1 || !name) return 0;
    char path[64], buf[160];
    snprintf(path, sizeof(path), ASB_PS_PROC "/%d/cmdline", pid);
    if (asb_ps_read(path, buf, sizeof(buf)) <= 0) return 0;
    return strcmp(buf, name) == 0;
}

static int asb_ps_watch_idx(const char *name) {
    for (int i = 0; g_ps_watch[i] && i < ASB_PS_SLOTS; i++)
        if (strcmp(g_ps_watch[i], name) == 0) return i;
    return -1;
}

static void asb_ps_rescan(long wall) {
    g_ps_scan_ts = wall > 0 ? wall : 1;
    g_ps_scans++;
    for (int i = 0; i < ASB_PS_SLOTS; i++) g_ps[i].pid = 0;
    DIR *d = opendir(ASB_PS_PROC);
    if (!d) return;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        if (!isdigit((unsigned char)e->d_name[0])) continue;
        int pid = atoi(e->d_name);
        if (pid <= 1) continue;
        char path[64], buf[160];
        snprintf(path, sizeof(path), ASB_PS_PROC "/%d/cmdline", pid);
        if (asb_ps_read(path, buf, sizeof(buf)) <= 0 || !strchr(buf, '.')) continue;
        int w = asb_ps_watch_idx(buf);
        if (w >= 0 && !g_ps[w].pid) { g_ps[w].pid = pid; g_ps[w].seen = wall; }
    }
    closedir(d);
}

/* The pid of a watched process, 0 when it does not run (or not known within the rescan wait). */
static int asb_ps_pid(const char *name, long wall) {
    int w = name ? asb_ps_watch_idx(name) : -1;
    if (w < 0) return 0;
    if (g_ps[w].pid && asb_ps_is(g_ps[w].pid, name)) return g_ps[w].pid;
    g_ps[w].pid = 0;
    if (g_ps_scan_ts == 0 || wall - g_ps_scan_ts >= ASB_PS_RESCAN_S || wall < g_ps_scan_ts) {
        asb_ps_rescan(wall);
        if (g_ps[w].pid && asb_ps_is(g_ps[w].pid, name)) return g_ps[w].pid;
    }
    return 0;
}

/* The running launcher among the watched ones, its name in *name (NULL when none). */
static int asb_ps_launcher(long wall, const char **name) {
    static const char *const l[] = { "com.oplus.launcher", "com.oneplus.launcher", "com.android.launcher",
                                     "com.android.launcher3", "com.google.android.apps.nexuslauncher", NULL };
    if (name) *name = NULL;
    for (int pass = 0; pass < 2; pass++) {
        for (int i = 0; l[i]; i++) {
            int w = asb_ps_watch_idx(l[i]);
            if (w < 0) continue;
            /* first pass: only what is cached and still alive, so one walk serves all names */
            if (pass == 0 && !(g_ps[w].pid && asb_ps_is(g_ps[w].pid, l[i]))) continue;
            int pid = pass == 0 ? g_ps[w].pid : asb_ps_pid(l[i], wall);
            if (pid > 0) { if (name) *name = l[i]; return pid; }
        }
    }
    return 0;
}

#endif
