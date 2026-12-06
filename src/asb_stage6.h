/* Smart V8 stage 6 "games, heat, kernel": one summary for the sustainable point of each game and
 * the thermal budget (A6/R10, A7, asb_thermal.h) and the kernel and memory levers (T6 night zram
 * recompression, T7 cached processes by RAM, T10 warm start by prediction, asb_memnight.h).
 * /dev/.asb/smart_heat.txt is what asbdiag, the WebUI and the desk read; it is rewritten when
 * something changed, at most every ASB_S6_SUM_S. */
#ifndef ASB_STAGE6_H
#define ASB_STAGE6_H

#include <stdio.h>
#include "asb_thermal.h"
#include "asb_memnight.h"

#ifndef ASB_S6_SUMMARY
#define ASB_S6_SUMMARY "/dev/.asb/smart_heat.txt"
#endif
#define ASB_S6_SUM_S 60

static long g_s6_sum_ts = 0;

static int asb_s6_summary_write(long wall, int force) {
    int dirty = g_th_sum_dirty || g_mn_sum_dirty;
    if (!force && (!dirty || (g_s6_sum_ts && wall - g_s6_sum_ts < ASB_S6_SUM_S && wall >= g_s6_sum_ts))) return 0;
    char tmp[256];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_S6_SUMMARY);
    FILE *f = fopen(tmp, "w");
    if (!f) return -1;
    fprintf(f, "# Smart V8 stage 6: games, heat, kernel\nat=%ld\n", wall);
    asb_th_lines(f, wall);
    asb_mn_lines(f, wall);
    int ok = !ferror(f);
    if (fclose(f) != 0) ok = 0;
    if (!ok || rename(tmp, ASB_S6_SUMMARY) != 0) { remove(tmp); return -1; }
    g_th_sum_dirty = g_mn_sum_dirty = 0;
    g_s6_sum_ts = wall;
    return 1;
}

static void asb_s6_state(FILE *f) {
    asb_th_state(f);
    asb_mn_state(f);
}

static void asb_s6_shutdown(long wall) {
    if (!g_th_loaded && !g_mn_loaded) return;
    asb_th_save(wall, 1);
    asb_mn_save(wall, 1);
    asb_s6_summary_write(wall, 1);
}

#endif
