#!/usr/bin/env bash
# Builds the capture fixture APK with the Android SDK tools alone (javac, aapt2, d8, zipalign,
# apksigner), for hosts where Gradle cannot fetch the Android Gradle Plugin.
# usage: build_without_gradle.sh <sdk dir> <platform api> <build-tools version> <out dir>
# The APK is signed with a throwaway debug key created in <out dir>; install it only on a test
# device. Nothing in this directory is part of the ASB module.
set -euo pipefail
SDK="$1"; API="$2"; BTV="$3"; OUT="$4"
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
SRC="$HERE/app/src/main"; BT="$SDK/build-tools/$BTV"
JAR="$(ls -d "$SDK"/platforms/android-"$API"*/android.jar 2>/dev/null | head -1)"
[ -f "$JAR" ] || { echo "android.jar for API $API not found under $SDK/platforms" >&2; exit 1; }
W="$OUT/work"; rm -rf "$W"; mkdir -p "$W/classes" "$W/dex"
javac -Xlint:all,-options -Werror --release 17 -classpath "$JAR" -d "$W/classes" "$SRC"/java/org/asb/capturefixture/*.java
# Gradle injects the package from build.gradle's namespace; aapt2 needs it in the manifest.
sed 's|<manifest xmlns:android="http://schemas.android.com/apk/res/android">|<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="org.asb.capturefixture">|' \
  "$SRC/AndroidManifest.xml" > "$W/AndroidManifest.xml"
"$BT/aapt2" link -o "$W/base.apk" -I "$JAR" --manifest "$W/AndroidManifest.xml" \
  --min-sdk-version 35 --target-sdk-version 35 --version-code 1 --version-name 1.0
"$BT/d8" --min-api 35 --output "$W/dex" --lib "$JAR" $(find "$W/classes" -name '*.class')
cp "$W/base.apk" "$W/unsigned.apk"; (cd "$W/dex" && zip -q -j ../unsigned.apk classes.dex)
"$BT/zipalign" -f 4 "$W/unsigned.apk" "$W/aligned.apk"
KS="$OUT/debug.keystore"
[ -f "$KS" ] || keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias androiddebugkey \
  -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=ASB capture fixture debug" >/dev/null 2>&1
APK="$OUT/asb-capture-fixture.apk"
"$BT/apksigner" sign --ks "$KS" --ks-pass pass:android --out "$APK" "$W/aligned.apk"
"$BT/apksigner" verify "$APK"
rm -rf "$W"
echo "$APK"
