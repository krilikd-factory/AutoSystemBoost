# Screenshot fix: scope, status and manual checks

Host tests (`tests/asb_zygisk.sh screenshot_*`) prove what the hooks do to parcels and JNI
arguments. They cannot show what a ColorOS screenshot or Recents thumbnail contains, and
no physical result is inferred from them.

## Status

| Case | Status |
|---|---|
| App that sets `FLAG_SECURE`, a `SECURE` or `SKIP_SCREENSHOT` layer, selected in ASB | Supported path: the hooks below clear exactly those bits. |
| Ordinary unprotected video, app sets no restriction | Nothing to fix: the hooks forward byte-identical parcels and arguments. Owner field check (OnePlus, ColorOS, SDK 37, 01.12.2026): local unprotected video in a test app was captured. No failure was reproduced, so no fix for it is claimed. |
| Protected playback (hardware Widevine: buffers with the protected usage bit) | **Unsupported.** Protected buffers, TEE, HDCP and `PROTECTED_APP` layers are not changed by ASB; such video stays black. A test app is not a solution for this case. |
| A video app that only marks its player layer `SECURE` | Supported path. Confirmed by the owner on V67-test7 (CPH2745, SDK 37) in Netflix and one more selected video app: a screenshot during playback is saved with the picture. Before the fix, field report 22.12.2026 (CPH2745, SDK 37, Netflix 9.96.1, V67-test6): the window was not secure, the `SurfaceView` layer was, the buffers were not protected, and no ASB library was mapped in the app. |
| App UI outside the video player (e.g. Netflix menus) not captured | Not reproduced separately. If it is, it is an ordinary window-capture bug and is investigated on its own, not mixed with protected playback. |

The WebUI card says something under the list only when the policy file was not written. A
silent card cannot show whether a process installed any hook.

## What the hooks do (Android 15–17, 64-bit, selected package only)

| Path | Hook | Effect | Unrestricted content |
|---|---|---|---|
| Window `FLAG_SECURE` sent by `addToDisplay*`, `relayout`, `relayoutAsync` (+ `relayout2`, `relayoutAsync2` on SDK 37) | `BinderProxy.transactNative` | clears bit 0x2000 in that one int | parcel byte-identical |
| Layer creation (`SurfaceControl.Builder`, `SurfaceView`) | `SurfaceControl.nativeCreate` | clears `SECURE` 0x80, `SKIP_SCREENSHOT` 0x40 | arguments identical |
| `Transaction.setSecure/setSkipScreenshot` | `SurfaceControl.nativeSetFlags` | clears only masked capture bits | arguments identical |
| Layer created with `PROTECTED_APP` 0x800 | — | untouched, also later `setFlags` on it | — |

Until V67-test7 no hook could go in on current KernelSU and KernelSU Next. They no longer let
zygote search `/data/adb` (`kernel/selinux/rules.c`), so the check for
`/data/adb/asb/zygisk_observer/disable` answered EACCES, and an unreadable marker counted as
set. Now EACCES is answered by the policy itself: `safe-mode`, the master switch and the
watchdog's safe mode withdraw it.

Signatures and transaction tables were checked against `android15-qpr2-release`,
`android16-qpr2-release` and `android17-release`. Safe mode and the global Zygisk disable
switch keep every hook out (`screenshot_observer_runtime`).

## Manual check on a device

Use an app you own or an app that does not itself restrict capture, and an ordinary local
video without DRM. For each arm — ASB absent, ASB with the app not selected, ASB with the
app selected (after an explicit force-stop and cold start) — check the static UI, paused
and playing video, with a hardware-key screenshot and with the Recents thumbnail.

Record only `saved`, `denied`, `black_video_only`, `black_entire_image`, `error` or
`unknown`, plus whether a "screenshot not allowed" notice appeared. `saved` counts only
when the image shows the current scene: another frame, another scene, a stale thumbnail or
a bitmap that merely exists is not a result. A black rectangle alone does not prove DRM.
Never attach protected frames to diagnostics.
