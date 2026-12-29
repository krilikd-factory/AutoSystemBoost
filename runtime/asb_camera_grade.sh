#!/system/bin/sh
# asb_camera_grade.sh - camera grading by RATIO, not by matching known values.
#
# Why this exists, and why the previous approach could not work.
#
# The old grading was a stack of sed rules matching literal numbers: find 0.35, write 0.55.
# A OnePlus 15 ships values already at or above what "level 4" was reaching for, so every rule
# missed and the setting did nothing at all - users moved the slider to 4, enabled Extended,
# and correctly reported no difference.
#
# Scaling instead of substituting removes the dependency entirely: whatever the device
# ships, level N multiplies it. A phone tuned conservatively gets a bigger absolute push
# than one tuned aggressively, which is also the behaviour you want.
#
# Three parameters, chosen because they are the three a person actually sees:
#
# saturation Rgb2YuvParamsSet.*_Rgb2YuvParams - the RGB->YUV matrix.
# Clamped at 1.0: it is a blend weight, and above 1 the result is undefined rather than more
# detailed.
#
# Everything else in the file is left alone on purpose. Noise, tone mapping and black
# level interact with each other and with the sensor, and a ratio applied blind to those
# produces artefacts rather than a nicer picture.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"

# Level from the environment first, config second.
#
# At install time $MODDIR/config/governor.conf is still the pristine shipped file - the
# carry-over that copies the user's answers into it runs about 1300 lines after the camera
# overlay is built.
_lvl="${ASB_CAMERA_LEVEL_IN:-}"
if [ -z "$_lvl" ]; then
  _lvl="$(grep -E '^[[:space:]]*CAMERA_LEVEL=' "$CONF" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r')"
fi
case "$_lvl" in ''|*[!0-9]*) _lvl=0 ;; esac
[ "$_lvl" -gt 10 ] 2>/dev/null && _lvl=10

# Per-level ratios, in percent to keep the shell in integers.
#
# Strength is intentionally progressive: 1–6 remains useful for natural tuning, while
# 7–10 is visibly stylised. The high end now goes beyond the former level-8 maximum, but
# remains capability-safe: blend weights clamp at 1.0 and all numeric values at +/-64.
case "$_lvl" in
  1)  _sat=104; _ai=112; _sharp=108 ;;
  2)  _sat=110; _ai=126; _sharp=118 ;;
  3)  _sat=118; _ai=142; _sharp=132 ;;
  4)  _sat=128; _ai=160; _sharp=150 ;;
  5)  _sat=140; _ai=180; _sharp=172 ;;
  6)  _sat=155; _ai=200; _sharp=198 ;;
  7)  _sat=175; _ai=230; _sharp=230 ;;
  8)  _sat=200; _ai=260; _sharp=270 ;;
  9)  _sat=225; _ai=300; _sharp=305 ;;
  10) _sat=250; _ai=340; _sharp=350 ;;
  *)  _sat=100; _ai=100; _sharp=100 ;;
esac

# ── the four independent controls ─────────────────────────────────────────────
_cfg_num() {
  _v="${2:-}"
  [ -n "$_v" ] || _v="$(grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
                        | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_v" in ''|*[!0-9]*) echo "" ;; *) echo "$_v" ;; esac
}

# Grain.
# addNoiseWeight* is deliberately ADDED noise - the camera puts grain back after denoising,
# because a perfectly smooth image reads as plastic.
_grain="$(_cfg_num CAMERA_GRAIN "$ASB_CAM_GRAIN_IN")"
case "$_grain" in ''|*[!0-9]*) _grain=3 ;; esac
[ "$_grain" -gt 10 ] 2>/dev/null && _grain=10
# 3 is stock. The upper range is intentionally stylised: level 10 is 16x the shipped
# additive grain. This remains a bounded stock-source ratio (numeric ceiling 64), not a
# compounding edit; the apply-coverage sidecar tells the UI when a firmware exposes no
# usable addNoiseWeight value instead of pretending that a larger percentage must work.
case "$_grain" in
  0) _grain_pct=0 ;;
  1) _grain_pct=35 ;;
  2) _grain_pct=70 ;;
  3) _grain_pct=100 ;;
  4) _grain_pct=150 ;;
  5) _grain_pct=225 ;;
  6) _grain_pct=325 ;;
  7) _grain_pct=450 ;;
  8) _grain_pct=600 ;;
  9) _grain_pct=800 ;;
  *) _grain_pct=1600 ;;
esac

# Contrast and colour depth, from the tone-mapping block: the *contrastScale and
# SatuColorScale knobs. Separate from the saturation above, which works on the colour
# matrix - this one shapes the curve rather than the gamut.
_contrast="$(_cfg_num CAMERA_CONTRAST "$ASB_CAM_CONTRAST_IN")"
case "$_contrast" in ''|*[!0-9]*) _contrast=3 ;; esac
[ "$_contrast" -gt 10 ] 2>/dev/null && _contrast=10
# 3 = stock, exactly 100%; 10 reaches 170% for intentionally visible curve depth.
_contrast_pct=$(( 70 + _contrast * 10 ))

# Portrait AI.
# A ratio cannot move zero, so this one writes ABSOLUTE values.
_portrait="$(_cfg_num CAMERA_PORTRAIT "$ASB_CAM_PORTRAIT_IN")"
case "$_portrait" in ''|*[!0-9]*) _portrait=0 ;; esac
[ "$_portrait" -gt 6 ] 2>/dev/null && _portrait=6
case "$_portrait" in
  1) _p1="0.15"; _p2="0.2";  _p3="0.25" ;;
  2) _p1="0.25"; _p2="0.35"; _p3="0.4"  ;;
  3) _p1="0.4";  _p2="0.5";  _p3="0.55" ;;
  4) _p1="0.55"; _p2="0.65"; _p3="0.7"  ;;
  5) _p1="0.7";  _p2="0.8";  _p3="0.85" ;;
  6) _p1="0.85"; _p2="0.92"; _p3="1.0"  ;;
  *) _p1=""; _p2=""; _p3="" ;;
esac

# Macro and low-light sharpening.
_lowlight="$(_cfg_num CAMERA_LOWLIGHT "$ASB_CAM_LOWLIGHT_IN")"
case "$_lowlight" in ''|*[!0-9]*) _lowlight=0 ;; esac
[ "$_lowlight" -gt 10 ] 2>/dev/null && _lowlight=10
if [ "$_lowlight" -gt 0 ] 2>/dev/null; then
  _low_pct=$(( 100 + _lowlight * 22 ))
else
  _low_pct="$_sharp"
fi

# Fingerprint: the structural guarantee that a file is never graded twice.
#
# The chroma check that guards the baseline is a heuristic - it works because stock happens to
# be the exact BT.601 matrix, and it would stop working the day a device ships something else.
# Compounding cost three rounds of debugging (x1.28 -> x1.51 -> x1.93 -> x2.47 on one user's
# phone), so it is worth closing structurally rather than probably.
#
# The marker records the hash of the SOURCE plus the settings that produced the output.
# A file carrying a marker is already a result, never an input; a file whose marker does not
# match the current settings is a result of DIFFERENT settings, and regrading it from there
# would compound just as badly.
ASB_GRADE_MARK="ASBGRADE"

# The marker lives in a SIDECAR, never inside the file.
#
# The obvious place was a trailing comment - and a trailing "// ..." makes the file invalid
# JSON, which the camera HAL parses at every open.
# Tested rather than assumed: a marker line appended to the real tuning file fails json.load
# outright.
ASB_GRADE_DIR="${ASB_GRADE_DIR:-/data/adb/asb/grade_marks}"

# Normalise the path before it becomes a marker name.
#
# On a real device the markers accumulated: ten of them for two files, carrying suffixes
# like .asbdes1856 and .graded from whatever temporary name the installer happened to use
# that run. Each install left more behind, and a marker for a path that no longer exists
# protects nothing - so the compounding guard was quietly getting weaker with every
# update while the directory grew.
#
# Strip the temp suffixes and collapse the two module locations (modules/ and
# modules_update/) to one, because they are the same file at different points in an
# install. One marker per real destination, overwritten in place.
asb_grade_mark_norm() {
  printf '%s' "$1" \
    | sed -e 's/\.asbdes[0-9]*$//' -e 's/\.graded$//' -e 's/\.tmp$//' \
          -e 's|/data/adb/modules_update/|/data/adb/modules/|'
}

asb_grade_mark_path() {
  set -- "$(asb_grade_mark_norm "$1")"
  # One marker per destination, named after the path so two destinations cannot collide.
  printf '%s/%s.mark' "$ASB_GRADE_DIR" \
    "$(printf '%s' "$1" | sed 's|^/||; s|/|_|g')"
}

asb_camera_grade_file() {
  _src="$1"; _dst="$2"
  [ -f "$_src" ] || return 1

  # Refuse a source that is itself a graded result.
  if [ -f "$(asb_grade_mark_path "${_src%.graded}")" ]; then
    echo "camera grade: source is a previous result - refusing to compound"
    return 2
  fi

  # Independent sliders must work on their own. Previously any Camera Grade = 0
  # short-circuited here, so a saved max Grain/Contrast/Portrait/Low-light choice
  # produced an unchanged baseline and looked like a broken toggle.
  if ! [ "$_lvl" -gt 0 ] 2>/dev/null \
     && [ "$_grain" = 3 ] && [ "$_contrast" = 3 ] \
     && [ "$_portrait" = 0 ] && [ "$_lowlight" = 0 ]; then
    cp -f "$_src" "$_dst" 2>/dev/null
    return 0
  fi

  _grade_stats="$(asb_grade_mark_path "${_dst%.graded}").stats"
  mkdir -p "$ASB_GRADE_DIR" 2>/dev/null
  rm -f "$_grade_stats.tmp" 2>/dev/null
  awk -v SAT="$_sat" -v AI="$_ai" -v SHARP="$_sharp" \
      -v GRAIN="$_grain_pct" -v CONTR="$_contrast_pct" -v LOW="$_low_pct" \
      -v P1="$_p1" -v P2="$_p2" -v P3="$_p3" -v INBLK="" \
      -v STATS="$_grade_stats.tmp" '
    # Multiply every number inside the bracketed list that follows key, in place.
    # from/to are 1-based element positions; 0 means "all of them".
    function scale_list(line, key, pct, from, to,    head, body, tail, n, a, i, out, v) {
      if (index(line, "\"" key "\"") == 0) return line
      head = substr(line, 1, index(line, "\"" key "\"") + length(key) + 1)
      body = substr(line, length(head) + 1)
      if (index(body, "[") == 0) return line
      head = head substr(body, 1, index(body, "["))
      body = substr(body, index(body, "[") + 1)
      if (index(body, "]") == 0) return line
      tail = substr(body, index(body, "]"))
      body = substr(body, 1, index(body, "]") - 1)
      n = split(body, a, ",")
      out = ""
      for (i = 1; i <= n; i++) {
        v = a[i] + 0
        if ((from == 0) || (i >= from && i <= to)) {
          v = v * pct / 100.0
          if (key ~ /BlendWeight/ && v > 1.0) v = 1.0
          if (v > 64.0) v = 64.0
          if (v < -64.0) v = -64.0
        }
        out = out (i > 1 ? ", " : "") sprintf("%.6g", v)
      }
      return head out tail
    }
    # Scale a bare "key": number, as opposed to a bracketed list.
    function scale_num(line, key, pct,    head, body, tail, v, i, c) {
      if (index(line, "\"" key "\"") == 0) return line
      head = substr(line, 1, index(line, "\"" key "\"") + length(key) + 1)
      body = substr(line, length(head) + 1)
      i = index(body, ":")
      if (i == 0) return line
      head = head substr(body, 1, i)
      body = substr(body, i + 1)
      # A list is not a scalar zero followed by trailing text. Leave it for scale_list;
      # treating "[...]" as trailing data both corrupted JSON and reported false coverage.
      if (body ~ /^[[:space:]]*\[/) return line
      tail = ""
      for (i = 1; i <= length(body); i++) {
        c = substr(body, i, 1)
        if (c !~ /[0-9.eE+ -]/) { tail = substr(body, i); body = substr(body, 1, i - 1); break }
      }
      v = body + 0
      v = v * pct / 100.0
      if (v > 64.0) v = 64.0
      if (v < 0) v = 0
      return head " " sprintf("%.6g", v) tail
    }
    # Replace a bracketed list with three fixed values.
    # Needed where the stock value is zero and no ratio can lift it - but it must never pull a
    # value DOWN.
    function set_list3(line, key, a, b, c,    head, body, tail, n, arr, i, out, v, t) {
      if (index(line, "\"" key "\"") == 0) return line
      head = substr(line, 1, index(line, "\"" key "\"") + length(key) + 1)
      body = substr(line, length(head) + 1)
      if (index(body, "[") == 0) return line
      head = head substr(body, 1, index(body, "["))
      body = substr(body, index(body, "[") + 1)
      if (index(body, "]") == 0) return line
      tail = substr(body, index(body, "]"))
      body = substr(body, 1, index(body, "]") - 1)
      n = split(body, arr, ",")
      out = ""
      for (i = 1; i <= n; i++) {
        v = arr[i] + 0
        t = (i == 1) ? a + 0 : ((i == 2) ? b + 0 : c + 0)
        if (i <= 3 && t > v) v = t          # only ever upwards
        if (v > 1.0) v = 1.0                # blend weight ceiling
        out = out (i > 1 ? ", " : "") sprintf("%.6g", v)
      }
      return head out tail
    }
    # Which EnhanceNet sub-block are we inside? Portrait weights are only meaningful in
    # the portrait ones; setting them in the pet or concert blocks would be noise.
    /"EnhanceNet[A-Za-z]*Params"[[:space:]]*:/ {
      if ($0 ~ /Portrait/) INBLK = "portrait"; else INBLK = "other"
    }
    /"(Macro|Livehouse)Params"[[:space:]]*:/ { INBLK = "lowlight" }
    /"NormalParams"[[:space:]]*:/            { INBLK = "normal" }
    {
      line = $0
      # Chroma rows only: elements 4..9 of the 3x3 RGB->YUV matrix. Touching 1..3 would
      # shift luma, i.e. change exposure, which is not what a saturation control does.
      if (line ~ /_Rgb2YuvParams/) {
        for (k = 1; k <= NK; k++) { }
        n = split(line, dummy, "")
        if (line ~ /"Main1x_Rgb2YuvParams"/) line = scale_list(line, "Main1x_Rgb2YuvParams", SAT, 4, 9)
        if (line ~ /"Main2x_Rgb2YuvParams"/) line = scale_list(line, "Main2x_Rgb2YuvParams", SAT, 4, 9)
        if (line ~ /"UW_Rgb2YuvParams"/)     line = scale_list(line, "UW_Rgb2YuvParams",     SAT, 4, 9)
        if (line ~ /"Tele1_Rgb2YuvParams"/)  line = scale_list(line, "Tele1_Rgb2YuvParams",  SAT, 4, 9)
        if (line ~ /"Tele2_Rgb2YuvParams"/)  line = scale_list(line, "Tele2_Rgb2YuvParams",  SAT, 4, 9)
        # No Front_Rgb2YuvParams exists - the colour matrix block covers the rear cameras only
        # (Main1x, Main2x, UW, Tele1, Tele2).
      }
      if (line ~ /BlendWeight/) {
        line = scale_list(line, "BlendWeight",       AI, 0, 0)
        line = scale_list(line, "PersonBlendWeight", AI, 0, 0)
        line = scale_list(line, "SkinBlendWeight",   AI, 0, 0)
        line = scale_list(line, "FaceBlendWeight",   AI, 0, 0)
        line = scale_list(line, "SkyBlendWeight",    AI, 0, 0)
        line = scale_list(line, "HairBlendWeight",   AI, 0, 0)
      }
      if (line ~ /Scale/) {
        # Macro and Livehouse get their own factor; everything else follows the main one.
        _sf = (INBLK == "lowlight") ? LOW : SHARP
        line = scale_list(line, "BnScale",  _sf, 0, 0)
        line = scale_list(line, "QbcScale", _sf, 0, 0)
      }
      # Added grain. Discover every addNoiseWeight* key instead of maintaining a model-
      # specific name list: firmware variants add UltraWide/Front and mode-specific keys,
      # and the old fixed list silently left those at stock even at level 10.
      if (line ~ /addNoiseWeight/) {
        _noise_rest = line
        while (match(_noise_rest, /"addNoiseWeight[A-Za-z0-9_]*"/)) {
          _noise_key = substr(_noise_rest, RSTART + 1, RLENGTH - 2)
          _noise_before = line
          line = scale_num(line, _noise_key, GRAIN)
          if (line == _noise_before)
            line = scale_list(line, _noise_key, GRAIN, 0, 0)
          if (line != _noise_before) GRAIN_KEYS++
          _noise_rest = substr(_noise_rest, RSTART + RLENGTH)
        }
      }
      # Tone curve: contrast and colour depth.
      if (line ~ /[Cc]ontrastScale|SatuColorScale|sunsetSatScale/) {
        _tone_before = line
        line = scale_num(line, "low20XcontrastScale",  CONTR)
        line = scale_num(line, "high20XcontrastScale", CONTR)
        line = scale_num(line, "faceBackContrastScale", CONTR)
        line = scale_num(line, "SatuColorScale",       CONTR)
        line = scale_num(line, "sunsetSatScale",       CONTR)
        if (line != _tone_before) CONTRAST_RULES++
      }
      # Portrait AI - absolute, and only inside the portrait sub-blocks.
      if (P1 != "" && INBLK == "portrait") {
        line = set_list3(line, "PersonBlendWeight", P1, P2, P3)
        line = set_list3(line, "SkinBlendWeight",   P1, P2, P3)
        line = set_list3(line, "FaceBlendWeight",   P1, P2, P3)
      }
      print line
    }
    END {
      if (STATS != "") {
        printf "grain_keys=%d\ngrain_pct=%d\ncontrast_rules=%d\ncontrast_pct=%d\n", \
          GRAIN_KEYS, GRAIN, CONTRAST_RULES, CONTR > STATS
      }
    }
  ' "$_src" > "$_dst.tmp" 2>/dev/null

  # Only accept the result if it is still a plausible file. An awk that fell over on an
  # unexpected line would otherwise hand the camera HAL a truncated config, and a camera
  # that will not open is a far worse outcome than one that is not graded.
  if [ -s "$_dst.tmp" ]; then
    _n_src=$(wc -l < "$_src" 2>/dev/null)
    _n_dst=$(wc -l < "$_dst.tmp" 2>/dev/null)
    # Structural integrity, checked portably against the SOURCE itself, not a hard-coded block
    # name. The transform only rescales numbers in place, so the line count and the number of
    # braces are invariant; a truncated or corrupted awk run breaks one of them. The old check
    # also demanded an "EnhanceNetParamsSet" block, which some stock tables (seen on OnePlus 13R
    # / giulia, whose tuning file carries TMC/Noise/Fusion/Rgb2Yuv blocks and no EnhanceNet one)
    # simply do not have - a valid graded file was then discarded, the stock table was kept, and
    # grade apply reported "unchanged" while the UI claimed the style was in use.
    _ob_src=$(tr -cd '{' < "$_src" 2>/dev/null | wc -c | tr -cd '0-9')
    _cb_src=$(tr -cd '}' < "$_src" 2>/dev/null | wc -c | tr -cd '0-9')
    _ob_dst=$(tr -cd '{' < "$_dst.tmp" 2>/dev/null | wc -c | tr -cd '0-9')
    _cb_dst=$(tr -cd '}' < "$_dst.tmp" 2>/dev/null | wc -c | tr -cd '0-9')
    if [ "$_n_src" = "$_n_dst" ] && [ "$_ob_dst" = "$_ob_src" ] && [ "$_cb_dst" = "$_cb_src" ] \
       && [ "$_ob_dst" = "$_cb_dst" ] && [ "${_ob_dst:-0}" -gt 0 ] 2>/dev/null; then
      # Stamp the result. The hash is of the SOURCE, so a later run can tell "this came
      # from the file I am about to use" from "this came from something else".
      mv -f "$_dst.tmp" "$_dst" 2>/dev/null
      [ ! -f "$_grade_stats.tmp" ] || mv -f "$_grade_stats.tmp" "$_grade_stats" 2>/dev/null
      _src_h="$(sha256sum "$_src" 2>/dev/null | cut -c1-16)"
      [ -n "$_src_h" ] || _src_h="nohash"
      mkdir -p "$ASB_GRADE_DIR" 2>/dev/null
      printf '%s=%s:%s:%s:%s:%s:%s\n' "$ASB_GRADE_MARK" "$_src_h" \
        "$_lvl" "$_grain" "$_contrast" "$_portrait" "$_lowlight" \
        > "$(asb_grade_mark_path "${_dst%.graded}")" 2>/dev/null
      return 0
    fi
  fi
  rm -f "$_dst.tmp" "$_grade_stats.tmp" 2>/dev/null
  cp -f "$_src" "$_dst" 2>/dev/null
  return 1
}

# Standalone use: asb_camera_grade.sh <src> <dst>
if [ -n "$1" ] && [ -n "$2" ]; then
  asb_camera_grade_file "$1" "$2" \
    && echo "camera grade: level $_lvl (sat ${_sat}% ai ${_ai}% sharp ${_sharp}%)" \
    || echo "camera grade: FAILED, copied source unchanged"
fi
