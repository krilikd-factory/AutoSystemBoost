#!/system/bin/sh
# Settings wrapper: falls back to the content provider where the `settings` command
# cannot reach the service. On a OnePlus 15R every call returned "Failure calling
# service settings" while exiting 0, so writes looked successful and reads returned the
# error text as a value - this makes those calls work without changing any of them.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh"

if [ ! -f /data/adb/asb/debug ] && [ "$(getprop persist.asb.debug 2>/dev/null)" != "1" ]; then
  exec >/dev/null 2>&1
fi
MODID="AutoSystemBoost"
MODDIR="${0%/*}"
asb_resolve_moddir() {
  for _d in     "$MODDIR"     "/data/adb/modules/$MODID"     "/data/adb/modules_update/$MODID"     "/data/adb/modules/${MODID}_TMP"     "/data/adb/modules_update/${MODID}_TMP"
  do
    [ -n "$_d" ] || continue
    [ -f "$_d/module.prop" ] && { echo "$_d"; return 0; }
  done
  echo "/data/adb/modules/$MODID"
}
MODDIR="$(asb_resolve_moddir)"

# Unified passive lifecycle evidence: release and testN record the same short boot markers.
ASB_TIMELINE_ENABLED=1
asb_timeline_mark() {
  [ -f "$MODDIR/runtime/asb_boot_timeline.sh" ] || return 0
  ASB_BOOT_TIMELINE_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_boot_timeline.sh" mark "$1" >/dev/null 2>&1 || true
}
asb_timeline_mark service_enter

mkdir -p /data/adb/asb 2>/dev/null
for _legacy_pair in \
    "asb_active_profile:active_profile" \
    "asb_baseline.txt:baseline.txt" \
    "asb_profile_switches.log:profile_switches.log" \
    "asb_user_config:user_config" \
    "asb_vendor_boot_counter:vendor_boot_counter" \
    "asb_vendor_mounts.log:vendor_mounts.log" \
    "asb_vendor_overlay_active:vendor_overlay_active" \
    "asb_recovery_disabled:recovery_disabled" \
    "asb_recovery_lock:recovery_lock" \
    "asb_debug:debug"; do
  _old="${_legacy_pair%:*}"
  _new="${_legacy_pair#*:}"
  if [ -e "/data/adb/$_old" ] && [ ! -e "/data/adb/asb/$_new" ]; then
    mv "/data/adb/$_old" "/data/adb/asb/$_new" 2>/dev/null || true
  elif [ -e "/data/adb/$_old" ]; then
    rm -f "/data/adb/$_old" 2>/dev/null || true
  fi
done

# ── V56 learning-reset boot sweep ──────────────────────────────────────────── Must run BEFORE
# asb_utils.sh is sourced below (sourcing it auto-starts the governor), i.e.
if [ -f /data/adb/asb/learning_reset_pending ]; then
  rm -f /data/adb/asb/buckets.bin /data/adb/asb/buckets.bin.bak /data/adb/asb/learn.bin \
        /data/adb/asb/pstats_balanced.json /data/adb/asb/pstats_battery.json \
        /data/adb/asb/smart_appheat.bin /data/adb/asb/auto_battery_state \
        /data/adb/asb/session_history.jsonl \
        /data/adb/asb/session_history_migrated_v47 2>/dev/null
  rm -f /data/adb/asb/learning_reset_pending 2>/dev/null
  true > /data/adb/asb/v56_resurrect_sweep_done 2>/dev/null
elif [ -f /data/adb/asb/v56_learning_reset_done ] && [ ! -f /data/adb/asb/v56_resurrect_sweep_done ]; then
  rm -f /data/adb/asb/buckets.bin /data/adb/asb/buckets.bin.bak \
        /data/adb/asb/pstats_balanced.json /data/adb/asb/pstats_battery.json \
        /data/adb/asb/smart_appheat.bin /data/adb/asb/auto_battery_state 2>/dev/null
  true > /data/adb/asb/v56_resurrect_sweep_done 2>/dev/null
fi

# Explicit kernel wakeup-source policy: one boot-time apply, no worker. Safe mode
# always returns the kernel list to empty; an unsupported kernel reports not_exposed.
if [ -f "$MODDIR/runtime/asb_wakeup_blocker.sh" ]; then
  if [ -f /dev/.asb/safe_mode ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakeup_blocker.sh" clear >/dev/null 2>&1 || true
  else
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakeup_blocker.sh" apply >/dev/null 2>&1 || true
  fi
fi

# Plan S1: own Settings tweaks. A tripped boot fuse (post-fs-data counted a second start without
# a finished boot) or Safe mode gives every original back as soon as Settings answer, before
# anything else touches them; otherwise the list is applied again. Bounded wait, no worker.
if [ -f "$MODDIR/runtime/asb_own_tweaks.sh" ] && { [ -s /data/adb/asb/own_tweaks/list.tsv ] || [ -s /data/adb/asb/own_tweaks/ledger.tsv ]; }; then
  (
    [ -r "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
    _ot_t=0
    while [ "$_ot_t" -lt 180 ] && ! asb_set_ok >/dev/null 2>&1; do sleep 5; _ot_t=$((_ot_t + 5)); done
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_own_tweaks.sh" boot >/dev/null 2>&1
  ) &
fi

# Build capability-derived policy before asb_utils.sh starts the native governor.  These
# probes are read-only and bounded; a failed probe leaves the derived manifest inactive.
[ -f "$MODDIR/tools/asb_discover.sh" ] && sh "$MODDIR/tools/asb_discover.sh" >/dev/null 2>&1
[ -f "$MODDIR/tools/asb_synthesize_bounds.sh" ] && sh "$MODDIR/tools/asb_synthesize_bounds.sh" >/dev/null 2>&1
[ -f "$MODDIR/runtime/asb_active_efficiency_envelope.sh" ] && \
  sh "$MODDIR/runtime/asb_active_efficiency_envelope.sh" >/dev/null 2>&1

# Non-Stock profiles previously started the native governor while Android was still bringing
# up system services.  Stock is fast precisely because it does not keep that writer/metrics
# loop alive during startup.  Source the helpers now, but defer the actual process until
# boot_completed below; profile state is already persisted in current_profile.
ASB_DEFER_GOVERNOR_START=1
[ -r "$MODDIR/runtime/asb_utils.sh" ]   && . "$MODDIR/runtime/asb_utils.sh"
[ -r "$MODDIR/runtime/asb_arbiter.sh" ] && . "$MODDIR/runtime/asb_arbiter.sh"
[ -r "$MODDIR/runtime/profile_core.sh" ] && . "$MODDIR/runtime/profile_core.sh"
[ -r "$MODDIR/runtime/asb_baseline.sh" ] && . "$MODDIR/runtime/asb_baseline.sh"
[ -r "$MODDIR/runtime/asb_device_tier.sh" ] && . "$MODDIR/runtime/asb_device_tier.sh"
ASB_STATE_LOG="/dev/.asb_profile_state/runtime_apply.log"
asb_log(){ echo "[$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || echo now)] $*" >> "$ASB_STATE_LOG" 2>/dev/null || true; }
# The two tmpfs logs are capped within a boot (head and tail kept, see asb_log_cap.sh); the
# check rides the half-hour step of the five-minute pass below.
[ -r "$MODDIR/runtime/asb_log_cap.sh" ] && . "$MODDIR/runtime/asb_log_cap.sh"

# Keep an append-only log from growing for the life of the install.
# The governor's own persist log already rotates in C; the shell-side ones never did, and
# profile_switches alone gets a line per switch - field logs show four an hour, which is tens
# of thousands of lines a year that nobody will ever read past the last few dozen.
asb_trim_log() {
  _tl_f="$1"; _tl_max="${2:-65536}"
  [ -f "$_tl_f" ] || return 0
  _tl_sz="$(wc -c < "$_tl_f" 2>/dev/null)"
  case "$_tl_sz" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_tl_sz" -le "$_tl_max" ] && return 0
  tail -n 200 "$_tl_f" > "${_tl_f}.trim" 2>/dev/null &&     mv -f "${_tl_f}.trim" "$_tl_f" 2>/dev/null
  rm -f "${_tl_f}.trim" 2>/dev/null
}
for _tl in vendor_mounts.log ram_expand.log profile_switches.log; do
  asb_trim_log "/data/adb/asb/$_tl"
done

# Apply optional vendor/system properties only after the active feature set and
# the exact build fingerprint have been validated. Module-level system.prop is
# intentionally blank in this build, so no property can bypass this gate early.
if [ -r "$MODDIR/runtime/asb_apply_managed_props.sh" ]; then
  sh "$MODDIR/runtime/asb_apply_managed_props.sh" >/dev/null 2>&1 || \
    asb_log "managed_props: helper execution failed"
fi

# active_profile lives in /data/adb/asb, which survives module removal - so this restore
# put a profile back on a phone where the user had just installed clean and chosen
# nothing. It is meant to survive a REBOOT, not an uninstall, and the marker below tells
# the two apart: install.sh writes it when it deliberately leaves no profile selected.
if [ -r /data/adb/asb/active_profile ] && [ ! -f /data/adb/asb/no_profile_chosen ]; then
  _saved_profile="$(cat /data/adb/asb/active_profile 2>/dev/null)"
  case "$_saved_profile" in
    stock|battery|balanced|performance|smart)
      _current_profile="$(cat "$MODDIR/current_profile" 2>/dev/null)"
      if [ "$_saved_profile" != "$_current_profile" ]; then
        echo "$_saved_profile" > "$MODDIR/current_profile" 2>/dev/null
        asb_log "profile restored from active_profile: $_current_profile -> $_saved_profile"
      fi
      ;;
  esac
fi

# Smart Mode default-on for fresh installs; preserve previous behaviour for upgrades.
mkdir -p /data/adb/asb 2>/dev/null
if [ ! -f /data/adb/asb/smart_mode_enabled ]; then
  _prior_signs=0
  [ -r /data/adb/asb/active_profile ] && _prior_signs=1
  [ -r /data/adb/asb/user_config ] && _prior_signs=1
  [ -d /data/adb/asb/learn ] && _prior_signs=1
  [ -r /data/adb/asb/pstats_battery.json ] && _prior_signs=1
  [ -r /data/adb/asb/pstats_balanced.json ] && _prior_signs=1
  if [ "$_prior_signs" = "1" ]; then
    echo "0" > /data/adb/asb/smart_mode_enabled 2>/dev/null
    _cur_prof="$(cat "$MODDIR/current_profile" 2>/dev/null)"
    [ -z "$_cur_prof" ] && _cur_prof=balanced
    echo "$_cur_prof" > /data/adb/asb/smart_prev_profile 2>/dev/null
    asb_log "smart_migration: existing user state detected, smart_mode=off, prev_profile=$_cur_prof"
  else
    # Smart is available, not applied. Writing current_profile here was the last place
    # that chose for the user - the WebUI said "not selected" while this had already
    # picked smart and the module card showed a profile. The learner still starts, so
    # tapping Smart later has history behind it.
    echo "1" > /data/adb/asb/smart_mode_enabled 2>/dev/null
    echo "balanced" > /data/adb/asb/smart_prev_profile 2>/dev/null
    asb_log "smart_migration: fresh install, smart_mode=on, no profile applied yet"
  fi
fi

asb_load_profile
asb_timeline_mark service_profile_loaded
if [ "${ASB_STOCK_PROFILE:-0}" = "1" ]; then
  command -v asb_stock_enter >/dev/null 2>&1 && asb_stock_enter
fi

rm -f /data/adb/asb/v45_cleanup_done /data/adb/asb/v46_athena_cleanup_done /data/adb/asb/session_history_migrated_v47 2>/dev/null

# Undo the task-snapshot properties earlier builds set.
#
# persist.* properties are written into the device's own property store, so simply
# removing them from system.prop stops us SETTING them but leaves the value already on
# disk. Anyone who ran an earlier build still has task snapshots off - and therefore still
# has no Cards/Simple selector in Recent Tasks Manager - until they are actively cleared.
# resetprop --delete puts the property back to whatever the ROM decides, which is what a
# device without this module has.
# Clear a persisted anim_level that earlier builds wrote.
#
# The rule that set persist.sys.oplus.anim_level=0 whenever blur was off is gone from both
# the installer and the runtime script - but that only stops us WRITING it. The property
# already lives in the device's own store on anyone who ran an earlier build, and it keeps
# Recents flat there forever. Removing the line from system.prop cannot undo a value that
# is no longer coming from system.prop.
#
# Only cleared when the user has NOT asked for flat effects: an explicit choice stays.
# Checked EVERY boot, not once.
#
# This used to be guarded by a marker file that was written whether or not anything was
# actually cleaned. Someone whose first boot had "flat" set got the marker and no cleanup -
# correct at that moment - and then switching to normal later could never clear the
# property, because the marker said the job was done. The condition it depends on is a
# setting the user can change at any time, so the check has to run at any time too.
#
# It is cheap: one getprop, and it only acts when the value is actually 0 and the user has
# not asked for flat.
# Non-reference devices are moved off "flat" once.
#
# The option is no longer offered to them in the WebUI, because there the setting removes
# the Cards/Simple selector from Recent Tasks Manager and only OP15 puts the property back
# on its own. Hiding the button is not enough for someone who already chose it: the value
# stays in the config, the card shows a state its own control can no longer reach, and the
# selector stays gone. Migrate it, say so in the log, and let the cleanup below clear the
# property on the same boot.
if [ "$(cat "$MODDIR/overlay_device_class" 2>/dev/null)" = "generic" ]; then
  case "$(grep -E '^[[:space:]]*ui_effects_level=' "$MODDIR/config/governor.conf" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r')" in
    flat|0)
      sed -i 's|^[[:space:]]*ui_effects_level=.*|ui_effects_level=stock|' \
        "$MODDIR/config/governor.conf" 2>/dev/null
      asb_log "ui_effects_level: flat is not offered on this model - moved to stock, Recents selector returns after a reboot"
      ;;
  esac
fi

_al_ue="$(grep -E '^[[:space:]]*ui_effects_level=' "$MODDIR/config/governor.conf" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r')"
case "$_al_ue" in
  flat|0) : ;;
  *)
    if [ "$(getprop persist.sys.oplus.anim_level 2>/dev/null)" = "0" ]; then
      resetprop --delete persist.sys.oplus.anim_level >/dev/null 2>&1
      asb_log "anim_level cleared - Recents cards and the Cards/Simple selector return after a reboot"
    fi
    ;;
esac

if [ ! -f /data/adb/asb/tasksnap_restored ]; then
  _ts_any=0
  for _tsp in persist.enable_task_snapshots \
              persist.vendor.enable_task_snapshots \
              persist.tasksnapshot.starting_window_enable \
              persist.vendor.tasksnapshot.starting_window_enable; do
    case "$(getprop "$_tsp" 2>/dev/null)" in
      false|0)
        resetprop --delete "$_tsp" >/dev/null 2>&1 && _ts_any=1
        ;;
    esac
  done
  mkdir -p /data/adb/asb 2>/dev/null
  touch /data/adb/asb/tasksnap_restored 2>/dev/null
  [ "$_ts_any" = "1" ] && \
    asb_log "task snapshots restored - Recents card previews and the Cards/Simple selector come back after a reboot"
fi

if [ ! -f /data/adb/asb/stale_props_cleaned ]; then
  # Remove props an OLDER ASB set - and only those.
  #
  # This used to delete every listed prop that existed, without asking who put it there.
  # On a device where the vendor sets persist.sys.oplus.athena.* natively that meant ASB
  # quietly wiping OEM configuration for the background process manager, which is exactly the
  # kind of thing that gets reported as "the module disables Athena".
  #
  # baseline.txt records "prop|<name>|<original>" for everything ASB has ever set.
  # No record at all means we never touched it - leave it alone.
  _asb_bl="/data/adb/asb/baseline.txt"
  for _stale_p in \
      persist.sys.oplus.athena.reclaim_enable \
      persist.sys.oplus.athena.force_kill \
      persist.sys.oplus.athena.limit_count \
      persist.sys.oplus.deepthinker.reclaim_hint \
      ro.audio.audiozoom \
      persist.bluetooth.spatial_audio_support; do
    [ -n "$(getprop "$_stale_p" 2>/dev/null)" ] || continue
    _stale_rec="$(grep -m1 "^prop|${_stale_p}|" "$_asb_bl" 2>/dev/null)"
    [ -n "$_stale_rec" ] || continue                 # not ours - do not touch
    _stale_orig="${_stale_rec#prop\|${_stale_p}\|}"
    if [ -n "$_stale_orig" ]; then
      resetprop "$_stale_p" "$_stale_orig" >/dev/null 2>&1 || true
    else
      resetprop --delete "$_stale_p" >/dev/null 2>&1 || true
    fi
  done
  touch /data/adb/asb/stale_props_cleaned 2>/dev/null
fi

# Athena: never disabled by this module, and say so when it is found disabled.
#
# A tester reported "61-debug-51 disables Athena" and had to re-enable it by hand.
# No current code path touches com.oplus.athena - it is not in _BG_TRIM_DISABLE and there is no
# pm record for it in baseline.txt - so a disabled Athena on a device running this build is
# left over from an older version that did disable it and never recorded the fact, which is why
# uninstall could not put it back either.
#
# Re-enabling it automatically would be the wrong call: the XDA thread that circulates with
# this package recommends removing it, so some people disable it deliberately, and silently
# undoing a user's own decision is worse than leaving it.
# Backgrounded: this waits on PackageManager, and boot waits on it.
#
# `pm list packages` blocks until PackageManager is up, which on a cold boot is one of
# the last services to arrive. Running it inline in service.sh holds the whole module
# start behind it, and users report the phone taking noticeably longer to boot with
# the module installed than without.
#
# Nothing here needs to happen early, or at all, for the module to work: it writes two
# log lines about a package ASB never touches, once per install. Deferring it costs
# nothing and gives the boot back.
(
  if [ ! -f /data/adb/asb/athena_state_checked ]; then
    if pm list packages -d 2>/dev/null | grep -q '^package:com.oplus.athena$'; then
      if ! grep -q "^pm|com.oplus.athena|" /data/adb/asb/baseline.txt 2>/dev/null; then
        asb_log "athena: com.oplus.athena is DISABLED and ASB has no record of doing it (legacy build?)."
        asb_log "athena: ASB never disables it. To restore: pm enable com.oplus.athena"
      fi
    fi
    touch /data/adb/asb/athena_state_checked 2>/dev/null
  fi
) &

# Reset vm.oom_kill_allocating_task to kernel default (0) at every boot.
if [ -w /proc/sys/vm/oom_kill_allocating_task ]; then
  echo 0 > /proc/sys/vm/oom_kill_allocating_task 2>/dev/null || true
fi

command -v asb_update_desc >/dev/null 2>&1 && asb_update_desc 2>/dev/null
# Snapshot the profile next to the description update: both run whenever the active
# profile is settled, and the backup is what an install after a manual uninstall reads.
command -v asb_backup_profile >/dev/null 2>&1 && asb_backup_profile 2>/dev/null

asb_migrate_governor_conf() {
  # Schema 20 makes the duplicate-key safety migration and the new independent
  # radio_policy_enable=0 default run once for existing installs. Historical shell
  # readers used the first key, so migration keeps the first occurrence rather than
  # silently changing the user's intent.
  local _expected_schema=20
  local _conf_dir="$MODDIR/config"
  local _user_conf="$_conf_dir/governor.conf"
  local _shipped_conf="$_conf_dir/governor.conf.shipped"
  local _schema_marker="$_conf_dir/.schema_version"

  [ -f "$_user_conf" ] || return 0

  local _current_schema=0
  if [ -f "$_schema_marker" ]; then
    _current_schema="$(cat "$_schema_marker" 2>/dev/null || echo 0)"
    case "$_current_schema" in
      ''|*[!0-9]*) _current_schema=0 ;;
    esac
  fi

  if [ "$_current_schema" -ge "$_expected_schema" ]; then
    asb_log "config_migrate: schema=$_current_schema already current, skipping"
    return 0
  fi

  asb_log "config_migrate: schema=$_current_schema -> $_expected_schema, additive merge"

  if [ ! -f "$_shipped_conf" ]; then
    asb_log "config_migrate: WARN no governor.conf.shipped found, leaving existing config"
    echo "$_expected_schema" > "$_schema_marker" 2>/dev/null
    chmod 644 "$_schema_marker" 2>/dev/null || true
    return 0
  fi

  local _ts="$(date +%Y%m%d-%H%M%S 2>/dev/null || echo manual)"
  local _backup="$_user_conf.bak.schema${_current_schema}.${_ts}"
  if ! cp "$_user_conf" "$_backup" 2>/dev/null; then
    asb_log "config_migrate: WARN could not create backup at $_backup, aborting"
    return 1
  fi

  # Collapse historical duplicates before additive merge. The native daemon now
  # rejects duplicates because they previously made shell/native policies diverge.
  local _dedupe="$_user_conf.dedupe.$$"
  if ! awk '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    { p=index($0,"="); if (!p) next; k=substr($0,1,p-1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k); if (++seen[k] > 1) bad=1 }
    END { exit bad ? 1 : 0 }
  ' "$_user_conf"; then
    awk '
      /^[[:space:]]*#/ || /^[[:space:]]*$/ { print; next }
      { p=index($0,"="); if (!p) { print; next }; k=substr($0,1,p-1); probe=k; gsub(/^[[:space:]]+|[[:space:]]+$/, "", probe); if (!seen[probe]++) print }
    ' "$_user_conf" > "$_dedupe" 2>/dev/null || { rm -f "$_dedupe"; return 1; }
    if mv -f "$_dedupe" "$_user_conf" 2>/dev/null; then
      asb_log "config_migrate: removed duplicate keys, preserved first historical values (backup: $_backup)"
    else
      rm -f "$_dedupe" 2>/dev/null
      asb_log "config_migrate: WARN duplicate cleanup failed, original preserved"
      return 1
    fi
  fi

  local _added=0 _kept=0
  local _tmp="$_user_conf.merge.$$"
  cp "$_user_conf" "$_tmp" 2>/dev/null || { rm -f "$_tmp"; return 1; }

  local _line _k
  while IFS= read -r _line || [ -n "$_line" ]; do
    case "$_line" in
      ''|\#*) continue ;;
      *=*) _k="${_line%%=*}" ;;
      *) continue ;;
    esac
    if grep -q "^[[:space:]]*${_k}=" "$_tmp" 2>/dev/null; then
      _kept=$((_kept + 1))
    else
      printf '%s\n' "$_line" >> "$_tmp"
      _added=$((_added + 1))
    fi
  done < "$_shipped_conf"

  if mv "$_tmp" "$_user_conf" 2>/dev/null; then
    chmod 644 "$_user_conf" 2>/dev/null || true
    asb_log "config_migrate: kept $_kept user values, added $_added new keys (backup: $_backup)"
  else
    rm -f "$_tmp" 2>/dev/null
    asb_log "config_migrate: WARN merge write failed, original preserved"
    return 1
  fi

  echo "$_expected_schema" > "$_schema_marker" 2>/dev/null
  chmod 644 "$_schema_marker" 2>/dev/null || true

  asb_log "config_migrate: complete, schema=$_expected_schema"
}
asb_migrate_governor_conf

# Normally done in post-fs-data already; still here when the config was locked that early.
if [ -f /data/adb/asb/update_base.conf ] && [ -f "$MODDIR/runtime/asb_update_apply.sh" ]; then
  asb_log "update: $(sh "$MODDIR/runtime/asb_update_apply.sh" boot-carry last 2>/dev/null)"
fi

# Config guard (V66 test39): a governor.conf back at the shipped defaults while the durable
# snapshot or the last pre-update backup still holds the user's choices is a reset nobody
# asked for - restore it before the governor reads it. A WebUI "reset all" marks itself and
# is never undone. See runtime/asb_config_guard.sh.
if [ -f "$MODDIR/runtime/asb_config_guard.sh" ]; then
  _cg_out="$(ASB_GUARD_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_config_guard.sh" check 2>/dev/null)"
  case "$_cg_out" in restored=*) asb_log "config_guard: $_cg_out" ;; esac
  unset _cg_out
fi

# test38: Performance moved from the coolest thermal band (48/42, hot guard 58) to the generic
# one (65/52, hot guard 68 = sustained_temp_ceiling). The installer takes these internal keys
# from the shipped config, but a restored backup or an imported config brings the old preset
# back. Values still at the old preset move; anything else is a choice and stays. The pair
# moves only together: a new exit of 52 against a user's enter of, say, 50 would fail
# validation (exit must be below enter) and the governor would refuse the whole config.
# After the config guard, so a restore made by the guard is migrated on the same boot.
asb_migrate_perf_thermal() {
  local _c="${1:-$MODDIR/config/governor.conf}"
  [ -f "$_c" ] || return 0
  local _e _x _g _sed="" _what=""
  _e="$(sed -n 's/^[[:space:]]*perf_sustained_temp_enter=//p' "$_c" | head -n 1 | tr -d ' \r')"
  _x="$(sed -n 's/^[[:space:]]*perf_sustained_temp_exit=//p' "$_c" | head -n 1 | tr -d ' \r')"
  _g="$(sed -n 's/^[[:space:]]*perf_hot_guard_temp=//p' "$_c" | head -n 1 | tr -d ' \r')"
  if [ "$_e" = 48 ] && [ "$_x" = 42 ]; then
    _sed="s/^\([[:space:]]*perf_sustained_temp_enter=\).*/\165/;s/^\([[:space:]]*perf_sustained_temp_exit=\).*/\152/"
    _what="enter/exit 48/42 -> 65/52"
  fi
  if [ "$_g" = 58 ]; then
    _sed="${_sed:+$_sed;}s/^\([[:space:]]*perf_hot_guard_temp=\).*/\168/"
    _what="${_what:+$_what, }hot guard 58 -> 68"
  fi
  [ -n "$_sed" ] || return 0
  local _t="$_c.perfmig.$$"
  if sed "$_sed" "$_c" > "$_t" 2>/dev/null && [ -s "$_t" ] && mv -f "$_t" "$_c" 2>/dev/null; then
    chmod 644 "$_c" 2>/dev/null || true
    asb_log "config_migrate: Performance thermal preset $_what"
  else
    rm -f "$_t" 2>/dev/null
    asb_log "config_migrate: WARN Performance thermal band migration failed, config unchanged"
  fi
}
asb_migrate_perf_thermal

# Device facts, bounds and envelope were already refreshed synchronously above (test65: the
# second background run was a duplicate).
(
  # Retire the interactive prime ceilings from any bounds file written by an earlier build.
  if [ -f /data/adb/asb/device_bounds.env ] && \
     grep -qE '^(BALANCED|PERFORMANCE)_CPU_MAX_PRIME=' /data/adb/asb/device_bounds.env 2>/dev/null; then
    sed -i '/^BALANCED_CPU_MAX_PRIME=/d; /^PERFORMANCE_CPU_MAX_PRIME=/d' \
      /data/adb/asb/device_bounds.env 2>/dev/null
    asb_log "device_bounds: dropped retired interactive prime ceilings"
  fi
) &

# Undo a screen-off LTE preference left over from before a reboot.
#
# The allowed-network-types setting is stored by telephony and survives a restart, so a
# phone that rebooted while it was applied would come back without 5G, permanently. A
# saved mask on disk means exactly that: put it back once telephony is up. The phone
# service needs a few seconds after boot_completed to accept the command.
(
  [ -f /data/adb/asb/lte_screenoff.saved ] || exit 0
  until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 5; done
  sleep 20
  # test39: `boot`, not `restore` - a light-traffic record with "5G only when needed" on is kept
  # (the light watcher decides); every other record is given back as before.
  # A SIM still waiting for its PIN cannot be asked: the record stays and is looked at again,
  # once a minute for ten minutes at most; after that every screen-on tries the restore.
  # A record written meanwhile is this session's own and none of the boot's business.
  _lb=0; _lr="$(stat -c %Y:%i /data/adb/asb/lte_screenoff.saved 2>/dev/null)"
  while :; do
    _la="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lte_screenoff.sh" boot 2>/dev/null)"
    [ "$_la" = kept ] && {
      asb_log "lte_screenoff: boot kept LTE (light-traffic record, 5G only when needed is on)"
      exit 0
    }
    [ -f /data/adb/asb/lte_screenoff.saved ] || break
    _lb=$((_lb + 1)); [ "$_lb" -gt 10 ] && break
    sleep 60
    [ "$(stat -c %Y:%i /data/adb/asb/lte_screenoff.saved 2>/dev/null)" = "$_lr" ] || break
  done
  asb_log "lte_screenoff: boot restore $([ -f /data/adb/asb/lte_screenoff.saved ] && echo pending || echo done)"
) &

(
  until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 5
  done
  asb_feature_enabled SOTER_REPAIR || exit 0
  _soter_state="$(getprop init.svc.vendor.soter 2>/dev/null)"
  if [ -z "$_soter_state" ]; then
    asb_log "soter_repair: vendor.soter not declared on this device, skipping"
    exit 0
  fi
  _attempt=0
  _delays="1 5 30"
  for _d in $_delays; do
    _attempt=$((_attempt + 1))
    _state="$(getprop init.svc.vendor.soter 2>/dev/null)"
    if [ "$_state" = "running" ]; then
      asb_log "soter_repair: vendor.soter running, no action needed"
      break
    fi
    asb_log "soter_repair: attempt $_attempt — state=$_state, restarting"
    stop vendor.soter
    sleep 1
    start vendor.soter
    sleep "$_d"
    _state="$(getprop init.svc.vendor.soter 2>/dev/null)"
    if [ "$_state" = "running" ]; then
      asb_log "soter_repair: succeeded after attempt $_attempt"
      break
    fi
  done
  _final="$(getprop init.svc.vendor.soter 2>/dev/null)"
  [ "$_final" != "running" ] && asb_log "soter_repair: gave up after 3 attempts, final state=$_final"
) &

(
  [ -f /data/adb/asb/soter_fix/auto ] && [ -f "$MODDIR/runtime/asb_soter_fix.sh" ] || exit 0
  _sfo="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_soter_fix.sh" boot 2>/dev/null | sed -n 's/^soter|result|state=\([a-z_]*\)|.*/\1/p' | tail -n 1)"
  asb_log "soter_fix: boot repair ${_sfo:-no_result} - details in /data/adb/asb/soter_fix/log"
) &

(
  [ -f /data/adb/asb/camera_tools/webcam ] || [ -f /data/adb/asb/camera_tools/launch ] || exit 0
  [ -f "$MODDIR/runtime/asb_camera_tools.sh" ] || exit 0
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_camera_tools.sh" boot >/dev/null 2>&1
) &

(
  [ -f "$MODDIR/runtime/asb_module_desc.sh" ] || exit 0
  until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 5; done
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_module_desc.sh" settle >/dev/null 2>&1
  for _mdw in 300 900 1800; do
    sleep "$_mdw"
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_module_desc.sh" refresh >/dev/null 2>&1
  done
) &

(
  grep -q '^done_at=$' /data/adb/asb/battery_fix.last 2>/dev/null || exit 0
  until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 5; done
  sleep 90
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_battery_fix.sh" settle >/dev/null 2>&1
) &

(
  _t=0
  while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_t" -lt 180 ]; do
    sleep 5
    _t=$((_t + 5))
  done
  if [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]; then
    # Time the post-boot policy work.
    #
    # An audit argues the config reads - grep|head|sed|tr, five processes per key across
    # 29 call sites - are what makes the phone warm right after a reboot, and proposes a
    # cache in the atomic writer. The description is accurate; the conclusion is a guess.
    #
    # A cache there means new state in the one place we have already fixed a lock race and
    # a key-loss bug, so it needs a number behind it. If this block takes seconds, caching
    # is worth the risk; if it takes tens of milliseconds, it is not.
    _asb_boot_t0="$(date +%s%N 2>/dev/null || echo 0)"
    # The bundled DSP chain is selected by actual effect ABI and staged files. It must
    # remain available to supported devices even when no optional fingerprint pack exists;
    # otherwise overlay bind and attacher never run and the loudness slider has no effect.
    # The manifest carries camera binds too (retouch list / tone table), so an audio-off,
    # camera-on device must still reach the rebind - otherwise its /odm camera payload is
    # shadowed by the root manager's own /odm overlay mount that lands after post-fs-data.
    # Plan S1: this boot finished, so the own-tweaks boot fuse starts counting from zero again.
    [ -f "$MODDIR/runtime/asb_own_tweaks.sh" ] && sh "$MODDIR/runtime/asb_own_tweaks.sh" booted >/dev/null 2>&1
    # The boot finished, so the overlay boot fuse starts from zero whatever AUDIO/CAMERA say:
    # a stale count would tear out a VENDOR_OVERLAY-only overlay after good boots.
    echo 0 > /data/adb/asb/vendor_boot_counter 2>/dev/null
    if asb_feature_enabled AUDIO || asb_feature_enabled CAMERA; then
    # Re-apply the /odm runtime binds.
    # post-fs-data already tries this, but KernelSU mounts its own module overlay on /odm AFTER
    # post-fs-data runs, so that early bind gets shadowed and the framework still reads the
    # stock config (observed: the boot log said action=boot, yet grep asb
    # /odm/etc/audio_effects_config.xml stayed 0 until a manual mount --bind).
    # Each line is bound and then read back through init's namespace (asb_odm_rebind.sh):
    # "applied" used to mean "some mount returned 0", and a field diag showed it for a boot
    # in which neither camera file reached the camera. Exit 10 = an audio file changed.
    if [ -f /data/adb/asb/vendor_overlay_blocked ] && [ -r "$MODDIR/runtime/asb_overlay_guard.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_overlay_guard.sh" recover >/dev/null 2>&1 || true
    fi
    # Hi-Fi DAC mode (T42): its mixer copy is rebuilt from the live stock file here, before the
    # bind - nothing of ours is in front yet, so an OTA's new mixer is the base by itself.
    if asb_feature_enabled AUDIO && [ ! -f /data/adb/asb/vendor_overlay_blocked ] \
       && [ -r "$MODDIR/runtime/asb_dac_apply.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_dac_apply.sh" build >/dev/null 2>&1 || true
    fi
    if [ ! -f /data/adb/asb/vendor_overlay_blocked ] && [ -f /data/adb/asb/odm_bind_manifest.txt ] \
       && [ -r "$MODDIR/runtime/asb_odm_rebind.sh" ]; then
      ASB_ODM_RESTART_CAM=1 sh "$MODDIR/runtime/asb_odm_rebind.sh" apply >/dev/null 2>&1
      [ "$?" = 10 ] && { setprop ctl.restart audioserver 2>/dev/null || true; }
      # Crash fuse for the bound effects configs and the DAC mixer (see asb_odm_rebind.sh
      # effects-guard): three minutes of watching, a few pidof calls, then it exits.
      if grep -q 'audio_effects\|/odm_patched/dac/' /data/adb/asb/odm_bind_manifest.txt 2>/dev/null; then
        ( exec </dev/null >/dev/null 2>&1
          sleep 5
          sh "$MODDIR/runtime/asb_odm_rebind.sh" effects-guard
        ) &
      fi
      # Root-manager overlays can arrive after the first pass. Retry only effect configs,
      # and only before the existing crash guard has blocked DSP. Restart audioserver only
      # when the init-namespace readback proves an effect config actually changed.
      if grep -q 'audio_effects' /data/adb/asb/odm_bind_manifest.txt 2>/dev/null; then
        ( exec </dev/null >/dev/null 2>&1
          sleep 60
          if [ ! -f /data/adb/asb/vendor_overlay_blocked ] && [ ! -f /data/adb/asb/dsp_effects_blocked ]; then
            sh "$MODDIR/runtime/asb_odm_rebind.sh" apply effects
            if [ "$?" = 10 ]; then
              setprop ctl.restart audioserver 2>/dev/null || true
            fi
          fi
        ) &
      fi
      # A second camera-only pass a minute later: a layer the root manager adds at its own
      # boot-completed stage lands after us and can sit in front of the first bind. The pass
      # is a read-back per file when everything is already live, so it costs nothing then.
      if grep -q '/camera/' /data/adb/asb/odm_bind_manifest.txt 2>/dev/null; then
        ( exec </dev/null >/dev/null 2>&1
          sleep 60
          ASB_ODM_RESTART_CAM=1 sh "$MODDIR/runtime/asb_odm_rebind.sh" apply camera
        ) &
      fi
    fi
    # Close the boot-cost measurement started above.
    #
    # Printed once per boot. If this is seconds, the config-read cache an audit asks
    # for is worth its risk; if it is tens of milliseconds, it is not - and the number
    # settles that instead of a plausible-sounding argument.
    if [ "${_asb_boot_t0:-0}" != "0" ]; then
      _asb_boot_t1="$(date +%s%N 2>/dev/null || echo 0)"
      [ "$_asb_boot_t1" != "0" ] && \
        asb_log "boot: post-boot policy took $(awk -v a="$_asb_boot_t1" -v b="$_asb_boot_t0" 'BEGIN { printf "%d", (a - b) / 1000000 }') ms"
    fi
    # Launch the attacher daemon from OUR data dir (post-fs-data staged it there and made it
    # executable; the copy inside the module dir stays 0644 because the root manager resets
    # module file permissions after installation).
    # This is what actually makes the DSP audible on OxygenOS: the framework never applies the
    # config's <postprocess> section here - AudioPolicyEffects logs "no output processing
    # needed" even for the stock music_helper - so effects have to be created programmatically,
    # exactly like ViperFX and OPlus' own effect do.
    _att_bin="/data/adb/asb/asb_dsp_attach"
    if [ -f "$MODDIR/bin/asb_dsp_attach" ]; then
      mkdir -p /data/adb/asb 2>/dev/null
      # Refresh unconditionally. Copying only when the file was missing meant a rebuilt
      # daemon shipped in a module update never took effect - the stale binary from the
      # previous install stayed in /data/adb/asb and kept being launched.
      cp -f "$MODDIR/bin/asb_dsp_attach" "$_att_bin" 2>/dev/null
    fi
    # Where the daemon's stdout goes.
    #
    # It used to be an unconditional ">>" onto /data/adb/asb/dsp_attach.log, which is append
    # with no truncation and no rotation - so the file only ever grew, for the life of the
    # install.
    # In steady state the daemon is quiet, but it logs three lines for every audioserver
    # restart (camera, calls, BT connect - dozens a day), one per settings change, and, worst
    # of all, it keeps logging create failures roughly every five minutes forever on a device
    # where the effect never registered.
    #
    # Normal installs now discard it entirely - the daemon's state is visible on the action
    # screen and in asbdiag, so a permanent on-device log buys nothing.
    # It is kept only when debug is on, and even then truncated per boot rather than appended,
    # so it is bounded by one session instead of by the lifetime of the install.
    _att_log="/dev/null"
    if [ -f /data/adb/asb/debug ] || [ "$(getprop persist.asb.debug 2>/dev/null)" = "1" ]; then
      _att_log="/data/adb/asb/dsp_attach.log"
      true > "$_att_log" 2>/dev/null
    else
      # Reclaim whatever an earlier build left behind, on the first boot after updating.
      rm -f /data/adb/asb/dsp_attach.log 2>/dev/null
    fi

    if [ -f "$_att_bin" ]; then
      chmod 0755 "$_att_bin" 2>/dev/null
      pkill -f asb_dsp_attach 2>/dev/null
      sleep 1
      if [ -x "$_att_bin" ]; then
        nohup "$_att_bin" >> "$_att_log" 2>&1 &
        _att_how="direct"
      else
        # Last resort: hand the binary to the dynamic linker. That runs it without needing
        # the exec bit, covering a noexec mount or an SELinux label that forbids exec.
        nohup /system/bin/linker64 "$_att_bin" >> "$_att_log" 2>&1 &
        _att_how="linker64"
      fi
      echo "ts=$(date +%s) action=dsp_attach_started via=$_att_how" >> /data/adb/asb/vendor_mounts.log 2>/dev/null
      # Whether the audio HAL loaded the library this boot, and if not, what it logged
      # (fix145). PLQ110 on the fix139 aidl_v2 build: "library mapped into the audio HAL:
      # absent" where the previous build had loaded - and by the time asbdiag ran, the boot
      # log holding the dlopen error had rotated away. One look a minute in, kept in a small
      # file asbdiag prints; with the library mapped the file is removed and nothing is kept.
      ( exec </dev/null >/dev/null 2>&1
        sleep 45
        _dlc=/data/adb/asb/dsp_load_check.txt
        rm -f "$_dlc" 2>/dev/null
        [ -f /vendor/lib64/soundfx/libz_asbdsp.so ] || exit 0
        _dlp=""
        for _dlh in audiohalservice.qti android.hardware.audio.service android.hardware.audio.service_64 \
                    vendor.audio-hal vendor.audio-hal-aidl android.hardware.audio.service.qti; do
          _dlp="$(pidof "$_dlh" 2>/dev/null | awk '{print $1}')"
          [ -n "$_dlp" ] && break
        done
        [ -n "$_dlp" ] || exit 0
        grep -q 'asbdsp' "/proc/$_dlp/maps" 2>/dev/null && exit 0
        { echo "$(date '+%Y-%m-%d %H:%M:%S') $_dlh (pid $_dlp) has not loaded libz_asbdsp.so - ABI $(cat "$MODDIR/dsp_abi_installed" 2>/dev/null), $(ls -l /vendor/lib64/soundfx/libz_asbdsp.so 2>/dev/null | awk '{print $5}') bytes"
          logcat -d -b main,system,crash 2>/dev/null | grep -iE 'asbdsp|ASB Loudness' | tail -n 12 | cut -c1-240
        } > "$_dlc.tmp" 2>/dev/null && mv -f "$_dlc.tmp" "$_dlc" 2>/dev/null
      ) &
      # Publish the DSP properties the effect reads.
      #
      # "mirror" only republishes what the property store already holds, and that is the right
      # thing while the overlay is still coming up - computing from config there would read the
      # missing library as "needs reboot" and write enable=0 on every boot.
      # So a fresh device with dsp_loudness set at install time came up with the effect
      # registered, the library live, and enable never set - reported from the field as
      # "persist.asb.dsp.enable is not 1" on a working DSP.
      #
      # By this point boot is complete and the overlay is up, so if the library is actually
      # visible we can compute for real.
      # If media_loudness asks for a reshape and the overlay copy does not carry our marker,
      # the file was never built for the current setting - rebuild it now so the NEXT boot is
      # correct instead of waiting for a reinstall nobody knows to perform.
      _vt_want="$(grep -E '^[[:space:]]*media_loudness=' "$MODDIR/config/governor.conf" 2>/dev/null \
                  | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]')"
      case "$_vt_want" in
        mild|strong|max)
          if ! grep -q 'ASB:VOLCURVE' "$MODDIR/system/vendor/etc/default_volume_tables.xml" 2>/dev/null; then
            [ -f "$MODDIR/runtime/asb_media_apply.sh" ] && \
              sh "$MODDIR/runtime/asb_media_apply.sh" >/dev/null 2>&1
            asb_log "media_loudness=$_vt_want: overlay volume table rebuilt, active next boot"
          fi
          ;;
      esac

      if [ -f "$MODDIR/runtime/asb_audio_apply.sh" ]; then
        if { [ -f /vendor/lib64/soundfx/libz_asbdsp.so ] || [ -f /vendor/lib/soundfx/libz_asbdsp.so ]; } \
           && [ "$(getprop persist.asb.dsp.enable 2>/dev/null)" != "1" ]; then
          sh "$MODDIR/runtime/asb_audio_apply.sh" dsp >/dev/null 2>&1
        else
          sh "$MODDIR/runtime/asb_audio_apply.sh" mirror >/dev/null 2>&1
        fi
      fi
    fi
    else
      asb_log "audio_dsp: skipped (AUDIO disabled)"
    fi
  else
    # Slower than the wait above (a first boot after a ROM update): the policy work is skipped,
    # but a boot that does finish must not stay counted as a failed one in the boot fuse.
    until [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]; do sleep 10; done
    echo 0 > /data/adb/asb/vendor_boot_counter 2>/dev/null
  fi
) >/dev/null 2>&1 &
case "$(grep -E '^[[:space:]]*bt_ldac_(quality|rate)=' "$MODDIR/config/governor.conf" 2>/dev/null | sed 's/.*=//' | tr -d ' \r' | grep -v '^auto$' | head -1)" in
  max|990|660|330|abr|44|48|88|96|192)
    ( exec </dev/null >/dev/null 2>&1
      _ld_i=0
      while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ] && [ "$_ld_i" -lt 120 ]; do sleep 5; _ld_i=$((_ld_i + 1)); done
      sleep 40
      [ -f "$MODDIR/runtime/asb_bt_codec.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_bt_codec.sh" apply
    ) &
    ;;
esac
if { [ -f /data/adb/asb/gnss_xtra/pending ] || [ -f /data/adb/asb/gnss_xtra/copy ]; } && [ -f "$MODDIR/runtime/asb_gnss_xtra.sh" ]; then
  ( exec </dev/null >/dev/null 2>&1
    _gx_i=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ] && [ "$_gx_i" -lt 120 ]; do sleep 5; _gx_i=$((_gx_i + 1)); done
    [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_gnss_xtra.sh" booted
  ) &
fi
if [ -f /data/adb/asb/cn_gms/pending ] && [ -f "$MODDIR/runtime/asb_cn_gms.sh" ]; then
  ( exec </dev/null >/dev/null 2>&1
    _cg_i=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ] && [ "$_cg_i" -lt 120 ]; do sleep 5; _cg_i=$((_cg_i + 1)); done
    [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_cn_gms.sh" booted
  ) &
fi
# V66 test50/51, experimental: the touch driver's game switch through the touch HAL
# (touch_report_rate=save|game|extreme), once after boot; the driver keeps it across screen-off
# (it re-applies its level on resume) until it is changed. No loop.
if grep -qE '^[[:space:]]*touch_report_rate=(save|game|extreme)' "$MODDIR/config/governor.conf" 2>/dev/null && [ -f "$MODDIR/runtime/asb_touch_rate.sh" ]; then
  ( exec </dev/null >/dev/null 2>&1
    _tr_i=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ] && [ "$_tr_i" -lt 120 ]; do sleep 5; _tr_i=$((_tr_i + 1)); done
    sleep 45
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_touch_rate.sh" apply
  ) &
fi
if grep -qE '^[[:space:]]*net_calls_2g=1' "$MODDIR/config/governor.conf" 2>/dev/null && [ -f "$MODDIR/runtime/asb_calls_2g.sh" ]; then
  ( exec </dev/null >/dev/null 2>&1
    _c2_i=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ] && [ "$_c2_i" -lt 120 ]; do sleep 5; _c2_i=$((_c2_i + 1)); done
    sleep 40
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_calls_2g.sh" apply
  ) &
fi
if [ -f "$MODDIR/runtime/asb_vendor_cap.sh" ]; then
  ( exec </dev/null >/dev/null 2>&1
    _vc_i=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ] && [ "$_vc_i" -lt 120 ]; do sleep 5; _vc_i=$((_vc_i + 1)); done
    sleep 60
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_vendor_cap.sh" sync
  ) &
fi

# Force-LTPO rebind, outside the audio/camera gate above: a device with DSP and camera
# off still owns its display. Same late-bind reasoning as the /odm manifest - a root
# manager's own /my_product overlay lands after post-fs-data and would shadow the early
# bind, and the script itself no-ops unless the toggle is on and its manifest validates.
if [ -r "$MODDIR/runtime/asb_ltpo_apply.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ltpo_apply.sh" apply >/dev/null 2>&1 || true
fi
# Same late-bind reasoning for the multimedia-telemetry bind.
if [ -r "$MODDIR/runtime/asb_mmfeed_apply.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_mmfeed_apply.sh" apply >/dev/null 2>&1 || true
fi
# After the /odm, LTPO and mmfeed binds are in place: register them with SUSFS so non-su
# apps no longer see ASB's bind mounts in /proc/self/mountinfo. ASB binds from /data/adb/asb
# (not /data/adb/modules), so KernelSU's module auto-umount does not cover them; without this
# a mount scanner lists them as anomalies. Root/system keep the live binds; only the app view
# loses the lines. Idempotent and a no-op without SUSFS.
if [ -r "$MODDIR/runtime/asb_susfs_hide.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_susfs_hide.sh" >/dev/null 2>&1 || true
fi

asb_device_guard() {
  local _soc
  _soc="$(getprop ro.board.platform 2>/dev/null)"
  [ -z "$_soc" ] && _soc="$(getprop ro.hardware.chipname 2>/dev/null)"
  case "$_soc" in
    # ro.board.platform reports the PLATFORM CODENAME, not the SoC model: a OnePlus 15 returns
    # "canoe", never "sm8850", so the flagship it is was classified generic and the log claimed
    # "conservative limits apply" while nothing of the sort happened.
    # Both spellings are matched now because different OEM builds populate different props, and
    # device_caps.env carries the model separately.
    sun|canoe|ossi|sm8850*|sm8750*|pineapple) ASB_DEVICE_TIER="flagship" ;;
    taro|sm8550*|sm8650*|kalama|crow)         ASB_DEVICE_TIER="high" ;;
    *)                                        ASB_DEVICE_TIER="generic" ;;
  esac
  if [ -r "$MODDIR/runtime/asb_device_db.sh" ]; then
    . "$MODDIR/runtime/asb_device_db.sh"
    if asb_db_soc "$(getprop ro.soc.model 2>/dev/null)" || asb_db_soc "$_soc"; then
      case "$_dsk" in flagship|high|upper_mid|mid|entry) [ "$ASB_DEVICE_TIER" = generic ] && ASB_DEVICE_TIER="$_dsk" ;; esac
      _soc="$_soc ($_dsn)"
    fi
    asb_db_model "$(getprop ro.product.model 2>/dev/null)" && asb_log "device_guard: model=$(getprop ro.product.model 2>/dev/null) name=$_dbn codename=$_dbc form=$_dbf"
  fi
  asb_log "device_guard: soc=$_soc tier=$ASB_DEVICE_TIER"
  [ "$ASB_DEVICE_TIER" = "generic" ] && \
    asb_log "device_guard: unknown SoC, conservative limits apply"
}

asb_probe_paths() {
  # The top cluster is found, not assumed.
  #
  # This probed policy6 by name, which is right for SM8850 (0/6) and wrong for the 0/3/7
  # parts this module also runs on: there it logged "policy6_max MISSING" on every boot
  # while the prime cluster sat present and writable at policy7 - a boot log telling the
  # reader the most important node did not exist. Same discovery the reconcile path
  # already uses: the policy with the highest cpuinfo_max_freq.
  _pp_top=""; _pp_hi=0
  for _pp_d in /sys/devices/system/cpu/cpufreq/policy*; do
    _pp_h="$(cat "$_pp_d/cpuinfo_max_freq" 2>/dev/null)"
    case "$_pp_h" in ''|*[!0-9]*) continue ;; esac
    [ "$_pp_h" -gt "$_pp_hi" ] && { _pp_hi="$_pp_h"; _pp_top="$_pp_d"; }
  done
  [ -n "$_pp_top" ] || _pp_top=/sys/devices/system/cpu/cpufreq/policy6
  for _pp in \
    "policy0_max:/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq" \
    "$(basename "$_pp_top")_max:$_pp_top/scaling_max_freq" \
    "gpu_max:/sys/class/kgsl/kgsl-3d0/max_pwrlevel" \
    "vm_swappiness:/proc/sys/vm/swappiness" \
    "uclamp_topapp:/dev/cpuctl/top-app/cpu.uclamp.max"; do
    _label="${_pp%%:*}"; _path="${_pp#*:}"
    if [ ! -e "$_path" ]; then
      asb_log "probe: $_label MISSING"
    elif [ -w "$_path" ]; then
      asb_log "probe: $_label writable"
    else
      asb_log "probe: $_label read-only"
    fi
  done
}

asb_conflict_scan() {
  local _found=0 _mods="/data/adb/modules"
  for _m in "$_mods"/*/; do
    [ -f "$_m/disable" ] && continue
    [ "$(basename "$_m")" = "$MODID" ] && continue
    [ ! -f "$_m/module.prop" ] && continue
    local _name; _name="$(grep '^name=' "$_m/module.prop" 2>/dev/null | cut -d= -f2)"
    case "$_name" in *thermal*|*kernel*tuner*|*cpu*freq*|*governor*|*performance*tweak*)
      asb_log "conflict: potential overlap with $_name"; _found=$((_found+1)) ;;
    esac
    grep -ql "scaling_max_freq\|cpufreq" "$_m/service.sh" 2>/dev/null && \
      { asb_log "conflict: $_name may write cpufreq"; _found=$((_found+1)); }
  done
  [ $_found -eq 0 ] && asb_log "conflict: none detected"
}

asb_read_msm_perf_cap() {
  _cpu="$1"
  _path="/sys/kernel/msm_performance/parameters/cpu_max_freq"
  [ -r "$_path" ] || return 1
  awk -v cpu="$_cpu" '{
    for (i = 1; i <= NF; i++) {
      split($i, a, ":")
      if (a[1] == cpu) { print a[2]; exit }
    }
  }' "$_path" 2>/dev/null
}
asb_drift_check() {
  local _prof="$1"; [ -z "$_prof" ] && return 0
  sleep 1
  asb_load_profile

  # Caps are per-device PERCENTAGES now, not the absolute CPU_MAX_* in the
  for _dchk in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$_dchk" ] || continue
    local _mn _mx
    _mn="$(cat "$_dchk/scaling_min_freq" 2>/dev/null)"
    _mx="$(cat "$_dchk/scaling_max_freq" 2>/dev/null)"
    [ -n "$_mn" ] && [ -n "$_mx" ] && [ "$_mn" -gt "$_mx" ] 2>/dev/null && \
      asb_log "drift(cpu): $(basename "$_dchk") min=${_mn} > max=${_mx}"
  done

  # Cap-drift comparison intentionally omitted: caps are per-device percents (and
  :
  local _gmin_path="/sys/class/kgsl/kgsl-3d0/devfreq/min_freq"
  local _gmax_path="/sys/class/kgsl/kgsl-3d0/devfreq/max_freq"
  if [ -r "$_gmin_path" ] && [ -r "$_gmax_path" ]; then
    local _gmin _gmax
    _gmin="$(cat "$_gmin_path" 2>/dev/null)"
    _gmax="$(cat "$_gmax_path" 2>/dev/null)"
    [ -n "$_gmin" ] && [ -n "$_gmax" ] && [ "$_gmin" -gt "$_gmax" ] 2>/dev/null &&       asb_log "drift(gpu): min_freq=${_gmin} > max_freq=${_gmax}"
  fi
}

asb_device_guard
# Keep the unrotated logs bounded.
#
# session_history.jsonl has proper stream rotation in the governor (500 entries plus a byte
# cap) and is fine.
asb_trim_logs() {
  for _tl in governor_persist.log ram_expand.log profile_switches.log; do
    _tlf="/data/adb/asb/$_tl"
    [ -f "$_tlf" ] || continue
    _tln="$(wc -l < "$_tlf" 2>/dev/null)"
    case "$_tln" in ''|*[!0-9]*) continue ;; esac
    [ "$_tln" -ge 800 ] || continue
    if tail -n 400 "$_tlf" > "$_tlf.trim" 2>/dev/null && [ -s "$_tlf.trim" ]; then
      mv -f "$_tlf.trim" "$_tlf" 2>/dev/null || rm -f "$_tlf.trim" 2>/dev/null
    else
      rm -f "$_tlf.trim" 2>/dev/null
    fi
  done
}
asb_trim_logs
asb_probe_paths
asb_conflict_scan
asb_timeline_mark service_maintenance_complete

# ASB:CPU:BEGIN
KREL="$(uname -r 2>/dev/null)"
IS_WILD=0
echo "$KREL" | grep -qi "wild" && IS_WILD=1
cpu_present="$(cat /sys/devices/system/cpu/present 2>/dev/null | tr -d '\n')"
cpu_max="7"
case "$cpu_present" in
  *-*) cpu_max="${cpu_present##*-}" ;;
  *) cpu_max="$cpu_present" ;;
esac
[ -n "$cpu_max" ] || cpu_max="7"
N=$((cpu_max + 1))
_ref_freq="$(cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq 2>/dev/null)"
_big_start="$N"
if [ -n "$_ref_freq" ]; then
  _i=1
  while [ $_i -le $cpu_max ]; do
    _f="$(cat /sys/devices/system/cpu/cpu${_i}/cpufreq/cpuinfo_max_freq 2>/dev/null)"
    if [ -n "$_f" ] && [ "$_f" != "$_ref_freq" ]; then
      _big_start=$_i
      break
    fi
    _i=$((_i + 1))
  done
fi
[ "$_big_start" -ge "$N" ] && _big_start=$((N / 2))
[ "$_big_start" -lt 2 ] && _big_start=2
little_end=$((_big_start - 1))
LITTLE_POLICY="/sys/devices/system/cpu/cpufreq/policy0"
BIG_POLICY="/sys/devices/system/cpu/cpufreq/policy${_big_start}"
[ -d "$BIG_POLICY" ] || BIG_POLICY="$(ls -d /sys/devices/system/cpu/cpufreq/policy* 2>/dev/null | sort -t'y' -k2 -n | tail -1)"
[ -d "$BIG_POLICY" ] || BIG_POLICY="$LITTLE_POLICY"
# The camera guard (governor, src/asb_writer.h) raises the foreground/top-app cpuset, the
# uclamp.max ceilings and swappiness for as long as a capture is streaming, and it restores
# exactly what it found when the camera closes.
# Every runtime re-apply below has to stay off those knobs while it holds them - otherwise a
# profile switch mid recording writes the ceilings straight back down
# (apply_runtime_profile_now runs on the boot pass and the fallback reconcile path, and the
# profile worker re-applies the profile_core passes on a switch), and worse, the guard then
# restores its pre-switch snapshot over the new profile's values and leaves the device on
# stale caps until the next switch.
asb_cam_guard_active() { [ -f /dev/.asb/camera_guard ]; }

apply_cpuset_groups() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  writef_retry /dev/cpuset/background/cpus        "0-${little_end}" 2 0.06 || true
  writef_retry /dev/cpuset/system-background/cpus "0-${little_end}" 2 0.06 || true
  if asb_cam_guard_active; then
    return 0
  fi
  # Battery's economy comes from its frequency/uclamp rails, not from making the
  # unlock/launch prime lift unreachable by the app on screen (fix233).
  writef_retry /dev/cpuset/foreground/cpus      "0-${cpu_max}" 2 0.06 || true
  writef_retry /dev/cpuset/top-app/cpus         "0-${cpu_max}" 2 0.06 || true
}
apply_cpuset_groups_all() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  for _cg_root in /dev/cpuset /sys/fs/cgroup; do
    [ -d "$_cg_root" ] || continue
    _bg="0-${little_end}"
    _fg="0-${cpu_max}"
    for _grp in background system-background; do
      [ -e "$_cg_root/$_grp/cpus" ] && writef_retry "$_cg_root/$_grp/cpus" "$_bg" 2 0.06 || true
      [ -e "$_cg_root/$_grp/cpuset.cpus" ] && writef_retry "$_cg_root/$_grp/cpuset.cpus" "$_bg" 2 0.06 || true
    done
    # Native camera guard owns foreground/top-app placement until it restores
    # its snapshot. Keep background economy, but do not overwrite the lease.
    asb_cam_guard_active && continue
    for _grp in foreground top-app; do
      [ -e "$_cg_root/$_grp/cpus" ] && writef_retry "$_cg_root/$_grp/cpus" "$_fg" 2 0.06 || true
      [ -e "$_cg_root/$_grp/cpuset.cpus" ] && writef_retry "$_cg_root/$_grp/cpuset.cpus" "$_fg" 2 0.06 || true
    done
  done
}
apply_uclamp() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  writef_retry /dev/cpuctl/top-app/uclamp.latency_sensitive $_P_LATENCY_SENSITIVE 2 0.06 || true
  writef_retry /dev/cpuctl/background/cpu.uclamp.min        $_P_UCL_BG  2 0.06 || true
  writef_retry /dev/cpuctl/system-background/cpu.uclamp.min $_P_UCL_BG  2 0.06 || true
  writef_retry /dev/cpuctl/foreground/cpu.uclamp.min        $_P_UCL_FG 2 0.06 || true
  writef_retry /dev/cpuctl/top-app/cpu.uclamp.min           $_P_UCL_TOP 2 0.06 || true
  # uclamp.MIN above is a floor and never fights the guard, so it always applies.
  # The MAX ceilings below are exactly what the guard lifts - leave them alone.
  # The camera guard must not leave the ceilings unset.
  #
  # Returning here skips every uclamp.max write, which is right while the camera holds
  # its lease - deadline work must not be capped. But on a cold boot nothing has
  # written these nodes yet, and cpuctl defaults to 0: a diag taken shortly after boot
  # reads "top-app uclamp.max = 0.00", meaning the scheduler is told the foreground app
  # needs no CPU at all. That is the strongest possible throttle, applied by accident,
  # and it is the shape of "slow and hot for the first minutes after a reboot".
  #
  # Publish an unrestricted ceiling before stepping aside. 100 means "no limit", so the
  # camera keeps the free hand it needs and the nodes are never left at zero.
  if asb_cam_guard_active; then
    # Write the profile rail, not 100.
    #
    # 100 means no ceiling at all - higher than the profile ever asks for. A phone left
    # there runs hotter than intended and silently ignores the setting the user chose. The
    # only safe value to publish here is the one the normal path would write moments later.
    for _cg_e in "top-app:${UCL_TOP_MAX:-85}" "foreground:${UCL_FG_MAX:-70}" \
                 "background:${UCL_BG_MAX:-40}" "system-background:${UCL_BG_MAX:-40}"; do
      _cg_t="${_cg_e%%:*}"; _cg_v="${_cg_e##*:}"
      for _cg_n in "/dev/cpuctl/$_cg_t/cpu.uclamp.max" "/dev/cpuctl/$_cg_t/uclamp.max"; do
        [ -e "$_cg_n" ] || continue
        case "$(cat "$_cg_n" 2>/dev/null)" in
          0|0.00) writef_retry "$_cg_n" "$_cg_v" 2 0.06 || true ;;
        esac
      done
    done
    return 0
  fi
  _ucl_bg_max="${UCL_BG_MAX:-40}"
  _ucl_fg_max="${UCL_FG_MAX:-70}"
  _ucl_top_max="${UCL_TOP_MAX:-85}"
  # Background tiers belong to the governor, which varies them by state.
  #
  # Two writers, one node. The governor interpolates uclamp_bg_max along the ladder -
  # 25 at the floor, 35 at the ceiling on balanced - and this line overwrote it with the
  # profile constant on every apply. A field capture shows the result: the value sits at
  # one number all day regardless of what the phone is doing, so background work is free
  # to pull cores up while the screen is off, which is the case the ladder exists for.
  #
  # Written here only as a seed when the node is unset, the same rule already used for
  # the camera-guard path above: publish something sane, then let the owner own it.
  for _sb in /dev/cpuctl/background/cpu.uclamp.max \
             /dev/cpuctl/system-background/cpu.uclamp.max; do
    [ -e "$_sb" ] || continue
    case "$(cat "$_sb" 2>/dev/null)" in
      0|0.00|max) writef_retry "$_sb" "$_ucl_bg_max" 2 0.06 || true ;;
    esac
  done
  writef_retry /dev/cpuctl/foreground/cpu.uclamp.max        $_ucl_fg_max 2 0.06 || true
  writef_retry /dev/cpuctl/top-app/cpu.uclamp.max           $_ucl_top_max 2 0.06 || true
  writef_retry /dev/cpuctl/background/uclamp.min        $_P_UCL_BG  2 0.06 || true
  writef_retry /dev/cpuctl/system-background/uclamp.min $_P_UCL_BG  2 0.06 || true
  writef_retry /dev/cpuctl/foreground/uclamp.min        $_P_UCL_FG 2 0.06 || true
  writef_retry /dev/cpuctl/top-app/uclamp.min           $_P_UCL_TOP 2 0.06 || true
  for _cg_root in /sys/fs/cgroup /dev/cgroup; do
    [ -d "$_cg_root" ] || continue
    for _tier in background system-background foreground top-app; do
      _uval=$_P_UCL_BG
      [ "$_tier" = "foreground" ] && _uval=$_P_UCL_FG
      [ "$_tier" = "top-app" ]    && _uval=$_P_UCL_TOP
      _node="$_cg_root/$_tier/cpu.uclamp.min"
      [ -f "$_node" ] && writef_retry "$_node" "$_uval" 2 0.06 || true
      _mnode="$_cg_root/$_tier/cpu.uclamp.max"
      _mval=$_ucl_bg_max
      [ "$_tier" = "foreground" ] && _mval=$_ucl_fg_max
      [ "$_tier" = "top-app" ] && _mval=$_ucl_top_max
      [ -f "$_mnode" ] && writef_retry "$_mnode" "$_mval" 2 0.06 || true
    done
    _lat="$_cg_root/top-app/cpu.uclamp.latency_sensitive"
    [ -f "$_lat" ] && writef_retry "$_lat" $_P_LATENCY_SENSITIVE 2 0.06 || true
  done
}
# Fast boot policy: cgroup/uclamp/cpuset writes can wait for Android's own
# boot-completed gate. Their old retry loops occupied six seconds on OP15 before
# the first UI. Stock/vendor placement is safe until the post-boot core worker
# reapplies the same ASB policy; native governor dispatch is not delayed.
asb_feature_enabled CPU && asb_log "boot: CPU/cgroup policy deferred until boot_completed"
apply_cpugov_hints() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  _rate="${SCHED_RATE:-3000}"
  _up_rate="${SCHED_UP_RATE:-1200}"
  _down_rate="${SCHED_DOWN_RATE:-4000}"
  _hispeed="${SCHED_HISPEED_LOAD:-88}"
  for _pol in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$_pol" ] || continue
    [ -w "$_pol/schedutil/rate_limit_us" ] && writef_retry "$_pol/schedutil/rate_limit_us" "$_rate" 2 0.06 || true
    [ -w "$_pol/schedutil/up_rate_limit_us" ] && writef_retry "$_pol/schedutil/up_rate_limit_us" "$_up_rate" 2 0.06 || true
    [ -w "$_pol/schedutil/down_rate_limit_us" ] && writef_retry "$_pol/schedutil/down_rate_limit_us" "$_down_rate" 2 0.06 || true
    [ -w "$_pol/schedutil/hispeed_load" ] && writef_retry "$_pol/schedutil/hispeed_load" "$_hispeed" 2 0.06 || true
    [ -w "$_pol/schedutil/hispeed_freq" ] && [ -n "$SCHED_HISPEED_FREQ" ] && writef_retry "$_pol/schedutil/hispeed_freq" "$SCHED_HISPEED_FREQ" 2 0.06 || true
  done
}
asb_feature_enabled CPU && asb_log "boot: CPU governor hints deferred until boot_completed"
asb_timeline_mark service_cpu_deferred
# ASB:CPU:END
# ASB:VM:BEGIN
apply_vm() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  asb_cam_guard_active || sysctlw vm.swappiness $_P_SWAP
  # Writeback, compaction and laptop_mode per profile: profile_core.sh, shared with a switch.
  asb_apply_io_vm vm
  sysctlw vm.dirty_expire_centisecs $_P_DEXP
  sysctlw vm.dirty_writeback_centisecs $_P_DWB
  sysctlw vm.vfs_cache_pressure $_P_VFS

  if [ -f "$MODDIR/runtime/asb_kernel_controls.sh" ]; then
    _vm_lgm="$(grep -E '^[[:space:]]*mglru_mode=' "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
    case "$_vm_lgm:$ASB_PROFILE" in
      smart:smart|:smart) : ;;
      *) MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_kernel_controls.sh" apply mglru_mode >/dev/null 2>&1 || true ;;
    esac
  fi

  [ -e /proc/sys/vm/stat_interval ] && sysctlw vm.stat_interval $_P_STATINT
  # VM_PAGE_CLUSTER belongs to the selected profile. Hardcoding another value here
  # silently overrode profile_core.sh (and made Battery apply 3 although its profile
  # explicitly requests 0), so use one source of truth for every apply path.
  case "${VM_PAGE_CLUSTER:-}" in
    ''|*[!0-9]*) asb_log "vm: profile has no valid VM_PAGE_CLUSTER; leaving kernel value unchanged" ;;
    *) writef_retry /proc/sys/vm/page-cluster "$VM_PAGE_CLUSTER" 1 0 || true ;;
  esac
  # V67-test14: on Smart with the screen off the tuner holds the sleep watermark and keeps the
  # screen-on value in wmark_restore (profile_core.sh has this rule since fix161; this copy of
  # the write did not). The reinforce pass four minutes after boot wrote the profile value over
  # the hold whenever the screen was off by then, and it stayed until the next screen-off.
  if [ "${ASB_PROFILE:-}" = smart ] && [ -f "${ASB_WMARK_RESTORE:-/data/adb/asb/wmark_restore}" ]; then
    [ -n "$_P_WMARK" ] && echo "$_P_WMARK" > "${ASB_WMARK_RESTORE:-/data/adb/asb/wmark_restore}" 2>/dev/null
  else
    sysctlw vm.watermark_scale_factor $_P_WMARK
  fi
  sysctlw vm.min_free_kbytes $_P_MINFREE
  # Do not set vm.oom_kill_allocating_task=1 (see boot-time reset above).
}
asb_feature_enabled VM && asb_log "boot: VM policy deferred until boot_completed"
asb_timeline_mark service_vm_deferred
# ASB:VM:END
sysctl_try() {
  k="$1"; shift
  p="/proc/sys/$(echo "$k" | tr . /)"
  avail=""
  if [ "$k" = "net.ipv4.tcp_congestion_control" ] && [ -r /proc/sys/net/ipv4/tcp_available_congestion_control ]; then
    avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)"
  fi
  for v in "$@"; do
    if [ -n "$avail" ]; then
      echo "$avail" | grep -qw "$v" || continue
    fi
    if has sysctl; then
      sysctl -w "${k}=${v}" >/dev/null 2>&1 && return 0
    fi
    [ -e "$p" ] || return 0
    echo "$v" > "$p" 2>/dev/null && return 0
  done
  return 0
}
# ASB:NET:BEGIN

# Stock network values, captured once before anything is changed.
#
# "auto" used to mean "do not touch", and this function had already run by then - so auto
# reported bbr and fq_codel, which is what ASB set, not what the phone shipped with.
#
# "Stock" for this setting cannot be a number baked into the module: every SoC and every ROM
# trips at a different temperature, and 65 is only ASB's opening guess.
# Read the first passive trip point of the CPU thermal zone - that is what the vendor actually
# uses - so "сток" means this phone's value rather than a guess about phones in general.
asb_thermal_stock_capture() {
  _tsf="/data/adb/asb/thermal_stock"
  # current implementation adds type/provenance. Retain an already verified snapshot, but
  # replace legacy `SOURCE=trip_point` files that never proved the trip was passive.
  if [ -f "$_tsf" ]; then
    case "$(grep -E '^SOURCE=' "$_tsf" 2>/dev/null | head -1 | sed 's/.*=//')" in
      passive_trip_point|active_fallback|none) return 0 ;;
      *) rm -f "$_tsf" 2>/dev/null ;;
    esac
  fi
  mkdir -p /data/adb/asb 2>/dev/null
  _ts_best=""; _ts_zone=""; _ts_idx=""; _ts_type=""; _ts_raw=""
  _active_best=""; _active_zone=""; _active_idx=""; _active_raw=""
  for _tz in /sys/class/thermal/thermal_zone*; do
    [ -r "$_tz/type" ] || continue
    case "$(cat "$_tz/type" 2>/dev/null)" in
      *cpu*|*CPU*|*apc*|*silver*|*gold*) : ;;
      *) continue ;;
    esac
    for _tp in "$_tz"/trip_point_*_temp; do
      [ -r "$_tp" ] || continue
      _base="${_tp%_temp}"
      _typef="${_base}_type"
      [ -r "$_typef" ] || continue
      _tt="$(tr '[:upper:]' '[:lower:]' < "$_typef" 2>/dev/null | tr -d ' \r\n')"
      _raw="$(cat "$_tp" 2>/dev/null)"
      case "$_raw" in ''|*[!0-9]*) continue ;; esac
      _tv="$_raw"
      # Zones report millidegrees on almost everything, plain degrees on a few.
      [ "$_tv" -gt 1000 ] && _tv=$(( _tv / 1000 ))
      [ "$_tv" -lt 45 ] && continue
      [ "$_tv" -gt 80 ] && continue
      _zone="${_tz##*/}"
      _name="${_tp##*/}"; _idx="${_name#trip_point_}"; _idx="${_idx%_temp}"
      case "$_tt" in
        passive)
          if [ -z "$_ts_best" ] || [ "$_tv" -lt "$_ts_best" ]; then
            _ts_best="$_tv"; _ts_zone="$_zone"; _ts_idx="$_idx"; _ts_type="$_tt"; _ts_raw="$_raw"
          fi ;;
        active)
          # Keep a diagnostic candidate, but never represent it as a stock throttle point.
          if [ -z "$_active_best" ] || [ "$_tv" -lt "$_active_best" ]; then
            _active_best="$_tv"; _active_zone="$_zone"; _active_idx="$_idx"; _active_raw="$_raw"
          fi ;;
      esac
    done
  done
  if [ -n "$_ts_best" ]; then
    {
      printf 'STOCK_THERMAL=%s\nSOURCE=passive_trip_point\nZONE=%s\nINDEX=%s\nTYPE=%s\nRAW=%s\nRESOLVED=%s\n' \
        "$_ts_best" "$_ts_zone" "$_ts_idx" "$_ts_type" "$_ts_raw" "$_ts_best"
    } > "$_tsf" 2>/dev/null
    asb_log "thermal stock: ${_ts_best}C from passive ${_ts_zone}/trip_point_${_ts_idx}"
  elif [ -n "$_active_best" ]; then
    {
      printf 'STOCK_THERMAL=%s\nSOURCE=active_fallback\nZONE=%s\nINDEX=%s\nTYPE=active\nRAW=%s\nRESOLVED=%s\n' \
        "$_active_best" "$_active_zone" "$_active_idx" "$_active_raw" "$_active_best"
    } > "$_tsf" 2>/dev/null
    asb_log "thermal stock: passive trip unavailable; recorded active fallback for diagnostics only"
  else
    printf 'STOCK_THERMAL=65\nSOURCE=none\nZONE=\nINDEX=\nTYPE=\nRAW=\nRESOLVED=65\n' > "$_tsf" 2>/dev/null
    asb_log "thermal stock: no readable passive CPU trip point; leaving configured threshold unchanged"
  fi
}
asb_thermal_stock_capture

# Resolve the mode into the number the governor actually reads.
#
# The C side parses sustained_temp_enter as a temperature, so the mode cannot live in that key
# as a word.
# Writing it here, once per boot, means the governor never has to know modes exist.
# Is the configured throttle point reachable on THIS device?
#
# A static slider floor is a guess about hardware we have not seen. The governor compares
# the point against the hottest CPU zone, and those sit well above the shell: a OnePlus 15
# at rest reads 48C on the CPU with a 38C shell. A point at or below that means SUSTAINED
# is entered permanently - prime pinned around the clock, work stretched out, and the phone
# ends up hotter than with no module at all. That is the opposite of the setting's purpose,
# so it is worth measuring rather than assuming.
#
# Raised, not refused: the user asked for aggressive thermal behaviour and gets the most
# aggressive one that is still a threshold rather than a permanent state.
asb_thermal_sanity() {
  # Drop a floor written by an older build before recomputing.
  #
  # The previous version took the hottest CPU zone, which on a device with a few warm
  # sensors produced a floor of 70 - the top of the slider. The governor then raised the
  # user's chosen 60 to that, so the setting was overridden by its own safety check and
  # games ran to 72 C with throttle never engaging. A stale file would keep doing that
  # after the fix, because the floor is only rewritten when the new value is higher.
  rm -f /data/adb/asb/thermal_floor 2>/dev/null
  _ts_conf="$MODDIR/config/governor.conf"
  _ts_set="$(grep -E '^[[:space:]]*sustained_temp_enter=' "$_ts_conf" 2>/dev/null \
             | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_ts_set" in ''|*[!0-9]*) return 0 ;; esac
  _ts_idle=0
  _ts_list=""
  for _ts_z in /sys/class/thermal/thermal_zone*; do
    _ts_type="$(cat "$_ts_z/type" 2>/dev/null)"
    case "$_ts_type" in *cpu*|*CPU*) : ;; *) continue ;; esac
    # Trip points are not temperatures.
    #
    # cpu-hw-trip-0/1 match "*cpu*" and read a constant 95000 - they are the hardware
    # shutdown thresholds, not sensors. Two of them among twenty real zones dragged the
    # median up enough that the floor still came out at 70 after the median fix, which is
    # why the chosen 60 was still being overridden. The max rule was one bug; including
    # trip points was a second one underneath it.
    case "$_ts_type" in
      *trip*|*limit*|*shutdown*|*crit*|*alarm*) continue ;;
    esac
    _ts_v="$(cat "$_ts_z/temp" 2>/dev/null)"
    case "$_ts_v" in ''|*[!0-9]*) continue ;; esac
    [ "$_ts_v" -gt 1000 ] && _ts_v=$(( _ts_v / 1000 ))
    [ "$_ts_v" -lt 20 ] && continue
    [ "$_ts_v" -gt 110 ] && continue
    # A zone reading above 85 while the phone is booting is not idle temperature either -
    # it is a constant, a fault, or a sensor for something that is not the CPU. Excluded
    # rather than trusted: this figure only exists to answer "what is normal here".
    [ "$_ts_v" -gt 85 ] && continue
    # Collect, do not maximise. Taking the hottest zone means one outlier - a package
    # sensor, or a core that just finished something - sets the floor for the whole phone.
    # On this device three zones read above 60 C while the rest sit at 43-44, and the max
    # rule turned a chosen threshold of 60 into a floor of 70: the highest the slider can
    # express, i.e. the setting was overridden completely by its own safety check.
    _ts_list="$_ts_list $_ts_v"
  done
  # Median, not maximum: it answers "what is this phone's normal temperature" rather than
  # "what is the hottest thing on it right now", which is the question this check needs.
  _ts_idle="$(printf '%s\n' $_ts_list | grep -E '^[0-9]+$' | sort -n \
              | awk '{a[NR]=$1} END{ if(NR) print a[int((NR+1)/2)] }')"
  _ts_n="$(printf '%s\n' $_ts_list | grep -cE '^[0-9]+$')"
  case "$_ts_idle" in ''|*[!0-9]*) _ts_idle=0 ;; esac
  [ "$_ts_idle" -gt 0 ] || return 0
  # Only trust a genuinely cool reading.
  #
  # This runs at boot, and boot is not idle: the phone has just powered up every core,
  # mounted partitions and started services. A capture taken after a reinstall shows a
  # median of 57 C, which produced a floor of 61 - above the user's chosen 60, so the
  # setting was overridden again, by a measurement of the wrong moment rather than the
  # wrong zones this time.
  #
  # Above 50 C the sample says nothing about what this device idles at, so no floor is
  # written at all. A missing floor means the user's threshold stands, which is the right
  # default: this check exists to catch a threshold set below idle temperature, and it can
  # only do that from an idle reading.
  if [ "$_ts_idle" -gt 50 ] 2>/dev/null; then
    rm -f /data/adb/asb/thermal_floor 2>/dev/null
    asb_log "thermal: boot-time median ${_ts_idle}C over ${_ts_n} zone(s) is too warm to be idle - no floor applied, your threshold stands"
    return 0
  fi
  _ts_min=$(( _ts_idle + 4 ))
  # Never above what the slider can express.
  #
  # The raise had no ceiling, so on a device whose CPU idles hot it produced values
  # outside the control's own range - a user set 55 and the card showed 109, which is
  # not a number they could ever have chosen or can now undo from the UI. The slider
  # tops out at 70; anything the sanity check wants above that is a sign the setting
  # cannot help on this device, not licence to invent a value.
  [ "$_ts_min" -gt 70 ] && _ts_min=70
  if [ "$_ts_set" -lt "$_ts_min" ]; then
    # Published as a runtime floor, not written into governor.conf.
    #
    # Editing the config made the card show a number the user never chose - a clean
    # install with the shipped 65 came back as 70 - and left no way to see that this
    # was a correction rather than their own setting. The governor and the writer read
    # this file and clamp against it; the config keeps saying what the user asked for.
    mkdir -p /data/adb/asb 2>/dev/null
    printf '%s\n' "$_ts_min" > /data/adb/asb/thermal_floor 2>/dev/null
    # Log the sample too, not just the verdict.
    #
    # The floor came out at 70 on a device whose visible zones sat at 40 C, and there was
    # no way to tell from the outside whether the median was wrong or the reading was -
    # this phone has 98 thermal zones and asbdiag prints a subset, so the numbers a human
    # can see are not the numbers this computed from. Two diagnoses were possible and the
    # log distinguished neither; now the sample size and the median are both recorded.
    asb_log "thermal: point ${_ts_set}C is at or below this device's own CPU temperature (median ${_ts_idle}C over ${_ts_n} zone(s)) - clamping to ${_ts_min}C at runtime, config left as chosen"
  else
    rm -f /data/adb/asb/thermal_floor 2>/dev/null
  fi
}

asb_thermal_mode_apply() {
  _tm="$(grep -E '^[[:space:]]*sustained_temp_mode=' "$MODDIR/config/governor.conf" 2>/dev/null \
         | head -1 | sed 's/.*=//' | tr -d ' \r')"
  # Publish whether the slider outranks the per-profile presets.
  #
  # The C side reads sustained_temp_enter only for Battery unless this flag is set; on
  # Performance, Balanced and Smart the shipped preset wins. Manual means someone chose a
  # number on purpose, and that has to beat a default.
  _tm_ovr=0
  case "$_tm" in manual) _tm_ovr=1 ;; esac
  # -f, not -x: the writer is run with `sh`, and module files are installed 0644. The -x test
  # skipped every publish here in silence - a fix44 diag shows mode=manual next to
  # sustained_temp_user_override=0, so the slider never outranked the profile preset.
  # fix188: only when it changes. Writing the same value replaced governor.conf on every
  # boot a few seconds after the governor had read it: one more reload, asbdiag saying
  # "governor.conf changed after the governor started" on every boot report, and this boot
  # write standing as the "last config transaction" in place of the user's own last change.
  _tm_cur="$(grep -E '^[[:space:]]*sustained_temp_user_override=' "$MODDIR/config/governor.conf" 2>/dev/null \
             | tail -1 | sed 's/.*=//; s/#.*//' | tr -d ' \r')"
  if [ "$_tm_cur" != "$_tm_ovr" ] && [ -f "$MODDIR/runtime/asb_config_safe.sh" ]; then
    sh "$MODDIR/runtime/asb_config_safe.sh" set sustained_temp_user_override "$_tm_ovr" >/dev/null 2>&1 || \
      asb_log "config: could not atomically publish sustained_temp_user_override"
  fi

  # manual: the slider is the authority, full stop.
  #
  # This used to be the only guard, and the default mode is "smart" - so on every boot the
  # resolver rewrote sustained_temp_enter with the detected value and destroyed whatever the
  # user had set.
  # Reported exactly that way: "I set 55 and after a reboot it is 90 again".
  case "$_tm" in ''|manual) return 0 ;; esac
  # A number the user chose is guarded by the mode itself: every slider move makes it manual.
  # The marker file older builds also wrote was never taken back, so after a return to Smart or
  # Stock it still kept the resolver away for good.
  [ -f /data/adb/asb/thermal_user_set ] && rm -f /data/adb/asb/thermal_user_set 2>/dev/null
  _ts_source="$(grep -E '^SOURCE=' /data/adb/asb/thermal_stock 2>/dev/null \
               | head -1 | sed 's/.*=//' | tr -d ' \r')"
  if [ "$_ts_source" != "passive_trip_point" ]; then
    # Stock caps every profile at the stored point. A number an older build left behind when
    # Manual was given up is not this phone's trip, and must not hold Performance down.
    if [ "$_tm" = stock ] && [ -f "$MODDIR/runtime/asb_config_safe.sh" ]; then
      _tm_pt="$(sed -n 's/^[[:space:]]*sustained_temp_enter=\([0-9]*\).*/\1/p' "$MODDIR/config/governor.conf" 2>/dev/null | head -n 1)"
      _tm_def="$(sed -n 's/^[[:space:]]*sustained_temp_enter=\([0-9]*\).*/\1/p' "$MODDIR/config/governor.conf.shipped" 2>/dev/null | head -n 1)"
      if [ -n "$_tm_def" ] && [ "$_tm_pt" != "$_tm_def" ]; then
        _tm_res="$(sh "$MODDIR/runtime/asb_config_safe.sh" thermal-point 2>&1)"
        asb_log "thermal mode=stock: a leftover point ${_tm_pt:-?}C handed back to the profiles (${_tm_res:-?})"
        return 0
      fi
    fi
    asb_log "thermal mode=$_tm: no passive stock trip (${_ts_source:-unknown}); leaving configured point unchanged"
    return 0
  fi
  # The writer turns the trip into enter, exit and ceiling in one transaction. Written one by
  # one from here, most trips were refused: enter above the old ceiling, or not above the exit.
  if [ -f "$MODDIR/runtime/asb_config_safe.sh" ]; then
    _tm_res="$(sh "$MODDIR/runtime/asb_config_safe.sh" thermal-point 2>&1)" || \
      { asb_log "config: rejected the resolved throttling point ($_tm_res)"; return 0; }
    asb_log "thermal mode=$_tm: device trip settled (${_tm_res:-?})"
  fi
}
asb_thermal_mode_apply
asb_thermal_sanity

asb_net_stock_capture() {
  _nsf="/data/adb/asb/net_stock.env"
  [ -f "$_nsf" ] && return 0
  mkdir -p /data/adb/asb 2>/dev/null
  {
    printf 'STOCK_TCP_CC=%s\n' "$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)"
    printf 'STOCK_QDISC=%s\n'  "$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)"
  } > "$_nsf" 2>/dev/null
}
asb_net_stock_get() {
  # $1 = STOCK_TCP_CC | STOCK_QDISC
  grep -E "^$1=" /data/adb/asb/net_stock.env 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'
}
# Plan N7 under Smart: the chain the network button measured best for a link kind (cc or q) is
# Smart's while its keys are auto. runtime/asb_net_apply.sh applies it; the profile writers here
# stand down for that kind instead of writing the profile value first.
asb_nt_smart_win() {
  [ "$(tr -d ' \t\r\n' 2>/dev/null < "$MODDIR/current_profile")" = smart ] || return 1
  _nsw="$(head -n 1 "/data/adb/asb/net_tune/win_$1" 2>/dev/null)"
  case "$_nsw" in *\|*) : ;; *) return 1 ;; esac
  case "$2" in cc) _nsw="${_nsw%%\|*}" ;; *) _nsw="${_nsw#*\|}" ;; esac
  case "$_nsw" in ''|*[!a-z0-9_]*) return 1 ;; esac
}

apply_net() {
  asb_net_stock_capture

  # An explicit user choice wins, and "auto" means the captured stock value - not this
  # function's opinion. Only when neither exists does the old preference order apply.
  _u_cc="$(grep -E '^[[:space:]]*net_congestion=' "$MODDIR/config/governor.conf" 2>/dev/null \
           | head -1 | sed 's/.*=//' | tr -d ' \r')"
  _u_qd="$(grep -E '^[[:space:]]*net_qdisc=' "$MODDIR/config/governor.conf" 2>/dev/null \
           | head -1 | sed 's/.*=//' | tr -d ' \r')"

  case "$_u_qd" in
    ''|auto) _qd_want="$(asb_net_stock_get STOCK_QDISC)" ;;
    *)       _qd_want="$_u_qd" ;;
  esac
    # Same stand-down as congestion below: a per-link qdisc override is owned by
    # asb_net_apply.sh, which sets it per interface with tc.
    _pl_qd=0
    for _plk in net_qdisc_wifi net_qdisc_mobile; do
      _plv="$(grep -E "^[[:space:]]*$_plk=" "$MODDIR/config/governor.conf" 2>/dev/null \
              | head -1 | sed 's/.*=//' | tr -d ' \r')"
      case "$_plv" in ''|auto) : ;; *) _pl_qd=1 ;; esac
    done
    { asb_nt_smart_win wifi q || asb_nt_smart_win mobile q; } && _pl_qd=1
    case "$_u_qd" in
      ''|auto)
        if [ "$_pl_qd" = "1" ]; then
          _qd_want="-"
          asb_log "apply_net: per-link qdisc override present, global left alone"
        fi
        ;;
    esac
  # "-" is the stand-down: left alone means no write. Empty means no stock value is known, and
  # only that takes the first of the fallback list.
  if [ "$_qd_want" = "-" ]; then
    :
  elif [ -n "$_qd_want" ]; then
    sysctlw net.core.default_qdisc "$_qd_want" 2>/dev/null \
      || sysctl_try net.core.default_qdisc fq_codel fq pfifo_fast
  else
    sysctl_try net.core.default_qdisc fq_codel fq pfifo_fast
  fi

  _cc_avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)"
  case "$_u_cc" in
    ''|auto) _cc_want="$(asb_net_stock_get STOCK_TCP_CC)" ;;
    *)       _cc_want="$_u_cc" ;;
  esac
  # Stand down when a PER-LINK override exists.
  #
  # apply_net runs at boot and again on every reconcile, and it only knows the global key.
  _pl_set=0
  for _plk in net_congestion_wifi net_congestion_mobile; do
    _plv="$(grep -E "^[[:space:]]*$_plk=" "$MODDIR/config/governor.conf" 2>/dev/null \
            | head -1 | sed 's/.*=//' | tr -d ' \r')"
    case "$_plv" in ''|auto) : ;; *) _pl_set=1 ;; esac
  done
  { asb_nt_smart_win wifi cc || asb_nt_smart_win mobile cc; } && _pl_set=1
  case "$_u_cc" in
    ''|auto)
      if [ "$_pl_set" = "1" ]; then
        _cc_want="-"
        asb_log "apply_net: per-link congestion override present, global left alone"
      fi
      ;;
  esac
  # Availability still decides: asking for bbr on a kernel without it would leave the
  # sysctl at whatever it was, and silently. Fall back in the documented order instead.
  if [ "$_cc_want" = "-" ]; then
    :
  elif [ -n "$_cc_want" ] && { [ -z "$_cc_avail" ] || echo "$_cc_avail" | grep -qw "$_cc_want"; }; then
    sysctlw net.ipv4.tcp_congestion_control "$_cc_want"
    [ -e /proc/sys/net/ipv6/tcp_congestion_control ] \
      && sysctlw net.ipv6.tcp_congestion_control "$_cc_want"
  else
    sysctl_try net.ipv4.tcp_congestion_control cubic reno
    [ -e /proc/sys/net/ipv6/tcp_congestion_control ] && sysctl_try net.ipv6.tcp_congestion_control cubic reno
  fi
  case "$ASB_PROFILE" in
    performance) _pca=160; _pss=240 ;;
    battery)     _pca=80;  _pss=110 ;;
    *)           _pca=110; _pss=170 ;;
  esac
  sysctlw net.ipv4.tcp_pacing_ca_ratio $_pca
  sysctlw net.ipv4.tcp_pacing_ss_ratio $_pss
  [ -e /proc/sys/net/ipv6/tcp_ecn ] && sysctlw net.ipv6.tcp_ecn 0
  [ -e /proc/sys/net/ipv6/tcp_rmem ] && sysctlw net.ipv6.tcp_rmem "$_P_TCP_RMEM"
  [ -e /proc/sys/net/ipv6/tcp_wmem ] && sysctlw net.ipv6.tcp_wmem "$_P_TCP_WMEM"
  sysctlw net.ipv4.tcp_moderate_rcvbuf 1
  sysctlw net.ipv4.tcp_rmem "$_P_TCP_RMEM"
  sysctlw net.ipv4.tcp_wmem "$_P_TCP_WMEM"
  sysctlw net.core.rmem_max "$NET_RMEM_MAX"
  sysctlw net.core.wmem_max "$NET_WMEM_MAX"
  sysctlw net.core.optmem_max "$NET_OPTMEM_MAX"
  sysctlw net.ipv4.tcp_fastopen $_P_TCP_FASTOPEN
  sysctlw net.ipv4.tcp_sack 1
  sysctlw net.ipv4.tcp_dsack 1
  sysctlw net.ipv4.tcp_window_scaling 1
  sysctlw net.ipv4.tcp_timestamps 1
  sysctlw net.ipv4.tcp_ecn 0
  sysctlw net.ipv4.tcp_early_retrans 3
  [ -e /proc/sys/net/ipv4/tcp_notsent_lowat ] && sysctlw net.ipv4.tcp_notsent_lowat $_P_TCP_NOTSENT
  sysctlw net.ipv4.udp_rmem_min 65536
  sysctlw net.ipv4.udp_wmem_min 65536
  [ -e /proc/sys/net/ipv6/udp_rmem_min ] && sysctlw net.ipv6.udp_rmem_min 65536
  [ -e /proc/sys/net/ipv6/udp_wmem_min ] && sysctlw net.ipv6.udp_wmem_min 65536
  sysctlw net.ipv4.tcp_slow_start_after_idle 0
  sysctlw net.ipv4.tcp_recovery 1
  sysctlw net.ipv4.tcp_retrans_collapse 0
  sysctlw net.ipv4.tcp_max_orphans 8192
  sysctlw net.ipv4.tcp_rfc1337 1
  [ -n "$_P_UDP_MEM" ] && [ -e /proc/sys/net/ipv4/udp_mem ] && sysctlw net.ipv4.udp_mem "$_P_UDP_MEM"
  # buildfix28: cloud_dns_happy_eyeballs_priority_enabled is a vendor-private,
  # optional key, not a portable network profile control. Recent ColorOS builds reject
  # it or expose no key; leaving DNS Happy Eyeballs to the ROM avoids repeated refused
  # writes and does not claim an unapplied value as active.
  # LPM night/save/fast own the keepalive until their next transition (profile_core asb_apply_net).
  _lpm=""; IFS='|' read -r _lpm _x 2>/dev/null < "${ASB_LPM_MODE_FILE:-/dev/.asb/lpm_mode}"
  case "$_lpm" in night|save|fast) : ;; *) sysctlw net.ipv4.tcp_keepalive_time $_P_TCP_KEEPIDLE ;; esac
  sysctlw net.ipv4.tcp_keepalive_intvl  75
  sysctlw net.ipv4.tcp_keepalive_probes 9
  sysctlw net.ipv4.tcp_fin_timeout          $_P_TCP_FIN
  sysctlw net.ipv4.tcp_no_metrics_save 1
  sysctlw net.core.somaxconn 512
  sysctlw net.ipv4.tcp_max_syn_backlog 2048
  sysctlw net.core.netdev_max_backlog $_P_NET_BACKLOG
  sysctlw net.core.netdev_budget $_P_NET_BUDGET
  sysctlw net.core.netdev_budget_usecs $_P_NET_BUDGET_US
  sysctlw net.core.dev_weight $_P_DEV_WEIGHT
  sysctlw net.core.bpf_jit_enable 1
  sysctlw net.core.bpf_jit_harden 0
  sysctlw net.core.bpf_jit_kallsyms 1
  [ -e /proc/sys/net/netfilter/nf_conntrack_tcp_timeout_established ] && \
  sysctlw net.netfilter.nf_conntrack_tcp_timeout_established 600
  [ -e /proc/sys/net/netfilter/nf_conntrack_buckets ] && \
  sysctlw net.netfilter.nf_conntrack_buckets 16384
  [ -e /proc/sys/net/netfilter/nf_conntrack_tcp_timeout_time_wait ] && \
  sysctlw net.netfilter.nf_conntrack_tcp_timeout_time_wait 30
  [ -e /proc/sys/net/netfilter/nf_conntrack_max ] && \
  sysctlw net.netfilter.nf_conntrack_max 65536
  [ -e /proc/sys/net/core/tstamp_allow_data ] && \
  sysctlw net.core.tstamp_allow_data 1
  sysctlw net.ipv4.ip_no_pmtu_disc 0
  sysctlw net.ipv4.tcp_syncookies 1
  sysctlw net.ipv4.tcp_rfc1337 1
  sysctlw net.ipv4.conf.all.rp_filter 0
  sysctlw net.ipv4.conf.default.rp_filter 0
  sysctlw net.ipv4.ip_nonlocal_bind 1
  [ -e /proc/sys/net/ipv6/ip_nonlocal_bind ] && sysctlw net.ipv6.ip_nonlocal_bind 1
  sysctlw net.ipv4.conf.all.accept_redirects 0
  sysctlw net.ipv4.conf.all.send_redirects 0
  sysctlw net.ipv4.conf.all.secure_redirects 0
  sysctlw net.ipv4.icmp_echo_ignore_broadcasts 1
  sysctlw net.ipv4.icmp_ignore_bogus_error_responses 1
  [ -e /proc/sys/net/ipv6/conf/all/accept_redirects ] && \
    sysctlw net.ipv6.conf.all.accept_redirects 0
  [ -e /proc/sys/net/ipv6/conf/all/accept_ra ] && \
    sysctlw net.ipv6.conf.all.accept_ra 2
  [ -e /proc/sys/net/ipv6/conf/all/accept_ra_mtu ] && \
    sysctlw net.ipv6.conf.all.accept_ra_mtu 1
  [ -e /proc/sys/net/ipv6/conf/default/accept_ra_mtu ] && \
    sysctlw net.ipv6.conf.default.accept_ra_mtu 1
  [ -e /proc/sys/net/ipv6/conf/all/use_tempaddr ] && \
    sysctlw net.ipv6.conf.all.use_tempaddr 2
  [ -e /proc/sys/net/ipv6/conf/default/use_tempaddr ] && \
    sysctlw net.ipv6.conf.default.use_tempaddr 2
  [ -e /proc/sys/net/ipv6/icmp/echo_ignore_anycast ] && \
    sysctlw net.ipv6.icmp.echo_ignore_anycast 1
  [ -e /proc/sys/net/ipv6/icmp/echo_ignore_multicast ] && \
    sysctlw net.ipv6.icmp.echo_ignore_multicast 1
  [ -e /proc/sys/net/ipv6/conf/all/proxy_ndp ] && \
    sysctlw net.ipv6.conf.all.proxy_ndp 1
  sysctlw net.ipv4.conf.all.accept_source_route 0
  [ -e /proc/sys/net/ipv6/conf/all/accept_source_route ] && \
    sysctlw net.ipv6.conf.all.accept_source_route 0
  sysctlw net.ipv4.neigh.default.gc_thresh1 128
  sysctlw net.ipv4.neigh.default.gc_thresh2 512
  sysctlw net.ipv4.neigh.default.gc_thresh3 1024
  [ -e /proc/sys/net/ipv6/neigh/default/gc_thresh1 ] && \
    sysctlw net.ipv6.neigh.default.gc_thresh1 128
  [ -e /proc/sys/net/ipv6/neigh/default/gc_thresh2 ] && \
    sysctlw net.ipv6.neigh.default.gc_thresh2 512
  [ -e /proc/sys/net/ipv6/neigh/default/gc_thresh3 ] && \
    sysctlw net.ipv6.neigh.default.gc_thresh3 1024
}
asb_feature_enabled NET && apply_net
asb_timeline_mark service_network_complete
# ASB:NET:END
apply_wifi_settings() {
  has settings || return 0
  asb_settings_put global nearby_scanning_enabled 0
  # Plan 4 L4: Android Auto holds throttling off - hand it the value instead.
  if [ -f /data/adb/asb/aa_wifi/active ]; then echo 1 > /data/adb/asb/aa_wifi/active 2>/dev/null
  else asb_settings_put global wifi_scan_throttle_enabled 1; fi
  asb_settings_put global wifi_suspend_optimizations_enabled 1
  asb_settings_put global wifi_verbose_logging_enabled 0
}
# Deferred to post-boot: Settings/Wi-Fi service may not be ready during init.
asb_wifi_cc_heal() {
  # One-time heal: older versions ran `force-country-code enabled IT`, which
  if [ -f /data/adb/asb/wifi_cc_forced ]; then
    has cmd && cmd -w wifi force-country-code disabled >/dev/null 2>&1 || true
    rm -f /data/adb/asb/wifi_cc_forced 2>/dev/null || true
  fi
}
# Country heal is invoked by the post-boot connectivity stage below.

apply_wifi_country() {
  # Country from SIM then operator; only a confident 2-letter ISO code. We set
  _cc=""
  for _p in gsm.sim.operator.iso-country gsm.operator.iso-country; do
    _v="$(getprop "$_p" 2>/dev/null | tr '[:lower:]' '[:upper:]' | tr -d ' ')"
    case "$_v" in [A-Z][A-Z]) _cc="$_v"; break ;; esac
  done
  [ -n "$WIFI_COUNTRY" ] && _cc="$WIFI_COUNTRY"   # explicit user override
  [ -n "$_cc" ] || return 0                        # none -> leave it to the modem

  has settings && {
    asb_settings_put global wifi_country_code "$_cc"
  }
}
# Deferred to post-boot: country policy belongs after framework readiness.
apply_wlan0_txqlen() {
  [ -e /sys/class/net/wlan0/tx_queue_len ] || return 0
  _want="${_P_WLAN_TXQLEN:-768}"
  _txq="$(cat /sys/class/net/wlan0/tx_queue_len 2>/dev/null)"
  [ "$_txq" = "$_want" ] && return 0
  echo $_want > /sys/class/net/wlan0/tx_queue_len 2>/dev/null || true
  ip link set wlan0 txqueuelen $_want >/dev/null 2>&1 || true
}
# Deferred to post-boot: wlan0 may not be published yet.
netif_oper_upish() {
  _if="$1"
  [ -n "$_if" ] || return 1
  [ -r "/sys/class/net/$_if/operstate" ] || return 0
  _st="$(cat "/sys/class/net/$_if/operstate" 2>/dev/null)"
  case "$_st" in
    up|dormant|unknown) return 0 ;;
  esac
  return 1
}
netif_carrier_upish() {
  _if="$1"
  [ -n "$_if" ] || return 0
  [ -r "/sys/class/net/$_if/carrier" ] || return 0
  [ "$(cat "/sys/class/net/$_if/carrier" 2>/dev/null)" = "1" ]
}
netif_qdisc_kind() {
  _if="$1"
  has tc || return 1
  [ -n "$_if" ] || return 1
  tc qdisc show dev "$_if" 2>/dev/null | awk 'NR==1{print $2}'
}
apply_netif_qdisc() {
  _if="$1"
  has tc || return 0
  [ -n "$_if" ] || return 0
  ip link show "$_if" >/dev/null 2>&1 || return 0
  netif_oper_upish "$_if" || return 0
  netif_carrier_upish "$_if" || return 0
  _qk="$(netif_qdisc_kind "$_if")"
  case "$_qk" in
    fq_codel|fq) return 0 ;;
    mq)
      tc qdisc show dev "$_if" 2>/dev/null | while read -r line; do
        _parent="$(echo "$line" | grep -oE 'parent [0-9a-f]+:[0-9a-f]+' | awk '{print $2}')"
        [ -n "$_parent" ] || continue
        tc qdisc replace dev "$_if" parent "$_parent" fq_codel >/dev/null 2>&1 || true
      done
      return 0
      ;;
  esac
  tc qdisc replace dev "$_if" root fq_codel >/dev/null 2>&1 || \
    tc qdisc replace dev "$_if" root fq >/dev/null 2>&1 || true
}
apply_wlan0_qdisc() {
  asb_nt_smart_win wifi q && return 0
  if has tc && ip link show wlan0 >/dev/null 2>&1; then
    if [ "$ASB_PROFILE" = "performance" ]; then
      tc qdisc replace dev wlan0 root $_P_QDISC >/dev/null 2>&1 || apply_netif_qdisc wlan0
    else
      tc qdisc replace dev wlan0 root $_P_QDISC >/dev/null 2>&1 || apply_netif_qdisc wlan0
    fi
  fi
}
apply_mobile_qdisc() {
  for _dev in /sys/class/net/*; do
    [ -e "$_dev" ] || continue
    _if="${_dev##*/}"
    case "$_if" in
      rmnet*|ccmni*)
        asb_nt_smart_win mobile q && continue
        if has tc; then
          # noqueue links (modem-owned rmnet on current Qualcomm kernels) cannot take a
          # root qdisc at all - tc only answers "Operation not supported". Skip the two
          # futile calls; runtime/asb_net_apply.sh reports the link as unsupported.
          tc qdisc show dev "$_if" 2>/dev/null | grep -q 'qdisc noqueue' || \
            tc qdisc replace dev "$_if" root "$_P_QDISC" >/dev/null 2>&1 || apply_netif_qdisc "$_if"
        else
          apply_netif_qdisc "$_if"
        fi ;;

    esac
  done
}
# Qdisc setup is deferred to post-boot connectivity.
# ASB:WIFI:BEGIN
apply_wifi_pm() {
  wait_path /sys/class/net/wlan0 10 || return 0
  _wt=0
  while [ $_wt -lt 15 ]; do
    _wst="$(cat /sys/class/net/wlan0/operstate 2>/dev/null)"
    case "$_wst" in up|dormant|unknown) break ;; esac
    sleep 1
    _wt=$((_wt+1))
  done
  case "$_P_WLAN_PM" in
    0)
      iw dev wlan0 set power_save off >/dev/null 2>&1 || true
      sleep 0.5
      iw dev wlan0 set power_save off >/dev/null 2>&1 || true
      writef_retry /sys/module/wlan/parameters/wlan_pm 0 2 0.06 || true
      asb_persist_safe persist.vendor.wlan.scan_throttle 0
      asb_persist_safe persist.vendor.wlan.powersave 0
      [ -e /sys/module/wlan/parameters/wlan_pm ] && writef_retry /sys/module/wlan/parameters/wlan_pm 0 2 0.06 || true
      ;;
    1)
      iw dev wlan0 set power_save on >/dev/null 2>&1 || true
      sleep 0.5
      iw dev wlan0 set power_save on >/dev/null 2>&1 || true
      writef_retry /sys/module/wlan/parameters/wlan_pm 1 2 0.06 || true
      asb_persist_safe persist.vendor.wlan.scan_throttle 1
      asb_persist_safe persist.vendor.wlan.powersave 1
      [ -e /sys/module/wlan/parameters/wlan_pm ] && writef_retry /sys/module/wlan/parameters/wlan_pm 1 2 0.06 || true
      ;;
    *)
      # "auto" (Smart, Balanced, Stock) leaves the radio as the ROM set it, as on a profile switch.
      # Turning it on here overrode "Wi-Fi power saving: Off" on a phone whose ROM keeps it off, and
      # was then recorded as the ROM's own state. Only "always" asks for it with the screen on; the
      # notes are those of smart_dynamic_tune.sh, which otherwise acts at the first screen-off.
      if grep -qE '^[[:space:]]*wifi_powersave=always' "$MODDIR/config/governor.conf" 2>/dev/null \
         && [ "$(iw dev wlan0 get power_save 2>/dev/null | grep -oE 'on|off' | head -n 1)" = off ]; then
        _wpd="${ASB_DATA_DIR:-/data/adb/asb}"
        grep -qxE 'on|off' "$_wpd/wifipm_baseline" 2>/dev/null || echo off > "$_wpd/wifipm_baseline" 2>/dev/null
        echo off > "$_wpd/wifipm_restore" 2>/dev/null
        iw dev wlan0 set power_save on >/dev/null 2>&1 || true
      fi
      ;;
  esac
}
# Deferred to post-boot: this function waits for wlan0/operstate.
apply_wifi_dtim() {
  asb_has_risky_vendor_stack && return 0
  case "$ASB_PROFILE" in
    battery) iw dev wlan0 set listen-interval 10 >/dev/null 2>&1 || true ;;
    performance) iw dev wlan0 set listen-interval 2 >/dev/null 2>&1 || true ;;
    *) iw dev wlan0 set listen-interval 4 >/dev/null 2>&1 || true ;;
  esac
  writef_retry /sys/module/wlan/parameters/enable_connected_scan_result 0 2 0.06 || true
}
# Deferred to post-boot with the Wi-Fi power policy.
# Receive steering has one owner, runtime/asb_net_offload.sh (net_rps). A default mask written
# here at every boot put wlan0 and all rmnet links on cores 2-7 - the prime cores and the modem's
# own packet path included - while the setting said Stock, and over the user's own choice.

# ASB:WIFI:END
# This retry can wait up to two minutes for a link. It is callable from the post-boot
# worker only, never launched during the init/service startup path.
asb_wifi_link_reassert() {
  # Only one post-boot reassert may own wlan0 at a time.  The old 120-second wait could leave
  # multiple delayed workers alive across profile/reconcile changes, each rewriting qdisc later.
  _lock="/data/adb/asb/wifi_reassert.lock"
  mkdir -p /data/adb/asb 2>/dev/null || return 0
  mkdir "$_lock" 2>/dev/null || { asb_log "wifi reassert: already running"; return 0; }
  trap 'rmdir "$_lock" 2>/dev/null || true' EXIT INT TERM

  _skip_wlan_wait=0
  if has settings; then
    _wifi_on="$(settings get global wifi_on 2>/dev/null)"
    case "$_wifi_on" in 0|disabled|false) _skip_wlan_wait=1 ;; esac
  fi
  [ "$_skip_wlan_wait" = "1" ] && return 0
  # No wlan0 after ten seconds means Wi-Fi is intentionally absent/down on this boot; do not
  # retain a two-minute sleeper solely to retry a non-critical queue policy.
  wait_path /sys/class/net/wlan0 10 || { asb_log "wifi reassert: wlan0 unavailable"; return 0; }
  t=0
  while [ "$t" -lt 30 ]; do
    st="$(cat /sys/class/net/wlan0/operstate 2>/dev/null)"
    case "$st" in up|dormant) break ;; esac
    sleep 2
    t=$((t+2))
  done
  case "${st:-}" in up|dormant) ;; *) asb_log "wifi reassert: link not ready after ${t}s"; return 0 ;; esac
  asb_feature_enabled WIFI && apply_wlan0_txqlen
  asb_feature_enabled WIFI && apply_wlan0_qdisc
  q="$(cat /sys/class/net/wlan0/tx_queue_len 2>/dev/null)"
  [ "$q" = "${_P_WLAN_TXQLEN:-1024}" ] || asb_log "wifi reassert: queue policy not accepted"
}
# ASB:GPS:BEGIN
apply_gps_hygiene() {
  # buildfix28: leave assisted GPS, XTRA download endpoints and NTP server selection
  # to the ROM. These are optional vendor/network-policy settings, not a safe universal
  # GNSS repair: current ColorOS builds reject several of them, and replacing a user's
  # or carrier's endpoint choices has no verified accuracy or battery benefit. Retire
  # every active writer rather than filtering their refusal evidence in diagnostics.
  return 0
}
# GPS settings are applied with deferred connectivity after boot completion.
asb_timeline_mark service_connectivity_complete
# ASB:GPS:END
# ASB:AUDIO:BEGIN
apply_audio_runtime() {
  if [ "${AUDIO_EQ_COMPAT:-0}" = "1" ]; then
    setprop ro.audio.bt.connect.disable.mute true 2>/dev/null || true
    asb_persist_safe persist.audio.uhqa 0
    asb_persist_safe persist.vendor.audio.uhqa false
    setprop af.resampler.quality 0 2>/dev/null || true
    return
  fi
  asb_persist_safe persist.audio.hifi.int_codec true
  asb_persist_safe persist.vendor.audio.hifi.int_codec true
  setprop ro.audio.bt.connect.disable.mute true 2>/dev/null || true
  asb_persist_safe persist.vendor.audio.aec_ref.enable false
  setprop vendor.audio.feature.aec_ref.enable false 2>/dev/null || true

  if [ "${AUDIO_AGGRESSIVE:-0}" = "1" ]; then
    setprop ro.audio.hifi true 2>/dev/null || true
    setprop ro.vendor.audio.hifi true 2>/dev/null || true
    asb_persist_safe persist.audio.hifi true
    asb_persist_safe persist.vendor.audio.hifi true
    asb_persist_safe persist.audio.uhqa 1
    asb_persist_safe persist.vendor.audio.uhqa true
    asb_persist_safe persist.vendor.audio.power.save.setting 1
    # 255 is outside the platform enum and is silently rejected on current OPlus audio
    # stacks. Keep DEFAULT (0), which is the same validated policy as asb_audio_apply.sh.
    setprop af.resampler.quality 0 2>/dev/null || true
    setprop audio.offload.min.duration.secs 20 2>/dev/null || true
    setprop vendor.audio.offload.min.duration.secs 20 2>/dev/null || true
    setprop audio.offload.buffer.size.kb 256 2>/dev/null || true
    setprop vendor.audio.offload.buffer.size.kb 256 2>/dev/null || true
  fi
}
# AUDIO=1 exposes manual WebUI controls; it is not consent to rewrite the audio HAL on every
# boot.  A user action records audio_user_policy_enabled and is restored later, after Android is
# ready, through asb_audio_apply.sh in no-restart mode.
if asb_audio_boot_policy_enabled; then
  asb_log "audio runtime: explicit user policy deferred until boot_completed"
else
  asb_log "audio runtime: default ROM policy retained (no WebUI audio intent)"
fi
# ASB:AUDIO:END
# These legacy deletions alter audio HAL policy and therefore follow the same
# explicit AUDIO/device-pack gate as the runtime audio configuration.
# Do not delete HAL suspend policy automatically.  It affects power/call routing and must be
# left to the ROM unless a dedicated, reversible user action is implemented with a baseline.
# Screen state for the resident loops, from the governor instead of the framework.
#
# Each loop asked `dumpsys deviceidle get screen` on every pass: a process spawn plus a binder
# call into system_server, about 30 an hour from the network watcher alone with the screen on.
# The governor already knows the screen state and writes it as screen=0/1 into /dev/.asb/state
# on every tick, so reading that file answers the same question for free.
#
# The file is trusted only while fresh. The governor rewrites it each tick (60 s at most even
# in quiet night cadence); if it is older than 3 minutes - governor stopped, or the phone just
# resumed and has not ticked yet - the framework is asked as before. Output keeps the same
# true/false words the callers already match.
asb_screen_state() {
  _ss_f=/dev/.asb/state
  _ss_m="$(stat -c %Y "$_ss_f" 2>/dev/null)"
  _ss_n="$(date +%s 2>/dev/null)"
  case "$_ss_m$_ss_n" in *[!0-9]*|'') _ss_m=0 ;; esac
  if [ "${_ss_m:-0}" -gt 0 ] && [ $(( _ss_n - _ss_m )) -le 180 ] 2>/dev/null; then
    case "$(grep -m1 '^screen=' "$_ss_f" 2>/dev/null | cut -d= -f2)" in
      1) echo true;  return 0 ;;
      0) echo false; return 0 ;;
    esac
  fi
  dumpsys deviceidle get screen 2>/dev/null
}

# ASB:BG_TRIM:BEGIN

_BG_TRIM_NEVER="
com.android.systemui
com.android.bluetooth
com.google.android.bluetooth
com.android.server.telecom
com.android.launcher3
net.oneplus.launcher
com.oneplus.launcher
com.android.inputmethod.latin
com.google.android.inputmethod.latin
com.touchtype.swiftkey
com.android.dialer
com.google.android.dialer
com.oneplus.camera
com.oplus.camera
com.android.camera2
com.google.android.apps.maps
com.waze
"

_BG_TRIM_MESSENGER="
com.whatsapp
org.telegram.messenger
org.thunderdog.challegram
com.viber.voip
com.facebook.orca
com.facebook.mlite
com.discord
com.signal.android
org.thoughtcrime.securesms
com.skype.raider
com.tencent.mm
com.microsoft.teams
"

_BG_TRIM_RECENT_WORKSET="
com.adobe.lrmobile
com.adobe.photoshopmix
com.google.android.apps.photos
com.spotify.music
com.aspiro.tidal
com.deezer.android.app
com.google.android.youtube.music
"

# The stock device gallery (AOSP/ColorOS/OnePlus) is deliberately NOT pinned to working_set
# like the cloud photo/music apps above. Fleet eternal logs showed its media-scan running as
# a JobScheduler job that holds a long partial wakelock for minutes at a time while the screen
# is off/idle - a top live screen-off wakelock holder on many OnePlus/ColorOS devices and a
# direct drag on deep-sleep. Pinning it to working_set is exactly what keeps that scan eligible
# to run. Instead it gets the same usage-aware demotion the heavy list uses: demote_idle only
# lowers an app Android itself already judges idle (bucket >= frequent), so a gallery the user
# actually opens (active/working_set) is left untouched, while an unused one falls to rare and
# its scan jobs are deferred. Fully reversible through bg_buckets_orig.
_BG_TRIM_GALLERY="
com.android.gallery3d
com.coloros.gallery3d
com.oneplus.gallery
"

_BG_TRIM_HEAVY="
com.facebook.katana
com.instagram.android
com.snapchat.android
com.zhiliaoapp.musically
com.ss.android.ugc.trill
com.netflix.mediaclient
com.amazon.mShop.android.shopping
com.aliexpress.buyer
com.heytap.htms
com.heytap.pictorial
com.heytap.market
"

_BG_TRIM_DISABLE="
com.oplus.midas
com.oplus.olc
com.oplus.crashbox
com.oplus.logkit
"

asb_bg_trim_is_top() {
  local _pkg="$1"
  local _top
  _top=$(dumpsys activity activities 2>/dev/null \
    | grep -m1 'topResumedActivity\|mResumedActivity' \
    | grep -oE '[a-z][a-z0-9_.]+/[a-zA-Z0-9_.$]+' \
    | head -1 | cut -d/ -f1)
  [ "$_top" = "$_pkg" ]
}

asb_bg_trim_screen_off() {
  local _state
  _state=$(dumpsys power 2>/dev/null \
    | grep -m1 'mWakefulness=' | cut -d= -f2)
  case "$_state" in
    Asleep|Dozing) return 0 ;;
    *) return 1 ;;
  esac
}

asb_bg_trim_pkg() {
  local _pkg="$1" _level="$2"
  grep -qxF "$_pkg" "${ASB_DOZE_KEEP:-/data/adb/asb/doze_whitelist_keep}" 2>/dev/null && return 0
  # Smart V8 (T2): the working set in force (the user's pins; Smart's picks once it acts) is never trimmed.
  grep -qxF "$_pkg" "${ASB_WS_FILE:-/data/adb/asb/smart_working_set}" 2>/dev/null && return 0
  asb_bg_trim_is_top "$_pkg" && return 0
  local _pids
  _pids=$(pidof "$_pkg" 2>/dev/null)
  _pids="$_pids $(ps -A -o PID,NAME 2>/dev/null | awk -v p="$_pkg" \
    '$2==p || index($2, p":")==1 {print $1}' | tr '\n' ' ')"
  _pids=$(echo "$_pids" | tr ' ' '\n' | sort -u | grep -v '^$' | tr '\n' ' ')
  [ -z "$_pids" ] && return 0
  local _pid
  for _pid in $_pids; do
    [ "$_pid" -gt 100 ] 2>/dev/null && \
      am send-trim-memory --user 0 "$_pid" "$_level" >/dev/null 2>&1
  done
}

# Record each app's bucket the first time ASB moves it, so it can be handed back.
#
# A bucket set from the shell is "forced by user": Android keeps it until something forces
# it again. uninstall.sh never restored these, so Instagram, Facebook, TikTok and the rest
# of the heavy list stayed in "rare" after ASB was removed - jobs and alarms batched to a
# few times a day, notifications late - with nothing left on the phone to explain it.
# Only installed packages are recorded (get-standby-bucket answers a number for those).
ASB_BG_BUCKETS_ORIG=/data/adb/asb/bg_buckets_orig
asb_bg_bucket_set() {   # <pkg> <bucket>
  local _cur
  if ! grep -q "^$1|" "$ASB_BG_BUCKETS_ORIG" 2>/dev/null; then
    _cur="$(am get-standby-bucket "$1" 2>/dev/null | tr -dc '0-9')"
    case "$_cur" in
      ''|*[!0-9]*) return 0 ;;   # not installed for this user
    esac
    mkdir -p /data/adb/asb 2>/dev/null
    echo "$1|$_cur" >> "$ASB_BG_BUCKETS_ORIG" 2>/dev/null
  fi
  am set-standby-bucket "$1" "$2" >/dev/null 2>&1 || true
}
# Put every recorded bucket back. 5 (exempted) and 50+ (never) cannot be set from the
# shell; those apps are left alone rather than forced somewhere they never were.
asb_bg_bucket_restore() {
  [ -f "$ASB_BG_BUCKETS_ORIG" ] || return 1
  local _rp _rb
  while IFS='|' read -r _rp _rb; do
    [ -n "$_rp" ] || continue
    case "$_rb" in 10|20|30|40|45) am set-standby-bucket "$_rp" "$_rb" >/dev/null 2>&1 || true ;; esac
  done < "$ASB_BG_BUCKETS_ORIG"
  rm -f "$ASB_BG_BUCKETS_ORIG" 2>/dev/null
  return 0
}

asb_bg_trim_apply_buckets() {
  local _p
  for _p in $_BG_TRIM_MESSENGER; do
    asb_bg_bucket_set "$_p" active
  done
  for _p in $_BG_TRIM_RECENT_WORKSET; do
    asb_bg_bucket_set "$_p" working_set
  done
  for _p in $_BG_TRIM_HEAVY; do
    asb_bg_bucket_demote_idle "$_p" rare
  done
  # Stock device gallery: demote only when Android already calls it idle, so its screen-off
  # media-scan wakelock stops firing without ever touching a gallery the user is using.
  for _p in $_BG_TRIM_GALLERY; do
    asb_bg_bucket_demote_idle "$_p" rare
  done
}

# Demote a heavy app only when Android itself says it is not in daily use.
#
# The heavy list is a list of apps that are expensive in the background, not of apps the
# user does not use. Forcing "rare" on Instagram for someone who opens it fifty times a
# day batches its jobs and alarms to a few windows a day - DMs arrive late - for no saving
# Android would not make on its own an hour later. The current bucket is Android's own
# usage verdict: active (10) and working_set (20) mean "used today", so those are left
# exactly where they are. frequent (30) and below are demoted. The check repeats on every
# pass, so an app the user starts using again is left alone from then on.
asb_bg_bucket_demote_idle() {   # <pkg> <bucket>
  local _cur
  grep -qxF "$1" "${ASB_DOZE_KEEP:-/data/adb/asb/doze_whitelist_keep}" 2>/dev/null && return 0
  grep -qxF "$1" "${ASB_WS_FILE:-/data/adb/asb/smart_working_set}" 2>/dev/null && return 0   # Smart V8 (T2)
  _cur="$(am get-standby-bucket "$1" 2>/dev/null | tr -dc '0-9')"
  case "$_cur" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_cur" -ge 30 ] 2>/dev/null || return 0
  asb_bg_bucket_set "$1" "$2"
}

asb_bg_trim_apply_memcg() {
  local _cg="${ASB_CGROUP_ROOT:-/sys/fs/cgroup}"
  [ -d "$_cg" ] || return 0
  command -v asb_pkg_uid >/dev/null 2>&1 || . "$MODDIR/runtime/asb_procstate.sh" 2>/dev/null || return 0
  [ -e "$_cg/cgroup.controllers" ] || return 0

  # Android 15+ memcg v2 keeps per-app groups under apps/ (apps/uid_N/pid_M), not at the root.
  local _pkg _uid _path _r _n=0
  for _pkg in $_BG_TRIM_NEVER $_BG_TRIM_MESSENGER; do
    _uid=$(asb_pkg_uid "$_pkg")
    case "$_uid" in ''|*[!0-9]*) continue ;; esac
    _path=""
    for _r in "$_cg" "$_cg/apps"; do
      [ -e "$_r/uid_${_uid}/memory.low" ] && { _path=$_r/uid_${_uid}; break; }
    done
    [ -n "$_path" ] || continue
    [ -w "$_path/memory.low" ] && echo 67108864 > "$_path/memory.low" 2>/dev/null \
      && [ "$_path" = "$_cg/apps/uid_${_uid}" ] && _n=$((_n + 1))
  done
  # A child's memory.low is capped by its parent's protection, and apps/ ships 0: without
  # this the children's 64 MB protect nothing. A value someone else set is left alone.
  if [ "$_n" -gt 0 ] && [ -w "$_cg/apps/memory.low" ] && [ "$(cat "$_cg/apps/memory.low" 2>/dev/null)" = 0 ]; then
    echo $((_n * 67108864)) > "$_cg/apps/memory.low" 2>/dev/null
  fi

  # The 256 MB ceiling caps the app whether or not it is on screen - a reel feed held
  # under it reclaims constantly while the user scrolls. Aggressive only; safe keeps the
  # memory.low protection above and nothing else.
  # The apps/ tree never had this cap; reaching it now would switch it on for every aggressive
  # user at once, so it stays on the old root until it is its own opt-in.
  [ "${_bg_level:-safe}" = aggressive ] || return 0
  for _pkg in $_BG_TRIM_HEAVY; do
    _uid=$(asb_pkg_uid "$_pkg")
    case "$_uid" in ''|*[!0-9]*) continue ;; esac
    _path=$_cg/uid_${_uid}
    [ -d "$_path" ] || continue
    [ -w "$_path/memory.high" ] && echo 268435456 > "$_path/memory.high" 2>/dev/null
  done
}

asb_bg_trim_oplus_tune() {
  :
}

asb_bg_trim_gms_wakelock_throttle() {
  has cmd || return 0
  # Stand aside when the user owns this decision.
  #
  # This function and runtime/asb_gms_trim.sh write the same appops. Today the ordering
  # saves us - the runtime script runs later in this file and wins - but that is a
  # coincidence of line numbers, not a design: moving either call would silently undo the
  # user's choice on every boot, and the symptom would be "strict works until I reboot".
  # An explicit check costs one line and cannot be broken by reordering.
  _gms_own="$(grep -E '^[[:space:]]*gms_trim=' "$MODDIR/config/governor.conf" 2>/dev/null \
              | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_gms_own" in
    lite|strict)
      asb_log "bg_trim: gms_trim=${_gms_own} owns the GMS appops, skipping the profile defaults"
      return 0 ;;
  esac
  # Each mode is kept before ASB changes it, so gms_trim=stock and uninstall give back what
  # was there (issue #29), not a blanket "allow".
  command -v asb_appops_set_kept >/dev/null 2>&1 || . "$MODDIR/runtime/asb_appops.sh" 2>/dev/null
  if command -v asb_appops_set_kept >/dev/null 2>&1; then
    asb_appops_set_kept com.google.android.gms RUN_ANY_IN_BACKGROUND allow || true
    asb_appops_set_kept com.google.android.gms WAKE_LOCK allow || true
    asb_appops_set_kept com.google.android.googlequicksearchbox RUN_IN_BACKGROUND ignore || true
    asb_appops_set_kept com.google.android.gms PSEUDO_LOCATION_REPORTING ignore || true
  fi
  am set-standby-bucket com.google.android.gms working_set >/dev/null 2>&1 || true
  am set-standby-bucket com.google.android.googlequicksearchbox rare >/dev/null 2>&1 || true
  if command -v asb_settings_put >/dev/null 2>&1; then
    asb_settings_put global location_background_throttle_interval_ms 1800000
    asb_settings_put global location_background_throttle_proximity_alert_interval_ms 1800000
    # Full-day OP15 logs showed GMS activity-recognition (the ALARM_WAKEUP_ACTIVITY_DETECTION
    # alarm) as a top idle wakeup source — second only to AOD.
    asb_settings_put global activity_recognition_mode 0
    asb_settings_put global gms_activity_recognition_interval_ms 1800000
  fi
}

asb_bg_trim_reclaim_once() {
  local _p _cls
  # Process state first: a heavy app playing audio or showing a foreground notification is
  # in use even when it is not the top activity, and trimming it costs a reload the user
  # notices. Only cached or plain-background processes are asked to give memory back.
  command -v asb_pkg_proc_class >/dev/null 2>&1 || . "$MODDIR/runtime/asb_procstate.sh" 2>/dev/null
  command -v asb_lru_load >/dev/null 2>&1 && asb_lru_load
  for _p in $_BG_TRIM_HEAVY; do
    _cls="$(asb_pkg_proc_class "$_p" 2>/dev/null)"
    case "$_cls" in active|unknown) continue ;; esac
    asb_bg_trim_pkg "$_p" 40
  done
  if asb_bg_trim_screen_off; then
    for _p in $_BG_TRIM_RECENT_WORKSET $_BG_TRIM_GALLERY; do
      asb_bg_trim_pkg "$_p" 20
    done
  fi
}

apply_bg_trim_runtime() {
  # The level the user chose, read from the file: nothing in this script ever set the variable,
  # so every boot ran as "safe" and both "off" and "aggressive" were ignored (log of 23.12).
  local _bg_level
  _bg_level="$(grep -E '^[[:space:]]*BG_TRIM_LEVEL=' "$MODDIR/config/governor.conf" 2>/dev/null \
    | head -1 | sed 's/^[^=]*=//; s/#.*//' | tr -d ' \r')"
  case "$_bg_level" in off|safe|aggressive) : ;; *) _bg_level=safe ;; esac

  # off means do nothing at all.
  #
  # The card offered safe and aggressive only, so the mildest choice available still
  # rewrote app standby buckets and memory.low/high - there was no way to say "leave my
  # background apps alone" short of turning off the whole BG_TRIM feature, which is not
  # in the WebUI. A user who wants ASB for its CPU and thermal work had no opt-out.
  if [ "$_bg_level" = "off" ]; then
    # Hand the buckets back before stepping away.
    #
    # Stopping here without undoing anything would leave every app ASB had moved to rare
    # or working_set sitting there, and Android does not promote a bucket on its own
    # schedule fast enough to notice. uninstall.sh already restores them to active for the
    # same reason, so this mirrors that path.
    #
    # active is where an unmanaged app sits; the scheduler demotes it again on its own if
    # the app really is idle.
    # The recorded buckets when there are any; the blanket reset only for installs from
    # before the record existed.
    if command -v am >/dev/null 2>&1 && asb_bg_bucket_restore; then
      :
    elif command -v am >/dev/null 2>&1 && command -v pm >/dev/null 2>&1; then
      for _bgp in $(pm list packages -3 2>/dev/null | sed 's/^package://'); do
        [ -n "$_bgp" ] || continue
        am set-standby-bucket "$_bgp" active >/dev/null 2>&1 || true
      done
    fi
    asb_log "bg_trim: off - background apps left exactly as Android manages them"
    return 0
  fi

  # "safe" must be genuinely non-disruptive.  Before this guard, the same package disables,
  # vendor-service stops and Wi-Fi switches ran for *every* level; only the six-hour loop was
  # conditional.  That made a safe profile behave as aggressive and could provoke service
  # restarts precisely while Android was finishing a boot.
  if [ "$_bg_level" != "aggressive" ]; then
    asb_bg_trim_apply_buckets
    asb_bg_trim_apply_memcg
    asb_log "bg_trim: level=$_bg_level (non-disruptive)"
    return 0
  fi

  # Package disabling, service stops and forced Wi-Fi discovery changes are not a normal
  # battery optimisation: they can delay notifications, trigger vendor restart loops and make a
  # userspace reboot visibly slower.  Keep the legacy aggressive path available only after an
  # explicit local opt-in, never merely because an old preserved config says "aggressive".
  # Aggressive without the opt-in is not "safe under another name" any more: it adds the
  # parts of the old aggressive path that cost nothing the user can notice -
  #   - the memory ceiling for heavy apps (asb_bg_trim_apply_memcg, aggressive only),
  #   - a re-evaluation every six hours, so an app that fell out of daily use is demoted
  #     without waiting for a reboot, and
  #   - a screen-off memory trim of heavy apps that are cached or idle.
  # It never disables a package, stops a vendor service or touches Wi-Fi scanning; those
  # stay behind the explicit opt-in file below.
  if [ ! -f /data/adb/asb/allow_disruptive_bg_trim ]; then
    asb_bg_trim_apply_buckets
    asb_bg_trim_apply_memcg
    asb_log "bg_trim: aggressive (smart: idle-only demotion, 6 h re-check, screen-off trim; no disruptive steps)"
    asb_bg_trim_periodic
    return 0
  fi

  local _p
  for _p in $_BG_TRIM_DISABLE; do
    if command -v asb_pm_disable >/dev/null 2>&1; then
      asb_pm_disable "$_p"
    else
      pm disable-user --user 0 "$_p" >/dev/null 2>&1 || true
    fi
  done

  stop vendor.oplus.hardware.cammidasservice-V1-service >/dev/null 2>&1 || true
  stop vendor.oplus.hardware.olc2-V3-service           >/dev/null 2>&1 || true

  # Stop debug/crash-dump/telemetry daemons that run in the background but serve no purpose on
  # a user's daily driver.
  # Not the crash recorders: minidump*, mtdoopslog (kernel oops log) and bootstat (boot
  # reason) sleep until something has already gone wrong, cost nothing in normal use, and
  # are what tells a hang from a ROM bug afterwards.
  for _svc in qseelogd wlanramdumpcollector \
              mqsasd poweroff_charger_log ostatsd \
              charge_logger cnss_diag tcpdump; do
    stop "$_svc" >/dev/null 2>&1 || true
  done

  if command -v asb_settings_put >/dev/null 2>&1; then
    asb_settings_put global wifi_scan_always_enabled 0
    asb_settings_put global wifi_wakeup_enabled 0
  else
    asb_settings_put global wifi_scan_always_enabled 0
    asb_settings_put global wifi_wakeup_enabled 0
  fi

  asb_bg_trim_oplus_tune
  asb_bg_trim_gms_wakelock_throttle
  asb_bg_trim_apply_buckets
  asb_bg_trim_apply_memcg
  asb_log "bg_trim: level=$_bg_level (disruptive opt-in)"

  asb_bg_trim_periodic
}

# The six-hour pass, shared by both aggressive variants.
# V66 test35: no loop of its own any more. It kept a shell and a sleep alive for the whole
# uptime; the five-minute pass below now checks every ten minutes of awake time (every
# second pass) - the same cadence - while /dev/.asb/bg_trim_periodic exists. The file holds
# the wall time of the last pass, so the six hours are still WALL time, and it is removed
# exactly where the loop used to stop, so nothing runs once trimming is no longer aggressive.
ASB_BG_PERIODIC="${ASB_BG_PERIODIC:-/dev/.asb/bg_trim_periodic}"
asb_bg_trim_periodic() {
  ( sleep 30; asb_bg_trim_screen_off && asb_bg_trim_reclaim_once ) >/dev/null 2>&1 &
  mkdir -p "${ASB_BG_PERIODIC%/*}" 2>/dev/null
  date +%s > "$ASB_BG_PERIODIC" 2>/dev/null || echo 0 > "$ASB_BG_PERIODIC" 2>/dev/null
}

# One ten-minute check of the six-hour pass; $1 is the wall clock the caller already read.
asb_bg_trim_periodic_tick() {
  [ -f "$ASB_BG_PERIODIC" ] || return 0
  _bgp_last=0
  read -r _bgp_last < "$ASB_BG_PERIODIC" 2>/dev/null
  case "$_bgp_last" in ''|*[!0-9]*) _bgp_last=0 ;; esac
  # Six hours of WALL time: sleep counts only awake time, so a plain "sleep 21600" on a
  # phone that sleeps well spanned days.
  [ $(( $1 - _bgp_last )) -ge 21600 ] 2>/dev/null || return 0
  # Shooting mode (plan K6): the governor's camera guard flag means a camera is streaming
  # with the screen on. The pass waits for the next ten-minute check instead of rewriting
  # standby buckets under the viewfinder; the timestamp is left alone so it is not lost.
  [ -f /dev/.asb/camera_guard ] && return 0
  echo "$1" > "$ASB_BG_PERIODIC" 2>/dev/null
  # Re-read the level: the pass was started at boot and kept forcing buckets every six
  # hours after the user switched trimming off in the WebUI.
  case "$(grep -E '^[[:space:]]*BG_TRIM_LEVEL=' "$MODDIR/config/governor.conf" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r')" in
    off) asb_bg_bucket_restore >/dev/null 2>&1; rm -f "$ASB_BG_PERIODIC"; return 0 ;;
    aggressive) : ;;
    *) rm -f "$ASB_BG_PERIODIC"; return 0 ;;   # back to safe: the boot-time buckets stand, the periodic part stops
  esac
  asb_bg_trim_apply_buckets >/dev/null 2>&1
  if asb_bg_trim_screen_off; then
    asb_bg_trim_reclaim_once >/dev/null 2>&1
  fi
  return 0
}

# BG_TRIM contains package-manager, app-standby, cgroup lookup and vendor-service work.
# It must not run before Android reports boot complete: on the OP15 this entire synchronous
# service interval was 48 seconds after a restored aggressive configuration. The same function
# is invoked from the detached post-boot worker below, preserving every user-selected policy
# without making init/framework startup wait behind it.
asb_feature_enabled BG_TRIM && asb_log "bg_trim: deferred until boot_completed"
asb_timeline_mark service_bgtrim_deferred

# ASB:BG_TRIM:END
apply_bt_runtime() {
  # The user's Off (CPU encoding) is set in post-fs-data; re-enabling offload here undid it.
  case "$(grep -E '^[[:space:]]*bt_a2dp_offload=' "$MODDIR/config/governor.conf" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]')" in
    off|0|false) : ;;
    *)
      asb_persist_safe persist.bluetooth.a2dp_offload.disabled false
      asb_persist_safe persist.vendor.bluetooth.a2dp_offload.disabled false ;;
  esac
  asb_persist_safe persist.bluetooth.a2dp.optional_codecs_enabled 1
  asb_persist_safe persist.vendor.bt.enable.swb true
  asb_persist_safe persist.vendor.qcom.bluetooth.aac_vbr_ctl.enabled true
  # LE Audio is deliberately NOT forced on here, to stay consistent with system.prop (which had
  # the LE Audio / profile / class_of_device forces removed to fix classic-BLE watch pairing —
  # Amazfit / T-Rex Ultra 2 via Zepp).
  # It is dropped anyway so the module never re-forces LE Audio from any layer.
}
asb_bt_policy_enabled && apply_bt_runtime
apply_camera_props_static() {
  # Camera prop layer. IMPORTANT REVERSAL: the known-good debug module that has
  _cp_plat="$(getprop ro.board.platform 2>/dev/null)"
  [ -z "$_cp_plat" ] && _cp_plat="$(getprop ro.hardware.chipname 2>/dev/null)"
  has resetprop || return 0
  resetprop -n persist.camera.tnr.video 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.tnr_cds 0 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.mfnr.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.tnr.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.tnr.video 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.tnr_cds 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.mfnr.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.hdr.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.snapshot.disable 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.preview.ubwc 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.ubwc 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.dual_camera_sat 1 >/dev/null 2>&1 || true
  resetprop -n ro.vendor.audio.camera.bt.record.support true >/dev/null 2>&1 || true
  resetprop -n ro.vendor.audio.camera.loopback.support true >/dev/null 2>&1 || true
  resetprop -n ro.vendor.audio.camera.videorecord.gain true >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.hdr.enable 1 >/dev/null 2>&1 || true
  resetprop -n ro.camera.disableHeicUltraHDR false >/dev/null 2>&1 || true
  resetprop -n persist.camera.dcrf.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.isp.ltm_disable 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.jpeg.dumpqtable 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.jpeg_burst 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.llnoise 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.ltmforseemore 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.max_prev.enable 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.maxgain.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.llnoise 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.maxgain.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.ltmforseemore 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.picturesize.limit.enable false >/dev/null 2>&1 || true
  resetprop -n persist.camera.tn.disable 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.video.ubwc 1 >/dev/null 2>&1 || true
  resetprop -n persist.sys.camera.cameraservice.micompactmemory.enable true >/dev/null 2>&1 || true
  resetprop -n persist.sys.camera.ubwc.enabled 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.dual_camera_sat 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.eis.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.picturesize.limit.enable false >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.preview.ubwc 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.snapshot.disable 0 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.ubwc 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.video.ubwc 1 >/dev/null 2>&1 || true
  resetprop -n ro.camera.disableJpegR false >/dev/null 2>&1 || true
  resetprop -n ro.camera.enableCompositeAPI0JpegR true >/dev/null 2>&1 || true
  resetprop -n ro.vendor.camera.use_srgb_gamma true >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.hfr.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.video.hdr.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.camera.global.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.mct.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.sensor.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.iface.logs 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.isp.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.af.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.aec.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.awb.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.asd.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.afd.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.q3a.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.is.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.stats.haf.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.pproc.debug.mask 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.cpp.debug.mask 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.c2d.debug.mask 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.imglib.logs 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.mmstill.logs 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.debug.enable 0 >/dev/null 2>&1 || true
  resetprop -n persist.camera.kpi.debug 0 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.cpp.duplicate_strip_dump 0 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.cpp.zoom.opt 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.eis.disable 0 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.fdvideo 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.opt_mode.video 2 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.smyuv.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.raw.zsl.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.zsl.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.multiframe.nr.enable 1 >/dev/null 2>&1 || true
  resetprop -n ro.camerax.extensions.enabled true >/dev/null 2>&1 || true
  resetprop -n vendor.camera.algo.jpeghwdecode 1 >/dev/null 2>&1 || true
  resetprop -n vendor.camera.algo.jpeghwencode 1 >/dev/null 2>&1 || true
  resetprop -n vendor.camera.picturesize.limit.enable false >/dev/null 2>&1 || true
  asb_log "camera props: applied static set (79 props)"
}
if asb_feature_enabled CAMERA && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows camera; then
  apply_camera_props_static
else
  asb_log "camera static: skipped on generic/unvalidated device pack"
fi

apply_camera_runtime() {
  # Base camera props — safe on every device. The proven-working OP12 build set
  asb_persist_safe persist.camera.tnr.video 1
  asb_persist_safe persist.vendor.camera.hdr.enable 1
  asb_persist_safe persist.vendor.camera.eis.enable 1
  # OP15 (canoe) ONLY: video HDR, 4K60 EIS, Hasselblad/Explorer are OnePlus 15
  _cam_soc="$(getprop ro.board.platform 2>/dev/null)"
  [ -z "$_cam_soc" ] && _cam_soc="$(getprop ro.hardware.chipname 2>/dev/null)"
  case "$_cam_soc" in
    canoe|sm8850*)
      asb_persist_safe persist.vendor.camera.video.hdr.enable 1
      asb_persist_safe persist.vendor.camera.video.4k60.eis.enable 1
      if has resetprop; then
        resetprop -n ro.vendor.oplus.camera.isSupportExplorer 1 >/dev/null 2>&1 || true
        resetprop -n ro.vendor.oplus.camera.isHasselbladCamera 1 >/dev/null 2>&1 || true
      fi
      ;;
  esac
}
if asb_feature_enabled CAMERA && command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows camera; then
  apply_camera_runtime
  [ -f "$MODDIR/runtime/asb_camera_tools.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_camera_tools.sh" preview apply >/dev/null 2>&1
fi
tune_io_queues() {
  for _b in /sys/block/sd* /sys/block/mmcblk* /sys/block/dm-*; do
    [ -d "$_b/queue" ] || continue
    [ -r "$_b/queue/rotational" ] && [ "$(cat "$_b/queue/rotational" 2>/dev/null)" = "1" ] && continue
    writef "$_b/queue/iostats" 0
    writef "$_b/queue/add_random" 0
    writef "$_b/queue/rq_affinity" 2
  done
  # read_ahead_kb / nr_requests per profile: profile_core.sh, shared with a manual switch.
  asb_apply_io_vm io
}
# ASB:KERNEL:BEGIN
apply_kernel() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  sysctlw kernel.perf_cpu_time_max_percent 25
  if [ -f "$MODDIR/runtime/asb_kernel_controls.sh" ]; then
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_sched_stats >/dev/null 2>&1 || true
  fi
  # kernel.panic and kernel.panic_on_oops are NOT touched any more.
  #
  # Both were written to 0. panic=0 means "after a kernel panic, never reboot - wait
  # forever", and panic_on_oops=0 lets the kernel carry on after an oops with a driver in an
  # undefined state. Neither saves a single milliamp; together they turn a crash the phone
  # would recover from in seconds into a hang that needs a forced restart. An OP12 report
  # fits it exactly: black launcher with only the clock, power key clicks but the screen
  # stays on, the morning alarm never rings, a reboot fixes everything. Whatever the root
  # cause of that night, a phone must not be left wedged by this module - the vendor
  # values apply again from the next boot.
  sysctlw vm.panic_on_oom 0
  writef_retry /proc/sys/kernel/printk_devkmsg off 1 0 || true
  writef_retry /proc/sys/kernel/printk "3 4 1 7" 1 0 || true
  [ -e /proc/sys/kernel/printk_ratelimit ] && \
    sysctlw kernel.printk_ratelimit 1
  [ -e /proc/sys/kernel/printk_ratelimit_burst ] && \
    sysctlw kernel.printk_ratelimit_burst 5
  [ -e /proc/sys/vm/oom_dump_tasks ] && sysctlw vm.oom_dump_tasks 0
  [ -e /proc/sys/debug/exception-trace ] && \
    writef_retry /proc/sys/debug/exception-trace 0 1 0 || true
  [ -e /proc/sys/walt/sched_boost ] && \
    writef_retry /proc/sys/walt/sched_boost 0 1 0 || true
  [ -e /proc/sys/walt/sched_idle_enough ] && \
    writef_retry /proc/sys/walt/sched_idle_enough $_P_IDLE 1 0 || true
  [ -e /proc/sys/walt/sched_idle_enough_clust ] && \
    writef_retry /proc/sys/walt/sched_idle_enough_clust "$_P_IDLEC" 1 0 || true
  # NOTE: per-cluster scaling_min_freq is now set inside apply_cpufreq_caps
  [ -e /proc/sys/walt/sched_cluster_util_thres_pct ] && writef_retry /proc/sys/walt/sched_cluster_util_thres_pct $_P_CLUT 1 0 || true
  [ -e /proc/sys/walt/sched_cluster_util_thres_pct_clust ] && writef_retry /proc/sys/walt/sched_cluster_util_thres_pct_clust "$_P_CLUTC" 1 0 || true
  [ -e /proc/sys/walt/sched_min_task_util_for_colocation ] && writef_retry /proc/sys/walt/sched_min_task_util_for_colocation $_P_COLOC 1 0 || true
  [ -e /proc/sys/walt/sched_busy_hyst_ns ] && writef_retry /proc/sys/walt/sched_busy_hyst_ns $_P_BHYST 1 0 || true
  [ -e /proc/sys/walt/sched_boost ] && writef_retry /proc/sys/walt/sched_boost $_P_SBOOST 1 0 || true
  [ -e /proc/sys/walt/sched_ravg_window_nr_ticks ] && [ ! -e /dev/.asb/walt_ravg_rom ] && writef_retry /proc/sys/walt/sched_ravg_window_nr_ticks $_P_RAVG 2 0.06 || true
  [ -e /proc/sys/walt/sched_pipeline_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_util_thres $_P_PIPE 1 0 || true
  [ -e /proc/sys/walt/sched_pipeline_non_special_task_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_non_special_task_util_thres $_P_PIPEN 1 0 || true
  [ -e /proc/sys/walt/sched_pipeline_special_task_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_special_task_util_thres $_P_PIPES 1 0 || true
  [ -e /proc/sys/walt/sched_ed_boost ] && writef_retry /proc/sys/walt/sched_ed_boost $_P_EDB 1 0 || true
  [ -e /proc/sys/walt/sched_topapp_weight_pct ] && writef_retry /proc/sys/walt/sched_topapp_weight_pct $_P_TOPW 1 0 || true
  [ -e /proc/sys/walt/sched_min_task_util_for_boost ] && writef_retry /proc/sys/walt/sched_min_task_util_for_boost $_P_MINTB 1 0 || true
  # EAS / conservative_pl / suppress_region2: one owner in profile_core.sh, also run on switches.
  asb_apply_kernel_sched
  if [ "$ASB_PROFILE" = battery ]; then
      writef /sys/module/lpm_levels/parameters/sleep_disabled 0 || true
      [ -e /sys/module/printk/parameters/console_suspend ] && writef /sys/module/printk/parameters/console_suspend Y || true
      [ -e /proc/sys/kernel/printk_devkmsg ] && writef /proc/sys/kernel/printk_devkmsg ratelimit || true
      [ -e /sys/module/wakelock/parameters/debug ] && writef /sys/module/wakelock/parameters/debug 0 || true
  fi
  if [ -f "$MODDIR/runtime/asb_kernel_controls.sh" ]; then
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_mglru_min_ttl >/dev/null 2>&1 || true
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_timer_migration "" "$ASB_PROFILE" >/dev/null 2>&1 || true
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_sched_nr_migrate "" "$ASB_PROFILE" >/dev/null 2>&1 || true
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_hrtimer_migration "" "$ASB_PROFILE" >/dev/null 2>&1 || true
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_lpm_prediction "" "$ASB_PROFILE" >/dev/null 2>&1 || true
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_usb_autosuspend >/dev/null 2>&1 || true
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_bore >/dev/null 2>&1 || true
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_fair >/dev/null 2>&1 || true
    sh "$MODDIR/runtime/asb_kernel_controls.sh" apply io_scheduler >/dev/null 2>&1 || true
    [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_rt_boost "" "$ASB_PROFILE" >/dev/null 2>&1 || true
  fi
  tune_io_queues
}
asb_feature_enabled KERNEL && asb_log "boot: kernel/DSP policy deferred until boot_completed"
apply_dsp_compute_boost() {
  [ -e /sys/module/cdsp_loader/parameters/cdsp_load_state ] && \
    writef /sys/module/cdsp_loader/parameters/cdsp_load_state 1 || true
  [ -e /sys/module/adsprpc/parameters/perf_v2 ] && \
    writef /sys/module/adsprpc/parameters/perf_v2 1 || true
  for d in /sys/devices/platform/soc/*remoteproc-cdsp/power \
           /sys/devices/platform/soc/*remoteproc-adsp/power \
           /sys/devices/platform/soc/*cdsp*/power \
           /sys/devices/platform/soc/*adsp*/power; do
    [ -d "$d" ] || continue
    # "auto", not "on".
    #
    # control=on pins the runtime-PM state: the DSP never autosuspends, so an idle phone
    # keeps a compute island powered for nothing. That is the opposite of what a module
    # tuned for battery should leave behind, and nothing restores it - not the profile
    # switch, not uninstall.
    #
    # "auto" is the kernel default and still lets the DSP be woken instantly; the
    # autosuspend delay set below is what actually keeps it up across a burst of work,
    # which is the part worth having.
    [ -w "$d/control" ] && writef "$d/control" auto 2>/dev/null || true
    if [ -w "$d/autosuspend_delay_ms" ]; then
      writef "$d/autosuspend_delay_ms" 2000 2>/dev/null
    fi
  done
}
asb_feature_enabled KERNEL && asb_log "boot: DSP compute policy deferred until boot_completed"
asb_timeline_mark service_media_kernel_deferred
# ASB:KERNEL:END

asb_freq_pick_pct() {
  _dir="$1"; _pct="$2"
  [ -d "$_dir" ] || return 1
  _max="$(cat "$_dir/cpuinfo_max_freq" 2>/dev/null)"
  [ -n "$_max" ] || return 1
  _target=$(( _max * _pct / 100 ))
  _avail="$_dir/scaling_available_frequencies"
    # NEAREST step, not the highest one at or below target.
    #
    # Taking only $1<=t lands the cap on whatever step sits below the target, and
    # frequency tables have gaps. On a OnePlus 13 prime cluster a requested 45%
    # (1944000) landed on 1689600 - 39%, a sixth harder than the number that was
    # actually tuned. Those percentages came from field feedback ("raised: UI stayed
    # janky at 50/44"), so shipping a harder cap than the tuned one is a different
    # setting wearing its name.
    #
    # It feeds back into heat too: a prime pinned below what the work needs pushes
    # that work onto the little cluster for longer, and a phone that stays busy
    # longer stays awake longer. The closer of the two neighbours keeps the error
    # symmetric and small instead of always undershooting.
  if [ -r "$_avail" ]; then
    _pick="$(tr ' ' '
' < "$_avail" | grep -v '^$' | sort -n | awk -v t="$_target" '
      $1<=t { lo=$1; next }
      !hi   { hi=$1 }
      END { if (lo=="") { print hi; exit }
            if (hi=="") { print lo; exit }
            print ((t-lo) <= (hi-t)) ? lo : hi }')"
    [ -n "$_pick" ] || _pick="$(tr ' ' '
' < "$_avail" | grep -v '^$' | sort -n | head -1)"
  else
    _pick="$_target"
  fi
  [ -n "$_pick" ] && echo "$_pick"
}
asb_gpu_pick_pct() {
  _base="/sys/class/kgsl/kgsl-3d0/devfreq"
  [ -d "$_base" ] || return 1
  _avail="$_base/available_frequencies"
  # Percent of the HARDWARE maximum, not of max_freq: max_freq holds the cap ASB itself
  # wrote last, so every apply took a share of the previous cap (44% of 484 MHz -> 222,
  # then -> 160) and Performance's 100% only re-wrote the old cap. Field: gpu_cap lease
  # desired=160000000 on an Adreno 830 whose table tops at 1100000000.
  _max=""
  [ -r "$_avail" ] && _max="$(tr ' ' '\n' < "$_avail" | grep -v '^$' | sort -n | tail -1)"
  [ -n "$_max" ] || _max="$(cat "$_base/max_freq" 2>/dev/null)"
  [ -n "$_max" ] || return 1
  _target=$(( _max * $1 / 100 ))
  if [ -r "$_avail" ]; then
    _pick="$(tr ' ' '
' < "$_avail" | grep -v '^$' | sort -n | awk -v t="$_target" '
      $1<=t { lo=$1; next }
      !hi   { hi=$1 }
      END { if (lo=="") { print hi; exit }
            if (hi=="") { print lo; exit }
            print ((t-lo) <= (hi-t)) ? lo : hi }')"
    [ -n "$_pick" ] || _pick="$(tr ' ' '
' < "$_avail" | grep -v '^$' | sort -n | head -1)"
  else
    _pick="$_target"
  fi
  [ -n "$_pick" ] && echo "$_pick"
}
apply_gpu_caps() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  # Manual profile caps are a lower-priority lease. Do not silently overwrite
  # camera/safety/platform decisions, and keep desired/applied observable.
  command -v asb_arbiter_can_write >/dev/null 2>&1 && ! asb_arbiter_can_write gpu_cap profile && return 0
  command -v asb_arbiter_claim >/dev/null 2>&1 && asb_arbiter_claim gpu_cap profile 30 120 profile_apply || true
  _gbase="/sys/class/kgsl/kgsl-3d0/devfreq"
  # Primary path: devfreq frequency capping (OP13 Adreno 830 and any GPU that
  # populates devfreq/max_freq + available_frequencies).
  if [ -d "$_gbase" ] && [ -n "$(cat "$_gbase/max_freq" 2>/dev/null)" ] && [ -s "$_gbase/available_frequencies" ]; then
    _gmax="$(asb_gpu_pick_pct ${_P_GPU_MAX_PCT:-100})"
    if [ -n "$_gmax" ] && writef_retry "$_gbase/max_freq" "$_gmax" 2 0.06; then
      _gactual="$(cat "$_gbase/max_freq" 2>/dev/null)"
      command -v asb_arbiter_note >/dev/null 2>&1 && asb_arbiter_note gpu_cap profile profile_apply "$_gmax" "${_gactual:--}" applied || true
    fi
    if [ "${_P_GPU_MIN_PCT:-0}" -gt 0 ] 2>/dev/null; then
      _gmin="$(asb_gpu_pick_pct ${_P_GPU_MIN_PCT})"
    else
      _gmin="$(cat "$_gbase/available_frequencies" 2>/dev/null | tr ' ' '\n' | grep -v '^$' | sort -n | head -1)"
      [ -n "$_gmin" ] || _gmin="$(cat "$_gbase/min_freq" 2>/dev/null)"
    fi
    [ -n "$_gmin" ] && writef_retry "$_gbase/min_freq" "$_gmin" 2 0.06 || true
    return 0
  fi
  # Fallback: pwrlevel capping. OP15 Adreno 840 leaves devfreq freq nodes empty
  _pmax_node="/sys/class/kgsl/kgsl-3d0/max_pwrlevel"
  _nlvl="$(cat /sys/class/kgsl/kgsl-3d0/num_pwrlevels 2>/dev/null)"
  if [ -w "$_pmax_node" ] && [ -n "$_nlvl" ] && [ "$_nlvl" -gt 1 ] 2>/dev/null; then
    # The "vendor floor" was a one-time snapshot of max_pwrlevel taken the first time this
    # ran - which is whatever the node held at that moment, ASB's own earlier write
    # included. An OP15 recorded 9 of 18 and kept it for good: every profile apply after
    # that, Performance included, was clamped to level 9 or slower before the governor's
    # first tick, and asbdiag printed it as the vendor's limit. The vendor's real limit is
    # the live thermal level, so that is what is respected now; the stale file goes.
    rm -f /data/adb/asb/gpu_pwrlevel_floor 2>/dev/null
    _vfloor="$(cat /sys/class/kgsl/kgsl-3d0/thermal_pwrlevel 2>/dev/null)"
    case "$_vfloor" in ''|*[!0-9]*) _vfloor=0 ;; esac
    _pct="${_P_GPU_MAX_PCT:-100}"
    [ "$_pct" -gt 100 ] 2>/dev/null && _pct=100
    [ "$_pct" -lt 1 ] 2>/dev/null && _pct=1
    _last=$(( _nlvl - 1 ))
    _lvl=$(( (100 - _pct) * _last / 100 ))
    # Clamp into [vendor_floor .. slowest]: never faster than the vendor cap.
    [ "$_lvl" -lt "$_vfloor" ] 2>/dev/null && _lvl="$_vfloor"
    [ "$_lvl" -gt "$_last" ] 2>/dev/null && _lvl="$_last"
    if writef_retry "$_pmax_node" "$_lvl" 2 0.06; then
      _gactual="$(cat "$_pmax_node" 2>/dev/null)"
      command -v asb_arbiter_note >/dev/null 2>&1 && asb_arbiter_note gpu_cap profile profile_apply "$_lvl" "${_gactual:--}" applied || true
    fi
  fi
}
# One policy's ceiling for the current _P_CPUCAP_L/_P_CPUCAP_B (percent of the cluster's own
# cpuinfo_max_freq, empty = no cap). Sets _rel (first CPU) and _want (kHz); needs _pol_count
# and _top_rel from the caller. Shared by apply_cpufreq_caps and the fix183 precompute, so
# the record the governor reads is computed exactly as the write is.
asb_cap_want_for_policy() {
  _cwp_dir="$1"
  _rel="$(cat "$_cwp_dir/related_cpus" 2>/dev/null | awk '{print $1}')"
  case "$_rel" in ''|*[!0-9]*) _rel=0 ;; esac
  _is_mid=0
  if [ "${_pol_count:-0}" -ge 3 ] && [ "$_rel" -gt "$little_end" ] && [ "$_rel" -lt "${_top_rel:-0}" ]; then
    _is_mid=1
  fi
  # _P_CPUCAP_* are PERCENTS of this cluster's cpuinfo_max_freq (empty = no cap).
  if [ "$_rel" -le "$little_end" ]; then
    _pct="$_P_CPUCAP_L"
  else
    _pct="$_P_CPUCAP_B"
  fi
  if [ "$_is_mid" = "1" ] && [ -n "$_P_CPUCAP_L" ] && [ -n "$_P_CPUCAP_B" ]; then
    # MID cluster (the OP12 policy2 workhorse): cap halfway between the LITTLE
    _hi="$_P_CPUCAP_L"; [ "$_P_CPUCAP_B" -gt "$_hi" ] 2>/dev/null && _hi="$_P_CPUCAP_B"
    _pct="$(( _hi + (100 - _hi) / 2 ))"
  fi
  if [ -z "$_pct" ]; then
    # no cap for this tier — restore the cluster's full hardware ceiling.
    _want="$(cat "$_cwp_dir/cpuinfo_max_freq" 2>/dev/null)"
  elif [ "$_pct" -ge 100 ] 2>/dev/null; then
    _want="$(cat "$_cwp_dir/cpuinfo_max_freq" 2>/dev/null)"
  else
    _want="$(asb_freq_pick_pct "$_cwp_dir" "$_pct")"
  fi
}
apply_cpufreq_caps() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  # Camera deadline and safety owners outrank a manual profile cap. Keep the
  # previous envelope intact rather than lowering it mid-recording.
  [ -f /dev/.asb/camera_guard ] && return 0
  command -v asb_arbiter_can_write >/dev/null 2>&1 && ! asb_arbiter_can_write cpu_cap profile && return 0
  command -v asb_arbiter_claim >/dev/null 2>&1 && asb_arbiter_claim cpu_cap profile 30 120 profile_apply || true
  # Topology-aware capping. 2-cluster SoCs (OP15 canoe, OP13 sun) map cleanly to
  _pol_list="$(ls -d /sys/devices/system/cpu/cpufreq/policy* 2>/dev/null | sort -t'y' -k2 -n)"
  _pol_count="$(echo "$_pol_list" | grep -c .)"
  _top_pol="$(echo "$_pol_list" | tail -1)"
  _top_rel=0
  _shcaps=""   # fix182: what this pass wrote, per policy (published below)
  if [ -n "$_top_pol" ]; then
    _top_rel="$(cat "$_top_pol/related_cpus" 2>/dev/null | awk '{print $1}')"
    case "$_top_rel" in ''|*[!0-9]*) _top_rel=0 ;; esac
  fi
  for _pol_dir in $_pol_list; do
    [ -d "$_pol_dir" ] || continue
    _smax="$_pol_dir/scaling_max_freq"
    [ -w "$_smax" ] || continue
    asb_cap_want_for_policy "$_pol_dir"
    # In Smart mode the governor owns the ceiling - do not overwrite it here.
    #
    # This wrote the profile percentage unconditionally, so every reconcile pass stamped a
    # static per-profile number over whatever the FSM had just decided. Field traces across
    # four devices show the result: the governor owns the cap 11% of the time, 0% on one
    # phone, while "shell" owns 49-70%. All the thermal work - the SUSTAINED ladder, the
    # proportional clamp, the monotonic ratchet - was being overwritten seconds later by a
    # fixed percentage that knows nothing about temperature.
    #
    # The floor below is still written: it is a single-owner value the governor does not
    # REVERTED: handing the ceiling to the governor alone made things worse, not better.
    #
    # The theory was sound - the profile script was stamping a static percentage over the
    # FSM's thermal decisions, and ASB owned the cap only 11% of the time. Removing the
    # shell write should have handed control back.
    #
    # It did the opposite. A capture on the same phone afterwards: ASB ownership fell to 1%,
    # the prime cap sat below 1.2 GHz for 19% of the time, and the user reported stutter in
    # audio, animation, camera and the lock screen - with no improvement in heat or drain.
    # Whatever holds the cap when the shell stops writing, it is not this governor, and the
    # phone ends up slower AND no cooler.
    #
    # Restoring the unconditional write. The ownership problem is real and still unsolved,
    # but it needs to be understood before it is acted on - this was a guess, and it cost
    # the user a day of a stuttering phone.
    _actual=""
    # fix189: a write the kernel took but holds lower is still this profile's request. At
    # boot the vendor's clamp reads every ceiling back under the hardware maximum, so an
    # uncapped Balanced "failed" on both clusters and recorded nothing - and the governor,
    # finding no value for Balanced, never handed back the thermal ceilings it had written.
    _wok=0
    if [ -n "$_want" ]; then
      if writef_retry "$_smax" "$_want" 2 0.06; then _wok=1
      elif [ -w "$_smax" ] && [ "$(cat "$_smax" 2>/dev/null)" -le "$_want" ] 2>/dev/null; then _wok=1
      fi
    fi
    if [ "$_wok" = 1 ]; then
      _actual="$(cat "$_smax" 2>/dev/null)"
      command -v asb_arbiter_note >/dev/null 2>&1 && asb_arbiter_note cpu_cap profile profile_apply "$_want" "${_actual:--}" applied || true
      # Record the ceiling the kernel now holds for us. A read-back above the request is the
      # kernel rounding up to its next step, so that is ours too; one below it is somebody
      # else's clamp at this instant, and recording it would call that clamp ours later.
      _rec="$_want"
      case "$_actual" in ''|*[!0-9]*) : ;; *) [ "$_actual" -gt "$_want" ] 2>/dev/null && _rec="$_actual" ;; esac
      case "$_rec" in ''|*[!0-9]*) : ;; *) _shcaps="${_shcaps}policy${_pol_dir##*policy}=${_rec}
" ;; esac
    fi
    # Per-cluster min-freq floor (single owner, 4-cluster aware). little cluster
    _smin="$_pol_dir/scaling_min_freq"
    if [ -w "$_smin" ]; then
      # Smart owns a dynamic ceiling, but it must not keep the Balanced minimum as a
      # permanent floor. On 6+2 SoCs that pins six little cores at 787 MHz while the
      # user is merely scrolling a feed. Hardware min is topology-specific and lets
      # schedutil raise instantly; manual and Gaming paths retain their profile floor.
      if [ "${ASB_PROFILE:-$PROFILE}" = "smart" ]; then
        _minw="$(cat "$_pol_dir/cpuinfo_min_freq" 2>/dev/null)"
        case "$_minw" in ''|*[!0-9]*) _minw="" ;; esac
      elif [ "$_rel" -le "$little_end" ]; then
        _minw="$CPU_MIN_LITTLE"
      else
        _minw="$CPU_MIN_BIG"
      fi
      if [ -n "$_minw" ]; then
        _minpick="$(asb_pick_nearest_freq "$_pol_dir" "$_minw" 2>/dev/null)"
        [ -z "$_minpick" ] && _minpick="$_minw"
        _curmax_now="$(cat "$_smax" 2>/dev/null)"
        if [ -n "$_curmax_now" ] && [ -n "$_minpick" ] && [ "$_minpick" -gt "$_curmax_now" ] 2>/dev/null; then
          _minpick="$_curmax_now"
        fi
        [ -n "$_minpick" ] && writef_retry "$_smin" "$_minpick" 2 0.06 || true
      fi
    fi
  done
  asb_shell_caps_publish "$_shcaps"
}
# fix182: publish the manual-profile ceilings this shell wrote.
#
# In battery and balanced the governor leaves the CPU ceilings to this file and only adds a
# thermal clamp on top, so it never knew what they were: it judged the live ceiling against
# msm_performance and its own unsent rail, and a whole Battery day was reported as vendor
# clamping (vendor_clamp_1h up to 441) - a count Smart's thermal veto reads, and the governor
# keeps it across a profile switch. The governor, asbdiag and the full-day logkit read this record.
asb_shell_caps_publish() {
  _scp_f="${ASB_SHELL_CAPS_FILE:-/dev/.asb/shell_cpu_caps}"
  _scp_d="${_scp_f%/*}"
  [ -d "$_scp_d" ] || return 0
  _scp_t="$_scp_f.tmp.$$"
  {
    printf 'profile=%s\nscreen_on=%s\nts=%s\n' "${ASB_PROFILE:-${PROFILE:-unknown}}" "${_son:-1}" "$(date +%s 2>/dev/null || echo 0)"
    printf '%s' "$1"
  } > "$_scp_t" 2>/dev/null && mv -f "$_scp_t" "$_scp_f" 2>/dev/null || rm -f "$_scp_t" 2>/dev/null
  return 0
}
# apply_cpufreq_caps must run ONLY via apply_screen_aware_caps, which first sets

asb_screen_on() {
  # Same rule as the governor (fix115): Android's display state 3/4 (doze) is the always-on
  # display, which keeps the backlight lit - screen off, whatever the panel nodes say.
  case "$(getprop debug.tracing.screen_state 2>/dev/null)" in 3|4) return 1 ;; esac
  for _dp in /sys/kernel/oplus_display/panel_power_status               /sys/kernel/oplus_display/disp_on_notify; do
    [ -r "$_dp" ] || continue
    _dpv="$(cat "$_dp" 2>/dev/null)"
    case "$_dpv" in 1|on|ON) return 0 ;; 0|off|OFF) return 1 ;; esac
  done
  # No DRM connector check: card0-DSI-1/status says "connected" whenever the panel exists,
  # screen on or off, so it answered "on" for good and the backlight below was never read -
  # the reconcile loop's screen-off battery network profile could not engage on such phones.
  for _bl in /sys/class/backlight/panel0-backlight/brightness               /sys/class/leds/lcd-backlight/brightness; do
    [ -r "$_bl" ] || continue
    _blv="$(cat "$_bl" 2>/dev/null)"
    [ "${_blv:-0}" -gt 0 ] 2>/dev/null && return 0
    return 1
  done
  dumpsys power 2>/dev/null | grep -q "mHoldingDisplaySuspendBlocker=true"
}
# Which per-device percentage table applies (apply_screen_aware_caps).
asb_cap_dev() {
  _cdv_soc="$(getprop ro.board.platform 2>/dev/null)"
  [ -z "$_cdv_soc" ] && _cdv_soc="$(getprop ro.hardware.chipname 2>/dev/null)"
  case "$_cdv_soc" in
    canoe|sm8850*) echo op15 ;;
    sun|sm8750*)   echo op13 ;;
    pineapple|sm8650*) echo op12 ;;
    *)             echo generic ;;
  esac
}
# The manual-profile percentages: $1 profile, $2 screen on (1/0), $3 device table.
# Sets _P_CPUCAP_L / _P_CPUCAP_B (empty = that tier is not capped); returns 1 for a profile
# the shell does not cap (smart, stock).
asb_manual_cap_pct() {
  _P_CPUCAP_L=""; _P_CPUCAP_B=""
  case "$1" in
    performance)
      # never cap performance: full hardware range on every cluster, every SoC.
      _P_CPUCAP_L=""; _P_CPUCAP_B=""
      ;;
    balanced)
      if [ "$2" -eq 1 ]; then
        # screen-on balanced: light touch; balance comes from WALT/uclamp. OP15
        case "$3" in
          op15) _P_CPUCAP_L=""; _P_CPUCAP_B="" ;;
          op13) _P_CPUCAP_L=72; _P_CPUCAP_B=58 ;;
          op12) _P_CPUCAP_L=78; _P_CPUCAP_B=58 ;;   # MID lifts to ~79%
          *)    _P_CPUCAP_L=72; _P_CPUCAP_B=55 ;;
        esac
      else
        _P_CPUCAP_L=55; _P_CPUCAP_B=45             # screen-off: cheap background
      fi
      ;;
    battery)
      if [ "$2" -eq 1 ]; then
        # screen-on battery: MUST stay usable. Prime is capped for savings but
        case "$3" in
          op15) _P_CPUCAP_L=50; _P_CPUCAP_B=38 ;;
          op13) _P_CPUCAP_L=58; _P_CPUCAP_B=48 ;;   # raised: UI stayed janky at 50/44
          op12) _P_CPUCAP_L=60; _P_CPUCAP_B=45 ;;   # MID lifts to ~72%
          *)    _P_CPUCAP_L=52; _P_CPUCAP_B=40 ;;
        esac
      else
        _P_CPUCAP_L=35; _P_CPUCAP_B=25             # screen-off: aggressive
      fi
      ;;
    *)
      return 1
      ;;
  esac
  return 0
}
# fix183: the screen-on rung of battery and balanced, computed without writing a ceiling.
#
# The governor stays off the CPU ceilings in a manual profile, and the shell re-applied them
# only at boot: with the governor running, a profile switch never reached
# apply_screen_aware_caps. A CPH2747 day switched from Smart to Battery at 11:25 and kept
# Smart's last 1555200/1862400 for 5.5 h - the Battery caps were never written. The records
# below (/dev/.asb/shell_cpu_caps.<profile>) let the governor put a manual profile's own
# ceilings in place the moment it switches, and give back what it wrote under a thermal cap
# or a cooldown, before the shell's next pass arrives.
asb_shell_caps_precompute() {
  _scq_f="${ASB_SHELL_CAPS_FILE:-/dev/.asb/shell_cpu_caps}"
  [ -d "${_scq_f%/*}" ] || return 0
  _scq_sl="${_P_CPUCAP_L:-}"; _scq_sb="${_P_CPUCAP_B:-}"
  _pol_list="$(ls -d /sys/devices/system/cpu/cpufreq/policy* 2>/dev/null | sort -t'y' -k2 -n)"
  _pol_count="$(echo "$_pol_list" | grep -c .)"
  _top_pol="$(echo "$_pol_list" | tail -1)"
  _top_rel=0
  [ -n "$_top_pol" ] && _top_rel="$(cat "$_top_pol/related_cpus" 2>/dev/null | awk '{print $1}')"
  case "$_top_rel" in ''|*[!0-9]*) _top_rel=0 ;; esac
  for _scq_p in battery balanced; do
    asb_manual_cap_pct "$_scq_p" 1 "$1" || continue
    _scq_body=""
    for _pol_dir in $_pol_list; do
      [ -d "$_pol_dir" ] || continue
      asb_cap_want_for_policy "$_pol_dir"
      case "$_want" in ''|*[!0-9]*) continue ;; esac
      _scq_body="${_scq_body}policy${_pol_dir##*policy}=${_want}
"
    done
    [ -n "$_scq_body" ] || continue
    _scq_t="$_scq_f.$_scq_p.tmp.$$"
    {
      printf 'profile=%s\nscreen_on=1\nts=%s\nprecomputed=1\n' "$_scq_p" "$(date +%s 2>/dev/null || echo 0)"
      printf '%s' "$_scq_body"
    } > "$_scq_t" 2>/dev/null && mv -f "$_scq_t" "$_scq_f.$_scq_p" 2>/dev/null || rm -f "$_scq_t" 2>/dev/null
  done
  _P_CPUCAP_L="$_scq_sl"; _P_CPUCAP_B="$_scq_sb"
  return 0
}
apply_screen_aware_caps() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  asb_feature_enabled CPU || return 0
  asb_load_profile
  _son=0
  asb_screen_on && _son=1
  # fix182: the screen-off rung only where something will lift it again.
  #
  # runtime/asb_reconcile.sh re-applies these caps on a screen change only while the
  # governor is NOT running - with it running the screen-off side belongs to the governor's
  # own cooldown clamp, which a shell write must not overwrite - and in battery/balanced the
  # governor never writes the CPU ceiling itself. So a screen-off rung written here with the
  # governor up (a boot that finishes after the screen timed out, the fallback reconcile
  # loop at night) stayed after the screen came back on: OP15 battery 35/25 %, the prime at
  # 1152000 kHz, on a phone in use, until the next profile change. A full-day OP15 Battery
  # capture shows the other half of the same fact: every screen-off sample held the
  # screen-on 1785600/1747200, the screen-off rung never reached the hardware at all.
  # With the governor running the screen-on rung is the only one that is safe to leave.
  _rung_note=""
  if [ "$_son" -eq 0 ] && command -v asb_governor_running >/dev/null 2>&1 && asb_governor_running; then
    _son=1
    _rung_note=" (screen off, but the governor is running and nothing would restore the screen-on rung - kept it)"
  fi
  # Caps are PERCENT of each cluster's own cpuinfo_max_freq (apply_cpufreq_caps
  _dev="$(asb_cap_dev)"
  CPU_CAP_LITTLE=""; CPU_CAP_BIG=""
  # fix183: every manual profile's screen-on rung is recorded first, whatever profile runs -
  # Smart included, because a switch from Smart to Battery is the switch users make.
  asb_shell_caps_precompute "$_dev"
  asb_manual_cap_pct "$ASB_PROFILE" "$_son" "$_dev" || return 0
  apply_cpufreq_caps
  asb_log "screen_aware_caps: dev=$_dev profile=$ASB_PROFILE screen_on=$_son cap_l=${_P_CPUCAP_L:-(none)} cap_b=${_P_CPUCAP_B:-(none)}${_rung_note}"
}
asb_feature_enabled CPU && asb_log "boot: GPU cap policy deferred until boot_completed"
apply_walt_live() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  asb_feature_enabled CPU || return 0
  [ -d /proc/sys/walt ] || return 0
  [ -e /proc/sys/walt/sched_ravg_window_nr_ticks ] && [ ! -e /dev/.asb/walt_ravg_rom ] && writef_retry /proc/sys/walt/sched_ravg_window_nr_ticks "$RAVG_TICKS" 2 0.06 || true
  [ -e /proc/sys/walt/sched_idle_enough ] && writef_retry /proc/sys/walt/sched_idle_enough "$WALT_IDLE" 2 0.06 || true
  [ -e /proc/sys/walt/sched_idle_enough_clust ] && writef_retry /proc/sys/walt/sched_idle_enough_clust "$WALT_IDLE_CLUST" 2 0.06 || true
  [ -e /proc/sys/walt/sched_cluster_util_thres_pct ] && writef_retry /proc/sys/walt/sched_cluster_util_thres_pct "$WALT_CLUSTER" 2 0.06 || true
  [ -e /proc/sys/walt/sched_cluster_util_thres_pct_clust ] && writef_retry /proc/sys/walt/sched_cluster_util_thres_pct_clust "$WALT_CLUSTER_CLUST" 2 0.06 || true
  [ -e /proc/sys/walt/sched_min_task_util_for_colocation ] && writef_retry /proc/sys/walt/sched_min_task_util_for_colocation "$WALT_COLOC" 2 0.06 || true
  [ -e /proc/sys/walt/sched_pipeline_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_util_thres "$WALT_PIPE" 2 0.06 || true
  [ -e /proc/sys/walt/sched_pipeline_non_special_task_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_non_special_task_util_thres "$WALT_PIPE_NONSP" 2 0.06 || true
  [ -e /proc/sys/walt/sched_pipeline_special_task_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_special_task_util_thres "$WALT_PIPE_SP" 2 0.06 || true
  [ -e /proc/sys/walt/sched_busy_hyst_ns ] && writef_retry /proc/sys/walt/sched_busy_hyst_ns "$WALT_BUSY_HYST" 2 0.06 || true
  [ -e /proc/sys/walt/sched_ed_boost ] && writef_retry /proc/sys/walt/sched_ed_boost "$WALT_ED_BOOST" 2 0.06 || true
  [ -e /proc/sys/walt/sched_topapp_weight_pct ] && writef_retry /proc/sys/walt/sched_topapp_weight_pct "$WALT_TOPAPP_WEIGHT" 2 0.06 || true
  [ -e /proc/sys/walt/sched_min_task_util_for_boost ] && writef_retry /proc/sys/walt/sched_min_task_util_for_boost "$WALT_BOOST_MIN_UTIL" 2 0.06 || true
  [ -e /proc/sys/walt/sched_boost ] && writef_retry /proc/sys/walt/sched_boost "$WALT_SCHED_BOOST" 2 0.06 || true
}
apply_idle() {
  writef /sys/module/lpm_levels/parameters/sleep_disabled 0
  [ -w /sys/class/kgsl/kgsl-3d0/idle_timer ] &&     echo $_P_GTMR > /sys/class/kgsl/kgsl-3d0/idle_timer 2>/dev/null || true
  writef_retry /sys/class/kgsl/kgsl-3d0/force_rail_on 0 2 0.06 || true
  writef_retry /sys/class/kgsl/kgsl-3d0/force_clk_on  0 2 0.06 || true
  writef_retry /sys/class/kgsl/kgsl-3d0/force_bus_on  0 2 0.06 || true
  [ -w /sys/class/kgsl/kgsl-3d0/force_no_nap ] && \
    writef_retry /sys/class/kgsl/kgsl-3d0/force_no_nap "${GPU_FORCE_NO_NAP:-0}" 2 0.06 || true
  [ -w /sys/class/kgsl/kgsl-3d0/bus_split ] && [ -n "$GPU_BUS_SPLIT" ] && \
    writef_retry /sys/class/kgsl/kgsl-3d0/bus_split "$GPU_BUS_SPLIT" 2 0.06 || true
  [ -w /sys/class/kgsl/kgsl-3d0/throttling ] && [ -n "$GPU_THROTTLING" ] && \
    writef_retry /sys/class/kgsl/kgsl-3d0/throttling "$GPU_THROTTLING" 2 0.06 || true
  [ -w /sys/class/kgsl/kgsl-3d0/pwrscale/policy/governor ] &&     echo msm-adreno-tz > /sys/class/kgsl/kgsl-3d0/pwrscale/policy/governor 2>/dev/null || true
}
asb_feature_enabled CPU && apply_idle

# ASB:CPU:BEGIN
apply_runtime_profile_now() {
  asb_load_profile
  PROFILE="$ASB_PROFILE"
  asb_log "apply_runtime_profile_now profile=$ASB_PROFILE"
  # Stock is an explicit terminal boundary for this runtime pass. Do not let any later
  # service helper reapply a CPU/GPU/VM/network profile after profile_core restored it.
  if [ "${ASB_STOCK_PROFILE:-0}" = "1" ]; then
    command -v asb_stock_enter >/dev/null 2>&1 && asb_stock_enter
    return 0
  fi
  ASB_PROFILE_BASELINE_CAPTURE=1
  export ASB_PROFILE_BASELINE_CAPTURE
  asb_feature_enabled CPU && asb_apply_profile_once
  if asb_feature_enabled CPU; then
    apply_walt_live
    apply_uclamp
    apply_cpuset_groups
    apply_cpuset_groups_all
    apply_idle
    apply_screen_aware_caps
    apply_gpu_caps
    # (min-freq now handled inside apply_cpufreq_caps; stray LITTLE/BIG writes removed)
    apply_cpugov_hints
  fi
  asb_feature_enabled VM && apply_vm
  asb_feature_enabled NET && apply_net
  asb_feature_enabled WIFI && apply_wlan0_txqlen
  asb_feature_enabled WIFI && apply_wlan0_qdisc
  asb_feature_enabled WIFI && apply_wifi_pm
  asb_feature_enabled WIFI && apply_wifi_dtim

  asb_feature_enabled VM && apply_doze
  unset ASB_PROFILE_BASELINE_CAPTURE
  (
    sleep 10
    asb_load_profile
    asb_feature_enabled CPU && apply_walt_live
    asb_feature_enabled CPU && apply_uclamp
    asb_feature_enabled CPU && apply_screen_aware_caps
    asb_feature_enabled CPU && apply_gpu_caps
    asb_feature_enabled WIFI && apply_wifi_pm
    asb_feature_enabled WIFI && apply_wifi_dtim

  ) >/dev/null 2>&1 &
}
# ASB:CPU:END
apply_bt_settings() {
  if has settings; then
    asb_settings_put global bluetooth_btsnoop_default_mode 0
    asb_settings_put secure bluetooth_btsnoop_default_mode 0
    asb_settings_put global bluetooth_btsnoop_log_mode disabled
    settings delete global bluetooth_disabled_profiles >/dev/null 2>&1 || true
  fi
}
# Bluetooth Settings writes are re-applied by the post-boot framework stage.
apply_bt_codec_policy() {
  if has settings; then
    asb_settings_put global bluetooth_a2dp_optional_codecs_enabled 1
    asb_settings_put global bluetooth_a2dp_codec_priority_lhdc 1200
    asb_settings_put global bluetooth_a2dp_codec_priority_ldac 1100
    asb_settings_put global bluetooth_a2dp_codec_priority_aac 1000
    asb_settings_put global bluetooth_a2dp_ldac_quality_index 0
    asb_settings_put global bluetooth_a2dp_codec_ldac_quality_index 0
    asb_settings_put global bluetooth_a2dp_codec_ldac_playback_quality 990
  fi
  if has resetprop; then
    resetprop -n persist.vendor.qcom.bluetooth.aac_frm_ctl.enabled true >/dev/null 2>&1 || true
    resetprop -n persist.vendor.qcom.bluetooth.aac_vbr_ctl.enabled true >/dev/null 2>&1 || true
    # LHDC quality/channelmode/version live in apply_bt_audio_hygiene, which sets the whole
    # codec picture together with samplerate and bitdepth.
    # Setting half of it here as well meant two owners for the same six properties and no way
    # to tell which one a future change should follow.
  fi
}
# Bluetooth Settings writes are re-applied by the post-boot framework stage.
apply_bt_volume_behavior() {
  # Respect the user's bt_absvol_mode (auto|on|off) from governor.conf — the
  _bt_mode="$(grep -E '^[[:space:]]*bt_absvol_mode=' "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' ' | tr '[:upper:]' '[:lower:]')"
  [ -n "$_bt_mode" ] || _bt_mode="auto"
  # AUTO = truly hands-off: do NOT touch absolute-volume at all, so the stock
  if [ "$_bt_mode" = "auto" ]; then
    asb_log "bt absvol: mode=auto -> leaving stock absolute-volume untouched"
    return 0
  fi
  # Same vocabulary the WebUI writes and asb_audio_apply.sh reads.
  #
  # The card offers stock|disabled; this only knew auto|on|off, so "disabled" fell through to
  # the catch-all and boot re-enabled absolute volume.
  # The setting worked the moment it was tapped - asb_audio_apply.sh gets it right - and
  # silently reverted on the next reboot, which is the worst shape a bug can take: it looks
  # like it works.
  case "$_bt_mode" in
    disabled|on)  _bt_dav=1; _bt_prop="true"  ;;   # phone drives the gain
    stock|off)    _bt_dav=0; _bt_prop="false" ;;   # one shared scale with the headset
    *)            _bt_dav=0; _bt_prop="false" ;;
  esac
  if has settings; then
    asb_settings_put global bluetooth_disable_absolute_volume "$_bt_dav"
    asb_settings_put secure bluetooth_disable_absolute_volume "$_bt_dav"
  fi
  if has resetprop; then
    resetprop -n persist.bluetooth.disableabsvol "$_bt_prop" >/dev/null 2>&1 || true
    resetprop -n persist.vendor.bluetooth.disableabsvol "$_bt_prop" >/dev/null 2>&1 || true
    resetprop -p --delete persist.asb.force_disableabsvol >/dev/null 2>&1 || true
    resetprop -p --delete persist.asb.force_enableabsvol >/dev/null 2>&1 || true
  fi
}
# Bluetooth settings/props are re-applied by the post-boot framework stage.
apply_bt_audio_hygiene() {
  if has resetprop; then
    resetprop -p --delete persist.vendor.bt.a2dp.lhdc.bitrate >/dev/null 2>&1 || true
    resetprop -p --delete persist.bluetooth.a2dp.lhdc.bitrate >/dev/null 2>&1 || true
  fi
  # V66 test31: while the owner picked an LDAC/LHDC rate or quality (manual or Maximum), the codec
  # helper is the single owner of that axis; these boot props (96 kHz, "best") are then not
  # set as a second, conflicting owner. Whether this ROM's stack reads them at all is not known.
  _bth_rate="$(grep -E '^[[:space:]]*bt_ldac_rate=' "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
  _bth_q="$(grep -E '^[[:space:]]*bt_ldac_quality=' "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
  if has resetprop; then
    if [ "${_bth_rate:-auto}" = auto ]; then
      resetprop -n persist.bluetooth.a2dp.lhdc.samplerate 96000 >/dev/null 2>&1 || true
      resetprop -n persist.vendor.bluetooth.a2dp.lhdc.samplerate 96000 >/dev/null 2>&1 || true
    fi
    resetprop -n persist.bluetooth.a2dp.lhdc.bitdepth 24 >/dev/null 2>&1 || true
    resetprop -n persist.vendor.bluetooth.a2dp.lhdc.bitdepth 24 >/dev/null 2>&1 || true
    if [ "${_bth_q:-auto}" = auto ]; then
      resetprop -n persist.bluetooth.a2dp.lhdc.quality best >/dev/null 2>&1 || true
      resetprop -n persist.vendor.bluetooth.a2dp.lhdc.quality best >/dev/null 2>&1 || true
    fi
    resetprop -n persist.bluetooth.a2dp.lhdc.channelmode stereo >/dev/null 2>&1 || true
    resetprop -n persist.vendor.bluetooth.a2dp.lhdc.channelmode stereo >/dev/null 2>&1 || true
    resetprop -n persist.bluetooth.a2dp.lhdc.version 5 >/dev/null 2>&1 || true
    resetprop -n persist.vendor.bluetooth.a2dp.lhdc.version 5 >/dev/null 2>&1 || true
    resetprop -n persist.vendor.qcom.bluetooth.enable.lpa true >/dev/null 2>&1 || true
    resetprop -n persist.vendor.btstack.enable.lpa true >/dev/null 2>&1 || true
    resetprop -n persist.vendor.bt.enable.lpa true >/dev/null 2>&1 || true
    # LE Audio (lc3_offload / leaudio.enable / leaudio.enabled) intentionally not
    # forced — see apply_bt_runtime note: it breaks classic-BLE watch pairing.
  fi
}
# Bluetooth audio props are re-applied by the post-boot framework stage.
if has resetprop; then
    for _k in media.resolution.limit.16bit media.resolution.limit.24bit media.resolution.limit.32bit \
             audio.resolution.limit.16bit audio.resolution.limit.24bit audio.resolution.limit.32bit; do
      resetprop -p --delete "$_k" >/dev/null 2>&1 || true
    done
  fi
apply_logd_props() {
  # The buffer size is not ASB's here: logd takes 64K and more, so the 32K older builds wrote did
  # nothing except hide a size picked in Developer options. Give back what was there before; the
  # size then belongs to the ROM, that menu or a module that sets it live.
  for _lgk in persist.logd.size persist.logd.size.radio persist.logd.size.system \
              persist.logd.size.crash persist.logd.size.kernel persist.logd.size.security; do
    [ "$(getprop "$_lgk" 2>/dev/null)" = 32K ] || continue
    _lgv="$(awk -F'|' -v k="$_lgk" '$1 == "prop" && $2 == k { print $3; exit }' "${ASB_BASELINE:-/data/adb/asb/baseline.txt}" 2>/dev/null)"
    case "$_lgv" in
      ''|32K) resetprop -p --delete "$_lgk" >/dev/null 2>&1 ;;
      *) setprop "$_lgk" "$_lgv" 2>/dev/null ;;
    esac
  done
  asb_persist_safe persist.logd.statistics false
  asb_persist_safe persist.logd.logpersistd stop
}
asb_feature_enabled LOG && apply_logd_props

# Runtime GMS/analytics tracking suppression via the settings DB. Props can't
apply_tracking_block() {
  _trk_log="/data/adb/asb/tracking_restore.log"
  # NOT truncated per boot any more.
  [ -f "$_trk_log" ] || true > "$_trk_log" 2>/dev/null
  _sp() {
    # _sp <key> <value> — save the old value the FIRST time only, then set the new one.
    if ! grep -q "^$1|" "$_trk_log" 2>/dev/null; then
      echo "$1|$(settings get global "$1" 2>/dev/null)" >> "$_trk_log" 2>/dev/null
    fi
    settings put global "$1" "$2" >/dev/null 2>&1
  }
  _sp clearcut_enabled 0
  _sp clearcut_events 0
  _sp clearcut_gcm 0
  _sp gmscorestat_enabled 0
  _sp ga_collection_enabled 0
  _sp analytics_enabled 0
  _sp uploading_enabled 0
  _sp usage_stats_enabled 0
  _sp usagestats_collection_enabled 0
  _sp network_watchlist_enabled 0
  _sp limit_ad_tracking 1
  _sp tron_enabled 0
  _sp play_store_panel_logging_enabled 0
  _sp phenotype_flags "disable_log_upload=1,disable_log_for_missing_debug_id=1"
  _sp binder_calls_stats "sampling_interval=600000000,detailed_tracking=disable,enabled=false,upload_data=false"
}
# Tracking Settings writes are re-applied by the post-boot framework stage.

apply_camera_experimental() {
  # The proven-working OP12 build ran this on pineapple too (it set MFNR/EIS/SAT/
  _orig="$MODDIR/config/camera_orig.conf"

  if [ ! -f "$_orig" ]; then
    mkdir -p "$MODDIR/config"
    echo "# ASB camera original values" > "$_orig"
    for _prop in \
      persist.vendor.camera.mfnr.enable \
      persist.vendor.camera.eis.enable \
      persist.vendor.camera.sat.fallback.dist \
      persist.vendor.camera.main.hfr \
      persist.vendor.camera.fast.af; do
      _v="$(getprop "$_prop" 2>/dev/null)"
      echo "${_prop}=${_v}" >> "$_orig"
    done
    asb_log "camera: saved originals to camera_orig.conf"
  fi

  has resetprop || return 0
  resetprop -n persist.vendor.camera.mfnr.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.eis.enable 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.sat.fallback.dist 2.0 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.main.hfr 1 >/dev/null 2>&1 || true
  resetprop -n persist.vendor.camera.fast.af 1 >/dev/null 2>&1 || true
  asb_log "camera experimental: applied (MFNR+EIS+SAT+HFR+FastAF)"
}
if asb_feature_enabled CAMERA; then
  if command -v asb_device_pack_allows >/dev/null 2>&1 && asb_device_pack_allows camera; then
    apply_camera_experimental
  else
    asb_log "camera experimental: skipped on generic/unvalidated device pack"
  fi
fi

# Do not change the scheduler class or nice of the whole audioserver process.
# Process-level RR/52 can starve unrelated work and increase active drain even
# when no audio is playing. Route/DSP changes remain explicit WebUI actions.
apply_audio_boost() {
  asb_log "audio boost: process-level RT priority intentionally disabled"
  return 0
}

asb_check_perfhal_drift() {
  # DISABLED: caps are now a percent of each cluster's own max (see
  return 0
}
asb_check_perfhal_drift_legacy_unused() {
  asb_load_profile
  [ -z "$CPU_CAP_BIG" ] && return 0
  _want="$CPU_CAP_BIG"
  _drift_pol=""
  for _pol in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$_pol" ] || continue
    _rel="$(cat "$_pol/related_cpus" 2>/dev/null | awk '{print $1}')"
    case "$_rel" in ''|*[!0-9]*) continue ;; esac
    [ "$_rel" -gt "$little_end" ] 2>/dev/null && { _drift_pol="$_pol"; break; }
  done
  [ -z "$_drift_pol" ] && return 0
  _cur="$(cat "$_drift_pol/scaling_max_freq" 2>/dev/null)"
  [ -z "$_cur" ] && return 0
  if [ "$_cur" != "$_want" ]; then
    asb_log "PERF-HAL DRIFT: $(basename $_drift_pol) max=${_cur} (expected ${_want}) — likely overridden by PowerHAL/thermal"
  fi
}

svc_state() { getprop "init.svc.$1" 2>/dev/null; }
svc_exists() { [ -n "$(svc_state "$1")" ]; }
svc_running() { [ "$(svc_state "$1")" = "running" ]; }
svc_busy() {
  st="$(svc_state "$1")"
  [ "$st" = "stopping" ] || [ "$st" = "restarting" ]
}
svc_stop() {
  s="$1"
  svc_exists "$s" || return 0
  svc_running "$s" || return 0
  svc_busy "$s" && return 0
  sleep 0.5
  svc_running "$s" && stop "$s" 2>/dev/null || true
  return 0
}
svc_stop_guarded() {
  s="$1"
  for i in 1 2 3; do
    svc_stop "$s"
    svc_running "$s" || return 0
    sleep 2
  done
  return 0
}
asb_stop_nonessential_services() {
  # Stopping an init service can trigger vendor restart/recovery work.  The old unconditional
  # post-boot sweep was therefore both a reboot-latency risk and a source of background churn.
  # Keep it as an explicit diagnostics opt-in for advanced users, not a default optimisation.
  if [ ! -f /data/adb/asb/allow_service_stops ]; then
    asb_log "service_stops: skipped (create /data/adb/asb/allow_service_stops to opt in)"
    return 0
  fi
  for s in \
    qseelogd wlanramdumpcollector mqsasd mtdoopslog debuggerd \
    minidump minidump32 minidump64 bootstat poweroff_charger_log \
    ostatsd charge_logger iorapd cnss_diag diag_mdlog diag_mdlog_start \
    mmi-diag qcom-diag tftp_server tcpdump modem_svc logcat-debug \
    midasd batterysecret \
    mdnsd \
    oplus_sensor_fb vendor.oplus.sensor.fb \
    oplus_crash_report \
    oplusdebuglogauto \
    vendor.oplus.logkit oplus_logctl \
    oplus_gaia oplus_theia theia_screen_monitor \
    qcom_diag_relay vendor.qti.diag \
    oplusd mlipay \
  ; do
    svc_stop_guarded "$s"
  done
}
apply_zram() {
  [ -e /sys/block/zram0 ] || return 0
  # A vendor-created zram device can contain gigabytes of live anonymous pages.  Resizing it
  # requires swapoff and a complete writeback into RAM, which is high I/O/CPU work and can take
  # tens of seconds after boot.  Preserve the vendor policy unless a power user explicitly
  # requests this destructive rebuild.
  if [ ! -f /data/adb/asb/allow_zram_rebuild ]; then
    asb_log "zram: preserving active vendor configuration (rebuild requires /data/adb/asb/allow_zram_rebuild)"
    return 0
  fi
  CPU_CORES=$(nproc 2>/dev/null || echo 8)
  ZRAM_SIZE_MB=8192
  _cur_disksize=$(cat /sys/block/zram0/disksize 2>/dev/null || echo 0)
  # awk: 8 GiB in bytes does not fit mksh's 32-bit arithmetic, so the comparison below
  # never matched and the opt-in rebuild ran on every boot.
  _want_bytes="$(awk -v m="$ZRAM_SIZE_MB" 'BEGIN { printf "%.0f", m * 1048576 }')"
  if [ "$_cur_disksize" = "$_want_bytes" ] && \
     grep -q "/dev/block/zram0" /proc/swaps 2>/dev/null; then
    return 0
  fi
  swapoff /dev/block/zram0 >/dev/null 2>&1
  _t=0
  while grep -q "/dev/block/zram0" /proc/swaps 2>/dev/null && [ "$_t" -lt 5 ]; do
    sleep 1; swapoff /dev/block/zram0 >/dev/null 2>&1; _t=$((_t + 1))
  done
  echo 1 > /sys/block/zram0/reset 2>/dev/null || return 0
  sleep 2
  echo zstd > /sys/block/zram0/comp_algorithm 2>/dev/null || \
    echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null || true
  echo "$CPU_CORES" > /sys/block/zram0/max_comp_streams 2>/dev/null || true
  [ -f /sys/block/zram0/use_dedup ] && echo 1 > /sys/block/zram0/use_dedup 2>/dev/null || true
  echo "${ZRAM_SIZE_MB}M" > /sys/block/zram0/disksize 2>/dev/null || return 0
  echo 0 > /sys/block/zram0/queue/iostats 2>/dev/null || true
  echo 0 > /sys/block/zram0/queue/add_random 2>/dev/null || true
  mkswap /dev/block/zram0 >/dev/null 2>&1 && \
    swapon /dev/block/zram0 >/dev/null 2>&1 || true
}
apply_walt_boost() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  for _pol in 0 4 7; do
    _wp="/sys/devices/system/cpu/cpufreq/policy${_pol}/walt"
    [ -d "$_wp" ] || continue
    writef_retry "$_wp/input_boost_freq" 0  2 0.06 || true
    writef_retry "$_wp/input_boost_ms"   25 2 0.06 || true
  done
  [ -w /proc/sys/kernel/sched_boost ] && \
    writef_retry /proc/sys/kernel/sched_boost 0 2 0.06 || true
  writef_retry /proc/sys/kernel/sched_energy_aware 1 2 0.06 || true
}
# WALT boost and ZRAM reconciliation are performed by the deferred core worker.
# Starting them here previously contributed to the final four seconds of service startup.
asb_feature_enabled VM && asb_log "boot: ZRAM reconciliation deferred until boot_completed"

asb_apply_deferred_core_boot() {
  # The native governor is already alive before this worker and owns Smart CPU/GPU caps on
  # supported devices.  The boot trace from SM8850 shows that replaying the old shell policy
  # stack here still spends 14 seconds after boot_completed on cgroups, uclamp, WALT, sysctl
  # and GPU writes, without changing the governor-owned runtime result.  Those writes also
  # race vendor PowerHAL/thermal during the hottest part of a reboot.
  #
  # Keep the legacy shell convergence available for a device that demonstrably needs it, but
  # never make it the default.  A user can opt in with this marker after validating their ROM:
  #   /data/adb/asb/allow_boot_shell_policy
  # All normal ASB CPU decisions continue in the native governor.
  if [ ! -f /data/adb/asb/allow_boot_shell_policy ]; then
    asb_log "boot-core: native governor owns policy; legacy shell convergence skipped"
    asb_timeline_mark post_boot_core_policy_native_only
    return 0
  fi

  # Every call below is idempotent and was previously executed synchronously before
  # service_dispatched. Applying them after boot completion preserves the selected
  # profile while removing init/framework contention from the path to first UI.
  asb_load_profile
  # asb_apply_profile_once fan-outs into CPU, GPU, VM, network, Wi-Fi and UX writes.  Calling it
  # here and then applying the dedicated core policy below duplicated many cgroup/sysfs writes
  # and brought framework-facing Wi-Fi/UX work back onto the post-boot critical worker.
  # Initialise only the CPU topology required by this lean core path; network, Wi-Fi and UX are
  # handled in their own later, non-critical stages.
  asb_feature_enabled CPU && asb_cpu_cluster_init
  if asb_feature_enabled CPU; then
    apply_walt_boost
    apply_walt_live
    apply_uclamp
    apply_cpuset_groups
    apply_cpuset_groups_all
    apply_idle
    apply_screen_aware_caps
    apply_gpu_caps
    apply_cpugov_hints
  fi
  asb_feature_enabled VM && apply_vm
  if asb_feature_enabled KERNEL; then
    apply_kernel
    apply_dsp_compute_boost
  fi
  # zram rebuild runs in the background, not on the boot path.
  #
  # apply_zram calls swapoff, and swapoff does not return until every compressed page
  # has been faulted back into RAM. On a phone that has been up long enough to fill
  # zram that is tens of seconds of solid I/O, and it sits inside the stage a boot
  # timeline measured at 56 of 129 seconds. The loop below it then waits up to 5 more
  # seconds and sleeps another 2 unconditionally.
  #
  # Nothing depends on zram being resized before the phone is usable: it is a memory
  # tuning that pays off over hours, not a policy the rest of the module reads. It
  # also explains why a clean install with no tweaks boots fast - VM off, no rebuild.
  #
  # Backgrounded and delayed 60s so it lands after the launcher and the first apps
  # have settled, when swapoff has less to write back and nobody is waiting.
  if asb_feature_enabled VM; then
    ( sleep 60; apply_zram ) >/dev/null 2>&1 &
  fi
}

apply_doze() {
  # Defer to doze_level when the user has set one.
  #
  # This function writes device_idle_constants from the PROFILE, while
  # runtime/asb_doze_apply.sh writes the same key from the doze_level tweak - and at
  # doze_level=stock it DELETES the key outright. Two owners of one setting, and which
  # one wins depends on call order.
  #
  # The visible symptom is a tweak that does not stick: the user selects stock, the
  # helper clears the key, and the next profile pass writes the profile timings back.
  #
  # doze_level is the more specific statement - it is a choice about Doze, where the
  # profile is a choice about everything - so it takes precedence whenever it is set to
  # anything but its own default.
  _dz_lvl="$(grep -E '^[[:space:]]*doze_level=' "$MODDIR/config/governor.conf" 2>/dev/null \
             | head -1 | sed 's/.*=//' | tr -d ' \r')"
  # stock is this tweak's default AND a deliberate choice, and both mean the same thing
  # here: Android's own timings, nothing written by the profile either. The helper clears
  # the key at stock, so returning early is what makes that clearing stick.
  #
  # An empty value means the config predates the key - only then does the profile decide.
  case "$_dz_lvl" in
    '') : ;;
    *) return 0 ;;
  esac

  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  has settings || return 0
  case "$ASB_PROFILE" in
    battery)
      _DIC="light_after_inactive_to=15000,light_pre_idle_to=2000,light_max_idle_to=86400000,light_idle_to=5000,light_idle_factor=3.0,light_idle_maintenance_min_budget=1000,light_idle_maintenance_max_budget=5000,inactive_to=30000,sensing_to=0,locating_to=0,location_accuracy=2000.0,motion_inactive_to=0,idle_after_inactive_to=3000,idle_pending_to=1500,max_idle_pending_to=3000,idle_pending_factor=3.0,idle_to=900000,max_idle_to=43200000,idle_factor=3.0,min_time_to_alarm=30000,max_temp_app_whitelist_duration=20000,mms_temp_app_whitelist_duration=10000,sms_temp_app_whitelist_duration=8000" ;;
    performance)
      _DIC="light_after_inactive_to=60000,light_pre_idle_to=10000,light_max_idle_to=86400000,light_idle_to=15000,light_idle_factor=2.0,light_idle_maintenance_min_budget=2000,light_idle_maintenance_max_budget=15000,inactive_to=300000,sensing_to=0,locating_to=0,location_accuracy=2000.0,motion_inactive_to=0,idle_after_inactive_to=20000,idle_pending_to=10000,max_idle_pending_to=15000,idle_pending_factor=2.0,idle_to=3600000,max_idle_to=10800000,idle_factor=2.0,min_time_to_alarm=60000,max_temp_app_whitelist_duration=60000,mms_temp_app_whitelist_duration=30000,sms_temp_app_whitelist_duration=20000" ;;
    *)
      _DIC="light_after_inactive_to=30000,light_pre_idle_to=5000,light_max_idle_to=86400000,light_idle_to=10000,light_idle_factor=2.0,light_idle_maintenance_min_budget=2000,light_idle_maintenance_max_budget=15000,inactive_to=180000,sensing_to=0,locating_to=0,location_accuracy=2000.0,motion_inactive_to=0,idle_after_inactive_to=10000,idle_pending_to=5000,max_idle_pending_to=10000,idle_pending_factor=2.0,idle_to=3600000,max_idle_to=21600000,idle_factor=2.0,min_time_to_alarm=60000,max_temp_app_whitelist_duration=60000,mms_temp_app_whitelist_duration=30000,sms_temp_app_whitelist_duration=20000" ;;
  esac
  asb_settings_put global device_idle_constants "$_DIC"
  # The Doze helper gives the key back at stock only while it holds ASB's value, and gives
  # back what was there before ASB (issue #29): the profile's write is ASB's too.
  if [ "$(settings get global device_idle_constants 2>/dev/null)" = "$_DIC" ]; then
    if [ ! -f /data/adb/asb/doze_constants_orig ]; then
      _dzb="$(sed -n 's/^settings|global|device_idle_constants|//p' "${ASB_BASELINE:-/data/adb/asb/baseline.txt}" 2>/dev/null | head -n 1)"
      { if [ -n "$_dzb" ]; then echo had=1; else echo had=0; fi; printf 'value=%s\n' "$_dzb"; } \
        > /data/adb/asb/doze_constants_orig 2>/dev/null
    fi
    printf '%s\n' "$_DIC" > /data/adb/asb/doze_constants_asb 2>/dev/null
  fi
}
# DeviceIdle framework write is deferred to post-boot.
# network_stats_poll_interval: how often the framework polls per-app network
apply_network_stats_poll() {
  asb_apply_netstats_poll
}
# NetworkStats Settings write is deferred to post-boot.
apply_extra_settings() {
  has settings || return 0
  # Gated on audio_remove_volume_limit; see governor.conf. Re-asserting it every boot
  # would quietly undo a user who turned the limiter back on in Android settings.
  if [ "$(grep -E '^[[:space:]]*audio_remove_volume_limit=' "$MODDIR/config/governor.conf" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r')" = "1" ]; then
    asb_settings_put global audio_safe_volume_state 0
  fi
  settings delete global netstats_enabled >/dev/null 2>&1 || true
  settings delete global app_usage_enabled >/dev/null 2>&1 || true
  settings delete global package_usage_stats_enabled >/dev/null 2>&1 || true
  asb_settings_put global bluetooth_voip_support 1
  # 50, not 5. Five entries in total is a few minutes of routine traffic (netstats, keymaster,
  # strict-mode), so by the time anyone looks, the record of a crash, an ANR or a system_server
  # watchdog is gone: an OP12 hang ("black launcher, alarm missed") left nothing to read after
  # the reboot, and the full-day recorder's SystemUI restart check found "Drop box contents:
  # 4 entries, Max entries: 5" with no crash among them. The saving was a few small files.
  asb_settings_put global dropbox_max_files 50
  asb_settings_put global activity_starts_logging_enabled 0
  # Moved to runtime/asb_system_tweaks.sh, driven by phantom_procs. Setting it here as
  # well would mean the module overrides the user's choice on every boot - the exact
  # behaviour a per-user setting is supposed to end.
  asb_settings_put global send_action_app_error 0
  asb_settings_put global enhanced_connectivity_enabled 0
  asb_settings_put global adaptive_connectivity_enabled 0
  # Connectivity (captive-portal) check: point it at Cloudflare's generate_204 endpoint with a
  # gstatic fallback.
  asb_settings_put global captive_portal_mode 1
  asb_settings_put global captive_portal_detection_enabled 1
  asb_settings_put global captive_portal_use_https 1
  asb_settings_put global captive_portal_http_url "http://cp.cloudflare.com/generate_204"
  asb_settings_put global captive_portal_https_url "https://cp.cloudflare.com/generate_204"
  asb_settings_put global captive_portal_fallback_url "http://connectivitycheck.gstatic.com/generate_204"
  asb_settings_put global captive_portal_other_fallback_url "https://www.google.com/generate_204"
}
# Extra Settings writes are deferred to post-boot. Keep ZRAM and kernel-node work above here:
# they are memory/driver policy rather than framework IPC and may be needed before the first UI.
asb_timeline_mark service_runtime_kernel_memory_deferred
asb_timeline_mark service_runtime_framework_deferred
asb_timeline_mark service_runtime_core_deferred
asb_load_profile
# POSIX check, not "type -t".
# So this line silently skipped asb_apply_ux on EVERY boot, which is why "Manage UI speed" and
# "Force animation restart" appeared to do nothing - the animation scales and touch timeouts
# were only ever written when the user switched profiles by hand, and never at boot.
# Deferred until the framework is up: this makes seven settings calls.
#
# asb_apply_ux reads and writes animation scales and touch timeouts through the
# settings provider. Called here it runs while the boot animation is still on
# screen, and every one of those calls blocks until the provider is ready - a boot
# timeline shows 16 unaccounted seconds between service_runtime_core_deferred and
# service_dispatched, and the user reports the boot animation visibly stuttering on
# its third loop, which is exactly this window.
#
# The irony is that this line used to be broken - a bad command check meant it never
# ran at all. Fixing it was right; leaving it on the boot path was not.
#
# Animation scales are cosmetic and take effect the moment they are written, so
# waiting for boot_completed costs the user nothing and gives the animation back.
(
  _ux_w=0
  while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_ux_w" -lt 120 ]; do
    sleep 1; _ux_w=$((_ux_w + 1))
  done
  command -v asb_apply_ux >/dev/null 2>&1 && asb_apply_ux >/dev/null 2>&1
) &

# Re-assert haptic strength.
#
# sysctl values do not survive a reboot and the forced WiFi country code is released by some
# ROMs on boot, so without this the settings would apply once from the WebUI and quietly
# revert.
# Log level: resolve into log_verbosity every boot, and re-assert extreme if chosen.
# Undo the removed lockscreen tweak, once.
#
# lockscreen_skip_delayed is gone: it could only ever work below Android 11, and above that
# the keyguard ignores the key it wrote. Deleting the feature stops us SETTING the value,
# but anyone who switched it on still has secure lockscreen.disabled sitting in their
# settings - and with the script gone nothing would ever put it back. Restore the recorded
# original, or clear the key, then drop the state.
if [ -f /data/adb/asb/lockscreen_prev ]; then
  _lsp="$(grep -E '^PREV_LS_DISABLED=' /data/adb/asb/lockscreen_prev 2>/dev/null | head -1 | sed 's/[^=]*=//')"
  case "$_lsp" in
    ''|null) settings delete secure lockscreen.disabled >/dev/null 2>&1 ;;
    *)       settings put secure lockscreen.disabled "$_lsp" >/dev/null 2>&1 ;;
  esac
  rm -f /data/adb/asb/lockscreen_prev /data/adb/asb/lockscreen_result 2>/dev/null
  asb_log "lockscreen tweak removed - the setting it wrote has been put back"
fi

if [ -f "$MODDIR/runtime/asb_drain_meter.sh" ]; then
  ASB_DM_PROFILE="$MODDIR/current_profile" sh "$MODDIR/runtime/asb_drain_meter.sh" run >/dev/null 2>&1 &
fi

# Doze timings: re-assert at boot, the key does not survive one.
# Keep persist.asb.dsp.route honest while the phone is running.
#
# The route is written when audio settings change, but it also changes on its own -
# headphones in, Bluetooth connected, speaker again - and a stale value means the DSP
# output filter is deciding against last hour's route.  dumpsys audio is framework IPC, not a
# cheap local read; every 20 seconds created a permanent polling load even when no route was
# changing.  A 60-second fallback is sufficient because settings changes still signal the
# attacher immediately, while ordinary unplug/connect transitions remain corrected promptly.
# test65: no AUDIO feature, no loop. A DSP switched off at runtime keeps it (the WebUI toggle).
(
  asb_feature_enabled AUDIO || exit 0
  _prev_route=""
  # The DSP gain's heat back-off is re-checked here once a minute (fix135): battery
  # temperature with hysteresis, loudspeaker only. It used to be decided from the CPU's
  # hottest core at random UI moments and then left alone - see asb_dsp_thermal.sh.
  [ -r "$MODDIR/runtime/asb_dsp_thermal.sh" ] && . "$MODDIR/runtime/asb_dsp_thermal.sh"
  [ -r "$MODDIR/runtime/asb_audio_activity.sh" ] && . "$MODDIR/runtime/asb_audio_activity.sh"
  _th_at=""
  _wake=""
  # This loop's own share of the service.sh figure in asbdiag: the CPU of its shell and of what it
  # started, once a minute, with the shell's own read.
  # asb_route_cpu_begin
  _rw_since=""
  _rw_cpu() {
    _rwl=""; _rwu=""
    { IFS= read -r _rwl < "${ASB_HK_STAT:-/proc/self/stat}"; read -r _rwu _rwx < "${ASB_HK_UPTIME:-/proc/uptime}"; } 2>/dev/null
    _rwu="${_rwu%%.*}"; case "$_rwu" in ''|*[!0-9]*) return 0 ;; esac
    # Fields after the last ")": utime 12th, stime 13th, cutime 14th, cstime 15th.
    set -- ${_rwl##*")"}
    [ $# -ge 15 ] || return 0
    [ -n "$_rw_since" ] || _rw_since="$_rwu"
    echo "since=$_rw_since at=$_rwu ms=$(( (${12} + ${13} + ${14} + ${15}) * 10 ))" 2>/dev/null > "${ASB_RW_FILE:-/dev/.asb/route_watch_cpu}"
  }
  # asb_route_cpu_end
  # One look at the route a minute into every stretch with nothing playing (fix137).
  #
  # With nothing playing the watcher stops asking - a stream opening forces a dump - so the
  # route it published stays whatever it was when playback stopped. An OP15 night kept
  # route=bt from 22:46 to 08:00 while the audio service had gone back to the speaker: with
  # dsp_outputs=bt the attach daemon held the effect all night, and the next speaker stream
  # would have started with an enabled global effect - off the low-power offload path - and
  # boosted until the watcher caught up. Headphones taken off are what usually stops the
  # music, so one dump a minute later sees the speaker and the effect is let go; still on
  # Bluetooth, it stays attached and the next track resumes boosted at once.
  # V66 test35: idle minutes start no process. dsp_outputs was read from governor.conf (grep,
  # head, sed, tr) and persist.asb.dsp.enable with getprop every minute, DSP on or off, although
  # neither changes unless a setting does. Now:
  #  - dsp_outputs is re-read only when governor.conf changed since the last read: replaced
  #    (the atomic writers rename a new file in - another inode than the one held open on fd 8),
  #    or written in place (mtime past the stamp taken before the read, or moved either way off
  #    the mtime recorded then - a backdated "cp -p" restore). Builtin tests only; anything
  #    that cannot be checked (no /proc/self/fd, no stamp, no touch -r) reads it every time,
  #    exactly as before.
  #  - whether the DSP is on comes from /dev/.asb/dsp_enable, which asb_audio_apply.sh writes
  #    from the property every time it sets it (the only runtime writer); without that file,
  #    getprop as before.
  # With the DSP on, every check below runs as it did, at the same times.
  _cf="$MODDIR/config/governor.conf"
  _cf_seen="${ASB_DSP_ROUTE_SEEN:-/dev/.asb/dsp_route_conf}"
  _cf_open=""; _f=""
  _conf_fresh() {
    [ -n "$_cf_open" ] && [ "$_cf" -ef /proc/self/fd/8 ] && [ "$_cf_seen" -nt "$_cf" ] \
      && ! [ "$_cf" -nt "$_cf_seen.m" ] && ! [ "$_cf" -ot "$_cf_seen.m" ]
  }
  _conf_read() {
    _cf_open=""
    # `command exec`, braces and `true >`: a failed redirection on a special builtin would end
    # this whole loop in a POSIX shell.
    { command exec 8< "$_cf"; } 2>/dev/null && _cf_open=1
    if [ -n "$_cf_open" ]; then
      touch -r "$_cf" "$_cf_seen.m" 2>/dev/null || rm -f "$_cf_seen.m" 2>/dev/null
      true > "$_cf_seen" 2>/dev/null || rm -f "$_cf_seen" 2>/dev/null
      _f="$(grep -E '^[[:space:]]*dsp_outputs=' <&8 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
    else
      _f="$(grep -E '^[[:space:]]*dsp_outputs=' "$_cf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
    fi
  }
  _dsp_on() {
    if command -v asb_dsp_enabled >/dev/null 2>&1; then asb_dsp_enabled; return; fi
    [ "$(getprop persist.asb.dsp.enable 2>/dev/null)" = "1" ]
  }
  # V66 test35: one look, a few seconds after playback starts or moves, at whether the effect
  # is on the output the music plays on (asb_dsp_follow.sh restarts the attacher when the music
  # moved to an output of its own and left the effect on a silent mixer). Backgrounded, once
  # per event, never on a timer.
  _dsp_follow_ask() {
    [ -f "$MODDIR/runtime/asb_dsp_follow.sh" ] || { _j_on=""; return 0; }
    if [ -n "$_j_on" ]; then
      _js; _j_lag=$((_jn - _j_t0))
      ASB_DSP_FOLLOW_J=1 ASB_DSP_J_PRE="$_j_pre" ASB_DSP_J_MODE="$_j_mode" ASB_DSP_J_WITHIN="$_j_within" \
        ASB_DSP_J_SIG="$_j_sig" ASB_DSP_J_LAG="$_j_lag" \
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_dsp_follow.sh" "${1:-}" </dev/null >/dev/null 2>&1 &
    else
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_dsp_follow.sh" "${1:-}" </dev/null >/dev/null 2>&1 &
    fi
    _j_on=""
  }
  # DSP plan D1: the latency journal. One line per music start in /dev/.asb/dsp_latency (the
  # last 20, written by asb_dsp_follow.sh): how long the start could have gone unseen (since the
  # last look that saw nothing playing), when the attacher was signalled, whether the effect was
  # already on the music output, and how it got there otherwise (the signal, Android moving it,
  # an attacher restart, hardware offload turned off). Nothing runs for it while nothing
  # starts: the times are the loop's own clock, and the one look at AudioFlinger below is taken
  # once per music start, BEFORE the signal, so "already there" is not the signal's own work.
  [ -r "$MODDIR/runtime/asb_dsp_live.sh" ] && . "$MODDIR/runtime/asb_dsp_live.sh"
  _j_on=""; _j_pre=""; _j_mode=""; _j_within=""; _j_sig=""; _j_t0=0; _quiet_at=""
  _js() { _jn="${SECONDS:-}"; [ -n "$_jn" ] || _jn="$(date +%s 2>/dev/null)"; case "$_jn" in ''|*[!0-9]*) _jn=0 ;; esac; }
  _quiet_now() { _js; _quiet_at="$_jn"; }
  # $1 route, $2 outputs filter ("all" or the selection). Call at the moment the start is seen,
  # then signal the attacher, then _dsp_start_signalled, then _dsp_follow_ask.
  _dsp_start_look() {
    _js; _j_t0="$_jn"; _j_mode="${2:-all}"
    _j_within="?"; [ -n "$_quiet_at" ] && _j_within=$((_j_t0 - _quiet_at))
    _j_pre=""
    [ -f "$MODDIR/runtime/asb_dsp_follow.sh" ] || return 0
    command -v asb_dsp_live_where >/dev/null 2>&1 && _j_pre="$(asb_dsp_live_where "" "$1")"
    _j_on=1
  }
  _dsp_start_signalled() { _js; _j_sig=$((_jn - _j_t0)); }
  # V66 test36: offload back to what it was once the DSP has no music to process (it is off,
  # or the music left the selected outputs). A file test while nothing was changed.
  _dsp_offload_release() {
    [ -f /dev/.asb/dsp_offload ] && [ -f "$MODDIR/runtime/asb_dsp_follow.sh" ] && \
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_dsp_follow.sh" --release </dev/null >/dev/null 2>&1
    return 0
  }
  # DSP plan D5: the music moved onto an output selected for the DSP - offload off ahead of
  # the next track (asb_dsp_follow.sh --early decides and does nothing when it already is).
  # Runs on a route change only, never on a timer.
  _dsp_offload_early() {
    [ -f "$MODDIR/runtime/asb_dsp_follow.sh" ] && \
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_dsp_follow.sh" --early </dev/null >/dev/null 2>&1
    return 0
  }
  # Where MUSIC is going right now, from a dump of the audio service -> $_now.
  #
  # The "Devices:" line inside the STREAM_MUSIC block. This used to take the first "Devices:"
  # line anywhere in the dump. There are dozens - one per stream (voice call, system, ring,
  # music, alarm...) - so the answer was whichever stream happened to be listed first, not the
  # music. A capture shows the published route stuck on "bt" while playback was on the speaker
  # with the screen on: with outputs=bt the Bluetooth-only gain then landed on the speaker. The
  # STREAM_MUSIC line is the device AudioService resolved for media, so it is the one that
  # decides. The old scan stays only as a fallback for a dump without that block.
  # V67: the dump goes straight into one awk, which answers both questions (the route and
  # whether a player is started: $_play_now). It used to be held in a shell variable and piped
  # again for each of them: with music playing this loop was 22 s of CPU an hour on an OP15.
  _route_look() {
    _now=""; _play_now=0
    _d="$(dumpsys audio 2>/dev/null | awk '
      /AudioPlaybackConfiguration .*state:started/ { p = 1 }
      !done && /^[[:space:]]*- STREAM_MUSIC:/ { m = 1; next }
      m && !done && /^[[:space:]]*- STREAM_/ { done = 1 }
      m && !done && /Devices:/ { d = $0; done = 1 }
      fb == "" && /[Dd][Ee][Vv][Ii][Cc][Ee][Ss]?:/ {
        l = tolower($0); if (l ~ /devices?: *(speaker|bt|ble|usb|wired|headset|headphone)/) fb = $0 }
      END { print (p ? "1" : "0") "|" (d != "" ? d : fb) }')"
    case "$_d" in 1\|*) _play_now=1 ;; esac
    _d="${_d#*\|}"
    case "$_d" in
      # LE Audio first: "ble_headset" would otherwise match *headset* and read as wired.
      # The call link first: bt_sco means a voice channel is open (VoIP call, voice note,
      # assistant). It is not the media route a Bluetooth boost was chosen for, and no
      # dsp_outputs value names it, so the attacher passes it through at unity.
      *bt_sco*|*BLUETOOTH_SCO*) _now="call" ;;
      *ble_headset*|*ble_speaker*|*ble_broadcast*|*le_audio*|*BLE_*) _now="bt" ;;
      *bt_a2dp*|*BLUETOOTH_A2DP*|*bt_le*) _now="bt" ;;
      *usb*|*USB*|*wired_headset*|*wired_headphone*|*HEADSET*|*HEADPHONE*|*headset*|*headphone*) _now="wired" ;;
      *speaker*|*SPEAKER*) _now="speaker" ;;
    esac
  }
  # Publish a new route ($1) for the outputs filter $2 and wake the attacher.
  _route_publish() {
    resetprop -n persist.asb.dsp.route "$1" >/dev/null 2>&1 \
      || setprop persist.asb.dsp.route "$1" >/dev/null 2>&1
    # route_allowed / inactive_reason describe the SAME route, so they move with it.
    # Only asb_audio_apply.sh wrote them, at boot or on a settings change: a phone that
    # booted on the speaker and then connected Bluetooth kept route=bt next to
    # route_allowed=0, and the action screen said "playing on bt -> not processed" while
    # the attacher (which decides for itself) was processing it.
    case "$1:$2" in
      call:*) _ra=0; _ir="route_call_not_in_${2:-all}" ;;
      *:|*:all) _ra=1; _ir="none" ;;
      *) case "+$2+" in *"+$1+"*) _ra=1; _ir="none" ;; *) _ra=0; _ir="route_${1}_not_in_$2" ;; esac ;;
    esac
    resetprop -n persist.asb.dsp.route_allowed "$_ra" >/dev/null 2>&1 \
      || setprop persist.asb.dsp.route_allowed "$_ra" >/dev/null 2>&1
    resetprop -n persist.asb.dsp.inactive_reason "$_ir" >/dev/null 2>&1 \
      || setprop persist.asb.dsp.inactive_reason "$_ir" >/dev/null 2>&1
    [ "$_ra" = 0 ] && _dsp_offload_release
    [ "$_ra" = 1 ] && [ ! -f /dev/.asb/dsp_offload ] && _dsp_offload_early
    # The EQ bands of the output the music moved to (V66 test36). They were published only by
    # a settings apply, so speaker -> USB DAC -> Bluetooth kept whichever output's EQ was
    # current when the WebUI last saved. The call link keeps the bands it had.
    [ -f "$MODDIR/runtime/asb_audio_apply.sh" ] && \
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_audio_apply.sh" route-eq "$1" </dev/null >/dev/null 2>&1
    # Wake the attacher on a route change too: without it the effect keeps boosting the old
    # output for up to 30 s after headphones come out, exactly when that is most audible. The
    # wake also makes it hand the effect its parameters again, so the new bands land now.
    pkill -USR1 -f asb_dsp_attach 2>/dev/null \
      || killall -USR1 asb_dsp_attach 2>/dev/null || true
    asb_log "dsp route changed to $1 (outputs filter=${2:-all})"
  }
  # Issue #29: a route change that opens no new stream (speaker -> headphones on the same
  # front-end PCM, an offloaded Bluetooth stream, A2DP -> SCO -> A2DP around a call) left the
  # signature as it was, so the published route - and the EQ the effect gets - went stale. The
  # attacher counts the audio policy's own output and route events (events= in
  # /dev/.asb/dsp_events, DSP plan D3); a moved count asks for one dump. Builtins only, and at
  # most one such dump per 10 s (a notification moves the count too); a count that moved in
  # between is looked at once the 10 s are over.
  _ev_file="${ASB_DSP_EVENTS_STATE:-/dev/.asb/dsp_events}"
  _ev_seen=""; _ev_pend=""; _ev_at=""
  _ev_count() {
    _evl=""; { IFS= read -r _evl < "$_ev_file"; } 2>/dev/null
    _evn="${_evl##* events=}"; _evn="${_evn%% *}"
    case "$_evn" in ''|*[!0-9]*) _evn="" ;; esac
  }
  _ev_due() {
    _ev_count
    [ -n "$_evn" ] || return 1
    if [ -z "$_ev_seen" ]; then _ev_seen="$_evn"; return 1; fi
    [ "$_evn" != "$_ev_seen" ] && { _ev_seen="$_evn"; _ev_pend=1; }
    [ -n "$_ev_pend" ] || return 1
    _js
    [ -n "$_ev_at" ] && [ $((_jn - _ev_at)) -lt 10 ] && return 1
    _ev_pend=""; _ev_at="$_jn"
    return 0
  }
  # A dump taken for any other reason answers the events seen so far as well.
  _ev_sync() { _ev_count; [ -n "$_evn" ] && _ev_seen="$_evn"; _ev_pend=""; _js; _ev_at="$_jn"; }
  _all_sig=""
  _idle_at=""; _idle_looked=""; _force=""
  _idle_track() {   # $1 = the PCM signature just read
    if [ -n "$1" ]; then _idle_at=""; _idle_looked=""; return 0; fi
    [ -n "$_idle_at" ] && return 0
    _idle_at="${SECONDS:-}"; [ -n "$_idle_at" ] || _idle_at="$(date +%s)"
  }
  _idle_due() {
    [ -n "${_pcm_known:-}" ] && [ -n "$_idle_at" ] && [ -z "$_idle_looked" ] || return 1
    _in="${SECONDS:-}"; [ -n "$_in" ] || _in="$(date +%s)"
    [ $((_in - _idle_at)) -ge 60 ] || return 1
    _idle_looked=1
    return 0
  }
  # V68: with the screen on this loop waits five seconds at a time, and each wait was a process
  # (about 700 an hour). The shell waits itself: a timed read on a FIFO nobody writes to. A read cut
  # short by a child that ended, or a shell that does not wait, is made up by the real sleep, so the
  # pace is the same. Used only when the shell passes the probe.
  _nap_up() { _nu=""; { read -r _nu _nux < "${ASB_HK_UPTIME:-/proc/uptime}"; } 2>/dev/null; _nu="${_nu%%.*}"; case "$_nu" in ''|*[!0-9]*) return 1 ;; esac; }
  _nap_init() {
    case "$(command -v sleep)" in /*) ;; *) return 1 ;; esac
    _nap_up || return 1
    _nf="${ASB_RW_NAP:-/dev/.asb/route_watch.nap}"
    rm -f "$_nf" 2>/dev/null; mkfifo "$_nf" 2>/dev/null || return 1
    { command exec 7<> "$_nf"; } 2>/dev/null || { rm -f "$_nf"; return 1; }
    rm -f "$_nf"
    echo x >&7; _np=""; read -r -t 1 _np <&7 2>/dev/null
    [ "$_np" = x ]
  }
  if _nap_init; then
    sleep() {
      _nap_up || { command sleep "$1"; return; }
      _n0="$_nu"; read -r -t "$1" _np <&7 2>/dev/null
      _nap_up || return 0
      _nl=$(( $1 - (_nu - _n0) ))
      [ "$_nl" -le 1 ] || command sleep "$_nl"
      return 0
    }
  fi
  # DSP plan D5, once at the start: a boot where the DSP was already on only mirrors its
  # properties (asb_audio_apply.sh never reaches the route there), so offload is turned off
  # ahead of the first track here when the published route is one selected for the DSP.
  # Route changes take it from then on (_route_publish).
  if [ "$(getprop persist.asb.dsp.route_allowed 2>/dev/null)" = 1 ] && _dsp_on \
     && [ ! -f /dev/.asb/dsp_offload ]; then
    _dsp_offload_early
  fi
  while true; do
    _force="$_wake"; _wake=""
    _th_now="${SECONDS:-}"; [ -n "$_th_now" ] || _th_now="$(date +%s)"
    if [ -z "$_th_at" ] || [ $((_th_now - _th_at)) -ge 60 ]; then
      _th_at="$_th_now"
      _rw_cpu
      command -v asb_dsp_thermal_tick >/dev/null 2>&1 && asb_dsp_thermal_tick
    fi
    # Cheap checks first; framework calls only when there is work.
    #
    # This pass asked the device-idle service for the screen state twice - before the
    # sleep and again right after it - every 5 s with the screen on: about 1400 binder
    # calls and process spawns an hour, even with the default dsp_outputs=all, where the
    # pass then did nothing at all. With a filter set it also dumped the whole audio
    # service twice per pass, once for the route and once for the playback state.
    #
    # Now the config file and the DSP property are read first, and when either says there
    # is nothing to route the loop sleeps a minute without touching the framework (and,
    # since V66 test35, without starting a process unless a setting changed - see above). The
    # screen is asked once per pass and one audio dump feeds both checks. With a filter
    # set and DSP on, behaviour is unchanged: 5 s with the screen on, 60 s with it off.
    #
    # Screen off still skips the pass: the route only matters while audio reaches a user,
    # and a change made with the screen off is picked up on the first pass after it comes
    # back. This decides which output the effect follows, never whether sound plays.
    _conf_fresh || _conf_read
    case "$_f" in
      ''|all)
        # Every output is selected: nothing to route, but a stream that opened or moved still
        # gets the follow look above (a process only on a change).
        #
        # V66 test36: the same moment also looks at where the music went, once, and publishes
        # the new route with that output's EQ (one audio dump per stream event, none while
        # nothing changes).
        #
        # DSP plan D2: the kernel's PCM state is looked at every 5 s with the screen on (it was
        # every minute, every 10 s when the outputs' EQs differed), and every stream that opens
        # wakes the attacher - a start from silence and a new stream next to one playing alike.
        # This branch used to signal only through a route change, so music started on the
        # output already published waited for the attacher's own 30 s check (an effect lost to
        # an audioserver restart) or for a minute here. The 5 s look is the shell reading one
        # line per playback substream (or the audio server's thread counters) and the governor's
        # state file: no binder call, no dump, no process besides the sleep - the same cost the
        # filtered branch below has always had with the screen on. With the screen off (or the
        # screen state unreadable) the minute stays, so a start in the dark is still seen
        # within a minute and the screen-off cost is what it was. Since plan D3 the attacher
        # also hears the audio policy itself (an output opening or a route change wakes it
        # within a second, see asb_dsp_wake.h); this look still publishes the route, takes the
        # journal's start look and asks the follow look, so it stays. A shorter one would wake
        # the phone all day for an event that happens a few times a day.
        _all_iv=60
        if _dsp_on && command -v asb_audio_sig >/dev/null 2>&1; then
          _aa_sig=""; asb_audio_sig
          # Opened, not closed: a stream ending next to the music (a notification sound) changes
          # nothing for the effect, and at a 5 s look it would cost a dump and a follow look
          # twice per notification. Music moving to another output opens a stream there.
          _all_new=""
          for _e in $_aa_sig; do case " $_all_sig " in *" $_e "*) ;; *) _all_new=1; break ;; esac; done
          _all_ev=""
          [ -z "$_all_new" ] && _ev_due && _all_ev=1
          if [ -n "$_all_new" ] || [ -n "$_all_ev" ]; then
            _route_look
            _ev_sync
            if [ -n "$_all_new" ]; then
              [ -z "$_all_sig" ] && _dsp_start_look "$_now" all
              pkill -USR1 -f asb_dsp_attach 2>/dev/null \
                || killall -USR1 asb_dsp_attach 2>/dev/null || true
              [ -n "$_j_on" ] && _dsp_start_signalled
            fi
            if [ -n "$_now" ] && [ "$_now" != "$(getprop persist.asb.dsp.route 2>/dev/null)" ]; then
              _prev_route="$_now"
              _route_publish "$_now" all
            fi
            [ -n "$_all_new" ] && _dsp_follow_ask ""
          fi
          [ -z "$_aa_sig" ] && [ -n "${_aa_mode:-}" ] && _quiet_now
          _all_sig="$_aa_sig"
          if command -v asb_audio_screen >/dev/null 2>&1; then
            asb_audio_screen; [ "${_aa_s:-}" = 1 ] && _all_iv=5
          fi
        else
          _dsp_offload_release
        fi
        sleep "$_all_iv"; continue ;;
    esac
    _dsp_on || { _dsp_offload_release; sleep 60; continue; }
    # 17.12: the governor's screen= first (shell builtins); the forking probe every 5 s was most of
    # service.sh's 6.8 s/h of CPU with a Bluetooth-only filter.
    _dsp_ss=""; command -v asb_audio_screen >/dev/null 2>&1 && asb_audio_screen
    case "${_aa_s:-}" in 0) _dsp_ss=false ;; 1) _dsp_ss=true ;; *) _dsp_ss="$(asb_screen_state)" ;; esac
    case "$_dsp_ss" in
      false|Asleep)
        # Screen off: no timed dumps, but a playback stream that opened, closed or moved
        # still gets one pass. Bluetooth connecting with the screen off moves music to a
        # new PCM; without this the published route stayed on the old output until the
        # screen came on, and with a filter set the effect kept boosting (or kept
        # releasing - fix77) for the wrong output for the whole listening session.
        command -v asb_audio_screen >/dev/null 2>&1 && asb_audio_screen
        _s0="${_aa_s:-}"; _so=0
        while [ "$_so" -lt 12 ]; do
          sleep 5; _so=$((_so + 1))
          command -v asb_audio_screen >/dev/null 2>&1 || continue
          asb_audio_screen
          [ "${_aa_s:-}" = 1 ] && [ "$_s0" != 1 ] && break
        done
        if [ "$_so" -lt 12 ]; then _wake=1; _iv=5; continue; fi
        _aa_sig=""; command -v asb_audio_sig >/dev/null 2>&1 && asb_audio_sig
        _sig_off="$_aa_sig"
        [ -z "$_sig_off" ] && [ -n "${_aa_mode:-}" ] && _quiet_now
        _idle_track "$_sig_off"
        if [ "$_sig_off" = "${_prev_sig:-}" ]; then
          { _idle_due || _ev_due; } && _force=1 || continue
        fi
        ;;
    esac
    # Back off while nothing moves. A dump of the audio service every 5 s is about 720
    # framework dumps an hour of screen-on time - each one a process spawn plus a
    # system_server walk of every stream, player and device - and on most passes the
    # answer is the same as last time. The interval doubles on each unchanged pass up to
    # 30 s and drops back to 5 s the moment the route changes or playback starts, so a
    # video starting is caught within seconds, a route change during playback within 15 s,
    # and an idle screen costs two dumps a minute instead of twelve.
    #
    # Between dumps, the kernel's own PCM state is watched: /proc/asound lists every open
    # playback substream with "state: RUNNING", a plain file read with no binder call. A
    # stream opening or closing there means playback started, stopped or moved, and forces
    # a dump on this pass whatever the interval - so backing off never delays the effect
    # landing on a video that just started.
    sleep 5
    _since=$(( ${_since:-0} + 5 ))
    _aa_sig=""; command -v asb_audio_sig >/dev/null 2>&1 && asb_audio_sig
    _sig="$_aa_sig"
    [ -z "$_sig" ] && [ -n "${_aa_mode:-}" ] && _quiet_now
    _idle_track "$_sig"
    if [ "$_sig" != "${_prev_sig:-}" ]; then
      _prev_sig="$_sig"; _iv=5
    elif [ -n "$_force" ]; then
      :
    elif _ev_due; then
      _iv=5
    elif [ -z "$_sig" ] && [ -n "${_pcm_known:-}" ] && [ -n "$_prev_route" ]; then
      # Nothing is playing and nothing started: the route cannot matter to the effect until
      # a stream opens, and opening one changes $_sig above and forces a dump at once. The
      # 30 s back-off still dumped the audio service twice a minute for as long as the
      # screen was on with nothing playing. Only where the kernel exposes PCM state at all.
      # Except the one look a minute in (fix137, above).
      _idle_due || continue
    elif [ "$_since" -lt "${_iv:-5}" ]; then
      continue
    fi
    if [ -n "${_aa_mode:-}" ]; then _pcm_known=1; else _pcm_known=""; fi
    _since=0
    _route_look
    _ev_sync
    [ -n "$_now" ] || { _iv=$(( ${_iv:-5} * 2 )); [ "$_iv" -gt 30 ] && _iv=30; continue; }
    # Wake the attacher when playback STARTS, not only on a route change: its idle poll is
    # 30 s, so opening a video otherwise gives up to half a minute of stock volume before
    # the effect lands, which reads as the feature being broken.
    # DSP plan D1: a start on a selected output gets its journal line (the look before the
    # signal, see _dsp_start_look); the signal itself is unchanged.
    _start=""
    [ "$_play_now" = "1" ] && [ "${_prev_play:-0}" = "0" ] && _start=1
    if [ -n "$_start" ]; then
      case "+$_f+" in *"+$_now+"*) _dsp_start_look "$_now" "$_f" ;; esac
      pkill -USR1 -f asb_dsp_attach 2>/dev/null \
        || killall -USR1 asb_dsp_attach 2>/dev/null || true
      [ -n "$_j_on" ] && _dsp_start_signalled
    fi
    [ "$_play_now" = 0 ] && _quiet_now
    if [ "$_play_now" = "1" ] && { [ -n "$_start" ] || [ "$_now" != "$_prev_route" ]; }; then
      case "+$_f+" in *"+$_now+"*) _dsp_follow_ask "$_now" ;; esac
    fi
    if [ "$_now" = "$_prev_route" ] && { [ "$_play_now" = "${_prev_play:-0}" ] || [ "$_play_now" = 0 ]; }; then
      # 15 s ceiling while something plays: a Bluetooth link dropping mid-song moves the
      # sound to the speaker, and the Bluetooth-only gain should not follow it for long.
      _ivmax=30; [ "$_play_now" = 1 ] && _ivmax=15
      # V67: where the attacher hears the audio policy (port=on), a link that drops moves the event
      # count and _ev_due asks within 5 s; the timed dump is only a safety net then, once a minute.
      case "$_evl" in *" port=on "*) _ivmax=60 ;; esac
      _iv=$(( ${_iv:-5} * 2 )); [ "$_iv" -gt "$_ivmax" ] && _iv=$_ivmax
    else
      _iv=5
    fi
    _prev_play="$_play_now"
    [ "$_now" = "$_prev_route" ] && [ "$(getprop persist.asb.dsp.route 2>/dev/null)" = "$_now" ] && continue
    _prev_route="$_now"
    _route_publish "$_now" "$_f"
  done
) >/dev/null 2>&1 &

# Put the OEM toggles back the way they were before this module arrived.
#
# Runs once, late, and then deletes its own record. Installing ASB changes the memory
# configuration enough that OxygenOS re-enables RAM expansion on the next boot; the
# user who had it off gets it back off, and a user who turns it on afterwards is never
# contradicted because the record is gone by then.
#
# Skipped entirely when the user asked ASB to manage these - then the profile owns them.
(
  sleep 120
  [ -s /data/adb/asb/oem_preinstall ] || exit 0
  _oemmg="$(grep -E '^[[:space:]]*UX_MANAGE_OEM_TOGGLES=' "$MODDIR/config/governor.conf" 2>/dev/null \
            | head -1 | sed 's/.*=//' | tr -d ' \r')"
  if [ "$_oemmg" = "1" ]; then
    rm -f /data/adb/asb/oem_preinstall 2>/dev/null
    exit 0
  fi
  command -v settings >/dev/null 2>&1 || exit 0
  while IFS="|" read -r _ok _ov; do
    [ -n "$_ok" ] || continue
    _now="$(settings get global "$_ok" 2>/dev/null)"
    case "$_now" in ''|null) _now=null ;; esac
    [ "$_now" = "$_ov" ] && continue
    if [ "$_ov" = "null" ]; then
      # It was unset before we arrived, so unset is what "as found" means. Writing a 0
      # is not the same: OxygenOS treats the key being absent as its own default and a
      # stored 0 as a deliberate choice.
      settings delete global "$_ok" >/dev/null 2>&1 \
        && asb_log "oem toggle $_ok was $_now, cleared (unset before install)"
    else
      settings put global "$_ok" "$_ov" >/dev/null 2>&1 \
        && asb_log "oem toggle $_ok was $_now, restored to $_ov (as found before install)"
    fi
  done < /data/adb/asb/oem_preinstall
  rm -f /data/adb/asb/oem_preinstall 2>/dev/null
) >/dev/null 2>&1 &

# Governor liveness (fix144). The governor scheduled "asb_watchdog.sh --once" itself - which
# cannot catch its own death - and that script exited on its first line anyway (ASB_GOV_ENABLED
# is not in the governor's environment). A governor that crashed left its last ceilings in
# place until the next reboot: a LIGHT_IDLE cap on the prime is a slow phone, a HEAVY one a
# warm one. A clean stop (stock, restore, Smart reset, SIGTERM) removes the pid file, so a pid
# file whose process is gone is a death. Builtins only (read, kill -0) on the housekeeping
# loop's 5-minute tick; at most three restarts in 30 minutes - a crash loop is logged, not fed.
# asb_gov_liveness_begin
asb_gov_liveness() {
  _glf="${ASB_GOV_PIDFILE:-/dev/.asb/governor.pid}"
  # post_boot leaves this when its start failed with no pid file: that counts as a death too.
  _glsf="${ASB_GOV_STARTFAIL_FILE:-/dev/.asb/gov_start_failed}"
  { [ -f "$_glf" ] || [ -f "$_glsf" ]; } && [ ! -f "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ] || return 0
  # When the no-governor fallback below started the resident watchdog loop, recovery
  # belongs to it: it keeps the recovery ledger, the L2/L3 escalation and the lock.
  # Two restart paths for one governor would race - the watchdog wins because it knows more.
  [ -f "${ASB_WD_RESIDENT_FILE:-/dev/.asb/watchdog_resident}" ] && return 0
  _gl_pid=""; read -r _gl_pid < "$_glf" 2>/dev/null
  case "$_gl_pid" in ''|*[!0-9]*) _gl_pid=0 ;; esac
  if [ "$_gl_pid" -gt 1 ] && kill -0 "$_gl_pid" 2>/dev/null; then rm -f "$_glsf" 2>/dev/null; return 0; fi
  [ "$_gl_pid" -gt 1 ] || [ -f "$_glsf" ] || return 0
  _gl_who="pid $_gl_pid had died without a clean stop"; [ "$_gl_pid" -gt 1 ] || _gl_who="the boot start had failed"
  _gl_prof=""; read -r _gl_prof < "$MODDIR/current_profile" 2>/dev/null
  _gl_t="$(date +%s 2>/dev/null || echo 0)"
  [ $(( _gl_t - ${_gl_w0:-0} )) -ge 1800 ] 2>/dev/null && { _gl_w0="$_gl_t"; _gl_n=0; }
  if [ "$_gl_prof" = stock ]; then
    rm -f "$_glf" "$_glsf" 2>/dev/null
  elif [ "${_gl_n:-0}" -lt 3 ]; then
    _gl_n=$(( ${_gl_n:-0} + 1 ))
    rm -f "$_glf" 2>/dev/null
    if asb_governor_start; then
      rm -f "$_glsf" 2>/dev/null
      asb_log "governor: $_gl_who - restarted ($_gl_n in 30 min)"
    else
      asb_log "governor: $_gl_who - restart failed"
    fi
  elif [ "${_gl_n:-0}" -eq 3 ]; then
    _gl_n=4
    asb_log "governor: died again after 3 restarts in 30 min - left stopped until the window passes; send asbdiag"
  fi
  return 0
}
# asb_gov_liveness_end

# Whose CPU the five-minute pass is. asbdiag shows this script as one figure for all its loops, and
# the pass starts a dozen helpers, so a slow one could not be told from the rest. The children's
# time the kernel keeps for this shell (cutime + cstime, /proc/self/stat) is read with the shell's
# own read before and after each helper; the totals go to /dev/.asb/housekeeping_cpu once a pass.
# No process is started for it.
# asb_hk_cpu_begin
_hk_nl='
'
asb_hk_read() {
  _hk_j=""; _hk_l=""
  { IFS= read -r _hk_l < "${ASB_HK_STAT:-/proc/self/stat}"; } 2>/dev/null
  # Fields after the last ")" (a process name can hold spaces): cutime is the 14th, cstime the 15th.
  set -- ${_hk_l##*")"}
  [ $# -ge 15 ] || return 0
  _hk_j=$(( ${14} + ${15} ))
}
asb_hk_uptime() {
  _hk_u=""
  { read -r _hk_u _hk_x < "${ASB_HK_UPTIME:-/proc/uptime}"; } 2>/dev/null
  _hk_u="${_hk_u%%.*}"; case "$_hk_u" in ''|*[!0-9]*) _hk_u=0 ;; esac
}
asb_hk_start() { _hk_names=""; _hk_n=0; asb_hk_uptime; _hk_since="$_hk_u"; asb_hk_read; _hk_last="$_hk_j"; }
# asb_hk_add NAME - what the children cost since the last mark belongs to NAME.
asb_hk_add() {
  asb_hk_read
  [ -n "$_hk_j" ] || return 0
  [ -n "$_hk_last" ] || _hk_last="$_hk_j"
  case " $_hk_names " in *" $1 "*) ;; *) _hk_names="$_hk_names $1"; eval "_hkc_$1=0" ;; esac
  eval "_hkc_$1=\$(( _hkc_$1 + _hk_j - _hk_last ))"
  _hk_last="$_hk_j"
}
asb_hk_write() {
  [ -n "$_hk_names" ] || return 0
  _hk_n=$((_hk_n + 1)); asb_hk_uptime
  _hk_o="passes=$_hk_n since=$_hk_since at=$_hk_u"
  for _hk_k in $_hk_names; do eval "_hk_v=\$_hkc_$_hk_k"; _hk_o="$_hk_o${_hk_nl}cpu|$_hk_k|$((_hk_v * 10))"; done
  echo "$_hk_o" 2>/dev/null > "${ASB_HK_FILE:-/dev/.asb/housekeeping_cpu}"
}
# asb_hk_cpu_end

# Watch what holds the phone awake. This is a night-scale problem, so it must never turn
# into a periodic screen-on job or be the source of the wakeups it measures.
(
  # Scheduled on WALL time, checked every 5 min of awake time.
  #
  # This was "sleep 1800", and sleep counts only time the CPU is awake: on a phone that
  # sleeps well (4 % awake in an OP15 night capture) 30 min of sleep took ~12 h, so the
  # wakelock watcher, the screen-off classifier and GNSS trim never ran overnight at all -
  # that capture has an empty screen-off class trace, and the fitness limit chosen at
  # 00:53 was not applied while the pedometer held the CPU. A 5-min sleep that compares
  # the wall clock costs nothing extra (it never wakes the phone; it runs when the phone is
  # awake anyway) and lets the hourly pass happen at the first wake after the hour.
  _ho_last="$(date +%s 2>/dev/null || echo 0)"
  _wd_last="$_ho_last"
  asb_hk_start
  while true; do
    sleep 300
    # The half-hourly and hourly work below ends in "continue" at many points: it is counted here.
    asb_hk_add periodic
    if [ ! -f /dev/.asb/safe_mode ] && [ -f "$MODDIR/runtime/asb_vendor_cap.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_vendor_cap.sh" sync >/dev/null 2>&1
    fi
    asb_hk_add vendor_cap
    if [ ! -f /dev/.asb/safe_mode ] && [ -f "$MODDIR/runtime/asb_bt_codec.sh" ]; then
      _bt_p=""
      [ -s "${ASB_CONFIG_STATE:-/data/adb/asb}/bt_ldac.pid" ] && IFS='|' read -r _bt_p _bt_x < "${ASB_CONFIG_STATE:-/data/adb/asb}/bt_ldac.pid" 2>/dev/null
      case "$_bt_p" in ''|*[!0-9]*) _bt_p=0 ;; esac
      if ! grep -q asb_btcodec "/proc/$_bt_p/cmdline" 2>/dev/null \
         && grep -E '^[[:space:]]*bt_ldac_(quality|rate)=' "$MODDIR/config/governor.conf" 2>/dev/null | sed 's/.*=//' | tr -d ' \r' | grep -qv '^auto$'; then
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_bt_codec.sh" apply >/dev/null 2>&1
      fi
    fi
    asb_hk_add bt_codec
    # Reconcile the two exact-name wakeup policies on this existing bounded pass. The helper
    # writes only when screen state, policy or kernel readback changed; it starts no worker.
    if [ ! -f /dev/.asb/safe_mode ] && [ -f "$MODDIR/runtime/asb_wakeup_blocker.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakeup_blocker.sh" apply auto >/dev/null 2>&1 || true
    fi
    asb_hk_add wakeup_blocker
    # The fitness limit right after boot (fix143): OPlus' boot-time sweep resets the
    # WAKE_LOCK app-op and the hourly screen-off pass below was the first to set it again.
    # The first two ticks (about 5 and 10 minutes of awake time) put it back, screen on or
    # off - appops for the few fitness apps, and nothing unless wakelock_fitness=limit.
    if [ "${_fit_boot:-0}" -lt 2 ]; then
      _fit_boot=$(( ${_fit_boot:-0} + 1 ))
      if [ -f "$MODDIR/runtime/asb_wakelock_watch.sh" ]; then
        if grep -E '^[[:space:]]*wakelock_fitness=' "$MODDIR/config/governor.conf" 2>/dev/null \
             | head -1 | sed 's/.*=//' | tr -d ' \r' | grep -qiE '^(limit|strict)$'; then
          MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakelock_watch.sh" fitness >/dev/null 2>&1
        fi
        # fix276: user-named WAKE_LOCK limits get the same bounded boot re-apply. The manual
        # pass is a no-op without its ledger and reads no batterystats or device identifiers.
        if [ -s /data/adb/asb/wakelock_manual ]; then
          MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakelock_watch.sh" manual-reapply >/dev/null 2>&1
        fi
      fi
      if [ -s /data/adb/asb/notif_fix ] && [ -f "$MODDIR/runtime/asb_notif_fix.sh" ]; then
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_notif_fix.sh" reapply >/dev/null 2>&1
      fi
      if { [ -s /data/adb/asb/keystore_fix/apps ] || [ -s /data/adb/asb/keystore_fix/trial ]; } && [ -f "$MODDIR/runtime/asb_keystore_fix.sh" ]; then
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_keystore_fix.sh" apply >/dev/null 2>&1
      fi
      # Refresh an explicitly enabled automatic Zygisk allowlist after Package Manager is up.
      # This uses the existing five-minute service pass; it starts no worker and writes nothing
      # when the candidate list is unchanged or Package Manager is not ready.
      if [ "${_fit_boot:-0}" = 1 ] && [ -f "$MODDIR/runtime/asb_zygisk_park.sh" ]; then
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_park.sh" unpark >/dev/null 2>&1
      fi
      if [ "${_fit_boot:-0}" = 1 ] && [ -f /data/adb/asb/zygisk_observer/auto ]; then
        ASB_ZYGISK_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk.sh" auto-refresh >/dev/null 2>&1
      fi
    fi
    asb_gov_liveness
    asb_hk_add boot_and_governor
    # Plan B3: the battery passport's two counters (time hot, time at 90 % or more) and its
    # weekly capacity record ride this pass; the helper only reads the battery nodes.
    if [ -f "$MODDIR/runtime/asb_readouts.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_readouts.sh" batt-tick >/dev/null 2>&1
    fi
    asb_hk_add readouts
    if [ -f /data/adb/asb/zygisk_guard ] && [ -f "$MODDIR/runtime/asb_zygisk_guard.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_guard.sh" tick >/dev/null 2>&1
    fi
    asb_hk_add zygisk_guard
    if [ -f /data/adb/asb/zygisk_aot ] && [ -f "$MODDIR/runtime/asb_zygisk_aot.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_aot.sh" tick >/dev/null 2>&1
    fi
    asb_hk_add zygisk_aot
    if [ -d /data/adb/asb/lsp_lite ] && [ -f "$MODDIR/runtime/asb_lsposed_lite.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lsposed_lite.sh" tick >/dev/null 2>&1
    fi
    asb_hk_add lsposed_lite
    if [ -f "$MODDIR/runtime/asb_smart7.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_smart7.sh" tick >/dev/null 2>&1
    fi
    asb_hk_add smart7
    # Smart V8 stage 4: the authority desk (proposals, grants, the daily limit, the journal) on
    # this existing pass; it starts no worker and reads the next alarm only on screen-off or plug.
    if [ ! -f /dev/.asb/safe_mode ] && [ -f "$MODDIR/runtime/asb_smart_authority.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_smart_authority.sh" tick >/dev/null 2>&1
    fi
    asb_hk_add smart_authority
    if [ -f /data/adb/asb/logkit/full_day_resume ] && [ -f "$MODDIR/runtime/asb_debug_support.sh" ]; then
      ASB_DEBUG_SUPPORT_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_debug_support.sh" full-day-revive >/dev/null 2>&1
    fi
    _ho_now="$(date +%s 2>/dev/null || echo 0)"
    # Ten-minute work: every second pass, i.e. every ten minutes of awake time - the cadence
    # of the two loops that used to keep a shell and a sleep alive for this (V66 test35).
    _p10=$(( ${_p10:-0} + 1 ))
    if [ "$_p10" -ge 2 ]; then
      _p10=0
      # LSPosed modules-log sweep (fix197). The verbose setting is written once and persists
      # in LSPosed itself; the modules log - what the LSPosed modules write - has no switch,
      # so while the card says off this empties it every ten minutes (an OP15 grew 20 MB an
      # hour). The setting itself is never written here: the sweep command only empties logs,
      # and only while the card says off - "keep" leaves LSPosed completely alone. The config
      # is re-read each time, so toggling the card needs no reboot to start or stop it;
      # without LSPosed this is one directory test.
      if [ -d "${ASB_LSPD_DIR:-/data/adb/lspd}" ] && [ -f "$MODDIR/runtime/asb_lsposed.sh" ]; then
        case "$(grep -E '^[[:space:]]*lsposed_verbose=' "$MODDIR/config/governor.conf" 2>/dev/null \
                | tail -1 | sed 's/^[^=]*=//; s/#.*//' | tr -d ' \r')" in
          off) sh "$MODDIR/runtime/asb_lsposed.sh" sweep >/dev/null 2>&1 ;;
        esac
      fi
      # The aggressive background-trim six-hour pass, only while BG_TRIM_LEVEL was aggressive
      # at boot and has not been switched away since (asb_bg_trim_periodic).
      if [ -f "${ASB_BG_PERIODIC:-/dev/.asb/bg_trim_periodic}" ] && command -v asb_bg_trim_periodic_tick >/dev/null 2>&1; then
        asb_bg_trim_periodic_tick "$_ho_now"
      fi
    fi
    asb_hk_add other
    asb_hk_write
    [ $(( _ho_now - _wd_last )) -ge 1800 ] 2>/dev/null || continue
    _wd_last="$_ho_now"
    # RAM-backed logs: one size check each per half hour, a cut only past 256 KB.
    if command -v asb_log_cap >/dev/null 2>&1; then
      asb_log_cap "$ASB_STATE_LOG"
      asb_log_cap /dev/.asb_profile_state/apply_profile.log
    fi
    if [ -s /data/adb/asb/notif_fix ] && [ -f "$MODDIR/runtime/asb_notif_fix.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_notif_fix.sh" reapply >/dev/null 2>&1
    fi
    if { [ -s /data/adb/asb/keystore_fix/apps ] || [ -s /data/adb/asb/keystore_fix/trial ]; } && [ -f "$MODDIR/runtime/asb_keystore_fix.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_keystore_fix.sh" apply >/dev/null 2>&1
    fi
    # Plan E2: close the refresh-rate day once the date has changed. The SurfaceFlinger dump
    # is read only then (about once a day), never on the other passes.
    if [ -f "$MODDIR/runtime/asb_readouts.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_readouts.sh" refresh-tick >/dev/null 2>&1
    fi
    # Plan 4 L4: a missed route event cannot leave scan throttling off past this pass.
    if [ -d /data/adb/asb/aa_wifi ] && [ -f "$MODDIR/runtime/asb_aa_wifi.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_aa_wifi.sh" check >/dev/null 2>&1
    fi
    # Newly installed/removed user apps join/leave an opted-in automatic observation list on
    # the existing hourly pass. No package is selected for restriction by this refresh.
    if [ -f /data/adb/asb/zygisk_observer/auto ]; then
      ASB_ZYGISK_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk.sh" auto-refresh >/dev/null 2>&1
    fi
    if [ -f "$MODDIR/runtime/asb_zygisk_link.sh" ] && { [ -f /data/adb/asb/zygisk_guard ] || \
         grep -q '^[[:space:]]*zygisk_enabled=1' "$MODDIR/config/governor.conf" 2>/dev/null; }; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_link.sh" classes >/dev/null 2>&1
    fi
    # Bring the route link watcher back if it died.
#
# It is started once, post-boot, and never checked again. `ip monitor` blocks on a netlink
# socket, so it survives most things - but a diag from the field reads "route link watcher:
# NOT running", and after that the route windows silently stop surviving a network change.
# Nothing announces it; the tuning just quietly stops re-applying.
#
# Guarded by the same setting as the original launch, so a user with net_route_tune=off
# gets nothing started behind their back. pgrep costs one process every half hour.
_rw_mode="$(grep -E '^[[:space:]]*net_route_tune=' "$MODDIR/config/governor.conf" 2>/dev/null \
            | head -1 | sed 's/.*=//' | tr -d ' \r')"
case "$(grep -E '^[[:space:]]*net_congestion_(wifi|mobile)=' "$MODDIR/config/governor.conf" 2>/dev/null \
        | sed 's/.*=//' | tr -d ' \r' | grep -v '^auto$' | head -1)" in
  ?*) case "$_rw_mode" in auto|conservative|aggressive) : ;; *) _rw_mode=cc_only ;; esac ;;
esac
# Plan 4 L4 listens to the same route events.
{ asb_nt_smart_win wifi cc || asb_nt_smart_win mobile cc; } && case "$_rw_mode" in auto|conservative|aggressive) : ;; *) _rw_mode=cc_only ;; esac
[ -f /data/adb/asb/aa_wifi/on ] && case "$_rw_mode" in auto|conservative|aggressive) : ;; *) _rw_mode=cc_only ;; esac
[ -f /data/adb/asb/pdns.watch ] && case "$_rw_mode" in auto|conservative|aggressive) : ;; *) _rw_mode=cc_only ;; esac
# Plan N2: the per-network choice is made when a network is joined, by the same watcher.
grep -qE '^[[:space:]]*net_per_network=1' "$MODDIR/config/governor.conf" 2>/dev/null && case "$_rw_mode" in auto|conservative|aggressive) : ;; *) _rw_mode=cc_only ;; esac
case "$_rw_mode" in
  auto|conservative|aggressive|cc_only)
    if [ -f "$MODDIR/runtime/asb_net_routes.sh" ] && command -v ip >/dev/null 2>&1 \
       && ! sh "$MODDIR/runtime/asb_net_routes.sh" alive >/dev/null 2>&1; then
      ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_routes.sh" watch >/dev/null 2>&1 & ) &
      asb_log "net routes: link watcher restarted (was not running)"
    fi
    ;;
esac
    # Same for the video-refresh watcher. Its reconcile is idempotent: it starts the watcher
    # only when ltpo_video=1 and none is alive, and repairs a lowered peak a dead watcher
    # left behind - which is the case that matters, since nothing else would undo it.
    if [ -f "$MODDIR/runtime/asb_ltpo_video.sh" ] && \
       grep -qE '^[[:space:]]*ltpo_video=1' "$MODDIR/config/governor.conf" 2>/dev/null; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ltpo_video.sh" reconcile >/dev/null 2>&1
    fi
    # The helpers below collectively make many framework / PackageManager / app-ops calls.
    # Run only during a genuine screen-off window and only once per hour there.  A trial expiry
    # or GNSS cleanup does not justify waking the active user-facing system every 15 minutes.
    case "$(asb_screen_state)" in
      false|Asleep)
        [ $(( _ho_now - _ho_last )) -ge 3600 ] 2>/dev/null || continue
        _ho_last="$_ho_now"
        ;;
      *) continue ;;
    esac
    # Plan S3: the night maintenance window shares this hourly screen-off pass. The helper
    # decides (every three days, 01-06 h, on the charger, battery >= 50 %) and stops a step
    # as soon as the screen comes on or the charger goes.
    if [ -f "$MODDIR/runtime/asb_maintenance.sh" ] && \
       grep -qE '^[[:space:]]*night_maint_enable=1' "$MODDIR/config/governor.conf" 2>/dev/null; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_maintenance.sh" tick >/dev/null 2>&1
    fi
    [ -f "$MODDIR/runtime/asb_wakelock_watch.sh" ] || continue
    sh "$MODDIR/runtime/asb_wakelock_watch.sh" >/dev/null 2>&1
    # Trial expiry and rejected-write detection ride the same cycle: a probation that is
    # only checked when the user opens the UI is not a probation.
    # Bluetooth link health rides the same cycle: the evidence accumulates over a session,
    # so checking it once an hour would miss the window it appears in.
      # Gate each helper on its feature BEFORE spawning it, not inside it: a disabled
      # feature then costs a config read, not a shell process. The wakelock watcher and
      # the screen-off classifier always run - they record observations the diagnostic
      # reads whatever the settings are.
      _ho_cfg() { grep -E "^[[:space:]]*$1=" "$MODDIR/config/governor.conf" 2>/dev/null \
                    | head -1 | sed 's/.*=//' | tr -d ' \r'; }
      case "$(_ho_cfg bt_link_stability)" in
        ''|stable|stock) : ;;
        *) [ -f "$MODDIR/runtime/asb_bt_link_watch.sh" ] \
             && sh "$MODDIR/runtime/asb_bt_link_watch.sh" >/dev/null 2>&1 ;;
      esac
      # Only with a trial actually pending.
      if ls /data/adb/asb/trial/*.trial >/dev/null 2>&1; then
        [ -f "$MODDIR/runtime/asb_trial.sh" ] \
          && sh "$MODDIR/runtime/asb_trial.sh" check >/dev/null 2>&1
      fi
    # Classify the screen-off stretch alongside the wakelock snapshot: both answer
    # "what was actually happening", and running them together means the class and the
    # holder come from the same moment rather than from two different ones.
    [ -f "$MODDIR/runtime/asb_screenoff_class.sh" ] \
      && sh "$MODDIR/runtime/asb_screenoff_class.sh" >/dev/null 2>&1
    # Same cadence: both look for work that outlived the user's attention, and neither is
    # urgent enough to poll more often than the thing it is trying to save.
      # GNSS: when enabled, or when it was just turned off and apps still need their
      # location access restored (the helper does that once, then removes the file).
      case "$(_ho_cfg gnss_trim)" in
        1|on|true) _ho_gnss=1 ;;
        *) if [ -f /data/adb/asb/gnss_restricted ]; then _ho_gnss=1; else _ho_gnss=0; fi ;;
      esac
      if [ "$_ho_gnss" = "1" ] && [ -f "$MODDIR/runtime/asb_gnss_trim.sh" ]; then
        sh "$MODDIR/runtime/asb_gnss_trim.sh" >/dev/null 2>&1
      fi
  done
) >/dev/null 2>&1 &

# These helpers re-assert user choices, but several enter framework/package-manager code
# (`pm disable`, `cmd appops`, `cmd -w wifi`, DeviceIdle). Running them inline during a
# userspace reboot makes init wait behind service recovery and can turn a fast reboot into a
# visibly slow one. They are non-critical at the first frame: defer them until boot completed,
# then give framework services a short settle window. Every action remains enabled and is still
# applied on every boot; only its scheduling is changed.
(
  _asb_pb_wait=0
  while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_asb_pb_wait" -lt 180 ]; do
    sleep 1
    _asb_pb_wait=$((_asb_pb_wait + 1))
  done
  [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] || {
    asb_log "post_boot_tweaks: skipped (boot completion timeout)"
    exit 0
  }
  # One second, not eight - and the poll above is now 1s, not 3s.
  #
  # A timeline with an independent 1-second watcher shows boot_completed arriving at
  # 36s while post_boot_tweaks_begin was stamped at 44s. Those eight seconds were this
  # sleep plus up to three more lost in the polling interval: pure waiting, in the
  # window where the user is staring at a phone that has finished booting and is not
  # yet responsive.
  #
  # The pause exists to let the framework settle before the module starts writing, and
  # two seconds does that: boot_completed is itself the signal that the system is up,
  # so this is a courtesy margin rather than a real dependency.
  sleep 1
  # Also here: the 180 s waiter above gives up on a slower boot.
  echo 0 > /data/adb/asb/vendor_boot_counter 2>/dev/null
  asb_timeline_mark post_boot_tweaks_begin
  asb_log "post_boot_tweaks: begin"
  # Start the native Smart/profile governor only after Android's framework reports ready.
  # This is the material Stock/non-Stock difference: starting it during service init creates
  # metrics/sysfs traffic while zygote, PowerHAL and vendor services are still competing for
  # CPU.  Stock intentionally has no governor at all.
  if [ "${ASB_STOCK_PROFILE:-0}" != "1" ]; then
    asb_timeline_mark post_boot_governor_start_begin
    if command -v asb_governor_start >/dev/null 2>&1; then
      asb_governor_start || { [ ! -x "$ASB_GOV" ] || touch /dev/.asb/gov_start_failed 2>/dev/null; asb_log "post_boot: governor start failed - the 5-minute pass retries it"; }
    fi
    asb_timeline_mark post_boot_governor_start_complete
  else
    asb_timeline_mark post_boot_governor_stock_off
  fi
  # Traceur off once pm answers (in service init pm is not up yet and the baseline came out wrong).
  has pm && command -v asb_pm_disable >/dev/null 2>&1 && asb_pm_disable com.android.traceur

  # Fast boot counterpart to the existing deferred BG_TRIM/connectivity stages.
  # Do all optional profile CPU/VM/kernel/DSP/ZRAM work after Android reports completion.
  asb_timeline_mark post_boot_core_policy_begin
  asb_apply_deferred_core_boot
  asb_timeline_mark post_boot_core_policy_complete

  # Restore only a user-selected WebUI audio policy.  The `boot` mode applies properties without
  # restarting audioserver, so boot never gains an audio restart or Bluetooth reconnect side effect.
  if asb_audio_boot_policy_enabled && [ -f "$MODDIR/runtime/asb_audio_apply.sh" ]; then
    asb_timeline_mark post_boot_audio_user_policy_begin
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_audio_apply.sh" boot >/dev/null 2>&1 || \
      asb_log "audio runtime: explicit policy restore failed"
    asb_timeline_mark post_boot_audio_user_policy_complete
  fi

  # test39: a CPH2691 timeline had 63 s between the audio restore and post_boot_bgtrim_begin
  # with nothing stamped in between; each of these three owners gets its own begin/complete
  # pair so the next timeline names the one that took the time.
  if [ -f "$MODDIR/runtime/asb_gms_freeze.sh" ]; then
    asb_timeline_mark post_boot_gms_freeze_begin
    sh "$MODDIR/runtime/asb_gms_freeze.sh" >/dev/null 2>&1
    asb_timeline_mark post_boot_gms_freeze_complete
  fi
  if [ -f "$MODDIR/runtime/asb_gms_trim.sh" ]; then
    asb_timeline_mark post_boot_gms_trim_begin
    sh "$MODDIR/runtime/asb_gms_trim.sh" >/dev/null 2>&1
    asb_timeline_mark post_boot_gms_trim_complete
  fi
  if [ -f "$MODDIR/runtime/asb_system_tweaks.sh" ]; then
    asb_timeline_mark post_boot_system_tweaks_begin
    sh "$MODDIR/runtime/asb_system_tweaks.sh" >/dev/null 2>&1
    asb_timeline_mark post_boot_system_tweaks_complete
  fi

  if asb_feature_enabled BG_TRIM; then
    asb_timeline_mark post_boot_bgtrim_begin
    apply_bg_trim_runtime
    asb_timeline_mark post_boot_bgtrim_complete
  fi

  # Wi-Fi readiness/operstate polling, country policy and interface qdisc writes are applied
  # after Android's framework and link manager settle. On the OP15 they accounted for the
  # measured 19-second service_network_complete -> service_connectivity_complete interval.
  # The whole connectivity block runs in the background.
  #
  # It took 16 of the 46 seconds the module spends after boot_completed, and none of it
  # is on anyone's critical path: Wi-Fi country, power-save, DTIM, queue lengths and GPS
  # hygiene all apply to a radio that is already up and working with platform defaults.
  # A few of these poke the Wi-Fi stack and wait for it to answer, which is exactly the
  # kind of thing that should not sit between the user and a usable phone.
  #
  # Marks are kept inside the subshell so the next timeline still measures the stage -
  # it will simply no longer be on the line the user waits behind.
  (
    asb_timeline_mark post_boot_connectivity_begin
    if asb_feature_enabled WIFI; then
      asb_wifi_cc_heal
      apply_wifi_settings
      apply_wifi_country
      apply_wlan0_txqlen
      apply_wlan0_qdisc
      apply_wifi_pm
      apply_wifi_dtim
      ( asb_wifi_link_reassert ) >/dev/null 2>&1 &
    fi
    if asb_feature_enabled NET; then
      apply_mobile_qdisc
    fi
    asb_feature_enabled GPS && apply_gps_hygiene
    asb_timeline_mark post_boot_connectivity_complete
  ) &

  # These calls use Settings, DeviceIdle, package/service state or many framework IPCs. They
  # used to occupy the 11-second media/kernel -> runtime-core boot interval on the OP15.
  asb_timeline_mark post_boot_runtime_framework_begin
  # Framework Bluetooth policy is an explicit experimental opt-in.  Manual WebUI audio apply
  # remains available and does not route through this broad codec/offload/HFP policy block.
  if asb_bt_policy_enabled; then
    apply_bt_settings
    apply_bt_codec_policy
    apply_bt_volume_behavior
    apply_bt_audio_hygiene
  fi
  asb_feature_enabled LOG && apply_tracking_block
  asb_feature_enabled VM && apply_doze
  asb_feature_enabled VM && apply_network_stats_poll
  apply_extra_settings
  asb_stop_nonessential_services
  asb_timeline_mark post_boot_runtime_framework_complete

  # Athena: pm component state does not survive a reboot on every build, so re-assert it late.
  if [ -f "$MODDIR/runtime/asb_athena_apply.sh" ]; then
    case "$(grep -E '^[[:space:]]*athena_service=' "$MODDIR/config/governor.conf" 2>/dev/null \
            | head -1 | sed 's/.*=//' | tr -d ' \r')" in
      off) sh "$MODDIR/runtime/asb_athena_apply.sh" >/dev/null 2>&1 ;;
    esac
  fi

  # Network offload and route tuning do not need to delay initial UI or userspace reboot.
  [ -f "$MODDIR/runtime/asb_net_offload.sh" ] && \
    sh "$MODDIR/runtime/asb_net_offload.sh" >/dev/null 2>&1
  
  # Restore/reconcile the optional night charge ceiling once after boot. The recurring
  # pass below shares the existing network maintenance clock instead of adding a daemon.
  if [ -f "$MODDIR/runtime/asb_night_charge.sh" ]; then
    sh "$MODDIR/runtime/asb_night_charge.sh" apply >/dev/null 2>&1
  fi

  # Re-apply when new receive queues appear.
  #
  # This ran exactly once, at boot. But rmnet interfaces are created when the data call is
  # established and re-created on every network change - roaming, a SIM switch, airplane
  # mode, or the tower hopping this user sees on two SIMs in a weak-signal area. A queue
  # that appears after boot never gets its rps_cpus written, so packet processing lands on
  # whichever core the interrupt picked, typically a big one.
  #
  # That matters most for exactly the phone this was found on: 1.5 GB of mobile data in two
  # and a half hours. Steering that to the little cluster does not reduce the traffic, it
  # makes each packet cheaper - which is the only lever the module actually has here.
  #
  # Counting queues is a directory listing, not a write. When the count changes the script
  # re-runs and rewrites every queue, including the ones it already owned; that is cheap and
  # idempotent, and far simpler than tracking which interface came and went.
  (
    _no_prev=""
    while true; do
      # Two minutes with the screen on, ten with it off.
      #
      # The body of this loop is almost entirely screen-on work: it re-applies packet
      # steering when interfaces change and signals the DSP attacher when playback
      # starts. With the screen off it wakes, reads one property, flushes a pending
      # broadcast on the rare occasion there is one, and goes back to sleep - 30 wakeups
      # an hour to do nothing, on the phone where wakeups are the whole cost.
      #
      # The deferred broadcast is the only thing here that must still run with the screen
      # off, and it is not urgent: it exists precisely because it should NOT fire while
      # the user is looking. Ten minutes late is invisible.
      # One screen read, used twice: for the sleep length and for the branch below.
      # Two dumpsys calls per iteration would cost more than the wakeup this loop saves.
      _nl_scr="$(asb_screen_state)"
      case "$_nl_scr" in
        false|Asleep) sleep 600 ;;
        *)            sleep 120 ;;
      esac
      if [ -f "$MODDIR/runtime/asb_night_charge.sh" ]; then
        _nc_want="$(grep -E '^[[:space:]]*night_charge_enable=' "$MODDIR/config/governor.conf" 2>/dev/null \
                    | head -1 | sed 's/.*=//' | tr -d ' \r')"
        if [ "$_nc_want" = "1" ] || [ -f /data/adb/asb/night_charge.ledger ] || [ -f /data/adb/asb/smart_auth/charge_wake ]; then
          sh "$MODDIR/runtime/asb_night_charge.sh" tick >/dev/null 2>&1
        fi
      fi
      # Plan B2/B6: charging pause (game, heat) and quiet night charging, each only after its
      # live test passed on this phone; the helper releases what it holds when the reason ends.
      if [ -f "$MODDIR/runtime/asb_charge_extra.sh" ] && { grep -qE '^[[:space:]]*(charge_pause=(game|heat|both)|night_quiet_charge=1)' "$MODDIR/config/governor.conf" 2>/dev/null \
           || [ -f /data/adb/asb/charge_pause.ledger ] || [ -f /data/adb/asb/charge_quiet.ledger ] || [ -f /data/adb/asb/smart_auth/quiet_charge ]; }; then
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_charge_extra.sh" tick >/dev/null 2>&1
      fi
      # Plan E4: Extra dim during the quiet night hours, and off again in the morning.
      if grep -qE '^[[:space:]]*feel_night_dim=on' "$MODDIR/config/governor.conf" 2>/dev/null || [ -f /data/adb/asb/night_dim.ledger ]; then
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_display_ui_apply.sh" dim-tick >/dev/null 2>&1
      fi
      # With a broadcast waiting the screen is read again: ten minutes may have passed since, and a
      # phone unlocked in between would get its whole interface rebuilt in the user's hands.
      case "$_nl_scr" in
        false|Asleep) [ ! -f /data/adb/asb/anim_broadcast_pending ] || _nl_scr="$(asb_screen_state)" ;;
      esac
      case "$_nl_scr" in
        false|Asleep)
          # Screen just went off: flush a configuration broadcast held back earlier.
          #
          # profile_core defers it rather than dropping it - the animation scales really
          # did change and the framework has to be told. Screen-off is when that costs
          # nothing: no views to rebuild, no rotation to collide with, and SystemUI is not
          # in the middle of anything. Sending it while the user was watching is the one
          # plausible way this module could have contributed to a SystemUI restart.
          if [ -f /data/adb/asb/anim_broadcast_pending ]; then
            rm -f /data/adb/asb/anim_broadcast_pending 2>/dev/null
            am broadcast -a android.intent.action.CONFIGURATION_CHANGED >/dev/null 2>&1 || true
          fi
          continue ;;
      esac
      # Plan E5: DC dimming by brightness rides this screen-on pass; it reads two backlight
      # files and writes only when the side of the threshold changed.
      if grep -qE '^[[:space:]]*feel_dc_dimming=auto' "$MODDIR/config/governor.conf" 2>/dev/null; then
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_display_ui_apply.sh" dc-tick >/dev/null 2>&1
      fi
      # Plan N4: Wi-Fi power save "Live" sees a phone or app call within this pass (a game is
      # seen at once by the Smart tuner).
      if grep -qE '^[[:space:]]*wifi_powersave=live' "$MODDIR/config/governor.conf" 2>/dev/null; then
        MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_ps.sh" tick >/dev/null 2>&1
      fi
      _no_now="$(ls -d /sys/class/net/*/queues/rx-* 2>/dev/null | wc -l):$(cat /sys/class/net/wlan*/tx_queue_len 2>/dev/null | tr '\n' ,)"
      [ "$_no_now" = "$_no_prev" ] && continue
      _no_prev="$_no_now"
      [ -f "$MODDIR/runtime/asb_net_offload.sh" ] && \
        sh "$MODDIR/runtime/asb_net_offload.sh" >/dev/null 2>&1
      # Keep what the run left, not what it found (V66 test31): the run rewrites the Wi-Fi
      # queue length itself, so the pre-run value made the next tick see a change and apply
      # everything again (field logs: wlan2 re-applied with nothing changed).
      _no_prev="$(ls -d /sys/class/net/*/queues/rx-* 2>/dev/null | wc -l):$(cat /sys/class/net/wlan*/tx_queue_len 2>/dev/null | tr '\n' ,)"
    done
  ) &
  if [ -f "$MODDIR/runtime/asb_doze_apply.sh" ]; then
    case "$(grep -E '^[[:space:]]*doze_level=' "$MODDIR/config/governor.conf" 2>/dev/null \
            | head -1 | sed 's/.*=//' | tr -d ' \r')" in
      moderate|aggressive|night|extreme) sh "$MODDIR/runtime/asb_doze_apply.sh" >/dev/null 2>&1 ;;
    esac
  fi
  [ -f "$MODDIR/runtime/asb_log_apply.sh" ] && \
    sh "$MODDIR/runtime/asb_log_apply.sh" >/dev/null 2>&1

  # LSPosed modules-log sweep (fix197): every ten minutes on the five-minute pass above
  # (V66 test35 - it was a loop of its own that lived for the whole uptime).

  if [ -f "$MODDIR/runtime/asb_net_apply.sh" ]; then
    _asb_net_any=0
    # Per-link keys too: a config with the global switch on auto and only Wi-Fi or mobile
    # pinned never ran the apply at boot, so the per-link choice the WebUI showed was not
    # in force until the user touched a network setting again.
    for _nk in net_congestion net_qdisc wifi_country wifi_scan_throttle \
               net_congestion_wifi net_congestion_mobile net_qdisc_wifi net_qdisc_mobile; do
      _nv="$(grep -E "^[[:space:]]*$_nk=" "$MODDIR/config/governor.conf" 2>/dev/null \
             | head -1 | sed 's/.*=//' | tr -d ' \r')"
      case "$_nv" in ''|auto) : ;; *) _asb_net_any=1 ;; esac
    done
    # The unusable/aggressive rungs of "Leave bad Wi-Fi" set Android's avoid-bad-Wi-Fi switch
    # in this pass, and a rung lowered since needs its value put back (fix134). With every
    # other network key on auto the apply never ran at boot, so the switch was never set.
    case "$(grep -E '^[[:space:]]*net_wifi_leave=' "$MODDIR/config/governor.conf" 2>/dev/null \
            | head -1 | sed 's/.*=//' | tr -d ' \r')" in
      unusable|aggressive) _asb_net_any=1 ;;
    esac
    # asb_net_mtu.sh is the only writer of tcp_mtu_probing and runs inside this pass.
    grep -qE '^[[:space:]]*net_mtu_probing=on' "$MODDIR/config/governor.conf" 2>/dev/null && _asb_net_any=1
    [ -f /data/adb/asb/avoid_bad_wifi.prev ] && _asb_net_any=1
    { asb_nt_smart_win wifi cc || asb_nt_smart_win wifi q || asb_nt_smart_win mobile cc || asb_nt_smart_win mobile q; } && _asb_net_any=1
    if [ "$_asb_net_any" = "1" ]; then
      sh "$MODDIR/runtime/asb_net_apply.sh" >/dev/null 2>&1
      asb_log "net settings re-asserted (post-boot)"
    fi

    # Route windows follow the link, so start their watcher only after framework networking settles.
    _asb_rt="$(grep -E '^[[:space:]]*net_route_tune=' "$MODDIR/config/governor.conf" 2>/dev/null \
               | head -1 | sed 's/.*=//' | tr -d ' \r')"
    # The watcher also puts per-route congctl back after a reconnect, so it is needed
    # whenever a per-link algorithm is pinned, even with route windows off.
    case "$(grep -E '^[[:space:]]*net_congestion_(wifi|mobile)=' "$MODDIR/config/governor.conf" 2>/dev/null \
            | sed 's/.*=//' | tr -d ' \r' | grep -v '^auto$' | head -1)" in
      ?*) case "$_asb_rt" in auto|conservative|aggressive) : ;; *) _asb_rt=cc_only ;; esac ;;
    esac
    # Plan X4: check the stage 3 tweaks once per firmware and passport, in the background.
    [ -f "$MODDIR/runtime/asb_probe.sh" ] && \
      ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_probe.sh" boot >/dev/null 2>&1 & ) &
    if grep -E '^[[:space:]]*pdns_(wifi|mobile)=' "$MODDIR/config/governor.conf" 2>/dev/null | sed 's/.*=//' | tr -d ' \r' | grep -qv '^stock$' \
       && [ -f "$MODDIR/runtime/asb_private_dns.sh" ]; then
      ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_private_dns.sh" apply >/dev/null 2>&1 & ) &
      case "$_asb_rt" in auto|conservative|aggressive) : ;; *) _asb_rt=cc_only ;; esac
    fi
    { asb_nt_smart_win wifi cc || asb_nt_smart_win mobile cc; } && case "$_asb_rt" in auto|conservative|aggressive) : ;; *) _asb_rt=cc_only ;; esac
    [ -f /data/adb/asb/aa_wifi/on ] && case "$_asb_rt" in auto|conservative|aggressive) : ;; *) _asb_rt=cc_only ;; esac
    [ -f /data/adb/asb/pdns.watch ] && case "$_asb_rt" in auto|conservative|aggressive) : ;; *) _asb_rt=cc_only ;; esac
    grep -qE '^[[:space:]]*net_per_network=1' "$MODDIR/config/governor.conf" 2>/dev/null && case "$_asb_rt" in auto|conservative|aggressive) : ;; *) _asb_rt=cc_only ;; esac
    case "$_asb_rt" in
      auto|conservative|aggressive|cc_only)
        if [ -f "$MODDIR/runtime/asb_net_routes.sh" ] && command -v ip >/dev/null 2>&1; then
          if ! sh "$MODDIR/runtime/asb_net_routes.sh" alive >/dev/null 2>&1; then
            ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_routes.sh" watch >/dev/null 2>&1 & ) &
            asb_log "net routes: link watcher started (post-boot)"
          fi
        fi
        ;;
    esac
  fi

  # The active poor-Wi-Fi fallback is an explicit opt-in. Start/reconcile it only after
  # Android reports boot completion and normal network settling; it owns no preferred
  # radio mode, carrier setting or roaming threshold.
  if [ -f "$MODDIR/runtime/asb_wifi_fallback.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_fallback.sh" reconcile >/dev/null 2>&1
  fi
  # Refresh rate, in this order. The video watcher first: a reboot in the middle of a
  # video leaves its lowered peak in Settings, and its reconcile puts the recorded value
  # back. Only then the LTPO range half, which needs Settings (the early apply above runs
  # before boot_completed and skips it) and must not record a lowered peak as the user's.
  if [ -f "$MODDIR/runtime/asb_ltpo_video.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ltpo_video.sh" reconcile >/dev/null 2>&1
  fi
  if [ -r "$MODDIR/runtime/asb_ltpo_apply.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ltpo_apply.sh" apply >/dev/null 2>&1 || true
  fi
  # After a system update the two patched ROM files are made again from the new ones, for the
  # next boot. Last, so that nothing in this boot binds a copy the display has not started with.
  for _rs_s in asb_ltpo_apply.sh asb_mmfeed_apply.sh; do
    [ -r "$MODDIR/runtime/$_rs_s" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/$_rs_s" restage >/dev/null 2>&1
  done
  # HeyTap MCS package state persists in PackageManager; no ART job belongs to this tweak.
  asb_log "post_boot_tweaks: complete"
  asb_timeline_mark post_boot_tweaks_complete
) >/dev/null 2>&1 &

# Re-assert only explicit ColorOS interface/display overrides. Stock keys are skipped by
# the owner, so a normal boot neither captures nor rewrites unrelated user Settings.
if [ -f "$MODDIR/runtime/asb_display_ui_apply.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_display_ui_apply.sh" boot >/dev/null 2>&1 || true
  if grep -qE '^[[:space:]]*(ui_recents_memory|ui_recents_corner_radius|ui_smooth_corners|ui_nav_handle_autohide|feel_pointer_speed|feel_gesture_mistouch|feel_game_memc|feel_dc_dimming)=[[:space:]]*[^s[:space:]]' "$MODDIR/config/governor.conf" 2>/dev/null; then
    ( exec </dev/null >/dev/null 2>&1
      _du_i=0
      while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ] && [ "$_du_i" -lt 120 ]; do sleep 5; _du_i=$((_du_i + 1)); done
      sleep 90
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_display_ui_apply.sh" boot || true
    ) &
  fi
fi

if [ -f "$MODDIR/runtime/asb_haptics_apply.sh" ]; then
  _asb_hap_conf="$MODDIR/config/governor.conf"
  _asb_hap_run=0
  _asb_hap="$(grep -E '^[[:space:]]*haptic_strength=' "$_asb_hap_conf" 2>/dev/null \
              | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_asb_hap" in
    [0-9]|10|off|light|medium|strong) _asb_hap_run=1 ;;
  esac
  # Touch has its own level and its own right to be re-asserted. Checking only
  # haptic_strength meant a "master stock + touch 8" config never ran at boot, so the
  # one setting the user had actually changed was the one OOS was free to overwrite.
  _asb_hap_t="$(grep -E '^[[:space:]]*haptic_touch_strength=' "$_asb_hap_conf" 2>/dev/null \
                | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_asb_hap_t" in
    [0-9]|10) _asb_hap_run=1 ;;
  esac
  # So has each of the three kinds with a level of its own.
  grep -qE '^[[:space:]]*haptic_(ring|notif|alarm)_strength=[[:space:]]*([0-9]|10)[[:space:]]*$' "$_asb_hap_conf" 2>/dev/null && _asb_hap_run=1
  if [ "$_asb_hap_run" = "1" ]; then
    sh "$MODDIR/runtime/asb_haptics_apply.sh" >/dev/null 2>&1
    asb_log "haptics re-asserted (alerts=$_asb_hap touch=$_asb_hap_t)"
  fi
fi

# Keep the blur block in system.prop honest.
_asb_blur_want="$(grep -E '^[[:space:]]*disable_blur=' "$MODDIR/config/governor.conf" 2>/dev/null \
                  | head -1 | sed 's/.*=//' | tr -d ' \r')"
# Same three-value vocabulary the card writes and asb_blur_apply.sh reads.
# Getting this wrong is how bt_absvol_mode used to revert on every boot.
case "$_asb_blur_want" in
  1|on|true|off|light|partial) _asb_blur_want=1 ;;
  *)                           _asb_blur_want=0 ;;
esac
_asb_blur_have=0
grep -q '^persist\.sys\.sf\.disable_blurs=1' "$MODDIR/system.prop" 2>/dev/null && _asb_blur_have=1
if [ -f "$MODDIR/runtime/asb_blur_apply.sh" ]; then
  if [ "$_asb_blur_want" != "$_asb_blur_have" ]; then
    # Rebuild only the managed property payload.  The helper receives --boot so default
    # `disable_blur=0` cannot issue a late WindowManager display transaction on OOS/ColorOS.
    sh "$MODDIR/runtime/asb_blur_apply.sh" --boot >/dev/null 2>&1
    asb_log "disable_blur=$_asb_blur_want: system.prop block rebuilt; default display state untouched"
  elif [ "$_asb_blur_want" = "1" ]; then
    # Re-assert only the explicit opt-in direction.  Stock blur is owned by Android/OEM and
    # must not be rewritten at boot, because some vendor WindowManager stacks re-resolve user
    # display scale/density after a blur configuration transaction.
    _blur_now="$(settings get global disable_window_blurs 2>/dev/null)"
    case "$_blur_now" in ""|null) _blur_now=0 ;; esac
    if [ "$_blur_now" != "1" ]; then
      settings put global disable_window_blurs 1 >/dev/null 2>&1
      asb_log "blur: disable_window_blurs $_blur_now -> 1 (explicit opt-in)"
    fi
  fi
fi
(
  sleep 30
  _fg="$(getprop persist.sys.power.fuel.gauge 2>/dev/null)"
  [ "$_fg" != "0" ] && asb_persist_safe persist.sys.power.fuel.gauge 0
) >/dev/null 2>&1 &
# Reconcile and the watchdog now run on the governor's clock.
#
# Starting them here as well would mean two schedulers for the same job, and the resident shell
# loop is the more expensive of the two - it exists only to hold a sleep.
(
  # Count the 90 s from boot_completed: the governor itself starts only then (post_boot), so a
  # slow boot used to start this loop beside a governor that was about to come up.
  _rc_w=0
  while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_rc_w" -lt 600 ]; do
    sleep 5; _rc_w=$((_rc_w + 5))
  done
  sleep 90
  if ! pgrep -f '/bin/asb$' >/dev/null 2>&1 && [ "${ASB_STOCK_PROFILE:-0}" != "1" ]; then
    asb_log "governor not running after 90s - starting reconcile/watchdog loops as fallback"
    [ -r "$MODDIR/runtime/asb_reconcile.sh" ] && . "$MODDIR/runtime/asb_reconcile.sh"
  fi
) >/dev/null 2>&1 &
(
  sleep 60
  asb_load_profile
  if asb_feature_enabled KERNEL; then
    if [ -f "$MODDIR/runtime/asb_kernel_controls.sh" ]; then
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_sched_stats >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_mglru_min_ttl >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_timer_migration "" "$ASB_PROFILE" >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_sched_nr_migrate "" "$ASB_PROFILE" >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_hrtimer_migration "" "$ASB_PROFILE" >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_lpm_prediction "" "$ASB_PROFILE" >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_usb_autosuspend >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_bore >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_fair >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply io_scheduler >/dev/null 2>&1 || true
      [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_rt_boost "" "$ASB_PROFILE" >/dev/null 2>&1 || true
    fi
  fi
  if asb_feature_enabled CPU; then
    # L12: ASB_GOV_ENABLED is 1 only in the deferred-start subshell, so this shell re-applied
    # the balanced GPU cap (level 2) over the governor's Smart ceiling for a whole session.
    if ! asb_governor_running; then
      apply_walt_live
    fi
  fi
  asb_log "light reinforce 60s profile=$ASB_PROFILE"
  # If the user opted to manage OEM toggles, OxygenOS often re-enables RAM
  if [ -r "$MODDIR/config/governor.conf" ]; then
    _oem="$(grep -E '^[[:space:]]*UX_MANAGE_OEM_TOGGLES=' "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
    if [ "$_oem" = "1" ] || [ "$_oem" = "on" ]; then
      _rex="$(grep -E '^[[:space:]]*UX_RAM_EXPAND=' "$MODDIR/config/governor.conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
      case "$_rex" in ''|*[!0-9]*) _rex=0 ;; esac
      command -v asb_ram_expand_apply >/dev/null 2>&1 && asb_ram_expand_apply "$_rex"
    fi
  fi
  sleep 240
  asb_load_profile
  if asb_feature_enabled KERNEL; then
    if [ -f "$MODDIR/runtime/asb_kernel_controls.sh" ]; then
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_sched_stats >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_mglru_min_ttl >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_timer_migration "" "$ASB_PROFILE" >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_sched_nr_migrate "" "$ASB_PROFILE" >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_hrtimer_migration "" "$ASB_PROFILE" >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_lpm_prediction "" "$ASB_PROFILE" >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_usb_autosuspend >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_bore >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_fair >/dev/null 2>&1 || true
      sh "$MODDIR/runtime/asb_kernel_controls.sh" apply io_scheduler >/dev/null 2>&1 || true
      [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && sh "$MODDIR/runtime/asb_kernel_controls.sh" apply kernel_rt_boost "" "$ASB_PROFILE" >/dev/null 2>&1 || true
    fi
  fi
  asb_log "full reinforce 5m profile=$ASB_PROFILE"
  if ! asb_governor_running; then
    asb_feature_enabled CPU && apply_walt_live
    asb_feature_enabled CPU && apply_uclamp
    asb_feature_enabled CPU && apply_screen_aware_caps
    asb_feature_enabled CPU && apply_gpu_caps
  fi
  asb_feature_enabled VM && apply_vm
  asb_feature_enabled VM && apply_doze
) >/dev/null 2>&1 &
# Make the governor re-read the config once everything has settled.
#
# Boot order is: governor starts, then this script keeps editing governor.conf - device
# bounds, first-install neutralisation, per-model branches. The governor loads the file at
# startup and then only on command, so it spent the whole session running values that were
# replaced seconds after it read them. A OP13 diagnostic said so in plain text: "governor.conf
# was edited AFTER the governor started".
#
# One reload after the writes are done costs nothing and removes a whole class of "the
# setting is in the file and the governor is ignoring it".
(
  sleep 100
  if pgrep -f '/bin/asb$' >/dev/null 2>&1 && [ -x "$MODDIR/bin/asb" ]; then
    "$MODDIR/bin/asb" reload >/dev/null 2>&1 \
      && asb_log "governor reloaded after boot-time config writes"
  fi
) >/dev/null 2>&1 &


if [ -f /data/adb/asb/logkit/full_day_resume ] && [ -f "$MODDIR/runtime/asb_debug_support.sh" ]; then
  ASB_DEBUG_SUPPORT_MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_debug_support.sh" full-day-resume >/dev/null 2>&1
fi
asb_timeline_mark service_dispatched
# Mark the wait for boot_completed separately from our own work.
#
# The timeline now shows the module finishing at 15s and post_boot starting at 44s - a
# 29-second gap in which nothing of ours is marked. That gap is either Android booting
# at its own pace, or Android booting more slowly because of something we did, and the
# current marks cannot tell those apart. Recording when we START waiting, plus what the
# module is holding at that moment, makes the next capture decide it: if the gap stays
# the same with the CPU caps left at stock, the module is not the cause.
asb_timeline_mark boot_wait_begin
(
  _bw=0
  while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_bw" -lt 180 ]; do
    sleep 1; _bw=$((_bw + 1))
  done
  asb_timeline_mark boot_completed_seen
  # Some kernels expose asb_wakeup only late in boot. Reuse this existing one-shot waiter
  # to restore the saved Always/Screen-off lists after Android is up; no polling worker.
  if [ ! -f /dev/.asb/safe_mode ] && [ -f "$MODDIR/runtime/asb_wakeup_blocker.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakeup_blocker.sh" apply auto >/dev/null 2>&1 || true
  fi
  # Evolution Engine: one record soon after boot marks where this build generation's pairs
  # start, so pairs measured before anyone opens the WebUI are not lost to "unproven". Bounded
  # (at most 20 checks, 30 s apart, for the lab's first summary), then this waiter ends.
  # Evolution Executor: an A/A that was in progress before this boot goes on from its next
  # window; any other run is recorded as interrupted (its request lived on tmpfs and is gone).
  # Runs in Safe mode too: there it only records and removes, it never starts anything.
  _er=''
  if [ -f "$MODDIR/runtime/asb_evolution_exec.sh" ]; then
    _er="$(MODDIR="$MODDIR" ASB_EXEC_WAIT_S=0 sh "$MODDIR/runtime/asb_evolution_exec.sh" recover 2>/dev/null)"
  fi
  if [ ! -f /dev/.asb/safe_mode ] && [ -f "$MODDIR/runtime/asb_evolution.sh" ]; then
    _ew=0
    while [ ! -s /dev/.asb/smart_lab.txt ] && [ "$_ew" -lt 20 ]; do sleep 30; _ew=$((_ew + 1)); done
    # V66 test65: at boot_completed the lab, its bus probe or the governor are often not up yet,
    # and the A/A was dropped on every reboot. Asked again once they are, a minute apart; the
    # eleventh answer is final.
    _er_n=0
    while printf '%s\n' "$_er" | grep -qx 'reason=owner_not_ready'; do
      _er_n=$((_er_n + 1)); [ "$_er_n" -gt 1 ] && sleep 60
      _er="$(MODDIR="$MODDIR" ASB_EXEC_WAIT_S=0 sh "$MODDIR/runtime/asb_evolution_exec.sh" recover $([ "$_er_n" -ge 11 ] && echo final) 2>/dev/null)"
    done
    [ -s /dev/.asb/smart_lab.txt ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_evolution.sh" record >/dev/null 2>&1
    # D12: the autopilot's own accuracy check for a new generation (skipped without autopilot).
    # Bounded: while the lab's bus probe is still pending, at most 10 more tries a minute apart.
    _ea=0
    while [ -s /dev/.asb/smart_lab.txt ] && [ -f "$MODDIR/runtime/asb_evolution_exec.sh" ] && [ "$_ea" -lt 11 ]; do
      MODDIR="$MODDIR" ASB_EXEC_WAIT_S=0 sh "$MODDIR/runtime/asb_evolution_exec.sh" auto-aa 2>/dev/null | grep -q 'reason=capability_probe_pending' || break
      _ea=$((_ea + 1)); sleep 60
    done
  fi
) &
exit 0
