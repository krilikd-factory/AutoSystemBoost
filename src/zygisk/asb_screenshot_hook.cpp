#include "zygisk.hpp"
#include "asb_screenshot_filter.h"
#include <cstdint>
#include <cstring>
#include <mutex>

namespace {
using Transact = jboolean (*)(JNIEnv *, jobject, jint, jobject, jobject, jint);
Transact original_transact = nullptr;
using SurfaceCreate = jlong (*)(JNIEnv *, jclass, jobject, jstring, jint, jint, jint, jint, jlong, jobject);
using SurfaceSetFlags = void (*)(JNIEnv *, jclass, jlong, jlong, jint, jint);
SurfaceCreate original_surface_create = nullptr;
SurfaceSetFlags original_surface_set_flags = nullptr;
// A wrapper the provider registered without handing back the original (it returned our own
// pointer): the wrapper is live, so the library must stay mapped even though nothing useful
// can be forwarded. Counted separately so it is never reported as a working hook.
bool window_live_without_original = false;
bool surface_live_without_original = false;
// asb_screenshot_install runs once per process. A second registration would make the
// provider hand back our own wrapper as the "original" and lose the real one.
int install_result = -1;

// Layers created with PROTECTED_APP are left exactly as the app made them; a later
// Transaction.setFlags on such a layer is forwarded unchanged as well. A released handle
// that is reused by a new layer only means that layer also keeps stock behaviour.
constexpr unsigned kProtectedSlots = 32;
std::mutex protected_lock;
jlong protected_layers[kProtectedSlots]{};
unsigned protected_next = 0;
void remember_protected(jlong layer) {
    if (!layer) return;
    std::lock_guard<std::mutex> guard(protected_lock);
    for (jlong existing : protected_layers) if (existing == layer) return;
    protected_layers[protected_next] = layer;
    protected_next = (protected_next + 1) % kProtectedSlots;
}
bool is_protected(jlong layer) {
    if (!layer) return false;
    std::lock_guard<std::mutex> guard(protected_lock);
    for (jlong existing : protected_layers) if (existing == layer) return true;
    return false;
}

jlong wrapped_surface_create(JNIEnv *env, jclass cls, jobject session, jstring name,
                             jint width, jint height, jint format, jint flags,
                             jlong parent, jobject metadata) {
    if (!original_surface_create) return 0;
    const jlong layer = original_surface_create(env, cls, session, name, width, height, format,
                                                asb_screenshot::surface_filtered(flags), parent, metadata);
    if (flags & asb_screenshot::kSurfaceProtectedApp) remember_protected(layer);
    return layer;
}
void wrapped_surface_set_flags(JNIEnv *env, jclass cls, jlong transaction, jlong surface,
                               jint flags, jint mask) {
    if (!original_surface_set_flags) return;
    // Preserve the caller's mask and every unrelated bit; masked capture flags
    // are explicitly cleared instead of being applied to the layer.
    // The protected-layer table is consulted only when the filter would change something
    // (setSecure/setSkipScreenshot(true)); setOpaque, show and hide never take the lock.
    const jint filtered = asb_screenshot::surface_set_filtered(flags, mask);
    original_surface_set_flags(env, cls, transaction, surface,
                               filtered != flags && is_protected(surface) ? flags : filtered, mask);
}
jmethodID get_position = nullptr, set_position = nullptr, get_size = nullptr;
jmethodID read_int = nullptr, write_int = nullptr, read_string = nullptr;
jint window_transactions[8]{};
unsigned transaction_count = 0;

bool clean(JNIEnv *env) {
    if (!env->ExceptionCheck()) return true;
    env->ExceptionClear();
    return false;
}
bool window_transaction(jint code) {
    for (unsigned i = 0; i < transaction_count; ++i) if (window_transactions[i] == code) return true;
    return false;
}

// Inspect a possible interface token without interpreting an arbitrary Parcel
// string length. The caller restores dataPosition before returning.
bool interface_at(JNIEnv *env, jobject parcel, jint offset, jint size, jint &end) {
    static constexpr char name[] = "android.view.IWindowSession";
    constexpr jint chars = sizeof(name) - 1;
    if (offset < 0 || size < offset || size - offset < 4 + 2 * (chars + 1)) return false;
    env->CallVoidMethod(parcel, set_position, offset);
    if (!clean(env)) return false;
    const jint actual_length = env->CallIntMethod(parcel, read_int);
    if (!clean(env) || actual_length != chars) return false;
    env->CallVoidMethod(parcel, set_position, offset);
    if (!clean(env)) return false;
    jstring value = static_cast<jstring>(env->CallObjectMethod(parcel, read_string));
    if (!clean(env) || !value) return false;
    const char *text = env->GetStringUTFChars(value, nullptr);
    const bool ok = text && asb_screenshot::is_window_session(text);
    if (text) env->ReleaseStringUTFChars(value, text);
    env->DeleteLocalRef(value);
    if (!clean(env) || !ok) return false;
    end = env->CallIntMethod(parcel, get_position);
    return clean(env) && end >= 0 && end <= size;
}

void adjust_window(JNIEnv *env, jobject parcel, jint code) {
    if (!parcel || !window_transaction(code) || env->ExceptionCheck()) return;
    const jint saved = env->CallIntMethod(parcel, get_position);
    if (!clean(env)) return;
    const jint size = env->CallIntMethod(parcel, get_size);
    if (!clean(env) || size < 0 || size > 1024 * 1024) return;
    jint token_end = -1;
    // Android 11+ (all of SDK 35-37) writes strict-mode policy, work-source uid and the
    // 'SYST' header before the descriptor, so the token starts at 12. Offset 4 is the
    // work-source uid on these releases; reading it only added a read to every match.
    const bool identified = interface_at(env, parcel, 12, size, token_end);
    if (identified && token_end <= size - 56) {
        // Android 15–17, 64-bit binder object followed by the typed-object marker.
        env->CallVoidMethod(parcel, set_position, token_end + 28);
        bool marker = false;
        if (clean(env)) {
            const jint value = env->CallIntMethod(parcel, read_int);
            marker = clean(env) && value == 1;
        }
        if (marker) {
            asb_screenshot::WindowFields w{};
            // Most windows are not secure. Check the flag first so normal
            // window transactions avoid five JNI reads and all writes.
            env->CallVoidMethod(parcel, set_position, token_end + 52);
            bool complete = clean(env);
            if (complete) { w.flags = env->CallIntMethod(parcel, read_int); complete = clean(env); }
            if (complete && (w.flags & asb_screenshot::kSecure)) {
                env->CallVoidMethod(parcel, set_position, token_end + 32);
                complete = clean(env);
                int32_t *values[] = {&w.width, &w.height, &w.x, &w.y, &w.type};
                for (auto value : values) {
                    if (!complete) break;
                    *value = env->CallIntMethod(parcel, read_int);
                    complete = clean(env);
                }
            } else complete = false;
            if (complete && asb_screenshot::candidate(w)) {
                env->CallVoidMethod(parcel, set_position, token_end + 52);
                if (clean(env)) { env->CallVoidMethod(parcel, write_int, asb_screenshot::filtered(w.flags)); clean(env); }
            }
        }
    }
    env->CallVoidMethod(parcel, set_position, saved);
    clean(env);
}

jboolean wrapped_transact(JNIEnv *env, jobject self, jint code, jobject data, jobject reply, jint flags) {
    if (original_transact) {
        adjust_window(env, data, code);
        return original_transact(env, self, code, data, reply, flags);
    }
    return JNI_FALSE;
}
}

static bool install_window_hook(zygisk::Api *api, JNIEnv *env, jint sdk) {
    jclass session = env->FindClass("android/view/IWindowSession$Stub");
    if (!clean(env) || !session) return false;
    const char *fields[] = {"TRANSACTION_addToDisplay", "TRANSACTION_addToDisplayAsUser",
        "TRANSACTION_addToDisplayWithoutInputChannel", "TRANSACTION_relayoutLegacy", "TRANSACTION_relayout", "TRANSACTION_relayoutAsync",
        "TRANSACTION_relayout2", "TRANSACTION_relayoutAsync2"};
    transaction_count = 0;
    for (const char *field : fields) {
        // Android 17 adds these variants with the same leading window and attrs.
        if (sdk != 37 && (!std::strcmp(field, "TRANSACTION_relayout2") ||
                          !std::strcmp(field, "TRANSACTION_relayoutAsync2"))) continue;
        jfieldID id = env->GetStaticFieldID(session, field, "I");
        if (!clean(env) || !id) continue;
        const jint value = env->GetStaticIntField(session, id);
        if (clean(env) && value > 0) window_transactions[transaction_count++] = value;
    }
    env->DeleteLocalRef(session);
    if (!transaction_count) return false;

    jclass parcel = env->FindClass("android/os/Parcel");
    if (!clean(env) || !parcel) return false;
    auto lookup = [env, parcel](const char *name, const char *signature) -> jmethodID {
        jmethodID id = env->GetMethodID(parcel, name, signature);
        return clean(env) ? id : nullptr;
    };
    get_position = lookup("dataPosition", "()I");
    set_position = lookup("setDataPosition", "(I)V");
    get_size = lookup("dataSize", "()I");
    read_int = lookup("readInt", "()I");
    write_int = lookup("writeInt", "(I)V");
    read_string = lookup("readString", "()Ljava/lang/String;");
    const bool ready = get_position && set_position && get_size && read_int && write_int && read_string;
    env->DeleteLocalRef(parcel);
    if (!ready) return false;
    JNINativeMethod methods[] = {{const_cast<char *>("transactNative"),
        const_cast<char *>("(ILandroid/os/Parcel;Landroid/os/Parcel;I)Z"), reinterpret_cast<void *>(&wrapped_transact)}};
    api->hookJniNativeMethods(env, "android/os/BinderProxy", methods, 1);
    // A returned original means the wrapper is registered, even if the hook call also left
    // an exception pending. Keep that original (as the surface path does): dropping it left
    // a live wrapper that failed every binder call, and reported "not installed" so the
    // caller could unload the library under it.
    if (methods[0].fnPtr == reinterpret_cast<void *>(&wrapped_transact))
        window_live_without_original = true;
    else if (methods[0].fnPtr)
        original_transact = reinterpret_cast<Transact>(methods[0].fnPtr);
    clean(env);
    return original_transact != nullptr;
}
static bool install_surface_hooks(zygisk::Api *api, JNIEnv *env);

// Called after specialize only in an explicitly selected regular app process.
bool asb_screenshot_install(zygisk::Api *api, JNIEnv *env) {
    if (!api || !env || env->ExceptionCheck() || !api->supportsJniHooks()) return false;
    jclass build = env->FindClass("android/os/Build$VERSION");
    if (!clean(env) || !build) return false;
    jfieldID sdk_field = env->GetStaticFieldID(build, "SDK_INT", "I");
    if (!clean(env) || !sdk_field) { env->DeleteLocalRef(build); return false; }
    const jint sdk = env->GetStaticIntField(build, sdk_field);
    env->DeleteLocalRef(build);
    if (!clean(env) || !asb_screenshot::supported(sdk, sizeof(void *))) return false;

    if (install_result >= 0) return install_result != 0;
    const bool window_hooked = install_window_hook(api, env, sdk);
    const bool surface_hooked = install_surface_hooks(api, env);
    // "Installed" tells the caller to keep the library mapped. A wrapper that is live without
    // its original must keep it mapped too: unloading would leave ART calling unmapped code.
    install_result = (window_hooked || surface_hooked || window_live_without_original ||
                      surface_live_without_original) ? 1 : 0;
    return install_result != 0;
}
static bool install_surface_hooks(zygisk::Api *api, JNIEnv *env) {
    // Surface layers may be protected independently of their owning window.
    // Resolve exact registered JNI signatures; unavailable OEM methods remain
    // untouched. Once any hook is installed the module must stay loaded.
    JNINativeMethod surface_methods[] = {
        {const_cast<char *>("nativeCreate"),
         const_cast<char *>("(Landroid/view/SurfaceSession;Ljava/lang/String;IIIIJLandroid/os/Parcel;)J"),
         reinterpret_cast<void *>(&wrapped_surface_create)},
        {const_cast<char *>("nativeSetFlags"), const_cast<char *>("(JJII)V"),
         reinterpret_cast<void *>(&wrapped_surface_set_flags)}
    };
    api->hookJniNativeMethods(env, "android/view/SurfaceControl", surface_methods, 2);
    const bool surface_clean = clean(env);
    // Some runtimes may hook a subset even when another signature is absent.
    // Never discard a valid original merely because a later lookup failed.
    if (surface_methods[0].fnPtr == reinterpret_cast<void *>(&wrapped_surface_create))
        surface_live_without_original = true;
    else if (surface_methods[0].fnPtr)
        original_surface_create = reinterpret_cast<SurfaceCreate>(surface_methods[0].fnPtr);
    if (surface_methods[1].fnPtr == reinterpret_cast<void *>(&wrapped_surface_set_flags))
        surface_live_without_original = true;
    else if (surface_methods[1].fnPtr)
        original_surface_set_flags = reinterpret_cast<SurfaceSetFlags>(surface_methods[1].fnPtr);
    (void)surface_clean;
    return original_surface_create || original_surface_set_flags;
}
