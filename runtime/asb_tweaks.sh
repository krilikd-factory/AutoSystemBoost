#!/system/bin/sh
# ASB dynamic aggressive-tweak engine (shared by install.sh and post-fs-data.sh)

ASB_TWEAK_BASE_DIR="/data/adb/asb/tweak_base"

# Portable in-place sed (no temp-file races, busybox-safe).
asb_tw_sedi() {
  _e="$1"; shift
  for _f in "$@"; do
    [ -f "$_f" ] || continue
    _t="${_f}.asbtw$$"
    # Write to a temp file, copy over the original's mode/owner/SELinux context,
    if sed "$_e" "$_f" > "$_t" 2>/dev/null; then
      chmod --reference="$_f" "$_t" 2>/dev/null || chmod 0644 "$_t" 2>/dev/null
      chown --reference="$_f" "$_t" 2>/dev/null
      _ctx="$(ls -Z "$_f" 2>/dev/null | awk '{print $1}')"
      case "$_ctx" in u:object_r:*) chcon "$_ctx" "$_t" 2>/dev/null ;; esac
      mv -f "$_t" "$_f" 2>/dev/null || { cat "$_t" > "$_f" 2>/dev/null; rm -f "$_t" 2>/dev/null; }
    else
      rm -f "$_t" 2>/dev/null
    fi
  done
}

# Map a module file path to its baseline store path (flatten / -> _).
asb_tw_base_path() {
  # Module-root partition copies (odm/etc/camera/... - the live-path mirror) and the
  # system/ variants map to the same name, from either the installed module or the
  # modules_update staging dir: one stock baseline per stock file. "${1#*/system/}" alone
  # gave the root copy a name that embedded the module path, so the baseline captured at
  # install (modules_update) was never found at boot (modules) and the orphan prune
  # deleted it on the next install.
  case "$1" in
    */AutoSystemBoost/*) _rel="${1#*/AutoSystemBoost/}"; _rel="${_rel#system/}" ;;
    *) _rel="${1#*/system/}" ;;
  esac
  printf '%s/%s.asbbase' "$ASB_TWEAK_BASE_DIR" "$(echo "$_rel" | tr '/' '_')"
}

asb_tw_rom_id() {
  _rid="$(getprop ro.odm.build.fingerprint 2>/dev/null)"
  [ -n "$_rid" ] || _rid="$(getprop ro.vendor.build.fingerprint 2>/dev/null)"
  [ -n "$_rid" ] || _rid="$(getprop ro.build.fingerprint 2>/dev/null)"
  printf '%s' "$_rid"
}

asb_tw_base_rom_ok() {
  [ -f "$1.rom" ] || return 0
  _rid="$(asb_tw_rom_id)"
  [ -n "$_rid" ] || return 0
  [ "$(cat "$1.rom" 2>/dev/null)" = "$_rid" ]
}

asb_tw_base_rom_stamp() {
  _rid="$(asb_tw_rom_id)"
  [ -n "$_rid" ] && printf '%s\n' "$_rid" > "$1.rom" 2>/dev/null
  return 0
}

# True when a conf_tuning_params.json still carries the stock BT.601 chroma matrix, i.e.
# it is safe to use as the pristine baseline. A graded file must never become a baseline:
# grading from it compounds on every boot.
asb_tw_cam_stock() {
  grep -m1 -o '"Main1x_Rgb2YuvParams"[^]]*]' "$1" 2>/dev/null | grep -q -- '-0\.1687[0-9]*'
}

# Read a key's value from governor.conf (default 0). $1=key $2=conf-path
asb_tw_flag() {
  _k="$1"; _conf="$2"
  [ -f "$_conf" ] || { echo 0; return; }
  _v="$(grep -E "^[[:space:]]*${_k}=" "$_conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
  # Accept both the bool form (1) and the segmented form (aggressive/on) that
  case "$_v" in 1|on|aggressive) echo 1 ;; *) echo 0 ;; esac
}

# Read an integer-valued key (used by the graded camera strength slider).
# Returns the integer, or the supplied default when absent/non-numeric.
asb_tw_int() {
  _k="$1"; _conf="$2"; _def="$3"
  [ -f "$_conf" ] || { echo "$_def"; return; }
  _v="$(grep -E "^[[:space:]]*${_k}=" "$_conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_v" in
    ''|*[!0-9]*) echo "$_def" ;;
    *) echo "$_v" ;;
  esac
}

# Resolve the effective camera strength LEVEL (0..10) from config, with back-compat.
asb_tw_camera_level() {
  _conf="$1"
  _lv="$(asb_tw_int CAMERA_LEVEL "$_conf" -1)"
  if [ "$_lv" = "-1" ]; then
    if [ "$(asb_tw_flag CAMERA_AGGRESSIVE "$_conf")" = "1" ]; then _lv=3; else _lv=0; fi
  fi
  # Keep this in sync with the writer, WebUI and asb_camera_grade.sh. A prior 0..4
  # clamp made a visible level 5–8 choice silently render as level 4 at boot.
  [ "$_lv" -lt 0 ] 2>/dev/null && _lv=0
  [ "$_lv" -gt 10 ] 2>/dev/null && _lv=10
  echo "$_lv"
}

# A non-stock independent camera control is sufficient to build an overlay even when
# CAMERA_LEVEL remains 0. This must mirror asb_camera_grade.sh's early-return condition.
asb_tw_camera_grade_needed() {
  _conf="$1"
  _lv="$(asb_tw_camera_level "$_conf")"
  _gr="$(asb_tw_int CAMERA_GRAIN "$_conf" 3)"
  _ct="$(asb_tw_int CAMERA_CONTRAST "$_conf" 3)"
  _pt="$(asb_tw_int CAMERA_PORTRAIT "$_conf" 0)"
  _ll="$(asb_tw_int CAMERA_LOWLIGHT "$_conf" 0)"
  [ "$_lv" -gt 0 ] 2>/dev/null || [ "$_gr" != 3 ] || [ "$_ct" != 3 ] || \
    [ "$_pt" != 0 ] || [ "$_ll" != 0 ]
}

# --- aggressive AUDIO layer (one mixer file) ---
# features.conf reader, local to this file: asb_tweaks.sh is sourced from several
# places (post-fs-data.sh, install.sh) that do not all define asb_feature_enabled.
asb_tw_feature_on() {
  _ftf="${MODDIR:-${MODPATH:-/data/adb/modules/AutoSystemBoost}}/features.conf"
  [ -n "$1" ] || return 1
  [ -r "$_ftf" ] || return 1
  _ftl="$(grep -E "^[[:space:]]*$1=" "$_ftf" 2>/dev/null | tail -n 1)"
  [ -n "$_ftl" ] || return 1
  _ftv="${_ftl#*=}"
  _ftv="${_ftv%%#*}"
  _ftv="$(printf '%s' "$_ftv" | tr -d '[:space:]\r')"
  [ "$_ftv" = "1" ]
}

# audio_dac_hifi: 0 off, 1 Hi-Fi class H, 2 Hi-Fi class AB.
asb_tw_dac_mode() {
  _dm="$(grep -E '^[[:space:]]*audio_dac_hifi=' "$1" 2>/dev/null | tail -n 1 | sed 's/^[^=]*=//; s/#.*//' | tr -d '[:space:]\r')"
  case "$_dm" in 1|on|aggressive) echo 1; return 0 ;; 2) echo 2; return 0 ;; esac
  [ "$(asb_tw_flag AUDIO_AGGRESSIVE "$1")" = "1" ] && { echo 1; return 0; }
  echo 0
}

asb_tw_aggr_audio() {
  _f="$1"; [ -f "$_f" ] || return 0
  # Headphone companders OFF: cleaner, more dynamic HPHL/HPHR signal.
  asb_tw_sedi 's/\(name="HPH[LR] Compander" value="\)1"/\10"/g' "$_f"
  if [ "${2:-1}" = "2" ]; then
    # Class AB Hi-Fi: a fixed supply rail for the headphone stage, no rail steps; more power
    # and heat than class H. Every headphone path of the file gets it.
    asb_tw_sedi 's/\(name="RX HPH Mode" value="\)CLS_[A-Z_]*"/\1CLS_AB_HIFI"/g' "$_f"
    return 0
  fi
  # Headphone DAC class CLS_H_ULP/LOHIFI -> CLS_H_HIFI (higher fidelity, small power).
  asb_tw_sedi 's/\(name="RX HPH Mode" value="\)CLS_H_ULP"/\1CLS_H_HIFI"/g' "$_f"
  asb_tw_sedi 's/\(name="RX HPH Mode" value="\)CLS_H_LOHIFI"/\1CLS_H_HIFI"/g' "$_f"
}

# --- aggressive CAMERA tone layer (one conf_tuning_params.json) ---
asb_tw_aggr_camera() {
  _f="$1"; [ -f "$_f" ] || return 0
  _lvl="$2"; [ -z "$_lvl" ] && _lvl=3
  [ "$_lvl" = "0" ] && return 0          # level 0 = stock, change nothing

  # GRADED camera grade (levels 1..4) applied to BOTH photo and video paths of
  _atc_soc="$(getprop ro.board.platform 2>/dev/null)"
  [ -z "$_atc_soc" ] && _atc_soc="$(getprop ro.hardware.chipname 2>/dev/null)"
  _soft=0
  case "$_atc_soc" in sun|sm8750*) _soft=1 ;; esac

  # Per-level value tables (index = level 1..4). Columns:
  set -- \
    "1.45 0.99 0.34 1.30 1.05 1.05 0.12" \
    "1.40 1.02 0.38 1.40 1.12 1.12 0.16" \
    "1.30 1.05 0.42 1.50 1.20 1.20 0.20" \
    "1.20 1.10 0.48 1.65 1.30 1.30 0.26"
  # if this SoC bands earlier (sun), shift one level softer (clamp at 1)
  _row="$_lvl"
  if [ "$_soft" = "1" ]; then _row=$((_lvl - 1)); [ "$_row" -lt 1 ] && _row=1; fi
  eval "_vals=\${$_row}"
  set -- $_vals
  _SSS="$1"; _BSAT="$2"; _NDG="$3"; _DDB="$4"; _SCS="$5"; _CON="$6"; _SKD="$7"

  # --- tone / colour (affects photo + video) ---
  asb_tw_sedi "s/\\(\"sunsetSatScale\": *\\)1\\.6/\\1${_SSS}/g"            "$_f"
  asb_tw_sedi "s/\\(\"sunsetSatScale\": *\\)1\\.7/\\1${_SSS}/g"            "$_f"
  # sunsetBrightScale -> 0.9: slightly pulls down sunset highlight brightness so the boosted
  # saturation does not clip warm skies to white.
  # The diag checks this as the tone-fix marker; it was never actually being written, hence the
  # FAIL.
  asb_tw_sedi "s/\\(\"sunsetBrightScale\": *\\)1\\.0\\([,}]\\)/\\10.9\\2/g"  "$_f"
  asb_tw_sedi "s/\\(\"sunsetBrightScale\": *\\)1\\([,}]\\)/\\10.9\\2/g"      "$_f"
  asb_tw_sedi "s/\\(\"sunsetBrightScale\": *\\)0\\.95/\\10.9/g"             "$_f"
  asb_tw_sedi "s/\\(\"blueSatParam\": *\\)0\\.95/\\1${_BSAT}/g"            "$_f"
  asb_tw_sedi "s/\\(\"nightDownGainParam\": *\\)0\\.3/\\1${_NDG}/g"        "$_f"
  asb_tw_sedi "s/\\(\"nightDownGainParamHizoom\": *\\)0\\.3/\\1${_NDG}/g"  "$_f"
  asb_tw_sedi "s/\\(\"nightDownGainParamFront\": *\\)0\\.3/\\1${_NDG}/g"   "$_f"
  asb_tw_sedi "s/\\(\"dayDownGainDarkBoostParam\": *\\)1\\.3/\\1${_DDB}/g" "$_f"
  # global colour + local contrast — these live in TMCParamsSet and are honoured
  asb_tw_sedi "s/\\(\"SatuColorScale\": *\\)1\\([,}]\\)/\\1${_SCS}\\2/g"        "$_f"
  asb_tw_sedi "s/\\(\"SatuColorScale\": *\\)1\\.0\\([,}]\\)/\\1${_SCS}\\2/g"    "$_f"
  asb_tw_sedi "s/\\(\"low20XcontrastScale\": *\\)1\\([,}]\\)/\\1${_CON}\\2/g"     "$_f"
  asb_tw_sedi "s/\\(\"low20XcontrastScale\": *\\)1\\.0\\([,}]\\)/\\1${_CON}\\2/g" "$_f"
  asb_tw_sedi "s/\\(\"skyDarkenScale\": *\\)0\\.1\\([,}]\\)/\\1${_SKD}\\2/g"      "$_f"
}

# --- inject the aggressive tone keys a trimmed stock conf_tuning lacks ---
# Add apps to the OS "Retouch appearance during video calls" list.
#
# Stock ships only four entries (Discord, Teams, WeChat, WhatsApp), so every other video-call
# app is simply absent from that Settings screen.
# That chain is invisible and breaks the moment anyone reinstalls from clean, so the list is
# built explicitly here instead.
#
# isOpen stays 0 to match stock: this only makes the app APPEAR in Settings so the user
# can turn retouch on themselves. It never enables beautification behind their back.
asb_tw_vb_add_apps() {
  _f="$1"; [ -f "$_f" ] || return 0
  grep -q '"appConfigList"' "$_f" 2>/dev/null || return 0
  _vb_add=""
  for _vb_e in \
    "Telegram|org.telegram.messenger|telegram" \
    "Telegram X|org.thunderdog.challegram|telegram" \
    "AyuGram|com.radolyn.ayugram|telegram" \
    "Signal|org.thoughtcrime.securesms|signal" \
    "Viber|com.viber.voip|viber" \
    "Zoom|us.zoom.videomeetings|zoom" \
    "Meet|com.google.android.apps.meetings|meet" \
    "Google Duo|com.google.android.apps.tachyon|duo" \
    "Instagram|com.instagram.android|instagram" \
    "VK|com.vkontakte.android|vk" \
    "Messenger|com.facebook.orca|messenger" \
    "Skype|com.skype.raider|skype" \
    "Snapchat|com.snapchat.android|snapchat" \
    "Line|jp.naver.line.android|line" \
    "KakaoTalk|com.kakao.talk|kakao"; do
    _vb_pkg="${_vb_e#*\|}"; _vb_pkg="${_vb_pkg%%\|*}"
    grep -q "\"$_vb_pkg\"" "$_f" 2>/dev/null && continue
    _vb_add="${_vb_add}${_vb_e}
"
  done
  [ -n "$_vb_add" ] || return 0
  _vb_t="${_f}.asbvb$$"
  printf '%s' "$_vb_add" | awk -v src="$_f" '
    BEGIN { n = 0 }
    { entries[++n] = $0 }
    END {
      done = 0
      while ((getline line < src) > 0) {
        print line
        if (!done && line ~ /"appConfigList"[ \t]*:[ \t]*\[/) {
          for (i = 1; i <= n; i++) {
            split(entries[i], P, "|")
            printf("        {\n")
            printf("            \"appName\":\"%s\",\n", P[1])
            printf("            \"packageName\":\"%s\",\n", P[2])
            printf("            \"videoBeautyParam\":\n")
            printf("               {\n")
            printf("                   \"isOpen\": 0,\n")
            printf("                   \"fbParam\": \"0,0,0,0,0,0,0,0,0,0,0\",\n")
            printf("                   \"activityName\": \"%s\"\n", P[3])
            printf("               }\n")
            printf("        },\n\n")
          }
          done = 1
        }
      }
      close(src)
    }
  ' > "$_vb_t" 2>/dev/null || { rm -f "$_vb_t"; return 0; }
  [ -s "$_vb_t" ] || { rm -f "$_vb_t"; return 0; }
  # Structural safety net: the camera HAL will reject a malformed config and the camera
  # then fails to open at all, so refuse to install anything with unbalanced braces.
  _vb_ob="$(tr -cd '{' < "$_vb_t" 2>/dev/null | wc -c)"
  _vb_cb="$(tr -cd '}' < "$_vb_t" 2>/dev/null | wc -c)"
  if [ "$_vb_ob" != "$_vb_cb" ] || [ "${_vb_ob:-0}" = "0" ]; then
    rm -f "$_vb_t" 2>/dev/null; return 0
  fi
  chmod --reference="$_f" "$_vb_t" 2>/dev/null || chmod 0644 "$_vb_t" 2>/dev/null
  chown --reference="$_f" "$_vb_t" 2>/dev/null
  _vb_ctx="$(ls -Z "$_f" 2>/dev/null | awk '{print $1}')"
  case "$_vb_ctx" in u:object_r:*) chcon "$_vb_ctx" "$_vb_t" 2>/dev/null ;; esac
  mv -f "$_vb_t" "$_f" 2>/dev/null || { cat "$_vb_t" > "$_f" 2>/dev/null; rm -f "$_vb_t"; }
  # Report the before/after count if ui_print is available (it is during install).
  if command -v ui_print >/dev/null 2>&1; then
    _vb_after="$(grep -c '"packageName"' "$_f" 2>/dev/null)"
    _vb_before=$((_vb_after - $(printf '%s' "$_vb_add" | grep -c '|')))
    # One line per distinct result: the same list is injected into each copy of the config
    # (odm, vendor/odm, the staged one), and the install log printed "4 -> 19" three times.
    if [ "${_vb_after:-0}" -gt 0 ] && [ "${_ASB_VB_LAST:-}" != "${_vb_before}>${_vb_after}" ]; then
      ui_print "      + ${ASB_D_RETOUCH:-retouch apps}: ${_vb_before} -> ${_vb_after}"
      _ASB_VB_LAST="${_vb_before}>${_vb_after}"
    fi
  fi
  return 0
}

asb_tw_inject_camera() {
  _f="$1"; [ -f "$_f" ] || return 0
  grep -q '"sunsetBrightScale"' "$_f" || return 0
  _ind="$(sed -n 's/\([[:space:]]*\)"sunsetBrightScale".*/\1/p' "$_f" | head -1)"
  for _kv in "blueSatParam:1.05" "nightDownGainParam:0.4" \
             "nightDownGainParamHizoom:0.4" "nightDownGainParamFront:0.4" \
             "dayDownGainDarkBoostParam:1.4"; do
    _k="${_kv%%:*}"; _val="${_kv#*:}"
    grep -q "\"$_k\"" "$_f" && continue
    asb_tw_sedi "/\"sunsetBrightScale\"/a\\
${_ind}\"${_k}\": ${_val}," "$_f"
  done
}

# Save a baseline copy. $1 = module file, $2 = "force" to overwrite an existing
# baseline (used at install so a reinstall re-captures the fresh base tweaks).
asb_tw_save_base() {
  _f="$1"; _force="$2"
  [ -f "$_f" ] || return 0
  mkdir -p "$ASB_TWEAK_BASE_DIR" 2>/dev/null
  _bp="$(asb_tw_base_path "$_f")"
  [ "$_force" != "force" ] && [ -f "$_bp" ] && return 0
  cp -f "$_f" "$_bp" 2>/dev/null || return 0
  case "$_bp" in *conf_tuning_params.json.asbbase) asb_tw_base_rom_stamp "$_bp" ;; esac
  return 0
}

# Restore a file from its baseline if one exists. $1 = module file
asb_tw_restore_base() {
  _f="$1"
  _bp="$(asb_tw_base_path "$_f")"
  [ -f "$_bp" ] || return 1
  # If the live file already equals the baseline, do NOT rewrite it. Rewriting
  if cmp -s "$_bp" "$_f" 2>/dev/null; then
    return 0
  fi
  _t="${_f}.asbrb$$"
  if cat "$_bp" > "$_t" 2>/dev/null; then
    chmod --reference="$_f" "$_t" 2>/dev/null || chmod 0644 "$_t" 2>/dev/null
    chown --reference="$_f" "$_t" 2>/dev/null
    _ctx="$(ls -Z "$_f" 2>/dev/null | awk '{print $1}')"
    case "$_ctx" in u:object_r:*) chcon "$_ctx" "$_t" 2>/dev/null ;; esac
    mv -f "$_t" "$_f" 2>/dev/null || { cp -f "$_bp" "$_f" 2>/dev/null; rm -f "$_t" 2>/dev/null; }
  else
    rm -f "$_t" 2>/dev/null; cp -f "$_bp" "$_f" 2>/dev/null || true
  fi
  return 0
}

# Main boot-time entry: restore baselines, then apply aggressive layers per
# the current toggle state. $1 = MODDIR
asb_apply_dynamic_tweaks() {
  _md="$1"
  [ -n "$_md" ] && [ -d "$_md" ] || return 0
  _conf="$_md/config/governor.conf"

  # Detect OP12 (pineapple/SM8650) and whether we're on APatch. The camera-conf
  _tw_plat="$(getprop ro.board.platform 2>/dev/null)"
  [ -z "$_tw_plat" ] && _tw_plat="$(getprop ro.hardware.chipname 2>/dev/null)"
  _is_op12=false
  case "$_tw_plat" in pineapple|sm8650*) _is_op12=true ;; esac
  _is_apatch=false
  if [ "${APATCH:-}" = "true" ] || [ -d /data/adb/ap ] || [ -f /data/adb/apd ]; then
    if [ "${KSU:-}" = "true" ] || [ -f /data/adb/ksud ]; then
      [ "${APATCH:-}" = "true" ] && _is_apatch=true
    else
      _is_apatch=true
    fi
  fi
  _skip_cam=false
  [ "$_is_op12" = "true" ] && [ "$_is_apatch" = "true" ] && _skip_cam=true

  # Mixer/DAC half: its own axis now (audio_dac_hifi), separate from audio_profile.
  # Legacy AUDIO_AGGRESSIVE is honoured so an un-migrated config keeps working.
  _audio_aggr="$(asb_tw_dac_mode "$_conf")"
  # Camera settings come from the user's config. During an install $_md is the staging
  # dir whose governor.conf is still the shipped one (the user's answers are carried over
  # much later), so grading from it would write a STOCK table over the copy the installer
  # had just graded. Read the running module's config instead when there is one.
  _cam_conf="$_conf"
  case "$_md" in
    */modules_update/*)
      [ -f /data/adb/modules/AutoSystemBoost/config/governor.conf ] \
        && _cam_conf=/data/adb/modules/AutoSystemBoost/config/governor.conf ;;
  esac

  # --- AUDIO mixer files --- Respect the installer categories individually.
  # The caller only checks "AUDIO or CAMERA", so without this a user who kept CAMERA but
  # dropped AUDIO would still get their mixer files rewritten every boot - which is exactly the
  # kind of "I skipped it but something still applies" breakage that fights external DSPs.
  if asb_tw_feature_on AUDIO; then
  for _mx in $(find "$_md/system/vendor/etc/audio" "$_md/system/vendor/odm/etc/audio" \
                    -type f -name "mixer_paths*.xml" 2>/dev/null); do
    # Capture a baseline of the current (pre-aggressive) file if we have none
    asb_tw_save_base "$_mx"          # no-op if a baseline already exists
    asb_tw_restore_base "$_mx"       # revert to clean base before re-applying
    if [ "$_audio_aggr" != "0" ]; then
      asb_tw_aggr_audio "$_mx" "$_audio_aggr"
    fi
  done
  fi

  # --- CAMERA video_beauty app list ---
  # Gated on CAMERA like the rest, but deliberately NOT on _cam_level: the level scales
  # the tone grading, whereas this only makes apps visible in the Settings screen.
  if asb_tw_feature_on CAMERA; then
    for _vbf in "$_md/odm/etc/camera/config/video_beauty_default_config" \
                "$_md/system/vendor/odm/etc/camera/config/video_beauty_default_config" \
                "$_md/system/odm/etc/camera/config/video_beauty_default_config"; do
      [ -f "$_vbf" ] || continue
      asb_tw_vb_add_apps "$_vbf"
    done
  fi

  # --- CAMERA conf_tuning --- patch BOTH the /vendor/odm and the direct /odm
  asb_tw_feature_on CAMERA || _skip_cam=true
  [ "$_skip_cam" = "true" ] || asb_tw_camera_tuning "$_md" "$_cam_conf"
}

# The tone-table half of the camera layer: rebuild every module copy of
# conf_tuning_params.json from its stock baseline with the settings in $2.
# Called by the boot pass above and, live, by asb_camera_tools.sh (grade apply): one
# engine for both, so a style applied from the WebUI is the same file the next boot builds.
# Sets _tw_cam_changed=1 when a module copy really changed.
asb_tw_camera_tuning() {
  _md="$1"; _cam_conf="$2"; _tw_cam_changed=0
  _cam_inject="$(asb_tw_flag CAMERA_AGGRESSIVE_INJECT "$_cam_conf")"
  _cam_level="$(asb_tw_camera_level "$_cam_conf")"
  _cam_grade_needed=0
  asb_tw_camera_grade_needed "$_cam_conf" && _cam_grade_needed=1

  # Rescue a stock baseline when the installer had to skip the camera.
  #
  # The installer refuses to clone conf_tuning_params.json when the live file fails the BT.601
  # chroma test, because on an update installed over a RUNNING module that path is still the
  # old module's graded overlay and copying it is what made the grade compound.
  # Correct - but it leaves nothing behind: no overlay file, so no baseline, so the grade
  # silently does nothing and asb_diag reports "grade(lvl4) live file differs from stock: FAIL"
  # on a device where the setting is on.
  #
  # By the time we run, that old overlay is gone: this boot mounted the NEW module, which has
  # no camera file.
  # Also when the baseline that exists is not stock (an install up to fix65 overwrote the
  # clone-time baseline with the graded file): drop it and capture stock again.
  for _cam_bchk in "$_md/odm/etc/camera/conf_tuning_params.json" \
                   "$_md/system/odm/etc/camera/conf_tuning_params.json" \
                   "$_md/system/vendor/odm/etc/camera/conf_tuning_params.json"; do
    _cam_bp="$(asb_tw_base_path "$_cam_bchk")"
    if [ -f "$_cam_bp" ] && ! asb_tw_cam_stock "$_cam_bp"; then
      rm -f "$_cam_bp" "$_cam_bp.rom" 2>/dev/null
      asb_log "camera: dropped a graded baseline ($_cam_bp)" 2>/dev/null
    elif [ -f "$_cam_bp" ] && ! asb_tw_base_rom_ok "$_cam_bp"; then
      rm -f "$_cam_bp" "$_cam_bp.rom" 2>/dev/null
      asb_log "camera: dropped a baseline from another ROM build ($_cam_bp)" 2>/dev/null
    fi
  done
  if [ "$_cam_grade_needed" = 1 ]; then
    for _cam_rescue in /odm/etc/camera/conf_tuning_params.json \
                       /vendor/odm/etc/camera/conf_tuning_params.json; do
      [ -f "$_cam_rescue" ] || continue
      # Same name the module copies use (odm/etc/camera/... -> odm_etc_camera_...).
      _cam_rb="$ASB_TWEAK_BASE_DIR/$(printf '%s' "${_cam_rescue#/vendor/}" | sed 's|^/||' | tr '/' '_').asbbase"
      [ -f "$_cam_rb" ] && continue
      # Only ever store something that still looks like the untouched matrix.
      grep -m1 -o '"Main1x_Rgb2YuvParams"[^]]*]' "$_cam_rescue" 2>/dev/null \
        | grep -q -- '-0\.1687[0-9]*' || continue
      mkdir -p "$ASB_TWEAK_BASE_DIR" 2>/dev/null
      cp -f "$_cam_rescue" "$_cam_rb" 2>/dev/null \
        && asb_tw_base_rom_stamp "$_cam_rb" \
        && { command -v asb_log >/dev/null 2>&1 && asb_log "camera: captured stock baseline from $_cam_rescue (installer had skipped it)"; }
      break
    done
    # test38: a stock baseline without a module copy graded nothing, every pass ended "applied
    # unchanged" and the card stayed "not applied" (13R field log). Put the module copy back
    # from that stock baseline; the grade below then has a file to work on, and the module
    # mount brings it in front of the camera.
    _cam_have=0
    for _cam_mc in "$_md/odm/etc/camera/conf_tuning_params.json" \
                   "$_md/system/vendor/odm/etc/camera/conf_tuning_params.json" \
                   "$_md/system/odm/etc/camera/conf_tuning_params.json"; do
      [ -f "$_cam_mc" ] && { _cam_have=1; break; }
    done
    if [ "$_cam_have" = 0 ]; then
      for _cam_rescue in /odm/etc/camera/conf_tuning_params.json \
                         /vendor/odm/etc/camera/conf_tuning_params.json; do
        _cam_rb="$ASB_TWEAK_BASE_DIR/$(printf '%s' "${_cam_rescue#/vendor/}" | sed 's|^/||' | tr '/' '_').asbbase"
        [ -f "$_cam_rb" ] && asb_tw_cam_stock "$_cam_rb" || continue
        case "$_cam_rescue" in
          /vendor/*) _cam_mc="$_md/system/vendor/odm/etc/camera/conf_tuning_params.json" ;;
          *) _cam_mc="$_md/odm/etc/camera/conf_tuning_params.json" ;;
        esac
        mkdir -p "${_cam_mc%/*}" 2>/dev/null
        cp -f "$_cam_rb" "$_cam_mc" 2>/dev/null \
          && { command -v asb_log >/dev/null 2>&1 && asb_log "camera: module copy restored from the stock baseline ($_cam_mc)"; }
        break
      done
    fi
  fi

  for _cf in "$_md/odm/etc/camera/conf_tuning_params.json" \
             "$_md/system/vendor/odm/etc/camera/conf_tuning_params.json" \
             "$_md/system/odm/etc/camera/conf_tuning_params.json"; do
    [ -f "$_cf" ] || continue
    # Only a stock file may become the baseline; a graded one is left as it is.
    asb_tw_cam_stock "$_cf" && asb_tw_save_base "$_cf"
    _bp="$(asb_tw_base_path "$_cf")"
    [ -f "$_bp" ] || continue
    # Build the DESIRED final conf in a temp from the clean baseline, apply the
    _des="${_cf}.asbdes$$"
    cp -f "$_bp" "$_des" 2>/dev/null || { rm -f "$_des"; continue; }
    if [ "$_cam_grade_needed" = 1 ]; then
      # Grade with asb_camera_grade.sh - the SAME engine the installer uses. This is
      # required for Camera Grade and for any independent non-stock camera control.
      #
      # This used to call asb_tw_aggr_camera, a stack of sed rules keyed to literal stock
      # values (find 0.35, write 0.55).
      _cam_graded=0
      if [ -r "$_md/runtime/asb_camera_grade.sh" ]; then
        # "Extended" injects the tone keys a trimmed stock conf_tuning lacks (OP12/OP13);
        # on a OnePlus 15 every key is already present so this is a no-op. It runs on the
        # temp copy BEFORE grading, so injected keys get scaled like any other.
        if [ "$_cam_inject" = "1" ]; then
          cp -f "$_bp" "$_des" 2>/dev/null
          asb_tw_inject_camera "$_des"
          _cam_grade_src="$_des.inj"
          mv -f "$_des" "$_cam_grade_src" 2>/dev/null
        else
          _cam_grade_src="$_bp"
        fi
        MODDIR="$_md" ASB_CAMERA_LEVEL_IN="$_cam_level" \
          ASB_CAM_GRAIN_IN="$(asb_tw_int CAMERA_GRAIN "$_cam_conf" 3)" \
          ASB_CAM_CONTRAST_IN="$(asb_tw_int CAMERA_CONTRAST "$_cam_conf" 3)" \
          ASB_CAM_PORTRAIT_IN="$(asb_tw_int CAMERA_PORTRAIT "$_cam_conf" 0)" \
          ASB_CAM_LOWLIGHT_IN="$(asb_tw_int CAMERA_LOWLIGHT "$_cam_conf" 0)" \
          sh "$_md/runtime/asb_camera_grade.sh" "$_cam_grade_src" "$_des" >/dev/null 2>&1 \
          && _cam_graded=1
        [ "$_cam_grade_src" = "$_bp" ] || rm -f "$_cam_grade_src" 2>/dev/null
      fi
      # Belt and braces: if the grader could not run, leave the baseline in place
      # rather than falling back to an engine that is known not to work here.
      [ "$_cam_graded" = "1" ] || cp -f "$_bp" "$_des" 2>/dev/null
      # structural safety net: unbalanced braces -> fall back to the baseline.
      _ob="$(tr -cd '{' < "$_des" 2>/dev/null | wc -c)"
      _cb="$(tr -cd '}' < "$_des" 2>/dev/null | wc -c)"
      if [ "$_ob" != "$_cb" ] || [ "${_ob:-0}" = "0" ]; then
        cp -f "$_bp" "$_des" 2>/dev/null
      fi
    else
      # All five controls at stock: the copy is the stock table again, so the grade
      # marker of this destination (asb_camera_grade.sh asb_grade_mark_path) no longer
      # describes it. Left behind, the WebUI compared stock settings with the last
      # grade's values and showed "applies after reboot" for ever.
      _cam_gm="$(printf '%s' "$_cf" | sed -e 's|/data/adb/modules_update/|/data/adb/modules/|' -e 's|^/||; s|/|_|g')"
      rm -f "${ASB_GRADE_DIR:-/data/adb/asb/grade_marks}/$_cam_gm.mark" \
            "${ASB_GRADE_DIR:-/data/adb/asb/grade_marks}/$_cam_gm.mark.stats" 2>/dev/null
    fi
    # swap in only on a real difference, preserving mode/owner/SELinux context.
    if ! cmp -s "$_des" "$_cf" 2>/dev/null; then
      chmod --reference="$_cf" "$_des" 2>/dev/null || chmod 0644 "$_des" 2>/dev/null
      chown --reference="$_cf" "$_des" 2>/dev/null
      _ctx="$(ls -Z "$_cf" 2>/dev/null | awk '{print $1}')"
      case "$_ctx" in u:object_r:*) chcon "$_ctx" "$_des" 2>/dev/null ;; esac
      mv -f "$_des" "$_cf" 2>/dev/null || { cat "$_des" > "$_cf" 2>/dev/null; rm -f "$_des"; }
      _tw_cam_changed=1
    else
      rm -f "$_des" 2>/dev/null
    fi
  done
}

# Install-time entry: (re)save baselines for every affected file. Forces an
# overwrite so a reinstall captures the fresh base tweaks, not a stale baseline.
asb_save_dynamic_baselines() {
  _md="$1"
  [ -n "$_md" ] && [ -d "$_md" ] || return 0
  # Build the set of baseline names that SHOULD exist for this install, saving
  # each as we go. We collect the valid names so we can prune orphans afterwards.
  _valid_bases=""
  for _mx in $(find "$_md/system/vendor/etc/audio" "$_md/system/vendor/odm/etc/audio" \
                    -type f -name "mixer_paths*.xml" 2>/dev/null); do
    asb_tw_save_base "$_mx" force
    _valid_bases="$_valid_bases $(basename "$(asb_tw_base_path "$_mx")")"
  done
  for _cam in "$_md/odm/etc/camera/conf_tuning_params.json" \
              "$_md/system/vendor/odm/etc/camera/conf_tuning_params.json" \
              "$_md/system/odm/etc/camera/conf_tuning_params.json"; do
    [ -f "$_cam" ] || continue
    # NOT forced: the installer captured the pristine baseline when it cloned the file and
    # graded the copy right after - by the time this runs the module file IS graded, and a
    # forced save here replaced the stock baseline with it (every boot then graded a graded
    # table). Save only when none exists and the file is still stock.
    asb_tw_cam_stock "$_cam" && asb_tw_save_base "$_cam"
    _valid_bases="$_valid_bases $(basename "$(asb_tw_base_path "$_cam")")"
  done
  # Orphan prune: remove any .asbbase whose source file is no longer shipped by
  if [ -d "$ASB_TWEAK_BASE_DIR" ]; then
    for _bf in "$ASB_TWEAK_BASE_DIR"/*.asbbase; do
      [ -e "$_bf" ] || continue
      _bn="$(basename "$_bf")"
      case "$_bn" in
        *conf_tuning_params.json.asbbase) asb_tw_cam_stock "$_bf" && asb_tw_base_rom_ok "$_bf" && continue ;;
      esac
      case " $_valid_bases " in
        *" $_bn "*) : ;;                      # still valid — keep
        *) rm -f "$_bf" "$_bf.rom" 2>/dev/null || true ;;  # orphan — remove
      esac
    done
  fi
}
