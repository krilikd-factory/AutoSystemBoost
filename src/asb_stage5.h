/* Smart V8 stage 5 "goal and proof": one summary for the goal (U9, asb_goal.h), the fleet's order
 * (U11, asb_fleet.h), the proof of benefit (U10, asb_proof.h), the habits and the morning (U4/A10,
 * asb_habits.h), the unusual day (U12, asb_unusual.h) and the budget's goal (A3, asb_smart.h).
 * /dev/.asb/smart_goal.txt is what asbdiag, the WebUI and the desk read; it is rewritten when
 * something changed, at most every ASB_S5_SUM_S. */
#ifndef ASB_STAGE5_H
#define ASB_STAGE5_H

#include <stdio.h>
#include "asb_goal.h"
#include "asb_fleet.h"
#include "asb_proof.h"
#include "asb_habits.h"
#include "asb_unusual.h"

#ifndef ASB_S5_SUMMARY
#define ASB_S5_SUMMARY "/dev/.asb/smart_goal.txt"
#endif
#define ASB_S5_SUM_S 60

static long g_s5_sum_ts = 0;
static int  g_s5_morning_window = 0, g_s5_night_ready = 0, g_s5_wake_min = -1;
static int  g_s5_cfg_proof = 1, g_s5_cfg_unusual = 1, g_s5_cfg_morning = 1, g_s5_goal_prev = -1000;

static void asb_s5_budget_line(FILE *f) {
    fprintf(f, "budget|source=%s|need_min=%d|left_min=%d|lean_x1000=%d|steps_up=%lu|steps_down=%lu|until=",
            g_bud_src_names[g_budget_src >= 0 && g_budget_src < 5 ? g_budget_src : 0], g_budget_need_min, g_budget_left_min,
            g_smart_budget_lean, g_budget_steps_up, g_budget_steps_down);
    if (g_budget_until_min >= 0) fprintf(f, "%02d:%02d", g_budget_until_min / 60, g_budget_until_min % 60); else fprintf(f, "off");
    fprintf(f, "|long_day_min=%d|check_s=%d\n", g_budget_long_day_min, ASB_SMART_BUDGET_STEP_S);
}

static int asb_s5_summary_write(long wall, int force) {
    if (g_goal != g_s5_goal_prev) { g_s5_goal_prev = g_goal; g_pf_sum_dirty = 1; }
    int dirty = g_pf_sum_dirty || g_hb_sum_dirty || g_un_sum_dirty;
    if (!force && (!dirty || (g_s5_sum_ts && wall - g_s5_sum_ts < ASB_S5_SUM_S && wall >= g_s5_sum_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_S5_SUMMARY);
    FILE *f = fopen(tmp, "w");
    if (!f) return -1;
    fprintf(f, "# Smart V8 stage 5: goal and proof\nat=%ld\n", wall);
    asb_proof_line(f, g_s5_cfg_proof);
    asb_goal_line(f);
    asb_fleet_line(f);
    asb_hb_lines(f, wall);
    asb_hb_morning_line(f, g_s5_night_ready, g_s5_wake_min, g_s5_morning_window);
    fprintf(f, "morning_cfg|level=%d\n", g_s5_cfg_morning);
    asb_un_lines(f, g_s5_cfg_unusual);
    asb_s5_budget_line(f);
    int ok = !ferror(f);
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_S5_SUMMARY) != 0) { remove(tmp); return -1; }
    g_pf_sum_dirty = g_hb_sum_dirty = g_un_sum_dirty = 0;
    g_s5_sum_ts = wall;
    return 1;
}

static void asb_s5_state(FILE *f) {
    asb_goal_state(f);
    asb_fleet_state(f);
    asb_proof_state(f);
    asb_hb_state(f);
    asb_un_state(f);
    fprintf(f, "budget_source=%s\nbudget_lean_x1000=%d\nbudget_need_min=%d\nbudget_left_min=%d\nmorning_window=%d\n",
            g_bud_src_names[g_budget_src >= 0 && g_budget_src < 5 ? g_budget_src : 0], g_smart_budget_lean,
            g_budget_need_min, g_budget_left_min, g_s5_morning_window);
}

static void asb_s5_shutdown(long wall) {
    asb_proof_save(wall, 1);
    asb_hb_save(wall, 1);
    asb_un_save(wall, 1);
    asb_s5_summary_write(wall, 1);
}

#endif
