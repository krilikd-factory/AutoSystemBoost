#!/usr/bin/env bash
set -euo pipefail

API="${API:-24}"
NDK_ROOT="${NDK_ROOT:-${ANDROID_NDK_ROOT:-}}"
ABI="arm64-v8a"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$ROOT_DIR/bin/$ABI"
mkdir -p "$OUT_DIR"

if [ -z "$NDK_ROOT" ] || [ ! -d "$NDK_ROOT" ]; then
  echo "[ASB] NDK_ROOT/ANDROID_NDK_ROOT is not set or invalid" >&2
  exit 1
fi

HOST_TAG="linux-x86_64"
TOOLCHAIN="$NDK_ROOT/toolchains/llvm/prebuilt/$HOST_TAG/bin"
CC="$TOOLCHAIN/aarch64-linux-android${API}-clang"
STRIP="$TOOLCHAIN/llvm-strip"

if [ ! -x "$CC" ]; then
  echo "[ASB] compiler not found: $CC" >&2
  exit 1
fi

ASB_BUILD_MODE="${ASB_BUILD_MODE:-release}"
case "$ASB_BUILD_MODE" in
  release|test) ASB_BIN_NAME="asb" ;;
  *) echo "[ASB] ASB_BUILD_MODE must be 'release' or 'test' (got: $ASB_BUILD_MODE)" >&2; exit 1 ;;
esac

CFLAGS=(
  -O2 -fstack-protector-strong -fPIE -pie
  -D_FORTIFY_SOURCE=2
  -Wall -Wextra -Wno-unused-parameter -Wno-sign-compare
  -DASB_DEBUG_BUILD=1
  -I"$SCRIPT_DIR"
)
# fix235: one unified feature set. Release and testN differ only in package identity;
# diagnostics, observability and WebUI support actions are no longer a separate debug flavor.
LDFLAGS=(-lm -ldl)   # -ldl: dlsym for __system_property_wait (fix116)

"$CC" "${CFLAGS[@]}" "$SCRIPT_DIR/asb_governor.c" "${LDFLAGS[@]}" -o "$OUT_DIR/$ASB_BIN_NAME"
"$STRIP" "$OUT_DIR/$ASB_BIN_NAME" || true
chmod 0755 "$OUT_DIR/$ASB_BIN_NAME"
ls -lh "$OUT_DIR/$ASB_BIN_NAME"

# --------------------------------------------------------------------------- Zygisk observer
# Observer shared libraries. No hooks, direct hardware writes or policy opcodes; the only
# governor request is the separately opt-in, bounded zygisk-refresh evidence invalidation.
# Both ABIs are required because Zygisk matches the bitness of each selected app process.
for _zabi in arm64-v8a armeabi-v7a; do
  case "$_zabi" in
    arm64-v8a) _ztriple="aarch64-linux-android" ;;
    armeabi-v7a) _ztriple="armv7a-linux-androideabi" ;;
  esac
  _zxx="$TOOLCHAIN/${_ztriple}${API}-clang++"
  if [ ! -x "$_zxx" ]; then
    _zxx="$(ls "$TOOLCHAIN/${_ztriple}"[0-9]*-clang++ 2>/dev/null | head -1 || true)"
  fi
  if [ -z "$_zxx" ] || [ ! -x "$_zxx" ]; then
    echo "[ASB] ERROR: no clang++ for Zygisk observer ABI $_zabi" >&2
    exit 1
  fi
  _zout="$ROOT_DIR/zygisk"
  mkdir -p "$_zout"
  # V66 dev9: the static C++ runtime is linked in whole by default and its symbols exported
  # from a library that lives inside every observed app process. Section GC drops the parts
  # the observer never calls, and --exclude-libs keeps the runtime's symbols private so they
  # can neither bloat the dynamic table nor collide with the app's own C++ runtime. The two
  # Zygisk entry points are ours and stay exported; the llvm-nm check below still proves it.
  "$_zxx" -std=c++17 -O2 -fPIC -shared -fstack-protector-strong \
    -D_FORTIFY_SOURCE=2 -Wall -Wextra -Werror -Wno-unused-parameter \
    -ffunction-sections -fdata-sections -Wl,--gc-sections -Wl,--exclude-libs,ALL \
    -fvisibility=hidden -static-libstdc++ -I"$SCRIPT_DIR/zygisk" \
    -DASB_ABI_TAG=\"$_zabi\" "$SCRIPT_DIR/zygisk/asb_observer.cpp" "$SCRIPT_DIR/zygisk/asb_screenshot_hook.cpp" "$SCRIPT_DIR/zygisk/asb_wifi_view.cpp" \
    -o "$_zout/$_zabi.so"
  "$STRIP" "$_zout/$_zabi.so" || true
  chmod 0644 "$_zout/$_zabi.so"
  ls -lh "$_zout/$_zabi.so"
  if command -v "$TOOLCHAIN/llvm-nm" >/dev/null 2>&1; then
    "$TOOLCHAIN/llvm-nm" -D --defined-only "$_zout/$_zabi.so" | grep -q ' zygisk_module_entry$' \
      || { echo "[ASB] ERROR: zygisk_module_entry missing for $_zabi" >&2; exit 1; }
    "$TOOLCHAIN/llvm-nm" -D --defined-only "$_zout/$_zabi.so" | grep -q ' zygisk_companion_entry$' \
      || { echo "[ASB] ERROR: zygisk_companion_entry missing for $_zabi" >&2; exit 1; }
  fi
  echo "[ASB] Zygisk observer: $_zabi (entry exports verified)"
done

# --------------------------------------------------------------------------- ASB DSP audio
# effect (libasbdsp.so) A shared library loaded by audioserver, so it needs -shared/-fPIC
# instead of the PIE flags used for the governor binary.
# Built only for the release name; the debug build reuses the same .so.
DSP_SRC=""; DSP_INC=""
for _d in dsp DSP; do
  if [ -f "$SCRIPT_DIR/$_d/asb_dsp.c" ]; then
    DSP_SRC="$SCRIPT_DIR/$_d/asb_dsp.c"; DSP_INC="$SCRIPT_DIR/$_d"; break
  fi
done
if [ -n "$DSP_SRC" ]; then
  # Build BOTH ABIs.
  # /vendor/lib/soundfx and /vendor/lib64/soundfx both exist on the target, and an effect
  # library has to match the bitness of the process that dlopens it - a 64-bit .so dropped into
  # lib/soundfx simply fails to load.
  for _abi in arm64-v8a armeabi-v7a; do
    # Do not hard-code the API in the wrapper name.
    # The NDK ships one clang wrapper per (triple, API) pair and which APIs exist moves between
    # NDK releases - a missing armv7a-linux-androideabi24-clang silently dropped the whole
    # 32-bit build and the only symptom was /system/vendor/lib/soundfx never appearing in the
    # module.
    case "$_abi" in
      arm64-v8a)   _dtriple="aarch64-linux-android" ;;
      armeabi-v7a) _dtriple="armv7a-linux-androideabi" ;;
    esac
    _dcc="$TOOLCHAIN/${_dtriple}${API}-clang"
    if [ ! -x "$_dcc" ]; then
      _dcc="$(ls "$TOOLCHAIN/${_dtriple}"[0-9]*-clang 2>/dev/null \
               | sed "s|.*/${_dtriple}||; s|-clang$||" | sort -n | head -1 \
               | sed "s|^|$TOOLCHAIN/${_dtriple}|; s|$|-clang|")"
    fi
    if [ -z "$_dcc" ] || [ ! -x "$_dcc" ]; then
      echo "[ASB] WARNING: no clang for $_abi (triple ${_dtriple}) in $TOOLCHAIN"
      echo "[ASB]          available wrappers for this triple:"
      ls "$TOOLCHAIN/${_dtriple}"*-clang 2>/dev/null | sed 's|^|[ASB]            |' \
        || echo "[ASB]            (none - this NDK has no $_abi support)"
      echo "[ASB]          -> /vendor/lib/soundfx will NOT get the effect"
      continue
    fi
    echo "[ASB] $_abi: using $(basename "$_dcc")"
    _dout="$ROOT_DIR/bin/$_abi"
    mkdir -p "$_dout"
    # -I DSP_AIDL: the legacy effect runs the shared core asb_dsp_core.h (fix74).
    DSP_CFLAGS=(
      -O2 -fPIC -shared
      -fstack-protector-strong
      -D_FORTIFY_SOURCE=2
      -Wall -Wextra -Wno-unused-parameter -Wno-sign-compare
      -fvisibility=hidden
      -I"$DSP_INC"
      -I"$SCRIPT_DIR/DSP_AIDL"
    )
    # Prefer a VERSIONED prebuilt over the generic name.
    #
    # libasbdsp_aidl.so and libasbdsp_v3.so are the same bytes - the DSP workflow writes both,
    # one under the historical name this script has always looked for and one named by the
    # interface version it was built against.
    _aidl_dir="${ASB_DSP_AIDL_DIR:-$SCRIPT_DIR/DSP_AIDL/prebuilt}/$_abi"
    _aidl_pre=""
    for _vc in $(ls "$_aidl_dir"/libasbdsp_v*.so 2>/dev/null | sort -rV); do
      case "$_vc" in *_legacy*) continue ;; esac
      _aidl_pre="$_vc"; break
    done
    [ -n "$_aidl_pre" ] || _aidl_pre="$_aidl_dir/libasbdsp_aidl.so"
    if [ "${ASB_DSP_AIDL:-0}" = "1" ] || [ -f "$_aidl_pre" ]; then
      # AIDL build path.
      # It fires automatically when a prebuilt is present, so a missing flag can't silently
      # ship the legacy effect that Android 13+ will not load.
      if [ ! -f "$_aidl_pre" ]; then
        echo "[ASB] ERROR: ASB_DSP_AIDL=1 but $_aidl_pre not found (build it with soong: mm libasbdsp_aidl)" >&2
        exit 1
      fi
      cp -f "$_aidl_pre" "$_dout/libasbdsp.so"
      # Freshness gate.
      # Every distinctive log literal that exists in the source must also exist in the binary;
      # if one is missing, the prebuilt is from an older build than the sources next to it.
      _src_fx="$SCRIPT_DIR/DSP_AIDL/asb_effect_aidl.cpp"
      _missing=""
      for _lit in "ASB queryEffect" "ASB createEffect" "ASB configure" "ASB process" " clarity=" " rumble_hz="; do
        grep -q "$_lit" "$_src_fx" 2>/dev/null || continue
        grep -aq "$_lit" "$_dout/libasbdsp.so" 2>/dev/null || _missing="$_missing \"$_lit\""
      done
      # Newer features are a WARNING, not a stop: the AIDL library needs a soong/AOSP build
      # that a free GitHub runner cannot host, so a hard stop would block every module build
      # until one is available. Without the rebuild these features are simply absent on AIDL
      # phones; asbdiag says so ("voice tone: ... predates it").
      #   " voice=" (fix75): the voice-tone stage
      #   "gain_cap_mb=3000" "dsp_advanced_v1=true_peak4x_lookahead_peq3_dc_diag": +30 dB requires a newly rebuilt library; old prebuilts stay +25 dB.
      #   "ASB ring role" (issue #29): the ringtone role, the loudspeaker's EQ for ringtones.
      #   " body=" (V66 test50): density in the ringtone role (dsp_ring=full).
      for _lit in " voice=" " stereo_width=" "gain_cap_mb=3000" "dsp_advanced_v1=true_peak4x_lookahead_peq3_dc_diag" " body=" "ASB ring role"; do
        grep -q "$_lit" "$_src_fx" 2>/dev/null || continue
        grep -aq "$_lit" "$_dout/libasbdsp.so" 2>/dev/null && continue
        echo "[ASB] WARNING: $_abi prebuilt libasbdsp lacks \"$_lit\" - rebuild it (build-dsp-aidl)"
        echo "[ASB]   for that feature; the module itself builds and works without it."
      done
      if [ -n "$_missing" ]; then
        echo "[ASB] ERROR: $_abi prebuilt libasbdsp_aidl.so is STALE." >&2
        echo "[ASB]   The source contains these markers, the binary does not:$_missing" >&2
        echo "[ASB]   Rebuild with soong (mm libasbdsp_aidl) from the CURRENT src/DSP_AIDL" >&2
        echo "[ASB]   and copy the output into src/DSP_AIDL/prebuilt/$_abi/." >&2
        exit 1
      fi
      if [ "$SCRIPT_DIR/DSP_AIDL/asb_effect_aidl.cpp" -nt "$_aidl_pre" ] || \
         [ "$SCRIPT_DIR/DSP_AIDL/asb_dsp_core.h" -nt "$_aidl_pre" ]; then
        echo "[ASB] WARNING: $_abi prebuilt libasbdsp_aidl.so is OLDER than the effect"
        echo "[ASB]   source - it may be a stale build. Rebuild it with soong from the"
        echo "[ASB]   current src/DSP_AIDL (mm libasbdsp_aidl) before shipping." >&2
      fi
      "$STRIP" "$_dout/libasbdsp.so" || true
      chmod 0644 "$_dout/libasbdsp.so"
      if command -v "$TOOLCHAIN/llvm-nm" >/dev/null 2>&1; then
        "$TOOLCHAIN/llvm-nm" -D --defined-only "$_dout/libasbdsp.so" | grep -q " createEffect$" \
          || { echo "[ASB] ERROR: createEffect (AIDL) symbol not exported from $_abi/libasbdsp.so" >&2; exit 1; }
      fi
      echo "[ASB] DSP: AIDL effect for $_abi (createEffect verified)"
      ls -lh "$_dout/libasbdsp.so"

      # Build the LEGACY effect as well, instead of "continue"-ing past it.
      #
      # Which one a device can actually load is not a function of the Android version, it is a
      # function of whether that OEM's audioserver still binds effects through the HIDL
      # factory.
      # A OnePlus 13 reported dsp_loudness doing nothing, with the attach daemon logging
      # set=-19 initCheck=-19 on every attempt - NO_INIT, i.e.
      #
      # Shipping only one variant makes that a coin flip decided at build time. Ship
      # both, and let the installer stage whichever matches the device.
      "$_dcc" "${DSP_CFLAGS[@]}" "$DSP_SRC" -lm -llog -o "$_dout/libasbdsp_legacy.so"
      "$STRIP" "$_dout/libasbdsp_legacy.so" || true
      chmod 0644 "$_dout/libasbdsp_legacy.so"
      if command -v "$TOOLCHAIN/llvm-nm" >/dev/null 2>&1; then
        "$TOOLCHAIN/llvm-nm" -D --defined-only "$_dout/libasbdsp_legacy.so" | grep -q " AELI$" \
          || { echo "[ASB] ERROR: AELI symbol not exported from $_abi/libasbdsp_legacy.so" >&2; exit 1; }
      fi
      for _lit in clarity rumble_hz gain_cap_mb=3000 dsp_advanced_v1=true_peak4x_lookahead_peq3_dc_diag; do
        grep -aq "$_lit" "$_dout/libasbdsp_legacy.so"           || { echo "[ASB] ERROR: $_abi legacy DSP lacks $_lit marker" >&2; exit 1; }
      done
      echo "[ASB] DSP: legacy effect for $_abi also built (AELI and tone filters verified) - installer picks one"
      ls -lh "$_dout/libasbdsp_legacy.so"
      continue
    fi
    "$_dcc" "${DSP_CFLAGS[@]}" "$DSP_SRC" -lm -llog -o "$_dout/libasbdsp.so"
    "$STRIP" "$_dout/libasbdsp.so" || true
    chmod 0644 "$_dout/libasbdsp.so"
    # The AELI symbol MUST be exported or audioserver cannot load the effect.
    if command -v "$TOOLCHAIN/llvm-nm" >/dev/null 2>&1; then
      "$TOOLCHAIN/llvm-nm" -D --defined-only "$_dout/libasbdsp.so" | grep -q " AELI$" \
        || { echo "[ASB] ERROR: AELI symbol not exported from $_abi/libasbdsp.so" >&2; exit 1; }
    fi
    echo "[ASB] ============================================================"
    echo "[ASB] WARNING: built the LEGACY DSP effect for $_abi."
    echo "[ASB]   The legacy HAL effect is NOT loaded by audioserver on Android 13+"
    echo "[ASB]   (OxygenOS 16 / SM8850) - dsp_loudness will have NO audible effect."
    echo "[ASB]   Build the AIDL effect with soong (mm libasbdsp_aidl), put it in"
    echo "[ASB]   src/DSP_AIDL/prebuilt/$_abi/libasbdsp_aidl.so and rebuild."
    echo "[ASB] ============================================================"
    ls -lh "$_dout/libasbdsp.so"
  done
  # Stage the attacher daemon (arm64 only - the effect runs in the 64-bit audioserver).
  # OxygenOS never applies the config's <postprocess>, so this binary is what actually creates
  # the effect on session 0; without it the library loads and the factory lists it but nothing
  # ever instantiates it.
  _att_pre="${ASB_DSP_AIDL_DIR:-$SCRIPT_DIR/DSP_AIDL/prebuilt}/arm64-v8a/asb_dsp_attach"
  if [ -f "$_att_pre" ]; then
    # Same freshness gate as the library: a stale daemon silently drops whatever the
    # current source added (the binder gain push, the wake signal) and the effect then
    # behaves like the code was never changed.
    _src_att="$SCRIPT_DIR/DSP_AIDL/asb_dsp_attach.cpp"
    _att_missing=""
    for _lit in "pushed gain_mb" "settings change" "attached to session" "persist.asb.dsp.clarity" "persist.asb.dsp.rumble_hz"; do
      grep -q "$_lit" "$_src_att" 2>/dev/null || continue
      grep -aq "$_lit" "$_att_pre" 2>/dev/null || _att_missing="$_att_missing \"$_lit\""
    done
    # Newer behaviour: warn only (see the library gate above).
    #   "released (route not selected)" (fix77): release the effect off the selected outputs
    #   "audio events: port callback" (DSP plan D3): wake on the audio service's own events
    #   "persist.asb.dsp.ring_eq" (issue #29): the ringtone role (speaker EQ for ringtones)
    for _lit in "released (route not selected)" "persist.asb.dsp.width" "audio events: port callback" "persist.asb.dsp.ring_eq" "music output lookup"; do
      grep -q "$_lit" "$_src_att" 2>/dev/null || continue
      grep -aq "$_lit" "$_att_pre" 2>/dev/null && continue
      echo "[ASB] WARNING: prebuilt asb_dsp_attach lacks \"$_lit\" - rebuild it for that behaviour."
    done
    if [ -n "$_att_missing" ]; then
      echo "[ASB] ERROR: prebuilt asb_dsp_attach is STALE." >&2
      echo "[ASB]   The source contains these markers, the binary does not:$_att_missing" >&2
      echo "[ASB]   Rebuild it (mm asb_dsp_attach) and copy the output into" >&2
      echo "[ASB]   src/DSP_AIDL/prebuilt/arm64-v8a/." >&2
      exit 1
    fi
    mkdir -p "$SCRIPT_DIR/../bin/arm64-v8a" 2>/dev/null
    install -m 0755 "$_att_pre" "$SCRIPT_DIR/../bin/arm64-v8a/asb_dsp_attach" 2>/dev/null \
      && echo "[ASB] DSP: attacher daemon staged ($(wc -c < "$_att_pre") bytes)"
  else
    echo "[ASB] WARNING: no asb_dsp_attach prebuilt - the effect will register but never attach."
    echo "[ASB]   Build it with the 'Build DSP AIDL' workflow and commit"
    echo "[ASB]   src/DSP_AIDL/prebuilt/arm64-v8a/asb_dsp_attach"
  fi
else
  echo "[ASB] note: asb_dsp.c not found under src/dsp or src/DSP - skipping DSP build"
fi
