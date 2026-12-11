// asb_effect_aidl.cpp — AutoSystemBoost loudness DSP as an AIDL audio effect.
//
// Modelled directly on AOSP's own Loudness Enhancer effect
// (hardware/interfaces/audio/aidl/default/loudnessEnhancer). It inherits the
// EffectImpl base class from libaudioaidlcommon, which already implements the whole
// IEffect contract — FMQ setup, the processing thread, open/close/command, the state
// machine and parameter plumbing. The previous hand-rolled BnEffect reimplemented all
// of that by hand and audioserver rejected it with "could not create effect ...
// status: -22" (EINVAL): the descriptor carried no Capability, and the manual FMQ /
// state handling did not match what AudioFlinger expects.
//
// A subclass of EffectImpl only provides: a Context (realtime state), getDescriptor(),
// createContext()/releaseContext(), getEffectName(), the parameter getters/setters,
// and effectProcessImpl() — the math, forwarded to the shared asb_dsp_core.h (identical
// to the legacy effect).
//
// type UUID = standard Loudness Enhancer (fe3199be-...), so the framework treats this
// as a loudness enhancer and applies it to the music stream; impl UUID (a5b10001-...)
// is ours. Build with soong (see Android.bp).
//
// BUILD NOTE: the exact spelling of a few AIDL helpers (MAKE_RANGE, the EffectContext
// ctor, the LoudnessEnhancer tags, getChannelCount) can vary by platform version. If
// the compiler flags one, check it against the loudnessEnhancer effect in *your* AOSP
// tree — this file mirrors that structure.

#include <atomic>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include <android-base/logging.h>
// NOT <system/audio_effects/effect_uuid.h>.
//
// That header is a lookup table of the UUIDs of AOSP's OWN effects, and it names every
// one the current tree knows about - including EFFECT_TYPE_UUID_ERASER, added in effect
// interface V3. Including it against V2 fails to compile on a member we never touch: our
// type and implementation UUIDs are declared right here in this file, as kAsbTypeUuid and
// kAsbImplUuid, and nothing in this translation unit referenced the header at all.
//
// Dropping it is not a V2 workaround - it removes a dependency that was never used, so
// the V3 build is byte-identical either way.
#include <sys/system_properties.h>

#include "effect-impl/EffectImpl.h"
#include "effect-impl/EffectContext.h"
#include "effect-impl/EffectTypes.h"

#include "asb_dsp_core.h"

namespace aidl::android::hardware::audio::effect {

using ::aidl::android::media::audio::common::AudioUuid;

// ---- UUIDs -----------------------------------------------------------------
// Impl UUID: unique to ASB. Must equal <effect uuid=...> in audio_effects_config.xml.
static const AudioUuid kAsbImplUuid = {static_cast<int32_t>(0xa5b10001),
                                       0x7e55, 0x4c60, 0x9f21,
                                       {0x41, 0x53, 0x42, 0x44, 0x53, 0x50}};
// Ringtone impl UUID (test43): the same library registered a second time, as
// <effect name="asb_loudness_ring"> in audio_effects_config.xml. Node bytes "ASBDSR"; the prefix
// stays a5b10001-7e55-4c60-9f21- so the dump parsers count both instances as ASB.
//
// test44: the attach daemon registers it as the audio policy's default effect for the ringtone
// stream (AudioEffect::addStreamDefaultEffect, usage NOTIFICATION_RINGTONE). The policy then
// creates it on each ringtone track's own audio session when that track starts. The test43
// placement - AUDIO_SESSION_OUTPUT_STAGE of the primary output - is refused on every phone whose
// primary output runs a fast mixer (AudioOut_D on the OnePlus 15: PRIMARY|FAST): AudioFlinger's
// checkEffectCompatibility_l takes only hardware-tunnelled effects there, whatever the type, and
// session 0 is held by the music instance. A track session is a "non fast track" session, which
// takes any software effect. The policy accepts only INSERT effects as stream defaults, so the
// descriptor is INSERT now; and since nobody holds a handle to those instances, they configure
// themselves from the ringtone properties (ring_gain_mb, ring_eq) when created.
static const AudioUuid kAsbRingImplUuid = {static_cast<int32_t>(0xa5b10001),
                                           0x7e55, 0x4c60, 0x9f21,
                                           {0x41, 0x53, 0x42, 0x44, 0x53, 0x52}};
// Type UUID: the standard Loudness Enhancer type (matches <effect type=...>).
static const AudioUuid kAsbTypeUuid = {static_cast<int32_t>(0xfe3199be),
                                       0xaed0, 0x413f, 0x87bb,
                                       {0x11, 0x26, 0x0e, 0xb6, 0x3c, 0xf1}};

static int asb_prop_int(const char* key, int def) {
    char buf[PROP_VALUE_MAX];
    if (__system_property_get(key, buf) <= 0) return def;
    char* end = nullptr;
    long v = strtol(buf, &end, 10);
    return end == buf ? def : (int)v;
}

// Read one DSP tunable, preferring the vendor-namespace copy.
//
// The effect lives in the vendor HAL process, while the module writes persist.asb.dsp.*
// with resetprop - those land in the default_prop SELinux context, which a vendor domain
// generally cannot read (confirmed on device: getprop -Z reported default_prop). Properties
// under the vendor namespace are the ones vendor code is meant to read, so the module now
// writes both names and this prefers the readable one, falling back to the legacy name so
// an older install keeps working.
static int asb_dsp_prop(const char* leaf, int def) {
    char key[128];
    snprintf(key, sizeof(key), "persist.vendor.asb.dsp.%s", leaf);
    char buf[PROP_VALUE_MAX];
    if (__system_property_get(key, buf) > 0) {
        char* end = nullptr;
        long v = strtol(buf, &end, 10);
        if (end != buf) return (int)v;
    }
    snprintf(key, sizeof(key), "persist.asb.dsp.%s", leaf);
    return asb_prop_int(key, def);
}

// ---- Context: holds the realtime DSP state ---------------------------------
class AsbLoudnessContext final : public EffectContext {
  public:
    AsbLoudnessContext(int statusDepth, const Parameter::Common& common, bool ringDesc)
        : EffectContext(statusDepth, common), mRingDesc(ringDesc) {
        asb_core_reset(&mCore);
        reload(common);
    }

    // (Re)load tunables from the persist.asb.dsp.* props the WebUI writes.
    void reload(const Parameter::Common& common) {
        mCommon = common;
        applyDefault();
    }

    // What an instance runs with until a value is pushed over binder. The ringtone registration
    // (test44) is created by the audio policy on a ringtone track's session and nobody pushes
    // it anything, so it takes the ringtone role from the properties: enable, ring_gain_mb and
    // ring_eq, the same values the attach daemon would send as a tag. DSP off, or neither extra
    // gain nor the speaker EQ chosen: a pass-through ringtone instance (a registration left
    // behind by a daemon that was killed costs one copy per buffer, nothing audible).
    void applyDefault() {
        if (!mRingDesc) { applyTunables(/*gainOverrideMb=*/-1); return; }
        int extra = asb_core_clamp(asb_dsp_prop("ring_gain_mb", 0), 0, ASB_RING_EXTRA_MAX_MB);
        const bool on = asb_dsp_prop("enable", 0) == 1 && (extra > 0 || asb_dsp_prop("ring_eq", 0) == 1);
        applyTunables(asb_ring_tag(on ? extra : 0));
        if (!on) {
            mCore.bypass = 1;
            LOG(WARNING) << "ASB ring role: from properties, off (pass-through)";
        }
    }

    // gainOverrideMb >= 0 means "use this gain instead of the property" - that is the path
    // taken when the attach daemon pushes the gain over binder. It matters because the
    // effect runs inside the vendor HAL process (audiohalservice.qti) while the
    // persist.asb.dsp.* properties are written by the module with resetprop, i.e. they land
    // in the default_prop context. A vendor domain that cannot read that context gets the
    // defaults instead - enable=0, gain=0 - which configures the core as bypass and makes a
    // fully attached, ACTIVE, non-suspended effect pass audio through untouched.
    void applyTunables(int gainOverrideMb) {
        int rate = mCommon.input.base.sampleRate > 0 ? mCommon.input.base.sampleRate : 48000;
        int ch = ::aidl::android::hardware::audio::common::getChannelCount(
                mCommon.input.base.channelMask);
        if (ch <= 0) ch = 2;
        // Issue #29: a ringtone tag from the attach daemon puts this instance in the
        // ringtone role - the loudspeaker's own EQ plus at most +6 dB (asb_dsp_core.h).
        int ringExtra = 0;
        mRingRole = gainOverrideMb >= 0 && asb_ring_untag(gainOverrideMb, &ringExtra);
        if (mRingRole) {
            asb_ring_configure(&mCore, asb_dsp_prop, ringExtra, ch, (uint32_t)rate, /*fmt_ok=*/1);
            evaluateDevice();
            LOG(WARNING) << "ASB ring role: extra_mb=" << ringExtra << " eq_mask=" << mCore.eq_mask
                         << " body=" << mCore.comp_on
                         << " bypass=" << mCore.bypass << " speaker_only=" << mSpeakerOnly
                         << " dev_known=" << mDeviceKnown << " mode=" << mMode
                         << " allowed=" << mDeviceAllowed << " rate=" << rate << " ch=" << ch;
            mGainMb = ringExtra;
            return;
        }
        int enable = asb_dsp_prop("enable", 0);
        int gain   = asb_dsp_prop("gain_mb", 0);
        int ceil   = asb_dsp_prop("ceiling_mb", -15);
        /* Output routing: "all" (default) or a +-separated subset of speaker/wired/bt.
         *
         * The descriptor tells us which device this instance was created for, so the
         * filter is a string match rather than a guess. An unrecognised value falls back
         * to "all" - a routing typo must not silently disable the effect everywhere.
         */
        char outs[64] = {0};
        if (__system_property_get("persist.asb.dsp.outputs", outs) <= 0) outs[0] = '\0';
        setOutputFilter(outs);
        int comp   = asb_dsp_prop("comp", 1);
        int ratio  = asb_dsp_prop("comp_ratio_x10", 60);
        int thresh = asb_dsp_prop("comp_thresh_mb", -2400);
        int soft   = asb_dsp_prop("softclip", 0);
        int post   = asb_dsp_prop("postgain_x100", 300);
        int bass   = asb_dsp_prop("bass_db", 0);
        int voice  = asb_dsp_prop("voice", 0);
        int width  = asb_dsp_prop("width", 0);
        int clarity = asb_dsp_prop("clarity", 0);
        int rumble = asb_dsp_prop("rumble_hz", 0);
        int true_peak = asb_dsp_prop("true_peak", 1);
        int lookahead = asb_dsp_prop("lookahead_ms", 5);
        int dc_protect = asb_dsp_prop("dc_protect", 1);
        if (gainOverrideMb >= 0) {
            gain = gainOverrideMb;
            if (gain > 0) enable = 1;
        }
        LOG(WARNING) << "ASB configure: enable=" << enable << " gain_mb=" << gain
                     << " ceiling_mb=" << ceil << " comp=" << comp << " ratio=" << ratio
                     << " thresh_mb=" << thresh << " softclip=" << soft
                     << " postgain_x100=" << post << " bass_db=" << bass
                     << " voice=" << voice << " stereo_width=" << width
                     << " clarity=" << clarity << " rumble_hz=" << rumble
                     << " true_peak=" << true_peak << " lookahead_ms=" << lookahead
                     << " dc_protect=" << dc_protect << " rate=" << rate << " ch=" << ch
                     << (gainOverrideMb >= 0 ? " (gain from parameter)" : " (gain from property)");
        asb_core_configure_ex(&mCore, enable, gain, ceil, comp, ratio, thresh, ch,
                              (uint32_t)rate, /*fmt_ok=*/1, soft, post);
        // After configure: it is what sets the channel count the shelf needs.
        asb_core_set_rumble(&mCore, rumble, (uint32_t)rate);
        asb_core_set_bass(&mCore, bass, (uint32_t)rate);
        asb_core_set_voice(&mCore, voice, (uint32_t)rate);
        asb_core_set_clarity(&mCore, clarity, (uint32_t)rate);
        asb_core_set_width(&mCore, width, (uint32_t)rate);
        asb_core_set_advanced(&mCore, true_peak, lookahead, dc_protect, (uint32_t)rate);
        for (int b = 0; b < ASB_EQ_BANDS; b++) {
            char leaf[48];
            snprintf(leaf, sizeof(leaf), "eq_b%d_f", b);
            int f = asb_dsp_prop(leaf, b == 0 ? 100 : (b == 1 ? 1000 : 8000));
            snprintf(leaf, sizeof(leaf), "eq_b%d_q_x100", b);
            int q = asb_dsp_prop(leaf, 100);
            snprintf(leaf, sizeof(leaf), "eq_b%d_gain_mb", b);
            int db = asb_dsp_prop(leaf, 0);
            asb_core_set_eq(&mCore, b, f, q, db, (uint32_t)rate);
        }
        mGainMb = gain;
    }

    RetCode setGainMb(int gainMb) {
        std::lock_guard<std::mutex> lg(mCoreLock);
        mPushedGainMb = gainMb;
        applyTunables(gainMb);
        return RetCode::SUCCESS;
    }
    int getGainMb() const { return mGainMb; }

    /* The stream format can change under a live instance (fix139).
     *
     * The framework hands a new Parameter::Common when the effect moves to another output
     * thread or the thread changes rate/channels - a hi-fi output switching 48 -> 96 kHz,
     * the global chain following music to a different output. The instance kept the format
     * it was created with: the bass shelf, the voice bands and every time constant stayed
     * computed for the old rate (at 96 kHz the 90 Hz shelf sits at 180 Hz), and a channel
     * count change would walk the frames with the wrong stride. The legacy effect re-reads
     * everything on EFFECT_CMD_SET_CONFIG; this is the same thing for AIDL.
     *
     * Queued here (binder thread) and applied at the top of the next process() call, on the
     * audio thread itself, so the core is never rewritten under a running buffer. */
    void queueCommon(const Parameter::Common& common) {
        std::lock_guard<std::mutex> lg(mPendingLock);
        mPendingCommon = common;
        mCommonPending.store(true, std::memory_order_release);
    }

    IEffect::Status process(float* in, float* out, int samples) {
        IEffect::Status s{STATUS_INVALID_OPERATION, 0, 0};
        if (in == nullptr || out == nullptr || samples <= 0) return s;
        // A settings push is rewriting the core this instant: pass this one buffer through
        // instead of waiting on the audio thread (fix139).
        std::unique_lock<std::mutex> core(mCoreLock, std::try_to_lock);
        if (!core.owns_lock()) {
            if (in != out) memcpy(out, in, sizeof(float) * (size_t)samples);
            s.status = STATUS_OK;
            s.fmqConsumed = samples;
            s.fmqProduced = samples;
            return s;
        }
        if (mCommonPending.load(std::memory_order_acquire)) applyPendingCommonLocked();
        int ch = mCore.channels > 0 ? mCore.channels : 2;
        size_t frames = (size_t)samples / (size_t)ch;
        // Rate-limited proof of life. Attaching an effect and processing audio through it
        // are different things: without this trace there is no way to tell whether the
        // framework routes any audio to us at all (no lines = never called, e.g. the stream
        // is compress-offloaded or the session-0 chain is suspended), whether we are called
        // but bypassed (bypass=1, props not visible in the HAL process), or whether we do
        // amplify and the gain is undone further down the chain (outPeak > inPeak yet no
        // audible change). Every 500th buffer keeps this to a few lines per second.
        // Three lines right after creation (enough to see bypass/gain), then one a minute.
        // Every 500th buffer was a logcat write every ~5 s for the whole of every playback -
        // a logd wake-up each time, in the one process that must never be late.
        const unsigned long _n = mCalls++;
        const bool trace = (_n < 1500) ? ((_n % 500) == 0) : ((_n % 6000) == 0);
        float inPeak = 0.0f;
        if (trace) {
            for (int i = 0; i < samples; i++) { float a = fabsf(in[i]); if (a > inPeak) inPeak = a; }
        }
        /* Not our output: copy through untouched.
         *
         * This is the line that was missing. Without it the filter was read, stored and
         * ignored, so selecting "bt" still processed the speaker - the exact symptom
         * reported. Treated the same as bypass rather than as an error: the stream must
         * keep flowing, we simply have no business changing it. */
        if (!mDeviceAllowed) {
            if (in != out) memcpy(out, in, sizeof(float) * (size_t)samples);
            // DSP plan D7: when this output is allowed again the processing fades back in
            // from the signal the listener heard here, instead of arriving at full gain.
            asb_core_mark_dry(&mCore);
        } else if (mCore.bypass) {
            if (in != out) memcpy(out, in, sizeof(float) * (size_t)samples);
        } else {
            asb_core_process_f32(&mCore, in, out, frames, /*accumulate=*/0);
        }
        if (trace) {
            float outPeak = 0.0f;
            for (int i = 0; i < samples; i++) { float a = fabsf(out[i]); if (a > outPeak) outPeak = a; }
            LOG(WARNING) << "ASB process: n=" << mCalls << " samples=" << samples << " ch=" << ch
                         << " bypass=" << mCore.bypass << " gain=" << mCore.gain
                         << " inPeak=" << inPeak << " outPeak=" << outPeak
                         << " tp=" << mCore.tp_on << " la_frames=" << mCore.la_frames
                         << " la_fallback=" << mCore.la_fallback << " eq_mask=" << mCore.eq_mask
                         << " dc=" << mCore.dc_on << " limited_frames=" << mCore.limited_frames
                         << " max_detected_peak=" << mCore.max_detected_peak
                         << " allowed=" << mDeviceAllowed << " dev_known=" << mDeviceKnown
                         << " bt=" << mIsBluetooth << " ring=" << mRingRole
                         << " filter=" << (mOutFilter[0] ? mOutFilter : "all");
        }
        s.status = STATUS_OK;
        s.fmqConsumed = samples;
        s.fmqProduced = samples;
        return s;
    }

  public:
    /* Public because the effect object calls it from setParameter - it lived in the
     * private block and the build said so. Grouped with process() rather than with the
     * private helpers, since both are part of what the effect class drives. */
    /* Called whenever the framework re-routes this session. Devices is a list because a
     * stream can be duplicated to several outputs; if any of them is allowed we process,
     * since silently dropping the effect on a duplicated stream would look like the
     * setting failing. */
    void setDevices(const std::vector<::aidl::android::media::audio::common::AudioDeviceDescription>& devs) {
        mIsBluetooth = false;
        mDeviceKnown = !devs.empty();
        // The ringtone role (issue #29) processes the built-in loudspeaker only: every device
        // of the output has to be it. The earpiece, a headset or any Bluetooth link is not.
        mSpeakerOnly = !devs.empty();
        for (const auto& d : devs) {
            const bool spk = (d.type == ::aidl::android::media::audio::common::AudioDeviceType::OUT_SPEAKER ||
                              d.type == ::aidl::android::media::audio::common::AudioDeviceType::OUT_SPEAKER_SAFE) &&
                             d.connection.empty();
            if (!spk) mSpeakerOnly = false;
        }
        for (const auto& d : devs) {
            /* AudioDeviceDescription has .type (the enum) and .connection (a string).
             * The first version wrote d.type.type, treating .type as a struct - it is the
             * enum itself, which is why the compiler said "not a structure or union". */
            mDeviceType = d.type;
            const auto& c = d.connection;
            if (c == "bt-a2dp" || c == "bt-le" || c == "bt-sco") { mIsBluetooth = true; break; }
        }
        evaluateDevice();
        // 05.12 report: +30 dB applied, effect ACTIVE on the music's mixer, nothing audible
        // with outputs=bt. Which device the framework names here decides the output filter,
        // and nothing showed it.
        LOG(WARNING) << "ASB device: count=" << devs.size() << " type=" << static_cast<int>(mDeviceType)
                     << " connection=" << (devs.empty() ? std::string("-") : devs.front().connection)
                     << " bt=" << mIsBluetooth << " speaker_only=" << mSpeakerOnly
                     << " ring=" << mRingRole << " allowed=" << mDeviceAllowed
                     << " filter=" << (mOutFilter[0] ? mOutFilter : "all");
    }

    // The audio mode (normal, ringtone, call, VoIP...), sent because the descriptor asks for
    // it. Only the ringtone role reads it: no processing at all during a call (issue #29).
    void setMode(int mode) {
        mMode = mode;
        evaluateDevice();
        LOG(WARNING) << "ASB mode: " << mode << " ring=" << mRingRole << " allowed=" << mDeviceAllowed;
    }


  private:
    asb_core_t mCore{};
    Parameter::Common mCommon{};
    // fix139: settings pushes and format changes against the audio thread.
    std::mutex mCoreLock;
    std::mutex mPendingLock;
    std::atomic<bool> mCommonPending{false};
    Parameter::Common mPendingCommon{};
    int mPushedGainMb = -1;   // the gain last pushed over binder, -1 = take the property

    // Called with mCoreLock held, from process().
    void applyPendingCommonLocked() {
        Parameter::Common next;
        {
            std::lock_guard<std::mutex> lg(mPendingLock);
            next = mPendingCommon;
            mCommonPending.store(false, std::memory_order_relaxed);
        }
        const bool changed = next.input.base.sampleRate != mCommon.input.base.sampleRate ||
                             !(next.input.base.channelMask == mCommon.input.base.channelMask);
        mCommon = next;
        if (!changed) return;
        LOG(WARNING) << "ASB reconfigure: stream format changed - rate="
                     << mCommon.input.base.sampleRate;
        // As the legacy effect does on EFFECT_CMD_SET_CONFIG: envelopes start over.
        asb_core_reset(&mCore);
        if (mPushedGainMb >= 0) applyTunables(mPushedGainMb);
        else applyDefault();
    }

    /* Output routing state.
     *
     * Reading persist.asb.dsp.outputs was not enough on its own - the value was fetched
     * and then never consulted, so "bt" and "speaker" produced identical loudness on the
     * speaker. Reported from the device, and correct: nothing downstream looked at it.
     *
     * The device this instance drives arrives through Parameter::deviceDescription, which
     * the framework sets when the effect is attached and again on every route change. It
     * is not part of Parameter::Common, which is why the first attempt had nothing to
     * match against.
     */
    char mOutFilter[64] = {0};
    bool mDeviceAllowed = true;
    /* Has the framework ever told us which output this instance drives?
     *
     * This is the difference between "the route is speaker" and "we have not been told
     * the route". The first version could not tell them apart: mDeviceType started at
     * OUT_SPEAKER and mDeviceAllowed at true, so an instance that never received a
     * deviceDescription processed everything - which is exactly what "outputs=bt" looked
     * like on the loudspeaker. Reported as: filter set to bt, speaker volume still moves
     * with the gain slider.
     *
     * Not every framework path sends deviceDescription to an effect on the global mix,
     * and assuming it does is what made the filter a no-op there. */
    bool mDeviceKnown = false;

    void setOutputFilter(const char *f) {
        if (!f || !*f || !strcmp(f, "all")) { mOutFilter[0] = '\0'; mDeviceAllowed = true; return; }
        strncpy(mOutFilter, f, sizeof(mOutFilter) - 1);
        mOutFilter[sizeof(mOutFilter) - 1] = '\0';
        evaluateDevice();
    }

    /* Map the current device to one of the three names the setting uses, then look for
     * that name in the filter. Substring matching is safe here because the three tokens
     * share no prefix: speaker, wired, bt. */
    void evaluateDevice() {
        // Ringtone role: the media output filter is not this instance's business; the device
        // and the mode are (asb_dsp_core.h). Not told yet means not processed.
        if (mRingRole) {
            mDeviceAllowed = mDeviceKnown && mSpeakerOnly && asb_ring_mode_ok(mMode);
            return;
        }
        if (!mOutFilter[0]) { mDeviceAllowed = true; return; }
        /* Filter set but route unknown: fall back to the property the framework does
         * expose. Doing nothing here is what let the effect process the speaker while
         * set to bt - a filter that silently gives up is worse than no filter, because
         * the UI keeps claiming it is in force. */
        if (!mDeviceKnown) {
            char live[64] = {0};
            if (__system_property_get("persist.asb.dsp.route", live) > 0 && live[0]) {
                mDeviceAllowed = (strstr(mOutFilter, live) != nullptr);
            } else {
                /* No route information at all. Process only when the filter names every
                 * output we could plausibly be on - i.e. behave as though the user had
                 * chosen "all" - rather than assuming permission. */
                mDeviceAllowed = (strstr(mOutFilter, "speaker") != nullptr &&
                                  strstr(mOutFilter, "wired")   != nullptr &&
                                  strstr(mOutFilter, "bt")      != nullptr);
            }
            return;
        }
        const char *want = nullptr;
        switch (mDeviceType) {
            case ::aidl::android::media::audio::common::AudioDeviceType::OUT_SPEAKER:
            case ::aidl::android::media::audio::common::AudioDeviceType::OUT_SPEAKER_EARPIECE:
            case ::aidl::android::media::audio::common::AudioDeviceType::OUT_SPEAKER_SAFE:
                want = "speaker"; break;
            case ::aidl::android::media::audio::common::AudioDeviceType::OUT_HEADPHONE:
            case ::aidl::android::media::audio::common::AudioDeviceType::OUT_HEADSET:
                /* USB DACs and the 3.5 mm jack both land here; the connection tells them
                 * apart, but the setting treats them as one - a user picking "USB" means
                 * "the thing I plugged in", not a bus. */
                want = "wired"; break;
            default:
                /* Bluetooth arrives as headset/headphone with a BT connection, handled
                 * above by connection; anything genuinely unknown is left processed
                 * rather than silently skipped - failing open keeps audio working. */
                want = nullptr; break;
        }
        if (mIsBluetooth) want = "bt";
        if (!want) { mDeviceAllowed = true; return; }
        mDeviceAllowed = (strstr(mOutFilter, want) != nullptr);
    }

    ::aidl::android::media::audio::common::AudioDeviceType mDeviceType =
        ::aidl::android::media::audio::common::AudioDeviceType::OUT_SPEAKER;
    bool mIsBluetooth = false;
    bool mSpeakerOnly = false;
    bool mRingRole = false;
    bool mRingDesc = false;   // created as the ringtone registration (kAsbRingImplUuid)
    int mMode = -1;
    int mGainMb = 0;
    unsigned long mCalls = 0;
};

// ---- Effect: thin EffectImpl subclass --------------------------------------
class AsbLoudnessEffect final : public EffectImpl {
  public:
    AsbLoudnessEffect() = default;
    explicit AsbLoudnessEffect(bool ringDesc) : mRingDesc(ringDesc) {}
    ~AsbLoudnessEffect() override { cleanUp(); }

    ndk::ScopedAStatus getDescriptor(Descriptor* _aidl_return) override {
        *_aidl_return = mRingDesc ? kRingDescriptor : kDescriptor;
        return ndk::ScopedAStatus::ok();
    }

    /* The framework hands us the route here, at attach and on every device change.
     *
     * setParameter is the only hook needed: EffectImpl::setParameterCommon takes a
     * `const Parameter&`, not a `Parameter::Common&`, so the override I first wrote had a
     * different signature and merely hid the base method - the compiler caught it as
     * "non-virtual member function marked override". Everything routing-related arrives
     * through the deviceDescription tag below anyway. */
    ndk::ScopedAStatus setParameter(const Parameter& param) override {
        auto st = EffectImpl::setParameter(param);
        if (mContext && param.getTag() == Parameter::deviceDescription) {
            mContext->setDevices(param.get<Parameter::deviceDescription>());
        }
        if (mContext && param.getTag() == Parameter::mode) {
            mContext->setMode(static_cast<int>(param.get<Parameter::mode>()));
        }
        // A new stream format for this instance (fix139): applied on the audio thread.
        if (st.isOk() && mContext && param.getTag() == Parameter::common) {
            mContext->queueCommon(param.get<Parameter::common>());
        }
        return st;
    }

    ndk::ScopedAStatus setParameterSpecific(const Parameter::Specific& specific) override {
        if (specific.getTag() != Parameter::Specific::loudnessEnhancer)
            return ndk::ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        if (!mContext) return ndk::ScopedAStatus::fromExceptionCode(EX_NULL_POINTER);
        auto& le = specific.get<Parameter::Specific::loudnessEnhancer>();
        if (le.getTag() == LoudnessEnhancer::gainMb)
            mContext->setGainMb(le.get<LoudnessEnhancer::gainMb>());
        return ndk::ScopedAStatus::ok();
    }

    ndk::ScopedAStatus getParameterSpecific(const Parameter::Id& id,
                                            Parameter::Specific* specific) override {
        if (id.getTag() != Parameter::Id::loudnessEnhancerTag)
            return ndk::ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        if (!mContext) return ndk::ScopedAStatus::fromExceptionCode(EX_NULL_POINTER);
        LoudnessEnhancer le;
        le.set<LoudnessEnhancer::gainMb>(mContext->getGainMb());
        specific->set<Parameter::Specific::loudnessEnhancer>(le);
        return ndk::ScopedAStatus::ok();
    }

    std::shared_ptr<EffectContext> createContext(const Parameter::Common& common) override {
        if (mContext) return mContext;
        mContext = std::make_shared<AsbLoudnessContext>(1 /*statusFmqDepth*/, common, mRingDesc);
        return mContext;
    }

    RetCode releaseContext() override {
        if (mContext) mContext.reset();
        return RetCode::SUCCESS;
    }

    std::string getEffectName() override { return "ASB Loudness"; }

    IEffect::Status effectProcessImpl(float* in, float* out, int samples) override {
        IEffect::Status s{STATUS_NOT_ENOUGH_DATA, 0, 0};
        if (!mContext) return s;
        return mContext->process(in, out, samples);
    }

  private:
    std::shared_ptr<AsbLoudnessContext> mContext;

    // Capability MUST be present or AudioFlinger rejects the effect with -22.
    static const std::vector<Range::LoudnessEnhancerRange> kRanges;
    static const Capability kCapability;
    static const Descriptor kDescriptor;
    static const Descriptor kRingDescriptor;
    static Descriptor makeDescriptor();
    static Descriptor makeRingDescriptor();
    bool mRingDesc = false;
};

const std::vector<Range::LoudnessEnhancerRange> AsbLoudnessEffect::kRanges = {
        MAKE_RANGE(LoudnessEnhancer, gainMb, 0, ASB_GAIN_MB_MAX)};

const Capability AsbLoudnessEffect::kCapability = {
        .range = Range::make<Range::loudnessEnhancer>(AsbLoudnessEffect::kRanges)};

// Issue #29: the framework sends an effect its output devices and the audio mode only when
// the descriptor asks for them, and the ringtone role needs both (loudspeaker only, never in a
// call). Set after the initializer so the designated fields keep their declaration order.
// The implementor names the ringtone role for the attach daemon (asb_dsp_core.h).
Descriptor AsbLoudnessEffect::makeDescriptor() {
    Descriptor d = {
        .common = {.id = {.type = kAsbTypeUuid, .uuid = kAsbImplUuid, .proxy = std::nullopt},
                   // INSERT effect placed first in the chain, volume-control aware.
                   // NOT POST_PROC — that flag combination is invalid for this type.
                   .flags = {.type = Flags::Type::INSERT,
                             .insert = Flags::Insert::FIRST,
                             .volume = Flags::Volume::CTRL},
                   .name = "ASB Loudness",
                   .implementor = ASB_RING_IMPLEMENTOR},
        .capability = AsbLoudnessEffect::kCapability};
    d.common.flags.deviceIndication = true;
    d.common.flags.audioModeIndication = true;
    return d;
}
const Descriptor AsbLoudnessEffect::kDescriptor = AsbLoudnessEffect::makeDescriptor();

// The ringtone registration (test44): INSERT, because the audio policy takes only insert effects
// as stream defaults (AudioPolicyEffects::addStreamDefaultEffect). No volume control: the
// ringtone track keeps its own volume, this instance never answers for it.
Descriptor AsbLoudnessEffect::makeRingDescriptor() {
    Descriptor d = makeDescriptor();
    d.common.id.uuid = kAsbRingImplUuid;
    d.common.flags.volume = Flags::Volume::NONE;
    d.common.name = "ASB Loudness ring";
    return d;
}
const Descriptor AsbLoudnessEffect::kRingDescriptor = AsbLoudnessEffect::makeRingDescriptor();

}  // namespace aidl::android::hardware::audio::effect

// ---- Factory ABI audioserver dlsym's ---------------------------------------
using ::aidl::android::hardware::audio::effect::AsbLoudnessEffect;
using ::aidl::android::hardware::audio::effect::Descriptor;
using ::aidl::android::hardware::audio::effect::IEffect;
using ::aidl::android::hardware::audio::effect::kAsbImplUuid;
using ::aidl::android::hardware::audio::effect::kAsbRingImplUuid;
using ::aidl::android::hardware::audio::effect::kAsbTypeUuid;
using ::aidl::android::media::audio::common::AudioUuid;

// Render a uuid for the log so we can see exactly what the vendor factory probes with.
static std::string asbUuidStr(const AudioUuid& u) {
    char b[64];
    std::string s;
    snprintf(b, sizeof(b), "%08x-", (unsigned)u.timeLow);          s += b;
    snprintf(b, sizeof(b), "%04x-", (unsigned)(u.timeMid & 0xffff));        s += b;
    snprintf(b, sizeof(b), "%04x-", (unsigned)(u.timeHiAndVersion & 0xffff)); s += b;
    snprintf(b, sizeof(b), "%04x-", (unsigned)(u.clockSeq & 0xffff));      s += b;
    for (auto n : u.node) { snprintf(b, sizeof(b), "%02x", (unsigned)(n & 0xff)); s += b; }
    // Also dump the raw 32-bit fields. The canonical form masks to 16 bits, so a
    // sign-extended constant (e.g. clockSeq 0xFFFF9F21 instead of 0x00009F21) prints
    // identically to a correct one while comparing unequal - that is precisely how the
    // uuid mismatch stayed invisible in the first round of this diagnostic.
    snprintf(b, sizeof(b), " [raw %08x %08x %08x %08x]", (unsigned)u.timeLow,
             (unsigned)u.timeMid, (unsigned)u.timeHiAndVersion, (unsigned)u.clockSeq);
    s += b;
    return s;
}

extern "C" binder_exception_t createEffect(const AudioUuid* uuid,
                                           std::shared_ptr<IEffect>* instance) {
    if (instance == nullptr) {
        LOG(ERROR) << "ASB createEffect: null instance out-param";
        return EX_NULL_POINTER;
    }
    if (uuid == nullptr) {
        LOG(WARNING) << "ASB createEffect: null uuid, creating anyway";
    } else if (*uuid != kAsbImplUuid && *uuid != kAsbTypeUuid && *uuid != kAsbRingImplUuid) {
        LOG(WARNING) << "ASB createEffect: unexpected uuid " << asbUuidStr(*uuid)
                     << ", creating anyway";
    }
    const bool ring = uuid != nullptr && *uuid == kAsbRingImplUuid;
    LOG(INFO) << "ASB capability: " ASB_GAIN_CAP_MARKER ";" ASB_RAMP_MARKER ";" ASB_ROLE_MARKER
              << ";" ASB_RING_BODY_MARKER
              << (ring ? " (ring stream default)" : "");
    *instance = ndk::SharedRefBase::make<AsbLoudnessEffect>(ring);
    return EX_NONE;
}

extern "C" binder_exception_t queryEffect(const AudioUuid* uuid, Descriptor* desc) {
    // NEVER answer with a failure here unless there is literally nowhere to write the
    // descriptor. AHAL_EffectFactoryQti aborts its ENTIRE enumeration when one library
    // returns an error, and the device is then left with
    //     EffectsFactoryHalAidl with 0 nonProxyEffects and 0 proxyEffects
    // i.e. every effect vanishes - ours and the vendor's alike - after which every
    // AudioEffect::set() fails with -19 (NO_INIT), including the attach daemon's.
    // This library implements one effect (registered twice: music and ringtone), so answering
    // with one of our descriptors whatever uuid we are probed with is harmless and the only
    // safe behaviour.
    if (desc == nullptr) {
        LOG(ERROR) << "ASB queryEffect: null descriptor";
        return EX_ILLEGAL_ARGUMENT;
    }
    if (uuid == nullptr) {
        LOG(WARNING) << "ASB queryEffect: probed with null uuid, answering anyway";
    } else if (*uuid != kAsbImplUuid && *uuid != kAsbTypeUuid && *uuid != kAsbRingImplUuid) {
        LOG(WARNING) << "ASB queryEffect: probed with uuid " << asbUuidStr(*uuid)
                     << ", answering with our descriptor anyway";
    }
    // The ringtone registration gets its POST_PROC descriptor; anything else the music one.
    auto effect = ndk::SharedRefBase::make<AsbLoudnessEffect>(
            uuid != nullptr && *uuid == kAsbRingImplUuid);
    if (!effect->getDescriptor(desc).isOk()) {
        LOG(ERROR) << "ASB queryEffect: getDescriptor failed";
        return EX_ILLEGAL_STATE;
    }
    return EX_NONE;
}

// destroyEffect is intentionally NOT defined here: AOSP's EffectImpl.cpp (linked in
// via :effectCommonFile) already provides the shared destroyEffect factory function.
// Defining our own caused: ld.lld: error: duplicate symbol: destroyEffect.
