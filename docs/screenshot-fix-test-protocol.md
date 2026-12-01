# Screenshot fix: controlled A/B checks on unprotected content

This protocol is a manual test, not evidence that any particular device passed it. Host
tests (`tests/asb_zygisk.sh screenshot_*`) prove what the hooks do to parcels and JNI
arguments; they cannot show what a ColorOS screenshot or Recents thumbnail contains.

Scope: ordinary local video without DRM, the ASB capture fixture, and third-party apps
that do not themselves restrict capture. Widevine/DRM, protected buffers, TEE, HDCP and
layers created with `PROTECTED_APP` are out of scope and are recorded as `protected`
(unsupported), never as a result for or against the fix.

## What the hooks do (Android 15–17, 64-bit, selected package only)

| Path | Hook | Effect | Unrestricted content |
|---|---|---|---|
| Window `FLAG_SECURE` sent by `addToDisplay*`, `relayout`, `relayoutAsync` (+ `relayout2`, `relayoutAsync2` on SDK 37) | `BinderProxy.transactNative` | clears bit 0x2000 in that one int | parcel byte-identical |
| Layer creation (`SurfaceControl.Builder`, `SurfaceView`) | `SurfaceControl.nativeCreate` | clears `SECURE` 0x80, `SKIP_SCREENSHOT` 0x40 | arguments identical |
| `Transaction.setSecure/setSkipScreenshot` | `SurfaceControl.nativeSetFlags` | clears only masked capture bits | arguments identical |
| Layer created with `PROTECTED_APP` 0x800 | — | untouched, also later `setFlags` on it | — |

Signatures and transaction tables were checked against `android15-qpr2-release`,
`android16-qpr2-release` and `android17-release`. Nothing else in ASB touches capture: an
app that sets none of these flags is forwarded unchanged, so a deny notice or a dark video
area in such an app is not produced by these hooks and needs a device-side cause first.

## Fixture

`tests/fixtures/screenshot_android` (source only, no APK in the module). Build with Gradle
(`gradle :app:assembleDebug`) or without it (javac + d8 + aapt2 + apksigner, as done for
SDK 35/36/37). It shows:

- a frame clock: an ordinary SurfaceView layer whose frames show their own number (digits
  and a 16-bit bar code), with play/pause; `static` = never played, `paused`, `playing`;
- a local video chosen through the system picker, with play/pause;
- for every screenshot Android reports to the app (`Activity.ScreenCaptureCallback`) the
  clock frame and video position at that moment, and the frame shown when the app left the
  foreground — the reference for the Recents thumbnail;
- restricted controls (`FLAG_SECURE`, secure SurfaceViews, transaction flags, `:player`
  process) for the fix's original purpose; keep them off for the unrestricted rows.

Nothing is captured, stored or exported by the app; the tester reads the numbers.

## A/B arms (cold start for every arm)

1. `stock`: ASB not installed or its Zygisk part not loaded (provider reports no ASB).
2. `asb_off`: ASB installed, the fixture/app **not** selected for the Screenshot fix.
3. `asb_on`: ASB installed, the app selected, policy published; force-stop the app from
   Android settings, then cold-start it. Also repeat once with Safe mode and once with the
   global Zygisk disable switch: both must behave like `asb_off`.

For each arm, SDK and content (`fixture_clock`, `fixture_video`, `app_unrestricted`):
states `static`, `paused`, `playing` × captures `screenshot` (hardware keys) and
`thumbnail` (Recents card). SDK 37 rows are mandatory. Generate the sheet with
`python3 tools/asb_screenshot_matrix.py --template > results.csv`, fill it in, then run
`python3 tools/asb_screenshot_matrix.py results.csv`.

## Recording rules

Outcome: `saved`, `denied`, `black_video_only`, `black_entire_image`, `error`, `unknown`;
`deny_notice` yes/no; for fixture rows the logged frame and the frame readable in the image.

- `saved` counts as a current capture only when the image shows the logged frame (exact for
  static/paused, ≤ 2 frames apart while playing). Another frame, another scene, a stale
  TaskSnapshot or an image without the frame number is `stale_or_other_scene`, not success.
  A bitmap that merely exists is not a result.
- Third-party unrestricted apps have no frame clock: their `saved` stays `saved_unverified`.
- A regression is any cell where `asb_on` is worse than `stock`, or shows a deny notice that
  `stock` does not; `asb_off` must equal `stock`.
- No physical ColorOS result may be inferred from host tests or from another device.
