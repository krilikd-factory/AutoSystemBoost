#pragma once
/*
 * Smart lab (V66 dev8) - more settings that Smart tries for itself, one at a time, and keeps
 * only when the phone measured them cheaper.
 *
 * The Smart records (asb_record.h) learn two things: the screen-off CPU ceilings and the
 * screen-on lean of six situations. Everything else that decides the drain was still a fixed
 * rule: whether light traffic goes to LTE, how far a wake lifts the clocks, the memory bus,
 * and the lean of the few apps that take most of the screen-on time (one OnePlus 15 day:
 * two feed apps 69 % of it). The lab runs the same kind of experiment for each of those:
 *
 *  - radio        5G only when needed (LTE on light traffic) against 5G allowed, on mobile
 *                 data with the screen on - the modem's draw is not readable, the battery's is;
 *  - wake_lift    the unlock lift at the configured share against 15 points less, over
 *                 glances (screen-on stretches of 90 s or less), with SystemUI's frames; the
 *                 setting on trial applies to the wake and the first 90 s of a spell only,
 *                 a longer spell lifts at the best setting so far;
 *  - membus_on    the CPU-side memory-bus votes uncapped, at 75 % or at 55 % of the bus
 *                 maximum, only while the screen is calm (no touch for 10 s, no lift, no burst,
 *                 nothing heavy, no camera);
 *  - membus_off   the same votes uncapped, at 50 % or at the lowest step, on quiet deep idle;
 *  - app1..app3   the three apps that cost the most with the screen on, each with its own
 *                 lean: the situation's best, 0.1 toward economy, 0.1 toward headroom.
 *
 * How a setting wins - the records' rules, so the two agree:
 *  - blocks alternate the best setting so far and one challenger; each challenger block is
 *    compared with the champion block next to it, within 4 hours (12 for glances), 2.5 C of
 *    battery temperature and 25 points of charge, the same screen brightness band, and for
 *    the radio and the screen-off bus a mobile traffic volume within a factor of two;
 *  - it takes over when the pairs say it is at least 3 % cheaper with t >= 2.5 AND it does
 *    not make the cores sit at their ceiling more often (+8 points), the frames jankier (+1
 *    point where they are counted) or the battery warm faster (+1.5 C an hour); a challenger
 *    15 % dearer after three pairs is dropped; no verdict after 16 pairs (12 screen off) is a
 *    loss - the champion stays;
 *  - one screen-on experiment runs at a time, and none while the records are still trying a
 *    setting for the same situation: two experiments at once would each blur the other. An app
 *    the lab learns is left out of the records' situations altogether.
 *
 * Dynamics, not a snapshot. A verdict is not the end: the champion keeps being measured in
 * the blocks no experiment needs. If its cost rises 15 % above what it cost when it won, four
 * blocks running (an app update, a ROM update, a new network), the knob is tested again at
 * once instead of waiting for the 21-day re-check; if it falls, the reference follows it down.
 *
 * Pure logic with swappable readers (charge counter, frame counters, the bus nodes) for the
 * tests. The governor feeds one tick, the glances and the top apps, and reads the knobs back.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/stat.h>
#include <stdarg.h>
#include "asb_goal.h"     /* Smart V8 stage 5 (U9): the goal score of the new verdicts */
#include "asb_fleet.h"    /* Smart V8 stage 5 (U11): the fleet's hints order the trials */

#ifndef ASB_LAB_FILE
#define ASB_LAB_FILE        "/data/adb/asb/smart_lab.bin"
#endif
#ifndef ASB_LAB_SUMMARY
#define ASB_LAB_SUMMARY     "/dev/.asb/smart_lab.txt"
#endif
#ifndef ASB_LAB_RADIO_FILE
#define ASB_LAB_RADIO_FILE  "/dev/.asb/lab_radio"
#endif
/* What a FAIR kernel's task balancer is asked for with the screen on: "500000" = mainline's wait,
 * no file = the author's 0. runtime/asb_kernel_controls.sh reads it, while kernel_fair=auto. */
#ifndef ASB_LAB_FAIR_FILE
#define ASB_LAB_FAIR_FILE   "/dev/.asb/lab_fair"
#endif
#ifndef ASB_MEM_ROOT
#define ASB_MEM_ROOT        "/sys/devices/system/cpu/bus_dcvs"
#endif
#ifndef ASB_MEM_DEVFREQ
#define ASB_MEM_DEVFREQ     "/sys/class/devfreq"
#endif
/* Evolution Engine, stage 4: the one request file asb_evolution_exec.sh may write (tmpfs: gone
 * at reboot), the owner's account of what it did with it, and the Safe-mode marker. V66 test65:
 * the account is on /data, so windows kept before a reboot reach the resumed run (field: an A/A
 * lost its night to every morning reboot while the account lived on tmpfs). */
#ifndef ASB_LAB_EVO_PIN
#define ASB_LAB_EVO_PIN     "/dev/.asb/evo_pin"
#endif
#ifndef ASB_LAB_EVO_OUT
#define ASB_LAB_EVO_OUT     "/data/adb/asb/evolution/evo_lab.txt"
#endif
#ifndef ASB_LAB_EVO_SAFE
#define ASB_LAB_EVO_SAFE    "/dev/.asb/safe_mode"
#endif
#define ASB_LAB_MAGIC       0x4153424cu
#define ASB_LAB_VERSION     2
/* The lab's second store (Evolution plan, stages 1-4): what the new rules need beside the knob
 * record - each trial's pair differences, the champion-against-itself pairs, the stage of a
 * trial, the screen-off background model. A file of its own, so the first store's layout and
 * everything it learned stay as they are; lost or from another ROM/kernel, it starts empty. */
#ifndef ASB_LAB_X_FILE
#define ASB_LAB_X_FILE      "/data/adb/asb/smart_lab_x.bin"
#endif
#ifndef ASB_LAB_GATE_FILE
#define ASB_LAB_GATE_FILE   "/dev/.asb/evo_gate"
#endif
#ifndef ASB_LAB_EVO_AUTO
#define ASB_LAB_EVO_AUTO    "/data/adb/asb/evolution/auto"
#endif
#ifndef ASB_LAB_EVO_CONFIRM
#define ASB_LAB_EVO_CONFIRM "/data/adb/asb/evolution/confirm_each"
#endif
/* E18: what the engine aims at - one word, battery (the default), balance or performance. */
#ifndef ASB_LAB_EVO_GOAL
#define ASB_LAB_EVO_GOAL    "/data/adb/asb/evolution/goal"
#endif
#define ASB_LABX_MAGIC      0x3158424cu
#define ASB_LABX_VERSION    1
#define ASB_LABX_D          160

enum { LAB_RADIO = 0, LAB_LIFT, LAB_MEM_ON, LAB_MEM_OFF, LAB_APP0, LAB_APP1, LAB_APP2, LAB_MEM_MUS, LAB_FAIR, LAB_N };
/* Evolution plan E19: LAB_MEM_MUS, the bus cap while music plays with the screen off, came after
 * the app slots so a store of the seven older knobs is the same bytes up to it (see the load).
 * LAB_FAIR came after it the same way: how soon a KRILIKD FAIR kernel may move a task to a free
 * core while the screen is on. New knobs go to the end, and the older counts are listed here. */
#define LAB_N_OLD 7
static const int g_lab_old_n[] = { LAB_N_OLD, 8 };
#define LAB_OLD_SIZES ((int)(sizeof(g_lab_old_n) / sizeof(g_lab_old_n[0])))
static const char *const g_lab_names[LAB_N] = {
    "radio", "wake_lift", "membus_on", "membus_off", "app1", "app2", "app3", "membus_music", "krilikd_fair"
};
#define LAB_APPS 3

#define ASB_LAB_ON_BLOCK_S      600
#define ASB_LAB_ON_MIN_S        180
#define ASB_LAB_RADIO_MIN_S     240
#define ASB_LAB_APP_BLOCK_S     300
#define ASB_LAB_APP_MIN_S       120
#define ASB_LAB_OFF_BLOCK_S     2400
#define ASB_LAB_OFF_MIN_S       1200
#define ASB_LAB_MUS_BLOCK_S     1200
#define ASB_LAB_MUS_MIN_S       600
#define ASB_LAB_GLANCE_S        90
#define ASB_LAB_LIFT_GLANCES    6
#define ASB_LAB_LIFT_MIN_GL     3
#define ASB_LAB_LIFT_MAX_S      (4L * 3600)
#define ASB_LAB_LIFT_DROP_S     (24L * 3600)
#define ASB_LAB_GAIN_MIN        0.03
#define ASB_LAB_T2              6.25
#define ASB_LAB_DEARER          0.15
#define ASB_LAB_PRESS_SLACK     0.08
#define ASB_LAB_JANK_SLACK      0.01
#define ASB_LAB_HEAT_SLACK      15.0     /* tenths of a degree per hour */
#define ASB_LAB_JANK_STOP       0.02     /* early stop: the challenger is clearly worse to use */
#define ASB_LAB_PRESS_STOP      0.15
#define ASB_LAB_HEAT_STOP       30.0
#define ASB_LAB_PAIR_DT_S       (4L * 3600)
#define ASB_LAB_PAIR_DT_LIFT_S  (12L * 3600)
#define ASB_LAB_PAIR_TEMP_DC    25
#define ASB_LAB_PAIR_SOC        25
#define ASB_LAB_CLIMATE_DC      30
#define ASB_LAB_RECHECK_S       (21L * 24 * 3600)
/* Evolution plan E9: the champion's reference cost is a running median that moves both ways (a
 * step toward each block's side), and a re-test starts on the accumulated excess over a slack,
 * not on four dear blocks in a row against a reference that only ever fell. Simulated on the
 * old rule a quiet knob was re-tested within 60 blocks in 18/60/87 % of runs at 10/20/35 % block
 * noise; on this one in 0/1/9 %, and a cost that doubles is still caught in 6-8 blocks. */
#define ASB_LAB_DRIFT           0.20f
#define ASB_LAB_REF_STEP        0.03f
#define ASB_LAB_DRIFT_SUM       2.0f
/* Evolution plan, stage 3. A pair further than this from its champion block counts as this (a
 * rule declared before any result: one -42 % pair moved a mean by several points). The win
 * threshold grows with the number of looks (a mixture sequential bound, never under t 2.5), a
 * first win is repeated on fresh pairs (holdout), harm and the guards need t 2.0 / 2.5 of their
 * own, and a new champion is kept side by side with the old one for 12 pairs or 7 days. */
#define ASB_LAB_WINSOR          0.5
#define ASB_LAB_SEQ_TAU         10.0
#define ASB_LAB_SEQ_A           5.991465     /* 2 ln(1/0.05) */
#define ASB_LAB_HARM_T2         4.0
#define ASB_LAB_AA_MIN          6u
#define ASB_LAB_AA_KEEP         60u
#define ASB_LAB_NEED_MAX        150u
#define ASB_LAB_CANARY_PAIRS    12u
#define ASB_LAB_CANARY_S        (7L * 24 * 3600)
#define ASB_LAB_QUICK_PAIRS     3u
#define ASB_LAB_AWAIT_ASK_S     (6L * 3600)
#define ASB_LAB_AWAIT_ENGINE_S  (72L * 3600)
#define ASB_LAB_AWAIT_USER_S    (14L * 24 * 3600)
/* Evolution plan E1: a screen-off block is no longer thrown away for being awake a quarter of
 * its time or moving data. Once 12 champion blocks taught what a block of that kind costs, a
 * block up to these limits is kept and its cost is corrected to the usual background. */
#define ASB_LAB_BG_MIN          12.0
#define ASB_LAB_BG_KEEP         80.0
#define ASB_LAB_BG_BUSY_MAX     0.60
#define ASB_LAB_BG_KIBPS_MAX    60
#define ASB_LAB_SAVE_EVERY_S    900
#define ASB_LAB_APP_STALE_S     (14L * 24 * 3600)
#define ASB_LAB_JANK_WAIT_S     120
#define ASB_LAB_JANK_MIN_FRAMES 200
#define ASB_LAB_SETTLE_S        1200
#define ASB_LAB_TICK_MAX_MS     30000LL
#define ASB_LAB_PAUSE_MAX_S     60       /* a screen-on block waits this long for its conditions */

typedef struct {
    uint32_t ts;            /* when the block ended; 0 = none or already paired */
    int16_t  temp_dc;
    uint8_t  soc;
    int8_t   band;          /* brightness band, -1 not used */
    float    mw;
    float    press;         /* share of ticks with a cluster at its ceiling */
    float    jank;          /* janky share of the counted frames, -1 not counted */
    float    heat;          /* battery warming, tenths of a degree per hour */
    float    traffic;       /* mobile KiB/s, -1 not used */
} asb_lab_last_t;

typedef struct {
    uint64_t key;           /* app slots: the app's hash */
    char     pkg[48];       /* app slots: the package, for its frame counters */
    uint8_t  champion, challenger, converged, alt;
    uint8_t  tried, fails, last_verdict, pad1;   /* last_verdict: LAB_V_* (dev14); pad1: wake lift only, 1 = measured on a lean Smart's share */
    uint32_t trials, wins, pairs, blocks, conv_ts, last_ts, reopen, jank_pairs;
    double   pr_mean, pr_m2, pr_press, pr_jank, pr_heat;
    asb_lab_last_t last[2];
    float    gain, ref_mw, ewma_mw, champ_sum, chal_sum;
    uint32_t champ_n, chal_n;
    uint16_t drift_n, mver;       /* mver: Smart V8 (U8) the knob's measurement version its evidence was taken with (0 = older store) */
} asb_lab_knob_t;

typedef struct {
    uint32_t magic, version, size, build;   /* build: the ROM/kernel hash the verdicts were made on (dev14; 0 = not recorded) */
    asb_lab_knob_t k[LAB_N];
    uint32_t wins_total, reopen_total;
} asb_lab_store_t;

typedef struct {
    int       active, knob, slot, arm, need_jank;
    long long t0_ms, last_ms;
    long      wall0;
    double    j, s;
    long      cc0;
    long long ke0, ke0_sleep, ke0_svms;   /* Smart V8 (U7): KRILIKD kernel meter at the start, -1 none */
    long long v_sum;
    int       v_n;
    int       t0_dc, tlast_dc, tmin_dc, tmax_dc, soc0, band;
    int       ticks, ticks_press, ticks_busy;
    long long net0;
    long      fr0, jk0, fr_req;
    char      pkg[48];
    int       glances;
    long long pause_ms, paused_at;   /* V66 dev13: time spent waiting, and since when (0 = running) */
    /* Evolution (stage 4): this block is a window of an experiment the user started. */
    int       evo, evo_idx, evo_ab;      /* evo_ab: 0 not applied yet, 1 read back as asked, 2 mismatch */
    char      evo_ph;                    /* the plan letter: A champion, B challenger; a/b holdout */
    long long evo_chk_ms;
} asb_lab_blk_t;

typedef struct {
    int       enabled;          /* Smart running and smart_lab=1 */
    int       explore;          /* smart_records_explore=1: challengers are tried */
    int       screen_on, charging, soc, bat_temp_dc, voltage_uv;
    int       ma;               /* battery discharge, mA on the real scale, 0 unknown */
    int       at_ceiling;
    int       calm;             /* screen on and nothing asks for the bus (see the knob) */
    int       idle_quiet;       /* screen off: quiet deep idle */
    int       idle_busy;        /* screen off: this tick was not quiet */
    int       music;            /* screen off: a playback stream runs (E19) */
    int       on_mobile;        /* mobile data is the route */
    long long mobile_bytes;     /* cumulative mobile rx+tx, -1 unknown */
    int       radio_ok;         /* the light-traffic watcher is on and can act */
    int       radio_watch;      /* the light-traffic watcher runs (screen on or off) */
    int       radio_blind;      /* the watcher has not seen an NR leg yet: no trial block starts */
    int       mem_ok;           /* lab memory-bus control allowed (smart_lab_mem=1) */
    int       fair_ok;          /* a KRILIKD FAIR kernel whose balancer Smart owns (kernel_fair=auto) */
    int       hmbird;           /* OnePlus's sched_ext scheduler runs the tasks now: FAIR places none of them */
    int       rec_on_busy;      /* the records try a setting for this screen-on situation now */
    int       rec_off_busy;     /* ... for this screen-off situation */
    int       bright_band;
    int       thermal_cap, cooldown, veto, lowbat, heavy, smooth_testing;
    int       noexp;            /* Smart V8 (G6): a state in which Smart does not experiment */
    long      unplug_age_s;
    uint64_t  app_hash;
    const char *app_pkg;
    int       app_base_x1000;   /* the situation's best lean, for the app slots */
    int       lift_cfg_pct;
    int       lift_lean;        /* the governor takes four fifths of the lift share (a lean Smart, L12) */
    long long now_ms;
    long      wall;
} asb_lab_in_t;

/* Outputs, read by the governor after each tick. */
static int   g_lab_radio_arm    = 0;   /* 1 = 5G allowed (the light watcher keeps away) */
static int   g_lab_lift_pct     = 0;   /* 0 = the configured share */
static int   g_lab_mem_on_pct   = 0;   /* 0 none, else % of the bus maximum */
static int   g_lab_mem_off_pct  = 0;   /* 0 none, -1 the lowest step, else % */
static int   g_lab_mem_mus_pct  = 0;   /* E19: music with the screen off - 0 none, else % */
static int   g_lab_app_offset   = 0;   /* x1000, the lean of the lab app in front */
static int   g_lab_app_front    = 0;   /* 1 = a lab app is in front: the records step aside */
static int   g_lab_event        = 0;
static char  g_lab_event_msg[200];

static asb_lab_store_t g_lab;
static int   g_lab_loaded = 0, g_lab_dirty = 0;
static long  g_lab_saved_ts = 0;
static long  g_lab_sum_ts = 0;      /* when the summary file was last written (wall) */
static asb_lab_blk_t g_lab_on, g_lab_off, g_lab_lift;
static int g_lab_off_wants = 0;   /* Smart V8: the lab could use the screen-off stretch (last tick) */
static int   g_lab_prev_on = -1;
static long long g_lab_on_since_ms = 0;   /* when this screen-on spell began (1 = before the governor started) */
static unsigned long g_lab_blocks_kept = 0, g_lab_blocks_short = 0, g_lab_blocks_rejected = 0;
/* Why two blocks were not made a pair (asb_lab_pairable): their temperatures or their charge
 * levels too far apart, or anything else (time apart, band, traffic). Counted since the governor
 * started, published in the summary (pairx|) for asbdiag; the thresholds are not changed. */
static unsigned long g_lab_pair_rej_temp = 0, g_lab_pair_rej_soc = 0, g_lab_pair_rej_other = 0;
static int   g_lab_radio_written = -1;

static long  (*g_lab_read_cc)(void) = NULL;
/* Smart V8 (U7): the KRILIKD kernel's energy counter (/sys/kernel/krilikd/energy): discharge in
 * uAh over finished sleep and awake stretches, and the sleep part with its counted time. It reads
 * the same fuel gauge, so it is no finer than the charge counter; what it adds is the split - how
 * much of a screen-off block was spent asleep - and a second reading when the charge counter file
 * does not move. 0 = read, -1 = no kernel counter. Wired by the governor. */
static int   (*g_lab_read_ke)(long long *uah, long long *sleep_uah, long long *sleep_vms) = NULL;
static unsigned long g_lab_ke_blocks = 0, g_lab_ke_fallback = 0, g_lab_ke_agree = 0, g_lab_ke_disagree = 0;
static double g_lab_ke_sleep_share = -1.0, g_lab_ke_sleep_ma = -1.0;
static long long (*g_lab_read_net)(void) = NULL;
#define ASB_LAB_NET_KIBPS_MAX 15     /* screen off: the records' rule - above it the radio, not the bus, sets the drain */
static unsigned long g_lab_blocks_radio = 0;
static unsigned long g_lab_early_stops = 0;
/* V66 dev14: why each knob's last decision went the way it did, kept in the store (the spare
 * byte of the knob record, so the layout and the version do not change) and printed in the
 * summary; and the build the verdicts were made on. */
enum { LAB_V_NONE = 0, LAB_V_WON, LAB_V_DEARER, LAB_V_JANK, LAB_V_CEILING, LAB_V_HEAT, LAB_V_NO_GAIN,
       LAB_V_RETEST_COST, LAB_V_RETEST_AGE, LAB_V_RETEST_BUILD, LAB_V_EVO_ADOPTED,
       LAB_V_HOLDOUT, LAB_V_HOLDOUT_FAIL, LAB_V_CANARY_OK, LAB_V_CANARY_BACK, LAB_V_QUICK, LAB_V_QUICK_OK,
       LAB_V_QUICK_BACK, LAB_V_AWAIT, LAB_V_UNCONFIRMED, LAB_V_DENIED, LAB_V_SAFE, LAB_V_LAUNCH, LAB_V_MVER, LAB_V_GOAL, LAB_V_N };
static const char *const g_lab_verdict_names[LAB_V_N] = {
    "-", "won_energy", "lost_dearer", "lost_jank", "lost_ceiling", "lost_heat", "no_clear_saving",
    "retest_cost", "retest_age", "retest_build", "evolution_adopted",
    "holdout_running", "holdout_failed", "canary_passed", "canary_rolled_back", "recheck_build", "recheck_ok",
    "recheck_rolled_back", "awaiting_confirmation", "unconfirmed", "engine_denied", "safe_mode_default", "lost_launch",
    "retest_measure_version", "won_goal_score"
};
static const char *const g_lab_verdict_text[LAB_V_N] = {
    "-", "cheaper", "dearer", "more janky frames", "cores at their ceiling more often", "warms faster",
    "no clear saving", "costs more than when it won", "three weeks since the verdict", "another ROM or kernel",
    "adopted after an Evolution holdout",
    "being checked a second time", "not repeated in the second check", "held up beside the old setting",
    "the old setting was cheaper after all", "checked again on the new ROM or kernel", "still the best on the new ROM or kernel",
    "the step back is cheaper on the new ROM or kernel", "waiting for a confirmation", "not confirmed in time",
    "refused by the Evolution check", "Safe mode: back to the default", "the app opens its screens slower",
    "its measuring code changed", "better on the goal score at no more power"
};
static uint32_t g_lab_build_id = 0;      /* set by the governor before asb_lab_load; 0 = unknown */
static uint32_t g_lab_build_prev = 0;    /* the older full-release hash: a store written with it is migrated, not retested */
static int      g_lab_build_retests = 0; /* knobs re-opened at load because their measurement version changed (U8) */
/* Smart V8 (U8): experiments survive updates. Each knob has its own measurement version - the
 * version of the code that sets it and of the meter that judges it. It is stored with the knob's
 * evidence; a new ROM, kernel or ASB build reopens a knob only when its version here differs
 * from the stored one. Field: up to 19 reopenings per phone, mostly "retest_build", each one
 * throwing away a trial's pairs. Bump a knob's number only when its own code or its meter
 * changes (the wake lift's share rule, the bus caps, the app lean, the charge-counter / kernel
 * meter of the screen-off knobs). A store from before U8 has 0 there: it is taken as the
 * current version once, nothing reopens. */
static const uint16_t g_lab_mver[LAB_N] = {
    1,  /* radio */
    1,  /* wake_lift */
    1,  /* membus_on */
    1,  /* membus_off */
    1,  /* app1 */
    1,  /* app2 */
    1,  /* app3 */
    1,  /* membus_music */
    1   /* krilikd_fair */
};
static int      g_lab_mver_migrated = 0; /* knobs of an older store that adopted their version (no reopen) */
static int      g_lab_build_kept = 0;    /* this load: another ROM/kernel, the evidence kept */
/* V66 dev13: short blocks by kind, and screen-on blocks that waited out a pause. */
static unsigned long g_lab_short_kind[4] = {0, 0, 0, 0};   /* on, app, off, lift */
static unsigned long g_lab_pauses = 0, g_lab_resumes = 0;
/* V66 dev16: which screen-on knob started last, whether it was a follow-up for its own open
 * half-pair, and when each knob last started a block (this run only). */
static int g_lab_on_last_k = -1, g_lab_on_follow = 0;
static long g_lab_on_started[LAB_N];
static unsigned long g_lab_followups = 0;
static void  (*g_lab_gfx_ask)(const char *pkg) = NULL;
static int   (*g_lab_gfx_read)(const char *pkg, long since, long *frames, long *janky) = NULL;

/* A block that waits for its closing frame count. */
static asb_lab_last_t g_lab_pend;
static int   g_lab_pend_k = -1, g_lab_pend_slot = 0, g_lab_pend_arm = 0;
static long  g_lab_pend_ts = 0, g_lab_pend_fr0 = -1, g_lab_pend_jk0 = -1;
static char  g_lab_pend_pkg[48];

/* ---- Evolution Engine, stage 4: one bounded experiment, run by this owner -------------------
 * runtime/asb_evolution_exec.sh (the Executor) never writes a bus node. It writes one request
 * line to ASB_LAB_EVO_PIN; the lab - the only owner of the screen-off bus knob - checks it
 * itself and runs the plan through its own blocks, writes and read-backs:
 *   evo1|exp=<hex>|knob=membus_off|kind=run|plan=<A/B letters>|arm=<n>|champ=<n>|issued=<t>|until=<t>
 *   (kind=adopt, plan=-: make a holdout-validated arm the champion)
 * It is read only when a screen-off bus block starts, when "asb evo-check" pokes the next tick,
 * and every 5 minutes inside an experiment's own window - no new poller. While a request runs,
 * the lab's own trial of this knob is paused: an experiment window is never a lab pair.
 * Refused, fail closed: another knob, an arm that is not the next existing step, a champion
 * that changed, Safe mode, no bus voters, an expired or malformed line, and a line issued before
 * this governor started (a restart or a reboot never resumes a challenger). The owner stops a
 * plan by itself when a challenger window is clearly dearer, or its cap does not read back.
 * Every step is one line in ASB_LAB_EVO_OUT, the Executor's only source of read-back. */
#define ASB_EVO_PLAN_MAX   24
#define ASB_EVO_TTL_MAX_S  (72L * 3600)
#define ASB_EVO_OUT_MAX    400
typedef struct {
    int  active, arm, champ, idx, n, dearer_run, unusable, ab_pending, have_a;
    int  chal_written;                 /* a challenger value of this run reached the bus */
    char exp[20], plan[ASB_EVO_PLAN_MAX + 1];
    long issued, until;
    asb_lab_last_t last_a;
} asb_lab_evo_t;
static asb_lab_evo_t g_lab_evo;
static long g_lab_evo_t0 = 0;            /* this governor's first tick: a request issued before it is stale */
static int  g_lab_evo_poke = 0;          /* "asb evo-check": read the request at the next tick */
static int  g_lab_evo_rp = 0;            /* a release waits for its restore read-back */
static int  g_lab_evo_rp_chal = 0;       /* the challenger's bus share, which must be gone after it */
/* V66 test34: whether any challenger value of the released run was ever written. If none was (a
 * field A/A, whose "challenger" is the champion, or a run released before its first challenger
 * write), the first write after the release is the read-back: waiting for a value different from
 * the challenger's never ended for an A/A of the free champion with the lab off, which writes the
 * free bus (0) on every tick - the field run stayed "rp_pending=1" until the governor restarted. */
static int  g_lab_evo_rp_written = 0;
static int  g_lab_evo_lines = 0;
static char g_lab_evo_rp_exp[20], g_lab_evo_done[20], g_lab_evo_ref[20], g_lab_evo_ref_why[24];
static long g_lab_off_spell = 0;         /* when this screen-off spell began */
static void asb_lab_evo_out(const char *fmt, ...);
static void asb_lab_evo_end(asb_lab_blk_t *b, const asb_lab_in_t *in, long dur, int stopped);

/* ---- the second store (see ASB_LAB_X_FILE) ------------------------------------------------ */
typedef struct {
    uint32_t aa_n, watch_ts, await_ts, ask_ts;
    double   aa_mean, aa_m2, sq_press, sq_jank, sq_heat;
    asb_lab_last_t aa_last;         /* a champion block waiting for the next one */
    uint16_t nd, s1_n;              /* pair differences kept; the first stage's pair count */
    uint8_t  stage, watch, await, pad;   /* stage: 1 holdout; watch: 1 canary, 2 re-check; await: 1 engine, 2 user */
    float    s1_mean;
    float    d[ASB_LABX_D];
} asb_labx_knob_t;
typedef struct { double n, sx, sz, sy, sxx, szz, sxz, sxy, szy; } asb_labx_bg_t;
typedef struct {
    uint32_t magic, version, size, build;
    asb_labx_knob_t k[LAB_N];
    asb_labx_bg_t bg;               /* screen-off block cost against awake share (x) and KiB/s (z) */
} asb_labx_t;
static asb_labx_t g_labx;
static int  g_labx_dirty = 0;
static int  g_lab_goal = 0;               /* E18: 0 battery, 1 balance, 2 performance */
static int  g_lab_gate_ask = 0, g_lab_record_ask = 0, g_lab_safe_seen = 0;   /* the governor runs the Evolution check once for each */
static unsigned long g_lab_holdouts = 0, g_lab_canary_back = 0, g_lab_quick_back = 0, g_lab_bg_adjusted = 0;
/* F3: what became of each screen-off block this run, and what kept one from starting. */
enum { OFFW_BEGUN = 0, OFFW_KEPT, OFFW_SHORT, OFFW_CLIMATE, OFFW_CC, OFFW_BUSY, OFFW_TRAFFIC, OFFW_RANGE, OFFW_N };
static unsigned long g_lab_off_why[OFFW_N];
enum { OFFG_TICKS = 0, OFFG_OK, OFFG_CHARGING, OFFG_MEM, OFFG_RECORDS, OFFG_THERMAL, OFFG_SOC, OFFG_SETTLE, OFFG_VOTER, OFFG_HELD, OFFG_N };
static unsigned long g_lab_off_gate[OFFG_N];
static unsigned long g_lab_off_evo;   /* screen-off windows the Evolution check used */

static void asb_labx_init(uint32_t build) {
    memset(&g_labx, 0, sizeof(g_labx));
    g_labx.magic = ASB_LABX_MAGIC; g_labx.version = ASB_LABX_VERSION; g_labx.size = (uint32_t)sizeof(g_labx);
    g_labx.build = build;
}
static void asb_labx_trial_reset(int k) {
    asb_labx_knob_t *x = &g_labx.k[k];
    x->nd = 0; x->sq_press = x->sq_jank = x->sq_heat = 0.0;
    g_labx_dirty = 1;
}
static int asb_labx_save(void) {
    char tmpn[256];
    snprintf(tmpn, sizeof(tmpn), "%s.tmp", ASB_LAB_X_FILE);
    FILE *f = fopen(tmpn, "wb");
    if (!f) return -1;
    size_t n = fwrite(&g_labx, 1, sizeof(g_labx), f);
    if (fclose(f) != 0 || n != sizeof(g_labx)) { unlink(tmpn); return -1; }
    if (rename(tmpn, ASB_LAB_X_FILE) != 0) { unlink(tmpn); return -1; }
    return 0;
}
/* ln for x >= 1 without libm (the governor and the host fixtures link none for this). */
static double asb_lab_ln(double x) {
    int k = 0;
    if (x <= 1.0) return 0.0;
    while (x > 2.0) { x *= 0.5; k++; }
    double y = (x - 1.0) / (x + 1.0), y2 = y * y;
    return (double)k * 0.6931471805599453 + 2.0 * y * (1.0 + y2 * (1.0 / 3.0 + y2 * (1.0 / 5.0 + y2 * (1.0 / 7.0 + y2 / 9.0))));
}
/* The square of the t a win needs after n pairs. The verdict is looked at after every pair, and
 * a fixed 2.5 looked at 150 times is passed by chance far more often than once in forty; this
 * bound (a normal mixture sequential test, two-sided 5 %) stays honest however often it is
 * looked at: 4.1 at 6 pairs, 3.4 at 16, 3.1 from 50 on - never under the old 2.5. */
static double asb_lab_tcrit2(unsigned n) {
    if (n < 2) return 1e9;
    double r = ((double)n + ASB_LAB_SEQ_TAU) / (double)n;
    double v = r * (ASB_LAB_SEQ_A + asb_lab_ln(((double)n + ASB_LAB_SEQ_TAU) / ASB_LAB_SEQ_TAU));
    return v < ASB_LAB_T2 ? ASB_LAB_T2 : v;
}
static double asb_lab_t2(double mean, double sq_or_m2, unsigned n, int is_m2, double sum) {
    /* t squared of a mean against zero; is_m2: sq_or_m2 is the centred sum, else the raw sum of squares */
    if (n < 2) return 0.0;
    double m2 = is_m2 ? sq_or_m2 : sq_or_m2 - sum * sum / (double)n;
    double var = m2 > 0.0 ? m2 / (double)(n - 1) : 0.0;
    return var > 0.0 ? mean * mean * (double)n / var : (mean != 0.0 ? 1e9 : 0.0);
}
static double asb_harm_t2(double sum, double sq, unsigned n) {
    double v = n ? asb_lab_t2(sum / (double)n, sq, n, 0, sum) : 0.0;
    return v > 9999.0 ? 9999.0 : v;
}
static double asb_labx_median(const asb_labx_knob_t *x, double *share) {
    float t[ASB_LABX_D];
    int n = x->nd < ASB_LABX_D ? x->nd : ASB_LABX_D, fav = 0;
    if (share) *share = 0.0;
    if (n <= 0) return 0.0;
    for (int i = 0; i < n; i++) {
        float v = x->d[i];
        int j = i;
        if (v < 0.0f) fav++;
        while (j > 0 && t[j - 1] > v) { t[j] = t[j - 1]; j--; }
        t[j] = v;
    }
    if (share) *share = (double)fav / (double)n;
    return (n & 1) ? (double)t[n / 2] : ((double)t[n / 2 - 1] + (double)t[n / 2]) / 2.0;
}
/* E2: pairs to see the 3 % on this phone, from the champion measured against itself; 0 = not
 * known yet. The same sum the shadow advisor uses: (t 2.5 x spread / 3 %) squared. */
static unsigned asb_labx_need(int k) {
    const asb_labx_knob_t *x = &g_labx.k[k];
    if (x->aa_n < ASB_LAB_AA_MIN) return 0;
    double var = x->aa_m2 / (double)(x->aa_n - 1);
    /* t 2.5 plus 0.84 for an 80 % chance to see a real 3 % (the plan's (2.5 sd / 3 %)^2 gives a
     * coin toss at exactly 3 %). */
    double need = (2.5 + 0.84) * (2.5 + 0.84) * var / (ASB_LAB_GAIN_MIN * ASB_LAB_GAIN_MIN);
    if (need < 1.0) return 1;
    return need > 100000.0 ? 100000u : (unsigned)(need + 0.999);
}
static int asb_labx_unmeasurable(int k) { return asb_labx_need(k) > ASB_LAB_NEED_MAX; }
static void asb_labx_aa(int k, const asb_lab_last_t *s);
static int asb_lab_pairable(int k, const asb_lab_last_t *a, const asb_lab_last_t *b);

static const int g_lab_mem_on_arm[3]  = { 0, 75, 55 };
static const int g_lab_mem_off_arm[3] = { 0, 50, -1 };
/* E19: never the lowest step under music - a starved bus can be heard, and no frame counter
 * would catch it. */
static const int g_lab_mem_mus_arm[3] = { 0, 75, 50 };
static const int g_lab_app_arm[3]     = { 0, 100, -100 };

static int asb_lab_narms(int k) { return (k == LAB_RADIO || k == LAB_LIFT || k == LAB_FAIR) ? 2 : 3; }
static int asb_lab_is_app(int k) { return k >= LAB_APP0 && k < LAB_APP0 + LAB_APPS; }
static int asb_lab_is_off(int k) { return k == LAB_MEM_OFF || k == LAB_MEM_MUS; }
static void asb_lab_short(int k) {
    g_lab_blocks_short++;
    g_lab_short_kind[asb_lab_is_off(k) ? 2 : (k == LAB_LIFT ? 3 : (asb_lab_is_app(k) ? 1 : 0))]++;
}
/* Seconds a block has run, without the time it spent paused. */
static long asb_lab_blk_active_s(const asb_lab_blk_t *b, long long now_ms) {
    long long ms = now_ms - b->t0_ms - b->pause_ms;
    if (b->paused_at > 0) ms -= now_ms - b->paused_at;
    return ms > 0 ? (long)(ms / 1000) : 0;
}

static int asb_lab_lift_value(int arm, int cfg) {
    if (cfg < 50) cfg = 50;
    if (cfg > 100) cfg = 100;
    if (arm == 0) return cfg;
    int v = cfg - 15;
    return v < 50 ? 50 : v;
}

static const char *asb_lab_arm_name(int k, int arm) {
    static char buf[24];
    switch (k) {
    case LAB_RADIO: return arm ? "5G allowed" : "LTE on light traffic";
    case LAB_LIFT:  return arm ? "lift -15" : "lift as set";
    case LAB_FAIR:  return arm ? "tasks move after 0.5 ms" : "tasks move at once";
    case LAB_MEM_ON:
        if (!arm) return "bus free";
        snprintf(buf, sizeof(buf), "bus %d%%", g_lab_mem_on_arm[arm]);
        return buf;
    case LAB_MEM_OFF:
        if (!arm) return "bus free";
        if (g_lab_mem_off_arm[arm] < 0) return "bus lowest";
        snprintf(buf, sizeof(buf), "bus %d%%", g_lab_mem_off_arm[arm]);
        return buf;
    case LAB_MEM_MUS:
        if (!arm) return "bus free";
        snprintf(buf, sizeof(buf), "bus %d%%", g_lab_mem_mus_arm[arm]);
        return buf;
    default:
        return arm == 1 ? "lean +0.1" : (arm == 2 ? "lean -0.1" : "lean as situation");
    }
}

/* The next setting to try from this champion, or -1: none left (a plateau). The bus caps
 * go one step further only after the softer step won; the app lean tries economy first,
 * then headroom.
 *
 * V66 dev12: a champion away from the base setting is also tried against the step back
 * toward it. Without that, a re-check (the 21-day one, or a cost that climbed 15 %) found
 * nothing left to try when the bus cap at its deepest step or an app's changed lean had won:
 * tried held only the champion, the next step was "none", and the knob converged again at
 * once - the re-test never ran. The first exploration is unchanged, since the step back has
 * always been tried by then. */
static int asb_lab_next(const asb_lab_knob_t *kn, int k) {
    int c = kn->champion, t = kn->tried;
    if (k == LAB_MEM_ON || asb_lab_is_off(k)) {
        if (c < 2 && !(t & (1 << (c + 1)))) return c + 1;
        if (c > 0 && !(t & (1 << (c - 1)))) return c - 1;
        return -1;
    }
    if (asb_lab_is_app(k)) {
        if (c != 0) return (t & 1) ? -1 : 0;
        if (!(t & 2)) return 1;
        if (!(t & 4)) return 2;
        return -1;
    }
    int o = 1 - c;
    return (t & (1 << o)) ? -1 : o;
}

static void asb_lab_launch_clear(int k);
static int asb_lab_launch_bad(int k);
static double asb_lab_launch_med(int k, int arm);
static void asb_lab_trial_reset(asb_lab_knob_t *kn) {
    kn->pairs = 0; kn->jank_pairs = 0;
    kn->pr_mean = kn->pr_m2 = kn->pr_press = kn->pr_jank = kn->pr_heat = 0.0;
    memset(kn->last, 0, sizeof(kn->last));
    kn->alt = 1;
    kn->champ_sum = 0.0f; kn->champ_n = 0;
    kn->chal_sum = 0.0f; kn->chal_n = 0;
    if (kn >= g_lab.k && kn < g_lab.k + LAB_N) { asb_labx_trial_reset((int)(kn - g_lab.k)); asb_lab_launch_clear((int)(kn - g_lab.k)); }
}

static void asb_lab_converge(asb_lab_knob_t *kn, long wall) {
    kn->converged = 1;
    kn->challenger = kn->champion;
    kn->conv_ts = (uint32_t)wall;
    if (kn->champ_n > 0) kn->ref_mw = kn->champ_sum / (float)kn->champ_n;
    else if (kn->ewma_mw > 0.0f) kn->ref_mw = kn->ewma_mw;
    kn->drift_n = 0;
    g_lab_dirty = 1;
}

static void asb_lab_reopen(asb_lab_knob_t *kn) {
    kn->converged = 0;
    kn->tried = (uint8_t)(1u << kn->champion);
    kn->challenger = kn->champion;
    kn->fails = 0;
    kn->drift_n = 0;
    g_lab_dirty = 1;
}

/* E18: the goal. Battery keeps the guards' slack as it was; balance halves it; performance
 * allows no measurable loss on any guard and does not try a setting that gives up speed (the
 * lower wake lift, a bus cap with the screen on, an app's economy lean). Read at load and at
 * every "asb evo-check"; a missing or unknown file is battery. */
static void asb_lab_goal_read(void) {
    char w[24] = "";
    FILE *f = fopen(ASB_LAB_EVO_GOAL, "re");
    if (f) { if (!fgets(w, sizeof(w), f)) w[0] = 0; fclose(f); }
    g_lab_goal = !strncmp(w, "performance", 11) ? 2 : (!strncmp(w, "balance", 7) ? 1 : 0);
}
static double asb_lab_slack(double v) { return g_lab_goal == 2 ? 0.0 : (g_lab_goal == 1 ? v * 0.5 : v); }
static int asb_lab_costs_speed(int k, int arm) {
    if (k == LAB_LIFT) return arm == 1;
    if (k == LAB_MEM_ON) return arm > 0;
    if (k == LAB_FAIR) return arm == 1;
    if (asb_lab_is_app(k)) return arm == 2;
    return 0;
}

/* At the start of every block: begin a trial if there is something left to try. */
static void asb_lab_lose(int k, int code, long wall);
static void asb_lab_watch_end(int k, long wall);
static void asb_lab_setup(int k, int explore, long wall) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    asb_labx_knob_t *x = &g_labx.k[k];
    /* A canary that could not make its pairs in a week is over: the new champion stays. A
     * confirmation nobody gave is not a win: the trial ends, the champion stays. */
    if (x->watch == 1 && kn->challenger != kn->champion && (wall - (long)x->watch_ts >= ASB_LAB_CANARY_S || wall < (long)x->watch_ts))
        asb_lab_watch_end(k, wall);
    if (x->await && kn->challenger != kn->champion) {
        long age = wall - (long)x->await_ts;
        if (age >= (x->await == 1 ? ASB_LAB_AWAIT_ENGINE_S : ASB_LAB_AWAIT_USER_S) || age < 0) asb_lab_lose(k, LAB_V_UNCONFIRMED, wall);
        else if (wall - (long)x->ask_ts >= ASB_LAB_AWAIT_ASK_S) { x->ask_ts = (uint32_t)wall; g_lab_gate_ask = 1; }
    }
    if (kn->converged) {
        /* A knob the whole fleet saw win nowhere rechecks at half the cadence.
         *
         * The hints file on 20.12 reads: membus_on 0 wins / 15 losses over 48 reports,
         * membus_off 0 / 13 over 31, radio (5G) 0 / 3 over 11 - against wake_lift, the one
         * winner (5 wins, median gain 0.2). Every recheck of a fleet-wide loser runs real
         * pairs at the losing setting on someone's battery before reconverging on "bus
         * free" yet again. Rank -1 already means "no model and no stack anywhere reported a
         * win, over enough reports" (asb_fleet.h); here it stretches the local recheck to
         * twice ASB_LAB_RECHECK_S. It still rechecks - two phones of one model disagree,
         * and a knob that starts winning somewhere in the fleet returns to the normal
         * cadence with the next hints file. A hint still never applies a value. */
        long recheck = ASB_LAB_RECHECK_S;
        if (asb_fleet_rank(g_lab_names[k]) < 0) recheck *= 2;
        if (wall - (long)kn->conv_ts < recheck) return;
        asb_lab_reopen(kn);
        kn->last_verdict = LAB_V_RETEST_AGE;
    }
    if (!explore) { kn->challenger = kn->champion; return; }
    if (kn->challenger != kn->champion) return;
    x->stage = 0; x->watch = 0; x->await = 0;
    /* E3: a knob whose own noise would take more than ASB_LAB_NEED_MAX pairs to show 3 % is not
     * tried - until now it ran 12-16 pairs, lost as "no clear saving" and came back for more.
     * The champion keeps being measured against itself, so the number can still come down. */
    if (asb_labx_unmeasurable(k)) return;
    int nx = asb_lab_next(kn, k);
    if (nx >= 0 && g_lab_goal == 2 && asb_lab_costs_speed(k, nx)) nx = -1;
    if (nx < 0) { asb_lab_converge(kn, wall); return; }
    kn->challenger = (uint8_t)nx;
    kn->trials++;
    asb_lab_trial_reset(kn);
    g_lab_dirty = 1;
}

/* A verdict changes what the knob runs: a block of it still under way was set up for the
 * trial that just ended, and it is dropped so the new best setting applies at once. */
static void asb_lab_drop_blocks(int k) {
    asb_lab_blk_t *bs[3] = { &g_lab_on, &g_lab_off, &g_lab_lift };
    for (int i = 0; i < 3; i++) if (bs[i]->active && bs[i]->knob == k) { bs[i]->active = 0; asb_lab_short(k); }
}

static void asb_lab_lose(int k, int code, long wall) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    const char *why = g_lab_verdict_text[(code > 0 && code < LAB_V_N) ? code : LAB_V_NO_GAIN];
    kn->last_verdict = (uint8_t)code;
    char a[24];
    snprintf(a, sizeof(a), "%s", asb_lab_arm_name(k, kn->challenger));
    snprintf(g_lab_event_msg, sizeof(g_lab_event_msg), "lab: %s - %s not better (%s) after %u pair(s), kept %s",
             g_lab_names[k], a, why, kn->pairs, asb_lab_arm_name(k, kn->champion));
    g_lab_event = 1;
    kn->tried = (uint8_t)(kn->tried | (1u << kn->challenger));
    kn->fails++;
    kn->challenger = kn->champion;
    g_labx.k[k].stage = 0; g_labx.k[k].watch = 0; g_labx.k[k].await = 0; g_labx_dirty = 1;
    if (asb_lab_next(kn, k) < 0) asb_lab_converge(kn, wall);
    asb_lab_drop_blocks(k);
    g_lab_dirty = 1;
    g_lab_saved_ts = 0;
    g_lab_record_ask = 1;
}

static void asb_lab_win(int k, long wall) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    int old = kn->champion;
    char a[24];
    snprintf(a, sizeof(a), "%s", asb_lab_arm_name(k, kn->challenger));
    kn->gain = (float)(-kn->pr_mean);
    kn->last_verdict = LAB_V_WON;
    snprintf(g_lab_event_msg, sizeof(g_lab_event_msg), "lab: %s - %s beat %s by %.1f %% over %u pair(s)",
             g_lab_names[k], a, asb_lab_arm_name(k, old), -kn->pr_mean * 100.0, kn->pairs);
    g_lab_event = 1;
    kn->wins++;
    g_lab.wins_total++;
    kn->champion = kn->challenger;
    kn->tried = (uint8_t)(kn->tried | (1u << kn->champion));
    kn->ewma_mw = kn->chal_n ? kn->chal_sum / (float)kn->chal_n : 0.0f;
    /* E12, the canary: the new champion is not left alone yet. The setting it replaced stays
     * its neighbour for ASB_LAB_CANARY_PAIRS pairs or a week, and comes back by itself if those
     * pairs say it was cheaper, less janky, cooler or easier on the cores after all. */
    kn->challenger = (uint8_t)old;
    asb_lab_trial_reset(kn);
    asb_labx_knob_t *x = &g_labx.k[k];
    x->stage = 0; x->await = 0; x->watch = 1; x->watch_ts = (uint32_t)wall; x->aa_last.ts = 0;
    g_labx_dirty = 1;
    asb_lab_drop_blocks(k);
    g_lab_dirty = 1;
    g_lab_saved_ts = 0;
    g_lab_record_ask = 1;
}

/* A canary or a re-check ends with the champion kept. */
static void asb_lab_watch_end(int k, long wall) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    asb_labx_knob_t *x = &g_labx.k[k];
    kn->last_verdict = (uint8_t)(x->watch == 2 ? LAB_V_QUICK_OK : LAB_V_CANARY_OK);
    snprintf(g_lab_event_msg, sizeof(g_lab_event_msg), "lab: %s - %s %s after %u pair(s) beside the other setting",
             g_lab_names[k], asb_lab_arm_name(k, kn->champion), g_lab_verdict_text[kn->last_verdict], kn->pairs);
    g_lab_event = 1;
    kn->tried = (uint8_t)(kn->tried | (1u << kn->challenger));
    kn->challenger = kn->champion;
    x->watch = 0; g_labx_dirty = 1;
    if (asb_lab_next(kn, k) < 0) asb_lab_converge(kn, wall);
    asb_lab_drop_blocks(k);
    g_lab_dirty = 1; g_lab_saved_ts = 0; g_lab_record_ask = 1;
}
/* ... or with the setting it replaced back in force. */
static void asb_lab_watch_back(int k, long wall) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    asb_labx_knob_t *x = &g_labx.k[k];
    int bad = kn->champion, quick = (x->watch == 2);
    char a[24];
    snprintf(a, sizeof(a), "%s", asb_lab_arm_name(k, bad));
    kn->champion = kn->challenger;
    kn->last_verdict = (uint8_t)(quick ? LAB_V_QUICK_BACK : LAB_V_CANARY_BACK);
    snprintf(g_lab_event_msg, sizeof(g_lab_event_msg), "lab: %s - %s taken back, %s (%.1f %% over %u pair(s)); %s is in force again",
             g_lab_names[k], a, g_lab_verdict_text[kn->last_verdict], -kn->pr_mean * 100.0, kn->pairs,
             asb_lab_arm_name(k, kn->champion));
    g_lab_event = 1;
    if (quick) g_lab_quick_back++; else g_lab_canary_back++;
    kn->challenger = kn->champion;
    x->watch = 0; x->aa_last.ts = 0; g_labx_dirty = 1;
    kn->ewma_mw = kn->chal_n ? kn->chal_sum / (float)kn->chal_n : 0.0f;
    if (quick) { asb_lab_reopen(kn); kn->reopen++; g_lab.reopen_total++; }
    else {
        kn->tried = (uint8_t)(kn->tried | (1u << bad) | (1u << kn->champion));
        if (asb_lab_next(kn, k) < 0) asb_lab_converge(kn, wall);
    }
    asb_lab_drop_blocks(k);
    g_lab_dirty = 1; g_lab_saved_ts = 0; g_lab_record_ask = 1;
}

/* asb_lab_nmax: a trial past ASB_LAB_CURTAIL_X times its old count (12-16 pairs) goes on only
 * while its own difference, kept up to ASB_LAB_NEED_MAX pairs, would reach t 1.0. */
#define ASB_LAB_CURTAIL_X       3u
#define ASB_LAB_CURTAIL_T2      1.0
static unsigned asb_lab_nmax(int k) {
    unsigned base = asb_lab_is_off(k) ? 12u : (k == LAB_LIFT ? 14u : 16u), nmax = base;
    unsigned need = asb_labx_need(k);
    /* E3: a trial runs as long as this phone's own noise says a 3 % saving takes to show, up to
     * ASB_LAB_NEED_MAX pairs - it used to stop at 12-16 whatever the noise, so on a noisy phone
     * every trial ended "no clear saving". */
    if (need > nmax) nmax = need > ASB_LAB_NEED_MAX ? ASB_LAB_NEED_MAX : need;
    /* V67-test14: a trial that cannot end in a verdict is not run to the end. E3 keeps a trial
     * from STARTING on a knob whose noise would take more than ASB_LAB_NEED_MAX pairs, but one
     * already running when the noise became known (the self-pairs are made beside it) went on to
     * the full 150. An owner's phone, weeks in: four trials "not measurable on this phone ...
     * stops at 150 pairs" at 15, 61, 8 and 27 pairs, the challenger in force for half of every
     * block and not one verdict.
     * Cutting such a trial at the old count was tried first and is wrong: the simulation of
     * tests/asb_smart.sh then found a 10 % saving at 20 % pair noise in 7 % of trials instead
     * of 98 %. The trial's own pairs decide instead: from three times the old count on it goes
     * on only while the difference seen so far, kept up to 150 pairs, would reach t 1.0 - far
     * below either test, so a setting with a real effect is not stopped by it (same simulation:
     * 97 % and 20 % found at 20 % and 35 % noise, 98 % and 20 % before), while one with no
     * effect drifts to zero and ends after about half the blocks (150-160 instead of 290-300). */
    if (need > ASB_LAB_NEED_MAX) {
        const asb_lab_knob_t *kn = &g_lab.k[k];
        unsigned n = kn->pairs;
        if (n >= base * ASB_LAB_CURTAIL_X && n < ASB_LAB_NEED_MAX &&
            asb_lab_t2(kn->pr_mean, kn->pr_m2, n, 1, 0.0) * (double)ASB_LAB_NEED_MAX / (double)n < ASB_LAB_CURTAIL_T2)
            return n;
    }
    return nmax;
}
static void asb_lab_verdict(int k, long wall) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    asb_labx_knob_t *x = &g_labx.k[k];
    unsigned n = kn->pairs, jn = kn->jank_pairs;
    double mean = kn->pr_mean;
    int off = asb_lab_is_off(k);
    unsigned nmin = (off || k == LAB_LIFT) ? 5u : 6u, nmax = asb_lab_nmax(k);
    double t2 = asb_lab_t2(mean, kn->pr_m2, n, 1, 0.0);
    double pm = n ? kn->pr_press / (double)n : 0.0, hm = n ? kn->pr_heat / (double)n : 0.0;
    double jm = jn ? kn->pr_jank / (double)jn : 0.0;
    double pt2 = asb_lab_t2(pm, x->sq_press, n, 0, kn->pr_press), ht2 = asb_lab_t2(hm, x->sq_heat, n, 0, kn->pr_heat);
    double jt2 = asb_lab_t2(jm, x->sq_jank, jn, 0, kn->pr_jank);
    int heat_counts = !off && k != LAB_LIFT;
    if (x->watch) {
        /* The canary and the re-check after a ROM/kernel change: here the "challenger" is the
         * setting the champion replaced. It comes back when it is cheaper by the same test a win
         * takes (3 %, t 2.5), or better on a guard beyond the noise. */
        unsigned lim = x->watch == 2 ? ASB_LAB_QUICK_PAIRS : ASB_LAB_CANARY_PAIRS;
        if (n >= 3 && ((mean <= -ASB_LAB_GAIN_MIN && t2 >= ASB_LAB_T2) ||
                       (pm <= -ASB_LAB_PRESS_SLACK && pt2 >= ASB_LAB_T2) ||
                       (jn >= 2 && jm <= -ASB_LAB_JANK_SLACK && jt2 >= ASB_LAB_T2) ||
                       (heat_counts && hm <= -ASB_LAB_HEAT_SLACK && ht2 >= ASB_LAB_T2))) { asb_lab_watch_back(k, wall); return; }
        if (n >= lim) asb_lab_watch_end(k, wall);
        return;
    }
    /* E8: harm stops a trial only when it is beyond the noise (t 2.0). On the mean alone a
     * challenger that was no worse was dropped as "plainly dearer" in 13 % of trials at 20 %
     * pair noise and 35 % at 35 % (simulated on the old rule). */
    double h2 = asb_lab_tcrit2(n);
    if (h2 < ASB_LAB_HARM_T2) h2 = ASB_LAB_HARM_T2;
    if (n >= 3 && mean >= ASB_LAB_DEARER && t2 >= h2) { asb_lab_lose(k, LAB_V_DEARER, wall); return; }
    /* A challenger that is plainly worse to use is not run to the full count: these stops
     * cost at most two or three blocks of it, the guards below would cost up to nmax. */
    if (jn >= 2 && jm >= ASB_LAB_JANK_STOP && jt2 >= h2) {
        g_lab_early_stops++; asb_lab_lose(k, LAB_V_JANK, wall); return;
    }
    if (n >= 3 && pm >= ASB_LAB_PRESS_STOP && pt2 >= h2) {
        g_lab_early_stops++; asb_lab_lose(k, LAB_V_CEILING, wall); return;
    }
    if (n >= 3 && heat_counts && hm >= ASB_LAB_HEAT_STOP && ht2 >= h2) {
        g_lab_early_stops++; asb_lab_lose(k, LAB_V_HEAT, wall); return;
    }
    if (n < nmin) return;
    /* The guards refuse a win when the challenger is worse than the slack allows and that is
     * more than noise; a noisy reading of warming or jank no longer turns a saving down. */
    int press_bad = pm > asb_lab_slack(ASB_LAB_PRESS_SLACK) && pt2 >= ASB_LAB_T2;
    int jank_bad  = jn > 0 && jm > asb_lab_slack(ASB_LAB_JANK_SLACK) && (jn < 2 || jt2 >= ASB_LAB_T2);
    int heat_bad  = heat_counts && hm > asb_lab_slack(ASB_LAB_HEAT_SLACK) && ht2 >= ASB_LAB_T2;
    int launch_bad = asb_lab_is_app(k) && asb_lab_launch_bad(k);
    int power_win = mean <= -ASB_LAB_GAIN_MIN && t2 >= asb_lab_tcrit2(n) &&
                    x->nd == n && asb_labx_median(x, NULL) <= -ASB_LAB_GAIN_MIN;
    /* Smart V8 stage 5 (U9, W12): a challenger that is not cheaper can still win on the goal
     * score - a faster launch, fewer janky frames, slower warming or less time at the ceiling,
     * beyond the noise, at no more power than the goal allows. Only verdicts from now on. */
    int score_win = 0;
    double score = 0.0;
    if (!power_win && !press_bad && !jank_bad && !heat_bad && !launch_bad && asb_goal_r() > 0.0) {
        asb_goal_in_t gi;
        memset(&gi, 0, sizeof(gi));
        gi.power = mean; gi.jank = jn >= 2 ? jm : 0.0; gi.heat = heat_counts ? hm : 0.0; gi.press = pm;
        gi.ok_jank = jn >= 2 && jm <= -ASB_LAB_JANK_SLACK && jt2 >= ASB_LAB_T2;
        gi.ok_heat = heat_counts && hm <= -ASB_LAB_HEAT_SLACK && ht2 >= ASB_LAB_T2;
        gi.ok_press = pm <= -ASB_LAB_PRESS_SLACK && pt2 >= ASB_LAB_T2;
        if (asb_lab_is_app(k)) {
            gi.launch_champ_ms = asb_lab_launch_med(k, kn->champion);
            gi.launch_chal_ms = asb_lab_launch_med(k, kn->challenger);
        }
        if (gi.ok_jank || gi.ok_heat || gi.ok_press || (gi.launch_champ_ms > 0.0 && gi.launch_chal_ms > 0.0)) {
            g_goal_score_cands++;
            score_win = asb_goal_wins(&gi, &score);
        }
    }
    if (power_win || score_win) {
        if (press_bad || jank_bad || heat_bad || launch_bad) {
            asb_lab_lose(k, press_bad ? LAB_V_CEILING : (jank_bad ? LAB_V_JANK : (heat_bad ? LAB_V_HEAT : LAB_V_LAUNCH)), wall);
            return;
        }
        if (!x->stage) {
            /* E10: a first win is a candidate. The same challenger is measured again on fresh
             * pairs by the same rule; only a win that repeats changes the setting. */
            x->stage = 1; x->s1_n = (uint16_t)(n > 65535u ? 65535u : n); x->s1_mean = (float)mean;
            kn->last_verdict = LAB_V_HOLDOUT;
            g_lab_holdouts++;
            if (score_win)
                snprintf(g_lab_event_msg, sizeof(g_lab_event_msg), "lab: %s - %s better on the goal score (%s, %.1f) at %+.1f %% power over %u pair(s), checking it a second time on fresh pairs",
                         g_lab_names[k], asb_lab_arm_name(k, kn->challenger), g_goal_last_why, score, mean * 100.0, n);
            else
            snprintf(g_lab_event_msg, sizeof(g_lab_event_msg), "lab: %s - %s %.1f %% cheaper over %u pair(s), checking it a second time on fresh pairs",
                     g_lab_names[k], asb_lab_arm_name(k, kn->challenger), -mean * 100.0, n);
            g_lab_event = 1;
            asb_lab_trial_reset(kn);
            g_lab_dirty = 1; g_lab_saved_ts = 0; g_lab_record_ask = 1;
            return;
        }
        /* The repeat held. With "confirm every change" the user says yes on the Evolution page;
         * with the autopilot the Evolution check answers; otherwise the lab applies it itself,
         * as it always did - under the canary. */
        int mode = access(ASB_LAB_EVO_CONFIRM, F_OK) == 0 ? 2 : (access(ASB_LAB_EVO_AUTO, F_OK) == 0 ? 1 : 0);
        if (!mode) {
            asb_lab_win(k, wall);
            if (score_win) { kn->last_verdict = LAB_V_GOAL; g_goal_score_wins++; }
            return;
        }
        if (!x->await) {
            x->await = (uint8_t)mode; x->await_ts = x->ask_ts = (uint32_t)wall;
            kn->last_verdict = LAB_V_AWAIT;
            snprintf(g_lab_event_msg, sizeof(g_lab_event_msg), "lab: %s - %s held in the second check (%.1f %% over %u pair(s)), waiting for %s",
                     g_lab_names[k], asb_lab_arm_name(k, kn->challenger), -mean * 100.0, n,
                     mode == 2 ? "your confirmation" : "the Evolution check");
            g_lab_event = 1;
            g_lab_gate_ask = 1;
            asb_lab_drop_blocks(k);
            g_labx_dirty = 1; g_lab_dirty = 1; g_lab_saved_ts = 0;
        }
        return;
    }
    if (n >= nmax) asb_lab_lose(k, x->stage ? LAB_V_HOLDOUT_FAIL : LAB_V_NO_GAIN, wall);
}

/* The champion keeps being measured after a verdict: a cost that climbs away from it tests
 * the knob again at once. */
static void asb_lab_dynamics(int k, float mw) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    if (mw <= 0.0f) return;
    kn->ewma_mw = (kn->ewma_mw > 0.0f) ? 0.7f * kn->ewma_mw + 0.3f * mw : mw;
    if (!kn->converged) { kn->champ_sum += mw; kn->champ_n++; return; }
    if (kn->ref_mw <= 0.0f) { kn->ref_mw = kn->ewma_mw; kn->drift_n = 0; return; }
    float dev = mw / kn->ref_mw - 1.0f;
    if (dev > 0.5f) dev = 0.5f;
    if (dev < -0.5f) dev = -0.5f;
    /* The reference is a running median: one step toward this block's side, up or down. */
    kn->ref_mw *= (mw > kn->ref_mw) ? (1.0f + ASB_LAB_REF_STEP) : (1.0f - ASB_LAB_REF_STEP);
    /* The excess over the slack, accumulated (kept in hundredths in drift_n). */
    float cus = (float)kn->drift_n / 100.0f + dev - ASB_LAB_DRIFT;
    if (cus < 0.0f) cus = 0.0f;
    if (cus >= ASB_LAB_DRIFT_SUM) {
        snprintf(g_lab_event_msg, sizeof(g_lab_event_msg),
                 "lab: %s - the best setting costs %.0f %% more than usual for it, testing again",
                 g_lab_names[k], (double)((kn->ewma_mw / kn->ref_mw - 1.0f) * 100.0f));
        g_lab_event = 1;
        kn->reopen++;
        g_lab.reopen_total++;
        asb_lab_reopen(kn);
        kn->last_verdict = LAB_V_RETEST_COST;
        g_lab_saved_ts = 0;
        g_lab_record_ask = 1;
    } else {
        kn->drift_n = (uint16_t)(cus * 100.0f);
    }
    g_lab_dirty = 1;
}

/* E2, the permanent A/A: every two champion blocks next to each other are a pair of the
 * champion against itself - the method's own noise on this phone, for free and all the time.
 * Each block is in one pair only. Old pairs fade (the sums are halved past ASB_LAB_AA_KEEP), so
 * the number follows the phone. */
static void asb_labx_aa(int k, const asb_lab_last_t *s) {
    asb_labx_knob_t *x = &g_labx.k[k];
    if (s->mw <= 0.0f) return;
    if (x->aa_last.ts && x->aa_last.mw > 0.0f && asb_lab_pairable(k, s, &x->aa_last)) {
        double d = ((double)s->mw - (double)x->aa_last.mw) / (double)x->aa_last.mw;
        if (d > ASB_LAB_WINSOR) d = ASB_LAB_WINSOR;
        if (d < -ASB_LAB_WINSOR) d = -ASB_LAB_WINSOR;
        x->aa_n++;
        double delta = d - x->aa_mean;
        x->aa_mean += delta / (double)x->aa_n;
        x->aa_m2 += delta * (d - x->aa_mean);
        if (x->aa_n > ASB_LAB_AA_KEEP) { x->aa_m2 *= (double)(x->aa_n / 2 - 1) / (double)(x->aa_n - 1); x->aa_n /= 2; }
        x->aa_last.ts = 0;
    } else {
        x->aa_last = *s;
    }
    g_labx_dirty = 1;
}

static int asb_lab_pairable(int k, const asb_lab_last_t *a, const asb_lab_last_t *b) {
    long dt = (long)a->ts - (long)b->ts;
    if (dt < 0) dt = -dt;
    if (dt > (k == LAB_LIFT ? ASB_LAB_PAIR_DT_LIFT_S : ASB_LAB_PAIR_DT_S)) { g_lab_pair_rej_other++; return 0; }
    int dtemp = a->temp_dc - b->temp_dc;
    if (dtemp < 0) dtemp = -dtemp;
    if (dtemp > ASB_LAB_PAIR_TEMP_DC) { g_lab_pair_rej_temp++; return 0; }
    int dsoc = (int)a->soc - (int)b->soc;
    if (dsoc < 0) dsoc = -dsoc;
    if (dsoc > ASB_LAB_PAIR_SOC) { g_lab_pair_rej_soc++; return 0; }
    if (a->band != b->band) { g_lab_pair_rej_other++; return 0; }
    /* V66 dev12: screen-off bus blocks carry their mobile traffic too. Under the 15 KiB/s
     * cut a 40-minute block can still move 30 MiB, and at a 100 mW idle that is a sizeable
     * part of the block's energy; two blocks are compared only when their traffic is alike
     * (within a factor of two above 1 KiB/s - 2.3 MiB in 40 minutes). */
    if (a->traffic >= 0.0f && b->traffic >= 0.0f) {
        float lo = a->traffic < b->traffic ? a->traffic : b->traffic;
        float hi = a->traffic < b->traffic ? b->traffic : a->traffic;
        float floor_kibps = asb_lab_is_off(k) ? 1.0f : 2.0f;
        if (hi > floor_kibps && hi > lo * 2.0f) { g_lab_pair_rej_other++; return 0; }
    }
    return 1;
}

static void asb_lab_sample(int k, int slot, int arm, const asb_lab_last_t *s, long wall) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    if (arm != (slot ? kn->challenger : kn->champion)) { asb_lab_short(k); return; }
    kn->blocks++;
    kn->last_ts = (uint32_t)wall;
    g_lab_blocks_kept++;
    g_lab_dirty = 1;
    if (slot == 0) { asb_lab_dynamics(k, s->mw); asb_labx_aa(k, s); }
    else if (s->mw > 0.0f) { kn->chal_sum += s->mw; kn->chal_n++; }
    if (kn->challenger == kn->champion) return;
    if (g_labx.k[k].await) return;      /* waiting for a confirmation: the champion is measured, no pair is made */
    kn->last[slot] = *s;
    kn->alt = (uint8_t)(1 - slot);
    asb_lab_last_t *o = &kn->last[1 - slot];
    if (!o->ts) return;
    if (!asb_lab_pairable(k, s, o)) {
        if ((long)s->ts - (long)o->ts > (k == LAB_LIFT ? ASB_LAB_PAIR_DT_LIFT_S : ASB_LAB_PAIR_DT_S)) o->ts = 0;
        return;
    }
    const asb_lab_last_t *a = slot ? o : s;
    const asb_lab_last_t *b = slot ? s : o;
    if (a->mw <= 0.0f) return;
    double d = ((double)b->mw - (double)a->mw) / (double)a->mw;
    if (d > ASB_LAB_WINSOR) d = ASB_LAB_WINSOR;
    if (d < -ASB_LAB_WINSOR) d = -ASB_LAB_WINSOR;
    asb_labx_knob_t *x = &g_labx.k[k];
    asb_lab_last_t av = *a, bv = *b;                     /* the reset below clears kn->last */
    a = &av; b = &bv;
    if (x->nd != kn->pairs && !x->watch) {
        /* V68 (field logs: 15-35 pairs, favour -1): pairs without their list have no median, so they
         * could never win, only run to the limit. The trial counts afresh from this pair. */
        uint8_t alt = kn->alt;
        x->stage = 0;
        asb_lab_trial_reset(kn);
        kn->alt = alt;
    }
    if (x->nd != kn->pairs) x->nd = ASB_LABX_D + 1;      /* a canary or a re-check: it needs no median */
    else if (x->nd < ASB_LABX_D) x->d[x->nd++] = (float)d;
    kn->pairs++;
    double delta = d - kn->pr_mean;
    kn->pr_mean += delta / (double)kn->pairs;
    kn->pr_m2 += delta * (d - kn->pr_mean);
    double dp = (double)(b->press - a->press), dh = (double)(b->heat - a->heat);
    kn->pr_press += dp; x->sq_press += dp * dp;
    kn->pr_heat += dh; x->sq_heat += dh * dh;
    if (a->jank >= 0.0f && b->jank >= 0.0f) {
        double dj = (double)(b->jank - a->jank);
        kn->pr_jank += dj; x->sq_jank += dj * dj; kn->jank_pairs++;
    }
    g_labx_dirty = 1;
    kn->last[0].ts = kn->last[1].ts = 0;
    asb_lab_verdict(k, wall);
}

/* ---- E20: how fast an app opens its screens, as a guard for the app knobs -----------------
 * After an app block the governor asks runtime/asb_launch_probe.sh for the launch times Android
 * logged for that app since the block began (the system's own "Displayed" / launch-time events:
 * the time from the start of an activity to its first frame). The probe answers in
 * ASB_LAB_LAUNCH_FILE: "launch1 <pkg> <since> <n> <ms>...". The times are kept per app slot and
 * setting while a trial runs (in memory only: a governor restart starts them again). A saving is
 * refused when the challenger's median launch is slower than the champion's by more than the
 * goal's slack - 15 % on battery, half that on balance, none on performance - plus 30 ms, with at
 * least ASB_LAB_LAUNCH_MIN launches on each side. No launches logged, no guard: nothing is guessed. */
#ifndef ASB_LAB_LAUNCH_FILE
#define ASB_LAB_LAUNCH_FILE  "/dev/.asb/launch.txt"
#endif
#define ASB_LAB_LAUNCH_KEEP  24
#define ASB_LAB_LAUNCH_MIN   5
#define ASB_LAB_LAUNCH_SLACK 0.15
#define ASB_LAB_LAUNCH_FLOOR 30.0
static void (*g_lab_launch_ask)(const char *pkg, long since) = NULL;
static uint16_t g_lab_launch_ms[LAB_APPS][3][ASB_LAB_LAUNCH_KEEP];
static uint8_t  g_lab_launch_n[LAB_APPS][3], g_lab_launch_w[LAB_APPS][3];
static int  g_lab_launch_pk = -1, g_lab_launch_parm = 0;
static long g_lab_launch_psince = 0, g_lab_launch_pts = 0;
static char g_lab_launch_ppkg[48];
static unsigned long g_lab_launch_seen = 0, g_lab_launch_answers = 0;
static void asb_lab_launch_clear(int k) {
    if (!asb_lab_is_app(k)) return;
    memset(g_lab_launch_n[k - LAB_APP0], 0, sizeof(g_lab_launch_n[0]));
    memset(g_lab_launch_w[k - LAB_APP0], 0, sizeof(g_lab_launch_w[0]));
}
static void asb_lab_launch_req(int k, int arm, const char *pkg, long since, long wall) {
    if (!g_lab_launch_ask || !asb_lab_is_app(k) || !pkg || !*pkg || arm < 0 || arm > 2) return;
    g_lab_launch_pk = k; g_lab_launch_parm = arm; g_lab_launch_psince = since; g_lab_launch_pts = wall;
    snprintf(g_lab_launch_ppkg, sizeof(g_lab_launch_ppkg), "%s", pkg);
    g_lab_launch_ask(pkg, since);
}
static void asb_lab_launch_poll(long wall) {
    if (g_lab_launch_pk < 0) return;
    if (wall - g_lab_launch_pts > 180 || wall < g_lab_launch_pts) { g_lab_launch_pk = -1; return; }
    struct stat st;
    if (stat(ASB_LAB_LAUNCH_FILE, &st) != 0 || (long)st.st_mtime < g_lab_launch_pts) return;
    FILE *f = fopen(ASB_LAB_LAUNCH_FILE, "re");
    if (!f) return;
    char pkg[64];
    long since = 0;
    int n = 0;
    if (fscanf(f, "launch1 %63s %ld %d", pkg, &since, &n) == 3 && since == g_lab_launch_psince &&
        !strcmp(pkg, g_lab_launch_ppkg)) {
        int slot = g_lab_launch_pk - LAB_APP0, arm = g_lab_launch_parm;
        for (int i = 0; i < n && i < 64; i++) {
            long ms = 0;
            if (fscanf(f, "%ld", &ms) != 1) break;
            if (ms <= 0 || ms > 20000) continue;
            g_lab_launch_ms[slot][arm][g_lab_launch_w[slot][arm]] = (uint16_t)ms;
            g_lab_launch_w[slot][arm] = (uint8_t)((g_lab_launch_w[slot][arm] + 1) % ASB_LAB_LAUNCH_KEEP);
            if (g_lab_launch_n[slot][arm] < ASB_LAB_LAUNCH_KEEP) g_lab_launch_n[slot][arm]++;
            g_lab_launch_seen++;
        }
        g_lab_launch_answers++;
        g_lab_launch_pk = -1;
    }
    fclose(f);
}
static double asb_lab_launch_med(int k, int arm) {
    if (!asb_lab_is_app(k) || arm < 0 || arm > 2) return -1.0;
    int slot = k - LAB_APP0, n = g_lab_launch_n[slot][arm];
    if (n < ASB_LAB_LAUNCH_MIN) return -1.0;
    uint16_t v[ASB_LAB_LAUNCH_KEEP];
    memcpy(v, g_lab_launch_ms[slot][arm], sizeof(v));
    for (int i = 1; i < n; i++) { uint16_t t = v[i]; int j = i - 1; while (j >= 0 && v[j] > t) { v[j + 1] = v[j]; j--; } v[j + 1] = t; }
    return (n & 1) ? (double)v[n / 2] : ((double)v[n / 2 - 1] + (double)v[n / 2]) / 2.0;
}
static int asb_lab_launch_bad(int k) {
    const asb_lab_knob_t *kn = &g_lab.k[k];
    double a = asb_lab_launch_med(k, kn->champion), b = asb_lab_launch_med(k, kn->challenger);
    if (a <= 0.0 || b <= 0.0) return 0;
    return b > a * (1.0 + asb_lab_slack(ASB_LAB_LAUNCH_SLACK)) + ASB_LAB_LAUNCH_FLOOR;
}

/* ---- frames: one reading at the start of a block, one at its end ----------------------- */
static void asb_lab_pend_flush(float jank) {
    if (g_lab_pend_k < 0) return;
    g_lab_pend.jank = jank;
    int k = g_lab_pend_k;
    g_lab_pend_k = -1;
    asb_lab_sample(k, g_lab_pend_slot, g_lab_pend_arm, &g_lab_pend, (long)g_lab_pend.ts);
}

static void asb_lab_frames_poll(long wall) {
    long fr = -1, jk = -1;
    if (g_lab_pend_k >= 0) {
        if (g_lab_gfx_read && g_lab_gfx_read(g_lab_pend_pkg, g_lab_pend_ts, &fr, &jk) == 0) {
            float jank = -1.0f;
            if (g_lab_pend_fr0 >= 0 && fr - g_lab_pend_fr0 >= ASB_LAB_JANK_MIN_FRAMES && jk >= g_lab_pend_jk0)
                jank = (float)((double)(jk - g_lab_pend_jk0) / (double)(fr - g_lab_pend_fr0));
            asb_lab_blk_t *nb[2] = { &g_lab_on, &g_lab_lift };
            for (int i = 0; i < 2; i++)
                if (nb[i]->active && nb[i]->need_jank && nb[i]->fr0 < 0 && !strcmp(nb[i]->pkg, g_lab_pend_pkg)) {
                    nb[i]->fr0 = fr; nb[i]->jk0 = jk;
                }
            asb_lab_pend_flush(jank);
        } else if (wall - g_lab_pend_ts >= ASB_LAB_JANK_WAIT_S || wall < g_lab_pend_ts) {
            asb_lab_pend_flush(-1.0f);
        }
    }
    asb_lab_blk_t *bs[2] = { &g_lab_on, &g_lab_lift };
    for (int i = 0; i < 2; i++) {
        asb_lab_blk_t *b = bs[i];
        if (!b->active || !b->need_jank || b->fr0 >= 0 || !g_lab_gfx_read) continue;
        if (g_lab_gfx_read(b->pkg, b->fr_req, &fr, &jk) == 0) { b->fr0 = fr; b->jk0 = jk; }
    }
}

/* ASB_MEASURE_BEGIN - how a block is measured. Evolution plan E13: a change between this mark and
 * ASB_MEASURE_END (or in asb_energy.h) is a new version of the measurement: raise measure_gen in
 * runtime/asb_measure.gen (tests/asb_smart.sh checks the hash), and pairs from before it are not
 * compared with pairs after it. Any other change to the module keeps the pairs. */
/* ---- blocks ---------------------------------------------------------------------------- */
static void asb_lab_blk_begin(asb_lab_blk_t *b, int k, const asb_lab_in_t *in, const char *pkg) {
    asb_lab_setup(k, in->explore, in->wall);
    asb_lab_knob_t *kn = &g_lab.k[k];
    memset(b, 0, sizeof(*b));
    b->active = 1;
    b->knob = k;
    b->slot = (kn->challenger != kn->champion) ? kn->alt : 0;
    b->arm = b->slot ? kn->challenger : kn->champion;
    if (k == LAB_MEM_OFF && g_lab_evo.active && g_lab_evo.idx < g_lab_evo.n) {
        char c = g_lab_evo.plan[g_lab_evo.idx];
        b->evo = 1; b->evo_idx = g_lab_evo.idx; b->evo_ph = c; b->evo_ab = 0; b->evo_chk_ms = in->now_ms;
        b->slot = 0;
        b->arm = (c == 'B' || c == 'b') ? g_lab_evo.arm : g_lab_evo.champ;
        g_lab_evo.ab_pending = (c == 'B' || c == 'b');
        asb_lab_evo_out("beg|%s|%d|%c|%d|%ld|%d|%d|%ld\n", g_lab_evo.exp, b->evo_idx, c, b->arm, in->wall,
                        in->bat_temp_dc, in->soc, g_lab_off_spell);
    }
    b->t0_ms = b->last_ms = in->now_ms;
    b->wall0 = in->wall;
    b->t0_dc = b->tlast_dc = b->tmin_dc = b->tmax_dc = in->bat_temp_dc;
    b->soc0 = in->soc;
    b->band = (k == LAB_RADIO || k == LAB_MEM_ON || asb_lab_is_app(k)) ? in->bright_band : -1;
    b->net0 = (k == LAB_RADIO) ? in->mobile_bytes : ((asb_lab_is_off(k) && g_lab_read_net) ? g_lab_read_net() : -1);
    b->cc0 = (asb_lab_is_off(k) && g_lab_read_cc) ? g_lab_read_cc() : -1;
    b->ke0 = b->ke0_sleep = b->ke0_svms = -1;
    if (asb_lab_is_off(k) && g_lab_read_ke &&
        g_lab_read_ke(&b->ke0, &b->ke0_sleep, &b->ke0_svms) != 0) b->ke0 = -1;
    b->fr0 = b->jk0 = -1;
    if (pkg && *pkg) {
        snprintf(b->pkg, sizeof(b->pkg), "%s", pkg);
        b->need_jank = 1;
        b->fr_req = in->wall;
        if (g_lab_gfx_ask) g_lab_gfx_ask(b->pkg);
    }
}

static void asb_lab_blk_track(asb_lab_blk_t *b, const asb_lab_in_t *in) {
    long long dt = in->now_ms - b->last_ms;
    b->last_ms = in->now_ms;
    b->ticks++;
    if (in->bat_temp_dc < b->tmin_dc) b->tmin_dc = in->bat_temp_dc;
    if (in->bat_temp_dc > b->tmax_dc) b->tmax_dc = in->bat_temp_dc;
    b->tlast_dc = in->bat_temp_dc;
    if (in->voltage_uv > 3000000 && in->voltage_uv < 4800000) { b->v_sum += in->voltage_uv; b->v_n++; }
    if (b->knob == LAB_MEM_OFF) { if (in->idle_busy) b->ticks_busy++; return; }
    if (b->knob == LAB_MEM_MUS) return;      /* music keeps the CPU awake: busy is the context, not noise */
    if (in->at_ceiling) b->ticks_press++;
    if (dt > 0 && dt <= ASB_LAB_TICK_MAX_MS && in->ma > 0 && in->ma < 8000 &&
        in->voltage_uv > 3000000 && in->voltage_uv < 4800000) {
        double sec = (double)dt / 1000.0;
        b->j += (double)in->ma * ((double)in->voltage_uv / 1e6) * sec / 1000.0;
        b->s += sec;
    }
}

/* A screen-off bus block's cost from the charge counter, or why it cannot be used. One rule for
 * the lab's own blocks and for an Evolution window. */
enum { OFFM_OK = 0, OFFM_CC, OFFM_BUSY, OFFM_TRAFFIC };
static double g_lab_off_bf = 0.0, g_lab_off_kib = 0.0, g_lab_off_raw = 0.0;
static int asb_labx_bg_ready(void) { return g_labx.bg.n >= ASB_LAB_BG_MIN; }
/* The background model's slopes (mW per awake share, mW per KiB/s), never negative, and the
 * champion blocks' usual awake share and traffic. */
static void asb_labx_bg_coef(double *b1, double *b2, double *mx, double *mz) {
    const asb_labx_bg_t *g = &g_labx.bg;
    double n = g->n;
    *b1 = *b2 = 0.0; *mx = *mz = 0.0;
    if (n < 2.0) return;
    *mx = g->sx / n; *mz = g->sz / n;
    double sxx = g->sxx - g->sx * g->sx / n, szz = g->szz - g->sz * g->sz / n, sxz = g->sxz - g->sx * g->sz / n;
    double sxy = g->sxy - g->sx * g->sy / n, szy = g->szy - g->sz * g->sy / n;
    double det = sxx * szz - sxz * sxz;
    if (sxx > 1e-9 && szz > 1e-9 && det > 1e-12 * sxx * szz) {
        *b1 = (szz * sxy - sxz * szy) / det;
        *b2 = (sxx * szy - sxz * sxy) / det;
    }
    if (*b1 < 0.0 || *b2 < 0.0 || det <= 1e-12 * sxx * szz) {
        *b1 = sxx > 1e-9 ? sxy / sxx : 0.0;
        *b2 = szz > 1e-9 ? szy / szz : 0.0;
        if (*b1 < 0.0) *b1 = 0.0;
        if (*b2 < 0.0) *b2 = 0.0;
        if (*b1 > 0.0 && *b2 > 0.0) {
            /* both alone: keep the one that explains more */
            if (sxy * sxy / sxx >= szy * szy / szz) *b2 = 0.0; else *b1 = 0.0;
        }
    }
}
static void asb_labx_bg_learn(double x, double z, double y) {
    asb_labx_bg_t *g = &g_labx.bg;
    if (y <= 1.0 || x < 0.0 || z < 0.0) return;
    if (g->n >= ASB_LAB_BG_KEEP) {
        g->n *= 0.5; g->sx *= 0.5; g->sz *= 0.5; g->sy *= 0.5; g->sxx *= 0.5; g->szz *= 0.5;
        g->sxz *= 0.5; g->sxy *= 0.5; g->szy *= 0.5;
    }
    g->n += 1.0; g->sx += x; g->sz += z; g->sy += y; g->sxx += x * x; g->szz += z * z;
    g->sxz += x * z; g->sxy += x * y; g->szy += z * y;
    g_labx_dirty = 1;
}
static int asb_lab_off_measure(const asb_lab_blk_t *b, long dur, asb_lab_last_t *s, long *cc1_out) {
    long cc1 = g_lab_read_cc ? g_lab_read_cc() : -1;
    if (cc1_out) *cc1_out = cc1;
    /* Smart V8 (U7): the kernel meter beside the charge counter. */
    long long ke1 = -1, ke1_sleep = -1, ke1_svms = -1, ke_d = -1;
    if (b->ke0 >= 0 && g_lab_read_ke && g_lab_read_ke(&ke1, &ke1_sleep, &ke1_svms) == 0 &&
        ke1 >= b->ke0 && ke1_sleep >= b->ke0_sleep && ke1_svms >= b->ke0_svms) {
        ke_d = ke1 - b->ke0;
        g_lab_ke_blocks++;
        long long ds = ke1_sleep - b->ke0_sleep, dv = ke1_svms - b->ke0_svms;
        if (ke_d > 0) g_lab_ke_sleep_share = (double)ds / (double)ke_d;
        if (dv > 60000) g_lab_ke_sleep_ma = (double)ds / 1000.0 / ((double)dv / 3600000.0);
    }
    int cc_ok = !(b->cc0 <= 0 || cc1 <= 0 || cc1 >= b->cc0);
    if (cc_ok && ke_d > 0) {
        /* Both moved: they should tell the same story within the gauge's whole-mAh steps and
         * the one stretch the kernel has not closed yet. */
        double c = (double)(b->cc0 - cc1), d = (double)ke_d;
        if (d > c * 0.75 - 2000.0 && d < c * 1.25 + 2000.0) g_lab_ke_agree++; else g_lab_ke_disagree++;
    }
    long used_cc0 = b->cc0, used_cc1 = cc1;
    if (!cc_ok && ke_d > 1000 && dur > 0) {
        /* The charge counter file did not move (or is gone) but the kernel's did: measure with it. */
        used_cc0 = 1000000000L; used_cc1 = used_cc0 - (long)ke_d;
        g_lab_ke_fallback++;
    } else if (!cc_ok) {
        return OFFM_CC;
    }
    if (b->v_n == 0) return OFFM_CC;
    double bf = b->ticks > 0 ? (double)b->ticks_busy / (double)b->ticks : 0.0, kib = -1.0;
    if (b->net0 >= 0 && g_lab_read_net) {
        long long n1 = g_lab_read_net();
        if (n1 >= b->net0 && dur > 0) kib = (double)(n1 - b->net0) / 1024.0 / (double)dur;
    }
    int ready = asb_labx_bg_ready(), over = 0;
    if (b->ticks >= 4 && b->ticks_busy * 4 > b->ticks) {
        if (!ready || bf > ASB_LAB_BG_BUSY_MAX) return OFFM_BUSY;
        over = 1;
    }
    if (b->knob == LAB_MEM_MUS) {
        /* E19: music streams, so its traffic may be twice the idle rule; the background model
         * was learnt on idle blocks and is not applied (pairs still need alike traffic). */
        if (kib >= 2.0 * (double)ASB_LAB_NET_KIBPS_MAX) return OFFM_TRAFFIC;
        ready = 0; over = 0;
    } else if (kib >= (double)ASB_LAB_NET_KIBPS_MAX) {
        if (!ready || kib >= (double)ASB_LAB_BG_KIBPS_MAX) return OFFM_TRAFFIC;
        over = 1;
    }
    if (kib >= 0.0) s->traffic = (float)kib;
    double ma = ((double)(used_cc0 - used_cc1) / 1000.0) / ((double)dur / 3600.0);
    double v = ((double)b->v_sum / (double)b->v_n) / 1e6;
    double mw = ma * v;
    g_lab_off_bf = bf; g_lab_off_kib = kib < 0.0 ? 0.0 : kib; g_lab_off_raw = mw;
    if (ready) {
        /* E1: the block's cost as if its background had been the usual one - what the phone
         * did on its own is taken out, what the setting did stays. */
        double b1, b2, mx, mz;
        asb_labx_bg_coef(&b1, &b2, &mx, &mz);
        double adj = mw - b1 * (bf - mx) - b2 * (g_lab_off_kib - mz);
        if (adj > 1.0 && adj > 0.3 * mw) mw = adj;
        else if (over) return bf > ASB_LAB_BG_BUSY_MAX * 0.5 ? OFFM_BUSY : OFFM_TRAFFIC;
        if (over) g_lab_bg_adjusted++;
    }
    s->mw = (float)mw;
    return OFFM_OK;
}

static void asb_lab_blk_end(asb_lab_blk_t *b, const asb_lab_in_t *in) {
    if (!b->active) return;
    b->active = 0;
    int k = b->knob;
    long dur = asb_lab_blk_active_s(b, in->now_ms);
    if (b->evo) { g_lab_off_evo++; asb_lab_evo_end(b, in, dur, 0); return; }
    long min_s = (k == LAB_MEM_OFF) ? ASB_LAB_OFF_MIN_S : (k == LAB_MEM_MUS) ? ASB_LAB_MUS_MIN_S :
                 (asb_lab_is_app(k) ? ASB_LAB_APP_MIN_S : (k == LAB_RADIO ? ASB_LAB_RADIO_MIN_S : ASB_LAB_ON_MIN_S));
    if (k == LAB_MEM_OFF) g_lab_off_why[OFFW_BEGUN]++;
    if (dur < min_s) { asb_lab_short(k); if (k == LAB_MEM_OFF) g_lab_off_why[OFFW_SHORT]++; return; }
    asb_lab_last_t s;
    memset(&s, 0, sizeof(s));
    s.ts = (uint32_t)in->wall;
    s.temp_dc = (int16_t)b->t0_dc;
    s.soc = (uint8_t)(b->soc0 < 0 ? 0 : (b->soc0 > 100 ? 100 : b->soc0));
    s.band = (int8_t)b->band;
    s.jank = -1.0f;
    s.traffic = -1.0f;
    if (b->tmax_dc - b->tmin_dc > ASB_LAB_CLIMATE_DC) {
        g_lab_blocks_rejected++;
        if (k == LAB_MEM_OFF) g_lab_off_why[OFFW_CLIMATE]++;
        return;
    }
    if (k == LAB_MEM_MUS) {
        if (asb_lab_off_measure(b, dur, &s, NULL) != OFFM_OK || s.mw <= 1.0f || s.mw > 30000.0f) { g_lab_blocks_rejected++; return; }
    } else if (k == LAB_MEM_OFF) {
        int r = asb_lab_off_measure(b, dur, &s, NULL);
        if (r != OFFM_OK) {
            g_lab_blocks_rejected++;
            if (r == OFFM_TRAFFIC) g_lab_blocks_radio++;
            g_lab_off_why[r == OFFM_CC ? OFFW_CC : (r == OFFM_BUSY ? OFFW_BUSY : OFFW_TRAFFIC)]++;
            return;
        }
        if (s.mw <= 1.0f || s.mw > 30000.0f) { g_lab_blocks_rejected++; g_lab_off_why[OFFW_RANGE]++; return; }
        g_lab_off_why[OFFW_KEPT]++;
        if (b->slot == 0 && b->arm == g_lab.k[k].champion) asb_labx_bg_learn(g_lab_off_bf, g_lab_off_kib, g_lab_off_raw);
    } else {
        if (b->s < 0.7 * (double)dur || b->s <= 0.0) { g_lab_blocks_rejected++; return; }
        s.mw = (float)(b->j / b->s * 1000.0);
        s.press = b->ticks > 0 ? (float)b->ticks_press / (float)b->ticks : 0.0f;
        s.heat = (float)((double)(b->tlast_dc - b->t0_dc) * 3600.0 / (double)dur);
        if (k == LAB_RADIO && b->net0 >= 0 && in->mobile_bytes >= b->net0)
            s.traffic = (float)((double)(in->mobile_bytes - b->net0) / 1024.0 / (double)dur);
    }
    if (s.mw <= 1.0f || s.mw > 30000.0f) { g_lab_blocks_rejected++; return; }
    if (asb_lab_is_app(k)) asb_lab_launch_req(k, b->arm, b->pkg, b->wall0, in->wall);
    if (b->need_jank && b->fr0 >= 0) {
        asb_lab_pend_flush(-1.0f);
        g_lab_pend = s;
        g_lab_pend_k = k;
        g_lab_pend_slot = b->slot;
        g_lab_pend_arm = b->arm;
        g_lab_pend_ts = in->wall;
        g_lab_pend_fr0 = b->fr0;
        g_lab_pend_jk0 = b->jk0;
        memcpy(g_lab_pend_pkg, b->pkg, sizeof(g_lab_pend_pkg)); g_lab_pend_pkg[sizeof(g_lab_pend_pkg) - 1] = 0;
        if (g_lab_gfx_ask) g_lab_gfx_ask(b->pkg);
        return;
    }
    asb_lab_sample(k, b->slot, b->arm, &s, in->wall);
}

/* The wake lift: a block is a run of glances, all woken under one setting. */
static void asb_lab_glance(int screen_on_ses_s, float ses_j, float ses_s, const asb_lab_in_t *in) {
    asb_lab_blk_t *b = &g_lab_lift;
    if (!b->active || screen_on_ses_s > ASB_LAB_GLANCE_S || ses_s < 5.0f || ses_j <= 0.0f) return;
    b->j += (double)ses_j;
    b->s += (double)ses_s;
    b->glances++;
    if (in->bat_temp_dc > b->tmax_dc) b->tmax_dc = in->bat_temp_dc;
    if (in->bat_temp_dc < b->tmin_dc) b->tmin_dc = in->bat_temp_dc;
}

static void asb_lab_lift_close(const asb_lab_in_t *in) {
    asb_lab_blk_t *b = &g_lab_lift;
    if (!b->active) return;
    long age = in->wall - b->wall0;
    int done = b->glances >= ASB_LAB_LIFT_GLANCES ||
               (b->glances >= ASB_LAB_LIFT_MIN_GL && age >= ASB_LAB_LIFT_MAX_S);
    if (!done) {
        if (age >= ASB_LAB_LIFT_DROP_S || age < 0) { b->active = 0; asb_lab_short(LAB_LIFT); }
        return;
    }
    b->active = 0;
    if (b->s <= 0.0) { g_lab_blocks_rejected++; return; }
    asb_lab_last_t s;
    memset(&s, 0, sizeof(s));
    s.ts = (uint32_t)in->wall;
    s.temp_dc = (int16_t)b->t0_dc;
    s.soc = (uint8_t)(b->soc0 < 0 ? 0 : (b->soc0 > 100 ? 100 : b->soc0));
    s.band = -1;
    s.jank = -1.0f;
    s.traffic = -1.0f;
    s.mw = (float)(b->j / b->s * 1000.0);
    if (s.mw <= 1.0f || s.mw > 30000.0f) { g_lab_blocks_rejected++; return; }
    if (b->need_jank && b->fr0 >= 0) {
        asb_lab_pend_flush(-1.0f);
        g_lab_pend = s;
        g_lab_pend_k = LAB_LIFT;
        g_lab_pend_slot = b->slot;
        g_lab_pend_arm = b->arm;
        g_lab_pend_ts = in->wall;
        g_lab_pend_fr0 = b->fr0;
        g_lab_pend_jk0 = b->jk0;
        memcpy(g_lab_pend_pkg, b->pkg, sizeof(g_lab_pend_pkg)); g_lab_pend_pkg[sizeof(g_lab_pend_pkg) - 1] = 0;
        if (g_lab_gfx_ask) g_lab_gfx_ask(b->pkg);
        return;
    }
    asb_lab_sample(LAB_LIFT, b->slot, b->arm, &s, in->wall);
}

/* ASB_MEASURE_END */

/* ---- the three apps --------------------------------------------------------------------- */
typedef struct { uint64_t hash; const char *pkg; float j; } asb_lab_app_cand_t;

static int asb_lab_app_slot(uint64_t hash) {
    if (!hash) return -1;
    for (int i = 0; i < LAB_APPS; i++) if (g_lab.k[LAB_APP0 + i].key == hash) return i;
    return -1;
}

/* Smart V8 (A2): the recipe layer (asb_recipe.h) keeps a decided app lean as the app's own
 * recipe. With these set, the three slots are experiment slots for the top eight apps: an app
 * whose decided lean is kept as a recipe (and not due for its 21-day re-check) needs no slot, and
 * a decided slot whose app is kept that way makes room for the next app without one. An app that
 * comes back for its re-check starts from the lean its recipe holds (the lab then tries the step
 * back to the default, as in any re-check). NULL: the three dearest apps, as before. */
#define LAB_APP_CANDS 8
static int (*g_lab_app_banked)(uint64_t hash) = NULL;
static int (*g_lab_app_seed)(uint64_t hash) = NULL;
static unsigned long g_lab_app_rotations = 0;

/* The three apps that cost the most, from the energy table (ordered, dearest first). A slot
 * keeps its app while the app stays in the top three, or for 14 days after it left. */
static void asb_lab_pick_apps(const asb_lab_app_cand_t *c, int n, long wall) {
    int lim = g_lab_app_banked ? LAB_APP_CANDS : LAB_APPS;
    if (n > lim) n = lim;
    for (int i = 0; i < n; i++) {
        if (!c[i].hash || !c[i].pkg || !*c[i].pkg) continue;
        int s = asb_lab_app_slot(c[i].hash);
        if (s >= 0) { g_lab.k[LAB_APP0 + s].last_ts = (uint32_t)wall; continue; }
        if (g_lab_app_banked && g_lab_app_banked(c[i].hash)) continue;
        int pick = -1, rot = 0;
        for (int j = 0; j < LAB_APPS && pick < 0; j++) if (!g_lab.k[LAB_APP0 + j].key) pick = j;
        for (int j = 0; j < LAB_APPS && pick < 0; j++) {
            asb_lab_knob_t *kn = &g_lab.k[LAB_APP0 + j];
            int still = 0;
            for (int q = 0; q < n; q++) if (c[q].hash == kn->key) still = 1;
            if (!still && wall - (long)kn->last_ts >= ASB_LAB_APP_STALE_S) pick = j;
        }
        if (pick < 0 && g_lab_app_banked)
            for (int j = 0; j < LAB_APPS; j++) {
                const asb_lab_knob_t *kn = &g_lab.k[LAB_APP0 + j];
                if (!kn->converged || !g_lab_app_banked(kn->key)) continue;
                if (g_lab_on.active && g_lab_on.knob == LAB_APP0 + j) continue;
                if (pick < 0 || kn->conv_ts < g_lab.k[LAB_APP0 + pick].conv_ts) { pick = j; rot = 1; }
            }
        if (pick < 0) continue;
        if (rot) g_lab_app_rotations++;
        if (g_lab_on.active && g_lab_on.knob == LAB_APP0 + pick) g_lab_on.active = 0;
        asb_lab_knob_t *kn = &g_lab.k[LAB_APP0 + pick];
        memset(kn, 0, sizeof(*kn));
        kn->key = c[i].hash;
        snprintf(kn->pkg, sizeof(kn->pkg), "%s", c[i].pkg);
        kn->tried = 1;
        kn->mver = g_lab_mver[LAB_APP0 + pick];
        kn->last_ts = (uint32_t)wall;
        if (g_lab_app_seed) {
            int a = g_lab_app_seed(kn->key);
            if (a > 0 && a < asb_lab_narms(LAB_APP0 + pick)) {
                kn->champion = kn->challenger = (uint8_t)a;
                kn->tried = (uint8_t)(1u << a);
                kn->last_verdict = LAB_V_RETEST_AGE;
            }
        }
        g_lab_dirty = 1;
    }
}

/* ---- the memory bus --------------------------------------------------------------------
 * The CPU's votes on the memory bus: on Qualcomm parts, each voter directory under
 * bus_dcvs/DDR and bus_dcvs/LLCC that has a writable max_freq (memory-latency and bandwidth
 * monitors); elsewhere a devfreq device named for DDR. The display, GPU, video and modem vote
 * through their own interconnect paths, which are never touched - a cap here slows only what
 * the CPU asks of the bus. A value is written only under the voter's own original, read back,
 * and given back when the cap ends. A voter whose value someone else changed, or that refused
 * three writes, is left alone until the next boot. */
#define ASB_MEM_MAX_V 16
typedef struct {
    char path[200];
    long orig, written;
    int  dom, fails, yielded, owned;
} asb_mem_voter_t;
typedef struct {
    char name[16];
    long hw_max, hw_min;
    long avail[40];
    int  navail;
} asb_mem_dom_t;
static asb_mem_voter_t g_mem_v[ASB_MEM_MAX_V];
static asb_mem_dom_t   g_mem_dom[4];
static int  g_mem_nv = 0, g_mem_ndom = 0, g_mem_probe = 0;
/* V66 test31: the summary is written at governor start (bus "unprobed") and then only on the
 * lab's 15-minute save of changed state, so a probe that finished a tick later stayed
 * published as "unprobed" until the next save (owner's OP15: Evolution blocked as not_exposed,
 * then aa_required on the same build after a wait). The probe result is published at once. */
static int  g_mem_probe_unpublished = 0;
static const char *g_mem_kind = "-";
static int  g_mem_cap_now = 0;
static unsigned long g_mem_writes = 0, g_mem_restores = 0, g_mem_yields = 0, g_mem_fails = 0;

static long asb_mem_read(const char *p) {
    FILE *f = fopen(p, "re");
    if (!f) return -1;
    char buf[64] = {0};
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = 0;
    char *e = NULL;
    long v = strtol(buf, &e, 10);
    return (e == buf) ? -1 : v;
}
static int asb_mem_write(const char *p, long v) {
    FILE *f = fopen(p, "we");
    if (!f) return -1;
#ifdef ASB_MEM_FIXTURE_ROUND
    if (v == ASB_MEM_FIXTURE_ROUND) v += 1;   /* host fixture: a kernel that rounds this step */
#endif
    int rc = fprintf(f, "%ld\n", v) > 0 ? 0 : -1;
    if (fclose(f) != 0) rc = -1;
    return rc;
}
static void asb_mem_dom_freqs(asb_mem_dom_t *d, const char *avail) {
    FILE *f = fopen(avail, "re");
    d->navail = 0;
    if (!f) return;
    char buf[1024] = {0};
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = 0;
    char *p = buf;
    while (*p && d->navail < 40) {
        while (*p == ' ' || *p == '\n' || *p == '\t') p++;
        if (!*p) break;
        char *e = NULL;
        long v = strtol(p, &e, 10);
        if (e == p) break;
        if (v > 0) d->avail[d->navail++] = v;
        p = e;
    }
    for (int i = 1; i < d->navail; i++)
        for (int j = i; j > 0 && d->avail[j - 1] > d->avail[j]; j--) {
            long t = d->avail[j]; d->avail[j] = d->avail[j - 1]; d->avail[j - 1] = t;
        }
    if (d->navail > 0) {
        if (d->hw_min <= 0) d->hw_min = d->avail[0];
        if (d->hw_max <= 0) d->hw_max = d->avail[d->navail - 1];
    }
}
static void asb_mem_add_voter(const char *path, int dom) {
    if (g_mem_nv >= ASB_MEM_MAX_V) return;
    if (access(path, R_OK | W_OK) != 0) return;
    long v = asb_mem_read(path);
    if (v <= 0) return;
    asb_mem_voter_t *m = &g_mem_v[g_mem_nv++];
    memset(m, 0, sizeof(*m));
    snprintf(m->path, sizeof(m->path), "%s", path);
    m->orig = -1; m->written = -1; m->dom = dom;
}
/* bus_dcvs lives under /sys/devices/system/cpu and its voters are the CPU's own (memlat per
 * cluster, the CPU bandwidth monitors). A voter named for another client - GPU, display,
 * video, camera, DSP/NPU, modem - is never capped, whatever a ROM puts there (V66 dev14, an
 * audit asked for the owner check; none of these appear on the OP15). */
static int asb_mem_cpu_voter(const char *name) {
    static const char *const other[] = { "gpu", "kgsl", "disp", "mdss", "dpu", "venus", "video", "vidc", "cam",
                                         "cdsp", "adsp", "npu", "nsp", "modem", "mss", "ipa", NULL };
    for (int i = 0; other[i]; i++) if (strstr(name, other[i])) return 0;
    return 1;
}
static void asb_mem_probe_run(void) {
    g_mem_probe = -1;
    g_mem_nv = 0; g_mem_ndom = 0;
    static const char *const doms[2] = { "DDR", "LLCC" };
    char p[256];
    for (int di = 0; di < 2; di++) {
        snprintf(p, sizeof(p), "%s/%s", ASB_MEM_ROOT, doms[di]);
        DIR *d = opendir(p);
        if (!d) continue;
        asb_mem_dom_t *dm = &g_mem_dom[g_mem_ndom];
        memset(dm, 0, sizeof(*dm));
        snprintf(dm->name, sizeof(dm->name), "%s", doms[di]);
        snprintf(p, sizeof(p), "%s/%s/hw_max_freq", ASB_MEM_ROOT, doms[di]); dm->hw_max = asb_mem_read(p);
        snprintf(p, sizeof(p), "%s/%s/hw_min_freq", ASB_MEM_ROOT, doms[di]); dm->hw_min = asb_mem_read(p);
        snprintf(p, sizeof(p), "%s/%s/available_frequencies", ASB_MEM_ROOT, doms[di]);
        asb_mem_dom_freqs(dm, p);
        int before = g_mem_nv;
        struct dirent *de;
        while ((de = readdir(d)) != NULL) {
            if (de->d_name[0] == '.' || !asb_mem_cpu_voter(de->d_name)) continue;
            char vp[256];
            if (snprintf(vp, sizeof(vp), "%s/%s/%s/max_freq", ASB_MEM_ROOT, doms[di], de->d_name) >= (int)sizeof(vp)) continue;
            asb_mem_add_voter(vp, g_mem_ndom);
        }
        closedir(d);
        if (g_mem_nv > before && dm->hw_max > 0 && dm->hw_min > 0 && dm->hw_max > dm->hw_min) { g_mem_ndom++; g_mem_kind = "bus_dcvs"; }
        else g_mem_nv = before;
    }
    if (g_mem_nv == 0) {
        DIR *d = opendir(ASB_MEM_DEVFREQ);
        if (d) {
            struct dirent *de;
            while ((de = readdir(d)) != NULL && g_mem_ndom < 4) {
                if (de->d_name[0] == '.' || strstr(de->d_name, "bw") || strstr(de->d_name, "gpu")) continue;
                if (!strstr(de->d_name, "ddr") && !strstr(de->d_name, "dvfsrc")) continue;
                asb_mem_dom_t *dm = &g_mem_dom[g_mem_ndom];
                memset(dm, 0, sizeof(*dm));
                snprintf(dm->name, sizeof(dm->name), "%.15s", de->d_name);
                if (snprintf(p, sizeof(p), "%s/%s/available_frequencies", ASB_MEM_DEVFREQ, de->d_name) >= (int)sizeof(p)) continue;
                asb_mem_dom_freqs(dm, p);
                char vp[256];
                if (snprintf(vp, sizeof(vp), "%s/%s/max_freq", ASB_MEM_DEVFREQ, de->d_name) >= (int)sizeof(vp)) continue;
                int before = g_mem_nv;
                asb_mem_add_voter(vp, g_mem_ndom);
                if (g_mem_nv > before && dm->navail >= 2) { g_mem_ndom++; g_mem_kind = "devfreq"; }
                else g_mem_nv = before;
            }
            closedir(d);
        }
    }
    if (g_mem_nv > 0) g_mem_probe = 1;
    g_mem_probe_unpublished = 1;
}

/* The step a cap of pct (or -1: the lowest step) asks for: the lowest listed step at or above
 * that share of the maximum, never under the domain's own minimum. */
static long asb_mem_target(const asb_mem_dom_t *d, int pct) {
    if (pct < 0) return d->hw_min;
    long want = d->hw_max * pct / 100;
    for (int i = 0; i < d->navail; i++) if (d->avail[i] >= want) return d->avail[i] < d->hw_min ? d->hw_min : d->avail[i];
    return d->hw_max;
}

static void asb_mem_give_back(void) {
    for (int i = 0; i < g_mem_nv; i++) {
        asb_mem_voter_t *m = &g_mem_v[i];
        if (!m->owned) continue;
        long cur = asb_mem_read(m->path);
        if (cur != m->written) { m->owned = 0; m->yielded = 1; g_mem_yields++; continue; }
        if (asb_mem_write(m->path, m->orig) == 0 && asb_mem_read(m->path) == m->orig) {
            m->owned = 0; g_mem_restores++;
        } else if (++m->fails >= 3) { m->owned = 0; m->yielded = 1; g_mem_yields++; g_mem_fails++; }
    }
}

/* pct: 0 none, -1 the lowest step, else % of the bus maximum. A cap in force is checked
 * against its readback every 30 s: a value someone else wrote is theirs from then on. */
static void asb_mem_apply(int pct, long now) {
    static long checked = 0;
    if (!pct && !g_mem_cap_now) return;
    if (g_mem_probe == 0) asb_mem_probe_run();
    if (g_mem_probe != 1) return;
    if (pct == g_mem_cap_now) {
        if (checked && now >= checked && now - checked < 30) return;
        checked = now;
        for (int i = 0; i < g_mem_nv; i++) {
            asb_mem_voter_t *m = &g_mem_v[i];
            if (m->owned && asb_mem_read(m->path) != m->written) { m->owned = 0; m->yielded = 1; g_mem_yields++; }
        }
        return;
    }
    checked = now;
    if (!pct) { asb_mem_give_back(); g_mem_cap_now = 0; return; }
    for (int i = 0; i < g_mem_nv; i++) {
        asb_mem_voter_t *m = &g_mem_v[i];
        if (m->yielded) continue;
        const asb_mem_dom_t *d = &g_mem_dom[m->dom];
        long cur = asb_mem_read(m->path);
        if (cur <= 0) continue;
        if (m->owned && cur != m->written) { m->owned = 0; m->yielded = 1; g_mem_yields++; continue; }
        if (!m->owned) m->orig = cur;
        long t = asb_mem_target(d, pct);
        if (t >= m->orig) {
            if (m->owned && asb_mem_write(m->path, m->orig) == 0) { m->owned = 0; g_mem_restores++; }
            continue;
        }
        if (asb_mem_write(m->path, t) == 0) {
            long rb = asb_mem_read(m->path);
            if (rb == t) {
                m->written = t; m->owned = 1; g_mem_writes++;
            } else {
                /* V66 dev14: the write was taken but a different value reads back - the kernel
                 * moved it, or another writer was there at the same moment. The value before
                 * ASB is put back and the voter is not used again this session: a cap ASB
                 * cannot read back is a cap it cannot account for. Until now an unowned voter
                 * was left at that value, never given back. */
                g_mem_fails++;
                if (rb != m->orig) asb_mem_write(m->path, m->orig);
                m->owned = 0; m->yielded = 1; g_mem_yields++;
            }
        } else {
            g_mem_fails++;
            if (m->owned && asb_mem_read(m->path) != m->written) { m->owned = 0; }
            if (++m->fails >= 3) { m->yielded = 1; g_mem_yields++; if (m->owned) { asb_mem_write(m->path, m->orig); m->owned = 0; } }
        }
    }
    g_mem_cap_now = pct;
}

static int asb_mem_active_voters(void) {
    int n = 0;
    for (int i = 0; i < g_mem_nv; i++) if (!g_mem_v[i].yielded) n++;
    return n;
}

/* ---- Evolution Engine, stage 4: the owner side (see ASB_LAB_EVO_PIN above) ---------------- */
static void asb_lab_evo_out(const char *fmt, ...) {
    if (g_lab_evo_lines >= ASB_EVO_OUT_MAX) return;
    FILE *f = fopen(ASB_LAB_EVO_OUT, "ae");
    if (!f) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fclose(f);
    g_lab_evo_lines++;
}

static void asb_lab_evo_refuse(const char *exp, const char *why, long wall) {
    if (!strcmp(exp, g_lab_evo_ref) && !strcmp(why, g_lab_evo_ref_why)) return;   /* said once */
    snprintf(g_lab_evo_ref, sizeof(g_lab_evo_ref), "%.19s", exp);
    snprintf(g_lab_evo_ref_why, sizeof(g_lab_evo_ref_why), "%.23s", why);
    asb_lab_evo_out("ref|%s|%s|%ld\n", exp, why, wall);
}

/* The experiment ends: its window under way ends now, the champion applies from this tick, and
 * the next bus write is read back as the restore proof (asb_lab_evo_after_apply). */
static void asb_lab_evo_release(const asb_lab_in_t *in, const char *why) {
    asb_lab_evo_t *e = &g_lab_evo;
    if (!e->active) return;
    if (g_lab_off.active && g_lab_off.evo) {
        g_lab_off.active = 0;
        asb_lab_evo_end(&g_lab_off, in, asb_lab_blk_active_s(&g_lab_off, in->now_ms), 1);
    }
    e->active = 0;
    e->ab_pending = 0;
    snprintf(g_lab_evo_done, sizeof(g_lab_evo_done), "%.19s", e->exp);
    snprintf(g_lab_evo_rp_exp, sizeof(g_lab_evo_rp_exp), "%.19s", e->exp);
    g_lab_evo_rp_chal = g_lab_mem_off_arm[e->arm];
    g_lab_evo_rp_written = e->chal_written;
    g_lab_evo_rp = 1;
    asb_lab_evo_out("rel|%s|%s|%ld\n", e->exp, why, in->wall);
}

static void asb_lab_evo_end(asb_lab_blk_t *b, const asb_lab_in_t *in, long dur, int stopped) {
    asb_lab_evo_t *e = &g_lab_evo;
    asb_lab_last_t s;
    memset(&s, 0, sizeof(s));
    s.ts = (uint32_t)in->wall;
    s.temp_dc = (int16_t)b->t0_dc;
    s.soc = (uint8_t)(b->soc0 < 0 ? 0 : (b->soc0 > 100 ? 100 : b->soc0));
    s.band = -1; s.jank = -1.0f; s.traffic = -1.0f;
    long cc1 = -1;
    const char *res = "kept";
    int chal = (b->evo_ph == 'B' || b->evo_ph == 'b');
    if (stopped) res = "stopped";
    else if (dur < ASB_LAB_OFF_MIN_S) res = "short";
    else if (b->tmax_dc - b->tmin_dc > ASB_LAB_CLIMATE_DC) res = "climate";
    else {
        int r = asb_lab_off_measure(b, dur, &s, &cc1);
        if (r == OFFM_CC) res = "no_charge_counter";
        else if (r == OFFM_BUSY) res = "busy";
        else if (r == OFFM_TRAFFIC) res = "traffic";
        else if (s.mw <= 1.0f || s.mw > 30000.0f) res = "out_of_range";
        else if (chal && b->evo_ab != 1) res = (b->evo_ab == 2) ? "readback_mismatch" : "not_applied";
    }
    int kept = !strcmp(res, "kept");
    asb_lab_evo_out("win|%s|%d|%c|%d|%s|%ld|%.1f|%ld|%ld|%d|%d|%d|%d|%d|%.2f|%d|%ld|%s|%ld\n",
                    e->exp, b->evo_idx, b->evo_ph, b->arm, res, dur, kept ? (double)s.mw : 0.0, b->cc0, cc1,
                    b->soc0, in->soc, b->t0_dc, b->tmin_dc, b->tmax_dc, (double)s.traffic,
                    b->ticks > 0 ? b->ticks_busy * 100 / b->ticks : -1, g_lab_off_spell,
                    b->evo_ab == 1 ? "ok" : (b->evo_ab == 2 ? "mismatch" : "none"), in->wall);
    b->evo = 0;
    e->ab_pending = 0;
    if (stopped || !e->active) return;
    if (!strcmp(res, "readback_mismatch")) { asb_lab_evo_release(in, "readback_mismatch"); return; }
    if (!kept) {
        /* The same window runs again at the next block. A short one (the screen came back on)
         * is ordinary; an experiment whose windows keep failing to measure ends instead of
         * retrying until it expires. */
        if (strcmp(res, "short") && ++e->unusable > 2 * e->n) asb_lab_evo_release(in, "too_many_unusable_windows");
        return;
    }
    if (chal) {
        /* Early harm, owned here because nobody may be looking: a challenger window clearly
         * dearer than the champion window before it stops the plan (once 30 % dearer, or 15 %
         * dearer twice running). The Evaluator judges the rest afterwards. */
        if (e->have_a && e->last_a.mw > 0.0f && asb_lab_pairable(LAB_MEM_OFF, &s, &e->last_a)) {
            double d = ((double)s.mw - (double)e->last_a.mw) / (double)e->last_a.mw;
            if (d >= 2.0 * ASB_LAB_DEARER) { asb_lab_evo_release(in, "early_dearer"); return; }
            if (d >= ASB_LAB_DEARER) { if (++e->dearer_run >= 2) { asb_lab_evo_release(in, "early_dearer"); return; } }
            else e->dearer_run = 0;
        }
    } else {
        e->last_a = s; e->have_a = 1;
    }
    e->idx++;
    if (e->idx >= e->n) {
        asb_lab_evo_out("done|%s|%ld\n", e->exp, in->wall);
        asb_lab_evo_release(in, "plan_done");
    }
}

/* Reads the request: at a screen-off bus block's start, and when poked. */
static void asb_lab_evo_check(const asb_lab_in_t *in) {
    FILE *f = fopen(ASB_LAB_EVO_PIN, "re");
    if (!f) { if (g_lab_evo.active) asb_lab_evo_release(in, "pin_removed"); return; }
    char line[256] = {0};
    size_t n = fread(line, 1, sizeof(line) - 1, f);
    fclose(f);
    line[n] = 0;
    char *nl = strchr(line, '\n');
    if (nl) *nl = 0;
    char exp[20] = {0}, knob[16] = {0}, kind[8] = {0}, plan[ASB_EVO_PLAN_MAX + 2] = {0};
    int arm = -1, champ = -1, used = 0;
    long issued = 0, until = 0;
    int got = sscanf(line, "evo1|exp=%19[0-9a-f]|knob=%15[a-z_]|kind=%7[a-z]|plan=%25[ABab-]|arm=%d|champ=%d|issued=%ld|until=%ld%n",
                     exp, knob, kind, plan, &arm, &champ, &issued, &until, &used);
    /* Evolution plan E14: a run the Executor resumes after a reboot names its next window. */
    int idx0 = 0, used2 = 0;
    if (got == 8 && line[used] == '|' && sscanf(line + used, "|idx0=%d%n", &idx0, &used2) == 1 && used2 > 0) used += used2;
    if (got != 8 || line[used] != 0 || strlen(exp) < 8) {
        if (g_lab_evo.active) asb_lab_evo_release(in, "malformed_pin");
        asb_lab_evo_refuse(exp[0] ? exp : "-", "malformed_pin", in->wall);
        return;
    }
    if (g_lab_evo.active) {
        if (!strcmp(exp, g_lab_evo.exp)) {
            if (in->wall >= g_lab_evo.until) asb_lab_evo_release(in, "expired");
            else if (access(ASB_LAB_EVO_SAFE, F_OK) == 0) asb_lab_evo_release(in, "safe_mode");
            return;
        }
        asb_lab_evo_release(in, "superseded");
    }
    if (!strcmp(exp, g_lab_evo_done)) return;             /* finished or released: never again */
    asb_lab_knob_t *kn = &g_lab.k[LAB_MEM_OFF];
    size_t pl = strlen(plan);
    int run = !strcmp(kind, "run"), adopt = !strcmp(kind, "adopt");
    const char *why = NULL;
    if (strcmp(knob, "membus_off")) why = "knob_not_allowed";
    else if (!run && !adopt) why = "malformed_pin";
    else if (issued < g_lab_evo_t0) why = "stale_pin";
    else if (until <= issued || until - issued > ASB_EVO_TTL_MAX_S || in->wall >= until) why = "expired";
    else if (access(ASB_LAB_EVO_SAFE, F_OK) == 0) why = "safe_mode";
    else if (!in->enabled) why = "lab_off";
    /* V66 test31: a field A/A of the free champion writes nothing (every window is the champion
     * "bus free", pct 0), so it needs the lab's screen-off measurement but no bus write: it is
     * accepted once the probe is known, even with no usable voter. Anything with a B window, or
     * a capped champion, still needs a probed bus with an active voter. */
    else if (!in->mem_ok) why = "not_exposed";
    else if (g_mem_probe == 0) why = "probe_pending";
    else if ((g_mem_probe != 1 || asb_mem_active_voters() == 0) &&
             !(run && !strpbrk(plan, "Bb") && champ == 0 && arm == 0)) why = "not_exposed";
    else if (champ != (int)kn->champion) why = "champion_changed";
    else if (arm < 0 || arm >= asb_lab_narms(LAB_MEM_OFF)) why = "arm_out_of_range";
    else if (run) {
        int hasb = strpbrk(plan, "Bb") != NULL;
        if (pl < 2 || pl > ASB_EVO_PLAN_MAX || strchr(plan, '-')) why = "malformed_pin";
        else if (hasb && arm != champ + 1) why = "arm_not_next_step";
        else if (!hasb && arm != champ) why = "malformed_pin";
    } else if (strcmp(plan, "-") || (arm != champ + 1 && arm != champ - 1)) why = "malformed_pin";   /* adopt: one step up after a holdout, one step back for a rollback */
    if (why) { asb_lab_evo_refuse(exp, why, in->wall); return; }
    if (adopt) {
        /* The user confirmed a holdout-validated arm: it becomes this knob's champion, the way
         * a won trial does, and the lab's own re-checks (cost drift, age, a new ROM/kernel)
         * keep applying to it. */
        kn->champion = (uint8_t)arm;
        kn->challenger = (uint8_t)arm;
        asb_lab_trial_reset(kn);
        asb_lab_converge(kn, in->wall);
        kn->last_verdict = LAB_V_EVO_ADOPTED;
        asb_lab_drop_blocks(LAB_MEM_OFF);
        g_lab_dirty = 1; g_lab_saved_ts = 0;
        snprintf(g_lab_evo_done, sizeof(g_lab_evo_done), "%.19s", exp);
        asb_lab_evo_out("adopt|%s|%d|%d|%ld\n", exp, champ, arm, in->wall);
        return;
    }
    /* A new experiment starts its own account. */
    FILE *o = fopen(ASB_LAB_EVO_OUT, "we");
    if (o) fclose(o);
    g_lab_evo_lines = 0;
    memset(&g_lab_evo, 0, sizeof(g_lab_evo));
    snprintf(g_lab_evo.exp, sizeof(g_lab_evo.exp), "%.19s", exp);
    snprintf(g_lab_evo.plan, sizeof(g_lab_evo.plan), "%.24s", plan);
    g_lab_evo.arm = arm; g_lab_evo.champ = champ; g_lab_evo.n = (int)pl;
    g_lab_evo.issued = issued; g_lab_evo.until = until;
    if (idx0 > 0 && idx0 < (int)pl) g_lab_evo.idx = idx0;
    g_lab_evo.active = 1;
    /* A lab block of this knob under way was set up for the lab's own trial: it ends. */
    if (g_lab_off.active && !g_lab_off.evo) { g_lab_off.active = 0; asb_lab_short(LAB_MEM_OFF); }
    asb_lab_evo_out("acc|%s|%s|%d|%d|%ld|%ld|%ld|%u\n", exp, plan, arm, champ, issued, until, in->wall, g_lab.build);
}

/* After each bus write: the first write of a challenger window, and the first write after a
 * release, are read back from the owner's own voter state. */
static void asb_lab_evo_after_apply(int pct) {
    if (!g_lab_evo.ab_pending && !g_lab_evo_rp) return;
    int owned = 0, yielded = 0;
    for (int i = 0; i < g_mem_nv; i++) { if (g_mem_v[i].owned) owned++; if (g_mem_v[i].yielded) yielded++; }
    if (g_lab_evo.ab_pending && g_lab_off.active && g_lab_off.evo) {
        int want = g_lab_mem_off_arm[g_lab_evo.arm];
        if (pct == want && want != 0) {
            int ok = g_mem_cap_now == want && owned > 0 && yielded == 0;
            g_lab_off.evo_ab = ok ? 1 : 2;
            g_lab_evo.ab_pending = 0;
            g_lab_evo.chal_written = 1;
            asb_lab_evo_out("ab|%s|%d|%d|%d|%d|%d|%s\n", g_lab_evo.exp, g_lab_off.evo_idx, pct, g_mem_cap_now, owned, yielded,
                            ok ? "ok" : "mismatch");
        }
    }
    if (g_lab_evo_rp && (pct != g_lab_evo_rp_chal || !g_lab_evo_rp_written)) {
        int ok = g_mem_cap_now == pct && (pct != 0 || owned == 0);
        asb_lab_evo_out("rp|%s|%d|%d|%d|%d|%s\n", g_lab_evo_rp_exp, pct, g_mem_cap_now, owned, yielded, ok ? "ok" : "failed");
        g_lab_evo_rp = 0;
    }
}

/* "asb evo-status": the owner's state in one line, for the Executor's read-back. */
static void asb_lab_evo_status(char *buf, size_t len) {
    int owned = 0, yielded = 0;
    for (int i = 0; i < g_mem_nv; i++) { if (g_mem_v[i].owned) owned++; if (g_mem_v[i].yielded) yielded++; }
    const asb_lab_evo_t *e = &g_lab_evo;
    snprintf(buf, len, "evo|active=%d|exp=%s|idx=%d|n=%d|phase=%c|window=%d|arm=%d|champ=%d|off_pct=%d|cap_now=%d|owned=%d|yielded=%d|rp_pending=%d|t0=%ld|done=%s",
             e->active, e->active ? e->exp : "-", e->idx, e->n, (e->active && e->idx < e->n) ? e->plan[e->idx] : '-',
             (g_lab_off.active && g_lab_off.evo) ? 1 : 0, e->arm, e->champ, g_lab_mem_off_pct, g_mem_cap_now,
             owned, yielded, g_lab_evo_rp, g_lab_evo_t0, g_lab_evo_done[0] ? g_lab_evo_done : "-");
}

/* The governor stops: the experiment ends with it, and the caps go back with the rest. */
static void asb_lab_evo_shutdown(long wall) {
    if (!g_lab_evo.active) return;
    asb_lab_in_t in;
    memset(&in, 0, sizeof(in));
    in.wall = wall;
    in.now_ms = g_lab_off.active ? g_lab_off.last_ms : 0;
    asb_lab_evo_release(&in, "governor_stop");
}

/* ---- persistence --------------------------------------------------------------------- */
static void asb_lab_init(void) {
    memset(&g_lab, 0, sizeof(g_lab));
    g_lab.magic = ASB_LAB_MAGIC; g_lab.version = ASB_LAB_VERSION; g_lab.size = (uint32_t)sizeof(g_lab);
    g_lab.build = g_lab_build_id;
    for (int k = 0; k < LAB_N; k++) { g_lab.k[k].tried = 1; g_lab.k[k].mver = g_lab_mver[k]; }
}
/* A knob reopened because what measures it changed (U8; before V8, any ROM/kernel change).
 * E16: a decided knob is not tested from scratch. One whose best is the default stays decided
 * (there is nothing older to go back to); one whose best is another setting gets
 * ASB_LAB_QUICK_PAIRS pairs against the default and goes back to it only when those pairs say
 * plainly that the default is now cheaper. A trial under way starts its pairs again. The noise it
 * was measured against belongs to the old meter too, so the champion-against-itself pairs and
 * the drift reference start again. Returns 1 when the knob was reopened. */
static int asb_lab_mver_reopen(int k, uint8_t verdict) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    asb_labx_knob_t *x = &g_labx.k[k];
    x->aa_n = 0; x->aa_mean = x->aa_m2 = 0.0; x->aa_last.ts = 0;
    g_labx_dirty = 1;
    if (asb_lab_is_app(k) && !kn->key) return 0;
    if (kn->converged && kn->champion == 0) { kn->ref_mw = 0.0f; kn->drift_n = 0; return 0; }
    int reopened = 0;
    if (kn->converged || x->watch) {
        kn->converged = 0; kn->challenger = 0; kn->fails = 0;
        asb_lab_trial_reset(kn);
        x->stage = 0; x->await = 0; x->watch = 2; x->watch_ts = 0;
        kn->last_verdict = verdict; reopened = 1;
    } else if (kn->challenger != kn->champion) {
        asb_lab_trial_reset(kn);
        x->stage = 0; x->await = 0;
        kn->last_verdict = verdict; reopened = 1;
    } else return 0;
    kn->ref_mw = 0.0f; kn->ewma_mw = 0.0f; kn->drift_n = 0;
    return reopened;
}

/* Smart V8 (U8): what a new build reopens.
 * The measurement version of each knob decides (see g_lab_mver): a knob whose stored version
 * differs is reopened ("retest_measure_version"); one from an older store adopts the current
 * version once and keeps its evidence.
 * A new ROM or kernel (the hash the verdicts were made on, V66 dev14) no longer reopens anything:
 * a trial keeps its pairs and a decided knob its verdict. Only a half-pair from the old build is
 * dropped - a pair is never made across two builds - and the drift reference is kept, so a ROM
 * that made the best setting dearer still has the knob tested again by its cost ("retest_cost").
 * A store from before dev14 carries no build: it adopts this one. */
static void asb_lab_build_check(void) {
    g_lab_build_retests = 0; g_lab_mver_migrated = 0; g_lab_build_kept = 0;
    for (int k = 0; k < LAB_N; k++) {
        asb_lab_knob_t *kn = &g_lab.k[k];
        if (kn->mver == 0) { kn->mver = g_lab_mver[k]; g_lab_mver_migrated++; g_lab_dirty = 1; continue; }
        if (kn->mver != g_lab_mver[k]) {
            g_lab_build_retests += asb_lab_mver_reopen(k, LAB_V_MVER);
            kn->mver = g_lab_mver[k];
            g_lab_dirty = 1;
        }
    }
    if (!g_lab_build_id) return;
    if (!g_lab.build) { g_lab.build = g_lab_build_id; g_lab_dirty = 1; return; }
    if (g_lab.build == g_lab_build_id) return;
    if (g_lab_build_prev && g_lab.build == g_lab_build_prev) { g_lab.build = g_lab_build_id; g_lab_dirty = 1; return; }
    for (int k = 0; k < LAB_N; k++) {
        g_lab.k[k].last[0].ts = 0; g_lab.k[k].last[1].ts = 0;
        g_labx.k[k].aa_last.ts = 0;
    }
    g_lab_build_kept = 1;
    g_labx.build = g_lab_build_id; g_labx_dirty = 1;
    g_lab.build = g_lab_build_id;
    g_lab_dirty = 1;
}
static int asb_lab_load(void) {
    asb_lab_init();
    asb_labx_init(0);
    g_lab_loaded = 1;
    FILE *f = fopen(ASB_LAB_FILE, "rb");
    if (!f) return 1;
    asb_lab_store_t tmp;
    memset(&tmp, 0, sizeof(tmp));
    size_t n = fread(&tmp, 1, sizeof(tmp), f);
    fclose(f);
    /* E19: an older store holds fewer knobs (g_lab_old_n) and then the two totals; the knobs are
     * kept, the totals move after the new ones, and the new ones start fresh. */
    int grew = 0;
    for (int i = 0; i < LAB_OLD_SIZES && !grew; i++) {
        const int on = g_lab_old_n[i];
        const size_t old_sz = sizeof(tmp) - (size_t)(LAB_N - on) * sizeof(asb_lab_knob_t);
        if (n != old_sz || tmp.magic != ASB_LAB_MAGIC || tmp.size != old_sz) continue;
        uint32_t tail[2];
        memcpy(tail, (const char *)tmp.k + (size_t)on * sizeof(asb_lab_knob_t), sizeof(tail));
        for (int k = on; k < LAB_N; k++) { memset(&tmp.k[k], 0, sizeof(tmp.k[k])); tmp.k[k].tried = 1; tmp.k[k].mver = g_lab_mver[k]; }
        tmp.wins_total = tail[0]; tmp.reopen_total = tail[1];
        tmp.size = (uint32_t)sizeof(tmp);
        n = sizeof(tmp);
        grew = on;
        g_lab_dirty = 1;
    }
    if (n != sizeof(tmp) || tmp.magic != ASB_LAB_MAGIC || tmp.size != sizeof(tmp) ||
        (tmp.version != ASB_LAB_VERSION && tmp.version != 1))
        return 2;
    for (int k = 0; k < LAB_N; k++) {
        asb_lab_knob_t *kn = &tmp.k[k];
        int na = asb_lab_narms(k);
        if (kn->champion >= na || kn->challenger >= na) return 2;
        kn->pkg[sizeof(kn->pkg) - 1] = 0;
    }
    /* Version 1 counted screen-off bus blocks during which the radio was busy: that knob alone
     * starts again, the other knobs keep what they learned. */
    int migrated = (tmp.version == 1);
    if (migrated) {
        tmp.k[LAB_MEM_OFF] = g_lab.k[LAB_MEM_OFF];
        tmp.version = ASB_LAB_VERSION;
        g_lab_dirty = 1;
    }
    g_lab = tmp;
    /* The second store: kept only when it is the same layout and the same build as the first;
     * a trial that ran on without it (the pair count differs) is marked here and starts its pairs again at the next one. */
    asb_labx_init(g_lab.build);
    FILE *xf = fopen(ASB_LAB_X_FILE, "rb");
    if (xf) {
        static asb_labx_t xt;
        memset(&xt, 0, sizeof(xt));
        size_t xn = fread(&xt, 1, sizeof(xt), xf);
        fclose(xf);
        const size_t xold = sizeof(xt) - (size_t)(LAB_N - (grew ? grew : LAB_N)) * sizeof(asb_labx_knob_t);
        if (grew && xn == xold && xt.magic == ASB_LABX_MAGIC && xt.size == xold) {
            asb_labx_bg_t bg;
            memcpy(&bg, (const char *)xt.k + (size_t)grew * sizeof(asb_labx_knob_t), sizeof(bg));
            for (int k = grew; k < LAB_N; k++) memset(&xt.k[k], 0, sizeof(xt.k[k]));
            xt.bg = bg;
            xt.size = (uint32_t)sizeof(xt);
            xn = sizeof(xt);
            g_labx_dirty = 1;
        }
        if (xn == sizeof(xt) && xt.magic == ASB_LABX_MAGIC && xt.version == ASB_LABX_VERSION &&
            xt.size == sizeof(xt) && xt.build == g_lab.build) {
            for (int k = 0; k < LAB_N; k++) {
                asb_labx_knob_t *x = &xt.k[k];
                const asb_lab_knob_t *kn = &g_lab.k[k];
                if (x->nd != kn->pairs) x->nd = ASB_LABX_D + 1;
                if (kn->challenger == kn->champion) { x->stage = 0; x->await = 0; x->watch = 0; }
            }
            g_labx = xt;
        }
    }
    asb_lab_build_check();
    asb_lab_goal_read();
    return (migrated || grew) ? 3 : 0;
}
static int asb_lab_save(void) {
    char tmpn[256];
    snprintf(tmpn, sizeof(tmpn), "%s.tmp", ASB_LAB_FILE);
    FILE *f = fopen(tmpn, "wb");
    if (!f) return -1;
    size_t n = fwrite(&g_lab, 1, sizeof(g_lab), f);
    if (fclose(f) != 0 || n != sizeof(g_lab)) { unlink(tmpn); return -1; }
    if (rename(tmpn, ASB_LAB_FILE) != 0) { unlink(tmpn); return -1; }
    g_labx.build = g_lab.build;
    if (asb_labx_save() == 0) g_labx_dirty = 0;
    return 0;
}

/* E15: the answer to a trial waiting for a confirmation, from the Evolution check (autopilot)
 * or the user (confirm every change). Read when the governor is poked ("asb evo-check"). One
 * line per knob: gate1|knob=<name>|c=<setting>|decision=allow|deny|pending|why=<code>. An answer
 * for another setting than the one waiting is not this trial's. */
static void asb_lab_gate_read(long wall) {
    FILE *f = fopen(ASB_LAB_GATE_FILE, "r");
    if (!f) return;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        char kname[32], arm[24], dec[16];
        if (sscanf(line, "gate1|knob=%31[^|]|c=%23[^|]|decision=%15[^|\n]", kname, arm, dec) != 3) continue;
        for (int k = 0; k < LAB_N; k++) {
            asb_lab_knob_t *kn = &g_lab.k[k];
            asb_labx_knob_t *x = &g_labx.k[k];
            if (strcmp(kname, g_lab_names[k]) || !x->await || kn->challenger == kn->champion) continue;
            if (strcmp(arm, asb_lab_arm_name(k, kn->challenger))) continue;
            if (!strcmp(dec, "allow")) asb_lab_win(k, wall);
            else if (!strcmp(dec, "deny")) asb_lab_lose(k, LAB_V_DENIED, wall);
        }
    }
    fclose(f);
}
/* Safe mode: every setting the engine chose goes back to the default and stays decided there
 * until the next re-check; nothing is tested while it is on. */
static void asb_lab_safe_default(long wall) {
    for (int k = 0; k < LAB_N; k++) {
        asb_lab_knob_t *kn = &g_lab.k[k];
        asb_labx_knob_t *x = &g_labx.k[k];
        if (kn->champion == 0 && kn->challenger == 0) continue;
        if (asb_lab_is_app(k) && !kn->key) continue;
        kn->champion = 0;
        asb_lab_trial_reset(kn);
        x->stage = 0; x->await = 0; x->watch = 0;
        asb_lab_converge(kn, wall);
        kn->last_verdict = LAB_V_SAFE;
        g_lab_dirty = 1; g_lab_saved_ts = 0;
    }
}

static const char *asb_lab_state_name(int k, const asb_lab_in_t *in) {
    const asb_lab_knob_t *kn = &g_lab.k[k];
    if (asb_lab_is_app(k) && !kn->key) return "free";
    if (k == LAB_RADIO && in && !in->radio_ok && !in->radio_watch) return "off";
    if ((k == LAB_MEM_ON || asb_lab_is_off(k)) && (g_mem_probe == -1 || (in && !in->mem_ok))) return "off";
    if (k == LAB_FAIR && (!in || !in->fair_ok)) return "off";
    if (kn->converged) return "best";
    if (kn->challenger != kn->champion) return "testing";
    if (asb_labx_unmeasurable(k)) return "unmeasurable";
    return "watching";
}

static void asb_lab_summary_write(const asb_lab_in_t *in) {
    char tmpn[256];
    snprintf(tmpn, sizeof(tmpn), "%s.tmp", ASB_LAB_SUMMARY);
    FILE *f = fopen(tmpn, "w");
    if (!f) return;
    fprintf(f, "# Smart lab: one setting at a time, side by side with the best so far\n");
    fprintf(f, "# knob|name|state|best|trying|pairs|diff_pct_x10|press_x1000|jank_x10000|heat_dch|gain_pct_x10|wins|trials|reopen|blocks|now_mw|ref_mw|pkg|last|recheck_days\n");
    for (int k = 0; k < LAB_N; k++) {
        const asb_lab_knob_t *kn = &g_lab.k[k];
        unsigned n = kn->pairs;
        long rd = -1;
        if (kn->converged && in) {
            long left = (long)kn->conv_ts + ASB_LAB_RECHECK_S - in->wall;
            rd = left > 0 ? (left + 86399) / 86400 : 0;
        }
        fprintf(f, "knob|%s|%s|%s|%s|%u|%d|%d|%d|%d|%d|%u|%u|%u|%u|%.0f|%.0f|%s|%s|%ld\n",
                g_lab_names[k], asb_lab_state_name(k, in),
                asb_lab_arm_name(k, kn->champion),
                kn->challenger != kn->champion ? asb_lab_arm_name(k, kn->challenger) : "-",
                n, n ? (int)(kn->pr_mean * 1000.0) : 0,
                n ? (int)(kn->pr_press / (double)n * 1000.0) : 0,
                kn->jank_pairs ? (int)(kn->pr_jank / (double)kn->jank_pairs * 10000.0) : 0,
                n ? (int)(kn->pr_heat / (double)n) : 0,
                (int)(kn->gain * 1000.0f), kn->wins, kn->trials, kn->reopen, kn->blocks,
                (double)kn->ewma_mw, (double)kn->ref_mw, kn->pkg[0] ? kn->pkg : "-",
                g_lab_verdict_names[kn->last_verdict < LAB_V_N ? kn->last_verdict : 0], rd);
        /* The raw pair statistics behind the verdict (V66 test31), on a line of its own so the
         * 18/20-field knob readers are untouched: an evaluator outside the lab can recompute the
         * t test from the mean and variance instead of trusting the lab's own decision. The
         * per-pair means of ceiling, jank and warming, and the ROM/kernel hash the store is on. */
        fprintf(f, "kstat|%s|%u|%.6f|%.6f|%u|%.6f|%.6f|%.3f|%u\n",
                g_lab_names[k], n, n ? kn->pr_mean : 0.0,
                n > 1 ? kn->pr_m2 / (double)(n - 1) : 0.0, kn->jank_pairs,
                n ? kn->pr_press / (double)n : 0.0,
                kn->jank_pairs ? kn->pr_jank / (double)kn->jank_pairs : 0.0,
                n ? kn->pr_heat / (double)n : 0.0, g_lab.build);
        /* V67: how far ceiling, jank and warming are from zero in their own noise (t squared, as
         * asb_lab_verdict tests them), for the same outside evaluator: without it "warms faster"
         * was said on a mean of a few scattered pairs the lab itself was still weighing. */
        const asb_labx_knob_t *hx = &g_labx.k[k];
        fprintf(f, "kharm|%s|%u|%.2f|%.2f|%.2f\n", g_lab_names[k], n,
                asb_harm_t2(kn->pr_press, hx->sq_press, n), asb_harm_t2(kn->pr_jank, hx->sq_jank, kn->jank_pairs),
                asb_harm_t2(kn->pr_heat, hx->sq_heat, n));
    }
    fprintf(f, "mem|%s|voters=%d|active=%d|doms=%d|cap_now=%d|writes=%lu|restores=%lu|yields=%lu|fails=%lu\n",
            g_mem_probe == 1 ? g_mem_kind : (g_mem_probe == 0 ? "unprobed" : "none"), g_mem_nv,
            asb_mem_active_voters(), g_mem_ndom, g_mem_cap_now, g_mem_writes, g_mem_restores, g_mem_yields, g_mem_fails);
    /* V66 dev15: the voters themselves, so a log from another SoC shows which clients the
     * bus lab would cap (the dev14 audit asked how the name filter fares off the OP15). */
    for (int i = 0; i < g_mem_nv; i++) {
        const asb_mem_voter_t *m = &g_mem_v[i];
        const char *e = strrchr(m->path, '/'), *b = m->path;
        char nm[96];
        if (e && e > m->path) {
            for (b = e - 1; b > m->path && *b != '/'; b--) ;
            if (*b == '/') b++;
            snprintf(nm, sizeof(nm), "%.*s", (int)(e - b), b);
        } else {
            snprintf(nm, sizeof(nm), "%.95s", m->path);
        }
        for (char *c = nm; *c; c++) if (*c == '|' || *c == '\n') *c = '_';
        fprintf(f, "voter|%s|%s|%s\n", (m->dom >= 0 && m->dom < g_mem_ndom) ? g_mem_dom[m->dom].name : "-", nm,
                m->yielded ? "yielded" : (m->owned ? "capped" : "free"));
    }
    {
        char eb[384];
        asb_lab_evo_status(eb, sizeof(eb));
        fprintf(f, "%s\n", eb);
    }
    /* The Evolution plan's numbers per knob (a line of its own: knob/kstat stay as they are).
     * stage: trial (first run), holdout (the repeat), canary (beside the old setting), recheck
     * (after a ROM/kernel change), await_engine / await_user, idle. need: pairs this phone's own
     * noise needs to show 3 %, from aa_n champion-against-itself pairs (0 = not known yet). */
    fprintf(f, "# kx|name|stage|need|aa_n|aa_sd_x1000|median_x1000|favour_pct|nmax|tcrit_x100|unmeasurable|wait_s\n");
    for (int k = 0; k < LAB_N; k++) {
        const asb_lab_knob_t *kn = &g_lab.k[k];
        const asb_labx_knob_t *x = &g_labx.k[k];
        double fav = 0.0, med = (x->nd == kn->pairs && kn->pairs) ? asb_labx_median(x, &fav) : 0.0;
        double sd2 = x->aa_n > 1 ? x->aa_m2 / (double)(x->aa_n - 1) : 0.0, sd = 0.0;
        if (sd2 > 0.0) { sd = sd2; for (int i = 0; i < 40; i++) sd = 0.5 * (sd + sd2 / sd); }
        double tc = 0.0, tc2 = asb_lab_tcrit2(kn->pairs > 1 ? kn->pairs : 2);
        if (tc2 > 0.0) { tc = tc2; for (int i = 0; i < 40; i++) tc = 0.5 * (tc + tc2 / tc); }
        /* A knob the lab cannot steer ("off": no 5G watcher, no bus voter) tests nothing: 14.12 Bugs,
         * a radio trial left open with "5G only when needed" off read as an experiment for days. */
        const char *st = kn->challenger == kn->champion || !strcmp(asb_lab_state_name(k, in), "off") ? "idle" :
                         x->await == 1 ? "await_engine" : x->await == 2 ? "await_user" :
                         x->watch == 1 ? "canary" : x->watch == 2 ? "recheck" : x->stage ? "holdout" : "trial";
        long wait = (x->await && in) ? in->wall - (long)x->await_ts : -1;
        fprintf(f, "kx|%s|%s|%u|%u|%d|%d|%d|%u|%d|%d|%ld\n", g_lab_names[k], st, asb_labx_need(k), x->aa_n,
                (int)(sd * 1000.0), (int)(med * 1000.0), kn->pairs && x->nd == kn->pairs ? (int)(fav * 100.0) : -1,
                asb_lab_nmax(k), (int)(tc * 100.0), asb_labx_unmeasurable(k), wait);
    }
    /* E20: launch times per app slot and setting (medians in ms, -1 = fewer than the minimum). */
    for (int k = LAB_APP0; k < LAB_APP0 + LAB_APPS; k++) {
        int sl = k - LAB_APP0;
        fprintf(f, "klaunch|%s|%.0f|%u|%.0f|%u|%.0f|%u|seen=%lu|answers=%lu\n", g_lab_names[k],
                asb_lab_launch_med(k, 0), g_lab_launch_n[sl][0], asb_lab_launch_med(k, 1), g_lab_launch_n[sl][1],
                asb_lab_launch_med(k, 2), g_lab_launch_n[sl][2], g_lab_launch_seen, g_lab_launch_answers);
    }
    fprintf(f, "offw|begun=%lu|kept=%lu|short=%lu|climate=%lu|no_charge_counter=%lu|busy=%lu|traffic=%lu|out_of_range=%lu|bg_n=%.0f|bg_adjusted=%lu|evo=%lu\n",
            g_lab_off_why[OFFW_BEGUN], g_lab_off_why[OFFW_KEPT], g_lab_off_why[OFFW_SHORT], g_lab_off_why[OFFW_CLIMATE],
            g_lab_off_why[OFFW_CC], g_lab_off_why[OFFW_BUSY], g_lab_off_why[OFFW_TRAFFIC], g_lab_off_why[OFFW_RANGE],
            g_labx.bg.n, g_lab_bg_adjusted, g_lab_off_evo);
    fprintf(f, "offg|ticks=%lu|ok=%lu|charging=%lu|bus_off=%lu|records_busy=%lu|thermal=%lu|low_battery=%lu|settling=%lu|no_voter=%lu|held=%lu\n",
            g_lab_off_gate[OFFG_TICKS], g_lab_off_gate[OFFG_OK], g_lab_off_gate[OFFG_CHARGING], g_lab_off_gate[OFFG_MEM],
            g_lab_off_gate[OFFG_RECORDS], g_lab_off_gate[OFFG_THERMAL], g_lab_off_gate[OFFG_SOC], g_lab_off_gate[OFFG_SETTLE],
            g_lab_off_gate[OFFG_VOTER], g_lab_off_gate[OFFG_HELD]);
    fprintf(f, "pairx|temp_delta=%lu|charge_delta=%lu|other=%lu\n",
            g_lab_pair_rej_temp, g_lab_pair_rej_soc, g_lab_pair_rej_other);
    fprintf(f, "kmeter|kernel=%d|blocks=%lu|fallback=%lu|agree=%lu|disagree=%lu|sleep_share_pct=%.0f|sleep_ma=%.1f\n",
            g_lab_ke_blocks > 0 ? 1 : 0, g_lab_ke_blocks, g_lab_ke_fallback, g_lab_ke_agree, g_lab_ke_disagree,
            g_lab_ke_sleep_share >= 0 ? g_lab_ke_sleep_share * 100.0 : -1.0, g_lab_ke_sleep_ma);
    /* Smart V8 (U8): each knob's measurement version, and why knobs were reopened at the last load. */
    fprintf(f, "kver");
    for (int k = 0; k < LAB_N; k++) fprintf(f, "|%s=%u", g_lab_names[k], (unsigned)g_lab.k[k].mver);
    fprintf(f, "|reopened_measure_version=%d|migrated=%d|build_changed_kept=%d\n", g_lab_build_retests,
            g_lab_mver_migrated, g_lab_build_kept);
    fprintf(f, "kmode|holdouts=%lu|canary_back=%lu|recheck_back=%lu|autopilot=%d|confirm_each=%d|goal=%s\n",
            g_lab_holdouts, g_lab_canary_back, g_lab_quick_back, access(ASB_LAB_EVO_AUTO, F_OK) == 0,
            access(ASB_LAB_EVO_CONFIRM, F_OK) == 0, g_lab_goal == 2 ? "performance" : (g_lab_goal == 1 ? "balance" : "battery"));
    fprintf(f, "now|radio_arm=%d|lift_pct=%d|mem_on=%d|mem_off=%d|mem_music=%d|app_front=%d|on_block=%s|off_block=%s|glances=%d|kept=%lu|short=%lu|rejected=%lu|wins=%u|reopened=%u|radio_set_aside=%lu|early_stops=%lu|short_on=%lu|short_app=%lu|short_off=%lu|short_lift=%lu|pauses=%lu|resumes=%lu|followups=%lu\n",
            g_lab_radio_arm, g_lab_lift_pct, g_lab_mem_on_pct, g_lab_mem_off_pct, g_lab_mem_mus_pct, g_lab_app_front,
            g_lab_on.active ? g_lab_names[g_lab_on.knob] : "-", g_lab_off.active ? g_lab_names[g_lab_off.knob] : "-",
            g_lab_lift.active ? g_lab_lift.glances : 0, g_lab_blocks_kept, g_lab_blocks_short,
            g_lab_blocks_rejected, g_lab.wins_total, g_lab.reopen_total, g_lab_blocks_radio, g_lab_early_stops,
            g_lab_short_kind[0], g_lab_short_kind[1], g_lab_short_kind[2], g_lab_short_kind[3], g_lab_pauses, g_lab_resumes, g_lab_followups);
    fclose(f);
    rename(tmpn, ASB_LAB_SUMMARY);
}

static void asb_lab_radio_publish(void) {
    if (g_lab_radio_written == g_lab_radio_arm) return;
    if (g_lab_radio_arm) {
        FILE *f = fopen(ASB_LAB_RADIO_FILE, "w");
        if (!f) return;
        fputs("nr\n", f);
        fclose(f);
    } else {
        unlink(ASB_LAB_RADIO_FILE);
    }
    g_lab_radio_written = g_lab_radio_arm;
}

/* The balancer's setting for the kernel controls. A write there costs a process, so the governor
 * runs them only when g_lab_fair_changed says the file changed (and the screen is on: the pass that
 * every screen-on brings reads the file anyway). */
static int g_lab_fair_arm = 0, g_lab_fair_written = -1, g_lab_fair_changed = 0;
static void asb_lab_fair_publish(void) {
    if (g_lab_fair_written == g_lab_fair_arm) return;
    if (g_lab_fair_arm) {
        FILE *f = fopen(ASB_LAB_FAIR_FILE, "w");
        if (!f) return;
        fputs("500000\n", f);
        fclose(f);
    } else if (unlink(ASB_LAB_FAIR_FILE) != 0 && g_lab_fair_written < 0) {
        g_lab_fair_written = 0;         /* a start with nothing left behind: nothing changed */
        return;
    }
    g_lab_fair_written = g_lab_fair_arm;
    g_lab_fair_changed = 1;
}

static int asb_lab_value(int k, int arm, const asb_lab_in_t *in) {
    switch (k) {
    case LAB_FAIR:    return arm;
    case LAB_RADIO:   return arm;
    case LAB_LIFT:    return asb_lab_lift_value(arm, in->lift_cfg_pct);
    case LAB_MEM_ON:  return g_lab_mem_on_arm[arm];
    case LAB_MEM_OFF: return g_lab_mem_off_arm[arm];
    case LAB_MEM_MUS: return g_lab_mem_mus_arm[arm];
    default:          return g_lab_app_arm[arm];
    }
}
static int asb_lab_arm_in_force(int k) {
    /* A paused screen-on block is not measuring: its setting is not in force meanwhile,
     * except the radio's, which would otherwise switch networks for a minute and back, and the
     * task balancer's, which costs a process each way. */
    if (g_lab_on.active && g_lab_on.knob == k)
        return (g_lab_on.paused_at > 0 && k != LAB_RADIO && k != LAB_FAIR) ? g_lab.k[k].champion : g_lab_on.arm;
    if (g_lab_off.active && g_lab_off.knob == k) return g_lab_off.arm;
    if (k == LAB_LIFT && g_lab_lift.active) return g_lab_lift.arm;
    return g_lab.k[k].champion;
}

static int asb_lab_on_eligible(int k, const asb_lab_in_t *in, int app_slot) {
    int ok = in->screen_on && !in->charging && !in->thermal_cap && !in->veto && !in->lowbat && !in->noexp &&
             !in->heavy && !in->cooldown && in->soc >= 10 && in->unplug_age_s >= ASB_LAB_SETTLE_S;
    if (!ok) return 0;
    if (asb_lab_is_app(k)) return app_slot == k - LAB_APP0 && !in->smooth_testing;
    if (app_slot >= 0 || in->rec_on_busy) return 0;
    if (k == LAB_RADIO) return in->radio_ok && !in->radio_blind && in->on_mobile;
    if (k == LAB_MEM_ON) return in->mem_ok && g_mem_probe == 1 && asb_mem_active_voters() > 0;
    if (k == LAB_FAIR) return in->fair_ok && !in->hmbird;
    return 0;
}

/* V66 dev16: a knob's last kept block waits for the other arm, and the pair window is open. */
static int asb_lab_open_half(int k, long wall) {
    const asb_lab_knob_t *kn = &g_lab.k[k];
    if (kn->converged || kn->challenger == kn->champion) return 0;
    long open = (long)kn->last[1 - kn->alt].ts;
    return open > 0 && wall >= open && wall - open <= ASB_LAB_PAIR_DT_S;
}

/* V66 dev16: the screen-on knob that runs next when no lab app is in front.
 * The first unconverged knob in a fixed order (radio, then the bus) used to win every time.
 * On mobile data the radio knob is eligible nearly always, so the bus knob starved: an OP15
 * day ran the radio 5 blocks and the bus 1. Now the knob that ran last gets one follow-up
 * block when its half-pair waits for the other arm (the pair is made while conditions are
 * alike); otherwise the unconverged knob that started longest ago runs. Converged knobs are
 * re-checked least recently first, as before. */
static int asb_lab_pick_on(const int *c, int n, long wall) {
    int want = -1;
    if (!g_lab_on_follow)
        for (int i = 0; i < n; i++)
            if (c[i] == g_lab_on_last_k && asb_lab_open_half(c[i], wall)) return c[i];
    /* Smart V8 stage 5 (U11): among the knobs still open, the fleet's hint decides the order
     * first (won on this model or stack, won somewhere, no hint, won nowhere), then the one
     * started longest ago. Only the order: the knob still has to win here. */
    int plain = -1;
    for (int i = 0; i < n; i++) {
        if (g_lab.k[c[i]].converged) continue;
        if (plain < 0 || g_lab_on_started[c[i]] < g_lab_on_started[plain]) plain = c[i];
        int ri = asb_fleet_rank(g_lab_names[c[i]]), rw = want >= 0 ? asb_fleet_rank(g_lab_names[want]) : -9;
        if (want < 0 || ri > rw || (ri == rw && g_lab_on_started[c[i]] < g_lab_on_started[want])) want = c[i];
    }
    if (want >= 0) {
        if (want != plain) {
            if (asb_fleet_rank(g_lab_names[plain]) < 0) g_fleet_later++;   /* a knob that won nowhere waited */
            else g_fleet_first++;                                          /* a knob that won went first */
        }
        return want;
    }
    for (int i = 0; i < n; i++)
        if (want < 0 || g_lab.k[c[i]].last_ts < g_lab.k[want].last_ts) want = c[i];
    return want;
}

/* The load around the blocks changed (the full-day capture started or ended): a block that still
 * waits for its partner is not compared with one measured under the other load. Pairs already
 * made stay. */
static void asb_lab_unpair(void) {
    for (int k = 0; k < LAB_N; k++) {
        g_lab.k[k].last[0].ts = g_lab.k[k].last[1].ts = 0;
        g_labx.k[k].aa_last.ts = 0;
    }
    g_lab_evo.have_a = 0;
    g_lab_dirty = 1; g_labx_dirty = 1;
}

static void asb_lab_reset_outputs(void) {
    g_lab_radio_arm = 0; g_lab_lift_pct = 0; g_lab_mem_on_pct = 0; g_lab_mem_off_pct = 0; g_lab_mem_mus_pct = 0;
    g_lab_app_offset = 0; g_lab_app_front = 0; g_lab_fair_arm = 0;
}

/* Once per governor tick. */
static void asb_lab_tick(const asb_lab_in_t *in) {
    if (!g_lab_loaded) return;
    if (!g_lab_evo_t0) g_lab_evo_t0 = in->wall > 0 ? in->wall : 1;
    if (!in->screen_on && g_lab_prev_on != 0) g_lab_off_spell = in->wall;
    if (g_lab_evo_poke) { g_lab_evo_poke = 0; asb_lab_evo_check(in); asb_lab_gate_read(in->wall); asb_lab_goal_read(); }
    if (!g_lab_safe_seen && access(ASB_LAB_EVO_SAFE, F_OK) == 0) { g_lab_safe_seen = 1; asb_lab_safe_default(in->wall); }
    if (!in->enabled) {
        asb_lab_evo_release(in, "lab_off");
        g_lab_on.active = g_lab_off.active = g_lab_lift.active = 0;
        asb_lab_reset_outputs();
        asb_lab_radio_publish();
        asb_lab_fair_publish();
        g_lab_prev_on = -1;
        return;
    }
    /* The wake lift's two arms are shares of the lift the profile really gives, and a lean
     * Smart (L12) takes four fifths of both: 80/65 becomes 64/52. Pairs made under one rule
     * say nothing about the other, so the knob keeps the rule its evidence was taken under in
     * its spare byte (0 in every older store: the full share, which is what they all ran on)
     * and a change reopens it the way a changed meter does - a trial starts its pairs again,
     * a decided default stays decided. The block and the frame count in flight were taken
     * under the old rule and are dropped. */
    {
        asb_lab_knob_t *lk = &g_lab.k[LAB_LIFT];
        uint8_t lean = in->lift_lean ? 1 : 0;
        if (lk->pad1 != lean) {
            if (g_lab_lift.active) { g_lab_lift.active = 0; asb_lab_short(LAB_LIFT); }
            if (g_lab_pend_k == LAB_LIFT) g_lab_pend_k = -1;
            asb_lab_mver_reopen(LAB_LIFT, LAB_V_MVER);
            lk->pad1 = lean;
            g_lab_dirty = 1;
        }
    }
    asb_lab_frames_poll(in->wall);
    asb_lab_launch_poll(in->wall);
    /* V66 dev14: no screen-on block starts in the first ASB_LAB_GLANCE_S of a screen-on spell.
     * Those seconds may be a glance, and glances are what the wake-lift trial measures: a bus
     * cap or an app lean in force then would be counted as the lift's. A block started there
     * would also be cut short by the glance ending (it needs 120-240 s), so nothing is lost.
     * The governor starting with the screen already on is not a glance. */
    if (!in->screen_on) g_lab_on_since_ms = 0;
    else if (g_lab_prev_on == 0 || !g_lab_on_since_ms) g_lab_on_since_ms = (g_lab_prev_on == -1) ? 1 : in->now_ms;
    int glance_window = in->screen_on && g_lab_on_since_ms > 1 &&
                        in->now_ms - g_lab_on_since_ms < (long long)ASB_LAB_GLANCE_S * 1000;
    int app_slot = in->screen_on ? asb_lab_app_slot(in->app_hash) : -1;
    if (app_slot >= 0 && (!in->app_pkg || strcmp(in->app_pkg, g_lab.k[LAB_APP0 + app_slot].pkg) != 0)) app_slot = -1;

    /* V66 dev13: a screen-on block pauses instead of ending when its conditions lapse with
     * the screen still on - a switch to another app and back, a HEAVY spell, a veto - and
     * resumes when they return within ASB_LAB_PAUSE_MAX_S. The pause is not measured (energy,
     * time and the duration limits count running time only). A dev12 OP15 day kept 3 blocks
     * and cut 26 short over two long screen-on stretches: the blocks ended at every app switch
     * even though the user came straight back. A pause that runs out ends the block as before,
     * keeping it if it already ran long enough. */
    if (g_lab_on.active) {
        long dur = asb_lab_blk_active_s(&g_lab_on, in->now_ms);
        long max_s = asb_lab_is_app(g_lab_on.knob) ? ASB_LAB_APP_BLOCK_S : ASB_LAB_ON_BLOCK_S;
        int elig = asb_lab_on_eligible(g_lab_on.knob, in, app_slot);
        if (!in->screen_on || dur >= max_s) {
            asb_lab_blk_end(&g_lab_on, in);
        } else if (!elig) {
            int other_app = app_slot >= 0 && LAB_APP0 + app_slot != g_lab_on.knob &&
                            asb_lab_on_eligible(LAB_APP0 + app_slot, in, app_slot);
            if (other_app) asb_lab_blk_end(&g_lab_on, in);
            else if (!g_lab_on.paused_at) { g_lab_on.paused_at = in->now_ms > 0 ? in->now_ms : 1; g_lab_pauses++; }
            else if (in->now_ms - g_lab_on.paused_at >= ASB_LAB_PAUSE_MAX_S * 1000LL) asb_lab_blk_end(&g_lab_on, in);
        } else {
            if (g_lab_on.paused_at) {
                g_lab_on.pause_ms += in->now_ms - g_lab_on.paused_at;
                g_lab_on.paused_at = 0;
                g_lab_on.last_ms = in->now_ms;
                g_lab_resumes++;
            }
            asb_lab_blk_track(&g_lab_on, in);
        }
    }
    if (!g_lab_on.active && !glance_window) {
        int want = -1;
        if (app_slot >= 0 && asb_lab_on_eligible(LAB_APP0 + app_slot, in, app_slot)) want = LAB_APP0 + app_slot;
        else {
            int cands[3], nc = 0;
            if (asb_lab_on_eligible(LAB_RADIO, in, app_slot)) cands[nc++] = LAB_RADIO;
            if (asb_lab_on_eligible(LAB_MEM_ON, in, app_slot)) cands[nc++] = LAB_MEM_ON;
            if (asb_lab_on_eligible(LAB_FAIR, in, app_slot)) cands[nc++] = LAB_FAIR;
            want = asb_lab_pick_on(cands, nc, in->wall);
        }
        if (want >= 0) {
            g_lab_on_follow = (want == g_lab_on_last_k && asb_lab_open_half(want, in->wall)) ? 1 : 0;
            if (g_lab_on_follow) g_lab_followups++;
            g_lab_on_last_k = want;
            g_lab_on_started[want] = in->wall;
            asb_lab_blk_begin(&g_lab_on, want, in, asb_lab_is_app(want) ? g_lab.k[want].pkg : NULL);
            /* Compared at like brightness, as the radio and the bus are. Set here: the block code
             * above is the measurement, and a change there would drop every knob's evidence. */
            if (want == LAB_FAIR) g_lab_on.band = in->bright_band;
        }
    }

    /* A running field A/A of the free champion measures without a bus write (see the request
     * check), so its windows do not need an active voter. */
    int evo_aa_free = g_lab_evo.active && g_lab_evo.champ == 0 && g_lab_evo.arm == 0 && !strpbrk(g_lab_evo.plan, "Bb");
    int off_base = !in->screen_on && !in->charging && in->mem_ok && !in->noexp &&
                   !in->cooldown && !in->thermal_cap && in->soc >= 10 && in->unplug_age_s >= ASB_LAB_SETTLE_S &&
                   ((g_mem_probe == 1 && asb_mem_active_voters() > 0) || (g_mem_probe != 0 && evo_aa_free));
    /* Smart V8 (U6): whether the lab could use this screen-off stretch if the records gave it
     * up - the governor's window queue reads it on the next tick. */
    g_lab_off_wants = off_base;
    int off_ok = off_base && !in->rec_off_busy;
    /* Inside an experiment's own window the request is looked at every 5 minutes: removed,
     * expired or Safe mode ends the window at once (the champion applies from this tick). */
    if (g_lab_off.active && g_lab_off.evo && in->now_ms - g_lab_off.evo_chk_ms >= 300000LL) {
        g_lab_off.evo_chk_ms = in->now_ms;
        asb_lab_evo_check(in);
    }
    /* E19: with music playing the screen-off block is the music knob's; a block of the other
     * context ends when the music starts or stops (it is cut short, not counted). An Evolution
     * window stays a window of the idle knob. */
    int off_k = (in->music && !(g_lab_off.active && g_lab_off.evo)) ? LAB_MEM_MUS : LAB_MEM_OFF;
    if (g_lab_off.active && g_lab_off.knob != off_k) {
        g_lab_off.active = 0; asb_lab_short(g_lab_off.knob);
    }
    if (g_lab_off.active) {
        long dur = (long)((in->now_ms - g_lab_off.t0_ms) / 1000);
        long max_s = g_lab_off.knob == LAB_MEM_MUS ? ASB_LAB_MUS_BLOCK_S : ASB_LAB_OFF_BLOCK_S;
        if (!off_ok || dur >= max_s) asb_lab_blk_end(&g_lab_off, in);
        else asb_lab_blk_track(&g_lab_off, in);
    }
    if (!g_lab_off.active && off_ok) {
        if (off_k == LAB_MEM_OFF) asb_lab_evo_check(in);
        if (off_k == LAB_MEM_OFF || !g_lab_evo.active) asb_lab_blk_begin(&g_lab_off, off_k, in, NULL);
    }
    if (!in->screen_on) {
        /* F3: the screen-off ticks, and the first reason no screen-off block could run in them.
         * V67-test10: a tick in a no-experiment state (G6) counts as "held" - left out, a phone
         * held all day read "the screen has never been off for long" on the Evolution page. */
        g_lab_off_gate[OFFG_TICKS]++;
        int why = off_ok || g_lab_off.active ? OFFG_OK : in->charging ? OFFG_CHARGING : !in->mem_ok ? OFFG_MEM :
                  in->rec_off_busy ? OFFG_RECORDS : (in->cooldown || in->thermal_cap) ? OFFG_THERMAL :
                  in->soc < 10 ? OFFG_SOC : in->noexp ? OFFG_HELD : in->unplug_age_s < ASB_LAB_SETTLE_S ? OFFG_SETTLE : OFFG_VOTER;
        g_lab_off_gate[why]++;
    }

    if (g_lab_prev_on == 1 && !in->screen_on) asb_lab_lift_close(in);
    if (!g_lab_lift.active && !in->screen_on && !in->charging)
        asb_lab_blk_begin(&g_lab_lift, LAB_LIFT, in, "com.android.systemui");
    g_lab_prev_on = in->screen_on ? 1 : 0;

    g_lab_radio_arm = in->radio_ok ? asb_lab_arm_in_force(LAB_RADIO) : 0;
    /* The wake-lift trial is measured over glances only, so its setting is in force only where
     * a glance can still happen: with the screen off (the next wake may be one) and until the
     * spell has outlasted a glance. A lift block stays open from one screen-off until it has
     * its glances, hours on a phone that is rarely glanced at, and every touch, app switch and
     * lock press of the long spells in between ran at the challenger's lower share with
     * nothing measuring it. The other screen-on trials start only past the same mark, so they
     * all run under the champion's lift now. A glance is counted in whole seconds, hence the
     * one second of margin: no measured second changes its setting. */
    int lift_arm = asb_lab_arm_in_force(LAB_LIFT);
    if (in->screen_on && (g_lab_on_since_ms <= 1 ||
                          in->now_ms - g_lab_on_since_ms >= (long long)(ASB_LAB_GLANCE_S + 1) * 1000))
        lift_arm = g_lab.k[LAB_LIFT].champion;
    g_lab_lift_pct = asb_lab_value(LAB_LIFT, lift_arm, in);
    g_lab_mem_on_pct = in->mem_ok ? asb_lab_value(LAB_MEM_ON, asb_lab_arm_in_force(LAB_MEM_ON), in) : 0;
    g_lab_mem_off_pct = in->mem_ok ? asb_lab_value(LAB_MEM_OFF, asb_lab_arm_in_force(LAB_MEM_OFF), in) : 0;
    g_lab_mem_mus_pct = in->mem_ok ? asb_lab_value(LAB_MEM_MUS, asb_lab_arm_in_force(LAB_MEM_MUS), in) : 0;
    g_lab_app_front = (app_slot >= 0);
    g_lab_app_offset = g_lab_app_front ?
        in->app_base_x1000 + asb_lab_value(LAB_APP0 + app_slot, asb_lab_arm_in_force(LAB_APP0 + app_slot), in) : 0;
    asb_lab_radio_publish();
    g_lab_fair_arm = in->fair_ok ? asb_lab_arm_in_force(LAB_FAIR) : 0;
    asb_lab_fair_publish();

    if (g_labx_dirty && !g_lab_dirty) g_lab_dirty = 1;
    if (g_lab_dirty && (g_lab_saved_ts == 0 || in->wall - g_lab_saved_ts >= ASB_LAB_SAVE_EVERY_S || in->wall < g_lab_saved_ts)) {
        if (asb_lab_save() == 0) { g_lab_dirty = 0; g_lab_saved_ts = in->wall; }
        asb_lab_summary_write(in);
        g_lab_sum_ts = in->wall;
        g_mem_probe_unpublished = 0;
    } else if (g_mem_probe_unpublished) {
        asb_lab_summary_write(in);              /* the bus probe's result, once, not on a timer */
        g_lab_sum_ts = in->wall;
        g_mem_probe_unpublished = 0;
    } else if (g_lab_sum_ts == 0 || in->wall - g_lab_sum_ts >= ASB_LAB_SAVE_EVERY_S || in->wall < g_lab_sum_ts) {
        /* V67-test14: the summary also says what did NOT happen - the ticks no block could start
         * on and why, the blocks lost. It was written only when the lab's own data changed, so a
         * phone whose experiments were all held kept the file of the first minute after boot:
         * the page read "the screen has never been off for long" after a day (57 of 81 field
         * reports, 13 of them 5-29 h up) and the Evolution check called the evidence stale.
         * Nothing is stored here, only the text file is rewritten. */
        asb_lab_summary_write(in);
        g_lab_sum_ts = in->wall;
    }
}
