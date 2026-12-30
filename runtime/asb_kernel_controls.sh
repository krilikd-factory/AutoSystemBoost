#!/system/bin/sh

case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
ASB_KC_MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
[ -r "$ASB_KC_MODDIR/runtime/asb_settings.sh" ] && . "$ASB_KC_MODDIR/runtime/asb_settings.sh"
ASB_KC_CONF="${ASB_CONF:-$ASB_KC_MODDIR/config/governor.conf}"
ASB_KC_STATE="${ASB_KERNEL_STATE_DIR:-/data/adb/asb/kernel_controls}"
ASB_KC_DBG_MP=""
ASB_KC_DBG_VAR=""

_asb_kc_cat() {
  _ak_s=""
  case "${KSH_VERSION:-}" in
    *KSH*) [ -r "$1" ] || return 1; { _ak_s="$(<"$1")"; } 2>/dev/null ;;
    *) _ak_s="$(cat "$1" 2>/dev/null)" ;;
  esac
}
asb_kc_strip() { case "$_ak_s" in *[!0-9A-Za-z_-]*) _ak_s="$(printf '%s' "$_ak_s" | tr -d ' \t\r\n')" ;; esac; }
asb_kc_slurp() { _asb_kc_cat "$1"; asb_kc_strip; }   # the file without white space
asb_kc_prev_read() {   # $1 a .prev file: _ak_s its value, _akpv_id the kernel it belongs to ("" = untagged)
  _ak_s=""; _akpv_id=""
  [ -r "$1" ] && { read -r _ak_s; read -r _akpv_id; } < "$1" 2>/dev/null
  asb_kc_strip
  if [ -z "$_akpv_id" ] && [ -s "$1.kid" ]; then _akpv_id="$(cat "$1.kid" 2>/dev/null)"; fi
  [ -n "$_akpv_id" ]
}

asb_kc_node_v() {
  case "$1" in
    kernel_mglru_min_ttl) _akn_p="${ASB_MGLRU_MIN_TTL_NODE:-/sys/kernel/mm/lru_gen/min_ttl_ms}" ;;
    mglru_mode) _akn_p="${ASB_MGLRU_ENABLED_NODE:-/sys/kernel/mm/lru_gen/enabled}" ;;
    kernel_timer_migration) _akn_p="${ASB_TIMER_MIGRATION_NODE:-/proc/sys/kernel/timer_migration}" ;;
    kernel_sched_nr_migrate) _akn_p="${ASB_SCHED_NR_MIGRATE_NODE:-/sys/kernel/debug/sched/nr_migrate}" ;;
    kernel_sched_stats) _akn_p="${ASB_SCHED_STATS_NODE:-/proc/sys/kernel/sched_schedstats}" ;;
    kernel_sched_autogroup) _akn_p="${ASB_SCHED_AUTOGROUP_NODE:-/proc/sys/kernel/sched_autogroup_enabled}" ;;
    kernel_sched_child_runs_first) _akn_p="${ASB_SCHED_CHILD_RUNS_FIRST_NODE:-/proc/sys/kernel/sched_child_runs_first}" ;;
    kernel_hrtimer_migration) _akn_p="${ASB_HRTIMER_MIGRATION_NODE:-/proc/sys/kernel/hrtimer_migration}" ;;
    kernel_lpm_prediction)
      if [ -n "${ASB_LPM_PREDICTION_NODE:-}" ]; then
        _akn_p="$ASB_LPM_PREDICTION_NODE"
      elif [ -e "${ASB_LPM_LEVELS_NODE:-/sys/module/lpm_levels/parameters/lpm_prediction}" ]; then
        _akn_p="${ASB_LPM_LEVELS_NODE:-/sys/module/lpm_levels/parameters/lpm_prediction}"
      else
        _akn_p="${ASB_QCOM_LPM_PREDICTION_NODE:-/sys/devices/system/cpu/qcom_lpm/parameters/prediction_disabled}"
      fi
      ;;
    kernel_usb_autosuspend) _akn_p="${ASB_USB_AUTOSUSPEND_NODE:-/sys/module/usbcore/parameters/autosuspend}" ;;
    kernel_rt_boost) _akn_p="${ASB_RT_BOOST_NODE:-/proc/sys/kernel/sched_util_clamp_min_rt_default}" ;;
    kernel_bore) _akn_p="${ASB_BORE_NODE:-/proc/sys/kernel/sched_bore}" ;;
    kernel_fair) _akn_p="${ASB_FAIR_MIGRATION_COST_NODE:-/sys/kernel/debug/sched/migration_cost_ns}" ;;
    *) return 1 ;;
  esac
}
asb_kc_node() { asb_kc_node_v "$1" || return 1; printf '%s\n' "$_akn_p"; }

asb_kc_dbg_absent() {   # is this key's node only in a debugfs that nobody mounted
  case "$1" in
    kernel_sched_nr_migrate) [ -z "${ASB_SCHED_NR_MIGRATE_NODE:-}" ] && [ ! -e "${ASB_KC_DEBUGFS_DEFAULT:-/sys/kernel/debug/sched/nr_migrate}" ] ;;
    kernel_fair) [ -z "${ASB_FAIR_MIGRATION_COST_NODE:-}" ] && [ ! -e "${ASB_KC_DEBUGFS_FAIR_DEFAULT:-/sys/kernel/debug/sched/migration_cost_ns}" ] ;;
    *) return 1 ;;
  esac
}

asb_kc_dbg_up() {
  asb_kc_dbg_absent "$1" || return 0
  grep -qw debugfs "${ASB_KC_FILESYSTEMS:-/proc/filesystems}" 2>/dev/null || return 0
  _akd_mp="${ASB_KC_DEBUGFS_MP:-/dev/.asb_kc_debugfs}"
  mkdir -p "$_akd_mp" 2>/dev/null || return 0
  if mount -t debugfs debugfs "$_akd_mp" 2>/dev/null; then
    ASB_KC_DBG_MP="$_akd_mp"
    if asb_kc_dbg_absent kernel_sched_nr_migrate; then
      ASB_KC_DBG_VAR="$ASB_KC_DBG_VAR nr"; ASB_SCHED_NR_MIGRATE_NODE="$_akd_mp/sched/nr_migrate"
    fi
    if asb_kc_dbg_absent kernel_fair; then
      ASB_KC_DBG_VAR="$ASB_KC_DBG_VAR fair"; ASB_FAIR_MIGRATION_COST_NODE="$_akd_mp/sched/migration_cost_ns"
    fi
  else
    rmdir "$_akd_mp" 2>/dev/null
  fi
  return 0
}

asb_kc_dbg_down() {
  [ -n "$ASB_KC_DBG_MP" ] && [ -z "${ASB_KC_DBG_HOLD:-}" ] || return 0
  umount "$ASB_KC_DBG_MP" 2>/dev/null || umount -l "$ASB_KC_DBG_MP" 2>/dev/null
  rmdir "$ASB_KC_DBG_MP" 2>/dev/null
  case "$ASB_KC_DBG_VAR" in *nr*) ASB_SCHED_NR_MIGRATE_NODE="" ;; esac
  case "$ASB_KC_DBG_VAR" in *fair*) ASB_FAIR_MIGRATION_COST_NODE="" ;; esac
  ASB_KC_DBG_VAR=""
  ASB_KC_DBG_MP=""
  return 0
}

asb_kc_dbg_needed() {
  case "$2" in kernel_sched_nr_migrate|kernel_fair) ;; *) return 1 ;; esac
  case "$1" in
    status) return 0 ;;
    apply) asb_kc_mode_v "$2" || _akm_v=""; [ "$_akm_v" = stock ] || return 0 ;;
  esac
  asb_kc_prev_v "$2"; [ -f "$_akpv" ]
}

asb_kc_run() {
  _akrn_a="$1"; shift
  [ "$_akrn_a" = verify ] || ! asb_kc_dbg_needed "$_akrn_a" "$1" || asb_kc_dbg_up "$1"
  "asb_kc_$_akrn_a" "$@"
  _akrn_rc=$?
  asb_kc_dbg_down
  return "$_akrn_rc"
}

asb_kc_clean() { printf '%s' "$1" | tr -d ' \t\r\n'; }

asb_kc_conf_load() {
  _akcl="$(grep -E '^[[:space:]]*(mglru_mode|kernel_[a-z_]+)=' "$ASB_KC_CONF" 2>/dev/null)"
  _akcl_ifs="$IFS"; IFS="
"; set -f
  for _akcl_l in $_akcl; do
    IFS="$_akcl_ifs"
    _ak_s="${_akcl_l%%=*}"; asb_kc_strip; _akcl_k="$_ak_s"
    case " ${_akm_have:-} " in *" $_akcl_k "*) continue ;; esac
    case "$_akcl_k" in ''|*[!a-z_]*) continue ;; esac
    _akm_have="${_akm_have:-} $_akcl_k"
    _ak_s="${_akcl_l##*=}"; asb_kc_strip
    eval "_akmc_$_akcl_k=\$_ak_s"
  done
  IFS="$_akcl_ifs"; set +f
  _akm_loaded=1
}
asb_kc_mode() { asb_kc_mode_v "$1" || return 1; printf '%s\n' "$_akm_v"; }
asb_kc_mode_v() {
  if [ -n "${_akm_loaded:-}" ]; then eval "_akm_v=\${_akmc_$1:-}"
  else _akm_v="$(grep -E "^[[:space:]]*$1=" "$ASB_KC_CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \t\r\n')"; fi
  case "$1:$_akm_v" in
    kernel_mglru_min_ttl:) _akm_v=stock ;;
    kernel_mglru_min_ttl:stock|kernel_mglru_min_ttl:1000|kernel_mglru_min_ttl:2000) ;;
    kernel_mglru_min_ttl:*) ;;
    mglru_mode:stock|mglru_mode:off|mglru_mode:on|mglru_mode:smart) ;;
    mglru_mode:*) _akm_v=smart ;;
    kernel_timer_migration:stock|kernel_timer_migration:auto|kernel_timer_migration:off|kernel_timer_migration:on) ;;
    kernel_timer_migration:*) _akm_v=off ;;
    kernel_sched_nr_migrate:stock|kernel_sched_nr_migrate:auto|kernel_sched_nr_migrate:1|kernel_sched_nr_migrate:2|kernel_sched_nr_migrate:4|kernel_sched_nr_migrate:8|kernel_sched_nr_migrate:16) ;;
    kernel_sched_nr_migrate:*) _akm_v=4 ;;
    kernel_sched_stats:stock|kernel_sched_stats:auto|kernel_sched_stats:off) ;;
    kernel_sched_stats:*) _akm_v=stock ;;
    kernel_sched_autogroup:stock|kernel_sched_autogroup:off|kernel_sched_autogroup:on) ;;
    kernel_sched_autogroup:*) _akm_v=stock ;;
    kernel_sched_child_runs_first:stock|kernel_sched_child_runs_first:off|kernel_sched_child_runs_first:on) ;;
    kernel_sched_child_runs_first:*) _akm_v=stock ;;
    kernel_hrtimer_migration:stock|kernel_hrtimer_migration:auto|kernel_hrtimer_migration:off|kernel_hrtimer_migration:on) ;;
    kernel_hrtimer_migration:*) _akm_v=auto ;;
    kernel_lpm_prediction:stock|kernel_lpm_prediction:auto|kernel_lpm_prediction:off|kernel_lpm_prediction:on) ;;
    kernel_lpm_prediction:*) _akm_v=auto ;;
    kernel_usb_autosuspend:stock|kernel_usb_autosuspend:off|kernel_usb_autosuspend:on) ;;
    kernel_usb_autosuspend:*) _akm_v=stock ;;
    kernel_rt_boost:stock|kernel_rt_boost:auto|kernel_rt_boost:0|kernel_rt_boost:128|kernel_rt_boost:256|kernel_rt_boost:512) ;;
    kernel_rt_boost:*) _akm_v=stock ;;
    kernel_bore:stock|kernel_bore:auto|kernel_bore:off|kernel_bore:on) ;;
    kernel_bore:*) _akm_v=stock ;;
    kernel_fair:stock|kernel_fair:auto|kernel_fair:off|kernel_fair:on) ;;
    kernel_fair:*) _akm_v=stock ;;
    *) return 1 ;;
  esac
}

asb_kc_valid_value() {
  _akv_key="$1" _akv_v="$2"
  case "$_akv_key" in
    kernel_timer_migration|kernel_sched_stats|kernel_sched_autogroup|kernel_sched_child_runs_first|kernel_hrtimer_migration|kernel_lpm_prediction|kernel_bore) case "$_akv_v" in 0|1) return 0 ;; *) return 1 ;; esac ;;
    kernel_usb_autosuspend)
      case "$_akv_v" in
        -1) return 0 ;;
        ''|*[!0-9]*) return 1 ;;
        *) [ "${#_akv_v}" -le 9 ] ;;
      esac
      ;;
    kernel_sched_nr_migrate|kernel_mglru_min_ttl|kernel_fair)
      case "$_akv_v" in ''|*[!0-9]*) return 1 ;; esac
      [ "${#_akv_v}" -le 9 ]
      ;;
    kernel_rt_boost)
      case "$_akv_v" in ''|*[!0-9]*) return 1 ;; esac
      [ "${#_akv_v}" -le 4 ] && [ "$_akv_v" -le 1024 ]
      ;;
    mglru_mode)
      case "$_akv_v" in
        ''|*[!0-9A-Za-z]*) return 1 ;;
        0[xX]*)
          _akv_h="${_akv_v#??}"
          case "$_akv_h" in ''|*[!0-9A-Fa-f]*) return 1 ;; esac
          [ "${#_akv_h}" -le 8 ]
          ;;
        *[!0-9]*) return 1 ;;
        *) [ "${#_akv_v}" -le 9 ] ;;
      esac
      ;;
    *) return 1 ;;
  esac
}

asb_kc_number() {
  _akn_v="$1"
  case "$_akn_v" in
    0[xX]*) printf '%d\n' "$_akn_v" 2>/dev/null ;;
    -1) printf '%s\n' -1 ;;
    ''|*[!0-9]*) return 1 ;;
    *) printf '%d\n' "$_akn_v" 2>/dev/null ;;
  esac
}

asb_kc_same() {
  case "$1:$2" in
    0:0|[1-9]:0|0:[1-9]) [ "$1" = "$2" ]; return $? ;;
    *[!0-9:]*|:*|*:|0*|*:0*) ;;
    *) [ "$1" = "$2" ]; return $? ;;
  esac
  _aks_a="$(asb_kc_number "$1")" || return 1
  _aks_b="$(asb_kc_number "$2")" || return 1
  [ "$_aks_a" = "$_aks_b" ]
}

asb_kc_accepts() {
  asb_kc_same "$2" "$3" && return 0
  [ "$1" = mglru_mode ] || return 1
  _akx_w="$(asb_kc_number "$2")" || return 1
  _akx_l="$(asb_kc_number "$3")" || return 1
  [ $((_akx_l & ~_akx_w)) -eq 0 ] && [ $((_akx_l & 1)) -eq $((_akx_w & 1)) ]
}

asb_kc_prev_v() {
  if [ "$1" = kernel_sched_stats ] && [ -z "${ASB_KERNEL_STATE_DIR+x}" ]; then
    _akpv="${ASB_SCHED_STATS_PREV:-/data/adb/asb/kernel_sched_stats.prev}"
  else
    _akpv="$ASB_KC_STATE/$1.prev"
  fi
}
asb_kc_prev() { asb_kc_prev_v "$1"; printf '%s\n' "$_akpv"; }

[ -r "$ASB_KC_MODDIR/runtime/asb_kernel_id.sh" ] && . "$ASB_KC_MODDIR/runtime/asb_kernel_id.sh"
command -v asb_kernel_id >/dev/null 2>&1 || {
  asb_kernel_id() { printf '%s\n' "$(uname -r 2>/dev/null)|$(uname -v 2>/dev/null)"; }
  asb_kernel_is() { AK_OLD=0; [ "$1" = "$(asb_kernel_id)" ]; }
}
asb_kc_kid() {
  [ -n "${_akk_id:-}" ] || _akk_id="${ASB_KC_KERNEL_ID:-$(asb_kernel_id)}"
  printf '%s\n' "$_akk_id"
}

asb_kc_kid_is() {   # $1 a saved id: this kernel's? AK_OLD=1 when an older ASB wrote it
  AK_OLD=0
  [ -n "$1" ] || return 1
  [ -n "${_akk_id:-}" ] || _akk_id="${ASB_KC_KERNEL_ID:-$(asb_kernel_id)}"
  [ "$1" = "$_akk_id" ] && return 0
  [ -z "${ASB_KC_KERNEL_ID:-}" ] && asb_kernel_is "$1"
}
asb_kc_kid_ok() { AK_OLD=0; asb_kc_prev_read "$1" && asb_kc_kid_is "$_akpv_id"; }   # and _ak_s = its value
asb_kc_write_prev() {   # $1 file, $2 value: the value and this kernel's id, replaced in one step
  _akc_tmp="$1.tmp.$$"
  (umask 077; printf '%s\n%s\n' "$2" "$(asb_kc_kid)" > "$_akc_tmp" 2>/dev/null) || { rm -f "$_akc_tmp" 2>/dev/null; return 1; }
  mv -f "$_akc_tmp" "$1" 2>/dev/null || { rm -f "$_akc_tmp" 2>/dev/null; return 1; }
}


asb_kc_lpm_inverted() {
  asb_kc_node_v kernel_lpm_prediction
  case "$_akn_p" in
    */prediction_disabled) return 0 ;;
  esac
  return 1
}

asb_kc_flip() {
  case "$1" in
    0) printf '1\n' ;;
    1) printf '0\n' ;;
    *) printf '%s\n' "$1" ;;
  esac
}

asb_kc_emit() {
  _akp_l="${4:-unknown}" _akp_b="${5:-none}"
  if [ "$1" = kernel_lpm_prediction ] && asb_kc_lpm_inverted; then
    _akp_l="$(asb_kc_flip "$_akp_l")"
    _akp_b="$(asb_kc_flip "$_akp_b")"
  fi
  printf '%s\n' "$1|$2|$3|$_akp_l|$_akp_b"
}

asb_kc_verify_emit() { asb_kc_emit "$@"; }

asb_kc_rt_ready() {
  if [ -n "${ASB_KC_RT_READY:-}" ]; then
    [ "$ASB_KC_RT_READY" = 1 ]
    return $?
  fi
  command -v getprop >/dev/null 2>&1 || return 0
  [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] || return 1
  for _akq_s in kernel-post-boot vendor.post_boot qcom-post-boot post_boot; do
    [ "$(getprop "init.svc.$_akq_s" 2>/dev/null)" = running ] && return 1
  done
  _akq_up="$(cut -d. -f1 /proc/uptime 2>/dev/null)"
  case "$_akq_up" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_akq_up" -ge 60 ]
}

asb_kc_hrtimer_covered() {
  _ahc_mode="$1" _ahc_base="$2"
  _ahc_node="${ASB_TIMER_MIGRATION_NODE:-/proc/sys/kernel/timer_migration}"
  if [ -e "$_ahc_node" ]; then
    asb_kc_slurp "$_ahc_node"; _ahc_live="$_ak_s"
    asb_kc_emit kernel_hrtimer_migration covered_by_timer_migration "$_ahc_mode" "$_ahc_live" "$_ahc_base"
  else
    asb_kc_emit kernel_hrtimer_migration not_exposed "$_ahc_mode" "" "$_ahc_base"
    return 1
  fi
  return 0
}

asb_kc_capture() {
  _akc_key="$1" _akc_node="$2" _akc_prev="$3"
  if [ -f "$_akc_prev" ] && ! asb_kc_prev_read "$_akc_prev"; then
    _mtime="$(stat -c %Y "$_akc_prev")" && _uptime="$(cut -d. -f1 /proc/uptime)" || return 1
    [ "$_mtime" -lt "$(($(date +%s) - _uptime))" ] || return 1
  fi
  if [ -f "$_akc_prev" ] && ! asb_kc_kid_ok "$_akc_prev"; then
    rm -f "$_akc_prev" "$_akc_prev.kid" 2>/dev/null || return 1
  fi
  if [ -f "$_akc_prev" ]; then
    _akc_saved="$_ak_s"
    asb_kc_valid_value "$_akc_key" "$_akc_saved" || return 1
    [ "${AK_OLD:-0}" = 0 ] || asb_kc_write_prev "$_akc_prev" "$_akc_saved"
    return 0
  fi
  asb_kc_slurp "$_akc_node"; _akc_orig="$_ak_s"
  asb_kc_valid_value "$_akc_key" "$_akc_orig" || return 1
  mkdir -p "${_akc_prev%/*}" 2>/dev/null || return 1
  asb_kc_write_prev "$_akc_prev" "$_akc_orig"
}

asb_kc_restore() {
  if [ -n "${ASB_KC_VERIFY:-}" ]; then
    asb_kc_verify_emit "$1" stock "$(asb_kc_mode "$1" 2>/dev/null)" "" none
    return 0
  fi
  _akr_key="$1" _akr_mode="${2:-stock}"
  asb_kc_node_v "$_akr_key" || return 1; _akr_node="$_akn_p"
  if [ "$_akr_key" = kernel_hrtimer_migration ] && [ ! -e "$_akr_node" ]; then
    asb_kc_hrtimer_covered "$_akr_mode" none
    return $?
  fi
  asb_kc_prev_v "$_akr_key"; _akr_prev="$_akpv"
  [ -f "$_akr_prev" ] || { asb_kc_emit "$_akr_key" stock_unowned "$_akr_mode" "" none; return 0; }
  if ! asb_kc_kid_ok "$_akr_prev"; then
    rm -f "$_akr_prev" "$_akr_prev.kid" 2>/dev/null
    asb_kc_emit "$_akr_key" stock_unowned "$_akr_mode" "" none
    return 0
  fi
  _akr_orig="$_ak_s"
  asb_kc_valid_value "$_akr_key" "$_akr_orig" || { asb_kc_emit "$_akr_key" baseline_invalid "$_akr_mode" "" invalid; return 1; }
  [ -e "$_akr_node" ] || { asb_kc_emit "$_akr_key" not_exposed "$_akr_mode" "" "$_akr_orig"; return 1; }
  [ -w "$_akr_node" ] || { asb_kc_emit "$_akr_key" not_writable "$_akr_mode" "" "$_akr_orig"; return 1; }
  printf '%s\n' "$_akr_orig" > "$_akr_node" 2>/dev/null || { asb_kc_emit "$_akr_key" write_failed "$_akr_mode" "" "$_akr_orig"; return 1; }
  asb_kc_slurp "$_akr_node"; _akr_live="$_ak_s"
  if asb_kc_same "$_akr_orig" "$_akr_live"; then
    rm -f "$_akr_prev" "$_akr_prev.kid" 2>/dev/null || { asb_kc_emit "$_akr_key" state_cleanup_failed "$_akr_mode" "$_akr_live" "$_akr_orig"; return 1; }
    asb_kc_emit "$_akr_key" restored "$_akr_mode" "$_akr_live" none
    return 0
  fi
  asb_kc_emit "$_akr_key" readback_mismatch "$_akr_mode" "$_akr_live" "$_akr_orig"
  return 1
}

asb_kc_json_num() {
  sed -n 's/.*"'"$2"'":\(-\{0,1\}[0-9][0-9]*\).*/\1/p' "$1" 2>/dev/null | head -n 1
}

asb_kc_json_text() {
  sed -n 's/.*"'"$2"'":"\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -n 1
}

asb_kc_conf_num() {
  _akn_cfg="$(grep -E "^[[:space:]]*$1=" "$ASB_KC_CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \t\r\n')"
  case "$_akn_cfg" in ''|*[!0-9]*) printf '%s\n' "$2" ;; *) printf '%s\n' "$_akn_cfg" ;; esac
}

asb_kc_bore_auto_hold() {
  [ ! -e "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ] || return 0
  [ ! -e "${ASB_RECOVERY_DISABLED_FILE:-/data/adb/asb/recovery_disabled}" ] || return 0
  command -v settings >/dev/null 2>&1 || return 0
  [ "$(settings get global low_power 2>/dev/null | tr -d ' \t\r\n')" = 0 ] || return 0
  _akb_cap="$(cat "${ASB_KC_BATTERY_CAPACITY:-/sys/class/power_supply/battery/capacity}" 2>/dev/null | tr -d ' \t\r\n')"
  _akb_low="$(asb_kc_conf_num auto_battery_low_pct 20)"
  case "$_akb_cap" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_akb_cap" -le 100 ] && [ "$_akb_cap" -gt "$_akb_low" ] || return 0
  _akb_status="${ASB_KC_NATIVE_STATUS:-/dev/.asb/status}"
  [ -r "$_akb_status" ] || return 0
  [ "$(asb_kc_json_num "$_akb_status" temp_valid)" = 1 ] || return 0
  _akb_age="$(asb_kc_json_num "$_akb_status" temp_age_s)"
  case "$_akb_age" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_akb_age" -le "${ASB_KC_BORE_STATUS_MAX_AGE_S:-120}" ] || return 0
  _akb_epoch="$(asb_kc_json_num "$_akb_status" temp_read_epoch)"
  case "$_akb_epoch" in ''|*[!0-9]*) return 0 ;; esac
  _akb_now="$(date +%s 2>/dev/null)"
  case "$_akb_now" in ''|*[!0-9]*) return 0 ;; esac
  _akb_epoch_age=$((_akb_now - _akb_epoch))
  [ "$_akb_epoch_age" -ge 0 ] && [ "$_akb_epoch_age" -le "${ASB_KC_BORE_STATUS_MAX_AGE_S:-120}" ] || return 0
  _akb_secondary="$(asb_kc_json_num "$_akb_status" secondary_read_epoch)"
  case "$_akb_secondary" in ''|*[!0-9]*) return 0 ;; esac
  _akb_age=$((_akb_now - _akb_secondary))
  [ "$_akb_age" -ge 0 ] && [ "$_akb_age" -le "${ASB_KC_BORE_STATUS_MAX_AGE_S:-120}" ] || return 0
  [ "$(asb_kc_json_num "$_akb_status" surface_independent)" = 1 ] || return 0
  _akb_state="$(asb_kc_json_text "$_akb_status" state | tr 'a-z' 'A-Z')"
  case "$_akb_state" in MODERATE|HEAVY) ;; *) return 0 ;; esac
  [ "$(asb_kc_json_num "$_akb_status" thermal)" = 0 ] || return 0
  _akb_cpu="$(asb_kc_json_num "$_akb_status" temp)"
  _akb_skin="$(asb_kc_json_num "$_akb_status" skin_temp)"
  _akb_surface="$(asb_kc_json_num "$_akb_status" surface_hotspot)"
  _akb_board="$(asb_kc_json_num "$_akb_status" board_temp)"
  _akb_enter="$(asb_kc_conf_num sustained_temp_enter 55)"
  _akb_limit="$(asb_kc_conf_num thermal_skin_c 47)"
  case "$_akb_cpu" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_akb_cpu" -lt "$_akb_enter" ] || return 0
  for _akb_value in "$_akb_skin" "$_akb_surface" "$_akb_board"; do
    case "$_akb_value" in ''|*[!0-9]*) return 0 ;; esac
    [ "$_akb_value" -gt 0 ] || return 0
  done
  [ "$_akb_skin" -lt "$_akb_limit" ] || return 0
  _akb_hot=$((_akb_limit + 3))
  [ "$_akb_surface" -lt "$_akb_hot" ] || return 0
  [ "$_akb_board" -lt "$_akb_hot" ] || return 0
  return 1
}

asb_kc_fair_kernel() {
  if [ -z "${_akf_is:-}" ]; then
    _akf_is=0; _akf_cost=""
    _akf_caps="${ASB_KRILIKD_CAPS:-/sys/kernel/krilikd/caps}"
    if [ -r "$_akf_caps" ]; then
      while IFS='=' read -r _akf_k _akf_v; do
        [ "$_akf_k" = tokens ] || continue
        case " $_akf_v " in *[\ ,]FAIR[\ ,]*) _akf_is=1 ;; esac
      done < "$_akf_caps" 2>/dev/null
    fi
    if [ "$_akf_is" = 0 ]; then
      asb_kc_prev_v kernel_fair
      if [ -f "$_akpv" ] && asb_kc_kid_ok "$_akpv"; then _akf_cost="$_ak_s"
      else asb_kc_node_v kernel_fair; [ -e "$_akn_p" ] && { asb_kc_slurp "$_akn_p"; _akf_cost="$_ak_s"; }; fi
      [ "$_akf_cost" = 0 ] && _akf_is=1
    fi
  fi
  [ "$_akf_is" = 1 ]
}
asb_kc_fair_screen_on() {
  _aksv=0
  [ -r "${ASB_LAB_FAIR_FILE:-/dev/.asb/lab_fair}" ] || return 0
  _asb_kc_cat "${ASB_LAB_FAIR_FILE:-/dev/.asb/lab_fair}"
  [ "$_ak_s" = 500000 ] && _aksv=500000
  return 0
}

asb_kc_smart_value_v() {   # $1 key, $2 scenario -> _aksv
  _aksv=""
  case "$2" in idle|light|heavy|conserve) ;; *) return 1 ;; esac
  case "$1:$2" in
    kernel_timer_migration:heavy|kernel_hrtimer_migration:heavy) _aksv=0 ;;
    kernel_timer_migration:*|kernel_hrtimer_migration:*) _aksv=1 ;;
    kernel_sched_nr_migrate:heavy) _aksv=8 ;;
    kernel_sched_nr_migrate:light) _aksv=4 ;;
    kernel_sched_nr_migrate:idle|kernel_sched_nr_migrate:conserve) _aksv=2 ;;
    kernel_lpm_prediction:heavy) _aksv=0 ;;
    kernel_lpm_prediction:idle|kernel_lpm_prediction:light|kernel_lpm_prediction:conserve) _aksv=1 ;;
    kernel_rt_boost:heavy) _aksv=256 ;;
    kernel_rt_boost:light) _aksv=128 ;;
    kernel_rt_boost:idle|kernel_rt_boost:conserve) _aksv=0 ;;
    kernel_bore:light|kernel_bore:heavy) _aksv=1 ;;
    kernel_bore:idle|kernel_bore:conserve) _aksv=0 ;;
    kernel_fair:heavy) _aksv=0 ;;
    kernel_fair:light|kernel_fair:idle)
      if asb_kc_fair_kernel; then asb_kc_fair_screen_on
      elif [ "$2" = light ]; then _aksv=0; else _aksv=500000; fi ;;
    kernel_fair:conserve)
      if [ "${_aksm_screen:-0}" = 1 ] && asb_kc_fair_kernel; then asb_kc_fair_screen_on; else _aksv=1000000; fi ;;
    kernel_sched_stats:idle|kernel_sched_stats:light|kernel_sched_stats:heavy|kernel_sched_stats:conserve) _aksv=0 ;;
    *) return 1 ;;
  esac
}
asb_kc_smart_value() { asb_kc_smart_value_v "$@" || return 1; printf '%s\n' "$_aksv"; }
asb_kc_smart_plan() { printf '%s\n' "$ASB_KC_STATE/smart.plan"; }
asb_kc_t5_ttl() {
  [ -s "${ASB_SMC_FILE:-/dev/.asb/smart_mem_choice}" ] || return 0
  _akt_v="$(sed -n 's/^min_ttl_ms=//p' "${ASB_SMC_FILE:-/dev/.asb/smart_mem_choice}" 2>/dev/null | head -n 1 | tr -dc '0-9')"
  case "$_akt_v" in 1000|2000) printf '%s\n' "$_akt_v" ;; esac
}
ASB_KC_DBG_NOTE="${ASB_KC_DBG_NOTE:-/dev/.asb/kc_debugfs_note}"
asb_kc_dbg_sig() {
  asb_kc_mode_v kernel_sched_nr_migrate; _aksg_n="$_akm_v"
  asb_kc_mode_v kernel_fair; _aksg_f="$_akm_v"
  _asb_kc_cat "${ASB_LAB_FAIR_FILE:-/dev/.asb/lab_fair}"
  _aksg="$_aksm_scenario:$_aksm_screen:$_aksg_n:$_aksg_f:$_ak_s"
  _aksg_up=""; [ -r "${ASB_UPTIME:-/proc/uptime}" ] && read -r _aksg_up _ak_s < "${ASB_UPTIME:-/proc/uptime}" 2>/dev/null
  _aksg_up="${_aksg_up%%.*}"
  case "$_aksg_up" in ''|*[!0-9]*) return 1 ;; esac
}
asb_kc_dbg_settled() {
  [ -s "$ASB_KC_DBG_NOTE" ] || return 1
  asb_kc_dbg_absent kernel_sched_nr_migrate && asb_kc_dbg_absent kernel_fair || return 1
  asb_kc_dbg_sig || return 1
  _aksn_up=""; _aksn=""; read -r _aksn_up _aksn < "$ASB_KC_DBG_NOTE" 2>/dev/null
  case "$_aksn_up" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_aksn" = "$_aksg" ] && [ "$_aksg_up" -ge "$_aksn_up" ] && [ $((_aksg_up - _aksn_up)) -lt 600 ]
}
asb_kc_dbg_note() { asb_kc_dbg_sig && printf '%s\n' "$_aksg_up $_aksg" 2>/dev/null > "$ASB_KC_DBG_NOTE"; return 0; }
asb_kc_dbg_forget() { [ ! -e "$ASB_KC_DBG_NOTE" ] || rm -f "$ASB_KC_DBG_NOTE" 2>/dev/null; return 0; }
asb_kc_fair_publish() {
  asb_kc_mode_v kernel_fair
  _akfp=0; asb_kc_node_v kernel_fair
  [ "$_akm_v" = auto ] && [ -w "$_akn_p" ] && asb_kc_fair_kernel && _akfp=1
  _asb_kc_cat "${ASB_FAIR_STATE_FILE:-/dev/.asb/kernel_fair_state}"
  [ "$_ak_s" = "$_akfp" ] || printf '%s\n' "$_akfp" 2>/dev/null > "${ASB_FAIR_STATE_FILE:-/dev/.asb/kernel_fair_state}"
  return 0
}
asb_kc_lab_fair() {
  [ ! -e "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ] && [ ! -e "${ASB_RECOVERY_DISABLED_FILE:-/data/adb/asb/recovery_disabled}" ] || return 0
  asb_kc_mode_v kernel_fair; [ "$_akm_v" = auto ] || return 0
  asb_kc_slurp "$ASB_KC_STATE/smart.plan"
  case "$_ak_s" in idle|light|heavy|conserve) ;; *) return 0 ;; esac
  _aksm_screen=1
  asb_kc_run apply kernel_fair "$_ak_s" smart
}
asb_kc_smart() {
  _aksm_hint="$1" _aksm_therm="$2" _aksm_screen="$3"
  case "$_aksm_hint" in 0|1|2|3|4) ;; *) printf 'smart_kernel|state=invalid\n'; return 2 ;; esac
  case "$_aksm_therm" in 0|1|2) ;; *) printf 'smart_kernel|state=invalid\n'; return 2 ;; esac
  case "$_aksm_screen" in 0|1) ;; *) printf 'smart_kernel|state=invalid\n'; return 2 ;; esac
  if [ -e "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ] || [ -e "${ASB_RECOVERY_DISABLED_FILE:-/data/adb/asb/recovery_disabled}" ]; then
    printf 'smart_kernel|state=safe_mode\n'
    return 0
  fi
  if [ "$_aksm_screen" = 0 ] || [ "$_aksm_therm" = 2 ]; then
    _aksm_scenario=conserve
  else
    case "$_aksm_hint" in
      3|4) [ "$_aksm_therm" = 1 ] && _aksm_scenario=light || _aksm_scenario=heavy ;;
      1|2) _aksm_scenario=light ;;
      *) _aksm_scenario=idle ;;
    esac
  fi
  _aksm_plan="$ASB_KC_STATE/smart.plan"
  asb_kc_slurp "$_aksm_plan"
  if [ "$_ak_s" != "$_aksm_scenario" ]; then
    mkdir -p "$ASB_KC_STATE" 2>/dev/null || { printf 'smart_kernel|state=state_failed\n'; return 1; }
    _aksm_tmp="$_aksm_plan.tmp.$$"
    (umask 077; printf '%s\n' "$_aksm_scenario" > "$_aksm_tmp" 2>/dev/null) && mv -f "$_aksm_tmp" "$_aksm_plan" 2>/dev/null || { rm -f "$_aksm_tmp" 2>/dev/null; printf 'smart_kernel|state=state_failed\n'; return 1; }
  fi
  _aksm_rc=0
  asb_kc_conf_load
  asb_kc_dbg_settled && _aksm_skip=1 || _aksm_skip=0
  _aksm_dbg_rc=0
  ASB_KC_DBG_HOLD=1
  for _aksm_key in kernel_timer_migration kernel_sched_nr_migrate kernel_sched_stats kernel_hrtimer_migration kernel_lpm_prediction kernel_rt_boost kernel_bore kernel_fair; do
    asb_kc_mode_v "$_aksm_key"
    [ "$_akm_v" = auto ] || continue
    case "$_aksm_skip:$_aksm_key" in 1:kernel_sched_nr_migrate|1:kernel_fair) continue ;; esac
    asb_kc_run apply "$_aksm_key" "$_aksm_scenario" smart && continue
    _aksm_rc=1
    case "$_aksm_key" in kernel_sched_nr_migrate|kernel_fair) _aksm_dbg_rc=1 ;; esac
  done
  [ -z "$ASB_KC_DBG_MP" ] || [ "$_aksm_dbg_rc" != 0 ] || asb_kc_dbg_note
  [ "$_aksm_skip" = 1 ] || asb_kc_fair_publish
  ASB_KC_DBG_HOLD=""; asb_kc_dbg_down
  asb_kc_mode_v kernel_mglru_min_ttl; asb_kc_prev_v kernel_mglru_min_ttl
  if [ "$_akm_v" = stock ] && { [ -n "$(asb_kc_t5_ttl)" ] || [ -f "$_akpv" ]; }; then
    asb_kc_run apply kernel_mglru_min_ttl "" smart || _aksm_rc=1
  fi
  [ "$_aksm_rc" = 0 ] && _aksm_state=applied || _aksm_state=degraded
  printf 'smart_kernel|scenario=%s|state=%s\n' "$_aksm_scenario" "$_aksm_state"
  return "$_aksm_rc"
}

asb_kc_apply() {
  _aka_key="$1" _aka_smart="${2:-}" _aka_profile="${3:-${ASB_PROFILE:-}}"
  asb_kc_node_v "$_aka_key" || return 1; _aka_node="$_akn_p"
  asb_kc_mode_v "$_aka_key" || return 1; _aka_mode="$_akm_v"
  if [ "$_aka_key" = kernel_mglru_min_ttl ]; then
    case "$_aka_mode" in
      stock|1000|2000) ;;
      *) asb_kc_emit "$_aka_key" invalid_value "$_aka_mode" "" none; return 1 ;;
    esac
  fi
  if [ "$_aka_key" = kernel_hrtimer_migration ] && [ ! -e "$_aka_node" ]; then
    asb_kc_hrtimer_covered "$_aka_mode" none
    return $?
  fi
  if [ -z "$_aka_profile" ]; then
    asb_kc_slurp "$ASB_KC_MODDIR/current_profile"; _aka_profile="$_ak_s"
  fi
  _aka_t5=""
  [ "$_aka_key:$_aka_mode:$_aka_profile" = kernel_mglru_min_ttl:stock:smart ] && _aka_t5="$(asb_kc_t5_ttl)"
  [ "$_aka_mode" != stock ] || [ -n "$_aka_t5" ] || { asb_kc_restore "$_aka_key"; return $?; }
  _aka_dynamic="$_aka_t5"
  if [ "$_aka_mode" = auto ] && [ "$_aka_profile" = smart ]; then
    case "$_aka_key" in
      kernel_timer_migration|kernel_sched_nr_migrate|kernel_sched_stats|kernel_hrtimer_migration|kernel_lpm_prediction|kernel_rt_boost|kernel_bore|kernel_fair)
        _aka_scenario="$_aka_smart"
        case "$_aka_scenario" in idle|light|heavy|conserve) ;; *) asb_kc_slurp "$ASB_KC_STATE/smart.plan"; _aka_scenario="$_ak_s" ;; esac
        asb_kc_smart_value_v "$_aka_key" "$_aka_scenario" && _aka_dynamic="$_aksv" ;;
    esac
  fi
  if [ -n "${ASB_KC_VERIFY:-}" ] && { [ -n "$_aka_dynamic" ] || [ "$_aka_key:$_aka_mode:$_aka_profile" = kernel_bore:auto:performance ]; }; then
    asb_kc_verify_emit "$_aka_key" dynamic "$_aka_mode" "" none
    return 0
  fi
  if [ -n "$_aka_dynamic" ]; then
    :
  else
  case "$_aka_key:$_aka_mode:$_aka_profile" in
    kernel_bore:auto:*)
      if [ "$_aka_profile" != performance ] || asb_kc_bore_auto_hold; then
        asb_kc_restore "$_aka_key" auto
        return $?
      fi
      ;;
    *:auto:stock) asb_kc_restore "$_aka_key" auto; return $? ;;
    kernel_lpm_prediction:auto:battery|kernel_timer_migration:auto:performance|kernel_hrtimer_migration:auto:performance) ;;
    kernel_rt_boost:auto:battery|kernel_rt_boost:auto:performance|kernel_sched_nr_migrate:auto:*|kernel_fair:auto:*) ;;
    *:auto:*) asb_kc_restore "$_aka_key" auto; return $? ;;
  esac
  fi
  asb_kc_prev_v "$_aka_key"; _aka_prev="$_akpv"
  _aka_saved=none
  [ -f "$_aka_prev" ] && asb_kc_kid_ok "$_aka_prev" && _aka_saved="$_ak_s"
  if [ -n "${ASB_KC_VERIFY:-}" ] && { [ "$_aka_key" = kernel_sched_nr_migrate ] || [ "$_aka_key" = kernel_fair ]; } && [ ! -e "$_aka_node" ]; then
    asb_kc_verify_emit "$_aka_key" unverified "$_aka_mode" "" none
    return 0
  fi
  [ -e "$_aka_node" ] || { asb_kc_emit "$_aka_key" not_exposed "$_aka_mode" "" "$_aka_saved"; return 1; }
  [ -r "$_aka_node" ] || { asb_kc_emit "$_aka_key" not_readable "$_aka_mode" "" "$_aka_saved"; return 1; }
  [ -w "$_aka_node" ] || { asb_kc_emit "$_aka_key" not_writable "$_aka_mode" "" "$_aka_saved"; return 1; }
  if [ -n "$_aka_dynamic" ]; then
    _aka_want="$_aka_dynamic"
  else
  case "$_aka_key:$_aka_mode" in
    mglru_mode:off) _aka_want=0 ;;
    mglru_mode:on) _aka_want=7 ;;
    mglru_mode:smart)
      case "$_aka_smart" in 5|7) _aka_want="$_aka_smart" ;; *) _aka_want=7 ;; esac
      ;;
    kernel_mglru_min_ttl:1000|kernel_mglru_min_ttl:2000) _aka_want="$_aka_mode" ;;
    kernel_timer_migration:off|kernel_timer_migration:auto|kernel_hrtimer_migration:off|kernel_hrtimer_migration:auto|kernel_lpm_prediction:off) _aka_want=0 ;;
    kernel_timer_migration:on|kernel_hrtimer_migration:on|kernel_lpm_prediction:on|kernel_lpm_prediction:auto) _aka_want=1 ;;
    kernel_usb_autosuspend:off) _aka_want=-1 ;;
    kernel_usb_autosuspend:on) _aka_want=2 ;;
    kernel_sched_stats:off|kernel_sched_child_runs_first:off) _aka_want=0 ;;
    kernel_sched_autogroup:off|kernel_sched_child_runs_first:off) _aka_want=0 ;;
    kernel_sched_autogroup:on|kernel_sched_child_runs_first:on) _aka_want=1 ;;
    kernel_sched_nr_migrate:1|kernel_sched_nr_migrate:2|kernel_sched_nr_migrate:4|kernel_sched_nr_migrate:8|kernel_sched_nr_migrate:16)
      _aka_want="$_aka_mode" ;;
    kernel_sched_nr_migrate:auto)
      case "$_aka_profile" in battery) _aka_want=2 ;; performance) _aka_want=8 ;; *) _aka_want=4 ;; esac
      ;;
    kernel_rt_boost:auto)
      case "$_aka_profile" in battery) _aka_want=0 ;; *) _aka_want=256 ;; esac
      ;;
    kernel_rt_boost:0|kernel_rt_boost:128|kernel_rt_boost:256|kernel_rt_boost:512) _aka_want="$_aka_mode" ;;
    kernel_bore:off) _aka_want=0 ;;
    kernel_bore:auto|kernel_bore:on) _aka_want=1 ;;
    kernel_fair:off) _aka_want=500000 ;;
    kernel_fair:on) _aka_want=0 ;;
    kernel_fair:auto)
      case "$_aka_profile" in
        battery) _aka_want=1000000 ;;
        performance) _aka_want=0 ;;
        *) if asb_kc_fair_kernel; then _aka_want=0; else _aka_want=500000; fi ;;   # Balanced: the kernel's own
      esac
      ;;
    *) asb_kc_emit "$_aka_key" invalid_request "$_aka_mode" "" "$_aka_saved"; return 1 ;;
  esac
  fi
  if [ "$_aka_key" = kernel_lpm_prediction ] && asb_kc_lpm_inverted; then
    _aka_want="$(asb_kc_flip "$_aka_want")"
  fi
  if [ -n "${ASB_KC_VERIFY:-}" ]; then
    asb_kc_slurp "$_aka_node"; _aka_live="$_ak_s"
    if asb_kc_accepts "$_aka_key" "$_aka_want" "$_aka_live"; then
      asb_kc_verify_emit "$_aka_key" holds "$_aka_mode" "$_aka_live" "$_aka_want"
    else
      asb_kc_verify_emit "$_aka_key" drift "$_aka_mode" "$_aka_live" "$_aka_want"
    fi
    return 0
  fi
  if [ "$_aka_key" = kernel_rt_boost ] && [ "$_aka_saved" = none ] && ! asb_kc_rt_ready; then
    asb_kc_emit "$_aka_key" deferred "$_aka_mode" "$(asb_kc_clean "$(cat "$_aka_node" 2>/dev/null)")" none
    return 0
  fi
  asb_kc_capture "$_aka_key" "$_aka_node" "$_aka_prev" || { asb_kc_emit "$_aka_key" baseline_failed "$_aka_mode" "" "$_aka_saved"; return 1; }
  asb_kc_prev_read "$_aka_prev"; _aka_saved="$_ak_s"
  asb_kc_slurp "$_aka_node"; _aka_before="$_ak_s"
  if ! asb_kc_same "$_aka_want" "$_aka_before"; then
    printf '%s\n' "$_aka_want" > "$_aka_node" 2>/dev/null || { asb_kc_emit "$_aka_key" write_failed "$_aka_mode" "$_aka_before" "$_aka_saved"; return 1; }
  fi
  asb_kc_slurp "$_aka_node"; _aka_live="$_ak_s"
  if asb_kc_accepts "$_aka_key" "$_aka_want" "$_aka_live"; then
    asb_kc_emit "$_aka_key" applied "$_aka_mode" "$_aka_live" "$_aka_saved"
    return 0
  fi
  asb_kc_emit "$_aka_key" readback_mismatch "$_aka_mode" "$_aka_live" "$_aka_saved"
  return 1
}

asb_kc_status() {
  _akst_key="$1"
  asb_kc_node_v "$_akst_key" || return 1; _akst_node="$_akn_p"
  asb_kc_mode_v "$_akst_key" || return 1; _akst_mode="$_akm_v"
  if [ "$_akst_key" = kernel_mglru_min_ttl ]; then
    case "$_akst_mode" in
      stock|1000|2000) ;;
      *) asb_kc_emit "$_akst_key" invalid_value "$_akst_mode" "" none; return 1 ;;
    esac
  fi
  asb_kc_prev_v "$_akst_key"; _akst_prev="$_akpv"
  _akst_base=none
  [ -f "$_akst_prev" ] && asb_kc_kid_ok "$_akst_prev" && _akst_base="$_ak_s"
  if [ ! -e "$_akst_node" ]; then
    if [ "$_akst_key" = kernel_hrtimer_migration ]; then
      asb_kc_hrtimer_covered "$_akst_mode" "$_akst_base"
    else
      asb_kc_emit "$_akst_key" not_exposed "$_akst_mode" "" "$_akst_base"
    fi
    return 0
  fi
  asb_kc_slurp "$_akst_node"; _akst_live="$_ak_s"
  if [ -r "$_akst_node" ] && [ -w "$_akst_node" ]; then
    asb_kc_emit "$_akst_key" writable "$_akst_mode" "$_akst_live" "$_akst_base"
  elif [ -r "$_akst_node" ]; then
    asb_kc_emit "$_akst_key" not_writable "$_akst_mode" "$_akst_live" "$_akst_base"
  else
    asb_kc_emit "$_akst_key" not_readable "$_akst_mode" "" "$_akst_base"
  fi
}

asb_kc_each() {
  _ake_action="$1" _ake_rc=0
  asb_kc_conf_load; ASB_KC_DBG_HOLD=1
  for _ake_key in mglru_mode kernel_mglru_min_ttl kernel_timer_migration kernel_sched_nr_migrate kernel_sched_stats kernel_sched_autogroup kernel_sched_child_runs_first kernel_hrtimer_migration kernel_lpm_prediction kernel_usb_autosuspend kernel_rt_boost kernel_bore kernel_fair; do
    asb_kc_run "$_ake_action" "$_ake_key" || _ake_rc=1
  done
  ASB_KC_DBG_HOLD=""; asb_kc_dbg_down
  return "$_ake_rc"
}

asb_kc_verify() {
  ASB_KC_VERIFY=1
  asb_kc_apply "$@"
  _akv_rc=$?
  ASB_KC_VERIFY=""
  return "$_akv_rc"
}

asb_kc_follow() {
  _akf_profile="$1" _akf_rc=0
  case "$_akf_profile" in ''|stock) return 0 ;; esac
  _akf_keys="kernel_timer_migration kernel_sched_nr_migrate kernel_hrtimer_migration kernel_lpm_prediction kernel_rt_boost kernel_mglru_min_ttl kernel_sched_stats kernel_sched_autogroup kernel_sched_child_runs_first kernel_usb_autosuspend kernel_bore kernel_fair"
  rm -f "$(asb_kc_smart_plan)" 2>/dev/null
  case "$(asb_kc_mode mglru_mode):$_akf_profile" in
    smart:smart) ;;
    *) _akf_keys="mglru_mode $_akf_keys" ;;
  esac
  asb_kc_conf_load; ASB_KC_DBG_HOLD=1
  for _akf_key in $_akf_keys; do
    asb_kc_run apply "$_akf_key" "" "$_akf_profile" || _akf_rc=1
  done
  ASB_KC_DBG_HOLD=""; asb_kc_dbg_down
  return "$_akf_rc"
}

case "${0##*/}" in
  asb_kernel_controls.sh)
    _akc_cmd="${1:-status}" _akc_one="${2:-}"
    _akc_io="$ASB_KC_MODDIR/runtime/asb_io_scheduler.sh"
    case "$_akc_cmd" in apply|restore|follow|lab-fair) asb_kc_dbg_forget ;; esac
    case "$_akc_cmd" in
      lab-fair) asb_kc_lab_fair ;;
      apply)
        if [ "$_akc_one" = io_scheduler ]; then
          [ -f "$_akc_io" ] && MODDIR="$ASB_KC_MODDIR" ASB_CONF="$ASB_KC_CONF" sh "$_akc_io" apply
        elif [ -z "$_akc_one" ]; then
          asb_kc_each apply
          [ ! -f "$_akc_io" ] || MODDIR="$ASB_KC_MODDIR" ASB_CONF="$ASB_KC_CONF" sh "$_akc_io" apply
        else asb_kc_run apply "$_akc_one" "${3:-}" "${4:-}"; fi ;;
      restore)
        if [ "$_akc_one" = io_scheduler ]; then
          [ -f "$_akc_io" ] && MODDIR="$ASB_KC_MODDIR" ASB_CONF="$ASB_KC_CONF" sh "$_akc_io" restore
        elif [ -z "$_akc_one" ]; then
          rm -f "$(asb_kc_smart_plan)" 2>/dev/null
          asb_kc_each restore
          [ ! -f "$_akc_io" ] || MODDIR="$ASB_KC_MODDIR" ASB_CONF="$ASB_KC_CONF" sh "$_akc_io" restore
        else asb_kc_run restore "$_akc_one"; fi ;;
      status)
        if [ "$_akc_one" = io_scheduler ]; then
          [ -f "$_akc_io" ] && MODDIR="$ASB_KC_MODDIR" ASB_CONF="$ASB_KC_CONF" sh "$_akc_io" status
        elif [ -z "$_akc_one" ]; then
          asb_kc_each status
          [ ! -f "$_akc_io" ] || MODDIR="$ASB_KC_MODDIR" ASB_CONF="$ASB_KC_CONF" sh "$_akc_io" status
        else asb_kc_run status "$_akc_one"; fi ;;
      verify)
        if [ -z "$_akc_one" ]; then asb_kc_each verify
        else asb_kc_run verify "$_akc_one"; fi ;;
      probe)
        case "$(asb_kc_run status "${_akc_one:-kernel_fair}" 2>/dev/null | tail -n 1)" in
          *'|writable|'*) printf 'ok|writable\n' ;;
          *'|not_writable|'*|*'|not_readable|'*) printf 'rejected|read_only\n'; exit 1 ;;
          *'|not_exposed|'*) printf 'absent|not_exposed\n'; exit 1 ;;
          *) printf 'absent|no_status\n'; exit 1 ;;
        esac ;;
      smart)
        [ "$#" -eq 4 ] || { printf 'usage: asb_kernel_controls.sh smart HINT THERM SCREEN\n' >&2; exit 2; }
        asb_kc_smart "$2" "$3" "$4" ;;
      follow)
        asb_kc_follow "$_akc_one" || exit $?
        if [ -f "$_akc_io" ]; then
          MODDIR="$ASB_KC_MODDIR" ASB_CONF="$ASB_KC_CONF" ASB_PROFILE="$_akc_one" sh "$_akc_io" apply
        fi ;;
      *) printf 'usage: asb_kernel_controls.sh apply|restore|status|verify|probe [registered_key] | follow <profile> | smart HINT THERM SCREEN\n' >&2; exit 2 ;;
    esac
    ;;
esac
