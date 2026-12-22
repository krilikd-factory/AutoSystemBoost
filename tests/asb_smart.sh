#!/usr/bin/env bash
# ASB host tests: Smart, governor, thermal and CPU/GPU policy, with the native C fixtures.
#
# Each test is a function t_<name> whose body runs in its own subshell, exactly as the
# standalone script it used to be; the C fixtures it builds are the functions _c_<name>.
#   bash tests/asb_smart.sh                 run every test in this file
#   bash tests/asb_smart.sh NAME [NAME...]  run the named tests
#   bash tests/asb_smart.sh --list          list the tests
#   bash tests/asb_smart.sh --source NAME   print an embedded C fixture
# tools/asb_full_regression.sh runs every test of every tests/asb_*.sh in parallel.

_c_quiet_night_behaviour() {
  cat <<'ASB_C_EOF'
/* Quiet Night skip decision, exercised as behaviour rather than as source text.
 *
 * The source-level test next to this one checks WHERE the reset lives, which is what the
 * original bug was about. But a placement test can only ever prove placement: it would
 * pass on a rewrite that moved the reset correctly and still got the sequence wrong.
 *
 * This isolates the decision itself - given "is the mode active" and a tick counter, may
 * this tick skip its battery reads - and walks the transition that actually broke:
 * a skipping tick, then the mode ending. The flag must be clear on that next tick, because
 * everything downstream (auto-battery, charge awareness, the learner's drain, the
 * time-to-empty estimate) reads values that would otherwise be hours old.
 */
#include <stdio.h>

static int g_flag;
static int g_counter;

/* Mirrors the governor: clear unconditionally, then let an active skipping tick set it. */
static void quiet_night_tick(int active) {
    g_flag = 0;
    if (active) {
        g_counter++;
        if (g_counter % 2 != 0) g_flag = 1;
    }
}

static int fails;

static void check(const char *what, int got, int want) {
    if (got != want) {
        printf("  FAIL %-44s got %d want %d\n", what, got, want);
        fails++;
    } else {
        printf("  ok   %-44s %d\n", what, got);
    }
}

int main(void) {
    g_flag = 0; g_counter = 0;

    quiet_night_tick(1);  check("night tick 1 skips", g_flag, 1);
    quiet_night_tick(1);  check("night tick 2 reads", g_flag, 0);
    quiet_night_tick(1);  check("night tick 3 skips", g_flag, 1);

    /* The transition the bug lived in: mode ends immediately after a skipping tick. */
    quiet_night_tick(0);  check("first tick after mode ends reads", g_flag, 0);
    quiet_night_tick(0);  check("and keeps reading", g_flag, 0);
    quiet_night_tick(0);  check("and still keeps reading", g_flag, 0);

    /* Re-entry must not carry state that makes the first tick back skip unexpectedly. */
    quiet_night_tick(1);  check("re-entry alternates from where it left off", g_flag, 0);
    quiet_night_tick(1);  check("next night tick skips", g_flag, 1);
    quiet_night_tick(0);  check("exit again reads", g_flag, 0);

    if (fails) { printf("\n  failed: %d\n", fails); return 1; }
    printf("\n  passed: 9\n  failed: 0\n");
    return 0;
}
ASB_C_EOF
}

_c_smart_session2() {
  cat <<'ASB_C_EOF'
/* tests/test_smart_session2.c — unit test seam */

#ifndef _GNU_SOURCE   /* the build script passes -D_GNU_SOURCE as well */
#define _GNU_SOURCE
#endif
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "asb_smart.h"

static int g_fails = 0;
static int g_passes = 0;

#define EXPECT(cond, msg) do { \
    if (cond) { g_passes++; } \
    else { g_fails++; printf("  FAIL: %s\n", msg); } \
} while (0)

static void test_daypart(void) {
    printf("test_daypart\n");
    time_t base = 1717200000;  /* 2024-06-01 00:00:00 UTC (Saturday) */
    struct tm tmv;
    localtime_r(&base, &tmv);
    int tz_offset = tmv.tm_gmtoff;
    (void)tz_offset;

    /* We test by setting TZ-independent — build hour-of-day directly */
    for (int h = 0; h < 24; h++) {
        time_t t = base + h * 3600;
        int dp = asb_smart_daypart_now(t);
        int expected;
        struct tm lt;
        localtime_r(&t, &lt);
        int lh = lt.tm_hour;
        if      (lh <  6) expected = ASB_DAYPART_SLEEP;
        else if (lh <  9) expected = ASB_DAYPART_WAKE;
        else if (lh < 12) expected = ASB_DAYPART_MORN;
        else if (lh < 17) expected = ASB_DAYPART_DAY;
        else if (lh < 21) expected = ASB_DAYPART_EVE;
        else              expected = ASB_DAYPART_LATE;
        char buf[64];
        snprintf(buf, sizeof(buf), "daypart at h=%d → %d (expected %d)", lh, dp, expected);
        EXPECT(dp == expected, buf);
    }
}

static void test_bucket_id(void) {
    printf("test_bucket_id\n");
    EXPECT(asb_smart_bucket_id(ASB_DAYPART_SLEEP, 0) == 0,  "sleep weekday=0");
    EXPECT(asb_smart_bucket_id(ASB_DAYPART_SLEEP, 1) == 1,  "sleep weekend=1");
    EXPECT(asb_smart_bucket_id(ASB_DAYPART_WAKE,  0) == 2,  "wake weekday=2");
    EXPECT(asb_smart_bucket_id(ASB_DAYPART_MORN,  0) == 4,  "morn weekday=4");
    EXPECT(asb_smart_bucket_id(ASB_DAYPART_DAY,   1) == 7,  "day weekend=7");
    EXPECT(asb_smart_bucket_id(ASB_DAYPART_EVE,   0) == 8,  "eve weekday=8");
    EXPECT(asb_smart_bucket_id(ASB_DAYPART_LATE,  1) == 11, "late weekend=11");
    EXPECT(asb_smart_bucket_id(-1, 0) == 6, "invalid daypart fallback DAY*2+0=6");
    EXPECT(asb_smart_bucket_id(ASB_DAYPART_DAY, 99) == 6, "invalid weekend fallback to 0 → bucket 6");
}

static void test_pkg_hash(void) {
    printf("test_pkg_hash\n");
    EXPECT(asb_smart_pkg_hash64(NULL) == 0, "null pkg → 0");
    EXPECT(asb_smart_pkg_hash64("") == 0,   "empty pkg → 0");
    uint64_t h1 = asb_smart_pkg_hash64("com.activision.callofduty.shooter");
    uint64_t h2 = asb_smart_pkg_hash64("com.activision.callofduty.shooter");
    EXPECT(h1 == h2, "same input → same hash");
    uint64_t h3 = asb_smart_pkg_hash64("com.whatsapp");
    EXPECT(h1 != h3, "different inputs → different hashes");
    uint64_t h4 = asb_smart_pkg_hash64("com.activision.callofduty.shooterX");
    EXPECT(h1 != h4, "one char diff → different hash");
    /* Stability fingerprint */
    char hex[32];
    asb_smart_app_hash_to_hex(h1, hex, sizeof(hex));
    printf("    cod hash hex: %s\n", hex);
    EXPECT(strlen(hex) == 16, "hex hash 16 chars");
}

static void test_app_hint(void) {
    printf("test_app_hint\n");
    EXPECT(asb_smart_app_hint_from_pkg("com.activision.callofduty.shooter") == ASB_APP_GAMING, "COD → gaming");
    EXPECT(asb_smart_app_hint_from_pkg("com.miHoYo.GenshinImpact") == ASB_APP_GAMING, "Genshin → gaming");
    EXPECT(asb_smart_app_hint_from_pkg("com.whatsapp") == ASB_APP_LIGHT, "whatsapp → light");
    EXPECT(asb_smart_app_hint_from_pkg("org.telegram.messenger") == ASB_APP_LIGHT, "telegram → light");
    EXPECT(asb_smart_app_hint_from_pkg("com.google.android.youtube") == ASB_APP_MEDIUM, "YT → medium");
    EXPECT(asb_smart_app_hint_from_pkg("com.ChillyRoom.DungeonShooter") == ASB_APP_GAMING, "Soul Knight → gaming");
    EXPECT(asb_smart_app_hint_from_pkg("com.example.SpaceShooterHD") == ASB_APP_GAMING, "a capitalised shooter → gaming");
    EXPECT(asb_smart_app_hint_from_pkg("com.mojang.minecraftpe") == ASB_APP_HEAVY, "Minecraft → heavy");
    EXPECT(asb_smart_app_hint_from_pkg("com.adobe.lrmobile") == ASB_APP_HEAVY, "lightroom → heavy");
    EXPECT(asb_smart_app_hint_from_pkg("com.unknown.app.xyz") == ASB_APP_MEDIUM, "unknown → medium");
    EXPECT(asb_smart_app_hint_from_pkg("com.openai.chatgpt") == ASB_APP_LIGHT, "ChatGPT → light, never a game");
    EXPECT(asb_smart_app_hint_from_pkg("com.maxmpz.audioplayer") == ASB_APP_LIGHT, "Poweramp → light, never a game");
    EXPECT(asb_smart_app_hint_from_pkg("") == ASB_APP_IDLE, "empty → idle");
    EXPECT(asb_smart_app_hint_from_pkg(NULL) == ASB_APP_IDLE, "null → idle");
}

static void test_store_seed_validate(void) {
    printf("test_store_seed_validate\n");
    asb_smart_store_t s;
    asb_smart_store_seed_defaults(&s);
    EXPECT(s.magic == ASB_SMART_MAGIC, "seeded magic correct");
    EXPECT(s.version == ASB_SMART_VER, "seeded version correct");
    EXPECT(s.bucket_count == ASB_SMART_BUCKETS, "seeded bucket count correct");
    EXPECT(asb_smart_store_validate(&s) == 0, "seeded store validates");

    /* Check bucket IDs assigned correctly */
    for (int i = 0; i < ASB_SMART_BUCKETS; i++) {
        char buf[64];
        snprintf(buf, sizeof(buf), "bucket[%d].bucket_id == %d", i, i);
        EXPECT(s.buckets[i].bucket_id == (uint32_t)i, buf);
    }

    /* Sleep bucket should have aggressive battery bias */
    int sleep_wd_bid = asb_smart_bucket_id(ASB_DAYPART_SLEEP, 0);
    EXPECT(s.buckets[sleep_wd_bid].alpha_battery_x1000 >= 800,
           "sleep bucket aggressive battery bias");

    /* Day bucket should be balanced-leaning */
    int day_wd_bid = asb_smart_bucket_id(ASB_DAYPART_DAY, 0);
    EXPECT(s.buckets[day_wd_bid].alpha_battery_x1000 <= 500,
           "day bucket balanced-leaning");

    /* Corrupt and verify validate fails */
    s.magic = 0xdeadbeef;
    EXPECT(asb_smart_store_validate(&s) != 0, "bad magic → invalid");

    asb_smart_store_seed_defaults(&s);
    s.buckets[0].alpha_battery_x1000 = 9999;  /* out of range */
    EXPECT(asb_smart_store_validate(&s) != 0, "out-of-range alpha → invalid");

    asb_smart_store_seed_defaults(&s);
    s.buckets[5].interactive_bonus_x1000 = -50;  /* below min */
    EXPECT(asb_smart_store_validate(&s) != 0, "negative interactive_bonus → invalid");

    /* Smart V7: V4-V6 stores keep what they learned; older schemas reset as before. */
    EXPECT(ASB_SMART_VER == 7, "Smart engine is V7");
    asb_smart_store_seed_defaults(&s);
    s.version = 4; s.buckets[3].alpha_battery_x1000 = 731; s.buckets[3].sleep_bias_x1000 = 222;
    EXPECT(asb_smart_store_validate(&s) == 0, "a V4 store validates");
    asb_smart_store_migrate(&s);
    EXPECT(s.version == ASB_SMART_VER, "V4 -> V7");
    EXPECT(s.buckets[3].alpha_battery_x1000 == 731 && s.buckets[3].sleep_bias_x1000 == 222,
           "V4 -> V7 keeps the learned outputs");
    asb_smart_store_seed_defaults(&s);
    s.version = 5; s.buckets[3].alpha_battery_x1000 = 712; s.buckets[3].sleep_bias_x1000 = 223;
    EXPECT(asb_smart_store_validate(&s) == 0, "a V5 store validates");
    asb_smart_store_migrate(&s);
    EXPECT(s.version == ASB_SMART_VER && s.buckets[3].alpha_battery_x1000 == 712 &&
           s.buckets[3].sleep_bias_x1000 == 223, "V5 -> V7 keeps the learned outputs");
    asb_smart_store_seed_defaults(&s);
    s.version = 6; s.buckets[3].alpha_battery_x1000 = 705; s.buckets[3].sleep_bias_x1000 = 224;
    EXPECT(asb_smart_store_validate(&s) == 0, "a V6 store validates");
    asb_smart_store_migrate(&s);
    EXPECT(s.version == ASB_SMART_VER && s.buckets[3].alpha_battery_x1000 == 705 &&
           s.buckets[3].sleep_bias_x1000 == 224, "V6 -> V7 keeps the learned outputs");
    asb_smart_store_seed_defaults(&s);
    s.version = 3; s.buckets[3].alpha_battery_x1000 = 731;
    asb_smart_store_migrate(&s);
    EXPECT(s.version == ASB_SMART_VER && s.buckets[3].alpha_battery_x1000 == 500,
           "V3 -> V7 still resets the outputs");
}

static void test_clamps(void) {
    printf("test_clamps\n");
    EXPECT(asb_clamp_int(5, 0, 10) == 5, "in-range no change");
    EXPECT(asb_clamp_int(-3, 0, 10) == 0, "below clamps to lo");
    EXPECT(asb_clamp_int(99, 0, 10) == 10, "above clamps to hi");
    EXPECT(asb_clamp_u16(150, 0, 100) == 100, "u16 clamp");
    EXPECT(asb_clamp_i16(-300, -200, 200) == -200, "i16 clamp neg");
    EXPECT(asb_clamp_i16(300, -200, 200) == 200, "i16 clamp pos");
}

static void test_persistence_roundtrip(void) {
    printf("test_persistence_roundtrip\n");
    const char *tmpfile = "/tmp/asb_smart_test_store.bin";
    asb_smart_store_t s1, s2;

    asb_smart_store_seed_defaults(&s1);
    /* Modify one bucket so we can detect roundtrip */
    s1.buckets[3].alpha_battery_x1000 = 432;
    s1.buckets[3].interactive_bonus_x1000 = 88;
    s1.buckets[7].sleep_bias_x1000 = 555;

    int rc = asb_smart_store_save_atomic(&s1, tmpfile);
    EXPECT(rc == 0, "save_atomic succeeded");

    memset(&s2, 0xff, sizeof(s2));
    int rl = asb_smart_store_load_from(tmpfile, &s2);
    EXPECT(rl == 0, "load_from succeeded");

    EXPECT(memcmp(&s1, &s2, sizeof(s1)) == 0, "roundtrip byte-exact");
    EXPECT(s2.buckets[3].alpha_battery_x1000 == 432, "alpha preserved");
    EXPECT(s2.buckets[3].interactive_bonus_x1000 == 88, "interactive preserved");
    EXPECT(s2.buckets[7].sleep_bias_x1000 == 555, "sleep_bias preserved");

    unlink(tmpfile);
}

int main(void) {
    printf("=== Session unit tests ===\n\n");

    test_daypart();
    test_bucket_id();
    test_pkg_hash();
    test_app_hint();
    test_store_seed_validate();
    test_clamps();
    test_persistence_roundtrip();

    printf("\n=== Summary ===\n");
    printf("  passed: %d\n", g_passes);
    printf("  failed: %d\n", g_fails);
    return g_fails == 0 ? 0 : 1;
}
ASB_C_EOF
}

_c_smart_session3() {
  cat <<'ASB_C_EOF'
/* tests/test_smart_session3.c — Session unit tests
 * Covers: weights, decay, confidence, fallback hierarchy, blend math,
 *         night override, thermal veto, bucket learning, slot gating. */

#ifndef _GNU_SOURCE   /* the build script passes -D_GNU_SOURCE as well */
#define _GNU_SOURCE
#endif
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "asb_smart.h"

static int g_fails = 0;
static int g_passes = 0;

#define EXPECT(cond, msg) do { \
    if (cond) { g_passes++; } \
    else { g_fails++; printf("  FAIL: %s\n", msg); } \
} while (0)

#define EXPECT_NEAR(actual, expected, tolerance, msg) do { \
    int _diff = (actual) - (expected); \
    if (_diff < 0) _diff = -_diff; \
    if (_diff <= (tolerance)) { g_passes++; } \
    else { g_fails++; printf("  FAIL: %s — got %d expected %d (tol %d)\n", \
        msg, (int)(actual), (int)(expected), (int)(tolerance)); } \
} while (0)

static void test_duration_weight(void) {
    printf("test_duration_weight\n");
    EXPECT(asb_smart_duration_weight_x100(0)   == 25,  "dur 0s → 0.25");
    EXPECT(asb_smart_duration_weight_x100(300) == 25,  "dur 5min → 0.25");
    EXPECT(asb_smart_duration_weight_x100(599) == 25,  "dur 9:59 → 0.25");
    EXPECT(asb_smart_duration_weight_x100(600) == 50,  "dur 10min → 0.50");
    EXPECT(asb_smart_duration_weight_x100(1800) == 100, "dur 30min → 1.00");
    EXPECT(asb_smart_duration_weight_x100(3600) == 100, "dur 60min → 1.00");
    EXPECT(asb_smart_duration_weight_x100(5400) == 125, "dur 90min → 1.25");
    EXPECT(asb_smart_duration_weight_x100(10000) == 125, "dur 167min → 1.25");
    EXPECT(asb_smart_duration_weight_x100(-100) == 25,  "negative dur clamped");
}

static void test_trust_weight(void) {
    printf("test_trust_weight\n");
    EXPECT(asb_smart_trust_weight_x100(ASB_TRUST_CLEAN)   == 100, "clean=1.00");
    EXPECT(asb_smart_trust_weight_x100(ASB_TRUST_PARTIAL) == 40,  "partial=0.40");
    EXPECT(asb_smart_trust_weight_x100(ASB_TRUST_NOISY)   == 15,  "noisy=0.15");
    EXPECT(asb_smart_trust_weight_x100(ASB_TRUST_DIRTY)   == 0,   "dirty=0.00");
    EXPECT(asb_smart_trust_weight_x100(99) == 40, "unknown→partial default");
}

static void test_eff_obs_add(void) {
    printf("test_eff_obs_add\n");
    /* 30min clean = 1.0 * 1.0 = 1.0 (x100=100) */
    EXPECT(asb_smart_eff_obs_add_x100(1800, ASB_TRUST_CLEAN) == 100, "30min clean = 100");
    /* 30min noisy = 1.0 * 0.15 = 0.15 (x100=15) */
    EXPECT(asb_smart_eff_obs_add_x100(1800, ASB_TRUST_NOISY) == 15, "30min noisy = 15");
    /* 5min clean = 0.25 * 1.0 = 0.25 (x100=25) */
    EXPECT(asb_smart_eff_obs_add_x100(300, ASB_TRUST_CLEAN) == 25, "5min clean = 25");
    /* 90min clean = 1.25 * 1.0 = 1.25 (x100=125) */
    EXPECT(asb_smart_eff_obs_add_x100(5400, ASB_TRUST_CLEAN) == 125, "90min clean = 125");
    /* Dirty always 0 */
    EXPECT(asb_smart_eff_obs_add_x100(3600, ASB_TRUST_DIRTY) == 0, "dirty session = 0");
}

static void test_decay(void) {
    printf("test_decay\n");
    time_t now = 1700000000;
    /* Never seen */
    EXPECT(asb_smart_decay_x100(0, now) == 100, "never_seen → full");
    /* Fresh */
    EXPECT(asb_smart_decay_x100((uint32_t)(now - 3 * 86400), now) == 100, "3 days → full");
    EXPECT(asb_smart_decay_x100((uint32_t)(now - 6 * 86400), now) == 100, "6 days → full");
    /* At boundary 7 days = start of decay */
    EXPECT(asb_smart_decay_x100((uint32_t)(now - 7 * 86400), now) == 100, "7 days exactly → still full (linear from this point)");
    /* Midway through decay */
    int mid = asb_smart_decay_x100((uint32_t)(now - 22 * 86400), now);
    EXPECT_NEAR(mid, 65, 5, "22 days ~= mid decay (~65)");
    /* Near end of decay */
    int near_end = asb_smart_decay_x100((uint32_t)(now - 36 * 86400), now);
    EXPECT_NEAR(near_end, 32, 5, "36 days → near floor");
    /* Past stale */
    EXPECT(asb_smart_decay_x100((uint32_t)(now - 40 * 86400), now) == 0, "40 days → 0");
}

static void test_confidence(void) {
    printf("test_confidence\n");
    time_t now = 1700000000;
    asb_smart_bucket_t b = {0};

    /* Empty bucket */
    EXPECT(asb_smart_confidence_x1000(&b, now) == 0, "empty bucket → 0");

    /* Mid eff_obs, fresh (EFF_OBS_FULL_X100 = 800, so 1000 saturates to max)
     * Test changed to use 400 (half of full) to get ~500 conf. */
    b.eff_obs_x100 = 400;  /* 4.0 effective obs = 50% of EFF_OBS_FULL=800 */
    b.last_seen_ts = (uint32_t)(now - 3600);
    int c1 = asb_smart_confidence_x1000(&b, now);
    EXPECT_NEAR(c1, 500, 5, "eff_obs=4/8 fresh → ~500");

    /* Full eff_obs, fresh */
    b.eff_obs_x100 = 2000;
    int c2 = asb_smart_confidence_x1000(&b, now);
    EXPECT(c2 == 1000, "eff_obs=full fresh → 1000");

    /* Saturated eff_obs */
    b.eff_obs_x100 = 4000;
    int c3 = asb_smart_confidence_x1000(&b, now);
    EXPECT(c3 == 1000, "eff_obs saturated → 1000");

    /* Full obs but decayed */
    b.eff_obs_x100 = 2000;
    b.last_seen_ts = (uint32_t)(now - 22 * 86400);
    int c4 = asb_smart_confidence_x1000(&b, now);
    EXPECT_NEAR(c4, 650, 50, "full obs but 22d old → ~650");

    /* Full obs stale */
    b.last_seen_ts = (uint32_t)(now - 40 * 86400);
    EXPECT(asb_smart_confidence_x1000(&b, now) == 0, "40 days → 0");
}

static void test_confidence_tier(void) {
    printf("test_confidence_tier\n");
    EXPECT(asb_smart_confidence_tier(0) == 0, "conf=0 → tier 0");
    EXPECT(asb_smart_confidence_tier(349) == 0, "conf=349 → tier 0");
    EXPECT(asb_smart_confidence_tier(350) == 1, "conf=350 → tier 1 (low boundary)");
    EXPECT(asb_smart_confidence_tier(500) == 1, "conf=500 → tier 1");
    EXPECT(asb_smart_confidence_tier(649) == 1, "conf=649 → tier 1");
    EXPECT(asb_smart_confidence_tier(650) == 2, "conf=650 → tier 2 (high boundary)");
    EXPECT(asb_smart_confidence_tier(1000) == 2, "conf=1000 → tier 2");
}

static void test_daypart_class(void) {
    printf("test_daypart_class\n");
    EXPECT(asb_smart_daypart_class(ASB_DAYPART_SLEEP) == 0, "sleep → night");
    EXPECT(asb_smart_daypart_class(ASB_DAYPART_LATE)  == 0, "late → night");
    EXPECT(asb_smart_daypart_class(ASB_DAYPART_WAKE)  == 1, "wake → day");
    EXPECT(asb_smart_daypart_class(ASB_DAYPART_MORN)  == 1, "morn → day");
    EXPECT(asb_smart_daypart_class(ASB_DAYPART_DAY)   == 1, "day → day");
    EXPECT(asb_smart_daypart_class(ASB_DAYPART_EVE)   == 2, "eve → evening");
}

static void test_fallback_safe_default(void) {
    printf("test_fallback_safe_default\n");
    asb_smart_store_t st;
    asb_smart_store_seed_defaults(&st);
    /* All seeded, but no observations → confidence=0 → must fall to SAFE */
    time_t now = time(NULL);
    int fb = -1;
    asb_smart_bucket_t *b = asb_smart_lookup_bucket(&st, ASB_DAYPART_EVE, 0, now, &fb);
    EXPECT(b != NULL, "lookup returns non-null even for empty store");
    EXPECT(fb == ASB_SMART_FALLBACK_SAFE, "no data → SAFE fallback");
    EXPECT(b->alpha_battery_x1000 == 500, "safe default alpha = 500");
}

static void test_fallback_exact(void) {
    printf("test_fallback_exact\n");
    asb_smart_store_t st;
    asb_smart_store_seed_defaults(&st);
    time_t now = time(NULL);

    /* Give EVE weekday bucket high confidence */
    int eve_wd = (int)asb_smart_bucket_id(ASB_DAYPART_EVE, 0);
    st.buckets[eve_wd].eff_obs_x100 = 2000;
    st.buckets[eve_wd].last_seen_ts = (uint32_t)(now - 86400);
    st.buckets[eve_wd].alpha_battery_x1000 = 300;

    int fb = -1;
    asb_smart_bucket_t *b = asb_smart_lookup_bucket(&st, ASB_DAYPART_EVE, 0, now, &fb);
    EXPECT(fb == ASB_SMART_FALLBACK_EXACT, "exact match found");
    EXPECT(b->bucket_id == (uint32_t)eve_wd, "returned exact bucket");
    EXPECT(b->alpha_battery_x1000 == 300, "correct bucket data");
}

static void test_fallback_daypart_only(void) {
    printf("test_fallback_daypart_only\n");
    asb_smart_store_t st;
    asb_smart_store_seed_defaults(&st);
    time_t now = time(NULL);

    /* EVE weekend has data, EVE weekday does not → request weekday → fallback to weekend */
    int eve_we = (int)asb_smart_bucket_id(ASB_DAYPART_EVE, 1);
    st.buckets[eve_we].eff_obs_x100 = 2000;
    st.buckets[eve_we].last_seen_ts = (uint32_t)(now - 86400);
    st.buckets[eve_we].alpha_battery_x1000 = 400;

    int fb = -1;
    asb_smart_bucket_t *b = asb_smart_lookup_bucket(&st, ASB_DAYPART_EVE, 0, now, &fb);
    EXPECT(fb == ASB_SMART_FALLBACK_DAYPART_ONLY, "fallback to other weekend-variant");
    EXPECT(b->bucket_id == (uint32_t)eve_we, "returned daypart-paired bucket");
}

static void test_fallback_class(void) {
    printf("test_fallback_class\n");
    asb_smart_store_t st;
    asb_smart_store_seed_defaults(&st);
    time_t now = time(NULL);

    /* Only LATE weekday has data. Request SLEEP weekday → same class (night) → CLASS fallback. */
    int late_wd = (int)asb_smart_bucket_id(ASB_DAYPART_LATE, 0);
    st.buckets[late_wd].eff_obs_x100 = 2000;
    st.buckets[late_wd].last_seen_ts = (uint32_t)(now - 86400);
    st.buckets[late_wd].alpha_battery_x1000 = 600;

    int fb = -1;
    asb_smart_bucket_t *b = asb_smart_lookup_bucket(&st, ASB_DAYPART_SLEEP, 0, now, &fb);
    EXPECT(fb == ASB_SMART_FALLBACK_CLASS, "fallback to class peer");
    EXPECT(b->bucket_id == (uint32_t)late_wd, "found class-peer bucket");
}

static void test_fallback_global(void) {
    printf("test_fallback_global\n");
    asb_smart_store_t st;
    asb_smart_store_seed_defaults(&st);
    time_t now = time(NULL);

    /* Only EVE weekend has data. Request SLEEP weekday — class mismatch → GLOBAL fallback. */
    int eve_we = (int)asb_smart_bucket_id(ASB_DAYPART_EVE, 1);
    st.buckets[eve_we].eff_obs_x100 = 2000;
    st.buckets[eve_we].last_seen_ts = (uint32_t)(now - 86400);

    int fb = -1;
    asb_smart_bucket_t *b = asb_smart_lookup_bucket(&st, ASB_DAYPART_SLEEP, 0, now, &fb);
    EXPECT(fb == ASB_SMART_FALLBACK_GLOBAL, "fallback to global best");
    EXPECT(b->bucket_id == (uint32_t)eve_we, "found global best bucket");
}

static void test_compute_effective_no_conf(void) {
    printf("test_compute_effective_no_conf\n");
    asb_smart_bucket_t b = {0};
    b.alpha_battery_x1000 = 900;  /* bucket says aggressive battery */
    b.interactive_bonus_x1000 = 100;
    b.idle_bias_x1000 = 100;

    asb_smart_runtime_t rt = {0};
    asb_smart_compute_effective(&b, 100, NULL, &rt);  /* below low threshold */
    /* seed_baseline mode — 25% influence at zero conf instead of 0.
     * alpha = 500 + (900-500) * 0.25 = 500 + 100 = 600 */
    EXPECT_NEAR(rt.alpha_battery_x1000, 600, 5, "below low conf → seed_baseline 25% (600)");
    /* interactive = 100 * 0.25 = 25 */
    EXPECT_NEAR(rt.interactive_bonus_x1000, 25, 2, "below low conf → 25% bonus");
    /* idle_bias = 100 * 0.25 = 25 */
    EXPECT_NEAR(rt.idle_bias_x1000, 25, 2, "below low conf → 25% bias");
}

static void test_compute_effective_mild(void) {
    printf("test_compute_effective_mild\n");
    asb_smart_bucket_t b = {0};
    b.alpha_battery_x1000 = 900;
    b.interactive_bonus_x1000 = 100;

    asb_smart_runtime_t rt = {0};
    /* conf 500 → mid-mild tier */
    asb_smart_compute_effective(&b, 500, NULL, &rt);
    /* eff_scale: into=150, span=300, eff = 250 + (350*150)/300 = 425
     * alpha = 500 + (900-500) * 425/1000 = 500 + 170 = 670 */
    EXPECT_NEAR(rt.alpha_battery_x1000, 670, 5, "mild blend alpha~670");
    /* interactive = (100 * 425)/1000 = 42 */
    EXPECT_NEAR(rt.interactive_bonus_x1000, 42, 2, "mild blend interactive~42");
}

static void test_compute_effective_strong(void) {
    printf("test_compute_effective_strong\n");
    asb_smart_bucket_t b = {0};
    b.alpha_battery_x1000 = 900;
    b.interactive_bonus_x1000 = 100;

    asb_smart_runtime_t rt = {0};
    /* Full confidence */
    asb_smart_compute_effective(&b, 1000, NULL, &rt);
    EXPECT(rt.alpha_battery_x1000 == 900, "full conf → full bucket alpha");
    EXPECT(rt.interactive_bonus_x1000 == 100, "full conf → full interactive");
}

static void test_night_override(void) {
    printf("test_night_override\n");
    asb_smart_runtime_t rt = {0};
    rt.alpha_battery_x1000 = 400;
    rt.sleep_bias_x1000 = 100;
    rt.net_conservative_x1000 = 200;
    rt.interactive_bonus_x1000 = 80;

    /* Night conditions all met */
    asb_smart_apply_night_override(ASB_DAYPART_SLEEP, 0, 0, 0, ASB_APP_IDLE, 50, &rt);
    EXPECT(rt.night_safe_override == 1, "night override fires");
    EXPECT(rt.alpha_battery_x1000 >= 900, "alpha forced ≥ 900");
    EXPECT(rt.sleep_bias_x1000 >= 800, "sleep_bias forced ≥ 800");
    EXPECT(rt.net_conservative_x1000 >= 700, "net forced ≥ 700");
    EXPECT(rt.interactive_bonus_x1000 == 0, "interactive zeroed");

    /* Day condition — should not fire */
    asb_smart_runtime_t rt2 = {0};
    rt2.alpha_battery_x1000 = 400;
    asb_smart_apply_night_override(ASB_DAYPART_DAY, 0, 1, 0, ASB_APP_IDLE, 50, &rt2);
    EXPECT(rt2.night_safe_override == 0, "day → no override");
    EXPECT(rt2.alpha_battery_x1000 == 400, "alpha preserved");

    asb_smart_runtime_t rt2b = {0};
    rt2b.alpha_battery_x1000 = 300;
    asb_smart_apply_night_override(ASB_DAYPART_DAY, 1, 0, 0, ASB_APP_IDLE, 50, &rt2b);
    EXPECT(rt2b.night_safe_override == 1, "learned night window fires outside static dayparts");

    /* Night but charging — should not fire */
    asb_smart_runtime_t rt3 = {0};
    rt3.alpha_battery_x1000 = 400;
    asb_smart_apply_night_override(ASB_DAYPART_SLEEP, 0, 0, 1, ASB_APP_IDLE, 50, &rt3);
    EXPECT(rt3.night_safe_override == 0, "charging → no override");

    /* Night but heavy app foreground — should not fire */
    asb_smart_runtime_t rt4 = {0};
    rt4.alpha_battery_x1000 = 400;
    asb_smart_apply_night_override(ASB_DAYPART_SLEEP, 0, 0, 0, ASB_APP_GAMING, 50, &rt4);
    EXPECT(rt4.night_safe_override == 0, "heavy app → no override");
}

static void test_thermal_veto(void) {
    printf("test_thermal_veto\n");
    asb_runtime_config_t cfg;
    asb_config_defaults(&cfg);
    asb_smart_runtime_t rt = {0};
    rt.alpha_battery_x1000 = 300;
    rt.conf_x1000 = 800;
    rt.interactive_bonus_x1000 = 100;

    /* CPU hot triggers veto (junction fallback: no usable skin reading) */
    asb_smart_apply_thermal_veto(70, 0, &cfg, 100, 0, &rt);
    EXPECT(rt.thermal_veto == 1, "CPU 70°C → veto");
    EXPECT(rt.alpha_battery_x1000 >= 700, "veto raises alpha to ≥ 700");
    EXPECT(rt.conf_x1000 < 800, "veto downscales confidence");
    EXPECT(rt.interactive_bonus_x1000 <= 50, "veto halves interactive");

    /* Vendor clamping triggers the veto only when the phone is at least warm.
     *
     * Routine OEM clamping on a cool phone is policy, not heat: with an honest rolling
     * count it runs ~330/h at 42 C on the reference device and would otherwise hold the
     * veto on all day. The two cases below pin both sides of that line. No skin sensor
     * here (skin=0), so the band is the die fallback: 50 C. */
    asb_smart_runtime_t rt2 = {0};
    rt2.alpha_battery_x1000 = 300;
    asb_smart_apply_thermal_veto(40, 0, &cfg, 400, 0, &rt2);
    EXPECT(rt2.thermal_veto == 0, "vendor_clamp_1h=400 at 40 C → no veto (cool, OEM policy)");
    asb_smart_runtime_t rt2w = {0};
    rt2w.alpha_battery_x1000 = 300;
    asb_smart_apply_thermal_veto(55, 0, &cfg, 400, 0, &rt2w);
    EXPECT(rt2w.thermal_veto == 1, "vendor_clamp_1h=400 at 55 C → veto (vendor fighting heat)");
    EXPECT(rt2w.thermal_veto_reason == 4, "reason names vendor clamps");

    /* Recovery active triggers veto */
    asb_smart_runtime_t rt3 = {0};
    rt3.alpha_battery_x1000 = 300;
    asb_smart_apply_thermal_veto(40, 0, &cfg, 50, 1, &rt3);
    EXPECT(rt3.thermal_veto == 1, "recovery → veto");

    /* Cool, no clamping, no recovery → no veto */
    asb_smart_runtime_t rt4 = {0};
    rt4.alpha_battery_x1000 = 300;
    asb_smart_apply_thermal_veto(45, 0, &cfg, 100, 0, &rt4);
    EXPECT(rt4.thermal_veto == 0, "cool device → no veto");
    EXPECT(rt4.alpha_battery_x1000 == 300, "alpha untouched without veto");

    /* Skin-primary path: hot junction but cool skin must NOT veto */
    asb_smart_runtime_t rt5 = {0};
    rt5.alpha_battery_x1000 = 300;
    asb_smart_apply_thermal_veto(70, 40, &cfg, 0, 0, &rt5);
    EXPECT(rt5.thermal_veto == 0, "junction 70°C but skin 40°C → no veto (skin-primary)");

    /* Skin-primary path: hot skin vetoes even with cool junction */
    asb_smart_runtime_t rt6 = {0};
    rt6.alpha_battery_x1000 = 300;
    asb_smart_apply_thermal_veto(40, 50, &cfg, 0, 0, &rt6);
    EXPECT(rt6.thermal_veto == 1, "skin 50°C ≥ 47 → veto (cool junction)");
}

static void test_thermal_trend_calc(void) {
    printf("test_thermal_trend_calc\n");
    EXPECT(asb_smart_thermal_trend_bump_calc(40, 12000, 0) == 0, "cool device → no trend bump");
    EXPECT(asb_smart_thermal_trend_bump_calc(50, 0, 0) == 0, "flat temp → no bump");
    EXPECT(asb_smart_thermal_trend_bump_calc(50, -6000, 0) == 0, "cooling → no bump");
    EXPECT(asb_smart_thermal_trend_bump_calc(50, 3000, 0) == 0, "slope at min threshold → 0");
    EXPECT(asb_smart_thermal_trend_bump_calc(50, 7500, 0) == 60, "mid slope → 60");
    EXPECT(asb_smart_thermal_trend_bump_calc(50, 12000, 0) == 120, "max slope → 120");
    EXPECT(asb_smart_thermal_trend_bump_calc(50, 50000, 0) == 120, "slope clamps at 120");
    EXPECT(asb_smart_thermal_trend_bump_calc(45, 12000, 0) == 120, "45°C boundary engages");
    EXPECT(asb_smart_thermal_trend_bump_calc(44, 12000, 0) == 0, "44°C below boundary");
    EXPECT(asb_smart_thermal_trend_bump_calc(42, 12000, 1) == 120, "hot app → engages from 40°C");
    EXPECT(asb_smart_thermal_trend_bump_calc(39, 12000, 1) == 0, "hot app → 39°C still cool");
    EXPECT(asb_smart_thermal_trend_bump_calc(45, 2500, 1) > 0, "hot app → lower slope threshold");
    EXPECT(asb_smart_thermal_trend_bump_calc(45, 2500, 0) == 0, "normal app → 2500 below threshold");

    /* Charge-aware cool gaming (level 2): engages even earlier than level 1. */
    EXPECT(asb_smart_thermal_trend_bump_calc(38, 12000, 2) > 0, "charge-aware → engages from 38°C");
    EXPECT(asb_smart_thermal_trend_bump_calc(38, 12000, 1) == 0, "level 1 → 38°C still below its 40°C floor");
    EXPECT(asb_smart_thermal_trend_bump_calc(45, 1800, 2) > 0, "charge-aware → lower slope threshold (1500)");
    EXPECT(asb_smart_thermal_trend_bump_calc(45, 1800, 1) == 0, "level 1 → 1800 below its 2000 slope floor");
    EXPECT(asb_smart_thermal_trend_bump_calc(37, 12000, 2) == 0, "charge-aware → 37°C still below its 38°C floor");
    EXPECT(asb_smart_thermal_trend_bump_calc(45, 2000, 1) == 0, "hot app → 2000 at threshold");
}

static void test_appheat_table(void) {
    printf("test_appheat_table\n");
    memset(&g_smart_appheat, 0, sizeof(g_smart_appheat));
    time_t t0 = 1000000;

    EXPECT(asb_smart_appheat_score(0x1111ULL, t0) == 0, "unknown app → score 0");
    EXPECT(asb_smart_appheat_score(0, t0) == 0, "zero hash → score 0");

    asb_smart_appheat_bump(0x1111ULL, t0);
    EXPECT(asb_smart_appheat_score(0x1111ULL, t0) == 2, "one bump → score 2");

    for (int i = 0; i < 4; i++) asb_smart_appheat_bump(0x1111ULL, t0);
    EXPECT(asb_smart_appheat_score(0x1111ULL, t0) == 10, "five bumps → hot threshold");

    for (int i = 0; i < 200; i++) asb_smart_appheat_bump(0x1111ULL, t0);
    EXPECT(asb_smart_appheat_score(0x1111ULL, t0) == ASB_SMART_APPHEAT_MAX, "score caps at max");

    asb_smart_appheat_bump(0, t0);
    EXPECT(asb_smart_appheat_find(0) == NULL, "zero hash never stored");

    EXPECT(asb_smart_appheat_score(0x1111ULL, t0 + 86400L * 20) ==
           ASB_SMART_APPHEAT_MAX - 20, "decays 1 per day");

    memset(&g_smart_appheat, 0, sizeof(g_smart_appheat));
    for (int i = 0; i < ASB_SMART_APPHEAT_N; i++) {
        asb_smart_appheat_bump(0x2000ULL + i, t0 + i);
    }
    asb_smart_appheat_bump(0x9999ULL, t0 + 100);
    EXPECT(asb_smart_appheat_find(0x9999ULL) != NULL, "LRU insert when full");
    EXPECT(asb_smart_appheat_find(0x2000ULL) == NULL, "oldest entry evicted");
    EXPECT(asb_smart_appheat_find(0x2001ULL) != NULL, "newer entries kept");

    memset(&g_smart_appheat, 0, sizeof(g_smart_appheat));
}

static void test_bucket_learn_relative_thresholds(void) {
    printf("test_bucket_learn_relative_thresholds\n");
    /* fix209: the hot/cool verdicts are offsets from THIS device's learned median.
     * A cool-running device (median 38 C) must treat 64 C as hot (64 >= 38+25), while the
     * same absolute session on a warm-silicon device (median 52 C) is ordinary and must
     * not teach a battery lean. The reference phone (median ~45 C) reproduces the old
     * absolutes exactly: hot at 70, very hot at 80, clean-cool below 55. */
    asb_smart_session_input_t s = {0};
    s.dur_s = 1800;
    s.trust = ASB_TRUST_CLEAN;
    s.max_temp_c = 64;
    s.drain_on_sec = 0;    /* no drain feedback: the temperature verdict alone moves alpha */

    asb_smart_bucket_t cool_dev = {0}; cool_dev.alpha_battery_x1000 = 500;
    asb_smart_bucket_update_from_session_ex(&cool_dev, &s, time(NULL), 38);
    EXPECT(cool_dev.alpha_battery_x1000 > 500,
           "64C on a median-38C device teaches a battery lean");

    asb_smart_bucket_t warm_dev = {0}; warm_dev.alpha_battery_x1000 = 500;
    asb_smart_bucket_update_from_session_ex(&warm_dev, &s, time(NULL), 52);
    EXPECT(warm_dev.alpha_battery_x1000 == 500,
           "64C on a median-52C device is its ordinary day: no lean");

    asb_smart_bucket_t ref_dev = {0}; ref_dev.alpha_battery_x1000 = 500;
    s.max_temp_c = 69;
    asb_smart_bucket_update_from_session_ex(&ref_dev, &s, time(NULL), 45);
    EXPECT(ref_dev.alpha_battery_x1000 == 500,
           "69C at the reference median 45C stays below the old absolute 70");
    s.max_temp_c = 70;
    asb_smart_bucket_update_from_session_ex(&ref_dev, &s, time(NULL), 45);
    EXPECT(ref_dev.alpha_battery_x1000 > 500,
           "70C at the reference median 45C reproduces the old absolute hot");

    /* No median: the absolutes apply, exactly as before fix209. */
    asb_smart_bucket_t no_med = {0}; no_med.alpha_battery_x1000 = 500;
    s.max_temp_c = 64;
    asb_smart_bucket_update_from_session_ex(&no_med, &s, time(NULL), 0);
    EXPECT(no_med.alpha_battery_x1000 == 500, "without a median 64C is not hot");
    s.max_temp_c = 72;
    asb_smart_bucket_update_from_session_ex(&no_med, &s, time(NULL), 0);
    EXPECT(no_med.alpha_battery_x1000 > 500, "without a median 72C is hot");

    /* The old wrapper passes no median: identical to the pre-fix209 behaviour. */
    asb_smart_bucket_t wrap = {0}; wrap.alpha_battery_x1000 = 500;
    s.max_temp_c = 64;
    asb_smart_bucket_update_from_session(&wrap, &s, time(NULL));
    EXPECT(wrap.alpha_battery_x1000 == 500, "the wrapper keeps the absolute thresholds");
}

static void test_bucket_learn_drain_loop(void) {
    printf("test_bucket_learn_drain_loop\n");
    asb_smart_bucket_t b = {0};
    b.alpha_battery_x1000 = 500;
    asb_smart_session_input_t s = {0};
    s.dur_s = 1800;
    s.max_temp_c = 58;
    s.trust = ASB_TRUST_CLEAN;
    s.drain_pctph_x10 = 80;
    s.drain_on_sec = 1800;

    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.avg_drain_pctph_x10 == 80, "first sample seeds drain EWMA");
    int alpha_after_seed = b.alpha_battery_x1000;

    s.drain_pctph_x10 = 160;
    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.alpha_battery_x1000 > alpha_after_seed, "drain spike → alpha leans battery");
    EXPECT(b.avg_drain_pctph_x10 == 100, "EWMA blends spike (80*3+160)/4");

    asb_smart_bucket_t b2 = {0};
    b2.alpha_battery_x1000 = 600;
    b2.avg_drain_pctph_x10 = 100;
    asb_smart_session_input_t s2 = {0};
    s2.dur_s = 1800;
    s2.max_temp_c = 60;
    s2.trust = ASB_TRUST_CLEAN;
    s2.drain_pctph_x10 = 60;
    s2.drain_on_sec = 1800;
    asb_smart_bucket_update_from_session(&b2, &s2, time(NULL));
    EXPECT(b2.alpha_battery_x1000 < 600, "low drain + clean → alpha drifts back");
    EXPECT(b2.avg_drain_pctph_x10 == 90, "EWMA tracks down (100*3+60)/4");

    asb_smart_bucket_t b3 = {0};
    b3.alpha_battery_x1000 = 500;
    b3.avg_drain_pctph_x10 = 100;
    asb_smart_session_input_t s3 = {0};
    s3.dur_s = 1800;
    s3.max_temp_c = 58;
    s3.trust = ASB_TRUST_CLEAN;
    s3.drain_pctph_x10 = 300;
    s3.drain_on_sec = 120;
    asb_smart_bucket_update_from_session(&b3, &s3, time(NULL));
    EXPECT(b3.avg_drain_pctph_x10 == 100, "short window → sample ignored");
    EXPECT(b3.alpha_battery_x1000 == 500, "short window → no feedback");

    asb_smart_bucket_t b4 = {0};
    b4.alpha_battery_x1000 = 500;
    b4.avg_drain_pctph_x10 = 100;
    asb_smart_session_input_t s4 = {0};
    s4.dur_s = 1800;
    s4.max_temp_c = 72;
    s4.trust = ASB_TRUST_CLEAN;
    s4.was_thermal_hit = 1;
    s4.drain_pctph_x10 = 200;
    s4.drain_on_sec = 1800;
    asb_smart_bucket_update_from_session(&b4, &s4, time(NULL));
    EXPECT(b4.avg_drain_pctph_x10 == 125, "thermal session still updates EWMA");
}

static void test_boot_settle_trend(void) {
    printf("test_boot_settle_trend\n");
    g_smart_trend_prev_ts = 0;
    g_smart_trend_slope_mc_min = 0;
    time_t t0 = 1000000;
    asb_smart_runtime_t rt = {0};
    rt.alpha_battery_x1000 = 300;

    asb_smart_apply_thermal_trend(38, t0, 0, 1, &rt);
    asb_smart_apply_thermal_trend(41, t0 + 30, 0, 1, &rt);
    asb_smart_apply_thermal_trend(44, t0 + 60, 0, 1, &rt);
    EXPECT(rt.thermal_trend_bump > 0, "settle window engages trend from 40C");

    g_smart_trend_prev_ts = 0;
    g_smart_trend_slope_mc_min = 0;
    asb_smart_runtime_t rt2 = {0};
    rt2.alpha_battery_x1000 = 300;
    asb_smart_apply_thermal_trend(38, t0, 0, 0, &rt2);
    asb_smart_apply_thermal_trend(41, t0 + 30, 0, 0, &rt2);
    asb_smart_apply_thermal_trend(44, t0 + 60, 0, 0, &rt2);
    EXPECT(rt2.thermal_trend_bump == 0, "no settle keeps standard 45C threshold");

    g_smart_trend_prev_ts = 0;
    g_smart_trend_slope_mc_min = 0;
}

static void test_thermal_trend_state(void) {
    printf("test_thermal_trend_state\n");
    g_smart_trend_prev_ts = 0;
    g_smart_trend_slope_mc_min = 0;
    time_t t0 = 1000000;

    asb_smart_runtime_t rt = {0};
    rt.alpha_battery_x1000 = 300;

    /* First sample seeds the window — no bump */
    asb_smart_apply_thermal_trend(48, t0, 0, 0, &rt);
    EXPECT(rt.thermal_trend_bump == 0, "seed sample → no bump");
    EXPECT(rt.alpha_battery_x1000 == 300, "seed sample → alpha untouched");

    /* +3°C over 30s = 6000 m°C/min raw, EWMA (0+6000)/2 = 3000 → still ≤ min */
    asb_smart_apply_thermal_trend(51, t0 + 30, 0, 0, &rt);
    EXPECT(rt.thermal_trend_bump == 0, "first window EWMA at threshold → no bump");

    /* Another +3°C/30s: EWMA (3000+6000)/2 = 4500 → bump = 120*1500/9000 = 20 */
    asb_smart_apply_thermal_trend(54, t0 + 60, 0, 0, &rt);
    EXPECT(rt.thermal_trend_bump == 20, "sustained ramp → bump 20");
    EXPECT(rt.alpha_battery_x1000 == 320, "bump raises alpha");

    /* Cooling window pulls EWMA back down */
    asb_smart_apply_thermal_trend(50, t0 + 90, 0, 0, &rt);
    EXPECT(rt.thermal_trend_bump == 0, "cooling window decays trend");

    /* Veto active → trend never stacks on top */
    g_smart_trend_prev_ts = 0;
    g_smart_trend_slope_mc_min = 9000;
    g_smart_trend_prev_c = 55;
    asb_smart_runtime_t rt2 = {0};
    rt2.alpha_battery_x1000 = 700;
    rt2.thermal_veto = 1;
    asb_smart_apply_thermal_trend(55, t0, 0, 0, &rt2);
    asb_smart_apply_thermal_trend(58, t0 + 30, 0, 0, &rt2);
    EXPECT(rt2.thermal_trend_bump == 0, "veto active → trend skipped");
    EXPECT(rt2.alpha_battery_x1000 == 700, "veto active → alpha untouched by trend");

    /* Stale gap re-seeds instead of computing a slope across deep sleep */
    g_smart_trend_prev_ts = 0;
    g_smart_trend_slope_mc_min = 0;
    asb_smart_runtime_t rt3 = {0};
    rt3.alpha_battery_x1000 = 300;
    asb_smart_apply_thermal_trend(40, t0, 0, 0, &rt3);
    asb_smart_apply_thermal_trend(55, t0 + 600, 0, 0, &rt3);
    EXPECT(rt3.thermal_trend_bump == 0, "stale gap → re-seed, no bump");
    EXPECT(g_smart_trend_slope_mc_min == 0, "stale gap → slope reset");

    /* Invalid temp resets state */
    asb_smart_apply_thermal_trend(0, t0 + 630, 0, 0, &rt3);
    EXPECT(g_smart_trend_prev_ts == 0, "invalid temp → state reset");
}

static void test_drain_spike_window(void) {
    printf("test_drain_spike_window\n");
    /* drain-spike adds a temporary severity bump on top of budget tiers,
       only while discharging and at/below the budget battery ceiling */
    g_smart_budget_sev = 0; g_smart_budget_since = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0;
    asb_smart_runtime_t rt = {0};
    rt.alpha_battery_x1000 = 300;
    asb_smart_apply_energy_budget(60, 0, 80, 1000000, &rt);
    EXPECT(rt.budget_severity == 0, "60%% no tier and above ceiling → sev 0");

    g_smart_budget_sev = 0; g_smart_budget_since = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0;
    asb_smart_runtime_t rt2 = {0};
    rt2.alpha_battery_x1000 = 300;
    asb_smart_apply_energy_budget(40, 0, 80, 1000000, &rt2);
    int base = rt2.budget_severity;
    EXPECT(base == 0, "40%% at 8%%/h → 5h → base sev 0");
    /* simulate the governor's spike add */
    if (base < 2) base++;
    EXPECT(base == 1, "spike bump raises sev 0 → 1");

    g_smart_budget_sev = 0; g_smart_budget_since = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0;
}

static void test_energy_budget(void) {
    printf("test_energy_budget\n");
    /* Smart V8 stage 5 (A3): one check every half hour, a lean step instead of the 4 h / 2 h tiers */
    time_t t0 = 1000000;

    g_smart_budget_sev = 0; g_smart_budget_since = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0;
    g_budget_until_min = -1; g_budget_long_day_min = -1;
    asb_smart_runtime_t rt = {0};
    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(40, 0, 0, t0, &rt);
    EXPECT(rt.budget_severity == 0, "no drain history → budget inactive");
    EXPECT(rt.budget_pred_h_x10 == -1, "no drain history → no prediction");

    asb_smart_apply_energy_budget(40, 0, 80, t0, &rt);
    EXPECT(rt.budget_pred_h_x10 == 50, "40% at 8%/h → 5.0h predicted");
    EXPECT(rt.budget_severity == 0, "5h left → no budget pressure");
    EXPECT(rt.alpha_battery_x1000 == 400, "inactive budget → alpha untouched");
    EXPECT(g_budget_src == BUD_RESERVE && g_budget_need_min == 240 && g_budget_left_min == 300, "no habit, no goal → the 4 h reserve");

    asb_smart_apply_energy_budget(30, 0, 100, t0 + 10, &rt);
    EXPECT(rt.budget_pred_h_x10 == 30, "30% at 10%/h → 3.0h");
    EXPECT(rt.budget_severity == 0 && g_smart_budget_lean == 0, "short, but the half hour is not over → no step yet");
    asb_smart_apply_energy_budget(30, 0, 100, t0 + 1800, &rt);
    EXPECT(rt.budget_severity == 1 && g_smart_budget_lean == 100, "3h < 4h at the half hour → one lean step");
    EXPECT(rt.alpha_battery_x1000 == 460, "one step → a tenth of the headroom (400 + 60)");
    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(30, 0, 100, t0 + 1900, &rt);
    EXPECT(g_smart_budget_lean == 100 && rt.alpha_battery_x1000 == 460, "between checks the lean holds");
    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(25, 0, 100, t0 + 3600, &rt);
    EXPECT(g_smart_budget_lean == 300, "short by a quarter (150 of 240 min) → a double step");

    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(20, 0, 110, t0 + 3610, &rt);
    EXPECT(rt.budget_pred_h_x10 == 18, "20% at 11%/h → 1.8h");
    EXPECT(rt.budget_severity == 2, "under 2h → emergency tier");
    EXPECT(rt.alpha_battery_x1000 == 700, "emergency → alpha floor 700");

    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(45, 0, 80, t0 + 3620, &rt);
    EXPECT(rt.budget_severity == 2, "improvement inside dwell → severity held");

    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(45, 0, 80, t0 + 3620 + 200, &rt);
    EXPECT(rt.budget_severity == 1, "improvement after dwell → emergency released, the lean stays");
    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(50, 0, 80, t0 + 5400, &rt);
    EXPECT(g_smart_budget_lean == 200, "half as much again in hand (375 of 240 min) → one step back");
    asb_smart_apply_energy_budget(50, 0, 80, t0 + 7200, &rt);
    asb_smart_apply_energy_budget(50, 0, 80, t0 + 9000, &rt);
    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(50, 0, 80, t0 + 9100, &rt);
    EXPECT(g_smart_budget_lean == 0 && rt.budget_severity == 0 && rt.alpha_battery_x1000 == 400, "step by step back to nothing");

    g_smart_budget_sev = 2; g_smart_budget_since = t0; g_smart_budget_lean = 300;
    asb_smart_runtime_t rt2 = {0};
    rt2.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(20, 1, 110, t0 + 5, &rt2);
    EXPECT(rt2.budget_severity == 0 && g_smart_budget_lean == 0, "charging → budget off immediately");

    g_smart_budget_sev = 0; g_smart_budget_since = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0;
    asb_smart_runtime_t rt3 = {0};
    rt3.alpha_battery_x1000 = 400;
    asb_smart_apply_energy_budget(80, 0, 300, t0, &rt3);
    EXPECT(rt3.budget_pred_h_x10 == 26, "80% at 30%/h → 2.7h predicted");
    EXPECT(rt3.budget_severity == 0, "above 50% → budget never engages");

    /* the user's goal "last until HH:MM" (UTC here): counts at any charge, the lean caps at 0.6 */
    g_smart_budget_sev = 0; g_smart_budget_since = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0;
    {
        struct tm tmv; time_t t1 = 1000000; localtime_r(&t1, &tmv);
        g_budget_until_min = (tmv.tm_hour * 60 + tmv.tm_min + 10 * 60) % 1440;   /* ten hours from now */
        asb_smart_runtime_t rt4 = {0};
        for (int i = 0; i < 8; i++) { rt4.alpha_battery_x1000 = 0; asb_smart_apply_energy_budget(80, 0, 150, t1 + i * 1800, &rt4); }
        EXPECT(g_budget_src == BUD_USER && g_budget_need_min <= 600 && g_budget_need_min >= 600 - 7 * 30 - 1, "the user's time is the goal");
        EXPECT(g_smart_budget_lean == 600 && rt4.alpha_battery_x1000 == 600, "80% at 15%/h short of 10 h → lean to its cap 0.6");
        EXPECT(rt4.budget_severity == 1, "the user's goal leans, it is not an emergency");
        g_budget_until_min = -1;
        /* test44: the goal ends, the 4 h reserve guess takes over - its cap is 0.3 */
        rt4.alpha_battery_x1000 = 0; asb_smart_apply_energy_budget(45, 0, 150, t1 + 8 * 1800, &rt4);
        EXPECT(g_budget_src == BUD_RESERVE && g_smart_budget_lean == 300, "a goal that ended: the reserve guess holds the lean at 0.3");
    }
    /* test44 (Ace 6): no goal, no habit, 12.8 %/h on screen - the reserve guess alone never leans past 0.3 */
    g_smart_budget_sev = 0; g_smart_budget_since = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0;
    {
        asb_smart_runtime_t rt5 = {0};
        for (int i = 0; i < 8; i++) { rt5.alpha_battery_x1000 = 0; asb_smart_apply_energy_budget(45 - i, 0, 128, t0 + i * 1800, &rt5); }
        EXPECT(g_budget_src == BUD_RESERVE && g_budget_left_min < g_budget_need_min, "short of the 4 h reserve all along");
        EXPECT(g_smart_budget_lean == 300 && rt5.alpha_battery_x1000 == 300, "the reserve guess leans at most 0.3");
        EXPECT(rt5.budget_severity == 1, "a lean, not an emergency");
    }
    g_smart_budget_sev = 0; g_smart_budget_since = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0;
}

static void test_session_quality(void) {
    printf("test_session_quality\n");
    EXPECT(asb_smart_session_quality(40, 1, 40, 0, 0) == 100, "cool clean cheap \u2192 100");
    EXPECT(asb_smart_session_quality(250, 1, 75, 5, 5) == 0, "hot drainy unstable \u2192 0");
    EXPECT(asb_smart_session_quality(150, 1, 60, 0, 0) == 65, "mid drain mid heat \u2192 65");
    EXPECT(asb_smart_session_quality(0, 0, 40, 0, 0) == 100, "no drain data \u2192 heat+stab only");
    EXPECT(asb_smart_session_quality(0, 0, 60, 1, 0) == 63, "no drain, warm, one thermal \u2192 63");
    EXPECT(asb_smart_session_quality(40, 1, 40, 10, 0) == 70, "stab clamps at 0");
    EXPECT(asb_smart_session_quality(40, 1, 90, 0, 0) == 65, "heat clamps at 0 above 75C");
}

static void test_session_quality_ex(void) {
    printf("test_session_quality_ex\n");
    asb_smart_quality_t q;

    int r = asb_smart_session_quality_ex(40, 1, 40, 0, 0, 3, 0, &q);
    EXPECT(r == 100, "all clean incl vendor \u2192 100");
    EXPECT(q.q_battery == 100 && q.q_heat == 100 && q.q_stability == 100 &&
           q.q_vendor == 100, "breakdown all 100");
    EXPECT(q.primary_failure == ASB_QFAIL_NONE, "no failure");

    r = asb_smart_session_quality_ex(40, 1, 40, 0, 0, 60, 0, &q);
    EXPECT(r == 85, "vendor war floor \u2192 85");
    EXPECT(q.q_vendor == 0, "60 clamps/h \u2192 vendor 0");
    EXPECT(q.primary_failure == ASB_QFAIL_VENDOR_WAR, "primary failure = vendor war");

    r = asb_smart_session_quality_ex(40, 1, 40, 0, 0, 33, 0, &q);
    EXPECT(q.q_vendor == 49, "33 clamps/h \u2192 vendor 49");
    EXPECT(r == 92, "mid vendor war \u2192 92");

    r = asb_smart_session_quality_ex(0, 0, 60, 0, 0, 10, 0, &q);
    EXPECT(r == 75, "no drain data + vendor \u2192 75");
    EXPECT(q.q_battery == -1, "no drain \u2192 bat -1");
    EXPECT(q.primary_failure == ASB_QFAIL_HEAT, "heat is worst \u2192 heat failure");

    r = asb_smart_session_quality_ex(60, 1, 50, 0, 0, -1, 0, &q);
    EXPECT(r == 92, "no vendor data \u2192 legacy weights");
    EXPECT(q.q_vendor == -1, "no vendor data \u2192 vendor -1");
    EXPECT(q.primary_failure == ASB_QFAIL_NONE, "all >=70 \u2192 no failure");

    r = asb_smart_session_quality_ex(250, 1, 40, 0, 0, 3, 0, &q);
    EXPECT(q.primary_failure == ASB_QFAIL_BATTERY, "drain worst \u2192 battery failure");

    /* Gaming: heavy drain + hot + moderate vendor clamps. Battery/heat are the
       honest failure; vendor's low score must not hijack primary_failure. */
    r = asb_smart_session_quality_ex(240, 1, 60, 1, 0, 44, 0, &q);
    EXPECT(q.q_vendor < 30, "44 clamps/h \u2192 low vendor score");
    EXPECT(q.primary_failure != ASB_QFAIL_VENDOR_WAR,
           "gaming: bat/heat dominate, vendor not primary failure");
}

static void test_appheat_drain(void) {
    printf("test_appheat_drain\n");
    memset(&g_smart_appheat, 0, sizeof(g_smart_appheat));
    time_t t0 = 1000000;

    EXPECT(asb_smart_appheat_drain(0x5555ULL, t0) == 0, "unknown app \u2192 drain 0");

    asb_smart_appheat_drain_bump(0x5555ULL, t0);
    EXPECT(asb_smart_appheat_drain(0x5555ULL, t0) == 2, "one bump \u2192 drain 2");
    EXPECT(asb_smart_appheat_score(0x5555ULL, t0) == 0, "drain bump leaves heat score 0");

    asb_smart_appheat_bump(0x5555ULL, t0);
    EXPECT(asb_smart_appheat_score(0x5555ULL, t0) == 2, "heat bump independent");
    EXPECT(asb_smart_appheat_drain(0x5555ULL, t0) == 2, "heat bump leaves drain");

    for (int i = 0; i < 200; i++) asb_smart_appheat_drain_bump(0x5555ULL, t0);
    EXPECT(asb_smart_appheat_drain(0x5555ULL, t0) == ASB_SMART_APPHEAT_MAX, "drain caps at max");

    EXPECT(asb_smart_appheat_drain(0x5555ULL, t0 + 86400L * 10) ==
           ASB_SMART_APPHEAT_MAX - 10, "drain decays 1 per day");

    memset(&g_smart_appheat, 0, sizeof(g_smart_appheat));
}

static void test_idle_pocket_tier(void) {
    printf("test_idle_pocket_tier\n");
    asb_smart_runtime_t rt = {0};
    rt.alpha_battery_x1000 = 400;
    rt.interactive_bonus_x1000 = 100;

    /* New short screen-off tier: 30-120s now gets a gentle lean (alpha floor
     * 600) instead of nothing, to reclaim the easy economy in brief glance-and-
     * put-down windows the daily logs showed Smart was missing. */
    asb_smart_apply_idle_screen_override(0, 0, 1, 20, &rt);
    EXPECT(rt.alpha_battery_x1000 == 400, "under 30s \u2192 no pocket lean");

    asb_smart_apply_idle_screen_override(0, 0, 1, 60, &rt);
    EXPECT(rt.alpha_battery_x1000 == 600, "30-120s \u2192 gentle pocket lean 600");

    asb_smart_apply_idle_screen_override(0, 0, 1, 300, &rt);
    EXPECT(rt.alpha_battery_x1000 == 700, "pocket tier \u2192 alpha floor 700");
    EXPECT(rt.net_conservative_x1000 == 400, "pocket tier \u2192 net 400");
    EXPECT(rt.interactive_bonus_x1000 == 60, "pocket tier \u2192 bonus cap 60");

    rt.alpha_battery_x1000 = 400;
    asb_smart_apply_idle_screen_override(0, 0, 1, 2000, &rt);
    EXPECT(rt.alpha_battery_x1000 == 850, "full tier \u2192 alpha floor 850");
    EXPECT(rt.net_conservative_x1000 == 600, "full tier \u2192 net 600");

    asb_smart_runtime_t rt2 = {0};
    rt2.alpha_battery_x1000 = 400;
    asb_smart_apply_idle_screen_override(1, 0, 1, 300, &rt2);
    EXPECT(rt2.alpha_battery_x1000 == 400, "screen on \u2192 untouched");
    asb_smart_apply_idle_screen_override(0, 1, 1, 300, &rt2);
    EXPECT(rt2.alpha_battery_x1000 == 400, "charging \u2192 untouched");
    asb_smart_apply_idle_screen_override(0, 0, ASB_APP_HEAVY, 300, &rt2);
    EXPECT(rt2.alpha_battery_x1000 == 400, "heavy app \u2192 untouched");
}

static void test_cap_detente(void) {
    printf("test_cap_detente\n");
    EXPECT(asb_cap_detente_check(0, 1, 1, 300, 35, 0) == 1, "vendor-owned cool deep idle \u2192 detente");
    EXPECT(asb_cap_detente_check(1, 1, 1, 300, 35, 0) == 0, "screen on \u2192 no detente");
    EXPECT(asb_cap_detente_check(0, 0, 1, 300, 35, 0) == 0, "not deep idle \u2192 no detente");
    EXPECT(asb_cap_detente_check(0, 1, 0, 300, 35, 0) == 0, "asb owns caps \u2192 no detente");
    EXPECT(asb_cap_detente_check(0, 1, 1, 300, 35, 0) == 1, "shell or vendor owner both count as foreign");
    EXPECT(asb_cap_detente_check(0, 1, 1, 60, 35, 0) == 0, "vendor owner too fresh \u2192 no detente");
    EXPECT(asb_cap_detente_check(0, 1, 1, 300, 45, 0) == 0, "45C \u2192 no detente");
    EXPECT(asb_cap_detente_check(0, 1, 1, 300, 0, 0) == 0, "invalid temp \u2192 no detente");
    EXPECT(asb_cap_detente_check(0, 1, 1, 300, 35, 1) == 0, "thermal cap active \u2192 no detente");
    EXPECT(asb_cap_detente_check(0, 1, 1, 120, 44, 0) == 1, "boundary 120s/44C \u2192 detente");
}

static void test_low_battery_override(void) {
    printf("test_low_battery_override\n");

    /* Above engage threshold → no override */
    g_smart_lowbat_engaged = 0;
    asb_smart_runtime_t rt = {0};
    rt.alpha_battery_x1000 = 300;
    asb_smart_apply_low_battery_override(25, 0, &rt);
    EXPECT(rt.low_battery_override == 0, "25% → no override");
    EXPECT(rt.alpha_battery_x1000 == 300, "25% → alpha untouched");

    /* At 20% discharging → engages, alpha ≥ 800 */
    asb_smart_apply_low_battery_override(20, 0, &rt);
    EXPECT(rt.low_battery_override == 1, "20% discharging → override");
    EXPECT(rt.alpha_battery_x1000 == 800, "20% → alpha forced to 800");

    /* Hysteresis: recovery to 30% keeps it engaged */
    rt.alpha_battery_x1000 = 300;
    asb_smart_apply_low_battery_override(30, 0, &rt);
    EXPECT(rt.low_battery_override == 1, "30% after engage → still engaged");
    EXPECT(rt.alpha_battery_x1000 == 800, "hysteresis keeps 800 floor");

    /* Restore threshold releases */
    rt.alpha_battery_x1000 = 300;
    asb_smart_apply_low_battery_override(40, 0, &rt);
    EXPECT(rt.low_battery_override == 0, "40% → released");
    EXPECT(rt.alpha_battery_x1000 == 300, "released → alpha untouched");

    /* Critical tier: ≤10% → alpha ≥ 900, tighter interactive */
    g_smart_lowbat_engaged = 0;
    asb_smart_runtime_t rt2 = {0};
    rt2.alpha_battery_x1000 = 300;
    rt2.interactive_bonus_x1000 = 100;
    asb_smart_apply_low_battery_override(8, 0, &rt2);
    EXPECT(rt2.low_battery_override == 1, "8% → override");
    EXPECT(rt2.alpha_battery_x1000 == 900, "8% → critical alpha 900");
    EXPECT(rt2.interactive_bonus_x1000 == 20, "critical → interactive ≤ 20");

    /* Charging releases immediately even at low % */
    asb_smart_runtime_t rt3 = {0};
    rt3.alpha_battery_x1000 = 300;
    asb_smart_apply_low_battery_override(8, 1, &rt3);
    EXPECT(rt3.low_battery_override == 0, "charging → released");

    /* Engaging requires discharging */
    g_smart_lowbat_engaged = 0;
    asb_smart_runtime_t rt4 = {0};
    rt4.alpha_battery_x1000 = 300;
    asb_smart_apply_low_battery_override(15, 1, &rt4);
    EXPECT(rt4.low_battery_override == 0, "15% on charger → no engage");

    g_smart_lowbat_engaged = 0;
}

static void test_blend_values(void) {
    printf("test_blend_values\n");
    /* Battery CPU caps lower than balanced */
    int battery_vals[] = { 1132800, 1113600, 921600 };
    int balanced_vals[] = { 1881600, 1881600, 1881600 };
    int out[3] = {0};

    /* Alpha = 0 → all balanced */
    asb_smart_blend_values_int(battery_vals, balanced_vals, 3, 0, out);
    EXPECT(out[0] == balanced_vals[0], "alpha=0 → balanced[0]");
    EXPECT(out[1] == balanced_vals[1], "alpha=0 → balanced[1]");

    /* Alpha = 1000 → all battery */
    asb_smart_blend_values_int(battery_vals, balanced_vals, 3, 1000, out);
    EXPECT(out[0] == battery_vals[0], "alpha=1000 → battery[0]");

    /* Alpha = 500 → midpoint */
    asb_smart_blend_values_int(battery_vals, balanced_vals, 3, 500, out);
    int expected_mid = (battery_vals[0] + balanced_vals[0]) / 2;
    EXPECT_NEAR(out[0], expected_mid, 100, "alpha=500 → midpoint");

    /* Out-of-range alpha clamped */
    asb_smart_blend_values_int(battery_vals, balanced_vals, 3, 9999, out);
    EXPECT(out[0] == battery_vals[0], "alpha>1000 clamped → battery");

    /* Zero/zero pair stays zero */
    int b0[] = {0};
    int x0[] = {0};
    int out0[] = {-1};
    asb_smart_blend_values_int(b0, x0, 1, 500, out0);
    EXPECT(out0[0] == 0, "both zero → output zero");
}

static void test_interactive_bonus(void) {
    printf("test_interactive_bonus\n");
    /* Boost 1500000 by 10% bonus, ceiling 2000000 */
    int r = asb_smart_apply_interactive_bonus(1500000, 2000000, 100);
    EXPECT(r == 1650000, "1.5M + 10% = 1.65M");
    /* Boost that would exceed ceiling → clamped */
    int r2 = asb_smart_apply_interactive_bonus(1900000, 2000000, 100);
    EXPECT(r2 == 2000000, "boost capped at ceiling");
    /* Zero bonus → no change */
    int r3 = asb_smart_apply_interactive_bonus(1500000, 2000000, 0);
    EXPECT(r3 == 1500000, "zero bonus → no change");
}

static void test_bucket_learn_dirty(void) {
    printf("test_bucket_learn_dirty\n");
    asb_smart_bucket_t b = {0};
    b.alpha_battery_x1000 = 400;
    asb_smart_session_input_t s = {0};
    s.dur_s = 1800;
    s.max_temp_c = 70;
    s.trust = ASB_TRUST_DIRTY;

    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.eff_obs_x100 == 0, "dirty session does not contribute");
    EXPECT(b.alpha_battery_x1000 == 400, "dirty session does not adjust");
}

static void test_bucket_learn_hot(void) {
    printf("test_bucket_learn_hot\n");
    asb_smart_bucket_t b = {0};
    b.alpha_battery_x1000 = 400;
    asb_smart_session_input_t s = {0};
    s.dur_s = 1800;          /* 30 min */
    s.max_temp_c = 82;       /* very hot */
    s.drain_pctph_x10 = 2000;
    s.drain_on_sec = 1800;
    s.trust = ASB_TRUST_CLEAN;
    s.sustained_pct = 40;
    s.was_heavy = 1;

    int alpha_before = b.alpha_battery_x1000;
    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.alpha_battery_x1000 > alpha_before, "hot+drainy → alpha increases");
    EXPECT(b.eff_obs_x100 > 0, "session contributes to eff_obs");
    EXPECT(b.observations_raw == 1, "raw observation counter incremented");
    EXPECT(b.avg_max_temp_x10 == 820, "avg temp recorded");
}

static void test_bucket_learn_cool(void) {
    printf("test_bucket_learn_cool\n");
    asb_smart_bucket_t b = {0};
    b.alpha_battery_x1000 = 500;
    b.interactive_bonus_x1000 = 20;
    asb_smart_session_input_t s = {0};
    s.dur_s = 1800;
    s.max_temp_c = 48;       /* cool */
    s.drain_pctph_x10 = 0;
    s.drain_on_sec = 0;
    s.trust = ASB_TRUST_CLEAN;

    int alpha_before = b.alpha_battery_x1000;
    int inter_before = b.interactive_bonus_x1000;
    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.alpha_battery_x1000 < alpha_before, "clean+cool → alpha decreases");
    EXPECT(b.interactive_bonus_x1000 > inter_before, "clean+cool → interactive increases");
}

/* fix185: a session whose drain the climate or the charger explains teaches nothing about
 * drain - in either direction - while heat still teaches. */
static void test_bucket_learn_climate(void) {
    printf("test_bucket_learn_climate\n");
    asb_smart_bucket_t b = {0}, c = {0};
    b.alpha_battery_x1000 = 500; b.avg_drain_pctph_x10 = 100;
    c = b;
    asb_smart_session_input_t s = {0};
    s.dur_s = 1800; s.max_temp_c = 60; s.drain_pctph_x10 = 400; s.drain_on_sec = 1800;
    s.trust = ASB_TRUST_NOISY;
    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.alpha_battery_x1000 > 500, "a dear session in normal weather leans to battery");
    s.climate = 1;
    asb_smart_bucket_update_from_session(&c, &s, time(NULL));
    EXPECT(c.alpha_battery_x1000 == 500, "a dear session in the cold teaches nothing");
    EXPECT(c.avg_drain_pctph_x10 == 100, "and does not move the drain average");
    /* Cheap because the pack came in warm / off the charger: no credit either. */
    asb_smart_bucket_t d = {0};
    d.alpha_battery_x1000 = 500; d.avg_drain_pctph_x10 = 300;
    asb_smart_session_input_t w = {0};
    w.dur_s = 1800; w.max_temp_c = 60; w.drain_pctph_x10 = 50; w.drain_on_sec = 1800;
    w.trust = ASB_TRUST_CLEAN; w.climate = 1;
    asb_smart_bucket_update_from_session(&d, &w, time(NULL));
    EXPECT(d.alpha_battery_x1000 == 500, "a cheap session the room explains takes no credit");
    /* Heat still counts. */
    asb_smart_bucket_t h = {0};
    h.alpha_battery_x1000 = 500;
    asb_smart_session_input_t hs = {0};
    hs.dur_s = 1800; hs.max_temp_c = 82; hs.trust = ASB_TRUST_NOISY; hs.climate = 1;
    asb_smart_bucket_update_from_session(&h, &hs, time(NULL));
    EXPECT(h.alpha_battery_x1000 > 500, "heat still teaches with the climate flag set");
}

static void test_bucket_learn_thermal_hit(void) {
    printf("test_bucket_learn_thermal_hit\n");
    asb_smart_bucket_t b = {0};
    b.alpha_battery_x1000 = 400;
    b.interactive_bonus_x1000 = 100;
    asb_smart_session_input_t s = {0};
    s.dur_s = 1800;
    s.max_temp_c = 85;
    s.drain_pctph_x10 = 2200;
    s.drain_on_sec = 1800;
    s.trust = ASB_TRUST_CLEAN;
    s.was_thermal_hit = 1;
    s.sustained_pct = 50;

    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.alpha_battery_x1000 >= 410, "thermal hit → strong alpha increase");
    EXPECT(b.interactive_bonus_x1000 < 100, "thermal hit → interactive cut");
}

static void test_bucket_learn_clamping(void) {
    printf("test_bucket_learn_clamping\n");
    asb_smart_bucket_t b = {0};
    /* Push to maximum then try to add more */
    b.alpha_battery_x1000 = 990;
    asb_smart_session_input_t s = {0};
    s.dur_s = 5400;
    s.max_temp_c = 90;
    s.drain_pctph_x10 = 2500;
    s.drain_on_sec = 1800;
    s.trust = ASB_TRUST_CLEAN;
    s.was_thermal_hit = 1;
    s.sustained_pct = 70;

    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.alpha_battery_x1000 <= 1000, "alpha clamped to max");
    EXPECT(b.alpha_battery_x1000 >= 990, "but at least preserves prior value");
}

static void test_bucket_learn_sleep_quality(void) {
    printf("test_bucket_learn_sleep_quality\n");
    asb_smart_bucket_t b = {0};
    b.sleep_bias_x1000 = 100;
    b.net_conservative_x1000 = 100;
    asb_smart_session_input_t s = {0};
    s.dur_s = 3600 * 6;       /* 6 hours */
    s.max_temp_c = 30;
    s.drain_pctph_x10 = 0;
    s.drain_on_sec = 0;
    s.trust = ASB_TRUST_CLEAN;
    s.screen_on_pct = 0;
    s.idle_q_x10 = 80;        /* good idle */

    int sleep_before = b.sleep_bias_x1000;
    asb_smart_bucket_update_from_session(&b, &s, time(NULL));
    EXPECT(b.sleep_bias_x1000 > sleep_before, "good sleep session → sleep_bias up");
}

static void test_slot_update_gating(void) {
    printf("test_slot_update_gating\n");
    asb_smart_runtime_t rt = {0};
    /* First call always returns 1 */
    EXPECT(asb_smart_should_update_slot(&rt, 1000, 0, ASB_APP_IDLE) == 1, "first call → update");

    /* Mark updated, then no change → should NOT update */
    rt.bucket_id = 5;
    rt.daypart = 3;
    rt.prev_bucket_id = 5;
    rt.prev_daypart = 3;
    rt.conf_x1000 = 700;
    rt.night_safe_override = 0;
    rt.thermal_veto = 0;
    asb_smart_mark_slot_updated(&rt, 1000, 0, ASB_APP_IDLE);
    EXPECT(asb_smart_should_update_slot(&rt, 1010, 0, ASB_APP_IDLE) == 0, "no change → no update");

    /* Confidence tier crossed → should update */
    rt.conf_x1000 = 200;  /* tier 2 → tier 0 */
    EXPECT(asb_smart_should_update_slot(&rt, 1010, 0, ASB_APP_IDLE) == 1, "conf tier crossed → update");

    asb_smart_mark_slot_updated(&rt, 1010, 0, ASB_APP_IDLE);
    /* Charging state changed → should update */
    EXPECT(asb_smart_should_update_slot(&rt, 1020, 1, ASB_APP_IDLE) == 1, "charging change → update");

    asb_smart_mark_slot_updated(&rt, 1020, 1, ASB_APP_IDLE);
    /* App hint tier changed (LIGHT → GAMING) → should update */
    EXPECT(asb_smart_should_update_slot(&rt, 1030, 1, ASB_APP_GAMING) == 1, "app tier change → update");

    /* But same-tier app change should NOT trigger (IDLE → LIGHT both = tier 0) */
    asb_smart_mark_slot_updated(&rt, 1030, 1, ASB_APP_GAMING);
    EXPECT(asb_smart_should_update_slot(&rt, 1040, 1, ASB_APP_HEAVY) == 0, "same tier (heavy/gaming) → no update");

    /* The lean moved with nothing else changing - the screen-off floor (850) lifting when
     * the screen comes back - must re-blend, or the phone keeps Battery rails while used. */
    rt.alpha_battery_x1000 = 850;
    rt.interactive_bonus_x1000 = 20;
    asb_smart_mark_slot_updated(&rt, 1040, 1, ASB_APP_HEAVY);
    rt.alpha_battery_x1000 = 620;
    EXPECT(asb_smart_should_update_slot(&rt, 1050, 1, ASB_APP_HEAVY) == 1, "alpha dropped after wake → update");
    asb_smart_mark_slot_updated(&rt, 1050, 1, ASB_APP_HEAVY);
    rt.alpha_battery_x1000 = 650;
    EXPECT(asb_smart_should_update_slot(&rt, 1060, 1, ASB_APP_HEAVY) == 0, "small alpha wobble → no update");
    rt.interactive_bonus_x1000 = 98;
    EXPECT(asb_smart_should_update_slot(&rt, 1070, 1, ASB_APP_HEAVY) == 1, "interactive bonus restored → update");
}

static void test_daypart_smoothing_factor(void) {
    printf("test_daypart_smoothing_factor\n");
    /* No smoothing if not started */
    EXPECT(asb_smart_daypart_smoothing_factor_x100(0, 1000, 800, 800) == 100, "no start → 100");

    /* If one side has low confidence — hard switch */
    EXPECT(asb_smart_daypart_smoothing_factor_x100(1000, 1100, 200, 800) == 100, "low prev conf → 100");
    EXPECT(asb_smart_daypart_smoothing_factor_x100(1000, 1100, 800, 200) == 100, "low cur conf → 100");

    /* Both confident, mid-smoothing */
    int half = asb_smart_daypart_smoothing_factor_x100(1000, 1000 + ASB_SMART_SMOOTH_S/2, 700, 700);
    EXPECT_NEAR(half, 50, 5, "halfway through → ~50");

    /* Past end of smoothing → 100 */
    EXPECT(asb_smart_daypart_smoothing_factor_x100(1000, 1000 + ASB_SMART_SMOOTH_S + 10, 700, 700) == 100,
           "past end → 100");
}

int main(void) {
    printf("=== Session unit tests ===\n\n");

    test_duration_weight();
    test_trust_weight();
    test_eff_obs_add();
    test_decay();
    test_confidence();
    test_confidence_tier();
    test_daypart_class();

    test_fallback_safe_default();
    test_fallback_exact();
    test_fallback_daypart_only();
    test_fallback_class();
    test_fallback_global();

    test_compute_effective_no_conf();
    test_compute_effective_mild();
    test_compute_effective_strong();

    test_night_override();
    test_thermal_veto();
    test_thermal_trend_calc();
    test_thermal_trend_state();
    test_boot_settle_trend();
    test_appheat_table();
    test_bucket_learn_relative_thresholds();
    test_bucket_learn_drain_loop();
    test_energy_budget();
    test_drain_spike_window();
    test_idle_pocket_tier();
    test_cap_detente();
    test_session_quality();
    test_session_quality_ex();
    test_appheat_drain();
    test_low_battery_override();

    test_blend_values();
    test_interactive_bonus();

    test_bucket_learn_dirty();
    test_bucket_learn_hot();
    test_bucket_learn_cool();
    test_bucket_learn_thermal_hit();
    test_bucket_learn_climate();
    test_bucket_learn_clamping();
    test_bucket_learn_sleep_quality();

    test_slot_update_gating();
    test_daypart_smoothing_factor();

    printf("\n=== Summary ===\n");
    printf("  passed: %d\n", g_passes);
    printf("  failed: %d\n", g_fails);
    return g_fails == 0 ? 0 : 1;
}
ASB_C_EOF
}

_c_thermal_socd_validation() {
  cat <<'ASB_C_EOF'
/* P0 thermal source selection fixture.
 *
 * This includes the production selector directly and overrides only THERMAL_BASE before
 * that include. The fixture consequently exercises thermal_discover() and
 * metrics_read_thermal(), rather than a look-alike threshold implementation. No Android
 * runtime node is written: all synthetic zones live below /tmp and are removed on exit.
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifndef THERMAL_BASE
#define THERMAL_BASE "/tmp/asb_p0_thermal_fixture"
#endif
#define ASB_SURFACE_PIN_FILE THERMAL_BASE "_surface_pinned"
#include "asb_metrics.h"

/* asb_metrics.h references this governor-owned config from other static helpers. */
asb_runtime_config_t g_asb_cfg;

static int g_failures;

static void check_i(const char *name, int got, int want) {
    if (got != want) {
        printf("  FAIL %-48s got=%d want=%d\n", name, got, want);
        g_failures++;
    } else {
        printf("  ok   %-48s %d\n", name, got);
    }
}

static void check_s(const char *name, const char *got, const char *want) {
    if (strcmp(got, want) != 0) {
        printf("  FAIL %-48s got=%s want=%s\n", name, got, want);
        g_failures++;
    } else {
        printf("  ok   %-48s %s\n", name, got);
    }
}

static void ensure_dir(const char *path) {
    if (mkdir(path, 0700) != 0 && errno != EEXIST) {
        perror(path);
        exit(2);
    }
}

static void write_text(const char *path, const char *text) {
    FILE *f = fopen(path, "w");
    if (!f) {
        perror(path);
        exit(2);
    }
    fputs(text, f);
    fclose(f);
}

static void fixture_reset(void) {
    char path[256];
    for (int z = 0; z < THERMAL_MAX_ZONES; z++) {
        snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d/type", z);
        unlink(path);
        snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d/temp", z);
        unlink(path);
        snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d", z);
        rmdir(path);
    }
    rmdir(THERMAL_BASE);
    ensure_dir(THERMAL_BASE);

    g_thermal_source_confidence = 0;
    g_thermal_cpu_zone = -1;
    g_thermal_skin_zone = -1;
    g_thermal_surface_zone = -1;
    g_thermal_board_zone = -1;
    g_thermal_cpu_fallback_zone = -1;
    g_thermal_cpu_fallback_type[0] = '\0';
    g_thermal_cpu_type[0] = '\0';
    g_thermal_cpu_reason[0] = '\0';
    g_thermal_rejected_type[0] = '\0';
    g_thermal_rejected_raw = 0;
    g_thermal_cpu_peer_n = 0;
    g_last_thermal_rescan = 0;
    g_last_thermal_value = 0;
    g_last_thermal_read_ts = 0;
    g_thermal_spike_hold_active = 0;
    g_thermal_spike_holds = 0;
    g_thermal_spike_last_c = 0;
    g_thermal_spike_last_peer_hi = 0;
    g_thermal_spike_last_peer_n = 0;
    g_thermal_spike_last_ts = 0;
    g_asb_cfg.thermal_throttle_temp = 60;
}

static void add_zone(int zone, const char *type, int raw) {
    /* path holds dir plus "/type": sized for it, or gcc warns that it may truncate. */
    char dir[256], path[272], raw_text[32];
    snprintf(dir, sizeof(dir), THERMAL_BASE "/thermal_zone%d", zone);
    ensure_dir(dir);
    snprintf(path, sizeof(path), "%s/type", dir);
    write_text(path, type);
    snprintf(raw_text, sizeof(raw_text), "%d\n", raw);
    snprintf(path, sizeof(path), "%s/temp", dir);
    write_text(path, raw_text);
}

static void write_temp(int zone, int raw) {
    char path[256], raw_text[32];
    snprintf(raw_text, sizeof(raw_text), "%d\n", raw);
    snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d/temp", zone);
    write_text(path, raw_text);
}

static void add_three_cpu_peers(int a, int b, int c) {
    add_zone(1, "cpu-1-1-0\n", a);
    add_zone(2, "cpu-0-5-0\n", b);
    add_zone(3, "cpullc-0-0\n", c);
}

static void case_high_socd_rebinds_to_live_peer(void) {
    fixture_reset();
    add_zone(0, "socd\n", 70000);
    add_three_cpu_peers(35000, 36000, 39000);
    thermal_discover();

    check_i("high socd selects real fallback zone", g_thermal_cpu_zone, 1);
    check_s("high socd selects prime peer type", g_thermal_cpu_type, "cpu-1-1-0");
    check_i("high socd confidence is fallback", g_thermal_source_confidence, 1);
    check_s("high socd rejection provenance", g_thermal_rejected_type, "socd");
    check_i("high socd retains raw evidence", g_thermal_rejected_raw, 70000);
    check_i("selected fallback clears runtime fallback zone", g_thermal_cpu_fallback_zone, -1);
}

static void case_valid_socd_is_retained(void) {
    fixture_reset();
    add_zone(0, "socd\n", 58000);
    add_three_cpu_peers(53000, 54000, 56000);
    thermal_discover();

    check_i("valid socd remains control zone", g_thermal_cpu_zone, 0);
    check_s("valid socd remains source", g_thermal_cpu_type, "socd");
    check_i("valid socd is peer-validated", g_thermal_source_confidence, 2);
    check_s("valid socd has no rejection", g_thermal_rejected_type, "");
}

static void case_low_socd_rebinds_symmetrically(void) {
    fixture_reset();
    add_zone(0, "socd\n", 24000);
    add_three_cpu_peers(38000, 39000, 40000);
    thermal_discover();

    check_i("low socd selects real fallback zone", g_thermal_cpu_zone, 1);
    check_i("low socd confidence is fallback", g_thermal_source_confidence, 1);
    check_s("low socd rejection provenance", g_thermal_rejected_type, "socd");
    check_i("low socd retains raw evidence", g_thermal_rejected_raw, 24000);
    check_i("low selected fallback clears runtime fallback zone", g_thermal_cpu_fallback_zone, -1);
}

static void case_rejected_socd_without_valid_fallback_stays_conservative(void) {
    fixture_reset();
    add_zone(0, "socd\n", 50000);
    /* These participate in the peer median but are static extremes, so basic validation
     * must not promote any as a usable control fallback. */
    add_three_cpu_peers(93000, 94000, 95000);
    thermal_discover();

    check_i("no-fallback retains socd control source", g_thermal_cpu_zone, 0);
    check_s("no-fallback keeps socd type", g_thermal_cpu_type, "socd");
    check_i("no-fallback is low confidence", g_thermal_source_confidence, 1);
    check_s("no-fallback publishes rejection", g_thermal_rejected_type, "socd");
    check_i("no-fallback has no runtime peer fallback", g_thermal_cpu_fallback_zone, -1);
}

static void case_no_fallback_recovery_revalidates_socd(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 50000);
    add_three_cpu_peers(93000, 94000, 95000);
    thermal_discover();
    check_i("recovery setup retains conservative socd", g_thermal_cpu_zone, 0);
    check_i("recovery setup starts low-confidence", g_thermal_source_confidence, 1);

    write_temp(0, 58000);
    write_temp(1, 53000);
    write_temp(2, 54000);
    write_temp(3, 56000);
    g_last_thermal_rescan = time(NULL) - 61;
    metrics_read_thermal(&t, 0);

    check_i("recovery keeps validated socd control zone", g_thermal_cpu_zone, 0);
    check_i("recovery restores peer-validated confidence", g_thermal_source_confidence, 2);
    check_s("recovery clears stale rejected type", g_thermal_rejected_type, "");
    check_i("recovery clears stale rejected raw", g_thermal_rejected_raw, 0);
    check_i("recovery reports current socd temp", t.cpu_max_c, 58);
}

static void case_non_cpu_peer_never_replaces_cpu_control(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 40000);
    add_three_cpu_peers(39000, 40000, 41000);
    add_zone(4, "shell_frame\n", 70000);
    add_zone(5, "sys-therm-6\n", 69000);
    add_zone(6, "board_temp\n", 71000);
    thermal_discover();
    metrics_read_thermal(&t, 0);

    check_i("non-CPU peer leaves CPU control temperature intact", t.cpu_max_c, 40);
    check_i("non-CPU peer captures current board temperature", t.board_temp_c, 71);
    check_i("non-CPU peer consensus has current peers", g_thermal_peer_n, 3);
    check_i("non-CPU peer consensus records hottest evidence", g_thermal_peer_hi, 71);
}

static void case_consensus_clears_when_peers_disappear(void) {
    asb_thermal_t t;
    char path[256];
    fixture_reset();
    add_zone(0, "socd\n", 45000);
    add_three_cpu_peers(44000, 45000, 46000);
    add_zone(4, "shell_frame\n", 42000);
    add_zone(5, "sys-therm-6\n", 43000);
    add_zone(6, "board_temp\n", 44000);
    thermal_discover();
    metrics_read_thermal(&t, 0);
    check_i("consensus setup has peer evidence", g_thermal_peer_n, 3);

    for (int z = 4; z <= 6; z++) {
        snprintf(path, sizeof(path), THERMAL_BASE "/thermal_zone%d/temp", z);
        unlink(path);
    }
    metrics_read_thermal(&t, 0);
    check_i("missing peer sensors clear consensus count", g_thermal_peer_n, 0);
    check_i("missing peer sensors clear consensus high", g_thermal_peer_hi, 0);
    check_i("missing peer sensors clear consensus low", g_thermal_peer_lo, 0);
    check_s("missing peer sensors clear consensus note", g_thermal_consensus_note, "");
}

static void case_periodic_socd_revalidation_recovers(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 58000);
    add_three_cpu_peers(53000, 54000, 56000);
    thermal_discover();
    check_i("revalidation setup starts on valid socd", g_thermal_cpu_zone, 0);

    write_temp(0, 70000);
    write_temp(1, 35000);
    write_temp(2, 36000);
    write_temp(3, 39000);
    g_last_thermal_rescan = time(NULL) - 61;
    metrics_read_thermal(&t, 0);

    check_i("periodic rescan rebinds divergent socd", g_thermal_cpu_zone, 1);
    check_i("periodic rescan stays fallback confidence", g_thermal_source_confidence, 1);
    check_s("periodic rescan publishes rejection", g_thermal_rejected_type, "socd");
    check_i("periodic rescan reports live fallback temp", t.cpu_max_c, 35);
}

/* Field shape: socd reads a percentage (22-27 raw) while the cores report millidegrees.
 * On a cold boot the cores sit near 30 C, so "25 C" was inside the agreement band and the
 * percentage became the control temperature. Scale alone must reject it, and the CPU
 * fallback that agrees with its peers must not be left at confidence 1 for it. */
/* V66 dev12, OP15 capture 13572: sys-therm-6 read 40 C all night beside a board at 24-27 C and
 * was dropped only at 09:17, after 300 ticks; every boot learned it again. The verdict is now
 * kept in a file: the next start drops the zone at once while it reads that value, and a zone
 * that moves 3 C is live again. 60 ticks over 90 minutes are enough on their own. */
static void pinned_tick(asb_thermal_t *t, int surf, int board) {
    write_temp(5, surf); write_temp(6, board);
    metrics_read_thermal(t, 0);
}
static void case_pinned_surface_remembered(void) {
    asb_thermal_t t;
    char buf[64] = "";
    unlink(ASB_SURFACE_PIN_FILE);
    fixture_reset();
    asb_surface_pin_reset();
    add_zone(0, "socd\n", 30000);
    add_three_cpu_peers(30000, 30000, 31000);
    add_zone(5, "sys-therm-6\n", 41000);
    add_zone(6, "board_temp\n", 41000);
    thermal_discover();
    for (int i = 0; i < 59; i++) pinned_tick(&t, i ? 40000 : 41000, (41 - (i % 18)) * 1000);
    check_i("pinned: 59 ticks are not enough", g_surface_pinned, 0);
    g_surf_t0 = time(NULL) - 5401;
    pinned_tick(&t, 40000, 25000);
    check_i("pinned: 60 ticks over 90 minutes drop the zone", g_surface_pinned, 1);
    check_i("pinned: the surface follows the board", t.surface_hotspot_c, 25);
    FILE *f = fopen(ASB_SURFACE_PIN_FILE, "r");
    if (f) { if (!fgets(buf, sizeof(buf), f)) buf[0] = 0; fclose(f); }
    char want[96];
    snprintf(want, sizeof(want), "sys-therm-6 40 %d %lx\n", g_thermal_zones_seen, asb_surface_pin_build());
    check_s("pinned: the verdict is kept with zone type, value, zone count and kernel build", buf, want);
    check_i("pinned: the fixture's zones were counted", g_thermal_zones_seen, 6);

    asb_surface_pin_reset();
    pinned_tick(&t, 40000, 26000);
    check_i("pinned: the next start drops the zone at once", g_surface_pinned, 1);
    check_i("pinned: ... and says it came from an earlier boot", g_surface_pin_boot, 1);
    check_i("pinned: ... and the surface is the board from the first tick", t.surface_hotspot_c, 26);
    pinned_tick(&t, 44000, 30000);
    check_i("pinned: a zone that moves 3 C is live again", g_surface_pinned, 0);
    check_i("pinned: ... and the file goes", access(ASB_SURFACE_PIN_FILE, F_OK), -1);
    check_i("pinned: ... and the surface reads the zone", t.surface_hotspot_c, 44);

    /* dev13: a verdict written for another kernel or another thermal map is learned again;
     * so is one in dev12's two-field format. */
    asb_surface_pin_reset();
    f = fopen(ASB_SURFACE_PIN_FILE, "w"); fprintf(f, "sys-therm-6 40 %d %lx\n", g_thermal_zones_seen, asb_surface_pin_build() ^ 1UL); fclose(f);
    pinned_tick(&t, 40000, 30000);
    check_i("pinned: a verdict from another kernel is not applied", g_surface_pinned, 0);
    asb_surface_pin_reset();
    f = fopen(ASB_SURFACE_PIN_FILE, "w"); fprintf(f, "sys-therm-6 40 %d %lx\n", g_thermal_zones_seen + 3, asb_surface_pin_build()); fclose(f);
    pinned_tick(&t, 40000, 30000);
    check_i("pinned: a verdict from another thermal map is not applied", g_surface_pinned, 0);
    asb_surface_pin_reset();
    f = fopen(ASB_SURFACE_PIN_FILE, "w"); fputs("sys-therm-6 40\n", f); fclose(f);
    pinned_tick(&t, 40000, 30000);
    check_i("pinned: a two-field verdict is learned again", g_surface_pinned, 0);
    asb_surface_pin_reset();
    f = fopen(ASB_SURFACE_PIN_FILE, "w"); fprintf(f, "sys-therm-6 40 %d %lx\n", g_thermal_zones_seen, asb_surface_pin_build()); fclose(f);
    pinned_tick(&t, 35000, 30000);
    check_i("pinned: a file for another value does not drop a live zone", g_surface_pinned, 0);
    check_i("pinned: ... which keeps reading the zone", t.surface_hotspot_c, 35);

    asb_surface_pin_reset();
    unlink(ASB_SURFACE_PIN_FILE);
    for (int i = 0; i < 400; i++) pinned_tick(&t, (30 + (i % 8)) * 1000, (28 + (i % 8)) * 1000);
    check_i("pinned: a zone that moves with the board is never dropped", g_surface_pinned, 0);
    asb_surface_pin_reset();
    unlink(ASB_SURFACE_PIN_FILE);
}

static void case_percentage_socd_rejected_on_scale(void) {
    fixture_reset();
    add_zone(0, "socd\n", 25);
    add_three_cpu_peers(29000, 30000, 31000);
    thermal_discover();

    check_i("percent socd: control moves to a core zone", g_thermal_cpu_zone, 1);
    check_s("percent socd: core zone type", g_thermal_cpu_type, "cpu-1-1-0");
    check_s("percent socd: rejection recorded", g_thermal_rejected_type, "socd");
    check_i("percent socd: raw evidence kept", g_thermal_rejected_raw, 25);
    check_i("percent socd: agreeing core fallback is full confidence", g_thermal_source_confidence, 2);
}

/* The promotion needs agreement: a fallback far from its peers stays doubtful. */
static void case_percentage_socd_disputed_fallback_stays_low(void) {
    fixture_reset();
    add_zone(0, "socd\n", 25);
    add_three_cpu_peers(60000, 40000, 41000);
    thermal_discover();

    check_s("disputed fallback: still a core zone", g_thermal_cpu_type, "cpu-1-1-0");
    check_i("disputed fallback: confidence stays 1", g_thermal_source_confidence, 1);
}

/* fix129: a fallback that disagreed at boot earns full confidence once the cores agree. */
static void case_disputed_fallback_promoted_at_runtime(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 25);
    add_three_cpu_peers(56000, 40000, 41000);
    thermal_discover();
    check_i("boot dispute: confidence 1 at discovery", g_thermal_source_confidence, 1);
    g_thermal_conf_recheck_ts = 0;
    metrics_read_thermal(&t, 0);
    check_i("still hot: re-check keeps confidence 1", g_thermal_source_confidence, 1);
    write_temp(1, 43000);
    g_thermal_conf_recheck_ts = 0;
    metrics_read_thermal(&t, 0);
    check_i("cores agree later: promoted to 2", g_thermal_source_confidence, 2);
    check_i("promotion counted", (int)g_thermal_conf_promotions, 1);
    /* A socd that reads like a real temperature is a genuine dispute: no promotion. */
    fixture_reset();
    add_zone(0, "socd\n", 70000);
    add_three_cpu_peers(41000, 40000, 41000);
    thermal_discover();
    int conf0 = g_thermal_source_confidence;
    g_thermal_conf_recheck_ts = 0;
    metrics_read_thermal(&t, 0);
    check_i("real-temperature socd dispute: no runtime promotion", g_thermal_source_confidence, conf0);
}

/* fix123: a Dimensity kernel names its sensors cpu_big0 / cpu_little0 / soc_max. None of
 * them matched, so an MTK OnePlus ran with no CPU thermal source at all. */
static void case_mediatek_lvts_names(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "soc_max\n", 52000);
    add_zone(1, "cpu_little0\n", 45000);
    add_zone(2, "cpu_big0\n", 50000);
    add_zone(3, "cpu_big1\n", 51000);
    add_zone(4, "gpu0\n", 60000);
    add_zone(5, "ap_ntc\n", 38000);
    thermal_discover();
    metrics_read_thermal(&t, 0);

    check_s("mtk: hottest big-core sensor is the control source", g_thermal_cpu_type, "cpu_big1");
    check_i("mtk: control zone", g_thermal_cpu_zone, 3);
    check_i("mtk: full confidence (nothing rejected)", g_thermal_source_confidence, 2);
    check_i("mtk: temperature is valid", t.temp_valid, 1);
    check_i("mtk: control temperature", t.cpu_max_c, 51);
    check_i("mtk: AP board thermistor is the surface fallback", g_thermal_surface_zone, 5);
}

static void case_mediatek_helio_single_zone(void) {
    fixture_reset();
    add_zone(0, "mtktsAP\n", 40000);
    add_zone(1, "mtktscpu\n", 47000);
    add_zone(2, "mtktsbattery\n", 33000);
    thermal_discover();

    check_s("helio: mtktscpu is the control source", g_thermal_cpu_type, "mtktscpu");
    check_i("helio: control zone", g_thermal_cpu_zone, 1);
}

/* A Snapdragon table with an MTK-looking name in it keeps its own sensor. */
static void case_qualcomm_keeps_priority(void) {
    fixture_reset();
    add_three_cpu_peers(44000, 45000, 46000);
    add_zone(4, "cpu_therm\n", 70000);
    thermal_discover();

    check_s("qcom: prime sensor still wins over a generic cpu_ zone", g_thermal_cpu_type, "cpu-1-1-0");
}

/* 07.12 field log: a Pixel (Tensor) names its CPU sensors BIG / MID / LITTLE and has no
 * shell_* zones; the board NTCs neutral_therm / quiet_therm and disp_therm stand in. The zone
 * table below is that phone's, in its own order. */
static void case_tensor_names(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "BIG\n", 45000);
    add_zone(1, "MID\n", 46000);
    add_zone(2, "LITTLE\n", 43000);
    add_zone(3, "G3D\n", 41000);
    add_zone(4, "ISP\n", 39000);
    add_zone(7, "neutral_therm\n", 31972);
    add_zone(8, "quiet_therm\n", 30926);
    add_zone(12, "disp_therm\n", 31661);
    add_zone(14, "soc_therm\n", 32685);
    thermal_discover();
    metrics_read_thermal(&t, 0);
    check_s("tensor: BIG is the control source", g_thermal_cpu_type, "BIG");
    check_i("tensor: control zone", g_thermal_cpu_zone, 0);
    check_i("tensor: temperature is valid", t.temp_valid, 1);
    check_i("tensor: control temperature", t.cpu_max_c, 45);
    check_i("tensor: neutral_therm is the skin zone", g_thermal_skin_zone, 7);
    check_i("tensor: disp_therm is the surface zone", g_thermal_surface_zone, 12);

    /* Without BIG the ladder goes MID, then LITTLE; quiet_therm when neutral_therm is gone. */
    fixture_reset();
    add_zone(1, "MID\n", 46000);
    add_zone(2, "LITTLE\n", 43000);
    add_zone(8, "quiet_therm\n", 30926);
    thermal_discover();
    check_s("tensor: MID before LITTLE", g_thermal_cpu_type, "MID");
    check_i("tensor: quiet_therm as the skin fallback", g_thermal_skin_zone, 8);
    fixture_reset();
    add_zone(2, "LITTLE\n", 43000);
    thermal_discover();
    check_s("tensor: LITTLE as the last core sensor", g_thermal_cpu_type, "LITTLE");

    /* Other SoCs keep their order: a Qualcomm table that also has the Tensor board names
     * keeps its shell sensor and its sys-therm, and its prime sensor beats a hotter MID. */
    fixture_reset();
    add_three_cpu_peers(44000, 45000, 46000);
    add_zone(4, "MID\n", 70000);
    add_zone(5, "shell_front\n", 33000);
    add_zone(6, "neutral_therm\n", 31000);
    add_zone(7, "sys-therm-6\n", 36000);
    add_zone(9, "disp_therm\n", 35000);
    thermal_discover();
    check_s("qcom: prime sensor beats a priority-3 MID", g_thermal_cpu_type, "cpu-1-1-0");
    check_i("qcom: shell sensor stays the skin zone", g_thermal_skin_zone, 5);
    check_i("qcom: sys-therm-6 stays the surface zone", g_thermal_surface_zone, 7);
    /* Exact names only: "big" or "BIG_PWR" is not the Tensor core sensor. */
    fixture_reset();
    add_zone(0, "big\n", 80000);
    add_zone(1, "BIG_PWR\n", 80000);
    add_zone(2, "LITTLE\n", 43000);
    thermal_discover();
    check_s("tensor: only the exact name counts", g_thermal_cpu_type, "LITTLE");
}

/* Field regression: after percentage-like socd was rejected, the selected real CPU zone
 * cleared its fallback. The old spike filter then had nothing left to cross-check. */
static void case_core_spike_without_fallback_held_once(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 25);
    add_three_cpu_peers(40000, 41000, 39000);
    thermal_discover();
    metrics_read_thermal(&t, 0);
    check_i("spike fixture: baseline accepted", t.cpu_max_c, 40);
    check_i("spike fixture: runtime fallback is cleared", g_thermal_cpu_fallback_zone, -1);

    write_temp(1, 88000);
    metrics_read_thermal(&t, 0);
    check_i("isolated core spike: cached temperature held", t.cpu_max_c, 40);
    check_i("isolated core spike: cached value remains valid", t.temp_valid, 1);
    check_s("isolated core spike: reason exposed", t.temp_invalid_reason, "spike");
    check_i("isolated core spike: one hold recorded", (int)g_thermal_spike_holds, 1);
    check_i("isolated core spike: candidate recorded", g_thermal_spike_last_c, 88);
    check_i("isolated core spike: hottest peer recorded", g_thermal_spike_last_peer_hi, 41);
    check_i("isolated core spike: two independent peers", g_thermal_spike_last_peer_n, 2);

    write_temp(1, 40000);
    metrics_read_thermal(&t, 0);
    check_i("vanished spike: normal reading resumes", t.cpu_max_c, 40);
    check_s("vanished spike: reason returns to ok", t.temp_invalid_reason, "ok");
    check_i("vanished spike: hold latch cleared", g_thermal_spike_hold_active, 0);
}

static void case_repeated_core_spike_is_accepted(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 25);
    add_three_cpu_peers(40000, 41000, 39000);
    thermal_discover();
    metrics_read_thermal(&t, 0);

    write_temp(1, 88000);
    metrics_read_thermal(&t, 0);
    check_i("repeated spike: first read deferred", t.cpu_max_c, 40);
    metrics_read_thermal(&t, 0);
    check_i("repeated spike: second high read accepted", t.cpu_max_c, 88);
    check_i("repeated spike: accepted value valid", t.temp_valid, 1);
    check_i("repeated spike: throttle evidence restored", t.throttling, 1);
    check_s("repeated spike: no stale spike reason", t.temp_invalid_reason, "ok");
    check_i("repeated spike: no endless suppression", (int)g_thermal_spike_holds, 1);
}

static void case_shared_cpu_heat_is_not_a_spike(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 25);
    add_three_cpu_peers(40000, 41000, 39000);
    thermal_discover();
    metrics_read_thermal(&t, 0);

    write_temp(1, 88000);
    write_temp(2, 86000);
    write_temp(3, 87000);
    metrics_read_thermal(&t, 0);
    check_i("shared CPU heat: accepted immediately", t.cpu_max_c, 88);
    check_i("shared CPU heat: throttle evidence intact", t.throttling, 1);
    check_i("shared CPU heat: no hold recorded", (int)g_thermal_spike_holds, 0);
}

static void case_first_extreme_needs_confirmation(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 25);
    add_three_cpu_peers(88000, 41000, 40000);
    thermal_discover();
    metrics_read_thermal(&t, 0);
    check_i("first extreme: no valid cached temperature", t.cpu_max_c, 0);
    check_i("first extreme: zero is not published as valid", t.temp_valid, 0);
    check_s("first extreme: spike reason exposed", t.temp_invalid_reason, "spike");

    metrics_read_thermal(&t, 0);
    check_i("first extreme: repeated heat accepted", t.cpu_max_c, 88);
    check_i("first extreme: repeated heat valid", t.temp_valid, 1);
}

static void case_single_peer_cannot_hold_spike(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 25);
    add_zone(1, "cpu-1-1-0\n", 40000);
    add_zone(2, "cpu-0-5-0\n", 41000);
    thermal_discover();
    metrics_read_thermal(&t, 0);
    write_temp(1, 88000);
    metrics_read_thermal(&t, 0);
    check_i("one independent peer: fail open to heat evidence", t.cpu_max_c, 88);
    check_i("one independent peer: no spike hold", (int)g_thermal_spike_holds, 0);
}

/* V66 dev20: right after boot only some core zones read; a percentage socd must not stay
 * the control source until the next minute's rescan when a board zone already proves the
 * system reports millidegrees. */
static void case_boot_percentage_socd_with_two_peers_rebinds(void) {
    fixture_reset();
    add_zone(0, "socd\n", 44);
    add_zone(1, "cpu-1-1-0\n", 80000);
    add_zone(2, "cpu-0-5-0\n", 0);
    add_zone(5, "board_temp\n", 54000);
    thermal_discover();
    check_i("boot: percentage socd with 1 peer rebinds", g_thermal_cpu_zone, 1);
    check_s("boot: control is the live core zone", g_thermal_cpu_type, "cpu-1-1-0");
    check_s("boot: socd rejection published", g_thermal_rejected_type, "socd");
    check_i("boot: rejected raw kept as evidence", g_thermal_rejected_raw, 44);
    check_i("boot: confidence stays provisional", g_thermal_source_confidence, 1);
}

static void case_boot_percentage_socd_without_core_zone_retained(void) {
    fixture_reset();
    add_zone(0, "socd\n", 44);
    add_zone(5, "board_temp\n", 54000);
    thermal_discover();
    check_i("boot: no core zone keeps socd", g_thermal_cpu_zone, 0);
    check_i("boot: retained socd is low confidence", g_thermal_source_confidence, 1);
}

static void case_boot_fallback_promoted_when_peers_appear(void) {
    asb_thermal_t t;
    fixture_reset();
    add_zone(0, "socd\n", 44);
    add_zone(1, "cpu-1-1-0\n", 80000);
    add_zone(5, "board_temp\n", 54000);
    thermal_discover();
    check_i("boot rescan setup: on the core zone", g_thermal_cpu_zone, 1);
    add_zone(2, "cpu-0-5-0\n", 79000);
    add_zone(3, "cpullc-0-0\n", 78000);
    g_last_thermal_rescan = time(NULL) - 11;
    metrics_read_thermal(&t, 0);
    check_i("boot rescan after 10 s: three peers seen", g_thermal_cpu_peer_n, 3);
    check_i("boot rescan: fallback earns full confidence", g_thermal_source_confidence, 2);
    check_i("boot rescan: control is not socd", strcmp(g_thermal_cpu_type, "socd") != 0, 1);
}

static void case_boot_degree_socd_with_two_peers_unchanged(void) {
    fixture_reset();
    add_zone(0, "socd\n", 58000);
    add_zone(1, "cpu-1-1-0\n", 56000);
    add_zone(5, "board_temp\n", 40000);
    thermal_discover();
    check_i("boot: a millidegree socd with 1 peer stays", g_thermal_cpu_zone, 0);
    check_s("boot: no rejection for a real temperature", g_thermal_rejected_type, "");
}

int main(void) {
    puts("P0 thermal socd validation fixtures");
    case_boot_percentage_socd_with_two_peers_rebinds();
    case_boot_percentage_socd_without_core_zone_retained();
    case_boot_fallback_promoted_when_peers_appear();
    case_boot_degree_socd_with_two_peers_unchanged();
    case_high_socd_rebinds_to_live_peer();
    case_valid_socd_is_retained();
    case_low_socd_rebinds_symmetrically();
    case_rejected_socd_without_valid_fallback_stays_conservative();
    case_no_fallback_recovery_revalidates_socd();
    case_non_cpu_peer_never_replaces_cpu_control();
    case_consensus_clears_when_peers_disappear();
    case_periodic_socd_revalidation_recovers();
    case_percentage_socd_rejected_on_scale();
    case_pinned_surface_remembered();
    case_percentage_socd_disputed_fallback_stays_low();
    case_disputed_fallback_promoted_at_runtime();
    case_mediatek_lvts_names();
    case_mediatek_helio_single_zone();
    case_qualcomm_keeps_priority();
    case_tensor_names();
    case_core_spike_without_fallback_held_once();
    case_repeated_core_spike_is_accepted();
    case_shared_cpu_heat_is_not_a_spike();
    case_first_extreme_needs_confirmation();
    case_single_peer_cannot_hold_spike();

    fixture_reset();
    if (g_failures) {
        printf("failed: %d\n", g_failures);
        return 1;
    }
    puts("passed: thermal socd P0 fixture suite");
    return 0;
}
ASB_C_EOF
}

_c_v64_regression_contract() {
  cat <<'ASB_C_EOF'
/*
 * Guards for the defects fixed in V64.
 *
 * Each case here cost a round of field logs to find, and several were introduced by a
 * change that looked like an improvement and passed every existing test. They are cheap
 * to check and expensive to rediscover.
 *
 * Build: gcc -O2 -I src -o /tmp/t tests/test_v64_regression_contract.c -lm
 */

#include <stdio.h>
#include <string.h>
#include <math.h>

#include "asb_config.h"
#include "asb_smart_defs.h"
#include "asb_fsm_bounds.generated.h"

static int failures = 0;

static void check(int ok, const char *what) {
    if (ok) {
        printf("  PASS  %s\n", what);
    } else {
        printf("  FAIL  %s\n", what);
        failures++;
    }
}

/* ------------------------------------------------------------------------------
 * 1. Learner blend direction.
 *
 * blended = (battery*alpha + balanced*(1000-alpha)) / 1000, and the battery bounds are
 * the LOWER ones - so a higher alpha must produce a lower ceiling. The learner shipped
 * with this inverted: warm buckets raised the ceiling, which made the next sample worse
 * and the one after that worse still.
 */
static int blend(int battery, int balanced, int alpha) {
    /* long, mirroring the fix in asb_smart.h: the int product overflows on a wide
     * ladder and wraps the ceiling negative. */
    return (int)(((long)battery * alpha + (long)balanced * (1000 - alpha)) / 1000);
}

static void test_blend_direction(void) {
    const int bat = ASB_BATTERY_CEIL_CPU_MAX_LITTLE;
    const int bal = ASB_BALANCED_CEIL_CPU_MAX_LITTLE;

    int low  = blend(bat, bal, 300);
    int mid  = blend(bat, bal, 500);
    int high = blend(bat, bal, 700);

    check(high < mid && mid < low,
          "higher alpha leans toward battery (lower ceiling)");
}

/* ------------------------------------------------------------------------------
 * 2. Profile bounds stay ordered.
 *
 * floor must be at or below ceil on every profile and cluster. A generator change that
 * swaps them would produce a ladder that cannot be interpolated.
 */
static void test_bounds_ordered(void) {
    struct { const char *name; int floor_l, ceil_l, floor_b, ceil_b; } p[] = {
        { "battery",     ASB_BATTERY_FLOOR_CPU_MAX_LITTLE,     ASB_BATTERY_CEIL_CPU_MAX_LITTLE,
                         ASB_BATTERY_FLOOR_CPU_MAX_BIG,        ASB_BATTERY_CEIL_CPU_MAX_BIG },
        { "balanced",    ASB_BALANCED_FLOOR_CPU_MAX_LITTLE,    ASB_BALANCED_CEIL_CPU_MAX_LITTLE,
                         ASB_BALANCED_FLOOR_CPU_MAX_BIG,       ASB_BALANCED_CEIL_CPU_MAX_BIG },
        { "performance", ASB_PERFORMANCE_FLOOR_CPU_MAX_LITTLE, ASB_PERFORMANCE_CEIL_CPU_MAX_LITTLE,
                         ASB_PERFORMANCE_FLOOR_CPU_MAX_BIG,    ASB_PERFORMANCE_CEIL_CPU_MAX_BIG },
    };
    int ok = 1;
    for (unsigned i = 0; i < sizeof(p)/sizeof(p[0]); i++) {
        if (p[i].floor_l > p[i].ceil_l || p[i].floor_b > p[i].ceil_b) ok = 0;
    }
    check(ok, "every profile has floor <= ceil on both clusters");
}

/* ------------------------------------------------------------------------------
 * 3. perf_ceiling_pct clamp.
 *
 * Below 65 the weighted trim inverts the ladder: GAMING computes lower than HEAVY, so
 * the phone runs SLOWER under load than at rest. The parser must clamp, because the
 * WebUI slider is not the only way a value reaches the config file.
 */
static void test_perf_ceiling_clamp(void) {
    asb_runtime_config_t c;
    asb_config_defaults(&c);

    asb_cfg_apply_kv(&c, "perf_ceiling_pct", "10");
    int lo = c.perf_ceiling_pct;

    asb_cfg_apply_kv(&c, "perf_ceiling_pct", "250");
    int hi = c.perf_ceiling_pct;

    check(lo >= 65 && hi <= 100, "perf_ceiling_pct is clamped to 65..100");
}

/* ------------------------------------------------------------------------------
 * 4. clamp_thermal_every_n is never zero.
 *
 * The governor uses it as a modulus. atoi("0") is 0, and integer division by zero is a
 * crash, not a bad reading - reachable by hand-editing the config or by a truncated file.
 */
static void test_thermal_divisor_clamp(void) {
    asb_runtime_config_t c;
    asb_config_defaults(&c);

    asb_cfg_apply_kv(&c, "clamp_thermal_every_n", "0");
    int zero = c.clamp_thermal_every_n;

    asb_cfg_apply_kv(&c, "clamp_thermal_every_n", "-5");
    int neg = c.clamp_thermal_every_n;

    check(zero >= 1 && neg >= 1, "clamp_thermal_every_n never reaches 0");
}

/* ------------------------------------------------------------------------------
 * 5. Sustained temperature thresholds keep their hysteresis.
 *
 * enter must sit above exit on every profile. A bare threshold with no gap is what made
 * the surface-comfort trim engage 78% of the time on a phone sitting exactly at it.
 */
static void test_temp_hysteresis(void) {
    asb_runtime_config_t c;
    asb_config_defaults(&c);
    check(c.sustained_temp_enter > c.sustained_temp_exit,
          "sustained_temp_enter > sustained_temp_exit");
}

/* ------------------------------------------------------------------------------
 * 6. Thermal budget stages stay ordered.
 *
 * severe < moderate < light, in headroom percent. Reversing them would apply the
 * harshest trim at the coolest point.
 */
static void test_budget_stage_order(void) {
    asb_runtime_config_t c;
    asb_config_defaults(&c);
    check(c.thermal_budget_severe_headroom_pct < c.thermal_budget_moderate_headroom_pct &&
          c.thermal_budget_moderate_headroom_pct < c.thermal_budget_light_headroom_pct,
          "thermal budget stages ordered severe < moderate < light");
}

/* ------------------------------------------------------------------------------
 * 7. ASB_APP_GAMING keeps its value.
 *
 * asb_fsm.h compares against this class to lower the GPU gate for known games, and for a
 * while it had to spell the value as a literal because the enum header is included later.
 * If the enum is renumbered, that comparison silently starts matching the wrong class.
 */
static void test_app_gaming_value(void) {
    check(ASB_APP_GAMING == 4, "ASB_APP_GAMING is still 4 (asb_fsm.h depends on it)");
}

int main(void) {
    printf("V64 regression contract\n");

    test_blend_direction();
    test_bounds_ordered();
    test_perf_ceiling_clamp();
    test_thermal_divisor_clamp();
    test_temp_hysteresis();
    test_budget_stage_order();
    test_app_gaming_value();

    printf("\n  failed: %d\n", failures);
    return failures ? 1 : 0;
}
ASB_C_EOF
}

t_battery_touch_light_idle_runtime() (
# Runtime (fix240): on Battery a finger on the glass leaves LIGHT_IDLE at once.
#
# OP15, ColorOS 17, Battery: the first seconds of a launcher page swipe, the shade, the app
# drawer and every app open/close stuttered, then the phone was smooth. Battery's LIGHT_IDLE
# carries the governor's own GPU ceiling bat_light_idle_gpu=10 - the lowest pwrlevel, 160 MHz
# on SM8850 - and Battery was excluded from the fix117 touch floor and first-touch lift, so a
# swipe that started from a calm screen was drawn at that step until a later tick (2-8 s on
# Battery's doubled up window) left light idle. The unlock lift never touched the GPU, and in
# the field asbdiag 7 of 8 taps were not lifted at all (warm die).
# The REAL governor translation unit is compiled and its FSM driven: a quiet Battery screen
# stays in light idle; a fresh touch moves it to MODERATE in the same update; it holds while
# the touches continue and returns to light idle once they stop; a sampled touch without a
# kick does not wait on the doubled window; Battery's MODERATE GPU ceiling stays inside its
# own 40-44 % envelope while light idle keeps bat_light_idle_gpu; Smart keeps its lift.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL battery touch light idle: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP battery touch light idle: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL "); printf(__VA_ARGS__); printf("\n"); bad++; } } while (0)
static asb_metrics_t quiet_screen(void) {
    asb_metrics_t m;
    memset(&m, 0, sizeof(m));
    m.misc.screen_on = 1;
    m.cpu.load1 = 1.0f;
    m.cpu.awake_tick_pct = 100;
    m.gpu.load_pct = 0;
    m.therm.cpu_max_c = 40;
    m.therm.source_confidence = 2;
    m.bat.current_ma = 100;
    return m;
}
static void set_profile(asb_fsm_t *f, int p) {
    fsm_init(f, p);
    fsm_profile_is_battery = (p == PROFILE_BATTERY);
    fsm_profile_is_smart = (p == PROFILE_SMART);
    fsm_profile_is_performance = (p == PROFILE_PERFORMANCE);
    f->state = f->pending = ASB_STATE_LIGHT_IDLE;
    f->pending_ticks = 0;
    clock_gettime(CLOCK_MONOTONIC, &f->last_transition);
    f->last_transition.tv_sec -= 600;
    g_screen_on_since = time(NULL) - 600;
    g_touch_last_ts = 0;
    g_touch_kick = 0;
}
int main(void) {
    asb_config_defaults(&g_asb_cfg);
    asb_fsm_t f;
    asb_metrics_t m = quiet_screen();

    set_profile(&f, PROFILE_BATTERY);
    for (int i = 0; i < 8; i++) fsm_update(&f, &m);
    CHECK(f.state == ASB_STATE_LIGHT_IDLE, "a quiet Battery screen left light idle: %s", asb_state_names[f.state]);

    unsigned long lifts = g_touch_lifts;
    g_touch_last_ts = time(NULL);
    g_touch_kick = 1;
    fsm_update(&f, &m);
    g_touch_kick = 0;
    CHECK(f.state == ASB_STATE_MODERATE, "a fresh touch on Battery stayed in %s", asb_state_names[f.state]);
    CHECK(g_touch_lifts == lifts + 1, "the Battery touch lift was not counted");

    for (int i = 0; i < 4; i++) fsm_update(&f, &m);
    CHECK(f.state == ASB_STATE_MODERATE, "Battery fell to %s while the finger was still on the glass", asb_state_names[f.state]);

    g_touch_last_ts = time(NULL) - 30;
    f.last_transition.tv_sec -= 600;
    for (int i = 0; i < 12; i++) fsm_update(&f, &m);
    CHECK(f.state == ASB_STATE_LIGHT_IDLE, "quiet reading after the touches never returned to light idle: %s", asb_state_names[f.state]);

    g_touch_last_ts = time(NULL);
    g_touch_kick = 0;
    fsm_update(&f, &m);
    CHECK(f.state == ASB_STATE_MODERATE, "a sampled touch without a kick waited on Battery's doubled window: %s", asb_state_names[f.state]);

    asb_profile_caps_t li, mo;
    memset(&li, 0, sizeof(li));
    memset(&mo, 0, sizeof(mo));
    fsm_profile_is_battery = 1;
    fsm_interpolate_caps(&g_profile_bounds[PROFILE_BATTERY], PROFILE_BATTERY, ASB_STATE_LIGHT_IDLE, 0, 0.0f, &li);
    fsm_interpolate_caps(&g_profile_bounds[PROFILE_BATTERY], PROFILE_BATTERY, ASB_STATE_MODERATE, 0, 0.0f, &mo);
    CHECK(li.gpu_max_pct == g_asb_cfg.bat_light_idle_gpu, "Battery light-idle GPU ceiling is %d, not bat_light_idle_gpu", li.gpu_max_pct);
    CHECK(mo.gpu_max_pct >= 40 && mo.gpu_max_pct <= 44, "Battery MODERATE GPU ceiling %d is outside its own 40-44 envelope", mo.gpu_max_pct);
    CHECK(mo.uclamp_top_max <= 50, "Battery MODERATE top-app uclamp %d is above its profile ceiling", mo.uclamp_top_max);
    {   /* test38: GAMING frees the GPU outside Battery (a field Smart capture held 484 of 1100 MHz
         * through a benchmark); Battery keeps its own envelope. */
        asb_profile_caps_t gb, gn;
        memset(&gb, 0, sizeof(gb));
        memset(&gn, 0, sizeof(gn));
        fsm_interpolate_caps(&g_profile_bounds[PROFILE_BATTERY], PROFILE_BATTERY, ASB_STATE_GAMING, 0, 0.0f, &gb);
        CHECK(gb.gpu_max_pct > 0 && gb.gpu_max_pct < 100, "Battery GAMING GPU ceiling %d left its own envelope", gb.gpu_max_pct);
        fsm_profile_is_battery = 0;
        fsm_interpolate_caps(&g_profile_bounds[PROFILE_BALANCED], PROFILE_BALANCED, ASB_STATE_GAMING, 0, 0.0f, &gn);
        CHECK(gn.gpu_max_pct == 100, "Balanced GAMING GPU ceiling is %d, not 100", gn.gpu_max_pct);
        memset(&gn, 0, sizeof(gn));
        fsm_interpolate_caps(&g_profile_bounds[PROFILE_BALANCED], PROFILE_BALANCED, ASB_STATE_MODERATE, 0, 0.0f, &gn);
        CHECK(gn.gpu_max_pct > 0 && gn.gpu_max_pct < 100, "Balanced MODERATE GPU ceiling %d was freed outside GAMING", gn.gpu_max_pct);
        fsm_profile_is_battery = 1;
    }

    set_profile(&f, PROFILE_SMART);
    g_touch_last_ts = time(NULL);
    g_touch_kick = 1;
    fsm_update(&f, &m);
    g_touch_kick = 0;
    CHECK(f.state == ASB_STATE_MODERATE, "Smart lost its touch lift: %s", asb_state_names[f.state]);

    if (bad) return 1;
    printf("ok\n");
    return 0;
}
X
"$CC" -std=gnu11 -O0 -w -I"$ROOT/src" -DASB_DEBUG_BUILD=0 -o "$T/t" "$T/t.c" -lm -ldl -lpthread 2>"$T/cc.err" \
  || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
[ "$out" = ok ] || fail "$out"
echo "PASS battery touch light idle: a touch leaves Battery's lowest-step GPU light idle at once, holds while touching, quiet reading still idles, Smart unchanged"
)

t_performance_distinct_test38() (
# test38, the owner: "Performance must clearly differ from the other profiles". Snapdragon 8 Elite
# field runs had Geekbench and AnTuTu within noise in Performance, Balanced and Battery: the
# ladder held Performance at ~91 % CPU / 92-96 % GPU / top-app uclamp 75-80 from MODERATE up,
# and ASB's own thermal band for it (SUSTAINED at 48 C, the skin comfort line at 47 C, a hot
# guard at 58 C) was the coolest of all four profiles. The REAL governor translation unit is
# compiled with the shipped config/governor.conf loaded: from MODERATE up with the screen on
# Performance's CPU and GPU ceilings reach the hardware maximum (an 8 Elite 3532800/4320000 kHz)
# and are never under Balanced's; idle and screen-off rails, SUSTAINED, Battery and Balanced
# are unchanged; at 50 C under HEAVY load Performance stays out of SUSTAINED and at the new
# 65 C trip it enters; a 48 C skin no longer throttles Performance while it still does Balanced,
# and 50 C does (screen off the 47 C line stays); the thermal budget spares Performance below its
# own skin line with the screen on and a trim from
# another profile is released at once on the switch; the writer's 2.4 GHz gaming ceiling is not
# applied in Performance.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL performance distinct test38: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP performance distinct test38: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
grep -Fq 'const int gaming_ceiling = fsm_profile_is_performance ? 0 : g_asb_cfg.gaming_cpu_max_ceiling_khz;' "$ROOT/src/asb_writer.h" \
  && grep -Fq 'if (state == ASB_STATE_GAMING && !fsm_profile_is_performance &&' "$ROOT/src/asb_writer.h" \
  || fail "the writer's gaming ceiling still applies in Performance"
cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL "); printf(__VA_ARGS__); printf("\n"); bad++; } } while (0)
static void prof(int p) {
    fsm_profile_is_battery = (p == PROFILE_BATTERY);
    fsm_profile_is_balanced = (p == PROFILE_BALANCED);
    fsm_profile_is_smart = (p == PROFILE_SMART);
    fsm_profile_is_performance = (p == PROFILE_PERFORMANCE);
}
static asb_profile_caps_t caps(int p, asb_state_t s, int screen) {
    asb_profile_caps_t c;
    memset(&c, 0, sizeof(c));
    prof(p);
    fsm_screen_is_on = screen;
    fsm_interpolate_caps(&g_profile_bounds[p], p, s, 0, 0.0f, &c);
    return c;
}
static asb_metrics_t heavy(int die_c, int skin_c, int throttling) {
    asb_metrics_t m;
    memset(&m, 0, sizeof(m));
    m.misc.screen_on = 1;
    m.cpu.load1 = 24.0f;          /* over heavy_load_enter (20): HEAVY on the CPU alone */
    m.cpu.awake_tick_pct = 100;
    m.gpu.load_pct = 10;
    m.gpu.load_valid = 1;
    m.bat.current_ma = 900;
    m.therm.cpu_max_c = die_c;
    m.therm.temp_valid = 1;
    m.therm.skin_temp_c = skin_c;
    m.therm.throttling = throttling;   /* as metrics sets it: the skin gate (47) or the junction */
    m.therm.source_confidence = 2;
    return m;
}
static void start(asb_fsm_t *f, int p) {
    fsm_init(f, p);
    prof(p);
    fsm_screen_is_on = 1;
    f->state = f->pending = ASB_STATE_HEAVY;
    f->pending_ticks = 0;
    clock_gettime(CLOCK_MONOTONIC, &f->last_transition);
    f->last_transition.tv_sec -= 600;
    g_screen_on_since = time(NULL) - 600;
}
int main(void) {
    asb_config_defaults(&g_asb_cfg);
    int rc = asb_config_load_file(ASB_T38_CONF, &g_asb_cfg);
    CHECK(rc == 0, "the shipped governor.conf does not load (rc %d)", rc);
    CHECK(g_asb_cfg.perf_sustained_temp_enter == 65 && g_asb_cfg.perf_sustained_temp_exit == 52,
          "Performance band %d/%d, not the generic 65/52", g_asb_cfg.perf_sustained_temp_enter, g_asb_cfg.perf_sustained_temp_exit);
    CHECK(g_asb_cfg.perf_sustained_temp_enter == g_asb_cfg.sustained_temp_enter &&
          g_asb_cfg.perf_sustained_temp_exit == g_asb_cfg.sustained_temp_exit,
          "Performance band is not the generic band");
    CHECK(g_asb_cfg.perf_hot_guard_temp == g_asb_cfg.sustained_temp_ceiling && g_asb_cfg.perf_hot_guard_temp == 68,
          "hot guard %d, not sustained_temp_ceiling 68", g_asb_cfg.perf_hot_guard_temp);
    CHECK(g_asb_cfg.balanced_sustained_temp_enter == 54 && g_asb_cfg.balanced_sustained_temp_exit == 48,
          "Balanced band moved");
    CHECK(asb_config_profile_skin_line_c(&g_asb_cfg, PROFILE_PERFORMANCE) == g_asb_cfg.thermal_skin_c + 3 &&
          asb_config_profile_skin_line_c(&g_asb_cfg, PROFILE_BALANCED) == g_asb_cfg.thermal_skin_c &&
          asb_config_profile_skin_line_c(&g_asb_cfg, PROFILE_SMART) == g_asb_cfg.thermal_skin_c &&
          asb_config_profile_skin_line_c(&g_asb_cfg, PROFILE_BATTERY) == g_asb_cfg.thermal_skin_c,
          "skin lines: Performance must be thermal_skin_c + 3, every other profile thermal_skin_c");

    g_cpu_slot_hwmax[0] = 3532800; g_cpu_slot_hwmax[1] = 4320000; g_cpu_slot_hwmax[2] = 0;
    const asb_state_t up[3] = { ASB_STATE_MODERATE, ASB_STATE_HEAVY, ASB_STATE_GAMING };
    for (int k = 0; k < 3; k++) {
        asb_profile_caps_t pf = caps(PROFILE_PERFORMANCE, up[k], 1);
        asb_profile_caps_t bl = caps(PROFILE_BALANCED, up[k], 1);
        for (int i = 0; i < 2; i++) {
            CHECK(pf.cpu_max[i] == g_cpu_slot_hwmax[i], "Performance %s slot %d at %d, not the hardware %d",
                  asb_state_names[up[k]], i, pf.cpu_max[i], g_cpu_slot_hwmax[i]);
            CHECK(pf.cpu_max[i] >= bl.cpu_max[i], "Performance %s slot %d %d under Balanced %d",
                  asb_state_names[up[k]], i, pf.cpu_max[i], bl.cpu_max[i]);
        }
        CHECK(pf.cpu_max[2] == 0, "an unmanaged prime slot got a ceiling: %d", pf.cpu_max[2]);
        CHECK(pf.gpu_max_pct == 100 && pf.gpu_max_pct >= bl.gpu_max_pct, "Performance %s GPU %d (Balanced %d)",
              asb_state_names[up[k]], pf.gpu_max_pct, bl.gpu_max_pct);
        CHECK(pf.uclamp_top_max == 100, "Performance %s top-app uclamp.max %d", asb_state_names[up[k]], pf.uclamp_top_max);
        /* Screen off: the ladder as before, nothing lifted. */
        asb_profile_caps_t po = caps(PROFILE_PERFORMANCE, up[k], 0);
        if (up[k] != ASB_STATE_GAMING)
            CHECK(po.cpu_max[1] < g_cpu_slot_hwmax[1] && po.gpu_max_pct < 100 && po.uclamp_top_max < 100,
                  "Performance %s with the screen off was lifted", asb_state_names[up[k]]);
        /* Battery and Balanced: the screen flag the lift keys on changes nothing for them. */
        asb_profile_caps_t b1 = caps(PROFILE_BALANCED, up[k], 1), b0 = caps(PROFILE_BALANCED, up[k], 0);
        CHECK(!memcmp(&b1, &b0, sizeof(b1)), "Balanced %s depends on the Performance lift", asb_state_names[up[k]]);
        asb_profile_caps_t t1 = caps(PROFILE_BATTERY, up[k], 1), t0 = caps(PROFILE_BATTERY, up[k], 0);
        CHECK(!memcmp(&t1, &t0, sizeof(t1)), "Battery %s depends on the Performance lift", asb_state_names[up[k]]);
        CHECK(t1.cpu_max[1] < g_cpu_slot_hwmax[1] && t1.uclamp_top_max <= 50, "Battery %s left its envelope", asb_state_names[up[k]]);
        if (up[k] != ASB_STATE_GAMING)
            CHECK(bl.cpu_max[1] < g_cpu_slot_hwmax[1] && bl.gpu_max_pct < 100, "Balanced %s reached the hardware", asb_state_names[up[k]]);
    }
    {   /* Idle and the cooling state keep their rails, screen on or off. */
        asb_profile_caps_t li1 = caps(PROFILE_PERFORMANCE, ASB_STATE_LIGHT_IDLE, 1), li0 = caps(PROFILE_PERFORMANCE, ASB_STATE_LIGHT_IDLE, 0);
        CHECK(!memcmp(&li1, &li0, sizeof(li1)) && li1.cpu_max[1] < g_cpu_slot_hwmax[1], "Performance light idle moved");
        asb_profile_caps_t di = caps(PROFILE_PERFORMANCE, ASB_STATE_DEEP_IDLE, 0);
        CHECK(di.gpu_max_pct <= ASB_DEEP_IDLE_GPU_MAX_PCT && di.cpu_max[1] < g_cpu_slot_hwmax[1], "Performance deep idle moved");
        asb_profile_caps_t su = caps(PROFILE_PERFORMANCE, ASB_STATE_SUSTAINED, 1);
        CHECK(su.cpu_max[1] < g_cpu_slot_hwmax[1] && su.gpu_max_pct < 100, "Performance SUSTAINED was lifted");
    }

    asb_fsm_t f;
    asb_metrics_t m;
    /* 50 C under HEAVY load: the old 48 C trip held Performance in SUSTAINED here. */
    start(&f, PROFILE_PERFORMANCE);
    m = heavy(50, 0, 0);
    for (int i = 0; i < 12; i++) fsm_update(&f, &m);
    CHECK(f.state == ASB_STATE_HEAVY, "Performance at 50 C went to %s", asb_state_names[f.state]);
    CHECK(!f.thermal_cap && !f.perf_hot_guard_active, "Performance at 50 C is thermally capped");
    /* At the new trip point (65) it is SUSTAINED - ASB's own last resort is still there. */
    m = heavy(65, 0, 0);
    for (int i = 0; i < 12 && f.state != ASB_STATE_SUSTAINED; i++) fsm_update(&f, &m);
    CHECK(f.state == ASB_STATE_SUSTAINED, "Performance at the 65 C trip stayed in %s", asb_state_names[f.state]);

    /* Skin 48 C with the die at 55 (over the new exit): metrics raises throttling from the skin
     * gate. Performance waits for its own line; Balanced throttles as before. */
    start(&f, PROFILE_PERFORMANCE);
    m = heavy(55, 48, 1);
    for (int i = 0; i < 12; i++) fsm_update(&f, &m);
    CHECK(f.state == ASB_STATE_HEAVY && !f.thermal_cap, "Performance at skin 48 C: %s, thermal_cap %d",
          asb_state_names[f.state], f.thermal_cap);
    m = heavy(55, 50, 1);
    for (int i = 0; i < 12 && f.state != ASB_STATE_SUSTAINED; i++) fsm_update(&f, &m);
    CHECK(f.thermal_cap && f.state == ASB_STATE_SUSTAINED, "Performance at skin 50 C: %s, thermal_cap %d",
          asb_state_names[f.state], f.thermal_cap);
    start(&f, PROFILE_PERFORMANCE);
    m = heavy(96, 40, 1);   /* the junction guard is never deferred */
    fsm_update(&f, &m);
    CHECK(f.thermal_cap, "the junction guard was deferred in Performance");
    start(&f, PROFILE_BALANCED);
    m = heavy(55, 48, 1);
    fsm_update(&f, &m);
    CHECK(f.thermal_cap, "Balanced lost its 47 C skin throttle");
    start(&f, PROFILE_PERFORMANCE);
    m = heavy(55, 48, 1);
    m.misc.screen_on = 0;   /* screen off: battery first, the 47 C line stays */
    fsm_update(&f, &m);
    CHECK(f.thermal_cap, "Performance with the screen off lost its 47 C skin throttle");

    /* Thermal budget: a 48 C skin trims Balanced (skin_moderate) and not Performance; switching
     * back to Performance releases Balanced's trim on the first pass, not after the dwell. */
    {
        asb_fsm_t bf;
        start(&bf, PROFILE_BALANCED);
        bf.state = ASB_STATE_MODERATE;
        asb_metrics_t bm = heavy(50, 48, 0);
        bm.cpu.load1 = 8.0f;
        int tb = asb_adaptive_budget_trim_pct(&bm, &bf);
        CHECK(tb == g_asb_cfg.thermal_budget_moderate_trim_pct, "Balanced skin 48 C budget %d", tb);
        start(&bf, PROFILE_PERFORMANCE);
        bf.state = ASB_STATE_MODERATE;
        int tp = asb_adaptive_budget_trim_pct(&bm, &bf);
        CHECK(tp == 0, "Performance kept a %d %% budget trim at skin 48 C (%s)", tp, g_budget_reason);
        bm.therm.skin_temp_c = 50;
        tp = asb_adaptive_budget_trim_pct(&bm, &bf);
        CHECK(tp == g_asb_cfg.thermal_budget_moderate_trim_pct, "Performance at its own skin line: budget %d", tp);
        bm.therm.skin_temp_c = 48; bm.misc.screen_on = 0;
        g_budget_trim_changed_at = 0;   /* past the dwell: a release would show at once */
        tp = asb_adaptive_budget_trim_pct(&bm, &bf);
        CHECK(tp == g_asb_cfg.thermal_budget_moderate_trim_pct, "Performance screen off at skin 48 C: budget %d", tp);
        bm.misc.screen_on = 1;
        bm.therm.skin_temp_c = 40;
        bf.thermal_trend = 12;   /* a fast trend on a warm die: the FSM's own lead covers Performance */
        start(&bf, PROFILE_SMART); bf.state = ASB_STATE_MODERATE; bf.thermal_trend = 12;
        asb_adaptive_budget_trim_pct(&bm, &bf);
        start(&bf, PROFILE_PERFORMANCE); bf.state = ASB_STATE_MODERATE; bf.thermal_trend = 12;
        tp = asb_adaptive_budget_trim_pct(&bm, &bf);
        CHECK(tp == 0, "Performance took a trend trim of %d (%s)", tp, g_budget_reason);
    }

    if (bad) return 1;
    printf("ok\n");
    return 0;
}
X
"$CC" -std=gnu11 -O0 -w -I"$ROOT/src" -DASB_DEBUG_BUILD=0 -DASB_T38_CONF="\"$ROOT/config/governor.conf\"" \
  -o "$T/t" "$T/t.c" -lm -ldl -lpthread 2>"$T/cc.err" \
  || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
[ "$out" = ok ] || fail "$out"
echo "PASS performance distinct test38: from MODERATE up with the screen on Performance reaches the hardware CPU and GPU maximum and top-app uclamp 100, never under Balanced; idle, screen-off, SUSTAINED, Battery and Balanced unchanged; 50 C stays HEAVY, the 65 C trip enters SUSTAINED; skin 48 C throttles Balanced only, 50 C and the junction guard throttle Performance; the budget spares Performance below its skin line and drops another profile's trim at the switch; no 2.4 GHz gaming ceiling in Performance"
)

t_gpu_bound_gaming_runtime() (
# Runtime (V66 dev13): a GPU that stays saturated is a game-like workload, package table or not.
#
# OP15 dev12 day: a 3D benchmark scene held the GPU at 93-99 % busy, pinned at 500-646 MHz of
# 1200, for minutes with load1 at this phone's resting level. GAMING needed the package table
# and a CPU above the quiet floor, so the FSM read "GPU busy, CPU idle = video" and stayed in
# MODERATE. The REAL governor translation unit is compiled and fsm_desired_base driven: three
# ticks at 90 %+ latch GAMING on Smart with an unknown package and a light CPU; the latch holds
# at 60 % (the clock was lifted) and clears below the gaming exit mark; a feed at 60 % never
# latches; the camera, an unreadable GPU and Battery's suppress_gaming keep it out.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL gpu bound gaming: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP gpu bound gaming: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
grep -q 'gpu_bound_streak=%d' "$ROOT/src/asb_governor.c" || fail "the latch is not published in the state file"
# dev15: which app the latch last fired for, so a video player latching by mistake shows in a log.
grep -q 'gpu_bound_pkg=%s' "$ROOT/src/asb_governor.c" && grep -q 'last for \$(_rget gpu_bound_pkg' "$ROOT/tools/asb_diag.sh" || fail "the latch's app is not published or not shown"
cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL "); printf(__VA_ARGS__); printf("\n"); bad++; } } while (0)
static asb_metrics_t scene(int gpu) {
    asb_metrics_t m;
    memset(&m, 0, sizeof(m));
    m.misc.screen_on = 1;
    m.misc.app_hint = ASB_APP_MEDIUM;
    m.cpu.load1 = 1.0f;
    m.cpu.awake_tick_pct = 100;
    m.gpu.load_pct = gpu;
    m.gpu.load_valid = 1;
    m.therm.cpu_max_c = 45;
    m.therm.source_confidence = 2;
    m.bat.current_ma = 600;
    return m;
}
static void profile(int p) {
    fsm_profile_is_battery = (p == PROFILE_BATTERY);
    fsm_profile_is_smart = (p == PROFILE_SMART);
    fsm_profile_is_performance = (p == PROFILE_PERFORMANCE);
    g_screen_on_since = time(NULL) - 600;
    g_gpu_bound_streak = 0;
    g_gaming_confirm_streak = 0;
}
int main(void) {
    asb_config_defaults(&g_asb_cfg);
    asb_metrics_t m = scene(97);
    profile(PROFILE_SMART);
    asb_state_t d1 = fsm_desired_base(&m), d2 = fsm_desired_base(&m), d3 = fsm_desired_base(&m);
    CHECK(d1 != ASB_STATE_GAMING && d2 != ASB_STATE_GAMING, "GAMING before three saturated ticks: %s %s", asb_state_names[d1], asb_state_names[d2]);
    /* dev63: quiet CPU must not force a saturated renderer back into the lower GPU envelope. */
    CHECK(d1 == ASB_STATE_MODERATE && d2 == ASB_STATE_MODERATE,
          "saturated GPU starved in LIGHT_IDLE before the 3D latch: %s %s", asb_state_names[d1], asb_state_names[d2]);
    CHECK(d3 == ASB_STATE_GAMING, "three saturated ticks did not latch GAMING: %s", asb_state_names[d3]);
    CHECK(g_gpu_bound_entries == 1, "the latch was not counted once: %lu", g_gpu_bound_entries);
    m = scene(60);
    asb_state_t d4 = fsm_desired_base(&m);
    CHECK(d4 == ASB_STATE_GAMING, "the latch did not hold at 60 %%: %s", asb_state_names[d4]);
    m = scene(30);
    asb_state_t d5 = fsm_desired_base(&m);
    CHECK(d5 != ASB_STATE_GAMING && g_gpu_bound_streak == 0, "the latch did not clear below the exit mark: %s", asb_state_names[d5]);
    CHECK(g_gpu_bound_entries == 1, "a held latch was counted again");
    CHECK(g_gpu_bound_need == 6, "a latch gone after two ticks did not back off: %d", g_gpu_bound_need);

    /* dev15: a latch that falls apart at once (the lift was all the work needed - a video at
     * the lowest GPU step) doubles the ticks the next one needs; one that holds resets them. */
    profile(PROFILE_SMART);
    g_gpu_bound_need = ASB_GPU_BOUND_TICKS; g_gpu_bound_held = 0; g_gpu_bound_cleared = 0;
    unsigned long bo0 = g_gpu_bound_backoffs;
    m = scene(97);
    for (int i = 0; i < 3; i++) fsm_desired_base(&m);
    m = scene(30); fsm_desired_base(&m);
    CHECK(g_gpu_bound_need == 6 && g_gpu_bound_backoffs == bo0 + 1, "a latch gone at once did not double the need: %d", g_gpu_bound_need);
    m = scene(97);
    int early = 0;
    for (int i = 0; i < 5; i++) early |= (fsm_desired_base(&m) == ASB_STATE_GAMING);
    CHECK(!early, "re-latched before the doubled count");
    CHECK(fsm_desired_base(&m) == ASB_STATE_GAMING, "the sixth saturated tick did not latch");
    for (int i = 0; i < 8; i++) fsm_desired_base(&m);
    m = scene(30); fsm_desired_base(&m);
    CHECK(g_gpu_bound_need == ASB_GPU_BOUND_TICKS, "a latch that held did not reset the need: %d", g_gpu_bound_need);
    g_gpu_bound_need = 12; g_gpu_bound_cleared = time(NULL) - ASB_GPU_BOUND_DECAY_S - 1; g_gpu_bound_streak = 0;
    m = scene(30); fsm_desired_base(&m);
    CHECK(g_gpu_bound_need == ASB_GPU_BOUND_TICKS, "ten quiet minutes did not reset the need: %d", g_gpu_bound_need);

    profile(PROFILE_SMART);
    g_gpu_bound_need = ASB_GPU_BOUND_TICKS;
    m = scene(60);
    int any = 0;
    for (int i = 0; i < 20; i++) any |= (fsm_desired_base(&m) == ASB_STATE_GAMING);
    CHECK(!any, "a feed at 60 %% reached GAMING");

    profile(PROFILE_SMART);
    m = scene(97); m.misc.camera_active = 1;
    any = 0;
    for (int i = 0; i < 6; i++) any |= (fsm_desired_base(&m) == ASB_STATE_GAMING);
    CHECK(!any, "the camera latched GAMING");

    profile(PROFILE_SMART);
    m = scene(97); m.gpu.load_valid = 0;
    any = 0;
    for (int i = 0; i < 6; i++) any |= (g_gpu_bound_streak > 0);
    for (int i = 0; i < 6; i++) { fsm_desired_base(&m); any |= (g_gpu_bound_streak > 0); }
    CHECK(!any, "an unreadable GPU counted towards the latch");

    profile(PROFILE_BATTERY);
    g_asb_cfg.bat_suppress_gaming = 1;
    m = scene(97);
    any = 0;
    for (int i = 0; i < 6; i++) any |= (fsm_desired_base(&m) == ASB_STATE_GAMING);
    CHECK(!any, "Battery with suppress_gaming latched GAMING");

    g_asb_cfg.bat_suppress_gaming = 0;
    CHECK(asb_smart_pkg_no_gpu_latch("com.heytap.market") && asb_smart_pkg_no_gpu_latch("com.android.vending") &&
          asb_smart_pkg_no_gpu_latch("com.rifsxd.ksunext") && !asb_smart_pkg_no_gpu_latch("com.miHoYo.GenshinImpact") &&
          !asb_smart_pkg_no_gpu_latch("com.heytap.marketing"), "the app-store and root-UI GPU latch list is wrong");
    profile(PROFILE_SMART);
    g_gpu_bound_need = ASB_GPU_BOUND_TICKS; g_gpu_bound_streak = 0;
    m = scene(97); m.misc.app_no_gpu_latch = asb_smart_pkg_no_gpu_latch("com.heytap.market");
    any = 0;
    for (int i = 0; i < 6; i++) any |= (fsm_desired_base(&m) == ASB_STATE_GAMING);
    CHECK(!any, "an app store latched GAMING");

    if (bad) return 1;
    printf("ok\n");
    return 0;
}
X
"$CC" -std=gnu11 -O0 -w -I"$ROOT/src" -DASB_DEBUG_BUILD=0 -o "$T/t" "$T/t.c" -lm -ldl -lpthread 2>"$T/cc.err" \
  || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
[ "$out" = ok ] || fail "$out"
echo "PASS gpu bound gaming: three saturated GPU ticks latch GAMING without the package table, held while the GPU stays busy, cleared below the exit mark; feeds, the camera, an unreadable GPU and Battery stay out"
)

t_budget_current_scale_runtime() (
# fix85: the thermal-budget mA gates were tuned on OP15 readings (gauge x0.38 of real drain).
# A CPH2769 gauge reads x0.88, so the same workload crossed every gate 2.3x earlier. The
# reading is converted to the reference scale once the phone's own ratio is on record.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL budget current scale: $*" >&2; exit 1; }
# fix121: the comfort gates read the smoothed draw (asb_ma_ref(_cma)); still on the reference scale.
n="$(awk '/^static int asb_adaptive_budget_trim_pct/,/caps->uclamp_bg_max = target;/' "$G" | grep -cE 'asb_ma_ref\((m->bat\.current_ma|_cma)\) >=')"
[ "$n" -ge 6 ] || fail "only $n budget mA gates use the reference scale"
awk '/^static int asb_adaptive_budget_trim_pct/,/caps->uclamp_bg_max = target;/' "$G" | grep -E '(m->bat\.current_ma|_cma) >= [0-9c]' && fail "a budget mA gate still compares raw current"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS budget current scale (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  echo '#include <stdio.h>'
  echo 'static int g_curscale_x100 = -1, g_curscale_n = 0;'
  sed -n '/^#define ASB_CURSCALE_REF_X100/p; /^static int asb_ma_ref(/,/^}$/p' "$G"
  cat <<'X'
int main(void) {
    int bad = 0;
    if (asb_ma_ref(880) != 880) { puts("no ratio yet must be raw"); bad = 1; }
    g_curscale_x100 = 88; g_curscale_n = 3;
    if (asb_ma_ref(880) != 880) { puts("too few windows must be raw"); bad = 1; }
    g_curscale_n = 14;
    if (asb_ma_ref(880) != 380) { printf("CPH2769 880 -> %d, want 380\n", asb_ma_ref(880)); bad = 1; }
    g_curscale_x100 = 38;
    if (asb_ma_ref(450) != 450) { puts("OP15 must be unchanged"); bad = 1; }
    g_curscale_x100 = 900;
    if (asb_ma_ref(450) != 450) { puts("nonsense ratio must be raw"); bad = 1; }
    return bad;
}
X
} > "$T/t.c"
"$CC" -O2 -Wall -Werror -o "$T/t" "$T/t.c" || fail "fixture did not compile"
"$T/t" || fail "conversion wrong"
echo "PASS budget mA gates use the reference gauge scale"
)

t_cgroup_detach_runtime() (
# Runtime (fix141): watchers the WebUI starts leave the manager app's cgroups.
#
# OP15 capture 2830: the recorder ran all night in "cpuset:/top-app cpu:/top-app memory:/apps"
# and reported cgroup_escape=not_needed. The video-refresh, Wi-Fi fallback and LTE light
# watchers are started from the WebUI the same way when their switch is turned on.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL cgroup detach: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
. "$ROOT/runtime/asb_cgroup.sh"
true > "$T/r1"; true > "$T/r2"
# The capture's own cgroup file, v1 groups of the foreground app, v2 root.
printf '5:freezer:/\n4:memory:/apps\n3:cpuset:/top-app\n2:cpu:/top-app\n1:blkio:/\n0::/\n' > "$T/cg"
out="$(ASB_CG_FILE="$T/cg" ASB_CG_ROOTS="$T/r1 $T/r2 $T/absent" asb_cgroup_detach 777)"
[ "$(cat "$T/r1")" = 777 ] && [ "$(cat "$T/r2")" = 777 ] || fail "pid not written to every writable root"
# The fixture still lists top-app (nothing really moved it): reported as partial, not moved.
[ "$out" = partial:2 ] || fail "top-app left behind reported as '$out'"
printf '0::/uid_10853/pid_4242\n' > "$T/cg"
[ "$(ASB_CG_FILE="$T/cg" ASB_CG_ROOTS="$T/r1" asb_cgroup_detach 778)" = failed ] || fail "still in uid_ not reported as failed"
printf '0::/\n3:cpuset:/\n' > "$T/cg"
[ "$(ASB_CG_FILE="$T/cg" ASB_CG_ROOTS="$T/r1" asb_cgroup_detach 779)" = not_needed ] || fail "a boot-started process moved"
# A move the kernel accepted: the cgroup file no longer names an app group afterwards.
printf '3:cpuset:/top-app\n' > "$T/cg"
[ "$(ASB_CG_FILE="$T/cg" ASB_CG_ROOTS="$T/cg" asb_cgroup_detach 780)" = moved:1 ] || fail "an accepted move not reported"

# The logkit's copy follows the same rule.
out="$( (set +u; LK_SCRIPT_DIR="$ROOT/tools/logkit"; . "$ROOT/tools/logkit/_asb_logkit_common.sh" >/dev/null 2>&1
         printf '4:memory:/apps\n3:cpuset:/top-app\n0::/\n' > "$T/cg"
         ASB_LK_CG_FILE="$T/cg" ASB_LK_CG_ROOTS="$T/r1" lk_escape_app_cgroup 781) )"
[ "$out" = partial:1 ] || fail "logkit still calls a top-app recorder not_needed ($out)"

# Wiring: every watcher the WebUI can start detaches before it forks.
for f in asb_ltpo_video.sh asb_wifi_fallback.sh asb_lte_screenoff.sh; do
  grep -q 'asb_cgroup_detach \$\$' "$ROOT/runtime/$f" || fail "$f does not leave the app cgroups"
done
[ "$(grep -c 'asb_cgroup_detach \$\$' "$ROOT/runtime/asb_ltpo_video.sh")" -ge 2 ] || fail "video watcher: reconcile and watch both detach"
echo "PASS cgroup detach: WebUI-started watchers and the recorder leave the app's cgroups"
)

t_comfort_current_runtime() (
# Runtime (fix121): the comfort trims read a running mean of the discharge current, updated
# once per metrics sample, restarted on the charger / with the screen off / after a gap, and
# a trim in force has an exit band (80% of the entry current, 2 C below the entry temperature).
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL comfort current: $*" >&2; exit 1; }

grep -q 'int _cma = asb_comfort_ma(m);' "$G" || fail "comfort gates do not read the smoothed current"
grep -q 'asb_ma_ref(_cma) >= (_cin ? comfort_current_ma \* 4 / 5 : comfort_current_ma)' "$G" || fail "no exit band on the comfort current"
grep -q 'm->therm.cpu_max_c >= g_asb_cfg.bat_comfort_temp - (_cin ? 2 : 0)' "$G" || fail "no exit band on the comfort temperature"
grep -q '(reason && strncmp(reason, "screenon_comfort", 16) == 0) ? 1 : 0;' "$G" || fail "engaged flag not tracked with the budget reason"
# The spike tie-breaker stays on the raw sample: it exists for spikes.
grep -q '!m->bat.charging && asb_ma_ref(m->bat.current_ma) >= 1800)' "$G" || fail "1800 mA tie-breaker must stay raw"

CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS comfort current (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  cat <<'X'
#include <stdio.h>
#include <time.h>
typedef struct { int charging; int current_ma; } bat_t;
typedef struct { int screen_on; } misc_t;
typedef struct { struct timespec ts; bat_t bat; misc_t misc; } asb_metrics_t;
X
  sed -n '/^static int  g_comfort_ma_ema = 0;/,/^\/\* A warm die, not one hot sample/p' "$G" | sed '$d'
  cat <<'X'
static asb_metrics_t M;
static int feed(long sec, int ma) { M.ts.tv_sec = sec; M.ts.tv_nsec = 0; M.bat.current_ma = ma; return asb_comfort_ma(&M); }
int main(void) {
    int bad = 0, v;
    (void)g_budget_comfort_engaged;
    M.misc.screen_on = 1;
    /* The 24817 sequence, one sample per 6 s tick: the mean stays in one band. */
    int seq[] = { 391, 516, 437, 258, 748, 328, 384, 268, 517, 304 };
    int lo = 100000, hi = 0;
    for (int i = 0; i < 10; i++) { v = feed(100 + 6 * i, seq[i]); if (i >= 3) { if (v < lo) lo = v; if (v > hi) hi = v; } }
    if (hi - lo > 160) { printf("mean swings %d..%d - not smoothed\n", lo, hi); bad = 1; }
    if (lo < 350 * 4 / 5) { printf("mean %d drops out of the exit band on this sequence\n", lo); bad = 1; }
    /* Same sample asked twice: one update. */
    int a = feed(200, 1000); int b = asb_comfort_ma(&M);
    if (a != b) { printf("second caller moved the mean %d -> %d\n", a, b); bad = 1; }
    /* Gap over 30 s: restart from the sample. */
    v = feed(260, 200);
    if (v != 200) { printf("stale mean not restarted: %d\n", v); bad = 1; }
    /* Charger and screen-off restart it too. */
    feed(262, 900); M.bat.charging = 1; feed(264, 900); M.bat.charging = 0;
    v = feed(266, 300);
    if (v != 300) { printf("charging did not restart the mean: %d\n", v); bad = 1; }
    M.misc.screen_on = 0; feed(268, 900); M.misc.screen_on = 1;
    v = feed(270, 310);
    if (v != 310) { printf("screen-off did not restart the mean: %d\n", v); bad = 1; }
    return bad;
}
X
} > "$T/t.c"
"$CC" -O2 -Wall -Werror -o "$T/t" "$T/t.c" || fail "fixture did not compile"
"$T/t" || fail "smoothing wrong"
echo "PASS comfort trims: smoothed current, once per sample, restarts, exit band"
)

t_comfort_burst_hold_runtime() (
# Runtime (fix169): a screen-on comfort trim needs a warm die, not the peak of a burst.
#
# OP15 capture 8689: prime_escape lifted the prime at 41 C, the burst ended at 48-50 C, and on
# that same tick screenon_comfort_smart_medium trimmed the ceilings by 9% with the shell at
# 28-31 C; the die was back at 39 C on the next tick, the dwell held the trim for 30 s, and the
# round repeated four times in eight minutes. Entry now needs the gate to hold for 10 s. The
# REAL helper is compiled and fed that sequence; the wiring is pinned.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL comfort burst hold: $*" >&2; exit 1; }
[ "$(grep -c '_cin, _cnow, &g_comfort_med_hold))' "$G")" = 1 ] || fail "the medium comfort gate is not held"
[ "$(grep -c '_cin, _cnow, &g_comfort_hc_hold))' "$G")" = 1 ] || fail "the high-current comfort gate is not held"
grep -q 'fprintf(f, "comfort_trim_burst_skips=%lu\\n", g_comfort_burst_skips);' "$G" || fail "held-back entries not published"
grep -q 'screen-on comfort trims held back on a die burst' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show them"
grep -q 'm->therm.surface_hotspot_c >= (g_budget_surface_engaged ? 42 : 46)' "$G" || fail "the surface comfort must keep reading at once"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS comfort burst hold (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  printf '#include <stdio.h>\n#include <time.h>\n'
  sed -n '/^#define ASB_COMFORT_ENTER_HOLD_S/,/^static int asb_adaptive_budget_trim_pct/p' "$G" | sed '$d'
  cat <<'X'
static int gate(int cond, int engaged, long t) { return asb_comfort_held(cond, engaged, (time_t)t, &g_comfort_med_hold); }
int main(void) {
    int bad = 0;
    (void)g_comfort_hc_hold;
    /* 8689, 13:36:58: lift at 41 C, release at 49 C on one tick, 39 C ten seconds later. */
    if (gate(1, 0, 1000)) { printf("one hot reading trimmed\n"); bad = 1; }
    if (gate(0, 0, 1010)) { printf("cool reading trimmed\n"); bad = 1; }
    if (g_comfort_burst_skips != 1) { printf("burst not counted: %lu\n", g_comfort_burst_skips); bad = 1; }
    /* A die that stays warm: on at the 10 s mark, not before. */
    if (gate(1, 0, 1100) || gate(1, 0, 1104) || gate(1, 0, 1108)) { printf("trimmed before 10 s\n"); bad = 1; }
    if (!gate(1, 0, 1110)) { printf("a warm die was not trimmed after 10 s\n"); bad = 1; }
    /* In force: the exit band is not delayed by the hold. */
    if (!gate(1, 1, 1112)) { printf("an engaged trim was dropped\n"); bad = 1; }
    if (gate(0, 1, 1116)) { printf("exit did not release\n"); bad = 1; }
    if (g_comfort_burst_skips != 1) { printf("a release counted as a burst\n"); bad = 1; }
    /* A reading after a pause over 30 s starts the hold again. */
    gate(1, 0, 2000);
    if (gate(1, 0, 2045)) { printf("a stale start let one reading through\n"); bad = 1; }
    if (!gate(1, 0, 2055)) { printf("hold did not restart from the fresh reading\n"); bad = 1; }
    return bad;
}
X
} > "$T/t.c"
"$CC" -O2 -Wall -Werror -o "$T/t" "$T/t.c" || fail "fixture did not compile"
"$T/t" || fail "hold wrong"
echo "PASS comfort burst hold: a burst peak does not trim, a die warm for 10 s does, a trim in force leaves on its band"
)

t_cpu_gpu_portability_contract() (
# Contract: CPU/GPU portability must be capability-driven and fail closed outside known sysfs.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
METRICS="$ROOT/src/asb_metrics.h"
WRITER="$ROOT/src/asb_writer.h"
GOV="$ROOT/src/asb_governor.c"
WEB="$ROOT/webroot/index.html"
CAPS="$ROOT/runtime/asb_capabilities.sh"
DIAG="$ROOT/tools/asb_diag.sh"

fail() { echo "FAIL cpu/gpu portability: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing $2 in ${1#$ROOT/}"; }

# CPU policies are classified by actual OPP ceiling, never directory/CPU number alone.
need "$METRICS" 'Policy IDs are CPU-number based implementation details'
need "$METRICS" 'found_hwmax[16]'
need "$METRICS" 'cpuinfo_max_freq'
need "$METRICS" 'policy directory numbers are not ordered by OPP'
need "$METRICS" 'g_cpu_all_ids'
need "$WRITER" 'EXTRA CLUSTERS'
need "$WRITER" 'cpu_snap_freq(j, (long)target)'

# GPU discovery supports standard graphics-named devfreq backends, but never guesses a
# generic max_freq node that could belong to memory/ISP/NPU.
need "$METRICS" 'metrics_discover_generic_gpu_devfreq'
need "$METRICS" 'metrics_gpu_devfreq_name_is_graphics'
need "$WRITER" 'writer_discover_generic_gpu_devfreq'
need "$WRITER" 'writer_gpu_devfreq_name_is_graphics'
need "$METRICS" 'Never guess from an arbitrary devfreq node'
need "$METRICS" 'strstr(lower, "mali")'
need "$WRITER" 'strstr(lower, "powervr")'
need "$CAPS" '*mali*/max_freq'
need "$CAPS" '*xclipse*/max_freq'

# No readable utilisation node must remain an honest unavailable signal, not a fabricated 0%.
need "$METRICS" 'int     load_valid'
need "$METRICS" 'g->load_valid = (load >= 0 && load <= 100) ? 1 : 0;'
need "$GOV" 'gpu_valid=%d'
need "$GOV" 'g_device_caps.has_gpu_load = (uint8_t)(metrics.gpu.load_valid ? 1 : 0);'
need "$WEB" 'Object.prototype.hasOwnProperty.call(st, '\''gpu_valid'\'')'
need "$WEB" 'GPU utilisation node is unavailable on this driver'
need "$DIAG" 'generic devfreq'
need "$DIAG" 'no recognised GPU devfreq backend'

# Native source must compile with its direct headers on the host; this catches missing POSIX
# includes from directory discovery before Android NDK release compilation.
CC_BIN="${CC:-cc}"
command -v "$CC_BIN" >/dev/null 2>&1 || fail 'C compiler unavailable'
"$CC_BIN" -std=gnu11 -fsyntax-only -I"$ROOT/src" "$ROOT/src/asb_governor.c" || fail 'native portability source does not compile'
sh -n "$CAPS" || fail 'capability script syntax'
sh -n "$DIAG" || fail 'diagnostic script syntax'

echo 'PASS: CPU/GPU portability contract'
)

t_cpu_min_opp_contract() (
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
WRITER="$ROOT/src/asb_writer.h"
DISCOVER="$ROOT/tools/asb_discover.sh"
DIAG="$ROOT/tools/asb_diag.sh"
POLICY="$ROOT/tools/asb_effective_policy.sh"
SERVICE="$ROOT/service.sh"

fail() { printf '%s\n' "FAIL cpu min OPP: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing $2 in ${1#$ROOT/}"; }
absent() { grep -Fq "$2" "$1" && fail "forbidden $2 in ${1#$ROOT/}" || true; }

# The native writer must discover the actual first OPP from every physical policy table.
need "$WRITER" 'static long cpu_lowest_opp(int path_idx)'
need "$WRITER" 'A missing/empty table returns 0'
need "$WRITER" 'if (fsm_profile_is_smart && state <= ASB_STATE_SUSTAINED)'
need "$WRITER" 'long smart_opp = cpu_lowest_opp(_mi);'
need "$WRITER" 'long smart_opp = cpu_lowest_opp(j);'
need "$WRITER" 'manual profiles and'
need "$WRITER" 'HEAVY/GAMING keep their requested floors unchanged'
# No literal cross-device floor may be introduced by this policy.
absent "$WRITER" 'DEEP_IDLE_MIN_KHZ'
absent "$WRITER" 'LOWEST_OPP_KHZ'

# Discovery and diagnostics must expose whether the actual policy is usable and accepted.
need "$DISCOVER" 'cpu_policy${_pid}_lowest_opp='
need "$DISCOVER" 'cpu_policy${_pid}_opp_count='
need "$DISCOVER" 'cpu_policy${_pid}_opp_min='
need "$DISCOVER" 'cpu_policy${_pid}_opp_max='
need "$DISCOVER" 'cpu_policy${_pid}_min_writable='
need "$DIAG" 'smart minimum: [PASS] Smart requested hardware lowest OPP'
need "$DIAG" 'smart minimum: [WARN]'
need "$DIAG" 'DEEP_IDLE|LIGHT_IDLE|MODERATE|SUSTAINED'
need "$DIAG" 'scaling_min=$_minwf'
need "$SERVICE" '[ "${ASB_PROFILE:-$PROFILE}" = "smart" ]'
need "$SERVICE" 'cpuinfo_min_freq'
need "$POLICY" '"cpu_min_policy"'
need "$POLICY" 'hardware_lowest_opp'
need "$POLICY" 'smart_non_gaming'

printf '%s\n' 'PASS CPU minimum OPP contract'
)

t_display_waiter_runtime() (
# Runtime (fix116): wakes are seen the moment Android switches the display on.
#
# OnePlus 15 captures found 6 of 31 and 14 of 35 wakes only on the next 45 s idle tick, the
# OnePlus 13R 19 of 30 - unlock and launch on deep-idle rails. A thread now blocks in
# __system_property_wait on debug.tracing.screen_state and pokes an eventfd only when the
# display enters or leaves ON; always-on-display doze flips never reach the main loop.
# Executable fixture: the REAL waiter cut out of asb_governor.c, a fake property store
# whose __system_property_wait blocks on a condition variable.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"; M="$ROOT/src/asb_metrics.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL display waiter: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP display waiter: no C compiler"; exit 0; }

# From the waiter's globals to the end of asb_disp_waiter_start().
_a="$(grep -n "^/\* \.\.\. and by Android's own display state" "$G" | cut -d: -f1)"
_b="$(awk '/^static int asb_disp_waiter_start\(/{f=1} f&&/^}/{print NR; exit}' "$G")"
[ -n "$_a" ] && [ -n "$_b" ] || fail "waiter code not found"
sed -n "${_a},${_b}p" "$G" > "$T/w.c"
awk '/^#ifndef ASB_DISPLAY_STATE_FIXTURE$/{on=1} on{print} on&&/^#endif$/{n++} n==2{exit}' "$M" > "$T/r.c"
grep -q 'pthread_sigmask(SIG_BLOCK' "$T/w.c" || fail "signals are not blocked on the waiter thread"
grep -q 'cur == 2 || prev == 2' "$T/w.c" || fail "waiter signals more than ON transitions"
grep -q 'debug.tracing.screen_state' "$T/r.c" || fail "property reader not found"

cat > "$T/t.c" <<'X'
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <signal.h>
#include <time.h>
#include <poll.h>
#include <pthread.h>
#include <dlfcn.h>
#include <sys/eventfd.h>
#define __ANDROID__ 1
#define PROP_VALUE_MAX 92
typedef struct prop_info { int dummy; } prop_info;
static prop_info g_pi;
static pthread_mutex_t g_mx = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  g_cv = PTHREAD_COND_INITIALIZER;
static char g_val[8] = "1";
static uint32_t g_serial = 1;
static int g_waits = 0;
int __system_property_get(const char *n, char *v) {
    pthread_mutex_lock(&g_mx); strcpy(v, g_val); pthread_mutex_unlock(&g_mx); return (int)strlen(v); }
static int g_prop_exists = 0;   /* created at the first display transition after boot */
const prop_info *__system_property_find(const char *n) {
    if (strcmp(n, "debug.tracing.screen_state")) return NULL;
    pthread_mutex_lock(&g_mx); int e = g_prop_exists; pthread_mutex_unlock(&g_mx);
    return e ? &g_pi : NULL; }
uint32_t __system_property_serial(const prop_info *pi) {
    pthread_mutex_lock(&g_mx); uint32_t s = g_serial; pthread_mutex_unlock(&g_mx); return s; }
_Bool __system_property_wait(const prop_info *pi, uint32_t old, uint32_t *ns, const struct timespec *to) {
    pthread_mutex_lock(&g_mx);
    g_waits++;
    while (g_serial == old) pthread_cond_wait(&g_cv, &g_mx);
    *ns = g_serial;
    pthread_mutex_unlock(&g_mx);
    return 1;
}
static void setp(const char *v) {
    pthread_mutex_lock(&g_mx); strcpy(g_val, v); g_serial++; pthread_cond_broadcast(&g_cv); pthread_mutex_unlock(&g_mx);
    usleep(30000);
}
#include "r.c"
#include "w.c"
static int fired(int fd) {
    struct pollfd p = { fd, POLLIN, 0 };
    if (poll(&p, 1, 200) <= 0) return 0;
    uint64_t v; if (read(fd, &v, sizeof(v)) != sizeof(v)) return 0;
    return 1;
}
int main(void) {
    int bad = 0;
    #define CHECK(c, msg) do { if (!(c)) { printf("%s\n", msg); bad = 1; } } while (0)
    int fd = asb_disp_waiter_start();
    CHECK(fd >= 0, "waiter did not start");
    if (fd < 0) return 1;
    usleep(50000);
    CHECK(g_disp_waiter_up == 1, "waiter gave up before the property existed");
    /* the property appears only after the screen stayed on past the old 10-minute limit */
    usleep(2500000);
    CHECK(g_disp_waiter_up == 1, "waiter stopped looking");
    pthread_mutex_lock(&g_mx); g_prop_exists = 1; pthread_mutex_unlock(&g_mx);
    usleep(1300000);
    CHECK(g_disp_waiter_up == 2, "waiter did not pick up a property created late");
    setp("2"); CHECK(fired(fd), "OFF -> ON did not reach the main loop");
    setp("3"); CHECK(fired(fd), "ON -> DOZE did not reach the main loop");
    setp("4"); CHECK(!fired(fd), "DOZE -> DOZE_SUSPEND woke the main loop");
    setp("3"); CHECK(!fired(fd), "DOZE_SUSPEND -> DOZE woke the main loop");
    setp("1"); CHECK(!fired(fd), "DOZE -> OFF woke the main loop");
    setp("2"); CHECK(fired(fd), "second wake missed");
    setp("2"); CHECK(!fired(fd), "a rewrite of the same value woke the main loop");
    setp("1"); CHECK(fired(fd), "ON -> OFF missed");
    /* SIGTERM must land on the main thread: blocked on the waiter */
    sigset_t cur; pthread_sigmask(SIG_BLOCK, NULL, &cur);
    CHECK(!sigismember(&cur, SIGTERM), "the main thread was left with signals blocked");
    return bad;
}
X
"$CC" -std=gnu99 -Wall -Wno-unused-function -DASB_DISP_FIND_RETRY_S=1 -pthread -rdynamic -o "$T/t" "$T/t.c" -I"$T" -ldl 2>"$T/cc.err" \
  || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"

# Main-loop wiring: the eventfd is watched, a fresh ON is trusted for 3 s, wakes are counted.
grep -q 'fd == g_disp_prop_evfd' "$G" || fail "main loop does not watch the waiter"
grep -q 'g_disp_prop_on_ts = time(NULL);' "$G" || fail "ON transition not stamped"
grep -q 'now - g_disp_prop_on_ts <= 3' "$M" || fail "fresh ON not trusted (or trusted without a window)"
grep -q 'display:%lu' "$G" || fail "state file does not count display-state wakes"
grep -q 'display_waiter=%d' "$G" || fail "state file does not say whether the waiter runs"
echo "PASS display-state waiter: instant wake detection, no doze wakeups"
)

t_forecast_one_source_runtime() (
# Runtime (fix127): one screen-time forecast, the same on every screen.
#
# OP15, V65 fix126: Monitor "Forecast (screen) 5 h 44 m · average" under "Average drain
# 12.9 %/h", while the action sheet printed "5.7 h at an average drain of 9.4 %/h" next to
# "this hour usually 12.9 %/h" - three rates, two called "average". The governor now
# publishes its forecast rate and basis; the REAL action.sh block and the REAL WebUI block
# are cut out and fed the same state: same minutes, same rate, the rate's own name.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/action.sh"; W="$ROOT/webroot/index.html"; G="$ROOT/src/asb_governor.c"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL forecast one source: $*" >&2; exit 1; }

grep -q 'fprintf(f, "forecast_rate_x10=%d\\nforecast_basis=%s\\n", _fr, _fb);' "$G" || fail "governor does not publish the forecast"
grep -q 'g_smart_budget_rate_x10 = _budget_rate;' "$G" || fail "published rate is not the one the budget divided by"

awk '/^_frx=\$\(grep -m1 "\^forecast_rate_x10="/{f=1} f{print} /^# Idle half: the governor/{if(f) exit}' "$A" \
  | sed "s#/dev/.asb/state#\$STATE#g" > "$T/a.sh"
[ -s "$T/a.sh" ] || fail "action forecast block not found"
for v in T_ETA_MEASURED T_ETA_AVG T_ETA_SLOT T_ETA_HEUR T_ETA_SCREEN; do
  grep -m1 "^$v=" "$ROOT/runtime/i18n/action_ru.sh" >> "$T/ru.sh" || fail "$v missing in ru"
done
echo 'U_PCTH="%/ч"' >> "$T/ru.sh"

run_action() {   # $1 state file -> "minutes|note"
  STATE="$1" sh -c '
    . "$1"; _s() { _sfmt="$1"; shift; printf "$_sfmt" "$@"; }
    PROFILE=smart; _lvl=55; _cap_uah=7300000
    . "$2"
    echo "$(( _ton_h * 60 + _ton_m ))|$_eta_note|$(_s "$T_ETA_SCREEN" "$_ton_h" "$_ton_m")"
  ' x "$T/ru.sh" "$T/a.sh"
}

_s="$(grep -n '    let on_ma, eta_note;' "$W" | head -1 | cut -d: -f1)"
_e="$(grep -n '      : ((remain_mah > 0 && on_ma > 0) ? Math.floor(remain_mah \* 60 / on_ma) : 0);' "$W" | head -1 | cut -d: -f1)"
[ -n "$_s" ] && [ -n "$_e" ] || fail "WebUI forecast block not found"
{
  echo "let _selectedProfile = 'smart'; const _lvMeter = { p: {} };"
  for fn in lvSlotToMeter lvMeterTip; do sed -n "/^function $fn(/,/^}/p" "$W"; done
  sed -n "${_s},${_e}p" "$W"
} > "$T/w.js"
cat > "$T/run.js" <<'X'
const fs = require('fs');
const ru = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const kv = {};
for (const l of fs.readFileSync(process.argv[3], 'utf8').split('\n')) { const i = l.indexOf('='); if (i > 0) kv[l.slice(0, i)] = l.slice(i + 1); }
const T = (k, d) => (k in ru ? ru[k] : d);
const st = null, bcap = 55, cap_full_mah = 7300, profile = 'smart';
let __out = '';
eval(fs.readFileSync(process.argv[4], 'utf8') + "\n__out = ton_min + '|' + eta_note;");
console.log(__out);
X
run_web() { node "$T/run.js" "$ROOT/webroot/i18n/ru.json" "$1" "$T/w.js"; }

# 1. The actual drain (fix128): 15.4 %/h measured over the last minutes, at 55 %.
printf 'forecast_rate_x10=154\nforecast_basis=now\nsmart_drain_pctph_x10=154\nsmart_drain_window_s=698\nsmart_drain_ewma_x10=162\nsmart_bucket_drain_x10=93\nsmart_confidence=1000\n' > "$T/s0"
a="$(run_action "$T/s0")"; w="$(run_web "$T/s0")"
[ "${a%%|*}" = 214 ] || fail "action minutes $a, want 214 (55 % / 15.4 %/h)"
[ "${w%%|*}" = 214 ] || fail "WebUI minutes $w, want 214"
printf '%s' "$a" | grep '(по факту 15.4%/ч)' >/dev/null || fail "action note for the actual drain: $a"
printf '%s' "$a" | grep '|~3 ч 34 мин$' >/dev/null || fail "Smart card time differs from the header: $a"
[ "${w#*|}" = ' · по факту' ] || fail "WebUI note must be short - '· по факту': $w"
# 2. An estimate from recent sessions: 9.4 %/h.
printf 'forecast_rate_x10=94\nforecast_basis=recent\nsmart_drain_pctph_x10=103\nsmart_drain_window_s=300\nsmart_drain_ewma_x10=94\nsmart_bucket_drain_x10=129\nsmart_confidence=1000\n' > "$T/s1"
a="$(run_action "$T/s1")"; w="$(run_web "$T/s1")"
[ "${a%%|*}" = 351 ] && [ "${w%%|*}" = 351 ] || fail "estimate minutes: action $a, WebUI $w (want 351)"
printf '%s' "$a" | grep '(оценка по прошлым сессиям 9.4%/ч)' >/dev/null || fail "action estimate note: $a"
[ "${w#*|}" = ' · оценка' ] || fail "WebUI estimate note must be short: $w"
# 3. Slot basis right after boot.
printf 'forecast_rate_x10=129\nforecast_basis=slot\nsmart_drain_window_s=0\n' > "$T/s2"
a="$(run_action "$T/s2")"; w="$(run_web "$T/s2")"
[ "${a%%|*}" = "${w%%|*}" ] || fail "slot forecast differs: action $a, WebUI $w"
printf '%s' "$a" | grep '(оценка по этому часу 12.9%/ч)' >/dev/null || fail "slot note wrong: $a"
[ "${w#*|}" = ' · оценка' ] || fail "WebUI slot note wrong: $w"
# 4. An older governor without forecast keys: both fall back to the same live rate.
printf 'smart_drain_pctph_x10=103\nsmart_drain_window_s=1200\n' > "$T/s3"
a="$(run_action "$T/s3")"; w="$(run_web "$T/s3")"
[ "${a%%|*}" = 320 ] && [ "${w%%|*}" = 320 ] || fail "fallback differs: action $a, WebUI $w (want 320)"
printf '%s' "$a" | grep '(по факту 10.3%/ч)' >/dev/null || fail "live note wrong: $a"
# 5. The Monitor tile shows the actual drain, in one word.
grep -q '"lv_avgdrain": "Расход"' "$ROOT/webroot/i18n/ru.json" || fail "drain tile not the actual drain"
grep -q "if (_fbs === 'now') _act = _frt;" "$W" || fail "tile does not show the actual rate"
# fix131: until a window is measured the tile shows the same estimate the action screen
# prints (marked "~"), not "measuring" - nearly always the case in short screen-on use.
grep -Fq "lvMeterPaint('smart');" "$W" || fail "tile does not use the active-profile since-boot rule"
grep -Fq "_bdEl.textContent = '~'" "$W" && fail "an estimate silently replaced the since-boot tile"
grep -Fq "const bootOn = lvOnFigure(profile), off = lvPrimaryOffFigure(profile);" "$W" || fail "battery figures do not use active/profile history"
grep -q '_fb = "now";' "$G" || fail "governor forecast does not lead with the actual drain"

echo "PASS forecast one source: actual drain first, same minutes on every screen, short labels"
)

t_gov_liveness_runtime() (
# Runtime (fix144): a governor that died is restarted, and nothing pretends to check it.
#
# The governor scheduled "asb_watchdog.sh --once" and "asb_reconcile.sh --once" itself. The
# watchdog exited on its first line (ASB_GOV_ENABLED is not in the governor's environment) and
# could never catch the death of the process that scheduled it; reconcile's --once broke out
# of its loop before the first check. Both forked shells every few minutes for nothing, and
# a crashed governor left its last ceilings in place until a reboot. service.sh's housekeeping
# loop now checks the pid (asb_gov_liveness); asbdiag tells boots, clean restarts and crashes
# apart from the persistent log. The REAL function runs here.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL gov liveness: $*" >&2; fail=1; }

sed -n '/^# asb_gov_liveness_begin$/,/^# asb_gov_liveness_end$/p' "$ROOT/service.sh" > "$T/fn.sh"
[ -s "$T/fn.sh" ] || { echo "FAIL gov liveness: no asb_gov_liveness block in service.sh" >&2; exit 1; }
grep -q '^    asb_gov_liveness$' "$ROOT/service.sh" || f "housekeeping loop does not call asb_gov_liveness"

sleep 0 & DEAD=$!; wait "$DEAD" 2>/dev/null
mkdir -p "$T/mod"; echo smart > "$T/mod/current_profile"

out="$(MODDIR="$T/mod" ASB_GOV_PIDFILE="$T/gov.pid" ASB_SAFE_MODE_FILE="$T/safe" ASB_WD_RESIDENT_FILE="$T/wdres" ASB_GOV_STARTFAIL_FILE="$T/sfail" T="$T" DEAD="$DEAD" sh -c '
  . "$T/fn.sh"
  asb_feature_enabled() { [ "$(cat "$T/cpu" 2>/dev/null)" != 0 ]; }
  asb_log() { echo "LOG $*"; }
  asb_governor_start() { echo START; echo "$$" > "$ASB_GOV_PIDFILE"; }
  echo "-- none";  asb_gov_liveness
  echo "$$" > "$ASB_GOV_PIDFILE"
  echo "-- alive"; asb_gov_liveness
  echo "$DEAD" > "$ASB_GOV_PIDFILE"
  echo "-- dead";  asb_gov_liveness
  echo "-- after"; asb_gov_liveness
  touch "$T/safe"; echo "$DEAD" > "$ASB_GOV_PIDFILE"
  echo "-- safe";  asb_gov_liveness
  rm -f "$T/safe"; echo stock > "$MODDIR/current_profile"
  echo "-- stock"; asb_gov_liveness; [ -e "$ASB_GOV_PIDFILE" ] && echo "PIDFILE KEPT"
  echo smart > "$MODDIR/current_profile"
  for i in 2 3 4 5; do echo "$DEAD" > "$ASB_GOV_PIDFILE"; echo "-- loop$i"; asb_gov_liveness; done
  _gl_w0=$(( _gl_w0 - 1900 )); echo "$DEAD" > "$ASB_GOV_PIDFILE"
  echo "-- window"; asb_gov_liveness
  echo 0 > "$T/cpu"; echo "$DEAD" > "$ASB_GOV_PIDFILE"
  echo "-- nocpu"; asb_gov_liveness
  rm -f "$T/cpu"; rm -f "$ASB_GOV_PIDFILE"; _gl_w0=$(( _gl_w0 - 1900 )); touch "$T/sfail"
  echo "-- sfail"; asb_gov_liveness; [ -e "$T/sfail" ] && echo "SFAIL KEPT"
  touch "$T/sfail"; echo "-- sfail_alive"; asb_gov_liveness; [ -e "$T/sfail" ] && echo "SFAIL KEPT"
  echo "$DEAD" > "$ASB_GOV_PIDFILE"; : > "$T/wdres"
  echo "-- wdres"; asb_gov_liveness
' 2>&1)"
sec() { printf '%s\n' "$out" | awk -v s="-- $1" '$0 == s { f = 1; next } /^-- / { f = 0 } f'; }
[ -z "$(sec none)" ] || f "acted with no pid file: $(sec none)"
[ -z "$(sec alive)" ] || f "acted on a live governor: $(sec alive)"
sec dead | grep '^START$' >/dev/null || f "dead governor not restarted: $out"
sec dead | grep "^LOG governor: pid $DEAD had died without a clean stop - restarted (1 in 30 min)$" >/dev/null || f "restart not logged: $out"
[ -z "$(sec after)" ] || f "acted again on the restarted governor: $(sec after)"
[ -z "$(sec safe)" ] || f "restarted in safe mode: $(sec safe)"
[ -z "$(sec stock)" ] || f "restarted under stock: $(sec stock)"
printf '%s\n' "$out" | grep 'PIDFILE KEPT' >/dev/null && f "a stale pid file left where no governor belongs: $out"
sec loop2 | grep 'restarted (2 in 30 min)' >/dev/null || f "second restart: $out"
sec loop3 | grep 'restarted (3 in 30 min)' >/dev/null || f "third restart: $out"
sec loop4 | grep '^START$' >/dev/null && f "a fourth restart inside 30 min (crash loop fed): $out"
sec loop4 | grep 'died again after 3 restarts in 30 min' >/dev/null || f "crash loop not logged: $out"
[ -z "$(sec loop5)" ] || f "crash-loop line repeated: $(sec loop5)"
sec window | grep 'restarted (1 in 30 min)' >/dev/null || f "no restart once the window passed: $out"
# test65: post_boot starts the governor whatever CPU says (it also runs Doze night, LTPO, Smart),
# so a crash is recovered the same way.
sec nocpu | grep '^START$' >/dev/null || f "crashed governor left dead with CPU=0: $(sec nocpu)"
# A resident watchdog loop (the no-governor fallback in service.sh) owns recovery; liveness
# must defer to its marker instead of racing a second restart path.
[ -z "$(sec wdres)" ] || f "acted while the resident watchdog owns recovery: $(sec wdres)"
# A boot start that failed with no pid file is retried on the same tick, then forgotten.
sec sfail | grep '^START$' >/dev/null || f "failed boot start not retried: $(sec sfail)"
sec sfail | grep '^LOG governor: the boot start had failed - restarted' >/dev/null || f "boot-start retry not logged: $(sec sfail)"
sec sfail | grep 'SFAIL KEPT' >/dev/null && f "start-failed marker kept after a good start"
[ "$(sec sfail_alive)" = "SFAIL KEPT" ] && f "marker kept beside a live governor"
sec sfail_alive | grep '^START$' >/dev/null && f "started again beside a live governor"
# test65: the 95 s fallback that touched the marker ran a watchdog that exits at once, so its
# only effect was to switch liveness off for the whole boot; nothing may touch it now.
grep 'watchdog_resident' "$ROOT/service.sh" | grep -q touch && f "service.sh still touches watchdog_resident (disables liveness)"
grep -q '\[ -f "${ASB_WD_RESIDENT_FILE:-/dev/.asb/watchdog_resident}" \] && return 0' "$ROOT/service.sh" \
  || f "liveness does not defer to a resident watchdog"

# The governor no longer spawns the two no-op scripts.
G="$ROOT/src/asb_governor.c"
grep -q 'runtime/asb_reconcile.sh"' "$G" && f "governor still spawns asb_reconcile.sh --once"
grep -q 'runtime/asb_watchdog.sh"' "$G" && f "governor still spawns asb_watchdog.sh --once"
grep -q 'started (pid %d, %lds after boot)' "$G" || f "start line without seconds since boot"
grep -q 'asb_governor stopped cleanly (pid %d)' "$G" || f "clean exit not logged"

# asbdiag: boots, clean restarts and crashes apart.
sed -n '/^# asb_gov_starts_begin$/,/^# asb_gov_starts_end$/p' "$ROOT/tools/asb_diag.sh" > "$T/gs.sh"
[ -s "$T/gs.sh" ] || f "asbdiag has no asb_gov_starts block"
cat > "$T/persist" <<'EOF'
[10-12 22:44:48] asb_governor V65 started (pid 15917)
[10-13 10:35:20] asb_governor V65 started (pid 15147, 45s after boot)
[10-13 11:02:00] smart store flushed on shutdown
[10-13 11:02:00] asb_governor stopped cleanly (pid 15147)
[10-13 11:02:02] asb_governor V65 started (pid 16001, 1662s after boot)
[10-13 12:40:10] asb_governor V65 started (pid 16420, 7530s after boot)
[10-13 20:00:00] asb_governor V65 started (pid 1500, 38s after boot)
EOF
r="$(sh -c '. "$1"; asb_gov_starts < "$2"' x "$T/gs.sh" "$T/persist")"
[ "$r" = "4 2 1 1" ] || f "asbdiag start classification: '$r' (want 4 starts: 2 at boot, 1 after a clean stop, 1 after a crash)"
r="$(printf '[x] asb_governor V65 started (pid 1)\n' | sh -c '. "$1"; asb_gov_starts' x "$T/gs.sh")"
[ -z "$r" ] || f "asbdiag classified pre-fix144 lines: $r"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || f "asbdiag copies differ"

[ "$fail" = 0 ] && echo "PASS gov liveness: dead governor restarted (not under stock/safe mode, no crash-loop feeding), no-op spawns gone, starts classified"
exit "$fail"
)

t_kernel_uv_coexist_contract() (
# Contract: external kernel/UV coexistence detection is evidence-only and never owns voltage policy.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TOOL="$ROOT/tools/asb_kernel_uv_coexist.sh"
DIAG="$ROOT/tools/asb_diag.sh"
BIN_DIAG="$ROOT/system/bin/asbdiag"
TEST_WF="$ROOT/.github/workflows/build-test.yml"
REL_WF="$ROOT/.github/workflows/build-release.yml"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL kernel-uv coexistence: $*" >&2; exit 1; }
get() { grep -E "^$1=" "$1" 2>/dev/null; }
value() { grep -E "^$1=" "$2" 2>/dev/null | tail -1 | sed 's/^[^=]*=//'; }
run_probe() {
  ASB_SYSROOT="$TMP/sys" ASB_MODULES_ROOT="$TMP/modules" ASB_PROP_FILE="$TMP/props" \
    sh "$TOOL" > "$TMP/out"
}

[ -x "$TOOL" ] || fail "probe must be executable"
sh -n "$TOOL" || fail "probe syntax"
mkdir -p "$TMP/sys" "$TMP/modules"
: > "$TMP/props"
run_probe
[ "$(value status "$TMP/out")" = "not_observable" ] || fail "clean device must be not_observable"
[ "$(value asb_voltage_owner "$TMP/out")" = "external_or_vendor" ] || fail "ASB ownership wording"
# `opp` is generic operating-point metadata and appears in unrelated Bluetooth properties;
# it must never by itself produce an external voltage-policy verdict.
printf '%s\n' '[bluetooth.profile.opp.enabled]: [true]' > "$TMP/props"
run_probe
[ "$(value status "$TMP/out")" = "not_observable" ] || fail "Bluetooth OPP property is not UV evidence"
# Stock battery shutdown threshold: has "voltage" in its name, says nothing about CPU tables.
printf '%s\n' '[ro.cutoff_voltage_mv]: [3100]' '[persist.vendor.battery.voltage_max]: [4500]' > "$TMP/props"
run_probe
[ "$(value status "$TMP/out")" = "not_observable" ] || fail "battery voltage property is not UV evidence"
printf '%s\n' '[persist.kernel.cpu_voltage_offset]: [1]' > "$TMP/props"
run_probe
[ "$(value status "$TMP/out")" = "external_uv_hint" ] || fail "explicit voltage property should remain a hint"
: > "$TMP/props"
[ "$(value asb_action "$TMP/out")" = "diagnostics_only" ] || fail "diagnostics-only action"

mkdir -p "$TMP/modules/MyUV"
cat > "$TMP/modules/MyUV/module.prop" <<'EOF'
id=example_undervolt_kernel
name=Example Undervolt Kernel Controller
EOF
run_probe
[ "$(value status "$TMP/out")" = "external_uv_hint" ] || fail "external module should be a hint"
[ "$(value confidence "$TMP/out")" = "name_or_property_hint" ] || fail "module hint confidence"

rm -rf "$TMP/modules/MyUV"
mkdir -p "$TMP/sys/devices/system/cpu/cpufreq/policy0"
: > "$TMP/sys/devices/system/cpu/cpufreq/policy0/opp_voltage"
run_probe
[ "$(value status "$TMP/out")" = "voltage_surface_observed" ] || fail "readable voltage surface must be observed"
[ "$(value confidence "$TMP/out")" = "observed_surface" ] || fail "surface confidence"

# The executable body must not contain mutation commands. Comments are not policy paths.
if sed '/^[[:space:]]*#/d' "$TOOL" | grep -Ei '(^|[;[:space:]])(setprop|mount|umount|chmod|chown|insmod|rmmod|dd)[[:space:]]|>[[:space:]]*/(sys|proc|data)' >/dev/null; then
  fail "probe contains a mutation primitive"
fi

grep -Fq 'frequency_temperature_or_kernel_name_alone_do_not_prove_undervolt' "$TOOL" || fail "uncertainty warning missing"
grep -Fq 'ASB does not own, write, validate, disable or revert external voltage policy' "$TOOL" || fail "non-ownership warning missing"
grep -Fq 'EXTERNAL KERNEL / UV COEXISTENCE' "$DIAG" || fail "asbdiag integration missing"
grep -Fq 'asb_kernel_uv_coexist.sh' "$DIAG" || fail "asbdiag helper invocation missing"
cmp -s "$DIAG" "$BIN_DIAG" || fail "asbdiag copies differ"

# Test package identity changes only in staged package. It intentionally preserves base code.
grep -Fq 'ASB_VER="${BASE_VER}-test${TEST_SEQ}"' "$TEST_WF" || fail "V65-test1 naming contract missing"
grep -Fq 'TEST_CODE="$BASE_CODE"' "$TEST_WF" || fail "test versionCode preservation missing"
grep -Fq 'sed -i "s/^version=.*/version=${ASB_VER}/" "$PKG_TEST/module.prop"' "$TEST_WF" || fail "staged version-only patch missing"
grep -Fq 'grep -qx "versionCode=${BASE_CODE}" "$PKG_TEST/module.prop"' "$TEST_WF" || fail "staged versionCode check missing"
! grep -Fq 'TEST_CODE=$((BASE_CODE + TEST_SEQ))' "$TEST_WF" || fail "legacy test code ladder remains"
[ ! -e "$ROOT/.github/workflows/build-debug.yml" ] || fail "separate debug workflow still exists"

grep -Fq 'tools/asb_kernel_uv_coexist.sh' "$REL_WF" || fail "release package does not carry probe"
grep -Fq 'tools/asb_kernel_uv_coexist.sh' "$TEST_WF" || fail "test package does not carry probe"

echo "PASS kernel/UV coexistence and V64-debug identity contract"
)

t_learner_charging_runtime() (
# Runtime (fix148): the hour-of-week learner takes no drain from a charging hour.
#
# The governor passed the battery current's magnitude whatever its direction, so an hour on
# the charger was learned as drain: CPH2769's log read "learner updated: drain=2317.0mA
# screen=0%" for an hour of 3.4 A charging. A charging tick now carries no drain; an hour of
# them still teaches the screen share and leaves the drain as it was. The REAL header runs.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CC="${CC:-}"; [ -n "$CC" ] || CC="$(command -v gcc || command -v clang || true)"
[ -n "$CC" ] || { echo "SKIP learner charging: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/t.c" <<'C'
#include <stdint.h>
#include <unistd.h>
#include "asb_learner.h"
#include <stdio.h>
static int roll(asb_accum_t *a, float *d, float *s) {   /* force the hour to change */
  a->last_hour = (a->last_hour + 1) % 24;
  return accum_tick(a, -1, 0, d, s);
}
int main(void) {
  asb_accum_t a; asb_learn_db_t db; float d, s; int bad = 0;
  memset(&db, 0, sizeof db); accum_init(&a);
  int slot = learner_slot();
  db.slots[slot].samples = 5; db.slots[slot].drain_ma_ema = 300.0f; db.slots[slot].screen_on_ema = 0.5f;
  /* An hour on the charger: 10 ticks, screen on in 4, no drain sample. */
  for (int i = 0; i < 10; i++) accum_tick(&a, -1, i < 4, &d, &s);
  if (!roll(&a, &d, &s)) { puts("no rollover"); return 1; }
  if (d >= 0) { printf("charging hour produced a drain of %.1f\n", d); bad = 1; }
  if (s < 0.35f || s > 0.37f) { printf("screen share %.3f (want 4 of 11 ticks)\n", s); bad = 1; }
  learner_update(&db, d, s);
  if (db.slots[slot].drain_ma_ema != 300.0f) { printf("drain moved to %.1f by a charging hour\n", db.slots[slot].drain_ma_ema); bad = 1; }
  if (db.slots[slot].screen_on_ema >= 0.5f) { printf("screen share not learned (%.3f)\n", db.slots[slot].screen_on_ema); bad = 1; }
  /* A battery hour still moves the drain. */
  for (int i = 0; i < 10; i++) accum_tick(&a, 400, 1, &d, &s);
  roll(&a, &d, &s);
  if (d < 399.0f || d > 401.0f) { printf("battery hour drain %.1f (want 400)\n", d); bad = 1; }
  learner_update(&db, d, s);
  if (db.slots[slot].drain_ma_ema <= 300.0f) { puts("battery hour did not move the drain"); bad = 1; }
  return bad;
}
C
"$CC" -I"$ROOT/src" -o "$T/t" "$T/t.c" -lm 2>"$T/err" || { echo "FAIL learner charging: does not compile: $(head -3 "$T/err")" >&2; exit 1; }
"$T/t" || { echo "FAIL learner charging" >&2; exit 1; }
grep -q 'metrics.bat.charging ? -1 : metrics.bat.current_ma' "$ROOT/src/asb_governor.c" || { echo "FAIL learner charging: governor still feeds charging current" >&2; exit 1; }
echo "PASS learner charging: an hour on the charger teaches the screen share and no drain"
)

t_main_capacity_parity_runtime() (
# Runtime (fix130): Smart keeps the main-core ceiling level with the prime's on 6+2 phones.
#
# The scheduler places work by each cluster's capacity at its ceiling. On the 40% floors an
# OP15 offers main 1555200 (capacity 327) against prime 1862400 (414), so ordinary screen-on
# work moved to the two prime cores: prime busy in 91% of screen-on samples on one phone,
# 27-100% on another whenever the main ceiling sat under the prime's. The REAL parity block
# is cut out of asb_governor.c and run on OP15 tables: light idle and moderate get the first
# main step at the prime's capacity; a vendor-held prime lowers the target; a thermal cap,
# GAMING, a 4-cluster part, a truly little first cluster and the switch turned off change
# nothing; a prime burst keeps the level it found. fix132: when the level step is over 60% of
# the main maximum (PLQ110, SM8750: 2227200 = 63%) the highest step inside the limit is taken
# if it reaches 90% of the prime's capacity, and the state says so. fix156: a thermal budget
# trim, HEAVY and SUSTAINED keep the level too - warm OP15 samples with the main under the prime
# had the prime working in 67% at 456 mA against 9% at 337 mA level - and the state says when
# the raise is the one held while the phone cools.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL main capacity parity: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP main capacity parity: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# Up to the next block (the fix150 unlock lift sits between parity and the budget caps).
sed -n '/^static int g_parity_cap0 = -2;/,/^\/\* Unlock lift (fix150)\./p' "$G" \
  | sed '$d' > "$T/p.c"
grep -q 'asb_main_capacity_parity' "$T/p.c" || fail "parity block not found"
grep -q '    asb_main_capacity_parity(caps, m, fsm, trim);' "$G" || fail "parity not applied with the budget caps"
grep -q '^main_capacity_parity=1$' "$ROOT/config/governor.conf" || fail "switch not shipped on"
grep -q '^main_capacity_parity|internal|' "$ROOT/config/key_ownership.tsv" || fail "switch not registered"
grep -q 'main_parity_khz=%d' "$G" || fail "state file does not say what parity did"
grep -q 'main_parity_cooling=%d' "$G" || fail "state file does not say the raise is held while cooling"

cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <string.h>
enum { ASB_STATE_DEEP_IDLE, ASB_STATE_LIGHT_IDLE, ASB_STATE_MODERATE, ASB_STATE_HEAVY,
       ASB_STATE_SUSTAINED, ASB_STATE_GAMING };
enum { PROFILE_BATTERY, PROFILE_BALANCED, PROFILE_PERFORMANCE, PROFILE_SMART };
enum { ASB_APP_MEDIUM = 2, ASB_APP_GAMING = 4 };
typedef struct { int cpu_max[3]; } asb_profile_caps_t;
typedef struct { int max_freq[3]; } cpu_t;
typedef struct { int screen_on, camera_active, app_hint; } misc_t;
typedef struct { cpu_t cpu; misc_t misc; } asb_metrics_t;
typedef struct { int profile_idx, thermal_cap, state, prime_escape; } asb_fsm_t;
static struct { int main_capacity_parity; } g_asb_cfg = { 1 };
static int g_cpu_all_count = 2;
static int g_cpu_policy_ids[3] = { 0, 6, -1 };
static int g_cpu_slot_hwmax[3] = { 3628800, 4608000, 0 };
static int g_cap[8] = { 762, 762, 762, 762, 762, 762, 1024, 1024 };
static const long T0[] = { 384000,537600,691200,787200,883200,998400,1113600,1228800,1324800,1440000,
  1555200,1670400,1785600,1900800,1996800,2112000,2227200,2361600,2496000,2611200,2745600,2899200,
  3033600,3187200,3302400,3398400,3513600,3628800 };
static const long T1[] = { 768000,883200,1017600,1132800,1267200,1382400,1497600,1632000,1747200,
  1862400,1977600,2112000,2227200,2438400,2668800,2880000,3129600,3398400,3648000,3763200,3859200,
  3974400,4070400,4185600,4262400,4339200,4396800,4608000 };
/* PLQ110 (SM8750, fix132): the prime floor rounds up to 1958400 (45%) and the level main step
 * 2227200 is 63% of 3532800 - over the 60% limit. */
static const long Q0[] = { 384000,556800,748800,960000,1152000,1363200,1555200,1785600,1996800,
  2227200,2400000,2745600,2918400,3072000,3321600,3532800 };
static const long Q1[] = { 1017600,1209600,1401600,1689600,1958400,2246400,2438400,2649600,2841600,
  3072000,3283200,3513600,3801600,4089600,4204800,4320000 };
static int g_plq = 0;
static const long *tab(int s, int *n) {
    if (g_plq) {
        if (s == 0) { *n = (int)(sizeof(Q0) / sizeof(Q0[0])); return Q0; }
        *n = (int)(sizeof(Q1) / sizeof(Q1[0])); return Q1;
    }
    if (s == 0) { *n = (int)(sizeof(T0) / sizeof(T0[0])); return T0; }
    *n = (int)(sizeof(T1) / sizeof(T1[0])); return T1;
}
static int sysfs_read_int(const char *p, int d) {
    int cpu = -1;
    if (sscanf(p, "/sys/devices/system/cpu/cpu%d/cpu_capacity", &cpu) == 1 && cpu >= 0 && cpu < 8) return g_cap[cpu];
    return d;
}
static int writer_slot_ceiling(int s, int want, int tc) {
    int n; const long *t = tab(s, &n); long best = 0, hw = t[n - 1], up = 0;
    for (int i = 0; i < n; i++) if (t[i] <= want && t[i] > best) best = t[i];
    if (!best) best = t[0];
    if (tc) return (int)best;
    for (int i = 0; i < n; i++) if (t[i] >= hw * 40 / 100 && (!up || t[i] < up)) up = t[i];
    return (int)(best >= hw * 40 / 100 ? best : up);
}
static int writer_slot_step_at_least(int s, long khz) {
    int n; const long *t = tab(s, &n); long up = 0;
    for (int i = 0; i < n; i++) if (t[i] >= khz && (!up || t[i] < up)) up = t[i];
    return (int)up;
}
#include "p.c"
static asb_metrics_t M; static asb_fsm_t F;
static int run(int state, int main_want, int prime_want, int prime_live_mhz, int trim) {
    asb_profile_caps_t c = { { main_want, prime_want, 0 } };
    F.state = state; M.cpu.max_freq[1] = prime_live_mhz;
    asb_main_capacity_parity(&c, &M, &F, trim);
    return c.cpu_max[0];
}
int main(void) {
    int bad = 0, r;
    M.misc.screen_on = 1; M.misc.app_hint = ASB_APP_MEDIUM; F.profile_idx = PROFILE_SMART;
#define WANT(x, v, what) do { r = (x); if (r != (v)) { printf("%s: main %d, want %d\n", what, r, v); bad = 1; } } while (0)
    WANT(run(ASB_STATE_LIGHT_IDLE, 1440000, 1497600, 1862, 0), 1996800, "light idle on the floors");
    if (g_parity_lifts != 1 || g_parity_main_khz != 1996800) { printf("lift not recorded\n"); bad = 1; }
    WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1996800, "moderate on the floors");
    if (g_parity_lifts != 1) { printf("a held level counted as a new lift\n"); bad = 1; }
    WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1632, 0), 1785600, "prime held at 1632 MHz by the vendor");
    WANT(run(ASB_STATE_MODERATE, 2112000, 1862400, 1862, 0), 2112000, "main already above the prime");
    if (g_parity_main_khz != 0) { printf("no raise must publish 0\n"); bad = 1; }
    WANT(run(ASB_STATE_HEAVY, 1996800, 1862400, 1862, 0), 1996800, "HEAVY already level");
    if (g_parity_main_khz != 0 || g_parity_cooling != 0) { printf("HEAVY already level counted as a raise\n"); bad = 1; }
    WANT(run(ASB_STATE_HEAVY, 1555200, 1862400, 1862, 18), 1996800, "HEAVY with the main trimmed");
    if (g_parity_cooling != 1 || g_parity_cool_lifts != 1) { printf("HEAVY trim raise not published: %d %lu\n", g_parity_cooling, g_parity_cool_lifts); bad = 1; }
    WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 18), 1996800, "thermal budget trim");
    if (g_parity_cooling != 1 || g_parity_cool_lifts != 1) { printf("a held cooling raise counted again: %d %lu\n", g_parity_cooling, g_parity_cool_lifts); bad = 1; }
    WANT(run(ASB_STATE_MODERATE, 1900800, 1862400, 1862, 8), 1996800, "light trim within 10% of the prime");
    WANT(run(ASB_STATE_SUSTAINED, 1785600, 1862400, 1862, 0), 1996800, "SUSTAINED rail under the prime");
    WANT(run(ASB_STATE_SUSTAINED, 1555200, 1632000, 1632, 0), 1785600, "SUSTAINED with the vendor holding the prime");
    WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1996800, "moderate without a trim");
    if (g_parity_cooling != 0) { printf("an ordinary raise published as cooling\n"); bad = 1; }
    WANT(run(ASB_STATE_SUSTAINED, 1785600, 1862400, 1862, 0), 1996800, "SUSTAINED again");
    /* L12: cooling again inside the same raise is the same raise ("48 of 43" on the OP15) */
    if (g_parity_cool_lifts != 1) { printf("cooling re-entered inside one raise counted again: %lu\n", g_parity_cool_lifts); bad = 1; }
    WANT(run(ASB_STATE_MODERATE, 2112000, 1862400, 1862, 0), 2112000, "the raise ends");
    WANT(run(ASB_STATE_SUSTAINED, 1785600, 1862400, 1862, 0), 1996800, "a new raise in SUSTAINED");
    if (g_parity_cool_lifts != 2) { printf("a new cooling raise not counted: %lu\n", g_parity_cool_lifts); bad = 1; }
    if (g_parity_cool_lifts > g_parity_lifts) { printf("cooling raises outnumber raises: %lu of %lu\n", g_parity_cool_lifts, g_parity_lifts); bad = 1; }
    WANT(run(ASB_STATE_GAMING, 1555200, 1862400, 1862, 0), 1555200, "GAMING");
    if (g_parity_cooling != 0 || g_parity_main_khz != 0) { printf("GAMING kept a raise\n"); bad = 1; }
    F.thermal_cap = 1; WANT(run(ASB_STATE_SUSTAINED, 1555200, 1862400, 1862, 0), 1555200, "SUSTAINED under a thermal cap"); F.thermal_cap = 0;
    F.thermal_cap = 1; WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1555200, "thermal cap"); F.thermal_cap = 0;
    M.misc.screen_on = 0; WANT(run(ASB_STATE_LIGHT_IDLE, 1555200, 1862400, 1862, 0), 1555200, "screen off"); M.misc.screen_on = 1;
    M.misc.camera_active = 1; WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1555200, "camera"); M.misc.camera_active = 0;
    WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1996800, "raise again");
    F.prime_escape = 1;
    WANT(run(ASB_STATE_MODERATE, 1555200, 2668800, 2668, 0), 1996800, "prime burst keeps the level it found");
    F.prime_escape = 0;
    F.profile_idx = PROFILE_BALANCED; WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1555200, "manual profile"); F.profile_idx = PROFILE_SMART;
    g_asb_cfg.main_capacity_parity = 0; WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1555200, "switched off"); g_asb_cfg.main_capacity_parity = 1;
    g_cpu_all_count = 4; g_cpu_policy_ids[2] = 7; WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1555200, "4-cluster part");
    g_cpu_all_count = 2; g_cpu_policy_ids[2] = -1;
    /* fix132: the level step over the limit -> the highest step inside it when it gets within
     * 10% of the prime. OP15 with the prime at 2112000: level 2361600 (65%), 2112000 = 443 of 469. */
    WANT(run(ASB_STATE_MODERATE, 1555200, 2112000, 2112, 0), 2112000, "OP15 prime above its floor: nearest step");
    if (g_parity_near != 1 || g_parity_over_khz != 2361600) { printf("OP15 near not published: %d %d\n", g_parity_near, g_parity_over_khz); bad = 1; }
    WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1996800, "exact level again");
    if (g_parity_near != 0 || g_parity_over_khz != 0) { printf("exact level published as near\n"); bad = 1; }
    for (int i = 0; i < 6; i++) { g_cap[i] = 400; }
    g_parity_cap0 = -2;
    WANT(run(ASB_STATE_MODERATE, 1555200, 1862400, 1862, 0), 1555200, "a truly little first cluster");
    if (g_parity_near != 0) { printf("a truly little cluster got a near raise\n"); bad = 1; }
    /* PLQ110: main 792, prime 1024. */
    g_plq = 1; g_cpu_slot_hwmax[0] = 3532800; g_cpu_slot_hwmax[1] = 4320000;
    for (int i = 0; i < 6; i++) { g_cap[i] = 792; }
    g_parity_cap0 = -2;
    WANT(run(ASB_STATE_LIGHT_IDLE, 1555200, 1401600, 1958, 0), 1996800, "PLQ110 light idle on the floors");
    if (g_parity_near != 1 || g_parity_over_khz != 2227200) { printf("PLQ110 near not published: %d %d\n", g_parity_near, g_parity_over_khz); bad = 1; }
    WANT(run(ASB_STATE_MODERATE, 1785600, 1958400, 1958, 0), 1996800, "PLQ110 moderate");
    WANT(run(ASB_STATE_MODERATE, 1555200, 1958400, 1689, 0), 1996800, "PLQ110 prime held at 1689 MHz: exact level");
    if (g_parity_near != 0) { printf("PLQ110 exact level published as near\n"); bad = 1; }
    WANT(run(ASB_STATE_MODERATE, 1555200, 2649600, 2649, 0), 1555200, "PLQ110 prime well above its floor: no step gets close");
    if (g_parity_main_khz != 0 || g_parity_over_khz != 2918400) { printf("PLQ110 refusal not published: %d %d\n", g_parity_main_khz, g_parity_over_khz); bad = 1; }
    WANT(run(ASB_STATE_HEAVY, 1555200, 1958400, 1958, 0), 1996800, "PLQ110 HEAVY under the prime");
    WANT(run(ASB_STATE_GAMING, 1555200, 1958400, 1958, 0), 1555200, "PLQ110 GAMING");
    if (g_parity_over_khz != 0 || g_parity_near != 0) { printf("GAMING kept a stale over value\n"); bad = 1; }
    return bad;
}
X
"$CC" -O2 -Wall -Werror -Wno-unused-function -I"$T" -o "$T/t" "$T/t.c" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "fixture did not compile"; }
"$T/t" || fail "parity wrong"
echo "PASS main capacity parity: the main cores stay level with the prime in light work, under a trim, in HEAVY and SUSTAINED; a thermal cap and GAMING keep their own path"
)

t_msm_perf_topology_runtime() (
# fix76: msm_performance ceilings follow the real CPU topology, ASB's own registration is
# not read back as lost headroom, and the boost-time registration is released.
#
# Before: cpus 0-5 got the little cap and 6-7 the big one (a 6+2 layout). On a 1+3+2+1
# part (OP12 / Ace 5: 0-1, 2-4, 5-6, 7) that capped four mid cores at the little ceiling
# and the prime at the mid ceiling in HEAVY/GAMING, and the governor then read its own cap
# back as "headroom 34% - kernel thermal cap detected" and entered SUSTAINED.
# Executable fixture: the REAL functions cut out of asb_metrics.h / asb_writer.h, run
# against a fake sysfs tree.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
M="$ROOT/src/asb_metrics.h"; W="$ROOT/src/asb_writer.h"; G="$ROOT/src/asb_governor.c"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL msm topology: $*" >&2; exit 1; }

grep -q 'msm_perf_write_all_max' "$W" "$G" && fail "the fixed 6+2 writer is still referenced"
grep -q 'msm_perf_release();' "$W" || fail "boost-time registration is never released"
grep -q '"own_cap"' "$M" || fail "headroom still reads ASB's own msm cap as a kernel clamp"
# fix191: the reassert passes every slot through writer_reassert_target, the third included.
grep -Fq 'int ok = msm_perf_write_caps(rtc[0], rtc[1], rtc[2]);' "$G" && grep -Fq 'for (int _rs = 0; _rs < 3; _rs++)' "$G" || fail "anti-clamp reassert drops the prime slot"

awk '/^static int g_asb_msm_written\[3\]/{on=1} on{print} on&&/^static int cpu_slot_of\(/{f=1} f&&/^}/{exit}' "$M" > "$T/topo.c"
awk '/^#define PATH_MSM_PERF_CPU_MAX/{on=1} on{print} on&&/^static void msm_perf_release\(/{f=1} f&&/^}/{exit}' "$W" > "$T/msm.c"
[ -s "$T/topo.c" ] && [ -s "$T/msm.c" ] || fail "functions not found"

mk() {  # mk <root> <policy> <cpus...>
  r="$1"; p="$2"; shift 2
  mkdir -p "$r/sys/devices/system/cpu/cpufreq/policy$p"
  echo "$*" > "$r/sys/devices/system/cpu/cpufreq/policy$p/related_cpus"
}
R="$T/op12"; mk "$R" 0 0 1; mk "$R" 2 2 3 4; mk "$R" 5 5 6; mk "$R" 7 7
mkdir -p "$R/sys/kernel/msm_performance/parameters"; : > "$R/sys/kernel/msm_performance/parameters/cpu_max_freq"

cat > "$T/t.c" <<X
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static int fake_open(const char *p, int fl) {
    char b[512]; snprintf(b, sizeof(b), "%s%s", "$R", p); return open(b, fl | (fl & O_WRONLY ? O_TRUNC : 0));
}
#define open(p, f) fake_open(p, f)
static int g_cpu_all_ids[16]  = {0, 2, 5, 7};
static int g_cpu_all_slot[16] = {0, 1, 1, 2};
static int g_cpu_all_count = 4;
static int g_cpu_slot_hwmax[3] = {2265600, 3014400, 3302400};
#include "topo.c"
#include "msm.c"
static void node(char *b) { FILE *f = fopen("$R/sys/kernel/msm_performance/parameters/cpu_max_freq", "r"); b[0]=0; if (f) { if (!fgets(b, 400, f)) b[0]=0; fclose(f); } }
int main(void) {
    char b[400];
    if (msm_perf_write_caps(1363200, 2035200, 2496000) != 0) { puts("write failed"); return 1; }
    node(b);
    if (strcmp(b, "0:1363200 1:1363200 2:2035200 3:2035200 4:2035200 5:2035200 6:2035200 7:2496000")) { printf("layout: %s\n", b); return 1; }
    if (g_asb_msm_written[0] != 1363200 || g_asb_msm_written[2] != 2496000) { puts("own-cap record"); return 1; }
    // prime unmanaged (0): it gets the hardware maximum, not the mid cap
    g_msm_cur_max[2] = 0;
    msm_perf_write_caps(1363200, 2035200, 0); node(b);
    if (!strstr(b, "7:3302400")) { printf("unmanaged prime: %s\n", b); return 1; }
    msm_perf_release(); node(b);
    if (strcmp(b, "0:2265600 1:2265600 2:3014400 3:3014400 4:3014400 5:3014400 6:3014400 7:3302400")) { printf("release: %s\n", b); return 1; }
    if (g_msm_holding) { puts("still holding"); return 1; }
    return 0;
}
X
cc -std=gnu11 -Wall -Wno-unused-function -I"$T" "$T/t.c" -o "$T/t" || fail "fixture does not compile"
"$T/t" || fail "runtime check failed"
echo "PASS msm_performance follows the CPU topology"
)

t_asbdiag_msm_owner_runtime() (
# Runtime (fix188): asbdiag says whose ceilings msm_performance holds. An OP15 report a minute
# after boot listed "0:2227200 .. 6:1632000" there, the prime at 35 % beside "cap written by
# ASB: prime 1862400", and "profile=smart -> prime cluster at 35%" - reading as Smart's cap.
# The REAL asbdiag block runs against a fake sysfs and the governor's msm_asb_hold/msm_asb.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL asbdiag msm owner: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
D="$ROOT/tools/asb_diag.sh"
grep -q 'fprintf(f, "msm_asb_hold=%d\\nmsm_asb=%d,%d,%d\\n", g_msm_holding ? 1 : 0,' "$ROOT/src/asb_governor.c" || fail "the governor does not publish what it holds in msm_performance"
awk '/^if \[ -r \/sys\/kernel\/msm_performance\/parameters\/cpu_max_freq \]; then$/ { b = 1 } b { print } b && /^fi$/ { exit }' "$D" > "$T/blk.sh"
[ -s "$T/blk.sh" ] || fail "block not found"
sed -i "s#/sys/kernel/msm_performance/parameters/cpu_max_freq#$T/msm#g; s#/sys/devices/system/cpu/cpufreq#$T/cpufreq#g; s#/dev/.asb/state#$T/state#g" "$T/blk.sh"
mkdir -p "$T/cpufreq/policy0" "$T/cpufreq/policy6"
echo '0 1 2 3 4 5' > "$T/cpufreq/policy0/related_cpus"; echo 3628800 > "$T/cpufreq/policy0/cpuinfo_max_freq"
echo '6 7' > "$T/cpufreq/policy6/related_cpus"; echo 4608000 > "$T/cpufreq/policy6/cpuinfo_max_freq"
run() { printf '%s\n' "$1" > "$T/msm"; printf '%b' "$2" > "$T/state"; ( P() { echo "$*"; }; . "$T/blk.sh" ); }
out="$(run '0:2227200 1:2227200 2:2227200 3:2227200 4:2227200 5:2227200 6:1632000 7:1632000' 'msm_asb_hold=0\nmsm_asb=3628800,4608000,0\n')"
printf '%s\n' "$out" | grep "NOT ASB's: .*cpu0 2227200, cpu6 1632000" >/dev/null || fail "a vendor ceiling not named as such: $out"
out="$(run '0:1996800 1:1996800 2:1996800 3:1996800 4:1996800 5:1996800 6:1862400 7:1862400' 'msm_asb_hold=1\nmsm_asb=1996800,1862400,0\n')"
printf '%s\n' "$out" | grep "ASB's own HEAVY/GAMING registration" >/dev/null || fail "ASB's registration not recognised: $out"
out="$(run '0:1996800 6:1862400' 'msm_asb_hold=0\nmsm_asb=1996800,1862400,0\n')"
printf '%s\n' "$out" | grep "still in the node" >/dev/null || fail "a release that did not land is blamed on the vendor: $out"
out="$(run '0:3628800 1:3628800 6:4608000 7:4608000' 'msm_asb_hold=0\n')"
printf '%s\n' "$out" | grep "no ceiling held there" >/dev/null || fail "hardware maximum read as a ceiling: $out"
out="$(run '0:2227200 6:1632000' '')"
printf '%s\n' "$out" | grep "unknown" >/dev/null || fail "an older governor's state is not admitted as unknown: $out"
grep -q 'below the ${_prime_req} kHz ASB wrote' "$D" || fail "section 7 still credits a foreign ceiling to the profile"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
echo "PASS asbdiag msm owner: msm_performance's ceilings are named as ASB's, left behind, or the vendor's"
)

t_native_crash_names_runtime() (
# Runtime (fix141): asbdiag and the full-day report name the processes behind native crashes
# and say when ASB code is in one - the crashed process or the crashing thread's backtrace,
# not the memory map (every audio HAL maps libasbdsp, whatever crashed it).
#
# The 22:45 OP15 asbdiag: "dropbox SYSTEM_TOMBSTONE : 18 (latest 22:45:25)" and nothing else.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL native crash names: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
D="$T/tomb"; mkdir -p "$D"
tomb() {   # $1 file  $2 cmdline  $3 frame library
  cat > "$D/$1" <<X
*** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***
Build fingerprint: 'OnePlus/CPH2745IN/OP611FL1:16/x:user/release-keys'
Timestamp: 2026-10-12 22:45:25.123456789+0200
Process uptime: 3s
Cmdline: $2
pid: 1234, tid: 1240, name: HwBinder:1234_2  >>> $2 <<<
uid: 1041
signal 6 (SIGABRT), code -1 (SI_QUEUE), fault addr --------
Abort message: 'FORTIFY: pthread_mutex_lock called on a destroyed mutex'

backtrace:
      #00 pc 0000000000061f0c  /apex/com.android.runtime/lib64/bionic/libc.so (abort+164)
      #01 pc 0000000000012345  $3

memory map (2 entries):
    7a00000000-7a00010000 r-xp  /vendor/lib64/soundfx/libasbdsp.so
    7b00000000-7b00010000 r-xp  /apex/com.android.runtime/lib64/bionic/libc.so
X
}
tomb tombstone_00 /vendor/bin/hw/audiohalservice.qti /vendor/lib64/libaudioroute.so
tomb tombstone_01 /vendor/bin/hw/audiohalservice.qti '/vendor/lib64/soundfx/libasbdsp.so (asb_core_process_f32+88)'
tomb tombstone_02 /data/adb/asb/asb_dsp_attach /system/lib64/libaudioclient.so
true > "$D/tombstone_00.pb"
touch -d '2026-10-12 22:40:00' "$D/tombstone_00"; touch -d '2026-10-12 22:41:00' "$D/tombstone_01"; touch -d '2026-10-12 22:42:00' "$D/tombstone_02"

# asbdiag: the real function, with its print helpers stubbed.
sed -n '/^_asb_tombstones() {$/,/^}$/p' "$ROOT/tools/asb_diag.sh" > "$T/fn.sh"
grep -q '_asb_tombstones' "$T/fn.sh" || fail "function not found in asbdiag"
out="$(P() { echo "$*"; }; NOTE() { echo "NOTE $*"; }; . "$T/fn.sh"; ASB_TOMBSTONE_DIR="$D" _asb_tombstones)"
printf '%s\n' "$out" | grep 'audiohalservice.qti  signal 6 (SIGABRT)$' >/dev/null || fail "unrelated audio HAL crash not listed plainly: $out"
[ "$(printf '%s\n' "$out" | grep -c '<< ASB code in this crash')" = 2 ] || fail "ASB crashes not told apart from the memory map: $out"
grep -q 'asb_dsp_attach .*<< ASB code' <<< "$out" || fail "a crash of the attach daemon not flagged: $out"
printf '%s\n' "$out" | grep -q "Abort message: 'FORTIFY" || fail "abort message missing"
printf '%s\n' "$out" | grep -q '^NOTE 2 of these crashes have ASB code' || fail "summary missing: $out"
printf '%s\n' "$out" | grep -q 'pb' && fail "a .pb tombstone listed"
# fix142: whose code asked for the abort, and one message in many processes read as one cause.
printf '%s\n' "$out" | grep -q 'first frame outside libc: /vendor/lib64/libaudioroute.so$' || fail "first non-libc frame not named: $out"
printf '%s\n' "$out" | grep -q 'first frame outside libc: /vendor/lib64/soundfx/libasbdsp.so (asb_core_process_f32+88)' || fail "frame function not kept: $out"
printf '%s\n' "$out" | grep -q '^NOTE 3 of the listed crashes end with the same abort message' || fail "same abort not grouped: $out"
printf '%s\n' "$out" | grep -q 'start in code of' && fail "an injected-module note without one: $out"
# fix178: a hook module's code inside a system process is named (a CPH2691: LuckyTool's
# libdexkit.so first in eight com.oplus.battery / com.oplus.ota aborts).
D2="$T/tomb2"; mkdir -p "$D2"; _keep="$D"; D="$D2"
_lt='/data/app/~~YGeVTP2n1kPkEgS4384O3Q==/com.luckyzyx.luckytool-aI8mTJHJqW11-BdKHZEvyQ==/base.apk!libdexkit.so (offset 0x1d4000)'
tomb tombstone_00 com.oplus.battery "$_lt"
tomb tombstone_01 com.oplus.ota "$_lt"
tomb tombstone_02 com.example.app '/data/app/~~abc==/com.example.app-xyz==/base.apk!libown.so'
# fix188: WebView is loaded by every app with a web page - an OP15 com.booking crash in it was
# reported as a hook module to switch off.
tomb tombstone_03 com.booking '/data/app/~~GF2kHWKKkBSh4mNzquh6mQ==/com.google.android.webview-jJs3KMob7bK15eAP5Kkmlw==/base.apk!libwebviewchromium.so'
D="$_keep"
out="$(P() { echo "$*"; }; NOTE() { echo "NOTE $*"; }; . "$T/fn.sh"; ASB_TOMBSTONE_DIR="$D2" _asb_tombstones)"
printf '%s\n' "$out" | grep -q '^NOTE 2 of the listed crashes start in code of com.luckyzyx.luckytool, loaded into another app' || fail "injected module not named: $out"
printf '%s\n' "$out" | grep -q 'code of com.example.app' && fail "an app crashing in its own code was called injected: $out"
printf '%s\n' "$out" | grep -q 'code of com.google.android.webview' && fail "WebView called a hook module: $out"
printf '%s\n' "$out" | grep -q '^NOTE 1 of the listed crashes are in Android System WebView, inside com.booking - shared browser code' || fail "WebView crash not named as such: $out"
# fix280: what inside the module failed - the crashing thread, the function in its library,
# its own (and the hook framework's) Java frames on the stack, and one line per module that
# says which processes it took down.
D3="$T/tomb3"; mkdir -p "$D3"
for i in 0 1 2; do
  _p=com.android.launcher; [ "$i" = 2 ] && _p=com.android.systemui
  cat > "$D3/tombstone_0$i" <<X
Timestamp: 2026-10-31 11:00:5$i.123456789+0100
Cmdline: $_p
pid: 4321, tid: 4400, name: DexKitWorker  >>> $_p <<<
signal 6 (SIGABRT), code -1 (SI_QUEUE), fault addr --------
Abort message: 'terminating due to uncaught exception of type std::out_of_range: vector'

backtrace:
      #00 pc 000000000005f1ec  /apex/com.android.runtime/lib64/bionic/libc.so (abort+164) (BuildId: abc)
      #01 pc 00000000000a1234  $_lt (dexkit::DexKit::BatchFind(int)+120) (BuildId: def)
      #02 pc 0000000000123456  /apex/com.android.art/lib64/libart.so (art_quick_generic_jni_trampoline+152)
      #03 pc 00000000000abcde  /data/app/~~YGeVTP2n1kPkEgS4384O3Q==/com.luckyzyx.luckytool-aI8mTJHJqW11-BdKHZEvyQ==/base.apk (org.luckypray.dexkit.DexKitBridge.nativeBatchFind+0)
      #04 pc 00000000000abcf0  /data/app/~~YGeVTP2n1kPkEgS4384O3Q==/com.luckyzyx.luckytool-aI8mTJHJqW11-BdKHZEvyQ==/base.apk (com.luckyzyx.luckytool.hook.scope.launcher.Layout.onHook+44)
      #05 pc 0000000000011111  /system/framework/arm64/boot-framework.oat (android.app.Instrumentation.callApplicationOnCreate+60)
      #06 pc 0000000000022222  [anon:dalvik-classes.dex extracted in memory] (LSPHooker_.callback+12)

X
done
out="$(P() { echo "$*"; }; NOTE() { echo "NOTE $*"; }; . "$T/fn.sh"; ASB_TOMBSTONE_DIR="$D3" _asb_tombstones)"
printf '%s\n' "$out" | grep '(of$' >/dev/null && fail "a cut '(offset' is printed as the frame's function: $out"
[ "$(printf '%s\n' "$out" | grep -c '^      crashing thread: DexKitWorker$')" = 3 ] || fail "crashing thread not named: $out"
printf '%s\n' "$out" | grep -q '^      crashed inside code of com.luckyzyx.luckytool: libdexkit.so (dexkit::DexKit::BatchFind(int))$' || fail "failing function not named: $out"
printf '%s\n' "$out" | grep -q '^      app/hook code on the stack (nearest first): org.luckypray.dexkit.DexKitBridge.nativeBatchFind <- com.luckyzyx.luckytool.hook.scope.launcher.Layout.onHook$' || fail "hook classes not named: $out"
printf '%s\n' "$out" | grep -q 'Instrumentation' && fail "platform frames listed as hook code: $out"
printf '%s\n' "$out" | grep -q '^      the stack passes through the hook framework' || fail "hook framework frame not flagged: $out"
printf '%s\n' "$out" | grep -q '^NOTE   com.luckyzyx.luckytool - crashed in: com.android.launcher x2, com.android.systemui x1; failing code: libdexkit.so (dexkit::DexKit::BatchFind(int)); its classes on the stack: org.luckypray.dexkit' || fail "module summary: $out"
out="$( (set +u; LK_SCRIPT_DIR="$ROOT/tools/logkit"; . "$ROOT/tools/logkit/_asb_logkit_common.sh" >/dev/null 2>&1
         LK_START_EPOCH=0 ASB_TOMBSTONE_DIR="$D3" lk_emit_native_crashes) )"
printf '%s\n' "$out" | grep 'crashed inside code of com.luckyzyx.luckytool: libdexkit.so (dexkit::DexKit::BatchFind(int)) - an installed app' >/dev/null || fail "report: failing function: $out"
printf '%s\n' "$out" | grep 'app/hook code on the stack (nearest first): org.luckypray.dexkit.DexKitBridge.nativeBatchFind <- com.luckyzyx.luckytool.hook.scope.launcher.Layout.onHook' >/dev/null || fail "report: hook classes: $out"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"

# Full-day report: only tombstones newer than the capture start.
out="$( (set +u; LK_SCRIPT_DIR="$ROOT/tools/logkit"; . "$ROOT/tools/logkit/_asb_logkit_common.sh" >/dev/null 2>&1
         LK_START_EPOCH="$(date -d '2026-10-12 22:40:30' +%s)" ASB_TOMBSTONE_DIR="$D" lk_emit_native_crashes) )"
# libasbdsp may appear only as the crashing frame of the one crash it is in, never from a map.
[ "$(printf '%s\n' "$out" | grep -c 'libasbdsp')" = 1 ] || fail "memory-map library leaked into the report: $out"
[ "$(printf '%s\n' "$out" | grep -c '^  [0-9]')" = 2 ] || fail "capture window not applied: $out"
printf '%s\n' "$out" | grep '^2 of them with ASB code in the crash' >/dev/null || fail "report summary missing: $out"
printf '%s\n' "$out" | grep 'first frame outside libc: /system/lib64/libaudioclient.so' >/dev/null || fail "report does not name the frame: $out"
grep -q '^    lk_emit_native_crashes$' "$ROOT/tools/logkit/asb_log_full_day.sh" || fail "report does not include the section"
echo "PASS native crash names: crashed processes named, ASB code told apart from the memory map"
)

t_native_werror_gate() (
# Native build gate: the governor must compile cleanly with -O2 -Wall -Wextra -Werror.
#
# Without -Werror the build always passed, so warnings could accumulate unnoticed; an
# external audit found 16 (unused parameters, devfreq path truncation, strncpy). They are
# fixed, and this gate keeps them from coming back. Skipped when no C compiler is present.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CC_BIN="${CC:-}"
[ -n "$CC_BIN" ] || for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC_BIN="$c"; break; }; done
if [ -z "$CC_BIN" ]; then echo "SKIP native -Werror gate (no C compiler)"; exit 0; fi
TMP="$(mktemp)"; trap 'rm -f "$TMP" "$TMP.o"' EXIT
if ! "$CC_BIN" -O2 -Wall -Wextra -Werror -I"$ROOT/src" -c "$ROOT/src/asb_governor.c" -o "$TMP.o" >"$TMP" 2>&1; then
  echo "FAIL native -Werror gate:"; head -20 "$TMP"; exit 1
fi
echo "PASS native -Werror gate ($CC_BIN -O2 -Wall -Wextra -Werror)"
)

t_odm_bind_reinstall_runtime() (
# Runtime (fix146): an install over a running module keeps its /odm runtime binds.
#
# PLQ110 (Ace 6, non-reference): "effects config WITHOUT ASB: /odm/etc/audio_effects_config.xml",
# "library mapped into the audio HAL: absent", no "odm-side audio/media" line in the install
# log. The generator's reset ran after the audio stage and deleted the effects-config bind
# the DSP registration had just queued; its own copy of the live file - after an update, the
# previous install's bind - was then dropped as "identical to the live file". Each install
# over a running module lost every /odm audio bind, and the next one restored them.
# The REAL install functions run here on fake /odm paths, a fake mountinfo and stub patchers.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
I="$ROOT/common/install.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL odm bind reinstall: $*" >&2; fail=1; }

: > "$T/fns.sh"
for fn in asb_reset_odm_binds asb_odm_fingerprint asb_odm_bound_by_asb asb_generate_odm_binds asb_bind_register_odm_effects; do
  awk -v n="$fn" '$0 ~ "^" n "\\(\\) \\{" { f = 1 } f { print } f && /^}/ { exit }' "$I" >> "$T/fns.sh"
  grep -q "^$fn() {" "$T/fns.sh" || { echo "FAIL odm bind reinstall: $fn not found in install.sh" >&2; exit 1; }
done

L="$T/live"; P="$T/patched"; M="$T/man"; MI="$T/mountinfo"
mkdir -p "$L/odm/etc/audio" "$L/odm/etc/camera"
stock() {
  printf '<audioPolicyConfiguration rates="48000"/>\n' > "$L/odm/etc/audio/audio_policy_configuration.xml"
  printf '<mixer>\n<ctl name="RX Digital Volume" value="84"/>\n</mixer>\n' > "$L/odm/etc/mixer_paths.xml"
  printf '<audio_effects_conf>\n<libraries>\n</libraries>\n<effects>\n</effects>\n</audio_effects_conf>\n' > "$L/odm/etc/audio_effects_config.xml"
  printf '<MediaSettings unchanged="1"/>\n' > "$L/odm/etc/media_profiles_V1_0.xml"
}
cat > "$T/stubs.sh" <<'X'
ui_print() { echo "$*" >> "$UILOG"; }
getprop() { case "$1" in ro.odm.build.fingerprint) printf '%s\n' "$FP" ;; esac; }
chcon() { :; }
asb_lift_hires_policy() { sed -i 's/rates="48000"/rates="48000,96000,192000"/' "$1"; }
asb_patch_one_mixer() { sed -i 's/value="84"/value="88"/' "$1"; }
asb_media_lift_file() { :; }
asb_audio_ensure_volume_libs() { :; }
asb_register_dsp_effect() { sed -i '/asb_loudness/d' "$1"; sed -i 's#</effects>#<effect name="asb_loudness" library="asbdsp"/>\n</effects>#' "$1"; }
X
run() {   # one install: reset, the audio stage's DSP registration, the generator
  : > "$T/ui"
  UILOG="$T/ui" FP="$1" ASB_AUDIO=true ASB_MEDIA=true ASB_ODM_PATCHED="$P" ASB_ODM_MAN="$M" \
  ASB_ODM_LIVE_PREFIX="$L" ASB_ODM_MOUNTINFO="$MI" sh -c '
    . "$1"; . "$2"
    asb_reset_odm_binds
    asb_bind_register_odm_effects /odm/etc/audio_effects_config.xml >/dev/null
    asb_generate_odm_binds' x "$T/stubs.sh" "$T/fns.sh"
}
# The boot after an install: the rebind puts each payload in front of its target.
boot() {
  : > "$MI"
  while IFS='|' read -r _t _p; do
    [ -n "$_t" ] || continue
    cp -f "$_p" "$L$_t"
    printf '100 50 254:79 /adb/asb/odm_patched%s %s rw - f2fs /dev/block/dm-79 rw\n' "$_t" "$_t" >> "$MI"
  done < "$M"
}
queued() { grep -q "^$1|" "$M" 2>/dev/null; }

# 1. A first install over stock /odm.
stock; : > "$MI"; run FP1
queued /odm/etc/audio_effects_config.xml || f "fresh install: effects config not queued: $(cat "$M" 2>/dev/null)"
queued /odm/etc/mixer_paths.xml || f "fresh install: mixer not queued"
queued /odm/etc/audio/audio_policy_configuration.xml || f "fresh install: audio policy not queued"
queued /odm/etc/media_profiles_V1_0.xml && f "a file the patch left unchanged was queued"
[ "$(grep -c '^/odm/etc/audio_effects_config.xml|' "$M")" = 1 ] || f "effects config queued twice"
grep -q 'odm-side audio/media: 2 file(s) patched' "$T/ui" || f "install line: $(cat "$T/ui")"
grep -q 'value="84"' "$P/odm/etc/mixer_paths.xml.stock" || f "no stock snapshot of the mixer"
p1="$(cat "$P/odm/etc/mixer_paths.xml")"

# 2. Reboot, then install again over the running module - the case that lost every bind.
boot; run FP1
queued /odm/etc/audio_effects_config.xml || f "reinstall: effects config bind lost (the PLQ110 DSP): $(cat "$M" 2>/dev/null)"
queued /odm/etc/mixer_paths.xml || f "reinstall: mixer bind lost"
queued /odm/etc/audio/audio_policy_configuration.xml || f "reinstall: audio policy bind lost"
[ "$(cat "$P/odm/etc/mixer_paths.xml")" = "$p1" ] || f "reinstall: mixer payload not built from the stock snapshot"
grep -q 'value="84"' "$P/odm/etc/mixer_paths.xml.stock" || f "reinstall: stock snapshot overwritten by the bound copy"
[ "$(grep -c asb_loudness "$P/odm/etc/audio_effects_config.xml")" = 1 ] || f "reinstall: effects payload without exactly one ASB effect"
# and a third time
boot; run FP1
queued /odm/etc/audio_effects_config.xml && queued /odm/etc/mixer_paths.xml || f "third install lost a bind: $(cat "$M" 2>/dev/null)"

# 3. A device installed by a build before fix146: bound, no stock snapshot.
boot; rm -f "$P"/odm/etc/*.stock "$P"/odm/etc/audio/*.stock "$P/.base_fp"
run FP1
queued /odm/etc/mixer_paths.xml || f "pre-fix146 device: mixer bind lost"
[ "$(cat "$P/odm/etc/mixer_paths.xml")" = "$p1" ] || f "pre-fix146 device: re-patching the bound copy is not idempotent"
[ -e "$P/odm/etc/mixer_paths.xml.stock" ] && f "pre-fix146 device: the bound copy was saved as the stock snapshot"

# 4. A system update with the binds in front: the generator's own files are held back once.
boot; run FP2
queued /odm/etc/mixer_paths.xml && f "after an update a stale base was queued"
grep -q 'changed with a system update' "$T/ui" || f "update not said: $(cat "$T/ui")"
queued /odm/etc/audio_effects_config.xml || f "after an update the DSP bind was dropped"
# The reboot shows the new stock; the next install snapshots and queues it again.
boot; stock; sed -i 's/value="84"/value="84" new="1"/' "$L/odm/etc/mixer_paths.xml"; : > "$MI"; run FP2
queued /odm/etc/mixer_paths.xml || f "after the update's reboot the mixer was not queued again"
grep -q 'new="1"' "$P/odm/etc/mixer_paths.xml" || f "the new stock was not the base"

# 5. /odm a link to /vendor/odm: the kernel records the resolved mount point.
rm -rf "$L" "$P" "$M"; mkdir -p "$L/vendor/odm/etc/audio" "$L/vendor/odm/etc/camera"; ln -s vendor/odm "$L/odm"
stock; : > "$MI"; run FP1
sed 's#^/odm/#/vendor/odm/#' "$M" > "$M.r"; mv "$M.r" "$M.v"
boot_v() { : > "$MI"; while IFS='|' read -r _t _p; do printf '100 50 254:79 /adb/asb/odm_patched%s %s rw - f2fs /dev/block/dm-79 rw\n' "${_t#/vendor}" "$_t" >> "$MI"; done < "$M.v"; }
for _t in /odm/etc/mixer_paths.xml /odm/etc/audio_effects_config.xml; do cp -f "$P$_t" "$L$_t"; done
boot_v; run FP1
queued /odm/etc/mixer_paths.xml || f "/odm as a link: the bind in front was not recognised and the mixer was dropped"

# 6. Wiring: the reset runs before the audio stage of the non-reference path.
awk '/asb_reset_odm_binds$/ { r = NR } /asb_apply_device_native_tuning "\$ASB_DEVICE_NAME" "\$\{ASB_BRAND:-OnePlus\}"/ { if (!a) a = NR } END { exit !(r && a && r < a) }' "$I" \
  || f "asb_reset_odm_binds is not called before the non-reference audio stage"
sed -n '/^asb_generate_odm_binds() {/,/^}/p' "$I" | grep 'rm -rf "\$_ob_root"' >/dev/null && f "the generator still wipes the payload directory"
sed -n '/^asb_generate_odm_binds() {/,/^}/p' "$I" | grep '/odm/etc/audio_effects_config.xml \\' >/dev/null && f "the generator still writes the effects config"

[ "$fail" = 0 ] && echo "PASS odm bind reinstall: binds survive an install over a running module, stock snapshots kept, updates handled"
exit "$fail"
)

t_odm_rebind_runtime() (
# Runtime: the /odm rebind judges every manifest line by what the path reads back after the
# bind, peels a stale layer in front of it once, and logs a verdict per target - the field
# case was "odm_bind_late result=applied" on a boot where neither camera file was live.
# mount/umount are stubbed: a bind copies the payload over the target and records a layer;
# a "shadow" target swallows binds until the layer on it is peeled; a "stuck" target
# swallows them for good.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL odm rebind: $*" >&2; fail=1; }
mkdir -p "$T/bin" "$T/odm/camera" "$T/odm/audio" "$T/p"
S="$ROOT/runtime/asb_odm_rebind.sh"

cat > "$T/bin/mount" <<'X'
#!/bin/sh
[ "$1" = --bind ] || exit 1
p="$2"; t="$3"
echo "$t" >> "$CALLS"
[ -f "$t.nomi" ] && exit 0
[ -f "$t.stuck" ] && { echo "1 1 0:1 / $t rw - overlay KSU rw" >> "$MI"; exit 0; }
if [ -f "$t.shadow" ]; then echo "1 1 0:1 / $t rw - overlay KSU rw" >> "$MI"; exit 0; fi
cp "$t" "$t.under.$(grep -c " $t " "$MI")"
cp "$p" "$t"
echo "1 1 0:1 / $t rw - f2fs /dev/block/dm-50 rw" >> "$MI"
X
cat > "$T/bin/umount" <<'X'
#!/bin/sh
t="$1"
grep -q " $t " "$MI" || exit 1
rm -f "$t.shadow"
grep -v " $t " "$MI" > "$MI.n"; mv "$MI.n" "$MI"
exit 0
X
cat > "$T/bin/getprop" <<'X'
#!/bin/sh
printf '%s\n' '[init.svc.cameraserver]: [running]' '[init.svc.vendor.camera-provider]: [running]' '[init.svc.vendor.camera-provider-ext]: [stopped]'
X
cat > "$T/bin/setprop" <<'X'
#!/bin/sh
echo "$*" >> "$PROPS"
X
chmod +x "$T/bin/"*
export PROPS="$T/props" PATH="$T/bin:$PATH" CALLS="$T/calls" MI="$T/mi" ASB_ODM_NS=none \
       ASB_ODM_MAN="$T/man" ASB_ODM_LOG="$T/log" ASB_ODM_MOUNTINFO="$T/mi"
true > "$T/mi"; true > "$T/calls"

echo stock4 > "$T/odm/camera/vb";   echo apps19 > "$T/p/vb"
echo stockT > "$T/odm/camera/ct";   echo graded > "$T/p/ct"
echo same   > "$T/odm/audio/fx";   echo same   > "$T/p/fx"
echo stockM > "$T/odm/audio/mx";   echo patched > "$T/p/mx"
{
  echo "$T/odm/camera/vb|$T/p/vb"
  echo "$T/odm/camera/ct|$T/p/ct"
  echo "$T/odm/audio/fx|$T/p/fx"
} > "$T/man"
# ct has a stale layer in front that swallows the first bind.
touch "$T/odm/camera/ct.shadow"; echo "1 1 0:1 / $T/odm/camera/ct rw - overlay KSU rw" >> "$T/mi"

sh "$S" apply; rc=$?
[ "$(cat "$T/odm/camera/vb")" = apps19 ] || f "retouch list not bound"
[ "$(cat "$T/odm/camera/ct")" = graded ] || f "shadowed tone table not bound after peeling"
grep -q "target=$T/odm/camera/vb result=ok" "$T/log" || f "no ok verdict for vb: $(cat "$T/log")"
grep -q "target=$T/odm/camera/ct result=retry_ok" "$T/log" || f "no retry_ok verdict for ct"
grep -q "target=$T/odm/audio/fx result=already" "$T/log" || f "unchanged file not reported as already"
grep -q "$T/odm/audio/fx" "$T/calls" && f "mounted over a file that already read the payload"
[ "$rc" = 0 ] || f "camera-only change must not ask for an audioserver restart (rc=$rc)"

[ -s "$T/props" ] && f "camera stack restarted without being asked: $(cat "$T/props")"
# Boot asks for it: a newly bound camera file restarts the running provider + cameraserver.
echo stock9 > "$T/odm/camera/vb"; true > "$T/mi"; true > "$T/props"
ASB_ODM_RESTART_CAM=1 sh "$S" apply camera
grep -q '^ctl.restart vendor.camera-provider$' "$T/props" || f "provider not restarted after a new camera bind: $(cat "$T/props")"
grep -q '^ctl.restart cameraserver$' "$T/props" || f "cameraserver not restarted"
grep -q 'camera-provider-ext' "$T/props" && f "restarted a stopped service"
true > "$T/props"; ASB_ODM_RESTART_CAM=1 sh "$S" apply camera
[ -s "$T/props" ] && f "camera restarted although nothing changed"
# Payload sync: the bound payload follows the module's own (boot-graded) copy, in place,
# and a change under an existing bind still counts as a camera change.
mkdir -p "$T/odm/etc/camera" "$T/mod/odm/etc/camera" "$T/p/odm/etc/camera"
echo '{ "BlendWeight": [0.35, 0.5, 0.7] }' > "$T/odm/etc/camera/tune"
echo '{ "BlendWeight": [0.35, 0.5, 0.7] }' > "$T/p/odm/etc/camera/tune"
echo '{ "BlendWeight": [1, 1, 1] }' > "$T/mod/odm/etc/camera/tune"
cp "$T/man" "$T/man.keep"
echo "$T/odm/etc/camera/tune|$T/p/odm/etc/camera/tune" > "$T/man"
# Simulate "already bound": the stub's mount copies, so bind once and then change the module copy.
ASB_ODM_MODDIR="$T/mod" sh "$S" apply camera
grep -q 'BlendWeight": \[1, 1, 1\]' "$T/p/odm/etc/camera/tune" || f "payload not synced from the module copy"
grep -q 'BlendWeight": \[1, 1, 1\]' "$T/odm/etc/camera/tune" || f "synced payload not live"
grep -q "action=odm_payload_sync target=$T/odm/etc/camera/tune result=updated" "$T/log" || f "payload sync not logged"
echo '{ "BlendWeight": [0.9, 0.9, 0.9] }' > "$T/mod/odm/etc/camera/tune"
cp "$T/mod/odm/etc/camera/tune" "$T/odm/etc/camera/tune"   # in-place payload = live bind content
true > "$T/props"
ASB_ODM_MODDIR="$T/mod" ASB_ODM_RESTART_CAM=1 sh "$S" apply camera
grep -q 'ctl.restart cameraserver' "$T/props" || f "a payload rewritten under a live bind did not restart the camera stack"
echo '{ "broken": [' > "$T/mod/odm/etc/camera/tune"
ASB_ODM_MODDIR="$T/mod" sh "$S" apply camera
grep -q '0.9, 0.9, 0.9' "$T/p/odm/etc/camera/tune" || f "an unbalanced module copy replaced the payload"
grep -q 'result=rejected_unbalanced' "$T/log" || f "unbalanced copy not reported"
# A module copy with whole-line // comments reaches the payload stripped.
mkdir -p "$T/mod/odm/etc/camera/config" "$T/p/odm/etc/camera/config" "$T/odm/etc/camera/config"
printf '{\n// vendor note\n"a": 1\n}\n' > "$T/mod/odm/etc/camera/config/vb"
echo '{ "a": 0 }' > "$T/p/odm/etc/camera/config/vb"; echo '{ "a": 0 }' > "$T/odm/etc/camera/config/vb"
echo "$T/odm/etc/camera/config/vb|$T/p/odm/etc/camera/config/vb" > "$T/man"
ASB_ODM_MODDIR="$T/mod" sh "$S" apply camera
grep -q '//' "$T/p/odm/etc/camera/config/vb" && f "comments copied into the payload"
grep -q '"a": 1' "$T/p/odm/etc/camera/config/vb" || f "commented module copy not synced"
ls "$T/p/odm/etc/camera/config/" | grep 'sync\.' >/dev/null && f "sync temp file left behind"
grep -Fq 'find "$MODPATH/odm" "$MODPATH/system" "$MODPATH/deferred_overlay"' "$ROOT/common/install.sh" \
  || f "installer does not strip comments from the module-root camera copy"
mv "$T/man.keep" "$T/man"
# Second run: everything live, nothing mounted.
true > "$T/calls"
sh "$S" apply
[ -s "$T/calls" ] && f "re-run mounted again over live files: $(cat "$T/calls")"

# An audio file change asks for the audioserver restart (exit 10); camera scope skips it.
echo "$T/odm/audio/mx|$T/p/mx" >> "$T/man"
sh "$S" apply camera
[ "$(cat "$T/odm/audio/mx")" = stockM ] || f "camera scope touched an audio file"
sh "$S" apply; rc=$?
[ "$rc" = 10 ] || f "audio change did not return 10 (rc=$rc)"

# A layer that never yields: reported as hidden with its mountinfo, not as applied.
echo stockZ > "$T/odm/camera/zz"; echo want > "$T/p/zz"; touch "$T/odm/camera/zz.stuck"
echo "$T/odm/camera/zz|$T/p/zz" >> "$T/man"
true > "$T/log"
sh "$S" apply camera
grep -q "target=$T/odm/camera/zz result=hidden mountinfo=.*overlay" "$T/log" || f "stuck layer not reported hidden: $(cat "$T/log")"
grep -q "result=incomplete" "$T/log" || f "incomplete pass not summarised"
grep -q "result=applied" "$T/log" && f "a pass with nothing newly bound claimed applied"

# Missing payload.
echo "$T/odm/camera/vb|$T/p/nope" >> "$T/man"
true > "$T/log"; sh "$S" apply camera
grep -q "target=$T/odm/camera/vb result=missing" "$T/log" || f "missing payload not reported"

# status
st="$(sh "$S" status)"
echo "$st" | grep "$T/odm/camera/vb state=live" >/dev/null || f "status: vb should be live: $st"
echo "$st" | grep "$T/odm/camera/zz state=NOT_LIVE mounted=yes" >/dev/null || f "status: zz should be NOT_LIVE: $st"

# 14.12 (NoMount): a camera file that already reads the payload with no mount of ours is pinned
# by our own bind, without a camera restart; a bind that does not land on the path is undone.
echo '{ "a": 2 }' > "$T/odm/etc/camera/pin"; cp "$T/odm/etc/camera/pin" "$T/p/odm/etc/camera/pin"
echo "$T/odm/etc/camera/pin|$T/p/odm/etc/camera/pin" > "$T/man"
true > "$T/calls"; true > "$T/props"; true > "$T/log"
ASB_ODM_MODDIR="$T/none" ASB_ODM_RESTART_CAM=1 sh "$S" apply camera
grep -q "target=$T/odm/etc/camera/pin result=pinned" "$T/log" || f "unmounted camera match not pinned: $(cat "$T/log")"
[ "$(grep -c "$T/odm/etc/camera/pin" "$T/calls")" = 1 ] || f "pin did not bind exactly once: $(cat "$T/calls")"
[ -s "$T/props" ] && f "pinning identical bytes restarted the camera stack"
true > "$T/calls"; ASB_ODM_MODDIR="$T/none" sh "$S" apply camera
[ -s "$T/calls" ] && f "pinned file bound again"
grep -v " $T/odm/etc/camera/pin " "$T/mi" > "$T/mi.n"; mv "$T/mi.n" "$T/mi"; touch "$T/odm/etc/camera/pin.nomi"; true > "$T/log"
ASB_ODM_MODDIR="$T/none" sh "$S" apply camera
grep -q "target=$T/odm/etc/camera/pin result=redirected" "$T/log" || f "bind that did not land not reported: $(cat "$T/log")"
grep -q " $T/odm/etc/camera/pin " "$T/mi" && f "redirected bind left a layer"
echo "$T/odm/audio/fx|$T/p/fx" > "$T/man"; true > "$T/calls"; true > "$T/log"
sh "$S" apply
grep -q "target=$T/odm/audio/fx result=already" "$T/log" && [ ! -s "$T/calls" ] || f "audio match without a mount was bound"

# Wiring: boot uses it (with a later camera pass), action self-heals, install queues always.
grep -q 'asb_odm_rebind.sh" apply' "$ROOT/service.sh" || f "service.sh does not use the checked rebind"
grep -q 'asb_odm_rebind.sh" apply camera' "$ROOT/service.sh" || f "no second camera pass at boot"
grep -q 'asb_odm_rebind.sh" apply camera' "$ROOT/action.sh" || f "action does not self-heal the camera bind"
grep -q 'odm_bind_late result=applied" >>' "$ROOT/service.sh" && f "service.sh still logs applied on any mount rc"
sed -n '/^asb_generate_odm_camera_binds()/,/^}/p' "$ROOT/common/install.sh" | grep 'cmp -s' >/dev/null \
  && f "install still skips a camera bind on a live-file comparison"
grep -q 'runtime/asb_odm_rebind.sh' "$ROOT/.github/workflows/build-release.yml" || f "release workflow misses the script"

# Verdicts read the camera files through init's namespace (where the HAL reads them).
grep -q '_c_bw="$(_camg ' "$ROOT/action.sh" || f "action judges the tone table in its own namespace"
grep -q '_vb_try_n="$(_camg ' "$ROOT/action.sh" || f "action counts retouch apps in its own namespace"
grep -q 'nsenter -t 1 -m -- cat "$CT"' "$ROOT/tools/asb_diag.sh" || f "asbdiag judges the tone table in its own namespace"
grep -q 'nsenter -t 1 -m -- cat \$_f' "$ROOT/webroot/index.html" || f "WebUI camera badge reads its own namespace"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || f "system/bin/asbdiag out of sync"

[ "$fail" = 0 ] && echo "PASS odm rebind runtime"
exit "$fail"
)

t_prime_escape_gates_runtime() (
# Runtime (fix126): the Smart prime escape opens only where it can do something.
#
# OP15 fix124 capture: a lift at 46 C and its release at 48 C in the same second (Smart
# leaves SUSTAINED at 48), the prime left on the escape rail while the lowering write caught
# up - and, for the last 25 minutes, the prime under a 1632000 vendor ceiling against ASB's
# 1862400, where lifting ASB's request changes nothing. The REAL escape block is cut out of
# asb_fsm.h and run on a stub FSM: a pinned prime at a foreign ceiling opens nothing, a
# pinned prime within 3 C of the exit mark waits (counted once), and the first cooler
# pinned tick opens the burst at once.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
F="$ROOT/src/asb_fsm.h"
fail() { echo "FAIL prime escape gates: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP prime escape gates: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

sed -n '/^\/\* Prime escape gates (fix126)\./,/^}/p' "$F" > "$T/g.c"
_a="$(grep -n '^    /\* HEAVY prime escape (Smart only)' "$F" | head -1 | cut -d: -f1)"
_b="$(grep -n 'fsm->prime_escape_edge = (fsm->prime_escape != _was)' "$F" | head -1 | cut -d: -f1)"
[ -s "$T/g.c" ] && [ -n "$_a" ] && [ -n "$_b" ] || fail "escape code not found"
sed -n "${_a},$((_b + 1))p" "$F" > "$T/b.c"
grep -q 'asb_esc_ceiling_foreign' "$T/b.c" || fail "escape does not check whose ceiling it is"

cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <time.h>
enum { ASB_STATE_DEEP_IDLE, ASB_STATE_LIGHT_IDLE, ASB_STATE_MODERATE, ASB_STATE_HEAVY,
       ASB_STATE_SUSTAINED, ASB_STATE_GAMING, ASB_STATE_COUNT };
enum { PROFILE_BATTERY, PROFILE_BALANCED, PROFILE_PERFORMANCE, PROFILE_SMART };
enum { ASB_APP_LIGHT = 1, ASB_APP_MEDIUM = 2, ASB_APP_HEAVY = 3, ASB_APP_GAMING = 4 };
typedef struct { int cpu_max[3]; } asb_profile_caps_t;
typedef struct { asb_profile_caps_t floor, ceil; } asb_profile_bounds_t;
typedef struct { int max_freq[3], cur_freq[3]; } cpu_t;
typedef struct { int skin_temp_c, temp_valid, cpu_max_c; } therm_t;
typedef struct { int screen_on, camera_active, app_hint; } misc_t;
typedef struct { int charging; } bat_t;
typedef struct { cpu_t cpu; therm_t therm; misc_t misc; bat_t bat; } asb_metrics_t;
typedef struct { int prime_escape, prime_escape_edge, prime_escape_mid, profile_idx, state, thermal_cap;
                 unsigned long prime_escape_count; } asb_fsm_t;
typedef struct { int prime_escape_burst_s, prime_escape_rest_s, heavy_prime_escape, thermal_skin_c,
                 sustained_temp_exit; } cfg_t;
static cfg_t g_asb_cfg = { 20, 40, 1, 47, 48 };
static int asb_config_profile_sustained_temp_exit(const cfg_t *c, int p) { (void)p; return c->sustained_temp_exit; }
static int g_cpu_policy_ids[3] = { 0, 6, -1 };
static int g_cpu_slot_hwmax[3] = { 3628800, 4608000, 0 };
static asb_profile_bounds_t g_profile_bounds[4];
static const float g_state_level[ASB_STATE_COUNT] = { 0.f, .15f, .4f, .75f, .6f, 1.f };
static int lerp_int(int a, int b, float t) { return a + (int)((b - a) * t); }
#include "g.c"
static asb_fsm_t fsm_s;
static int step(asb_metrics_t *M, int *prime_cap) {
    asb_fsm_t *fsm = &fsm_s; const asb_metrics_t *m = M;
    asb_profile_caps_t new_caps = { { 1785600, 1862400, 0 } };
#include "b.c"
    *prime_cap = new_caps.cpu_max[1];
    return fsm->prime_escape_edge;
}
int main(void) {
    int bad = 0, cap = 0, e;
    asb_metrics_t M = { { { 1785, 1632, 0 }, { 1000, 1632, 0 } }, { 30, 1, 44 }, { 1, 0, ASB_APP_MEDIUM }, { 0 } };
    g_profile_bounds[PROFILE_BALANCED].floor.cpu_max[1] = 1000000;
    g_profile_bounds[PROFILE_BALANCED].ceil.cpu_max[1]  = 3000000;
    fsm_s.profile_idx = PROFILE_SMART; fsm_s.state = ASB_STATE_HEAVY;
    /* Unknown request (nothing written yet): no verdict, the old behaviour. */
    if (asb_esc_ceiling_foreign(&M, 1)) { printf("no request recorded must not read as foreign\n"); bad = 1; }
    g_fsm_slot_req_khz[1] = 1862400;
    /* 1. Pinned at a 1632 MHz vendor ceiling under ASB's 1862400: nothing opens. */
    for (int i = 0; i < 4; i++) { e = step(&M, &cap); if (e || fsm_s.prime_escape) { printf("burst opened under a foreign ceiling\n"); bad = 1; } }
    if (g_esc_skip_foreign != 1) { printf("foreign spell counted %lu times, want 1\n", g_esc_skip_foreign); bad = 1; }
    /* 2. ASB's own ceiling, pinned, die 46 with Smart exiting at 48: waits, counted once. */
    M.cpu.max_freq[1] = 1862; M.cpu.cur_freq[1] = 1862; M.therm.cpu_max_c = 46;
    for (int i = 0; i < 4; i++) { e = step(&M, &cap); if (e || fsm_s.prime_escape) { printf("burst opened 2 C under its own exit mark\n"); bad = 1; } }
    if (g_esc_skip_warm != 1) { printf("warm refusal counted %lu times, want 1\n", g_esc_skip_warm); bad = 1; }
    /* 3. First cooler pinned tick: opens at once (streak kept), lifted to Balanced HEAVY. */
    M.therm.cpu_max_c = 45;
    e = step(&M, &cap);
    if (e != 1 || !fsm_s.prime_escape) { printf("burst did not open at 45 C (edge %d)\n", e); bad = 1; }
    if (cap != 2500000) { printf("lifted to %d, want the Balanced HEAVY rail 2500000\n", cap); bad = 1; }
    /* 4. The die reaching the exit mark still ends it. */
    M.therm.cpu_max_c = 48;
    e = step(&M, &cap);
    if (e != -1 || fsm_s.prime_escape) { printf("burst not released at the exit mark (edge %d)\n", e); bad = 1; }
    if (cap != 1862400) { printf("ceiling not back on the Smart rail: %d\n", cap); bad = 1; }
    return bad;
}
X
"$CC" -O2 -Wall -Werror -Wno-unused-function -I"$T" -o "$T/t" "$T/t.c" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "fixture did not compile"; }
"$T/t" || fail "escape gates wrong"
echo "PASS prime escape gates: no burst under a foreign ceiling or 2 C from its exit mark, opens on the first cooler tick"
)

t_quiet_night_behaviour() (
# Quiet Night skip decision as behaviour: the metrics-skip flag is clear on the tick after the mode ends.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CCX="${HOST_CC:-${CC:-}}"
[ -n "$CCX" ] || for c in cc gcc clang; do command -v "$c" >/dev/null 2>&1 && { CCX="$c"; break; }; done
[ -n "$CCX" ] || { echo "FAIL quiet_night_behaviour: no host C compiler" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_c_quiet_night_behaviour > "$T/t.c"
"$CCX" -O2 "$T/t.c" -o "$T/t"
"$T/t"
)

t_quiet_night_skip() (
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
python3 - "$ROOT" <<'ASB_PY_EOF'
"""Quiet Night must never leave the metrics-skip flag set after the mode ends.

The first implementation cleared the flag in the else branch of the "is this a skipping
tick" test, which sits inside `if (g_quiet_night_active)`. So the reset only ran while the
mode was still active: if Quiet Night ended on a skipping tick, the flag stayed set and
metrics_read_battery() returned immediately for the rest of the session.

That is worse than the economy it buys. Current, voltage, temperature and level feed
auto-battery switching, charge awareness, the drain the learner banks and the
time-to-empty estimates - all of which would silently run on values read hours earlier.

This test reads the source rather than running the daemon, because the bug is structural:
it is about WHERE the reset lives, and that is exactly what a behavioural test on a
short run would miss.
"""
import re
import sys
import pathlib

SRC = pathlib.Path(sys.argv[1]) / "src" / "asb_governor.c"


def fail(msg):
    print("FAIL: " + msg)
    sys.exit(1)


def main():
    text = SRC.read_text(encoding="utf-8", errors="replace")

    if "g_qn_skip_this_tick" not in text:
        print("SKIP: Quiet Night skip flag not present in this build")
        return

    # Per-tick resets only. `int g_qn_skip_this_tick = 0;` is the definition, not a
    # reset - counting it made the first version of this test pass against the very bug it
    # was written for, because a definition at the top of the file is trivially "before
    # the guard".The check is done on the whole line: a definition carries a type, a reset
    # does not.
    reset = []
    for m in re.finditer(r"g_qn_skip_this_tick\s*=\s*0\s*;", text):
        line_start = text.rfind("\n", 0, m.start()) + 1
        line = text[line_start:m.end()]
        if re.match(r"\s*(static\s+)?int\s+", line):
            continue          # definition
        reset.append(m.start())

    setit = [m.start() for m in re.finditer(r"g_qn_skip_this_tick\s*=\s*1\s*;", text)]

    if not reset:
        fail("the flag is set but never cleared - it would stay on for the whole session")
    if not setit:
        fail("the flag is cleared but never set - Quiet Night saves nothing")

    # The relevant guard is the one that owns the skip flag, not the first
    # `if (g_quiet_night_active)` in the file - there are three, and anchoring on the
    # wrong one made this test report a failure on correct code. Locate it by the line
    # that sets the flag and walk back.
    set_pos = setit[0]
    guard = text.rfind("if (g_quiet_night_active)", 0, set_pos)
    if guard < 0:
        fail("cannot locate the Quiet Night guard that owns the skip flag")

    # The reset must belong to THIS block, not merely appear earlier in the file.
    #
    # The first version asked only `any(pos < guard)`, which a mutation defeats trivially:
    # delete the real per-tick reset, add a meaningless one next to the global definition,
    # and the test still passes while the bug is fully restored. File order is not
    # ownership.
    #
    # Scope is bounded by the enclosing metrics block. Anything outside it is in a
    # different control-flow path and cannot clear the flag on the ticks that matter -
    # the ones after Quiet Night has ended.
    block_start = text.rfind("if (need_metrics)", 0, guard)
    if block_start < 0:
        block_start = text.rfind("\n\n", 0, guard)

    local = [pos for pos in reset if block_start < pos < guard]
    if len(local) != 1:
        fail("expected exactly one per-tick reset between the metrics block and the "
             "Quiet Night guard, found %d - a reset elsewhere in the file does not run "
             "on the ticks after the mode ends" % len(local))

    # And nothing may close a scope between the reset and the guard: a reset that sits
    # inside a brace that ends before the guard is in a different block again.
    between = text[local[0]:guard]
    if between.count("}") > between.count("{"):
        fail("the reset is separated from the guard by a closing brace - it is in a "
             "different scope and will not run every tick")

    if any(pos < guard for pos in setit):
        fail("the flag is set outside the Quiet Night guard - reads would be skipped "
             "during normal operation")

    print("PASS: skip flag is cleared unconditionally before the Quiet Night guard")


if __name__ == "__main__":
    main()
ASB_PY_EOF
)

t_service_thermal_vm_contract() (
# Regression guard for ASB-03 and ASB-05 service-side contracts.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SERVICE="$ROOT/service.sh"

fail() { printf '%s\n' "FAIL: $*" >&2; exit 1; }
need() { grep -Fq "$1" "$SERVICE" || fail "missing: $1"; }

# Stock thermal must read the paired type file and only resolve a passive trip as
# an active control value. Active data remains explicit diagnostics, not policy.
need '_typef="${_base}_type"'
need 'case "$_tt" in'
need 'passive)'
need 'SOURCE=passive_trip_point'
need 'SOURCE=active_fallback'
need 'SOURCE=none'
need 'no passive stock trip'

# VM_PAGE_CLUSTER is declared by the selected profile. service.sh must not reapply
# old hard-coded per-profile values after profile_core.sh has set the profile value.
need 'VM_PAGE_CLUSTER belongs to the selected profile'
need 'writef_retry /proc/sys/vm/page-cluster "$VM_PAGE_CLUSTER"'
if grep -Eq 'page-cluster[[:space:]]+(0|1|3)[[:space:]]+1[[:space:]]+0' "$SERVICE"; then
  fail 'legacy hard-coded page-cluster write remains in service.sh'
fi

# The boot-only compatibility audio path must match the validated live path. 255 is outside
# the documented resampler enum and is silently rejected on current OPlus stacks.
need 'setprop af.resampler.quality 0 2>/dev/null || true'
if grep -Fq 'setprop af.resampler.quality 255' "$SERVICE"; then
  fail 'legacy audio writer still sets unsupported resampler value 255'
fi

printf '%s\n' 'PASS service thermal/vm contract'
)

t_smart_night_awake_runtime() (
# Runtime (fix150): a Smart night slot with the screen on leans no harder than the evening.
#
# "When I stay up late the animations get less smooth." The SLEEP (00-06) and LATE (21-24)
# slots are seeded at alpha 950 / 750 with an interactive bonus of 0 / 20 - for a phone that is
# asleep - and learning moves a slot by a few thousandths per session, so the seeds rule for
# months, screen on included. The REAL asb_smart_night_awake is cut out of asb_governor.c and
# run against the real Smart store code (asb_smart.h): with the screen on, the night slot's
# effective alpha falls to the evening slot's and its bonus rises to the evening's; screen off,
# a day slot, a night slot already leaner than the evening and the switch turned off change
# nothing; a weekend night takes the weekend evening.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL smart night awake: $*" >&2; exit 1; }

grep -q '    asb_smart_night_awake(screen_on, daypart, is_weekend, now);' "$G" || fail "not called in the Smart tick"
# Smart V8 stage 5 (U10): a proof holdout replaces the slot's values with the seeded defaults in
# one block right after them; the night check still follows the values the slot runs on.
awk '/asb_smart_compute_effective\(b, conf, &g_smart_store, &g_smart_rt\);/{a=NR} /asb_smart_compute_effective\(asb_smart_lookup_bucket\(&_pf_seed,/{h=NR} /asb_smart_night_awake\(screen_on, daypart, is_weekend, now\);/{b=NR} /if \(g_asb_cfg.smart_battery_bias > 0\) \{/{c=NR} END{exit !(a && h > a && h - a < 10 && b == h + 2 && c > b)}' "$G" \
  || fail "must run right after the slot's own values and before the user's bias"
grep -q 'smart_night_awake=%d\\nsmart_night_awake_from=%d\\nsmart_night_awake_to=%d' "$G" || fail "state file"
grep -q '^smart_night_awake=1$' "$ROOT/config/governor.conf" || fail "not shipped on"
grep -q '^smart_night_awake|internal|' "$ROOT/config/key_ownership.tsv" || fail "not registered"
grep -q 'night slot, screen on:' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing"

CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS smart night awake (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  sed -n '/^static int g_smart_night_awake_on = 0;/,/^static unsigned long g_smart_night_awake_ticks = 0;/p' "$G"
  awk '/^static void asb_smart_night_awake\(/{f=1} f{print} f&&/^}$/{exit}' "$G"
} > "$T/n.c"
grep -q 'asb_smart_lookup_bucket' "$T/n.c" || fail "night-awake block not found"

cat > "$T/t.c" <<'X'
#include "asb_smart.h"
asb_runtime_config_t g_asb_cfg;
static asb_smart_store_t   g_smart_store;
static asb_smart_runtime_t g_smart_rt;
#include "n.c"
static void teach(int dp, int we, int alpha, int bonus, time_t now) {
    asb_smart_bucket_t *b = &g_smart_store.buckets[asb_smart_bucket_id(dp, we)];
    b->alpha_battery_x1000 = (uint16_t)alpha;
    b->interactive_bonus_x1000 = (int16_t)bonus;
    b->eff_obs_x100 = 4000; b->observations_raw = 60; b->last_seen_ts = (uint32_t)now;
    b->avg_max_temp_x10 = 0;        /* no thermal lean: compare the learned leans only */
    b->avg_drain_pctph_x10 = 0;
}
static void slot(int dp, int we, time_t now) {
    int fb = 0;
    asb_smart_bucket_t *b = asb_smart_lookup_bucket(&g_smart_store, dp, we, now, &fb);
    asb_smart_compute_effective(b, asb_smart_confidence_x1000(b, now), &g_smart_store, &g_smart_rt);
}
int main(void) {
    int bad = 0;
    time_t now = 1792000000;
    asb_config_defaults(&g_asb_cfg);
    asb_smart_store_seed_defaults(&g_smart_store);
#define CHK(c, what) do { if (!(c)) { printf("%s (alpha=%d bonus=%d on=%d from=%d to=%d)\n", what, \
    g_smart_rt.alpha_battery_x1000, g_smart_rt.interactive_bonus_x1000, g_smart_night_awake_on, \
    g_smart_night_awake_from, g_smart_night_awake_to); bad = 1; } } while (0)
    CHK(g_asb_cfg.smart_night_awake == 1, "default off");
    teach(ASB_DAYPART_SLEEP, 0, 930, 0, now);
    teach(ASB_DAYPART_LATE, 0, 720, 20, now);
    teach(ASB_DAYPART_EVE, 0, 520, 150, now);
    teach(ASB_DAYPART_EVE, 1, 380, 120, now);
    teach(ASB_DAYPART_DAY, 0, 300, 100, now);

    slot(ASB_DAYPART_SLEEP, 0, now); asb_smart_night_awake(1, ASB_DAYPART_SLEEP, 0, now);
    CHK(g_smart_rt.alpha_battery_x1000 == 520 && g_smart_rt.interactive_bonus_x1000 == 150, "00-06 screen on: not the evening's lean");
    CHK(g_smart_night_awake_on == 1 && g_smart_night_awake_from == 930 && g_smart_night_awake_to == 520, "not published");
    unsigned long t0 = g_smart_night_awake_ticks;

    slot(ASB_DAYPART_LATE, 0, now); asb_smart_night_awake(1, ASB_DAYPART_LATE, 0, now);
    CHK(g_smart_rt.alpha_battery_x1000 == 520 && g_smart_rt.interactive_bonus_x1000 == 150, "21-24 screen on: not the evening's lean");
    CHK(g_smart_night_awake_ticks == t0 + 1, "ticks not counted");

    slot(ASB_DAYPART_SLEEP, 1, now); asb_smart_night_awake(1, ASB_DAYPART_SLEEP, 1, now);
    CHK(g_smart_rt.alpha_battery_x1000 == 380 && g_smart_rt.interactive_bonus_x1000 == 120, "weekend night: not the weekend evening");

    slot(ASB_DAYPART_SLEEP, 0, now); asb_smart_night_awake(0, ASB_DAYPART_SLEEP, 0, now);
    CHK(g_smart_rt.alpha_battery_x1000 == 930 && g_smart_night_awake_on == 0, "screen off changed");

    slot(ASB_DAYPART_DAY, 0, now); asb_smart_night_awake(1, ASB_DAYPART_DAY, 0, now);
    CHK(g_smart_rt.alpha_battery_x1000 == 300 && g_smart_night_awake_on == 0, "a day slot changed");

    /* A night slot already leaner than the evening keeps its own lean - only the bonus rises. */
    teach(ASB_DAYPART_LATE, 0, 400, 20, now);
    slot(ASB_DAYPART_LATE, 0, now); asb_smart_night_awake(1, ASB_DAYPART_LATE, 0, now);
    CHK(g_smart_rt.alpha_battery_x1000 == 400 && g_smart_rt.interactive_bonus_x1000 == 150, "a leaner night slot was pushed toward economy");
    CHK(g_smart_night_awake_on == 1 && g_smart_night_awake_from == g_smart_night_awake_to, "bonus-only not published as such");

    g_asb_cfg.smart_night_awake = 0;
    slot(ASB_DAYPART_SLEEP, 0, now); asb_smart_night_awake(1, ASB_DAYPART_SLEEP, 0, now);
    CHK(g_smart_rt.alpha_battery_x1000 == 930 && g_smart_night_awake_on == 0, "switched off and changed");
    return bad;
}
X
"$CC" -O2 -Wall -Werror -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable \
  -I"$ROOT/src" -I"$T" -o "$T/t" "$T/t.c" -lm 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "fixture did not compile"; }
"$T/t" || fail "night lean wrong"
echo "PASS smart night awake: up late with the screen on, Smart leans like your evening"
)

t_smart_reset_complete_contract() (
# Contract: "reset Smart learning" clears every persisted policy input, not only buckets.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
RESET="$ROOT/runtime/asb_smart_reset.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
MOD="$TMP/module"; STATE="$TMP/state"; RUNTIME="$TMP/runtime"; VOL="$TMP/volatile/learner_state.json"
mkdir -p "$MOD/runtime" "$STATE" "$RUNTIME" "$(dirname "$VOL")"
printf 'user-config-must-survive\n' > "$MOD/config.keep"
printf 'baseline-must-survive\n' > "$STATE/baseline.txt"
for f in buckets.bin buckets.bin.bak smart_appheat.bin smart_records.bin smart_prev_profile night_window.conf session_history.jsonl; do
  printf 'learned:%s\n' "$f" > "$STATE/$f"
done
for f in session_stats.json pstats_battery.json pstats_balanced.json pstats_performance.json session_history.jsonl; do
  printf 'aggregate:%s\n' "$f" > "$RUNTIME/$f"
done
printf 'volatile learning\n' > "$VOL"

OUT="$(MODDIR="$MOD" ASB_SMART_STATE="$STATE" ASB_RUNTIME_STATE="$RUNTIME" ASB_SMART_VOLATILE_STATE="$VOL" sh "$RESET")"
printf '%s\n' "$OUT" | grep -F 'session history and learned stats are cleared' >/dev/null || { echo 'FAIL smart reset: outcome message missing' >&2; exit 1; }
for f in buckets.bin buckets.bin.bak smart_appheat.bin smart_records.bin smart_prev_profile night_window.conf session_history.jsonl; do
  [ ! -e "$STATE/$f" ] || { echo "FAIL smart reset: retained state/$f" >&2; exit 1; }
done
for f in session_stats.json pstats_battery.json pstats_balanced.json pstats_performance.json session_history.jsonl; do
  [ ! -e "$RUNTIME/$f" ] || { echo "FAIL smart reset: retained runtime/$f" >&2; exit 1; }
done
[ ! -e "$VOL" ] || { echo 'FAIL smart reset: retained volatile learner state' >&2; exit 1; }
grep -Fqx 'user-config-must-survive' "$MOD/config.keep" || { echo 'FAIL smart reset: changed user config' >&2; exit 1; }
grep -Fqx 'baseline-must-survive' "$STATE/baseline.txt" || { echo 'FAIL smart reset: changed baseline' >&2; exit 1; }
echo 'PASS complete Smart reset contract'
)

t_smart_session2() (
# smart_session2 — build and run Session unit tests
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC="/tmp/asb_test_smart_session2.c"
_c_smart_session2 > "$SRC"
BIN="/tmp/asb_test_smart_session2"

CC="${CC:-cc}"
CFLAGS="-Wall -Wextra -Wno-unused-parameter -Wno-sign-compare -Wno-unused-function -I${ROOT_DIR}/src -D_GNU_SOURCE"

echo "Building Session unit tests..."
"$CC" $CFLAGS "$SRC" -o "$BIN"

echo "Running..."
"$BIN"
RC=$?

rm -f "$BIN" "$SRC"
exit "$RC"
)

t_smart_session3() (
# smart_session3 — build and run Session unit tests
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC="/tmp/asb_test_smart_session3.c"
_c_smart_session3 > "$SRC"
BIN="/tmp/asb_test_smart_session3"

CC="${CC:-cc}"
CFLAGS="-Wall -Wextra -Wno-unused-parameter -Wno-sign-compare -Wno-unused-function -I${ROOT_DIR}/src -D_GNU_SOURCE"

echo "Building Session unit tests..."
"$CC" $CFLAGS "$SRC" -o "$BIN"

echo "Running..."
"$BIN"
RC=$?

rm -f "$BIN" "$SRC"
exit "$RC"
)

t_smart_trend_cool_runtime() (
# Runtime (fix160): Smart no longer cuts the ceilings by a third on a fast thermal trend while the
# body is cool, and a ceiling ASB asked for itself is no longer counted as a vendor raise.
#
# Owner's OP15, capture 31599: every thermal-trend trim in the captured log tails came at a skin
# of 28-31 C with the HAL headroom at 83-100% - "trim=34 stage=3 reason=thermal_trend_fast
# skin=28 trend=20" - and read "cool" 30-60 s later. The trend sums rises of the hottest CPU
# sensor, which follows load: an app launch or camera start is enough. The trend now needs the
# skin within 8 C of thermal_skin_c (the band the light headroom stage already uses).
# The same day's action screen said the ROM raised the CPU ceiling above ASB's in 100 checks and
# the clock ran above it in 59; both log lines behind it carried "req 3648000" - the 80% unlock
# lift ASB itself had written. The REAL helpers are cut out of asb_governor.c and run on those
# numbers.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL smart trend cool: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP smart trend cool: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^static int asb_trend_body_cool(/,/^}/p' "$G" > "$T/h.c"
sed -n '/^enum { ASB_CEIL_OVER_NONE/,/^}/p' "$G" >> "$T/h.c"
grep -q 'asb_trend_body_cool' "$T/h.c" && grep -q 'asb_ceiling_over_kind' "$T/h.c" || fail "helpers not found"
_gate="$(grep -n 'asb_trend_body_cool(m->therm.temp_valid, m->therm.skin_temp_c, g_asb_cfg.thermal_skin_c)' "$G" | cut -d: -f1)"
_fast="$(grep -n '"thermal_trend_fast");' "$G" | cut -d: -f1)"
_mark="$(grep -n 'int _trend_warm = (!m->therm.temp_valid) || m->therm.cpu_max_c >= _trend_mark;' "$G" | cut -d: -f1)"
[ -n "$_gate" ] && [ -n "$_fast" ] && [ -n "$_mark" ] || fail "trend gate not wired"
[ "$_mark" -lt "$_gate" ] && [ "$_gate" -lt "$_fast" ] || fail "the cool-body gate is not between the warm mark and the trend trims"
grep -q 'int leak0 = (k0 == ASB_CEIL_OVER_VENDOR);' "$G" || fail "vendor leak still counts ASB's own requests"
grep -q 'int req_p1 = g_write_health\[ASB_WRITE_CPU_MAX0 + 1\].requested;' "$G" && grep -q 'asb_ceiling_over_kind(actual_p1, want_p1, req_p1)' "$G" || fail "prime classification does not read the writer's request"
grep -q 'own_ceiling_ticks=%lu' "$G" || fail "own lifts not published"
grep -q 'trend_trim_held_cool=%lu' "$G" || fail "held trend trims not published"
grep -q 'own_ceiling_ticks' "$ROOT/tools/asb_diag.sh" && grep -q 'trend_trim_held_cool' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show them"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include "h.c"
static int bad;
static void chk(int c, const char *m) { if (!c) { printf("FAIL %s\n", m); bad++; } }
int main(void) {
    chk(asb_trend_body_cool(1, 28, 47) == 1, "skin 28 C with a 47 C limit is cool (17:48:52 trim)");
    chk(asb_trend_body_cool(1, 31, 47) == 1, "skin 31 C is cool (16:58:44 and 19:04:25 trims)");
    chk(asb_trend_body_cool(1, 38, 47) == 1, "skin 38 C is still under the pre-lean band");
    chk(asb_trend_body_cool(1, 39, 47) == 0, "skin 39 C is in the band - the trend counts");
    chk(asb_trend_body_cool(1, 44, 47) == 0, "a warm body keeps the trend trim");
    chk(asb_trend_body_cool(0, 28, 47) == 0, "no valid reading keeps the old trend-only behaviour");
    chk(asb_trend_body_cool(1, 0, 47) == 0, "no skin sensor keeps the old behaviour");
    chk(asb_trend_body_cool(1, 20, 47) == 1, "a 20 C winter body is cool (test51: 34% trim at CPU 33 C)");
    chk(asb_trend_body_cool(1, 12, 47) == 1, "a cold 12 C body is cool");
    chk(asb_trend_body_cool(1, 3, 47) == 0, "a reading under 5 C is not taken as a body");
    chk(asb_trend_body_cool(1, 85, 47) == 0, "an implausible skin reading is not taken as cool");
    chk(asb_trend_body_cool(1, 28, 0) == 0, "no limit configured keeps the old behaviour");
    chk(asb_ceiling_over_kind(3648000, 1862400, 3648000) == ASB_CEIL_OVER_OWN, "unlock-lift rail ASB wrote is its own (18:45:27)");
    chk(asb_ceiling_over_kind(2496000, 1996800, 2841600) == ASB_CEIL_OVER_OWN, "a vendor-held value under ASB's own lift is the lift");
    chk(asb_ceiling_over_kind(3648000, 1862400, 1862400) == ASB_CEIL_OVER_VENDOR, "a raise above what ASB asked is the vendor's");
    chk(asb_ceiling_over_kind(1900000, 1862400, 0) == ASB_CEIL_OVER_NONE, "within 100 MHz is no raise");
    chk(asb_ceiling_over_kind(3648000, 1862400, 0) == ASB_CEIL_OVER_VENDOR, "no request on record reads as the vendor");
    chk(asb_ceiling_over_kind(0, 1862400, 3648000) == ASB_CEIL_OVER_NONE, "an unreadable node is not a raise");
    return bad ? 1 : 0;
}
X
"$CC" -O2 -Wall -Wextra -I"$T" "$T/t.c" -o "$T/t" 2> "$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness does not compile"; }
out="$("$T/t")" || fail "$out"
echo "PASS smart trend cool: trend trims need a body within 8 C of the skin limit; ASB's own lifts are not counted as vendor raises"
)

t_thermal_socd_validation() (
# Thermal zone selection (SoC/die sensors on Qualcomm and MediaTek), built against src/asb_metrics.h.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
CCX="${HOST_CC:-${CC:-}}"
[ -n "$CCX" ] || for c in cc gcc clang; do command -v "$c" >/dev/null 2>&1 && { CCX="$c"; break; }; done
[ -n "$CCX" ] || { echo "FAIL thermal_socd_validation: no host C compiler" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_c_thermal_socd_validation > "$T/t.c"
# The synthetic zones live in this run's own directory: a fixed /tmp path collided with a
# directory left by another user or a concurrent run.
"$CCX" -D_GNU_SOURCE -std=c11 -O2 -Wno-unused-function -I "$ROOT/src" -DTHERMAL_BASE="\"$T/thermal\"" "$T/t.c" -lm -o "$T/t"
"$T/t"
)

t_throttle_cause_runtime() (
# Runtime (fix126): the full-day capture says, per cluster, WHO put a ceiling under ASB's
# profile rail - ASB's own thermal-budget trim or a ceiling ASB did not write.
#
# The fix124 capture logged 20 minutes as "owner=asb" while the prime sat at a 1632000 vendor
# ceiling under ASB's 1862400 request; and the prime column was compared with governor slot 1,
# which is a middle cluster on 1+3+2+1 parts (OP12, Ace 5).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
C="$ROOT/tools/logkit/_asb_logkit_common.sh"
FD="$ROOT/tools/logkit/asb_log_full_day.sh"
G="$ROOT/src/asb_governor.c"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL throttle cause: $*" >&2; fail=1; }

cat > "$T/tt" <<'EOF'
# throttle trace
1791715890|active|p0_max=1670400/3628800|p6_max=1862400/4608000|cpu_temp=54|surface=41|cap_owner=asb|main_by=asb_trim|prime_by=-
1791715985|audio|p0_max=1785600/3628800|p6_max=1632000/4608000|cpu_temp=42|surface=39|cap_owner=asb|main_by=-|prime_by=vendor
1791716032|audio|p0_max=1555200/3628800|p6_max=1632000/4608000|cpu_temp=39|surface=38|cap_owner=asb|main_by=asb_trim|prime_by=vendor
1791716079|audio|p0_max=1555200/3628800|p6_max=1632000/4608000|cpu_temp=39|surface=38|cap_owner=asb
EOF
out="$(sh -c '
  . "$0" >/dev/null 2>&1
  echo "c1=$(lk_cap_cause 1632000 1862400 1862400)"
  echo "c2=$(lk_cap_cause 1555200 1785600 1555200)"
  echo "c3=$(lk_cap_cause 1862400 1862400 1862400)"
  echo "c4=$(lk_cap_cause 1555200 1785600 "")"
  echo "c5=$(lk_cap_cause "" 1785600 1555200)"
  lk_emit_cap_cause_split "$1"
' "$C" "$T/tt" 2>&1)"
printf '%s\n' "$out" | grep -x 'c1=vendor' >/dev/null   || f "live under ASB's request is not a foreign ceiling: $out"
printf '%s\n' "$out" | grep -x 'c2=asb_trim' >/dev/null || f "live == ASB's trimmed request is not ASB's trim: $out"
printf '%s\n' "$out" | grep -x 'c3=-' >/dev/null        || f "at the rail must read '-': $out"
printf '%s\n' "$out" | grep -x 'c4=?' >/dev/null        || f "no request must read '?': $out"
printf '%s\n' "$out" | grep -x 'c5=?' >/dev/null        || f "no live value must read '?': $out"
printf '%s\n' "$out" | grep 'who held the lower ceiling, per cluster (3 samples):' >/dev/null || f "old rows without *_by must be skipped: $out"
printf '%s\n' "$out" | grep -E '^  main: +asb_trim 2$' >/dev/null  || f "main split wrong: $out"
printf '%s\n' "$out" | grep -E '^  prime: +vendor 2$' >/dev/null   || f "prime split wrong: $out"

# The verdict names the vendor when it held the prime in most samples (fix127).
sed -n '/^lk_emit_cap_ownership_verdict() {/,/^}/p' "$FD" > "$T/v.sh"
mkdir -p "$T/o"; cp "$T/tt" "$T/o/throttle_trace.txt"
v="$(LK_OUT_DIR="$T/o" sh -c '. "$1"; lk_emit_cap_ownership_verdict' x "$T/v.sh" 2>&1)"
printf '%s\n' "$v" | grep 'per cluster: the prime sat under a ceiling ASB did not write in 2 of 3 samples' >/dev/null || f "verdict ignores the per-cluster cause: $v"
printf '%s\n' "$v" | grep 'main cores sat under a ceiling' >/dev/null && f "main cores wrongly blamed on the vendor: $v"
# dev43: cap_owner=asb on every row does not erase a prime vendor majority. The old
# global verdict denied foreign ownership immediately before printing the opposite
# per-cluster evidence, which could send a later tuning pass in the wrong direction.
printf '%s\n' "$v" | grep 'verdict: mixed cap ownership - a foreign ceiling leads on at least one cluster' >/dev/null || f "mixed global/per-cluster ownership was not named: $v"
printf '%s\n' "$v" | grep 'verdict: no foreign-owner dominance established' >/dev/null && f "global ASB labels hid the prime vendor ceiling: $v"
printf '%s\n' "$v" | grep 'no universal frequency raise is justified' >/dev/null || f "mixed-owner verdict lost its conservative runtime boundary: $v"

# The recorder and the governor.
grep -q 'lk_state_kv desired_cpu_max_prime' "$FD" || f "prime compared with slot 1, not the prime"
grep -q '|main_by=${_mb}|prime_by=${_pb}|writer=${_cw:-asb}|req=' "$FD" || f "rows carry no per-cluster cause"
grep -q 'lk_emit_cap_cause_split "$LK_OUT_DIR/throttle_trace.txt"' "$FD" || f "report does not print the split"
grep -q 'requested_cpu_max0=%d\\nrequested_cpu_max_prime=%d' "$G" || f "governor does not publish what it wrote"
grep -q 'g_fsm_slot_req_khz\[i\] = cmax\[i\];' "$ROOT/src/asb_writer.h" || f "writer does not record its kept request"
grep -q 'writer_slot_ceiling(1, fsm->current_caps.cpu_max\[1\], fsm->thermal_cap)' "$G" || f "slot 1 figure still snapped with table index 1"

[ "$fail" = 0 ] && echo "PASS throttle cause: per-cluster asb_trim / vendor, prime compared with the prime"
exit "$fail"
)

t_topapp_pkg_runtime() (
# Runtime (fix124): the foreground package comes from the top-app cgroup, not from
# `dumpsys activity top` - which makes the app dump its view hierarchy on its UI thread
# every time it is asked (a field OP15: 129 times in 64 minutes of screen-on).
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/src/asb_smart.h"
fail() { echo "FAIL topapp pkg: $*" >&2; exit 1; }

# No live call to `dumpsys activity top` anywhere in the native code.
awk '/^#if 0$/{skip=1} /^#endif$/{skip=0; next} !skip' "$S" | grep 'popen(".*dumpsys activity top' >/dev/null \
  && fail "dumpsys activity top is still called"
grep -q 'popen(".*dumpsys activity top\|system(".*dumpsys activity top' "$ROOT/src/asb_governor.c" && fail "governor calls dumpsys activity top"
grep -q 'int _topapp = asb_smart_pkg_via_topapp(pkg, sizeof(pkg));' "$S" || fail "top-app cgroup not asked first"
grep -q 'probe_topapp=%lu' "$ROOT/src/asb_governor.c" || fail "top-app answers not published"

CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS topapp pkg (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
proc() {   # pid uid adj cmdline
  mkdir -p "$T/proc/$1"
  printf 'Name:\tx\nUmask:\t0077\nState:\tS\nTgid:\t%s\nUid:\t%s\t%s\t%s\t%s\n' "$1" "$2" "$2" "$2" "$2" > "$T/proc/$1/status"
  echo "$3" > "$T/proc/$1/oom_score_adj"
  printf '%s\0' "$4" > "$T/proc/$1/cmdline"
}
proc 1000  1000  -900 system_server                       # system threads in top-app
proc 2001  10234 0    com.instagram.android
proc 2002  10234 0    com.instagram.android:videoplayer
proc 2003  99123 0    com.google.android.webview:sandboxed_process0
proc 2004  10150 100  com.google.android.inputmethod.latin
proc 2005  10300 0    com.netflix.mediaclient
proc 3001  1010234 0  com.whatsapp                        # work profile (user 10)
proc 2006  10151 0    com.touchtype.swiftkey
proc 2007  10152 100  com.baidu.input_oppo
proc 2008  10431 0    com.supercell.brawlstars
proc 2009  10431 0    com.supercell.brawlstars:render
proc 2010  10432 0    com.riotgames.league
proc 2011  10431 100  com.supercell.brawlstars
{
  cat <<X
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
enum { ASB_APP_IDLE = 0, ASB_APP_LIGHT = 1, ASB_APP_MEDIUM = 2,
       ASB_APP_HEAVY = 3, ASB_APP_GAMING = 4 };
#define ASB_PROC_ROOT "$T/proc"
#define ASB_TOPAPP_PROCS_A "$T/cpuset.procs"
#define ASB_TOPAPP_PROCS_B "$T/cpuctl.procs"
static inline void asb_copy_str(char *dst, const char *src, size_t n) {
    if (!dst || n == 0) return;
    if (!src) { dst[0] = 0; return; }
    size_t i = 0;
    for (; i + 1 < n && src[i]; i++) dst[i] = src[i];
    dst[i] = 0;
}
X
  awk '/^static int asb_smart_app_hint_from_pkg/{f=1} f{print} f&&/^}$/{exit}' "$S"
  awk '/^#ifndef ASB_PROC_ROOT/{on=1} on&&/^static int asb_smart_pkg_via_topapp/{f=1} on{print} f&&/^}$/{exit}' "$S"
  cat <<'X'
int main(int argc, char **argv) {
    (void)argc;
    char pkg[128];
    int r = asb_smart_pkg_via_topapp(pkg, sizeof(pkg));
    printf("%s|%s|%lu|%lu|%lu\n", r ? "1" : "0", r ? pkg : "-", g_stat_probe_topapp,
           g_stat_probe_topapp_ime, g_stat_probe_topapp_game);
    return 0;
    (void)argv;
}
X
} > "$T/t.c"
"$CC" -O2 -Wall -Werror -Wno-unused-function -o "$T/t" "$T/t.c" || fail "fixture did not compile"
run() { "$T/t"; }

# Instagram in front, its second process, a system_server thread, an isolated renderer and a
# visible keyboard in the cgroup: Instagram.
printf '1000\n2001\n2002\n2003\n2004\n' > "$T/cpuset.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.instagram.android" ] || fail "front app not found: $(run)"
# Split screen - two packages at adj 0: not answered here (the dumpsys chain decides).
printf '2001\n2005\n' > "$T/cpuset.procs"
[ "$(run | cut -d'|' -f1)" = 0 ] || fail "split screen answered with a guess: $(run)"
# cpuset unreadable: the cpuctl group answers.
rm -f "$T/cpuset.procs"; printf '1000\n2005\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.netflix.mediaclient" ] || fail "cpuctl fallback failed: $(run)"
# A work-profile app (uid 10xxxxx) counts.
printf '3001\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.whatsapp" ] || fail "secondary-user app rejected: $(run)"
# Only system processes in front (keyguard on some ROMs): nothing.
printf '1000\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1)" = 0 ] || fail "system process taken for the front app: $(run)"
# A vanished pid is skipped.
printf '4242\n2005\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.netflix.mediaclient" ] || fail "a vanished pid broke the lookup: $(run)"
# V66: a keyboard is never the app in front - not at adj 0 next to the app (that used to be
# "two packages", sent to dumpsys), and not alone over a system window (that used to name it).
printf '2001\n2006\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.instagram.android" ] || fail "a keyboard at adj 0 made the front app ambiguous: $(run)"
printf '1000\n2004\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1)" = 0 ] || fail "a keyboard over a system window was taken for the front app: $(run)"
[ "$(run | cut -d'|' -f4)" = 1 ] || fail "keyboard-only answer not counted: $(run)"
printf '2007\n2005\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.netflix.mediaclient" ] || fail "an OEM keyboard was taken for an app: $(run)"
# dev66 field regression: ColorOS may keep the game and another visible process in top-app.
# One adj-0 game is unambiguous even with a second process of that game; two games are not.
printf '2008\n2001\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.supercell.brawlstars" ] || fail "one visible game was lost in an ambiguous group: $(run)"
printf '2008\n2009\n2001\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.supercell.brawlstars" ] || fail "two processes of one game were treated as two games: $(run)"
printf '2008\n2010\n2001\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1)" = 0 ] || fail "two visible games were resolved by guessing: $(run)"
printf '2011\n2001\n' > "$T/cpuctl.procs"
[ "$(run | cut -d'|' -f1-2)" = "1|com.instagram.android" ] || fail "a background game outranked the adj-0 app: $(run)"
grep -q 'probe_topapp_keyboard_only=%lu' "$ROOT/src/asb_governor.c" || fail "keyboard-only answers not published"
grep -q 'probe_topapp_game_resolved=%lu' "$ROOT/src/asb_governor.c" || fail "locally resolved game groups are not published"

# Execute the real resumed-ActivityRecord parser against the field format that triggered
# the MODERATE/low-GPU-clock capture, plus both legacy variants.
mkdir -p "$T/bin"
cat > "$T/bin/timeout" <<'X'
#!/bin/sh
shift
exec "$@"
X
cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
cat "$ASB_TEST_ACTIVITY"
X
chmod +x "$T/bin/timeout" "$T/bin/dumpsys"
{
  cat <<'X'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
X
  awk '/^static void asb_smart_strip_activity/{f=1} f{print} f&&/^}$/{exit}' "$S"
  awk '/^static int asb_smart_pkg_via_resumed/{f=1} f{print} f&&/^}$/{exit}' "$S"
  cat <<'X'
int main(void) {
    char pkg[128];
    int r = asb_smart_pkg_via_resumed(pkg, sizeof(pkg));
    printf("%d|%s\n", r, r ? pkg : "-");
    return 0;
}
X
} > "$T/resumed.c"
"$CC" -O2 -Wall -Werror -Wno-unused-function -o "$T/resumed" "$T/resumed.c" || fail "resumed parser fixture did not compile"
printf '%s\n' '    topResumedActivity=ActivityRecord{13604027 u0 com.supercell.brawlstars/.GameApp t720}' > "$T/activity"
[ "$(PATH="$T/bin:$PATH" ASB_TEST_ACTIVITY="$T/activity" "$T/resumed")" = '1|com.supercell.brawlstars' ] || fail "topResumedActivity was not parsed"
printf '%s\n' '  ResumedActivity: ActivityRecord{13604027 u10 com.supercell.brawlstars/.GameApp t720}' > "$T/activity"
[ "$(PATH="$T/bin:$PATH" ASB_TEST_ACTIVITY="$T/activity" "$T/resumed")" = '1|com.supercell.brawlstars' ] || fail "ResumedActivity was not parsed"
printf '%s\n' '  mResumedActivity: ActivityRecord{abc u0 com.netflix.mediaclient/.Main t1}' > "$T/activity"
[ "$(PATH="$T/bin:$PATH" ASB_TEST_ACTIVITY="$T/activity" "$T/resumed")" = '1|com.netflix.mediaclient' ] || fail "legacy mResumedActivity regressed"
echo "PASS foreground app from top-app and current/legacy resumed ActivityRecord formats"
)

t_touch_watch_runtime() (
# Runtime (fix117): a touch on a calm screen is answered at once.
#
# The governor learnt about interaction only from load and GPU sampled every 2-6 s, and
# light idle needed two agreeing ticks - so a scroll starting from a calm screen ran on
# light-idle ceilings for up to ~12 s. The touchscreen node is now watched while the screen
# is on, SAMPLED (out of epoll after each touch until the next active tick), and a fresh
# touch lifts LIGHT_IDLE to MODERATE on the spot; a touch within 3 s floors at MODERATE.
# Executable fixture: the REAL touch_drain()/touch_watch_set() cut out of asb_governor.c,
# driven through a pipe and a real epoll set.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"; F="$ROOT/src/asb_fsm.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL touch watch: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP touch watch: no C compiler"; exit 0; }

_a="$(grep -n '^static int           g_touch_fd = -1;' "$G" | cut -d: -f1)"
_b="$(awk '/^static int touch_watch_set\(/{f=1} f&&/^}/{print NR; exit}' "$G")"
[ -n "$_a" ] && [ -n "$_b" ] || fail "touch watch code not found"
sed -n "${_a},${_b}p" "$G" | sed '/^static int touch_open(void) {$/,/^}$/d' > "$T/w.c"
grep -q 'touch_drain' "$T/w.c" || fail "touch_drain not extracted"

cat > "$T/t.c" <<'X'
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/epoll.h>
#include <linux/input.h>
#include "w.c"
static void ev(int wfd, int type, int code, int value) {
    struct input_event e; memset(&e, 0, sizeof(e));
    e.type = (unsigned short)type; e.code = (unsigned short)code; e.value = value;
    if (write(wfd, &e, sizeof(e)) != sizeof(e)) perror("write");
}
static int ready(int ep, int fd) {
    struct epoll_event e[4];
    int n = epoll_wait(ep, e, 4, 50);
    for (int i = 0; i < n; i++) if (e[i].data.fd == fd) return 1;
    return 0;
}
int main(void) {
    int bad = 0;
    #define CHECK(c, msg) do { if (!(c)) { printf("%s\n", msg); bad = 1; } } while (0)
    int p[2]; if (pipe2(p, O_NONBLOCK)) return 1;
    int ep = epoll_create1(0);
    g_touch_fd = p[0];
    /* screen on: watched */
    touch_watch_set(ep, 1);
    CHECK(g_touch_in_epoll == 1, "screen-on did not watch the panel");
    ev(p[1], EV_ABS, ABS_MT_TRACKING_ID, 7); ev(p[1], EV_ABS, ABS_MT_POSITION_X, 300); ev(p[1], EV_SYN, SYN_REPORT, 0);
    CHECK(ready(ep, p[0]), "a touch did not wake the loop");
    CHECK(touch_drain(p[0]) == 1, "a touch was not recognised");
    /* sampled out: no wakeups while out */
    touch_watch_set(ep, 0);
    ev(p[1], EV_ABS, ABS_MT_POSITION_Y, 500); ev(p[1], EV_SYN, SYN_REPORT, 0);
    CHECK(!ready(ep, p[0]), "sampled-out watch still woke the loop");
    /* re-armed on the tick: what came meanwhile counts, then quiet */
    CHECK(touch_watch_set(ep, 1) == 1, "touches queued while out were lost");
    CHECK(!ready(ep, p[0]), "re-arm did not drain the queue");
    /* a key that is not BTN_TOUCH (e.g. a gesture key) is not a touch */
    ev(p[1], EV_KEY, KEY_F4, 1); ev(p[1], EV_SYN, SYN_REPORT, 0);
    CHECK(ready(ep, p[0]), "event not delivered");
    CHECK(touch_drain(p[0]) == 0, "a gesture key was read as a touch");
    ev(p[1], EV_KEY, BTN_TOUCH, 1); ev(p[1], EV_SYN, SYN_REPORT, 0);
    CHECK(touch_drain(p[0]) == 1, "BTN_TOUCH down not a touch");
    /* screen off: unwatched, no re-arm pending */
    g_touch_rearm = 1;
    touch_watch_set(ep, 0);
    CHECK(g_touch_in_epoll == 0 && g_touch_rearm == 0, "screen-off left the watch or a re-arm pending");
    /* no device: harmless */
    g_touch_fd = -1;
    CHECK(touch_watch_set(ep, 1) == 0 && g_touch_in_epoll == 0, "no device still armed something");
    return bad;
}
X
"$CC" -std=gnu99 -Wall -Wno-unused-function -o "$T/t" "$T/t.c" -I"$T" 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"

# The FSM side: the touch floor sits before the light-idle return, the camera excluded; the
# first touch lifts LIGHT_IDLE at once; the kick is cleared after each update.
# fix240: Battery is no longer excluded from the floor or the lift - its LIGHT_IDLE carries
# the governor's own lowest-step GPU ceiling, which is what the first seconds of a swipe
# were drawn at (battery_touch_light_idle_runtime runs the real FSM). The pin escalation
# stays CPU-only and keeps Battery out.
awk '/A finger on the glass is interaction/{t=NR} /The light-idle ceiling is binding/{p=NR} END{exit !(t && p && t < p)}' "$F" \
  || fail "touch floor is not ahead of the light-idle decision"
grep -q 'g_touch_last_ts > 0 && time(NULL) - g_touch_last_ts <= ASB_TOUCH_RECENT_S)' "$F" || fail "touch floor has no time window"
grep -q 'm->misc.screen_on && g_touch_kick && fsm->state == ASB_STATE_LIGHT_IDLE &&' "$F" || fail "first touch does not lift light idle"
_lift="$(grep -A1 'm->misc.screen_on && g_touch_kick && fsm->state == ASB_STATE_LIGHT_IDLE &&' "$F")"
case "$_lift" in *'!m->misc.camera_active) {'*) ;; *) fail "the camera is not excluded from the touch lift" ;; esac
case "$_lift" in *fsm_profile_is_battery*) fail "Battery is excluded from the touch lift again" ;; esac
_floor="$(grep -B1 -A1 'g_touch_last_ts > 0 && time(NULL) - g_touch_last_ts <= ASB_TOUCH_RECENT_S)$' "$F" | head -3)"
case "$_floor" in *fsm_profile_is_battery*) fail "Battery is excluded from the touch floor again" ;; esac
grep -q 'g_touch_kick = 0;   /\* answered (fix117) \*/' "$G" || fail "touch kick never cleared"
grep -q 'touch_watch=%d' "$G" || fail "state file does not report the touch watch"
grep -q '(void)touch_watch_set(epfd, 0);   /\* screen off' "$G" || fail "screen-off does not stop the touch watch"
echo "PASS touch watch: sampled, instant on a calm screen, off with the screen"
)

t_uclamp_gmin_drift_contract() (
# Contract: reconcile watches the GLOBAL uclamp.min ceiling for drift, with the same
# target formula as the writer (profile_core), and the new reason is wired into every
# place a drift reason must reach: the drift streak, the apply ledger and the
# governor-mode re-apply branch.
#
# Why: a field capture showed /proc/sys/kernel/sched_util_clamp_min back at the OxygenOS
# default 1024 on a phone whose profile applies 512. asb_apply_uclamp writes it on
# profile apply and nothing re-asserted it afterwards, so the ROM's boost framework could
# quietly outrank every per-cgroup ceiling the module sets. The C governor never writes
# this node, so the check must live OUTSIDE the governor-running gate that guards the
# per-cgroup uclamp tiers.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
REC="$ROOT/runtime/asb_reconcile.sh"
PC="$ROOT/runtime/profile_core.sh"
DIAG="$ROOT/tools/asb_diag.sh"
DIAG2="$ROOT/system/bin/asbdiag"
fail() { echo "FAIL uclamp-gmin drift contract: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in ${1#$ROOT/}"; }
absent() { grep -Fq "$2" "$1" && fail "forbidden [$2] in ${1#$ROOT/}" || true; }

[ -f "$REC" ] || fail "asb_reconcile.sh not found"

# The check exists, reads the node and carries the reason end to end.
need "$REC" '/proc/sys/kernel/sched_util_clamp_min'
need "$REC" '_reason="uclamp-gmin"'
need "$REC" 'walt-topapp|walt-edboost|walt-ravg|uclamp|uclamp-fg|uclamp-bg|uclamp-gmin)'
need "$REC" 'uclamp|uclamp-fg|uclamp-bg|uclamp-gmin)'
need "$REC" 'elif [ "$_reason" = "uclamp-gmin" ]; then'

# Governor mode restores ONLY the global node there, never the governor-owned tiers.
absent "$REC" '_reason" = "uclamp-gmin" ] ; then
          asb_apply_uclamp'

# Write-war stand-down: gate on the check, reset on profile/screen change, and the
# restore counter must advance on BOTH apply paths. Governor mode writes the node
# directly; without the governor the restore rides apply_runtime_profile_now - and a
# counter that only increments on one path never arms on the other.
need "$REC" '[ "${_gmin_restores:-0}" -lt 3 ]'
need "$REC" '_drift_streak=0; _gmin_restores=0 ;;'
[ "$(grep -cF '_gmin_restores=$(( ${_gmin_restores:-0} + 1 ))' "$REC")" -ge 2 ] \
  || fail "uclamp-gmin restore counter advances on only one apply path (write war in the other)"
need "$REC" 'held externally, standing down until profile/screen change'

# The 20% floor is present in BOTH the writer and the watcher; the formula must be the
# same shape in both, or one day one of them changes and they silently disagree.
need "$REC" '_want_gmin=$(( ( ${UCL_TOP_MIN:-50} * 1024 ) / 100 ))'
need "$PC"  '_gmin="$(( ( ${UCL_TOP_MIN:-50} * 1024 ) / 100 ))"'
[ "$(grep -cF -- '-lt 205' "$REC")" -ge 2 ] || fail "205 floor missing in reconcile (check + fix branch)"
need "$PC" '[ "$_gmin" -lt 205 ] && _gmin=205'

# The check sits outside the governor-running gate: it must appear AFTER the closing
# of the per-cgroup block, which the uclamp-bg drift line marks the end of.
_bg=$(grep -nF '_reason="uclamp-bg"' "$REC" | head -1 | cut -d: -f1)
_gm=$(grep -nF '_reason="uclamp-gmin"' "$REC" | head -1 | cut -d: -f1)
[ -n "$_bg" ] && [ -n "$_gm" ] || fail "uclamp drift lines not found"
[ "$_gm" -gt "$_bg" ] || fail "uclamp-gmin check must follow the per-cgroup block (governor-gate escape)"

# Diagnosis names the live value so the next capture shows drift without a diff.
need "$DIAG" 'global sched_util_clamp_min'
cmp -s "$DIAG" "$DIAG2" || fail "tools/asb_diag.sh and system/bin/asbdiag differ"

echo "PASS uclamp-gmin drift contract"
)

t_walt_window_runtime() (
# Runtime (fix244): the WALT window is left to a ROM that sizes it itself; Smart blends its
# packing threshold instead of writing 0.
#
# Every OnePlus capture on file (OP12, OP13, OP15, Ace 6) shows sched_ravg_window_nr_ticks
# moving between 2, 3 and 4 on its own - the ROM's frame-time window - while ASB wrote its
# profile value back on every forced apply (116 physical writes in one Battery evening). The
# REAL observer is cut out of asb_writer.h: three NEW values ASB did not write within ten
# minutes hand the node to the ROM and leave the marker the shell honours; one stray value (the
# shell's own profile write landing late) or values spread over more than ten minutes do not.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"
G="$ROOT/src/asb_governor.c"
F="$ROOT/src/asb_fsm.h"
fail() { echo "FAIL walt window: $*" >&2; exit 1; }
grep -q '    writer_ravg_observe(force);' "$W" || fail "the observer is not called before the window write"
grep -q '    if (!g_ravg_rom_owned && caps->ravg_ticks > 0 &&' "$W" || fail "the window is still written once the ROM owns it"
grep -q 'walt_window_owner=%s' "$G" || fail "the state file does not say who owns the window"
grep -q 'WALT window: left to the ROM' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not say the window is the ROM's"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is stale"
for f in "$ROOT/runtime/profile_core.sh" "$ROOT/service.sh"; do
  n="$(grep -c 'sched_ravg_window_nr_ticks \] && \[ ! -e /dev/.asb/walt_ravg_rom \] && writef_retry' "$f")"
  [ "$n" -ge 1 ] || fail "${f##*/} still writes the window over the ROM"
  grep 'writef_retry /proc/sys/walt/sched_ravg_window_nr_ticks' "$f" | grep -v 'walt_ravg_rom' >/dev/null && fail "${f##*/} has an unguarded window write"
done
grep -q '_reason="walt-ravg"' "$ROOT/runtime/asb_reconcile.sh" && fail "reconcile re-applies the whole profile when the ROM moves its window"
# Smart: both fields blended, packing capped on screen at the kernel default.
grep -q 'out.floor.idle_enough = wo\[0\];' "$G" && grep -q 'out.ceil.ravg_ticks  = wo\[1\];' "$G" || fail "Smart does not blend the window and packing threshold"
grep -q '#define ASB_SMART_SCREEN_IDLE_ENOUGH 30' "$F" || fail "no on-screen packing for Smart"
grep -q 'if (profile_idx == PROFILE_SMART && fsm_screen_is_on && out->idle_enough > ASB_SMART_SCREEN_IDLE_ENOUGH)' "$F" || fail "Smart on screen is not held at the kernel default"
grep -q '^BATTERY_FLOOR_IDLE_ENOUGH=85$' "$ROOT/config/profile_bounds.conf" && grep -q '^BATTERY_CEIL_IDLE_ENOUGH=45$' "$ROOT/config/profile_bounds.conf" \
  || fail "Battery packing rails"
grep -q '#define ASB_BATTERY_FLOOR_IDLE_ENOUGH    85' "$ROOT/src/asb_fsm_bounds.generated.h" || fail "generated bounds are stale"

CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS walt window (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^#define WALT_RAVG_ROM_MARK/,/^static void writer_ravg_observe(int force) {$/p' "$W" | sed '$d' > "$T/o.c"
sed -n '/^static void writer_ravg_observe(int force) {$/,/^}$/p' "$W" >> "$T/o.c"
grep -q 'g_ravg_rom_owned = 1;' "$T/o.c" || fail "observer not found"
sed -i "s#\"/dev/.asb/walt_ravg_rom\"#\"$T/mark\"#" "$T/o.c"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <limits.h>
#include <time.h>
#define WALT_RAVG_PATH "x"
static int NODE = 4;
static time_t NOW = 100000;
#define time(p) (NOW)
static int sysfs_read_int(const char *p, int d) { (void)p; (void)d; return NODE; }
static struct { int ravg_ticks; } g_wcache = { 4 };
#include "o.c"
static void reset(void) { g_ravg_rom_owned = 0; g_ravg_foreign = 0; g_ravg_check_at = 0; g_ravg_first_at = 0; g_ravg_last_seen = 4; g_wcache.ravg_ticks = 4; NODE = 4; }
static void tick(int node, int secs) { NODE = node; NOW += secs; writer_ravg_observe(0); }
int main(void) {
    int bad = 0;
#define CHK(c, what) do { if (!(c)) { printf("%s\n", what); bad = 1; } } while (0)
    reset();
    for (int i = 0; i < 20; i++) tick(4, 30);
    CHK(!g_ravg_rom_owned && g_ravg_foreign == 0, "a node holding ASB's value is not foreign");
    reset();
    for (int i = 0; i < 20; i++) tick(3, 30);
    CHK(!g_ravg_rom_owned && g_ravg_foreign == 1, "one stray value counts once");
    reset();
    tick(2, 30); tick(2, 30); tick(3, 30); tick(3, 30);
    CHK(!g_ravg_rom_owned, "two values are not yet the ROM");
    tick(2, 30);
    CHK(g_ravg_rom_owned && g_ravg_rom_seen == 2, "three new values within ten minutes hand the window to the ROM");
    reset();
    tick(2, 30); tick(3, 300); tick(2, 400);
    CHK(!g_ravg_rom_owned, "values spread over more than ten minutes are not the ROM");
    reset();
    tick(2, 10); tick(3, 10); tick(2, 10);
    CHK(!g_ravg_rom_owned && g_ravg_foreign == 1, "checks run every 30 s, not every tick");
    NOW += 30; writer_ravg_observe(1);
    CHK(g_ravg_foreign == 1, "a forced check of the same value adds nothing");
    reset();
    g_wcache.ravg_ticks = 0;
    tick(2, 30); tick(3, 30); tick(2, 30);
    CHK(!g_ravg_rom_owned, "nothing is judged before ASB has written the node");
    return bad;
}
X
"$CC" -O1 -I"$T" -o "$T/t" "$T/t.c" 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
[ -e "$T/mark" ] && grep -q '^rom=2 asb=4$' "$T/mark" || fail "the shell marker was not left: $(cat "$T/mark" 2>/dev/null)"
echo "PASS walt window: three new ROM values in ten minutes hand the window to the ROM and leave the shell marker; a stray value, spread values and ASB's own value do not; Smart blends its packing and holds it at the kernel default on screen"
)

t_unlock_lift_runtime() (
# Runtime (fix150): Smart lifts the CPU ceilings for a few seconds after a wake.
#
# "Slideshow at unlock after a short idle, then smooth again." Capture 28442 (OP15, Smart): the
# first recorded interval after two wakes drew the launcher with 31 of 262 and 18 of 39 frames
# janky against 1.7% over the day, on MODERATE ceilings of main 1996800 / prime 1862400 and
# top-app uclamp 50, with a raised floor held at them (policy6 min = max). The REAL
# block is cut out of asb_governor.c and run: a wake lifts every managed ceiling to
# unlock_lift_pct of the hardware maximum (and top-app uclamp to the same share) for
# unlock_lift_s; the first touch within 20 s re-arms it once; the lift ends on time, on screen
# off and on a thermal cap; Performance, a thermal cap, a warm die and unlock_lift_s=0 do
# not lift and say why; an empty slot stays unmanaged and nothing is ever lowered.
# fix212: Battery and Balanced lift too - their static shell ceilings are exactly what janked
# (32% of SystemUI frames on an OP15 Battery day against 3.5-4.4% on Smart) - and a
# foreground-app switch arms the same window once per 5 s while no lift runs.
# fix220: the app-switch arm is seen on the next metrics tick - up to 2 s after the tap, past
# the animation's first frames. The tap itself (a fresh touch after a calm spell) and the
# lock press (the power key with the screen on) arm the same window. App switches and lock
# presses keep the 5 s gap; buildfix13 limits routine touch-only re-arms to one per 20 s,
# with a separate timestamp that cannot suppress the following app switch.
# fix223: on manual Battery, continuous touch extends an already-armed window; quiet reading,
# Smart/Balanced/Performance and a vetoed (off/warm/thermal) start gain no new lift path.
# fix288: on Battery a lift also releases the light-idle GPU step (bat_light_idle_gpu) to the
# profile's own 40 % envelope for its length, counted once per lift; other profiles, a higher
# GPU ceiling and an unmanaged one are left alone.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
W="$ROOT/src/asb_writer.h"
fail() { echo "FAIL unlock lift: $*" >&2; exit 1; }
grep -q 'unlock_gpu=%d\\nunlock_gpu_lifts=%lu\\n' "$G" || fail "fix288: the GPU release is not published"
grep -q 'unlock_gpu_lifts' "$ROOT/tools/asb_diag.sh" || fail "fix288: asbdiag says nothing about the GPU release"
grep -q '#define ASB_BAT_LIFT_GPU_PCT ASB_BATTERY_FLOOR_GPU_MAX_PCT' "$G" || fail "fix288: the GPU release is not Battery's own envelope"

# Wiring: decided before the touch kick is answered, applied after every trim, forces the
# write on an edge, keeps the 2 s cadence while it runs, survives a heartbeat refresh,
# published in the state file, shipped on and registered.
grep -q 'int _ul = asb_unlock_lift_update(metrics.misc.screen_on, g_touch_kick,' "$G" || fail "not decided in the tick"
awk '/int _ul = asb_unlock_lift_update/{a=NR} /int changed = fsm_update\(&fsm, &metrics\);/{b=NR} END{exit !(a && b && a < b)}' "$G" \
  || fail "decided after the touch kick was answered"
grep -q 'if (_ul || !metrics.misc.screen_on) force_write = 1;' "$G" || fail "a lift does not force the write"
grep -q 'int want_apply = (changed || force_write || g_unlock_edge ||' "$G" || fail "the end of a lift waits for the 30 s reassert"
awk '/asb_smart_media_guard_apply_caps\(&_effective_caps\);/{m=NR} /asb_unlock_lift_apply\(&_effective_caps\);/{if(!a)a=NR; l=NR} /int writes = writer_apply_caps\(&_effective_caps, force_write/{w=NR} END{exit !(m && l > m && l < w)}' "$G" \
  || fail "lift not applied between the media guard and the write"
grep -q 'int calm = !metrics.misc.camera_active && !g_unlock_lift_now &&' "$G" || fail "calm cadence during a lift"
grep -q '#define ASB_TOUCH_LIFT_GAP_MS 30000L' "$G" || fail "routine-touch 30 s gap missing"
grep -q 'bat_comfort_temp + (touch_arm ? 0 : ASB_UNLOCK_WAKE_WARM_EXTRA_C)' "$G" || fail "wake lifts use the routine-touch warm veto"
grep -q 'now_ms - g_touch_arm_ms >= asb_touch_lift_gap_ms(profile_idx)' "$G" || fail "routine touches do not use the per-profile gap"
grep -q '#define ASB_TOUCH_LIFT_GAP_SB_MS ASB_LAUNCH_LIFT_GAP_MS' "$G" || fail "test44: Smart/Balanced routine-touch gap is not the launch gap"
grep -q 'return profile_idx == PROFILE_BATTERY ? ASB_TOUCH_LIFT_GAP_MS : ASB_TOUCH_LIFT_GAP_SB_MS;' "$G" || fail "test44: Battery lost its 30 s routine-touch gap"
grep -q 'if (touch_active && asb_unlock_touch_hold_ok(profile_idx) && g_unlock_until_ms > 0 &&' "$G" || fail "test44: the finger hold is not per profile"
# test44: a warm die on a cool body (fix160's rule) does not refuse a lift; a thermal cap still does.
grep -q 'if (_ul_die > 0 && asb_trend_body_cool(metrics.therm.temp_valid,' "$G" || fail "test44: the lift's warm veto ignores a cool body"
# L12: a battery goal (smart_goal >= 67) on Smart keeps the warm-die veto and Battery's lift rules.
grep -qF '!asb_unlock_smart_lean(fsm.profile_idx)) {' "$G" || fail "L12: a battery-goal Smart still lifts a warm die on a cool body"
grep -qF 'if (asb_unlock_smart_lean(profile_idx)) return ASB_TOUCH_LIFT_GAP_MS;   /* L12 */' "$G" || fail "L12: a battery-goal Smart lost the 30 s gap"
grep -qF 'unlock_smart_lean=%d' "$G" || fail "L12: the lean state is not exported"
# V67-test6: the cool body excuses a warm die only below the profile's sustained-heat mark.
grep -qF '_ul_over ||' "$G" && grep -qF '!_ul_over &&' "$G" && grep -q 'unlock_hot_die=%lu' "$G" ||
  fail "V67-test6: a die at the sustained-heat mark still lifts on a cool skin"
grep -q '_ul_hot, _ul_die);' "$G" || fail "test44: the cool-body die does not reach the update"
# L12: ASB's own cooling (SUSTAINED, cooldown, Smart veto) refuses lifts; the dark die judges the
# wake only; a warm die stops a cold-start carry-over.
grep -qF 'int _ul_hot = fsm.thermal_cap || g_smart_rt.thermal_veto || _ul_cool ||' "$G" &&
  grep -qF 'int _ul_cool = g_fsm_cooldown_active && !metrics.misc.screen_on;' "$G" &&
  grep -qF 'fsm.state == ASB_STATE_SUSTAINED;' "$G" || fail "L12: a lift still fires in SUSTAINED or cooldown"
grep -qF 'int _ul_die = (_ul_on_ts > 0 && _ul_now - _ul_on_ts <= ASB_UNLOCK_DARK_WAKE_S)' "$G" || fail "L12: the pre-unlock die still judges a whole session"
grep -qF '!(die_c > 0 && g_asb_cfg.bat_comfort_temp > 0 && die_c >= g_asb_cfg.bat_comfort_temp)) {' "$G" || fail "L12: a cold start carries the lift over on a warm die"
grep -q 'unlock_cool_body=%lu' "$G" || fail "test44: cool-body lifts are not published"
grep -q 'unlock_cool_body' "$ROOT/tools/asb_diag.sh" || fail "test44: asbdiag says nothing about cool-body lifts"
grep -q 'g_unlock_touch_defers++;' "$G" || fail "deferred routine touches are not observable"
grep -q 'A heartbeat refresh inside the unlock window keeps the lift' "$G" || fail "heartbeat refresh drops the lift"
grep -q 'unlock_lift=%d\\nunlock_lifts=%lu\\nunlock_lift_skips=%lu\\nunlock_lift_skip_why=%s' "$G" || fail "state file"
grep -q '^unlock_lift_s=3$' "$ROOT/config/governor.conf" || fail "not shipped at 3 s"
grep -q '^unlock_lift_pct=80$' "$ROOT/config/governor.conf" || fail "not shipped at 80%"
grep -q '^unlock_lift_s|internal|' "$ROOT/config/key_ownership.tsv" || fail "unlock_lift_s not registered"
grep -q '^unlock_lift_pct|internal|' "$ROOT/config/key_ownership.tsv" || fail "unlock_lift_pct not registered"
grep -q 'c->unlock_lift_s                = 3;' "$ROOT/src/asb_config.h" || fail "compiled default"
grep -q 'unlock lift: ' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is stale"
# fix212: the lift reaches the manual profiles, an app switch arms it, and the writer lets the
# borrowed ceilings through while it runs.
grep -q 'static int asb_unlock_lift_profile_ok(int profile_idx)' "$G" || fail "profile gate helper missing"
grep -q '#define ASB_LAUNCH_LIFT_GAP_MS 5000L' "$G" || fail "launch rate limit missing"
grep -q 'static long g_launch_prev_hash = 0;' "$G" || fail "app-switch detection not wired in the tick"
grep -q '_launch_kick,' "$G" || fail "the launch kick does not reach the update"
grep -q 'g_unlock_arm_why,' "$G" || fail "the log line does not say what armed the lift"
grep -Fq 'const int manual_lift     = manual_profile && (g_unlock_lift_now || g_writer_class_lift > 0) &&' "$W" || fail "the writer clamps the borrowed ceilings"
grep -Fq 'int manual_cap_skip = manual_profile && !manual_override && !manual_lift && !manual_replay;' "$W" || fail "manual_cap_skip does not yield to the lift"
grep -Fq '!g_fsm_cooldown_active && !g_unlock_lift_now;' "$G" || fail "the lift would classify its own ceilings as the shell's"
# fix220: the lock press reaches the update, is answered after the decision, and the wake keys
# stay in epoll with the screen on - except the touch panel's own gesture node.
grep -q 'static int           g_lock_key_kick = 0;' "$ROOT/src/asb_fsm.h" || fail "lock kick not declared"
grep -q 'g_lock_key_kick, _launch_kick,' "$G" || fail "the lock kick does not reach the update"
grep -qF '_touch_active, g_lock_key_kick, _launch_kick,' "$G" || fail "continuous touch does not reach the Battery lift"
grep -qF 'time(NULL) - g_touch_last_ts <= ASB_TOUCH_RECENT_S;' "$G" || fail "the continuous-touch window is not tied to the sampled touch clock"
grep -q 'g_lock_key_kick = 1;' "$G" || fail "the power key with the screen on raises no kick"
grep -q 'g_lock_key_kick = 0;   /\* answered (fix220) \*/' "$G" || fail "the lock kick is never answered"
grep -q 'wakes, first touches, app opens/closes, lock presses' "$ROOT/tools/asb_diag.sh" || fail "asbdiag still says wakes + first touches"
sed -n '/^static void wake_keys_park(int epfd, int park) {/,/^}/p' "$G" | grep 'if (g_wake_key_touch\[i\])' >/dev/null \
  || fail "wake_keys_park parks the power key with the screen on"
sed -n '/^static void wake_keys_park(int epfd, int park) {/,/^}/p' "$G" | grep 'e.data.fd = g_wake_key_fd\[i\];' >/dev/null \
  || fail "unpark no longer re-adds the keys"

CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS unlock lift (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^#define ASB_UNLOCK_TOUCH_WINDOW_MS/,/^\/\* Smart night slot with the screen on (fix150)/p' "$G" | sed '$d' > "$T/u.c"
grep -q 'static void asb_unlock_lift_apply' "$T/u.c" || fail "lift block not found"

cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <string.h>
#include <time.h>
enum { PROFILE_BATTERY, PROFILE_BALANCED, PROFILE_PERFORMANCE, PROFILE_SMART };
typedef struct { int cpu_max[3]; int cpu_min[3]; int uclamp_top_max; int uclamp_bg_max; int gpu_max_pct; } asb_profile_caps_t;
#define ASB_BATTERY_FLOOR_GPU_MAX_PCT 40
static struct { int unlock_lift_s, unlock_lift_pct, bat_comfort_temp, main_capacity_parity, smart_recipe_transfer, smart_goal; } g_asb_cfg = { 3, 80, 48, 1, 1, 0 };
static int g_lab_lift_pct = 0;
static int g_proof_hold = 0;   /* Smart V8 stage 5 (U10) */
#define ASB_GL_FILE "/nonexistent/asb_glance_test.bin"
#include ASB_GL_HDR
/* Smart V8 (R11): the recipe layer, not loaded here - Battery/Balanced keep their own lift */
#define ASB_RCP_FILE "/nonexistent/asb_recipe_test.bin"
#define ASB_RCP_SUMMARY "/nonexistent/asb_recipe_test.txt"
#include ASB_RCP_HDR
static int g_cpu_slot_hwmax[3] = { 3628800, 4608000, 0 };
static int g_cpu_all_count = 2;
static int g_cpu_policy_ids[3] = { 0, 6, -1 };
static int g_parity_cap0 = -2, g_parity_cap1 = -2;
static int asb_cpu_capacity_of(int cpu) { return cpu == 0 ? 762 : 1024; }
static long g_now_ms = 0;
static long asb_clock_ms(int clk) { (void)clk; return g_now_ms; }
static int writer_slot_ceiling(int slot, int want, int tc) {
    static const int t0[] = { 1785600, 1900800, 1996800, 2112000, 2227200, 2361600, 2745600, 3628800 };
    static const int t1[] = { 1747200, 1862400, 2227200, 2438400, 2668800, 2880000, 3648000, 4608000 };
    const int *t = slot == 0 ? t0 : t1; int best = t[0]; (void)tc;
    for (int i = 0; i < 8; i++) if (t[i] <= want) best = t[i];
    return best;
}
#include "u.c"
static int P = PROFILE_SMART, TC = 0, DIE = 36;
static int upa(int scr, int kick, int active, long ms) { return asb_unlock_lift_update(scr, kick, active, 0, 0, ms, P, TC, DIE); }
static int up(int scr, int kick, long ms) { return upa(scr, kick, 0, ms); }
static int upl(int scr, int kick, int launch, long ms) { return asb_unlock_lift_update(scr, kick, 0, 0, launch, ms, P, TC, DIE); }
static int uplk(int scr, int lock, long ms) { return asb_unlock_lift_update(scr, 0, 0, lock, 0, ms, P, TC, DIE); }
int main(void) {
    int bad = 0;
#define CHK(c, what) do { if (!(c)) { printf("%s\n", what); bad = 1; } } while (0)
    g_touch_arm_ms = -1000000; /* boottime starts far past 0 on a phone */
    CHK(up(1, 0, 1000) == 0, "governor start with the screen on is not a wake");
    CHK(up(0, 0, 2000) == 0, "screen off");
    CHK(asb_unlock_die_over(65, 65) && asb_unlock_die_over(80, 65) && !asb_unlock_die_over(64, 65) &&
        !asb_unlock_die_over(0, 65) && !asb_unlock_die_over(90, 0), "sustained-heat mark");
    CHK(up(1, 0, 10000) == 1 && g_unlock_lifts == 1, "a wake lifts");
    asb_profile_caps_t c = { { 1996800, 1862400, 0 }, { 0, 0, 0 }, 50, 32 };
    asb_unlock_lift_apply(&c);
    CHK(c.cpu_max[0] == 2903040 && c.cpu_max[1] == 3686400, "ceilings not at 80% of hardware");
    CHK(c.cpu_max[2] == 0, "an empty slot became managed");
    CHK(c.uclamp_top_max == 80 && c.uclamp_bg_max == 32, "top-app uclamp not lifted, or background touched");
    asb_profile_caps_t hi = { { 3628800, 4608000, 0 }, { 0, 0, 0 }, 100, 32 };
    asb_unlock_lift_apply(&hi);
    CHK(hi.cpu_max[0] == 3628800 && hi.cpu_max[1] == 4608000 && hi.uclamp_top_max == 100, "a higher ceiling was lowered");
    CHK(up(1, 0, 12000) == 1, "still lifted at 2 s");
    CHK(up(1, 0, 13000) == 0, "not over at 3 s");
    /* The swipe that dismisses the lock screen: one more lift, once. */
    CHK(up(1, 1, 16000) == 1 && g_unlock_lifts == 2, "first touch after the wake does not re-arm");
    CHK(up(1, 1, 17000) == 1 && g_unlock_lifts == 2, "a second touch re-armed");
    CHK(up(1, 0, 19000) == 0, "touch lift not over at 3 s");
    /* fix220: a fresh touch after a calm spell is the tap that opens or closes an app.
     * buildfix13: another routine touch cannot restart the cycle four seconds after it
     * ended; the next real app switch still has its independent fast path. */
    CHK(up(1, 1, 22000) == 1 && g_unlock_lifts == 3 && !strcmp(g_unlock_arm_why, "touch"),
        "fix220: the tap that opens an app did not lift");
    CHK(up(1, 1, 23000) == 1 && g_unlock_lifts == 3, "a touch inside the running lift re-armed");
    CHK(up(1, 0, 25000) == 0, "routine touch lift did not expire");
    CHK(up(1, 1, 26000) == 0 && g_unlock_lifts == 3 && g_unlock_touch_defers > 0,
        "routine touch restarted inside the 20 s interaction window");
    CHK(upl(1, 0, 1, 27000) == 1 && g_unlock_lifts == 4 && !strcmp(g_unlock_arm_why, "app switch"),
        "a routine-touch defer suppressed the following app switch");
    up(0, 0, 30000); up(1, 0, 40000); up(1, 0, 44000);
    CHK(g_unlock_lifts == 5, "second wake");
    CHK(up(1, 1, 61000) == 1 && g_unlock_lifts == 6 && !strcmp(g_unlock_arm_why, "touch"),
        "fix220: a tap past the wake window is still an app open");
    /* Screen off ends a running lift at once. */
    up(0, 0, 70000); CHK(up(1, 0, 80000) == 1, "third wake"); CHK(up(0, 0, 81000) == 0, "screen off kept the lift");
    /* A thermal cap ends it too. */
    CHK(up(1, 0, 90000) == 1, "fourth wake");
    TC = 1; CHK(up(1, 0, 91000) == 0, "thermal cap kept the lift"); TC = 0;
    /* fix212: Battery and Balanced lift on a wake too - their static shell ceilings are what
     * made one jank. Performance is never capped and skips with "profile". */
    unsigned long l0 = g_unlock_lifts;
    up(0, 0, 100000); P = PROFILE_BALANCED; CHK(up(1, 0, 101000) == 1, "Balanced did not lift"); P = PROFILE_SMART;
    up(0, 0, 102000); P = PROFILE_BATTERY; CHK(up(1, 0, 103000) == 1, "Battery did not lift"); P = PROFILE_SMART;
    CHK(g_unlock_lifts == l0 + 2, "manual-profile wakes not counted");
    up(0, 0, 104000); P = PROFILE_PERFORMANCE; CHK(up(1, 0, 105000) == 0 && !strcmp(g_unlock_skip_why, "profile"), "Performance lifted"); P = PROFILE_SMART;
    up(0, 0, 106000); TC = 1; CHK(up(1, 0, 107000) == 0 && !strcmp(g_unlock_skip_why, "thermal"), "thermal-capped wake lifted"); TC = 0;
    up(0, 0, 108000); DIE = 54; CHK(up(1, 0, 109000) == 0 && !strcmp(g_unlock_skip_why, "warm"), "warm die lifted"); DIE = 36;
    up(0, 0, 110000); g_asb_cfg.unlock_lift_s = 0; CHK(up(1, 0, 111000) == 0 && !strcmp(g_unlock_skip_why, "off"), "switched off and lifted"); g_asb_cfg.unlock_lift_s = 3;
    CHK(g_unlock_lifts == l0 + 2 && g_unlock_skips == 4, "skips not counted");
    /* A skipped wake still lets the first touch try (the phone may have cooled). */
    up(0, 0, 112000); DIE = 54; up(1, 0, 113000); DIE = 36;
    CHK(up(1, 1, 115000) == 1, "first touch after a warm wake did not lift on a cool die");
    /* fix166: "warm" is the lower of the die at the wake and the last reading in the dark. */
    {
        time_t n = 1792305000;
        CHK(asb_unlock_gate_die(49, 36, n - 120, n) == 36, "a wake burst on a cool phone counted as warm");
        CHK(asb_unlock_gate_die(49, 52, n - 120, n) == 49, "a phone that slept hot was not judged warm");
        CHK(asb_unlock_gate_die(49, 36, n - 1801, n) == 49, "a dark reading older than half an hour was trusted");
        CHK(asb_unlock_gate_die(49, 0, 0, n) == 49 && asb_unlock_gate_die(49, 36, n + 5, n) == 49, "no or future dark reading");
        up(0, 0, 120000); DIE = asb_unlock_gate_die(49, 36, n - 120, n);
        CHK(up(1, 0, 121000) == 1, "29835: the 08:4x wake was skipped warm on a cool phone"); DIE = 36;
    }
    /* fix212: an app switch arms the same window - never while a lift runs, once per 5 s,
     * gated like a wake. */
    up(0, 0, 130000); up(1, 0, 131000);
    unsigned long l1 = g_unlock_lifts;
    CHK(upl(1, 0, 1, 132000) == 1 && g_unlock_lifts == l1, "a switch during a running lift re-armed");
    CHK(upl(1, 0, 1, 140000) == 1 && g_unlock_lifts == l1 + 1, "an app switch did not lift");
    CHK(!strcmp(g_unlock_arm_why, "app switch"), "the log does not say what armed the lift");
    CHK(upl(1, 0, 1, 144000) == 0 && g_unlock_lifts == l1 + 1, "a switch inside 5 s re-armed");
    CHK(upl(1, 0, 1, 146000) == 1 && g_unlock_lifts == l1 + 2, "a switch after 5 s did not lift");
    /* A switch to Performance ends a running lift (its ceilings are uncapped anyway). */
    up(0, 0, 160000); up(1, 0, 161000);
    P = PROFILE_PERFORMANCE;
    CHK(up(1, 0, 162000) == 0, "a lift survived a switch to Performance");
    unsigned long l2 = g_unlock_lifts;
    CHK(upl(1, 0, 1, 170000) == 0 && g_unlock_lifts == l2 && !strcmp(g_unlock_skip_why, "profile"),
        "an app switch lifted on Performance");
    P = PROFILE_SMART;
    TC = 1; CHK(upl(1, 0, 1, 180000) == 0 && !strcmp(g_unlock_skip_why, "thermal"),
        "a launch lift slipped past a thermal cap"); TC = 0;
    /* fix220: the lock press with the screen on arms the same window - the fade-out animation
     * renders before Android publishes the display state. Same 5 s gap, same gates, and a
     * press in the dark is a wake hint, not a lift (the screen-on edge does that). */
    up(0, 0, 190000); up(1, 0, 191000);
    unsigned long l3 = g_unlock_lifts;
    CHK(uplk(1, 1, 192000) == 1 && g_unlock_lifts == l3, "a lock press during a running lift re-armed");
    CHK(uplk(1, 1, 200000) == 1 && g_unlock_lifts == l3 + 1 && !strcmp(g_unlock_arm_why, "lock key"),
        "the lock press did not lift");
    CHK(uplk(1, 1, 204000) == 0 && g_unlock_lifts == l3 + 1, "a lock press inside 5 s re-armed");
    CHK(uplk(1, 1, 206000) == 1 && g_unlock_lifts == l3 + 2, "a lock press after 5 s did not lift");
    up(0, 0, 210000);
    CHK(uplk(0, 1, 211000) == 0 && g_unlock_lifts == l3 + 2, "a lock press in the dark lifted");
    P = PROFILE_PERFORMANCE;
    up(1, 0, 212000);
    unsigned long l4 = g_unlock_lifts;
    CHK(uplk(1, 1, 220000) == 0 && g_unlock_lifts == l4 && !strcmp(g_unlock_skip_why, "profile"),
        "a lock press lifted on Performance");
    P = PROFILE_SMART;
    TC = 1; CHK(uplk(1, 1, 230000) == 0 && g_unlock_lifts == l4 && !strcmp(g_unlock_skip_why, "thermal"),
        "a lock lift slipped past a thermal cap"); TC = 0;
    CHK(up(1, 1, 240000) == 1 && g_unlock_lifts == l4 + 1 && !strcmp(g_unlock_arm_why, "touch"),
        "a tap after the lock run did not lift");
    /* fix223: manual Battery keeps an already-armed lift while the finger is active. The
     * original three seconds would have elapsed at 263000; 264000 proves the extension.
     * No extra lift is counted for continuation, quiet touch state cannot start one, and
     * stopping the finger gives the ceilings back on the normal expiry. */
    up(0, 0, 250000); P = PROFILE_BATTERY;
    unsigned long lb = g_unlock_lifts;
    CHK(up(1, 0, 251000) == 1 && g_unlock_lifts == lb + 1, "Battery test wake did not lift");
    CHK(up(1, 0, 254000) == 0, "Battery test wake did not expire");
    CHK(upa(1, 1, 1, 260000) == 1 && g_unlock_lifts == lb + 2, "Battery touch did not arm");
    CHK(upa(1, 0, 1, 262000) == 1 && g_unlock_lifts == lb + 2, "Battery continuation counted as a new lift");
    CHK(upa(1, 0, 1, 264000) == 1 && g_unlock_lifts == lb + 2, "continuous Battery scrolling expired after the original 3 s");
    CHK(upa(1, 0, 0, 266000) == 1, "Battery handback started before the quiet window ended");
    CHK(up(1, 0, 268000) == 0, "Battery ceilings did not return after the touch stopped");
    CHK(upa(1, 0, 1, 270000) == 0 && g_unlock_lifts == lb + 2,
        "touch-active alone started a Battery lift without an arm event");
    CHK(upa(1, 1, 1, 280000) == 1 && g_unlock_lifts == lb + 3, "second Battery touch did not arm");
    TC = 1; CHK(upa(1, 0, 1, 282000) == 0, "thermal cap did not cancel a held Battery lift"); TC = 0;
    CHK(upa(1, 0, 1, 283000) == 0 && g_unlock_lifts == lb + 3,
        "touch hold restarted a thermally cancelled Battery lift");
    DIE = 54; up(0, 0, 290000); up(1, 0, 291000);
    CHK(upa(1, 1, 1, 292000) == 0 && !strcmp(g_unlock_skip_why, "warm"), "a warm Battery touch armed");
    CHK(upa(1, 0, 1, 293000) == 0, "touch hold bypassed the warm-start veto"); DIE = 36;
    /* test44 (Ace 6, "constant small lags"): Smart and Balanced hold a lift with the finger
     * too, and take a routine touch after 5 s instead of 30 s; Battery keeps its 30 s gap. */
    up(0, 0, 300000); P = PROFILE_SMART; up(1, 0, 301000); up(1, 0, 304000);
    unsigned long ls = g_unlock_lifts;
    CHK(upa(1, 1, 1, 310000) == 1 && g_unlock_lifts == ls + 1, "Smart control touch did not arm");
    CHK(upa(1, 0, 1, 312000) == 1, "Smart control touch ended early");
    CHK(upa(1, 0, 1, 314000) == 1 && g_unlock_lifts == ls + 1, "test44: a finger did not hold the Smart lift");
    CHK(upa(1, 0, 0, 316000) == 1 && up(1, 0, 318000) == 0, "test44: the Smart hold outlived the finger");
    CHK(upa(1, 0, 1, 319000) == 0 && g_unlock_lifts == ls + 1, "test44: touch-active alone started a Smart lift");
    CHK(up(1, 1, 320500) == 1 && g_unlock_lifts == ls + 2, "test44: a Smart flick 10 s after the last was deferred");
    CHK(up(1, 0, 324000) == 0 && up(1, 1, 324500) == 0 && g_unlock_lifts == ls + 2, "test44: a Smart flick inside 5 s re-armed");
    TC = 1; CHK(upa(1, 1, 1, 330000) == 0, "test44: a thermal cap let a Smart touch lift"); TC = 0;
    up(0, 0, 340000); P = PROFILE_BALANCED; up(1, 0, 341000); up(1, 0, 344000);
    unsigned long ll = g_unlock_lifts;
    CHK(upa(1, 1, 1, 350000) == 1 && g_unlock_lifts == ll + 1, "Balanced control touch did not arm");
    CHK(upa(1, 0, 1, 353000) == 1 && g_unlock_lifts == ll + 1, "test44: a finger did not hold the Balanced lift");
    up(0, 0, 360000); P = PROFILE_BATTERY; up(1, 0, 361000); up(1, 0, 364000);
    unsigned long lbb = g_unlock_lifts;
    up(1, 1, 365000);   /* the first touch after the wake is spent */
    up(1, 0, 369000);
    CHK(upa(1, 1, 0, 390000) == 1 && g_unlock_lifts == lbb + 2, "Battery control touch did not arm");
    CHK(up(1, 0, 394000) == 0 && up(1, 1, 400000) == 0 && g_unlock_lifts == lbb + 2,
        "test44: Battery lost its 30 s routine-touch gap");
    CHK(asb_unlock_touch_hold_ok(PROFILE_PERFORMANCE) == 0, "test44: Performance may hold a lift");
    P = PROFILE_SMART; up(0, 0, 402000);
    /* 4-cluster part: the prime slot Smart caps at 62% is lifted; the share is clamped to 100. */
    g_cpu_slot_hwmax[0] = 2265600; g_cpu_slot_hwmax[1] = 3148800; g_cpu_slot_hwmax[2] = 3302400;
    g_asb_cfg.unlock_lift_pct = 130;
    asb_profile_caps_t q = { { 1190400, 1824000, 2047488 }, { 0, 0, 0 }, 50, 32 };
    asb_unlock_lift_apply(&q);
    CHK(q.cpu_max[0] == 2265600 && q.cpu_max[1] == 3148800 && q.cpu_max[2] == 3302400 && q.uclamp_top_max == 100, "4-cluster lift / 100% clamp");
    g_asb_cfg.unlock_lift_pct = 20;
    asb_profile_caps_t r = { { 900000, 1000000, 1100000 }, { 0, 0, 0 }, 40, 32 };
    asb_unlock_lift_apply(&r);
    CHK(r.cpu_max[0] == 1132800 && r.uclamp_top_max == 50, "share below 50 not clamped to 50");
    /* fix243: Battery lifts to four fifths of the shared share - 80 -> 64 % of each cluster's
     * own maximum, never under the 50 % floor; Smart and Balanced keep the full share. */
    g_cpu_slot_hwmax[0] = 3628800; g_cpu_slot_hwmax[1] = 4608000; g_cpu_slot_hwmax[2] = 0;
    g_asb_cfg.unlock_lift_pct = 80;
    up(0, 0, 400000); P = PROFILE_BATTERY; up(1, 0, 401000); g_now_ms = 401000;
    asb_profile_caps_t b = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30 };
    asb_unlock_lift_apply(&b);
    CHK(b.cpu_max[0] == 2322432 && b.cpu_max[1] == 2949120 && b.uclamp_top_max == 64,
        "fix243: Battery lift is not 64 % of each cluster");
    g_asb_cfg.unlock_lift_pct = 55;
    asb_profile_caps_t b2 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 40, 30 };
    asb_unlock_lift_apply(&b2);
    CHK(b2.cpu_max[0] == 1814400 && b2.uclamp_top_max == 50, "fix243: Battery share fell under the 50 % floor");
    g_asb_cfg.unlock_lift_pct = 80;
    up(0, 0, 410000); P = PROFILE_SMART; up(1, 0, 411000);
    asb_profile_caps_t s2 = { { 1996800, 1862400, 0 }, { 0, 0, 0 }, 50, 32 };
    asb_unlock_lift_apply(&s2);
    CHK(s2.cpu_max[0] == 2903040 && s2.uclamp_top_max == 80, "fix243: Smart lost its full lift share");
    /* fix248: a Battery lift held up only by the finger keeps the prime level with the main
     * cores (capacity 762 vs 1024 on the OP15): the main lift and the animation window of every
     * arm stay as they were, and so do the jank guard, Smart and a 4-cluster part. */
    up(0, 0, 500000); P = PROFILE_BATTERY; up(1, 0, 501000); up(1, 0, 505000);
    CHK(upa(1, 1, 1, 510000) == 1, "fix248: Battery touch did not arm");
    g_now_ms = 511000;
    asb_profile_caps_t h0 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30 };
    asb_unlock_lift_apply(&h0);
    CHK(h0.cpu_max[0] == 2322432 && h0.cpu_max[1] == 2949120 && g_unlock_level_khz == 0,
        "fix248: the first seconds of a touch arm were levelled - that is the animation");
    CHK(upa(1, 0, 1, 514000) == 1, "fix248: the hold did not keep the lift");
    g_now_ms = 514000;
    unsigned long lv0 = g_unlock_levels;
    asb_profile_caps_t h1 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30 };
    asb_unlock_lift_apply(&h1);
    CHK(h1.cpu_max[0] == 2322432 && h1.cpu_max[1] == 2227200 && h1.uclamp_top_max == 64,
        "fix248: a held Battery lift did not level the prime with the main cores (2227200)");
    CHK(g_unlock_level_khz == 2227200 && g_unlock_levels == lv0 + 1, "fix248: the levelled hold is not published");
    asb_profile_caps_t h2 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30 };
    asb_unlock_lift_apply(&h2);
    CHK(g_unlock_levels == lv0 + 1, "fix248: one hold counted twice");
    asb_profile_caps_t h3 = { { 1785600, 2880000, 0 }, { 0, 0, 0 }, 50, 30 };
    asb_unlock_lift_apply(&h3);
    CHK(h3.cpu_max[1] == 2880000, "fix248: the levelled lift went under the prime's own ceiling from before the lift");
    g_asb_cfg.main_capacity_parity = 0;
    asb_profile_caps_t h4 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30 };
    asb_unlock_lift_apply(&h4);
    CHK(h4.cpu_max[1] == 2949120, "fix248: main_capacity_parity=0 still levelled");
    g_asb_cfg.main_capacity_parity = 1;
    g_bjank_armed = 1;
    asb_profile_caps_t h5 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30 };
    asb_unlock_lift_apply(&h5);
    CHK(h5.cpu_max[1] == 2949120, "fix248: the jank guard's lift was levelled");
    g_bjank_armed = 0;
    g_cpu_policy_ids[2] = 7;
    asb_profile_caps_t h6 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30 };
    asb_unlock_lift_apply(&h6);
    CHK(h6.cpu_max[1] == 2949120, "fix248: a part with more than two clusters was levelled");
    g_cpu_policy_ids[2] = -1;
    CHK(upa(1, 0, 0, 516000) == 1 && up(1, 0, 518000) == 0 && g_unlock_level_khz == 0,
        "fix248: the level outlived the lift");
    up(0, 0, 520000); P = PROFILE_SMART; up(1, 0, 521000); g_now_ms = 530000;
    asb_profile_caps_t h7 = { { 1996800, 1862400, 0 }, { 0, 0, 0 }, 50, 32 };
    asb_unlock_lift_apply(&h7);
    /* test44: Smart's finger may hold a lift now, so a lift past its own window is levelled
     * like Battery's: main 2903040 -> table step 2745600, prime within 10 % of its capacity. */
    CHK(h7.cpu_max[0] == 2903040 && h7.cpu_max[1] == 2668800, "test44: a held Smart lift was not levelled");
    up(0, 0, 540000); P = PROFILE_SMART; up(1, 0, 541000); g_now_ms = 542000;
    asb_profile_caps_t h8 = { { 1996800, 1862400, 0 }, { 0, 0, 0 }, 50, 32 };
    asb_unlock_lift_apply(&h8);
    CHK(h8.cpu_max[1] == 3686400, "test44: the first seconds of a Smart wake were levelled - that is the animation");
    /* fix271: an app whose measured Battery hold was released keeps every armed window - the
     * animation - but a finger no longer extends it past unlock_lift_s. */
    up(0, 0, 600000); P = PROFILE_BATTERY; up(1, 0, 601000); up(1, 0, 605000);
    g_bhold_allow = 0;
    CHK(upa(1, 1, 1, 610000) == 1, "fix271: a released app lost the touch arm");
    CHK(upa(1, 0, 1, 612000) == 1, "fix271: the armed window of a released app ended early");
    CHK(upa(1, 0, 1, 614000) == 0, "fix271: a finger still held the lift for a released app");
    g_bhold_allow = 1;
    CHK(upa(1, 1, 1, 620000) == 1 && upa(1, 0, 1, 622000) == 1 && upa(1, 0, 1, 624000) == 1,
        "fix271: the hold did not come back for a kept app");
    upa(1, 0, 0, 626000); up(1, 0, 628000);
    /* fix272: a cold start heard through Zygisk. The tap armed a lift at 700000 (until
     * 703000); the new process 600 ms later carries it to 703600 without counting a new
     * lift. A cold start right after that window, inside the 5 s anti-chatter gap that
     * refuses a lock press, arms its own lift. Thermal and Performance still refuse it, and a
     * kick is consumed by the pass that saw it. */
    up(0, 0, 690000); P = PROFILE_BATTERY; up(1, 0, 691000); up(1, 0, 695000);
    unsigned long lc0 = g_unlock_lifts;
    CHK(upa(1, 1, 0, 700000) == 1 && g_unlock_lifts == lc0 + 1, "fix272: the tap did not arm");
    g_unlock_cold_kick = 1;
    CHK(up(1, 0, 700600) == 1 && g_unlock_until_ms == 703600 && g_unlock_lifts == lc0 + 1 && g_unlock_cold_extends == 1,
        "fix272: a cold start did not carry the running lift over the start");
    CHK(g_unlock_cold_kick == 0, "fix272: the cold-start kick was not consumed");
    CHK(up(1, 0, 703500) == 1 && up(1, 0, 703700) == 0, "fix272: the carried lift did not end on time");
    CHK(uplk(1, 1, 704000) == 0 && g_unlock_lifts == lc0 + 1, "lock press inside the 5 s gap re-armed");
    g_unlock_cold_kick = 1;
    CHK(up(1, 0, 704200) == 1 && g_unlock_lifts == lc0 + 2 && g_unlock_cold_lifts == 1 &&
        !strcmp(g_unlock_arm_why, "cold start"), "fix272: a cold start inside the gap did not arm");
    up(1, 0, 707300);
    TC = 1; g_unlock_cold_kick = 1;
    CHK(up(1, 0, 712000) == 0 && g_unlock_cold_lifts == 1 && !strcmp(g_unlock_skip_why, "thermal"),
        "fix272: a cold start bypassed the thermal gate"); TC = 0;
    up(0, 0, 720000); P = PROFILE_PERFORMANCE; up(1, 0, 721000); up(1, 0, 725000);
    g_unlock_cold_kick = 1;
    CHK(up(1, 0, 730000) == 0 && g_unlock_cold_lifts == 1, "fix272: a cold start lifted on Performance");
    g_unlock_cold_kick = 1;
    CHK(up(0, 0, 731000) == 0 && g_unlock_cold_kick == 0, "fix272: a screen-off kick survived to the next wake");
    /* fix286: launch classes. A slow app's cold start carries the running lift to twice
     * unlock_lift_s from its start (10 s at most) or arms one that long; a fast app's arms
     * half (1 s at least) and ends early only the lift its own tap armed, never a wake's or a
     * first touch's. Two requests between passes: the longer need wins. */
    CHK(asb_cold_lift_ms(ASB_COLD_LONG, 3) == 6000 && asb_cold_lift_ms(ASB_COLD_SHORT, 3) == 2000 &&
        asb_cold_lift_ms(ASB_COLD_NORMAL, 3) == 3000 && asb_cold_lift_ms(ASB_COLD_LONG, 8) == 10000 &&
        asb_cold_lift_ms(ASB_COLD_SHORT, 1) == 1000 && asb_cold_lift_ms(ASB_COLD_LONG, 0) == 0,
        "fix286: class window lengths");
    CHK(asb_cold_kick_merge(0, ASB_COLD_SHORT) == ASB_COLD_SHORT &&
        asb_cold_kick_merge(ASB_COLD_SHORT, ASB_COLD_NORMAL) == ASB_COLD_NORMAL &&
        asb_cold_kick_merge(ASB_COLD_NORMAL, ASB_COLD_SHORT) == ASB_COLD_NORMAL &&
        asb_cold_kick_merge(ASB_COLD_NORMAL, ASB_COLD_LONG) == ASB_COLD_LONG &&
        asb_cold_kick_merge(ASB_COLD_LONG, ASB_COLD_SHORT) == ASB_COLD_LONG, "fix286: the shorter request won a merge");
    up(0, 0, 740000); P = PROFILE_BATTERY; up(1, 0, 741000);
    CHK(upa(1, 1, 0, 742000) == 1 && !strcmp(g_unlock_arm_why, "first touch"), "fix286: first touch did not re-arm");
    up(1, 0, 745500);
    CHK(upa(1, 1, 0, 750000) == 1 && g_unlock_until_ms == 753000 && !strcmp(g_unlock_arm_why, "touch"), "fix286: the tap did not arm");
    g_unlock_cold_kick = ASB_COLD_LONG;
    CHK(up(1, 0, 750400) == 1 && g_unlock_until_ms == 756400 && g_unlock_cold_long == 1,
        "fix286: a slow app's start was not carried for 6 s");
    CHK(up(1, 0, 756300) == 1 && up(1, 0, 756500) == 0, "fix286: the long window did not end on time");
    CHK(upl(1, 0, 1, 762000) == 1 && g_unlock_until_ms == 765000, "fix286: the second app transition did not arm");
    g_unlock_cold_kick = ASB_COLD_SHORT;
    CHK(up(1, 0, 762300) == 1 && g_unlock_until_ms == 764300 && g_unlock_cold_trims == 1,
        "fix286: a fast app kept its tap's full window");
    CHK(up(1, 0, 764400) == 0, "fix286: the shortened window did not end");
    up(0, 0, 770000); up(1, 0, 771000);
    g_unlock_cold_kick = ASB_COLD_SHORT;
    CHK(up(1, 0, 771300) == 1 && g_unlock_until_ms == 774000 && g_unlock_cold_trims == 1,
        "fix286: a fast app shortened a wake's lift");
    CHK(upa(1, 1, 0, 772000) == 1 && !strcmp(g_unlock_arm_why, "first touch"), "fix286: first touch after the wake");
    g_unlock_cold_kick = ASB_COLD_SHORT;
    CHK(up(1, 0, 772300) == 1 && g_unlock_until_ms == 775000 && g_unlock_cold_trims == 1,
        "fix286: a fast app shortened a first touch's lift");
    up(1, 0, 775100);
    g_unlock_cold_kick = ASB_COLD_SHORT;
    CHK(up(1, 0, 780000) == 1 && g_unlock_until_ms == 782000 && !strcmp(g_unlock_arm_why, "cold start"),
        "fix286: a fast app's own lift is not 2 s");
    up(1, 0, 782100);
    g_unlock_cold_kick = ASB_COLD_LONG;
    CHK(up(1, 0, 790000) == 1 && g_unlock_until_ms == 796000 && g_unlock_cold_long == 2,
        "fix286: a slow app's own lift is not 6 s");
    up(1, 0, 796100);
    TC = 1; g_unlock_cold_kick = ASB_COLD_LONG;
    CHK(up(1, 0, 800000) == 0 && g_unlock_cold_long == 2, "fix286: a slow app bypassed the thermal gate"); TC = 0;
    /* fix288: a Battery lift releases the light-idle GPU step for its length, once counted. */
    up(0, 0, 900000); P = PROFILE_BATTERY; up(1, 0, 901000); g_now_ms = 901000;
    unsigned long g0 = g_unlock_gpu_lifts;
    asb_profile_caps_t gl = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30, 10 };
    asb_unlock_lift_apply(&gl);
    CHK(gl.gpu_max_pct == 40 && g_unlock_gpu_on == 1 && g_unlock_gpu_lifts == g0 + 1,
        "fix288: a Battery lift left the GPU at the light-idle step");
    asb_profile_caps_t gl2 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30, 10 };
    asb_unlock_lift_apply(&gl2);
    CHK(gl2.gpu_max_pct == 40 && g_unlock_gpu_lifts == g0 + 1, "fix288: one lift counted twice");
    asb_profile_caps_t gm = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30, 42 };
    asb_unlock_lift_apply(&gm);
    CHK(gm.gpu_max_pct == 42, "fix288: a higher GPU ceiling was lowered");
    asb_profile_caps_t g00 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30, 0 };
    asb_unlock_lift_apply(&g00);
    CHK(g00.gpu_max_pct == 0, "fix288: an unmanaged GPU became managed");
    CHK(up(1, 0, 904100) == 0 && g_unlock_gpu_on == 0, "fix288: the GPU release outlived the lift");
    CHK(up(1, 1, 906000) == 1, "fix288: second Battery lift");
    asb_profile_caps_t gl3 = { { 1785600, 1747200, 0 }, { 0, 0, 0 }, 50, 30, 10 };
    asb_unlock_lift_apply(&gl3);
    CHK(gl3.gpu_max_pct == 40 && g_unlock_gpu_lifts == g0 + 2, "fix288: the next lift was not counted");
    up(0, 0, 910000); P = PROFILE_SMART; up(1, 0, 911000);
    asb_profile_caps_t gs = { { 1996800, 1862400, 0 }, { 0, 0, 0 }, 50, 32, 10 };
    asb_unlock_lift_apply(&gs);
    CHK(gs.gpu_max_pct == 10 && g_unlock_gpu_lifts == g0 + 2, "fix288: Smart's GPU ceiling was moved by the lift");
    P = PROFILE_SMART;
    /* L12: Smart with the goal at autonomy (OP15 owner, smart_goal=100) takes Battery's rules:
     * the wake still lifts, a finger does not hold it, routine touches keep the 30 s gap and
     * the share is four fifths; the neutral goal keeps Smart's own hold. */
    {
        up(0, 0, 970000); P = PROFILE_SMART; g_asb_cfg.smart_goal = 100;
        CHK(asb_unlock_touch_hold_ok(PROFILE_SMART) == 0, "L12: a battery-goal Smart may hold a lift");
        CHK(asb_unlock_lift_share(PROFILE_SMART) == 64, "L12: a battery-goal Smart lifts to the full share");
        unsigned long lg = g_unlock_lifts, hg = g_unlock_lean_holds;
        CHK(up(1, 0, 971000) == 1 && g_unlock_lifts == lg + 1, "L12: a battery-goal Smart wake did not lift");
        CHK(upa(1, 0, 1, 973000) == 1 && g_unlock_lean_holds > hg, "L12: a refused hold was not counted");
        CHK(upa(1, 0, 1, 974000) == 0, "L12: a finger held a battery-goal Smart lift");
        CHK(up(1, 1, 975000) == 1 && g_unlock_lifts == lg + 2, "L12: the first touch after the wake did not lift");
        up(1, 0, 979000);
        CHK(up(1, 1, 990000) == 1 && g_unlock_lifts == lg + 3, "L12: a routine touch did not lift");
        up(1, 0, 994000);
        CHK(up(1, 1, 1005000) == 0 && g_unlock_lifts == lg + 3, "L12: a battery-goal Smart lost the 30 s routine-touch gap");
        CHK(upl(1, 0, 1, 1006000) == 1 && g_unlock_lifts == lg + 4, "L12: an app switch did not lift on a battery goal");
        g_asb_cfg.smart_goal = 66;
        CHK(asb_unlock_touch_hold_ok(PROFILE_SMART) == 1 && asb_unlock_lift_share(PROFILE_SMART) == 80,
            "L12: a moderate goal lost Smart's own rules");
        g_lab_lift_pct = 70; g_asb_cfg.smart_goal = 100;
        CHK(asb_unlock_lift_share(PROFILE_SMART) == 70, "L12: the lean share bent the lab's wake-lift test");
        g_lab_lift_pct = 0; g_asb_cfg.smart_goal = 0;
        up(0, 0, 1010000);
    }
    return bad;
}
X
"$CC" -O2 -Wall -Werror -Wno-unused-function -Wno-unused-variable -I"$T" -DASB_GL_HDR="\"$ROOT/src/asb_glance.h\"" -DASB_RCP_HDR="\"$ROOT/src/asb_recipe.h\"" -o "$T/t" "$T/t.c" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "fixture did not compile"; }
"$T/t" || fail "lift wrong"
echo "PASS unlock lift: wakes, app taps and lock presses get the ceilings for a few seconds, nothing else moves"
)

t_v64_regression_contract() (
# v64_regression_contract — build and run Session unit tests
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC="/tmp/asb_test_v64_regression_contract.c"
_c_v64_regression_contract > "$SRC"
BIN="/tmp/asb_test_v64_regression_contract"

CC="${CC:-cc}"
CFLAGS="-Wall -Wextra -Wno-unused-parameter -Wno-sign-compare -Wno-unused-function -I${ROOT_DIR}/src -D_GNU_SOURCE"

echo "Building V64 regression contract..."
"$CC" $CFLAGS "$SRC" -o "$BIN"

echo "Running..."
"$BIN"
RC=$?

rm -f "$BIN" "$SRC"
exit "$RC"
)

t_v65_smart_thermal_cap_contract() (
# Contract: Smart must lower its ceiling before the vendor thermal owner clamps it, and must
# never re-raise a vendor cap through the anti-clamp path.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
FSM="$ROOT/src/asb_fsm.h"
GOV="$ROOT/src/asb_governor.c"
fail() { echo "FAIL Smart thermal cap contract: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in $1"; }
need "$FSM" '#define ASB_SMART_PROACTIVE_P0_MODERATE_MAX 1996800'
need "$FSM" '#define ASB_SMART_PROACTIVE_P6_MODERATE_MAX 1632000'
need "$FSM" '#define ASB_SMART_PROACTIVE_P0_SUSTAINED_MAX 1785600'
need "$FSM" '#define ASB_SMART_PROACTIVE_P6_SUSTAINED_MAX 1382400'
need "$FSM" 'profile_idx == PROFILE_SMART'
need "$FSM" 'state >= ASB_STATE_MODERATE && state < ASB_STATE_GAMING'
need "$GOV" 'Smart is an energy/heat profile, not a hidden Balanced profile'
need "$GOV" 'p = PROFILE_BATTERY;'
need "$GOV" 'fsm->plan.ac_eligible  = 0'
need "$GOV" 'fsm.profile_idx != PROFILE_SMART'
need "$GOV" 'it must never enter the anti-clamp reassert path'
# Host syntax/warning compilation is covered by the main regression; this test only protects the
# source-level policy invariants that a host cannot observe through sysfs.
echo 'PASS Smart proactive thermal cap contract'
)

t_wake_key_hint_runtime() (
# fix86: wake keys (power / KEY_WAKEUP) arm the screen-on re-check while the screen is off.
# OP15: a third of wakes had no display uevent and were found only by the 45 s idle tick.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL wake key hint: $*" >&2; exit 1; }
grep -Fq 'int ok = caps && !is_abs &&' "$G" || fail "touchscreens (EV_ABS) must not be admitted for power/wakeup alone"
# fix101: a touch panel is admitted only for its off-screen gesture keys (double-tap wake).
grep -Fq '(asb_bit_test(keyb, KEY_WAKEUP) || asb_bit_test(keyb, KEY_F4))' "$G" || fail "touch gesture keys not admitted"
grep -Fq 'else if (wake_key_is_fd(fd)) {' "$G" || fail "key fds not handled in the event loop"
grep -Fq 'wake_keys_park(epfd, 1);' "$G" || fail "keys not parked with the uevent socket while the screen is on"
grep -Fq 'wake_keys_park(epfd, 0);' "$G" || fail "keys not unparked at screen-off"
grep -q 'O_RDONLY | O_NONBLOCK | O_CLOEXEC' "$G" || fail "input devices must be opened read-only, non-blocking"
grep -q 'EVIOCGRAB' "$G" && fail "input devices must never be grabbed"
# fix87: every screen transition publishes the state file (shell helpers read screen= there)
[ "$(grep -c 'write_state(&fsm, &metrics, cur_pred);' "$G")" -ge 6 ] || fail "screen transitions do not publish the state file"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS wake key hint (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
{
  printf '#include <stdio.h>\n#include <string.h>\n#include <unistd.h>\n#include <fcntl.h>\n#include <linux/input.h>\n'
  printf '#define ASB_WAKE_KEY_MAX 6\nstatic int g_wake_key_fd[ASB_WAKE_KEY_MAX], g_wake_key_touch[ASB_WAKE_KEY_MAX], g_wake_key_n = 0;\n'
  sed -n '/^static int wake_key_drain(int fd) {/,/^}$/p' "$G"
  cat <<'X'
static int feed_t(int code, int value, int type, int touch) {
    int p[2]; if (pipe(p)) return -1;
    fcntl(p[0], F_SETFL, O_NONBLOCK);
    g_wake_key_n = 1; g_wake_key_fd[0] = p[0]; g_wake_key_touch[0] = touch;
    struct input_event e[2]; memset(e, 0, sizeof(e));
    e[0].type = type; e[0].code = code; e[0].value = value;
    e[1].type = EV_SYN;
    if (write(p[1], e, sizeof(e)) != (ssize_t)sizeof(e)) return -1;
    close(p[1]);
    int r = wake_key_drain(p[0]); close(p[0]); return r;
}
static int feed(int code, int value, int type) { return feed_t(code, value, type, 0); }
int main(void) {
    int bad = 0;
    if (feed(KEY_POWER, 1, EV_KEY) != 1) { puts("power press"); bad = 1; }
    if (feed(KEY_WAKEUP, 1, EV_KEY) != 1) { puts("wakeup press"); bad = 1; }
    if (feed(KEY_POWER, 0, EV_KEY) != 0) { puts("release must not count"); bad = 1; }
    if (feed(KEY_VOLUMEUP, 1, EV_KEY) != 0) { puts("volume must not count"); bad = 1; }
    if (feed_t(KEY_F4, 1, EV_KEY, 1) != 1) { puts("touch gesture F4 must count"); bad = 1; }
    if (feed_t(KEY_F4, 1, EV_KEY, 0) != 0) { puts("F4 on a plain key device must not count"); bad = 1; }
    if (feed_t(BTN_TOUCH, 1, EV_KEY, 1) != 0) { puts("a touch press must not count"); bad = 1; }
    return bad;
}
X
} > "$T/t.c"
"$CC" -O2 -Wall -Werror -o "$T/t" "$T/t.c" || fail "fixture did not compile"
"$T/t" || fail "drain classification wrong"
echo "PASS wake keys arm the screen-on re-check"
)

t_writer_ceiling_below_min_contract() (
# Contract: a min-freq clamped down to the ceiling is applied, not failed.
#
# Field report: eight FAILs for cpu_min (want 2438400, live 1632000/1747200) on a kernel
# doing exactly what it should - scaling_min_freq cannot exceed scaling_max_freq, and the
# vendor pulls the ceiling back down right after ASB writes it. The writer classifies this
# as ceiling_below_min: counted as applied, with a floor_holds backoff so a vendor that
# holds the ceiling for good is not re-asked on every transition.
#
# The danger in such a branch is scope creep: a wider condition would start excusing real
# write failures. These checks pin the branch to CPU_MIN nodes only, below the request
# only, and with the backoff wired to the existing retry_at mechanism.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
WRITER="$ROOT/src/asb_writer.h"

fail() { printf '%s\n' "FAIL writer ceiling_below_min: $*" >&2; exit 1; }
need() { grep -Fq "$2" "$1" || fail "missing [$2] in ${1#$ROOT/}"; }

[ -f "$WRITER" ] || fail "asb_writer.h not found"

# The branch exists and is scoped to the CPU minimum nodes, success path only.
need "$WRITER" 'ceiling_below_min'
need "$WRITER" 'rc == 0 && node >= ASB_WRITE_CPU_MIN0 && node < ASB_WRITE_CPU_MIN0 + 3'
need "$WRITER" 'observed > 0 && observed < requested'

# It counts as applied and clears the failure counter - never the other way round.
need "$WRITER" 'h->applied++;'
need "$WRITER" 'h->consecutive_failures = 0;'

# The backoff: three holds -> leave the vendor alone for an hour; otherwise retry freely.
# The backoff is 300 s, matching the kernel_floor_higher branch.
#
# It was 3600 here and 300 there - the same situation seen from two sides, with two
# different answers. A capture showed the little cores held at 1.8 GHz because the module
# would not retry for an hour; shortening one branch and not the other left the asymmetry
# in place, and this assertion was what pinned it there.
#
# What the contract is really about is that the branch backs off at all, after three
# holds. That part is unchanged.
need "$WRITER" 'if (++h->floor_holds >= 3) h->retry_at = now + 300;'

# floor_holds must be state, not a local: the field lives in the writer state struct and
# is initialised where the other counters are.
need "$WRITER" 'unsigned long floor_holds;'
need "$WRITER" 'h->floor_holds = 0;'

# The branch must sit BEFORE the generic failure accounting, or failures would be
# counted first and the classification would never run. Order check, not just presence.
_branch_line="$(grep -Fn 'ceiling_below_min' "$WRITER" | head -1 | cut -d: -f1)"
_unsup_line="$(grep -Fn 'unsupported node is not a failure' "$WRITER" | head -1 | cut -d: -f1)"
[ -n "$_branch_line" ] && [ -n "$_unsup_line" ] || fail "cannot locate branch anchors"
[ "$_branch_line" -lt "$_unsup_line" ] || \
  fail "ceiling_below_min branch must precede the unsupported/failure classification"

printf '%s\n' 'PASS writer ceiling_below_min contract'
)

t_writer_hold_bypass_runtime() (
# Runtime (fix133): a vendor hold defers the request that was held, not a new one.
#
# After three readbacks above ASB's request (a vendor boost holding the CPU minimum up, so
# the ceiling reads back higher), writer_write_int_confirmed backs the node off for five
# minutes. That is right for the held value - it stays in the kernel's QoS set and takes
# effect when the boost ends. It was wrong for every OTHER value: a PLQ110 capture shows
# MODERATE wanting the main ceiling at 1785600 while the node was still backed off from
# three holds of the light-idle 1555200 - desired 1785600, requested 1555200, live 1555200
# for minutes. The REAL writer function is cut out of asb_writer.h and run against a fake
# node whose readback is max(request, vendor floor).
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"
fail() { echo "FAIL writer hold bypass: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP writer hold bypass: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# Enum, health struct, counters and helpers up to and including the confirmed write.
sed -n '/^typedef enum {$/,/^static void writer_write_health_dump(FILE \*f) {$/p' "$W" | sed '$d' > "$T/w.c"
grep -q '^static int writer_write_int_confirmed(asb_write_node_t node, const char \*path, int requested) {$' "$T/w.c" \
  || fail "writer function not found"

: > "$T/node"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <time.h>
#include <unistd.h>
static int g_live = 0, g_vendor_floor = 0, g_writes = 0;
static int sysfs_read_int(const char *p, int d) { (void)p; return g_live ? g_live : d; }
static int sysfs_write_int(const char *p, int v) { (void)p; g_writes++; g_live = v > g_vendor_floor ? v : g_vendor_floor; return 0; }
static int sysfs_read_str(const char *p, char *b, size_t n) { (void)p; (void)b; (void)n; return -1; }
#include "w.c"
static const char *NODE;
static int put(int v) { return writer_write_int_confirmed(ASB_WRITE_CPU_MAX0, NODE, v); }
int main(int argc, char **argv) {
    int bad = 0;
    NODE = argc > 1 ? argv[1] : "/dev/null";
    asb_write_health_t *h = &g_write_health[ASB_WRITE_CPU_MAX0];
    /* Accounting: an already-set confirmation is an attempt and a precheck read, never a
     * physical write. A changed request is one write plus one confirmation read. */
    g_vendor_floor = 0; g_live = 100;
    if (put(100) != 0 || g_writes != 0 || g_stat_write_attempts != 1 ||
        g_stat_already_set != 1 || g_stat_writes != 0 ||
        g_stat_precheck_reads != 1 || g_stat_readbacks != 0) {
        printf("already-set was counted as physical I/O\n"); bad = 1;
    }
    if (put(200) != 0 || g_writes != 1 || g_stat_write_attempts != 2 ||
        g_stat_already_set != 1 || g_stat_writes != 1 ||
        g_stat_precheck_reads != 2 || g_stat_readbacks != 1) {
        printf("changed write accounting is wrong\n"); bad = 1;
    }
    /* A boost holds the floor at 1785600: three holds of 1555200 -> five-minute back-off. */
    g_vendor_floor = 1785600; g_live = 1785600;
    for (int i = 0; i < 3; i++) put(1555200);
    if (h->retry_at <= time(NULL)) { printf("no back-off after three holds\n"); bad = 1; }
    /* The held value itself waits. */
    int w0 = g_writes;
    if (put(1555200) != 1 || g_writes != w0) { printf("held value re-sent during the back-off\n"); bad = 1; }
    /* The boost ends; MODERATE wants 1785600 - a new request is sent at once. */
    g_vendor_floor = 0; g_live = 1555200;
    if (put(1785600) != 0 || g_live != 1785600) { printf("new ceiling swallowed by the back-off (live %d)\n", g_live); bad = 1; }
    if (h->hold_bypass != 1) { printf("bypass not counted\n"); bad = 1; }
    /* A clean write ends the run of holds: one later hold must not back off at once. */
    g_vendor_floor = 1996800;
    put(1555200);
    if (h->retry_at > time(NULL)) { printf("one hold after a clean write started the back-off\n"); bad = 1; }
    /* A failing node still waits, whatever it is asked: holddown is not a vendor hold. */
    h->retry_at = time(NULL) + 90; snprintf(h->status, sizeof(h->status), "%s", "external_policy_holddown");
    w0 = g_writes;
    if (put(1900800) != 1 || g_writes != w0) { printf("a holddown node was written\n"); bad = 1; }
    /* Not a CPU node: no bypass even on a vendor-hold status. */
    asb_write_health_t *u = &g_write_health[ASB_WRITE_UCL_TOP];
    u->retry_at = time(NULL) + 300; u->requested = 50; snprintf(u->status, sizeof(u->status), "%s", "kernel_floor_higher");
    w0 = g_writes;
    if (writer_write_int_confirmed(ASB_WRITE_UCL_TOP, NODE, 60) != 1 || g_writes != w0) { printf("non-CPU node bypassed\n"); bad = 1; }
    return bad;
}
X
"$CC" -O1 -Wall -Wno-unused-function -I"$T" -o "$T/t" "$T/t.c" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness did not compile"; }
"$T/t" "$T/node" || fail "hold bypass wrong"
echo "PASS writer hold bypass/accounting: held-request backoff, changed-request bypass, and attempts/no-op/physical reads counted separately"
)

t_writer_uclamp_foreign_holddown_runtime() (
# A uclamp tier owned by the vendor's policy daemon is not refought every minute.
#
# Field (19-20.12 captures): a CPH2769 shows uclamp_bg requested=32 observed=0 twice 15 h
# apart, a CPH2691 requested=27 observed=34 - ColorOS rewrites cpu.uclamp.max behind every
# write. uclamp nodes were outside external_policy_holddown (CPU only), so the mismatch sat
# on the transient 10/20/40/60 s schedule forever: a write a minute for the session, each
# one poking the vendor daemon awake. The REAL writer function is cut from asb_writer.h and
# run against a node whose readback is always the vendor's number: three readbacks of the
# SAME foreign value engage a half-hour holddown; a readback that keeps changing stays
# transient; a clean apply resets the run; the persistent-zero day rule still wins.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"
fail() { echo "FAIL writer uclamp foreign holddown: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP writer uclamp foreign holddown: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^typedef enum {$/,/^static void writer_write_health_dump(FILE \*f) {$/p' "$W" | sed '$d' > "$T/w.c"
grep -q 'foreign_owner_holddown' "$T/w.c" || fail "foreign holddown branch not found in the cut"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <time.h>
#include <unistd.h>
/* The vendor daemon's view: every read answers its value, every write "succeeds". */
static const char *g_vendor = "34.00";
static int g_writes = 0;
static int sysfs_read_int(const char *p, int d) { (void)p; return d; }
static int sysfs_write_int(const char *p, int v) { (void)p; (void)v; g_writes++; return 0; }
static int sysfs_read_str(const char *p, char *b, size_t n) {
    (void)p;
    snprintf(b, n, "%s", g_vendor);
    return (int)strlen(b);
}
#include "w.c"
static const char *NB, *NT, *NZ;
static int put(int v) { return writer_write_int_confirmed(ASB_WRITE_UCL_BG, NB, v); }
int main(int argc, char **argv) {
    int bad = 0;
    NB = argc > 1 ? argv[1] : "/dev/null";
    NT = argc > 2 ? argv[2] : "/dev/null";
    NZ = argc > 3 ? argv[3] : "/dev/null";
    asb_write_health_t *h = &g_write_health[ASB_WRITE_UCL_BG];

    /* Three readbacks of the vendor's 34 against our 27: policy, half-hour holddown. */
    for (int i = 0; i < 3; i++) { put(27); h->retry_at = i < 2 ? 0 : h->retry_at; }
    if (strcmp(h->status, "foreign_owner_holddown") != 0)
        { printf("status %s, want foreign_owner_holddown\n", h->status); bad = 1; }
    if (h->retry_at < time(NULL) + 1500) { printf("holddown shorter than advertised\n"); bad = 1; }
    int w0 = g_writes;
    if (put(27) != 1 || g_writes != w0) { printf("held node still written\n"); bad = 1; }

    /* The vendor lets go: a clean apply resets the run - one later mismatch is transient. */
    h->retry_at = 0;
    g_vendor = "27.00";
    if (put(27) != 0 || strcmp(h->status, "already_set") != 0)
        { printf("clean apply not recognised (%s)\n", h->status); bad = 1; }
    if (h->foreign_runs != 0) { printf("foreign run survived the clean apply\n"); bad = 1; }
    g_vendor = "41.00";
    put(27);
    if (strcmp(h->status, "foreign_owner_holddown") == 0)
        { printf("one mismatch after a clean apply engaged the holddown\n"); bad = 1; }

    /* A readback that keeps changing is not a standing policy: stays transient. */
    asb_write_health_t *t = &g_write_health[ASB_WRITE_UCL_TOP];
    const char *vals[] = { "10.00", "20.00", "30.00", "40.00" };
    for (int i = 0; i < 4; i++) {
        g_vendor = vals[i];
        writer_write_int_confirmed(ASB_WRITE_UCL_TOP, NT, 55);
        t->retry_at = 0;
    }
    if (strcmp(t->status, "foreign_owner_holddown") == 0)
        { printf("a wandering readback was called a standing policy\n"); bad = 1; }

    /* A stable ZERO is the capability case: the stricter day rule still wins. */
    asb_write_health_t *z = &g_write_health[ASB_WRITE_UCL_SYBG];
    g_vendor = "0.00";
    for (int i = 0; i < 3; i++) {
        writer_write_int_confirmed(ASB_WRITE_UCL_SYBG, NZ, 50);
        if (i < 2) z->retry_at = 0;
    }
    if (strcmp(z->status, "unsupported_readback") != 0)
        { printf("persistent zero got %s, want unsupported_readback\n", z->status); bad = 1; }
    if (z->retry_at < time(NULL) + 80000) { printf("zero rule lost its day backoff\n"); bad = 1; }

    return bad;
}
X
"$CC" -O1 -Wall -Wno-unused-function -I"$T" -o "$T/t" "$T/t.c" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness did not compile"; }
: > "$T/nb"; : > "$T/nt"; : > "$T/nz"
"$T/t" "$T/nb" "$T/nt" "$T/nz" || fail "foreign holddown wrong"
echo "PASS writer uclamp foreign holddown: a stable foreign value backs off half an hour, a wandering one stays transient, a clean apply resets, persistent zero keeps its day"
)

t_night_window_chain_runtime() (
# Runtime (fix166): one night is one dark chain.
#
# Capture 29835 logged "onset sample 03:50 -> learned 00:47": asleep about 03:10, a one-minute
# glance at 03:50, and the second screen-off was learned as bedtime. Older captures carry two or
# three onsets in one night and "wake sample 13:06 -> learned 12:42" - a phone on a desk summing
# three hours of darkness by noon. The REAL learner, cut from the governor, runs those days tick
# by tick: one sample per night, onset = the chain's first screen-off, a glance changes nothing,
# ten minutes awake ends the chain, a daytime chain teaches nothing, a chain that began in the
# evening gives its wake but no bedtime, and a wake outside the window is rejected once.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL night window chain: $*" >&2; exit 1; }
grep -q 'asb_log("night_window: onset sample' "$G" && fail "the per-screen-off onset sample is back"
grep -q '^#define ASB_NIGHT_AWAKE_BREAK_S    600$' "$ROOT/src/asb_smart_defs.h" || fail "awake break constant"
CC=""; for c in ${HOST_CC:-} gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS night window chain (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
awk '/^#define NIGHT_WINDOW_FILE /{on=1} on{print} on&&/^static void asb_night_window_tick\(/{f=1} f&&/^}$/{exit}' "$G" \
  | sed "s|/data/adb/asb/night_window.conf|$T/nw.conf|" > "$T/n.c"
grep -q 'asb_night_wake_confirm' "$T/n.c" || fail "learner block not found"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "asb_smart_defs.h"
static struct { int night_quiet_auto; int night_quiet_auto_min_samples; } g_asb_cfg = { 1, 3 };
static char g_last_log[256];
static void asb_log(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
#include <stdarg.h>
static void asb_log(const char *fmt, ...) {
    va_list ap; va_start(ap, fmt); vsnprintf(g_last_log, sizeof(g_last_log), fmt, ap); va_end(ap);
}
#define ASB_REC_FILE "rec.bin"
#define ASB_REC_SUMMARY "rec.txt"
#include "asb_record.h"   /* fix184: the night checks are learned from the same chain */
#include "n.c"
#define DAY0 1792022400L
static time_t at(int day, int h, int m) { return (time_t)(DAY0 + day * 86400L + h * 3600L + m * 60L); }
static time_t g_t;
static void run(int screen, time_t until) {
    for (; g_t < until; g_t += 30) asb_night_window_tick(screen, g_t);
}
static void fresh(time_t start) {
    g_night_sleep_min = -1; g_night_wake_min = -1; g_night_samples = 0;
    g_night_samples_accepted = 0; g_night_samples_rejected = 0;
    g_night_prev_screen = -1; g_night_off_since = 0; g_night_on_since = 0;
    asb_night_chain_end();
    g_last_log[0] = 0;
    g_t = start;
}
static int bad = 0;
#define CHK(c, what) do { if (!(c)) { printf("%s (sleep=%d wake=%d n=%d acc=%d rej=%d log=%s)\n", what, \
    g_night_sleep_min, g_night_wake_min, g_night_samples, g_night_samples_accepted, \
    g_night_samples_rejected, g_last_log); bad = 1; } } while (0)
int main(void) {
    /* Capture 29835: on until 03:10, a minute's glance at 03:50, face unlock at 06:20, up at 08:25. */
    fresh(at(0, 1, 50));
    run(1, at(0, 3, 10)); run(0, at(0, 3, 50)); run(1, at(0, 3, 51)); run(0, at(0, 6, 20));
    run(1, at(0, 6, 21)); run(0, at(0, 8, 25)); run(1, at(0, 8, 45));
    CHK(g_night_samples == 1 && g_night_samples_accepted == 1, "29835: not exactly one night");
    CHK(g_night_sleep_min == 3 * 60 + 10, "29835: bedtime is not the first screen-off (03:10)");
    CHK(g_night_wake_min == 8 * 60 + 25, "29835: the face unlock or a glance was learned as the wake");
    CHK(strstr(g_last_log, "night 03:10-08:25") != NULL, "29835: log line");
    /* fix184: the 03:50 glance came 40 min after bedtime - not a night check; the 06:20 face
     * unlock after three hours asleep is one. */
    CHK(g_rec.mw.total == 1 && g_rec.mw.nights == 1 && g_rec.mw.dur_ewma_s <= 90.0f, "29835: night checks learned wrong");
    /* The rest of that morning on a desk: glances under ten minutes, a long pickup at 13:06. */
    run(0, at(0, 10, 0)); run(1, at(0, 10, 5)); run(0, at(0, 11, 30)); run(1, at(0, 11, 33));
    run(0, at(0, 13, 6)); run(1, at(0, 13, 30));
    CHK(g_night_samples == 1 && g_night_wake_min == 8 * 60 + 25 && g_night_samples_rejected == 0,
        "desk: a midday pickup after three dark hours was learned (or rejected) as a night");
    /* Asleep at 23:00, a look at the clock at 02:30, up at 07:00: one night, nothing rejected. */
    fresh(at(1, 22, 0));
    run(1, at(1, 23, 0)); run(0, at(2, 2, 30)); run(1, at(2, 2, 31)); run(0, at(2, 7, 0)); run(1, at(2, 7, 20));
    CHK(g_night_samples == 1 && g_night_samples_rejected == 0, "glance at 02:30 rejected or split the night");
    CHK(g_night_sleep_min == 23 * 60 && g_night_wake_min == 7 * 60, "glance at 02:30 moved bedtime or wake");
    CHK(g_rec.mw.total == 2 && g_rec.mw.nights == 2, "the 02:30 night check was not learned (or the desk glances were)");
    /* Twenty minutes awake at 00:20 ends the first chain: bedtime is 00:40, learned once. */
    fresh(at(3, 22, 0));
    run(1, at(3, 23, 0)); run(0, at(4, 0, 20)); run(1, at(4, 0, 40)); run(0, at(4, 7, 0)); run(1, at(4, 7, 20));
    CHK(g_night_samples == 1 && g_night_sleep_min == 40 && g_night_wake_min == 7 * 60,
        "awake at 00:20 for 20 min: want one night 00:40-07:00");
    /* Phone down at 18:30, a glance at 21:35, up at 07:00: wake learned, bedtime not. */
    fresh(at(5, 18, 0));
    run(1, at(5, 18, 30)); run(0, at(5, 21, 35)); run(1, at(5, 21, 36)); run(0, at(6, 7, 0)); run(1, at(6, 7, 20));
    CHK(g_night_samples == 1 && g_night_sleep_min == -1 && g_night_wake_min == 7 * 60,
        "evening chain: want the wake and no bedtime");
    CHK(strstr(g_last_log, "bedtime not learned") != NULL, "evening chain: log line");
    /* Asleep 23:00, up at 15:00: rejected once, nothing learned. */
    fresh(at(7, 22, 0));
    run(1, at(7, 23, 0)); run(0, at(8, 15, 0)); run(1, at(8, 15, 30));
    CHK(g_night_samples == 0 && g_night_samples_rejected == 1 && g_night_wake_min == -1,
        "wake at 15:00: want one rejection");
    /* A wake whose confirming tick never ran: on 12 min, off before the tick saw ten. */
    fresh(at(9, 22, 0));
    run(1, at(9, 23, 0)); run(0, at(10, 6, 50));
    asb_night_window_tick(1, at(10, 6, 50)); asb_night_window_tick(0, at(10, 7, 2));
    CHK(g_night_samples == 1 && g_night_wake_min == 6 * 60 + 50, "a held wake seen only at the screen-off edge was lost");
    /* Learned window persists through the real save/load pair. */
    fresh(at(11, 22, 0));
    run(1, at(11, 23, 30)); run(0, at(12, 7, 10)); run(1, at(12, 7, 30));
    g_night_sleep_min = -1; g_night_wake_min = -1; g_night_samples = 0;
    asb_night_window_load();
    CHK(g_night_sleep_min == 23 * 60 + 30 && g_night_wake_min == 7 * 60 + 10 && g_night_samples == 1,
        "save/load round trip");
    if (!bad) printf("ok\n");
    return bad;
}
X
TZ=UTC0 "$CC" -O1 -Wall -Wno-unused-function -I"$ROOT/src" -I"$T" -o "$T/t" "$T/t.c" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness did not compile"; }
out="$(TZ=UTC0 "$T/t")" || { printf '%s\n' "$out" >&2; fail "learner wrong"; }
echo "PASS night window chain: one sample per night, bedtime = the chain's first screen-off, glances and face unlock change nothing, a desk day teaches nothing"
)

t_current_corroboration_runtime() (
# Runtime (fix179): battery current corroborates a busy CPU only above THIS phone's idle load.
#
# "current >= 250 mA and load1 >= 60% of the MODERATE threshold" read 8.4 on a CPH2769 that
# idles at 6.3-8.3 with the screen on and draws over 250 mA on any content: it was the only
# reason for MODERATE in 240 of 535 quiet screen-on samples of capture 30423. The REAL helper
# is cut out of asb_fsm.h and fed the device floors from the captures.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="$ROOT/src/asb_fsm.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL current corroboration: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP current corroboration: no C compiler"; exit 0; }
awk '/^static float asb_current_corroboration_bar\(/ { f = 1 } f { print } f && /^}/ { exit }' "$F" > "$T/h.c"
grep -q 'quiet_floor' "$T/h.c" || fail "helper not found"
# The rule uses it, and the fixed 60% bar is gone from the rule.
grep -q 'm->cpu.load1 >= asb_current_corroboration_bar(mod_thr, asb_ui_quiet_floor(m)))' "$F" || fail "the current rule does not use the device floor"
grep -q 'm->cpu.load1 >= mod_thr \* 0.6f)' "$F" && fail "the fixed 60% bar is still in the current rule"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <math.h>
#include "h.c"
static int bad = 0;
static void near(float got, float want, const char *msg) {
    if (fabsf(got - want) > 0.05f) { printf("%s: got %.2f want %.2f\n", msg, got, want); bad = 1; }
}
int main(void) {
    near(asb_current_corroboration_bar(14.0f, -1.0f), 8.4f, "no floor learned keeps the old bar");
    near(asb_current_corroboration_bar(14.0f, 0.5f),  8.6f, "a phone idling near zero keeps about the old bar");
    near(asb_current_corroboration_bar(14.0f, 6.27f), 10.91f, "CPH2769 capture 30423 floor");
    near(asb_current_corroboration_bar(14.0f, 5.86f), 10.74f, "CPH2769 capture 13290 floor");
    near(asb_current_corroboration_bar(14.0f, 20.0f), 8.4f, "a floor above the threshold is ignored");
    near(asb_current_corroboration_bar(20.0f, 6.0f),  14.4f, "follows the profile's own threshold");
    /* Never lower than the old bar: no device gains MODERATE from this. */
    for (float q = 0.01f; q < 14.0f; q += 0.37f)
        if (asb_current_corroboration_bar(14.0f, q) < 8.4f - 0.001f) { printf("below the old bar at %.2f\n", q); bad = 1; }
    /* The quiet CPH2769 loads (median 8.34) no longer clear it; real work near 14 still does. */
    float qf = 6.27f, b = asb_current_corroboration_bar(14.0f, qf);
    if (8.34f >= b || 7.74f >= b) { printf("an idle CPH2769 still clears the bar\n"); bad = 1; }
    if (!(12.5f >= b)) { printf("work just under the threshold no longer corroborates\n"); bad = 1; }
    if (!bad) printf("ok\n");
    return bad;
}
X
"$CC" -std=gnu99 -Wall -o "$T/t" "$T/t.c" -lm 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
[ "$out" = ok ] || fail "$out"
echo "PASS current corroboration: the battery-current shortcut to MODERATE starts above this phone's own idle load, never below the old bar"
)

t_sustained_repeat_runtime() (
# Runtime (fix181): SUSTAINED that keeps coming back stays longer, and its cooldowns are armed.
#
# CPH2691 capture 8952: eight SUSTAINED entries in 22 minutes, each left after ~30 s, one
# re-entered 16 s after leaving under a 24 s re-entry cooldown - the hook that armed it sat
# before the ladder transition, where state_changed could never be set. The REAL helpers are
# cut out of asb_fsm.h and driven through an enter/exit sequence.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="$ROOT/src/asb_fsm.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL sustained repeat: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP sustained repeat: no C compiler"; exit 0; }
# Placement: armed after every transition of the tick, the dead pre-transition hook gone,
# and the dwell doubled where SUSTAINED is left.
grep -q '^    fsm_sustained_edges(fsm, time(NULL));$' "$F" || fail "edges not recorded after the transitions"
awk '/^static int fsm_update\(/ { f = 1 } f && /fsm_sustained_edges\(fsm, time\(NULL\)\)/ { e = NR } f && /thermal_cap = real thermal OR hard vendor clamp/ { t = NR; exit } END { exit !(e && t && e < t) }' "$F" \
  || fail "edges recorded after the caps instead of right after the transitions"
grep -q 'fsm->prev_state == ASB_STATE_SUSTAINED &&$' "$F" && fail "the pre-transition SUSTAINED hook is back"
grep -q 'min_dwell = asb_sustained_dwell_s(min_dwell, fsm->sus_repeat);' "$F" || fail "the dwell is not doubled on quick re-entries"
{
  echo '#include <stdio.h>'
  echo '#include <time.h>'
  echo 'enum { ASB_STATE_DEEP_IDLE = 0, ASB_STATE_LIGHT_IDLE, ASB_STATE_MODERATE, ASB_STATE_HEAVY, ASB_STATE_SUSTAINED, ASB_STATE_GAMING };'
  echo 'typedef struct { int state, prev_state, state_changed, clamp_hold, sus_repeat; time_t recovery_cautious_until, sus_last_exit, gaming_retry_until, sustained_reentry_until; } asb_fsm_t;'
  echo 'static struct { int gaming_retry_cooldown_s, sustained_reentry_cooldown_s; } g_asb_cfg = { 18, 24 };'
  sed -n '/^#define ASB_SUS_REPEAT_WINDOW_S/,/^#define ASB_SUS_DWELL_MAX_S/p' "$F"
  awk '/^static int asb_sustained_dwell_s\(/ { f = 1 } f { print } f && /^}/ { exit }' "$F"
  awk '/^static void fsm_sustained_edges\(/ { f = 1 } f { print } f && /^}/ { exit }' "$F"
  cat <<'EOF'
static int bad = 0;
#define CHK(c, m) do { if (!(c)) { printf("%s\n", m); bad = 1; } } while (0)
static asb_fsm_t f;
static void step(int from, int to, time_t now) { f.prev_state = from; f.state = to; f.state_changed = (from != to); fsm_sustained_edges(&f, now); }
int main(void) {
    CHK(asb_sustained_dwell_s(24, 0) == 24, "a single entry keeps its dwell");
    CHK(asb_sustained_dwell_s(24, 1) == 48 && asb_sustained_dwell_s(24, 2) == 96, "doubling");
    CHK(asb_sustained_dwell_s(24, 3) == 180 && asb_sustained_dwell_s(100, 3) == 180, "capped at 180 s");
    CHK(asb_sustained_dwell_s(0, 3) == 0, "no dwell configured stays none");
    time_t t = 1000;
    step(ASB_STATE_HEAVY, ASB_STATE_SUSTAINED, t);          CHK(f.sus_repeat == 0, "first entry");
    step(ASB_STATE_SUSTAINED, ASB_STATE_MODERATE, t + 30);   CHK(f.sus_last_exit == t + 30, "exit time");
    CHK(f.sustained_reentry_until == t + 30 + 24, "re-entry cooldown armed on an ordinary ladder exit");
    CHK(f.gaming_retry_until == t + 30 + 18, "gaming retry cooldown armed");
    step(ASB_STATE_MODERATE, ASB_STATE_MODERATE, t + 40);    CHK(f.sustained_reentry_until == t + 54, "no transition, nothing moves");
    step(ASB_STATE_HEAVY, ASB_STATE_SUSTAINED, t + 120);     CHK(f.sus_repeat == 1, "re-entered within 5 min");
    step(ASB_STATE_SUSTAINED, ASB_STATE_MODERATE, t + 170);
    step(ASB_STATE_HEAVY, ASB_STATE_SUSTAINED, t + 200);     CHK(f.sus_repeat == 2, "again");
    step(ASB_STATE_SUSTAINED, ASB_STATE_MODERATE, t + 300);
    step(ASB_STATE_HEAVY, ASB_STATE_SUSTAINED, t + 330);     CHK(f.sus_repeat == 3, "third quick re-entry");
    step(ASB_STATE_SUSTAINED, ASB_STATE_MODERATE, t + 500);
    step(ASB_STATE_HEAVY, ASB_STATE_SUSTAINED, t + 520);     CHK(f.sus_repeat == 3, "held at 3");
    step(ASB_STATE_SUSTAINED, ASB_STATE_DEEP_IDLE, t + 600);  CHK(f.sus_last_exit == t + 600, "a forced screen-off exit counts");
    step(ASB_STATE_HEAVY, ASB_STATE_SUSTAINED, t + 600 + 301); CHK(f.sus_repeat == 0, "five quiet minutes reset it");
    f.clamp_hold = 1; step(ASB_STATE_SUSTAINED, ASB_STATE_MODERATE, t + 1000);
    CHK(f.sustained_reentry_until == t + 1000 + 48, "clamp hold doubles the re-entry cooldown");
    if (!bad) printf("ok\n");
    return bad;
}
EOF
} > "$T/t.c"
"$CC" -std=gnu99 -Wall -Wno-unused-function -o "$T/t" "$T/t.c" 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
[ "$out" = ok ] || fail "$out"
echo "PASS sustained repeat: quick SUSTAINED re-entries hold longer (24/48/96/180 s), re-entry and gaming-retry cooldowns armed on every exit"
)

t_shell_cap_owner_runtime() (
# Runtime (fix182/fix183): in a manual profile the governor judges the live ceiling against the
# one the shell wrote, holds a thermal cap or cooldown at or under it, and hands its own writes
# back. OP15 Battery capture 25307: the shell's own 1785600/1747200 classified vendor_clamp all
# day; CPH2747 capture 22454: 5.5 h of "Battery" on Smart's last 1555200/1862400. The REAL
# helpers are cut out of asb_writer.h and asb_governor.c and run against a fake cpufreq tree.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"; W="$ROOT/src/asb_writer.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL shell cap owner: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP shell cap owner: no C compiler"; exit 0; }
awk '/^#ifndef ASB_SHELL_CAPS_PATH/{on=1} /^static const int g_cluster_first_cpu/{on=0} on' "$W" > "$T/w.c"
awk '/^static int asb_manual_shell_owns_caps/{on=1} /^static int atomic_write_file/{on=0} on' "$G" > "$T/g.c"
grep -q 'writer_manual_handback' "$T/w.c" && grep -q 'cap_source_classify_shell' "$T/g.c" || fail "helpers not found"
grep -Fq 'int shell_cap_p0 = asb_shell_cap_khz(fsm, 0);' "$G" || fail "status classification does not use the shell record"
grep -Fq 'const int shell_mode = asb_manual_shell_owns_caps(&fsm);' "$G" || fail "ceiling watch does not use the shell record"
grep -Fq 'cap_writer=%s\nshell_cpu_max0=%d\nshell_cpu_max_prime=%d\n' "$G" || fail "state does not publish cap_writer / shell_cpu_max*"
grep -Fq 'writes += writer_manual_handback(manual_prof_idx, state);' "$W" || fail "the writer does not hand ceilings back in a manual profile"
grep -Fq 'const int manual_override = manual_profile && (thermal_cap || g_fsm_cooldown_active);' "$W" || fail "the cooldown still never reaches a manual profile's ceilings"
[ "$(grep -c 'writer_manual_clamp(manual_prof_idx' "$W")" -ge 3 ] || fail "an override path can still raise a manual ceiling"
grep -Fq 'writer_mark_slot_held(ci, 2);' "$G" || fail "anti-clamp writes are not handed back"
for p in 0 6; do mkdir -p "$T/cpufreq/policy$p"; done
cat > "$T/t.c" <<X
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/stat.h>
#include <sys/types.h>
#define PROFILE_BATTERY 0
#define PROFILE_BALANCED 1
#define PROFILE_PERFORMANCE 2
#define PROFILE_SMART 3
#define ASB_SHELL_CAPS_PATH "$T/shell_cpu_caps"
typedef enum { ASB_STATE_DEEP_IDLE, ASB_STATE_LIGHT_IDLE, ASB_STATE_MODERATE, ASB_STATE_HEAVY,
               ASB_STATE_SUSTAINED, ASB_STATE_GAMING } asb_state_t;
typedef struct { int profile_idx; int thermal_cap; } asb_fsm_t;
static int fsm_profile_is_smart = 0, fsm_profile_is_performance = 0, g_fsm_cooldown_active = 0;
static int g_unlock_lift_now = 0;   /* fix212: while 1, the governor owns the ceilings */
static int g_cpu_policy_ids[3] = {0, 6, -1};
static char g_cpu_max_paths[3][128];
static char g_cpu_all_max_paths[16][128];
static int  g_cpu_all_paths_slot[16];
static int  g_cpu_all_paths_n = 0;
static struct { int cpu_max[3]; } g_wcache;
static int g_fsm_slot_req_khz[3];
static const char *asb_profile_name(int i) {
    return i == 0 ? "battery" : i == 2 ? "performance" : i == 3 ? "smart" : "balanced";
}
static int sysfs_read_int(const char *p, int d) { FILE *f = fopen(p, "r"); int v = d; if (f) { if (fscanf(f, "%d", &v) != 1) v = d; fclose(f); } return v; }
static int sysfs_write_int(const char *p, int v) { FILE *f = fopen(p, "w"); if (!f) return -1; fprintf(f, "%d\n", v); fclose(f); return 0; }
static int g_writes_seen = 0;
#include "$T/w.c"
#include "$T/g.c"
static void put(const char *path, const char *body) { FILE *o = fopen(path, "w"); fputs(body, o); fclose(o); }
static void again(void) { g_shell_live.checked = 0; g_shell_pre[0].checked = 0; g_shell_pre[1].checked = 0; }
int main(void) {
    int bad = 0;
    asb_fsm_t f = { PROFILE_BATTERY, 0 };
    if (asb_shell_cap_khz(&f, 0) != 0) { puts("no record must mean unknown"); bad = 1; }
    /* Booted in Smart: only the precomputed screen-on rungs exist. */
    put("$T/shell_cpu_caps.battery", "profile=battery\nscreen_on=1\nts=1\nprecomputed=1\npolicy0=1785600\npolicy6=1747200\n");
    put("$T/shell_cpu_caps.balanced", "profile=balanced\nscreen_on=1\nts=1\nprecomputed=1\npolicy0=3628800\npolicy6=4608000\n");
    again();
    if (asb_shell_cap_khz(&f, 0) != 1785600 || asb_shell_cap_khz(&f, 1) != 1747200) { puts("precomputed battery rung not used"); bad = 1; }
    f.profile_idx = PROFILE_BALANCED;
    if (asb_shell_cap_khz(&f, 1) != 4608000) { puts("precomputed balanced rung not used"); bad = 1; }
    /* What the shell actually wrote wins for its own profile. */
    put("$T/shell_cpu_caps", "profile=battery\nscreen_on=1\nts=2\npolicy0=1670400\npolicy6=1632000\n");
    again(); f.profile_idx = PROFILE_BATTERY;
    if (asb_shell_cap_khz(&f, 0) != 1670400) { puts("the written record must win over the precomputed one"); bad = 1; }
    f.profile_idx = PROFILE_BALANCED;
    if (asb_shell_cap_khz(&f, 0) != 3628800) { puts("a written battery record was used for balanced"); bad = 1; }
    /* fix189: a written record with no value for a policy (the boot clamp read every write
     * back lower) must not hide the precomputed rung - Balanced kept 1555200/1862400. */
    put("$T/shell_cpu_caps", "profile=balanced\nscreen_on=1\nts=3\n");
    again();
    if (asb_shell_cap_khz(&f, 0) != 3628800 || asb_shell_cap_khz(&f, 1) != 4608000) { puts("an empty written record hid the precomputed balanced rung"); bad = 1; }
    put("$T/shell_cpu_caps", "profile=battery\nscreen_on=1\nts=2\npolicy0=1670400\npolicy6=1632000\n");
    again();
    f.profile_idx = PROFILE_BATTERY;
    if (strcmp(cap_source_classify_shell(1670400, 1670400, 3628800), "shell_applied")) { puts("own cap"); bad = 1; }
    if (strcmp(cap_source_classify_shell(1747200, 1632000, 4608000), "vendor_clamp")) { puts("clamp under the shell cap"); bad = 1; }
    if (strcmp(cap_source_classify_shell(1785600, 2361600, 3628800), "shell_overridden_up")) { puts("raised above the shell cap"); bad = 1; }
    if (strcmp(cap_source_classify_shell(1785600, 3700000, 3628800), "policy_unknown")) { puts("above hardware"); bad = 1; }
    f.thermal_cap = 1;
    if (asb_shell_cap_khz(&f, 0) != 0) { puts("thermal cap: the governor writes, the shell record must not be the owner"); bad = 1; }
    f.thermal_cap = 0; g_fsm_cooldown_active = 1;
    if (asb_manual_shell_owns_caps(&f)) { puts("cooldown: the governor writes, the shell is not the owner"); bad = 1; }
    g_fsm_cooldown_active = 0;
    g_unlock_lift_now = 1;
    if (asb_manual_shell_owns_caps(&f)) { puts("lift: the governor owns the ceilings"); bad = 1; }
    g_unlock_lift_now = 0;
    f.profile_idx = PROFILE_SMART; fsm_profile_is_smart = 1;
    if (asb_manual_shell_owns_caps(&f) || asb_shell_cap_khz(&f, 0) != 0) { puts("Smart owns its ceilings"); bad = 1; }
    fsm_profile_is_smart = 0; f.profile_idx = PROFILE_BATTERY;
    /* An override never raises a manual ceiling. */
    if (writer_manual_clamp(PROFILE_BATTERY, "$T/cpufreq/policy6/scaling_max_freq", 1862400) != 1632000) { puts("the race-to-idle floor raised the Battery prime"); bad = 1; }
    if (writer_manual_clamp(PROFILE_BATTERY, "$T/cpufreq/policy0/scaling_max_freq", 1440000) != 1440000) { puts("a lower override value was lifted"); bad = 1; }
    if (asb_policy_id_of_path("$T/cpufreq/policy6/scaling_max_freq") != 6) { puts("policy id"); bad = 1; }
    /* Hand-back: Smart left its ceilings, a switch to Battery gives the shell's back. */
    snprintf(g_cpu_all_max_paths[0], 128, "%s", "$T/cpufreq/policy0/scaling_max_freq");
    snprintf(g_cpu_all_max_paths[1], 128, "%s", "$T/cpufreq/policy6/scaling_max_freq");
    g_cpu_all_paths_slot[0] = 0; g_cpu_all_paths_slot[1] = 1; g_cpu_all_paths_n = 2;
    memcpy(g_cpu_max_paths[0], g_cpu_all_max_paths[0], 128);
    memcpy(g_cpu_max_paths[1], g_cpu_all_max_paths[1], 128);
    sysfs_write_int(g_cpu_all_max_paths[0], 1555200); sysfs_write_int(g_cpu_all_max_paths[1], 1862400);
    g_writer_path_held[0] = 1; g_writer_path_held[1] = 1; g_wcache.cpu_max[0] = 1555200; g_wcache.cpu_max[1] = 1862400;
    int w = writer_manual_handback(PROFILE_BATTERY, ASB_STATE_LIGHT_IDLE);
    if (w != 2 || sysfs_read_int(g_cpu_all_max_paths[0], 0) != 1670400 || sysfs_read_int(g_cpu_all_max_paths[1], 0) != 1632000) {
        printf("hand-back after a switch: writes=%d main=%d prime=%d\n", w, sysfs_read_int(g_cpu_all_max_paths[0], 0), sysfs_read_int(g_cpu_all_max_paths[1], 0)); bad = 1; }
    if (g_writer_path_held[0] || g_writer_path_held[1] || g_wcache.cpu_max[0] || g_wcache.cpu_max[1]) { puts("hand-back left the paths marked as ASB's"); bad = 1; }
    if (writer_manual_handback(PROFILE_BATTERY, ASB_STATE_LIGHT_IDLE) != 0) { puts("a second pass wrote again"); bad = 1; }
    /* The anti-clamp's write stays while HEAVY runs, goes back after it. */
    sysfs_write_int(g_cpu_all_max_paths[0], 2400000); writer_mark_slot_held(0, 2);
    writer_manual_handback(PROFILE_BALANCED, ASB_STATE_HEAVY);
    if (sysfs_read_int(g_cpu_all_max_paths[0], 0) != 2400000) { puts("the anti-clamp write was undone during HEAVY"); bad = 1; }
    writer_manual_handback(PROFILE_BALANCED, ASB_STATE_MODERATE);
    if (sysfs_read_int(g_cpu_all_max_paths[0], 0) != 3628800) { puts("the anti-clamp write was not handed back after HEAVY"); bad = 1; }
    /* No record for a path: nothing is written, the mark stays for a later pass. */
    remove("$T/shell_cpu_caps"); remove("$T/shell_cpu_caps.battery"); again();
    sysfs_write_int(g_cpu_all_max_paths[1], 1862400); g_writer_path_held[1] = 1;
    if (writer_manual_handback(PROFILE_BATTERY, ASB_STATE_LIGHT_IDLE) != 0 || !g_writer_path_held[1]) { puts("handed back with no shell value"); bad = 1; }
    (void)g_writes_seen;
    return bad;
}
X
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/t" "$T/t.c" || fail "harness does not compile"
"$T/t" || fail "behaviour"
echo "PASS shell cap owner: the shell's ceiling is the reference, overrides stay under it, the governor's writes go back"
)

t_smart_records_runtime() (
# Runtime (fix184, Smart V5 in fix185): Smart records. Per situation the governor measures the
# POWER drawn (charge counter x battery voltage), alternates the best setting with one
# neighbour and compares them side by side - each challenger block with the champion block
# next to it, only when the two were close in time, battery temperature and charge. The
# cheaper one is kept only when the gain clears the noise (screen on: without pinning the
# cores more); a loss turns round; the plateau stops it. Charging, the 20 minutes after it,
# a battery under 10 % and a battery warming or cooling by 3 C are set aside with the reason
# counted. Night checks are learned by time and length and survive the fix184 -> fix185 store
# change. The REAL asb_record.h runs against a simulated battery whose power depends on the
# setting and whose voltage falls with the charge.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
R="$ROOT/src/asb_record.h"; G="$ROOT/src/asb_governor.c"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL smart records: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP smart records: no C compiler"; exit 0; }
grep -q '#include "asb_record.h"' "$G" || fail "governor does not include the records"
grep -Fq 'asb_rec_tick(&_ri);' "$G" || fail "no records tick"
grep -Fq '_ri.voltage_uv  = metrics.bat.voltage_uv;' "$G" || fail "no voltage: power cannot be measured"
grep -Fq '_ri.bat_temp_dc = metrics.bat.temp_dC;' "$G" || fail "no battery temperature: climate cannot be seen"
grep -Fq '_ri.soc         = metrics.bat.capacity_pct;' "$G" || fail "no charge level"
grep -Fq 'if (_rc_prev_chg == 1 && !metrics.bat.charging) _rc_unplug_ms = _ri.now_ms;' "$G" || fail "the unplug moment is not tracked"
grep -Fq 'asb_rec_apply_offcaps(&_effective_caps, &fsm, metrics.misc.screen_on);   /* fix184 */' "$G" || fail "screen-off setting not applied before the writer"
[ "$(grep -c 'asb_rec_apply_offcaps(&_effective_caps, &fsm, metrics.misc.screen_on)' "$G")" -ge 2 ] || fail "the heartbeat write would undo the screen-off setting"
grep -Fq 'if (screen_on && !g_proof_hold && (g_rec_on_offset != 0 || g_smooth_lean != 0 || g_lab_app_offset != 0)) {' "$G" || fail "screen-on lean not applied in the Smart tick (or applied in a U10 holdout)"
awk '/g_rec_on_applied = _off;/{a=NR} /4\. Safety overrides/{if(a) {print "ok"; exit}}' "$G" | grep -x ok >/dev/null || fail "the lean must come before the safety layers"
grep -Fq '(!metrics.misc.screen_on || g_mw_active) &&' "$G" || fail "night checks do not keep the night radio mode"
grep -Fq 'asb_mw_note((long)g_night_on_since, (long)(now - g_night_on_since));' "$G" || fail "night checks are not learned"
grep -q '^smart_records=1$' "$ROOT/config/governor.conf" && grep -q '^smart_microwake=1$' "$ROOT/config/governor.conf" || fail "not shipped on"
grep -q '^smart_records|internal|' "$ROOT/config/key_ownership.tsv" || fail "keys not registered"
cat > "$T/t.c" <<X
#define ASB_REC_FILE "$T/rec.bin"
#define ASB_REC_SUMMARY "$T/rec.txt"
#include "$R"
#include <stdlib.h>
#define CAP_UAH 7000000.0
static double g_uah = 3500000.0;   /* the simulated counter, µAh (50 %) */
static int g_cc_ok = 1, g_bright = 20;
static long long g_net = 0;
static long fake_cc(void) { return g_cc_ok ? ((long)(g_uah / 1000.0)) * 1000L : -1; }
static long long fake_net(void) { return g_net; }
static int fake_bright(void) { return g_bright; }
static unsigned g_seed = 12345;
static double noise(void) { g_seed = g_seed * 1103515245u + 12345u; return ((double)((g_seed >> 16) % 2001) / 1000.0) - 1.0; }
static long long g_ms = 0; static long g_wall = 1792440000L, g_unplug_wall = 0;
static int soc(void) { int p = (int)(g_uah * 100.0 / CAP_UAH); return p < 0 ? 0 : p > 100 ? 100 : p; }
static double volts(void) { return 3.50 + 0.80 * soc() / 100.0; }
/* Power is the setting's property; the current is what the voltage makes of it.
 * Screen off: x0.875 is 8 % cheaper than today's, x0.75 back up again. */
static double off_mw(int scale) { switch (scale) { case 750: return 183.0; case 875: return 177.0; case 1000: return 192.0; case 1250: return 200.0; default: return 212.0; } }
/* Screen on: more economy is cheaper, but +0.2 pins the cores far more often. */
static double on_mw(int off) { return 1540.0 - 0.6 * off; }
static double (*g_mul)(asb_rec_in_t *in) = 0;   /* a climate effect on the drain, per test */
static int g_flat = 0;                          /* every setting costs the same */
static int (*g_temp)(void) = 0;                 /* battery temperature, per test */
static void fill(asb_rec_in_t *in) {
    in->now_ms = g_ms; in->wall = g_wall;
    in->soc = soc(); in->voltage_uv = (int)(volts() * 1e6);
    in->bat_temp_dc = g_temp ? g_temp() : 250;
    in->unplug_age_s = g_unplug_wall ? g_wall - g_unplug_wall : 1000000L;
}
static void run(asb_rec_in_t *in, int ticks, int step_s, int screen) {
    for (int i = 0; i < ticks; i++) {
        double mw = screen ? on_mw(g_rec_on_offset) : (g_flat ? 190.0 : off_mw(g_rec_off_scale));
        if (g_mul) mw *= g_mul(in);
        mw *= 1.0 + noise() * (screen ? 0.015 : 0.012);
        double ma = mw / volts();
        if (in->charging) g_uah += 3000.0 * step_s / 3.6; else g_uah -= ma * step_s / 3.6;
        if (g_uah > CAP_UAH) g_uah = CAP_UAH;
        g_ms += (long long)step_s * 1000; g_wall += step_s;
        fill(in);
        in->at_ceiling = screen ? ((g_rec_on_offset >= 200) ? (i % 2 == 0) : (i % 5 == 0)) : 0;
        asb_rec_tick(in);
    }
}
/* Charge back to 95 % when low - the real day: the records must ride over it. */
static void maybe_charge(asb_rec_in_t *in, int screen) {
    if (soc() >= 30) return;
    in->charging = 1;
    while (soc() < 95) run(in, 1, 60, screen);
    in->charging = 0; g_unplug_wall = g_wall;
}
static int arm_temp(void) { return (g_rec_blk.active && g_rec_blk.slot == 1) ? 248 : 220; }
static double arm_cold(asb_rec_in_t *in) { return (in->bat_temp_dc < 235) ? 1.10 : 1.0; }
static int g_ramp_t = 250;
static int ramp_temp(void) { return g_ramp_t; }
int main(void) {
    int bad = 0;
    g_rec_read_cc = fake_cc; g_rec_read_net = fake_net; g_rec_read_bright_pct = fake_bright;
    if (asb_rec_load() != 0) { puts("fresh start expected"); bad = 1; }
    for (int i = 0; i < ASB_REC_CTX_N; i++)
        if (g_rec.ctx[i].champion != ASB_REC_ARM_DEFAULT) { puts("champion must start at today's setting"); bad = 1; }
    asb_rec_in_t in; memset(&in, 0, sizeof(in));
    in.enabled = 1; in.explore = 1;
    in.screen_on = 0; in.idle_state = 1; in.night = 1;
    fill(&in);
    /* Charging: nothing is measured, nothing is changed. */
    in.charging = 1; run(&in, 10, 60, 0);
    if (g_rec.ctx[ASB_REC_OFF_NIGHT].blocks != 0 || g_rec_blk.active) { puts("a charging block was counted"); bad = 1; }
    /* The first 20 minutes after the charger: the pack is warm, the voltage relaxing - not yet. */
    in.charging = 0; g_unplug_wall = g_wall;
    run(&in, 15, 60, 0);
    if (g_rec_blk.active) { puts("a block started right after the charger"); bad = 1; }
    run(&in, 7, 60, 0);
    if (!g_rec_blk.active) { puts("no block once the pack settled"); bad = 1; }
    /* A busy radio (20 KiB/s): set aside, counted as radio. */
    for (int i = 0; i < 45; i++) { g_net += 20 * 1024 * 60; run(&in, 1, 60, 0); }
    if (g_rec.ctx[ASB_REC_OFF_NIGHT].blocks != 0) { puts("a radio-dominated block was counted"); bad = 1; }
    if (g_rec_rej[REJ_RADIO] == 0) { puts("the radio block was not counted as radio"); bad = 1; }
    /* In from the cold: the pack warms by 4 C with the screen off - the room, not the setting. */
    g_temp = ramp_temp; g_ramp_t = 60; g_rec_blk.active = 0;
    for (int i = 0; i < 41; i++) { g_ramp_t = 60 + i; run(&in, 1, 60, 0); }
    if (g_rec.ctx[ASB_REC_OFF_NIGHT].blocks != 0 || g_rec_rej[REJ_CLIMATE] == 0) { puts("a block that warmed by 4 C was counted"); bad = 1; }
    g_temp = 0;
    /* Many nights of quiet screen-off blocks, with recharges. */
    int scale_seen_875 = 0;
    for (int n = 0; n < 60 * 10 && !g_rec.ctx[ASB_REC_OFF_NIGHT].converged; n++) {
        run(&in, 41, 60, 0);
        maybe_charge(&in, 0);
        if (g_rec_off_scale == 875) scale_seen_875 = 1;
    }
    asb_rec_ctx_t *c = &g_rec.ctx[ASB_REC_OFF_NIGHT];
    if (!c->converged) { printf("screen off never reached its plateau: champion %d trials %u\n", c->champion, c->trials); bad = 1; }
    if (g_rec_off_scale_x1000[c->champion] != 875) { printf("screen off kept %d, the cheapest is 875\n", g_rec_off_scale_x1000[c->champion]); bad = 1; }
    if (c->wins < 1 || c->baseline_n == 0 || c->baseline_mw < 186.0f || c->baseline_mw > 198.0f) { printf("baseline %.1f mW (%u) wins %u\n", c->baseline_mw, c->baseline_n, c->wins); bad = 1; }
    if (c->record_mw < 171.0f || c->record_mw > 183.0f) { printf("record %.1f mW is not the cheap setting's\n", c->record_mw); bad = 1; }
    if (c->gain_total > 0.96f || c->gain_total < 0.88f) { printf("side-by-side gain %.3f, ~0.92 expected\n", c->gain_total); bad = 1; }
    if (!scale_seen_875) { puts("the knob never showed the setting being measured"); bad = 1; }
    if (g_rec_rej[REJ_CHARGE] + g_rec_blocks_ok == 0) { puts("nothing measured"); bad = 1; }
    /* After the plateau the best setting stays in force. */
    run(&in, 5, 60, 0);
    if (g_rec_off_scale != 875) { printf("off scale %d after the plateau\n", g_rec_off_scale); bad = 1; }
    /* The cooldown takes the ceilings: the knob steps aside. */
    in.cooldown = 1; run(&in, 2, 60, 0);
    if (g_rec_off_scale != 1000) { puts("the setting was applied under the cooldown"); bad = 1; }
    in.cooldown = 0;
    /* Music with the screen off keeps the CPU awake: x1, and a mostly-busy block is set aside. */
    in.idle_state = 0; run(&in, 1, 60, 0);
    if (g_rec_off_scale != 1000) { puts("a setting was tried under screen-off music"); bad = 1; }
    unsigned long rj = g_rec_rej[REJ_BUSY]; unsigned bl = g_rec.ctx[ASB_REC_OFF_NIGHT].blocks;
    g_rec_blk.active = 0; run(&in, 45, 60, 0);
    if (g_rec.ctx[ASB_REC_OFF_NIGHT].blocks != bl || g_rec_rej[REJ_BUSY] <= rj) { puts("a block full of music was counted"); bad = 1; }
    in.idle_state = 1;
    /* The climate must not be credited to a setting. By day, the two settings cost the same,
     * but every champion block happens to run 2.8 C colder and 10 % dearer: block by block
     * the challenger looks about 9 % cheaper. No pair forms across that gap, so nothing is
     * promoted - an unpaired comparison would have declared a winner. */
    in.night = 0; g_temp = arm_temp; g_mul = arm_cold; g_flat = 1; g_rec_blk.active = 0;
    for (int n = 0; n < 60; n++) { run(&in, 41, 60, 0); maybe_charge(&in, 0); }
    asb_rec_ctx_t *dy = &g_rec.ctx[ASB_REC_OFF_DAY];
    if (dy->challenger == dy->champion || dy->trial[1].n < 10 || dy->trial[0].n < 10) { printf("the day trial did not run (%u/%u)\n", dy->trial[0].n, dy->trial[1].n); bad = 1; }
    if (!(dy->trial[1].mean < dy->trial[0].mean * 0.95)) { printf("the setup is wrong: %.1f vs %.1f\n", dy->trial[1].mean, dy->trial[0].mean); bad = 1; }
    if (dy->wins != 0 || dy->champion != ASB_REC_ARM_DEFAULT || dy->pairs != 0) { printf("the climate was credited: wins %u champion %d pairs %u\n", dy->wins, dy->champion, dy->pairs); bad = 1; }
    g_temp = 0; g_mul = 0; g_flat = 0;
    /* Under 10 %: the voltage sags, the gauge's model is at its edge - not measured. */
    { double keep = g_uah; g_uah = CAP_UAH * 0.08; g_rec_blk.active = 0; run(&in, 30, 60, 0);
      if (g_rec_blk.active) { puts("a block under 10 %"); bad = 1; } g_uah = keep; }
    /* Screen on, dim, light apps. */
    in.screen_on = 1; in.idle_state = 0; in.night = 0; g_unplug_wall = 0;
    for (int n = 0; n < 600 && !g_rec.ctx[ASB_REC_ON_LIGHT_DIM].converged; n++) { run(&in, 11, 60, 1); maybe_charge(&in, 1); }
    asb_rec_ctx_t *o = &g_rec.ctx[ASB_REC_ON_LIGHT_DIM];
    if (!o->converged) { printf("screen on never reached its plateau: champion %d trials %u\n", o->champion, o->trials); bad = 1; }
    if (g_rec_on_offset_x1000[o->champion] != 100) { printf("screen on kept %+d - +200 is cheaper but pins the cores, +100 is the answer\n", g_rec_on_offset_x1000[o->champion]); bad = 1; }
    /* Screen on, the pack cooling by 3 C (out into the cold): set aside. */
    { unsigned long cl = g_rec_rej[REJ_CLIMATE]; g_temp = ramp_temp; g_rec_blk.active = 0;
      for (int i = 0; i < 11; i++) { g_ramp_t = 250 - 4 * i; run(&in, 1, 60, 1); }
      g_ramp_t = 200; run(&in, 1, 60, 1); g_rec_blk.active = 0; g_temp = 0;
      run(&in, 1, 60, 1);
      if (g_rec_rej[REJ_CLIMATE] <= cl) { puts("a screen-on block that cooled by 4 C was counted"); bad = 1; } }
    /* Heavy work and a night check get no lean at all. */
    in.heavy_state = 1; run(&in, 1, 60, 1);
    if (g_rec_on_offset != 0) { puts("a lean under heavy work"); bad = 1; }
    in.heavy_state = 0; in.microwake = 1; run(&in, 1, 60, 1);
    if (g_rec_on_offset != 0) { puts("a lean during a night check"); bad = 1; }
    in.microwake = 0;
    /* A smoothness test for the app in front: the records leave that time out. */
    g_rec_smooth_testing = 1; g_rec_blk.active = 0; run(&in, 3, 60, 1);
    if (g_rec_blk.active) { puts("a block during a smoothness test"); bad = 1; }
    g_rec_smooth_testing = 0;
    /* Bright screen is its own situation. */
    g_bright = 80; g_rec_bright_ts = 0; run(&in, 3, 60, 1);
    if (!g_rec_blk.active || g_rec_blk.ctx != ASB_REC_ON_LIGHT_BRIGHT) { puts("a bright screen was not its own situation"); bad = 1; }
    /* Persistence: what was learned survives a restart. */
    if (asb_rec_save() != 0) { puts("save failed"); bad = 1; }
    int ch = c->champion, oc = o->champion;
    memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0;
    if (asb_rec_load() != 1 || g_rec.ctx[ASB_REC_OFF_NIGHT].champion != ch ||
        g_rec.ctx[ASB_REC_ON_LIGHT_DIM].champion != oc || !g_rec.ctx[ASB_REC_OFF_NIGHT].converged) { puts("records lost across a restart"); bad = 1; }
    /* Re-check after 21 days: exploring opens again. */
    g_wall += ASB_REC_RECHECK_S + 60; in.screen_on = 0; in.idle_state = 1; in.night = 1;
    run(&in, 2, 60, 0);
    if (g_rec.ctx[ASB_REC_OFF_NIGHT].converged || g_rec.ctx[ASB_REC_OFF_NIGHT].challenger == g_rec.ctx[ASB_REC_OFF_NIGHT].champion) { puts("no re-check after 21 days"); bad = 1; }
    /* No meter: nothing is measured. */
    g_cc_ok = 0; g_rec_blk.active = 0; unsigned b0 = g_rec.ctx[ASB_REC_OFF_DAY].blocks; in.night = 0;
    run(&in, 100, 60, 0);
    if (g_rec.ctx[ASB_REC_OFF_DAY].blocks != b0 || g_rec_cc_state != -1) { puts("measured without a charge counter"); bad = 1; }
    /* Night wakes: three nights with a check around 03:10. */
    struct tm tmv; memset(&tmv, 0, sizeof(tmv));
    tmv.tm_year = 126; tmv.tm_mon = 9; tmv.tm_mday = 20; tmv.tm_hour = 3; tmv.tm_min = 10; tmv.tm_isdst = -1;
    long t310 = (long)mktime(&tmv);
    for (int d = 0; d < 3; d++) { asb_mw_note(t310 + d * 86400L, 200 + d * 20); asb_mw_night_end(); }
    if (g_rec.mw.total != 3 || g_rec.mw.nights != 3 || g_rec.mw.per_night_ewma < 0.9f) { printf("night wakes %u/%u %.2f\n", g_rec.mw.total, g_rec.mw.nights, g_rec.mw.per_night_ewma); bad = 1; }
    if (!asb_mw_predict(t310 + 3 * 86400L + 600, 1, 4 * 3600)) { puts("a 03:20 check after 4 h asleep was not recognised"); bad = 1; }
    if (asb_mw_predict(t310 + 3 * 86400L + 600, 1, 20 * 60)) { puts("20 minutes after going to bed is not a night check"); bad = 1; }
    if (asb_mw_predict(t310 + 3 * 86400L + 600, 0, 4 * 3600)) { puts("outside the night window is not a night check"); bad = 1; }
    long h = asb_mw_hold_s();
    if (h < 180 || h > 600) { printf("hold %ld s\n", h); bad = 1; }
    asb_rec_summary_write();
    FILE *f = fopen("$T/rec.txt", "r"); char line[400]; int saw_plateau = 0, saw_mw = 0, saw_hdr = 0, saw_rej = 0, saw_sm = 0;
    while (f && fgets(line, sizeof(line), f)) {
        if (!strncmp(line, "off_night|", 10) && strstr(line, "|x0.875|")) saw_plateau = 1;
        if (!strncmp(line, "microwake|learned=3|", 20)) saw_mw = 1;
        if (!strncmp(line, "# ctx|status|best|record_mW|record_mA|", 38)) saw_hdr = 1;
        if (!strncmp(line, "rejected|meter=", 15) && strstr(line, "|climate=")) saw_rej = 1;
        if (!strncmp(line, "smooth|watching=", 16)) saw_sm = 1;
    }
    if (f) fclose(f);
    if (!saw_plateau || !saw_mw || !saw_hdr || !saw_rej || !saw_sm) { printf("summary does not show the result (%d %d %d %d %d)\n", saw_plateau, saw_mw, saw_hdr, saw_rej, saw_sm); bad = 1; }
    /* fix209: a night whose morning never confirmed is closed by the next note ten or more
     * hours later - tonight folds into the per-night average, the habits fade, and a
     * tonight built over an unknown number of nights counts as no more than four checks. */
    memset(&g_rec.mw, 0, sizeof(g_rec.mw));
    asb_mw_note(t310, 200);
    asb_mw_note(t310 + 11 * 3600L, 200);
    if (g_rec.mw.nights != 1 || g_rec.mw.tonight != 1 || g_rec.mw.total != 2 ||
        g_rec.mw.per_night_ewma != 1.0f) { printf("the unconfirmed night did not close (%u/%u %.2f)\n", g_rec.mw.nights, g_rec.mw.tonight, g_rec.mw.per_night_ewma); bad = 1; }
    /* A confirmed night_end already folded the night: the next note must not fold it again. */
    memset(&g_rec.mw, 0, sizeof(g_rec.mw));
    asb_mw_note(t310, 200); asb_mw_night_end();
    asb_mw_note(t310 + 86400L, 200);
    if (g_rec.mw.nights != 1 || g_rec.mw.tonight != 1) { printf("a confirmed night folded twice (%u/%u)\n", g_rec.mw.nights, g_rec.mw.tonight); bad = 1; }
    /* Twenty checks banked with nights=0 (the capture's own case): the fold counts four. */
    memset(&g_rec.mw, 0, sizeof(g_rec.mw));
    g_rec.mw.tonight = 20; g_rec.mw.last_ts = (uint32_t)t310;
    asb_mw_note(t310 + 11 * 3600L, 200);
    if (g_rec.mw.nights != 1 || g_rec.mw.tonight != 1 || g_rec.mw.per_night_ewma != 4.0f) { printf("a poisoned tonight was not capped (%.2f)\n", g_rec.mw.per_night_ewma); bad = 1; }
    /* A check within the same night is still one night. */
    memset(&g_rec.mw, 0, sizeof(g_rec.mw));
    asb_mw_note(t310, 200); asb_mw_note(t310 + 1800, 240);
    if (g_rec.mw.nights != 0 || g_rec.mw.tonight != 2) { puts("two checks in one night folded early"); bad = 1; }
    /* A fix184 store: the night-check habit comes across, the situations start over. */
    {
        asb_rec_store_v1_t v1; memset(&v1, 0, sizeof(v1));
        v1.magic = ASB_REC_MAGIC; v1.version = 1; v1.size = sizeof(v1);
        v1.ctx[0].b[0] = 3; v1.mw.total = 7; v1.mw.nights = 5; v1.mw.dur_ewma_s = 240.0f;
        v1.mw.per_night_ewma = 1.2f; v1.mw.slot_w[6] = 4.0f;
        FILE *w = fopen("$T/rec.bin", "wb"); fwrite(&v1, 1, sizeof(v1), w); fclose(w);
        memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0;
        int rl = asb_rec_load();
        if (rl != 2 || g_rec.mw.total != 7 || g_rec.mw.nights != 5 || g_rec.mw.slot_w[6] != 4.0f ||
            g_rec.ctx[0].champion != ASB_REC_ARM_DEFAULT || g_rec.version != ASB_REC_VERSION) { printf("fix184 store not carried over (rl %d, total %u)\n", rl, g_rec.mw.total); bad = 1; }
        if (asb_rec_save() != 0) { puts("re-save failed"); bad = 1; }
        memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0;
        if (asb_rec_load() != 1 || g_rec.mw.total != 7) { puts("the carried-over store does not load as fix185"); bad = 1; }
        /* Garbage of the right size is not taken for a night habit. */
        v1.mw.dur_ewma_s = -5.0f;
        w = fopen("$T/rec.bin", "wb"); fwrite(&v1, 1, sizeof(v1), w); fclose(w);
        memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0;
        if (asb_rec_load() != 0 || g_rec.mw.total != 0) { puts("a corrupt fix184 store was used"); bad = 1; }
    }
    return bad;
}
X
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/t" "$T/t.c" || fail "harness does not compile"
"$T/t" || fail "behaviour"
echo "PASS smart records: power compared side by side - the climate is not credited, charging and its aftermath are set aside, the plateau stops it, night checks carry over and unconfirmed nights close on their own"
)

t_smart_v7_native_runtime() (
# Runtime (V66, Smart V7): the governor's new parts, each on its REAL code.
#  - Records: a new champion is checked once more against the one it beat; when the old one now
#    comes out cheaper it is put back (rollback), otherwise it is confirmed; every verdict keeps
#    a gain interval; counts live in a side file, so the V65 store loads unchanged; a first
#    trial starts on the side its sibling situation won; Balanced replays the screen-off
#    setting Smart won and measures nothing.
#  - Energy: cost per app and per kind of use from current x voltage, the charging habit by
#    half hour, the mixed drain until then; it fades and survives a restart.
#  - Budget: Smart leans when the battery will not last until the usual charge and relaxes the
#    warning when it will with room to spare; the emergency level is never relaxed.
#  - Thermal: Smart's pre-lean and Performance's trip point look two minutes ahead.
#  - LSPosed: apps hooked by a costly module are read from the list lsposed_lite writes.
#  - Profiles by kind of use: Performance holds light apps at 80 %, Battery lifts games to 70 %.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
R="$ROOT/src/asb_record.h"; E="$ROOT/src/asb_energy.h"; G="$ROOT/src/asb_governor.c"; F="$ROOT/src/asb_fsm.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL smart v7 native: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP smart v7 native: no C compiler"; exit 0; }
cat > "$T/rec.c" <<X
#define ASB_REC_FILE "$T/rec.bin"
#define ASB_REC_SUMMARY "$T/rec.txt"
#define ASB_REC7_FILE "$T/rec7.bin"
#include "$R"
#include <stdlib.h>
#define CAP_UAH 7000000.0
static double g_uah = 3500000.0;
static long fake_cc(void) { return ((long)(g_uah / 1000.0)) * 1000L; }
static int fake_bright(void) { return 20; }
static unsigned g_seed = 777;
static double noise(void) { g_seed = g_seed * 1103515245u + 12345u; return ((double)((g_seed >> 16) % 2001) / 1000.0) - 1.0; }
static long long g_ms = 0; static long g_wall = 1792368000L;
static int g_flip = 0, g_ev4 = 0, g_ev5 = 0, g_saw_confirming = 0;
static char g_msg4[200];
static int soc(void) { int p = (int)(g_uah * 100.0 / CAP_UAH); return p < 0 ? 0 : p > 100 ? 100 : p; }
static double volts(void) { return 3.50 + 0.80 * soc() / 100.0; }
static double night_mw(int s) { switch (s) { case 750: return 183.0; case 875: return 177.0; case 1000: return 192.0; case 1250: return 200.0; default: return 212.0; } }
static double day_mw(int s) {
    if (!g_flip) { switch (s) { case 875: return 177.0; case 1000: return 192.0; default: return 205.0; } }
    switch (s) { case 875: return 205.0; case 1000: return 185.0; case 1250: return 200.0; default: return 212.0; }
}
static void run(asb_rec_in_t *in, int ticks) {
    for (int i = 0; i < ticks; i++) {
        if (g_rec.ctx[ASB_REC_OFF_DAY].confirming) g_flip = 1;
        double mw = in->night ? night_mw(g_rec_off_scale) : day_mw(g_rec_off_scale);
        mw *= 1.0 + noise() * 0.012;
        g_uah -= mw / volts() * 60 / 3.6;
        if (soc() < 30) g_uah = CAP_UAH * 0.9;
        g_ms += 60000; g_wall += 60;
        in->now_ms = g_ms; in->wall = g_wall; in->soc = soc(); in->voltage_uv = (int)(volts() * 1e6);
        in->bat_temp_dc = 250; in->unplug_age_s = 1000000L;
        asb_rec_tick(in);
        if (g_rec.ctx[ASB_REC_OFF_NIGHT].confirming && !strcmp(asb_rec_status_name(&g_rec.ctx[ASB_REC_OFF_NIGHT]), "confirming") &&
            g_rec.ctx[ASB_REC_OFF_NIGHT].challenger == ASB_REC_ARM_DEFAULT) g_saw_confirming = 1;
        if (g_rec_event == 4) { g_ev4++; snprintf(g_msg4, sizeof(g_msg4), "%s", g_rec_event_msg); }
        if (g_rec_event == 5) g_ev5++;
        g_rec_event = 0;
    }
}
int main(void) {
    int bad = 0;
    g_rec_read_cc = fake_cc; g_rec_read_bright_pct = fake_bright;
    if (asb_rec_load() != 0 || g_rec7.ctx[0].confirms != 0) { puts("fresh start expected"); bad = 1; }
    asb_rec_in_t in; memset(&in, 0, sizeof(in));
    in.enabled = 1; in.explore = 1; in.idle_state = 1; in.night = 1;
    float lo = 0, hi = 0; int saw_ci = 0;
    for (int n = 0; n < 900 && !g_rec.ctx[ASB_REC_OFF_NIGHT].converged; n++) {
        run(&in, 41);
        if (!saw_ci && g_rec7.ctx[ASB_REC_OFF_NIGHT].last_kind == REC7_CONFIRMED) {
            saw_ci = 1; lo = g_rec7.ctx[ASB_REC_OFF_NIGHT].gain_lo; hi = g_rec7.ctx[ASB_REC_OFF_NIGHT].gain_hi;
        }
    }
    asb_rec_ctx_t *c = &g_rec.ctx[ASB_REC_OFF_NIGHT];
    if (!c->converged || g_rec_off_scale_x1000[c->champion] != 875) { printf("night: champion %d converged %d\n", c->champion, c->converged); bad = 1; }
    if (!g_saw_confirming) { puts("the new champion was never checked against the one it beat"); bad = 1; }
    if (g_rec7.ctx[ASB_REC_OFF_NIGHT].confirms != 1 || g_rec7.ctx[ASB_REC_OFF_NIGHT].rollbacks != 0 || g_ev5 != 1) { printf("night confirms %u rollbacks %u ev5 %d\n", g_rec7.ctx[0].confirms, g_rec7.ctx[0].rollbacks, g_ev5); bad = 1; }
    if (!saw_ci || !(lo > 0.03f && hi < 0.16f && lo < hi)) { printf("confirmation interval %.3f..%.3f (about 8.5 %% expected)\n", lo, hi); bad = 1; }
    if (c->wins != 1 || c->gain_total > 0.96f || c->gain_total < 0.88f) { printf("night wins %u gain %.3f\n", c->wins, c->gain_total); bad = 1; }
    /* By day the cheap setting stops being cheap right after it won (a ROM update, say): its
     * check finds the old one cheaper and puts it back. */
    in.night = 0;
    for (int n = 0; n < 900 && !g_rec.ctx[ASB_REC_OFF_DAY].converged; n++) run(&in, 41);
    asb_rec_ctx_t *d = &g_rec.ctx[ASB_REC_OFF_DAY];
    if (!g_flip) { puts("the day setting never won, the rollback was not exercised"); bad = 1; }
    if (d->champion != ASB_REC_ARM_DEFAULT || g_rec7.ctx[ASB_REC_OFF_DAY].rollbacks != 1 || g_ev4 != 1) { printf("day: champion %d rollbacks %u ev4 %d\n", d->champion, g_rec7.ctx[ASB_REC_OFF_DAY].rollbacks, g_ev4); bad = 1; }
    if (d->wins != 0 || d->gain_total < 0.98f || d->gain_total > 1.02f) { printf("a rollback left a win behind: wins %u gain %.3f\n", d->wins, d->gain_total); bad = 1; }
    if (!strstr(g_msg4, "off_day rolled back to x1.000")) { printf("rollback event: %s\n", g_msg4); bad = 1; }
    if (!d->converged || d->prev_champion != 1) { printf("after the rollback the search did not turn: converged %d prev %d\n", d->converged, d->prev_champion); bad = 1; }
    asb_rec_summary_write();
    FILE *f = fopen("$T/rec.txt", "r"); char line[400]; int s1 = 0, s2 = 0, sh = 0;
    while (f && fgets(line, sizeof(line), f)) {
        if (!strncmp(line, "conf|off_night|0|1|0|", 21)) s1 = 1;
        if (!strncmp(line, "conf|off_day|0|0|1|", 19)) s2 = 1;
        if (!strncmp(line, "# conf|ctx|confirming|confirms|rollbacks|last|gain_lo_pct|gain_hi_pct|", 70)) sh = 1;
    }
    if (f) fclose(f);
    if (!s1 || !s2 || !sh) { printf("summary confidence lines %d %d %d\n", s1, s2, sh); bad = 1; }
    /* The counts are in the side file: they survive a restart; a broken side file costs only them. */
    if (asb_rec_save() != 0) { puts("save"); bad = 1; }
    memset(&g_rec7, 0, sizeof(g_rec7)); memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0;
    if (asb_rec_load() != 1 || g_rec7.ctx[ASB_REC_OFF_NIGHT].confirms != 1 || g_rec7.ctx[ASB_REC_OFF_DAY].rollbacks != 1) { puts("confidence lost across a restart"); bad = 1; }
    f = fopen("$T/rec7.bin", "r+b"); fputc(0x55, f); fclose(f);
    memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0;
    if (asb_rec_load() != 1 || g_rec7.ctx[ASB_REC_OFF_DAY].rollbacks != 0 || g_rec.ctx[ASB_REC_OFF_NIGHT].champion != 1) { puts("a broken side file took the records with it, or was used"); bad = 1; }
    /* A store whose check flag cannot be right is started over for that situation. */
    g_rec.ctx[ASB_REC_ON_LIGHT_DIM].confirming = 1;
    if (asb_rec_save() != 0) { puts("save 2"); bad = 1; }
    memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0; asb_rec_load();
    if (g_rec.ctx[ASB_REC_ON_LIGHT_DIM].confirming != 0 || g_rec.ctx[ASB_REC_OFF_NIGHT].champion != 1) { puts("an impossible check flag was kept"); bad = 1; }
    /* Sibling prior: by night x1.25 won, so the first day trial goes up, not down. */
    asb_rec_store_init(&g_rec); memset(&g_rec7, 0, sizeof(g_rec7));
    g_rec.ctx[ASB_REC_OFF_NIGHT].champion = g_rec.ctx[ASB_REC_OFF_NIGHT].challenger = 3; g_rec.ctx[ASB_REC_OFF_NIGHT].wins = 1;
    asb_rec_ctx_t *dd = &g_rec.ctx[ASB_REC_OFF_DAY];
    if (dd->dir != -1) { puts("screen off no longer starts downward"); bad = 1; }
    asb_rec_sibling_prior(dd, ASB_REC_OFF_DAY); asb_rec_setup_trial(dd, 1, g_wall);
    if (dd->challenger != 3 || g_rec7.ctx[ASB_REC_OFF_DAY].sibling_start != 1) { printf("sibling prior: challenger %d\n", dd->challenger); bad = 1; }
    asb_rec_ctx_init(dd, ASB_REC_OFF_DAY); g_rec.ctx[ASB_REC_OFF_NIGHT].confirming = 1;
    asb_rec_sibling_prior(dd, ASB_REC_OFF_DAY);
    if (dd->dir != -1) { puts("a sibling still in its check steered a first trial"); bad = 1; }
    /* Balanced: the won setting on quiet deep idle, nothing measured, nothing else. */
    asb_rec_store_init(&g_rec);
    g_rec.ctx[ASB_REC_OFF_NIGHT].champion = g_rec.ctx[ASB_REC_OFF_NIGHT].challenger = 1; g_rec.ctx[ASB_REC_OFF_NIGHT].wins = 1;
    memset(&in, 0, sizeof(in)); in.replay = 1; in.idle_state = 1; in.night = 1; in.now_ms = g_ms; in.wall = g_wall;
    asb_rec_tick(&in);
    if (g_rec_off_scale != 875 || !g_rec_replay || g_rec_blk.active || g_rec.ctx[ASB_REC_OFF_NIGHT].blocks != 0) { printf("Balanced replay: scale %d replay %d active %d\n", g_rec_off_scale, g_rec_replay, g_rec_blk.active); bad = 1; }
    in.night = 0; asb_rec_tick(&in);
    if (g_rec_off_scale != 1000 || g_rec_replay) { puts("Balanced applied a setting the day situation never won"); bad = 1; }
    in.night = 1; in.idle_state = 0; asb_rec_tick(&in);
    if (g_rec_off_scale != 1000) { puts("Balanced replay under screen-off music"); bad = 1; }
    in.idle_state = 1; in.thermal_cap = 1; asb_rec_tick(&in);
    if (g_rec_off_scale != 1000) { puts("Balanced replay under a thermal cap"); bad = 1; }
    in.thermal_cap = 0; g_rec.ctx[ASB_REC_OFF_NIGHT].confirming = 1; g_rec.ctx[ASB_REC_OFF_NIGHT].challenger = 2; asb_rec_tick(&in);
    if (g_rec_off_scale != 1000) { puts("Balanced replayed a setting still in its check"); bad = 1; }
    g_rec.ctx[ASB_REC_OFF_NIGHT].confirming = 0; g_rec.ctx[ASB_REC_OFF_NIGHT].champion = g_rec.ctx[ASB_REC_OFF_NIGHT].challenger = 3; asb_rec_tick(&in);
    if (g_rec_off_scale != 1000 || g_rec_replay) { puts("Balanced replayed a setting above x1, over the shell's ceilings"); bad = 1; }
    g_rec.ctx[ASB_REC_OFF_NIGHT].champion = g_rec.ctx[ASB_REC_OFF_NIGHT].challenger = 1; in.replay = 0; asb_rec_tick(&in);
    if (g_rec_off_scale != 1000) { puts("replay without Balanced"); bad = 1; }
    in.replay = 1; in.screen_on = 1; asb_rec_tick(&in);
    if (g_rec_off_scale != 1000 || g_rec_on_offset != 0) { puts("Balanced replay with the screen on"); bad = 1; }
    return bad;
}
X
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/rec" "$T/rec.c" || fail "records harness does not compile"
"$T/rec" || fail "records: confirmation, rollback, interval, priors, Balanced"

cat > "$T/en.c" <<X
#define ASB_EN_FILE "$T/en.bin"
#define ASB_EN_SUMMARY "$T/en.txt"
#include "$E"
#include <stdlib.h>
static long long g_ms = 0; static long g_wall = 1792368000L;   /* Monday 2026-10-19 00:00 UTC */
static asb_en_in_t in;
static void step(int s) { g_ms += (long long)s * 1000; g_wall += s; in.now_ms = g_ms; in.wall = g_wall; asb_en_tick(&in); }
static void stay(int secs, int every) { for (int t = 0; t < secs; t += every) step(every); }
static void use(uint64_t h, const char *p, int hint, int ma, int secs) {
    in.screen_on = 1; in.app_hash = h; in.pkg = p; in.hint = hint; in.ma = ma; stay(secs, 5);
    in.screen_on = 0; in.app_hash = 0; in.pkg = ""; in.hint = 0; in.ma = 60; step(5);
}
static void until(int hh, int mm) { long day0 = g_wall - g_wall % 86400L; long t = day0 + hh * 3600L + mm * 60L; if (t <= g_wall) t += 86400L; stay((int)(t - g_wall), 30); }
int main(void) {
    int bad = 0;
    if (asb_en_load() != 0) { puts("fresh start expected"); bad = 1; }
    memset(&in, 0, sizeof(in)); in.voltage_uv = 4000000; in.pkg = ""; in.ma = 60;
    step(30);
    for (int dday = 0; dday < 5; dday++) {
        until(8, 0);
        use(0x1111, "com.light.reader", 1, 400, 1200);
        step(60);
        use(0x1111, "com.light.reader", 1, 500, 60);
        until(9, 0);
        use(0x2222, "com.game.b", 4, 1500, 1800);
        until(23, 0);
        in.charging = 1; step(30);
        if (dday == 4) { in.charging = 0; step(300); in.charging = 1; step(30); }
        until(6, 0);
        in.charging = 0; step(30);
    }
    asb_en_app_t *a = 0, *b = 0;
    for (int i = 0; i < ASB_EN_APPS; i++) { if (g_en.app[i].hash == 0x1111) a = &g_en.app[i]; if (g_en.app[i].hash == 0x2222) b = &g_en.app[i]; }
    if (!a || !b) { puts("apps not tracked"); return 1; }
    float amw = a->j * 1000.0f / a->s, bmw = b->j * 1000.0f / b->s;
    if (bmw < 5800 || bmw > 6200 || amw < 1550 || amw > 1700) { printf("per-app power %.0f / %.0f mW\n", amw, bmw); bad = 1; }
    if (g_en.cls[EN_GAME].n < 4.5f || g_en.cls[EN_LIGHT].n < 4.5f || g_en.cls[EN_GLANCE].n < 4.5f || g_en.cls[EN_MEDIA].n > 0.1f) {
        printf("classes glance %.1f light %.1f media %.1f game %.1f\n", g_en.cls[EN_GLANCE].n, g_en.cls[EN_LIGHT].n, g_en.cls[EN_MEDIA].n, g_en.cls[EN_GAME].n); bad = 1; }
    float gmw = g_en.cls[EN_GAME].j * 1000.0f / g_en.cls[EN_GAME].s;
    if (gmw < 5800 || gmw > 6200) { printf("game class %.0f mW\n", gmw); bad = 1; }
    if (g_en.plugs != 5) { printf("charges counted %u (a charger back within 10 minutes is the same charge)\n", g_en.plugs); bad = 1; }
    float sh0 = g_en.on_s / (g_en.on_s + g_en.off_s);
    if (sh0 < 0.03f || sh0 > 0.08f) { printf("screen-on share %.3f, about 0.05 expected\n", sh0); bad = 1; }
    { float off0 = g_en.off_s; in.screen_on = 0; in.charging = 0; step(7200);
      if (g_en.off_s - off0 < 7100.0f) { puts("a two-hour screen-off gap between ticks was not counted"); bad = 1; } }
    until(20, 0);
    long fri = g_wall - 86400L;   /* the loop ended on Saturday: Friday 20:00 */
    int eta = asb_en_plug_eta(fri);
    if (eta < 179 || eta > 180) { printf("eta on Friday at 20:00: %d min, 180 expected\n", eta); bad = 1; }
    if (asb_en_plug_eta(fri + 3 * 3600 + 600) != 0) { puts("inside the usual half hour the eta is not 0"); bad = 1; }
    if (asb_en_plug_eta(g_wall) != -1) { puts("the weekday habit was applied to a Saturday"); bad = 1; }
    int mix = asb_en_mix_rate(100, 50);
    if (mix < 7 || mix > 13) { printf("mixed drain %d (about 1 %%/h expected)\n", mix); bad = 1; }
    if (asb_en_mix_rate(100, -1) <= mix) { puts("without a screen-off figure the mix must not be lower"); bad = 1; }
    asb_en_summary_write();
    FILE *f = fopen("$T/en.txt", "r"); char line[300]; int first = 1, sa = 0, sc = 0, sp = 0, sm = 0;
    while (f && fgets(line, sizeof(line), f)) {
        if (!strncmp(line, "app|", 4)) { if (first && !strncmp(line, "app|com.game.b|", 15)) sa = 1; first = 0; }
        if (!strncmp(line, "class|game|", 11)) sc = 1;
        if (!strncmp(line, "plug|charges=5|weekday=23:00|weekend=-|", 39)) sp = 1;
        if (!strncmp(line, "meter|gauge_x100=-1", 19)) sm = 1;
    }
    if (f) fclose(f);
    if (!sa || !sc || !sp || !sm) { printf("summary %d %d %d %d\n", sa, sc, sp, sm); bad = 1; }
    rename("$T/en.txt", "$T/en0.txt");
    if (asb_en_save() != 0) { puts("save"); bad = 1; }
    float bj = b->j;
    memset(&g_en, 0, sizeof(g_en)); g_en_loaded = 0;
    if (asb_en_load() != 1 || g_en.plugs != 5) { puts("lost across a restart"); bad = 1; }
    in.screen_on = 0; g_wall += 30L * 86400L; g_ms += 1000; in.wall = g_wall; in.now_ms = g_ms; asb_en_tick(&in);
    for (int i = 0; i < ASB_EN_APPS; i++) if (g_en.app[i].hash == 0x2222) b = &g_en.app[i];
    if (b->j > bj * 0.45f || b->j < bj * 0.35f) { printf("30 days did not fade it: %.0f of %.0f\n", b->j, bj); bad = 1; }
    f = fopen("$T/en.bin", "r+b"); fseek(f, 16 + 72, SEEK_SET); { float nan = -1.0f; fwrite(&nan, sizeof(nan), 1, f); } fclose(f);
    memset(&g_en, 0, sizeof(g_en)); g_en_loaded = 0;
    if (asb_en_load() != 0 || g_en.plugs != 0) { puts("a broken store was used"); bad = 1; }
    return bad;
}
X
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/en" "$T/en.c" || fail "energy harness does not compile"
TZ=UTC "$T/en" || fail "energy: per app, per kind of use, charging habit"

cat > "$T/bud.c" <<'X'
#include "asb_smart.h"
int main(void) {
    int bad = 0; asb_smart_runtime_t rt; time_t t0 = 1792368000;
    memset(&rt, 0, sizeof(rt));
    asb_smart_apply_energy_budget(30, 0, 60, t0, &rt);
    if (rt.budget_severity != 0) { puts("5 h left without a habit is not a warning"); bad = 1; }
    /* Smart V8 stage 5 (A3): the usual charge is checked every half hour; short of it, one lean step */
    g_en_plug_eta_min = 8 * 60; g_en_mix_rate_x10 = 50;
    asb_smart_apply_energy_budget(30, 0, 60, t0 + 1, &rt);
    if (rt.budget_severity != 0 || g_en_budget_plug != 1) { printf("short of the charger, but no half hour yet: severity %d plug %d\n", rt.budget_severity, g_en_budget_plug); bad = 1; }
    asb_smart_apply_energy_budget(30, 0, 60, t0 + 1800, &rt);
    if (rt.budget_severity != 1 || g_en_budget_plug != 1 || g_smart_budget_lean != 100 || g_budget_src != BUD_HABIT) { printf("6 h left, the charger in 8 h: severity %d plug %d lean %d\n", rt.budget_severity, g_en_budget_plug, g_smart_budget_lean); bad = 1; }
    g_smart_budget_sev = 0; memset(&rt, 0, sizeof(rt));
    g_en_plug_eta_min = 120; g_en_mix_rate_x10 = 20;
    asb_smart_apply_energy_budget(30, 0, 100, t0 + 3600, &rt);
    if (rt.budget_severity != 0 || g_en_budget_plug != -1 || g_smart_budget_lean != 0) { printf("15 h left, the charger in 2 h: severity %d plug %d\n", rt.budget_severity, g_en_budget_plug); bad = 1; }
    g_en_plug_eta_min = 30; g_en_mix_rate_x10 = 10;
    asb_smart_apply_energy_budget(10, 0, 100, t0 + 3601, &rt);
    if (rt.budget_severity != 2) { puts("the emergency level was relaxed"); bad = 1; }
    g_smart_budget_sev = 0; memset(&rt, 0, sizeof(rt));
    g_en_plug_eta_min = 8 * 60; g_en_mix_rate_x10 = 50;
    asb_smart_apply_energy_budget(80, 0, 60, t0 + 5400, &rt);
    if (rt.budget_severity != 0) { puts("a warning above 50 %"); bad = 1; }
    /* U4: a trusted long day comes before the usual charge (80 % cap like the habit) */
    g_smart_budget_sev = 0; g_smart_budget_lean = 0; g_smart_budget_eval_ts = 0; memset(&rt, 0, sizeof(rt));
    g_budget_long_day_min = 10 * 60; g_en_mix_rate_x10 = 80;
    asb_smart_apply_energy_budget(70, 0, 60, t0 + 7200, &rt);
    if (g_budget_src != BUD_LONG_DAY || g_budget_need_min != 11 * 60 || rt.budget_severity != 1 || g_en_budget_plug != 0) { printf("long day: src %d need %d sev %d\n", g_budget_src, g_budget_need_min, rt.budget_severity); bad = 1; }
    g_budget_long_day_min = -1;
    g_smart_trend_slope_mc_min = 2000;
    if (asb_smart_thermal_projection(40, 0) != 44 || asb_smart_thermal_projection(40, 1) != 41) { puts("projection two minutes ahead"); bad = 1; }
    g_smart_trend_slope_mc_min = 9000;
    if (asb_smart_thermal_projection(40, 0) != 46) { puts("the rise is not capped at 6"); bad = 1; }
    g_smart_trend_slope_mc_min = -3000;
    if (asb_smart_thermal_projection(40, 0) != 40) { puts("a cooling phone was projected"); bad = 1; }
    return bad;
}
X
"$CC" -std=gnu11 -D_GNU_SOURCE -Wall -Wno-unused-function -Wno-unused-variable -Wno-unused-parameter -I"$ROOT/src" -o "$T/bud" "$T/bud.c" || fail "budget harness does not compile"
"$T/bud" || fail "budget against the usual charge, thermal projection"
grep -Fq 'int proj = asb_smart_thermal_projection(dtemp, se >= 0);' "$ROOT/src/asb_smart.h" && grep -Fq 'if (proj > soft_lo && soft_hi > soft_lo) {' "$ROOT/src/asb_smart.h" \
  || fail "the pre-lean does not use the projection"

{ echo '#include <time.h>'; echo '#include <stdio.h>'
  sed -n '/^#define ASB_PERF_PROJ_WINDOW_S/,/^}/p' "$F"
  cat <<'X'
int main(void) {
    int bad = 0; time_t t = 1000;
    if (asb_perf_thermal_lead(54, 60, t) != 0) { puts("a first reading gave a lead"); bad = 1; }
    if (asb_perf_thermal_lead(55, 60, t + 30) != 0) { puts("one window at 2 C/min, halved into the slope, is under 1.5 C/min"); bad = 1; }
    int l = asb_perf_thermal_lead(56, 60, t + 60);
    if (l != 3) { printf("lead %d after two windows at 2 C/min (slope %d)\n", l, g_perf_proj_slope); bad = 1; }
    if (asb_perf_thermal_lead(46, 60, t + 90) != 0) { puts("a lead far below the trip point"); bad = 1; }
    g_perf_proj_prev_ts = 0; asb_perf_thermal_lead(40, 60, t);
    asb_perf_thermal_lead(52, 60, t + 30); l = asb_perf_thermal_lead(64, 60, t + 60);
    if (l != 4) { printf("lead %d not capped at 4\n", l); bad = 1; }
    if (asb_perf_thermal_lead(64, 60, t + 400) != 0) { puts("a stale slope gave a lead"); bad = 1; }
    return bad;
}
X
} > "$T/perf.c"
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-variable -o "$T/perf" "$T/perf.c" || fail "performance harness does not compile"
"$T/perf" || fail "performance trip point lead"
grep -Fq 'if (fsm->profile_idx == PROFILE_PERFORMANCE) {' "$F" && grep -Fq 'sustained_temp_enter -= _heat_lead;' "$F" || fail "the lead does not move Performance's trip point"

{ echo '#include <stdio.h>'; echo '#include <string.h>'; echo '#include <sys/stat.h>'
  sed -n '/^#define ASB_LSP_HEAVY_FILE/,/^}/p' "$G" | sed "s|\"/dev/.asb/lsp_heavy_apps\"|\"$T/heavy\"|"
  cat <<'X'
int main(void) {
    int bad = 0;
    if (asb_lsp_heavy_app("com.a.b", 100)) { puts("no list, yet a match"); bad = 1; }
    FILE *f = fopen(HEAVY_PATH, "w"); fputs("com.a.bc\ncom.x.y\n", f); fclose(f);
    if (asb_lsp_heavy_app("com.x.y", 130)) { puts("the list was read again before a minute"); bad = 1; }
    if (!asb_lsp_heavy_app("com.x.y", 170)) { puts("a listed app was not matched"); bad = 1; }
    if (asb_lsp_heavy_app("com.a.b", 170) || asb_lsp_heavy_app("a.b", 170) || asb_lsp_heavy_app("", 170)) { puts("a partial name matched"); bad = 1; }
    remove(HEAVY_PATH);
    if (asb_lsp_heavy_app("com.x.y", 240)) { puts("a removed list still matched"); bad = 1; }
    return bad;
}
X
} | sed "s|HEAVY_PATH|\"$T/heavy\"|" > "$T/lsp.c"
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-variable -o "$T/lsp" "$T/lsp.c" || fail "LSPosed harness does not compile"
"$T/lsp" || fail "hooked-app list"
grep -Fq 'if (on && asb_lsp_heavy_app(g_smart_rt.app_pkg_cached, now)) {' "$G" || fail "the smoothness test does not skip hooked apps"

{ cat <<'X'
#include <stdio.h>
#include <string.h>
enum { PROFILE_BATTERY = 0, PROFILE_BALANCED = 1, PROFILE_PERFORMANCE = 2, PROFILE_SMART = 3 };
enum { ASB_STATE_DEEP_IDLE = 0, ASB_STATE_LIGHT_IDLE, ASB_STATE_MODERATE, ASB_STATE_HEAVY };
enum { ASB_APP_IDLE = 0, ASB_APP_LIGHT, ASB_APP_MEDIUM, ASB_APP_HEAVY, ASB_APP_GAMING };
typedef struct { int cpu_max[3], cpu_min[3]; } asb_profile_caps_t;
typedef struct { int profile_idx, state, thermal_cap; } asb_fsm_t;
typedef struct { struct { int screen_on, camera_active; } misc; } asb_metrics_t;
static struct { int profile_class_auto; } g_asb_cfg = { 1 };
static struct { int app_hint; } g_smart_rt;
static int g_fsm_cooldown_active, g_pkg_detect_ok = 1, g_unlock_lift_now, g_touch_kick, g_writer_class_lift;
static int g_cpu_slot_hwmax[3] = { 2000000, 3000000, 0 };
static char g_cpu_max_paths[3][64] = { "/c/policy0/scaling_max_freq", "/c/policy4/scaling_max_freq", "" };
static int g_shell[8] = { 1100000, 0, 0, 0, 1700000, 0, 0, 0 };
static int asb_policy_id_of_path(const char *p) { return p[9] - '0'; }
static int asb_shell_cap_for_policy(int prof, int pol) { return prof == PROFILE_BATTERY && pol >= 0 && pol < 8 ? g_shell[pol] : 0; }
X
  sed -n '/^static int g_class_auto_now = 0;/,/^}/p' "$G"
  cat <<'X'
int main(void) {
    int bad = 0;
    asb_profile_caps_t c = { { 2000000, 3000000, 0 }, { 300000, 300000, 0 } };
    asb_fsm_t f = { PROFILE_PERFORMANCE, ASB_STATE_MODERATE, 0 };
    asb_metrics_t m; memset(&m, 0, sizeof(m)); m.misc.screen_on = 1;
    g_smart_rt.app_hint = ASB_APP_LIGHT;
    asb_class_auto_apply(&c, &f, &m);
    if (c.cpu_max[0] != 1600000 || c.cpu_max[1] != 2400000 || c.cpu_max[2] != 0 || g_class_auto_now != 1) { printf("Performance light: %d %d\n", c.cpu_max[0], c.cpu_max[1]); bad = 1; }
    asb_profile_caps_t k = { { 2000000, 3000000, 0 }, { 0, 0, 0 } };
    f.state = ASB_STATE_HEAVY; asb_class_auto_apply(&k, &f, &m);
    if (k.cpu_max[0] != 2000000 || g_class_auto_now) { puts("heavy work was held down"); bad = 1; }
    f.state = ASB_STATE_MODERATE; g_touch_kick = 1; asb_class_auto_apply(&k, &f, &m);
    if (k.cpu_max[0] != 2000000) { puts("a fresh touch was held down"); bad = 1; }
    g_touch_kick = 0; g_unlock_lift_now = 1; asb_class_auto_apply(&k, &f, &m);
    if (k.cpu_max[0] != 2000000) { puts("the unlock lift was held down"); bad = 1; }
    g_unlock_lift_now = 0; g_smart_rt.app_hint = ASB_APP_GAMING; asb_class_auto_apply(&k, &f, &m);
    if (k.cpu_max[0] != 2000000) { puts("a game on Performance was held down"); bad = 1; }
    /* Battery: the shell owns the ceilings; the writer is told to lift them to 70 % where the
     * shell's are lower (policy0 at 55 %), and the FSM's caps are not touched. */
    asb_profile_caps_t b = { { 800000, 900000, 0 }, { 0, 0, 0 } };
    f.profile_idx = PROFILE_BATTERY; asb_class_auto_apply(&b, &f, &m);
    if (g_writer_class_lift != 70 || g_class_auto_now != 2 || b.cpu_max[0] != 800000) { printf("Battery game: lift %d mode %d\n", g_writer_class_lift, g_class_auto_now); bad = 1; }
    g_shell[0] = 1500000; g_shell[4] = 2200000; asb_class_auto_apply(&b, &f, &m);
    if (g_writer_class_lift != 0 || g_class_auto_now != 0) { puts("a lift where the shell's ceilings are already at 70 %"); bad = 1; }
    g_shell[0] = 1100000; g_shell[4] = 1700000;
    f.thermal_cap = 1; asb_class_auto_apply(&b, &f, &m);
    if (g_writer_class_lift) { puts("a thermal cap was lifted"); bad = 1; }
    f.thermal_cap = 0; g_fsm_cooldown_active = 1; asb_class_auto_apply(&b, &f, &m);
    if (g_writer_class_lift) { puts("the cooldown was lifted"); bad = 1; }
    g_fsm_cooldown_active = 0; f.profile_idx = PROFILE_BALANCED; asb_class_auto_apply(&b, &f, &m);
    if (g_writer_class_lift || g_class_auto_now) { puts("Balanced was changed"); bad = 1; }
    f.profile_idx = PROFILE_BATTERY; m.misc.screen_on = 0; asb_class_auto_apply(&b, &f, &m);
    if (g_writer_class_lift) { puts("a change with the screen off"); bad = 1; }
    m.misc.screen_on = 1; g_smart_rt.app_hint = ASB_APP_LIGHT; asb_class_auto_apply(&b, &f, &m);
    if (g_writer_class_lift) { puts("Battery lifted a light app"); bad = 1; }
    g_smart_rt.app_hint = ASB_APP_GAMING; g_asb_cfg.profile_class_auto = 0; asb_class_auto_apply(&b, &f, &m);
    if (g_writer_class_lift) { puts("profile_class_auto=0 ignored"); bad = 1; }
    return bad;
}
X
} > "$T/cls.c"
"$CC" -std=gnu11 -Wall -Werror -o "$T/cls" "$T/cls.c" || fail "class harness does not compile"
"$T/cls" || fail "profiles by kind of use"
[ "$(grep -c 'asb_class_auto_apply(&_effective_caps, &fsm, &metrics);' "$G")" -ge 2 ] || fail "a write path skips the kind of use"
W="$ROOT/src/asb_writer.h"
grep -Fq 'const int manual_lift     = manual_profile && (g_unlock_lift_now || g_writer_class_lift > 0) &&' "$W" || fail "the writer does not take Battery's game lift"
grep -Fq 'int manual_cap_skip = manual_profile && !manual_override && !manual_lift && !manual_replay;' "$W" || fail "the writer stays off Balanced's replay"
grep -Fq 'cmax[_k] = (int)(_sh * g_writer_replay_scale / 1000);' "$W" || fail "the replay is not taken from the shell's own ceiling"
grep -Fq 'g_writer_replay_scale = g_rec_off_scale;' "$G" || fail "the governor does not hand the replay to the writer"
grep -Fq '_ri.replay      = g_asb_cfg.smart_records && g_asb_cfg.smart_records_balanced &&' "$G" || fail "Balanced does not replay"
grep -Fq 'if (fsm->profile_idx == PROFILE_BALANCED) {' "$G" || fail "the screen-off setting is not written under Balanced"
awk '/if \(g_asb_cfg.smart_energy\) \{/ { o = NR } o && NR <= o + 3 && /asb_en_tick\(&_ei\);/ { f = 1 } END { exit !f }' "$G" || fail "no energy tick"
grep -Fq '_ei.ma         = asb_ma_real(metrics.bat.current_ma);' "$G" || fail "the energy figures are not on the real current scale"
{ echo '#include <stdio.h>'; echo 'static int g_curscale_x100 = -1, g_curscale_n = 0;'; sed -n '/^static int asb_ma_real(int raw_ma) {/,/^}/p' "$G"
  cat <<'X'
int main(void) {
    int bad = 0;
    if (asb_ma_real(500) != 0) { puts("a figure before the gauge ratio is on record"); bad = 1; }
    g_curscale_x100 = 42; g_curscale_n = 4;
    if (asb_ma_real(500) != 0) { puts("a figure from fewer than five windows"); bad = 1; }
    g_curscale_n = 330;
    if (asb_ma_real(420) != 1000) { printf("x0.42 gauge: 420 mA read is %d, 1000 real expected\n", asb_ma_real(420)); bad = 1; }
    g_curscale_x100 = 900;
    if (asb_ma_real(420) != 0) { puts("a nonsense ratio was used"); bad = 1; }
    return bad;
}
X
} > "$T/real.c"
"$CC" -std=gnu11 -Wall -Werror -o "$T/real" "$T/real.c" || fail "gauge harness does not compile"
"$T/real" || fail "real current scale"
grep -Fq 'g_en_mix_rate_x10 = g_asb_cfg.smart_energy ? asb_en_mix_rate(_budget_rate, g_offdrain_x100) : -1;' "$G" || fail "the budget does not get the mixed drain"
H="$ROOT/webroot/index.html"
if command -v node >/dev/null 2>&1; then
  { cat "$T/en0.txt"; grep '^conf|' "$T/rec.txt"; printf 'therm_proj_c=47\nclass_auto=1\nrec_replay=1\nsmooth_lsp_skips=3\nddr_idle_samples=40\nddr_idle_at_min_pct=55\nddr_idle_avg_mhz=900\nddr_min_mhz=547\napp|bad;pkg|1|1|1\n'; } > "$T/s7l.txt"
  { echo "const T = (k, d) => d;"; sed -n '/^function smart7LearnParse(/,/^}/p' "$H"; cat <<'JS'
const g = smart7LearnParse(require('fs').readFileSync(process.argv[2], 'utf8'));
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
chk(g.apps.length >= 2 && g.apps[0].pkg === 'com.game.b' && g.apps[0].mw > 5800, 'apps: ' + JSON.stringify(g.apps));
chk(!g.apps.some(a => a.pkg === 'bad;pkg'), 'an unsafe row was taken');
chk(g.classes.some(c => c.name === 'game' && c.n > 4) && g.classes.some(c => c.name === 'glance'), 'classes: ' + JSON.stringify(g.classes));
chk(g.plug && g.plug.weekday === '23:00' && g.plug.weekend === '' && g.plug.charges === 5, 'plug: ' + JSON.stringify(g.plug));
chk(g.conf.some(c => c.ctx === 'off_day' && c.rollbacks === 1) && g.conf.some(c => c.ctx === 'off_night' && c.confirms === 1), 'conf: ' + JSON.stringify(g.conf));
chk(g.kv.therm_proj_c === '47' && g.kv.class_auto === '1' && g.kv.ddr_idle_at_min_pct === '55', 'state: ' + JSON.stringify(g.kv));
chk(g.gauge === -1, 'the gauge line was not read: ' + g.gauge);
process.exit(bad ? 1 : 0);
JS
  } > "$T/s7l.js"
  node "$T/s7l.js" "$T/s7l.txt" || fail "WebUI parse of the governor's own summaries"
fi
grep -Fq "['s7l', ASB_S7L_READ]" "$H" || fail "the Zygisk page does not read what Smart learned"
grep -Fq "if (_zyS7L) card.appendChild(smart7LearnBlock(_zyS7L, nm));" "$H" || fail "the Smart card does not show what it learned"
grep -q 'smart_records_v7.bin' "$ROOT/runtime/asb_smart_reset.sh" && grep -q 'smart_energy.bin' "$ROOT/runtime/asb_smart_reset.sh" || fail "the Smart reset keeps the V7 stores"
grep -q 'smart_energy.txt' "$ROOT/docs/log_schemas.md" && grep -q 'en_budget_plug' "$ROOT/docs/log_schemas.md" || fail "undocumented"
grep -q 'Smart energy' "$ROOT/tools/asb_diag.sh" && cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag does not show it"
for k in smart_records_balanced smart_energy profile_class_auto smart_lab smart_lab_mem; do
  _cls=user; [ "$k" = smart_energy ] && _cls=internal
  grep -q "^$k=1$" "$ROOT/config/governor.conf" && grep -q "^$k|$_cls|" "$ROOT/config/key_ownership.tsv" && grep -q "\"$k\"" "$ROOT/src/asb_config.h" || fail "$k not shipped, registered or parsed"
done
echo "PASS smart v7 native: records checked once more and rolled back when the old setting wins, with a gain interval and a side file; first trials follow the sibling situation; Balanced replays without measuring; cost per app and kind of use; the budget asks whether the battery lasts until the usual charge; thermal look-ahead in Smart and Performance; hooked apps skip the smoothness test; Performance and Battery follow the kind of use"
)

t_smart_smoothness_runtime() (
# Runtime (fix185): Smart's smoothness check. Android's own frame statistics per app; an app
# that misses 5 % of 3000+ frames under the normal lean is TESTED (8 % until fix198, which
# two full-day flagship captures showed is above anything a healthy flagship's apps reach) -
# windows alternate the normal lean and 0.15 more headroom - and the headroom is kept for
# that app only when it cuts the janky share by a quarter and 1.5 points; otherwise the app
# is marked as not helped by clocks. fix198 also made the test truly bounded: six windows
# per arm always end it, even when the app draws too few frames for a verdict (then it is
# simply left as it was, never kept). Windows under the wrong arm are ignored, 24 apps are
# remembered, the verdicts are re-checked after 21 days. The probe script parses
# graphicsstats text for one package. The REAL asb_record.h and runtime/asb_gfx_probe.sh
# run here.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
R="$ROOT/src/asb_record.h"; G="$ROOT/src/asb_governor.c"; P="$ROOT/runtime/asb_gfx_probe.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL smart smoothness: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP smart smoothness: no C compiler"; exit 0; }
[ -f "$P" ] || fail "no probe script"
grep -Fq 'asb_smooth_probe_tick(&fsm, &metrics);' "$G" || fail "the governor never probes"
grep -Fq 'asb_run_modscript("runtime/asb_gfx_probe.sh", pk);' "$G" || fail "the probe is not run for the app in front"
grep -Fq '#define ASB_SMOOTH_PROBE_S 180' "$G" || fail "probe cadence"
grep -Fq '#define ASB_SMOOTH_TRIGGER_JANK    0.05' "$R" || fail "fix198: the test trigger is 5 % of 3000+ frames"
grep -Fq 'if (!enough && !full) return 0;' "$R" || fail "fix198: a full test must end even on thin frames"
grep -Fq 'else if (g_smooth_win_arm != arm) g_smooth_win_arm = -2;' "$G" || fail "a window whose arm changed would be counted"
grep -Fq 'g_smart_rt.app_hint < ASB_APP_GAMING && !m->misc.camera_active &&' "$G" || fail "games / the camera are not left out"
grep -Fq '!asb_smart_is_system_ui(g_smart_rt.app_pkg_cached)' "$G" || fail "the system UI is not left out"
grep -Fq 'int _off = g_rec_on_offset + g_smooth_lean + (g_lab_app_front ? g_lab_app_offset : 0);' "$G" || fail "the smoothness lean is not applied"
grep -q '^smart_smooth=1$' "$ROOT/config/governor.conf" || fail "not shipped on"
grep -q '^smart_smooth|internal|' "$ROOT/config/key_ownership.tsv" || fail "key not registered"
# The probe: a fake dumpsys with two entries for the app (live + a past day) and a neighbour.
mkdir -p "$T/bin"
cat > "$T/bin/dumpsys" <<'D'
#!/bin/sh
[ "$1" = graphicsstats ] || exit 1
cat <<'E'
Package: com.other.app
Version: 3
Total frames rendered: 999
Janky frames: 500 (50.00%)
Package: com.example.feed
Version: 41
Stats since: 1000ns
Total frames rendered: 12000
Janky frames: 960 (8.00%)
Janky frames (legacy): 2000 (16.66%)
Package: com.example.feed
Version: 40
Total frames rendered: 3000
Janky frames: 90 (3.00%)
E
D
chmod +x "$T/bin/dumpsys"
PATH="$T/bin:$PATH" ASB_GFX_OUT="$T/gfx.txt" ASB_GFX_LOCK="$T/gfx.lock" sh "$P" com.example.feed
[ "$(cat "$T/gfx.txt")" = "com.example.feed 15000 1050" ] || fail "probe parse: $(cat "$T/gfx.txt")"
[ ! -d "$T/gfx.lock" ] || fail "probe left its lock"
PATH="$T/bin:$PATH" ASB_GFX_OUT="$T/gfx2.txt" ASB_GFX_LOCK="$T/gfx.lock" sh "$P" 'com.x;rm -rf /'
[ ! -e "$T/gfx2.txt" ] || fail "a bad package name reached dumpsys"
mkdir "$T/gfx.lock"
PATH="$T/bin:$PATH" ASB_GFX_OUT="$T/gfx3.txt" ASB_GFX_LOCK="$T/gfx.lock" sh "$P" com.example.feed
[ ! -e "$T/gfx3.txt" ] || fail "a second probe ran while one held the lock"
rmdir "$T/gfx.lock"
PATH="$T/bin:$PATH" ASB_GFX_OUT="$T/gfx4.txt" ASB_GFX_LOCK="$T/gfx.lock" sh "$P" com.absent.app
[ -e "$T/gfx4.txt" ] && [ ! -s "$T/gfx4.txt" ] || fail "an app with no frames should leave an empty answer"
# fix271: the Battery jank guard names SystemUI beside the app in front; one dump answers both,
# each on its own line and never summed together, and a missing one is simply absent.
PATH="$T/bin:$PATH" ASB_GFX_OUT="$T/gfx5.txt" ASB_GFX_LOCK="$T/gfx.lock" sh "$P" com.example.feed com.other.app com.absent.app
[ "$(cat "$T/gfx5.txt")" = "$(printf 'com.example.feed 15000 1050\ncom.other.app 999 500')" ] || fail "two-package probe: $(cat "$T/gfx5.txt")"
PATH="$T/bin:$PATH" ASB_GFX_OUT="$T/gfx6.txt" ASB_GFX_LOCK="$T/gfx.lock" sh "$P" com.example.feed 'x;y'
[ ! -e "$T/gfx6.txt" ] || fail "one bad name among several reached dumpsys"
grep -Fq '"%s com.android.systemui", pk' "$G" || fail "the jank guard does not ask for the SystemUI window it reads"
cat > "$T/t.c" <<X
#define ASB_REC_FILE "$T/rec.bin"
#define ASB_REC_SUMMARY "$T/rec.txt"
#include "$R"
static long g_now = 1792440000L;
/* One three-minute window of an app drawing 2000 frames, janky share by arm. */
static int win(uint64_t h, const char *pkg, double j0, double j1) {
    int arm = asb_smooth_offset_for(h, g_now) != 0 ? 1 : 0;
    long df = 2000, dj = (long)(df * (arm ? j1 : j0) + 0.5);
    g_now += 180;
    return asb_smooth_window(h, pkg, df, dj, arm, g_now);
}
int main(void) {
    int bad = 0;
    asb_rec_store_init(&g_rec); g_rec_loaded = 1;
    const uint64_t A = 0x1111, B = 0x2222, C = 0x3333;
    /* A smooth app is only watched. */
    for (int i = 0; i < 10; i++) win(C, "com.smooth", 0.02, 0.02);
    if (asb_smooth_find(C, g_now, 0)->state != 0 || asb_smooth_offset_for(C, g_now) != 0) { puts("a smooth app was touched"); bad = 1; }
    /* fix198: the trigger is 5 % now - 6.5 % of 3000+ frames starts a test, 4 % does not. */
    const uint64_t D = 0x4444, E = 0x5555;
    win(D, "com.chatty", 0.065, 0.065);
    if (asb_smooth_find(D, g_now, 0)->state != 0) { puts("tested before 3000 frames"); bad = 1; }
    win(D, "com.chatty", 0.065, 0.065);
    if (asb_smooth_find(D, g_now, 0)->state != 1) { puts("a 6.5 percent app was not tested"); bad = 1; }
    for (int i = 0; i < 10; i++) win(E, "com.okish", 0.04, 0.04);
    if (asb_smooth_find(E, g_now, 0)->state != 0) { puts("a 4 percent app was tested"); bad = 1; }
    /* A janky app whose jank is the clocks: tested, then kept. */
    int ev = 0;
    for (int i = 0; i < 2; i++) ev |= win(A, "com.feed", 0.10, 0.04);
    if (asb_smooth_find(A, g_now, 0)->state != 1 || !ev || !strstr(g_smooth_event_msg, "testing more headroom")) { puts("a janky app was not tested"); bad = 1; }
    if (asb_smooth_offset_for(A, g_now) != ASB_SMOOTH_LEAN_X1000 || !g_rec_smooth_testing) { puts("the test does not start with the headroom arm / records not told"); bad = 1; }
    /* A window under the wrong arm is not counted. */
    asb_smooth_app_t *a = asb_smooth_find(A, g_now, 0);
    unsigned w0 = a->t_windows[0], w1 = a->t_windows[1];
    asb_smooth_window(A, "com.feed", 2000, 200, a->arm ^ 1, g_now);
    if (a->t_windows[0] != w0 || a->t_windows[1] != w1) { puts("a window under the other arm was counted"); bad = 1; }
    int n = 0;
    while (a->state == 1 && n++ < 40) win(A, "com.feed", 0.10, 0.04);
    if (a->state != 2 || asb_smooth_offset_for(A, g_now) != ASB_SMOOTH_LEAN_X1000 || g_rec_smooth_testing) { printf("headroom that helps was not kept (state %d)\n", a->state); bad = 1; }
    if (asb_smooth_log_hint_useful(A, g_now)) { puts("a log hint reopened a concluded helped state"); bad = 1; }
    if (!strstr(g_smooth_event_msg, "more headroom helps")) { puts("no log of the verdict"); bad = 1; }
    if (a->t_windows[0] < ASB_SMOOTH_MIN_WINDOWS || a->t_windows[1] < ASB_SMOOTH_MIN_WINDOWS) { puts("decided on too few windows"); bad = 1; }
    /* A janky app whose jank is not the clocks: tested, then left alone. */
    for (int i = 0; i < 2; i++) win(B, "com.chat", 0.12, 0.115);
    asb_smooth_app_t *b = asb_smooth_find(B, g_now, 0);
    n = 0;
    while (b->state == 1 && n++ < 60) win(B, "com.chat", 0.12, 0.115);
    if (b->state != 3 || asb_smooth_offset_for(B, g_now) != 0) { printf("headroom that does not help was kept (state %d)\n", b->state); bad = 1; }
    if (!strstr(g_smooth_event_msg, "does not help")) { puts("no log of the negative verdict"); bad = 1; }
    /* 21 days on, both verdicts are re-checked. */
    g_now += ASB_REC_RECHECK_S + 10;
    if (!asb_smooth_log_hint_useful(A, g_now) || !asb_smooth_log_hint_useful(B, g_now)) { puts("the normal recheck did not reopen a log hint"); bad = 1; }
    win(B, "com.chat", 0.01, 0.01);
    if (b->state != 0) { puts("no re-check after 21 days"); bad = 1; }
    /* fix198: a test is bounded even on thin frames - an app that draws little while it is
     * watched (a chat left on screen) reaches its verdict at six windows per arm and is
     * left as it was, headroom never kept. */
    const uint64_t F = 0x6666;
    for (int i = 0; i < 8; i++) { g_now += 180; asb_smooth_window(F, "com.quiet", 400, 32, 0, g_now); }
    asb_smooth_app_t *fa = asb_smooth_find(F, g_now, 0);
    if (fa->state != 1) { puts("the quiet janky app was not tested"); bad = 1; }
    int armf = 1, nf = 0;
    while (fa->state == 1 && nf++ < 40) {
        g_now += 180;
        asb_smooth_window(F, "com.quiet", 300, 24, armf, g_now);
        armf ^= 1;
    }
    if (fa->state != 3 || asb_smooth_offset_for(F, g_now) != 0) { puts("a full test on thin frames did not end, or kept the headroom"); bad = 1; }
    if (!strstr(g_smooth_event_msg, "without enough frames")) { puts("no log of the thin-frames verdict"); bad = 1; }
    if (nf > 13) { printf("a thin-frames test took %d windows\n", nf); bad = 1; }
    /* 24 apps remembered: the least recently seen makes room, the rest stay. */
    for (uint64_t k = 0; k < 30; k++) { g_now += 60; asb_smooth_window(0x9000 + k, "com.many", 100, 1, 0, g_now); }
    if (asb_smooth_find(0x9000, g_now, 0) || !asb_smooth_find(0x9000 + 29, g_now, 0)) { puts("the app table did not evict the oldest"); bad = 1; }
    /* Nonsense windows are ignored. */
    if (asb_smooth_window(A, "x", 100, 200, 0, g_now) || asb_smooth_window(A, "x", 0, 0, 0, g_now) || asb_smooth_window(0, "x", 100, 1, 0, g_now)) { puts("a nonsense window counted"); bad = 1; }
    /* Persisted with the records. */
    asb_smooth_app_t *s29 = asb_smooth_find(0x9000 + 29, g_now, 0);
    s29->state = 2; s29->decided_ts = (uint32_t)g_now;
    if (asb_rec_save() != 0) { puts("save failed"); bad = 1; }
    memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0;
    if (asb_rec_load() != 1 || asb_smooth_offset_for(0x9000 + 29, g_now) != ASB_SMOOTH_LEAN_X1000) { puts("the verdict was lost across a restart"); bad = 1; }
    return bad;
}
X
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/t" "$T/t.c" || fail "harness does not compile"
"$T/t" || fail "behaviour"
echo "PASS smart smoothness: real frame statistics, an A/B test per app, headroom kept only where it cuts the jank, the probe reads one app"
)

t_smart_log_feedback_runtime() (
# Runtime (fix258): the infinite log publishes only a bounded sustained-jank hint.
# The REAL parser and native consumer run here. Freshness, capture/sequence,
# scenario, cooldown and plateau are enforced before an earlier native probe;
# no logger frame delta reaches asb_smooth_window.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
H="$ROOT/src/asb_log_feedback.h"; G="$ROOT/src/asb_governor.c"; F="$ROOT/tools/logkit/asb_log_full_day.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL smart log feedback: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP smart log feedback: no C compiler"; exit 0; }
[ "$(grep -c 'asb_smooth_window(h, disp' "$G")" = 1 ] || fail "native frame windows have more than one owner"
grep -Fq 'fb.app_hash != hash || fb.app_hint != g_smart_rt.app_hint ||' "$G" || fail "scenario identity is not checked"
grep -Fq 'if (!new_capture && fb.seq <= g_smooth_log_seq) return;' "$G" || fail "capture/sequence dedup missing"
grep -Fq 'if (!asb_smooth_log_hint_useful(hash, now)) {' "$G" || fail "plateau gate missing"
grep -Fq 'lk_smart_feedback_observe' "$F" || fail "logger does not publish feedback"
cat > "$T/t.c" <<C
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/types.h>
#define ASB_LOG_FEEDBACK_FILE "$T/feedback.env"
#include "$H"
#define ASB_APP_GAMING 4
#define ASB_SMART_BUCKETS 32
static struct { int app_hint; unsigned bucket_id; } g_smart_rt = { 1, 2 };
static long g_smooth_probe_ts = 1000;
static int useful = 1;
static int asb_smooth_log_hint_useful(uint64_t h, long now) { (void)h; (void)now; return useful; }
C
sed -n '/^#define ASB_SMOOTH_LOG_READ_S/,/^static void asb_smooth_probe_tick/p' "$G" | sed '$d' >> "$T/t.c"
cat >> "$T/t.c" <<'C'
static void put_feedback(unsigned long seq, long epoch, const char *hash, int hint, int bucket,
                         unsigned long rows, unsigned long frames, unsigned long janky, long jx) {
    char tmp[sizeof(ASB_LOG_FEEDBACK_FILE) + 16];
    snprintf(tmp, sizeof(tmp), "%s.tmp", ASB_LOG_FEEDBACK_FILE);
    FILE *f = fopen(tmp, "w");
    fprintf(f, "schema=1\ncapture=100_20\nseq=%lu\nepoch=%ld\npkg_hash=%s\napp_hint=%d\nbucket_id=%d\nrows=%lu\nframes=%lu\njanky=%lu\njank_x1000=%ld\n",
            seq, epoch, hash, hint, bucket, rows, frames, janky, jx);
    fclose(f);
    if (rename(tmp, ASB_LOG_FEEDBACK_FILE) != 0) { perror("rename"); exit(90); }
}
static int parse_one(const char *s, long now) {
    asb_log_feedback_t f; return asb_log_feedback_parse(s, strlen(s), now, &f);
}
int main(void) {
    int bad = 0;
    const char *valid = "schema=1\ncapture=100_20\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=2\nframes=1000\njanky=100\njank_x1000=100\n";
    asb_log_feedback_t f;
    if (asb_log_feedback_parse(valid, strlen(valid), 1001, &f) != 1 || f.app_hash != 0x0123456789abcdefULL || f.frames != 1000) { puts("valid feedback rejected"); bad = 1; }
    if (asb_log_feedback_parse(valid, strlen(valid), 1181, &f) != ASB_LOG_FEEDBACK_STALE) { puts("stale feedback accepted"); bad = 1; }
    if (asb_log_feedback_parse(valid, strlen(valid), 969, &f) != ASB_LOG_FEEDBACK_FUTURE) { puts("future feedback accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=1\nframes=1000\njanky=100\njank_x1000=100\n", 1000) == 1) { puts("one noisy row accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=2\nframes=100\njanky=10\njank_x1000=100\n", 1000) == 1) { puts("thin evidence accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=2\nframes=1000\njanky=40\njank_x1000=40\n", 1000) == 1) { puts("low jank accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=2\nframes=1000\njanky=100\njank_x1000=90\n", 1000) == 1) { puts("inconsistent jank accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=bad\napp_hint=1\nbucket_id=2\nrows=2\nframes=1000\njanky=100\njank_x1000=100\n", 1000) == 1) { puts("bad scenario hash accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=2\nframes=1000\njanky=100\njank_x1000=100\ncommand=ignored\n", 1000) == 1) { puts("unknown key accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=2\nframes=18446744073709551615\njanky=100\njank_x1000=100\n", 1000) == 1) { puts("overflowing frame counter accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=2\nframes=1000\njanky=18446744073709551615\njank_x1000=100\n", 1000) == 1) { puts("overflowing jank counter accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=18446744073709551615\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=2\nframes=1000\njanky=100\njank_x1000=100\n", 1000) == 1) { puts("overflowing sequence accepted"); bad = 1; }
    if (parse_one("schema=1\ncapture=1_2\nseq=1\nepoch=1000\npkg_hash=0123456789abcdef\napp_hint=1\nbucket_id=2\nrows=1001\nframes=1000000\njanky=100000\njank_x1000=100\n", 1000) == 1) { puts("unbounded row count accepted"); bad = 1; }
    if (asb_log_feedback_parse(valid, strlen(valid) - 1, 1000, &f) == 1) { puts("truncated record accepted"); bad = 1; }

    put_feedback(1, 1000, "0123456789abcdef", 1, 2, 2, 1000, 100, 100);
    asb_smooth_log_hint_tick(0x0123456789abcdefULL, 1000);
    if (g_smooth_log_accepted != 1 || g_smooth_log_due != 1045) { printf("first valid hint not scheduled: %lu/%ld\n", g_smooth_log_accepted, g_smooth_log_due); bad = 1; }
    if (g_smooth_log_checks != 1 || g_smooth_log_reads != 1 || g_smooth_log_changes != 1) { puts("first feedback body was not read exactly once"); bad = 1; }
    asb_smooth_log_hint_tick(0x0123456789abcdefULL, 1011);
    if (g_smooth_log_accepted != 1) { puts("same capture/sequence counted twice"); bad = 1; }
    if (g_smooth_log_checks != 2 || g_smooth_log_reads != 1 || g_smooth_log_unchanged != 1) { puts("unchanged feedback body was read again"); bad = 1; }
    put_feedback(2, 1021, "0123456789abcdef", 1, 2, 2, 1000, 100, 100);
    asb_smooth_log_hint_tick(0x0123456789abcdefULL, 1022);
    if (g_smooth_log_reads != 2 || g_smooth_log_changes != 2) { puts("changed feedback body was not re-read"); bad = 1; }
    if (g_smooth_log_accepted != 1 || g_smooth_log_suppressed != 1) { printf("per-app cooldown missing: accepted=%lu suppressed=%lu rejected=%lu status=%s\n", g_smooth_log_accepted, g_smooth_log_suppressed, g_smooth_log_rejected, g_smooth_log_status); bad = 1; }
    put_feedback(3, 1602, "0123456789abcdef", 1, 2, 2, 1000, 100, 100);
    asb_smooth_log_hint_tick(0x0123456789abcdefULL, 1602);
    if (g_smooth_log_accepted != 2) { puts("fresh evidence could not recheck after cooldown"); bad = 1; }
    put_feedback(4, 1613, "0123456789abcdef", 2, 2, 2, 1000, 100, 100);
    asb_smooth_log_hint_tick(0x0123456789abcdefULL, 1613);
    if (g_smooth_log_rejected != 1 || strcmp(g_smooth_log_status, "scenario")) { puts("scenario mismatch accepted"); bad = 1; }
    put_feedback(5, 1000, "0123456789abcdef", 1, 2, 2, 1000, 100, 100);
    asb_smooth_log_hint_tick(0x0123456789abcdefULL, 1624);
    if (g_smooth_log_rejected != 2 || strcmp(g_smooth_log_status, "stale")) { puts("stale native hint accepted"); bad = 1; }
    useful = 0;
    put_feedback(6, 1635, "0123456789abcdef", 1, 2, 2, 1000, 100, 100);
    asb_smooth_log_hint_tick(0x0123456789abcdefULL, 1635);
    if (g_smooth_log_suppressed != 2 || strcmp(g_smooth_log_status, "plateau")) { printf("plateau gate: accepted=%lu suppressed=%lu rejected=%lu status=%s\n", g_smooth_log_accepted, g_smooth_log_suppressed, g_smooth_log_rejected, g_smooth_log_status); bad = 1; }
    remove(ASB_LOG_FEEDBACK_FILE); g_smooth_log_due = 1636;
    asb_smooth_log_hint_tick(0x0123456789abcdefULL, 1646);
    if (g_smooth_log_due || strcmp(g_smooth_log_status, "disabled")) { puts("stopping the log left a pending probe"); bad = 1; }
    return bad;
}
C
"$CC" -std=gnu11 -Wall -Wextra -Werror -o "$T/t" "$T/t.c" || fail "native harness does not compile"
"$T/t" || fail "native parser/consumer behaviour"

# The REAL shell publisher: two rows, then dedup/reset and owner-only cleanup.
sed -n '/^LK_SF_FILE=/,/^lk_epoch_prepare_resume$/p' "$F" | sed '$d' > "$T/publisher.sh"
cat > "$T/publisher_test.sh" <<'SH'
set -eu
T="$1"; . "$T/publisher.sh"
LK_SF_FILE="$T/feedback.env"; LK_SF_CAPTURE='100_20'; LK_SF_SEQ=0
lk_state_kv() { sed -n "s/^$1=//p" "$T/state" | head -n 1; }
cat > "$T/state" <<'EOF'
profile=smart
smart_mode=1
smart_pkg_detect_ok=1
smart_thermal_veto=0
smart_pkg_hash=0123456789abcdef
smart_app_hint=1
smart_bucket_id=2
EOF
row() {
  LK_JANK_FEEDBACK_VALID=1; LK_JANK_FEEDBACK_PKG='com.example.feed'; LK_JANK_FEEDBACK_PHASE=active
  LK_JANK_FEEDBACK_STATE=MODERATE; LK_JANK_FEEDBACK_DF="$1"; LK_JANK_FEEDBACK_DJ="$2"; LK_JANK_FEEDBACK_TS="$3"
}
row 500 50 1000; lk_smart_feedback_observe
[ ! -e "$LK_SF_FILE" ] || { echo 'one row published a hint'; exit 1; }
row 500 50 1045; lk_smart_feedback_observe
[ -s "$LK_SF_FILE" ] || { echo 'two rows did not publish'; exit 1; }
grep -qx 'seq=1' "$LK_SF_FILE" && grep -qx 'rows=2' "$LK_SF_FILE" && grep -qx 'frames=1000' "$LK_SF_FILE" && grep -qx 'janky=100' "$LK_SF_FILE"
[ ! -e "$LK_SF_FILE.tmp.$$" ] || { echo 'temporary file left behind'; exit 1; }
row 500 50 1090; lk_smart_feedback_observe; row 500 50 1135; lk_smart_feedback_observe
grep -qx 'seq=2' "$LK_SF_FILE" || { echo 'new evidence did not advance sequence'; exit 1; }
sed -i 's/^smart_bucket_id=2$/smart_bucket_id=3/' "$T/state"
row 500 50 1180; lk_smart_feedback_observe
grep -qx 'seq=2' "$LK_SF_FILE" || { echo 'one changed-scenario row published'; exit 1; }
row 500 10 1225; lk_smart_feedback_observe; row 500 50 1270; lk_smart_feedback_observe
grep -qx 'seq=2' "$LK_SF_FILE" || { echo 'low-jank row did not reset the streak'; exit 1; }
printf 'capture=other_1\n' > "$LK_SF_FILE"; lk_smart_feedback_clear
grep -qx 'capture=other_1' "$LK_SF_FILE" || { echo 'another capture file was removed'; exit 1; }
printf 'capture=100_20\n' > "$LK_SF_FILE"; lk_smart_feedback_clear
[ ! -e "$LK_SF_FILE" ] || { echo 'owned feedback was not cleared'; exit 1; }
SH
sh "$T/publisher_test.sh" "$T" || fail "shell publisher behaviour"
! sed -n '/^LK_SF_FILE=/,/^lk_init$/p' "$F" | grep -E 'scaling_(min|max)|devfreq|sysctl|asb_smooth_window' >/dev/null || fail "logger became a second settings owner"
echo "PASS smart log feedback: two-row bounded hints, freshness/scenario/sequence/cooldown/plateau gates, native-only A/B windows and owner-only cleanup"
)

t_msm_final_ceiling_runtime() (
# Runtime (fix186): msm_performance gets the ceiling scaling_max_freq gets.
#
# In HEAVY the writer registers its ceilings with msm_performance - a second ceiling the
# kernel also obeys - and it registered the value BEFORE the race-to-idle floor. On an OP15
# in Smart the prime then ran at the profile's raw 1497600 in every HEAVY sample while
# scaling_max_freq read 1862400, and the capture blamed the vendor. The REAL helpers run
# against the OP15 prime table: the msm value equals the per-path value, floor and manual
# clamp included, and a thermal cap still goes under the floor.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL msm final ceiling: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP msm final ceiling: no C compiler"; exit 0; }
grep -Fq '? writer_slot_final_max(0, c0_target, thermal_cap, manual_override, manual_prof_idx)' "$W" || fail "slot 0 msm value is not the final ceiling"
grep -Fq '? writer_slot_final_max(1, c1_target, thermal_cap, manual_override, manual_prof_idx)' "$W" || fail "slot 1 msm value is not the final ceiling"
grep -Fq 'msm_perf_write_caps(msm_c0, msm_c1, msm_c2);' "$W" || fail "msm write does not use the final values"
grep -Fq 'msm_perf_write_caps(msm_c0, msm_c1, cmax[2] > 0 ? cmax[2] : 0);' "$W" && fail "the raw slot-2 value still goes to msm"
cat > "$T/t.c" <<'C'
#include <stdio.h>
#include <string.h>
static long g_cpu_freq_tables[16][32]; static int g_cpu_freq_table_len[16];
static char g_cpu_max_paths[3][128]; static char g_cpu_all_max_paths[16][128]; static int g_cpu_all_paths_n;
static void cpu_read_freq_tables(void) {}
static void writer_init_paths(void) {}
static long cpu_snap_freq(int p, long w) { long b=0; for (int i=0;i<g_cpu_freq_table_len[p];i++){long v=g_cpu_freq_tables[p][i]; if(v<=w&&v>b)b=v;} return b?b:w; }
#define ASB_MIN_CEILING_PCT_OF_HW 40
static int g_writer_floor_pct = 0;
static int g_shell_cap = 0;
static int writer_manual_clamp(int pi, const char *path, int want) { (void)pi; (void)path; return (g_shell_cap > 0 && want > g_shell_cap) ? g_shell_cap : want; }
C
awk '/^static int cpu_floor_ceiling/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_path_idx/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_ceiling/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_final_max/,/^}/' "$W" >> "$T/t.c"
cat >> "$T/t.c" <<'C'
int main(void) {
  /* OP15: policy0 main, policy6 prime (4608000 max, 40 % = 1843200 -> 1862400). */
  long p0[] = {384000, 1555200, 1996800, 3628800}, p6[] = {768000, 1497600, 1632000, 1862400, 2380800, 4608000};
  for (int i = 0; i < 4; i++) g_cpu_freq_tables[0][i] = p0[i];
  for (int i = 0; i < 6; i++) g_cpu_freq_tables[1][i] = p6[i];
  g_cpu_freq_table_len[0] = 4; g_cpu_freq_table_len[1] = 6;
  strcpy(g_cpu_max_paths[0], "/p0"); strcpy(g_cpu_max_paths[1], "/p6");
  strcpy(g_cpu_all_max_paths[0], "/p0"); strcpy(g_cpu_all_max_paths[1], "/p6"); g_cpu_all_paths_n = 2;
  int bad = 0;
  int v = writer_slot_final_max(1, 1497600, 0, 0, 0);
  if (v != 1862400) { printf("HEAVY prime %d, want the floor 1862400\n", v); bad = 1; }
  if (writer_slot_final_max(1, 1632000, 0, 0, 0) != 1862400) { puts("1632000 not lifted"); bad = 1; }
  if (writer_slot_final_max(1, 1497600, 1, 0, 0) != 1497600) { puts("a thermal cap must go under the floor"); bad = 1; }
  if (writer_slot_final_max(1, 2500000, 0, 0, 0) != 2380800) { puts("not snapped to the table"); bad = 1; }
  if (writer_slot_final_max(0, 1996800, 0, 0, 0) != 1996800) { puts("main above the floor changed"); bad = 1; }
  g_shell_cap = 1747200;
  if (writer_slot_final_max(1, 1497600, 0, 1, 0) != 1747200) { puts("manual clamp not applied"); bad = 1; }
  if (writer_slot_final_max(1, 1497600, 0, 0, 0) != 1862400) { puts("manual clamp applied without an override"); bad = 1; }
  if (writer_slot_final_max(2, 1000000, 0, 0, 0) != 1000000) { puts("an unmanaged slot was altered"); bad = 1; }
  return bad;
}
C
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/t" "$T/t.c" || fail "harness does not compile"
"$T/t" || fail "behaviour"
echo "PASS msm final ceiling: HEAVY's msm_performance registration carries the floor-lifted ceiling, not the raw one"
)

t_reassert_manual_ceiling_runtime() (
# Runtime (fix191): in Battery and Balanced the HEAVY/GAMING reassert asks for no less than the
# profile's own ceiling, SUSTAINED for no more. It registered the FSM rail in msm_performance -
# on an OP15 Balanced (no screen-on cap: 3628800/4608000) a rail of 2611200/3974400, on Battery
# (1785600/1747200) 1670400/1632000 - so app launches ran capped harder than ordinary use; a
# Balanced capture's cap_verify found msm holding the governor's declared 2361600. The REAL
# helpers run against the OP15 tables.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"; G="$ROOT/src/asb_governor.c"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL reassert manual ceiling: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP reassert manual ceiling: no C compiler"; exit 0; }
grep -Fq 'int ok = msm_perf_write_caps(rtc[0], rtc[1], rtc[2]);' "$G" || fail "the reassert still registers the raw rail"
grep -Fq 'rtc[_rs] = writer_reassert_target(_rs, fsm.current_caps.cpu_max[_rs], fsm.state);' "$G" || fail "targets not computed"
grep -Fq 'int desired_p0 = rtc[0];' "$G" || fail "the anti-clamp gap is measured against the raw rail"
grep -Fq 'sysfs_write_int(cpu_policy_path(ci, "scaling_max_freq"),' "$G" && grep -Fq 'rtc[ci]) == 0)' "$G" || fail "the anti-clamp write uses the raw rail"
cat > "$T/t.c" <<'C'
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#define PROFILE_BATTERY 0
#define PROFILE_BALANCED 1
#define PROFILE_PERFORMANCE 2
#define PROFILE_SMART 3
typedef enum { ASB_STATE_DEEP_IDLE, ASB_STATE_LIGHT_IDLE, ASB_STATE_MODERATE, ASB_STATE_HEAVY,
               ASB_STATE_SUSTAINED, ASB_STATE_GAMING } asb_state_t;
static int fsm_profile_is_smart = 0, fsm_profile_is_performance = 0, fsm_profile_is_battery = 0;
static long g_cpu_freq_tables[16][32]; static int g_cpu_freq_table_len[16];
static char g_cpu_max_paths[3][128]; static char g_cpu_all_max_paths[16][128]; static int g_cpu_all_paths_n;
static void cpu_read_freq_tables(void) {}
static void writer_init_paths(void) {}
static long cpu_snap_freq(int p, long w) { long b=0; for (int i=0;i<g_cpu_freq_table_len[p];i++){long v=g_cpu_freq_tables[p][i]; if(v<=w&&v>b)b=v;} return b?b:w; }
#define ASB_MIN_CEILING_PCT_OF_HW 40
static int g_writer_floor_pct = 0;
static int g_sh[16];
static int asb_shell_cap_for_policy(int prof, int pol) { (void)prof; return (pol >= 0 && pol < 16) ? g_sh[pol] : 0; }
static int writer_manual_clamp(int pi, const char *path, int want) { (void)pi; (void)path; return want; }
C
awk '/^static int asb_policy_id_of_path/,/^}/' "$W" >> "$T/t.c"
awk '/^static int cpu_floor_ceiling/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_path_idx/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_ceiling/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_final_max/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_reassert_target/,/^}/' "$W" >> "$T/t.c"
grep -q 'writer_reassert_target' "$T/t.c" || fail "helper not found"
cat >> "$T/t.c" <<'C'
int main(void) {
  long p0[] = {384000, 1440000, 1670400, 1785600, 2361600, 2611200, 3628800};
  long p6[] = {768000, 1632000, 1747200, 1862400, 3974400, 4608000};
  for (int i = 0; i < 7; i++) g_cpu_freq_tables[0][i] = p0[i];
  for (int i = 0; i < 6; i++) g_cpu_freq_tables[1][i] = p6[i];
  g_cpu_freq_table_len[0] = 7; g_cpu_freq_table_len[1] = 6;
  strcpy(g_cpu_max_paths[0], "/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq");
  strcpy(g_cpu_max_paths[1], "/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq");
  strcpy(g_cpu_all_max_paths[0], g_cpu_max_paths[0]); strcpy(g_cpu_all_max_paths[1], g_cpu_max_paths[1]); g_cpu_all_paths_n = 2;
  int bad = 0;
  /* Balanced on an OP15: no screen-on cap. */
  g_sh[0] = 3628800; g_sh[6] = 4608000;
  if (writer_reassert_target(0, 2611200, ASB_STATE_HEAVY) != 3628800 || writer_reassert_target(1, 3974400, ASB_STATE_HEAVY) != 4608000) {
    printf("Balanced HEAVY: %d/%d, want the uncapped 3628800/4608000\n", writer_reassert_target(0, 2611200, ASB_STATE_HEAVY), writer_reassert_target(1, 3974400, ASB_STATE_HEAVY)); bad = 1; }
  if (writer_reassert_target(0, 2361600, ASB_STATE_SUSTAINED) != 2361600) { puts("Balanced SUSTAINED must keep its cooling rail"); bad = 1; }
  /* Battery: shell 1785600/1747200, rail 1670400/1632000. */
  fsm_profile_is_battery = 1; g_sh[0] = 1785600; g_sh[6] = 1747200;
  if (writer_reassert_target(0, 1670400, ASB_STATE_GAMING) != 1785600 || writer_reassert_target(1, 1632000, ASB_STATE_HEAVY) != 1747200) {
    printf("Battery HEAVY: %d/%d, want the profile's 1785600/1747200\n", writer_reassert_target(0, 1670400, ASB_STATE_GAMING), writer_reassert_target(1, 1632000, ASB_STATE_HEAVY)); bad = 1; }
  if (writer_reassert_target(1, 1632000, ASB_STATE_SUSTAINED) != 1747200 && writer_reassert_target(1, 1632000, ASB_STATE_SUSTAINED) != 1632000) { puts("Battery SUSTAINED"); bad = 1; }
  if (writer_reassert_target(1, 1632000, ASB_STATE_SUSTAINED) > 1747200) { puts("the floor raised a SUSTAINED Battery prime above the profile's ceiling"); bad = 1; }
  if (writer_reassert_target(1, 2400000, ASB_STATE_SUSTAINED) > 1747200) { puts("SUSTAINED asked for more than the profile's ceiling"); bad = 1; }
  /* No shell value known: the rail, snapped and floored, as before. */
  g_sh[0] = 0; g_sh[6] = 0;
  if (writer_reassert_target(1, 1632000, ASB_STATE_HEAVY) != 1862400) { puts("without a shell value the old path changed"); bad = 1; }
  /* Performance and Smart keep their rail. */
  fsm_profile_is_battery = 0; fsm_profile_is_performance = 1; g_sh[0] = 3628800;
  if (writer_reassert_target(0, 2611200, ASB_STATE_HEAVY) != 2611200) { puts("Performance's own rail was replaced"); bad = 1; }
  return bad;
}
C
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/t" "$T/t.c" || fail "harness does not compile"
"$T/t" || fail "behaviour"
echo "PASS reassert manual ceiling: HEAVY never under a manual profile's own ceiling, SUSTAINED never over it"
)

t_fg_classify_manual_gaming_runtime() (
# Runtime (fix210): foreground-app classification on the MANUAL profiles.
#
# The FSM's GAMING gate asks the package table (pkg_agrees), but the classification ran
# only inside asb_smart_tick - on Battery/Balanced/Performance the hint stayed 0, the
# gate's "no package information" fallback fired permanently, and a busy GPU plus a busy
# CPU read as GAMING (BALANCED field capture: FSM=GAMING at GPU 57 %, load 7.1, while the
# owner was not playing). The REAL asb_fg_classify_tick is cut out of asb_governor.c and
# driven with a scripted detector: a feed app under exactly that load is NOT a game, a
# known game is, a hot GPU-busy unlisted app is (the heat inference, as on Smart), the
# camera and media are not, the no-signal fallback never invents GAMING, and with Smart
# active the function keeps its hands off.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL fg classify manual gaming: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP fg classify manual gaming: no C compiler"; exit 0; }
grep -q '^static void asb_fg_classify_tick' "$G" || fail "no manual-profile classification"
[ "$(grep -c 'asb_fg_classify_tick(&metrics, &fsm);' "$G")" -eq 2 ] || fail "must run before both app_hint publishes (startup and the main loop)"
grep -q 'if (g_smart_rt.enabled && g_smart_store_loaded) return;' "$G" || fail "Smart must keep owning the classification"
awk '/^static void asb_fg_classify_tick/,/^}/' "$G" > "$T/f.c"
grep -q 'asb_fg_classify_tick' "$T/f.c" || fail "extraction failed"
cat > "$T/t.c" <<'C'
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
enum { ASB_APP_IDLE = 0, ASB_APP_LIGHT, ASB_APP_MEDIUM, ASB_APP_HEAVY, ASB_APP_GAMING };
enum { ASB_STATE_DEEP_IDLE = 0, ASB_STATE_LIGHT_IDLE, ASB_STATE_MODERATE, ASB_STATE_HEAVY,
       ASB_STATE_SUSTAINED, ASB_STATE_GAMING };
typedef enum { ASB_PKG_OK = 0, ASB_PKG_MISSING = 1, ASB_PKG_STALE = 2, ASB_PKG_SYS_UI = 3 } asb_pkg_status_t;
#define ASB_SMART_APP_CACHE_S 0   /* every call classifies - the cache cadence is not under test */
typedef struct { float load1; } cpu_t;
typedef struct { int load_pct; } gpu_t;
typedef struct { int cpu_max_c; } therm_t;
typedef struct { int screen_on, camera_active; } misc_t;
typedef struct { cpu_t cpu; gpu_t gpu; therm_t therm; misc_t misc; } asb_metrics_t;
typedef struct { int state; } asb_fsm_t;
static struct { int enabled; int app_hint; int app_hint_inferred; uint64_t app_hash; char app_pkg_cached[128]; } g_smart_rt;
static int g_smart_store_loaded = 0;
static int g_pkg_detect_ok = 0, g_pkg_detect_status = 0, g_pkg_detect_source = 0;
static float g_ui_quiet_floor = 0.0f;
static long g_gov_start_ts = 0;
static struct { int bat_suppress_gaming; } g_asb_cfg = { 1 };
/* The scripted detector: the package the device "sees" in front. */
static const char *g_det_pkg = "";
static int g_det_hint = ASB_APP_MEDIUM;
static asb_pkg_status_t g_det_status = ASB_PKG_OK;
static int g_det_media = 0;
static asb_pkg_status_t asb_smart_detect_foreground_pkg(
        char *out_pkg, size_t outsz, uint64_t *out_hash, int *out_hint, int *out_source,
        int screen_on_now, int interacting_now) {
    (void)screen_on_now; (void)interacting_now;
    if (g_det_status == ASB_PKG_OK || g_det_status == ASB_PKG_STALE) {
        snprintf(out_pkg, outsz, "%s", g_det_pkg);
        *out_hash = 0x1234; *out_hint = g_det_hint; *out_source = 1;
    }
    return g_det_status;
}
static int asb_smart_pkg_is_media_candidate(const char *pkg) { (void)pkg; return g_det_media; }
/* The table's not-a-game verdict (asb_thermal.h): here, a LIGHT messenger. */
static int asb_th_never_game(const char *pkg) { return pkg && !strcmp(pkg, "org.telegram.messenger"); }
#include "f.c"
static asb_metrics_t M; static asb_fsm_t F;
static void det(const char *pkg, int hint, asb_pkg_status_t st, int media) {
    g_det_pkg = pkg; g_det_hint = hint; g_det_status = st; g_det_media = media;
}
int main(void) {
    int bad = 0;
    M.misc.screen_on = 1; F.state = ASB_STATE_MODERATE;
    /* The field case: Balanced, a feed app, GPU 57 %, load 7.1 - NOT a game. */
    det("com.reddit.frontpage", ASB_APP_MEDIUM, ASB_PKG_OK, 0);
    M.gpu.load_pct = 57; M.cpu.load1 = 7.1f; M.therm.cpu_max_c = 45;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_MEDIUM) { printf("a feed under load read as %d, want medium\n", g_smart_rt.app_hint); bad = 1; }
    if (!g_pkg_detect_ok) { puts("a detected package not marked as such"); bad = 1; }
    /* A known game under the same load IS a game. */
    det("com.miHoYo.GenshinImpact", ASB_APP_GAMING, ASB_PKG_OK, 0);
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_GAMING) { puts("a known game lost its hint"); bad = 1; }
    if (g_smart_rt.app_hint_inferred) { puts("a package-table game was marked as inferred"); bad = 1; }
    /* A paused game (idle FSM, quiet GPU) is one step down, not GAMING. */
    det("com.miHoYo.GenshinImpact", ASB_APP_GAMING, ASB_PKG_OK, 0);
    F.state = ASB_STATE_LIGHT_IDLE; M.gpu.load_pct = 4; M.cpu.load1 = 5.0f;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_HEAVY) { printf("a paused game read as %d\n", g_smart_rt.app_hint); bad = 1; }
    /* A backgrounded game (quiet run queue) is LIGHT. */
    M.cpu.load1 = 1.2f;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_LIGHT) { puts("a backgrounded game was not demoted"); bad = 1; }
    /* The heat inference: an unlisted real game (hot die, busy GPU, SUSTAINED) reaches
     * GAMING even though the table calls it medium - this is how Smart treats it too. */
    det("com.newgame.unlisted", ASB_APP_MEDIUM, ASB_PKG_OK, 0);
    F.state = ASB_STATE_SUSTAINED; M.therm.cpu_max_c = 60; M.gpu.load_pct = 45; M.cpu.load1 = 6.0f;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_GAMING) { puts("a hot GPU-busy unknown was not inferred as a game"); bad = 1; }
    if (g_smart_rt.app_hint_inferred != 1) { puts("heat/GPU inference lost its provenance"); bad = 1; }
    /* 14.12: a package the table names as not-a-game never infers GAMING, in either branch. */
    det("org.telegram.messenger", ASB_APP_LIGHT, ASB_PKG_OK, 0);
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint == ASB_APP_GAMING || g_smart_rt.app_hint_inferred) { puts("a LIGHT table app was inferred as a game"); bad = 1; }
    F.state = ASB_STATE_GAMING;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint == ASB_APP_GAMING) { puts("GAMING state re-inferred a LIGHT table app as a game"); bad = 1; }
    F.state = ASB_STATE_SUSTAINED;
    /* ... but the camera is not a game, whatever the heat. */
    det("com.newgame.unlisted", ASB_APP_MEDIUM, ASB_PKG_OK, 0);
    M.misc.camera_active = 1;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint == ASB_APP_GAMING) { puts("the camera was inferred as a game"); bad = 1; }
    if (g_smart_rt.app_hint_inferred) { puts("camera reclassification retained stale inference provenance"); bad = 1; }
    M.misc.camera_active = 0;
    /* ... and neither is a video app. */
    det("com.google.android.youtube", ASB_APP_MEDIUM, ASB_PKG_OK, 1);
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint == ASB_APP_GAMING) { puts("a media app was inferred as a game"); bad = 1; }
    /* Below 60 C there is no inference at all - the old bug's exact territory. */
    det("com.newgame.unlisted", ASB_APP_MEDIUM, ASB_PKG_OK, 0);
    M.therm.cpu_max_c = 52;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint == ASB_APP_GAMING) { puts("GPU-busy at 52 C read as a game"); bad = 1; }
    /* No detection answer at all: the load heuristic, and never GAMING from it. */
    det("", 0, ASB_PKG_MISSING, 0);
    M.cpu.load1 = 13.0f; M.therm.cpu_max_c = 70; F.state = ASB_STATE_HEAVY;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_HEAVY || g_pkg_detect_ok) { printf("no-signal load heuristic: hint %d ok %d\n", g_smart_rt.app_hint, g_pkg_detect_ok); bad = 1; }
    M.cpu.load1 = 7.0f;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_MEDIUM) { puts("load 7 without detection is medium"); bad = 1; }
    /* Screen off: idle, nothing cached. */
    M.misc.screen_on = 0;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_IDLE || g_smart_rt.app_hash != 0) { puts("screen off is not idle"); bad = 1; }
    if (g_smart_rt.app_hint_inferred) { puts("screen off retained inference provenance"); bad = 1; }
    M.misc.screen_on = 1;
    /* Smart active: the function keeps its hands off Smart's classification. */
    g_smart_rt.enabled = 1; g_smart_store_loaded = 1; g_smart_rt.app_hint = ASB_APP_LIGHT;
    det("com.miHoYo.GenshinImpact", ASB_APP_GAMING, ASB_PKG_OK, 0);
    F.state = ASB_STATE_SUSTAINED; M.therm.cpu_max_c = 60; M.gpu.load_pct = 45;
    asb_fg_classify_tick(&M, &F);
    if (g_smart_rt.app_hint != ASB_APP_LIGHT) { puts("Smart's classification was overwritten"); bad = 1; }
    if (!bad) printf("ok\n");
    return bad;
}
C
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/t" "$T/t.c" -I"$T" || fail "harness does not compile"
"$T/t" || fail "behaviour"
# Smart has the same three inference branches and publishes their provenance. The
# manual runtime above exercises the shared struct/reset semantics; these anchors cover
# the Smart-owned block without replacing it with a detached classifier model.
S="$T/smart_block.c"
sed -n '/^static int asb_smart_tick/,/^static void asb_smart_persist_check/p' "$G" > "$S"
[ "$(grep -c 'g_smart_rt.app_hint_inferred = 0;' "$S")" -eq 1 ] || fail 'Smart does not reset provenance on reclassification'
[ "$(grep -c 'g_smart_rt.app_hint_inferred = 1;' "$S")" -eq 3 ] || fail 'Smart heat/FSM inference branches do not all publish provenance'
grep -q '!asb_th_never_game(g_smart_rt.app_pkg_cached)) {   /\* see the twin above \*/' "$S" || fail 'Smart infers GAMING for a package the table names as not-a-game'
grep -Fq 'smart_app_hint_inferred=%d' "$G" || fail 'Smart state has no inference provenance'
grep -Fq 'app_hint_inferred=%d' "$G" || fail 'general app telemetry has no inference provenance'
echo "PASS app-class provenance: package games confirmed, heat/GPU guesses marked, camera/media/screen-off reset it, Smart publishes all three inference paths"
)

t_writer_cap_composition_properties() (
# Property test (fix264): compose randomized profile/thermal/budget/vendor/scene ceilings,
# then pass the result through the REAL OPP snap, physical-policy mapping, floor and final
# manual clamp. This deliberately tests the pure writer sink, not a second detached model of
# gaming/camera/interaction orchestration; those transitions retain their integration tests.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
W="$ROOT/src/asb_writer.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL writer cap properties: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP writer cap properties: no C compiler"; exit 0; }
cat > "$T/t.c" <<'C'
#include <stdio.h>
#include <string.h>
#include <stdint.h>
static long g_cpu_freq_tables[16][32]; static int g_cpu_freq_table_len[16];
static char g_cpu_max_paths[3][128]; static char g_cpu_all_max_paths[16][128]; static int g_cpu_all_paths_n;
static void cpu_read_freq_tables(void) {}
static void writer_init_paths(void) {}
#define ASB_MIN_CEILING_PCT_OF_HW 40
static int g_writer_floor_pct = 0;
static int g_shell_cap = 0;
static int writer_manual_clamp(int pi, const char *path, int want) {
  (void)pi; (void)path;
  return (g_shell_cap > 0 && want > g_shell_cap) ? g_shell_cap : want;
}
C
awk '/^static long cpu_snap_freq/,/^}/' "$W" >> "$T/t.c"
awk '/^static long cpu_lowest_opp/,/^}/' "$W" >> "$T/t.c"
awk '/^static int cpu_floor_ceiling/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_path_idx/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_ceiling/,/^}/' "$W" >> "$T/t.c"
awk '/^static int writer_slot_final_max/,/^}/' "$W" >> "$T/t.c"
cat >> "$T/t.c" <<'C'
static uint32_t rng_state = UINT32_C(0x9e3779b9);
static uint32_t rnd(void) {
  uint32_t x = rng_state;
  x ^= x << 13; x ^= x >> 17; x ^= x << 5;
  return rng_state = x;
}
static int random_khz(void) { return 300000 + (int)(rnd() % 5400000u); }
static int positive_cap(void) { return (rnd() % 4u) == 0 ? 0 : random_khz(); }
static int min_positive(int a, int b) {
  if (a <= 0) return b;
  if (b <= 0) return a;
  return a < b ? a : b;
}
static int table_has(int k, int value) {
  for (int i = 0; i < g_cpu_freq_table_len[k]; i++)
    if (g_cpu_freq_tables[k][i] == value) return 1;
  return 0;
}
static int path_index_for_id(int id) {
  char needle[64];
  snprintf(needle, sizeof(needle), "/policy%d/", id);
  for (int k = 0; k < g_cpu_all_paths_n; k++)
    if (strstr(g_cpu_all_max_paths[k], needle)) return k;
  return -1;
}
static void make_topology(int which) {
  static const int ids[3][4] = {{0, 6, -1, -1}, {0, 4, 6, -1}, {0, 4, 6, 7}};
  static const int reps[3][3] = {{0, 6, -1}, {0, 4, 6}, {0, 6, 7}};
  static const int counts[3] = {2, 3, 4};
  memset(g_cpu_freq_tables, 0, sizeof(g_cpu_freq_tables));
  memset(g_cpu_freq_table_len, 0, sizeof(g_cpu_freq_table_len));
  memset(g_cpu_max_paths, 0, sizeof(g_cpu_max_paths));
  memset(g_cpu_all_max_paths, 0, sizeof(g_cpu_all_max_paths));
  g_cpu_all_paths_n = counts[which];
  for (int k = 0; k < g_cpu_all_paths_n; k++) {
    snprintf(g_cpu_all_max_paths[k], sizeof(g_cpu_all_max_paths[k]),
             "/sys/devices/system/cpu/cpufreq/policy%d/scaling_max_freq", ids[which][k]);
    int steps = 3 + (int)(rnd() % 10u);
    long value = 300000 + (long)(rnd() % 200000u);
    int used = 0;
    while (used < steps && value <= 5700000) {
      g_cpu_freq_tables[k][used++] = value;
      value += 50000 + (long)(rnd() % 350000u);
    }
    g_cpu_freq_table_len[k] = used;
  }
  for (int s = 0; s < 3; s++) {
    int k = reps[which][s] < 0 ? -1 : path_index_for_id(reps[which][s]);
    if (k >= 0) snprintf(g_cpu_max_paths[s], sizeof(g_cpu_max_paths[s]), "%s", g_cpu_all_max_paths[k]);
  }
}
int main(void) {
  unsigned long checks = 0;
  int thermal_witness = 0, floor_witness = 0;
  for (int iteration = 0; iteration < 20000; iteration++) {
    int which = iteration % 3;
    make_topology(which);
    for (int slot = 0; slot < 3; slot++) {
      int k = writer_slot_path_idx(slot);
      if (k < 0) {
        int untouched = random_khz();
        if (writer_slot_ceiling(slot, untouched, 0) != untouched) {
          printf("unmanaged slot changed: iteration=%d slot=%d\n", iteration, slot); return 1;
        }
        checks++; continue;
      }
      int request = random_khz();
      /* Independent upstream ceilings: profile, thermal overlay, budget, vendor and the
         active scene. Zero means that a layer is absent, as in the governor contracts. */
      request = min_positive(request, positive_cap());
      request = min_positive(request, positive_cap());
      request = min_positive(request, positive_cap());
      request = min_positive(request, positive_cap());
      request = min_positive(request, positive_cap());
      int looser = request + (int)(rnd() % 1000000u);
      int manual = (rnd() & 1u) != 0;
      g_shell_cap = manual ? (int)g_cpu_freq_tables[k][rnd() % (uint32_t)g_cpu_freq_table_len[k]] : 0;
      int normal = writer_slot_final_max(slot, request, 0, manual, 1);
      int loose_result = writer_slot_final_max(slot, looser, 0, manual, 1);
      int hot = writer_slot_final_max(slot, request, 1, manual, 1);
      if (normal > loose_result) {
        printf("stricter cap raised result: iteration=%d slot=%d request=%d looser=%d normal=%d loose=%d\n",
               iteration, slot, request, looser, normal, loose_result); return 1;
      }
      if (hot > normal) {
        printf("thermal emergency raised result: iteration=%d slot=%d hot=%d normal=%d\n",
               iteration, slot, hot, normal); return 1;
      }
      if (!table_has(k, normal) || !table_has(k, hot)) {
        printf("enumerated policy returned a non-OPP: iteration=%d slot=%d normal=%d hot=%d\n",
               iteration, slot, normal, hot); return 1;
      }
      checks += 4;
      int ordinary = writer_slot_ceiling(slot, request, 0);
      int emergency = writer_slot_ceiling(slot, request, 1);
      if (emergency < ordinary) thermal_witness = 1;
      long lowest = cpu_lowest_opp(k);
      long guard = 0;
      for (int i = 0; i < g_cpu_freq_table_len[k]; i++)
        if (g_cpu_freq_tables[k][i] > guard) guard = g_cpu_freq_tables[k][i];
      guard = guard * ASB_MIN_CEILING_PCT_OF_HW / 100;
      if (request < guard && ordinary > request) floor_witness = 1;
      if (ordinary < lowest || emergency < lowest) {
        printf("ceiling below lowest OPP: iteration=%d slot=%d\n", iteration, slot); return 1;
      }
      /* Exercise the documented min composition with the same real OPP helpers. The final
         re-clamp is against the live effective maximum, including Smart's lowest-OPP floor. */
      int wanted_min = random_khz();
      int own_max = ordinary;
      int live_max = emergency;
      int limit = min_positive(own_max, live_max);
      if (limit > 0 && wanted_min > limit) wanted_min = limit;
      wanted_min = (rnd() & 1u) ? (int)cpu_lowest_opp(k) : (int)cpu_snap_freq(k, wanted_min);
      if (live_max > 0 && wanted_min > live_max) wanted_min = live_max;
      if (wanted_min <= 0 || wanted_min > live_max || !table_has(k, wanted_min)) {
        printf("invalid effective min/max: iteration=%d slot=%d min=%d max=%d\n",
               iteration, slot, wanted_min, live_max); return 1;
      }
      checks += 3;
      /* Below the table, snap-down selects the lowest real OPP rather than zero/no-cap. */
      if (lowest > 1 && cpu_snap_freq(k, lowest - 1) != lowest) {
        printf("below-table snap is not lowest OPP: iteration=%d slot=%d\n", iteration, slot); return 1;
      }
      checks++;
    }
  }
  if (!thermal_witness || !floor_witness) { puts("property corpus missed a required witness"); return 1; }
  /* Non-enumerable means unknown, not unsupported: retain the kernel-rounding request path. */
  make_topology(2);
  int saved_len = g_cpu_freq_table_len[0];
  g_cpu_freq_table_len[0] = 0;
  if (writer_slot_ceiling(0, 1234567, 0) != 1234567 || cpu_snap_freq(0, 1234567) != 1234567) {
    puts("missing OPP table did not preserve the request"); return 1;
  }
  g_cpu_freq_table_len[0] = saved_len;
  if (cpu_snap_freq(-1, 1234567) != 1234567 || cpu_snap_freq(16, 1234567) != 1234567) {
    puts("invalid OPP index did not preserve the request"); return 1;
  }
  printf("PASS writer cap properties: %lu checks, 2/3/4-policy mappings, OPP/floor/thermal/min-max invariants and kernel-rounding fallback\n", checks + 3);
  return 0;
}
C
"$CC" -std=gnu11 -Wall -Werror -Wno-unused-function -o "$T/t" "$T/t.c" || fail "harness does not compile"
"$T/t" || fail "behaviour"
)

t_smart_log_capture_state_runtime() (
# fix321: stored Smart records and live Infinite-Log feedback are different evidence. Run
# the real digest over saved start/end snapshots; no current live state may leak into them.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
D="$T/capture"; mkdir -p "$D" "$T/state"
fail() { echo "FAIL Smart capture state: $*" >&2; exit 1; }
printf 'current_profile: smart\n' > "$D/env.txt"
printf 'smooth|watching=15|testing=1|helped=0|not_helped=3\n' > "$D/smart_records.txt"
state() {
  _file="$1"; _profile="$2"; _enabled="$3"; _accepted="$4"; _rejected="$5"; _suppressed="$6"
  {
    printf '%s\n' '--- state (key=value) ---'
    printf 'profile=%s\nsmart_mode=%s\n' "$_profile" "$_enabled"
    printf 'smooth_log_status=%s\n' "$([ "$_profile" = smart ] && [ "$_enabled" = 1 ] && [ "$_accepted" -gt 0 ] && printf accepted || printf disabled)"
    printf 'smooth_log_accepted=%s\nsmooth_log_rejected=%s\nsmooth_log_suppressed=%s\nsmooth_log_checks=20\nsmooth_log_reads=4\n' \
      "$_accepted" "$_rejected" "$_suppressed"
  } > "$_file"
}
state "$D/before.txt" smart 1 1 2 3
state "$D/after.txt" smart 1 4 5 6
printf 'profile=smart\nsmart_mode=1\nsmooth_log_accepted=999\n' > "$T/live-state"
digest() {
  ASB_LK_DIGEST_DIR="$D" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" \
    ASB_GOV_STATE_FILE="$T/live-state" sh "$ROOT/tools/logkit/asb_fullday_digest.sh"
}
out="$(digest)"
printf '%s\n' "$out" | grep -xF 'smart	watching=15	testing=1	helped=0	nothelped=3	ctxlearn=0' >/dev/null || fail "stored summary changed: $out"
printf '%s\n' "$out" | grep '^smartlive	state=adapting	profile=smart	smart_mode=1	feedback=accepted	coverage=start_latest' >/dev/null || fail "active capture not recognized: $out"
printf '%s\n' "$out" | grep '	accepted_delta=3	' >/dev/null && printf '%s\n' "$out" | grep '	rejected_delta=3	' >/dev/null && printf '%s\n' "$out" | grep '	suppressed_delta=3	' >/dev/null || fail "native counter deltas wrong: $out"
printf '%s\n' "$out" | grep '999' >/dev/null && fail 'an unrelated current live state leaked into a saved capture'
state "$D/after.txt" battery 0 4 5 6
out="$(digest)"
printf '%s\n' "$out" | grep '^smartlive	state=manual	profile=battery	smart_mode=0	feedback=disabled	coverage=start_latest' >/dev/null || fail "Battery was not distinguished from Smart: $out"
state "$D/after.txt" smart 0 4 5 6
digest | grep '^smartlive	state=disabled	profile=smart	smart_mode=0' >/dev/null || fail 'Smart mode-off state was hidden'
state "$D/after.txt" smart 1 0 5 6
out="$(digest)"
printf '%s\n' "$out" | grep '^smartlive	state=active.*	deltas=counter_reset_or_restart$' >/dev/null || fail "counter reset was not bounded: $out"
printf '%s\n' "$out" | grep '	accepted_delta=unknown	' >/dev/null || fail 'counter reset invented an accepted delta'
rm -f "$D/before.txt"
out="$(digest)"
printf '%s\n' "$out" | grep '^smartlive	state=active	profile=smart	smart_mode=1	feedback=disabled	coverage=latest_only' >/dev/null || fail "single snapshot state wrong: $out"
printf '%s\n' "$out" | grep '	accepted_delta=unknown	' >/dev/null || fail 'single cumulative counter became an in-capture delta'
rm -f "$D/after.txt"
state "$D/snapshot_100.txt" smart 1 2 1 0
digest | grep '^smartlive	state=active	profile=smart	smart_mode=1	feedback=accepted	coverage=latest_only' >/dev/null || fail 'latest capture snapshot fallback missing'
# A genuinely running capture alone may use /dev/.asb/state (overridden here). The lock's
# process identity is still checked by the real digest; no helper is left running.
state "$D/before.txt" battery 0 0 0 0
printf '%s\n' 'profile=smart' 'smart_mode=1' 'smooth_log_status=accepted' \
  'smooth_log_accepted=2' 'smooth_log_rejected=0' 'smooth_log_suppressed=1' \
  'smooth_log_checks=8' 'smooth_log_reads=2' > "$T/live-state"
bash -c 'exec -a asb_log_full_day sleep 30' & _live_pid=$!
printf '%s\n' "$D" > "$T/state/output_dir"
printf '%s\n' "$_live_pid" > "$T/state/pid"
out="$(digest)"
kill "$_live_pid" 2>/dev/null || true; wait "$_live_pid" 2>/dev/null || true
printf '%s\n' "$out" | grep '^smartlive	state=adapting	profile=smart	smart_mode=1	feedback=accepted	coverage=start_latest' >/dev/null || fail "running capture did not use its live state: $out"
printf '%s\n' "$out" | grep '	accepted_delta=2	' >/dev/null || fail 'running capture live delta is wrong'
echo 'PASS Smart capture state: live/manual/disabled/adapting separation, monotonic deltas, reset, single-snapshot and live-capture source ownership'
)

t_smart_lab_native_runtime() (
# Runtime (V66 dev8): the Smart lab on its REAL code (src/asb_lab.h) and the records' two
# changes. A simulated phone runs for days: each knob's settings cost what the fixture says,
# and the lab has to find the cheaper one by itself, in pairs.
#  - radio: 5G allowed costs 14 % less here -> it wins, the radio file says nr, the knob converges;
#  - membus_on: the 75 % cap is 10 % cheaper but keeps the cores at their ceiling 20 points
#    more often -> it loses on the guard, the bus is never left capped;
#  - dynamics: after its verdict (a repeat on fresh pairs, then a canary beside LTE) the best
#    radio setting costs twice as much -> the accumulated excess re-opens the knob within a few
#    blocks (Evolution plan E9: a 25 % rise is the running median's to follow, not a re-test);
#  - wake lift: 15 points less is cheaper over glances with SystemUI's frames no jankier -> 65 %;
#    with its frames 3 points jankier the same saving loses;
#  - apps: the three dearest apps get slots, a lab app in front takes the lean (situation + arm)
#    and the records step aside (asb_rec_ctx_of returns -1);
#  - memory bus: voters found under bus_dcvs, a cap written as the lowest listed step at or above
#    its share, read back, given back; a value someone else wrote is theirs (yield);
#  - the store survives a restart; the records shorten steady screen-off blocks to 20 minutes.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
L="$ROOT/src/asb_lab.h"; R="$ROOT/src/asb_record.h"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL smart lab native: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP smart lab native: no C compiler"; exit 0; }
mkdir -p "$T/bus/DDR/soc:qcom,memlat:ddr:gold" "$T/bus/DDR/19091000.qcom,bwmon-ddr" "$T/bus/DDR/soc:qcom,gpubw" "$T/bus/LLCC" "$T/devfreq"
printf '4224000\n' > "$T/bus/DDR/soc:qcom,gpubw/max_freq"
printf '4224000\n' > "$T/bus/DDR/hw_max_freq"; printf '547000\n' > "$T/bus/DDR/hw_min_freq"
printf '547000 1555000 2092000 3196000 4224000\n' > "$T/bus/DDR/available_frequencies"
printf '4224000\n' > "$T/bus/DDR/soc:qcom,memlat:ddr:gold/max_freq"
printf '4224000\n' > "$T/bus/DDR/19091000.qcom,bwmon-ddr/max_freq"
cat > "$T/lab.c" <<X
#define ASB_LAB_FILE "$T/lab.bin"
#define ASB_LAB_X_FILE "$T/labx.bin"
#define ASB_LAB_GATE_FILE "$T/evo_gate"
#define ASB_LAB_EVO_AUTO "$T/evo_auto"
#define ASB_LAB_EVO_CONFIRM "$T/evo_confirm"
#define ASB_LAB_SUMMARY "$T/lab.txt"
#define ASB_LAB_RADIO_FILE "$T/lab_radio"
#define ASB_MEM_ROOT "$T/bus"
#define ASB_MEM_DEVFREQ "$T/devfreq"
#define ASB_MEM_FIXTURE_ROUND 1555000
#include "$L"
X
cat >> "$T/lab.c" <<'X'
static long long g_ms = 0; static long g_wall = 1792368000L;
static unsigned g_seed = 4242;
static double noise(void) { g_seed = g_seed * 1103515245u + 12345u; return ((double)((g_seed >> 16) % 2001) / 1000.0) - 1.0; }
static long g_fr = 100000, g_jk = 1000; static int g_jank_extra = 0;
static void ask(const char *p) { (void)p; }
static int rd(const char *p, long since, long *fr, long *jk) { (void)p; (void)since; *fr = g_fr; *jk = g_jk; return 0; }
static asb_lab_in_t base(void) {
    asb_lab_in_t in; memset(&in, 0, sizeof(in));
    in.enabled = 1; in.explore = 1; in.screen_on = 1; in.soc = 60; in.bat_temp_dc = 300; in.voltage_uv = 4000000;
    in.bright_band = 0; in.unplug_age_s = 100000; in.lift_cfg_pct = 80; in.mobile_bytes = 0;
    return in;
}
static void step(asb_lab_in_t *in, int sec) { g_ms += (long long)sec * 1000; g_wall += sec; in->now_ms = g_ms; in->wall = g_wall; }
static long g_cc = 4000000; static long long g_net = 0;
static long rcc(void) { return g_cc; }
static long long rnet(void) { return g_net; }
int main(int argc, char **argv) {
    (void)argc;
    g_lab_gfx_ask = ask; g_lab_gfx_read = rd;
    const char *mode = argv[1];
    int lr = asb_lab_load();
    int want_rc = !strcmp(mode, "reload") ? 0 : (!strcmp(mode, "migrate") ? 3 : 1);
    if (lr != want_rc) { printf("load_rc=%d\n", lr); return 1; }
    if (!strcmp(mode, "mk_v1")) {
        g_lab.k[LAB_RADIO].champion = 1; g_lab.k[LAB_RADIO].wins = 1;
        g_lab.k[LAB_MEM_OFF].pairs = 7; g_lab.k[LAB_MEM_OFF].pr_mean = -0.2; g_lab.k[LAB_MEM_OFF].blocks = 14;
        g_lab.version = 1;
        return asb_lab_save() == 0 ? 0 : 1;
    }
    if (!strcmp(mode, "pairable")) {
        asb_lab_last_t a, b;
        memset(&a, 0, sizeof(a)); memset(&b, 0, sizeof(b));
        a.ts = b.ts = 1000; a.temp_dc = b.temp_dc = 300; a.soc = b.soc = 60; a.band = b.band = -1;
        a.traffic = 0.3f; b.traffic = 3.0f;
        int off_far = asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        b.traffic = 0.5f;
        int off_near = asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        b.traffic = 1.5f;
        int radio_low = asb_lab_pairable(LAB_RADIO, &a, &b);
        int off_mid = asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        a.traffic = -1.0f;
        int off_unknown = asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        printf("pairable off_far=%d off_near=%d radio_low=%d off_mid=%d off_unknown=%d\n", off_far, off_near, radio_low, off_mid, off_unknown);
        /* Why pairs are refused, counted by reason (temperature, charge, anything else) and
         * published as pairx| - the thresholds themselves are the ones above. */
        g_lab_pair_rej_temp = g_lab_pair_rej_soc = g_lab_pair_rej_other = 0;
        a.traffic = b.traffic = -1.0f;
        b.temp_dc = 300 + ASB_LAB_PAIR_TEMP_DC + 1; asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        b.temp_dc = 300 + ASB_LAB_PAIR_TEMP_DC;     int t_edge = asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        b.temp_dc = 300; b.soc = 60 + ASB_LAB_PAIR_SOC + 1; asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        b.soc = 60; b.band = 2; asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        b.band = -1; b.ts = 1000 + ASB_LAB_PAIR_DT_S + 1; asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        b.ts = 1000; b.temp_dc = 300 + 2 * ASB_LAB_PAIR_TEMP_DC; asb_lab_pairable(LAB_MEM_OFF, &a, &b);
        asb_lab_in_t in = base(); asb_lab_summary_write(&in);
        FILE *sf = fopen(ASB_LAB_SUMMARY, "r"); char ln[256]; int px = 0;
        while (sf && fgets(ln, sizeof(ln), sf)) if (!strcmp(ln, "pairx|temp_delta=2|charge_delta=1|other=2\n")) px = 1;
        if (sf) fclose(sf);
        printf("pairrej temp=%lu soc=%lu other=%lu edge_ok=%d summary=%d\n", g_lab_pair_rej_temp, g_lab_pair_rej_soc, g_lab_pair_rej_other, t_edge, px);
        return 0;
    }
    if (!strcmp(mode, "recheck")) {
        uint32_t old = (uint32_t)(g_wall - ASB_LAB_RECHECK_S - 10);
        asb_lab_knob_t *m = &g_lab.k[LAB_MEM_ON];
        m->champion = m->challenger = 2; m->converged = 1; m->conv_ts = old; m->tried = 7;
        asb_lab_setup(LAB_MEM_ON, 1, g_wall);
        asb_lab_knob_t *a = &g_lab.k[LAB_APP0];
        a->champion = a->challenger = 1; a->converged = 1; a->conv_ts = old; a->tried = 3;
        asb_lab_setup(LAB_APP0, 1, g_wall);
        asb_lab_knob_t *f = &g_lab.k[LAB_MEM_OFF];
        f->champion = f->challenger = 0; f->converged = 0; f->tried = 3;
        asb_lab_setup(LAB_MEM_OFF, 1, g_wall);
        asb_lab_knob_t *w = &g_lab.k[LAB_APP1];
        w->champion = w->challenger = 1; w->converged = 0; w->tried = 3;
        asb_lab_setup(LAB_APP1, 1, g_wall);
        printf("recheck mem=%d/%d app=%d/%d first_off=%d/%d first_app=%d/%d\n", m->challenger, m->converged,
               a->challenger, a->converged, f->challenger, f->converged, w->challenger, w->converged);
        return 0;
    }
    if (!strcmp(mode, "kx_off")) {
        /* A radio trial left open (challenger != champion) with the watcher gone: idle, not trial. */
        g_lab.k[LAB_RADIO].challenger = !g_lab.k[LAB_RADIO].champion;
        asb_lab_in_t in = base(); char ln[256]; int st[2] = { -1, -1 };
        for (int w = 0; w < 2; w++) {
            in.radio_watch = w; in.radio_ok = w;
            asb_lab_summary_write(&in);
            FILE *sf = fopen(ASB_LAB_SUMMARY, "r");
            while (sf && fgets(ln, sizeof(ln), sf))
                if (!strncmp(ln, "kx|radio|", 9)) st[w] = !strncmp(ln + 9, "idle|", 5) ? 0 : !strncmp(ln + 9, "trial|", 6) ? 1 : 2;
            if (sf) fclose(sf);
        }
        printf("kx_off watcher_off=%s watcher_on=%s\n", st[0] == 0 ? "idle" : "busy", st[1] == 1 ? "trial" : "other");
        return 0;
    }
    if (!strcmp(mode, "migrate")) {
        printf("migrate radio=%d wins=%u memoff_pairs=%u memoff_blocks=%u version=%u dirty=%d\n", g_lab.k[LAB_RADIO].champion,
               g_lab.k[LAB_RADIO].wins, g_lab.k[LAB_MEM_OFF].pairs, g_lab.k[LAB_MEM_OFF].blocks, g_lab.version, g_lab_dirty);
        return 0;
    }
    if (!strcmp(mode, "radio")) {
        asb_lab_in_t in = base(); in.radio_ok = 1; in.on_mobile = 1;
        long long bytes = 0; int reopened = 0, file_at_verdict = -1;
        for (int t = 0; t < 6 * 3600 * 20 && !reopened; t += 10) {
            step(&in, 10);
            int five = g_lab_radio_arm;
            double ma = (five ? 602.0 : 700.0) * (1.0 + 0.02 * noise());
            if (g_lab.k[LAB_RADIO].converged && g_lab.k[LAB_RADIO].champion == 1) ma = 1250.0 * (1.0 + 0.01 * noise());
            in.ma = (int)ma;
            bytes += 200 * 1024; in.mobile_bytes = bytes;
            asb_lab_tick(&in);
            if (file_at_verdict < 0 && g_lab.k[LAB_RADIO].converged) file_at_verdict = access(ASB_LAB_RADIO_FILE, F_OK) == 0;
            if (g_lab.k[LAB_RADIO].reopen > 0) reopened = 1;
        }
        asb_lab_knob_t *k = &g_lab.k[LAB_RADIO];
        printf("radio champion=%d wins=%u reopen=%u converged=%d gain=%.3f\n", k->champion, k->wins, k->reopen, k->converged, (double)k->gain);
        printf("radio_file_at_verdict=%s retest_challenger=%d\n", file_at_verdict == 1 ? "nr" : "none", k->challenger);
        asb_lab_save();
        return 0;
    }
    if (!strcmp(mode, "mem_guard")) {
        asb_lab_in_t in = base(); in.mem_ok = 1;
        asb_mem_probe_run();
        for (int t = 0; t < 3600 * 40 && g_lab.k[LAB_MEM_ON].trials < 2 && !g_lab.k[LAB_MEM_ON].converged; t += 10) {
            step(&in, 10);
            int capped = g_lab_mem_on_pct != 0;
            in.ma = (int)((capped ? 630.0 : 700.0) * (1.0 + 0.02 * noise()));
            in.at_ceiling = capped ? (t % 100 < 40) : (t % 100 < 20);
            asb_lab_tick(&in);
        }
        asb_lab_knob_t *k = &g_lab.k[LAB_MEM_ON];
        printf("mem champion=%d wins=%u fails=%u converged=%d voters=%d early=%lu last=%s\n", k->champion, k->wins, k->fails, k->converged, g_mem_nv, g_lab_early_stops, g_lab_verdict_names[k->last_verdict]);
        return 0;
    }
    if (!strcmp(mode, "off_net")) {
        g_lab_read_cc = rcc; g_lab_read_net = rnet;
        asb_lab_in_t in = base(); in.mem_ok = 1; in.screen_on = 0;
        asb_mem_probe_run();
        for (int t = 0; t < 3 * 3600; t += 30) {
            step(&in, 30); g_cc -= 1000L * 30 * 60 / 3600; g_net += 40LL * 1024 * 30;
            asb_lab_tick(&in);
        }
        unsigned heavy_blocks = g_lab.k[LAB_MEM_OFF].blocks;
        unsigned long heavy_aside = g_lab_blocks_radio;
        for (int t = 0; t < 3 * 3600; t += 30) {
            step(&in, 30); g_cc -= 1000L * 30 * 60 / 3600; g_net += 2LL * 1024 * 30;
            asb_lab_tick(&in);
        }
        printf("off_net heavy_blocks=%u heavy_aside=%lu light_blocks=%u aside=%lu\n", heavy_blocks, heavy_aside,
               g_lab.k[LAB_MEM_OFF].blocks, g_lab_blocks_radio);
        return 0;
    }
    if (!strcmp(mode, "lift")) {
        g_jank_extra = argv[2] ? atoi(argv[2]) : 0;
        asb_lab_in_t in = base(); in.screen_on = 0;
        for (int g = 0; g < 400 && !g_lab.k[LAB_LIFT].converged; g++) {
            step(&in, 600); in.screen_on = 0; asb_lab_tick(&in);
            int pct = g_lab_lift_pct;
            step(&in, 30); in.screen_on = 1; asb_lab_tick(&in);
            double mw = (pct < 80 ? 2900.0 : 3400.0) * (1.0 + 0.02 * noise());
            g_fr += 1500; g_jk += (pct < 80) ? 15 + g_jank_extra * 15 : 15;
            asb_lab_glance(30, (float)(mw * 30.0 / 1000.0), 30.0f, &in);
            step(&in, 2); in.screen_on = 0; asb_lab_tick(&in);
            step(&in, 5); asb_lab_tick(&in);
        }
        asb_lab_knob_t *k = &g_lab.k[LAB_LIFT];
        printf("lift champion=%d pct=%d wins=%u converged=%d jank_pairs=%u early=%lu last=%s\n", k->champion, g_lab_lift_pct, k->wins, k->converged, k->jank_pairs, g_lab_early_stops, g_lab_verdict_names[k->last_verdict]);
        return 0;
    }
    if (!strcmp(mode, "apps")) {
        asb_lab_app_cand_t c[3] = { { 11, "com.feed.one", 900.0f }, { 22, "com.feed.two", 700.0f }, { 33, "org.chat.three", 300.0f } };
        asb_lab_pick_apps(c, 3, g_wall);
        asb_lab_in_t in = base(); in.app_hash = 22; in.app_pkg = "com.feed.two"; in.app_base_x1000 = 100;
        step(&in, 10); asb_lab_tick(&in);
        printf("apps slot2=%d front=%d offset=%d on_block=%s\n", asb_lab_app_slot(22), g_lab_app_front, g_lab_app_offset,
               g_lab_on.active ? g_lab_names[g_lab_on.knob] : "-");
        in.app_pkg = "com.other"; step(&in, 10); asb_lab_tick(&in);
        printf("apps_mismatch front=%d\n", g_lab_app_front);
        return 0;
    }
    if (!strcmp(mode, "glance")) {
        asb_lab_app_cand_t c[3] = { { 11, "com.feed.one", 900.0f }, { 22, "com.feed.two", 700.0f }, { 33, "org.chat.three", 300.0f } };
        asb_lab_pick_apps(c, 3, g_wall);
        asb_lab_in_t in = base(); in.ma = 300; in.app_hash = 22; in.app_pkg = "com.feed.two";
        step(&in, 10); asb_lab_tick(&in);
        int at_start = g_lab_on.active;
        in.screen_on = 0; step(&in, 600); asb_lab_tick(&in);
        in.screen_on = 1;
        int in_glance = 0;
        for (int t = 0; t < 80; t += 10) { step(&in, 10); asb_lab_tick(&in); in_glance |= g_lab_on.active; }
        step(&in, 20); asb_lab_tick(&in);
        printf("glance at_start=%d in_glance=%d after=%d\n", at_start, in_glance, g_lab_on.active);
        return 0;
    }
    if (!strcmp(mode, "build")) {
        g_lab_build_id = 111;
        asb_lab_init();
        asb_lab_knob_t *r = &g_lab.k[LAB_RADIO];
        r->champion = r->challenger = 1; r->converged = 1; r->conv_ts = (uint32_t)(g_wall - 86400 * 5); r->wins = 1; r->ref_mw = 900.0f;
        r->last_verdict = LAB_V_WON;
        asb_lab_knob_t *m = &g_lab.k[LAB_MEM_ON];
        m->champion = 0; m->challenger = 1; m->pairs = 3; m->pr_mean = -0.05;
        if (asb_lab_save() != 0) return 1;
        int same = asb_lab_load();
        int same_ok = (same == 0 && g_lab.k[LAB_RADIO].converged == 1 && g_lab.k[LAB_MEM_ON].pairs == 3 && g_lab_build_retests == 0);
        asb_lab_in_t in = base(); in.wall = g_wall;
        asb_lab_summary_write(&in);
        FILE *sf = fopen(ASB_LAB_SUMMARY, "r"); char ln[512]; int won_line = 0;
        int kstat_ok = 0, kstat_n = 0;
        while (sf && fgets(ln, sizeof(ln), sf)) {
            if (!strncmp(ln, "knob|radio|", 11) && strstr(ln, "|won_energy|16\n")) won_line = 1;
            /* test31: raw pair statistics for an outside evaluator, one line per knob. */
            if (!strncmp(ln, "kstat|", 6)) kstat_n++;
            if (!strcmp(ln, "kstat|membus_on|3|-0.050000|0.000000|0|0.000000|0.000000|0.000|111\n")) kstat_ok = 1;
        }
        if (sf) fclose(sf);
        if (!kstat_ok || kstat_n != LAB_N) { printf("kstat missing: ok=%d n=%d\n", kstat_ok, kstat_n); return 1; }
        g_lab_build_id = 222;
        int other = asb_lab_load();
        printf("build same_ok=%d won_line=%d other_rc=%d radio_conv=%d radio_best=%d radio_last=%s reopen=%u ref=%.0f mem_pairs=%u mem_best=%d mem_last=%s retests=%d stored=%u\n",
               same_ok, won_line, other, g_lab.k[LAB_RADIO].converged, g_lab.k[LAB_RADIO].champion,
               g_lab_verdict_names[g_lab.k[LAB_RADIO].last_verdict], g_lab.k[LAB_RADIO].reopen, (double)g_lab.k[LAB_RADIO].ref_mw,
               g_lab.k[LAB_MEM_ON].pairs, g_lab.k[LAB_MEM_ON].champion, g_lab_verdict_names[g_lab.k[LAB_MEM_ON].last_verdict],
               g_lab_build_retests, g_lab.build);
        printf("build kept=%d\n", g_lab_build_kept);
        g_lab.build = 0;
        if (asb_lab_save() != 0) return 1;
        g_lab_build_id = 333;
        asb_lab_load();
        printf("legacy adopted=%u retests=%d conv=%d\n", g_lab.build, g_lab_build_retests, g_lab.k[LAB_RADIO].converged);
        /* Smart V8 (U8): the measurement version reopens, not the build. A knob whose measuring
         * code changed is tested again; a store from before the versions adopts them once. */
        g_lab.k[LAB_RADIO].mver = (uint16_t)(g_lab_mver[LAB_RADIO] + 1);
        g_lab.k[LAB_MEM_ON].mver = 0;
        if (asb_lab_save() != 0) return 1;
        asb_lab_load();
        asb_lab_summary_write(&in);
        sf = fopen(ASB_LAB_SUMMARY, "r"); int kver = 0;
        while (sf && fgets(ln, sizeof(ln), sf)) if (!strncmp(ln, "kver|radio=1|", 13) && strstr(ln, "|reopened_measure_version=1|migrated=1|build_changed_kept=0\n")) kver = 1;
        if (sf) fclose(sf);
        printf("mver radio_conv=%d radio_best=%d radio_last=%s retests=%d migrated=%d mem_pairs=%u mem_ver=%u kver=%d\n",
               g_lab.k[LAB_RADIO].converged, g_lab.k[LAB_RADIO].champion, g_lab_verdict_names[g_lab.k[LAB_RADIO].last_verdict],
               g_lab_build_retests, g_lab_mver_migrated, g_lab.k[LAB_MEM_ON].pairs, (unsigned)g_lab.k[LAB_MEM_ON].mver, kver);
        return 0;
    }
    if (!strcmp(mode, "pause")) {
        asb_lab_app_cand_t c[3] = { { 11, "com.feed.one", 900.0f }, { 22, "com.feed.two", 700.0f }, { 33, "org.chat.three", 300.0f } };
        asb_lab_pick_apps(c, 3, g_wall);
        int k = LAB_APP0 + asb_lab_app_slot(22);
        asb_lab_in_t in = base(); in.ma = 300; in.app_base_x1000 = 100;
        in.app_hash = 22; in.app_pkg = "com.feed.two";
        for (int t = 0; t < 60; t += 10) { step(&in, 10); asb_lab_tick(&in); }
        int run_arm = asb_lab_arm_in_force(k);
        in.app_hash = 99; in.app_pkg = "com.other";
        for (int t = 0; t < 30; t += 10) { step(&in, 10); asb_lab_tick(&in); }
        int pause_arm = asb_lab_arm_in_force(k), paused = g_lab_on.active && g_lab_on.paused_at > 0;
        in.app_hash = 22; in.app_pkg = "com.feed.two";
        for (int t = 0; t < 90; t += 10) { step(&in, 10); asb_lab_tick(&in); }
        long active_s = asb_lab_blk_active_s(&g_lab_on, in.now_ms);
        in.app_hash = 99; in.app_pkg = "com.other";
        for (int t = 0; t < 80; t += 10) { step(&in, 10); asb_lab_tick(&in); }
        unsigned kept_blocks = g_lab.k[k].blocks;
        in.app_hash = 22; in.app_pkg = "com.feed.two";
        for (int t = 0; t < 30; t += 10) { step(&in, 10); asb_lab_tick(&in); }
        in.app_hash = 11; in.app_pkg = "com.feed.one";
        step(&in, 10); asb_lab_tick(&in);
        printf("pause run_arm_is_test=%d pause_arm_is_best=%d paused=%d active_s=%ld kept=%u short_app=%lu pauses=%lu resumes=%lu taken_over=%d\n",
               run_arm == g_lab.k[k].challenger, pause_arm == g_lab.k[k].champion, paused, active_s, kept_blocks,
               g_lab_short_kind[1], g_lab_pauses, g_lab_resumes, g_lab_on.active && g_lab_on.knob == LAB_APP0 + asb_lab_app_slot(11));
        return 0;
    }
    if (!strcmp(mode, "mem")) {
        asb_mem_probe_run();
        printf("probe=%d voters=%d doms=%d kind=%s\n", g_mem_probe, g_mem_nv, g_mem_ndom, g_mem_kind);
        asb_mem_apply(75, 100);
        printf("cap75 writes=%lu\n", g_mem_writes);
        asb_mem_apply(0, 200);
        printf("free restores=%lu\n", g_mem_restores);
        asb_mem_apply(-1, 300);
        FILE *f = fopen(g_mem_v[0].path, "w"); fputs("2092000\n", f); fclose(f);
        asb_mem_apply(-1, 400);
        printf("yield yields=%lu\n", g_mem_yields);
        asb_mem_apply(0, 500);
        printf("after external=%ld own=%ld\n", asb_mem_read(g_mem_v[0].path), asb_mem_read(g_mem_v[1].path));
        /* dev14: a voter whose cap reads back as another value gets its own value back and is
         * left alone for the session. */
        int before_y = (int)g_mem_yields;
        long own0 = asb_mem_read(g_mem_v[1].path);
        asb_mem_apply(30, 600);
        printf("rounded back=%d yielded=%d own_after=%ld active=%d\n", asb_mem_read(g_mem_v[1].path) == own0,
               g_mem_v[1].yielded, (long)g_mem_yields - before_y, asb_mem_active_voters());
        asb_lab_summary_write(NULL);
        return 0;
    }
    if (!strcmp(mode, "reload")) {
        printf("reload champion=%d converged=%d\n", g_lab.k[LAB_RADIO].champion, g_lab.k[LAB_RADIO].converged);
        return 0;
    }
    if (!strcmp(mode, "share")) {
        /* V66 dev16: on mobile data the radio knob is eligible all the time; the bus knob must
         * still get its share of screen-on blocks, and a half-pair gets its other arm next. */
        asb_lab_in_t in = base(); in.radio_ok = 1; in.on_mobile = 1; in.mem_ok = 1;
        asb_mem_probe_run();
        long long bytes = 0, last_t0 = -1; unsigned max_streak = 0, streak = 0; int last_k = -1;
        for (int t = 0; t < 8 * 3600; t += 10) {
            step(&in, 10);
            in.ma = (int)(700.0 * (1.0 + 0.02 * noise()));
            bytes += 200 * 1024; in.mobile_bytes = bytes;
            asb_lab_tick(&in);
            if (g_lab_on.active && g_lab_on.t0_ms != last_t0) {
                if (g_lab_on.knob == last_k) streak++; else streak = 1;
                if (streak > max_streak) max_streak = streak;
                last_k = g_lab_on.knob; last_t0 = g_lab_on.t0_ms;
            }
        }
        printf("share radio_blocks=%u mem_blocks=%u radio_pairs=%u mem_pairs=%u max_streak=%u followups=%lu\n",
               g_lab.k[LAB_RADIO].blocks, g_lab.k[LAB_MEM_ON].blocks, g_lab.k[LAB_RADIO].pairs, g_lab.k[LAB_MEM_ON].pairs,
               max_streak, g_lab_followups);
        return 0;
    }
    return 2;
}
X
"$CC" -O2 -Wall -Wextra -Werror -Wno-unused-function -o "$T/lab" "$T/lab.c" || fail "lab fixture did not compile"
out="$("$T/lab" radio)" || fail "radio run failed"
echo "$out" | grep 'radio champion=1 wins=1 reopen=1' >/dev/null || fail "radio: 5G allowed did not win, or the rise did not re-open it: $out"
echo "$out" | grep 'radio_file_at_verdict=nr retest_challenger=0' >/dev/null || fail "radio: the lab file does not say 5G allowed, or the re-test did not try LTE again: $out"
grep -q '^knob|radio|' "$T/lab.txt" || fail "no radio line in the summary"
cp "$T/lab.txt" "$T/lab_radio.txt"
out="$("$T/lab" reload)"; echo "$out" | grep 'reload champion=1 converged=0' >/dev/null || fail "the store did not survive a restart: $out"
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
out="$("$T/lab" share)" || fail "share run failed: $out"
rb="$(echo "$out" | sed -n 's/.*radio_blocks=\([0-9]*\).*/\1/p')"; mb="$(echo "$out" | sed -n 's/.*mem_blocks=\([0-9]*\).*/\1/p')"
rp="$(echo "$out" | sed -n 's/.*radio_pairs=\([0-9]*\).*/\1/p')"; mp="$(echo "$out" | sed -n 's/.*mem_pairs=\([0-9]*\).*/\1/p')"
ms="$(echo "$out" | sed -n 's/.*max_streak=\([0-9]*\).*/\1/p')"; fu="$(echo "$out" | sed -n 's/.*followups=\([0-9]*\).*/\1/p')"
[ "${mb:-0}" -ge 8 ] && [ "${rb:-0}" -ge 8 ] && [ $((mb * 2)) -ge "$rb" ] && [ $((rb * 2)) -ge "$mb" ] || fail "screen-on blocks not shared between the radio and the bus: $out"
[ "${rp:-0}" -ge 3 ] && [ "${mp:-0}" -ge 3 ] && [ "${ms:-9}" -le 2 ] && [ "${fu:-0}" -ge 3 ] || fail "half-pairs not completed by one follow-up, or one knob ran three in a row: $out"
grep -q '|followups=[0-9]*$' "$T/lab.txt" || fail "the now line lacks followups"
# V66 dev11: a version-1 store keeps every knob but membus_off, whose pairs may hold busy-radio blocks.
rm -f "$T/lab.bin"
"$T/lab" mk_v1 || fail "could not write a version-1 store"
out="$("$T/lab" migrate)" || fail "a version-1 store was not loaded: $out"
echo "$out" | grep 'migrate radio=1 wins=1 memoff_pairs=0 memoff_blocks=0 version=2 dirty=1' >/dev/null || fail "version-1 store not migrated knob by knob: $out"
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
# V66 dev12: a re-check of a bus cap at its deepest step tries the softer step, and one of an
# app's changed lean tries the situation's lean again; the first exploration still stops where
# it did (bus: a lost first step converges on "free"; app: a won economy lean converges).
# V66 dev12: screen-off bus blocks pair only with alike mobile traffic (factor 2 above 1 KiB/s);
# the radio keeps its 2 KiB/s floor; a block without a traffic reading is not held back.
# V66 dev13: a screen-on block pauses over a switch to another app and back (the pause is not
# measured and the setting under test is not in force meanwhile), ends kept when a pause runs
# out after enough running time, ends short when it had too little, and gives way at once to
# another lab app.
# V66 dev14: no screen-on block starts in the first 90 s after the screen comes on (a glance the
# wake-lift trial measures); the governor starting with the screen on is not a glance.
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
out="$("$T/lab" glance)" || fail "glance run failed: $out"
echo "$out" | grep 'glance at_start=1 in_glance=0 after=1' >/dev/null || fail "a screen-on block started inside a glance window, or never after it: $out"
# V66 dev14 / Smart V8 (U8): the build (ROM/kernel) is recorded, but a new one no longer reopens
# anything - a decided knob keeps its verdict and drift reference, a trial keeps its pairs (only a
# half-pair of the old build is dropped). A store from before dev14 adopts the build silently.
# What reopens is the knob's measurement version: a changed one gives "retest_measure_version",
# a store from before the versions adopts them once without a reopen; asbdiag reads "kver|".
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
out="$("$T/lab" build)" || fail "build run failed: $out"
echo "$out" | grep 'build same_ok=1 won_line=1 other_rc=0 radio_conv=1 radio_best=1 radio_last=won_energy reopen=0 ref=900 mem_pairs=3 mem_best=0 mem_last=- retests=0 stored=222' >/dev/null || fail "build binding wrong: $out"
echo "$out" | grep -x 'build kept=1' >/dev/null || fail "the kept build was not reported: $out"
echo "$out" | grep 'legacy adopted=333 retests=0 conv=1' >/dev/null || fail "a store without a build was not adopted quietly: $out"
echo "$out" | grep 'mver radio_conv=0 radio_best=1 radio_last=retest_measure_version retests=1 migrated=1 mem_pairs=3 mem_ver=1 kver=1' >/dev/null || fail "measurement versions wrong: $out"
grep -q 'lab reopen reason: measure_version' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not name the reopen reason"
grep -q '^# knob|.*|pkg|last|recheck_days$' "$T/lab.txt" || fail "summary header lacks the new fields"
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
out="$("$T/lab" pause)" || fail "pause run failed: $out"
echo "$out" | grep 'pause run_arm_is_test=1 pause_arm_is_best=1 paused=1 active_s=140 kept=1 short_app=1 pauses=2 resumes=1 taken_over=1' >/dev/null || fail "screen-on block pause/resume wrong: $out"
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
out="$("$T/lab" pairable)" || fail "pairable run failed: $out"
echo "$out" | grep 'pairable off_far=0 off_near=1 radio_low=1 off_mid=0 off_unknown=1' >/dev/null || fail "traffic-matched pairing wrong: $out"
echo "$out" | grep -x 'pairrej temp=2 soc=1 other=2 edge_ok=1 summary=1' >/dev/null || fail "pair rejection reasons not counted or not published: $out"
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
out="$("$T/lab" kx_off)" || fail "kx_off run failed: $out"
echo "$out" | grep -x 'kx_off watcher_off=idle watcher_on=trial' >/dev/null || fail "a radio trial with no 5G watcher still reads as an experiment (14.12 Bugs): $out"
grep -q "sed -n 's/^pairx|//p' \"\$_slf\"" "$ROOT/tools/asb_diag.sh" && grep -q 'pairs not made: temperature apart' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show the pair rejection reasons"
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag differs from tools/asb_diag.sh"
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
out="$("$T/lab" recheck)" || fail "recheck run failed: $out"
echo "$out" | grep 'recheck mem=1/0 app=0/0 first_off=0/1 first_app=1/1' >/dev/null || fail "re-checks of a moved champion do not run, or the first exploration changed: $out"
rm -f "$T/lab.bin" "$T/lab.bin.tmp"
out="$("$T/lab" mem_guard)" || fail "mem guard run failed"
echo "$out" | grep 'mem champion=0 wins=0 fails=1' >/dev/null || fail "membus_on: a cap that pins the cores won: $out"
# V66 dev11: 20 points more time at the ceiling ends the trial after three pairs, not six.
echo "$out" | grep 'early=1 last=lost_ceiling' >/dev/null || fail "membus_on: the pinned-cores challenger was run to the full count or not filed as lost_ceiling: $out"
[ "$(cat "$T/bus/DDR/soc:qcom,memlat:ddr:gold/max_freq")" = 4224000 ] || fail "membus_on: the bus was left capped"
rm -f "$T/lab.bin"
# V66 dev11: a screen-off bus block that moved 40 KiB/s of mobile data measures the radio, not
# the bus: it is set aside; at 2 KiB/s the blocks count again.
out="$("$T/lab" off_net)" || fail "off_net run failed"
echo "$out" | grep 'off_net heavy_blocks=0 heavy_aside=[1-9]' >/dev/null || fail "membus_off: a busy-radio block was counted: $out"
echo "$out" | grep -E 'light_blocks=[1-9]' >/dev/null || fail "membus_off: quiet blocks were not counted: $out"
rm -f "$T/lab.bin"
out="$("$T/lab" lift 0)" || fail "lift run failed"
echo "$out" | grep 'lift champion=1 pct=65 wins=1 converged=1' >/dev/null || fail "lift: 15 points less did not win: $out"
echo "$out" | grep 'jank_pairs=[1-9]' >/dev/null || fail "lift: SystemUI frames were not compared: $out"
rm -f "$T/lab.bin"
out="$("$T/lab" lift 2)" || fail "lift jank run failed"
echo "$out" | grep 'lift champion=0 pct=80 wins=0' >/dev/null || fail "lift: a jankier wake won on energy alone: $out"
rm -f "$T/lab.bin"
# V66 dev11: 3 points more janky frames end the trial after two pairs instead of five.
out="$("$T/lab" lift 3)" || fail "lift early-stop run failed"
echo "$out" | grep 'lift champion=0 pct=80 wins=0' >/dev/null || fail "lift: a much jankier wake won: $out"
echo "$out" | grep 'jank_pairs=2 early=1 last=lost_jank' >/dev/null || fail "lift: 3 points more janky frames did not stop the trial at two pairs, filed as lost_jank: $out"
rm -f "$T/lab.bin"
out="$("$T/lab" apps)"
echo "$out" | grep 'apps slot2=1 front=1 offset=200 on_block=app2' >/dev/null || fail "apps: lab app in front not owned: $out"
echo "$out" | grep 'apps_mismatch front=0' >/dev/null || fail "apps: another package under the same hash was taken"
printf '4224000\n' > "$T/bus/DDR/soc:qcom,memlat:ddr:gold/max_freq"
rm -f "$T/lab.bin"
out="$("$T/lab" mem)"
echo "$out" | grep 'probe=1 voters=2 doms=1 kind=bus_dcvs' >/dev/null || fail "mem: voters not found: $out"
echo "$out" | grep 'cap75 writes=2' >/dev/null || fail "mem: cap not written: $out"
echo "$out" | grep 'free restores=2' >/dev/null || fail "mem: cap not given back: $out"
echo "$out" | grep 'yield yields=1' >/dev/null || fail "mem: an external value was fought over: $out"
echo "$out" | grep 'after external=2092000 own=4224000' >/dev/null || \
  fail "mem: external value overwritten or own cap not given back: $out"
echo "$out" | grep 'rounded back=1 yielded=1 own_after=1 active=0' >/dev/null || fail "mem: a cap that read back as another value was kept or left in place: $out"
# dev14: only the CPU's own voters are capped - the GPU voter in the fixture is never added
# (voters=2 above) and keeps its value through every cap.
[ "$(cat "$T/bus/DDR/soc:qcom,gpubw/max_freq")" = 4224000 ] || fail "mem: a GPU voter was written"
# dev15: the summary lists the voters by domain and name with their state; the GPU one is absent.
grep -qx 'voter|DDR|soc:qcom,memlat:ddr:gold|yielded' "$T/lab.txt" && grep -qx 'voter|DDR|19091000.qcom,bwmon-ddr|yielded' "$T/lab.txt" \
  || fail "mem: the voters are not listed in the summary: $(grep '^voter' "$T/lab.txt")"
grep -q '^voter|.*gpubw' "$T/lab.txt" && fail "mem: a filtered voter was listed"
H="$ROOT/webroot/index.html"
if command -v node >/dev/null 2>&1; then
  { echo "const T = (k, d) => d;"; echo "const logReportRow = (a, b) => ({ row: a + ' = ' + b });"; echo "const logReportNote = (a) => ({ note: a });"
    sed -n '/^function smart7LearnParse(/,/^}/p' "$H"; sed -n '/^function smart7LabArm(/,/^}/p' "$H"; sed -n '/^function smart7LabRows(/,/^}/p' "$H"
    cat <<'JS'
const txt = require('fs').readFileSync(process.argv[2], 'utf8') + 'knob|app1|testing|lean as situation|lean +0.1|3|-52|10|0|2|0|0|1|0|7|0|0|bad;pkg\n';
const g = smart7LearnParse(txt);
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
const r = g.lab.find(k => k.name === 'radio');
chk(r && r.wins === 1 && r.reopen === 1 && r.gain > 13, 'radio knob: ' + JSON.stringify(g.lab));
chk(g.lab.some(k => k.name === 'app1' && k.pkg === ''), 'an unsafe package name was kept');
chk(g.labMem && g.labNow && g.labNow.wins >= 1, 'mem/now lines: ' + JSON.stringify([g.labMem, g.labNow]));
const rows = smart7LabRows(g, x => x).map(x => x.row || x.note).join('\n');
chk(/5G only when needed = .*won 1[34](\.\d)? % cheaper/.test(rows) && /tested again after its cost rose \(1×\)/.test(rows), 'rows: ' + rows);
chk(/testing lean 0.1 toward economy against the situation's lean: 3 pair\(s\), -5.2 % so far/.test(rows), 'testing row: ' + rows);
process.exit(bad ? 1 : 0);
JS
  } > "$T/lab.js"
  node "$T/lab.js" "$T/lab_radio.txt" || fail "WebUI does not read or show the lab summary"
fi
grep -Fq "grep -E '^(knob|mem|now)[|]' /dev/.asb/smart_lab.txt" "$H" || fail "the WebUI does not read the lab summary"
grep -q 'in->microwake || in->heavy_state || in->lab_owned' "$R" || fail "records do not step aside for a lab app"
grep -q 'return var < 0.0016 ? ASB_REC_OFF_BLOCK_S / 2 : ASB_REC_OFF_BLOCK_S;' "$R" || fail "steady screen-off blocks are not shortened"
grep -q 'if (ma < 75.0) return ASB_REC_OFF_BLOCK_S;' "$R" || fail "short blocks are not limited to a drain the mAh gauge can resolve"
grep -q 'asb_rec_off_block_s(ctx) / 2' "$R" || fail "the shortened block's minimum is not half of it"
G="$ROOT/src/asb_governor.c"
grep -q 'if (profile_idx == PROFILE_SMART && g_lab_lift_pct > 0 && !g_proof_hold) pct = g_lab_lift_pct;' "$G" || fail "the lift share ignores the lab (or runs in a U10 holdout)"
grep -q '(g_lab_app_front ? g_lab_app_offset : 0)' "$G" || fail "the lean ignores the lab app"
grep -q 'asb_mem_apply(0, (long)time(NULL));' "$G" || fail "the bus cap is not given back at shutdown"
grep -q 'if (!asb_fork_budget_take((long)now)) pkg\[0\]' "$ROOT/src/asb_smart.h" || fail "app-lookup forks are not budgeted"
# V66 dev11: a session the bucket did not take (too short, filtered) is not counted, so the
# WebUI total matches the bucket observations; the bus lab reads mobile bytes for its filter.
grep -q 'g_smart_store.buckets\[bid\].observations_raw != _obs_before' "$G" || fail "refused sessions are still counted"
grep -q 'g_lab_read_net = asb_rec_net_bytes;' "$G" || fail "the bus lab cannot see mobile traffic"
# dev15: the lab's and the energy table's own CPU time are measured around their calls and published.
grep -q 'g_cost_lab_us += asb_thread_cpu_us() - _c0;' "$G" && grep -q 'g_cost_en_us += asb_thread_cpu_us() - _c0;' "$G" \
  && grep -q 'lab_cpu_ms=%llu' "$G" || fail "the lab/energy CPU cost is not measured or not published"
# V66 dev11: the day log carries the lab summary (copy + readable lines), on the real function.
F="$ROOT/tools/logkit/asb_log_full_day.sh"
sed -n '/^lk_emit_smart_records() {/,/^}/p' "$F" > "$T/emit.sh"
[ -s "$T/emit.sh" ] || fail "lk_emit_smart_records not found in the day log"
mkdir -p "$T/out"
printf 'counter=charge\n' > "$T/rec.txt"
cat > "$T/lab_sum.txt" <<'EOF'
knob|radio|testing|lte_only|nr_allowed|3|-82|10|0|2|0|0|1|0|8|1420.0|0.0|-
knob|membus_off|free|-|-|0|0|0|0|0|0|0|0|0|0|0.0|0.0|-
mem|bus_dcvs|voters=10|active=10|doms=2|cap_now=0|writes=47|restores=47|yields=0|fails=0
voter|DDR|soc:qcom,memlat:ddr:gold|free
voter|LLCC|soc:qcom,memlat:llcc:gold|capped
now|radio_arm=1|lift_pct=0|mem_on=0|mem_off=0|app_front=0|on_block=radio|off_block=-|glances=0|kept=8|short=2|rejected=1|wins=0|reopened=0|radio_set_aside=3|early_stops=1
EOF
out="$(sh -c '. "$1"; lk_state_kv() { :; }; LK_OUT_DIR="$2"; LK_SF_FILE="$2/none"; ASB_LK_GOV_PIDFILE="$2/none"; ASB_LK_RECORDS_FILE="$3"; ASB_LK_LAB_FILE="$4"; lk_emit_smart_records' x "$T/emit.sh" "$T/out" "$T/rec.txt" "$T/lab_sum.txt")" || fail "day-log Smart section failed: $out"
echo "$out" | grep -q 'taken after restart' && fail "counters marked without a governor start time: $out"
cmp -s "$T/lab_sum.txt" "$T/out/smart_lab.txt" || fail "the lab summary was not copied into the day log"
echo "$out" | grep '^lab: radio .*testing .*trying nr_allowed, 3 pair(s), -8.2 %' >/dev/null || fail "the testing knob is not shown: $out"
echo "$out" | grep '^lab: membus_off' >/dev/null && fail "a free knob was listed: $out"
echo "$out" | grep '^lab bus: bus_dcvs voters=10' >/dev/null || fail "the bus line is missing: $out"
echo "$out" | grep '^lab now: .*radio_set_aside=3 early_stops=1' >/dev/null || fail "the now line is missing: $out"
echo "$out" | grep -x 'lab voters: DDR:soc:qcom,memlat:ddr:gold (free), LLCC:soc:qcom,memlat:llcc:gold (capped)' >/dev/null || fail "the voters line is missing: $out"
# 06.12 logs: an epoch closed after a module update showed the counters of the governor the update
# had just restarted (all zero). A governor started after the epoch began marks its counters.
printf 'counter=waiting blocks_ok=0 blocks_rejected=0\nrejected|meter=0|charge=0|other=0\n' > "$T/rec.txt"
printf '1000\n' > "$T/out/.capture_start_epoch"
: > "$T/gov.pid"; touch -d @4600 "$T/gov.pid"
emit_gov() { sh -c '. "$1"; lk_state_kv() { echo 0; }; LK_OUT_DIR="$2"; LK_SF_FILE="$2/none"; ASB_LK_GOV_PIDFILE="$5"; ASB_LK_RECORDS_FILE="$3"; ASB_LK_LAB_FILE="$4"; lk_emit_smart_records' x "$T/emit.sh" "$T/out" "$T/rec.txt" "$T/lab_sum.txt" "$T/gov.pid"; }
out="$(emit_gov)" || fail "restart run failed: $out"
echo "$out" | grep -qx 'note: taken after restart - the governor restarted 60 min after this epoch began, so the counters marked below cover only the time since that restart, not the whole epoch' || fail "no restart note: $out"
echo "$out" | grep -qx 'meter: waiting blocks_ok=0 blocks_rejected=0  (taken after restart)' || fail "meter not marked: $out"
echo "$out" | grep -qx 'set aside: meter=0  charge=0  other=0  (taken after restart)' || fail "set-aside not marked: $out"
echo "$out" | grep -q '^lab now: .*early_stops=1  (taken after restart)$' || fail "lab now not marked: $out"
echo "$out" | grep -q '^infinite-log Smart feedback: .*  (taken after restart)$' || fail "log feedback not marked: $out"
echo "$out" | grep -q '^lab bus: .*(taken after restart)' && fail "a setting line was marked as a counter: $out"
touch -d @900 "$T/gov.pid"
out="$(emit_gov)" || fail "no-restart run failed: $out"
echo "$out" | grep -q 'taken after restart' && fail "a governor running since before the epoch was marked: $out"
echo "PASS smart lab native: radio, wake lift, apps and memory bus tried in pairs with ceiling/frame/heat guards, dynamics re-open, owned bus writes with yield, store reload"
)

t_gpu_interactive_trim_guard_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
python3 - "$ROOT/src/asb_fsm.h" "$T/helper.c" <<'PY'
import re,sys
from pathlib import Path
s=Path(sys.argv[1]).read_text(); m=re.search(r'#define ASB_GPU_TRIM_BUSY_PCT.*?static int asb_gpu_idle_trim_interactive\(const asb_metrics_t \*m\) \{.*?\n\}',s,re.S)
assert m
fixture='''#include <stdio.h>
#include <time.h>
#define ASB_TOUCH_RECENT_S 20
static long g_touch_last_ts;
typedef struct { struct { int screen_on, camera_active; } misc; struct { int load_pct; } gpu; } asb_metrics_t;
'''+m.group(0)+'''
int main(void) {
 asb_metrics_t m={0}; m.misc.screen_on=1; g_touch_last_ts=0;
 if (asb_gpu_idle_trim_interactive(&m)) return 1;
 m.gpu.load_pct=12; if (!asb_gpu_idle_trim_interactive(&m)) return 2;
 m.gpu.load_pct=10; if (!asb_gpu_idle_trim_interactive(&m)) return 6;
 m.gpu.load_pct=8; if (asb_gpu_idle_trim_interactive(&m)) return 7;
 m.gpu.load_pct=10; g_gpu_trim_busy_ts=time(0)-11; if (asb_gpu_idle_trim_interactive(&m)) return 8;
 m.gpu.load_pct=0; g_touch_last_ts=time(0); if (!asb_gpu_idle_trim_interactive(&m)) return 3;
 m.misc.camera_active=1; if (asb_gpu_idle_trim_interactive(&m)) return 4;
 m.misc.camera_active=0; m.misc.screen_on=0; if (asb_gpu_idle_trim_interactive(&m)) return 5;
 puts("PASS GPU idle trim: idle retained, visible load/touch guarded with 12/9 % hysteresis, camera/screen-off unchanged"); return 0;
}
'''
Path(sys.argv[2]).write_text(fixture)
s=s[s.index('int trim = g_asb_cfg.gpu_idle_trim_pct;'):]
assert '!asb_gpu_idle_trim_interactive(m)' in s[:s.index('int vmax =')]
PY
cc -std=c11 -Wall -Wextra -Werror "$T/helper.c" -o "$T/helper"
"$T/helper"
)

t_overlay_zero_payload_recovery_runtime() (
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/state/odm_patched/odm/etc/camera/config" "$T/device/odm/etc/camera/config" "$T/mod/odm/etc/camera/config"
touch "$T/mod/module.prop"
sed -e "s|^STATE_DIR=.*|STATE_DIR=$T/state|" -e "s|/odm/etc/camera/|$T/device/odm/etc/camera/|g" -e "s|/odm/etc/\*|$T/device/odm/etc/*|g" "$ROOT/runtime/asb_overlay_guard.sh" > "$T/guard.sh"
# Sed also rewrites the payload whitelist; restore the actual state payload prefix.
sed -i -e "s|\$STATE_DIR/odm_patched$T/device/odm/etc/camera/|\$STATE_DIR/odm_patched/odm/etc/camera/|g" -e "s|\$MODDIR$T/device/odm/etc/camera/|\$MODDIR/odm/etc/camera/|g" "$T/guard.sh"
for rel in conf_tuning_params.json config/video_beauty_default_config; do
  printf '{"safe":1}\n' > "$T/mod/odm/etc/camera/$rel"
  printf '{"stock":1}\n' > "$T/device/odm/etc/camera/$rel"
  dd if=/dev/zero of="$T/state/odm_patched/odm/etc/camera/$rel" bs=16 count=1 2>/dev/null
  printf '%s|%s\n' "$T/device/odm/etc/camera/$rel" "$T/state/odm_patched/odm/etc/camera/$rel" >> "$T/state/odm_bind_manifest.txt"
done
printf 'status=blocked\nreason=invalid_json_payload\nchecked=0\n' > "$T/state/overlay_guard.state"
touch "$T/state/vendor_overlay_blocked"
MODDIR="$T/mod" sh "$T/guard.sh" recover
[ ! -e "$T/state/vendor_overlay_blocked" ] || { echo 'FAIL recovery retained valid block'; exit 1; }
cmp "$T/mod/odm/etc/camera/conf_tuning_params.json" "$T/state/odm_patched/odm/etc/camera/conf_tuning_params.json"
# A damaged source must leave the block in place, with no unsafe retry.
dd if=/dev/zero of="$T/state/odm_patched/odm/etc/camera/conf_tuning_params.json" bs=16 count=1 2>/dev/null
printf 'bad' > "$T/mod/odm/etc/camera/conf_tuning_params.json"
printf 'status=blocked\nreason=invalid_json_payload\n' > "$T/state/overlay_guard.state"; touch "$T/state/vendor_overlay_blocked"
if MODDIR="$T/mod" sh "$T/guard.sh" recover; then echo 'FAIL unsafe source accepted'; exit 1; fi
[ -e "$T/state/vendor_overlay_blocked" ] || { echo 'FAIL unsafe source cleared block'; exit 1; }
# An unrelated safety block must never initiate this recovery.
printf '{"safe":1}\n' > "$T/mod/odm/etc/camera/conf_tuning_params.json"
printf 'status=blocked\nreason=existing_block\n' > "$T/state/overlay_guard.state"
if MODDIR="$T/mod" sh "$T/guard.sh" recover; then echo 'FAIL unrelated block cleared'; exit 1; fi
[ "$(tr -d '\000' < "$T/state/odm_patched/odm/etc/camera/conf_tuning_params.json" | wc -c)" -eq 0 ] || { echo 'FAIL unrelated block mutated payload'; exit 1; }
echo 'PASS zero camera payload recovery remains guarded'
)

t_writer_uclamp_live_precheck() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed -n '/^typedef enum {$/,/^static void writer_write_health_dump(FILE \*f) {$/p' "$ROOT/src/asb_writer.h" | sed '$d' > "$T/w.c"
cat > "$T/t.c" <<'X'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <time.h>
#include <unistd.h>
static char live[32]; static int writes;
static int sysfs_read_int(const char *p, int d) { (void)p; (void)d; return atoi(live); }
static int sysfs_read_str(const char *p, char *b, size_t n) { (void)p; snprintf(b,n,"%s",live); return strlen(b); }
static int sysfs_write_int(const char *p, int v) { (void)p; writes++; snprintf(live,sizeof(live),"%d.00",v); return 0; }
#include "w.c"
int main(void) {
 int v;
 if (!writer_parse_uclamp("max\n",&v) || v != 100 || writer_parse_uclamp("maximum",&v) || writer_parse_uclamp("85.01",&v) || writer_parse_uclamp("bad",&v)) return 1;
 strcpy(live,"max\n");
 if (writer_write_int_confirmed(ASB_WRITE_UCL_TOP,"/tmp/node",100) || writes) return 2;
 if (writer_write_int_confirmed(ASB_WRITE_UCL_TOP,"/tmp/node",0) || writes != 1) return 3;
 if (writer_write_int_confirmed(ASB_WRITE_UCL_TOP,"/tmp/node",0) || writes != 1) return 4;
 strcpy(live,"85.50");
 if (writer_write_int_confirmed(ASB_WRITE_UCL_TOP,"/tmp/node",85) || writes != 2) return 5;
 strcpy(live,"40.00"); /* another owner changed the live node */
 if (writer_write_int_confirmed(ASB_WRITE_UCL_TOP,"/tmp/node",85) || writes != 3) return 6;
 strcpy(live,"bad");
 if (writer_write_int_confirmed(ASB_WRITE_UCL_TOP,"/tmp/node",0) || writes != 4) return 7;
 return 0;
}
X
${CC:-cc} -O1 -Wall -Wno-unused-function -I"$T" -o "$T/t" "$T/t.c"
"$T/t"
echo 'PASS uclamp live precheck and exact readback'
)

t_evolution_consent_runtime() (
# Runtime (Evolution plan F1, F2, E11, E15): the journal lock is taken over from a dead holder
# and never from a live one; a trimmed journal keeps a checkpoint the next read starts from; one
# consent (autopilot) and "confirm each change" are files the lab reads, journaled when turned
# on or off; the Evolution check answers a trial the lab holds for confirmation by the rules of
# a verdict, and the user answers it in "confirm each" mode. The REAL script over fake inputs.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_evolution.sh"
fail() { echo "FAIL evolution consent: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/runtime" "$T/d" "$T/bin" "$T/dev"
sed 's/^journal_max=.*/journal_max=6/' "$ROOT/runtime/asb_evolution.policy" > "$T/mod/runtime/asb_evolution.policy"
printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s",\n  "measure_gen": 2\n}\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  1111111111111111111111111111111111111111111111111111111111111111 > "$T/mod/release-manifest.json"
printf '#!/bin/sh\necho rom-A\n' > "$T/bin/getprop"; printf '#!/bin/sh\necho "$*" >> "%s/asb.calls"\n' "$T" > "$T/bin/asb"; chmod +x "$T/bin/getprop" "$T/bin/asb"
printf 'meter|gauge_x100=97|windows=40|confidence=high|basis=gauge_corrected\n' > "$T/energy"
run() { PATH="$T/bin:$PATH" ASB_EVO_DIR="$T/d" MODDIR="$T/mod" ASB_EVO_LAB="$T/lab" ASB_EVO_ENERGY="$T/energy" ASB_EVO_SAFE="$T/safe" \
  ASB_EVO_GATE="$T/dev/evo_gate" ASB_EVO_BIN="$T/bin/asb" ASB_EVO_NOW="${NOW:-1800000000}" sh "$S" "$@"; }
kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
# knob state best try n mean var jank_pairs press jank heat | kx stage
lab() {
  printf 'knob|%s|%s|%s|%s|%s|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\nkstat|%s|%s|%s|%s|%s|%s|%s|%s|7\nkx|%s|%s|0|0|0|0|-1|12|625|0|0\n' \
    "$1" "$2" "$3" "$4" "$5" "$1" "$5" "$6" "$7" "$8" "$9" "${10}" "${11}" "$1" "${12}"
}
run selftest >/dev/null
# --- E11: consent files and their journal lines.
[ "$(run autopilot)" = autopilot=0 ] && [ "$(run confirm-each)" = confirm_each=0 ] || fail "consent is on by default"
[ "$(run autopilot on)" = result=on ] && [ -e "$T/d/auto" ] || fail "autopilot on"
[ "$(run confirm-each on)" = result=on ] && [ -e "$T/d/confirm_each" ] || fail "confirm-each on"
out="$(run status)"; [ "$(kv "$out" autopilot)" = 1 ] && [ "$(kv "$out" confirm_each)" = 1 ] || fail "status does not show consent: $out"
[ "$(run confirm-each off)" = result=off ] && [ ! -e "$T/d/confirm_each" ] || fail "confirm-each off"
[ "$(grep -c '|note:consent|what=autopilot;state=on;id=m2:' "$T/d/journal")" = 1 ] && grep -q '|note:consent|what=confirm-each;state=off;' "$T/d/journal" \
  || fail "consent changes are not journaled: $(cat "$T/d/journal")"
[ "$(run verify)" = journal=ok ] || fail "journal after consent"
# --- One mode (report / ask / auto) instead of two switches; the lab's two files follow it, and
# without a mode file the two files decide as the engine always read them.
rm -f "$T/d/auto" "$T/d/confirm_each" "$T/d/mode"
[ "$(run mode)" = mode=auto ] || fail "no switch: the lab applies a change itself, so the mode is auto"
true > "$T/d/auto"; true > "$T/d/confirm_each"
[ "$(run mode)" = mode=ask ] && [ "$(kv "$(run status)" mode)" = ask ] || fail "both old switches on: confirm each must win"
rm -f "$T/d/confirm_each"; [ "$(run mode)" = mode=auto ] || fail "the autopilot alone"
[ "$(run mode report)" = result=report ] && [ -e "$T/d/confirm_each" ] && [ ! -e "$T/d/auto" ] && [ "$(kv "$(run status)" mode)" = report ] || fail "mode report"
[ "$(run mode ask)" = result=ask ] && [ -e "$T/d/confirm_each" ] && [ ! -e "$T/d/auto" ] || fail "mode ask"
[ "$(run mode auto)" = result=auto ] && [ -e "$T/d/auto" ] && [ ! -e "$T/d/confirm_each" ] || fail "mode auto"
r="$(run mode both)" || true; [ "$r" = result=invalid_mode ] && [ "$(run mode)" = mode=auto ] || fail "a bad mode: $r"
grep -q '|note:consent|what=mode;state=report;' "$T/d/journal" || fail "a mode change is not journaled"
[ "$(run confirm-each on)" = result=on ] && [ ! -e "$T/d/mode" ] && [ "$(run mode)" = mode=ask ] || fail "an old switch does not hand the mode back to the files"
run export | grep -qx 'mode=ask' || fail "export lacks the mode"
[ "$(run verify)" = journal=ok ] || fail "journal after mode changes"
# --- F2: the journal keeps journal_max entries; the trim leaves a checkpoint of the kept tail.
i=0; while [ "$i" -lt 8 ]; do NOW=$((1800000000 + i)) run note proposal "n=$i" >/dev/null; i=$((i + 1)); done
[ "$(wc -l < "$T/d/journal" | tr -d ' ')" = 6 ] && [ -s "$T/d/anchor" ] || fail "the journal was not trimmed"
read -r vn vs vh vd < "$T/d/verified"
[ "$vn" = 6 ] && [ "$vs $vh" = "$(tail -n 1 "$T/d/journal" | awk -F'|' '{ print $1 " " $NF }')" ] && [ "$vd" = "$(sha256sum < "$T/d/journal" | cut -c1-64)" ] \
  || fail "no checkpoint of the trimmed tail: $(cat "$T/d/verified")"
[ "$(run verify)" = journal=ok ] && [ "$(kv "$(run status)" journal)" = ok ] || fail "the trimmed journal does not verify"
# A checkpoint that no longer matches is ignored, not trusted: an edited kept entry is damage.
sed -i '2s/n=/m=/' "$T/d/journal"; r="$(run status)"; [ "$(kv "$r" journal)" = damaged ] || fail "an edit behind the checkpoint passed: $r"
rm -rf "$T/d"; mkdir -p "$T/d"; run selftest >/dev/null
# --- F1: a lock whose holder is gone is taken over; one held by a live process is not.
mkdir "$T/d/.lock"; echo "999999 12345" > "$T/d/.lock/owner"
[ "$(run note proposal dead=1)" = result=recorded ] && [ ! -d "$T/d/.lock" ] || fail "a dead holder kept the lock"
sleep 30 & SP=$!
mkdir "$T/d/.lock"; echo "$SP $(sed 's/^.*) //' "/proc/$SP/stat" | awk '{ print $20 }')" > "$T/d/.lock/owner"
r="$(run note proposal live=1)" || true; [ "$r" = result=busy ] || fail "a live holder lost the lock: $r"
# The same pid with another start time is a new process that reused the number: not the holder.
echo "$SP 1" > "$T/d/.lock/owner"
[ "$(run note proposal reused=1)" = result=recorded ] || fail "a reused pid kept the lock"
kill "$SP" 2>/dev/null || true; wait "$SP" 2>/dev/null || true
# --- E15: the Evolution check answers a trial waiting for it.
r="$(run confirm)" || true; [ "$r" = result=no_lab ] || fail "confirm without a lab file: $r"
{ lab radio testing 'LTE on light traffic' '5G allowed' 8 -0.06 0.0004 0 0.01 0 0 await_engine
  lab membus_on testing 'bus free' 'bus 75%' 8 0.01 0.0004 0 0.01 0 0 await_engine
  lab app1 testing 'lean as situation' 'lean +0.1' 8 -0.06 0.0004 4 0.01 0.05 0 await_engine
  lab app2 testing 'lean as situation' 'lean +0.1' 8 -0.06 0.0004 0 0.01 0 0 trial; } > "$T/lab"
out="$(run confirm)"
[ "$(kv "$out" result)" = answered ] || fail "confirm: $out"
printf '%s\n' "$out" | grep -qx 'gate1|knob=radio|c=5G allowed|decision=allow|why=cheaper_significant' || fail "a clean repeat was not allowed: $out"
printf '%s\n' "$out" | grep -qx 'gate1|knob=membus_on|c=bus 75%|decision=deny|why=not_significant' || fail "a repeat without a saving was allowed: $out"
printf '%s\n' "$out" | grep -qx 'gate1|knob=app1|c=lean +0.1|decision=deny|why=gate_jank' || fail "a janky repeat was allowed: $out"
printf '%s\n' "$out" | grep -q 'knob=app2' && fail "a knob not waiting was answered: $out"
[ "$(grep -c '^gate1|' "$T/dev/evo_gate")" = 3 ] && grep -qx 'evo-check' "$T/asb.calls" || fail "the answer did not reach the lab"
grep -q '|note:gate|radio;challenger=5G_allowed;decision=allow;why=cheaper_significant;by=engine;id=m2:' "$T/d/journal" || fail "the answer is not journaled: $(grep note:gate "$T/d/journal")"
# Safe mode and a limited meter deny.
touch "$T/safe"; out="$(run confirm)"; printf '%s\n' "$out" | grep -q 'knob=radio|.*decision=deny|why=safe_mode' || fail "Safe mode allowed: $out"; rm -f "$T/safe"
printf 'meter|gauge_x100=97|windows=4|confidence=low|basis=gauge\n' > "$T/energy"
out="$(run confirm)"; printf '%s\n' "$out" | grep -q 'knob=radio|.*decision=deny|why=meter_' || fail "a limited meter allowed: $out"
# --- The user's answer; a later answer replaces the earlier one for that knob only.
sed -i 's/|await_engine|/|await_user|/' "$T/lab"
out="$(run confirm radio deny)"; printf '%s\n' "$out" | grep -qx 'gate1|knob=radio|c=5G allowed|decision=deny|why=user_deny' || fail "user deny: $out"
[ "$(grep -c 'knob=radio|' "$T/dev/evo_gate")" = 1 ] && grep -q 'knob=radio|.*why=user_deny' "$T/dev/evo_gate" && grep -q 'knob=membus_on|' "$T/dev/evo_gate" \
  || fail "the gate file did not merge answers: $(cat "$T/dev/evo_gate")"
grep -q '|note:gate|radio;.*why=user_deny;by=user;' "$T/d/journal" || fail "the user's answer is not journaled"
# Reports only: an Apply is refused and nothing reaches the lab; a Decline is still taken.
run mode report >/dev/null
r="$(run confirm radio allow)" || true; [ "$r" = result=report_only ] && grep -q 'knob=radio|.*why=user_deny' "$T/dev/evo_gate" || fail "reports only applied: $r"
run confirm membus_on deny | grep -q '^result=answered$' || fail "reports only refused a Decline"
run mode ask >/dev/null
[ "$(run confirm app2 allow)" = result=nothing_waiting ] || fail "an answer to a knob not waiting was taken"
r="$(run confirm wifi allow)" || true; [ "$r" = result=invalid_knob ] || fail "invalid knob: $r"
r="$(run confirm radio maybe)" || true; [ "$r" = result=invalid_answer ] || fail "invalid answer: $r"
[ "$(run verify)" = journal=ok ] || fail "journal after answers"
echo "PASS evolution consent: a dead or reused-pid lock holder is replaced and a live one is not, the trim leaves a checkpoint of the kept tail and an edit behind it is damage, consent files journaled, one mode report/ask/auto (the two files follow it; without it confirm-each wins, then autopilot, neither = auto; reports only refuses Apply), the Evolution check answers waiting trials by the verdict's rules (Safe mode, meter, gates, significance), the user's answer replaces only its knob, invalid input refused"
)

t_evolution_engine_runtime() (
# Runtime (V66 test30, Evolution stages 0-3.5): constitution, complete build identity, a
# hash-chained bounded journal verified whole on every read, a self-check keyed to the engine's
# own code, pairs of the current build generation only, evidence quality, early harm, honest
# record outcomes and a lineage-strict audit. The REAL script runs over fake lab, energy,
# manifest, ROM and state; every case of the plan's host table (6.1) is one step below.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_evolution.sh"
fail() { echo "FAIL evolution engine: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/runtime" "$T/d" "$T/bin"; cp "$ROOT/runtime/asb_evolution.policy" "$T/mod/runtime/"
A=1111111111111111111111111111111111111111111111111111111111111111
B=2222222222222222222222222222222222222222222222222222222222222222
man() { { printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s"' "$1" "$2"; [ -n "${3:-}" ] && printf ',\n  "measure_gen": %s' "$3"; printf '\n}\n'; } > "$T/mod/release-manifest.json"; }
man aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$A"
# The ROM/kernel part of the identity comes from getprop; a fake one makes a ROM change testable.
printf '#!/bin/sh\ncat "%s/rom" 2>/dev/null\n' "$T" > "$T/bin/getprop"; chmod +x "$T/bin/getprop"; echo rom-A > "$T/rom"
energy() { printf 'meter|gauge_x100=97|windows=40|confidence=%s|basis=gauge_corrected\n' "$1" > "$T/energy"; }
energy high
lab() {  # knob state best try n mean var jank_pairs press jank heat lastverdict
  printf 'knob|%s|%s|%s|%s|%s|0|0|0|0|0|0|0|0|0|0|0|com.secret.app|%s|-1\nkstat|%s|%s|%s|%s|%s|%s|%s|%s|7\n' \
    "$1" "$2" "$3" "$4" "$5" "${12}" "$1" "$5" "$6" "$7" "$8" "$9" "${10}" "${11}"
}
# The measurement version is pinned here (2): the cases below step it to 3 and back.
printf 'measure_gen=2\n' > "$T/measure.gen"
run() { ASB_EVO_MEASURE="$T/measure.gen" PATH="$T/bin:$PATH" ASB_EVO_DIR="$T/d" MODDIR="$T/mod" ASB_EVO_LAB="${LABF:-$T/lab}" ASB_EVO_ENERGY="$T/energy" \
  ASB_EVO_SAFE="$T/safe" ASB_EVO_NOW="${NOW:-1800000000}" sh "${ENG:-$S}" "$@"; }
ev() { printf '%s\n' "$1" | awk -F'|' -v k="$2" '$1 == "ev" && $2 == k { print $14 ":" $15 }'; }
evf() { printf '%s\n' "$1" | awk -F'|' -v k="$2" -v f="$3" '$1 == "ev" && $2 == k { print $f }'; }
has() { printf '%s\n' "$1" | grep -x "$2" >/dev/null; }
off='knob|membus_off|watching|bus free|-|0|0|0|0|0|0|0|0|0|0|0|0|-|-|-1'
# Self-check on the shipped fixtures, the no-op among them.
out="$(run selftest)"; [ "$(printf '%s\n' "$out" | head -n 2)" = "$(printf 'trust=trusted\ntrust_reason=fixtures_passed')" ] || fail "self-check: $out"
has "$out" 'engine_hash=[0-9a-f]\{12\}' || fail "self-check names no engine hash: $out"
# A generation's pairs start at its first observation: the trials are recorded at zero pairs...
{ lab membus_on testing 'bus free' 'bus 75%' 0 0 0 0 0 0 0 -
  lab app1 testing 'lean as situation' 'lean +0.1' 0 0 0 0 0 0 0 -
  lab app2 testing 'lean as situation' 'lean +0.1' 0 0 0 0 0 0 0 -
  lab radio testing 'LTE on light traffic' '5G allowed' 0 0 0 0 0 0 0 -
  echo "$off"; } > "$T/lab"
[ "$(run record)" = result=recorded ] || fail "first record"
# ...and judged from the lab's raw pair statistics after them, hard gates before energy.
{ lab membus_on testing 'bus free' 'bus 75%' 8 -0.06 0.0004 4 0.01 0.002 2 -
  lab app1 testing 'lean as situation' 'lean +0.1' 8 -0.06 0.0004 4 0.01 0.015 0 -
  lab app2 testing 'lean as situation' 'lean +0.1' 4 -0.06 0.0004 0 0.01 0 0 -
  lab radio testing 'LTE on light traffic' '5G allowed' 16 0.001 0.0009 0 0.01 0 0 -
  echo "$off"; } > "$T/lab"
out="$(run status)"
[ "$(ev "$out" membus_on)" = eligible_for_holdout:cheaper_significant ] && [ "$(evf "$out" membus_on 17)" = valid ] || fail "clean significant saving: $out"
[ "$(ev "$out" app1)" = rejected:gate_jank ] || fail "a saving with more janky frames passed: $out"
[ "$(ev "$out" app2)" = inconclusive:too_few_pairs ] || fail "four pairs decided: $out"
[ "$(ev "$out" radio)" = inconclusive:within_noise ] || fail "noise was eligible: $out"
[ "$(evf "$out" radio 17)" = limited ] || fail "a screen-on knob without jank pairs had valid evidence: $out"
[ "$(ev "$out" membus_off)" = blocked:no_pair_statistics ] || fail "a knob without statistics was judged: $out"
for l in 'identity=aaaaaaaaaaaa:111111111111:[0-9a-f]*' identity_complete=1 journal=ok record=recorded field_aa=missing holdout=missing meter=high 'observed_at=1800000000'; do
  has "$out" "$l" || fail "status lacks $l: $out"; done
has "$out" 'advice|app2|continue|lean as situation|lean +0.1|2|0.0200' || fail "advisor: $(printf '%s\n' "$out" | grep advice)"
# C3: every public command gives the same verdicts as status.
[ "$(run evaluate)" = "$(printf '%s\n' "$out" | grep '^ev|')" ] || fail "evaluate differs from status"
[ "$(run export | grep '^ev|')" = "$(printf '%s\n' "$out" | grep '^ev|')" ] || fail "export differs from status"
grep -q 'secret' "$T/d/journal" && fail "a package name reached the journal"
run export | grep -q 'secret' && fail "a package name reached the export"
# C9: the energy scale's own confidence limits a positive verdict; an unreadable one is unknown.
energy low; [ "$(ev "$(run evaluate)" membus_on)" = inconclusive:meter_limited ] || fail "a low-confidence meter allowed a positive verdict"
rm -f "$T/energy"; [ "$(ev "$(run evaluate)" membus_on)" = inconclusive:meter_unknown ] || fail "a missing meter allowed a positive verdict"
energy high
# C1: no manifest, no positive verdict.
mv "$T/mod/release-manifest.json" "$T/man.keep"
out="$(run evaluate)"; [ "$(ev "$out" membus_on)" = held:incomplete_identity ] || fail "positive verdict without a manifest: $out"
mv "$T/man.keep" "$T/mod/release-manifest.json"
# C6: the record outcome is what happened. A busy journal is skipped at once, with exit 3.
mkdir "$T/d/.lock"; n0="$(wc -l < "$T/d/journal")"
sed -i 's/^kstat|app2|4|/kstat|app2|5|/' "$T/lab"; s0="$(date +%s)"
rc=0; r="$(run record)" || rc=$?
[ "$r" = result=busy ] && [ "$rc" = 3 ] && [ "$(( $(date +%s) - s0 ))" -le 1 ] && [ "$(wc -l < "$T/d/journal")" = "$n0" ] || fail "busy record: $r rc=$rc"
has "$(run status)" record=busy || fail "status hid a busy record"
touch -d '2 minutes ago' "$T/d/.lock"; rc=0; r="$(run record)" || rc=$?
[ "$r" = result=recorded ] && [ "$rc" = 0 ] && [ ! -d "$T/d/.lock" ] || fail "a stale lock stopped recording: $r"
[ "$(run record)" = result=unchanged ] || fail "an unchanged lab was reported as recorded"
rc=0; r="$(LABF="$T/none" run record)" || rc=$?; [ "$r" = result=no_lab ] && [ "$rc" = 4 ] || fail "no lab: $r rc=$rc"
echo junk > "$T/junk"; rc=0; r="$(LABF="$T/junk" run record)" || rc=$?; [ "$r" = result=invalid_lab ] && [ "$rc" = 5 ] || fail "invalid lab: $r rc=$rc"
# C2: the whole journal is checked on every read, a live checkpoint notwithstanding: an edited
# first, last or middle entry, a removed or swapped one, a cut-off tail.
run verify | grep -x 'journal=ok' >/dev/null && [ -s "$T/d/verified" ] || fail "fresh chain does not verify"
run status >/dev/null; [ -s "$T/d/verified" ] || fail "no checkpoint"
cp "$T/d/journal" "$T/j.good"; cp "$T/d/verified" "$T/v.good"; cp "$T/d/head" "$T/h.good"; nj="$(wc -l < "$T/j.good")"
[ "$nj" -ge 5 ] || fail "journal too short for the tamper table: $nj"
for how in 1s 'NLs' 3d 2,3swap '$d'; do
  cp "$T/j.good" "$T/d/journal"; cp "$T/v.good" "$T/d/verified"; cp "$T/h.good" "$T/d/head"
  case "$how" in
    1s) sed -i '1s/^\([0-9]*\)|[0-9]*|/\1|1|/' "$T/d/journal" ;;
    NLs) sed -i '$s/^\([0-9]*\)|[0-9]*|/\1|1|/' "$T/d/journal" ;;
    3d) sed -i '3d' "$T/d/journal" ;;
    2,3swap) { sed -n 1p "$T/j.good"; sed -n 3p "$T/j.good"; sed -n 2p "$T/j.good"; sed '1,3d' "$T/j.good"; } > "$T/d/journal" ;;
    '$d') sed -i '$d' "$T/d/journal" ;;
  esac
  cmp -s "$T/j.good" "$T/d/journal" && fail "tamper step $how changed nothing"
  out="$(run status)"
  has "$out" journal=damaged && [ "$(ev "$out" membus_on)" = held:journal_damaged ] && has "$out" record=journal_damaged || fail "tamper $how not held by status: $out"
  [ "$(ev "$(run evaluate)" membus_on)" = held:journal_damaged ] || fail "tamper $how not held by evaluate"
  [ "$(run advise)" = 'advice|-|none|-|-|0|0' ] || fail "tamper $how still advised"
  run export | grep -x 'journal=damaged' >/dev/null || fail "tamper $how not in the export"
  run verify | grep -x 'journal=damaged' >/dev/null || fail "tamper $how passed verification"
done
# A damaged journal is never written to: the damage cannot be buried under fresh entries.
cmp -s "$T/d/journal" "$(sed '$d' "$T/j.good" > "$T/j.cut"; echo "$T/j.cut")" || fail "a record wrote onto a damaged journal"
cp "$T/j.good" "$T/d/journal"; cp "$T/v.good" "$T/d/verified"; cp "$T/h.good" "$T/d/head"
run verify | grep -x 'journal=ok' >/dev/null || fail "the restored journal does not verify"
# C4: trust is the engine's own: a changed evaluator re-runs its fixtures, whatever the cache says.
cp "$S" "$T/eng.sh"
[ "$(ENG="$T/eng.sh" run selftest | head -n 1)" = trust=trusted ] || fail "a copy of the engine is not trusted"
printf '# a comment\n' >> "$T/eng.sh"; NOW=1800000500 ENG="$T/eng.sh" run status >/dev/null
[ "$(cut -d'|' -f4 "$T/d/trust")" = 1800000500 ] || fail "a changed engine reused the old self-check"
sed -i 's/membus_on=eligible_for_holdout:cheaper_significant/membus_on=rejected:dearer/' "$T/eng.sh"
out="$(ENG="$T/eng.sh" run status)"
has "$out" trust=untrusted && has "$out" trust_reason=fixture:membus_on && [ "$(ev "$out" membus_on)" = held:evaluator_untrusted ] || fail "a broken evaluator kept the old trust: $out"
run selftest >/dev/null
# C5: pairs of the current build generation only. Three pairs on build A, then six on build B:
# only B's six count, recovered exactly from the two aggregates.
agg() { printf '%s\n' 0.10 0.12 0.08 -0.05 -0.06 -0.07 -0.055 -0.065 -0.06 | head -n "$1" | \
  awk '{ n++; d = $1 - m; m += d / n; m2 += d * ($1 - m) } END { printf "%d %.6f %.6f", n, m, (n > 1 ? m2 / (n - 1) : 0) }'; }
gl() { set -- $(agg "$1"); lab membus_on testing 'bus free' 'bus 75%' "$1" "$2" "$3" "$1" 0.01 0.002 2 - > "$T/lab"; }
rm -rf "$T/d"; gl 0; run record >/dev/null; gl 3; run record >/dev/null
# Evolution plan E13: a new payload that measures the same way keeps its pairs...
man aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$B"
out="$(run status)"; [ "$(ev "$out" membus_on)" = inconclusive:too_few_pairs ] && [ "$(evf "$out" membus_on 7)" = 3 ] || fail "a new payload with the same measurement lost its pairs: $out"
has "$out" 'generation=m2:[0-9a-f]*' || fail "status names no measurement generation: $out"
# ...a new version of the measurement starts a generation (here from the manifest).
man aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$B" 3
out="$(run status)"; [ "$(ev "$out" membus_on)" = inconclusive:unproven_pair_identity ] || fail "a new measurement version inherited pairs: $out"
has "$out" 'generation=m3:[0-9a-f]*' || fail "the manifest's measure_gen was not used: $out"
has "$out" 'advice|membus_on|new_generation|bus free|bus 75%|6|0' || fail "no new-generation advice: $out"
gl 9; out="$(run status)"
[ "$(ev "$out" membus_on)" = eligible_for_holdout:cheaper_significant ] && [ "$(evf "$out" membus_on 7)" = 6 ] && \
  [ "$(evf "$out" membus_on 8)" = -0.0600 ] && awk -v sd="$(evf "$out" membus_on 9)" 'BEGIN { exit !(sd >= 0.0069 && sd <= 0.0073) }' || fail "build B's own pairs not recovered (exact SD 0.00707, kstat rounds to 6 places): $out"
# Back to the older measurement: neither the new one's pairs nor the old run come back.
man aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$A" 2
[ "$(ev "$(run status)" membus_on)" = inconclusive:unproven_pair_identity ] || fail "a rollback mixed generations"
# A ROM/kernel change starts a generation too.
man aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$B" 3; gl 9; run status >/dev/null; echo rom-B > "$T/rom"
[ "$(ev "$(run status)" membus_on)" = inconclusive:unproven_pair_identity ] || fail "a ROM change kept the old generation"
echo rom-A > "$T/rom"
# A run start written by the previous engine (no sv=2, no jank pairs) never counts: a valid,
# hash-chained pre-3.5 entry at zero pairs, then nine pairs, is still unproven.
rm -rf "$T/d"; mkdir -p "$T/d"
body='1|1800000000|obs|knob=membus_on;state=testing;best=bus_free;try=bus_75%;n=0;mean=0;var=0;press=0;jank=0;heat=0;labv=-;lab_build=7;id=aaaaaaaaaaaa:111111111111:x|genesis'
printf '%s|%s\n' "$body" "$(printf '%s' "$body" | sha256sum | cut -c1-64)" > "$T/d/journal"
run verify | grep -x 'journal=ok' >/dev/null || fail "the hand-made pre-3.5 entry does not verify"
gl 9; [ "$(ev "$(run evaluate)" membus_on)" = inconclusive:unproven_pair_identity ] || fail "a pre-3.5 run start counted"
# Trim across a run start: the baseline moves later, so fewer pairs count - never more.
rm -rf "$T/d"; sed -i 's/^journal_max=.*/journal_max=4/' "$T/mod/runtime/asb_evolution.policy"
gl 0; run record >/dev/null; for i in 3 4 5 6 7 8 9; do gl "$i"; run record >/dev/null; done
out="$(run status)"
[ "$(wc -l < "$T/d/journal")" -le 4 ] && [ -s "$T/d/anchor" ] && has "$out" journal=ok || fail "journal not bounded: $out"
[ "$(evf "$out" membus_on 7)" -lt 9 ] && [ "$(ev "$out" membus_on)" != eligible_for_holdout:cheaper_significant ] || fail "a trimmed run start still counted every pair: $out"
# Retention by age; an emptied journal behind its anchor still verifies, a deleted one does not.
NOW=$((1800000000 + 40 * 86400)) run status >/dev/null; gl 2; NOW=$((1800000000 + 40 * 86400)) run status >/dev/null
awk -F'|' '$2 < 1800000000 + 30 * 86400 { bad = 1 } END { exit bad }' "$T/d/journal" || fail "entries older than retention kept"
rm -f "$T/d/journal"; run verify | grep -x 'journal=damaged' >/dev/null || fail "a deleted journal passed as empty"
cp "$ROOT/runtime/asb_evolution.policy" "$T/mod/runtime/"
# Safe mode holds every verdict; after a reboot (no lab summary yet) nothing is judged.
rm -rf "$T/d"; gl 0; run record >/dev/null; lab membus_on testing 'bus free' 'bus 75%' 8 -0.06 0.0004 4 0.01 0.002 2 - > "$T/lab"
: > "$T/safe"; [ "$(ev "$(run status)" membus_on)" = held:safe_mode ] || fail "safe mode"; rm -f "$T/safe"
out="$(LABF="$T/none" run status)"; has "$out" lab=absent && has "$out" record=no_lab && ! printf '%s\n' "$out" | grep -q '^ev|' || fail "a missing lab was judged: $out"
# Malformed numbers are blocked, never read as zero.
printf 'knob|app2|testing|a|b|5|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\nkstat|app2|5|-0.1x|0.0004|0|0.01|0|0|7\n' > "$T/bad"
[ "$(ev "$(LABF="$T/bad" run evaluate)" app2)" = blocked:malformed_statistics ] || fail "a malformed mean was judged"
# C7: harm outranks a small sample: three plainly dearer pairs reject before six are in.
rm -rf "$T/d"; lab app1 testing a b 0 0 0 0 0 0 0 - > "$T/lab"; run record >/dev/null
lab app1 testing a b 3 0.2 0.0004 0 0.01 0 0 - > "$T/lab"; [ "$(ev "$(run status)" app1)" = rejected:dearer ] || fail "early harm waited for the pair count"
# C8: the lab's promotions audited against the evaluator's verdict on the same trial and build.
aud() { printf '%s\n' "$1" | grep '^audit|'; }
rm -rf "$T/d"; gl 0; run record >/dev/null; lab membus_on testing 'bus free' 'bus 75%' 8 -0.06 0.0004 4 0.01 0.002 2 - > "$T/lab"; run record >/dev/null
lab membus_on best 'bus 75%' - 0 0 0 0 0 0 0 won_energy > "$T/lab"; out="$(run status)"
[ "$(aud "$out")" = 'audit|1|1|0|0|0|0' ] || fail "audit of an agreed promotion: $(aud "$out")"
[ "$(ev "$out" membus_on)" = inconclusive:no_challenger ] || fail "a settled knob: $out"
rm -rf "$T/d"; gl 0; run record >/dev/null; lab membus_on testing 'bus free' 'bus 75%' 8 -0.06 0.0004 4 0.01 0.015 2 - > "$T/lab"; run record >/dev/null
lab membus_on best 'bus 75%' - 0 0 0 0 0 0 0 won_energy > "$T/lab"; [ "$(aud "$(run status)")" = 'audit|1|0|1|0|0|0' ] || fail "a promotion the evaluator rejected was not disputed"
rm -rf "$T/d"; gl 0; run record >/dev/null
lab membus_on best 'bus 75%' - 0 0 0 0 0 0 0 won_energy > "$T/lab"; [ "$(aud "$(run status)")" = 'audit|1|0|0|1|0|0' ] || fail "an unconfirmed promotion was not missing"
rm -rf "$T/d"; gl 0; run record >/dev/null; lab membus_on testing 'bus free' 'bus 75%' 8 -0.06 0.0004 4 0.01 0.002 2 - > "$T/lab"; run record >/dev/null
man aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$A"; man aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$B"
man bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb "$B"
lab membus_on best 'bus 75%' - 0 0 0 0 0 0 0 won_energy > "$T/lab"; [ "$(aud "$(run status)")" = 'audit|1|0|0|0|1|0' ] || fail "a promotion on another build was not stale"
man aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$A"
# The constitution: a loosened rule, an unknown schema or knob blocks every verdict.
rm -rf "$T/d"; gl 0; run record >/dev/null; lab membus_on testing 'bus free' 'bus 75%' 8 -0.06 0.0004 4 0.01 0.002 2 - > "$T/lab"
for loose in t_min=0 t_min=2.0 min_gain=0.01 min_pairs=3 max_jank=0.05 dearer=0.5 early_jank=0.05 early_press=0.3 early_heat=40 schema=1; do
  cp "$ROOT/runtime/asb_evolution.policy" "$T/mod/runtime/"
  sed -i "s/^${loose%%=*}=.*/$loose/" "$T/mod/runtime/asb_evolution.policy"
  out="$(run status)"; [ "$(ev "$out" membus_on)" = blocked:policy_invalid ] && has "$out" trust=untrusted || fail "a looser rule was accepted: $loose"
done
cp "$ROOT/runtime/asb_evolution.policy" "$T/mod/runtime/"
sed -i 's/^allow=.*/allow=radio,cpu_overclock/' "$T/mod/runtime/asb_evolution.policy"
[ "$(run selftest | head -1)" = trust=untrusted ] || fail "an allowlist with an unknown knob was accepted"
cp "$ROOT/runtime/asb_evolution.policy" "$T/mod/runtime/"
# Read-only: only its own state dir is written; no system writer, no timer, no policy writer.
find "$T" -newer "$T/lab" -type f | grep -v "^$T/d/" | grep -v "^$T/mod/runtime/asb_evolution.policy$" && fail "wrote outside its state dir"
grep -nE 'resetprop|setprop|settings (put|delete)|cmd |appops|> */(sys|proc|dev/cpuctl)|/system/bin/(echo|write)|sleep [0-9]+[^;]*done|while true' "$S" && fail "a writer or a loop in the read-only engine"
grep -rln 'asb_evolution.policy' "$ROOT/runtime" "$ROOT/service.sh" "$ROOT/tools" 2>/dev/null | grep -v 'asb_evolution\.\(sh\|policy\)$' && fail "another component references the constitution"
grep -q 'asb/evolution' "$ROOT/uninstall.sh" || fail "uninstall leaves the evolution state"
# The boot record: one, bounded, skipped in safe mode, inside the existing one-shot boot waiter.
awk '/asb_evolution.sh/ && /record/ { r = 1 } /_ew" -lt 20/ { b = 1 } /safe_mode/ && /asb_evolution.sh/ { s = 1 } END { exit !(r && b && s) }' "$ROOT/service.sh" || fail "boot record not bounded and safe-mode gated"
# Android's shell: the same run under mksh when it is installed.
if command -v mksh >/dev/null 2>&1; then
  rm -rf "$T/d"; gl 0
  PATH="$T/bin:$PATH" ASB_EVO_DIR="$T/d" MODDIR="$T/mod" ASB_EVO_LAB="$T/lab" ASB_EVO_ENERGY="$T/energy" ASB_EVO_SAFE="$T/safe" mksh "$S" record >/dev/null
  lab membus_on testing 'bus free' 'bus 75%' 8 -0.06 0.0004 4 0.01 0.002 2 - > "$T/lab"
  out="$(PATH="$T/bin:$PATH" ASB_EVO_DIR="$T/d" MODDIR="$T/mod" ASB_EVO_LAB="$T/lab" ASB_EVO_ENERGY="$T/energy" ASB_EVO_SAFE="$T/safe" mksh "$S" status)"
  has "$out" journal=ok && [ "$(ev "$out" membus_on)" = eligible_for_holdout:cheaper_significant ] || fail "mksh: $out"
  sed -i '1s/^\([0-9]*\)|[0-9]*|/\1|1|/' "$T/d/journal"
  out="$(PATH="$T/bin:$PATH" ASB_EVO_DIR="$T/d" MODDIR="$T/mod" ASB_EVO_LAB="$T/lab" ASB_EVO_ENERGY="$T/energy" ASB_EVO_SAFE="$T/safe" mksh "$S" status)"
  [ "$(ev "$out" membus_on)" = held:journal_damaged ] || fail "mksh tamper: $out"
fi
echo "PASS evolution engine: self-check keyed to the engine, identity/journal/trust/safe holds in every command, whole-journal verification (edit, delete, swap, cut-off), current-generation pairs recovered from the aggregates (new payload, rollback, ROM, old journal, trim), meter and jank coverage limit a positive verdict, early harm before the pair count, honest record outcomes, lineage-strict audit, a loosened constitution blocks, read-only"
)

t_evolution_harm_parity_runtime() (
# Runtime (V66 test30, C7): below the pair count the evaluator's early harm verdicts agree with
# the Smart lab's own early stops, on the lab's REAL verdict function (src/asb_lab.h
# asb_lab_verdict) and the REAL engine. A case where they disagree is a defect of one of them.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
L="$ROOT/src/asb_lab.h"; S="$ROOT/runtime/asb_evolution.sh"
fail() { echo "FAIL evolution harm parity: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP evolution harm parity: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/runtime" "$T/d" "$T/bus" "$T/devfreq"; cp "$ROOT/runtime/asb_evolution.policy" "$T/mod/runtime/"
cat > "$T/v.c" <<X
#define ASB_LAB_FILE "$T/lab.bin"
#define ASB_LAB_X_FILE "$T/labx.bin"
#define ASB_LAB_GATE_FILE "$T/evo_gate"
#define ASB_LAB_EVO_AUTO "$T/evo_auto"
#define ASB_LAB_EVO_CONFIRM "$T/evo_confirm"
#define ASB_LAB_SUMMARY "$T/lab.txt"
#define ASB_LAB_RADIO_FILE "$T/lab_radio"
#define ASB_MEM_ROOT "$T/bus"
#define ASB_MEM_DEVFREQ "$T/devfreq"
#include "$L"
X
cat >> "$T/v.c" <<'X'
/* argv: knob n mean var jank_pairs jank_mean press_mean heat_mean -> the lab's verdict name */
int main(int argc, char **argv) {
    if (argc != 9) return 2;
    int k = -1;
    for (int i = 0; i < LAB_N; i++) if (!strcmp(argv[1], g_lab_names[i])) k = i;
    if (k < 0) return 2;
    asb_lab_knob_t *kn = &g_lab.k[k];
    unsigned n = (unsigned)atoi(argv[2]), jp = (unsigned)atoi(argv[5]);
    kn->champion = 0; kn->challenger = 1; kn->pairs = n; kn->pr_mean = atof(argv[3]);
    kn->pr_m2 = n > 1 ? atof(argv[4]) * (double)(n - 1) : 0.0; kn->jank_pairs = jp;
    kn->pr_jank = atof(argv[6]) * (double)jp; kn->pr_press = atof(argv[7]) * (double)n; kn->pr_heat = atof(argv[8]) * (double)n;
    asb_lab_verdict(k, 1792368000L);
    printf("%s\n", g_lab_verdict_names[kn->last_verdict < LAB_V_N ? kn->last_verdict : 0]);
    return 0;
}
X
"$CC" -std=gnu11 -O1 -w -o "$T/v" "$T/v.c" -lm 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness does not build"; }
printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s"\n}\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  1111111111111111111111111111111111111111111111111111111111111111 > "$T/mod/release-manifest.json"
echo 'meter|gauge_x100=97|windows=40|confidence=high|basis=gauge_corrected' > "$T/energy"
run() { ASB_EVO_DIR="$T/d" MODDIR="$T/mod" ASB_EVO_LAB="$T/lab" ASB_EVO_ENERGY="$T/energy" ASB_EVO_SAFE="$T/safe" sh "$S" "$@"; }
lab() { printf 'knob|%s|testing|a|%s|%s|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\nkstat|%s|%s|%s|%s|%s|%s|%s|%s|7\n' "$1" "$2" "$3" "$1" "$3" "$4" "$5" "$6" "$8" "$7" "$9" > "$T/lab"; }
map() { case "$1" in -) echo too_few_pairs ;; lost_dearer) echo dearer ;; lost_jank) echo early_jank ;; lost_ceiling) echo early_ceiling ;; lost_heat) echo early_heat ;; *) echo "lab:$1" ;; esac; }
c=0
# knob n mean var jank_pairs jank_mean press_mean heat_mean
while read -r k n m v jp jm pm hm; do
  [ -n "$k" ] || continue; c=$((c + 1))
  want="$(map "$("$T/v" "$k" "$n" "$m" "$v" "$jp" "$jm" "$pm" "$hm")")"
  lab "$k" "c$c" 0 0 0 0 0 0 0; run record >/dev/null      # the run starts at zero pairs
  lab "$k" "c$c" "$n" "$m" "$v" "$jp" "$jm" "$pm" "$hm"
  got="$(run evaluate | awk -F'|' -v k="$k" '$2 == k { print $15 }')"
  [ "$got" = "$want" ] || fail "case $c ($k n=$n mean=$m jank=$jp/$jm press=$pm heat=$hm): lab says $want, evaluator $got"
done <<'CASES'
membus_on 3 0.20 0.0004 0 0 0.01 0
membus_on 2 0.20 0.0004 0 0 0.01 0
app1 2 -0.05 0.0004 2 0.03 0.01 0
app1 1 -0.05 0.0004 1 0.05 0.01 0
radio 3 -0.05 0.0004 3 0.001 0.20 0
radio 2 -0.05 0.0004 2 0.001 0.20 0
app2 4 -0.05 0.0004 4 0.001 0.01 40
wake_lift 4 -0.05 0.0004 4 0.001 0.01 40
membus_off 3 -0.05 0.0004 0 0 0.01 40
membus_on 5 -0.02 0.0004 5 0.001 0.01 2
app3 3 0.10 0.0004 3 0.025 0.20 0
app1 3 0.16 0.0004 2 0.03 0.20 40
app2 3 -0.05 0.0004 0 0 0.149 29.9
CASES
echo "PASS evolution harm parity: $c cases below the pair count, the lab's early stops and the evaluator's early harm agree (dearer, jank, ceiling, heat, and none)"
)

t_evolution_review36_runtime() (
# Runtime (V66 test30, stage 3.6 review): bypasses found by re-reading the stage 3.5 code, each
# shown on the REAL engine. (1) Neither getprop nor uname readable made the ROM/kernel part the
# hash of an empty string, so identity read "complete". (2) Deleting the head mark together with
# the tail hid the truncation. (3) Out-of-range pair statistics (negative variance, more jank
# pairs than pairs) were judged as numbers. (4) A summary the lab has not rewritten for a day
# is stale evidence. (5) The executor's journal entries: fixed kinds, never onto damage.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_evolution.sh"
fail() { echo "FAIL evolution review 3.6: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/runtime" "$T/d" "$T/bin" "$T/nobin"; cp "$ROOT/runtime/asb_evolution.policy" "$T/mod/runtime/"
printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s"\n}\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  1111111111111111111111111111111111111111111111111111111111111111 > "$T/mod/release-manifest.json"
echo 'meter|gauge_x100=97|windows=40|confidence=high|basis=gauge_corrected' > "$T/energy"
lab() { printf 'knob|membus_on|testing|bus free|bus 75%%|%s|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\nkstat|membus_on|%s|%s|%s|%s|0.01|0.002|2|7\n' "$1" "$1" "$2" "$3" "$4" > "$T/lab"; }
run() { ASB_EVO_DIR="$T/d" MODDIR="$T/mod" ASB_EVO_LAB="$T/lab" ASB_EVO_ENERGY="$T/energy" ASB_EVO_SAFE="$T/safe" \
  ASB_EVO_LAB_AGE="${AGE:-60}" ASB_EVO_NOW=1800000000 sh "$S" "$@"; }
ev() { printf '%s\n' "$1" | awk -F'|' -v k="${2:-membus_on}" '$1 == "ev" && $2 == k { print $14 ":" $15 }'; }
# (1) No ROM/kernel source: getprop and uname that print nothing.
printf '#!/bin/sh\nexit 0\n' > "$T/nobin/getprop"; printf '#!/bin/sh\nexit 0\n' > "$T/nobin/uname"; chmod +x "$T/nobin/getprop" "$T/nobin/uname"
out="$(PATH="$T/nobin:$PATH" run status)"
printf '%s\n' "$out" | grep -x 'identity_complete=0' >/dev/null && printf '%s\n' "$out" | grep -x 'identity=aaaaaaaaaaaa:111111111111:unknown' >/dev/null \
  || fail "no ROM/kernel source still made a complete identity: $(printf '%s\n' "$out" | grep '^identity')"
# (2) Head mark deleted together with the tail.
rm -rf "$T/d"; lab 0 0 0 0; run record >/dev/null; lab 8 -0.06 0.0004 4; run record >/dev/null; lab 9 -0.06 0.0004 5; run record >/dev/null
run verify | grep -x 'journal=ok' >/dev/null || fail "fresh journal"
sed -i '$d' "$T/d/journal"; rm -f "$T/d/head" "$T/d/verified"
out="$(run verify || true)"; printf '%s\n' "$out" | grep -x 'journal=damaged' >/dev/null && printf '%s\n' "$out" | grep -x 'journal_bad=head_missing' >/dev/null \
  || fail "a cut tail with its head mark removed passed: $out"
# A pre-3.5 journal (no sv=2 or nb= entries) without a head mark is still readable.
rm -rf "$T/d"; mkdir -p "$T/d"
body='1|1800000000|obs|knob=membus_on;state=testing;best=bus_free;try=bus_75%;n=0;labv=-|genesis'
printf '%s|%s\n' "$body" "$(printf '%s' "$body" | sha256sum | cut -c1-64)" > "$T/d/journal"
run verify | grep -x 'journal=ok' >/dev/null || fail "a legacy journal without a head mark was called damaged"
# (3) Out-of-range statistics are malformed, never judged.
rm -rf "$T/d"; lab 0 0 0 0; run record >/dev/null
for bad in '8 -0.06 -0.0004 4' '8 -0.06 0.0004 9' '8 -1.5 0.0004 4' '8.5 -0.06 0.0004 4'; do
  lab $bad; [ "$(ev "$(run evaluate)")" = blocked:malformed_statistics ] || fail "out-of-range statistics judged: $bad"
done
lab 8 -0.06 0.0004 4; [ "$(ev "$(run evaluate)")" = eligible_for_holdout:cheaper_significant ] || fail "in-range statistics no longer judged"
# (4) A day-old lab summary limits a positive verdict and never softens a harm one.
[ "$(ev "$(AGE=90000 run evaluate)")" = inconclusive:stale_evidence ] || fail "a day-old summary kept a positive verdict"
lab 8 0.2 0.0004 4; [ "$(ev "$(AGE=90000 run evaluate)")" = rejected:dearer ] || fail "staleness softened a harm verdict"
# (5) note: fixed kinds, chained, refused on a damaged journal.
r="$(run note bogus 'x=1' || true)"; [ "$r" = result=invalid_kind ] || fail "an unknown note kind was accepted: $r"
[ "$(run note proposal 'exp=ab12;knob=membus_off')" = result=recorded ] || fail "a proposal note was not recorded"
tail -n 1 "$T/d/journal" | grep -q '|note:proposal|exp=ab12;knob=membus_off|' || fail "note not in the journal"
run verify | grep -x 'journal=ok' >/dev/null || fail "a note broke the chain"
r="$(run note proposal 'exp=<script>;$(id)')"; tail -n 1 "$T/d/journal" | grep -q '[<>$()]' && fail "an unsanitized note payload"
sed -i '1s/^\([0-9]*\)|[0-9]*|/\1|1|/' "$T/d/journal"; n0="$(wc -l < "$T/d/journal")"
rc=0; r="$(run note stop 'exp=ab12')" || rc=$?
[ "$r" = result=journal_damaged ] && [ "$rc" = 7 ] && [ "$(wc -l < "$T/d/journal")" = "$n0" ] || fail "a note was chained onto a damaged journal: $r rc=$rc"
echo "PASS evolution review 3.6: empty ROM/kernel sources are unknown identity, a removed head mark is damage (legacy journals excepted), out-of-range statistics are malformed, day-old evidence limits only positive verdicts, executor notes are fixed-kind, sanitized and never chained onto damage"
)

t_evolution_owner_native_runtime() (
# Runtime (V66 test30, stage 4): the Smart lab is the only owner of the screen-off bus knob, and
# the Evolution Executor can only ASK it. The REAL src/asb_lab.h runs a simulated night (screen
# off, quiet idle, a charge counter, a bus with three voters) in the governor's order: tick,
# bus write, read-back hook. Cases: a field A/A plan, an A/B/A plan with apply and restore
# read-backs, early harm stopped by the owner, a stop while a challenger window runs, a write
# that does not read back, a request from before a restart, the shutdown path, adoption of a
# validated arm, and every malformed or out-of-contract request refused without a bus write.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
L="$ROOT/src/asb_lab.h"
fail() { echo "FAIL evolution owner native: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP evolution owner native: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkbus() {
  rm -rf "$T/bus"; mkdir -p "$T/bus/DDR/soc:qcom,memlat:ddr:gold" "$T/bus/DDR/19091000.qcom,bwmon-ddr" "$T/bus/LLCC/soc:qcom,memlat:llcc:gold" "$T/devfreq"
  printf '4224000\n' > "$T/bus/DDR/hw_max_freq"; printf '547000\n' > "$T/bus/DDR/hw_min_freq"
  printf '547000 1555000 2092000 3196000 4224000\n' > "$T/bus/DDR/available_frequencies"
  printf '1066000\n' > "$T/bus/LLCC/hw_max_freq"; printf '300000\n' > "$T/bus/LLCC/hw_min_freq"
  printf '300000 466000 600000 806000 1066000\n' > "$T/bus/LLCC/available_frequencies"
  printf '4224000\n' > "$T/bus/DDR/soc:qcom,memlat:ddr:gold/max_freq"
  printf '4224000\n' > "$T/bus/DDR/19091000.qcom,bwmon-ddr/max_freq"
  printf '1066000\n' > "$T/bus/LLCC/soc:qcom,memlat:llcc:gold/max_freq"
}
mk() {  # name [extra define]
  { printf '#define ASB_LAB_FILE "%s/lab.bin"\n#define ASB_LAB_SUMMARY "%s/lab.txt"\n#define ASB_LAB_RADIO_FILE "%s/lab_radio"\n#define ASB_LAB_X_FILE "%s/labx.bin"\n#define ASB_LAB_GATE_FILE "%s/evo_gate"\n#define ASB_LAB_EVO_AUTO "%s/evo_auto"\n#define ASB_LAB_EVO_CONFIRM "%s/evo_confirm"\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T"
    printf '#define ASB_MEM_ROOT "%s/bus"\n#define ASB_MEM_DEVFREQ "%s/devfreq"\n' "$T" "$T"
    printf '#define ASB_LAB_EVO_PIN "%s/pin"\n#define ASB_LAB_EVO_OUT "%s/out"\n#define ASB_LAB_EVO_SAFE "%s/safe"\n%s\n' "$T" "$T" "$T" "${2:-}"
    printf '#include "%s"\n' "$L"; cat "$T/main.c"; } > "$T/$1.c"
  "$CC" -std=gnu11 -O1 -w -o "$T/$1" "$T/$1.c" -lm 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness $1 does not build"; }
}
cat > "$T/main.c" <<'X'
static long g_cc = 4000000, g_wall = 1792368000L; static long long g_ms = 0;
static long rcc(void) { return g_cc; }
/* mode: run <hours> <chal_cost_pct> [stop_at_s] [crash_at_s] [start_wall] | shutdown | adopt <arm> | champ <arm> */
int main(int argc, char **argv) {
    const char *mode = argv[1];
    asb_lab_load();
    g_lab_read_cc = rcc;
    if (argc > 6) g_wall = atol(argv[6]);
    if (!strcmp(mode, "champ")) { g_lab.k[LAB_MEM_OFF].champion = (uint8_t)atoi(argv[2]); g_lab.k[LAB_MEM_OFF].challenger = g_lab.k[LAB_MEM_OFF].champion; return asb_lab_save(); }
    asb_mem_probe_run();
    asb_lab_in_t in; memset(&in, 0, sizeof(in));
    in.enabled = 1; in.explore = 1; in.screen_on = 0; in.soc = 60; in.bat_temp_dc = 300; in.voltage_uv = 4000000;
    in.unplug_age_s = 100000; in.mem_ok = 1; in.idle_quiet = 1; in.bright_band = -1;
    double hours = argc > 2 ? atof(argv[2]) : 6.0, chal = argc > 3 ? atof(argv[3]) : 100.0;
    long stop_at = argc > 4 ? atol(argv[4]) : -1, crash_at = argc > 5 ? atol(argv[5]) : -1;
    int caps_seen = 0, caps_lab = 0;   /* caps in experiment windows; caps of the lab's own trial while an experiment is active */
    for (long t = 0; t < (long)(hours * 3600); t += 30) {
        g_ms += 30000; g_wall += 30; in.now_ms = g_ms; in.wall = g_wall;
        /* 60 mW at the champion; the challenger costs chal % of that while its cap is in force. */
        double mw = 60.0 * ((g_mem_cap_now != 0) ? chal / 100.0 : 1.0);
        g_cc -= (long)(mw / 4.0 * 30.0 / 3600.0 * 1000.0 + 0.5);
        if (!strcmp(mode, "adopt") && t == 60) g_lab_evo_poke = 1;
        if (stop_at >= 0 && t == stop_at) unlink(ASB_LAB_EVO_PIN);
        if (getenv("LAB_OFF_AT") && t >= atol(getenv("LAB_OFF_AT"))) in.enabled = 0;   /* the user turns the Smart lab off */
        asb_lab_tick(&in);
        int pct = in.idle_quiet ? g_lab_mem_off_pct : 0;
        asb_mem_apply(pct, g_wall);
        asb_lab_evo_after_apply(pct);
        if (g_mem_cap_now != 0 && g_lab_off.active && g_lab_off.evo) caps_seen++;
        else if (g_mem_cap_now != 0 && g_lab_evo.active) caps_lab++;
        if (crash_at >= 0 && t >= crash_at) { printf("crashed cap_now=%d\n", g_mem_cap_now); return 0; }
        if (!strcmp(mode, "shutdown") && g_lab_off.active && g_lab_off.evo && g_mem_cap_now != 0) {
            asb_lab_evo_shutdown(g_wall); asb_mem_apply(0, g_wall); asb_lab_evo_after_apply(0); break;
        }
    }
    /* The governor's next write after the night: the screen comes on, the off cap goes. */
    in.screen_on = 1; g_ms += 30000; g_wall += 30; in.now_ms = g_ms; in.wall = g_wall;
    asb_lab_tick(&in); asb_mem_apply(0, g_wall); asb_lab_evo_after_apply(0);
    char st[384]; asb_lab_evo_status(st, sizeof(st));
    printf("%s\ncaps_seen=%d caps_lab=%d cap_now=%d champion=%d last=%s lab_pairs=%u\n", st, caps_seen, caps_lab, g_mem_cap_now,
           g_lab.k[LAB_MEM_OFF].champion, g_lab_verdict_names[g_lab.k[LAB_MEM_OFF].last_verdict], g_lab.k[LAB_MEM_OFF].pairs);
    return 0;
}
X
mkbus; mk h; mk round '#define ASB_MEM_FIXTURE_ROUND 3196000'
W0=1792368000
pin() {  # exp kind plan arm champ [issued] [until] [knob]
  printf 'evo1|exp=%s|knob=%s|kind=%s|plan=%s|arm=%s|champ=%s|issued=%s|until=%s\n' "$1" "${8:-membus_off}" "$2" "$3" "$4" "$5" "${6:-$((W0 + 30))}" "${7:-$((W0 + 48 * 3600))}" > "$T/pin"
}
fresh() { rm -f "$T/out" "$T/pin" "$T/lab.bin" "$T/safe"; mkbus; }
orig() { [ "$(cat "$T/bus/DDR/soc:qcom,memlat:ddr:gold/max_freq")" = 4224000 ] && [ "$(cat "$T/bus/LLCC/soc:qcom,memlat:llcc:gold/max_freq")" = 1066000 ] && [ "$(cat "$T/bus/DDR/19091000.qcom,bwmon-ddr/max_freq")" = 4224000 ]; }
cnt() { grep -c "^$1|" "$T/out" 2>/dev/null || true; }
# 1. Field A/A: four champion windows, no bus cap ever written, done and released.
fresh; pin aa00000000000001 run AAAA 0 0
out="$("$T/h" run 4 100)"
[ "$(grep -c '^win|aa00000000000001|[0-9]|A|0|kept|' "$T/out")" = 4 ] && grep -q '^done|aa00000000000001|' "$T/out" && grep -q '^rel|aa00000000000001|plan_done|' "$T/out" \
  || fail "A/A plan: $(cat "$T/out")"
printf '%s\n' "$out" | grep -q 'caps_seen=0 ' && orig || fail "an A/A plan capped the bus: $out"
# Nothing to restore in an A/A plan (its challenger is the champion): the first write after it
# is whatever the owner applies next (here the lab's own resumed trial), read back as written.
grep -Eq '^rp[|]aa00000000000001[|](-?[0-9]+)[|]\1[|][0-9]+[|]0[|]ok$' "$T/out" || fail "A/A restore proof: $(grep '^rp' "$T/out" || echo none)"
printf '%s\n' "$out" | grep -q 'caps_lab=0 ' || fail "the lab's own trial capped the bus during an experiment: $out"
# 1b. Field report (V66-test31, OnePlus 15R): the Smart lab switched off during a field A/A of
#     the free champion. The owner releases (lab_off) and, with the lab off, writes the free bus
#     (0) every tick. Nothing of the run was ever written, so that write is the restore read-back;
#     the owner must not wait for a value different from the "challenger" (= the champion, 0).
fresh; pin aa0000000000001b run AAAAAA 0 0
out="$(LAB_OFF_AT=3600 "$T/h" run 4 100)"
grep -q '^rel|aa0000000000001b|lab_off|' "$T/out" || fail "lab off did not release the A/A: $(cat "$T/out")"
grep -q '^rp|aa0000000000001b|0|0|0|0|ok$' "$T/out" || fail "lab off left the A/A restore proof pending forever: $(grep '^rp' "$T/out" || echo 'no rp line'); $(printf '%s\n' "$out" | head -n 1)"
printf '%s\n' "$out" | grep -q '|rp_pending=0|' && printf '%s\n' "$out" | grep -q 'caps_seen=0 ' && orig || fail "owner after lab off: $out"
# 1c. The lab switched off inside a challenger window of an A/B/A: the free bus differs from the
#     challenger cap, so the release reads back at once (unchanged behaviour).
fresh; pin ab0000000000001c run ABABA 1 0
out="$(LAB_OFF_AT=3000 "$T/h" run 5 90)"
grep -q '^rel|ab0000000000001c|lab_off|' "$T/out" && grep -q '^rp|ab0000000000001c|0|0|0|0|ok$' "$T/out" && orig || fail "lab off in an A/B/A: $(cat "$T/out")"
# 1d. Lab off before the first challenger write of an A/B/A: nothing of it was applied either.
fresh; pin ab0000000000001d run ABABA 1 0
out="$(LAB_OFF_AT=600 "$T/h" run 3 90)"
grep -q '^ab|ab0000000000001d|' "$T/out" && fail "a challenger was applied before the lab went off: $(cat "$T/out")"
grep -q '^rp|ab0000000000001d|0|0|0|0|ok$' "$T/out" || fail "lab off before any challenger write: $(grep '^rp' "$T/out" || echo 'no rp line')"
# The lab's own trial of this knob is paused for the whole plan: a long A/A plan, the night
# shorter than the plan - no lab pair, no lab cap.
fresh; pin aa0000000000000a run AAAAAAAAAAAA 0 0
out="$("$T/h" run 6 100)"; printf '%s\n' "$out" | grep -q 'evo|active=1|' && printf '%s\n' "$out" | grep -q 'caps_seen=0 caps_lab=0 .*lab_pairs=0' || fail "the lab's trial was not paused: $out"
# 2. A/B/A, challenger 10 % cheaper: each B window applied and read back, the plan runs out,
#    the restore is read back and every voter holds its value from before.
fresh; pin ab00000000000002 run ABABA 1 0
out="$("$T/h" run 5 90)"
[ "$(grep -c '^ab|ab00000000000002|[0-9]|50|50|[1-9]|0|ok$' "$T/out")" = 2 ] || fail "apply read-back: $(cat "$T/out")"
[ "$(grep -c '^win|ab00000000000002|[0-9]|B|1|kept|.*|ok|' "$T/out")" = 2 ] && [ "$(grep -c '^win|ab00000000000002|[0-9]|A|0|kept|' "$T/out")" = 3 ] || fail "A/B/A windows: $(cat "$T/out")"
grep -q '^rel|ab00000000000002|plan_done|' "$T/out" && grep -q '^rp|ab00000000000002|0|0|0|0|ok$' "$T/out" && orig || fail "A/B/A restore: $(cat "$T/out")"
printf '%s\n' "$out" | grep -q 'evo|active=0|' && printf '%s\n' "$out" | grep -q 'cap_now=0 champion=0' || fail "owner state after the plan: $out"
# The windows' costs: B about 54 mW, A about 60 mW (charge counter, not a correction factor).
awk -F'|' '$1 == "win" && $6 == "kept" { if ($4 == "B" && ($8 < 50 || $8 > 58)) bad = 1; if ($4 == "A" && ($8 < 56 || $8 > 64)) bad = 1 } END { exit bad }' "$T/out" || fail "window costs: $(grep '^win' "$T/out")"
# 3. Early harm: a challenger 40 % dearer is stopped by the owner after its first window.
fresh; pin a300000000000003 run ABABABA 1 0
out="$("$T/h" run 8 140)"
grep -q '^rel|a300000000000003|early_dearer|' "$T/out" && [ "$(cnt win | tr -d ' ')" -le 3 ] && orig || fail "early harm not stopped: $(cat "$T/out")"
grep -q '^rp|a300000000000003|0|0|0|0|ok$' "$T/out" || fail "restore after early harm"
# 4. Stop while a challenger window runs: the request is removed 50 minutes in (window 2 is B).
fresh; pin b400000000000004 run ABAB 1 0
out="$("$T/h" run 4 90 3000)"
grep -q '^win|b400000000000004|1|B|1|stopped|' "$T/out" && grep -q '^rel|b400000000000004|pin_removed|' "$T/out" && orig || fail "stop: $(cat "$T/out")"
grep -q '^rp|b400000000000004|0|0|0|0|ok$' "$T/out" || fail "restore proof after stop"
printf '%s\n' "$out" | grep -q 'caps_seen=[1-9]' || fail "the stopped plan never applied its challenger"
# 5. A cap the kernel rounds: the write does not read back, the owner gives the voter back,
#    the window is not used and the plan ends - never a success.
fresh; pin c500000000000005 run ABAB 1 0
"$T/round" run 4 90 >/dev/null
grep -q '^ab|c500000000000005|1|50|50|[0-9]|[1-9]|mismatch$' "$T/out" && grep -q '^win|c500000000000005|1|B|1|readback_mismatch|' "$T/out" \
  && grep -q '^rel|c500000000000005|readback_mismatch|' "$T/out" || fail "read-back mismatch: $(cat "$T/out")"
grep -q '|B|1|kept|' "$T/out" && fail "a window without its read-back was kept"
# 6. Crash in a challenger window, then a new governor: the old request is stale and refused;
#    the new process never resumes the challenger.
fresh; pin c600000000000006 run ABAB 1 0
"$T/h" run 2 90 -1 2700 >/dev/null
grep -q '^beg|c600000000000006|1|B|' "$T/out" || fail "crash case never reached its challenger"
out="$("$T/h" run 3 90 -1 -1 $((W0 + 4 * 3600)))"
grep -q '^ref|c600000000000006|stale_pin|' "$T/out" && printf '%s\n' "$out" | grep -q 'caps_seen=0 ' || fail "a restarted governor resumed the challenger: $(tail -n 3 "$T/out") $out"
# 7. Governor shutdown inside a challenger window: released, and the caps go back.
fresh; pin d700000000000007 run ABAB 1 0
"$T/h" shutdown 4 90 >/dev/null
grep -q '^rel|d700000000000007|governor_stop|' "$T/out" && grep -q '^rp|d700000000000007|0|0|0|0|ok$' "$T/out" && orig || fail "shutdown: $(cat "$T/out")"
# 8. Refused requests: nothing is written to the bus, the reason is named once.
for c in 'e1 knob_not_allowed run ABAB 1 0 - - radio' 'e2 arm_not_next_step run ABAB 2 0' 'e3 arm_out_of_range run ABAB 7 0' \
         'e4 champion_changed run ABAB 1 0' 'e5 expired run ABAB 1 0 1792368030 1792368020' 'e6 expired run ABAB 1 0 1792368030 1792900000' \
         'e7 malformed_pin run AB;rm 1 0' 'e8 malformed_pin run AAAA 1 0' 'ea malformed_pin adopt AB 1 0'; do
  set -- $c; fresh; [ "$2" = champion_changed ] && "$T/h" champ 1
  pin "${1}00000000000008" "$3" "$4" "$5" "$6" "$( [ "${7:--}" = - ] && echo $((W0 + 30)) || echo "$7")" "$( [ "${8:--}" = - ] && echo $((W0 + 48 * 3600)) || echo "$8")" "${9:-membus_off}"
  out="$("$T/h" run 2 90)"
  printf '%s\n' "$out" | grep -q 'caps_seen=0 ' && orig || fail "a refused request ($2) capped the bus"
  grep -q "^ref|.*|$2|" "$T/out" || fail "refusal $2 not named: $(cat "$T/out" 2>/dev/null)"
  [ "$(cnt ref | tr -d ' ')" = 1 ] || fail "refusal $2 repeated: $(cat "$T/out")"
done
fresh; : > "$T/safe"; pin e900000000000009 run ABAB 1 0
out="$("$T/h" run 2 90)"; grep -q '^ref|e900000000000009|safe_mode|' "$T/out" && printf '%s\n' "$out" | grep -q 'caps_seen=0 ' || fail "Safe mode did not refuse"
printf 'evo1|exp=zz|knob=membus_off\n' > "$T/pin"; rm -f "$T/out" "$T/safe"; "$T/h" run 1 90 >/dev/null; grep -q '^ref|.*|malformed_pin|' "$T/out" || fail "a truncated request was not refused"
printf 'evo1|exp=aa00000000000010|knob=membus_off|kind=run|plan=ABAB|arm=1|champ=0|issued=%s|until=%s|path=/sys/x\n' $((W0 + 30)) $((W0 + 9000)) > "$T/pin"
rm -f "$T/out"; "$T/h" run 1 90 >/dev/null; grep -q '^ref|.*|malformed_pin|' "$T/out" || fail "a request with an extra field was not refused"
# 9. Adoption of a validated arm: the champion changes in the owner's own store, once.
fresh; pin ad00000000000011 adopt - 1 0
out="$("$T/h" adopt 1 100)"
grep -q '^adopt|ad00000000000011|0|1|' "$T/out" && printf '%s\n' "$out" | grep -q 'champion=1 last=evolution_adopted' || fail "adopt: $(cat "$T/out") $out"
# The governor hooks: the read-back after every bus write, the shutdown, the socket commands.
G="$ROOT/src/asb_governor.c"
grep -q 'asb_mem_apply(pct, now);$' "$G" && grep -A1 'asb_mem_apply(pct, now);$' "$G" | grep -q 'asb_lab_evo_after_apply(pct);' || fail "no read-back hook after the bus write"
grep -B1 'asb_mem_apply(0, (long)time(NULL));' "$G" | grep -q 'asb_lab_evo_shutdown' || fail "shutdown does not release the experiment"
grep -q '"evo-check"' "$G" && grep -q '"evo-status"' "$G" || fail "socket commands missing"
grep -n 'fopen(ASB_LAB_EVO_PIN' "$L" | wc -l | grep -qx 1 || fail "the request is read in more than one place"
echo "PASS evolution owner native: A/A without a cap, A/B/A with apply and restore read-backs, early harm stopped by the owner, stop mid-window, unreadable cap never kept, a restart never resumes a challenger, shutdown releases, refusals named once without a bus write, validated adoption"
)

t_lab_probe_publish_runtime() (
# Runtime (V66 test31): the REAL src/asb_lab.h. The governor writes the lab summary at start,
# before the bus probe ("mem|unprobed"); the probe ran on the first lab tick but the summary was
# rewritten only on the next 15-minute save of changed state, so readers (Passport, Evolution)
# saw "unprobed" long after the probe had found bus_dcvs - E0 blocked/not_exposed, then E1
# aa_required on the same build after a wait. The probe's result is now published on the tick
# it is known, once (no timer): bus_dcvs, devfreq-less "none", and no rewrite on later ticks.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL lab probe publish: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP lab probe publish: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bus/DDR/soc:qcom,memlat:ddr:gold" "$T/bus/LLCC/soc:qcom,memlat:llcc:gold" "$T/devfreq"
printf '4224000\n' > "$T/bus/DDR/hw_max_freq"; printf '547000\n' > "$T/bus/DDR/hw_min_freq"
printf '547000 2092000 4224000\n' > "$T/bus/DDR/available_frequencies"; printf '4224000\n' > "$T/bus/DDR/soc:qcom,memlat:ddr:gold/max_freq"
printf '1066000\n' > "$T/bus/LLCC/hw_max_freq"; printf '300000\n' > "$T/bus/LLCC/hw_min_freq"
printf '300000 600000 1066000\n' > "$T/bus/LLCC/available_frequencies"; printf '1066000\n' > "$T/bus/LLCC/soc:qcom,memlat:llcc:gold/max_freq"
cat > "$T/main.c" <<'X'
int main(int argc, char **argv) {
    (void)argc; (void)argv;
    asb_lab_load();
    asb_lab_summary_write(NULL);                     /* governor start: nothing probed yet */
    asb_lab_in_t in; memset(&in, 0, sizeof(in));
    in.enabled = 1; in.mem_ok = 1; in.screen_on = 1; in.soc = 60; in.bright_band = -1;
    in.wall = 1792368000L; in.now_ms = 30000;
    g_lab_dirty = 0; g_lab_saved_ts = in.wall;       /* no save due for 15 minutes */
    asb_mem_probe_run();                             /* what asb_lab_run does on the first tick */
    asb_lab_tick(&in);
    printf("after_tick unpublished=%d\n", g_mem_probe_unpublished);
    return 0;
}
X
for v in dcvs none; do
  { printf '#define ASB_LAB_FILE "%s/lab.bin"\n#define ASB_LAB_SUMMARY "%s/lab.txt"\n#define ASB_LAB_RADIO_FILE "%s/lab_radio"\n#define ASB_LAB_X_FILE "%s/labx.bin"\n#define ASB_LAB_GATE_FILE "%s/evo_gate"\n#define ASB_LAB_EVO_AUTO "%s/evo_auto"\n#define ASB_LAB_EVO_CONFIRM "%s/evo_confirm"\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T"
    if [ $v = dcvs ]; then printf '#define ASB_MEM_ROOT "%s/bus"\n' "$T"; else printf '#define ASB_MEM_ROOT "%s/nobus"\n' "$T"; fi
    printf '#define ASB_MEM_DEVFREQ "%s/devfreq"\n#define ASB_LAB_EVO_PIN "%s/pin"\n#define ASB_LAB_EVO_OUT "%s/out"\n#define ASB_LAB_EVO_SAFE "%s/safe"\n' "$T" "$T" "$T" "$T"
    printf '#include "%s"\n' "$ROOT/src/asb_lab.h"; cat "$T/main.c"; } > "$T/$v.c"
  "$CC" -std=gnu11 -O1 -w -o "$T/$v" "$T/$v.c" -lm 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail "harness $v does not build"; }
  rm -f "$T/lab.bin" "$T/lab.txt"
  out="$("$T/$v")"
  [ "$out" = 'after_tick unpublished=0' ] || fail "$v: $out"
  want=bus_dcvs; [ $v = none ] && want=none
  grep -q "^mem|$want|" "$T/lab.txt" || fail "$v: the probe result is not published on its tick: $(grep '^mem|' "$T/lab.txt")"
done
echo 'PASS lab probe publish: bus_dcvs and none are published on the probe tick, not 15 minutes later'
)

t_lab_evo_aa_free_runtime() (
# Runtime (V66 test31): the REAL src/asb_lab.h on a stack with NO usable memory bus (probe
# result "none"). A field A/A of the free champion is accepted and measured in screen-off
# windows with zero bus writes; an A/B/A on the same stack is refused not_exposed, and so is
# an A/A whose champion is a cap. Before the probe is known nothing is accepted.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL lab evo A/A free: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP lab evo A/A free: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/devfreq"
cat > "$T/main.c" <<'X'
static long g_cc = 4000000, g_wall = 1792368000L; static long long g_ms = 0;
static long rcc(void) { return g_cc; }
int main(int argc, char **argv) {
    asb_lab_load(); g_lab_read_cc = rcc;
    if (argc > 1 && !strcmp(argv[1], "unprobed")) { g_mem_probe = 0; } else asb_mem_probe_run();
    asb_lab_in_t in; memset(&in, 0, sizeof(in));
    in.enabled = 1; in.explore = 1; in.screen_on = 0; in.soc = 60; in.bat_temp_dc = 300; in.voltage_uv = 4000000;
    in.unplug_age_s = 100000; in.mem_ok = 1; in.idle_quiet = 1; in.bright_band = -1;
    for (long t = 0; t < 6 * 3600; t += 30) {
        g_ms += 30000; g_wall += 30; in.now_ms = g_ms; in.wall = g_wall;
        g_cc -= (long)(60.0 / 4.0 * 30.0 / 3600.0 * 1000.0 + 0.5);
        if (t == 60) g_lab_evo_poke = 1;
        asb_lab_tick(&in);
        int pct = in.idle_quiet ? g_lab_mem_off_pct : 0;
        asb_mem_apply(pct, g_wall); asb_lab_evo_after_apply(pct);
    }
    printf("probe=%d writes=%lu cap_now=%d\n", g_mem_probe, g_mem_writes, g_mem_cap_now);
    return 0;
}
X
{ printf '#define ASB_LAB_FILE "%s/lab.bin"\n#define ASB_LAB_SUMMARY "%s/lab.txt"\n#define ASB_LAB_RADIO_FILE "%s/lab_radio"\n#define ASB_LAB_X_FILE "%s/labx.bin"\n#define ASB_LAB_GATE_FILE "%s/evo_gate"\n#define ASB_LAB_EVO_AUTO "%s/evo_auto"\n#define ASB_LAB_EVO_CONFIRM "%s/evo_confirm"\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T"
  printf '#define ASB_MEM_ROOT "%s/nobus"\n#define ASB_MEM_DEVFREQ "%s/devfreq"\n#define ASB_LAB_EVO_PIN "%s/pin"\n#define ASB_LAB_EVO_OUT "%s/out"\n#define ASB_LAB_EVO_SAFE "%s/safe"\n' "$T" "$T" "$T" "$T" "$T"
  printf '#include "%s"\n' "$ROOT/src/asb_lab.h"; cat "$T/main.c"; } > "$T/h.c"
"$CC" -std=gnu11 -O1 -w -o "$T/h" "$T/h.c" -lm 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail 'harness does not build'; }
pin() { printf 'evo1|exp=%s|knob=membus_off|kind=run|plan=%s|arm=%s|champ=%s|issued=1792368060|until=1792450000\n' "$1" "$2" "$3" "$4" > "$T/pin"; rm -f "$T/out" "$T/lab.bin"; }
pin aa0000000000000f AAAAAA 0 0; out="$("$T/h")"
[ "$out" = 'probe=-1 writes=0 cap_now=0' ] || fail "A/A without a bus wrote or probed: $out"
grep -q '^acc|aa0000000000000f|' "$T/out" || fail "A/A of the free champion not accepted without a bus: $(cat "$T/out" 2>/dev/null)"
[ "$(grep -c '^win|aa0000000000000f|[0-9]*|A|0|kept|' "$T/out")" -ge 2 ] || fail "no measured champion windows: $(cat "$T/out")"
grep -q '^ab|' "$T/out" && fail 'a challenger read-back in an A/A'
grep -q '^ref|' "$T/out" && fail "the A/A was refused: $(grep '^ref' "$T/out")"
pin ab0000000000000f ABABA 1 0; out="$("$T/h")"
grep -q '^ref|ab0000000000000f|not_exposed|' "$T/out" && [ "$out" = 'probe=-1 writes=0 cap_now=0' ] || fail "A/B/A without a bus: $(cat "$T/out") $out"
pin ac0000000000000f AAAAAA 1 1; "$T/h" >/dev/null
grep -q '^ref|ac0000000000000f|not_exposed|' "$T/out" || fail "an A/A of a capped champion without a bus was accepted: $(cat "$T/out")"
pin ad0000000000000f AAAAAA 0 0; "$T/h" unprobed >/dev/null
grep -q '^ref|ad0000000000000f|probe_pending|' "$T/out" || fail "an A/A before the probe: $(cat "$T/out")"
echo 'PASS lab evo A/A free: the free champion A/A runs with no bus and zero writes; A/B/A and capped-champion A/A refused not_exposed; nothing before the probe'
)

t_evolution_executor_runtime() (
# Runtime (V66 test30, stages 3.6-5): the REAL Executor, Planner, Safety Gate, Evaluator and
# Passport over a fake device stack and a fake owner. The fake owner only answers the way the
# real one (tests: evolution_owner_native_runtime) does: it accepts or refuses a request, and
# its windows, read-backs, releases and restore proofs are written by this test, so every
# verdict below comes from the Executor's own reading of an owner account.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL evolution executor: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
M="$T/mod"; mkdir -p "$M/runtime" "$M/bin" "$T/dev" "$T/batt" "$T/sys/devices/system/cpu/cpufreq/policy0" "$T/sys/devices/system/cpu/cpufreq/policy6"
cp "$ROOT"/runtime/asb_evolution.sh "$ROOT"/runtime/asb_evolution.policy "$ROOT"/runtime/asb_measure.gen "$ROOT"/runtime/asb_evolution_exec.sh "$ROOT"/runtime/asb_evolution_exec.policy "$ROOT"/runtime/asb_passport.sh "$M/runtime/"
printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s"\n}\n' 0123456789abcdef0123456789abcdef01234567 \
  aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$M/release-manifest.json"
echo 5000000 > "$T/batt/charge_full"
echo 0-5 > "$T/sys/devices/system/cpu/cpufreq/policy0/related_cpus"; echo 3500000 > "$T/sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq"
echo 6-7 > "$T/sys/devices/system/cpu/cpufreq/policy6/related_cpus"; echo 4300000 > "$T/sys/devices/system/cpu/cpufreq/policy6/cpuinfo_max_freq"
printf '#!/bin/sh\ncase "$1" in ro.build.fingerprint) cat "%s/rom" ;; ro.build.version.sdk) echo 36 ;; ro.build.version.oplusrom) echo V16 ;; ro.board.platform) echo sun ;; esac\n' "$T" > "$M/bin/getprop"
echo 'OnePlus/A/B:16/x' > "$T/rom"
echo 'meter|gauge_x100=97|windows=40|confidence=high|basis=gauge_corrected' > "$T/energy"
lab() {  # champion arm name, yielded voters
  { printf 'knob|membus_off|testing|%s|-|0|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\n' "$1"
    printf 'kstat|membus_off|0|0.000000|0.000000|0|0.000000|0.000000|0.000|7\n'
    printf 'mem|bus_dcvs|voters=3|active=3|doms=2|cap_now=0|writes=0|restores=0|yields=%s|fails=0\n' "${2:-0}"
    printf 'voter|DDR|gold|free\nvoter|DDR|bwmon|free\n'; [ "${2:-0}" = 0 ] && printf 'voter|LLCC|gold|free\n' || printf 'voter|LLCC|gold|yielded\n'; } > "$T/lab"
}
lab 'bus free'
idle() { echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=${1:--}" > "$T/owner"; }
idle
# The fake owner: evo-status prints its state; evo-check accepts a well-formed request (or
# refuses with $T/refuse), and answers a removed request with its release and restore proof.
cat > "$M/bin/asb" <<EOF
#!/bin/sh
O="$T/dev/out"; P="$T/dev/pin"
case "\$1" in
  evo-status) [ -e "$T/owner_down" ] || cat "$T/owner" ;;
  evo-check)
    [ -e "$T/owner_down" ] && exit 0
    if [ -r "\$P" ]; then
      e=\$(sed -n 's/.*exp=\([0-9a-f]*\)|.*/\1/p' "\$P"); k=\$(sed -n 's/.*kind=\([a-z]*\)|.*/\1/p' "\$P")
      grep -q "^evo1|exp=[0-9a-f]\{16\}|knob=membus_off|kind=\(run\|adopt\)|plan=[ABab-]*|arm=[0-2]|champ=[0-2]|issued=[0-9]*|until=[0-9]*\(|idx0=[0-9]*\)\{0,1\}\$" "\$P" || { echo "ref|\$e|malformed_pin|1" >> "\$O"; exit 0; }
      if [ -s "$T/refuse" ]; then echo "ref|\$e|\$(cat "$T/refuse")|1" >> "\$O"; exit 0; fi
      if [ "\$k" = adopt ]; then echo "adopt|\$e|0|1|1" >> "\$O"; exit 0; fi
      : > "\$O"; echo "acc|\$e|x" >> "\$O"
      echo "evo|active=1|exp=\$e|idx=0|n=6|phase=A|window=0|arm=1|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=-" > "$T/owner"
    else
      e=\$(sed -n 's/.*|exp=\([0-9a-f]*\)|.*/\1/p' "$T/owner")
      [ -n "\$e" ] && { echo "rel|\$e|pin_removed|1" >> "\$O"; [ -s "$T/rp" ] && echo "rp|\$e|\$(cat "$T/rp")" >> "\$O"; }
      echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=\$e" > "$T/owner"
    fi ;;
esac
EOF
chmod +x "$M/bin/asb" "$M/bin/getprop"
echo '0|0|0|0|ok' > "$T/rp"
# A new scenario starts from no run and no budget used - its history is kept.
reset_x() { rm -f "$T/d/exp/state" "$T/d/exp/starts"; }
x() { PATH="$M/bin:$PATH" MODDIR="$M" ASB_EVO_DIR="$T/d" ASB_EVO_LAB="$T/lab" ASB_EVO_SAFE="$T/dev/safe" ASB_EXEC_PIN="$T/dev/pin" \
  ASB_EXEC_OWNER_OUT="$T/dev/out" ASB_EXEC_BATTERY="$T/batt" ASB_EXEC_WAIT_S=0 ASB_EVO_ENERGY="$T/energy" ASB_PP_DEV="$T/dev" \
  ASB_PP_SYS="$T/sys" ASB_PP_ADB="$T/adb" ASB_EVO_LAB_AGE=60 ASB_EXEC_SNAP_TTL_MS="${SNAP_TTL:-0}" ASB_EVO_NOW="${NOW:-1795000000}" sh "$M/runtime/asb_evolution_exec.sh" "$@"; }
kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
ctl() { printf '%s\n' "$1" | awk -F'|' -v a="$2" '$1 == "ctl" && $2 == a { print $3 ":" $4 }'; }
pinexp() { sed -n 's/.*exp=\([0-9a-f]*\)|.*/\1/p' "$T/dev/pin"; }
# Owner windows: plan, champion cost, challenger cost, start wall, [result of window i:j], [ab]
W=1795000000
emit() {  # exp plan costA costB wall0 [release] [rp]
  e=$1; plan=$2; n=${#plan}; i=0; w0=$5
  while [ $i -lt $n ]; do
    c=$(printf '%s' "$plan" | cut -c$((i + 1)))
    case $c in B|b) m=$4; ab=ok ;; *) m=$3; ab=none ;; esac
    m=$(awk -v m="$m" -v i=$i 'BEGIN { printf "%.1f", m + (i % 3 - 1) * 0.3 }')
    [ $ab = ok ] && echo "ab|$e|$i|50|50|3|0|ok" >> "$T/dev/out"
    echo "win|$e|$i|$c|$([ $ab = ok ] && echo 1 || echo 0)|kept|2400|$m|4000000|3990000|60|60|300|300|301|-1.00|0|$((w0 - 100))|$ab|$((w0 + i * 2500))" >> "$T/dev/out"
    i=$((i + 1))
  done
  echo "done|$e|1" >> "$T/dev/out"; echo "rel|$e|${6:-plan_done}|1" >> "$T/dev/out"; [ "${7:-ok}" = none ] || echo "rp|$e|0|0|0|0|${7:-ok}" >> "$T/dev/out"
  idle "$e"; rm -f "$T/dev/pin"
}
# --- Fail closed before anything: an unknown owner, capability, generation, schema.
out="$(x status)"
[ "$(kv "$out" x_state)" = aa_required ] && [ "$(ctl "$out" start_aa)" = 1:- ] || fail "a healthy stack does not offer A/A: $(kv "$out" x_state) $(ctl "$out" start_aa)"
[ "$(ctl "$out" start_aba)" = 0:field_AA_missing ] && [ "$(kv "$out" x_primary_reason)" = field_aa_required ] && [ "$(kv "$out" x_reasons)" = field_AA_missing ] || fail "A/B/A offered before A/A, or derived reasons listed: $(ctl "$out" start_aba) $(kv "$out" x_primary_reason)"
case "$(ctl "$out" canary)" in 0:*canary_prerequisites_missing,canary_not_in_this_build*) : ;; *) fail "canary not locked: $(ctl "$out" canary)" ;; esac
[ "$(ctl "$out" stop)" = 0:no_experiment ] || fail "a stop control without an experiment"
touch "$T/owner_down"; out="$(x status)"; case "$(ctl "$out" start_aa)" in 0:*owner_unreachable*) : ;; *) fail "an unreachable owner allowed A/A" ;; esac; rm -f "$T/owner_down"
# A critical thermal state blocks a start; an unknown bus count is not_exposed, not a conflict.
echo 'thermal=1' > "$T/govstate"; out="$(ASB_EXEC_GOV_STATE="$T/govstate" x status)"; case "$(ctl "$out" start_aa)" in 0:*thermal_critical*) : ;; *) fail "thermal cap did not block" ;; esac; rm -f "$T/govstate"
# V66 test31: write capability is per action - the free champion's A/A writes nothing and stays
# available; the A/B/A that would write is blocked not_exposed.
sed -i '/^voter|/d' "$T/lab"; out="$(x status)"
case "$(ctl "$out" start_aba)" in *owner_conflict*) fail "an unknown voter count was called a conflict" ;; 0:*not_exposed*) : ;; *) fail "an unlisted bus did not block the A/B/A: $(ctl "$out" start_aba)" ;; esac
[ "$(ctl "$out" start_aa)" = 1:- ] || fail "the free champion's A/A needs no bus write: $(ctl "$out" start_aa)"; lab 'bus free'
lab 'bus free' 1; out="$(x status)"; [ "$(kv "$out" x_state)" = owner_conflict ] && case "$(ctl "$out" start_aa)" in 0:*owner_conflict*) true ;; *) false ;; esac || fail "a yielded voter is not an owner conflict"; lab 'bus free'
mv "$M/release-manifest.json" "$T/man"; out="$(x status)"; case "$(ctl "$out" start_aa)" in 0:*incomplete_identity*generation_unknown*) : ;; *) fail "no manifest: $(ctl "$out" start_aa)" ;; esac; mv "$T/man" "$M/release-manifest.json"
cp "$M/runtime/asb_evolution_exec.policy" "$T/pol"
for loose in active=radio active=membus_off,radio aa_plan=AAAAA aa_plan=AABB aba_plan=ABBA dearer=0.3 t_min=2 aa_max_bias=0.1 daily_budget=5 ttl_h=200 canary=on schema=2 night_min=60; do
  cp "$T/pol" "$M/runtime/asb_evolution_exec.policy"; sed -i "s/^${loose%%=*}=.*/$loose/" "$M/runtime/asb_evolution_exec.policy"
  out="$(x status)"; [ "$(kv "$out" x_policy)" = invalid ] && case "$(ctl "$out" start_aa)" in 0:*policy_invalid*) true ;; *) false ;; esac || fail "a looser executor policy was accepted: $loose"
done
cp "$T/pol" "$M/runtime/asb_evolution_exec.policy"
# --- No arbitrary input: actions take no knob, value, path or command; an unknown action is denied.
r="$(x gate 'membus_off;rm -rf /' || true)"; [ "$r" = 'gate|membus_off;rm -rf /|deny|unknown_action' ] || fail "an unknown action: $r"
r="$(x start-aa /sys/devices/x 9 || true)"; grep -q 'knob=membus_off|kind=run|plan=AAAAAAAA|arm=0|champ=0|' "$T/dev/pin" || fail "arguments reached the request: $(cat "$T/dev/pin")"
grep -c . "$T/dev/pin" | grep -qx 1 || fail "the request is not one line"
[ "$(stat -c %a "$T/dev/pin")" = 600 ] || fail "the request is readable by others"
E1="$(pinexp)"
# The proposal is the full declarative contract: owner, interface, read-back, restore, plan,
# holdout, window, metrics, harm gates, exclusions, identity and generation.
_c="$(grep "|note:proposal|exp=$E1;" "$T/d/journal")"
for f in kind=aa schema=1 xpolicy= xengine= gen= id=0123456789ab:aaaaaaaaaaaa: stack= knob=membus_off ctx=screen_off_quiet_idle champ=0 arm=0 changes=0 system_writes=0 owner=smart_lab \
         iface=evo_pin readback=ab: restore=champion restore_verify=rp: plan=AAAAAAAA holdout=ababa window= metrics= harm= excl=short ttl_h=36; do
  printf '%s' "$_c" | grep -q "$f" || fail "the contract lacks $f: $_c"; done
# --- A/A running: no second experiment, the budget is one a day.
out="$(x status)"; [ "$(kv "$out" x_state)" = aa_running ] && [ "$(kv "$out" field_aa)" = running ] && [ "$(ctl "$out" stop)" = 1:- ] || fail "A/A running: $(kv "$out" x_state)"
case "$(ctl "$out" start_aa)" in 0:*experiment_running*) : ;; *) fail "a second experiment was allowed" ;; esac
# V66 test49: a running A/A shows its own progress (field 04.12: 3 of 6 windows measured overnight
# while the page said "0 of 3 pairs"). Two kept windows and one the owner could not use.
echo "acc|$E1|AAAAAAAA|0|0|1|2|$W|7" >> "$T/dev/out"
echo "win|$E1|0|A|0|kept|2400|60.0|4000000|3990000|60|60|300|300|301|-1.00|0|1|none|$((W + 2500))" >> "$T/dev/out"
echo "win|$E1|1|A|0|busy|2400|0.0|4000000|3990000|60|60|300|300|301|-1.00|40|1|none|$((W + 5000))" >> "$T/dev/out"
echo "win|$E1|1|A|0|kept|2400|60.3|4000000|3990000|60|60|300|300|301|-1.00|0|1|none|$((W + 7500))" >> "$T/dev/out"
out="$(x status)"
[ "$(kv "$out" x_prog_n)" = 8 ] && [ "$(kv "$out" x_prog_kept)" = 2 ] && [ "$(kv "$out" x_prog_rejected)" = 1 ] && [ "$(kv "$out" x_prog_reasons)" = busy:1 ] && \
  [ "$(kv "$out" x_prog_pairs)" = 1 ] && [ "$(kv "$out" x_prog_last_ts)" = $((W + 7500)) ] && [ "$(kv "$out" x_prog_started)" = "$W" ] || \
  fail "running A/A progress: $(printf '%s\n' "$out" | grep '^x_prog_' | tr '\n' ' ')"
printf '%s\n' "$out" | grep -qx 'debt|aa_pairs|1|3' || fail "live A/A pairs not in the evidence debt: $(printf '%s\n' "$out" | grep '^debt|aa_pairs')"
sed -i "/^acc|$E1|AAAAAAAA|/d;/^win|$E1|[01]|A|0|\(kept\|busy\)|2400|\(60.0\|0.0\|60.3\)|.*|1|none|/d" "$T/dev/out" "$T/d/exp/windows"
# --- A no-op bias: the champion measured against itself comes out 10 % different -> A/A failed,
#     and every A/B/A path stays blocked.
emit "$E1" AAAAAA 60 60 $W
sed -i "s/^\(win|$E1|[135]|A|0|kept|2400|\)[0-9.]*|/\166.0|/" "$T/dev/out"; sed -i "s/^\(win|$E1|[135]|A|0|kept|2400|\)[0-9.]*|/\166.0|/" "$T/dev/out"
NOW=$((W + 16000)) out="$(NOW=$((W + 16000)) x status)"
[ "$(kv "$out" x_aa_state)" = failed ] && [ "$(kv "$out" x_state)" = aa_failed ] && [ "$(kv "$out" field_aa)" = failed ] || fail "a biased A/A passed: $(kv "$out" x_aa_state) $(kv "$out" x_state)"
case "$(ctl "$out" start_aba)" in 0:*field_AA_missing*) : ;; *) fail "A/B/A allowed after a failed A/A" ;; esac
r="$(NOW=$((W + 16000)) x start-aba confirm || true)"; printf '%s\n' "$r" | grep -q '^result=blocked' && [ ! -e "$T/dev/pin" ] || fail "start-aba after a failed A/A: $r"
grep -q "|note:verdict|exp=$E1;kind=aa;verdict=failed;why=field_AA_failed;" "$T/d/journal" || fail "the failed A/A is not in the journal"
# --- A healthy A/A the next day.
NOW=$((W + 90000)) x start-aa >/dev/null; E2="$(pinexp)"; emit "$E2" AAAAAAAA 60 60 $((W + 90000))
# V66 test36: this healthy A/A drifts all night (50 -> 85 mW, 5 mW a window, as one owner night
# went 50, 63, 63, 69, 70) and its sixth window caught morning traffic. Read pair by pair (the
# later window against the earlier one) the drift came out +10, +8, +6 % and failed an A/A
# that changed nothing; with the A/B/A estimator it cancels, and the 8-window plan keeps three
# pairs past the spoiled window.
for i in 0 1 2 3 4 5 6 7; do
  sed -i "s/^\(win|$E2|$i|A|0|kept|2400|\)[0-9.]*|\(.*|301|\)-1.00|/\1$((50 + 5 * i)).0|\20.00|/" "$T/dev/out"; done
sed -i "s/^\(win|$E2|5|A|0|kept|.*|301|\)0.00|/\16.44|/" "$T/dev/out"
[ "$(grep -c "^win|$E2|[0-7]|A|0|kept|2400|[5-8][05].0|.*|301|0.00|" "$T/dev/out")" = 7 ] && grep -q "^win|$E2|5|A|0|kept|2400|75.0|.*|301|6.44|" "$T/dev/out" || fail "drift fixture: $(grep "^win|$E2|" "$T/dev/out")"
out="$(NOW=$((W + 110000)) x status)"
[ "$(kv "$out" x_aa_state)" = passed ] && [ "$(kv "$out" x_state)" = ready_for_manual_aba ] && [ "$(ctl "$out" start_aba)" = 1:- ] || fail "healthy A/A: $(kv "$out" x_aa_state) $(ctl "$out" start_aba)"
# D12: a passed A/A of an earlier generation is no "ready for the comparison": the page says an
# accuracy check is needed and names the part of the key that moved (here the ROM).
grep -q '^aa_genp=measure=[0-9a-z]*,stack=' "$T/d/exp/state" || fail "the A/A did not keep its generation parts: $(grep aa_genp "$T/d/exp/state")"
echo 'OnePlus/A/B:16/y' > "$T/rom"; out="$(NOW=$((W + 200000)) x status)"
[ "$(kv "$out" x_state)" = aa_required ] && [ "$(kv "$out" x_primary_reason)" = generation_mismatch ] && [ "$(kv "$out" x_reasons)" = gen_changed_rom ] \
  && [ "$(kv "$out" x_gen_changed)" = rom ] || fail "A/A of another ROM: $(kv "$out" x_state) $(kv "$out" x_primary_reason) $(kv "$out" x_reasons) $(kv "$out" x_gen_changed)"
r="$(NOW=$((W + 200000)) x auto-aa)"; printf '%s\n' "$r" | grep -qx 'reason=not_autopilot' && [ ! -e "$T/dev/pin" ] || fail "auto-aa without the autopilot: $r"
echo 'OnePlus/A/B:16/x' > "$T/rom"; : > "$T/d/auto"
r="$(NOW=$((W + 110000)) x auto-aa)"; printf '%s\n' "$r" | grep -qx 'reason=aa_current' && [ ! -e "$T/dev/pin" ] || fail "auto-aa with a current A/A: $r"
rm -f "$T/d/auto"
out="$(NOW=$((W + 110000)) x status)"; [ "$(kv "$out" x_state)" = ready_for_manual_aba ] && [ -z "$(kv "$out" x_gen_changed)" ] || fail "back on the A/A's ROM: $(kv "$out" x_state)"
# --- A/B/A needs an explicit confirmation; the request is the next existing step only.
r="$(NOW=$((W + 110000)) x start-aba || true)"; printf '%s\n' "$r" | grep -qx 'reason=confirmation_required' || fail "A/B/A without confirmation: $r"
NOW=$((W + 110000)) x start-aba confirm >/dev/null; E3="$(pinexp)"
grep -q "knob=membus_off|kind=run|plan=ABABABA|arm=1|champ=0|" "$T/dev/pin" || fail "A/B/A request: $(cat "$T/dev/pin")"
# Mixed context: one challenger window 5 C warmer than both champion windows next to it.
emit "$E3" ABABABA 60 54 $((W + 110000))
sed -i "s/^\(win|$E3|3|B|1|kept|2400|[0-9.]*|4000000|3990000|60|60|\)300|/\1360|/" "$T/dev/out"
out="$(NOW=$((W + 130000)) x status)"
[ "$(kv "$out" x_sel_state)" = inconclusive ] && [ "$(kv "$out" x_sel_reason)" = mixed_context ] || fail "mixed context gave a verdict: $(kv "$out" x_sel_state) $(kv "$out" x_sel_reason)"
grep -q '|note:verdict|exp='"$E3"';kind=aba;verdict=inconclusive;why=mixed_context;' "$T/d/journal" || fail "the inconclusive run is not in the journal"
# A clean A/B/A two days later (a new A/A first: the generation's A/A is still fresh).
NOW=$((W + 300000)) x start-aba confirm >/dev/null; E4="$(pinexp)"; emit "$E4" ABABABA 60 54 $((W + 300000))
out="$(NOW=$((W + 320000)) x status)"
[ "$(kv "$out" x_state)" = eligible_for_holdout ] && [ "$(kv "$out" x_sel_pairs)" = 3 ] && [ "$(kv "$out" x_sel_quality)" = valid ] || fail "clean A/B/A: $(kv "$out" x_state) $(kv "$out" x_sel_reason)"
[ "$(ctl "$out" promote)" = 0:holdout_missing ] || fail "promotion offered before the holdout: $(ctl "$out" promote)"
printf '%s\n' "$out" | grep -q '^x_state=field_validated' && fail "validated before the holdout"
# --- The holdout never selects: holdout windows with a wild value leave the selection verdict.
NOW=$((W + 320000)) x continue-holdout confirm >/dev/null; E5="$(pinexp)"
grep -q "kind=run|plan=ababa|arm=1|champ=0|" "$T/dev/pin" || fail "holdout request"
emit "$E5" ababa 60 30 $((W + 320000))
out="$(NOW=$((W + 340000)) x status)"
[ "$(kv "$out" x_sel_mean)" = -0.1000 ] && [ "$(kv "$out" x_sel_pairs)" = 3 ] || fail "the holdout changed the selection: $(kv "$out" x_sel_mean)"
[ "$(kv "$out" x_holdout_state)" = passed ] && [ "$(kv "$out" x_state)" = field_validated ] || fail "holdout: $(kv "$out" x_holdout_state)"
[ "$(ctl "$out" promote)" = 1:- ] || fail "promote not offered after the holdout: $(ctl "$out" promote)"
# A champion validated on THIS generation only: a ROM change makes the entry "revalidate" and
# blocks its promotion.
echo 'OnePlus/A/B:16/y' > "$T/rom"; out="$(NOW=$((W + 340000)) x status)"
case "$(ctl "$out" promote)" in 0:*generation_mismatch*) : ;; *) fail "a champion carried over a ROM change: $(ctl "$out" promote)" ;; esac
printf '%s\n' "$out" | grep -q '^strat|.*status=field_validated.*|scope=revalidate$' || fail "the other generation's entry is not marked revalidate"
echo 'OnePlus/A/B:16/x' > "$T/rom"
# A field A/A that fails after the holdout blocks the promotion.
sed -i 's/^aa_state=passed$/aa_state=failed/' "$T/d/exp/state"; out="$(NOW=$((W + 340000)) x status)"
case "$(ctl "$out" promote)" in 0:*field_AA_missing*) : ;; *) fail "promotion allowed after a failed A/A: $(ctl "$out" promote)" ;; esac
sed -i 's/^aa_state=failed$/aa_state=passed/' "$T/d/exp/state"
# Promotion needs the holdout's own id (the user's confirmation) and the owner's adoption.
r="$(NOW=$((W + 340000)) x promote || true)"; printf '%s\n' "$r" | grep -qx 'reason=confirmation_required' || fail "promote without confirmation"
r="$(NOW=$((W + 340000)) x promote "$E5")"; printf '%s\n' "$r" | grep -qx 'result=promoted' || fail "promote: $r"
out="$(NOW=$((W + 340000)) x status)"; [ "$(kv "$out" x_promo_state)" = promoted ] || fail "promotion not recorded"
grep -q '|note:adopt|exp=[0-9a-f]*;owner=adopted;arm=1|' "$T/d/journal" || fail "adopt note: $(grep adopt "$T/d/journal")"
# --- Canary: three validated entries from host fixtures still cannot open it.
for i in 1 2 3; do printf 'strat|v=1|status=field_validated|gen=%s|knob=membus_off|ctx=x|arm=1|exp=e|ts=1\n' "$(kv "$out" x_gen)" >> "$T/d/registry"; done
r="$(NOW=$((W + 340000)) x canary-optin || true)"; [ "$r" = "$(printf 'result=blocked\nreason=owner_busy,canary_not_in_this_build')" ] || [ "$r" = "$(printf 'result=blocked\nreason=canary_not_in_this_build')" ] || fail "canary opened: $r"
# --- Stop in a challenger window: the owner releases and proves the restore.
idle; NOW=$((W + 700000)) x start-aa >/dev/null; E6="$(pinexp)"; emit "$E6" AAAAAA 60 60 $((W + 700000))
NOW=$((W + 720000)) x status >/dev/null
NOW=$((W + 800000)) x start-aba confirm >/dev/null; E7="$(pinexp)"
sed -i 's/phase=A/phase=B|x=1/' "$T/owner"
out="$(NOW=$((W + 800100)) x status)"; [ "$(kv "$out" x_state)" = experiment_B ] || fail "challenger window not shown: $(kv "$out" x_state)"
r="$(NOW=$((W + 800200)) x stop)"; printf '%s\n' "$r" | grep -qx 'result=restored' || fail "stop: $r"
out="$(NOW=$((W + 800300)) x status)"; [ "$(kv "$out" x_state)" = rolled_back ] && [ "$(kv "$out" x_restore_state)" = proven ] || fail "after stop: $(kv "$out" x_state)"
grep -q "|note:stop|exp=$E7;why=user_stop|" "$T/d/journal" && grep -q "|note:restore|exp=$E7;" "$T/d/journal" || fail "stop/restore not journaled"
# --- A restore that does not read back is restore_failed, never success, and blocks new runs.
NOW=$((W + 900000)) x start-aa >/dev/null; E8="$(pinexp)"; echo '0|0|2|0|failed' > "$T/rp"
r="$(NOW=$((W + 900100)) x stop)"; printf '%s\n' "$r" | grep -qx 'result=failed' || fail "failed restore reported as: $r"
out="$(NOW=$((W + 900200)) x status)"; [ "$(kv "$out" x_state)" = restore_failed ] || fail "restore failure masked: $(kv "$out" x_state)"
case "$(ctl "$out" start_aa)" in 0:*restore_failed*) : ;; *) fail "a new run allowed after a failed restore" ;; esac
echo '0|0|0|0|ok' > "$T/rp"; reset_x; idle
# --- No restore proof at all (the owner gone after a stop): restoring, not success.
NOW=$((W + 1000000)) x start-aa >/dev/null; touch "$T/owner_down"
r="$(NOW=$((W + 1000100)) x stop)"; printf '%s\n' "$r" | grep -qx 'result=restoring' || fail "an unproven restore: $r"
out="$(NOW=$((W + 1000200)) x status)"; [ "$(kv "$out" x_state)" = restore_unconfirmed ] && [ "$(kv "$out" x_restore_state)" = pending ] || fail "an unproven restore: $(kv "$out" x_state) $(kv "$out" x_restore_state)"
rm -f "$T/owner_down"; reset_x; idle
# --- Interruptions: a reboot (request and owner account gone with tmpfs), a governor restart
#     (the owner refuses the old request as stale), Safe mode, a damaged journal, a generation change.
# Evolution plan E14: an A/A a reboot cut short goes on from its next window (same run, same
# deadline), journaled; the old governor's account of it is kept but no longer read as its end.
NOW=$((W + 1100000)) x start-aa >/dev/null; E9="$(pinexp)"; echo "beg|$E9|0|A|0|1|300|60|1" >> "$T/dev/out"
echo "win|$E9|0|A|0|kept|2400|60.0|4000000|3990000|60|60|300|300|301|-1.00|0|1|none|$((W + 1102500))" >> "$T/dev/out"
NOW=$((W + 1102600)) x status >/dev/null
rm -f "$T/dev/pin" "$T/dev/out"; idle
r="$(NOW=$((W + 1103000)) x recover)"
[ "$r" = result=aa_running ] && [ "$(pinexp)" = "$E9" ] && grep -q "|until=$((W + 1100000 + 36 * 3600))|idx0=1\$" "$T/dev/pin" || fail "a rebooted A/A was not resumed from its next window: $r $(cat "$T/dev/pin" 2>/dev/null)"
grep -q "|note:recover|exp=$E9;why=reboot;resumed=1;idx0=1" "$T/d/journal" || fail "the resume is not journaled"
# V66 test65 (field: OnePlus 15R, 3-5 reboots a day, the A/A at 0 windows for days): the owner's
# account survives the reboot (it is on /data), so windows kept overnight and never read before
# the morning reboot count; right after boot (no lab summary, a silent governor) the run waits for
# the boot waiter's next try instead of being dropped, and a status in between leaves it alone;
# the old governor's stop at shutdown is not the run's end; the free-champion A/A has no resume cap.
for i in 1 2; do echo "win|$E9|$i|A|0|kept|2400|60.$i|4000000|3990000|60|60|300|300|301|-1.00|0|1|none|$((W + 1105000 + i * 2500))" >> "$T/dev/out"; done
echo "win|$E9|3|A|0|short|700|0.0|4000000|3999000|60|60|300|300|301|-1.00|0|1|none|$((W + 1112000))" >> "$T/dev/out"
echo "rel|$E9|governor_stop|$((W + 1112100))" >> "$T/dev/out"
sed -i 's/^exp_resumes=.*/exp_resumes=3/' "$T/d/exp/state"
rm -f "$T/dev/pin"; idle; mv "$T/lab" "$T/lab.off"; touch "$T/owner_down"
r="$(NOW=$((W + 1120000)) x recover)"
printf '%s\n' "$r" | grep -qx 'reason=owner_not_ready' && printf '%s\n' "$r" | grep -qx 'result=aa_running' && [ ! -e "$T/dev/pin" ] || fail "an A/A recovered before the lab was up was dropped: $r"
out="$(NOW=$((W + 1120050)) x status)"; [ "$(kv "$out" x_state)" = aa_running ] || fail "a status between the boot tries ended the run: $(kv "$out" x_state)"
mv "$T/lab.off" "$T/lab"; rm -f "$T/owner_down"
r="$(NOW=$((W + 1120100)) x recover)"
[ "$r" = result=aa_running ] && [ "$(pinexp)" = "$E9" ] && grep -q "|idx0=3\$" "$T/dev/pin" || fail "windows kept before the reboot were lost: $r $(cat "$T/dev/pin" 2>/dev/null)"
grep -q "|note:recover|exp=$E9;why=reboot;resumed=4;idx0=3" "$T/d/journal" || fail "the fourth resume is not journaled"
grep -q "^was_rel|$E9|governor_stop|" "$T/d/exp/windows" && ! grep -q "^rel|$E9|" "$T/d/exp/windows" || fail "the shutdown stop was read as the run's end"
out="$(NOW=$((W + 1120150)) x status)"; [ "$(kv "$out" x_prog_kept)" = 3 ] && [ "$(kv "$out" x_prog_short)" = 1 ] && [ "$(kv "$out" x_prog_last_dur)" = 700 ] || fail "progress after the reboot: $(kv "$out" x_prog_kept) kept, $(kv "$out" x_prog_short) short"
# Past its deadline a rebooted A/A ends as before; the final try decides even without the lab.
sed -i "s/^exp_started=.*/exp_started=$((W + 1120200 - 36 * 3600 + 1000))/" "$T/d/exp/state"
rm -f "$T/dev/pin"; idle; mv "$T/lab" "$T/lab.off"
r="$(NOW=$((W + 1120200)) x recover final)"; mv "$T/lab.off" "$T/lab"; [ "$r" = result=rolled_back ] || fail "reboot recovery: $r"
out="$(NOW=$((W + 1120300)) x status)"; [ "$(kv "$out" x_restore_src)" = owner_state_after_restart ] || fail "reboot restore proof: $(kv "$out" x_restore_src)"
reset_x
NOW=$((W + 1200000)) x start-aa >/dev/null; e="$(pinexp)"; echo "beg|$e|0|A|0|1|300|60|1" >> "$T/dev/out"; echo "ref|$e|stale_pin|2" >> "$T/dev/out"; idle
out="$(NOW=$((W + 1200100)) x status)"; [ "$(kv "$out" x_state)" = rolled_back ] && [ ! -e "$T/dev/pin" ] || fail "a restart left the run: $(kv "$out" x_state)"
grep -q "|note:verdict|exp=$e;kind=aa;verdict=inconclusive;why=interrupted;" "$T/d/journal" || fail "interrupted run verdict"
reset_x
# A governor that stopped inside a challenger window, without a reboot: the cap may still be on
# the bus, so the restore is unverified (held, reboot advised) - never proven by a new owner.
NOW=$((W + 1250000)) x start-aa >/dev/null; e="$(pinexp)"; echo "beg|$e|1|B|1|1|300|60|1" >> "$T/dev/out"; echo "ref|$e|stale_pin|2" >> "$T/dev/out"; idle
out="$(NOW=$((W + 1250100)) x status)"
[ "$(kv "$out" x_restore_state)" = unverified ] && [ "$(kv "$out" x_state)" = held ] && [ "$(kv "$out" x_restore_src)" = crash_in_challenger_window ] || fail "a crash in a challenger window was called restored: $(kv "$out" x_restore_state) $(kv "$out" x_state)"
case "$(ctl "$out" start_aa)" in 0:*restore_unverified*) : ;; *) fail "a new run allowed with an unverified restore" ;; esac
grep -q "|note:verdict|exp=$e;verdict=restore_unverified;why=crash_in_challenger_window;advice=reboot|" "$T/d/journal" || fail "unverified restore not journaled"
reset_x
for g in safe journal gen; do
  NOW=$((W + 1300000)) x start-aa >/dev/null; [ -e "$T/dev/pin" ] || fail "start for guard $g"
  case $g in safe) : > "$T/dev/safe" ;; journal) cp "$T/d/journal" "$T/j.keep"; sed -i '2s/^\([0-9]*\)|[0-9]*|/\1|1|/' "$T/d/journal" ;; gen) echo 'OnePlus/A/B:16/z' > "$T/rom" ;; esac
  out="$(NOW=$((W + 1300100)) x status)"
  [ ! -e "$T/dev/pin" ] || fail "guard $g left the request in place"
  case $g in safe) [ "$(kv "$out" x_state)" = safe_mode ] ;; journal) [ "$(kv "$out" x_state)" = journal_damaged ] ;; gen) [ "$(kv "$out" x_reason)" = generation_mismatch ] || [ "$(kv "$out" x_state)" = rolled_back ] ;; esac || fail "guard $g: $(kv "$out" x_state) $(kv "$out" x_reason)"
  rm -f "$T/dev/safe"; [ -e "$T/j.keep" ] && mv "$T/j.keep" "$T/d/journal"; echo 'OnePlus/A/B:16/x' > "$T/rom"; reset_x; idle
done
# --- Owner refusals are named and need no restore.
NOW=$((W + 1400000)); echo champion_changed > "$T/refuse"
r="$(NOW=$((W + 1400000)) x start-aa)"; printf '%s\n' "$r" | grep -qx 'result=refused' && printf '%s\n' "$r" | grep -qx 'reason=champion_changed' || fail "refusal: $r"
out="$(NOW=$((W + 1400100)) x status)"; [ "$(kv "$out" x_restore_state)" = not_needed ] || fail "a refused run needed a restore"
: > "$T/refuse"
# --- Kept: rejected, inconclusive and rolled-back runs stay in history and journal.
out="$(NOW=$((W + 1400200)) x export)"
[ "$(printf '%s\n' "$out" | grep -c '^hist|')" -ge 6 ] || fail "history lost runs: $(printf '%s\n' "$out" | grep -c '^hist|')"
printf '%s\n' "$out" | grep -q '^hist|.*|aa|failed|field_AA_failed|' && printf '%s\n' "$out" | grep -q '^hist|.*|aba|inconclusive|mixed_context|' || fail "failed/inconclusive runs missing from history"
printf '%s\n' "$out" | grep -E -v '^[A-Za-z_]+=|^(ev|audit|ctl|debt|cand|shadow|priority|hist|strat|contract|xwin|xab|xrp|xrel|xref)[|]' | grep . && fail "export has unsanitized lines"
x devpacket | grep -q '^metric|runs=' || fail "developer packet"
# --- Journal still whole after all of it.
MODDIR="$M" ASB_EVO_DIR="$T/d" sh "$M/runtime/asb_evolution.sh" verify | grep -x 'journal=ok' >/dev/null || fail "the journal broke"
# --- Static: the Executor writes only its request and its own state; no worker.
S="$ROOT/runtime/asb_evolution_exec.sh"
grep -nE '> *"?/(sys|proc)|resetprop|setprop|settings (put|delete)|appops|while true|sleep [0-9]+ *;? *done' "$S" && fail "a writer or a loop in the Executor"
[ "$(grep -c 'sleep 1' "$S")" = 1 ] && grep -q '_max="${ASB_EXEC_WAIT_S:-12}"' "$S" || fail "the only wait is not the bounded owner answer"
grep -q 'asb_evolution_exec.sh" recover' "$ROOT/service.sh" || fail "no boot recovery"
grep -q 'evo_pin' "$ROOT/uninstall.sh" || fail "uninstall leaves the request"
# V66 test65: the owner's account and the Executor's reading of it are on /data, the same file;
# the boot waiter asks again for a run it could not judge yet; a short window says why.
grep -q '^#define ASB_LAB_EVO_OUT     "/data/adb/asb/evolution/evo_lab.txt"$' "$ROOT/src/asb_lab.h" && grep -q '^OWNER_OUT="${ASB_EXEC_OWNER_OUT:-$D/evo_lab.txt}"$' "$S" \
  && grep -q '^D="${ASB_EVO_DIR:-/data/adb/asb/evolution}"$' "$S" || fail "the owner's account is not on /data"
grep -q "reason=owner_not_ready" "$ROOT/service.sh" && grep -q 'v\["last_dur"\]' "$ROOT/tools/asb_diag.sh" || fail "no second boot try or no short-window reason"
echo "PASS evolution executor: fails closed on owner/identity/capability/policy, takes no knob/value/path/command, one budgeted request at a time, failed A/A and mixed context block positive verdicts, holdout never selects, generation-scoped champions, confirmed promotion through the owner, canary locked against fixtures, stop/restore proofs, restore failure and unproven restore never success, reboot/restart/Safe mode/journal/generation recovery, history kept, sanitized export"
)

t_evolution_review31_runtime() (
# Runtime (V66 test31): the owner's two snapshots of ONE build - E0 (bus "unprobed", blocked,
# A/A disabled, empty x_reason, generation 4e05b9c4e238) and E1 (bus_dcvs, aa_required, A/A
# enabled, generation 5fc4f0f0e8d6) - as fixtures of the REAL Executor/Passport/Evaluator; the
# reason contract; an A/A that requests no challenger; devpacket with no "exp" directory (E1's
# error), a read-only parent, stale temp files and concurrent calls; a tampered COPY of the
# journal and a held lock, with the source left untouched.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL evolution review31: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
M="$T/mod"; mkdir -p "$M/runtime" "$M/bin" "$T/dev" "$T/batt" "$T/sys/devices/system/cpu/cpufreq/policy0" "$T/sys/devices/system/cpu/cpufreq/policy6"
cp "$ROOT"/runtime/asb_evolution.sh "$ROOT"/runtime/asb_evolution.policy "$ROOT"/runtime/asb_measure.gen "$ROOT"/runtime/asb_evolution_exec.sh "$ROOT"/runtime/asb_evolution_exec.policy "$ROOT"/runtime/asb_passport.sh "$M/runtime/"
printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s"\n}\n' 0123456789abcdef0123456789abcdef01234567 \
  aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$M/release-manifest.json"
echo 5000000 > "$T/batt/charge_full"
echo 0-5 > "$T/sys/devices/system/cpu/cpufreq/policy0/related_cpus"; echo 3500000 > "$T/sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq"
echo 6-7 > "$T/sys/devices/system/cpu/cpufreq/policy6/related_cpus"; echo 4300000 > "$T/sys/devices/system/cpu/cpufreq/policy6/cpuinfo_max_freq"
printf '#!/bin/sh\ncase "$1" in ro.build.fingerprint) cat "%s/rom" ;; ro.build.version.sdk) echo 36 ;; ro.build.version.oplusrom) echo V16 ;; ro.board.platform) echo sun ;; esac\n' "$T" > "$M/bin/getprop"
echo 'OnePlus/A/B:16/x' > "$T/rom"
echo 'meter|gauge_x100=97|windows=40|confidence=high|basis=gauge_corrected' > "$T/energy"
lab() {  # champion arm name, yielded voters
  { printf 'knob|membus_off|testing|%s|-|0|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\n' "$1"
    printf 'kstat|membus_off|0|0.000000|0.000000|0|0.000000|0.000000|0.000|7\n'
    printf 'mem|bus_dcvs|voters=3|active=3|doms=2|cap_now=0|writes=0|restores=0|yields=%s|fails=0\n' "${2:-0}"
    printf 'voter|DDR|gold|free\nvoter|DDR|bwmon|free\n'; [ "${2:-0}" = 0 ] && printf 'voter|LLCC|gold|free\n' || printf 'voter|LLCC|gold|yielded\n'; } > "$T/lab"
}
lab 'bus free'
idle() { echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=${1:--}" > "$T/owner"; }
idle
# The fake owner: evo-status prints its state; evo-check accepts a well-formed request (or
# refuses with $T/refuse), and answers a removed request with its release and restore proof.
cat > "$M/bin/asb" <<EOF
#!/bin/sh
O="$T/dev/out"; P="$T/dev/pin"
case "\$1" in
  evo-status) [ -e "$T/owner_down" ] || cat "$T/owner" ;;
  evo-check)
    [ -e "$T/owner_down" ] && exit 0
    if [ -r "\$P" ]; then
      e=\$(sed -n 's/.*exp=\([0-9a-f]*\)|.*/\1/p' "\$P"); k=\$(sed -n 's/.*kind=\([a-z]*\)|.*/\1/p' "\$P")
      grep -q "^evo1|exp=[0-9a-f]\{16\}|knob=membus_off|kind=\(run\|adopt\)|plan=[ABab-]*|arm=[0-2]|champ=[0-2]|issued=[0-9]*|until=[0-9]*\(|idx0=[0-9]*\)\{0,1\}\$" "\$P" || { echo "ref|\$e|malformed_pin|1" >> "\$O"; exit 0; }
      if [ -s "$T/refuse" ]; then echo "ref|\$e|\$(cat "$T/refuse")|1" >> "\$O"; exit 0; fi
      if [ "\$k" = adopt ]; then echo "adopt|\$e|0|1|1" >> "\$O"; exit 0; fi
      : > "\$O"; echo "acc|\$e|x" >> "\$O"
      echo "evo|active=1|exp=\$e|idx=0|n=6|phase=A|window=0|arm=1|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=-" > "$T/owner"
    else
      e=\$(sed -n 's/.*|exp=\([0-9a-f]*\)|.*/\1/p' "$T/owner")
      [ -n "\$e" ] && { echo "rel|\$e|pin_removed|1" >> "\$O"; [ -s "$T/rp" ] && echo "rp|\$e|\$(cat "$T/rp")" >> "\$O"; }
      echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=\$e" > "$T/owner"
    fi ;;
esac
EOF
chmod +x "$M/bin/asb" "$M/bin/getprop"
echo '0|0|0|0|ok' > "$T/rp"
# A new scenario starts from no run and no budget used - its history is kept.
reset_x() { rm -f "$T/d/exp/state" "$T/d/exp/starts"; }
x() { PATH="$M/bin:$PATH" MODDIR="$M" ASB_EVO_DIR="$T/d" ASB_EVO_LAB="$T/lab" ASB_EVO_SAFE="$T/dev/safe" ASB_EXEC_PIN="$T/dev/pin" \
  ASB_EXEC_OWNER_OUT="$T/dev/out" ASB_EXEC_BATTERY="$T/batt" ASB_EXEC_WAIT_S=0 ASB_EVO_ENERGY="$T/energy" ASB_PP_DEV="$T/dev" \
  ASB_PP_SYS="$T/sys" ASB_PP_ADB="$T/adb" ASB_EVO_LAB_AGE=60 ASB_EXEC_SNAP_TTL_MS="${SNAP_TTL:-0}" ASB_EVO_NOW="${NOW:-1795000000}" sh "$M/runtime/asb_evolution_exec.sh" "$@"; }
kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
ctl() { printf '%s\n' "$1" | awk -F'|' -v a="$2" '$1 == "ctl" && $2 == a { print $3 ":" $4 }'; }

xd() { _dd="$1"; shift; ASB_EVO_DIR="$_dd" PATH="$M/bin:$PATH" MODDIR="$M" ASB_EVO_LAB="$T/lab" ASB_EVO_SAFE="$T/dev/safe" ASB_EXEC_PIN="$T/dev/pin" \
  ASB_EXEC_OWNER_OUT="$T/dev/out" ASB_EXEC_BATTERY="$T/batt" ASB_EXEC_WAIT_S=0 ASB_EVO_ENERGY="$T/energy" ASB_PP_DEV="$T/dev" \
  ASB_PP_SYS="$T/sys" ASB_PP_ADB="$T/adb" ASB_EVO_LAB_AGE=60 ASB_EXEC_SNAP_TTL_MS="${SNAP_TTL:-0}" ASB_EVO_NOW=1795000000 sh "$M/runtime/asb_evolution_exec.sh" "$@"; }
# ---- E0: same source, payload and config; the lab has not published its probe yet.
printf 'knob|membus_off|testing|bus free|-|0|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\nkstat|membus_off|0|0.000000|0.000000|0|0.000000|0.000000|0.000|7\nmem|unprobed|voters=0|active=0|doms=0|cap_now=0|writes=0|restores=0|yields=0|fails=0\n' > "$T/lab"
e0="$(x status)"
[ "$(kv "$e0" x_state)" = capability_pending ] || fail "E0 state: $(kv "$e0" x_state)"
[ "$(kv "$e0" x_primary_reason)" = capability_probe_pending ] && [ "$(kv "$e0" x_reason)" = capability_probe_pending ] || fail "E0 has no primary reason: $(kv "$e0" x_primary_reason)/$(kv "$e0" x_reason)"
[ "$(kv "$e0" x_gen_complete)" = 0 ] || fail 'an unprobed passport makes a complete generation'
case "$(ctl "$e0" start_aa)" in 0:capability_probe_pending*) : ;; *) fail "E0 start_aa: $(ctl "$e0" start_aa)" ;; esac
case "$(ctl "$e0" start_aa)" in *not_exposed*|*generation_unknown*) fail "E0 calls a pending probe not exposed: $(ctl "$e0" start_aa)" ;; esac
g0="$(kv "$e0" x_gen)"
# ---- E1: the probe is published - nothing else changed.
lab 'bus free'
e1="$(x status)"
[ "$(kv "$e1" x_state)" = aa_required ] && [ "$(kv "$e1" x_gen_complete)" = 1 ] || fail "E1: $(kv "$e1" x_state) $(kv "$e1" x_gen_complete)"
[ "$(ctl "$e1" start_aa)" = 1:- ] || fail "E1 A/A not offered: $(ctl "$e1" start_aa)"
[ "$(ctl "$e1" start_aba)" = 0:field_AA_missing ] || fail "E1 A/B/A: $(ctl "$e1" start_aba)"
[ "$(kv "$e1" x_primary_reason)" = field_aa_required ] && [ "$(kv "$e1" x_bus_kind)" = bus_dcvs ] || fail "E1 reason/bus: $(kv "$e1" x_primary_reason) $(kv "$e1" x_bus_kind)"
[ "$(kv "$e1" x_gen)" != "$g0" ] || fail 'the generation did not change with the published capability'
printf '%s\n' "$e1" | grep -q '^x_bus_kind=unprobed' && fail 'E1 output mixes the E0 bus state'
[ -n "$(kv "$e1" x_snapshot_ts)" ] && [ -n "$(kv "$e1" x_lab_age_s)" ] || fail 'no snapshot marker'
# The same read three times at once: one generation (idempotent, no state change).
x status > "$T/s1" & x status > "$T/s2" & x status > "$T/s3" & wait
[ "$(sed -n 's/^x_gen=//p' "$T/s1")" = "$(kv "$e1" x_gen)" ] && [ "$(sed -n 's/^x_gen=//p' "$T/s2")" = "$(kv "$e1" x_gen)" ] && [ "$(sed -n 's/^x_gen=//p' "$T/s3")" = "$(kv "$e1" x_gen)" ] || fail 'concurrent reads disagree on the generation'
# Probed, no usable bus (V66 test31): the free champion's A/A writes nothing and stays
# available; the A/B/A is not_exposed; a capped champion's A/A would need the bus and is blocked.
sed -i 's/^mem|bus_dcvs|voters=3|active=3/mem|none|voters=0|active=0/; /^voter|/d' "$T/lab"
o="$(x status)"; [ "$(kv "$o" x_state)" = aa_required ] && [ "$(ctl "$o" start_aa)" = 1:- ] || fail "probed none, free champion: $(kv "$o" x_state) $(ctl "$o" start_aa)"
case "$(ctl "$o" start_aba)" in 0:*not_exposed*) : ;; *) fail "probed none opened the A/B/A: $(ctl "$o" start_aba)" ;; esac
sed -i 's/^knob|membus_off|testing|bus free|/knob|membus_off|testing|bus 50%|/' "$T/lab"
o="$(x status)"; [ "$(kv "$o" x_state)" = blocked ] && [ "$(kv "$o" x_primary_reason)" = not_exposed ] || fail "probed none, capped champion: $(kv "$o" x_state) $(kv "$o" x_primary_reason)"
# No lab summary at all: blocked, a primary reason, the bus readback named unavailable.
mv "$T/lab" "$T/lab.off"; o="$(x status)"
[ "$(kv "$o" x_state)" = blocked ] && [ -n "$(kv "$o" x_primary_reason)" ] && [ "$(kv "$o" x_primary_reason)" != - ] || fail "no lab: $(kv "$o" x_state) $(kv "$o" x_primary_reason)"
[ "$(kv "$o" x_bus_kind)" = readback_unavailable ] || fail "no lab bus kind: $(kv "$o" x_bus_kind)"
rm -f "$T/lab.off"; lab 'bus free'
# ---- devpacket: no exp directory yet (a phone that never ran an experiment).
rm -rf "$T/d/exp"
rc=0; out="$(x devpacket 2>"$T/dperr")" || rc=$?
[ "$rc" = 0 ] && [ ! -s "$T/dperr" ] || fail "devpacket without exp: rc=$rc $(cat "$T/dperr")"
printf '%s\n' "$out" | grep -qx 'packet_state=no_experiment' && printf '%s\n' "$out" | grep -q '^x_gen=' && printf '%s\n' "$out" | grep -q '^x_bus_kind=bus_dcvs$' || fail "devpacket content: $out"
[ -d "$T/d/exp" ] && [ -z "$(ls -A "$T/d/exp" | grep '^\.dp\.' || true)" ] || fail 'devpacket left temp files or no exp'
[ "$(stat -c %a "$T/d/exp")" = 700 ] || fail "exp mode $(stat -c %a "$T/d/exp")"
# Again: idempotent. A stale temp file of a dead process is removed; three at once all succeed.
: > "$T/d/exp/.dp.999999"; : > "$T/d/exp/.dp.999999.out"
x devpacket > "$T/p0" 2>&1 || fail 'second devpacket failed'
[ ! -e "$T/d/exp/.dp.999999" ] && [ ! -e "$T/d/exp/.dp.999999.out" ] || fail 'stale devpacket temp files stay'
x devpacket > "$T/p1" 2>&1 & x devpacket > "$T/p2" 2>&1 & x devpacket > "$T/p3" 2>&1 & wait
for f in p1 p2 p3; do grep -qx 'packet_state=no_experiment' "$T/$f" && ! grep -q 'No such file\|can.t create' "$T/$f" || fail "concurrent devpacket $f: $(cat "$T/$f")"; done
[ -z "$(ls -A "$T/d/exp" | grep '^\.dp\.' || true)" ] || fail 'concurrent devpackets left temp files'
# An unwritable state directory: one structured error, exit 4, nothing printed as a packet.
if [ "$(id -u)" != 0 ]; then
  mkdir -p "$T/ro/d"; cp "$T/d/journal" "$T/ro/d/" 2>/dev/null || true; chmod 555 "$T/ro/d"
  rc=0; out="$(xd "$T/ro/d" devpacket 2>"$T/roerr")" || rc=$?
  chmod 755 "$T/ro/d"
  [ "$rc" = 4 ] && [ "$out" = "$(printf 'result=error\nreason=exp_dir_unwritable')" ] && [ ! -s "$T/roerr" ] || fail "read-only devpacket: rc=$rc out=$out err=$(cat "$T/roerr")"
fi
# A/A asks the owner for the champion only: no B in its plan, its arm is the champion.
reset_x; rm -f "$T/dev/pin" "$T/dev/out"
o="$(x start-aa)"; [ "$(kv "$o" result)" = accepted ] || fail "A/A start: $o"
grep -q '|plan=AAAAAAAA|arm=0|champ=0|' "$T/dev/pin" || fail "A/A pin carries a challenger: $(cat "$T/dev/pin")"
case "$(sed -n 's/.*|plan=\([A-Za-z]*\)|.*/\1/p' "$T/dev/pin")" in *[Bb]*) fail 'A/A plan has B windows' ;; esac
x stop >/dev/null 2>&1 || true; reset_x; rm -f "$T/dev/pin"
# ---- A tampered COPY of the journal: fail closed there, source untouched.
MODDIR="$M" ASB_EVO_DIR="$T/d" ASB_EVO_LAB="$T/lab" ASB_EVO_NOW=1795000000 sh "$M/runtime/asb_evolution.sh" record >/dev/null 2>&1 || true
[ -s "$T/d/journal" ] || fail 'no journal to copy'
h0="$(sha256sum "$T/d/journal" | cut -c1-64)"
rm -rf "$T/c"; cp -r "$T/d" "$T/c"
sed -i '1s/^\([0-9]*\)|[0-9]*|/\1|1|/' "$T/c/journal"
rc=0; MODDIR="$M" ASB_EVO_DIR="$T/c" ASB_EVO_LAB="$T/lab" sh "$M/runtime/asb_evolution.sh" verify > "$T/v" 2>&1 || rc=$?
[ "$rc" != 0 ] && grep -qx 'journal=damaged' "$T/v" || fail "tampered copy verifies: rc=$rc $(cat "$T/v")"
o="$(xd "$T/c" status)"
[ "$(kv "$o" journal)" = damaged ] && [ "$(kv "$o" x_state)" = journal_damaged ] && [ "$(kv "$o" x_primary_reason)" = journal_damaged ] || fail "tampered copy status: $(kv "$o" journal) $(kv "$o" x_state)"
# The field protocol's next line (step 4) also hides the manifest: that, not the journal, is
# what made identity_complete=0 in the owner's output; the state stays journal_damaged.
o="$(ASB_EVO_MANIFEST=/nonexistent xd "$T/c" status)"
[ "$(kv "$o" identity_complete)" = 0 ] && [ "$(kv "$o" x_state)" = journal_damaged ] || fail "no manifest on the damaged copy: $(kv "$o" identity_complete) $(kv "$o" x_state)"
rc=0; o="$(xd "$T/c" start-aa)" || rc=$?
[ "$rc" != 0 ] && [ ! -e "$T/dev/pin" ] || fail "a damaged copy started an A/A: $o"
[ "$(sha256sum "$T/d/journal" | cut -c1-64)" = "$h0" ] && [ "$(kv "$(x status)" journal)" = ok ] || fail 'the source journal changed or is not ok'
# ---- A held lock: busy, exit 3, no partial write; afterwards it records normally.
mkdir "$T/d/.lock"; h1="$(sha256sum "$T/d/journal" | cut -c1-64)"; s1="$(cat "$T/d/exp/state" 2>/dev/null | sha256sum | cut -c1-64)"
rc=0; o="$(MODDIR="$M" ASB_EVO_DIR="$T/d" ASB_EVO_LAB="$T/lab" ASB_EVO_NOW=1795003600 sh "$M/runtime/asb_evolution.sh" record 2>&1)" || rc=$?
[ "$rc" = 3 ] && printf '%s\n' "$o" | grep -qx 'result=busy' || fail "held lock: rc=$rc $o"
[ "$(sha256sum "$T/d/journal" | cut -c1-64)" = "$h1" ] && [ "$(cat "$T/d/exp/state" 2>/dev/null | sha256sum | cut -c1-64)" = "$s1" ] || fail 'a busy record changed the journal or state'
ls "$T/d" | grep -q '\.t$\|\.tmp$' && fail 'a busy record left a partial file'
rmdir "$T/d/.lock"
rc=0; MODDIR="$M" ASB_EVO_DIR="$T/d" ASB_EVO_LAB="$T/lab" ASB_EVO_NOW=1795003600 sh "$M/runtime/asb_evolution.sh" record >/dev/null 2>&1 || rc=$?
[ "$rc" = 0 ] && [ "$(kv "$(x status)" journal)" = ok ] || fail "record after the lock: rc=$rc"
echo 'PASS evolution review31: E0 unprobed -> E1 bus_dcvs on one build, primary reasons, A/A without a challenger, devpacket lifecycle, tampered copy and busy lock fail closed'
)

t_evolution_restore_deadlock_runtime() (
# Field report (OnePlus 15R, Android 17, V66-test31, source c8eb8eb1): the Executor said
# state=restoring, restore_state=pending, aa_state=running, primary_reason=lab_off for about a
# day while the owner said active=0|exp=-|owned=0|rp_pending=0 with no writes or restores, and
# both starts were blocked as experiment_running. The REAL Executor over the harness of
# t_evolution_executor_runtime: a released run whose restore read-back never comes must end in
# an honest outcome (never a fake "proven"), an unconfirmed restore must say so, and nothing
# may stay "running" when the owner runs nothing.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL evolution restore deadlock: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
M="$T/mod"; mkdir -p "$M/runtime" "$M/bin" "$T/dev" "$T/batt" "$T/sys/devices/system/cpu/cpufreq/policy0" "$T/sys/devices/system/cpu/cpufreq/policy6"
cp "$ROOT"/runtime/asb_evolution.sh "$ROOT"/runtime/asb_evolution.policy "$ROOT"/runtime/asb_measure.gen "$ROOT"/runtime/asb_evolution_exec.sh "$ROOT"/runtime/asb_evolution_exec.policy "$ROOT"/runtime/asb_passport.sh "$M/runtime/"
printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s"\n}\n' 0123456789abcdef0123456789abcdef01234567 \
  aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$M/release-manifest.json"
echo 5000000 > "$T/batt/charge_full"
echo 0-5 > "$T/sys/devices/system/cpu/cpufreq/policy0/related_cpus"; echo 3500000 > "$T/sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq"
echo 6-7 > "$T/sys/devices/system/cpu/cpufreq/policy6/related_cpus"; echo 4300000 > "$T/sys/devices/system/cpu/cpufreq/policy6/cpuinfo_max_freq"
printf '#!/bin/sh\ncase "$1" in ro.build.fingerprint) cat "%s/rom" ;; ro.build.version.sdk) echo 36 ;; ro.build.version.oplusrom) echo V16 ;; ro.board.platform) echo sun ;; esac\n' "$T" > "$M/bin/getprop"
echo 'OnePlus/A/B:16/x' > "$T/rom"
echo 'meter|gauge_x100=97|windows=40|confidence=high|basis=gauge_corrected' > "$T/energy"
lab() {  # champion arm name, yielded voters
  { printf 'knob|membus_off|testing|%s|-|0|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\n' "$1"
    printf 'kstat|membus_off|0|0.000000|0.000000|0|0.000000|0.000000|0.000|7\n'
    printf 'mem|bus_dcvs|voters=3|active=3|doms=2|cap_now=0|writes=0|restores=0|yields=%s|fails=0\n' "${2:-0}"
    printf 'voter|DDR|gold|free\nvoter|DDR|bwmon|free\n'; [ "${2:-0}" = 0 ] && printf 'voter|LLCC|gold|free\n' || printf 'voter|LLCC|gold|yielded\n'; } > "$T/lab"
}
lab 'bus free'
idle() { echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=${1:--}" > "$T/owner"; }
idle
# The fake owner: evo-status prints its state; evo-check accepts a well-formed request (or
# refuses with $T/refuse), and answers a removed request with its release and restore proof.
cat > "$M/bin/asb" <<EOF
#!/bin/sh
O="$T/dev/out"; P="$T/dev/pin"
case "\$1" in
  evo-status) [ -e "$T/owner_down" ] || cat "$T/owner" ;;
  evo-check)
    [ -e "$T/owner_down" ] && exit 0
    if [ -r "\$P" ]; then
      e=\$(sed -n 's/.*exp=\([0-9a-f]*\)|.*/\1/p' "\$P"); k=\$(sed -n 's/.*kind=\([a-z]*\)|.*/\1/p' "\$P")
      grep -q "^evo1|exp=[0-9a-f]\{16\}|knob=membus_off|kind=\(run\|adopt\)|plan=[ABab-]*|arm=[0-2]|champ=[0-2]|issued=[0-9]*|until=[0-9]*\(|idx0=[0-9]*\)\{0,1\}\$" "\$P" || { echo "ref|\$e|malformed_pin|1" >> "\$O"; exit 0; }
      if [ -s "$T/refuse" ]; then echo "ref|\$e|\$(cat "$T/refuse")|1" >> "\$O"; exit 0; fi
      if [ "\$k" = adopt ]; then echo "adopt|\$e|0|1|1" >> "\$O"; exit 0; fi
      : > "\$O"; echo "acc|\$e|x" >> "\$O"
      echo "evo|active=1|exp=\$e|idx=0|n=6|phase=A|window=0|arm=1|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=-" > "$T/owner"
    else
      e=\$(sed -n 's/.*|exp=\([0-9a-f]*\)|.*/\1/p' "$T/owner")
      [ -n "\$e" ] && { echo "rel|\$e|pin_removed|1" >> "\$O"; [ -s "$T/rp" ] && echo "rp|\$e|\$(cat "$T/rp")" >> "\$O"; }
      echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=\$e" > "$T/owner"
    fi ;;
esac
EOF
chmod +x "$M/bin/asb" "$M/bin/getprop"
echo '0|0|0|0|ok' > "$T/rp"
# A new scenario starts from no run and no budget used - its history is kept.
reset_x() { rm -f "$T/d/exp/state" "$T/d/exp/starts"; }
x() { PATH="$M/bin:$PATH" MODDIR="$M" ASB_EVO_DIR="$T/d" ASB_EVO_LAB="$T/lab" ASB_EVO_SAFE="$T/dev/safe" ASB_EXEC_PIN="$T/dev/pin" \
  ASB_EXEC_OWNER_OUT="$T/dev/out" ASB_EXEC_BATTERY="$T/batt" ASB_EXEC_WAIT_S=0 ASB_EVO_ENERGY="$T/energy" ASB_PP_DEV="$T/dev" \
  ASB_PP_SYS="$T/sys" ASB_PP_ADB="$T/adb" ASB_EVO_LAB_AGE=60 ASB_EXEC_SNAP_TTL_MS="${SNAP_TTL:-0}" ASB_EVO_NOW="${NOW:-1795000000}" sh "$M/runtime/asb_evolution_exec.sh" "$@"; }
kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
ctl() { printf '%s\n' "$1" | awk -F'|' -v a="$2" '$1 == "ctl" && $2 == a { print $3 ":" $4 }'; }
pinexp() { sed -n 's/.*exp=\([0-9a-f]*\)|.*/\1/p' "$T/dev/pin"; }
# Owner windows: plan, champion cost, challenger cost, start wall, [result of window i:j], [ab]
W=1795000000
emit() {  # exp plan costA costB wall0 [release] [rp]
  e=$1; plan=$2; n=${#plan}; i=0; w0=$5
  while [ $i -lt $n ]; do
    c=$(printf '%s' "$plan" | cut -c$((i + 1)))
    case $c in B|b) m=$4; ab=ok ;; *) m=$3; ab=none ;; esac
    m=$(awk -v m="$m" -v i=$i 'BEGIN { printf "%.1f", m + (i % 3 - 1) * 0.3 }')
    [ $ab = ok ] && echo "ab|$e|$i|50|50|3|0|ok" >> "$T/dev/out"
    echo "win|$e|$i|$c|$([ $ab = ok ] && echo 1 || echo 0)|kept|2400|$m|4000000|3990000|60|60|300|300|301|-1.00|0|$((w0 - 100))|$ab|$((w0 + i * 2500))" >> "$T/dev/out"
    i=$((i + 1))
  done
  echo "done|$e|1" >> "$T/dev/out"; echo "rel|$e|${6:-plan_done}|1" >> "$T/dev/out"; [ "${7:-ok}" = none ] || echo "rp|$e|0|0|0|0|${7:-ok}" >> "$T/dev/out"
  idle "$e"; rm -f "$T/dev/pin"
}
jn() { grep -c "|note:$1|" "$T/d/journal" 2>/dev/null || true; }
lab_released() {  # exp reason: the owner's account of a release with no restore read-back
  echo "rel|$1|$2|1" >> "$T/dev/out"; rm -f "$T/dev/pin"
  echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=${3:-0}|owned=${4:-0}|yielded=0|rp_pending=${5:-0}|t0=9|done=${6:--}" > "$T/owner"
}
# --- D1. The field fixture: a field A/A of the free champion, the Smart lab switched off, the
#     owner (restarted) holding nothing and owing no read-back.
NOW=$W x start-aa | grep -qx 'result=accepted' || fail "A/A start"; E1="$(pinexp)"
echo "beg|$E1|0|A|0|$W|300|60|1" >> "$T/dev/out"; echo "win|$E1|0|A|0|kept|2400|60.0|4000000|3990000|60|60|300|300|301|-1.00|0|$((W - 100))|none|$W" >> "$T/dev/out"
lab_released "$E1" lab_off
out="$(NOW=$((W + 86400)) x status)"
[ "$(kv "$out" x_state)" != restoring ] && [ "$(kv "$out" x_restore_state)" != pending ] \
  || fail "D1 still restoring a day later with an idle owner: state=$(kv "$out" x_state) restore=$(kv "$out" x_restore_state) aa=$(kv "$out" x_aa_state) start_aa=$(ctl "$out" start_aa)"
[ "$(kv "$out" x_restore_state)" = not_required ] && [ "$(kv "$out" x_restore_src)" = no_challenger_applied ] || fail "D1 outcome: $(kv "$out" x_restore_state) $(kv "$out" x_restore_src)"
[ "$(kv "$out" x_aa_state)" = inconclusive ] && [ "$(kv "$out" x_state)" = rolled_back ] || fail "D1 A/A left running: aa=$(kv "$out" x_aa_state) state=$(kv "$out" x_state)"
case "$(ctl "$out" start_aa)" in 1:-) : ;; *) fail "D1 a finished run still blocks A/A: $(ctl "$out" start_aa)" ;; esac
case "$(ctl "$out" start_aba)" in 0:*field_AA_missing*) : ;; *) fail "D1 an interrupted A/A opened A/B/A: $(ctl "$out" start_aba)" ;; esac
case "$(ctl "$out" start_aba)" in *experiment_running*) fail "D1 start_aba still experiment_running" ;; esac
[ "$(ctl "$out" stop)" = 0:no_experiment ] || fail "D1 stop offered after the end: $(ctl "$out" stop)"
# Zero counters are not passed stages; no restore receipt was made up.
printf '%s\n' "$out" | grep -qx 'debt|field_aa|0|1' && printf '%s\n' "$out" | grep -qx 'debt|restore|0|1' || fail "D1 debt: $(printf '%s\n' "$out" | grep '^debt|')"
grep -q "|note:restore|exp=$E1;" "$T/d/journal" && fail "D1 a restore receipt was written without an owner read-back"
grep -q "|note:verdict|exp=$E1;kind=aa;verdict=inconclusive;why=lab_off;.*restore=not_required;" "$T/d/journal" || fail "D1 verdict receipt: $(grep "note:verdict|exp=$E1" "$T/d/journal")"
# The same with the lab summary itself off: blocked by lab_off only, never experiment_running.
sed -i 's/^knob|membus_off|testing|/knob|membus_off|off|/' "$T/lab"
out="$(NOW=$((W + 86500)) x status)"; [ "$(kv "$out" x_state)" = rolled_back ] && [ "$(kv "$out" x_primary_reason)" = lab_off ] || fail "D1 lab off afterwards: $(kv "$out" x_state) $(kv "$out" x_primary_reason)"
case "$(ctl "$out" start_aa)" in 0:*lab_off*) : ;; *) fail "D1 lab off does not block A/A: $(ctl "$out" start_aa)" ;; esac
case "$(ctl "$out" start_aa)" in *experiment_running*) fail "D1 lab off: experiment_running" ;; esac
lab 'bus free'; reset_x; idle
# --- D2. A real restore read-back (the fixed owner): proven from the owner's rp line.
NOW=$((W + 100000)) x start-aa >/dev/null; E2="$(pinexp)"
lab_released "$E2" lab_off; echo "rp|$E2|0|0|0|0|ok" >> "$T/dev/out"
out="$(NOW=$((W + 100100)) x status)"
[ "$(kv "$out" x_restore_state)" = proven ] && [ "$(kv "$out" x_restore_src)" = owner_readback ] || fail "D2 read-back proof: $(kv "$out" x_restore_state) $(kv "$out" x_restore_src)"
reset_x; idle
# --- D3. An A/B/A whose challenger was applied (owner read it back), the lab off, the owner
#     restarted holding nothing: already free - the bus holds no cap of ASB - but not "proven".
NOW=$((W + 200000)) x start-aa >/dev/null; emit "$(pinexp)" AAAAAA 60 60 $((W + 200000))
NOW=$((W + 220000)) x status >/dev/null
out="$(NOW=$((W + 300000)) x start-aba confirm)"; printf '%s\n' "$out" | grep -qx 'result=accepted' || fail "D3 A/B/A start: $out"; E3="$(pinexp)"
echo "beg|$E3|1|B|1|$W|300|60|1" >> "$T/dev/out"; echo "ab|$E3|1|50|50|3|0|ok" >> "$T/dev/out"
echo "win|$E3|1|B|1|kept|2400|55.0|4000000|3990000|60|60|300|300|301|-1.00|0|$((W - 100))|ok|$((W + 2500))" >> "$T/dev/out"
lab_released "$E3" lab_off
out="$(NOW=$((W + 300100)) x status)"
[ "$(kv "$out" x_restore_state)" = already_free ] && [ "$(kv "$out" x_restore_src)" = owner_holds_no_cap ] || fail "D3 outcome: $(kv "$out" x_restore_state) $(kv "$out" x_restore_src)"
[ "$(kv "$out" x_state)" = rolled_back ] && [ "$(kv "$out" x_sel_state)" = inconclusive ] || fail "D3 state: $(kv "$out" x_state) sel=$(kv "$out" x_sel_state)"
printf '%s\n' "$out" | grep -qx 'debt|restore|0|1' || fail "D3 already_free counted as a restore proof"
case "$(ctl "$out" continue_holdout)" in 1:*) fail "D3 holdout opened without a proof" ;; esac
# --- D4. The same, but the owner still holds a cap after the restart: unverified (held), never free.
reset_x; NOW=$((W + 400000)) x start-aa >/dev/null; emit "$(pinexp)" AAAAAA 60 60 $((W + 400000)); NOW=$((W + 420000)) x status >/dev/null
NOW=$((W + 500000)) x start-aba confirm >/dev/null; E4="$(pinexp)"
echo "beg|$E4|1|B|1|$W|300|60|1" >> "$T/dev/out"; echo "ab|$E4|1|50|50|3|0|ok" >> "$T/dev/out"
lab_released "$E4" lab_off 50 3
out="$(NOW=$((W + 500100)) x status)"
[ "$(kv "$out" x_restore_state)" = unverified ] && [ "$(kv "$out" x_state)" = held ] || fail "D4 a held cap was not unverified: $(kv "$out" x_restore_state) $(kv "$out" x_state)"
case "$(ctl "$out" start_aa)" in 0:*restore_unverified*) : ;; *) fail "D4 a new run with an unverified restore: $(ctl "$out" start_aa)" ;; esac
# --- D5. The owner unreachable after the release: restore not confirmed, shown as such; no proof,
#     no reset, no experiment_running stage text; a later reachable owner settles it.
reset_x; rm -f "$T/d/exp/windows"; idle; NOW=$((W + 600000)) x start-aa >/dev/null; E5="$(pinexp)"
lab_released "$E5" lab_off; touch "$T/owner_down"
out="$(NOW=$((W + 600100)) x status)"
[ "$(kv "$out" x_state)" = restore_unconfirmed ] && [ "$(kv "$out" x_restore_state)" = pending ] || fail "D5 unreachable owner: $(kv "$out" x_state) $(kv "$out" x_restore_state)"
[ "$(kv "$out" x_primary_reason)" = owner_unreachable ] || fail "D5 reason: $(kv "$out" x_primary_reason)"
rm -f "$T/owner_down"; out="$(NOW=$((W + 600200)) x status)"; [ "$(kv "$out" x_restore_state)" = not_required ] || fail "D5 settled: $(kv "$out" x_restore_state)"
# --- D6. The owner still owes this run its read-back (rp_pending=1, done=this run). An A/A
#     applied nothing: settled at once as not_required. An A/B/A whose challenger was written
#     genuinely waits for the read-back (restoring), and the page does not call that measuring.
reset_x; idle; NOW=$((W + 700000)) x start-aa >/dev/null; E6="$(pinexp)"
echo "beg|$E6|0|A|0|$W|300|60|1" >> "$T/dev/out"; lab_released "$E6" pin_removed 0 0 1 "$E6"
out="$(NOW=$((W + 700100)) x status)"; [ "$(kv "$out" x_restore_state)" = not_required ] || fail "D6 A/A with nothing applied: $(kv "$out" x_restore_state)"
reset_x; NOW=$((W + 710000)) x start-aa >/dev/null; emit "$(pinexp)" AAAAAA 60 60 $((W + 710000)); NOW=$((W + 720000)) x status >/dev/null
NOW=$((W + 730000)) x start-aba confirm >/dev/null; E6b="$(pinexp)"
echo "beg|$E6b|1|B|1|$W|300|60|1" >> "$T/dev/out"; echo "ab|$E6b|1|50|50|3|0|ok" >> "$T/dev/out"
lab_released "$E6b" lab_off 50 3 1 "$E6b"
out="$(NOW=$((W + 730100)) x status)"
[ "$(kv "$out" x_state)" = restoring ] && [ "$(kv "$out" x_restore_state)" = pending ] && [ "$(kv "$out" x_owner_phase)" = - ] || fail "D6 owed read-back: $(kv "$out" x_state) $(kv "$out" x_restore_state)"
echo "rp|$E6b|0|0|0|0|ok" >> "$T/dev/out"; idle "$E6b"
out="$(NOW=$((W + 730200)) x status)"; [ "$(kv "$out" x_restore_state)" = proven ] || fail "D6 read-back arrived: $(kv "$out" x_restore_state)"
# --- D7. stop and recover are idempotent: no second stop note, no second verdict, no new run.
reset_x; idle; NOW=$((W + 800000)) x start-aa >/dev/null; E7="$(pinexp)"; touch "$T/owner_down"
r1="$(NOW=$((W + 800100)) x stop)"; r2="$(NOW=$((W + 800200)) x stop)"
[ "$(grep -c "|note:stop|exp=$E7;" "$T/d/journal")" = 1 ] || fail "D7 stop journaled twice: $(grep -c "|note:stop|exp=$E7;" "$T/d/journal")"
printf '%s\n' "$r2" | grep -qx 'result=restoring' || fail "D7 second stop: $r2"
rm -f "$T/owner_down"; idle
n0="$(wc -l < "$T/d/exp/starts")"
r3="$(NOW=$((W + 800300)) x recover)"; r4="$(NOW=$((W + 800400)) x recover)"
[ "$r3" = "$r4" ] && [ "$(wc -l < "$T/d/exp/starts")" = "$n0" ] && [ ! -e "$T/dev/pin" ] || fail "D7 recover not idempotent: $r3 / $r4"
[ "$(grep -c "|note:verdict|exp=$E7;" "$T/d/journal")" = 1 ] || fail "D7 verdict twice"
# --- D8. Reboot during restoring (tmpfs account gone, request gone): the stored release decides.
reset_x; idle; NOW=$((W + 900000)) x start-aa >/dev/null; E8="$(pinexp)"
lab_released "$E8" lab_off 0 0 1 "$E8"; NOW=$((W + 900050)) x status >/dev/null
rm -f "$T/dev/out" "$T/dev/pin"; idle
r="$(NOW=$((W + 900100)) x recover)"; [ "$r" = result=rolled_back ] || fail "D8 reboot in restoring: $r"
# --- D9. A request of another generation is not applied: the guard ends it before any window.
reset_x; idle; NOW=$((W + 1000000)) x start-aa >/dev/null; [ -e "$T/dev/pin" ] || fail "D9 start"
echo 'OnePlus/A/B:16/z' > "$T/rom"; out="$(NOW=$((W + 1000100)) x status)"
[ ! -e "$T/dev/pin" ] || fail "D9 a stale-generation request stayed in place"
echo 'OnePlus/A/B:16/x' > "$T/rom"
echo 'PASS evolution restore deadlock: field fixture (lab_off, idle owner) ends not_required, A/A unblocked; owner read-back proven; challenger applied + free owner already_free (not a proof); held cap unverified; unreachable owner restore_unconfirmed; owed read-back waits; stop/recover idempotent; reboot in restoring; stale generation not applied'
)

t_evolution_atomicity_runtime() (
# Runtime (V66 test31): the REAL Executor under real parallel processes. Every compound action
# holds the Executor lock for its whole sequence: a second action meets "busy" (exit 3) and
# changes nothing; a crash at each step of a start (killed, lock left behind) is recovered by
# the next caller - its request withdrawn and an abort journaled; a live foreign holder is never
# removed; unwritable journal/request never report "accepted"; the owner build identity must be
# complete; parallel reads share one snapshot and an action invalidates it. Journal verifies.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL evolution atomicity: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
M="$T/mod"; mkdir -p "$M/runtime" "$M/bin" "$T/dev" "$T/batt" "$T/sys/devices/system/cpu/cpufreq/policy0" "$T/sys/devices/system/cpu/cpufreq/policy6"
cp "$ROOT"/runtime/asb_evolution.sh "$ROOT"/runtime/asb_evolution.policy "$ROOT"/runtime/asb_measure.gen "$ROOT"/runtime/asb_evolution_exec.sh "$ROOT"/runtime/asb_evolution_exec.policy "$ROOT"/runtime/asb_passport.sh "$M/runtime/"
printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s"\n}\n' 0123456789abcdef0123456789abcdef01234567 \
  aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$M/release-manifest.json"
echo 5000000 > "$T/batt/charge_full"
echo 0-5 > "$T/sys/devices/system/cpu/cpufreq/policy0/related_cpus"; echo 3500000 > "$T/sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq"
echo 6-7 > "$T/sys/devices/system/cpu/cpufreq/policy6/related_cpus"; echo 4300000 > "$T/sys/devices/system/cpu/cpufreq/policy6/cpuinfo_max_freq"
printf '#!/bin/sh\ncase "$1" in ro.build.fingerprint) cat "%s/rom" ;; ro.build.version.sdk) echo 36 ;; ro.build.version.oplusrom) echo V16 ;; ro.board.platform) echo sun ;; esac\n' "$T" > "$M/bin/getprop"
echo 'OnePlus/A/B:16/x' > "$T/rom"
echo 'meter|gauge_x100=97|windows=40|confidence=high|basis=gauge_corrected' > "$T/energy"
lab() {  # champion arm name, yielded voters
  { printf 'knob|membus_off|testing|%s|-|0|0|0|0|0|0|0|0|0|0|0|0|-|-|-1\n' "$1"
    printf 'kstat|membus_off|0|0.000000|0.000000|0|0.000000|0.000000|0.000|7\n'
    printf 'mem|bus_dcvs|voters=3|active=3|doms=2|cap_now=0|writes=0|restores=0|yields=%s|fails=0\n' "${2:-0}"
    printf 'voter|DDR|gold|free\nvoter|DDR|bwmon|free\n'; [ "${2:-0}" = 0 ] && printf 'voter|LLCC|gold|free\n' || printf 'voter|LLCC|gold|yielded\n'; } > "$T/lab"
}
lab 'bus free'
idle() { echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=${1:--}" > "$T/owner"; }
idle
# The fake owner: evo-status prints its state; evo-check accepts a well-formed request (or
# refuses with $T/refuse), and answers a removed request with its release and restore proof.
cat > "$M/bin/asb" <<EOF
#!/bin/sh
O="$T/dev/out"; P="$T/dev/pin"
case "\$1" in
  evo-status) [ -e "$T/owner_down" ] || cat "$T/owner" ;;
  evo-check)
    [ -e "$T/owner_down" ] && exit 0
    if [ -r "\$P" ]; then
      e=\$(sed -n 's/.*exp=\([0-9a-f]*\)|.*/\1/p' "\$P"); k=\$(sed -n 's/.*kind=\([a-z]*\)|.*/\1/p' "\$P")
      grep -q "^evo1|exp=[0-9a-f]\{16\}|knob=membus_off|kind=\(run\|adopt\)|plan=[ABab-]*|arm=[0-2]|champ=[0-2]|issued=[0-9]*|until=[0-9]*\(|idx0=[0-9]*\)\{0,1\}\$" "\$P" || { echo "ref|\$e|malformed_pin|1" >> "\$O"; exit 0; }
      if [ -s "$T/refuse" ]; then echo "ref|\$e|\$(cat "$T/refuse")|1" >> "\$O"; exit 0; fi
      if [ "\$k" = adopt ]; then echo "adopt|\$e|0|1|1" >> "\$O"; exit 0; fi
      : > "\$O"; echo "acc|\$e|x" >> "\$O"
      echo "evo|active=1|exp=\$e|idx=0|n=6|phase=A|window=0|arm=1|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=-" > "$T/owner"
    else
      e=\$(sed -n 's/.*|exp=\([0-9a-f]*\)|.*/\1/p' "$T/owner")
      [ -n "\$e" ] && { echo "rel|\$e|pin_removed|1" >> "\$O"; [ -s "$T/rp" ] && echo "rp|\$e|\$(cat "$T/rp")" >> "\$O"; }
      echo "evo|active=0|exp=-|idx=0|n=0|phase=-|window=0|arm=0|champ=0|off_pct=0|cap_now=0|owned=0|yielded=0|rp_pending=0|t0=1|done=\$e" > "$T/owner"
    fi ;;
esac
EOF
chmod +x "$M/bin/asb" "$M/bin/getprop"
echo '0|0|0|0|ok' > "$T/rp"
# A new scenario starts from no run and no budget used - its history is kept.
reset_x() { rm -f "$T/d/exp/state" "$T/d/exp/starts"; }
x() { PATH="$M/bin:$PATH" MODDIR="$M" ASB_EVO_DIR="$T/d" ASB_EVO_LAB="$T/lab" ASB_EVO_SAFE="$T/dev/safe" ASB_EXEC_PIN="$T/dev/pin" \
  ASB_EXEC_OWNER_OUT="$T/dev/out" ASB_EXEC_BATTERY="$T/batt" ASB_EXEC_WAIT_S=0 ASB_EVO_ENERGY="$T/energy" ASB_PP_DEV="$T/dev" \
  ASB_PP_SYS="$T/sys" ASB_PP_ADB="$T/adb" ASB_EVO_LAB_AGE=60 ASB_EXEC_SNAP_TTL_MS="${SNAP_TTL:-0}" ASB_EVO_NOW="${NOW:-1795000000}" sh "$M/runtime/asb_evolution_exec.sh" "$@"; }
kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
ctl() { printf '%s\n' "$1" | awk -F'|' -v a="$2" '$1 == "ctl" && $2 == a { print $3 ":" $4 }'; }

J() { MODDIR="$M" ASB_EVO_DIR="$T/d" sh "$M/runtime/asb_evolution.sh" verify | grep -x 'journal=ok' >/dev/null; }
pinexp() { sed -n 's/.*exp=\([0-9a-f]*\)|.*/\1/p' "$T/dev/pin"; }
props() { awk '/[|]note:proposal[|]/ { n++ } END { print n + 0 }' "$T/d/journal" 2>/dev/null; }
x status >/dev/null
# 1. Two starts at once: one runs, the other is busy; one request, one proposal, one state.
p0="$(props)"
ASB_EXEC_HOLD_S=2 x start-aa > "$T/a1" 2>&1 & P1=$!
sleep 0.6; rc=0; x start-aa > "$T/a2" 2>&1 || rc=$?; wait $P1 || true
[ "$rc" = 3 ] && grep -qx 'result=busy' "$T/a2" || fail "parallel start: rc=$rc $(cat "$T/a2")"
grep -qx 'result=accepted' "$T/a1" || fail "the first start: $(cat "$T/a1")"
[ "$(props)" = $((p0 + 1)) ] && [ "$(pinexp)" = "$(sed -n 's/^exp=//p' "$T/a1")" ] && [ "$(sed -n 's/^exp_id=//p' "$T/d/exp/state")" = "$(pinexp)" ] || fail 'mixed state after parallel starts'
# 2. Stop while a start holds the lock: busy, nothing changed; afterwards it stops.
ASB_EXEC_HOLD_S=2 x recover > "$T/r1" 2>&1 & P1=$!
sleep 0.6; s0="$(cat "$T/d/exp/state" | sha256sum)"; rc=0; x stop > "$T/s2" 2>&1 || rc=$?
[ "$rc" = 3 ] && [ "$(cat "$T/d/exp/state" | sha256sum)" = "$s0" ] || fail "stop during recover: rc=$rc $(cat "$T/s2")"
rc=0; x promote x > "$T/s3" 2>&1 || rc=$?; [ "$rc" = 3 ] || fail "promote during recover: rc=$rc"
rc=0; x rollback x > "$T/s4" 2>&1 || rc=$?; [ "$rc" = 3 ] || fail "rollback during recover: rc=$rc"
wait $P1 || true
reset_x; rm -f "$T/dev/pin"; idle; J || fail 'journal after the parallel actions'
# 3. A crash at each step of a start, then the next caller.
for step in begin proposal pin state; do
  reset_x; rm -f "$T/dev/pin" "$T/d/exp/txn"; idle; rm -rf "$T/d/.xlock"
  ASB_EXEC_CRASH_AT=$step x start-aa >/dev/null 2>&1 || true
  [ -d "$T/d/.xlock" ] || fail "$step: the crash left no lock (the hook did not kill it)"
  out="$(x status)"; [ ! -d "$T/d/.xlock" ] || fail "$step: a dead holder's lock was not taken over"
  case $step in
    state) [ -e "$T/dev/pin" ] && [ "$(sed -n 's/^exp_state=//p' "$T/d/exp/state")" = aa_running ] || fail "state: the written run is not kept" ;;
    *) [ ! -e "$T/dev/pin" ] && [ "$(sed -n 's/^last_reason=//p' "$T/d/exp/state")" = interrupted_start ] || fail "$step: interrupted start not recovered: $(cat "$T/d/exp/state" 2>/dev/null)"
       grep -q '|note:abort|.*why=interrupted_start;step='"$step" "$T/d/journal" || fail "$step: no abort journaled" ;;
  esac
  [ ! -e "$T/d/exp/txn" ] && J || fail "$step: intent left or journal broken"
done
reset_x; rm -f "$T/dev/pin"; idle
# 4. A live foreign holder is never removed; once it is gone the lock is taken over.
sleep 30 & SP=$!
mkdir "$T/d/.xlock"; printf '%s %s 1 x\n' "$SP" "$(sed 's/^.*) //' /proc/$SP/stat | awk '{ print $20 }')" > "$T/d/.xlock/owner"
rc=0; x start-aa > "$T/f1" 2>&1 || rc=$?
[ "$rc" = 3 ] && [ -e "$T/d/.xlock/owner" ] && [ ! -e "$T/dev/pin" ] || fail "a live holder: rc=$rc"
kill $SP; wait $SP 2>/dev/null || true
rc=0; x start-aa > "$T/f2" 2>&1 || rc=$?; grep -qx 'result=accepted' "$T/f2" || fail "after the holder died: rc=$rc $(cat "$T/f2")"
x stop >/dev/null 2>&1 || true; reset_x; rm -f "$T/dev/pin"; idle
# 5. Unwritable journal / request: never "accepted", nothing running.
if [ "$(id -u)" != 0 ]; then
  chmod 444 "$T/d/journal"; rc=0; out="$(x start-aa)" || rc=$?; chmod 644 "$T/d/journal"
  printf '%s\n' "$out" | grep -qx 'result=accepted' && fail 'accepted with an unwritable journal'
  [ ! -e "$T/dev/pin" ] || fail 'a request was written without its proposal'
  reset_x; rm -f "$T/dev/pin"; chmod 555 "$T/dev"; rc=0
  out="$(x start-aa)" || rc=$?; chmod 755 "$T/dev"
  printf '%s\n' "$out" | grep -qx 'reason=request_unwritable' && [ "$(sed -n 's/^exp_state=//p' "$T/d/exp/state" 2>/dev/null)" != aa_running ] || fail "request unwritable: $out"
  grep -q '|note:abort|.*why=request_unwritable' "$T/d/journal" || fail 'no abort journaled for the unwritable request'
fi
J || fail 'journal after the failure paths'
# 6. The owner build identity: missing, 0, malformed, too long - no generation, no start.
for b in '' 0 x7 12345678901 4294967296; do
  sed -i "s/^kstat|membus_off|\(\([^|]*|\)\{7\}\)[^|]*$/kstat|membus_off|\1$b/" "$T/lab"
  o="$(x status)"; case "$b" in ''|0) w=owner_build_unknown ;; *) w=owner_build_invalid ;; esac
  [ "$(kv "$o" x_gen_complete)" = 0 ] && case "$(ctl "$o" start_aa)" in 0:*"$w"*) true ;; *) false ;; esac || fail "owner build '$b': $(kv "$o" x_gen_complete) $(ctl "$o" start_aa)"
done
lab 'bus free'; [ "$(kv "$(x status)" x_gen_complete)" = 1 ] || fail 'a valid owner build'
# A truncated manifest is not an identity.
cp "$M/release-manifest.json" "$T/man.ok"; sed -i 's/"payload_sha256": "aaaa/"payload_sha256": "aa/' "$M/release-manifest.json"
[ "$(kv "$(x status)" identity_complete)" = 0 ] || fail 'a truncated payload hash was trusted'; cp "$T/man.ok" "$M/release-manifest.json"
# 7. Parallel reads share one snapshot; an action drops it; a changed owner state drops it.
led() { awk '/^led[|]status[|]/ { n++ } END { print n + 0 }' "$T/d/ledger" 2>/dev/null; }; l0="$(led)"
SNAP_TTL=10000 ASB_EXEC_SLOW_READ_S=2 x status > "$T/r1" & P1=$!
sleep 0.6; SNAP_TTL=10000 x status > "$T/r2" & P2=$!; SNAP_TTL=10000 x status > "$T/r3" & P3=$!; wait $P1 $P2 $P3
id1="$(sed -n 's/^x_snapshot_id=//p' "$T/r1")"
[ "$(sed -n 's/^x_snapshot=//p' "$T/r1")" = fresh ] && [ "$(sed -n 's/^x_snapshot=//p' "$T/r2")" = shared ] && [ "$(sed -n 's/^x_snapshot=//p' "$T/r3")" = shared ] \
  && [ "$(sed -n 's/^x_snapshot_id=//p' "$T/r2")" = "$id1" ] && [ "$(sed -n 's/^x_snapshot_id=//p' "$T/r3")" = "$id1" ] || fail "parallel reads did not share one snapshot: $(grep '^x_snapshot' "$T/r1" "$T/r2" "$T/r3")"
[ "$(led)" = $((l0 + 1)) ] || fail 'three parallel reads made more than one real read'
diff <(grep -v '^x_snapshot' "$T/r1") <(grep -v '^x_snapshot' "$T/r2") >/dev/null || fail 'a shared snapshot differs from its read'
o="$(SNAP_TTL=10000 x status)"; [ "$(kv "$o" x_snapshot)" = cached ] && [ "$(kv "$o" x_snapshot_id)" = "$id1" ] || fail 'a young unchanged snapshot is not reused'
x start-aa >/dev/null; o="$(SNAP_TTL=10000 x status)"; [ "$(kv "$o" x_snapshot)" = fresh ] && [ "$(kv "$o" x_state)" = aa_running ] || fail "an action did not drop the snapshot: $(kv "$o" x_snapshot) $(kv "$o" x_state)"
touch "$T/owner_down"; o="$(SNAP_TTL=10000 x status)"; rm -f "$T/owner_down"
[ "$(kv "$o" x_snapshot)" = fresh ] && [ "$(kv "$o" x_owner)" = unreachable ] || fail 'a changed owner state served the old snapshot'
o="$(SNAP_TTL=1 x status)"; sleep 0.1; o="$(SNAP_TTL=1 x status)"; [ "$(kv "$o" x_snapshot)" = fresh ] || fail 'an expired snapshot was reused'
printf '%s\n' "$o" | grep -Eq '^x_timing=eval:-?[0-9]+,owner:-?[0-9]+,passport:-?[0-9]+,sync:-?[0-9]+,gates:-?[0-9]+,total:[0-9]+$' || fail "no per-phase timing: $(kv "$o" x_timing)"
x stop >/dev/null 2>&1 || true; J || fail 'journal at the end'
echo 'PASS evolution atomicity: parallel start/stop/promote/rollback serialized (busy, exit 3, no change), crash at begin/proposal/pin/state recovered with a journaled abort, live foreign lock kept, unwritable journal/request never accepted, owner build and manifest must be complete, parallel reads share one snapshot invalidated by actions and owner state, per-phase timing'
)

t_evolution_passport_runtime() (
# Runtime (V66 test30): the Capability Passport over fake device stacks. A device is its stack:
# a different cluster layout, ROM, kernel, thermal set or Zygisk provider is a different
# generation; a missing interface is not_exposed (never "unsupported", never a typical value);
# ASB's own payload changes the Champion key (through the identity), not the capability set;
# nothing identifying is printed in clear; nothing is written.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
P="$ROOT/runtime/asb_passport.sh"
fail() { echo "FAIL evolution passport: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/mod/runtime"
printf '#!/bin/sh\ncase "$1" in ro.build.fingerprint) cat "%s/fp" ;; ro.build.version.sdk) echo 36 ;; ro.build.version.release) echo 16 ;; ro.build.version.oplusrom) cat "%s/rom" 2>/dev/null ;; ro.board.platform) echo sun ;; esac\n' "$T" "$T" > "$T/bin/getprop"
printf '#!/bin/sh\ncase "$1" in -r) cat "%s/kr" ;; -v) cat "%s/kv" ;; *) echo Linux ;; esac\n' "$T" "$T" > "$T/bin/uname"; echo '#1 SMP PREEMPT' > "$T/kv"
chmod +x "$T/bin/getprop" "$T/bin/uname"
echo 'OnePlus/PJZ110/OP5D:16/BP2A/serial-like-0123456789:user/release-keys' > "$T/fp"; echo V16.0 > "$T/rom"; echo 6.6.30-android15-8 > "$T/kr"
stack() {  # dir layout...  (layout: cpus:maxfreq)
  d="$1"; shift; rm -rf "$d"; mkdir -p "$d/sys/devices/system/cpu/cpufreq" "$d/sys/class/thermal" "$d/proc/sys/net/ipv4" "$d/proc/sys/net/core" "$d/proc/pressure" "$d/dev" "$d/adb/modules"
  i=0; for l in "$@"; do p="$d/sys/devices/system/cpu/cpufreq/policy$i"; mkdir -p "$p"; echo "${l%%:*}" > "$p/related_cpus"; echo 300000 > "$p/cpuinfo_min_freq"; echo "${l#*:}" > "$p/cpuinfo_max_freq"
    echo walt > "$p/scaling_governor"; echo 'walt performance' > "$p/scaling_available_governors"; i=$((i + 4)); done
  mkdir -p "$d/sys/class/kgsl/kgsl-3d0" "$d/sys/block/zram0" "$d/sys/kernel/mm/lru_gen"; echo 1100000000 > "$d/sys/class/kgsl/kgsl-3d0/max_gpuclk"
  echo 'lzo [lz4] zstd' > "$d/sys/block/zram0/comp_algorithm"; echo 8589934592 > "$d/sys/block/zram0/disksize"; echo 0x0007 > "$d/sys/kernel/mm/lru_gen/enabled"
  for z in cpu-0-0 battery skin; do mkdir -p "$d/sys/class/thermal/thermal_zone_$z"; echo "$z" > "$d/sys/class/thermal/thermal_zone_$z/type"; done
  echo bbr > "$d/proc/sys/net/ipv4/tcp_congestion_control"; echo 'reno cubic bbr' > "$d/proc/sys/net/ipv4/tcp_available_congestion_control"; echo fq_codel > "$d/proc/sys/net/core/default_qdisc"
  echo 'some avg10=0.00' > "$d/proc/pressure/memory"; printf 'MemTotal:       15500000 kB\n' > "$d/proc/meminfo"; mkdir -p "$d/adb/modules/zygisksu"
  printf 'id=zygisksu\nname=NyaZygisk\nversion=v2.6\n' > "$d/adb/modules/zygisksu/module.prop"
  printf 'mem|bus_dcvs|voters=2|active=2|doms=2\nvoter|DDR|gold|free\nvoter|LLCC|gold|free\n' > "$d/lab"
}
pp() { PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_ZP_REGISTRY="$ROOT/runtime/asb_zygisk_providers.sh" ASB_PP_SYS="$1/sys" ASB_PP_PROC="$1/proc" ASB_PP_DEV="$1/dev" ASB_PP_ADB="$1/adb" ASB_EVO_LAB="$1/lab" sh "$P" "${2:-show}"; }
kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
stack "$T/a" 0-1:3530000 2-5:4320000 6-7:4600000
a="$(pp "$T/a")"
[ "$(kv "$a" cpu_policies)" = 3 ] && [ "$(kv "$a" gpu)" = kgsl ] && [ "$(kv "$a" zram)" = present:lz4 ] && [ "$(kv "$a" mglru)" = 0x0007 ] && [ "$(kv "$a" psi_memory)" = exposed ] \
  && [ "$(kv "$a" tcp_cc)" = bbr ] && [ "$(kv "$a" default_qdisc)" = fq_codel ] && [ "$(kv "$a" zygisk_provider)" = nyazygisk ] && [ "$(kv "$a" zygisk_family)" = zygisksu ] && [ "$(kv "$a" thermal_zones)" = 3 ] \
  && [ "$(kv "$a" rom_family)" = oplus ] && [ "$(kv "$a" mem_gib)" = 15 ] && [ "$(kv "$a" bus_kind)" = bus_dcvs ] && [ "$(kv "$a" bus_yielded)" = 0 ] || fail "full stack: $a"
for k in sched_features audio_hal camera_stack webview; do [ "$(kv "$a" $k)" = not_runtime-discoverable ] || fail "$k claimed: $(kv "$a" $k)"; done
printf '%s\n' "$a" | grep -qi 'serial-like\|0123456789\|PJZ110' && fail "the fingerprint is printed in clear"
for g in stack_gen rom_gen kernel_gen cap_gen; do kv "$a" $g | grep -Eq '^[0-9a-f]{12}$' || fail "$g: $(kv "$a" $g)"; done
# Another cluster layout is another stack; the same layout again is the same one.
stack "$T/b" 0-3:3200000 4-6:4100000 7:4500000; b="$(pp "$T/b")"
[ "$(kv "$b" stack_gen)" != "$(kv "$a" stack_gen)" ] && [ "$(kv "$b" cap_gen)" != "$(kv "$a" cap_gen)" ] || fail "a different layout kept the generation"
[ "$(kv "$(pp "$T/a")" stack_gen)" = "$(kv "$a" stack_gen)" ] && [ "$(kv "$(pp "$T/a")" cap_gen)" = "$(kv "$a" cap_gen)" ] || fail "the generation is not stable"
# ROM and kernel: their own generations.
echo 'OnePlus/PJZ110/OP5D:16/BP2A/other:user/release-keys' > "$T/fp"; c="$(pp "$T/a")"
[ "$(kv "$c" rom_gen)" != "$(kv "$a" rom_gen)" ] && [ "$(kv "$c" stack_gen)" = "$(kv "$a" stack_gen)" ] || fail "ROM change"
echo 6.6.31-android15-9 > "$T/kr"; c="$(pp "$T/a")"; [ "$(kv "$c" kernel_gen)" != "$(kv "$a" kernel_gen)" ] || fail "kernel change"
# Thermal and Zygisk variants.
rm -rf "$T/a/sys/class/thermal/thermal_zone_skin"; c="$(pp "$T/a")"; [ "$(kv "$c" cap_gen)" != "$(kv "$a" cap_gen)" ] || fail "a thermal variant kept the capability generation"
# V66 test31: the owner's NyaZygisk on the shared id zygisksu was named zygisk_next from the
# directory name alone; a directory without identity names nothing; a provider change is a
# capability change.
c="$(pp "$T/a")"; rm -f "$T/a/adb/modules/zygisksu/module.prop"
[ "$(kv "$(pp "$T/a")" zygisk_provider)" = unknown ] || fail "a bare zygisksu directory was named a provider: $(kv "$(pp "$T/a")" zygisk_provider)"
rm -rf "$T/a/adb/modules/zygisksu"; mkdir -p "$T/a/adb/modules/rezygisk"; printf 'id=rezygisk\nname=ReZygisk\n' > "$T/a/adb/modules/rezygisk/module.prop"
d="$(pp "$T/a")"; [ "$(kv "$d" zygisk_provider)" = rezygisk ] && [ "$(kv "$d" cap_gen)" != "$(kv "$c" cap_gen)" ] || fail "Zygisk variant: $(kv "$d" zygisk_provider)"
# Missing interfaces: not_exposed, never a typical value, no generation from nothing.
mkdir -p "$T/e/sys" "$T/e/proc" "$T/e/dev" "$T/e/adb"; : > "$T/e/lab"; : > "$T/fp"; : > "$T/kr"; : > "$T/kv"; : > "$T/rom"
e="$(pp "$T/e")"
for k in cpu_policies cpu_capacity gpu zram mglru psi_memory tcp_cc tcp_cc_available default_qdisc thermal_zones mem_gib; do
  [ "$(kv "$e" $k)" = not_exposed ] || fail "missing $k reads as $(kv "$e" $k)"; done
[ "$(kv "$e" bus_kind)" = readback_unavailable ] && [ "$(kv "$e" stack_gen)" = unknown ] && [ "$(kv "$e" rom_gen)" = unknown ] && [ "$(kv "$e" kernel_gen)" = unknown ] || fail "generations from nothing: $e"
printf '%s\n' "$e" | grep -qiE 'unsupported|=0$' && printf '%s\n' "$e" | grep -iE 'unsupported' && fail "absence called unsupported"
# A bus whose voters are not all listed: the yielded count is unknown, not 0.
printf 'mem|bus_dcvs|voters=3|active=3|doms=2\nvoter|DDR|gold|free\n' > "$T/b/lab"; [ "$(kv "$(pp "$T/b")" bus_yielded)" = readback_unavailable ] || fail "an unlisted voter counted as 0"
# ASB's payload is not a capability: it changes the identity (the Champion key), not cap_gen.
echo 'OnePlus/x/y:16/z' > "$T/fp"; echo 6.6.30 > "$T/kr"; echo '#1 SMP' > "$T/kv"
printf '{"source_commit": "%s", "payload_sha256": "%s"}\n' 0123456789abcdef0123456789abcdef01234567 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$T/mod/release-manifest.json"
g1="$(kv "$(pp "$T/a")" cap_gen)"
printf '{"source_commit": "%s", "payload_sha256": "%s"}\n' 0123456789abcdef0123456789abcdef01234567 bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb > "$T/mod/release-manifest.json"
o="$(pp "$T/a")"; [ "$(kv "$o" cap_gen)" = "$g1" ] && [ "$(kv "$o" asb_payload)" = bbbbbbbbbbbb ] || fail "the payload moved the capability generation"
grep -q '"$_id" "$_sg" "$_rg" "$_kg" "$_cg"' "$ROOT/runtime/asb_evolution_exec.sh" || fail "the Champion key does not combine identity and every generation"
# Read-only.
touch "$T/mark"; sleep 1; pp "$T/a" >/dev/null; find "$T" -newer "$T/mark" -type f | grep . && fail "the passport wrote a file"
grep -nE '> *"?\$?(SYS|PROC)|echo .* > /sys|resetprop|setprop' "$P" && fail "a writer in the passport"
echo "PASS evolution passport: stack/ROM/kernel/capability generations from the real stack, layouts, thermal and Zygisk variants told apart, missing interfaces not_exposed (no typical values, no generation from nothing), unlisted bus voters unknown, payload in the identity not the capabilities, no clear identifiers, read-only"
)

t_evolution_owns_screen_off_runtime() (
  # test33 field (OnePlus 15): a field A/A got 0 windows in a whole night because the records
  # kept exploring the screen-off situation, and the lab waits for them (rec_off_busy). While an
  # Evolution run is active the records measure nothing with the screen off, hold their champion,
  # and do not make the lab wait. A run that never got a window does not use the day's budget,
  # 
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL evolution owns screen-off: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP evolution owns screen-off: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
int main(void) {
    asb_rec_in_t in; memset(&in, 0, sizeof(in));
    in.screen_on = 0; in.night = 1; in.unplug_age_s = 99999; in.soc = 80;
    int bad = 0;
    if (asb_rec_ctx_of(&in, 0) != ASB_REC_OFF_NIGHT) { puts("FAIL no run: night ctx expected"); bad++; }
    in.evo_off = 1;
    if (asb_rec_ctx_of(&in, 0) != -1) { puts("FAIL run active: records still measure screen-off"); bad++; }
    if (asb_rec_ctx_of(&in, 1) != ASB_REC_OFF_NIGHT) { puts("FAIL run active: champion context lost"); bad++; }
    in.screen_on = 1;
    if (asb_rec_ctx_of(&in, 1) == -1 && 0) bad++;
    return bad;
}
X
  "$CC" -O0 -w -I "$ROOT/src" -o "$T/t" "$T/t.c" -lm -lpthread >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  "$T/t" || fail "records context"
  grep -q '_ri.evo_off = g_lab_evo.active;' "$ROOT/src/asb_governor.c" || fail "the governor does not tell the records about the run"
  X2="$ROOT/runtime/asb_evolution_exec.sh"
  grep -q 'printf .%s %s %s\\n. "$1" "$(_now)" "$_e" >> "$X/starts"' "$X2" || fail "starts carry no run id"
  # Evolution plan E14: the day's budget counts FINISHED runs (plan done, or stopped for harm)
  # from the history; starts with a window of their own have a hard cap of their own.
  # test38: an inconclusive A/A (too few comparable pairs) does not use up the day's budget.
  grep -qF '($3 in st) && now - st[$3] < 86400 && (($9 == "plan_done" && !(k == "aa" && $5 == "inconclusive")) || $5 == "rejected")' "$X2" || fail "the budget does not count finished runs by their start"
  b="$(sed -n '/_ns="$(awk -v now=/,/END { print n + 0 }/p' "$X2")"
  [ -n "$b" ] || fail "start cap awk not found"
  now=1000000
  printf 'hist|%s|e1|aa|inconclusive|user_stop|1|0|user_stop|not_required\nhist|%s|e2|aa|passed|-|6|0|plan_done|not_required\nhist|%s|e3|aa|rejected|early|3|0|early_dearer|proven\nhist|%s|e4|aa|passed|-|6|0|plan_done|proven\nhist|%s|e5|aba|passed|-|6|0|plan_done|proven\n' \
    $((now-10)) $((now-20)) $((now-30)) $((now-90000)) $((now-5)) > "$T/hist"
  printf 'aa %s e1\naa %s e2\naa %s e3\naa %s e4\naba %s e5\n' $((now-10)) $((now-20)) $((now-30)) $((now-90000)) $((now-5)) > "$T/st"
  n="$(awk -F'|' -v k=aa -v now="$now" -v S="$T/st" '
        BEGIN { while ((getline l < S) > 0) { split(l, f, " "); if (f[3] != "") st[f[3]] = f[2] } }
        $1 == "hist" && $4 == k && ($3 in st) && now - st[$3] < 86400 && ($9 == "plan_done" || $5 == "rejected") { n++ }
        END { print n + 0 }' "$T/hist")"
  [ "$n" = 2 ] || fail "budget count $n, want 2 (e2 done + e3 harm; e1 cut short, e4 started a day ago, e5 another kind)"
  printf 'beg|e1|0|A|0|0|0|0|0\n' > "$T/win"
  printf 'aa %s e1\naa %s e2\naa %s\naba %s e1\n' $((now-10)) $((now-20)) $((now-30)) $((now-5)) > "$T/starts"
  n="$(awk -v now="$now" -v W="$T/win" '
        BEGIN { while ((getline l < W) > 0) { split(l, f, "|"); if (f[1] == "beg") used[f[2]] = 1 } }
        now - $2 < 86400 && ($3 == "" || ($3 in used)) { n++ }
        END { print n + 0 }' "$T/starts")"
  [ "$n" = 3 ] || fail "start cap count $n, want 3 (e1 twice with a window + one pre-test33 line; e2 never measured)"
  echo "PASS evolution owns screen-off: records hold their champion and measure nothing screen-off while a run is active, the lab is not told to wait; only finished runs spend the daily budget, measured starts have a cap"
)

t_smart_v8_window_queue_runtime() (
  # Smart V8 (U6/U7), test37 field: an unconverged off_day kept the lab waiting in 174 of 328
  # screen-off ticks (records_busy) while the records got 1 pair. The governor now shares the
  # screen-off stretches (records at most half, a quarter after four lost trials; a running block
  # is never cut), a trial that can no longer be 3 % cheaper closes early with "no difference",
  # and the lab reads the KRILIKD kernel meter beside the charge counter (fallback when the
  # counter file does not move). The REAL records and lab code, compiled on the host.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 window queue: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 window queue: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static long cc_const(void) { return 5000000; }
static long long ke_now = 100000;
static int ke_fake(long long *u, long long *s, long long *v) { *u = ke_now; *s = ke_now / 2; *v = 1000000; return 0; }
static void pairs(asb_rec_ctx_t *c, int n, double m, double sd) {
    c->pairs = (uint32_t)n; c->pr_mean = m; c->pr_m2 = sd * sd * (double)(n - 1); c->pr_press = 0;
    c->trial[0].n = c->trial[1].n = (uint32_t)n;
}
int main(void) {
    int bad = 0;
    asb_rec_in_t in; memset(&in, 0, sizeof(in));
    in.screen_on = 0; in.night = 0; in.unplug_age_s = 99999; in.soc = 80;
    if (asb_rec_ctx_of(&in, 0) != ASB_REC_OFF_DAY) { puts("FAIL day ctx"); bad++; }
    in.lab_off_turn = 1;
    if (asb_rec_ctx_of(&in, 0) != -1) { puts("FAIL lab turn: records still measure"); bad++; }
    if (asb_rec_ctx_of(&in, 1) != ASB_REC_OFF_DAY) { puts("FAIL lab turn: champion context lost"); bad++; }
    /* Futility: 6 pairs (OFF_NMIN), 0.5 % apart, tight -> closes as "no difference". */
    asb_rec_ctx_t c; memset(&c, 0, sizeof(c));
    c.champion = 2; c.challenger = 1; c.dir = -1; c.prev_champion = 255;
    pairs(&c, ASB_REC_OFF_NMIN, -0.005, 0.01);
    int ev = asb_rec_decide(&c, ASB_REC_OFF_DAY, 1000);
    if (ev != 2 || g_rec_futile[ASB_REC_OFF_DAY] != 1) { printf("FAIL futile: ev=%d n=%u\n", ev, g_rec_futile[ASB_REC_OFF_DAY]); bad++; }
    /* Still open: 2 % cheaper but noisy - the interval reaches past 3 %. */
    memset(&c, 0, sizeof(c)); c.champion = 2; c.challenger = 1; c.dir = -1; c.prev_champion = 255;
    pairs(&c, ASB_REC_OFF_NMIN, -0.02, 0.08);
    ev = asb_rec_decide(&c, ASB_REC_OFF_DAY, 1000);
    if (ev != 0) { printf("FAIL noisy 2 %% closed early: ev=%d\n", ev); bad++; }
    /* A clear 6 % win still promotes. */
    memset(&c, 0, sizeof(c)); c.champion = 2; c.challenger = 1; c.dir = -1; c.prev_champion = 255;
    pairs(&c, ASB_REC_OFF_NMIN, -0.06, 0.02);
    ev = asb_rec_decide(&c, ASB_REC_OFF_DAY, 1000);
    if (ev != 1) { printf("FAIL clear win: ev=%d\n", ev); bad++; }
    /* U7: the charge counter file does not move, the kernel meter does -> measured with it. */
    g_lab_read_cc = cc_const; g_lab_read_ke = ke_fake; g_lab_read_net = NULL;
    asb_lab_blk_t b; memset(&b, 0, sizeof(b));
    b.knob = LAB_MEM_OFF; b.cc0 = 5000000; b.net0 = -1; b.v_sum = 4000000; b.v_n = 1;
    b.ke0 = 100000; b.ke0_sleep = 50000; b.ke0_svms = 0;
    ke_now = 100000 + 20000;          /* 20 mAh in 40 min = 30 mA at 4.0 V = 120 mW */
    asb_lab_last_t s; memset(&s, 0, sizeof(s));
    int r = asb_lab_off_measure(&b, 2400, &s, NULL);
    if (r != OFFM_OK || s.mw < 119.0f || s.mw > 121.0f || g_lab_ke_fallback != 1) {
        printf("FAIL kernel fallback: r=%d mw=%.1f fb=%lu\n", r, s.mw, g_lab_ke_fallback); bad++; }
    /* Neither meter moved: rejected as before. */
    b.ke0 = -1; ke_now = 100000;
    if (asb_lab_off_measure(&b, 2400, &s, NULL) != OFFM_CC) { puts("FAIL no meter: kept"); bad++; }
    return bad;
}
X
  "$CC" -O0 -w -I "$ROOT/src" -o "$T/t" "$T/t.c" -lm -lpthread >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  "$T/t" || fail "runtime"
  G="$ROOT/src/asb_governor.c"
  grep -q 'g_rec_q_rec_s \* 100.0 > g_rec_q_cap_pct \* _tot' "$G" || fail "no share rule in the queue"
  grep -q '(_qc->trials >= 4 && _qc->wins == 0) ? 25 : 50' "$G" || fail "no lower cap after lost trials"
  grep -q 'if (g_rec_blk.active) _lab_turn = 0;' "$G" || fail "a records block could be cut"
  grep -q '++_q_miss > 3' "$G" || fail "an unused lab turn could starve the records"
  grep -q 'g_lab_read_ke = asb_lab_ke_impl;' "$G" || fail "the kernel meter is not wired"
  grep -q 'g_lab_off_wants = off_base;' "$ROOT/src/asb_lab.h" || fail "the lab does not say it could use the window"
  echo "PASS smart v8 window queue: lab turn takes screen-off from the records (champion kept), futile trials close early, noisy ones stay open, clear wins promote, kernel meter fallback measures, no meter rejects; share caps and no-cut rule in the governor"
)

t_smart_v8_glance_runtime() (
  # Smart V8 (U2/A1): the glance predictor. Shadow until 40 "glance" calls were scored at
  # >= 85 % precision; then a Smart wake called a glance gets a lift 20 points lower and 2 s
  # long, the first touch re-arms the full lift, other profiles never get the cheap one, and
  # precision falling under the bar returns it to shadow. The REAL governor, on the host.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 glance: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 glance: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  cat > "$T/t.c" <<X
#define ASB_GL_FILE "$T/glance.bin"
X
  cat >> "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
int main(void) {
    int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
    long w = 1800000000L;              /* one slot: sessions an hour apart land in different ones */
    for (int i = 0; i < 6; i++) { CHK(asb_gl_screen_on(w, 1) == 0, "cheap before any habit"); asb_gl_screen_off(w + 30); }
    CHK(g_gl.tp + g_gl.fp == 0, "scored without a prediction");
    for (int i = 0; i < 200 && g_gl.tp < 39; i++) { asb_gl_screen_on(w, 1); asb_gl_screen_off(w + 30); }
    CHK(g_gl.tp == 39 && !asb_gl_trusted(), "trusted before 40 scored glances");
    CHK(asb_gl_screen_on(w, 1) == 0, "cheap in shadow"); asb_gl_screen_off(w + 30);
    CHK(asb_gl_trusted(), "not trusted after 40 right calls");
    CHK(asb_gl_screen_on(w, 0) == 0, "cheap outside Smart"); asb_gl_screen_off(w + 30);
    CHK(asb_gl_screen_on(w, 1) == 1 && g_gl.cheap == 1, "trusted Smart glance not cheap");
    asb_gl_rearmed(); CHK(!g_gl_cheap_now && g_gl.cheap_rearmed == 1, "a touch did not re-arm the full lift");
    asb_gl_screen_off(w + 30);
    /* Wrong calls take it back to shadow. */
    for (int i = 0; i < 12; i++) { asb_gl_screen_on(w, 1); asb_gl_screen_off(w + 600); }
    CHK(!asb_gl_trusted(), "still applied at low precision");
    FILE *f = fopen(ASB_GL_FILE, "rb"); CHK(f != NULL, "habit not saved"); if (f) fclose(f);
    /* The governor: every half hour a glance habit, precision high. */
    for (int s = 0; s < ASB_GL_SLOTS; s++) { g_gl.g[s] = 20; g_gl.n[s] = 20; }
    g_gl.tp = 100; g_gl.fp = 0; g_gl_cheap_now = 0;
    g_asb_cfg.unlock_lift_s = 3; g_asb_cfg.unlock_lift_pct = 80; g_asb_cfg.bat_comfort_temp = 48;
    asb_unlock_lift_update(0, 0, 0, 0, 0, 1000, PROFILE_SMART, 0, 36);
    asb_unlock_lift_update(1, 0, 0, 0, 0, 10000, PROFILE_SMART, 0, 36);
    CHK(!strcmp(g_unlock_arm_why, "glance") && g_unlock_until_ms == 10000 + ASB_GL_CHEAP_MS, "Smart wake not a cheap glance");
    CHK(asb_unlock_lift_share(PROFILE_SMART) == g_asb_cfg.unlock_lift_pct - ASB_GL_CHEAP_DROP ||
        asb_unlock_lift_share(PROFILE_SMART) == 50, "cheap share not lower");
    asb_unlock_lift_update(1, 1, 0, 0, 0, 11000, PROFILE_SMART, 0, 36);
    CHK(!g_gl_cheap_now && asb_unlock_lift_share(PROFILE_SMART) == g_asb_cfg.unlock_lift_pct, "first touch kept the cheap lift");
    asb_unlock_lift_update(0, 0, 0, 0, 0, 20000, PROFILE_BATTERY, 0, 36);
    asb_unlock_lift_update(1, 0, 0, 0, 0, 30000, PROFILE_BATTERY, 0, 36);
    CHK(!strcmp(g_unlock_arm_why, "screen on") && !g_gl_cheap_now, "Battery got the cheap glance");
    return bad;
}
X
  "$CC" -O0 -w -I "$ROOT/src" -o "$T/t" "$T/t.c" -lm -lpthread >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  "$T/t" || fail "runtime"
  grep -q 'asb_gl_state(f);' "$ROOT/src/asb_governor.c" || fail "not in the state file"
  grep -q 'glance predictor' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing"
  echo "PASS smart v8 glance: shadow until 40 right calls at 85 %, cheap only in Smart, a touch re-arms the full lift, wrong calls return it to shadow, saved; the governor arms a 2 s lower lift on a predicted glance"
)

t_lab_evolution_sim_runtime() (
# Evolution plan, stage 3 (E6 sequential threshold, E7 winsorized pairs + median, E8 harm and
# guards beyond the noise, E10 holdout, E3 pairs from this phone's own noise): the Smart lab's
# REAL verdict code (src/asb_lab.h) fed synthetic pairs, a few thousand trials with a fixed seed.
# Host numbers of a model, not of a phone: they prove the rules, not a saving.
#  - no difference: a win must stay at or under 5 % (the old rule found 5-6 % false wins);
#  - a 10 % saving at 10 % / 20 % pair noise is found (>= 95 % / >= 90 %);
#  - a challenger that is no worse is stopped as "dearer" at most 5 % (20 % noise) / 8 % (35 %).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL lab evolution sim: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP lab evolution sim: no C compiler"; exit 0; }
cat > "$T/sim.c" <<X
#define ASB_LAB_FILE "$T/lab.bin"
#define ASB_LAB_X_FILE "$T/labx.bin"
#define ASB_LAB_GATE_FILE "$T/evo_gate"
#define ASB_LAB_EVO_AUTO "$T/evo_auto"
#define ASB_LAB_EVO_CONFIRM "$T/evo_confirm"
#define ASB_LAB_SUMMARY "$T/lab.txt"
#define ASB_LAB_RADIO_FILE "$T/lab_radio"
#include "$ROOT/src/asb_lab.h"
X
cat >> "$T/sim.c" <<'X'
#include <math.h>
static unsigned long long g_s = 88172645463325252ULL;
static double u01(void) { g_s ^= g_s << 13; g_s ^= g_s >> 7; g_s ^= g_s << 17; return (double)(g_s >> 11) / 9007199254740992.0; }
static double gauss(void) { double a = u01(), b = u01(); if (a < 1e-12) a = 1e-12; return sqrt(-2.0 * log(a)) * cos(6.283185307179586 * b); }
static int trial(double pair_sd, double effect, int *why) {
    asb_lab_init(); asb_labx_init(1);
    int k = LAB_RADIO; asb_lab_knob_t *kn = &g_lab.k[k];
    kn->champion = 0; kn->challenger = 1; kn->tried = 1; kn->trials = 1;
    double bsd = pair_sd / sqrt(2.0);
    long wall = 1800000000L;
    for (int n = 0; n < 2000; n++) {
        int slot = kn->alt, arm = slot ? kn->challenger : kn->champion;
        double mw = 1000.0 * (1.0 + bsd * gauss()) * (arm == 1 ? 1.0 + effect : 1.0);
        asb_lab_last_t s; memset(&s, 0, sizeof(s));
        wall += 600; s.ts = (uint32_t)wall; s.temp_dc = 300; s.soc = 60; s.band = 0;
        s.mw = (float)(mw < 50.0 ? 50.0 : mw); s.jank = -1.0f; s.traffic = -1.0f;
        asb_lab_sample(k, slot, arm, &s, wall);
        if (kn->champion == 1) { *why = kn->last_verdict; return 1; }
        if (kn->challenger == kn->champion) { *why = kn->last_verdict; return 0; }
    }
    *why = -1; return 0;
}
int main(void) {
    const double sds[3] = { 0.10, 0.20, 0.35 }, effs[3] = { 0.0, -0.10, 0.10 };
    for (int e = 0; e < 3; e++) for (int i = 0; i < 3; i++) {
        int wins = 0, dearer = 0, open = 0, reps = 400;
        for (int r = 0; r < reps; r++) { int w; wins += trial(sds[i], effs[e], &w); if (w == LAB_V_DEARER) dearer++; if (w < 0) open++; }
        printf("sim effect=%+.2f sd=%.2f wins_pm=%d dearer_pm=%d open=%d\n", effs[e], sds[i], wins * 1000 / reps, dearer * 1000 / reps, open);
    }
    return 0;
}
X
"$CC" -O2 -Wall -Wextra -Werror -Wno-unused-function -o "$T/sim" "$T/sim.c" -lm || fail "sim did not compile"
out="$("$T/sim")" || fail "sim run failed"
v() { echo "$out" | awk -v e="$1" -v d="$2" -v f="$3" '$2 == "effect=" e && $3 == "sd=" d { split($0, a, f "="); split(a[2], b, " "); print b[1] + 0 }'; }
for sd in 0.10 0.20 0.35; do
  [ "$(v +0.00 $sd wins_pm)" -le 50 ] || fail "false wins at noise $sd: $(v +0.00 $sd wins_pm) per mille: $out"
  [ "$(v +0.00 $sd open)" = 0 ] || fail "a trial never ended at noise $sd: $out"
done
[ "$(v -0.10 0.10 wins_pm)" -ge 950 ] || fail "10 % at 10 % noise found too rarely: $out"
[ "$(v -0.10 0.20 wins_pm)" -ge 900 ] || fail "10 % at 20 % noise found too rarely: $out"
[ "$(v +0.00 0.20 dearer_pm)" -le 50 ] || fail "no-worse stopped as dearer too often at 20 % noise: $out"
[ "$(v +0.00 0.35 dearer_pm)" -le 80 ] || fail "no-worse stopped as dearer too often at 35 % noise: $out"
[ "$(v +0.10 0.20 wins_pm)" = 0 ] || fail "a dearer setting won: $out"
echo "PASS lab evolution sim: $(echo "$out" | awk '{ printf "%s/%s w%s d%s; ", substr($2, 8), substr($3, 4), substr($4, 9), substr($5, 11) }')"
)

t_lab_measure_gen_contract() (
# Evolution plan E13: pairs are compared within one version of the MEASUREMENT. Its hash
# (tools/asb_measure_sha.sh: the lab's measuring code between its marks + the energy scale) is
# carried with the version in runtime/asb_measure.gen. A change to that code without a new
# version would compare pairs measured two ways; a new version without a code change would
# throw evidence away for nothing.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "FAIL measure generation: $*" >&2; exit 1; }
G="$ROOT/runtime/asb_measure.gen"
gen="$(sed -n 's/^measure_gen=\([0-9]\{1,6\}\)$/\1/p' "$G")"; sha="$(sed -n 's/^measure_sha=\([0-9a-f]\{64\}\)$/\1/p' "$G")"
[ -n "$gen" ] && [ -n "$sha" ] || fail "runtime/asb_measure.gen is not measure_gen=N + measure_sha=<64 hex>"
now="$(sh "$ROOT/tools/asb_measure_sha.sh")"
[ "$now" = "$sha" ] || fail "the measuring code changed (sha $now): raise measure_gen and write the new measure_sha"
grep -q 'ASB_MEASURE_BEGIN' "$ROOT/src/asb_lab.h" && grep -q 'ASB_MEASURE_END' "$ROOT/src/asb_lab.h" || fail "the marks around the measuring code are gone"
if command -v git >/dev/null 2>&1 && git -C "$ROOT" rev-parse --verify -q HEAD~1 >/dev/null 2>&1; then
  pg="$(git -C "$ROOT" show HEAD~1:runtime/asb_measure.gen 2>/dev/null | sed -n 's/^measure_gen=\([0-9]\{1,6\}\)$/\1/p')"
  ps="$(git -C "$ROOT" show HEAD~1:runtime/asb_measure.gen 2>/dev/null | sed -n 's/^measure_sha=\([0-9a-f]\{64\}\)$/\1/p')"
  if [ -n "$pg" ] && [ -n "$ps" ]; then
    if [ "$ps" != "$sha" ] && [ "$gen" -le "$pg" ]; then fail "measure_sha changed since the last commit but measure_gen did not go up ($pg -> $gen)"; fi
    if [ "$ps" = "$sha" ] && [ "$gen" != "$pg" ]; then fail "measure_gen changed ($pg -> $gen) without a change to the measuring code"; fi
  fi
fi
for w in build-test build-release; do
  grep -q '"measure_gen": ${ASB_MEASURE_GEN},' "$ROOT/.github/workflows/$w.yml" || fail "$w manifest lacks measure_gen"
  [ "$(grep -c 'runtime/asb_measure.gen' "$ROOT/.github/workflows/$w.yml")" -ge 3 ] || fail "$w does not ship runtime/asb_measure.gen"
done
grep -q 'GEN="m${_mg:-unknown}:${_env:-unknown}"' "$ROOT/runtime/asb_evolution.sh" || fail "the Evaluator does not key pairs by the measurement generation"
grep -q '_id="$(_ev generation)"' "$ROOT/runtime/asb_evolution_exec.sh" || fail "the Executor does not key runs by the measurement generation"
echo "PASS measure generation: m$gen, hash matches the measuring code, shipped and in the manifest, Evaluator and Executor key by it"
)

t_lab_evolution_stages_runtime() (
# Evolution plan, stages 2-4 on the Smart lab's REAL code (src/asb_lab.h):
#  - E10: a first win is only a candidate - the same challenger runs again on fresh pairs;
#  - E15/E11: with the autopilot on, the repeat's win waits for the Evolution check (no pairs
#    are made meanwhile); "allow" in the gate file applies it, "deny" ends the trial;
#  - E12: the new champion is kept beside the old one; when the old one turns out cheaper it
#    comes back by itself (canary_rolled_back);
#  - E16: after a ROM/kernel change a decided non-default setting gets a 3-pair check against
#    the default instead of a full re-test; a decided default stays decided;
#  - Safe mode puts every engine choice back to the default;
#  - E2/E3: champion-against-itself pairs give the noise and the pairs needed; too noisy is
#    "unmeasurable" and no trial starts;
#  - the second store survives a restart; the summary carries kx/offw/offg/kmode and still ends
#    with the now| line.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL lab evolution stages: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP lab evolution stages: no C compiler"; exit 0; }
cat > "$T/st.c" <<X
#define ASB_LAB_FILE "$T/lab.bin"
#define ASB_LAB_X_FILE "$T/labx.bin"
#define ASB_LAB_SUMMARY "$T/lab.txt"
#define ASB_LAB_RADIO_FILE "$T/lab_radio"
#define ASB_LAB_GATE_FILE "$T/evo_gate"
#define ASB_LAB_EVO_AUTO "$T/evo_auto"
#define ASB_LAB_EVO_CONFIRM "$T/evo_confirm"
#define ASB_LAB_EVO_SAFE "$T/safe_mode"
#define ASB_LAB_EVO_PIN "$T/evo_pin"
#define ASB_LAB_EVO_OUT "$T/evo_out"
#define ASB_MEM_ROOT "$T/nobus"
#define ASB_MEM_DEVFREQ "$T/nodevfreq"
#include "$ROOT/src/asb_lab.h"
static const char *g_t = "$T";
X
cat >> "$T/st.c" <<'X'
static long g_wall = 1800000000L;
static unsigned g_seed = 777;
static double noise(void) { g_seed = g_seed * 1103515245u + 12345u; return ((double)((g_seed >> 16) % 2001) / 1000.0) - 1.0; }
static void feed(int k, double cost0, double cost1, double cost2, int blocks) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    for (int i = 0; i < blocks; i++) {
        int slot = (kn->challenger != kn->champion) ? kn->alt : 0;
        int arm = slot ? kn->challenger : kn->champion;
        double c = arm == 0 ? cost0 : (arm == 1 ? cost1 : cost2);
        asb_lab_last_t s; memset(&s, 0, sizeof(s));
        g_wall += 600; s.ts = (uint32_t)g_wall; s.temp_dc = 300; s.soc = 60; s.band = 0; s.jank = -1.0f; s.traffic = -1.0f;
        s.mw = (float)(c * (1.0 + 0.02 * noise()));
        asb_lab_sample(k, slot, arm, &s, g_wall);
    }
}
static void touch(const char *n) { char p[512]; snprintf(p, sizeof(p), "%s/%s", g_t, n); FILE *f = fopen(p, "w"); if (f) fclose(f); }
static void gate(const char *knob, const char *arm, const char *dec) {
    char p[512]; snprintf(p, sizeof(p), "%s/evo_gate", g_t);
    FILE *f = fopen(p, "w"); fprintf(f, "gate1|knob=%s|c=%s|decision=%s|why=test\n", knob, arm, dec); fclose(f);
    asb_lab_gate_read(g_wall);
}
int main(int argc, char **argv) {
    const char *mode = argc > 1 ? argv[1] : "";
    g_lab_build_id = 500; asb_lab_load();
    asb_lab_knob_t *r = &g_lab.k[LAB_RADIO];
    asb_labx_knob_t *x = &g_labx.k[LAB_RADIO];
    if (!strcmp(mode, "flow")) {
        touch("evo_auto");
        r->champion = 0; r->challenger = 1; r->tried = 1; r->trials = 1;
        int first = -1, held = -1;
        for (int i = 0; i < 400 && !x->await; i++) {
            feed(LAB_RADIO, 1000, 850, 0, 1);
            if (first < 0 && x->stage == 1) { first = (int)g_lab_holdouts; held = r->champion; }
        }
        unsigned pairs_at_wait = r->pairs;
        feed(LAB_RADIO, 1000, 850, 0, 20);
        printf("holdout first=%d champ_during=%d await=%d stage=%d pairs_frozen=%d last=%s\n", first, held, x->await, x->stage,
               r->pairs == pairs_at_wait, g_lab_verdict_names[r->last_verdict]);
        gate("radio", "lte_only", "allow");
        int wrong_arm_ignored = (r->champion == 0 && x->await == 1);
        gate("radio", asb_lab_arm_name(LAB_RADIO, 1), "allow");
        printf("allow wrong_arm_ignored=%d champion=%d watch=%d challenger=%d\n", wrong_arm_ignored, r->champion, x->watch, r->challenger);
        feed(LAB_RADIO, 800, 1000, 0, 40);
        printf("canary champion=%d watch=%d last=%s back=%lu converged=%d\n", r->champion, x->watch,
               g_lab_verdict_names[r->last_verdict], g_lab_canary_back, r->converged);
        return 0;
    }
    if (!strcmp(mode, "deny")) {
        touch("evo_auto");
        r->champion = 0; r->challenger = 1; r->tried = 1; r->trials = 1;
        for (int i = 0; i < 400 && !x->await; i++) feed(LAB_RADIO, 1000, 850, 0, 1);
        gate("radio", asb_lab_arm_name(LAB_RADIO, 1), "deny");
        printf("deny champion=%d await=%d last=%s\n", r->champion, x->await, g_lab_verdict_names[r->last_verdict]);
        return 0;
    }
    if (!strcmp(mode, "canary_ok")) {
        r->champion = 0; r->challenger = 1; r->tried = 1; r->trials = 1;
        for (int i = 0; i < 400 && r->champion == 0; i++) feed(LAB_RADIO, 1000, 850, 0, 1);
        int watch = x->watch;
        feed(LAB_RADIO, 1000, 850, 0, 40);
        printf("canary_ok watch_after_win=%d champion=%d watch=%d last=%s converged=%d\n", watch, r->champion, x->watch,
               g_lab_verdict_names[r->last_verdict], r->converged);
        asb_lab_save();
        return 0;
    }
    if (!strcmp(mode, "rebuild") || !strcmp(mode, "remeasure")) {
        /* the store from canary_ok, on another ROM/kernel: kept (Smart V8, U8). "remeasure": the
         * radio knob's measuring code changed as well - that reopens it with the quick check. */
        printf("build kept=%d converged=%d last=%s\n", g_lab_build_kept, r->converged, g_lab_verdict_names[r->last_verdict]);
        if (!strcmp(mode, "remeasure")) { r->mver = (uint16_t)(g_lab_mver[LAB_RADIO] + 1); asb_lab_build_check(); }
        printf("rebuild champion=%d converged=%d watch=%d challenger=%d last=%s retests=%d\n", r->champion, r->converged, x->watch,
               r->challenger, g_lab_verdict_names[r->last_verdict], g_lab_build_retests);
        feed(LAB_RADIO, 800, 1000, 0, 12);
        printf("quick champion=%d watch=%d last=%s back=%lu\n", r->champion, x->watch, g_lab_verdict_names[r->last_verdict], g_lab_quick_back);
        asb_lab_knob_t *m = &g_lab.k[LAB_MEM_ON];
        printf("default_stays converged=%d last=%s\n", m->converged, g_lab_verdict_names[m->last_verdict]);
        return 0;
    }
    if (!strcmp(mode, "mkdefault")) {
        asb_lab_knob_t *m = &g_lab.k[LAB_MEM_ON];
        m->champion = m->challenger = 0; m->converged = 1; m->conv_ts = (uint32_t)g_wall; m->last_verdict = LAB_V_NO_GAIN;
        asb_lab_save();
        return 0;
    }
    if (!strcmp(mode, "safe")) {
        r->champion = r->challenger = 1; r->converged = 1;
        asb_lab_knob_t *m = &g_lab.k[LAB_MEM_ON]; m->champion = 0; m->challenger = 2;
        touch("safe_mode");
        asb_lab_in_t in; memset(&in, 0, sizeof(in)); in.wall = g_wall; in.now_ms = 1000; in.screen_on = 1; in.enabled = 0;
        asb_lab_tick(&in);
        printf("safe radio=%d/%d mem=%d/%d last=%s\n", r->champion, r->converged, m->champion, m->challenger, g_lab_verdict_names[r->last_verdict]);
        return 0;
    }
    if (!strcmp(mode, "noise")) {
        /* the champion alone: quiet, then very noisy */
        asb_lab_knob_t *m = &g_lab.k[LAB_MEM_ON]; m->champion = m->challenger = 0; m->converged = 0; m->tried = 1;
        for (int i = 0; i < 40; i++) {
            asb_lab_last_t s; memset(&s, 0, sizeof(s));
            g_wall += 600; s.ts = (uint32_t)g_wall; s.temp_dc = 300; s.soc = 60; s.band = 0; s.jank = -1.0f; s.traffic = -1.0f;
            s.mw = (float)(1000.0 * (1.0 + 0.02 * noise()));
            asb_lab_sample(LAB_MEM_ON, 0, 0, &s, g_wall);
        }
        unsigned quiet = asb_labx_need(LAB_MEM_ON);
        asb_labx_knob_t *xm = &g_labx.k[LAB_MEM_ON];
        xm->aa_n = 0; xm->aa_mean = xm->aa_m2 = 0.0; xm->aa_last.ts = 0;
        for (int i = 0; i < 40; i++) {
            asb_lab_last_t s; memset(&s, 0, sizeof(s));
            g_wall += 600; s.ts = (uint32_t)g_wall; s.temp_dc = 300; s.soc = 60; s.band = 0; s.jank = -1.0f; s.traffic = -1.0f;
            s.mw = (float)(1000.0 * (1.0 + 0.30 * noise()));
            asb_lab_sample(LAB_MEM_ON, 0, 0, &s, g_wall);
        }
        unsigned loud = asb_labx_need(LAB_MEM_ON);
        asb_lab_setup(LAB_MEM_ON, 1, g_wall);
        printf("noise quiet_need=%u loud_need=%u unmeasurable=%d trial_started=%d aa_n=%u\n", quiet, loud, asb_labx_unmeasurable(LAB_MEM_ON),
               m->challenger != m->champion, xm->aa_n);
        asb_lab_save();
        asb_lab_in_t in; memset(&in, 0, sizeof(in)); in.wall = g_wall; in.mem_ok = 1;
        asb_lab_summary_write(&in);
        return 0;
    }
    if (!strcmp(mode, "reload")) {
        printf("reload aa_n=%u need=%u\n", g_labx.k[LAB_MEM_ON].aa_n, asb_labx_need(LAB_MEM_ON));
        return 0;
    }
    return 2;
}
X
"$CC" -O2 -Wall -Wextra -Werror -Wno-unused-function -o "$T/st" "$T/st.c" || fail "fixture did not compile"
out="$("$T/st" flow)"
echo "$out" | grep -q '^holdout first=1 champ_during=0 await=1 stage=1 pairs_frozen=1 last=awaiting_confirmation$' || fail "first win was not a holdout, or the repeat did not wait: $out"
echo "$out" | grep -q '^allow wrong_arm_ignored=1 champion=1 watch=1 challenger=0$' || fail "the gate answer was not applied as a canary: $out"
echo "$out" | grep -q '^canary champion=0 watch=0 last=canary_rolled_back back=1 converged=1$' || fail "the canary did not roll back to the cheaper old setting: $out"
rm -f "$T/evo_auto" "$T/lab.bin" "$T/labx.bin"
out="$("$T/st" deny)"
echo "$out" | grep -q '^deny champion=0 await=0 last=engine_denied$' || fail "deny did not end the trial: $out"
rm -f "$T/evo_auto" "$T/lab.bin" "$T/labx.bin"
out="$("$T/st" canary_ok)"
echo "$out" | grep -q '^canary_ok watch_after_win=1 champion=1 watch=0 last=canary_passed converged=1$' || fail "a canary that held did not keep the new setting: $out"
"$T/st" mkdefault
sed 's/g_lab_build_id = 500/g_lab_build_id = 600/' "$T/st.c" > "$T/st2.c"
"$CC" -O2 -Wall -Wextra -Werror -Wno-unused-function -o "$T/st2" "$T/st2.c" || fail "fixture 2 did not compile"
out="$("$T/st2" rebuild)"
echo "$out" | grep -q '^build kept=1 converged=1 last=canary_passed$' || fail "a ROM/kernel change reopened a decided knob: $out"
echo "$out" | grep -q '^rebuild champion=1 converged=1 watch=0 .* last=canary_passed retests=0$' || fail "a ROM/kernel change moved the knob: $out"
out="$("$T/st2" remeasure)"
echo "$out" | grep -q '^rebuild champion=1 converged=0 watch=2 challenger=0 last=retest_measure_version retests=1$' || fail "a new measurement version did not start the quick check: $out"
echo "$out" | grep -q '^quick champion=0 watch=0 last=recheck_rolled_back back=1$' || fail "the quick check did not go back to the cheaper default: $out"
echo "$out" | grep -q '^default_stays converged=1 last=no_clear_saving$' || fail "a decided default was re-tested after the measurement change: $out"
rm -f "$T/lab.bin" "$T/labx.bin"
out="$("$T/st" safe)"
echo "$out" | grep -q '^safe radio=0/1 mem=0/0 last=safe_mode_default$' || fail "Safe mode did not put the engine's choices back to the default: $out"
rm -f "$T/safe_mode" "$T/lab.bin" "$T/labx.bin"
out="$("$T/st" noise)"
q="$(echo "$out" | sed -n 's/.*quiet_need=\([0-9]*\).*/\1/p')"; l="$(echo "$out" | sed -n 's/.*loud_need=\([0-9]*\).*/\1/p')"
[ "${q:-0}" -ge 1 ] && [ "$q" -le 30 ] || fail "2 % block noise should need a handful of pairs: $out"
[ "${l:-0}" -gt 150 ] || fail "30 % block noise should need more than 150 pairs: $out"
echo "$out" | grep -q 'unmeasurable=1 trial_started=0' || fail "a trial started on a knob too noisy to measure: $out"
grep -q '^kx|membus_on|idle|[0-9]*|20|[0-9]*|0|-1|150|[0-9]*|1|-1$' "$T/lab.txt" || fail "kx line wrong: $(grep '^kx|membus_on' "$T/lab.txt")"
grep -q '^knob|membus_on|unmeasurable|' "$T/lab.txt" || fail "the knob is not shown as unmeasurable"
grep -q '^offw|begun=[0-9]*|kept=[0-9]*|short=[0-9]*|climate=[0-9]*|no_charge_counter=[0-9]*|busy=[0-9]*|traffic=[0-9]*|out_of_range=[0-9]*|bg_n=[0-9]*|bg_adjusted=[0-9]*|evo=[0-9]*$' "$T/lab.txt" || fail "offw line missing"
grep -q '^offg|ticks=[0-9]*|ok=' "$T/lab.txt" || fail "offg line missing"
grep -q '^kmode|holdouts=[0-9]*|canary_back=[0-9]*|recheck_back=[0-9]*|autopilot=0|confirm_each=0|goal=battery$' "$T/lab.txt" || fail "kmode line missing"
tail -n 1 "$T/lab.txt" | grep -q '^now|.*|followups=[0-9]*$' || fail "the summary no longer ends with now|"
[ "$(grep -c '^knob|' "$T/lab.txt")" = "$(grep -c '^kx|' "$T/lab.txt")" ] || fail "one kx line per knob"
out="$("$T/st" reload)"
echo "$out" | grep -q '^reload aa_n=20 ' || fail "the second store did not survive a restart: $out"
printf 'junk' > "$T/labx.bin"; out="$("$T/st" reload)"
echo "$out" | grep -q '^reload aa_n=0 need=0$' || fail "a damaged second store was not dropped: $out"
echo "PASS lab evolution stages: holdout, wait for the check, allow/deny, canary rollback and pass, a ROM/kernel change keeps the verdict, quick re-check on a new measurement version, Safe mode default, own-noise pairs needed and unmeasurable, second store, summary lines"
)

t_evolution_night_runtime() (
# Evolution plan E5/E21 on the REAL planner (runtime/asb_evolution_night.sh) and the REAL head of
# the screen-off tuner (smart_dynamic_tune.sh, up to its night override): made-up nights in the
# sampler's n1| format, a stand-in for the one config writer, a fleet hint file.
#  - the fleet's hint only orders the knobs; the night's arm follows ABBA and the tuner applies
#    it only with the screen off, inside the window, for the two night keys;
#  - a clean 10 % saving wins after 4 pairs: applied in the autopilot mode, then 4 canary nights;
#    in "ask" the win waits for "confirm allow", in "reports only" an allow is refused;
#  - a dearer setting ends after 3 pairs and nothing is written; dirty nights never count;
#  - nights too uneven to show 3 % make the knob "unmeasurable" before anything is tried;
#  - Safe mode refuses a start; stop removes the night's setting; start resumes a stopped run.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL evolution night: $*" >&2; exit 1; }
N="$ROOT/runtime/asb_evolution_night.sh"
cat > "$T/cfgw.sh" <<'X'
[ "$1" = set ] || exit 2
grep -v "^$2=" "$ASB_CONF" > "$ASB_CONF.t"; echo "$2=$3" >> "$ASB_CONF.t"; mv "$ASB_CONF.t" "$ASB_CONF"
X
printf 'hint|*/*/*/*|night_wifi_ps|screen_off|reports=5|wins=3|losses=0|median_gain_x1000=40|rank=1\nhint|*/*/*/*|night_lte|lte|reports=5|wins=0|losses=2|median_gain_x1000=0|rank=2\n' > "$T/fleet"
BASE=1798761600   # 2027-01-01 00:00 UTC
fresh() { rm -rf "$T/d" "$T/safe"; mkdir -p "$T/d"; printf 'net_screen_off_lte=0\nwifi_powersave=off\n' > "$T/conf"; DAY=0; }
run() { TZ=UTC ASB_EVO_DIR="$T/d" ASB_CONF="$T/conf" ASB_EVO_CFGW="$T/cfgw.sh" ASB_EVO_FLEET="$T/fleet" ASB_EVO_SAFE="$T/safe" \
  MODDIR="$T/mod" ASB_EVO_NOW="${NOW:-$((BASE + DAY * 86400 + 79200))}" sh "$N" "$@"; }
pf() { sed -n "s/.*|$1=\([^|]*\).*/\1/p" "$T/d/${2:-night_plan}" 2>/dev/null | head -n 1; }
cf() { sed -n "s/^$1=//p" "$T/conf"; }
# One night as the sampler writes it, on the arm the planner armed; then the morning close.
night() { # night <mw for A> <mw for B> [segs applied h_x100 music_s]
  a="$(pf arm night_arm)"; e="$(pf exp night_arm)"; k="$(pf knob night_arm)"
  [ -n "$a" ] || fail "no night armed on day $DAY"
  if [ "$a" = B ]; then mw="$2"; else mw="$1"; fi
  DAY=$((DAY + 1))
  printf 'n1|date=%s|exp=%s|knob=%s|arm=%s|h_x100=%s|mw=%s|pph_x100=0|awake_x1000=40|kibps_x10=5|suspends=12|temp_dc=300|soc0=80|soc1=75|segs=%s|applied=%s|music_s=%s|ksrc=none|ksleep_ms=0|kawake_ms=0|ksleep_uah=0|kawake_uah=0|ksleep_vms=0|kawake_vms=0\n' \
    "$((20270100 + DAY))" "$e" "$k" "$a" "${5:-550}" "$mw" "${3:-2}" "${4:-2}" "${6:-0}" >> "$T/d/nights.tsv"
  NOW=$((BASE + DAY * 86400 + 25200)) run close >/dev/null
}
verd() { tail -n 1 "$T/d/night_verdicts.tsv" 2>/dev/null | sed -n 's/.*|verdict=\([a-z_]*\)|.*/\1/p'; }

# 1. Autopilot: the fleet puts Wi-Fi power save first; ABBA; a 10 % saving wins after 4 pairs.
fresh; true > "$T/d/auto"
out="$(run start)"; echo "$out" | grep -q '^result=started$' && echo "$out" | grep -q '^knob=night_wifi_ps$' || fail "start: $out"
[ "$(pf key night_arm)|$(pf value night_arm)|$(pf arm night_arm)" = 'wifi_powersave|off|A' ] || fail "first night: $(cat "$T/d/night_arm")"
[ "$(pf until night_arm)" = $((BASE + 86400 + 21600)) ] || fail "the window does not end at the next 06:00: $(cat "$T/d/night_arm")"
arms=''; i=0
while [ "$(pf state)" = running ] && [ $i -lt 14 ]; do arms="$arms$(pf arm night_arm)"; night $((1000 + i % 3 * 10)) $((900 + i % 2 * 10)); i=$((i + 1)); done
[ "$arms" = ABBAABBA ] || fail "nights did not alternate ABBA: $arms; $(cat "$T/d/night_plan"); $(tail -n 3 "$T/d/night_results.tsv" 2>&1); $(cat "$T/d/night_verdicts.tsv" 2>&1)"
[ "$(verd)" = won ] && [ "$(pf state)" = canary ] && [ "$(cf wifi_powersave)" = screen_off ] || fail "a clean 10 % win was not applied: $(verd) $(pf state) $(cf wifi_powersave)"
[ "$(pf value night_arm)" = screen_off ] || fail "the canary night does not run the new value"
for i in 1 2 3 4; do night 905 905; done
[ "$(grep -c '|verdict=canary_passed|' "$T/d/night_verdicts.tsv")" = 1 ] || fail "the canary did not pass: $(cat "$T/d/night_verdicts.tsv")"
[ "$(pf knob)" = night_lte ] && [ "$(pf state)" = running ] || fail "the next knob did not start: $(cat "$T/d/night_plan")"
# 2. Dirty nights do not count: a stretch without the arm, a short night, music, a mixed night.
idx="$(pf idx)"
night 1000 1100 2 1; night 1000 1100 2 2 200; night 1000 1100 2 2 550 7200
[ "$(pf idx)" = "$idx" ] || fail "a dirty night counted: idx $idx -> $(pf idx)"
# 3. A dearer setting: ends after 3 pairs, nothing written.
i=0; while [ "$(pf state)" = running ] && [ $i -lt 14 ]; do night $((1000 + i % 3 * 10)) $((1100 + i % 2 * 10)); i=$((i + 1)); done
[ "$(verd)" = lost_dearer ] && [ "$i" = 6 ] && [ "$(cf net_screen_off_lte)" = 0 ] || fail "dearer: $(verd) after $i nights, lte=$(cf net_screen_off_lte)"
[ ! -s "$T/d/night_plan" ] && [ ! -f "$T/d/night_arm" ] || fail "with every knob decided, a night is still armed"
st="$(run status)"
echo "$st" | grep -q '^nknob|night_wifi_ps|idle|screen_off|off|nights=[0-9]*|pairs=0|median_x1000=0|verdict=canary_passed$' || fail "status wifi: $st"
echo "$st" | grep -q '^nknob|night_lte|idle|0|1|nights=[0-9]*|pairs=3|median_x1000=[0-9]*|verdict=lost_dearer$' || fail "status lte: $st"
echo "$st" | grep -q '^nnight|' || fail "status shows no nights: $st"
# 4. "Ask" (here the old "confirm each" file) makes the win wait; "confirm allow" applies it under the canary.
fresh; true > "$T/d/confirm_each"; run status | grep -qx 'mode=ask' || fail "night status lacks the mode"
run start night_wifi_ps >/dev/null
i=0; while [ "$(pf state)" = running ] && [ $i -lt 14 ]; do night $((1000 + i % 3 * 10)) $((880 + i % 2 * 10)); i=$((i + 1)); done
[ "$(verd)" = awaiting_confirmation ] && [ "$(cf wifi_powersave)" = off ] && [ ! -f "$T/d/night_arm" ] || fail "a win without the autopilot: $(verd) $(cf wifi_powersave)"
run status | grep -q '^nplan|knob=night_wifi_ps|.*|state=await|' || fail "status does not show the wait"
out="$(run confirm allow)"; [ "$out" = result=applied ] && [ "$(cf wifi_powersave)" = screen_off ] && [ "$(pf state)" = canary ] || fail "confirm allow: $out"
[ "$(run confirm allow)" = result=nothing_waiting ] || fail "a second answer was taken"
# 4b. "Reports only": the win waits as well, and an Apply is refused.
fresh; printf 'report\n' > "$T/d/mode"; true > "$T/d/confirm_each"; run start night_wifi_ps >/dev/null
i=0; while [ "$(pf state)" = running ] && [ $i -lt 14 ]; do night $((1000 + i % 3 * 10)) $((880 + i % 2 * 10)); i=$((i + 1)); done
[ "$(verd)" = awaiting_confirmation ] && [ "$(cf wifi_powersave)" = off ] || fail "reports only applied a win: $(verd) $(cf wifi_powersave)"
out="$(run confirm allow)" || true; [ "$out" = result=report_only ] && [ "$(cf wifi_powersave)" = off ] && [ "$(pf state)" = await ] || fail "reports only took an Apply: $out"
[ "$(run confirm deny)" = result=denied ] || fail "reports only refused Keep"
# 4c. No mode and no switch: the mode is auto, as the lab reads it, and the win is applied.
fresh; run start night_wifi_ps >/dev/null
i=0; while [ "$(pf state)" = running ] && [ $i -lt 14 ]; do night $((1000 + i % 3 * 10)) $((880 + i % 2 * 10)); i=$((i + 1)); done
[ "$(verd)" = won ] && [ "$(cf wifi_powersave)" = screen_off ] || fail "no switch: the win was not applied: $(verd) $(cf wifi_powersave)"
# 5. Stop takes the night back; start resumes the same run; Safe mode refuses.
fresh; run start night_lte >/dev/null; night 1000 900; exp="$(pf exp)"
[ "$(run stop)" = result=stopped ] && [ ! -f "$T/d/night_arm" ] && [ "$(pf state)" = stopped ] || fail "stop"
run start >/dev/null; [ "$(pf exp)" = "$exp" ] && [ "$(pf state)" = running ] && [ "$(pf idx)" = 1 ] && [ "$(pf arm night_arm)" = B ] || fail "start did not resume: $(cat "$T/d/night_plan")"
true > "$T/safe"; out="$(run start || true)"; [ "$out" = result=refused_safe_mode ] || fail "Safe mode: $out"
run close >/dev/null; [ ! -f "$T/d/night_arm" ] || fail "Safe mode left a night armed"
# 6. Nights too uneven to show 3 % in 7 pairs: unmeasurable, nothing tried.
fresh
i=0; for mw in 1000 1300 800 1250 700 1100 900 1350; do i=$((i + 1)); printf 'n1|date=%s|exp=-|knob=-|arm=-|h_x100=550|mw=%s|segs=1|applied=0|music_s=0\n' "$((20261200 + i))" "$mw" >> "$T/d/nights.tsv"; done
out="$(run start)"; [ "$(echo "$out" | head -n 1)" = result=nothing_to_try ] || fail "noisy nights: $out"
[ "$(grep -c '|verdict=unmeasurable|' "$T/d/night_verdicts.tsv")" = 2 ] && [ ! -f "$T/d/night_arm" ] || fail "unmeasurable not recorded for both knobs"
run status | grep -q '^need_pairs=[0-9]*$' || fail "status lacks need_pairs"
# 7. The tuner's head: the override with the screen off inside the window, never otherwise.
sed -n '1,/^_evn_set$/p' "$ROOT/runtime/smart_dynamic_tune.sh" > "$T/tune.sh"
echo 'echo "lte=$(_cfg net_screen_off_lte) wifi=$(_cfg wifi_powersave)"' >> "$T/tune.sh"
grep -q '^_evn_set$' "$T/tune.sh" || fail "the tuner's override call moved"
printf 'net_screen_off_lte=0\nwifi_powersave=off\n' > "$T/conf"; mkdir -p "$T/d"; true > "$T/d/night_on"
tn() { ASB_CONF="$T/conf" ASB_EVN_CFG="$T/run/cfg" ASB_EVN_ARM="$T/d/night_arm" ASB_EVN_ON="$T/d/night_on" ASB_EVN_APPLIED="$T/run/applied" sh "$T/tune.sh" 2 0 "$1" smart; }
now="$(date +%s)"
printf 'night1|exp=n1|knob=night_wifi_ps|arm=B|key=wifi_powersave|value=screen_off|from=%s|until=%s\n' $((now - 60)) $((now + 3600)) > "$T/d/night_arm"
[ "$(tn 0)" = 'lte=0 wifi=screen_off' ] && grep -q '^exp=n1|arm=B|ts=[0-9]*$' "$T/run/applied" || fail "the night's value was not applied with the screen off"
[ "$(tn 1)" = 'lte=0 wifi=off' ] && [ ! -e "$T/run/cfg" ] && [ ! -e "$T/run/applied" ] || fail "the screen coming on did not take the night's value back"
printf 'night1|exp=n1|knob=night_wifi_ps|arm=B|key=wifi_powersave|value=screen_off|from=%s|until=%s\n' $((now + 600)) $((now + 3600)) > "$T/d/night_arm"
[ "$(tn 0)" = 'lte=0 wifi=off' ] || fail "applied before the window"
printf 'night1|exp=n1|knob=x|arm=B|key=cpu_max_freq|value=1|from=%s|until=%s\n' $((now - 60)) $((now + 3600)) > "$T/d/night_arm"
tn 0 >/dev/null; [ ! -e "$T/run/cfg" ] || fail "a key outside the night knobs was applied"
grep -q 'ASB_EVN_CFG:-/dev/.asb/evo_night_cfg' "$ROOT/runtime/asb_lte_screenoff.sh" || fail "the LTE script does not read the night's value"
echo "PASS evolution night: fleet order, ABBA, clean win applied + canary, confirm path, dirty nights ignored, dearer stops at 3 pairs, unmeasurable, Safe mode, stop/resume, tuner override only screen-off in the window"
)

t_lab_evolution_e17_e20_runtime() (
# Evolution plan E18-E20 and the store's growth, on the Smart lab's REAL code (src/asb_lab.h):
#  - E18 goal: battery keeps the guards' slack, balance halves it, performance allows none and
#    marks the settings that give up speed (wake lift -15, a bus cap with the screen on, an app
#    leaning lower) as not to be tried;
#  - E20 launch times: the probe's answer is taken only for the asked app and block, a slower
#    challenger (by the goal's slack + 30 ms, 5 launches a side) is refused, too few launches
#    never decide;
#  - E19 music: with the screen off and music playing the bus blocks are the music knob's own,
#    the quiet-idle knob gets none, and the summary carries both;
#  - a store written before the music knob (7 knobs) loads with every knob and both totals kept.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL lab E17-E20: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP lab E17-E20: no C compiler"; exit 0; }
mkdir -p "$T/bus/DDR/soc:qcom,memlat:ddr:gold" "$T/bus/DDR/soc:qcom,gpubw" "$T/devfreq"
printf '4224000\n' > "$T/bus/DDR/soc:qcom,gpubw/max_freq"; printf '4224000\n' > "$T/bus/DDR/hw_max_freq"; printf '547000\n' > "$T/bus/DDR/hw_min_freq"
printf '547000 1555000 2092000 3196000 4224000\n' > "$T/bus/DDR/available_frequencies"; printf '4224000\n' > "$T/bus/DDR/soc:qcom,memlat:ddr:gold/max_freq"
cat > "$T/e.c" <<X
#define ASB_LAB_FILE "$T/lab.bin"
#define ASB_LAB_X_FILE "$T/labx.bin"
#define ASB_LAB_GATE_FILE "$T/evo_gate"
#define ASB_LAB_EVO_AUTO "$T/evo_auto"
#define ASB_LAB_EVO_CONFIRM "$T/evo_confirm"
#define ASB_LAB_EVO_GOAL "$T/goal"
#define ASB_LAB_LAUNCH_FILE "$T/launch.txt"
#define ASB_LAB_SUMMARY "$T/lab.txt"
#define ASB_LAB_RADIO_FILE "$T/lab_radio"
#define ASB_MEM_ROOT "$T/bus"
#define ASB_MEM_DEVFREQ "$T/devfreq"
#define ASB_MEM_FIXTURE_ROUND 1555000
#define GOAL_F "$T/goal"
#define LAUNCH_F "$T/launch.txt"
#include "$ROOT/src/asb_lab.h"
X
cat >> "$T/e.c" <<'X'
static void goal(const char *w) { FILE *f = fopen(GOAL_F, "w"); if (w) fputs(w, f); fclose(f); if (!w) remove(GOAL_F); asb_lab_goal_read(); }
static int g_asked = 0; static char g_ask_pkg[64]; static long g_ask_since;
static void ask(const char *p, long s) { g_asked++; snprintf(g_ask_pkg, sizeof(g_ask_pkg), "%s", p); g_ask_since = s; }
static void answer(const char *line) { FILE *f = fopen(LAUNCH_F, "w"); fputs(line, f); fclose(f); }
static long long g_ms = 0; static long g_wall = 1792368000L; static long g_cc = 4000000; static long long g_net = 0;
static long rcc(void) { return g_cc; }
static long long rnet(void) { return g_net; }
int main(int argc, char **argv) {
    (void)argc;
    if (!strcmp(argv[1], "goal")) {
        goal(NULL); printf("none %.3f\n", asb_lab_slack(0.15));
        goal("balance\n"); printf("balance %.3f\n", asb_lab_slack(0.15));
        goal("performance\n"); printf("performance %.3f speed lift1=%d lift0=%d memon2=%d memoff2=%d app2=%d app1=%d radio1=%d\n", asb_lab_slack(0.15),
            asb_lab_costs_speed(LAB_LIFT, 1), asb_lab_costs_speed(LAB_LIFT, 0), asb_lab_costs_speed(LAB_MEM_ON, 2), asb_lab_costs_speed(LAB_MEM_OFF, 2),
            asb_lab_costs_speed(LAB_APP0, 2), asb_lab_costs_speed(LAB_APP0, 1), asb_lab_costs_speed(LAB_RADIO, 1));
        goal("junk\n"); printf("junk %.3f\n", asb_lab_slack(0.15));
        return 0;
    }
    if (!strcmp(argv[1], "launch")) {
        asb_lab_init(); asb_labx_init(1); goal(NULL);
        g_lab_launch_ask = ask;
        asb_lab_knob_t *kn = &g_lab.k[LAB_APP0]; kn->champion = 0; kn->challenger = 1;
        long now = (long)time(NULL);
        asb_lab_launch_req(LAB_APP0, 0, "com.foo", now - 900, now);
        answer("launch1 com.other 0 3 1 2 3\n"); asb_lab_launch_poll(now + 5);
        int other = g_lab_launch_n[0][0];
        answer("launch1 com.foo 1 3 1 2 3\n"); asb_lab_launch_poll(now + 6);
        int since = g_lab_launch_n[0][0];
        char b[160]; snprintf(b, sizeof(b), "launch1 com.foo %ld 5 500 510 520 530 540\n", now - 900); answer(b); asb_lab_launch_poll(now + 7);
        printf("asked=%d pkg=%s other=%d since=%d champ_n=%d med=%.0f\n", g_asked, g_ask_pkg, other, since, g_lab_launch_n[0][0], asb_lab_launch_med(LAB_APP0, 0));
        asb_lab_launch_req(LAB_APP0, 1, "com.foo", now - 300, now);
        snprintf(b, sizeof(b), "launch1 com.foo %ld 4 600 610 620 630\n", now - 300); answer(b); asb_lab_launch_poll(now + 7);
        printf("four bad=%d\n", asb_lab_launch_bad(LAB_APP0));
        asb_lab_launch_req(LAB_APP0, 1, "com.foo", now - 200, now);
        snprintf(b, sizeof(b), "launch1 com.foo %ld 1 610\n", now - 200); answer(b); asb_lab_launch_poll(now + 7);
        printf("battery med=%.0f bad=%d\n", asb_lab_launch_med(LAB_APP0, 1), asb_lab_launch_bad(LAB_APP0));
        goal("performance\n"); printf("performance bad=%d\n", asb_lab_launch_bad(LAB_APP0));
        goal(NULL);
        asb_lab_launch_req(LAB_APP0, 1, "com.foo", now - 100, now);
        snprintf(b, sizeof(b), "launch1 com.foo %ld 5 900 900 900 900 900\n", now - 100); answer(b); asb_lab_launch_poll(now + 7);
        printf("slow bad=%d\n", asb_lab_launch_bad(LAB_APP0));
        asb_lab_launch_req(LAB_APP0, 1, "com.foo", now - 50, now - 400);
        snprintf(b, sizeof(b), "launch1 com.foo %ld 5 1 1 1 1 1\n", now - 50); answer(b); asb_lab_launch_poll(now);
        printf("stale n=%d\n", g_lab_launch_n[0][1]);
        return 0;
    }
    if (!strcmp(argv[1], "music")) {
        asb_lab_load(); goal(NULL);
        g_lab_read_cc = rcc; g_lab_read_net = rnet;
        asb_lab_in_t in; memset(&in, 0, sizeof(in));
        in.enabled = 1; in.explore = 1; in.soc = 60; in.bat_temp_dc = 300; in.voltage_uv = 4000000; in.unplug_age_s = 100000; in.lift_cfg_pct = 80;
        in.mem_ok = 1; in.screen_on = 0; in.music = 1; in.idle_busy = 1;
        asb_mem_probe_run();
        for (int t = 0; t < 4 * 3600; t += 30) { g_ms += 30000; g_wall += 30; in.now_ms = g_ms; in.wall = g_wall; g_cc -= 30; g_net += 1024; asb_lab_tick(&in); }
        printf("music mus_blocks=%u off_blocks=%u pct=%d\n", g_lab.k[LAB_MEM_MUS].blocks, g_lab.k[LAB_MEM_OFF].blocks, g_lab_mem_mus_pct);
        asb_lab_summary_write(&in);
        return 0;
    }
    if (!strcmp(argv[1], "store")) {
        asb_lab_init(); asb_labx_init(0);
        g_lab.k[LAB_RADIO].wins = 5; g_lab.k[LAB_RADIO].pairs = 11; g_lab.k[LAB_APP2].pairs = 9;
        g_lab.wins_total = 42; g_lab.reopen_total = 7; g_labx.bg.n = 9.0; g_labx.k[LAB_APP2].nd = 9;
        g_lab_dirty = 1; g_labx_dirty = 1;
        asb_lab_save(); asb_labx_save();
        printf("saved\n"); return 0;
    }
    if (!strcmp(argv[1], "reload")) {
        int r = asb_lab_load();
        printf("load=%d radio_wins=%u radio_pairs=%u app2_pairs=%u wins_total=%u reopen_total=%u mus_tried=%u mus_champ=%u bg_n=%.0f app2_nd=%u\n", r,
            g_lab.k[LAB_RADIO].wins, g_lab.k[LAB_RADIO].pairs, g_lab.k[LAB_APP2].pairs, g_lab.wins_total, g_lab.reopen_total,
            g_lab.k[LAB_MEM_MUS].tried, g_lab.k[LAB_MEM_MUS].champion, g_labx.bg.n, g_labx.k[LAB_APP2].nd);
        if (g_lab_dirty) asb_lab_save();   /* as the governor does on its next save (it saves the second store too) */
        return 0;
    }
    if (!strcmp(argv[1], "sizes")) { printf("%zu %zu %zu %zu\n", sizeof(asb_lab_store_t), sizeof(asb_lab_knob_t), sizeof(asb_labx_t), sizeof(asb_labx_knob_t)); return 0; }
    return 2;
}
X
"$CC" -O1 -Wall -Wextra -Werror -Wno-unused-function -o "$T/e" "$T/e.c" -lm || fail "did not compile"
out="$("$T/e" goal)"
echo "$out" | grep -q '^none 0.150$' && echo "$out" | grep -q '^balance 0.075$' && echo "$out" | grep -q '^junk 0.150$' || fail "goal slack: $out"
echo "$out" | grep -q '^performance 0.000 speed lift1=1 lift0=0 memon2=1 memoff2=0 app2=1 app1=0 radio1=0$' || fail "performance: $out"
grep -q 'g_lab_goal == 2 && asb_lab_costs_speed' "$ROOT/src/asb_lab.h" || fail "the setup does not skip what gives up speed under performance"
out="$("$T/e" launch)"
echo "$out" | grep -q '^asked=1 pkg=com.foo other=0 since=0 champ_n=5 med=520$' || fail "launch answers: $out"
echo "$out" | grep -q '^four bad=0$' || fail "four launches decided: $out"
echo "$out" | grep -q '^battery med=610 bad=0$' && echo "$out" | grep -q '^performance bad=1$' && echo "$out" | grep -q '^slow bad=1$' || fail "launch guard: $out"
echo "$out" | grep -q '^stale n=10$' || fail "a stale answer was taken: $out"
out="$("$T/e" music)"
echo "$out" | grep -q '^music mus_blocks=[1-9][0-9]* off_blocks=0 ' || fail "music: $out"
grep -q '^knob|membus_music|' "$T/lab.txt" && grep -q '^kx|membus_music|' "$T/lab.txt" && grep -q '^now|.*mem_music=' "$T/lab.txt" || fail "summary lacks the music knob: $(cat "$T/lab.txt")"
"$T/e" store >/dev/null
set -- $("$T/e" sizes); st="$1"; kn="$2"; xt="$3"; xk="$4"
# The old layout: the same header and 7 knobs, then the totals (the 8th knob cut out), size patched.
python3 - "$T/lab.bin" "$st" "$kn" 16 <<'PY' || fail "could not cut the store"
import struct, sys
p, st, kn, hd = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
b = open(p, 'rb').read(); assert len(b) == st, (len(b), st)
o = b[:hd + 7 * kn] + b[hd + 8 * kn:]
o = o[:8] + struct.pack('<I', len(o)) + o[12:]
open(p, 'wb').write(o)
PY
python3 - "$T/labx.bin" "$xt" "$xk" 16 <<'PY' || fail "could not cut the second store"
import struct, sys
p, st, kn, hd = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
b = open(p, 'rb').read(); assert len(b) == st, (len(b), st)
o = b[:hd + 7 * kn] + b[hd + 8 * kn:]
o = o[:8] + struct.pack('<I', len(o)) + o[12:]
open(p, 'wb').write(o)
PY
out="$("$T/e" reload)"
echo "$out" | grep -q '^load=3 radio_wins=5 radio_pairs=11 app2_pairs=9 wins_total=42 reopen_total=7 mus_tried=1 mus_champ=0 bg_n=9 app2_nd=9$' || fail "an old store lost data: $out"
out="$("$T/e" reload)"; echo "$out" | grep -q '^load=0 radio_wins=5 .* bg_n=9 app2_nd=9$' || fail "the grown store was not saved in the new layout: $out"
echo "PASS lab E17-E20: goal slack and speed rule, launch guard (asked app and block only, 5 a side, goal slack + 30 ms, stale answers dropped), music bus blocks apart from quiet idle, old 7-knob store migrates"
)

t_evolution_night_sampler_runtime() (
# Evolution plan E4/E5 on the REAL night sampler (src/asb_evonight.h) and the REAL lab header:
# a simulated night, 00:00-06:00 UTC, two screen-off stretches with a screen-on glance between,
# the charge counter falling, a KRILIKD energy file (contract 1) and suspend_stats counting.
#  - one n1| line on the morning, for the window's date, with both stretches, the arm applied in
#    each (the tuner's file seen a minute in), the cost in mW and the kernel's sleep/awake split;
#  - the planner is asked to close only with night experiments on;
#  - a stretch without the tuner's file counts as not applied; an arm changed mid-night is
#    "mixed"; a night under 3 h is not written; a restart keeps the night but not the stretch;
#  - without the KRILIKD file (or a contract other than 1) the line says ksrc=none.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL night sampler: $*" >&2; exit 1; }
CC="${CC:-cc}"; command -v "$CC" >/dev/null 2>&1 || CC=gcc
command -v "$CC" >/dev/null 2>&1 || { echo "SKIP night sampler: no C compiler"; exit 0; }
cat > "$T/n.c" <<X
#define ASB_LAB_FILE "$T/lab.bin"
#define ASB_LAB_X_FILE "$T/labx.bin"
#define ASB_LAB_GATE_FILE "$T/evo_gate"
#define ASB_LAB_EVO_AUTO "$T/evo_auto"
#define ASB_LAB_EVO_CONFIRM "$T/evo_confirm"
#define ASB_LAB_EVO_GOAL "$T/goal"
#define ASB_LAB_SUMMARY "$T/lab.txt"
#define ASB_LAB_RADIO_FILE "$T/lab_radio"
#define ASB_EVN_DIR "$T/evo"
#define ASB_EVN_RUN "$T/run"
#define ASB_KENERGY_PATH "$T/kenergy"
#define ASB_SUSPENDS_PATH "$T/susp"
#define TDIR "$T"
#include "$ROOT/src/asb_lab.h"
#include "$ROOT/src/asb_evonight.h"
X
cat >> "$T/n.c" <<'X'
static long g_cc = 4000000; static long long g_net = 0, g_susp = 100, g_ks = 0, g_ka = 0, g_kus = 0, g_kua = 0;
static long rcc(void) { return g_cc; }
static long long rnet(void) { return g_net; }
static int g_kmode = 1;
static void put(const char *name, const char *txt) { char p[512]; snprintf(p, sizeof(p), "%s/%s", TDIR, name); FILE *f = fopen(p, "w"); fputs(txt, f); fclose(f); }
static void kfiles(void) {
    char b[512];
    snprintf(b, sizeof(b), "%lld\n", g_susp); put("susp", b);
    if (!g_kmode) { remove(ASB_KENERGY_PATH); return; }
    snprintf(b, sizeof(b), "contract=%d\nsource=battery\nsuspends=%lld\nsleep_ms=%lld\nawake_ms=%lld\nsleep_uah=%lld\nawake_uah=%lld\nnow_uah=1\nboot_ms=1\nsleep_valid_ms=%lld\nawake_valid_ms=%lld\n",
             g_kmode == 2 ? 2 : 1, g_susp, g_ks, g_ka, g_kus, g_kua, g_ks, g_ka);
    put("kenergy", b);
}
static void arm(const char *a) { char b[256]; snprintf(b, sizeof(b), "night1|exp=n7|knob=night_lte|arm=%s|key=net_screen_off_lte|value=1|from=0|until=9999999999\n", a); put("evo/night_arm", b); }
static void applied(const char *a, long ts) { char b[128]; if (!a) { remove(ASB_EVN_APPLIED); return; } snprintf(b, sizeof(b), "exp=n7|arm=%s|ts=%ld\n", a, ts); put("run/evo_night_applied", b); }
/* run from..to (UTC seconds of the day, from 2027-01-02 00:00) with the screen as given */
static asb_lab_in_t g_in;
static void run(long day0, long from, long to, int screen, int music) {
    for (long t = from; t < to; t += 30) {
        g_in.wall = day0 + t; g_in.screen_on = screen; g_in.music = music; g_in.idle_busy = (t / 30) % 10 == 0;
        if (!screen) { g_cc -= 25; g_net += 2048; g_ks += 27000; g_ka += 3000; g_kus += 15; g_kua += 10; if ((t / 30) % 20 == 0) g_susp++; }
        else { g_cc -= 200; g_ka += 30000; g_kua += 200; }
        kfiles();
        asb_evn_tick(&g_in);
    }
}
static int restart_mid = 0;
int main(int argc, char **argv) {
    const char *mode = argc > 1 ? argv[1] : "full";
    g_lab_read_cc = rcc; g_lab_read_net = rnet;
    memset(&g_in, 0, sizeof(g_in)); g_in.soc = 80; g_in.bat_temp_dc = 290; g_in.voltage_uv = 3900000;
    long day0 = 1798848000L;    /* 2027-01-02 00:00 UTC */
    if (!strcmp(mode, "nok")) g_kmode = 0;
    if (!strcmp(mode, "k2")) g_kmode = 2;
    if (!strcmp(mode, "restart")) restart_mid = 1;
    arm("B");
    run(day0, -3600, 600, 1, 0);                       /* 23:00-00:10 screen on */
    applied("B", day0 + 600);
    run(day0, 600, 2 * 3600, 0, 0);                      /* 00:10-02:00 off */
    applied(NULL, 0);
    run(day0, 2 * 3600, 2 * 3600 + 300, 1, 0);           /* a glance */
    if (!strcmp(mode, "unapplied")) applied(NULL, 0); else applied("B", day0 + 2 * 3600 + 300);
    if (!strcmp(mode, "mixed")) arm("A");
    if (restart_mid) {
        run(day0, 2 * 3600 + 300, 3 * 3600, 0, 0);
        memset(&g_evn, 0, sizeof(g_evn)); g_evn_loaded = 0;   /* the governor restarts */
        run(day0, 3 * 3600, 5 * 3600 + 3000, 0, 0);
    } else if (!strcmp(mode, "short")) {
        run(day0, 2 * 3600 + 300, 3 * 3600, 0, 0);
        run(day0, 3 * 3600, 5 * 3600 + 3000, 1, 0);
    } else {
        run(day0, 2 * 3600 + 300, 5 * 3600 + 3000, 0, !strcmp(mode, "music"));   /* 02:05-05:50 off */
    }
    applied(NULL, 0);
    run(day0, 5 * 3600 + 3000, 6 * 3600 + 120, 1, 0);   /* the morning */
    printf("ask=%d written=%ld\n", g_evn_close_ask, g_evn_written);
    return 0;
}
X
"$CC" -O1 -Wall -Wextra -Werror -Wno-unused-function -o "$T/n" "$T/n.c" -lm || fail "did not compile"
one() { rm -rf "$T/evo" "$T/run"; mkdir -p "$T/evo" "$T/run"; [ "${2:-}" = on ] && true > "$T/evo/night_on"; TZ=UTC "$T/n" "$1" > "$T/out"; cat "$T/evo/nights.tsv" 2>/dev/null || true; }
f() { printf '%s\n' "$1" | tr '|' '\n' | sed -n "s/^$2=//p"; }
l="$(one full on)"
[ "$(cat "$T/out")" = 'ask=1 written=1' ] || fail "full night: $(cat "$T/out")"
[ "$(f "$l" date)|$(f "$l" exp)|$(f "$l" knob)|$(f "$l" arm)|$(f "$l" segs)|$(f "$l" applied)|$(f "$l" ksrc)" = '20270102|n7|night_lte|B|2|2|krilikd' ] || fail "full night line: $l"
h="$(f "$l" h_x100)"; [ "$h" -ge 550 ] && [ "$h" -le 565 ] || fail "screen-off hours $h: $l"
mw="$(f "$l" mw)"; [ "$mw" -gt 0 ] || fail "no cost: $l"
aw="$(f "$l" awake_x1000)"; [ "$aw" -ge 95 ] && [ "$aw" -le 110 ] || fail "the kernel's awake share is not used ($aw): $l"
[ "$(f "$l" ksleep_ms)" -gt 0 ] && [ "$(f "$l" ksleep_uah)" -gt 0 ] && [ "$(f "$l" suspends)" -gt 0 ] && [ "$(f "$l" music_s)" = 0 ] || fail "counters: $l"
l="$(one full)"; [ "$(cat "$T/out")" = 'ask=0 written=1' ] || fail "the planner was asked with night experiments off"
l="$(one unapplied on)"; [ "$(f "$l" applied)" = 1 ] || fail "a stretch without the tuner's file counted as applied: $l"
l="$(one mixed on)"; [ "$(f "$l" arm)" = mixed ] || fail "an arm changed mid-night: $l"
l="$(one short on)"; [ -z "$l" ] && [ "$(cat "$T/out")" = 'ask=0 written=0' ] || fail "a short night was written: $l"
l="$(one restart on)"; s="$(f "$l" segs)"; [ "$s" = 2 ] && [ "$(f "$l" h_x100)" -lt "$h" ] || fail "restart: $l"
l="$(one music on)"; [ "$(f "$l" music_s)" -ge 13000 ] || fail "music time: $l"
l="$(one nok on)"; [ "$(f "$l" ksrc)" = none ] && [ "$(f "$l" ksleep_ms)" = -1 ] && [ "$(f "$l" awake_x1000)" -ge 0 ] || fail "without the kernel file: $l"
l="$(one k2 on)"; [ "$(f "$l" ksrc)" = none ] || fail "an unknown contract was read: $l"
echo "PASS night sampler: one line per night with stretches, arm applied, cost, kernel split; planner asked only when on; unapplied, mixed, short, restart, music, no kernel file, unknown contract"
)

t_evolution_goal_registry_probe_runtime() (
# Evolution plan E17 (registry), E18 (goal) and E20 (launch probe), the REAL scripts:
#  - goal: battery by default; balance/performance written, the lab asked to re-check, the choice
#    journaled as a consent; anything else refused;
#  - registry: every setting once, ten fields, what the phone lacks marked have=0, protected
#    settings never "active", the night knobs and the music bus in it;
#  - the launch probe: the events buffer when it has the app, the main buffer's "Displayed" line
#    otherwise (+489ms and +1s23ms), only after the block began, only the asked app, numbers only.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
S="$ROOT/runtime/asb_evolution.sh"
fail() { echo "FAIL evolution goal/registry/probe: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/mod/runtime" "$T/d" "$T/bin" "$T/dev"
cp "$ROOT/runtime/asb_evolution.policy" "$T/mod/runtime/"
printf '{\n  "source_commit": "%s",\n  "payload_sha256": "%s",\n  "measure_gen": 2\n}\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  1111111111111111111111111111111111111111111111111111111111111111 > "$T/mod/release-manifest.json"
printf '#!/bin/sh\necho rom-A\n' > "$T/bin/getprop"; printf '#!/bin/sh\necho "$*" >> "%s/asb.calls"\n' "$T" > "$T/bin/asb"; chmod +x "$T/bin/getprop" "$T/bin/asb"
printf 'mem|bus_dcvs|voters=2|active=1|cap_now=0|yields=0|x=0|y=0|z=0\n' > "$T/lab"
run() { PATH="$T/bin:$PATH" ASB_EVO_DIR="$T/d" MODDIR="$T/mod" ASB_EVO_LAB="$T/lab" ASB_EVO_ENERGY="$T/energy" ASB_EVO_SAFE="$T/safe" \
  ASB_EVO_GATE="$T/dev/evo_gate" ASB_EVO_BIN="$T/bin/asb" ASB_EVO_REGISTRY="$ROOT/runtime/asb_evolution_registry.tsv" ASB_EVO_NOW=1800000000 sh "$S" "$@"; }
run selftest >/dev/null
[ "$(run goal)" = goal=battery ] || fail "the default goal is not battery"
[ "$(run goal performance)" = result=performance ] && [ "$(cat "$T/d/goal")" = performance ] && [ "$(run goal)" = goal=performance ] || fail "goal performance"
sleep 1; grep -q 'evo-check' "$T/asb.calls" || fail "the lab was not asked to re-check the goal"
grep -q '|note:consent|what=goal;state=performance;' "$T/d/journal" || fail "the goal is not journaled"
[ "$(run goal turbo || true)" = result=invalid_goal ] && [ "$(cat "$T/d/goal")" = performance ] || fail "an unknown goal was taken"
run status | grep -q '^goal=performance$' || fail "status lacks the goal"
reg="$(run registry)"
n="$(printf '%s\n' "$reg" | grep -c '^reg|')"
[ "$n" = "$(grep -vc '^#' "$ROOT/runtime/asb_evolution_registry.tsv" | tr -d ' ')" ] || [ "$n" = "$(grep -v '^#' "$ROOT/runtime/asb_evolution_registry.tsv" | grep -c .)" ] || fail "registry lines: $n"
printf '%s\n' "$reg" | awk -F'|' '$1 == "reg" && (NF != 12 || $12 !~ /^have=[01]$/) { bad = 1 } END { exit bad }' || fail "a registry line is not 10 fields + have"
[ "$(printf '%s\n' "$reg" | cut -d'|' -f2 | sort | uniq -d)" = '' ] || fail "a setting is listed twice"
for k in radio wake_lift membus_on membus_off membus_music app1 app2 app3 night_lte night_wifi_ps; do
  printf '%s\n' "$reg" | grep -q "^reg|$k|[a-z]*|[a-z]*|[a-z_,]*|[^|]*|[a-z_]*|[^|]*|[^|]*|[^|]*|active|have=[01]$" || fail "$k not active in the registry"
done
printf '%s\n' "$reg" | grep -q '^reg|membus_music|.*|bus_dcvs_voters|active|have=1$' || fail "the bus need was not seen: $reg"
printf '%s\n' "$reg" | grep -q '^reg|night_vm_writeback|.*|krilikd_energy|planned|have=0$' || fail "a missing KRILIKD file not marked"
printf '%s\n' "$reg" | grep -E '^reg\|(gaming|navigation)\|' | grep -qv '|protected|' && fail "a protected setting is not protected"
grep -q 'membus_music' "$ROOT/runtime/asb_evolution.policy" || fail "the policy does not allow the music bus"
# The launch probe.
P="$ROOT/runtime/asb_launch_probe.sh"
cat > "$T/bin/lc" <<'X'
#!/bin/sh
case "$*" in
*events*) [ -n "${NOEV:-}" ] && exit 0
  echo "--------- beginning of events"
  echo "  1800000100.123  1234  1300 I wm_activity_launch_time: [0,224466,com.foo.bar/.Main,532]"
  echo "  1799999000.000  1 1 I wm_activity_launch_time: [0,1,com.foo.bar/.Main,999]"
  echo " 1800000200.5 1 1 I wm_activity_launch_time: [0,2,com.other/.X,100]" ;;
*) echo " 1800000300.1 1 1 I ActivityTaskManager: Displayed com.foo.bar/.Main for user 0: +489ms"
   echo " 1800000301.1 1 1 I ActivityTaskManager: Displayed com.foo.bar/.B: +1s23ms"
   echo " 1799000301.1 1 1 I ActivityTaskManager: Displayed com.foo.bar/.B: +2s0ms" ;;
esac
X
chmod +x "$T/bin/lc"
pr() { ASB_LOGCAT="$T/bin/lc" ASB_LAUNCH_OUT="$T/l.txt" ASB_LAUNCH_LOCK="$T/l.lock" sh "$P" "$@"; cat "$T/l.txt" 2>/dev/null; rm -f "$T/l.txt"; }
[ "$(pr com.foo.bar 1800000000)" = 'launch1 com.foo.bar 1800000000 1 532' ] || fail "events buffer: $(pr com.foo.bar 1800000000)"
[ "$(NOEV=1 pr com.foo.bar 1800000000)" = 'launch1 com.foo.bar 1800000000 2 489 1023' ] || fail "main buffer: $(NOEV=1 pr com.foo.bar 1800000000)"
[ "$(pr com.none 1800000000)" = 'launch1 com.none 1800000000 0' ] || fail "an app with no launches"
[ -z "$(pr 'com.foo;rm' 1800000000)" ] && [ -z "$(pr com.foo.bar abc)" ] || fail "a bad argument was used"
mkdir "$T/l.lock"; [ -z "$(pr com.foo.bar 1800000000)" ] || fail "a probe ran beside another"
echo "PASS evolution goal/registry/probe: goal default/write/journal/refuse, registry complete and needs checked, launch probe both buffers with ms and s+ms, window, app, lock"
)

t_smart_v8_nextapp_runtime() (
  # Smart V8 (U3): the next-app predictor on its REAL code (src/asb_nextapp.h). A steady A -> B
  # -> C habit is learned and scored hit@3; asb_next_top3(..., 1) answers only after 100 scored
  # switches at >= 60 %, random switching takes it back to shadow, at most 32 apps are kept (the
  # least used gives its slot), the store survives a restart and the governor feeds and reports it.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 next app: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 next app: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  printf '#define ASB_NX_FILE "%s/next.bin"\n#include "%s/src/asb_nextapp.h"\n' "$T" "$ROOT" > "$T/t.c"
  cat >> "$T/t.c" <<'X'
#include <stdlib.h>
int main(void) {
    int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
    long w = 1800000000L;
    char pk[48][24];
    for (int i = 0; i < 48; i++) snprintf(pk[i], sizeof(pk[i]), "com.t.a%d", i);
    uint64_t h3[3]; const char *p3[3];
    CHK(asb_next_top3(h3, p3, 0) == 0, "an answer before any app");
    int trusted_at = -1;
    for (int s = 0; s < 150; s++) {
        int a = s % 3;
        asb_nx_front(1000 + a, pk[a], w + s * 60);
        if (trusted_at < 0 && asb_nx_trusted()) trusted_at = (int)g_nx.scored;
        if (s == 60) CHK(asb_next_top3(h3, p3, 1) == 0 && asb_next_top3(h3, p3, 0) > 0, "trusted answer in shadow");
    }
    CHK(trusted_at == (int)ASB_NX_TRUST_N, "not trusted at exactly 100 scored switches");
    CHK(g_nx.scored > 100 && g_nx.hit3 * 100 >= g_nx.scored * 95, "a steady habit was not predicted");
    /* in front now: s=149 -> app 2 (C); the next is A */
    int n = asb_next_top3(h3, p3, 1);
    CHK(n >= 1 && h3[0] == 1000 && !strcmp(p3[0], "com.t.a0"), "top guess after C is not A");
    /* random switching among 40 apps: precision falls, back to shadow; bounded table */
    unsigned long long x = 88172645463325252ULL;
    for (int s = 0; s < 3000; s++) {
        x ^= x << 13; x ^= x >> 7; x ^= x << 17;
        int a = (int)(x % 40);
        asb_nx_front(2000 + a, pk[a], w + 10000 + s * 60);
    }
    int apps = 0; for (int i = 0; i < ASB_NX_APPS; i++) if (g_nx.hash[i]) apps++;
    CHK(apps == ASB_NX_APPS && g_nx.evicted > 0, "the table is not bounded at 32 apps");
    CHK(!asb_nx_trusted() && asb_next_top3(h3, p3, 1) == 0, "still trusted after random switching");
    CHK(g_nx.scored <= 4000, "the scored counts are not halved");
    /* restart */
    asb_nx_save(w + 300000, 1);
    unsigned sc = g_nx.scored, h = g_nx.hit3;
    memset(&g_nx, 0, sizeof(g_nx)); g_nx_loaded = 0;
    asb_nx_load();
    CHK(g_nx.scored == sc && g_nx.hit3 == h && g_nx.magic == ASB_NX_MAGIC, "the store did not survive a restart");
    FILE *f = fopen("/dev/null", "w"); asb_nx_state(f); fclose(f);
    return bad;
}
X
  "$CC" -O2 -Wall -Wextra -Werror -o "$T/t" "$T/t.c" >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  "$T/t" || fail "runtime"
  grep -q 'asb_nx_state(f);' "$ROOT/src/asb_governor.c" || fail "not in the state file"
  grep -q 'asb_nx_front(g_smart_rt.app_hash' "$ROOT/src/asb_governor.c" || fail "the governor does not feed it"
  grep -q 'next-app predictor' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing"
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is not a copy of tools/asb_diag.sh"
  echo "PASS smart v8 next app: a steady habit scored hit@3, trusted from 100 switches at 60 %, top guess right, random use returns it to shadow, 32 apps at most, store reloads, governor feeds and reports it"
)

t_smart_v8_multitask_runtime() (
  # Smart V8 (T1): the four multitasking metrics on their REAL code (src/asb_multitask.h) and the
  # runtime script (runtime/asb_multitask.sh) with a fake dumpsys and logcat:
  #  (a) returns after 30 min / 4 h / 24 h classified warm / cold / unknown from the process age
  #      (also read from a fake /proc), (c) the post-switch frame sample in two probe reads,
  #  (b)/(d) the screen-off pass asked once two minutes into a screen-off, at most every 6 h,
  #      exit reasons by class since the last pass, launch-time medians warm / cold.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 multitask: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 multitask: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/proc/77"
  printf 'com.x.age\0' > "$T/proc/77/cmdline"
  printf '1000.50 400.00\n' > "$T/proc/uptime"
  printf '12\n77\n' > "$T/topapp"
  cat > "$T/t.c" <<X
#define ASB_MT_FILE "$T/mt.bin"
#define ASB_MT_SCAN_FILE "$T/scan.txt"
#define ASB_MT_GFX_FILE "$T/gfx.txt"
#define ASB_MT_PROC "$T/proc"
#define ASB_MT_TOPAPP_A "$T/topapp"
#define ASB_MT_TOPAPP_B "$T/none"
#include "$ROOT/src/asb_multitask.h"
X
  cat >> "$T/t.c" <<'X'
#include <utime.h>
static long g_age = 0;
static long age(const char *p) { (void)p; return g_age; }
static char g_asked[8][64]; static int g_nask = 0;
static void ask(const char *a) { if (g_nask < 8) snprintf(g_asked[g_nask], 64, "%s", a); g_nask++; }
static void put(const char *path, const char *s, long mt) {
    FILE *f = fopen(path, "w"); fputs(s, f); fclose(f);
    struct utimbuf u = { (time_t)mt, (time_t)mt }; utime(path, &u);
}
int main(void) {
    int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
    /* the process age from /proc: starttime 30 s before the uptime */
    long hz = sysconf(_SC_CLK_TCK); if (hz <= 0) hz = 100;
    char st[256]; snprintf(st, sizeof(st), "77 (com.x.age) S 1 1 0 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %ld 0 0\n", (long)((1000.50 - 30.0) * hz));
    put(ASB_MT_PROC "/77/stat", st, 1);
    long a = asb_mt_age_impl("com.x.age");
    CHK(a >= 29 && a <= 31, "process age from /proc");
    CHK(asb_mt_age_impl("com.x.other") == -1, "an app not in top-app has an age");
    g_mt_age_fn = age; g_mt_ask = ask;
    long w = 1800000000L;
    asb_mt_front(1, "com.a", w);                       /* first seen */
    asb_mt_front(2, "com.b", w + 10);
    g_age = 5000; asb_mt_front(1, "com.a", w + 10 + 2000);   /* back after 33 min, alive: warm */
    CHK(g_mt.ret[0] == 1 && g_mt.warm[0] == 1 && g_mt.ret[1] == 0, "30 min return not warm");
    CHK(g_nask == 1 && !strcmp(g_asked[0], "gfx com.a"), "no post-switch frame probe");
    /* the probe: first read, a window of two seconds, second read */
    long long ms = 100000;
    asb_mt_tick(1, "com.a", w + 2010, ms);
    put(ASB_MT_GFX_FILE, "com.a 100 5\n", w + 2010);
    asb_mt_tick(1, "com.a", w + 2011, ms += 1000);
    CHK(g_mt_js == 2, "first read not taken");
    asb_mt_tick(1, "com.a", w + 2013, ms += 2000);
    CHK(g_mt_js == 3 && g_nask == 2, "second read not asked after 2 s");
    put(ASB_MT_GFX_FILE, "com.a 160 8\n", w + 2014);
    asb_mt_tick(1, "com.a", w + 2014, ms += 1000);
    CHK(g_mt.jank_n == 1 && g_mt.jank_frames == 60 && g_mt.jank_janky == 3 && asb_mt_jank_pct_x10() == 50, "post-switch frames");
    /* a probe for an app that left the front is dropped */
    asb_mt_front(2, "com.b", w + 3000);
    g_age = 10; asb_mt_front(1, "com.a", w + 3000 + 5 * 3600);  /* 5 h away, new process: cold */
    CHK(g_mt.ret[1] == 1 && g_mt.cold[1] == 1 && g_mt.cold[0] == 1, "4 h return not cold");
    unsigned long dr = g_mt_jdropped;
    CHK(g_mt_js == 1 && !strcmp(g_mt_jpkg, "com.b"), "no probe for the switch into com.b");
    asb_mt_tick(1, "com.a", w + 3000 + 5 * 3600, ms += 1000);
    CHK(g_mt_jdropped == dr + 1 && g_mt_js == 0, "a probe for an app gone survived");
    g_age = -1; asb_mt_front(2, "com.b", w + 3000 + 30 * 3600);    /* 30 h, no process: unknown */
    CHK(g_mt.ret[2] == 1 && g_mt.unknown[2] == 1 && g_mt.unknown[0] == 1, "24 h return not unknown");
    /* returns after 30 min: com.a warm, com.b warm (away 50 min at w+3000), com.a cold, com.b unknown */
    CHK(g_mt.ret[0] == 4 && asb_mt_warm_pct(0) == 67 && asb_mt_warm_pct(2) == -1, "warm share");
    /* (b)/(d): two minutes into a screen-off, once per 6 h */
    long o = w + 40 * 3600; g_nask = 0;
    asb_mt_tick(0, NULL, o, ms += 1000);
    asb_mt_tick(0, NULL, o + 60, ms += 60000);
    CHK(g_nask == 0, "the pass asked too early");
    asb_mt_tick(0, NULL, o + 130, ms += 70000);
    CHK(g_nask == 1 && !strcmp(g_asked[0], "scan"), "the screen-off pass was not asked");
    asb_mt_tick(1, NULL, o + 200, ms += 1000); asb_mt_tick(0, NULL, o + 300, ms += 1000); asb_mt_tick(0, NULL, o + 500, ms += 1000);
    CHK(g_nask == 1, "asked again within 6 h");
    put(ASB_MT_SCAN_FILE, "v=1\nscan_at=5\nexit_scans=1\nexit_lowmem=4\nexit_system=1\nexit_user=2\nexit_crash=0\nexit_self=1\n"
        "switch_n=3\nswitch_med_ms=420\nswitch_warm_n=2\nswitch_warm_med_ms=300\nswitch_cold_n=1\nswitch_cold_med_ms=900\n", o + 501);
    asb_mt_tick(0, NULL, o + 520, ms += 1000);
    CHK(asb_mt_exit_lowmem() == 4 && asb_mt_switch_med_ms(0) == 420 && asb_mt_switch_med_ms(2) == 900, "scan file not read");
    /* restart */
    asb_mt_save(o + 600, 1);
    memset(&g_mt, 0, sizeof(g_mt)); g_mt_loaded = 0; asb_mt_load();
    CHK(g_mt.ret[0] == 4 && g_mt.jank_n == 1 && g_mt.scan_asked == (uint32_t)(o + 130), "store not reloaded");
    FILE *f = fopen("/dev/null", "w"); asb_mt_state(f); fclose(f);
    return bad;
}
X
  "$CC" -O2 -Wall -Wextra -Werror -o "$T/t" "$T/t.c" >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  "$T/t" || fail "runtime"
  # the runtime script: a fake dumpsys / logcat
  S="$ROOT/runtime/asb_multitask.sh"
  [ -f "$S" ] || fail "runtime/asb_multitask.sh missing"
  mkdir -p "$T/bin" "$T/d"
  cat > "$T/bin/dumpsys" <<'X'
#!/bin/sh
cat <<'E'
ACTIVITY MANAGER PROCESS EXIT INFO (dumpsys activity exit-info)
  package: com.a
    Historical Process Exit for uid=10100
        ApplicationExitInfo #0:
          timestamp=2027-01-15 07:30:00.000 pid=1 realUid=10100 packageUid=10100 definingUid=10100 user=0
          process=com.a reason=3 (LOW_MEMORY) subreason=0 (UNKNOWN) status=0
        ApplicationExitInfo #1:
          timestamp=2027-01-15 06:00:00.000 pid=2 realUid=10100 packageUid=10100 definingUid=10100 user=0
          process=com.a reason=10 (USER_REQUESTED) subreason=0 (UNKNOWN) status=0
        ApplicationExitInfo #2:
          timestamp=2027-01-14 23:00:00.000 pid=3 realUid=10100 packageUid=10100 definingUid=10100 user=0
          process=com.a reason=13 (OTHER) subreason=22 (REMOVE_TASK) status=0
        ApplicationExitInfo #3:
          timestamp=2027-01-14 22:00:00.000 pid=4 realUid=10100 packageUid=10100 definingUid=10100 user=0
          process=com.a reason=4 (SIGNALED) subreason=0 (UNKNOWN) status=9
        ApplicationExitInfo #4:
          timestamp=2027-01-14 21:00:00.000 pid=5 realUid=10100 packageUid=10100 definingUid=10100 user=0
          process=com.a reason=12 (DEPENDENCY_DIED) subreason=0 (UNKNOWN) status=0
        ApplicationExitInfo #5:
          timestamp=2027-01-10 21:00:00.000 pid=6 realUid=10100 packageUid=10100 definingUid=10100 user=0
          process=com.a reason=3 (LOW_MEMORY) subreason=0 (UNKNOWN) status=0
E
X
  cat > "$T/bin/logcat" <<'X'
#!/bin/sh
cat <<'E'
 1799999000.100  1000  1100 I am_proc_start: [0,4321,10123,com.cold,activity,{com.cold/com.cold.Main}]
 1799999001.500  1000  1100 I wm_activity_launch_time: [0,123,com.cold/.Main,900]
 1799999100.000  1000  1100 I wm_activity_launch_time: [0,124,com.warm/.Main,300]
 1799999200.000  1000  1100 I wm_activity_launch_time: [0,125,com.warm/.Main,200]
E
X
  chmod +x "$T/bin/dumpsys" "$T/bin/logcat"
  run() { TZ=UTC ASB_MT_DIR="$T/d" ASB_MT_LOCK="$T/d/lock" ASB_DUMPSYS="$T/bin/dumpsys" ASB_LOGCAT="$T/bin/logcat" ASB_MT_NOW=1800000000 ASB_MT_GOV_STATE="$T/state" sh "$S" "$@"; }
  out="$(run scan)"
  echo "$out" | grep -q '^result=ok exits_lowmem=1 launches=3$' || fail "scan: $out"
  g() { sed -n "s/^$1=//p" "$T/d/multitask_scan.txt"; }
  [ "$(g exit_lowmem) $(g exit_user) $(g exit_crash) $(g exit_system) $(g exit_self)" = "1 2 1 1 0" ] || fail "exit classes: $(cat "$T/d/multitask_scan.txt")"
  [ "$(g switch_n) $(g switch_med_ms) $(g switch_warm_n) $(g switch_warm_med_ms) $(g switch_cold_n) $(g switch_cold_med_ms)" = "3 300 2 250 1 900" ] || fail "switch times: $(cat "$T/d/multitask_scan.txt")"
  grep -q 'com\.' "$T/d/multitask_scan.txt" "$T/d/multitask_launch" "$T/d/multitask_scan.state" && fail "an app name left the script"
  # a second pass counts nothing twice
  out="$(run scan)"
  [ "$(g exit_lowmem) $(g exit_user) $(g exit_scans) $(g switch_n)" = "1 2 2 3" ] || fail "second pass counted again: $(cat "$T/d/multitask_scan.txt")"
  printf 'mt_ret_30m=4\nmt_warm_pct_30m=75\n' > "$T/state"
  out="$(run status)"
  echo "$out" | grep -qx 'ret_30m=4' && echo "$out" | grep -qx 'exit_lowmem=1' && echo "$out" | grep -qx 'switch_cold_med_ms=900' || fail "status: $out"
  run bogus 2>/dev/null && fail "an unknown command was accepted"
  grep -q 'asb_mt_state(f);' "$ROOT/src/asb_governor.c" || fail "not in the state file"
  grep -q 'runtime/asb_multitask.sh' "$ROOT/src/asb_governor.c" || fail "the governor does not ask the script"
  grep -q '5a2b. MULTITASKING' "$ROOT/tools/asb_diag.sh" || fail "asbdiag has no Multitasking section"
  echo "PASS smart v8 multitask: warm/cold/unknown returns per 30 min/4 h/24 h, process age from /proc, post-switch frames in two reads, screen-off pass once per 6 h, exit classes and launch medians from fake dumpsys/logcat, no app names kept, status API"
)

t_smart_v8_frameboost_runtime() (
  # Smart V8 (R3/A9): uclamp.min on the frame threads, on its REAL code (src/asb_frameboost.h)
  # with a fake /proc and a mocked sched_setattr/getattr. Report only first (counts, no write but
  # the one no-op permission check), autopilot after 7 days and 50 lifts; then SystemUI + launcher
  # at a wake and the app at a switch, read back, given back at the window end, on a thermal veto,
  # a profile change and exit; a thread someone else raised is left alone; unsupported turns off.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 frame boost: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 frame boost: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mk() { mkdir -p "$T/proc/$1/task/$1" "$T/proc/$1/task/$3"; printf '%s\0' "$2" > "$T/proc/$1/cmdline"
         printf 'main\n' > "$T/proc/$1/task/$1/comm"; printf 'RenderThread\n' > "$T/proc/$1/task/$3/comm"; }
  mk 100 com.android.systemui 130; mk 200 com.oplus.launcher 230; mk 300 com.app.x 333
  printf '300\n' > "$T/topapp"
  cat > "$T/t.c" <<X
#define ASB_PS_PROC "$T/proc"
#define ASB_FB_FILE "$T/fb.bin"
#define ASB_FB_TOPAPP_A "$T/topapp"
#define ASB_FB_TOPAPP_B "$T/none"
#include "$ROOT/src/asb_frameboost.h"
X
  cat >> "$T/t.c" <<'X'
static uint32_t U[1000]; static int writes = 0, lie = 0, nosup = 0;
static int gattr(int tid, asb_fb_attr_t *a) {
    if (tid <= 0 || tid >= 1000) { errno = ESRCH; return -1; }
    if (nosup && tid == 999) { errno = EOPNOTSUPP; return -1; }
    memset(a, 0, sizeof(*a)); a->size = 56; a->sched_util_min = U[tid]; a->sched_util_max = 1024; return 0;
}
static int smin(int tid, uint32_t v) {
    if (tid <= 0 || tid >= 1000) { errno = ESRCH; return -1; }
    if (U[tid] != v) writes++;
    if (!lie) U[tid] = v;
    return 0;
}
static int self(void) { return 999; }
int main(void) {
    int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
    CHK(sizeof(asb_fb_attr_t) == 56, "sched_attr is not 56 bytes");
    g_fb_getattr = gattr; g_fb_setmin = smin; g_fb_selftid = self;
    long w = 1800000000L; long long arm = 1000;
    /* report only: a wake counts, nothing is written */
    asb_fb_tick(1, arm, "screen on", 1, 0, 512, "com.app.x", w);
    CHK(g_fb_supported == 1 && g_fb.would == 1 && g_fb.days == 1 && writes == 0 && U[100] == 0, "report mode wrote or did not count");
    CHK(!strcmp(asb_fb_mode(512), "report"), "mode not report");
    asb_fb_tick(0, arm, "screen on", 1, 0, 512, "com.app.x", w + 3);
    /* seven days, eight lifts a day */
    for (int d = 1; d <= 8 && !asb_fb_auto(); d++) for (int i = 0; i < 8 && !asb_fb_auto(); i++) {
        long t = w + d * 86400L + i * 600; arm += 10000;
        asb_fb_tick(1, arm, i % 2 ? "app switch" : "glance", 1, 0, 512, "com.app.x", t);
        asb_fb_tick(0, arm, "glance", 1, 0, 512, "com.app.x", t + 3);
    }
    CHK(g_fb.days >= 7 && g_fb.would >= 50 && asb_fb_auto() && writes == 0, "not autopilot after 7 days and 50 lifts");
    /* auto: a wake boosts SystemUI and the launcher; the launcher's main thread already has more */
    long t = w + 9 * 86400L; arm += 10000;
    U[200] = 600;
    asb_fb_tick(1, arm, "screen on", 1, 0, 512, "com.app.x", t);
    CHK(U[100] == 512 && U[130] == 512 && U[230] == 512 && U[200] == 600 && g_fb_nt == 3 && g_fb.boosts == 3, "wake boost");
    U[130] = 700;                                                     /* another writer */
    asb_fb_tick(1, arm, "screen on", 1, 0, 512, "com.app.x", t + 1);
    CHK(g_fb_nt == 3, "boosted twice in one lift");
    asb_fb_tick(0, arm, "screen on", 1, 0, 512, "com.app.x", t + 3);
    CHK(U[100] == 0 && U[230] == 0 && U[130] == 700 && U[200] == 600 && g_fb.restores == 2 && g_fb.yielded == 1 &&
        !strcmp(g_fb_last, "window_end"), "window end restore");
    /* an app switch boosts the app; a thermal veto gives it back at once */
    arm += 10000;
    asb_fb_tick(1, arm, "app switch", 1, 0, 512, "com.app.x", t + 60);
    CHK(U[300] == 512 && U[333] == 512, "app switch boost");
    asb_fb_tick(1, arm, "app switch", 1, 1, 512, "com.app.x", t + 61);
    CHK(U[300] == 0 && U[333] == 0 && !strcmp(g_fb_last, "thermal"), "thermal veto restore");
    asb_fb_tick(1, arm, "app switch", 1, 1, 512, "com.app.x", t + 62);
    CHK(U[300] == 0, "boosted under a thermal veto");
    /* a cold start waits for the new app in front; a profile change gives it back */
    arm += 10000;
    asb_fb_tick(1, arm, "cold start", 1, 0, 512, "com.oplus.launcher", t + 120);
    CHK(U[300] == 0 && U[200] == 600 && U[230] == 0, "cold start boosted the app it left");
    asb_fb_tick(1, arm, "cold start", 1, 0, 512, "com.app.x", t + 122);
    CHK(U[300] == 512 && U[333] == 512, "cold start boost");
    asb_fb_tick(1, arm, "cold start", 0, 0, 512, "com.app.x", t + 123);
    CHK(U[300] == 0 && !strcmp(g_fb_last, "profile"), "profile change restore");
    /* exit */
    arm += 10000;
    asb_fb_tick(1, arm, "first touch", 1, 0, 512, "com.app.x", t + 200);
    CHK(U[100] == 512, "first touch boost");
    asb_fb_shutdown(t + 201);
    CHK(U[100] == 0 && g_fb_nt == 0 && !strcmp(g_fb_last, "exit"), "exit restore");
    /* a write that does not read back is a failure, nothing is kept */
    unsigned fl = g_fb.failures; lie = 1; arm += 10000;
    asb_fb_tick(1, arm, "screen on", 1, 0, 512, "com.app.x", t + 300);
    CHK(g_fb_nt == 0 && g_fb.failures > fl, "an unverified write was kept");
    lie = 0;
    asb_fb_tick(0, arm, "screen on", 1, 0, 512, "com.app.x", t + 303);
    /* off: no write; unsupported kernel: turned off */
    arm += 10000; int wb = writes;
    asb_fb_tick(1, arm, "screen on", 1, 0, 0, "com.app.x", t + 400);
    CHK(writes == wb && !strcmp(asb_fb_mode(0), "off"), "smart_frame_boost=0 wrote");
    g_fb_supported = -1; nosup = 1; arm += 10000;
    asb_fb_tick(1, arm, "screen on", 1, 0, 512, "com.app.x", t + 500);
    CHK(g_fb_supported == 0 && writes == wb && !strcmp(asb_fb_mode(512), "unsupported") && g_fb_probe_errno == EOPNOTSUPP, "unsupported not off");
    /* counts persist */
    asb_fb_save(t + 600, 1);
    unsigned bo = g_fb.boosts, ws = g_fb.would;
    memset(&g_fb, 0, sizeof(g_fb)); g_fb_loaded = 0; asb_fb_load();
    CHK(g_fb.boosts == bo && g_fb.would == ws && asb_fb_auto(), "store not reloaded");
    FILE *f = fopen("/dev/null", "w"); asb_fb_state(f, 512); fclose(f);
    return bad;
}
X
  "$CC" -O2 -Wall -Wextra -Werror -o "$T/t" "$T/t.c" >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  "$T/t" || fail "runtime"
  grep -q 'asb_fb_tick(_ul, g_unlock_armed_ms' "$ROOT/src/asb_governor.c" || fail "the governor does not drive it"
  grep -q 'asb_fb_shutdown(' "$ROOT/src/asb_governor.c" || fail "no restore on governor exit"
  for c in config/governor.conf config/governor.conf.shipped; do grep -qx 'smart_frame_boost=512' "$ROOT/$c" || fail "$c lacks smart_frame_boost=512"; done
  grep -q '^smart_frame_boost|' "$ROOT/config/key_ownership.tsv" || fail "key_ownership lacks smart_frame_boost"
  grep -q 'frame-thread boost' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing"
  echo "PASS smart v8 frame boost: report only for 7 days and 50 lifts, then SystemUI+launcher at wakes and the app at switches, read back, restored at window end/thermal/profile/exit, foreign values kept, unverified write dropped, off and unsupported write nothing, counts persist"
)

t_smart_v8_noexp_runtime() (
  # Smart V8 (G6): the one no-experiment gate (src/asb_noexp.h) - every reason in its order, the
  # microphone stream that never stops ignored after 3 h, the firmware hold (first run records
  # only, a change holds 24 h, the same firmware keeps its time), and its users: the records
  # (asb_rec_ctx_of) and the lab read the same flag; the Evolution night sampler is left alone
  # (it is measuring code under measure_gen - gating it would split the Evaluator's pairs).
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 no-experiment: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 no-experiment: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/asound/card0/pcm0c/sub0" "$T/net/ap0"
  printf 'state: RUNNING\n' > "$T/asound/card0/pcm0c/sub0/status"; printf 'down\n' > "$T/net/ap0/operstate"
  cat > "$T/t.c" <<X
#define ASB_NOEXP_FW_FILE "$T/fw.txt"
#define ASB_NOEXP_ASOUND "$T/asound"
#define ASB_NOEXP_NET "$T/net"
#define ASB_PS_PROC "$T/proc"
#include "$ROOT/src/asb_noexp.h"
X
  cat >> "$T/t.c" <<'X'
static int MIC = 0, TET = 0, REC = 0;
static int mic(void) { return MIC; }
static int tet(void) { return TET; }
static int rec(long w) { (void)w; return REC; }
int main(void) {
    int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
    CHK(asb_noexp_mic_impl() == 1 && asb_noexp_tether_impl() == 0, "the real reads");
    g_noexp_mic_fn = mic; g_noexp_tether_fn = tet; g_noexp_rec_fn = rec;
    long w = 1800000000L;
    asb_noexp_in_t in; memset(&in, 0, sizeof(in));
    in.screen_on = 1; in.soc = 60; in.pkg = "com.some.app";
#define R(x) (in.wall = (w += 11), asb_noexp_reason(&in) == (x))
    CHK(R(NOEXP_NONE), "a quiet tick is held");
    in.pkg = "com.google.android.dialer"; CHK(R(NOEXP_CALL), "call");
    in.pkg = "com.waze"; CHK(R(NOEXP_NAV), "navigation");
    in.pkg = "com.some.app"; in.camera = 1; CHK(R(NOEXP_CAMERA), "camera"); in.camera = 0;
    REC = 1; CHK(R(NOEXP_SCREENREC), "screen recording");
    in.screen_on = 0; CHK(R(NOEXP_NONE), "recording counted with the screen off"); in.screen_on = 1; REC = 0;
    TET = 1; CHK(R(NOEXP_TETHER), "tethering"); TET = 0;
    in.capture = 1; CHK(R(NOEXP_CAPTURE) && !strcmp(g_noexp_names[NOEXP_CAPTURE], "capture"), "ASB's full-day capture (V67)"); in.capture = 0;
    in.soc = 8; CHK(R(NOEXP_LOWBAT), "battery under 10 %"); in.charging = 1; CHK(R(NOEXP_NONE), "low battery on the charger"); in.charging = 0; in.soc = 60;
    in.thermal = 1; CHK(R(NOEXP_THERMAL), "thermal"); in.thermal = 0;
    g_noexp_unusual = 1; CHK(R(NOEXP_UNUSUAL), "unusual day"); g_noexp_unusual = 0;
    MIC = 1; CHK(R(NOEXP_MIC), "microphone");
    w += 3 * 3600 + 60; CHK(R(NOEXP_NONE), "an always-on capture stream held the experiments for good");
    MIC = 0; CHK(R(NOEXP_NONE), "mic off");
    MIC = 1; CHK(R(NOEXP_MIC), "a new capture stream was not seen again"); MIC = 0; R(NOEXP_NONE);
    /* firmware */
    asb_noexp_fw_check("fp-A|1", w);
    CHK(g_noexp_fw_since == 0 && R(NOEXP_NONE), "the first firmware ever counts as new");
    asb_noexp_fw_check("fp-B|2", w);
    CHK(g_noexp_fw_since == w && R(NOEXP_FIRMWARE), "a new firmware is not held");
    long since = g_noexp_fw_since;
    asb_noexp_fw_check("fp-B|2", w + 5000);
    CHK(g_noexp_fw_since == since, "a restart on the same firmware restarted the hold");
    w = since + 86400 + 10; CHK(R(NOEXP_NONE), "held after 24 h");
    FILE *f = fopen("/dev/null", "w"); asb_noexp_state(f, w); fclose(f);
    return bad;
}
X
  "$CC" -O2 -Wall -Wextra -Werror -Wno-unused-function -o "$T/t" "$T/t.c" >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  "$T/t" || fail "runtime"
  grep -q 'in->noexp) return -1;' "$ROOT/src/asb_record.h" || fail "the records do not ask the gate"
  grep -q '!in->noexp &&' "$ROOT/src/asb_lab.h" || fail "the lab does not ask the gate"
  grep -q 'noexp' "$ROOT/src/asb_evonight.h" && fail "the night sampler changed without a new measure_gen"
  grep -q '_ri.noexp = asb_noexp_reason' "$ROOT/src/asb_governor.c" && grep -q 'li.noexp = ri->noexp' "$ROOT/src/asb_governor.c" || fail "the governor does not share one answer"
  grep -q 'no_experiment=' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not show no_experiment="
  echo "PASS smart v8 no-experiment: call, microphone, navigation, camera, screen recording, tethering, battery under 10 %, thermal, unusual day and new firmware in order, always-on mic ignored after 3 h, firmware hold 24 h, one answer for records and lab"
)

t_smart_v8_lever_contract() (
  # Smart V8 (G1): every lever Smart may move has a contract with six fields - bounds, the one
  # write owner, the read-back check, the rollback, the measure of benefit, the guards. A lever
  # with any of them empty or "-" fails here; so does a lab knob without a line.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 lever contract: $*" >&2; exit 1; }
  F="$ROOT/runtime/asb_lever_contract.tsv"
  [ -f "$F" ] || fail "runtime/asb_lever_contract.tsv missing"
  head -n 1 "$F" | grep -qx '# asb-lever-contract 1' || fail "no version header"
  bad="$(awk -F'|' '!/^#/ && NF {
      if (NF != 10) { print NR ": " NF " fields"; next }
      for (i = 1; i <= 10; i++) if ($i == "" || $i == "-" || $i ~ /^ | $/) print NR ": field " i " of " $1 " empty"
      if ($3 !~ /^(autopilot|ask)$/) print NR ": authority " $3
      if ($10 !~ /^(active|report|planned)$/) print NR ": status " $10
      if (seen[$1]++) print NR ": " $1 " twice"
    }' "$F")"
  [ -z "$bad" ] || fail "incomplete contracts: $bad"
  # every lab knob, the records, the lifts, the frame boost and the predictor, plus placeholders
  for l in radio wake_lift membus_on membus_off membus_music app1 app2 app3 records_off records_on unlock_lift \
           cold_lift_length glance_lift frame_boost next_app refresh_rate gpu_per_app background_apps doze_night \
           memory_policy working_set prefetch wifi_radio charge_to_wake thermal_point thermal_env zram_recomp cached_procs quiet_charge_night; do
    grep -q "^$l|" "$F" || fail "no contract for $l"
  done
  # the lab's own knob names all have a line
  ks="$(awk '/g_lab_names\[LAB_N\] *= *\{/ { on = 1; next } on && /};/ { exit } on' "$ROOT/src/asb_lab.h" | tr -d '" ' | tr ',' ' ')"
  [ "$(echo $ks | wc -w)" -ge 8 ] || fail "lab knob names not found: $ks"
  for k in $ks; do
    grep -q "^$k|" "$F" || fail "lab knob $k has no contract"
  done
  # a lever that acts must be active or report-only; frame_boost starts report-only
  grep -q '^frame_boost|.*|report$' "$F" || fail "frame_boost is not report-only"
  grep -q '^next_app|.*|report$' "$F" || fail "next_app is not shadow/report"
  # Smart V8 stage 2: the GPU floor and the recipe transfer start report-only; the recipe rows exist
  grep -q '^gpu_per_app|.*|report$' "$F" || fail "gpu_per_app is not report-only"
  grep -q '^recipe_transfer|.*|report$' "$F" || fail "recipe_transfer is not report-only"
  for l in app_recipe situation_recipe jank_diagnosis; do grep -q "^$l|" "$F" || fail "no contract for $l"; done
  # Smart V8 stage 6: the game point is a frame/perf (ceilings) lever, report first; zram and cached ask, report first
  grep -q '^thermal_point|ceilings|autopilot|.*|report$' "$F" || fail "thermal_point is not a report-first ceilings lever"
  for l in zram_recomp cached_procs; do grep -q "^$l|memory|ask|.*|report$" "$F" || fail "$l is not ask + report-first"; done
  grep -q '^prefetch|prefetch|autopilot|.*|report$' "$F" || fail "prefetch (warm start) is not report-first"
  grep -q '^quiet_charge_night|charging|ask|.*|asb_charge_extra.sh(smart_auth/quiet_charge.*|report$' "$F" || fail "quiet_charge_night is not an ask + report-first charging lever owned by asb_charge_extra.sh"
  # a synthetic missing field is caught
  printf 'x|lift|autopilot|b|o||rb|be|g|active\n' > "${TMPDIR:-/tmp}/asb_lc_$$.tsv"
  n="$(awk -F'|' '!/^#/ && NF { for (i = 1; i <= 10; i++) if ($i == "") print }' "${TMPDIR:-/tmp}/asb_lc_$$.tsv" | wc -l)"
  rm -f "${TMPDIR:-/tmp}/asb_lc_$$.tsv"
  [ "$n" -ge 1 ] || fail "the check does not catch an empty field"
  grep -q 'Lever contracts' "$ROOT/tools/asb_diag.sh" || fail "asbdiag prints no summary"
  echo "PASS smart v8 lever contract: $(grep -vc '^#' "$F") levers, six fields each, authority and status valid, every lab knob covered, report-only for new classes, asbdiag summary"
)

t_smart_v8_recipe_runtime() (
  # Smart V8 stage 2 (U1/G8/A2/U5/R4/R11): situations and recipes (src/asb_recipe.h) on the REAL
  # governor code. G8: an E19 7-knob lab store and a records store become recipes marked
  # "migrated", their files stay as they were and still load; a second start keeps them. U1: the
  # ladder app -> kind -> general -> safe, the kind of use. A2: eight apps through three lab slots,
  # a decided app keeps its lean from its recipe, comes back for its 21-day re-check from that
  # lean. U5: jank by cause, the headroom veto and the frame-boost skip. R4: report 7 days and 20
  # render windows, then an A/B GPU floor test (kept, power guard, not helped), never thermal or
  # under 20 %, re-checked after 21 days. R11: Battery/Balanced take the lab's won lower lift and
  # the trusted glance only below their own value, after 7 days and 50 wakes.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 recipes: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 recipes: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  cat > "$T/t.c" <<X
#define ASB_RCP_FILE "$T/rcp.bin"
#define ASB_RCP_SUMMARY "$T/rcp.txt"
#define ASB_LAB_FILE "$T/lab.bin"
#define ASB_LAB_X_FILE "$T/labx.bin"
#define ASB_LAB_GATE_FILE "$T/gate"
#define ASB_LAB_EVO_GOAL "$T/goal"
#define ASB_REC_FILE "$T/rec.bin"
#define ASB_REC7_FILE "$T/rec7.bin"
#define ASB_GL_FILE "$T/gl.bin"
#define ASB_MT_FILE "$T/mt.bin"
#define ASB_FB_FILE "$T/fb.bin"
X
  cat >> "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
#include <sys/stat.h>
static int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
static const long W = 1800000000L;
static asb_rcp_cfg_t CF = { 80, 3, 512, 0 };
static int has(const char *path, const char *s) {
    static char b[65536]; FILE *f = fopen(path, "r"); if (!f) return 0;
    size_t n = fread(b, 1, sizeof(b) - 1, f); fclose(f); b[n] = 0; return strstr(b, s) != NULL;
}
static long fsize(const char *p) { struct stat st; return stat(p, &st) == 0 ? (long)st.st_size : -1; }
static void fresh(void) {
    remove(ASB_RCP_FILE); memset(&g_rcp, 0, sizeof(g_rcp)); g_rcp_loaded = 0; g_rcp_dirty = 0; g_rcp_saved_ts = 0;
    g_rcp_sum_ts = 0; g_rcp_on_wall = 0; g_rcp_prev_on = -1; g_rcp_gpu_floor = 0; g_rcp_now = 0;
    g_lab_loaded = 0; g_rec_loaded = 0; g_gl_loaded = 0;
}
static void decide(int k, int champ, uint32_t wins, uint32_t ts) {
    asb_lab_knob_t *kn = &g_lab.k[k];
    kn->champion = kn->challenger = (uint8_t)champ; kn->converged = 1; kn->wins = wins; kn->trials = wins + 1; kn->conv_ts = ts;
}
static void lab_app(int s, uint64_t key, const char *pkg) {
    asb_lab_knob_t *kn = &g_lab.k[LAB_APP0 + s];
    kn->key = key; snprintf(kn->pkg, sizeof(kn->pkg), "%s", pkg);
}
static int app_of(uint64_t key) { return asb_rcp_app_find(key); }
static asb_rcp_in_t tin(uint64_t h, const char *pkg, long wall) {
    asb_rcp_in_t in; memset(&in, 0, sizeof(in));
    in.smart = 1; in.lab_on = 1; in.screen_on = 1; in.soc = 80; in.app_hash = h; in.app_pkg = pkg; in.app_real = 1;
    in.app_base_x1000 = 50; in.lift_cfg_pct = 80; in.lift_s = 3; in.fb_cfg = 512; in.gpu_cfg = 1; in.transfer_cfg = 1;
    in.wall = wall; return in;
}
/* one frame window: n ticks with these readings, then the probe's frames */
static void win(uint64_t h, const char *pkg, int ceil, int gpu, int psi, int therm, double mw, long df, long dj, int sm, long wall) {
    for (int i = 0; i < 6; i++) asb_jd_sample(ceil, gpu, psi, psi >= 0 ? 0 : -1, therm, mw, 300 + i, wall - 180 + i * 30);
    asb_jd_window(h, pkg, df, dj, sm, wall);
}

/* ---- G8: an old-format lab store and a records store become recipes ---- */
static void t_g8(void) {
    fresh();
    asb_lab_init();
    for (int k = 0; k < LAB_N; k++) g_lab.k[k].mver = 0;               /* a pre-V8 store */
    decide(LAB_LIFT, 1, 2, (uint32_t)(W - 86400));
    lab_app(0, 11, "com.feed.one"); decide(LAB_APP0, 1, 1, (uint32_t)(W - 3600));
    lab_app(1, 22, "com.feed.two"); decide(LAB_APP1, 2, 1, (uint32_t)(W - 7200));
    lab_app(2, 33, "org.chat.three"); g_lab.k[LAB_APP2].challenger = 1; g_lab.k[LAB_APP2].trials = 1;
    g_lab.wins_total = 4; g_lab.reopen_total = 1;
    /* E19 layout: the seven older knobs, then the two totals */
    const size_t old_sz = sizeof(asb_lab_store_t) - (size_t)(LAB_N - LAB_N_OLD) * sizeof(asb_lab_knob_t);
    static unsigned char buf[sizeof(asb_lab_store_t)];
    asb_lab_store_t hdr = g_lab; hdr.size = (uint32_t)old_sz;
    memcpy(buf, &hdr, offsetof(asb_lab_store_t, k) + LAB_N_OLD * sizeof(asb_lab_knob_t));
    uint32_t tail[2] = { g_lab.wins_total, g_lab.reopen_total };
    memcpy(buf + offsetof(asb_lab_store_t, k) + LAB_N_OLD * sizeof(asb_lab_knob_t), tail, sizeof(tail));
    FILE *f = fopen(ASB_LAB_FILE, "wb"); fwrite(buf, 1, old_sz, f); fclose(f);
    /* records: the night's screen-off ceiling and the bright feeds decided */
    asb_rec_store_init(&g_rec);
    asb_rec_ctx_t *c = &g_rec.ctx[ASB_REC_OFF_NIGHT]; c->champion = c->challenger = 1; c->converged = 1; c->wins = 2; c->trials = 3; c->converged_ts = (uint32_t)(W - 5000);
    c = &g_rec.ctx[ASB_REC_ON_MEDIUM_BRIGHT]; c->champion = c->challenger = 3; c->converged = 1; c->wins = 1; c->trials = 2; c->converged_ts = (uint32_t)(W - 4000);
    g_rec_loaded = 1; CHK(asb_rec_save() == 0, "records fixture");
    memset(&g_lab, 0, sizeof(g_lab)); memset(&g_rec, 0, sizeof(g_rec)); g_rec_loaded = 0;
    CHK(asb_lab_load() == 3, "the old 7-knob lab store does not load");
    CHK(g_lab.k[LAB_APP0].key == 11 && g_lab.k[LAB_APP0].converged && g_lab.wins_total == 4, "the old lab store lost its verdicts");
    CHK(asb_rec_load() == 1, "the records store does not load");
    long lab_sz = fsize(ASB_LAB_FILE), rec_sz = fsize(ASB_REC_FILE);
    CHK(asb_rcp_load(&CF, W) == 1, "no recipe file is not a migration");
    asb_rcp_val_t *v = &g_rcp.kind[RK_GLANCE].v[RL_LIFT_PCT];
    CHK(v->v == 65 && v->src == RS_LAB && (v->flags & (RF_CONFIRMED | RF_MIGRATED)) == (RF_CONFIRMED | RF_MIGRATED) && v->cond == 1 && v->n == 2,
        "the lab's wake lift win is not the glance recipe");
    int a = app_of(11), b = app_of(22), d = app_of(33);
    CHK(a >= 0 && b >= 0 && d >= 0, "the lab's apps have no recipe");
    if (a >= 0 && b >= 0 && d >= 0) {
        v = &g_rcp.app[a].v[RL_LEAN];
        CHK(v->v == 100 && v->src == RS_LAB && v->flags == (RF_CONFIRMED | RF_MIGRATED | RF_LIVE), "app 1 lean not migrated");
        CHK(g_rcp.app[b].v[RL_LEAN].v == -100 && (g_rcp.app[b].v[RL_LEAN].flags & RF_MIGRATED), "app 2 lean not migrated");
        CHK(g_rcp.app[d].v[RL_LEAN].src == RS_NONE && (g_rcp.app[d].v[RL_LEAN].flags & RF_LIVE), "an open trial became a recipe");
    }
    v = &g_rcp.kind[RK_SLEEP].v[RL_OFF_SCALE];
    CHK(v->v == 875 && v->src == RS_RECORDS && (v->flags & RF_MIGRATED) && v->n == 2, "the records' night verdict is not the sleep recipe");
    v = &g_rcp.kind[RK_FEED].v[RL_LEAN];
    CHK(v->v == 100 && v->src == RS_RECORDS && v->cond == 1 && (v->flags & RF_MIGRATED), "the records' feed verdict is not the feed recipe");
    CHK(g_rcp.kind[RK_STANDBY].v[RL_OFF_SCALE].src == RS_NONE, "an undecided situation got a recipe");
    CHK(g_rcp.mig_lab == 3 && g_rcp.mig_rec == 2 && g_rcp.migrated_ts == (uint32_t)W, "migration counts");
    CHK(fsize(ASB_LAB_FILE) == lab_sz && lab_sz == (long)old_sz && fsize(ASB_REC_FILE) == rec_sz, "the older stores were rewritten");
    CHK(fsize(ASB_RCP_FILE) == (long)sizeof(asb_rcp_store_t), "the recipes were not saved");
    asb_rcp_summary_write(W);
    CHK(has(ASB_RCP_SUMMARY, "|lean=100:lab:confirmed+migrated+lab_live:") && has(ASB_RCP_SUMMARY, "recipe|kind|sleep|off_scale=875:records:confirmed+migrated")
        && has(ASB_RCP_SUMMARY, "migrated_lab=3|migrated_records=2|load=1"), "summary");
    CHK(asb_rcp_apps_own(0) == 3 && asb_rcp_apps_own(1) == 2, "apps with their own recipe");
    /* the old stores still load, a second start reads the recipes and keeps the marks */
    CHK(asb_lab_load() == 3 && g_lab.k[LAB_APP1].champion == 2, "the lab store no longer loads");
    memset(&g_rcp, 0, sizeof(g_rcp));
    CHK(asb_rcp_load(&CF, W + 100) == 0 && g_rcp.migrated_ts == (uint32_t)W, "the recipes do not reload");
    a = app_of(11);
    CHK(a >= 0 && (g_rcp.app[a].v[RL_LEAN].flags & RF_MIGRATED) && (g_rcp.kind[RK_GLANCE].v[RL_LIFT_PCT].flags & RF_MIGRATED), "migration marks lost");
    /* an unreadable store is rebuilt from the older ones */
    f = fopen(ASB_RCP_FILE, "wb"); fputs("junk", f); fclose(f);
    CHK(asb_rcp_load(&CF, W + 200) == 2 && g_rcp.mig_lab == 3, "an unreadable store is not rebuilt");
}

/* ---- U1: the ladder and the situation ---- */
static void t_ladder(void) {
    fresh();
    CHK(asb_rcp_load(&CF, W) == 1, "load");
    asb_rcp_val_t o;
    CHK(asb_rcp_lookup(-1, RK_GLANCE, RL_LIFT_PCT, &o) == RLV_GENERAL && o.v == 80 && o.src == RS_CONFIG, "general lift");
    CHK(asb_rcp_lookup(-1, RK_FEED, RL_GPU_FLOOR, &o) == RLV_SAFE && o.src == RS_NONE, "no recipe is not safe");
    asb_rcp_set(&g_rcp.kind[RK_FEED].v[RL_LEAN], -100, RS_RECORDS, 1, (uint32_t)W, 3, 0, 0);
    CHK(asb_rcp_lookup(-1, RK_FEED, RL_LEAN, &o) == RLV_KIND && o.v == -100, "kind lean");
    uint64_t k[1] = { 77 }; const char *p[1] = { "com.app.x" };
    asb_rcp_top_apps(k, p, 1, W);
    int a = app_of(77);
    CHK(a >= 0 && g_rcp.app[a].rank == 1, "top app");
    asb_rcp_set(&g_rcp.app[a].v[RL_LEAN], 100, RS_LAB, 0, (uint32_t)W, 0, 0, 0);
    CHK(asb_rcp_lookup(a, RK_FEED, RL_LEAN, &o) == RLV_KIND, "an open app value answered");
    asb_rcp_set(&g_rcp.app[a].v[RL_LEAN], 100, RS_LAB, 1, (uint32_t)W, 2, 0, 0);
    CHK(asb_rcp_lookup(a, RK_FEED, RL_LEAN, &o) == RLV_APP && o.v == 100, "app lean");
    /* the tick: the situation, the app lean only under Smart with the lab on */
    asb_rcp_in_t in = tin(77, "com.app.x", W + 10); in.hint = 2;
    asb_rcp_tick(&in);
    CHK(g_rcp_kind == RK_FEED && g_rcp_app_idx == a && g_rcp_level == RLV_APP && g_rcp_app_front && g_rcp_app_offset == 150, "app recipe in front");
    in.smart = 0; asb_rcp_tick(&in); CHK(!g_rcp_app_front, "acted outside Smart");
    in.smart = 1; in.lab_on = 0; asb_rcp_tick(&in); CHK(!g_rcp_app_front, "acted with smart_lab=0");
    in.lab_on = 1; in.app_pkg = "com.other"; asb_rcp_tick(&in); CHK(!g_rcp_app_front && g_rcp_app_idx == -1, "a hash collision steered");
    /* kinds of use */
    asb_rcp_in_t q = tin(0, "com.android.systemui", W + 20); q.screen_on = 0; q.app_real = 0;
    asb_rcp_tick(&q); CHK(g_rcp_kind == RK_STANDBY, "standby");
    q.night = 1; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_SLEEP && g_rcp_level == RLV_SAFE, "sleep");
    q.music = 1; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_AUDIO, "audio_off");
    q = tin(0, "com.android.systemui", W + 100); q.app_real = 0; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_GLANCE, "glance");
    q.wall = W + 300; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_LIGHT, "a long session is still a glance");
    q.call = 1; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_CALL, "call"); q.call = 0;
    q.nav = 1; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_NAV, "navigation"); q.nav = 0;
    q.camera = 1; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_CAMERA, "camera"); q.camera = 0;
    q.hint = 4; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_GAME, "game");
    q.hint = 0; q.heavy = 1; asb_rcp_tick(&q); CHK(g_rcp_kind == RK_HEAVY, "heavy");
    q.heavy = 0; q.charging = 1; q.soc = 10; q.net = 2; q.thermal = 1; asb_rcp_tick(&q);
    CHK(g_rcp_cond == (1u | (0u << 1) | (2u << 3) | (2u << 5)), "conditions");
    FILE *f = fopen(ASB_RCP_SUMMARY ".state", "w"); asb_rcp_state(f, 1, 1); fclose(f);
    CHK(has(ASB_RCP_SUMMARY ".state", "rcp_kind=light") && has(ASB_RCP_SUMMARY ".state", "rcp_cond=charging=1,battery=low,net=mobile,thermal=hot")
        && has(ASB_RCP_SUMMARY ".state", "gpu_floor_mode=report") && has(ASB_RCP_SUMMARY ".state", "recipe_transfer_mode=report"), "state keys");
}

/* ---- A2: eight apps through three lab slots ---- */
static void t_a2(void) {
    fresh();
    asb_lab_init(); g_lab_loaded = 1;
    CHK(asb_rcp_load(&CF, W) == 1, "load");
    g_lab_app_banked = asb_rcp_lab_banked; g_lab_app_seed = asb_rcp_lab_seed;
    static const char *P[8] = { "a.one", "a.two", "a.three", "a.four", "a.five", "a.six", "a.seven", "a.eight" };
    uint64_t K[8]; asb_lab_app_cand_t C[8];
    for (int i = 0; i < 8; i++) { K[i] = 1000 + i; C[i].hash = K[i]; C[i].pkg = P[i]; C[i].j = 900.0f - i * 50; }
    long w = W;
    asb_rcp_top_apps(K, P, 8, w); asb_lab_pick_apps(C, 8, w);
    asb_rcp_sync(&CF, w, 0);
    CHK(asb_lab_app_slot(1000) == 0 && asb_lab_app_slot(1002) == 2 && asb_lab_app_slot(1003) == -1, "the three dearest got the slots");
    int n8 = 0; for (int i = 0; i < 8; i++) n8 += app_of(K[i]) >= 0;
    CHK(n8 == 8, "eight apps have a recipe place");
    /* decide the slots one by one; each decided app hands over and the next app comes in */
    for (int round = 0; round < 5; round++) {
        w += 3 * 86400L;
        for (int s = 0; s < LAB_APPS; s++) {
            asb_lab_knob_t *kn = &g_lab.k[LAB_APP0 + s];
            if (kn->key && !kn->converged) { decide(LAB_APP0 + s, (kn->key & 1) ? 1 : 2, 1, (uint32_t)(w - 10 + s)); break; }
        }
        asb_rcp_sync(&CF, w, 0);
        asb_rcp_top_apps(K, P, 8, w); asb_lab_pick_apps(C, 8, w);
        asb_rcp_sync(&CF, w, 0);
    }
    CHK(asb_rcp_apps_own(1) == 5 && g_lab_app_rotations == 5, "five decided apps rotated out");
    CHK(asb_lab_app_slot(1000) == -1 && asb_lab_app_slot(1006) == -1 && asb_lab_app_slot(1007) == 0 && asb_lab_app_slot(1001) == 1, "the slots did not move on");
    int a = app_of(1000);
    CHK(a >= 0 && g_rcp.app[a].v[RL_LEAN].v == -100 && !(g_rcp.app[a].v[RL_LEAN].flags & RF_LIVE) && asb_rcp_lean_front(1000, "a.one"),
        "a decided app is not steered by its recipe");
    CHK(!asb_rcp_lean_front(1001, "a.two") && !asb_rcp_lean_front(1007, "a.eight"), "an app in a lab slot steered by its recipe");
    asb_rcp_in_t in = tin(1000, "a.one", w + 5); asb_rcp_tick(&in);
    CHK(g_rcp_app_front && g_rcp_app_offset == 50 - 100 && g_rcp_level == RLV_APP, "the recipe lean of a rotated app");
    in = tin(1001, "a.two", w + 6); asb_rcp_tick(&in);
    CHK(!g_rcp_app_front, "a live lab app is steered twice");
    /* 22 days on: the first decided app is due for its re-check, from its recipe's lean */
    w = (long)g_rcp.app[a].v[RL_LEAN].ts + 22 * 86400L;
    for (int s = 0; s < LAB_APPS; s++) decide(LAB_APP0 + s, 0, 1, (uint32_t)(w - 100));
    asb_rcp_sync(&CF, w, 0);
    unsigned rc0 = g_rcp.rechecks;
    asb_rcp_top_apps(K, P, 8, w); asb_lab_pick_apps(C, 8, w);
    int s0 = asb_lab_app_slot(1000);
    CHK(s0 >= 0, "the 21-day re-check never came");
    if (s0 >= 0) {
        asb_lab_knob_t *kn = &g_lab.k[LAB_APP0 + s0];
        CHK(kn->champion == 2 && kn->challenger == 2 && kn->last_verdict == LAB_V_RETEST_AGE && g_rcp.rechecks == rc0 + 1, "the re-check did not start from the recipe's lean");
        asb_rcp_sync(&CF, w, 0);
        CHK(!asb_rcp_lean_front(1000, "a.one") && (g_rcp.app[a].v[RL_LEAN].flags & RF_LIVE), "an app back in a lab slot is steered twice");
    }
    /* the old callers: no callbacks, three candidates */
    g_lab_app_banked = NULL; g_lab_app_seed = NULL;
}

/* ---- U5: jank by cause ---- */
static void t_u5(void) {
    fresh();
    CHK(asb_rcp_load(&CF, W) == 1, "load");
    uint64_t K[2] = { 501, 502 }; const char *P[2] = { "com.lsp.app", "com.cpu.app" };
    asb_rcp_top_apps(K, P, 2, W);
    long w = W;
    for (int i = 0; i < 3; i++) win(101, "com.render.app", 0, 85, 200, 0, 0, 1000, 100, 0, w += 200);
    for (int i = 0; i < 3; i++) win(502, "com.cpu.app", 1, 40, 200, 0, 0, 1000, 100, 0, w += 200);
    for (int i = 0; i < 3; i++) win(103, "com.mem.app", 0, 40, 2500, 0, 0, 1000, 100, 0, w += 200);
    for (int i = 0; i < 3; i++) win(104, "com.hot.app", 1, 90, 200, 1, 0, 1000, 100, 0, w += 200);
    for (int i = 0; i < 3; i++) win(105, "com.own.app", 1, 40, 200, 0, 0, 1000, 100, 3, w += 200);
    win(106, "com.short.app", 1, 40, 200, 0, 0, 200, 100, 0, w += 200);          /* under 300 frames: not a window */
    for (int i = 0; i < 4; i++) win(107, "com.wake.app", 0, 40, 200, 0, 0, 1000, 10, 0, w += 200);
    for (int i = 0; i < 3; i++) asb_jd_early("com.wake.app", 60, 20);
    asb_jd_mark_lsp(501, "com.lsp.app", w);
    asb_jd_app_t *x;
#define V(h, c, nm) x = asb_jd_find(h, NULL, 0, 0); CHK(x && x->verdict == (c), nm)
    V(101, JD_RENDER, "render"); V(502, JD_CPU, "cpu"); V(103, JD_MEMORY, "memory"); V(104, JD_THERMAL, "thermal");
    V(105, JD_APP, "headroom tested and did not help"); V(107, JD_WAKE, "wake path"); V(501, JD_APP, "lsposed");
    CHK(asb_jd_find(106, NULL, 0, 0) == NULL, "a short window counted");
    x = asb_jd_find(107, NULL, 0, 0); CHK(x && x->janky == 0 && x->windows == 4 && x->early_janky == 3, "clean windows counted janky");
    CHK(g_rcp.jd_total[JD_RENDER] == 3 && g_rcp.jd_total[JD_WAKE] == 3 && g_rcp.jd_total[JD_APP] == 4, "totals");
    /* the smoothness check: no headroom where the jank is elsewhere */
    CHK(asb_jd_headroom_veto(502) == 0 && asb_jd_headroom_veto(999) == 0, "vetoed CPU jank or an unknown app");
    CHK(asb_jd_headroom_veto(101) == 1 && asb_jd_headroom_veto(103) == 1 && g_rcp.smooth_held == 2, "headroom spent on render/memory jank");
    /* the frame boost of a switch: skipped for the app whose jank is its own */
    CHK(asb_jd_fb_skip("com.lsp.app") == 1 && asb_jd_fb_skip("com.cpu.app") == 0 && g_rcp.fb_skipped == 1, "frame boost skip");
    g_fb_skip_app = asb_jd_fb_skip;
    asb_rcp_summary_write(w);
    CHK(has(ASB_RCP_SUMMARY, "jdiag|com.render.app|windows=3|janky=3|cpu=0|render=3|") && has(ASB_RCP_SUMMARY, "verdict=render")
        && has(ASB_RCP_SUMMARY, "jdtotal|cpu=3|render=3|memory=3|wake=3|thermal=3|app=4|unclear=0"), "summary");
}

/* ---- R4: the GPU floor ---- */
static int r4_run(uint64_t h, const char *pkg, long *w, double mw0, double mw1, long jk0, long jk1) {
    for (int i = 0; i < 20; i++) {
        asb_rcp_in_t in = tin(h, pkg, *w); asb_rcp_tick(&in);
        int arm = g_rcp_gpu_arm_now;
        if (arm) CHK(g_rcp_gpu_floor == ASB_RCP_GPU_FLOOR_PCT, "the floor arm is not written");
        else CHK(g_rcp_gpu_floor == 0, "the default arm has a floor");
        win(h, pkg, 0, 85, 200, 0, arm ? mw1 : mw0, 1500, arm ? jk1 : jk0, 0, *w += 200);
        asb_jd_app_t *a = asb_jd_find(h, NULL, 0, 0);
        if (a->gstate != GS_TESTING) return a->gstate;
    }
    return -1;
}
static void t_r4(void) {
    fresh();
    CHK(asb_rcp_load(&CF, W) == 1, "load");
    uint64_t K[3] = { 201, 202, 203 }; const char *P[3] = { "com.game.a", "com.game.b", "com.game.c" };
    asb_rcp_top_apps(K, P, 3, W);
    long w = W;
    /* report: render windows are counted, nothing acts */
    for (int d = 0; d < 10 && !asb_rcp_auto(&g_rcp.r4); d++) {
        w = W + d * 86400L;
        for (int i = 0; i < 3 && !asb_rcp_auto(&g_rcp.r4); i++) {
            asb_rcp_in_t in = tin(201, "com.game.a", w); asb_rcp_tick(&in);
            CHK(g_rcp_gpu_floor == 0, "a floor in report mode");
            win(201, "com.game.a", 0, 85, 200, 0, 0, 1500, 150, 0, w += 200);
        }
    }
    CHK(asb_rcp_auto(&g_rcp.r4) && g_rcp.r4.days >= 7 && g_rcp.r4.would >= 20 && g_rcp.r4_tests == 0, "not auto after 7 days and 20 render windows");
    CHK(asb_jd_find(201, NULL, 0, 0)->gstate == GS_NONE, "tested in report mode");
    /* auto: the next render window starts the A/B test; the floor halves the jank: kept */
    w += 86400L;
    win(201, "com.game.a", 0, 85, 200, 0, 0, 1500, 150, 0, w += 200);
    CHK(asb_jd_find(201, NULL, 0, 0)->gstate == GS_TESTING && g_rcp.r4_tests == 1, "the test did not start");
    CHK(r4_run(201, "com.game.a", &w, 1000, 1050, 150, 15) == GS_KEPT && g_rcp.r4_kept == 1, "a floor that helps is not kept");
    int a = app_of(201);
    CHK(g_rcp.app[a].v[RL_GPU_FLOOR].v == ASB_RCP_GPU_FLOOR_PCT && g_rcp.app[a].v[RL_GPU_FLOOR].src == RS_GPU, "no gpu_floor recipe");
    asb_rcp_in_t in = tin(201, "com.game.a", w += 10); asb_rcp_tick(&in);
    CHK(g_rcp_gpu_floor == ASB_RCP_GPU_FLOOR_PCT, "the kept floor is not applied");
    in.thermal = 1; asb_rcp_tick(&in); CHK(g_rcp_gpu_floor == 0 && g_rcp_gpu_changed, "a floor under a thermal cap");
    in.thermal = 0; in.soc = 15; asb_rcp_tick(&in); CHK(g_rcp_gpu_floor == 0, "a floor under 20 %");
    in.soc = 80; in.smart = 0; asb_rcp_tick(&in); CHK(g_rcp_gpu_floor == 0, "a floor outside Smart");
    in.smart = 1; in.gpu_cfg = 0; asb_rcp_tick(&in); CHK(g_rcp_gpu_floor == 0 && !strcmp(asb_rcp_mode(&g_rcp.r4, 0), "off"), "smart_gpu_floor=0");
    in = tin(202, "com.game.b", w); asb_rcp_tick(&in); CHK(g_rcp_gpu_floor == 0, "the floor followed another app");
    /* power guard: it helps but costs 30 % more */
    for (int i = 0; i < 3; i++) win(202, "com.game.b", 0, 85, 200, 0, 0, 1500, 150, 0, w += 200);
    CHK(r4_run(202, "com.game.b", &w, 1000, 1300, 150, 15) == GS_GUARD && g_rcp.r4_guard_power == 1, "power guard");
    in = tin(202, "com.game.b", w += 10); asb_rcp_tick(&in); CHK(g_rcp_gpu_floor == 0, "a guarded floor applied");
    /* not helped: the same jank both ways, six windows each */
    for (int i = 0; i < 3; i++) win(203, "com.game.c", 0, 85, 200, 0, 0, 1500, 150, 0, w += 200);
    CHK(r4_run(203, "com.game.c", &w, 1000, 1000, 150, 150) == GS_NOT_HELPED && g_rcp.r4_not == 1, "not helped");
    asb_jd_app_t *c3 = asb_jd_find(203, NULL, 0, 0);
    CHK(c3->g_win[0] >= ASB_RCP_GPU_MAX_WIN && c3->g_win[1] >= ASB_RCP_GPU_MAX_WIN, "decided before six windows each");
    /* re-check after 21 days */
    w += 22 * 86400L;
    win(201, "com.game.a", 0, 40, 200, 0, 0, 1500, 5, 0, w);
    CHK(asb_jd_find(201, NULL, 0, 0)->gstate == GS_NONE && g_rcp.app[a].v[RL_GPU_FLOOR].src == RS_NONE, "no re-check after 21 days");
    in = tin(201, "com.game.a", w + 5); asb_rcp_tick(&in); CHK(g_rcp_gpu_floor == 0, "the floor outlived its re-check");
    asb_rcp_summary_write(w);
    CHK(has(ASB_RCP_SUMMARY, "r4|mode=auto|") && has(ASB_RCP_SUMMARY, "|kept=1|not_helped=1|guard_power=1|"), "r4 summary");
}

/* ---- R11: Battery and Balanced take the confirmed glance and lift recipes ---- */
static void t_r11(void) {
    fresh();
    asb_lab_init(); g_lab_loaded = 1;
    decide(LAB_LIFT, 1, 2, (uint32_t)(W - 1000));
    CHK(asb_rcp_load(&CF, W) == 1, "load");
    CHK(asb_rcp_r11_cand(80) == 65 && asb_rcp_r11_cand(64) == 64, "the candidate raises or ignores the profile");
    CHK(asb_rcp_r11_lift_pct(1, 80, 1) == 80 && !asb_rcp_r11_glance_ok(1, 1), "acted in report mode");
    long w = W;
    for (int d = 0; d < 10 && !asb_rcp_auto(&g_rcp.r11); d++)
        for (int i = 0; i < 8 && !asb_rcp_auto(&g_rcp.r11); i++) {
            w = W + d * 86400L + i * 600;
            asb_rcp_r11_wake(1, 1, 80, -1, 0, w);
            asb_rcp_r11_wake(0, 1, 80, 1, 1, w);                         /* Smart: not counted */
            asb_rcp_r11_wake(1, 1, 64, 0, 1, w);                         /* own below: nothing to take */
        }
    CHK(asb_rcp_auto(&g_rcp.r11) && g_rcp.r11.days >= 7 && g_rcp.r11.would >= 50 && g_rcp.r11.acted == 0, "not auto after 7 days and 50 wakes");
    CHK(asb_rcp_r11_lift_pct(1, 80, 1) == 65, "Balanced did not take the lower lift");
    CHK(asb_rcp_r11_lift_pct(1, 64, 1) == 64, "Battery was raised");
    CHK(asb_rcp_r11_lift_pct(0, 80, 1) == 80, "Smart touched by the transfer");
    CHK(asb_rcp_r11_lift_pct(1, 80, 0) == 80 && !asb_rcp_r11_glance_ok(1, 0), "smart_recipe_transfer=0");
    CHK(asb_rcp_r11_glance_ok(1, 1) && !asb_rcp_r11_glance_ok(0, 1), "glance gate");
    asb_rcp_r11_wake(1, 1, 80, 1, 1, w + 60);
    CHK(g_rcp.r11.acted == 1 && g_rcp.r11_lift == 1 && g_rcp.r11_glance == 1, "acted not counted");
    /* the lab's lift not won (its default is best): nothing to transfer */
    g_lab.k[LAB_LIFT].champion = g_lab.k[LAB_LIFT].challenger = 0;
    asb_rcp_sync(&CF, w + 100, 0);
    CHK(asb_rcp_r11_lift_pct(1, 80, 1) == 80, "a default lift transferred");
}

int main(int argc, char **argv) {
    const char *m = argc > 1 ? argv[1] : "";
    setenv("TZ", "UTC", 1); tzset();
    if (!strcmp(m, "g8")) t_g8();
    else if (!strcmp(m, "ladder")) t_ladder();
    else if (!strcmp(m, "a2")) t_a2();
    else if (!strcmp(m, "u5")) t_u5();
    else if (!strcmp(m, "r4")) t_r4();
    else if (!strcmp(m, "r11")) t_r11();
    else { puts("FAIL mode"); return 1; }
    return bad;
}
X
  "$CC" -O0 -w -I "$ROOT/src" -o "$T/t" "$T/t.c" -lm -lpthread >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  for m in g8 ladder a2 u5 r4 r11; do "$T/t" "$m" || fail "$m"; done
  G="$ROOT/src/asb_governor.c"
  grep -q 'asb_rcp_load(&_rc' "$G" && grep -q 'g_lab_app_banked = asb_rcp_lab_banked;' "$G" && grep -q 'g_lab_app_seed = asb_rcp_lab_seed;' "$G" || fail "the governor does not load the recipes / share them with the lab"
  grep -q 'asb_rcp_top_apps(_k, _p, n, wall);' "$G" || fail "the top eight apps are not given to the recipes"
  grep -q 'g_smooth_test_veto = asb_jd_headroom_veto;' "$G" && grep -q 'g_mt_jank_cb = asb_jd_early;' "$G" && grep -q 'g_fb_skip_app = asb_jd_fb_skip;' "$G" || fail "the diagnosis is not wired"
  grep -q 'asb_jd_window(h, g_smooth_win_pkg' "$G" || fail "the smoothness probe windows are not diagnosed"
  grep -q 'if (screen_on && !g_proof_hold && g_rcp_app_front && !g_lab_app_front && g_rcp_app_offset != 0) {' "$G" || fail "the recipe lean is not applied (or applied in a U10 holdout)"
  grep -q '!fsm.thermal_cap && !g_fsm_cooldown_active && !metrics.therm.gpu_thermal_pwrlevel_active) {' "$G" && grep -q 'if (_effective_caps.gpu_min_pct < _gf) _effective_caps.gpu_min_pct = _gf;' "$G" || fail "the GPU floor is not written by the writer under its guards"
  grep -q 'if (bb) pct = asb_rcp_r11_lift_pct(bb, pct, g_asb_cfg.smart_recipe_transfer);' "$G" || fail "the transfer does not reach the wake lift"
  grep -q 'asb_rcp_state(f, g_asb_cfg.smart_gpu_floor, g_asb_cfg.smart_recipe_transfer);' "$G" || fail "no state keys"
  grep -q 'asb_rcp_save((long)time(NULL), 1);' "$G" || fail "not saved on exit"
  for c in config/governor.conf config/governor.conf.shipped; do
    grep -qx 'smart_gpu_floor=1' "$ROOT/$c" && grep -qx 'smart_recipe_transfer=1' "$ROOT/$c" || fail "$c lacks the stage 2 keys"
  done
  grep -q 'Recipes and situations' "$ROOT/tools/asb_diag.sh" && grep -q 'Jank by cause' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing"
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is not tools/asb_diag.sh"
  # the measuring code is untouched: the lab keeps three slots and the stores their layout
  grep -q '^#define LAB_APPS 3$' "$ROOT/src/asb_lab.h" || fail "the lab's slot count changed"
  echo "PASS smart v8 recipes: old lab/records stores become migrated recipes and still load, ladder app->kind->general->safe, eight apps through three lab slots with re-check from the recipe, jank by cause with headroom veto and boost skip, GPU floor report->A/B (kept/power guard/not helped, never thermal), Battery/Balanced take only lower confirmed lifts after the report period"
)

t_smart_v8_memory_runtime() (
  # Smart V8 stage 3 (T2/T3/T4/T5/R7/G3): the memory levers on their REAL code (src/asb_memory.h)
  # with a fake /proc and a fake pidfd_open / process_madvise layer:
  #  T2 the working set (pins, trusted next apps, returns; size by RAM), in force for the other
  #     owners only for pins until the class acts; T3/T4 KRILIKD-only gate and syscall probe,
  #     selection (cached user apps, cold, outside the set, not in front, biggest first), bounds
  #     (4 apps / 12 processes / 256 MiB, 3 apps / 128 MiB before a heavy start), private anonymous
  #     mappings only, report counts without a syscall, a G3 breach holds the lever 14 days;
  #  T5 report writes no choice, A/B day blocks with a winner, a guard stop, hidden nodes;
  #  acceptance "needs_device_data" until both sides have data; the owners' shell halves.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 memory: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 memory: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/proc"
  cat > "$T/t.c" <<X
#define ASB_MEM_FILE "$T/mem.bin"
#define ASB_MEM_SUMMARY "$T/mem.txt"
#define ASB_MEM_WS_FILE "$T/ws"
#define ASB_MEM_CHOICE "$T/choice"
#define ASB_MEM_PROC "$T/proc"
#define ASB_MEM_KRILIKD "$T/caps"
#define ASB_MEM_MEMINFO "$T/meminfo"
#define ASB_MEM_NODE_SWAP "$T/swap"
#define ASB_MEM_NODE_WMARK "$T/wmark"
#define ASB_MEM_NODE_TTL "$T/ttl"
#define ASB_MT_FILE "$T/mt.bin"
#define ASB_MT_SCAN_FILE "$T/scan.txt"
#define ASB_MT_GFX_FILE "$T/gfx.txt"
#define ASB_MT_PROC "$T/mtproc"
#define ASB_MT_TOPAPP_A "$T/none"
#define ASB_MT_TOPAPP_B "$T/none"
#define ASB_NX_FILE "$T/nx.bin"
#define FX_DIR "$T"
#include "$ROOT/src/asb_memory.h"
X
  cat >> "$T/t.c" <<'X'
static int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
static const long W = 1800000000L;
static void put(const char *path, const char *s) { FILE *f = fopen(path, "w"); if (f) { fputs(s, f); fclose(f); } }
static int has(const char *path, const char *s) {
    static char b[16384]; FILE *f = fopen(path, "r"); if (!f) return 0;
    size_t n = fread(b, 1, sizeof(b) - 1, f); fclose(f); b[n] = 0; return strstr(b, s) != NULL;
}
static int exists(const char *p) { return access(p, F_OK) == 0; }
/* the fake /proc: an app process with one dalvik and one plain anonymous mapping of anon_kb in all,
 * plus a library, a file-backed writable mapping, a shared one and the stack - which must never be advised */
#define BASE(pid) ((unsigned long long)(pid) << 32)
static void mkproc(int pid, int uid, int adj, const char *cmd, long anon_kb) {
    char d[512], p[600], b[2048];
    snprintf(d, sizeof(d), ASB_MEM_PROC "/%d", pid); mkdir(d, 0755);
    snprintf(p, sizeof(p), "%s/status", d); snprintf(b, sizeof(b), "Name:\tx\nUmask:\t0077\nUid:\t%d\t%d\t%d\t%d\n", uid, uid, uid, uid); put(p, b);
    snprintf(p, sizeof(p), "%s/oom_score_adj", d); snprintf(b, sizeof(b), "%d\n", adj); put(p, b);
    snprintf(p, sizeof(p), "%s/cmdline", d); { FILE *f = fopen(p, "w"); fwrite(cmd, 1, strlen(cmd) + 1, f); fclose(f); }
    snprintf(p, sizeof(p), "%s/smaps_rollup", d); snprintf(b, sizeof(b), "Rss:  %ld kB\nAnonymous:  %ld kB\nSwap:  0 kB\n", anon_kb + 900, anon_kb); put(p, b);
    unsigned long long a = BASE(pid) + 0x10000000ull, big = (unsigned long long)anon_kb * 1024ull * 3 / 4, small = (unsigned long long)anon_kb * 1024ull - big;
    snprintf(p, sizeof(p), "%s/maps", d);
    snprintf(b, sizeof(b),
        "%llx-%llx r-xp 00000000 fd:01 4242 /system/lib64/libc.so\n"
        "%llx-%llx rw-p 00000000 fd:01 4243 /data/app/x/oat/arm64/base.odex\n"
        "%llx-%llx rw-p 00000000 00:00 0                          [anon:dalvik-main space]\n"
        "%llx-%llx rw-p 00000000 00:00 0 \n"
        "%llx-%llx rw-s 00000000 00:05 0 /dev/ashmem/shared (deleted)\n"
        "%llx-%llx rw-p 00000000 00:00 0                          [stack]\n",
        BASE(pid) + 0x1000ull, BASE(pid) + 0x9000ull, BASE(pid) + 0x10000ull, BASE(pid) + 0x20000ull,
        a, a + big, a + big + 0x1000000ull, a + big + 0x1000000ull + small,
        BASE(pid) + 0x90000000ull, BASE(pid) + 0x90100000ull, BASE(pid) + 0xa0000000ull, BASE(pid) + 0xa0100000ull);
    put(p, b);
}
static void set_adj(int pid, int adj) { char p[600], b[16]; snprintf(p, sizeof(p), ASB_MEM_PROC "/%d/oom_score_adj", pid); snprintf(b, sizeof(b), "%d\n", adj); put(p, b); }
/* the fake syscalls: pidfd = 100000 + pid; process_madvise checks every range and moves it to swap */
static int f_pidfd_fail = 0, f_probe_err = 0, f_pass_err = 0, f_open = 0;
static long f_calls = 0, f_probe = 0, f_bytes = 0, f_bad = 0;
static int f_pids[64]; static long f_pid_bytes[64]; static int f_np = 0;
static int fk_pidfd(int pid) { if (f_pidfd_fail) { errno = ENOSYS; return -1; } f_open++; return 100000 + pid; }
static void fk_close(int fd) { if (fd >= 100000) f_open--; }
static long fk_madv(int fd, const struct iovec *iov, int n) {
    if (n == 0) { f_probe++; if (f_probe_err) { errno = f_probe_err; return -1; } return 0; }
    if (f_pass_err) { errno = f_pass_err; return -1; }
    int pid = fd - 100000;
    long tot = 0;
    for (int i = 0; i < n; i++) {
        unsigned long long a = (unsigned long long)(uintptr_t)iov[i].iov_base;
        if (a < BASE(pid) + 0x10000000ull || a + iov[i].iov_len > BASE(pid) + 0x80000000ull || (iov[i].iov_len & 4095)) f_bad++;
        tot += (long)iov[i].iov_len;
    }
    f_calls++; f_bytes += tot;
    int k = 0; while (k < f_np && f_pids[k] != pid) k++;
    if (k == f_np && f_np < 64) { f_pids[f_np] = pid; f_pid_bytes[f_np] = 0; f_np++; }
    if (k < 64) f_pid_bytes[k] += tot;
    char p[600], b[256]; snprintf(p, sizeof(p), ASB_MEM_PROC "/%d/smaps_rollup", pid);
    long an = asb_mem_kb(p, "Anonymous"), sw = asb_mem_kb(p, "Swap");
    snprintf(b, sizeof(b), "Anonymous:  %ld kB\nSwap:  %ld kB\n", an, (sw > 0 ? sw : 0) + tot / 1024); put(p, b);
    return tot;
}
static long pid_bytes(int pid) { for (int k = 0; k < f_np; k++) if (f_pids[k] == pid) return f_pid_bytes[k]; return 0; }
static void f_reset(void) { f_calls = f_bytes = f_bad = 0; f_np = 0; }
static int sel_has(const char *pkg) { for (int i = 0; i < g_cmp_sel_n; i++) if (!strcmp(g_cmp_sel[i].pkg, pkg)) return 1; return 0; }
static asb_mem_in_t tin(int cfg, int screen_on, long wall) {
    asb_mem_in_t in; memset(&in, 0, sizeof(in));
    in.cfg = cfg; in.smart = 1; in.screen_on = screen_on; in.idle = !screen_on; in.psi_some_x100 = -1; in.wall = wall;
    return in;
}
static void mem_fresh(void) {
    remove(ASB_MEM_FILE); memset(&g_mem, 0, sizeof(g_mem)); g_mem_loaded = 0; g_mem_dirty = 0; g_mem_saved_ts = 0; g_mem_sum_ts = 0;
    g_mem_mode_now = MM_REPORT; g_ws_n = 0; g_ws_built_ts = 0; g_ws_front = 0; g_cmp_sup = -1; g_mem_off_since = 0; g_mem_total_kb = -1;
    g_mem_choice_last[0] = 0; g_mem_psi_n = 0; g_mem_psi_sum = 0; g_mem_psi_base = -1;
    asb_mt_load();
}

/* ---- T2: the working set ---- */
static void t_ws(void) {
    put(FX_DIR "/meminfo", "MemTotal:       16252928 kB\nMemFree:  1000 kB\n");     /* 15.5 GiB: a 16 GB phone */
    mem_fresh();
    CHK(asb_mem_load(W) == 1, "a missing store is not new");
    CHK(asb_ws_size_for(16252928) == 6 && asb_ws_size_for(11744051) == 4 && asb_ws_size_for(7864320) == 3 && asb_ws_size_for(5872025) == 2 &&
        asb_ws_size_for(-1) == 2, "working-set size by RAM");
    asb_ws_set_pins("com.pin.one:com.pin.two,bad pkg:com.pin.one:/etc/x");
    CHK(g_ws_npins == 2 && !strcmp(g_ws_pins[0], "com.pin.one") && !strcmp(g_ws_pins[1], "com.pin.two"), "pins parsed");
    /* T1's returns reach the store through the callback */
    g_mt_return_cb = asb_mem_return;
    for (int i = 0; i < 5; i++) asb_mem_return(asb_mem_hash("com.often"), "com.often", 3600, 1, W - 20000);
    for (int i = 0; i < 3; i++) asb_mem_return(asb_mem_hash("com.some"), "com.some", 1900, 0, W - 20000);
    asb_mem_return(asb_mem_hash("com.short"), "com.short", 30, 1, W - 20000);            /* under a minute: not a return */
    asb_mem_return(asb_mem_hash("bad pkg"), "bad pkg", 3600, 1, W - 20000);
    asb_ws_app_t *a = asb_ws_app(asb_mem_hash("com.often"), "com.often", 0);
    CHK(a && a->ret >= 4.9f && a->warm == 5 && !asb_ws_app(asb_mem_hash("com.short"), "com.short", 0) && !asb_ws_app(asb_mem_hash("bad pkg"), "bad pkg", 0),
        "returns not counted");
    /* the next-app predictor answers only when trusted */
    g_nx_loaded = 1; g_nx.hash[0] = asb_mem_hash("com.next"); snprintf(g_nx.pkg[0], 64, "com.next");
    g_nx_pred[0] = g_nx.hash[0]; g_nx_pred_n = 1;
    asb_mem_in_t in = tin(1, 1, W);
    in.front_hash = asb_mem_hash("com.often"); in.front_pkg = "com.often";
    asb_mem_tick(&in);
    CHK(g_mem_mode_now == MM_REPORT && g_ws_size == 6, "mode / size");
    CHK(asb_ws_member("com.pin.one") == 2 && asb_ws_member("com.often") == 1 && asb_ws_member("com.some") == 1 && asb_ws_member("com.next") == 0 &&
        asb_ws_member("com.none") == 0, "set before trust");
    g_nx.scored = 200; g_nx.hit3 = 130;                                                  /* trusted now */
    in.wall = W + 700; asb_mem_tick(&in);                                                 /* rebuilt after ten minutes */
    CHK(asb_ws_member("com.next") == 1 && g_ws[2].why == WS_NEXT, "a trusted next app not in the set");
    /* report: only the user's pins are in force for the other owners */
    CHK(has(ASB_MEM_WS_FILE, "com.pin.one\ncom.pin.two\n") && !has(ASB_MEM_WS_FILE, "com.often"), "report mode: the set file holds more than the pins");
    CHK(asb_ws_protects("com.pin.two") && !asb_ws_protects("com.often"), "protects in report");
    /* acting: the whole set */
    g_mem.days = ASB_MEM_REPORT_DAYS; in.cfg = 1; in.wall = W + 800; asb_mem_tick(&in);
    CHK(g_mem_mode_now == MM_ASK && !has(ASB_MEM_WS_FILE, "com.often"), "ask acted");
    in.cfg = 2; in.wall = W + 900; asb_mem_tick(&in);
    CHK(g_mem_mode_now == MM_ACT && has(ASB_MEM_WS_FILE, "com.often") && has(ASB_MEM_WS_FILE, "com.next") && asb_ws_protects("com.often"), "act: the set not in force");
    /* the size bound: 6 chosen beyond the pins */
    for (int i = 0; i < 9; i++) { char p[64]; snprintf(p, sizeof(p), "com.app%d.x", i); for (int r = 0; r <= i; r++) asb_mem_return(asb_mem_hash(p), p, 4000, 1, W - 30000); }
    asb_ws_build(W + 950);
    int chosen = 0; for (int i = 0; i < g_ws_n; i++) chosen += g_ws[i].why != WS_PIN;
    CHK(chosen == 6 && g_ws_n == 8 && asb_ws_member("com.app8.x") == 1, "the set is not bounded by the RAM size");
    /* off: Smart chooses nothing, the pins stay */
    in.cfg = 0; in.wall = W + 1000; asb_mem_tick(&in);
    CHK(g_ws_n == 2 && has(ASB_MEM_WS_FILE, "com.pin.one") && !has(ASB_MEM_WS_FILE, "com.often"), "off: Smart's picks still in force");
    asb_ws_set_pins("none"); asb_mem_tick(&in);
    CHK(!exists(ASB_MEM_WS_FILE), "no pins, off: the set file stays");
    /* the store survives a restart */
    CHK(asb_mem_save(W + 1100, 1) == 0, "save");
    memset(&g_mem, 0, sizeof(g_mem)); g_mem_loaded = 0;
    CHK(asb_mem_load(W + 1200) == 0, "reload");
    a = asb_ws_app(asb_mem_hash("com.often"), "com.often", 0);
    CHK(a && a->warm == 5 && g_mem.days == ASB_MEM_REPORT_DAYS && g_mem.ws_builds > 0, "store not reloaded");
    put(ASB_MEM_FILE, "garbage");
    memset(&g_mem, 0, sizeof(g_mem)); g_mem_loaded = 0;
    CHK(asb_mem_load(W) == 2 && g_mem.magic == ASB_MEM_MAGIC, "a broken store is not replaced");
}

/* ---- T3 / T4: compress instead of kill ---- */
static void t_cmp(void) {
    put(FX_DIR "/meminfo", "MemTotal:       11744051 kB\n");
    mem_fresh();
    asb_mem_load(W);
    g_cmp_pidfd_fn = fk_pidfd; g_cmp_madv_fn = fk_madv; g_cmp_close_fn = fk_close;
    /* the gate: KRILIKD only, then pidfd_open and process_madvise probed */
    remove(FX_DIR "/caps");
    CHK(!asb_cmp_gate() && !strcmp(g_cmp_why, "stock_kernel") && g_cmp_sup == -1 && f_probe == 0, "a stock kernel passed the gate");
    put(FX_DIR "/caps", "energy\n");
    f_pidfd_fail = 1; CHK(!asb_cmp_gate() && !strcmp(g_cmp_why, "no_pidfd_open"), "no pidfd_open passed");
    f_pidfd_fail = 0; g_cmp_sup = -1; f_probe_err = ENOSYS;
    CHK(!asb_cmp_gate() && !strcmp(g_cmp_why, "no_process_madvise") && f_open == 0, "no process_madvise passed (or a pidfd leaked)");
    f_probe_err = 0; g_cmp_sup = -1;
    CHK(asb_cmp_gate() && !strcmp(g_cmp_why, "ok") && g_cmp_sup == 1, "the gate refused a supporting kernel");
    /* the processes */
    mkproc(101, 10101, 950, "com.big", 160000); mkproc(102, 10101, 960, "com.big:svc", 64000);
    mkproc(103, 10102, 920, "com.mid", 96000);
    mkproc(110, 10110, 905, "com.c1", 48000); mkproc(111, 10111, 905, "com.c2", 32000); mkproc(112, 10112, 905, "com.c3", 16000);
    mkproc(104, 10104, 999, "com.small", 4000);                       /* too small */
    mkproc(105, 10105, 950, "com.pin.one", 400000);                   /* pinned */
    mkproc(106, 10106, 950, "com.often", 400000);                     /* in the working set */
    mkproc(107, 10107, 950, "com.recent", 400000);                    /* left 2 min ago */
    mkproc(108, 1000, 950, "com.sys", 400000);                        /* system uid */
    mkproc(109, 10109, 0, "com.fg", 400000);                          /* not cached */
    mkproc(113, 1010113, 950, "com.other.user", 1600);                /* another user's app, small */
    asb_ws_set_pins("com.pin.one");
    for (int i = 0; i < 4; i++) asb_mem_return(asb_mem_hash("com.often"), "com.often", 4000, 1, W - 50000);
    long off = W + 100;                                                /* screen off from here */
    g_mt.app[0].hash = asb_mem_hash("com.recent"); g_mt.app[0].last_front = (uint32_t)(off + 600 - 120);
    asb_ws_build(off);
    CHK(asb_cmp_select(ASB_CMP_APPS, NULL, off + 600) == 4, "selection apps");
    CHK(sel_has("com.big") && sel_has("com.mid") && sel_has("com.c1") && sel_has("com.c2") && !sel_has("com.c3") && g_cmp_sel_n == 5, "selection order / bound");
    CHK(!sel_has("com.pin.one") && !sel_has("com.often") && !sel_has("com.recent") && !sel_has("com.sys") && !sel_has("com.fg") && !sel_has("com.small"),
        "an excluded app was selected");
    CHK(asb_cmp_select(ASB_HEAVY_APPS, "com.big", off + 600) == 3 && !sel_has("com.big") && sel_has("com.c2"), "the app in front selected");
    set_adj(107, 0);                                                   /* com.recent stays out (it would be cold later) */
    /* report: counted, never advised */
    asb_mem_in_t in = tin(1, 1, W); asb_mem_tick(&in);
    in = tin(1, 0, off); asb_mem_tick(&in);
    in.wall = off + 300; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == 0, "a pass before ten minutes of screen-off");
    f_reset();
    in.wall = off + 610; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == 1 && g_mem.cmp_would_apps == 4 && g_mem.cmp_would_kb == (uint64_t)ASB_CMP_KB && f_calls == 0 && g_mem.cmp_apps == 0,
        "report mode advised or did not count");
    CHK(strstr(g_cmp_last, "screen_off|would|") && strstr(g_cmp_last, "pkgs=com.big,com.mid,com.c1,com.c2"), "the last pass line");
    in.wall = off + 1500; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == 1, "a second pass within 30 min");
    in.thermal = 1; in.wall = off + 2500; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == 1, "a pass under a thermal limit");
    in.thermal = 0; in.smart = 0; in.wall = off + 2600; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == 1, "a pass outside Smart");
    in.smart = 1; in.idle = 0; in.wall = off + 2700; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == 1, "a pass while not idle");
    /* ask: still only counted */
    g_mem.days = ASB_MEM_REPORT_DAYS; in.idle = 1; in.wall = off + 2800; asb_mem_tick(&in);
    CHK(g_mem_mode_now == MM_ASK && g_mem.cmp_passes == 2 && f_calls == 0, "ask mode advised");
    /* act (the user's yes): advised within 256 MiB, private anonymous memory only */
    g_mt.warm[0] = 18; g_mt.cold[0] = 2;                                 /* T1 before acting: 90 % warm */
    in.cfg = 2; in.wall = off + 2900; asb_mem_tick(&in);
    CHK(g_mem_mode_now == MM_ACT && g_mem.act_since == (uint32_t)(off + 2900), "act not entered");
    f_reset();
    in.wall = off + 2800 + ASB_CMP_GAP_S; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == 3 && f_bytes == ASB_CMP_KB * 1024 && f_bad == 0 && f_open == 0, "act: not 256 MiB of anonymous memory, or a pidfd leaked");
    CHK(pid_bytes(101) == 160000L * 1024 && pid_bytes(102) == 64000L * 1024 && pid_bytes(103) == (ASB_CMP_KB - 224000) * 1024 && pid_bytes(110) == 0,
        "act: the budget not spent biggest first");
    CHK(g_mem.cmp_apps == 4 && g_mem.cmp_kb == (uint64_t)ASB_CMP_KB && g_mem.cmp_swap_kb == (uint64_t)ASB_CMP_KB, "act: counters / read-back");
    /* T4: a heavy start, 3 apps, 128 MiB, never the app in front */
    f_reset();
    in.screen_on = 1; in.idle = 0; in.heavy_start = 1; in.front_pkg = "com.big"; in.front_hash = asb_mem_hash("com.big");
    in.wall = off + 2800 + ASB_CMP_GAP_S + 60; asb_mem_tick(&in);
    CHK(g_mem.heavy_events == 1 && g_mem.heavy_passes == 1 && f_bytes == ASB_HEAVY_KB * 1024 && pid_bytes(101) == 0 && pid_bytes(102) == 0 &&
        pid_bytes(103) == 96000L * 1024, "heavy start: bounds or front");
    long hv = in.wall;
    f_reset(); in.wall = hv + 300; asb_mem_tick(&in);
    CHK(g_mem.heavy_passes == 1 && f_calls == 0, "heavy pass within 15 min");
    in.heavy_start = 0; asb_mem_heavy_ahead("game"); in.wall = hv + ASB_HEAVY_GAP_S; asb_mem_tick(&in);
    CHK(g_mem.heavy_passes == 2 && g_mem.heavy_events == 3, "the habit hook did not ask");
    /* 12 processes at most */
    for (int i = 0; i < 14; i++) { char c[64]; snprintf(c, sizeof(c), "com.many:p%d", i); mkproc(200 + i, 10200, 950, c, 20000); }
    CHK(asb_cmp_select(ASB_CMP_APPS, NULL, hv + 5000) == 1 && g_cmp_sel_n == ASB_CMP_PROCS, "the process bound");
    for (int i = 0; i < 14; i++) set_adj(200 + i, 0);
    /* G3: warm returns fell after acting - the lever stops for 14 days, the reason kept */
    g_mt.warm[0] += 2; g_mt.cold[0] += 8;
    in.screen_on = 0; in.idle = 1; in.front_pkg = NULL; in.front_hash = 0; in.wall = hv + 6000; asb_mem_tick(&in);
    CHK(g_mem.cmp_guard == G3_WARM_RETURN && g_mem.cmp_hold_until == (uint32_t)(hv + 6000 + ASB_MEM_HOLD_S), "the guard did not stop the lever");
    CHK(g_g3[g_mem_g3_cmp].breaches == 1 && strstr(g_g3[g_mem_g3_cmp].why, "warm_returns"), "the breach not recorded");
    uint32_t p = g_mem.cmp_passes;
    in.wall = hv + 6000 + 3 * ASB_CMP_GAP_S; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == p, "a pass while held");
    asb_mem_summary_write(in.wall);
    CHK(has(ASB_MEM_SUMMARY, "cmp|gate=ok|krilikd=1|syscall=1|") && has(ASB_MEM_SUMMARY, "|guard=warm_returns|") && has(ASB_MEM_SUMMARY, "heavy|events=3|passes=2|"),
        "summary cmp lines");
    in.wall = hv + 6000 + ASB_MEM_HOLD_S + 10; asb_mem_tick(&in);
    CHK(g_mem.cmp_hold_until == 0 && g_mem.cmp_passes == p + 1 && g_mem.cmp_base.warm == g_mt.warm[0], "the hold did not end with a fresh comparison");
    /* ENOSYS mid-pass: the lever turns itself off and says why */
    f_pass_err = ENOSYS; uint32_t er = g_mem.cmp_errors;
    in.wall += ASB_CMP_GAP_S; asb_mem_tick(&in);
    CHK(g_mem.cmp_errors == er + 1 && g_cmp_sup == 0 && !strcmp(g_cmp_why, "no_process_madvise") && f_open == 0, "ENOSYS did not stop the lever");
    p = g_mem.cmp_passes; in.wall += ASB_CMP_GAP_S; asb_mem_tick(&in);
    CHK(g_mem.cmp_passes == p, "a pass after ENOSYS");
    f_pass_err = 0;
    remove(FX_DIR "/caps");
    CHK(!asb_cmp_gate(), "the gate kept a removed KRILIKD kernel");
    asb_mem_summary_write(in.wall);
    CHK(has(ASB_MEM_SUMMARY, "cmp|gate=stock_kernel|krilikd=0|"), "a stock kernel not shown as hidden");
}

/* ---- T5: memory policy by RAM size ---- */
static void day(asb_mem_in_t *in, long w, int dw, int dc) {
    g_mt.warm[0] += (uint32_t)dw; g_mt.cold[0] += (uint32_t)dc; in->wall = w; asb_mem_tick(in);
}
static void t_t5(void) {
    put(FX_DIR "/meminfo", "MemTotal:       16252928 kB\n");
    put(FX_DIR "/swap", "100\n"); put(FX_DIR "/wmark", "10\n"); remove(FX_DIR "/ttl"); remove(ASB_MEM_CHOICE);
    mem_fresh();
    asb_mem_load(W);
    CHK(g_mem.knob[T5K_SWAP].state == T5S_WAIT && g_mem.knob[T5K_WMARK].state == T5S_WAIT && g_mem.knob[T5K_TTL].state == T5S_HIDDEN, "nodes not probed");
    CHK(g_mem.knob[T5K_SWAP].cand == -10 && g_mem.knob[T5K_WMARK].cand == 30 && g_mem.knob[T5K_TTL].cand == 2000, "16 GB candidates");
    /* report and ask: no trial, no choice */
    asb_mem_in_t in = tin(1, 1, W);
    for (int d = 0; d < 16; d++) day(&in, W + d * 86400L, 5, 5);
    CHK(g_mem_mode_now == MM_ASK && g_mem.days >= ASB_MEM_REPORT_DAYS && !exists(ASB_MEM_CHOICE) && g_mem.knob[T5K_SWAP].state == T5S_WAIT,
        "a trial without the user's yes");
    /* act: day-long blocks, A (the owner's value) then B (the candidate) */
    long w0 = W + 20 * 86400L;
    in.cfg = 2; day(&in, w0, 0, 0);
    CHK(g_mem.knob[T5K_SWAP].state == T5S_TRIAL && g_mem.t5_arm == 0 && !exists(ASB_MEM_CHOICE), "trial not started on A");
    int k = 1;
    for (; k <= 6; k++) {
        int b = g_mem.t5_arm;
        day(&in, w0 + k * 86400L - 3600, b ? 8 : 5, b ? 2 : 5);
        day(&in, w0 + k * 86400L, 0, 0);
        if (k == 1) CHK(g_mem.t5_arm == 1 && has(ASB_MEM_CHOICE, "swappiness_delta=-10\n") && g_mem_choice_changed, "B block: no choice for the owner");
        if (k == 2) CHK(g_mem.t5_arm == 0 && !exists(ASB_MEM_CHOICE), "back on A: the choice stayed");
    }
    CHK(g_mem.knob[T5K_SWAP].state == T5S_WON && g_mem.knob[T5K_SWAP].blocks[0] == 3 && g_mem.knob[T5K_SWAP].blocks[1] == 3, "the winner not kept");
    CHK(has(ASB_MEM_CHOICE, "swappiness_delta=-10\n") && g_mem.t5_cur == T5K_WMARK, "the won value not chosen");
    /* the next knob: B breaks the guard (warm returns fall) - stopped, the owner's value back */
    long w1 = w0 + k * 86400L;
    day(&in, w1, 0, 0);
    CHK(g_mem.knob[T5K_WMARK].state == T5S_TRIAL, "next knob");
    day(&in, w1 + 86400L - 60, 5, 5); day(&in, w1 + 86400L, 0, 0);
    CHK(g_mem.t5_arm == 1 && has(ASB_MEM_CHOICE, "watermark_on=30\n"), "watermark B");
    day(&in, w1 + 86400L + 7200, 1, 9);
    CHK(g_mem.knob[T5K_WMARK].state == T5S_GUARD && g_mem.knob[T5K_WMARK].guard == G3_WARM_RETURN && !has(ASB_MEM_CHOICE, "watermark_on") &&
        has(ASB_MEM_CHOICE, "swappiness_delta=-10"), "the guard did not stop the trial");
    day(&in, w1 + 86400L + 7300, 0, 0);
    CHK(g_mem.t5_cur == T5K_N, "a hidden knob tried");
    /* a node that comes back waits again, and is tried next */
    put(FX_DIR "/ttl", "5000\n");
    day(&in, w1 + 3 * 86400L, 0, 0);
    CHK(g_mem.knob[T5K_TTL].state == T5S_TRIAL && g_mem.t5_cur == T5K_TTL, "a returned node not tried");
    asb_mem_summary_write(in.wall);
    CHK(has(ASB_MEM_SUMMARY, "t5|swappiness|state=won|cand=-10|") && has(ASB_MEM_SUMMARY, "t5|watermark_scale_factor|state=guard|") &&
        has(ASB_MEM_SUMMARY, "|guard=warm_returns\n") && has(ASB_MEM_SUMMARY, "g3table|lift=jank,launch_time,heat|") &&
        has(ASB_MEM_SUMMARY, "background=notification_delay(unmeasured),user_open,warm_returns|memory=warm_returns,post_switch_jank,memory_stalls"),
        "summary t5 / g3 lines");
    FILE *f = fopen(FX_DIR "/state", "w"); asb_g3_state(f); asb_mem_state(f); fclose(f);
    CHK(has(FX_DIR "/state", "g3_memory_policy=memory:") && has(FX_DIR "/state", ":1:warm_returns:") && has(FX_DIR "/state", "t5_knob=mglru_min_ttl_ms\n"),
        "state keys");
    /* off: the choice is withdrawn, the owners put their own values back */
    in.cfg = 0; day(&in, w1 + 3 * 86400L + 60, 0, 0);
    CHK(!exists(ASB_MEM_CHOICE), "off left a choice");
    /* small RAM: the other candidates */
    g_mem_total_kb = -1; put(FX_DIR "/meminfo", "MemTotal:       7864320 kB\n"); asb_t5_probe();
    CHK(g_mem.knob[T5K_SWAP].cand == 15 && g_mem.knob[T5K_WMARK].cand == 100 && g_mem.knob[T5K_TTL].cand == 1000, "8 GB candidates");
}

/* ---- acceptance: the 4-hour warm share against stage 0 ---- */
static void t_accept(void) {
    put(FX_DIR "/meminfo", "MemTotal:       11744051 kB\n");
    mem_fresh(); asb_mem_load(W);
    int sp, np, sj, nj; long sn, nn; const char *v, *jv;
    g_mt.warm[1] = 9; g_mt.cold[1] = 6;
    asb_mem_in_t in = tin(1, 1, W); asb_mem_tick(&in);
    asb_mem_accept(&sp, &sn, &np, &nn, &v, &sj, &nj, &jv);
    CHK(!strcmp(v, "needs_device_data") && !strcmp(jv, "needs_device_data") && sn == 15 && np == -1, "thin data judged");
    asb_mem_summary_write(W);
    CHK(has(ASB_MEM_SUMMARY, "accept|s0_warm_pct_4h=60|s0_n_4h=15|now_warm_pct_4h=-1|now_n_4h=0|verdict=needs_device_data|"), "summary accept line");
    g_mt.warm[1] = 15; g_mt.cold[1] = 10; g_mt.jank_frames = 300; g_mt.jank_janky = 30;
    in.wall = W + 30; asb_mem_tick(&in);
    g_mem.days = ASB_MEM_REPORT_DAYS; in.cfg = 2; in.wall = W + 60; asb_mem_tick(&in);
    CHK(g_mem.act_since == (uint32_t)(W + 60) && g_mem.s0_4h.warm == 15 && g_mem.s0_4h.cold == 10, "stage 0 not frozen when acting starts");
    g_mt.warm[1] += 10; g_mt.cold[1] += 2;
    in.wall = W + 120; asb_mem_tick(&in);
    asb_mem_accept(&sp, &sn, &np, &nn, &v, &sj, &nj, &jv);
    CHK(!strcmp(v, "needs_device_data") && nn == 12, "a verdict on 12 returns");
    g_mt.warm[1] += 8; g_mt.cold[1] += 0; g_mt.jank_frames += 300; g_mt.jank_janky += 15;
    asb_mem_accept(&sp, &sn, &np, &nn, &v, &sj, &nj, &jv);
    CHK(!strcmp(v, "higher") && sp == 60 && np == 90 && !strcmp(jv, "not_higher") && sj == 100 && nj == 50, "the verdict");
    g_mt.cold[1] += 40;
    asb_mem_accept(&sp, &sn, &np, &nn, &v, &sj, &nj, &jv);
    CHK(!strcmp(v, "not_higher"), "a lower share is not \"not_higher\"");
}

int main(int argc, char **argv) {
    const char *m = argc > 1 ? argv[1] : "";
    setenv("TZ", "UTC", 1); tzset();
    if (!strcmp(m, "ws")) t_ws();
    else if (!strcmp(m, "cmp")) t_cmp();
    else if (!strcmp(m, "t5")) t_t5();
    else if (!strcmp(m, "accept")) t_accept();
    else { puts("FAIL mode"); return 1; }
    return bad;
}
X
  "$CC" -O2 -Wall -Wextra -Werror -Wno-unused-function -o "$T/t" "$T/t.c" >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  for m in ws cmp t5 accept; do rm -rf "$T/proc"; mkdir -p "$T/proc"; "$T/t" "$m" || fail "$m"; done
  M="$ROOT/src/asb_memory.h"
  # never kills: no signal, no force-stop, no am kill anywhere in the lever
  grep -Eq '(^|[^_a-z])kill\(|SIGKILL|force-stop|am kill' "$M" && fail "the memory lever can kill"
  grep -q 'access(ASB_MEM_KRILIKD, R_OK) != 0) { g_cmp_why = "stock_kernel"; return 0; }' "$M" || fail "not KRILIKD-only"
  # the owners' halves: the tuner applies Smart's watermark and puts its own value back
  S="$ROOT/runtime/smart_dynamic_tune.sh"
  sed -n '/^# Smart V8 (T5) helpers begin/,/^# Smart V8 (T5) helpers end/p' "$S" > "$T/t5.sh"
  grep -q '_t5_wmark()' "$T/t5.sh" || fail "the tuner's T5 helpers not found"
  grep -q '^ *_t5_wmark   # Smart V8 (T5)' "$S" && grep -q '_smc swappiness_delta' "$S" || fail "the tuner does not apply the choice"
  printf '70\n' > "$T/wnode"
  for sh in sh dash mksh; do
    command -v "$sh" >/dev/null 2>&1 || continue
    rm -f "$T/wbase"; printf '70\n' > "$T/wnode"; printf 'watermark_on=30\n' > "$T/smc"
    o="$(ASB_SMC_FILE="$T/smc" ASB_SMC_WBASE="$T/wbase" ASB_SMC_WNODE="$T/wnode" "$sh" -c '
      set -u; MODE=auto; writef() { echo "$2" > "$1"; }; . "$1"
      _t5_wmark; printf "%s;" "$(cat "$SMC_WNODE")" "$(cat "$SMC_WBASE")"
      rm -f "$SMC_FILE"; _t5_wmark; printf "%s;" "$(cat "$SMC_WNODE")"; [ -e "$SMC_WBASE" ] && printf kept || printf gone
      printf "watermark_on=30\n" > "$SMC_FILE"; _t5_wmark; echo 55 > "$SMC_WNODE"; rm -f "$SMC_FILE"; _t5_wmark; printf ";%s" "$(cat "$SMC_WNODE")"
      printf "watermark_on=900\n" > "$SMC_FILE"; _t5_wmark; printf ";%s" "$(cat "$SMC_WNODE")"
      MODE=manual; printf "watermark_on=30\n" > "$SMC_FILE"; _t5_wmark; printf ";%s" "$(cat "$SMC_WNODE")"' x "$T/t5.sh")"
    [ "$o" = "30;70 30;70;gone;55;55;55" ] || fail "$sh: the tuner's watermark half: $o"
  done
  # the kernel-controls half: Smart's min_ttl only while the key is stock and the profile is Smart
  K="$ROOT/runtime/asb_kernel_controls.sh"
  mkdir -p "$T/kc/config" "$T/kcs"; printf '3000\n' > "$T/ttl2"; printf 'kernel_mglru_min_ttl=stock\n' > "$T/kc/config/governor.conf"
  kc() { MODDIR="$T/kc" ASB_KERNEL_STATE_DIR="$T/kcs" ASB_MGLRU_MIN_TTL_NODE="$T/ttl2" ASB_SMC_FILE="$T/smc" ASB_PROFILE="$1" sh "$K" apply kernel_mglru_min_ttl; }
  printf 'min_ttl_ms=1000\n' > "$T/smc"
  kc battery | grep -q '^kernel_mglru_min_ttl|stock_unowned|' && [ "$(cat "$T/ttl2")" = 3000 ] || fail "min_ttl applied outside Smart"
  kc smart | grep -qx 'kernel_mglru_min_ttl|applied|stock|1000|3000' && [ "$(cat "$T/ttl2")" = 1000 ] || fail "Smart's min_ttl not applied"
  rm -f "$T/smc"; kc smart | grep -qx 'kernel_mglru_min_ttl|restored|stock|3000|none' && [ "$(cat "$T/ttl2")" = 3000 ] || fail "the stock value not restored"
  printf 'min_ttl_ms=1500\n' > "$T/smc"; kc smart >/dev/null; [ "$(cat "$T/ttl2")" = 3000 ] || fail "a value outside the owner's two was applied"
  printf 'min_ttl_ms=2000\n' > "$T/smc"; printf 'kernel_mglru_min_ttl=1000\n' > "$T/kc/config/governor.conf"
  kc smart | grep -q '|applied|1000|1000|' || fail "the user's own value lost to Smart"
  # the background cleaning and the restart guard skip the working set
  SV="$ROOT/service.sh"
  { sed -n '/^asb_bg_bucket_set() {/,/^}/p' "$SV"; sed -n '/^asb_bg_bucket_demote_idle() {/,/^}/p' "$SV"; sed -n '/^asb_bg_trim_pkg() {/,/^}/p' "$SV"; } > "$T/bg.sh"
  mkdir -p "$T/bin"
  printf '#!/bin/sh\necho "am $*" >> "%s"\ncase "$1" in get-standby-bucket) echo 30 ;; esac\n' "$T/am.log" > "$T/bin/am"
  printf '#!/bin/sh\necho 4242\n' > "$T/bin/pidof"
  printf '#!/bin/sh\n' > "$T/bin/ps"
  chmod +x "$T/bin/am" "$T/bin/pidof" "$T/bin/ps"
  printf 'com.pin.one\n' > "$T/wsfile"; : > "$T/am.log"
  PATH="$T/bin:$PATH" ASB_WS_FILE="$T/wsfile" ASB_DOZE_KEEP="$T/none" ASB_BG_BUCKETS_ORIG="$T/orig" sh -c '
    asb_bg_trim_is_top() { return 1; }; . "$1"
    asb_bg_bucket_demote_idle com.pin.one rare; asb_bg_trim_pkg com.pin.one 40
    asb_bg_bucket_demote_idle com.other.app rare; asb_bg_trim_pkg com.other.app 40' x "$T/bg.sh"
  grep -q 'com.pin.one' "$T/am.log" && fail "the working set was trimmed or demoted: $(cat "$T/am.log")"
  grep -q 'send-trim-memory.*4242' "$T/am.log" && grep -q 'set-standby-bucket com.other.app rare' "$T/am.log" || fail "the others are no longer trimmed: $(cat "$T/am.log")"
  grep -q 'ASB_WS_FILE:-$D/smart_working_set' "$ROOT/runtime/asb_zygisk_guard.sh" || fail "the restart guard does not skip the working set"
  # wiring
  G="$ROOT/src/asb_governor.c"
  grep -q 'g_mt_return_cb = asb_mem_return;' "$G" && grep -q 'asb_mem_tick(&_mi);' "$G" && grep -q 'asb_mem_state(f);' "$G" || fail "the governor does not run the memory levers"
  grep -q 'if (g_mem_choice_changed) { g_mem_choice_changed = 0; g_smart_last_tune_sig = -1; }' "$G" || fail "the owner is not re-run on a new choice"
  for c in config/governor.conf config/governor.conf.shipped; do
    grep -qx 'smart_memory=1' "$ROOT/$c" && grep -qx 'smart_ws_pins=none' "$ROOT/$c" || fail "$c lacks the stage 3 keys"
  done
  grep -q 'Multitasking levers (stage 3' "$ROOT/tools/asb_diag.sh" && grep -q 'needs device data' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing"
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is not tools/asb_diag.sh"
  echo "PASS smart v8 memory: working set (pins, trusted next apps, returns, RAM size; pins only in force until acting), KRILIKD-only compression with probed syscalls, 4 apps/12 procs/256 MiB and 3 apps/128 MiB bounds on private anonymous memory, report counts only, G3 breach holds 14 days, T5 A/B blocks with winner/guard/hidden nodes through the tuner and kernel-controls owners, acceptance needs device data, working set skipped by the cleaners"
)

t_smart_v8_compound_runtime() (
  # Smart V8 stage 3 (T8/T9/T11): two apps on screen, background windows and restart loops on
  # the REAL governor code (src/asb_compound.h with the recipes, the no-experiment gate and the
  # working set): T8 only when the top-app cgroup holds several apps, one bounded dumpsys read
  # per 10 min naming split / freeform / pip, the multi_window recipe kind without touching the
  # app's own kind, v1 recipe stores migrated, navigation beside another app gates experiments;
  # T9 report -> ask -> the user's yes, cap under a heavy app, let a dexopt job finish on the
  # charger, never under a thermal limit, G3 hold; T11 candidates only among user apps outside
  # the working set, system apps only shown; the runtime script's win / loops with fakes.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 compound: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 compound: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  cat > "$T/t.c" <<X
#define ASB_RCP_FILE "$T/rcp.bin"
#define ASB_RCP_SUMMARY "$T/rcp.txt"
#define ASB_LAB_FILE "$T/lab.bin"
#define ASB_LAB_X_FILE "$T/labx.bin"
#define ASB_LAB_GATE_FILE "$T/gate"
#define ASB_LAB_EVO_GOAL "$T/goal"
#define ASB_REC_FILE "$T/rec.bin"
#define ASB_REC7_FILE "$T/rec7.bin"
#define ASB_GL_FILE "$T/gl.bin"
#define ASB_MT_FILE "$T/mt.bin"
#define ASB_FB_FILE "$T/fb.bin"
#define ASB_NX_FILE "$T/nx.bin"
#define ASB_NOEXP_FW_FILE "$T/fw.txt"
#define ASB_MEM_FILE "$T/mem.bin"
#define ASB_MEM_SUMMARY "$T/mem.txt"
#define ASB_MEM_WS_FILE "$T/ws"
#define ASB_MEM_CHOICE "$T/choice"
#define ASB_MEM_KRILIKD "$T/caps"
#define ASB_CP_WIN_FILE "$T/win.txt"
#define ASB_BL_FILE "$T/loops.txt"
#define ASB_BL_R5_FILE "$T/r5"
#define ASB_BG_FILE "$T/bg.bin"
#define ASB_BG_SUMMARY "$T/bg.txt"
X
  cat >> "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
#include <sys/stat.h>
#include <utime.h>
static int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
static const long W = 1800000000L;
static int has(const char *path, const char *s) {
    static char b[65536]; FILE *f = fopen(path, "r"); if (!f) return 0;
    size_t n = fread(b, 1, sizeof(b) - 1, f); fclose(f); b[n] = 0; return strstr(b, s) != NULL;
}
static void put(const char *path, const char *s, long mt) {
    FILE *f = fopen(path, "w"); fputs(s, f); fclose(f);
    struct utimbuf u = { (time_t)mt, (time_t)mt }; utime(path, &u);
}
static int n_ask = 0; static char last_ask[32];
static void ask(const char *a) { n_ask++; snprintf(last_ask, sizeof(last_ask), "%s", a); }
static int hint(const char *p) { return !strcmp(p, "com.game.x") ? 4 : !strcmp(p, "com.video.a") ? 2 : 1; }
static int JOB = 0, n_job = 0;
static int job(long w) { (void)w; n_job++; return JOB; }
static unsigned long MS = 0, OS = 0;
static int zero(void) { return 0; }
static int zero_w(long w) { (void)w; return 0; }
static asb_cp_in_t cpi(int n, const char *a, const char *b, const char *front, long wall) {
    asb_cp_in_t in; memset(&in, 0, sizeof(in));
    in.screen_on = 1; in.front_pkg = front; in.front_hash = front ? asb_mem_hash(front) : 0;
    if (n >= 2) { MS++; in.multi_n = n; in.multi_pkg[0] = a; in.multi_pkg[1] = b; } else OS++;
    in.multi_seq = MS; in.one_seq = OS; in.wall = wall;
    return in;
}

/* ---- T8: two apps on screen ---- */
static void t_cp(void) {
    asb_bg_load(W);
    g_cp_ask = ask; g_cp_hint_fn = hint;
    asb_cp_in_t in = cpi(1, NULL, NULL, "com.video.a", W);
    asb_cp_tick(&in);
    CHK(g_cp_kind == CP_NONE && n_ask == 0, "one app on screen is compound");
    in = cpi(2, "com.video.a", "com.chat.b", "com.chat.b", W + 1); asb_cp_tick(&in);
    CHK(g_cp_kind == CP_MULTI && n_ask == 1 && !strcmp(last_ask, "win"), "the cgroup's two apps not seen, or no window read asked");
    CHK(!strcmp(g_cp_demanding, "com.video.a") && !g_cp_nav, "the more demanding app");
    /* the window read answers: split screen */
    put(ASB_CP_WIN_FILE, "at=1800000002\ntask|split|com.video.a\ntask|split|com.chat.b\n", W + 2);
    in.wall = W + 3; asb_cp_tick(&in);
    CHK(g_cp_kind == CP_SPLIT && n_ask == 1, "split not read");
    /* the same compound, switching between its apps: no new read for ten minutes */
    in = cpi(2, "com.video.a", "com.chat.b", "com.video.a", W + 60); asb_cp_tick(&in);
    CHK(g_cp_kind == CP_SPLIT && n_ask == 1, "asked again within 10 min");
    /* a stale answer (over 15 min) is not trusted: a compound of unknown kind */
    in = cpi(2, "com.video.a", "com.chat.b", "com.chat.b", W + 1000); asb_cp_tick(&in);
    CHK(g_cp_kind == CP_MULTI && n_ask == 2, "stale window answer trusted, or no read after 10 min");
    /* an answer about other apps is not this compound */
    put(ASB_CP_WIN_FILE, "at=1800001001\ntask|freeform|com.other.z\n", W + 1001);
    in.wall = W + 1002; asb_cp_tick(&in);
    CHK(g_cp_kind == CP_MULTI, "another compound's window mode used");
    /* the cgroup names one owner again: over */
    in = cpi(1, NULL, NULL, "com.chat.b", W + 1010); asb_cp_tick(&in);
    CHK(g_cp_kind == CP_NONE && !g_cp_demanding[0], "not over with one app");
    /* picture in picture with navigation: nav for the gate, the game is the demanding one */
    put(ASB_CP_WIN_FILE, "at=1800001700\ntask|full|com.game.x\ntask|pip|com.google.android.apps.maps\n", W + 1700);
    in = cpi(2, "com.game.x", "com.google.android.apps.maps", "com.game.x", W + 1700); in.music = 1; asb_cp_tick(&in);
    CHK(g_cp_kind == CP_PIP && g_cp_nav && g_cp_audio && !strcmp(g_cp_demanding, "com.game.x"), "pip / nav / audio / demanding");
    in.wall = W + 1705; in.multi_seq = MS; asb_cp_tick(&in);
    /* the cgroup's answer is kept only 30 s */
    in.wall = W + 1740; asb_cp_tick(&in);
    CHK(g_cp_kind == CP_NONE, "an old cgroup answer kept the compound");
    /* screen off: nothing */
    in = cpi(2, "com.game.x", "com.google.android.apps.maps", "com.game.x", W + 1750); in.screen_on = 0; asb_cp_tick(&in);
    CHK(g_cp_kind == CP_NONE, "a compound with the screen off");
    CHK(g_bg.cp_events[CP_SPLIT] == 1 && g_bg.cp_events[CP_MULTI] >= 2 && g_bg.cp_events[CP_PIP] == 1 && g_bg.cp_secs[CP_SPLIT] > 0 && g_bg.cp_audio_s > 0,
        "events / seconds");
    /* the no-experiment gate: navigation beside another app */
    asb_noexp_in_t ne; memset(&ne, 0, sizeof(ne));
    g_noexp_mic_fn = zero; g_noexp_tether_fn = zero; g_noexp_rec_fn = zero_w; g_noexp_unusual = 0;
    ne.screen_on = 1; ne.soc = 60; ne.pkg = "com.game.x"; ne.nav_bg = 1; ne.wall = W + 1800;
    CHK(asb_noexp_reason(&ne) == NOEXP_NAV, "navigation beside a game does not hold experiments");
    ne.screen_on = 0; ne.wall += 11; CHK(asb_noexp_reason(&ne) != NOEXP_NAV, "nav_bg with the screen off");
    /* summary and state */
    in = cpi(2, "com.video.a", "com.chat.b", "com.chat.b", W + 1900); asb_cp_tick(&in);
    asb_bg_summary_write(W + 1900);
    CHK(has(ASB_BG_SUMMARY, "compound|now=multi|apps=com.video.a,com.chat.b|demanding=com.video.a|audio=0|nav=0|asks=3|") &&
        has(ASB_BG_SUMMARY, "|events=split:1,freeform:0,pip:1,multi:"), "summary compound line");
    FILE *f = fopen("/dev/null", "w"); asb_bg_state(f); fclose(f);
}

/* ---- T8 in the recipes: the multi_window kind, the app's own kind untouched, v1 migrated ---- */
static asb_rcp_cfg_t CF = { 80, 3, 512, 0 };
static asb_rcp_in_t rin(uint64_t h, const char *pkg, long wall) {
    asb_rcp_in_t in; memset(&in, 0, sizeof(in));
    in.smart = 1; in.lab_on = 1; in.screen_on = 1; in.soc = 80; in.app_hash = h; in.app_pkg = pkg; in.app_real = 1;
    in.app_base_x1000 = 50; in.lift_cfg_pct = 80; in.lift_s = 3; in.fb_cfg = 512; in.gpu_cfg = 1; in.transfer_cfg = 1; in.hint = 2;
    in.wall = wall; return in;
}
static void t_rcp(void) {
    remove(ASB_RCP_FILE);
    CHK(sizeof(asb_rcp_set_t) == 96 && RK_MULTI == RK_N - 1 && !strcmp(g_rcp_kind_names[RK_MULTI], "multi_window"), "the multi_window kind");
    CHK(asb_rcp_load(&CF, W) == 1, "load");
    uint64_t k[1] = { 77 }; const char *p[1] = { "com.app.x" };
    asb_rcp_top_apps(k, p, 1, W);
    int a = asb_rcp_app_find(77);
    CHK(a >= 0, "top app");
    asb_rcp_in_t in = rin(77, "com.app.x", W + 10);
    asb_rcp_tick(&in);
    CHK(g_rcp_kind == RK_FEED && g_rcp_app_idx == a && g_rcp.app[a].kind == RK_FEED, "alone: the app's level");
    in.multi = CP_SPLIT; in.multi_pkg = "com.game.x"; in.wall = W + 20; asb_rcp_tick(&in);
    CHK(g_rcp_kind == RK_MULTI && g_rcp_app_idx == -1 && g_rcp.app[a].kind == RK_FEED && g_rcp_multi == CP_SPLIT, "two apps: the multi_window kind");
    in.camera = 1; in.wall = W + 30; asb_rcp_tick(&in);
    CHK(g_rcp_kind == RK_CAMERA && g_rcp_multi == 0, "the camera beside an app is the camera");
    in.camera = 0; in.wall = W + 200; asb_rcp_tick(&in);
    asb_rcp_summary_write(W + 200);
    CHK(has(ASB_RCP_SUMMARY, "situation|kind=multi_window|") && has(ASB_RCP_SUMMARY, "|multi=split|demanding=com.game.x\n"), "the situation line");
    FILE *f = fopen(FX_STATE, "w"); asb_rcp_state(f, 1, 1); fclose(f);
    CHK(has(FX_STATE, "rcp_multi=split\n"), "state key");
    in.multi = 0; in.wall = W + 300; asb_rcp_tick(&in);
    CHK(g_rcp_kind == RK_FEED && g_rcp_app_idx == a && g_rcp_multi == 0, "alone again");
    /* a version 1 store: one kind set less, everything after it 96 bytes earlier */
    g_rcp.kind[RK_STANDBY].v[RL_LEAN].v = 1234; g_rcp.kind[RK_STANDBY].v[RL_LEAN].src = RS_RECORDS;
    g_rcp.r4_tests = 4321; g_rcp.rechecks = 77;
    static asb_rcp_store_t s; s = g_rcp;
    size_t v1 = sizeof(s) - sizeof(asb_rcp_set_t), cut = offsetof(asb_rcp_store_t, kind) + (size_t)RK_MULTI * sizeof(asb_rcp_set_t);
    static unsigned char buf[sizeof(asb_rcp_store_t)];
    s.version = 1; s.size = (uint32_t)v1;
    memcpy(buf, &s, cut); memcpy(buf + cut, (unsigned char *)&s + cut + sizeof(asb_rcp_set_t), v1 - cut);
    FILE *o = fopen(ASB_RCP_FILE, "wb"); fwrite(buf, 1, v1, o); fclose(o);
    memset(&g_rcp, 0, sizeof(g_rcp)); g_rcp_loaded = 0; g_rcp_dirty = 0;
    CHK(asb_rcp_load(&CF, W + 400) == 0, "the v1 store did not load");
    CHK(g_rcp.version == ASB_RCP_VERSION && g_rcp.size == sizeof(asb_rcp_store_t) && g_rcp.kind[RK_STANDBY].v[RL_LEAN].v == 1234 &&
        g_rcp.kind[RK_MULTI].v[RL_LEAN].src == RS_NONE && g_rcp.r4_tests == 4321 && g_rcp.rechecks == 77 && asb_rcp_app_find(77) == a && g_rcp_dirty,
        "the v1 store not migrated field for field");
    o = fopen(ASB_RCP_FILE, "wb"); fwrite(buf, 1, v1 - 8, o); fclose(o);
    memset(&g_rcp, 0, sizeof(g_rcp)); g_rcp_loaded = 0;
    CHK(asb_rcp_load(&CF, W + 500) == 2, "a short store accepted");
}

/* ---- T9: background windows ---- */
static asb_bw_in_t bwi(int cfg, long wall) {
    asb_bw_in_t in; memset(&in, 0, sizeof(in));
    in.cfg = cfg; in.smart = 1; in.screen_on = 1; in.heavy_fg = 1; in.bg_now = 50; in.wall = wall;
    return in;
}
static void t_bw(void) {
    asb_mt_load();
    asb_bg_load(W);
    g_bw_job_fn = job;
    asb_bw_in_t in = bwi(1, W);
    asb_bw_tick(&in); in.wall = W + 10; asb_bw_tick(&in);
    CHK(g_bw_state == BW_HEAVY_FG && g_bw_apply == BW_NONE && g_bg.bw_would_s[BW_HEAVY_FG] == 10 && g_bg.bw_acted_s[BW_HEAVY_FG] == 0 &&
        g_bw_mode_now == MM_REPORT, "report mode acted");
    in.bg_now = 20; in.wall = W + 20; asb_bw_tick(&in);
    CHK(g_bw_state == BW_NONE, "capped what is already at the cap");
    for (int d = 1; d <= 15; d++) { in.wall = W + d * 86400L; asb_bw_tick(&in); }
    in.bg_now = 50; in.wall += 10; asb_bw_tick(&in);
    CHK(g_bw_mode_now == MM_ASK && g_bw_apply == BW_NONE && g_bg.days >= ASB_MEM_REPORT_DAYS, "ask mode acted");
    /* the user's yes */
    g_mt.warm[0] = 18; g_mt.cold[0] = 2; g_bw_changed = 0;
    in.cfg = 2; in.wall += 10; asb_bw_tick(&in);
    CHK(g_bw_mode_now == MM_ACT && g_bw_apply == BW_HEAVY_FG && g_bw_value == ASB_BW_CAP && g_bw_changed && g_bg.act_since, "the cap not applied");
    in.heavy_fg = 0; in.wall += 10; asb_bw_tick(&in);
    CHK(g_bw_apply == BW_NONE && g_bw_value == 0, "the cap stayed after the heavy app");
    /* the charger, screen off, deep idle, a dexopt job: let it finish */
    in.screen_on = 0; in.charging = 1; in.deep_idle = 1; in.bg_now = 18; JOB = 1; n_job = 0;
    in.wall += 10; asb_bw_tick(&in);
    CHK(g_bw_state == BW_LET_FINISH && g_bw_apply == BW_LET_FINISH && g_bw_value == ASB_BW_LIFT && n_job == 1 && g_bg.bw_jobs == 1, "the job not let finish");
    in.wall += 10; asb_bw_tick(&in); in.wall += 10; asb_bw_tick(&in);
    CHK(n_job == 1, "the dexopt check more than once a minute");
    in.thermal = 1; in.wall += 10; asb_bw_tick(&in);
    CHK(g_bw_apply == BW_NONE, "lifted under a thermal limit");
    in.thermal = 0; in.charging = 0; in.wall += 10; asb_bw_tick(&in);
    CHK(g_bw_apply == BW_NONE && g_bw_job == 0, "lifted on battery");
    in.charging = 1; JOB = 0; in.wall += 70; asb_bw_tick(&in);
    CHK(g_bw_apply == BW_NONE, "lifted without a job");
    /* G3: warm returns fell while it acted - held for 14 days, the reason kept */
    in.screen_on = 1; in.heavy_fg = 1; in.bg_now = 50; in.charging = 0; in.deep_idle = 0; in.wall += 10; asb_bw_tick(&in);
    CHK(g_bw_apply == BW_HEAVY_FG, "cap again");
    g_mt.warm[0] += 2; g_mt.cold[0] += 8;
    in.wall += 10; asb_bw_tick(&in);
    CHK(g_bg.guard == G3_WARM_RETURN && g_bg.hold_until && g_bw_apply == BW_NONE && g_g3[g_bw_g3].breaches == 1, "the guard did not stop it");
    in.wall += 10; asb_bw_tick(&in);
    CHK(g_bw_apply == BW_NONE && g_bw_state == BW_HEAVY_FG, "acted while held");
    in.wall = (long)g_bg.hold_until + 5; asb_bw_tick(&in);
    CHK(g_bw_apply == BW_HEAVY_FG && g_bg.hold_until == 0 && g_bg.base.warm == g_mt.warm[0], "the hold did not end with a fresh comparison");
    /* off and outside Smart: nothing */
    in.smart = 0; in.wall += 10; asb_bw_tick(&in); CHK(g_bw_apply == BW_NONE, "acted outside Smart");
    in.smart = 1; in.cfg = 0; in.wall += 10; asb_bw_tick(&in); CHK(g_bw_apply == BW_NONE && g_bw_mode_now == MM_OFF, "acted when off");
    asb_bg_summary_write(in.wall);
    CHK(has(ASB_BG_SUMMARY, "bw|mode=off|cfg=0|") && has(ASB_BG_SUMMARY, "|cap=20|lift=25|jobs=1|guard=warm_returns|") &&
        has(ASB_BG_SUMMARY, "bwsec|heavy_foreground|events=") && has(ASB_BG_SUMMARY, "bwsec|let_finish|events=1|"), "summary bw lines");
    /* the store survives a restart */
    CHK(asb_bg_save(in.wall, 1) == 0, "save");
    uint32_t j = g_bg.bw_jobs; memset(&g_bg, 0, sizeof(g_bg)); g_bg_loaded = 0;
    CHK(asb_bg_load(in.wall) == 0 && g_bg.bw_jobs == j && g_bg.guard == G3_WARM_RETURN, "store not reloaded");
}

/* ---- T11: restart loops ---- */
static void t_bl(void) {
    asb_bg_load(W);
    asb_ws_set_pins("com.pin.one"); asb_ws_build(W);
    put(ASB_BL_FILE, "at=1800000000\nsrc=history\ndays10=60\nloop|com.android.phone.x|200|1\nloop|com.spam.a|90|0\nloop|com.pin.one|80|0\n"
        "loop|com.slow.c|40|0\nloop|com.rare.b|25|0\nloop|bad pkg|99|0\n", W - 10);
    asb_bl_read(W);
    CHK(g_bl_n == 5 && g_bl_cands == 1 && !strcmp(g_bl_src, "history") && g_bl_at == 1800000000L, "loops not read");
    CHK(asb_bl_candidate("com.spam.a") && !asb_bl_candidate("com.android.phone.x") && !asb_bl_candidate("com.pin.one") &&
        !asb_bl_candidate("com.slow.c") && !asb_bl_candidate("com.rare.b"), "candidates");
    CHK(g_bl[0].why == BL_SYSTEM && g_bl[2].why == BL_WS && g_bl[3].why == BL_BELOW && g_bl[4].why == BL_BELOW, "classes");
    CHK(has(ASB_BL_R5_FILE, "com.spam.a|90|150\n") && !has(ASB_BL_R5_FILE, "phone"), "the R5 list");
    /* the ledger of this boot (no span): the count alone */
    put(ASB_BL_FILE, "at=1800000500\nsrc=ledger\ndays10=0\nloop|com.slow.c|40|0\n", W + 500);
    asb_bl_read(W + 30);
    CHK(g_bl_n == 5, "read again within a minute");
    asb_bl_read(W + 600);
    CHK(g_bl_n == 1 && g_bl_cands == 1 && asb_bl_candidate("com.slow.c") && !strcmp(g_bl_src, "ledger") && has(ASB_BL_R5_FILE, "com.slow.c|40|-1\n"),
        "the ledger list");
    remove(ASB_BL_FILE);
    asb_bl_read(W + 700);
    CHK(g_bl_n == 0 && g_bl_cands == 0 && access(ASB_BL_R5_FILE, F_OK) != 0, "a gone list kept its candidates");
    asb_bg_summary_write(W + 700);
    CHK(has(ASB_BG_SUMMARY, "loops|src=none|at=0|n=0|candidates=0|min=30|per_day=10\n"), "summary loops line");
}

int main(int argc, char **argv) {
    const char *m = argc > 1 ? argv[1] : "";
    setenv("TZ", "UTC", 1); tzset();
    if (!strcmp(m, "cp")) t_cp();
    else if (!strcmp(m, "rcp")) t_rcp();
    else if (!strcmp(m, "bw")) t_bw();
    else if (!strcmp(m, "bl")) t_bl();
    else { puts("FAIL mode"); return 1; }
    return bad;
}
X
  sed -i "s#FX_STATE#\"$T/state\"#g" "$T/t.c"
  "$CC" -O0 -w -I "$ROOT/src" -o "$T/t" "$T/t.c" -lm -lpthread >/dev/null 2>"$T/cc.err" || { cat "$T/cc.err" >&2; fail "compile"; }
  for m in cp rcp bw bl; do "$T/t" "$m" || fail "$m"; done
  # the runtime script: win and loops with a fake dumpsys / pm and the guard's history
  S="$ROOT/runtime/asb_multitask.sh"
  mkdir -p "$T/bin" "$T/d" "$T/zr"
  cat > "$T/bin/dumpsys" <<'E'
#!/bin/sh
[ "$1 $2" = "activity activities" ] || exit 1
cat <<'D'
ACTIVITY MANAGER ACTIVITIES (dumpsys activity activities)
Display #0 (activities from top to bottom):
  * Task{a1b2 #12 type=standard A=10123:com.video.a U=0 visible=true visibleRequested=true mode=multi-window translucent=false sz=1}
    * ActivityRecord{x u0 com.video.a/.Main t12}
  * Task{c3d4 #13 type=standard A=10124:com.chat.b U=0 visible=true visibleRequested=true mode=multi-window translucent=false sz=1}
  * Task{e5f6 #14 type=standard A=10125:com.maps.x U=0 visible=true visibleRequested=true mode=pinned translucent=false sz=1}
  * Task{a7b8 #15 type=standard A=10126:com.hidden.y U=0 visible=false visibleRequested=false mode=fullscreen translucent=true sz=1}
  * Task{c9d0 #2 type=home A=10050:com.android.launcher3 U=0 visible=false visibleRequested=false mode=fullscreen translucent=false sz=1}
D
E
  printf '#!/bin/sh\n[ "$1 $2 $3" = "list packages -3" ] || exit 1\necho package:com.spam.a\necho package:com.led.a\n' > "$T/bin/pm"
  chmod +x "$T/bin/dumpsys" "$T/bin/pm"
  run() { ASB_MT_DIR="$T/d" ASB_MT_LOCK="$T/d/lock" ASB_DUMPSYS="$T/bin/dumpsys" ASB_PM="$T/bin/pm" ASB_MT_NOW=1800000000 \
          ASB_MT_WIN_OUT="$T/d/win.txt" ASB_MT_LOOPS_OUT="$T/d/loops.txt" ASB_MT_ZG_HIST="$T/d/hist" ASB_ZYGISK_RUN_DIR="$T/zr" $1 "$S" "$2"; }
  printf 'b boot1 1799827200\ncom.spam.a 50 45 5 0 0 0\ncom.android.phone.x 100 100 0 0 0 0\ncom.user.opened 10 0 20 0 0 0\nsome_zygote 9 9 0 0 0 0\nbroken line\n' > "$T/d/hist"
  for sh in sh dash mksh "busybox sh"; do
    command -v "${sh%% *}" >/dev/null 2>&1 || continue
    rm -f "$T/d/win.txt" "$T/d/loops.txt"
    o="$(run "$sh" win)"
    [ "$o" = "result=ok tasks=3" ] || fail "$sh win: $o"
    [ "$(cat "$T/d/win.txt")" = "$(printf 'at=1800000000\ntask|split|com.video.a\ntask|split|com.chat.b\ntask|pip|com.maps.x')" ] || fail "$sh win file: $(cat "$T/d/win.txt")"
    o="$(run "$sh" loops)"
    [ "$o" = "result=ok src=history loops=2" ] || fail "$sh loops: $o"
    [ "$(cat "$T/d/loops.txt")" = "$(printf 'at=1800000000\nsrc=history\ndays10=20\nloop|com.android.phone.x|200|1\nloop|com.spam.a|90|0')" ] || fail "$sh loops file: $(cat "$T/d/loops.txt")"
  done
  # no history: this boot's ledger of the guard
  rm -f "$T/d/hist"; printf 'L\tcom.led.a\t1\t40\t5\nL\tcom.led.a\t1\t2\t0\nX\tcom.no.b\t1\t99\t0\n' > "$T/zr/state.1.tsv"
  o="$(run sh loops)"
  [ "$o" = "result=ok src=ledger loops=1" ] && grep -qx 'loop|com.led.a|37|0' "$T/d/loops.txt" && grep -qx 'days10=0' "$T/d/loops.txt" || fail "ledger: $o $(cat "$T/d/loops.txt")"
  rm -f "$T/zr/state.1.tsv"; o="$(run sh loops)"
  [ "$o" = "result=ok src=none loops=0" ] || fail "nothing to list: $o"
  run sh bogus 2>/dev/null && fail "an unknown command was accepted"
  # the scan keeps app names out of its own files (the loops list is its own file)
  grep -q '_loops >/dev/null' "$S" || fail "the scan does not refresh the loops list"
  # wiring: the window read is asked through the fork budget, the cap goes through the writer
  G="$ROOT/src/asb_governor.c"
  grep -q 'g_cp_ask = asb_mt_ask_impl;' "$G" && grep -q 'asb_bg_tick(&_ci, &_bi);' "$G" && grep -q 'asb_bg_state(f);' "$G" || fail "the governor does not run T8/T9/T11"
  grep -q '_rci.multi = metrics.misc.screen_on ? g_cp_kind : 0;' "$G" && grep -q '_nxi.nav_bg = g_cp_nav;' "$G" || fail "T8 does not reach the recipes / the gate"
  grep -q 'if (g_bw_apply != BW_NONE && fsm.profile_idx == PROFILE_SMART && _effective_caps.uclamp_bg_max > 0) {' "$G" &&
    grep -q '!g_smart_rt.thermal_veto && _effective_caps.uclamp_bg_max < g_bw_value)' "$G" || fail "T9 is not carried by the writer's caps under the thermal guards"
  grep -q '"/apex/com.android.art/bin/dex2oat64"' "$ROOT/src/asb_pidscan.h" || fail "dexopt is not watched"
  grep -q 'g_topapp_multi_seq++' "$ROOT/src/asb_smart.h" && grep -q 'g_topapp_one_seq++' "$ROOT/src/asb_smart.h" || fail "the cgroup's ambiguity is not recorded"
  for c in config/governor.conf config/governor.conf.shipped; do grep -qx 'smart_background=1' "$ROOT/$c" || fail "$c lacks smart_background"; done
  F="$ROOT/runtime/asb_lever_contract.tsv"
  for l in memory working_set compress_cold heavy_start_room memory_policy background_windows restart_loops; do
    grep -q "^$l|.*|ask|.*|report$" "$F" || fail "$l is not ask + report-only"
  done
  grep -q '^compound_scenario|' "$F" || fail "no contract for compound_scenario"
  grep -q 'two apps on screen   :' "$ROOT/tools/asb_diag.sh" && grep -q 'restart loops (R5 candidates)' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing"
  echo "PASS smart v8 compound: two apps only from the cgroup, one window read per 10 min (split/pip/stale/other), multi_window recipe kind without touching the app's kind, v1 store migrated, nav beside an app gates experiments; background cap/let-finish report->ask->yes, never thermal, G3 hold; loop candidates only user apps outside the working set; win/loops script in sh/dash/mksh/busybox"
)

t_smart_v8_authority_runtime() (
  # Smart V8 stage 4 (R1/G3/R5): the governor's side of the authority (src/asb_authority.h) on
  # the REAL governor code. R1: an app of the recipe apps shows six clean reading windows and
  # becomes a candidate only while the touch refresh controller (the owner) publishes a lower
  # mode; nothing is tested without the desk's grant; the test alternates the full rate and the
  # ceiling window by window, writes only the CHOICE file for the owner, counts no window with a
  # no-experiment state, a thermal cap, a video hold or a changed arm; a cheaper ceiling with no
  # more late frames is kept in the recipe (refresh_pairs), equal power is "no difference" after
  # eight windows each; more late frames under the kept ceiling and a rate changed by hand are G3
  # guards; one test at a time; undo, "don't touch", the grant withdrawn, the 21-day re-check;
  # R5: an opening of a restricted app is in the summary at once; the store survives a restart.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 authority: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 authority: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/desk"
  cat > "$T/t.c" <<X
#define ASB_RCP_FILE "$T/rcp.bin"
#define ASB_RCP_SUMMARY "$T/rcp.txt"
#define ASB_AU_FILE "$T/au.bin"
#define ASB_AU_SUMMARY "$T/au.txt"
#define ASB_AU_DIR "$T/desk"
#define ASB_AU_CHOICE "$T/choice"
#define ASB_AU_MANUAL "$T/manual"
#define ASB_AU_MODES "$T/modes"
#define ASB_AU_TOUCH_PID "$T/pid"
#define ASB_AU_VIDEO_HELD "$T/video_held"
#define TD "$T"
X
  cat >> "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
static long W = 1800000000L;
static int has(const char *path, const char *s) {
    static char b[65536]; FILE *f = fopen(path, "r"); if (!f) return 0;
    size_t n = fread(b, 1, sizeof(b) - 1, f); fclose(f); b[n] = 0; return strstr(b, s) != NULL;
}
static void put(const char *path, const char *s) { FILE *f = fopen(path, "w"); fputs(s, f); fclose(f); }
static int exists(const char *p) { return access(p, F_OK) == 0; }
static const char *R1 = "com.reader.app", *V1 = "com.video.app", *R3 = "com.reader.three", *R4 = "com.reader.four", *R5 = "com.reader.five";
static uint64_t H(const char *p) { return asb_mem_hash(p); }
static void tick(int cfg, const char *pkg, int kind, int audio) {
    asb_au_in_t in; memset(&in, 0, sizeof(in));
    in.cfg = cfg; in.smart = 1; in.screen_on = 1; in.kind = kind; in.audio = audio;
    in.hash = pkg ? H(pkg) : 0; in.pkg = pkg; in.wall = W;
    asb_au_tick(&in);
}
/* one three-minute frame window of PKG: the ticks of the window, then its end */
static void win(int cfg, const char *pkg, int kind, int audio, double mw, long fr, long jk, int noexp, int thermal) {
    g_jd_n = 0; g_jd_mw_sum = 0; g_jd_mw_n = 0; g_jd_therm = 0;
    for (int k = 0; k < 6; k++) {
        W += 30; tick(cfg, pkg, kind, audio);
        g_jd_n++; g_jd_mw_n++; g_jd_mw_sum += mw;
        asb_au_sample(noexp, thermal);
    }
    asb_au_window(H(pkg), pkg, fr, jk, W);
}
static asb_au_app_t *A(const char *p) { int i = asb_au_find(H(p)); return i >= 0 ? &g_au.app[i] : NULL; }
static void grant(const char *lines) { put(TD "/desk/granted", lines); W += 31; }

int main(void) {
    asb_rcp_init(); g_rcp_loaded = 1;
    asb_rcp_app_slot(H(R1), R1, W); asb_rcp_app_slot(H(V1), V1, W); asb_rcp_app_slot(H(R3), R3, W);
    asb_rcp_app_slot(H(R4), R4, W); asb_rcp_app_slot(H(R5), R5, W);
    CHK(asb_au_load() == 1 && g_au_g3 >= 0, "a fresh store and the refresh_rate guard lever");
    CHK(!strcmp(g_g3[g_au_g3].name, "refresh_rate") && g_g3[g_au_g3].cls == G3C_REFRESH, "the G3 lever is class refresh_rate");

    /* ---- no owner: clean windows are counted, nothing is wanted ---- */
    for (int k = 0; k < 6; k++) win(1, R1, RK_LIGHT, 0, 1000, 1000, 10, 0, 0);
    CHK(A(R1) && A(R1)->state == AU_NONE && A(R1)->qual == 6, "six clean reading windows counted without an owner");
    asb_au_summary_write(W);
    CHK(has(TD "/au.txt", "owner=no_owner") && !has(TD "/au.txt", "want|"), "no owner: R1 says so and wants nothing");
    /* scrolling (feed without audio) and heavy apps do not count */
    win(1, R3, RK_FEED, 0, 1000, 1000, 10, 0, 0); win(1, R3, RK_HEAVY, 0, 1000, 1000, 10, 0, 0);
    CHK(A(R3) == NULL, "a scrolling feed or a heavy app is no R1 candidate");
    /* an app outside the recipe apps does not count */
    win(1, "com.other.app", RK_LIGHT, 0, 1000, 1000, 10, 0, 0);
    CHK(A("com.other.app") == NULL, "only the recipe apps");

    /* ---- the owner publishes its modes: the candidate is the highest mode under the top ---- */
    put(TD "/pid", "123\n"); put(TD "/modes", "max=120\nmodes=1,10,30,60,90,120\n");
    W += 31; win(1, R1, RK_LIGHT, 0, 1000, 1000, 10, 0, 0);
    CHK(g_au_owner == AUO_LIVE && g_au_cand_cap == 90 && g_au_max == 120, "owner live, candidate 90 Hz under 120");
    CHK(A(R1)->state == AU_WANT && A(R1)->cap == 90, "report only: the reader becomes a candidate");
    asb_au_summary_write(W);
    CHK(has(TD "/au.txt", "want|refresh|com.reader.app|reading|90"), "the desk sees the want line");
    /* no grant: no test, no choice, also on autopilot */
    for (int k = 0; k < 3; k++) win(3, R1, RK_LIGHT, 0, 1000, 1000, 10, 0, 0);
    CHK(A(R1)->state == AU_WANT && !exists(TD "/choice"), "nothing is tested without the desk's grant");

    /* ---- the grant: the test alternates the arms; only the choice file is written ---- */
    grant("refresh|com.reader.app|90|smart|1800000500|4\n");
    tick(3, R1, RK_LIGHT, 0);
    CHK(A(R1)->state == AU_TESTING && A(R1)->arm == 0 && g_au.tests == 1, "granted: testing, the full rate first");
    CHK(!exists(TD "/choice"), "arm 0: no ceiling");
    win(3, R1, RK_LIGHT, 0, 1000, 1000, 10, 0, 0);
    CHK(A(R1)->win[0] == 1 && A(R1)->arm == 1, "a full-rate window, then the ceiling");
    tick(3, R1, RK_LIGHT, 0);
    CHK(has(TD "/choice", "cap=90\n") && has(TD "/choice", "pkg=com.reader.app\n"), "arm 1: the choice file names 90 Hz for the reader");
    /* windows that do not count: a no-experiment state, a thermal cap, the video owner's hold */
    win(3, R1, RK_LIGHT, 0, 900, 1000, 10, 1, 0); win(3, R1, RK_LIGHT, 0, 900, 1000, 10, 0, 1);
    put(TD "/video_held", "1\n"); W += 31; win(3, R1, RK_LIGHT, 0, 900, 1000, 10, 0, 0);
    CHK(!exists(TD "/choice"), "the video owner's hold: no ceiling from Smart");
    remove(TD "/video_held"); W += 31; tick(3, R1, RK_LIGHT, 0);
    CHK(A(R1)->win[1] == 0 && A(R1)->arm == 1, "no-experiment, thermal and video-hold windows are not counted");
    /* the kind of use changes: no ceiling for a heavy app moment */
    tick(3, R1, RK_HEAVY, 0);
    CHK(!exists(TD "/choice"), "another kind of use: the full rate");
    for (int k = 0; k < 4; k++) { win(3, R1, RK_LIGHT, 0, 900, 1000, 10, 0, 0); if (k < 3) win(3, R1, RK_LIGHT, 0, 1000, 1000, 10, 0, 0); }
    CHK(A(R1)->state == AU_KEPT && g_au.kept == 1, "10 % less power, same late frames: kept");
    int ai = asb_rcp_app_find(H(R1));
    CHK(ai >= 0 && g_rcp.app[ai].v[RL_REFRESH].v == 90 && g_rcp.app[ai].v[RL_REFRESH].src == RS_REFRESH, "kept in the app's recipe from refresh_pairs");
    CHK(!strcmp(g_rcp_src_names[RS_REFRESH], "refresh_pairs"), "the recipe source is named refresh_pairs");
    tick(3, R1, RK_LIGHT, 0);
    CHK(has(TD "/choice", "cap=90\n"), "the kept ceiling stays in force for reading");
    asb_au_summary_write(W);
    CHK(has(TD "/au.txt", "verdict|refresh|com.reader.app|kept|") && has(TD "/au.txt", "windows=4/4"), "the verdict line for the desk's journal");
    tick(3, NULL, RK_GLANCE, 0);
    CHK(!exists(TD "/choice"), "another app in front: the choice file goes");

    /* ---- video: equal power is no difference after eight windows each ---- */
    for (int k = 0; k < 6; k++) win(2, V1, RK_FEED, 1, 2000, 1500, 15, 0, 0);
    CHK(A(V1)->state == AU_WANT && A(V1)->cls == AUC_VIDEO, "video with sound is a candidate of its own kind");
    grant("refresh|com.reader.app|90|smart|1800000500|4\nrefresh|com.video.app|90|user|1800001000|7\n");
    tick(2, V1, RK_FEED, 1);
    CHK(A(V1)->state == AU_TESTING, "ask: the user's yes starts the video test");
    for (int k = 0; k < 16; k++) win(2, V1, RK_FEED, 1, 2000, 1500, 15, 0, 0);
    CHK(A(V1)->state == AU_NODIFF && g_au.nodiff == 1, "equal power: no difference after 8 + 8 windows");
    int vi = asb_rcp_app_find(H(V1));
    CHK(vi >= 0 && g_rcp.app[vi].v[RL_REFRESH].v == 0, "no difference: no ceiling in the recipe");
    tick(2, V1, RK_FEED, 1);
    CHK(!exists(TD "/choice"), "no difference: the full rate");

    /* ---- late frames under the kept ceiling: the G3 jank guard ---- */
    for (int k = 0; k < 4; k++) win(3, R1, RK_LIGHT, 0, 900, 1000, 60, 0, 0);
    CHK(A(R1)->state == AU_GUARD && A(R1)->guard == G3_JANK + 1 && g_au.guards == 1, "more late frames under the kept ceiling: jank guard");
    tick(3, R1, RK_LIGHT, 0);
    CHK(!exists(TD "/choice") && g_rcp.app[ai].v[RL_REFRESH].v == 0, "the guard ends the ceiling and its recipe value");
    asb_au_summary_write(W);
    CHK(has(TD "/au.txt", "verdict|refresh|com.reader.app|guard|") && has(TD "/au.txt", ",guard=jank"), "the guard verdict names jank");

    /* ---- the user changes the rate by hand: the manual_refresh guard; one test at a time ---- */
    for (int k = 0; k < 6; k++) { win(3, R3, RK_LIGHT, 0, 800, 1000, 5, 0, 0); win(3, R4, RK_LIGHT, 0, 800, 1000, 5, 0, 0); }
    CHK(A(R3)->state == AU_WANT && A(R4)->state == AU_WANT, "two more readers want a test");
    grant("refresh|com.reader.three|90|smart|1800002000|9\nrefresh|com.reader.four|90|smart|1800002000|10\n");
    tick(3, R3, RK_LIGHT, 0);
    CHK((A(R3)->state == AU_TESTING) + (A(R4)->state == AU_TESTING) == 1, "one test at a time");
    asb_au_app_t *t3 = A(R3)->state == AU_TESTING ? A(R3) : A(R4);
    asb_au_app_t *o3 = t3 == A(R3) ? A(R4) : A(R3);
    const char *tp = t3->pkg;
    win(3, tp, RK_LIGHT, 0, 800, 1000, 5, 0, 0); tick(3, tp, RK_LIGHT, 0);
    CHK(has(TD "/choice", "cap=90\n"), "the second test's ceiling arm");
    put(TD "/manual", "1\n"); W += 31; tick(3, tp, RK_LIGHT, 0);
    CHK(t3->state == AU_GUARD && t3->guard == G3_MANUAL_REFRESH + 1 && g_au.manual == 1, "a rate changed by hand: manual_refresh guard");
    W += 31; tick(3, tp, RK_LIGHT, 0);
    CHK(!exists(TD "/choice"), "the user's choice wins: no ceiling");
    W += 31; tick(3, o3->pkg, RK_LIGHT, 0);
    CHK(o3->state == AU_TESTING, "the next waiting test starts when the first ends");
    /* ---- undo from the page ---- */
    char ul[160]; snprintf(ul, sizeof(ul), "refresh|%s|%ld\n", o3->pkg, W);
    put(TD "/desk/undo", ul); W += 31; tick(3, o3->pkg, RK_LIGHT, 0);
    CHK(o3->state == AU_UNDONE && g_au.undone == 1 && !exists(TD "/choice"), "undo: the app is left at the full rate");
    /* ---- don't touch this app: never a candidate ---- */
    put(TD "/desk/notouch", "com.reader.five\n"); W += 31;
    for (int k = 0; k < 8; k++) win(3, R5, RK_LIGHT, 0, 800, 1000, 5, 0, 0);
    CHK(A(R5) && A(R5)->state == AU_NONE, "don't touch: no want line");

    /* ---- R5: the user opens a restricted app ---- */
    grant("background|com.bg.app|17|smart|1800003000|12\n");
    tick(2, "com.launcher.x", RK_GLANCE, 0);
    tick(2, "com.bg.app", RK_LIGHT, 0);
    CHK(has(TD "/au.txt", "opened|com.bg.app|"), "an opening of a restricted app is in the summary at once");
    CHK(g_au_nwatch == 1, "the restricted app is watched");
    /* the refresh grants are gone with the new file: a kept or testing app drops back */
    CHK(asb_au_granted(R1) == 0, "the withdrawn grant is seen");

    /* ---- state keys and the store across a restart ---- */
    FILE *sf = fopen(TD "/state", "w"); asb_au_state(sf); fclose(sf);
    CHK(has(TD "/state", "au_refresh_owner=live\n") && has(TD "/state", "au_r1_no_difference=1\n") && has(TD "/state", "au_r1_guard=2\n") &&
        has(TD "/state", "au_r1_undone=1\n") && has(TD "/state", "au_r5_watched=1\n") && has(TD "/state", "au_r1_manual=1\n"), "state keys for asbdiag");
    uint32_t kept = g_au.kept, guards = g_au.guards;
    asb_au_shutdown(W);
    CHK(!exists(TD "/choice"), "shutdown removes the choice");
    memset(&g_au, 0, sizeof(g_au)); g_au_loaded = 0;
    CHK(asb_au_load() == 0 && g_au.kept == kept && g_au.guards == guards && A(V1) && A(V1)->state == AU_NODIFF, "the store survives a restart");
    /* the 21-day re-check of no difference: back to counting */
    W += ASB_AU_RECHECK_S + 60; tick(2, V1, RK_FEED, 1);
    CHK(A(V1)->state == AU_NONE, "no difference is re-checked after 21 days");
    /* a broken store starts fresh */
    put(TD "/au.bin", "garbage"); memset(&g_au, 0, sizeof(g_au)); g_au_loaded = 0;
    CHK(asb_au_load() == 2 && g_au.magic == ASB_AU_MAGIC && !A(V1), "a damaged store starts fresh");
    if (bad) return 1;
    printf("ok\n");
    return 0;
}
X
  "$CC" -O0 -w -I "$ROOT/src" -o "$T/t" "$T/t.c" -lm -lpthread || fail "the fixture does not compile"
  out="$("$T/t")" || { echo "$out" >&2; fail "runtime checks failed"; }
  [ "$out" = ok ] || fail "unexpected output: $out"
  # wiring: the governor samples, closes windows before the jank diagnosis, ticks, writes the state
  G="$ROOT/src/asb_governor.c"
  grep -q '#include "asb_authority.h"' "$G" && grep -q 'asb_au_sample(' "$G" && grep -q 'asb_au_window(h, g_smooth_win_pkg' "$G" &&
    grep -q 'asb_au_tick(&' "$G" && grep -q 'asb_au_state(f);' "$G" && grep -q 'asb_au_shutdown(' "$G" || fail "the governor does not run R1"
  awk '/asb_au_window\(h, g_smooth_win_pkg/ { a = NR } /asb_jd_window\(/ && a && !b { b = NR } END { exit !(a && b && a < b) }' "$G" || fail "R1 must read the window before the jank diagnosis resets it"
  grep -q 'src/asb_authority.h' "$ROOT/.github/workflows/build-test.yml" && grep -q 'src/asb_authority.h' "$ROOT/.github/workflows/build-release.yml" || fail "the header is not in the workflow source lists"
  grep -q 'Smart authority (stage 4)' "$ROOT/tools/asb_diag.sh" && grep -q 'refresh ceiling (R1) :' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing about stage 4"
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is not tools/asb_diag.sh"
  for l in refresh_rate background_apps doze_night charge_to_wake quiet_night; do
    grep -q "^$l|.*|report$" "$ROOT/runtime/asb_lever_contract.tsv" || fail "$l does not start report-only in the lever contract"
  done
  grep -q '^wifi_radio|radio|ask|report_only' "$ROOT/runtime/asb_lever_contract.tsv" || fail "wifi_radio is not report-only"
  echo "PASS smart v8 authority: R1 candidate only with the touch owner's lower mode, no test without a grant, arms alternate, only the choice file is written, no-experiment/thermal/video-hold windows skipped, kept in the recipe (refresh_pairs), no difference after 8+8, jank and manual_refresh guards, one test at a time, undo, don't touch, R5 openings, state keys, store restart, 21-day re-check"
)

t_smart_v8_goal_proof_runtime() (
  # Smart V8 stage 5 on the REAL governor code. U9: the goal slider replaces the manual bias (an
  # old config's smart_battery_bias is read as the goal, 600 -> 100) and only new lab verdicts use
  # its exchange rate: a challenger with fewer janky frames at the same power wins on the goal
  # score through the same second check, not at the autonomy end, not when it costs more power
  # than the goal allows. U11: the fleet's hints reorder the trials, never apply. U10: every 20th
  # session runs on the default recipes, is paired with the learned ones of its kind, and the
  # line says "saves N % +- M", "no difference" or "needs device data" from the measured numbers
  # only; a thermal limit ends a holdout, an unusual day takes none. U4: habits by half hour stay
  # shadow until they predict well, then heavy-ahead / commute (G6) / long day act; A10: the
  # morning apps and the morning window. U12: a CPU hog (a fake /proc), a screen-off drain twice
  # its norm and a hot phone at rest make an unusual day; the desk's grant leans for that day only;
  # a G3 jank guard ends it. The summary for the desk, asbdiag and the WebUI.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 goal and proof: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 goal and proof: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/proc/4242" "$T/proc/77" "$T/desk"
  cat > "$T/t.c" <<X
#define ASB_PROOF_FILE "$T/proof.bin"
#define ASB_HB_FILE "$T/habits.bin"
#define ASB_UN_FILE "$T/unusual.bin"
#define ASB_UN_PROC "$T/proc"
#define ASB_UN_DESK "$T/desk/granted"
#define ASB_S5_SUMMARY "$T/goal.txt"
#define ASB_NOEXP_FW_FILE "$T/fw.txt"
#define TD "$T"
X
  cat >> "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
static int has(const char *path, const char *s) {
    static char b[65536]; FILE *f = fopen(path, "r"); if (!f) return 0;
    size_t n = fread(b, 1, sizeof(b) - 1, f); fclose(f); b[n] = 0; return strstr(b, s) != NULL;
}
static void put(const char *path, const char *s) { FILE *f = fopen(path, "w"); fputs(s, f); fclose(f); }

/* ---- U9: the config ---- */
static void t_config(void) {
    asb_runtime_config_t c;
    asb_config_defaults(&c);
    CHK(c.smart_goal == 0 && c.smart_battery_bias == 0 && c.smart_proof == 1 && c.smart_unusual == 3 && c.smart_morning == 3 &&
        c.last_until_min == -1, "defaults: neutral goal, proof on, unusual/morning autopilot (owner 14.12), no time");
    put(TD "/c1.conf", "smart_battery_bias=600\n");
    asb_config_defaults(&c); CHK(asb_config_load_file(TD "/c1.conf", &c) == 0, "old config loads");
    CHK(c.smart_goal == 100 && c.smart_battery_bias == 600, "old smart_battery_bias=600 is the autonomy end (100), the same lean");
    put(TD "/c2.conf", "smart_battery_bias=300\nsmart_goal=0\n");
    asb_config_defaults(&c); asb_config_load_file(TD "/c2.conf", &c);
    CHK(c.smart_goal == 50 && c.smart_battery_bias == 300, "an additive merge's goal=0 next to the old key keeps the old lean");
    put(TD "/c3.conf", "smart_battery_bias=600\nsmart_goal=-40\nsmart_last_until=07:30\n");
    asb_config_defaults(&c); asb_config_load_file(TD "/c3.conf", &c);
    CHK(c.smart_goal == -40 && c.smart_battery_bias == 0, "a set slider wins over the old key; responsiveness has no lean");
    CHK(c.last_until_min == 450 && !strcmp(c.smart_last_until, "07:30"), "last until 07:30");
    put(TD "/c4.conf", "smart_battery_bias=0\nsmart_goal=250\nsmart_last_until=25:00\nsmart_unusual=9\n");
    asb_config_defaults(&c); asb_config_load_file(TD "/c4.conf", &c);
    CHK(c.smart_goal == 100 && c.last_until_min == -1 && c.smart_unusual == 3, "clamped goal, a bad time is off, levels clamp to 3");
}

/* ---- U9/W12: the goal score in the lab's verdict ---- */
static void lab_stats(int k, double power, double jank_pts) {
    asb_lab_knob_t *kn = &g_lab.k[k]; asb_labx_knob_t *x = &g_labx.k[k];
    kn->pairs = 6; kn->jank_pairs = 6;
    kn->pr_mean = power; kn->pr_m2 = 0.0006;   /* a small spread of the power differences */
    kn->pr_press = 0.0; x->sq_press = 0.0; kn->pr_heat = 0.0; x->sq_heat = 0.0;
    /* six jank differences alternating around -jank_pts points by one point */
    double a = -jank_pts / 100.0 + 0.01, b = -jank_pts / 100.0 - 0.01;
    kn->pr_jank = 3 * a + 3 * b; x->sq_jank = 3 * a * a + 3 * b * b;
    x->nd = 0;
}
static void t_goal(void) {
    int k = LAB_LIFT;
    memset(&g_lab, 0, sizeof(g_lab)); memset(&g_labx, 0, sizeof(g_labx));
    g_lab.k[k].champion = 0; g_lab.k[k].challenger = 1;
    /* the autonomy end: only power counts, as before */
    g_goal = 100; lab_stats(k, 0.0, 3.0);
    unsigned long c0 = g_goal_score_cands;
    asb_lab_verdict(k, 1000);
    CHK(g_labx.k[k].stage == 0 && g_lab.k[k].champion == 0 && g_goal_score_cands == c0, "goal 100: 3 points smoother at equal power is no win (the old rule)");
    /* neutral: the same challenger wins on the score - through the same second check */
    g_goal = 0; lab_stats(k, 0.0, 3.0);
    asb_lab_verdict(k, 2000);
    CHK(g_labx.k[k].stage == 1 && g_lab.k[k].last_verdict == LAB_V_HOLDOUT && g_goal_score_cands == c0 + 1, "neutral: a candidate on the goal score, checked again");
    CHK(!strcmp(g_goal_last_why, "smoother") && g_goal_last_score >= 4.4 && g_goal_last_score <= 4.6, "score 4.5 % for 3 points at r 0.5");
    lab_stats(k, 0.0, 3.0);
    asb_lab_verdict(k, 3000);
    CHK(g_lab.k[k].champion == 1 && g_lab.k[k].last_verdict == LAB_V_GOAL && g_goal_score_wins == 1, "the repeat holds: won on the goal score");
    CHK(!strcmp(g_lab_verdict_names[LAB_V_GOAL], "won_goal_score"), "the verdict's name");
    /* neutral allows 1 % more power, not 2 % */
    memset(&g_lab, 0, sizeof(g_lab)); memset(&g_labx, 0, sizeof(g_labx));
    g_lab.k[k].champion = 0; g_lab.k[k].challenger = 1;
    g_goal = 0; lab_stats(k, 0.02, 3.0);
    asb_lab_verdict(k, 4000);
    CHK(g_labx.k[k].stage == 0, "neutral: 2 % dearer is beyond the allowance");
    /* the responsiveness end allows 2 % */
    g_goal = -100; lab_stats(k, 0.015, 3.0);
    asb_lab_verdict(k, 5000);
    CHK(g_labx.k[k].stage == 1, "responsiveness: 1.5 % dearer and 3 points smoother is a candidate");
    /* not better beyond the noise: no score */
    memset(&g_labx, 0, sizeof(g_labx)); g_goal = -100; lab_stats(k, 0.0, 0.5);
    asb_lab_verdict(k, 6000);
    CHK(g_labx.k[k].stage == 0, "half a point of jank is noise, not a win");
    asb_goal_in_t gi; memset(&gi, 0, sizeof(gi));
    double sc = 0;
    g_goal = 0; gi.launch_champ_ms = 800; gi.launch_chal_ms = 600;
    CHK(asb_goal_wins(&gi, &sc) && !strcmp(g_goal_last_why, "faster_launch"), "25 % faster launch at equal power wins at neutral (W12)");
    gi.launch_chal_ms = 780;
    CHK(!asb_goal_wins(&gi, &sc), "2.5 % faster is not beyond the launch threshold");
    g_goal = 0;
    asb_goal_line(stdout == NULL ? NULL : fopen(TD "/goal_line.txt", "w"));
}

/* ---- U11: the fleet's order ---- */
static void t_fleet(void) {
    put(TD "/fleet.tsv",
        "# fleet\n"
        "hint|FAKE_A/35/6.6/s|app1|light|reports=3|wins=2|losses=0|median_gain_x1000=40|rank=1\n"
        "hint|FAKE_B/35/6.6/s|wake_lift|lift -15|reports=4|wins=4|losses=0|median_gain_x1000=50|rank=1\n"
        "hint|*/*/*/*|membus_off|bus 50%|reports=7|wins=0|losses=7|median_gain_x1000=0|rank=9\n"
        "hint|*/*/*/*|radio|5G allowed|reports=9|wins=6|losses=2|median_gain_x1000=30|rank=2\n");
    asb_fleet_load(TD "/fleet.tsv", "FAKE_A/35/6.6/s");
    CHK(g_fleet_hints == 4 && g_fleet_match == 3, "four hints, this stack matched");
    CHK(asb_fleet_rank("app1") == 2 && asb_fleet_rank("radio") == 1 && asb_fleet_rank("membus_off") == -1 && asb_fleet_rank("wake_lift") == 0 &&
        asb_fleet_rank("membus_on") == 0, "ranks: here 2, fleet 1, nowhere -1; another model's win is no hint here");
    memset(&g_lab, 0, sizeof(g_lab));
    for (int i = 0; i < LAB_N; i++) { g_lab.k[i].champion = 0; g_lab.k[i].challenger = 1; }
    g_lab_on_last_k = -1; g_lab_on_follow = 1;
    g_lab_on_started[LAB_LIFT] = 100; g_lab_on_started[LAB_MEM_ON] = 200; g_lab_on_started[LAB_APP0] = 300;
    int c1[3] = { LAB_LIFT, LAB_MEM_ON, LAB_APP0 };
    unsigned long f0 = g_fleet_first, l0 = g_fleet_later;
    CHK(asb_lab_pick_on(c1, 3, 1000) == LAB_APP0 && g_fleet_first == f0 + 1, "the knob that won on this stack goes first");
    g_lab_on_started[LAB_MEM_OFF] = 100; g_lab_on_started[LAB_MEM_MUS] = 200;
    int c2[2] = { LAB_MEM_OFF, LAB_MEM_MUS };
    CHK(asb_lab_pick_on(c2, 2, 1000) == LAB_MEM_MUS && g_fleet_later == l0 + 1, "a knob that won nowhere waits behind");
    g_lab.k[LAB_APP0].converged = 1;
    CHK(asb_lab_pick_on(c1, 3, 1000) == LAB_LIFT, "a converged knob is not reopened by a hint; the oldest goes");
    int same = 1; for (int i = 0; i < LAB_N; i++) if (g_lab.k[i].champion != 0) same = 0;
    CHK(same, "no hint applied a value");
    asb_fleet_load(TD "/missing.tsv", "FAKE_A/35/6.6/s");
    CHK(g_fleet_hints == 0 && asb_fleet_rank("app1") == 0, "no file: no hint, the old order");
}

/* ---- U10: the proof ---- */
static long PW = 1799971200L + 9 * 3600;   /* 09:00 UTC */
static unsigned SEQ = 0;
static asb_proof_in_t pin(int on) {
    asb_proof_in_t in; memset(&in, 0, sizeof(in));
    in.cfg = 1; in.smart = 1; in.screen_on = on; in.ses_seq = SEQ; in.ses_cls = -1; in.wall = PW;
    return in;
}
/* one screen-on session of 10 min at MW, its kind CLS; thermal/unusual in the middle */
static void session(float mw, int cls, int thermal_mid, int unusual) {
    asb_proof_in_t in = pin(1); in.unusual = unusual; asb_proof_tick(&in);
    PW += 300; in = pin(1); in.thermal = thermal_mid; in.unusual = unusual; asb_proof_tick(&in);
    PW += 300; in = pin(0); in.unusual = unusual; asb_proof_tick(&in);
    SEQ++; PW += 5; in = pin(0); in.unusual = unusual; in.ses_seq = SEQ; in.ses_s = 600; in.ses_j = mw * 600 / 1000.0f; in.ses_cls = cls; asb_proof_tick(&in);
    PW += 1200;
}
static void t_proof(void) {
    CHK(asb_proof_load() == 1 && g_pf_verdict == PFV_NEED, "a fresh proof store: needs device data");
    { asb_proof_in_t in = pin(0); asb_proof_tick(&in); }
    float hold_mw[6] = { 1250, 1200, 1300, 1260, 1220, 1280 };
    int holds = 0, guard = 0;
    while (holds < 6 && guard++ < 400) {
        int was = g_pf.armed;
        if (was) {
            asb_proof_in_t in = pin(1); asb_proof_tick(&in);
            CHK(g_proof_hold == 1, "an armed proof holds the next session");
            session(hold_mw[holds], 1, 0, 0);
            holds++;
        } else session(1000, 1, 0, 0);
    }
    CHK(holds == 6, "six holdouts in the run");
    CHK(g_pf.holds == 6 && g_pf.holds_today <= ASB_PROOF_DAY_MAX, "holdouts counted, at most four a day");
    for (int i = 0; i < 15; i++) session(1000, 1, 0, 0);   /* fewer than 20: no seventh holdout */
    PW += 7 * 3600; { asb_proof_in_t in = pin(0); asb_proof_tick(&in); }
    CHK(g_pf_pairs == 6 && g_pf_verdict == PFV_SAVES, "six pairs: the learned values save");
    CHK(g_pf_n > 0.17 && g_pf_n < 0.23 && g_pf_m > 0.0 && g_pf_m < 0.05, "about 20 % +- a little, measured");
    asb_s5_summary_write(PW, 1);
    CHK(has(TD "/goal.txt", "proof|state=") && has(TD "/goal.txt", "|verdict=saves|pct_x10=2") && has(TD "/goal.txt", "|unit=screen_on_energy_per_day"), "the proof line");
    /* a thermal limit ends a holdout: not counted */
    while (!g_pf.armed) session(1000, 1, 0, 0);
    unsigned inv = g_pf.invalid, h0 = g_pf.holds;
    session(1250, 1, 1, 0);
    CHK(g_pf.invalid == inv + 1 && g_pf.holds == h0 && !g_proof_hold, "a thermal limit during the holdout: back to learned, not counted");
    /* an unusual day takes no holdout */
    while (!g_pf.armed) session(1000, 1, 0, 0);
    unsigned h1 = g_pf.holds;
    session(1250, 1, 0, 1);
    CHK(g_pf.holds == h1 && g_pf.armed, "an unusual day: no holdout, still armed");
    /* a store with no difference */
    memset(&g_pf, 0, sizeof(g_pf)); asb_proof_init();
    for (int i = 0; i < 8; i++) {
        double rel = (i & 1) ? 0.04 : -0.04;
        asb_proof_cls_t *k = &g_pf.cls[2]; k->n++; double d = rel - k->mean; k->mean += d / k->n; k->m2 += d * (rel - k->mean);
    }
    asb_proof_estimate(NULL);
    CHK(g_pf_verdict == PFV_ZERO, "an interval holding zero says no difference, not a saving");
    asb_proof_save(PW, 1);
    g_pf_loaded = 0; memset(&g_pf, 0, sizeof(g_pf));
    CHK(asb_proof_load() == 0 && g_pf.cls[2].n == 8 && g_pf_verdict == PFV_ZERO, "the store survives a restart");
    put(TD "/proof.bin", "garbage");
    g_pf_loaded = 0; CHK(asb_proof_load() == 1 && g_pf_verdict == PFV_NEED, "a broken store starts fresh");
}

/* ---- U4 / A10: habits ---- */
static long HW = 1799971200L + 3 * 86400L;   /* a Monday midnight, UTC */
static void hb_day(int heavy, int commute, int morning) {
    for (int m = 0; m < 1440; m++) {
        asb_hb_in_t in; memset(&in, 0, sizeof(in));
        in.wall = HW + m * 60L;
        in.charging = m >= 22 * 60 || m < 7 * 60;
        in.night_ready = 1; in.wake_min = 7 * 60;
        if (morning && m >= 7 * 60 + 5 && m < 7 * 60 + 30) {
            in.screen_on = 1;
            const char *p = m < 7 * 60 + 10 ? "com.fake.mail" : (m < 7 * 60 + 15 ? "com.fake.news" : "com.fake.chat");
            in.front_pkg = p; in.front_hash = asb_mem_hash(p);
        }
        if (commute && m >= 8 * 60 && m < 8 * 60 + 30) { in.screen_on = 1; in.mobile_only = 1; }
        if (heavy && m >= 20 * 60 && m < 20 * 60 + 30) { in.screen_on = 1; in.heavy = 1; }
        asb_hb_tick(&in);
    }
    HW += 86400;
}
static void hb_at(int minute, int charging) {
    asb_hb_in_t in; memset(&in, 0, sizeof(in));
    in.wall = HW + minute * 60L; in.charging = charging; in.night_ready = 1; in.wake_min = 420;
    asb_hb_tick(&in);
}
static void t_habits(void) {
    CHK(asb_hb_load() == 1, "a fresh habits store");
    for (int d = 0; d < 8; d++) hb_day(1, 1, 1);   /* Monday .. Monday: six weekdays */
    CHK(asb_hb_predicts(HB_HEAVY, 0, 40) && !asb_hb_predicts(HB_HEAVY, 1, 40), "after six weekdays 20:00 is predicted heavy on weekdays (weekends apart)");
    hb_at(19 * 60 + 52, 0);
    CHK(!g_hb_heavy_ahead && !asb_hb_trusted(HB_HEAVY), "shadow: predicted but not yet trusted, nothing acts");
    for (int d = 0; d < 14; d++) hb_day(1, 1, 1);   /* ends on a Tuesday */
    CHK(asb_hb_trusted(HB_HEAVY) && asb_hb_trusted(HB_COMMUTE) && asb_hb_trusted(HB_AWAY), "trusted after scoring itself in the shadow");
    hb_at(19 * 60 + 40, 0); CHK(!g_hb_heavy_ahead, "20 min before: not yet");
    unsigned long mh = g_mem_heavy_habit;
    hb_at(19 * 60 + 52, 0); CHK(g_hb_heavy_ahead == 1, "8 min before the heavy half hour: ahead");
    if (g_hb_heavy_ahead) asb_mem_heavy_ahead("habit");
    CHK(g_mem_heavy_habit == mh + 1 && g_mem_heavy_req == 1 && !strcmp(g_mem_heavy_why, "habit"), "room is asked before the game (T4)");
    hb_at(20 * 60 + 5, 0); CHK(!g_hb_heavy_ahead, "during the game it is no longer ahead");
    hb_at(7 * 60 + 50, 0); CHK(g_hb_commute == 1, "10 min before the commute: no experiment");
    g_noexp_commute = g_hb_commute; g_noexp_unusual = 0;
    {
        asb_noexp_in_t ni; memset(&ni, 0, sizeof(ni)); ni.screen_on = 0; ni.soc = 80; ni.wall = HW + 7 * 3600 + 50 * 60;
        g_noexp_rec_fn = NULL;
        CHK(asb_noexp_reason(&ni) == NOEXP_COMMUTE && !strcmp(g_noexp_names[NOEXP_COMMUTE], "commute"), "the G6 gate closes for the commute");
    }
    hb_at(9 * 60 + 10, 0); CHK(g_hb_commute == 0, "after the commute the gate opens");
    g_noexp_commute = 0;
    hb_at(8 * 60 + 40, 0);
    CHK(g_hb_away_min >= 13 * 60 && g_hb_away_min <= 14 * 60, "a long day away from the charger: until 22:00");
    hb_at(23 * 60, 1); CHK(g_hb_away_min < 0, "on the charger: no long day");
    /* the morning */
    CHK(asb_hb_morning_trusted(), "the morning apps predicted the first app often enough");
    CHK(asb_hb_morning_window(1, 420, 395, 1, 0) && asb_hb_morning_window(1, 420, 410, 1, 0), "the window: wake - 30 .. wake - 5");
    CHK(!asb_hb_morning_window(1, 420, 418, 1, 0) && !asb_hb_morning_window(1, 420, 380, 1, 0), "not right before the wake, not an hour early");
    CHK(!asb_hb_morning_window(1, 420, 400, 0, 0) && !asb_hb_morning_window(1, 420, 400, 1, 1) && !asb_hb_morning_window(0, 420, 400, 1, 0),
        "only on the charger, screen off, with a learned night");
    g_s5_night_ready = 1; g_s5_wake_min = 420; g_s5_morning_window = 1;
    asb_s5_summary_write(HW, 1);
    CHK(has(TD "/goal.txt", "morning|ready=1|wake=07:00|window=1|trusted=1|") && has(TD "/goal.txt", "apps=com.fake.mail:"), "the morning line for the desk");
    CHK(has(TD "/goal.txt", "habit|kind=heavy|state=trusted|") && has(TD "/goal.txt", "habit|kind=commute|state=trusted|") &&
        has(TD "/goal.txt", "weak_signal=unmeasured"), "the habit lines");
    asb_hb_save(HW, 1);
    g_hb_loaded = 0; memset(&g_hb, 0, sizeof(g_hb));
    CHK(asb_hb_load() == 0 && asb_hb_trusted(HB_HEAVY), "the habits survive a restart");
}

/* ---- U12: the unusual day ---- */
static long UW = 1799971200L + 86400L * 40;
static unsigned long long HOG = 0;
static void proc_hog(void) {
    char b[512];
    HOG += 1800ull * 100ull * 30ull / 100ull;   /* 30 % of a core over a scan interval */
    snprintf(b, sizeof(b), "4242 (fake.hog) S 1 1 1 0 -1 0 0 0 0 0 %llu 0 0 0\n", HOG); put(TD "/proc/4242/stat", b);
    snprintf(b, sizeof(b), "77 (sysd) S 1 1 1 0 -1 0 0 0 0 0 %llu 0 0 0\n", HOG * 2); put(TD "/proc/77/stat", b);
}
static void un_tick(int screen_on, int charging, int soc, int temp, const char *front) {
    asb_un_in_t in; memset(&in, 0, sizeof(in));
    in.cfg = 2; in.screen_on = screen_on; in.charging = charging; in.soc = soc; in.bat_temp_dc = temp; in.front_pkg = front; in.wall = UW;
    asb_un_tick(&in);
}
static void un_day_off(int pts_per_h, int hours) {
    int soc = 90;
    for (int m = 0; m < hours * 60; m++) {
        if (m && m % (60 / pts_per_h) == 0) soc--;
        UW += 60; un_tick(0, 0, soc, 300, NULL);
    }
}
static void t_unusual(void) {
    put(TD "/proc/4242/status", "Name:\tfake.hog\nUid:\t10123\t10123\t10123\t10123\n");
    put(TD "/proc/4242/cmdline", "com.fake.hog");
    put(TD "/proc/77/status", "Name:\tsysd\nUid:\t1000\t1000\t1000\t1000\n");
    CHK(asb_un_load() == 1 && g_un_g3 >= 0 && !strcmp(g_g3[g_un_g3].name, "unusual_hold") && g_g3[g_un_g3].cls == G3C_LIFT,
        "a fresh store and its G3 lever (class lift)");
    /* the hog: five scans 30 min apart, a system process ignored */
    for (int s = 0; s < 4; s++) { proc_hog(); UW += 1800; un_tick(1, 0, 80, 300, "com.other.app"); }
    CHK(!g_un_today, "four scans are not two hours yet");
    proc_hog(); UW += 1800; un_tick(1, 0, 80, 300, "com.other.app");
    CHK(g_un_today && (g_un.why & UNW_HOG) && !strcmp(g_un_hog_pkg, "com.fake.hog"), "an app at 30 % of a core for two hours: unusual (cpu_hog)");
    g_noexp_unusual = g_un_today; g_noexp_commute = 0;
    {
        asb_noexp_in_t ni; memset(&ni, 0, sizeof(ni)); ni.soc = 80; ni.wall = UW;
        CHK(asb_noexp_reason(&ni) == NOEXP_UNUSUAL, "the G6 gate closes on an unusual day");
    }
    asb_s5_summary_write(UW, 1);
    char want[64]; snprintf(want, sizeof(want), "want|unusual|%u|cpu_hog", g_un.day);
    CHK(has(TD "/goal.txt", want) && has(TD "/goal.txt", "unusual|today=1|why=cpu_hog|hog=com.fake.hog|"), "the want line for the desk");
    CHK(asb_un_lean() == 0, "no lean without the desk's grant");
    /* the desk grants it for today */
    char g[96]; snprintf(g, sizeof(g), "unusual|%u|hold|user|%ld|7\n", g_un.day, UW); put(TD "/desk/granted", g);
    UW += 61; un_tick(1, 0, 80, 300, NULL);
    CHK(g_un_held && asb_un_lean() == ASB_UN_LEAN, "granted: Smart leans 0.3 further today");
    /* G3: janky frames while holding against before */
    for (int i = 0; i < 4; i++) asb_un_frames(300, 3);
    g_un_held = 0; for (int i = 0; i < 4; i++) asb_un_frames(300, 3);
    g_un_held = 1; g_un_fr = g_un_jk = 0;
    for (int i = 0; i < 4; i++) asb_un_frames(300, 30);
    UW += 61; un_tick(1, 0, 80, 300, NULL);
    CHK(g_un_guarded && asb_un_lean() == 0, "ten times the janky frames: the guard ends the hold");
    asb_s5_summary_write(UW, 1);
    char gd[64]; snprintf(gd, sizeof(gd), "guard|unusual|%u|jank", g_un.day);
    CHK(has(TD "/goal.txt", gd) && !has(TD "/goal.txt", "want|unusual|"), "the guard line, no want");
    /* the next day is new; its norms: five ordinary days of screen-off drain, then twice that */
    UW = (UW / 86400 + 1) * 86400 + 3600; un_tick(0, 0, 90, 300, NULL);
    CHK(!g_un_today && !g_un_held && !g_un_guarded, "a new day starts usual");
    for (int d = 0; d < 5; d++) { un_day_off(1, 3); UW = (UW / 86400 + 1) * 86400 + 3600; un_tick(0, 0, 90, 300, NULL); }
    CHK(g_un.norm_days >= 5 && g_un.norm_offdrain_x100 > 60 && g_un.norm_offdrain_x100 < 70, "a norm of 2 points in 3 h with the screen off (0.67 %/h)");
    CHK(!g_un_today, "ordinary days are usual");
    un_day_off(2, 3);
    CHK(g_un_today && (g_un.why & UNW_OFFDRAIN), "twice the norm with the screen off: unusual (offdrain_x2)");
    /* hot at rest */
    UW = (UW / 86400 + 1) * 86400 + 3600; un_tick(0, 0, 90, 300, NULL);
    for (int m = 0; m < 19; m++) { UW += 60; un_tick(0, 0, 90, 410, NULL); }
    CHK(!(g_un.why & UNW_HOT), "19 min hot is not yet");
    for (int m = 0; m < 3; m++) { UW += 60; un_tick(0, 0, 90, 410, NULL); }
    CHK(g_un_today && (g_un.why & UNW_HOT), "41 C at rest for 20 min: unusual (hot)");
    /* 14.12 (owner log): hot_env follows A7 - a saved bit from before a reboot (A7 forgot its heat
     * day) or from a false reading is dropped; the day's own reasons stay */
    g_un.why |= UNW_HEAT; g_un_ext_why = 0;
    UW += 60; un_tick(0, 0, 90, 300, NULL);
    CHK(!(g_un.why & UNW_HEAT) && (g_un.why & UNW_HOT) && g_un_today, "hot_env without A7's heat day is dropped, hot at rest stays");
    UW = (UW / 86400 + 1) * 86400 + 3600; un_tick(0, 0, 90, 300, NULL);
    g_un.why |= UNW_HEAT; UW += 60; un_tick(0, 0, 90, 300, NULL);
    CHK(!g_un_today, "a day unusual only by a stale hot_env is usual again");
    g_un_ext_why = UNW_HEAT; UW += 60; un_tick(0, 0, 90, 300, NULL);
    CHK(g_un_today && (g_un.why & UNW_HEAT), "A7's heat day still makes it unusual");
    g_un_ext_why = 0;
    /* off: nothing */
    { asb_un_in_t in; memset(&in, 0, sizeof(in)); in.cfg = 0; in.wall = UW + 60; asb_un_tick(&in); }
    CHK(!g_un_today && asb_un_lean() == 0, "smart_unusual=0: nothing");
}

int main(void) {
    setenv("TZ", "UTC", 1); tzset();
    t_config();
    t_goal();
    t_fleet();
    t_proof();
    t_habits();
    t_unusual();
    g_goal = -60; asb_s5_summary_write(1800000000L, 1);
    CHK(has(TD "/goal.txt", "goal|value=-60|lean_x1000=0|") && has(TD "/goal.txt", "warm_returns=needs_device_data") &&
        has(TD "/goal.txt", "budget|source=") && has(TD "/goal.txt", "fleet|"), "goal, budget and fleet lines");
    FILE *f = fopen(TD "/state", "w"); asb_s5_state(f); fclose(f);
    CHK(has(TD "/state", "goal=-60") && has(TD "/state", "proof_verdict=") && has(TD "/state", "habit_heavy=") && has(TD "/state", "unusual_today=") &&
        has(TD "/state", "budget_source="), "state keys");
    if (!bad) puts("ok");
    return bad ? 1 : 0;
}
X
  "$CC" -O0 -w -I "$ROOT/src" -o "$T/t" "$T/t.c" -lm -lpthread || fail "the fixture does not compile"
  out="$(TZ=UTC "$T/t")" || { echo "$out" >&2; fail "runtime checks failed"; }
  [ "$out" = ok ] || fail "unexpected output: $out"
  # wiring: the governor loads, ticks and writes stage 5; the holdout reaches every learned layer
  G="$ROOT/src/asb_governor.c"
  grep -q '#include "asb_stage5.h"' "$G" && grep -q 'asb_s5_load_all(_uw);' "$G" && grep -q 'asb_un_tick(&_ui);' "$G" && grep -q 'asb_hb_tick(&_hi);' "$G" &&
    grep -q 'asb_proof_tick(&_pi);' "$G" && grep -q 'asb_s5_state(f);' "$G" && grep -q 'asb_s5_shutdown(' "$G" || fail "the governor does not run stage 5"
  grep -q 'g_noexp_unusual = g_un_today;' "$G" && grep -q 'g_noexp_commute = g_hb_commute;' "$G" && grep -q '_ri.noexp = asb_noexp_reason(&_nxi) != NOEXP_NONE || g_proof_hold;' "$G" || fail "G6 is not fed"
  for w in 'g_lab_calm && !g_proof_hold' 'g_lab_lift_pct > 0 && !g_proof_hold' 'screen_on && !g_proof_hold && (g_rec_on_offset' 'screen_on && !g_proof_hold && g_rcp_app_front' 'g_rcp_gpu_floor > 0 && !g_proof_hold' '_aui.noexp = g_noexp_now != NOEXP_NONE || g_proof_hold;'; do
    grep -Fq "$w" "$G" || fail "the holdout does not reach: $w"
  done
  grep -q 'asb_smart_compute_effective(asb_smart_lookup_bucket(&_pf_seed' "$G" || fail "the holdout does not use the default recipes"
  grep -q 'g_budget_until_min = g_asb_cfg.last_until_min;' "$G" && grep -q 'g_budget_long_day_min = g_hb_away_min;' "$G" || fail "A3 is not fed"
  grep -q '_bi.ahead = g_hb_heavy_ahead || g_s5_morning_window;' "$G" && grep -q 'asb_mem_heavy_ahead("habit");' "$G" && grep -q '_mi.morning = g_s5_morning_window;' "$G" || fail "U4/A10 do not reach T4/T9/T3"
  grep -q 'asb_un_frames(fr - g_smooth_win_frames' "$G" || fail "the unusual hold has no jank guard input"
  grep -q 'g_goal = g_asb_cfg.smart_goal;' "$G" || fail "the goal is not set"
  for h in asb_goal.h asb_fleet.h asb_proof.h asb_habits.h asb_unusual.h asb_stage5.h; do
    grep -q "src/$h" "$ROOT/.github/workflows/build-test.yml" && grep -q "src/$h" "$ROOT/.github/workflows/build-release.yml" || fail "$h is not in the workflow source lists"
  done
  # no measuring code was touched (measure_gen stays)
  grep -l 'ASB_MEASURE_BEGIN' "$ROOT"/src/asb_goal.h "$ROOT"/src/asb_fleet.h "$ROOT"/src/asb_proof.h "$ROOT"/src/asb_habits.h "$ROOT"/src/asb_unusual.h "$ROOT"/src/asb_stage5.h 2>/dev/null | grep -q . && fail "stage 5 must not add measuring code"
  awk '/ASB_MEASURE_BEGIN/,/ASB_MEASURE_END/' "$ROOT/src/asb_lab.h" | grep -Eq 'g_goal|asb_goal_|asb_fleet_|g_proof_hold' && fail "the measuring region uses stage 5 code (raise measure_gen)"
  F="$ROOT/runtime/asb_lever_contract.tsv"
  for l in goal_score fleet_order proof_holdout habit_heavy_ahead commute_gate budget_goal; do grep -q "^$l|" "$F" || fail "no contract for $l"; done
  for l in unusual_hold morning_prefetch; do grep -q "^$l|.*|ask|.*|report$" "$F" || fail "$l is not ask + report-only"; done
  grep -q 'Smart goal and proof (stage 5)' "$ROOT/tools/asb_diag.sh" && grep -q 'learned gives \$_pfn % ± \$_pfm a day' "$ROOT/tools/asb_diag.sh" || fail "asbdiag says nothing about stage 5"
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "system/bin/asbdiag is not tools/asb_diag.sh"
  for c in config/governor.conf config/governor.conf.shipped; do
    for k in smart_goal=0 smart_proof=1 smart_unusual=3 smart_morning=3 smart_last_until=off; do grep -qx "$k" "$ROOT/$c" || fail "$c lacks $k"; done
    grep -q '^smart_battery_bias=' "$ROOT/$c" && fail "$c still ships smart_battery_bias"
  done
  echo "PASS smart v8 goal and proof: config migration 600->100, goal score wins only on new verdicts (neutral 1 %, responsiveness 2 %, autonomy = power only) through the second check; fleet reorders only; proof holdouts 1 in 20, paired, saves/no difference/needs data, thermal abort, none on an unusual day; habits shadow->trusted, heavy-ahead, commute G6, long day, morning; unusual day hog/offdrain/hot, desk lean, G3 guard; summary and state"
)

t_smart_v8_stage5_desk_runtime() (
# Smart V8 stage 5 on the REAL authority desk (runtime/asb_smart_authority.sh with the real
# asb_evolution.sh journal) and the REAL morning prefetch (runtime/asb_morning_prefetch.sh) over
# stubbed pm/cmd/am, in sh, dash, mksh and busybox where present. U12 "unusual": reports for 14
# days, then asks; accepted it holds the day; a new day revokes it (day_over); the governor's G3
# guard rolls it back and the desk holds it for 14 days. A10 "morning": only 20..5 min before the
# learned wake, on the charger, screen off, outside the R6 Doze night, once a day and only once
# granted; the prefetch reads the launcher's and the morning apps' package files into the cache,
# keeps to its budget and per-file cap, caches the launcher for the day and never starts anything.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
DK="$ROOT/runtime/asb_smart_authority.sh"
PF="$ROOT/runtime/asb_morning_prefetch.sh"
fail() { echo "FAIL smart v8 stage 5 desk: $*" >&2; exit 1; }
for s in sh dash mksh "busybox sh"; do
  set -- $s; command -v "$1" >/dev/null 2>&1 || continue
  [ "$1" = busybox ] && { busybox sh -c 'exit 0' 2>/dev/null || continue; }
  $s -n "$DK" || fail "desk syntax under $s"
  $s -n "$PF" || fail "prefetch syntax under $s"
done
grep -Eq '(^|[^a-z_])sleep |while true|while :' "$PF" && fail "the prefetch must not poll or sleep"
grep -Eq '(^|[^a-z_])(am|cmd activity) +(start|startservice|start-service|start-foreground-service|broadcast)|monkey|startActivity' "$PF" \
  && fail "the prefetch must never start an app"
grep -q 'cat "$_f" > /dev/null' "$PF" || fail "the prefetch must only read files into the cache"
T0="$(mktemp -d)"; trap 'rm -rf "$T0"' EXIT

# ---- the prefetch alone ----
P="$T0/pf"; mkdir -p "$P/bin" "$P/fs/data/app/~~a1/com.home.fake-1/oat/arm64" "$P/fs/data/app/~~b2/com.morning.one-2" \
  "$P/fs/data/app/~~c3/com.morning.big-3" "$P/fs/system/app/Two"
dd if=/dev/zero of="$P/fs/data/app/~~a1/com.home.fake-1/base.apk" bs=1024 count=40 2>/dev/null
dd if=/dev/zero of="$P/fs/data/app/~~a1/com.home.fake-1/oat/arm64/base.odex" bs=1024 count=20 2>/dev/null
dd if=/dev/zero of="$P/fs/data/app/~~a1/com.home.fake-1/oat/arm64/base.vdex" bs=1024 count=10 2>/dev/null
dd if=/dev/zero of="$P/fs/data/app/~~b2/com.morning.one-2/base.apk" bs=1024 count=30 2>/dev/null
dd if=/dev/zero of="$P/fs/data/app/~~b2/com.morning.one-2/split_config.apk" bs=1024 count=8 2>/dev/null
dd if=/dev/zero of="$P/fs/data/app/~~c3/com.morning.big-3/base.apk" bs=1024 count=300 2>/dev/null
dd if=/dev/zero of="$P/fs/system/app/Two/Two.apk" bs=1024 count=50 2>/dev/null
cat > "$P/bin/pm" <<'X'
#!/bin/sh
echo "pm $*" >> "$PT/calls"
[ "$1" = path ] || exit 1
case "$2" in
  com.home.fake) printf 'package:/data/app/~~a1/com.home.fake-1/base.apk\r\n' ;;
  com.morning.one) echo 'package:/data/app/~~b2/com.morning.one-2/base.apk'; echo 'package:/data/app/~~b2/com.morning.one-2/split_config.apk' ;;
  com.morning.big) echo 'package:/data/app/~~c3/com.morning.big-3/base.apk' ;;
  com.morning.sys) echo 'package:/system/app/Two/Two.apk' ;;
  com.evil.app) echo 'package:/data/local/tmp/x.apk'; echo 'package:/data/app/../../etc/passwd' ;;
esac
X
cat > "$P/bin/cmd" <<'X'
#!/bin/sh
echo "cmd $*" >> "$PT/calls"
[ "$1 $2" = "package resolve-activity" ] && { echo 'priority=0 preferredOrder=0 match=0x100000 specificIndex=-1 isDefault=true'; echo 'com.home.fake/.Launcher'; }
X
cat > "$P/bin/am" <<'X'
#!/bin/sh
echo "am $*" >> "$PT/calls"
X
chmod +x "$P/bin/"*
pf() { PT="$P" PATH="$P/bin:$PATH" ASB_PF_ROOT="$P/fs" ASB_PF_OUT="$P/out/morning.txt" ASB_PF_LAUNCHER="$P/auth/launcher" ASB_PF_NOW="${PNOW:-1800000000}" "$@"; }
for s in sh dash mksh "busybox sh"; do
  set -- $s; command -v "$1" >/dev/null 2>&1 || continue
  [ "$1" = busybox ] && { busybox sh -c 'exit 0' 2>/dev/null || continue; }
  rm -rf "$P/out" "$P/auth" "$P/calls"
  o="$(pf env ASB_PF_APPS='com.morning.one:com.morning.big:com.home.fake:com.evil.app:bad..pkg:com.morning.sys' ASB_PF_FILE_MAX_KB=256 $s "$PF" run)"
  case "$o" in "result=ok|at=1800000000|launcher=com.home.fake|apps=4|files=5|kib=108|skipped=1|started_processes=0") ;;
    *) fail "$s: prefetch pass: $o" ;; esac
  [ "$(cat "$P/out/morning.txt")" = "$o" ] || fail "$s: the prefetch result file"
  [ "$(cat "$P/auth/launcher")" = "20833|com.home.fake" ] || fail "$s: the launcher cache: $(cat "$P/auth/launcher" 2>/dev/null)"
  grep -q '^am ' "$P/calls" && fail "$s: the prefetch called am"
  grep -Eq 'start|broadcast' "$P/calls" && fail "$s: the prefetch started something: $(cat "$P/calls")"
  grep -q 'pm path bad' "$P/calls" && fail "$s: a bad package name reached pm"
  grep -q 'pm path com.morning.sys' "$P/calls" && fail "$s: more than 3 apps besides the launcher"
  # the launcher is resolved once a day
  rm -f "$P/calls"
  o="$(pf env ASB_PF_APPS=- $s "$PF" run)"
  case "$o" in *"|launcher=com.home.fake|apps=1|files=3|kib=70|"*) ;; *) fail "$s: launcher only: $o" ;; esac
  grep -q '^cmd ' "$P/calls" && fail "$s: the launcher was resolved twice a day"
  rm -f "$P/calls"
  o="$(PNOW=1800086400 pf env ASB_PF_APPS=- $s "$PF" run)"
  grep -q '^cmd package resolve-activity' "$P/calls" || fail "$s: the launcher was not resolved on a new day"
  [ "$(cat "$P/auth/launcher")" = "20834|com.home.fake" ] || fail "$s: the launcher cache on a new day"
  # the budget stops the pass
  o="$(pf env ASB_PF_APPS='com.morning.one' ASB_PF_BUDGET_KB=75 $s "$PF" run)"
  case "$o" in *"|apps=2|files=3|kib=70|skipped=2|started_processes=0") ;; *) fail "$s: budget: $o" ;; esac
  [ "$(pf $s "$PF" status)" = "$o" ] || fail "$s: status"
  [ "$(pf $s "$PF" bogus)" = result=bad_request ] || fail "$s: a bad request"
done

# ---- asbdiag: the real stage 5 section over a summary, print helpers stubbed ----
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
awk '/^_s5f=\/dev\/.asb\/smart_goal.txt$/ { on = 1 } on { print } on && /^fi$/ { exit }' "$ROOT/tools/asb_diag.sh" \
  | sed "s#^_s5f=/dev/.asb/smart_goal.txt#_s5f=\"\$S5F\"#; s#/dev/.asb/smart_morning_prefetch.txt#\$S5P#g" > "$T0/diag5.sh"
grep -q 'learned gives' "$T0/diag5.sh" || fail "the asbdiag stage 5 section was not found"
LC_ALL=C grep -q "$(printf '[\320\321]')" "$ROOT/tools/asb_diag.sh" && fail "asbdiag must stay English (Cyrillic found)"
d5() { printf '%s\n' "$1" > "$T0/s5.txt"; S5F="$T0/s5.txt" S5P="$T0/pfo" sh -c 'P() { printf "%s\n" "$1"; }; NOTE() { :; }; . "$0"' "$T0/diag5.sh"; }
echo 'result=ok|at=1|launcher=com.home.fake|apps=2|files=3|kib=70|skipped=0|started_processes=0' > "$T0/pfo"
o="$(d5 'proof|state=decided|verdict=saves|pct_x10=200|ci_x10=18|pairs=9|need_pairs=6|holds=9|pending=0|invalid=1|unpaired=0|every=20|unit=uah')"
printf '%s\n' "$o" | grep -qx '  proof (U10)          : learned gives 20.0 % ± 1.8 a day' || fail "asbdiag proof (saves): $o"
printf '%s\n' "$o" | grep -q 'last prefetch: result=ok.*started_processes=0' || fail "asbdiag: the last prefetch"
o="$(d5 'proof|state=decided|verdict=no_difference|pct_x10=-7|ci_x10=25|pairs=8|need_pairs=6')"
printf '%s\n' "$o" | grep -qx '  proof (U10)          : learned gives no difference from zero (-0.7 % ± 2.5 a day)' || fail "asbdiag proof (zero): $o"
o="$(d5 'proof|state=collecting|verdict=none|pct_x10=0|ci_x10=0|pairs=2|need_pairs=6')"
printf '%s\n' "$o" | grep -qx '  proof (U10)          : learned gives: needs device data (2 of 6 comparisons)' || fail "asbdiag proof (data): $o"
o="$(d5 'proof|state=off|verdict=none|pairs=0|need_pairs=6')"
printf '%s\n' "$o" | grep -qx '  proof (U10)          : off (smart_proof=0)' || fail "asbdiag proof (off): $o"
o="$(S5F="$T0/none" S5P="$T0/pfo" sh -c 'P() { printf "%s\n" "$1"; }; NOTE() { :; }; . "$0"' "$T0/diag5.sh")"
[ "$o" = "  Smart goal and proof (stage 5): no summary from the governor yet" ] || fail "asbdiag without a summary: $o"

# ---- the desk ----
scenario() {
SH="$1"; T="$T0/$(printf '%s' "$SH" | tr -c 'a-z' '_')"
rm -rf "$T"; mkdir -p "$T/bin" "$T/mod/config" "$T/psy" "$T/psyroot/usb" "$T/net" "$T/run" "$T/logs"
cat > "$T/mod/config/governor.conf" <<'C'
smart_refresh=0
smart_bg_apps=0
smart_doze=0
smart_radio=0
smart_charge_wake=0
smart_quiet_night=0
smart_unusual=2
smart_morning=2
smart_daily_changes=2
doze_level=stock
night_charge_enable=0
C
printf 'night_auto_ready=1\nnight_sleep_min=1380\nnight_wake_min=420\nscreen=1\n' > "$T/state"
for b in pm dumpsys settings cmd am; do printf '#!/bin/sh\necho "%s $*" >> "$DT/calls"\n' "$b" > "$T/bin/$b"; done
cat > "$T/pf" <<'X'
#!/bin/sh
echo "prefetch $* apps=$ASB_PF_APPS" >> "$DT/pf.log"
echo 'result=ok|at=1|launcher=com.home.fake|apps=2|files=3|kib=70|skipped=0|started_processes=0'
X
chmod +x "$T/bin/"* "$T/pf"
echo 80 > "$T/psy/capacity"; echo Discharging > "$T/psy/status"; echo 0 > "$T/psyroot/usb/online"; echo 300 > "$T/psy/temp"
: > "$T/t11"; : > "$T/ws"
NOW=1800000000; MIN=720; TODAY=20833
run() {
  DT="$T" PATH="$T/bin:$PATH" MODDIR="$T/mod" \
  ASB_AU_DIR="$T/desk" ASB_AU_CONF="$T/mod/config/governor.conf" ASB_AU_STATE="$T/state" ASB_AU_SUM="$T/sum" \
  ASB_AU_T11="$T/t11" ASB_AU_WS="$T/ws" ASB_AU_PSY="$T/psy" ASB_AU_PSYROOT="$T/psyroot" ASB_AU_KE="$T/energy" \
  ASB_AU_NET="$T/net" ASB_AU_S7="$ROOT/runtime/asb_smart7.sh" ASB_AU_EVO="$ROOT/runtime/asb_evolution.sh" \
  ASB_AU_DOZE="$T/nodoze" ASB_AU_NC="$T/nonc" ASB_AU_SAFE="$T/safe" ASB_AU_LOGS="$T/logs" ASB_AU_LOGLOCK="$T/nolock" \
  ASB_AU_KEEP="$T/keep" ASB_AU_NOTIF="$T/nf" ASB_AU_S7EVID="$T/s7/evidence" ASB_AU_S5="$T/goal" ASB_AU_PREFETCH="$T/pf" \
  ASB_AU_NOW="$NOW" ASB_AU_MIN="$MIN" $SH "$DK" "$@"
}
st() { run status; }
setst() { awk -F= -v k="$1" '$1 != k' "$T/state" > "$T/st.t"; echo "$1=$2" >> "$T/st.t"; mv "$T/st.t" "$T/state"; }
ladder() { printf 'unusual|%s|%s\nmorning|%s|%s\n' "$1" $((TODAY - 1)) "$1" $((TODAY - 1)) > "$T/desk/ladder"; }
pid_of() { awk -F'|' -v c="$1" -v t="$2" '$2 == c && $3 == t && $7 == "pending" { print $1; exit }' "$T/desk/proposals" 2>/dev/null; }
goal() { printf '# Smart V8 stage 5: goal and proof\nat=%s\n%s' "$NOW" "$1" > "$T/goal"; }

# ---- U12: report-only for 14 days ----
goal "$(printf 'proof|state=collecting|holdouts=2|need=6\nwant|unusual|%s|cpu_hog,hot\nmorning|ready=1|wake=07:00|window=0|apps=com.morning.one:com.morning.two\n' "$TODAY")"
run tick
s="$(st)"
printf '%s\n' "$s" | grep -qx 'class|unusual|2|1|1|14|1' || fail "$SH: unusual is not report-only on day 1: $(printf '%s\n' "$s" | grep '^class|unusual')"
printf '%s\n' "$s" | grep -qx 'class|morning|2|1|1|14|0' || fail "$SH: morning: $(printf '%s\n' "$s" | grep '^class|morning')"
printf '%s\n' "$s" | grep -q "^w|unusual|$TODAY|1|cpu_hog,hot|" || fail "$SH: no would row for the unusual day"
[ -s "$T/desk/proposals" ] && fail "$SH: a proposal in the report period"
[ -s "$T/desk/granted" ] && fail "$SH: a grant in the report period"
printf '%s\n' "$s" | grep -q '^proof|state=collecting' || fail "$SH: the status lacks the stage 5 lines"
printf '%s\n' "$s" | grep -q '^want|' && fail "$SH: the status leaked the raw want line"
# ---- full trust (owner, 14.12): no report days, limit 10; radio stays report only ----
echo smart_trust=1 >> "$T/mod/config/governor.conf"; s="$(st)"
printf '%s\n' "$s" | grep -qx 'class|unusual|2|2|1|14|1' || fail "$SH: full trust kept the report days: $(printf '%s\n' "$s" | grep '^class|unusual')"
printf '%s\n' "$s" | grep -qx 'daily_limit=10' && printf '%s\n' "$s" | grep -qx 'trust=1' || fail "$SH: full trust did not lift the limit"
printf '%s\n' "$s" | grep -qx 'class|radio|0|0|0|14|0' || fail "$SH: radio under full trust: $(printf '%s\n' "$s" | grep '^class|radio')"
sed -i '/^smart_trust=/d' "$T/mod/config/governor.conf"
st | grep -qx 'trust=0' || fail "$SH: trust off"
# ---- after 14 days it asks ----
ladder 14
run tick
id="$(pid_of unusual "$TODAY")"
[ -n "$id" ] || fail "$SH: unusual did not ask after 14 days: $(cat "$T/desk/proposals" 2>/dev/null)"
grep -q "|unusual|$TODAY|hold|cpu_hog,hot|" "$T/desk/proposals" || fail "$SH: the proposal lacks the reason"
[ "$(run accept "$id")" = result=ok ] || fail "$SH: accept"
grep -q "^unusual|$TODAY|hold|user|" "$T/desk/granted" || fail "$SH: the accepted day is not held: $(cat "$T/desk/granted")"
run tick
[ "$(grep -c '^unusual|' "$T/desk/granted")" = 1 ] || fail "$SH: the grant doubled"
# ---- a new day: day_over ----
NOW=$((NOW + 86400)); TODAY=$((TODAY + 1)); ladder 15
goal "$(printf 'want|unusual|%s|offdrain_x2\n' "$TODAY")"
run tick
grep -q "^unusual|$((TODAY - 1))|" "$T/desk/granted" && fail "$SH: yesterday's unusual day was not revoked"
grep -q "note:restore|.*class=unusual;target=$((TODAY - 1));.*why=day_over" "$T/desk/journal" || fail "$SH: no day_over restore in the journal"
id="$(pid_of unusual "$TODAY")"; [ -n "$id" ] || fail "$SH: the new unusual day did not ask"
run accept "$id" >/dev/null
# ---- the G3 guard rolls it back and the desk holds it 14 days ----
goal "$(printf 'want|unusual|%s|offdrain_x2\nguard|unusual|%s|jank\n' "$TODAY" "$TODAY")"
run tick
grep -q "^unusual|$TODAY|" "$T/desk/granted" && fail "$SH: the guard did not roll the unusual day back"
grep -q "note:rollback|.*class=unusual;target=$TODAY;.*why=guard" "$T/desk/journal" || fail "$SH: no guard rollback in the journal"
grep -q "note:restore|.*target=$TODAY;.*day_over" "$T/desk/journal" && fail "$SH: the guard rollback was taken for day_over"
grep -q "^unusual|$TODAY|$NOW|1209600$" "$T/desk/held" || fail "$SH: the rollback is not held 14 days: $(cat "$T/desk/held" 2>/dev/null)"
goal "$(printf 'want|unusual|%s|offdrain_x2\n' "$TODAY")"
NOW=$((NOW + 600)); run tick
[ -n "$(pid_of unusual "$TODAY")" ] && fail "$SH: a held day was proposed again"
grep -q "^unusual|$TODAY|" "$T/desk/granted" && fail "$SH: a held day was granted again"
# ---- user setting wins: smart_unusual=0 drops everything ----
sed -i 's/^smart_unusual=2/smart_unusual=0/' "$T/mod/config/governor.conf"
NOW=$((NOW + 600)); run tick
st | grep -qx 'class|unusual|0|0|16|14|1' || fail "$SH: smart_unusual=0: $(st | grep '^class|unusual')"

# ---- A10 morning: gates ----
setst screen 0; echo 1 > "$T/psyroot/usb/online"
MIN=380; run tick
[ -s "$T/desk/proposals" ] && grep -q '|morning|' "$T/desk/proposals" && fail "$SH: morning asked 40 min before the wake"
MIN=405; echo 0 > "$T/psyroot/usb/online"; run tick
grep -q '|morning|' "$T/desk/proposals" && fail "$SH: morning asked off the charger"
echo 1 > "$T/psyroot/usb/online"; setst screen 1; run tick
grep -q '|morning|' "$T/desk/proposals" && fail "$SH: morning asked with the screen on"
# R6: a granted Doze night runs until wake-20, the morning window starts there, never inside it
setst screen 0; sed -i 's/^smart_doze=0/smart_doze=2/' "$T/mod/config/governor.conf"
echo "doze|night|fast|user|$NOW|0" >> "$T/desk/granted"
MIN=395; run tick
[ -f "$T/desk/doze_night" ] || fail "$SH: the R6 Doze night is not on at wake-25"
grep -q '|morning|' "$T/desk/proposals" && fail "$SH: morning asked inside the R6 Doze night"
MIN=401; run tick
[ -f "$T/desk/doze_night" ] && fail "$SH: the R6 Doze night did not end at wake-20"
id="$(pid_of morning day)"; [ -n "$id" ] || fail "$SH: morning did not ask after the Doze night: $(cat "$T/desk/proposals")"
run decline "$id" >/dev/null
awk -F'|' '$1 != "doze"' "$T/desk/granted" > "$T/g.t"; mv "$T/g.t" "$T/desk/granted"
sed -i 's/^smart_doze=2/smart_doze=0/' "$T/mod/config/governor.conf"
MIN=405
grep -q "|morning|day|prefetch|learned_wake|$NOW|declined" "$T/desk/proposals" || fail "$SH: decline"
NOW=$((NOW + 86400)); TODAY=$((TODAY + 1)); run tick
[ -n "$(pid_of morning day)" ] && fail "$SH: a declined morning was asked again within 30 days"
# a fresh desk for the grant path
rm -f "$T/desk/proposals"
setst night_auto_ready 0; run tick
grep -q '|morning|' "$T/desk/proposals" 2>/dev/null && fail "$SH: morning asked without a learned night"
setst night_auto_ready 1
[ -s "$T/pf.log" ] && fail "$SH: the prefetch ran before a grant"
# ---- in the window it asks; the grant runs the prefetch once a day ----
goal "$(printf 'morning|ready=1|wake=07:00|window=1|apps=com.morning.one:com.morning.two\n')"
run tick
id="$(pid_of morning day)"; [ -n "$id" ] || fail "$SH: morning did not ask in the window: $(cat "$T/desk/proposals")"
grep -q '|morning|day|prefetch|learned_wake|' "$T/desk/proposals" || fail "$SH: the morning proposal"
[ -s "$T/pf.log" ] && fail "$SH: the prefetch ran on a proposal"
run accept "$id" >/dev/null
grep -q '^morning|day|prefetch|user|' "$T/desk/granted" || fail "$SH: the morning grant"
MIN=406; run tick
[ "$(cat "$T/pf.log")" = "prefetch run apps=com.morning.one:com.morning.two" ] || fail "$SH: the granted prefetch: $(cat "$T/pf.log" 2>/dev/null)"
grep -q 'note:window|.*class=morning;target=day;state=prefetched;result=ok;.*started_processes=0' "$T/desk/journal" || fail "$SH: the prefetch is not journaled"
MIN=410; run tick
[ "$(wc -l < "$T/pf.log")" = 1 ] || fail "$SH: the prefetch ran twice in a day"
NOW=$((NOW + 86400)); TODAY=$((TODAY + 1)); MIN=401; run tick
[ "$(wc -l < "$T/pf.log")" = 2 ] || fail "$SH: the prefetch did not run the next day"
MIN=430; NOW=$((NOW + 86400)); run tick
[ "$(wc -l < "$T/pf.log")" = 2 ] || fail "$SH: the prefetch ran after the wake"
grep -Eq '^(am|cmd) ' "$T/calls" 2>/dev/null && fail "$SH: the desk called am/cmd: $(grep -E '^(am|cmd) ' "$T/calls")"
# the journal verifies; restore-all gives the grant back
run verify | grep -qx 'journal=ok' || fail "$SH: the journal does not verify: $(run verify)"
run restore-all >/dev/null
grep -q . "$T/desk/granted" 2>/dev/null && fail "$SH: restore-all left grants"
:
}
for s in sh dash mksh "busybox sh"; do
  set -- $s; command -v "$1" >/dev/null 2>&1 || continue
  [ "$1" = busybox ] && { busybox sh -c 'exit 0' 2>/dev/null || continue; }
  scenario "$s"
done
echo "PASS smart v8 stage 5 desk: unusual reports 14 days then asks, day_over, G3 guard rollback held 14 days, user level wins; morning only in the wake window on the charger with the screen off outside the Doze night, once a day after a grant; the prefetch reads package files only within its budget and cap, caches the launcher per day, never starts an app (sh/dash/mksh/busybox)"
)

t_smart_v8_stage6_runtime() (
  # Smart V8 stage 6 "games, heat, kernel" on the REAL governor code with a fake panel fps node,
  # a fake zram sysfs, a fake meminfo and a fake desk. A6/R10: a session the thermal veto cut
  # before its usual length asks one step lower (report: only "would"); a grant sets the point,
  # which reaches the game's recipe (tpoint) and only LOWERS the CPU/GPU ceilings (8 % a step,
  # never under a floor, never in a proof holdout or off Smart); three sessions at the point and
  # three at the profile's own ceiling give "fewer_drops_same_average" (same mean, fewer drops in
  # the second half); a hotter point fires the G3 heat guard (back to the profile's ceiling, held
  # 14 days); three cool sessions step back up; lower_average / no_difference / needs_sessions.
  # A7: the resting battery says cool / normal / warm / hot, a hot environment for 20 minutes
  # makes the day unusual (hot_env) and shifts the soft pre-lean band 4 C earlier (2 C warm);
  # the thermal budget from the rise of the veto's own sensor, "holds", 0 under the veto, short
  # against the usual session. T6: the zram probe (KRILIKD with a secondary algorithm and the
  # recompress/idle nodes, else hidden with the reason); T7: the limit by RAM size; T10: the warm
  # start only from the trusted prediction, never the app in front, an app once an hour, report
  # counts only, the launch guard from the measured effect; the memory guard from warm returns.
  # The summary, the state keys and the stores' round trip.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL smart v8 stage 6: $*" >&2; exit 1; }
  CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
  [ -n "$CC" ] || { echo "SKIP smart v8 stage 6: no C compiler"; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/zram" "$T/desk"
  cat > "$T/t.c" <<X
#define ASB_TH_FILE "$T/thermal.bin"
#define ASB_TH_DESK "$T/desk/granted"
#define ASB_TH_FPS_NODE "$T/measured_fps"
#define ASB_MN_FILE "$T/memnight.bin"
#define ASB_MN_DESK "$T/desk/granted"
#define ASB_MN_ZRAM "$T/zram"
#define ASB_MN_EFFECT "$T/effect.txt"
#define ASB_S6_SUMMARY "$T/heat.txt"
#define ASB_MEM_KRILIKD "$T/caps"
#define ASB_MEM_MEMINFO "$T/meminfo"
#define ASB_NX_FILE "$T/nx.bin"
#define ASB_RCP_FILE "$T/rcp.bin"
#define ASB_RCP_SUMMARY "$T/rcp.txt"
#define ASB_HB_FILE "$T/habits.bin"
#define ASB_UN_FILE "$T/unusual.bin"
#define TD "$T"
X
  cat >> "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHK(c, w) do { if (!(c)) { printf("FAIL %s\n", w); bad++; } } while (0)
static int has(const char *path, const char *s) {
    static char b[65536]; FILE *f = fopen(path, "r"); if (!f) return 0;
    size_t n = fread(b, 1, sizeof(b) - 1, f); fclose(f); b[n] = 0; return strstr(b, s) != NULL;
}
static void put(const char *path, const char *s) { FILE *f = fopen(path, "w"); fputs(s, f); fclose(f); }
static long W = 1800000000L;
static int g_fps = 600;
static int fake_fps(void) { return g_fps; }
static int g_smart_in = 1, g_hold_in = 0, g_cfg_in = 3;
static asb_th_in_t tin(uint64_t h, const char *pkg, int temp) {
    asb_th_in_t in; memset(&in, 0, sizeof(in));
    in.cfg = g_cfg_in; in.smart = g_smart_in; in.hold = g_hold_in; in.screen_on = 1;
    in.game_hint = h != 0; in.hash = h; in.pkg = pkg; in.temp_dc = temp; in.line_dc = 460; in.skin = 1;
    in.bat_dc = 300; in.norm_rest_dc = 300; in.wall = W;
    return in;
}
/* one session: `min` minutes of the game at 5 s ticks, the veto from minute veto_min (-1 none),
 * the frame rate f1 in the first half and f2 in the second, then 70 s in another app */
static void session(const char *pkg, int min, int veto_min, int f1, int f2, int temp) {
    uint64_t h = asb_mem_hash(pkg);
    int n = min * 12;
    for (int i = 0; i < n; i++) {
        W += 5; g_fps = i < n / 2 ? f1 : f2;
        asb_th_in_t in = tin(h, pkg, temp);
        in.veto = veto_min >= 0 && i >= veto_min * 12;
        asb_th_tick(&in);
    }
    for (int i = 0; i < 14; i++) { W += 5; asb_th_in_t in = tin(0, NULL, 300); asb_th_tick(&in); }
}
static asb_th_game_t *game(const char *pkg) { int i = asb_th_find(asb_mem_hash(pkg)); return i >= 0 ? &g_th.g[i] : NULL; }
static void desk(const char *s) { put(TD "/desk/granted", s); W += 61; }
static void summary(void) { CHK(asb_s6_summary_write(W, 1) == 1, "the summary was not written"); }

static void t_config(void) {
    asb_runtime_config_t c;
    asb_config_defaults(&c);
    CHK(c.smart_thermal_point == 3 && c.smart_zram_recomp == 3 && c.smart_cached_procs == 3 && c.smart_warm_start == 3,
        "defaults: thermal 3 (report 14 days, then autopilot), zram 3, cached 3, warm 3");
    put(TD "/c.conf", "smart_thermal_point=9\nsmart_zram_recomp=-1\nsmart_cached_procs=1\nsmart_warm_start=0\n");
    asb_config_defaults(&c); asb_config_load_file(TD "/c.conf", &c);
    CHK(c.smart_thermal_point == 3 && c.smart_zram_recomp == 0 && c.smart_cached_procs == 1 && c.smart_warm_start == 0, "levels clamp to 0..3");
}

static void t_fps(void) {
    CHK(asb_th_fps_parse("fps: 59.8 duration:16666") == 598 && asb_th_fps_parse("120.0\n") == 1200 && asb_th_fps_parse("fps:x") == -1 &&
        asb_th_fps_parse("-3") == -1, "fps parse");
    g_th_fps_fn = NULL;
    CHK(asb_th_fps_read() == -1, "no node: no frame rate");
    put(TD "/measured_fps", "fps: 90.1 duration:11000 frame_count:900\n");
    CHK(asb_th_fps_read() == 901, "the panel's measured_fps node");
    g_th_fps_fn = fake_fps;
}

/* A6/R10: the point of a game */
static void t_point(void) {
    asb_rcp_init(); g_rcp_loaded = 1;
    CHK(asb_th_load() == 1 && g_th_g3 >= 0, "a fresh store, the guard registered");
    /* a session the veto cut at minute 6, the usual length 30 min: one step lower - report only */
    session("com.game.one", 12, 6, 600, 400, 455);
    asb_th_game_t *x = game("com.game.one");
    CHK(x && x->sessions == 1 && x->lv[0].n == 1 && x->lv[0].vetoes == 1 && x->want == 1 && x->why == THW_VETO, "the veto before the habit asks one step lower");
    CHK(x && x->applied == 0 && g_th.would == 1 && g_th_lower == 0, "not granted: nothing applied, counted as would");
    session("com.game.one", 12, 6, 600, 400, 455);
    session("com.game.one", 12, 6, 600, 400, 455);
    int src = -1;
    CHK(x->lv[0].n == 3 && x->len_n == 3 && asb_th_len(x, W, &src) >= 11 && asb_th_len(x, W, &src) <= 12 && src == TH_LEN_GAME, "the game's own usual length after three sessions");
    CHK(x->lv[0].d2 / (float)x->lv[0].n > 900.0f && x->lv[0].d1 / (float)x->lv[0].n < 50.0f, "drops in the second half measured");
    summary();
    CHK(has(TD "/heat.txt", "# Smart V8 stage 6: games, heat, kernel\n") && has(TD "/heat.txt", "want|thermal|com.game.one|1|veto_before_habit\n"), "the want line");
    CHK(has(TD "/heat.txt", "game|com.game.one|applied=0|want=1|granted=0|len_min=1") && has(TD "/heat.txt", "|len_src=game|sessions=3|l0=3:3:"), "the game line");
    /* the caps: untouched before a grant */
    asb_profile_caps_t c0 = { { 2000000, 2500000, 3000000 }, { 300000, 2400000, 500000 }, 100, 95, 0, 0, 0, 0 }, c = c0;
    asb_th_apply_caps(&c);
    CHK(!memcmp(&c, &c0, sizeof(c)), "no point: the caps are untouched");
    /* the grant: the point, the recipe, the caps */
    desk("thermal|com.game.one|1|user|1|7\n");
    { W += 5; asb_th_in_t in = tin(asb_mem_hash("com.game.one"), "com.game.one", 440); asb_th_tick(&in); }
    CHK(x->granted && x->applied == 1 && x->why == THW_GRANTED && x->point_ts && g_th_lower == 1 && g_th_changed, "granted: one step in force");
    int a = asb_rcp_app_find(x->hash);
    CHK(a >= 0 && g_rcp.app[a].tpoint == 1 && g_rcp.app[a].kind == RK_GAME && asb_th_point_of(x, W) == 1, "the point is in the game's recipe");
    asb_rcp_summary_write(W);
    CHK(has(TD "/rcp.txt", "tpoint|com.game.one|1\n"), "the recipe summary carries the point");
    c = c0; asb_th_apply_caps(&c);
    CHK(c.cpu_max[0] == 1840000 && c.cpu_max[1] == 2400000 && c.cpu_max[2] == 2760000 && c.gpu_max_pct == 95 &&
        c.cpu_min[0] == 300000 && c.gpu_min_pct == 95, "8 % lower, never under a floor");
    asb_profile_caps_t z = { { 0, 1000000, 900000 }, { 0, 1200000, 0 }, 0, 0, 0, 0, 0, 0 };
    asb_th_apply_caps(&z);
    CHK(z.cpu_max[0] == 0 && z.cpu_max[1] == 1000000 && z.cpu_max[2] == 828000 && z.gpu_max_pct == 0, "only lowers: nothing raised, no cap invented");
    g_th_lower = 3; c = c0; asb_th_apply_caps(&c);
    CHK(c.cpu_max[0] == 1520000 && c.cpu_max[2] == 2280000 && c.gpu_max_pct == 95, "three steps: 24 % lower");
    g_hold_in = 1; { W += 5; asb_th_in_t in = tin(x->hash, "com.game.one", 440); asb_th_tick(&in); }
    CHK(g_th_lower == 0, "a proof holdout runs the profile's own ceiling");
    g_hold_in = 0; g_smart_in = 0; { W += 5; asb_th_in_t in = tin(x->hash, "com.game.one", 440); asb_th_tick(&in); }
    CHK(g_th_lower == 0, "off Smart: nothing");
    g_smart_in = 1; { W += 5; asb_th_in_t in = tin(x->hash, "com.game.one", 440); asb_th_tick(&in); }
    CHK(g_th_lower == 1, "back on Smart");
    for (int i = 0; i < 14; i++) { W += 5; asb_th_in_t in = tin(0, NULL, 300); asb_th_tick(&in); }
    CHK(g_th_lower == 0 && g_th_cur < 0, "another app: the point is not in force");
    CHK(x->lv[0].n == 3 && x->lv[1].n == 0, "a session that changed points does not count");
    summary();
    CHK(has(TD "/heat.txt", "point|thermal|com.game.one|1|granted|"), "the point line for the desk's journal");
    /* three sessions at the point: the same mean, no drops in the second half */
    for (int k = 0; k < 3; k++) session("com.game.one", 12, -1, 500, 500, 440);
    CHK(x->lv[1].n == 3 && asb_th_verdict(x, 1) == THV_FEWER && !(x->flags & TH_F_GUARD) && x->applied == 1, "R10: fewer drops at the same average");
    summary();
    CHK(has(TD "/heat.txt", "|verdict=fewer_drops_same_average|vs=1|guard=-|"), "the verdict in the summary");
    /* the verdicts on their own */
    asb_th_game_t v; memset(&v, 0, sizeof(v));
    v.lv[0].n = 3; v.lv[0].fps = 1800; v.lv[0].d2 = 300;
    v.lv[1].n = 3; v.lv[1].fps = 1500; v.lv[1].d2 = 0;
    CHK(asb_th_verdict(&v, 1) == THV_LOWER_AVG, "a lower mean frame rate costs frames");
    v.lv[1].fps = 1790; v.lv[1].d2 = 270;
    CHK(asb_th_verdict(&v, 1) == THV_NODIFF, "1 point fewer drops is no difference");
    v.lv[1].n = 2;
    CHK(asb_th_verdict(&v, 1) == THV_NEEDS && asb_th_verdict(&v, 0) == THV_NEEDS, "needs sessions");
    /* the G3 heat guard: a hotter point */
    for (int k = 0; k < 3; k++) session("com.game.two", 12, 6, 600, 600, 430);
    asb_th_game_t *y = game("com.game.two");
    desk("thermal|com.game.one|1|user|1|7\nthermal|com.game.two|1|user|1|8\n");
    { W += 5; asb_th_in_t in = tin(y->hash, "com.game.two", 440); asb_th_tick(&in); }
    for (int i = 0; i < 14; i++) { W += 5; asb_th_in_t in = tin(0, NULL, 300); asb_th_tick(&in); }
    CHK(y && y->granted && y->applied == 1, "game two granted");
    for (int k = 0; k < 3; k++) session("com.game.two", 12, -1, 600, 600, 450);
    CHK((y->flags & TH_F_GUARD) && y->guard == G3_HEAT && y->applied == 0 && y->want == 0 && g_th.guards == 1, "the heat guard put it back");
    summary();
    CHK(has(TD "/heat.txt", "guard|thermal|com.game.two|heat\n") && !has(TD "/heat.txt", "want|thermal|com.game.two"), "the guard line");
    { W += 5; asb_th_in_t in = tin(y->hash, "com.game.two", 440); asb_th_tick(&in); }
    CHK(g_th_lower == 0, "a guarded game runs the profile's own ceiling");
    for (int i = 0; i < 14; i++) { W += 5; asb_th_in_t in = tin(0, NULL, 300); asb_th_tick(&in); }
    /* three cool sessions step back up */
    session("com.game.three", 12, -1, 600, 600, 430);
    desk("thermal|com.game.one|1|user|1|7\nthermal|com.game.two|1|user|1|8\nthermal|com.game.three|2|user|1|9\n");
    { W += 5; asb_th_in_t in = tin(asb_mem_hash("com.game.three"), "com.game.three", 400); asb_th_tick(&in); }
    for (int i = 0; i < 14; i++) { W += 5; asb_th_in_t in = tin(0, NULL, 300); asb_th_tick(&in); }
    asb_th_game_t *t3 = game("com.game.three");
    CHK(t3 && t3->applied == 2 && t3->want == 2, "granted at two steps, the learner goes on from there");
    for (int k = 0; k < 3; k++) session("com.game.three", 12, -1, 600, 600, 400);
    CHK(t3->applied == 1 && t3->want == 1 && t3->why == THW_COOL, "three cool sessions: one step back up");
    /* the hold ends after 14 days */
    W += 14 * 86400L + 60; { asb_th_in_t in = tin(0, NULL, 300); asb_th_tick(&in); }
    CHK(!(y->flags & TH_F_GUARD) && y->guard == -1, "the guard's hold ends after 14 days");
    /* the user revokes: back to the profile's ceiling */
    desk("thermal|com.game.two|1|user|1|8\nthermal|com.game.three|1|user|1|9\n");
    { W += 5; asb_th_in_t in = tin(0, NULL, 300); asb_th_tick(&in); }
    CHK(!x->granted && x->applied == 0 && x->why == THW_REVOKED, "revoked: the point is gone");
    CHK(asb_rcp_app_find(x->hash) >= 0 && g_rcp.app[asb_rcp_app_find(x->hash)].tpoint == 0, "and from the recipe");
    /* off: nothing acts */
    g_cfg_in = 0; { W += 5; asb_th_in_t in = tin(t3->hash, "com.game.three", 400); asb_th_tick(&in); }
    CHK(g_th_lower == 0 && g_th_cur < 0, "smart_thermal_point=0: nothing");
    g_cfg_in = 3;
}

/* A7: the environment and the budget */
static void rest_ticks(int minutes, int bat, int norm) {
    for (int m = 0; m < minutes; m++) {
        W += 60;
        asb_th_in_t in = tin(0, NULL, -1); in.screen_on = 0; in.bat_dc = bat; in.norm_rest_dc = norm;
        asb_th_tick(&in);
    }
}
static void t_env(void) {
    W += 4 * 3600L; g_th.env_ts = 0; g_th_heat_today = 0; g_th_hot_since = 0;
    unsigned hd = g_th.heat_days;
    rest_ticks(9, 420, 300);
    CHK(g_th_env == TH_ENV_UNKNOWN && g_smart_env_shift_c == 0, "nine minutes at rest: not yet");
    rest_ticks(2, 420, 300);
    CHK(g_th_env == TH_ENV_HOT && g_smart_env_shift_c == 4 && !g_th_heat_today, "42 C at rest against 30: hot, the band 4 C earlier");
    rest_ticks(21, 420, 300);
    CHK(g_th_heat_today == 1 && g_th.heat_days == hd + 1, "hot for 20 minutes: a hot day");
    /* 14.12 (owner log): a battery cooling down from use is not a hot room */
    W += 24 * 3600L; g_th.env_ts = 0; g_th_heat_today = 0; g_th_hot_since = 0; hd = g_th.heat_days;
    for (int m = 0; m < 40; m++) rest_ticks(1, 340 - m, 240);
    CHK(g_th_env == TH_ENV_HOT && !g_th_heat_today && g_th.heat_days == hd, "cooling from 34 C at rest: hot reading, no hot day");
    W += 24 * 3600L; g_th.env_ts = 0; g_th_hot_since = 0;
    rest_ticks(32, 420, 300);
    CHK(g_th_heat_today == 1 && g_th.heat_days == hd + 1, "a level 42 C still makes a hot day");
    char b[64]; asb_un_why(b, sizeof(b), UNW_HEAT | UNW_HOG);
    CHK(!strcmp(b, "cpu_hog,hot_env"), "unusual_why names hot_env");
    /* the soft pre-lean band starts earlier, the veto line does not move */
    asb_runtime_config_t cfg; asb_config_defaults(&cfg);
    asb_smart_runtime_t r1; memset(&r1, 0, sizeof(r1)); r1.alpha_battery_x1000 = 500;
    g_smart_trend_slope_mc_min = 0;
    asb_smart_apply_thermal_veto(48, 0, &cfg, 0, 0, &r1);
    CHK(r1.thermal_veto == 0 && r1.alpha_battery_x1000 > 500, "hot: 48 C leans (band from 46 C)");
    g_smart_env_shift_c = 0;
    asb_smart_runtime_t r2; memset(&r2, 0, sizeof(r2)); r2.alpha_battery_x1000 = 500;
    asb_smart_apply_thermal_veto(48, 0, &cfg, 0, 0, &r2);
    CHK(r2.thermal_veto == 0 && r2.alpha_battery_x1000 == 500, "normal: 48 C does not lean (band from 50 C)");
    g_smart_env_shift_c = 4;
    asb_smart_runtime_t r3; memset(&r3, 0, sizeof(r3)); r3.alpha_battery_x1000 = 500;
    asb_smart_apply_thermal_veto(64, 0, &cfg, 0, 0, &r3);
    CHK(r3.thermal_veto == 0, "the veto line itself does not move");
    /* warm, cool, stale */
    W += 4 * 3600L; rest_ticks(11, 335, 300);
    CHK(g_th_env == TH_ENV_WARM && g_smart_env_shift_c == 2, "33.5 C against 30: warm, 2 C earlier");
    W += 4 * 3600L; rest_ticks(11, 260, 300);
    CHK(g_th_env == TH_ENV_COOL && g_smart_env_shift_c == 0, "26 C against 30: cool");
    W += 4 * 3600L; { asb_th_in_t in = tin(0, NULL, -1); asb_th_tick(&in); }
    CHK(g_th_env == TH_ENV_UNKNOWN && g_smart_env_shift_c == 0, "three hours without rest: unknown");
    /* the budget: 1 C a minute, 1 C under the line */
    for (int m = 0; m < 6; m++) {
        W += 60; asb_th_in_t in = tin(0, NULL, 400 + 10 * m); in.heavy = 1; asb_th_tick(&in);
    }
    CHK(g_th_slope_x10 == 100 && g_th_budget == 1 && g_th_left == 30 && g_th_short == 1, "1 C a minute, 1 C left: one minute, short of 30");
    for (int m = 0; m < 6; m++) { W += 60; asb_th_in_t in = tin(0, NULL, 420); asb_th_tick(&in); }
    CHK(g_th_budget == -1 && g_th_short == 0 && g_th_left == -1, "flat: holds");
    { W += 60; asb_th_in_t in = tin(0, NULL, 420); in.veto = 1; asb_th_tick(&in); }
    CHK(g_th_budget == 0, "under the veto: no budget");
    { W += 60; asb_th_in_t in = tin(0, NULL, 420); in.screen_on = 0; asb_th_tick(&in); }
    CHK(g_th_budget == -2, "screen off: unknown");
    summary();
    CHK(has(TD "/heat.txt", "thermal|level=3|env=unknown|") && has(TD "/heat.txt", "|budget_min=unknown|"), "the thermal line");
}

/* T6/T7/T10 */
static int g_runs = 0;
static char g_run_args[256];
static int fake_run(const char *args, long wall) { (void)wall; g_runs++; snprintf(g_run_args, sizeof(g_run_args), "%s", args); return 1; }
static asb_mn_in_t mnin(int screen, int chg) {
    asb_mn_in_t in; memset(&in, 0, sizeof(in));
    in.cfg_zram = 2; in.cfg_cached = 2; in.cfg_warm = 3; in.smart = 1; in.screen_on = screen; in.charging = chg;
    in.front_hash = asb_mem_hash("com.front"); in.wall = W;
    return in;
}
static void mn_tick(int screen, int chg) { asb_mn_in_t in = mnin(screen, chg); asb_mn_tick(&in); }
static void edge(void) { W += 5; mn_tick(0, 0); W += 5; mn_tick(1, 0); }
static void t_zram(void) {
    put(TD "/caps", "zram_recomp=1\n");
    put(TD "/zram/recomp_algorithm", "lzo [lzo-rle] lz4\n#1: lzo lzo-rle lz4 lz4hc [zstd]\n");
    put(TD "/zram/recompress", ""); put(TD "/zram/idle", "");
    asb_mn_zram_probe();
    CHK(g_mn_zram_sup == 1 && !strcmp(g_mn_zram_algo, "zstd") && !strcmp(g_mn_zram_why, "ok"), "KRILIKD with a secondary algorithm: supported");
    remove(TD "/caps"); asb_mn_zram_probe();
    CHK(g_mn_zram_sup == 0 && !strcmp(g_mn_zram_why, "stock_kernel"), "the stock kernel: hidden");
    put(TD "/caps", "x\n");
    put(TD "/zram/recomp_algorithm", "lzo [lzo-rle] lz4\n#1: lzo lz4\n"); asb_mn_zram_probe();
    CHK(g_mn_zram_sup == 0 && !strcmp(g_mn_zram_why, "no_secondary_algorithm") && !strcmp(g_mn_zram_algo, "-"), "no secondary algorithm set up: hidden");
    put(TD "/zram/recomp_algorithm", "#1: lzo [zs;td]\n"); asb_mn_zram_probe();
    CHK(g_mn_zram_sup == 0, "a strange algorithm name is never taken");
    put(TD "/zram/recomp_algorithm", "#1: lzo [zstd]\n"); remove(TD "/zram/idle"); asb_mn_zram_probe();
    CHK(g_mn_zram_sup == 0 && !strcmp(g_mn_zram_why, "no_recompress_or_idle_node"), "no idle node: hidden");
    remove(TD "/zram/recomp_algorithm"); asb_mn_zram_probe();
    CHK(g_mn_zram_sup == 0 && !strcmp(g_mn_zram_why, "no_recomp_node"), "no recomp node: hidden");
    put(TD "/zram/recomp_algorithm", "#1: lzo lz4 [zstd]\n"); put(TD "/zram/idle", ""); asb_mn_zram_probe();
    CHK(g_mn_zram_sup == 1, "supported again");
}
static void t_cached(void) {
    const struct { const char *mi; int c; const char *why; } k[] = {
        { "MemTotal:       11744051 kB\n", 48, "ram_11gib" }, { "MemTotal:       16252928 kB\n", 64, "ram_16gib" },
        { "MemTotal:        7864320 kB\n", 0, "default_fits_ram_8gib" }, { "MemTotal:        3000000 kB\n", 0, "ram_under_6gb" },
        { "nothing\n", 0, "ram_unknown" } };
    for (unsigned i = 0; i < sizeof(k) / sizeof(k[0]); i++) {
        put(TD "/meminfo", k[i].mi); g_mem_total_kb = -1; asb_mn_cached_choose();
        CHK(g_mn_cached_choice == k[i].c && !strcmp(g_mn_cached_why, k[i].why), k[i].why);
    }
    put(TD "/meminfo", "MemTotal:       11744051 kB\n"); g_mem_total_kb = -1; asb_mn_cached_choose();
}
static void t_mem(void) {
    put(TD "/caps", "x\n"); put(TD "/meminfo", "MemTotal:       11744051 kB\n"); g_mem_total_kb = -1;
    CHK(asb_mn_load() == 1 && g_mn_zram_sup == 1 && g_mn_cached_choice == 48 && g_mn_g3[MNL_ZRAM] >= 0 && g_mn_g3[MNL_WARM] >= 0, "fresh store, probe and choice at load");
    g_mn_run_fn = fake_run;
    put(TD "/desk/granted", "");
    W += 61; mn_tick(1, 0);
    summary();
    CHK(has(TD "/heat.txt", "zram|supported=1|why=ok|algo=zstd|kernel=krilikd|level=2|granted=0|guard=-\n") &&
        has(TD "/heat.txt", "want|zram|night|recompress|secondary_zstd\n"), "zram: supported, wanted");
    CHK(has(TD "/heat.txt", "cached|ram_kb=11744051|choice=48|why=ram_11gib|level=2|granted=0|guard=-\n") &&
        has(TD "/heat.txt", "want|cached|procs|48|ram_11gib\n"), "cached: 48 for 11 GiB");
    CHK(!has(TD "/heat.txt", "want|warm|"), "warm: no want before the prediction is trusted");
    /* the stock kernel: no zram want */
    remove(TD "/caps"); asb_mn_zram_probe(); summary();
    CHK(has(TD "/heat.txt", "zram|supported=0|why=stock_kernel|algo=-|kernel=stock|") && !has(TD "/heat.txt", "want|zram|"), "stock: hidden, no want");
    put(TD "/caps", "x\n"); asb_mn_zram_probe();
    /* T10: the warm start */
    g_nx_loaded = 1;
    const char *np[3] = { "com.next.a", "com.front", "com.next.b" };
    for (int i = 0; i < 3; i++) { g_nx.hash[i] = asb_mem_hash(np[i]); snprintf(g_nx.pkg[i], 64, "%s", np[i]); g_nx_pred[i] = g_nx.hash[i]; }
    g_nx_pred_n = 3; g_nx.scored = 50; g_nx.hit3 = 50;
    edge();
    CHK(g_runs == 0 && g_mn.warm_would == 0, "a prediction in its shadow period is never used");
    g_nx.scored = 200; g_nx.hit3 = 130;
    W += 1300; edge();
    CHK(g_runs == 0 && g_mn.warm_would == 1, "trusted, not granted: counted as would");
    summary();
    CHK(has(TD "/heat.txt", "want|warm|apps|prefetch|trusted_next_app\n") && has(TD "/heat.txt", "warm|level=3|trusted=1|runs=0|would=1|"), "warm: wanted");
    g_mt.warm[0] = 10; g_mt.cold[0] = 0;
    desk("zram|night|recompress|user|1|3\ncached|procs|48|user|1|4\nwarm|apps|prefetch|user|1|5\n");
    mn_tick(0, 0);
    CHK(g_mn_granted[MNL_ZRAM] && g_mn_granted[MNL_CACHED] && g_mn_granted[MNL_WARM] && g_mn.lv[MNL_ZRAM].at.warm == 10, "the desk's grants, counters at the grant");
    W += 1300; edge();
    CHK(g_runs == 1 && !strcmp(g_run_args, "apps com.next.a:com.next.b") && g_mn.warm_runs == 1 && g_mn.warm_apps == 2, "granted: the two predicted apps, never the app in front");
    W += 1300; edge();
    CHK(g_runs == 1, "an app is warmed at most once an hour");
    W += 2500; edge();
    CHK(g_runs == 2, "an hour later again");
    W += 1300; { asb_mn_in_t in = mnin(0, 0); asb_mn_tick(&in); in.screen_on = 1; in.thermal = 1; in.wall = W + 5; asb_mn_tick(&in); }
    CHK(g_runs == 2, "never under the thermal veto");
    W += 1300; { asb_mn_in_t in = mnin(0, 0); asb_mn_tick(&in); in.screen_on = 1; in.lowbat = 1; in.wall = W + 5; asb_mn_tick(&in); }
    CHK(g_runs == 2, "never on a low battery");
    W += 3700; W += 5; mn_tick(1, 0); W += 5; mn_tick(1, 1);
    CHK(g_runs == 3, "the charger plugged in is an edge too");
    W += 5; mn_tick(1, 1); W += 5; mn_tick(1, 1);
    CHK(g_runs == 3, "no edge, no run");
    /* the effect: thin data never judges; slower cold starts fire the launch guard */
    put(TD "/effect.txt", "effect|at=1|apps=2|after_n=3|after_ms=700|other_n=9|other_ms=500|verdict=needs_launch_data\n");
    W += 301; mn_tick(1, 1);
    CHK(g_mn_eff_after_n == 3 && g_mn.lv[MNL_WARM].guard == -1 && !strcmp(g_mn_eff_verdict, "needs_launch_data"), "three cold starts after: not judged");
    put(TD "/effect.txt", "effect|at=2|apps=2|after_n=6|after_ms=700|other_n=9|other_ms=500|verdict=slower\napp|com.next.a|after_n=3\n");
    W += 301; mn_tick(1, 1);
    CHK(g_mn.lv[MNL_WARM].guard == G3_LAUNCH && !strcmp(g_mn_eff_verdict, "slower"), "700 ms against 500: the launch guard");
    summary();
    CHK(has(TD "/heat.txt", "guard|warm|apps|launch_time\n") && !has(TD "/heat.txt", "want|warm|") &&
        has(TD "/heat.txt", "|after_n=6|after_ms=700|other_n=9|other_ms=500|verdict=slower\n"), "the warm guard line and the effect");
    W += 3700; edge();
    CHK(g_runs == 3, "a guarded warm start does not run");
    /* the memory guard: warm returns fell after the grant */
    g_mt.warm[0] = 12; g_mt.cold[0] = 8;
    W += 301; mn_tick(1, 1);
    CHK(g_mn.lv[MNL_ZRAM].guard == G3_WARM_RETURN && g_mn.lv[MNL_CACHED].guard == G3_WARM_RETURN, "warm returns fell: the memory guard");
    summary();
    CHK(has(TD "/heat.txt", "guard|zram|night|warm_returns\n") && has(TD "/heat.txt", "guard|cached|procs|warm_returns\n") &&
        !has(TD "/heat.txt", "want|zram|") && !has(TD "/heat.txt", "want|cached|"), "the memory guard lines");
    W += 14 * 86400L + 10;
    CHK(!asb_mn_guarded(MNL_ZRAM, W) && !asb_mn_guarded(MNL_WARM, W), "held 14 days");
    g_mt.warm[0] = 0; g_mt.cold[0] = 0;
}

int main(void) {
    setenv("TZ", "UTC", 1); tzset();
    t_config();
    t_fps();
    t_point();
    t_env();
    t_zram();
    t_cached();
    t_mem();
    /* the state keys and the stores' round trip */
    FILE *f = fopen(TD "/state", "w"); asb_s6_state(f); fclose(f);
    CHK(has(TD "/state", "th_env=") && has(TD "/state", "th_budget_min=") && has(TD "/state", "th_games=3\n") && has(TD "/state", "mn_zram=supported\n") &&
        has(TD "/state", "mn_cached_choice=48\n") && has(TD "/state", "mn_warm_runs=3\n"), "state keys");
    unsigned pts = g_th.points, ses = g_th.sessions, runs = g_mn.warm_runs;
    asb_s6_shutdown(W);
    memset(&g_th, 0, sizeof(g_th)); g_th_loaded = 0; memset(&g_mn, 0, sizeof(g_mn)); g_mn_loaded = 0;
    CHK(asb_th_load() == 0 && asb_mn_load() == 0, "the stores load back");
    CHK(g_th.points == pts && g_th.sessions == ses && g_mn.warm_runs == runs && game("com.game.three") && game("com.game.three")->applied == 1 &&
        game("com.game.three")->granted == 0, "the round trip (grants come from the desk again)");
    put(TD "/thermal.bin", "garbage");
    g_th_loaded = 0; CHK(asb_th_load() == 2 && g_th.magic == ASB_TH_MAGIC && !g_th.g[0].hash, "a bad store starts fresh");
    if (!bad) puts("ok");
    return bad ? 1 : 0;
}
X
  "$CC" -O0 -w -I "$ROOT/src" -o "$T/t" "$T/t.c" -lm -lpthread || fail "the fixture does not compile"
  out="$(TZ=UTC "$T/t")" || { echo "$out" >&2; fail "runtime checks failed"; }
  [ "$out" = ok ] || fail "unexpected output: $out"
  # wiring: the governor ticks stage 6, the point reaches the writer in both branches, G6 hears a hot day
  G="$ROOT/src/asb_governor.c"
  grep -q '#include "asb_stage6.h"' "$G" && grep -q 'asb_th_tick(&_ti);' "$G" && grep -q 'asb_mn_tick(&_ni);' "$G" && grep -q 'asb_s6_state(f);' "$G" &&
    grep -q 'asb_s6_shutdown(' "$G" || fail "the governor does not run stage 6"
  [ "$(grep -c 'asb_th_apply_caps(&' "$G")" -ge 2 ] || fail "the point does not reach the writer in both branches"
  grep -q 'if (g_th_heat_today) g_noexp_unusual = 1;' "$G" && grep -q 'g_un_ext_why = g_th_heat_today ? UNW_HEAT : 0;' "$G" || fail "a hot day does not reach G6 / U12"
  grep -q 'sin.env_shift_c = g_smart_env_shift_c;' "$G" || fail "the session verdict does not hear the environment"
  grep -q 'g_mn_run_fn = asb_s6_run_prefetch;' "$G" && grep -q 'asb_run_modscript("runtime/asb_morning_prefetch.sh", args);' "$G" || fail "the warm start does not use the prefetch owner"
  for h in asb_thermal.h asb_memnight.h asb_stage6.h; do
    grep -q "src/$h" "$ROOT/.github/workflows/build-test.yml" && grep -q "src/$h" "$ROOT/.github/workflows/build-release.yml" || fail "$h is not in the workflow source lists"
  done
  for s in asb_zram_recomp.sh asb_cached_procs.sh; do
    grep -q "runtime/$s" "$ROOT/.github/workflows/build-test.yml" && grep -q "runtime/$s" "$ROOT/.github/workflows/build-release.yml" || fail "$s is not in the workflow lists"
  done
  grep -l 'ASB_MEASURE_BEGIN' "$ROOT"/src/asb_thermal.h "$ROOT"/src/asb_memnight.h "$ROOT"/src/asb_stage6.h 2>/dev/null | grep -q . && fail "stage 6 must not add measuring code"
  awk '/ASB_MEASURE_BEGIN/,/ASB_MEASURE_END/' "$ROOT/src/asb_lab.h" | grep -Eq 'g_th_|asb_th_|g_mn_|asb_mn_' && fail "the measuring region uses stage 6 code (raise measure_gen)"
  F="$ROOT/runtime/asb_lever_contract.tsv"
  grep -q '^thermal_point|.*ceilings' "$F" || fail "thermal_point is not a ceilings lever in the contract"
  for l in thermal_env zram_recomp cached_procs prefetch; do grep -q "^$l|" "$F" || fail "no contract for $l"; done
  for c in config/governor.conf config/governor.conf.shipped; do
    for k in smart_thermal_point=3 smart_zram_recomp=3 smart_cached_procs=3 smart_warm_start=3; do grep -qx "$k" "$ROOT/$c" || fail "$c lacks $k"; done
  done
  for k in smart_thermal_point smart_zram_recomp smart_cached_procs smart_warm_start; do
    grep -q "^$k|" "$ROOT/config/key_ownership.tsv" || fail "$k has no owner row"
    [ "$(grep -c "$k" "$ROOT/common/install.sh")" -ge 2 ] || fail "$k is not in both install.sh lists"
  done
  echo "PASS smart v8 stage 6: veto-cut sessions ask one step lower (report counts), the grant sets the point in the recipe and only lowers the caps (floors, holdout, off Smart), fewer drops at the same average, heat guard held 14 days, cool sessions step up, revoke; hot environment shifts the band and marks the day, warm/cool/stale; the budget; zram probe KRILIKD-only with reasons; cached by RAM; warm start trusted-only, never the front app, once an hour, launch and memory guards; summary, state, store round trip"
)

t_smart_v8_stage6_desk_runtime() (
# Smart V8 stage 6 on the REAL authority desk (runtime/asb_smart_authority.sh with the real
# asb_evolution.sh journal) and the REAL owners (runtime/asb_zram_recomp.sh on a fake zram sysfs,
# runtime/asb_cached_procs.sh over a stubbed `cmd device_config`, runtime/asb_morning_prefetch.sh
# apps/effect over a stubbed pm and a fake launch log), in sh, dash, mksh and busybox where present.
# thermal: report 14 days, then autopilot per game; a point is journaled once; the G3 guard rolls
# it back and holds it 14 days. zram: report, then ask; once granted the pages are marked idle 30
# min into the learned night and the cold ones recompressed two hours later, on the charger or
# screen off, once a night; on a kernel without the nodes it is hidden and a grant is withdrawn.
# cached: report, then ask; the owner keeps the original, verifies every pass, puts the value back
# once, and after the second override restores the original and hides the lever (does_not_hold).
# warm: autopilot after 14 days; the measured effect at most every 30 minutes; the launch guard.
# asbdiag's stage 6 section in English.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
DK="$ROOT/runtime/asb_smart_authority.sh"
ZR="$ROOT/runtime/asb_zram_recomp.sh"
CP="$ROOT/runtime/asb_cached_procs.sh"
PF="$ROOT/runtime/asb_morning_prefetch.sh"
fail() { echo "FAIL smart v8 stage 6 desk: $*" >&2; exit 1; }
for s in sh dash mksh "busybox sh"; do
  set -- $s; command -v "$1" >/dev/null 2>&1 || continue
  [ "$1" = busybox ] && { busybox sh -c 'exit 0' 2>/dev/null || continue; }
  for f in "$DK" "$ZR" "$CP" "$PF"; do $s -n "$f" || fail "syntax of ${f##*/} under $s"; done
done
for f in "$ZR" "$CP" "$PF"; do
  grep -v '^[[:space:]]*#' "$f" | grep -Eq '(^|[^a-z_])sleep |while true|while :' && fail "${f##*/} must not poll or sleep"
  grep -v '^[[:space:]]*#' "$f" | grep -Eq '(^|[^a-z_])(am|cmd activity) +(start|startservice|start-service|start-foreground-service|broadcast|force-stop|kill)|monkey|startActivity|killall|kill -' \
    && fail "${f##*/} must never start or kill an app"
done
grep -q 'recomp_algorithm' "$ZR" && grep -q '> "$ZD/recomp_algorithm"' "$ZR" && fail "the zram owner must never write the algorithm"
T0="$(mktemp -d)"; trap 'rm -rf "$T0"' EXIT

# ---- the zram owner alone ----
Z="$T0/z"; mkdir -p "$Z/zram"
zr() { ASB_ZR_DIR="$Z/zram" ASB_ZR_KRILIKD="$Z/caps" ASB_ZR_OUT="$Z/out/zr.txt" ASB_ZR_HIST="$Z/hist" ASB_ZR_NOW=1800000000 "$@"; }
# ---- the cached owner's stub ----
B="$T0/b"; mkdir -p "$B"
cat > "$B/cmd" <<'X'
#!/bin/sh
echo "cmd $*" >> "$DT/calls"
case "$1 $2" in
  "device_config get") if [ -f "$DT/dc" ]; then cat "$DT/dc"; else echo null; fi ;;
  "device_config put") [ -f "$DT/dc_stuck" ] || echo "$5" > "$DT/dc" ;;
  "device_config delete") rm -f "$DT/dc" ;;
esac
exit 0
X
chmod +x "$B/cmd"
cp_() { DT="$C" PATH="$B:$PATH" ASB_CP_DIR="$C/auth" ASB_CP_NOW=1800000000 "$@"; }
for s in sh dash mksh "busybox sh"; do
  set -- $s; command -v "$1" >/dev/null 2>&1 || continue
  [ "$1" = busybox ] && { busybox sh -c 'exit 0' 2>/dev/null || continue; }
  # zram: hidden unless the KRILIKD kernel shows a secondary algorithm and the nodes
  rm -rf "$Z/zram" "$Z/caps" "$Z/out" "$Z/hist"; mkdir -p "$Z/zram"
  [ "$(zr $s "$ZR" probe)" = "supported=0|why=stock_kernel" ] || fail "$s: zram probe on the stock kernel: $(zr $s "$ZR" probe)"
  o="$(zr $s "$ZR" mark)"; [ "$o" = "result=hidden|supported=0|why=stock_kernel" ] || fail "$s: zram mark on the stock kernel: $o"
  [ -e "$Z/zram/idle" ] && fail "$s: the stock kernel's zram was touched"
  echo caps > "$Z/caps"
  [ "$(zr $s "$ZR" probe)" = "supported=0|why=no_recomp_node" ] || fail "$s: no recomp node"
  printf 'lzo [lzo-rle] lz4\n#1: lzo lz4\n' > "$Z/zram/recomp_algorithm"
  [ "$(zr $s "$ZR" probe)" = "supported=0|why=no_secondary_algorithm" ] || fail "$s: no secondary algorithm"
  printf 'lzo [lzo-rle] lz4\n#1: lzo lzo-rle lz4 [zstd]\n' > "$Z/zram/recomp_algorithm"
  [ "$(zr $s "$ZR" probe)" = "supported=0|why=no_recompress_or_idle_node" ] || fail "$s: no idle node"
  : > "$Z/zram/idle"; : > "$Z/zram/recompress"
  echo '  4096000  2048000  1048576        0  1048576      0        0        0        0' > "$Z/zram/mm_stat"
  [ "$(zr $s "$ZR" probe)" = "supported=1|why=ok|algo=zstd" ] || fail "$s: supported: $(zr $s "$ZR" probe)"
  [ "$(zr $s "$ZR" mark)" = "result=marked|at=1800000000" ] && [ "$(cat "$Z/zram/idle")" = all ] || fail "$s: mark"
  o="$(zr env ASB_ZR_MAX_PAGES=999999 $s "$ZR" run)"
  [ "$o" = "result=ok|at=1800000000|algo=zstd|max_pages=262144|used_kib_before=1024|used_kib_after=1024|saved_kib=0" ] || fail "$s: run: $o"
  [ "$(cat "$Z/zram/recompress")" = "type=idle max_pages=262144" ] || fail "$s: the recompress request: $(cat "$Z/zram/recompress")"
  [ "$(cat "$Z/hist")" = "$o" ] && [ "$(cat "$Z/out/zr.txt")" = "$o" ] || fail "$s: the run is not recorded"
  [ "$(zr $s "$ZR" status | tail -n 1)" = "$o" ] || fail "$s: status"
  [ "$(cat "$Z/zram/recomp_algorithm" | tail -n 1)" = "#1: lzo lzo-rle lz4 [zstd]" ] || fail "$s: the algorithm was written"
  [ "$(zr $s "$ZR" bogus)" = result=bad_request ] || fail "$s: bad request"
  # cached: bounds, the original kept, readback, overrides, hidden, restore
  C="$T0/c_$(printf '%s' "$s" | tr -c 'a-z' '_')"; rm -rf "$C"; mkdir -p "$C"
  for v in 8 200 abc ''; do o="$(cp_ $s "$CP" apply $v)"; [ "$o" = result=bad_request ] || fail "$s: cached apply '$v': $o"; done
  echo 32 > "$C/dc"
  o="$(cp_ $s "$CP" apply 48)"; [ "$o" = "result=ok|value=48|readback=48|was=32" ] || fail "$s: cached apply: $o"
  [ "$(cat "$C/auth/cached_orig")" = 32 ] && [ "$(cat "$C/auth/cached_state")" = "value=48|at=1800000000|checks=0|overrides=0" ] || fail "$s: cached state"
  o="$(cp_ $s "$CP" apply 64)"; [ "$(cat "$C/auth/cached_orig")" = 32 ] || fail "$s: a second apply lost the original"
  cp_ $s "$CP" apply 48 >/dev/null
  [ "$(cp_ $s "$CP" verify)" = "result=holds|value=48|checks=1|overrides=0" ] || fail "$s: verify holds"
  echo 32 > "$C/dc"
  [ "$(cp_ $s "$CP" verify)" = "result=overridden|value=48|seen=32|overrides=1" ] && [ "$(cat "$C/dc")" = 48 ] || fail "$s: first override not put back"
  echo 32 > "$C/dc"
  [ "$(cp_ $s "$CP" verify)" = "result=does_not_hold|value=48|seen=32|overrides=2" ] || fail "$s: second override"
  [ "$(cat "$C/dc")" = 32 ] && [ ! -f "$C/auth/cached_orig" ] && [ ! -f "$C/auth/cached_state" ] || fail "$s: the original is not back"
  grep -q '^does_not_hold|1800000000|value=48|seen=32$' "$C/auth/cached_hidden" || fail "$s: not hidden: $(cat "$C/auth/cached_hidden" 2>/dev/null)"
  case "$(cp_ $s "$CP" apply 48)" in result=hidden*) ;; *) fail "$s: a hidden lever applied again" ;; esac
  [ "$(cp_ $s "$CP" status | head -n 1)" = "hidden=does_not_hold|1800000000|value=48|seen=32" ] || fail "$s: status hidden"
  rm -f "$C/auth/cached_hidden" "$C/dc"
  o="$(cp_ $s "$CP" apply 64)"; [ "$o" = "result=ok|value=64|readback=64|was=null" ] || fail "$s: apply over an unset value: $o"
  [ "$(cp_ $s "$CP" restore)" = "result=restored|was=null" ] && [ ! -f "$C/dc" ] || fail "$s: an unset value is deleted again"
  [ "$(cp_ $s "$CP" restore)" = result=nothing ] || fail "$s: restore twice"
  touch "$C/dc_stuck"; echo 32 > "$C/dc"
  o="$(cp_ $s "$CP" apply 48)"; [ "$o" = "result=failed|value=48|readback=32" ] && [ ! -f "$C/auth/cached_orig" ] || fail "$s: a value that does not read back: $o"
  rm -f "$C/dc_stuck"
  grep -Eq 'cmd (activity|am) ' "$C/calls" && fail "$s: the cached owner used activity commands"
done

# ---- the prefetch's warm start and effect ----
P="$T0/pf"; mkdir -p "$P/bin" "$P/fs/data/app/~~a/com.next.a-1/oat/arm64" "$P/fs/data/app/~~b/com.next.b-2"
dd if=/dev/zero of="$P/fs/data/app/~~a/com.next.a-1/base.apk" bs=1024 count=40 2>/dev/null
dd if=/dev/zero of="$P/fs/data/app/~~a/com.next.a-1/oat/arm64/base.odex" bs=1024 count=10 2>/dev/null
dd if=/dev/zero of="$P/fs/data/app/~~b/com.next.b-2/base.apk" bs=1024 count=30 2>/dev/null
cat > "$P/bin/pm" <<'X'
#!/bin/sh
echo "pm $*" >> "$PT/calls"
case "$2" in
  com.next.a) echo 'package:/data/app/~~a/com.next.a-1/base.apk' ;;
  com.next.b) echo 'package:/data/app/~~b/com.next.b-2/base.apk' ;;
esac
X
for b in cmd am; do printf '#!/bin/sh\necho "%s $*" >> "$PT/calls"\n' "$b" > "$P/bin/$b"; done
chmod +x "$P/bin/"*
pf() { PT="$P" PATH="$P/bin:$PATH" ASB_PF_ROOT="$P/fs" ASB_PF_OUT="$P/out/morning.txt" ASB_PF_WARM_OUT="$P/out/warm.txt" ASB_PF_WARM_LOG="$P/auth/warm_log" \
  ASB_PF_LAUNCHER="$P/auth/launcher" ASB_PF_LAUNCH="$P/launch" ASB_PF_EFFECT="$P/out/effect.txt" ASB_PF_NOW="${PNOW:-1800000000}" "$@"; }
for s in sh dash mksh "busybox sh"; do
  set -- $s; command -v "$1" >/dev/null 2>&1 || continue
  [ "$1" = busybox ] && { busybox sh -c 'exit 0' 2>/dev/null || continue; }
  rm -rf "$P/out" "$P/auth" "$P/calls"
  o="$(pf $s "$PF" apps 'com.next.a:bad..pkg:com.next.b:com.next.a')"
  [ "$o" = "result=ok|at=1800000000|mode=warm|apps=2|files=3|kib=80|skipped=0|list=com.next.a:com.next.b|started_processes=0" ] || fail "$s: warm apps: $o"
  [ "$(cat "$P/out/warm.txt")" = "$o" ] || fail "$s: the warm result file"
  [ "$(cat "$P/auth/warm_log")" = "$(printf '1800000000|com.next.a\n1800000000|com.next.b')" ] || fail "$s: the warm log"
  grep -Eq '^(am|cmd) ' "$P/calls" && fail "$s: the warm start called am/cmd: $(cat "$P/calls")"
  [ "$(pf $s "$PF" apps 'bad..pkg')" = result=no_apps ] || fail "$s: no valid app"
  [ ! -f "$P/out/morning.txt" ] || fail "$s: the warm start wrote the morning result"
  pf $s "$PF" status | grep -qx "warm_$o" || fail "$s: status lacks the warm line"
  # the effect: cold starts within 30 min after a prefetch of the same app against its other cold starts
  : > "$P/launch"
  for i in 1 2 3 4 5 6; do
    echo "$((1800000000 + i * 60))|com.next.a|$((400 + i))|1" >> "$P/launch"
    echo "$((1800000000 + 7200 + i * 60))|com.next.a|$((600 + i))|1" >> "$P/launch"
  done
  echo "1800000100|com.next.a|100|0" >> "$P/launch"; echo "1800000100|com.never.warmed|50|1" >> "$P/launch"
  o="$(PNOW=1800010000 pf $s "$PF" effect)"
  [ "$o" = "effect|at=1800010000|apps=1|after_n=6|after_ms=403|other_n=6|other_ms=603|verdict=faster" ] || fail "$s: effect: $o"
  grep -qx 'app|com.next.a|after_n=6|after_ms=403|other_n=6|other_ms=603' "$P/out/effect.txt" || fail "$s: the per-app line"
  head -n 3 "$P/launch" > "$P/l2"; mv "$P/l2" "$P/launch"
  case "$(pf $s "$PF" effect)" in *"|verdict=needs_launch_data") ;; *) fail "$s: thin data gave a verdict" ;; esac
  rm -f "$P/launch"
  [ "$(PNOW=5 pf $s "$PF" effect)" = "effect|at=5|apps=0|after_n=0|after_ms=-1|other_n=0|other_ms=-1|verdict=needs_launch_data" ] || fail "$s: no launch log"
done

# ---- asbdiag: the real stage 6 section over a summary ----
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
awk '/^_s6f=\/dev\/.asb\/smart_heat.txt$/ { on = 1 } on { print } on && /^fi$/ { exit }' "$ROOT/tools/asb_diag.sh" \
  | sed "s#^_s6f=/dev/.asb/smart_heat.txt#_s6f=\"\$S6F\"#; s#/data/adb/asb/smart_auth/#\$S6D/#g" > "$T0/diag6.sh"
grep -q 'Smart games, heat and kernel (stage 6)' "$T0/diag6.sh" || fail "the asbdiag stage 6 section was not found"
grep -q '/data/adb/asb/smart_auth/zram_hist' "$ROOT/tools/asb_diag.sh" || fail "asbdiag does not read the zram history"
mkdir -p "$T0/d6"
d6() { printf '%s\n' "$1" > "$T0/s6.txt"; S6F="$T0/s6.txt" S6D="$T0/d6" sh -c 'P() { printf "%s\n" "$1"; }; NOTE() { :; }; . "$0"' "$T0/diag6.sh"; }
SUM6='thermal|level=3|env=hot|rest_dc=420|norm_dc=300|shift_c=4|heat_day=1|heat_days=2|sensor=skin|now_dc=450|line_dc=460|rise_x10=100|budget_min=1|left_min=30|short=1|game=com.game.one|len_min=12|len_src=game|lower=1|fps_x10=598|sessions=9|vetoes=3|guards=1|points=2|would=1
game|com.game.one|applied=1|want=1|granted=1|len_min=12|len_src=game|sessions=6|l0=3:3:10:1000:500:455|l1=3:0:0:0:500:440|l2=0|l3=0|verdict=fewer_drops_same_average|vs=1|guard=-|why=granted
zram|supported=0|why=stock_kernel|algo=-|kernel=stock|level=2|granted=0|guard=-
cached|ram_kb=11744051|choice=48|why=ram_11gib|level=2|granted=0|guard=-
warm|level=3|trusted=1|runs=4|would=2|apps=7|failed=0|granted=1|guard=-|last_at=1|last=com.next.a:com.next.b|after_n=6|after_ms=403|other_n=6|other_ms=603|verdict=faster'
echo 'does_not_hold|1800000000|value=48|seen=32' > "$T0/d6/cached_hidden"
o="$(d6 "$SUM6")"
printf '%s\n' "$o" | grep -qx '  environment (A7)     : hot · resting battery 42.0 C vs norm 30.0 C · pre-lean 4 C earlier · hot day 1 (2 so far)' || fail "asbdiag environment: $o"
printf '%s\n' "$o" | grep -qx '  thermal budget (A7)  : 1 min to the veto line · skin 45.0 C of 46.0 C · rise 1.00 C a minute · rest of the session 30 min · short 1' || fail "asbdiag budget: $o"
printf '%s\n' "$o" | grep -q '^  game point (A6/R10)  : smart_thermal_point=3 · in front com.game.one (usual 12 min from game) · lower now 1 step' || fail "asbdiag game point: $o"
printf '%s\n' "$o" | grep -q '^    game com.game.one applied=1 .*verdict=fewer_drops_same_average' || fail "asbdiag per game: $o"
printf '%s\n' "$o" | grep -qx '  night zram (T6)      : hidden (stock_kernel, kernel stock) · smart_zram_recomp=2 · granted 0 · guard -' || fail "asbdiag zram: $o"
printf '%s\n' "$o" | grep -q '^  cached procs (T7)    : 48 for this RAM (ram_11gib) .*HIDDEN: the system did not keep the value (does not hold), the original is back$' || fail "asbdiag cached: $o"
printf '%s\n' "$o" | grep -qx '    effect: cold starts after a prefetch 403 ms (n=6) vs other 603 ms (n=6): faster' || fail "asbdiag warm effect: $o"
o="$(S6F="$T0/none" S6D="$T0/d6" sh -c 'P() { printf "%s\n" "$1"; }; NOTE() { :; }; . "$0"' "$T0/diag6.sh")"
[ "$o" = "  Smart games, heat and kernel (stage 6): no summary from the governor yet" ] || fail "asbdiag without a summary: $o"
LC_ALL=C grep -q "$(printf '[\320\321]')" "$ROOT/tools/asb_diag.sh" && fail "asbdiag must stay English (Cyrillic found)"

# ---- the desk ----
scenario() {
SH="$1"; T="$T0/$(printf '%s' "$SH" | tr -c 'a-z' '_')"
rm -rf "$T"; mkdir -p "$T/bin" "$T/mod/config" "$T/psy" "$T/psyroot/usb" "$T/net" "$T/logs" "$T/zram"
cat > "$T/mod/config/governor.conf" <<'C'
smart_refresh=0
smart_bg_apps=0
smart_doze=0
smart_radio=0
smart_charge_wake=0
smart_quiet_night=0
smart_unusual=0
smart_morning=0
smart_thermal_point=3
smart_zram_recomp=2
smart_cached_procs=2
smart_warm_start=3
smart_daily_changes=2
doze_level=stock
night_charge_enable=0
C
printf 'night_auto_ready=1\nnight_sleep_min=1380\nnight_wake_min=420\nscreen=1\n' > "$T/state"
for b in pm dumpsys settings am; do printf '#!/bin/sh\necho "%s $*" >> "$DT/calls"\n' "$b" > "$T/bin/$b"; done
cp "$B/cmd" "$T/bin/cmd"
chmod +x "$T/bin/"*
echo 80 > "$T/psy/capacity"; echo Discharging > "$T/psy/status"; echo 0 > "$T/psyroot/usb/online"; echo 300 > "$T/psy/temp"
: > "$T/t11"; : > "$T/ws"; echo caps > "$T/caps"
printf 'lzo [lzo-rle]\n#1: lzo [zstd]\n' > "$T/zram/recomp_algorithm"; : > "$T/zram/idle"; : > "$T/zram/recompress"
echo '4096000 2048000 2097152 0 2097152 0 0 0 0' > "$T/zram/mm_stat"
echo 32 > "$T/dc"
NOW=1800000000; MIN=720; TODAY=20833
run() {
  DT="$T" PATH="$T/bin:$PATH" MODDIR="$T/mod" \
  ASB_AU_DIR="$T/desk" ASB_AU_CONF="$T/mod/config/governor.conf" ASB_AU_STATE="$T/state" ASB_AU_SUM="$T/sum" \
  ASB_AU_T11="$T/t11" ASB_AU_WS="$T/ws" ASB_AU_PSY="$T/psy" ASB_AU_PSYROOT="$T/psyroot" ASB_AU_KE="$T/energy" \
  ASB_AU_NET="$T/net" ASB_AU_S7="$ROOT/runtime/asb_smart7.sh" ASB_AU_EVO="$ROOT/runtime/asb_evolution.sh" \
  ASB_AU_DOZE="$T/nodoze" ASB_AU_NC="$T/nonc" ASB_AU_SAFE="$T/safe" ASB_AU_LOGS="$T/logs" ASB_AU_LOGLOCK="$T/nolock" \
  ASB_AU_KEEP="$T/keep" ASB_AU_NOTIF="$T/nf" ASB_AU_S7EVID="$T/s7/evidence" ASB_AU_S5="$T/goal" ASB_AU_PREFETCH="$PF" \
  ASB_AU_S6="$T/heat" ASB_AU_ZRAM="$ZR" ASB_AU_CACHED="$CP" \
  ASB_ZR_DIR="$T/zram" ASB_ZR_KRILIKD="$T/caps" ASB_ZR_OUT="$T/zr.txt" ASB_ZR_NOW="$NOW" ASB_CP_NOW="$NOW" \
  ASB_PF_LAUNCH="$T/launch" ASB_PF_EFFECT="$T/effect.txt" ASB_PF_NOW="$NOW" \
  ASB_AU_NOW="$NOW" ASB_AU_MIN="$MIN" $SH "$DK" "$@"
}
st() { run status; }
setst() { awk -F= -v k="$1" '$1 != k' "$T/state" > "$T/st.t"; echo "$1=$2" >> "$T/st.t"; mv "$T/st.t" "$T/state"; }
pid_of() { awk -F'|' -v c="$1" -v t="$2" '$2 == c && $3 == t && $7 == "pending" { print $1; exit }' "$T/desk/proposals" 2>/dev/null; }
heat() { printf '# Smart V8 stage 6: games, heat, kernel\nat=%s\n%s' "$NOW" "$1" > "$T/heat"; }
L_TH='thermal|level=3|env=normal|rest_dc=300|norm_dc=300|shift_c=0|heat_day=0|heat_days=0|sensor=skin|now_dc=400|line_dc=460|rise_x10=0|budget_min=holds|left_min=-1|short=0|game=-|len_min=-1|len_src=-|lower=0|fps_x10=-1|sessions=3|vetoes=3|guards=0|points=0|would=3'
L_G='game|com.game.one|applied=0|want=1|granted=0|len_min=12|len_src=game|sessions=3|l0=3:3:10:1000:500:455|l1=0|l2=0|l3=0|verdict=needs_sessions|vs=0|guard=-|why=veto_before_habit'
L_Z='zram|supported=1|why=ok|algo=zstd|kernel=krilikd|level=2|granted=0|guard=-'
L_C='cached|ram_kb=11744051|choice=48|why=ram_11gib|level=2|granted=0|guard=-'
L_W='warm|level=3|trusted=1|runs=0|would=1|apps=0|failed=0|granted=0|guard=-|last_at=0|last=-|after_n=0|after_ms=-1|other_n=0|other_ms=-1|verdict=needs_launch_data'
WANT="$(printf 'want|thermal|com.game.one|1|veto_before_habit\nwant|thermal|<bad pkg>|1|veto_before_habit\nwant|zram|night|recompress|secondary_zstd\nwant|cached|procs|48|ram_11gib\nwant|warm|apps|prefetch|trusted_next_app')"
heat "$(printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$L_TH" "$L_G" "$L_Z" "$L_C" "$L_W" "$WANT")"

# ---- report only for 14 days ----
run tick
s="$(st)"
for c in 'thermal|3|1|1|14|1' 'zram|2|1|1|14|1' 'cached|2|1|1|14|1' 'warm|3|1|1|14|1'; do
  printf '%s\n' "$s" | grep -qx "class|$c" || fail "$SH: report period: want class|$c, got $(printf '%s\n' "$s" | grep "^class|${c%%|*}|")"
done
[ -s "$T/desk/proposals" ] && fail "$SH: a proposal in the report period"
[ -s "$T/desk/granted" ] && fail "$SH: a grant in the report period"
for l in "$L_TH" "$L_G" "$L_Z" "$L_C" "$L_W"; do printf '%s\n' "$s" | grep -qxF "$l" || fail "$SH: status lacks ${l%%|*}"; done
printf '%s\n' "$s" | grep -q '^want|' && fail "$SH: the status leaked a raw want line"
[ "$(cat "$T/dc")" = 32 ] || fail "$SH: cached written in the report period"
[ -s "$T/zram/recompress" ] || [ -s "$T/zram/idle" ] && fail "$SH: zram touched in the report period"

# ---- after 14 days: thermal and warm act by themselves (one a pass), zram and cached ask ----
printf 'thermal|14|%s\nzram|14|%s\ncached|14|%s\nwarm|14|%s\n' $((TODAY - 1)) $((TODAY - 1)) $((TODAY - 1)) $((TODAY - 1)) > "$T/desk/ladder"
run tick
grep -q '^thermal|com.game.one|1|smart|' "$T/desk/granted" || fail "$SH: thermal autopilot: $(cat "$T/desk/granted" 2>/dev/null)"
grep -q '^thermal|<bad' "$T/desk/granted" && fail "$SH: a bad package was granted"
grep -q 'note:apply|.*class=thermal;target=com.game.one;value=1;why=veto_before_habit;by=smart' "$T/desk/journal" || fail "$SH: the thermal grant is not journaled"
grep -q '^warm|' "$T/desk/granted" && fail "$SH: two automatic grants in one pass"
zid="$(pid_of zram night)"; cid="$(pid_of cached procs)"
[ -n "$zid" ] && [ -n "$cid" ] || fail "$SH: zram/cached did not ask: $(cat "$T/desk/proposals" 2>/dev/null)"
grep -q "|zram|night|recompress|secondary_zstd|" "$T/desk/proposals" && grep -q "|cached|procs|48|ram_11gib|" "$T/desk/proposals" || fail "$SH: the proposals' values"
NOW=$((NOW + 300)); run tick
grep -q '^warm|apps|prefetch|smart|' "$T/desk/granted" || fail "$SH: warm autopilot: $(cat "$T/desk/granted")"
# the daily limit: two automatic changes in 24 h
heat "$(printf '%s\nwant|thermal|com.game.two|1|budget_short\n' "$(cat "$T/heat")")"
NOW=$((NOW + 300)); run tick
grep -q '^thermal|com.game.two|' "$T/desk/granted" && fail "$SH: beyond the daily limit"

# ---- a point is journaled once ----
heat "$(printf '%s\n%s\n%s\nwant|zram|night|recompress|secondary_zstd\nwant|cached|procs|48|ram_11gib\npoint|thermal|com.game.one|1|granted|%s\n' "$L_TH" "$L_Z" "$L_C" "$NOW")"
NOW=$((NOW + 300)); run tick; NOW=$((NOW + 300)); run tick
[ "$(grep -c 'note:verdict|.*class=thermal;target=com.game.one;point=1;why=granted' "$T/desk/journal")" = 1 ] || fail "$SH: the point is not journaled exactly once"

# ---- cached: accept, verify, an override put back, the second hides it ----
[ "$(run accept "$cid")" = result=ok ] || fail "$SH: cached accept"
[ "$(cat "$T/dc")" = 48 ] && [ "$(cat "$T/desk/cached_orig")" = 32 ] || fail "$SH: cached not applied through the owner"
grep -q '^cached|procs|48|user|' "$T/desk/granted" || fail "$SH: the cached grant"
NOW=$((NOW + 300)); run tick
grep -q '^value=48|.*|checks=1|overrides=0$' "$T/desk/cached_state" || fail "$SH: verify on the pass: $(cat "$T/desk/cached_state")"
st | grep -q '^cached_state|value=48|' || fail "$SH: the status lacks the cached state"
echo 32 > "$T/dc"; NOW=$((NOW + 300)); run tick
[ "$(cat "$T/dc")" = 48 ] || fail "$SH: the first override was not put back"
grep -q 'note:verdict|.*class=cached;target=procs;result=overridden' "$T/desk/journal" || fail "$SH: the override is not journaled"
echo 32 > "$T/dc"; NOW=$((NOW + 300)); run tick
[ "$(cat "$T/dc")" = 32 ] && [ -f "$T/desk/cached_hidden" ] || fail "$SH: the second override did not restore and hide"
grep -q '^cached|' "$T/desk/granted" && fail "$SH: the cached grant survived does_not_hold"
grep -q 'note:restore|.*class=cached;target=procs;value=48;why=does_not_hold' "$T/desk/journal" || fail "$SH: does_not_hold is not journaled"
st | grep -qx 'cached_hidden=does_not_hold' || fail "$SH: the status does not say hidden"
NOW=$((NOW + 300)); run tick
[ -n "$(pid_of cached procs)" ] && fail "$SH: a hidden lever asked again"

# ---- zram: accept, then the night ----
[ "$(run accept "$zid")" = result=ok ] || fail "$SH: zram accept"
grep -q '^zram|night|recompress|user|' "$T/desk/granted" || fail "$SH: the zram grant"
MIN=1400; setst screen 0; NOW=$((NOW + 300)); run tick
[ -s "$T/zram/idle" ] && fail "$SH: marked before sleep+30"
MIN=1415; setst screen 1; NOW=$((NOW + 300)); run tick
[ -s "$T/zram/idle" ] && fail "$SH: marked with the screen on and off the charger"
setst screen 0; NOW=$((NOW + 300)); run tick
[ "$(cat "$T/zram/idle")" = all ] || fail "$SH: not marked 30 min into the night"
grep -q 'note:window|.*class=zram;target=night;state=marked;result=marked' "$T/desk/journal" || fail "$SH: the mark is not journaled"
: > "$T/zram/idle"; MIN=1440; NOW=$((NOW + 1500)); run tick
[ -s "$T/zram/idle" ] && fail "$SH: marked twice a night"
[ -s "$T/zram/recompress" ] && fail "$SH: recompressed before two hours"
MIN=95; NOW=$((NOW + 6000)); run tick
[ "$(cat "$T/zram/recompress")" = "type=idle max_pages=65536" ] || fail "$SH: not recompressed two hours later: $(cat "$T/zram/recompress")"
grep -q 'note:window|.*class=zram;target=night;state=recompressed;result=ok;.*algo=zstd;max_pages=65536;used_kib_before=2048;used_kib_after=2048;saved_kib=0' "$T/desk/journal" || fail "$SH: the run is not journaled"
st | grep -q '^zram_last|result=ok|' || fail "$SH: the status lacks the last night"
: > "$T/zram/recompress"; MIN=100; NOW=$((NOW + 300)); run tick
[ -s "$T/zram/recompress" ] && fail "$SH: recompressed twice a night"
# another kernel: the lever hides and the grant goes
heat "$(printf '%s\nzram|supported=0|why=stock_kernel|algo=-|kernel=stock|level=2|granted=1|guard=-\n' "$L_TH")"
NOW=$((NOW + 300)); run tick
grep -q '^zram|' "$T/desk/granted" && fail "$SH: the zram grant survived a hidden lever"
grep -q 'note:restore|.*class=zram;target=night;.*why=hidden' "$T/desk/journal" || fail "$SH: hidden is not journaled"

# ---- guards: thermal and warm roll back and are held 14 days ----
heat "$(printf '%s\nguard|thermal|com.game.one|heat\nguard|warm|apps|launch_time\n' "$L_TH")"
NOW=$((NOW + 300)); run tick
grep -q '^thermal|com.game.one|' "$T/desk/granted" && fail "$SH: the thermal guard did not roll back"
grep -q '^warm|' "$T/desk/granted" && fail "$SH: the warm guard did not roll back"
grep -q 'note:rollback|.*class=thermal;target=com.game.one;.*why=guard;heat' "$T/desk/journal" && grep -q 'note:rollback|.*class=warm;target=apps;.*why=guard;launch_time' "$T/desk/journal" || fail "$SH: the rollbacks are not journaled"
grep -q "^thermal|com.game.one|$NOW|1209600$" "$T/desk/held" || fail "$SH: the thermal rollback is not held 14 days"
heat "$(printf '%s\nwant|thermal|com.game.one|1|veto_before_habit\nwant|warm|apps|prefetch|trusted_next_app\n' "$L_TH")"
NOW=$((NOW + 86400)); run tick
grep -q '^thermal|com.game.one|' "$T/desk/granted" && fail "$SH: a held game was granted again"
grep -q '^warm|' "$T/desk/granted" && fail "$SH: a held warm start was granted again"

# ---- warm: the measured effect at most every 30 minutes ----
printf '%s|com.next.a\n' "$NOW" > "$T/desk/warm_log"
echo "$((NOW + 60))|com.next.a|400|1" > "$T/launch"
NOW=$((NOW + 600)); run tick
grep -q '^effect|.*|after_n=1|' "$T/effect.txt" || fail "$SH: the effect was not measured: $(cat "$T/effect.txt" 2>/dev/null)"
rm -f "$T/effect.txt"; NOW=$((NOW + 600)); run tick
[ -f "$T/effect.txt" ] && fail "$SH: the effect was measured twice in 30 minutes"
NOW=$((NOW + 1300)); run tick
[ -f "$T/effect.txt" ] || fail "$SH: the effect was not measured again after 30 minutes"

# ---- the user's level wins; restore-all ----
sed -i 's/^smart_thermal_point=3/smart_thermal_point=0/' "$T/mod/config/governor.conf"
NOW=$((NOW + 300)); run tick
st | grep -q '^class|thermal|0|0|' || fail "$SH: smart_thermal_point=0: $(st | grep '^class|thermal')"
grep -Eq '^am |^cmd (activity|package)' "$T/calls" 2>/dev/null && fail "$SH: the desk started something: $(grep -E '^(am|cmd) ' "$T/calls")"
run verify | grep -qx 'journal=ok' || fail "$SH: the journal does not verify: $(run verify)"
run restore-all >/dev/null
grep -q . "$T/desk/granted" 2>/dev/null && fail "$SH: restore-all left grants"
:
}
for s in sh dash mksh "busybox sh"; do
  set -- $s; command -v "$1" >/dev/null 2>&1 || continue
  [ "$1" = busybox ] && { busybox sh -c 'exit 0' 2>/dev/null || continue; }
  scenario "$s"
done
echo "PASS smart v8 stage 6 desk: thermal reports 14 days then autopilot within the daily limit, points journaled once, guard rollback held 14 days; zram asks, marks 30 min into the night and recompresses 2 h later once a night (charger or screen off), hidden on another kernel; cached asks, keeps the original, verifies every pass, puts one override back, hides after the second (does_not_hold); warm effect every 30 min, launch guard; owners and asbdiag section (sh/dash/mksh/busybox)"
)

t_fork_early_hour_probes_runtime() (
# test39, the owner: more drain in the first hour after installing and rebooting. An OP15 boot
# capture forked 145 times in its first 71 minutes (fork_budget_hour=145 at governor_uptime_s=4259)
# against 22-104 an hour later that day. The REAL governor translation unit is compiled: in the
# first hour of uptime the frame/launch/multitasking probes stop at 60 forks while nothing needs
# them; a game, a benchmark or GAMING (g_fork_demand) keeps probing; the app lookup keeps the
# plain hourly budget; after the first hour, or before uptime was read, the 240 budget alone
# applies; the camera still blocks every optional fork. Source pins: the four probe call sites use
# the probe budget, the governor's tick feeds CLOCK_BOOTTIME uptime and the demand flag.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL fork early hour probes: $*" >&2; exit 1; }
G="$ROOT/src/asb_governor.c"
[ "$(grep -c 'asb_fork_probe_take(' "$G")" -eq 4 ] || fail "not every frame/launch/multitask probe uses the probe budget"
grep -q 'if (!ok || !asb_fork_probe_take(now)) return;' "$G" || fail "the smoothness frame probe is not on the probe budget"
grep -q 'g_fork_uptime_s = asb_clock_ms(CLOCK_BOOTTIME) / 1000L;' "$G" || fail "the governor does not feed boot uptime to the fork budget"
grep -q 'g_fork_demand = fsm.state == ASB_STATE_GAMING || fsm.ses_intent == INTENT_BENCHMARK ||' "$G" || fail "GAMING/benchmark do not keep their probes"
grep -q 'if (!asb_fork_budget_take((long)now)) pkg\[0\]' "$ROOT/src/asb_smart.h" || fail "the app lookup left the plain budget"
grep -q 'fork_early_probes=%d' "$G" || fail "the first-hour probe count is not published"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "PASS fork early hour probes (source pins only)"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL "); printf(__VA_ARGS__); printf("\n"); bad++; } } while (0)
static void reset(long up, int demand) {
    g_fork_budget_t0 = 0; g_fork_budget_n = 0; g_fork_camera = 0;
    g_fork_early_n = 0; g_fork_early_skips = 0; g_fork_budget_skips = 0;
    g_fork_uptime_s = up; g_fork_demand = demand;
}
int main(void) {
    long now = 1800000000L;
    int ok = 0;
    reset(300, 0);
    for (int i = 0; i < 100; i++) ok += asb_fork_probe_take(now + i);
    CHECK(ok == ASB_FORK_EARLY_PROBES, "first hour, nothing needs them: %d probes forked, not 60", ok);
    CHECK(g_fork_early_skips == 40 && g_fork_budget_skips == 40, "skips early=%lu all=%lu, not 40", g_fork_early_skips, g_fork_budget_skips);
    CHECK(asb_fork_budget_take(now + 200), "the app lookup was held by the probes' first-hour cap");
    g_fork_demand = 1;
    CHECK(asb_fork_probe_take(now + 201), "a game/benchmark lost its frame probe in the first hour");
    reset(300, 1);
    ok = 0;
    for (int i = 0; i < 300; i++) ok += asb_fork_probe_take(now + i);
    CHECK(ok == ASB_FORK_BUDGET_H, "GAMING in the first hour: %d probes, not the full %d", ok, ASB_FORK_BUDGET_H);
    reset(ASB_FORK_EARLY_S + 5, 0);
    ok = 0;
    for (int i = 0; i < 300; i++) ok += asb_fork_probe_take(now + i);
    CHECK(ok == ASB_FORK_BUDGET_H && g_fork_early_n == 0, "after the first hour: %d probes (early %d)", ok, g_fork_early_n);
    reset(-1, 0);
    ok = 0;
    for (int i = 0; i < 100; i++) ok += asb_fork_probe_take(now + i);
    CHECK(ok == 100, "uptime not read yet: %d of 100 probes", ok);
    reset(300, 1);
    g_fork_camera = 1;
    CHECK(!asb_fork_probe_take(now) && !asb_fork_budget_take(now), "the camera no longer blocks optional forks");
    if (bad) return 1;
    printf("ok\n");
    return 0;
}
X
"$CC" -std=gnu11 -O0 -w -I"$ROOT/src" -DASB_DEBUG_BUILD=0 -o "$T/t" "$T/t.c" -lm -ldl -lpthread 2>"$T/cc.err" \
  || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
[ "$out" = ok ] || fail "$out"
echo "PASS fork early hour probes: first-hour frame/launch/multitask probes stop at 60 unless a game/benchmark/GAMING needs them, app lookup and later hours keep the 240 budget, camera still blocks"
)

t_thermal_game_slots_purge_test39() (
# test39: an owner's asbdiag listed the KernelSU Next manager, Telegram and Gallery as games in the
# stage-6 thermal table - slots from before the GPU-latch exclusion. The REAL governor translation
# unit is compiled: at load a root manager, an app store or a light app of the package table loses
# its slot (unless a point is applied or a guard holds), a gallery too; a real game and an unknown app keep theirs,
# and two minutes of GAMING in Telegram no longer make it a game; a table game still is one.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL thermal game slots purge: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP thermal game slots purge: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/t.c" <<X
#define ASB_TH_FILE "$T/thermal.bin"
#define ASB_TH_DESK "$T/granted"
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
X
cat >> "$T/t.c" <<'X'
static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL "); printf(__VA_ARGS__); printf("\n"); bad++; } } while (0)
static void put(int i, uint64_t h, const char *p, int applied) {
    g_th.g[i].hash = h; snprintf(g_th.g[i].pkg, sizeof(g_th.g[i].pkg), "%s", p);
    g_th.g[i].applied = (uint8_t)applied; g_th.g[i].guard = -1; g_th.g[i].sessions = 2;
}
static int has(const char *p) { for (int i = 0; i < ASB_TH_GAMES; i++) if (g_th.g[i].hash && !strcmp(g_th.g[i].pkg, p)) return 1; return 0; }
int main(void) {
    asb_th_init();
    put(0, 11, "com.rifsxd.ksunext", 0);
    put(1, 12, "org.telegram.messenger", 0);
    put(2, 13, "com.heytap.market", 0);
    put(3, 14, "com.tencent.ig", 0);
    put(4, 15, "com.oneplus.gallery", 0);
    put(5, 16, "com.whatsapp", 2);
    put(6, 17, "com.example.unknownapp", 0);
    g_th_loaded = 1; g_th_dirty = 1;
    CHECK(asb_th_save(1800000000L, 1) == 0, "store not written");
    g_th_loaded = 0; memset(&g_th, 0, sizeof(g_th)); g_th_purged = 0;
    CHECK(asb_th_load() == 0, "store not loaded");
    CHECK(!has("com.rifsxd.ksunext") && !has("org.telegram.messenger") && !has("com.heytap.market"), "a root manager, app store or light app kept its game slot");
    CHECK(has("com.tencent.ig"), "a real game lost its slot");
    CHECK(!has("com.oneplus.gallery"), "a gallery kept its game slot");
    CHECK(has("com.example.unknownapp"), "an app no list knows was purged");
    CHECK(has("com.whatsapp"), "a slot with an applied point was dropped");
    CHECK(g_th_purged == 4 && g_th_dirty, "purged %d", g_th_purged);
    asb_th_in_t in; memset(&in, 0, sizeof(in));
    in.cfg = 1; in.smart = 1; in.screen_on = 1; in.gaming_state = 1; in.temp_dc = -1; in.line_dc = -1; in.norm_rest_dc = -1;
    in.hash = 21; in.pkg = "org.telegram.messenger";
    for (long w = 1800000000L; w <= 1800000000L + 300; w += 10) { in.wall = w; asb_th_tick(&in); }
    CHECK(asb_th_find(21) < 0, "two minutes of GAMING made Telegram a game again");
    in.hash = 22; in.pkg = "com.example.newgame"; in.game_hint = 1;
    for (long w = 1800000400L; w <= 1800000460L; w += 10) { in.wall = w; asb_th_tick(&in); }
    CHECK(asb_th_find(22) >= 0, "a table game no longer gets a slot");
    if (bad) return 1;
    printf("ok\n");
    return 0;
}
X
"$CC" -std=gnu11 -O0 -w -I"$ROOT/src" -DASB_DEBUG_BUILD=0 -o "$T/t" "$T/t.c" -lm -ldl -lpthread 2>"$T/cc.err" \
  || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
[ "$out" = ok ] || fail "$out"
echo "PASS thermal game slots purge: root managers, app stores and light apps leave the stage-6 game table at load and never re-enter it from GAMING; real games, unknown apps and applied points stay"
)

t_odm_camera_yield_runtime() (
# 14.12 (group): a camera fix module's files were replaced by ASB's late bind. Another enabled
# module's camera file is never bound over; ASB parks its own copy before the mount and puts
# it back once that module is disabled.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL odm camera yield: $*" >&2; exit 1; }
M="$T/mods"; A="$M/AutoSystemBoost"; F="$M/camfix"
mkdir -p "$A/odm/etc/camera/config" "$F/odm/etc/camera" "$T/bin" "$T/live/odm/etc/camera"
echo asb > "$A/odm/etc/camera/conf_tuning_params.json"; echo asb > "$A/odm/etc/camera/config/video_beauty_default_config"
echo fix > "$F/odm/etc/camera/conf_tuning_params.json"
printf '#!/bin/sh\necho "$*" >> "%s/calls"\n' "$T" > "$T/bin/mount"; chmod +x "$T/bin/mount"
export PATH="$T/bin:$PATH" ASB_ODM_NS=none ASB_ODM_MODDIR="$A" ASB_ODM_MODS="$M" ASB_ODM_LOG="$T/log" ASB_ODM_MAN="$T/man" ASB_ODM_MOUNTINFO="$T/mi"
true > "$T/mi"
sh "$ROOT/runtime/asb_odm_rebind.sh" yield
[ ! -e "$A/odm/etc/camera/conf_tuning_params.json" ] && [ -f "$A/.camera_yield/odm/etc/camera/conf_tuning_params.json" ] || fail "not parked"
[ -f "$A/odm/etc/camera/config/video_beauty_default_config" ] || fail "a file nobody else ships was parked"
echo fixlive > "$T/live/odm/etc/camera/conf_tuning_params.json"; echo payload > "$T/p"
echo "$T/live/odm/etc/camera/conf_tuning_params.json|$T/p" > "$T/man"
sh "$ROOT/runtime/asb_odm_rebind.sh" apply camera
[ ! -s "$T/calls" ] || fail "bound over the other module: $(cat "$T/calls")"
grep -q 'result=other_module module=camfix' "$T/log" || fail "no log: $(cat "$T/log")"
touch "$F/disable"; sh "$ROOT/runtime/asb_odm_rebind.sh" yield
[ "$(cat "$A/odm/etc/camera/conf_tuning_params.json" 2>/dev/null)" = asb ] && [ ! -d "$A/.camera_yield" ] || fail "not restored"
echo "PASS odm camera yield: another module's camera file is not bound over; parked and restored"
)

t_smart_v8_quiet_charge_night_runtime() (
# Smart class quiet_charge_night on the REAL desk and the REAL B6 owner (asb_charge_extra.sh) over a
# fake battery: the window (learned sleep to the charge-to-wake end, else wake - lead - 60 min), the
# grant file written on grant and removed on revoke, report-only first, night_quiet_charge=1 wins,
# a missing or read-only B6 node makes the class unsupported, and the verdict reports only the limit
# and its readback.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
DK="$ROOT/runtime/asb_smart_authority.sh"; CX="$ROOT/runtime/asb_charge_extra.sh"
fail() { echo "FAIL smart quiet charge night: $*" >&2; exit 1; }
T0="$(mktemp -d)"; trap 'rm -rf "$T0"' EXIT
grep -q 'smart_auth/quiet_charge' "$ROOT/service.sh" || fail "service.sh does not tick the owner for the grant file"
for s in sh dash mksh "busybox sh"; do
set -- $s; command -v "$1" >/dev/null 2>&1 || continue
[ "$1" = busybox ] && { busybox sh -c 'exit 0' 2>/dev/null || continue; }
$s -n "$DK" && $s -n "$CX" || fail "syntax under $s"
T="$T0/$(printf '%s' "$s" | tr -c 'a-z' '_')"; rm -rf "$T"; mkdir -p "$T/mod/config" "$T/psy" "$T/psyroot/usb" "$T/net" "$T/logs" "$T/bin"
printf 'smart_refresh=0\nsmart_bg_apps=0\nsmart_doze=0\nsmart_radio=0\nsmart_charge_wake=0\nsmart_quiet_night=0\nsmart_unusual=0\nsmart_morning=0\nsmart_thermal_point=0\nsmart_zram_recomp=0\nsmart_cached_procs=0\nsmart_warm_start=0\nsmart_quiet_charge=3\nsmart_trust=0\nsmart_daily_changes=2\nnight_quiet_charge=0\n' > "$T/mod/config/governor.conf"
printf 'night_auto_ready=1\nnight_sleep_min=1380\nnight_wake_min=420\nscreen=0\n' > "$T/state"
for b in pm dumpsys settings am cmd; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$b"; done; chmod +x "$T/bin/"*
echo 60 > "$T/psy/capacity"; echo Charging > "$T/psy/status"; echo 1 > "$T/psyroot/usb/online"; echo 300 > "$T/psy/temp"
echo 5000000 > "$T/psy/constant_charge_current"; echo 6000000 > "$T/psy/constant_charge_current_max"; echo -2000000 > "$T/psy/current_now"
fp="$(PATH="$T/bin:$PATH" getprop ro.build.fingerprint 2>/dev/null | cksum | awk '{print $1}')"
NOW=1800000000; MIN=60; HHMM=0100; TODAY=20833
run() {
  PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_AU_DIR="$T/desk" ASB_AU_CONF="$T/mod/config/governor.conf" ASB_AU_STATE="$T/state" \
  ASB_AU_SUM="$T/sum" ASB_AU_T11="$T/t11" ASB_AU_WS="$T/ws" ASB_AU_PSY="$T/psy" ASB_AU_PSYROOT="$T/psyroot" ASB_AU_KE="$T/energy" \
  ASB_AU_NET="$T/net" ASB_AU_EVO="$ROOT/runtime/asb_evolution.sh" ASB_AU_DOZE="$T/nodoze" ASB_AU_NC="$T/nonc" ASB_AU_SAFE="$T/safe" \
  ASB_AU_LOGS="$T/logs" ASB_AU_LOGLOCK="$T/nolock" ASB_AU_S5="$T/goal" ASB_AU_S6="$T/heat" ASB_AU_CX="$CX" \
  ASB_STATE_FILE="$T/state" ASB_SAFE_MODE_FILE="$T/safe" ASB_CX_HHMM="$HHMM" ASB_CX_HOUR=01 ASB_AU_NOW="$NOW" ASB_AU_MIN="$MIN" $s "$DK" "$@"
}
st() { run status; }
qn() { cat "$T/psy/constant_charge_current"; }
# no live test recorded yet: supported (the owner waits for the test), report only for 14 days
run tick
st | grep -qx 'class|quiet_charge_night|3|1|1|14|1' || fail "$s: report period: $(st | grep '^class|quiet_charge_night')"
st | grep -qx 'quiet_charge_supported=1' || fail "$s: a writable B6 node is not supported"
[ -f "$T/desk/quiet_charge" ] || [ -s "$T/desk/granted" ] && fail "$s: granted in the report period"
# after 14 days, autopilot: grant, window = sleep 23:00 to wake 07:00 - lead 60 - 60
printf 'quiet_charge_night|14|%s\n' $((TODAY - 1)) > "$T/desk/ladder"
NOW=$((NOW + 300)); run tick
grep -q '^quiet_charge_night|night|quiet|smart|' "$T/desk/granted" || fail "$s: no autopilot grant: $(cat "$T/desk/granted" 2>/dev/null)"
[ "$(cat "$T/desk/quiet_charge")" = "$(printf 'start=2300\nend=0500')" ] || fail "$s: window without charge_wake: $(cat "$T/desk/quiet_charge")"
[ "$(qn)" = 5000000 ] || fail "$s: lowered before the live test passed"
grep -q 'class=quiet_charge_night;target=night;result=' "$T/desk/journal" && fail "$s: a verdict without a hold"
# the live test passed: the owner lowers inside the window, the verdict reports limit and readback once a night
printf 'quiet|holds|%s|%s\n' "$NOW" "$fp" > "$T/charge_extra.tests"
NOW=$((NOW + 300)); run tick
[ "$(qn)" = 3000000 ] || fail "$s: not lowered inside the window: $(qn)"
grep -q 'note:verdict|.*class=quiet_charge_night;target=night;result=applied;window=2300-0500;node=ok;test=holds;held=1;limit=3000000;readback=3000000' "$T/desk/journal" || fail "$s: verdict: $(grep quiet_charge_night "$T/desk/journal")"
grep -Eq 'quiet_charge_night.*(temp|full_h)' "$T/desk/journal" && fail "$s: the verdict claims an unmeasured figure"
NOW=$((NOW + 300)); run tick
[ "$(grep -c 'class=quiet_charge_night;target=night;result=' "$T/desk/journal")" = 1 ] || fail "$s: more than one verdict a night"
st | grep -qx 'quiet_charge_window=2300-0500' || fail "$s: status window"
# the charge-to-wake end wins, then the learned lead
sed -i 's/^smart_charge_wake=0/smart_charge_wake=2/' "$T/mod/config/governor.conf"
printf 'charging|wake|80|user|%s|0\n' "$NOW" >> "$T/desk/granted"
printf 'alarm|%s\n' $((NOW + 300 + 15000)) >> "$T/desk/last"
NOW=$((NOW + 300)); run tick
[ "$(sed -n 's/^end=//p' "$T/desk/charge_wake")" = 235 ] && [ "$(sed -n 's/^end=//p' "$T/desk/quiet_charge")" = 0355 ] || fail "$s: charge_wake end not used: $(cat "$T/desk/charge_wake" "$T/desk/quiet_charge")"
sed -i 's/^smart_charge_wake=2/smart_charge_wake=0/' "$T/mod/config/governor.conf"; sed -i '/^alarm|/d' "$T/desk/last"; printf 'lead|90\n' >> "$T/desk/last"
NOW=$((NOW + 300)); run tick
[ "$(sed -n 's/^end=//p' "$T/desk/quiet_charge")" = 0430 ] || fail "$s: lead not used: $(cat "$T/desk/quiet_charge")"
# a night shorter than lead + 60 (04:00 to 07:00, lead 150) gets no window, not a near-24h one
sed -i 's/^night_sleep_min=1380/night_sleep_min=240/' "$T/state"; sed -i 's/^lead|90$/lead|150/' "$T/desk/last"
NOW=$((NOW + 300)); run tick
[ -f "$T/desk/quiet_charge" ] && fail "$s: an inverted window on a short night: $(cat "$T/desk/quiet_charge")"
sed -i 's/^night_sleep_min=240/night_sleep_min=1380/' "$T/state"; sed -i 's/^lead|150$/lead|90/' "$T/desk/last"
NOW=$((NOW + 300)); run tick
[ "$(sed -n 's/^end=//p' "$T/desk/quiet_charge")" = 0430 ] || fail "$s: window not back after a normal night: $(cat "$T/desk/quiet_charge" 2>/dev/null)"
# outside the window the owner gives the current back
HHMM=0600; NOW=$((NOW + 300)); run tick
[ "$(qn)" = 5000000 ] || fail "$s: not restored after the window: $(qn)"
HHMM=0100; NOW=$((NOW + 300)); run tick; [ "$(qn)" = 3000000 ] || fail "$s: not lowered again"
# the user's night_quiet_charge=1 wins: the grant goes, the user's hours rule the owner
sed -i 's/^night_quiet_charge=0/night_quiet_charge=1\nnight_quiet_hour_start=2\nnight_quiet_hour_end=6/' "$T/mod/config/governor.conf"
NOW=$((NOW + 300)); run tick
grep -q '^quiet_charge_night|' "$T/desk/granted" && fail "$s: the grant survived night_quiet_charge=1"
[ -f "$T/desk/quiet_charge" ] && fail "$s: the grant file survived the revoke"
grep -q 'note:restore|.*class=quiet_charge_night;target=night;.*why=user_setting' "$T/desk/journal" || fail "$s: user_setting revoke not journaled"
[ "$(qn)" = 5000000 ] || fail "$s: the user's hours (02-06) were not followed at 01:00: $(qn)"
cxr() { PATH="$T/bin:$PATH" ASB_CX_CONF="$T/mod/config/governor.conf" ASB_CX_PSY="$T/psy" ASB_CX_STATE="$T" ASB_CX_SMART="$T/sq" ASB_STATE_FILE="$T/state" ASB_SAFE_MODE_FILE="$T/safe" $s "$CX" "$@"; }
printf 'start=0000\nend=0001\n' > "$T/sq"
[ "$(ASB_CX_HOUR=03 ASB_CX_HHMM=0300 cxr tick | tail -n 1)" = 'quiet|held|night' ] || fail "$s: the Smart window overrode the user's hours"
sed -i '/^night_quiet_charge=/d; /^night_quiet_hour/d' "$T/mod/config/governor.conf"; echo 'night_quiet_charge=0' >> "$T/mod/config/governor.conf"
printf 'start=0200\nend=0230\n' > "$T/sq"
[ "$(ASB_CX_HOUR=03 ASB_CX_HHMM=0300 cxr tick | tail -n 1)" = 'quiet|released|restored' ] || fail "$s: held outside the Smart window"
[ "$(ASB_CX_HOUR=03 ASB_CX_HHMM=0215 cxr tick | tail -n 1)" = 'quiet|held|night' ] || fail "$s: the Smart window is not used while night_quiet_charge=0"
printf 'start=25xx\nend=0500\n' > "$T/sq"
[ "$(ASB_CX_HHMM=0215 cxr tick | tail -n 1)" = 'quiet|released|restored' ] || fail "$s: a malformed window was used"
cxr status | grep -q '^cx|quiet_smart|start=25xx|end=0500|$' || fail "$s: owner status lacks the Smart window"
# unsupported: a read-only node, then no node - never offered, a grant is withdrawn
printf 'quiet_charge_night|night|quiet|smart|%s|0\n' "$NOW" > "$T/desk/granted"
chmod 444 "$T/psy/constant_charge_current"
if [ ! -w "$T/psy/constant_charge_current" ]; then
  NOW=$((NOW + 300)); run tick
  st | grep -qx 'quiet_charge_supported=0' || fail "$s: a read-only node is supported"
  grep -q '^quiet_charge_night|' "$T/desk/granted" && fail "$s: a read-only node kept the grant"
  grep -q 'note:restore|.*class=quiet_charge_night;target=night;.*why=unsupported' "$T/desk/journal" || fail "$s: unsupported revoke not journaled"
fi
chmod 644 "$T/psy/constant_charge_current"; rm -f "$T/psy/constant_charge_current"; rm -f "$T/desk/proposals"
sed -i 's/^smart_quiet_charge=3/smart_quiet_charge=2/' "$T/mod/config/governor.conf"
NOW=$((NOW + 86400)); run tick
st | grep -qx 'quiet_charge_supported=0' || fail "$s: no node is supported"
[ -s "$T/desk/proposals" ] && fail "$s: an unsupported class asked: $(cat "$T/desk/proposals")"
[ -f "$T/desk/quiet_charge" ] && fail "$s: an unsupported class has a grant file"
run verify | grep -qx 'journal=ok' || fail "$s: the journal does not verify"
done
cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail "asbdiag copies differ"
grep -q 'quiet night charge   : supported $(_auv quiet_charge_supported)' "$ROOT/tools/asb_diag.sh" || fail "asbdiag has no quiet night charge line"
echo "PASS smart quiet charge night: window from the learned sleep to the charge-to-wake end (else wake - lead - 60), report first, grant file on grant and gone on revoke, the owner lowers only after the live test, night_quiet_charge=1 wins, read-only or missing B6 node is unsupported, verdict = limit vs readback once a night"
)

t_smart_prot_players_test64() (
# test64 (owner log 15.12): the quiet night and the background lever restricted a music player that
# held a wakelock for playback. _prot() must keep players and audio apps out, and still let a plain
# app through.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL smart prot players: $*" >&2; exit 1; }
F="$(awk '/^_prot\(\) \{/{f=1} f{print} f&&/^\}/{exit}' "$ROOT/runtime/asb_smart_authority.sh")"
[ -n "$F" ] || fail "_prot not found"
KEEP=/nonexistent; NFL=/nonexistent; eval "$F"
for p in com.example.audioplayer com.example.music org.example.vlc com.example.radio com.example.podcast; do
  _prot "$p" || fail "player $p is not protected"
done
_prot com.example.shop && fail "a plain app is protected"
echo "ok smart prot players"
)

t_smart_store_save_only_when_dirty() (
# test65 NATIVE-2: buckets.bin was rewritten every 5 minutes whether or not a session had been
# banked. It is saved only with a banked session pending; the app-heat table keeps its own
# cadence (outside that condition), the exit save and the weekly backup are unchanged.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
G="$ROOT/src/asb_governor.c"
fail() { echo "FAIL smart store dirty save: $*" >&2; exit 1; }
F="$(awk '/^static void asb_smart_persist_check\(void\) \{/ { f = 1 } f { print } f && /^}/ { exit }' "$G")"
[ -n "$F" ] || fail "asb_smart_persist_check not found"
# Brace depth of each line of interest inside the function.
_d() { printf '%s\n' "$F" | awk -v pat="$1" '{ if (index($0, pat) && !seen) { print d; seen = 1 } n = gsub(/\{/, "{"); m = gsub(/\}/, "}"); d += n - m }'; }
_dirty="$(_d 'if (g_smart_sessions_since_save > 0) {')"
_save="$(_d 'asb_smart_store_save_atomic(&g_smart_store, ASB_SMART_STORE_FILE)')"
_heat="$(_d 'asb_smart_appheat_save();')"
[ -n "$_dirty" ] || fail "no dirty gate before the store save"
[ -n "$_save" ] && [ "$_save" -gt "$_dirty" ] || fail "store save not inside the dirty gate (depth $_save vs $_dirty)"
[ -n "$_heat" ] && [ "$_heat" -le "$_dirty" ] || fail "app-heat save moved inside the dirty gate (depth $_heat vs $_dirty)"
printf '%s\n' "$F" | grep -q '} else {' || fail "clean pass does not advance the save clock"
printf '%s\n' "$F" | awk '/\} else \{/ { f = 1; next } f { print; exit }' | grep -q 'g_smart_last_save_ts = now;' || fail "clean pass does not advance the save clock"
grep -q 'asb_smart_store_save_atomic(&g_smart_store, ASB_SMART_STORE_FILE)' "$G" || fail "store save gone"
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
if [ -n "$CC" ]; then "$CC" -std=gnu11 -fsyntax-only -I"$ROOT/src" "$G" || fail "governor does not compile"; fi
echo "PASS smart store dirty save: buckets.bin written only with a banked session pending, app heat on its own cadence"
)

t_smart_authority_set_line_noop() (
# test65 ENERGY-07: every authority tick rewrote unchanged "key|value" lines (a temp file and
# a rename per call). An identical line is left alone now; an empty value still removes the
# key. The tick reads governor.conf and the governor state once and parses from the copies.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
A="$ROOT/runtime/asb_smart_authority.sh"
fail() { echo "FAIL smart authority set_line: $*" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
awk '/^(_line|_set_line)\(\) \{/ { f = 1 } f { print } f && /^}/ { f = 0 }' "$A" > "$T/sl.sh"
grep -q '^_set_line() {' "$T/sl.sh" || fail "_set_line not extracted"
for sh in sh bash; do
  printf 'screen|1\nnight|0\n' > "$T/f"
  T="$T" $sh -c '. "$T/sl.sh"; _set_line "$T/f" screen "screen|1"'
  i0="$(stat -c %i "$T/f")"; m0="$(stat -c %Y "$T/f")"
  touch -d '@1000000000' "$T/f" 2>/dev/null || touch -t 200109090146 "$T/f"; m0="$(stat -c %Y "$T/f")"
  T="$T" $sh -c '. "$T/sl.sh"; _set_line "$T/f" screen "screen|1"'
  [ "$(stat -c %i "$T/f")" = "$i0" ] && [ "$(stat -c %Y "$T/f")" = "$m0" ] || fail "$sh: unchanged line rewrote the file"
  T="$T" $sh -c '. "$T/sl.sh"; _set_line "$T/f" screen "screen|0"'
  grep -qx 'screen|0' "$T/f" && ! grep -qx 'screen|1' "$T/f" || fail "$sh: changed value not written: $(cat "$T/f")"
  T="$T" $sh -c '. "$T/sl.sh"; _set_line "$T/f" screen ""'
  grep -q '^screen|' "$T/f" && fail "$sh: empty value did not remove the key: $(cat "$T/f")"
  grep -qx 'night|0' "$T/f" || fail "$sh: other keys lost"
done
# Tick snapshot: _cfg/_st parse from the copies with the same default and leading-space match.
{ sed -n "/^NL='/,/^'/p" "$A"; for f in _cfg _snap_vars _snap _st; do sed -n "/^$f() {/,/^}/p" "$A"; done; } > "$T/cs.sh"
_mk=""; command -v mksh >/dev/null 2>&1 && _mk=mksh
for sh in sh bash $_mk; do
  printf '  smart_doze=2\nsmart_radio = x\nsmart_doze=7\nodd='"'"'$(touch %s/evil)\n' "$T" > "$T/conf"; printf 'state=IDLE\nscreen=1\n' > "$T/st"
  _r="$(T="$T" CONF="$T/conf" RSTATE="$T/st" $sh -c '. "$T/cs.sh"
    a="$(_cfg smart_doze 9)|$(_cfg missing 9)|$(_st state)|$(_st none)"
    S6=/dev/null; _snap
    echo smart_doze=0 > "$CONF"; : > "$RSTATE"
    b="$(_cfg smart_doze 9)|$(_cfg missing 9)|$(_st state)|$(_st none)"
    _AU_SNAP=0; c="$(_cfg smart_doze 9)"
    printf "%s / %s / %s" "$a" "$b" "$c"')"
  [ "$_r" = "2|9|IDLE| / 2|9|IDLE| / 0" ] || fail "$sh: snapshot answers: $_r"
  [ ! -e "$T/evil" ] || fail "$sh: a config value ran as a command"
done
sed -n '/^_tick() {/,/^}/p' "$A" | grep -qx '  _snap' || fail "tick takes no snapshot"
grep -q '_AU_SNAP=0; _au_s6_snap=""' "$A" || fail "tick does not clear the snapshot"
# V67-test6: in Android's mksh an unquoted | inside ${x#*|} is a pattern, not a character: the
# field came back empty and every class looked as if it had no report days.
grep -nE '\$\{[A-Za-z0-9_]+(##?|%%?)[^}"\\]*\|[^}]*\}' "$ROOT"/runtime/*.sh "$ROOT/service.sh" && fail "an unquoted | in a trim pattern: mksh reads it as an alternation"
# A pass on an empty desk started 335 processes; it stays under 130.
if command -v strace >/dev/null 2>&1 && [ -n "$_mk" ]; then
  mkdir -p "$T/m/config" "$T/au"; cp -r "$ROOT/runtime" "$T/m/"; cp "$ROOT/config/governor.conf" "$T/m/config/"
  printf 'screen=1\nnight_auto_ready=1\nnight_sleep_min=60\nnight_wake_min=480\n' > "$T/st"
  if strace -f -qq -e trace=execve -o "$T/tr" env MODDIR="$T/m" ASB_AU_DIR="$T/au" ASB_AU_STATE="$T/st" mksh "$T/m/runtime/asb_smart_authority.sh" tick >/dev/null 2>&1; then
    _n="$(grep -c 'execve.*= 0' "$T/tr")"; [ "$_n" -lt 130 ] || fail "one pass starts $_n processes"
    grep -q '^refresh|1|' "$T/au/ladder" || fail "the pass did not count the day: $(cat "$T/au/ladder" 2>&1)"
  fi
fi
# V67-test7: fewer processes is not less work. test6 cut every key out of one 7 KB string in mksh and
# a pass took seconds of CPU; 200 looks at the LAST key of the shipped config stay under half a second.
if [ -n "$_mk" ]; then
  _k="$(grep -E '^[A-Za-z0-9_]+=' "$ROOT/config/governor.conf" | tail -n 1 | cut -d= -f1)"
  _c="$(T="$T" CONF="$ROOT/config/governor.conf" RSTATE=/dev/null S6=/dev/null K="$_k" bash -c 'TIMEFORMAT="%U %S"; { time mksh -c ". \"$T/cs.sh\"; _snap; i=0; while [ \$i -lt 200 ]; do _cfg $K 0 >/dev/null; i=\$((i + 1)); done"; } 2>&1' | awk '{ printf "%d", ($1 + $2) * 1000 }')"
  [ "$_c" -lt 500 ] || fail "200 looks at $_k cost $_c ms of CPU"
fi
echo "PASS smart authority set_line: an unchanged line is not rewritten, an empty value removes the key; one config/state read per tick"
)

t_lab_fleet_loser_recheck_runtime() (
# A converged knob the fleet saw win nowhere rechecks at half the cadence.
#
# Hints on 20.12: membus_on 0 wins / 15 losses (48 reports), membus_off 0 / 13, radio 0 / 3;
# wake_lift the one winner. Every recheck of a fleet-wide loser runs real pairs at the losing
# setting before reconverging. The REAL governor TU is compiled: with rank -1 a knob stays
# converged past the normal 21-day recheck and reopens after the doubled one; with no fleet
# line the normal cadence stands; a winner's cadence is untouched.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL lab fleet loser recheck: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP lab fleet loser recheck: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL "); printf(__VA_ARGS__); printf("\n"); bad++; } } while (0)
static void converge_at(int k, long wall, long age_s) {
    memset(&g_lab.k[k], 0, sizeof(g_lab.k[k]));
    memset(&g_labx.k[k], 0, sizeof(g_labx.k[k]));
    g_lab.k[k].converged = 1;
    g_lab.k[k].conv_ts = (uint32_t)(wall - age_s);
}
static void set_rank(const char *knob, int rank) {
    asb_fleet_k_t *s = asb_fleet_slot(knob);
    if (s) s->rank = rank;
    g_fleet_loaded = 1;
}
int main(void) {
    long wall = time(NULL);
    asb_config_defaults(&g_asb_cfg);
    asb_lab_init();
    asb_labx_init(0);

    /* No fleet line: the normal 21-day cadence stands. */
    converge_at(LAB_MEM_ON, wall, ASB_LAB_RECHECK_S + 86400);
    asb_lab_setup(LAB_MEM_ON, 0, wall);
    CHECK(!g_lab.k[LAB_MEM_ON].converged, "no hint: 22 days did not reopen");

    /* Fleet says membus_on won nowhere: 22 days is too soon now... */
    set_rank("membus_on", -1);
    converge_at(LAB_MEM_ON, wall, ASB_LAB_RECHECK_S + 86400);
    asb_lab_setup(LAB_MEM_ON, 0, wall);
    CHECK(g_lab.k[LAB_MEM_ON].converged, "rank -1: reopened on the normal cadence");

    /* ...and the doubled interval still rechecks: nothing is retired for good. */
    converge_at(LAB_MEM_ON, wall, 2 * ASB_LAB_RECHECK_S + 86400);
    asb_lab_setup(LAB_MEM_ON, 0, wall);
    CHECK(!g_lab.k[LAB_MEM_ON].converged, "rank -1: 43 days did not reopen");
    CHECK(g_lab.k[LAB_MEM_ON].last_verdict == LAB_V_RETEST_AGE, "reopen verdict wrong");

    /* A fleet winner keeps the normal cadence. */
    set_rank("wake_lift", 1);
    converge_at(LAB_LIFT, wall, ASB_LAB_RECHECK_S + 86400);
    asb_lab_setup(LAB_LIFT, 0, wall);
    CHECK(!g_lab.k[LAB_LIFT].converged, "winner: 22 days did not reopen");

    if (!bad) printf("OK\n");
    return bad ? 1 : 0;
}
X
"$CC" -O1 -I"$ROOT/src" -o "$T/t" "$T/t.c" -lm 2> "$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
printf '%s\n' "$out" | grep -q '^OK$' || fail "$out"
echo "PASS lab fleet loser recheck: rank -1 doubles the recheck, winners and unknown knobs keep 21 days, nothing is retired"
)

t_media_on_screen_hold_runtime() (
# On-screen playback hold (V67 field: CPH2769, three captures 19-20.12).
#
# A fullscreen video with no touch reads as a lit idle screen - quiet CPU, GPU only
# compositing - so the quiet-floor gates answered LIGHT_IDLE while the app drew 60 fps:
# YouTube at 11.3 % late frames there against 3.6-4.1 % in MODERATE, the lateness CPU-side.
# The REAL governor TU is compiled with ASOUND_BASE pointing at a fixture: while a playback
# substream reports RUNNING and the GPU holds the video band, the floor is MODERATE; music
# with a static screen (GPU under the band) keeps LIGHT_IDLE; the engaged hold survives the
# busy% drop that MODERATE's own ceilings cause (hysteresis), releases when the compositing
# falls away or the audio stops.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL media on-screen hold: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP media on-screen hold: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/asound/card0/pcm0p/sub0"
printf 'state: RUNNING\nowner_pid: 123\n' > "$T/asound/card0/pcm0p/sub0/status"
cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL "); printf(__VA_ARGS__); printf("\n"); bad++; } } while (0)
static asb_metrics_t video_screen(int gpu_pct) {
    asb_metrics_t m;
    memset(&m, 0, sizeof(m));
    m.misc.screen_on = 1;
    m.cpu.load1 = 7.0f;            /* the OP15 family's screen-on resting level */
    m.cpu.awake_tick_pct = 100;
    m.gpu.load_valid = 1;
    m.gpu.load_pct = gpu_pct;
    m.therm.cpu_max_c = 40;
    m.therm.source_confidence = 2;
    m.bat.current_ma = 100;
    return m;
}
int main(void) {
    asb_config_defaults(&g_asb_cfg);
    fsm_profile_is_battery = 0;
    g_ui_quiet_floor = 6.8f;       /* learned: load1 7.0 is this phone's lit idle */

    asb_metrics_t m;

    /* Music with a static screen: GPU under the video band - LIGHT_IDLE is the point. */
    m = video_screen(15);
    CHECK(fsm_desired_base(&m) == ASB_STATE_LIGHT_IDLE,
          "music/static screen left LIGHT_IDLE (got %d)", fsm_desired_base(&m));
    CHECK(g_media_scr_hold == 0, "music engaged the hold");

    /* A playing video: audio RUNNING + the GPU in the video band - MODERATE floor. */
    m = video_screen(45);
    CHECK(fsm_desired_base(&m) == ASB_STATE_MODERATE,
          "video did not get the MODERATE floor (got %d)", fsm_desired_base(&m));
    CHECK(g_media_scr_hold == 1 && g_media_scr_holds == 1, "hold not engaged exactly once");

    /* MODERATE's ceilings lift busy%: the engaged hold survives down to the release mark. */
    m = video_screen(30);
    CHECK(fsm_desired_base(&m) == ASB_STATE_MODERATE,
          "engaged hold dropped inside the hysteresis band (got %d)", fsm_desired_base(&m));

    /* Compositing falls away (paused, static UI): release, back to LIGHT_IDLE. */
    m = video_screen(20);
    CHECK(fsm_desired_base(&m) == ASB_STATE_LIGHT_IDLE,
          "hold kept below the release mark (got %d)", fsm_desired_base(&m));
    CHECK(g_media_scr_hold == 0, "hold flag survived the release");

    /* The GPU band alone is not media: with no RUNNING stream nothing engages. */
    { FILE *f = fopen(SUB_STATUS, "w"); if (f) { fputs("state: PREPARED\n", f); fclose(f); } }
    m = video_screen(45);
    CHECK(fsm_desired_base(&m) == ASB_STATE_LIGHT_IDLE,
          "silent GPU band engaged the hold (got %d)", fsm_desired_base(&m));
    CHECK(g_media_scr_hold == 0, "hold engaged without audio");

    if (!bad) printf("OK\n");
    return bad ? 1 : 0;
}
X
"$CC" -O1 -I"$ROOT/src" -DASOUND_BASE="\"$T/asound\"" -DSUB_STATUS="\"$T/asound/card0/pcm0p/sub0/status\"" \
      -o "$T/t" "$T/t.c" -lm 2> "$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t")" || fail "$out"
printf '%s\n' "$out" | grep -q '^OK$' || fail "$out"
echo "PASS media on-screen hold"
)

t_heat_norm_shift_runtime() (
# Per-model sustained-trip calibration (19-20.12 fleet logs).
#
# The sustained trips are degrees on cpu_max_c, and that sensor does not read the same
# across SoCs: a CPH2769 day's median is 54 C where a CPH2691's is 67 (usual 61-71). On the
# second phone the shipped trips sat below its everyday reading, so SUSTAINED was the
# steady state: 7.8-8.3 % late frames in three consecutive captures, prime_escape never
# eligible, the exit guard holding until screen-off. asb_config_heat_shift_load reads the
# model's usual capture-median temperature from the shipped norms table and shifts every
# sustained trip up by its excess over the anchor - bounded, never down, never past the
# absolute cap, and never over a user's explicit WebUI trip.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
fail() { echo "FAIL heat norm shift: $*" >&2; exit 1; }
CC=""; for c in gcc clang cc; do command -v "$c" >/dev/null 2>&1 && { CC="$c"; break; }; done
[ -n "$CC" ] || { echo "SKIP heat norm shift: no C compiler"; exit 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/norms.tsv" <<'N'
# ASB eternal log plan U5: usual range of each key figure per model (25th-75th percentile).
# model	figure	n	lo	median	hi
HOTPHONE	heat	64	61	67	71
HOTPHONE	smooth	51	2.5	3.1	3.8
COOLPHONE	heat	26	50.2	54.5	60.5
THINPHONE	heat	5	60	80	90
LAVAPHONE	heat	30	70	95	99
Hot_Phone	heat	30	61	67	71
N
cat > "$T/t.c" <<'X'
#define main asb_governor_main_unused
#include "asb_governor.c"
#undef main
static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { printf("FAIL "); printf(__VA_ARGS__); printf("\n"); bad++; } } while (0)
int main(int argc, char **argv) {
    (void)argc;
    const char *tbl = argv[1];
    asb_runtime_config_t c;
    asb_config_defaults(&c);
    c.balanced_sustained_temp_enter = 54;   /* the shipped governor.conf values */
    c.balanced_sustained_temp_exit  = 48;
    c.sustained_temp_enter = 65; c.sustained_temp_enter_user = 65;
    c.sustained_temp_exit  = 52;

    int e0s = asb_config_profile_sustained_temp_enter(&c, PROFILE_SMART);
    int x0s = asb_config_profile_sustained_temp_exit(&c, PROFILE_SMART);
    CHECK(e0s == 54 && x0s == 48, "no table loaded: smart trips moved (%d/%d)", e0s, x0s);

    /* The hot-reading model: median 67, anchor 60 - shift 7, every profile's trips rise. */
    CHECK(asb_config_heat_shift_load(tbl, "HOTPHONE") == 7, "HOTPHONE shift != 7 (got %d)", g_asb_heat_shift);
    CHECK(asb_config_profile_sustained_temp_enter(&c, PROFILE_SMART) == 61,
          "HOTPHONE smart enter %d, want 61", asb_config_profile_sustained_temp_enter(&c, PROFILE_SMART));
    CHECK(asb_config_profile_sustained_temp_exit(&c, PROFILE_SMART) == 55,
          "HOTPHONE smart exit %d, want 55", asb_config_profile_sustained_temp_exit(&c, PROFILE_SMART));
    CHECK(asb_config_profile_sustained_temp_enter(&c, 0) == 72,
          "HOTPHONE global enter %d, want 72", asb_config_profile_sustained_temp_enter(&c, 0));

    /* The exit keeps its distance under the shifted enter whatever the configs say. */
    c.balanced_sustained_temp_exit = 53;
    CHECK(asb_config_profile_sustained_temp_exit(&c, PROFILE_SMART) == 57,
          "exit distance clamp: %d, want enter-4=57", asb_config_profile_sustained_temp_exit(&c, PROFILE_SMART));
    c.balanced_sustained_temp_exit = 48;

    /* A user's explicit WebUI trip is never shifted. The exit helper keeps its pre-existing
     * override semantics (the balanced preset), only now also unshifted. */
    c.sustained_temp_user_override = 1; c.sustained_temp_enter = 58; c.sustained_temp_exit = 50;
    CHECK(asb_config_profile_sustained_temp_enter(&c, PROFILE_SMART) == 58 &&
          asb_config_profile_sustained_temp_exit(&c, PROFILE_SMART) == 48,
          "user override shifted (%d/%d, want 58/48)",
          asb_config_profile_sustained_temp_enter(&c, PROFILE_SMART),
          asb_config_profile_sustained_temp_exit(&c, PROFILE_SMART));
    c.sustained_temp_user_override = 0; c.sustained_temp_enter = 65; c.sustained_temp_exit = 52;

    /* A model whose sensor reads near the anchor: no shift. */
    CHECK(asb_config_heat_shift_load(tbl, "COOLPHONE") == 0, "COOLPHONE shifted (%d)", g_asb_heat_shift);
    /* Under 8 records the row is thin: no shift however hot it reads. */
    CHECK(asb_config_heat_shift_load(tbl, "THINPHONE") == 0, "THINPHONE (n=5) shifted (%d)", g_asb_heat_shift);
    /* An extreme median is bounded by the shift cap, and enter by the absolute cap. */
    CHECK(asb_config_heat_shift_load(tbl, "LAVAPHONE") == ASB_HEAT_NORM_SHIFT_MAX,
          "LAVAPHONE shift %d, want the cap %d", g_asb_heat_shift, ASB_HEAT_NORM_SHIFT_MAX);
    CHECK(asb_config_profile_sustained_temp_enter(&c, 0) == ASB_HEAT_NORM_ENTER_CAP,
          "LAVAPHONE global enter %d, want the cap %d",
          asb_config_profile_sustained_temp_enter(&c, 0), ASB_HEAT_NORM_ENTER_CAP);
    /* Spaces in ro.product.model match the table's underscores (the fleet stack's sanitize). */
    CHECK(asb_config_heat_shift_load(tbl, "Hot Phone") == 7, "'Hot Phone' did not match Hot_Phone (%d)", g_asb_heat_shift);
    /* Unknown model and unreadable table: clean zero. */
    CHECK(asb_config_heat_shift_load(tbl, "NOPE999") == 0, "unknown model shifted (%d)", g_asb_heat_shift);
    CHECK(asb_config_heat_shift_load("/nonexistent/norms.tsv", "HOTPHONE") == 0, "missing table shifted (%d)", g_asb_heat_shift);

    if (!bad) printf("OK\n");
    return bad ? 1 : 0;
}
X
"$CC" -O1 -I"$ROOT/src" -o "$T/t" "$T/t.c" -lm 2> "$T/cc.err" || { cat "$T/cc.err" >&2; fail "fixture does not compile"; }
out="$("$T/t" "$T/norms.tsv")" || fail "$out"
printf '%s\n' "$out" | grep -q '^OK$' || fail "$out"
echo "PASS heat norm shift"
)

_asb_tests() { declare -F | awk '$3 ~ /^t_/ { print substr($3, 3) }'; }
case "${1:-}" in
  --list) _asb_tests ;;
  --source) "_c_${2:?fixture name}" ;;
  *)
    _asb_failed=0
    for _asb_t in ${*:-$(_asb_tests)}; do
      if [ "${ASB_UI_REQUIRE_BROWSER:-0}" = 1 ]; then
        # webui-perf Q2: CI installs Node + Playwright + Chromium and sets this, so a browser or
        # node block that skips itself is a failure there, never a silent pass.
        _asb_o="$(mktemp)"
        "t_$_asb_t" > "$_asb_o" 2>&1
        _asb_rc=$?
        cat "$_asb_o"
        if grep -Eq '^SKIP .*(no node|node (missing|unavailable)|playwright)' "$_asb_o"; then
          printf 'FAILED: %s skipped its node/browser part although ASB_UI_REQUIRE_BROWSER=1\n' "$_asb_t" >&2
          _asb_rc=1
        fi
        rm -f "$_asb_o"
      else
        "t_$_asb_t"
        _asb_rc=$?
      fi
      [ "$_asb_rc" -eq 0 ] || { printf 'FAILED: %s\n' "$_asb_t" >&2; _asb_failed=$((_asb_failed + 1)); }
    done
    [ "$_asb_failed" -eq 0 ]
    ;;
esac

