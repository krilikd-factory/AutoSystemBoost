/* Smart V8 stage 3 (T2, T3, T4, T5, R7): memory as one lever, report first.
 *
 * Until V8 multitasking was static settings Smart neither owned nor measured. Stage 0 added the
 * measurements (T1, asb_multitask.h: warm returns, exit reasons, jank after a switch, switch
 * time); this layer adds the levers that act on memory, judged by those measurements:
 *
 *  - T2 WORKING SET: the apps the user is likely to come back to - the trusted next-app
 *    prediction (U3) and how often each app is returned to (T1's switches, decayed by 10 % a
 *    day) - as many as the RAM allows (2 under 7 GB, 3 on 8 GB, 4 on 12 GB, 6 on 16 GB), plus
 *    the apps the user pinned (smart_ws_pins, at most 6; a pin always wins). The set is never
 *    compressed, never trimmed by ASB's background cleaning or the Zygisk restart guard
 *    (/data/adb/asb/smart_working_set, read by those owners), and R5 (stage 4) asks
 *    asb_ws_member() before it restricts anything.
 *  - T3 COMPRESS INSTEAD OF KILL: with the screen off and the phone in quiet deep idle, the
 *    memory of cold cached apps (oom_score_adj >= 900, not in front for 30 min, not in the
 *    working set) is pushed to zram with process_madvise(MADV_PAGEOUT) - pidfd_open and
 *    process_madvise by syscall, probed first. Free memory is there before the next heavy start,
 *    and nothing has to be killed. Owner's decision: the KRILIKD kernel only for now
 *    (/sys/kernel/krilikd/caps); on any other kernel the lever is hidden. Bounded per pass:
 *    four apps, twelve processes, 256 MiB, at most every 30 minutes. Never kills anything.
 *  - T4 ROOM BEFORE A HEAVY LAUNCH: when a game or the camera starts (and later when U4's
 *    habit says a game is due: asb_mem_heavy_ahead()), the same pass, three apps and 128 MiB,
 *    at most every 15 minutes, never the working set. Not while a quarter of the RAM is
 *    already available: the room is there, and the pass would only cost the start its time.
 *  - T5 MEMORY POLICY BY RAM SIZE: swappiness, the screen-on watermark_scale_factor and the
 *    MGLRU min_ttl generation protection become trials with a winner per phone - one knob at a
 *    time, day-long blocks alternating the owner's value (A) and the candidate for this RAM size
 *    (B), judged by warm returns and post-switch jank; B wins with 5 points more warm returns and
 *    no more than 1 point more jank, else "no difference" keeps A. Every node is probed and a
 *    knob without one is hidden (G7). Smart only chooses: smart_dynamic_tune.sh (swappiness,
 *    watermark) and asb_kernel_controls.sh (min_ttl, only while kernel_mglru_min_ttl=stock)
 *    apply the choice from /dev/.asb/smart_mem_choice, read back and restore as they always do.
 *  - R7 ties them together: one lever class "memory", authority ASK (owner's decision). Report
 *    only for its first 14 days (counts what it would do, how many apps and pages); then it asks:
 *    smart_memory=2 is the user's yes, and only then does anything act. Guards (G3, asb_guard.h):
 *    warm returns must not drop, jank after a switch must not rise, memory stalls must not grow;
 *    a breach stops the lever (the pages fault back by themselves; T5 goes back to A) and the
 *    reason is kept.
 *
 * Acceptance (stage table): the 4-hour warm-return share once the levers act is compared with
 * the stage-0 measurement - everything T1 counted while no memory lever acted - and so is the
 * jank right after a switch. Until both sides have 20 returns (240 frames) the verdict is
 * "needs device data"; nothing here claims a gain. */
#ifndef ASB_MEMORY_H
#define ASB_MEMORY_H

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include "asb_guard.h"
#include "asb_multitask.h"
#include "asb_nextapp.h"

#ifndef ASB_MEM_FILE
#define ASB_MEM_FILE      "/data/adb/asb/smart_memory.bin"
#endif
#ifndef ASB_MEM_SUMMARY
#define ASB_MEM_SUMMARY   "/dev/.asb/smart_memory.txt"
#endif
#ifndef ASB_MEM_WS_FILE
#define ASB_MEM_WS_FILE   "/data/adb/asb/smart_working_set"
#endif
#ifndef ASB_MEM_CHOICE
#define ASB_MEM_CHOICE    "/dev/.asb/smart_mem_choice"
#endif
#ifndef ASB_MEM_PROC
#define ASB_MEM_PROC      "/proc"
#endif
#ifndef ASB_MEM_KRILIKD
#define ASB_MEM_KRILIKD   "/sys/kernel/krilikd/caps"
#endif
#ifndef ASB_MEM_MEMINFO
#define ASB_MEM_MEMINFO   "/proc/meminfo"
#endif
#ifndef ASB_MEM_NODE_SWAP
#define ASB_MEM_NODE_SWAP  "/proc/sys/vm/swappiness"
#endif
#ifndef ASB_MEM_NODE_WMARK
#define ASB_MEM_NODE_WMARK "/proc/sys/vm/watermark_scale_factor"
#endif
#ifndef ASB_MEM_NODE_TTL
#define ASB_MEM_NODE_TTL   "/sys/kernel/mm/lru_gen/min_ttl_ms"
#endif
#ifndef MADV_PAGEOUT
#define MADV_PAGEOUT 21
#endif
#ifndef ASB_SYS_PIDFD_OPEN
#ifdef SYS_pidfd_open
#define ASB_SYS_PIDFD_OPEN SYS_pidfd_open
#else
#define ASB_SYS_PIDFD_OPEN 434
#endif
#endif
#ifndef ASB_SYS_PROCESS_MADVISE
#ifdef SYS_process_madvise
#define ASB_SYS_PROCESS_MADVISE SYS_process_madvise
#else
#define ASB_SYS_PROCESS_MADVISE 440
#endif
#endif

#define ASB_MEM_MAGIC        0x41534d4du   /* "ASMM" */
#define ASB_MEM_VERSION      1u
#define ASB_WS_APPS          32
#define ASB_WS_PINS          6
#define ASB_WS_MAX           6
#define ASB_WS_REBUILD_S     600
#define ASB_MEM_REPORT_DAYS  14u          /* the report period of a new lever class (memory: ask after) */
#define ASB_MEM_SAVE_S       3600
#define ASB_MEM_SUM_S        60
#define ASB_MEM_ACC_RET      20           /* acceptance: returns on each side before a verdict */
#define ASB_MEM_ACC_FR       240
#define ASB_CMP_OFF_S        600          /* T3: ten minutes into a screen-off */
#define ASB_CMP_GAP_S        1800
#define ASB_CMP_APPS         4
#define ASB_CMP_PROCS        12
#define ASB_CMP_KB           (256L * 1024)
#define ASB_CMP_COLD_S       1800
#define ASB_CMP_MIN_KB       8192L        /* an app with less resident anonymous memory is left alone */
#define ASB_CMP_ADJ          900          /* cached */
#define ASB_CMP_IOV          128
#define ASB_CMP_CAND         64
#define ASB_HEAVY_GAP_S      900          /* T4 */
#define ASB_HEAVY_APPS       3
#define ASB_HEAVY_KB         (128L * 1024)
#define ASB_HEAVY_ROOM_PCT   25           /* T4: MemAvailable at this share of the RAM is room enough */
#define ASB_MEM_HOLD_S       (14L * 86400)   /* a guard breach stops the lever this long */
#define ASB_T5_BLOCK_S       86400L
#define ASB_T5_MIN_BLOCKS    3
#define ASB_T5_MIN_RET       15
#define ASB_T5_WIN_PTS       5
#define ASB_T5_JANK_X10      10

enum { MM_OFF = 0, MM_REPORT, MM_ASK, MM_ACT };
static const char *const g_mm_names[4] = { "off", "report", "ask", "acting" };
enum { WS_PIN = 1, WS_NEXT, WS_FREQ };
static const char *const g_ws_why[4] = { "-", "pinned", "next_app", "returns" };
enum { T5K_SWAP = 0, T5K_WMARK, T5K_TTL, T5K_N };
static const char *const g_t5_names[T5K_N] = { "swappiness", "watermark_scale_factor", "mglru_min_ttl_ms" };
static const char *const g_t5_keys[T5K_N] = { "swappiness_delta", "watermark_on", "min_ttl_ms" };
enum { T5S_HIDDEN = 0, T5S_WAIT, T5S_TRIAL, T5S_WON, T5S_SAME, T5S_GUARD };
static const char *const g_t5s_names[6] = { "hidden", "waiting", "trial", "won", "no_difference", "guard" };

typedef struct { int64_t warm, cold, jfr, jjk; } asb_mem_cnt_t;

typedef struct {
    uint64_t hash;
    char     pkg[64];
    float    ret;                 /* returns, decayed 10 % a day */
    uint32_t last_ts;
    uint16_t warm, cold;          /* its returns after >= 30 min that T1 classified */
} asb_ws_app_t;

typedef struct {
    uint8_t  state, guard;
    int16_t  cand;                /* the candidate for this RAM size */
    uint16_t blocks[2];           /* A, B */
    uint32_t warm[2], cold[2], jfr[2], jjk[2];
    uint32_t verdict_ts;
} asb_t5_knob_t;

typedef struct {
    uint32_t magic, version, size, created_ts;
    asb_ws_app_t app[ASB_WS_APPS];
    uint32_t ret_day;
    uint32_t days, last_day, act_since;       /* the report period; when the levers first acted */
    asb_mem_cnt_t s0_4h, s0_30m;              /* the stage-0 measurement (frozen when acting starts) */
    uint32_t ws_builds, cmp_passes, cmp_would_apps, cmp_apps, cmp_errors, heavy_events, heavy_passes, heavy_would_apps;
    uint64_t cmp_would_kb, cmp_kb, cmp_swap_kb, heavy_would_kb;
    uint32_t cmp_last_ts, heavy_last_ts, cmp_hold_until, cmp_guard_ts;
    int32_t  cmp_guard, t5_cur, t5_arm;
    int32_t  heavy_skip_room;                 /* T4 passes not made: the room was already free (was padding, 0 in older stores) */
    asb_mem_cnt_t cmp_base;                   /* T1 counters when T3/T4 began to act */
    asb_t5_knob_t knob[T5K_N];
    uint32_t t5_block_ts, pad1;
    asb_mem_cnt_t t5_at;                      /* T1 counters at the start of the T5 block */
    /* What T4 paged out itself, apart from T3's cmp_* totals. Added at the end, 64-bit fields
     * first, so the store written before them is exactly the part up to heavy_kb. */
    uint64_t heavy_kb, heavy_swap_kb;
    uint32_t heavy_apps, pad2;
} asb_mem_store_t;
/* The size of the store before the heavy_* totals: such a file is still read (asb_mem_load). */
#define ASB_MEM_SIZE_NO_HEAVY offsetof(asb_mem_store_t, heavy_kb)

/* One tick of input (the governor fills it). */
typedef struct {
    int         cfg;            /* smart_memory: 0 off, 1 report, 2 the user's yes to the ask */
    int         smart;          /* Smart is the profile and running */
    int         screen_on, idle, thermal;
    int         heavy_start;    /* T4: a game or the camera started on this tick */
    int         morning;        /* A10: the morning window before the learned wake - no T3 pass now */
    int         psi_some_x100;  /* memory PSI some avg10 x100, -1 unknown */
    uint64_t    front_hash;     /* the real app in front (0 none) */
    const char *front_pkg;
    long        wall;
} asb_mem_in_t;

static asb_mem_store_t g_mem;
static int  g_mem_loaded = 0, g_mem_dirty = 0, g_mem_sum_dirty = 1;
static long g_mem_saved_ts = 0, g_mem_sum_ts = 0;
static int  g_mem_cfg = 1, g_mem_mode_now = MM_REPORT;
static long g_mem_total_kb = -1;
static int  g_mem_choice_changed = 0;            /* the governor re-runs the owner (the tuner) */
static char g_mem_choice_last[160];
/* T2 */
typedef struct { char pkg[64]; uint64_t hash; int why; } asb_ws_ent_t;
static char g_ws_pins[ASB_WS_PINS][64];
static int  g_ws_npins = 0;
static asb_ws_ent_t g_ws[ASB_WS_PINS + ASB_WS_MAX];
static int  g_ws_n = 0, g_ws_size = 0;
static long g_ws_built_ts = 0;
static uint64_t g_ws_front = 0;
static char g_ws_file_last[ASB_WS_PINS * 64 + ASB_WS_MAX * 64 + 8];
static int  g_ws_file_set = 0;
/* T3 / T4 */
static int  g_cmp_sup = -1;                      /* -1 not probed, 0 no, 1 yes */
static const char *g_cmp_why = "not_probed";
static long g_mem_off_since = 0;
static char g_cmp_last[200];
static int  g_mem_psi_n = 0;
static long g_mem_psi_sum = 0, g_mem_psi_base = -1, g_mem_psi_t0 = 0;
#ifndef ASB_MEM_PSI_BASE_S
#define ASB_MEM_PSI_BASE_S 600
#endif
/* the fake syscall layer the tests use; NULL = the real syscalls */
static int  (*g_cmp_pidfd_fn)(int pid) = NULL;
static long (*g_cmp_madv_fn)(int pidfd, const struct iovec *iov, int n) = NULL;
static void (*g_cmp_close_fn)(int fd) = NULL;
/* the G3 lever slots */
static int  g_mem_g3_cmp = -1, g_mem_g3_t5 = -1;

/* A bounded string copy (no format: the compilers' truncation checks have nothing to say). */
static void asb_mm_cpy(char *d, const char *s, size_t n) {
    if (!d || !n) return;
    size_t i = 0;
    if (s) for (; i + 1 < n && s[i]; i++) d[i] = s[i];
    d[i] = 0;
}
static uint64_t asb_mem_hash(const char *p) {
    if (!p || !*p) return 0ull;
    uint64_t h = 0xcbf29ce484222325ull;   /* FNV-1a 64, the governor's package hash */
    while (*p) { h ^= (uint64_t)(unsigned char)(*p++); h *= 0x100000001b3ull; }
    return h;
}
static int asb_mem_pkg_ok(const char *p) {
    if (!p || !*p || *p == '.') return 0;
    size_t n = 0;
    for (; p[n]; n++) {
        char c = p[n];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_')) return 0;
    }
    return n < 64 && strchr(p, '.') != NULL;
}
static uint32_t asb_mem_day(long wall) {
    time_t t = (time_t)wall;
    struct tm tm;
    if (!localtime_r(&t, &tm)) return 0;
    return (uint32_t)((tm.tm_year + 1900) * 1000 + tm.tm_yday);
}
static int asb_mm_read(const char *path, char *buf, size_t cap) {
    if (!buf || cap < 2) return -1;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, cap - 1);
    close(fd);
    if (n < 0) return -1;
    buf[n] = 0;
    return (int)n;
}
/* "Key:   123 kB" in a /proc file, -1 not found. */
static long asb_mem_kb(const char *path, const char *key) {
    char buf[4096];
    if (asb_mm_read(path, buf, sizeof(buf)) <= 0) return -1;
    size_t kl = strlen(key);
    for (char *l = buf; l && *l; ) {
        if (!strncmp(l, key, kl) && l[kl] == ':') return strtol(l + kl + 1, NULL, 10);
        l = strchr(l, '\n');
        if (l) l++;
    }
    return -1;
}

static asb_mem_cnt_t asb_mem_cnt_now(int b) {
    asb_mem_cnt_t c;
    if (b < 0 || b > 2) b = 0;
    c.warm = g_mt.warm[b]; c.cold = g_mt.cold[b];
    c.jfr = (int64_t)g_mt.jank_frames; c.jjk = (int64_t)g_mt.jank_janky;
    return c;
}
static void asb_mem_g3_read(asb_g3_read_t *r, const asb_mem_cnt_t *c, int psi) {
    asb_g3_unknown(r);
    r->warm = (long)c->warm; r->cold = (long)c->cold; r->jank_frames = (long)c->jfr; r->jank_janky = (long)c->jjk;
    r->psi_some_x100 = psi;
}

static void asb_t5_probe(void);

/* ---- store ---------------------------------------------------------------------------------- */
static void asb_mem_init(long wall) {
    memset(&g_mem, 0, sizeof(g_mem));
    g_mem.magic = ASB_MEM_MAGIC; g_mem.version = ASB_MEM_VERSION; g_mem.size = (uint32_t)sizeof(g_mem);
    g_mem.created_ts = (uint32_t)(wall > 0 ? wall : 0);
    g_mem.cmp_guard = -1; g_mem.t5_arm = 0;
}
static int asb_mem_save(long wall, int force) {
    if (!g_mem_loaded) return -1;
    if (!force && (!g_mem_dirty || (g_mem_saved_ts && wall - g_mem_saved_ts < ASB_MEM_SAVE_S && wall >= g_mem_saved_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_MEM_FILE);
    FILE *f = fopen(tmp, "wb");
    if (!f) return -1;
    int ok = fwrite(&g_mem, sizeof(g_mem), 1, f) == 1;
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_MEM_FILE) != 0) { remove(tmp); return -1; }
    g_mem_dirty = 0; g_mem_saved_ts = wall;
    return 0;
}
static int asb_mem_load(long wall) {
    if (g_mem_loaded) return 0;
    g_mem_loaded = 1;
    static asb_mem_store_t s;
    FILE *f = fopen(ASB_MEM_FILE, "rb");
    int rc = 1;
    if (f) {
        size_t got = fread(&s, 1, sizeof(s), f);
        /* A store from before the heavy_* totals is the same layout cut short: it is kept (the
         * report days, the stage-0 baseline, the returns and the T5 trial are in it) and the
         * new totals start at zero. Any other size is not this store. */
        int short_ok = got == ASB_MEM_SIZE_NO_HEAVY && s.size == ASB_MEM_SIZE_NO_HEAVY;
        if (got >= ASB_MEM_SIZE_NO_HEAVY && s.magic == ASB_MEM_MAGIC && s.version == ASB_MEM_VERSION &&
            ((got == sizeof(s) && s.size == sizeof(s)) || short_ok)) {
            if (short_ok) {
                memset((char *)&s + ASB_MEM_SIZE_NO_HEAVY, 0, sizeof(s) - ASB_MEM_SIZE_NO_HEAVY);
                s.size = (uint32_t)sizeof(s);
                g_mem_dirty = 1;
            }
            g_mem = s;
            for (int i = 0; i < ASB_WS_APPS; i++) g_mem.app[i].pkg[sizeof(g_mem.app[i].pkg) - 1] = 0;
            rc = 0;
        } else rc = 2;
        fclose(f);
    }
    if (rc) { asb_mem_init(wall); g_mem_dirty = 1; }
    g_mem_psi_base = g_mem.act_since && g_mem.pad1 ? (long)g_mem.pad1 - 1 : -1;
    g_mem_g3_cmp = asb_g3_lever("compress_cold", G3C_MEMORY);
    g_mem_g3_t5 = asb_g3_lever("memory_policy", G3C_MEMORY);
    asb_t5_probe();
    return rc;
}

/* RAM size: MemTotal in kB (read once). */
static long asb_mem_total_kb(void) {
    if (g_mem_total_kb < 0) g_mem_total_kb = asb_mem_kb(ASB_MEM_MEMINFO, "MemTotal");
    return g_mem_total_kb;
}
/* The working-set size for this RAM: 16 GB phones report ~15 GiB, 12 GB ~11 GiB. */
static int asb_ws_size_for(long kb) {
    if (kb <= 0) return 2;
    double gib = (double)kb / (1024.0 * 1024.0);
    return gib >= 14.0 ? 6 : gib >= 10.0 ? 4 : gib >= 7.0 ? 3 : 2;
}

/* ---- the authority ladder of the memory class --------------------------------------------- */
/* The yes of a stage-3 lever. smart_memory / smart_background = 2 was the only yes, and nothing
 * on the phone could write it: after 17 days two owners' logs read "would page out 952 app(s),
 * paged out 0" and "background cap would_s=32351 acted_s=0" with every class on Autopilot. The
 * desk class next to the lever decides: Autopilot there (the shipped level since 14.12, "Smart
 * runs on autopilot out of the box"; an owner can lower it on the page) is the yes - memory:
 * Cached processes by RAM; background windows: Background apps. 0 stays off, the 14 report
 * days and every guard stay as they are. */
__attribute__((unused))
static int asb_s3_cfg(int cfg, int desk_level) {
    if (cfg <= 0) return 0;
    return cfg >= 2 || desk_level >= 3 ? 2 : 1;
}
/* Autopilot is the level; the owner's own no on the page is a fact on top of it. An Undo or
 * "don't touch" of the class's lever leaves a 30-day line in the desk's ledger of holds
 * ("cached|procs|<since>|<seconds>"), and for those 30 days the desk grants nothing there -
 * so the levers that take the class's Autopilot as their yes do not act either (they report).
 * A hold of the desk's own guard (14 days) is that lever's verdict, not the owner's answer,
 * and every stage-3 lever has its guards of its own. Read at most once in five minutes. */
#ifndef ASB_S3_HELD
#define ASB_S3_HELD       "/data/adb/asb/smart_auth/held"
#endif
#define ASB_S3_USER_HOLD_S 2592000L
__attribute__((unused))
static int asb_s3_user_no(const char *cls, const char *target, long wall) {
    static long ts = 0;
    static int no = 0;
    static char key[48];
    char want[48];
    snprintf(want, sizeof(want), "%s|%s|", cls ? cls : "", target ? target : "");
    if (ts && wall >= ts && wall - ts < 300 && !strcmp(key, want)) return no;
    ts = wall; snprintf(key, sizeof(key), "%s", want);
    no = 0;
    FILE *f = fopen(ASB_S3_HELD, "r");
    if (!f) return 0;
    char line[160];
    size_t wl = strlen(want);
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, want, wl)) continue;
        long since = 0, dur = 0;
        if (sscanf(line + wl, "%ld|%ld", &since, &dur) == 2 && dur >= ASB_S3_USER_HOLD_S && wall >= since && wall - since < dur) { no = 1; break; }
    }
    fclose(f);
    return no;
}
static int asb_mem_mode(int cfg) {
    if (cfg <= 0) return MM_OFF;
    if (g_mem.days < ASB_MEM_REPORT_DAYS) return MM_REPORT;
    return cfg >= 2 ? MM_ACT : MM_ASK;
}

/* ---- T2: the working set -------------------------------------------------------------------- */
/* Pins from smart_ws_pins: "none", or packages separated by ':' or ',' (at most 6). */
static void asb_ws_set_pins(const char *s) {
    char old[ASB_WS_PINS][64];
    int on = g_ws_npins;
    memcpy(old, g_ws_pins, sizeof(old));
    g_ws_npins = 0;
    memset(g_ws_pins, 0, sizeof(g_ws_pins));
    if (s && strcmp(s, "none") && strcmp(s, "-")) {
        char buf[512];
        asb_mm_cpy(buf, s, sizeof(buf));
        char *save = NULL;
        for (char *t = strtok_r(buf, ":, ", &save); t && g_ws_npins < ASB_WS_PINS; t = strtok_r(NULL, ":, ", &save)) {
            if (!asb_mem_pkg_ok(t)) continue;
            int dup = 0;
            for (int i = 0; i < g_ws_npins; i++) dup |= !strcmp(g_ws_pins[i], t);
            if (!dup) asb_mm_cpy(g_ws_pins[g_ws_npins++], t, 64);
        }
    }
    if (on != g_ws_npins || memcmp(old, g_ws_pins, sizeof(old))) { g_ws_built_ts = 0; g_mem_sum_dirty = 1; }
}

static asb_ws_app_t *asb_ws_app(uint64_t h, const char *pkg, int create) {
    int lo = -1;
    for (int i = 0; i < ASB_WS_APPS; i++) {
        if (g_mem.app[i].hash == h && h) return &g_mem.app[i];
        if (lo < 0 || (g_mem.app[lo].hash && (!g_mem.app[i].hash || g_mem.app[i].ret < g_mem.app[lo].ret))) lo = i;
    }
    if (!create || lo < 0 || !asb_mem_pkg_ok(pkg)) return NULL;
    asb_ws_app_t *a = &g_mem.app[lo];
    memset(a, 0, sizeof(*a));
    a->hash = h;
    asb_mm_cpy(a->pkg, pkg, sizeof(a->pkg));
    return a;
}

/* T1's callback: a switch into an app seen before, at least a minute away. */
static void asb_mem_return(uint64_t h, const char *pkg, long away_s, int cls, long wall) {
    if (!g_mem_loaded || !h || !pkg || away_s < 60) return;
    asb_ws_app_t *a = asb_ws_app(h, pkg, 1);
    if (!a) return;
    a->ret += 1.0f;
    a->last_ts = (uint32_t)wall;
    if (cls == 1 && a->warm < 65535) a->warm++;
    if (cls == 0 && a->cold < 65535) a->cold++;
    g_mem_dirty = 1;
}

static void asb_ws_decay(long wall) {
    uint32_t d = asb_mem_day(wall);
    if (d == g_mem.ret_day) return;
    if (g_mem.ret_day) for (int i = 0; i < ASB_WS_APPS; i++) g_mem.app[i].ret *= 0.9f;
    g_mem.ret_day = d;
    g_mem_dirty = 1;
}

static int asb_ws_has(const char *pkg) {
    for (int i = 0; i < g_ws_n; i++) if (!strcmp(g_ws[i].pkg, pkg)) return i;
    return -1;
}
static void asb_ws_add(const char *pkg, uint64_t h, int why) {
    if (!asb_mem_pkg_ok(pkg) || asb_ws_has(pkg) >= 0 || g_ws_n >= ASB_WS_PINS + ASB_WS_MAX) return;
    asb_mm_cpy(g_ws[g_ws_n].pkg, pkg, sizeof(g_ws[g_ws_n].pkg));
    g_ws[g_ws_n].hash = h ? h : asb_mem_hash(pkg);
    g_ws[g_ws_n].why = why;
    g_ws_n++;
}

/* The set: pins (they never count against the size), then the trusted next apps, then the apps
 * returned to most. */
static void asb_ws_build(long wall) {
    g_ws_n = 0;
    g_ws_size = asb_ws_size_for(asb_mem_total_kb());
    for (int i = 0; i < g_ws_npins; i++) asb_ws_add(g_ws_pins[i], 0, WS_PIN);
    int chosen = 0;
    uint64_t hs[ASB_NX_TOP];
    const char *ps[ASB_NX_TOP];
    int nn = asb_next_top3(hs, ps, 1);
    for (int k = 0; k < nn && chosen < g_ws_size; k++) {
        if (!ps[k] || asb_ws_has(ps[k]) >= 0) continue;
        asb_ws_add(ps[k], hs[k], WS_NEXT);
        chosen++;
    }
    while (chosen < g_ws_size) {
        int best = -1;
        for (int i = 0; i < ASB_WS_APPS; i++) {
            const asb_ws_app_t *a = &g_mem.app[i];
            if (!a->hash || a->ret < 1.0f || asb_ws_has(a->pkg) >= 0) continue;
            if (best < 0 || a->ret > g_mem.app[best].ret) best = i;
        }
        if (best < 0) break;
        asb_ws_add(g_mem.app[best].pkg, g_mem.app[best].hash, WS_FREQ);
        chosen++;
    }
    g_ws_built_ts = wall > 0 ? wall : 1;
    g_mem.ws_builds++;
    g_mem_sum_dirty = 1;
}

/* Query (R5 in stage 4, T3/T4 here): 0 not in the set, 1 chosen, 2 pinned. */
static int asb_ws_member(const char *pkg) {
    if (!pkg || !*pkg) return 0;
    int i = asb_ws_has(pkg);
    if (i < 0) return 0;
    return g_ws[i].why == WS_PIN ? 2 : 1;
}
/* In force for the other owners now: a pin always; a chosen app once the class acts. */
static int asb_ws_protects(const char *pkg) {
    int m = asb_ws_member(pkg);
    return m == 2 || (m == 1 && g_mem_mode_now == MM_ACT);
}

/* The list the shell owners read (background cleaning, the restart guard): what is in force. */
static void asb_ws_file_write(void) {
    char buf[sizeof(g_ws_file_last)];
    size_t o = 0;
    buf[0] = 0;
    for (int i = 0; i < g_ws_n; i++) {
        if (!(g_ws[i].why == WS_PIN || g_mem_mode_now == MM_ACT)) continue;
        int w = snprintf(buf + o, sizeof(buf) - o, "%s\n", g_ws[i].pkg);
        if (w < 0 || (size_t)w >= sizeof(buf) - o) break;
        o += (size_t)w;
    }
    if (g_ws_file_set && !strcmp(buf, g_ws_file_last)) return;
    if (!buf[0]) { if (remove(ASB_MEM_WS_FILE) == 0 || errno == ENOENT) { g_ws_file_set = 1; g_ws_file_last[0] = 0; } return; }
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_MEM_WS_FILE);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    int ok = fputs(buf, f) >= 0;
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_MEM_WS_FILE) != 0) { remove(tmp); return; }
    asb_mm_cpy(g_ws_file_last, buf, sizeof(g_ws_file_last));
    g_ws_file_set = 1;
}

/* ---- T3 / T4: compress instead of kill -------------------------------------------------------- */
static int asb_cmp_pidfd_impl(int pid) { return (int)syscall(ASB_SYS_PIDFD_OPEN, pid, 0); }
static long asb_cmp_madv_impl(int pidfd, const struct iovec *iov, int n) {
    return (long)syscall(ASB_SYS_PROCESS_MADVISE, pidfd, iov, (size_t)n, MADV_PAGEOUT, 0u);
}
static void asb_cmp_close(int fd) { if (g_cmp_close_fn) g_cmp_close_fn(fd); else if (fd >= 0) close(fd); }

/* G7 + owner's decision: the KRILIKD kernel, and process_madvise that answers. Probed once on
 * this process (pidfd_open on ourselves, an empty process_madvise must return 0). */
static int asb_cmp_gate(void) {
    if (access(ASB_MEM_KRILIKD, R_OK) != 0) { g_cmp_why = "stock_kernel"; return 0; }
    if (g_cmp_sup < 0) {
        int fd = (g_cmp_pidfd_fn ? g_cmp_pidfd_fn : asb_cmp_pidfd_impl)((int)getpid());
        if (fd < 0) { g_cmp_sup = 0; g_cmp_why = "no_pidfd_open"; }
        else {
            struct iovec iv = { NULL, 0 };
            long r = (g_cmp_madv_fn ? g_cmp_madv_fn : asb_cmp_madv_impl)(fd, &iv, 0);
            asb_cmp_close(fd);
            g_cmp_sup = r == 0 ? 1 : 0;
            g_cmp_why = r == 0 ? "ok" : "no_process_madvise";
        }
    }
    if (g_cmp_sup == 1) g_cmp_why = "ok";
    return g_cmp_sup == 1;
}

typedef struct { int pid; char pkg[64]; long anon_kb; } asb_cmp_proc_t;
static asb_cmp_proc_t g_cmp_sel[ASB_CMP_PROCS];
static int g_cmp_sel_n = 0, g_cmp_sel_apps = 0;

/* An app the user left at least ASB_CMP_COLD_S ago (or never had in front recently). */
static int asb_cmp_cold(const char *pkg, long wall) {
    uint64_t h = asb_mem_hash(pkg);
    for (int i = 0; i < ASB_MT_APPS; i++)
        if (g_mt.app[i].hash == h && g_mt.app[i].last_front > 0 && wall >= (long)g_mt.app[i].last_front &&
            wall - (long)g_mt.app[i].last_front < ASB_CMP_COLD_S) return 0;
    asb_ws_app_t *a = asb_ws_app(h, pkg, 0);
    if (a && a->last_ts > 0 && wall >= (long)a->last_ts && wall - (long)a->last_ts < ASB_CMP_COLD_S) return 0;
    return 1;
}

/* Pick the processes of the cold cached apps outside the working set: the apps with the most
 * resident anonymous memory first (the most room for one pass), within the bounds. */
static int asb_cmp_select(int max_apps, const char *front, long wall) {
    static asb_cmp_proc_t c[ASB_CMP_CAND];
    int nc = 0;
    g_cmp_sel_n = 0; g_cmp_sel_apps = 0;
    DIR *d = opendir(ASB_MEM_PROC);
    if (!d) return 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL && nc < ASB_CMP_CAND) {
        if (!isdigit((unsigned char)e->d_name[0])) continue;
        int pid = atoi(e->d_name);
        if (pid <= 1) continue;
        char path[160], buf[1024];
        snprintf(path, sizeof(path), ASB_MEM_PROC "/%d/status", pid);
        if (asb_mm_read(path, buf, sizeof(buf)) <= 0) continue;
        char *u = strstr(buf, "\nUid:");
        if (!u) continue;
        long appid = strtol(u + 5, NULL, 10) % 100000L;
        if (appid < 10000 || appid > 19999) continue;              /* apps only, never system_server */
        snprintf(path, sizeof(path), ASB_MEM_PROC "/%d/oom_score_adj", pid);
        if (asb_mm_read(path, buf, sizeof(buf)) <= 0 || atoi(buf) < ASB_CMP_ADJ) continue;   /* cached only */
        snprintf(path, sizeof(path), ASB_MEM_PROC "/%d/cmdline", pid);
        char name[128];
        if (asb_mm_read(path, name, sizeof(name)) <= 0) continue;
        char *colon = strchr(name, ':');
        if (colon) *colon = 0;
        if (!asb_mem_pkg_ok(name)) continue;
        if ((front && !strcmp(name, front)) || asb_ws_member(name) || !asb_cmp_cold(name, wall)) continue;
        snprintf(path, sizeof(path), ASB_MEM_PROC "/%d/smaps_rollup", pid);
        long anon = asb_mem_kb(path, "Anonymous");
        if (anon <= 0) continue;
        c[nc].pid = pid;
        asb_mm_cpy(c[nc].pkg, name, sizeof(c[nc].pkg));
        c[nc].anon_kb = anon;
        nc++;
    }
    closedir(d);
    /* per app: the sum, then the biggest apps first */
    while (g_cmp_sel_apps < max_apps && g_cmp_sel_n < ASB_CMP_PROCS) {
        const char *best = NULL;
        long bsum = 0;
        for (int i = 0; i < nc; i++) {
            if (!c[i].pid) continue;
            long s = 0;
            for (int j = 0; j < nc; j++) if (c[j].pid && !strcmp(c[j].pkg, c[i].pkg)) s += c[j].anon_kb;
            if (s > bsum || (s == bsum && best && strcmp(c[i].pkg, best) < 0)) { bsum = s; best = c[i].pkg; }
        }
        if (!best || bsum < ASB_CMP_MIN_KB) break;
        char pick[64];
        asb_mm_cpy(pick, best, sizeof(pick));
        for (int j = 0; j < nc; j++) {
            if (!c[j].pid || strcmp(c[j].pkg, pick)) continue;
            if (g_cmp_sel_n < ASB_CMP_PROCS) g_cmp_sel[g_cmp_sel_n++] = c[j];
            c[j].pid = 0;
        }
        g_cmp_sel_apps++;
    }
    return g_cmp_sel_apps;
}

/* MADV_PAGEOUT over the private anonymous mappings of one process, within budget_kb. Returns the
 * bytes advised (>= 0) or -errno; *moved_kb: how much more swap it holds afterwards (read back). */
static long asb_cmp_pageout(int pid, long budget_kb, long *moved_kb) {
    if (moved_kb) *moved_kb = 0;
    char path[160];
    snprintf(path, sizeof(path), ASB_MEM_PROC "/%d/maps", pid);
    FILE *f = fopen(path, "r");
    if (!f) return -ESRCH;
    static struct iovec iov[ASB_CMP_IOV];
    int n = 0;
    unsigned long long left = (unsigned long long)(budget_kb > 0 ? budget_kb : 0) * 1024ull;
    char line[512];
    while (n < ASB_CMP_IOV && left > 0 && fgets(line, sizeof(line), f)) {
        unsigned long long a = 0, b = 0, ino = 0;
        char perm[8] = "", dev[16] = "", tail[256] = "";
        unsigned long long off = 0;
        int k = sscanf(line, "%llx-%llx %7s %llx %15s %llu %255[^\n]", &a, &b, perm, &off, dev, &ino, tail);
        if (k < 6 || b <= a || ino != 0 || strlen(perm) < 4) continue;
        if (perm[0] != 'r' || perm[1] != 'w' || perm[3] != 'p') continue;
        char *t = tail;
        while (*t == ' ' || *t == '\t') t++;
        if (*t && strncmp(t, "[anon:", 6) != 0 && strcmp(t, "[heap]") != 0) continue;   /* private anonymous only */
        unsigned long long len = b - a;
        if (len > left) len = left & ~4095ull;
        if (!len) break;
        iov[n].iov_base = (void *)(uintptr_t)a;
        iov[n].iov_len = (size_t)len;
        left -= len;
        n++;
    }
    fclose(f);
    if (!n) return 0;
    snprintf(path, sizeof(path), ASB_MEM_PROC "/%d/smaps_rollup", pid);
    long sw0 = asb_mem_kb(path, "Swap");
    int fd = (g_cmp_pidfd_fn ? g_cmp_pidfd_fn : asb_cmp_pidfd_impl)(pid);
    if (fd < 0) return -(errno ? errno : ESRCH);
    long r = (g_cmp_madv_fn ? g_cmp_madv_fn : asb_cmp_madv_impl)(fd, iov, n);
    int er = errno;
    asb_cmp_close(fd);
    if (r < 0) return -(er ? er : EINVAL);
    long sw1 = asb_mem_kb(path, "Swap");
    if (moved_kb && sw0 >= 0 && sw1 >= sw0) *moved_kb = sw1 - sw0;
    return r;
}

static char g_mem_heavy_why[12];
/* One pass (T3 at screen-off, T4 before a heavy start): selected, then advised (act) or counted
 * (report). Never more than the bounds, never the working set, never kills. */
static void asb_cmp_pass(int heavy, int act, const char *front, long wall) {
    int max_apps = heavy ? ASB_HEAVY_APPS : ASB_CMP_APPS;
    long budget = heavy ? ASB_HEAVY_KB : ASB_CMP_KB;
    int apps = asb_cmp_select(max_apps, front, wall);
    long kb = 0, done_kb = 0, moved = 0;
    char pk[160] = "";
    size_t po = 0;
    for (int i = 0; i < g_cmp_sel_n; i++) {
        kb += g_cmp_sel[i].anon_kb;
        int first = 1;
        for (int j = 0; j < i; j++) if (!strcmp(g_cmp_sel[j].pkg, g_cmp_sel[i].pkg)) first = 0;
        if (first) {
            int w = snprintf(pk + po, sizeof(pk) - po, "%s%s", po ? "," : "", g_cmp_sel[i].pkg);
            if (w > 0 && (size_t)w < sizeof(pk) - po) po += (size_t)w;
        }
        if (!act || budget - done_kb <= 0) continue;
        long mv = 0;
        long r = asb_cmp_pageout(g_cmp_sel[i].pid, budget - done_kb, &mv);
        if (r < 0) {
            g_mem.cmp_errors++;
            if (r == -ENOSYS || r == -EINVAL) { g_cmp_sup = 0; g_cmp_why = "no_process_madvise"; break; }
            continue;
        }
        done_kb += r / 1024;
        moved += mv;
    }
    if (kb > budget) kb = budget;
    if (heavy) {
        g_mem.heavy_passes++;
        g_mem.heavy_last_ts = (uint32_t)wall;
        if (act) { g_mem.heavy_apps += (uint32_t)apps; g_mem.heavy_kb += (uint64_t)done_kb; g_mem.heavy_swap_kb += (uint64_t)moved; }
        else { g_mem.heavy_would_apps += (uint32_t)apps; g_mem.heavy_would_kb += (uint64_t)kb; }
    } else {
        g_mem.cmp_passes++;
        g_mem.cmp_last_ts = (uint32_t)wall;
        if (act) { g_mem.cmp_apps += (uint32_t)apps; g_mem.cmp_kb += (uint64_t)done_kb; g_mem.cmp_swap_kb += (uint64_t)moved; }
        else { g_mem.cmp_would_apps += (uint32_t)apps; g_mem.cmp_would_kb += (uint64_t)kb; }
    }
    snprintf(g_cmp_last, sizeof(g_cmp_last), "%s|%s|at=%ld|apps=%d|kb=%ld|pages=%ld|done_kb=%ld|swap_kb=%ld|pkgs=%s",
             heavy ? (!strcmp(g_mem_heavy_why, "habit") ? "heavy_ahead" : "heavy_start") : "screen_off", act ? "acted" : "would", wall, apps, kb, kb / 4, done_kb, moved, pk[0] ? pk : "-");
    g_mem_dirty = 1; g_mem_sum_dirty = 1;
}

/* T4 makes room for a heavy start. With a quarter of the RAM already available there is none
 * to make: the pass would walk /proc, read every cached process and push up to 128 MiB to zram
 * inside the governor's tick, at the moment the game or the camera opens, and the apps it
 * compressed fault back in when the user returns to them. A meminfo without MemAvailable is
 * no evidence of room: the pass runs as before. */
static int asb_heavy_room_free(void) {
    long avail = asb_mem_kb(ASB_MEM_MEMINFO, "MemAvailable");
    long total = asb_mem_total_kb();
    return avail > 0 && total > 0 && (long long)avail * 100 >= (long long)total * ASB_HEAVY_ROOM_PCT;
}

/* T4: a heavy start is here or due. reason: "game", "camera", or "habit" - Smart V8 stage 5 (U4):
 * the heavy-session habit says a game starts within minutes, so the room is made before it. The
 * same pass, the same bounds, the same report-first mode and guard as at the start itself. */
static int g_mem_heavy_req = 0;
static unsigned long g_mem_heavy_habit = 0;
__attribute__((unused))
static void asb_mem_heavy_ahead(const char *reason) {
    snprintf(g_mem_heavy_why, sizeof(g_mem_heavy_why), "%.11s", reason && *reason ? reason : "-");
    if (reason && !strcmp(reason, "habit")) g_mem_heavy_habit++;
    g_mem_heavy_req = 1;
}

/* ---- T5: memory policy by RAM size ------------------------------------------------------------ */
static int asb_t5_cand(int k, long kb) {
    double gib = kb > 0 ? (double)kb / (1024.0 * 1024.0) : 0.0;
    int big = gib >= 14.0;
    switch (k) {
    case T5K_SWAP:  return big ? -10 : 15;      /* plenty of RAM: less zram churn; less RAM: keep more apps alive in zram */
    case T5K_WMARK: return big ? 30 : 100;      /* the screen-on reclaim gap */
    case T5K_TTL:   return big ? 2000 : 1000;   /* the owner's own two values */
    }
    return 0;
}
static const char *asb_t5_node(int k) {
    return k == T5K_SWAP ? ASB_MEM_NODE_SWAP : k == T5K_WMARK ? ASB_MEM_NODE_WMARK : ASB_MEM_NODE_TTL;
}
/* G7: a knob without its node is hidden; one that comes back waits again. */
static void asb_t5_probe(void) {
    long kb = asb_mem_total_kb();
    for (int k = 0; k < T5K_N; k++) {
        asb_t5_knob_t *x = &g_mem.knob[k];
        int has = access(asb_t5_node(k), R_OK) == 0;
        x->cand = (int16_t)asb_t5_cand(k, kb);
        if (!has && x->state != T5S_HIDDEN) {
            if (x->state == T5S_TRIAL && g_mem.t5_cur == k) g_mem.t5_arm = 0;
            x->state = T5S_HIDDEN;
        }
        else if (has && x->state == T5S_HIDDEN) x->state = T5S_WAIT;
    }
}
/* The values Smart chose, for the owners: kept winners, and the candidate of a B block. */
static void asb_t5_choice_write(void) {
    char buf[sizeof(g_mem_choice_last)];
    size_t o = 0;
    buf[0] = 0;
    if (g_mem_mode_now == MM_ACT) {
        for (int k = 0; k < T5K_N; k++) {
            const asb_t5_knob_t *x = &g_mem.knob[k];
            int on = x->state == T5S_WON || (x->state == T5S_TRIAL && g_mem.t5_cur == k && g_mem.t5_arm == 1);
            if (!on) continue;
            int w = snprintf(buf + o, sizeof(buf) - o, "%s=%d\n", g_t5_keys[k], x->cand);
            if (w > 0 && (size_t)w < sizeof(buf) - o) o += (size_t)w;
        }
    }
    if (!strcmp(buf, g_mem_choice_last)) return;
    if (!buf[0]) remove(ASB_MEM_CHOICE);
    else {
        char tmp[256];
        snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_MEM_CHOICE);
        FILE *f = fopen(tmp, "w");
        if (!f) return;
        int ok = fputs(buf, f) >= 0;
        if (fclose(f) != 0) ok = 0;
        if (!ok || rename(tmp, ASB_MEM_CHOICE) != 0) { remove(tmp); return; }
    }
    asb_mm_cpy(g_mem_choice_last, buf, sizeof(g_mem_choice_last));
    g_mem_choice_changed = 1;
}
static void asb_t5_block_add(asb_t5_knob_t *x, int arm, const asb_mem_cnt_t *at, const asb_mem_cnt_t *now) {
    if (arm < 0 || arm > 1) return;
    if (now->warm >= at->warm) x->warm[arm] += (uint32_t)(now->warm - at->warm);
    if (now->cold >= at->cold) x->cold[arm] += (uint32_t)(now->cold - at->cold);
    if (now->jfr >= at->jfr) x->jfr[arm] += (uint32_t)(now->jfr - at->jfr);
    if (now->jjk >= at->jjk) x->jjk[arm] += (uint32_t)(now->jjk - at->jjk);
    if (x->blocks[arm] < 65535) x->blocks[arm]++;
}
static int asb_t5_verdict(asb_t5_knob_t *x) {
    if (x->blocks[0] < ASB_T5_MIN_BLOCKS || x->blocks[1] < ASB_T5_MIN_BLOCKS) return -1;
    uint32_t na = x->warm[0] + x->cold[0], nb = x->warm[1] + x->cold[1];
    if (na < ASB_T5_MIN_RET || nb < ASB_T5_MIN_RET) return -1;
    double pa = 100.0 * x->warm[0] / na, pb = 100.0 * x->warm[1] / nb;
    int jank_ok = 1;
    if (x->jfr[0] >= ASB_G3_MIN_FR && x->jfr[1] >= ASB_G3_MIN_FR) {
        double ja = 1000.0 * x->jjk[0] / x->jfr[0], jb = 1000.0 * x->jjk[1] / x->jfr[1];
        jank_ok = jb <= ja + ASB_T5_JANK_X10;
    }
    return (pb >= pa + ASB_T5_WIN_PTS && jank_ok) ? T5S_WON : T5S_SAME;
}
static void asb_t5_tick(const asb_mem_in_t *in, int psi) {
    int k = g_mem.t5_cur;
    if (k < 0 || k >= T5K_N) {
        /* every knob decided or hidden: a node that came back (its knob waits again) is next */
        for (k = 0; k < T5K_N && g_mem.knob[k].state != T5S_WAIT; k++) {}
        if (k >= T5K_N) { asb_t5_choice_write(); return; }
        g_mem.t5_cur = k; g_mem.t5_arm = 0; g_mem_dirty = 1;
    }
    asb_t5_knob_t *x = &g_mem.knob[k];
    /* next knob when this one is decided or hidden */
    if (x->state != T5S_WAIT && x->state != T5S_TRIAL) {
        g_mem.t5_cur = k + 1; g_mem.t5_arm = 0; g_mem_dirty = 1;
        asb_t5_choice_write();
        return;
    }
    if (g_mem_mode_now != MM_ACT || !in->smart) {
        /* report: no trial runs; a trial in progress goes back to the owner's own value */
        if (x->state == T5S_TRIAL && g_mem.t5_arm == 1) { g_mem.t5_arm = 0; g_mem_dirty = 1; }
        asb_t5_choice_write();
        return;
    }
    asb_mem_cnt_t now = asb_mem_cnt_now(0);
    if (x->state == T5S_WAIT) {
        x->state = T5S_TRIAL; g_mem.t5_arm = 0; g_mem.t5_block_ts = (uint32_t)in->wall; g_mem.t5_at = now; g_mem_dirty = 1;
    }
    /* G3 inside a B block: judged against the owner's own value (the A blocks so far) */
    if (g_mem.t5_arm == 1) {
        asb_g3_read_t b, a, n;
        asb_mem_cnt_t bc = { x->warm[0], x->cold[0], x->jfr[0], x->jjk[0] };
        asb_mem_g3_read(&b, &bc, (int)g_mem_psi_base);
        asb_mem_g3_read(&a, &g_mem.t5_at, -1);
        asb_mem_g3_read(&n, &now, psi);
        int g = asb_g3_judge(g_mem_g3_t5, &b, &a, &n, in->wall);
        if (g >= 0) {
            x->state = T5S_GUARD; x->guard = (uint8_t)g; x->verdict_ts = (uint32_t)in->wall;
            g_mem.t5_arm = 0; g_mem.t5_cur = k + 1; g_mem_dirty = 1; g_mem_sum_dirty = 1;
            asb_t5_choice_write();
            return;
        }
    }
    if (in->wall - (long)g_mem.t5_block_ts >= ASB_T5_BLOCK_S || in->wall < (long)g_mem.t5_block_ts) {
        if (in->wall >= (long)g_mem.t5_block_ts) asb_t5_block_add(x, g_mem.t5_arm, &g_mem.t5_at, &now);
        int v = asb_t5_verdict(x);
        if (v >= 0) {
            x->state = (uint8_t)v; x->verdict_ts = (uint32_t)in->wall;
            g_mem.t5_arm = 0; g_mem.t5_cur = k + 1;
        } else {
            g_mem.t5_arm = g_mem.t5_arm ? 0 : 1;
        }
        g_mem.t5_block_ts = (uint32_t)in->wall; g_mem.t5_at = now;
        g_mem_dirty = 1; g_mem_sum_dirty = 1;
    }
    asb_t5_choice_write();
}

/* ---- the tick --------------------------------------------------------------------------------- */
static void asb_mem_summary_write(long wall);

static void asb_mem_tick(const asb_mem_in_t *in) {
    if (!g_mem_loaded || !in) return;
    long wall = in->wall;
    g_mem_cfg = in->cfg;
    /* the report period: distinct days the class ran under Smart */
    if (in->cfg > 0 && in->smart) {
        uint32_t d = asb_mem_day(wall);
        if (d != g_mem.last_day) { g_mem.last_day = d; g_mem.days++; g_mem_dirty = 1; g_mem_sum_dirty = 1; asb_t5_probe(); }
    }
    int mode = asb_mem_mode(in->cfg);
    if (mode != g_mem_mode_now) { g_mem_mode_now = mode; g_ws_built_ts = 0; g_mem_sum_dirty = 1; }
    /* memory stalls: the average while nothing acts is the guards' baseline */
    if (in->psi_some_x100 >= 0) {
        g_mem_psi_sum += in->psi_some_x100; g_mem_psi_n++;
        if (g_mem_psi_n >= 1000) { g_mem_psi_sum /= 2; g_mem_psi_n /= 2; }
    }
    int psi = g_mem_psi_n ? (int)(g_mem_psi_sum / g_mem_psi_n) : -1;
    /* acceptance: the stage-0 measurement grows until the levers first act, then it is frozen */
    /* The stall guard's baseline is the average while nothing acted. It is kept in the store
     * (pad1 = the value + 1): in RAM alone it was gone after the first restart and the guard
     * judged nothing from then on. And it is an average, not the first reading after a start:
     * where the kernel has PSI, the levers' first day waits ten minutes of readings. */
    if (in->psi_some_x100 >= 0 && !g_mem_psi_t0) g_mem_psi_t0 = wall;
    if (mode == MM_ACT && in->smart && !g_mem.act_since &&
        (in->psi_some_x100 < 0 || wall - g_mem_psi_t0 >= ASB_MEM_PSI_BASE_S || wall < g_mem_psi_t0)) {
        g_mem.act_since = (uint32_t)wall;
        g_mem.cmp_base = asb_mem_cnt_now(0);
        g_mem_psi_base = psi;
        g_mem.pad1 = psi >= 0 ? (uint32_t)psi + 1 : 0;
        g_mem_dirty = 1;
    }
    if (!g_mem.act_since) {
        g_mem.s0_4h = asb_mem_cnt_now(1); g_mem.s0_30m = asb_mem_cnt_now(0);
        g_mem_psi_base = psi;
    }
    /* T2: rebuilt on an app switch, a mode or pin change, every ten minutes */
    asb_ws_decay(wall);
    if (in->cfg > 0) {
        if (in->front_hash != g_ws_front || !g_ws_built_ts || wall - g_ws_built_ts >= ASB_WS_REBUILD_S || wall < g_ws_built_ts) {
            g_ws_front = in->front_hash;
            asb_ws_build(wall);
        }
    } else {
        /* off: Smart chooses nothing, a pin is the user's own and stays in force */
        g_ws_n = 0; g_ws_built_ts = 0;
        for (int i = 0; i < g_ws_npins; i++) asb_ws_add(g_ws_pins[i], 0, WS_PIN);
    }
    asb_ws_file_write();
    /* T3 / T4: KRILIKD only (G7), Smart only, never under a thermal limit, after a guard held off */
    if (in->screen_on) g_mem_off_since = 0;
    else if (!g_mem_off_since) g_mem_off_since = wall;
    int heavy = in->heavy_start || g_mem_heavy_req;
    if (in->heavy_start) snprintf(g_mem_heavy_why, sizeof(g_mem_heavy_why), "start");
    g_mem_heavy_req = 0;
    if (heavy) { g_mem.heavy_events++; g_mem_dirty = 1; }
    if (g_mem.cmp_hold_until && (wall >= (long)g_mem.cmp_hold_until || (long)g_mem.cmp_hold_until - wall > ASB_MEM_HOLD_S)) {
        g_mem.cmp_hold_until = 0; g_mem.cmp_base = asb_mem_cnt_now(0); g_mem_dirty = 1;   /* a fresh comparison */
    }
    int held = g_mem.cmp_hold_until != 0;
    if (in->cfg > 0 && in->smart && !in->thermal && !held) {
        int act = mode == MM_ACT;
        if (heavy && (!g_mem.heavy_last_ts || wall - (long)g_mem.heavy_last_ts >= ASB_HEAVY_GAP_S || wall < (long)g_mem.heavy_last_ts) &&
            asb_cmp_gate()) {
            if (!asb_heavy_room_free()) asb_cmp_pass(1, act, in->front_pkg, wall);
            else { g_mem.heavy_skip_room++; g_mem_dirty = 1; g_mem_sum_dirty = 1; }
        } else if (!in->screen_on && in->idle && !in->morning && g_mem_off_since && wall - g_mem_off_since >= ASB_CMP_OFF_S &&
                 (!g_mem.cmp_last_ts || wall - (long)g_mem.cmp_last_ts >= ASB_CMP_GAP_S || wall < (long)g_mem.cmp_last_ts) &&
                 asb_cmp_gate())
            asb_cmp_pass(0, act, NULL, wall);
    }
    /* G3 for T3/T4 once they act: what happened since they began against everything before */
    if (mode == MM_ACT && g_mem.act_since && !held && (g_mem.cmp_apps > 0 || g_mem.heavy_apps > 0)) {
        asb_g3_read_t b, n;
        asb_mem_g3_read(&b, &g_mem.cmp_base, (int)g_mem_psi_base);
        asb_mem_cnt_t c = asb_mem_cnt_now(0);
        asb_mem_g3_read(&n, &c, psi);
        int g = asb_g3_judge(g_mem_g3_cmp, &b, &b, &n, wall);
        if (g >= 0) {
            g_mem.cmp_guard = g; g_mem.cmp_guard_ts = (uint32_t)wall;
            g_mem.cmp_hold_until = (uint32_t)(wall + ASB_MEM_HOLD_S);
            g_mem_dirty = 1; g_mem_sum_dirty = 1;
        }
    }
    /* T5 */
    if (in->cfg > 0) asb_t5_tick(in, psi);
    else if (g_mem_choice_last[0]) { g_mem_mode_now = MM_OFF; asb_t5_choice_write(); }
    asb_mem_save(wall, 0);
    if (g_mem_sum_dirty && (!g_mem_sum_ts || wall - g_mem_sum_ts >= ASB_MEM_SUM_S || wall < g_mem_sum_ts)) {
        asb_mem_summary_write(wall);
        g_mem_sum_dirty = 0; g_mem_sum_ts = wall;
    }
}

/* ---- acceptance: the 4-hour warm returns and the post-switch jank against stage 0 ------------- */
static void asb_mem_accept(int *s0_pct, long *s0_n, int *now_pct, long *now_n, const char **verdict,
                           int *s0_j, int *now_j, const char **jverdict) {
    asb_mem_cnt_t s = g_mem.s0_4h, c = asb_mem_cnt_now(1);
    long sn = (long)(s.warm + s.cold);
    long nw = g_mem.act_since ? (long)(c.warm - s.warm) : 0, nn = g_mem.act_since ? (long)(c.warm + c.cold - s.warm - s.cold) : 0;
    *s0_n = sn; *now_n = nn;
    *s0_pct = sn > 0 ? (int)(100.0 * (double)s.warm / (double)sn + 0.5) : -1;
    *now_pct = nn > 0 ? (int)(100.0 * (double)nw / (double)nn + 0.5) : -1;
    if (sn < ASB_MEM_ACC_RET || nn < ASB_MEM_ACC_RET) *verdict = "needs_device_data";
    else *verdict = *now_pct > *s0_pct ? "higher" : "not_higher";
    asb_mem_cnt_t s3 = g_mem.s0_30m, c3 = asb_mem_cnt_now(0);
    long sf = (long)s3.jfr, nf = g_mem.act_since ? (long)(c3.jfr - s3.jfr) : 0;
    *s0_j = sf > 0 ? (int)(1000.0 * (double)s3.jjk / (double)sf + 0.5) : -1;
    *now_j = nf > 0 ? (int)(1000.0 * (double)(c3.jjk - s3.jjk) / (double)nf + 0.5) : -1;
    if (sf < ASB_MEM_ACC_FR || nf < ASB_MEM_ACC_FR) *jverdict = "needs_device_data";
    else *jverdict = *now_j > *s0_j ? "higher" : "not_higher";
}

/* ---- what asbdiag and the WebUI read ------------------------------------------------------------ */
static void asb_mem_summary_write(long wall) {
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_MEM_SUMMARY);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    long kb = asb_mem_total_kb();
    fprintf(f, "# Smart V8 stage 3: memory levers (R7: working set, compress instead of kill, room before a heavy start, memory policy), report first\n");
    fprintf(f, "mem|mode=%s|cfg=%d|days=%u|need_days=%u|ram_gb=%.1f|ws_size=%d|act_since=%u\n", g_mm_names[g_mem_mode_now & 3],
            g_mem_cfg, g_mem.days, ASB_MEM_REPORT_DAYS, kb > 0 ? (double)kb / (1024.0 * 1024.0) : 0.0, asb_ws_size_for(kb), g_mem.act_since);
    int sp, np, sj, nj;
    long sn, nn;
    const char *v, *jv;
    asb_mem_accept(&sp, &sn, &np, &nn, &v, &sj, &nj, &jv);
    fprintf(f, "accept|s0_warm_pct_4h=%d|s0_n_4h=%ld|now_warm_pct_4h=%d|now_n_4h=%ld|verdict=%s|s0_jank_x10=%d|now_jank_x10=%d|jank_verdict=%s\n",
            sp, sn, np, nn, v, sj, nj, jv);
    for (int i = 0; i < g_ws_n; i++) {
        asb_ws_app_t *a = asb_ws_app(g_ws[i].hash, g_ws[i].pkg, 0);
        fprintf(f, "ws|%s|%s|%.1f|%u|%u|%s\n", g_ws[i].pkg, g_ws_why[g_ws[i].why & 3], a ? a->ret : 0.0f, a ? a->warm : 0u, a ? a->cold : 0u,
                asb_ws_protects(g_ws[i].pkg) ? "protected" : "would_protect");
    }
    fprintf(f, "pins|n=%d", g_ws_npins);
    for (int i = 0; i < g_ws_npins; i++) fprintf(f, "|%s", g_ws_pins[i]);
    fprintf(f, "\n");
    for (int i = 0, shown = 0; i < ASB_WS_APPS && shown < 12; i++) {
        const asb_ws_app_t *a = &g_mem.app[i];
        if (!a->hash || a->ret < 0.5f) continue;
        fprintf(f, "ret|%s|%.1f|%u|%u\n", a->pkg, a->ret, a->warm, a->cold);
        shown++;
    }
    int gate = access(ASB_MEM_KRILIKD, R_OK) == 0;
    fprintf(f, "cmp|gate=%s|krilikd=%d|syscall=%d|passes=%u|would_apps=%u|would_kb=%llu|apps=%u|kb=%llu|swap_kb=%llu|errors=%u|guard=%s|guard_ts=%u|hold_until=%u\n",
            gate ? g_cmp_why : "stock_kernel", gate, g_cmp_sup, g_mem.cmp_passes, g_mem.cmp_would_apps, (unsigned long long)g_mem.cmp_would_kb,
            g_mem.cmp_apps, (unsigned long long)g_mem.cmp_kb, (unsigned long long)g_mem.cmp_swap_kb, g_mem.cmp_errors,
            g_mem.cmp_guard >= 0 && g_mem.cmp_guard < G3_N ? g_g3_names[g_mem.cmp_guard] : "-", g_mem.cmp_guard_ts, g_mem.cmp_hold_until);
    fprintf(f, "heavy|events=%u|passes=%u|would_apps=%u|would_kb=%llu|apps=%u|kb=%llu|swap_kb=%llu|skip_room=%d\n", g_mem.heavy_events, g_mem.heavy_passes,
            g_mem.heavy_would_apps, (unsigned long long)g_mem.heavy_would_kb,
            g_mem.heavy_apps, (unsigned long long)g_mem.heavy_kb, (unsigned long long)g_mem.heavy_swap_kb, g_mem.heavy_skip_room);
    if (g_cmp_last[0]) fprintf(f, "cmplast|%s\n", g_cmp_last);
    for (int k = 0; k < T5K_N; k++) {
        const asb_t5_knob_t *x = &g_mem.knob[k];
        uint32_t na = x->warm[0] + x->cold[0], nb = x->warm[1] + x->cold[1];
        fprintf(f, "t5|%s|state=%s|cand=%d|now=%d|blocks=%u/%u|warm_a=%d|warm_b=%d|n=%u/%u|guard=%s\n", g_t5_names[k],
                g_t5s_names[x->state < 6 ? x->state : 0], x->cand, g_mem.t5_cur == k ? (g_mem.t5_arm ? 1 : 0) : -1,
                x->blocks[0], x->blocks[1], na ? (int)(100.0 * x->warm[0] / na + 0.5) : -1, nb ? (int)(100.0 * x->warm[1] / nb + 0.5) : -1,
                na, nb, x->state == T5S_GUARD && x->guard < G3_N ? g_g3_names[x->guard] : "-");
    }
    asb_g3_table_line(f);
    (void)wall;
    fclose(f);
    rename(tmp, ASB_MEM_SUMMARY);
}

static void asb_mem_state(FILE *f) {
    int sp, np, sj, nj;
    long sn, nn;
    const char *v, *jv;
    asb_mem_accept(&sp, &sn, &np, &nn, &v, &sj, &nj, &jv);
    fprintf(f, "mem_mode=%s\nmem_days=%u\nmem_act_since=%u\nws_size=%d\nws_n=%d\nws_pins=%d\n", g_mm_names[g_mem_mode_now & 3], g_mem.days,
            g_mem.act_since, g_ws_size, g_ws_n, g_ws_npins);
    fprintf(f, "mem_accept=%s\nmem_s0_warm_pct_4h=%d\nmem_now_warm_pct_4h=%d\nmem_accept_jank=%s\n", v, sp, np, jv);
    fprintf(f, "cmp_gate=%s\ncmp_passes=%u\ncmp_would_apps=%u\ncmp_apps=%u\ncmp_hold_until=%u\n",
            access(ASB_MEM_KRILIKD, R_OK) == 0 ? g_cmp_why : "stock_kernel", g_mem.cmp_passes, g_mem.cmp_would_apps, g_mem.cmp_apps,
            g_mem.cmp_hold_until);
    fprintf(f, "t5_knob=%s\nt5_arm=%d\n", g_mem.t5_cur >= 0 && g_mem.t5_cur < T5K_N ? g_t5_names[g_mem.t5_cur] : "done", g_mem.t5_arm);
}

#endif
