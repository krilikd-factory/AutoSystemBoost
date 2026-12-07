// ASB DSP attacher.
//
// WHY THIS EXISTS
// On OxygenOS 16 the framework does not apply the <postprocess> section of
// audio_effects_config.xml at all: AudioPolicyEffects logs
//   "addOutputSessionEffects(): no output processing needed for this stream"
// for EVERY stream, including the stock music_helper entry. Effects on this device are
// attached programmatically by apps through the AudioEffect API instead - ViperFX does it
// from com.llsl.viper4android, OPlus from com.oplus.audio.effectcenter. Confirmed on the
// device: ViperFX has only <library> + <effect> lines and NO <apply> anywhere, yet it sits
// live in audioflinger as "Effect ID 59, UUID 90380da3-...".
//
// ASB ships no Android app, so nothing ever asked the framework to instantiate our effect:
// the library was loaded and the factory listed it (8 -> 9 effects), but no client created
// it. This tiny daemon is that client. It creates the effect on session 0
// (AUDIO_SESSION_OUTPUT_MIX = the global mix, which is where ViperFX and OplusAudioX sit),
// enables it, and stays alive so the effect is not torn down.
//
// It re-checks periodically: audioserver restarts (and our own asb_audio_apply.sh triggers
// one on slider changes) drop all effects, so the daemon re-attaches instead of dying.

#include <dlfcn.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/system_properties.h>

#include <csignal>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <vector>

#include <binder/IPCThreadState.h>
#include <binder/IServiceManager.h>
#include <binder/ProcessState.h>
#include <media/AudioEffect.h>
#include <media/AudioSystem.h>
#include <system/audio_effects/effect_loudnessenhancer.h>
#include <utils/Log.h>
#include <utils/RefBase.h>
#include <android/content/AttributionSourceState.h>

using android::sp;
using android::status_t;
using android::OK;

// Must match kAsbImplUuid / kAsbTypeUuid in asb_effect_aidl.cpp and the uuid/type written
// into audio_effects_config.xml by common/install.sh. Keep all three in sync.
//   impl: a5b10001-7e55-4c60-9f21-415342445350  ("ASBDSP" in the node bytes)
//   type: fe3199be-aed0-413f-87bb-11260eb63cf1  (standard Loudness Enhancer)
static const effect_uuid_t kAsbImplUuid = {
        0xa5b10001, 0x7e55, 0x4c60, 0x9f21, {0x41, 0x53, 0x42, 0x44, 0x53, 0x50}};
static const effect_uuid_t kAsbTypeUuid = {
        0xfe3199be, 0xaed0, 0x413f, 0x87bb, {0x11, 0x26, 0x0e, 0xb6, 0x3c, 0xf1}};

static void logline(const char* fmt, ...) {
    // Plain stdout; the launcher redirects it to /data/adb/asb/dsp_attach.log so the state
    // is inspectable without logcat.
    va_list ap;
    va_start(ap, fmt);
    char ts[32];
    time_t now = time(nullptr);
    struct tm tmv;
    localtime_r(&now, &tmv);
    strftime(ts, sizeof(ts), "%H:%M:%S", &tmv);
    printf("[%s] ", ts);
    vprintf(fmt, ap);
    printf("\n");
    fflush(stdout);
    va_end(ap);
}

// Push the gain into the effect as a standard LoudnessEnhancer parameter.
//
// Why this exists: the effect runs inside the vendor HAL process, while the module writes
// its settings to persist.asb.dsp.* with resetprop. Those land in the default_prop SELinux
// context (confirmed on device with `getprop -Z`), which a vendor domain generally cannot
// read - so the effect saw none of them, configured itself with the built-in defaults
// (enable=0, gain=0) and passed audio through untouched while looking perfectly healthy in
// dumpsys: registered, ACTIVE, enabled, not suspended.
//
// The daemon has no such problem: it runs in the system context and reads the properties
// fine. libaudiohal converts this legacy parameter into the AIDL
// Parameter::Specific::loudnessEnhancer the effect implements, so the value arrives over
// binder and bypasses property visibility entirely.
// Output routing, decided here rather than inside the effect.
//
// The effect runs in the vendor HAL process and cannot reliably read persist.asb.dsp.* -
// the file says so twelve lines up, and it is why the gain travels over binder in the
// first place. The output filter was written as a property read inside the effect, so it
// got an empty string, treated that as "no filter" and processed everything. Rebuilding
// the library did not help because the library was never the part that could not see the
// setting. Reported twice: outputs=bt, speaker still boosted.
//
// This daemon CAN read the properties. So it resolves the filter against the live route
// and pushes gain 0 when the current output is not selected - which the effect already
// understands as "pass through untouched", no new plumbing and nothing to keep in sync.
static int route_allows_dsp(void) {
    char filter[64] = {0};
    if (__system_property_get("persist.asb.dsp.outputs", filter) <= 0 || !filter[0])
        return 1;                       // unset
    if (strcmp(filter, "all") == 0) return 1;

    char route[32] = {0};
    if (__system_property_get("persist.asb.dsp.route", route) <= 0 || !route[0]) {
        // Route unknown: process only if the filter names every output, i.e. behave as
        // "all". Guessing the other way is what produced the reported bug.
        return (strstr(filter, "speaker") && strstr(filter, "wired") && strstr(filter, "bt"))
               ? 1 : 0;
    }
    return strstr(filter, route) != NULL ? 1 : 0;
}

static status_t push_gain(const sp<android::AudioEffect>& fx, int gain_mb) {
    if (fx == nullptr) return android::NO_INIT;
    uint8_t buf[sizeof(effect_param_t) + 2 * sizeof(int32_t)] = {0};
    effect_param_t* p = reinterpret_cast<effect_param_t*>(buf);
    p->psize = sizeof(int32_t);
    p->vsize = sizeof(int32_t);
    int32_t param = LOUDNESS_ENHANCER_PARAM_TARGET_GAIN_MB;
    int32_t value = gain_mb;
    memcpy(p->data, &param, sizeof(param));
    memcpy(p->data + sizeof(param), &value, sizeof(value));
    return fx->setParameter(p);
}

// SIGUSR1 only exists to interrupt the poll sleep so a settings change applies at once.
// A handler must be installed: the default action for SIGUSR1 is to terminate.
// SIGUSR1 interrupts the poll sleep so a settings change applies at once. A handler must
// be installed: the default action for SIGUSR1 is to terminate. The flag also forces a
// push, because the settings that changed may not be the gain.
static volatile sig_atomic_t g_wake = 0;
static void on_wake(int) { g_wake = 1; }

// Signature of every tunable the effect reads besides the gain. The effect re-reads all of
// them whenever a gain parameter arrives, so any change here has to trigger a push too -
// otherwise a postgain or compressor edit is written to the properties and never applied,
// which is exactly what made the saturation slider look dead while the gain slider worked.
static void asb_tunables_sig(char *out, size_t n) {
    char a[PROP_VALUE_MAX] = {0}, b[PROP_VALUE_MAX] = {0}, c[PROP_VALUE_MAX] = {0};
    char d[PROP_VALUE_MAX] = {0}, e[PROP_VALUE_MAX] = {0}, f[PROP_VALUE_MAX] = {0};
    char g[PROP_VALUE_MAX] = {0}, h[PROP_VALUE_MAX] = {0}, w[PROP_VALUE_MAX] = {0};
    char j[PROP_VALUE_MAX] = {0}, r[PROP_VALUE_MAX] = {0};
    __system_property_get("persist.asb.dsp.ceiling_mb", a);
    __system_property_get("persist.asb.dsp.comp", b);
    __system_property_get("persist.asb.dsp.comp_ratio_x10", c);
    __system_property_get("persist.asb.dsp.comp_thresh_mb", d);
    __system_property_get("persist.asb.dsp.softclip", e);
    __system_property_get("persist.asb.dsp.postgain_x100", f);
    __system_property_get("persist.asb.dsp.bass_db", g);
    __system_property_get("persist.asb.dsp.voice", h);   // fix75 voice tone
    __system_property_get("persist.asb.dsp.width", w);   // fix160 stereo width
    __system_property_get("persist.asb.dsp.clarity", j); // fix238 high shelf
    __system_property_get("persist.asb.dsp.rumble_hz", r); // fix238 sub-bass filter
    snprintf(out, n, "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s", a, b, c, d, e, f, g, h, w, j, r);
}

// Ringtone instance (V66 test36, persist.asb.dsp.ring_gain_mb: 0, 300 or 600).
//
// The instance above goes where Android puts global effects: the output that plays music
// (deep buffer, offload, Bluetooth). Ringtones, notifications and system sounds play on the
// primary output, which that instance never sits on, so a second instance is created on the
// primary output by its I/O handle and gets its own gain. It hears everything that plays
// there - ringtone, notifications, system sounds - not the ringtone alone; telling the ringtone
// apart would mean watching the ringer, which this daemon does not do.
//
// Two placements are refused on purpose:
//  - music plays on the primary output at creation time: the music instance already sits there,
//    a second one would add the ring gain to the music (state=music_on_primary, retried on the
//    next wake-up or after five minutes);
//  - no primary output in the policy's list (state=no_primary).
// The audio policy moves every global effect of the old music output when music moves
// (moveEffects), which can carry this instance along with it; asb_dsp_follow.sh sees that in the
// AudioFlinger dump (two ASB effects on one thread, or none on the primary one) and restarts
// this daemon, bounded like any other follow restart.
//
// The state goes to /dev/.asb/dsp_ring for asbdiag, the action screen and the follow look:
//   state=<off|on|music_on_primary|no_primary|no_port_list|create_failed> io=<handle> gain_mb=<n>
static sp<android::AudioEffect> g_ring;
static int g_ring_pushed = -1;
static char g_ring_sig[224] = "";
static time_t g_ring_retry = 0;
static char g_ring_state[128] = "";

static void ring_publish(const char* state, int io, int gain_mb) {
    char line[128];
    snprintf(line, sizeof(line), "state=%s io=%d gain_mb=%d\n", state, io, gain_mb);
    if (strcmp(line, g_ring_state) == 0) return;
    snprintf(g_ring_state, sizeof(g_ring_state), "%s", line);
    mkdir("/dev/.asb", 0755);
    FILE* f = fopen("/dev/.asb/dsp_ring.tmp", "w");
    if (f == nullptr) return;
    fputs(line, f);
    fclose(f);
    rename("/dev/.asb/dsp_ring.tmp", "/dev/.asb/dsp_ring");
    logline("ringtone: %s io=%d gain_mb=%d", state, io, gain_mb);
}

// Policy calls the ringtone instance needs, looked up when they are first used instead of
// linked by name (V66 test37).
//
// Android 17 changed AudioSystem::listAudioPorts from (..., unsigned* num, audio_port_v7*
// ports, unsigned* gen) to (..., std::vector<audio_port_v7>& ports, unsigned* gen). A daemon
// built on the Android 16 tree and linked to the old name does not start at all on an Android 17
// phone: the dynamic linker stops it before main() with "cannot locate symbol", nothing creates
// the music effect, and +30 dB plays as stock audio. That is the 05.12 field log on test35 and
// test36 (OnePlus 15, Android 17): attacher not running, no ringtone state, no tombstone.
//
// Both forms are looked up in libaudioclient at run time, so the daemon links on either
// release, and a phone that has neither only loses the ringtone instance
// (state=no_port_list), never the music one. getOutputForEffect has the same name on both
// releases, and is looked up the same way so the music effect never depends on it either.
// std::vector is the platform's libc++ one (std::__1), the daemon is built against it.
typedef status_t (*ports_ptr_fn)(audio_port_role_t, audio_port_type_t, unsigned int*,
                                 struct audio_port_v7*, unsigned int*);
typedef status_t (*ports_vec_fn)(audio_port_role_t, audio_port_type_t,
                                 std::vector<audio_port_v7>&, unsigned int*);
typedef audio_io_handle_t (*out_for_fx_fn)(const effect_descriptor_t*);
static ports_ptr_fn g_ports_ptr = nullptr;
static ports_vec_fn g_ports_vec = nullptr;
static out_for_fx_fn g_out_for_fx = nullptr;
static int g_policy_syms = 0;   // 0 not looked up yet, 1 looked up

static void policy_syms(void) {
    if (g_policy_syms) return;
    g_policy_syms = 1;
    void* h = dlopen("libaudioclient.so", RTLD_NOW | RTLD_NOLOAD);
    if (h == nullptr) h = dlopen("libaudioclient.so", RTLD_NOW);
    if (h == nullptr) { logline("ringtone: libaudioclient not found: %s", dlerror()); return; }
    g_ports_vec = reinterpret_cast<ports_vec_fn>(dlsym(h,
        "_ZN7android11AudioSystem14listAudioPortsE17audio_port_role_t17audio_port_type_t"
        "RNSt3__16vectorI13audio_port_v7NS3_9allocatorIS5_EEEEPj"));
    g_ports_ptr = reinterpret_cast<ports_ptr_fn>(dlsym(h,
        "_ZN7android11AudioSystem14listAudioPortsE17audio_port_role_t17audio_port_type_t"
        "PjP13audio_port_v7S3_"));
    g_out_for_fx = reinterpret_cast<out_for_fx_fn>(dlsym(h,
        "_ZN7android11AudioSystem18getOutputForEffectEPK19effect_descriptor_s"));
    logline("ringtone: port list %s, output-for-effect %s",
            g_ports_vec ? "vector (Android 17+)" : (g_ports_ptr ? "pointer (Android 16)" : "missing"),
            g_out_for_fx ? "found" : "missing");
}

// The open mix outputs, from whichever listAudioPorts form this release has.
static bool mix_ports(std::vector<audio_port_v7>& ports) {
    unsigned int gen = 0;
    ports.clear();
    if (g_ports_vec != nullptr)
        return g_ports_vec(AUDIO_PORT_ROLE_SOURCE, AUDIO_PORT_TYPE_MIX, ports, &gen) == OK;
    if (g_ports_ptr == nullptr) return false;
    unsigned int num = 0;
    if (g_ports_ptr(AUDIO_PORT_ROLE_SOURCE, AUDIO_PORT_TYPE_MIX, &num, nullptr, &gen) != OK ||
        num == 0)
        return false;
    ports.resize(num);
    if (g_ports_ptr(AUDIO_PORT_ROLE_SOURCE, AUDIO_PORT_TYPE_MIX, &num, ports.data(), &gen) != OK)
        return false;
    if (num < ports.size()) ports.resize(num);
    return true;
}

// The primary output's I/O handle from the policy's list of open outputs: the flag first, the
// mix port name ("primary output" in every audio_policy_configuration.xml seen) second.
static audio_io_handle_t primary_output(void) {
    std::vector<audio_port_v7> ports;
    if (!mix_ports(ports) || ports.empty()) return AUDIO_IO_HANDLE_NONE;
    for (const audio_port_v7& p : ports)
        if (p.active_config.flags.output & AUDIO_OUTPUT_FLAG_PRIMARY) return p.ext.mix.handle;
    for (const audio_port_v7& p : ports)
        if (strstr(p.name, "primary") != nullptr) return p.ext.mix.handle;
    return AUDIO_IO_HANDLE_NONE;
}

static void ring_release(int io) {
    if (g_ring != nullptr) g_ring.clear();
    g_ring_pushed = -1;
    g_ring_sig[0] = 0;
    ring_publish("off", io, 0);
}

// One look per pass of the main loop (no extra timer): keep, create, re-gain or drop the
// ringtone instance.
static void ring_tick(const android::content::AttributionSourceState& as, int woke) {
    char pv[PROP_VALUE_MAX] = {0}, gv[PROP_VALUE_MAX] = {0};
    __system_property_get("persist.asb.dsp.enable", pv);
    __system_property_get("persist.asb.dsp.ring_gain_mb", gv);
    int gain = atoi(gv);
    if (pv[0] != '1' || gain <= 0) { ring_release(0); return; }
    if (gain > 600) gain = 600;

    if (g_ring != nullptr && g_ring->initCheck() != OK) {
        logline("ringtone: effect lost (audioserver restart?) - re-attaching");
        g_ring.clear(); g_ring_pushed = -1; g_ring_sig[0] = 0;
    }
    if (g_ring == nullptr) {
        time_t now = time(nullptr);
        if (!woke && now < g_ring_retry) return;
        g_ring_retry = now + 300;
        policy_syms();
        if ((g_ports_vec == nullptr && g_ports_ptr == nullptr) || g_out_for_fx == nullptr) {
            ring_publish("no_port_list", 0, gain);
            return;
        }
        audio_io_handle_t prim = primary_output();
        if (prim == AUDIO_IO_HANDLE_NONE) { ring_publish("no_primary", 0, gain); return; }
        effect_descriptor_t d = {};
        d.type = kAsbTypeUuid;
        d.uuid = kAsbImplUuid;
        if (g_out_for_fx(&d) == prim) {
            ring_publish("music_on_primary", (int)prim, gain);
            return;
        }
        sp<android::AudioEffect> fresh = sp<android::AudioEffect>::make(as);
        status_t st = fresh->set(&kAsbTypeUuid, &kAsbImplUuid, /*priority=*/0, nullptr, nullptr,
                                 AUDIO_SESSION_OUTPUT_MIX, prim);
        status_t ic = (st == OK) ? fresh->initCheck() : st;
        /* en: setEnabled's own status. A refused setEnabled was published as
         * "create_failed set=0 init=0": both reported steps had passed and the code of the
         * one that refused was lost. It is called, and reported, only once set and
         * initCheck passed. */
        status_t en = OK;
        if (ic == OK) en = fresh->setEnabled(true);
        if (ic != OK || en != OK) {
            /* test37 field: asbdiag saw only "create_failed"; the status codes say which
             * step refused (set: no such effect on that output; initCheck: refused after;
             * en: enabling refused). */
            char why[64];
            if (ic != OK) {
                logline("ringtone: create failed set=%d initCheck=%d", (int)st, (int)ic);
                snprintf(why, sizeof(why), "create_failed set=%d init=%d", (int)st, (int)ic);
            } else {
                logline("ringtone: create failed set=%d initCheck=%d setEnabled=%d", (int)st, (int)ic, (int)en);
                snprintf(why, sizeof(why), "create_failed set=%d init=%d en=%d", (int)st, (int)ic, (int)en);
            }
            ring_publish(why, (int)prim, gain);
            return;
        }
        g_ring = fresh;
        g_ring_retry = 0;
        ring_publish("on", (int)prim, gain);
    }
    char sig[224];
    asb_tunables_sig(sig, sizeof(sig));
    if (woke || gain != g_ring_pushed || strcmp(sig, g_ring_sig) != 0) {
        status_t pg = push_gain(g_ring, gain);
        if (pg == OK) {
            g_ring_pushed = gain;
            snprintf(g_ring_sig, sizeof(g_ring_sig), "%s", sig);
        }
        logline("ringtone: gain=%d (status %d)", gain, (int)pg);
    }
}

int main(int /*argc*/, char** /*argv*/) {
    android::ProcessState::self()->startThreadPool();
    signal(SIGUSR1, on_wake);

    android::content::AttributionSourceState attributionSource;
    attributionSource.packageName = "asb_dsp";
    attributionSource.uid = static_cast<int32_t>(getuid());
    attributionSource.pid = static_cast<int32_t>(getpid());
    attributionSource.token = android::sp<android::BBinder>::make();

    sp<android::AudioEffect> fx;
    int attached = 0;
    int was_on = -1;
    int fails = 0;   // consecutive failures, used to back off
    int pushed_gain = -1;   // gain last handed to the effect over binder
    char pushed_sig[224] = "";  // tunables last handed over, so any edit triggers a push

    for (;;) {
        // One wake-up flag per pass, read once: the ringtone instance and the music instance
        // both act on it.
        int woke = g_wake;
        g_wake = 0;
        // The ringtone instance is looked at AFTER the music instance in every branch below
        // (V66 test40). It used to come first: the 05.12 field log on the build that added it
        // has no ringtone state and no music effect at all, and a ringtone look that stalls or
        // keeps failing must never keep the music effect from being created.

        // Battery: only hold the effect while the DSP is actually on. An attached effect
        // processes every frame during playback AND can push the stream off the hardware
        // compress-offload path onto software decoding, which costs real power. With the
        // slider at 0 there is nothing to process, so we release it completely and the audio
        // path goes back to exactly what it was without the module.
        char pv[PROP_VALUE_MAX] = {0};
        __system_property_get("persist.asb.dsp.enable", pv);
        int want_on = (pv[0] == '1');
        int gain = 0;
        char gv[PROP_VALUE_MAX] = {0};
        __system_property_get("persist.asb.dsp.gain_mb", gv);
        gain = atoi(gv);
        if (gain <= 0) want_on = 0;

        if (want_on != was_on) {
            logline("dsp %s (gain_mb=%d)", want_on ? "enabled" : "disabled", gain);
            was_on = want_on;
        }

        // Route not selected: let go of the effect instead of keeping it attached at gain 0.
        //
        // Gain 0 makes the effect a bit-exact pass-through, but an ENABLED effect on the
        // global mix still counts as non-offloadable for the audio policy, so the stream
        // stays off the DSP offload path and the CPU stays awake for every buffer. With
        // dsp_outputs=speaker and music on Bluetooth with the screen off that is the
        // whole listening session at 90-100% awake for no processing at all. Released,
        // the output can go back to offload; service.sh sends SIGUSR1 on every route
        // change, so the effect is back the moment a selected output is in use.
        int route_ok = route_allows_dsp();
        if (want_on && !route_ok) {
            if (fx != nullptr) {
                logline("released (route not selected)");
                fx.clear(); attached = 0; pushed_gain = -1; pushed_sig[0] = 0;
            }
            ring_tick(attributionSource, woke);
            sleep(60);
            continue;
        }

        if (!want_on) {
            if (fx != nullptr) { logline("releasing effect (dsp off)"); fx.clear(); attached = 0; pushed_gain = -1; pushed_sig[0] = 0; }
            ring_tick(attributionSource, woke);
            // Nothing to maintain - poll lazily. nanosleep uses CLOCK_MONOTONIC, which does
            // not advance while the device is suspended, so this never wakes the SoC by
            // itself; it simply resumes when the device is already awake.
            sleep(60);
            continue;
        }

        // Re-attach whenever the effect is gone: audioserver restarts (including the ones
        // asb_audio_apply.sh fires when the slider moves) tear every effect down.
        bool alive = (fx != nullptr && fx->initCheck() == OK);
        if (!alive) {
            if (attached) logline("effect lost (audioserver restart?) - re-attaching");
            fx.clear();

            sp<android::AudioEffect> next = sp<android::AudioEffect>::make(attributionSource);
            // Pass BOTH type and implementation uuid: the type gets us past the vendor
            // factory's type table (a custom type is silently skipped - the log shows that
            // happening to "audiosphere"), while the uuid pins the instance to OUR effect
            // rather than the stock Loudness Enhancer that shares the type.
            status_t st = next->set(&kAsbTypeUuid,
                                    &kAsbImplUuid,
                                    /*priority=*/0,
                                    /*cbf=*/nullptr,
                                    /*user=*/nullptr,
                                    /*sessionId=*/AUDIO_SESSION_OUTPUT_MIX,
                                    /*io=*/AUDIO_IO_HANDLE_NONE);
            status_t ic = (st == OK) ? next->initCheck() : st;
            if (ic == OK) {
                status_t en = next->setEnabled(true);
                if (en == OK) {
                    fx = next;
                    if (!attached) logline("attached to session 0 and enabled");
                    attached = 1;
                    fails = 0;
                    int _eff_gain = route_allows_dsp() ? gain : 0;
                    status_t pg = push_gain(fx, _eff_gain);
                    logline("pushed gain_mb=%d -> %d", gain, (int)pg);
                    pushed_gain = (pg == OK) ? gain : -1;
                    if (pg == OK) asb_tunables_sig(pushed_sig, sizeof(pushed_sig));
                    else pushed_sig[0] = 0;
                } else {
                    logline("setEnabled failed: %d", (int)en);
                }
            } else {
                if (++fails <= 3 || (fails % 20) == 0)
                    logline("create failed: set=%d initCheck=%d (attempt %d)", (int)st, (int)ic, fails);
                // Back off after repeated failures instead of hammering the audio stack forever.
                // If the effect cannot be created, retrying harder does not help and only adds
                // load (and log spam) while something else is wrong. Note the pace: while no
                // effect is held this loop retries every 2 s (the sleep at the end), not every
                // 30 s as when this limit was written, so ten failures take about 20 s - right
                // after boot, before the audio HAL is ready, that is enough to send the daemon
                // into the 5-minute sleep. A time-based limit is DSP plan D6 (stage 1).
                if (fails >= 10) {
                    if (fails == 10) logline("too many failures - backing off to 5 min");
                    ring_tick(attributionSource, woke);
                    sleep(300);
                    continue;
                }
            }
        }
        // A settings change reached us: hand the values to the live effect. The effect
        // re-reads every tunable when a gain parameter arrives, so one push carries the
        // postgain and compressor edits too. Previously this only fired when the gain
        // itself differed, so the saturation slider changed the properties and nothing
        // else - the effect kept running with whatever it had read at creation.
        char _sig[224];
        asb_tunables_sig(_sig, sizeof(_sig));
        int _forced = woke;
        // Route is part of the signature: a headphone unplug changes nothing in the
        // settings but must still change what the effect does.
        int _allowed = route_allows_dsp();
        int _eff_gain = _allowed ? gain : 0;
        if (fx != nullptr && (_forced || _eff_gain != pushed_gain || strcmp(_sig, pushed_sig) != 0)) {
            status_t pg = push_gain(fx, _eff_gain);
            logline("settings change -> gain=%d%s [%s] (status %d)", _eff_gain,
                    _allowed ? "" : " (route not selected)", _sig, (int)pg);
            if (pg == OK) {
                pushed_gain = _eff_gain;
                snprintf(pushed_sig, sizeof(pushed_sig), "%s", _sig);
            }
        }
        // Poll fast while the effect is not attached, slowly once it is.
        //
        // A flat 30 s is inaudible for a re-attach after an audioserver restart, but it is
        // very audible at the START of playback: the user opens YouTube, hears stock volume
        // for up to half a minute, and then the boost arrives. That is the report from the
        // field, and it makes the feature feel broken even though it works.
        //
        // The two cases are not the same. While fx is null there is nothing to maintain and
        // everything to gain from noticing a new stream quickly; once attached, the effect
        // stays attached and there is no reason to look often. Two seconds unattached costs
        // a local file read and two property reads - no IPC - and only runs in the window
        // between playback starting and the effect landing.
        ring_tick(attributionSource, woke);
        sleep(fx == nullptr ? 2 : 30);
    }

    android::IPCThreadState::self()->joinThreadPool();
    return 0;
}
