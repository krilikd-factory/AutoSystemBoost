#!/system/bin/sh

STATE="${ASB_CAMTOOLS_STATE:-/data/adb/asb/camera_tools}"
RUNDIR="${ASB_CAMTOOLS_RUN:-/dev/.asb/camera_tools}"
GADGET_ROOT="${ASB_CAMTOOLS_GADGET_ROOT:-/config/usb_gadget}"
PKGLIST="${ASB_CAMTOOLS_PACKAGES_LIST:-/data/system/packages.list}"
CONF="${ASB_CONF:-${MODDIR:-/data/adb/modules/AutoSystemBoost}/config/governor.conf}"
WC_PKG=com.android.DeviceAsWebcam
WC_PROP=ro.usb.uvc.enabled
COMPILE_TIMEOUT="${ASB_CAMTOOLS_COMPILE_TIMEOUT:-900}"
BOOT_DELAY="${ASB_CAMTOOLS_BOOT_DELAY:-600}"
HIST_KEEP=5
MODE="${1:-status}"
SUB="${2:-}"
MD="${ASB_CAMTOOLS_MODDIR:-${MODDIR:-/data/adb/modules/AutoSystemBoost}}"
ASBD="${ASB_CAMTOOLS_ASB:-/data/adb/asb}"
ODM_MAN="${ASB_ODM_MAN:-$ASBD/odm_bind_manifest.txt}"
TWBASE="${ASB_TWEAK_BASE_DIR:-$ASBD/tweak_base}"
GUARD="${ASB_CAMTOOLS_GUARD:-/dev/.asb/camera_guard}"
PEEK="$RUNDIR/peek"
WAIT_MAX="${ASB_CAMTOOLS_WAIT_MAX:-900}"
WAIT_STEP="${ASB_CAMTOOLS_WAIT_STEP:-5}"
RESTART_WAIT="${ASB_CAMTOOLS_RESTART_WAIT:-15}"
STYLE_MAX=8

_ct_now() { date +%s 2>/dev/null || echo 0; }
_ct_clean() { printf '%s' "$1" | tr '\r\n\t|' '    ' | tr -cd 'A-Za-z0-9 ._:/=,+-' | cut -c1-"${2:-120}"; }

_ct_log() {
  mkdir -p "$STATE" 2>/dev/null || return 0
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo now)" "$(_ct_clean "$*" 300)" >> "$STATE/log" 2>/dev/null
  _cl="$(wc -l < "$STATE/log" 2>/dev/null | tr -d ' ')"
  case "$_cl" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_cl" -gt 80 ] && tail -n 80 "$STATE/log" > "$STATE/log.tmp" 2>/dev/null && mv -f "$STATE/log.tmp" "$STATE/log" 2>/dev/null
  return 0
}

_ct_has_pkg() {
  if [ -r "$PKGLIST" ]; then
    grep -q "^$1 " "$PKGLIST" 2>/dev/null && return 0
    return 1
  fi
  pm path "$1" 2>/dev/null | grep -q '^package:' && return 0
  return 1
}

_ct_gadget() {
  for _g in "$GADGET_ROOT"/*; do
    [ -f "$_g/UDC" ] || continue
    printf '%s' "$_g"
    return 0
  done
  return 1
}

_ct_kernel_uvc() {
  _kg="$1"
  [ -n "$_kg" ] || { printf 'unknown'; return 0; }
  [ -d "$_kg/functions/uvc.0" ] && { printf 'ok'; return 0; }
  _kc="$RUNDIR/kernel_uvc"
  if [ -f "$_kc" ]; then
    _kv="$(cat "$_kc" 2>/dev/null)"
    case "$_kv" in ok|absent) printf '%s' "$_kv"; return 0 ;; esac
  fi
  mkdir -p "$RUNDIR" 2>/dev/null
  if mkdir "$_kg/functions/uvc.asbprobe" 2>/dev/null; then
    rmdir "$_kg/functions/uvc.asbprobe" 2>/dev/null
    _kv=ok
  else
    _kv=absent
  fi
  printf '%s\n' "$_kv" > "$_kc" 2>/dev/null
  printf '%s' "$_kv"
}

_ct_wc_app() {
  _ct_has_pkg "$WC_PKG" || { printf 'app=0|app_enabled=0'; return 0; }
  if pm list packages -d 2>/dev/null | grep -qx "package:$WC_PKG"; then
    printf 'app=1|app_enabled=0'
  else
    printf 'app=1|app_enabled=1'
  fi
}

_ct_usb_functions() {
  _uf="$(svc usb getFunctions 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_,')"
  [ -n "$_uf" ] || _uf="$(getprop sys.usb.config 2>/dev/null | tr -cd 'A-Za-z0-9_,')"
  printf '%s' "${_uf:-unknown}"
}

_ct_wc_function() {
  [ -n "$1" ] || { printf 'no_gadget'; return 0; }
  if [ -d "$1/functions/uvc.0" ]; then
    if [ -f "$RUNDIR/uvc_created" ]; then printf 'created'; else printf 'present'; fi
  else
    printf 'missing'
  fi
}

_ct_wc_status() {
  _g="$(_ct_gadget)"
  _we=0; [ -f "$STATE/webcam" ] && _we=1
  _wp="$(getprop "$WC_PROP" 2>/dev/null | tr -cd 'a-z01')"
  _wg='-'; [ -n "$_g" ] && _wg="${_g##*/}"
  _wu="$(cat "$_g/UDC" 2>/dev/null | tr -cd 'A-Za-z0-9._-')"
  _wl='-'
  [ -f "$STATE/webcam.last" ] && _wl="$(tr -cd 'A-Za-z0-9_' < "$STATE/webcam.last" 2>/dev/null)"
  printf 'camtools|webcam|enabled=%s|%s|prop=%s|kernel=%s|function=%s|gadget=%s|udc=%s|usb=%s|last=%s\n' \
    "$_we" "$(_ct_wc_app)" "${_wp:-unset}" "$(_ct_kernel_uvc "$_g")" "$(_ct_wc_function "$_g")" \
    "$_wg" "${_wu:--}" "$(_ct_usb_functions)" "${_wl:--}"
}

_ct_w() { printf '%s\n' "$2" > "$1" 2>/dev/null; }
_ct_ln() { [ -d "${2%/*}" ] || mkdir -p "${2%/*}" 2>/dev/null; ln -s "$1" "$2" 2>/dev/null; }

_ct_wc_prepare() {
  _g="$(_ct_gadget)" || { _ct_log "webcam: no USB gadget under $GADGET_ROOT"; printf 'no_gadget'; return 0; }
  _f="$_g/functions/uvc.0"
  [ -d "$_f" ] && { printf 'present'; return 0; }
  mkdir "$_f" 2>/dev/null || { _ct_log "webcam: the kernel refused the UVC function"; printf 'kernel_refused'; return 0; }
  _ct_w "$_f/function_name" 'Android Webcam'
  _ct_w "$_f/streaming_maxpacket" 3072
  mkdir -p "$_f/control/header/h" 2>/dev/null
  _ct_ln "$_f/control/header/h" "$_f/control/class/fs/h"
  _ct_ln "$_f/control/header/h" "$_f/control/class/ss/h"
  for _fr in 1080p:1920:1080:4147200 720p:1280:720:1843200 480p:640:480:614400; do
    _n="${_fr%%:*}"; _r="${_fr#*:}"; _wd="${_r%%:*}"; _r="${_r#*:}"; _ht="${_r%%:*}"; _bs="${_r#*:}"
    _d="$_f/streaming/mjpeg/m/$_n"
    mkdir -p "$_d" 2>/dev/null || continue
    _ct_w "$_d/wWidth" "$_wd"
    _ct_w "$_d/wHeight" "$_ht"
    _ct_w "$_d/dwMaxVideoFrameBufferSize" "$_bs"
    _ct_w "$_d/dwDefaultFrameInterval" 333333
    _ct_w "$_d/dwFrameInterval" 333333
  done
  mkdir -p "$_f/streaming/header/h" 2>/dev/null
  _ct_ln "$_f/streaming/mjpeg/m" "$_f/streaming/header/h/m"
  _ct_ln "$_f/streaming/header/h" "$_f/streaming/class/fs/h"
  _ct_ln "$_f/streaming/header/h" "$_f/streaming/class/hs/h"
  _ct_ln "$_f/streaming/header/h" "$_f/streaming/class/ss/h"
  if [ -L "$_f/streaming/class/hs/h" ] && [ -L "$_f/streaming/header/h/m" ] && [ -L "$_f/control/class/fs/h" ]; then
    mkdir -p "$RUNDIR" 2>/dev/null; touch "$RUNDIR/uvc_created" 2>/dev/null
    _ct_log "webcam: UVC function created on ${_g##*/} (MJPEG 1080p/720p/480p at 30 fps)"
    printf 'created'
  else
    _ct_log "webcam: UVC function created but its descriptor links are incomplete"
    printf 'incomplete'
  fi
}

_ct_wc_prop() {
  [ -f "$STATE/webcam" ] || return 0
  command -v resetprop >/dev/null 2>&1 || return 0
  [ "$(getprop "$WC_PROP" 2>/dev/null)" = true ] && return 0
  resetprop -n "$WC_PROP" true >/dev/null 2>&1
}

_ct_wc_set() {
  case "$1" in
    on)
      _ct_has_pkg "$WC_PKG" || { printf 'camtools|webcam_set|state=no_app\n'; return 0; }
      mkdir -p "$STATE" 2>/dev/null || { printf 'camtools|webcam_set|state=error\n'; return 0; }
      if [ ! -f "$STATE/webcam.prop0" ]; then
        printf '%s\n' "$(getprop "$WC_PROP" 2>/dev/null | tr -cd 'a-z01')" > "$STATE/webcam.prop0" 2>/dev/null
      fi
      touch "$STATE/webcam" 2>/dev/null
      if pm list packages -d 2>/dev/null | grep -qx "package:$WC_PKG"; then
        pm enable "$WC_PKG" >/dev/null 2>&1 && _ct_log "webcam: enabled the ROM's webcam service app"
        touch "$STATE/webcam.app_enabled_by_asb" 2>/dev/null
      fi
      _ct_wc_prop
      _wr="$(_ct_wc_prepare)"
      _ct_log "webcam: switched on (function $_wr)"
      printf 'camtools|webcam_set|state=on|function=%s|reboot=1\n' "$_wr"
      ;;
    off)
      rm -f "$STATE/webcam" 2>/dev/null
      _p0="$(cat "$STATE/webcam.prop0" 2>/dev/null)"
      if command -v resetprop >/dev/null 2>&1; then
        if [ -n "$_p0" ]; then resetprop -n "$WC_PROP" "$_p0" >/dev/null 2>&1; else resetprop --delete "$WC_PROP" >/dev/null 2>&1; fi
      fi
      if [ -f "$STATE/webcam.app_enabled_by_asb" ]; then
        pm disable-user --user 0 "$WC_PKG" >/dev/null 2>&1
        rm -f "$STATE/webcam.app_enabled_by_asb" 2>/dev/null
      fi
      rm -f "$STATE/webcam.prop0" 2>/dev/null
      _ct_log "webcam: switched off"
      printf 'camtools|webcam_set|state=off|reboot=1\n'
      ;;
    *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
  esac
}

_ct_wc_start() {
  [ -f "$STATE/webcam" ] || { printf 'camtools|webcam_start|state=off\n'; return 0; }
  [ "$(getprop "$WC_PROP" 2>/dev/null)" = true ] || { printf 'camtools|webcam_start|state=needs_reboot\n'; return 0; }
  _wr="$(_ct_wc_prepare)"
  case "$_wr" in created|present) ;; *) printf 'camtools|webcam_start|state=%s\n' "$_wr"; return 0 ;; esac
  _before="$(_ct_usb_functions)"
  case "$_before" in *uvc*) ;; *) printf '%s\n' "$_before" > "$STATE/webcam.before" 2>/dev/null ;; esac
  svc usb setFunctions uvc >/dev/null 2>&1
  _i=0; _now=''
  while [ "$_i" -lt 8 ]; do
    sleep 1
    _now="$(_ct_usb_functions)"
    case "$_now" in *uvc*) break ;; esac
    _i=$((_i + 1))
  done
  case "$_now" in
    *uvc*) _ws=active ;;
    *) _ws=refused ;;
  esac
  printf '%s\n' "$_ws" > "$STATE/webcam.last" 2>/dev/null
  _ct_log "webcam: start $_ws (USB functions before=$_before now=$_now)"
  printf 'camtools|webcam_start|state=%s|usb=%s\n' "$_ws" "${_now:-unknown}"
}

_ct_wc_stop() {
  _b="$(tr -cd 'A-Za-z0-9_,' < "$STATE/webcam.before" 2>/dev/null)"
  case "$_b" in ''|unknown|*uvc*) svc usb setFunctions >/dev/null 2>&1 ;; *) svc usb setFunctions "$_b" >/dev/null 2>&1 ;; esac
  sleep 1
  _now="$(_ct_usb_functions)"
  _ct_log "webcam: stop (USB functions now=$_now)"
  printf 'camtools|webcam_stop|state=done|usb=%s\n' "${_now:-unknown}"
}

_ct_cam_component() {
  _rc="$(cmd package resolve-activity --brief -a android.media.action.STILL_IMAGE_CAMERA 2>/dev/null | tail -n 1 | tr -cd 'A-Za-z0-9_./$')"
  case "$_rc" in
    */*) case "$_rc" in android/*|*ResolverActivity*) _rc='' ;; esac ;;
    *) _rc='' ;;
  esac
  if [ -z "$_rc" ] && _ct_has_pkg com.oplus.camera; then
    _rc="$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER com.oplus.camera 2>/dev/null | tail -n 1 | tr -cd 'A-Za-z0-9_./$')"
    case "$_rc" in */*) ;; *) _rc='' ;; esac
  fi
  printf '%s' "$_rc"
}

_ct_filter() {
  [ -n "$1" ] || { printf 'unknown'; return 0; }
  _cf="$(pm art dump "$1" 2>/dev/null | sed -n 's/.*\[status=\([a-z-]*\)\].*/\1/p' | head -n 1)"
  [ -n "$_cf" ] || _cf="$(dumpsys package dexopt 2>/dev/null | sed -n "/\[$1\]/,/^  \[/p" | sed -n 's/.*\[status=\([a-z-]*\)\].*/\1/p' | head -n 1)"
  printf '%s' "${_cf:-unknown}"
}

_ct_la_state() { sed -n 's/^state=\([a-z_]*\)$/\1/p' "$STATE/launch.state" 2>/dev/null | head -n 1; }

_ct_la_status() {
  _cc="$(_ct_cam_component)"; _cp="${_cc%%/*}"
  _le=0; [ -f "$STATE/launch" ] && _le=1
  _ls="$(_ct_la_state)"
  if [ "$_ls" = running ] && [ ! -d "$RUNDIR/compile.lock" ]; then _ls=interrupted; fi
  _lt="$(sed -n 's/^time=\([0-9]*\)$/\1/p' "$STATE/launch.state" 2>/dev/null | head -n 1)"
  _hist="$(tail -n "$HIST_KEEP" "$STATE/launch.history" 2>/dev/null | awk '{printf "%s%s:%s:%s", (NR>1?";":""), $1, $2, $3}')"
  printf 'camtools|launch|enabled=%s|pkg=%s|filter=%s|state=%s|state_time=%s|history=%s\n' \
    "$_le" "${_cp:--}" "$(_ct_filter "$_cp")" "${_ls:-idle}" "${_lt:-0}" "${_hist:--}"
}

_ct_la_write_state() {
  mkdir -p "$STATE" 2>/dev/null || return 0
  printf 'state=%s\ntime=%s\n' "$1" "$(_ct_now)" > "$STATE/launch.state.tmp" 2>/dev/null && mv -f "$STATE/launch.state.tmp" "$STATE/launch.state" 2>/dev/null
}

_ct_la_worker() {
  _wpkg="$1"; _wmode="$2"
  mkdir -p "$RUNDIR" 2>/dev/null
  mkdir "$RUNDIR/compile.lock" 2>/dev/null || exit 0
  trap 'rmdir "$RUNDIR/compile.lock" 2>/dev/null' EXIT
  _ct_la_write_state running
  _t0="$(_ct_now)"
  _to=''
  command -v timeout >/dev/null 2>&1 && _to="timeout $COMPILE_TIMEOUT"
  if [ "$_wmode" = reset ]; then
    _out="$($_to cmd package compile --reset "$_wpkg" 2>&1)"
  else
    _out="$($_to cmd package compile -m speed -f "$_wpkg" 2>&1)"
  fi
  case "$_out" in
    *Success*) _res="${_wmode}_done" ;;
    *) _res="${_wmode}_failed" ;;
  esac
  case "$_res" in
    compile_done) printf '%s\n' "$_wpkg" > "$STATE/launch.pkg" 2>/dev/null ;;
    reset_done) rm -f "$STATE/launch.pkg" 2>/dev/null ;;
  esac
  _ct_la_write_state "$_res"
  _ct_log "launch: $_wmode $_wpkg -> $_res in $(( $(_ct_now) - _t0 ))s, filter now $(_ct_filter "$_wpkg"); output [$(_ct_clean "$(printf '%s' "$_out" | tail -n 1)" 80)]"
}

_ct_la_spawn() {
  _cc="$(_ct_cam_component)"; _cp="${_cc%%/*}"
  [ -n "$_cp" ] || { printf 'camtools|launch_%s|state=no_camera\n' "$1"; return 0; }
  [ -d "$RUNDIR/compile.lock" ] && { printf 'camtools|launch_%s|state=busy\n' "$1"; return 0; }
  _self="${ASB_CAMTOOLS_SELF:-$0}"
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$_self" launch-worker "$_cp" "$1" </dev/null >/dev/null 2>&1 &
  else
    nohup sh "$_self" launch-worker "$_cp" "$1" </dev/null >/dev/null 2>&1 &
  fi
  printf 'camtools|launch_%s|state=started|pkg=%s\n' "$1" "$_cp"
}

_ct_la_set() {
  case "$1" in
    on) mkdir -p "$STATE" 2>/dev/null && touch "$STATE/launch" 2>/dev/null; _ct_log "launch: switched on"; _ct_la_spawn compile ;;
    off) rm -f "$STATE/launch" 2>/dev/null; _ct_log "launch: switched off"; _ct_la_spawn reset ;;
    *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
  esac
}

_ct_la_measure() {
  _cc="$(_ct_cam_component)"
  [ -n "$_cc" ] || { printf 'camtools|measure|state=no_camera\n'; return 0; }
  [ -d "$RUNDIR/compile.lock" ] && { printf 'camtools|measure|state=busy\n'; return 0; }
  _cp="${_cc%%/*}"
  _f="$(_ct_filter "$_cp")"
  _out="$(am start -W -S -n "$_cc" 2>&1)"
  _ms="$(printf '%s\n' "$_out" | sed -n 's/^TotalTime: *\([0-9]*\).*/\1/p' | head -n 1)"
  _st="$(printf '%s\n' "$_out" | sed -n 's/^LaunchState: *\([A-Z]*\).*/\1/p' | head -n 1)"
  case "$_ms" in ''|*[!0-9]*) _ct_log "launch: measure failed [$(_ct_clean "$(printf '%s' "$_out" | tail -n 1)" 80)]"; printf 'camtools|measure|state=failed\n'; return 0 ;; esac
  mkdir -p "$STATE" 2>/dev/null
  printf '%s %s %s %s\n' "$(_ct_now)" "$_ms" "$_f" "${_st:-UNKNOWN}" >> "$STATE/launch.history" 2>/dev/null
  tail -n "$HIST_KEEP" "$STATE/launch.history" > "$STATE/launch.history.tmp" 2>/dev/null && mv -f "$STATE/launch.history.tmp" "$STATE/launch.history" 2>/dev/null
  _ct_log "launch: measured $_cc ${_ms} ms (${_st:-UNKNOWN}, filter $_f)"
  printf 'camtools|measure|state=done|ms=%s|launch=%s|filter=%s\n' "$_ms" "${_st:-UNKNOWN}" "$_f"
}

_ct_preview_mode() {
  _pm="$(awk -F= '$1 ~ "^[[:space:]]*CAMERA_PREVIEW_TNR[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$CONF" 2>/dev/null)"
  printf '%s' "${_pm:-stock}"
}
_ct_preview_base() { printf '%s/preview.%s.base' "$STATE" "$(printf '%s' "$1" | tr '.' '_')"; }
_ct_preview_value() { _pv="$(getprop "$1" 2>/dev/null)"; printf '%s' "${_pv:-unset}"; }
_ct_preview_run() {
  _pr_mode="$1"
  case "$_pr_mode" in stock|off|on) ;; *) printf 'camtools|preview|mode=invalid|state=config_invalid\n'; return 0 ;; esac
  _pr_state=stock_unowned
  [ "$_pr_mode" = stock ] || _pr_state=applied
  _pr_failed=0
  for _pr_prop in persist.camera.tnr.preview persist.vendor.camera.tnr.preview; do
    _pr_base="$(_ct_preview_base "$_pr_prop")"
    _pr_cur="$(getprop "$_pr_prop" 2>/dev/null)"
    if [ "$_pr_mode" = stock ]; then
      [ -f "$_pr_base" ] || continue
      _pr_old="$(cat "$_pr_base" 2>/dev/null)"
      command -v resetprop >/dev/null 2>&1 || { _pr_failed=1; continue; }
      if [ "$_pr_old" = __ASB_UNSET__ ]; then
        resetprop --delete "$_pr_prop" >/dev/null 2>&1 || { _pr_failed=1; continue; }
        _pr_now="$(getprop "$_pr_prop" 2>/dev/null)"
        [ -z "$_pr_now" ] || { _pr_failed=1; continue; }
      else
        resetprop -n "$_pr_prop" "$_pr_old" >/dev/null 2>&1 || { _pr_failed=1; continue; }
        _pr_now="$(getprop "$_pr_prop" 2>/dev/null)"
        [ "$_pr_now" = "$_pr_old" ] || { _pr_failed=1; continue; }
      fi
      rm -f "$_pr_base" 2>/dev/null || { _pr_failed=1; continue; }
      _pr_state=restored
    else
      [ "$_pr_mode" = on ] && _pr_want=1 || _pr_want=0
      if [ ! -f "$_pr_base" ]; then
        mkdir -p "$STATE" 2>/dev/null || { _pr_failed=1; continue; }
        if [ -z "$_pr_cur" ]; then printf '__ASB_UNSET__\n' > "$_pr_base.tmp" 2>/dev/null; else printf '%s\n' "$_pr_cur" > "$_pr_base.tmp" 2>/dev/null; fi
        mv -f "$_pr_base.tmp" "$_pr_base" 2>/dev/null || { rm -f "$_pr_base.tmp" 2>/dev/null; _pr_failed=1; continue; }
      fi
      command -v resetprop >/dev/null 2>&1 || { _pr_failed=1; continue; }
      resetprop -n "$_pr_prop" "$_pr_want" >/dev/null 2>&1 || { _pr_failed=1; continue; }
      _pr_now="$(getprop "$_pr_prop" 2>/dev/null)"
      [ "$_pr_now" = "$_pr_want" ] || { _pr_failed=1; continue; }
    fi
  done
  if [ "$_pr_failed" != 0 ]; then
    [ "$_pr_mode" = stock ] && _pr_state=restore_failed || _pr_state=write_failed
  fi
  printf 'camtools|preview|mode=%s|state=%s|camera=%s|vendor=%s\n' \
    "$_pr_mode" "$_pr_state" "$(_ct_preview_value persist.camera.tnr.preview)" "$(_ct_preview_value persist.vendor.camera.tnr.preview)"
}
_ct_preview_status() {
  _ps_mode="$(_ct_preview_mode)"
  case "$_ps_mode" in stock|off|on) _ps_state=ready ;; *) _ps_state=config_invalid ;; esac
  _ps_owned=0
  for _ps_prop in persist.camera.tnr.preview persist.vendor.camera.tnr.preview; do
    [ -f "$(_ct_preview_base "$_ps_prop")" ] && _ps_owned=$((_ps_owned + 1))
  done
  printf 'camtools|preview|mode=%s|state=%s|owned=%s|camera=%s|vendor=%s\n' \
    "$_ps_mode" "$_ps_state" "$_ps_owned" "$(_ct_preview_value persist.camera.tnr.preview)" "$(_ct_preview_value persist.vendor.camera.tnr.preview)"
}

_ct_ns() {
  if [ "${ASB_ODM_NS:-}" != none ] && command -v nsenter >/dev/null 2>&1; then
    nsenter -t 1 -m -- "$@"
  else
    "$@"
  fi
}

_ct_to() {
  _tos="$1"; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$_tos" "$@"; else "$@"; fi
}

_ct_lock() {
  mkdir -p "$RUNDIR" 2>/dev/null
  mkdir "$RUNDIR/$1.lock" 2>/dev/null && return 0
  _lk_m="$(stat -c %Y "$RUNDIR/$1.lock" 2>/dev/null)"
  case "$_lk_m" in ''|*[!0-9]*) return 1 ;; esac
  [ $(( $(_ct_now) - _lk_m )) -gt "${2:-300}" ] || return 1
  rmdir "$RUNDIR/$1.lock" 2>/dev/null
  mkdir "$RUNDIR/$1.lock" 2>/dev/null
}
_ct_unlock() { rmdir "$RUNDIR/$1.lock" 2>/dev/null; return 0; }

_ct_spawn() {
  _self="${ASB_CAMTOOLS_SELF:-$0}"
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$_self" "$@" </dev/null >/dev/null 2>&1 &
  else
    nohup sh "$_self" "$@" </dev/null >/dev/null 2>&1 &
  fi
}

_ct_cam_line() { awk -F'|' '$1 ~ /\/camera\/conf_tuning_params\.json$/ && $2 != "" { print; exit }' "$ODM_MAN" 2>/dev/null; }
_ct_base() { printf '%s/odm_etc_camera_conf_tuning_params.json.asbbase' "$TWBASE"; }
_ct_is_stock() { grep -m1 -o '"Main1x_Rgb2YuvParams"[^]]*]' "$1" 2>/dev/null | grep -q -- '-0\.1687[0-9]*'; }
_ct_hash() { _ct_ns cat "$1" 2>/dev/null | cksum 2>/dev/null | awk '{print $1 "-" $2}'; }
_ct_live() { [ -f "$2" ] && _ct_ns cmp -s "$2" "$1" 2>/dev/null; }

_ct_feature_camera() {
  _fv="$(grep -E '^[[:space:]]*CAMERA=' "$MD/features.conf" 2>/dev/null | tail -n 1 | sed 's/^[^=]*=//; s/#.*//' | tr -d '[:space:]\r')"
  [ "$_fv" = 1 ]
}

_ct_platform_skip() {
  case "$(getprop ro.board.platform 2>/dev/null)" in pineapple|sm8650*) ;; *) return 1 ;; esac
  { [ -d /data/adb/ap ] || [ -f /data/adb/apd ]; } && [ ! -f /data/adb/ksud ]
}

_ct_route_pre() {
  _ct_feature_camera || { printf 'feature_off'; return 0; }
  [ -f "$ASBD/vendor_overlay_blocked" ] && { printf 'overlay_blocked'; return 0; }
  _ct_platform_skip && { printf 'platform_skip'; return 0; }
  [ -r "$MD/runtime/asb_tweaks.sh" ] && [ -r "$MD/runtime/asb_odm_rebind.sh" ] || { printf 'no_engine'; return 0; }
  _rl="$(_ct_cam_line)"
  [ -n "$_rl" ] || { grep -q '^[[:space:]]*camera_tunable=0' "$ASBD/install_probe.txt" 2>/dev/null && printf 'no_table' || printf 'no_bind'; return 0; }
  [ -f "${_rl#*\|}" ] || { printf 'no_payload'; return 0; }
  _ct_is_stock "$(_ct_base)" || { printf 'no_stock_base'; return 0; }
  printf -- '-'
}

_ct_route() {
  _rr="$(_ct_route_pre)"
  [ "$_rr" = - ] || { printf 'reboot|%s' "$_rr"; return 0; }
  _rl="$(_ct_cam_line)"
  _ct_live "${_rl%%\|*}" "${_rl#*\|}" || { printf 'reboot|not_live'; return 0; }
  printf 'live|-'
}

_ct_busy() {
  [ -f "$GUARD" ] && { printf 'busy'; return 0; }
  _ct_to 10 dumpsys media.camera 2>/dev/null | awk '
    /Active Camera Clients/ { f = 1; s = "free"; next }
    f == 1 && /Camera ID/ { s = "busy"; f = 2 }
    f == 1 && /\]/ { f = 2 }
    END { print (s == "" ? "unknown" : s) }'
}

_ct_svc_pid() { getprop "init.svc_debug_pid.$1" 2>/dev/null | tr -cd '0-9'; }

_ct_restart() {
  _rs_list="$(getprop 2>/dev/null | sed -n 's/^\[init\.svc\.\(vendor\.camera[^]]*provider[^]]*\)\]: \[running\]$/\1/p' | tr -cd 'A-Za-z0-9_.@\n-' | head -n 4) cameraserver"
  _rs_before=''
  for _rs in $_rs_list; do _rs_before="$_rs_before $_rs=$(_ct_svc_pid "$_rs")"; done
  for _rs in $_rs_list; do setprop ctl.restart "$_rs" 2>/dev/null; done
  _ri=0
  while [ "$_ri" -lt "$RESTART_WAIT" ]; do
    sleep 1
    _rok=1
    for _rs in $_rs_list; do
      [ "$(getprop "init.svc.$_rs" 2>/dev/null)" = running ] || { _rok=0; break; }
      _rp0="$(printf '%s\n' $_rs_before | sed -n "s/^$_rs=//p" | head -n 1)"
      [ -n "$_rp0" ] && [ "$_rp0" = "$(_ct_svc_pid "$_rs")" ] && { _rok=0; break; }
    done
    [ "$_rok" = 1 ] && { printf 'done'; return 0; }
    _ri=$((_ri + 1))
  done
  printf 'slow'
}

_ct_gstate() {
  mkdir -p "$RUNDIR" 2>/dev/null
  printf 'state=%s\nreason=%s\nrestart=%s\ntime=%s\n' "$1" "${2:--}" "${3:--}" "$(_ct_now)" > "$RUNDIR/grade.state.tmp" 2>/dev/null \
    && mv -f "$RUNDIR/grade.state.tmp" "$RUNDIR/grade.state" 2>/dev/null
  return 0
}
_ct_gread() { sed -n "s/^$1=//p" "$RUNDIR/grade.state" 2>/dev/null | head -n 1; }

_ct_rebind() {
  ASB_ODM_PEEK="$PEEK" ASB_ODM_MAN="$ODM_MAN" ASB_ODM_MODDIR="$MD" sh "$MD/runtime/asb_odm_rebind.sh" apply camera >/dev/null 2>&1
  return 0
}

_ct_after_change() {
  case "$(_ct_busy)" in
    free) _ct_gstate applied "$1" "$(_ct_restart)" ;;
    busy) _ct_gstate waiting "$1" -; _ct_spawn grade-wait ;;
    *) _ct_gstate reboot camera_state_unknown - ;;
  esac
}

_ct_grade_apply() {
  mkdir -p "$RUNDIR" "$STATE" 2>/dev/null
  _ct_lock grade || { printf 'camtools|grade_apply|state=busy\n'; return 0; }
  [ -f "$PEEK" ] && rm -f "$PEEK" 2>/dev/null
  _ga_pre="$(_ct_route_pre)"
  if [ "$_ga_pre" != - ]; then
    _ct_gstate reboot "$_ga_pre" -
  else
    _ga_line="$(_ct_cam_line)"; _ga_t="${_ga_line%%\|*}"; _ga_p="${_ga_line#*\|}"
    _ga_h0="$(_ct_hash "$_ga_t")"
    ( asb_log() { :; }
      . "$MD/runtime/asb_tweaks.sh"
      ASB_TWEAK_BASE_DIR="$TWBASE"
      asb_tw_camera_tuning "$MD" "$CONF" ) >/dev/null 2>&1
    _ct_rebind
    if ! _ct_live "$_ga_t" "$_ga_p"; then
      _ct_gstate reboot not_live -
    elif [ "$_ga_h0" = "$(_ct_hash "$_ga_t")" ]; then
      _ct_gstate applied unchanged none
    else
      _ct_after_change style
    fi
  fi
  _ct_unlock grade
  _ct_log "grade: apply -> $(_ct_gread state) ($(_ct_gread reason), restart $(_ct_gread restart))"
  printf 'camtools|grade_apply|state=%s|reason=%s|restart=%s\n' "$(_ct_gread state)" "$(_ct_gread reason)" "$(_ct_gread restart)"
}

_ct_grade_wait() {
  _ct_lock wait "$((WAIT_MAX + 60))" || return 0
  trap '_ct_unlock wait' EXIT
  _gw_t=0; _gw_free=0; _gw_known=0
  while [ "$_gw_t" -lt "$WAIT_MAX" ]; do
    [ "$(_ct_gread state)" = waiting ] || return 0
    sleep "$WAIT_STEP"
    _gw_t=$((_gw_t + WAIT_STEP))
    case "$(_ct_busy)" in
      free) _gw_known=1; _gw_free=$((_gw_free + 1)) ;;
      busy) _gw_known=1; _gw_free=0 ;;
      *) _gw_free=0 ;;
    esac
    if [ "$_gw_free" -ge 2 ]; then
      [ "$(_ct_gread state)" = waiting ] || return 0
      _gw_r="$(_ct_gread reason)"
      _ct_gstate applied "$_gw_r" "$(_ct_restart)"
      _ct_log "grade: the camera closed, camera service restarted ($_gw_r)"
      return 0
    fi
  done
  [ "$(_ct_gread state)" = waiting ] || return 0
  if [ "$_gw_known" = 1 ]; then _ct_gstate reboot camera_busy_timeout -; else _ct_gstate reboot camera_state_unknown -; fi
}

_ct_peek_left() {
  [ -f "$PEEK" ] || { printf 0; return 0; }
  _pe="$(tr -cd '0-9' < "$PEEK" 2>/dev/null)"
  [ -n "$_pe" ] || { printf 0; return 0; }
  _pl=$((_pe - $(_ct_now)))
  [ "$_pl" -gt 0 ] || _pl=0
  printf '%s' "$_pl"
}

_ct_peek_start() {
  _ps_s="${1:-90}"
  case "$_ps_s" in ''|*[!0-9]*) _ps_s=90 ;; esac
  [ "$_ps_s" -lt 30 ] && _ps_s=30
  [ "$_ps_s" -gt 180 ] && _ps_s=180
  [ -f "$PEEK" ] && { printf 'camtools|peek_start|state=active|left=%s\n' "$(_ct_peek_left)"; return 0; }
  _ps_r="$(_ct_route)"
  case "$_ps_r" in live\|*) ;; *) printf 'camtools|peek_start|state=unavailable|reason=%s\n' "${_ps_r#*\|}"; return 0 ;; esac
  case "$(_ct_busy)" in
    free) ;;
    busy) printf 'camtools|peek_start|state=camera_busy\n'; return 0 ;;
    *) printf 'camtools|peek_start|state=unavailable|reason=camera_state_unknown\n'; return 0 ;;
  esac
  _ct_lock grade || { printf 'camtools|peek_start|state=busy\n'; return 0; }
  _ps_line="$(_ct_cam_line)"; _ps_t="${_ps_line%%\|*}"; _ps_p="${_ps_line#*\|}"
  _ps_g="$_ps_p.peek.$$"
  if ! cp -f "$(_ct_base)" "$_ps_g" 2>/dev/null; then
    rm -f "$_ps_g" 2>/dev/null; _ct_unlock grade
    printf 'camtools|peek_start|state=failed|reason=write_failed\n'; return 0
  fi
  chmod --reference="$_ps_p" "$_ps_g" 2>/dev/null || chmod 0644 "$_ps_g" 2>/dev/null
  _ps_ctx="$(ls -Zd "$_ps_p" 2>/dev/null | awk '{print $1}')"
  case "$_ps_ctx" in u:object_r:*) chcon "$_ps_ctx" "$_ps_g" 2>/dev/null ;; esac
  printf '%s\n' "$(( $(_ct_now) + _ps_s ))" > "$PEEK" 2>/dev/null
  if ! mv -f "$_ps_g" "$_ps_p" 2>/dev/null; then
    rm -f "$_ps_g" "$PEEK" 2>/dev/null; _ct_unlock grade
    printf 'camtools|peek_start|state=failed|reason=write_failed\n'; return 0
  fi
  _ct_rebind
  if ! _ct_live "$_ps_t" "$_ps_p"; then
    rm -f "$PEEK" 2>/dev/null; _ct_rebind; _ct_unlock grade
    _ct_log "peek: the stock table did not become live, selected style kept"
    printf 'camtools|peek_start|state=failed|reason=not_live\n'; return 0
  fi
  _ct_gstate applied peek_start "$(_ct_restart)"
  _ct_unlock grade
  _ct_spawn peek-timer
  _ct_log "peek: stock tone table for ${_ps_s}s, camera service restart $(_ct_gread restart)"
  printf 'camtools|peek_start|state=active|left=%s|restart=%s\n' "$_ps_s" "$(_ct_gread restart)"
}

_ct_peek_end() {
  [ -f "$PEEK" ] || { printf 'camtools|peek_end|state=idle\n'; return 0; }
  _ct_lock grade || { printf 'camtools|peek_end|state=busy\n'; return 0; }
  rm -f "$PEEK" 2>/dev/null
  _ct_rebind
  _ct_after_change "peek_${1:-manual}"
  _ct_unlock grade
  _ct_log "peek: back to the selected style (${1:-manual}), $(_ct_gread state)"
  printf 'camtools|peek_end|state=%s|restart=%s\n' "$(_ct_gread state)" "$(_ct_gread restart)"
}

_ct_peek_timer() {
  _ct_lock peek 400 || return 0
  trap '_ct_unlock peek' EXIT
  while [ -f "$PEEK" ]; do
    _pt_l="$(_ct_peek_left)"
    [ "$_pt_l" -gt 0 ] 2>/dev/null || break
    [ "$_pt_l" -gt 5 ] && _pt_l=5
    sleep "$_pt_l"
  done
  _pt_i=0
  while [ -f "$PEEK" ] && [ "$_pt_i" -lt 5 ]; do
    case "$(_ct_peek_end auto)" in *state=busy*) sleep 2 ;; *) break ;; esac
    _pt_i=$((_pt_i + 1))
  done
}

_ct_grade_status() {
  _gs_st="$(_ct_gread state)"; _gs_tm="$(_ct_gread time)"
  case "$_gs_tm" in ''|*[!0-9]*) _gs_tm=0 ;; esac
  if [ "$_gs_st" = waiting ] && [ ! -d "$RUNDIR/wait.lock" ] && [ $(( $(_ct_now) - _gs_tm )) -gt 30 ]; then
    _ct_gstate reboot camera_busy_timeout -
  fi
  if [ -f "$PEEK" ] && [ "$(_ct_peek_left)" = 0 ] && [ ! -d "$RUNDIR/peek.lock" ]; then
    _ct_peek_end overdue >/dev/null
  fi
  _gs_r="$(_ct_route)"
  _gs_pk=0; [ -f "$PEEK" ] && _gs_pk=1
  _gs_b=missing; _ct_is_stock "$(_ct_base)" && _gs_b=stock
  printf 'camtools|grade|route=%s|reason=%s|state=%s|why=%s|restart=%s|time=%s|peek=%s|peek_left=%s|base=%s\n' \
    "${_gs_r%%\|*}" "${_gs_r#*\|}" "$(_ct_gread state | tr -cd 'a-z_')" "$(_ct_gread reason | tr -cd 'a-z_')" \
    "$(_ct_gread restart | tr -cd 'a-z')" "$(_ct_gread time | tr -cd '0-9')" "$_gs_pk" "$(_ct_peek_left)" "$_gs_b"
}

_ct_style_ok() { printf '%s' "$1" | grep -Eq '^([0-9a-f][0-9a-f]){1,48}$'; }
_ct_num_le() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "$1" -le "$2" ]; }

_ct_style_list() {
  _sl_n=0
  if [ -s "$STATE/styles" ]; then
    while IFS='|' read -r _sn _s1 _s2 _s3 _s4 _s5; do
      _ct_style_ok "$_sn" || continue
      printf 'camtools|style|name=%s|level=%s|contrast=%s|grain=%s|portrait=%s|lowlight=%s\n' "$_sn" "$_s1" "$_s2" "$_s3" "$_s4" "$_s5"
      _sl_n=$((_sl_n + 1))
    done < "$STATE/styles"
  fi
  printf 'camtools|styles|count=%s|max=%s\n' "$_sl_n" "$STYLE_MAX"
}

_ct_style_save() {
  if ! { _ct_style_ok "$1" && _ct_num_le "$2" 10 && _ct_num_le "$3" 10 && _ct_num_le "$4" 10 && _ct_num_le "$5" 6 && _ct_num_le "$6" 10; }; then
    printf 'camtools|style_save|state=invalid\n'; return 0
  fi
  mkdir -p "$STATE" 2>/dev/null || { printf 'camtools|style_save|state=error\n'; return 0; }
  grep -v "^$1|" "$STATE/styles" > "$STATE/styles.tmp" 2>/dev/null
  _ss_n="$(grep -c . "$STATE/styles.tmp" 2>/dev/null)"
  if [ "${_ss_n:-0}" -ge "$STYLE_MAX" ] 2>/dev/null; then
    rm -f "$STATE/styles.tmp" 2>/dev/null; printf 'camtools|style_save|state=full\n'; return 0
  fi
  printf '%s|%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" "$5" "$6" >> "$STATE/styles.tmp"
  mv -f "$STATE/styles.tmp" "$STATE/styles" 2>/dev/null || { printf 'camtools|style_save|state=error\n'; return 0; }
  printf 'camtools|style_save|state=saved\n'
}

_ct_style_delete() {
  _ct_style_ok "$1" || { printf 'camtools|style_delete|state=invalid\n'; return 0; }
  [ -f "$STATE/styles" ] || { printf 'camtools|style_delete|state=absent\n'; return 0; }
  grep -v "^$1|" "$STATE/styles" > "$STATE/styles.tmp" 2>/dev/null
  mv -f "$STATE/styles.tmp" "$STATE/styles" 2>/dev/null
  printf 'camtools|style_delete|state=deleted\n'
}

_ct_passport_read() {
  _ct_to 15 dumpsys media.camera 2>/dev/null | awk '
    function num(x) { return x + 0 }
    function flush(   i, px, l) {
      if (cur == "" || tag == "") { tag = ""; n = 0; return }
      if (tag == "android.lens.facing") face[cur] = tolower(v[1])
      else if (tag ~ /^android\.scaler\.availableStreamConfigurations(MaximumResolution)?$/) {
        for (i = 1; i + 3 <= n; i += 4) {
          if (v[i + 3] != "OUTPUT" && v[i + 3] != "0") continue
          px = num(v[i + 1]) * num(v[i + 2])
          if (px > maxpx[cur]) { maxpx[cur] = px; mw[cur] = v[i + 1]; mh[cur] = v[i + 2] }
        }
      } else if (tag == "android.control.aeAvailableTargetFpsRanges") {
        for (i = 2; i <= n; i += 2) if (num(v[i]) > fps[cur]) fps[cur] = num(v[i])
      } else if (tag == "android.control.availableHighSpeedVideoConfigurations") {
        for (i = 4; i <= n; i += 5) if (num(v[i]) > hs[cur]) hs[cur] = num(v[i])
      } else if (tag == "android.lens.info.availableOpticalStabilization") {
        for (i = 1; i <= n; i++) if (v[i] == "ON" || v[i] == "1") ois[cur] = 1
      } else if (tag == "android.control.availableVideoStabilizationModes") {
        for (i = 1; i <= n; i++) if (v[i] == "ON" || v[i] == "PREVIEW_STABILIZATION" || v[i] == "1" || v[i] == "2") eis[cur] = 1
      } else if (tag == "android.request.availableCapabilities") {
        for (i = 1; i <= n; i++) { if (v[i] == "RAW" || v[i] == "3") raw[cur] = 1; if (v[i] == "LOGICAL_MULTI_CAMERA" || v[i] == "11") lg[cur] = 1 }
      } else if (tag == "android.lens.info.availableFocalLengths") foc[cur] = num(v[1])
      else if (tag == "android.sensor.info.physicalSize") { sw[cur] = num(v[1]); sh[cur] = num(v[2]) }
      tag = ""; n = 0
    }
    /static information/ || /Physical camera [^ ]+ characteristics/ {
      flush()
      id = ""
      if ($0 ~ /Physical camera/) { id = $0; sub(/.*Physical camera /, "", id); sub(/ .*/, "", id); id = "p" id }
      else { id = $0; sub(/ \(v[0-9].*/, "", id); sub(/.*\//, "", id); sub(/.* /, "", id) }
      gsub(/[^A-Za-z0-9]/, "", id)
      cur = id
      if (cur != "" && !(cur in seen)) { seen[cur] = 1; order[++ids] = cur }
      next
    }
    /dynamic info/ { flush(); cur = ""; next }
    cur != "" && /^[[:space:]]*[A-Za-z0-9_.]+ \([0-9a-fA-F]+\): [a-z0-9]+\[/ { flush(); tag = $1; n = 0; next }
    cur != "" && tag != "" && /^[[:space:]]*\[/ {
      line = $0; gsub(/[][]/, " ", line)
      m = split(line, a, " ")
      for (j = 1; j <= m && n < 4000; j++) v[++n] = a[j]
      next
    }
    END {
      flush()
      shown = 0
      for (k = 1; k <= ids && shown < 16; k++) {
        c = order[k]
        if (face[c] == "" && maxpx[c] == 0 && fps[c] == 0) continue
        if (c ~ /^p/ && (substr(c, 2) in seen)) continue
        eq = 0
        if (foc[c] > 0 && sw[c] > 0 && sh[c] > 0) eq = foc[c] * 43.27 / sqrt(sw[c] * sw[c] + sh[c] * sh[c])
        printf "camtools|passport_cam|id=%s|facing=%s|res=%sx%s|mp=%.1f|fps=%d|hs=%d|ois=%d|eis=%d|raw=%d|logical=%d|eq_mm=%d\n", \
          c, (face[c] == "" ? "unknown" : face[c]), (mw[c] == "" ? 0 : mw[c]), (mh[c] == "" ? 0 : mh[c]), maxpx[c] / 1000000, \
          fps[c], hs[c], ois[c] + 0, eis[c] + 0, raw[c] + 0, lg[c] + 0, eq + 0.5
        shown++
      }
      printf "camtools|passport|state=%s|cameras=%d\n", (shown ? "ok" : "empty"), shown
    }'
}

_ct_coverage() {
  _cv_src=stock; _cv_f="$(_ct_base)"
  if ! _ct_is_stock "$_cv_f"; then
    _cv_f="$RUNDIR/coverage.src"; _cv_src=live
    _ct_ns cat /odm/etc/camera/conf_tuning_params.json > "$_cv_f" 2>/dev/null || _cv_f=''
  fi
  if [ -z "$_cv_f" ] || [ ! -s "$_cv_f" ]; then
    printf 'camtools|coverage|src=none\n'; return 0
  fi
  _cv_mx=''
  for _cv_k in Main1x Main2x UW Tele1 Tele2; do
    grep -q "\"${_cv_k}_Rgb2YuvParams\"" "$_cv_f" 2>/dev/null && _cv_mx="${_cv_mx:+$_cv_mx+}$_cv_k"
  done
  _cv_c() { grep -oE "$1" "$_cv_f" 2>/dev/null | wc -l | tr -d ' '; }
  printf 'camtools|coverage|src=%s|matrix=%s|blend=%s|sharp=%s|grain=%s|contrast=%s|portrait=%s|lowlight=%s\n' "$_cv_src" "${_cv_mx:--}" \
    "$(_cv_c '"[A-Za-z]*BlendWeight"')" "$(_cv_c '"(BnScale|QbcScale)"')" "$(_cv_c '"addNoiseWeight[A-Za-z0-9_]*"')" \
    "$(_cv_c '"(low20XcontrastScale|high20XcontrastScale|faceBackContrastScale|SatuColorScale|sunsetSatScale)"')" \
    "$(_cv_c '"EnhanceNet[A-Za-z]*Portrait[A-Za-z]*Params"')" "$(_cv_c '"(MacroParams|LivehouseParams)"')"
  [ "$_cv_src" = live ] && rm -f "$_cv_f" 2>/dev/null
  return 0
}

_ct_passport() {
  mkdir -p "$RUNDIR" 2>/dev/null
  if [ "${1:-}" = refresh ] || ! grep -q '^camtools|passport|' "$RUNDIR/passport" 2>/dev/null; then
    _ct_passport_read > "$RUNDIR/passport.tmp" 2>/dev/null
    grep -q '^camtools|passport|state=ok' "$RUNDIR/passport.tmp" 2>/dev/null && mv -f "$RUNDIR/passport.tmp" "$RUNDIR/passport" 2>/dev/null
  fi
  if [ -s "$RUNDIR/passport" ]; then cat "$RUNDIR/passport"; else cat "$RUNDIR/passport.tmp" 2>/dev/null || printf 'camtools|passport|state=empty|cameras=0\n'; fi
  rm -f "$RUNDIR/passport.tmp" 2>/dev/null
  _ct_coverage
}

_ct_thermal() {
  _ct_to 10 dumpsys thermalservice 2>/dev/null | awk '
    function fld(s, k,   r) { if (!match(s, k "=[^,}]*")) return ""; r = substr(s, RSTART + length(k) + 1, RLENGTH - length(k) - 1); return r }
    /Thermal Status:/ { st = $NF + 0 }
    /^[^ \t]/ { sec = "" }
    /Current temperatures from HAL/ { sec = "cur" }
    /static thresholds from HAL/ { sec = "thr" }
    sec == "cur" && /Temperature\{/ && /mType=3[,}]/ {
      nm = fld($0, "mName"); tv = fld($0, "mValue")
      if (tv != "" && tv !~ /NaN/) { cur[nm] = tv + 0; have = 1 }
    }
    sec == "thr" && /TemperatureThreshold\{/ && /mType=3[,}]/ {
      nm = fld($0, "mName")
      t = $0; sub(/.*mHotThrottlingThresholds=\[/, "", t); sub(/\].*/, "", t)
      k = split(t, a, ",")
      for (i = 2; i <= k; i++) { gsub(/[ \t]/, "", a[i]); if (a[i] != "" && a[i] !~ /NaN/) { lim[nm] = a[i] + 0; break } }
    }
    END {
      best = ""; bh = 0; hot = ""; hv = -999
      for (nm in cur) {
        if (cur[nm] > hv) { hv = cur[nm]; hot = nm }
        if (nm in lim) { h = lim[nm] - cur[nm]; if (best == "" || h < bh) { best = nm; bh = h } }
      }
      if (!have) { printf "camtools|thermal|state=none|status=%d\n", st; exit }
      if (best != "") printf "camtools|thermal|state=ok|status=%d|sensor=%s|temp=%.1f|limit=%.1f|headroom=%.1f\n", st, best, cur[best], lim[best], bh
      else printf "camtools|thermal|state=no_limit|status=%d|sensor=%s|temp=%.1f\n", st, hot, hv
    }' | tr -cd 'A-Za-z0-9|=._,:\n-' | head -n 1
}

_ct_boot() {
  until [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ]; do sleep 5; done
  if [ -f "$STATE/webcam" ]; then
    _wr="$(_ct_wc_prepare)"
    _ct_log "webcam: boot prepare $_wr, $WC_PROP=$(getprop "$WC_PROP" 2>/dev/null)"
  fi
  [ -f "$STATE/launch" ] || return 0
  sleep "$BOOT_DELAY"
  _cc="$(_ct_cam_component)"; _cp="${_cc%%/*}"
  [ -n "$_cp" ] || return 0
  _f="$(_ct_filter "$_cp")"
  case "$_f" in
    speed|everything) return 0 ;;
    unknown) _ct_log "launch: boot check could not read the compile state of $_cp"; return 0 ;;
  esac
  _ct_log "launch: boot check found $_cp at $_f, compiling again"
  _ct_la_worker "$_cp" compile
}

case "$MODE" in
  status)
    _ct_wc_status
    _ct_la_status
    _ct_preview_status
    ;;
  webcam)
    case "$SUB" in
      on|off) _ct_wc_set "$SUB" ;;
      start) _ct_wc_start ;;
      stop) _ct_wc_stop ;;
      prop) _ct_wc_prop ;;
      prepare) printf 'camtools|webcam_prepare|state=%s\n' "$(_ct_wc_prepare)" ;;
      *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
    esac
    ;;
  launch)
    case "$SUB" in
      on|off) _ct_la_set "$SUB" ;;
      measure) _ct_la_measure ;;
      *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
    esac
    ;;
  preview)
    case "$SUB" in
      status) _ct_preview_status ;;
      apply) _ct_preview_run "$(_ct_preview_mode)" ;;
      restore) _ct_preview_run stock ;;
      *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
    esac
    ;;
  launch-worker)
    case "${3:-}" in compile|reset) ;; *) exit 2 ;; esac
    case "$SUB" in ''|*[!A-Za-z0-9_.]*) exit 2 ;; esac
    _ct_la_worker "$SUB" "$3"
    ;;
  flags)
    _fw=0; [ -f "$STATE/webcam" ] && _fw=1
    _fl=0; [ -f "$STATE/launch" ] && _fl=1
    printf 'camtools|flags|webcam=%s|launch=%s\n' "$_fw" "$_fl"
    ;;
  grade)
    case "$SUB" in
      apply) _ct_grade_apply ;;
      status) _ct_grade_status ;;
      *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
    esac
    ;;
  grade-wait) _ct_grade_wait ;;
  peek)
    case "$SUB" in
      start) _ct_peek_start "${3:-90}" ;;
      end) _ct_peek_end manual ;;
      *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
    esac
    ;;
  peek-timer) _ct_peek_timer ;;
  style)
    case "$SUB" in
      list) _ct_style_list ;;
      save) _ct_style_save "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" "${8:-}" ;;
      delete) _ct_style_delete "${3:-}" ;;
      *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
    esac
    ;;
  passport) _ct_passport "$SUB" ;;
  thermal) _ct_thermal ;;
  boot) _ct_boot ;;
  log) [ -s "$STATE/log" ] && tail -n 40 "$STATE/log" 2>/dev/null || printf 'camtools|log|empty\n' ;;
  *) printf 'camtools|error|unknown_command\n'; exit 2 ;;
esac
