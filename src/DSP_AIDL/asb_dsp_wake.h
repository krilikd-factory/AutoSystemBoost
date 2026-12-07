/* ASB DSP attacher: how the daemon waits (DSP plan D3) and when it backs off (D6).
 *
 * WHY THIS EXISTS
 * The attacher used to wait with plain sleep(): 2 s while no effect was held, 30 s once one
 * was, 60 s with the DSP off or the route not selected, 300 s after repeated failures. Only
 * SIGUSR1 from the module scripts cut a sleep short, and only when the signal happened to
 * land on the main thread (a process-directed signal may be delivered to any thread, and the
 * binder thread pool is running). Everything the audio service itself knew - an output
 * opened or closed, a route changed, audioserver died - reached the daemon at the next timed
 * look, up to 30 s later.
 *
 * Now every wait is poll() on a self-pipe with THE SAME timeouts. Three things write a byte
 * into the pipe:
 *   ASB_WAKE_SIGNAL  the SIGUSR1 handler (settings change, route change, stream opening);
 *   ASB_WAKE_EVENT   the audio policy's port / patch list callback (outputs opened or
 *                    closed, routes changed) - registered at run time, see the attacher;
 *   ASB_WAKE_DEATH   audioserver died (libaudioclient's error callback, or the policy
 *                    client's onServiceDied).
 * The wait returns at the first of: a byte in the pipe, or the timeout. With no pipe (it
 * could not be created) it is the old sleep(), signal included - nothing else changes.
 *
 * BATTERY
 * No timer is added and none is shortened: the timeouts are the ones the daemon always had,
 * and they run on CLOCK_MONOTONIC (poll, nanosleep), which stops while the phone is suspended,
 * so the daemon never wakes the SoC by itself. The new wake-ups come only from the audio
 * service changing its outputs or routes, which happens when something starts or stops
 * playing, a headset comes or goes, or a call begins - the phone is awake for those anyway.
 * While nothing plays nothing changes there, so nothing arrives. A burst (a stream start
 * sends a port update and a patch update within milliseconds) is folded into one wake-up
 * (ASB_WAKE_SETTLE_MS), and event wake-ups are kept ASB_WAKE_SPACING_MS apart, so even a
 * storm of updates costs at most two passes of the loop a second - each a few property reads.
 *
 * Pure POSIX and C99, so the host tests compile it as it is.
 */
#ifndef ASB_DSP_WAKE_H
#define ASB_DSP_WAKE_H

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <time.h>
#include <unistd.h>

#define ASB_WAKE_SIGNAL 1
#define ASB_WAKE_EVENT  2
#define ASB_WAKE_DEATH  4

/* A stream start sends its port and patch updates within a few milliseconds; 150 ms folds
 * them into one pass and is still far inside the 1 s budget for "effect after the event". */
#define ASB_WAKE_SETTLE_MS  150
/* At most one event-driven pass per 500 ms, however many updates arrive. */
#define ASB_WAKE_SPACING_MS 500
/* D6: back off only after this long of failures in a row (was: after ten attempts, which at
 * the 2 s pace took about 20 s - right after boot, before the audio HAL was ready, that was
 * enough to send the daemon into the 5-minute sleep). */
#ifndef ASB_BACKOFF_AFTER_MS     /* the host test shortens it */
#define ASB_BACKOFF_AFTER_MS 120000
#endif

static int asb_wake_fd[2] = { -1, -1 };
static long long asb_wake_last_ms = -1000000;   /* when the last event-driven wait ended */

static inline long long asb_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + ts.tv_nsec / 1000000L;
}

/* 1 = the pipe is there (also when it already was), 0 = no pipe, the old sleep() is used. */
static inline int asb_wake_open(void) {
    int p[2], i;
    if (asb_wake_fd[0] >= 0) return 1;
    if (pipe(p) != 0) return 0;
    for (i = 0; i < 2; i++) {
        int fl = fcntl(p[i], F_GETFL);
        if (fl < 0 || fcntl(p[i], F_SETFL, fl | O_NONBLOCK) != 0 ||
            fcntl(p[i], F_SETFD, FD_CLOEXEC) != 0) {
            close(p[0]); close(p[1]);
            return 0;
        }
    }
    asb_wake_fd[0] = p[0];
    asb_wake_fd[1] = p[1];
    return 1;
}

static inline int asb_wake_ready(void) { return asb_wake_fd[0] >= 0; }

/* Async-signal-safe (write() only, errno kept): called from the SIGUSR1 handler and from the
 * binder threads that deliver the audio callbacks. A full pipe means a wake-up is already
 * pending, so a refused write loses nothing. */
static inline void asb_wake_post(int kind) {
    int fd = asb_wake_fd[1];
    int e = errno;
    unsigned char b = (unsigned char)kind;
    ssize_t r;
    if (fd < 0) return;
    r = write(fd, &b, 1);
    (void)r;
    errno = e;
}

static inline int asb_wake_drain(void) {
    unsigned char b[64];
    int got = 0;
    ssize_t n, i;
    if (asb_wake_fd[0] < 0) return 0;
    while ((n = read(asb_wake_fd[0], b, sizeof(b))) > 0)
        for (i = 0; i < n; i++) got |= b[i];
    return got;
}

/* nanosleep (CLOCK_MONOTONIC); a signal cuts it short, which is what a settings change wants. */
static inline void asb_wake_nap(long long ms) {
    struct timespec t;
    if (ms <= 0) return;
    t.tv_sec = (time_t)(ms / 1000);
    t.tv_nsec = (long)((ms % 1000) * 1000000L);
    nanosleep(&t, NULL);
}

/* Wait up to timeout_ms. Returns the kinds that woke it (ASB_WAKE_*), 0 on timeout. */
static inline int asb_wake_wait(int timeout_ms) {
    long long end, now, left, hold, gap;
    int got;
    if (asb_wake_fd[0] < 0) {
        /* No pipe: exactly the old behaviour, a sleep that SIGUSR1 cuts short. */
        unsigned s = (unsigned)(timeout_ms / 1000);
        sleep(s ? s : 1);
        return 0;
    }
    end = asb_now_ms() + timeout_ms;
    for (;;) {
        struct pollfd pf;
        int r;
        left = end - asb_now_ms();
        if (left < 0) left = 0;
        pf.fd = asb_wake_fd[0];
        pf.events = POLLIN;
        pf.revents = 0;
        r = poll(&pf, 1, (int)left);
        if (r < 0) {
            /* EINTR: the SIGUSR1 handler has written its byte - poll again and see it. */
            if (errno == EINTR) continue;
            asb_wake_nap(left);     /* never spin on a broken poll */
            return 0;
        }
        if (r == 0) return 0;
        got = asb_wake_drain();
        if (got == 0) continue;
        if (got & ASB_WAKE_SIGNAL) return got | asb_wake_drain();
        /* An audio event: let the burst settle and keep event passes spaced. */
        now = asb_now_ms();
        hold = ASB_WAKE_SETTLE_MS;
        gap = asb_wake_last_ms + ASB_WAKE_SPACING_MS - now;
        if (gap > hold) hold = gap;
        if (hold > end - now) hold = end - now;
        asb_wake_nap(hold);
        got |= asb_wake_drain();
        asb_wake_last_ms = asb_now_ms();
        return got;
    }
}

/* D6: failures in a row, by time. asb_backoff_fail() is called after each failed attempt and
 * says whether they have now lasted ASB_BACKOFF_AFTER_MS; asb_backoff_clear() starts over (a
 * success, a settings change, or a wake-up that ends the back-off sleep). */
struct asb_backoff {
    int streak;
    long long since;
    int told;       /* the caller has logged this back-off (once per streak) */
};

static inline int asb_backoff_fail(struct asb_backoff *b, long long now) {
    if (!b->streak) { b->streak = 1; b->since = now; }
    return now - b->since >= ASB_BACKOFF_AFTER_MS;
}

static inline void asb_backoff_clear(struct asb_backoff *b) { b->streak = 0; b->since = 0; b->told = 0; }

#endif /* ASB_DSP_WAKE_H */
