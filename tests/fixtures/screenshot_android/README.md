# ASB screenshot test app (source only)

Gradle: Android SDK platform 35, a JDK 17+, Gradle 8.9+ with Android Gradle Plugin 8.7.3;
from this directory run `gradle :app:assembleDebug` (network access needed for Gradle).
Without Gradle the sources also build with the SDK tools alone (javac against the
platform's `android.jar`, `aapt2 link` with `package="org.asb.capturefixture"`, `d8`,
`zipalign`, `apksigner`); they compile warning-free against SDK 35, 36 and 37. Install the
debug APK only on a test device. This directory is not a module payload and no prebuilt
APK is supplied.

The frame clock is an ordinary, unprotected SurfaceView layer that draws its own frame
number (digits and a 16-bit bar code). When Android reports a screenshot of the window
(`Activity.ScreenCaptureCallback`, permission `DETECT_SCREEN_CAPTURE`), the app lists the
clock frame and the local video position at that moment; it also lists the frame shown when
it left the foreground, which the Recents thumbnail should contain. Compare those numbers
with the image: a different frame or scene is not a successful capture.

Use an ordinary local, unprotected video chosen via the system picker. Run the three arms
in `docs/screenshot-fix-test-protocol.md` (stock, ASB with the app unselected, ASB with the
app selected), each after a cold start. The restricted controls (FLAG_SECURE, secure
SurfaceViews, transaction flags, `:player` process) exercise the fix's original purpose;
the reflection-based transaction probes may be blocked by hidden-API rules and report
unavailable; unavailable is not a pass. `SurfaceView.setSecure` is set before attachment.

Record only saved / denied / black_video_only / black_entire_image / error / unknown,
and fill `tools/asb_screenshot_matrix.py --template`. The app does not capture or export
screenshots, video, accounts, or identifiers.
