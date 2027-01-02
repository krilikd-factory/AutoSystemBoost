#!/system/bin/sh

case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
MODID="${MODID:-AutoSystemBoost}"

lk_resolve_moddir() {
  for d in \
    "${MODDIR:-}" \
    "/data/adb/modules/$MODID" \
    "/data/adb/modules_update/$MODID" \
    "/data/adb/ksu/modules/$MODID" \
    "/data/adb/ksu/modules_update/$MODID"; do
    [ -n "$d" ] || continue
    # The module.prop has to be ASB's own. A capture's manifest came out with an empty
    # version, no governor.conf hash and empty "requested=" network values while bin/asb
    # still hashed - MODDIR had resolved to a directory that was not this module's root.
    [ -f "$d/module.prop" ] && grep -q "^id=${MODID}\$" "$d/module.prop" 2>/dev/null \
      && [ -f "$d/config/governor.conf" ] && { echo "$d"; return 0; }
  done
  echo "/data/adb/modules/$MODID"
}

lk_resolve_gov_log() {
  for p in \
    "/dev/.asb/governor.log" \
    "$MODDIR/runtime/governor.log" \
    "$MODDIR/governor.log"; do
    [ -f "$p" ] && { echo "$p"; return 0; }
  done
  echo "/dev/.asb/governor.log"
}

# Pick a base dir the USER can actually reach, like asb_diag lands on /sdcard.
lk_resolve_outbase() {
  for _b in /sdcard /storage/emulated/0 /data/local/tmp; do
    [ -d "$_b" ] || continue
    if mkdir -p "$_b/.asb_lk_wtest" 2>/dev/null; then
      rmdir "$_b/.asb_lk_wtest" 2>/dev/null
      echo "$_b"; return 0
    fi
  done
  echo "/data/local/tmp"
}

lk_have() { command -v "$1" >/dev/null 2>&1; }

lk_get_prop() { getprop "$1" 2>/dev/null; }
# Eternal log plan C4: an anonymous install number - 16 random hex digits made once on this phone,
# kept in the ASB data folder, never derived from the serial or any other phone data. It lets the
# log summary count phones instead of logs. "Logs -> reset" in the WebUI makes a new one.
lk_install_id() {
  _iid_f="${ASB_INSTALL_ID_FILE:-/data/adb/asb/install_id}"
  _iid=""; [ -r "$_iid_f" ] && _iid="$(tr -dc '0-9a-f' < "$_iid_f" 2>/dev/null | cut -c1-16)"
  if [ "${#_iid}" != 16 ]; then
    _iid="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -dc '0-9a-f' | cut -c1-16)"
    [ "${#_iid}" = 16 ] || return 0
    mkdir -p "${_iid_f%/*}" 2>/dev/null
    printf '%s\n' "$_iid" > "$_iid_f.tmp" 2>/dev/null && mv -f "$_iid_f.tmp" "$_iid_f" 2>/dev/null
  fi
  printf '%s' "$_iid"
}

lk_status_json() {
  # One governor status per recorder tick (asb_log_full_day.sh fills LK_TICK_STATUS_JSON and
  # sets LK_TICK_STATUS_OK=1 for the tick): the perf, battery, throttle, charge and ledger rows
  # each spawned their own `asb status` before.
  if [ "${LK_TICK_STATUS_OK:-0}" = 1 ]; then printf '%s\n' "${LK_TICK_STATUS_JSON:-}"; return 0; fi
  if [ -x "$MODDIR/bin/asb" ]; then
    _lsj="$("$MODDIR/bin/asb" status 2>/dev/null)"
    [ -z "$_lsj" ] || echo "${_lsj%%"$LK_EOL"*}"
    return 0
  fi
  if lk_have asb; then
    asb status 2>/dev/null | head -1
    return 0
  fi
  if [ -f "$MODDIR/runtime/status.json" ]; then
    cat "$MODDIR/runtime/status.json" 2>/dev/null
    return 0
  fi
  echo "{}"
}

# Readers for the rows written on every tick. A tick used to cost several hundred processes, most
# of them a `cat`, a `grep | sed` or an `awk | awk` for one value each; these are built-ins.
#
# First line of a file into LK_RV, empty when it cannot be read. For one-line sysfs/proc nodes.
# Not for a number under /proc/sys: the shell reads a byte at a time and the kernel gives such a
# file out in its first read only, so 100 would come back as 1.
lk_rd() {
  LK_RV=""; IFS= read -r LK_RV 2>/dev/null < "$1" || :
}
# What Android's sh (mksh) does without a process and dash does not: rename a file, read a whole
# one, tell the time. Elsewhere the same calls start mv, cat and date.
case "${KSH_VERSION:-}" in *MIRBSD*) LK_KSH=1 ;; *) LK_KSH=0 ;; esac
lk_mv() {   # $1 -> $2, both on one file system
  [ "$LK_KSH" = 1 ] && rename "$1" "$2" 2>/dev/null && return 0
  mv -f "$1" "$2"
}
# The whole file into LK_RV (no trailing newlines), empty when it cannot be read.
lk_slurp() {
  LK_RV=""
  if [ "$LK_KSH" = 1 ]; then { LK_RV=$(<"$1"); } 2>/dev/null || :
  else LK_RV="$(cat "$1" 2>/dev/null)"; fi
}
# Seconds since 1970 into LK_RV.
lk_epoch() {
  LK_RV=""; [ "$LK_KSH" = 1 ] && LK_RV="${EPOCHREALTIME%%[.,]*}"
  case "$LK_RV" in ''|*[!0-9]*) LK_RV="$(date +%s 2>/dev/null)" ;; esac
}
# Removes those of the files named that exist; no process when none does.
lk_rm() {
  _rmn=0
  for _rmf in "$@"; do [ -e "$_rmf" ] && { _rmn=1; break; }; done
  [ "$_rmn" = 0 ] || rm -f "$@" 2>/dev/null
}
LK_TAB='	'
LK_EOL='
'
LK_CR=$(printf '\r')
# Byte counters pass 2^31 within a day and mksh counts in 32 bits: a counter of up to 18 digits is
# kept as billions (_n2h) and the rest (_n2l).
lk_num2() {
  _n2l="$1"; _n2h=0
  case "$1" in ??????????*) _n2h="${1%?????????}"; _n2l="${1#"$_n2h"}" ;; esac
  while :; do case "$_n2l" in 0?*) _n2l="${_n2l#0}" ;; *) break ;; esac; done
}
lk_num2_out() {   # billions, rest -> LK_RV
  LK_RV="$2"; [ "$1" -gt 0 ] || return 0
  while [ "${#LK_RV}" -lt 9 ]; do LK_RV="0$LK_RV"; done
  LK_RV="$1$LK_RV"
}
lk_num2_sub() {   # $1 - $2, not below 0 -> LK_RV
  case "$1:$2" in *[!0-9:]*|:*|*:|???????????????????*:*|*:???????????????????*)
    LK_RV="$(awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN { d = a - b; printf "%.0f", (d < 0 ? 0 : d) }')"; return 0 ;; esac
  lk_num2 "$1"; _nsh="$_n2h"; _nsl="$_n2l"; lk_num2 "$2"
  _nsh=$(( _nsh - _n2h )); _nsl=$(( _nsl - _n2l ))
  [ "$_nsl" -ge 0 ] || { _nsl=$(( _nsl + 1000000000 )); _nsh=$(( _nsh - 1 )); }
  if [ "$_nsh" -lt 0 ]; then LK_RV=0; else lk_num2_out "$_nsh" "$_nsl"; fi
}
# Only the digits of $1 into LK_RV, what `tr -dc '0-9'` gives.
lk_digits() {
  LK_RV="$1"
  while :; do
    case "$LK_RV" in *[!0-9]*) _dgh="${LK_RV%%[!0-9]*}"; LK_RV="$_dgh${LK_RV#"$_dgh"?}" ;; *) return 0 ;; esac
  done
}
# One clock read for a row: LK_TS_E = epoch, LK_TS_D = local time in the format of $1.
# The date command is asked once in two minutes and at each new hour (a clock change or a new time
# zone is seen then); in between the minutes and seconds are counted on from its answer.
LK_LT_E=0
lk_row_time() {
  case "$LK_KSH:${1:-}" in
    1:|1:%Y-%m-%dT%H:%M:%S)
      lk_epoch; LK_TS_E="$LK_RV"; _rts=$(( LK_TS_E - LK_LT_E ))
      if [ "$_rts" -lt 0 ] || [ "$_rts" -gt 120 ] || [ $(( _rts + LK_LT_S )) -ge 3600 ]; then
        _rtd="$(date '+%s|%Y-%m-%d %H|%M|%S' 2>/dev/null)"
        LK_TS_E="${_rtd%%\|*}"; _rtd="${_rtd#*\|}"; LK_LT_H="${_rtd%%\|*}"; _rtd="${_rtd#*\|}"
        _rtm="${_rtd%%\|*}"; _rtd="${_rtd##*\|}"
        case "$_rtm:$_rtd" in
          [0-9][0-9]:[0-9][0-9]) ;;
          *) lk_epoch; LK_TS_E="$LK_RV"; LK_TS_D=""; LK_LT_E=0; return 0 ;;   # no answer: the row keeps its epoch
        esac
        LK_LT_E="$LK_TS_E"; LK_LT_S=$(( ${_rtm#0} * 60 + ${_rtd#0} )); _rts=0
      fi
      _rts=$(( _rts + LK_LT_S )); _rtm=$(( _rts / 60 )); _rts=$(( _rts % 60 ))
      [ "$_rtm" -ge 10 ] || _rtm="0$_rtm"; [ "$_rts" -ge 10 ] || _rts="0$_rts"
      LK_TS_D="$LK_LT_H:$_rtm:$_rts"
      [ -z "${1:-}" ] || LK_TS_D="${LK_TS_D%% *}T${LK_TS_D#* }"
      return 0 ;;
  esac
  LK_TS_E="$(date "+%s|${1:-%Y-%m-%d %H:%M:%S}" 2>/dev/null)"
  LK_TS_D="${LK_TS_E#*\|}"; LK_TS_E="${LK_TS_E%%\|*}"
}
# Several keys of a file of key=value lines: LKV_<key> for every key named, empty when the file
# has none. The file is read once, whole.
lk_kv_fields() {
  _svf="$1"; shift
  _svp=""
  for _svk in "$@"; do eval "LKV_$_svk="; _svp="$_svp|$_svk"; done
  if [ "$LK_KSH" = 1 ]; then
    lk_slurp "$_svf"; _svl="$LK_RV"; _svp="$_svp|"
    _sv_ifs="$IFS"; IFS='
'; set -f; set -- $_svl; set +f; IFS="$_sv_ifs"
    for _svl in "$@"; do
      _svk="${_svl%%=*}"
      case "$_svp" in *"|$_svk|"*) [ "$_svk" = "$_svl" ] || eval "[ -n \"\$LKV_$_svk\" ] || LKV_$_svk=\${_svl#*=}" ;; esac
    done
    return 0
  fi
  _svl="$(grep -E "^(${_svp#\|})=" "$_svf" 2>/dev/null)"
  _sv_ifs="$IFS"; IFS='
'; set -f; set -- $_svl; set +f; IFS="$_sv_ifs"
  for _svl in "$@"; do
    _svk="${_svl%%=*}"; eval "[ -n \"\$LKV_$_svk\" ] || LKV_$_svk=\${_svl#*=}"
  done
  return 0
}
# The fields of the governor's status the rows carry, as LKJ_<key>; a missing key is empty. The
# JSON is one flat line, so it is split once at its commas and walked once: a `${j#*key}` per
# key is as slow as a process in mksh. Parsed again only when the text changed (one status is
# shared by all rows of a tick, lk_status_json).
LK_SJ_SRC=""; LK_SJ_OK=0
lk_status_fields() {
  if [ "${LK_TICK_STATUS_OK:-0}" = 1 ]; then _sj="${LK_TICK_STATUS_JSON:-}"; else _sj="$(lk_status_json)"; fi
  [ "$LK_SJ_OK" = 1 ] && [ "$_sj" = "$LK_SJ_SRC" ] && return 0
  LK_SJ_SRC="$_sj"; LK_SJ_OK=1
  LKJ_temp=""; LKJ_temp_valid=""; LKJ_temp_age_s=""; LKJ_temp_read_epoch=""; LKJ_temp_invalid_reason=""
  LKJ_thermal_cpu_type=""; LKJ_thermal_cpu_fallback_type=""; LKJ_thermal_cpu_zone=""
  LKJ_thermal_skin_zone=""; LKJ_thermal_surface_zone=""; LKJ_skin_temp=""; LKJ_surface_hotspot=""
  LKJ_ses_max_temp=""; LKJ_ses_max_surface_temp=""; LKJ_board_temp=""; LKJ_headroom_valid=""
  LKJ_headroom_invalid_reason=""; LKJ_headroom_pct=""; LKJ_state=""; LKJ_profile=""; LKJ_screen=""
  LKJ_idle_q=""; LKJ_bat_deep_idle=""; LKJ_bat_light_idle=""; LKJ_bat_wake_cycles=""; LKJ_dwell_sec=""
  LKJ_cap_owner=""; LKJ_perf_cap_p0=""; LKJ_perf_cap_p6=""; LKJ_skin_c=""
  _sj_ifs="$IFS"; IFS=',{'; set -f; set -- $_sj; set +f; IFS="$_sj_ifs"
  for _sjf in "$@"; do
    case "$_sjf" in
      '"state":"'*|'"profile":"'*|'"cap_owner":"'*|'"temp_invalid_reason":"'*|'"thermal_cpu_type":"'*|\
      '"thermal_cpu_fallback_type":"'*|'"headroom_invalid_reason":"'*)
        _sjk="${_sjf%%\":*}"; _sjk="${_sjk#\"}"; _sjv="${_sjf#*\":\"}"
        # No closing quote: the value holds a comma or a brace itself, so take it from the line.
        case "$_sjv" in *'"'*) ;; *) _sjv="${_sj#*\"$_sjk\":\"}" ;; esac
        eval "LKJ_$_sjk=\${_sjv%%\\\"*}" ;;
      '"temp":'*|'"temp_valid":'*|'"temp_age_s":'*|'"temp_read_epoch":'*|'"thermal_cpu_zone":'*|\
      '"thermal_skin_zone":'*|'"thermal_surface_zone":'*|'"skin_temp":'*|'"surface_hotspot":'*|\
      '"ses_max_temp":'*|'"ses_max_surface_temp":'*|'"board_temp":'*|'"headroom_valid":'*|\
      '"headroom_pct":'*|'"screen":'*|'"idle_q":'*|'"bat_deep_idle":'*|'"bat_light_idle":'*|\
      '"bat_wake_cycles":'*|'"dwell_sec":'*|'"perf_cap_p0":'*|'"perf_cap_p6":'*|'"skin_c":'*)
        _sjk="${_sjf%%\":*}"; _sjk="${_sjk#\"}"; _sjv="${_sjf#*\":}"
        eval "LKJ_$_sjk=\${_sjv%\\}}" ;;
    esac
  done
  return 0
}

lk_probe_env() {
  {
    echo "===== ENVIRONMENT PROBE $(date -u '+%Y-%m-%dT%H:%M:%SZ') ====="
    echo ""
    echo "# device"
    echo "model:           $(lk_get_prop ro.product.model)"
    echo "device:          $(lk_get_prop ro.product.device)"
    echo "brand:           $(lk_get_prop ro.product.brand)"
    echo "manufacturer:    $(lk_get_prop ro.product.manufacturer)"
    echo "hardware:        $(lk_get_prop ro.hardware)"
    echo "platform:        $(lk_get_prop ro.board.platform)"
    echo "soc_model:       $(lk_get_prop ro.soc.model)"
    echo ""
    echo "# capture"
    echo "moddir:          ${LK_MODDIR:-$MODDIR}"
    echo "module_version:  $(sed -n 's/^version=//p' "${LK_MODDIR:-$MODDIR}/module.prop" 2>/dev/null | head -1)"
    echo "install_id:      $(lk_install_id)"
    echo ""
    echo "# os"
    echo "android_release: $(lk_get_prop ro.build.version.release)"
    echo "android_sdk:     $(lk_get_prop ro.build.version.sdk)"
    echo "fingerprint:     $(lk_get_prop ro.build.fingerprint)"
    echo "oem_build:       $(lk_get_prop ro.build.display.id)"
    echo ""
    echo "# kernel"
    echo "kernel_release:  $(uname -r)"
    echo "kernel_version:  $(uname -v)"
    echo ""
    echo "# root+superuser"
    echo "ksu_present:     $(lk_have ksud && echo yes || echo no)"
    echo "magisk_present:  $(lk_have magisk && echo yes || echo no)"
    echo "selinux:         $(getenforce 2>/dev/null || echo unknown)"
    echo ""
    echo "# asb"
    # Fall back to the standard install path when MODDIR is not in the environment.
    #
    # MODDIR is exported by service.sh, so a capture started from the WebUI has it and one
    # started by hand from a shell does not. The report then prints an empty module_dir and
    # "module.prop: MISSING" on a phone whose governor is plainly running - which sends the
    # reader looking for a broken install instead of at the data.
    #
    # Only used for reporting; nothing here writes, so a wrong guess costs a wrong line in
    # one file rather than a wrong action on the device.
    _lk_moddir="$MODDIR"
    [ -n "$_lk_moddir" ] || {
      for _lk_c in /data/adb/modules/AutoSystemBoost /data/adb/modules_update/AutoSystemBoost; do
        [ -f "$_lk_c/module.prop" ] && { _lk_moddir="$_lk_c"; break; }
      done
    }
    echo "module_dir:      ${_lk_moddir:-<not found>}"
    # Same resolved path as the line above - reading $MODDIR here would report MISSING for
    # exactly the hand-started captures the fallback was added for.
    if [ -f "$_lk_moddir/module.prop" ]; then
      sed 's/^/  /' "$_lk_moddir/module.prop"
    else
      echo "  module.prop: MISSING"
    fi
    echo ""
    echo "current_profile: $(cat "$_lk_moddir/current_profile" 2>/dev/null || echo '(unreadable)')"
    echo "asb_binary:      $(lk_have asb && which asb || echo missing)"
    _gpid=$(cat /dev/.asb/governor.pid 2>/dev/null)
    [ -z "$_gpid" ] && _gpid=$(pgrep -f "bin/asb" 2>/dev/null | tr '\n' ' ')
    echo "governor_pid:    $_gpid"
    echo "governor_log:    $LK_GOV_LOG"
    echo ""
    echo "# battery"
    echo "capacity_pct:    $(cat /sys/class/power_supply/battery/capacity 2>/dev/null)"
    echo "status:          $(cat /sys/class/power_supply/battery/status 2>/dev/null)"
    echo "temp_10x:        $(cat /sys/class/power_supply/battery/temp 2>/dev/null)"
  } > "$LK_OUT_DIR/env.txt"
}

# Is the effect actually attached, not merely switched on?
#
# This field read persist.asb.dsp.enable, which is the user's setting. A diag showed the
# contradiction plainly: "requested/applied gain: 2500mB applied=2500mB published_route=bt"
# alongside "DSP enabled: 0 (0.0%)". Both were right about different things - the toggle
# was on and the gain was applied, while the engagement counter measured a flag rather than
# a living effect.
#
# The attacher publishes whether it currently holds one. Prefer that; fall back to the
# setting only when the attacher has published nothing, so an older build still reports
# something rather than a hole.
lk_dsp_live_state() {
  # Live = switched on AND an ASB effect is attached in AudioFlinger.
  #
  # route_allowed answers a different question - whether the effect processes the route
  # playing right now - and using it here counted a working DSP as "0%" for a whole
  # capture with dsp_outputs=bt and the speaker playing. The AudioFlinger pattern also
  # missed the effect's real name, "ASB Loudness". Route coverage is reported on its own
  # in the audio trace (route_allowed / inactive_reason).
  [ "$(getprop persist.asb.dsp.enable 2>/dev/null)" = "1" ] || { echo 0; return 0; }
  if lk_dumpsys media.audio_flinger 2>/dev/null \
       | grep -qiE 'ASB Loudness|AsbLoudness|asbdsp|ASB DSP'; then
    echo 1
  else
    echo 0
  fi
}

lk_dump_build_manifest() {
  # Look where the installer actually writes it.
  #
  # common/install.sh emits a full manifest - version, build date, schema, and SHA of the
  # governor, each profile and governor.conf - into runtime/. This function only checked
  # the module root, never found it, and fell through to synthesising one with an empty
  # hashes object every single time. Every capture we have carries that empty stub, which
  # is why a log cannot be tied back to a build.
  [ ! -r "$MODDIR/release-manifest.json" ] || cp "$MODDIR/release-manifest.json" "$LK_OUT_DIR/release-manifest.json"
  _lk_bm=""
  # The release workflow writes release-manifest.json at the module root; it was never on
  # this list, so even release builds fell through to the synthesized stub.
  for _c in "$MODDIR/runtime/build_manifest.json" "$MODDIR/build_manifest.json" \
            "$MODDIR/release-manifest.json"; do
    [ -f "$_c" ] && { _lk_bm="$_c"; break; }
  done
  if [ -n "$_lk_bm" ]; then
    cp "$_lk_bm" "$LK_OUT_DIR/build_manifest.json"
  else
    {
      echo "{"
      echo "  \"asb_version\":       \"$(awk -F= '/^version=/{print $2}' "$MODDIR/module.prop" 2>/dev/null)\","
      # The capture date, labelled as such. It used to be called build_date, which an
      # audit rightly flagged: the moment a log starts says nothing about the build.
      echo "  \"capture_date\":      \"$(date -u '+%Y-%m-%d %H:%M:%S')\","
      echo "  \"version_code\":      \"$(awk -F= '/^versionCode=/{print $2}' "$MODDIR/module.prop" 2>/dev/null)\","
      echo "  \"schema_version\":    10,"
      echo "  \"manifest_source\":   \"logkit_synthesized\","
      # Hash the binary that is actually installed. Debug builds ship no manifest and
      # carry the same version string build after build, so "V65-debug3" told two logs
      # nothing about whether they came from the same code. The governor's own sha256 is
      # an identity that cannot be mislabelled: same hash, same build.
      _lk_h_gov="$(sha256sum "$MODDIR/bin/asb" 2>/dev/null | awk '{print $1}')"
      _lk_h_cfg="$(sha256sum "$MODDIR/config/governor.conf" 2>/dev/null | awk '{print $1}')"
      echo "  \"hashes\": {\"bin/asb\": \"${_lk_h_gov:-unavailable}\", \"config/governor.conf\": \"${_lk_h_cfg:-unavailable}\"}"
      echo "}"
    } > "$LK_OUT_DIR/build_manifest.json"
  fi
}

lk_discover_zones() {
  {
    echo "# thermal zone discovery $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    for zd in /sys/class/thermal/thermal_zone*; do
      [ -d "$zd" ] || continue
      _id="${zd##*thermal_zone}"
      _t=$(cat "$zd/type" 2>/dev/null)
      _raw=$(cat "$zd/temp" 2>/dev/null)
      echo "zone${_id}|${_t}|raw=${_raw}"
    done
  } > "$LK_OUT_DIR/thermal_zones.txt"
  {
    _socd=$(grep '|socd|'            "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _prime=$(grep '|cpu-1-1-0|'      "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _perf=$(grep '|cpu-0-5-0|'       "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _cpullc=$(grep '|cpullc-0-0|'    "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _sfront=$(grep '|shell_front|'   "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _sframe=$(grep '|shell_frame|'   "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _sback=$(grep '|shell_back|'     "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _stherm6=$(grep '|sys-therm-6|'  "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _board=$(grep -E '\|(board_temp|board-temp|board)\|' "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    _bat=$(grep '|battery|'          "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    # Google Tensor (Pixel) names its CPU sensors BIG / MID and has no shell_* or board zone
    # (07.12 Pixel 8 log: no CPU temperature in all 160 samples). Used only when the
    # Snapdragon names above are absent; the board NTCs stand in for the surface.
    [ -n "$_prime" ] || _prime=$(grep '|BIG|' "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    [ -n "$_perf" ] || _perf=$(grep '|MID|' "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    [ -n "$_board" ] || _board=$(grep -E '\|(neutral_therm|quiet_therm|disp_therm)\|' "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -1 | cut -d'|' -f1 | tr -d 'zone')
    echo "TZ_SOCD=${_socd:-}"
    echo "TZ_CPU_PRIME=${_prime:-}"
    echo "TZ_CPU_PERF=${_perf:-}"
    echo "TZ_CPULLC=${_cpullc:-}"
    echo "TZ_SHELL_FRONT=${_sfront:-}"
    echo "TZ_SHELL_FRAME=${_sframe:-}"
    echo "TZ_SHELL_BACK=${_sback:-}"
    echo "TZ_SYSTHERM6=${_stherm6:-}"
    echo "TZ_BOARD=${_board:-}"
    echo "TZ_BATTERY=${_bat:-}"
  } > "$LK_OUT_DIR/thermal_zones_aliases.sh"
  . "$LK_OUT_DIR/thermal_zones_aliases.sh"
}

# Raw per-UID network counters, for attributing mobile data to an app.
#
# The full-day report says how much went over the modem in each phase and nothing about
# who sent it. An audit found 60-86 MiB of mobile traffic in screen-off phases and could
# only guess ("probably GMS sync, WhatsApp, Telegram") - the log had no way to answer.
#
# Stored raw, not parsed: the dumpsys netstats layout differs across Android releases and
# a parser written without a device to check it against is how a report ends up confidently
# wrong. Two captures, start and end, so the difference is the session. Capped at 2 MiB each
# because a busy device's detail dump is large and this runs twice per capture, not per tick.
# dumpsys, found by path and not by PATH.
#
# The kit runs from service.sh, from the WebUI and from a shell, and those do not agree on
# PATH. A smart_daily capture wrote "(wakeup_sources not accessible)" in all seven
# snapshots on a device where debugfs is closed - the dumpsys fallback right below it was
# skipped because "command -v dumpsys" found nothing, and not one byte of dumpsys output
# appears anywhere else in that log either. The binary was there; the lookup was not.
# The connected Wi-Fi link in one line, without its name (fix178).
#
# Every capture so far had an empty "# wifi link": the two patterns matched nothing in the
# OxygenOS 15/16 wifi dump - and the line they asked for carried the SSID and BSSID, which a
# shareable archive should not. The band is the part that matters next to Bluetooth: 2.4 GHz
# Wi-Fi and a Bluetooth headset share the same air. stdin = `cmd wifi status` and/or the wifi
# dump; the first line holding both a frequency and an RSSI is the connection (scan tables
# have no "Frequency:" with a colon). Prints e.g. "5180 MHz (5 GHz), RSSI -55 dBm, 573 Mbps, 11ax".
lk_wifi_link() {
  awk '
    # The first occurrence of each field: "Tx Link speed" and "Rx Link speed" follow "Link speed".
    function fld(re,   v) { if (!match($0, re)) return ""; v = substr($0, RSTART, RLENGTH); sub(/^[^:]*: */, "", v); return v }
    /Frequency: *[0-9]+/ && /RSSI: *-?[0-9]+/ {
      f = fld("Frequency: *[0-9]+"); r = fld("RSSI: *-?[0-9]+")
      if (f + 0 <= 0 || r + 0 <= -127) next
      l = fld("Link speed: *[0-9]+")
      w = fld("Wi-Fi standard: *[^,;]+")
      b = (f + 0 < 3000) ? "2.4 GHz" : (f + 0 < 5925) ? "5 GHz" : "6 GHz"
      printf "%s MHz (%s), RSSI %s dBm", f, b, r
      if (l != "") printf ", %s Mbps", l
      if (w != "") printf ", %s", substr(w, 1, 12)
      print ""; exit
    }'
}
lk_cmd_wifi_status() {
  if command -v cmd >/dev/null 2>&1; then cmd wifi status 2>/dev/null
  elif [ -x /system/bin/cmd ]; then /system/bin/cmd wifi status 2>/dev/null
  fi
}
# A framework collector must not be able to stop an infinite capture forever. Prefer the
# Android/toybox timeout binary; the short-lived shell watchdog is a fallback for ROMs that
# do not expose it. Neither path starts a persistent worker, and a timed-out dump is simply
# absent from that sample - no value is reused or invented to fill the gap.
lk_run_bounded() {
  _lbr_s="${1:-12}"
  case "$_lbr_s" in ''|*[!0-9]*) _lbr_s=12 ;; esac
  [ "$_lbr_s" -ge 1 ] 2>/dev/null || _lbr_s=12
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout -k 1 "$_lbr_s" "$@"
    return $?
  elif [ -x /system/bin/timeout ]; then
    /system/bin/timeout -k 1 "$_lbr_s" "$@"
    return $?
  fi
  "$@" &
  _lbr_pid=$!
  (
    sleep "$_lbr_s"
    if kill -0 "$_lbr_pid" 2>/dev/null; then
      kill -TERM "$_lbr_pid" 2>/dev/null || true
      sleep 1
      kill -KILL "$_lbr_pid" 2>/dev/null || true
    fi
  ) &
  _lbr_watch=$!
  wait "$_lbr_pid" 2>/dev/null
  _lbr_rc=$?
  kill "$_lbr_watch" 2>/dev/null || true
  wait "$_lbr_watch" 2>/dev/null || true
  return "$_lbr_rc"
}
lk_collector_event() {
  [ -n "${LK_OUT_DIR:-}" ] && [ -d "$LK_OUT_DIR" ] || return 0
  _lce_file="$LK_OUT_DIR/collector_events.tsv"
  _lce_tmp="$_lce_file.tmp.$$${LK_SUBTAG:-}"
  _lce_collector="$(printf '%s' "${1:-unknown}" | tr -d '|\r\n' | cut -c1-80)"
  _lce_rc="$(printf '%s' "${2:-unknown}" | tr -dc '0-9')"
  _lce_mono="$(awk '{printf "%d", $1}' "${ASB_LK_UPTIME_FILE:-/proc/uptime}" 2>/dev/null || echo 0)"
  {
    [ ! -s "$_lce_file" ] || tail -n 199 "$_lce_file" 2>/dev/null || true
    printf '%s|%s|%s|%s\n' "$(date +%s 2>/dev/null || echo 0)" "${_lce_mono:-0}" "$_lce_collector" "${_lce_rc:-0}"
  } > "$_lce_tmp" 2>/dev/null && mv -f "$_lce_tmp" "$_lce_file" 2>/dev/null || rm -f "$_lce_tmp" 2>/dev/null || true
}
lk_dumpsys() {
  if command -v dumpsys >/dev/null 2>&1; then _ld_bin=dumpsys
  elif [ -x /system/bin/dumpsys ]; then _ld_bin=/system/bin/dumpsys
  else return 1; fi
  _ld_service="${1:-unknown}"
  if [ -n "${LK_DC_DIR:-}" ] && [ $# = 1 ]; then
    case "$_ld_service" in
      audio|power|telephony.registry|bluetooth_manager)
        _ld_cf="$LK_DC_DIR/dump_$_ld_service"
        if [ ! -s "$_ld_cf" ]; then
          ( LK_DC_DIR=""; lk_dumpsys "$_ld_service" ) > "$_ld_cf.t" 2>/dev/null; _ld_rc=$?
          # A dump that was cut off is given to this caller and asked again by the next.
          if [ "$_ld_rc" != 0 ]; then cat "$_ld_cf.t" 2>/dev/null; rm -f "$_ld_cf.t"; return "$_ld_rc"; fi
          lk_mv "$_ld_cf.t" "$_ld_cf"
        fi
        cat "$_ld_cf" 2>/dev/null; return 0 ;;
    esac
  fi
  case "$_ld_service" in
    *[!A-Za-z0-9_:.-]*) _ld_service="$(printf '%s' "$_ld_service" | tr -d '|\r\n' | cut -c1-60)" ;;
    *) [ "${#_ld_service}" -le 60 ] || _ld_service="$(printf '%s' "$_ld_service" | cut -c1-60)" ;;
  esac
  # The full-day recorder publishes the exact service before entering the binder call.
  # Other logkit users simply retain the bounded collector without a heartbeat file.
  if command -v lk_stage >/dev/null 2>&1; then lk_stage "dumpsys:${_ld_service}"; fi
  _ld_to="${ASB_LK_DUMPSYS_TIMEOUT_S:-12}"
  case "$_ld_to" in ''|*[!0-9]*|0) _ld_to=12 ;; esac
  [ "$_ld_to" -le 120 ] 2>/dev/null || _ld_to=12
  lk_run_bounded "$_ld_to" "$_ld_bin" "$@"
  _ld_rc=$?
  case "$_ld_rc" in 124|137|143) lk_collector_event "dumpsys:${_ld_service}" "$_ld_rc" ;; esac
  return "$_ld_rc"
}
# L12: a dump into a file. mksh has no printf builtin, so a dump kept in a variable and printed
# with `printf '%s\n' "$v"` exec's toybox with one argument - over 128 KB (dumpsys audio, wifi,
# power on the OP15) that fails with "Argument list too long" and the caller reads nothing.
# Prints the file's path, empty when the dump came back empty; the caller removes it.
lk_tmp_dir() {
  for _ltd in "${LK_OUT_DIR:-}" "${TMPDIR:-}" /data/local/tmp /tmp; do
    [ -n "$_ltd" ] && [ -d "$_ltd" ] && [ -w "$_ltd" ] && { echo "$_ltd"; return 0; }
  done
  echo .
}
# V68: the hourly snapshot asked Android for the same dump again and again - audio five times,
# telephony three, power and Bluetooth twice - and each one is a walk of the service in
# system_server. Between these two calls the first answer is kept (tmpfs, this recorder only) and
# every section of the snapshot reads that one.
lk_dc_begin() {
  lk_dc_end
  for _dcb in "${ASB_LK_DC_BASE:-/dev/.asb}" "$(lk_tmp_dir)"; do
    [ -d "$_dcb" ] && [ -w "$_dcb" ] || continue
    mkdir -m 700 "$_dcb/lk_dumps.$$" 2>/dev/null || [ -d "$_dcb/lk_dumps.$$" ] || continue
    LK_DC_DIR="$_dcb/lk_dumps.$$"; return 0
  done
  return 0
}
lk_dc_end() {
  [ -n "${LK_DC_DIR:-}" ] || return 0
  for _dcf in audio power telephony.registry bluetooth_manager; do rm -f "$LK_DC_DIR/dump_$_dcf" "$LK_DC_DIR/dump_$_dcf.t" 2>/dev/null; done
  rmdir "$LK_DC_DIR" 2>/dev/null
  LK_DC_DIR=""
}
lk_dumpsys_file() {
  _ldf="$(lk_tmp_dir)/.dump_${1%% *}.$$"
  lk_dumpsys "$@" > "$_ldf" 2>/dev/null || :
  if [ -s "$_ldf" ]; then echo "$_ldf"; else rm -f "$_ldf" 2>/dev/null; fi
}
# test37 field (OnePlus 15): `dumpsys power` came back without mWakefulness in 258 of 465 ticks
# (209 of them with the display on), and the recorder took every such tick for a dark screen -
# "screen off 0 min", no night verdict, a phantom always-on-display warning. Android publishes
# each display transition in debug.tracing.screen_state (the governor reads it too, fix115):
# 2/6 on, 1 off, 3/4 doze. It stands in when the dump names no wakefulness.
lk_wake_from_prop() {
  case "$(getprop debug.tracing.screen_state 2>/dev/null)" in
    2|6) echo Awake; return 0 ;;
    1) echo Asleep; return 0 ;;
    3|4) echo Dozing; return 0 ;;
  esac
  # test41: the governor's own display state (its waiter thread follows the same property and
  # the framework's display events). Field log 09.12: with `dumpsys power` and the property both
  # empty the phase kept the last "Awake" for a whole night in Doze (00:05-08:11 "active" while
  # the kernel slept 97 %); an answer here beats a stale one.
  _lwp=""
  while IFS= read -r _lwp_l; do
    case "$_lwp_l" in screen=*) _lwp="${_lwp_l#screen=}"; break ;; esac
  done < "${ASB_LK_STATE_FILE:-/dev/.asb/state}" 2>/dev/null
  case "$_lwp" in 1) echo Awake ;; 0) echo Asleep ;; esac
}
LK_WAKE_FALLBACKS=0
lk_have_dumpsys() {
  command -v dumpsys >/dev/null 2>&1 || [ -x /system/bin/dumpsys ]
}

lk_netstats_uid_capture() {
  [ -n "$LK_OUT_DIR" ] || return 0
  # Same PATH trap as the wake-sources block: found by path, not by PATH.
  lk_have_dumpsys || return 0
  # Package names for the UIDs, once per capture.
  #
  # The netstats dump only names a UID if it happens to appear in one of its own summary
  # lines, so the heaviest talkers came out as bare "uid=10509" - the report named the
  # cost and left the user to run pm themselves. "pm list packages -U" maps every
  # installed package to its uid in one call; written once, reused by every phase.
  if [ ! -s "$LK_OUT_DIR/uid_map.txt" ] && command -v pm >/dev/null 2>&1; then
    pm list packages -U 2>/dev/null \
      | sed -n 's/^package:\([^ ]*\)  *uid:\([0-9]*\)$/\2 \1/p' \
      > "$LK_OUT_DIR/uid_map.txt" 2>/dev/null
  fi
  {
    echo "# netstats uid capture: tag=$1 epoch=$(date +%s)"
    lk_dumpsys netstats --uid 2>/dev/null || lk_dumpsys netstats detail 2>/dev/null
  } | head -c 2097152 > "$LK_OUT_DIR/netstats_uid_$1.txt" 2>/dev/null
  return 0
}

lk_snapshot_state() {
  _tag="$1"
  # Never an empty module path. Captures from the field show "ASB RUNTIME DIR", "CURRENT
  # PROFILE" and "PSTATS" empty in every snapshot while the governor was running - MODDIR
  # was empty in the recorder's environment, so "$_md/runtime" read /runtime.
  _md="${LK_MODDIR:-${MODDIR:-/data/adb/modules/${MODID:-AutoSystemBoost}}}"
  _target="$LK_OUT_DIR/${_tag}.txt"
  {
    echo "===== SNAPSHOT $_tag $(date) ====="
    echo ""
    echo "===== ASB STATUS ====="
    lk_status_json
    echo ""
    echo ""
    echo "===== ASB RUNTIME DIR ====="
    ls -la "$_md/runtime" 2>/dev/null
    echo ""
    # What the watchers decided, from their own records. A capture without these could
    # show the pedometer holding the CPU all night and not say whether the fitness limit
    # had been applied, or what the video-refresh watcher did.
    echo "===== ASB WATCHER STATE ====="
    # wakelock_multicast (fix138): who held Wi-Fi multicast - a day log carried 3 h 27 min of it
    # and no name. avoid_bad_wifi.prev and wakelock_rules_v137: what ASB changed there and when.
    # drain_meter / offdrain (fix178): the per-profile meter had never recorded a screen-off
    # window on any phone, and no capture carried its table to show it.
    for _sf in wakelock_apps wakelock_fitness_limited wakelock_fitness_uidmode wakelock_fitness_refused \
               wakelock_restricted multicast_restricted \
               wakelock_multicast wakelock_rules_v137 avoid_bad_wifi.prev \
               ltpo_video.stats ltpo_range.orig ltpo_video.lowered drain_meter drain_meter.rej offdrain_pctph_x100 offdrain_profiles; do
      [ -f "/data/adb/asb/$_sf" ] || continue
      echo "--- $_sf ---"
      head -20 "/data/adb/asb/$_sf" 2>/dev/null
    done
    [ -f /data/adb/asb/ltpo_video.log ] && { echo "--- ltpo_video.log (tail) ---"; tail -n 8 /data/adb/asb/ltpo_video.log 2>/dev/null; }
    grep -E '^screen_on_' /dev/.asb/state 2>/dev/null
    echo ""
    echo "===== CURRENT PROFILE ====="
    cat "$_md/current_profile" 2>/dev/null
    echo ""
    echo "===== PSTATS ====="
    for f in "$_md/runtime/pstats_"*.json /data/adb/asb/pstats_*.json; do
      [ -f "$f" ] || continue
      echo "--- $(basename "$f") ---"
      cat "$f"
      echo ""
    done
    echo "===== LAST 5 SESSIONS (session_history.jsonl tail) ====="
    # Lives in /data/adb/asb, not in the module: the governor writes it there.
    tail -5 /data/adb/asb/session_history.jsonl 2>/dev/null
    echo ""
    echo "===== CPU SCALING MAX (all policies) ====="
    for pd in /sys/devices/system/cpu/cpufreq/policy*; do
      [ -d "$pd" ] || continue
      _p="${pd##*policy}"
      _rel=$(cat "$pd/related_cpus" 2>/dev/null)
      _smax=$(cat "$pd/scaling_max_freq" 2>/dev/null)
      _smin=$(cat "$pd/scaling_min_freq" 2>/dev/null)
      _cur=$(cat "$pd/scaling_cur_freq" 2>/dev/null)
      echo "policy${_p} cpus=[${_rel}] max=${_smax} min=${_smin} cur=${_cur}"
    done
    echo ""
    echo "===== GPU ====="
    echo "cur_pwrlevel: $(cat /sys/class/kgsl/kgsl-3d0/cur_pwrlevel 2>/dev/null)"
    echo "max_pwrlevel: $(cat /sys/class/kgsl/kgsl-3d0/max_pwrlevel 2>/dev/null)"
    echo "min_pwrlevel: $(cat /sys/class/kgsl/kgsl-3d0/min_pwrlevel 2>/dev/null)"
    echo "gpu_busy:     $(cat /sys/class/kgsl/kgsl-3d0/gpu_busy_percentage 2>/dev/null)"
    echo "gpuclk:       $(cat /sys/class/kgsl/kgsl-3d0/gpuclk 2>/dev/null)"
    echo ""
    echo "===== BATTERY ====="
    cat /sys/class/power_supply/battery/uevent 2>/dev/null
    echo ""
    echo "===== THERMAL SERVICE DUMP ====="
    lk_dumpsys thermalservice 2>/dev/null | head -200
    echo ""
    echo "===== BG_TRIM STATE ====="
    echo "--- standby buckets (curated apps) ---"
    for _pkg in com.android.systemui com.oneplus.launcher \
                com.whatsapp org.telegram.messenger com.discord \
                com.facebook.katana com.instagram.android com.zhiliaoapp.musically \
                com.netflix.mediaclient com.google.android.gms com.android.vending; do
      _b=$(am get-standby-bucket "$_pkg" 2>/dev/null)
      [ -n "$_b" ] && echo "  $_pkg : $_b"
    done
    echo ""
    echo "--- top-app (current foreground) ---"
    lk_dumpsys activity activities 2>/dev/null | grep -E "topResumedActivity|ResumedActivity" | head -3
    echo ""
    echo "--- memcg v2 state ---"
    if [ -d /sys/fs/cgroup ]; then
      [ -r /sys/fs/cgroup/cgroup.controllers ] && echo "  controllers: $(cat /sys/fs/cgroup/cgroup.controllers 2>/dev/null)"
      for _grp in /sys/fs/cgroup/uid_*/cgroup.procs /sys/fs/cgroup/apps/uid_*/cgroup.procs; do
        [ -f "$_grp" ] || continue
        _d=$(dirname "$_grp")
        _ml=$(cat "$_d/memory.low" 2>/dev/null)
        _mh=$(cat "$_d/memory.high" 2>/dev/null)
        _mm=$(cat "$_d/memory.max" 2>/dev/null)
        [ "$_ml" = "0" ] && [ "$_mh" = "max" ] && [ "$_mm" = "max" ] && continue
        echo "  ${_d#/sys/fs/cgroup/} : low=$_ml high=$_mh max=$_mm"
      done | head -20
    fi
    echo ""
    echo "--- doze constants (must be empty for stock Doze) ---"
    settings get global device_idle_constants 2>/dev/null
    echo ""
    echo "===== ASB OBSERVABILITY ENDPOINTS ====="
    echo "--- state (key=value) ---"
    cat /dev/.asb/state 2>/dev/null || echo "  (absent)"
    echo ""
    echo "--- config_last_txn (writer provenance) ---"
    cat /data/adb/asb/config_last_txn 2>/dev/null || echo "  (absent — no config writer transaction recorded)"
    echo ""
    echo "--- recovery.json ---"
    cat /dev/.asb/recovery.json 2>/dev/null || echo "  (absent — no recovery events)"
    echo ""
    echo "--- learner_state.json ---"
    cat /dev/.asb/learner_state.json 2>/dev/null || echo "  (absent)"
    echo ""
    echo "--- conflicts.json ---"
    cat /dev/.asb/conflicts.json 2>/dev/null || echo "  (absent)"
    echo ""
    echo "--- governor_persist.log tail (last 20, survives reboot) ---"
    tail -20 /data/adb/asb/governor_persist.log 2>/dev/null || echo "  (absent)"
    echo ""
    echo "===== AUDIO HAL STATE ====="
    echo "  vendor.soter init.svc: $(getprop init.svc.vendor.soter 2>/dev/null)"
    echo "  audio.hal.output.suspend.supported: $(getprop audio.hal.output.suspend.supported 2>/dev/null)"
    echo "  vendor.qc2audio.suspend.enabled: $(getprop vendor.qc2audio.suspend.enabled 2>/dev/null)"
    echo "  ro.audio.hifi: $(getprop ro.audio.hifi 2>/dev/null)"
    echo "  persist.audio.uhqa: $(getprop persist.audio.uhqa 2>/dev/null)"
    echo "  persist.vendor.audio.power.save.setting: $(getprop persist.vendor.audio.power.save.setting 2>/dev/null)"
    echo "  af.resampler.quality: $(getprop af.resampler.quality 2>/dev/null)"
    echo "  audio.offload.buffer.size.kb: $(getprop audio.offload.buffer.size.kb 2>/dev/null)"
    echo ""
    echo "===== UX SETTINGS (profile-aware) ====="
    echo "  animator_duration_scale: $(settings get global animator_duration_scale 2>/dev/null)"
    echo "  transition_animation_scale: $(settings get global transition_animation_scale 2>/dev/null)"
    echo "  window_animation_scale: $(settings get global window_animation_scale 2>/dev/null)"
    echo "  long_press_timeout: $(settings get secure long_press_timeout 2>/dev/null)"
    echo "  multi_press_timeout: $(settings get secure multi_press_timeout 2>/dev/null)"
    echo "  adaptive_battery_management_enabled: $(settings get global adaptive_battery_management_enabled 2>/dev/null)"
    echo "  ram_expand_size: $(settings get global ram_expand_size 2>/dev/null)"
    echo "  sem_low_heat_mode: $(settings get global sem_low_heat_mode 2>/dev/null)"
    echo "  google_core_control: $(settings get global google_core_control 2>/dev/null)"
    echo ""
    echo "===== NET STATE ====="
    echo "  tcp_congestion_control: $(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)"
    echo "  default_qdisc: $(cat /proc/sys/net/core/default_qdisc 2>/dev/null)"
    echo "  tcp_mtu_probing: $(cat /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null)"
    echo "  udp_mem: $(cat /proc/sys/net/ipv4/udp_mem 2>/dev/null)"
    echo "  tcp_rmem: $(cat /proc/sys/net/ipv4/tcp_rmem 2>/dev/null)"
    echo "  tcp_wmem: $(cat /proc/sys/net/ipv4/tcp_wmem 2>/dev/null)"
    # LTE-while-screen-off: whether 5G was actually parked, not just whether the switch is
    # on. A night capture showed data_rat=LTE all night and no way to tell "5G parked by
    # ASB" from "no NR coverage here" - the script's own status and log are the answer.
    _lk_lte_md="${LK_MODDIR:-$(lk_resolve_moddir 2>/dev/null)}"
    if [ -n "$_lk_lte_md" ] && [ -f "$_lk_lte_md/runtime/asb_lte_screenoff.sh" ]; then
      echo "  lte_screenoff status:"
      MODDIR="$_lk_lte_md" sh "$_lk_lte_md/runtime/asb_lte_screenoff.sh" status 2>/dev/null | sed 's/^/    /'
      if [ -f /data/adb/asb/lte_screenoff.log ]; then
        echo "  lte_screenoff log (last 8):"
        tail -n 8 /data/adb/asb/lte_screenoff.log 2>/dev/null | sed 's/^/    /'
      fi
    fi
    echo ""
    lk_display_votes
    echo "===== WAKELOCKS (top 20 by active time) ====="
    if [ -r /sys/kernel/debug/wakeup_sources ]; then
      head -1 /sys/kernel/debug/wakeup_sources
      tail -n +2 /sys/kernel/debug/wakeup_sources | sort -k7 -n -r | head -20
    elif [ -r /d/wakeup_sources ]; then
      head -1 /d/wakeup_sources
      tail -n +2 /d/wakeup_sources | sort -k7 -n -r | head -20
    elif lk_have_dumpsys; then
      echo "  (debugfs unavailable, using lk_dumpsys power)"
      # PowerManagerService prints these headers at column 0 ("Wake Locks: size=3"). The
      # old patterns required two leading spaces, so this section came out empty in every
      # capture - the snapshot showed only the separator.
      lk_dumpsys power 2>/dev/null | sed -n '/^ *Wake Locks:/,/^ *Suspend Blockers:/p' | head -30
      echo "  ----"
      lk_dumpsys power 2>/dev/null | sed -n '/^ *Suspend Blockers:/,/^[A-Z]/p' | head -25
    else
      echo "  (wakeup_sources not accessible)"
    fi
    echo ""
    echo "===== GOVERNOR LOG TAIL (last 50 lines) ====="
    tail -50 "$LK_GOV_LOG" 2>/dev/null
  } > "$_target" 2>&1
}

lk_copy_runtime_artifacts() {
  [ -f "$LK_GOV_LOG" ] && cp "$LK_GOV_LOG" "$LK_OUT_DIR/governor.log"
  for f in \
    /data/adb/asb/session_history.jsonl \
    "$MODDIR/runtime/last_sessions_v9.jsonl" \
    "$MODDIR/runtime/learn.bin" /data/adb/asb/learn.bin \
    "$MODDIR/runtime/session_stats.json" /data/adb/asb/session_stats.json \
    "$MODDIR/runtime/pstats_performance.json" /data/adb/asb/pstats_performance.json \
    "$MODDIR/runtime/pstats_balanced.json" /data/adb/asb/pstats_balanced.json \
    "$MODDIR/runtime/pstats_battery.json" /data/adb/asb/pstats_battery.json \
    "/dev/.asb_profile_state/runtime_apply.log" \
    "/dev/.asb_profile_state/apply_profile.log" \
    "/dev/.asb/thermal_pl_audit" \
    "/dev/.asb/drift_rate" \
    "/dev/.asb/shell_cpu_caps" \
    "/dev/.asb/shell_cpu_caps.battery" \
    "/dev/.asb/shell_cpu_caps.balanced" \
    "/dev/.asb/smart_records.txt" \
    "/dev/.asb/gpu_path_discovery" \
    "/dev/.asb/config_stale_detected" \
    "/dev/.asb/vendor_overrides" \
    "/dev/.asb/vendor_override_audit" \
    "/dev/.asb/thermal_events" \
    "/dev/.asb/recovery.json" \
    "/dev/.asb/learner_state.json" \
    "/dev/.asb/conflicts.json" \
    "/dev/.asb/recovery_history.log" \
    "/dev/.asb/state" \
    "/data/adb/asb/config_last_txn" \
    "/data/adb/asb/governor_persist.log" \
    "/data/adb/asb/governor_persist.log.1"; do
    [ -f "$f" ] || continue
    cp "$f" "$LK_OUT_DIR/" 2>/dev/null
  done
  echo "$LK_GOV_LOG" > "$LK_OUT_DIR/_govlog_source.txt"

  if [ -f "$MODDIR/tools/asb_field_report.py" ] && command -v python3 >/dev/null 2>&1; then
    python3 "$MODDIR/tools/asb_field_report.py" \
      --input "$LK_OUT_DIR/session_history.jsonl" \
      --recovery "$LK_OUT_DIR/recovery.json" \
      --text-out "$LK_OUT_DIR/field_report.txt" \
      --quiet 2>/dev/null
  fi
}

lk_verify_caps() {
  _profile="$(cat "$MODDIR/current_profile" 2>/dev/null || echo balanced)"
  #  Smart Mode: 'smart' profile doesn't have a smart.sh file by design —
  _src_profile="$_profile"
  [ "$_src_profile" = "smart" ] && _src_profile="balanced"
  # Initialize cap variables to avoid 'set -u' issues if source fails
  CPU_CAP_BIG="${CPU_CAP_BIG:-(unset)}"
  CPU_CAP_LITTLE="${CPU_CAP_LITTLE:-(unset)}"
  . "$MODDIR/profiles/${_src_profile}.sh" 2>/dev/null || true

  _j=$(lk_status_json)
  _asb_p0_cap=$(echo "$_j" | awk -F'"perf_cap_p0":' '{print $2}' | awk -F, '{print $1}')
  _asb_p6_cap=$(echo "$_j" | awk -F'"perf_cap_p6":' '{print $2}' | awk -F, '{print $1}')
  _gov_src_p0=$(echo "$_j" | awk -F'"cap_source_p0":"' '{print $2}' | awk -F'"' '{print $1}')
  _gov_src_p6=$(echo "$_j" | awk -F'"cap_source_p6":"' '{print $2}' | awk -F'"' '{print $1}')
  _asb_p0_cap="${_asb_p0_cap:-0}"
  _asb_p6_cap="${_asb_p6_cap:-0}"
  # "asb_declared" must be what ASB itself requests. These two fields used to come from
  # perf_cap_p0/p6 - the VENDOR's msm_performance cap - so a ceiling ASB had set on its own
  # (its 40% race-to-idle guard: 1440000 LITTLE, 1747200 prime) was reported as
  # "DESYNC_vendor_clamp, clamp_depth=2188800". Two external audits read that as the vendor
  # squeezing the phone and asked for priority mode back. The governor publishes its real,
  # post-guard request as desired_cpu_max0 / desired_cpu_maxp; use those, and keep the
  # vendor cap as its own field.
  _vendor_p0_cap="$_asb_p0_cap"; _vendor_p6_cap="$_asb_p6_cap"
  _req0="$(grep -m1 '^desired_cpu_max0=' /dev/.asb/state 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
  _req6="$(grep -m1 '^desired_cpu_maxp=' /dev/.asb/state 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
  [ -n "$_req0" ] && [ "$_req0" -gt 0 ] 2>/dev/null && _asb_p0_cap="$_req0"
  [ -n "$_req6" ] && [ "$_req6" -gt 0 ] 2>/dev/null && _asb_p6_cap="$_req6"
  _gov_src_p0="${_gov_src_p0:-?}"
  _gov_src_p6="${_gov_src_p6:-?}"
  # fix182: in battery/balanced the shell writes the ceilings and records them. The
  # comparison used the profile file's legacy CPU_CAP_* (921600 on Battery), which nothing
  # writes any more, and the governor's rail, which its writer does not send there - so
  # every policy of an OP15 Battery day read DESYNC against values no one had asked for.
  _cv_writer="$(grep -m1 '^cap_writer=' "${ASB_LK_STATE_FILE:-/dev/.asb/state}" 2>/dev/null | cut -d= -f2 | tr -dc 'a-z')"
  # L12: ASB's own short lifts (wake/touch/app-switch lift, the heavy prime escape) raise the
  # ceilings above the declared Smart value for a few seconds. On the OP15 5 of 6 checks
  # landed in one and printed DESYNC_vendor_raised - the vendor blamed for ASB's own burst.
  _cv_lift="$(awk -F= '($1 == "unlock_lift" || $1 == "prime_escape") && $2 == 1 { print $1; exit }' "${ASB_LK_STATE_FILE:-/dev/.asb/state}" 2>/dev/null)"
  _cv_shf="${ASB_SHELL_CAPS_FILE:-/dev/.asb/shell_cpu_caps}"
  _cv_shprof="$(grep -m1 '^profile=' "$_cv_shf" 2>/dev/null | cut -d= -f2)"
  _cv_shscr="$(grep -m1 '^screen_on=' "$_cv_shf" 2>/dev/null | cut -d= -f2)"
  _cv_shell=0
  [ "$_cv_writer" = "shell" ] && [ -n "$_cv_shprof" ] && [ "$_cv_shprof" = "$_profile" ] && _cv_shell=1

  {
    echo "# cap_verify v3 at $(date -u '+%Y-%m-%dT%H:%M:%SZ')  profile=$_profile"
    if [ "$_cv_shell" = "1" ]; then
      echo "# cap_writer: shell (manual profile). profile_expected below is what service.sh wrote"
      echo "#   (shell_cpu_caps, screen_on=${_cv_shscr:-?}); the governor only adds a thermal clamp here,"
      echo "#   so asb_declared is not a request and is not compared."
    fi
    if [ "$_profile" = "smart" ]; then
      echo "# NOTE: profile_cpu_cap_* below is the STATIC profile baseline."
      echo "# On smart, asb_declared_* is synthesized dynamically from alpha/state"
      echo "# and is EXPECTED to differ from the static baseline. Compare observed"
      echo "# policy caps against asb_declared_*, not against profile_cpu_cap_*."
    fi
    echo "# profile_cpu_cap_big:     ${CPU_CAP_BIG:-(none)}"
    echo "# profile_cpu_cap_little:  ${CPU_CAP_LITTLE:-(none)}"
    echo "# asb_declared_p0:         ${_asb_p0_cap}"
    echo "# asb_declared_p6:         ${_asb_p6_cap}"
    echo "# governor_cap_source_p0:  ${_gov_src_p0}"
    echo "# governor_cap_source_p6:  ${_gov_src_p6}"
    # Six of eight cores on a 6+2 part are policy0 (fix148): "LITTLE" there read as the
    # weak cores, as asbdiag's own list did until fix146.
    _cv_np=0; for pd in /sys/devices/system/cpu/cpufreq/policy*; do [ -d "$pd" ] && _cv_np=$((_cv_np + 1)); done
    for pd in /sys/devices/system/cpu/cpufreq/policy*; do
      [ -d "$pd" ] || continue
      _p="${pd##*policy}"
      _smax=$(cat "$pd/scaling_max_freq" 2>/dev/null)
      _cmax=$(cat "$pd/cpuinfo_max_freq" 2>/dev/null)
      _rel=$(cat "$pd/related_cpus" 2>/dev/null | awk '{print $1}')
      if [ "${_rel:-0}" -ge 6 ] 2>/dev/null; then
        _expect="$CPU_CAP_BIG"
        _label="BIG(prime)"
        _asb_declared="$_asb_p6_cap"
        _vendor_cap="$_vendor_p6_cap"
        _gov_src="$_gov_src_p6"
      elif [ "${_rel:-0}" -ge 2 ] 2>/dev/null; then
        # Middle clusters are governed, they just have no slot of their own.
        #
        # On a 4-cluster SoC - OP12 and friends, policy0/2/5/7 - the governor maps
        # slot0=little, slot1=strongest middle, slot2=prime, and mirrors slot1's cap onto
        # every other middle. This check reported them as "unset" with no declared value,
        # which reads as "ASB is not managing six of the eight cores". It is: their
        # actual_max moves with the profile, which is how the omission was spotted.
        #
        # Compared against the BIG rail because that is what slot1 carries - the middles
        # are the interactive cluster on this layout, not a second little one.
        _expect="$CPU_CAP_BIG"
        _label="MID"
        _asb_declared="$_asb_p6_cap"
        _gov_src="$_gov_src_p6"
      else
        _expect="$CPU_CAP_LITTLE"
        _label="LITTLE"; [ "$_cv_np" -eq 2 ] && _label="MAIN"
        _asb_declared="$_asb_p0_cap"
        _vendor_cap="$_vendor_p0_cap"
        _gov_src="$_gov_src_p0"
      fi
      if [ "$_cv_shell" = "1" ]; then
        _cv_shx="$(grep -m1 "^policy${_p}=" "$_cv_shf" 2>/dev/null | cut -d= -f2 | tr -dc '0-9')"
        if [ -n "$_cv_shx" ]; then _expect="$_cv_shx"; _asb_declared=""; fi
      fi

      if [ -z "$_expect" ] || [ -z "$_smax" ]; then
        _status="unset"
        _source="-"
      elif [ -z "$_asb_declared" ] || [ "$_asb_declared" = "0" ]; then
        if [ "$_smax" = "$_expect" ]; then
          _status="ok (shell-applied)"
          _source="shell_applied"
        elif [ "$_smax" -gt "$_expect" ] 2>/dev/null; then
          _status="DESYNC_shell_overridden_up (profile=$_expect actual=$_smax over=+$((_smax - _expect)))"
          _source="shell_overridden_up"
        else
          _status="shell_overridden_down (profile=$_expect actual=$_smax under=$((_expect - _smax)) - a ceiling under the profile's own cap: vendor or kernel thermal)"
          _source="shell_overridden_down"
        fi
      elif [ "$_smax" = "$_expect" ] && [ "$_asb_declared" = "$_expect" ]; then
        _status="ok"
        _source="asb"
      else
        _diff=$((_smax - _expect))
        if [ "$_asb_declared" != "0" ] && [ "$_smax" = "$_asb_declared" ] && [ "$_asb_declared" != "$_expect" ]; then
          # The kernel holds exactly what ASB asked for - that is the healthy state, not a
          # desync (fix136). Smart and the adaptive rails compute their own ceiling, so it
          # differs from the static profile baseline by design; every capture of a working
          # phone printed DESYNC here, and the fix130 audit listed it as a defect.
          _status="ok_asb_dynamic (actual = ASB's own request; static profile baseline=$_expect, diff=$_diff)"
          _source="asb_dynamic"
        elif [ "$_smax" = "$_expect" ] && [ "$_asb_declared" != "$_expect" ]; then
          _status="DESYNC_thermal_overlay (profile=$_expect asb_declared=$_asb_declared actual=$_smax)"
          _source="thermal_overlay"
        elif [ -n "$_cv_lift" ] && [ "$_smax" -gt "$_asb_declared" ] 2>/dev/null; then
          _status="ok_asb_lift (ASB's own ${_cv_lift} in force: asb_declared=$_asb_declared actual=$_smax over=+$((_smax - _asb_declared)) for a few seconds)"
          _source="asb_lift"
        elif [ "$_smax" -gt "$_asb_declared" ] 2>/dev/null; then
          _status="DESYNC_vendor_raised (asb_declared=$_asb_declared actual=$_smax over=+$((_smax - _asb_declared)))"
          _source="vendor_raised"
        elif [ "$_smax" -lt "$_asb_declared" ] 2>/dev/null \
             && [ -n "$_cmax" ] && [ "$_smax" -lt "$_cmax" ] 2>/dev/null; then
          _status="DESYNC_vendor_clamp (asb_declared=$_asb_declared actual=$_smax clamp_depth=$((_asb_declared - _smax)))"
          _source="vendor_clamp"
        else
          _status="DESYNC_mismatch (profile=$_expect asb_declared=${_asb_declared:-?} actual=$_smax)"
          _source="mismatch"
        fi
      fi
      echo "policy${_p} (${_label}) cpus[first]=${_rel} actual_max=${_smax} vendor_perf_cap=${_vendor_cap:-?} hw_ceiling=${_cmax:-?} profile_expected=${_expect:-unset} asb_declared=${_asb_declared:-?} shell_source=${_source} gov_source=${_gov_src} -> $_status"
    done
  } >> "$LK_OUT_DIR/cap_verify.txt"
}

lk_grep_governor_log_events() {
  [ -f "$LK_OUT_DIR/governor.log" ] || return 0

  _start_off="${LK_GOV_LOG_OFFSET:-0}"
  _total_bytes=$(wc -c < "$LK_OUT_DIR/governor.log" 2>/dev/null | tr -d ' ')
  _total_bytes="${_total_bytes:-0}"

  if [ "$_start_off" -gt 0 ] && [ "$_total_bytes" -gt "$_start_off" ]; then
    tail -c "+$((_start_off + 1))" "$LK_OUT_DIR/governor.log" > "$LK_OUT_DIR/governor.log.session"
    _slice_mode="byte-offset"
  else
    cp "$LK_OUT_DIR/governor.log" "$LK_OUT_DIR/governor.log.session"
    _slice_mode="full-log-fallback"
  fi
  echo "slice_mode=$_slice_mode start_offset=$_start_off total_bytes=$_total_bytes session_bytes=$((_total_bytes - _start_off))" \
    > "$LK_OUT_DIR/_slice_info.txt"

  grep -E "enter_sustained|exit_sustained|time_based_escape"      "$LK_OUT_DIR/governor.log.session" > "$LK_OUT_DIR/events_sustained.txt"     2>/dev/null
  grep -E "thermal_cpu_switch|thermal_cpu_choice|thermal_summary|runtime rebind" "$LK_OUT_DIR/governor.log.session" > "$LK_OUT_DIR/events_thermal_source.txt" 2>/dev/null
  grep -E "self_tune|mid_tune|auto_degrade"     "$LK_OUT_DIR/governor.log.session" > "$LK_OUT_DIR/events_tuning.txt"        2>/dev/null
  grep -E "pstats: battery trust=|bat_trust"    "$LK_OUT_DIR/governor.log.session" > "$LK_OUT_DIR/events_battery_trust.txt" 2>/dev/null
  grep -E "screen_aware_caps|apply_cpufreq_caps|reconcile" "$LK_OUT_DIR/governor.log.session" > "$LK_OUT_DIR/events_cap_apply.txt" 2>/dev/null
  grep -E "intent=|session_end|session_start"   "$LK_OUT_DIR/governor.log.session" > "$LK_OUT_DIR/events_session.txt"       2>/dev/null
  grep -E "headroom_valid=0|stuck_100|headroom_invalid" "$LK_OUT_DIR/governor.log.session" > "$LK_OUT_DIR/events_headroom.txt" 2>/dev/null
}

lk_emit_state_transitions() {
  _src="$LK_OUT_DIR/status_watch.txt"
  _dst="$LK_OUT_DIR/state_transitions.txt"
  [ -f "$_src" ] || return 0
  awk '
    /^===== / { ts=$0; next }
    /^\{/ {
      line=$0
      st=tp=rs=ct=hv=fb=conf=rej=raw=""
      match(line, /"state":"[^"]*"/); st=substr(line, RSTART+9, RLENGTH-10)
      match(line, /"temp":[0-9-]+/); tp=substr(line, RSTART+7, RLENGTH-7)
      match(line, /"last_sustained_reason":"[^"]*"/); rs=substr(line, RSTART+24, RLENGTH-25)
      match(line, /"thermal_cpu_type":"[^"]*"/); ct=substr(line, RSTART+20, RLENGTH-21)
      match(line, /"headroom_valid":[0-9]+/); hv=substr(line, RSTART+17, RLENGTH-17)
      match(line, /"thermal_cpu_fallback_type":"[^"]*"/); fb=substr(line, RSTART+29, RLENGTH-30)
      match(line, /"thermal_src_conf":[0-9]+/); conf=substr(line, RSTART, RLENGTH); sub(/^.*:/, "", conf)
      match(line, /"thermal_rejected_type":"[^"]*"/); rej=substr(line, RSTART, RLENGTH); sub(/^"thermal_rejected_type":"/, "", rej); sub(/"$/, "", rej)
      match(line, /"thermal_rejected_raw":[0-9-]+/); raw=substr(line, RSTART, RLENGTH); sub(/^.*:/, "", raw)
      if (st != prev_st || ct != prev_ct || conf != prev_conf || rej != prev_rej || raw != prev_raw) {
        printf "%s  %s->%s  temp=%s  reason=%s  cpu_src=%s  conf=%s  rejected=%s(raw=%s)  fb=%s  hr_valid=%s\n",
               ts, (prev_st==""?"START":prev_st), st, tp, rs, ct, (conf==""?"-":conf),
               (rej==""?"-":rej), (raw==""?"-":raw), (fb==""?"-":fb), (hv==""?"-":hv)
        prev_st = st; prev_ct = ct; prev_conf = conf; prev_rej = rej; prev_raw = raw
      }
    }
  ' "$_src" > "$_dst"
}

lk_emit_cap_source_summary() {
  # Two awk faults, both silent: a bare "tot>0?a:b" inside a printf argument list parses
  # ">" as OUTPUT REDIRECTION, so every per-source line went to a stray file literally
  # named "0" (in the collector's cwd, or nowhere at all on a read-only one - which is
  # the 0-byte summary seen on device), and the substr offsets dropped the first letter
  # of every source ("endor_clamp"). Parenthesised, and the offsets corrected.
  _src="$LK_OUT_DIR/status_watch.txt"
  [ -f "$_src" ] || return 0
  _cs_l0=LITTLE; _cs_np=0
  for _cs_pd in /sys/devices/system/cpu/cpufreq/policy*; do [ -d "$_cs_pd" ] && _cs_np=$((_cs_np + 1)); done
  [ "$_cs_np" -eq 2 ] && _cs_l0=MAIN
  awk -v L0="$_cs_l0" '
    /"cap_source_p0":"[^"]*"/ {
      match($0, /"cap_source_p0":"[^"]*"/)
      s=substr($0, RSTART+17, RLENGTH-18)
      p0[s]++
      tot0++
    }
    /"cap_source_p6":"[^"]*"/ {
      match($0, /"cap_source_p6":"[^"]*"/)
      s=substr($0, RSTART+17, RLENGTH-18)
      p6[s]++
      tot6++
    }
    END {
      print "===== cap_source summary (tick counts from status_watch) ====="
      printf "policy0 (%s)  total_ticks=%d\n", L0, tot0
      for (k in p0) printf "  %-16s %6d  (%5.1f%%)\n", k, p0[k], (tot0>0 ? 100*p0[k]/tot0 : 0)
      printf "prime (BIG)       total_ticks=%d\n", tot6
      for (k in p6) printf "  %-16s %6d  (%5.1f%%)\n", k, p6[k], (tot6>0 ? 100*p6[k]/tot6 : 0)
    }
  ' "$_src" > "$LK_OUT_DIR/cap_source_summary.txt"
}

lk_emit_drift_summary() {
  # V66 test35: the runtime log lives in /dev/.asb_profile_state (the old /dev/.asb path was
  # never written, so captures had no drift summary). Lines the tmpfs cap removed during the
  # capture are in runtime_apply.log.cut.log in this folder: both are counted.
  local _src="$LK_OUT_DIR/runtime_apply.drift_input"
  cat "$LK_OUT_DIR/runtime_apply.log.cut.log" "$LK_OUT_DIR/runtime_apply.log" > "$_src" 2>/dev/null
  [ -s "$_src" ] || { rm -f "$_src"; return 0; }
  {
    echo "# drift_summary v1"
    # grep -c prints its own 0 and fails with it: an "|| echo 0" would put a second line here.
    echo "# events_total=$(grep -c 'cap-drift-up' "$_src" 2>/dev/null || true)"
    echo "# perf_hal_drift=$(grep -c 'PERF-HAL DRIFT' "$_src" 2>/dev/null || true)"
    echo "# severe_abs=$(grep -c 'drift(abs): severe' "$_src" 2>/dev/null || true)"
    echo "# severe_cap=$(grep -c 'drift(cap): severe' "$_src" 2>/dev/null || true)"
    echo ""
    echo "# Top minutes by drift density (max 10):"
    grep "cap-drift-up" "$_src" 2>/dev/null \
      | awk -F'T' '{print $2}' | awk -F':' '{print $1":"$2}' \
      | sort | uniq -c | sort -rn | head -10
  } > "$LK_OUT_DIR/drift_summary.txt"
  rm -f "$_src"
}

lk_finalize() {
  echo "" >&2
  echo "[$(date '+%H:%M:%S')] lk_finalize: closing capture, collecting artifacts..." >&2
  lk_snapshot_state "after"
  lk_verify_caps
  lk_copy_runtime_artifacts
  lk_grep_governor_log_events
  lk_emit_state_transitions
  lk_emit_cap_source_summary
  lk_emit_drift_summary
  {
    echo "===== FILE LIST ====="
    ls -la "$LK_OUT_DIR"
    echo ""
    echo "===== DISCOVERED ZONES ====="
    cat "$LK_OUT_DIR/thermal_zones_aliases.sh" 2>/dev/null
    echo ""
    echo "===== RUN INFO ====="
    echo "scenario: $LK_SCENARIO"
    echo "start:    $LK_START_ISO"
    echo "end:      $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "duration: $(( $(date +%s) - LK_START_EPOCH ))s (limit: ${LK_MAX_SEC}s)"
    echo "poll_interval_s: $LK_POLL_S"
    echo "snapshot_interval_s: $LK_SNAPSHOT_S"
    echo "ticks_captured: $LK_TICK_COUNT"
  } > "$LK_OUT_DIR/_index.txt"

  _zip_parent="${LK_ZIP_PARENT:-/sdcard}"
  mkdir -p "$_zip_parent" 2>/dev/null
  _zip_path="$_zip_parent/asb_${LK_SCENARIO}_$(date +%Y%m%d_%H%M).zip"
  if lk_have zip; then
    ( cd "$LK_OUT_DIR" && zip -rq "$_zip_path" . )
    echo "[$(date '+%H:%M:%S')] wrote: $_zip_path" >&2
  else
    echo "[$(date '+%H:%M:%S')] 'zip' not found — artifacts left in $LK_OUT_DIR" >&2
  fi
  echo "[$(date '+%H:%M:%S')] done. You can upload $_zip_path for analysis." >&2
}

lk_status_watch_header() {
  echo ""
  echo "===== $(date) ====="
}

lk_perf_trace_header() {
  # 42 columns and, until now, no header at all.
  #
  # Every other trace in this kit writes its schema on line one; this one wrote an empty
  # heredoc, so the file was a wall of pipe-separated numbers that nobody - including the
  # tooling that reads the other traces - could interpret. Any analysis of it silently
  # guessed at column positions, which is worse than not having the file.
  #
  # The names below are the emitter's own variables at the bottom of this function set,
  # in the order it prints them.
  # V67-test15: echo, not a here-document (that needs a temp file the shell may fail to get).
  echo 'epoch|datetime|soc_die|prime_c|perf_c|cpu_little_c|sf_c|sf_rate|sb_c|st6_c|board_c|btz_c|p0_cur|p0_max|p6_cur|p6_max|gpu_busy|gpu_clk|gpu_max|gpu_min_hz_or_lvl|gpu_gov|bat_mA|bat_uV|load1|load5|load15|temp|therm_valid|therm_avail|therm_reason|cap_temp|cap_zone|skin_zone|surface_zone|skin_c|surface_c|skin_max|surface_max|board_temp|headroom_valid|headroom_invalid_reason|thermal_cpu_fallback_type' > "$LK_OUT_DIR/perf_trace.txt"
}

lk_battery_trace_header() {
  # The header used to be an empty heredoc, so battery_trace.txt shipped with no column
  # names at all - every reader had to count pipes against the printf in
  # lk_capture_battery_trace_row to work out which field was which. Keep this in sync
  # with that printf if a column is ever added.
  echo 'epoch|datetime|fsm_state|profile|screen|bat_pct|bat_mA|bat_uV|bat_dC|cpu_max_c|skin_c|surface_c|board_c|env_iq|bat_deep_idle_s|bat_light_idle_s|reserved|bat_wake|headroom_pct|headroom_valid|headroom_reason|cpu_zone|fb_zone|wifi_rx|wifi_tx|rmnet_rx|rmnet_tx|load1|dw|mem_free|swap_free|zram_used|wakelocks|gpu_busy' > "$LK_OUT_DIR/battery_trace.txt"
}

# Display: brightness and refresh rate, the two biggest screen-on costs and the two this
# kit never recorded. ASB ships an LTPO patch whose whole point is dropping the refresh
# rate when nothing moves, and no capture could say whether it did - a video phase at a
# locked 120 Hz and one at 60 Hz looked identical in every trace. Brightness is a sysfs
# read; the refresh rate needs one `dumpsys display` per poll, only with the screen on.
lk_display_trace_header() {
  # wake / disp_state (fix115): PowerManager wakefulness and Android's display state
  # (debug.tracing.screen_state: 1 off, 2 on, 3/4 doze) - a lit backlight with "Dozing" and
  # 3/4 is the always-on display, which the governor must count as screen-off.
  # screen is 1 only when Android is awake and the display is not reported off or dozing: with
  # the proximity sensor covered (a call or a voice message held to the ear) wake stays "Awake"
  # while disp_state is 1, and that row reads screen=0.
  echo "epoch|datetime|phase|screen|bl_raw|bl_max|bl_pct|refresh_hz|bat_mA|wake|disp_state" > "$LK_OUT_DIR/display_trace.txt"
}
# Once per capture: everything that decides the refresh rate, so a phase stuck at 90 Hz
# during video can be traced to a setting, an app vote or the OEM table instead of guessed.
lk_display_config_capture() {
  {
    echo "# display refresh configuration $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "## settings mentioning refresh / frame rate"
    for _ns in system secure global; do
      settings list "$_ns" 2>/dev/null | grep -iE 'refresh|frame_rate|fps|ltpo|vrr' | sed "s/^/$_ns: /"
    done
    echo "## status bar redraw settings"
    _lk_wp="$(dumpsys wallpaper 2>/dev/null | grep -m1 -oE 'mWallpaperComponent=[^ ]+' | sed 's/^mWallpaperComponent=//')"
    case "$_lk_wp" in
      ''|null) : ;;
      *ImageWallpaper*) echo "wallpaper: static image ($_lk_wp)" ;;
      *) echo "wallpaper: $_lk_wp - a wallpaper service; a live one redraws whenever it is visible" ;;
    esac
    for _ns in system secure global; do
      settings list "$_ns" 2>/dev/null \
        | awk -F= 'tolower($1) ~ /network_speed|net_speed|netspeed|speed_indicator|clock_seconds|show_seconds|status_bar_clock|battery_percent|battery_percentage|statusbar_battery|^icon_blacklist$/ {
            v = substr($0, length($1) + 2); if (length(v) > 100) v = substr(v, 1, 97) "..."
            print $1 "=" v }' \
        | head -8 | sed "s/^/$_ns: /"
    done
    echo "## modules loaded into SystemUI (LSPosed scope)"
    _lk_lsdb="${ASB_LSPD_DB:-/data/adb/lspd/config/modules_config.db}"
    _lk_gb="${ASB_GOV_BIN:-${LK_MODDIR:-$MODDIR}/bin/asb}"
    if [ -r "$_lk_lsdb" ] && [ -x "$_lk_gb" ]; then
      "$_lk_gb" --lspd modules "$_lk_lsdb" 2>/dev/null \
        | awk -F'|' '$1 == "module" && $3 == 1 && NF == 4 { on[$2] = 1 }
            $1 == "scope" && NF == 4 && $3 == "com.android.systemui" && $2 ~ /^[A-Za-z0-9_.]+$/ { sc[$2] = 1 }
            END { for (m in sc) if (m in on) print "sysui_hook: " m }' | sort | head -8
    fi
    echo "## dumpsys display (modes and rates)"
    dumpsys display 2>/dev/null | grep -iE 'refresh|frameRate|fps=|supportedModes|mActiveMode|modeId' | head -60
    echo "## LTPO table in front of the display stack"
    for _vc in /my_product/etc/oplus_vrr_config.json /odm/etc/oplus_vrr_config.json \
               /vendor/etc/oplus_vrr_config.json /system_ext/etc/oplus_vrr_config.json \
               /product/etc/oplus_vrr_config.json; do
      [ -f "$_vc" ] || continue
      echo "live: $_vc ($(wc -c < "$_vc" 2>/dev/null) bytes)"
      cp -f "$_vc" "$LK_OUT_DIR/oplus_vrr_config.live.json" 2>/dev/null
      break
    done
  } > "$LK_OUT_DIR/display_config.txt" 2>/dev/null
}

# Hourly, from the snapshot: who is voting for which rate right now.
lk_display_votes() {
  echo "===== DISPLAY RATE VOTES ====="
  dumpsys SurfaceFlinger 2>/dev/null | grep -iE 'frameRate|frame rate|refresh rate|vote' | head -40
  echo ""
}

lk_capture_display_trace_row() {
  _dph="$1"
  _dscr=0
  # The recorder reads `dumpsys power` once per tick (LK_TICK_POWER_OK=1, asb_log_full_day.sh);
  # this row used to read it a second time a few seconds later.
  if [ "${LK_TICK_POWER_OK:-0}" = 1 ]; then
    _dwk="${LK_TICK_WAKEFULNESS:-}"; _dwk="${_dwk%%[!A-Za-z]*}"
  else
    _dwk="$(dumpsys power 2>/dev/null | grep -m1 -oE 'mWakefulness=[A-Za-z]+' | cut -d= -f2)"
  fi
  [ -n "$_dwk" ] || _dwk="$(lk_wake_from_prop)"
  _dst="$(getprop debug.tracing.screen_state 2>/dev/null)"
  case "$_dwk" in
    Awake) _dscr=1
      # Awake with the display off: the proximity sensor is covered (a call or a voice message
      # held to the ear). The governor follows the display and drops to its screen-off state;
      # scoring these polls as screen-on filed frames nobody saw under that state's smoothness.
      # Only the display states Android names off or dozing count; an empty or unknown value
      # keeps the wakefulness rule.
      case "$_dst" in 1|3|4) _dscr=0 ;; esac ;;
  esac
  _blr=""; _blm=""
  for _bld in /sys/class/backlight/*; do
    [ -r "$_bld/brightness" ] || continue
    lk_rd "$_bld/brightness"; _blr="$LK_RV"; lk_rd "$_bld/max_brightness"; _blm="$LK_RV"
    break
  done
  _blp=""
  case "$_blr:$_blm" in *[!0-9:]*|:*|*:) : ;; *) [ "$_blm" -gt 0 ] 2>/dev/null && _blp=$(( _blr * 100 / _blm )) ;; esac
  _hz=""
  if [ "$_dscr" = 1 ]; then
    # renderFrameRate where Android prints one, else the first fps=; one pass over the dump.
    _hz="$(dumpsys display 2>/dev/null | awk '
      r == "" && match($0, /renderFrameRate[ =]+[0-9.]+/) { r = substr($0, RSTART, RLENGTH); sub(/^renderFrameRate[ =]+/, "", r) }
      f == "" && match($0, /fps=[0-9.]+/) { f = substr($0, RSTART + 4, RLENGTH - 4) }
      END { print (r != "" ? r : f) }')"
    case "$_hz" in *.*) _hz="${_hz%%.*}" ;; esac
  fi
  lk_rd /sys/class/power_supply/battery/current_now; _dma="$LK_RV"
  case "$_dma" in ''|*[!0-9-]*) _dma='' ;; *) { [ "$_dma" -ge 100000 ] || [ "$_dma" -le -100000 ]; } 2>/dev/null && _dma=$(( _dma / 1000 )) ;; esac
  lk_row_time
  echo "$LK_TS_E|$LK_TS_D|${_dph}|${_dscr}|${_blr}|${_blm}|${_blp}|${_hz}|${_dma}|${_dwk}|${_dst}" >> "$LK_OUT_DIR/display_trace.txt"
}

# ---- UI smoothness (fix121) -------------------------------------------------------------
#
# Users report lags, and until now no capture could measure one. Every trace here records
# what ASB did - state, ceilings, clocks - and none records what the user saw. A ceiling
# that is "pinned" half the time (OP15 24817: the main cores at the ASB cap in 52% of
# screen-on samples) may be stretching frames or may be exactly right; without the frames
# that cannot be told apart, and either answer changes what the next build should do.
#
# Android already counts it. Every HWUI app keeps its frame statistics in a buffer shared
# with GraphicsStatsService, and `dumpsys graphicsstats` prints them per package: frames
# rendered, janky frames (missed the deadline), slow UI thread, high input latency. The
# counters only grow, so the difference between two screen-on polls is what every app on
# screen rendered in between - no package detection, no per-app reset, nothing enabled.
#
# Each interval is tagged with the ASB state at both ends ("mixed" when it changed) and with
# whether the main and prime clusters sat at ASB's ceiling at the end, so the report can put
# janky% next to "the ceiling was holding the clock". Games drawing on their own GL/Vulkan
# surface are not HWUI frames and are not counted here.
lk_jank_trace_header() {
  {
    echo "# UI smoothness - one row per screen-on poll interval; HWUI frames of every app (dumpsys graphicsstats deltas)"
    echo "# epoch|iso_time|phase|fsm_state|interval_s|main_at_cap|prime_at_cap|touches|frames|janky|deadline_missed|slow_ui|high_input|main_cap_pct|prime_cap_pct|fg_pkg|jank_pkgs|wake"
    echo "# wake (column 18): the row spans a screen-off stretch - last screen-on poll before it to the first after it (fix150)"
  } > "$LK_OUT_DIR/jank_trace.tsv"
  {
    echo "# Why frames were late (fix288) - per interval, the app with the most janky frames and SystemUI; graphicsstats per-package deltas"
    echo "# epoch|fsm_state|pkg|frames|janky|slow_ui|slow_draw|slow_bitmap|deadline_missed|frame_p50|frame_p90|frame_p99|gpu_p50|gpu_p90|gpu_p99|gpu_frames|gpu_ge8|gpu_ge16|gpu_cap_lvl|gpu_cap_mhz"
    echo "# times in ms; gpu_ge8/gpu_ge16 = frames whose GPU work alone took 8/16 ms or more (longer than a 120/60 Hz frame); '-' = no histogram"
  } > "$LK_OUT_DIR/jank_detail.tsv"
  lk_cluster_layout_write
  lk_energy_model_write
}

# energy_model.txt (fix179): the kernel's own power cost of every CPU frequency step, once per
# capture, where the kernel exposes it (debugfs energy_model; read-only, nothing is mounted).
#
# The governor never publishes a ceiling under 40% of a cluster's maximum (the race-to-idle
# floor), and with the screen off that floor - not Smart's own wish - sets the clock: a
# CPH2769 night asked for ~0.95 GHz on the main cores and ran up to 1.4 GHz, at that ceiling in
# 19% of screen-off samples. Whether 1.4 GHz costs more per unit of work than 0.95 GHz is a
# fact about the silicon, and this table is where it is written down. One row per step:
# perf domain, kHz, power (mW, the kernel's scale), cost.
lk_energy_model_write() {
  _emr="${ASB_LK_EM_ROOT:-/sys/kernel/debug/energy_model}"
  {
    echo "# CPU energy model (kernel debugfs) - domain|khz|power|cost; 'unavailable' when not exposed"
    if [ -d "$_emr" ]; then
      for _emd in "$_emr"/cpu*; do
        [ -d "$_emd" ] || continue
        for _emp in "$_emd"/ps:*; do
          [ -d "$_emp" ] || continue
          printf '%s|%s|%s|%s\n' "${_emd##*/}" "$(cat "$_emp/frequency" 2>/dev/null)" \
            "$(cat "$_emp/power" 2>/dev/null)" "$(cat "$_emp/cost" 2>/dev/null)"
        done
      done | sort -t'|' -k1,1 -k2,2n
    else
      echo "unavailable"
    fi
  } > "$LK_OUT_DIR/energy_model.txt" 2>/dev/null || true
}

# The governor's own cluster roles (fix146), from slot_policy_ids in its state file:
# "0,6,-1" on a 6+2 part (main = policy0, prime = policy6), "0,2,7" on a 1+3+2+1 part
# (little = policy0, main = the middle slot, policy2, whose ceiling the writer also puts
# on policy5; prime = policy7). Prints "main prime little", little "-" on two clusters;
# nothing when the state holds no map (governor off, or older than the map).
#
# The jank trace took the lowest and the highest policy number for main and prime. Right
# on a 6+2 part; on the CPH2691 (SM8650) "main" was the pair of A520 efficiency cores,
# which run no UI, so every "main cores at the ASB ceiling" line of its captures described
# the wrong cores - the same mistake fix109 took out of the light-idle escalation.
lk_cluster_roles() {
  lk_state_fields slot_policy_ids; _crs="$LKV_slot_policy_ids"
  case "$_crs" in *[!0-9,-]*) _crs="$(printf '%s\n' "$_crs" | tr -dc '0-9,-')" ;; esac
  case "$_crs" in *,*,*) : ;; *) return 0 ;; esac
  _cr0="${_crs%%,*}"; _crr="${_crs#*,}"; _cr1="${_crr%%,*}"; _cr2="${_crr#*,}"
  case "$_cr0" in ''|*[!0-9]*) return 0 ;; esac
  case "$_cr1" in ''|*[!0-9]*) return 0 ;; esac
  case "$_cr2" in ''|-*|*[!0-9]*) echo "$_cr0 $_cr1 -" ;; *) echo "$_cr1 $_cr2 $_cr0" ;; esac
}

# cluster_layout.txt (fix146): which policies the report's "main" and "prime" are, read
# once at capture start, so a report rebuilt on another machine still names them.
lk_cluster_layout_write() {
  _clr="$(lk_cluster_roles)"
  [ -n "$_clr" ] || return 0
  set -- $_clr
  _clp=""
  for _clq in "${ASB_LK_CPUFREQ_ROOT:-/sys/devices/system/cpu/cpufreq}"/policy*; do
    [ -d "$_clq" ] || continue
    _clp="$_clp${_clp:+ }${_clq##*policy}"
  done
  {
    echo "# cpufreq clusters as the governor uses them (slot_policy_ids=$(lk_state_kv slot_policy_ids | tr -dc '0-9,-'))"
    echo "policies=$_clp"
    echo "main=policy$1"
    echo "prime=policy$2"
    [ "$3" != "-" ] && echo "little=policy$3"
  } > "$LK_OUT_DIR/cluster_layout.txt" 2>/dev/null || true
}

# Totals over every package block: "frames janky deadline slow_ui high_input", or nothing.
# $1 (fix143), when given: a file that receives "package frames janky" per package, every
# block of that package summed - the same counters the totals add up, so a package's step
# between two polls is what it drew in between.
lk_gfx_totals() {
  if [ -n "${ASB_LK_GFXSTATS_DUMP:-}" ]; then cat "$ASB_LK_GFXSTATS_DUMP" 2>/dev/null
  else lk_dumpsys graphicsstats 2>/dev/null; fi | awk -v P="${1:-}" -v X="${2:-}" -v PX="${3:-}" '
    BEGIN {
      havepx = 0
      if (X != "" && PX != "") while ((getline ln < PX) > 0) { if (split(ln, a, "|") >= 2) { pfr[a[1]] = a[2]; havepx = 1 } }
    }
    function hist(arr, keys, from,   i, kv) {
      for (i = from; i <= NF; i++) {
        if (split($i, kv, "ms=") != 2 || kv[1] !~ /^[0-9]+$/ || kv[2] !~ /^[0-9]+$/ || kv[2] + 0 == 0) continue
        if (!((pkg, kv[1] + 0) in arr)) keys[pkg] = keys[pkg] (keys[pkg] == "" ? "" : ",") (kv[1] + 0)
        arr[pkg, kv[1] + 0] += kv[2]
      }
    }
    function out(arr, keys, p,   n, a, i, r) {
      r = ""; n = split(keys[p], a, ",")
      for (i = 1; i <= n; i++) r = r (r == "" ? "" : ",") a[i] ":" arr[p, a[i]]
      return r
    }
    { sub(/^[ \t]+/, "") }
    /^Package:/                        { pkg = $2 }
    /^Total frames rendered:/          { f += $4; seen = 1; if (pkg != "") { pf[pkg] += $4; pj[pkg] += 0 } }
    /^Janky frames:/                   { j += $3; if (pkg != "") pj[pkg] += $3 }
    /^Number Frame deadline missed:/   { d += $5; if (pkg != "" && $NF ~ /^[0-9]+$/) pd[pkg] += $NF }
    /^Number Slow UI thread:/          { u += $5; if (pkg != "" && $NF ~ /^[0-9]+$/) pu[pkg] += $NF }
    /^Number High input latency:/      { i += $5 }
    /^Number Slow bitmap uploads:/     { if (pkg != "" && $NF ~ /^[0-9]+$/) pb[pkg] += $NF }
    /^Number Slow issue draw commands:/ { if (pkg != "" && $NF ~ /^[0-9]+$/) pw[pkg] += $NF }
    X != "" && pkg != "" && /^HISTOGRAM:/     { hist(fh, fk, 2) }
    X != "" && pkg != "" && /^GPU HISTOGRAM:/ { hist(gh, gk, 3) }
    END {
      if (seen) printf "%.0f %.0f %.0f %.0f %.0f\n", f, j, d, u, i
      if (P != "") { printf "" > P; for (p in pf) printf "%s %.0f %.0f\n", p, pf[p], pj[p] > P }
      if (X != "") {
        printf "" > X
        for (p in pf) {
          keep = !havepx || !(p in pfr) || pfr[p] != sprintf("%.0f", pf[p])
          printf "%s|%.0f|%.0f|%.0f|%.0f|%.0f|%.0f|%s|%s\n", p, pf[p], pj[p], pu[p], pb[p], pw[p], pd[p], \
            keep ? out(fh, fk, p) : "?", keep ? out(gh, gk, p) : "?" > X
        }
      }
    }'
}

# The GPU ceiling in force, "<level> <MHz>". It has two holders: max_pwrlevel (an index into the
# frequency table) and devfreq/max_freq (Hz). ASB writes only one of them, whichever the phone
# takes, and the other stays at the top - reading the level alone said "level 0, no ceiling" on
# every devfreq phone while the GPU was held far lower. The lower of the two is printed; the level
# is "-" when it is the devfreq one, as the table step at or below its Hz, which is where the
# clock really stops. The vendor's thermal code writes both nodes too: this is the ceiling, not
# who set it.
lk_gpu_cap_now() {
  _gk="${ASB_LK_KGSL:-/sys/class/kgsl/kgsl-3d0}"
  _gl=""; { read -r _gl < "$_gk/max_pwrlevel"; } 2>/dev/null
  _gq=""; { read -r _gq < "$_gk/devfreq/max_freq"; } 2>/dev/null
  case "$_gl" in *[!0-9]*) _gl="" ;; esac
  case "$_gq" in *[!0-9]*) _gq="" ;; esac
  _gkf="$_gk/gpu_available_frequencies"; [ -r "$_gkf" ] || _gkf=/dev/null
  awk -v l="$_gl" -v q="$_gq" '
    { for (i = 1; i <= NF && ++n; i++) f[n] = $i + 0 }
    END {
      if (l != "" && (l + 1) in f) m = f[l + 1]
      if (q + 0 > 0) {
        for (i = 1; i <= n; i++) { if (f[i] <= q + 0 && f[i] > s) s = f[i]; if (!lo || f[i] < lo) lo = f[i] }
        q = s ? s : lo ? lo : q + 0
        if (l == "" || (m ? q < m : l + 0 == 0)) { printf "- %d\n", q / 1000000; exit }
      }
      printf "%s %s\n", (l == "" ? "-" : l), (m ? sprintf("%d", m / 1000000) : "-")
    }' "$_gkf"
}

lk_gfx_detail() {
  [ -s "$1" ] && [ -s "$2" ] || return 0
  awk -F'|' -v E="$3" -v S="$4" -v G="${5:-- -}" '
    function hmap(str, arr,   n, a, i, kv) {
      n = split(str, a, ",")
      for (i = 1; i <= n; i++) if (split(a[i], kv, ":") == 2) arr[kv[1] + 0] = kv[2] + 0
    }
    function pct(arr, keys, n, tot, p,   i, c) {
      c = 0
      for (i = 1; i <= n; i++) { c += arr[keys[i]]; if (c * 100 >= tot * p) return keys[i] }
      return keys[n]
    }
    function hdelta(cs, os, dk, dv,   cm, om, k, n, i, j, t, tot) {
      dk[0] = 0
      if (cs == "?" || os == "?") return -1
      split("", cm); split("", om); hmap(cs, cm); hmap(os, om)
      n = 0; tot = 0
      for (k in om) if (!(k in cm) || cm[k] < om[k]) return -1
      for (k in cm) {
        t = cm[k] - om[k] + 0
        if (t < 0) return -1
        if (t > 0) { n++; dk[n] = k + 0; dv[k + 0] = t; tot += t }
      }
      for (i = 2; i <= n; i++) { t = dk[i]; j = i - 1; while (j >= 1 && dk[j] > t) { dk[j + 1] = dk[j]; j-- } dk[j + 1] = t }
      dk[0] = n
      return tot
    }
    function emit(p,   c, o, i, d, fk, fv, gk, gv, ft, gt, f50, f90, f99, g50, g90, g99, g8, g16, n, gl) {
      split(nw[p], c, "|")
      if (p in pv) split(pv[p], o, "|"); else split("", o)
      for (i = 2; i <= 7; i++) { d[i] = c[i] - (o[i] + 0); if (d[i] < 0) return }
      if (d[2] <= 0) return
      split("", fk); split("", fv); split("", gk); split("", gv)
      ft = hdelta(c[8], o[8], fk, fv); gt = hdelta(c[9], o[9], gk, gv)
      f50 = f90 = f99 = g50 = g90 = g99 = "-"; g8 = g16 = "-"; n = 0
      if (ft > 0) { f50 = pct(fv, fk, fk[0], ft, 50); f90 = pct(fv, fk, fk[0], ft, 90); f99 = pct(fv, fk, fk[0], ft, 99) }
      if (gt > 0) {
        g50 = pct(gv, gk, gk[0], gt, 50); g90 = pct(gv, gk, gk[0], gt, 90); g99 = pct(gv, gk, gk[0], gt, 99)
        g8 = 0; g16 = 0; n = gt
        for (i = 1; i <= gk[0]; i++) { if (gk[i] >= 8) g8 += gv[gk[i]]; if (gk[i] >= 16) g16 += gv[gk[i]] }
      }
      split(G, gl, " ")
      printf "%s|%s|%s|%d|%d|%d|%d|%d|%d|%s|%s|%s|%s|%s|%s|%d|%s|%s|%s|%s\n", E, S, p, d[2], d[3], d[4], d[6], d[5], d[7], \
        f50, f90, f99, g50, g90, g99, n, g8, g16, (gl[1] == "" ? "-" : gl[1]), (gl[2] == "" ? "-" : gl[2])
    }
    NR == FNR { if ($1 != "") pv[$1] = $0; next }
    $1 != "" { nw[$1] = $0 }
    END {
      top = ""; tj = 0
      for (p in nw) {
        if (p == "com.android.systemui") continue
        split(nw[p], c, "|")
        if (p in pv) split(pv[p], o, "|"); else split("", o)
        dj = c[3] - (o[3] + 0)
        if (c[2] - (o[2] + 0) >= 0 && dj > tj) { top = p; tj = dj }
      }
      if (top != "") emit(top)
      if ("com.android.systemui" in nw) emit("com.android.systemui")
    }' "$1" "$2" 2>/dev/null
}

# Which apps drew the janky frames of one interval (fix143): "pkg:janky:frames" for the four
# packages with the most janky frames between the two per-package files, comma-separated, or
# "-". A package missing from the earlier file had drawn nothing yet today; one that went
# backwards is a pruned day and is left out, like the totals.
#
# Capture 26147 had 1.5 janky frames a second in every ASB state and at every frame rate -
# 59% of frames janky in the quiet intervals (under 5 fps), 2% in the busy ones - and the
# totals could not say which app drew them.
lk_gfx_pkg_delta() {
  [ -s "$1" ] && [ -s "$2" ] || { echo -; return 0; }
  awk 'NR == FNR { f[$1] = $2; j[$1] = $3; next }
    { df = $2 - f[$1]; dj = $3 - j[$1]; if (df < 0 || dj <= 0) next
      # Largest first, equal counts by name and frames backwards, four kept.
      s = $1 " " df
      for (k = n; k > 0 && (J[k] < dj || (J[k] == dj && S[k] < s)); k--) { J[k + 1] = J[k]; S[k + 1] = S[k] }
      J[k + 1] = dj; S[k + 1] = s; if (++n > 4) n = 4 }
    END {
      for (k = 1; k <= n; k++) { split(S[k], x, " "); printf "%s%s:%d:%d", (k > 1 ? "," : ""), x[1], J[k], x[2] }
      if (!n) printf "-"; printf "\n" }' "$1" "$2" 2>/dev/null
}

# Share of the interval the cluster's clock sat at its ceiling, in percent (fix125), from the
# kernel's cpufreq time_in_state (cumulative time per frequency). $1 = policy dir, $2 = file
# holding the previous reading. "-" on the first interval or where the kernel keeps no stats.
# The end-of-interval at_cap flag above is one instant; this is the whole 47 s.
# Two clusters ($3, $4 the second pair) in one pass, answers separated by a blank.
lk_cap_share() {
  _cs_o=""
  _cs_a=""; _cs_b=""; _cs_ca=""; _cs_cb=""
  if [ -r "$1/stats/time_in_state" ]; then _cs_a="$1/stats/time_in_state"; { read -r _cs_ca < "$1/scaling_max_freq"; } 2>/dev/null; else lk_rm "$2"; fi
  if [ -n "${3:-}" ]; then
    if [ -r "$3/stats/time_in_state" ]; then _cs_b="$3/stats/time_in_state"; { read -r _cs_cb < "$3/scaling_max_freq"; } 2>/dev/null; else lk_rm "$4"; fi
  fi
  case "$_cs_ca" in *[!0-9]*) _cs_ca="" ;; esac
  case "$_cs_cb" in *[!0-9]*) _cs_cb="" ;; esac
  [ -z "$_cs_a$_cs_b" ] || _cs_o="$(awk -v a="$_cs_a" -v pa="$2" -v ca="$_cs_ca" -v b="$_cs_b" -v pb="${4:-}" -v cb="$_cs_cb" '
    function share(tis, prev, cap,   ln, x, p, had, d, t, c, n) {
      if (tis == "") return "-"
      while ((getline ln < prev) > 0) { split(ln, x, " "); p[x[1]] = x[2]; had = 1 }
      close(prev)
      while ((getline ln < tis) > 0) {
        print ln > (prev ".now"); n++
        if (!had || cap == "") continue
        split(ln, x, " "); d = x[2] - p[x[1]]; if (d < 0) d = 0
        t += d; if (x[1] * 100 >= cap * 98) c += d
      }
      close(tis); if (n) close(prev ".now")
      return t > 0 ? sprintf("%d", 100 * c / t) : "-"
    }
    BEGIN { print share(a, pa, ca) " " share(b, pb, cb) }' 2>/dev/null)"
  [ -z "$_cs_a" ] || lk_mv "$2.now" "$2" 2>/dev/null
  [ -z "$_cs_b" ] || lk_mv "$4.now" "$4" 2>/dev/null
  [ -n "$_cs_o" ] || _cs_o="- -"
  if [ -n "${3:-}" ]; then echo "$_cs_o"; else echo "${_cs_o%% *}"; fi
}

# The first argument in a /proc/<pid>/cmdline, into LK_RV.
lk_argv0() {
  LK_RV=""
  if [ "$LK_KSH" = 1 ]; then { IFS= read -r -d '' LK_RV < "$1"; } 2>/dev/null || :; LK_RV="${LK_RV%%"$LK_EOL"*}"
  else LK_RV="$(tr '\0' '\n' < "$1" 2>/dev/null | head -1)"; fi
}
# The app in front, read the way the governor reads it since fix124: the top-app cgroup, a
# regular app uid, the process name up to ':', one package or the one at oom_score_adj 0.
# "-" when nothing app-like is in front, "multi" for two apps (split screen).
lk_topapp_pkg() {
  lk_slurp "${ASB_LK_TOPAPP_PROCS:-/dev/cpuset/top-app/cgroup.procs}"; _tp="$LK_RV"
  [ -n "$_tp" ] || { lk_slurp /dev/cpuctl/top-app/cgroup.procs; _tp="$LK_RV"; }
  _pr="${ASB_LK_PROC_ROOT:-/proc}"
  _all=""; _adj0=""
  for _p in $_tp; do
    case "$_p" in ''|*[!0-9]*) continue ;; esac
    # Read by the shell itself: the top-app group holds dozens of processes, and two programs
    # started for each of them were a good part of this row's cost.
    _u=""
    { while read -r _uk _uv _ur; do case "$_uk" in Uid:) _u="$_uv"; break ;; esac; done < "$_pr/$_p/status"; } 2>/dev/null
    case "$_u" in ''|*[!0-9]*) continue ;; esac
    _a=$(( _u % 100000 )); [ "$_a" -ge 10000 ] && [ "$_a" -le 19999 ] || continue
    lk_argv0 "$_pr/$_p/cmdline"; _n="${LK_RV%%:*}"
    case "$_n" in *.*) : ;; *) continue ;; esac
    case " $_all " in *" $_n "*) : ;; *) _all="$_all $_n" ;; esac
    _oa=""; { read -r _oa < "$_pr/$_p/oom_score_adj"; } 2>/dev/null
    if [ "$_oa" = 0 ]; then
      case " $_adj0 " in *" $_n "*) : ;; *) _adj0="$_adj0 $_n" ;; esac
    fi
  done
  set -- $_all
  if [ "$#" = 1 ]; then echo "$1"; return; fi
  [ "$#" = 0 ] && { echo -; return; }
  set -- $_adj0
  if [ "$#" = 1 ]; then echo "$1"; else echo multi; fi
}

# 1 when the policy's clock sits within 2% of its ceiling, 0 otherwise, "-" when unreadable.
lk_policy_at_cap() {
  _pc=""; { read -r _pc < "$1/scaling_cur_freq"; } 2>/dev/null
  _pm=""; { read -r _pm < "$1/scaling_max_freq"; } 2>/dev/null
  case "$_pc:$_pm" in *[!0-9:]*|:*|*:) echo "-"; return ;; esac
  [ "$_pm" -gt 0 ] 2>/dev/null || { echo "-"; return; }
  [ $(( _pc * 100 )) -ge $(( _pm * 98 )) ] && echo 1 || echo 0
}

# $1 = phase, $2 = 1 when the screen is on (the display row's wakefulness read).
# The wake itself (fix150). A screen-off poll used to drop the baseline, so the first
# screen-on poll after a wake only set a new one: the unlock, the lock-screen swipe and the
# first seconds of use - up to a poll interval - were in no row at all. Capture 28442 had
# "slideshow at unlock" reports and not one frame of an unlock to look at. The last screen-on
# baseline is now kept through the screen-off stretch, and the first screen-on poll after it
# writes one row marked "wake" in column 18: from the last poll before the screen went off to
# the first after it came on. The summary reports those rows apart from the ordinary ones.
lk_capture_jank_row() {
  _jph="$1"
  LK_JANK_FEEDBACK_VALID=0
  if [ "${2:-0}" != 1 ]; then
    if [ -n "${LK_JANK_PREV:-}" ]; then
      LK_JANK_OFF="$LK_JANK_PREV"; LK_JANK_OFF_TS="${LK_JANK_PREV_TS:-0}"; LK_JANK_OFF_TOUCH="${LK_JANK_PREV_TOUCH:-}"
      lk_mv "$LK_OUT_DIR/.jank_pkg_prev" "$LK_OUT_DIR/.jank_pkg_off" 2>/dev/null || rm -f "$LK_OUT_DIR/.jank_pkg_off" 2>/dev/null
    fi
    LK_JANK_PREV=""; lk_rm "$LK_OUT_DIR/.jank_tis_lo" "$LK_OUT_DIR/.jank_tis_hi" "$LK_OUT_DIR/.jank_pkg_prev" "$LK_OUT_DIR/.jank_pkgx_prev"; return 0
  fi
  _jt="$(lk_gfx_totals "$LK_OUT_DIR/.jank_pkg_now" "$LK_OUT_DIR/.jank_pkgx_now" "$LK_OUT_DIR/.jank_pkgx_prev")"
  if [ -z "$_jt" ]; then LK_JANK_PREV=""; LK_JANK_OFF=""; rm -f "$LK_OUT_DIR/.jank_pkg_prev" "$LK_OUT_DIR/.jank_pkg_off" "$LK_OUT_DIR/.jank_pkgx_prev" "$LK_OUT_DIR/.jank_pkgx_now" 2>/dev/null; return 0; fi
  lk_row_time '%Y-%m-%dT%H:%M:%S'; _jnow="$LK_TS_E"; _jiso="$LK_TS_D"
  lk_state_fields state touch_starts
  _jst="${LKV_state:--}"; lk_digits "$LKV_touch_starts"; _jtc="$LK_RV"
  if [ -z "${LK_JANK_PREV:-}" ] && [ -n "${LK_JANK_OFF:-}" ]; then
    _jwg=$(( _jnow - ${LK_JANK_OFF_TS:-0} ))
    if [ "$_jwg" -ge 0 ] && [ "$_jwg" -le "${ASB_LK_JANK_WAKE_MAX_S:-14400}" ]; then
      set -- $LK_JANK_OFF; _pf=$1; _pj=$2; _pd=$3; _pu=$4; _pi=$5
      set -- $_jt;         _cf=$1; _cj=$2; _cd=$3; _cu=$4; _ci=$5
      _df=$(( _cf - _pf )); _dj=$(( _cj - _pj )); _dd=$(( _cd - _pd ))
      _du=$(( _cu - _pu )); _di=$(( _ci - _pi ))
      if [ "$_df" -ge 0 ] && [ "$_dj" -ge 0 ] && [ "$_dd" -ge 0 ] && [ "$_du" -ge 0 ] && [ "$_di" -ge 0 ]; then
        _jto="-"
        [ -n "$_jtc" ] && [ -n "${LK_JANK_OFF_TOUCH:-}" ] && [ "$_jtc" -ge "$LK_JANK_OFF_TOUCH" ] 2>/dev/null && \
          _jto=$(( _jtc - LK_JANK_OFF_TOUCH ))
        _jpk="$(lk_gfx_pkg_delta "$LK_OUT_DIR/.jank_pkg_off" "$LK_OUT_DIR/.jank_pkg_now")"
        printf '%s\n' "$_jnow|$_jiso|$_jph|$_jst|$_jwg|-|-|$_jto|$_df|$_dj|$_dd|$_du|$_di|-|-|$(lk_topapp_pkg)|$_jpk|wake" \
          >> "$LK_OUT_DIR/jank_trace.tsv"
      fi
    fi
    LK_JANK_OFF=""; rm -f "$LK_OUT_DIR/.jank_pkg_off" 2>/dev/null
  fi
  _jroot="${ASB_LK_CPUFREQ_ROOT:-/sys/devices/system/cpu/cpufreq}"
  _jlo=""; _jhi=""; _jlon=999; _jhin=-1
  # Main and prime as the governor assigns them (fix146); kept once read, the map is fixed
  # for the boot. Without it, the lowest and the highest policy as before.
  [ -n "${LK_JANK_ROLES:-}" ] || LK_JANK_ROLES="$(lk_cluster_roles)"
  set -- $LK_JANK_ROLES
  if [ "$#" -ge 2 ] && [ -d "$_jroot/policy$1" ] && [ -d "$_jroot/policy$2" ]; then
    _jlo="$_jroot/policy$1"; _jhi="$_jroot/policy$2"
  else
    for _jp in "$_jroot"/policy*; do
      [ -d "$_jp" ] || continue
      _jn="${_jp##*policy}"
      case "$_jn" in ''|*[!0-9]*) continue ;; esac
      [ "$_jn" -lt "$_jlon" ] && { _jlon="$_jn"; _jlo="$_jp"; }
      [ "$_jn" -gt "$_jhin" ] && { _jhin="$_jn"; _jhi="$_jp"; }
    done
  fi
  # Time at the ceiling over the interval (fix125); read on every screen-on poll so the next
  # interval has its baseline.
  _jmcs="-"; _jpcs="-"
  if [ -n "$_jlo" ] && [ -n "$_jhi" ] && [ "$_jhi" != "$_jlo" ]; then
    _jmcs="$(lk_cap_share "$_jlo" "$LK_OUT_DIR/.jank_tis_lo" "$_jhi" "$LK_OUT_DIR/.jank_tis_hi")"
    _jpcs="${_jmcs#* }"; _jmcs="${_jmcs%% *}"
  elif [ -n "$_jlo" ]; then _jmcs="$(lk_cap_share "$_jlo" "$LK_OUT_DIR/.jank_tis_lo")"
  fi
  if [ -n "${LK_JANK_PREV:-}" ] && [ $(( _jnow - ${LK_JANK_PREV_TS:-0} )) -le "${ASB_LK_JANK_MAX_GAP_S:-180}" ]; then
    set -- $LK_JANK_PREV; _pf=$1; _pj=$2; _pd=$3; _pu=$4; _pi=$5
    set -- $_jt;          _cf=$1; _cj=$2; _cd=$3; _cu=$4; _ci=$5
    _df=$(( _cf - _pf )); _dj=$(( _cj - _pj )); _dd=$(( _cd - _pd ))
    _du=$(( _cu - _pu )); _di=$(( _ci - _pi ))
    # A negative step is GraphicsStatsService pruning an old day: no interval to report.
    if [ "$_df" -ge 0 ] && [ "$_dj" -ge 0 ] && [ "$_dd" -ge 0 ] && [ "$_du" -ge 0 ] && [ "$_di" -ge 0 ]; then
      _jmc="-"; _jpc="-"
      [ -n "$_jlo" ] && _jmc="$(lk_policy_at_cap "$_jlo")"
      [ -n "$_jhi" ] && [ "$_jhi" != "$_jlo" ] && _jpc="$(lk_policy_at_cap "$_jhi")"
      _jsa="$_jst"; [ "${LK_JANK_PREV_STATE:-}" = "$_jst" ] || _jsa="mixed"
      _jto="-"
      [ -n "$_jtc" ] && [ -n "${LK_JANK_PREV_TOUCH:-}" ] && [ "$_jtc" -ge "$LK_JANK_PREV_TOUCH" ] 2>/dev/null && \
        _jto=$(( _jtc - LK_JANK_PREV_TOUCH ))
      _jfb_pkg="$(lk_topapp_pkg)"
      _jpk="$(lk_gfx_pkg_delta "$LK_OUT_DIR/.jank_pkg_prev" "$LK_OUT_DIR/.jank_pkg_now")"
      printf '%s\n' "$_jnow|$_jiso|$_jph|$_jsa|$(( _jnow - LK_JANK_PREV_TS ))|$_jmc|$_jpc|$_jto|$_df|$_dj|$_dd|$_du|$_di|$_jmcs|$_jpcs|$_jfb_pkg|$_jpk" \
        >> "$LK_OUT_DIR/jank_trace.tsv"
      [ -f "$LK_OUT_DIR/jank_detail.tsv" ] && \
        lk_gfx_detail "$LK_OUT_DIR/.jank_pkgx_prev" "$LK_OUT_DIR/.jank_pkgx_now" "$_jnow" "$_jsa" "$(lk_gpu_cap_now)" >> "$LK_OUT_DIR/jank_detail.tsv"
      # A hint input only. The native governor takes a fresh probe for its own A/B
      # window; these deltas are never injected into asb_smooth_window a second time.
      LK_JANK_FEEDBACK_VALID=1
      LK_JANK_FEEDBACK_TS="$_jnow"; LK_JANK_FEEDBACK_DF="$_df"; LK_JANK_FEEDBACK_DJ="$_dj"
      LK_JANK_FEEDBACK_PKG="$_jfb_pkg"; LK_JANK_FEEDBACK_STATE="$_jsa"; LK_JANK_FEEDBACK_PHASE="$_jph"
    fi
  fi
  lk_mv "$LK_OUT_DIR/.jank_pkg_now" "$LK_OUT_DIR/.jank_pkg_prev" 2>/dev/null
  lk_mv "$LK_OUT_DIR/.jank_pkgx_now" "$LK_OUT_DIR/.jank_pkgx_prev" 2>/dev/null
  LK_JANK_PREV="$_jt"; LK_JANK_PREV_TS="$_jnow"; LK_JANK_PREV_STATE="$_jst"; LK_JANK_PREV_TOUCH="$_jtc"
}

# Which cluster carried the screen-on work (fix130). The scheduler sends a task to the
# cluster with more capacity at its CURRENT ceiling; on a 6+2 part with both clusters on
# ASB's 40% floors that was the two prime cores. "Working" = above a quarter of the
# cluster's top clock. Two-cluster phones only; the sysfs root is overridable for tests.
lk_emit_cluster_work_summary() {
  _cwp="$LK_OUT_DIR/perf_trace.txt"; _cwd="$LK_OUT_DIR/display_trace.txt"
  [ -s "$_cwp" ] && [ -s "$_cwd" ] || return 0
  _cws="${LK_CPU_SYSFS:-/sys/devices/system/cpu}"
  _cwn=0; _cwt=""
  for _cwq in "$_cws"/cpufreq/policy*; do [ -d "$_cwq" ] || continue; _cwn=$((_cwn + 1)); _cwt="$_cwq"; done
  [ "$_cwn" -eq 2 ] || return 0
  _cwf="$(awk '{print $1; exit}' "$_cwt/related_cpus" 2>/dev/null)"
  _cw0="$(cat "$_cws/cpu0/cpu_capacity" 2>/dev/null)"
  _cw1="$(cat "$_cws/cpu${_cwf:-6}/cpu_capacity" 2>/dev/null)"
  _cwh0="$(cat "$_cws/cpufreq/policy0/cpuinfo_max_freq" 2>/dev/null)"
  _cwh1="$(cat "$_cwt/cpuinfo_max_freq" 2>/dev/null)"
  case "$_cw0$_cw1$_cwh0$_cwh1" in ''|*[!0-9]*) return 0 ;; esac
  awk -F'|' -v C0="$_cw0" -v C1="$_cw1" -v H0="$_cwh0" -v H1="$_cwh1" '
    BEGIN { lo = 1 }
    FNR == 1 { f++; next }
    f == 1 { de[++nd] = $1 + 0; ds[nd] = $4; next }
    {
      e = $1 + 0; best = 0; bd = 99
      for (i = lo; i <= nd; i++) { d = de[i] - e; if (d < 0) d = -d; if (d < bd) { bd = d; best = i }; if (de[i] > e + 5) break }
      if (best > 3) lo = best - 3
      if (!best || bd > 5 || ds[best] != 1) next
      if ($14 + 0 <= 0 || $16 + 0 <= 0 || $13 == "" || $15 == "") next
      n++
      w0 = ($13 * 4 >= H0); w1 = ($15 * 4 >= H1)
      k0 = C0 * $14 / H0; k1 = C1 * $16 / H1
      lev = (k0 >= k1) ? 1 : ((k0 * 10 >= k1 * 9) ? 2 : 0)
      p0 += w0; p1 += w1; kn[lev]++; kb[lev] += w1
      ma = $22 + 0
      if (ma > 0) { kma[lev] += ma; kmn[lev]++ }
      if ($36 + 0 >= 40) {
        wt++; wn[lev]++; wb[lev] += w1
        if (ma > 0) { wma[lev] += ma; wmn[lev]++ }
      }
    }
    function mean_ma(s, c) { return c ? sprintf(", mean %d mA", s / c) : "" }
    END {
      if (n < 10) exit
      print "===== SCREEN-ON WORK BY CLUSTER (2 clusters) ====="
      printf "screen-on samples %d: prime cores working in %d%%, main cores in %d%%\n", n, 100 * p1 / n, 100 * p0 / n
      if (kn[1]) printf "  main ceiling level with the prime (capacity at the ceilings): %4d samples, prime working in %d%%%s\n", kn[1], 100 * kb[1] / kn[1], mean_ma(kma[1], kmn[1])
      if (kn[2]) printf "  main ceiling within 10%% of the prime'"'"'s:                       %4d samples, prime working in %d%%%s\n", kn[2], 100 * kb[2] / kn[2], mean_ma(kma[2], kmn[2])
      if (kn[0]) printf "  main ceiling more than 10%% below the prime'"'"'s:                 %4d samples, prime working in %d%%%s\n", kn[0], 100 * kb[0] / kn[0], mean_ma(kma[0], kmn[0])
      if (wt >= 5) {
        printf "  warm (surface 40 C and above), %d samples:\n", wt
        if (wn[1]) printf "    main level with the prime:        %4d samples, prime working in %d%%%s\n", wn[1], 100 * wb[1] / wn[1], mean_ma(wma[1], wmn[1])
        if (wn[2]) printf "    main within 10%% of the prime'"'"'s:   %4d samples, prime working in %d%%%s\n", wn[2], 100 * wb[2] / wn[2], mean_ma(wma[2], wmn[2])
        if (wn[0]) printf "    main more than 10%% below it:      %4d samples, prime working in %d%%%s\n", wn[0], 100 * wb[0] / wn[0], mean_ma(wma[0], wmn[0])
      }
      print "working = above a quarter of the cluster'"'"'s top clock. The scheduler sends work to the cluster"
      print "with more capacity at its ceiling, and the two prime cores do the same work at a higher cost:"
      print "a high prime share with the main ceiling below the prime'"'"'s is the ceilings choosing the dearer"
      print "cores. Smart keeps them level in light idle and moderate use (fix130), or within 10% where"
      print "the level step is over 60% of the main maximum (fix132), and from fix156 also under a comfort"
      print "trim, in HEAVY and in SUSTAINED - the warm rows are where that shows. mA is the sampled"
      print "discharge current, a lower bound on screen (see CURRENT / SOC CONSISTENCY)."
      print ""
    }' "$_cwd" "$_cwp"
}

# Who held a partial wakelock, from the power-manager samples (fix130). batterystats does
# not account wakelocks while the phone is plugged in, so a charging capture ranked nothing
# while the live samples showed a proxy app holding one for 24 minutes at a stretch.
lk_emit_live_wakelock_holders() {
  _lwl="$LK_OUT_DIR/wake_live.txt"; _lwd="$LK_OUT_DIR/display_trace.txt"
  [ -s "$_lwl" ] || return 0
  [ -s "$_lwd" ] || _lwd=/dev/null
  _lwo="$(awk -v MAP="$LK_OUT_DIR/uid_map.txt" -v Q="'" -v DT="$_lwd" '
    function secs(s,   t, v) {
      t = 0
      if (match(s, /[0-9]+h/)) { v = substr(s, RSTART, RLENGTH - 1); t += v * 3600 }
      if (match(s, /[0-9]+m[0-9]/)) { v = substr(s, RSTART, RLENGTH - 2); t += v * 60 }
      if (match(s, /[0-9]+s/)) { v = substr(s, RSTART, RLENGTH - 1); t += v }
      return t
    }
    BEGIN {
      lo = 1
      while ((getline l < MAP) > 0) { split(l, a, " "); if (a[1] != "" && !(a[1] in pk)) pk[a[1]] = a[2] }
      hd = 1
      while ((getline l < DT) > 0) { if (hd) { hd = 0; continue }; split(l, d, "|"); de[++nd] = d[1] + 0; ds[nd] = d[4]
        # fix142: when the current screen-off stretch began (first off row after an on row).
        offs[nd] = (ds[nd] == 1) ? 0 : ((nd > 1 && ds[nd - 1] != 1 && offs[nd - 1] > 0) ? offs[nd - 1] : de[nd]) }
    }
    {
      split($0, r, "|"); e = r[1] + 0; scr = -1
      if (nd) {
        best = 0; bd = 99
        for (i = lo; i <= nd; i++) { x = de[i] - e; if (x < 0) x = -x; if (x < bd) { bd = x; best = i }; if (de[i] > e + 5) break }
        if (best > 3) lo = best - 3
        if (best && bd <= 5) { scr = ds[best]; offst = offs[best] } else offst = 0
      }
      if (scr == 1) next
      p = index($0, "plocks=")
      if (p && substr($0, p + 7, 1) == "?") { unr++; next }   # L12: an unreadable dump is no sample
      n++
      if (!p) next
      m = split(substr($0, p + 7), L, ";")
      split("", seen); split("", lseen)
      for (j = 1; j <= m; j++) {
        s = L[j]; if (s !~ /WAKE_LOCK/) continue
        q1 = index(s, Q); if (!q1) continue
        rest = substr(s, q1 + 1); q2 = index(rest, Q); if (!q2) continue
        tag = substr(rest, 1, q2 - 1); uid = "-"
        if (match(s, /WorkChain[{][(][0-9]+/)) { uid = substr(s, RSTART, RLENGTH); sub(/.*[(]/, "", uid) }
        else if (match(s, /WorkSource[{][0-9]+/)) { uid = substr(s, RSTART, RLENGTH); sub(/.*[{]/, "", uid) }
        else if (match(s, /uid=[0-9]+/)) uid = substr(s, RSTART + 4, RLENGTH - 4)
        age = 0
        if (match(s, /ACQ=-[0-9hms]+/)) age = secs(substr(s, RSTART + 5, RLENGTH - 5))
        k = tag "|" uid
        # A lock the power manager lists without an ACQ= age is on its list but not counted
        # as acquired (it prints ACQ= only for a lock in force; one the system keeps disabled
        # stays listed without it): it blocks nothing. A capture named the tag of a step counter
        # "held in 20 % of samples, longest 0 min" this way while the limit on it was working.
        # Counted apart so the holder list names only locks that were held.
        if (s !~ /ACQ=/) { if (!(k in lseen)) { lseen[k] = 1; lcnt[k]++ }; continue }
        if (k in seen) continue
        seen[k] = 1; cnt[k]++; if (age > mx[k]) mx[k] = age
        # The part of this hold that fell inside the screen-off stretch: batterystats charges
        # partial wakelocks only on battery with the screen off, so that is what compares.
        oa = age; if (offst > 0 && e - offst < oa) oa = e - offst; if (oa < 0) oa = 0
        if (oa > mxo[k]) mxo[k] = oa
      }
    }
    END {
      printf "#n=%d\n#unr=%d\n", n, unr
      if (!n) exit
      for (k in cnt) if (cnt[k] * 10 >= n || mx[k] >= 600) {
        split(k, z, "|"); app = (z[2] + 0 >= 10000 && (z[2] in pk)) ? pk[z[2]] : ((z[2] + 0 > 0 && z[2] + 0 < 10000) ? "system uid " z[2] : "uid " z[2])
        printf "%d|%d|%s|%s|%s|%d\n", 100 * cnt[k] / n, mx[k] / 60, z[1], app, z[2], mxo[k] / 60
      }
      for (k in lcnt) if (lcnt[k] * 10 >= n && !(k in cnt)) {
        split(k, z, "|"); app = (z[2] + 0 >= 10000 && (z[2] in pk)) ? pk[z[2]] : ((z[2] + 0 > 0 && z[2] + 0 < 10000) ? "system uid " z[2] : "uid " z[2])
        printf "#L|%d|%s|%s\n", 100 * lcnt[k] / n, z[1], app
      }
    }' "$_lwl" 2>/dev/null)"
  _lwn="$(printf '%s\n' "$_lwo" | sed -n 's/^#n=//p')"
  _lwu="$(printf '%s\n' "$_lwo" | sed -n 's/^#unr=//p')"
  echo "----- LIVE WAKELOCK HOLDERS (power-manager samples, screen off) -----"
  if [ "${_lwu:-0}" -gt 0 ] 2>/dev/null; then echo "unreadable power dumps: $_lwu (not counted as samples)"; fi
  if [ "${_lwn:-0}" -gt 0 ] 2>/dev/null; then
    echo "screen-off samples: $_lwn"
    _lwr="$(printf '%s\n' "$_lwo" | grep -v '^#' | grep . | sort -t'|' -k1,1nr -k2,2nr | head -8)"
    if [ -n "$_lwr" ]; then
      printf '%s\n' "$_lwr" | awk -F'|' '{ printf "  held in %3d%% of samples, longest hold %4d min  %s  (%s)\n", $1, $2, $3, $4 }'
    else
      echo "  no partial wakelock held in 10% of the samples or for 10 minutes at a stretch"
    fi
    _lwx="$(printf '%s\n' "$_lwo" | grep '^#L|' | sort -t'|' -k2,2nr | head -4)"
    if [ -n "$_lwx" ]; then
      printf '%s\n' "$_lwx" | awk -F'|' '{ printf "  listed, not held: in %3d%% of samples  %s  (%s)\n", $2, $3, $4 }'
      echo "  (on the power manager's list without an acquire time, e.g. disabled by a limit: it did not keep the phone awake)"
    fi
    echo "batterystats does not count wakelocks while the phone is charging; these samples do."
    echo "A foreground service you rely on (a proxy, a VPN, music) is left alone by ASB on purpose."
    # fix140: batterystats against these samples. One continuous hold seen here is a floor on
    # what the app held; batterystats counting under half of it over the whole capture is its
    # accounting not keeping up (capture 2830: YouTube's AudioMix held 20 min at a stretch,
    # batterystats added 0 s in 9.5 h). Only with no charging seen - on the charger
    # batterystats counts nothing by design.
    # fix142: and only the screen-off part of a hold ($6). batterystats charges a partial
    # wakelock only on battery with the screen off; capture 26147 flagged Samsung Health's
    # PedometerLib "held 21 min, batterystats added 367 s" for a hold that began with the
    # screen on - the two were measuring different things.
    if [ -n "$_lwr" ] && [ -s "$LK_OUT_DIR/.wl_uid_delta" ] && lk_capture_on_battery; then
      _lwc="$(printf '%s\n' "$_lwr" | awk -F'|' -v DL="$LK_OUT_DIR/.wl_uid_delta" '
        BEGIN { while ((getline l < DL) > 0) { split(l, a, " "); dd[a[1]] = a[2] + 0 } }
        $5 + 0 >= 10000 && $6 + 0 >= 10 && dd[$5] * 2 < $6 * 60 {
          printf "  %s (%s): held %d min at a stretch with the screen off here, batterystats added %d s in the whole capture\n", $4, $3, $6, dd[$5] }')"
      if [ -n "$_lwc" ]; then
        echo "batterystats disagrees with these samples:"
        printf '%s\n' "$_lwc"
        echo "  Android's per-app wakelock accounting did not keep up in this capture (Settings > Battery"
        echo "  usage reads the same counters); these samples are the measurement here."
      fi
    fi
  else
    echo "no screen-off power-manager samples in this capture"
  fi
}

lk_emit_jank_summary() {
  _jk="$LK_OUT_DIR/jank_trace.tsv"
  [ -s "$_jk" ] || return 0
  echo "===== UI SMOOTHNESS (screen-on, HWUI frames of every app) ====="
  # Which clusters "main" and "prime" are (fix146) - said only where it is not the obvious
  # pair: on a 1+3+2+1 part main is the governor's middle slot, not policy0.
  _jkl="$LK_OUT_DIR/cluster_layout.txt"
  _jkm="$(sed -n 's/^main=//p' "$_jkl" 2>/dev/null | head -1)"
  _jkp="$(sed -n 's/^prime=//p' "$_jkl" 2>/dev/null | head -1)"
  _jkt="$(sed -n 's/^little=//p' "$_jkl" 2>/dev/null | head -1)"
  _jka="$(sed -n 's/^policies=//p' "$_jkl" 2>/dev/null | head -1)"
  _jkr="$(sed -n '/^## status bar redraw settings$/,/^## dumpsys/p' "$LK_OUT_DIR/display_config.txt" 2>/dev/null \
          | grep -v '^## \|^sysui_hook: ' | tr -d '|' | head -8 | tr '\n' '|')"
  _jkh="$(sed -n 's/^sysui_hook: \([A-Za-z0-9_.]*\)$/\1/p' "$LK_OUT_DIR/display_config.txt" 2>/dev/null | head -8 | tr '\n' ' ')"
  awk -F'|' -v LM="$_jkm" -v LP="$_jkp" -v LT="$_jkt" -v LA="$_jka" -v RD="$_jkr" -v SH="$_jkh" '
    /^#/ { next }
    NF < 13 { next }
    # fix150: a row across a screen-off stretch is the wake itself - kept apart, its seconds
    # are mostly screen-off and would dilute every per-second figure below.
    NF >= 18 && $18 == "wake" {
      wkn++; wF += $9; wJ += $10
      if ($17 != "" && $17 != "-") {
        m = split($17, kk, ",")
        for (x = 1; x <= m; x++) { if (split(kk[x], z, ":") < 3) continue; wgj[z[1]] += z[2]; wgf[z[1]] += z[3]; wgn[z[1]]++ }
      }
      next
    }
    { n++; F += $9; J += $10; D += $11; U += $12; I += $13; S += $5
      ph[$3] += $9; phj[$3] += $10; phn[$3]++; phs[$3] += $5
      st[$4] += $9; stj[$4] += $10; stn[$4]++; sts[$4] += $5
      if ($5 + 0 > 0 && $9 / $5 >= 20) { sa[$4] += $9; saj[$4] += $10 }
      if ($6 == "1" || $6 == "0") { mc[$6] += $9; mcj[$6] += $10; mcn[$6]++; mcs[$6] += $5 }
      if ($7 == "1" || $7 == "0") { pc[$7] += $9; pcj[$7] += $10; pcn[$7]++; pcs[$7] += $5 }
      # fix125: share of the interval at the ceiling (time_in_state), and the app in front.
      if (NF >= 14 && $14 ~ /^[0-9]+$/) { b = ($14 < 20) ? "<20%" : ($14 < 60) ? "20-60%" : ">=60%"; mb[b] += $9; mbj[b] += $10; mbn[b]++; mbs[b] += $5 }
      if (NF >= 15 && $15 ~ /^[0-9]+$/) { b = ($15 < 20) ? "<20%" : ($15 < 60) ? "20-60%" : ">=60%"; pb[b] += $9; pbj[b] += $10; pbn[b]++; pbs[b] += $5 }
      if (NF >= 16 && $16 != "") { ap[$16] += $9; apj[$16] += $10; apn[$16]++; aps[$16] += $5
        # fix140: the same app across ASB states, touched or not (see END).
        k = $16 SUBSEP $4 SUBSEP (($8 + 0 > 0) ? "yes" : "no"); as[k] += $9; asj[k] += $10; asn[k]++; ass[k] += $5 }
      # fix143: janky frames against how much was drawn. A source that misses a deadline about
      # once a second whatever is on screen gives the same janky/s in a quiet interval as in a
      # busy one - and a janky SHARE that only says how few frames there were.
      if ($5 + 0 > 0) {
        fps = $9 / $5; fb = (fps < 5) ? 1 : (fps < 20) ? 2 : (fps < 60) ? 3 : 4
        bn[fb]++; bs[fb] += $5; bff[fb] += $9; bj[fb] += $10
        still = (fb <= 2 && $8 + 0 == 0); if (still) { un++; us += $5; uj += $10 }
        # Who drew the janky frames (column 17, fix143): "pkg:janky:frames,..." - the four
        # packages with the most janky frames in the interval, whatever app was in front.
        if (NF >= 17 && $17 != "" && $17 != "-") {
          n17++; S17 += $5
          m = split($17, kk, ",")
          for (x = 1; x <= m; x++) {
            if (split(kk[x], z, ":") < 3) continue
            gj[z[1]] += z[2]; gf[z[1]] += z[3]; gn[z[1]]++
            if (NF >= 16 && $16 == z[1]) gfg[z[1]]++
            if (fb == 1) { qj[z[1]] += z[2]; QJ += z[2] }
            if (still) { vj[z[1]] += z[2]; VJ += z[2] }
          }
        }
      } }
    function pct(a, b) { return b > 0 ? sprintf("%.1f%%", 100.0 * a / b) : "-" }
    function rate(a, b) { return b > 0 ? sprintf("%.2f", a / b) : "-" }
    # One app across ASB states, touched or not (fix140); 1 when a table was printed.
    function within(app, why,   so, ord, known, ns, i, t, k, z, tk, rows, out) {
      split("GAMING SUSTAINED HEAVY MODERATE LIGHT_IDLE DEEP_IDLE mixed", so, " ")
      ns = 0; for (i = 1; i <= 7; i++) { ord[++ns] = so[i]; known[so[i]] = 1 }
      for (k in as) { split(k, z, SUBSEP); if (z[1] == app && !(z[2] in known)) { ord[++ns] = z[2]; known[z[2]] = 1 } }
      rows = 0; out = ""
      for (i = 1; i <= ns; i++) for (t = 1; t <= 2; t++) {
        tk = (t == 1) ? "yes" : "no"; k = app SUBSEP ord[i] SUBSEP tk
        if (!(k in as) || as[k] == 0) continue
        out = out sprintf("  %-14s %-6s %9d %9d %8s %8s\n", ord[i], tk, asn[k], as[k], pct(asj[k], as[k]), rate(asj[k], ass[k])); rows++
      }
      if (rows < 2) return 0
      printf "within %s (%s), by ASB state and touch:\n", app, why
      printf "  %-14s %-6s %9s %9s %8s %8s\n", "ASB state", "touch", "intervals", "frames", "janky", "janky/s"
      printf "%s", out
      return 1
    }
    END {
      if (n == 0 || F == 0) { print "no frames recorded with the screen on"; print ""; exit }
      printf "all screen-on intervals: %d  frames %d  janky %s  deadline missed %s  slow UI thread %s\n", \
        n, F, pct(J, F), pct(D, F), pct(U, F)
      if (S > 0) printf "janky frames per second on screen: %s\n", rate(J, S)
      if (S > 0) printf "high-input-latency events: %.0f per screen-on minute (count, not a share of frames - see below)\n", 60.0 * I / S
      else printf "high-input-latency events: %d (count, not a share of frames - see below)\n", I
      printf "%-16s %9s %9s %8s %8s\n", "phase", "intervals", "frames", "janky", "janky/s"
      for (p in ph) printf "%-16s %9d %9d %8s %8s\n", p, phn[p], ph[p], pct(phj[p], ph[p]), rate(phj[p], phs[p])
      printf "%-16s %9s %9s %8s %8s\n", "ASB state", "intervals", "frames", "janky", "janky/s"
      for (s in st) printf "%-16s %9d %9d %8s %8s\n", s, stn[s], st[s], pct(stj[s], st[s]), rate(stj[s], sts[s])
      # A nearly still screen redraws a few frames a second and misses deadlines on them for
      # pacing reasons in every state, and a state that draws little is made of such intervals
      # almost alone (LIGHT_IDLE above all). The states compare by the intervals that really draw.
      print "the same states, only intervals drawing 20 frames/s or more, the near-still ones apart:"
      for (s in st) printf "  %-14s %s of %d frames janky; near-still %s of %d\n", s, pct(saj[s], sa[s]), sa[s], pct(stj[s] - saj[s], st[s] - sa[s]), st[s] - sa[s]
      # fix150: the wakes, apart. Janky share only - a wake row spans the screen-off time.
      if (wkn > 0) {
        printf "the wake itself: %d wake(s), last screen-on poll before each to the first after it - frames %d, janky %s (ordinary screen-on intervals: %s)\n", \
          wkn, wF, pct(wJ, wF), pct(J, F)
        shown = 0; line = ""
        while (shown < 4) {
          best = ""; bv = 0
          for (a in wgj) if (!(a in wgd) && wgj[a] > bv) { best = a; bv = wgj[a] }
          if (best == "") break
          wgd[best] = 1
          line = line (line == "" ? "" : ", ") sprintf("%s %d of %d janky (%s)", best, wgj[best], wgf[best], pct(wgj[best], wgf[best])); shown++
        }
        if (line != "") print "  at the wakes, by app: " line
        # The lock animation, the always-on display and the notification shade are all drawn by
        # SystemUI, and a wake row is mostly that. Told apart from the rest, the line answers
        # whether the apps were late after the unlock too - the part clocks could help.
        sy = "com.android.systemui"
        if (wgf[sy] > 0 && wF > wgf[sy] && wJ >= wgj[sy])
          printf "  SystemUI %d of %d late (%s), everything else %d of %d late (%s)\n", wgj[sy], wgf[sy], pct(wgj[sy], wgf[sy]), wJ - wgj[sy], wF - wgf[sy], pct(wJ - wgj[sy], wF - wgf[sy])
        print "  (the unlock, the lock-screen swipe and the first seconds of use; an always-on display adds its few frames)"
      }
      # fix143: the frame-rate bands and, when the quiet intervals miss deadlines about as
      # often per second as the busy ones, the floor said in words.
      if (bn[1] + bn[2] + bn[3] + bn[4] > 0) {
        print "janky frames per second, by how many frames the interval drew:"
        printf "  %-14s %9s %8s %8s\n", "frames/s", "intervals", "janky/s", "janky"
        split("under 5|5-20|20-60|60 and over", bl, "|")
        for (b = 1; b <= 4; b++) if (bn[b]) printf "  %-14s %9d %8s %8s\n", bl[b], bn[b], rate(bj[b], bs[b]), pct(bj[b], bff[b])
        qr = (bs[1] > 0) ? bj[1] / bs[1] : 0
        br = (bs[3] + bs[4] > 0) ? (bj[3] + bj[4]) / (bs[3] + bs[4]) : 0
        # A redraw ten times a second on a screen nobody touches is the same floor one band higher:
        # asked only when the band under 5 does not show it, and only for untouched intervals.
        fbn = bn[1]; fwh = "under 5 frames/s"
        if (!(bn[1] >= 5 && qr >= 0.5 && qr * 2 >= br) && un >= 5 && us > 0) { fbn = un; qr = uj / us; fwh = "untouched, under 20 frames/s"; split("", qj); QJ = VJ; for (a in vj) qj[a] = vj[a] }
        if (fbn >= 5 && qr >= 0.5 && br > 0 && qr * 2 >= br) {
          flr = 1
          printf "steady floor: %.2f janky frames a second while almost nothing was drawn (%s),\n", qr, fwh
          printf "%.2f a second in the busy intervals (20 frames/s and more). Something misses a deadline about\n", br
          print "that often whatever is in front and whatever the ASB state. On such a floor an interval or a"
          print "state with few frames shows a high janky share by the count of frames alone:"
          line = ""
          for (s in st) if (st[s] > 0 && S > 0 && J > 0 && stj[s] * F >= 2 * J * st[s] && stj[s] * S <= 1.25 * J * sts[s]) \
            line = line (line == "" ? "" : ", ") sprintf("%s %s janky at %s/s", s, pct(stj[s], st[s]), rate(stj[s], sts[s]))
          if (line != "") print "  high share, ordinary rate: " line
          print "compare janky/s between states, not the share."
        }
      }
      # janky/s beside each share (fix143): busy intervals sit at the ceiling more often and
      # draw more frames, so on a steady floor their share is lower for that reason alone.
      if (LT != "" && LM != "" && LP != "" && mcn["1"] + mcn["0"] + mbn["<20%"] + mbn["20-60%"] + mbn[">=60%"] > 0) {
        mids = ""; m = split(LA, pl, " ")
        for (i = 1; i <= m; i++) if ("policy" pl[i] != LT && "policy" pl[i] != LP && "policy" pl[i] != LM) mids = mids " and policy" pl[i]
        printf "main cores below = %s%s (the middle clusters, under one ceiling), prime = %s; the little cluster (%s) runs no UI and is not in these lines.\n", LM, mids, LP, LT
      }
      # The time at the ceiling comes first: it covers the whole interval. The yes/no lines
      # under it are one reading at the poll that ends an interval of a minute or more, so a
      # cluster that touched the ceiling for a moment and one held there throughout read alike.
      split("<20% 20-60% >=60%", o, " ")
      line = ""; for (i = 1; i <= 3; i++) if (mbn[o[i]]) line = line sprintf("  %s: %s of %d (%s/s)", o[i], pct(mbj[o[i]], mb[o[i]]), mb[o[i]], rate(mbj[o[i]], mbs[o[i]]))
      if (line != "") print "main cores, share of the interval AT the ceiling ->" line
      line = ""; for (i = 1; i <= 3; i++) if (pbn[o[i]]) line = line sprintf("  %s: %s of %d (%s/s)", o[i], pct(pbj[o[i]], pb[o[i]]), pb[o[i]], rate(pbj[o[i]], pbs[o[i]]))
      if (line != "") print "prime cores, share of the interval AT the ceiling ->" line
      if (mcn["1"] + mcn["0"] > 0)
        printf "main cores at the ASB ceiling (point sample at the end of each interval): yes %s of %d frames (%s/s), no %s of %d frames (%s/s)\n", \
          pct(mcj["1"], mc["1"]), mc["1"], rate(mcj["1"], mcs["1"]), pct(mcj["0"], mc["0"]), mc["0"], rate(mcj["0"], mcs["0"])
      if (pcn["1"] + pcn["0"] > 0)
        printf "prime cores at the ASB ceiling (point sample at the end of each interval): yes %s of %d frames (%s/s), no %s of %d frames (%s/s)\n", \
          pct(pcj["1"], pc["1"]), pc["1"], rate(pcj["1"], pcs["1"]), pct(pcj["0"], pc["0"]), pc["0"], rate(pcj["0"], pcs["0"])
      # fix143: who drew them. The tables above credit every frame to the interval, and the
      # one below to the app in front - a steady source behind it lands on whatever is open.
      if (n17 > 0) {
        print "janky frames by the app that drew them (the four with the most janky frames per interval):"
        printf "  %-40s %8s %9s %8s %s\n", "app", "janky", "frames", "janky/s", "  intervals with janky frames"
        shown = 0
        while (shown < 6) {
          best = ""; bv = 0
          for (a in gj) if (!(a in gd) && gj[a] > bv) { best = a; bv = gj[a] }
          if (best == "") break
          gd[best] = 1
          printf "  %-40s %8d %9d %8s   %d of %d\n", best, gj[best], gf[best], rate(gj[best], S17), gn[best], n17; shown++
          if (shown == 1) top1 = best
        }
        if (flr && QJ > 0) {
          qb = ""; qv = 0
          for (a in qj) if (qj[a] > qv) { qb = a; qv = qj[a] }
          if (qb != "") printf "the floor: %s drew %s of the janky frames in the quiet intervals.\n", qb, pct(qv, QJ)
        }
        sr = ""; sv = -1; sjv = -1
        # An app that was itself in front in most of those intervals is no background redraw
        # (OP15R 24.12: a feed used for the whole capture was called one).
        for (a in gj) if (gn[a] * 10 >= n17 * 8 && gfg[a] * 2 <= gn[a] && (gn[a] > sv || (gn[a] == sv && gj[a] > sjv))) { sr = a; sv = gn[a]; sjv = gj[a] }
        if (sr != "") top1 = sr
        if (sr != "") {
          printf "%s missed deadlines in %d of %d screen-on intervals, whatever app was in front: a steady redraw.\n", top1, gn[top1], n17
          # fix186: an OP15 capture printed this advice under its own evidence that all three
          # were already off. Then say so and point at what is left.
          if (top1 == "com.android.systemui" && RD ~ /show_network_speed=0/ && RD ~ /clock_seconds=0/ && RD ~ /ImageWallpaper/) {
            print "The usual per-second sources are already off on this phone (below): no network-speed meter, no"
            print "seconds on the clock, a static wallpaper. Look at what else SystemUI keeps drawing - an animated"
            print "icon or notification, a floating overlay, or a module hooking SystemUI (LSPosed/Xposed status-bar"
            print "tweaks run inside it) - and switch those off one at a time, comparing janky/s in the next capture."
          } else {
            print "Turn off one thing at a time that it updates every second (in SystemUI: a network-speed meter or"
            print "seconds on the status-bar clock; a live wallpaper) and compare janky/s in the next capture."
          }
          # OP15 04.12: the capture named the LSPosed modules scoped to SystemUI, but the advice
          # above stayed generic. Name them: they are the first thing to switch off one by one.
          if (top1 == "com.android.systemui" && SH ~ /[A-Za-z]/) {
            nsh = split(SH, shv, " "); shl = ""
            for (i = 1; i <= nsh; i++) if (shv[i] != "") shl = shl (shl == "" ? "" : ", ") shv[i]
            printf "LSPosed modules loaded into SystemUI on this phone: %s - turn one off in LSPosed (or take\n", shl
            print "SystemUI out of its scope), reboot, and compare janky/s in the next capture; then the next one."
          }
          if (top1 == "com.android.systemui" && RD != "") {
            nrd = split(RD, rdv, "|")
            print "status-bar settings read on this phone at the start of the capture:"
            for (i = 1; i <= nrd; i++) if (rdv[i] != "") printf "  %s\n", rdv[i]
          }
        }
      }
      # Apps in front, most frames first (at most eight).
      shown = 0
      while (shown < 8) {
        best = ""; bf = 0
        for (a in ap) if (!(a in done) && ap[a] > bf) { best = a; bf = ap[a] }
        if (best == "") break
        done[best] = 1
        if (shown == 0) { printf "%-40s %9s %8s %8s\n", "app in front", "frames", "janky", "janky/s"; top = best }
        printf "%-40s %9d %8s %8s\n", best, ap[best], pct(apj[best], ap[best]), rate(apj[best], aps[best]); shown++
      }
      if (shown > 0 && flr) print "(the app in front is credited with every app'"'"'s frames in the interval, the floor included)"
      # fix140: the ASB-state table mixes apps. Capture 2830 read "LIGHT_IDLE 34.8% janky,
      # MODERATE 4.1%" - and YouTube, playing untouched, was most of LIGHT_IDLE: inside YouTube
      # untouched it was 43.8% in LIGHT_IDLE and 42.3% in mixed. fix143: capture 26147 showed
      # what was under those shares - about 1.5 janky frames a second in every state and at
      # every frame rate, so few frames meant a high share. janky/s is printed beside it.
      wn = 0
      if (top != "") wn += within(top, "most frames")
      # fix146: and the app in front with the most janky frames, when that is another app.
      # PLQ110 capture 28616: the table went to the app store (most frames, 0.8% janky) while
      # the "LIGHT_IDLE 25.6% janky" above was YouTube playing untouched - in LIGHT_IDLE and
      # in MODERATE alike, which only a table for YouTube shows.
      topj = ""; jv = 0
      for (a in apj) if (a != "multi" && a != "-" && apj[a] > jv) { topj = a; jv = apj[a] }
      if (topj != "" && topj != top) wn += within(topj, "most janky frames")
      if (wn > 0) {
        print "  Compare states inside one app: each state saw a different mix of apps, so the ASB-state"
        print "  table above does not by itself show what a state does to smoothness."
        # fix146: the governor counts a touch that begins after 3 s without one, so steady
        # typing reads "no" - CPH2691 Nagram "no touch" rows were typing, Gboard drawing too.
        print "  touch = a touch began after 3 s without one; steady typing or scrolling can read no."
      }
      print "janky = a frame that missed its deadline, as Android counts it (dumpsys graphicsstats)."
      print "Games on their own GL/Vulkan surface are not HWUI frames and are not in these numbers."
      print "A janky share that is clearly higher with a cluster at the ceiling points at the ceiling;"
      print "the same share either way says the lag, if any, is not the cap."
      print "High input latency is HWUI'"'"'s own flag for an input event older than 1.5 frame intervals"
      print "at the frame'"'"'s vsync (12 ms at 120 Hz) and is counted per event, not per frame - on a"
      print "120/165 Hz panel it is high for every app and says little about lag by itself."
      print ""
    }' "$_jk"
}

lk_emit_jank_why() {
  _jd="$LK_OUT_DIR/jank_detail.tsv"
  [ -s "$_jd" ] || return 0
  awk -F'|' -v JT="$LK_OUT_DIR/jank_trace.tsv" '
    /^#/ { next }
    NF < 20 || $4 !~ /^[0-9]+$/ || $4 + 0 == 0 { next }
    {
      k = $3 SUBSEP $2
      if (!(k in fr)) ord[++n] = k
      fr[k] += $4; jk[k] += $5; ui[k] += $6; dr[k] += $7; ni[k]++
      if ($16 + 0 > 0 && $17 ~ /^[0-9]+$/ && $18 ~ /^[0-9]+$/) { gn[k] += $16; g8[k] += $17; g16[k] += $18
        # The interval with the most frames over a 60 Hz frame of GPU work, for the burst check.
        # (Per ceiling too: a ceiling is the limit only where a higher one had fewer such frames.)
        if ($20 ~ /^[0-9]+$/) { cz[$20] = 1; kz[k SUBSEP $20] += $16; k16[k SUBSEP $20] += $18; if ($19 == "0") free[k] += $16 }
        if ($18 + 0 > mx16[k] + 0) { mx16[k] = $18; mxf[k] = $4; mxj[k] = $5; mxu[k] = $6; mxd[k] = $7; mxgn[k] = $16; mxg8[k] = $17; mxe[k] = $1 } }
      if ($14 ~ /^[0-9]+$/ && $16 + 0 > 0) { gp[k] += $14 * $16; gw[k] += $16 }
      if ($11 ~ /^[0-9]+$/) { fp[k] += $11 * $4; fw[k] += $4 }
      if ($19 ~ /^[0-9]+$/) { lv[k SUBSEP $19] += $4; if ($20 ~ /^[0-9]+$/) mz[$19] = $20 }
      else if ($20 ~ /^[0-9]+$/) lv[k SUBSEP $20 " MHz"] += $4   # held by devfreq: no level to name
    }
    # Like with like (field log 16729). slow UI / slow draw are counted on the late frames, so
    # they are compared with the late count. The GPU histogram covers EVERY frame with GPU
    # timing (gpu_frames), so its counts are scaled to the interval'"'"'s frames first: GPU work
    # over a frame "explains" the late frames only when that share of all frames, applied to
    # the frames drawn, is at least 40% of the late count. Dividing the all-frame histogram
    # by the late count printed GPU>=8ms 100% for every app.
    function gpu_explains(c, f, j, g) { return g > 0 && c * f * 100 >= j * g * 40 }
    # f frames, j late ones, u slow UI, d slow draw, g frames with GPU timing, e8/e16 of them
    # with 8/16 ms or more of GPU work.
    function cause_of(f, j, u, d, g, e8, e16) {
      if (j < 30) return "few"
      if (gpu_explains(e16, f, j, g)) return "gpu"
      if (u * 100 >= j * 40) return "ui"
      # The RenderThread also waits for the GPU inside "slow draw": where a fifth of all frames
      # carry 8 ms or more of GPU work, the GPU is named, not the CPU side of drawing.
      if (e8 * 5 >= g && gpu_explains(e8, f, j, g)) return "gpu8"
      if (d * 100 >= j * 40) return "draw"
      if (gpu_explains(e8, f, j, g)) return "gpu8"
      if (g == 0) return "unknown"
      return "other"
    }
    # The totals of an app in a state pool every interval, so one heavy interval (a split-screen
    # burst, a first render) can carry the whole GPU verdict and point at the GPU ceiling of the
    # state. When a single interval holds half or more of the frames over a 60 Hz frame of GPU
    # work and the rest of the intervals do not give "gpu" without it, the cause is that burst;
    # rest[k] keeps what the other intervals say. One interval alone is still the plain verdict.
    function cause(k,   c, r) {
      c = cause_of(fr[k], jk[k], ui[k], dr[k], gn[k], g8[k], g16[k])
      if (c == "gpu" && ni[k] >= 2 && mx16[k] * 2 >= g16[k]) {
        r = cause_of(fr[k] - mxf[k], jk[k] - mxj[k], ui[k] - mxu[k], dr[k] - mxd[k], gn[k] - mxgn[k], g8[k] - mxg8[k], g16[k] - mx16[k])
        if (r != "gpu") { rest[k] = r; return "gpu_burst" }
      }
      return c
    }
    function verdict(c) {
      if (c == "gpu") return "GPU work over a 60 Hz frame in enough of all its frames to account for at least 40% of the late ones: the GPU, or its ceiling in this state, is the limit"
      if (c == "ui") return "its UI thread was slow: CPU work inside the app"
      if (c == "draw") return "its RenderThread was slow issuing draw commands: the CPU side of drawing"
      if (c == "gpu8") return "the GPU fits a 60 Hz frame but not a 120 Hz one in enough of all its frames to account for at least 40% of the late ones"
      if (c == "other") return "neither the GPU nor the UI thread: the app or the compositor paced these frames, which a clock ceiling does not change"
      if (c == "unknown") return "Android kept no GPU times for this app"
      return ""
    }
    function share(a, b,   v) { if (b <= 0) return "-"; v = 100.0 * a / b; if (v > 100) v = 100; return sprintf("%.0f%%", v) }
    function level(k,   x, z, best, bv) {
      best = ""; bv = -1
      for (x in lv) { split(x, z, SUBSEP); if (z[1] SUBSEP z[2] == k && lv[x] > bv) { best = z[3]; bv = lv[x] } }
      if (best == "") return "-"
      return (best in mz) ? best " (" mz[best] " MHz)" : best
    }
    # Field log 30.12 (OnePlus 13R): YouTube in LIGHT_IDLE had 12.8% of its frames over 16 ms of GPU
    # work at a 366 MHz ceiling and 16.8% with none, and the verdict still named the ceiling. Same
    # app, same state only: another state is another kind of work.
    function above(k,   m, x, hn, h16, top) {
      m = 0; for (x in cz) if (kz[k SUBSEP x] + 0 > kz[k SUBSEP m] + 0) m = x
      if (m == 0) return ""
      hn = 0; h16 = 0; top = 0
      for (x in cz) if (x + 0 > m + 0 && kz[k SUBSEP x] > 0) { hn += kz[k SUBSEP x]; h16 += k16[k SUBSEP x]; if (x + 0 > top) top = x + 0 }
      if (hn == 0 && free[k] > 0) return "GPU work over a 60 Hz frame made at least 40% of the late ones, with no GPU ceiling for the largest part of its frames: the work itself is the limit"
      if (hn < 1000 || kz[k SUBSEP m] < 1000 || h16 * kz[k SUBSEP m] * 10 < k16[k SUBSEP m] * hn * 9) return ""
      return sprintf("GPU work over a 60 Hz frame made at least 40%% of the late ones, but the ceiling is not the limit: %.1f%% of its frames at %d MHz, %.1f%% under higher ceilings (up to %d MHz)", 100 * k16[k SUBSEP m] / kz[k SUBSEP m], m, 100 * h16 / hn, top)
    }
    function held(k,   v) { v = level(k); return (v ~ / MHz$/) ? "ceiling " v : "ceiling level " v }
    END {
      if (n == 0) exit
      for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (jk[ord[j]] > jk[ord[i]]) { t = ord[i]; ord[i] = ord[j]; ord[j] = t }
      print "why frames were late (Android'"'"'s own per-frame times; the app with the most janky frames in each interval, and SystemUI):"
      printf "  %-36s %-11s %7s %7s | of the late: %7s %9s | of all frames: %9s %8s | %7s %9s  %s\n", "app", "ASB state", "frames", "janky", "slow UI", "slow draw", "GPU>=16ms", "GPU>=8ms", "GPU p90", "frame p90", "GPU ceiling"
      shown = 0
      for (i = 1; i <= n && shown < 8; i++) {
        k = ord[i]; if (fr[k] < 120) continue
        split(k, z, SUBSEP)
        printf "  %-36s %-11s %7d %7s | %20s %9s | %24s %8s | %7s %9s  %s\n", z[1], z[2], fr[k], share(jk[k], fr[k]), \
          share(ui[k], jk[k]), share(dr[k], jk[k]), (gn[k] > 0 ? share(g16[k], gn[k]) : "-"), (gn[k] > 0 ? share(g8[k], gn[k]) : "-"), \
          (gw[k] > 0 ? sprintf("%d ms", gp[k] / gw[k] + 0.5) : "-"), (fw[k] > 0 ? sprintf("%d ms", fp[k] / fw[k] + 0.5) : "-"), level(k)
        shown++
        c = cause(k)
        if (c == "gpu_burst") {
          # The clock time of the burst, from the smoothness row written at the same poll.
          if (!jtr) { jtr = 1; while ((getline l < JT) > 0) { if (l ~ /^#/) continue; split(l, jr, "|"); if (jr[2] ~ /T[0-9][0-9]:[0-9][0-9]/) hm[jr[1]] = substr(jr[2], index(jr[2], "T") + 1, 5) }; close(JT) }
          v = verdict(rest[k]); if (v == "") v = "too few late frames for a verdict"
          v = sprintf("one interval%s carried most of the frames with GPU work over a 60 Hz frame (%d of %d); across the other intervals: %s", ((mxe[k] in hm) ? " at " hm[mxe[k]] : ""), mx16[k], g16[k], v)
        } else { v = verdict(c); if (c == "gpu" && (ab = above(k)) != "") v = ab }
        if (v != "") vl = vl sprintf("  %s in %s: %s\n", z[1], z[2], v)
      }
      if (vl != "") printf "%s", vl
      for (i = 1; i <= n; i++) {
        split(ord[i], z, SUBSEP); a = z[1]
        if (a in seen) continue
        seen[a] = 1; cl = ""; cn = 0
        for (j = 1; j <= n; j++) {
          split(ord[j], y, SUBSEP)
          if (y[1] != a || fr[ord[j]] < 300 || gn[ord[j]] <= 0 || y[2] == "mixed") continue
          cl = cl (cl == "" ? "" : ", ") sprintf("%s %s of its frames (%s)", y[2], share(g16[ord[j]], gn[ord[j]]), held(ord[j]))
          cn++
        }
        if (cn >= 2) printf "  %s, GPU work over a 60 Hz frame by ASB state: %s\n", a, cl
      }
      print "  slow UI / slow draw are shares of the late frames (a frame can be late for more than one reason);"
      print "  GPU>=16ms / GPU>=8ms are shares of all frames with GPU timing - Android'"'"'s GPU histogram covers every"
      print "  frame, not only the late ones; a GPU ceiling that held the frames back shows as GPU>=16ms rising"
      print "  in the state with the lower ceiling."
      print ""
    }' "$_jd" 2>/dev/null
}

# "cpu|surface" in whole degrees from the zones this capture resolved (fix141) - the prime
# and performance CPU zones, and sys-therm-6 / board as the governor's surface hotspot
# takes them. An empty field when none of its zones reads. For a governor reading that
# is too old to stand for the moment (deep-idle economy).
lk_direct_temps() {
  _dc=""; _ds=""
  # -1 is the governor's "no surface zone": its digits alone would name thermal_zone1.
  case "${1:-}" in ''|*[!0-9]*) _dsz="" ;; *) _dsz="$1" ;; esac
  for _dz in "${TZ_CPU_PRIME:-}" "${TZ_CPU_PERF:-}"; do
    [ -n "$_dz" ] || continue
    _dr=""; read -r _dr 2>/dev/null < "${LK_THERMAL_BASE:-/sys/class/thermal}/thermal_zone$_dz/temp" || :
    case "$_dr" in ''|*[!0-9]*) continue ;; esac
    [ "$_dr" -ge 1000 ] && _dr=$((_dr / 1000))
    [ -z "$_dc" ] || [ "$_dr" -gt "$_dc" ] && _dc="$_dr"
  done
  if [ -n "$_dsz" ]; then
    _dr=""; read -r _dr 2>/dev/null < "${LK_THERMAL_BASE:-/sys/class/thermal}/thermal_zone$_dsz/temp" || :
    case "$_dr" in ''|*[!0-9]*) _dr="" ;; *) [ "$_dr" -ge 1000 ] && _dr=$((_dr / 1000)) ;; esac
    [ -n "$_dr" ] && [ "$_dr" -gt 0 ] 2>/dev/null && { echo "${_dc}|${_dr}"; return 0; }
  fi
  for _dz in "${TZ_SYSTHERM6:-}" "${TZ_BOARD:-}"; do
    [ -n "$_dz" ] || continue
    _dr=""; read -r _dr 2>/dev/null < "${LK_THERMAL_BASE:-/sys/class/thermal}/thermal_zone$_dz/temp" || :
    case "$_dr" in ''|*[!0-9]*) continue ;; esac
    [ "$_dr" -ge 1000 ] && _dr=$((_dr / 1000))
    [ -z "$_ds" ] || [ "$_dr" -gt "$_ds" ] && _ds="$_dr"
  done
  echo "${_dc}|${_ds}"
}

lk_capture_perf_trace_row() {
  lk_row_time; _e="$LK_TS_E"; _d="$LK_TS_D"
  _tz() {
    LK_RV=""; [ -n "$1" ] || return 0
    lk_rd "/sys/class/thermal/thermal_zone$1/temp"
    # Anything but a number is an empty cell: in the recorder's own shell the arithmetic error ends it.
    case "$LK_RV" in ''|-|?*-*|*[!0-9-]*) LK_RV="" ;; *) LK_RV=$((LK_RV / 1000)) ;; esac
  }
  # socd is a state-of-charge figure on these phones (raw 14-27), not millidegrees, so
  # the generic /1000 turned it into a column of zeros that read like a temperature.
  # Empty when the raw value is not in millidegrees.
  lk_rd "/sys/class/thermal/thermal_zone${TZ_SOCD}/temp"; _socd_raw="$LK_RV"
  if [ -n "$TZ_SOCD" ] && [ -n "$_socd_raw" ] && [ "$_socd_raw" -ge 1000 ] 2>/dev/null; then
    _socd=$((_socd_raw / 1000))
  else
    _socd=""
  fi
  _tz "$TZ_CPU_PRIME"; _prime="$LK_RV"
  _tz "$TZ_CPU_PERF"; _perf="$LK_RV"
  _tz "$TZ_CPULLC"; _cpullc="$LK_RV"
  _tz "$TZ_SHELL_FRONT"; _sf="$LK_RV"
  _tz "$TZ_SHELL_FRAME"; _sfr="$LK_RV"
  _tz "$TZ_SHELL_BACK"; _sb="$LK_RV"
  _tz "$TZ_SYSTHERM6"; _st6="$LK_RV"
  _tz "$TZ_BOARD"; _board="$LK_RV"
  _tz "$TZ_BATTERY"; _btz="$LK_RV"
  lk_rd /sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq; _p0cur="$LK_RV"
  lk_rd /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq; _p0max="$LK_RV"
  # The prime cluster is the LAST policy, not always policy6.
  #
  # policy6 is right on a 6+2 layout (canoe, sun) and does not exist at all on a 4-cluster
  # one (pineapple: policy0/2/5/7). On an OP12 capture every phase reported p6MHz=0, which
  # reads as "the prime cluster never clocked up" when it simply was not being looked at.
  _prime_pol=""
  for _pp in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$_pp" ] && _prime_pol="$_pp"
  done
  [ -n "$_prime_pol" ] || _prime_pol=/sys/devices/system/cpu/cpufreq/policy6
  lk_rd "$_prime_pol/scaling_cur_freq"; _p6cur="$LK_RV"
  lk_rd "$_prime_pol/scaling_max_freq"; _p6max="$LK_RV"
  _gb="$LK_GPU_NOW"
  lk_rd /sys/class/kgsl/kgsl-3d0/gpuclk; _gclk="$LK_RV"
  # The ceiling in force is devfreq/max_freq (where ASB and the governor write it);
  # max_gpuclk can keep the hardware top and showed 1100 MHz under a 484 MHz cap.
  lk_rd /sys/class/kgsl/kgsl-3d0/devfreq/max_freq; _gmax="$LK_RV"
  [ -n "$_gmax" ] || { lk_rd /sys/class/kgsl/kgsl-3d0/max_gpuclk; _gmax="$LK_RV"; }
  lk_rd /sys/class/kgsl/kgsl-3d0/min_gpuclk; _gmin="$LK_RV"
  lk_rd /sys/class/kgsl/kgsl-3d0/devfreq/governor; _ggov="$LK_RV"
  # Fall back to the pwrlevel interface where devfreq is absent.
  #
  # A capture from a pwrlevel-controlled GPU (gpu_devfreq=0 in asbdiag) left two of the
  # four GPU columns empty in all 145 rows: min_gpuclk and the devfreq governor simply do
  # not exist there, and the trace recorded nothing rather than what the device does use.
  # The writer has always known about these paths - only the trace did not.
  # Mark the fallback, because it is not the same quantity.
  #
  # min_gpuclk is a frequency in Hz; min_pwrlevel is an INDEX into the OPP table, counted
  # downward - 17 means a low step, not 17 Hz. Dropping it into a column named gpu_min
  # produced rows reading "min 17, max 1200000000", which invites exactly the wrong
  # conclusion. The "lvl:" prefix makes the row say which one it is.
  [ -n "$_gmin" ] || {
    lk_rd /sys/class/kgsl/kgsl-3d0/min_pwrlevel; _gmin_lvl="$LK_RV"
    [ -n "$_gmin_lvl" ] && _gmin="lvl:$_gmin_lvl"
  }
  [ -n "$_ggov" ] || { [ -e /sys/class/kgsl/kgsl-3d0/max_pwrlevel ] && _ggov="pwrlevel"; }
  lk_rd /sys/class/power_supply/battery/current_now; _bc="$LK_RV"
  lk_rd /sys/class/power_supply/battery/voltage_now; _bv="$LK_RV"
  read -r _l1 _l5 _l15 _rest < /proc/loadavg
  lk_status_fields
  _temp="$LKJ_temp"; _tv="$LKJ_temp_valid"; _ta="$LKJ_temp_age_s"; _tr="$LKJ_temp_invalid_reason"
  _ct="$LKJ_thermal_cpu_type"; _cz="$LKJ_thermal_cpu_zone"; _sz="$LKJ_thermal_skin_zone"
  _surfz="$LKJ_thermal_surface_zone"; _sk="$LKJ_skin_temp"; _surf="$LKJ_surface_hotspot"
  _smax="$LKJ_ses_max_temp"; _ssurfmax="$LKJ_ses_max_surface_temp"; _brd="$LKJ_board_temp"
  _hv="$LKJ_headroom_valid"; _hir="$LKJ_headroom_invalid_reason"; _fb="$LKJ_thermal_cpu_fallback_type"
  echo "${_e}|${_d}|${_socd}|${_prime}|${_perf}|${_cpullc}|${_sf}|${_sfr}|${_sb}|${_st6}|${_board}|${_btz}|${_p0cur}|${_p0max}|${_p6cur}|${_p6max}|${_gb}|${_gclk}|${_gmax}|${_gmin}|${_ggov}|${_bc}|${_bv}|${_l1}|${_l5}|${_l15}|${_temp}|${_tv}|${_ta}|${_tr}|${_ct}|${_cz}|${_sz}|${_surfz}|${_sk}|${_surf}|${_smax}|${_ssurfmax}|${_brd}|${_hv}|${_hir}|${_fb}" >> "$LK_OUT_DIR/perf_trace.txt"
}

# Mobile RX/TX bytes summed over every data link the modem exposes.
#
# The trace used to follow ONE interface, picked once per run (the default route, else the
# rmnet_data* with the most RX at that moment) and cached in an exported variable. The cache
# lived in the recorder's subshell, so the phase ledger never saw it and fell back to
# rmnet_data0; and with a VPN the default route is tun0, so the pick was a guess. A field
# capture (OP12, VPN, LTE) showed 41 GB on the battery trace and 16 GB in the phase table
# for the same six hours. rmnet_ipa*/rmnet_mhi* are the parent transport and carry the same
# bytes again, so they are left out; the sum of the children is the mobile traffic.
# Into LK_F1 (received) and LK_F2 (sent); no process is started for it.
lk_mobile_sum() {
  _mrh=0; _mrl=0; _mth=0; _mtl=0
  for _c in /sys/class/net/rmnet_data* /sys/class/net/ccmni*; do
    [ -d "$_c" ] || continue
    lk_rd "$_c/statistics/rx_bytes"
    case "$LK_RV" in ''|*[!0-9]*|???????????????????*) ;; *)
      lk_num2 "$LK_RV"; _mrh=$(( _mrh + _n2h )); _mrl=$(( _mrl + _n2l ))
      [ "$_mrl" -lt 1000000000 ] || { _mrl=$(( _mrl - 1000000000 )); _mrh=$(( _mrh + 1 )); } ;;
    esac
    lk_rd "$_c/statistics/tx_bytes"
    case "$LK_RV" in ''|*[!0-9]*|???????????????????*) ;; *)
      lk_num2 "$LK_RV"; _mth=$(( _mth + _n2h )); _mtl=$(( _mtl + _n2l ))
      [ "$_mtl" -lt 1000000000 ] || { _mtl=$(( _mtl - 1000000000 )); _mth=$(( _mth + 1 )); } ;;
    esac
  done
  lk_num2_out "$_mrh" "$_mrl"; LK_F1="$LK_RV"
  lk_num2_out "$_mth" "$_mtl"; LK_F2="$LK_RV"
}
lk_mobile_bytes() { lk_mobile_sum; echo "$LK_F1 $LK_F2"; }

lk_capture_battery_trace_row() {
  lk_row_time; _e="$LK_TS_E"; _d="$LK_TS_D"
  lk_rd /sys/class/power_supply/battery/capacity; _bpct="$LK_RV"
  lk_rd /sys/class/power_supply/battery/current_now; _bma="$LK_RV"
  lk_rd /sys/class/power_supply/battery/voltage_now; _bv="$LK_RV"
  lk_rd /sys/class/power_supply/battery/temp; _btmp="$LK_RV"
  # Follow the interface that actually carries traffic. These used to be hard-coded to
  # rmnet_data0 / wlan0, but the modem hands the default route to whichever rmnet_dataN
  # it likes (rmnet_data2 in the field logs) - so the counters tracked an idle interface
  # and reported a few KB of "daily traffic" while the real link was never sampled.
  # Resolved once per run and cached; falls back to the old names if `ip` is missing.
  # NOTE: every logkit entry script runs `set -u`, so these MUST use ${VAR:-} - a bare
  # $VAR on the not-yet-set cache is a fatal "parameter not set" that aborts this whole
  # function before it ever appends a row.
  # Mobile counters are the SUM of every rmnet_data*/ccmni* link (see lk_mobile_bytes);
  # one picked interface missed most of the traffic once the modem moved the route.
  if [ -z "${LK_NET_WLAN_IF:-}" ]; then
    for _c in /sys/class/net/wlan*; do
      [ -d "$_c" ] && { LK_NET_WLAN_IF="${_c##*/}"; break; }
    done
    [ -n "${LK_NET_WLAN_IF:-}" ] || LK_NET_WLAN_IF="wlan0"
    export LK_NET_WLAN_IF
  fi
  lk_rd "/sys/class/net/$LK_NET_WLAN_IF/statistics/rx_bytes"; _wrx="$LK_RV"
  lk_rd "/sys/class/net/$LK_NET_WLAN_IF/statistics/tx_bytes"; _wtx="$LK_RV"
  # V67-test15: no here-document. It needs a temp file, and in the owner's capture of 24.12 the
  # shell stopped getting one: this read kept the counters of 18:18 for two hours. Assigned
  # from the command's output every time, empty when it printed nothing.
  lk_mobile_sum; _rrx="$LK_F1"; _rtx="$LK_F2"
  # An empty cell is said where the capture keeps such things (the recorder defines the
  # helper; the short capture scripts have none), so a gap in the counters has a reason.
  if [ -z "$_rrx" ] || [ -z "$_rtx" ]; then
    type lk_recorder_fault >/dev/null 2>&1 && lk_recorder_fault mobile_bytes_row
  fi
  read -r _l1 _rest < /proc/loadavg
  # The three lines stand among the first twenty, so the loop leaves the rest of the file alone.
  _mfree=""; _swt=""; _swfree=""
  while read -r _mk _mv _mr; do
    case "$_mk" in MemAvailable:) _mfree="$_mv" ;; SwapTotal:) _swt="$_mv" ;; SwapFree:) _swfree="$_mv"; break ;; esac
  done 2>/dev/null < /proc/meminfo || :
  _zram_used=$(( ${_swt:-0} - ${_swfree:-0} ))
  _wakelocks=0
  if [ -r /sys/kernel/debug/wakeup_sources ]; then
    _wakelocks=$(awk 'NR>1 && $7>0 {n++} END{print n+0}' /sys/kernel/debug/wakeup_sources 2>/dev/null)
  fi
  lk_status_fields
  _st="$LKJ_state"; _pr="$LKJ_profile"; _sc="$LKJ_screen"; _temp="$LKJ_temp"; _sk="$LKJ_skin_temp"
  _surf="$LKJ_surface_hotspot"; _brd="$LKJ_board_temp"; _iq="$LKJ_idle_q"; _bd="$LKJ_bat_deep_idle"
  _bl="$LKJ_bat_light_idle"; _bw="$LKJ_bat_wake_cycles"; _hp="$LKJ_headroom_pct"; _hv="$LKJ_headroom_valid"
  _hir="$LKJ_headroom_invalid_reason"; _ct="$LKJ_thermal_cpu_type"; _fb="$LKJ_thermal_cpu_fallback_type"
  _dw="$LKJ_dwell_sec"
  # Stock has no governor and so no status (fix177): profile, screen and both temperatures
  # came out empty, and the owner's 77-minute Stock capture reported "screen on for 0% of the
  # capture" and cpuT 0 / surfT - in every phase while the screen had been on for most of
  # it. Without a governor reading, the row takes them from where the capture itself looks:
  # the profile file, the wakefulness the phase detector read this tick (or the screen-state
  # property), and the zones this capture resolved.
  [ -n "$_pr" ] || _pr="$(cat "${MODDIR:-/data/adb/modules/AutoSystemBoost}/current_profile" 2>/dev/null)"
  if [ -z "$_sc" ]; then
    case "${LK_LAST_SCREEN:-}" in
      Awake) _sc=1 ;;
      Asleep|Dozing) _sc=0 ;;
      *) case "$(getprop debug.tracing.screen_state 2>/dev/null)" in 2|6) _sc=1 ;; 1|3|4) _sc=0 ;; esac ;;
    esac
  fi
  if [ -z "$_temp" ] || [ -z "$_surf" ]; then
    _dtp="$(lk_direct_temps "$LKJ_thermal_surface_zone")"
    _dtc="${_dtp%%\|*}"; _dts=""
    case "$_dtp" in *'|'*) _dts="${_dtp#*\|}" ;; esac
    [ -n "$_temp" ] || _temp="$_dtc"
    [ -n "$_surf" ] || _surf="$_dts"
  fi
  # gpu_busy last, so existing column indices do not move.
  #
  # The trace had no GPU column at all, and an analysis of mine read column 18
  # (bat_wake) as GPU load and drew the wrong conclusion from it. Carrying the real
  # value removes the temptation to infer it from a neighbouring field.
  lk_rd /sys/class/kgsl/kgsl-3d0/gpu_busy_percentage; lk_digits "$LK_RV"; _gpub="$LK_RV"
  echo "${_e}|${_d}|${_st}|${_pr}|${_sc}|${_bpct}|${_bma}|${_bv}|${_btmp}|${_temp}|${_sk}|${_surf}|${_brd}|${_iq}|${_bd}|${_bl}||${_bw}|${_hp}|${_hv}|${_hir}|${_ct}|${_fb}|${_wrx}|${_wtx}|${_rrx}|${_rtx}|${_l1}|${_dw}|${_mfree}|${_swfree}|${_zram_used}|${_wakelocks}|${_gpub:-}" >> "$LK_OUT_DIR/battery_trace.txt"
}

# WAKELOCK / WAKE-SOURCE collection

# One full snapshot of kernel wakeup_sources, written as a timestamped block.
lk_wakelock_kernel_snapshot() {
  _tag="${1:-snap}"
  _src="${LK_WAKEUP_SOURCES:-/sys/kernel/debug/wakeup_sources}"
  [ -r "$_src" ] || { _src=/d/wakeup_sources; [ -r "$_src" ] || { lk_wakelock_class_snapshot "$_tag"; return 0; }; }
  {
    echo "===== wakeup_sources ${_tag} $(date '+%Y-%m-%d %H:%M:%S') ====="
    # header + rows where the source has been active at least once, sorted by
    # the time it actively prevented suspend (most disruptive first).
    awk -v self="$LK_WAKELOCK_NAME" '
      NR==1 { next }
      {
        name=$1;
        if (name==self) next;             # skip our own capture wakelock
        ac=$2+0; as=$6+0; tt=$7+0; pst=$10+0;
        if (ac>0 || as>0 || pst>0)
          printf "%-28s active=%-6d active_since_ms=%-10d total_ms=%-10d prevent_suspend_ms=%-10d\n", name, ac, as, tt, pst
      }
    ' "$_src" 2>/dev/null | sort -t '=' -k5 -rn | head -40
    echo ""
  } >> "$LK_OUT_DIR/wake_sources.txt"
}

# Delta of the top kernel wakeup sources between two snapshots, so we can see
lk_wakelock_kernel_baseline() {
  _src="${LK_WAKEUP_SOURCES:-/sys/kernel/debug/wakeup_sources}"
  [ -r "$_src" ] || { _src=/d/wakeup_sources; [ -r "$_src" ] || _src=""; }
  # Without debugfs the same two columns come from /sys/class/wakeup: twice a capture.
  if [ -n "$_src" ]; then awk 'NR>1{print $1"|"$7"|"$10}' "$_src" 2>/dev/null > "$LK_OUT_DIR/.wl_kernel_base"
  else lk_wk_class_read 2>/dev/null | lk_wk_class_table 2>/dev/null > "$LK_OUT_DIR/.wl_kernel_base"; fi
  [ -s "$LK_OUT_DIR/.wl_kernel_base" ] || rm -f "$LK_OUT_DIR/.wl_kernel_base" 2>/dev/null
  return 0
}
lk_wakelock_kernel_delta() {
  _src="${LK_WAKEUP_SOURCES:-/sys/kernel/debug/wakeup_sources}"
  [ -r "$_src" ] || { _src=/d/wakeup_sources; [ -r "$_src" ] || _src=""; }
  [ -r "$LK_OUT_DIR/.wl_kernel_base" ] || return 0
  if [ -n "$_src" ]; then awk 'NR>1{print $1"|"$7"|"$10}' "$_src" 2>/dev/null > "$LK_OUT_DIR/.wl_kernel_end"
  else lk_wk_class_read 2>/dev/null | lk_wk_class_table 2>/dev/null > "$LK_OUT_DIR/.wl_kernel_end"; fi
  [ -s "$LK_OUT_DIR/.wl_kernel_end" ] || return 0
  {
    echo "===== wakeup_sources DELTA over capture (active time gained) ====="
    echo "# source | d_total_ms | d_prevent_suspend_ms"
    awk -F'|' -v self="$LK_WAKELOCK_NAME" '
      FNR==NR { bt[$1]=$2; bp[$1]=$3; next }
      {
        if ($1==self) next;
        dt=$2-(bt[$1]+0); dp=$3-(bp[$1]+0);
        if (dt>0 || dp>0) printf "%-28s %-12d %-12d\n", $1, dt, dp
      }
    ' "$LK_OUT_DIR/.wl_kernel_base" "$LK_OUT_DIR/.wl_kernel_end" \
      | sort -k3,3rn -k2,2rn | head -30
    echo ""
  } >> "$LK_OUT_DIR/wake_sources.txt"
  rm -f "$LK_OUT_DIR/.wl_kernel_base" "$LK_OUT_DIR/.wl_kernel_end" 2>/dev/null
}

# ── kernel wake sources without debugfs, per screen-off stretch ───────────────────────
#
# This file read the kernel's wake sources only from debugfs. A build that does not expose
# it (an OP15 capture: all 215 wake_live rows "kactive=0|ktop=", no wakeup_sources block at
# all) left nothing that names the source behind a given pause, although /sys/class/wakeup
# holds the same counters and the diagnostic already reads it. The class is read in exactly
# two places a stretch - the first tick that sees the screen off and the first that sees it
# on again - never on the ticks in between: about 300 small directories, one process.

# /sys/class/wakeup raw: "wakeupN/<field>:<value>" lines. One grep for all of it - a source
# can vanish between the listing and the read (timerfd, eventpoll), which grep steps over.
lk_wk_class_read() {
  _wkc="${LK_WAKEUP_CLASS:-/sys/class/wakeup}"
  [ -d "$_wkc" ] || return 1
  ( cd "$_wkc" 2>/dev/null || exit 1
    grep -H '' wakeup*/name wakeup*/active_count wakeup*/event_count wakeup*/wakeup_count \
      wakeup*/total_time_ms wakeup*/active_time_ms wakeup*/prevent_suspend_time_ms 2>/dev/null )
  return 0
}
# stdin: lk_wk_class_read. stdout: "name|total_ms|prevent_suspend_ms|active_count|active_ms",
# sources that share a name summed (the first three columns are the debugfs baseline's).
lk_wk_class_table() {
  awk -v self="${LK_WAKELOCK_NAME:-}" '
    { i = index($0, ":"); j = index($0, "/"); if (!i || !j || j > i) next
      id = substr($0, 1, j - 1); f = substr($0, j + 1, i - j - 1); v = substr($0, i + 1)
      if (f == "name") nm[id] = v; else x[id, f] = v + 0 }
    END {
      for (id in nm) { n = nm[id]; if (n == "" || n == self) continue; gsub(/[|\t ]/, "_", n); s[n] = 1
        t[n] += x[id, "total_time_ms"]; p[n] += x[id, "prevent_suspend_time_ms"]
        c[n] += x[id, "active_count"]; a[n] += x[id, "active_time_ms"] }
      for (n in s) printf "%s|%d|%d|%d|%d\n", n, t[n], p[n], c[n], a[n]
    }'
}
# The wake_sources.txt block where debugfs is absent - at the ends of a capture only. The
# phase-boundary and 15-minute snapshots would read the class while the phone should sleep;
# every screen-off stretch is bracketed by lk_wake_stretch_tick instead.
lk_wakelock_class_snapshot() {
  case "${1:-snap}" in phase:*|periodic) return 0 ;; esac
  _wcs="$(lk_wk_class_read 2>/dev/null | lk_wk_class_table 2>/dev/null)"
  [ -n "$_wcs" ] || return 0
  {
    echo "===== wakeup_sources ${1:-snap} $(date '+%Y-%m-%d %H:%M:%S') ====="
    echo "# from /sys/class/wakeup (debugfs is not exposed); by total active time"
    printf '%s\n' "$_wcs" | awk -F'|' '$4 > 0 || $5 > 0 || $3 > 0 {
      printf "%-28s active=%-6d active_since_ms=%-10d total_ms=%-10d prevent_suspend_ms=%-10d\n", $1, $4, $5, $2, $3 }' \
      | sort -t '=' -k4 -rn | head -40
    echo ""
  } >> "$LK_OUT_DIR/wake_sources.txt"
}

# Successful and failed suspends so far (builtin reads; empty where the node is missing).
lk_suspend_counts() {
  LK_SS_OK=""; LK_SS_FAIL=""
  _ssd="${ASB_LKS_SUSP:-/sys/power/suspend_stats}"
  [ -r "$_ssd/success" ] && { read -r LK_SS_OK 2>/dev/null < "$_ssd/success" || :; }
  [ -r "$_ssd/fail" ] && { read -r LK_SS_FAIL 2>/dev/null < "$_ssd/fail" || :; }
  case "$LK_SS_OK" in ''|*[!0-9]*) LK_SS_OK="" ;; esac
  case "$LK_SS_FAIL" in ''|*[!0-9]*) LK_SS_FAIL="" ;; esac
}
# LK_STRETCH_POWER = charger | battery | unknown, from the gauge's status (builtin read).
lk_stretch_power() {
  _lsp=""
  _lsp_f="${LK_BAT_DIR:-${ASB_LK_BATTERY_DIR:-/sys/class/power_supply/battery}}/status"
  [ -r "$_lsp_f" ] && { read -r _lsp 2>/dev/null < "$_lsp_f" || :; }
  # "Not charging" is a charger holding the level at a limit, not a phone on its battery.
  case "$_lsp" in Charging|Full|Not\ charging) LK_STRETCH_POWER=charger ;; '') LK_STRETCH_POWER=unknown ;; *) LK_STRETCH_POWER=battery ;; esac
}
# Why the phone last resumed, where the kernel says (wakeup_reasons): one R row per screen-off
# tick. Builtins only - this runs on every tick of a night.
LK_Q200='????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????????'
lk_resume_reason_row() {
  _rrf="${LK_RESUME_REASON_NODE:-/sys/kernel/wakeup_reasons/last_resume_reason}"
  [ -r "$_rrf" ] || return 0
  _rr=""; _rrn=0
  while [ "$_rrn" -lt 4 ] && IFS= read -r _rrl; do
    [ -n "$_rrl" ] || continue
    _rr="${_rr:+$_rr; }$_rrl"; _rrn=$((_rrn + 1))
  done 2>/dev/null < "$_rrf"
  [ -n "$_rr" ] || return 0
  _rrc="${_rr#$LK_Q200}"; [ "$_rrc" != "$_rr" ] && _rr="${_rr%"$_rrc"}"
  echo "R	${1:-0}	$_rr" 2>/dev/null >> "$LK_OUT_DIR/wake_kernel_delta.tsv" || :
}
lk_wake_delta_header() {
  [ -s "$LK_OUT_DIR/wake_kernel_delta.tsv" ] && return 0
  {
    echo "# kernel wake sources per screen-off stretch: /sys/class/wakeup read at the first tick that saw the screen off and at the first that saw it on again"
    echo "# S	off_epoch	on_epoch	dur_s	suspend_ok	suspend_fail	end	power	sources_changed"
    echo "# W	off_epoch	source	d_wakeup_count	d_event_count	d_active_count	d_total_ms	d_prevent_suspend_ms   (up to 24 a stretch, longest active first)"
    echo "# R	epoch	last_resume_reason at a screen-off tick"
  } 2>/dev/null > "$LK_OUT_DIR/wake_kernel_delta.tsv" || :
}
LK_WKS_OFF=0
# Once per tick, after the phase is known. $1 = now.
lk_wake_stretch_tick() {
  [ -n "${LK_OUT_DIR:-}" ] || return 0
  case "${LK_LAST_SCREEN:-}" in
    Asleep|Dozing)
      if [ "${LK_WKS_OFF:-0}" = 0 ]; then
        LK_WKS_OFF="${1:-0}"
        lk_wake_delta_header
        if [ -d "${LK_WAKEUP_CLASS:-/sys/class/wakeup}" ]; then lk_wk_class_read 2>/dev/null > "$LK_OUT_DIR/.wks_off"
        else : 2>/dev/null > "$LK_OUT_DIR/.wks_off"; fi
        lk_suspend_counts; LK_WKS_OK="$LK_SS_OK"; LK_WKS_FAIL="$LK_SS_FAIL"
        lk_stretch_power; LK_WKS_POWER="$LK_STRETCH_POWER"
      fi
      lk_resume_reason_row "${1:-0}" ;;
    '') : ;;
    *) [ "${LK_WKS_OFF:-0}" = 0 ] || lk_wake_stretch_close "${1:-0}" screen_on ;;
  esac
  return 0
}
# How many app processes are frozen (freezer_trace.tsv). asbdiag counts them with the screen on,
# when the least is frozen; a cached-apps freezer earns its keep in the dark. One row an hour for
# each display state, a dark one only after ten minutes of darkness: before that it still shows
# the phone in use. The same three signals as asbdiag: cgroup.freeze of the process, of its uid,
# and "frozen 1" in cgroup.events. $1 = now.
LK_FRZ_ON=0; LK_FRZ_OFF=0
lk_freezer_row() {
  [ -n "${LK_OUT_DIR:-}" ] || return 0
  case "${LK_LAST_SCREEN:-}" in
    Asleep|Dozing)
      [ "${LK_WKS_OFF:-0}" != 0 ] && [ $(( ${1:-0} - LK_WKS_OFF )) -ge "${LK_FREEZER_DARK_S:-600}" ] || return 0
      [ $(( ${1:-0} - LK_FRZ_OFF )) -ge "${LK_FREEZER_ROW_S:-3600}" ] || return 0
      LK_FRZ_OFF="${1:-0}"; _fzr_s=off ;;
    ''|unknown) return 0 ;;
    *)
      [ $(( ${1:-0} - LK_FRZ_ON )) -ge "${LK_FREEZER_ROW_S:-3600}" ] || return 0
      LK_FRZ_ON="${1:-0}"; _fzr_s=on ;;
  esac
  for _fzr_r in ${ASB_LK_FREEZER_ROOTS:-/sys/fs/cgroup /sys/fs/cgroup/apps}; do
    _fzr_o="$(grep -H '[01]' "$_fzr_r"/uid_*/cgroup.freeze "$_fzr_r"/uid_*/pid_*/cgroup.freeze "$_fzr_r"/uid_*/pid_*/cgroup.events 2>/dev/null | awk -F: '
      { d = $1; sub(/\/[^\/]*$/, "", d) }
      d !~ /\/pid_[^\/]*$/ { if ($2 == "1") U[d] = 1; next }
      { P[d] = 1 }
      $1 ~ /cgroup\.freeze$/ && $2 == "1" { F[d] = 1 }
      $2 == "frozen 1" { E[d] = 1 }
      END { for (d in P) { u = d; sub(/\/pid_[^\/]*$/, "", u); r++
          if (d in F) f++; if (u in U) q++; if (d in E) e++
          if ((d in F) || (u in U) || (d in E)) n++ }
        if (r) printf "%d\t%d\t%d\t%d\t%d", r, n, f, q, e }')"
    [ -n "$_fzr_o" ] || continue
    [ -s "$LK_OUT_DIR/freezer_trace.tsv" ] || printf '#epoch\tscreen\tprocesses\tfrozen\tby_process\tby_uid\tby_events\n' > "$LK_OUT_DIR/freezer_trace.tsv" 2>/dev/null
    printf '%s\t%s\t%s\n' "${1:-0}" "$_fzr_s" "$_fzr_o" >> "$LK_OUT_DIR/freezer_trace.tsv" 2>/dev/null
    return 0
  done
  return 0
}
# $1 = now, $2 = why the stretch ends here (screen_on | epoch_close | stop).
lk_wake_stretch_close() {
  _wsc_off="${LK_WKS_OFF:-0}"
  [ "$_wsc_off" != 0 ] || return 0
  LK_WKS_OFF=0
  _wsc_now="${1:-0}"; _wsc_why="${2:-screen_on}"
  _wsc_dur=$(( _wsc_now - _wsc_off )); [ "$_wsc_dur" -ge 0 ] || _wsc_dur=0
  lk_suspend_counts
  _wsc_ok="-"; _wsc_fail="-"
  [ -n "$LK_SS_OK" ] && [ -n "${LK_WKS_OK:-}" ] && [ "$LK_SS_OK" -ge "$LK_WKS_OK" ] && _wsc_ok=$(( LK_SS_OK - LK_WKS_OK ))
  [ -n "$LK_SS_FAIL" ] && [ -n "${LK_WKS_FAIL:-}" ] && [ "$LK_SS_FAIL" -ge "$LK_WKS_FAIL" ] && _wsc_fail=$(( LK_SS_FAIL - LK_WKS_FAIL ))
  lk_stretch_power; _wsc_pw="$LK_STRETCH_POWER"
  [ "$_wsc_pw" = "${LK_WKS_POWER:-$_wsc_pw}" ] || _wsc_pw=mixed
  lk_wake_delta_header
  _wsc_s="S	$_wsc_off	$_wsc_now	$_wsc_dur	$_wsc_ok	$_wsc_fail	$_wsc_why	$_wsc_pw"
  _wsc_done=0
  if [ -s "$LK_OUT_DIR/.wks_off" ]; then
    lk_wk_class_read 2>/dev/null > "$LK_OUT_DIR/.wks_on"
    if [ -s "$LK_OUT_DIR/.wks_on" ]; then
      # A source keeps its wakeupN id while it is registered; an id seen under another name
      # (or not at all) at the start is a source registered inside the stretch.
      awk -v A="$LK_OUT_DIR/.wks_off" -v S="$_wsc_s" -v OFF="$_wsc_off" '
        { i = index($0, ":"); j = index($0, "/"); if (!i || !j || j > i) next
          id = substr($0, 1, j - 1); f = substr($0, j + 1, i - j - 1); v = substr($0, i + 1)
          if (FILENAME == A) { if (f == "name") an[id] = v; else a[id, f] = v + 0 }
          else { if (f == "name") bn[id] = v; else b[id, f] = v + 0 } }
        function d(id, f, same,   x) { x = b[id, f] - (same ? a[id, f] : 0); return x < 0 ? b[id, f] : x }
        END {
          for (id in bn) {
            n = bn[id]; if (n == "") continue
            gsub(/[\t|]/, "_", n); same = (id in an) && an[id] == bn[id]
            w[n] += d(id, "wakeup_count", same); e[n] += d(id, "event_count", same); c[n] += d(id, "active_count", same)
            t[n] += d(id, "total_time_ms", same); p[n] += d(id, "prevent_suspend_time_ms", same); nm[n] = 1
          }
          for (n in nm) if (w[n] || e[n] || c[n] || t[n] || p[n]) ch++
          printf "%s\t%d\n", S, ch
          for (k = 1; k <= 24; k++) {
            m = ""
            for (n in nm) if (!(n in out) && (w[n] || e[n] || c[n] || t[n] || p[n]) && (m == "" || t[n] > t[m] || (t[n] == t[m] && (w[n] > w[m] || (w[n] == w[m] && n < m))))) m = n
            if (m == "") break
            out[m] = 1
            printf "W\t%s\t%s\t%d\t%d\t%d\t%d\t%d\n", OFF, m, w[m], e[m], c[m], t[m], p[m]
          }
        }' "$LK_OUT_DIR/.wks_off" "$LK_OUT_DIR/.wks_on" >> "$LK_OUT_DIR/wake_kernel_delta.tsv" 2>/dev/null && _wsc_done=1
    fi
    : 2>/dev/null > "$LK_OUT_DIR/.wks_on"
  fi
  [ "$_wsc_done" = 1 ] || echo "$_wsc_s	-" 2>/dev/null >> "$LK_OUT_DIR/wake_kernel_delta.tsv" || :
  : 2>/dev/null > "$LK_OUT_DIR/.wks_off"
  # The last stretch, for the post-night snapshot. A long stretch whose snapshot is still due
  # is not replaced by a glance and a short pause after it: the snapshot is about the night.
  # Nor by a shorter long one: the alarm is dismissed, the screen goes dark again before the
  # snapshot's half minute and the phone lies 35 minutes more - the snapshot then described
  # those 35 minutes and the night of seven hours was only a row in the delta table. Of two
  # stretches waiting for one snapshot the longer one is kept.
  if [ "$_wsc_dur" -ge "${LK_POSTNIGHT_MIN_S:-1800}" ]; then
    if [ "${LK_PN_DUE:-0}" = 1 ] && [ "$_wsc_dur" -lt $(( ${LK_PN_ON:-0} - ${LK_PN_OFF:-0} )) ]; then
      return 0
    fi
    LK_PN_DUE=1
  elif [ "${LK_PN_DUE:-0}" = 1 ]; then
    return 0
  fi
  LK_PN_OFF="$_wsc_off"; LK_PN_ON="$_wsc_now"; LK_PN_OK="$_wsc_ok"; LK_PN_FAIL="$_wsc_fail"; LK_PN_POWER="$_wsc_pw"
  return 0
}

# ── the night's evidence, before it is lost ───────────────────────────────────────────
#
# The recorder lost exactly the night it is there to explain: binder collectors wait while
# the screen is off, the next snapshot waits for the hourly mark, and an update restarts the
# recorder first. A 13R night at one resume every 17 s ended with the last batterystats and
# network snapshots taken an hour and a half before it began, and the Wi-Fi chip's counter
# back at zero in the next epoch. So: one snapshot after a screen-off stretch of 30 minutes
# or more - half a minute after the screen came on, not on the tick of the unlock itself -
# one before an epoch closes, and one at a stop that caught such a stretch without its
# snapshot. Report only: no lever reads it.
#  1. the Wi-Fi chip's wake counters (the line the hourly network snapshot keeps), also
#     appended to network_trace.txt so the stretch is one interval between two snapshots;
#  2. what resumed the SoC, counted inside the stretch from the batterystats history;
#  3. who the waking packets were for: `dumpsys connmetrics` WakeupStats / WakeupEvent, where
#     the ROM marks wakeup packets. Kept: interface, uid, protocol, ports, counts. Dropped:
#     every address (MAC and IP) and the event times.
LK_PN_DUE=0
# Once per tick. $1 = now, $2 = 1 when this tick already ran the report or the hourly snapshot.
lk_postnight_tick() {
  [ "${LK_PN_DUE:-0}" = 1 ] || return 0
  case "${LK_LAST_SCREEN:-}" in Asleep|Dozing|'') return 0 ;; esac
  [ "${2:-0}" = 1 ] && return 0
  [ $(( ${1:-0} - ${LK_WOKE_AT:-0} )) -ge "${LK_POSTNIGHT_WAIT_S:-30}" ] || return 0
  LK_PN_DUE=0
  # A phone that rests half an hour at a time all day is not a night every time: one an hour.
  [ $(( ${1:-0} - ${LK_PN_LAST:-0} )) -ge "${LK_POSTNIGHT_GAP_S:-3600}" ] || return 0
  LK_PN_LAST="${1:-0}"
  lk_postnight_snapshot wake
  return 0
}
lk_postnight_epoch_close() {
  _pec="$(date +%s 2>/dev/null)"
  case "$_pec" in ''|*[!0-9]*) return 0 ;; esac
  lk_wake_stretch_close "$_pec" epoch_close
  LK_PN_DUE=0
  lk_postnight_snapshot epoch_close
  return 0
}
# A stop: the open stretch gets its row, and a long stretch that has no snapshot yet (the
# capture stopped in the dark, or within the half minute after the unlock) gets one. A stop
# with nothing pending takes none - finalize reads batterystats and the network anyway.
lk_postnight_finalize() {
  _pnf="$(date +%s 2>/dev/null)"
  case "$_pnf" in ''|*[!0-9]*) return 0 ;; esac
  lk_wake_stretch_close "$_pnf" stop
  [ "${LK_PN_DUE:-0}" = 1 ] || return 0
  LK_PN_DUE=0
  lk_postnight_snapshot stop
  return 0
}
# stdin: dumpsys connmetrics. stdout: wakeup_stats / wakeup_event rows, numbers only.
lk_connmetrics_wakeups() {
  awk -v MAP="${LK_OUT_DIR:-.}/uid_map.txt" '
    function tok(s, re) { return match(s, re) ? substr(s, RSTART, RLENGTH) : "" }
    function val(s, re,   v) { v = tok(s, re); sub(/^[^0-9-]*/, "", v); return v }
    BEGIN { while ((getline l < MAP) > 0) { split(l, a, " "); if (a[1] ~ /^[0-9]+$/) pk[a[1]] = a[2] } }
    /WakeupStats[(]/ {
      l = $0; sub(/.*WakeupStats[(]/, "", l); m = split(l, f, ", ")
      ifc = f[1]; gsub(/[^A-Za-z0-9_.-]/, "", ifc); o = "iface=" (ifc == "" ? "?" : ifc)
      for (i = 2; i <= m; i++) {
        g = f[i]; sub(/[)].*$/, "", g)
        if (g ~ /^[0-9]+s$/) o = o " dur_s=" (g + 0)
        else if (g ~ /^total: [0-9]+$/) o = o " total=" val(g, ": [0-9]+")
        else if (g ~ /^root: [0-9]+$/) o = o " root=" val(g, ": [0-9]+")
        else if (g ~ /^system: [0-9]+$/) o = o " system=" val(g, ": [0-9]+")
        else if (g ~ /^apps: [0-9]+$/) o = o " apps=" val(g, ": [0-9]+")
        else if (g ~ /^non-apps: [0-9]+$/) o = o " non_apps=" val(g, ": [0-9]+")
        else if (g ~ /^no uid: [0-9]+$/) o = o " no_uid=" val(g, ": [0-9]+")
        else if (g ~ /^l2 unicast\/multicast\/broadcast: [0-9]+\/[0-9]+\/[0-9]+$/) {
          sub(/^[^:]*: /, "", g); split(g, q, "/"); o = o " l2_unicast=" q[1] " l2_multicast=" q[2] " l2_broadcast=" q[3] }
        else if (g ~ /^ipNxtHdr [0-9]+: [0-9]+$/) { split(g, q, /[ :]+/); o = o " proto_" q[2] "=" q[3] }
      }
      print "wakeup_stats: " o; ns++; next
    }
    /WakeupEvent[(]/ {
      l = $0; sub(/.*WakeupEvent[(]/, "", l); m = split(l, f, ", ")
      ifc = f[2]; gsub(/[^A-Za-z0-9_.-]/, "", ifc)
      u = val(l, "uid: -?[0-9]+"); pr = val(l, "ipNxtHdr=[0-9]+"); sp = val(l, "srcPort=[0-9]+"); dp = val(l, "dstPort=[0-9]+")
      k = (ifc == "" ? "?" : ifc) " " (u == "" ? "-" : u) " " (pr == "" ? "-" : pr) " " (sp == "" ? "-" : sp)
      cn[k]++; ne++
      if (!((k, dp) in ds)) { ds[k, dp] = 1; nd[k]++; ld[k] = dp }
      next
    }
    END {
      if (!NR) { print "wakeup_stats: none (connmetrics gave nothing)"; exit }
      if (!ns && !ne) { print "wakeup_stats: none (no wakeup packet marks on this ROM, or nothing marked yet)"; exit }
      printf "wakeup_events: %d in the buffer (Android keeps the last 1024)\n", ne
      for (i = 1; i <= 12; i++) {
        b = ""
        for (k in cn) if (!(k in out) && (b == "" || cn[k] > cn[b] || (cn[k] == cn[b] && k < b))) b = k
        if (b == "") break
        out[b] = 1; split(b, z, " ")
        app = (z[2] in pk) ? pk[z[2]] : (z[2] == "-" ? "-" : (z[2] + 0 < 0 ? "none" : (z[2] + 0 < 10000 ? "system" : "?")))
        printf "wakeup_event: n=%d iface=%s uid=%s app=%s proto=%s src_port=%s dst_port=%s\n", cn[b], z[1], z[2], app, z[3], z[4], (nd[b] == 1 ? (ld[b] == "" ? "-" : ld[b]) : "various(" nd[b] ")")
      }
    }' 2>/dev/null
}
# $1 = wake | epoch_close | stop.
lk_postnight_snapshot() {
  [ -n "${LK_OUT_DIR:-}" ] && [ -d "$LK_OUT_DIR" ] || return 0
  lk_have_dumpsys || return 0
  _pn_iso="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  _pn_dur=""
  case "${LK_PN_OFF:-}" in ''|*[!0-9]*) : ;; *) case "${LK_PN_ON:-}" in ''|*[!0-9]*) : ;; *) _pn_dur=$(( LK_PN_ON - LK_PN_OFF )) ;; esac ;; esac
  _pn_wf="$(lk_dumpsys_file wifi)"; _pn_wl=""
  [ -n "$_pn_wf" ] && { _pn_wl="$(lk_wifi_wake "$_pn_wf")"; rm -f "$_pn_wf" 2>/dev/null; }
  [ -n "$_pn_wl" ] && { echo "===== NETWORK [postnight] $_pn_iso ====="; printf '%s\n' "$_pn_wl"; echo ""; } >> "$LK_OUT_DIR/network_trace.txt" 2>/dev/null
  {
    echo "===== POSTNIGHT [${1:-wake}] $_pn_iso ====="
    if [ -n "$_pn_dur" ]; then
      echo "stretch: off_epoch=$LK_PN_OFF on_epoch=$LK_PN_ON off_s=$_pn_dur suspend_ok=${LK_PN_OK:--} suspend_fail=${LK_PN_FAIL:--} power=${LK_PN_POWER:-unknown}"
    else
      echo "stretch: none"
    fi
    if [ -n "$_pn_wl" ]; then printf '%s\n' "$_pn_wl"; else echo "  wifi_wake: not printed (Wi-Fi off, or this ROM has no counter)"; fi
    # What resumed the SoC, inside the stretch where the history carries absolute stamps.
    _pn_a=""; _pn_b=""
    if [ -n "$_pn_dur" ] && [ "$_pn_dur" -ge "${LK_POSTNIGHT_MIN_S:-1800}" ]; then
      _pn_a="$(date -d "@$LK_PN_OFF" '+%m-%d %H:%M:%S' 2>/dev/null)"; _pn_b="$(date -d "@$LK_PN_ON" '+%m-%d %H:%M:%S' 2>/dev/null)"
      case "$_pn_a/$_pn_b" in [0-1][0-9]-[0-3][0-9]\ [0-2][0-9]:[0-5][0-9]:[0-6][0-9]/[0-1][0-9]-[0-3][0-9]\ [0-2][0-9]:[0-5][0-9]:[0-6][0-9]) : ;; *) _pn_a=""; _pn_b="" ;; esac
    fi
    _pn_bf="$(lk_dumpsys_file batterystats)"
    if [ -n "$_pn_bf" ]; then
      awk -v A="$_pn_a" -v B="$_pn_b" '
        index($0, "wake_reason=") {
          if (!match($0, /wake_reason=[0-9]*:"[^"]+"/)) next
          r = substr($0, RSTART, RLENGTH); sub(/^[^"]*"/, "", r); sub(/"$/, "", r)
          all[r]++; na++
          if (A != "" && $1 ~ /^[0-9][0-9]-[0-9][0-9]$/ && $2 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) {
            k = $1 " " substr($2, 1, 8)
            if ((A <= B) ? (k >= A && k <= B) : (k >= A || k <= B)) { win[r]++; nw++ }
          }
        }
        END {
          if (nw) { printf "wake_reason: window=stretch n=%d\n", nw; for (r in win) c[r] = win[r] }
          else { printf "wake_reason: window=history n=%d\n", na; for (r in all) c[r] = all[r] }
          for (i = 1; i <= 12; i++) {
            b = ""
            for (r in c) if (!(r in out) && (b == "" || c[r] > c[b] || (c[r] == c[b] && r < b))) b = r
            if (b == "") break
            out[b] = 1; printf "  x%-5d \"%s\"\n", c[b], substr(b, 1, 120)
          }
        }' "$_pn_bf" 2>/dev/null
      rm -f "$_pn_bf" 2>/dev/null
    else
      echo "wake_reason: batterystats gave nothing"
    fi
    # Straight into the parser, never through a file: the dump carries the addresses this
    # snapshot drops, and a file in the capture folder would be sent with the logs if the
    # recorder were stopped between the dump and its removal.
    lk_dumpsys connmetrics 2>/dev/null | lk_connmetrics_wakeups
    echo ""
  } >> "$LK_OUT_DIR/night_wakes.txt" 2>/dev/null || :
  return 0
}

# The "top jobs" block of wake_sources.txt, as a ranking. It was the first 15 history lines
# that matched "jobscheduler" - file order, no window: a closed epoch's block held lines from
# the epoch before it, and a job restarting every 20 s had to be rebuilt by hand from
# wake_live.txt. Built from the +job/-job pairs of the batterystats history: per uid and tag
# the runs, the summed run time and the longest run, only the part of each run that falls
# inside the capture window, sorted by run time. $1 = the batterystats dump.
#  * the window needs the history's absolute stamps ("MM-DD HH:MM:SS.mmm"); a release that
#    prints relative ones ("+1h2m3s4ms") is ranked over its whole history and the block says so;
#  * "restart loop": five or more runs under 30 s, each starting within two minutes of the
#    one before; "over 5 min": a run that long is a job running to the scheduler's limit.
lk_wakelock_top_jobs() {
  _tj_raw="${1:-}"
  [ -r "$_tj_raw" ] || { echo "# --- top jobs (no batterystats history read) ---"; return 0; }
  _tj_t0="${LK_START_EPOCH:-}"
  case "$_tj_t0" in ''|*[!0-9]*) _tj_t0="$(cat "$LK_OUT_DIR/.capture_start_epoch" 2>/dev/null | tr -dc '0-9')" ;; esac
  _tj_w=""
  case "$_tj_t0" in ''|*[!0-9]*) : ;; *) _tj_w="$(date -d "@$_tj_t0" '+%m-%d %H:%M:%S' 2>/dev/null)" ;; esac
  case "$_tj_w" in [0-1][0-9]-[0-3][0-9]\ [0-2][0-9]:[0-5][0-9]:[0-6][0-9]) : ;; *) _tj_w="" ;; esac
  awk -v W="$_tj_w" -v MAP="$LK_OUT_DIR/uid_map.txt" '
    function tod(s,   a) { split(s, a, ":"); return a[1] * 3600 + a[2] * 60 + a[3] }
    function rel(s,   t) {
      t = 0
      if (match(s, /[0-9]+d/)) t += substr(s, RSTART, RLENGTH - 1) * 86400
      if (match(s, /[0-9]+h/)) t += substr(s, RSTART, RLENGTH - 1) * 3600
      if (match(s, /[0-9]+m[0-9]/)) t += substr(s, RSTART, RLENGTH - 2) * 60
      if (match(s, /[0-9]+s/)) t += substr(s, RSTART, RLENGTH - 1)
      if (match(s, /[0-9]+ms/)) t += substr(s, RSTART, RLENGTH - 2) / 1000
      return t
    }
    function span(a, b,   d) { d = b - a; if (ABS && d < 0) d += 86400; return d }
    function dur(v) { return sprintf("%dm %02ds", int(v / 60), int(v % 60)) }
    function close_run(k, t, inw,   d, g) {
      d = span(st[k], t)
      if (d < 0 || d > 86400) { delete st[k]; return }
      # A run that began before the window counts from the window start on.
      if (ABS && W != "" && !sw[k]) { if (!inw) { delete st[k]; return }; g = span(wt, t); if (g < d) d = g }
      if (!(k in runs)) nj++
      runs[k]++; tot[k] += d; if (d > mx[k]) mx[k] = d
      if (d >= 300) lng[k]++
      if (d < 30) {
        ch[k] = (k in le && span(le[k], st[k]) <= 120) ? ch[k] + 1 : 1
        if (ch[k] > mch[k]) mch[k] = ch[k]
      } else ch[k] = 0
      le[k] = t; delete st[k]; n++
    }
    BEGIN {
      while ((getline l < MAP) > 0) { split(l, a, " "); if (a[1] ~ /^[0-9]+$/) pk[a[1]] = a[2] }
      if (W != "") { wmo = substr(W, 1, 2) + 0; wt = tod(substr(W, 7)) }
    }
    {
      if ($1 ~ /^[0-9][0-9]-[0-9][0-9]$/ && $2 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) {
        ABS = 1; t = tod($2); inw = 1
        if (W != "") { mk = (substr($1, 1, 2) - wmo + 12) % 12; if (mk > 6 || (mk == 0 && ($1 " " substr($2, 1, 8)) < W)) inw = 0 }
      } else if (!ABS && $1 ~ /^([+][0-9][0-9dhms]*|0)$/ && $2 ~ /^[(][0-9]+[)]$/) { t = rel($1); inw = 1 }
      else next
      last = t; seen = 1
      # A boot ends every job without a stop record.
      if ($0 ~ / (START|SHUTDOWN)$/) { split("", st); next }
      if (!match($0, /[+-]job=[^:" ]+:"[^"]*"/)) next
      ev = substr($0, RSTART, RLENGTH); sg = substr(ev, 1, 1); k = substr(ev, 6)
      if (sg == "+") { st[k] = t; sw[k] = inw; next }
      if (k in st) close_run(k, t, inw)
    }
    END {
      if (!seen) { print "# --- top jobs (no batterystats history in this dump) ---"; exit }
      # Still running when the dump was taken: counted up to the last history record.
      for (k in st) oq[++no] = k
      for (i = 1; i <= no; i++) { opn[oq[i]] = 1; close_run(oq[i], last, 1) }
      if (!ABS) print "# --- top jobs (by run time; this release stamps its history relative to its start, so the whole history is ranked, not the capture window) ---"
      else if (W == "") print "# --- top jobs (by run time; capture start unknown, so the whole history is ranked) ---"
      else print "# --- top jobs (by run time inside the capture window, from " W ") ---"
      if (!n) { print "no job ran"; exit }
      printf "# %d runs of %d jobs; run time, runs, longest run, uid (app), job\n", n, nj
      for (i = 1; i <= 15; i++) {
        b = ""
        for (k in runs) if (!(k in out) && (b == "" || tot[k] > tot[b] || (tot[k] == tot[b] && (runs[k] > runs[b] || (runs[k] == runs[b] && k < b))))) b = k
        if (b == "") break
        out[b] = 1
        u = b; sub(/:".*/, "", u); tag = b; sub(/^[^:]*:"/, "", tag); sub(/"$/, "", tag)
        id = u; if (u ~ /^u[0-9]+a[0-9]+$/) { split(u, z, "a"); id = 10000 + z[2] }
        f = ""
        if (mch[b] >= 5) f = f sprintf("  [restart loop: %d runs under 30 s back to back]", mch[b])
        if (lng[b]) f = f sprintf("  [over 5 min: %d]", lng[b])
        if (b in opn) f = f "  [still running]"
        printf "%8s  %4d runs, longest %7s  %s (%s)  %s%s\n", dur(tot[b]), runs[b], dur(mx[b]), u, (id in pk) ? pk[id] : (id + 0 < 10000 ? "system" : "?"), substr(tag, 1, 160), f
      }
    }' "$_tj_raw" 2>/dev/null
}

# Android-side wakelock + alarm attribution via batterystats/dumpsys. This is
# the per-APP view (the kernel sources above are per-driver) and — crucially —
# it works with NO debugfs access, which is the common case on OP15 where
# /sys/kernel/debug/wakeup_sources isn't readable. Call _reset at the start and
# _dump at the end so the window is just the capture.
# Resetting is OFF by default (ASB_LK_BSTATS_RESET=1 brings it back).
#
# The capture used to run `dumpsys batterystats --reset` at the start and again every hour.
# That is not a read-only act: it wipes the phone's own battery history - the per-app usage
# Android shows in Settings - for the whole capture, every hour. It also emptied the window
# ASB's own wakelock watcher reads ("since the last unplug"), so during a night capture,
# exactly when that watcher matters, it saw at most the last hour; one report's TOP APPS
# section came out empty for that reason. Instead, the per-app totals are recorded at the
# start and the report shows the difference: the capture window, without touching anything.
LK_BSTATS_RESET="${ASB_LK_BSTATS_RESET:-0}"

# Per-uid partial-wakelock seconds from a raw batterystats dump: "uid secs top_tag".
# The longest of each tag's lines counts (the same tag appears per-process and in totals).
lk_bstats_uid_totals() {
  grep -E '^[[:space:]]*Wake lock u[0-9]+a[0-9]+ ' "$1" 2>/dev/null | grep -ivE "${LK_WAKELOCK_NAME:-__none__}" | awk '
    function dur(s,  n, t, i, v, tot) {
      tot = 0; n = split(s, t, " ")
      for (i = 1; i <= n; i++) { v = t[i]
        if (v ~ /^\(/) break
        if (v ~ /^[0-9]+d$/) tot += (v + 0) * 86400
        else if (v ~ /^[0-9]+h$/) tot += (v + 0) * 3600
        else if (v ~ /^[0-9]+m$/) tot += (v + 0) * 60
        else if (v ~ /^[0-9]+s$/) tot += v + 0 }
      return tot }
    { u = $3; sub(/^u/, "", u); split(u, p, "a"); uid = p[1] * 100000 + 10000 + p[2]
      x = $0; sub(/^[ \t]*Wake lock [^ ]+ /, "", x)
      if (!match(x, /: [0-9]/)) next
      tag = substr(x, 1, RSTART - 1); d = dur(substr(x, RSTART + 2))
      k = uid SUBSEP tag; if (d > best[k]) best[k] = d }
    END { for (k in best) { split(k, q, SUBSEP); sum[q[1]] += best[k]; if (best[k] > top[q[1]]) { top[q[1]] = best[k]; tt[q[1]] = q[2] } }
          for (u in sum) printf "%d %d %s\n", u, sum[u], tt[u] }'
}

# 0 when the capture ran on battery (fix140): no charging row, and the level fell by 2 points
# or more. batterystats counts no wakelock on the charger, and on the OP15 the status node
# reads "Unknown" while discharging, so a missing charge row alone is not proof - a phone
# held at a charge limit could read the same. The level falling is.
lk_capture_on_battery() {
  [ -f "$LK_OUT_DIR/charge_trace.txt" ] || return 1
  [ "$(wc -l < "$LK_OUT_DIR/charge_trace.txt" 2>/dev/null)" -le 1 ] 2>/dev/null || return 1
  awk -F'|' 'NR == 1 { for (i = 1; i <= NF; i++) if ($i == "bat_pct") c = i; next }
             c && $c ~ /^[0-9]+$/ { if (f == "") f = $c; l = $c }
             END { exit !(c && f != "" && f - l >= 2) }' "$LK_OUT_DIR/battery_trace.txt" 2>/dev/null
}

# Minutes of screen-off time in this capture, from display_trace.txt (fix142). A gap with the
# screen off at both ends counts whole (the recorder samples sparsely at night, 15-30 min
# apart); a gap that ends with the screen on counts three minutes at most.
lk_screen_off_min() {
  awk -F'|' 'NR == 1 { next }
    { if (pe > 0 && ps == "0") { g = $1 - pe; if (g > 0) t += ($4 == "0") ? (g > 10800 ? 10800 : g) : (g > 180 ? 180 : g) }
      pe = $1 + 0; ps = $4 }
    END { printf "%d\n", t / 60 }' "$LK_OUT_DIR/display_trace.txt" 2>/dev/null || echo 0
}

lk_wakelock_batterystats_reset() {
  lk_have lk_dumpsys || return 0
  if [ "$LK_BSTATS_RESET" = 1 ]; then
    lk_dumpsys batterystats --reset >/dev/null 2>&1 || true
    # record when the window opened so the report can show elapsed
    date +%s > "$LK_OUT_DIR/.bstats_reset_epoch" 2>/dev/null || true
    rm -f "$LK_OUT_DIR/.wl_uid_base" 2>/dev/null
    return 0
  fi
  # Baseline once, at the start; the hourly call has nothing to do.
  [ -f "$LK_OUT_DIR/.wl_uid_base" ] && return 0
  lk_dumpsys batterystats 2>/dev/null > "$LK_OUT_DIR/.bstats_base_raw.txt" || return 0
  lk_bstats_uid_totals "$LK_OUT_DIR/.bstats_base_raw.txt" > "$LK_OUT_DIR/.wl_uid_base" 2>/dev/null
  rm -f "$LK_OUT_DIR/.bstats_base_raw.txt" 2>/dev/null
  date +%s > "$LK_OUT_DIR/.bstats_base_epoch" 2>/dev/null || true
}

# Capture the raw batterystats once to a file, then parse several distinct
# sections out of that single snapshot (cheaper than calling dumpsys repeatedly
# and keeps all views time-consistent).
lk_wakelock_batterystats_dump() {
  lk_have lk_dumpsys || return 0
  _raw="$LK_OUT_DIR/.bstats_raw.txt"
  lk_dumpsys batterystats 2>/dev/null > "$_raw" || return 0
  _self="$LK_WAKELOCK_NAME"
  {
    echo "===== batterystats wakelock/alarm attribution $(date '+%Y-%m-%d %H:%M:%S') ====="
    if [ -r "$LK_OUT_DIR/.bstats_reset_epoch" ]; then
      _re=$(cat "$LK_OUT_DIR/.bstats_reset_epoch" 2>/dev/null)
      _now=$(date +%s)
      echo "# window: $(( (_now - _re) / 60 )) min since reset"
    else
      echo "# window: Android's own (since the last unplug/charge) - batterystats is not reset by the capture"
    fi
    echo ""

    # 1) Partial wakelocks held by apps (the "Wake lock <name> realtime" lines).
    #    These carry the total time each app held a partial wakelock during the
    #    window — the single best signal for "what kept the CPU awake".
    echo "# --- partial wakelocks (app-held, by realtime) ---"
    grep -iE "Wake lock|Wakelock" "$_raw" 2>/dev/null \
      | grep -ivE "$_self" \
      | sed 's/^[[:space:]]*//' \
      | grep -iE "realtime|[0-9]+m[0-9]+s|[0-9]+s [0-9]" \
      | head -30
    echo ""

    # 1b) Wi-Fi multicast by app (fix179). The total above read 3 h 49 min on a CPH2769 whose
    #     screen-off stretches were awake half the time, and nothing named the holder: the
    #     watcher sees only who holds the lock at the moment it looks. batterystats keeps the
    #     per-uid figure under each uid's block ("  u0a123:" ... "WiFi Multicast Wakelock").
    #     Matched loosely - the exact wording varies by release - and named through the
    #     capture's uid map; nothing printed means this build keeps no per-uid figure.
    echo "# --- Wi-Fi multicast by app (since the last unplug) ---"
    awk -v MAP="$LK_OUT_DIR/uid_map.txt" '
      BEGIN { while ((getline l < MAP) > 0) { split(l, a, " "); if (a[1] ~ /^[0-9]+$/) pk[a[1]] = a[2] } }
      /^  (u[0-9]+[ai][0-9]+|[0-9]+):[[:space:]]*$/ { u = $1; sub(/:$/, "", u); next }
      u != "" && /[Mm]ulticast/ && /[Ww]ake ?lock/ && !/Total/ {
        n = u
        if (u ~ /^u[0-9]+a[0-9]+$/) { split(u, b, "a"); n = 10000 + b[2] }
        line = $0; sub(/^[[:space:]]+/, "", line)
        printf "%s (%s): %s\n", u, (n in pk) ? pk[n] : (n + 0 < 10000 ? "system" : "?"), substr(line, 1, 120)
      }' "$_raw" 2>/dev/null | head -8
    echo ""

    # 2) Alarms / scheduled wakeups (the *walarm* and "wakeup" lines). High
    #    wakeup counts = an app polling on a timer; a frequent offender for
    #    standby drain.
    echo "# --- alarm wakeups (by count) ---"
    grep -iE "\*walarm\*|Alarm [0-9]|wakeups|: [0-9]+ wakeup" "$_raw" 2>/dev/null \
      | sed 's/^[[:space:]]*//' \
      | head -25
    echo ""

    # 3) Top "Estimated power use" by UID if present (newer OOS includes a
    #    computed mAh breakdown — directly names the heaviest apps).
    echo "# --- estimated power use (mAh, if reported) ---"
    awk '/Estimated power use/{f=1} f{print} /^$/{if(f)c++; if(c>=2)f=0}' "$_raw" 2>/dev/null \
      | grep -iE "uid|mah|screen|cpu|wifi|cell|gps|[0-9]+\.[0-9]+" \
      | grep -iv "$_self" \
      | head -25
    echo ""

    # 4) Job scheduler activity (background jobs that wake the device), ranked.
    lk_wakelock_top_jobs "$_raw"
    echo ""
  } >> "$LK_OUT_DIR/wake_sources.txt"

  # Build a compact, ranked ACTIONABLE report from the same snapshot so the user
  # (and we) don't have to wade through the raw dump.
  lk_wakelock_emit_report "$_raw"
  rm -f "$_raw" 2>/dev/null || true
}

# ── who held a screen-off phase awake, inside that phase (fix143) ──────────────────────
#
# phase_wakeholders.txt printed batterystats' running totals under each phase - "15m 2s" of
# PowerManagerService under a two-minute gap - with a header saying they were not the
# phase's. Capture 26147 had idle phases at 47-64% awake and the file named no culprit for
# any of them. Steps, not totals:
#  * apps: batterystats' per-app partial wakelock timers run only on battery with the screen
#    off, so between two screen-off phase closes a screen-on phase adds nothing - the step is
#    the time held in the later screen-off stretch;
#  * kernel sources run all the time: /sys/class/wakeup is read when the phase opens and
#    again when it closes.

# stdin: dumpsys batterystats. stdout: "uid<TAB>tag<TAB>ms" per "Wake lock <uid> <tag>: <time>".
# $1 (optional): a file for Android's own Doze totals out of the same dump - "battery_ms light_ms
# light_n deep_ms deep_n". The "Idle mode" times are taken, not "Device ... idling": the latter
# keep counting light Doze through the deep one. Android prints no line for a total of zero, so
# with a time on battery in the dump a missing line is a zero; without it nothing is written.
lk_wh_app_parse() {
  awk -v D="${1:-}" '
    function ms(s,   n, i, t, v) {
      n = split(s, t, " "); v = 0
      for (i = 1; i <= n; i++) {
        if (t[i] ~ /^[0-9]+ms$/) v += t[i] + 0
        else if (t[i] ~ /^[0-9]+s$/) v += (t[i] + 0) * 1000
        else if (t[i] ~ /^[0-9]+m$/) v += (t[i] + 0) * 60000
        else if (t[i] ~ /^[0-9]+h$/) v += (t[i] + 0) * 3600000
        else if (t[i] ~ /^[0-9]+d$/) v += (t[i] + 0) * 86400000
        else break
      }
      return v
    }
    function times(s) { return match(s, / [0-9]+x( |$)/) ? substr(s, RSTART + 1, RLENGTH) + 0 : 0 }
    { sub(/^[ \t]+/, "") }
    /^Time on battery: / { bat = ms(substr($0, 18)); hb = 1; next }
    /^Idle mode light time: / { li = ms(substr($0, 23)); ln = times($0); next }
    /^Idle mode full time: / { dp = ms(substr($0, 22)); dn = times($0); next }
    /^Wake lock (u[0-9]+a?[0-9]+|[0-9]+) / && / realtime/ {
      if (!match($0, /: ([0-9]+[dhms] )*[0-9]+ms /)) next
      head = substr($0, 11, RSTART - 11)
      sp = index(head, " "); if (sp < 2) next
      k = substr(head, 1, sp - 1) "\t" substr(head, sp + 1)
      v[k] += ms(substr($0, RSTART + 2, RLENGTH - 3))
    }
    END { for (k in v) printf "%s\t%d\n", k, v[k]
      if (D != "" && hb) printf "%.0f %.0f %d %.0f %d\n", bat, li, ln, dp, dn > D }'
}

# $1 earlier, $2 later Doze totals (as above), $3 the phase's seconds. stdout: "light_ms deep_ms
# light_n deep_n" gained in between, "- - - -" when that cannot be this phase's own: no earlier
# reading, totals that went back (Android resets them on a full charge) or a step longer than
# the phase.
lk_doze_step() {
  [ -s "$1" ] && [ -s "$2" ] || { echo "- - - -"; return 0; }
  awk -v s="${3:-0}" 'NR == FNR { for (i = 1; i <= 5; i++) o[i] = $i; next }
    { for (i = 1; i <= 5; i++) { d[i] = $i - o[i]; if (d[i] < 0) bad = 1 }
      if (d[2] + d[4] > s * 1000 + 60000) bad = 1
      if (bad) print "- - - -"; else printf "%.0f %.0f %d %d\n", d[2], d[4], d[3], d[5] }' "$1" "$2"
}

# The Doze lines of the report, from doze_trace.tsv.
lk_emit_doze() {
  [ -s "$LK_OUT_DIR/doze_trace.tsv" ] || return 0
  awk -F'\t' '
    /^#/ { next }
    $4 !~ /^[0-9]+$/ || $3 + 0 <= 0 { na++; next }
    { n++; s += $3; l += $4; d += $5; if ($5 + 0 > 0) dn++; else if ($4 + 0 > 0) ln++ }
    function min(ms) { return sprintf("%d min", ms / 60000 + 0.5) }
    END {
      if (!n && !na) exit
      print "Doze by Android'"'"'s own counters (light = network and jobs held back, deep = alarms too):"
      if (!n) { print "  no screen-off stretch with a reading at both ends"; exit }
      printf "  light %s (%.0f%%), deep %s (%.0f%%) of %s with the screen off in %d stretches; deep Doze reached in %d, light only in %d\n", \
        min(l), l / s / 10, min(d), d / s / 10, min(s * 1000), n, dn, ln
      if (na) printf "  %d stretch(es) without a figure: the first of the capture, or the counters were reset\n", na
    }' "$LK_OUT_DIR/doze_trace.tsv" 2>/dev/null
}

# stdout: "name<TAB>total_ms" for every kernel wakeup source, same names summed - the
# capture's own lock (asb_logkit_<pid>) left out. Nothing (and 1) without /sys/class/wakeup.
lk_wh_kernel_snap() {
  _whc="${LK_WAKEUP_CLASS:-/sys/class/wakeup}"
  [ -d "$_whc" ] || return 1
  awk 'FNR == 1 { d = FILENAME
      if (sub(/\/name$/, "", d)) nm[d] = $0
      else if (sub(/\/total_time_ms$/, "", d)) tt[d] = $0 + 0 }
    END { for (d in nm) if (d in tt) s[nm[d]] += tt[d]
      for (k in s) if (k !~ /^asb_logkit/) printf "%s\t%d\n", k, s[k] }' "$_whc"/wakeup*/name "$_whc"/wakeup*/total_time_ms 2>/dev/null
}

# $1 earlier, $2 later snapshot (key fields, then ms last), $3 how many. stdout: "ms<TAB>key",
# biggest step first. A counter that went backwards was reset (an unplug): its whole value is new.
lk_wh_delta() {
  [ -s "$1" ] && [ -s "$2" ] || return 0
  awk -F'\t' 'NR == FNR { k = $0; sub(/\t[^\t]*$/, "", k); b[k] = $NF; next }
    { k = $0; sub(/\t[^\t]*$/, "", k); d = $NF - b[k]; if (d < 0) d = $NF + 0
      if (d >= 1000) printf "%d\t%s\n", d, k }' "$1" "$2" | sort -rn | head -"${3:-3}"
}

# ms -> "2m 05s"
lk_wh_fmt() { awk -v v="${1:-0}" 'BEGIN { printf "%dm %02ds", int(v / 60000), int((v % 60000) / 1000) }'; }

# Parse the raw batterystats into a ranked offenders report. Pure text parsing,
# no jq/python dependency. The goal: name the top wakelock holders and alarm
# sources with numbers, so an ASB prop/standby change can target a real culprit.
# The recorder's own wakelock (asb_logkit_<pid>) is left out of every ranking above - it is the
# measurement, not a culprit - but it is not free, and leaving it out silently hid its cost:
# field log 16729's asbdiag listed asb_logkit_16729 at 3 m 28 s among the top kernel holders
# while the capture's reports never mentioned it. One line says what it cost: the time the
# recorder held it (its own accounting, recorder_overhead.env, BOOTTIME) and the ticks, plus
# the kernel's total for asb_logkit_* sources where /sys/class/wakeup is readable.
lk_recorder_overhead_line() {
  _ro_f="$LK_OUT_DIR/recorder_overhead.env"
  _ro_k="$(awk 'FNR == 1 { d = FILENAME
        if (sub(/\/name$/, "", d)) nm[d] = $0
        else if (sub(/\/total_time_ms$/, "", d)) tt[d] = $0 + 0 }
      END { for (d in nm) if ((d in tt) && nm[d] ~ /^asb_logkit/) { s += tt[d]; n++ }
            if (n) printf "%d", s }' "${LK_WAKEUP_CLASS:-/sys/class/wakeup}"/wakeup*/name "${LK_WAKEUP_CLASS:-/sys/class/wakeup}"/wakeup*/total_time_ms 2>/dev/null)"
  if [ ! -s "$_ro_f" ] && [ -z "$_ro_k" ]; then
    echo "recorder overhead: not measured (no recorder_overhead.env and no readable /sys/class/wakeup)"
    return 0
  fi
  _ro_in="$_ro_f"; [ -s "$_ro_f" ] || _ro_in=/dev/null
  awk -F= -v k="$_ro_k" '
    function dur(cs,   s) { s = int(cs / 100); return (s >= 60) ? sprintf("%d min %02d s", s / 60, s % 60) : sprintf("%d.%d s", s, int(cs % 100 / 10)) }
    { v[$1] = $2 }
    END {
      if (v["ticks"] != "" && v["node"] == "absent")
        printf "recorder overhead: no wakelock taken (/sys/power/wake_lock not writable) over %d ticks\n", v["ticks"] + 0
      else if (v["ticks"] != "") {
        printf "recorder overhead: own wakelock %s held %s over %d ticks", (v["wakelock"] != "" ? v["wakelock"] : "asb_logkit"), dur(v["held_cs"] + 0), v["ticks"] + 0
        printf " (screen off: %d ticks, %s held, ", v["screen_off_ticks"] + 0, dur(v["screen_off_held_cs"] + 0)
        # A capture written before these two were counted has neither line.
        if (v["off_cpu_cs"] != "") printf "%s of CPU, %d power/audio dumps made; ", dur(v["off_cpu_cs"] + 0), v["off_dumps"] + 0
        else printf "CPU and dumps not counted; "
        printf "%d settings rows, reports and snapshots left for screen-on)", v["deferred"] + 0
        print ""
      }
      if (k != "") printf "recorder overhead: kernel wakeup source asb_logkit_* total %s this boot (/sys/class/wakeup)\n", dur(k / 10)
      print "  (the recorder'"'"'s own lock is listed here and left out of the holder rankings)"
    }' "$_ro_in" 2>/dev/null
}

lk_wakelock_emit_report() {
  _raw="$1"
  [ -r "$_raw" ] || return 0
  _self="$LK_WAKELOCK_NAME"
  _out="$LK_OUT_DIR/_wakelock_report.txt"
  {
    echo "==================================================================="
    echo " WAKELOCK / WAKEUP REPORT (Android batterystats) — $(date '+%F %T')"
    echo "==================================================================="
    echo ""
    echo "Source: lk_dumpsys batterystats (works without kernel debugfs)."
    echo "This names the apps/components that kept the device awake during the"
    echo "capture window, so ASB standby tuning can target a real offender."
    lk_recorder_overhead_line
    echo ""

    # By app, by held time. The tag ranking below counts how often a name appears, and
    # tags like *launch* or *alarm* do not say whose they were. batterystats prints the
    # owner as u<user>a<app> on every partial wakelock line, so the uid - and from it the
    # package - is right there; summed per uid with real durations ("4m 4s 955ms", spaces
    # included), this answers "which app kept the CPU up" directly.
    _wl_map="$LK_OUT_DIR/.uid_package_map.tsv"
    lk_bstats_uid_totals "$_raw" > "$LK_OUT_DIR/.wl_uid_now" 2>/dev/null
    _wl_moved=""; _wl_h=0
    if [ -s "$LK_OUT_DIR/.wl_uid_base" ] || [ -f "$LK_OUT_DIR/.bstats_base_epoch" ]; then
      echo "----- TOP APPS BY HELD WAKELOCK TIME (per uid, during this capture) -----"
      # Difference against the start. A uid whose total went DOWN was reset by Android
      # itself (unplug after a charge resets batterystats) - its current total is then
      # all inside the capture.
      awk 'FILENAME == ARGV[1] { b[$1] = $2; next }
           { d = $2 - (b[$1] + 0); if (d < 0) d = $2; if (d >= 5) printf "%d %d %s\n", d, $1, $3 }' \
        "$LK_OUT_DIR/.wl_uid_base" "$LK_OUT_DIR/.wl_uid_now" 2>/dev/null \
        | sort -rn | head -10 > "$LK_OUT_DIR/.wl_apps.tmp" 2>/dev/null
      # Every uid's difference, kept for the full-day report (fix140): it checks them
      # against the live power-manager samples. "uid seconds", 0 included.
      awk 'FILENAME == ARGV[1] { b[$1] = $2; next }
           { d = $2 - (b[$1] + 0); if (d < 0) d = $2; printf "%d %d\n", $1, d }' \
        "$LK_OUT_DIR/.wl_uid_base" "$LK_OUT_DIR/.wl_uid_now" > "$LK_OUT_DIR/.wl_uid_delta" 2>/dev/null
      _wl_moved="$(awk '$2 > 0 { m++ } END { print m + 0 }' "$LK_OUT_DIR/.wl_uid_delta" 2>/dev/null)"
      _wl_t0="$(cat "$LK_OUT_DIR/.bstats_base_epoch" 2>/dev/null)"; _wl_h=0
      [ -n "$_wl_t0" ] && _wl_h=$(( ($(date +%s) - _wl_t0) / 3600 )) 2>/dev/null
    else
      echo "----- TOP APPS BY HELD WAKELOCK TIME (per uid, since the last batterystats reset) -----"
      awk '$2 >= 5 { printf "%d %d %s\n", $2, $1, $3 }' "$LK_OUT_DIR/.wl_uid_now" 2>/dev/null \
        | sort -rn | head -10 > "$LK_OUT_DIR/.wl_apps.tmp" 2>/dev/null
    fi
    rm -f "$LK_OUT_DIR/.wl_uid_now" 2>/dev/null
    # Capture 2830: "no app held a partial wakelock for 5 s or more" over 9.5 hours in which
    # the live samples saw YouTube's AudioMix held for 20 minutes at a stretch. Not one app's
    # total had moved - nor the kernel wakelock totals: batterystats was not updating them.
    # On a phone in use for hours some app always adds time, so all-zero is the stall, not a
    # quiet phone; saying "no app" there sent the reader away from the real holders.
    if [ ! -s "$LK_OUT_DIR/.wl_apps.tmp" ]; then
      # Not while charging: batterystats does not count wakelocks on the charger at all, so
      # an all-zero window there is expected.
      # fix142: batterystats charges partial wakelocks only with the screen off, so an
      # all-zero window says something only after real screen-off time - an hour of it.
      if [ "${_wl_moved:-1}" = 0 ] && [ "${_wl_h:-0}" -ge 2 ] 2>/dev/null \
         && [ -s "$LK_OUT_DIR/.wl_uid_base" ] && [ -s "$LK_OUT_DIR/.wl_uid_delta" ] \
         && lk_capture_on_battery && [ "$(lk_screen_off_min)" -ge 60 ] 2>/dev/null; then
        echo "  not one app's total moved in ${_wl_h} h of capture - batterystats did not update its per-app"
        echo "  wakelock time in this window (Settings > Battery usage reads the same counters). That is"
        echo "  not \"no holder\": the full-day report's LIVE WAKELOCK HOLDERS (power-manager samples) is the"
        echo "  per-app view for this capture."
      else
        echo "  (no app held a partial wakelock for 5 s or more in this window)"
      fi
    fi
    cat "$LK_OUT_DIR/.wl_apps.tmp" 2>/dev/null | while read -r _ws _wu _wt; do
          _wp="$(awk -F'|' -v u="$_wu" '$1 == u { print $2; exit }' "$_wl_map" 2>/dev/null)"
          printf '  %4dm %02ds  %-45s top tag: %s\n' $((_ws / 60)) $((_ws % 60)) "${_wp:-uid $_wu}" "$_wt"
        done
    rm -f "$LK_OUT_DIR/.wl_apps.tmp" 2>/dev/null
    echo ""
    echo "----- TOP PARTIAL WAKELOCK HOLDERS -----"
    echo "(app/component held a partial wakelock = CPU couldn't fully sleep)"
    # OxygenOS batterystats lists these two ways depending on section/build:
    #   (a) "Wake lock <owner> <name>: <dur> realtime"  (dur present)
    #   (b) "Wake lock <owner/name> realtime"           (no dur on this build)
    # and the history stream uses "+wake_lock=<uid>:\"<name>\"". We rank by
    # whichever signal exists: duration if present, else how many times the
    # wakelock appears (a proxy for how often it was taken). Either way the
    # capture's own wakelock is excluded.
    {
      # form (a): lines with an explicit duration before "realtime"
      # Read wake_sources.txt too, not only the batterystats dump.
      #
      # On this ROM the durations live there - "Kernel Wake lock oplus_shaking_lock: 6s
      # 382ms (18 times)" - while the batterystats section carries names without them. The
      # report therefore fell through to ranking by occurrence count, and a count is the
      # wrong question: eight brief grabs cost less than one long hold, and the list put
      # them at the top.
      cat "$_raw" "$LK_OUT_DIR/wake_sources.txt" 2>/dev/null \
        | grep -iE "Wake lock" \
        | grep -ivE "$_self" \
        | awk '
          {
            line=$0;
            # Accept spaces between units - batterystats prints "1m 19s 829ms".
            #
            # The patterns required h/m/s adjacent, so "1m 19s" matched only the trailing
            # "19s" and ranked at 19 seconds instead of 79. PowerManagerService, the largest
            # holder in a field capture, dropped off the list entirely that way.
            if (match(line,/[0-9]+h[ ]?[0-9]+m[ ]?[0-9]+s/)||match(line,/[0-9]+m[ ]?[0-9]+s/)||match(line,/[0-9]+s[0-9]+ms/)) {
              t=substr(line,RSTART,RLENGTH); tmp=t; h=0;m=0;s=0;
              if(match(tmp,/[0-9]+h/))h=substr(tmp,RSTART,RLENGTH-1)+0;
              if(match(tmp,/[0-9]+m/))m=substr(tmp,RSTART,RLENGTH-1)+0;
              if(match(tmp,/[0-9]+s/))s=substr(tmp,RSTART,RLENGTH-1)+0;
              secs=h*3600+m*60+s;
              # owner = strip leading "Wake lock " and trailing ": ... realtime"
              o=line; sub(/^.*Wake lock[[:space:]]*/,"",o); sub(/:.*$/,"",o);
              if(secs>0) printf "DUR|%08d|%s\n", secs, o;
            }
          }'
      # form (b)+history: count occurrences by wakelock name when no duration
      { grep -oiE "Wake lock [^:]+ realtime" "$_raw" 2>/dev/null | sed 's/^Wake lock //;s/ realtime$//';
        grep -oE '\+wake_lock=[0-9a-z]+:"[^"]+"' "$_raw" 2>/dev/null | sed 's/.*"//;s/"$//'; } \
        | grep -ivE "$_self" \
        | sed 's/^[[:space:]]*//' | grep -vE '^$' \
        | sort | uniq -c | sort -rn \
        | awk '$1>0 {n=$1; $1=""; sub(/^ /,""); printf "CNT|%08d|%s\n", n, $0}'
    } | sort -t'|' -k1,1 -k2,2rn | awk -F'|' '
        $1=="DUR" {printf "  %6ds held  %s\n", $2+0, $3; d++; next}
        $1=="CNT" && d<3 {printf "  x%-4d taken  %s\n", $2+0, $3}
      ' | head -18
    echo ""

    echo "----- TOP ALARM / WAKEUP SOURCES -----"
    echo "(scheduled wakeups = something polling on an RTC timer)"
    # Real format on this build: history lines carrying *walarm*:<name>. Count
    # by alarm name. Also surface the kernel wake_reason tokens (what actually
    # pulled the SoC out of suspend).
    #
    # Acquisitions only (fix143). The pattern took every "*walarm*:" in the dump: the release
    # of the same lock ("-wake_lock=...") counted it twice, and the per-app summary lines
    # ("*walarm*:*job.deadline*: 1 times") came out as separate alarms called "...: 0 times"
    # and "...: 1 times" with a count that was the number of apps listing them (capture 26147).
    echo "(each = an alarm that took a wakelock while no other app held one; batterystats history, Android's own window)"
    grep -oE '\+wake_lock=[^:" ]*:"\*walarm\*:[^"]+"' "$_raw" 2>/dev/null \
      | sed 's/^[^"]*"//; s/"$//' \
      | sort | uniq -c | sort -rn | head -15 \
      | awk '{n=$1; $1=""; sub(/^ /,""); printf "  x%-4d  %s\n", n+0, $0}'
    echo ""
    echo "  -- kernel wake_reason (what resumed the SoC) --"
    grep -oE 'wake_reason=[0-9]*:"[^"]+"' "$_raw" 2>/dev/null \
      | sed 's/wake_reason=[0-9]*://' \
      | sort | uniq -c | sort -rn | head -8 \
      | awk '{n=$1; $1=""; sub(/^ /,""); printf "  x%-4d  %s\n", n+0, $0}'
    # Name the subsystem behind the commonest tokens. "291 hs_uart_wakeup" topped a
    # CPH2769 capture at x406 and reads like a module fault; it is the Bluetooth chip
    # waking the SoC (a paired watch was connected), which no CPU tweak can change.
    grep -oE 'wake_reason=[0-9]*:"[^"]+"' "$_raw" 2>/dev/null | sed 's/wake_reason=[0-9]*://' \
      | awk '
          /hs_uart|bt_host_wake|bluetooth|btfmslim/ { s["Bluetooth chip (watch / headset / BLE traffic)"]++; next }
          /IPA_|[0-9] ipa"?$|qrtr|rmnet|smp2p-modem|modem|mpss/ { s["modem / mobile data"]++; next }
          # qcom_rx_wakelock: the Qualcomm Wi-Fi driver (qcacld) holds it for a received packet.
          /wlan|cnss|WLAN|wcnss|qcom_rx_wakelock/     { s["Wi-Fi chip"]++; next }
          /alarmtimer|rtc/                            { s["RTC alarm"]++; next }
          /pwrkey|gpio_keys|touch|fts_|goodix/        { s["button / touch"]++; next }
          /usb|charger|battery|pmic.*chg/             { s["USB / charger"]++; next }
        END { for (k in s) if (s[k] >= 5) printf "%d\t%s\n", s[k], k }' \
      | sort -rn | head -5 \
      | awk -F'\t' 'NR==1 {print "  (by subsystem)"} {printf "  x%-4d  = %s\n", $1, $2}'
    # Separate the devices that REFUSED to suspend from the ones that woke us.
    #
    # "Abort: Device 0000:01:00.0 failed to suspend: error -11" sits in the list above
    # looking like one more wake source, and it is not: a wake source did its job and let
    # go, while a suspend failure means the phone never went down at all. The second is
    # strictly worse - the whole suspend attempt is wasted - and it points at a driver
    # rather than at anything a battery module can restrict.
    #
    # Worth its own line because the response differs: a busy wake source is a candidate
    # for a standby bucket, a suspend failure is a bug report for the ROM.
    # History events only (fix143), like the wake reasons above: the summary section repeats
    # the reason with its own total ("...error -16: 40s 561ms (17 times) realtime") and that
    # line was listed as one more device.
    _sf="$(grep -oE 'wake_reason=[0-9]*:"Abort: Device [^"]*failed to suspend[^"]*"' "$_raw" 2>/dev/null \
           | sed 's/^[^"]*"//; s/"$//' | sort | uniq -c | sort -rn | head -4)"
    if [ -n "$_sf" ]; then
      echo "  -- devices that REFUSED to suspend (not wake sources) --"
      printf '%s\n' "$_sf" \
        | awk '{n=$1; $1=""; sub(/^ /,""); printf "  x%-4d  %s\n", n+0, $0}'
      # alarmtimer is not a driver fault (fix143). The kernel's alarmtimer refuses suspend
      # with -EBUSY (-16) when the next wake-up alarm is due within two seconds - going down
      # only to be woken again costs more. Capture 26147: each of these sat on the same
      # history line as "*walarm*:...aod.HIDE_TIME" or "*walarm*:com.sec.swpedometer".
      if printf '%s\n' "$_sf" | grep -q 'alarmtimer'; then
        echo "  (alarmtimer -16: a wake-up alarm was due within 2 s, so the kernel did not suspend -"
        echo "   the alarms listed above cause it; fewer frequent alarms, fewer of these)"
      fi
      if printf '%s\n' "$_sf" | grep -qv 'alarmtimer'; then
        echo "  (other devices: driver-level - the suspend attempt failed outright, and no"
        echo "   standby or wakelock policy can change that)"
      fi
    fi
    echo ""

    echo "----- HOW TO READ -----"
    echo "* A named third-party package high in either list that you don't need"
    echo "  in the background is a candidate for a standby-bucket / wakelock"
    echo "  restriction."
    echo "* AOD (systemui.aod.*) and location (activity-detection, GnssLocation,"
    echo "  NetworkLocationScanner) alarms are common standby drains — they're"
    echo "  user-facing features, so weigh battery vs the feature before cutting."
    echo "* Cross-check timestamps against phase_timeline.txt — wakeups during"
    echo "  'sleep'/'idle' phases are the ones that actually cost standby battery."
  } > "$_out.part" && mv -f "$_out.part" "$_out"   # whole or the previous one (fix142)
}

# Build a local UID→package cache once for a voluntary debug capture. The governor never
# reads it; it is only used to make an AudioMix WorkSource actionable in a user-supplied log.
lk_audio_wakelock_attribution_init() {
  _map="$LK_OUT_DIR/.uid_package_map.tsv"
  true > "$_map" 2>/dev/null || return 0
  { cmd package list packages -U 2>/dev/null || pm list packages -U 2>/dev/null; } \
    | sed -n 's/^package:\([^ ]*\).* uid:\([0-9][0-9]*\).*$/\2|\1/p' \
    | sort -u > "$_map" 2>/dev/null || true
  [ "${LK_RESUME:-0}" = 1 ] && [ -s "$LK_OUT_DIR/audio_wakelock_attribution.tsv" ] && return 0
  {
    echo "# AudioMix attribution — voluntary debug capture only"
    echo "# epoch|iso_time|worksource_uid|package|power_manager_hold"
  } > "$LK_OUT_DIR/audio_wakelock_attribution.tsv" 2>/dev/null || true
}

lk_audio_wakelock_package_for_uid() {
  _uid="$1"
  case "$_uid" in ''|*[!0-9]*) echo "unresolved"; return 0 ;; esac
  _map="$LK_OUT_DIR/.uid_package_map.tsv"
  _pkg=$(awk -F'|' -v u="$_uid" '$1==u { if (out) out=out ","; out=out $2 } END { print out }' "$_map" 2>/dev/null | cut -c1-180)
  [ -n "$_pkg" ] && echo "$_pkg" || echo "unresolved"
}

lk_audio_wakelock_live_row() {
  _hold="$1" _epoch="${2:-$(date +%s)}"
  case "$_hold" in *AudioMix*) : ;; *) return 0 ;; esac
  lk_row_time '%Y-%m-%dT%H:%M:%S'; _iso="$LK_TS_D"
  # Only the AudioMix lock itself (fix179). $1 is up to three held locks joined with ';', and
  # every WorkSource in the whole string was credited to AudioMix: capture 30423 listed
  # ru.vk.store with 95 "AudioMix" samples and ru.yandex.weatherplugin with 13, from their
  # WorkManager job locks held beside it - the store was never playing anything.
  _amix=""; _ami="$_hold;"
  while [ -n "$_ami" ]; do
    case "${_ami%%;*}" in *AudioMix*) _amix="$_amix${_amix:+$LK_EOL}${_ami%%;*}" ;; esac
    _ami="${_ami#*;}"
  done
  [ -n "$_amix" ] || return 0
  # Android 16 emits `WorkSource{ chains=WorkChain{(10658), (1041)}}`.
  # The former double-escaped pattern looked for literal backslashes and silently fell
  # back to `-`, even though the voluntary UID→package map already contained the app.
  # Also accept the compact `WorkSource{10658}` representation from older dumpsys builds.
  # The lock of one playback carries the same work source from tick to tick: its uids and their
  # packages are looked up once, an unresolved one again.
  _amk="${_amix#*WorkSource}"
  case "$_amix" in *"$LK_EOL"*) _amk="" ;; *WorkSource*) ;; *) _amk="" ;; esac
  if [ -n "$_amk" ] && [ "$_amk" = "${LK_AMIX_KEY:-}" ]; then _uids="$LK_AMIX_UIDS"; else LK_AMIX_KEY=""
  _uids=$(printf '%s\n' "$_amix" | grep -oE 'WorkChain\{\([0-9]+|WorkSource\{[0-9]+' 2>/dev/null \
    | sed -e 's/.*(//' -e 's/.*{//' | sort -u)
  fi
  [ -n "$_uids" ] || _uids="-"
  case "$_amix" in
    *"$LK_EOL"*|*'|'*|*"$LK_CR"*) _clean=$(printf '%s' "$_amix" | tr '\n\r|' '   ' | cut -c1-360) ;;
    *) if [ "${#_amix}" -le 360 ]; then _clean="$_amix"; else _clean=$(printf '%s' "$_amix" | cut -c1-360); fi ;;
  esac
  _amp=""; _amu=0
  for _uid in $_uids; do
    if [ -n "${LK_AMIX_KEY:-}" ]; then _pkg="${LK_AMIX_PKGS#*"|$_uid="}"; _pkg="${_pkg%%\|*}"
    else _pkg=$(lk_audio_wakelock_package_for_uid "$_uid"); fi
    _amp="$_amp|$_uid=$_pkg"; [ "$_pkg" != unresolved ] || _amu=1
    printf '%s\n' "$_epoch|$_iso|$_uid|$_pkg|$_clean" \
      >> "$LK_OUT_DIR/audio_wakelock_attribution.tsv" 2>/dev/null || true
  done
  if [ "$_amu" = 0 ] && [ -n "$_amk" ]; then LK_AMIX_KEY="$_amk"; LK_AMIX_UIDS="$_uids"; LK_AMIX_PKGS="$_amp|"; fi
}

# Live "what is awake right now" — current partial wakelocks held and the power
# manager's view. Cheap; safe to call each poll. Appends a compact one-liner.
lk_wakelock_live_row() {
  lk_epoch; _e="$LK_RV"
  # active kernel sources count (excluding ours)
  _ksrc="${LK_WAKEUP_SOURCES:-/sys/kernel/debug/wakeup_sources}"
  [ -r "$_ksrc" ] || _ksrc=/d/wakeup_sources
  # "?" where debugfs is not exposed: 0 claimed that no kernel source was active. The class in
  # sysfs is not read here - 300 directories on every tick; see lk_wake_stretch_tick.
  _kactive="?"; _ktop=""
  if [ -r "$_ksrc" ]; then
    _kactive=$(awk -v self="$LK_WAKELOCK_NAME" 'NR>1 && $1!=self && $2>0 {n++} END{print n+0}' "$_ksrc" 2>/dev/null)
    _ktop=$(awk -v self="$LK_WAKELOCK_NAME" 'NR>1 && $1!=self && $6>0 {print $1"("$6")"}' "$_ksrc" 2>/dev/null | head -3 | tr '\n' ',')
  fi
  # app partial wakelocks currently held (power manager)
  # L12: "?" when no "Wake Locks:" section could be read - an empty field claims nothing was held.
  _plock="?"
  if [ "${LK_TICK_POWER_OK:-0}" = 1 ]; then
    # This tick's `dumpsys power`, already read by the recorder (one per tick, not three).
    if [ "${LK_TICK_WL_OK:-1}" = 1 ]; then
      _plock=""; _pln=0; _pl_ifs="$IFS"; IFS='
'; set -f
      for _pll in ${LK_TICK_WAKELOCKS:-}; do
        case "$_pll" in
          *"$LK_WAKELOCK_NAME"*) ;;
          *PARTIAL_WAKE_LOCK*|*FULL_WAKE_LOCK*)
            _plock="$_plock${_pll#"${_pll%%[! 	]*}"};"; _pln=$((_pln + 1)); [ "$_pln" -lt 3 ] || break ;;
        esac
      done
      set +f; IFS="$_pl_ifs"
    fi
  elif lk_have dumpsys; then
    _pwl=$(lk_dumpsys power 2>/dev/null | sed -n '/Wake Locks:/,/^$/p' | head -n 400)
    [ -n "$_pwl" ] && \
    _plock=$(printf '%s\n' "$_pwl" \
             | grep -iE "PARTIAL_WAKE_LOCK|FULL_WAKE_LOCK" \
             | grep -iv "$LK_WAKELOCK_NAME" | head -3 \
             | sed 's/^[[:space:]]*//' | tr '\n' ';')
  fi
  echo "${_e}|kactive=${_kactive}|ktop=${_ktop}|plocks=${_plock}" >> "$LK_OUT_DIR/wake_live.txt"
  lk_audio_wakelock_live_row "$_plock" "$_e"
}

# OEM toggle state tracker — records the LIVE value of the OnePlus toggles ASB
# SystemUI restarts, with the system's own account of why.
#
# A user reported "SystemUI restarted while I was watching Reels"; the capture had nothing
# to say, because nothing recorded SystemUI. One pidof per poll (a /proc walk, no binder) is
# enough to notice the PID change; only then are the crash/ANR records fetched - the
# dropbox entries and the crash log buffer are where Android writes the reason (exception,
# ANR, watchdog, low memory kill) - so the normal cost stays at one cheap call.
# One line on why SystemUI went away, from the crash buffer (fix133).
#
# The restart block printed "dropbox system_app_crash (latest)", which is the latest crash
# of ANY system app: an OP15 capture showed a Contacts crash there for both SystemUI
# restarts, while the crash buffer below it held the real ones - SIGSEGV in libart.so
# (ProfileSaver) inside com.android.systemui, and a SIGBUS in libft2.so (FreeType). The
# report then said "the reason is in sysui_restarts.txt" and left the reader to find it.
# Reads the text on stdin; prints one verdict line.
lk_sysui_verdict() {
  awk '
    function injpkg(line,   l, p) {
      l = line; sub(/.*\/data\/app\//, "", l)
      if (l ~ /^~~/) sub(/^[^\/]*\//, "", l)
      p = l; sub(/[-\/].*/, "", p)
      return p
    }
    function injlib(line,   l) {
      l = line
      if (l ~ /!/) { sub(/^[^!]*!/, "", l) } else { sub(/^.*\/data\/app\/[^ ]*\//, "", l) }
      sub(/ .*/, "", l)
      return l
    }
    function addhook(n) {
      gsub(/^[ \t]+|[ \t]+$/, "", n); gsub(/[\t=]/, " ", n)
      if (n == "" || length(n) > 40 || (n in seenhook) || nhook >= 3) return
      seenhook[n] = 1; nhook++; hooks = hooks (hooks == "" ? "" : ", ") n
    }
    function lfresh(l) { return (lsince == "" || substr(l, 1, 14) >= lsince) }
    /^@@SINCE@@ / { sv = substr($0, 11); n = index(sv, "|"); if (n > 0) { dsince = substr(sv, 1, n - 1); lsince = substr(sv, n + 1) }; next }
    /^@@DROPBOX_NATIVE@@$/ { dbx = 1; next }
    dbx && /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9:]+ system_app_native_crash/ { dsui = 0; dsig = ""; dinj = ""; dlib = ""; dold = (dsince != "" && substr($0, 1, 19) < dsince); next }
    dbx && dold { next }
    dbx && /^Process: / { dsui = ($0 ~ /^Process: com\.android\.systemui([^.]|$)/) ? 1 : 0; next }
    dbx && dsig == "" && /signal [0-9]+ \(SIG[A-Z]+\)/ { if (match($0, /SIG[A-Z]+/)) dsig = substr($0, RSTART, RLENGTH); next }
    dbx && dinj == "" && /#[0-9]+ pc / && /\/data\/app\// { dinj = injpkg($0); dlib = injlib($0); next }
    dbx { next }
    /BootMonitorClient/ && /pkg=com\.android\.systemui / && /type=crash/ && lfresh($0) { bmcrash = 1 }
    /\]\[E\]\[com\.android\.systemui\]/ { if (match($0, /\[[^]]+\]\[E\]\[com\.android\.systemui\]/)) { h = substr($0, RSTART + 1, RLENGTH - 1); sub(/\].*/, "", h); addhook(h) } }
    / Version: .* package: com\.android\.systemui loaded/ { h = $0; sub(/ Version: .*/, "", h); sub(/.*: /, "", h); addhook(h) }
    / >>> com\.android\.systemui <<</ { if (!lfresh($0)) { sui = 0; next }; sui = 1; blk++; sig = ""; fr = ""; sinj = ""; slib = ""; next }
    / >>> .* <<</ { sui = 0 }
    sui && sinj == "" && /#[0-9]+ pc / && /\/data\/app\// {
      sinj = injpkg($0); slib = injlib($0)
      if (nat != "" && natblk == blk && natinj == "") { natinj = sinj; natlib = slib }
    }
    sui && sig == "" && /signal [0-9]+ \(SIG[A-Z]+\)/ {
      if (match($0, /SIG[A-Z]+/)) sig = substr($0, RSTART, RLENGTH)
    }
    sui && fr == "" && /#00 pc / {
      l = $0; sub(/.*#00 pc [0-9a-f]+ +/, "", l)
      lib = l; sub(/ .*/, "", lib); n = split(lib, a, "/"); lib = a[n]
      fn = ""
      if (match(l, /\(([^()]|\([^()]*\))*\)/)) { fn = substr(l, RSTART + 1, RLENGTH - 2); sub(/\(.*/, "", fn); sub(/\+[0-9]+$/, "", fn); sub(/^void /, "", fn) }
      if (length(fn) > 60) fn = substr(fn, 1, 60) "..."
      fr = lib (fn != "" ? " (" fn ")" : "")
    }
    sui && sig != "" && fr != "" && !nat { nat = "native crash " sig " in " fr; natblk = blk; natinj = sinj; natlib = slib }
    /AndroidRuntime/ && /Process: com\.android\.systemui/ && lfresh($0) { jv = 1; next }
    jv == 1 && /AndroidRuntime/ && /[A-Za-z]+(Exception|Error)/ {
      l = $0; sub(/.*AndroidRuntime: */, "", l); if (length(l) > 90) l = substr(l, 1, 90) "..."
      jx = l; jv = 2
    }
    /lowmemorykiller/ && /[Kk]ill.*com\.android\.systemui/ && lfresh($0) { lmk = 1 }
    /SettingsShellCmd: putForUser\(/ && /key=[^,]*systemui/ && lfresh($0) { k = $0; sub(/.*key=/, "", k); sub(/,.*/, "", k); if (setn == 0) setk = k; setn++ }
    END {
      tail = (hooks != "" ? " · loaded into SystemUI: " hooks : "")
      if (nat != "" && natinj != "") print nat " - " natlib " injected by " natinj ", code an installed app loads into SystemUI" tail
      else if (nat != "") print nat " - inside Android or the ROM, not a kill" tail
      else if (dsui && dinj != "") print "native crash " (dsig != "" ? dsig : "?") " in " dlib " injected by " dinj ", code an installed app loads into SystemUI" tail
      else if (dsui) print "native crash " (dsig != "" ? dsig : "?") " (system crash record)" tail
      else if (jx != "")  print "Java crash: " jx tail
      else if (bmcrash && dinj != "") print "crash reported by the system; the latest native crash is in " dlib " injected by " dinj ", code an installed app loads into SystemUI" tail
      else if (lmk)       print "killed by lowmemorykiller" tail
      else if (bmcrash)   print "crash reported by the system, no crash record kept" tail
      else if (setn > 0)  print "no SystemUI crash - restarted after " setn " SystemUI setting(s) were written from a shell just before (first: " setk "), the way a customization tool applies its options" tail
      else                print "no SystemUI crash in the crash buffer - restarted by the system (kill, ANR, theme or settings change)" tail
    }'
}

lk_session_kind() {
  _sk_f="$(sed 's/^.*) //' "/proc/$$/stat" 2>/dev/null | awk '{ print $4 }')"
  case "$_sk_f" in
    ''|*[!0-9]*) echo unknown ;;
    "$$") echo own ;;
    *) echo "shared:$_sk_f" ;;
  esac
}

lk_ss_start_count() {
  getprop sys.system_server.start_count 2>/dev/null | tr -dc '0-9'
}

lk_restart_cause() {
  _rc_last="${1:-}"
  _rc_el="$(getprop sys.system_server.start_elapsed 2>/dev/null | tr -dc '0-9')"
  # Keep uptime in milliseconds. Cutting the integer seconds and multiplying by ten was both
  # needlessly lossy and dependent on the host clock in the regression fixture.
  _rc_up="$(awk 'NR == 1 { printf "%d", $1 * 1000 }' "${ASB_LK_UPTIME_FILE:-/proc/uptime}" 2>/dev/null)"
  case "$_rc_last:$_rc_el:$_rc_up" in
    *::*|:*|*:) echo unknown; return 0 ;;
  esac
  case "$_rc_last:$_rc_el:$_rc_up" in *[!0-9:]*) echo unknown; return 0 ;; esac
  [ "$_rc_el" -le "$_rc_up" ] || { echo unknown; return 0; }
  _rc_start=$(( $(date +%s) - (_rc_up - _rc_el) / 1000 ))
  if [ "$_rc_start" -ge $(( _rc_last - 5 )) ]; then echo framework_restart; else echo recorder_lost; fi
}

lk_sysui_watch_row() {
  _sw_f="$LK_OUT_DIR/sysui_restarts.txt"
  # pidof reads the command line of every process there is; the one pid known answers for itself.
  if [ "$LK_KSH" = 1 ] && [ -n "${LK_SYSUI_PID:-}" ]; then
    lk_argv0 "${ASB_LK_PROC_ROOT:-/proc}/$LK_SYSUI_PID/cmdline"
    [ "$LK_RV" != com.android.systemui ] || return 0
  fi
  _sw_pid="$(pidof com.android.systemui 2>/dev/null)"; _sw_pid="${_sw_pid%% *}"
  [ -n "$_sw_pid" ] || return 0
  if [ -z "${LK_SYSUI_PID:-}" ]; then
    LK_SYSUI_PID="$_sw_pid"
    LK_SS_COUNT="$(lk_ss_start_count)"
    echo "# SystemUI pid at capture start: $_sw_pid" >> "$_sw_f" 2>/dev/null
    [ -n "$LK_SS_COUNT" ] && echo "# Android framework start count at capture start: $LK_SS_COUNT" >> "$_sw_f" 2>/dev/null
    return 0
  fi
  [ "$_sw_pid" = "$LK_SYSUI_PID" ] && return 0
  _sw_ssc="$(lk_ss_start_count)"
  _sw_fw=""
  if [ -n "$_sw_ssc" ] && [ -n "${LK_SS_COUNT:-}" ] && [ "$_sw_ssc" != "$LK_SS_COUNT" ]; then
    _sw_fw=" framework_restart=$LK_SS_COUNT->$_sw_ssc"
  fi
  {
    echo "===== SYSTEMUI RESTART $(date '+%F %T') pid $LK_SYSUI_PID -> $_sw_pid phase=${_phase:-?} fsm=$(grep -m1 '^state=' /dev/.asb/state 2>/dev/null | cut -d= -f2)${_sw_fw} ====="
    if [ -n "$_sw_fw" ]; then
      echo "--- dropbox system_server_crash / system_server_watchdog / SYSTEM_RESTART (latest) ---"
      lk_dumpsys dropbox 2>/dev/null | grep -E ' (system_server_crash|system_server_native_crash|system_server_watchdog|SYSTEM_RESTART) ' | tail -n 6
      lk_dumpsys dropbox --print system_server_crash 2>/dev/null | tail -n 40
    fi
    echo "--- dropbox system_app_crash (latest) ---"
    lk_dumpsys dropbox --print system_app_crash 2>/dev/null | tail -n 60
    echo "--- dropbox system_app_anr (latest) ---"
    lk_dumpsys dropbox --print system_app_anr 2>/dev/null | tail -n 40
    echo "--- dropbox system_app_native_crash (latest) ---"
    _sw_dn="$(lk_dumpsys_file dropbox --print system_app_native_crash)"
    if [ -n "$_sw_dn" ]; then
      awk '/ system_app_native_crash \(/ { h = $0; p = "" } /^Process: / { p = $0 } END { if (h != "") print h; if (p != "") print p }' "$_sw_dn"
      tail -n 30 "$_sw_dn"
      rm -f "$_sw_dn" 2>/dev/null
    fi
    _sw_cb="$(logcat -d -b crash -t 200 2>/dev/null)"
    _sw_ms="$(logcat -d -b main,system -t 3000 2>/dev/null \
      | grep -iE 'systemui|Process com\.android\.systemui|has died|ANR in|FATAL|lowmemorykiller|watchdog' | tail -n 60)"
    # The verdict reads the whole crash buffer: the tombstone header that names the process
    # sits above the 80 lines kept below.
    _sw_t0=$(( $(date +%s) - 300 ))
    _sw_sd="$(date -d "@$_sw_t0" '+%F %T' 2>/dev/null || date -r "$_sw_t0" '+%F %T' 2>/dev/null)"
    _sw_sl="$(date -d "@$_sw_t0" '+%m-%d %T' 2>/dev/null || date -r "$_sw_t0" '+%m-%d %T' 2>/dev/null)"
    if [ -n "$_sw_fw" ]; then
      echo "verdict: the whole Android framework restarted (system_server start ${_sw_ssc}) - SystemUI, the launcher, Bluetooth and every app started again together; not a SystemUI crash"
    else
      echo "verdict: $(printf '@@SINCE@@ %s|%s\n%s\n%s\n@@DROPBOX_NATIVE@@\n%s\n' "$_sw_sd" "$_sw_sl" "$_sw_cb" "$_sw_ms" "$_sw_dn" | lk_sysui_verdict)"
    fi
    echo "--- logcat crash buffer ---"
    printf '%s\n' "$_sw_cb" | tail -n 80
    echo "--- logcat main/system: systemui / ActivityManager around the restart ---"
    printf '%s\n' "$_sw_ms"
  } >> "$_sw_f" 2>/dev/null
  LK_SYSUI_PID="$_sw_pid"
  [ -n "$_sw_ssc" ] && LK_SS_COUNT="$_sw_ssc"
  LK_SYSUI_RESTARTS=$(( ${LK_SYSUI_RESTARTS:-0} + 1 ))
}

# Native crashes inside the capture window (fix141). An asbdiag right after an install read
# "dropbox SYSTEM_TOMBSTONE : 18" and nothing else; a crash of the audio HAL that carries
# ASB's effect, or of the attach daemon, belongs in the report that covers it. Text
# tombstones newer than the capture start: time, process, signal, abort message, and whether
# ASB code is in the crashed process or the crashing thread's backtrace (not the memory map,
# which lists every library the process had loaded).
lk_tomb_detail() {
  awk -v proc="$2" '
        function clean(s) { sub(/ \(BuildId: [^)]*\)/, "", s); gsub(/ \(offset 0x[0-9a-fA-F]+\)/, "", s); return s }
        /^Cause: / && cause == "" { cause = substr($0, 8) }
        /^pid: [0-9]+, tid: [0-9]+, name: / && thr == "" { t = $0; sub(/^.*, name: /, "", t); sub(/ +>>>.*$/, "", t); thr = t }
        /^backtrace:/ && !done { b = 1; next }
        b && /^[[:space:]]*$/ { b = 0; done = 1 }
        b && /#[0-9]+ pc / {
          l = clean($0)
          if (l ~ /LSPHooker|[Xx]posed|lspd|LSPosed/) hook = 1
          r = l; sub(/^[[:space:]]*#[0-9]+ pc [0-9a-fA-F]+ +/, "", r)
          path = r; sub(/ .*$/, "", path)
          fn = r; sub(/^[^ ]* */, "", fn)
          if (fn ~ /^\(.*\)$/) fn = substr(fn, 2, length(fn) - 2); else fn = ""
          sub(/\+[0-9]+$/, "", fn)
          # V67-test24: the nearest frame that is neither the system, an installed app nor compiled
          # Java - a Zygisk library (memfd, /data/adb) or a page of generated code (a hook).
          if (nat == "" && path !~ /^(\/apex\/|\/system\/|\/system_ext\/|\/vendor\/|\/product\/|\/odm\/|\/my_[a-z_]*\/|\/data\/app\/|\/data\/dalvik-cache\/|\/data\/misc\/apexdata\/|\/memfd:jit-|\[|\/dev\/ashmem\/dalvik|\[anon:dalvik)/ && path !~ /\.(oat|odex|vdex|jar|apk)$/) {
            nat = substr(path, 1, 70) (fn != "" ? " (" substr(fn, 1, 70) ")" : "") }
          if (injpkg == "" && path ~ /\/data\/app\//) {
            q = path; sub(/^.*\/data\/app\//, "", q); if (q ~ /^~~/) sub(/^[^\/]*\//, "", q); sub(/[-\/].*$/, "", q)
            if (q != "" && q != proc && q !~ /^com\.(google\.android\.(webview|trichromelibrary)|android\.(webview|chrome)|chrome\.)/) { lib = path; sub(/^.*[!\/]/, "", lib); injpkg = q; injfn = lib (fn != "" ? " (" substr(fn, 1, 70) ")" : "") }
          }
          if (fn ~ /^([A-Za-z_$][A-Za-z0-9_$]*\.)+[A-Za-z_$<][A-Za-z0-9_$<>]*$/ && fn ~ /\..*\./ &&
              fn !~ /^(java|javax|android|androidx|dalvik|kotlin|kotlinx|libcore|sun|jdk|com\.android|com\.google\.android|com\.oplus|art)\./ &&
              !(fn in seen) && nj < 3) { seen[fn] = 1; j = j (j != "" ? " <- " : "") fn; nj++ }
        }
        END {
          if (thr != "") print "T|" substr(thr, 1, 40)
          if (cause != "") print "C|" substr(cause, 1, 110)
          if (injpkg != "") print "I|" injpkg "|" injfn
          if (nat != "" && nat ~ /^[\/<]/) print "N|" nat
          if (j != "") print "J|" j
          if (hook) print "H|1"
        }' "$1" 2>/dev/null
}

lk_emit_native_crashes() {
  _nc_dir="${ASB_TOMBSTONE_DIR:-/data/tombstones}"
  _nc_t0="${LK_START_EPOCH:-0}"
  echo "----- NATIVE CRASHES (tombstones written during the capture) -----"
  _nc_n=0; _nc_asb=0
  for _nc in $(ls -t "$_nc_dir"/tombstone_[0-9][0-9] 2>/dev/null); do
    _nc_m="$(stat -c %Y "$_nc" 2>/dev/null)"
    case "$_nc_m" in ''|*[!0-9]*) continue ;; esac
    [ "$_nc_m" -ge "$_nc_t0" ] 2>/dev/null || continue
    _nc_n=$((_nc_n + 1))
    [ "$_nc_n" -le 10 ] || continue
    _nc_cmd="$(grep -m1 '^Cmdline:' "$_nc" 2>/dev/null | cut -d' ' -f2- | cut -c1-80)"
    [ -n "$_nc_cmd" ] || _nc_cmd="$(grep -m1 '>>> .* <<<' "$_nc" 2>/dev/null | sed 's/.*>>> \(.*\) <<<.*/\1/' | cut -c1-80)"
    _nc_sig="$(grep -m1 '^signal ' "$_nc" 2>/dev/null | cut -d',' -f1)"
    _nc_ab="$(grep -m1 '^Abort message:' "$_nc" 2>/dev/null | cut -c1-140)"
    _nc_bt="$(awk '/^backtrace:/ { b = 1; next } b && /^[[:space:]]*$/ { exit } b' "$_nc" 2>/dev/null)"
    _nc_flag=""
    if printf '%s\n%s\n' "$_nc_cmd" "$_nc_bt" | grep -qE 'asbdsp|asb_dsp_attach|AutoSystemBoost|/data/adb/asb/'; then
      _nc_flag="  << ASB code in this crash"; _nc_asb=$((_nc_asb + 1))
    fi
    _nc_fr="$(printf '%s\n' "$_nc_bt" | awk '/#[0-9]+ pc / {
        for (i = 1; i <= NF; i++) if ($i == "pc") { lib = $(i + 2); fn = $(i + 3); break }
        if (lib ~ /\/(libc|libc\+\+|libbase|liblog|libutils)\.so$/) next
        if (fn !~ /^\(/ || fn ~ /^\(offset/) fn = ""
        print lib (fn != "" ? " " fn : ""); exit }' | cut -c1-110)"
    echo "  $(date -d "@$_nc_m" '+%m-%d %H:%M:%S' 2>/dev/null || echo "$_nc_m")  ${_nc_cmd:-?}  ${_nc_sig}${_nc_flag}"
    [ -n "$_nc_ab" ] && echo "      $_nc_ab"
    [ -n "$_nc_fr" ] && echo "      first frame outside libc: $_nc_fr"
    _nc_det="$(lk_tomb_detail "$_nc" "${_nc_cmd%%:*}")"
    printf '%s\n' "$_nc_det" | awk -F'|' '
      $1 == "T" { print "      crashing thread: " $2 }
      $1 == "C" { print "      cause: " $2 }
      $1 == "I" { print "      crashed inside code of " $2 ": " $3 " - an installed app loaded into this process (a hook module)" }
      $1 == "N" { print "      injected native code on the stack (nearest): " substr($0, 3) }
      $1 == "J" { print "      app/hook code on the stack (nearest first): " substr($0, 3) }
      $1 == "H" { print "      the stack passes through the hook framework (a hooked method was running)" }'
  done
  if [ "$_nc_n" -eq 0 ]; then
    if [ -d "$_nc_dir" ]; then echo "none (no tombstone newer than the capture start)"
    else echo "not readable here ($_nc_dir)"; fi
  else
    [ "$_nc_n" -gt 10 ] && echo "  ... $_nc_n in total, the newest 10 listed"
    if [ "$_nc_asb" -gt 0 ]; then
      echo "$_nc_asb of them with ASB code in the crash - the full tombstones are in /data/tombstones on the phone"
    else
      echo "none with ASB code in the crashed process or the crashing thread's backtrace"
    fi
  fi
  echo ""
}

lk_oem_toggle_row() {
  _e=$(date +%s)
  lk_have settings || return 0
  _re=$(settings get global ram_expand_size 2>/dev/null)
  _rel=$(settings get global ram_expand_size_list 2>/dev/null)
  _ress=$(settings get global ram_expand_switch_state 2>/dev/null)
  _ab=$(settings get global adaptive_battery_management_enabled 2>/dev/null)
  _lh=$(settings get global sem_low_heat_mode 2>/dev/null)
  echo "${_e}|ram_expand_size=${_re}|ram_expand_size_list=${_rel}|switch_state=${_ress}|adaptive_bat=${_ab}|low_heat=${_lh}" >> "$LK_OUT_DIR/oem_toggles_trace.txt"
}

# One-shot deep dump of EVERY ram/expand-related key across all settings
lk_oem_ram_expand_probe() {
  _tag="${1:-probe}"
  {
    echo "===== RAM-EXPAND KEY PROBE ${_tag} $(date '+%Y-%m-%d %H:%M:%S') ====="
    if lk_have settings; then
      for _ns in global system secure; do
        echo "# --- settings $_ns (ram/expand/vram) ---"
        settings list "$_ns" 2>/dev/null | grep -iE "ram_expand|expand_size|vram|ram_boost|swap|extend.*mem|mem.*extend" \
          | grep -v "^$" | sed 's/^/    /'
      done
    fi
    echo "# --- getprop (ram/expand/vram/swap) ---"
    getprop 2>/dev/null | grep -iE "ram_expand|vram|ram_boost|swapfile|extend.*ram|ram.*extend|oplus.*ram|oplus.*mem" \
      | sed 's/^/    /'
    echo ""
  } >> "$LK_OUT_DIR/oem_ram_expand_probe.txt"
}

lk_check_profile_matches() {
  _expect="$1"
  _cur=$(cat "$MODDIR/current_profile" 2>/dev/null)
  if [ "$_cur" != "$_expect" ]; then
    echo "⚠️  Current profile is '$_cur', expected '$_expect'."
    echo "    Switch in WebUI or via 'sh $MODDIR/apply_profile.sh $_expect' then rerun."
    return 1
  fi
  return 0
}

# =====  Smart Mode logkit helpers ============================================
# These capture the Smart Mode adaptive layer state per tick + final summary.

lk_check_smart_mode_active() {
  # Verify both: profile == smart AND smart_mode_enabled flag == 1
  _cur=$(cat "$MODDIR/current_profile" 2>/dev/null)
  _flag=$(cat /data/adb/asb/smart_mode_enabled 2>/dev/null)
  if [ "$_cur" != "smart" ]; then
    echo "⚠️  Current profile is '$_cur', expected 'smart'."
    echo "    Tap 🤖 Smart in WebUI or run: sh $MODDIR/tools/asb_smart_mode.sh enable"
    return 1
  fi
  if [ "$_flag" != "1" ]; then
    echo "⚠️  smart_mode_enabled file flag is '$_flag', expected '1'."
    echo "    Run: sh $MODDIR/tools/asb_smart_mode.sh enable"
    return 1
  fi
  return 0
}

lk_smart_trace_header() {
  {
    echo "#  Smart Mode trace — one row per poll"
    echo "# Columns:"
    echo "#   epoch  iso_time  bucket_id  daypart  is_weekend  fb_level"
    echo "#   conf_x1000  alpha_battery_x1000  interactive_bonus_x1000"
    echo "#   sleep_override  thermal_veto  app_hint  pkg_hash"
    echo "#   cpu_max_c  bat_pct  bat_temp_dC  screen_on  charging"
    echo "#   fsm_state  fsm_profile_idx  pkg_detect_ok  pkg_source  cap_owner"
    echo "#   draw_mA  gpu_busy_pct  little_cur_MHz  prime_cur_MHz"
    echo "# Daypart: 0=sleep 1=wake 2=morn 3=day 4=eve 5=late"
    echo "# Fallback: 0=exact 1=daypart 2=class 3=global 4=safe_default(cold-start)"
    echo "# App hint: 0=idle 1=light 2=medium 3=heavy 4=gaming"
    echo "# pkg_source: 0=none 1=activity_top (retired fix124) 2=resumed 3=window_focus 4=top_app_cgroup"
    echo "# draw_mA: battery current magnitude (mA); pair with charging col for direction"
    echo "epoch iso bucket dp wkd fb conf alpha inter night veto app pkghash cpuC batpct batT scr chg state pidx pkgok pkgsrc capowner drawmA gpubusy f0MHz fpMHz"
  } > "$LK_OUT_DIR/smart_trace.tsv"
}

# Extract a single key=value from /dev/.asb/state (returns "" if missing)
# bluetooth_manager without what crowds the evidence out (fix148): Android 16's feature-flag
# list ("[■]: a2dp_lhdc_api", 44 of the 120 lines kept) and the connection-policy line of
# every bonded device (another 30+), so the state machines and the codec in use fit.
lk_bt_dump_filter() {
  grep -vE '^[[:space:]]*\[[^]]*\]: [A-Za-z0-9_]+[[:space:]]*$|profile connection policy\('
}

# Where the phone's power comes from (fix148): charging | full | held | battery.
#
# "held" is a charger online with the battery status "Not charging": OnePlus battery
# protection (smart charging) parks the level at 80% overnight with the cable in. CPH2769
# capture 13290: 161 + 48 min at 80%, 0 mA, the kernel's "wired wakelock" held throughout -
# filed as "sleep" at 99% awake and 0 %/h, beside a valid-looking night verdict. A status
# the driver does not fill in (OxygenOS 16 on the OP15 reads "Unknown") is charging when a
# supply is online, as the governor reads it. $1 = the status if already read.
lk_power_state() {
  _pws="${1-$(cat "${ASB_LK_PSY:-/sys/class/power_supply}/battery/status" 2>/dev/null)}"
  case "$_pws" in
    Charging) echo charging; return 0 ;;
    Full) echo full; return 0 ;;
    Discharging) echo battery; return 0 ;;
  esac
  _pwo=0
  for _pwn in usb ac dc wireless wls pc_port; do
    [ "$(cat "${ASB_LK_PSY:-/sys/class/power_supply}/$_pwn/online" 2>/dev/null)" = 1 ] && { _pwo=1; break; }
  done
  if [ "$_pwo" = 0 ]; then echo battery
  elif [ "$_pws" = "Not charging" ]; then echo held
  else echo charging
  fi
}

lk_state_kv() {
  _k="$1"
  grep -m1 "^${_k}=" "${ASB_LK_STATE_FILE:-/dev/.asb/state}" 2>/dev/null | sed "s/^${_k}=//"
}
# Several keys of the governor's state at once, one process for all of them: LKV_<key> for every
# key named, empty when the file has none. A row calls it itself: the throttle row compares the
# state with live nodes, so a reading from earlier in the tick would not do.
lk_state_fields() {
  lk_kv_fields "${ASB_LK_STATE_FILE:-/dev/.asb/state}" "$@"
}

# Who set a ceiling that sits under ASB's profile rail (fix126).
#   $1 live scaling_max_freq  $2 desired (the rail, before the thermal budget)
#   $3 requested (what ASB last wrote and kept: after the budget and the floor)
# Prints "-" (not below the rail), "asb_trim" (live == ASB's own trimmed request),
# "vendor" (live below ASB's request: a ceiling ASB did not write - PowerHAL or kernel
# thermal), or "?" (no request published - an older governor or a manual profile).
lk_cap_cause() {
  _cl="$1"; _cd="$2"; _cr="$3"
  case "$_cl" in ''|*[!0-9]*) echo '?'; return 0 ;; esac
  case "$_cd" in ''|*[!0-9]*) echo '?'; return 0 ;; esac
  [ "$_cl" -lt "$_cd" ] || { echo '-'; return 0; }
  case "$_cr" in ''|*[!0-9]*|0) echo '?'; return 0 ;; esac
  if [ "$_cl" -lt "$_cr" ]; then echo vendor; else echo asb_trim; fi
}

# Report: per cluster, how many throttle samples were ASB's own trim and how many a ceiling
# ASB did not write (fix126). Rows from older captures have no *_by fields and are skipped.
lk_emit_cap_cause_split() {
  _ccf="$1"
  [ -s "$_ccf" ] || return 0
  # The trace's first cluster is the governor's slot 0 (fix146): the main cores on a 6+2
  # part, the little pair on a 1+3+2+1 one, where it was still printed as "main".
  _ccl="$(sed -n 's/^little=//p' "${2:-$LK_OUT_DIR/cluster_layout.txt}" 2>/dev/null | head -1)"
  awk -F'|' -v L0="$_ccl" '
    NR == 1 && $0 ~ /^#/ { next }
    {
      mb = ""; pb = ""
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^main_by=/)  mb = substr($i, 9)
        if ($i ~ /^prime_by=/) pb = substr($i, 10)
      }
      if (mb == "" && pb == "") next
      n++
      if (mb != "" && mb != "-") m[mb]++
      if (pb != "" && pb != "-") p[pb]++
    }
    function line(name, a,   s, j, k) {
      s = ""
      for (j = 1; j <= 4; j++) {
        k = (j == 1) ? "asb_trim" : (j == 2) ? "asb_msm" : (j == 3) ? "vendor" : "?"
        if (a[k] > 0) s = s sprintf("%s%s %d", (s == "" ? "" : ", "), k, a[k])
      }
      printf "  %-6s %s\n", name ":", (s == "" ? "at or above the rail" : s)
    }
    END {
      if (n == 0) exit
      print "who held the lower ceiling, per cluster (" n " samples):"
      if (L0 != "") line("little", m); else line("main", m)
      line("prime", p)
      if (L0 != "") print "  little = " L0 ", the efficiency cores - the middle clusters are not in this trace"
      print "  asb_trim = ASB'"'"'s own thermal-budget/comfort trim (live == what ASB wrote)"
      if (m["asb_msm"] + p["asb_msm"] > 0)
        print "  asb_msm  = ASB'"'"'s own HEAVY/GAMING registration with msm_performance, below its scaling_max_freq (fixed in fix186)"
      print "  vendor   = a ceiling ASB did not write - PowerHAL or kernel thermal (live < what ASB wrote)"
    }' "$_ccf"
}

lk_fsm_media_trace_header() {
  {
    echo "# FSM/media evidence — one row per recorder poll; no additional native or package-manager queries"
    echo "# epoch|iso_time|phase|fsm_state|profile|gpu_pct|load1|pkg_detect_ok|pkg_source|app_hint|media_pkg_known|guard_setting|guard_active|guard_age_s|guard_reason|app_hint_inferred"
  } > "$LK_OUT_DIR/fsm_media_trace.tsv"
}

lk_capture_fsm_media_trace_row() {
  _phase="$1"
  lk_row_time '%Y-%m-%dT%H:%M:%S'; _e="$LK_TS_E"; _d="$LK_TS_D"
  lk_state_fields state profile gpu_pct load1 smart_pkg_detect_ok smart_pkg_source smart_app_hint smart_app_hint_inferred \
    smart_media_guard_pkg_known smart_media_guard_setting smart_media_guard_active smart_media_guard_age_s smart_media_guard_reason
  _state="$LKV_state"; _profile="$LKV_profile"; _gpu="$LKV_gpu_pct"; _load="$LKV_load1"
  _pkgok="$LKV_smart_pkg_detect_ok"; _pkgsrc="$LKV_smart_pkg_source"; _hint="$LKV_smart_app_hint"
  _media="$LKV_smart_media_guard_pkg_known"; _setting="$LKV_smart_media_guard_setting"
  _active="$LKV_smart_media_guard_active"; _age="$LKV_smart_media_guard_age_s"; _reason="$LKV_smart_media_guard_reason"
  # Appended to preserve every old column index: 1 means GPU/heat inference, 0 a package-table
  # game. The FSM state and the human report phase deliberately remain separate facts.
  _inferred="$LKV_smart_app_hint_inferred"
  for _v in _phase _state _profile _gpu _load _pkgok _pkgsrc _hint _media _setting _active _age _reason _inferred; do
    eval "_val=\${$_v}"; [ -n "$_val" ] || eval "$_v=-"
  done
  echo "$_e|$_d|$_phase|$_state|$_profile|$_gpu|$_load|$_pkgok|$_pkgsrc|$_hint|$_media|$_setting|$_active|$_age|$_reason|$_inferred" \
    >> "$LK_OUT_DIR/fsm_media_trace.tsv"
}

lk_capture_smart_trace_row() {
  _e=$(date +%s)
  _d=$(date '+%Y-%m-%dT%H:%M:%S')

  # Smart-specific fields written by C governor each tick
  _bucket=$(lk_state_kv smart_bucket_id)
  _dp=$(lk_state_kv smart_daypart)
  _wkd=$(lk_state_kv smart_is_weekend)
  _fb=$(lk_state_kv smart_fallback_level)
  _conf=$(lk_state_kv smart_confidence)
  _alpha=$(lk_state_kv smart_alpha_battery)
  _inter=$(lk_state_kv smart_interactive_bonus)
  _night=$(lk_state_kv smart_sleep_override)
  _veto=$(lk_state_kv smart_thermal_veto)
  _app=$(lk_state_kv smart_app_hint)
  _pkghash=$(lk_state_kv smart_pkg_hash)
  _pkgok=$(lk_state_kv smart_pkg_detect_ok)
  _pkgsrc=$(lk_state_kv smart_pkg_source)
  _capowner=$(lk_state_kv cap_owner)

  # CPU temp: state file uses 'cap_temp' (degC), not 'cpu_max_c'
  _cpuC=$(lk_state_kv cap_temp)
  _state=$(lk_state_kv state)
  # state file exposes 'profile' as a string name; map to numeric idx so the
  # trace schema stays stable and machine-parseable.
  _pname=$(lk_state_kv profile)
  case "$_pname" in
    battery)     _pidx=0 ;;
    balanced)    _pidx=1 ;;
    performance) _pidx=2 ;;
    smart)       _pidx=3 ;;
    "")          _pidx=- ;;
    *)           _pidx="$_pname" ;;
  esac
  _bpct=$(lk_state_kv capacity)
  [ -z "$_bpct" ] && _bpct=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null)
  _btmp=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)

  # Screen state: convert Awake/Asleep/Dozing text to 1/0
  _scr_raw=$(lk_dumpsys power 2>/dev/null | grep -m1 'mWakefulness=' | sed 's/.*mWakefulness=//;s/ .*//')
  case "$_scr_raw" in
    Awake) _scr=1 ;;
    Asleep|Dozing) _scr=0 ;;
    *) _scr=- ;;
  esac

  # Charging state from battery status
  # OxygenOS 16 reports "Unknown" here in every state, so this column was "-" on every
  # row - and the drain and off-screen sections of the Smart summary filter on charging ==
  # 0, so they printed "no samples" for the whole capture. The supplies are asked when the
  # status says nothing, and (fix148) a charger online at "Not charging" - battery
  # protection holding 80% - is on the charger too, not a drain sample.
  case "$(lk_power_state)" in
    battery) _chg=0 ;;
    *) _chg=1 ;;
  esac

  # --- autonomy fields (added so drain correlates with Smart state in one row) ---
  _ima=$(cat /sys/class/power_supply/battery/current_now 2>/dev/null)
  if [ -n "$_ima" ]; then
    _ima_abs=${_ima#-}
    # uA -> mA when the value is clearly in microamps (5+ digits)
    if [ "${#_ima_abs}" -ge 5 ]; then _ima=$(( _ima_abs / 1000 )); else _ima=$_ima_abs; fi
  fi
  # GPU busy % (activity — high GPU busy off-screen is a drain red flag)
  _gbusy=$(cat /sys/class/kgsl/kgsl-3d0/gpubusy 2>/dev/null | awk '{ if ($2>0) printf "%d", $1*100/$2; else print 0 }')
  # Actual current freq of the little (policy0) and prime (top policy) clusters,
  # in MHz — shows whether cores are really idling down under each profile.
  _f0=$(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq 2>/dev/null)
  [ -n "$_f0" ] && _f0=$(( _f0 / 1000 ))
  _ptop=$(ls -d /sys/devices/system/cpu/cpufreq/policy* 2>/dev/null | sort -t y -k3 -n | tail -1)
  _fp=$(cat "$_ptop/scaling_cur_freq" 2>/dev/null)
  [ -n "$_fp" ] && _fp=$(( _fp / 1000 ))

  # Fallback empty fields to '-' so columns stay aligned
  for v in _bucket _dp _wkd _fb _conf _alpha _inter _night _veto _app _pkghash _cpuC _state _pidx _bpct _btmp _scr _chg _pkgok _pkgsrc _capowner _ima _gbusy _f0 _fp; do
    eval "_val=\$$v"
    [ -z "$_val" ] && eval "$v=-"
  done

  echo "$_e $_d $_bucket $_dp $_wkd $_fb $_conf $_alpha $_inter $_night $_veto $_app $_pkghash $_cpuC $_bpct $_btmp $_scr $_chg $_state $_pidx $_pkgok $_pkgsrc $_capowner $_ima $_gbusy $_f0 $_fp" \
    >> "$LK_OUT_DIR/smart_trace.tsv"
}

# Append session_history.jsonl entries that arrived during this capture window
lk_capture_smart_sessions_window() {
  _src="/data/adb/asb/session_history.jsonl"
  [ -r "$_src" ] || return 0
  _dst="$LK_OUT_DIR/session_history_window.jsonl"
  # Cap work: only consider the last 400 sessions (matches the on-disk trim),
  tail -n 400 "$_src" 2>/dev/null | awk -v start="$LK_START_EPOCH" '
    {
      if (match($0, /"ts":"[0-9T:Z\-]+"/)) {
        t = substr($0, RSTART+6, RLENGTH-7)
        cmd = "date -d \"" t "\" +%s 2>/dev/null"
        epoch = ""
        if ((cmd | getline epoch) <= 0) epoch = ""
        close(cmd)
        if (epoch != "" && epoch+0 >= start+0) print $0
      }
    }
  ' > "$_dst" 2>/dev/null || true
  _n=$(wc -l < "$_dst" 2>/dev/null | tr -d ' ')
  echo "[smart] captured $_n session_history entries in window" >&2
}

# Save the bucket store snapshot at end of capture for diff vs start
lk_snapshot_smart_store() {
  _suffix="$1"
  _bin=/data/adb/asb/buckets.bin
  if [ -r "$_bin" ]; then
    cp "$_bin" "$LK_OUT_DIR/buckets_${_suffix}.bin" 2>/dev/null
    # Also hex-dump for easy inspection
    od -An -v -tx1 "$_bin" 2>/dev/null | head -50 > "$LK_OUT_DIR/buckets_${_suffix}.hex" 2>/dev/null
  fi
}

# End-of-run Smart Mode aggregate summary
lk_kv_state() {
  grep "^$1=" /dev/.asb/state 2>/dev/null | head -1 | cut -d= -f2
}

lk_emit_report_card() {
  _out="$LK_OUT_DIR/_report_card.txt"
  _dur_s=$(( $(date +%s) - LK_START_EPOCH ))
  [ "$_dur_s" -lt 0 ] 2>/dev/null && _dur_s=0
  _dur_h=$(awk -v s="$_dur_s" 'BEGIN { printf "%.2f", s/3600 }')
  _q_last=$(lk_kv_state smart_quality_last)
  _q_avg=$(lk_kv_state smart_quality_avg)
  _q_fail=$(lk_kv_state smart_q_fail)
  _budget_sev=$(lk_kv_state smart_budget_sev)
  _budget_pred=$(lk_kv_state smart_budget_pred_h_x10)
  _budget_src=$(lk_kv_state smart_budget_src)
  _ewma=$(lk_kv_state smart_drain_ewma_x10)
  _anom=$(lk_kv_state anomaly_code)
  _anom_n=$(lk_kv_state anomaly_count_1h)
  _det=$(lk_kv_state cap_detente_skipped)
  _flavor=$(lk_kv_state build_flavor)
  _unit=$(lk_kv_state bat_cur_unit)
  _clamp1h=$(lk_kv_state vendor_clamp_1h 2>/dev/null)
  [ -z "$_clamp1h" ] && _clamp1h=$(grep -o '"vendor_clamp_1h": [0-9]*' /dev/.asb/conflicts.json 2>/dev/null | grep -o '[0-9]*')
  case "$_q_fail" in
    1) _fail_name="battery" ;;
    2) _fail_name="heat" ;;
    3) _fail_name="stability" ;;
    4) _fail_name="vendor_war" ;;
    *) _fail_name="none" ;;
  esac
  {
    echo "===== ASB Report Card ====="
    echo "capture:         ${LK_SCENARIO:-unknown}  duration: ${_dur_h}h  flavor: ${_flavor:-?}"
    echo ""
    echo "session quality: last=${_q_last:--}  avg=${_q_avg:--}  primary_failure=${_fail_name}"
    echo "energy budget:   severity=${_budget_sev:--}  predicted_h_x10=${_budget_pred:--}  src=$([ "$_budget_src" = "1" ] && echo bucket || echo global)  drain_ewma_x10=${_ewma:--}"
    _bacc=$(lk_kv_state budget_accuracy_score)
    _berr=$(lk_kv_state budget_error_pct)
    _bstreak=$(lk_kv_state budget_bias_streak)
    _bdir=$(lk_kv_state budget_bias_dir)
    if [ -n "$_bacc" ] && [ "$_bacc" != "-1" ]; then
      _corr=""
      if [ -n "$_bstreak" ] && [ "$_bstreak" -ge 3 ] 2>/dev/null; then
        _corr="  correcting=$([ "$_bdir" = "1" ] && echo 'rate+' || echo 'rate-')"
      fi
      echo "budget accuracy: score=${_bacc}/100  error=${_berr}%${_corr}"
    elif [ "$_bacc" = "-1" ]; then
      echo "budget accuracy: paused (grading suspended during sleep/charge)"
    fi
    _own=$(lk_kv_state cap_owner)
    _wa=$(lk_kv_state write_attempts)
    _wsd=$(lk_kv_state write_skipped_detente)
    _wsb=$(lk_kv_state write_skipped_backoff)
    echo "vendor war:      clamp_1h=${_clamp1h:--}  detente_skipped_total=${_det:--}  cap_owner=${_own:--}"
    echo "cap writes:      attempts=${_wa:--}  skipped_detente=${_wsd:--}  skipped_backoff=${_wsb:--}"
    echo "anomalies:       code=${_anom:-0}  episodes_1h=${_anom_n:-0}"
    echo "sensors:         bat_cur_unit=${_unit:--} (0=undecided 1=uA 2=mA)"

    # Gaming session peaks (only meaningful right after / during a game)
    _gchg=$(lk_kv_state game_charging)
    _gbt=$(lk_kv_state game_bat_temp_peak_dc)
    _gcpu=$(lk_kv_state game_cpu_max_peak_c)
    _gclvl=$(lk_kv_state game_cool_lvl_peak)
    if [ -n "$_gcpu" ] && [ "$_gcpu" -gt 0 ] 2>/dev/null; then
      _gbt_c=""
      [ -n "$_gbt" ] && [ "$_gbt" -gt 0 ] 2>/dev/null && _gbt_c="$(( _gbt / 10 ))C"
      echo "gaming peaks:    charging=${_gchg:-0}  bat_temp_peak=${_gbt_c:--}  cpu_max_peak=${_gcpu}C  cool_level_peak=${_gclvl:-0}"
    fi

    # Plain-language diagnosis: rank the weakest quality component and suggest
    # one concrete next step. Built from the same subscores the verdict uses.
    _qh=$(lk_kv_state smart_q_heat); _qv=$(lk_kv_state smart_q_vendor)
    _qb=$(lk_kv_state smart_q_bat);  _qs=$(lk_kv_state smart_q_stab)
    _diag_primary=""; _diag_secondary=""; _diag_hint=""
    # collect (name,score) pairs that are valid (>=0), find two lowest
    _lowest=101; _lowest2=101
    for _pair in "heat:$_qh" "vendor:$_qv" "battery:$_qb" "stability:$_qs"; do
      _nm="${_pair%%:*}"; _sc="${_pair##*:}"
      case "$_sc" in ''|*[!0-9-]*) continue ;; esac
      [ "$_sc" -lt 0 ] 2>/dev/null && continue
      if [ "$_sc" -lt "$_lowest" ] 2>/dev/null; then
        _lowest2=$_lowest; _diag_secondary=$_diag_primary
        _lowest=$_sc; _diag_primary=$_nm
      elif [ "$_sc" -lt "$_lowest2" ] 2>/dev/null; then
        _lowest2=$_sc; _diag_secondary=$_nm
      fi
    done
    if [ -n "$_diag_primary" ] && [ "$_lowest" -lt 80 ] 2>/dev/null; then
      case "$_diag_primary" in
        heat)      _diag_hint="run hot games with cool_gaming on; lower screen brightness/refresh" ;;
        vendor)    _diag_hint="vendor thermal-clamps under load — expected when hot; no action if heat is the real cause" ;;
        battery)   _diag_hint="background drain high; check sync/push-heavy apps" ;;
        stability) _diag_hint="caps oscillating; consider easing cool_gaming if it's on" ;;
      esac
      echo ""
      echo "diagnosis:       primary=${_diag_primary}  secondary=${_diag_secondary:-none}"
      echo "improvement:     ${_diag_hint}"
    fi
    echo ""
    echo "score key: quality 0-100 (>=80 good), budget sev 0=ok 1=warn 2=emergency"
  } > "$_out"
  lk_log "report card -> $_out"
}

lk_emit_smart_summary() {
  _trace="$LK_OUT_DIR/smart_trace.tsv"
  _out="$LK_OUT_DIR/_smart_summary.txt"
  [ -r "$_trace" ] || return 0

  {
    echo "=====  Smart Mode capture summary ====="
    echo "scenario:    $LK_SCENARIO"
    echo "duration:    $(( $(date +%s) - LK_START_EPOCH ))s"
    echo "ticks:       $LK_TICK_COUNT"
    echo ""

    # Count rows where smart was actually active (not '-')
    _rows=$(grep -cE '^[0-9]' "$_trace" 2>/dev/null)
    _smart_rows=$(awk '/^[0-9]/ && $3 != "-"' "$_trace" 2>/dev/null | wc -l)
    echo "data rows:           $_rows"
    echo "with smart fields:   $_smart_rows"
    echo ""

    # Bucket distribution (which buckets did we hit during capture?)
    echo "── Bucket distribution ──"
    awk '/^[0-9]/ && $3 != "-" { c[$3]++ } END { for (k in c) printf "  bucket #%s : %d ticks\n", k, c[k] }' \
      "$_trace" 2>/dev/null | sort
    echo ""

    # Daypart distribution
    echo "── Daypart distribution ──"
    awk '/^[0-9]/ && $4 != "-" {
      n[$4]++
    } END {
      for (k in n) {
        name = "?"
        if (k == 0) name = "sleep"; else if (k == 1) name = "wake"
        else if (k == 2) name = "morn"; else if (k == 3) name = "day"
        else if (k == 4) name = "eve"; else if (k == 5) name = "late"
        printf "  daypart %s (%s) : %d ticks\n", k, name, n[k]
      }
    }' "$_trace" 2>/dev/null | sort
    echo ""

    # Fallback distribution (how often did we have a real exact match?)
    echo "── Fallback distribution ──"
    awk '/^[0-9]/ && $6 != "-" {
      n[$6]++
    } END {
      for (k in n) {
        name = "?"
        if (k == 0) name = "exact"; else if (k == 1) name = "daypart_pair"
        else if (k == 2) name = "class"; else if (k == 3) name = "global"
        else if (k == 4) name = "safe_default(cold)"
        printf "  level %s (%s) : %d ticks\n", k, name, n[k]
      }
    }' "$_trace" 2>/dev/null | sort
    echo ""

    # Confidence stats
    echo "── Confidence (x1000) ──"
    awk '/^[0-9]/ && $7 != "-" {
      v=$7+0; sum+=v; n++
      if (n==1 || v<min) min=v
      if (n==1 || v>max) max=v
    } END {
      if (n>0) printf "  ticks=%d  avg=%.0f  min=%d  max=%d  (1000=full conf, 350=low gate, 650=strong gate)\n",
        n, sum/n, min, max
      else print "  (no data)"
    }' "$_trace" 2>/dev/null
    echo ""

    # Alpha distribution (how battery-leaning was the blend?)
    echo "── Alpha_battery (x1000, 0=balanced 1000=battery) ──"
    awk '/^[0-9]/ && $8 != "-" {
      v=$8+0; sum+=v; n++
      if (n==1 || v<min) min=v
      if (n==1 || v>max) max=v
      bin = int(v/100)*100
      b[bin]++
    } END {
      if (n>0) {
        printf "  ticks=%d  avg=%.0f  min=%d  max=%d\n", n, sum/n, min, max
        for (k=0; k<=1000; k+=100) {
          cnt = b[k]+0
          bar = ""
          step = int(n/40); if (step<1) step=1
          for (i=0; i<cnt; i+=step) bar = bar "#"
          printf "  %3d-%3d : %s (%d)\n", k, k+99, bar, cnt
        }
      } else print "  (no alpha data)"
    }' "$_trace" 2>/dev/null
    echo ""

    # Override / veto rates
    echo "── Override / Veto firing rate ──"
    awk '/^[0-9]/ && $10 != "-" { n10++; if ($10+0==1) o++; }
         /^[0-9]/ && $11 != "-" { n11++; if ($11+0==1) v++; }
         END {
           if (n10>0) printf "  night_safe_override: %d/%d ticks (%.1f%%)\n", o+0, n10, (o+0)*100.0/n10
           if (n11>0) printf "  thermal_veto:        %d/%d ticks (%.1f%%)\n", v+0, n11, (v+0)*100.0/n11
         }' "$_trace" 2>/dev/null
    echo ""

    # App hint distribution
    echo "── App hint distribution ──"
    awk '/^[0-9]/ && $12 != "-" {
      n[$12]++
    } END {
      for (k in n) {
        name = "?"
        if (k == 0) name = "idle"; else if (k == 1) name = "light"
        else if (k == 2) name = "medium"; else if (k == 3) name = "heavy"
        else if (k == 4) name = "gaming"
        printf "  hint %s (%s) : %d ticks\n", k, name, n[k]
      }
    }' "$_trace" 2>/dev/null | sort
    echo ""

    # Thermal correlation: avg CPU temp grouped by alpha range
    echo "── Avg CPU temp by alpha range (does battery-lean run cooler?) ──"
    awk '/^[0-9]/ && $8 != "-" && $14 != "-" && $14+0 > 0 {
      a=$8+0; t=$14+0
      band=int(a/200)*200
      tsum[band]+=t; n[band]++
    } END {
      any=0
      for (k=0; k<=1000; k+=200) {
        if (n[k] > 0) {
          printf "  alpha %3d-%3d : %d ticks, avg CPU %.1f°C\n", k, k+199, n[k], tsum[k]/n[k]
          any=1
        }
      }
      if (!any) print "  (no valid CPU temp samples — check cap_temp state field)"
    }' "$_trace" 2>/dev/null

    # Battery drain analysis (the autonomy view). draw_mA is col 24, screen col
    # 17, charging col 18, profile_idx col 20. We only average DISCHARGING ticks.
    echo ""
    echo "── Battery drain (discharging only; draw_mA col) ──"
    echo "   NOTE: this capture holds a partial wakelock to survive Doze, so the"
    echo "   device never enters true deep sleep — screen-OFF mA here is an UPPER"
    echo "   bound, real standby is lower. See wake_sources.txt to attribute it."
    awk '/^[0-9]/ && $24 != "-" && $18 == "0" {
      v=$24+0; n++; sum+=v
      if ($17=="1") { son_n++; son_sum+=v } else if ($17=="0") { soff_n++; soff_sum+=v }
      # by profile idx (col 20): 0=batt 1=bal 2=perf 3=smart
      pn[$20]++; ps[$20]+=v
    } END {
      if (n>0) {
        printf "  overall: ticks=%d  avg=%d mA\n", n, sum/n
        if (son_n>0)  printf "  screen ON : ticks=%d  avg=%d mA\n", son_n, son_sum/son_n
        if (soff_n>0) printf "  screen OFF: ticks=%d  avg=%d mA  (idle/standby drain)\n", soff_n, soff_sum/soff_n
        for (k=0;k<=3;k++) if (pn[k]>0) {
          name=(k==0?"battery":k==1?"balanced":k==2?"performance":"smart")
          printf "  profile %s: ticks=%d  avg=%d mA\n", name, pn[k], ps[k]/pn[k]
        }
      } else print "  (no discharging draw_mA samples)"
    }' "$_trace" 2>/dev/null
    echo ""
    echo "── GPU activity & CPU idle (off-screen high values = drain red flags) ──"
    awk '/^[0-9]/ && $17 == "0" && $18 == "0" {
      if ($25 != "-") { gn++; gsum+=$25 }
      if ($26 != "-") { fn++; fsum+=$26; if (fn==1||$26<fmin) fmin=$26 }
    } END {
      if (gn>0) printf "  off-screen GPU busy avg=%d%% (should be ~0)\n", gsum/gn
      if (fn>0) printf "  off-screen little-cluster freq avg=%d MHz min=%d MHz (low=good)\n", fsum/fn, fmin
      if (gn==0 && fn==0) print "  (no off-screen samples)"
    }' "$_trace" 2>/dev/null

    # Final ASB Smart Mode CLI status snapshot
    echo ""
    echo "── End-of-capture Smart status snapshot ──"
    sh "$MODDIR/tools/asb_smart_mode.sh" status 2>/dev/null | head -30
  } > "$_out"

  cat "$_out"
}

# ===== end Smart Mode helpers ===================================================

# The GPU load node of this phone: Adreno (kgsl) first, then Mali (Tensor, Dimensity) and the
# generic kernel node. The 07.12 Pixel 8 log read 0 in all 160 samples from the Adreno path.
lk_gpu_busy_node() {
  for _gn in /sys/class/kgsl/kgsl-3d0/gpu_busy_percentage /sys/class/misc/mali0/device/utilization \
             /sys/class/misc/mali0/device/utilisation /sys/devices/platform/*.mali/utilization \
             /sys/devices/platform/*.mali/utilisation /sys/kernel/gpu/gpu_busy; do
    [ -r "$_gn" ] && { echo "$_gn"; return 0; }
  done
  return 1
}

# ── epoch metadata (eternal log plan C1, C2, C9) ─────────────────────────────
# Once per epoch, what a capture needs to be read away from the phone:
#   settings_snapshot.tsv  the ASB settings that differ from the shipped defaults (C1). A value
#                          that holds a list (apps, packages) is written as its length only.
#   signal_passport.tsv    where each measurement comes from on this phone, or why it is
#                          missing (C2): one row per signal, read once, never per tick.
#   capture_goal.txt       the goal the tester picked when starting the capture (C9).
lk_epoch_meta() {
  _em_mod="${LK_MODDIR:-$(lk_resolve_moddir)}"
  _em_cfg="$_em_mod/config/governor.conf"; _em_ship="$_em_mod/config/governor.conf.shipped"
  [ -s "$_em_ship" ] || _em_ship="$_em_cfg"
  _em_schema="$(cat "$_em_mod/build_manifest.json" "$_em_mod/runtime/build_manifest.json" 2>/dev/null | sed -n 's/.*"config_schema": *"\([0-9a-zA-Z]*\)".*/\1/p' | head -n 1)"
  {
    printf '# file\tkey\tvalue\tstock\n'
    printf '# schema=%s\n' "${_em_schema:--}"
    printf 'profile\tcurrent_profile\t%s\t-\n' "$(head -n 1 "$_em_mod/current_profile" 2>/dev/null | tr -cd 'A-Za-z0-9_.-' | cut -c1-24)"
    [ -s "$_em_cfg" ] && awk '
      function clean(v,   n, t) {
        if (v ~ /[A-Za-z][A-Za-z0-9_]*\.[A-Za-z]/ || (v ~ /,/ && v ~ /[A-Za-z]/)) { t = v; n = gsub(/[, ]+/, ",", t); return "list:" (t == "" ? 0 : n + 1) }
        if (length(v) > 40) return "long:" length(v)
        return v
      }
      /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
      { p = index($0, "="); if (p < 2) next
        k = substr($0, 1, p - 1); v = substr($0, p + 1); sub(/[[:space:]]+#.*$/, "", v)
        gsub(/[[:space:]]/, "", k); gsub(/^[ \t]+|[ \t\r]+$/, "", v) }
      FNR == NR { ship[k] = v; next }
      { cur[k] = v; if (!(k in ord)) { ord[k] = ++n; key[n] = k } }
      END { for (i = 1; i <= n; i++) { k = key[i]
        if ((k in ship) && ship[k] == cur[k]) continue
        printf "governor\t%s\t%s\t%s\n", k, clean(cur[k]), (k in ship) ? clean(ship[k]) : "-" } }' "$_em_ship" "$_em_cfg" 2>/dev/null
    [ -s "$_em_mod/features.conf" ] && awk -F'=' '/^[A-Z_]+=/ { v = $2; sub(/[^0-9].*$/, "", v); st = ($1 == "VENDOR_OVERLAY" || $1 == "SOTER_REPAIR") ? 0 : 1
      if (v != "" && v + 0 != st) printf "features\t%s\t%s\t%s\n", $1, v, st }' "$_em_mod/features.conf" 2>/dev/null
  } > "$LK_OUT_DIR/settings_snapshot.tsv" 2>/dev/null
  _em_zt() { [ -n "$1" ] && grep "^zone$1|" "$LK_OUT_DIR/thermal_zones.txt" 2>/dev/null | head -n 1 | cut -d'|' -f2; }
  _em_ps=/sys/class/power_supply/battery
  _em_r() { cat "$1" 2>/dev/null | head -n 1 | tr -cd '0-9-'; }
  {
    printf '# signal\tstate\tsource\tnote\n'
    _em_c="$(_em_zt "${TZ_CPU_PRIME:-}")"; [ -n "$_em_c" ] || _em_c="$(_em_zt "${TZ_CPU_PERF:-}")"
    if [ -n "$_em_c" ]; then printf 'cpu_temp\tok\tzone:%s\t-\n' "$_em_c"; else printf 'cpu_temp\tmissing\t-\tno_zone\n'; fi
    _em_s=""; for _em_z in "${TZ_SHELL_FRONT:-}" "${TZ_SHELL_BACK:-}" "${TZ_SYSTHERM6:-}" "${TZ_BOARD:-}"; do [ -n "$_em_s" ] || _em_s="$(_em_zt "$_em_z")"; done
    if [ -n "$_em_s" ]; then printf 'skin_temp\tok\tzone:%s\t-\n' "$_em_s"; else printf 'skin_temp\tmissing\t-\tno_zone\n'; fi
    case "${LK_GPU_BUSY_NODE:-}" in
      *kgsl*) printf 'gpu_load\tok\tkgsl\t-\n' ;; *mali*) printf 'gpu_load\tok\tmali\t-\n' ;;
      */kernel/gpu/*) printf 'gpu_load\tok\tkernel_gpu\t-\n' ;; *) printf 'gpu_load\tmissing\t-\tno_node\n' ;;
    esac
    _em_i="$(_em_r "$_em_ps/current_now")"; _em_st="$(head -n 1 "$_em_ps/status" 2>/dev/null | tr -cd 'A-Za-z')"
    if [ -n "$_em_i" ]; then
      _em_a="${_em_i#-}"; _em_u=ua; [ "$_em_a" -lt 10000 ] 2>/dev/null && _em_u=ma
      _em_sg=unknown
      if [ "$_em_st" = Discharging ] && [ "$_em_a" != 0 ]; then case "$_em_i" in -*) _em_sg=discharge_negative ;; *) _em_sg=discharge_positive ;; esac; fi
      printf 'battery_current\tok\tcurrent_now\tunit=%s,sign=%s\n' "$_em_u" "$_em_sg"
    else printf 'battery_current\tmissing\t-\tno_node\n'; fi
    _em_v="$(_em_r "$_em_ps/voltage_now")"
    if [ -n "$_em_v" ]; then printf 'battery_voltage\tok\tvoltage_now\tmv=%s\n' "$(( ${_em_v#-} / 1000 ))"; else printf 'battery_voltage\tmissing\t-\tno_node\n'; fi
    if [ -n "$(_em_r "$_em_ps/charge_counter")" ]; then printf 'charge_counter\tok\tcharge_counter\t-\n'; else printf 'charge_counter\tmissing\t-\tno_node\n'; fi
    _em_f="$(_em_r "$_em_ps/charge_full")"; _em_d="$(_em_r "$_em_ps/charge_full_design")"
    if [ -n "$_em_f" ] && [ "${_em_f#-}" -gt 0 ] 2>/dev/null; then printf 'full_capacity\tok\tcharge_full\tmah=%s,design_mah=%s\n' "$(( _em_f / 1000 ))" "$(( ${_em_d:-0} / 1000 ))"
    elif [ -n "$_em_d" ] && [ "${_em_d#-}" -gt 0 ] 2>/dev/null; then printf 'full_capacity\tok\tcharge_full_design\tmah=%s,design_mah=%s\n' "$(( _em_d / 1000 ))" "$(( _em_d / 1000 ))"
    else printf 'full_capacity\tmissing\t-\tno_node\n'; fi
    _em_cy="$(_em_r "$_em_ps/cycle_count")"
    [ -n "$_em_cy" ] && printf 'cycles\tok\tcycle_count\tn=%s\n' "$_em_cy"
    if [ -s "$LK_OUT_DIR/display_config.txt" ]; then printf 'refresh_rate\tok\tdisplay_config\t-\n'; else printf 'refresh_rate\tmissing\t-\tno_display_config\n'; fi
    if [ -r /sys/power/suspend_stats/success ]; then printf 'suspend_stats\tok\tsysfs\t-\n'
    elif [ -r /sys/kernel/debug/suspend_stats ] || [ -r /d/suspend_stats ]; then printf 'suspend_stats\tok\tdebugfs\t-\n'
    else printf 'suspend_stats\tmissing\t-\tno_node\n'; fi
    if [ -r "${ASB_LKS_ENERGY:-/sys/kernel/krilikd/energy}" ]; then printf 'kernel_energy\tok\tkrilikd\t-\n'; else printf 'kernel_energy\tmissing\t-\tno_krilikd\n'; fi
  } > "$LK_OUT_DIR/signal_passport.tsv" 2>/dev/null
  _em_g="$(head -n 1 "${ASB_LK_STATE_DIR:-/data/adb/asb/logkit}/capture_goal" 2>/dev/null | tr -cd 'a-z')"
  case "$_em_g" in night|day|game|check) printf 'goal=%s\n' "$_em_g" > "$LK_OUT_DIR/capture_goal.txt" 2>/dev/null ;; esac
  return 0
}

LK_AUDIO_PLAY=0
LK_AUDIO_ROUTE="none"
# ── config change watcher ──────────────────────────────────────────────────
# What the user toggled, and when.
#
# Every trace here recorded what the DEVICE did; nothing recorded what the USER did to
# it. So a capture would show battery drain doubling at 14:07 with no way to tell that
# the profile was switched at 14:06, and reading a full-day trace meant asking the tester
# to remember which switches they touched. This watches governor.conf, features.conf and
# the active profile, and writes one line per changed key with old and new values, on the
# same epoch clock as every other trace so the two can be lined up directly.
lk_config_watch_init() {
  # The copy to compare with is the whole governor.conf: app lists, the private DNS server. It stays
  # in ASB's own directory - the capture folder is what a tester sends. Older recorders kept it in
  # there, and the update that brings this one files that copy with the epoch it closes.
  LK_CFG_SNAP="${ASB_LK_STATE_DIR:-/data/adb/asb/logkit}/cfg_snapshot"
  for _cw in "$LK_OUT_DIR/.cfg_snapshot" "$LK_OUT_DIR"/epochs/*/.cfg_snapshot; do
    [ -d "$_cw" ] && rm -rf "$_cw" 2>/dev/null
  done
  mkdir -p "$LK_CFG_SNAP" 2>/dev/null || true
  LK_CFG_MOD="${LK_MODDIR:-$(lk_resolve_moddir)}"
  if [ "${LK_RESUME:-0}" = 1 ] && [ -s "$LK_OUT_DIR/config_changes.txt" ]; then
    for _cw in "$LK_CFG_MOD/config/governor.conf:governor" \
               "$LK_CFG_MOD/features.conf:features"; do
      _cwf="${_cw%%:*}"; _cwn="${_cw##*:}"
      [ -f "$_cwf" ] && [ ! -f "$LK_CFG_SNAP/$_cwn" ] && cp -f "$_cwf" "$LK_CFG_SNAP/$_cwn" 2>/dev/null
    done
    LK_CFG_PROFILE_PREV="$(cat "$LK_CFG_MOD/current_profile" 2>/dev/null)"
    return 0
  fi
  true > "$LK_OUT_DIR/config_changes.txt" 2>/dev/null
  # "file", not "source".
  #
  # The column holds which config file the key lives in - governor.conf or features.conf -
  # and it was labelled "source", which reads as who made the change. A row saying
  # "source=governor, anim_speed 4 -> 3" sent me looking through the governor for code
  # that writes a user-owned key; there is none, and there never was. The module only
  # reads it.
  echo "epoch|datetime|file|key|old|new" >> "$LK_OUT_DIR/config_changes.txt"
  LK_CFG_MOD="${LK_MODDIR:-$(lk_resolve_moddir)}"
  for _cw in "$LK_CFG_MOD/config/governor.conf:governor" \
             "$LK_CFG_MOD/features.conf:features"; do
    _cwf="${_cw%%:*}"; _cwn="${_cw##*:}"
    [ -f "$_cwf" ] && cp -f "$_cwf" "$LK_CFG_SNAP/$_cwn" 2>/dev/null
  done
  LK_CFG_PROFILE_PREV="$(cat "$LK_CFG_MOD/current_profile" 2>/dev/null)"
}

lk_config_watch_row() {
  [ -n "$LK_CFG_SNAP" ] || return 0
  # The tick's own stat (lk_epoch_runtime_guard) has both files: inode, size, mtime and ctime of
  # the last look that found nothing new mean there is nothing to compare.
  _cwv="${LK_CFG_SIG:-}"
  [ -z "$_cwv" ] || [ "$_cwv" != "${LK_CFG_SIG_SEEN:-}" ] || _cwv=seen
  [ "$_cwv" = seen ] || LK_CFG_SIG_SEEN="$_cwv"
  [ "$_cwv" = seen ] || for _cw in "$LK_CFG_MOD/config/governor.conf:governor" \
             "$LK_CFG_MOD/features.conf:features"; do
    _cwf="${_cw%%:*}"; _cwn="${_cw##*:}"
    [ -f "$_cwf" ] || continue
    _cwp="$LK_CFG_SNAP/$_cwn"
    if [ ! -f "$_cwp" ]; then cp -f "$_cwf" "$_cwp" 2>/dev/null; LK_CFG_SIG_SEEN=""; continue; fi
    cmp -s "$_cwf" "$_cwp" 2>/dev/null && continue
    LK_CFG_SIG_SEEN=""
    lk_row_time; _cwe="$LK_TS_E"; _cwd="$LK_TS_D"
    # Key-level diff, so the line says what changed rather than that something did.
    # A DNS server is written as "hostname": the time of the change matters, the name identifies.
    awk -F= -v E="$_cwe" -v D="$_cwd" -v SRC="$_cwn" '
      function v(k, x) { return k ~ /_host$/ && x ~ /[.]/ ? "hostname" : x }
      NR==FNR {
        if ($0 ~ /^[[:space:]]*[A-Za-z_]+=/) { k=$1; sub(/^[[:space:]]+/,"",k); old[k]=$2 }
        next
      }
      $0 ~ /^[[:space:]]*[A-Za-z_]+=/ {
        k=$1; sub(/^[[:space:]]+/,"",k)
        if (!(k in old))      printf "%s|%s|%s|%s|(absent)|%s\n", E, D, SRC, k, v(k, $2)
        else if (old[k]!=$2)  printf "%s|%s|%s|%s|%s|%s\n",       E, D, SRC, k, v(k, old[k]), v(k, $2)
        seen[k]=1
      }
      END { for (k in old) if (!(k in seen)) printf "%s|%s|%s|%s|%s|(removed)\n", E, D, SRC, k, v(k, old[k]) }
    ' "$_cwp" "$_cwf" >> "$LK_OUT_DIR/config_changes.txt" 2>/dev/null
    cp -f "$_cwf" "$_cwp" 2>/dev/null
  done

  lk_rd "$LK_CFG_MOD/current_profile"; _cwpr="$LK_RV"
  if [ "$_cwpr" != "$LK_CFG_PROFILE_PREV" ]; then
    lk_row_time; _cwe="$LK_TS_E"; _cwd="$LK_TS_D"
    echo "${_cwe}|${_cwd}|profile|current_profile|${LK_CFG_PROFILE_PREV:-?}|${_cwpr:-?}" \
      >> "$LK_OUT_DIR/config_changes.txt" 2>/dev/null
    LK_CFG_PROFILE_PREV="$_cwpr"
  fi
}

# ── charging detail ────────────────────────────────────────────────────────
# The battery trace carries current and temperature, which is enough to see THAT a
# charge happened and not much about HOW. This adds what the charger itself is doing:
# the negotiated type, the input and constant-current limits (these are what the OEM
# thermal engine actually pulls back when the phone warms up), charge_counter for a
# real mAh delta, and the health/cycle fields. Only sampled while plugged in, so it
# costs nothing for the rest of the day.
lk_charge_trace_header() {
  echo "epoch|datetime|status|charge_type|usb_type|online_usb|online_wl|bat_pct|bat_mA|bat_uV|bat_dC|chg_counter_uAh|chg_full_uAh|icl_uA|ccc_max_uA|vbus_uV|health|cycles|skin_c|fsm_state|profile" \
    > "$LK_OUT_DIR/charge_trace.txt" 2>/dev/null
}

lk_charge_trace_row() {
  lk_rd /sys/class/power_supply/battery/status; _cst="$LK_RV"
  # Rows while battery protection holds the level with the cable in too (fix148): status
  # "Not charging", 0 mA - the report counts them apart.
  case "$(lk_power_state "$_cst")" in
    battery) return 0 ;;
  esac
  lk_row_time; _ce="$LK_TS_E"; _cd="$LK_TS_D"
  lk_rd /sys/class/power_supply/battery/charge_type; _ctype="$LK_RV"
  _cusb=""
  for _u in /sys/class/power_supply/usb/usb_type /sys/class/power_supply/usb/real_type; do
    [ -f "$_u" ] && { lk_rd "$_u"; _cusb="$LK_RV"; break; }
  done
  lk_rd /sys/class/power_supply/usb/online; _conu="$LK_RV"
  lk_rd /sys/class/power_supply/wireless/online; _conw="$LK_RV"
  _cicl=""
  for _i in /sys/class/power_supply/usb/input_current_limit \
            /sys/class/power_supply/main/input_current_limit; do
    [ -f "$_i" ] && { lk_rd "$_i"; _cicl="$LK_RV"; break; }
  done
  _cccc=""
  for _i in /sys/class/power_supply/battery/constant_charge_current_max \
            /sys/class/power_supply/main/constant_charge_current_max; do
    [ -f "$_i" ] && { lk_rd "$_i"; _cccc="$LK_RV"; break; }
  done
  lk_rd /sys/class/power_supply/usb/voltage_now; _cvbus="$LK_RV"
  lk_status_fields; _cskin="$LKJ_skin_c"; _cfs="$LKJ_state"; _cpf="$LKJ_profile"
  _crow=""
  for _i in capacity current_now voltage_now temp charge_counter charge_full; do
    lk_rd "/sys/class/power_supply/battery/$_i"; _crow="$_crow|$LK_RV"
  done
  lk_rd /sys/class/power_supply/battery/health; _chl="$LK_RV"
  lk_rd /sys/class/power_supply/battery/cycle_count; _ccy="$LK_RV"
  echo "$_ce|$_cd|${_cst:-?}|${_ctype:-?}|${_cusb:-?}|${_conu:-?}|${_conw:-?}$_crow|${_cicl:-?}|${_cccc:-?}|${_cvbus:-?}|$_chl|$_ccy|${_cskin:-?}|${_cfs:-?}|${_cpf:-?}" \
    >> "$LK_OUT_DIR/charge_trace.txt" 2>/dev/null
}

# ── ASB runtime features ───────────────────────────────────────────────────
# Camera hold, modem LPM and the DSP were all added without anything recording them, so
# a trace could show a thermal excursion during a recording with no indication the camera
# guard was even engaged. These are one read each from tmpfs or a property.
lk_asb_feature_header() {
  echo "epoch|datetime|camera_hold|lpm_mode|dsp_enable|dsp_gain_mb|dsp_abi|thermal_veto|battery_lean|swappiness|uclamp_fg_max|fg_cpus" \
    > "$LK_OUT_DIR/asb_features.txt" 2>/dev/null
}

# Field names here must match the state file exactly.
#
# This row asked for "thermal_veto" while the governor publishes "smart_thermal_veto", so
# the column came out empty in every capture ever taken - and the veto is what decides
# whether the interactive bonus is suppressed under heat. A silent miss, because a name
# that matches nothing reads the same as a feature that never fires.
lk_asb_feature_row() {
  lk_row_time; _fe="$LK_TS_E"; _fd="$LK_TS_D"
  lk_state_fields camera_hold smart_thermal_veto smart_battery_lean
  # The library is searched once per recorder: it is hundreds of KB, and it can only change with
  # a restart.
  if [ -n "${LK_DSP_ABI:-}" ]; then _fabi="$LK_DSP_ABI"
  elif [ -f /vendor/lib64/soundfx/libz_asbdsp.so ]; then
    if grep -aq 'ASB createEffect' /vendor/lib64/soundfx/libz_asbdsp.so 2>/dev/null; then _fabi="aidl"
    else _fabi="legacy"; fi
    LK_DSP_ABI="$_fabi"
  else _fabi="?"; fi
  # Strip the field separator out of the value, do not let it split the row.
  #
  # /dev/.asb/lpm_mode holds "normal|handover=1|active=1" - three pipes inside ONE
  # field. The row then carried 14 columns against a 12-column header, and every
  # reader after that point was off by two: an audit read thermal_veto as a constant
  # 2500 and asked what the number meant. It is dsp_gain_mb, in the wrong column.
  #
  # Replacing the separator with a comma keeps the value readable and the row parsable.
  #
  # Kept OUTSIDE the printf. A comment line inside a backslash-continued command ends
  # the command: printf ran with three of its twelve arguments, the rest executed as a
  # separate command ("Permission denied"), and not one data row was ever written -
  # asb_features.txt held only its header, and the ASB COST block, which requires more
  # than one line in that file, never appeared in any report.
  #
  # The DSP column costs a `dumpsys media.audio_flinger` when the DSP is on. On a screen-off
  # tick with nothing playing (LK_TICK_OFF=1, asb_log_full_day.sh) the last reading stands:
  # nothing can attach or detach an effect then, and the recorder should not pay a binder dump
  # for it while the phone is trying to sleep.
  if [ "${LK_TICK_OFF:-0}" = 1 ] && [ "${LK_AUDIO_PLAY:-0}" != 1 ] && [ -n "${LK_DSP_LIVE_LAST:-}" ]; then
    _fdsp="$LK_DSP_LIVE_LAST"
  else
    _fdsp="$(lk_dsp_live_state)"; LK_DSP_LIVE_LAST="$_fdsp"
  fi
  lk_rd /dev/.asb/lpm_mode
  _flpm="$LK_RV"; while :; do case "$_flpm" in *'|'*) _flpm="${_flpm%%\|*},${_flpm#*\|}" ;; *) break ;; esac; done
  _fgain="$(getprop persist.asb.dsp.gain_mb 2>/dev/null)"
  lk_slurp /proc/sys/vm/swappiness; _fsw="$LK_RV"   # not lk_rd: see there
  lk_rd /dev/cpuctl/foreground/cpu.uclamp.max; _fuc="$LK_RV"
  lk_rd /dev/cpuset/foreground/cpus; _fcp="$LK_RV"
  echo "$_fe|$_fd|${LKV_camera_hold%%=*}|$_flpm|$_fdsp|$_fgain|$_fabi|${LKV_smart_thermal_veto%%=*}|${LKV_smart_battery_lean%%=*}|$_fsw|$_fuc|$_fcp" \
    >> "$LK_OUT_DIR/asb_features.txt" 2>/dev/null
}

lk_sample_audio() {
  LK_AUDIO_PLAY=0
  LK_AUDIO_ROUTE="none"
  # The dump goes straight from dumpsys into awk. Not through a variable (L12: past 128 KB on the
  # OP15 toybox printf fails on it and it read as no audio at all), and no longer through a file:
  # that was the whole dump written to shared storage and deleted again on every tick.
  # A live player only: "AudioPlaybackConfiguration piid:.. state:started". The event history
  # further down the same dump records past starts ("player piid:63 state:started" on older
  # releases), and matching those labelled phases as audio after playback had stopped.
  # The media route is the "Devices:" line of the STREAM_MUSIC block, the same source the
  # DSP route watcher now uses; joining every stream's Devices line let a ring or alarm
  # route stand in for the music. The joined form stays as the fallback.
  # Audio mode and its owner: MODE_IN_COMMUNICATION / IN_CALL is what pulls a headset onto
  # the call link, and the owner names the app that asked. audio.mode was printed in every
  # Bluetooth snapshot and never filled in.
  # Android 16 prints "- Actual mode = MODE_NORMAL" and the owner on the lines after
  # "- Mode owner:" (fix178) - both read empty in every snapshot of a CPH2769 capture with 70
  # call-link (SCO) openings, so nothing said which app pulled the headset onto the call link.
  # All four in one pass, a line each: the dump was read seven times over on every tick.
  # Without a music route: every "Devices:" line, and without those the lines that name a route.
  _ad4="$(lk_dumpsys audio 2>/dev/null | awk '
      !dv { L[NR] = $0 }
      /^[[:space:]]*[Dd][Ee][Vv][Ii][Cc][Ee][Ss]:/ { dv = 1; ds = ds " " tolower($0) }
      /AudioPlaybackConfiguration .*state:started/ { play = 1 }
      !md && m && /^[[:space:]]*- STREAM_/ && !/- STREAM_MUSIC:/ { md = 1 }
      /^[[:space:]]*- STREAM_MUSIC:/ { m = 1 }
      !md && m && !/- STREAM_MUSIC:/ && /Devices:/ { rl = tolower($0); md = 1 }
      !mo && /Actual mode =|mode \(internal\)|mode \(external\)|mMode/ { mo = 1; if (match($0, /MODE_[A-Z_]+/)) mode = substr($0, RSTART, RLENGTH) }
      !od && /[Mm]ode owner/ { s = $0; sub(/.*[Mm]ode owner:?[ \t]*/, "", s); if (s != "") { o = s; od = 1 }; own = 1; next }
      !od && own && NF { s = $0; sub(/^[ \t]+/, "", s); o = s; od = 1 }
      END {
        if (!NR) exit
        if (rl == "") rl = ds
        if (rl == "" && !dv) for (i = 1; i <= NR; i++) { s = tolower(L[i])
          if (s ~ /bt_sco|bluetooth_sco|ble_headset|ble_speaker|ble_broadcast|le_audio|bt_a2dp|bluetooth_a2dp|usb_headset|usb_device|headset|headphone|wired|speaker|earpiece/) rl = rl " " s }
        print play + 0; print rl; print mode; print substr(o, 1, 120) }')"
  if [ -z "$_ad4" ]; then export LK_AUDIO_PLAY LK_AUDIO_ROUTE; return 0; fi
  LK_AUDIO_DUMP_OK=1
  [ "${_ad4%%[!0-9]*}" = 1 ] && LK_AUDIO_PLAY=1
  _anl='
'
  # The substitution drops empty lines at the end: put them back before the first cut, or a dump
  # with none of the three leaves its player flag as the route line.
  _ad4="$_ad4$_anl$_anl$_anl$_anl"; _ad4="${_ad4#*"$_anl"}"
  _rl="${_ad4%%"$_anl"*}"; _ad4="${_ad4#*"$_anl"}"
  LK_AUDIO_MODE="${_ad4%%"$_anl"*}"; _ad4="${_ad4#*"$_anl"}"
  LK_AUDIO_MODE_OWNER="${_ad4%%"$_anl"*}"
  # bt_sco is the call profile (HFP): an app opened a voice channel (VoIP call, voice note,
  # assistant) and the headset was switched from A2DP to the call link. It printed as
  # route=none, which read like a dropped headset when it was the profile switch that
  # precedes the "reconnect" users hear when the call ends.
  case "$_rl" in
    *bt_sco*|*bluetooth_sco*) LK_AUDIO_ROUTE="bt_sco" ;;
    *ble_headset*|*ble_speaker*|*ble_broadcast*|*le_audio*) LK_AUDIO_ROUTE="bt_le" ;;
    *bt_a2dp*|*bluetooth_a2dp*) LK_AUDIO_ROUTE="bt" ;;
    *usb_headset*|*usb_device*) LK_AUDIO_ROUTE="usb" ;;
    *headset*|*headphone*|*wired*) LK_AUDIO_ROUTE="wired" ;;
    *speaker*|*earpiece*) LK_AUDIO_ROUTE="speaker" ;;
  esac
  export LK_AUDIO_PLAY LK_AUDIO_ROUTE LK_AUDIO_MODE LK_AUDIO_MODE_OWNER
}

# The output threads that play something right now, out of `dumpsys media.audio_flinger`, and what
# their tracks lost to underruns. The threads come idle ones first, so the head of the dump never
# reached the one that plays. The track row is matched by its shape - server position in hex,
# buffer, ready, fill letter, underrun frames - and not by column: the optional track type and the
# space inside "pid/  uid" shift the columns. AudioFlinger's Local log repeats the table for tracks
# long gone; only the "N Tracks" one is live. stdin: the dump; $1: audio_xrun.tsv to append to;
# $2: "epoch<TAB>boot<TAB>phase<TAB>route<TAB>state". stdout: one line per thread.
lk_af_playing() {
  awk -v out="$1" -v pre="$2" '
    function flush(   i) {
      if (nm != "" && na > 0) {
        printf "  af_thread name=%s type=%s rate=%s format=%s standby=%s effect_chains=%d active_tracks=%d underrun_frames=%s mixer_underruns=%s\n", \
          nm, ty, rt, fm, sb, ec, na, (bad ? "not_exposed" : uf), mx
        for (i = 1; i <= na; i++) printf "%s\t%s\t%s\t%s\t%s\n", pre, nm, ty, row[i], mx >> out
        shown++
      }
      nm = ""; na = 0; uf = 0; bad = 0; live = 0; ec = 0; ty = rt = fm = sb = mx = "-"
    }
    BEGIN { flush() }
    /^[ \t]*Output thread / { flush(); nm = $0; if (sub(/.*, name /, "", nm)) sub(/,.*/, "", nm); else nm = "?"
      ty = $0; if (sub(/.* type [^(]*\(/, "", ty)) sub(/\).*/, "", ty); else ty = "-"; next }
    /^[ \t]*[A-Z][A-Za-z]* thread 0x/ && !/FastMixer/ { flush(); next }
    nm == "" { next }
    /^ *Standby: / { sb = $2; next }
    /^ *Sample rate: / { rt = $3; next }
    /^ *HAL format: / { fm = $0; sub(/.*AUDIO_FORMAT_/, "", fm); sub(/\).*/, "", fm); gsub(/[ \t]/, "", fm); next }
    /numTracks=.* underruns=[0-9]/ { mx = $0; sub(/.* underruns=/, "", mx); sub(/[^0-9].*/, "", mx); next }
    /^ *[0-9]+ Tracks/ { live = 1; next }
    /Effect Chains/ { ec = $1 + 0; live = 0; next }
    /Local log/ { live = 0; next }
    !live { next }
    / F Underruns/ { hdr = 1; next }
    {
      a = 0
      for (i = 2; i <= NF && i <= 5; i++) if ($i == "yes") { a = i; break }
      if (!a) next
      u = "not_exposed"; r = "-"
      for (i = a + 1; i < NF; i++) if (length($i) == 8 && length($(i + 1)) == 8 && ($i $(i + 1)) ~ /^[0-9A-F]+$/) { r = $(i + 2); break }
      if (hdr) for (i = NF - 4; i > a; i--)
        if (length($i) == 8 && $i ~ /^[0-9A-F]+$/ && $(i + 1) ~ /^[0-9]+[re]?$/ && $(i + 2) ~ /^[0-9]+$/ && $(i + 3) ~ /^[IfFA?]$/ && $(i + 4) ~ /^[0-9]+[<*?]?$/) {
          u = $(i + 4); sub(/[^0-9]$/, "", u); break }
      if (u == "not_exposed") bad = 1; else uf += u
      row[++na] = $(a - 1) "\t" r "\t" u
    }
    END { flush(); if (!shown) print "  <no output thread has an active track>" }'
}

lk_snapshot_audio() {
  _tag="$1"
  _af="$LK_OUT_DIR/audio_trace.txt"
  # One dump for every reading of AudioFlinger below.
  _lk_afd="$(lk_dumpsys_file media.audio_flinger)"
  {
    echo "===== AUDIO [$_tag] $(date -u '+%Y-%m-%dT%H:%M:%SZ') play=$LK_AUDIO_PLAY route=$LK_AUDIO_ROUTE ====="
    echo "# ASB audio / offload provenance (requested versus published state)"
    _acfg() { grep -E "^[[:space:]]*$1=" "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/^[^=]*=//' | tr -d ' \r'; }
    echo "  asb.bt_a2dp_offload.requested = $(_acfg bt_a2dp_offload)"
    echo "  asb.dsp.enable = $(lk_get_prop persist.asb.dsp.enable)"
    echo "  asb.dsp.route_published = $(lk_get_prop persist.asb.dsp.route)"
    # Whether the configured outputs cover that route, and why not. Printed directly: the
    # features column derived from these read 0 in every row of a capture whose route was
    # bt with outputs=bt, and without the raw values there was no telling "not allowed"
    # from "property never written".
    echo "  asb.dsp.route_allowed = $(lk_get_prop persist.asb.dsp.route_allowed)"
    echo "  asb.dsp.inactive_reason = $(lk_get_prop persist.asb.dsp.inactive_reason)"
    echo "  asb.dsp.outputs = $(lk_get_prop persist.asb.dsp.outputs)"
    echo "  asb.dsp.gain_requested_mb = $(lk_get_prop persist.asb.dsp.gain_requested_mb)"
    echo "  asb.dsp.gain_applied_mb = $(lk_get_prop persist.asb.dsp.gain_applied_mb)"
    echo "  asb.dsp.gain_live_mb = $(lk_get_prop persist.asb.dsp.gain_mb)"
    # 14.12 (group log L-ab6602): "the ringtone DSP did not apply" had no evidence in the day log.
    echo "  asb.dsp.ring = requested_mb=$(lk_get_prop persist.asb.dsp.ring_requested_mb) live_mb=$(lk_get_prop persist.asb.dsp.ring_gain_mb) eq=$(lk_get_prop persist.asb.dsp.ring_eq) attacher=$(head -n 1 "${ASB_DSP_RING_STATE:-/dev/.asb/dsp_ring}" 2>/dev/null)"
    # fix135: why the gain is what it is (heat back-off decision), and what AudioFlinger does
    # with the effect - processing, idle, released, or SUSPENDED because an app enabled its
    # own effect on that output. One line each, so a capture can line them up with phases.
    echo "  asb.dsp.heat = $(tr '\n' ' ' < /dev/.asb/dsp_thermal 2>/dev/null)"
    if [ "$(lk_get_prop persist.asb.dsp.enable)" = "1" ] && [ -r "$MODDIR/runtime/asb_dsp_live.sh" ]; then
      . "$MODDIR/runtime/asb_dsp_live.sh"
      echo "  asb.dsp.effect_live = $(asb_dsp_live_state "$_lk_afd")"
    fi
    echo "# codec / offload props"
    for p in persist.bluetooth.a2dp_offload.disabled persist.vendor.bluetooth.a2dp_offload.disabled \
             persist.bluetooth.a2dp.optional_codecs_enabled persist.bluetooth.disableabsvol \
             persist.vendor.bluetooth.3rd.lhdcv5.support persist.bluetooth.aptxadaptive_offload.enabled \
             persist.vendor.audio.a2dp.hal.implementation persist.vendor.audio.ull.enabled; do
      echo "  $p = $(lk_get_prop "$p")"
    done
    # The one line here that describes the RUNNING pipeline, not its configuration.
    #
    # Everything above is requested state and capability - what the platform was asked to
    # do and what it can do. Neither proves where a stream is decoded. An AudioFlinger
    # offload/compress thread is useful live evidence, but its route association can remain
    # unknown; the state emitted below preserves that distinction for a valid future A/B.
    # It is written into every capture rather than a one-off asbdiag run because both sides
    # of an A/B experiment need the same evidence fields.
    _lk_af="$(cat "${_lk_afd:-/dev/null}" | grep -m1 -iE 'Offload|Compress' | sed 's/^[[:space:]]*//' | cut -c1-70)"
    _lk_pdis="$(lk_get_prop persist.bluetooth.a2dp_offload.disabled)"
    _lk_vdis="$(lk_get_prop persist.vendor.bluetooth.a2dp_offload.disabled)"
    echo "  audioflinger.thread = ${_lk_af:-<no offload/compress thread reported>}"
    # Tie the verdict to a port and a timestamp, not just to a thread name.
    #
    # "an offload thread exists" and "the stream playing right now uses it" are different
    # claims, and only the second is worth measuring. A thread can belong to another
    # output, or linger idle after playback stopped - so a capture that records the first
    # and calls it offload gives an A/B experiment a false baseline it cannot detect.
    #
    # The active track carries a portId; if that portId appears on an offload thread, the
    # association is verified rather than assumed. Where the dump does not expose it we say
    # unknown, which is the honest answer and keeps the field machine-readable.
    _lk_port="$(cat "${_lk_afd:-/dev/null}" \
                | grep -iE 'portId|port id' | grep -iE 'active|started' \
                | grep -oE '[0-9]+' | head -1)"
    _lk_ofport=""
    if [ -n "$_lk_port" ]; then
      cat "${_lk_afd:-/dev/null}" \
        | sed -n '/Offload/,/^$/p' | grep -q "$_lk_port" && _lk_ofport=1
    fi
    if [ -z "$_lk_af" ]; then
      echo "  active_stream_offload = not_verified (no offload thread at all)"
    elif [ -z "$_lk_port" ]; then
      echo "  active_stream_offload = unknown (this dump does not expose an active portId)"
    elif [ -n "$_lk_ofport" ]; then
      echo "  active_stream_offload = verified portId=$_lk_port at $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    else
      echo "  active_stream_offload = not_verified portId=$_lk_port is not on an offload thread"
    fi
    # A thread name alone does not prove that *Bluetooth A2DP* owns it: it can
    # belong to another output, and an idle thread can persist after playback.
    # Preserve that uncertainty explicitly so an eventual A/B experiment has no
    # false-positive baseline.
    if [ -n "$_lk_af" ] && { [ "$_lk_pdis" = "true" ] || [ "$_lk_vdis" = "true" ]; }; then
      echo "  offload.state = unknown (conflicting AudioFlinger/property evidence)"
    elif [ -n "$_lk_af" ] && [ "$LK_AUDIO_PLAY" = "1" ] && [ "$LK_AUDIO_ROUTE" = "bt" ]; then
      echo "  offload.state = AudioFlinger offload/compress observed during BT playback (route association unverified)"
    elif [ -n "$_lk_af" ]; then
      echo "  offload.state = AudioFlinger offload/compress thread present (not tied to active BT playback)"
    elif [ "$_lk_pdis" = "true" ] || [ "$_lk_vdis" = "true" ]; then
      echo "  offload.state = A2DP offload blocked by platform/vendor property"
    else
      echo "  offload.state = unknown"
    fi
    echo "# active players"
    lk_dumpsys audio 2>/dev/null | grep -iE 'state:started|usage=|content Type|piid:|AudioPlaybackConfiguration' | head -20 | lk_bt_redact_addr
    echo "# routing / devices"
    lk_dumpsys audio 2>/dev/null | grep -iE 'Devices for|Device for|Sink:|Communication device|mConnectedDevices|routed|BLE_|A2DP|SPEAKER|WIRED' | head -20 | lk_bt_redact_addr
    echo "# stream volumes"
    lk_dumpsys audio 2>/dev/null | grep -iE 'STREAM_MUSIC|Current:|Muted:|- STREAM_' | head -14
    # What Android itself does to the level on headphones and Bluetooth (fix145): the safe
    # media volume state, sound dose (CSD) and absolute volume. A CPH2691 user: "Bluetooth
    # got quieter - half volume used to be enough, now the maximum is barely audible", on two
    # headsets and a car - and no capture said whether Android was capping the stream.
    echo "# volume limits (safe media volume, sound dose, absolute volume)"
    lk_dumpsys audio 2>/dev/null | grep -iE 'safe_?media|safemedia|csd|sound_?dose|absolute_?vol|absvol' \
      | sed 's/^[[:space:]]*/  /' | cut -c1-180 | head -12
    echo "# bt codec"
    # Android 16 prints its feature flags ("[■]: a2dp_lhdc_api") and one connection-policy
    # line per bonded device first: they filled all 20 lines in every BT section of capture
    # 13290 and the codec in use never showed (fix148).
    lk_dumpsys bluetooth_manager 2>/dev/null | lk_bt_dump_filter \
      | grep -iE 'codec|sample_?rate|bits_?per|channel_?mode|LHDC|LDAC|aptX|SBC|AAC|state: connected|mIsPlaying' | head -20 | cut -c1-260
    echo "# audioflinger threads with an active track"
    if [ -n "$_lk_afd" ]; then
      case "$_tag" in enter:*) _lk_xph="${_tag#enter:}" ;; *) _lk_xph="${LK_PHASE_OUT:-}" ;; esac
      _lk_xst="$(lk_state_kv state)"
      [ -s "$LK_OUT_DIR/audio_xrun.tsv" ] \
        || printf '# epoch\tboot\tphase\troute\tfsm_state\tthread\ttype\ttrack\ttrack_rate\tunderrun_frames\tmixer_underruns\n' > "$LK_OUT_DIR/audio_xrun.tsv"
      lk_af_playing "$LK_OUT_DIR/audio_xrun.tsv" "$(printf '%s\t%s\t%s\t%s\t%s' "$(date +%s)" \
        "$(cut -c1-8 "${ASB_LK_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}" 2>/dev/null)" "${_lk_xph:--}" "$LK_AUDIO_ROUTE" "${_lk_xst:--}")" < "$_lk_afd"
    else
      echo "  <no dump>"
    fi
    echo "# alsa pcm status"
    for c in /proc/asound/card*/pcm*/sub*/status; do
      [ -r "$c" ] || continue
      echo "  $c:"; sed 's/^/    /' "$c" 2>/dev/null
    done | head -30
    echo ""
  } >> "$_af" 2>/dev/null || true
  [ -z "$_lk_afd" ] || rm -f "$_lk_afd" 2>/dev/null
}

# Reuse the existing recorder cadence; emit only observed changes.  The saved
# plan is the last successfully applied Smart request, not the current intent.
lk_io_scheduler_capture() {
  _lkio_epoch="$1"; _lkio_phase="$2"; _lkio_root="${ASB_LK_IO_BLOCK_ROOT:-/sys/block}"
  _lkio_plan_file="${ASB_LK_IO_PLAN:-/data/adb/asb/io_scheduler/smart.plan}"
  _lkio_mode=unknown; _lkio_profile=unknown
  _lkio_mod="${LK_MODDIR:-${MODDIR:-/data/adb/modules/AutoSystemBoost}}"
  if [ -r "$_lkio_mod/config/governor.conf" ]; then
    while IFS= read -r _lkio_line; do
      case "$_lkio_line" in io_scheduler=*)
        _lkio_candidate="${_lkio_line#io_scheduler=}"
        case "$_lkio_candidate" in ''|*[!a-z0-9_-]*) : ;; *) _lkio_mode="$_lkio_candidate" ;; esac
        break ;;
      esac
    done < "$_lkio_mod/config/governor.conf"
  fi
  if [ -r "$_lkio_mod/current_profile" ]; then
    IFS= read -r _lkio_candidate < "$_lkio_mod/current_profile" || :
    case "${_lkio_candidate:-}" in stock|smart|balanced|battery|performance) _lkio_profile="$_lkio_candidate" ;; esac
  fi
  _lkio_plan=unknown
  if [ -r "$_lkio_plan_file" ]; then
    IFS=' ' read -r _lkio_hint _lkio_screen _lkio_extra < "$_lkio_plan_file" || :
    case "${_lkio_hint:-}:${_lkio_screen:-}:${_lkio_extra:-}" in
      [0-4]:[01]:) _lkio_plan="${_lkio_hint},${_lkio_screen}" ;;
    esac
  fi
  _lkio_rows=''
  for _lkio_dir in "$_lkio_root"/*; do
    [ -d "$_lkio_dir/queue" ] || continue
    _lkio_name="${_lkio_dir##*/}"
    case "$_lkio_name" in sd[a-z]*|mmcblk[0-9]*|nvme[0-9]*n[0-9]*|dm-[0-9]*) ;; *) continue ;; esac
    case "$_lkio_name" in *[!A-Za-z0-9_-]*) continue ;; esac
    [ -r "$_lkio_dir/queue/scheduler" ] || continue
    IFS= read -r _lkio_opts < "$_lkio_dir/queue/scheduler" || continue
    case "$_lkio_opts" in *[!A-Za-z0-9_\[\]\ -]*) continue ;; esac
    case "$_lkio_name:$_lkio_opts" in dm-[0-9]*:none) continue ;; esac   # a mapped volume with no scheduler of its own
    _lkio_rows="${_lkio_rows}${_lkio_name}=${_lkio_opts};"
  done
  [ -n "$_lkio_rows" ] || _lkio_rows=unavailable
  _lkio_sig="${_lkio_phase}|${_lkio_profile}|${_lkio_mode}|${_lkio_plan}|${_lkio_rows}"
  [ "$_lkio_sig" != "${LK_IO_LAST_SIG:-}" ] || return 0
  if [ ! -s "$LK_OUT_DIR/io_scheduler_trace.tsv" ]; then
    printf 'epoch|phase|profile|configured_mode|last_applied_hint,screen|observed_queues\n' >> "$LK_OUT_DIR/io_scheduler_trace.tsv" || return 1
  fi
  printf '%s|%s|%s|%s|%s|%s\n' "$_lkio_epoch" "$_lkio_phase" "$_lkio_profile" "$_lkio_mode" "$_lkio_plan" "$_lkio_rows" >> "$LK_OUT_DIR/io_scheduler_trace.tsv" || return 1
  LK_IO_LAST_SIG="$_lkio_sig"
}

lk_snapshot_kernel() {
  _tag="$1"
  _kf="$LK_OUT_DIR/kernel_params.txt"
  {
    echo "===== KERNEL [$_tag] $(date -u '+%Y-%m-%dT%H:%M:%SZ') ====="
    echo "# identity"
    echo "  uname_r: $(uname -r)"
    echo "  version: $(cat /proc/version 2>/dev/null)"
    echo "  cmdline: $(cat /proc/cmdline 2>/dev/null | cut -c1-400)"
    echo "  ksu: $(lk_have ksud && echo yes || echo no)"
    echo "# cpufreq per policy"
    for pol in /sys/devices/system/cpu/cpufreq/policy*; do
      [ -d "$pol" ] || continue
      echo "  $(basename "$pol"): gov=$(cat "$pol/scaling_governor" 2>/dev/null) cur=$(cat "$pol/scaling_cur_freq" 2>/dev/null) min=$(cat "$pol/scaling_min_freq" 2>/dev/null) max=$(cat "$pol/scaling_max_freq" 2>/dev/null) hwmax=$(cat "$pol/cpuinfo_max_freq" 2>/dev/null)"
      echo "    avail_gov: $(cat "$pol/scaling_available_governors" 2>/dev/null)"
      _sg="$pol/schedutil/rate_limit_us"
      [ -r "$_sg" ] && echo "    schedutil.rate_limit_us: $(cat "$_sg" 2>/dev/null)"
      _up="$pol/schedutil/up_rate_limit_us"
      [ -r "$_up" ] && echo "    schedutil.up/down: $(cat "$_up" 2>/dev/null)/$(cat "$pol/schedutil/down_rate_limit_us" 2>/dev/null)"
    done
    # OnePlus runs some games under its own sched_ext scheduler (HMBird II). While it is enabled the
    # fair class, so BORE and FAIR too, does not place those tasks. enable_seq counts the starts since boot.
    echo "# sched_ext (OnePlus HMBird)"
    _sx="${ASB_SCHED_EXT_DIR:-/sys/kernel/sched_ext}"
    if [ -d "$_sx" ]; then
      echo "  state=$(cat "$_sx/state" 2>/dev/null) ops=$(cat "$_sx/root/ops" 2>/dev/null) enable_seq=$(cat "$_sx/enable_seq" 2>/dev/null) switch_all=$(cat "$_sx/switch_all" 2>/dev/null)"
    else
      echo "  not in this kernel"
    fi
    echo "# kernel.sched"
    for k in sched_latency_ns sched_min_granularity_ns sched_wakeup_granularity_ns \
             sched_migration_cost_ns sched_util_clamp_min sched_util_clamp_max \
             sched_energy_aware sched_schedstats panic panic_on_oops hung_task_timeout_secs; do
      _v=$(cat "/proc/sys/kernel/$k" 2>/dev/null); [ -n "$_v" ] && echo "  kernel.$k = $_v"
    done
    echo "# cpu boost / walt (custom-kernel markers)"
    for w in /sys/module/cpu_boost/parameters /proc/sys/walt /sys/walt /sys/devices/system/cpu/walt; do
      [ -d "$w" ] || continue
      echo "  $w:"
      for f in "$w"/*; do [ -f "$f" ] && [ -r "$f" ] && echo "    $(basename "$f")=$(cat "$f" 2>/dev/null | tr '\n' ' ' | cut -c1-90)"; done
    done
    echo "# io scheduler"
    for b in /sys/block/*; do
      case "${b##*/}" in sd[a-z]*|mmcblk[0-9]*|nvme[0-9]*n[0-9]*|dm-[0-9]*) ;; *) continue ;; esac
      [ -r "$b/queue/scheduler" ] && echo "  $(basename "$b"): $(cat "$b/queue/scheduler" 2>/dev/null) read_ahead_kb=$(cat "$b/queue/read_ahead_kb" 2>/dev/null) nr_requests=$(cat "$b/queue/nr_requests" 2>/dev/null)"
    done
    echo "# thermal"
    echo "  zone0.policy: $(cat /sys/class/thermal/thermal_zone0/policy 2>/dev/null)"
    echo "  core_ctl present: $([ -d /sys/devices/system/cpu/cpu0/core_ctl ] && echo yes || echo no)"
    echo "# vm"
    for k in swappiness dirty_ratio dirty_background_ratio vfs_cache_pressure \
             watermark_boost_factor watermark_scale_factor min_free_kbytes page-cluster; do
      _v=$(cat "/proc/sys/vm/$k" 2>/dev/null); [ -n "$_v" ] && echo "  vm.$k = $_v"
    done
    echo "# zram / swap"
    echo "  swaps: $(cat /proc/swaps 2>/dev/null | tail -n +2 | tr '\n' ';')"
    for _zf in comp_algorithm disksize mem_limit max_comp_streams mm_stat io_stat; do
      [ -r "/sys/block/zram0/$_zf" ] && echo "  zram.$_zf: $(cat "/sys/block/zram0/$_zf" 2>/dev/null | tr '\n' ' ')"
    done
    echo "# memory PSI (read-only; unavailable means the kernel does not export PSI)"
    if [ -r /proc/pressure/memory ]; then
      sed 's/^/  psi.memory: /' /proc/pressure/memory 2>/dev/null
    else
      echo "  psi.memory: unavailable"
    fi
    echo ""
  } >> "$_kf" 2>/dev/null || true
}

# V67-test7 (13R: up from sleep every 8 s, three resumes of four from the Wi-Fi chip): what the chip
# woke the phone for. dumpsys wifi prints the driver's own counters since Wi-Fi started and the
# uids whose multicast lock counts now (Android ignores the lock of a cached app).
lk_wifi_wake() {   # $1 = file with dumpsys wifi
  awk '/^[ \t]*Wlan Wake Reasons:/ && !w {
      sub(/^[^:]*:[ \t]*/, ""); sub(/ *(cmdEventWakeCntArray|driverFWLocalWakeCntArray).*/, "")
      if ($0 ~ /^[A-Za-z0-9 ]+[0-9]$/) { print "  wifi_wake: " $0; w = 1 } }
    /^[ \t]*Active lock owners:/ && !m { sub(/^[^:]*:[ \t]*/, ""); if ($0 ~ /^[{}0-9=, ]*$/) { print "  multicast_active: " $0; m = 1 } }' "$1" 2>/dev/null
}

# Whether a 5G carrier is really in use, as far as the framework prints it. stdin = dumpsys
# telephony.registry. The data_rat line below says only what the status bar draws: on an LTE
# anchor "overrideNetwork=NR_NSA" is the icon, and the data RAT and the registered cell read
# LTE with and without an NR leg - a report claimed "LTE and 5G together in 5 of 5 checks" and
# the capture could neither confirm nor refute it. Two lines per phone slot, Android's own
# field names kept so a reader can match them:
#   nr_state:  the packet-data registration - nrState (Android prints **** on a user build),
#              the EN-DC / NR availability flags, carrier aggregation, the NR frequency range;
#   phys_chan: the physical channel list - per carrier its connection status, radio type,
#              band and downlink bandwidth. An NR entry here is a 5G carrier in use.
# Nothing else is taken from the dump: no cell or physical cell id, no channel number or
# frequency, no operator, subscriber or SIM field.
lk_nr_carrier_lines() {
  awk '
    function tok(s, re) { return match(s, re) ? substr(s, RSTART, RLENGTH) : "" }
    function add(o, v) { return v == "" ? o : (o == "" ? v : o " " v) }
    /^[ \t]*Phone Id=[0-9]+/ { ph = $0; sub(/.*Phone Id=/, "", ph); sub(/[^0-9].*/, "", ph) }
    index($0, "NetworkRegistrationInfo{") && !((ph "") in dn) {
      s = $0
      while ((i = index(s, "NetworkRegistrationInfo{")) > 0) {
        s = substr(s, i + 24); j = index(s, "NetworkRegistrationInfo{"); g = j ? substr(s, 1, j - 1) : s
        if (g !~ /domain=PS/ || g !~ /transportType=WWAN/) continue
        o = ""
        o = add(o, tok(g, "accessNetworkTechnology=[A-Z_0-9]+"))
        o = add(o, tok(g, "nrState=[A-Z_*]+"))
        o = add(o, tok(g, "isDcNrRestricted = (true|false)"))
        o = add(o, tok(g, "isNrAvailable = (true|false)"))
        o = add(o, tok(g, "isEnDcAvailable = (true|false)"))
        o = add(o, tok(g, "isUsingCarrierAggregation=(true|false)"))
        o = add(o, tok($0, "mNrFrequencyRange=-?[0-9]+"))
        if (o != "" && nn < 2) { printf "  nr_state: phone=%s %s\n", (ph == "" ? "?" : ph), o; dn[ph ""] = 1; nn++ }
        break
      }
    }
    index($0, "mPhysicalChannelConfigs=") && !((ph "") in dp) && np < 2 {
      s = substr($0, index($0, "mPhysicalChannelConfigs=") + 24)
      m = split(s, E, "}"); o = ""; c = 0
      for (i = 1; i <= m && c < 6; i++) {
        if (E[i] !~ /mConnectionStatus=/) continue
        e = tok(E[i], "mConnectionStatus=[A-Za-z]+")
        v = tok(E[i], "mNetworkType=[A-Za-z_0-9]+"); if (v == "") v = tok(E[i], "mRat=[0-9]+"); if (v != "") e = e "," v
        v = tok(E[i], "mBand=[0-9]+"); if (v != "") e = e "," v
        v = tok(E[i], "mCellBandwidthDownlinkKhz=[0-9]+"); if (v != "") e = e "," v
        o = o " {" e "}"; c++
      }
      printf "  phys_chan: phone=%s n=%d%s\n", (ph == "" ? "?" : ph), c, o; dp[ph ""] = 1; np++
    }
    END {
      if (!nn) print "  nr_state: not in this dump"
      if (!np) print "  phys_chan: not in this dump"
    }' 2>/dev/null
}

# The default routes of both families with the ramp and the first window each carries. IPv6 is
# listed because ASB sets the ramp on IPv4 routes only, and traffic prefers IPv6 where there is
# one. No address and no gateway is kept: an IPv6 one names the subscriber's line.
lk_default_routes() {
  _dr_ip=ip; [ -x /system/bin/ip ] && _dr_ip=/system/bin/ip
  for _dr_f in 4 6; do
    "$_dr_ip" "-$_dr_f" route show table all 2>/dev/null | awk -v F="$_dr_f" '
      $1 == "default" {
        dev = cc = cw = ""; ex = "no"
        for (i = 2; i < NF; i++) {
          if ($i == "dev") dev = $(i + 1); else if ($i == "congctl") cc = $(i + 1)
          else if ($i == "initcwnd") cw = $(i + 1); else if ($i == "expires") ex = "yes" }
        if (dev == "" || dev ~ /^(lo|dummy|ifb|vgate|sit|ip6tnl)/) next
        l = "  route_v" F ": dev=" dev " congctl=" (cc == "" ? "global" : cc) " initcwnd=" (cw == "" ? "-" : cw) (F == 6 ? " expires=" ex : "")
        if (!seen[l]++) print l; n++ }
      END { if (!n) print "  route_v" F ": none" }'
  done
}

lk_snapshot_network() {
  _tag="$1"
  _nf="$LK_OUT_DIR/network_trace.txt"
  {
    echo "===== NETWORK [$_tag] $(date -u '+%Y-%m-%dT%H:%M:%SZ') ====="
    echo "# data path"
    _ndr="$(ip route get 1.1.1.1 2>/dev/null | head -1)"
    echo "  default_route: $_ndr"
    lk_default_routes
    case "$_ndr" in *" dev "*) _ndv="${_ndr#* dev }"; _ndv="${_ndv%% *}" ;; *) _ndv="" ;; esac
    _ntc=tc; [ -x /system/bin/tc ] && _ntc=/system/bin/tc
    _nq="$([ -n "$_ndv" ] && "$_ntc" qdisc show dev "$_ndv" 2>/dev/null | awk '{ print $2; exit }')"
    echo "  active_queue: dev=${_ndv:-none} qdisc=${_nq:-unreadable}"
    echo "  up_ifaces: $(ip -o link show up 2>/dev/null | awk -F': ' '{print $2}' | tr '\n' ' ')"
    echo "# carrier / radio"
    echo "  operator: $(lk_get_prop gsm.operator.alpha) numeric: $(lk_get_prop gsm.operator.numeric) roaming: $(lk_get_prop gsm.operator.isroaming)"
    echo "  voice_type: $(lk_get_prop gsm.network.type) data_type: $(lk_get_prop gsm.data.network.type)"
    # The data RAT, from what the status bar itself draws.
    #
    # gsm.data.network.type does not exist on this ROM, so data_type above was empty in
    # every snapshot - and a capture with 1.4 GiB of screen-on video over mobile could not
    # say whether it ran on LTE or 5G, which differ a lot in modem cost while streaming.
    #
    # TelephonyDisplayInfo is the record SystemUI renders the network icon from: network=
    # is the radio actually carrying data, overrideNetwork= is the 5G NSA/advanced overlay
    # on top of an LTE anchor. nrState shows whether an NR leg is attached at all. One
    # dumpsys per hourly network snapshot, nothing in the poll loop.
    _tdi="$(lk_dumpsys telephony.registry 2>/dev/null \
            | grep -m1 -oE 'TelephonyDisplayInfo \{network=[A-Z_0-9]+, overrideNetwork=[A-Z_0-9]+' \
            | sed 's/TelephonyDisplayInfo {//')"
    _nrs="$(lk_dumpsys telephony.registry 2>/dev/null | grep -m1 -oE 'nrState=[A-Z_]+')"
    echo "  data_rat: ${_tdi:-unknown} ${_nrs:-}"
    _tr=$(lk_dumpsys telephony.registry 2>/dev/null)
    printf '%s\n' "$_tr" | grep -oE 'getRilVoiceRadioTechnology=[0-9]+\([A-Za-z]+\)' | head -1 | sed 's/^/  /'
    printf '%s\n' "$_tr" | grep -oE 'getRilDataRadioTechnology=[0-9]+\([A-Za-z]+\)' | head -1 | sed 's/^/  /'
    printf '%s\n' "$_tr" | grep -oE 'mDataConnectionState=-?[0-9]+' | head -1 | sed 's/^/  /'
    printf '%s\n' "$_tr" | grep -oE 'rssi=-?[0-9]+ rsrp=-?[0-9]+ rsrq=-?[0-9]+ rssnr=-?[0-9]+' | head -1 | sed 's/^/  lte: /'
    printf '%s\n' "$_tr" | grep -oE 'mBands=\[[0-9,]*\]|mEarfcn=[0-9]+|mBandwidth=[0-9]+' | head -3 | tr '\n' ' ' | sed 's/^/  cell: /'
    echo ""
    printf '%s\n' "$_tr" | lk_nr_carrier_lines
    echo "# wifi link"
    _wlf="$(lk_dumpsys_file wifi)"   # L12: a file, the wifi dump runs past 128 KB
    [ -n "$_wlf" ] && grep -m1 -oE 'Wi-Fi is [A-Za-z]+' "$_wlf" | sed 's/^/  /'
    _wll="$({ lk_cmd_wifi_status; [ -n "$_wlf" ] && cat "$_wlf"; } | lk_wifi_link)"
    _wlw=""; [ -n "$_wlf" ] && _wlw="$(lk_wifi_wake "$_wlf")"
    [ -n "$_wlf" ] && rm -f "$_wlf" 2>/dev/null
    echo "  link: ${_wll:-not connected, or the ROM printed no link line}"
    [ -n "$_wlw" ] && printf '%s\n' "$_wlw"
    case "$(iw dev wlan0 get power_save 2>/dev/null)" in
      *[Pp]"ower save: on"*) echo "  wifi_power_save: on" ;;
      *[Pp]"ower save: off"*) echo "  wifi_power_save: off" ;;
      *) echo "  wifi_power_save: unreadable" ;;
    esac
    echo "# tcp params (current, ASB may have tuned)"
    echo "  congestion: $(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)"
    echo "  tcp_rmem: $(cat /proc/sys/net/ipv4/tcp_rmem 2>/dev/null)"
    echo "  tcp_wmem: $(cat /proc/sys/net/ipv4/tcp_wmem 2>/dev/null)"
    echo "  rmem_max: $(cat /proc/sys/net/core/rmem_max 2>/dev/null) wmem_max: $(cat /proc/sys/net/core/wmem_max 2>/dev/null)"
    echo "  netdev_budget: $(cat /proc/sys/net/core/netdev_budget 2>/dev/null) backlog: $(cat /proc/sys/net/core/netdev_max_backlog 2>/dev/null)"
    echo "  mtu_probing: $(cat /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null) default_qdisc: $(cat /proc/sys/net/core/default_qdisc 2>/dev/null)"
    echo "  tcp_notsent_lowat: $(cat /proc/sys/net/ipv4/tcp_notsent_lowat 2>/dev/null) fastopen: $(cat /proc/sys/net/ipv4/tcp_fastopen 2>/dev/null)"
    echo "# ASB network provenance (requested / accepted / live)"
    _ncfg() { grep -E "^[[:space:]]*$1=" "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/^[^=]*=//' | tr -d ' \r'; }
    for _nk in net_congestion net_qdisc net_congestion_wifi net_congestion_mobile net_qdisc_wifi net_qdisc_mobile; do
      _nr="$(grep -E "^$_nk=" /data/adb/asb/net_apply_result 2>/dev/null | tail -1 | sed 's/^[^=]*=//' | tr -d ' \r')"
      # Nothing recorded for a key on auto is the normal state: auto asks for nothing.
      _nrq="$(_ncfg "$_nk")"
      [ -n "$_nr" ] || case "$_nrq" in ''|auto) _nr=auto ;; *) _nr=not_applied ;; esac
      echo "  $_nk: requested=$_nrq result=$_nr"
    done
    [ -r /data/adb/asb/net_stock.env ] && echo "  stock: $(tr '\n' ' ' < /data/adb/asb/net_stock.env)"
    echo "# rmnet / wlan counters"
    # Enumerate whatever the device actually has. The old fixed list stopped at
    # rmnet_data1 and silently omitted rmnet_data2 - which is exactly where the default
    # route lives on this modem, so the busiest interface never appeared in the log.
    for r in $(for _n in /sys/class/net/rmnet_data* /sys/class/net/rmnet_ipa* /sys/class/net/wlan*; do
                 [ -d "$_n" ] && basename "$_n"; done); do
      _d="/sys/class/net/$r"
      [ -d "$_d" ] && echo "  $r: oper=$(cat "$_d/operstate" 2>/dev/null) mtu=$(cat "$_d/mtu" 2>/dev/null) rx=$(cat "$_d/statistics/rx_bytes" 2>/dev/null) tx=$(cat "$_d/statistics/tx_bytes" 2>/dev/null)"
    done
    echo ""
  } >> "$_nf" 2>/dev/null || true
}


# ── opt-in Bluetooth reconnect recorder ────────────────────────────────────
# Disabled unless ASB_BT_RECONNECT_TRACE=1 is supplied to a full-day capture.
# It is evidence-only: no Bluetooth setting, profile, codec, route or power state
# is written. The tag list is deliberately narrow so an all-day capture does not
# become an expensive or privacy-hostile unfiltered logcat dump.
LK_BT_RECONNECT_ENABLED=0
LK_BT_RECONNECT_PID=""
LK_BT_RECONNECT_EVENTS=""
LK_BT_RECONNECT_SNAPSHOTS=""
LK_BT_RECONNECT_CONTEXT=""
LK_BT_RECONNECT_RAW=""
LK_BT_RECONNECT_EVENT_COUNT=0
LK_BT_RECONNECT_MAX_EVENTS="${ASB_BT_RECONNECT_MAX_EVENTS:-240}"
# A second budget, only for the rows that say the link or a profile came or went, and one for
# the raw file's lines that are not event rows (track starts/stops and repeats).
LK_BT_RECONNECT_LINK_EXTRA=200
LK_BT_RAW_EXTRA_MAX=2000
LK_REDACT_MARK="$(printf '\001')"

lk_bt_redact_addr() {
  # Device addresses are unnecessary for reconnect diagnosis and must not leave
  # the device in a shareable capture archive.
  #
  # Device names too (fix178): the AVRCP volume table prints "<addr> : <name> : <vol> : <state>",
  # and it matched the snapshot filter by its "NotConnected" - capture 30423 carried the user's
  # headphone model and his car's name in 38 snapshots, under a header saying addresses are
  # redacted. The name column is replaced; the volume and state stay, they are the evidence.
  #
  # `dumpsys audio` prints the same names in its own words ("name:<device> addr:", "name:<device>
  # profiles:") and the app behind each player, route client and call-mode owner. A device name
  # can hold spaces and brackets, so it ends at the next " addr:" / " profiles:" field: those are
  # marked first with a byte no name contains. The uid stays, it is what the analysis joins on.
  sed -E 's/([[:xdigit:]]{2}:){5}[[:xdigit:]]{2}/<BT_ADDR>/g
          s/^([[:space:]]*<BT_ADDR> : ).*( : +-?[0-9]+ : [A-Za-z]+[[:space:]]*)$/\1<name>\2/
          s/ (addr|profiles):/'"$LK_REDACT_MARK"'&/g
          s/ name:[^'"$LK_REDACT_MARK"']*'"$LK_REDACT_MARK"'/ name:<name>/g
          s/'"$LK_REDACT_MARK"'//g
          /AudioDeviceAttributes|DeviceInfo/s/ name:[^<].*$/ name:<name>/
          s/ (package: ?|-- pack: )[^ ,]+/ \1<app>/g
          s/( -- client: )[^ ]+/\1<client>/g
          s/([0-9])\([A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+\)/\1(<app>)/g
          s/(GattOrSocketApp: ).*/\1<app>/
          s/[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+(\[[^]]*\])? (\([0-9]+\))/<app> \3/g'
}

# Profile drops in the Bluetooth service's own history (fix178).
#
# CPH2769 capture 30423: the user heard his headphones drop and come back three or four times in
# the last hours, and the logcat recorder kept none of it (its stream had nothing after 10:55Z).
# Each snapshot carries the last 20 state changes of every profile state machine, stamped with
# the phone's own clock - four media-profile drops were in them, all reported by the Bluetooth
# stack (not asked for on the phone), one back in 2 s, others after 7 and 18 minutes.
#
# A drop is a Connected -> Disconnecting/Disconnected step. "what=101" is a STACK_EVENT: the
# native stack reported it - the headset ended it, or the radio link went. "what=2" is a DISCONNECT
# command on the phone (the user, an app or the system). The call profile (HFP) is checked only
# where its own history brackets the moment closely; a hole in it is said, not guessed over.
# Devices are named A, B... in order of appearance, never by address. $1 = the snapshots file.
# $2 = the capture start on the phone's clock ("MM-DD HH:MM:SS"). The service keeps its last 20
# changes for days, so without it one drop is listed again by every recording made since. The
# rows carry no year, so a distance over half a year is New Year between the two: a January row is
# newer than a start in late December, a December row older than a start in January.
lk_bt_history_drops() {
  [ -r "${1:-}" ] || return 0
  awk '
    function secs(t,   a, d, c) {
      # "MM-DD HH:MM:SS.mmm" -> seconds within the year (the year itself is not printed).
      split(t, a, /[- :]/); c = substr("000031059090120151181212243273304334", (a[1] - 1) * 3 + 1, 3) + 0
      return ((c + a[2]) * 86400) + a[3] * 3600 + a[4] * 60 + a[5]
    }
    /^=====/ { m = ""; dev = "" }
    /^Profile: HeadsetService/ { dev = "" }
    /StateMachine: name=/ { m = "" }
    /=== A2dpStateMachine for / { dev = $0; sub(/.*for /, "", dev); sub(/[ (=].*/, "", dev); dev = substr(dev, length(dev) - 4) }
    /StateMachine: name=A2dpStateMachine/ { m = "A2DP" }
    /StateMachine: name=HeadsetStateMachine/ { m = "HFP" }
    /rec\[[0-9]+\]: time=[0-9][0-9]-[0-9][0-9] / && m != "" {
      t = $0; sub(/.*time=/, "", t); t = substr(t, 1, 18)
      p = $0; sub(/.*processed=/, "", p); sub(/ .*/, "", p)
      d = $0; sub(/.*dest=/, "", d); sub(/ .*/, "", d)
      w = $0; sub(/.*what=/, "", w); sub(/[(].*/, "", w)
      printf "%012.3f\t%s\t%s\t%s\t%s\t%s\t%s\n", secs(t), substr(t, 1, 14), m, (m == "HFP" ? "-" : dev), p, d, w
    }' "$1" 2>/dev/null | sort -u | awk -F'\t' -v from="${2:-}" '
    function secs(t,   a, c) {
      split(t, a, /[- :]/); c = substr("000031059090120151181212243273304334", (a[1] - 1) * 3 + 1, 3) + 0
      return ((c + a[2]) * 86400) + a[3] * 3600 + a[4] * 60 + a[5]
    }
    BEGIN { t0 = (from ~ /^[0-9][0-9]-[0-9][0-9] [0-9][0-9]:/) ? secs(from) : 0 }
    {
      n++; S[n] = $1 + 0; T[n] = $2; M[n] = $3; D[n] = $4; P[n] = $5; X[n] = $6; W[n] = $7
      if ($3 == "A2DP" && !($4 in L)) { L[$4] = sprintf("%c", 64 + (++nd)) }
    }
    function up(st) { return st == "Connected" || st ~ /^Audio/ }
    function hfp_at(s,   j, jb, ja, sb) {
      # 1 = the call profile dropped within 5 s; 2 = its nearest kept rows on both sides, each
      # within 10 min, show it connected and in the same state (a changed state with no row for
      # the change means rows were lost there); 0 = not knowable from what was kept.
      jb = 0; ja = 0
      for (j = 1; j <= n; j++) {
        if (M[j] != "HFP") continue
        if (P[j] == "Connected" && (X[j] == "Disconnecting" || X[j] == "Disconnected") && S[j] >= s - 5 && S[j] <= s + 5) return 1
        if (S[j] <= s) jb = j; else if (!ja) ja = j
      }
      if (!jb || !ja || S[jb] < s - 600 || S[ja] > s + 600) return 0
      sb = (X[jb] == "<null>") ? P[jb] : X[jb]
      return (up(sb) && sb == P[ja]) ? 2 : 0
    }
    END {
      for (i = 1; i <= n; i++) {
        if (M[i] != "A2DP" || P[i] != "Connected" || (X[i] != "Disconnecting" && X[i] != "Disconnected")) continue
        if (t0 && ((S[i] < t0 && t0 - S[i] < 15768000) || S[i] - t0 > 15768000)) continue
        if (!hdr) { print "media-profile drops in the Bluetooth service history (phone clock; last 20 changes per profile, kept across snapshots):"; hdr = 1 }
        nm++
        by = (W[i] == "101") ? "reported by the Bluetooth stack (the headset ended it or the radio link went)" : (W[i] == "2") ? "asked for on this phone" : "cause code " W[i]
        if (W[i] == "101") stack++; else if (W[i] == "2") phone++
        back = "not back within the kept history"
        for (j = i + 1; j <= n; j++) {
          if (M[j] != "A2DP" || D[j] != D[i]) continue
          if (P[j] == "Connected" && (X[j] == "Disconnecting" || X[j] == "Disconnected")) break
          if (P[j] == "Connecting" && X[j] == "Connected") { g = int(S[j] - S[i] + 0.5); back = (g < 60) ? "back after " g "s" : "back after " int(g / 60) "m" sprintf("%02d", g % 60) "s"; break }
        }
        h = hfp_at(S[i])
        cp = (h == 1) ? "call profile dropped with it" : (h == 2) ? "call profile stayed connected" : "call profile not in the kept history"
        if (h == 1) whole++; else if (h == 2) only++
        printf "  %s  device %s  %s; %s; %s\n", T[i], L[D[i]], by, cp, back
      }
      if (!nm) exit
      printf "media drops: %d (stack-reported %d, asked for on the phone %d); whole device (call profile too): %d; media only (call profile kept): %d\n", nm, stack + 0, phone + 0, whole + 0, only + 0
      if (only) print "  media only = the radio link held (the call profile rode on it) and the headset closed the media channel - what a multipoint headset does when it hands media to its other device"
      if (whole) print "  whole device = both profiles went at once - range, the case lid, the headset powering down, or the link lost"
    }'
}

lk_bt_lifecycle_kind() {
  # Only explicit stack lifecycle wording is classified. Audio route snapshots, codec feature
  # names and a later `Devices: bt_a2dp` line are never turned into invented reconnect events.
  #
  # `HeadsetService: disconnectAudio` is an HFP/SCO audio-link detach, not proof that the
  # Bluetooth device disconnected.  Earlier reports called all of these `disconnect`, which
  # made routine car-call/audio-focus churn look like a headset reconnect storm.  Keep it as
  # useful evidence, but separate it from A2DP profile state 2->3->0, which is a real media
  # profile disconnect.  Shell patterns avoid spawning grep for every stack line.
  case "$1" in
    # Static feature/config labels are not disconnect events (this exact false positive existed
    # in V63 audio_trace archives and must never enter lifecycle TSV evidence).
    *disconnect_hid_channels_serially*) return 0 ;;
    # Java stack frames and state QUERIES are not lifecycle events. A capture logged one
    # SystemUI debug stack ("BluetoothA2dp: \tat ...getConnectionState(...)") as 240
    # connect_generic rows in two seconds, and the report counted a "generic" storm.
    *": 	at "*|*":	at "*|*" 	at "*|*getConnectionState*|*getProfileConnectionState*|*"isConnected("*|*fetchConnectionStatus*) return 0 ;;
    # Every track change is one stop and one start on a link that stays up. As connect_generic
    # they spent the whole event budget in about an hour of music.
    *"A2dpStateMachine: Connected: started playing"*) printf '%s' 'a2dp_stream_start' ;;
    *"A2dpStateMachine: Connected: stopped playing"*) printf '%s' 'a2dp_stream_stop' ;;
    # -2 is the state machine's own start-up message: it enters Disconnected when it is created
    # for a device that is about to connect. An event the machine ignores changes nothing either.
    *"A2dpStateMachine: Enter Disconnected("*"): -2"*|*"StateMachine: "*": ignoring event: "*) return 0 ;;
    *reconnect*|*Reconnect*|*RECONNECT*) printf '%s' 'reconnect_literal' ;;
    # V66 test34: the Bluetooth audio HAL session (AIDL session / provider logs) names the codec
    # configuration it actually starts the A2DP stream with - the "final A2DP" rate the codec
    # helper cannot read (final_a2dp_rate=not_exposed). Only a line with a sample rate counts.
    *BTAudioSession*[Ss]ample[Rr]ate*|*BTAudioProvider*[Ss]ample[Rr]ate*|*BluetoothAudioHal*[Ss]ample[Rr]ate*|*BTAudioSession*sample_rate*|*BTAudioProvider*sample_rate*) printf '%s' 'a2dp_session_config' ;;
    # The link itself (fix178). A headset that drops and comes back shows up as A2DP connects
    # only - a CPH2769 capture with a multipoint headset had 8 A2DP connects and 0 disconnects,
    # because a lost link goes CONNECTED -> DISCONNECTED (2->0) in one step and the state
    # machine, not A2dpService, says so. The ACL line carries the HCI reason: lost (timeout)
    # versus ended by the headset (e.g. a multipoint switch) versus ended by this phone.
    # A low-energy link (a watch, a tag, a sensor) closes on its own schedule and says nothing
    # about the headphones, so it is a kind of its own: counted apart, and never merged with the
    # headset's own link going within the same five seconds.
    *aclStateChangeCallback:*" LE "*isconnected*|*aclStateChangeCallback:*isconnected*"transportLinkType: 2"*) printf '%s' 'acl_disconnect_le' ;;
    *aclStateChangeCallback*isconnected*|*BluetoothRemoteDevices:*ACL*isconnected*) printf '%s' 'acl_disconnect' ;;
    *aclStateChangeCallback*onnected*) printf '%s' 'acl_connect' ;;
    *A2dpStateMachine*-\>DISCONNECTED*|*A2dpStateMachine*-\>Disconnected*|*A2dpService:*connectionStateChanged*state:*2-\>0*) printf '%s' 'a2dp_profile_disconnect' ;;
    *HeadsetStateMachine*-\>DISCONNECTED*|*HeadsetStateMachine*-\>Disconnected*) printf '%s' 'hfp_profile_disconnect' ;;
    *A2dpStateMachine*-\>CONNECTED*|*A2dpStateMachine*-\>Connected*) printf '%s' 'a2dp_profile_connect' ;;
    # The same steps in Android 16's words. "Enter Disconnecting(" follows Connected only; a bare
    # "Enter Disconnected(" also ends an attempt that never connected, so it stays generic. The
    # attempt lines are the "0->1" and okToConnect step below under other names.
    *"A2dpStateMachine: Enter Disconnecting("*) printf '%s' 'a2dp_profile_disconnect' ;;
    *"A2dpStateMachine: Enter Connected("*|*"A2dpStateMachine: Enter Connecting("*|*"A2dpStateMachine: Connecting to "*|*"A2dpStateMachine: Incoming A2DP Connecting request accepted"*) printf '%s' 'a2dp_profile_connect' ;;
    *HeadsetService:*disconnectAudio:*|*BluetoothHeadset:*disconnectAudio:*) printf '%s' 'hfp_audio_disconnect' ;;
    *HeadsetService:*connectAudio:*|*BluetoothHeadset:*connectAudio:*) printf '%s' 'hfp_audio_connect' ;;
    *A2dpService:*connectionStateChanged*state:*2-\>3*|*A2dpService:*connectionStateChanged*state:*3-\>0*) printf '%s' 'a2dp_profile_disconnect' ;;
    *A2dpService:*connectionStateChanged*state:*0-\>1*|*A2dpService:*connectionStateChanged*state:*1-\>2*|*A2dpService:*okToConnect:*) printf '%s' 'a2dp_profile_connect' ;;
    *disconnect*|*Disconnect*|*DISCONNECT*) printf '%s' 'disconnect_generic' ;;
    *connect*|*Connect*|*CONNECT*|*connection_state*|*CONNECTION_STATE*) printf '%s' 'connect_generic' ;;
  esac
}

lk_bt_lifecycle_source() {
  # An ACL disconnect keeps its HCI reason - the one fact that tells a lost link from one
  # the headset ended (fix178). Only the number leaves the phone.
  case "$1" in
    *aclStateChangeCallback*isconnected*|*BluetoothRemoteDevices:*ACL*isconnected*)
      _bt_rs="$(printf '%s\n' "$1" | sed -nE 's/.*[Rr]eason[:=] *(0x[0-9a-fA-F]+|[0-9]+).*/\1/p' | head -1)"
      printf 'ACL reason=%s' "${_bt_rs:-?}"; return 0 ;;
  esac
  case "$1" in
    *BTAudioSession*|*BTAudioProvider*|*BluetoothAudioHal*)
      # Only the numbers: sample rate and bits, never the device.
      _bt_hr="$(printf '%s\n' "$1" | sed -nE 's/.*[Ss]ample[_]?[Rr]ate(Hz)?[:= ]+([0-9]+).*/\2/p' | head -1)"
      _bt_hb="$(printf '%s\n' "$1" | sed -nE 's/.*[Bb]its[_]?[Pp]er[_]?[Ss]ample[:= ]+([0-9]+).*/\1/p' | head -1)"
      printf 'HAL rate=%s bits=%s' "${_bt_hr:-?}" "${_bt_hb:-?}"; return 0 ;;
  esac
  case "$1" in
    *A2dpStateMachine*) printf '%s' 'A2DP' ; return 0 ;;
    *HeadsetStateMachine*) printf '%s' 'Headset' ; return 0 ;;
  esac
  case "$1" in
    *BluetoothManagerService*) printf '%s' 'BluetoothManagerService' ;;
    *AdapterService*)          printf '%s' 'AdapterService' ;;
    *A2dpService*|*BluetoothA2dp*) printf '%s' 'A2DP' ;;
    *HeadsetService*|*BluetoothHeadset*) printf '%s' 'Headset' ;;
    *GattService*)             printf '%s' 'GATT' ;;
    *Avrcp*)                   printf '%s' 'AVRCP' ;;
    *bt_btif*|*bt_btm*|*bt_av*|*bt_stack*) printf '%s' 'bt_stack' ;;
    *)                         printf '%s' 'BluetoothStack' ;;
  esac
}

# One line that belongs in the raw evidence only, under its own cap: a repeat of an event or a
# track start/stop. $1 epoch, $2 what it is, $3 the text, already without addresses.
lk_bt_raw_extra() {
  [ -n "$LK_BT_RECONNECT_RAW" ] || return 0
  LK_BT_RAW_EXTRA_COUNT=$((${LK_BT_RAW_EXTRA_COUNT:-0} + 1))
  if [ "$LK_BT_RAW_EXTRA_COUNT" -le "$LK_BT_RAW_EXTRA_MAX" ]; then
    printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$LK_BT_RECONNECT_RAW"
  elif [ "$LK_BT_RAW_EXTRA_COUNT" = $((LK_BT_RAW_EXTRA_MAX + 1)) ]; then
    echo "# raw_lines_capped_epoch=$1" >> "$LK_BT_RECONNECT_RAW"
  fi
}

lk_bt_lifecycle_record() {
  _bt_raw="$1"
  _bt_kind="$(lk_bt_lifecycle_kind "$_bt_raw")"
  [ -n "$_bt_kind" ] || return 0
  # logcat pads the stamp with blanks, so they are skipped first; no process per line for it.
  _bt_epoch="${_bt_raw#"${_bt_raw%%[! ]*}"}"; _bt_epoch="${_bt_epoch%%[!0-9]*}"
  case "$_bt_epoch" in ?????????*) ;; *) _bt_epoch="$(date +%s)" ;; esac
  # The budgets are per day: one epoch of a long capture can run for several.
  if [ "$((_bt_epoch / 86400))" != "${LK_BT_BUDGET_DAY:-}" ]; then
    [ -z "${LK_BT_BUDGET_DAY:-}" ] || { LK_BT_RECONNECT_EVENT_COUNT=0; LK_BT_LINK_COUNT=0; LK_BT_RAW_EXTRA_COUNT=0; }
    LK_BT_BUDGET_DAY="$((_bt_epoch / 86400))"
  fi
  # Track starts and stops are only counted (the digest's stream pauses, from the raw file).
  # The text is fixed: it carries no address and needs no redaction pass.
  case "$_bt_kind" in
    a2dp_stream_start) lk_bt_raw_extra "$_bt_epoch" stream "A2dpStateMachine: Connected: started playing"; return 0 ;;
    a2dp_stream_stop) lk_bt_raw_extra "$_bt_epoch" stream "A2dpStateMachine: Connected: stopped playing"; return 0 ;;
  esac
  # When the budget is spent the reader goes on for the rows that explain a dropped headset. It
  # used to stop there, and a link lost later in the day left no trace of its reason.
  if [ "$LK_BT_RECONNECT_EVENT_COUNT" -ge "$LK_BT_RECONNECT_MAX_EVENTS" ] 2>/dev/null; then
    if [ "${LK_BT_LIMITED_DAY:-}" != "$LK_BT_BUDGET_DAY" ]; then
      LK_BT_LIMITED_DAY="$LK_BT_BUDGET_DAY"
      echo "# budget_exhausted_epoch=$_bt_epoch" >> "$LK_BT_RECONNECT_EVENTS"
    fi
    case "$_bt_kind" in
      acl_*|a2dp_profile_*|hfp_profile_*|reconnect_literal) ;;
      *) return 0 ;;
    esac
    [ "${LK_BT_LINK_COUNT:-0}" -lt "$LK_BT_RECONNECT_LINK_EXTRA" ] || return 0
  fi
  _bt_source="$(lk_bt_lifecycle_source "$_bt_raw")"
  # The audio HAL repeats its configuration at every track change. A row is written when the
  # rate or the bits differ from the last one, or for the first stream of a new connection.
  # The 5 s rule below is not for it: a codec that settles writes two rates within seconds, and
  # the second one is what plays.
  if [ "$_bt_kind" = a2dp_session_config ]; then
    [ "$_bt_source" != "${LK_BT_LAST_HAL:-}" ] || return 0
    LK_BT_LAST_HAL="$_bt_source"
  # One state change, one row (fix131). A2DP logs "0->1", "1->2" and okToConnect for the same
  # connection, so a CPH2769 capture listed the same second two and three times and counted
  # "A2DP profile=11/0" for four connections. The same kind within 5 s is the same event;
  # the stack line itself still goes to the raw evidence file below.
  elif [ "$_bt_kind" = "${LK_BT_LAST_KIND:-}" ] && [ "$_bt_epoch" -ge "${LK_BT_LAST_EPOCH:-0}" ] 2>/dev/null \
     && [ $(( _bt_epoch - ${LK_BT_LAST_EPOCH:-0} )) -le 5 ] 2>/dev/null; then
    lk_bt_raw_extra "$_bt_epoch" dup "$(printf '%s\n' "$_bt_raw" | lk_bt_redact_addr)"
    return 0
  fi
  [ "$_bt_kind" != a2dp_profile_connect ] || LK_BT_LAST_HAL=""
  LK_BT_LAST_KIND="$_bt_kind"; LK_BT_LAST_EPOCH="$_bt_epoch"
  _bt_iso="$(date -u -d "@$_bt_epoch" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u '+%Y-%m-%dT%H:%M:%SZ')"
  # Preserve a bounded, address-redacted copy of the triggering stack line. This is the only
  # artifact that can expose reason/status/transport text missing from the summary TSV.
  # Do not add package names or raw Bluetooth addresses to the shareable lifecycle table.
  printf '%s\t%s\t%s\t%s\n' "$_bt_epoch" "$_bt_iso" "$_bt_kind" "$_bt_source" >> "$LK_BT_RECONNECT_EVENTS"
  if [ -n "$LK_BT_RECONNECT_RAW" ]; then
    printf '%s\t%s\t%s\n' "$_bt_epoch" "$_bt_iso" "$_bt_raw" | lk_bt_redact_addr >> "$LK_BT_RECONNECT_RAW"
  fi
  if [ "$LK_BT_RECONNECT_EVENT_COUNT" -ge "$LK_BT_RECONNECT_MAX_EVENTS" ] 2>/dev/null; then
    LK_BT_LINK_COUNT=$((${LK_BT_LINK_COUNT:-0} + 1))
  else
    LK_BT_RECONNECT_EVENT_COUNT=$((LK_BT_RECONNECT_EVENT_COUNT + 1))
  fi
}

lk_bt_reconnect_start() {
  [ "${ASB_BT_RECONNECT_TRACE:-0}" = "1" ] || return 0
  LK_BT_RECONNECT_ENABLED=1
  LK_BT_RECONNECT_EVENTS="$LK_OUT_DIR/bt_lifecycle_events.tsv"
  LK_BT_RECONNECT_SNAPSHOTS="$LK_OUT_DIR/bt_lifecycle_snapshots.txt"
  LK_BT_RECONNECT_CONTEXT="$LK_OUT_DIR/bt_lifecycle_context.tsv"
  LK_BT_RECONNECT_RAW="$LK_OUT_DIR/bt_lifecycle_stack_evidence.tsv"
  if [ "${LK_RESUME:-0}" = 1 ] && [ -s "$LK_BT_RECONNECT_EVENTS" ]; then
    echo "# resumed_epoch=$(date +%s)" >> "$LK_BT_RECONNECT_EVENTS" 2>/dev/null
  else
    {
      echo "# ASB Bluetooth lifecycle events (read-only)"
      echo "# epoch<TAB>iso_utc<TAB>event<TAB>source"
      echo "# event types distinguish HFP audio-link attach/detach from A2DP media-profile state; reconnect_literal needs literal stack wording"
      echo "# MAC addresses and device names are not recorded; source is a coarse service family"
      echo "# started_epoch=$(date +%s)"
    } > "$LK_BT_RECONNECT_EVENTS"
    {
      echo "# epoch<TAB>iso_utc<TAB>tag<TAB>audio_playing<TAB>audio_route"
      echo "# correlate lifecycle events with the nearest context row; context alone is not a connection event"
    } > "$LK_BT_RECONNECT_CONTEXT"
    {
      echo "# ASB Bluetooth stack evidence (read-only, Bluetooth addresses redacted)"
      echo "# epoch<TAB>iso_utc|dup|stream<TAB>redacted_stack_line"
      echo "# This file preserves only lines that matched HFP/A2DP/generic lifecycle filters."
    } > "$LK_BT_RECONNECT_RAW"
  fi
  if ! command -v logcat >/dev/null 2>&1; then
    echo "# status=unavailable_logcat" >> "$LK_BT_RECONNECT_EVENTS"
    echo "# status=unavailable_logcat" >> "$LK_BT_RECONNECT_RAW"
    return 0
  fi
  # -T 1 starts at the live tail instead of dumping prior unrelated log history. Only explicit
  # lifecycle candidates are persisted, each kind under its own daily cap.
  (
    logcat -v epoch -T 1 -b main -b system -b radio \
      -s BluetoothManagerService:V AdapterService:V A2dpService:V HeadsetService:V \
         GattService:V BluetoothA2dp:V BluetoothHeadset:V bt_stack:V bt_btif:V \
         bt_btm:V bt_av:V Avrcp:V BluetoothRemoteDevices:V A2dpStateMachine:V \
         HeadsetStateMachine:V BluetoothAdapterService:V \
         BTAudioSessionAidl:V BTAudioSessionCtrlAidl:V BTAudioProviderSessionAidl:V BTAudioProviderAidl:V BluetoothAudioHal:V \
         *:S 2>/dev/null | while IFS= read -r _bt_line; do
           lk_bt_lifecycle_record "$_bt_line"
         done
  ) &
  LK_BT_RECONNECT_PID=$!
  echo "# recorder_pid=$LK_BT_RECONNECT_PID" >> "$LK_BT_RECONNECT_EVENTS"
  echo "# recorder_pid=$LK_BT_RECONNECT_PID" >> "$LK_BT_RECONNECT_RAW"
}

lk_bt_reconnect_snapshot() {
  [ "$LK_BT_RECONNECT_ENABLED" = "1" ] || return 0
  _bt_tag="${1:-periodic}"
  {
    _bt_epoch="$(date +%s)"; _bt_iso="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    printf '%s\t%s\t%s\t%s\t%s\n' "$_bt_epoch" "$_bt_iso" "$_bt_tag" "${LK_AUDIO_PLAY:-unknown}" "${LK_AUDIO_ROUTE:-unknown}" >> "$LK_BT_RECONNECT_CONTEXT"
    echo "===== BLUETOOTH [$_bt_tag] $_bt_iso ====="
    echo "adapter.service=$(lk_get_prop init.svc.bluetooth) bluetooth_on=$(settings get global bluetooth_on 2>/dev/null)"
    echo "audio.playing=${LK_AUDIO_PLAY:-unknown} audio.route=${LK_AUDIO_ROUTE:-unknown} audio.mode=${LK_AUDIO_MODE:-unknown}"
    [ -n "${LK_AUDIO_MODE_OWNER:-}" ] && echo "audio.mode_owner: $LK_AUDIO_MODE_OWNER" | lk_bt_redact_addr
    echo "# connection/profile evidence (MAC addresses and device names redacted)"
    # 200 lines of at most 360 characters (fix178): all 34 snapshots of capture 30423 hit the old
    # 120-line cap, some halfway through the call profile's history, while 41% of the bytes were
    # codec capability lists repeated inside single state-machine rows. The rows keep their
    # time, states and event; the current codec has its own line.
    lk_dumpsys bluetooth_manager 2>/dev/null | lk_bt_dump_filter \
      | grep -iE 'adapter.*state|connection.*state|connected|connecting|disconnect|a2dp|headset|hfp|le_audio|gatt|avrcp|codec' \
      | lk_bt_redact_addr | cut -c1-360 | head -200
    echo "# active audio route evidence"
    lk_dumpsys audio 2>/dev/null \
      | grep -iE 'Devices:|mConnectedDevices|state:started|A2DP|BLE_|HEADSET|SPEAKER|WIRED' \
      | head -40 | lk_bt_redact_addr
    echo ""
  } >> "$LK_BT_RECONNECT_SNAPSHOTS" 2>/dev/null || true
}

lk_bt_reconnect_stop() {
  [ "$LK_BT_RECONNECT_ENABLED" = "1" ] || return 0
  if [ -n "$LK_BT_RECONNECT_PID" ]; then
    # mksh keeps a killed subshell until its pipeline ends and logcat never ends: the wait below
    # held every finalize until the 240 s forced stop (14.12 capture 8366). Stop logcat first.
    # Owner OP15 18.12: the wait still held the finalize 3.5 min and the stop ended forced - the
    # reader can sit one process deeper than a direct child. Stop the whole tree, wait 2 s at most.
    _bt_tree="$(pgrep -P "$LK_BT_RECONNECT_PID" 2>/dev/null | tr '\n' ' ')"
    for _bt_k in $_bt_tree; do _bt_tree="$_bt_tree $(pgrep -P "$_bt_k" 2>/dev/null | tr '\n' ' ')"; done
    pkill -TERM -P "$LK_BT_RECONNECT_PID" 2>/dev/null
    kill $_bt_tree "$LK_BT_RECONNECT_PID" 2>/dev/null || true
    _bt_w=0
    while kill -0 "$LK_BT_RECONNECT_PID" 2>/dev/null && [ "$_bt_w" -lt 20 ]; do sleep 0.1; _bt_w=$((_bt_w + 1)); done
    kill -KILL $_bt_tree "$LK_BT_RECONNECT_PID" 2>/dev/null || true
    wait "$LK_BT_RECONNECT_PID" 2>/dev/null || true
  fi
  _bt_saved=$(awk '!/^#/ && NF>=4 {n++} END{print n+0}' "$LK_BT_RECONNECT_EVENTS" 2>/dev/null)
  echo "# recorder_stopped_epoch=$(date +%s) events=${_bt_saved:-0} cap=$LK_BT_RECONNECT_MAX_EVENTS" >> "$LK_BT_RECONNECT_EVENTS" 2>/dev/null || true
  LK_BT_RECONNECT_PID=""
}

# Leave the launching app's process group.
#
# A capture started from the root manager's WebUI inherits the manager app's cgroup
# (uid_<app>/pid_<n> on cgroup v2, the same under /acct on v1). Android treats everything in
# that group as the app: when the manager is backgrounded the cached-app freezer stops the
# whole group, and when it is killed ActivityManager kills the group. setsid/nohup change the
# session, not the cgroup. Field result on a KernelSU (non-Next) phone: a "24 h" capture with
# ten minutes of samples and no report, while KernelSU-Next - whose daemon, not the app,
# runs WebUI commands - was fine. Move this recorder (and with it every child it starts) to
# the root groups, which nothing freezes or kills as an app.
# Prints what it did: moved:<n> / not_needed / failed.
#
# fix141: the v1 groups too. Capture 2830 ran "cpuset:/top-app cpu:/top-app memory:/apps" all
# night and reported cgroup_escape=not_needed - the pattern wanted "/apps/" with a slash and
# knew nothing of top-app. The recorder then ran every sample on top-app's cores and uclamp
# boost, which the night's own figures include. Same rule as runtime/asb_cgroup.sh.
lk_escape_app_cgroup() {
  _ec_pid="${1:-$$}"
  _ec_cg="${ASB_LK_CG_FILE:-/proc/$_ec_pid/cgroup}"
  grep -qE 'uid_[0-9]+|/apps|/top-app|/foreground|frozen' "$_ec_cg" 2>/dev/null || { echo not_needed; return 0; }
  _ec_n=0
  for _ec_g in ${ASB_LK_CG_ROOTS:-/sys/fs/cgroup/cgroup.procs /acct/cgroup.procs /dev/freezer/cgroup.procs \
      /dev/cpuset/cgroup.procs /dev/cpuctl/cgroup.procs /dev/memcg/cgroup.procs /dev/stune/cgroup.procs}; do
    [ -w "$_ec_g" ] || continue
    echo "$_ec_pid" > "$_ec_g" 2>/dev/null && _ec_n=$((_ec_n + 1))
  done
  if grep -qE 'uid_[0-9]+' "$_ec_cg" 2>/dev/null; then echo "failed"
  elif grep -qE '/apps|/top-app|/foreground' "$_ec_cg" 2>/dev/null; then echo "partial:$_ec_n"
  else echo "moved:$_ec_n"; fi
}

lk_init() {
  [ "${ASB_LK_NO_CGROUP_ESCAPE:-0}" = 1 ] || LK_CGROUP_ESCAPE="$(lk_escape_app_cgroup $$)"
  MODDIR="$(lk_resolve_moddir)"
  [ -n "$MODDIR" ] || MODDIR="/data/adb/modules/${MODID:-AutoSystemBoost}"
  LK_MODDIR="$MODDIR"
  export MODDIR LK_MODDIR
  # Same settings fallback the module uses: a capture's snapshot printed "cmd: Failure
  # calling service settings: Failed transaction" where the doze constants belonged.
  [ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
  LK_GOV_LOG="$(lk_resolve_gov_log)"
  mkdir -p "$LK_OUT_DIR" || { echo "Cannot create $LK_OUT_DIR"; exit 1; }
  LK_START_EPOCH=$(date +%s)
  LK_START_ISO=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
  LK_TICK_COUNT=0
  if [ "${LK_RESUME:-0}" = 1 ]; then
    _lk_rs="$(cat "$LK_OUT_DIR/.capture_start_epoch" 2>/dev/null | tr -dc '0-9')"
    [ -n "$_lk_rs" ] || _lk_rs="$(awk -F'|' '$4 == "capture_start" { print $1; exit }' "$LK_OUT_DIR/phase_timeline.txt" 2>/dev/null)"
    case "$_lk_rs" in
      ''|*[!0-9]*) : ;;
      *) if [ "$_lk_rs" -le "$LK_START_EPOCH" ]; then
           LK_START_EPOCH="$_lk_rs"
           LK_START_ISO="$(date -u -d "@$_lk_rs" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo "$LK_START_ISO")"
         fi ;;
    esac
  else
    echo "$LK_START_EPOCH" > "$LK_OUT_DIR/.capture_start_epoch" 2>/dev/null
  fi

  if [ "${LK_RESUME:-0}" = 1 ] && case "$LK_GOV_LOG" in /dev/*) true ;; *) false ;; esac; then
    LK_GOV_LOG_OFFSET=0
  elif [ -f "$LK_GOV_LOG" ]; then
    LK_GOV_LOG_OFFSET=$(wc -c < "$LK_GOV_LOG" 2>/dev/null | tr -d ' ')
    LK_GOV_LOG_OFFSET="${LK_GOV_LOG_OFFSET:-0}"
  else
    LK_GOV_LOG_OFFSET=0
  fi
  echo "$LK_GOV_LOG_OFFSET" > "$LK_OUT_DIR/_govlog_start_offset.txt"

  echo "[$(date '+%H:%M:%S')] logkit init: moddir=$MODDIR scenario=$LK_SCENARIO out=$LK_OUT_DIR gov_offset=$LK_GOV_LOG_OFFSET cgroup=${LK_CGROUP_ESCAPE:-skipped}"
  { echo "cgroup_escape=${LK_CGROUP_ESCAPE:-skipped}"; echo "session=$(lk_session_kind)"; cat "/proc/$$/cgroup" 2>/dev/null; } > "$LK_OUT_DIR/_recorder_cgroup.txt" 2>/dev/null || true
  if [ "${LK_RESUME:-0}" = 1 ]; then
    lk_discover_zones
    lk_snapshot_state "reboot_$(date +%s)"
  else
    lk_probe_env
    # Eternal log plan P7: most logs reached the group as this folder zipped by hand in a file
    # manager - no asbdiag and no report. The note says where the full set comes from.
    [ "$LK_SCENARIO" = full_day ] && printf '%s\n' \
      'Не архивируйте эту папку вручную. В ASB WebUI: Логи -> «Отправить логи» - запись со всеми эпохами, asbdiag и отчёт одним архивом.' \
      'Do not zip this folder by hand. In the ASB WebUI: Logs -> "Send logs" packs the record with all epochs, asbdiag and the report into one archive.' \
      > "$LK_OUT_DIR/HOW_TO_SEND.txt" 2>/dev/null
    lk_dump_build_manifest
    lk_discover_zones
    lk_snapshot_state "before"
  fi
}
