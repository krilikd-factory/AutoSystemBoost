/*
 * asb_dsp_core.h — AutoSystemBoost loudness DSP, interface-agnostic core.
 *
 * The processing math (soft-knee compressor + auto make-up + sample-peak limiter +
 * make-up gain) originated in src/DSP/asb_dsp.c. Optional 4x true-peak detection,
 * bounded look-ahead, three parametric bands and DC protection use the same realtime
 * contract. The core is deliberately free
 * of any HAL / AIDL type so the same object serves both the legacy effect and the
 * new AIDL wrapper. Everything the realtime path needs is precomputed in
 * asb_core_configure(); asb_core_process_*() is realtime-safe (no alloc, no lock,
 * no syscalls).
 */
#ifndef ASB_DSP_CORE_H
#define ASB_DSP_CORE_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define ASB_GAIN_MB_MIN    0
/* 3000 mB = +30 dB. Raised from 2500 for rebuilt, compatible DSP libraries.
 *
 * Safe to raise because the output stage is bounded by construction, not by this number:
 * with softclip on, tanh saturation is mathematically limited to 1.0 and cannot clip
 * however hard the input is driven; with it off, the sample-peak limiter holds the ceiling.
 * More gain past this point therefore buys loudness through saturation and compression,
 * never overflow - the extra 5 dB changes how hard the material is squashed, not whether
 * it stays clean. This is not an oversampled true-peak detector. */
#define ASB_GAIN_MB_MAX    3000
/* Embedded in both wrappers so build/diagnostic code can distinguish a rebuilt +30 dB
 * binary from an older prebuilt. A requested property value alone is not capability proof. */
#define ASB_GAIN_CAP_MARKER "gain_cap_mb=3000;dsp_advanced_v1=true_peak4x_lookahead_peq3_dc_diag"
/* DSP plan D7, embedded the same way: asbdiag tells a library that fades the processing in
 * from one that still jumps to the full gain. */
#define ASB_RAMP_MARKER "dsp_gain_ramp_ms=250"
/* Issue #29, embedded the same way: the library knows the ringtone role (speaker EQ, see
 * asb_ring_configure below). The descriptor's implementor says the same to the attach daemon. */
#define ASB_ROLE_MARKER "asb_role_v1=ring_speaker_eq"
#define ASB_RING_IMPLEMENTOR "AutoSystemBoost ring-eq"
/* V66 test50, embedded the same way: the ringtone role knows "density" (ring_body, see
 * asb_ring_configure below). asbdiag and the WebUI tell a library without it apart. */
#define ASB_RING_BODY_MARKER "asb_ring_body_v1=comp3_thr18"
#define ASB_MAX_CH         8
#define ASB_TP_OS          4
#define ASB_TP_TAPS        8
#define ASB_EQ_BANDS       3
#define ASB_LA_MAX_MS      10
/* 10 ms at the highest commonly exposed 192 kHz PCM rate. No realtime allocation. */
#define ASB_LA_MAX_FRAMES  1920
#define ASB_DC_FREQ_HZ     20.0f
#define ASB_BASS_DB_MAX    10
#define ASB_BASS_FREQ_HZ   90.0f   /* shelf corner: body of the bass, not sub rumble */
#define ASB_BASS_SLOPE     0.9f    /* gentle slope; 1.0 is the steepest without a bump */
/* Voice tone ("dsp_voice", 0..10): two broad peaking bands, both scaled by one level.
 *   body     +0.5 dB per step at 350 Hz, Q 0.7  - the chest of a voice, 200..600 Hz, the
 *                                                  band a phone speaker still reproduces
 *   presence -0.6 dB per step at 3.2 kHz, Q 1.0 - the 2..5 kHz edge that makes a small
 *                                                  speaker sound shrill
 * Level 10 = +5 dB / -6 dB. Bass (90 Hz) is a separate knob: below ~400 Hz a phone speaker
 * produces little, so on the speaker the bass shelf mostly costs headroom while this band
 * is what a listener hears as a fuller, less "tinny" voice. */
#define ASB_VOICE_MAX       10
#define ASB_VOICE_BODY_HZ   350.0f
#define ASB_VOICE_BODY_Q    0.7f
#define ASB_VOICE_BODY_DB   0.5f
#define ASB_VOICE_PRES_HZ   3200.0f
#define ASB_VOICE_PRES_Q    1.0f
#define ASB_VOICE_PRES_DB  (-0.6f)
/* Stereo width ("dsp_width", 0..10). Mid/side: the side signal above ASB_WIDTH_HP_HZ is
 * raised by ASB_WIDTH_STEP per level (level 10 = side x2.0, +6 dB), the mid is untouched.
 * A centred voice or a mono recording therefore comes out exactly as it went in, and the
 * low end stays mono - widening bass only smears it and wastes the speaker's excursion.
 * Two-channel streams only. */
#define ASB_WIDTH_MAX       10
#define ASB_WIDTH_STEP      0.1f
#define ASB_WIDTH_HP_HZ     180.0f
/* Clarity: gentle high shelf, +0.5 dB per level, at most +4 dB. */
#define ASB_CLARITY_MAX      8
#define ASB_CLARITY_FREQ_HZ  6500.0f
#define ASB_CLARITY_DB       0.5f
#define ASB_CLARITY_SLOPE    0.8f
/* Sub-bass filter: fourth-order Butterworth high-pass (24 dB/octave). */
#define ASB_RUMBLE_MAX_HZ    70
#define ASB_CEIL_MB_MIN   (-600)
#define ASB_CEIL_MB_MAX   (-30)
#define ASB_RATIO_MIN      10
#define ASB_RATIO_MAX      80
#define ASB_THRESH_MB_MIN (-4000)
#define ASB_THRESH_MB_MAX (-300)

#define ASB_RELEASE_MS   120.0f
#define ASB_COMP_ATK_MS  8.0f
#define ASB_COMP_REL_MS  180.0f
#define ASB_COMP_KNEE_DB 8.0f
#define ASB_COMP_EVERY   16
/* DSP plan D7: the gain is brought to a new value over this long instead of in one sample. */
#define ASB_GAIN_RAMP_MS 250   /* keep ASB_RAMP_MARKER in step */

typedef struct {
    float    gain;
    float    ceiling;
    float    rel;
    float    env;
    int      comp_on;
    float    thresh_db;
    float    inv_ratio;
    float    cmakeup;
    float    catk;
    float    crel;
    float    cenv;
    /* Compressor gain is a log10f + powf per call. It follows an envelope smoothed over
     * 8 ms / 180 ms, so evaluating it on every frame (48000 times a second) bought nothing
     * audible and cost most of the effect's CPU time during playback. It is now evaluated
     * every ASB_COMP_EVERY frames (0.33 ms at 48 kHz) and skipped outright below the knee,
     * where it is exactly 1. The limiter still runs per frame, so the ceiling is unchanged. */
    float    knee_lo_lin;   /* envelope below this -> compressor gain is exactly 1 */
    float    cg_hold;       /* last evaluated compressor gain incl. make-up */
    int      cg_count;
    int      channels;
    int      bypass;
    /* Soft-clip (saturation) mode. The brick-wall limiter below has ZERO attack: any
     * transient instantly pulls gain down and it needs 120 ms to recover, so on dense
     * music the reduction is continuous and the track just sits pinned at the ceiling -
     * measured +4.1 dB on a realistic loud master, i.e. barely audible. tanh saturation
     * instead rounds peaks off; it is mathematically bounded by 1.0 so it CANNOT clip,
     * and measured +9.7 dB on the same material with zero hard clamping. */
    int      softclip;      /* 1 = tanh saturation instead of the brick-wall limiter */
    float    postgain;      /* makeup after tanh so the peak reaches the ceiling */
    /* Low-shelf bass stage (RBJ cookbook), applied at the INPUT of the chain so the
     * compressor and the limiter both see the boosted low end. Placing it after them
     * would let the added energy escape every safeguard and clip on the way out. */
    int      bass_on;
    float    bb0, bb1, bb2, ba1, ba2;              /* coefficients, a0-normalised */
    float    bx1[ASB_MAX_CH], bx2[ASB_MAX_CH];     /* per-channel input history */
    float    by1[ASB_MAX_CH], by2[ASB_MAX_CH];     /* per-channel output history */
    /* Sub-bass high-pass: two cascaded biquads before the other tone stages. */
    int      rumble_on;
    float    rc[2][5];
    float    rx1[2][ASB_MAX_CH], rx2[2][ASB_MAX_CH];
    float    ry1[2][ASB_MAX_CH], ry2[2][ASB_MAX_CH];
    /* Voice tone: two peaking biquads after the bass shelf, same placement rule - before
     * the detector, so the limiter sees what they add. */
    int      voice_on;
    float    vc[2][5];                              /* b0 b1 b2 a1 a2 per band, a0-normalised */
    float    vx1[2][ASB_MAX_CH], vx2[2][ASB_MAX_CH];
    float    vy1[2][ASB_MAX_CH], vy2[2][ASB_MAX_CH];
    /* Clarity high shelf after bass/voice and before width/detector. */
    int      clarity_on;
    float    cb0, cb1, cb2, ca1, ca2;
    float    cx1[ASB_MAX_CH], cx2[ASB_MAX_CH];
    float    cy1[ASB_MAX_CH], cy2[ASB_MAX_CH];
    /* Stereo width: after the tone stages and before the detector, for the same reason -
     * the limiter has to see the wider signal. */
    int      width_on;
    float    wside;                                 /* extra side gain, 0.1 .. 1.0 */
    float    whp_a;                                 /* one-pole high-pass on the side */
    float    whp_x1, whp_y1;
    /* Advanced chain. All storage is fixed and all coefficients are prepared outside
     * process(): no allocation, locks, properties or syscalls on the audio thread. */
    int      tp_on;
    int      dc_on;
    int      eq_mask;
    float    tp_h[ASB_MAX_CH][ASB_TP_TAPS];
    float    tp_coef[ASB_TP_OS][ASB_TP_TAPS];
    float    dc_coef[5];
    float    dc_x1[ASB_MAX_CH], dc_x2[ASB_MAX_CH];
    float    dc_y1[ASB_MAX_CH], dc_y2[ASB_MAX_CH];
    float    eq_coef[ASB_EQ_BANDS][5];
    float    eq_x1[ASB_EQ_BANDS][ASB_MAX_CH], eq_x2[ASB_EQ_BANDS][ASB_MAX_CH];
    float    eq_y1[ASB_EQ_BANDS][ASB_MAX_CH], eq_y2[ASB_EQ_BANDS][ASB_MAX_CH];
    /* A zero look-ahead keeps the legacy zero-added-latency path. Rates for which the
     * requested delay exceeds the fixed ring fail open to zero look-ahead and are
     * reported through la_fallback; true-peak and the other stages remain available. */
    int      la_frames;
    int      la_pos;
    int      la_fallback;
    float    la_ring[ASB_LA_MAX_FRAMES * ASB_MAX_CH];
    uint64_t frames;
    uint64_t limited_frames;
    float    max_detected_peak;
    /* Gain ramp (DSP plan D7). The effect used to reach its full gain in one sample: when it
     * landed in the middle of a song (attached late, re-created after an audioserver restart,
     * a route that became selected) or the slider moved, the step was heard as a click and a
     * sudden jump in loudness, which made a late effect sound like a fault. Now:
     *  - a new gain while processing: gain (the gain applied now) moves to gain_target over
     *    ASB_GAIN_RAMP_MS, the same factor every frame (even steps in dB), never past the
     *    target, and then holds exactly gain_target;
     *  - a start from the dry signal (a fresh or reset core being configured, a bypass that
     *    becomes active, an output the AIDL effect had let through): the processed signal is
     *    faded in over the unprocessed one, mix 0 -> 1 over ASB_GAIN_RAMP_MS, before the
     *    limiter (which still holds the ceiling on the mix). Starting the gain itself low
     *    would not do: with the compressor's make-up and the saturator's drive in the chain
     *    there is no gain at which loud music comes out at the level it went in;
     *  - with look-ahead the delayed path cannot carry on from the dry one sample for sample:
     *    for la_frames the dry input still plays while the ring fills, then it is crossfaded
     *    into the delayed path over another la_frames (5 ms at the default), instead of the
     *    5 ms of silence the zero-primed ring used to put out;
     *  - once there, the arithmetic is exactly the old one: the steady-state output is the
     *    one the core always produced, bit for bit;
     *  - asb_core_reset() ends a ramp at its target: a reset core starts clean, and the first
     *    configure after it is what decides whether to fade in. */
    float    gain_target;
    float    ramp_k;
    int      ramp_left;
    int      ramp_frames;
    float    mix;
    float    mix_step;
    int      mix_left;
    int      live;          /* 0: the listener hears the dry signal (fresh, reset, bypass) */
    int      dry_next;      /* the AIDL effect passed a buffer through: start from dry again */
    int      warm_on;
    int      warm_n;
    /* Read by asb_core_configure_ex only: 1 lets gain 0 run at unity instead of bypassing,
     * for the ringtone role's speaker EQ with no extra gain. Set and cleared around one
     * configure by asb_ring_configure; every other configure sees 0. */
    int      unity_ok;
} asb_core_t;

static inline int  asb_core_clamp(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }
static inline float asb_core_mb_to_lin(int mb) { return powf(10.0f, (float)mb / 2000.0f); }

static inline float asb_core_coef(float ms, uint32_t rate) {
    if (rate == 0 || ms <= 0.0f) return 0.0f;
    return expf(-1.0f / ((ms / 1000.0f) * (float)rate));
}

/* Start moving the applied gain from `from` to gain_target (D7). Outside the realtime path
 * except for the one call per dry start in process(). */
static inline void asb_core_ramp_from(asb_core_t *c, float from) {
    c->ramp_left = 0;
    if (!(from > 0.0f) || !(c->gain_target > 0.0f) || c->ramp_frames <= 0 ||
        from == c->gain_target) {
        c->gain = c->gain_target;
        return;
    }
    float k = powf(c->gain_target / from, 1.0f / (float)c->ramp_frames);
    if (k == 1.0f) { c->gain = c->gain_target; return; }
    c->gain = from;
    c->ramp_k = k;
    c->ramp_left = c->ramp_frames;
}

/* One frame of the ramp: the same factor every frame, clamped at the target, so the gain is
 * monotonic whatever the float rounding of the factor. Realtime-safe. */
static inline float asb_core_ramp_step(asb_core_t *c) {
    float g = c->gain * c->ramp_k;
    if (--c->ramp_left <= 0 ||
        (c->ramp_k > 1.0f ? g >= c->gain_target : g <= c->gain_target)) {
        g = c->gain_target;
        c->ramp_left = 0;
    }
    c->gain = g;
    return g;
}

/* A dry start: what the listener heard was the unprocessed signal (D7). The gain is the
 * configured one at once; the processed signal is faded in over the dry one. */
static inline void asb_core_dry_start(asb_core_t *c) {
    c->live = 1;
    c->dry_next = 0;
    c->env = 0.0f;
    c->cenv = 0.0f;
    c->cg_hold = c->cmakeup;
    c->cg_count = 0;
    c->gain = c->gain_target;
    c->ramp_left = 0;
    c->mix = 0.0f;
    c->mix_left = c->ramp_frames > 0 ? c->ramp_frames : 1;
    c->mix_step = 1.0f / (float)c->mix_left;
    c->warm_on = 1;
    c->warm_n = 0;
}

/* One frame of the fade-in. Realtime-safe. */
static inline float asb_core_mix_step(asb_core_t *c) {
    float m = c->mix + c->mix_step;
    if (--c->mix_left <= 0 || m >= 1.0f) { m = 1.0f; c->mix_left = 0; }
    c->mix = m;
    return m;
}

/* The caller passed audio through without the core (the AIDL effect's output filter): the
 * next processed buffer starts from the dry signal again instead of at full gain. Cheap and
 * idempotent, safe to call for every buffer passed through. */
static inline void asb_core_mark_dry(asb_core_t *c) {
    if (c->live) { c->live = 0; c->dry_next = 1; }
}

/*
 * Recompute the realtime state from raw tunables (already read from wherever the
 * caller keeps them: properties for legacy, the same properties for AIDL).
 * gain_mb/ceil_mb/thresh_mb are in millibels, ratio_x10 is ratio*10.
 */
static inline void asb_core_configure_ex(asb_core_t *c, int enabled, int gain_mb,
                                      int ceil_mb, int comp, int ratio_x10,
                                      int thresh_mb, int channels, uint32_t rate,
                                      int fmt_ok, int softclip, int post_x100) {
    gain_mb   = asb_core_clamp(gain_mb, ASB_GAIN_MB_MIN, ASB_GAIN_MB_MAX);
    ceil_mb   = asb_core_clamp(ceil_mb, ASB_CEIL_MB_MIN, ASB_CEIL_MB_MAX);
    ratio_x10 = asb_core_clamp(ratio_x10, ASB_RATIO_MIN, ASB_RATIO_MAX);
    thresh_mb = asb_core_clamp(thresh_mb, ASB_THRESH_MB_MIN, ASB_THRESH_MB_MAX);
    if (rate == 0) rate = 48000u;

    c->gain_target = asb_core_mb_to_lin(gain_mb);
    c->ceiling   = asb_core_mb_to_lin(ceil_mb);
    /* The compressor's held gain is kept when a push re-sends the same compressor settings
     * (D7): resetting it to the bare make-up for up to ASB_COMP_EVERY frames was a small step
     * in the middle of the music on every settings push. */
    {
        int   comp_on   = (comp && ratio_x10 > ASB_RATIO_MIN) ? 1 : 0;
        float thresh_db = (float)thresh_mb / 100.0f;
        float inv_ratio = 10.0f / (float)ratio_x10;
        float cmakeup   = 1.0f;
        if (comp_on) {
            float over0 = -thresh_db;
            float mk_db = -over0 * (inv_ratio - 1.0f) * 0.5f;
            cmakeup = powf(10.0f, mk_db / 20.0f);
        }
        float knee_lo = powf(10.0f, (thresh_db - ASB_COMP_KNEE_DB * 0.5f) / 20.0f);
        int same = c->live && comp_on == c->comp_on && thresh_db == c->thresh_db &&
                   inv_ratio == c->inv_ratio && cmakeup == c->cmakeup && knee_lo == c->knee_lo_lin;
        c->comp_on = comp_on; c->thresh_db = thresh_db; c->inv_ratio = inv_ratio;
        c->cmakeup = cmakeup; c->knee_lo_lin = knee_lo;
        if (!same) { c->cg_hold = c->cmakeup; c->cg_count = 0; }
    }
    c->rel      = asb_core_coef(ASB_RELEASE_MS, rate);
    c->catk     = asb_core_coef(ASB_COMP_ATK_MS, rate);
    c->crel     = asb_core_coef(ASB_COMP_REL_MS, rate);
    c->channels = channels > 0 ? channels : 2;
    c->bypass   = (!enabled || (gain_mb <= 0 && !c->unity_ok) || !fmt_ok) ? 1 : 0;
    c->softclip = softclip ? 1 : 0;
    /* Post-gain after tanh. tanh's own output tops out at 1.0 but real material rarely
     * drives it that far, so without makeup we leave headroom unused (measured peak 0.76).
     * x1.15 lands the peak at ~0.88 with ZERO hard clamping; x1.30 reached the ceiling but
     * clamped 42% of samples, which is audible grit. Clamp the configurable value to that
     * safe window. */
    {
        /* Drive into the saturator. Measured on a loud master (input RMS 0.229, the
         * theoretical maximum for any bounded signal is a 1.0 square wave):
         *   x1.15 -> RMS 0.699 (71% of max, +9.7 dB)
         *   x3.0  -> RMS 0.860 (87% of max, +11.5 dB)
         *   x10   -> RMS 0.935 (95% of max, +12.2 dB)
         * Returns flatten hard past x3 while the waveform keeps squaring up, so x3 is the
         * sweet spot for "as loud as it goes without turning into a buzz". tanh stays
         * bounded, so even x10 cannot hard-clip - only the harmonics grow. */
        int p = post_x100 > 0 ? post_x100 : 300;
        if (p < 100) p = 100;
        if (p > 1000) p = 1000;
        c->postgain = (float)p / 100.0f;
    }
    /* D7: where the gain goes from here. */
    {
        uint64_t rf = (uint64_t)rate * (uint64_t)ASB_GAIN_RAMP_MS / 1000u;
        c->ramp_frames = rf > 0 ? (int)rf : 1;
    }
    if (c->bypass) {
        /* Bit-exact pass-through from here on: nothing to ramp, and the next active
         * configure starts from the dry signal. */
        c->gain = c->gain_target;
        c->ramp_left = 0;
        c->mix_left = 0;
        c->warm_on = 0;
        c->live = 0;
        c->dry_next = 0;
    } else if (!c->live) {
        asb_core_dry_start(c);
    } else if (c->ramp_left > 0 || c->gain != c->gain_target) {
        /* A new gain while processing (or mid-ramp): from where the gain is now. A push that
         * re-sends the same gain changes nothing. */
        asb_core_ramp_from(c, c->gain);
    }
}

/* Back-compat wrapper: existing callers keep the original signature and get the
 * brick-wall limiter exactly as before. */
static inline void asb_core_configure(asb_core_t *c, int enabled, int gain_mb,
                                      int ceil_mb, int comp, int ratio_x10,
                                      int thresh_mb, int channels, uint32_t rate,
                                      int fmt_ok) {
    asb_core_configure_ex(c, enabled, gain_mb, ceil_mb, comp, ratio_x10, thresh_mb,
                          channels, rate, fmt_ok, 0, 115);
}

static inline int asb_core_same5(const float *a, const float *b) {
    return a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3] && a[4] == b[4];
}

/* Every stage setter below keeps the filter's history when it is handed the settings it
 * already runs (D7). The attach daemon re-sends every setting on each wake-up, and each of
 * these used to clear its history - and the look-ahead ring - so a push in the middle of a
 * song restarted the filters from zero and put out 5 ms of silence. History is cleared when
 * the coefficients change, and by asb_core_reset(). */
/*
 * Low-shelf bass boost (RBJ audio-EQ cookbook). bass_db is the lift at DC relative to the
 * band above the corner; 0 disables the stage entirely and the samples pass untouched.
 *
 * Called separately from asb_core_configure*() so the existing callers keep their
 * signature. Coefficients are computed here, never in the realtime path.
 */
static inline int asb_core_bass_coefs(float *o, int bass_db, uint32_t rate, int channels) {
    if (bass_db < 0) bass_db = 0;
    if (bass_db > ASB_BASS_DB_MAX) bass_db = ASB_BASS_DB_MAX;
    if (bass_db == 0 || rate == 0 || channels > ASB_MAX_CH) return 0;

    float A     = powf(10.0f, (float)bass_db / 40.0f);
    float w0    = 2.0f * 3.14159265358979f * ASB_BASS_FREQ_HZ / (float)rate;
    float cosw  = cosf(w0);
    float sinw  = sinf(w0);
    float alpha = sinw / 2.0f * sqrtf((A + 1.0f / A) * (1.0f / ASB_BASS_SLOPE - 1.0f) + 2.0f);
    float twoSqrtAalpha = 2.0f * sqrtf(A) * alpha;

    float b0 =        A * ((A + 1.0f) - (A - 1.0f) * cosw + twoSqrtAalpha);
    float b1 = 2.0f * A * ((A - 1.0f) - (A + 1.0f) * cosw);
    float b2 =        A * ((A + 1.0f) - (A - 1.0f) * cosw - twoSqrtAalpha);
    float a0 =            (A + 1.0f) + (A - 1.0f) * cosw + twoSqrtAalpha;
    float a1 =    -2.0f * ((A - 1.0f) + (A + 1.0f) * cosw);
    float a2 =            (A + 1.0f) + (A - 1.0f) * cosw - twoSqrtAalpha;

    if (a0 == 0.0f) return 0;
    o[0] = b0 / a0; o[1] = b1 / a0; o[2] = b2 / a0;
    o[3] = a1 / a0; o[4] = a2 / a0;
    return 1;
}

static inline void asb_core_set_bass(asb_core_t *c, int bass_db, uint32_t rate) {
    float q[5] = {0.0f, 0.0f, 0.0f, 0.0f, 0.0f};
    int on = asb_core_bass_coefs(q, bass_db, rate, c->channels);
    if (on == c->bass_on) {
        float cur[5] = {c->bb0, c->bb1, c->bb2, c->ba1, c->ba2};
        if (!on || asb_core_same5(q, cur)) return;
    }
    for (int k = 0; k < ASB_MAX_CH; k++) { c->bx1[k] = c->bx2[k] = c->by1[k] = c->by2[k] = 0.0f; }
    c->bass_on = on;
    if (!on) return;
    c->bb0 = q[0]; c->bb1 = q[1]; c->bb2 = q[2]; c->ba1 = q[3]; c->ba2 = q[4];
}

/* One biquad step for channel k. Realtime-safe: five multiplies, no branches. */
static inline float asb_core_bass_step(asb_core_t *c, int k, float x) {
    float y = c->bb0 * x + c->bb1 * c->bx1[k] + c->bb2 * c->bx2[k]
              - c->ba1 * c->by1[k] - c->ba2 * c->by2[k];
    c->bx2[k] = c->bx1[k]; c->bx1[k] = x;
    c->by2[k] = c->by1[k]; c->by1[k] = y;
    return y;
}

/* Fourth-order Butterworth high-pass. Only the three documented cutoffs are accepted. */
static inline void asb_core_set_rumble(asb_core_t *c, int cutoff_hz, uint32_t rate) {
    float rc[2][5] = {{0.0f, 0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f, 0.0f}};
    int on = 0;
    if (!((cutoff_hz != 35 && cutoff_hz != 50 && cutoff_hz != 70) || rate == 0 ||
          c->channels > ASB_MAX_CH || (float)cutoff_hz >= 0.45f * (float)rate)) {
        const float qs[2] = {0.54119610f, 1.30656296f};
        float w0 = 2.0f * 3.14159265358979f * (float)cutoff_hz / (float)rate;
        float cs = cosf(w0), sn = sinf(w0);
        for (int b = 0; b < 2; b++) {
            float alpha = sn / (2.0f * qs[b]), a0 = 1.0f + alpha;
            rc[b][0] = ((1.0f + cs) * 0.5f) / a0;
            rc[b][1] = (-(1.0f + cs)) / a0;
            rc[b][2] = rc[b][0];
            rc[b][3] = (-2.0f * cs) / a0;
            rc[b][4] = (1.0f - alpha) / a0;
        }
        on = 1;
    }
    if (on == c->rumble_on &&
        (!on || (asb_core_same5(rc[0], c->rc[0]) && asb_core_same5(rc[1], c->rc[1])))) return;
    for (int b = 0; b < 2; b++) for (int k = 0; k < ASB_MAX_CH; k++)
        c->rx1[b][k] = c->rx2[b][k] = c->ry1[b][k] = c->ry2[b][k] = 0.0f;
    c->rumble_on = on;
    if (!on) return;
    for (int b = 0; b < 2; b++) for (int i = 0; i < 5; i++) c->rc[b][i] = rc[b][i];
}
static inline float asb_core_rumble_step(asb_core_t *c, int k, float x) {
    for (int b = 0; b < 2; b++) {
        const float *q = c->rc[b];
        float y = q[0] * x + q[1] * c->rx1[b][k] + q[2] * c->rx2[b][k]
                  - q[3] * c->ry1[b][k] - q[4] * c->ry2[b][k];
        c->rx2[b][k] = c->rx1[b][k]; c->rx1[b][k] = x;
        c->ry2[b][k] = c->ry1[b][k]; c->ry1[b][k] = y;
        x = y;
    }
    return x;
}

/* RBJ peaking band. Returns 0 when the coefficients are unusable. */
static inline int asb_core_peak_coefs(float *o, float f0, float q, float db, uint32_t rate) {
    if (rate == 0 || f0 <= 0.0f || f0 >= 0.45f * (float)rate || q <= 0.0f) return 0;
    float A     = powf(10.0f, db / 40.0f);
    float w0    = 2.0f * 3.14159265358979f * f0 / (float)rate;
    float cosw  = cosf(w0);
    float alpha = sinf(w0) / (2.0f * q);
    float a0    = 1.0f + alpha / A;
    if (a0 == 0.0f) return 0;
    o[0] = (1.0f + alpha * A) / a0;
    o[1] = (-2.0f * cosw) / a0;
    o[2] = (1.0f - alpha * A) / a0;
    o[3] = (-2.0f * cosw) / a0;
    o[4] = (1.0f - alpha / A) / a0;
    return 1;
}

/* Voice tone level 0..10; 0 disables the stage and the samples pass untouched.
 * Called after asb_core_configure*(), like asb_core_set_bass(). */
static inline void asb_core_set_voice(asb_core_t *c, int level, uint32_t rate) {
    float vc[2][5] = {{0.0f, 0.0f, 0.0f, 0.0f, 0.0f}, {0.0f, 0.0f, 0.0f, 0.0f, 0.0f}};
    int on = 0;
    if (level < 0) level = 0;
    if (level > ASB_VOICE_MAX) level = ASB_VOICE_MAX;
    if (level != 0 && c->channels <= ASB_MAX_CH &&
        asb_core_peak_coefs(vc[0], ASB_VOICE_BODY_HZ, ASB_VOICE_BODY_Q,
                            ASB_VOICE_BODY_DB * (float)level, rate) &&
        asb_core_peak_coefs(vc[1], ASB_VOICE_PRES_HZ, ASB_VOICE_PRES_Q,
                            ASB_VOICE_PRES_DB * (float)level, rate)) on = 1;
    if (on == c->voice_on &&
        (!on || (asb_core_same5(vc[0], c->vc[0]) && asb_core_same5(vc[1], c->vc[1])))) return;
    for (int b = 0; b < 2; b++)
        for (int k = 0; k < ASB_MAX_CH; k++)
            c->vx1[b][k] = c->vx2[b][k] = c->vy1[b][k] = c->vy2[b][k] = 0.0f;
    c->voice_on = on;
    if (!on) return;
    for (int b = 0; b < 2; b++) for (int i = 0; i < 5; i++) c->vc[b][i] = vc[b][i];
}

static inline float asb_core_voice_step(asb_core_t *c, int k, float x) {
    for (int b = 0; b < 2; b++) {
        const float *q = c->vc[b];
        float y = q[0] * x + q[1] * c->vx1[b][k] + q[2] * c->vx2[b][k]
                  - q[3] * c->vy1[b][k] - q[4] * c->vy2[b][k];
        c->vx2[b][k] = c->vx1[b][k]; c->vx1[b][k] = x;
        c->vy2[b][k] = c->vy1[b][k]; c->vy1[b][k] = y;
        x = y;
    }
    return x;
}

/* RBJ high shelf. Coefficients are prepared outside the realtime processing path. */
static inline int asb_core_clarity_coefs(float *o, int level, uint32_t rate, int channels) {
    if (level < 0) level = 0;
    if (level > ASB_CLARITY_MAX) level = ASB_CLARITY_MAX;
    if (level == 0 || rate == 0 || channels > ASB_MAX_CH ||
        ASB_CLARITY_FREQ_HZ >= 0.45f * (float)rate) return 0;
    float db = ASB_CLARITY_DB * (float)level;
    float A = powf(10.0f, db / 40.0f);
    float w0 = 2.0f * 3.14159265358979f * ASB_CLARITY_FREQ_HZ / (float)rate;
    float cs = cosf(w0), sn = sinf(w0);
    float alpha = sn / 2.0f * sqrtf((A + 1.0f / A) * (1.0f / ASB_CLARITY_SLOPE - 1.0f) + 2.0f);
    float t = 2.0f * sqrtf(A) * alpha;
    float b0 = A * ((A + 1.0f) + (A - 1.0f) * cs + t);
    float b1 = -2.0f * A * ((A - 1.0f) + (A + 1.0f) * cs);
    float b2 = A * ((A + 1.0f) + (A - 1.0f) * cs - t);
    float a0 = (A + 1.0f) - (A - 1.0f) * cs + t;
    float a1 = 2.0f * ((A - 1.0f) - (A + 1.0f) * cs);
    float a2 = (A + 1.0f) - (A - 1.0f) * cs - t;
    if (a0 == 0.0f) return 0;
    o[0]=b0/a0; o[1]=b1/a0; o[2]=b2/a0; o[3]=a1/a0; o[4]=a2/a0;
    return 1;
}
static inline void asb_core_set_clarity(asb_core_t *c, int level, uint32_t rate) {
    float q[5] = {0.0f, 0.0f, 0.0f, 0.0f, 0.0f};
    int on = asb_core_clarity_coefs(q, level, rate, c->channels);
    if (on == c->clarity_on) {
        float cur[5] = {c->cb0, c->cb1, c->cb2, c->ca1, c->ca2};
        if (!on || asb_core_same5(q, cur)) return;
    }
    for (int k = 0; k < ASB_MAX_CH; k++)
        c->cx1[k] = c->cx2[k] = c->cy1[k] = c->cy2[k] = 0.0f;
    c->clarity_on = on;
    if (!on) return;
    c->cb0=q[0]; c->cb1=q[1]; c->cb2=q[2]; c->ca1=q[3]; c->ca2=q[4];
}
static inline float asb_core_clarity_step(asb_core_t *c, int k, float x) {
    float y = c->cb0*x + c->cb1*c->cx1[k] + c->cb2*c->cx2[k]
              - c->ca1*c->cy1[k] - c->ca2*c->cy2[k];
    c->cx2[k]=c->cx1[k]; c->cx1[k]=x; c->cy2[k]=c->cy1[k]; c->cy1[k]=y;
    return y;
}

/* Stereo width level 0..10; 0 disables the stage and the samples pass untouched.
 * Called after asb_core_configure*(), like the tone stages: it needs the channel count. */
static inline void asb_core_set_width(asb_core_t *c, int level, uint32_t rate) {
    if (level < 0) level = 0;
    if (level > ASB_WIDTH_MAX) level = ASB_WIDTH_MAX;
    int on = (level != 0 && c->channels == 2 && rate != 0) ? 1 : 0;
    float side = 0.0f, a = 0.0f;
    if (on) {
        side = ASB_WIDTH_STEP * (float)level;
        a = expf(-2.0f * 3.14159265358979f * ASB_WIDTH_HP_HZ / (float)rate);
    }
    if (on == c->width_on && (!on || (side == c->wside && a == c->whp_a))) return;
    c->whp_x1 = c->whp_y1 = 0.0f;
    c->width_on = on;
    if (!on) return;
    c->wside = side;
    c->whp_a = a;
}

static inline void asb_core_width_step(asb_core_t *c, float *l, float *r) {
    float m  = 0.5f * (*l + *r);
    float s  = 0.5f * (*l - *r);
    float hp = c->whp_a * (c->whp_y1 + s - c->whp_x1);
    c->whp_x1 = s;
    c->whp_y1 = hp;
    s += c->wside * hp;
    *l = m + s;
    *r = m - s;
}


/* 4x, eight-tap windowed-sinc interpolation. Unlike a sample-peak detector this sees
 * reconstructed inter-sample excursions. It is intentionally bounded to four phases:
 * the detector is an estimate of the bandlimited PCM waveform, not a promise about a
 * downstream lossy codec, Bluetooth offload path or analogue amplifier. */
static inline void asb_core_set_advanced(asb_core_t *c, int true_peak, int lookahead_ms,
                                         int dc_protect, uint32_t rate) {
    c->tp_on = true_peak ? 1 : 0;
    /* The detector history and the look-ahead ring hold audio, not settings: kept across a
     * push that does not change the delay (D7), cleared by asb_core_reset(). */
    for (int ph = 0; ph < ASB_TP_OS; ph++) {
        float t = (float)ph / (float)ASB_TP_OS, sum = 0.0f;
        for (int n = 0; n < ASB_TP_TAPS; n++) {
            float x = t - (float)(n - 3);
            float v = fabsf(x) < 1e-7f ? 1.0f : sinf(3.14159265358979f*x)/(3.14159265358979f*x);
            float w = 0.5f + 0.5f*cosf(3.14159265358979f*x/4.0f);
            if (fabsf(x) >= 4.0f) w = 0.0f;
            c->tp_coef[ph][n] = v*w; sum += c->tp_coef[ph][n];
        }
        if (sum != 0.0f) for (int n = 0; n < ASB_TP_TAPS; n++) c->tp_coef[ph][n] /= sum;
    }
    if (rate == 0) rate = 48000u;
    if (lookahead_ms < 0) lookahead_ms = 0;
    if (lookahead_ms > ASB_LA_MAX_MS) lookahead_ms = ASB_LA_MAX_MS;
    uint64_t want = (uint64_t)rate * (uint64_t)lookahead_ms / 1000u;
    int la = 0;
    c->la_fallback = 0;
    if (want > ASB_LA_MAX_FRAMES) c->la_fallback = 1;
    else la = (int)want;
    if (la != c->la_frames) {
        c->la_frames = la;
        c->la_pos = 0;
        for (int i = 0; i < ASB_LA_MAX_FRAMES * ASB_MAX_CH; i++) c->la_ring[i] = 0.0f;
    }
    float q[5] = {0.0f, 0.0f, 0.0f, 0.0f, 0.0f};
    int on = 0;
    if (dc_protect && c->channels <= ASB_MAX_CH && ASB_DC_FREQ_HZ < 0.45f*(float)rate) {
        float w0=2.0f*3.14159265358979f*ASB_DC_FREQ_HZ/(float)rate;
        float cs=cosf(w0),sn=sinf(w0),alpha=sn/(2.0f*0.70710678f),a0=1.0f+alpha;
        q[0]=((1.0f+cs)*0.5f)/a0;q[1]=(-(1.0f+cs))/a0;
        q[2]=q[0];q[3]=(-2.0f*cs)/a0;
        q[4]=(1.0f-alpha)/a0;on=1;
    }
    if (on == c->dc_on && (!on || asb_core_same5(q, c->dc_coef))) return;
    for (int k = 0; k < ASB_MAX_CH; k++) c->dc_x1[k]=c->dc_x2[k]=c->dc_y1[k]=c->dc_y2[k]=0.0f;
    c->dc_on = on;
    for (int i = 0; i < 5; i++) c->dc_coef[i] = q[i];
}
static inline float asb_core_dc_step(asb_core_t *c, int k, float x) {
    float y=c->dc_coef[0]*x+c->dc_coef[1]*c->dc_x1[k]+c->dc_coef[2]*c->dc_x2[k]
            -c->dc_coef[3]*c->dc_y1[k]-c->dc_coef[4]*c->dc_y2[k];
    c->dc_x2[k]=c->dc_x1[k];c->dc_x1[k]=x;c->dc_y2[k]=c->dc_y1[k];c->dc_y1[k]=y;
    return y;
}
static inline void asb_core_set_eq(asb_core_t *c, int band, int freq_hz,
                                   int q_x100, int gain_mb, uint32_t rate) {
    if (band < 0 || band >= ASB_EQ_BANDS) return;
    freq_hz=asb_core_clamp(freq_hz,40,16000);q_x100=asb_core_clamp(q_x100,30,400);
    gain_mb=asb_core_clamp(gain_mb,-1200,1200);
    float q[5] = {0.0f, 0.0f, 0.0f, 0.0f, 0.0f};
    int on = (gain_mb != 0 && c->channels <= ASB_MAX_CH &&
              asb_core_peak_coefs(q,(float)freq_hz,(float)q_x100/100.0f,
                                  (float)gain_mb/100.0f,rate)) ? 1 : 0;
    int was = (c->eq_mask >> band) & 1;
    if (on == was && (!on || asb_core_same5(q, c->eq_coef[band]))) return;
    c->eq_mask &= ~(1 << band);
    for (int k=0;k<ASB_MAX_CH;k++) c->eq_x1[band][k]=c->eq_x2[band][k]=
        c->eq_y1[band][k]=c->eq_y2[band][k]=0.0f;
    if (!on) return;
    for (int i = 0; i < 5; i++) c->eq_coef[band][i] = q[i];
    c->eq_mask |= 1 << band;
}
static inline float asb_core_eq_step(asb_core_t *c, int band, int k, float x) {
    const float *q=c->eq_coef[band];
    float y=q[0]*x+q[1]*c->eq_x1[band][k]+q[2]*c->eq_x2[band][k]
            -q[3]*c->eq_y1[band][k]-q[4]*c->eq_y2[band][k];
    c->eq_x2[band][k]=c->eq_x1[band][k];c->eq_x1[band][k]=x;
    c->eq_y2[band][k]=c->eq_y1[band][k];c->eq_y1[band][k]=y;return y;
}
static inline float asb_core_tp_step(asb_core_t *c, int k, float x) {
    for (int n=ASB_TP_TAPS-1;n>0;n--) c->tp_h[k][n]=c->tp_h[k][n-1];
    c->tp_h[k][0]=x;float peak=fabsf(x);
    if (!c->tp_on) return peak;
    for (int ph=1;ph<ASB_TP_OS;ph++) {
        float y=0.0f;for (int n=0;n<ASB_TP_TAPS;n++) y+=c->tp_coef[ph][n]*c->tp_h[k][n];
        float a=fabsf(y);if (a>peak) peak=a;
    }
    return peak;
}
static inline float asb_core_step_gr(asb_core_t *c, float peak);
/* Shared final limiter path for float and s16. Look-ahead delays all channels equally;
 * gain reduction from the arriving signal is therefore already present when its delayed
 * samples leave the ring. The final sample clamp remains a last-resort format guard. */
/* dry: the frame's unprocessed input, used only for the look-ahead warm-up after a dry start
 * (D7): the first la_frames frames play it while the ring fills, the next la_frames crossfade
 * it into the delayed path. */
static inline void asb_core_limit_frame(asb_core_t *c, float *v, int accumulate,
                                        float *dst, int16_t *dst16, const float *dry) {
    float peak=0.0f;
    for (int k=0;k<c->channels;k++) {
        float a=c->tp_on?asb_core_tp_step(c,k,v[k]):fabsf(v[k]);if(a>peak)peak=a;
    }
    if (peak>c->max_detected_peak)c->max_detected_peak=peak;
    float gr=asb_core_step_gr(c,peak);if(gr<0.999999f)c->limited_frames++;
    int warm=0;float ww=1.0f;
    if (c->warm_on) {
        if (c->la_frames>0 && dry && c->warm_n<2*c->la_frames) {
            warm=1;
            ww=c->warm_n<c->la_frames?0.0f:(float)(c->warm_n-c->la_frames+1)/(float)c->la_frames;
        } else c->warm_on=0;
    }
    for (int k=0;k<c->channels;k++) {
        float outv=v[k];
        if(c->la_frames>0){int pos=c->la_pos*c->channels+k;outv=c->la_ring[pos];c->la_ring[pos]=v[k];}
        outv*=gr;if(outv>1.0f)outv=1.0f;else if(outv<-1.0f)outv=-1.0f;
        if(warm){outv=dry[k]+(outv-dry[k])*ww;if(outv>1.0f)outv=1.0f;else if(outv<-1.0f)outv=-1.0f;}
        if(dst){if(accumulate)dst[k]+=outv;else dst[k]=outv;}
        else {int32_t q=(int32_t)lrintf(outv*32767.0f);if(accumulate)q+=(int32_t)dst16[k];
            dst16[k]=(int16_t)(q>32767?32767:(q<-32768?-32768:q));}
    }
    if(c->la_frames>0){c->la_pos++;if(c->la_pos>=c->la_frames)c->la_pos=0;}
    if(warm&&++c->warm_n>=2*c->la_frames)c->warm_on=0;
}

/* A clean start: envelopes, histories and the look-ahead ring cleared, a gain ramp ended at
 * its target. The stage setters keep history across pushes (D7), so this is what clears it
 * when the stream itself starts over (INIT, SET_CONFIG, ENABLE, a format change). */
static inline void asb_core_reset(asb_core_t *c) {
    c->env = 0.0f; c->cenv = 0.0f; c->cg_hold = c->cmakeup; c->cg_count = 0;
    c->la_pos = 0; c->frames = 0; c->limited_frames = 0; c->max_detected_peak = 0.0f;
    for (int i = 0; i < ASB_LA_MAX_FRAMES * ASB_MAX_CH; i++) c->la_ring[i] = 0.0f;
    for (int k = 0; k < ASB_MAX_CH; k++) {
        c->bx1[k] = c->bx2[k] = c->by1[k] = c->by2[k] = 0.0f;
        c->cx1[k] = c->cx2[k] = c->cy1[k] = c->cy2[k] = 0.0f;
        c->dc_x1[k] = c->dc_x2[k] = c->dc_y1[k] = c->dc_y2[k] = 0.0f;
        for (int n = 0; n < ASB_TP_TAPS; n++) c->tp_h[k][n] = 0.0f;
        for (int b = 0; b < 2; b++) {
            c->rx1[b][k] = c->rx2[b][k] = c->ry1[b][k] = c->ry2[b][k] = 0.0f;
            c->vx1[b][k] = c->vx2[b][k] = c->vy1[b][k] = c->vy2[b][k] = 0.0f;
        }
        for (int b = 0; b < ASB_EQ_BANDS; b++)
            c->eq_x1[b][k] = c->eq_x2[b][k] = c->eq_y1[b][k] = c->eq_y2[b][k] = 0.0f;
    }
    c->whp_x1 = c->whp_y1 = 0.0f;
    if (c->ramp_left > 0) c->gain = c->gain_target;
    c->ramp_left = 0;
    c->mix_left = 0;
    c->warm_on = 0;
    c->live = 0;
    c->dry_next = 0;
}


static inline float asb_core_comp_gain(asb_core_t *c, float env) {
    if (!c->comp_on || env < 1e-7f) return 1.0f;
    if (env <= c->knee_lo_lin) return 1.0f;     /* below the knee: no log/pow needed */
    float db   = 20.0f * log10f(env);
    float over = db - c->thresh_db;
    float half = ASB_COMP_KNEE_DB * 0.5f;
    if (over <= -half) return 1.0f;
    float gr_db;
    if (over >= half) {
        gr_db = over * (c->inv_ratio - 1.0f);
    } else {
        float x = over + half;
        gr_db = (c->inv_ratio - 1.0f) * x * x / (2.0f * ASB_COMP_KNEE_DB);
    }
    return powf(10.0f, gr_db / 20.0f);
}

static inline float asb_core_step_cenv(asb_core_t *c, float peak) {
    float coef = (peak > c->cenv) ? c->catk : c->crel;
    c->cenv = peak + (c->cenv - peak) * coef;
    if (c->cenv < 1e-9f) c->cenv = 0.0f;
    return c->cenv;
}
/* Step the compressor envelope every frame, evaluate its gain every ASB_COMP_EVERY. */
static inline float asb_core_comp_step(asb_core_t *c, float peak) {
    float e = asb_core_step_cenv(c, peak);
    if (c->cg_count <= 0) {
        c->cg_hold = asb_core_comp_gain(c, e) * c->cmakeup;
        c->cg_count = ASB_COMP_EVERY;
    }
    c->cg_count--;
    return c->cg_hold;
}

static inline float asb_core_step_gr(asb_core_t *c, float peak) {
    if (peak > c->env) c->env = peak;
    else c->env = peak + (c->env - peak) * c->rel;
    if (c->env < 1e-9f) c->env = 0.0f;
    if (c->env > c->ceiling) return c->ceiling / c->env;
    return 1.0f;
}

/* Interleaved float. accumulate=0 overwrites, =1 mixes into dst. in may alias out. */
static inline void asb_core_process_f32(asb_core_t *c, const float *in, float *out,
                                        size_t frames, int accumulate) {
    const int ch = c->channels;
    /* Bypass must be bit-exact. Without this the saturation path still ran tanh at unity
     * gain and quietly changed the signal (measured -2.2 dB with the slider at 0). */
    if (c->bypass) {
        const size_t n = frames * (size_t)ch;
        if (!accumulate) { if (out != in) for (size_t i = 0; i < n; i++) out[i] = in[i]; }
        else { for (size_t i = 0; i < n; i++) out[i] += in[i]; }
        return;
    }
    if (c->dry_next) asb_core_dry_start(c);
    float g = c->gain;
    for (size_t f = 0; f < frames; f++) {
        const float *src = in + f * ch;
        const float *raw = src;
        float *dst = out + f * ch;
        /* D7: the gain on its way to a new value; steady, g is gain_target unchanged. */
        if (c->ramp_left > 0) g = asb_core_ramp_step(c);
        const int fade = c->mix_left > 0;
        const float m = fade ? asb_core_mix_step(c) : 1.0f;
        /* Tone stages all precede the detector and sample-peak limiter. */
        float bs[ASB_MAX_CH];
        if (c->dc_on || c->rumble_on || c->bass_on || c->voice_on || c->clarity_on || c->eq_mask || c->width_on) {
            for (int k = 0; k < ch; k++) {
                float x = c->dc_on ? asb_core_dc_step(c, k, src[k]) : src[k];
                if (c->rumble_on) x = asb_core_rumble_step(c, k, x);
                if (c->bass_on) x = asb_core_bass_step(c, k, x);
                if (c->voice_on) x = asb_core_voice_step(c, k, x);
                if (c->clarity_on) x = asb_core_clarity_step(c, k, x);
                for (int b = 0; b < ASB_EQ_BANDS; b++) if (c->eq_mask & (1 << b)) x = asb_core_eq_step(c, b, k, x);
                bs[k] = x;
            }
            if (c->width_on) asb_core_width_step(c, &bs[0], &bs[1]);
            src = bs;
        }
        float peak = 0.0f;
        for (int k = 0; k < ch; k++) { float a = fabsf(src[k]); if (a > peak) peak = a; }
        float cg = asb_core_comp_step(c, peak);
        if (c->softclip) {
            /* Saturation is bounded by tanh, then uses the same advanced detector,
             * look-ahead ring, final limiter, format conversion and diagnostics as the
             * brick-wall path. With zero look-ahead/sample-peak mode this is the legacy
             * softclip output; advanced settings no longer disappear on this branch. */
            float drive[ASB_MAX_CH];
            for (int k = 0; k < ch; k++)
                drive[k] = tanhf(src[k] * cg * g * c->postgain) * c->ceiling;
            if (fade) for (int k = 0; k < ch; k++) drive[k] = raw[k] + (drive[k] - raw[k]) * m;
            asb_core_limit_frame(c, drive, accumulate, dst, NULL, raw);
            c->frames++;
            continue;
        }
        float drive[ASB_MAX_CH];
        for (int k = 0; k < ch; k++) drive[k] = src[k] * cg * g;
        if (fade) for (int k = 0; k < ch; k++) drive[k] = raw[k] + (drive[k] - raw[k]) * m;
        asb_core_limit_frame(c, drive, accumulate, dst, NULL, raw);
        c->frames++;
    }
}

/* Interleaved int16. */
static inline void asb_core_process_s16(asb_core_t *c, const int16_t *in, int16_t *out,
                                        size_t frames, int accumulate) {
    const int ch = c->channels;
    if (c->bypass) {
        const size_t n = frames * (size_t)ch;
        for (size_t i = 0; i < n; i++) {
            int32_t s = (int32_t)in[i] + (accumulate ? (int32_t)out[i] : 0);
            out[i] = (int16_t)(s > 32767 ? 32767 : (s < -32768 ? -32768 : s));
        }
        return;
    }
    if (c->dry_next) asb_core_dry_start(c);
    float g = c->gain;
    for (size_t f = 0; f < frames; f++) {
        const int16_t *src = in + f * ch;
        int16_t *dst = out + f * ch;
        if (c->ramp_left > 0) g = asb_core_ramp_step(c);
        const int fade = c->mix_left > 0;
        const float m = fade ? asb_core_mix_step(c) : 1.0f;
        float raw[ASB_MAX_CH];
        /* Normalise once, and run the bass shelf before the detector for the same reason
         * as the float path: the boosted low end has to be visible to the limiter. */
        float bs[ASB_MAX_CH];
        for (int k = 0; k < ch; k++) {
            float x = (float)src[k] / 32768.0f;
            raw[k] = x;
            if (c->dc_on) x = asb_core_dc_step(c, k, x);
            if (c->rumble_on) x = asb_core_rumble_step(c, k, x);
            if (c->bass_on)  x = asb_core_bass_step(c, k, x);
            if (c->voice_on) x = asb_core_voice_step(c, k, x);
            if (c->clarity_on) x = asb_core_clarity_step(c, k, x);
            for (int b = 0; b < ASB_EQ_BANDS; b++) if (c->eq_mask & (1 << b)) x = asb_core_eq_step(c, b, k, x);
            bs[k] = x;
        }
        if (c->width_on) asb_core_width_step(c, &bs[0], &bs[1]);
        float peak = 0.0f;
        for (int k = 0; k < ch; k++) { float a = fabsf(bs[k]); if (a > peak) peak = a; }
        float cg = asb_core_comp_step(c, peak);
        if (c->softclip) {
            float drive[ASB_MAX_CH];
            for (int k = 0; k < ch; k++)
                drive[k] = tanhf(bs[k] * cg * g * c->postgain) * c->ceiling;
            if (fade) for (int k = 0; k < ch; k++) drive[k] = raw[k] + (drive[k] - raw[k]) * m;
            /* The shared final stage also preserves ACCUMULATE semantics and counters. */
            asb_core_limit_frame(c, drive, accumulate, NULL, dst, raw);
            c->frames++;
            continue;
        }
        float drive[ASB_MAX_CH];
        for (int k = 0; k < ch; k++) drive[k] = bs[k] * cg * g;
        if (fade) for (int k = 0; k < ch; k++) drive[k] = raw[k] + (drive[k] - raw[k]) * m;
        asb_core_limit_frame(c, drive, accumulate, NULL, dst, raw);
        c->frames++;
    }
}

/* ---- Ringtone role (issue #29) ---------------------------------------------------------
 *
 * The attach daemon holds a second instance on the primary output, which carries ringtones,
 * notifications and system sounds (V66 test36). That instance read the same properties as the
 * music one, so its EQ was the bands of the output the MUSIC plays on: with music on a USB DAC
 * or Bluetooth the phone's loudspeaker rang through the headphone EQ.
 *
 * In the ringtone role the instance instead:
 *  - takes the loudspeaker's own bands (spk_eq_b<n>_*, published by asb_audio_apply.sh from
 *    the speaker preset whatever the media route is); missing bands are flat, never the media
 *    route's;
 *  - adds only the ringtone's extra gain (0, +3 or +6 dB) behind the sample-peak limiter: no
 *    compressor make-up, no saturation drive, none of the music's tone stages. The protective
 *    stages (DC, sub-bass filter, true-peak, look-ahead) stay as configured;
 *  - with no extra gain still runs the speaker EQ at unity (bypass only when the EQ is flat);
 *  - V66 test50, only when ring_body=1 ("speaker EQ + density"): a gentle compressor, 3:1
 *    above -18 dBFS with its automatic make-up (+6 dB), so the quiet and low-mid parts of a
 *    ringtone come up towards its loud parts. On OnePlus 15 the music on the loudspeaker goes
 *    through the vendor's own media effect and a ringtone does not (asbdiag A1); this is the
 *    part of that difference ASB can give a ringtone. It does not make the loudspeaker play
 *    lower than it can, and the peak still ends at the same limiter ceiling;
 *  - processes only while every device of its output is the built-in loudspeaker and the
 *    phone is not in a call: the earpiece, a headset, Bluetooth SCO or LE Audio, a call or a
 *    VoIP session all pass through untouched. Nothing here changes routing or audio focus.
 *
 * The role travels in the one value the daemon can push, the Loudness Enhancer target gain:
 * ASB_RING_TAG_BASE + extra dB (2950, 2953, 2956). The music gain is always a whole number of
 * dB times 100, so the two never meet, and the tag stays inside the declared gain range. The
 * daemon sends a tag only to a library whose descriptor names ASB_RING_IMPLEMENTOR: an older
 * library would read 2956 as +29.56 dB. */
#define ASB_RING_TAG_BASE      2950
#define ASB_RING_EXTRA_MAX_MB  600
#define ASB_RING_BODY_RATIO_X10  30
#define ASB_RING_BODY_THRESH_MB  (-1800)
enum { ASB_RING_OFF = 0, ASB_RING_PLAIN = 1, ASB_RING_TAGGED = 2, ASB_RING_NEEDS_REBUILD = 3 };

static inline int asb_ring_tag(int extra_mb) {
    extra_mb = asb_core_clamp(extra_mb, 0, ASB_RING_EXTRA_MAX_MB);
    return ASB_RING_TAG_BASE + extra_mb / 100;
}
static inline int asb_ring_untag(int value, int *extra_mb) {
    if (value < ASB_RING_TAG_BASE || value > ASB_RING_TAG_BASE + ASB_RING_EXTRA_MAX_MB / 100) return 0;
    if (extra_mb) *extra_mb = (value - ASB_RING_TAG_BASE) * 100;
    return 1;
}
static inline int asb_ring_capable(const char *implementor) {
    return implementor != NULL && strstr(implementor, "ring-eq") != NULL;
}
/* What the attach daemon does with the ringtone instance. capable: -1 not known yet (no
 * instance created so far), 0 an older library, 1 a library with the ringtone role. */
static inline int asb_ring_plan(int dsp_on, int extra_mb, int eq, int capable) {
    if (!dsp_on || (extra_mb <= 0 && !eq)) return ASB_RING_OFF;
    if (capable != 0) return ASB_RING_TAGGED;
    return extra_mb > 0 ? ASB_RING_PLAIN : ASB_RING_NEEDS_REBUILD;
}
/* Audio mode, the same numbers in audio_mode_t and AIDL AudioMode: 0 normal, 1 ringtone,
 * 2 in call, 3 in communication (VoIP), 4 call screening, 5/6 call redirection. -1: the
 * framework has not said yet. */
static inline int asb_ring_mode_ok(int mode) { return mode <= 1; }
/* Legacy audio_devices_t of the output: only AUDIO_DEVICE_OUT_SPEAKER (0x2) and
 * AUDIO_DEVICE_OUT_SPEAKER_SAFE (0x400000). */
static inline int asb_ring_legacy_speaker_only(uint32_t devices) {
    return devices != 0 && (devices & ~(0x2u | 0x400000u)) == 0;
}

typedef int (*asb_ring_prop_fn)(const char *leaf, int fallback);
static inline void asb_ring_configure(asb_core_t *c, asb_ring_prop_fn prop, int extra_mb,
                                      int channels, uint32_t rate, int fmt_ok) {
    int f[ASB_EQ_BANDS], q[ASB_EQ_BANDS], g[ASB_EQ_BANDS];
    int active = 0;
    extra_mb = asb_core_clamp(extra_mb, 0, ASB_RING_EXTRA_MAX_MB);
    if (extra_mb > 0) active = 1;
    for (int b = 0; b < ASB_EQ_BANDS; b++) {
        char leaf[48];
        snprintf(leaf, sizeof(leaf), "spk_eq_b%d_f", b);
        f[b] = prop(leaf, b == 0 ? 100 : (b == 1 ? 1000 : 8000));
        snprintf(leaf, sizeof(leaf), "spk_eq_b%d_q_x100", b);
        q[b] = prop(leaf, 100);
        snprintf(leaf, sizeof(leaf), "spk_eq_b%d_gain_mb", b);
        g[b] = prop(leaf, 0);
        if (g[b] != 0) active = 1;
    }
    /* Density: only together with the speaker EQ or an extra gain (the role is on at all). */
    int body = prop("ring_body", 0) == 1 && active;
    c->unity_ok = active;
    asb_core_configure_ex(c, active, extra_mb, prop("ceiling_mb", -15), /*comp=*/body,
                          body ? ASB_RING_BODY_RATIO_X10 : 60,
                          body ? ASB_RING_BODY_THRESH_MB : -2400,
                          channels, rate, fmt_ok, /*softclip=*/0, 300);
    c->unity_ok = 0;
    asb_core_set_rumble(c, prop("rumble_hz", 0), rate);
    asb_core_set_bass(c, 0, rate);
    asb_core_set_voice(c, 0, rate);
    asb_core_set_clarity(c, 0, rate);
    asb_core_set_width(c, 0, rate);
    asb_core_set_advanced(c, prop("true_peak", 1), prop("lookahead_ms", 5), prop("dc_protect", 1), rate);
    for (int b = 0; b < ASB_EQ_BANDS; b++) asb_core_set_eq(c, b, f[b], q[b], g[b], rate);
}

#endif /* ASB_DSP_CORE_H */
