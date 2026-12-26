#pragma once

#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <limits.h>
#include <dirent.h>
#include <ctype.h>
#include <string.h>
#include <sys/stat.h>
#include "asb_fsm.h"
#include "asb_config.h"

extern asb_runtime_config_t g_asb_cfg;
#include <string.h>
#include "asb_fsm.h"

static inline int sysfs_write_int(const char *path, int val) {
    char buf[24];
    int len = snprintf(buf, sizeof(buf), "%d\n", val);
    int fd  = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    int r = (int)write(fd, buf, (size_t)len);
    close(fd);
    return (r == len) ? 0 : -1;
}

static inline int sysfs_write_long(const char *path, long val) {
    char buf[32];
    int len = snprintf(buf, sizeof(buf), "%ld\n", val);
    int fd  = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    int r = (int)write(fd, buf, (size_t)len);
    close(fd);
    return (r == len) ? 0 : -1;
}

static inline int sysfs_write_str(const char *path, const char *val) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t w = write(fd, val, strlen(val));
    close(fd);
    return (w > 0) ? 0 : -1;
}

/*
 * Readback-aware write health. A node that rejects a request or reports a
 * different applied value is not silently cached as success. It receives a
 * short exponential capability backoff so an unsupported vendor node cannot
 * generate a write/fork/log storm every governor tick. State is exported by
 * writer_write_health_dump() for the existing diagnostics/logkit contract.
 */
typedef enum {
    ASB_WRITE_CPU_MAX0 = 0,
    ASB_WRITE_CPU_MAX1,
    ASB_WRITE_CPU_MAX2,
    ASB_WRITE_CPU_MIN0,
    ASB_WRITE_CPU_MIN1,
    ASB_WRITE_CPU_MIN2,
    ASB_WRITE_WALT_RAVG,
    ASB_WRITE_WALT_IDLE,
    ASB_WRITE_UCL_TOP,
    ASB_WRITE_UCL_BG,
    ASB_WRITE_UCL_SYBG,
    ASB_WRITE_NODE_COUNT
} asb_write_node_t;

typedef struct {
    unsigned long attempts;
    unsigned long applied;
    unsigned long failures;
    unsigned long consecutive_failures;
    /* Consecutive times the kernel reported a floor above what we asked for. Three in a
     * row means it is vendor policy, not a transient clamp - see the backoff below. */
    unsigned long floor_holds;
    /* Consecutive times this node was found changed by someone else and rewritten.
     * A node that keeps coming back is owned elsewhere - see the drift backoff. */
    unsigned long drift_rewrites;
    unsigned long skipped_backoff;
    /* Changed requests sent through a vendor-hold back-off (fix133). */
    unsigned long hold_bypass;
    /* The same foreign value read back repeatedly after our own write landed: someone
     * else's standing policy on this node, not a transient. See the uclamp holddown. */
    int           foreign_val;
    unsigned long foreign_runs;
    time_t retry_at;
    int requested;
    int observed;
    char status[32];
    char path[96];
} asb_write_health_t;

/* Overhead attribution, defined here because this is where writes happen and this header
   is included before anything that reports them. Attempts, no-op confirmations, physical
   write calls and reads are separate: an already-set request returns before sysfs_write_int
   and must never be reported as physical I/O. */
/* JSON publish accounting - stage 1 of the lightening plan asks for it by name.
 *
 * Three files now skip identical content: state, conflicts and learner. Skipped counts the
 * publishes that did not happen, written counts those that did. Without both, the skip
 * logic is a claim - and the same claim was made about the probe cache, which turned out
 * to be sitting in a branch that never ran. */
/* One batch = one writer_apply_caps call that actually wrote something.
 *
 * g_stat_writes counts NODES, so a single decision that touches six sysfs files reads as
 * six writes. The audit asks for both: nodes give the I/O cost, batches give how often the
 * governor genuinely changed its mind. Six nodes in one batch and six batches of one node
 * cost the same in writes but mean completely different things. */
static unsigned long g_stat_write_batches    = 0;
static unsigned long g_stat_json_written     = 0;
static unsigned long g_stat_json_skipped     = 0;
static unsigned long g_stat_noop_ticks       = 0;
static unsigned long g_stat_write_attempts   = 0;
static unsigned long g_stat_already_set      = 0;
static unsigned long g_stat_writes           = 0;  /* actual sysfs_write_int calls */
static unsigned long g_stat_precheck_reads   = 0;
static unsigned long g_stat_readbacks        = 0;  /* confirmation reads after a write */
static int           g_writer_apply_had_physical = 0;
static unsigned long g_stat_transitions      = 0;
static unsigned long g_stat_vendor_overrides = 0;

static asb_write_health_t g_write_health[ASB_WRITE_NODE_COUNT];

/* Per-node write tally, for answering "what is doing 178 writes an hour".
 *
 * The health line counts attempts in total, which says the writer is busy but not with
 * what. An audit asked for a 40-60% cut in physical writes; without knowing the split
 * between CPU ceilings, uclamp tiers and WALT knobs, any cut would be a guess - and the
 * previous guess at this (a value-based churn filter) turned out to filter nothing.
 *
 * Indexed by asb_write_node_t, printed in the diag report. */
static unsigned g_write_tally[ASB_WRITE_NODE_COUNT];

/* Read accessor, so the governor does not reach into writer state directly. */
static unsigned writer_node_writes(asb_write_node_t n) {
    return (n >= 0 && n < ASB_WRITE_NODE_COUNT) ? g_write_tally[n] : 0u;
}

static const char *writer_write_node_name(asb_write_node_t node) {
    static const char *const names[ASB_WRITE_NODE_COUNT] = {
        "cpu_max0", "cpu_max1", "cpu_max2", "cpu_min0", "cpu_min1", "cpu_min2",
        "walt_ravg", "walt_idle", "uclamp_top", "uclamp_bg", "uclamp_sybg"
    };
    return (node >= 0 && node < ASB_WRITE_NODE_COUNT) ? names[node] : "unknown";
}

static void writer_write_event(const char *kind, asb_write_node_t node, const char *path,
                               int requested, int observed, time_t retry_at) {
    FILE *ef = fopen("/dev/.asb/write_errors", "a");
    if (!ef) return;
    fprintf(ef, "%s node=%s path=%s requested=%d observed=%d retry_at=%ld\n",
            kind, writer_write_node_name(node), path ? path : "(none)",
            requested, observed, (long)retry_at);
    fclose(ef);
}

static void writer_write_failure_event(asb_write_node_t node, const char *path,
                                       int requested, int observed, time_t retry_at) {
    writer_write_event("FAIL", node, path, requested, observed, retry_at);
}

static void writer_write_unsupported_event(asb_write_node_t node, const char *path,
                                           int requested, int observed, time_t retry_at) {
    /* Device capability, not a rejected write: keep the evidence without teaching the
     * diagnostic report to count a supported-on-other-kernels node as a real failure. */
    writer_write_event("UNSUPPORTED", node, path, requested, observed, retry_at);
}

static int writer_node_is_cpu(asb_write_node_t node) {
    return node >= ASB_WRITE_CPU_MAX0 && node <= ASB_WRITE_CPU_MIN2;
}

/* uclamp tier nodes report percent with decimals, or the word "max". */
static int writer_node_is_uclamp(asb_write_node_t n) {
    return n == ASB_WRITE_UCL_TOP ||
           n == ASB_WRITE_UCL_BG ||
           n == ASB_WRITE_UCL_SYBG;
}

/* Parse only exact whole percentages; never mistake "max" or a fractional value for 0. */
static int writer_parse_uclamp(const char *s, int *value) {
    const unsigned char *p = (const unsigned char *)s;
    int n = 0;
    if (!p || !value) return 0;
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    if (strncmp((const char *)p, "max", 3) == 0) {
        n = 100; p += 3;
    } else {
        if (*p < '0' || *p > '9') return 0;
        while (*p >= '0' && *p <= '9') {
            n = n * 10 + (*p++ - '0');
            if (n > 100) return 0;
        }
        if (*p == '.') {
            p++;
            if (*p < '0' || *p > '9') return 0;
            while (*p >= '0' && *p <= '9') if (*p++ != '0') return 0;
        }
    }
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    if (*p) return 0;
    *value = n;
    return 1;
}

static int writer_node_is_cpu_max(asb_write_node_t node) {
    return node >= ASB_WRITE_CPU_MAX0 && node <= ASB_WRITE_CPU_MAX2;
}

static int writer_write_int_confirmed(asb_write_node_t node, const char *path, int requested) {
    if (!path || !*path || node < 0 || node >= ASB_WRITE_NODE_COUNT) return -1;
    asb_write_health_t *h = &g_write_health[node];
    time_t now = time(NULL);
    if (h->retry_at > now) {
        /* A vendor hold defers the SAME request, not a new one (fix133).
         *
         * The holds below back a CPU node off for five minutes after three readbacks above
         * (or below) ASB's request. That is right for the request that was held: it stays in
         * the kernel's QoS set and takes effect when the vendor boost ends, so re-sending it
         * every tick buys nothing. But the back-off also swallowed every OTHER value for
         * those five minutes. A PLQ110 capture: MODERATE wanted the main ceiling at 1785600,
         * the node was still backed off from three holds of the light-idle 1555200 (the
         * boost read back 1785600), so desired 1785600 / requested 1555200 / live 1555200 -
         * 43 of 48 throttle samples were this, "ASB's own trim" at 35-40 C. On OP15 the
         * same window kept a MODERATE ceiling into deep idle. A changed request on a held
         * node is sent; a failing node (holddown, unsupported) still waits. */
        int _vendor_hold = writer_node_is_cpu(node) &&
                           (strcmp(h->status, "kernel_floor_higher") == 0 ||
                            strcmp(h->status, "ceiling_below_min") == 0);
        if (!_vendor_hold || requested == h->requested) {
            h->skipped_backoff++;
            return 1; /* deferred: not an applied write */
        }
        h->hold_bypass++;
        h->retry_at = 0;
    }
    /* Never rewrite the request to what the kernel last reported.
     *
     * An earlier change remembered "observed above requested" as a kernel floor and then
     * asked for that value itself. It was wrong on every CPU node. On a MAX node that
     * reading is a vendor boost raising the cap; on a MIN node it is the vendor's own
     * frequency QoS request - scaling_min_freq is the highest of all min requests, so a
     * touch or scene boost shows up there for a moment. Copying it into ASB's request
     * turned ASB into the thing holding the floor: when the vendor released its boost,
     * ASB's request kept the minimum up. A capture shows the prime pinned at 1747 MHz on
     * 81% of samples with min=max=1747200, while every rail asks for a prime minimum of
     * 883 MHz or less - the true minimum, 768 MHz, appeared on 1%.
     *
     * The deferred writes it was meant to save cost nothing: a held node simply backs off
     * (below) and ASB's low request stays in the QoS set, taking effect the moment the
     * vendor lets go. That is the correct behaviour, so the request is sent as asked. */
    h->attempts++;
    g_stat_write_attempts++;
    h->requested = requested;
    snprintf(h->path, sizeof(h->path), "%s", path);
    /* Skip the write when the node already holds the value.
     *
     * Every write is an open, a write and a close, and on a contended node it is also a
     * chance for the kernel or a vendor daemon to react to a change that is not a change.
     * A read costs one of those three, and most ticks ask for the same value they asked
     * for last time - the ladder only moves when the state moves.
     *
     * Counted as applied because the device IS in the requested state, which is what the
     * caller asked about. Reporting it as a skip would make the health line look like
     * something was refused.
     */
    int pre = INT_MIN;
    g_stat_precheck_reads++;
    if (writer_node_is_uclamp(node)) {
        char buf[32] = {0};
        int parsed;
        if (sysfs_read_str(path, buf, sizeof(buf)) > 0 &&
            writer_parse_uclamp(buf, &parsed)) pre = parsed;
    } else {
        pre = sysfs_read_int(path, INT_MIN);
    }
    if (pre != INT_MIN && pre == requested) {
        g_stat_already_set++;
        h->observed = pre;
        h->applied++;
        h->consecutive_failures = 0;
        h->floor_holds = 0;
        h->drift_rewrites = 0;
        h->foreign_runs = 0;
        h->retry_at = 0;
        snprintf(h->status, sizeof(h->status), "%s", "already_set");
        return 0;
    }

    if (node >= 0 && node < ASB_WRITE_NODE_COUNT) g_write_tally[node]++;
    g_stat_writes++;
    g_writer_apply_had_physical = 1;
    int rc = sysfs_write_int(path, requested);
    int observed = INT_MIN;
    /* A uclamp node is confirmed further down by its own percent read. An integer read
     * here cannot decide anything for it ("max" does not parse, "85.00" only by luck), so
     * it would be a second open/read/close per write and a readback counted twice. */
    if (rc == 0 && !writer_node_is_uclamp(node)) {
        g_stat_readbacks++;
        observed = sysfs_read_int(path, INT_MIN);
    }
    h->observed = observed;
    if (rc == 0 && !writer_node_is_uclamp(node) && observed == requested) {
        h->applied++;
        h->consecutive_failures = 0;
        /* "Three CONSECUTIVE holds" (below) - a clean write ends the run. Only the
         * already-set path reset it, so after one hold every later hold, however far
         * apart, started the five-minute back-off at once (fix133). */
        h->floor_holds = 0;
        h->retry_at = 0;
        snprintf(h->status, sizeof(h->status), "%s", "applied");
        return 0;
    }
    /* uclamp nodes answer in percent-with-decimals, or with the word "max".
     *
     * cgroup reports cpu.uclamp.max as "85.00", and as the literal string "max" when the
     * tier is unconstrained. sysfs_read_int truncates the first to 85 - which matches - but
     * cannot parse the second at all, so an unconstrained tier reads back as garbage and
     * every write to it is recorded as a failure.
     *
     * A device capture shows the consequence: writer health attempts=39 applied=21
     * failures=18 backoff_skips=15, with all four uclamp tiers sitting at ROM stock. The
     * writes were not refused by the kernel - they were judged failed by the confirmation
     * step, the node was backed off, and the tiers were never brought under ASB control.
     * That is an hour of the app on screen having no scheduler ceiling while background
     * work had none either.
     *
     * Confirmed by reading the complete textual percentage, including its fractional part.
     */
    if (rc == 0 && writer_node_is_uclamp(node)) {
        char _uc_buf[32] = {0};
        /* sysfs_read_str returns the LENGTH read, not a status code - it is > 0 on
         * success and -1 on failure. Comparing it to 0 meant this branch only ran for an
         * empty file, so the percent-format confirmation never executed and every uclamp
         * write still counted as a failure. The device kept reporting 0.00 with
         * writer health failures=8, which is what sent me looking here a second time. */
        g_stat_readbacks++;
        int _uc_seen;
        if (sysfs_read_str(path, _uc_buf, sizeof(_uc_buf)) > 0 &&
            writer_parse_uclamp(_uc_buf, &_uc_seen)) {
            h->observed = _uc_seen;
            if (_uc_seen == requested) {
                h->applied++;
                h->consecutive_failures = 0;
                h->floor_holds = 0;
                h->foreign_runs = 0;
                h->retry_at = 0;
                snprintf(h->status, sizeof(h->status), "%s", "applied");
                return 0;
            }
        } else {
            h->observed = INT_MIN;
        }
        /* The failure and unsupported events below report the local value: give them
         * the percentage that was actually read, not an unset placeholder. */
        observed = h->observed;
    }

    /* A smaller live CPU maximum still satisfies ASB's request: a ceiling is an
     * upper bound, and a vendor PowerHAL/thermal owner that holds a stricter bound
     * is already doing the energy/heat-safe thing. Treat it as cooperative success
     * instead of reopening a write fight every state transition. The caller keeps
     * watching for a later vendor raise above the requested ceiling. CPU minimums
     * are deliberately excluded: a higher floor consumes power and must retain the
     * existing readback/retry diagnostics. */
    /* A floor the kernel refuses to lower is the kernel's decision, not a write error.
     *
     * scaling_min_freq is clamped by the driver's own minimum: ask for 384000 on a policy
     * whose QoS floor is 787200 and the node reads back 787200 no matter how often you
     * write it. The same applies to a ceiling a vendor thermal engine is holding above our
     * request during an episode.
     *
     * Counted as failures, three of these in a row put the node into holddown - so the one
     * knob the vendor happens to disagree about took the whole cluster's management with
     * it. A device capture shows 384000->787200 and 768000->1747200 repeating: the module
     * fighting a bound it cannot move, and losing the ability to set anything else while
     * it did.
     *
     * Recorded with its own status so it stays visible in the report: this is information
     * about the device, not about a defect, and the reader should be able to tell them
     * apart.
     */
    if (rc == 0 && writer_node_is_cpu(node) && observed > 0 && observed > requested) {
        h->applied++;
        h->consecutive_failures = 0;
        /* Back off once the vendor floor has held repeatedly.
         *
         * A floor above our request is not an error - the kernel is doing its job - and
         * retry_at stayed 0 so the next state change wrote again. On a phone where the
         * vendor pins cpu_min at 1440000 while the ladder asks for 384000, that is a write
         * per transition forever: 76 of them in one capture, none of which moved anything.
         *
         * Three consecutive holds is enough to call it policy rather than a transient
         * thermal clamp. After that the node is left alone for a while (five minutes, see
         * below) and then re-probed, so a vendor that lifts it is picked up without a restart.
         */
        /* No floor is remembered here, deliberately.
         *
         * A version once stored this observed value and clamped later requests up to it,
         * to cut the deferred writes this branch produces. It was removed: the value seen
         * here is usually the vendor's own transient QoS boost, and copying it into ASB's
         * request made ASB the thing holding the floor - the prime sat at 1747 MHz on 81% of
         * samples. Deferred writes cost nothing; the request is always sent as asked (see
         * the note at the top of writer_write_int_confirmed). Only the hold count and the
         * back-off below remain. */
        /* Five minutes, not an hour.
         *
         * An hour was chosen to end a write war, and it ends one - but it also hands the
         * cluster to whoever raised the floor for the rest of that hour. A capture shows
         * what that costs: policy0 min sat at 1785600 in three snapshots out of four,
         * against the 384000 this module asks for and the 384000 visible in the fourth.
         * The little cores never idled below 1.8 GHz while the screen was on.
         *
         * The vendor's floor here is usually transient - a touch or launch boost - not a
         * standing policy like the prime ceiling. Backing off for five minutes still stops
         * the per-tick fight (twelve attempts an hour at worst) while letting the module
         * take the floor back shortly after a boost ends, instead of at the top of the
         * next hour. */
        if (++h->floor_holds >= 3) h->retry_at = now + 300;
        else                       h->retry_at = 0;
        snprintf(h->status, sizeof(h->status), "%s", "kernel_floor_higher");
        return 0;
    }
    if (rc == 0 && writer_node_is_cpu_max(node) && observed > 0 && observed < requested) {
        h->applied++;
        h->consecutive_failures = 0;
        h->retry_at = 0;
        snprintf(h->status, sizeof(h->status), "%s", "vendor_stricter_ceiling");
        return 0;
    }
    /* A minimum the kernel clamped down to the ceiling is applied, not failed.
     *
     * scaling_min_freq cannot exceed scaling_max_freq; asked for more, the kernel writes
     * the ceiling. The writer re-reads the ceiling before writing the minimum, but the
     * ceiling it reads is often the one ASB itself wrote a moment earlier - the vendor
     * pulls it back down right after, and the minimum lands on the vendor's value. A
     * report then showed eight FAILs for cpu_min (want 2438400, live 1632000 / 1747200)
     * on a kernel doing exactly what it should.
     *
     * Same treatment as vendor_stricter_ceiling above, plus the floor_holds backoff so a
     * vendor that holds the ceiling for good is not re-asked on every transition. */
    if (rc == 0 && node >= ASB_WRITE_CPU_MIN0 && node < ASB_WRITE_CPU_MIN0 + 3 &&
        observed > 0 && observed < requested) {
        h->applied++;
        h->consecutive_failures = 0;
        /* Five minutes, matching the kernel_floor_higher branch above.
         *
         * Both branches describe the same situation from two sides - the kernel is not
         * taking our minimum because something else moved - and both were an hour. That
         * one got shortened when a capture showed the little cores pinned at 1.8 GHz for
         * want of a retry; this one was left at 3600 by oversight, so a transient vendor
         * ceiling still cost a full hour before the module tried again.
         *
         * Twelve attempts an hour at worst, against an hour of not asking at all. */
        if (++h->floor_holds >= 3) h->retry_at = now + 300;
        else                       h->retry_at = 0;
        snprintf(h->status, sizeof(h->status), "%s", "ceiling_below_min");
        return 0;
    }
    /* An unsupported node is not a failure - check before counting one.
     *
     * A WALT readback of INT_MIN is the sysfs reader's invalid sentinel: the node exists
     * but does not read back, which on this kernel means the tuning is simply absent.
     * Counting that as a write failure put a permanent FAIL in every report and dragged
     * the diagnostic pass ratio to 97% on a phone where nothing is wrong - and a report
     * that always shows one red line teaches people to ignore red lines.
     *
     * The status and the day-long backoff were already correct; only the counters ran
     * first. Fail closed for this daemon lifetime rather than waking every few minutes to
     * rewrite a node the kernel does not implement. */
    /* A node that does not exist is unsupported, whichever node it is.
     *
     * The check below recognises exactly one case: walt_ravg reading INT_MIN. Every other
     * absent node goes through the ordinary failure path - counted as a failure, retried
     * on the backoff schedule, and reported in writer health as if the kernel had refused
     * a legitimate write. It had not; the file simply is not there.
     *
     * The audit asks for this to generalise, and it is the same reasoning as the IPA gate:
     * a path that does not exist is a fact about the device, not an error to keep retrying
     * against. Checked once here rather than per node type, so a future node inherits it.
     */
    if (path && access(path, F_OK) != 0) {
        h->retry_at = now + 86400;
        snprintf(h->status, sizeof(h->status), "%s", "unsupported_absent");
        writer_write_unsupported_event(node, path, requested, observed, h->retry_at);
        return -1;
    }
    if (node == ASB_WRITE_WALT_RAVG && observed == INT_MIN) {
        h->retry_at = now + 86400;
        snprintf(h->status, sizeof(h->status), "%s", "unsupported_readback");
        writer_write_unsupported_event(node, path, requested, observed, h->retry_at);
        return -1;
    }

    h->failures++;
    h->consecutive_failures++;
    /* Three successful writes with a persistent zero uclamp readback describe a
     * capability-only node, not an applied policy. Stop retrying it for a day and
     * retain explicit unsupported evidence instead of a hot mismatch loop. */
    if (rc == 0 && writer_node_is_uclamp(node) && h->observed == 0 &&
        h->consecutive_failures >= 3) {
        h->retry_at = now + 86400;
        snprintf(h->status, sizeof(h->status), "%s", "unsupported_readback");
        writer_write_unsupported_event(node, path, requested, h->observed, h->retry_at);
        return -1;
    }
    /* If CPU policy repeatedly disagrees after a successful write, a vendor
     * PowerHAL/thermal owner is active. Back off for fifteen minutes instead
     * of entering a reassert fight that costs energy and can worsen heat. */
    if (writer_node_is_cpu(node) && rc == 0 && observed != INT_MIN && h->consecutive_failures >= 3) {
        /* Ninety seconds, not fifteen minutes.
         *
         * Avoiding a reassert fight with a vendor PowerHAL is right; 900 s is not. A diag
         * reads attempts=34 applied=23 failures=11 backoff_skips=25 - on a phone whose
         * vendor disagrees routinely, this holddown keeps the governor silent for most of
         * its life and every thermal decision is discarded before reaching sysfs. That is
         * why cap_owner reads vendor 92% / asb 0%.
         *
         * Fifteen minutes outlasts most thermal episodes, so by the time the node is
         * eligible again the situation is over. Ninety seconds still prevents a
         * tick-by-tick fight while letting the governor act within one heating episode. */
        h->retry_at = now + 90;
        snprintf(h->status, sizeof(h->status), "%s", "external_policy_holddown");
        writer_write_failure_event(node, path, requested, observed, h->retry_at);
        return -1;
    }
    /* A uclamp tier that keeps coming back with someone else's number is OWNED elsewhere.
     *
     * Field (19-20.12 captures): a CPH2769 shows uclamp_bg requested=32 observed=0 twice
     * 15 hours apart, a CPH2691 requested=27 observed=34 - ColorOS's own policy daemon
     * rewrites cpu.uclamp.max behind every write. The external_policy_holddown above only
     * covers CPU nodes, so a uclamp mismatch fell through to the transient backoff below:
     * 10/20/40/60 s forever, a retry a minute for the life of the session, each one also
     * poking the vendor daemon awake to write its value back. The CPH2691's governor cost
     * (asb_cost ~3700 ms/h against 1700-1900 on its siblings) is partly this fight.
     *
     * Three consecutive readbacks of the SAME foreign value after our write landed is a
     * standing policy, not a transient: back off half an hour, keep the FAIL evidence (it
     * now appears twice an hour, not sixty times), and re-probe after - a user who tames
     * the vendor daemon gets the tier back within the session. The persistent-zero
     * capability rule above still runs first and is stricter (a day). A readback that
     * KEEPS CHANGING is not a standing policy and stays on the transient schedule. */
    if (rc == 0 && writer_node_is_uclamp(node) && h->observed != INT_MIN) {
        if (h->observed == h->foreign_val) h->foreign_runs++;
        else { h->foreign_val = h->observed; h->foreign_runs = 1; }
        if (h->foreign_runs >= 3) {
            h->retry_at = now + 1800;
            snprintf(h->status, sizeof(h->status), "%s", "foreign_owner_holddown");
            writer_write_failure_event(node, path, requested, h->observed, h->retry_at);
            return -1;
        }
    }
    /* 60, 120, 240, then cap at five minutes for ordinary transient errors. */
    /* 10, 20, 40, capped at 60 s - not 60, 120, 240, capped at 300.
     *
     * Sized for a permanently unsupported node, where waiting costs nothing. But the
     * same path catches a node that merely lost one write, and a five-minute lockout
     * there discards sixty ticks of governor decisions. The capability backoff below
     * still handles genuinely dead nodes; this one only has to stop a hot loop. */
    unsigned long step = h->failures > 3 ? 60UL : (10UL << (h->failures - 1));
    if (step > 300UL) step = 300UL;
    h->retry_at = now + (time_t)step;
    snprintf(h->status, sizeof(h->status), "%s", (rc == 0) ? "readback_mismatch" : "write_failed");
    writer_write_failure_event(node, path, requested, observed, h->retry_at);
    return -1;
}

static void writer_write_health_dump(FILE *f) {
    if (!f) return;
    unsigned long attempts = 0, applied = 0, failures = 0, skipped = 0, bypass = 0;
    time_t next_retry = 0;
    for (int i = 0; i < ASB_WRITE_NODE_COUNT; i++) {
        attempts += g_write_health[i].attempts;
        applied += g_write_health[i].applied;
        failures += g_write_health[i].failures;
        skipped += g_write_health[i].skipped_backoff;
        bypass += g_write_health[i].hold_bypass;
        if (g_write_health[i].retry_at > next_retry) next_retry = g_write_health[i].retry_at;
    }
    fprintf(f, "writer_attempts=%lu\nwriter_applied=%lu\nwriter_failures=%lu\n"
               "writer_backoff_skips=%lu\nwriter_next_retry=%ld\nwriter_hold_bypass=%lu\n",
            attempts, applied, failures, skipped, (long)next_retry, bypass);
    for (int i = 0; i < ASB_WRITE_NODE_COUNT; i++) {
        asb_write_health_t *h = &g_write_health[i];
        if (!h->attempts && !h->failures && !h->skipped_backoff) continue;
        fprintf(f, "writer_node_%s=requested:%d,observed:%d,attempts:%lu,applied:%lu,failures:%lu,consecutive_failures:%lu,retry_at:%ld,status:%s\n",
                writer_write_node_name((asb_write_node_t)i), h->requested, h->observed,
                h->attempts, h->applied, h->failures, h->consecutive_failures, (long)h->retry_at,
                h->status[0] ? h->status : "unknown");
    }
}

/* Shadow records are emitted only when desired caps change, so shadow mode does
 * not turn an observation run into an I/O workload. It is intentionally a
 * separate JSONL file: state stays the live applied contract. */
static asb_profile_caps_t g_shadow_last_caps;
static int g_shadow_last_valid = 0;

static void writer_shadow_record(const asb_profile_caps_t *caps, asb_state_t state, int thermal_cap) {
    if (!caps) return;
    if (g_shadow_last_valid &&
        !memcmp(&g_shadow_last_caps, caps, sizeof(*caps))) return;
    g_shadow_last_caps = *caps;
    g_shadow_last_valid = 1;
    FILE *f = fopen("/data/adb/asb/shadow_policy.jsonl", "a");
    if (!f) return;
    fprintf(f, "{\"ts\":%ld,\"state\":\"%s\",\"thermal_cap\":%d,"
               "\"cpu_max\":[%d,%d,%d],\"cpu_min\":[%d,%d,%d],"
               "\"gpu_max_pct\":%d,\"gpu_min_pct\":%d}\n",
            (long)time(NULL), asb_state_names[state], thermal_cap,
            caps->cpu_max[0], caps->cpu_max[1], caps->cpu_max[2],
            caps->cpu_min[0], caps->cpu_min[1], caps->cpu_min[2],
            caps->gpu_max_pct, caps->gpu_min_pct);
    fclose(f);
}

static char g_cpu_max_paths[3][128];
static char g_cpu_min_paths[3][128];
/* Per-physical-cluster paths (OP12 = 4). Each entry knows which slot's cap to
 * use, so every cluster is governed even when there are more clusters than the
 * 3 logical slots. */
static char g_cpu_all_max_paths[16][128];
static char g_cpu_all_min_paths[16][128];
static int  g_cpu_all_paths_slot[16];
static int  g_cpu_all_paths_n = 0;
static int  g_writer_paths_ready = 0;

/* Per-cluster frequency tables, and snapping to them.
 *
 * cpufreq accepts any number written to scaling_max_freq and then rounds it to whatever
 * the OPP table actually has - upwards, in the kernels this runs on. So a cap computed by
 * ratio lands higher than intended, and the amount is invisible: the module believes it
 * asked for one thing while the silicon runs another.
 *
 * A field capture on a OnePlus 15 showed exactly that: asb_declared=3124881 on policy0 and
 * 2232876 on policy6. Neither is a frequency any device has - both are ratio arithmetic
 * written straight to sysfs. The shell path already snaps (asb_synthesize_bounds.sh does
 * it when generating device_bounds.env); the governor computing its own caps at runtime
 * did not, so on Smart - where caps are synthesised per tick from alpha - nothing was
 * snapped at all.
 *
 * Snapping DOWN, not to the nearest. A cap is a ceiling: rounding it up hands back
 * headroom the profile deliberately withheld, which is the wrong direction for the one
 * setting whose entire job is restraint. */
static long g_cpu_freq_tables[16][32];
static int  g_cpu_freq_table_len[16];
static int  g_cpu_freq_tables_ready = 0;

static void cpu_read_freq_tables(void) {
    if (g_cpu_freq_tables_ready) return;
    /* Topology first: this builds g_cpu_all_ids, and without it every path below is
     * assembled from a zeroed array - "policy0/..." for all three slots.
     *
     * cpu_snap_freq calls this function lazily, and on the first tick it can run before
     * writer_init_paths has discovered anything. The loop then reads policy0 three times,
     * or nothing at all when g_cpu_all_paths_n is still zero, and the table stays empty.
     * cpu_snap_freq returns want unchanged, ceilings reach the kernel unrounded, the
     * kernel rounds each one up to the next real OPP, and the confirmation step records a
     * mismatch.
     *
     * That is the whole failure the device reported: requested=1440000 observed=1785600,
     * requested=384000 observed=998400 - values no OPP table contains, blamed on a vendor
     * override for three rounds. The diagnostic line "OPP table not enumerable" is what
     * finally made it visible.
     *
     * The call is idempotent and returns immediately once discovery has run. */
    cpu_topology_discover();
    /* Enumerate from the topology directly, not from g_cpu_all_paths_n.
     *
     * That counter is filled by writer_init_paths, which is defined further down this file
     * and may not have run when cpu_snap_freq calls us on the first tick. Reading it here
     * gave a loop count of zero, so the table stayed empty no matter which sysfs node
     * existed. cpu_topology_discover above fills g_cpu_all_ids and g_cpu_all_count, and
     * those are the facts this loop actually needs.
     */
    int _n_pol = g_cpu_all_count;
    if (_n_pol > 16) _n_pol = 16;
    for (int i = 0; i < _n_pol; i++) {
        g_cpu_freq_table_len[i] = 0;
        char path[256];
        snprintf(path, sizeof(path),
                 "/sys/devices/system/cpu/cpufreq/policy%d/scaling_available_frequencies",
                 g_cpu_all_ids[i]);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) {
            /* scaling_available_frequencies is optional.
             *
             * It exists only for the "table" cpufreq drivers. Recent Qualcomm kernels use
             * the EPSS/OSM driver, where the node is simply absent - and then this
             * function left the table empty, cpu_snap_freq returned the raw value
             * untouched, and every ceiling written was a number no OPP has.
             *
             * A device capture shows the result: requested=1440000 observed=1785600,
             * requested=1555200 observed=1996800 - the kernel rounding each unsnapped
             * request up to the next real step, the confirmation seeing a mismatch, and
             * the node being backed off. Eight rejected writes on cpu_max0 alone, which is
             * the little cluster ceiling failing to hold at all.
             *
             * stats/time_in_state lists exactly the frequencies the driver will accept and
             * is present on every driver, because cpufreq-stats is built from the OPP
             * table itself. Falling back to it costs one extra open on devices that need
             * it and nothing on devices that do not.
             */
            snprintf(path, sizeof(path),
                     "/sys/devices/system/cpu/cpufreq/policy%d/stats/time_in_state",
                     g_cpu_all_ids[i]);
            fd = open(path, O_RDONLY | O_CLOEXEC);
            if (fd < 0) continue;
        }
        char buf[4096] = {0};
        ssize_t rd = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (rd <= 0) continue;
        /* Two formats, one parser.
         *
         * scaling_available_frequencies is a single space-separated line of frequencies.
         * time_in_state is one "freq jiffies" pair per line - so taking every number would
         * fill the table with residency counters and snap requests to nonsense.
         *
         * Reading the FIRST number of each line handles both: the flat list has one line
         * and would lose everything after the first entry, so the flat case is detected by
         * the absence of a newline before the second number.
         */
        int _tis = (strchr(buf, '\n') != NULL &&
                    strstr(path, "time_in_state") != NULL);
        char *q = buf;
        int idx = 0;
        while (*q && idx < 32) {
            long v = strtol(q, &q, 10);
            if (v > 0) g_cpu_freq_tables[i][idx++] = v;
            if (_tis) {
                /* Skip the rest of this line: it is the residency counter. */
                while (*q && *q != '\n') q++;
            }
            while (*q == ' ' || *q == '\n' || *q == '\t' || *q == '\r') q++;
        }
        g_cpu_freq_table_len[i] = idx;
    }
    /* Only latch success.
     *
     * This flag was set unconditionally at the end, so a single early call - before the
     * cpufreq nodes are readable, or before topology discovery had run - permanently
     * recorded "tables read" with every length at zero. cpu_snap_freq then returned every
     * request untouched for the rest of the session, the kernel rounded each one up to the
     * next real OPP, and the confirmation step logged a mismatch that looked exactly like a
     * vendor override.
     *
     * The device reported "OPP table not enumerable" twice in a row across a rebuild, which
     * is what a permanently latched empty table looks like from the outside.
     *
     * Latching only when at least one cluster produced entries means a later tick can still
     * succeed once the driver is up, and costs one directory read per tick until it does.
     */
    int _got = 0;
    for (int k = 0; k < 16; k++) if (g_cpu_freq_table_len[k] > 0) { _got = 1; break; }
    if (_got) g_cpu_freq_tables_ready = 1;
}

/* Number of OPP steps enumerated for a slot, for diagnostics. 0 means snapping is
 * inactive on this device and ceilings reach the kernel unrounded. */
static int writer_freq_table_len(int slot) {
    if (slot < 0 || slot > 2) return 0;
    cpu_read_freq_tables();
    for (int k = 0; k < g_cpu_all_paths_n && k < 16; k++)
        if (g_cpu_all_max_paths[k][0] && g_cpu_max_paths[slot][0] &&
            strcmp(g_cpu_all_max_paths[k], g_cpu_max_paths[slot]) == 0)
            return g_cpu_freq_table_len[k];
    return 0;
}

/* Largest table entry <= want. Returns want unchanged when the table is unreadable -
 * a device whose frequencies we cannot enumerate is no worse off than before. */
static long cpu_snap_freq(int path_idx, long want) {
    if (want <= 0) return want;
    if (path_idx < 0 || path_idx >= 16) return want;
    cpu_read_freq_tables();
    int n = g_cpu_freq_table_len[path_idx];
    if (n <= 0) return want;
    long best = 0;
    long lowest = 0;
    for (int i = 0; i < n; i++) {
        long v = g_cpu_freq_tables[path_idx][i];
        if (v <= 0) continue;
        if (lowest == 0 || v < lowest) lowest = v;
        if (v <= want && v > best) best = v;
    }
    /* Below every step: the lowest one is the closest thing to the request that exists,
     * and returning 0 would be read as "no cap". */
    if (best == 0) return lowest > 0 ? lowest : want;
    return best;
}

/* Exact hardware floor for a physical policy. Unlike cpu_snap_freq(), this never accepts
 * a profile-derived kHz target: it returns the first real OPP only when the policy exposed a
 * complete readable table. A missing/empty table returns 0 so callers preserve their existing
 * profile floor rather than guessing a universal frequency. */
static long cpu_lowest_opp(int path_idx) {
    if (path_idx < 0 || path_idx >= 16) return 0;
    cpu_read_freq_tables();
    int n = g_cpu_freq_table_len[path_idx];
    if (n <= 0) return 0;
    long lowest = 0;
    for (int i = 0; i < n; i++) {
        long v = g_cpu_freq_tables[path_idx][i];
        if (v > 0 && (lowest == 0 || v < lowest)) lowest = v;
    }
    return lowest;
}

/* Native Smart caps do not pass through the shell profile wrapper. Record each writable
 * path once in the same profile-only snapshot used by Stock, before the native writer makes
 * its first change. If the file cannot be created, fail closed: never invent a ROM default. */
#include <sys/file.h>
#ifndef ASB_PROFILE_BASELINE_PATH
#define ASB_PROFILE_BASELINE_PATH "/data/adb/asb/profile_runtime_baseline.v1"
#endif
static void writer_baseline_unlock(int *fd) {
    if (*fd >= 0) close(*fd);
}

static void writer_profile_baseline_record_path(const char *path) {
    if (!path || !*path) return;
    int lockfd __attribute__((cleanup(writer_baseline_unlock))) =
        open(ASB_PROFILE_BASELINE_PATH ".lock", O_CREAT | O_WRONLY | O_CLOEXEC, 0600);
    if (lockfd < 0 || flock(lockfd, LOCK_EX) < 0) return;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return;
    char value[160] = {0};
    ssize_t n = read(fd, value, sizeof(value) - 1);
    close(fd);
    if (n <= 0) return;
    /* Trim the trailing newline; do not rewrite the value.
     *
     * Replacing every LF, CR and pipe with '_' was meant to keep the record's pipe-
     * delimited format intact, and it does - but sysfs reads come back with a trailing
     * newline, so "1200000\n" was stored as "1200000_". Restoring that writes a string
     * no numeric node will accept, and the original frequency is gone.
     *
     * Trailing whitespace is cut instead. A pipe INSIDE a value would still break the
     * format, so that one substitution stays - no sysfs node this records contains one,
     * and mangling a hypothetical value is better than corrupting the whole file. */
    while (n > 0 && (value[n-1] == '\n' || value[n-1] == '\r' || value[n-1] == ' ')) value[--n] = '\0';
    for (ssize_t i = 0; i < n; i++) if (value[i] == '|') value[i] = '_';

    FILE *f = fopen(ASB_PROFILE_BASELINE_PATH, "a+");
    if (!f) return;
    char line[384]; size_t plen = strlen(path); int found = 0;
    rewind(f);
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "path|", 5) == 0 && strncmp(line + 5, path, plen) == 0 && line[5 + plen] == '|') {
            found = 1; break;
        }
    }
    if (!found) fprintf(f, "path|%s|%s\n", path, value);
    fclose(f);
}

/* Absolute floor under every ceiling ASB writes.
 *
 * Eight independent places multiply cpu_max: ladder interpolation, hardware scaling,
 * perf_ceiling_pct, the thermal overlay, the thermal budget, gaming ceiling, anti-clamp
 * backoff and the shell profile path. Each factor is defensible on its own. Nothing was
 * looking at the product.
 *
 * A field capture shows where that ends: policy6 held at 1382400 on a 4.6 GHz part, below
 * the profile's OWN floor ceiling of 1881600 - a value the profile already considers the
 * least that state should ever get. The phone then spent 7-19%/h scrolling a feed with
 * the GPU at 4-8%, because work that should take 100 ms took three times longer with every
 * core, the panel and the radio awake for the whole stretch.
 *
 * This is race-to-idle and it is measurable, not theoretical: below roughly a third of
 * peak, finishing later costs more energy than running slower saves. So the writer - the
 * one place every path funnels through - refuses to publish a ceiling under a hard
 * fraction of what the cluster can do.
 *
 * Deliberately a fraction of hardware, not of the profile: the profile bounds are what the
 * multipliers already chewed through, and a guard expressed in the same currency as the
 * thing it guards can be argued down by the next factor. Hardware capability cannot.
 *
 * 40% is taken from the profiles themselves rather than picked. BALANCED_FLOOR_CPU_MAX is
 * 1190400 of 3628800 on the little cluster (32%) and 1881600 of 4608000 on the big one
 * (41%) - those are the numbers the profile already calls the least a resting state should
 * get. A guard below them would permit a ceiling the profile itself considers too low, so
 * the floor is set at the upper end of that observed range.
 *
 * Thermal emergencies are exempt: a vendor hard clamp or the junction guard must still be
 * able to take the phone below this, because there the alternative is damage rather than
 * slowness.
 */
#define ASB_MIN_CEILING_PCT_OF_HW 40

/* fix184: a lower race-to-idle floor for one write, set by the Smart records while they try
 * screen-off idle ceilings under x1 (asb_rec_apply_offcaps); 0 = the 40 % above. */
static int g_writer_floor_pct = 0;
/* Smart V7 (V66), set by the governor just before a write. In a manual profile the shell owns
 * the CPU ceilings and the writer stays off them; these two are the exceptions it may take:
 *  - g_writer_replay_scale: Balanced on quiet deep idle replays the screen-off setting Smart
 *    won (x1000, below 1000 only) - the shell's own ceiling times it, never above it;
 *  - g_writer_class_lift: Battery while a game runs - each ceiling at least this share of the
 *    hardware maximum and never under the shell's own (percent, 0 = none).
 * Both are handed back to the shell's values when they end, as the unlock lift is. */
static int g_writer_replay_scale = 0;
static int g_writer_class_lift = 0;

static int cpu_floor_ceiling(int path_idx, int want, int thermal_emergency) {
    if (want <= 0 || thermal_emergency) return want;
    if (path_idx < 0 || path_idx >= 16) return want;
    cpu_read_freq_tables();
    int n = g_cpu_freq_table_len[path_idx];
    if (n <= 0) return want;
    long hw = 0;
    for (int i = 0; i < n; i++)
        if (g_cpu_freq_tables[path_idx][i] > hw) hw = g_cpu_freq_tables[path_idx][i];
    if (hw <= 0) return want;
    long guard = hw * ((g_writer_floor_pct > 0 && g_writer_floor_pct < ASB_MIN_CEILING_PCT_OF_HW)
                       ? g_writer_floor_pct : ASB_MIN_CEILING_PCT_OF_HW) / 100;
    if ((long)want >= guard) return want;
    /* Snap the guard UP to the first real step at or above it (fix95).
     *
     * It used to go through cpu_snap_freq, which rounds DOWN - so the "never below 40%"
     * floor published the step under 40%: 1747200 of 4608000 (37.9%) on the OP15 prime and
     * 1440000 of 3628800 (39.7%) on the little cluster. A full-day capture shows exactly
     * those two values held for ten minutes at 41-46 C with no thermal cap. A real OPP
     * above the guard is still a value the kernel takes as written, so the concern that
     * once justified rounding down (the kernel rounding an arbitrary number up) does not
     * apply to it. */
    long up = 0;
    for (int i = 0; i < n; i++) {
        long v = g_cpu_freq_tables[path_idx][i];
        if (v >= guard && (up == 0 || v < up)) up = v;
    }
    if (up > 0) return (int)up;
    return (int)cpu_snap_freq(path_idx, guard);
}

static void writer_init_paths(void) {
    if (g_writer_paths_ready) return;
    cpu_topology_discover();
    for (int i = 0; i < 3; i++) {
        if (g_cpu_policy_ids[i] >= 0) {
            snprintf(g_cpu_max_paths[i], sizeof(g_cpu_max_paths[i]),
                "/sys/devices/system/cpu/cpufreq/policy%d/scaling_max_freq",
                g_cpu_policy_ids[i]);
            snprintf(g_cpu_min_paths[i], sizeof(g_cpu_min_paths[i]),
                "/sys/devices/system/cpu/cpufreq/policy%d/scaling_min_freq",
                g_cpu_policy_ids[i]);
        } else {
            g_cpu_max_paths[i][0] = '\0';
            g_cpu_min_paths[i][0] = '\0';
        }
    }
    /*
     * Build the full per-cluster path list (falls back to the 3 slots if the discover step
     * didn't populate the all-list, e.g.
     */
    g_cpu_all_paths_n = 0;
    if (g_cpu_all_count > 0) {
        for (int i = 0; i < g_cpu_all_count && g_cpu_all_paths_n < 16; i++) {
            snprintf(g_cpu_all_max_paths[g_cpu_all_paths_n],
                sizeof(g_cpu_all_max_paths[g_cpu_all_paths_n]),
                "/sys/devices/system/cpu/cpufreq/policy%d/scaling_max_freq",
                g_cpu_all_ids[i]);
            snprintf(g_cpu_all_min_paths[g_cpu_all_paths_n],
                sizeof(g_cpu_all_min_paths[g_cpu_all_paths_n]),
                "/sys/devices/system/cpu/cpufreq/policy%d/scaling_min_freq",
                g_cpu_all_ids[i]);
            g_cpu_all_paths_slot[g_cpu_all_paths_n] = g_cpu_all_slot[i];
            g_cpu_all_paths_n++;
        }
    }
    for (int i = 0; i < g_cpu_all_paths_n && i < 16; i++) {
        writer_profile_baseline_record_path(g_cpu_all_max_paths[i]);
        writer_profile_baseline_record_path(g_cpu_all_min_paths[i]);
    }
    g_writer_paths_ready = 1;
}

/* Index of a governor slot's policy in the per-policy tables (frequency steps, floor guard).
 *
 * cpu_snap_freq and cpu_floor_ceiling take that index, not a slot. On a two-cluster SoC the
 * two coincide, which is how the report lines came to pass the slot straight in; on a
 * 1+3+2+1 part (OP12, Ace 5) slot 1 is the strongest middle policy and slot 2 the prime,
 * while index 1 is the first middle policy and index 2 the second (fix126). -1 if unknown. */
static int writer_slot_path_idx(int slot) {
    if (slot < 0 || slot > 2) return -1;
    writer_init_paths();
    if (!g_cpu_max_paths[slot][0]) return -1;
    for (int k = 0; k < g_cpu_all_paths_n && k < 16; k++)
        if (g_cpu_all_max_paths[k][0] && strcmp(g_cpu_all_max_paths[k], g_cpu_max_paths[slot]) == 0)
            return k;
    return -1;
}

/* What the writer would send for a slot's ceiling: snapped to that policy's own steps and
 * lifted to the race-to-idle floor. The report figures go through this so they compare
 * like with like on every topology (fix126). */
static int writer_slot_ceiling(int slot, int want, int thermal_cap) {
    int k = writer_slot_path_idx(slot);
    if (k < 0 || want <= 0) return want;
    return cpu_floor_ceiling(k, (int)cpu_snap_freq(k, (long)want), thermal_cap);
}

/* The slot's smallest real step at or above khz, 0 when it has none (fix130). */
static int writer_slot_step_at_least(int slot, long khz) {
    int k = writer_slot_path_idx(slot);
    if (k < 0 || khz <= 0) return 0;
    cpu_read_freq_tables();
    long up = 0;
    for (int i = 0; i < g_cpu_freq_table_len[k]; i++) {
        long v = g_cpu_freq_tables[k][i];
        if (v >= khz && (up == 0 || v < up)) up = v;
    }
    return (int)up;
}

#define GPU_PATH_CANDIDATES_MAX 6
static char g_gpu_max_path[160]      = {0};   /* either pwrlevel or max_freq */
static char g_gpu_min_path[160]      = {0};
static char g_gpu_avail_path[160]    = {0};
static int  g_gpu_paths_ready        = 0;
static int  g_gpu_uses_pwrlevel      = 0;     /* 1 = integer pwrlevel; 0 = Hz */
static int  g_gpu_num_pwrlevels      = 0;     /* count of levels if pwrlevel mode */
static long g_gpu_freq_table[32]     = {0};   /* frequencies in descending order */
static int  g_gpu_freq_table_len     = 0;

static char g_gpu_thermal_pwrlevel_path[160] = {0};
static int  g_gpu_thermal_pwrlevel_fd        = -1;   /* cached read fd, -1 if absent */
static int  g_gpu_thermal_pwrlevel_last      = -1;   /* last read value */

static unsigned long g_thermal_pl_reads_count   = 0;  /* total successful reads */
static unsigned long g_thermal_pl_skip_count    = 0;  /* gated skips */
static unsigned long g_thermal_pl_us_total      = 0;  /* total microseconds spent reading */

static int gpu_try_readable(const char *path) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    close(fd);
    return 1;
}

static int gpu_try_probe_write(const char *path) {
    int rfd = open(path, O_RDONLY | O_CLOEXEC);
    if (rfd < 0) return 0;
    char buf[64] = {0};
    ssize_t n = read(rfd, buf, sizeof(buf) - 1);
    close(rfd);
    if (n <= 0) return 0;

    int wfd = open(path, O_WRONLY | O_CLOEXEC);
    if (wfd < 0) return 0;
    /* Strip trailing newline; write exactly what we read back. */
    size_t len = (size_t)n;
    while (len > 0 && (buf[len-1] == '\n' || buf[len-1] == '\r' || buf[len-1] == ' '))
        len--;
    ssize_t w = write(wfd, buf, len);
    close(wfd);
    return (w == (ssize_t)len) ? 1 : 0;
}

static void gpu_read_freq_table(void) {
    if (!g_gpu_avail_path[0]) return;
    int fd = open(g_gpu_avail_path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return;
    char abuf[512] = {0};
    ssize_t _rd = read(fd, abuf, sizeof(abuf) - 1);
    (void)_rd;
    close(fd);

    /*
     * Parse space-separated frequencies (Qualcomm format: descending order "1100000000
     * 1000000000 900000000 ...").
     */
    char *p = abuf;
    int idx = 0;
    while (*p && idx < 32) {
        long v = strtol(p, &p, 10);
        if (v > 0) g_gpu_freq_table[idx++] = v;
        while (*p == ' ' || *p == '\n' || *p == '\t' || *p == '\r') p++;
    }
    g_gpu_freq_table_len = idx;

    /* Ensure descending: Qualcomm normally outputs descending but some
     * kernels sort ascending. Bubble-sort descending if needed. */
    for (int i = 0; i < g_gpu_freq_table_len - 1; i++) {
        for (int j = 0; j < g_gpu_freq_table_len - 1 - i; j++) {
            if (g_gpu_freq_table[j] < g_gpu_freq_table[j+1]) {
                long t = g_gpu_freq_table[j];
                g_gpu_freq_table[j] = g_gpu_freq_table[j+1];
                g_gpu_freq_table[j+1] = t;
            }
        }
    }
}

static int writer_gpu_devfreq_name_is_graphics(const char *name) {
    if (!name || !*name) return 0;
    char lower[128]; size_t n = strlen(name);
    if (n >= sizeof(lower)) n = sizeof(lower) - 1;
    for (size_t i = 0; i < n; i++) lower[i] = (char)tolower((unsigned char)name[i]);
    lower[n] = '\0';
    return strstr(lower, "gpu") || strstr(lower, "mali") ||
           strstr(lower, "kgsl") || strstr(lower, "adreno") ||
           strstr(lower, "powervr") || strstr(lower, "xclipse");
}

/* Standard devfreq uses the same Hz max/min semantics across GPU drivers. Scan only
 * directories with an explicit graphics identity: writing a generic devfreq node selected
 * by filename alone could otherwise cap DDR, NPU or ISP and is deliberately forbidden. */
static void writer_discover_generic_gpu_devfreq(void) {
    DIR *dir = opendir("/sys/class/devfreq");
    if (!dir) return;
    struct dirent *de;
    while ((de = readdir(dir)) != NULL) {
        if (de->d_name[0] == '.' || !writer_gpu_devfreq_name_is_graphics(de->d_name)) continue;
        char max[160], min[160], avail[160];
        if (snprintf(max, sizeof(max), "/sys/class/devfreq/%s/max_freq", de->d_name) >= (int)sizeof(max)) continue;
        if (snprintf(min, sizeof(min), "/sys/class/devfreq/%s/min_freq", de->d_name) >= (int)sizeof(min)) continue;
        if (snprintf(avail, sizeof(avail), "/sys/class/devfreq/%s/available_frequencies", de->d_name) >= (int)sizeof(avail)) continue;
        if (!gpu_try_probe_write(max)) continue;
        snprintf(g_gpu_max_path, sizeof(g_gpu_max_path), "%s", max);
        g_gpu_uses_pwrlevel = 0;
        if (gpu_try_probe_write(min))
            snprintf(g_gpu_min_path, sizeof(g_gpu_min_path), "%s", min);
        if (gpu_try_readable(avail))
            snprintf(g_gpu_avail_path, sizeof(g_gpu_avail_path), "%s", avail);
        break;
    }
    closedir(dir);
}

static void writer_discover_gpu_paths(void) {
    if (g_gpu_paths_ready) return;

    /* Prefer Hz-based max_freq nodes (traditional devfreq devices). */
    static const char *max_freq_candidates[] = {
        "/sys/class/kgsl/kgsl-3d0/devfreq/max_freq",
        "/sys/class/devfreq/3d00000.qcom,kgsl-3d0/max_freq",
        "/sys/class/devfreq/3d00000.qcom,gpu/max_freq",
        NULL
    };
    static const char *min_freq_candidates[] = {
        "/sys/class/kgsl/kgsl-3d0/devfreq/min_freq",
        "/sys/class/devfreq/3d00000.qcom,kgsl-3d0/min_freq",
        "/sys/class/devfreq/3d00000.qcom,gpu/min_freq",
        NULL
    };
    /* Fallback: KGSL-native pwrlevel interface (present on SM8850). */
    static const char *pwrlevel_max_path = "/sys/class/kgsl/kgsl-3d0/max_pwrlevel";
    static const char *pwrlevel_min_path = "/sys/class/kgsl/kgsl-3d0/min_pwrlevel";
    static const char *num_pwrlevels_path = "/sys/class/kgsl/kgsl-3d0/num_pwrlevels";

    static const char *avail_candidates[] = {
        "/sys/class/kgsl/kgsl-3d0/devfreq/available_frequencies",
        "/sys/class/devfreq/3d00000.qcom,kgsl-3d0/available_frequencies",
        "/sys/class/devfreq/3d00000.qcom,gpu/available_frequencies",
        "/sys/class/kgsl/kgsl-3d0/gpu_available_frequencies",
        NULL
    };

    /* Try Hz path first; require actual write success, not just open. */
    for (int i = 0; max_freq_candidates[i]; i++) {
        if (gpu_try_probe_write(max_freq_candidates[i])) {
            snprintf(g_gpu_max_path, sizeof(g_gpu_max_path), "%s", max_freq_candidates[i]);
            g_gpu_uses_pwrlevel = 0;
            break;
        }
    }
    if (g_gpu_max_path[0]) {
        for (int i = 0; min_freq_candidates[i]; i++) {
            if (gpu_try_probe_write(min_freq_candidates[i])) {
                snprintf(g_gpu_min_path, sizeof(g_gpu_min_path), "%s", min_freq_candidates[i]);
                break;
            }
        }
    } else {
        writer_discover_generic_gpu_devfreq();
    }
    if (!g_gpu_max_path[0]) {
        /* No Hz control — try KGSL-native pwrlevel interface. */
        if (gpu_try_probe_write(pwrlevel_max_path)) {
            snprintf(g_gpu_max_path, sizeof(g_gpu_max_path), "%s", pwrlevel_max_path);
            g_gpu_uses_pwrlevel = 1;
            if (gpu_try_probe_write(pwrlevel_min_path)) {
                snprintf(g_gpu_min_path, sizeof(g_gpu_min_path), "%s", pwrlevel_min_path);
            }
            /* Read num_pwrlevels if available */
            int fd = open(num_pwrlevels_path, O_RDONLY | O_CLOEXEC);
            if (fd >= 0) {
                char nbuf[16] = {0};
                ssize_t _r = read(fd, nbuf, sizeof(nbuf) - 1);
                (void)_r;
                close(fd);
                g_gpu_num_pwrlevels = atoi(nbuf);
            }
        }
    }

    /* Available frequencies (read-only, used for hw_max + pwrlevel translation) */
    if (!g_gpu_avail_path[0]) {
        for (int i = 0; avail_candidates[i]; i++) {
            if (gpu_try_readable(avail_candidates[i])) {
                snprintf(g_gpu_avail_path, sizeof(g_gpu_avail_path), "%s", avail_candidates[i]);
                break;
            }
        }
    }

    /*
     * thermal_pwrlevel discovery — vendor thermal cap, read-only for us but kernel writes to
     * it dynamically. fix213 made that literally true: the profiles used to write a static
     * level here (battery 7, balanced/performance 2), and this reader then mistook the
     * shell's own write for a vendor cap - while the write also fought the governor's own
     * max_pwrlevel ceiling. The shell now only releases a stale level once per boot, so a
     * value above zero here is always the vendor engine's.
     */
    static const char *thermal_pl_candidates[] = {
        "/sys/class/kgsl/kgsl-3d0/thermal_pwrlevel",
        "/sys/class/devfreq/3d00000.qcom,kgsl-3d0/thermal_pwrlevel",
        NULL
    };
    for (int i = 0; thermal_pl_candidates[i]; i++) {
        int fd = open(thermal_pl_candidates[i], O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            snprintf(g_gpu_thermal_pwrlevel_path, sizeof(g_gpu_thermal_pwrlevel_path),
                     "%s", thermal_pl_candidates[i]);
            g_gpu_thermal_pwrlevel_fd = fd;
            break;
        }
    }

    /* Populate freq_table early — needed for pwrlevel translation */
    gpu_read_freq_table();

    /* Observability */
#if ASB_DEBUG_BUILD
    FILE *lf = fopen("/dev/.asb/gpu_path_discovery", "w");
    if (lf) {
        fprintf(lf, "max=%s\nmin=%s\navail=%s\nthermal=%s\nmode=%s\nnum_pwrlevels=%d\nfreq_table_len=%d\n",
                g_gpu_max_path[0]   ? g_gpu_max_path   : "(none)",
                g_gpu_min_path[0]   ? g_gpu_min_path   : "(none)",
                g_gpu_avail_path[0] ? g_gpu_avail_path : "(none)",
                g_gpu_thermal_pwrlevel_path[0] ? g_gpu_thermal_pwrlevel_path : "(none)",
                g_gpu_uses_pwrlevel ? "pwrlevel" : "hz",
                g_gpu_num_pwrlevels,
                g_gpu_freq_table_len);
        for (int i = 0; i < g_gpu_freq_table_len; i++)
            fprintf(lf, "freq[%d]=%ld\n", i, g_gpu_freq_table[i]);
        fclose(lf);
    }
#endif

    writer_profile_baseline_record_path(g_gpu_max_path);
    writer_profile_baseline_record_path(g_gpu_min_path);
    g_gpu_paths_ready = 1;
}

static int gpu_read_thermal_pwrlevel(void) {
    if (g_gpu_thermal_pwrlevel_fd < 0) return -1;

    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);

    char buf[16] = {0};
    ssize_t n = pread(g_gpu_thermal_pwrlevel_fd, buf, sizeof(buf) - 1, 0);
    if (n <= 0) return g_gpu_thermal_pwrlevel_last;  /* keep last known */

    clock_gettime(CLOCK_MONOTONIC, &t1);
    long elapsed_us = (t1.tv_sec - t0.tv_sec) * 1000000L
                    + (t1.tv_nsec - t0.tv_nsec) / 1000L;
    g_thermal_pl_us_total += (unsigned long)elapsed_us;
    g_thermal_pl_reads_count++;

    int v = atoi(buf);
    if (v >= 0 && v < 32) g_gpu_thermal_pwrlevel_last = v;
    return g_gpu_thermal_pwrlevel_last;
}

static int gpu_thermal_pwrlevel_last(void) {
    return g_gpu_thermal_pwrlevel_last;
}

static void gpu_thermal_pl_record_skip(void) {
    g_thermal_pl_skip_count++;
}

static int gpu_thermal_pl_audit_path(char *out, size_t outlen) {
    return snprintf(out, outlen,
        "{\"reads\":%lu,\"skips\":%lu,\"total_us\":%lu,\"last_level\":%d,\"path\":\"%s\"}",
        g_thermal_pl_reads_count,
        g_thermal_pl_skip_count,
        g_thermal_pl_us_total,
        g_gpu_thermal_pwrlevel_last,
        g_gpu_thermal_pwrlevel_path[0] ? g_gpu_thermal_pwrlevel_path : "(none)");
}

static int gpu_hz_to_pwrlevel_max(long target_hz) {
    /* No table means no safe answer, and 0 is the least safe one available.
     *
     * pwrlevel 0 is the HIGHEST frequency on Adreno - the levels count downward. So a
     * device whose frequency table could not be read got the opposite of what was asked:
     * the module requested a lower GPU ceiling and wrote the index that unlocks the top
     * one.
     *
     * -1 tells the caller to leave the GPU alone. Not managing the GPU on a device we
     * cannot describe is the correct outcome; managing it backwards is not. */
    if (g_gpu_freq_table_len <= 0) return -1;
    for (int i = 0; i < g_gpu_freq_table_len; i++) {
        if (g_gpu_freq_table[i] <= target_hz) return i;
    }
    /* All frequencies exceed target — clamp to lowest (last index) */
    return g_gpu_freq_table_len - 1;
}

static int gpu_hz_to_pwrlevel_min(long target_hz) {
    if (g_gpu_freq_table_len <= 0) return 0;
    for (int i = g_gpu_freq_table_len - 1; i >= 0; i--) {
        if (g_gpu_freq_table[i] >= target_hz) return i;
    }
    return 0;
}

#define WALT_RAVG_PATH  "/proc/sys/walt/sched_ravg_window_nr_ticks"
#define WALT_IDLE_PATH  "/proc/sys/walt/sched_idle_enough"

#define UCLAMP_TOP_MAX  "/dev/cpuctl/top-app/cpu.uclamp.max"
#define UCLAMP_BG_MAX   "/dev/cpuctl/background/cpu.uclamp.max"
#define UCLAMP_SYBG_MAX "/dev/cpuctl/system-background/cpu.uclamp.max"
/*
 * foreground was never managed here, and that is exactly where the camera HAL and the media
 * codec threads live -- neither is top-app.
 * With the profile scripts leaving cpu.uclamp.max at 55-70 there, the scheduler could not ask
 * for the frequency the pipeline needed no matter how high the caps went.
 */
#define UCLAMP_FG_MAX   "/dev/cpuctl/foreground/cpu.uclamp.max"
#define UCFG_LAST_GOOD  "/data/adb/asb/ucfg_last_good"
#define UCFG_RESTORE    "/data/adb/asb/ucfg_restore"
#define CPUSET_FG_CPUS  "/dev/cpuset/foreground/cpus"
#define CPUSET_TOP_CPUS "/dev/cpuset/top-app/cpus"
#define PATH_CPU_PRESENT   "/sys/devices/system/cpu/present"
#define PATH_VM_SWAPPINESS "/proc/sys/vm/swappiness"

static int  g_cam_guard_on = 0;
/* When the guard was raised, and whether it has already been stood down for this session.
 *
 * The guard lifts every uclamp ceiling to 100% and pins cpusets to all cores. That is the
 * right answer for a 4K60 recording, which is what it was built for: the ISP and encoder
 * do the work while HAL threads need the CPU on a 16.6 ms deadline, and the usual load
 * signals stay low so nothing else would raise the clocks.
 *
 * It is the wrong answer for an hour-long video call, which presents identically - camera
 * streaming, same HAL threads - but runs long enough that "hold nothing back" becomes the
 * steady state. A user reported the phone getting hot on video calls; camera_hold_max_s
 * existed in the config for exactly this and was never read by anything.
 *
 * After the limit the guard releases and normal state selection resumes. A call keeps
 * working - it just stops being treated as a burst. */
static time_t g_cam_guard_since = 0;
static int    g_cam_guard_expired = 0;
/* What stood in front the last time this camera session had a named app there: 0 nothing
 * named yet, 1 a camera app, 2 any other app. The limit is for the second kind only.
 *
 * A camera app in front is the viewfinder or a recording - the guard's own case, and a long
 * 4K60 take must not lose its ceilings at minute three. Any other app holding the camera is
 * a call or an in-app scan, which is what the limit was written for. The launcher, the
 * shade and a failed probe carry no name: they decide nothing and the last named app stands,
 * so a call left in a floating window is still a call and a recording under the shade is
 * still a recording. With no name at all since the camera opened the guard holds, as it
 * always did - releasing a real recording cannot be taken back within the session. */
static int    g_cam_guard_front = 0;
/* When the app that is not a camera app became the named one in front. The limit counts from
 * here, not from when the guard was raised: the camera signal outlives its provider by
 * camera_hold_grace_s, so a call that follows a recording, or a look at another app in the
 * middle of one, lands in the same unbroken session, and a clock started with the guard had
 * long run out by then. */
static time_t g_cam_guard_other_since = 0;
/* This camera session has already run out its limit once, as a call. A camera app in front
 * still gets the guard back, but the last named app no longer stands through the launcher
 * or the shade: there the call is what holds the camera again, and its clock starts. Without
 * this a look into a camera app during a long call, then the home screen with the call in a
 * floating window, kept every ceiling raised for the rest of the call. */
static int    g_cam_guard_was_call = 0;
static int writer_cam_pkg_is_camera(const char *pkg) {
    static const char want[] = "camera";
    if (!pkg) return 0;
    for (; *pkg; pkg++) {
        int i = 0;
        while (want[i] && (pkg[i] | 0x20) == want[i]) i++;   /* either case; ends at the NUL */
        if (!want[i]) return 1;
    }
    return 0;
}
/* The camera signal with the guard's limit in it: the camera streams and this session has
 * not been stood down. Smart's battery lean, the modem's "fast" mode and the camera relax
 * follow this one, so a call past the limit is an ordinary session for all of them at the
 * same moment. What must never mistake a camera for something else (the game and comfort
 * gates) keeps reading the camera itself. */
static int writer_camera_burst(int camera_active) {
    return camera_active && !g_cam_guard_expired;
}
static char g_cam_saved_fg_cpus[64]  = {0};
static char g_cam_saved_top_cpus[64] = {0};
static int  g_cam_saved_uc_top = -1;
static int  g_cam_saved_uc_fg  = -1;
static int  g_cam_saved_uc_bg  = -1;
static int  g_cam_saved_swappiness = -1;

/*
 * The guard raises ceilings and then owns the job of putting them back.
 * /dev is tmpfs on purpose: this must survive a governor restart and must NOT survive a
 * reboot, where service.sh sets every one of these itself.
 */
#define CAM_GUARD_STATE "/dev/.asb/camera_guard"

typedef struct {
    int cpu_max[3];
    int cpu_min[3];
    int gpu_max_pct;
    int gpu_min_pct;
    /* The raw value last written to the GPU min path, or -1. Compared against sysfs to
     * detect a vendor override; gpu_min_pct cannot do that job because it is our request,
     * not what ended up on the device. */
    int gpu_min_written;
    int ravg_ticks;
    int idle_enough;
    int uclamp_top_max;
    int uclamp_bg_max;
    long gpu_hw_max_freq;
    int  initialized;
    /* last actual pwrlevel values we wrote, for vendor-override detection */
    int last_max_pwrlevel_written;
    int last_min_pwrlevel_written;
} asb_writer_cache_t;

/* gpu_min_written starts at -1, not 0: zero is a legitimate pwrlevel (the fastest step),
 * so a zeroed cache would claim we had written it and mask a real vendor override on the
 * very first comparison. */
static asb_writer_cache_t g_wcache = { .gpu_min_written = -1 };

/* fix244: the WALT window belongs to the ROM where the ROM keeps setting it.
 *
 * Every OnePlus capture on file (OP12, OP13, OP15, Ace 6 - eight devices, every profile) shows
 * sched_ravg_window_nr_ticks moving between 2, 3 and 4 on its own: the ROM sizes the window
 * to the frame time of the refresh rate it is running (8 ms at 120 Hz, 12 ms at 90, 16 ms at
 * 60). ASB put its profile value back on every forced apply - 116 physical writes in one
 * Battery evening - and the value it wrote held only until the next refresh change, so the
 * scheduler alternated between ASB's window and the ROM's. On a kernel where nothing else
 * touches the node the profile value stays in force; once the node is seen holding a value
 * ASB did not write on three checks, ASB stops writing it for the rest of the session and
 * leaves a marker the shell profile apply honours. */
#define WALT_RAVG_ROM_MARK "/dev/.asb/walt_ravg_rom"
static int    g_ravg_rom_owned   = 0;
static int    g_ravg_foreign     = 0;
static time_t g_ravg_check_at    = 0;
static time_t g_ravg_first_at    = 0;
static int    g_ravg_last_seen   = 0;
static int    g_ravg_rom_seen    = 0;

/* Counted are NEW values ASB did not write, three within ten minutes: a ROM that resizes the
 * window per refresh rate gets there within minutes of ordinary use, while the shell's own
 * profile write landing after a native apply shows one value once and is rewritten. */
static void writer_ravg_observe(int force) {
    if (g_ravg_rom_owned || g_wcache.ravg_ticks <= 0) return;
    time_t now = time(NULL);
    if (!force && now < g_ravg_check_at) return;
    g_ravg_check_at = now + 30;
    int seen = sysfs_read_int(WALT_RAVG_PATH, INT_MIN);
    if (seen <= 0) return;
    if (seen == g_wcache.ravg_ticks) { g_ravg_last_seen = seen; return; }
    if (seen == g_ravg_last_seen) return;
    g_ravg_last_seen = seen;
    g_ravg_rom_seen = seen;
    if (g_ravg_foreign == 0 || now - g_ravg_first_at > 600) {
        g_ravg_foreign = 0;
        g_ravg_first_at = now;
    }
    if (++g_ravg_foreign < 3) return;
    g_ravg_rom_owned = 1;
    FILE *mf = fopen(WALT_RAVG_ROM_MARK, "w");
    if (mf) {
        fprintf(mf, "rom=%d asb=%d\n", seen, g_wcache.ravg_ticks);
        fclose(mf);
    }
}



/* Last uclamp values the writer was asked to apply, for diagnostics. Read from the
 * cache rather than the node: the point is to compare intent against reality, and the
 * report already prints reality. */
static int g_ucl_want_top = -1;
static int g_ucl_want_bg  = -1;
static int writer_last_uclamp_top(void) { return g_ucl_want_top; }
static int writer_last_uclamp_bg(void)  { return g_ucl_want_bg; }


static unsigned long g_vendor_override_max = 0;
static unsigned long g_vendor_override_min = 0;
static unsigned long g_vendor_override_backoffs = 0;
static time_t g_vendor_override_backoff_until = 0;
static int g_last_observed_max_pwrlevel = -1;
/* What we last wrote to the GPU min path, in the units that path uses. Needed to tell
 * "the vendor moved it" from "we changed our mind" - gpu_min_pct alone cannot, because
 * the same percentage maps to the same index and looks unchanged either way. */
static int g_last_observed_min_pwrlevel = -1;

static void gpu_check_vendor_override(int profile_idx, const char *state_name) {
    (void)profile_idx; (void)state_name;   /* kept for the call sites' signature */
    if (!g_gpu_paths_ready || !g_gpu_uses_pwrlevel) return;
    if (g_wcache.last_max_pwrlevel_written < 0 &&
        g_wcache.last_min_pwrlevel_written < 0) return;

    int cur_max = -1, cur_min = -1;
    if (g_gpu_max_path[0]) {
        int fd = open(g_gpu_max_path, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            char b[8] = {0};
            ssize_t _n = read(fd, b, sizeof(b)-1);
            close(fd);
            if (_n > 0) cur_max = atoi(b);
        }
    }
    if (g_gpu_min_path[0]) {
        int fd = open(g_gpu_min_path, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            char b[8] = {0};
            ssize_t _n = read(fd, b, sizeof(b)-1);
            close(fd);
            if (_n > 0) cur_min = atoi(b);
        }
    }

    int max_overridden = (cur_max >= 0 &&
                          g_wcache.last_max_pwrlevel_written >= 0 &&
                          cur_max != g_wcache.last_max_pwrlevel_written);
    int min_overridden = (cur_min >= 0 &&
                          g_wcache.last_min_pwrlevel_written >= 0 &&
                          cur_min != g_wcache.last_min_pwrlevel_written);

    if (max_overridden) g_vendor_override_max++;
    if (min_overridden) g_vendor_override_min++;
    /* L12: only a NEW foreign value starts a lease. Renewing it on every tick while the same
     * foreign level stayed (ASB's own boot shell writing level 2) kept the back-off alive for
     * the whole screen-on session, and the GPU ran 1050 MHz under a 500 MHz Smart ceiling. */
    if ((max_overridden && cur_max != g_last_observed_max_pwrlevel) ||
        (min_overridden && cur_min != g_last_observed_min_pwrlevel)) {
        /* Vendor thermal/PowerHAL is authoritative for a short lease. Avoid
         * immediately writing the previous ASB request back and creating a
         * 2-second pwrlevel fight that adds sysfs churn, heat and log noise. */
        time_t now = time(NULL);
        time_t until = now + 15;
        if (until > g_vendor_override_backoff_until) {
            g_vendor_override_backoff_until = until;
            g_vendor_override_backoffs++;
        }
    }

#if ASB_DEBUG_BUILD
    if ((max_overridden && g_vendor_override_max <= 50) ||
        (min_overridden && g_vendor_override_min <= 50)) {
        FILE *ef = fopen("/dev/.asb/vendor_overrides", "a");
        if (ef) {
            time_t now = time(NULL);
            fprintf(ef, "ts=%ld profile=%d state=%s max_written=%d max_observed=%d "
                        "min_written=%d min_observed=%d max_overridden=%d min_overridden=%d\n",
                    (long)now, profile_idx, state_name ? state_name : "?",
                    g_wcache.last_max_pwrlevel_written, cur_max,
                    g_wcache.last_min_pwrlevel_written, cur_min,
                    max_overridden, min_overridden);
            fclose(ef);
        }
    }
#endif

    g_last_observed_max_pwrlevel = cur_max;
    g_last_observed_min_pwrlevel = cur_min;
}

static int gpu_vendor_override_backoff_active(void) {
    return time(NULL) < g_vendor_override_backoff_until;
}

static int gpu_vendor_override_audit_path(char *out, size_t outlen) {
    time_t now = time(NULL);
    long remaining = (g_vendor_override_backoff_until > now)
                   ? (long)(g_vendor_override_backoff_until - now) : 0;
    return snprintf(out, outlen,
        "{\"max_overrides\":%lu,\"min_overrides\":%lu,\"backoffs\":%lu,"
        "\"backoff_remaining_s\":%ld,\"last_max_written\":%d,\"last_max_observed\":%d,"
        "\"last_min_written\":%d,\"last_min_observed\":%d}",
        g_vendor_override_max, g_vendor_override_min, g_vendor_override_backoffs, remaining,
        g_wcache.last_max_pwrlevel_written, g_last_observed_max_pwrlevel,
        g_wcache.last_min_pwrlevel_written, g_last_observed_min_pwrlevel);
}

static long writer_gpu_hw_max(void) {
    if (g_wcache.gpu_hw_max_freq > 0) return g_wcache.gpu_hw_max_freq;
    writer_discover_gpu_paths();
    /* Freq table already populated by discovery. Index 0 = highest freq. */
    if (g_gpu_freq_table_len > 0) {
        g_wcache.gpu_hw_max_freq = g_gpu_freq_table[0];
        return g_wcache.gpu_hw_max_freq;
    }
    g_wcache.gpu_hw_max_freq = 1000000000L;
    return g_wcache.gpu_hw_max_freq;
}

#define PATH_MSM_PERF_CPU_MAX "/sys/kernel/msm_performance/parameters/cpu_max_freq"
#define PATH_MSM_PERF_CPU_MIN "/sys/kernel/msm_performance/parameters/cpu_min_freq"

static int g_msm_perf_available = -1;

static int msm_perf_check(void) {
    if (g_msm_perf_available >= 0) return g_msm_perf_available;
    int fd = open(PATH_MSM_PERF_CPU_MAX, O_WRONLY | O_CLOEXEC);
    if (fd >= 0) { close(fd); g_msm_perf_available = 1; return 1; }
    g_msm_perf_available = 0;
    return 0;
}

static int g_msm_cur_max[3] = {0, 0, 0};
static int g_msm_holding = 0;   /* ASB has a boost-time registration in the node */

/* Register per-slot ceilings with msm_performance, one "cpu:freq" pair per Linux CPU of
 * that slot.
 *
 * The node is indexed by CPU, and this used to write cpus 0-5 with the little cap and 6-7
 * with the big one - the layout of a 6+2 part. On a 1+3+2+1 part (OnePlus 12 / Ace 5,
 * clusters 0-1, 2-4, 5-6, 7) that put the LITTLE ceiling on four mid cores and the MID
 * ceiling on the prime core, in exactly the states (HEAVY, GAMING) meant to lift them. The
 * field OP12 capture then read its own prime cap back as perf_cap p6=1075200 of 3302400.
 *
 * Now each CPU gets its own slot's value; a slot ASB does not manage gets the hardware
 * maximum (i.e. no request), and a CPU outside any discovered policy is left out. With no
 * topology there is no write at all - guessing the layout is how the bug happened. */
static int msm_perf_write_caps(int c0_freq, int c1_freq, int c2_freq) {
    if (!msm_perf_check()) return -1;
    if (c0_freq > 0) g_msm_cur_max[0] = c0_freq;
    if (c1_freq > 0) g_msm_cur_max[1] = c1_freq;
    if (c2_freq > 0) g_msm_cur_max[2] = c2_freq;
    if (!g_msm_cur_max[0] || !g_msm_cur_max[1]) return -1;
    char buf[320] = {0};
    int pos = 0, any = 0;
    int put[3] = {0, 0, 0};
    for (int c = 0; c < 16 && pos < (int)sizeof(buf) - 24; c++) {
        int s = cpu_slot_of(c);
        if (s < 0) continue;
        int v = g_msm_cur_max[s] > 0 ? g_msm_cur_max[s] : g_cpu_slot_hwmax[s];
        if (v <= 0) continue;
        pos += snprintf(buf + pos, sizeof(buf) - (size_t)pos, "%d:%d ", c, v);
        put[s] = v;
        any = 1;
    }
    if (!any) return -1;
    if (pos > 0) buf[pos - 1] = 0;
    int fd = open(PATH_MSM_PERF_CPU_MAX, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t r = write(fd, buf, strlen(buf));
    close(fd);
    if (r <= 0) return -1;
    for (int s = 0; s < 3; s++) g_asb_msm_written[s] = put[s];
    g_msm_holding = 1;
    return 0;
}

/* Drop ASB's boost-time registration when the writer stops using the node.
 *
 * Outside HEAVY/GAMING the ceilings go to scaling_max_freq only, but the node kept the
 * last boost-time values - a second, hidden ceiling under the one ASB was managing. They
 * are replaced with the hardware maximum (no request from ASB) once, on the way out. */
static void msm_perf_release(void) {
    if (!g_msm_holding) return;
    g_msm_cur_max[0] = g_msm_cur_max[1] = g_msm_cur_max[2] = 0;
    if (g_cpu_slot_hwmax[0] > 0 && g_cpu_slot_hwmax[1] > 0 &&
        msm_perf_write_caps(g_cpu_slot_hwmax[0], g_cpu_slot_hwmax[1], g_cpu_slot_hwmax[2]) == 0) {
        g_msm_cur_max[0] = g_msm_cur_max[1] = g_msm_cur_max[2] = 0;
    }
    g_msm_holding = 0;
}

/*
 * The shell's manual-profile ceilings, per policy (fix182, generalised in fix183).
 *
 * service.sh writes two kinds of record, replaced with mv:
 *   /dev/.asb/shell_cpu_caps            what apply_cpufreq_caps last WROTE (profile=, policyN=)
 *   /dev/.asb/shell_cpu_caps.<profile>  the screen-on rung of battery and balanced, computed
 *                                       ahead of time, so the governor knows a manual profile's
 *                                       ceilings before the shell has applied them
 * The written record wins when it names the running profile; the precomputed one covers the
 * stretch between a profile switch and the shell's next pass.
 */
#ifndef ASB_SHELL_CAPS_PATH
#define ASB_SHELL_CAPS_PATH "/dev/.asb/shell_cpu_caps"
#endif
#define ASB_SHELL_CAPS_MAXPOL 16
typedef struct {
    int    khz[ASB_SHELL_CAPS_MAXPOL];   /* by policy id; 0 = no value */
    char   profile[16];
    ino_t  ino;
    time_t mtime;
    off_t  size;
    time_t checked;
    int    valid;
} asb_shell_caps_t;
static asb_shell_caps_t g_shell_live;          /* shell_cpu_caps */
static asb_shell_caps_t g_shell_pre[2];        /* .battery, .balanced */

static void asb_shell_caps_load(asb_shell_caps_t *c, const char *path) {
    time_t now = time(NULL);
    /* One stat every two seconds at most: the files change on a boot, a profile switch or a
     * screen rung, not per tick, and the status, state, ceiling-watch and writer paths all
     * ask. */
    if (c->checked != 0 && now >= c->checked && now - c->checked < 2) return;
    c->checked = now;
    struct stat st;
    if (stat(path, &st) != 0) {
        memset(c->khz, 0, sizeof(c->khz));
        c->profile[0] = 0; c->ino = 0; c->mtime = 0; c->size = -1; c->valid = 0;
        return;
    }
    /* A new write is a new inode (mv); size and mtime catch an in-place rewrite. */
    if (c->valid && st.st_ino == c->ino && st.st_mtime == c->mtime && st.st_size == c->size) return;
    c->ino = st.st_ino; c->mtime = st.st_mtime; c->size = st.st_size;
    int khz[ASB_SHELL_CAPS_MAXPOL];
    memset(khz, 0, sizeof(khz));
    char prof[sizeof(c->profile)];
    prof[0] = 0;
    FILE *f = fopen(path, "r");
    if (f) {
        char line[96];
        while (fgets(line, sizeof(line), f)) {
            int pid = -1, v = 0;
            if (sscanf(line, "policy%d=%d", &pid, &v) == 2) {
                if (pid < 0 || pid >= ASB_SHELL_CAPS_MAXPOL || v <= 0 || v > 6000000) continue;
                khz[pid] = v;
            } else if (strncmp(line, "profile=", 8) == 0) {
                size_t n = strcspn(line + 8, "\r\n");
                if (n >= sizeof(prof)) n = sizeof(prof) - 1;
                memcpy(prof, line + 8, n);
                prof[n] = 0;
            }
        }
        fclose(f);
    }
    memcpy(c->khz, khz, sizeof(c->khz));
    memcpy(c->profile, prof, sizeof(c->profile));
    c->valid = (f != NULL);
}

/* The shell's ceiling for one policy of a manual profile, 0 when it is not known. */
static int asb_shell_cap_for_policy(int profile_idx, int pol) {
    if (profile_idx != PROFILE_BATTERY && profile_idx != PROFILE_BALANCED) return 0;
    if (pol < 0 || pol >= ASB_SHELL_CAPS_MAXPOL) return 0;
    const char *name = asb_profile_name(profile_idx);
    asb_shell_caps_load(&g_shell_live, ASB_SHELL_CAPS_PATH);
    /* fix189: only a value it actually holds. An OP15 booted into Balanced with the vendor's
     * boot-time clamp under every ceiling: the shell's writes of the hardware maximum read
     * back lower, it recorded nothing, and that empty record for "balanced" hid the
     * precomputed one - the governor's thermal values (1555200/1862400) were never handed
     * back and Balanced ran at 43 % / 40 % for the whole of a 108-minute capture. */
    if (g_shell_live.valid && strcmp(g_shell_live.profile, name) == 0 && g_shell_live.khz[pol] > 0)
        return g_shell_live.khz[pol];
    int k = (profile_idx == PROFILE_BATTERY) ? 0 : 1;
    asb_shell_caps_load(&g_shell_pre[k], k == 0 ? ASB_SHELL_CAPS_PATH ".battery"
                                                : ASB_SHELL_CAPS_PATH ".balanced");
    if (g_shell_pre[k].valid && strcmp(g_shell_pre[k].profile, name) == 0) return g_shell_pre[k].khz[pol];
    return 0;
}

/* "/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq" -> 6, -1 when not a policy path. */
static int asb_policy_id_of_path(const char *path) {
    const char *p = path ? strstr(path, "/policy") : NULL;
    if (!p) return -1;
    p += 7;
    if (*p < '0' || *p > '9') return -1;
    return atoi(p);
}

/*
 * fix183: CPU ceilings the governor wrote and has to give back in a manual profile.
 *
 * Three things put a governor value on a battery/balanced ceiling - the Smart or Performance
 * rail left behind by a profile switch, a thermal cap or the screen-off cooldown, and the
 * anti-clamp's direct write in HEAVY - and none of them was ever undone, because the writer
 * stays off the CPU in a manual profile and the shell re-applies only at boot. A CPH2747
 * day shows the result: switched from Smart to Battery at 11:25 and held there for 5.5 h,
 * the phone kept Smart's last 1555200/1862400 in every sample and never got the Battery
 * caps (1785600/1747200) at all.
 *
 * Indexed like g_cpu_all_max_paths. 1 = the writer wrote it, 2 = the anti-clamp did (given
 * back only once HEAVY/GAMING/SUSTAINED are over, the states it runs in).
 */
static int g_writer_path_held[16];

static int writer_all_path_index(const char *path) {
    for (int k = 0; k < g_cpu_all_paths_n && k < 16; k++)
        if (g_cpu_all_max_paths[k][0] && strcmp(g_cpu_all_max_paths[k], path) == 0) return k;
    return -1;
}

/* The anti-clamp wrote a slot's ceiling directly (asb_governor.c). */
static void writer_mark_slot_held(int slot, int kind) {
    if (slot < 0 || slot > 2 || !g_cpu_max_paths[slot][0]) return;
    int k = writer_all_path_index(g_cpu_max_paths[slot]);
    if (k >= 0 && g_writer_path_held[k] < kind) g_writer_path_held[k] = kind;
}

/* Never above the profile's own ceiling while the governor overrides a manual profile:
 * a thermal cap or a cooldown that RAISED the ceiling would be the opposite of its purpose
 * (the Battery prime is 1747200 on OP15; the writer's race-to-idle floor alone is 1862400). */
static int writer_manual_clamp(int profile_idx, const char *path, int want) {
    if (want <= 0) return want;
    int sh = asb_shell_cap_for_policy(profile_idx, asb_policy_id_of_path(path));
    return (sh > 0 && want > sh) ? sh : want;
}

/* Hand every ceiling the governor holds back to the shell's value. Returns writes done.
 * A path with no shell value stays marked: the shell's own next pass is then the only fix,
 * and that is what the shell does on a profile switch (asb_reconcile.sh). */
static int writer_manual_handback(int profile_idx, asb_state_t state) {
    int writes = 0;
    int ac_states = (state == ASB_STATE_HEAVY || state == ASB_STATE_GAMING ||
                     state == ASB_STATE_SUSTAINED);
    for (int k = 0; k < g_cpu_all_paths_n && k < 16; k++) {
        int held = g_writer_path_held[k];
        if (!held || !g_cpu_all_max_paths[k][0]) continue;
        if (held == 2 && ac_states) continue;
        int sh = asb_shell_cap_for_policy(profile_idx, asb_policy_id_of_path(g_cpu_all_max_paths[k]));
        if (sh <= 0) continue;
        /* Once written it is the shell's value again, whatever a vendor clamp under it reads
         * back as - retrying would only repeat the same write every pass. */
        int live = sysfs_read_int(g_cpu_all_max_paths[k], 0);
        if (live == sh) {
            g_writer_path_held[k] = 0;
        } else if (sysfs_write_int(g_cpu_all_max_paths[k], sh) == 0) {
            g_writer_path_held[k] = 0;
            writes++;
        } else {
            continue;   /* not written: keep it marked, try again on the next pass */
        }
        int slot = g_cpu_all_paths_slot[k];
        if (slot >= 0 && slot <= 2 && g_cpu_max_paths[slot][0] &&
            strcmp(g_cpu_max_paths[slot], g_cpu_all_max_paths[k]) == 0) {
            g_wcache.cpu_max[slot] = 0;
            g_fsm_slot_req_khz[slot] = 0;
        }
    }
    return writes;
}

static const int g_cluster_first_cpu[3] = {0, 6, -1};
static const int g_cluster_n_cpus[3]   = {6, 2,  0};

/* The ceiling a slot ends up with on its own policy (fix186): writer_slot_ceiling (the
 * table snap and the race-to-idle floor) plus the manual-profile clamp - the steps the
 * per-path loop in writer_apply_caps takes. msm_performance must be given THIS number.
 *
 * It was given the value before the floor. msm_performance is a second ceiling (a frequency
 * QoS request) and the kernel takes the lower of the two, so in HEAVY - the one state that
 * registers with it - the prime ran under the profile's raw 1497600 while scaling_max_freq
 * said 1862400: an OP15 Smart capture logged it in 20 of 20 throttle samples, all in HEAVY,
 * as a "vendor" ceiling. HEAVY is app launches and heavy pages; outside a prime-escape
 * burst it was capped harder than MODERATE. */
static int writer_slot_final_max(int slot, int want, int thermal_cap,
                                 int manual_override, int manual_prof_idx) {
    if (want <= 0 || slot < 0 || slot > 2 || !g_cpu_max_paths[slot][0]) return want;
    want = writer_slot_ceiling(slot, want, thermal_cap);
    if (manual_override) want = writer_manual_clamp(manual_prof_idx, g_cpu_max_paths[slot], want);
    return want;
}

/* The ceiling the HEAVY/GAMING/SUSTAINED reassert asks for on a slot (fix191).
 *
 * It registered the FSM rail in msm_performance as it stood - in Battery and Balanced a rail
 * the shell does not use: on an OP15 Balanced has no screen-on cap at all (3628800/4608000)
 * while its rail is 2611200/3974400, and Battery's shell holds 1785600/1747200 over a rail of
 * 1670400/1632000. HEAVY - app launches and heavy pages - was capped harder than ordinary use,
 * the fix186 bug again on the manual profiles: an OP15 Balanced capture's cap_verify found
 * msm_performance holding 2361600 on the main cores, exactly the governor's declared rail.
 *
 * In a manual profile the profile's own ceiling is the reference: HEAVY and GAMING never ask
 * for less than it, SUSTAINED (the cooling state) never for more. Then the steps every other
 * ceiling takes - the table snap and the race-to-idle floor. Smart and Performance own their
 * ceilings and keep their rail. */
static int writer_reassert_target(int slot, int rail, asb_state_t state) {
    if (rail <= 0 || slot < 0 || slot > 2 || !g_cpu_max_paths[slot][0]) return rail;
    int want = rail, top = 0;
    if (!fsm_profile_is_smart && !fsm_profile_is_performance) {
        int prof = fsm_profile_is_battery ? PROFILE_BATTERY : PROFILE_BALANCED;
        int sh = asb_shell_cap_for_policy(prof, asb_policy_id_of_path(g_cpu_max_paths[slot]));
        if (sh > 0) {
            if (state == ASB_STATE_SUSTAINED) want = top = rail < sh ? rail : sh;
            else want = top = rail > sh ? rail : sh;
        }
    }
    int fin = writer_slot_final_max(slot, want, 0, 0, PROFILE_BALANCED);
    /* The race-to-idle floor (40 %) is not a reason to go past the profile's own ceiling:
     * the OP15 Battery prime is 1747200, the floor 1862400. */
    if (top > 0 && fin > top) fin = top;
    return fin;
}

static int writer_apply_caps(const asb_profile_caps_t *caps, int force, asb_state_t state, int thermal_cap) {
    int writes = 0;
    g_writer_apply_had_physical = 0;
    writer_init_paths();
    if (g_asb_cfg.shadow_mode) {
        writer_shadow_record(caps, state, thermal_cap);
        return 0;
    }

    /*
     * CAP OWNERSHIP: for MANUAL profiles (battery/balanced/performance) the shell layer
     * (service.sh apply_screen_aware_caps) is the sole owner of scaling_max/min — it has the
     * correct per-device, screen-aware, 4-cluster caps.
     * The governor must NOT also push its bounds-derived ceiling there, or the two race and
     * you get the contradictory diag values (performance prime stuck at 39-58%, OP12 battery
     * prime > balanced).
     */
    /*
     * manual_cap_skip: in MANUAL battery/balanced the shell owns caps, so the governor stays
     * out (only thermal net pulls down).
     */
    /* fix183: in a manual profile the governor also takes the ceiling during the screen-off
     * cooldown, not only under a thermal cap. The cooldown's own log said "ceilings lowered
     * toward the hw minimum" while an OP15 on Battery held 1785600/1747200 throughout: the
     * clamp was computed and then skipped here. While it overrides, every value is held at or
     * under the profile's own ceiling (writer_manual_clamp); when it stops, the shell's
     * values go back (writer_manual_handback). */
    const int manual_profile  = (!fsm_profile_is_smart && !fsm_profile_is_performance);
    const int manual_prof_idx = fsm_profile_is_battery ? PROFILE_BATTERY : PROFILE_BALANCED;
    const int manual_override = manual_profile && (thermal_cap || g_fsm_cooldown_active);
    /* fix212: while the unlock/launch lift runs on a manual profile the governor borrows the
     * ceilings ABOVE the shell's caps - that is the lift's whole point, so it must not pass
     * writer_manual_clamp. The writes mark the paths held (fix183), and the first pass after
     * the window hands the shell's values back (writer_manual_handback). */
    const int manual_lift     = manual_profile && (g_unlock_lift_now || g_writer_class_lift > 0) &&
                                !thermal_cap && !g_fsm_cooldown_active;
    int manual_replay = 0;
    if (manual_profile && manual_prof_idx == PROFILE_BALANCED && !manual_override && !manual_lift &&
        g_writer_replay_scale > 0 && g_writer_replay_scale < 1000 && state == ASB_STATE_DEEP_IDLE) {
        manual_replay = 1;
        for (int _k = 0; _k < 3; _k++)
            if (g_cpu_max_paths[_k][0] && caps->cpu_max[_k] > 0 &&
                asb_shell_cap_for_policy(PROFILE_BALANCED, asb_policy_id_of_path(g_cpu_max_paths[_k])) <= 0)
                manual_replay = 0;
    }
    int manual_cap_skip = manual_profile && !manual_override && !manual_lift && !manual_replay;
    /* Smart and Performance own every ceiling they write; nothing is waiting to be handed
     * back while one of them runs. */
    if (!manual_profile) memset(g_writer_path_held, 0, sizeof(g_writer_path_held));
    /* Entering a manual profile from any other profile, the new profile's own ceilings go in
     * on every policy - Battery -> Balanced included, where the governor wrote nothing and
     * the Battery caps would otherwise stay. Not at governor start: the shell applies the
     * boot profile itself, and a restarted governor finds the shell's caps already there. */
    {
        static int s_writer_prof_seen = -1;
        int prof_now = fsm_profile_is_smart ? PROFILE_SMART
                     : fsm_profile_is_performance ? PROFILE_PERFORMANCE : manual_prof_idx;
        if (prof_now != s_writer_prof_seen) {
            if (manual_profile && s_writer_prof_seen >= 0) {
                for (int k = 0; k < g_cpu_all_paths_n && k < 16; k++)
                    if (g_cpu_all_max_paths[k][0] && !g_writer_path_held[k]) g_writer_path_held[k] = 1;
            }
            s_writer_prof_seen = prof_now;
        }
    }
    if (manual_cap_skip) {
        /* fix182: hand msm_performance back once the anti-clamp states are over.
         *
         * In battery/balanced the main loop's reassert still registers the FSM rail in
         * msm_performance during HEAVY, GAMING and SUSTAINED (the SUSTAINED rail deepens with
         * temperature - that is the cooling it is there for). The only release lives in the
         * cap path below, which a manual profile never reaches, so the registration outlived
         * the episode: a hidden second ceiling under the shell's own, kept through light use
         * until a Smart session happened to release it. msm_perf_release() is a no-op unless
         * ASB wrote the node last. */
        if (state != ASB_STATE_HEAVY && state != ASB_STATE_GAMING && state != ASB_STATE_SUSTAINED)
            msm_perf_release();
        /* fix183: and the ceilings themselves - a Smart/Performance rail left by a profile
         * switch, a thermal cap or cooldown that has ended, an anti-clamp write. */
        writes += writer_manual_handback(manual_prof_idx, state);
        /* still let GPU / non-cap writes proceed below; just skip CPU caps */
        goto skip_cpu_caps;
    }

    {
        /*
         * Gaming cool-clamp: the smart curve can declare up to ~3 GHz during the GAMING state,
         * but the vendor PowerHAL clamps the actual clock to ~2.2 GHz regardless — so the
         * higher request buys no FPS and only drives brief high-OPP voltage excursions (extra
         * heat + drain).
         * Cap the declared scaling_max at a sane gaming ceiling so we never ask higher than
         * the vendor will honour.
         */
        /* Not in Performance (test38). The premise is a vendor PowerHAL holding the clock near
         * 2.2 GHz, and in Performance cpu_vendor_unlock=perf hands those vendor ceilings back to
         * the hardware maximum - so 2400000 became ASB's own cut: every cluster of a Snapdragon
         * 8 Elite at 2.4 GHz in GAMING, the prime at about 56 % of its 4.32 GHz, below the MODERATE
         * rail of the same profile. The thermal overlay, the hot guard and the kernel's and
         * vendor's thermal limits still bound GAMING there. Other profiles are unchanged. */
        const int gaming_ceiling = fsm_profile_is_performance ? 0 : g_asb_cfg.gaming_cpu_max_ceiling_khz;
        int cmax[3];
        for (int _k = 0; _k < 3; _k++) {
            cmax[_k] = caps->cpu_max[_k];
            if (state == ASB_STATE_GAMING && gaming_ceiling > 0
                && cmax[_k] > gaming_ceiling) {
                cmax[_k] = gaming_ceiling;
            }
            if ((manual_replay || (manual_lift && g_writer_class_lift > 0 && !g_unlock_lift_now)) &&
                cmax[_k] > 0 && g_cpu_max_paths[_k][0]) {
                long _sh = asb_shell_cap_for_policy(manual_prof_idx, asb_policy_id_of_path(g_cpu_max_paths[_k]));
                if (manual_replay) {
                    cmax[_k] = (int)(_sh * g_writer_replay_scale / 1000);
                } else {
                    long _want = (long)g_cpu_slot_hwmax[_k] * g_writer_class_lift / 100;
                    long _base = _sh > 0 ? _sh : (long)cmax[_k];
                    cmax[_k] = (int)(_base > _want ? _base : _want);
                }
            }
        }
        /* Snap BEFORE anything is compared or written.
         *
         * The snap used to happen further down, inside the per-path loop, so the
         * msm_performance path below wrote the raw computed value: a full day of logs shows
         * every single cap landing off-table - 1925001, 2283401, 2128230. cpufreq rounds a
         * request UP to the next real step, so each of those caps came out weaker than the
         * one the governor decided on, by as much as 155 MHz. That is why the phone sat at
         * 82 degC through a 297-minute session while the log insisted it was capping.
         *
         * Snapping here also makes the cache honest: it stores the value the kernel will
         * actually hold, so the next tick compares like with like instead of seeing a
         * change that never happened. */
        for (int _s = 0; _s < 3; _s++) {
            if (cmax[_s] <= 0 || !g_cpu_max_paths[_s][0]) continue;
            int _si = -1;
            for (int k = 0; k < g_cpu_all_paths_n && k < 16; k++) {
                if (g_cpu_all_max_paths[k][0] &&
                    strcmp(g_cpu_all_max_paths[k], g_cpu_max_paths[_s]) == 0) { _si = k; break; }
            }
            if (_si >= 0) cmax[_s] = (int)cpu_snap_freq(_si, (long)cmax[_s]);
        }

        int c0_target = -1, c1_target = -1;
        int c0_changed = 0, c1_changed = 0;
        if (g_cpu_max_paths[0][0] && (force || cmax[0] != g_wcache.cpu_max[0])) {
            c0_target = cmax[0]; c0_changed = 1;
        }
        if (g_cpu_max_paths[1][0] && (force || cmax[1] != g_wcache.cpu_max[1])) {
            c1_target = cmax[1]; c1_changed = 1;
        }
        if (c0_changed || c1_changed) {
            int use_msm = msm_perf_check() &&
                          (!g_asb_cfg.msm_perf_boost_only ||
                           ((state == ASB_STATE_HEAVY || state == ASB_STATE_GAMING) && !thermal_cap));
            if (use_msm) {
                /* The final per-slot ceilings, as scaling_max_freq gets them (fix186). */
                int msm_c0 = (c0_target > 0)
                    ? writer_slot_final_max(0, c0_target, thermal_cap, manual_override, manual_prof_idx)
                    : g_msm_cur_max[0];
                int msm_c1 = (c1_target > 0)
                    ? writer_slot_final_max(1, c1_target, thermal_cap, manual_override, manual_prof_idx)
                    : g_msm_cur_max[1];
                int msm_c2 = (cmax[2] > 0)
                    ? writer_slot_final_max(2, cmax[2], thermal_cap, manual_override, manual_prof_idx) : 0;
                msm_perf_write_caps(msm_c0, msm_c1, msm_c2);
            } else {
                msm_perf_release();
            }
        }
        /* A state change is owed to every slot until that slot is written (see the ten-second
         * hold below). */
        static int _cm_last_state = -1;
        static int _cm_state_moved[3] = {0,0,0};
        if (_cm_last_state != (int)state) {
            _cm_last_state = (int)state;
            _cm_state_moved[0] = _cm_state_moved[1] = _cm_state_moved[2] = 1;
        }
        for (int i = 0; i < 3; i++) {
            if (!g_cpu_max_paths[i][0]) continue;
            /* An unmanaged slot (0) is given back, not left where ASB last put it (fix181).
             * 0 means "ASB holds nothing here" - a Balanced or Performance prime on a 3/4-
             * cluster part - and skipping the slot kept the ceiling an earlier state or profile
             * had written: an OP12 leaving Smart for Balanced would keep its prime at Smart's 62%. Once,
             * to the hardware maximum; the vendor's own lower ceiling still wins in the kernel. */
            if (cmax[i] <= 0) {
                if (g_wcache.cpu_max[i] > 0) {
                    int _rel = g_cpu_slot_hwmax[i];
                    if (manual_override) _rel = writer_manual_clamp(manual_prof_idx, g_cpu_max_paths[i], _rel);
                    if (_rel > 0 && writer_write_int_confirmed((asb_write_node_t)(ASB_WRITE_CPU_MAX0 + i),
                                                               g_cpu_max_paths[i], _rel) == 0)
                        writes++;
                    g_wcache.cpu_max[i] = 0;
                    g_fsm_slot_req_khz[i] = 0;
                }
                continue;
            }
            /* Snap to this cluster's own table before comparing against the cache: caching
             * the unsnapped value would make every tick look like a change, and the log
             * would show a write that the kernel then silently altered. */
            if (cmax[i] > 0) {
                int _snap_idx = -1;
                for (int k = 0; k < g_cpu_all_paths_n && k < 16; k++) {
                    if (g_cpu_all_max_paths[k][0] &&
                        strcmp(g_cpu_all_max_paths[k], g_cpu_max_paths[i]) == 0) {
                        _snap_idx = k; break;
                    }
                }
                if (_snap_idx >= 0) {
                    cmax[i] = (int)cpu_snap_freq(_snap_idx, (long)cmax[i]);
                    cmax[i] = cpu_floor_ceiling(_snap_idx, cmax[i], thermal_cap);
                }
                if (manual_override)
                    cmax[i] = writer_manual_clamp(manual_prof_idx, g_cpu_max_paths[i], cmax[i]);
            }
            /* Reassert only when the live ceiling was raised above ASB's requested
             * bound. A lower vendor ceiling is already energy-safe and is accepted by
             * writer_write_int_confirmed() as cooperative ownership rather than conflict. */
            int live_max = sysfs_read_int(g_cpu_max_paths[i], 0);
            /* Ignore a ceiling that moved by less than one meaningful step.
             *
             * The ladder is recomputed every tick from a temperature that wanders by a
             * couple of degrees, so the target drifts between adjacent OPP steps without
             * the state ever changing. A field trace shows 34 ceiling changes with a mean
             * temperature delta of 3.1 C behind them, cycling 1785600 -> 1440000 ->
             * 1785600 inside the same phase.
             *
             * Each of those is a write, a governor re-plan, and a cluster ramping to a new
             * ceiling for a few seconds before the next tick moves it back - which costs
             * more than either ceiling saves.
             *
             * 3% of the current value is below one OPP step on every table in this fleet,
             * so a real ladder move always passes; only the jitter is filtered. force and
             * thermal emergencies bypass it entirely. */
            /* A 3% band was the first idea and it does not work: the observed churn is
             * between REAL adjacent OPP steps - 1785600 to 1440000 and back - which any
             * value-based filter has to let through, because a genuine ladder move looks
             * identical.
             *
             * What separates them is time. A ladder move follows a state change and then
             * holds; jitter reverses within seconds. So the guard is a minimum interval
             * between ceiling writes for the same slot while the FSM state has not moved.
             *
             * 10 s is longer than the observed reversal and far shorter than any real
             * workload phase. State changes and thermal caps bypass it, so responsiveness
             * where it matters is untouched.
             *
             * Each slot has a bypass of its own: with one for all three the first slot written
             * used it up, and the clusters that draw the UI kept the previous state's ceiling
             * for the rest of their ten seconds.
             */
            static time_t _cm_last_ts[3]  = {0,0,0};
            time_t _cm_now = time(NULL);
            int _cm_moved = _cm_state_moved[i] || (thermal_cap != 0) ||
                            (g_wcache.cpu_max[i] <= 0) ||
                            (_cm_now - _cm_last_ts[i] >= 10) ||
                            (_cm_now < _cm_last_ts[i]);   /* the wall clock was set back */

            if (force || (cmax[i] != g_wcache.cpu_max[i] && _cm_moved) ||
                (live_max > 0 && live_max > cmax[i])) {
                if (cmax[i] <= 0) continue;
                _cm_last_ts[i] = _cm_now;
                _cm_state_moved[i] = 0;
                if (writer_write_int_confirmed((asb_write_node_t)(ASB_WRITE_CPU_MAX0 + i),
                                               g_cpu_max_paths[i], cmax[i]) == 0) {
                    g_wcache.cpu_max[i] = cmax[i];
                    /* The prime escape compares the live ceiling with this (fix126). */
                    g_fsm_slot_req_khz[i] = cmax[i];
                    writes++;
                    int _hk = writer_all_path_index(g_cpu_max_paths[i]);
                    if (_hk >= 0) g_writer_path_held[_hk] = 1;   /* fix183 */
                }
            }
        }
    }
    /*
     * EXTRA CLUSTERS: on SoCs with more physical clusters than logical slots (OP12 pineapple:
     * 4 policies vs 3 slots), apply each slot's max-cap to every physical cluster that belongs
     * to that slot but isn't one of the 3 representative paths above.
     * Without this, OP12's second big cluster (policy2 or policy5 — whichever wasn't picked as
     * the slot-1 rep) keeps the stock/pinned max and the phone stays sluggish in battery mode.
     */
    for (int j = 0; j < g_cpu_all_paths_n; j++) {
        if (!g_cpu_all_max_paths[j][0]) continue;
        int slot = g_cpu_all_paths_slot[j];
        if (slot < 0 || slot > 2) continue;
        /* skip the 3 representative paths — already handled above */
        if (g_cpu_max_paths[slot][0] &&
            strcmp(g_cpu_all_max_paths[j], g_cpu_max_paths[slot]) == 0) continue;
        int target = caps->cpu_max[slot];
        /* same gaming cool-clamp as the representative paths above (not in Performance) */
        if (state == ASB_STATE_GAMING && !fsm_profile_is_performance &&
            g_asb_cfg.gaming_cpu_max_ceiling_khz > 0
            && target > g_asb_cfg.gaming_cpu_max_ceiling_khz) {
            target = g_asb_cfg.gaming_cpu_max_ceiling_khz;
        }
        if (target <= 0) continue;
        /* Snap to a step this cluster actually has, downwards. Writing an arbitrary number
         * lets the kernel round it up, which quietly loosens the cap. */
        target = (int)cpu_snap_freq(j, (long)target);
        /* Last gate before the value reaches the kernel. */
        target = cpu_floor_ceiling(j, target, thermal_cap);
        if (manual_override)
            target = writer_manual_clamp(manual_prof_idx, g_cpu_all_max_paths[j], target);
        int cur = sysfs_read_int(g_cpu_all_max_paths[j], 0);
        if (force || cur != target) {
            if (sysfs_write_int(g_cpu_all_max_paths[j], target) == 0) {
                writes++;
                g_writer_path_held[j] = 1;   /* fix183 */
            }
        }
    }
    /* The minimum is maintained even while a thermal cap is active.
     *
     * This whole block used to be skipped when thermal_cap was set, on the reasoning that
     * the cap owns the frequencies. But skipping it leaves the PREVIOUS minimum in place -
     * so when the cap drops the maximum, the module is left asking for a floor above its
     * own ceiling. A field capture shows exactly that: min_written=17 against max_written=9
     * throughout SUSTAINED, with min_overridden=1 on every sample and 66 recorded
     * "vendor overrides" that were nothing of the kind - the kernel clamping an impossible
     * request, and the module logging its own contradiction as somebody else's doing.
     *
     * Two costs. The audit becomes noise, hiding the real overrides among the phantom
     * ones. And a floor left high during thermal throttling is a floor asking the phone to
     * stay fast in the one state whose entire job is to cool it down.
     */
    {
        for (int i = 0; i < 3; i++) {
            if (!g_cpu_min_paths[i][0]) continue;
            int want_min = caps->cpu_min[i];
            /* Smart's floor is "the cluster's lowest OPP" whatever the profile table says,
             * and the profile tables carry no prime-slot floor at all (cpu_min[2] = 0). So
             * on a part where the prime has its own slot (OnePlus 12 / Ace 5, policy7) the
             * floor was never written or repaired: a field OP12 diag shows policy7 at
             * min=672000 against a lowest OPP of 480000 - "smart minimum: WARN" - while the
             * other three clusters sat at their lowest step. A raised floor on the core
             * that clocks highest is the costliest one to leave in place. */
            int _smart_floor = (fsm_profile_is_smart && state <= ASB_STATE_SUSTAINED);
            if (want_min <= 0 && !_smart_floor) continue;
            /* Clamp against what WE are asking for, and against what is actually there.
             *
             * Reading only the current sysfs value has two holes. If the min is written
             * before the max in the same pass, the value read is last tick's. And if the
             * vendor has just clamped the max down, the min gets pinned to the vendor's
             * number rather than to ours - so the module ends up requesting a floor it
             * never chose.
             *
             * A field capture after the first fix still shows min_written=17 against
             * max_written=14: better than 66 phantom overrides, but the contradiction is
             * still there. Taking the lower of the two removes it in both directions.
             */
            int cur_max = sysfs_read_int(g_cpu_max_paths[i], 0);
            int own_max = caps->cpu_max[i];
            int lim = 0;
            if (own_max > 0) lim = own_max;
            if (cur_max > 0 && (lim == 0 || cur_max < lim)) lim = cur_max;
            if (lim > 0 && want_min > lim)
                want_min = lim;
            /* Snap after clamping, so the floor is a step this cluster actually has -
             * otherwise the kernel rounds it up and undoes the clamp we just applied. */
            {
                int _mi = -1;
                for (int k = 0; k < g_cpu_all_paths_n && k < 16; k++) {
                    if (g_cpu_all_max_paths[k][0] &&
                        strcmp(g_cpu_all_max_paths[k], g_cpu_max_paths[i]) == 0) { _mi = k; break; }
                }
                if (_mi >= 0) {
                    /* In Smart, a profile-derived minimum is an energy regression whenever
                     * the state is not HEAVY/GAMING: the scheduler can still request a high
                     * OPP immediately, while a 6-core little policy otherwise stays pinned at
                     * its Balanced floor during feeds, video decode and sustained cooldown.
                     * Use each physical policy's real lowest OPP; manual profiles and
                     * HEAVY/GAMING keep their requested floors unchanged. */
                    if (fsm_profile_is_smart && state <= ASB_STATE_SUSTAINED) {
                        long smart_opp = cpu_lowest_opp(_mi);
                        if (smart_opp > 0) want_min = (int)smart_opp;
                    } else {
                        want_min = (int)cpu_snap_freq(_mi, (long)want_min);
                    }
                }
            }
            if (want_min <= 0) continue;   /* Smart floor wanted but no OPP table */

            /* Re-clamp against the ceiling as it is NOW, after snapping.
             *
             * The ceiling clamp above runs before the OPP snap and before the Smart
             * branch, and the Smart branch overwrites want_min outright - so whatever
             * the clamp decided is gone by the time the value is written. Worse, the
             * ceiling itself moves: the vendor pinned policy6 to 1747200 of a 4608000
             * hardware maximum mid-session, and a minimum computed a moment earlier was
             * suddenly above it.
             *
             * The kernel refuses a scaling_min_freq above scaling_max_freq and writes
             * what fits, so the readback never matches and every such write was logged
             * FAIL: eight of them in one report, from a kernel behaving correctly.
             *
             * One extra read per cluster per write, on a path that only runs when the
             * value actually changed. */
            if (want_min > 0) {
                int _now_max = sysfs_read_int(g_cpu_max_paths[i], 0);
                /* Clamp to the ceiling itself: it is already a valid OPP, because the
                 * kernel only ever reports a step that exists. No snap needed, and the
                 * cluster index the snap helper wants is scoped to the block above. */
                if (_now_max > 0 && want_min > _now_max) want_min = _now_max;
            }
            /* Compare against what is ON THE DEVICE, not against our own cache.
             *
             * The max path a few lines up reads sysfs and rewrites whenever reality has
             * drifted. The min path only checked the cache: if our wanted value had not
             * changed, no write happened - so a floor raised by the vendor stayed raised
             * indefinitely, because from the cache's point of view nothing was wrong.
             *
             * A field capture shows policy0 at min=1785600 against a profile floor of
             * 307200 and a governor ceiling of 1190400. Six cores pinned near 1.8 GHz with
             * the screen off is not a cap failing to hold - it is a floor nobody put back,
             * and it costs more than any ceiling can save.
             */
            int cur_min = sysfs_read_int(g_cpu_min_paths[i], 0);
            if (force || want_min != g_wcache.cpu_min[i] ||
                (cur_min > 0 && cur_min != want_min)) {
                if (writer_write_int_confirmed((asb_write_node_t)(ASB_WRITE_CPU_MIN0 + i),
                                               g_cpu_min_paths[i], want_min) == 0) {
                    g_wcache.cpu_min[i] = want_min;
                    writes++;
                }
            }
        }
        /* EXTRA CLUSTERS min-freq: same idea for the min cap. */
        for (int j = 0; j < g_cpu_all_paths_n; j++) {
            if (!g_cpu_all_min_paths[j][0]) continue;
            int slot = g_cpu_all_paths_slot[j];
            if (slot < 0 || slot > 2) continue;
            if (g_cpu_min_paths[slot][0] &&
                strcmp(g_cpu_all_min_paths[j], g_cpu_min_paths[slot]) == 0) continue;
            int want_min = caps->cpu_min[slot];
            if (want_min <= 0 && !(fsm_profile_is_smart && state <= ASB_STATE_SUSTAINED)) continue;
            int cur_max = sysfs_read_int(g_cpu_all_max_paths[j], 0);
            if (cur_max > 0 && want_min > cur_max) want_min = cur_max;
            if (fsm_profile_is_smart && state <= ASB_STATE_SUSTAINED) {
                long smart_opp = cpu_lowest_opp(j);
                if (smart_opp > 0) want_min = (int)smart_opp;
            } else {
                want_min = (int)cpu_snap_freq(j, (long)want_min);
            }
            if (want_min <= 0) continue;
            /* Re-clamp after the branch, as the primary path already does.
             *
             * The ceiling clamp four lines up runs BEFORE the Smart branch overwrites
             * want_min, so on this path it was decorative: whatever the branch produced
             * went to the kernel unchecked. Same defect, same fix - the primary path got
             * it when a report showed eight FAILs for a minimum above the live ceiling;
             * this secondary path for the remaining policies was missed then. */
            {
                int _now_max = sysfs_read_int(g_cpu_all_max_paths[j], 0);
                if (_now_max > 0 && want_min > _now_max) want_min = _now_max;
            }
            if (force || sysfs_read_int(g_cpu_all_min_paths[j], 0) != want_min) {
                if (sysfs_write_int(g_cpu_all_min_paths[j], want_min) == 0)
                    writes++;
            }
        }
    }

skip_cpu_caps: ;
    writer_discover_gpu_paths();
    long hw_max = writer_gpu_hw_max();
    long gmax = hw_max * caps->gpu_max_pct / 100;
    long gmin = hw_max * caps->gpu_min_pct / 100;

    int gpu_vendor_backoff = gpu_vendor_override_backoff_active();
    int _gmax_pl_this_tick = -1;   /* pwrlevel ceiling written on this pass, for the re-check below */
    /* The ceiling, like the floor below, is checked against the device (Hz devfreq only).
     * It was written only when the wanted percent changed, so a lower max_freq left by
     * another writer - the shell's compounding profile cap (gpu_cap lease 160000000 on an
     * Adreno 830 whose table tops at 1100000000) - stayed through every profile switch whose
     * percent happened to match. Only a ceiling BELOW ours is put back, at most every 30 s:
     * a vendor or thermal limit still wins inside the kernel (devfreq QoS), this only renews
     * ASB's own request. */
    int _gpu_max_drifted = 0;
    if (!g_gpu_uses_pwrlevel && g_gpu_max_path[0] && g_gpu_freq_table_len > 0 &&
        caps->gpu_max_pct > 0 && caps->gpu_max_pct == g_wcache.gpu_max_pct) {
        static time_t _gmd_ts = 0;
        time_t _gmd_now = time(NULL);
        if (_gmd_ts == 0 || _gmd_now < _gmd_ts || _gmd_now - _gmd_ts >= 30) {
            _gmd_ts = _gmd_now;
            long _want_eff = 0;
            for (int k = 0; k < g_gpu_freq_table_len; k++)
                if (g_gpu_freq_table[k] <= gmax && g_gpu_freq_table[k] > _want_eff)
                    _want_eff = g_gpu_freq_table[k];
            long _cur_gmax = sysfs_read_long(g_gpu_max_path, -1);
            if (_want_eff > 0 && _cur_gmax > 0 && _cur_gmax < _want_eff) _gpu_max_drifted = 1;
        }
    } else if (g_gpu_uses_pwrlevel && g_gpu_max_path[0] && caps->gpu_max_pct > 0 &&
               caps->gpu_max_pct == g_wcache.gpu_max_pct) {
        /* L12: the pwrlevel twin. Only a FASTER ceiling (a lower index) than ASB's is put back,
         * at most every 30 s, and never one that thermal_pwrlevel explains - a slower vendor
         * or thermal level always stays. */
        static time_t _gpd_ts = 0;
        time_t _gpd_now = time(NULL);
        if (_gpd_ts == 0 || _gpd_now < _gpd_ts || _gpd_now - _gpd_ts >= 30) {
            _gpd_ts = _gpd_now;
            int _want_pl = gpu_hz_to_pwrlevel_max(gmax);
            long _cur_pl = sysfs_read_long(g_gpu_max_path, -1);
            int _thr_pl = gpu_thermal_pwrlevel_last();
            if (_want_pl >= 0 && _cur_pl >= 0 && _cur_pl < _want_pl && !(_thr_pl >= _want_pl))
                _gpu_max_drifted = 1;
        }
    }
    if (!gpu_vendor_backoff && (force || caps->gpu_max_pct != g_wcache.gpu_max_pct || _gpu_max_drifted)) {
        int gpu_ok = 0;
        if (g_gpu_max_path[0]) {
            if (g_gpu_uses_pwrlevel) {
                /*
                 * Translate target Hz into pwrlevel index.
                 */
                int pl = gpu_hz_to_pwrlevel_max(gmax);
                /* -1 means the table is unknown: skip rather than guess. Counted as ok so
                 * the caller does not treat an intentional skip as a write failure. */
                if (pl < 0) {
                    gpu_ok = 1;
                } else {
                    gpu_ok = (sysfs_write_int(g_gpu_max_path, pl) == 0);
                    if (gpu_ok) { g_wcache.last_max_pwrlevel_written = pl; _gmax_pl_this_tick = pl; }
                }
            } else {
                gpu_ok = (sysfs_write_long(g_gpu_max_path, gmax) == 0);
            }
        }
        if (!gpu_ok) {
            /* Log once per transition — helps diagnose stale paths without flooding */
            FILE *ef = fopen("/dev/.asb/write_errors", "a");
            if (ef) {
                fprintf(ef, "FAIL gpu_max path=%s val=%ld mode=%s discovered=%d\n",
                        g_gpu_max_path[0] ? g_gpu_max_path : "(none)", gmax,
                        g_gpu_uses_pwrlevel ? "pwrlevel" : "hz",
                        g_gpu_paths_ready);
                fclose(ef);
            }
        }
        /* Cache the value only when the write actually landed.
         *
         * This recorded the request unconditionally, so a failed write - stale sysfs path
         * after a GPU driver reload, a permission change, a node that moved between ROM
         * versions - was remembered as done. The next tick then compared equal and skipped
         * the write, and the module never tried again: one line in write_errors and silence
         * for the rest of the boot, with the GPU running uncapped while the state file
         * cheerfully reported the cap.
         *
         * Same rule the CPU path already follows, and the same rule that cost us three
         * rounds of diagnosis elsewhere: never record an intention as an outcome.
         */
        if (gpu_ok) {
            g_wcache.gpu_max_pct = caps->gpu_max_pct;
            writes++;
        }
    }
    /* Same fix as the CPU floor: check the device, not only the cache.
     *
     * On Adreno a HIGHER pwrlevel index is a LOWER frequency, so writing 17 asks for the
     * slowest step. A capture shows min_written=17 with min_observed=9 in 43 of 60
     * samples: the vendor raises the GPU floor and ASB never puts it back, because from
     * the cache's point of view its own wanted value never changed.
     *
     * A GPU floor stuck three steps too high is a constant power draw for work nobody
     * asked for - and unlike a ceiling it applies when the phone is doing nothing.
     */
    int _gpu_min_drifted = 0;
    if (g_gpu_min_path[0]) {
        int _cur_gmin = sysfs_read_int(g_gpu_min_path, -1);
        if (_cur_gmin >= 0 && g_wcache.gpu_min_written >= 0 &&
            _cur_gmin != g_wcache.gpu_min_written)
            _gpu_min_drifted = 1;
    }
    if (!gpu_vendor_backoff && (force || caps->gpu_min_pct != g_wcache.gpu_min_pct || _gpu_min_drifted)) {
        int _gmin_ok = 0;
        if (g_gpu_min_path[0]) {
            if (g_gpu_uses_pwrlevel) {
                /* min_pwrlevel is the LOWEST-frequency level allowed; larger index = lower freq.
                 * For a min Hz target, find the largest index whose freq >= target. */
                int pl = gpu_hz_to_pwrlevel_min(gmin);
                if (sysfs_write_int(g_gpu_min_path, pl) == 0) {
                    _gmin_ok = 1;
                    g_wcache.gpu_min_written = pl;
                    g_wcache.last_min_pwrlevel_written = pl;
                }
            } else {
                _gmin_ok = (sysfs_write_long(g_gpu_min_path, gmin) == 0);
            }
        }
        /* Same rule as the maximum above: a request that did not land must not be
           cached as done, or the comparison next tick skips the retry. */
        if (_gmin_ok) {
            g_wcache.gpu_min_pct = caps->gpu_min_pct;
            writes++;
        }
    }
    /* Ceiling first, floor second is the wrong order when the ceiling goes DOWN past the
     * floor the GPU holds right now.
     *
     * KGSL will not let max_pwrlevel sit below min_pwrlevel (a higher index is a lower
     * clock): a ceiling of 17 written while the floor is 8 lands as 8. The floor write that
     * follows then succeeds, and the pair ends as max=8 min=17 - our own ceiling undone by
     * our own write order. gpu_check_vendor_override() saw max_written=17 observed=8 on the
     * next tick, called it a vendor override and held every GPU write for 15 s. Field OP15:
     * max_overrides=323 backoffs=492 in one evening, the readings matching this sequence
     * exactly (written 17/observed 8 and written 12/observed 9, floor 17 = 17).
     *
     * Once the floor is where we want it, put the ceiling back - only when the pair is now
     * consistent, so a genuine vendor floor above our ceiling is left alone. */
    if (_gmax_pl_this_tick >= 0 && g_gpu_uses_pwrlevel && g_gpu_max_path[0]) {
        int _gmax_now = sysfs_read_int(g_gpu_max_path, -1);
        if (_gmax_now >= 0 && _gmax_now != _gmax_pl_this_tick) {
            int _gmin_now = g_gpu_min_path[0] ? sysfs_read_int(g_gpu_min_path, -1) : -1;
            if (_gmin_now < 0 || _gmin_now >= _gmax_pl_this_tick)
                (void)sysfs_write_int(g_gpu_max_path, _gmax_pl_this_tick);
        }
    }

    writer_ravg_observe(force);
    if (!g_ravg_rom_owned && caps->ravg_ticks > 0 &&
        (force || caps->ravg_ticks != g_wcache.ravg_ticks)) {
        if (writer_write_int_confirmed(ASB_WRITE_WALT_RAVG, WALT_RAVG_PATH,
                                       caps->ravg_ticks) == 0) {
            g_wcache.ravg_ticks = caps->ravg_ticks;
            g_ravg_last_seen = caps->ravg_ticks;
            writes++;
        }
    }
    if (force || caps->idle_enough != g_wcache.idle_enough) {
        if (writer_write_int_confirmed(ASB_WRITE_WALT_IDLE, WALT_IDLE_PATH,
                                       caps->idle_enough) == 0) {
            g_wcache.idle_enough = caps->idle_enough;
            writes++;
        }
    }

    /* While the camera guard holds these open, a cap change must not write them
     * back down -- otherwise the very next tick undoes the guard. */
    if (!g_cam_guard_on) {
        /* Compare against the device, not only against our own cache.
         *
         * Same asymmetry that was fixed for the frequency floors: the cache only knows
         * what WE last decided, so anything that moves these behind our back stays moved
         * until our wanted value happens to change.
         *
         * The boot path makes that permanent rather than transient. Since the legacy shell
         * convergence became opt-in, nothing writes the uclamp tiers at boot except this
         * writer - and if its first tick computes the same value it already has cached, no
         * write is issued at all. A capture shows the result: top-app uclamp.max=0.00 with
         * foreground, background and system-background all at "max" - every tier at ROM
         * stock, an hour after boot, with the governor running and reporting the profile
         * applied. The scheduler was forbidden from asking for performance for the app on
         * screen while background work had no ceiling at all.
         *
         * Reading four sysfs files per tick is cheap next to being wrong for an hour.
         */
        /* Record the request itself, before anything can skip or fail it.
         *
         * The first version of this read g_wcache, which is only updated on a SUCCESSFUL
         * write - so a tier that never got written reported 0, which is exactly the case
         * the field was added to explain. It has to be captured on the way in. */
        /* Never write 0 to a uclamp ceiling, whatever the caller computed.
         *
         * A zero ceiling means the task may request no CPU at all. The Smart bounds shipped
         * with unblended uclamp fields for a release, so every tick asked for 0 and the
         * writer applied it faithfully - status:applied, failures:0, and a phone that felt
         * slow with nothing in the report to explain why.
         *
         * The bounds are fixed, but this is the layer that touches the kernel, and a caller
         * bug should not reach it. Zero is never a legitimate ceiling here - it is always
         * either an uninitialised struct or an arithmetic slip. */
        /* Skip the write instead of pushing a zero ceiling to the kernel. asb_log is not
           reachable from this header, so the refusal is silent here - the state file still
           shows the requested value, which is where the caller bug is visible. */
        if (caps->uclamp_top_max <= 0 || caps->uclamp_bg_max <= 0) return 0;
        g_ucl_want_top = caps->uclamp_top_max;
        g_ucl_want_bg  = caps->uclamp_bg_max;

        int _ucl_top_now = uclamp_read_pct(UCLAMP_TOP_MAX, -1);
        int _ucl_drift = (_ucl_top_now >= 0 && _ucl_top_now != g_wcache.uclamp_top_max);
        /* Stop re-asserting a top-app ceiling that something else owns.
         *
         * A capture shows the shape of a fight nobody wins: uclamp_top rewritten 129
         * times an hour - one per 30 s re-assert pass - while the live node still read 85
         * against our 51. The OEM boost framework puts its value back between our writes,
         * so every pass costs a write and changes nothing for more than a moment.
         *
         * Five losses in a row is the same bar the background nodes use. The cooloff is
         * shorter (5 min against 10) because this node matters for responsiveness: if the
         * other writer stops, ASB should take the ceiling back quickly. A genuine cap
         * change still writes immediately; only the drift path backs off.
         */
        if (_ucl_drift && caps->uclamp_top_max == g_wcache.uclamp_top_max) {
            asb_write_health_t *_htop = &g_write_health[ASB_WRITE_UCL_TOP];
            time_t _tp_now = time(NULL);
            if (_htop->retry_at > _tp_now) _ucl_drift = 0;
            else if (++_htop->drift_rewrites >= 5) {
                _htop->retry_at = _tp_now + 300;
                _htop->drift_rewrites = 0;
                snprintf(_htop->status, sizeof(_htop->status), "%s", "foreign_owner");
                _ucl_drift = 0;
            }
        }
        if (force || _ucl_drift || caps->uclamp_top_max != g_wcache.uclamp_top_max) {
            if (writer_write_int_confirmed(ASB_WRITE_UCL_TOP, UCLAMP_TOP_MAX,
                                           caps->uclamp_top_max) == 0) {
                g_wcache.uclamp_top_max = caps->uclamp_top_max;
                writes++;
            }
        }
        int _ucl_bg_now = uclamp_read_pct(UCLAMP_BG_MAX, -1);
        /* system-background drifts on its own, and twice as often.
         *
         * Both nodes are written together but only the background one was ever checked,
         * so a system-background value that moved while background stayed put was left
         * wrong until some cap change happened to rewrite it. The ledger shows the shape
         * of it: uclamp_bg 33 writes against uclamp_sybg 62 in the same capture - the
         * extra 29 are the times the pair was rewritten for bg's sake and sybg turned out
         * to be the one that was actually stale. */
        int _ucl_sybg_now = uclamp_read_pct(UCLAMP_SYBG_MAX, -1);
        /* Stop chasing a background node that something else keeps resetting.
         *
         * The write ledger is dominated by these two: uclamp_bg and uclamp_sybg at ~110
         * writes/h each, against 44 for the busiest CPU node. They are not failing - the
         * framework rewrites cgroup uclamp whenever processes move between groups, so the
         * value is legitimately reset, we legitimately put it back, and neither side is
         * wrong. But re-asserting a background clamp 110 times an hour buys nothing: the
         * tasks under it are background by definition.
         *
         * After 5 consecutive drift rewrites the node is left alone for 10 minutes. A
         * genuine cap change still writes immediately - the backoff only suppresses the
         * drift path - and any write that finds the value already correct clears it. */
        int _ucl_bg_drift = (_ucl_bg_now >= 0 && _ucl_bg_now != g_wcache.uclamp_bg_max);
        if (_ucl_bg_drift && caps->uclamp_bg_max == g_wcache.uclamp_bg_max) {
            asb_write_health_t *_hbg = &g_write_health[ASB_WRITE_UCL_BG];
            if (_hbg) {
                time_t _ucl_now = time(NULL);
                if (_hbg->retry_at > _ucl_now) _ucl_bg_drift = 0;
                else if (++_hbg->drift_rewrites >= 5) {
                    _hbg->retry_at = _ucl_now + 600;
                    _hbg->drift_rewrites = 0;
                    _ucl_bg_drift = 0;
                }
            }
        }
        /* Compare against what we actually write here, not against the background value.
         *
         * Since the screen-on floor below, this node's target differs from uclamp_bg -
         * so checking it against the bg cache would report drift on every single pass and
         * rewrite the node forever. The expected value has to be computed the same way in
         * both places. */
        int _sybg_expect = g_wcache.uclamp_bg_max;
        if (fsm_screen_is_on && _sybg_expect >= 0 &&
            _sybg_expect < ASB_BALANCED_FLOOR_UCLAMP_TOP)
            _sybg_expect = ASB_BALANCED_FLOOR_UCLAMP_TOP;
        int _ucl_sybg_drift = (_ucl_sybg_now >= 0 && _ucl_sybg_now != _sybg_expect);
        /* A screen change is a new target, not drift.
         *
         * The floor makes this node's target follow the screen, so every screen-on and
         * screen-off moves the expected value while the node still holds the old one. On
         * the drift path that looked exactly like the framework resetting the node: it
         * counted toward the 5-rewrite backoff, and the counter is never cleared for
         * uclamp nodes (the already_set fast path skips them). With ~100 screen cycles a
         * day the node went into its 10-minute backoff every few cycles - and a backoff
         * that starts right after screen-on leaves system-background at the low ceiling,
         * which is the dropped-refresh-rate case the floor was added to fix.
         *
         * So a flip is written straight away, bypasses the backoff and is not counted.
         * Only a change with the screen state unchanged is drift. */
        static int s_sybg_screen = -1;
        int _sybg_flip = (s_sybg_screen != (fsm_screen_is_on ? 1 : 0));
        if (_sybg_flip) _ucl_sybg_drift = 0;
        if (_ucl_sybg_drift && caps->uclamp_bg_max == g_wcache.uclamp_bg_max) {
            /* Same backoff as the background node: a value something else keeps resetting
             * is not worth chasing every pass. */
            asb_write_health_t *_hsy = &g_write_health[ASB_WRITE_UCL_SYBG];
            time_t _sy_now = time(NULL);
            if (_hsy->retry_at > _sy_now) _ucl_sybg_drift = 0;
            else if (++_hsy->drift_rewrites >= 5) {
                _hsy->retry_at = _sy_now + 600;
                _hsy->drift_rewrites = 0;
                _ucl_sybg_drift = 0;
            }
        }
        if (force || _ucl_bg_drift || _ucl_sybg_drift || _sybg_flip ||
            caps->uclamp_bg_max != g_wcache.uclamp_bg_max) {
            int bg_ok = writer_write_int_confirmed(ASB_WRITE_UCL_BG, UCLAMP_BG_MAX,
                                                    caps->uclamp_bg_max) == 0;
            /* system-background is not background while the screen is on.
             *
             * This cgroup holds system_server's helper threads - the ones that run an app
             * switch and post a notification. Clamping them to the background ceiling
             * (25-35% of capacity) means those tasks miss their deadlines, and on a VRR
             * panel the compositor answers a missed deadline by dropping the refresh
             * rate: a user reported the display falling to 55 Hz exactly when switching
             * apps and when notifications appear, recovering once they go away.
             *
             * With the screen off this cgroup really is background and keeps the low
             * ceiling - nobody is waiting then, and that is where the saving was.
             *
             * The floor is the same 50 the top-app ceiling uses while the screen is on:
             * a ceiling, not a frequency, so it costs nothing until something asks. */
            int _sybg_want = caps->uclamp_bg_max;
            if (fsm_screen_is_on && _sybg_want < ASB_BALANCED_FLOOR_UCLAMP_TOP)
                _sybg_want = ASB_BALANCED_FLOOR_UCLAMP_TOP;
            int sybg_ok = writer_write_int_confirmed(ASB_WRITE_UCL_SYBG, UCLAMP_SYBG_MAX,
                                                      _sybg_want) == 0;
            /* Recorded whether or not the write took: a node that cannot be written must
             * not turn every tick into a "flip" and a fresh attempt. Failures have their own
             * back-off in writer_write_int_confirmed. */
            s_sybg_screen = fsm_screen_is_on ? 1 : 0;
            if (bg_ok && sybg_ok) {
                g_wcache.uclamp_bg_max = caps->uclamp_bg_max;
                writes += 2;
            }
        }
    }

    /* A batch exists only when at least one node reached sysfs_write_int. A pass whose
     * requests were all already set is useful confirmation work, but not a write batch. */
    if (g_writer_apply_had_physical) g_stat_write_batches++;
    return writes;
}

/*
 * --------------------------------------------------------------------------- Camera guard.
 * A 4K60 encode cannot meet its deadline on two little cores, whatever frequency they run at.
 */
static void writer_camera_guard_save(void) {
    FILE *f = fopen(CAM_GUARD_STATE, "w");
    if (!f) return;
    fprintf(f, "fg_cpus=%s\ntop_cpus=%s\nuc_top=%d\nuc_fg=%d\nuc_bg=%d\nswap=%d\n",
            g_cam_saved_fg_cpus[0]  ? g_cam_saved_fg_cpus  : "-",
            g_cam_saved_top_cpus[0] ? g_cam_saved_top_cpus : "-",
            g_cam_saved_uc_top, g_cam_saved_uc_fg,
            g_cam_saved_uc_bg, g_cam_saved_swappiness);
    fclose(f);
}

/*
 * The guard restores the values that were present when recording began. If the
 * user selected another profile while recording, those saved values are stale.
 * Re-apply the latest selected profile once after release instead of allowing
 * any writer to fight the camera while it is active. apply_profile.sh is run
 * asynchronously and only for a recognised profile token.
 */
/* The profile that was active when the camera guard engaged. Compared at release so
 * the full profile re-apply runs only when it is actually needed - see the release note. */
static char g_cam_profile_at_engage[24] = {0};
static void writer_read_current_profile(char *out, size_t outlen) {
    out[0] = '\0';
    FILE *f = fopen("/data/adb/modules/AutoSystemBoost/current_profile", "r");
    if (!f) return;
    if (fgets(out, (int)outlen, f)) {
        size_t n = strlen(out);
        while (n > 0 && (out[n-1] == '\n' || out[n-1] == '\r' || out[n-1] == ' ')) out[--n] = '\0';
    }
    fclose(f);
}

static void writer_camera_guard_apply_current_profile(void) {
    static const char *cmd =
        "p=$(cat /data/adb/modules/AutoSystemBoost/current_profile 2>/dev/null); "
        "case \"$p\" in battery|balanced|performance|smart) "
        "sh /data/adb/modules/AutoSystemBoost/apply_profile.sh \"$p\" auto "
        ">/dev/null 2>&1 & ;; esac";
    int r = system(cmd);
    (void)r;
}

static void writer_camera_guard_recover(void) {
    FILE *f = fopen(CAM_GUARD_STATE, "r");
    if (!f) return;
    char line[128];
    char fg[64] = {0}, top[64] = {0};
    int uc_top = -1, uc_fg = -1, uc_bg = -1, swap = -1;
    while (fgets(line, sizeof(line), f)) {
        if      (!strncmp(line, "fg_cpus=", 8))  sscanf(line + 8,  "%63s", fg);
        else if (!strncmp(line, "top_cpus=", 9)) sscanf(line + 9,  "%63s", top);
        else if (!strncmp(line, "uc_top=", 7))   uc_top = atoi(line + 7);
        else if (!strncmp(line, "uc_fg=", 6))    uc_fg  = atoi(line + 6);
        else if (!strncmp(line, "uc_bg=", 6))    uc_bg  = atoi(line + 6);
        else if (!strncmp(line, "swap=", 5))     swap   = atoi(line + 5);
    }
    fclose(f);
    if (fg[0]  && strcmp(fg,  "-")) sysfs_write_str(CPUSET_FG_CPUS,  fg);
    if (top[0] && strcmp(top, "-")) sysfs_write_str(CPUSET_TOP_CPUS, top);
    if (uc_top >= 0) sysfs_write_int(UCLAMP_TOP_MAX, uc_top);
    if (uc_fg  >= 0) sysfs_write_int(UCLAMP_FG_MAX,  uc_fg);
    if (uc_bg  >= 0) {
        sysfs_write_int(UCLAMP_BG_MAX, uc_bg);
        /* Restore system-background the way the normal path writes it.
         *
         * This recovery runs after a camera session and puts back the values saved before
         * it. Those were plain background numbers, so restoring them verbatim would undo
         * the screen-on floor and bring the dropped refresh rate straight back - right
         * after closing the camera, which is exactly when the user is looking at the
         * phone. */
        int _sybg_rec = uc_bg;
        if (fsm_screen_is_on && _sybg_rec < ASB_BALANCED_FLOOR_UCLAMP_TOP)
            _sybg_rec = ASB_BALANCED_FLOOR_UCLAMP_TOP;
        sysfs_write_int(UCLAMP_SYBG_MAX, _sybg_rec);
    }
    if (swap   >= 0) sysfs_write_int(PATH_VM_SWAPPINESS, swap);
    unlink(CAM_GUARD_STATE);
    writer_camera_guard_apply_current_profile();
}

static void writer_camera_guard(int active, const char *front_pkg) {
    /* The camera itself, kept apart from `active`: the expiry below turns `active` off to
     * reach the release branch, and the flag it sets has to outlive that. It used to be
     * cleared by the very `!active` it had just produced, so the guard was raised again on
     * the next tick with a new clock - a 25-minute video call read camera_hold=1 in 16 of 17
     * samples with camera_hold_max_s=180. */
    int cam = active;
    if (!cam) { g_cam_guard_front = 0; g_cam_guard_other_since = 0; g_cam_guard_was_call = 0; }
    else if (!(front_pkg && front_pkg[0])) {
        if (g_cam_guard_was_call && g_cam_guard_front == 1) {
            g_cam_guard_front = 2;
            g_cam_guard_other_since = time(NULL);
        }
    } else {
        int kind = writer_cam_pkg_is_camera(front_pkg) ? 1 : 2;
        if (kind != g_cam_guard_front) {
            g_cam_guard_front = kind;
            g_cam_guard_other_since = kind == 2 ? time(NULL) : 0;
            /* A camera app in front is the guard's own case again, whatever stood there
             * before: a recording that follows a call within the grace, or a return from a
             * look at another app, gets the guard back through the engage branch below. */
            if (kind == 1) { g_cam_guard_expired = 0; asb_cam_hold_restart(); }
        }
    }
    /* Time-limit an active guard. A burst is a burst; past camera_hold_max_s this is a
     * session, and a session does not get to run with every ceiling removed. */
    if (cam && g_cam_guard_on && !g_cam_guard_expired && g_cam_guard_front == 2 &&
        g_asb_cfg.camera_hold_max_s > 0 && g_cam_guard_other_since > 0 &&
        (time(NULL) - g_cam_guard_other_since) >= g_asb_cfg.camera_hold_max_s) {
        /* No asb_log here: this header is included before the logger is declared, and
         * pulling the declaration forward for one line would tangle the include order.
         * The state file already publishes camera_hold, so the transition is observable. */
        g_cam_guard_expired = 1;
        g_cam_guard_was_call = 1;
        active = 0;   /* fall into the release branch below */
    }
    /* Stay released until the camera stops or a camera app comes in front, or the next tick
     * would immediately re-raise it and the limit would mean nothing. */
    if (active && g_cam_guard_expired) return;
    if (!cam) g_cam_guard_expired = 0;

    if (active && !g_cam_guard_on) {
        char present[64] = {0};
        if (sysfs_read_str(PATH_CPU_PRESENT, present, (int)sizeof(present)) > 0 && present[0]) {
            if (sysfs_read_str(CPUSET_FG_CPUS, g_cam_saved_fg_cpus,
                               (int)sizeof(g_cam_saved_fg_cpus)) <= 0)
                g_cam_saved_fg_cpus[0] = '\0';
            if (sysfs_read_str(CPUSET_TOP_CPUS, g_cam_saved_top_cpus,
                               (int)sizeof(g_cam_saved_top_cpus)) <= 0)
                g_cam_saved_top_cpus[0] = '\0';
            sysfs_write_str(CPUSET_FG_CPUS,  present);
            sysfs_write_str(CPUSET_TOP_CPUS, present);
        }
        g_cam_saved_uc_top = uclamp_read_pct(UCLAMP_TOP_MAX, -1);
        g_cam_saved_uc_fg  = uclamp_read_pct(UCLAMP_FG_MAX,  -1);
        g_cam_saved_uc_bg  = uclamp_read_pct(UCLAMP_BG_MAX,  -1);
        sysfs_write_int(UCLAMP_TOP_MAX,  100);
        sysfs_write_int(UCLAMP_FG_MAX,   100);
        sysfs_write_int(UCLAMP_BG_MAX,   100);
        sysfs_write_int(UCLAMP_SYBG_MAX, 100);
        g_cam_saved_swappiness = sysfs_read_int(PATH_VM_SWAPPINESS, -1);
        if (g_cam_saved_swappiness > 10)
            sysfs_write_int(PATH_VM_SWAPPINESS, 10);
        g_wcache.uclamp_top_max = 100;
        g_wcache.uclamp_bg_max  = 100;
        g_cam_guard_on = 1;
        g_cam_guard_since = time(NULL);
        g_cam_guard_expired = 0;
        writer_read_current_profile(g_cam_profile_at_engage, sizeof(g_cam_profile_at_engage));
        writer_camera_guard_save();
        return;
    }
    if (!active && g_cam_guard_on) {
        if (g_cam_saved_fg_cpus[0])  sysfs_write_str(CPUSET_FG_CPUS,  g_cam_saved_fg_cpus);
        if (g_cam_saved_top_cpus[0]) sysfs_write_str(CPUSET_TOP_CPUS, g_cam_saved_top_cpus);
        if (g_cam_saved_uc_top >= 0) {
            sysfs_write_int(UCLAMP_TOP_MAX, g_cam_saved_uc_top);
            g_wcache.uclamp_top_max = g_cam_saved_uc_top;
        }
        if (g_cam_saved_uc_fg >= 0) {
            /* Never hand back "max". The foreground tier is 55-88 in every profile; 100 here
             * means it was already boosted when the camera opened (face unlock right after
             * another boost). Restoring it left the whole screen session uncapped. Use the
             * native guard's last ordinary value instead, the same file it falls back to. */
            int _fg = g_cam_saved_uc_fg;
            if (_fg >= 100) {
                int _lg = sysfs_read_int("/data/adb/asb/ucfg_last_good", -1);
                _fg = (_lg > 35 && _lg < 100) ? _lg : 55;
            }
            sysfs_write_int(UCLAMP_FG_MAX, _fg);
        }
        if (g_cam_saved_uc_bg >= 0) {
            sysfs_write_int(UCLAMP_BG_MAX,   g_cam_saved_uc_bg);
            /* Third and last writer of this node - same floor as the other two, or the
             * camera release would quietly undo it. */
            int _sybg_rel = g_cam_saved_uc_bg;
            if (fsm_screen_is_on && _sybg_rel < ASB_BALANCED_FLOOR_UCLAMP_TOP)
                _sybg_rel = ASB_BALANCED_FLOOR_UCLAMP_TOP;
            sysfs_write_int(UCLAMP_SYBG_MAX, _sybg_rel);
            g_wcache.uclamp_bg_max = g_cam_saved_uc_bg;
        }
        if (g_cam_saved_swappiness >= 0)
            sysfs_write_int(PATH_VM_SWAPPINESS, g_cam_saved_swappiness);
        unlink(CAM_GUARD_STATE);
        g_cam_guard_on = 0;
        /* Re-apply the whole profile only if it changed while the camera was open.
         *
         * The lines above already put back every value the guard touched - cpusets, all
         * three uclamp tiers, swappiness - from what was saved on entry. Running
         * apply_profile.sh on top rewrote everything else as well: VM settings, the
         * watermark, dirty thresholds, the foreground tier. Face unlock engages this guard
         * on every wake, so that full apply ran on every unlock - a heavy script forked at
         * the very moment responsiveness matters - and, being backgrounded, it often
         * finished AFTER the screen had gone off again. It then overwrote the tuner's
         * sleep values: a capture shows the foreground tier at 59 through a 24-sample
         * screen-off stretch, and at 35 in only 11 of 70 screen-off samples overall.
         *
         * The saved values are exact unless the user switched profile mid-session, in
         * which case they belong to the old profile and a full apply is the right fix. */
        {
            char _now_prof[24];
            writer_read_current_profile(_now_prof, sizeof(_now_prof));
            if (g_cam_profile_at_engage[0] == '\0' ||
                strcmp(_now_prof, g_cam_profile_at_engage) != 0)
                writer_camera_guard_apply_current_profile();
        }
    }
}

static void writer_init_cache(void) {
    writer_init_paths();
    /* A leftover state file means the previous governor died mid-session: undo
     * what it raised before doing anything else. */
    writer_camera_guard_recover();
    for (int i = 0; i < 3; i++) {
        if (!g_cpu_max_paths[i][0]) { g_wcache.cpu_max[i] = 0; continue; }
        g_wcache.cpu_max[i] = sysfs_read_int(g_cpu_max_paths[i], 0);
        g_wcache.cpu_min[i] = sysfs_read_int(g_cpu_min_paths[i], 0);
    }
    g_wcache.last_max_pwrlevel_written = -1;
    g_wcache.last_min_pwrlevel_written = -1;
    g_wcache.initialized = 1;
}

/* Foreground uclamp has one runtime owner. Smart's screen-off 35 / wake restore used to
 * live in smart_dynamic_tune.sh while this native guard and the camera guard wrote the
 * same node independently. Keeping both screen-state transitions here closes that race;
 * profile scripts still apply their one-shot baseline when the user changes profile.
 *
 * The Smart-only screen policy is unchanged: 35 with the screen off, the saved ordinary
 * value on wake, never save or restore a transient "max". Manual Balanced/Battery keep
 * their previous behaviour - only the pre-existing 60-second max correction applies.
 * Camera guard always wins while active. */
static int    g_fg_last_good = -1;
static time_t g_fg_max_since = 0;
static int    g_fg_fix_n = 0;
static time_t g_fg_fix_window = 0;
static time_t g_fg_backoff_until = 0;
static unsigned long g_fg_fix_total = 0;
/* fix234: Battery's interaction lift also belongs to this single foreground owner.
 * Save/restore the shell baseline here instead of adding a second foreground writer. */
static int    g_fg_lift_on = 0;
static int    g_fg_lift_saved = -1;

static int writer_fg_ordinary(int value) {
    return value > 35 && value < 100;
}

static int writer_fg_fallback(void) {
    if (writer_fg_ordinary(g_fg_last_good)) return g_fg_last_good;
    int want = sysfs_read_int(UCFG_LAST_GOOD, -1);
    if (writer_fg_ordinary(want)) return want;
    char profile[24];
    writer_read_current_profile(profile, sizeof(profile));
    if (!strcmp(profile, "performance")) return 88;
    if (!strcmp(profile, "balanced")) return 70;
    return 55;
}

static void writer_fg_save_value(const char *path, int value) {
    FILE *f = fopen(path, "w");
    if (!f) return;
    fprintf(f, "%d\n", value);
    fclose(f);
}

static void writer_fg_guard(int screen_on, int smart_screen_policy,
                            int battery_lift, int lift_pct) {
    time_t now = time(NULL);
    if (g_cam_guard_on) { g_fg_max_since = 0; return; }

    int cur = uclamp_read_pct(UCLAMP_FG_MAX, -1);
    if (cur < 0) return;

    /* fix234: SystemUI/launcher work can live in foreground rather than top-app. Battery's
     * existing CPU/top-app lift therefore still left those animation threads at the ordinary
     * 50% ceiling. Borrow this tier for the very same gated window, then hand back the exact
     * saved shell value. No timer, background worker or new profile policy is involved. */
    if (g_fg_lift_on && (!battery_lift || !screen_on)) {
        char profile[24];
        writer_read_current_profile(profile, sizeof(profile));
        int restore = !profile[0] || !strcmp(profile, "battery");
        if (restore && g_fg_lift_saved > 0) {
            if (sysfs_write_int(UCLAMP_FG_MAX, g_fg_lift_saved) == 0)
                cur = g_fg_lift_saved;
        }
        g_fg_lift_on = 0;
        g_fg_lift_saved = -1;
        g_fg_max_since = 0;
        /* A profile apply owns the new baseline; never restore Battery's old value over it. */
        if (!restore) return;
    }
    if (battery_lift && screen_on) {
        if (g_fg_lift_on) { g_fg_max_since = 0; return; }
        int want = lift_pct;
        if (want < 50) want = 50;
        if (want > 100) want = 100;
        if (cur < want) {
            int saved = writer_fg_ordinary(cur) ? cur : writer_fg_fallback();
            if (sysfs_write_int(UCLAMP_FG_MAX, want) == 0) {
                g_fg_lift_saved = saved;
                g_fg_lift_on = 1;
                g_fg_last_good = saved;
                g_fg_max_since = 0;
                return;
            }
        }
    }

    if (!screen_on) {
        g_fg_max_since = 0;
        if (!smart_screen_policy || cur <= 35) return;
        int keep = cur;
        if (writer_fg_ordinary(cur)) {
            g_fg_last_good = cur;
            writer_fg_save_value(UCFG_LAST_GOOD, cur);
        } else {
            /* 100/max is a vendor or camera boost, never an ordinary restore value. */
            keep = writer_fg_fallback();
        }
        writer_fg_save_value(UCFG_RESTORE, keep);
        (void)sysfs_write_int(UCLAMP_FG_MAX, 35);
        return;
    }

    /* Restore only what this owner lowered. A legacy 100 is replaced by last-good or
     * the active profile's established foreground baseline. */
    int saved = sysfs_read_int(UCFG_RESTORE, -1);
    if (saved >= 0) {
        int want = saved >= 100 ? writer_fg_fallback() : saved;
        if (want > 0 && want < 100 && sysfs_write_int(UCLAMP_FG_MAX, want) == 0) {
            unlink(UCFG_RESTORE);
            if (writer_fg_ordinary(want)) g_fg_last_good = want;
            cur = want;
        }
    }

    /* A short vendor launch boost is allowed to finish. Correct only a max that has
     * persisted for 60 s, and stand down for ten minutes after five failed ownership
     * rounds rather than fighting another policy writer. */
    if (cur < 100) {
        if (writer_fg_ordinary(cur)) g_fg_last_good = cur;
        g_fg_max_since = 0;
        return;
    }
    if (g_fg_max_since == 0) { g_fg_max_since = now; return; }
    if (now - g_fg_max_since < 60) return;
    if (now < g_fg_backoff_until) return;
    if (g_fg_fix_window == 0 || now - g_fg_fix_window > 600) { g_fg_fix_window = now; g_fg_fix_n = 0; }
    if (++g_fg_fix_n > 5) { g_fg_backoff_until = now + 600; return; }
    int want = writer_fg_fallback();
    if (sysfs_write_int(UCLAMP_FG_MAX, want) == 0) g_fg_fix_total++;
    g_fg_max_since = 0;
}
