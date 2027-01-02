#!/system/bin/sh
# "Wi-Fi for chosen apps": the list of apps that see Wi-Fi while the phone is on mobile data.
# status | list | add USER PACKAGE | remove USER PACKAGE | clear | publish. The list is written by
# the same transactional helper as the screenshot fix; the Zygisk library reads the published copy
# (zygisk/wifi_view.policy) when an app starts. Missing list = off.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
ASB_APP_POLICY=wifi_view MODDIR="$MODDIR" exec sh "$MODDIR/runtime/asb_screenshot_policy.sh" "$@"
