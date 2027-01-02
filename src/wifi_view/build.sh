#!/bin/sh
# Builds zygisk/wifi_view.dex from src/wifi_view/asb/WifiView.java: the code the Zygisk library
# loads into the apps chosen in "Wi-Fi for chosen apps". Same tools and rules as
# src/btcodec/build.sh: the runner's Android SDK, public classes only at compile time.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
[ -n "$SDK" ] && [ -d "$SDK" ] || { echo "wifi_view: Android SDK not found" >&2; exit 1; }
JAR="$(ls -d "$SDK"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -1)"
D8="$(ls -d "$SDK"/build-tools/*/d8 2>/dev/null | sort -V | tail -1)"
[ -n "$JAR" ] && [ -f "$JAR" ] || { echo "wifi_view: android.jar not found" >&2; exit 1; }
[ -n "$D8" ] && [ -x "$D8" ] || { echo "wifi_view: d8 not found" >&2; exit 1; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/classes" "$TMP/dex" "$ROOT/zygisk"
javac --release 8 -nowarn -cp "$JAR" -d "$TMP/classes" "$ROOT"/src/wifi_view/asb/WifiView.java
"$D8" --release --min-api 33 --lib "$JAR" --output "$TMP/dex" $(find "$TMP/classes" -name '*.class')
install -m 0644 "$TMP/dex/classes.dex" "$ROOT/zygisk/wifi_view.dex"
echo "wifi_view: zygisk/wifi_view.dex ($(wc -c < "$ROOT/zygisk/wifi_view.dex") bytes) from $(basename "$(dirname "$JAR")"), d8 $(basename "$(dirname "$D8")")"
