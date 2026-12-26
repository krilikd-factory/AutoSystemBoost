#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <math.h>

/* Foreground app has a history of running this device hot.
 *
 * Written by the smart layer each tick, read by the FSM's thermal path. It lives here
 * because asb_config.h is the one header both of them already include - asb_fsm.h is
 * pulled in before asb_smart.h, so the FSM cannot call the scorer directly, and the unit
 * tests compile asb_smart.h with no FSM at all. Zero when the learner has no opinion, so
 * an unknown app and a freshly installed module both behave exactly as before.
 */
static int g_asb_appheat_hot __attribute__((unused)) = 0;   /* unused in test builds without the FSM */


typedef struct {
    int   heavy_gpu_enter;
    float heavy_load_enter;
    float moderate_load_enter;
    int   gpu_idle_trim_pct;    /* trim GPU ceiling by this % in light non-video states (0=off) */
    int   device_bounds_override; /* 1 = apply per-device synthesised bounds from device_bounds.env (0=off, compiled defaults) */
    int   gpu_idle_trim_floor;  /* never trim GPU ceiling below this % (0=default 55) */
    int   gpu_video_busy_min;   /* GPU busy%% that counts as media-heavy/video (0=default 40) */
    /* GPU ceiling (% of max) while video playback is detected. 0 = leave alone.
     * Playback was the highest-drain phase in field captures - higher than gaming - and
     * was the one high-GPU case with no ceiling of its own. */
    int   gpu_video_max_pct;
    /* Opt-in Smart-only guard for a known non-game app that is classified as
     * game-like by sustained CPU+GPU work. It only narrows a GPU ceiling. */
    int   smart_media_guard;
    int   gaming_gpu_enter;
    int   gaming_confirm_ticks;
    int   sustained_gpu_min;
    float sustained_load_min;
    int   sustained_temp_enter;
    /*
     * The value the CONFIG asked for, kept separate from the live one.
     * self_tune raises sustained_temp_enter by 2 (up to 68) whenever a session hits SUSTAINED
     * quickly - sensible when nobody has an opinion, but it silently walks over a user who
     * deliberately chose a LOWER throttle point in the WebUI: they ask to throttle at 50 and
     * the module pushes it back to 52, 54, ...
     */
    int   sustained_temp_enter_user;   /* normalized ceiling consumed by self-tuning */
    int   sustained_temp_ceiling;      /* raw configured ceiling; independent of line order */
    int   sustained_temp_user_override;/* 1 = slider beats the per-profile presets */
    int   sustained_temp_stock;        /* 1 = mode "stock": the point caps every preset */
    int   sustained_temp_exit;
    float sustained_level;
    /* Set when governor.conf actually contained sustained_level.
     *
     * highload_mode is a preset: it exists to move several related knobs together for
     * someone who has not tuned them. But it overwrote sustained_level unconditionally,
     * so a user who typed 0.62 got 0.78 or 0.85 - in SUSTAINED, the cooling state, the
     * controller then allowed more than the config promised and more than the user asked
     * for. An explicit value must outrank a preset; that is what makes it explicit. */
    int   sustained_level_user_set;
    int   perf_sustained_temp_enter;
    int   perf_sustained_temp_exit;
    float perf_sustained_level;
    int   perf_hot_guard_temp;
    int   perf_hot_guard_ticks;
    int   perf_skin_hot_thresh;
    /* balanced-specific thermal ceiling (softer than perf) */
    int   balanced_sustained_temp_enter;
    int   balanced_sustained_temp_exit;
    int   heavy_gpu_exit;
    int   gaming_gpu_exit;
    int   sustained_gpu_exit;
    int   heavy_min_dwell_s;
    int   sustained_min_dwell_s;
    int   gaming_min_dwell_s;
    int   reassert_heavy_s;
    int   reassert_gaming_s;
    int   msm_perf_boost_only;
    int   thermal_overlay_pct;
    int   thermal_throttle_temp;
    int   thermal_skin_gate;       /* 1=base throttle/veto on skin(shell) temp when present */
    int   thermal_skin_c;          /* skin temp (C) that engages the comfort throttle/veto */
    int   thermal_junction_hard_c; /* junction hard-limit (C) that always throttles (silicon guard) */
    /* Adaptive thermal budget: act before hard throttle when available thermal
     * headroom is shrinking. It only trims ceilings; vendor Thermal HAL keeps
     * precedence and hard guards remain non-optional. */
    int   thermal_budget_enable;
    int   thermal_budget_light_headroom_pct;
    int   thermal_budget_moderate_headroom_pct;
    int   thermal_budget_severe_headroom_pct;
    int   thermal_budget_light_trim_pct;
    int   thermal_budget_moderate_trim_pct;
    int   thermal_budget_severe_trim_pct;
    int   thermal_budget_dwell_s;
    /* How many vendor clamps in the slow window before ASB stops fighting for the cap.
       Hardcoded at 20 until now; a ROM where the vendor owns 77% of clamps needs a lower
       number, and one that rarely clamps needs a higher one. */
    int   vendor_passive_clamps;
    /* Shadow mode calculates/logs policy but never mutates hardware nodes. */
    int   shadow_mode;
    int   gaming_cpu_max_ceiling_khz; /* cap declared scaling_max in GAMING (vendor clamps anyway); 0=off */
    int   camera_hold_enable;      /* 1=hold interactive caps while the camera streams */
    int   camera_busy_pct;         /* camera HAL CPU%% of one core that counts as streaming */
    int   camera_hold_grace_s;   /* keep the hold this long after the pipeline goes quiet */
    /* Longest a camera stream may FORCE the heavy state. 0 = unbounded (old behaviour).
     * A burst is seconds and 4K60 is minutes; a video call is tens of minutes and was
     * pinning interactive caps for all of it. */
    int   camera_hold_max_s;
    /* Percentage of the profile's own ceilings the governor may use, 60..100.
     * The shell path honours this when it writes the uclamp tiers; without it here the
     * governor recomputed caps from the profile bounds every tick and put the full value
     * straight back - so on Smart, where caps ARE recomputed every tick, the setting did
     * nothing at all. Reported as: set to 75, no change in heat. */
    int   perf_ceiling_pct;
    int   gaming_gap_thresh;
    int   gaming_gap_ticks;
    int   gaming_retry_cooldown_s;
    int   gaming_retry_temp_max;
    int   sustained_reentry_cooldown_s;
    int   highload_mode;
    int   auto_degrade_gap_thresh;
    int   auto_degrade_sus_ratio;
    int   auto_degrade_thermal_pct;

    int   bat_fast_idle_s;
    int   bat_light_idle_gpu;
    int   bat_suppress_gaming;
    float bat_heavy_load_enter;
    float bat_moderate_load_enter;
    int   log_level;

    /*
     * thermal_pwrlevel monitoring rate control.
     */
    int   thermal_pwrlevel_div_idle;
    int   thermal_pwrlevel_audit_log_s;

    /* configurable thresholds (previously hardcoded) */
    int   env_iq_quiet;            /* idle quality threshold for quiet env */
    int   env_iq_hostile;          /* idle quality threshold for hostile env */
    float env_wph_noisy;           /* wakes/hour threshold for noisy env */
    float env_wph_hostile;         /* wakes/hour threshold for hostile env */
    int   quiet_entry_ticks;       /* ticks of DEEP_IDLE before quiet mode */
    int   quiet_fast_ticks;        /* ticks with clean-night reward */
    int   quiet_tick_s;            /* tick interval in ultra-quiet mode */
    int   quiet_exit_grace;        /* consecutive noise ticks to exit quiet */
    int   bat_comfort_temp;        /* CPU temp to cap HEAVY in battery */
    int   clamp_economy_after_s;   /* seconds of clamp before economy kicks in */
    int   clamp_thermal_every_n;   /* thermal read frequency under clamp */
    int   action_waste_threshold;  /* waste level that doubles intervals */
    int   virtual_ceiling_alpha;   /* EMA weight for virtual ceiling (0-100, /8) */

    /* balanced-specific thresholds */
    float balanced_heavy_load_enter;    /* load threshold for HEAVY in balanced */
    float balanced_moderate_load_enter; /* load threshold for MODERATE in balanced */
    int   balanced_warmup_grace_s;      /* seconds to suppress sustained after start */
    int   balanced_warmup_bypass_temp;  /* bypass grace if temp already above this */
    int   balanced_warmup_bypass_headroom; /* bypass grace if headroom below this */
    int   thermal_stale_after_s;        /* seconds before temp is considered stale */
    int   soft_clamp_headroom_pct;      /* advisory headroom threshold */
    int   hard_clamp_headroom_pct;      /* actionable headroom threshold */

    /*
     * low-battery auto-switch.
     */
    int   auto_battery_enable;     /* 1=enable feature, 0=disable */
    int   auto_battery_low_pct;    /* trigger threshold (default 20) */
    int   auto_battery_high_pct;   /* restore threshold (default 30) */
    int   auto_battery_min_gap_s;  /* min seconds between auto-switches (default 300) */

    /*
     * night-window quiet_night acceleration.
     */
    int   night_quiet_enable;      /* 1=enable feature, 0=disable */
    int   night_quiet_hour_start;  /* hour 0-23 when night-fast starts (default 23) */
    int   night_quiet_hour_end;    /* hour 0-23 when night-fast ends (default 6) */

    /*
     * V50: per-user night window learning.
     * When night_quiet_auto=1 the governor observes when the screen goes off for the night and
     * when the first sustained morning screen-on happens, EWMA-learns both as minutes-of-day
     * with circular wrap, and (after night_quiet_auto_min_samples nights) replaces the static
     * hour_start/hour_end pair with the learned window.
     */
    int   night_quiet_auto;             /* 1=learn window per user (default 1) */
    /* Deep radio idling inside the learned sleep window. Separate from night_quiet so a
     * user can keep the governor's night behaviour without the modem timing change - the
     * two answer different questions and one of them can delay a poll-based app. */
    int   night_modem_idle;
    int   night_quiet_auto_min_samples; /* nights required before learned window is used (default 3) */

    /*
     * V50: charge-aware layer.
     * While charging, Smart Mode may lean toward performance (screen on, battery cool) and
     * must lean away from it the moment battery temperature says the charger is already
     * heating the pack.
     */
    int   charge_aware_enable;       /* 1=enable feature (default 1) */
    int   cool_gaming;               /* 1=earlier/stronger thermal lean in games, default 1 */
    int   heavy_prime_escape;        /* 1=Smart may lift a pinned prime to the Balanced HEAVY rail, briefly */
    int   prime_escape_burst_s;      /* how long one lift may last (s) */
    int   prime_escape_rest_s;       /* pause after a lift before the next one (s) */
    int   main_capacity_parity;      /* 1=Smart keeps the main ceiling level with the prime (fix130) */
    int   unlock_lift_s;             /* Smart: seconds the ceilings stay lifted after a wake (fix150), 0=off */
    int   unlock_lift_pct;           /* ... lifted to this share of each cluster's hardware max, 50-100 */
    int   battery_jank_guard;        /* Battery-only, log-capture-gated temporary ceiling insurance */
    int   battery_hold_learn;        /* fix271: Battery scroll hold kept or released per app from its own frames */
    int   smart_night_awake;         /* 1=Smart night slots with the screen on lean no harder than the evening (fix150) */
    int   smart_records;             /* 1=Smart measures drain per situation and keeps the best setting found (fix184) */
    int   smart_records_explore;     /* 1=... and keeps trying a neighbouring setting until none beats it */
    int   smart_records_balanced;    /* 1=Balanced applies the screen-off setting Smart won, without measuring (V66) */
    int   smart_energy;              /* 1=cost per app and per kind of use, and the charging habit for the budget (V66) */
    int   profile_class_auto;        /* 1=Performance holds light apps at 80 %, Battery lifts games to 70 % (V66) */
    int   smart_lab;                 /* 1=Smart tries more settings side by side: radio, wake lift, three apps (V66 dev8) */
    int   smart_lab_mem;             /* 1=the lab may cap the CPU's memory-bus votes (V66 dev8) */
    int   smart_frame_boost;         /* Smart V8 (R3/A9): uclamp.min for the UI + RenderThread during a lift, 0..1024, 0 = off */
    int   smart_gpu_floor;           /* Smart V8 (R4): a GPU floor per app where the jank diagnosis says "render", 0 = off */
    int   smart_recipe_transfer;     /* Smart V8 (R11): Battery/Balanced take the confirmed glance and lift recipes, 0 = off */
    int   smart_memory;              /* Smart V8 (R7, T2-T5): memory levers, 0 off, 1 report (default), 2 = yes to the ask */
    int   smart_background;          /* Smart V8 (T9/T11): background windows and restart loops, 0 off, 1 report, 2 = yes */
    char  smart_ws_pins[240];        /* Smart V8 (T2): apps pinned into the working set, ':'-separated, "none" */
    /* Smart V8 stage 4: authority per lever class, 0 off, 1 report, 2 ask, 3 autopilot. A new class
     * reports for its first 14 days whatever the level (runtime/asb_smart_authority.sh keeps the count). */
    int   smart_refresh;             /* R1: refresh ceiling per app and kind of use (default 3, autopilot) */
    int   smart_bg_apps;             /* R5: restricting background apps (default 3, autopilot) */
    int   smart_doze;                /* R6: Doze by the learned night (default 3, autopilot) */
    int   smart_radio;               /* R8: Wi-Fi and radio by situation (report only in this stage: 0..1) */
    int   smart_charge_wake;         /* R9: charge to the learned wake time (default 3, autopilot) */
    int   smart_quiet_night;         /* A4: the quiet night recipe (default 3, autopilot) */
    int   smart_daily_changes;       /* G4: automatic changes per 24 h (default 2, 0..10) */
    int   smart_trust;               /* full trust: read by the shell desk only (default 1) */
    int   smart_microwake;           /* 1=Smart learns short night wakes and keeps the night radio mode through them */
    int   smart_smooth;              /* 1=Smart reads per-app janky frames and tests more headroom where they pile up */
    int   smart_cold_guard;          /* 1=Smart leans to lower peaks with a cold pack (<5 C) under 40 % */
    int   charge_assist_alpha_max;   /* alpha_battery ceiling while assisting, x1000 (default 450) */
    int   charge_temp_warn_dC;       /* batt temp where assist is dropped (default 390 = 39.0C) */
    int   charge_temp_hot_dC;        /* batt temp where cool-charge guard engages (default 415 = 41.5C) */

    /* Smart Mode — additive adaptive layer on top of the profile envelopes.
     * Master on/off lives in /data/adb/asb/smart_mode_enabled (file flag);
     * this field is the runtime mirror of that flag. */
    int   smart_mode_enabled;
    int   smart_conf_low;             /* low threshold x1000, default 350 */
    int   smart_conf_high;            /* high threshold x1000, default 650 */
    int   smart_eff_obs_full;         /* full-confidence eff_obs x100, default 2000 */
    int   smart_pkg_plaintext;        /* 0=hash, 1=plaintext (default 0; debug build forces 1) */
    int   smart_night_start_hour;     /* night override start hour, default 0 */
    int   smart_night_end_hour;       /* night override end hour, default 6 */
    int   smart_interactive_max;      /* bias clamp max x1000, default 150 */
    int   smart_idle_bias_min;        /* bias clamp min x1000, default -200 */
    int   smart_idle_bias_max;        /* bias clamp max x1000, default 200 */
    int   smart_sleep_bias_max;       /* bias clamp max x1000, default 1000 */
    int   smart_net_conservative_max; /* bias clamp max x1000, default 1000 */
    int   smart_battery_bias;         /* the battery lean the goal slider gives, x1000 (derived from smart_goal) */
    /* Smart V8 stage 5 (U9): one goal slider "responsiveness <-> autonomy", -100..100, 0 neutral. It
     * replaces the manual smart_battery_bias: its autonomy half gives the same lean (100 = 600), and
     * the whole range sets the exchange rate between power, smoothness, heat, launch time and warm
     * returns in the lab's new verdicts (src/asb_goal.h). A config that still has the old key is read:
     * smart_battery_bias=600 is the autonomy end, 0 is neutral (rounded to whole points). */
    int   smart_goal;
    int   goal_key_seen;              /* smart_goal was in the file (internal) */
    int   legacy_bias;                /* the old smart_battery_bias, -1 not in the file (internal) */
    int   smart_proof;                /* U10: every 20th session on the default recipes, 1 = on (default) */
    int   smart_unusual;              /* U12: the unusual-day class, 0 off, 1 report, 2 ask, 3 autopilot */
    int   smart_morning;              /* A10: the morning-prep class, 0 off, 1 report, 2 ask, 3 autopilot */
    char  smart_last_until[8];        /* A3: the user's goal "last until HH:MM", "off" */
    /* Smart V8 stage 6: lever classes of the authority desk, 0 off, 1 report, 2 ask, 3 autopilot */
    int   smart_thermal_point;        /* A6/R10: the sustainable point per game (3: report 14 days, then autopilot) */
    int   smart_zram_recomp;          /* T6: night zram recompression, KRILIKD only (3) */
    int   smart_cached_procs;         /* T7: cached processes by RAM size (3) */
    int   smart_warm_start;           /* T10: warm start by the next-app prediction (3) */
    int   smart_quiet_charge;         /* B6 by Smart: lower charge current in the learned night (3) */
    int   last_until_min;             /* ... in minutes of the day, -1 off (internal) */
    int   smart_debug_log;            /* extra logging for alpha, default 0 */
    /* Zygisk lifecycle events may only ask this governor to re-evaluate its current
     * profile. They never select a cap, bypass a thermal gate or manage LSPosed. */
    int   zygisk_enabled;             /* observer master switch, default 0 */
    int   zygisk_hints;               /* bounded start/exit refresh requests, default 0 */
    int   zygisk_launch;              /* fix272: a new top-app process covers its launch, default 0 */
    int   zygisk_ledger;              /* fix272: per-package process-start ledger, default 0 */
} asb_runtime_config_t;

/*
 * Skin-anchored thermal decision.
 */
static inline int asb_therm_skin_engage(const asb_runtime_config_t *cfg,
                                        int junction_c, int skin_c) {
    if (!cfg || !cfg->thermal_skin_gate || skin_c <= 20 || skin_c >= 70) return -1;
    return (skin_c >= cfg->thermal_skin_c ||
            junction_c >= cfg->thermal_junction_hard_c) ? 1 : 0;
}

/* The skin temperature at which ASB's own skin cuts start, per profile (test38).
 *
 * thermal_skin_c (47) engaged the same comfort throttle in every profile, Performance
 * included: SUSTAINED plus the 18 % thermal overlay as soon as the back of the phone reached
 * 47 C - a level any benchmark reaches in minutes, and the reason Snapdragon 8 Elite field
 * runs scored the same in Performance as in Balanced and Battery. Performance starts at the
 * line the budget already calls severe (thermal_skin_c + 3); every other profile keeps
 * thermal_skin_c exactly. The junction guard (thermal_junction_hard_c) and the vendor thermal
 * engine are not affected. Index 2 is PROFILE_PERFORMANCE (asb_fsm.h). */
#define ASB_PERF_SKIN_MARGIN_C 3
static inline int asb_config_profile_skin_line_c(const asb_runtime_config_t *cfg, int profile_idx) {
    if (!cfg) return 0;
    return cfg->thermal_skin_c + (profile_idx == 2 ? ASB_PERF_SKIN_MARGIN_C : 0);
}

static inline void asb_config_defaults(asb_runtime_config_t *c) {
    memset(c, 0, sizeof(*c));
    c->heavy_gpu_enter     = 35;
    /*
     * HEAVY/MODERATE load thresholds raised for Snapdragon 8 Elite Gen 5.
     */
    c->heavy_load_enter    = 20.0f;
    c->moderate_load_enter = 14.0f;
    c->gpu_idle_trim_pct = 8;
    c->device_bounds_override = 0;
    c->gpu_idle_trim_floor = 55;
    c->gpu_video_busy_min = 40;
    c->gpu_video_max_pct   = 70;
    c->smart_media_guard   = 0;  /* explicit opt-in; legacy behaviour stays unchanged */
    c->gaming_gpu_enter    = 65;
    c->gaming_confirm_ticks = 6;
    c->sustained_gpu_min   = 45;
    c->sustained_load_min  = 4.0f;
    c->sustained_temp_enter= 65;
    c->sustained_temp_enter_user = 65;
    c->sustained_temp_ceiling = 65;
    c->sustained_temp_user_override = 0;
    c->sustained_temp_stock = 0;
    c->sustained_temp_exit = 55;
    c->perf_sustained_temp_enter = 0;
    c->perf_sustained_temp_exit  = 0;
    c->perf_sustained_level      = 0.0f;
    c->perf_hot_guard_temp       = 0;
    c->perf_hot_guard_ticks      = 0;
    c->perf_skin_hot_thresh      = 0;
    c->balanced_sustained_temp_enter = 0;  /* 0 = use global sustained_temp_enter */
    c->balanced_sustained_temp_exit  = 0;  /* 0 = use global sustained_temp_exit */
    c->heavy_gpu_exit      = 25;
    c->gaming_gpu_exit     = 55;
    c->sustained_gpu_exit  = 35;
    c->heavy_min_dwell_s   = 8;
    c->sustained_min_dwell_s = 24;
    c->gaming_min_dwell_s  = 25;
    c->reassert_heavy_s    = 12;
    c->reassert_gaming_s   = 6;
    c->msm_perf_boost_only = 1;
    c->thermal_overlay_pct   = 20;
    c->thermal_throttle_temp = 60;
    c->thermal_skin_gate = 1;
    c->thermal_skin_c = 47;
    c->thermal_junction_hard_c = 95;
    c->thermal_budget_enable = 1;
    c->thermal_budget_light_headroom_pct = 70;
    c->thermal_budget_moderate_headroom_pct = 45;
    c->thermal_budget_severe_headroom_pct = 25;
    c->thermal_budget_light_trim_pct = 8;
    c->thermal_budget_moderate_trim_pct = 18;
    c->thermal_budget_severe_trim_pct = 32;
    c->thermal_budget_dwell_s = 30;
    c->vendor_passive_clamps = 20;
    c->shadow_mode = 0;
    c->gaming_cpu_max_ceiling_khz = 2400000;
    c->camera_hold_enable   = 1;
    c->camera_busy_pct      = 15;
    c->camera_hold_grace_s  = 20;
    c->camera_hold_max_s   = 180;
    c->perf_ceiling_pct    = 100;
    /*
     * Below HEAVY (0.72), not above it.
     * The device sat there for 24% of all screen-on time and the vendor thermal HAL never
     * clamped once, so nothing external was correcting it.
     */
    c->sustained_level       = 0.62f;
    c->sustained_level_user_set = 0;
    c->gaming_gap_thresh        = 1500000;
    c->gaming_gap_ticks         = 4;
    c->gaming_retry_cooldown_s  = 20;
    c->gaming_retry_temp_max    = 50;
    c->sustained_reentry_cooldown_s = 20;
    c->highload_mode = 0;
    c->auto_degrade_gap_thresh  = 800000;
    c->auto_degrade_sus_ratio   = 2;
    c->auto_degrade_thermal_pct = 45;

    c->bat_fast_idle_s     = 12;
    c->bat_light_idle_gpu  = 10;
    c->bat_suppress_gaming = 1;
    /* same recalibration for battery profile */
    c->bat_heavy_load_enter = 20.0f;     /* was 15 */
    c->bat_moderate_load_enter = 14.0f;  /* was 10 */
    c->log_level = 0;

    /* thermal_pwrlevel monitoring */
    c->thermal_pwrlevel_div_idle      = 3;     /* every 3rd tick in LIGHT_IDLE/MODERATE */
    c->thermal_pwrlevel_audit_log_s   = 3600;  /* hourly audit summary */

    /* defaults */
    c->env_iq_quiet         = 25;
    c->env_iq_hostile       = 10;
    c->env_wph_noisy        = 6.0f;
    c->env_wph_hostile      = 12.0f;
    c->quiet_entry_ticks    = 60;   /* ~10min at 10s ticks */
    c->quiet_fast_ticks     = 30;   /* ~5min with clean-night reward */
    c->quiet_tick_s         = 60;   /* = shipped governor.conf; the compiled fallback said 30 */
    c->quiet_exit_grace     = 3;
    c->bat_comfort_temp     = 48;
    c->clamp_economy_after_s = 120;
    c->clamp_thermal_every_n = 3;
    c->action_waste_threshold = 5;
    c->virtual_ceiling_alpha = 7;   /* EMA: (old*7 + new*1)/8 */

    /* balanced-specific */
    c->balanced_heavy_load_enter    = 0;  /* 0 = use global heavy_load_enter */
    c->balanced_moderate_load_enter = 0;  /* 0 = use global moderate_load_enter */
    c->balanced_warmup_grace_s      = 45;
    c->balanced_warmup_bypass_temp  = 60;
    c->balanced_warmup_bypass_headroom = 40;
    c->thermal_stale_after_s        = 60;
    c->soft_clamp_headroom_pct      = 70;
    c->hard_clamp_headroom_pct      = 45;
    c->auto_battery_enable          = 1;
    c->auto_battery_low_pct         = 20;
    c->auto_battery_high_pct        = 30;
    c->auto_battery_min_gap_s       = 300;
    c->night_quiet_enable           = 1;
    c->night_quiet_hour_start       = 23;
    c->night_quiet_hour_end         = 6;
    c->night_quiet_auto             = 1;
    c->night_modem_idle    = 0;
    c->night_quiet_auto_min_samples = 3;
    c->charge_aware_enable          = 1;
    c->cool_gaming                  = 1;
    c->heavy_prime_escape           = 1;
    c->main_capacity_parity         = 1;
    c->unlock_lift_s                = 3;
    c->unlock_lift_pct              = 80;
    c->battery_jank_guard           = 1;
    c->battery_hold_learn           = 1;
    c->smart_night_awake            = 1;
    c->smart_records                = 1;
    c->smart_records_explore        = 1;
    c->smart_records_balanced       = 1;
    c->smart_energy                 = 1;
    c->profile_class_auto           = 1;
    c->smart_lab                    = 1;
    c->smart_lab_mem                = 1;
    c->smart_frame_boost            = 512;
    c->smart_gpu_floor              = 1;
    c->smart_recipe_transfer        = 1;
    c->smart_memory                 = 1;
    c->smart_background             = 1;
    snprintf(c->smart_ws_pins, sizeof(c->smart_ws_pins), "%s", "none");
    c->smart_refresh                = 3;
    c->smart_bg_apps                = 3;
    c->smart_doze                   = 3;
    c->smart_radio                  = 1;
    c->smart_charge_wake            = 3;
    c->smart_quiet_night            = 3;
    c->smart_daily_changes          = 2;
    c->smart_trust                  = 1;
    c->smart_microwake              = 1;
    c->smart_smooth                 = 1;
    c->smart_cold_guard             = 1;
    c->prime_escape_burst_s         = 20;
    c->prime_escape_rest_s          = 40;
    c->charge_assist_alpha_max      = 450;
    c->charge_temp_warn_dC          = 390;
    c->charge_temp_hot_dC           = 415;

    /* Smart Mode defaults — actual on/off comes from /data/adb/asb/smart_mode_enabled */
    c->smart_mode_enabled           = 0;     /* file flag overrides at boot */
    c->smart_conf_low               = 350;
    c->smart_conf_high              = 650;
    c->smart_eff_obs_full           = 2000;
    c->smart_pkg_plaintext          = 0;
    c->smart_night_start_hour       = 0;
    c->smart_night_end_hour         = 6;
    c->smart_interactive_max        = 150;
    c->smart_idle_bias_min          = -200;
    c->smart_idle_bias_max          = 200;
    c->smart_sleep_bias_max         = 1000;
    c->smart_net_conservative_max   = 1000;
    c->smart_battery_bias           = 0;
    c->smart_goal                   = 0;
    c->goal_key_seen                = 0;
    c->legacy_bias                  = -1;
    c->smart_proof                  = 1;
    c->smart_unusual                = 3;
    c->smart_morning                = 3;
    snprintf(c->smart_last_until, sizeof(c->smart_last_until), "%s", "off");
    c->last_until_min               = -1;
    c->smart_thermal_point          = 3;
    c->smart_zram_recomp            = 3;
    c->smart_cached_procs           = 3;
    c->smart_warm_start             = 3;
    c->smart_quiet_charge           = 3;
    c->smart_debug_log              = 0;
    c->zygisk_enabled               = 0;
    c->zygisk_hints                 = 0;
    c->zygisk_launch                = 0;
    c->zygisk_ledger                = 0;
}

static inline char *asb_cfg_trim(char *s) {
    while (*s && isspace((unsigned char)*s)) s++;
    if (!*s) return s;
    char *e = s + strlen(s) - 1;
    while (e >= s && isspace((unsigned char)*e)) *e-- = '\0';
    return s;
}

static inline int asb_cfg_parse_int_strict(const char *v, int *out) {
    char *end = NULL;
    long parsed;
    if (!v || !*v || !out) return -1;
    errno = 0;
    parsed = strtol(v, &end, 10);
    if (errno == ERANGE || end == v || *end != '\0' ||
        parsed < INT_MIN || parsed > INT_MAX) return -1;
    *out = (int)parsed;
    return 0;
}

static inline int asb_cfg_parse_float_strict(const char *v, float *out) {
    char *end = NULL;
    float parsed;
    if (!v || !*v || !out) return -1;
    errno = 0;
    parsed = strtof(v, &end);
    if (errno == ERANGE || end == v || *end != '\0' || !isfinite(parsed)) return -1;
    *out = parsed;
    return 0;
}

/* Values that directly affect thermal/FSM safety must be syntactically valid before
 * atoi/atof can turn malformed text into an accidental zero or NaN. */
static inline int asb_cfg_validate_critical_syntax(const char *k, const char *v) {
    int parsed_i;
    float parsed_f;
    if (!strcmp(k, "heavy_load_enter") || !strcmp(k, "sustained_load_min") ||
        !strcmp(k, "bat_heavy_load_enter") || !strcmp(k, "moderate_load_enter") ||
        !strcmp(k, "bat_moderate_load_enter") || !strcmp(k, "balanced_heavy_load_enter") ||
        !strcmp(k, "balanced_moderate_load_enter")) {
        return asb_cfg_parse_float_strict(v, &parsed_f);
    }
    if (!strcmp(k, "gaming_confirm_ticks") || !strcmp(k, "gpu_idle_trim_pct") ||
        !strcmp(k, "gpu_video_max_pct") || !strcmp(k, "smart_media_guard") ||
        !strcmp(k, "thermal_throttle_temp") ||
        !strcmp(k, "device_bounds_override") || !strcmp(k, "sustained_temp_enter") ||
        !strcmp(k, "sustained_temp_ceiling") || !strcmp(k, "sustained_temp_exit")) {
        return asb_cfg_parse_int_strict(v, &parsed_i);
    }
    return 0;
}

static inline void asb_cfg_apply_kv(asb_runtime_config_t *c, const char *k, const char *v) {
    if (!strcmp(k, "heavy_gpu_enter")) c->heavy_gpu_enter = atoi(v);
    else if (!strcmp(k, "heavy_load_enter")) c->heavy_load_enter = (float)atof(v);
    else if (!strcmp(k, "gaming_gpu_enter")) c->gaming_gpu_enter = atoi(v);
    else if (!strcmp(k, "gaming_confirm_ticks")) c->gaming_confirm_ticks = atoi(v);
    else if (!strcmp(k, "sustained_gpu_min")) c->sustained_gpu_min = atoi(v);
    else if (!strcmp(k, "sustained_load_min")) c->sustained_load_min = (float)atof(v);
    else if (!strcmp(k, "sustained_temp_enter")) c->sustained_temp_enter = atoi(v);
    else if (!strcmp(k, "sustained_temp_user_override")) c->sustained_temp_user_override = atoi(v);
    else if (!strcmp(k, "sustained_temp_mode"))  c->sustained_temp_stock = !strcmp(v, "stock");
    else if (!strcmp(k, "sustained_temp_ceiling")) {
        /* Keep the raw request independent of line order. It is normalized only after
         * the complete file has been parsed, together with the runtime thermal floor. */
        c->sustained_temp_ceiling = atoi(v);
    }
    else if (!strcmp(k, "sustained_temp_exit"))  c->sustained_temp_exit  = atoi(v);
    else if (!strcmp(k, "perf_sustained_temp_enter")) c->perf_sustained_temp_enter = atoi(v);
    else if (!strcmp(k, "perf_sustained_temp_exit"))  c->perf_sustained_temp_exit  = atoi(v);
    else if (!strcmp(k, "balanced_sustained_temp_enter")) c->balanced_sustained_temp_enter = atoi(v);
    else if (!strcmp(k, "balanced_sustained_temp_exit"))  c->balanced_sustained_temp_exit  = atoi(v);
    else if (!strcmp(k, "heavy_gpu_exit")) c->heavy_gpu_exit = atoi(v);
    else if (!strcmp(k, "gaming_gpu_exit")) c->gaming_gpu_exit = atoi(v);
    else if (!strcmp(k, "sustained_gpu_exit")) c->sustained_gpu_exit = atoi(v);
    else if (!strcmp(k, "heavy_min_dwell_s")) c->heavy_min_dwell_s = atoi(v);
    else if (!strcmp(k, "sustained_min_dwell_s")) c->sustained_min_dwell_s = atoi(v);
    else if (!strcmp(k, "gaming_min_dwell_s")) c->gaming_min_dwell_s = atoi(v);
    else if (!strcmp(k, "reassert_heavy_s")) c->reassert_heavy_s = atoi(v);
    else if (!strcmp(k, "reassert_gaming_s")) c->reassert_gaming_s = atoi(v);
    else if (!strcmp(k, "msm_perf_boost_only")) c->msm_perf_boost_only = atoi(v);
    else if (!strcmp(k, "thermal_overlay_pct")) c->thermal_overlay_pct = atoi(v);
    else if (!strcmp(k, "thermal_throttle_temp")) c->thermal_throttle_temp = atoi(v);
    else if (!strcmp(k, "thermal_skin_gate")) c->thermal_skin_gate = atoi(v);
    else if (!strcmp(k, "thermal_skin_c")) c->thermal_skin_c = atoi(v);
    else if (!strcmp(k, "thermal_junction_hard_c")) c->thermal_junction_hard_c = atoi(v);
    else if (!strcmp(k, "thermal_budget_enable")) c->thermal_budget_enable = atoi(v);
    else if (!strcmp(k, "thermal_budget_light_headroom_pct")) c->thermal_budget_light_headroom_pct = atoi(v);
    else if (!strcmp(k, "thermal_budget_moderate_headroom_pct")) c->thermal_budget_moderate_headroom_pct = atoi(v);
    else if (!strcmp(k, "thermal_budget_severe_headroom_pct")) c->thermal_budget_severe_headroom_pct = atoi(v);
    else if (!strcmp(k, "thermal_budget_light_trim_pct")) c->thermal_budget_light_trim_pct = atoi(v);
    else if (!strcmp(k, "thermal_budget_moderate_trim_pct")) c->thermal_budget_moderate_trim_pct = atoi(v);
    else if (!strcmp(k, "thermal_budget_severe_trim_pct")) c->thermal_budget_severe_trim_pct = atoi(v);
    else if (!strcmp(k, "thermal_budget_dwell_s")) c->thermal_budget_dwell_s = atoi(v);
    else if (!strcmp(k, "vendor_passive_clamps")) c->vendor_passive_clamps = atoi(v);
    else if (!strcmp(k, "shadow_mode")) c->shadow_mode = atoi(v);
    else if (!strcmp(k, "gaming_cpu_max_ceiling_khz")) c->gaming_cpu_max_ceiling_khz = atoi(v);
    else if (!strcmp(k, "camera_hold_enable"))   c->camera_hold_enable   = atoi(v);
    else if (!strcmp(k, "camera_busy_pct"))      c->camera_busy_pct      = atoi(v);
    else if (!strcmp(k, "camera_hold_grace_s"))  c->camera_hold_grace_s  = atoi(v);
    else if (!strcmp(k, "camera_hold_max_s"))    c->camera_hold_max_s = atoi(v);
    else if (!strcmp(k, "perf_ceiling_pct")) {
        int _pc = atoi(v);
        /* 65, not 60: below that the weighted trim inverts the ladder.
         *
         * The trim grows with ladder position faster than the raw ceiling does, so at 60%
         * GAMING computes lower than HEAVY - the phone ends up slower under load than at
         * rest. Nobody moving this slider is asking for that, and the WebUI is not the only
         * way a value reaches this file. */
        if (_pc < 65)  _pc = 65;
        if (_pc > 100) _pc = 100;
        c->perf_ceiling_pct = _pc;
    }
    else if (!strcmp(k, "gaming_gap_thresh"))    c->gaming_gap_thresh = atoi(v);
    else if (!strcmp(k, "gaming_gap_ticks"))     c->gaming_gap_ticks  = atoi(v);
    else if (!strcmp(k, "gaming_retry_cooldown_s")) c->gaming_retry_cooldown_s = atoi(v);
    else if (!strcmp(k, "gaming_retry_temp_max"))   c->gaming_retry_temp_max   = atoi(v);
    else if (!strcmp(k, "auto_degrade_gap_thresh")) c->auto_degrade_gap_thresh = atoi(v);
    else if (!strcmp(k, "auto_degrade_sus_ratio"))  c->auto_degrade_sus_ratio  = atoi(v);
    else if (!strcmp(k, "auto_degrade_thermal_pct")) c->auto_degrade_thermal_pct = atoi(v);
    else if (!strcmp(k, "bat_fast_idle_s"))     c->bat_fast_idle_s     = atoi(v);
    else if (!strcmp(k, "bat_light_idle_gpu"))  c->bat_light_idle_gpu  = atoi(v);
    else if (!strcmp(k, "bat_suppress_gaming")) c->bat_suppress_gaming = atoi(v);
    else if (!strcmp(k, "thermal_pwrlevel_div_idle"))    c->thermal_pwrlevel_div_idle    = atoi(v);
    else if (!strcmp(k, "thermal_pwrlevel_audit_log_s")) c->thermal_pwrlevel_audit_log_s = atoi(v);
    else if (!strcmp(k, "bat_heavy_load_enter")) c->bat_heavy_load_enter = (float)atof(v);
    else if (!strcmp(k, "moderate_load_enter"))  c->moderate_load_enter = (float)atof(v);
    else if (!strcmp(k, "gpu_idle_trim_pct"))    c->gpu_idle_trim_pct = atoi(v);
    else if (!strcmp(k, "device_bounds_override")) c->device_bounds_override = atoi(v);
    else if (!strcmp(k, "gpu_idle_trim_floor"))  c->gpu_idle_trim_floor = atoi(v);
    else if (!strcmp(k, "gpu_video_busy_min"))   c->gpu_video_busy_min = atoi(v);
    else if (!strcmp(k, "gpu_video_max_pct"))    c->gpu_video_max_pct = atoi(v);
    else if (!strcmp(k, "smart_media_guard"))    c->smart_media_guard = atoi(v);
    else if (!strcmp(k, "bat_moderate_load_enter")) c->bat_moderate_load_enter = (float)atof(v);
    else if (!strcmp(k, "log_level")) {
        /* User-facing choice, kept readable: stock | 0 | 1 | 2 | 3.
         *
         * atoi() cannot express it - "stock" is not a number, and the digits were
         * renumbered so that 1 is what used to be 0. The shell resolves the choice into
         * log_verbosity below; this line only survives so an old config still parses. */
        c->log_level = atoi(v);
    }
    else if (!strcmp(k, "log_verbosity")) {
        /* What the governor actually uses, written by the shell from log_level. Comes
         * after it in the file, so it wins. */
        c->log_level = atoi(v);
    }
    /* configurable thresholds */
    else if (!strcmp(k, "env_iq_quiet"))          c->env_iq_quiet = atoi(v);
    else if (!strcmp(k, "env_iq_hostile"))        c->env_iq_hostile = atoi(v);
    else if (!strcmp(k, "env_wph_noisy"))         c->env_wph_noisy = (float)atof(v);
    else if (!strcmp(k, "env_wph_hostile"))       c->env_wph_hostile = (float)atof(v);
    else if (!strcmp(k, "quiet_entry_ticks"))     c->quiet_entry_ticks = atoi(v);
    else if (!strcmp(k, "quiet_fast_ticks"))      c->quiet_fast_ticks = atoi(v);
    else if (!strcmp(k, "quiet_tick_s"))          c->quiet_tick_s = atoi(v);
    else if (!strcmp(k, "quiet_exit_grace"))      c->quiet_exit_grace = atoi(v);
    else if (!strcmp(k, "bat_comfort_temp"))      c->bat_comfort_temp = atoi(v);
    else if (!strcmp(k, "clamp_economy_after_s")) c->clamp_economy_after_s = atoi(v);
    else if (!strcmp(k, "clamp_thermal_every_n")) {
        /* Clamped, because this value is used as a modulus.
         *
         * atoi("0") is 0, and the governor does `skip % clamp_thermal_every_n` - integer
         * division by zero, which is a crash, not a bad reading. Anyone editing the config
         * by hand can reach it, and a truncated or corrupt file reaches it by accident.
         *
         * 1 means "every tick", which is the safe end of this setting: it costs reads and
         * changes no behaviour. 60 is well past any useful skip interval. */
        int _cn = atoi(v);
        if (_cn < 1)  _cn = 1;
        if (_cn > 60) _cn = 60;
        c->clamp_thermal_every_n = _cn;
    }
    else if (!strcmp(k, "action_waste_threshold"))c->action_waste_threshold = atoi(v);
    else if (!strcmp(k, "virtual_ceiling_alpha")) c->virtual_ceiling_alpha = atoi(v);
    else if (!strcmp(k, "balanced_heavy_load_enter"))    c->balanced_heavy_load_enter = (float)atof(v);
    else if (!strcmp(k, "balanced_moderate_load_enter")) c->balanced_moderate_load_enter = (float)atof(v);
    else if (!strcmp(k, "balanced_warmup_grace_s"))      c->balanced_warmup_grace_s = atoi(v);
    else if (!strcmp(k, "balanced_warmup_bypass_temp"))  c->balanced_warmup_bypass_temp = atoi(v);
    else if (!strcmp(k, "balanced_warmup_bypass_headroom")) c->balanced_warmup_bypass_headroom = atoi(v);
    else if (!strcmp(k, "thermal_stale_after_s"))        c->thermal_stale_after_s = atoi(v);
    else if (!strcmp(k, "soft_clamp_headroom_pct"))      c->soft_clamp_headroom_pct = atoi(v);
    else if (!strcmp(k, "hard_clamp_headroom_pct"))      c->hard_clamp_headroom_pct = atoi(v);
    else if (!strcmp(k, "auto_battery_enable"))     c->auto_battery_enable     = atoi(v);
    else if (!strcmp(k, "auto_battery_low_pct"))    c->auto_battery_low_pct    = atoi(v);
    else if (!strcmp(k, "auto_battery_high_pct"))   c->auto_battery_high_pct   = atoi(v);
    else if (!strcmp(k, "auto_battery_min_gap_s"))  c->auto_battery_min_gap_s  = atoi(v);
    else if (!strcmp(k, "night_quiet_enable"))      c->night_quiet_enable      = atoi(v);
    else if (!strcmp(k, "night_quiet_hour_start"))  c->night_quiet_hour_start  = atoi(v);
    else if (!strcmp(k, "night_quiet_hour_end"))    c->night_quiet_hour_end    = atoi(v);
    else if (!strcmp(k, "night_quiet_auto"))             c->night_quiet_auto             = atoi(v);
    else if (!strcmp(k, "night_modem_idle"))     c->night_modem_idle = atoi(v);
    else if (!strcmp(k, "night_quiet_auto_min_samples")) c->night_quiet_auto_min_samples = atoi(v);
    else if (!strcmp(k, "charge_aware_enable"))     c->charge_aware_enable     = atoi(v);
    else if (!strcmp(k, "cool_gaming"))             c->cool_gaming             = atoi(v);
    else if (!strcmp(k, "heavy_prime_escape"))      c->heavy_prime_escape      = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "main_capacity_parity"))    c->main_capacity_parity    = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "unlock_lift_s")) {
        int _ul = atoi(v);
        if (_ul < 0) _ul = 0;
        if (_ul > 10) _ul = 10;
        c->unlock_lift_s = _ul;
    }
    else if (!strcmp(k, "unlock_lift_pct")) {
        int _up = atoi(v);
        if (_up < 50) _up = 50;
        if (_up > 100) _up = 100;
        c->unlock_lift_pct = _up;
    }
    else if (!strcmp(k, "smart_night_awake"))       c->smart_night_awake       = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_records"))           c->smart_records           = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_records_explore"))   c->smart_records_explore   = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_records_balanced"))  c->smart_records_balanced  = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_energy"))            c->smart_energy            = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "profile_class_auto"))      c->profile_class_auto      = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_lab"))               c->smart_lab               = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_lab_mem"))           c->smart_lab_mem           = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_frame_boost")) {
        int _fb = atoi(v);
        if (_fb < 0) _fb = 0;
        if (_fb > 1024) _fb = 1024;
        c->smart_frame_boost = _fb;
    }
    else if (!strcmp(k, "smart_gpu_floor"))         c->smart_gpu_floor         = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_recipe_transfer"))   c->smart_recipe_transfer   = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_memory"))            { int _m = atoi(v); c->smart_memory = _m < 0 ? 0 : (_m > 2 ? 2 : _m); }
    else if (!strcmp(k, "smart_background"))        { int _m = atoi(v); c->smart_background = _m < 0 ? 0 : (_m > 2 ? 2 : _m); }
    else if (!strcmp(k, "smart_ws_pins"))           snprintf(c->smart_ws_pins, sizeof(c->smart_ws_pins), "%s", *v ? v : "none");
    else if (!strcmp(k, "smart_refresh"))           { int _m = atoi(v); c->smart_refresh = _m < 0 ? 0 : (_m > 3 ? 3 : _m); }
    else if (!strcmp(k, "smart_bg_apps"))           { int _m = atoi(v); c->smart_bg_apps = _m < 0 ? 0 : (_m > 3 ? 3 : _m); }
    else if (!strcmp(k, "smart_doze"))              { int _m = atoi(v); c->smart_doze = _m < 0 ? 0 : (_m > 3 ? 3 : _m); }
    else if (!strcmp(k, "smart_radio"))             { int _m = atoi(v); c->smart_radio = _m < 0 ? 0 : (_m > 1 ? 1 : _m); }
    else if (!strcmp(k, "smart_charge_wake"))       { int _m = atoi(v); c->smart_charge_wake = _m < 0 ? 0 : (_m > 3 ? 3 : _m); }
    else if (!strcmp(k, "smart_quiet_night"))       { int _m = atoi(v); c->smart_quiet_night = _m < 0 ? 0 : (_m > 3 ? 3 : _m); }
    else if (!strcmp(k, "smart_daily_changes"))     { int _m = atoi(v); c->smart_daily_changes = _m < 0 ? 0 : (_m > 10 ? 10 : _m); }
    else if (!strcmp(k, "smart_trust"))             c->smart_trust = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_microwake"))         c->smart_microwake         = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "battery_jank_guard"))       c->battery_jank_guard       = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "battery_hold_learn"))       c->battery_hold_learn       = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_smooth"))            c->smart_smooth            = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_cold_guard"))        c->smart_cold_guard        = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "prime_escape_burst_s"))    c->prime_escape_burst_s    = atoi(v);
    else if (!strcmp(k, "prime_escape_rest_s"))     c->prime_escape_rest_s     = atoi(v);
    else if (!strcmp(k, "charge_assist_alpha_max")) c->charge_assist_alpha_max = atoi(v);
    else if (!strcmp(k, "charge_temp_warn_dC"))     c->charge_temp_warn_dC     = atoi(v);
    else if (!strcmp(k, "charge_temp_hot_dC"))      c->charge_temp_hot_dC      = atoi(v);
    else if (!strcmp(k, "sustained_reentry_cooldown_s")) c->sustained_reentry_cooldown_s = atoi(v);
    else if (!strcmp(k, "highload_mode")) {
        if (!strcmp(v, "burst"))   c->highload_mode = 1;
        else if (!strcmp(v, "stable")) c->highload_mode = 2;
        else if (!strcmp(v, "auto"))   c->highload_mode = 3;
        else c->highload_mode = 0;
    }
    else if (!strcmp(k, "sustained_level")) {
        float v_f = (float)atof(v);
        if (v_f < 0.50f) v_f = 0.50f;
        if (v_f > 0.95f) v_f = 0.95f;
        c->sustained_level = v_f;
        c->sustained_level_user_set = 1;
    }
    else if (!strcmp(k, "perf_sustained_level")) {
        float v_f = (float)atof(v);
        if (v_f < 0.50f) v_f = 0.50f;
        if (v_f > 0.95f) v_f = 0.95f;
        c->perf_sustained_level = v_f;
    }
    else if (!strcmp(k, "perf_hot_guard_temp")) c->perf_hot_guard_temp = atoi(v);
    else if (!strcmp(k, "perf_hot_guard_ticks")) c->perf_hot_guard_ticks = atoi(v);
    else if (!strcmp(k, "perf_skin_hot_thresh")) c->perf_skin_hot_thresh = atoi(v);

    /* Smart Mode */
    else if (!strcmp(k, "smart_mode_enabled"))      c->smart_mode_enabled = atoi(v);
    else if (!strcmp(k, "smart_conf_low"))          c->smart_conf_low = atoi(v);
    else if (!strcmp(k, "smart_conf_high"))         c->smart_conf_high = atoi(v);
    else if (!strcmp(k, "smart_eff_obs_full"))      c->smart_eff_obs_full = atoi(v);
    else if (!strcmp(k, "smart_pkg_plaintext"))     c->smart_pkg_plaintext = atoi(v);
    else if (!strcmp(k, "smart_night_start_hour"))  c->smart_night_start_hour = atoi(v);
    else if (!strcmp(k, "smart_night_end_hour"))    c->smart_night_end_hour = atoi(v);
    else if (!strcmp(k, "smart_interactive_max"))   c->smart_interactive_max = atoi(v);
    else if (!strcmp(k, "smart_idle_bias_min"))     c->smart_idle_bias_min = atoi(v);
    else if (!strcmp(k, "smart_idle_bias_max"))     c->smart_idle_bias_max = atoi(v);
    else if (!strcmp(k, "smart_sleep_bias_max"))    c->smart_sleep_bias_max = atoi(v);
    else if (!strcmp(k, "smart_net_conservative_max")) c->smart_net_conservative_max = atoi(v);
    else if (!strcmp(k, "smart_battery_bias")) {          /* the old key (before stage 5) */
        int b = atoi(v);
        c->legacy_bias = b < 0 ? 0 : (b > 600 ? 600 : b);
    }
    else if (!strcmp(k, "smart_goal")) {
        int g = atoi(v);
        c->smart_goal = g < -100 ? -100 : (g > 100 ? 100 : g);
        c->goal_key_seen = 1;
    }
    else if (!strcmp(k, "smart_proof"))             c->smart_proof = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "smart_unusual"))           { int l = atoi(v); c->smart_unusual = l < 0 ? 0 : (l > 3 ? 3 : l); }
    else if (!strcmp(k, "smart_morning"))           { int l = atoi(v); c->smart_morning = l < 0 ? 0 : (l > 3 ? 3 : l); }
    else if (!strcmp(k, "smart_thermal_point"))     { int l = atoi(v); c->smart_thermal_point = l < 0 ? 0 : (l > 3 ? 3 : l); }
    else if (!strcmp(k, "smart_zram_recomp"))       { int l = atoi(v); c->smart_zram_recomp = l < 0 ? 0 : (l > 3 ? 3 : l); }
    else if (!strcmp(k, "smart_cached_procs"))      { int l = atoi(v); c->smart_cached_procs = l < 0 ? 0 : (l > 3 ? 3 : l); }
    else if (!strcmp(k, "smart_warm_start"))        { int l = atoi(v); c->smart_warm_start = l < 0 ? 0 : (l > 3 ? 3 : l); }
    else if (!strcmp(k, "smart_quiet_charge"))      { int l = atoi(v); c->smart_quiet_charge = l < 0 ? 0 : (l > 3 ? 3 : l); }
    else if (!strcmp(k, "smart_last_until")) {
        int h = -1, m = -1;
        c->last_until_min = -1;
        snprintf(c->smart_last_until, sizeof(c->smart_last_until), "%s", "off");
        if (strlen(v) == 5 && v[2] == ':' && sscanf(v, "%2d:%2d", &h, &m) == 2 && h >= 0 && h < 24 && m >= 0 && m < 60) {
            c->last_until_min = h * 60 + m;
            snprintf(c->smart_last_until, sizeof(c->smart_last_until), "%02d:%02d", h, m);
        }
    }
    else if (!strcmp(k, "smart_debug_log"))         c->smart_debug_log = atoi(v);
    else if (!strcmp(k, "zygisk_enabled"))          c->zygisk_enabled = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "zygisk_hints"))            c->zygisk_hints = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "zygisk_launch"))           c->zygisk_launch = atoi(v) ? 1 : 0;
    else if (!strcmp(k, "zygisk_ledger"))           c->zygisk_ledger = atoi(v) ? 1 : 0;
}

/*
 * Validate fields that can destabilize the FSM or turn timerfds into a silent
 * no-op. The WebUI is not a trust boundary: imports, manual edits and an
 * interrupted write can all create a configuration the UI would never emit.
 */
static inline int asb_config_validate(const asb_runtime_config_t *c) {
    if (!c) return -1;
    if (c->sustained_temp_enter < 40 || c->sustained_temp_enter > 70 ||
        c->sustained_temp_ceiling < c->sustained_temp_enter ||
        c->sustained_temp_ceiling > 70 ||
        c->sustained_temp_exit < 30 ||
        c->sustained_temp_exit >= c->sustained_temp_enter) return -2;
    if (c->perf_sustained_temp_enter > 0 &&
        (c->perf_sustained_temp_enter < 40 || c->perf_sustained_temp_enter > 75 ||
         c->perf_sustained_temp_exit < 30 ||
         c->perf_sustained_temp_exit >= c->perf_sustained_temp_enter)) return -3;
    if (c->balanced_sustained_temp_enter > 0 &&
        (c->balanced_sustained_temp_enter < 40 || c->balanced_sustained_temp_enter > 75 ||
         c->balanced_sustained_temp_exit < 30 ||
         c->balanced_sustained_temp_exit >= c->balanced_sustained_temp_enter)) return -4;
    if (c->quiet_tick_s < 5 || c->quiet_tick_s > 3600 ||
        c->quiet_entry_ticks < 1 || c->quiet_entry_ticks > 720 ||
        c->quiet_exit_grace < 1 || c->quiet_exit_grace > 120) return -5;
    if (c->night_quiet_hour_start < 0 || c->night_quiet_hour_start > 23 ||
        c->night_quiet_hour_end < 0 || c->night_quiet_hour_end > 23) return -6;
    if (c->heavy_min_dwell_s < 1 || c->heavy_min_dwell_s > 3600 ||
        c->sustained_min_dwell_s < 1 || c->sustained_min_dwell_s > 3600 ||
        c->gaming_min_dwell_s < 1 || c->gaming_min_dwell_s > 3600 ||
        c->reassert_heavy_s < 1 || c->reassert_heavy_s > 3600 ||
        c->reassert_gaming_s < 1 || c->reassert_gaming_s > 3600) return -7;
    if (c->perf_hot_guard_ticks < 0 || c->perf_hot_guard_ticks > 120 ||
        c->camera_hold_max_s < 0 || c->camera_hold_max_s > 7200) return -8;
    if (c->auto_battery_low_pct < 1 || c->auto_battery_high_pct > 100 ||
        c->auto_battery_low_pct >= c->auto_battery_high_pct ||
        c->auto_battery_min_gap_s < 0 || c->auto_battery_min_gap_s > 86400) return -9;

    /* These values directly feed thermal caps. Never accept a configuration
     * that could turn a safety cap into zero/negative math or silently disable
     * the emergency guard. The shell writer has the same contract, but manual
     * edits and imports are not a trust boundary. */
    if (c->thermal_overlay_pct < 0 || c->thermal_overlay_pct > 80 ||
        (c->thermal_skin_gate != 0 && c->thermal_skin_gate != 1) ||
        c->thermal_skin_c < 30 || c->thermal_skin_c > 65 ||
        c->thermal_junction_hard_c < 70 || c->thermal_junction_hard_c > 110 ||
        c->thermal_junction_hard_c <= c->thermal_skin_c) return -10;
    if ((c->thermal_budget_enable != 0 && c->thermal_budget_enable != 1) ||
        c->thermal_budget_light_headroom_pct < 30 || c->thermal_budget_light_headroom_pct > 95 ||
        c->thermal_budget_moderate_headroom_pct < 20 || c->thermal_budget_moderate_headroom_pct >= c->thermal_budget_light_headroom_pct ||
        c->thermal_budget_severe_headroom_pct < 10 || c->thermal_budget_severe_headroom_pct >= c->thermal_budget_moderate_headroom_pct ||
        c->thermal_budget_light_trim_pct < 0 || c->thermal_budget_light_trim_pct > 30 ||
        c->thermal_budget_moderate_trim_pct < c->thermal_budget_light_trim_pct || c->thermal_budget_moderate_trim_pct > 45 ||
        c->thermal_budget_severe_trim_pct < c->thermal_budget_moderate_trim_pct || c->thermal_budget_severe_trim_pct > 60 ||
        c->thermal_budget_dwell_s < 5 || c->thermal_budget_dwell_s > 600 ||
        (c->shadow_mode != 0 && c->shadow_mode != 1)) return -11;
    if (c->gaming_cpu_max_ceiling_khz < 0 ||
        c->gaming_cpu_max_ceiling_khz > 5000000 ||
        (c->camera_hold_enable != 0 && c->camera_hold_enable != 1) ||
        c->camera_busy_pct < 1 || c->camera_busy_pct > 100 ||
        c->camera_hold_grace_s < 0 || c->camera_hold_grace_s > 600) return -12;
    if (c->sustained_temp_user_override != 0 &&
        c->sustained_temp_user_override != 1) return -13;
    if (c->smart_conf_low < 0 || c->smart_conf_low > 999 ||
        c->smart_conf_high < 1 || c->smart_conf_high > 1000 ||
        c->smart_conf_low >= c->smart_conf_high ||
        c->smart_eff_obs_full < 1 || c->smart_eff_obs_full > 10000) return -14;
    if (!isfinite(c->heavy_load_enter) || c->heavy_load_enter < 0.1f || c->heavy_load_enter > 1000.0f ||
        !isfinite(c->sustained_load_min) || c->sustained_load_min < 0.1f || c->sustained_load_min > 1000.0f ||
        c->gaming_confirm_ticks < 1 || c->gaming_confirm_ticks > 120 ||
        c->gpu_idle_trim_pct < 0 || c->gpu_idle_trim_pct > 90 ||
        c->gpu_video_max_pct < 0 || c->gpu_video_max_pct > 100 ||
        (c->smart_media_guard != 0 && c->smart_media_guard != 1) ||
        c->thermal_throttle_temp < 30 || c->thermal_throttle_temp > 110 ||
        (c->device_bounds_override != 0 && c->device_bounds_override != 1)) return -15;
    return 0;
}

/*
 * Every configuration key must appear once. Previously the native reader used
 * the final duplicate while shell readers used `grep | head -1`; a single
 * partially-written/imported file could therefore give the daemon and shell
 * mutually incompatible thermal and performance policies.
 */
/* ASB_CFG_MAX_KEYS bounds the duplicate check, it is not a schema: at 192 the shipped
 * file outgrew it the day fix160 added its 193rd key, and every load - at boot and on every
 * WebUI save - was refused as "rc=-4", so the governor ran its built-in defaults instead of
 * the user's settings. Overflow now has its own code (-16), the bound has room to spare, and
 * a host test loads the shipped governor.conf through this function. */
/* Smart V8 stage 5 (U9): the goal slider and the old manual lean. The slider wins once it is set
 * (not 0); an old config without it - or with the neutral 0 an additive merge put next to the old
 * key - takes the old value: 600 -> 100 (the autonomy end), 0 -> 0 (neutral), linear between,
 * rounded. The lean the governor applies is the slider's autonomy half: 100 -> 600. */
static inline void asb_config_resolve_goal(asb_runtime_config_t *c) {
    if (c->legacy_bias >= 0 && (!c->goal_key_seen || c->smart_goal == 0))
        c->smart_goal = (c->legacy_bias * 100 + 300) / 600;
    if (c->smart_goal > 100) c->smart_goal = 100;
    if (c->smart_goal < -100) c->smart_goal = -100;
    c->smart_battery_bias = c->smart_goal > 0 ? c->smart_goal * 6 : 0;
}

#define ASB_CFG_MAX_KEYS 1024
#define ASB_CFG_RC_TOO_MANY_KEYS (-16)
static inline int asb_config_load_file(const char *path, asb_runtime_config_t *c) {
    enum { ASB_CFG_KEY_LEN = 64 };
    char seen[ASB_CFG_MAX_KEYS][ASB_CFG_KEY_LEN];
    int seen_n = 0;
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        char *s = asb_cfg_trim(line);
        if (!*s || *s == '#') continue;
        char *eq = strchr(s, '=');
        if (!eq) continue;
        *eq = '\0';
        char *k = asb_cfg_trim(s);
        char *v = asb_cfg_trim(eq + 1);
        char *hash = strchr(v, '#');
        if (hash) *hash = '\0';
        v = asb_cfg_trim(v);
        if (!*k) { fclose(f); return -2; }
        for (int i = 0; i < seen_n; i++) {
            if (!strcmp(seen[i], k)) { fclose(f); return -3; }
        }
        if (seen_n >= ASB_CFG_MAX_KEYS) { fclose(f); return ASB_CFG_RC_TOO_MANY_KEYS; }
        snprintf(seen[seen_n], ASB_CFG_KEY_LEN, "%s", k);
        seen_n++;
        if (asb_cfg_validate_critical_syntax(k, v) != 0) { fclose(f); return -5; }
        asb_cfg_apply_kv(c, k, v);
    }
    fclose(f);
    asb_config_resolve_goal(c);
    /* Resolve the thermal contract after all keys are known. The floor is a runtime
     * safety fact, not a mutation of governor.conf; its interaction with the ceiling
     * must therefore be independent of key order in the persisted configuration. */
    {
        FILE *ff = fopen("/data/adb/asb/thermal_floor", "r");
        if (ff) {
            int floor_c = 0;
            if (fscanf(ff, "%d", &floor_c) == 1 && floor_c > 0 && floor_c <= 70 &&
                c->sustained_temp_enter < floor_c) c->sustained_temp_enter = floor_c;
            fclose(ff);
        }
    }
    if (c->sustained_temp_ceiling < 40 || c->sustained_temp_ceiling > 70) return -5;
    if (c->sustained_temp_ceiling < c->sustained_temp_enter)
        c->sustained_temp_ceiling = c->sustained_temp_enter;
    c->sustained_temp_enter_user = c->sustained_temp_ceiling;
    return asb_config_validate(c);
}

static inline void asb_config_apply_highload_mode(asb_runtime_config_t *c) {
    if (c->highload_mode == 1 || c->highload_mode == 3) {
        c->gaming_gap_ticks             = 3;
        c->gaming_retry_cooldown_s      = 20;
        c->gaming_retry_temp_max        = 50;
        /* Preset value only when the user has not set one of their own. */
        if (!c->sustained_level_user_set) c->sustained_level = 0.85f;
        c->sustained_reentry_cooldown_s = 10;
    } else if (c->highload_mode == 2) {
        c->gaming_gap_ticks             = 4;
        c->gaming_retry_cooldown_s      = 35;
        c->gaming_retry_temp_max        = 45;
        if (!c->sustained_level_user_set) c->sustained_level = 0.78f;
        c->sustained_reentry_cooldown_s = 25;
    }
}

/* The policy with no readable configuration at all: the compiled defaults with the thermal
 * points of the shipped governor.conf. The compiled ones are only the starting values a file is
 * read over, and there "0 = use the generic 65" sent Smart and Balanced into SUSTAINED 11 C
 * later than the shipped file does and left Performance without its hot guard. A host test
 * holds these equal to the shipped file. */
static inline void asb_config_fallback(asb_runtime_config_t *c) {
    asb_config_defaults(c);
    c->sustained_temp_exit           = 52;
    c->balanced_sustained_temp_enter = 54;
    c->balanced_sustained_temp_exit  = 48;
    c->perf_sustained_temp_enter     = 65;
    c->perf_sustained_temp_exit      = 52;
    c->perf_hot_guard_temp           = 68;
    c->perf_hot_guard_ticks          = 2;
    c->perf_skin_hot_thresh          = 80;
}

/* At startup there is no last good policy to keep, so a refused governor.conf is replaced by the
 * shipped copy next to it, and by the fallback above only when that cannot be read either.
 * Returns what governor.conf itself was refused with (0 = in use); `used` says which one runs:
 * 0 governor.conf, 1 the shipped copy, 2 the fallback. */
static inline int asb_config_load_startup(const char *path, const char *shipped,
                                          asb_runtime_config_t *c, int *used) {
    asb_config_defaults(c);
    int rc = asb_config_load_file(path, c);
    *used = 0;
    if (rc != 0) {
        asb_config_defaults(c);
        *used = 1;
        if (asb_config_load_file(shipped, c) != 0) {
            asb_config_fallback(c);
            *used = 2;
        }
    }
    asb_config_apply_highload_mode(c);
    return rc;
}

static inline void asb_config_defaults_highload(asb_runtime_config_t *c) {
    c->highload_mode = 0;
}

static inline void asb_config_apply_burst_override(asb_runtime_config_t *c) {
    c->highload_mode             = 3;
    c->gaming_gap_ticks          = 3;
    c->gaming_retry_cooldown_s      = 20;
    c->gaming_retry_temp_max        = 47;
    if (!c->sustained_level_user_set) c->sustained_level = 0.82f;
    c->sustained_reentry_cooldown_s = 20;
}

static inline void asb_config_apply_stable_override(asb_runtime_config_t *c) {
    c->highload_mode                = 2;
    c->gaming_gap_ticks             = 4;
    c->gaming_retry_cooldown_s      = 35;
    c->gaming_retry_temp_max        = 45;
    if (!c->sustained_level_user_set) c->sustained_level = 0.78f;
    c->sustained_reentry_cooldown_s = 25;
}

/* Per-model heat calibration from the shipped norms table (U5 fleet plan).
 *
 * The trip points below are degrees on m->therm.cpu_max_c, and that sensor does not read
 * the same across SoCs: three days of fleet captures (19-20.12) put a CPH2769 day's median
 * at 54 C and a CPH2691's at 67 C (usual range 61-71) under the same kind of use. On the
 * second phone the shipped trips - enter 65 (Smart/Balanced reference 54), exit 52 - sit
 * BELOW its everyday reading, so SUSTAINED was the steady state, not the exception: three
 * CPH2691 captures show 206-272k frames drawn in the cooling state at 7.8-8.3 % late
 * (MODERATE on the same days: 2.6 %), the proportional trim three steps deep, prime_escape
 * never eligible (it wants cpu_max_c under the 52 C exit), and the exit guard holding the
 * state until the screen went off.
 *
 * config/asb_model_norms.tsv ships with the module and carries each model's usual range of
 * the capture-median temperature (lo/median/hi = p25/p50/p75 over at least 8 records). The
 * shift below moves every sustained trip up by how far this model's median sits above the
 * anchor - the capture median the shipped numbers behave well on (CPH2745 and PLQ110 read
 * 60, the CPH2769 54) - so a hotter-reading sensor keeps SUSTAINED meaning "unusually hot
 * for THIS phone". Bounded: never down, at most +8, enter never past 72 C absolute, exit
 * dragged to keep its distance under the enter. A user's explicit WebUI trip
 * (sustained_temp_user_override) is never shifted - they asked for that number. The
 * vendor's own thermal engine and the skin/surface votes are untouched by all of this:
 * ASB's cooling state stays a comfort layer under them, it only stops engaging on a
 * reading that is this phone's normal. A model missing from the table shifts nothing. */
#define ASB_HEAT_NORM_ANCHOR_C   60
#define ASB_HEAT_NORM_SHIFT_MAX   8
#define ASB_HEAT_NORM_ENTER_CAP  72
static int g_asb_heat_shift __attribute__((unused)) = 0;
static int g_asb_heat_norm_median __attribute__((unused)) = 0;

/* Parse "<model>\theat\t<n>\t<lo>\t<median>\t<hi>" out of the shipped norms table and set
 * the shift. Returns the shift (0 when the model or the table is absent). The model string
 * is compared after the same space/sep sanitizing the fleet stack uses, so "Pixel 8"
 * matches the table's "Pixel_8". */
static inline int asb_config_heat_shift_load(const char *path, const char *model) {
    g_asb_heat_shift = 0;
    g_asb_heat_norm_median = 0;
    if (!path || !model || !*model || !strcmp(model, "?")) return 0;
    char want[96];
    snprintf(want, sizeof(want), "%.95s", model);
    for (char *c = want; *c; c++) if (*c == ' ' || *c == '/' || *c == '|' || *c == '\t') *c = '_';
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        if (line[0] == '#') continue;
        char m[96], fig[32];
        long n = 0;
        float lo = 0, med = 0, hi = 0;
        if (sscanf(line, "%95[^\t]\t%31[^\t]\t%ld\t%f\t%f\t%f", m, fig, &n, &lo, &med, &hi) != 6)
            continue;
        if (strcmp(m, want) != 0 || strcmp(fig, "heat") != 0) continue;
        if (n < 8 || med <= 0.0f || med > 120.0f) break;   /* thin or absurd: no shift */
        g_asb_heat_norm_median = (int)(med + 0.5f);
        int s = g_asb_heat_norm_median - ASB_HEAT_NORM_ANCHOR_C;
        if (s < 0) s = 0;
        if (s > ASB_HEAT_NORM_SHIFT_MAX) s = ASB_HEAT_NORM_SHIFT_MAX;
        g_asb_heat_shift = s;
        break;
    }
    fclose(f);
    return g_asb_heat_shift;
}

static inline int asb_config_profile_sustained_temp_enter(const asb_runtime_config_t *c, int profile_idx) {
    /*
     * An explicit user setting outranks every profile preset - and the norms shift.
     */
    if (c->sustained_temp_user_override) return c->sustained_temp_enter;
    int t;
    if (profile_idx == 2 && c->perf_sustained_temp_enter > 0) t = c->perf_sustained_temp_enter;
    else if (profile_idx == 1 && c->balanced_sustained_temp_enter > 0) t = c->balanced_sustained_temp_enter;
    /* PROFILE_SMART (3): use balanced thresholds — Smart must never run
     * with thermal envelope hotter than balanced. */
    else if (profile_idx == 3 && c->balanced_sustained_temp_enter > 0) t = c->balanced_sustained_temp_enter;
    else t = c->sustained_temp_enter;
    /* Stock: the trip point this phone publishes holds on every profile, not on Battery alone.
     * As a cap only - a trip above the preset must not make the profile run hotter - and before
     * the norms shift, so a phone without a trip (the point stays at its default) is unchanged. */
    if (c->sustained_temp_stock && c->sustained_temp_enter > 0 && c->sustained_temp_enter < t)
        t = c->sustained_temp_enter;
    if (g_asb_heat_shift > 0 && t > 0) {
        t += g_asb_heat_shift;
        if (t > ASB_HEAT_NORM_ENTER_CAP) t = ASB_HEAT_NORM_ENTER_CAP;
    }
    return t;
}

static inline int asb_config_profile_sustained_temp_exit(const asb_runtime_config_t *c, int profile_idx) {
    int t;
    if (profile_idx == 2 && c->perf_sustained_temp_exit > 0) t = c->perf_sustained_temp_exit;
    else if (profile_idx == 1 && c->balanced_sustained_temp_exit > 0) t = c->balanced_sustained_temp_exit;
    else if (profile_idx == 3 && c->balanced_sustained_temp_exit > 0) t = c->balanced_sustained_temp_exit;
    else t = c->sustained_temp_exit;
    if (g_asb_heat_shift > 0 && t > 0 && !c->sustained_temp_user_override) {
        t += g_asb_heat_shift;
        /* The exit must release under the shifted enter, whatever the two configs say. */
        int enter = asb_config_profile_sustained_temp_enter(c, profile_idx);
        if (enter > 0 && t > enter - 4) t = enter - 4;
    } else if (c->sustained_temp_stock && !c->sustained_temp_user_override && t > c->sustained_temp_enter - 4) {
        t = c->sustained_temp_enter - 4;   /* released under the capped point */
    }
    return t;
}

static inline float asb_config_profile_sustained_level(const asb_runtime_config_t *c, int profile_idx) {
    if (profile_idx == 2 && c->perf_sustained_level >= 0.50f) return c->perf_sustained_level;
    return c->sustained_level;
}

static inline int asb_config_profile_hot_guard_temp(const asb_runtime_config_t *c, int profile_idx) {
    if (profile_idx == 2 && c->perf_hot_guard_temp > 0) return c->perf_hot_guard_temp;
    return 0;
}

static inline int asb_config_profile_hot_guard_ticks(const asb_runtime_config_t *c, int profile_idx) {
    if (profile_idx == 2 && c->perf_hot_guard_ticks > 0) return c->perf_hot_guard_ticks;
    return 0;
}

static inline int asb_config_auto_should_degrade(
        const asb_runtime_config_t *c,
        int avg_gap_p0, int gaming_entries, int sustained_entries,
        long time_heavy, long time_gaming, long time_sustained,
        int already_degraded)
{
    if (c->highload_mode != 3 || already_degraded) return 0;

    if (gaming_entries >= 2) {
        int gap_bad   = (c->auto_degrade_gap_thresh > 0 &&
                         avg_gap_p0 > c->auto_degrade_gap_thresh);
        int ratio_bad = (c->auto_degrade_sus_ratio  > 0 &&
                         sustained_entries >= gaming_entries * c->auto_degrade_sus_ratio);
        if (gap_bad && ratio_bad) return 1;
    }

    if (c->auto_degrade_thermal_pct > 0) {
        long total = time_heavy + time_gaming + time_sustained;
        if (total >= 120 && time_sustained > 0) {
            int sus_pct = (int)(time_sustained * 100 / total);
            if (sus_pct >= c->auto_degrade_thermal_pct) return 1;
        }
    }

    if (avg_gap_p0 > 2000000 && gaming_entries >= 3) return 1;

    return 0;
}
