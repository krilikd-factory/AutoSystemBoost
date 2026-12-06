/* Smart V8 stage 5 (U11): the fleet's hints order the lab's trials - and do nothing else.
 *
 * runtime/asb_evolution_fleet.tsv (E21) carries, per stack (model/SDK/kernel major.minor/kernel
 * kind k or s), per model (MODEL/x/x/x with x = *) and for the whole fleet (x/x/x/x), how often
 * each knob won and lost on other phones:
 *   hint|<stack>|knob|arm|reports=|wins=|losses=|median_gain_x1000=|rank=
 * The Evolution night (asb_evolution_night.sh, _order) already uses it for its own queue. Here the
 * governor's lab uses the same file for the order of its own trials on this phone:
 *   rank 2  won on this model or this exact stack (more wins than losses there): tried first;
 *   rank 1  won somewhere in the fleet: before the knobs nobody knows;
 *   rank 0  no hint;
 *   rank -1 won nowhere (the fleet line has ASB_FLEET_NOWHERE_REPORTS reports or more and no win,
 *           and no line for this model or stack has one): postponed behind the others.
 * A hint never applies a value: every knob still starts from its default, every setting still has
 * to win here, on this phone's own pairs, by the same rules (two phones of one model already
 * disagree - see the README). The screen-off queue (U6) gives the lab's screen-off knob a larger
 * share when the fleet says it won here and a smaller one when it won nowhere. */
#ifndef ASB_FLEET_H
#define ASB_FLEET_H

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef ASB_FLEET_FILE
#define ASB_FLEET_FILE "/data/adb/modules/AutoSystemBoost/runtime/asb_evolution_fleet.tsv"
#endif
#define ASB_FLEET_KNOBS            16
#define ASB_FLEET_NOWHERE_REPORTS  5

typedef struct { char knob[24]; int rank, here_w, here_l, all_w, all_l, all_n; } asb_fleet_k_t;
static asb_fleet_k_t g_fleet[ASB_FLEET_KNOBS];
static int  g_fleet_n = 0, g_fleet_loaded = 0, g_fleet_hints = 0;
static int  g_fleet_match = 0;          /* 0 none, 1 the fleet line only, 2 this model, 3 this stack */
static unsigned long g_fleet_first = 0, g_fleet_later = 0;   /* picks the hints moved */

static asb_fleet_k_t *asb_fleet_slot(const char *knob) {
    for (int i = 0; i < g_fleet_n; i++) if (!strcmp(g_fleet[i].knob, knob)) return &g_fleet[i];
    if (g_fleet_n >= ASB_FLEET_KNOBS) return NULL;
    asb_fleet_k_t *k = &g_fleet[g_fleet_n++];
    memset(k, 0, sizeof(*k));
    snprintf(k->knob, sizeof(k->knob), "%.23s", knob);
    return k;
}
static long asb_fleet_field(const char *line, const char *key) {
    const char *p = strstr(line, key);
    return p ? atol(p + strlen(key)) : 0;
}

/* stack: "MODEL/SDK/KVER/k" or ".../s", as asb_evolution_night.sh's _stack prints it ("?" where unknown). */
static void asb_fleet_load(const char *path, const char *stack) {
    g_fleet_loaded = 1; g_fleet_n = 0; g_fleet_hints = 0; g_fleet_match = 0;
    FILE *f = fopen(path ? path : ASB_FLEET_FILE, "r");
    if (!f) return;
    char model[64] = "?", line[320];
    if (stack && *stack) {
        snprintf(model, sizeof(model), "%.63s", stack);
        char *sl = strchr(model, '/');
        if (sl) snprintf(sl, sizeof(model) - (size_t)(sl - model), "/*/*/*");
    }
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "hint|", 5)) continue;
        char st[80] = "", kb[24] = "";
        if (sscanf(line + 5, "%79[^|]|%23[^|]|", st, kb) != 2) continue;
        g_fleet_hints++;
        int all = !strcmp(st, "*/*/*/*");
        int here = (stack && *stack && !strcmp(st, stack)) ? 3 : (!strcmp(st, model) ? 2 : 0);
        if (!all && !here) continue;
        asb_fleet_k_t *k = asb_fleet_slot(kb);
        if (!k) continue;
        long w = asb_fleet_field(line, "|wins="), l = asb_fleet_field(line, "|losses="), n = asb_fleet_field(line, "|reports=");
        if (all) { k->all_w = (int)w; k->all_l = (int)l; k->all_n = (int)n; if (g_fleet_match < 1) g_fleet_match = 1; }
        else { k->here_w += (int)w; k->here_l += (int)l; if (here > g_fleet_match) g_fleet_match = here; }
    }
    fclose(f);
    for (int i = 0; i < g_fleet_n; i++) {
        asb_fleet_k_t *k = &g_fleet[i];
        if (k->here_w > 0 && k->here_w > k->here_l) k->rank = 2;
        else if (k->all_w > 0 && k->all_w > k->all_l) k->rank = 1;
        else if (k->here_w == 0 && k->all_w == 0 && k->all_n >= ASB_FLEET_NOWHERE_REPORTS) k->rank = -1;
        else k->rank = 0;
    }
}

static int asb_fleet_rank(const char *knob) {
    if (!knob) return 0;
    for (int i = 0; i < g_fleet_n; i++) if (!strcmp(g_fleet[i].knob, knob)) return g_fleet[i].rank;
    return 0;
}

static void asb_fleet_state(FILE *f) {
    static const char *const m[4] = { "none", "fleet", "model", "stack" };
    fprintf(f, "fleet_hints=%d\nfleet_match=%s\nfleet_moved_first=%lu\nfleet_moved_later=%lu\n",
            g_fleet_hints, m[g_fleet_match & 3], g_fleet_first, g_fleet_later);
}
static void asb_fleet_line(FILE *f) {
    static const char *const m[4] = { "none", "fleet", "model", "stack" };
    char first[160] = "", later[160] = "";
    for (int i = 0; i < g_fleet_n; i++) {
        char *d = g_fleet[i].rank > 0 ? first : (g_fleet[i].rank < 0 ? later : NULL);
        if (!d) continue;
        size_t L = strlen(d);
        if (L + sizeof(g_fleet[i].knob) + 1 >= 160) continue;      /* full: the rest is left out */
        if (L) d[L++] = ',';
        memcpy(d + L, g_fleet[i].knob, strnlen(g_fleet[i].knob, sizeof(g_fleet[i].knob) - 1));
        d[L + strnlen(g_fleet[i].knob, sizeof(g_fleet[i].knob) - 1)] = 0;
    }
    fprintf(f, "fleet|hints=%d|match=%s|first=%s|later=%s|moved_first=%lu|moved_later=%lu|rule=order_only_never_applied\n",
            g_fleet_hints, m[g_fleet_match & 3], first[0] ? first : "-", later[0] ? later : "-", g_fleet_first, g_fleet_later);
}

#endif
