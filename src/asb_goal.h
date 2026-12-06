/* Smart V8 stage 5 (U9): the goal - one slider "responsiveness <-> autonomy" instead of the
 * manual smart_battery_bias.
 *
 * smart_goal runs from -100 (responsiveness) through 0 (neutral) to +100 (autonomy). Its autonomy
 * half is the lean the old key gave (100 = the old 600, applied as before by the governor's
 * share-of-headroom rule); a config that still carries smart_battery_bias is read as the goal
 * (asb_config_resolve_goal: 600 -> 100, 0 -> 0).
 *
 * What is new is the exchange rate. The lab used to crown a setting only for being cheaper: a
 * setting that opened an app 20 % faster at the same power lost "no clear saving" (W12). The goal
 * now says what one unit of each other criterion is worth in percent of power:
 *
 *     criterion                     unit                        worth (% power) at r
 *     launch time                   1 % faster median launch    ASB_GOAL_RATE_LAUNCH * r
 *     smoothness                    1 point fewer janky frames  ASB_GOAL_RATE_JANK   * r
 *     heat                          1 C/h slower warming        ASB_GOAL_RATE_HEAT   * r
 *     cores at their ceiling        1 point less time there     ASB_GOAL_RATE_PRESS  * r
 *     warm returns                  1 point more warm returns   ASB_GOAL_RATE_WARM   * r (not measured per lab arm)
 *
 * with r = (100 - goal) / 200: 0 at the autonomy end (only power counts - exactly the old rule),
 * 0.5 neutral, 1 at the responsiveness end. A challenger wins on the goal score only when
 *   - power is not dearer than the allowance (r * ASB_GOAL_POWER_ALLOW, 2 % at the responsiveness
 *     end, 1 % neutral, 0 at autonomy),
 *   - at least one other criterion is better beyond the noise (the guards' own slack and t test;
 *     launch: medians of at least ASB_LAB_LAUNCH_MIN launches on each side, ASB_GOAL_LAUNCH_MIN
 *     faster), and
 *   - the score (power saving + the weighted gains) reaches ASB_GOAL_SCORE_MIN, the same 3 % a
 *     saving needs.
 * The guards still refuse it (a challenger worse on any guard never wins), the win goes through
 * the same E10 second check on fresh pairs and the same canary, and only verdicts made from now
 * on use it: no stored verdict is re-judged. Warm returns are in the table because the goal sets
 * their price for the memory levers' report; the lab has no per-arm measurement of them, so they
 * never score there ("needs device data" in asbdiag).
 *
 * Nothing here touches the measuring code (ASB_MEASURE, asb_energy.h, asb_evonight.h): the score
 * only reads what the lab already measured. */
#ifndef ASB_GOAL_H
#define ASB_GOAL_H

#include <stdio.h>

#define ASB_GOAL_RATE_LAUNCH  1.0     /* % power per 1 % faster launch, at r = 1 */
#define ASB_GOAL_RATE_JANK    3.0     /* % power per point of janky frames */
#define ASB_GOAL_RATE_HEAT    1.0     /* % power per 1 C/h slower warming */
#define ASB_GOAL_RATE_PRESS   0.5     /* % power per point of time at the ceiling */
#define ASB_GOAL_RATE_WARM    0.5     /* % power per point of warm returns */
#define ASB_GOAL_POWER_ALLOW  0.02    /* the share dearer the responsiveness end accepts */
#define ASB_GOAL_SCORE_MIN    3.0     /* the score a win needs, in % of power */
#define ASB_GOAL_LAUNCH_MIN   0.05    /* a launch at least 5 % faster counts as better */

static int g_goal = 0;                /* smart_goal, set by the governor every tick */
static unsigned long g_goal_score_wins = 0, g_goal_score_cands = 0;
static double g_goal_last_score = 0.0;
static char g_goal_last_why[24] = "-";

static double asb_goal_r(void) {
    int g = g_goal < -100 ? -100 : (g_goal > 100 ? 100 : g_goal);
    return (100.0 - (double)g) / 200.0;
}

/* What the lab measured for a challenger against its champion (differences challenger - champion;
 * negative = better). ok_* = that criterion is better beyond the noise. */
typedef struct {
    double power;           /* relative power difference (kn->pr_mean) */
    double jank;            /* janky-frame share difference (0.01 = 1 point) */
    double heat;            /* warming difference, tenths of a degree per hour */
    double press;           /* time-at-ceiling share difference */
    double launch_champ_ms, launch_chal_ms;   /* medians, <= 0 not known */
    int    ok_jank, ok_heat, ok_press;
} asb_goal_in_t;

/* The goal score of a challenger in % of power, and whether it wins on it. */
static int asb_goal_wins(const asb_goal_in_t *in, double *score_out) {
    double r = asb_goal_r();
    if (score_out) *score_out = 0.0;
    if (!in || r <= 0.0) return 0;
    double sc = -in->power * 100.0, best = 0.0;
    const char *why = "-";
    int better = 0;
    if (in->ok_jank && in->jank < 0.0) {
        double v = ASB_GOAL_RATE_JANK * r * (-in->jank * 100.0);
        sc += v; better = 1; if (v > best) { best = v; why = "smoother"; }
    }
    if (in->ok_heat && in->heat < 0.0) {
        double v = ASB_GOAL_RATE_HEAT * r * (-in->heat / 10.0);
        sc += v; better = 1; if (v > best) { best = v; why = "cooler"; }
    }
    if (in->ok_press && in->press < 0.0) {
        double v = ASB_GOAL_RATE_PRESS * r * (-in->press * 100.0);
        sc += v; better = 1; if (v > best) { best = v; why = "less_at_ceiling"; }
    }
    if (in->launch_champ_ms > 0.0 && in->launch_chal_ms > 0.0 &&
        in->launch_chal_ms <= in->launch_champ_ms * (1.0 - ASB_GOAL_LAUNCH_MIN)) {
        double v = ASB_GOAL_RATE_LAUNCH * r * ((in->launch_champ_ms - in->launch_chal_ms) / in->launch_champ_ms * 100.0);
        sc += v; better = 1; if (v > best) { best = v; why = "faster_launch"; }
    }
    if (score_out) *score_out = sc;
    if (!better || in->power > ASB_GOAL_POWER_ALLOW * r || sc < ASB_GOAL_SCORE_MIN) return 0;
    g_goal_last_score = sc;
    snprintf(g_goal_last_why, sizeof(g_goal_last_why), "%s", why);
    return 1;
}

static void asb_goal_state(FILE *f) {
    double r = asb_goal_r();
    fprintf(f, "goal=%d\ngoal_lean_x1000=%d\ngoal_r_x100=%d\ngoal_score_candidates=%lu\ngoal_score_wins=%lu\n",
            g_goal, g_goal > 0 ? g_goal * 6 : 0, (int)(r * 100.0 + 0.5), g_goal_score_cands, g_goal_score_wins);
}
static void asb_goal_line(FILE *f) {
    double r = asb_goal_r();
    fprintf(f, "goal|value=%d|lean_x1000=%d|rate_launch_x100=%d|rate_jank_x100=%d|rate_heat_x100=%d|rate_press_x100=%d|"
               "rate_warm_x100=%d|power_allow_x1000=%d|score_candidates=%lu|score_wins=%lu|last=%s|warm_returns=needs_device_data\n",
            g_goal, g_goal > 0 ? g_goal * 6 : 0, (int)(ASB_GOAL_RATE_LAUNCH * r * 100 + 0.5), (int)(ASB_GOAL_RATE_JANK * r * 100 + 0.5),
            (int)(ASB_GOAL_RATE_HEAT * r * 100 + 0.5), (int)(ASB_GOAL_RATE_PRESS * r * 100 + 0.5), (int)(ASB_GOAL_RATE_WARM * r * 100 + 0.5),
            (int)(ASB_GOAL_POWER_ALLOW * r * 1000 + 0.5), g_goal_score_cands, g_goal_score_wins, g_goal_last_why);
}

#endif
