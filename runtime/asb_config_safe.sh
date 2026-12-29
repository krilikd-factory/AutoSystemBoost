#!/system/bin/sh
# asb_config_safe.sh — the only runtime writer for governor.conf.
#
# The writer serializes WebUI, boot and helper changes with a mkdir lock. Every
# update is staged, validated as a complete config and atomically renamed. Do
# not edit governor.conf with sed/echo from runtime code: use set, set-many or
# import so the daemon and shell never observe a split-brain policy.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
SHIPPED="$MODDIR/config/governor.conf.shipped"
STATE="${ASB_CONFIG_STATE:-/data/adb/asb}"
LOCK="$STATE/config.lock"
LOCK_WAIT_TICKS="${ASB_CONFIG_LOCK_WAIT_TICKS:-100}"       # 10 s at 100 ms
LOCK_STALE_S="${ASB_CONFIG_LOCK_STALE_S:-30}"              # never reclaim a fresh lock
_LOCK_HELD=0
_LOCK_LAST_OWNER=""
_LOCK_LAST_OWNER_STATE=""
_LOCK_LAST_AGE=""
_LOCK_RECOVERED=""

# P0-5: every outcome is recorded with a stable class, not just printed to stderr.
#
# The writer serializes every mutable governor.conf transaction with a mkdir lease. A previous
# version waited on config.lock but reported evidence from STATE/lock, a different path; a
# stale owner after a killed WebUI process therefore looked like an unexplained timeout. Keep
# owner, age, recovery and transaction reporting on the same canonical directory.
ASB_TXN="${ASB_CONFIG_TXN:-$STATE/config_last_txn}"
_config_epoch() { stat -c %Y "$CONF" 2>/dev/null || echo 0; }
_now_s() { date +%s 2>/dev/null || echo 0; }
ASB_TXN_PRE_EPOCH="$(_config_epoch)"

_lock_owner() { cat "$LOCK/pid" 2>/dev/null | tr -dc '0-9'; }
_lock_owner_state() {
  # A V63 or interrupted pre-lease writer can leave config.lock without a usable pid.
  # That metadata absence is never reclaimed while fresh (the post-mkdir window), but after
  # LOCK_STALE_S it is an orphan: no live process identity exists to protect.
  [ -e "$LOCK/pid" ] || { printf '%s' 'missing_metadata'; return; }
  _raw="$(cat "$LOCK/pid" 2>/dev/null | tr -d '\r\n')"
  case "$_raw" in ''|*[!0-9]*) printf '%s' 'invalid_metadata' ;; *) printf '%s' 'pid_present' ;; esac
}
_lock_age() {
  _now="$(_now_s)"; _then="$(stat -c %Y "$LOCK" 2>/dev/null || echo 0)"
  _age=$((_now - _then)); [ "$_age" -ge 0 ] 2>/dev/null || _age=0
  printf '%s' "$_age"
}
# Start time of process $1 (field 22 of its stat line, counted after the parenthesised name)
# into _pst; empty when there is no such process.
_proc_start() {
  _pst=""; _psl=""
  { read -r _psl < "/proc/$1/stat"; } 2>/dev/null || return 0
  set -- ${_psl##*) }
  _pst="${20:-}"
}
_lock_owner_alive() {
  _pid="$1"
  [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null || return 1
  # A pid is handed out again once its process is gone, and kill -0 also answers for a thread
  # id, so the number alone would keep a dead writer's lock for as long as a stranger lives.
  # A lock without the start time (an older writer) is judged by the number only.
  _lst=""
  [ -r "$LOCK/pid_start" ] && { read -r _lst < "$LOCK/pid_start"; } 2>/dev/null
  [ -n "$_lst" ] || return 0
  _proc_start "$_pid"
  [ -z "$_pst" ] || [ "$_pst" = "$_lst" ]
}
_lock_release() {
  [ "${_LOCK_HELD:-0}" = 1 ] || return 0
  rm -f "$LOCK/pid" "$LOCK/pid_start" "$LOCK/started" 2>/dev/null
  rmdir "$LOCK" 2>/dev/null || true
  _LOCK_HELD=0
}
_lock_reclaim_stale() {
  # Never steal a live process and never reclaim a fresh incomplete lease: there is a small
  # post-mkdir window before owner metadata is written. Rename is the atomic claim; only one
  # waiter can move a stale directory, then it removes its private renamed copy.
  [ -d "$LOCK" ] || return 1
  _owner="$(_lock_owner)"; _owner_state="$(_lock_owner_state)"; _age="$(_lock_age)"
  _LOCK_LAST_OWNER="$_owner"; _LOCK_LAST_OWNER_STATE="$_owner_state"; _LOCK_LAST_AGE="$_age"
  # pid_present is protected while alive. Missing/invalid metadata has no process identity
  # to protect, but is still protected for the same conservative fresh-lease interval.
  [ "$_owner_state" = 'pid_present' ] && _lock_owner_alive "$_owner" && return 1
  [ "$_age" -ge "$LOCK_STALE_S" ] 2>/dev/null || return 1
  _old="$STATE/config.lock.stale.$$"
  mv "$LOCK" "$_old" 2>/dev/null || return 1
  rm -rf "$_old" 2>/dev/null || true
  _LOCK_RECOVERED="stale_owner=${_owner:-missing},owner_state=${_owner_state},age=${_age}"
  return 0
}

_txn() {
  # _txn <result_class> <reason> [key]
  mkdir -p "$(dirname "$ASB_TXN")" 2>/dev/null
  {
    echo "timestamp=$(_now_s)"
    echo "result_class=$1"
    echo "reason=$2"
    [ -n "${3:-}" ] && echo "key=$3"
    echo "pre_epoch=$ASB_TXN_PRE_EPOCH"
    echo "post_epoch=$(_config_epoch)"
    # The writer is intentionally atomic-only; daemon reload is owned by its runtime path.
    echo "reload_accepted=not_requested"
    [ -n "${ASB_TXN_RECOVERY:-}" ] && echo "recovery=$ASB_TXN_RECOVERY"
    [ -n "${_LOCK_RECOVERED:-}" ] && echo "lock_recovered=$_LOCK_RECOVERED"
    if [ "$1" = "lock_live" ] || [ "$1" = "lock_stale" ]; then
      echo "lock_owner=${_LOCK_LAST_OWNER:-missing}"
      [ -n "${_LOCK_LAST_OWNER_STATE:-}" ] && echo "lock_owner_state=$_LOCK_LAST_OWNER_STATE"
      [ -n "${_LOCK_LAST_AGE:-}" ] && echo "lock_age=$_LOCK_LAST_AGE"
      [ -d "$LOCK" ] && echo "lock_path=config.lock"
    fi
  } > "$ASB_TXN.tmp" 2>/dev/null && mv -f "$ASB_TXN.tmp" "$ASB_TXN" 2>/dev/null
}

# Map a failure to its class. Callers pass a reason; the class is derived from what the
# reason is about, so a new _die site cannot silently become "unknown".
_die() {
  case "$*" in
    *lock*timeout*)        _cls=lock_live ;;
    *lock*)                _cls=lock_stale ;;
    *permission*|*cannot\ create*|*read-only*) _cls=permission ;;
    *duplicate*)           _cls=duplicate ;;
    *snapshot*)            _cls=snapshot ;;
    *reload*)              _cls=reload ;;
    *)                     _cls=validation ;;
  esac
  _txn "$_cls" "$*" "${ASB_TXN_KEY:-}"
  echo "asb_config_safe: $*" >&2
  exit 1
}

_lock() {
  mkdir -p "$STATE" 2>/dev/null || _die "cannot create state directory"
  _i=0
  while ! mkdir "$LOCK" 2>/dev/null; do
    _lock_reclaim_stale && continue
    _i=$((_i + 1))
    [ "$_i" -lt "$LOCK_WAIT_TICKS" ] || _die "config lock timeout"
    sleep 0.1
  done
  _LOCK_HELD=1
  # Owner metadata is diagnostics-only, written after successful atomic acquisition.
  # A fresh metadata-less directory is protected by LOCK_STALE_S in _lock_reclaim_stale.
  # The start time goes first: a waiter that sees the pid then also sees whose pid it is.
  _proc_start "$$"
  [ -z "$_pst" ] || printf '%s\n' "$_pst" > "$LOCK/pid_start" 2>/dev/null || true
  { printf '%s\n' "$$" > "$LOCK/pid"; printf '%s\n' "$(_now_s)" > "$LOCK/started"; } 2>/dev/null || true
  trap '_lock_release' EXIT HUP INT TERM
}

_key_allowed() {
  _k="$1"
  case "$_k" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac
  # An active config can survive a module update and therefore predate a newly
  # new schema key. Accept a key declared by either the active config or the
  # current shipped schema: the latter lets the writer append a current, known
  # key (for example gnss_trim/night_modem_idle) to an older saved config. This
  # remains a closed schema check: arbitrary keys still fail, and every staged
  # config still passes scalar and semantic validation before its atomic rename.
  grep -qE "^[[:space:]]*${_k}=" "$CONF" 2>/dev/null || \
    grep -qE "^[[:space:]]*${_k}=" "$SHIPPED" 2>/dev/null
}

_value_safe() {
  # Scalar tokens only. Reject whitespace, quotes, shell separators and newlines
  # before a value is handed to awk or any shell command.
  case "$1" in ''|*[!A-Za-z0-9_.+:-]*) return 1 ;; esac
  return 0
}

_no_duplicates() {
  awk '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    {
      p=index($0,"="); if (!p) next
      k=substr($0,1,p-1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
      # Same prefix every other refusal uses: the WebUI filters stderr on it to find the
      # reason, so a message without it is invisible - and a stale config with a duplicate
      # key is exactly the case where the user most needs to be told what is wrong.
      if (++seen[k] > 1) { print "asb_config_safe: duplicate key in config: " k > "/dev/stderr"; bad=1 }
    }
    END { exit bad ? 1 : 0 }
  ' "$1"
}

_num() {
  _v="$(awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$2")"
  case "$_v" in ''|*[!0-9-]*) return 1 ;; esac
  printf '%s' "$_v"
}

_between() { [ "$1" -ge "$2" ] 2>/dev/null && [ "$1" -le "$3" ] 2>/dev/null; }
_float_between() { awk -v v="$1" -v lo="$2" -v hi="$3" 'BEGIN { exit !(v + 0 >= lo && v + 0 <= hi) }'; }
_bool() { case "$1" in 0|1) return 0 ;; *) return 1 ;; esac; }

_require_float() {
  _rf="$(awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$2")"
  case "$_rf" in ''|*[!0-9.+-]*) _die "missing or non-decimal $1" ;; esac
  awk -v v="$_rf" 'BEGIN { exit !(v ~ /^[-+]?[0-9]+([.][0-9]+)?$/) }' || _die "invalid decimal $1"
  printf '%s' "$_rf"
}

_require_num() {
  _rn="$(_num "$1" "$2")" || _die "missing or non-numeric $1"
  printf '%s' "$_rn"
}

_validate() {
  _f="$1"
  _no_duplicates "$_f" || return 1

  _enter="$(_require_num sustained_temp_enter "$_f")"
  _exit="$(_require_num sustained_temp_exit "$_f")"
  _ceiling="$(_require_num sustained_temp_ceiling "$_f")"
  _override="$(_require_num sustained_temp_user_override "$_f")"
  _tick="$(_require_num quiet_tick_s "$_f")"
  _qs="$(_require_num night_quiet_hour_start "$_f")"
  _qe="$(_require_num night_quiet_hour_end "$_f")"
  _bl="$(_require_num auto_battery_low_pct "$_f")"
  _bh="$(_require_num auto_battery_high_pct "$_f")"

  _overlay="$(_require_num thermal_overlay_pct "$_f")"
  _skin_gate="$(_require_num thermal_skin_gate "$_f")"
  _skin="$(_require_num thermal_skin_c "$_f")"
  _junction="$(_require_num thermal_junction_hard_c "$_f")"
  _budget_enable="$(_require_num thermal_budget_enable "$_f")"
  _budget_light_hr="$(_require_num thermal_budget_light_headroom_pct "$_f")"
  _budget_moderate_hr="$(_require_num thermal_budget_moderate_headroom_pct "$_f")"
  _budget_severe_hr="$(_require_num thermal_budget_severe_headroom_pct "$_f")"
  _budget_light_trim="$(_require_num thermal_budget_light_trim_pct "$_f")"
  _budget_moderate_trim="$(_require_num thermal_budget_moderate_trim_pct "$_f")"
  _budget_severe_trim="$(_require_num thermal_budget_severe_trim_pct "$_f")"
  _budget_dwell="$(_require_num thermal_budget_dwell_s "$_f")"
  _shadow="$(_require_num shadow_mode "$_f")"
  _game_cap="$(_require_num gaming_cpu_max_ceiling_khz "$_f")"
  _cam_enable="$(_require_num camera_hold_enable "$_f")"
  _cam_level="$(_require_num CAMERA_LEVEL "$_f")"
  _cam_grain="$(_require_num CAMERA_GRAIN "$_f")"
  _cam_contrast="$(_require_num CAMERA_CONTRAST "$_f")"
  _cam_portrait="$(_require_num CAMERA_PORTRAIT "$_f")"
  _cam_lowlight="$(_require_num CAMERA_LOWLIGHT "$_f")"
  _cam_preview="$(awk -F= '$1 ~ "^[[:space:]]*CAMERA_PREVIEW_TNR[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _cam_busy="$(_require_num camera_busy_pct "$_f")"
  _cam_grace="$(_require_num camera_hold_grace_s "$_f")"
  _cam_max="$(_require_num camera_hold_max_s "$_f")"
  _perf_ceiling="$(_require_num perf_ceiling_pct "$_f")"
  _conf_low="$(_require_num smart_conf_low "$_f")"
  _conf_high="$(_require_num smart_conf_high "$_f")"
  _eff_obs="$(_require_num smart_eff_obs_full "$_f")"
  _heavy_load="$(_require_float heavy_load_enter "$_f")"
  _game_confirm="$(_require_num gaming_confirm_ticks "$_f")"
  _gpu_idle_trim="$(_require_num gpu_idle_trim_pct "$_f")"
  _gpu_video_max="$(_require_num gpu_video_max_pct "$_f")"
  _smart_media_guard="$(_require_num smart_media_guard "$_f")"
  _thermal_throttle="$(_require_num thermal_throttle_temp "$_f")"
  _bounds_override="$(_require_num device_bounds_override "$_f")"
  # Optional for configs created before the handover card existed; once present it is
  # strictly boolean. This lets an update append the shipped key without rejecting a
  # known-good older config before migration finishes.
  _radio_policy="$(awk -F= '$1 ~ "^[[:space:]]*radio_policy_enable[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _handover_fast="$(awk -F= '$1 ~ "^[[:space:]]*net_handover_fast[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _handover_active="$(awk -F= '$1 ~ "^[[:space:]]*net_handover_active[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _net_mtu="$(awk -F= '$1 ~ "^[[:space:]]*net_mtu_probing[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _io_scheduler="$(awk -F= '$1 ~ "^[[:space:]]*io_scheduler[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _mglru_mode="$(awk -F= '$1 ~ "^[[:space:]]*mglru_mode[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _mglru_min_ttl="$(awk -F= '$1 ~ "^[[:space:]]*kernel_mglru_min_ttl[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _timer_migration="$(awk -F= '$1 ~ "^[[:space:]]*kernel_timer_migration[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _sched_stats="$(awk -F= '$1 ~ "^[[:space:]]*kernel_sched_stats[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _nr_migrate="$(awk -F= '$1 ~ "^[[:space:]]*kernel_sched_nr_migrate[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _sched_autogroup="$(awk -F= '$1 ~ "^[[:space:]]*kernel_sched_autogroup[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _sched_child_runs_first="$(awk -F= '$1 ~ "^[[:space:]]*kernel_sched_child_runs_first[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _hrtimer_migration="$(awk -F= '$1 ~ "^[[:space:]]*kernel_hrtimer_migration[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _lpm_prediction="$(awk -F= '$1 ~ "^[[:space:]]*kernel_lpm_prediction[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _usb_autosuspend="$(awk -F= '$1 ~ "^[[:space:]]*kernel_usb_autosuspend[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _rt_boost="$(awk -F= '$1 ~ "^[[:space:]]*kernel_rt_boost[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _bore="$(awk -F= '$1 ~ "^[[:space:]]*kernel_bore[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _fair="$(awk -F= '$1 ~ "^[[:space:]]*kernel_fair[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _ltpo_idle_speed="$(awk -F= '$1 ~ "^[[:space:]]*ltpo_idle_speed[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _night_charge="$(awk -F= '$1 ~ "^[[:space:]]*night_charge_enable[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _night_start="$(awk -F= '$1 ~ "^[[:space:]]*night_charge_start[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  _night_end="$(awk -F= '$1 ~ "^[[:space:]]*night_charge_end[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
  [ -n "$_night_start" ] || _night_start=22:00
  [ -n "$_night_end" ] || _night_end=06:00

  if ! _between "$_enter" 40 70 || ! _between "$_exit" 30 69 || [ "$_exit" -ge "$_enter" ]; then _die "invalid sustained temperature hysteresis"; fi
  _between "$_ceiling" "$_enter" 70 || _die "sustained_temp_ceiling must be enter..70"
  _bool "$_override" || _die "sustained_temp_user_override must be 0 or 1"
  _between "$_tick" 5 3600 || _die "quiet_tick_s must be 5..3600"
  if ! _between "$_qs" 0 23 || ! _between "$_qe" 0 23; then _die "night quiet hours must be 0..23"; fi
  if ! _between "$_bl" 1 99 || ! _between "$_bh" 2 100 || [ "$_bl" -ge "$_bh" ]; then _die "invalid auto battery thresholds"; fi
  # Plan stage 3 (I1, E3, E5, B1, B5, N3, N5, S3, S5): closed vocabularies; a key missing from
  # an older config stays valid until the update appends it.
  _opt() { awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f"; }
  for _s3k in anim_window anim_transition anim_animator; do
    case "$(_opt "$_s3k")" in ''|-1|[0-8]) : ;; *) _die "$_s3k must be -1..8" ;; esac
  done
  for _s3k in haptic_ring_strength haptic_notif_strength haptic_alarm_strength; do
    case "$(_opt "$_s3k")" in ''|-1|[0-9]|10) : ;; *) _die "$_s3k must be -1..10" ;; esac
  done
  case "$(_opt feel_dc_auto_below)" in ''|10|15|20|25|30|35|40|45|50|55|60) : ;; *) _die "feel_dc_auto_below must be 10..60 in steps of 5" ;; esac
  case "$(_opt charge_limit_mode)" in ''|night|always) : ;; *) _die "charge_limit_mode must be night or always" ;; esac
  case "$(_opt charge_limit_pct)" in ''|70|80|85|90) : ;; *) _die "charge_limit_pct must be 70, 80, 85 or 90" ;; esac
  case "$(_opt auto_battery_saver)" in ''|0|1) : ;; *) _die "auto_battery_saver must be 0 or 1" ;; esac
  case "$(_opt night_maint_enable)" in ''|0|1) : ;; *) _die "night_maint_enable must be 0 or 1" ;; esac
  case "$(_opt action_button)" in ''|report|reapply|sysui|camstock|diag) : ;; *) _die "action_button must be report, reapply, sysui, camstock or diag" ;; esac
  _s3d="$(_opt net_wifi_leave_dbm)"
  [ -z "$_s3d" ] || _between "$_s3d" -95 -60 || _die "net_wifi_leave_dbm must be -95..-60"
  for _s3k in pdns_wifi pdns_mobile; do
    case "$(_opt "$_s3k")" in ''|stock|off|auto|host) : ;; *) _die "$_s3k must be stock, off, auto or host" ;; esac
    _s3h="$(_opt "${_s3k}_host")"
    case "$_s3h" in
      ''|none) : ;;
      .*|*.|*..*|*[!a-z0-9.-]*) _die "${_s3k}_host must be a DNS hostname" ;;
      *.*) [ "${#_s3h}" -le 253 ] || _die "${_s3k}_host is too long" ;;
      *) _die "${_s3k}_host must be a DNS hostname" ;;
    esac
  done
  # Plan stage 5 (N2, N4, B2, B6, E4): closed vocabularies as above.
  case "$(_opt net_per_network)" in ''|0|1) : ;; *) _die "net_per_network must be 0 or 1" ;; esac
  case "$(_opt wifi_powersave)" in ''|off|screen_off|always|live) : ;; *) _die "wifi_powersave must be off, screen_off, always or live" ;; esac
  case "$(_opt charge_pause)" in ''|off|game|heat|both) : ;; *) _die "charge_pause must be off, game, heat or both" ;; esac
  case "$(_opt night_quiet_charge)" in ''|0|1) : ;; *) _die "night_quiet_charge must be 0 or 1" ;; esac
  case "$(_opt feel_night_dim)" in ''|off|on) : ;; *) _die "feel_night_dim must be off or on" ;; esac

  # Thermal values are safety-critical. In particular, overlay >= 100 produces
  # a non-positive multiplier and can make a CPU cap silently skip its write.
  _between "$_overlay" 0 80 || _die "thermal_overlay_pct must be 0..80"
  _bool "$_skin_gate" || _die "thermal_skin_gate must be 0 or 1"
  _between "$_skin" 30 65 || _die "thermal_skin_c must be 30..65"
  _between "$_junction" 70 110 || _die "thermal_junction_hard_c must be 70..110"
  _bool "$_budget_enable" || _die "thermal_budget_enable must be 0 or 1"
  _between "$_budget_light_hr" 30 95 || _die "thermal_budget_light_headroom_pct must be 30..95"
  _between "$_budget_moderate_hr" 20 94 || _die "thermal_budget_moderate_headroom_pct must be 20..94"
  _between "$_budget_severe_hr" 10 93 || _die "thermal_budget_severe_headroom_pct must be 10..93"
  if ! [ "$_budget_severe_hr" -lt "$_budget_moderate_hr" ] || ! [ "$_budget_moderate_hr" -lt "$_budget_light_hr" ]; then
    _die "thermal budget headroom thresholds must descend"
  fi
  _between "$_budget_light_trim" 0 30 || _die "thermal_budget_light_trim_pct must be 0..30"
  _between "$_budget_moderate_trim" "$_budget_light_trim" 45 || _die "thermal_budget_moderate_trim_pct must be light_trim..45"
  _between "$_budget_severe_trim" "$_budget_moderate_trim" 60 || _die "thermal_budget_severe_trim_pct must be moderate_trim..60"
  _between "$_budget_dwell" 5 600 || _die "thermal_budget_dwell_s must be 5..600"
  _bool "$_shadow" || _die "shadow_mode must be 0 or 1"
  _between "$_game_cap" 0 5000000 || _die "gaming_cpu_max_ceiling_khz must be 0..5000000"
  _bool "$_cam_enable" || _die "camera_hold_enable must be 0 or 1"
  # Camera UI, runtime grading and writer agree on one bounded schema. Accepting a value
  # above runtime's real ceiling would make a slider appear applied while the grader silently
  # clamps it; keep the visible maximum as the actual maximum.
  _between "$_cam_level" 0 10 || _die "CAMERA_LEVEL must be 0..10"
  _between "$_cam_grain" 0 10 || _die "CAMERA_GRAIN must be 0..10"
  _between "$_cam_contrast" 0 10 || _die "CAMERA_CONTRAST must be 0..10"
  _between "$_cam_portrait" 0 6 || _die "CAMERA_PORTRAIT must be 0..6"
  _between "$_cam_lowlight" 0 10 || _die "CAMERA_LOWLIGHT must be 0..10"
  case "$_cam_preview" in ''|stock|off|on) : ;; *) _die "CAMERA_PREVIEW_TNR must be stock, off or on" ;; esac
  _between "$_cam_busy" 1 100 || _die "camera_busy_pct must be 1..100"
  _between "$_cam_grace" 0 600 || _die "camera_hold_grace_s must be 0..600"
  _between "$_cam_max" 0 7200 || _die "camera_hold_max_s must be 0..7200"
  _between "$_perf_ceiling" 60 100 || _die "perf_ceiling_pct must be 60..100"
  if ! _between "$_conf_low" 0 999 || ! _between "$_conf_high" 1 1000 || [ "$_conf_low" -ge "$_conf_high" ]; then _die "invalid Smart confidence bounds"; fi
  _between "$_eff_obs" 1 10000 || _die "smart_eff_obs_full must be 1..10000"
  _float_between "$_heavy_load" 0.1 1000 || _die "heavy_load_enter must be 0.1..1000"
  _between "$_game_confirm" 1 120 || _die "gaming_confirm_ticks must be 1..120"
  _between "$_gpu_idle_trim" 0 90 || _die "gpu_idle_trim_pct must be 0..90"
  _between "$_gpu_video_max" 0 100 || _die "gpu_video_max_pct must be 0..100"
  _bool "$_smart_media_guard" || _die "smart_media_guard must be 0 or 1"
  _between "$_thermal_throttle" 30 110 || _die "thermal_throttle_temp must be 30..110"
  _bool "$_bounds_override" || _die "device_bounds_override must be 0 or 1"
  case "$_radio_policy" in ''|0|1) : ;; *) _die "radio_policy_enable must be 0 or 1" ;; esac
  case "$_handover_fast" in ''|0|1) : ;; *) _die "net_handover_fast must be 0 or 1" ;; esac
  case "$_handover_active" in ''|0|1) : ;; *) _die "net_handover_active must be 0 or 1" ;; esac
  case "$_net_mtu" in ''|stock|on) : ;; *) _die "net_mtu_probing must be stock or on" ;; esac
  case "$_io_scheduler" in
    ''|stock|auto) : ;;
    *) [ "${#_io_scheduler}" -le 32 ] && printf '%s' "$_io_scheduler" | grep -Eq '^[a-z0-9_-]+$' || _die "io_scheduler must be stock, auto or a bounded kernel scheduler name" ;;
  esac
  case "$_mglru_mode" in ''|stock|off|on|smart) : ;; *) _die "mglru_mode must be stock, off, on or smart" ;; esac
  case "$_mglru_min_ttl" in ''|stock|1000|2000) : ;; *) _die "kernel_mglru_min_ttl must be stock, 1000 or 2000" ;; esac
  case "$_timer_migration" in ''|stock|auto|off|on) : ;; *) _die "kernel_timer_migration must be stock, auto, off or on" ;; esac
  case "$_sched_stats" in ''|stock|auto|off) : ;; *) _die "kernel_sched_stats must be stock, auto or off" ;; esac
  case "$_nr_migrate" in ''|stock|auto|1|2|4|8|16) : ;; *) _die "kernel_sched_nr_migrate must be stock, auto, 1, 2, 4, 8 or 16" ;; esac
  case "$_sched_autogroup" in ''|stock|off|on) : ;; *) _die "kernel_sched_autogroup must be stock, off or on" ;; esac
  case "$_sched_child_runs_first" in ''|stock|off|on) : ;; *) _die "kernel_sched_child_runs_first must be stock, off or on" ;; esac
  case "$_hrtimer_migration" in ''|stock|auto|off|on) : ;; *) _die "kernel_hrtimer_migration must be stock, auto, off or on" ;; esac
  case "$_lpm_prediction" in ''|stock|auto|off|on) : ;; *) _die "kernel_lpm_prediction must be stock, auto, off or on" ;; esac
  case "$_usb_autosuspend" in ''|stock|off|on) : ;; *) _die "kernel_usb_autosuspend must be stock, off or on" ;; esac
  case "$_rt_boost" in ''|stock|auto|0|128|256|512) : ;; *) _die "kernel_rt_boost must be stock, auto, 0, 128, 256 or 512" ;; esac
  case "$_bore" in ''|stock|auto|off|on) : ;; *) _die "kernel_bore must be stock, auto, off or on" ;; esac
  case "$_fair" in ''|stock|auto|off|on) : ;; *) _die "kernel_fair must be stock, auto, off or on" ;; esac
  case "$_ltpo_idle_speed" in ''|fast|balanced|gentle) : ;; *) _die "ltpo_idle_speed must be fast, balanced or gentle" ;; esac
  case "$_night_charge" in ''|0|1) : ;; *) _die "night_charge_enable must be 0 or 1" ;; esac
  case "$_night_start" in [0-1][0-9]:[0-5][0-9]|2[0-3]:[0-5][0-9]) : ;; *) _die "night_charge_start must be HH:MM" ;; esac
  case "$_night_end" in [0-1][0-9]:[0-5][0-9]|2[0-3]:[0-5][0-9]) : ;; *) _die "night_charge_end must be HH:MM" ;; esac
  [ "$_night_start" != "$_night_end" ] || _die "night charge start and end must differ"
  # dev64: closed vocabularies for the bounded ColorOS Settings owner. Missing keys remain
  # valid during updates; once present, arbitrary Settings values never reach the runtime.
  for _display_key in ui_recents_memory ui_recents_corner_radius ui_smooth_corners ui_nav_handle_autohide feel_pointer_speed feel_gesture_mistouch feel_game_memc feel_dc_dimming ui_back_left ui_back_right ui_statusbar_icons; do
    _display_val="$(awk -F= -v k="$_display_key" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$_f")"
    case "$_display_key:$_display_val" in
      *:) : ;;
      ui_recents_corner_radius:stock|ui_recents_corner_radius:0|ui_recents_corner_radius:8|ui_recents_corner_radius:12|ui_recents_corner_radius:16|ui_recents_corner_radius:20|ui_recents_corner_radius:24|ui_recents_corner_radius:28|ui_recents_corner_radius:32) : ;;
      feel_pointer_speed:stock|feel_pointer_speed:-[0-7]|feel_pointer_speed:[0-7]) : ;;
      ui_back_left:stock|ui_back_left:narrow|ui_back_left:normal|ui_back_left:wide|ui_back_left:wider|ui_back_right:stock|ui_back_right:narrow|ui_back_right:normal|ui_back_right:wide|ui_back_right:wider|ui_statusbar_icons:stock|ui_statusbar_icons:quiet) : ;;
      ui_recents_memory:stock|ui_recents_memory:on|ui_recents_memory:off|ui_smooth_corners:stock|ui_smooth_corners:on|ui_smooth_corners:off|ui_nav_handle_autohide:stock|ui_nav_handle_autohide:on|ui_nav_handle_autohide:off|feel_gesture_mistouch:stock|feel_gesture_mistouch:on|feel_gesture_mistouch:off|feel_game_memc:stock|feel_game_memc:on|feel_game_memc:off|feel_dc_dimming:stock|feel_dc_dimming:on|feel_dc_dimming:off|feel_dc_dimming:auto) : ;;
      *) _die "$_display_key has an unsupported value" ;;
    esac
  done
  return 0
}

_update_one() {
  _src="$1" _dst="$2" _key="$3" _val="$4"
  awk -v k="$_key" -v v="$_val" '
    BEGIN { n=0 }
    {
      p=index($0,"=")
      if (p) {
        left=substr($0,1,p-1); probe=left
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", probe)
        if (probe==k) { print k "=" v; n++; next }
      }
      print
    }
    END { if (n==0) print k "=" v; if (n>1) exit 2 }
  ' "$_src" > "$_dst"
}

# A config can drift far wider than one legacy pair: a force-stop mid-write, a
# truncated restore or a botched migration can leave required keys empty or gone
# entirely. _validate then dies on the first such key (for example
# "missing or non-numeric sustained_temp_enter"), which blocks every unrelated
# WebUI write - zygisk_enabled included - until the user hand-repairs the file.
# The shipped copy is the pristine reference, so before validation, and only once a
# required scalar is found missing or blank (so an older config that merely predates
# optional keys is left alone), we backfill every shipped key the staged file is
# missing or left blank. Keys the user still holds a value for, and keys this
# transaction just set, are already non-empty in the staged file and are never
# overwritten. A total wipe converges on the shipped config; a few lost keys are
# filled in isolation.
#
# Keys _validate() demands through _require_num / _require_float. If ANY of these
# is missing or blank, the config is corrupt (not merely old) and _validate would
# die on the first one, blocking every unrelated write. This list must track those
# calls in _validate(); optional keys validated as ''-allowed are deliberately absent.
_REQUIRED_SCALAR_KEYS="sustained_temp_enter sustained_temp_exit sustained_temp_ceiling \
sustained_temp_user_override quiet_tick_s night_quiet_hour_start night_quiet_hour_end \
auto_battery_low_pct auto_battery_high_pct thermal_overlay_pct thermal_skin_gate \
thermal_skin_c thermal_junction_hard_c thermal_budget_enable thermal_budget_light_headroom_pct \
thermal_budget_moderate_headroom_pct thermal_budget_severe_headroom_pct thermal_budget_light_trim_pct \
thermal_budget_moderate_trim_pct thermal_budget_severe_trim_pct thermal_budget_dwell_s shadow_mode \
gaming_cpu_max_ceiling_khz camera_hold_enable CAMERA_LEVEL CAMERA_GRAIN CAMERA_CONTRAST \
CAMERA_PORTRAIT CAMERA_LOWLIGHT camera_busy_pct camera_hold_grace_s camera_hold_max_s \
perf_ceiling_pct smart_conf_low smart_conf_high smart_eff_obs_full heavy_load_enter \
gaming_confirm_ticks gpu_idle_trim_pct gpu_video_max_pct smart_media_guard thermal_throttle_temp \
device_bounds_override"

_cfg_val() {  # key file -> raw sanitized value ('' when missing or blank)
  awk -F= -v k="$1" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/^[[:space:]]+|[[:space:]]+$/,"",v); print v; exit}' "$2"
}

_heal_from_shipped() {
  _hf="$1"
  _hs="${ASB_SHIPPED_CONF:-$SHIPPED}"
  [ -r "$_hs" ] || return 0
  # Only intervene when the staged config is genuinely corrupt - a required scalar
  # is missing or blank. A config that merely predates optional schema keys has every
  # required scalar and is left untouched, so those optional keys stay appendable by
  # the WebUI rather than being silently resurrected on an unrelated write.
  _corrupt=0
  for _rk in $_REQUIRED_SCALAR_KEYS; do
    [ -n "$(_cfg_val "$_rk" "$_hf")" ] || { _corrupt=1; break; }
  done
  [ "$_corrupt" = 1 ] || return 0
  # Corrupt: restore every shipped key the staged file is missing or left blank, from
  # the shipped default. A present, non-empty value (the user's, or one this
  # transaction just set) always wins and is never overwritten. A total wipe
  # converges on the shipped config; a few lost keys are filled in isolation.
  _healed_n=0
  while IFS= read -r _hl || [ -n "$_hl" ]; do
    _hl="$(printf '%s' "$_hl" | tr -d '\r')"
    case "$_hl" in ''|'#'*) continue ;; esac
    case "$_hl" in *=*) ;; *) continue ;; esac
    _hk="${_hl%%=*}"
    _hk="$(printf '%s' "$_hk" | tr -d '[:space:]')"
    case "$_hk" in ''|*[!A-Za-z0-9_]*) continue ;; esac
    [ -n "$(_cfg_val "$_hk" "$_hf")" ] && continue
    _hsv="$(_cfg_val "$_hk" "$_hs")"
    _value_safe "$_hsv" || continue
    _hn="$_hf.heal.$$"
    _update_one "$_hf" "$_hn" "$_hk" "$_hsv" || { rm -f "$_hn"; continue; }
    mv -f "$_hn" "$_hf" || { rm -f "$_hn"; continue; }
    _healed_n=$((_healed_n + 1))
  done < "$_hs"
  if [ "$_healed_n" -gt 0 ]; then
    case "${_STAGED_TXN_RECOVERY:-}" in
      '') _STAGED_TXN_RECOVERY="shipped_backfill:$_healed_n" ;;
      *) _STAGED_TXN_RECOVERY="$_STAGED_TXN_RECOVERY,shipped_backfill:$_healed_n" ;;
    esac
  fi
  return 0
}

# Older WebUI builds could persist sustained_temp_enter while leaving the former
# Smart ceiling behind. That makes the whole config semantically invalid and then
# blocks unrelated settings (for example GNSS/radio toggles) because every write
# validates the staged file. Repair only this narrow legacy shape, only when the
# transaction does not itself request either thermal key; an explicit user edit of
# enter/ceiling must still be rejected if it violates the invariant.
_recover_legacy_thermal_pair() {
  _lt_f="$1"
  case " ${_changed:-} " in
    *" sustained_temp_enter "*|*" sustained_temp_ceiling "*) return 0 ;;
  esac
  _lt_enter="$(_num sustained_temp_enter "$_lt_f" 2>/dev/null || true)"
  _lt_ceiling="$(_num sustained_temp_ceiling "$_lt_f" 2>/dev/null || true)"
  _between "$_lt_enter" 40 70 || return 0
  _between "$_lt_ceiling" 40 70 || return 0
  [ "$_lt_ceiling" -lt "$_lt_enter" ] || return 0

  _lt_next="$_lt_f.thermal_recovery.$$"
  _update_one "$_lt_f" "$_lt_next" sustained_temp_ceiling "$_lt_enter" || {
    rm -f "$_lt_next"
    _die "cannot repair legacy sustained temperature pair"
  }
  mv -f "$_lt_next" "$_lt_f" || {
    rm -f "$_lt_next"
    _die "cannot stage legacy sustained temperature repair"
  }
  _changed="$_changed sustained_temp_ceiling"
  case "${_STAGED_TXN_RECOVERY:-}" in
    '') _STAGED_TXN_RECOVERY="legacy_thermal_ceiling" ;;
    *) _STAGED_TXN_RECOVERY="$_STAGED_TXN_RECOVERY,legacy_thermal_ceiling" ;;
  esac
}

_stage_one() {  # staged-file key value: one derived key of this transaction
  _so_next="$1.derived.$$"
  if ! { _update_one "$1" "$_so_next" "$2" "$3" && mv -f "$_so_next" "$1"; }; then
    rm -f "$1" "$_so_next"
    _die "cannot stage $2"
  fi
  _changed="$_changed $2"
}

# A low trip point takes the release temperature down with it (_settle_thermal_owner). That was
# never part of the number the user chose: left there under Manual, Battery would go on
# throttling until the phone is as cool as at rest.
_release_after_trip() {  # the manual point
  [ -n "$_to_trip" ] && [ "$_to_x" = "$((_to_trip - 4))" ] || return 0
  _to_n="$(_cfg_val sustained_temp_exit "$SHIPPED" 2>/dev/null)"
  if _between "$_to_n" "$_to_x" "$(($1 - 1))"; then _stage_one "$_to_f" sustained_temp_exit "$_to_n"; fi
}

# Who owns the throttling point follows from the mode, so it is settled here, in the same
# transaction, for every caller (a tap, a reset, a restored file) instead of by each of them.
# Manual: the chosen number outranks the profile presets and nothing walks it up. Stock and
# Smart: the presets own it, and a number left by Manual must not stay behind as the Battery
# point. That number is kept aside, so choosing Manual again brings it back. Keys the
# transaction names itself are never replaced.
_settle_thermal_owner() {
  _to_f="$1"
  _to_keep=""
  case " $_changed " in *" sustained_temp_mode "*) ;; *) return 0 ;; esac
  _to_file="$STATE/thermal_manual_point"
  _to_mode="$(_cfg_val sustained_temp_mode "$_to_f")"
  _to_was="$(_cfg_val sustained_temp_mode "$CONF")"
  # The trip point the phone itself publishes, read at boot; empty when it has none.
  _to_trip=""
  if grep -q '^SOURCE=passive_trip_point$' "$STATE/thermal_stock" 2>/dev/null; then
    _to_trip="$(sed -n 's/^STOCK_THERMAL=//p' "$STATE/thermal_stock" 2>/dev/null | head -n 1 | tr -dc '0-9')"
  fi
  _to_x="$(_cfg_val sustained_temp_exit "$_to_f")"
  case " $_changed " in
    *" sustained_temp_user_override "*) ;;
    *) _to_ovr=0; [ "$_to_mode" = manual ] && _to_ovr=1
       _stage_one "$_to_f" sustained_temp_user_override "$_to_ovr" ;;
  esac
  case " $_changed " in
    *" sustained_temp_enter "*)
      # A named number is the new truth: kept for Manual, forgotten after a reset.
      if [ "$_to_mode" = manual ]; then _to_keep="$(_cfg_val sustained_temp_enter "$_to_f")"; _release_after_trip "$_to_keep"; else _to_keep=none; fi
      return 0 ;;
  esac
  if [ "$_to_mode" = manual ]; then
    _to_enter="$(_cfg_val sustained_temp_enter "$_to_f")"
    if [ "$_to_was" != manual ] && [ -r "$_to_file" ]; then
      _to_n="$(head -n 1 "$_to_file" 2>/dev/null | tr -dc '0-9')"
      _between "$_to_n" "$((${_to_x:-52} + 1))" 70 && _to_enter="$_to_n"
    fi
    _to_ceil="$_to_enter"
    _to_keep="$_to_enter"
    _release_after_trip "$_to_enter"
  else
    _to_enter="$(_cfg_val sustained_temp_enter "$SHIPPED" 2>/dev/null)"
    _to_ceil="$(_cfg_val sustained_temp_ceiling "$SHIPPED" 2>/dev/null)"
    [ -n "$_to_enter" ] || _to_enter=65
    [ -n "$_to_ceil" ] || _to_ceil=68
    # Older builds left the number in place when Manual was given up: that one is kept too.
    _to_n="$(_cfg_val sustained_temp_enter "$CONF")"
    if [ "$_to_was" = manual ] || { [ -z "$_to_trip" ] && [ "$_to_n" != "$_to_enter" ] && [ ! -e "$_to_file" ]; }; then
      _to_keep="$_to_n"
    fi
    # The phone's own trip point can only lower the preset. The release temperature moves with
    # it, or the pair would be refused as a whole.
    if [ -n "$_to_trip" ]; then
      _between "$_to_trip" 40 "$_to_enter" && _to_enter="$_to_trip"
      if [ "${_to_x:-0}" -gt "$((_to_enter - 4))" ] 2>/dev/null; then
        _stage_one "$_to_f" sustained_temp_exit "$((_to_enter - 4))"
      fi
    fi
    # Only Smart lets the governor walk the point up from there.
    [ "$_to_mode" = smart ] || _to_ceil="$_to_enter"
  fi
  _stage_one "$_to_f" sustained_temp_enter "$_to_enter"
  case " $_changed " in *" sustained_temp_ceiling "*) ;; *) _stage_one "$_to_f" sustained_temp_ceiling "$_to_ceil" ;; esac
}

_check_pairs() {
  [ "$#" -gt 0 ] || _die "at least one KEY VALUE pair is required"
  [ $(( $# % 2 )) -eq 0 ] || _die "KEY VALUE pairs are incomplete"
  _seen=""
  while [ "$#" -gt 0 ]; do
    _key_allowed "$1" || _die "unknown key: $1"
    _value_safe "$2" || _die "invalid scalar value for $1"
    case " $_seen " in *" $1 "*) _die "duplicate transaction key: $1" ;; esac
    _seen="$_seen $1"
    shift 2
  done
}

_apply_pairs_locked() {
  _snapshot="$1"
  shift
  _check_pairs "$@"
  _no_duplicates "$CONF" || _die "refusing to update duplicated config"
  _tmp="$CONF.tmp.$$"
  cp "$CONF" "$_tmp" || _die "cannot stage config"
  _changed=""
  while [ "$#" -gt 0 ]; do
    _next="$_tmp.next.$$"
    _update_one "$_tmp" "$_next" "$1" "$2" || { rm -f "$_tmp" "$_next"; _die "update failed"; }
    mv -f "$_next" "$_tmp" || { rm -f "$_tmp"; _die "cannot stage update"; }
    _changed="$_changed $1"
    shift 2
  done
  _heal_from_shipped "$_tmp"
  _settle_thermal_owner "$_tmp"
  _recover_legacy_thermal_pair "$_tmp"
  _validate "$_tmp" || { rm -f "$_tmp"; exit 1; }
  # The boot pass settles the same mode every time: an unchanged file keeps its time stamp and
  # its last-transaction record.
  if [ "${_ONLY_IF_CHANGED:-0}" = 1 ] && cmp -s "$_tmp" "$CONF"; then rm -f "$_tmp"; echo unchanged; exit 0; fi

  _stmp=""
  if [ -n "$_snapshot" ]; then
    _stmp="$_snapshot.tmp.$$"
    if [ -f "$_snapshot" ]; then cp "$_snapshot" "$_stmp"; else true > "$_stmp"; fi
    for _key in $_changed; do
      _val="$(_num "$_key" "$_tmp" 2>/dev/null || true)"
      # Non-numeric scalar tokens (enums) are copied directly from the staged file.
      [ -n "$_val" ] || _val="$(awk -F= -v k="$_key" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/^[[:space:]]+|[[:space:]]+$/, "",v); print v; exit}' "$_tmp")"
      _next="$_stmp.next.$$"
      _update_one "$_stmp" "$_next" "$_key" "$_val" || { rm -f "$_tmp" "$_stmp" "$_next"; _die "snapshot update failed"; }
      mv -f "$_next" "$_stmp" || { rm -f "$_tmp" "$_stmp"; _die "cannot stage snapshot"; }
    done
  fi

  chmod 0644 "$_tmp" 2>/dev/null || true
  mv -f "$_tmp" "$CONF" || _die "atomic config replace failed"
  # The DSP route watcher trusts /dev/.asb/dsp_enable only while it is newer than this file
  # (asb_dsp_thermal.sh). Writing the config does not move the DSP property - only the audio
  # apply that the WebUI runs afterwards for audio keys does, and it rewrites the file again -
  # so the property's read-back is left here and the watcher keeps starting no process (V66 test35).
  _dem="${ASB_DSP_ENABLE_FILE:-/dev/.asb/dsp_enable}"
  if [ -f "$_dem" ]; then
    { getprop persist.asb.dsp.enable > "$_dem.tmp.$$" && mv -f "$_dem.tmp.$$" "$_dem"; } 2>/dev/null || rm -f "$_dem.tmp.$$" 2>/dev/null
  fi
  # Publish recovery provenance only after the active config was atomically replaced.
  # A later validation failure must not claim a repair that never reached $CONF.
  [ -n "${_STAGED_TXN_RECOVERY:-}" ] && ASB_TXN_RECOVERY="$_STAGED_TXN_RECOVERY"
  if [ -n "$_stmp" ]; then
    chmod 0644 "$_stmp" 2>/dev/null || true
    mv -f "$_stmp" "$_snapshot" || _die "atomic snapshot replace failed"
  fi
  case "$_to_keep" in
    '') ;;
    none) rm -f "$_to_file" 2>/dev/null ;;
    *) printf '%s\n' "$_to_keep" > "$_to_file" 2>/dev/null || true ;;
  esac
  echo "ok"
}

_set_many() {
  _snapshot=""
  if [ "${1:-}" = "--snapshot" ]; then
    [ "$#" -ge 4 ] || _die "set-many --snapshot needs a path and KEY VALUE pairs"
    _snapshot="$2"
    shift 2
  fi
  # Say what to do about it, not just what is wrong.
  #
  # "missing governor.conf" is accurate and useless: the user cannot tell whether the file
  # was deleted, never installed, or is being looked for in the wrong place. One reported
  # reinstalling twice with reboots and getting the same message each time.
  #
  # Recovering from the shipped copy handles the common case without involving them at all.
  if [ ! -f "$CONF" ] && [ -f "$MODDIR/config/governor.conf.shipped" ]; then
    cp -f "$MODDIR/config/governor.conf.shipped" "$CONF" 2>/dev/null || true
    chmod 644 "$CONF" 2>/dev/null || true
  fi
  [ -f "$CONF" ] || _die "config file not found at $CONF - reinstall the module ZIP"
  _lock
  _apply_pairs_locked "$_snapshot" "$@"
}

_import_backup() {
  _input="${1:-}"
  _snapshot="${2:-}"
  shift 2 || true
  if [ -z "$_input" ] || [ -z "$_snapshot" ]; then _die "import needs INPUT SNAPSHOT and allowed keys"; fi
  [ -r "$_input" ] || _die "backup is not readable"
  [ "$#" -gt 0 ] || _die "import needs allowed keys"

  mkdir -p "$STATE" 2>/dev/null || _die "cannot create state directory"
  _allowed=" $* "
  _pairs="$STATE/import_pairs.$$"
  true > "$_pairs" || _die "cannot stage import"
  _seen=""
  while IFS= read -r _line || [ -n "$_line" ]; do
    _line="$(printf '%s' "$_line" | tr -d '\r')"
    case "$_line" in ''|'#'*) continue ;; esac
    case "$_line" in *=*) ;; *) rm -f "$_pairs"; _die "invalid backup line" ;; esac
    _key="${_line%%=*}"; _val="${_line#*=}"
    case "$_allowed" in *" $_key "*) ;; *) continue ;; esac
    _key_allowed "$_key" || { rm -f "$_pairs"; _die "unknown key in backup: $_key"; }
    _value_safe "$_val" || { rm -f "$_pairs"; _die "invalid value for $_key"; }
    case " $_seen " in *" $_key "*) rm -f "$_pairs"; _die "duplicate key in backup: $_key" ;; esac
    _seen="$_seen $_key"
    printf '%s\n%s\n' "$_key" "$_val" >> "$_pairs"
  done < "$_input"

  _n="$(wc -l < "$_pairs" 2>/dev/null | tr -d ' ')"
  [ "$_n" -gt 0 ] 2>/dev/null || { rm -f "$_pairs"; _die "backup contains no allowed settings"; }
  [ $(( _n % 2 )) -eq 0 ] || { rm -f "$_pairs"; _die "invalid import staging"; }

  # Values were validated against a no-whitespace scalar grammar above; turning
  # the staged alternating lines into positional arguments is therefore safe.
  # shellcheck disable=SC2046
  set -- $(cat "$_pairs")
  rm -f "$_pairs"
  _set_many --snapshot "$_snapshot" "$@"
}

[ "$#" -ge 1 ] || _die "usage: $0 validate [FILE] | set KEY VALUE [snapshot] | set-many [--snapshot PATH] KEY VALUE ... | import INPUT SNAPSHOT ALLOWED_KEY ..."
case "$1" in
  validate)
    _validate "${2:-$CONF}" && echo "ok"
    ;;
  set)
    [ "$#" -ge 3 ] || _die "set needs KEY and VALUE"
    _key="$2" _val="$3" _snapshot="${4:-}"
    # Sanitised key only - the record must never contain a value or a config dump.
    ASB_TXN_KEY="$(printf '%s' "$_key" | tr -dc 'A-Za-z0-9_')"
    if [ -n "$_snapshot" ]; then _set_many --snapshot "$_snapshot" "$_key" "$_val"; else _set_many "$_key" "$_val"; fi
    ;;
  set-many)
    shift
    _set_many "$@"
    ;;
  thermal-point)
    # Boot: settle the point for the stored mode again, now that the device trip is known.
    ASB_TXN_KEY=sustained_temp_mode
    _ONLY_IF_CHANGED=1
    _tp_mode="$(_cfg_val sustained_temp_mode "$CONF")"
    [ -n "$_tp_mode" ] || _die "missing sustained_temp_mode"
    _set_many sustained_temp_mode "$_tp_mode"
    ;;
  import)
    shift
    _import_backup "$@"
    ;;
  *) _die "unknown command: $1" ;;
esac

# Reaching here means no _die fired: the transaction completed. Recorded with the same
# shape as a failure so the WebUI reads one file either way, and support can tell
# "succeeded" from "never ran" - which an absent record cannot express.
_txn success "applied" "${ASB_TXN_KEY:-}"
