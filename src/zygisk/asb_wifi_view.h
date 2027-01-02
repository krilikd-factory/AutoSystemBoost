#pragma once
#include <jni.h>
#include <cstring>
#include <string>

// "Wi-Fi for chosen apps": loads zygisk/wifi_view.dex (src/wifi_view/asb/WifiView.java) into a
// selected app before its own code runs. The Java side does the work and names the framework
// members it needs in WifiView.NEED; they are resolved here because an app class may not look up
// hidden members, while this code still runs under the zygote's own frame. No native hook stays,
// so the library itself can be unloaded afterwards.
namespace asb_wifi_view {
constexpr size_t kMaxDexBytes = 256 * 1024;
constexpr jint kMaxMembers = 64;
inline bool supported(int sdk) { return sdk >= 35 && sdk <= 37; }
inline bool dex_valid(const char *data, size_t n) { return data && n > 112 && n <= kMaxDexBytes && std::memcmp(data, "dex\n0", 5) == 0; }

inline bool failed(JNIEnv *env) {
    if (!env->ExceptionCheck()) return false;
    env->ExceptionClear();
    return true;
}

// "kind class name signature", see WifiView.NEED. Null when the member is not there.
inline jobject member(JNIEnv *env, const std::string &spec) {
    const size_t a = spec.find(' '), b = a == std::string::npos ? a : spec.find(' ', a + 1),
                 c = b == std::string::npos ? b : spec.find(' ', b + 1);
    if (a != 1 || c == std::string::npos) return nullptr;
    const std::string cls = spec.substr(2, b - 2), name = spec.substr(b + 1, c - b - 1), sig = spec.substr(c + 1);
    jclass k = env->FindClass(cls.c_str());
    if (failed(env) || !k) return nullptr;
    jobject r = nullptr;
    const bool is_static = spec[0] == 'f' || spec[0] == 'm';
    if (spec[0] == 'F' || spec[0] == 'f') {
        jfieldID id = is_static ? env->GetStaticFieldID(k, name.c_str(), sig.c_str()) : env->GetFieldID(k, name.c_str(), sig.c_str());
        if (!failed(env) && id) r = env->ToReflectedField(k, id, is_static);
    } else if (spec[0] == 'M' || spec[0] == 'm') {
        jmethodID id = is_static ? env->GetStaticMethodID(k, name.c_str(), sig.c_str()) : env->GetMethodID(k, name.c_str(), sig.c_str());
        if (!failed(env) && id) r = env->ToReflectedMethod(k, id, is_static);
    }
    if (failed(env)) r = nullptr;
    env->DeleteLocalRef(k);
    return r;
}

inline bool start(JNIEnv *env, jclass helper) {
    jfieldID need_id = env->GetStaticFieldID(helper, "NEED", "[Ljava/lang/String;");
    if (failed(env) || !need_id) return false;
    jobjectArray need = static_cast<jobjectArray>(env->GetStaticObjectField(helper, need_id));
    if (failed(env) || !need) return false;
    const jint n = env->GetArrayLength(need);
    jclass object = env->FindClass("java/lang/Object");
    if (failed(env) || !object || n <= 0 || n > kMaxMembers) return false;
    jobjectArray out = env->NewObjectArray(n, object, nullptr);
    if (failed(env) || !out) return false;
    for (jint i = 0; i < n; ++i) {
        jstring js = static_cast<jstring>(env->GetObjectArrayElement(need, i));
        const char *s = js ? env->GetStringUTFChars(js, nullptr) : nullptr;
        if (!s) { failed(env); return false; }
        const std::string spec(s);
        env->ReleaseStringUTFChars(js, s);
        jobject m = nullptr;
        for (size_t at = 0; !m && at <= spec.size();) {   // forms of one member, parted by "|"
            size_t end = spec.find('|', at);
            if (end == std::string::npos) end = spec.size();
            m = member(env, spec.substr(at, end - at));
            at = end + 1;
        }
        if (!m) return false;
        env->SetObjectArrayElement(out, i, m);
        if (failed(env)) return false;
        env->DeleteLocalRef(m);
        env->DeleteLocalRef(js);
    }
    jmethodID install = env->GetStaticMethodID(helper, "install", "([Ljava/lang/Object;)Z");
    if (failed(env) || !install) return false;
    const jboolean ok = env->CallStaticBooleanMethod(helper, install, out);
    return !failed(env) && ok;
}

inline int sdk_int(JNIEnv *env) {
    jclass v = env->FindClass("android/os/Build$VERSION");
    if (failed(env) || !v) return 0;
    jfieldID f = env->GetStaticFieldID(v, "SDK_INT", "I");
    if (failed(env) || !f) return 0;
    const jint sdk = env->GetStaticIntField(v, f);
    return failed(env) ? 0 : sdk;
}

// The framework's own loader is the parent: the helper sees only the platform, and the app's
// loader never sees the helper.
inline jclass load(JNIEnv *env, const std::string &dex) {
    jclass clsClass = env->FindClass("java/lang/Class"), loaderClass = env->FindClass("dalvik/system/InMemoryDexClassLoader"),
           sm = env->FindClass("android/os/ServiceManager"), bb = env->FindClass("java/nio/ByteBuffer");
    if (failed(env) || !clsClass || !loaderClass || !sm || !bb) return nullptr;
    jmethodID getLoader = env->GetMethodID(clsClass, "getClassLoader", "()Ljava/lang/ClassLoader;");
    jmethodID wrap = failed(env) ? nullptr : env->GetStaticMethodID(bb, "wrap", "([B)Ljava/nio/ByteBuffer;");
    jmethodID init = failed(env) ? nullptr : env->GetMethodID(loaderClass, "<init>", "(Ljava/nio/ByteBuffer;Ljava/lang/ClassLoader;)V");
    jmethodID loadClass = failed(env) ? nullptr : env->GetMethodID(loaderClass, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
    if (failed(env) || !getLoader || !wrap || !init || !loadClass) return nullptr;
    jobject parent = env->CallObjectMethod(sm, getLoader);
    if (failed(env) || !parent) return nullptr;
    jbyteArray bytes = env->NewByteArray(static_cast<jsize>(dex.size()));
    if (failed(env) || !bytes) return nullptr;
    env->SetByteArrayRegion(bytes, 0, static_cast<jsize>(dex.size()), reinterpret_cast<const jbyte *>(dex.data()));
    jobject buffer = failed(env) ? nullptr : env->CallStaticObjectMethod(bb, wrap, bytes);
    if (failed(env) || !buffer) return nullptr;
    jobject loader = env->NewObject(loaderClass, init, buffer, parent);
    if (failed(env) || !loader) return nullptr;
    jstring name = env->NewStringUTF("asb.WifiView");
    if (failed(env) || !name) return nullptr;
    jobject c = env->CallObjectMethod(loader, loadClass, name);
    return failed(env) ? nullptr : static_cast<jclass>(c);
}
}
