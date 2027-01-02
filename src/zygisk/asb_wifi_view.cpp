#include "asb_wifi_view.h"

bool asb_wifi_view_install(JNIEnv *env, const std::string &dex) {
    if (!env || !asb_wifi_view::dex_valid(dex.data(), dex.size())) return false;
    if (env->PushLocalFrame(192) != 0) { asb_wifi_view::failed(env); return false; }
    bool ok = asb_wifi_view::supported(asb_wifi_view::sdk_int(env));
    if (ok) {
        jclass helper = asb_wifi_view::load(env, dex);
        ok = helper && asb_wifi_view::start(env, helper);
    }
    env->PopLocalFrame(nullptr);
    return ok;
}
