#!/system/bin/sh
# asb_system_tweaks.sh - small system-behaviour settings that belong to the user.
#
# Both of these were already being set unconditionally somewhere in service.sh. Turning
# them into settings is not new capability - it is admitting that the module had an
# opinion the user never agreed to, and letting them disagree.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
# `settings` through the fallback wrapper: on some OnePlus builds the cmd bridge answers
# "Failure calling service settings: Failed transaction" while exiting 0, and a script run
# as its own process does not inherit the wrapper from service.sh.
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
CONF="$MODDIR/config/governor.conf"
[ -f "$CONF" ] || exit 0
[ -r "$MODDIR/runtime/asb_baseline.sh" ] && . "$MODDIR/runtime/asb_baseline.sh"

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]'
}
_put() {
  # asb_settings_put records the original before the first write, which is what makes
  # "stock" recoverable at all. Fall back to a plain write if the baseline helper is not
  # loaded, rather than silently doing nothing.
  if command -v asb_settings_put >/dev/null 2>&1; then
    asb_settings_put "$1" "$2" "$3"
  else
    settings put "$1" "$2" "$3" >/dev/null 2>&1 || true
  fi
}

_changed=""

_kc_helper="$MODDIR/runtime/asb_kernel_controls.sh"
if [ -f "$_kc_helper" ]; then
  # Smart owns MGLRU only for the explicit smart value. A manual on/off/stock choice
  # must still reach the bounded helper in the Smart profile: saving a toggle while
  # silently dropping it from this list made the UI and the live kernel disagree.
  case "$(_cfg mglru_mode):$(cat "$MODDIR/current_profile" 2>/dev/null | tr -d ' \t\r\n')" in
    smart:smart) _kc_keys="io_scheduler kernel_timer_migration kernel_sched_nr_migrate kernel_sched_stats kernel_mglru_min_ttl kernel_sched_autogroup kernel_sched_child_runs_first kernel_hrtimer_migration kernel_lpm_prediction kernel_usb_autosuspend kernel_rt_boost kernel_bore kernel_fair" ;;
    *) _kc_keys="mglru_mode io_scheduler kernel_timer_migration kernel_sched_nr_migrate kernel_sched_stats kernel_mglru_min_ttl kernel_sched_autogroup kernel_sched_child_runs_first kernel_hrtimer_migration kernel_lpm_prediction kernel_usb_autosuspend kernel_rt_boost kernel_bore kernel_fair" ;;
  esac
  for _kc_key in $_kc_keys; do
    MODDIR="$MODDIR" ASB_CONF="$CONF" sh "$_kc_helper" apply "$_kc_key" >/dev/null 2>&1 || true
  done
  _changed="${_changed}kernel_controls=processed "
fi

# scheduler statistics are owned by asb_kernel_controls.sh above, together with the other
# bounded kernel controls. That owner captures/restores the baseline and verifies readback.

# --- phantom process monitor ---------------------------------------------------------
case "$(_cfg phantom_procs)" in
  relaxed)
    _put global settings_enable_monitor_phantom_procs false
    _changed="${_changed}phantom=relaxed "
    ;;
  strict)
    _put global settings_enable_monitor_phantom_procs true
    _changed="${_changed}phantom=strict "
    ;;
  *)
    # stock means "put it back", not "walk away".
    #
    # Leaving the value alone made the setting one-way: strict -> stock reported stock in
    # the UI while phantom-process monitoring stayed off, because ASB had turned it off
    # and then declined to undo that. The user cannot restore it themselves - the key is
    # not in any settings screen.
    #
    # asb_settings_put recorded the original before the first write, so it is there to be
    # restored. When no record exists ASB never wrote the key, and leaving it is correct.
    #
    # The record is in baseline.txt ("settings|global|<key>|<value>"), which is where
    # asb_settings_put writes it. This branch used to read profile_runtime_baseline.v1 -
    # a different file, written only during profile transactions and cleared on a Stock
    # transition - so it never found the value and strict -> stock was still one-way.
    _pp_bl="${ASB_BASELINE:-/data/adb/asb/baseline.txt}"
    _pp_line="$(grep -m1 '^settings|global|settings_enable_monitor_phantom_procs|' "$_pp_bl" 2>/dev/null)"
    if [ -n "$_pp_line" ]; then
      _pp_orig="${_pp_line#settings\|global\|settings_enable_monitor_phantom_procs\|}"
      if [ -n "$_pp_orig" ]; then
        settings put global settings_enable_monitor_phantom_procs "$_pp_orig" >/dev/null 2>&1 \
          && _changed="${_changed}phantom=stock(restored) "
      else
        # Unset before ASB: absent is the ROM's own default, a stored value is not.
        settings delete global settings_enable_monitor_phantom_procs >/dev/null 2>&1 \
          && _changed="${_changed}phantom=stock(cleared) "
      fi
    elif [ -f "${ASB_PROFILE_BASELINE:-/data/adb/asb/profile_runtime_baseline.v1}" ]; then
      _pp_orig="$(grep -m1 '^setting|global:settings_enable_monitor_phantom_procs|' \
                  "${ASB_PROFILE_BASELINE:-/data/adb/asb/profile_runtime_baseline.v1}" \
                  2>/dev/null | cut -d'|' -f3)"
      if [ -n "$_pp_orig" ]; then
        settings put global settings_enable_monitor_phantom_procs "$_pp_orig" >/dev/null 2>&1 \
          && _changed="${_changed}phantom=stock(restored) "
      fi
    fi
    ;;
esac

# --- cached apps freezer (experimental, opt-in) ---------------------------------------
# Android's own freezer (CachedAppOptimizer) suspends an app with the cgroup freezer once it
# drops into the cached state, so a cached app burns no CPU and takes no wakeups until it is
# opened again. Settings.Global cached_apps_freezer = enabled | disabled | device_default;
# Android reads it at boot, so a change needs a reboot. Most Android 12+ ROMs already enable
# it by default and "on" changes nothing there; it matters on builds that ship it off.
# Experimental: an app that does real work while cached (rare, but exists) only resumes
# when opened, and on ROMs with their own freezer the two can overlap.
case "$(_cfg app_freezer)" in
  on)
    _put global cached_apps_freezer enabled
    _changed="${_changed}freezer=on "
    ;;
  off)
    _put global cached_apps_freezer disabled
    _changed="${_changed}freezer=off "
    ;;
  *)
    # stock = put back what was there before ASB's first write; no record = never touched.
    if command -v asb_baseline_restore_setting >/dev/null 2>&1 \
       && asb_baseline_restore_setting global cached_apps_freezer; then
      _changed="${_changed}freezer=stock(restored) "
    fi
    ;;
esac

# Lock screen shortcuts were here and are gone: the keys they wrote
# (lockscreen_left_button_enabled / _right_button_enabled) are AOSP/Pixel settings that
# OxygenOS does not read. Verified by screenshot - the tweak was on and both shortcuts
# were still on the lock screen. A setting that cannot work is worse than a missing one.

[ -n "$_changed" ] && echo "system tweaks: $_changed"
exit 0
