/* Smart V8 (R3/A9): a targeted boost for the two threads that draw a frame.
 *
 * Every lift so far raised the ceilings of whole clusters: all cores may run faster for a few
 * seconds after a wake or an app switch. What draws the frame is two threads - the app's UI
 * (main) thread and its RenderThread. The kernel's per-task utilization clamp (uclamp.min, set
 * with sched_setattr and SCHED_FLAG_UTIL_CLAMP_MIN) asks the scheduler to treat just those two
 * as at least that busy: they get a fast core and a higher clock at once, the rest of the phone
 * does not. Field (OP15 eternal log, 05.12): 3.7 % late frames in wake windows against 1.1 %
 * elsewhere, SystemUI 8.1 % - the wake is exactly where the lock screen's two threads draw.
 *
 *  - wake lift (screen on, glance, first touch, lock key; A9): SystemUI and the launcher;
 *  - app switch and cold start lift: the app in front (its main process in the top-app cgroup).
 * The value is smart_frame_boost (0..1024, 512 by default, 0 = off), Smart only, never under a
 * thermal cap/veto (the boost is dropped there, never raised), never above what the thread
 * already has (a thread someone else boosted higher is left alone). The flags keep the policy,
 * nice and priority (SCHED_FLAG_KEEP_ALL): only the clamp moves.
 *
 * Every boost is given back: when the lift window ends, on a profile change, on a thermal cap
 * and on governor exit, each thread gets the value it had before - only if it still holds ours
 * (another writer that changed it meanwhile keeps its value: counted as "yielded").
 *
 * Support is probed once on the governor's own thread with a no-op write (its current value):
 * a kernel without CONFIG_UCLAMP_TASK answers EOPNOTSUPP/EINVAL/ENOSYS and the class stays off,
 * "unsupported", for the run.
 *
 * Authority (owner's decision): frame threads go to autopilot, after a report-only period like
 * every new lever class. Report: each lift counts whether it would have boosted (threads found,
 * supported); after ASB_FB_REPORT_DAYS distinct days with at least ASB_FB_REPORT_MIN such lifts
 * it acts by itself ("auto"). The days and counts persist. Nothing about a saving is claimed:
 * the late-frame share of the wake windows is what to compare, in a capture. */
#ifndef ASB_FRAMEBOOST_H
#define ASB_FRAMEBOOST_H

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/syscall.h>
#include "asb_pidscan.h"

#ifndef ASB_FB_FILE
#define ASB_FB_FILE         "/data/adb/asb/smart_frameboost.bin"
#endif
#ifndef ASB_FB_TOPAPP_A
#define ASB_FB_TOPAPP_A     "/dev/cpuset/top-app/cgroup.procs"
#endif
#ifndef ASB_FB_TOPAPP_B
#define ASB_FB_TOPAPP_B     "/dev/cpuctl/top-app/cgroup.procs"
#endif
#define ASB_FB_MAGIC        0x41534631u   /* "ASF1" */
#define ASB_FB_REPORT_DAYS  7u
#define ASB_FB_REPORT_MIN   50u
#define ASB_FB_MAX_T        4
#define ASB_FB_RESOLVE_TRIES 3

#define ASB_FB_FLAG_KEEP_POLICY 0x08u
#define ASB_FB_FLAG_KEEP_PARAMS 0x10u
#define ASB_FB_FLAG_UCLAMP_MIN  0x20u

typedef struct {
    uint32_t size, sched_policy;
    uint64_t sched_flags;
    int32_t  sched_nice;
    uint32_t sched_priority;
    uint64_t sched_runtime, sched_deadline, sched_period;
    uint32_t sched_util_min, sched_util_max;
} asb_fb_attr_t;

static int asb_fb_getattr_sys(int tid, asb_fb_attr_t *a) {
#ifdef SYS_sched_getattr
    memset(a, 0, sizeof(*a));
    return (int)syscall(SYS_sched_getattr, tid, a, (unsigned)sizeof(*a), 0u);
#else
    (void)tid; (void)a; errno = ENOSYS; return -1;
#endif
}
static int asb_fb_setmin_sys(int tid, uint32_t util_min) {
#ifdef SYS_sched_setattr
    asb_fb_attr_t a;
    memset(&a, 0, sizeof(a));
    a.size = (uint32_t)sizeof(a);
    a.sched_flags = ASB_FB_FLAG_KEEP_POLICY | ASB_FB_FLAG_KEEP_PARAMS | ASB_FB_FLAG_UCLAMP_MIN;
    a.sched_util_min = util_min;
    return (int)syscall(SYS_sched_setattr, tid, &a, 0u);
#else
    (void)tid; (void)util_min; errno = ENOSYS; return -1;
#endif
}
/* swappable for the tests (the way the lab's meters are) */
static int (*g_fb_getattr)(int tid, asb_fb_attr_t *a) = asb_fb_getattr_sys;
static int (*g_fb_setmin)(int tid, uint32_t util_min) = asb_fb_setmin_sys;
static int (*g_fb_selftid)(void) = NULL;
/* Smart V8 (U5): asked at an app switch / cold start - 1 skips an app whose jank the diagnosis
 * calls its own (an LSPosed hook, jank at any headroom): no boost is spent there. NULL = none. */
static int (*g_fb_skip_app)(const char *pkg) = NULL;

typedef struct {
    uint32_t magic, size;
    uint32_t days, last_day;            /* report period: distinct days with a lift that would boost */
    uint32_t would, would_today;        /* lifts that would have boosted (report mode) */
    uint32_t boosts, restores, yielded, failures, gone;
    uint32_t auto_since;                /* wall time the class went to auto, 0 = still report */
} asb_fb_store_t;

typedef struct { int pid, tid; uint32_t prev, ours; } asb_fb_thr_t;

static asb_fb_store_t g_fb;
static int  g_fb_loaded = 0, g_fb_dirty = 0;
static long g_fb_saved_ts = 0;
static int  g_fb_supported = -1;          /* -1 not probed, 0 no, 1 yes */
static int  g_fb_probe_errno = 0;
static int  g_fb_perm_checked = 0;       /* the no-op write on another process was tried */
static asb_fb_thr_t g_fb_t[ASB_FB_MAX_T];
static int  g_fb_nt = 0;
static long long g_fb_armed_seen = -1;    /* the lift (its armed time) this boost belongs to */
static int  g_fb_kind = 0;                /* 0 none, 1 wake (SystemUI + launcher), 2 app */
static int  g_fb_tries = 0;
static int  g_fb_counted = 0;             /* this lift was counted (would / boosted) */
static char g_fb_last[40] = "-";
static char g_fb_arm_pkg[64];             /* the app in front when a cold-start lift was armed */
static int  g_fb_cold = 0;
/* RenderThread cache per pid */
static int  g_fb_rt_pid[3] = { 0, 0, 0 }, g_fb_rt_tid[3] = { 0, 0, 0 };

static void asb_fb_load(void) {
    if (g_fb_loaded) return;
    g_fb_loaded = 1;
    asb_fb_store_t s;
    FILE *f = fopen(ASB_FB_FILE, "rb");
    if (f && fread(&s, sizeof(s), 1, f) == 1 && s.magic == ASB_FB_MAGIC && s.size == sizeof(s)) g_fb = s;
    else { memset(&g_fb, 0, sizeof(g_fb)); g_fb.magic = ASB_FB_MAGIC; g_fb.size = sizeof(g_fb); }
    if (f) fclose(f);
}

static void asb_fb_save(long wall, int force) {
    if (!g_fb_loaded || !g_fb_dirty) return;
    if (!force && g_fb_saved_ts && wall - g_fb_saved_ts < 3600 && wall >= g_fb_saved_ts) return;
    char tmp[200];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_FB_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return;
    int ok = fwrite(&g_fb, sizeof(g_fb), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (ok && rename(tmp, ASB_FB_FILE) == 0) { g_fb_dirty = 0; g_fb_saved_ts = wall; }
    else remove(tmp);
}

/* Once: a no-op write of the governor thread's own clamp says whether the kernel has it. */
static int asb_fb_probe(void) {
    if (g_fb_supported >= 0) return g_fb_supported;
    int self = g_fb_selftid ? g_fb_selftid() : (int)syscall(SYS_gettid);
    asb_fb_attr_t a;
    errno = 0;
    if (g_fb_getattr(self, &a) != 0 || a.size < 56u) {
        g_fb_probe_errno = errno ? errno : EINVAL;
        g_fb_supported = 0;
        return 0;
    }
    errno = 0;
    if (g_fb_setmin(self, a.sched_util_min) != 0) {
        g_fb_probe_errno = errno ? errno : EINVAL;
        g_fb_supported = 0;
        return 0;
    }
    g_fb_supported = 1;
    return 1;
}

/* The RenderThread of a process: the first task whose comm is exactly "RenderThread". */
static int asb_fb_render_tid(int pid, int slot) {
    if (slot >= 0 && slot < 3 && g_fb_rt_pid[slot] == pid && g_fb_rt_tid[slot] > 0) {
        char p[96], b[32];
        snprintf(p, sizeof(p), ASB_PS_PROC "/%d/task/%d/comm", pid, g_fb_rt_tid[slot]);
        if (asb_ps_read(p, b, sizeof(b)) > 0 && strncmp(b, "RenderThread", 12) == 0) return g_fb_rt_tid[slot];
    }
    char dir[64];
    snprintf(dir, sizeof(dir), ASB_PS_PROC "/%d/task", pid);
    DIR *d = opendir(dir);
    if (!d) return 0;
    int tid = 0;
    struct dirent *e;
    while (!tid && (e = readdir(d)) != NULL) {
        if (e->d_name[0] < '0' || e->d_name[0] > '9') continue;
        char p[128], b[32];
        snprintf(p, sizeof(p), "%s/%.16s/comm", dir, e->d_name);
        if (asb_ps_read(p, b, sizeof(b)) > 0 && strncmp(b, "RenderThread", 12) == 0 &&
            (b[12] == 0 || b[12] == '\n')) tid = atoi(e->d_name);
    }
    closedir(d);
    if (slot >= 0 && slot < 3) { g_fb_rt_pid[slot] = pid; g_fb_rt_tid[slot] = tid; }
    return tid;
}

/* The app's main process among the top-app pids. */
static int asb_fb_app_pid(const char *pkg) {
    if (!pkg || !*pkg) return 0;
    char pids[2048];
    int n = asb_ps_read(ASB_FB_TOPAPP_A, pids, sizeof(pids));
    if (n <= 0) n = asb_ps_read(ASB_FB_TOPAPP_B, pids, sizeof(pids));
    if (n <= 0) return 0;
    char *cur = pids;
    while (*cur) {
        char *end = NULL;
        long pid = strtol(cur, &end, 10);
        if (end == cur) { cur++; continue; }
        cur = end;
        if (pid > 1 && asb_ps_is((int)pid, pkg)) return (int)pid;
    }
    return 0;
}

/* Boost one thread (or, in report mode, only see that it could be). 1 boosted / could be. */
static int asb_fb_take(int pid, int tid, uint32_t want, int act) {
    if (tid <= 0 || g_fb_nt >= ASB_FB_MAX_T) return 0;
    for (int i = 0; i < g_fb_nt; i++) if (g_fb_t[i].tid == tid) return 0;
    asb_fb_attr_t a;
    if (g_fb_getattr(tid, &a) != 0) return 0;
    if (a.sched_util_min >= want) return 0;              /* someone gave it as much or more */
    if (!g_fb_perm_checked) {
        /* once per run: may this governor set another process's clamp at all (SELinux)? A
         * write of the value the thread already has changes nothing. */
        g_fb_perm_checked = 1;
        errno = 0;
        if (g_fb_setmin(tid, a.sched_util_min) != 0 && errno != ESRCH) {
            g_fb_probe_errno = errno ? errno : EPERM;
            g_fb_supported = 0;
            return 0;
        }
    }
    if (!act) return 1;
    errno = 0;
    if (g_fb_setmin(tid, want) != 0) {
        if (errno != ESRCH) g_fb.failures++;
        g_fb_dirty = 1;
        return 0;
    }
    asb_fb_attr_t c;
    memset(&c, 0, sizeof(c));
    int rb = g_fb_getattr(tid, &c);
    if (rb != 0 || c.sched_util_min != want) {   /* read-after-write */
        g_fb.failures++;
        g_fb_dirty = 1;
        if (rb != 0) g_fb_setmin(tid, a.sched_util_min);   /* unverifiable: give the old value back */
        return 0;
    }
    g_fb_t[g_fb_nt].pid = pid; g_fb_t[g_fb_nt].tid = tid;
    g_fb_t[g_fb_nt].prev = a.sched_util_min; g_fb_t[g_fb_nt].ours = want;
    g_fb_nt++;
    g_fb.boosts++;
    g_fb_dirty = 1;
    return 1;
}

/* Every boost back to what it was, where it still holds ours. */
static void asb_fb_restore_all(const char *why) {
    for (int i = 0; i < g_fb_nt; i++) {
        asb_fb_thr_t *t = &g_fb_t[i];
        asb_fb_attr_t a;
        if (g_fb_getattr(t->tid, &a) != 0) { g_fb.gone++; continue; }
        if (a.sched_util_min != t->ours) { g_fb.yielded++; continue; }
        if (g_fb_setmin(t->tid, t->prev) == 0) g_fb.restores++;
        else if (errno == ESRCH) g_fb.gone++;
        else g_fb.failures++;
    }
    if (g_fb_nt) { g_fb_dirty = 1; snprintf(g_fb_last, sizeof(g_fb_last), "%s", why ? why : "-"); }
    g_fb_nt = 0;
}

static int asb_fb_auto(void) { return g_fb.auto_since != 0; }

static const char *asb_fb_mode(int cfg_val) {
    if (cfg_val <= 0) return "off";
    if (g_fb_supported == 0) return "unsupported";
    return asb_fb_auto() ? "auto" : "report";
}

static uint32_t asb_fb_day(long wall) {
    time_t t = (time_t)wall;
    struct tm tm;
    if (!localtime_r(&t, &tm)) return 0;
    return (uint32_t)((tm.tm_year + 1900) * 1000 + tm.tm_yday);
}

/* Once per governor tick, after the lift was decided.
 *  lift_on:   the lift window is in force; armed_ms: when it was armed (identifies the lift);
 *  why:       its reason ("screen on", "glance", "first touch", "lock key", "app switch", "cold start", ...);
 *  smart:     Smart is the profile; vetoed: a thermal cap / veto / cooldown;
 *  cfg_val:   smart_frame_boost; front_pkg: the app in front (NULL none). */
static void asb_fb_tick(int lift_on, long long armed_ms, const char *why, int smart, int vetoed,
                        int cfg_val, const char *front_pkg, long wall) {
    asb_fb_load();
    if (cfg_val > 1024) cfg_val = 1024;
    int allowed = smart && !vetoed && cfg_val > 0;
    if (!lift_on || !allowed) {
        if (g_fb_nt) asb_fb_restore_all(!lift_on ? "window_end" : !smart ? "profile" : vetoed ? "thermal" : "off");
        g_fb_armed_seen = -1; g_fb_kind = 0; g_fb_tries = 0; g_fb_counted = 0;
        asb_fb_save(wall, 0);
        return;
    }
    if (armed_ms != g_fb_armed_seen) {
        /* a new lift: the old one's threads go back first */
        if (g_fb_nt) asb_fb_restore_all("next_lift");
        g_fb_armed_seen = armed_ms;
        g_fb_tries = 0; g_fb_counted = 0;
        g_fb_kind = 0;
        if (why && (!strcmp(why, "screen on") || !strcmp(why, "glance") || !strcmp(why, "first touch") ||
                    !strcmp(why, "lock key"))) g_fb_kind = 1;
        else if (why && (!strcmp(why, "app switch") || !strcmp(why, "cold start"))) g_fb_kind = 2;
        /* A cold start is armed when zygote forks, before the new app is the one in front:
         * the app in front then is still the old one, and it is not the one to boost. */
        g_fb_cold = why && !strcmp(why, "cold start");
        snprintf(g_fb_arm_pkg, sizeof(g_fb_arm_pkg), "%s", front_pkg ? front_pkg : "");
    }
    if (!g_fb_kind || g_fb_counted || g_fb_tries >= ASB_FB_RESOLVE_TRIES) return;
    if (!asb_fb_probe()) return;
    g_fb_tries++;
    int act = asb_fb_auto();
    uint32_t want = (uint32_t)cfg_val;
    int got = 0;
    if (g_fb_kind == 1) {
        int su = asb_ps_pid("com.android.systemui", wall);
        if (su > 0) { got += asb_fb_take(su, su, want, act); got += asb_fb_take(su, asb_fb_render_tid(su, 0), want, act); }
        const char *ln = NULL;
        int la = asb_ps_launcher(wall, &ln);
        if (la > 0) { got += asb_fb_take(la, la, want, act); got += asb_fb_take(la, asb_fb_render_tid(la, 1), want, act); }
    } else {
        /* the app in front - after a cold start the new process may need a tick to show up */
        if (!front_pkg || !*front_pkg || !strcmp(front_pkg, "com.android.systemui")) { g_fb_tries--; return; }
        if (g_fb_cold && g_fb_arm_pkg[0] && !strcmp(front_pkg, g_fb_arm_pkg)) { g_fb_tries--; return; }
        if (g_fb_skip_app && g_fb_skip_app(front_pkg)) { g_fb_counted = 1; return; }
        int ap = asb_fb_app_pid(front_pkg);
        if (ap > 0) { got += asb_fb_take(ap, ap, want, act); got += asb_fb_take(ap, asb_fb_render_tid(ap, 2), want, act); }
    }
    if (!got) return;
    g_fb_counted = 1;
    if (!act) {
        /* report only: count the lift, and the days it happened on */
        g_fb.would++;
        uint32_t d = asb_fb_day(wall);
        if (d != g_fb.last_day) { g_fb.last_day = d; g_fb.days++; g_fb.would_today = 0; }
        g_fb.would_today++;
        if (g_fb.days >= ASB_FB_REPORT_DAYS && g_fb.would >= ASB_FB_REPORT_MIN) g_fb.auto_since = (uint32_t)wall;
        g_fb_dirty = 1;
    }
    asb_fb_save(wall, 0);
}

/* Governor exit: everything back, the counts saved. */
static void asb_fb_shutdown(long wall) {
    if (g_fb_nt) asb_fb_restore_all("exit");
    asb_fb_save(wall, 1);
}

static void asb_fb_state(FILE *f, int cfg_val) {
    fprintf(f, "frame_boost_mode=%s\nframe_boost_value=%d\nframe_boost_supported=%d\nframe_boost_probe_errno=%d\n"
               "frame_boost_days=%u\nframe_boost_would=%u\nframe_boost_boosts=%u\nframe_boost_restores=%u\n"
               "frame_boost_yielded=%u\nframe_boost_failures=%u\nframe_boost_gone=%u\nframe_boost_now=%d\n"
               "frame_boost_last_restore=%s\nframe_boost_auto_since=%u\n",
            asb_fb_mode(cfg_val), cfg_val, g_fb_supported, g_fb_probe_errno, g_fb.days, g_fb.would, g_fb.boosts,
            g_fb.restores, g_fb.yielded, g_fb.failures, g_fb.gone, g_fb_nt, g_fb_last, g_fb.auto_since);
}

#endif
