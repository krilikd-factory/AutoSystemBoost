#!/system/bin/sh

[ "$ASB_GOV_ENABLED" -eq 1 ] || exit 0
# Stock deliberately stops the governor. Treat that as an explicit user policy, never as a
# failed daemon requiring recovery or a fallback profile write.
[ "$(cat "${MODDIR:-/data/adb/modules/AutoSystemBoost}/current_profile" 2>/dev/null)" = "stock" ] && exit 0

ASB_FAIL_COUNT=0
ASB_SAFE_MODE_FILE="/dev/.asb/safe_mode"
ASB_RECOVERY_LOCK="/dev/.asb/recovery.lock"
ASB_RECOVERY_JSON="/dev/.asb/recovery.json"
ASB_RECOVERY_DISABLED_MARKER="/data/adb/asb/recovery_disabled"
ASB_MAX_CONSECUTIVE_FAILS=3
ASB_RECOVERY_WINDOW_S=1800
ASB_L2_THRESHOLD=2
ASB_L3_THRESHOLD=3

_recovery_count=0
_recovery_window_start=0
_last_recovery_ts=0
_last_recovery_reason=""

asb_recovery_load_state() {
  [ -r "$ASB_RECOVERY_JSON" ] || return 0
  _line="$(cat "$ASB_RECOVERY_JSON" 2>/dev/null)"
  _rc="$(echo "$_line" | sed -n 's/.*"recovery_count":\([0-9]*\).*/\1/p')"
  _rw="$(echo "$_line" | sed -n 's/.*"window_start":\([0-9]*\).*/\1/p')"
  _rt="$(echo "$_line" | sed -n 's/.*"last_recovery_ts":\([0-9]*\).*/\1/p')"
  _rr="$(echo "$_line" | sed -n 's/.*"last_recovery_reason":"\([^"]*\)".*/\1/p')"
  case "$_rc" in ''|*[!0-9]*) _rc=0 ;; esac
  case "$_rw" in ''|*[!0-9]*) _rw=0 ;; esac
  case "$_rt" in ''|*[!0-9]*) _rt=0 ;; esac
  _now_ts="$(date +%s 2>/dev/null || echo 0)"
  if [ $((_now_ts - _rw)) -gt $ASB_RECOVERY_WINDOW_S ] 2>/dev/null; then
    _recovery_count=0
    _recovery_window_start=0
    _last_recovery_ts=0
    _last_recovery_reason=""
  else
    _recovery_count=$_rc
    _recovery_window_start=$_rw
    _last_recovery_ts=$_rt
    _last_recovery_reason="$_rr"
  fi
}

asb_recovery_save_state() {
  _gov_disabled=0
  [ "$ASB_GOV_ENABLED" = "0" ] && _gov_disabled=1
  printf '{"recovery_count":%d,"window_start":%d,"last_recovery_ts":%d,"last_recovery_reason":"%s","gov_disabled":%d}\n' \
    "$_recovery_count" "$_recovery_window_start" "$_last_recovery_ts" "$_last_recovery_reason" "$_gov_disabled" \
    > "$ASB_RECOVERY_JSON" 2>/dev/null
}

asb_recovery_acquire_lock() {
  _now_ts="$(date +%s 2>/dev/null || echo 0)"
  if [ -f "$ASB_RECOVERY_LOCK" ]; then
    _lock_ts="$(cat "$ASB_RECOVERY_LOCK" 2>/dev/null)"
    case "$_lock_ts" in ''|*[!0-9]*) _lock_ts=0 ;; esac
    if [ $((_now_ts - _lock_ts)) -lt 60 ] 2>/dev/null; then
      return 1
    fi
  fi
  echo "$_now_ts" > "$ASB_RECOVERY_LOCK" 2>/dev/null
  return 0
}

asb_recovery_release_lock() {
  rm -f "$ASB_RECOVERY_LOCK" 2>/dev/null
}

asb_recovery_record() {
  _reason="$1"
  _now_ts="$(date +%s 2>/dev/null || echo 0)"
  if [ "$_recovery_window_start" = "0" ] || \
     [ $((_now_ts - _recovery_window_start)) -gt $ASB_RECOVERY_WINDOW_S ] 2>/dev/null; then
    _recovery_window_start=$_now_ts
    _recovery_count=1
  else
    _recovery_count=$((_recovery_count + 1))
  fi
  _last_recovery_ts=$_now_ts
  _last_recovery_reason="$_reason"
  asb_recovery_save_state
  asb_log "recovery: level=1 count=$_recovery_count reason=$_reason"
}

asb_recovery_level2_apply() {
  asb_log "recovery: level=2 applying shell fallback bounds (count=$_recovery_count)"
  asb_load_profile
  asb_feature_enabled CPU && apply_runtime_profile_now 2>/dev/null
}

asb_recovery_level3_safe_mode() {
  asb_log "recovery: level=3 SAFE_MODE entry (count=$_recovery_count reason=$_last_recovery_reason)"
  echo "1" > "$ASB_SAFE_MODE_FILE" 2>/dev/null
  echo "$_last_recovery_ts" > "$ASB_RECOVERY_DISABLED_MARKER" 2>/dev/null
  if [ -f "$MODDIR/runtime/asb_wakeup_blocker.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakeup_blocker.sh" clear >/dev/null 2>&1 || true
  fi
  # The screenshot hooks cannot always see the marker above (zygote may not search /data/adb):
  # with safe mode on, publish withdraws their policy.
  if [ -f "$MODDIR/runtime/asb_screenshot_policy.sh" ] && [ -f /data/adb/asb/screenshot_fix/selection.policy ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_screenshot_policy.sh" publish >/dev/null 2>&1 || true
  fi
  if [ -f "$MODDIR/runtime/asb_wifi_view.sh" ] && [ -f /data/adb/asb/wifi_view/selection.policy ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_view.sh" publish >/dev/null 2>&1 || true
  fi
  # Plan S1/B2/B6: own Settings tweaks go back first and stay off; a charging pause or a lowered
  # charge current is released.
  if [ -f "$MODDIR/runtime/asb_own_tweaks.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_own_tweaks.sh" restore fuse >/dev/null 2>&1 || true
  fi
  if [ -f "$MODDIR/runtime/asb_charge_extra.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_charge_extra.sh" restore >/dev/null 2>&1 || true
  fi
  _gpid="$(cat /dev/.asb/governor.pid 2>/dev/null)"
  [ -n "$_gpid" ] && kill "$_gpid" 2>/dev/null
  # Safe mode falls back to balanced only if a profile was actually running. On a phone
  # where the user has not chosen one, writing balanced here would hand them a profile
  # as the result of a recovery they never saw - and the module card would then
  # disagree with the WebUI, which is how this surfaced.
  if [ -s "$MODDIR/current_profile" ] \
     && [ "$(cat "$MODDIR/current_profile" 2>/dev/null)" != "none" ]; then
    # Safe mode must not CHOOSE a profile for someone who never chose one.
    #
    # Dropping to balanced is right when a profile was running and misbehaving. On a fresh
    # install nothing was running, and writing balanced here both changes behaviour and
    # makes the module card contradict the WebUI. Respect the same marker service.sh uses.
    if [ ! -f /data/adb/asb/no_profile_chosen ]; then
      echo "balanced" > "$MODDIR/current_profile" 2>/dev/null
      echo "balanced" > /data/adb/asb/active_profile 2>/dev/null
    fi
  fi
  asb_load_profile
  asb_feature_enabled CPU && apply_runtime_profile_now 2>/dev/null
  ASB_GOV_ENABLED=0
  asb_recovery_save_state
}

asb_recovery_load_state

if [ -f "$ASB_RECOVERY_DISABLED_MARKER" ]; then
  _marker_ts="$(cat "$ASB_RECOVERY_DISABLED_MARKER" 2>/dev/null)"
  case "$_marker_ts" in ''|*[!0-9]*) _marker_ts=0 ;; esac
  _now_ts="$(date +%s 2>/dev/null || echo 0)"
  if [ $((_now_ts - _marker_ts)) -lt 86400 ] 2>/dev/null; then
    asb_log "recovery: marker present (age=$((_now_ts - _marker_ts))s), watchdog dormant"
    exit 0
  else
    asb_log "recovery: marker stale (>24h), clearing and resuming watchdog"
    rm -f "$ASB_RECOVERY_DISABLED_MARKER" 2>/dev/null
    _recovery_count=0
    _recovery_window_start=0
    asb_recovery_save_state
  fi
fi

# --once: run a single pass and exit.
#
# The governor drove this from its own loop until fix144 - which could never catch its own
# death, and the spawned copy exited on the first line (ASB_GOV_ENABLED is a service.sh
# variable, not in the governor's environment). service.sh's housekeeping loop now checks the
# governor's pid itself and restarts a dead one.
# The self-looping form is kept for the case where the governor is not running, which is
# exactly when a watchdog matters most.
ASB_WD_ONCE=0
case "$1" in --once) ASB_WD_ONCE=1 ;; esac

while true; do
  # 5 minutes with the screen on, 30 with it off.
  #
  # This is a liveness check on a governor that does not die - it exists for the rare case
  # when it does. Running it every 5 minutes through the night costs 12 wakeups an hour to
  # confirm something that was already true, on a phone whose whole point right now is to
  # stay asleep. If the governor dies while the screen is off, nothing observable happens
  # until the user picks the phone up, and a 30-minute detection window is invisible there.
  #
  # ASB_WD_ONCE still bypasses the wait entirely, so the contract tests are unaffected.
  if [ "$ASB_WD_ONCE" != "1" ]; then
    case "$(dumpsys deviceidle get screen 2>/dev/null)" in
      # sleep counts only awake time and never wakes the phone, so a long screen-off
      # sleep saved nothing - it only meant that a governor that died overnight could go
      # unnoticed for up to 30 min of use after the user picked the phone up.
      false|Asleep) sleep 600 ;;
      *)            sleep 300 ;;
    esac
  fi

  if ! asb_governor_running; then
    asb_recovery_acquire_lock || {
      asb_log "recovery: lock contention, deferring"
      continue
    }
    ASB_FAIL_COUNT=$((ASB_FAIL_COUNT + 1))
    asb_recovery_record "governor_died"

    if [ "$_recovery_count" -ge "$ASB_L3_THRESHOLD" ] 2>/dev/null; then
      asb_recovery_level3_safe_mode
      asb_recovery_release_lock
      exit 0
    fi

    if [ "$_recovery_count" -ge "$ASB_L2_THRESHOLD" ] 2>/dev/null; then
      asb_recovery_level2_apply
    fi

    asb_governor_start || {
      asb_log "recovery: governor restart failed, level=2 fallback"
      asb_recovery_level2_apply
      asb_recovery_release_lock
      if [ "$_recovery_count" -ge "$ASB_L3_THRESHOLD" ] 2>/dev/null; then
        asb_recovery_level3_safe_mode
        exit 0
      fi
      continue
    }
    asb_recovery_release_lock
    continue
  fi

  ASB_FAIL_COUNT=0
  _state_age=0
  if [ -f /dev/.asb/state ]; then
    _state_mtime="$(stat -c %Y /dev/.asb/state 2>/dev/null || echo 0)"
    _now_ts="$(date +%s 2>/dev/null || echo 0)"
    _state_age=$((_now_ts - _state_mtime))
    # Dated in the future: the wall clock was set back after the last write. The age would stay
    # negative for the length of the step and hide a hung governor. Date the file now, once - a
    # live governor rewrites it within a minute, a hung one lets it age as usual.
    if [ "$_state_age" -lt -5 ] 2>/dev/null; then
      touch -c /dev/.asb/state 2>/dev/null
      _state_age=0
    fi
  fi
  if [ "$_state_age" -gt 240 ] 2>/dev/null; then
    asb_recovery_acquire_lock || {
      asb_log "recovery: stale state but lock contention, deferring"
      continue
    }
    asb_recovery_record "state_stale_${_state_age}s"

    if [ "$_recovery_count" -ge "$ASB_L3_THRESHOLD" ] 2>/dev/null; then
      asb_recovery_level3_safe_mode
      asb_recovery_release_lock
      exit 0
    fi

    if [ "$_recovery_count" -ge "$ASB_L2_THRESHOLD" ] 2>/dev/null; then
      asb_recovery_level2_apply
    fi

    _gpid="$(cat /dev/.asb/governor.pid 2>/dev/null)"
    [ -n "$_gpid" ] && kill "$_gpid" 2>/dev/null
    sleep 1
    asb_governor_start || {
      asb_log "recovery: stale-state restart failed, level=2 fallback"
      asb_recovery_level2_apply
      asb_recovery_release_lock
      continue
    }
    asb_recovery_release_lock
  fi
  asb_drift_check "$ASB_PROFILE" 2>/dev/null
  [ "$ASB_WD_ONCE" = "1" ] && break
done
