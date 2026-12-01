// Screenshot hook matrix: the cases asked for after the playback report.
//  1. flags/mask: every combination of the documented SurfaceControl bits.
//  2. JNI registration: exact AOSP signatures, SDK 35/36/37 transaction tables, SDK gate.
//  3. Parcel hygiene: Android 15-17 IWindowSession parcels with real binder objects.
//  4. Partial registration: Magisk-style per-method, NeoZygisk/KriZygisk-style batch,
//     wrapper handed back, one family missing, exceptions left by the provider.
//  5. A/B for content that sets no restriction: stock, ASB with the fix off, ASB with the fix
//     on must hand the framework byte-identical parcels and identical JNI arguments.
// Pinned from android15-qpr2-release, android16-qpr2-release and android17-release:
// core/java/android/view/{IWindowSession.aidl,SurfaceControl.java,WindowManager.java},
// core/java/android/os/BinderProxy.java, core/jni/android_view_SurfaceControl.cpp,
// libs/binder/Parcel.cpp (writeInterfaceToken, flattenBinder, validateReadData).
#include "asb_screenshot_hook.cpp"
#include <cassert>
#include <cstdio>
#include <string>
#include <vector>

namespace {
constexpr int32_t kSyst = ('S' << 24) | ('Y' << 16) | ('S' << 8) | 'T';
constexpr int32_t kFlagSecure = 0x2000;          // WindowManager.LayoutParams.FLAG_SECURE
constexpr int kBinderObject = 24;                // flat_binder_object, 64-bit

// --------------------------------------------------------------- framework stand-ins ----
struct Call { jint code; std::vector<uint8_t> data; int pos; };
std::vector<Call> forwarded;
jboolean framework_transact(JNIEnv *, jobject, jint code, jobject data, jobject reply, jint) {
  auto *p = static_cast<FixtureParcel *>(data);
  forwarded.push_back({code, p->data, p->pos});
  assert(reply == nullptr || static_cast<FixtureParcel *>(reply)->data.empty());
  return 1;
}
struct SurfaceArgs { jint width, height, format, flags; jlong parent; };
std::vector<SurfaceArgs> creates;
std::vector<std::pair<jint, jint>> set_flags;  // (flags, mask)
jlong next_layer = 0x1000;
jlong framework_create(JNIEnv *, jclass, jobject, jstring, jint w, jint h, jint f, jint flags, jlong parent, jobject) {
  creates.push_back({w, h, f, flags, parent}); return next_layer += 0x10;
}
void framework_set_flags(JNIEnv *, jclass, jlong, jlong, jint flags, jint mask) { set_flags.push_back({flags, mask}); }

// ------------------------------------------------------------------ provider models ----
enum class Provider { magisk, batch_fails, wrapper_back, only_set_flags, none, window_pending };
Provider provider = Provider::magisk;
int hook_calls = 0;
std::vector<std::string> hooked_signatures;
bool live_transact = false, live_create = false, live_set_flags = false;
zygisk::Api *api = nullptr;
struct M : zygisk::ModuleBase { void onLoad(zygisk::Api *a, JNIEnv *) override { api = a; } };
bool register_module(zygisk::internal::api_table *, zygisk::internal::module_abi *) { return true; }
void provider_hook(JNIEnv *env, const char *cls, JNINativeMethod *m, int n) {
  ++hook_calls;
  for (int i = 0; i < n; ++i) hooked_signatures.push_back(std::string(cls) + "." + m[i].name + m[i].signature);
  const bool window = !std::strcmp(cls, "android/os/BinderProxy");
  for (int i = 0; i < n; ++i) {
    void *original = window ? reinterpret_cast<void *>(&framework_transact)
                   : !std::strcmp(m[i].name, "nativeCreate") ? reinterpret_cast<void *>(&framework_create)
                   : reinterpret_cast<void *>(&framework_set_flags);
    bool &live = window ? live_transact : !std::strcmp(m[i].name, "nativeCreate") ? live_create : live_set_flags;
    switch (provider) {
      case Provider::magisk:          // RegisterNatives per method, original looked up after
        live = true; m[i].fnPtr = original; break;
      case Provider::window_pending:  // registered, then an exception left behind
        live = true; m[i].fnPtr = original; if (window) env->error = true; break;
      case Provider::batch_fails:     // NeoZygisk/KriZygisk: original read first, batch RegisterNatives failed
        live = false; m[i].fnPtr = original; break;
      case Provider::wrapper_back:    // registered, but our own pointer came back
        live = true; break;
      case Provider::only_set_flags:  // OEM build without nativeCreate of this signature
        if (!window && !std::strcmp(m[i].name, "nativeCreate")) { live = false; m[i].fnPtr = nullptr; }
        else { live = true; m[i].fnPtr = original; }
        break;
      case Provider::none:
        live = false; m[i].fnPtr = nullptr; break;
    }
  }
}
void reset_process() {
  install_result = -1; window_live_without_original = surface_live_without_original = false;
  original_transact = nullptr; original_surface_create = nullptr; original_surface_set_flags = nullptr;
  transaction_count = 0; hook_calls = 0; hooked_signatures.clear();
  live_transact = live_create = live_set_flags = false;
  for (auto &l : protected_layers) l = 0;
  protected_next = 0;
}

// ---------------------------------------------------------- Android 15-17 parcels ----
void put(std::vector<uint8_t> &d, int32_t v) { const auto *b = reinterpret_cast<uint8_t *>(&v); d.insert(d.end(), b, b + 4); }
int32_t at(const std::vector<uint8_t> &d, int pos) { int32_t v; std::memcpy(&v, d.data() + pos, 4); return v; }
struct Built { FixtureParcel parcel; int flags_at = -1; };
// writeInterfaceToken + IWindow (flattenBinder: object + stability) + writeTypedObject(attrs)
// + the method's trailing arguments; relayout2/relayoutAsync2 also carry a SurfaceControl.
Built window_parcel(const char *descriptor, int32_t window_flags, bool attrs_present, int trailing_objects,
                    int32_t window_type = 1) {
  Built b; auto &d = b.parcel.data;
  put(d, 0x40000000); put(d, -1); put(d, kSyst);
  const int n = static_cast<int>(std::strlen(descriptor)); put(d, n);
  for (int i = 0; i < n; ++i) { d.push_back(uint8_t(descriptor[i])); d.push_back(0); }
  d.push_back(0); d.push_back(0); while (d.size() % 4) d.push_back(0);
  b.parcel.objects.push_back(static_cast<int>(d.size()));
  put(d, 0x73622a85); put(d, 0x17f); put(d, 0x11223344); put(d, 0x55667788); put(d, 0); put(d, 0);
  put(d, 0x0c);                                       // binder stability
  put(d, attrs_present ? 1 : 0);
  if (attrs_present) {
    put(d, -1); put(d, -1); put(d, 0); put(d, 0); put(d, window_type);   // width height x y type
    b.flags_at = static_cast<int>(d.size()); put(d, window_flags);
    put(d, 0x2000); put(d, 0x2010); put(d, 1);                // privateFlags softInput cutout: decoys
    for (int i = 0; i < 40; ++i) put(d, 0x2000 + i);           // rest of LayoutParams
  }
  // Requested size, visibility, flags, seq... Without attrs these land where LayoutParams
  // would be, so they are shaped like a plausible secure window: only the null marker
  // may stop the hook from rewriting them.
  if (attrs_present) for (int i = 0; i < 6; ++i) put(d, 0x2000 | i);
  else { put(d, -1); put(d, -1); put(d, 0); put(d, 0); put(d, 1); put(d, kFlagSecure); }
  for (int i = 0; i < trailing_objects; ++i) {
    put(d, 1); b.parcel.objects.push_back(static_cast<int>(d.size()));
    for (int k = 0; k < 6; ++k) put(d, 0x2000);
  }
  b.parcel.pos = 0;
  return b;
}

JNIEnv env;
void install_with(Provider p, jint sdk) {
  reset_process(); provider = p; env.sdk = sdk; env.full_table = true; env.field_lookups.clear();
  (void)asb_screenshot_install(api, &env);
}

// Sends one transaction the way the app would in each A/B arm and returns what the framework saw.
enum class Arm { stock, asb_off, asb_on };
Call run_window(Arm arm, jint code, Built b) {
  forwarded.clear();
  if (arm == Arm::asb_on) { assert(original_transact); wrapped_transact(&env, nullptr, code, &b.parcel, nullptr, 0); }
  else framework_transact(&env, nullptr, code, &b.parcel, nullptr, 0);   // no wrapper registered
  assert(forwarded.size() == 1 && !env.error && env.object_touches == 0);
  return forwarded[0];
}
}  // namespace

int main() {
  zygisk::internal::api_table host{}; host.registerModule = register_module; host.hookJniNativeMethods = provider_hook;
  zygisk::internal::entry_impl<M>(&host, &env); assert(api);
  int checks = 0;

  // ---- 1. flags/mask -------------------------------------------------------------------
  const int32_t bits[] = {0x1, 0x2, 0x4, 0x40, 0x80, 0x100, 0x200, 0x400, 0x800, 0x1000, 0x2000};
  constexpr int kBits = sizeof(bits) / sizeof(bits[0]);
  auto compose = [&](unsigned sel) { int32_t v = 0; for (int i = 0; i < kBits; ++i) if (sel & (1u << i)) v |= bits[i]; return v; };
  for (unsigned f = 0; f < (1u << kBits); ++f) {
    const int32_t flags = compose(f) | 0x20000;   // FX_SURFACE_EFFECT is never touched
    const int32_t out = asb_screenshot::surface_filtered(flags);
    if (flags & 0x800) assert(out == flags);                  // PROTECTED_APP: unchanged
    else assert(out == (flags & ~0xC0));
    for (unsigned m = 0; m < (1u << kBits); ++m) {
      const int32_t mask = compose(m);
      const int32_t set = asb_screenshot::surface_set_filtered(flags, mask);
      assert(set == (flags & ~(mask & 0xC0)));
      assert((set ^ flags) == (flags & mask & 0xC0));         // only masked capture bits differ
      ++checks;
    }
  }
  // Window flag: only FLAG_SECURE, never privateFlags-style neighbours.
  for (int32_t f : {0, kFlagSecure, kFlagSecure | 0x80000, 0x7fffffff, -1})
    assert(asb_screenshot::filtered(f) == (f & ~kFlagSecure));

  // ---- 2. JNI registration -------------------------------------------------------------
  for (jint sdk : {34, 38}) { install_with(Provider::magisk, sdk); assert(hook_calls == 0 && install_result < 0); }
  const std::vector<std::string> expected_sigs = {
    "android/os/BinderProxy.transactNative(ILandroid/os/Parcel;Landroid/os/Parcel;I)Z",
    "android/view/SurfaceControl.nativeCreate(Landroid/view/SurfaceSession;Ljava/lang/String;IIIIJLandroid/os/Parcel;)J",
    "android/view/SurfaceControl.nativeSetFlags(JJII)V"};
  for (jint sdk : {35, 36, 37}) {
    install_with(Provider::magisk, sdk);
    assert(install_result == 1 && hooked_signatures == expected_sigs);
    assert(original_transact && original_surface_create && original_surface_set_flags);
    const unsigned want = sdk == 37 ? 6u : 5u;
    assert(transaction_count == want);
    for (unsigned i = 0; i < want; ++i) assert(window_transaction(jint(1001 + i)));
    bool asked_v2 = false;
    for (auto &f : env.field_lookups) if (f == "TRANSACTION_relayout2" || f == "TRANSACTION_relayoutAsync2") asked_v2 = true;
    assert(asked_v2 == (sdk == 37));                          // SDK 37 only
    ++checks;
  }

  // ---- 3. Parcel hygiene + 5. A/B for unrestricted content --------------------------------
  for (jint sdk : {35, 36, 37}) {
    install_with(Provider::magisk, sdk);
    const int codes = sdk == 37 ? 6 : 5;
    for (int c = 0; c < codes; ++c) {
      const jint code = 1001 + c;
      // AOSP order per release: index 3 and 5 are relayout2/relayoutAsync2 on SDK 37.
      const int surface_arg = (sdk == 37 && (c == 3 || c == 5)) ? 1 : 0;
      // (a) Unrestricted window: three arms identical, nothing read beyond the header.
      for (int32_t wf : {0, 0x01000000 | 0x80 | 0x400, 0x7fffdfff}) {
        Built b = window_parcel("android.view.IWindowSession", wf, true, surface_arg);
        env.reads = env.writes = env.object_touches = 0;
        const Call stock = run_window(Arm::stock, code, b);
        const Call off = run_window(Arm::asb_off, code, b);
        const Call on = run_window(Arm::asb_on, code, b);
        assert(stock.data == b.parcel.data && off.data == stock.data && on.data == stock.data);
        assert(on.pos == 0 && on.code == code && env.writes == 0 && env.reads <= 3);
        ++checks;
      }
      // (b) FLAG_SECURE window: exactly one int differs, at LayoutParams.flags.
      { Built b = window_parcel("android.view.IWindowSession", kFlagSecure | 0x80, true, surface_arg);
        env.object_touches = 0; const Call on = run_window(Arm::asb_on, code, b);
        int diffs = 0; for (size_t i = 0; i < on.data.size(); i += 4) if (at(on.data, int(i)) != at(b.parcel.data, int(i))) { ++diffs; assert(int(i) == b.flags_at); }
        assert(diffs == 1 && at(on.data, b.flags_at) == 0x80 && on.pos == 0 && on.data.size() == b.parcel.data.size()); ++checks; }
      // (c) Null attrs (relayout without a LayoutParams change): untouched.
      { Built b = window_parcel("android.view.IWindowSession", 0, false, surface_arg);
        const Call on = run_window(Arm::asb_on, code, b); assert(on.data == b.parcel.data); ++checks; }
      // (d) Another interface using the same transaction code: untouched. The second
      // descriptor has IWindowSession's length, so only the name comparison rejects it.
      for (const char *other : {"android.app.IActivityTaskManager", "android.view.IWindowSessioX"}) {
        Built b = window_parcel(other, kFlagSecure, true, surface_arg);
        const Call on = run_window(Arm::asb_on, code, b); assert(on.data == b.parcel.data); ++checks; }
      // (h) FLAG_SECURE bit at the flags offset but the record is not a plausible window
      // (type outside 1..2999): untouched.
      { Built b = window_parcel("android.view.IWindowSession", kFlagSecure, true, surface_arg, 5000);
        const Call on = run_window(Arm::asb_on, code, b); assert(on.data == b.parcel.data); ++checks; }
    }
    // (e) A code that is not a window transaction: not even read.
    { Built b = window_parcel("android.view.IWindowSession", kFlagSecure, true, 0);
      env.reads = 0; const Call on = run_window(Arm::asb_on, 7, b); assert(on.data == b.parcel.data && env.reads == 0); }
    // (f) Truncated parcel ending inside the attrs: untouched, position restored.
    { Built b = window_parcel("android.view.IWindowSession", kFlagSecure, true, 0); b.parcel.data.resize(b.flags_at + 2);
      const Call on = run_window(Arm::asb_on, 1001, b); assert(on.data == b.parcel.data && on.pos == 0); }
    // (g) Non-zero caller position is restored exactly.
    { Built b = window_parcel("android.view.IWindowSession", kFlagSecure, true, 0); b.parcel.pos = 36;
      const Call on = run_window(Arm::asb_on, 1001, b); assert(on.pos == 36); }

    // Surfaces: unrestricted creation/set-flags arguments are identical in every arm.
    for (int32_t f : {0x4, 0x4 | 0x400, 0x4 | 0x100 | 0x4000, 0x20000, 0x8000 | 0x4}) {
      creates.clear(); framework_create(&env, nullptr, nullptr, nullptr, 1080, 607, 1, f, 7, nullptr);
      wrapped_surface_create(&env, nullptr, nullptr, nullptr, 1080, 607, 1, f, 7, nullptr);
      assert(creates.size() == 2 && creates[0].flags == creates[1].flags && creates[1].width == 1080 && creates[1].parent == 7);
    }
    // SurfaceView updates: setOpaque, setSecure(false), hide/show - all forwarded verbatim.
    for (auto fm : std::vector<std::pair<jint, jint>>{{0x2, 0x2}, {0, 0x80}, {0, 0x40}, {0x1, 0x1}, {0, 0x1}}) {
      set_flags.clear(); wrapped_surface_set_flags(&env, nullptr, 1, 2, fm.first, fm.second);
      assert(set_flags.size() == 1 && set_flags[0] == fm);
    }
    // Protected layer: creation and later setSecure(true) both reach SurfaceFlinger unchanged.
    { creates.clear(); set_flags.clear();
      const jlong layer = wrapped_surface_create(&env, nullptr, nullptr, nullptr, 1, 1, 1, 0x800 | 0x80 | 0x4, 0, nullptr);
      assert(creates.back().flags == (0x800 | 0x80 | 0x4));
      wrapped_surface_set_flags(&env, nullptr, 1, layer, 0x80, 0x80); assert(set_flags.back() == std::make_pair(0x80, 0x80));
      const jlong plain = wrapped_surface_create(&env, nullptr, nullptr, nullptr, 1, 1, 1, 0x80 | 0x4, 0, nullptr);
      assert(creates.back().flags == 0x4);
      wrapped_surface_set_flags(&env, nullptr, 1, plain, 0x80, 0x80); assert(set_flags.back() == std::make_pair(0, 0x80)); }
    // Protected-layer table is bounded: 40 protected layers, then ordinary ones still filtered.
    { for (int i = 0; i < 40; ++i) wrapped_surface_create(&env, nullptr, nullptr, nullptr, 1, 1, 1, 0x800, 0, nullptr);
      set_flags.clear(); wrapped_surface_set_flags(&env, nullptr, 1, 0x7, 0x80, 0x80); assert(set_flags.back() == std::make_pair(0, 0x80)); }
  }

  // ---- 4. Partial registration ---------------------------------------------------------
  // Batch registration failed after the provider read the originals: the module is told
  // "installed" (keeps the library mapped, harmless) although no wrapper is live. This cannot
  // be detected from the module; it is why a selected package is never proof of a hook.
  install_with(Provider::batch_fails, 37);
  assert(install_result == 1 && !live_transact && !live_create && !live_set_flags);
  // Wrapper handed back: live wrappers without originals keep the library mapped.
  install_with(Provider::wrapper_back, 37);
  assert(install_result == 1 && window_live_without_original && surface_live_without_original);
  assert(!original_transact && !original_surface_create && !original_surface_set_flags);
  // Only nativeSetFlags exists on this build: window + setFlags hooked, creation untouched.
  install_with(Provider::only_set_flags, 36);
  assert(install_result == 1 && original_transact && !original_surface_create && original_surface_set_flags && !live_create);
  // Nothing registered anywhere: not installed, the caller may unload.
  install_with(Provider::none, 35);
  assert(install_result == 0 && !window_live_without_original && !surface_live_without_original);
  // Exception left by the provider after a successful registration: cleared, original kept,
  // surface hooks still attempted with a clean JNIEnv.
  install_with(Provider::window_pending, 37);
  assert(install_result == 1 && original_transact && original_surface_create && !env.error);
  // Second install in the same process: no new registration, same answer.
  { const int before = hook_calls; assert(asb_screenshot_install(api, &env) && hook_calls == before); }

  std::printf("matrix: %d checks, SDK 35/36/37 tables, %d flag/mask combinations\n", checks, (1 << kBits) * (1 << kBits));
  return 0;
}
