/* The touch panel, waited on without a process per look (runtime/asb_ltpo_touch.sh).
 *
 * The LTPO touch controller waited with `getevent -qc 1`: a continuous scroll started two of
 * them a second, and on three phones the controller was the dearest ASB script of all, 43-61 s
 * of CPU an hour against 3-9 s for the governor itself. This is the same wait in one process:
 *
 *   asb --touch-wait quiet <device> <seconds> <stop file> [<watch file>]
 *       ends once the panel has been silent for <seconds>; a gesture of any length is one call
 *   asb --touch-wait event <device> <seconds, 0 = no limit> <stop file> [<watch file>]
 *       ends at the first touch, or after <seconds> without one
 *   asb --touch-wait probe        prints touchwait1 (this build has the command)
 *   asb --touch-wait serve <device> <stop file> <watch file> <state file>
 *       the same waits, one after another, asked for on stdin: "quiet <seconds>" or
 *       "event <seconds>" a line, answered with the exit status below on a line of its own.
 *       An answer 1 carries h when the governor's state file says camera_hold=1 or
 *       state=GAMING, and c when it says camera_stream=1, so the controller starts no grep to
 *       ask. One process then lasts as long as the controller: a tap and the pause after it
 *       used to start three of these and two greps. Ends when stdin closes.
 *   asb --touch-wait probe-serve  prints touchserve1 (this build has serve)
 *
 * Exit status: 0 a touch (or the watch file changed: look at it again), 1 quiet / time over,
 * 2 the device failed, 3 the stop file is there. It only reads the device, never grabs it, and
 * while a finger moves it looks twice a second; between touches it sleeps in poll(). */
#ifndef ASB_TOUCHWAIT_H
#define ASB_TOUCHWAIT_H

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define ASB_TW_LOOK_MS 500

static long long asb_tw_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
static long long asb_tw_sig(const char *p) {
    struct stat st;
    if (!p || !*p || stat(p, &st) != 0) return 0;
    return (long long)st.st_mtim.tv_sec * 1000000007LL + st.st_mtim.tv_nsec + st.st_size + (long long)st.st_ino * 31;
}
/* Everything waiting on the device: 1 something was there, 0 nothing, -1 the device is gone. */
static int asb_tw_drain(int fd) {
    char b[2048];
    int any = 0;
    for (;;) {
        ssize_t n = read(fd, b, sizeof(b));
        if (n > 0) { any = 1; continue; }
        if (n == 0) return -1;
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) return any;
        return -1;
    }
}
/* ctl: a descriptor whose other end closing ends the wait as well, -1 without one. */
static int asb_tw_wait(int fd, int ctl, int quiet, long secs, const char *stop, const char *watch) {
    long long sig = asb_tw_sig(watch), last = asb_tw_ms();
    int rc = 2;
    for (;;) {
        if (stop && *stop && access(stop, F_OK) == 0) { rc = 3; break; }
        if (watch && *watch && asb_tw_sig(watch) != sig) { rc = 0; break; }
        long long left = -1;
        if (secs > 0) {
            left = last + (long long)secs * 1000 - asb_tw_ms();
            if (left <= 0) { rc = 1; break; }
        }
        struct pollfd p[2] = { { fd, POLLIN, 0 }, { ctl, 0, 0 } };
        int r = poll(p, 2, left < 0 ? -1 : (int)(left > 60000 ? 60000 : left));
        if (r < 0) { if (errno == EINTR) continue; break; }
        if (r == 0) continue;
        if (p[1].revents) { rc = 3; break; }
        if (!(p[0].revents & POLLIN)) break;
        int d = asb_tw_drain(fd);
        if (d < 0) break;
        if (!d) continue;
        last = asb_tw_ms();
        if (!quiet) { rc = 0; break; }
        /* a finger on the glass reports up to 240 times a second: look again in half a second,
         * and count the silence from the last report seen */
        struct timespec nap = { ASB_TW_LOOK_MS / 1000, (ASB_TW_LOOK_MS % 1000) * 1000000L };
        nanosleep(&nap, NULL);
        d = asb_tw_drain(fd);
        if (d < 0) break;
        if (d) last = asb_tw_ms();
    }
    return rc;
}
static int asb_tw_run(int quiet, const char *dev, long secs, const char *stop, const char *watch) {
    int fd = open(dev, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return 2;
    int rc = asb_tw_wait(fd, -1, quiet, secs, stop, watch);
    close(fd);
    return rc;
}
/* What the governor's state file says about content that moves without a touch. */
static void asb_tw_holds(const char *state, int *hold, int *cam) {
    char l[256];
    *hold = *cam = 0;
    FILE *f = fopen(state, "r");
    if (!f) return;
    while (fgets(l, sizeof(l), f)) {
        l[strcspn(l, "\r\n")] = 0;
        if (!strcmp(l, "camera_hold=1") || !strcmp(l, "state=GAMING")) *hold = 1;
        else if (!strcmp(l, "camera_stream=1")) *cam = 1;
    }
    fclose(f);
}
static int asb_tw_serve(const char *dev, const char *stop, const char *watch, const char *state) {
    char l[64], how[8];
    long secs;
    int fd = open(dev, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    while (fgets(l, sizeof(l), stdin)) {
        int rc = 2, hold = 0, cam = 0, ok = sscanf(l, "%7s %ld", how, &secs) == 2 && secs >= 0 && secs <= 3600;
        int quiet = ok && !strcmp(how, "quiet");
        /* the watch file counts inside a gesture only, as asb_ltpo_touch.sh explains */
        if (fd >= 0 && ok && (quiet ? secs >= 1 : !strcmp(how, "event")))
            rc = asb_tw_wait(fd, STDIN_FILENO, quiet, secs, stop, quiet ? watch : NULL);
        if (rc == 1) asb_tw_holds(state, &hold, &cam);
        if (printf("%d%s%s\n", rc, hold ? "h" : "", cam ? "c" : "") < 0 || fflush(stdout) != 0) break;
    }
    if (fd >= 0) close(fd);
    return 0;
}
static int asb_touchwait_cli(int argc, char **argv) {
    if (argc >= 1 && !strcmp(argv[0], "probe")) { puts("touchwait1"); return 0; }
    if (argc >= 1 && !strcmp(argv[0], "probe-serve")) { puts("touchserve1"); return 0; }
    if (argc >= 5 && !strcmp(argv[0], "serve")) return asb_tw_serve(argv[1], argv[2], argv[3], argv[4]);
    if (argc < 4 || (strcmp(argv[0], "quiet") && strcmp(argv[0], "event"))) return 2;
    int quiet = !strcmp(argv[0], "quiet");
    long secs = strtol(argv[2], NULL, 10);
    if (secs < (quiet ? 1 : 0) || secs > 3600) return 2;
    return asb_tw_run(quiet, argv[1], secs, argv[3], argc > 4 ? argv[4] : NULL);
}
#endif
