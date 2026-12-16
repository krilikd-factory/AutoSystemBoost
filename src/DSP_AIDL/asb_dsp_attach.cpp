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
// Since DSP plan D3 it also listens to the audio service itself (outputs and routes changing,
// audioserver dying) instead of finding out at the next timed look; see asb_dsp_wake.h.

#include <dirent.h>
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

#include "asb_dsp_wake.h"
// The ringtone role's tag and plan (issue #29) - the same definitions the effect reads.
#include "asb_dsp_core.h"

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
// The ringtone registration of the same library (test43, <effect name="asb_loudness_ring">):
//   impl: a5b10001-7e55-4c60-9f21-415342445352  ("ASBDSR"), a POST_PROC descriptor.
static const effect_uuid_t kAsbRingImplUuid = {
        0xa5b10001, 0x7e55, 0x4c60, 0x9f21, {0x41, 0x53, 0x42, 0x44, 0x53, 0x52}};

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
//
// V66: the route is asked of the audio policy at the audio event itself (live_route_look,
// below) and that answer wins over the property. The property comes from service.sh's
// screen-on look every 5 s plus a dump of the audio service, so with dsp_outputs=bt a
// Bluetooth start after the route had gone to the speaker played dry for up to 6 s (the
// 16.12 latency journal: within=5 landed=6). The policy's own answer arrives with the
// callback that already woke the daemon - no timer, no process, one binder call per event.
static char g_live_route[8] = "";   // "" = no answer from the policy, use the property
static int g_route_stale = 0;       // an event or a signal since the last answer
static void live_route_look(void);
static int route_allows_dsp(void) {
    char filter[64] = {0};
    if (__system_property_get("persist.asb.dsp.outputs", filter) <= 0 || !filter[0])
        return 1;                       // unset
    if (strcmp(filter, "all") == 0) return 1;

    if (g_route_stale) { g_route_stale = 0; live_route_look(); }
    if (g_live_route[0]) return strstr(filter, g_live_route) != NULL ? 1 : 0;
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

// SIGUSR1 interrupts the wait so a settings change applies at once. A handler must be
// installed: the default action for SIGUSR1 is to terminate. The flag also forces a push,
// because the settings that changed may not be the gain. The byte in the wake pipe is what
// ends the wait even when the signal lands on a binder thread instead of the main one.
static volatile sig_atomic_t g_wake = 0;
static void on_wake(int) { g_wake = 1; asb_wake_post(ASB_WAKE_SIGNAL); }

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
// Issue #29: the instance also gets the loudspeaker's own EQ (persist.asb.dsp.ring_eq=1 keeps it
// with no extra gain). A library that says so in its descriptor (ASB_RING_IMPLEMENTOR) is sent
// the ringtone tag and works in the ringtone role: speaker EQ, +0/+3/+6 dB, the loudspeaker only,
// never in a call (asb_dsp_core.h). An older library would read the tag as music gain, so it
// gets the plain gain as before, and the EQ-only choice is left off (state=eq_needs_rebuild).
//
// test43: the instance is created on the primary output's AUDIO_SESSION_OUTPUT_STAGE with the
// ringtone registration (POST_PROC). A second AUDIO_SESSION_OUTPUT_MIX instance was refused in
// the field since test37 (create_failed set=-19): AudioFlinger allows one session-0 effect chain
// across all playback threads (AOSP bug 123237974), and the music instance holds it on the music
// output whenever music played there. The output stage skips that rule, and the audio policy never
// moves it with the music (moveEffects carries session 0 only). When the stage is refused (a
// library without the ringtone registration, a release that wants another permission), the old
// session-0 placement is tried as before.
//
// test44: the test43 output stage is refused on every primary output that runs a fast mixer
// (the OnePlus 15 field report: stage=-19 set=-19 on AudioOut_D, PRIMARY|FAST). AudioFlinger's
// checkEffectCompatibility_l lets only hardware-tunnelled effects onto the output stage of a
// fast mixer, whatever the type. The placement that works there is the ringtone track's own
// audio session (a non-fast track session takes any software effect), and the audio policy does
// exactly that for a stream default effect: registered once with addStreamDefaultEffect (usage
// NOTIFICATION_RINGTONE), it is created on every ringtone track's session when the track starts,
// on whichever output plays it, and goes away with the track. Notifications get the same
// registration on their stream (the option is "ringtone and notifications"); system sounds and
// the music are never touched, so music on the primary output does not matter any more. The instances read their settings themselves (asb_effect_aidl.cpp), so a new
// value reaches the next ringtone. The registration lives in the audio service: it is removed
// when the option goes off, re-made after an audioserver restart, and a registration a killed
// daemon left behind is removed at the next start (its id is kept in ASB_DSP_RING_DEF_FILE).
// When the registration is refused (a library from before test44, a release without the call),
// the output stage and then session 0 are tried as before.
//
// The state goes to /dev/.asb/dsp_ring for asbdiag, the action screen and the follow look:
//   state=<off|on|music_on_primary|no_primary|no_port_list|create_failed|eq_needs_rebuild>
//   io=<handle, 0 for the session placement> gain_mb=<n> eq=<speaker|media|-> via=<session|stage|mix|->
#ifndef ASB_DSP_RING_FILE        // the host test points it into its own directory
#define ASB_DSP_RING_FILE "/dev/.asb/dsp_ring"
#endif
static sp<android::AudioEffect> g_ring;
static int g_ring_capable = -1;  // -1 not known, 0 older library, 1 ringtone role (kept: a
                                 // library changes only with a reboot)
static int g_ring_pushed = -1;
static const char* g_ring_via = "-";  // session: ringtone stream default (test44),
                                      // stage: OUTPUT_STAGE, mix: the session-0 fallback
static audio_unique_id_t g_ring_def = AUDIO_UNIQUE_ID_ALLOCATE;  // the ringtone registration, 0 = none
static audio_unique_id_t g_ring_def_n = AUDIO_UNIQUE_ID_ALLOCATE; // the notification one (optional)
static int g_ring_def_status = 0;     // the last refusal of the registration, for create_failed
static char g_ring_sig[224] = "";
static time_t g_ring_retry = 0;
static char g_ring_state[128] = "";

static void ring_publish(const char* state, int io, int gain_mb) {
    char line[128];
    snprintf(line, sizeof(line), "state=%s io=%d gain_mb=%d eq=%s via=%s\n", state, io, gain_mb,
             g_ring_capable > 0 ? "speaker" : (g_ring_capable == 0 ? "media" : "-"), g_ring_via);
    if (strcmp(line, g_ring_state) == 0) return;
    snprintf(g_ring_state, sizeof(g_ring_state), "%s", line);
    mkdir("/dev/.asb", 0755);
    FILE* f = fopen(ASB_DSP_RING_FILE ".tmp", "w");
    if (f == nullptr) return;
    fputs(line, f);
    fclose(f);
    rename(ASB_DSP_RING_FILE ".tmp", ASB_DSP_RING_FILE);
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
// test44: the ringtone's stream default effect. Present with these signatures from Android 10
// to 17; looked up like the rest, so a release without them only loses the session placement.
// Usage 6 is the telephony ringtone. Its name changed between platform releases
// (AUDIO_USAGE_NOTIFICATION_RINGTONE in older trees, AUDIO_USAGE_NOTIFICATION_TELEPHONY_RINGTONE later) while
// the value stayed - the build tree must not decide which name compiles.
static const audio_usage_t kAsbUsageRingtone = static_cast<audio_usage_t>(6);
typedef status_t (*add_sdef_fn)(const char*, const android::String16&, const char*, int32_t,
                                audio_usage_t, audio_unique_id_t*);
typedef status_t (*rm_sdef_fn)(audio_unique_id_t);
// DSP plan D3: the audio service's own callbacks, looked up the same way. Both have kept
// their names and signatures from Android 16 to 17; a phone without them keeps the timed
// looks and SIGUSR1, i.e. exactly the daemon from before D3.
typedef status_t (*port_cb_fn)(const sp<android::AudioSystem::AudioPortCallback>&);
typedef uintptr_t (*err_cb_fn)(void (*)(status_t));
// V66: where MEDIA plays, by the policy (getDevicesForAttributes, Android 13 to 16 with the
// forVolume flag). Looked up like the rest: a release without it keeps the property route.
typedef status_t (*devs_fn)(const audio_attributes_t&, android::AudioDeviceTypeAddrVector*, bool);
#ifndef ASB_DEVS_FOR_ATTR_SYM   // the host test passes its own C++ library's name
#define ASB_DEVS_FOR_ATTR_SYM "_ZN7android11AudioSystem23getDevicesForAttributesERK18audio_attributes_t" \
    "PNSt3__16vectorINS_19AudioDeviceTypeAddrENS4_9allocatorIS6_EEEEb"
#endif
static devs_fn g_devs_for_attr = nullptr;
static ports_ptr_fn g_ports_ptr = nullptr;
static ports_vec_fn g_ports_vec = nullptr;
static out_for_fx_fn g_out_for_fx = nullptr;
static port_cb_fn g_add_port_cb = nullptr;
static port_cb_fn g_rm_port_cb = nullptr;
static err_cb_fn g_add_err_cb = nullptr;
static add_sdef_fn g_add_sdef = nullptr;
static rm_sdef_fn g_rm_sdef = nullptr;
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
    g_add_port_cb = reinterpret_cast<port_cb_fn>(dlsym(h,
        "_ZN7android11AudioSystem20addAudioPortCallbackERKNS_2spINS0_17AudioPortCallbackEEE"));
    g_rm_port_cb = reinterpret_cast<port_cb_fn>(dlsym(h,
        "_ZN7android11AudioSystem23removeAudioPortCallbackERKNS_2spINS0_17AudioPortCallbackEEE"));
    g_add_err_cb = reinterpret_cast<err_cb_fn>(dlsym(h,
        "_ZN7android11AudioSystem16addErrorCallbackEPFviE"));
    g_add_sdef = reinterpret_cast<add_sdef_fn>(dlsym(h,
        "_ZN7android11AudioEffect22addStreamDefaultEffectEPKcRKNS_8String16ES2_i13audio_usage_tPi"));
    g_rm_sdef = reinterpret_cast<rm_sdef_fn>(dlsym(h,
        "_ZN7android11AudioEffect25removeStreamDefaultEffectEi"));
    logline("ringtone: stream default effect %s", (g_add_sdef && g_rm_sdef) ? "found" : "missing");
    g_devs_for_attr = reinterpret_cast<devs_fn>(dlsym(h, ASB_DEVS_FOR_ATTR_SYM));
    logline("music output lookup %s", g_devs_for_attr ? "found" : "missing");
    logline("audio events: port callback %s, death callback %s",
            (g_add_port_cb && g_rm_port_cb) ? "found" : "missing",
            g_add_err_cb ? "found" : "missing");
}

// The device type -> the route names service.sh's _route_of publishes, in its order: the
// call link, then Bluetooth (A2DP, LE Audio, hearing aid), wired/USB, the speaker. Values
// rather than enum names: the names moved between platform trees, the values did not.
static const char* const kAsbRoutes[] = {"call", "bt", "wired", "speaker"};
static int route_of_dev(uint32_t t) {   // index into kAsbRoutes, -1 = not a media output
    switch (t) {
        case 0x10: case 0x20: case 0x40: return 0;
        case 0x80: case 0x100: case 0x200: case 0x8000000:
        case 0x20000000: case 0x20000001: case 0x20000002: return 1;
        case 0x4: case 0x8: case 0x2000: case 0x4000: case 0x20000: case 0x4000000: return 2;
        case 0x2: case 0x400000: return 3;
    }
    return -1;
}
static void live_route_look(void) {
    policy_syms();
    if (g_devs_for_attr == nullptr) return;
    audio_attributes_t aa;
    memset(&aa, 0, sizeof(aa));
    aa.usage = static_cast<audio_usage_t>(1);                 // AUDIO_USAGE_MEDIA
    aa.content_type = static_cast<audio_content_type_t>(2);   // AUDIO_CONTENT_TYPE_MUSIC
    android::AudioDeviceTypeAddrVector devs;
    int best = 4;
    if (g_devs_for_attr(aa, &devs, false) == OK) {
        for (const auto& d : devs) {
            int r = route_of_dev(static_cast<uint32_t>(d.mType));
            if (r >= 0 && r < best) best = r;
        }
    }
    const char* now = best < 4 ? kAsbRoutes[best] : "";
    if (strcmp(now, g_live_route) == 0) return;
    snprintf(g_live_route, sizeof(g_live_route), "%s", now);
    logline("music output (policy): %s", now[0] ? now : "unknown - the published route decides");
}

// DSP plan D3: news from the audio service, instead of the next timed look.
//
// The policy calls onAudioPortListUpdate when an output opens or closes and
// onAudioPatchListUpdate when a route changes - which is what happens when music starts on a
// new output, a headset comes or goes, or the policy moves the music elsewhere. Each only
// writes a byte into the wake pipe (they run on a binder thread); the main loop does the rest.
// audioserver dying arrives twice, from the policy client (onServiceDied) and from
// libaudioclient's error callback (DEAD_OBJECT); the wait folds the two into one wake-up.
// The error callback's NO_ERROR ("reconnected") is our own doing - the re-attach reconnects -
// and is ignored.
//
// The class has only inline members in the platform header (AudioPortCallback is all pure
// virtuals and an inline destructor), so deriving from it needs no libaudioclient symbol;
// only the two registration calls do, and those are looked up above.
//
// Battery: the port callback is registered only while the effect is wanted (DSP on and the
// route selected) and removed otherwise, so with the DSP off the audio service does not even
// send the updates. Updates exist only while audio changes; see asb_dsp_wake.h.
class AsbAudioEvents : public android::AudioSystem::AudioPortCallback {
  public:
    void onAudioPortListUpdate() override { asb_wake_post(ASB_WAKE_EVENT); }
    void onAudioPatchListUpdate() override { asb_wake_post(ASB_WAKE_EVENT); }
    void onServiceDied() override { asb_wake_post(ASB_WAKE_DEATH); }
};
static void on_audio_error(status_t err) {
    if (err == android::DEAD_OBJECT) asb_wake_post(ASB_WAKE_DEATH);
}

static sp<android::AudioSystem::AudioPortCallback> g_ev;
static int g_ev_port = 0;        // port callback registered with the policy right now
static int g_ev_err = 0;         // error callback registered (kept for the life of the daemon)
static time_t g_ev_retry = 0;    // a refused registration is tried again after a minute
static unsigned g_ev_n = 0, g_ev_deaths = 0, g_ev_moves = 0, g_ev_backoffs = 0;
static char g_ev_last[16] = "-";
static int g_fx_io = 0;          // output the policy last said the music effect is on (D4)
static char g_ev_state[224] = "";
#ifndef ASB_DSP_EVENTS_FILE      // the host test points it into its own directory
#define ASB_DSP_EVENTS_FILE "/dev/.asb/dsp_events"
#endif

static void events_on(void) {
    if (!asb_wake_ready()) return;          // no pipe: nothing could wake the wait anyway
    policy_syms();
    if (!g_ev_err && g_add_err_cb != nullptr) { g_add_err_cb(on_audio_error); g_ev_err = 1; }
    if (g_ev_port || g_add_port_cb == nullptr || g_rm_port_cb == nullptr) return;
    time_t now = time(nullptr);
    if (now < g_ev_retry) return;
    if (g_ev == nullptr) g_ev = sp<AsbAudioEvents>::make();
    status_t st = g_add_port_cb(g_ev);
    // INVALID_OPERATION: libaudioclient already holds this callback (a removal that the
    // policy did not answer, see events_off) - it is registered, which is what was wanted.
    if (st == OK || st == android::INVALID_OPERATION) {
        g_ev_port = 1;
        logline("audio events: listening to output and route changes");
    } else {
        g_ev_retry = now + 60;
        logline("audio events: registration refused (%d) - timed looks only, retried in 60 s", (int)st);
    }
}

static void events_off(void) {
    if (!g_ev_port) return;
    // Removed only when the policy answered; otherwise (audioserver down at that moment)
    // libaudioclient still holds the callback, so it counts as registered and the removal
    // is tried again on the next pass. The rare update that arrives meanwhile costs one pass.
    if (g_rm_port_cb(g_ev) != OK) return;
    g_ev_port = 0;
    logline("audio events: not listening (no effect wanted here)");
}

// State for asbdiag in /dev/.asb/dsp_events, rewritten only when it changes (an event pass):
//   wake=<pipe|sleep> port=<on|off|missing> death=<on|off|missing> events=<n> deaths=<n>
//   moves=<n> io=<handle> backoffs=<n> backoff=<0|1> last=<HH:MM:SS of the last event>
static void events_publish(int backoff) {
    char line[224];
    const char* port = g_ev_port ? "on" : ((g_policy_syms && !(g_add_port_cb && g_rm_port_cb)) ? "missing" : "off");
    const char* death = g_ev_err ? "on" : ((g_policy_syms && !g_add_err_cb) ? "missing" : "off");
    snprintf(line, sizeof(line),
             "wake=%s port=%s death=%s events=%u deaths=%u moves=%u io=%d backoffs=%u backoff=%d last=%s\n",
             asb_wake_ready() ? "pipe" : "sleep", port, death, g_ev_n, g_ev_deaths, g_ev_moves,
             g_fx_io, g_ev_backoffs, backoff, g_ev_last);
    if (strcmp(line, g_ev_state) == 0) return;
    snprintf(g_ev_state, sizeof(g_ev_state), "%s", line);
    mkdir("/dev/.asb", 0755);
    FILE* f = fopen(ASB_DSP_EVENTS_FILE ".tmp", "w");
    if (f == nullptr) return;
    fputs(line, f);
    fclose(f);
    rename(ASB_DSP_EVENTS_FILE ".tmp", ASB_DSP_EVENTS_FILE);
}

// DSP plan D4: which output the music effect is on, by the policy's own answer.
//
// The plan asked to compare this after an event and re-create the effect when the music
// output differs. Checked against the Android 16 policy (AudioPolicyManager::
// selectOutputForMusicEffects): the policy itself moves every global effect on session 0 to
// the output it picks for music effects - on getOutputForEffect, on every stream start and
// stop, on outputs opening and closing and on route changes - so the answer here is always
// where our instance already went. Re-creating on a difference would undo the policy's own
// move and cut the sound to dry for a moment (then fade back in) for nothing. So the daemon
// asks after each event, logs a move and counts it (moves= in dsp_events), and re-creates only
// an instance that is dead. Asking also reconnects libaudioclient to a restarted audio policy,
// which is what turns the port callbacks back on after an audioserver restart. The case the
// policy never fixes - music on an output it does not pick, with our effect elsewhere - is
// seen only in the AudioFlinger dump, so asb_dsp_follow.sh stays the safety net for it.
static void fx_output_look(const char* why) {
    policy_syms();
    if (g_out_for_fx == nullptr) return;
    effect_descriptor_t d = {};
    d.type = kAsbTypeUuid;
    d.uuid = kAsbImplUuid;
    int io = (int)g_out_for_fx(&d);
    if (io <= 0) return;
    if (g_fx_io > 0 && io != g_fx_io) {
        g_ev_moves++;
        logline("music effect moved by the audio policy: output io %d -> %d (%s)", g_fx_io, io, why);
    }
    g_fx_io = io;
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

// The registration's id survives the daemon in a tmpfs file, with the audio service's pid: a
// daemon restarted by the follow look (or killed) removes what it left behind, and an id from
// an earlier audioserver (the pid differs) is only forgotten - it died with that process.
#ifndef ASB_DSP_RING_DEF_FILE    // the host test points it into its own directory
#define ASB_DSP_RING_DEF_FILE "/dev/.asb/dsp_ring_def"
#endif
static int audioserver_pid(void) {
    DIR* d = opendir("/proc");
    if (d == nullptr) return 0;
    int found = 0;
    char p[300], c[32];
    for (struct dirent* e; found == 0 && (e = readdir(d)) != nullptr;) {
        if (e->d_name[0] < '1' || e->d_name[0] > '9') continue;
        snprintf(p, sizeof(p), "/proc/%s/comm", e->d_name);
        FILE* f = fopen(p, "r");
        if (f == nullptr) continue;
        if (fgets(c, sizeof(c), f) != nullptr && strncmp(c, "audioserver", 11) == 0 &&
            (c[11] == '\n' || c[11] == 0))
            found = atoi(e->d_name);
        fclose(f);
    }
    closedir(d);
    return found;
}
// Both ids in one line ("nid" 0 when the notification registration was refused).
static void ring_def_save(void) {
    if (g_ring_def == AUDIO_UNIQUE_ID_ALLOCATE && g_ring_def_n == AUDIO_UNIQUE_ID_ALLOCATE) {
        unlink(ASB_DSP_RING_DEF_FILE);
        return;
    }
    mkdir("/dev/.asb", 0755);
    FILE* f = fopen(ASB_DSP_RING_DEF_FILE ".tmp", "w");
    if (f == nullptr) return;
    fprintf(f, "id=%d nid=%d audioserver=%d\n", (int)g_ring_def, (int)g_ring_def_n, audioserver_pid());
    fclose(f);
    rename(ASB_DSP_RING_DEF_FILE ".tmp", ASB_DSP_RING_DEF_FILE);
}
static void ring_def_remove(void) {
    if (g_ring_def == AUDIO_UNIQUE_ID_ALLOCATE && g_ring_def_n == AUDIO_UNIQUE_ID_ALLOCATE) return;
    policy_syms();
    audio_unique_id_t* ids[2] = {&g_ring_def, &g_ring_def_n};
    for (audio_unique_id_t* id : ids) {
        if (*id == AUDIO_UNIQUE_ID_ALLOCATE) continue;
        status_t st = g_rm_sdef != nullptr ? g_rm_sdef(*id) : (status_t)android::NO_INIT;
        logline("ringtone: stream default effect %d removed (%d)", (int)*id, (int)st);
        *id = AUDIO_UNIQUE_ID_ALLOCATE;
    }
    ring_def_save();
}
// Once at start: a registration an earlier daemon left in the same audioserver is removed.
static void ring_def_leftover(void) {
    FILE* f = fopen(ASB_DSP_RING_DEF_FILE, "r");
    if (f == nullptr) return;
    int id = 0, nid = 0, pid = 0;
    const int n = fscanf(f, "id=%d nid=%d audioserver=%d", &id, &nid, &pid);
    fclose(f);
    if (n == 3 && pid > 0 && pid == audioserver_pid()) {
        g_ring_def = (audio_unique_id_t)(id > 0 ? id : 0);
        g_ring_def_n = (audio_unique_id_t)(nid > 0 ? nid : 0);
        logline("ringtone: removing the registration an earlier daemon left (ids %d %d)", id, nid);
        ring_def_remove();
    }
    unlink(ASB_DSP_RING_DEF_FILE);
}

static void ring_release(int io) {
    ring_def_remove();
    if (g_ring != nullptr) g_ring.clear();
    g_ring_pushed = -1;
    g_ring_sig[0] = 0;
    g_ring_via = "-";
    ring_publish("off", io, 0);
}

// V66 test50, experimental (dsp_ring_vendor=on, owner decision 11.12.2026): the phone maker's
// own music effect on the ringtone and notification streams too. On OnePlus 15 the music on the
// loudspeaker goes through OplusAudioX (asbdiag A1, deep-buffer output, session 0) and a ringtone
// on the fast primary output does not; the same stream default registration that carries the
// ASB ringtone role puts an instance of the vendor effect on each ringtone's own session. The
// vendor sets that effect's parameters itself, so a fresh instance runs with the library's own
// defaults - what it does to a ringtone is the experiment. asb_audio_apply.sh publishes the
// effect's uuid (persist.asb.dsp.ring_vendor_uuid) only when the option is on and the phone has
// that effect; empty = off and the registration is removed. Nothing here touches the music.
// State for asbdiag in /dev/.asb/dsp_ring_vendor; the ids survive the daemon like the ringtone's.
#ifndef ASB_DSP_VFX_FILE
#define ASB_DSP_VFX_FILE "/dev/.asb/dsp_ring_vendor"
#endif
static audio_unique_id_t g_vfx_def = AUDIO_UNIQUE_ID_ALLOCATE;
static audio_unique_id_t g_vfx_def_n = AUDIO_UNIQUE_ID_ALLOCATE;
static char g_vfx_uuid[PROP_VALUE_MAX] = "";
static char g_vfx_state[160] = "";
static time_t g_vfx_retry = 0;
static int g_vfx_left = 0;
static int vfx_uuid_ok(const char* u) {
    if (strlen(u) != 36) return 0;
    for (int i = 0; i < 36; i++) {
        const char c = u[i];
        if (i == 8 || i == 13 || i == 18 || i == 23) { if (c != '-') return 0; }
        else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) return 0;
    }
    return 1;
}
static void vfx_publish(const char* state) {
    char line[160];
    snprintf(line, sizeof(line), "state=%s uuid=%s ids=%d,%d audioserver=%d\n", state,
             g_vfx_uuid[0] ? g_vfx_uuid : "-", (int)g_vfx_def, (int)g_vfx_def_n, audioserver_pid());
    if (strcmp(line, g_vfx_state) == 0) return;
    snprintf(g_vfx_state, sizeof(g_vfx_state), "%s", line);
    mkdir("/dev/.asb", 0755);
    FILE* f = fopen(ASB_DSP_VFX_FILE ".tmp", "w");
    if (f == nullptr) return;
    fputs(line, f);
    fclose(f);
    rename(ASB_DSP_VFX_FILE ".tmp", ASB_DSP_VFX_FILE);
    logline("vendor ringtone effect: %s", line);
}
static void vfx_remove(void) {
    audio_unique_id_t* ids[2] = {&g_vfx_def, &g_vfx_def_n};
    for (audio_unique_id_t* id : ids) {
        if (*id == AUDIO_UNIQUE_ID_ALLOCATE) continue;
        policy_syms();
        status_t st = g_rm_sdef != nullptr ? g_rm_sdef(*id) : (status_t)android::NO_INIT;
        logline("vendor ringtone effect: registration %d removed (%d)", (int)*id, (int)st);
        *id = AUDIO_UNIQUE_ID_ALLOCATE;
    }
}
// Once per daemon: what an earlier daemon registered in the same audioserver is removed.
static void vfx_leftover(void) {
    if (g_vfx_left) return;
    g_vfx_left = 1;
    FILE* f = fopen(ASB_DSP_VFX_FILE, "r");
    if (f == nullptr) return;
    char st[48] = "", uu[48] = "";
    int id = 0, nid = 0, pid = 0;
    const int n = fscanf(f, "state=%47s uuid=%47s ids=%d,%d audioserver=%d", st, uu, &id, &nid, &pid);
    fclose(f);
    if (n == 5 && pid > 0 && pid == audioserver_pid()) {
        g_vfx_def = (audio_unique_id_t)(id > 0 ? id : 0);
        g_vfx_def_n = (audio_unique_id_t)(nid > 0 ? nid : 0);
        vfx_remove();
    }
    unlink(ASB_DSP_VFX_FILE);
}
static void vfx_tick(int woke, int evt) {
    vfx_leftover();
    char uv[PROP_VALUE_MAX] = {0}, pv[PROP_VALUE_MAX] = {0};
    __system_property_get("persist.asb.dsp.ring_vendor_uuid", uv);
    __system_property_get("persist.asb.dsp.enable", pv);
    const int want = pv[0] == '1' && vfx_uuid_ok(uv);
    if (evt & ASB_WAKE_DEATH) {   // the registrations died with that audioserver
        g_vfx_def = g_vfx_def_n = AUDIO_UNIQUE_ID_ALLOCATE;
        g_vfx_retry = 0;
    }
    const int registered = g_vfx_def != AUDIO_UNIQUE_ID_ALLOCATE || g_vfx_def_n != AUDIO_UNIQUE_ID_ALLOCATE;
    if (!want || (registered && strcmp(uv, g_vfx_uuid) != 0)) {
        if (registered) vfx_remove();
        if (!want) {
            g_vfx_uuid[0] = 0;
            if (g_vfx_state[0] != 0 && strncmp(g_vfx_state, "state=off ", 10) != 0) vfx_publish("off");
            return;
        }
    }
    snprintf(g_vfx_uuid, sizeof(g_vfx_uuid), "%s", uv);
    if (g_vfx_def != AUDIO_UNIQUE_ID_ALLOCATE || g_vfx_def_n != AUDIO_UNIQUE_ID_ALLOCATE) return;
    const time_t now = time(nullptr);
    if (!woke && !evt && now < g_vfx_retry) return;
    g_vfx_retry = now + 300;
    policy_syms();
    if (g_add_sdef == nullptr || g_rm_sdef == nullptr) { vfx_publish("no_call"); return; }
    audio_unique_id_t id = AUDIO_UNIQUE_ID_ALLOCATE, nid = AUDIO_UNIQUE_ID_ALLOCATE;
    // The vendor effect is its own type (type = uuid in its descriptor). Priority 1: after the
    // ASB ringtone instance in the chain order the audio policy keeps.
    status_t rs = g_add_sdef(uv, android::String16("asb_dsp"), uv, /*priority=*/1, kAsbUsageRingtone, &id);
    status_t ns = g_add_sdef(uv, android::String16("asb_dsp"), uv, /*priority=*/1, AUDIO_USAGE_NOTIFICATION, &nid);
    if (rs == OK && id == AUDIO_UNIQUE_ID_ALLOCATE) rs = android::UNKNOWN_ERROR;
    if (ns == OK && nid == AUDIO_UNIQUE_ID_ALLOCATE) ns = android::UNKNOWN_ERROR;
    if (rs == OK) g_vfx_def = id;
    if (ns == OK) g_vfx_def_n = nid;
    // One token without spaces: vfx_leftover reads the line back with %s.
    char st[48];
    if (rs == OK && ns == OK) snprintf(st, sizeof(st), "on");
    else if (rs == OK || ns == OK) snprintf(st, sizeof(st), "partial:ring=%d,notif=%d", (int)rs, (int)ns);
    else snprintf(st, sizeof(st), "refused:ring=%d,notif=%d", (int)rs, (int)ns);
    if (rs == OK || ns == OK) g_vfx_retry = 0;
    vfx_publish(st);
}

// One look per pass of the main loop (no extra timer): keep, create, re-gain or drop the
// ringtone instance. woke = a settings change (forces a push); evt = an audio event (D3): a
// refused placement is tried again at once, because the event may be the music leaving the
// primary output, but nothing is pushed for it.
static void ring_tick(const android::content::AttributionSourceState& as, int woke, int evt) {
    vfx_tick(woke, evt);
    char pv[PROP_VALUE_MAX] = {0}, gv[PROP_VALUE_MAX] = {0}, ev[PROP_VALUE_MAX] = {0};
    __system_property_get("persist.asb.dsp.enable", pv);
    __system_property_get("persist.asb.dsp.ring_gain_mb", gv);
    __system_property_get("persist.asb.dsp.ring_eq", ev);
    int gain = atoi(gv);
    if (gain < 0) gain = 0;
    if (gain > 600) gain = 600;
    int plan = asb_ring_plan(pv[0] == '1', gain, ev[0] == '1', g_ring_capable);
    if (plan == ASB_RING_OFF) { ring_release(0); return; }
    if (plan == ASB_RING_NEEDS_REBUILD) {
        if (g_ring != nullptr) { g_ring.clear(); g_ring_pushed = -1; g_ring_sig[0] = 0; }
        ring_publish("eq_needs_rebuild", 0, gain);
        return;
    }

    if (g_ring != nullptr && ((evt & ASB_WAKE_DEATH) || g_ring->initCheck() != OK)) {
        logline("ringtone: effect lost (audioserver restart?) - re-attaching");
        g_ring.clear(); g_ring_pushed = -1; g_ring_sig[0] = 0;
    }
    // The registration died with the audio service it was made in.
    if (g_ring_def != AUDIO_UNIQUE_ID_ALLOCATE && (evt & ASB_WAKE_DEATH)) {
        logline("ringtone: audioserver restarted - registering the ringtone effect again");
        g_ring_def = g_ring_def_n = AUDIO_UNIQUE_ID_ALLOCATE;
        ring_def_save();
        g_ring_retry = 0;
    }
    // Registered: every new ringtone gets its own instance with the current settings, so
    // there is nothing to keep or push here (a gain change reaches the next ringtone).
    if (g_ring_def != AUDIO_UNIQUE_ID_ALLOCATE) {
        g_ring_via = "session";
        ring_publish("on", 0, gain);
        return;
    }
    if (g_ring == nullptr) {
        time_t now = time(nullptr);
        if (!woke && !evt && now < g_ring_retry) return;
        g_ring_retry = now + 300;
        g_ring_via = "-";
        policy_syms();
        // test44: the ringtone's own session first (see above). After an audioserver death this
        // runs in the same pass as the music instance's re-creation, which waits for the
        // restarted service the same way.
        g_ring_def_status = 0;
        if (g_add_sdef != nullptr && g_rm_sdef != nullptr) {
            audio_unique_id_t id = AUDIO_UNIQUE_ID_ALLOCATE;
            status_t ds = g_add_sdef("fe3199be-aed0-413f-87bb-11260eb63cf1",
                                     android::String16("asb_dsp"),
                                     "a5b10001-7e55-4c60-9f21-415342445352", /*priority=*/0,
                                     kAsbUsageRingtone, &id);
            if (ds == OK && id != AUDIO_UNIQUE_ID_ALLOCATE) {
                g_ring_def = id;
                // The option is "ringtone and notifications": notifications get the same
                // registration on their own stream. Optional - a refusal there leaves the
                // ringtone as it is.
                audio_unique_id_t nid = AUDIO_UNIQUE_ID_ALLOCATE;
                status_t ns = g_add_sdef("fe3199be-aed0-413f-87bb-11260eb63cf1",
                                         android::String16("asb_dsp"),
                                         "a5b10001-7e55-4c60-9f21-415342445352", /*priority=*/0,
                                         AUDIO_USAGE_NOTIFICATION, &nid);
                if (ns == OK) g_ring_def_n = nid;
                else logline("ringtone: notification stream default refused (%d) - ringtone only", (int)ns);
                ring_def_save();
                // Only a library with the ringtone registration answers to this uuid, and
                // every such library has the ringtone role.
                g_ring_capable = 1;
                g_ring_via = "session";
                g_ring_retry = 0;
                logline("ringtone: registered as the ringtone and notification streams' default effect (ids %d %d)",
                        (int)id, (int)g_ring_def_n);
                ring_publish("on", 0, gain);
                return;
            }
            g_ring_def_status = (ds == OK) ? (int)android::UNKNOWN_ERROR : (int)ds;
            logline("ringtone: stream default effect refused (%d) - trying the output stage", (int)ds);
        }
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
        // The output stage first (ringtone registration, POST_PROC); session 0 as before if
        // that is refused. ss = the stage's own status, kept for the create_failed line.
        sp<android::AudioEffect> fresh = sp<android::AudioEffect>::make(as);
        status_t st = fresh->set(&kAsbTypeUuid, &kAsbRingImplUuid, /*priority=*/0, nullptr,
                                 nullptr, AUDIO_SESSION_OUTPUT_STAGE, prim);
        status_t ic = (st == OK) ? fresh->initCheck() : st;
        status_t ss = ic;
        g_ring_via = "stage";
        if (ic != OK) {
            logline("ringtone: output stage refused set=%d initCheck=%d - trying session 0",
                    (int)st, (int)ic);
            fresh = sp<android::AudioEffect>::make(as);
            st = fresh->set(&kAsbTypeUuid, &kAsbImplUuid, /*priority=*/0, nullptr, nullptr,
                            AUDIO_SESSION_OUTPUT_MIX, prim);
            ic = (st == OK) ? fresh->initCheck() : st;
            g_ring_via = "mix";
        }
        /* en: setEnabled's own status. A refused setEnabled was published as
         * "create_failed set=0 init=0": both reported steps had passed and the code of the
         * one that refused was lost. It is called, and reported, only once set and
         * initCheck passed. */
        status_t en = OK;
        if (ic == OK) en = fresh->setEnabled(true);
        if (ic != OK || en != OK) {
            /* test37 field: asbdiag saw only "create_failed"; the status codes say which
             * step refused (stage: the output stage; set: the session-0 placement, -19 when
             * AudioFlinger keeps the one session-0 chain for the music output; initCheck:
             * refused after; en: enabling refused). */
            char why[80];
            if (ic != OK) {
                logline("ringtone: create failed stage=%d set=%d initCheck=%d", (int)ss, (int)st, (int)ic);
                if (g_ring_def_status != 0)
                    snprintf(why, sizeof(why), "create_failed session=%d stage=%d set=%d init=%d",
                             g_ring_def_status, (int)ss, (int)st, (int)ic);
                else
                    snprintf(why, sizeof(why), "create_failed stage=%d set=%d init=%d", (int)ss, (int)st, (int)ic);
            } else {
                logline("ringtone: create failed stage=%d set=%d initCheck=%d setEnabled=%d", (int)ss, (int)st, (int)ic, (int)en);
                snprintf(why, sizeof(why), "create_failed stage=%d set=%d init=%d en=%d", (int)ss, (int)st, (int)ic, (int)en);
            }
            ring_publish(why, (int)prim, gain);
            return;
        }
        effect_descriptor_t got = fresh->descriptor();
        g_ring_capable = asb_ring_capable(got.implementor) ? 1 : 0;
        plan = asb_ring_plan(1, gain, ev[0] == '1', g_ring_capable);
        if (plan == ASB_RING_NEEDS_REBUILD) {
            logline("ringtone: library \"%s\" has no ringtone role - speaker EQ needs the rebuilt library", got.implementor);
            ring_publish("eq_needs_rebuild", (int)prim, gain);
            return;
        }
        g_ring = fresh;
        g_ring_retry = 0;
        ring_publish("on", (int)prim, gain);
    }
    char sig[224];
    asb_tunables_sig(sig, sizeof(sig));
    // Tagged: the ringtone role (speaker EQ). Plain: an older library, the gain as before.
    int value = (plan == ASB_RING_TAGGED) ? asb_ring_tag(gain) : gain;
    if (woke || value != g_ring_pushed || strcmp(sig, g_ring_sig) != 0) {
        status_t pg = push_gain(g_ring, value);
        if (pg == OK) {
            g_ring_pushed = value;
            snprintf(g_ring_sig, sizeof(g_ring_sig), "%s", sig);
        }
        logline("ringtone: gain=%d%s (status %d)", gain, plan == ASB_RING_TAGGED ? " speaker eq" : "", (int)pg);
    }
}

int main(int /*argc*/, char** /*argv*/) {
    // The wake pipe exists before the handler that writes into it. Without it every wait is
    // the old sleep() (see asb_dsp_wake.h).
    if (!asb_wake_open()) logline("wake pipe unavailable - timed looks and SIGUSR1 only");
    android::ProcessState::self()->startThreadPool();
    signal(SIGUSR1, on_wake);
    ring_def_leftover();

    android::content::AttributionSourceState attributionSource;
    attributionSource.packageName = "asb_dsp";
    attributionSource.uid = static_cast<int32_t>(getuid());
    attributionSource.pid = static_cast<int32_t>(getpid());
    attributionSource.token = android::sp<android::BBinder>::make();

    sp<android::AudioEffect> fx;
    int attached = 0;
    int was_on = -1;
    int fails = 0;   // consecutive failures, counted for the log
    // D6: back off by time, not by count - see ASB_BACKOFF_AFTER_MS.
    struct asb_backoff bo = {0, 0, 0};
    int got = 0;     // what ended the last wait (ASB_WAKE_*), 0 = its timeout
    long long fx_born = 0;   // when the held instance was created (asb_now_ms)
    int pushed_gain = -1;   // gain last handed to the effect over binder
    char pushed_sig[224] = "";  // tunables last handed over, so any edit triggers a push

    for (;;) {
        // One wake-up flag per pass, read once: the ringtone instance and the music instance
        // both act on it.
        int woke = g_wake;
        g_wake = 0;
        // D3: an audio event or audioserver's death (not a settings change: those force a
        // push, these do not). The byte from SIGUSR1 counts as woke even when the flag was
        // already consumed.
        if (got & ASB_WAKE_SIGNAL) woke = 1;
        int evt = got & (ASB_WAKE_EVENT | ASB_WAKE_DEATH);
        if (evt) {
            g_ev_n++;
            if (evt & ASB_WAKE_DEATH) g_ev_deaths++;
            time_t now = time(nullptr);
            struct tm tmv;
            localtime_r(&now, &tmv);
            strftime(g_ev_last, sizeof(g_ev_last), "%H:%M:%S", &tmv);
        }
        got = 0;
        // V66: ask the policy where music goes before the route is judged below. Not after
        // audioserver's death: the policy is not back yet and the call would wait.
        if ((woke || (evt & ASB_WAKE_EVENT)) && !(evt & ASB_WAKE_DEATH)) g_route_stale = 1;
        // D6: a settings change starts the failure count over - it may be the fix.
        if (woke) { asb_backoff_clear(&bo); fails = 0; }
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
        // V66: with the policy lookup the callback stays on here: its next update (Bluetooth
        // connecting, music moving) is answered at once instead of at service.sh's next look.
        int route_ok = route_allows_dsp();
        if (want_on && !route_ok) {
            if (fx != nullptr) {
                logline("released (route not selected)");
                fx.clear(); attached = 0; pushed_gain = -1; pushed_sig[0] = 0;
            }
            policy_syms();
            if (g_devs_for_attr != nullptr) events_on();
            else events_off();
            g_fx_io = 0;
            ring_tick(attributionSource, woke, evt);
            events_publish(0);
            got = asb_wake_wait(60000);
            continue;
        }

        if (!want_on) {
            if (fx != nullptr) { logline("releasing effect (dsp off)"); fx.clear(); attached = 0; pushed_gain = -1; pushed_sig[0] = 0; }
            events_off();
            g_fx_io = 0;
            ring_tick(attributionSource, woke, evt);
            events_publish(0);
            // Nothing to maintain - poll lazily. poll() and nanosleep use CLOCK_MONOTONIC,
            // which does not advance while the device is suspended, so this never wakes the
            // SoC by itself; it simply resumes when the device is already awake.
            got = asb_wake_wait(60000);
            continue;
        }

        // Re-attach whenever the effect is gone: audioserver restarts (including the ones
        // asb_audio_apply.sh fires when the slider moves) tear every effect down.
        bool alive = (fx != nullptr && fx->initCheck() == OK);
        // D3: audioserver's death is reported to us directly now. The instance's own binder
        // may not have heard of it yet (initCheck still OK), so it is treated as lost here
        // rather than kept for the next 30 s look. A late second report of the same death
        // (it comes from two places) must not tear down the instance just re-created for it.
        if (alive && (evt & ASB_WAKE_DEATH) && asb_now_ms() - fx_born > 2000) {
            logline("audioserver died - re-attaching");
            alive = false;
        }
        bool fresh = false;   // created on this pass (it has just asked the policy already)
        if (!alive) {
            if (attached) logline("effect lost (audioserver restart?) - re-attaching");
            fx.clear();
            g_fx_io = 0;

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
                    fx_born = asb_now_ms();
                    fresh = true;
                    if (!attached) logline("attached to session 0 and enabled");
                    attached = 1;
                    fails = 0;
                    asb_backoff_clear(&bo);
                    // D4: where the policy put it (also reconnects the policy client after
                    // an audioserver restart, which turns the port callbacks back on).
                    fx_output_look("attached");
                    if (g_fx_io > 0) logline("music effect on output io %d", g_fx_io);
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
                // load (and log spam) while something else is wrong.
                //
                // D6: by time, not by count. While no effect is held this loop retries every
                // 2 s, so the old limit of ten failures was reached in about 20 s - right after
                // boot, before the audio HAL was ready, that sent the daemon into the 5-minute
                // sleep, and the next music start then played dry for up to five minutes. Now
                // it takes two minutes of failures in a row, and the 5-minute wait ends early
                // on a settings change (SIGUSR1) or an audio event (the HAL or the policy
                // coming up, music starting): that wake-up starts the count over, so it gets
                // two more minutes of retries instead of being ignored.
                if (asb_backoff_fail(&bo, asb_now_ms())) {
                    if (!bo.told) {
                        bo.told = 1;
                        g_ev_backoffs++;
                        logline("failing for %d s (attempt %d) - backing off to 5 min or the next audio event",
                                ASB_BACKOFF_AFTER_MS / 1000, fails);
                    }
                    events_on();
                    ring_tick(attributionSource, woke, evt);
                    events_publish(1);
                    got = asb_wake_wait(300000);
                    if (got || g_wake) { asb_backoff_clear(&bo); fails = 0; }
                    continue;
                }
            }
        }
        // The effect is wanted here: listen to the audio service (D3). After the attach
        // attempt, never before it - like the ringtone look, a registration that stalls
        // (the policy not up yet at boot) must not hold up the music effect. Tried on every
        // pass until it is registered.
        events_on();
        // D4: an audio event while attached - ask the policy where the effect is now.
        // Not after audioserver's death: the policy is not back yet and the call would wait.
        if (fx != nullptr && !fresh && (evt & ASB_WAKE_EVENT) && !(evt & ASB_WAKE_DEATH))
            fx_output_look("audio event");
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
        //
        // D3: the same two timeouts, now as a wait that an audio event, audioserver's death or
        // SIGUSR1 ends at once (asb_dsp_wake.h). A re-attach after an audioserver restart no
        // longer waits for the 30 s look.
        ring_tick(attributionSource, woke, evt);
        events_publish(0);
        got = asb_wake_wait(fx == nullptr ? 2000 : 30000);
    }

    android::IPCThreadState::self()->joinThreadPool();
    return 0;
}
