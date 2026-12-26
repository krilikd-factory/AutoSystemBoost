#!/system/bin/sh

# Settings wrapper: falls back to the content provider where the `settings` command
# cannot reach the service. On a OnePlus 15R every call returned "Failure calling
# service settings" while exiting 0, so writes looked successful and reads returned the
# error text as a value - this makes those calls work without changing any of them.
[ -f /data/adb/modules/AutoSystemBoost/runtime/asb_settings.sh ] && \
  . /data/adb/modules/AutoSystemBoost/runtime/asb_settings.sh

MODDIR=${0%/*}

# The installer leaves a second copy of this script in service.d, for a manager that never runs
# uninstall.sh itself. Where the manager did run it, that copy starts later in the same boot,
# while the waiters below still hold the restores: a full second pass would throw away the staged
# helpers, the queued commands and the ledgers. So every run leaves its boot id, and the copy
# only finishes what a reboot cut off, or removes itself when nothing is left.
_ASB_RUN=/data/adb/.asb_uninstall_boot
_rt_stage=/data/local/tmp/asb_uninstall_rt
_ASB_FWQ=/data/local/tmp/asb_uninstall_fw.sh
_ASB_RESUME=0
_asb_bid="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
case "$MODDIR" in
  */service.d)
    if [ -f "$_ASB_RUN" ]; then
      [ "$(cat "$_ASB_RUN" 2>/dev/null)" = "$_asb_bid" ] && exit 0
      if [ -d "$_rt_stage/runtime" ]; then
        _ASB_RESUME=1
        MODDIR="$_rt_stage"
      elif [ -s "$_ASB_FWQ" ]; then
        _ASB_RESUME=1
      elif [ ! -d /data/adb/asb ]; then
        rm -f "$_ASB_RUN" "$0" 2>/dev/null
        exit 0
      fi
    fi
    ;;
esac
printf '%s\n' "$_asb_bid" > "$_ASB_RUN" 2>/dev/null

if [ -f "$MODDIR/runtime/asb_kernel_controls.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_kernel_controls.sh" restore >/dev/null 2>&1 || true
fi
if [ -f "$MODDIR/runtime/asb_bt_codec.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_bt_codec.sh" stop >/dev/null 2>&1 || true
fi
if [ -f "$MODDIR/runtime/asb_wakeup_blocker.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakeup_blocker.sh" clear >/dev/null 2>&1 || true
fi
# Restores that need the Android framework (settings, pm, appops, cmd), kept in one list for
# both paths: run here on a live uninstall, or from the boot_completed waiter further down when
# the module manager runs this script in post-fs-data, where each of them would fail and its
# ledger would then go with /data/adb/asb.
_asb_fw_helpers() {
  # Plan stage 3: a battery saver ASB switched on, a screen size or text size ASB set, and the
  # private DNS mode ASB chose go back to what the phone had before.
  if [ -f "$MODDIR/runtime/asb_battery_saver.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_battery_saver.sh" leave >/dev/null 2>&1 || true
  fi
  if [ -f "$MODDIR/runtime/asb_ui_scale.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ui_scale.sh" stock >/dev/null 2>&1 || true
  fi
  if [ -f "$MODDIR/runtime/asb_private_dns.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_private_dns.sh" stock >/dev/null 2>&1 || true
  fi
  # Plan stage 5: own Settings tweaks, a charging pause or quiet charge current, Extra dim,
  # Live Wi-Fi power save and apps put to sleep from their card go back to what they were.
  if [ -f "$MODDIR/runtime/asb_own_tweaks.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_own_tweaks.sh" restore >/dev/null 2>&1 || true
  fi
  if [ -f "$MODDIR/runtime/asb_charge_extra.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_charge_extra.sh" restore >/dev/null 2>&1 || true
  fi
  if [ -f "$MODDIR/runtime/asb_display_ui_apply.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_display_ui_apply.sh" dim-release >/dev/null 2>&1 || true
  fi
  if [ -f "$MODDIR/runtime/asb_wifi_ps.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_ps.sh" restore >/dev/null 2>&1 || true
  fi
  if [ -f "$MODDIR/runtime/asb_app_card.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_app_card.sh" undo-all >/dev/null 2>&1 || true
  fi
  # fix276: restore the explicit per-app WAKE_LOCK list, including the original uid override.
  # Never blanket-allow: the ledger carries the exact package and uid modes from before ASB.
  if [ -f "$MODDIR/runtime/asb_vendor_cap.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_vendor_cap.sh" restore >/dev/null 2>&1
  fi
  if [ -f "$MODDIR/runtime/asb_zygisk_guard.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_guard.sh" restore-all >/dev/null 2>&1
  fi
  if [ -f "$MODDIR/runtime/asb_zygisk_aot.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_aot.sh" restore-all >/dev/null 2>&1
  fi
  if [ -f "$MODDIR/runtime/asb_lsposed_lite.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lsposed_lite.sh" restore-all >/dev/null 2>&1
  fi
  # Smart V8 stage 4: every grant of the authority desk back first (it undoes its own background
  # restrictions through asb_smart7.sh, which still has its journal here).
  if [ -f "$MODDIR/runtime/asb_smart_authority.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_smart_authority.sh" restore-all >/dev/null 2>&1
  fi
  if [ -f "$MODDIR/runtime/asb_smart7.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_smart7.sh" restore-all >/dev/null 2>&1
  fi
  if { [ -f /data/adb/asb/notif_fix ] || [ -f /data/adb/asb/notif_push_fix ]; } && [ -f "$MODDIR/runtime/asb_notif_fix.sh" ]; then
    MODDIR="$MODDIR" ASB_NF_UNINSTALL=1 sh "$MODDIR/runtime/asb_notif_fix.sh" restore-all >/dev/null 2>&1
  fi
  if { [ -s /data/adb/asb/keystore_fix/apps ] || [ -s /data/adb/asb/keystore_fix/trial ]; } && [ -f "$MODDIR/runtime/asb_keystore_fix.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_keystore_fix.sh" restore-all >/dev/null 2>&1
  fi
  if [ -s /data/adb/asb/touch_rate.save ] && [ -f "$MODDIR/runtime/asb_touch_rate.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_touch_rate.sh" restore >/dev/null 2>&1
  fi
  if [ -s /data/adb/asb/calls_2g.save ] && [ -f "$MODDIR/runtime/asb_calls_2g.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_calls_2g.sh" restore >/dev/null 2>&1
  fi
  if [ -d /data/adb/asb/aa_wifi ] && [ -f "$MODDIR/runtime/asb_aa_wifi.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_aa_wifi.sh" uninstall >/dev/null 2>&1
  fi
  return 0
}

# A queue cut off by a reboot is kept: the ledgers behind its lines are already gone. Newer than
# the manager's remove flag means it belongs to this very removal, not to an earlier install.
if [ "$_ASB_RESUME" != "1" ] && ! { [ -f "$MODDIR/remove" ] && [ "$_ASB_FWQ" -nt "$MODDIR/remove" ]; }; then
  rm -f "$_ASB_FWQ" 2>/dev/null
fi
_ASB_FW_LIVE=0
[ "$_ASB_RESUME" != "1" ] && [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && _ASB_FW_LIVE=1
_fw() {
  if [ "$_ASB_FW_LIVE" = "1" ]; then
    "$@"
    return
  fi
  _fw_line=""
  for _fw_arg in "$@"; do
    _fw_line="$_fw_line '$(printf '%s' "$_fw_arg" | sed "s/'/'\\\\''/g")'"
  done
  printf '%s >/dev/null 2>&1\n' "$_fw_line" >> "$_ASB_FWQ" 2>/dev/null
  return 0
}

_BL=/data/adb/asb/baseline.txt
_BL_TMP=/data/adb/.asb_uninstall_baseline
_CC_FORCED=0
[ -f /data/adb/asb/wifi_cc_forced ] && _CC_FORCED=1

if [ -f "$_BL" ]; then
  if [ -f "$MODDIR/runtime/asb_private_dns.sh" ]; then
    # Private DNS is given back by its own helper, which knows the user's latest choice; the row
    # here is the first one ASB ever saw and would be replayed over it.
    grep -v '^settings|global|private_dns_' "$_BL" > "$_BL_TMP" 2>/dev/null
  else
    cp -f "$_BL" "$_BL_TMP" 2>/dev/null
  fi
  while IFS='|' read -r _type _a1 _a2 _a3; do
    [ "$_type" = "prop" ] || continue
    if [ -z "$_a2" ]; then
      resetprop -p --delete "$_a1" >/dev/null 2>&1 || resetprop --delete "$_a1" >/dev/null 2>&1 || true
    else
      setprop "$_a1" "$_a2" 2>/dev/null || resetprop "$_a1" "$_a2" >/dev/null 2>&1 || true
    fi
  done < "$_BL"
fi

if [ -f "$_BL_TMP" ] || [ "$_CC_FORCED" = "1" ]; then
  (
    _t=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$_t" -lt 240 ]; do
      sleep 5
      _t=$((_t + 5))
    done
    sleep 5
    if [ -f "$_BL_TMP" ]; then
      while IFS='|' read -r _type _a1 _a2 _a3; do
        case "$_type" in
          settings)
            if [ -z "$_a3" ]; then
              settings delete "$_a1" "$_a2" >/dev/null 2>&1 || true
            else
              settings put "$_a1" "$_a2" "$_a3" >/dev/null 2>&1 || true
            fi
            ;;
          pm)
            [ "$_a2" = "enabled" ] && pm enable --user 0 "$_a1" >/dev/null 2>&1 || true
            ;;
        esac
      done < "$_BL_TMP"
      rm -f "$_BL_TMP" 2>/dev/null
    fi
    if [ "$_CC_FORCED" = "1" ]; then
      cmd -w wifi force-country-code disabled >/dev/null 2>&1 || true
    fi
    if command -v cmd >/dev/null 2>&1; then
      for _dc_pair in \
        "gms|AdvertisingId__enable_ad_id_reconciliation" \
        "gms|AdsIdentity__enable_status_service" \
        "gms|AdsIdentity__enable_mendel_property_update" \
        "measurement|measurement.service.disable" \
        "measurement|measurement.collection.enabled"; do
        cmd device_config delete "${_dc_pair%%\|*}" "${_dc_pair#*\|}" >/dev/null 2>&1 || true
      done
    fi
  ) &
fi

_cam_orig="$MODDIR/config/camera_orig.conf"
if [ -f "$_cam_orig" ]; then
  while IFS= read -r _line; do
    case "$_line" in "#"*|"") continue ;; esac
    _prop="${_line%%=*}"
    _val="${_line#*=}"
    if [ -n "$_prop" ]; then
      resetprop "$_prop" "$_val" >/dev/null 2>&1 || true
    fi
  done < "$_cam_orig"
fi

for _stale_prop in \
    persist.sys.oplus.athena.reclaim_enable \
    persist.sys.oplus.athena.force_kill \
    persist.sys.oplus.athena.limit_count \
    persist.sys.oplus.deepthinker.reclaim_hint \
    ro.audio.audiozoom \
    persist.bluetooth.spatial_audio_support; do
  resetprop --delete "$_stale_prop" >/dev/null 2>&1 || true
done

rm -rf /dev/.asb 2>/dev/null
rm -rf /dev/.asb_profile_state 2>/dev/null

# Some root managers / mount helpers leave a per-module work artifact next to the module dir
# (e.g.
for _mroot in /data/adb/modules /data/adb/modules_update \
              /data/adb/ksu/modules /data/adb/ksu/modules_update \
              /data/adb/ap/modules /data/adb/ap/modules_update; do
  rm -f  "$_mroot/.AutoSystemBoost-files" 2>/dev/null
  rm -rf "$_mroot/AutoSystemBoost/CLEAR" 2>/dev/null
done
# the snapshot of WebUI settings is intentionally kept across a plain reinstall,
# but on a real uninstall it should go too (it lives under /data/adb/asb which is
# removed below, so this is just belt-and-braces if that dir moved).
rm -f /data/adb/asb/governor.conf.snapshot 2>/dev/null

# Return a night charge limit before its ownership ledger disappears. This restores only
# a node that still contains the exact value written by ASB; an external change is left alone.
if [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_night_charge.sh ]; then
  MODDIR=/data/adb/modules/AutoSystemBoost \
    sh /data/adb/modules/AutoSystemBoost/runtime/asb_night_charge.sh restore >/dev/null 2>&1 || true
fi

# Stop our own daemons FIRST.
#
# Uninstall removed every file and restored every setting, and then left the governor and the
# DSP attach daemon running - they were started at boot from directories this script is
# deleting, and a running process outlives the unlink of its binary.
for _p in asb_dsp_attach asb_governor; do
  pkill -f "$_p" >/dev/null 2>&1 || true
done
# The governor's own binary is plain "asb"; match the full path so this cannot hit an
# unrelated process that merely has those three letters in its command line.
pkill -f '/data/adb/modules/AutoSystemBoost/bin/asb' >/dev/null 2>&1 || true
pkill -f '/data/adb/asb/asb_dsp_attach' >/dev/null 2>&1 || true
rm -rf /dev/.asb /dev/.asb_profile_state 2>/dev/null
# Doze back to Android's own timings before the module goes.
# Put Athena's component back if we were the ones who disabled it.
if [ -f /data/adb/asb/athena_prev ]; then
  _fw pm enable com.oplus.athena/com.oplus.athena.client.AthenaService >/dev/null 2>&1 || true
  rm -f /data/adb/asb/athena_prev 2>/dev/null
fi

# Only while the key still holds what ASB wrote, and back to what was there before ASB
# (issue #29); constants another tool or the user set stay. An install from before those
# records deletes only one of the Doze levels' own values.
_dz_q='c="$(settings get global device_idle_constants 2>/dev/null)"; [ "$c" = "$1" ] || exit 0; if [ "$2" = 1 ] && [ -n "$3" ]; then settings put global device_idle_constants "$3"; else settings delete global device_idle_constants; fi'
if [ -s /data/adb/asb/doze_constants_asb ]; then
  _fw sh -c "$_dz_q" asb_doze "$(head -n 1 /data/adb/asb/doze_constants_asb)" \
    "$(sed -n 's/^had=//p' /data/adb/asb/doze_constants_orig 2>/dev/null | head -n 1)" \
    "$(sed -n 's/^value=//p' /data/adb/asb/doze_constants_orig 2>/dev/null | head -n 1)" >/dev/null 2>&1 || true
elif [ -f "$MODDIR/runtime/asb_doze_apply.sh" ]; then
  sed -n 's/^_DZ_[A-Z]*="\(inactive_to=.*\)"$/\1/p' "$MODDIR/runtime/asb_doze_apply.sh" 2>/dev/null \
    | while IFS= read -r _dz_own; do
        _fw sh -c "$_dz_q" asb_doze "$_dz_own" 0 "" >/dev/null 2>&1 || true
      done
fi

# Hand back location to every app the GNSS tweak restricted.
#
# asb_gnss_trim.sh records each package it touched and knows how to release them, but
# nothing called it on removal - so uninstalling the module would have left those apps
# without coarse location permanently, with no trace of who took it away. Read the record
# directly rather than running the script: by this point the module tree may already be
# gone, and the file lives outside it.
# Re-enable data-path wakeups the night mode had gated.
#
# The night LPM mode writes "disabled" to /sys/class/net/rmnet*/device/power/wakeup so the
# packet accelerator stops resuming the SoC overnight, and records the previous value. If
# the module is removed while that gate is on, the setting survives - and a phone whose
# data path cannot wake it silently stops delivering notifications, with nothing left on
# disk to explain why. That is the worst failure this file could leave behind, so it is
# restored before anything else.
if [ -f /data/adb/asb/lpm_wakeup_prev ]; then
  while IFS='=' read -r _wn _wv; do
    case "$_wv" in enabled|disabled) ;; *) continue ;; esac
    # Absolute paths are IPA device records; bare names are network interfaces.
    #
    # The pattern below rejects anything containing a slash, so an IPA entry would have
    # been skipped and the accelerator left gated after the module was removed - a phone
    # that stops waking for mobile data, with the module gone and nothing to point at.
    case "$_wn" in
      /*) [ -e "$_wn" ] && echo "$_wv" > "$_wn" 2>/dev/null || true
          continue ;;
      ''|*[!A-Za-z0-9_]*) continue ;;
    esac
    [ -e "/sys/class/net/$_wn/device/power/wakeup" ] && \
      echo "$_wv" > "/sys/class/net/$_wn/device/power/wakeup" 2>/dev/null || true
  done < /data/adb/asb/lpm_wakeup_prev
  rm -f /data/adb/asb/lpm_wakeup_prev 2>/dev/null
fi

if [ -f /data/adb/asb/gnss_restricted ] && command -v appops >/dev/null 2>&1; then
  while IFS= read -r _gp; do
    case "$_gp" in ''|*[!A-Za-z0-9_.|]*) continue ;; esac
    # Restore the recorded mode, not a blanket allow: the record now carries what the

    # app had before ASB touched it, and handing back "allow" to an app the user had

    # denied is not an undo.
    #
    # Records are pkg|op|mode since the trim covers FINE_LOCATION as well as COARSE;
    # a legacy pkg|mode line names COARSE_LOCATION.

    _rp="${_gp%%\|*}"; _rest="${_gp#*\|}"
    case "$_rest" in
      *"|"*) _rop="${_rest%%\|*}"; _rm="${_rest#*\|}" ;;
      *)     _rop="COARSE_LOCATION"; _rm="$_rest" ;;
    esac
    case "$_rop" in COARSE_LOCATION|FINE_LOCATION) : ;; *) _rop="COARSE_LOCATION" ;; esac

    case "$_rm" in allow|ignore|deny|default|foreground) : ;; *) _rm="allow" ;; esac

    [ -n "$_rp" ] && _fw appops set "$_rp" "$_rop" "$_rm" >/dev/null 2>&1
  done < /data/adb/asb/gnss_restricted
  rm -f /data/adb/asb/gnss_restricted 2>/dev/null
fi

rm -f /data/adb/asb/auto_battery_origin /data/adb/asb/lockscreen_prev /data/adb/asb/lockscreen_result 2>/dev/null
# Camera tuning baselines.
#
# These outlived the module, and that is what made the compounding bug unrecoverable without
# hand-editing: remove ASB, reinstall it, and the "pristine stock" it copied from was the
# previous install's graded output, still sitting in tweak_base.
# Clearing them on uninstall means the live partition is genuinely stock by the time anything
# reads it, so remove-then-install repairs a device instead of preserving the damage.
rm -rf /data/adb/asb/tweak_base 2>/dev/null
# AOD is borrowed for the night window, not turned off - restore it before the baseline
# that records it disappears with the rest of the module state.
if [ -f /data/adb/asb/aod_baseline ]; then
  _fw settings put secure doze_always_on "$(cat /data/adb/asb/aod_baseline 2>/dev/null || echo 1)" 2>/dev/null
  rm -f /data/adb/asb/aod_baseline 2>/dev/null
fi

# Restore any runtime tracking settings we changed (settings DB), then remove the data dir.
# Both files use the same key|value format: tracking_restore.log for the analytics settings,
# oem_restore.log for OEM-owned toggles (RAM expansion and friends).
for _rf in /data/adb/asb/tracking_restore.log /data/adb/asb/oem_restore.log \
           /data/adb/asb/haptics_baseline.conf; do
  [ -f "$_rf" ] || continue
  # tracking_restore.log and oem_restore.log are legacy global-key ledgers. Haptics has always
  # stored system-namespace keys in the same two-column shape; restoring those as global made a
  # remove/reinstall leave the physical feedback state behind. Keep both legacy formats explicit.
  case "$_rf" in */haptics_baseline.conf) _restore_ns=system ;; *) _restore_ns=global ;; esac
  while IFS='|' read -r _k _v; do
    [ -n "$_k" ] || continue
    if [ -z "$_v" ] || [ "$_v" = "null" ]; then
      _fw settings delete "$_restore_ns" "$_k" >/dev/null 2>&1 || true
    else
      _fw settings put "$_restore_ns" "$_k" "$_v" >/dev/null 2>&1 || true
    fi
  done < "$_rf"
done

# Put the route windows back before the state directory goes, and stop the link watcher.
# The originals were recorded the first time they were touched; without this the tuned
# initcwnd/initrwnd would survive the module that set them.
pkill -f "asb_net_routes.sh watch" >/dev/null 2>&1 || true
[ -f /data/adb/modules/AutoSystemBoost/runtime/asb_net_routes.sh ] && \
  sh /data/adb/modules/AutoSystemBoost/runtime/asb_net_routes.sh restore >/dev/null 2>&1 || true

# Give multicast back to apps ASB limited.
#
# Same shape as the location restore below: recorded per package, so an app the user
# restricted themselves stays restricted.
if [ -f /data/adb/asb/multicast_restricted ] && command -v appops >/dev/null 2>&1; then
  while IFS='|' read -r _mp _mf _ml _mo; do
    case "$_mp" in ''|*[!A-Za-z0-9_.]*) continue ;; esac
    case "$_mo" in allow|default) : ;; *) _mo=default ;; esac
    # Restore only ASB's still-active package ignore. A mode changed by the user or
    # another tool after our write is not ours to overwrite, including in the deferred
    # boot-time queue. Read-back runs when the queued command actually executes.
    _fw sh -c '
      _m="$(appops get "$1" WIFI_MULTICAST 2>/dev/null | grep -v "Uid mode" \
        | sed -n "s/.*WIFI_MULTICAST: \([a-z_]*\).*/\1/p" | head -1)"
      [ "$_m" = ignore ] && appops set "$1" WIFI_MULTICAST "$2" >/dev/null 2>&1 || true
    ' _ "$_mp" "$_mo" >/dev/null 2>&1
  done < /data/adb/asb/multicast_restricted
  rm -f /data/adb/asb/multicast_restricted 2>/dev/null
fi

# Give wakelocks back to fitness apps limited by wakelock_fitness=limit, each to the
# app-op mode it had before (recorded as pkg|mode).
if [ -f /data/adb/asb/wakelock_fitness_limited ] && command -v appops >/dev/null 2>&1; then
  while IFS='|' read -r _fp _fo; do
    [ -n "$_fp" ] && _fw appops set "$_fp" WAKE_LOCK "${_fo:-default}" >/dev/null 2>&1
  done < /data/adb/asb/wakelock_fitness_limited
  rm -f /data/adb/asb/wakelock_fitness_limited /data/adb/asb/wakelock_fitness_ignored /data/adb/asb/wakelock_fitness_refused /data/adb/asb/wakelock_fitness_reapply /data/adb/asb/dsp_effects_blocked /data/adb/asb/dac_mixer_blocked /data/adb/asb/dsp_guard_evidence.txt 2>/dev/null
fi
if [ -f /data/adb/asb/wakelock_fitness_bg ] && command -v appops >/dev/null 2>&1; then
  while IFS='|' read -r _fp _fo _ft; do
    [ -n "$_fp" ] && _fw appops set "$_fp" RUN_ANY_IN_BACKGROUND "${_fo:-default}" >/dev/null 2>&1
  done < /data/adb/asb/wakelock_fitness_bg
  rm -f /data/adb/asb/wakelock_fitness_bg /data/adb/asb/wakelock_fitness_bg.ign 2>/dev/null
fi
# A per-uid mode set beside the package limit (fix177), handed back the same way.
if [ -f /data/adb/asb/wakelock_fitness_uidmode ] && command -v appops >/dev/null 2>&1; then
  while IFS='|' read -r _fp _fo; do
    [ -n "$_fp" ] && _fw appops set --uid "$_fp" WAKE_LOCK "${_fo:-default}" >/dev/null 2>&1
  done < /data/adb/asb/wakelock_fitness_uidmode
  rm -f /data/adb/asb/wakelock_fitness_uidmode 2>/dev/null
fi

_ASB_DEFER=0
if [ "$_ASB_FW_LIVE" = "1" ]; then
  _asb_fw_helpers
else
  # post-fs-data: stage the helpers outside the module tree (the manager deletes it right after
  # this script) and run them once the framework is up, reading their ledgers from /data/adb/asb.
  # A resumed run already stands on that stage.
  [ "$MODDIR" = "$_rt_stage" ] || rm -rf "$_rt_stage" 2>/dev/null
  # bin/ (LSPosed DB editor, the 2G and touch-rate dex), config/ and current_profile are read
  # by the helpers too; without them their restores fail and the ledgers go with /data/adb/asb.
  if [ "$MODDIR" = "$_rt_stage" ] \
    || { mkdir -p "$_rt_stage" 2>/dev/null && cp -a "$MODDIR/runtime" "$_rt_stage/runtime" 2>/dev/null \
    && { [ ! -d "$MODDIR/bin" ] || cp -a "$MODDIR/bin" "$_rt_stage/bin" 2>/dev/null; } \
    && { [ ! -d "$MODDIR/config" ] || cp -a "$MODDIR/config" "$_rt_stage/config" 2>/dev/null; } \
    && { [ ! -f "$MODDIR/current_profile" ] || cp -a "$MODDIR/current_profile" "$_rt_stage/current_profile" 2>/dev/null; }; }; then
    _ASB_DEFER=1
    (
      exec </dev/null >/dev/null 2>&1
      _w=0
      until [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] || [ "$_w" -ge 600 ]; do
        sleep 5; _w=$((_w + 5))
      done
      sleep 20
      MODDIR="$_rt_stage"
      _asb_fw_helpers
      # A reinstall queued meanwhile keeps the state directory, as a live uninstall would.
      [ -d /data/adb/modules/AutoSystemBoost ] || [ -d /data/adb/modules_update/AutoSystemBoost ] || rm -rf /data/adb/asb
      rm -rf "$_rt_stage"
    ) &
  else
    rm -rf "$_rt_stage" 2>/dev/null
    _asb_fw_helpers
  fi
fi
if [ -f "$MODDIR/runtime/asb_zygisk_link.sh" ]; then
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_zygisk_link.sh" restore-all >/dev/null 2>&1
fi
if [ "$_ASB_DEFER" != "1" ]; then
  rm -f /data/adb/asb/vendor_cap /data/adb/asb/vendor_cap.tmp /data/adb/asb/vendor_cap.log /data/adb/asb/vendor_cap.log.tmp 2>/dev/null
  rm -f /data/adb/asb/zygisk_guard /data/adb/asb/zygisk_guard_active /data/adb/asb/zygisk_guard_log /data/adb/asb/zygisk_guard_night /data/adb/asb/zygisk_guard_hist /data/adb/asb/zygisk_guard_ghost /data/adb/asb/zygisk_guard_ghost_cand 2>/dev/null
  rm -rf /data/adb/asb/lsp_lite 2>/dev/null
  rm -rf /data/adb/asb/smart_auth /data/adb/asb/smart_authority.bin 2>/dev/null
  rm -rf /data/adb/asb/smart7 2>/dev/null
  rm -rf /data/adb/asb/evolution 2>/dev/null
  # Plan N7: the best-chain search state (the settings it kept go with the module config).
  rm -rf /data/adb/asb/net_tune 2>/dev/null
  rm -rf /data/adb/asb/zygisk_aot /data/adb/asb/zygisk_aot_apps /data/adb/asb/zygisk_aot_count /data/adb/asb/zygisk_aot_launch /data/adb/asb/zygisk_aot_scan /data/adb/asb/zygisk_aot_log /data/adb/asb/zygisk_aot_exclude /data/adb/asb/zygisk_aot.lock 2>/dev/null
  rm -f /data/adb/asb/zygisk_lsposed_modules /data/adb/asb/zygisk_lsposed_modules.tmp /data/adb/asb/zygisk_link.ev /data/adb/asb/zygisk_link.hooks /data/adb/asb/zygisk_provider_seen 2>/dev/null
  rm -f /data/adb/asb/zygisk_observer/auto /data/adb/asb/zygisk_observer/auto.tmp /data/adb/asb/zygisk_observer/auto.before /data/adb/asb/zygisk_observer/auto.before.tmp /data/adb/asb/zygisk_observer/packages.before_auto /data/adb/asb/zygisk_observer/packages.auto.tmp /data/adb/asb/zygisk_observer/auto-usage.tmp 2>/dev/null
  rm -f /data/adb/asb/notif_fix /data/adb/asb/notif_fix.tmp 2>/dev/null
  rm -rf /data/adb/asb/gnss_xtra /data/adb/asb/cn_gms 2>/dev/null
  rm -rf /data/adb/asb/aa_wifi 2>/dev/null
  rm -f /data/adb/asb/calls_2g.save /data/adb/asb/calls_2g.log /data/adb/asb/calls_2g.log.t 2>/dev/null
fi
# Evolution Executor: a request and the owner's account on tmpfs (normally gone after a reboot).
rm -f /dev/.asb/evo_pin /dev/.asb/evo_pin.t /dev/.asb/evo_lab.txt 2>/dev/null
if [ -f /data/adb/asb/wakelock_manual ] && command -v appops >/dev/null 2>&1; then
  while IFS='|' read -r _mp _mo _mu; do
    case "$_mp" in ''|*[!A-Za-z0-9_.]*) continue ;; esac
    _fw appops set "$_mp" WAKE_LOCK "${_mo:-default}" >/dev/null 2>&1
    [ "${_mu:-default}" = default ] || _fw appops set --uid "$_mp" WAKE_LOCK "$_mu" >/dev/null 2>&1
  done < /data/adb/asb/wakelock_manual
  rm -f /data/adb/asb/wakelock_manual /data/adb/asb/wakelock_manual.tmp 2>/dev/null
fi
# Individual services disabled by the explicit wakelock/component manager. Restore only
# ledger-owned entries and only their recorded state: default-state is not interchangeable
# with enable, and a component disabled elsewhere was never admitted to this ledger.
if [ -f /data/adb/asb/wakelock_services ] && command -v pm >/dev/null 2>&1; then
  while IFS='|' read -r _sp _sc _so; do
    case "$_sp" in ''|*[!A-Za-z0-9_.]*) continue ;; esac
    case "$_sc" in "$_sp"/[A-Za-z0-9_.\$]*) ;; *) continue ;; esac
    case "$_so" in
      enabled) _fw pm enable --user 0 "$_sc" >/dev/null 2>&1 ;;
      default) _fw pm default-state --user 0 "$_sc" >/dev/null 2>&1 ;;
    esac
  done < /data/adb/asb/wakelock_services
  rm -f /data/adb/asb/wakelock_services /data/adb/asb/wakelock_services.tmp 2>/dev/null
fi

# Give location back to apps ASB limited.
#
# Recorded per package: an app the user restricted themselves in Android settings stays
# restricted, because undoing their choice would be the same overreach in reverse.
if [ -f /data/adb/asb/gnss_restricted ] && command -v appops >/dev/null 2>&1; then
  while IFS= read -r _gp; do
    case "$_gp" in ''|*[!A-Za-z0-9_.|]*) continue ;; esac
    # Restore the recorded mode, not a blanket allow: the record now carries what the

    # app had before ASB touched it, and handing back "allow" to an app the user had

    # denied is not an undo.
    #
    # Records are pkg|op|mode since the trim covers FINE_LOCATION as well as COARSE;
    # a legacy pkg|mode line names COARSE_LOCATION.

    _rp="${_gp%%\|*}"; _rest="${_gp#*\|}"
    case "$_rest" in
      *"|"*) _rop="${_rest%%\|*}"; _rm="${_rest#*\|}" ;;
      *)     _rop="COARSE_LOCATION"; _rm="$_rest" ;;
    esac
    case "$_rop" in COARSE_LOCATION|FINE_LOCATION) : ;; *) _rop="COARSE_LOCATION" ;; esac

    case "$_rm" in allow|ignore|deny|default|foreground) : ;; *) _rm="allow" ;; esac

    [ -n "$_rp" ] && _fw appops set "$_rp" "$_rop" "$_rm" >/dev/null 2>&1
  done < /data/adb/asb/gnss_restricted
  rm -f /data/adb/asb/gnss_restricted 2>/dev/null
fi

# Let restricted apps out of the bucket we put them in.
#
# Only ones ASB moved, recorded as it went: a package the user restricted themselves stays
# restricted, because undoing their choice would be the same overreach in reverse.
if [ -f /data/adb/asb/wakelock_restricted ] && command -v am >/dev/null 2>&1; then
  while IFS= read -r _wp; do
    [ -n "$_wp" ] && _fw am set-standby-bucket "$_wp" active >/dev/null 2>&1
  done < /data/adb/asb/wakelock_restricted
  rm -f /data/adb/asb/wakelock_restricted 2>/dev/null
fi

# Hand back the standby buckets background trimming forced.
#
# Recorded per package with the bucket it had before ASB first moved it. Without this the
# heavy list (Instagram, Facebook, TikTok...) stayed "rare" after removal - Android keeps a
# shell-forced bucket until something forces it again. Installs from before the record
# existed get the heavy list released from rare only, which is the one setting that hurts.
if command -v am >/dev/null 2>&1; then
  if [ -f /data/adb/asb/bg_buckets_orig ]; then
    while IFS='|' read -r _bp _bb; do
      [ -n "$_bp" ] || continue
      case "$_bb" in 10|20|30|40|45) _fw am set-standby-bucket "$_bp" "$_bb" >/dev/null 2>&1 ;; esac
    done < /data/adb/asb/bg_buckets_orig
    rm -f /data/adb/asb/bg_buckets_orig 2>/dev/null
  else
    for _bp in com.facebook.katana com.instagram.android com.snapchat.android \
               com.zhiliaoapp.musically com.ss.android.ugc.trill com.netflix.mediaclient \
               com.amazon.mShop.android.shopping com.aliexpress.buyer com.heytap.htms \
               com.heytap.pictorial com.heytap.market; do
      [ "$(am get-standby-bucket "$_bp" 2>/dev/null | tr -dc '0-9')" = 40 ] \
        && am set-standby-bucket "$_bp" active >/dev/null 2>&1
    done
  fi
fi

# Un-freeze GMS components.
#
# Recorded per component with the state it was found in: something the user had already
# disabled stays disabled, because re-enabling it would be inventing a state that never
# existed on this phone.
if [ -f /data/adb/asb/gms_components_frozen ] && command -v pm >/dev/null 2>&1; then
  while IFS='|' read -r _c _was; do
    [ -n "$_c" ] || continue
    case "$_was" in
      disabled|pkg-disabled) continue ;;
      default) _fw pm default-state --user 0 "$_c" >/dev/null 2>&1 \
                 || _fw pm enable --user 0 "$_c" >/dev/null 2>&1 ;;
      *) _fw pm enable --user 0 "$_c" >/dev/null 2>&1 ;;
    esac
  done < /data/adb/asb/gms_components_frozen
  rm -f /data/adb/asb/gms_components_frozen 2>/dev/null
fi

# Undo the network offload changes.
#
# asb_net_offload.sh already has a _restore that replays net_offload_prev, and it runs when
# the tweak is set back to stock - but nothing called it on uninstall, so RPS masks and
# queue lengths kept ASB's values until the next reboot. Invoking the script's own restore
# is better than reimplementing it here: one copy of the logic, and it already knows the
# file format.
if [ -x "$MODDIR/runtime/asb_net_offload.sh" ] || [ -f "$MODDIR/runtime/asb_net_offload.sh" ]; then
  ASB_FORCE_RESTORE=1 sh "$MODDIR/runtime/asb_net_offload.sh" restore >/dev/null 2>&1
fi
rm -f /data/adb/asb/net_offload_prev 2>/dev/null

# Put the modem low-power settings back.
#
# asb_lpm.sh changes mobile_data_always_on and tcp_keepalive_time to let the modem idle
# between packets, and records what they were in lpm_baseline.conf - but nothing read that
# file back on removal. Both survive an uninstall: keepalive is a kernel sysctl that
# persists until reboot, and mobile_data_always_on is a settings row that persists
# indefinitely. So a user who removed ASB kept its network behaviour, which is the exact
# thing an uninstall is supposed to undo.
#
# Values come from the file, not from a guess: mobile_data_always_on differs between
# carriers and ROMs, and writing a fixed default would be inventing a state.
if [ -f /data/adb/asb/lpm_baseline.conf ]; then
  # Only KEY=value lines, and only the two keys we know - the file is ours, but sourcing
  # it blindly would run whatever ended up in there.
  _lpm_mdao="$(grep -E '^BASE_MDAO=' /data/adb/asb/lpm_baseline.conf 2>/dev/null | head -1 | sed 's/.*=//')"
  _lpm_ka="$(grep -E '^BASE_KEEPIDLE=' /data/adb/asb/lpm_baseline.conf 2>/dev/null | head -1 | sed 's/.*=//')"
  case "$_lpm_mdao" in
    ''|null|*[!0-9]*) : ;;
    *) command -v settings >/dev/null 2>&1 \
         && _fw settings put global mobile_data_always_on "$_lpm_mdao" >/dev/null 2>&1 ;;
  esac
  case "$_lpm_ka" in
    ''|*[!0-9]*) : ;;
    *) [ -w /proc/sys/net/ipv4/tcp_keepalive_time ] \
         && echo "$_lpm_ka" > /proc/sys/net/ipv4/tcp_keepalive_time 2>/dev/null ;;
  esac
fi

# Restore the headphone volume limiter.
#
# ASB only ever removes this when explicitly asked, but "explicitly asked" does not survive
# uninstalling the module - leaving a hearing-safety cap off after the software that
# removed it is gone is not a state anyone chose. Every other setting here is restored;
# this one was missed, and it is the one with a consequence that is not about battery.
#
# 3 is Android's default (SAFE_MEDIA_VOLUME_ENABLED). Written unconditionally: the value
# is the same on every device, so there is no baseline to consult.
if command -v settings >/dev/null 2>&1; then
  _fw settings put global audio_safe_volume_state 3 >/dev/null 2>&1
fi

# Put the global uclamp floor back.
#
# 1024 is the stock value on every device this runs on - it is the kernel default and
# what OxygenOS ships - so restoring it flat is safe and does not need a recorded
# baseline. It also resets itself on the next boot; this is for the user who removes
# the module and does not reboot before judging the result.
[ -w /proc/sys/kernel/sched_util_clamp_min ] \
  && echo 1024 > /proc/sys/kernel/sched_util_clamp_min 2>/dev/null

# Restore the profile watermark if the module was removed with the screen off, while
# smart_dynamic_tune had it lowered to the kernel default for sleep.
_wm_save="$(cat /data/adb/asb/wmark_restore 2>/dev/null | tr -dc '0-9')"
case "$_wm_save" in
  ''|*[!0-9]*) : ;;
  *) [ -w /proc/sys/vm/watermark_scale_factor ] \
       && echo "$_wm_save" > /proc/sys/vm/watermark_scale_factor 2>/dev/null ;;
esac

# Restore the foreground uclamp tier if we left it lowered.
#
# The native foreground guard drops it to 35 in Smart screen-off and restores on wake.
# A user who removes the module with the screen off would otherwise keep a throttled
# foreground tier until the next reboot - the saved value is right there, so use it.
# Undo the screen-off Wi-Fi power save if it is still on.
#
# smart_dynamic_tune turns it on with the screen off and back off on wake; a user who
# removes the module with the screen off would keep it until the next reboot.
if [ -f /data/adb/asb/wifipm_restore ] && command -v iw >/dev/null 2>&1; then
  iw dev wlan0 set power_save off >/dev/null 2>&1 || true
  rm -f /data/adb/asb/wifipm_restore 2>/dev/null
fi

_ucfg_save="$(cat /data/adb/asb/ucfg_restore 2>/dev/null | tr -dc '0-9')"
# A stored 100 is a boost an older build saved by mistake, never a profile value:
# hand back the last ordinary value instead, or leave the tier alone.
if [ -n "$_ucfg_save" ] && [ "$_ucfg_save" -ge 100 ] 2>/dev/null; then
  _ucfg_save="$(cat /data/adb/asb/ucfg_last_good 2>/dev/null | tr -dc '0-9')"
fi
case "$_ucfg_save" in
  ''|*[!0-9]*) : ;;
  *) [ -w /dev/cpuctl/foreground/cpu.uclamp.max ] \
       && echo "$_ucfg_save" > /dev/cpuctl/foreground/cpu.uclamp.max 2>/dev/null ;;
esac

# Restore Doze exemptions we removed.
#
# Recorded per package rather than replayed wholesale: an exemption the user granted
# deliberately must come back, and one they never had must not appear.
if [ -f /data/adb/asb/doze_whitelist_added ] && command -v dumpsys >/dev/null 2>&1; then
  while IFS= read -r _p || [ -n "$_p" ]; do
    case "$_p" in *[!A-Za-z0-9_.]*|'') continue ;; esac
    _fw dumpsys deviceidle whitelist "-$_p" >/dev/null 2>&1
  done < /data/adb/asb/doze_whitelist_added
  rm -f /data/adb/asb/doze_whitelist_added 2>/dev/null
fi
if [ -f /data/adb/asb/doze_whitelist_removed ] && command -v dumpsys >/dev/null 2>&1; then
  while IFS= read -r _p; do
    [ -n "$_p" ] && _fw dumpsys deviceidle whitelist "+$_p" >/dev/null 2>&1
  done < /data/adb/asb/doze_whitelist_removed
  rm -f /data/adb/asb/doze_whitelist_removed 2>/dev/null
fi

# Give Google Play services its permissions back.
#
# The appops are recorded in baseline.txt and replayed by the loop above, but the doze
# whitelist and the standby bucket are not settings - they need naming explicitly, and a
# user who removes ASB and then misses a notification will not connect the two.
if command -v cmd >/dev/null 2>&1; then
  # Each AppOps mode goes back to the one found before ASB changed it (gms_appops_orig,
  # issue #29). Only an install from before those rows hands out the old blanket "allow".
  if [ -f /data/adb/asb/gms_appops_orig.started ]; then
    while IFS='|' read -r _ap_pkg _ap_op _ap_mode; do
      [ -n "$_ap_pkg" ] && [ -n "$_ap_op" ] && [ -n "$_ap_mode" ] || continue
      _fw cmd appops set "$_ap_pkg" "$_ap_op" "$_ap_mode" >/dev/null 2>&1
    done 2>/dev/null < /data/adb/asb/gms_appops_orig
  else
    _fw cmd appops set com.google.android.gms RUN_ANY_IN_BACKGROUND allow >/dev/null 2>&1
    _fw cmd appops set com.google.android.gms PSEUDO_LOCATION_REPORTING allow >/dev/null 2>&1
    _fw cmd appops set com.google.android.googlequicksearchbox RUN_IN_BACKGROUND allow >/dev/null 2>&1
  fi
  _fw am set-standby-bucket com.google.android.gms active >/dev/null 2>&1
  _fw am set-standby-bucket com.google.android.googlequicksearchbox active >/dev/null 2>&1
  _fw dumpsys deviceidle whitelist +com.google.android.gms >/dev/null 2>&1
fi

# Restore TCP PMTUD probing exactly as it was before ASB's opt-in write.
[ -f "$MODDIR/runtime/asb_net_mtu.sh" ] &&   MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_mtu.sh" restore >/dev/null 2>&1 || true
rm -f /data/adb/asb/net_mtu_probing.prev 2>/dev/null

# Put the network sysctls back before the file that remembers them is deleted.
#
# These are not settings or properties, so they never entered baseline.txt - the generic
# restore loop above cannot see them. They do reset themselves on the next boot, but
# "uninstall the module and it is gone" should not require a reboot to be true, and a
# user removing ASB because something felt wrong is exactly the person who will not
# reboot before judging the result.
if [ -f /data/adb/asb/net_stock.env ]; then
  _ns_cc="$(grep -E '^STOCK_TCP_CC=' /data/adb/asb/net_stock.env 2>/dev/null | head -1 | sed 's/.*=//')"
  _ns_qd="$(grep -E '^STOCK_QDISC='  /data/adb/asb/net_stock.env 2>/dev/null | head -1 | sed 's/.*=//')"
  [ -n "$_ns_cc" ] && sysctl -w "net.ipv4.tcp_congestion_control=$_ns_cc" >/dev/null 2>&1
  [ -n "$_ns_cc" ] && [ -e /proc/sys/net/ipv6/tcp_congestion_control ] \
    && sysctl -w "net.ipv6.tcp_congestion_control=$_ns_cc" >/dev/null 2>&1
  [ -n "$_ns_qd" ] && sysctl -w "net.core.default_qdisc=$_ns_qd" >/dev/null 2>&1
fi

# Put 5G back if the screen-off LTE preference was holding it off. The allowed-types
# setting survives the module, so leaving it would keep the phone off 5G after removal.
#
# This has to run BEFORE /data/adb/asb is removed: the saved mask lives there
# (lte_screenoff.saved), and with the directory gone the restore finds nothing to put back
# and silently does nothing - the phone would stay off 5G for good.
#
# The restore itself also needs telephony running. The module manager runs this script on
# the boot after removal, early, before `cmd phone` answers - so a direct call there would
# fail its readback, keep the save file, and then lose it to the rm below. When it does not
# succeed at once, the helper and the saved mask are staged under /data/local/tmp and a
# detached waiter retries after boot_completed, then deletes the staging directory.
if [ -f "$MODDIR/runtime/asb_lte_screenoff.sh" ] && [ -f /data/adb/asb/lte_screenoff.saved ]; then
  if [ "$(getprop sys.boot_completed)" = "1" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lte_screenoff.sh" restore >/dev/null 2>&1
  fi
  if [ -f /data/adb/asb/lte_screenoff.saved ]; then
    _lte_stage=/data/local/tmp/asb_lte_restore
    rm -rf "$_lte_stage" 2>/dev/null
    if mkdir -p "$_lte_stage" 2>/dev/null &&
       cp "$MODDIR/runtime/asb_lte_screenoff.sh" "$_lte_stage/lte.sh" 2>/dev/null &&
       cp /data/adb/asb/lte_screenoff.saved "$_lte_stage/lte_screenoff.saved" 2>/dev/null; then
      (
        exec </dev/null >/dev/null 2>&1   # detach here, not with a redirect on the ( ): mksh then waits for a body that uses $(...)
        _w=0
        until [ "$(getprop sys.boot_completed)" = "1" ] || [ "$_w" -ge 600 ]; do
          sleep 5; _w=$((_w + 5))
        done
        sleep 20
        for _try in 1 2 3; do
          ASB_LTE_STATE_DIR="$_lte_stage" MODDIR=/nonexistent sh "$_lte_stage/lte.sh" restore >/dev/null 2>&1
          [ -f "$_lte_stage/lte_screenoff.saved" ] || break
          sleep 60
        done
        rm -rf "$_lte_stage" 2>/dev/null
      ) &
    fi
  fi
fi

# Refresh range: what ltpo_force (range half) and ltpo_video changed in Settings.
#
# Both live in Settings, which outlives the module, and both are recorded under
# /data/adb/asb - removed below. Values are read into variables first, so a waiter that
# runs after boot_completed needs no file at all. The video watcher's record wins for the
# peak only when no range record exists: the range record holds the user's own value.
[ -f "$MODDIR/runtime/asb_ltpo_video.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ltpo_video.sh" stop >/dev/null 2>&1 || true
_rr_peak=""; _rr_min=""
if [ -f /data/adb/asb/ltpo_video.lowered ]; then
  _rr_peak="$(sed -n 's/^orig=//p' /data/adb/asb/ltpo_video.lowered 2>/dev/null | head -1)"
fi
if [ -f /data/adb/asb/ltpo_range.orig ]; then
  _rr_peak="$(sed -n 's/^peak=//p' /data/adb/asb/ltpo_range.orig 2>/dev/null | head -1)"
  _rr_min="$(sed -n 's/^min=//p' /data/adb/asb/ltpo_range.orig 2>/dev/null | head -1)"
fi
if [ -n "$_rr_peak$_rr_min" ]; then
  (
    exec </dev/null >/dev/null 2>&1   # detach here, not with a redirect on the ( ): mksh then waits for a body that uses $(...)
    _w=0
    until [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] || [ "$_w" -ge 600 ]; do
      sleep 5; _w=$((_w + 5))
    done
    case "$_rr_peak" in
      '') : ;;
      __unset) settings delete system peak_refresh_rate >/dev/null 2>&1 ;;
      *) settings put system peak_refresh_rate "$_rr_peak" >/dev/null 2>&1 ;;
    esac
    case "$_rr_min" in
      ''|__unset) : ;;
      *) settings put system min_refresh_rate "$_rr_min" >/dev/null 2>&1 ;;
    esac
  ) &
fi

if [ -f /data/adb/asb/ltpo_extreme.orig ]; then
  _xtr_rec="$(cat /data/adb/asb/ltpo_extreme.orig 2>/dev/null)"
  if [ -n "$_xtr_rec" ]; then
    (
      exec </dev/null >/dev/null 2>&1
      _w=0
      until [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] || [ "$_w" -ge 600 ]; do
        sleep 5; _w=$((_w + 5))
      done
      printf '%s\n' "$_xtr_rec" | while IFS='=' read -r _xk _xv; do
        [ -n "$_xk" ] || continue
        case "$_xv" in
          ''|__unset) settings delete global "$_xk" >/dev/null 2>&1 ;;
          *) settings put global "$_xk" "$_xv" >/dev/null 2>&1 ;;
        esac
      done
    ) &
  fi
fi

# If the active fallback had temporarily released Wi-Fi, restore it before its state is
# removed; the helper targets only its exact watcher argv and never touches other network tasks.
[ -f "$MODDIR/runtime/asb_wifi_fallback.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_fallback.sh" stop >/dev/null 2>&1 || true
# Android's avoid-bad-Wi-Fi switch, set by the unusable/aggressive rungs: back to the value the
# phone had before ASB's first write (fix134). Nothing else restores it.
if [ -f /data/adb/asb/avoid_bad_wifi.prev ]; then
  _abw_old="$(head -1 /data/adb/asb/avoid_bad_wifi.prev 2>/dev/null | tr -dc '0-9')"
  if [ -n "$_abw_old" ]; then
    _fw settings put global network_avoid_bad_wifi "$_abw_old" >/dev/null 2>&1 || true
  else
    _fw settings delete global network_avoid_bad_wifi >/dev/null 2>&1 || true
  fi
fi
# Drop a live LTPO bind now, not at the next reboot: after removal nothing re-applies it,
# but the stock refresh table should be visible again the moment the module is gone.
[ -f "$MODDIR/runtime/asb_ltpo_apply.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_ltpo_apply.sh" remove >/dev/null 2>&1 || true
# Same for a live multimedia-telemetry bind: stock list visible the moment we are gone.
[ -f "$MODDIR/runtime/asb_mmfeed_apply.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_mmfeed_apply.sh" remove >/dev/null 2>&1 || true
# LSPosed's verbose-log setting back to what LSPosed had, if the card ever changed it
# (fix187). It lives in another module's database, so it must not outlive ASB; the record of
# the earlier value is in /data/adb/asb, which goes on the next line.
[ -f /data/adb/asb/lsposed_verbose_prev ] && [ -f "$MODDIR/runtime/asb_lsposed.sh" ] && \
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_lsposed.sh" restore >/dev/null 2>&1 || true
# Package/component states changed by the two opt-in repair cards. Their baselines live under
# /data/adb/asb, so hand them back before that directory is removed. ART artifacts stay under
# Android's ownership; a pending one-shot request is cancelled, never mass-reset on uninstall.
if [ "$(getprop sys.boot_completed)" = "1" ]; then
  [ -f "$MODDIR/runtime/asb_heytap_mcs.sh" ] && \
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_heytap_mcs.sh" restore >/dev/null 2>&1 || true
  [ -f "$MODDIR/runtime/asb_documentsui_fix.sh" ] && \
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_documentsui_fix.sh" restore >/dev/null 2>&1 || true
fi
if [ -f /data/adb/asb/heytap_mcs/baseline.conf ] || [ -f /data/adb/asb/documentsui_fix/baseline.conf ]; then
  _pkg_stage=/data/local/tmp/asb_pkg_restore
  rm -rf "$_pkg_stage" 2>/dev/null
  if mkdir -p "$_pkg_stage/runtime" "$_pkg_stage/heytap_mcs" "$_pkg_stage/documentsui_fix" 2>/dev/null &&
     cp "$MODDIR/runtime/asb_package_state.sh" "$MODDIR/runtime/asb_heytap_mcs.sh" \
        "$MODDIR/runtime/asb_documentsui_fix.sh" "$_pkg_stage/runtime/" 2>/dev/null; then
    cp /data/adb/asb/heytap_mcs/baseline.conf "$_pkg_stage/heytap_mcs/" 2>/dev/null
    cp /data/adb/asb/documentsui_fix/baseline.conf "$_pkg_stage/documentsui_fix/" 2>/dev/null
    (
      exec </dev/null >/dev/null 2>&1
      _w=0
      until [ "$(getprop sys.boot_completed)" = "1" ] || [ "$_w" -ge 600 ]; do
        sleep 5; _w=$((_w + 5))
      done
      sleep 20
      for _try in 1 2 3; do
        [ -f "$_pkg_stage/heytap_mcs/baseline.conf" ] && \
          MODDIR="$_pkg_stage" ASB_CONF=/nonexistent ASB_HEYTAP_STATE_DIR="$_pkg_stage/heytap_mcs" \
          sh "$_pkg_stage/runtime/asb_heytap_mcs.sh" restore >/dev/null 2>&1
        [ -f "$_pkg_stage/documentsui_fix/baseline.conf" ] && \
          MODDIR="$_pkg_stage" ASB_CONF=/nonexistent ASB_DOCUMENTSUI_STATE_DIR="$_pkg_stage/documentsui_fix" \
          sh "$_pkg_stage/runtime/asb_documentsui_fix.sh" restore >/dev/null 2>&1
        [ -f "$_pkg_stage/heytap_mcs/baseline.conf" ] || \
          [ -f "$_pkg_stage/documentsui_fix/baseline.conf" ] || break
        sleep 60
      done
      rm -rf "$_pkg_stage" 2>/dev/null
    ) &
  fi
fi
[ -f "$MODDIR/runtime/asb_camera_tools.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_camera_tools.sh" preview restore >/dev/null 2>&1
[ -f /data/adb/asb/camera_tools/webcam.app_enabled_by_asb ] && _fw pm disable-user --user 0 com.android.DeviceAsWebcam
_ctp="$(tr -cd 'A-Za-z0-9_.' < /data/adb/asb/camera_tools/launch.pkg 2>/dev/null)"
[ -n "$_ctp" ] && _fw cmd package compile --reset "$_ctp"
[ "$_ASB_DEFER" = "1" ] || rm -rf /data/adb/asb 2>/dev/null

# Remove the module's own persistent properties.
#
# asb_audio_apply.sh writes the DSP state with its own resetprop helpers, which bypass
# asb_persist_safe and therefore never reach baseline.txt - so nothing here restored or
# removed them. After uninstall they survived on disk under /data/property: enable, gain,
# route, compressor settings, and the persist.vendor.asb mirror a separate audio process
# reads. A reinstall then started from the previous session's DSP state.
#
# Deleted by namespace, not by a fixed list: the audit that found this listed ten keys
# and missed four (ceiling_mb, comp, comp_ratio_x10, comp_thresh_mb). persist.asb.* and
# persist.vendor.asb.* belong to this module alone, so removing the whole namespace cannot
# touch anything the vendor or another module owns. Vendor audio props such as
# persist.vendor.audio.hifi are left to the baseline restore, which records their origin.
if command -v resetprop >/dev/null 2>&1; then
  getprop 2>/dev/null | sed -n 's/^\[\(persist\.\(vendor\.\)\{0,1\}asb\.[^]]*\)\].*/\1/p' \
    | while IFS= read -r _asb_p; do
        [ -n "$_asb_p" ] && resetprop -p --delete "$_asb_p" >/dev/null 2>&1
      done
fi

for _legacy in asb_active_profile asb_baseline.txt asb_profile_switches.log \
               asb_user_config asb_v45_cleanup_done asb_v46_athena_cleanup_done \
               asb_vendor_boot_counter asb_vendor_mounts.log \
               asb_vendor_overlay_active asb_recovery_disabled \
               asb_recovery_lock asb_debug; do
  rm -f "/data/adb/$_legacy" 2>/dev/null
done

if [ -s "$_ASB_FWQ" ]; then
  cp -f "$MODDIR/runtime/asb_settings.sh" /data/local/tmp/asb_uninstall_settings.sh 2>/dev/null
  (
    exec </dev/null >/dev/null 2>&1
    _w=0
    until [ "$(getprop sys.boot_completed)" = "1" ] || [ "$_w" -ge 600 ]; do
      sleep 5; _w=$((_w + 5))
    done
    sleep 20
    [ -f /data/local/tmp/asb_uninstall_settings.sh ] && . /data/local/tmp/asb_uninstall_settings.sh
    . "$_ASB_FWQ"
    rm -f "$_ASB_FWQ" /data/local/tmp/asb_uninstall_settings.sh 2>/dev/null
  ) &
fi

# The service.d copy ends with a line that deletes it. A resumed run stops short of that, so the
# next boot can check once more and only then remove the copy.
[ "$_ASB_RESUME" = "1" ] && exit 0
# The copy ran as the fallback and goes now, so nobody is left to read the run marker.
case "$MODDIR" in */service.d) rm -f "$_ASB_RUN" 2>/dev/null ;; esac
