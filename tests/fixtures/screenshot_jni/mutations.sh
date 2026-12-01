#!/bin/sh
# Each mutation reverts or weakens one property of the screenshot hook; matrix.cpp must fail
# on every one (and pass on the unmodified tree). usage: mutations.sh <repo root>
set -eu
ROOT="$1"; W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
fail=0
mutate() {
  name="$1"; shift
  cp "$ROOT"/src/zygisk/asb_screenshot_filter.h "$ROOT"/src/zygisk/zygisk.hpp "$ROOT"/src/zygisk/asb_screenshot_hook.cpp "$W/"
  python3 -I - "$W" "$@" <<'PY'
import sys
w = sys.argv[1]; a = sys.argv[2:]
for i in range(0, len(a), 3):
    f, old, new = a[i:i+3]; p = w + '/' + f; s = open(p).read()
    if old not in s: sys.exit('mutation anchor missing in %s: %r' % (f, old[:60]))
    open(p, 'w').write(s.replace(old, new, 1))
PY
  g++ -std=c++17 -O1 -w -I"$ROOT/tests/fixtures/screenshot_jni" -I"$W" "$ROOT/tests/fixtures/screenshot_jni/matrix.cpp" -o "$W/m" \
    || { echo "FAIL mutation did not compile: $name"; fail=1; return; }
  if "$W/m" >/dev/null 2>&1; then echo "FAIL mutation survived: $name"; fail=1; fi
}
mutate "no PROTECTED_APP creation guard" asb_screenshot_filter.h "if (flags & kSurfaceProtectedApp) return flags;" ""
mutate "setFlags ignores protected layers" asb_screenshot_hook.cpp "filtered != flags && is_protected(surface) ? flags : filtered" "filtered"
mutate "offset-4 token probe" asb_screenshot_hook.cpp "const bool identified = interface_at(env, parcel, 12, size, token_end);" "const bool identified = interface_at(env, parcel, 4, size, token_end) || interface_at(env, parcel, 12, size, token_end);"
mutate "unload under a live wrapper" asb_screenshot_hook.cpp "install_result = (window_hooked || surface_hooked || window_live_without_original ||
                      surface_live_without_original) ? 1 : 0;" "install_result = (window_hooked || surface_hooked) ? 1 : 0;"
mutate "no once-per-process guard" asb_screenshot_hook.cpp "if (install_result >= 0) return install_result != 0;" ""
mutate "flags written at +48" asb_screenshot_hook.cpp "env->CallVoidMethod(parcel, set_position, token_end + 52);
                if (clean(env))" "env->CallVoidMethod(parcel, set_position, token_end + 48);
                if (clean(env))"
mutate "typed-object marker ignored" asb_screenshot_hook.cpp "marker = clean(env) && value == 1;" "marker = clean(env);"
mutate "setFlags mask ignored" asb_screenshot_filter.h "return flags & ~(mask & (kSurfaceSecure | kSurfaceSkipScreenshot));" "return flags & ~(kSurfaceSecure | kSurfaceSkipScreenshot);"
mutate "dataPosition not restored" asb_screenshot_hook.cpp "    env->CallVoidMethod(parcel, set_position, saved);
    clean(env);" "    clean(env);"
mutate "relayout2 outside SDK 37" asb_screenshot_hook.cpp "if (sdk != 37 &&" "if (false &&"
mutate "SDK gate widened to 34" asb_screenshot_filter.h "sdk >= 35 && sdk <= 37" "sdk >= 34 && sdk <= 37"
mutate "PROTECTED_APP bit stripped" asb_screenshot_filter.h "if (flags & kSurfaceProtectedApp) return flags;
    return flags & ~(kSurfaceSecure | kSurfaceSkipScreenshot);" "return flags & ~(kSurfaceSecure | kSurfaceSkipScreenshot | kSurfaceProtectedApp);"
mutate "descriptor not compared" asb_screenshot_filter.h 'return descriptor && std::strcmp(descriptor, "android.view.IWindowSession") == 0;' 'return descriptor != nullptr;'
mutate "window plausibility check off" asb_screenshot_hook.cpp "if (complete && asb_screenshot::candidate(w)) {" "if (complete) {"
mutate "mask rewritten" asb_screenshot_hook.cpp "filtered != flags && is_protected(surface) ? flags : filtered, mask);" "filtered != flags && is_protected(surface) ? flags : filtered, mask | 0xC0);"
[ "$fail" = 0 ] && echo "mutations: 15 of 15 killed"
exit "$fail"
