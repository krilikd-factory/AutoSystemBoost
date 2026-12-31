#!/system/bin/sh
# asb_doze_apply.sh - how quickly Android puts the phone into deep sleep when it is idle.
#
# WHY THIS ONE
#
# The full-day capture from an OP15 showed the idle phase sitting at 45.5% CPU-awake over
# 116 minutes, against the report's own target of under 5%. The wakelock ranking named only
# ordinary Android and GMS components - nothing the module could switch off. What CAN be
# moved is when the framework stops letting them run at all, and that is Doze.
#
# Doze is Android's own mechanism, so this is not a workaround: it just stops waiting so
# long before using it. Stock waits 30 minutes of screen-off before even entering INACTIVE,
# which on a phone picked up every few minutes is 30 minutes that never elapse.
#
#   doze_level = stock | moderate | aggressive | extreme (experimental)
#
#   stock       the key is deleted and Android's own timings apply. Nothing is changed.
#   moderate    idle begins after 5 minutes instead of 30. The change most people want.
#   aggressive  2 minutes, and the sensing and locating windows are shortened too.
#   extreme     experimental: deep idle about a minute after the screen goes off once the
#               phone lies still, and a retry 30 s after it was moved; light idle at 5 s.
#
# THE COST, PLAINLY
#
# In Doze the system batches background work and holds most network access until the next
# maintenance window. That is exactly where the saving comes from, and it is also why chat
# messages can arrive late. Apps using high-priority FCM still break through - that is the
# path Android guarantees - but an app that polls on its own will be delayed. If messages
# arriving on time matters more than standby drain, stock is the right answer.
#
# Everything is one Settings.Global key. Leaving gives back what was there before ASB's first
# write (issue #29): the value found then is kept in doze_constants_orig and the value ASB last
# wrote in doze_constants_asb; at stock the key goes back only while it still holds ASB's value,
# so constants another tool or the user set are not deleted.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
_DZ_DIR="${ASB_DOZE_STATE_DIR:-/data/adb/asb}"
_DZ_ORIG="$_DZ_DIR/doze_constants_orig"
_DZ_ASB="$_DZ_DIR/doze_constants_asb"
# The levels' constants, one definition each (the stock path recognises them as ASB's).
_DZ_MODERATE="inactive_to=300000,idle_after_inactive_to=300000,motion_inactive_to=300000,light_after_inactive_to=15000,light_idle_to=20000,light_idle_factor=3.0,light_idle_maintenance_max_budget=10000"
_DZ_AGGRESSIVE="inactive_to=120000,idle_after_inactive_to=120000,motion_inactive_to=120000,sensing_to=60000,locating_to=15000,light_after_inactive_to=10000,light_idle_to=30000,light_idle_factor=4.0,light_idle_maintenance_min_budget=1000,light_idle_maintenance_max_budget=5000,light_pre_idle_to=2000"
_DZ_EXTREME="inactive_to=30000,idle_after_inactive_to=10000,motion_inactive_to=30000,sensing_to=20000,locating_to=10000,light_after_inactive_to=5000,light_pre_idle_to=2000,light_idle_to=60000,light_idle_factor=4.0,light_idle_maintenance_min_budget=1000,light_idle_maintenance_max_budget=5000"

[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'
}

_lvl="$(_cfg doze_level)"
case "$_lvl" in stock|moderate|aggressive|night|extreme) : ;; *) _lvl=stock ;; esac
# Smart V8 stage 4 (R6): the user left Doze at stock and accepted Smart's "Doze by the learned
# night". The authority desk (asb_smart_authority.sh) creates this file inside the learned sleep
# window - and removes it 30 minutes before the next alarm and at the window's end - then runs
# this script. Only the waits shrink, as on aggressive; Always-On Display and the exemption list
# are never touched on this path. Any level the user picks wins over it.
_DZ_SMART="${ASB_DOZE_SMART:-$_DZ_DIR/smart_auth/doze_night}"
_smart_night=0
[ "$_lvl" = stock ] && [ -f "$_DZ_SMART" ] && _smart_night=1

# Phone-transfer and backup apps run one long job in the background: trimmed, Smart Switch lost
# its "unrestricted" at every boot (owner 12.12) and a transfer stalls under Doze.
_doze_rule_protected() {
  case "$1" in
    *authenticator*|*.auth.*|*.otp.*|*twofactor*|*two_factor*|\
    com.azure.authenticator|com.google.android.apps.authenticator*|\
    com.duosecurity.duomobile|org.fedorahosted.freeotp|com.authy.authy|\
    com.beemdevelopment.aegis|com.yubico.yubioath|com.symantec.mobile.idsafe|\
    *.mfa.*|*passkey*|\
    com.android.bluetooth|com.google.android.bluetooth|*.bluetooth.*|\
    *bluetoothmidiservice*|com.android.server.telecom|\
    *wearable*|*.wear.*|*.wearos.*|*watch*plugin*|*galaxywatch*|*.watch.*|\
    *fitbit*|*garmin*|*amazfit*|*zepp*|*huami*|*huawei.health*|*heytap.health*|\
    *oplus.health*|*xiaomi.wearable*|*mi.health*|*polar.*|*suunto*|*withings*|\
    *truecaller*|*callerid*|*callblock*|*whoscall*|*getcontact*|com.webascender.callerid|\
    com.sec.android.easyMover*|*backuprestore*|*phoneclone*|*clonephone*|com.miui.huanji|\
    com.hicloud.android.clone|*swiftbackup*|com.machiav3lli.backup*|*smartswitch*)
      return 0 ;;
    # Messengers, IM, group calls and mail. The authenticator note above applies in full: a
    # push that arrives late is the failure the user feels, and stripping a messenger's Doze
    # exemption is how its messages and calls start to lag overnight. ASB already refuses to
    # restrict these in the wakelock watcher and, in its report, only names them and points at
    # their own settings - it never trims them. The exemption list was the one aggressive path
    # that still reached them. Matched by class, not one id, mirroring the watcher's protected
    # set, so MAX (ru.oneme.app), VK/OK, ICQ, Wire, SimpleX and the official call/mail apps stay
    # exempt (an earlier build's wrong trim is handed back by the restore pass above).
    *.mms*|*messaging*|*whatsapp*|*telegram*|*signal*|*viber*|\
    *discord*|*slack*|*matrix*|*threema*|*wechat*|*kakao*|*messenger*|*wickr*|\
    org.thoughtcrime.securesms|im.molly.*|org.thunderdog.challegram|\
    com.tencent.mm|com.tencent.mobileqq|com.facebook.orca|com.facebook.mlite|\
    com.skype.*|com.microsoft.teams*|us.zoom.*|im.vector.*|eu.siacs.conversations|\
    chat.simplex.*|network.loki.messenger|com.wire|com.wire.*|com.vk.im|com.vkontakte.android|\
    ru.oneme.app|ru.ok.tamtam|com.icq.*|com.google.android.apps.tachyon|\
    jp.naver.line.android|com.google.android.gm|*.voip|*.voip.*)
      return 0 ;;
  esac
  return 1
}

_doze_list_file() {
  [ -f "$_DZ_DIR/doze_whitelist_$1" ] || return 0
  while IFS= read -r _l || [ -n "$_l" ]; do
    case "$_l" in *[!A-Za-z0-9_.]*|'') continue ;; esac
    echo "$2 $_l"
  done < "$_DZ_DIR/doze_whitelist_$1"
}

_doze_night_window() {
  _nw="$_DZ_DIR/night_window.conf"
  _min_s="$(_cfg night_quiet_auto_min_samples)"; case "$_min_s" in ''|*[!0-9]*) _min_s=3 ;; esac
  _auto="$(_cfg night_quiet_auto)"
  _s_min=""; _e_min=""
  if [ "$_auto" = "1" ] && [ -f "$_nw" ]; then
    _sm="$(grep -E '^sleep_min=' "$_nw" 2>/dev/null | head -1 | sed 's/.*=//')"
    _wm="$(grep -E '^wake_min='  "$_nw" 2>/dev/null | head -1 | sed 's/.*=//')"
    _ns="$(grep -E '^samples='   "$_nw" 2>/dev/null | head -1 | sed 's/.*=//')"
    case "$_sm$_wm$_ns" in *[!0-9]*|'') : ;; *)
      if [ "$_ns" -ge "$_min_s" ] 2>/dev/null; then
        _s_min=$(( (_sm + 15) % 1440 ))
        _e_min=$(( (_wm - 20 + 1440) % 1440 ))
      fi ;;
    esac
  fi
  if [ -z "$_s_min" ]; then
    _nq_s="$(_cfg night_quiet_hour_start)"; _nq_e="$(_cfg night_quiet_hour_end)"
    case "$_nq_s" in ''|*[!0-9]*) _nq_s=23 ;; esac
    case "$_nq_e" in ''|*[!0-9]*) _nq_e=6  ;; esac
    _s_min=$(( _nq_s * 60 )); _e_min=$(( _nq_e * 60 ))
  fi
  _now_min="$(date +%H:%M 2>/dev/null | awk -F: '{print ($1*60)+$2}')"
  case "$_now_min" in ''|*[!0-9]*) _now_min=720 ;; esac
  _in_night=0
  if [ "$_s_min" -gt "$_e_min" ] 2>/dev/null; then
    { [ "$_now_min" -ge "$_s_min" ] || [ "$_now_min" -lt "$_e_min" ]; } 2>/dev/null && _in_night=1
  else
    { [ "$_now_min" -ge "$_s_min" ] && [ "$_now_min" -lt "$_e_min" ]; } 2>/dev/null && _in_night=1
  fi
}

if [ "${1:-}" = list ]; then
  _tr=0
  case "$(_cfg doze_trim_whitelist)" in
    1|on|true) case "$_lvl" in aggressive|night|extreme) _tr=1 ;; esac ;;
  esac
  echo "trim=$_tr"
  echo "level=$_lvl"
  if [ "$_lvl" = night ]; then
    _doze_night_window
    echo "window=$_in_night"
    printf 'night=%02d:%02d-%02d:%02d\n' $((_s_min / 60)) $((_s_min % 60)) $((_e_min / 60)) $((_e_min % 60))
  fi
  for _p in $(pm list packages -3 2>/dev/null | sed 's/^package://'); do
    case "$_p" in *[!A-Za-z0-9_.]*|'') continue ;; esac
    if _doze_rule_protected "$_p"; then echo "A $_p p"; else echo "A $_p -"; fi
  done
  for _p in $(dumpsys deviceidle whitelist 2>/dev/null | grep -E '^user,' | cut -d, -f2); do
    case "$_p" in *[!A-Za-z0-9_.]*|'') continue ;; esac
    echo "E $_p"
  done
  _doze_list_file removed R
  _doze_list_file added G
  _doze_list_file keep K
  exit 0
fi

# Stack plan F3: the level and when it took effect ("level epoch"), written only when it
# changes. asbdiag sets it against the night's screen-off stretch, so a night on extreme is
# compared with a night on stock only when each ran on one level from start to end.
_dz_since="$_DZ_DIR/doze_level_since"
_dz_prev=""; read -r _dz_prev _dz_ts 2>/dev/null < "$_dz_since"
if [ "${_dz_prev:-}" != "$_lvl" ]; then
  mkdir -p "$_DZ_DIR" 2>/dev/null
  echo "$_lvl $(date +%s)" > "$_dz_since" 2>/dev/null
fi

# Only the timings that decide WHEN idle starts. Deliberately not touching the maintenance
# window lengths or the quota constants: those govern how much work gets done once idle,
# and shrinking them is how you turn "battery saving" into "my alarms stopped firing".
# "night" applies aggressive timings only inside the sleep window.
#
# Chosen from a real overnight capture: 9.5 hours screen-off at 0.52 %/h with awake 9%.
# The wakelock report named what was doing it - 21 alarms, the GMS scheduler, GOOGLE_C2DM,
# and eight *walarm*:com.android.systemui.aod.HIDE_TIME - none of which needs to run on
# time at 04:00. Applying aggressive doze around the clock would make messages arrive late
# during the day, which is a bad trade; applying it only while the user is asleep is not,
# because there is nobody waiting for the notification.
#
# Alarm clocks are unaffected: AlarmManager.setAlarmClock() is exempt from doze by design,
# and these constants do not touch that path.
case "$_lvl" in
  moderate)
    # Light doze is tuned too, not just deep.
    #
    # Deep doze only starts once the device has been STILL for inactive_to - a phone in a
    # pocket or on a moving desk never gets there, so on an ordinary day the only phase
    # that actually runs is light. Tuning deep alone means tuning the phase that rarely
    # happens, which is why the previous version of this had so little visible effect
    # outside a night on the nightstand.
    #
    # Light phase: enter sooner (30s -> 15s), longer idle windows, and a shorter
    # maintenance budget - maintenance is when apps are let out to run, and its length is
    # what the battery actually pays for.
    _c="$_DZ_MODERATE"
    ;;
  aggressive)
    # Light phase pushed harder: in at 10s, 30s windows growing 4x, maintenance cut to
    # 5s. max_idle_to is left alone deliberately - capping how long a light-idle window
    # may grow is what keeps a long screen-off period from becoming one unbroken block
    # where nothing gets a chance to sync at all.
    _c="$_DZ_AGGRESSIVE"
    ;;
  extreme)
    # Experimental, opt-in (owner 04.12: extreme ideas as selectable tweaks). Every wait before
    # deep idle is cut to the bone: 30 s to INACTIVE, 10 s more to SENSING, 20 s for the
    # motion check and 10 s for the location step. Android still needs the phone to lie still
    # for deep idle - a phone moving in a pocket or a car stays in light idle, as on every
    # level - but after it is moved the next try comes after 30 s instead of aggressive's two
    # minutes. The rule above still holds: the deep maintenance windows, idle_to and every
    # quota are Android's own; only the waits shrink. Light idle starts at 5 s with longer
    # windows. High-priority FCM and setAlarmClock() are exempt by design, as for every level;
    # other messages can arrive later than on aggressive.
    _c="$_DZ_EXTREME"
    ;;
  night)
    # Prefer the LEARNED window over the fixed one.
    #
    # The governor already watches when the screen actually goes dark and comes back, and
    # writes the result to night_window.conf - on this device it learned 00:16 to 09:31
    # from four nights, against the 23:00-06:00 the config assumes. Using the static hours
    # here would have started the aggressive window 75 minutes before the user was asleep
    # and ended it three and a half hours before they woke: the wrong end of both.
    #
    # Minute granularity, because that is what the learner produces. Below the sample
    # threshold the learned value is not trusted yet and the configured hours stand.
    # Same margins the governor uses on this window (asb_smart_defs.h): start 15
    # minutes late and end 20 minutes early. The learned time is an average, so the
    # real one moves either side of it by a few minutes on any given night - hugging
    # the average exactly means being wrong half the time, and being wrong at the
    # END means the phone is still in aggressive doze when the alarm-adjacent apps
    # need to catch up. Erring inward costs a few minutes of saving and cannot make
    # the user miss anything.
    _doze_night_window
    if [ "$_in_night" = "1" ]; then
      _c="$_DZ_AGGRESSIVE"
    else
      _c=""   # outside the window this behaves exactly like stock
    fi

    # Always-On Display, inside the window only.
    #
    # The wakelock report named *walarm*:com.android.systemui.aod.HIDE_TIME eight times -
    # AOD redrawing the clock on an RTC timer, all night, for nobody. It is the single
    # largest named wakeup source in that capture, and an OLED panel lighting pixels is
    # real current rather than a scheduling artefact.
    #
    # The user's own setting is captured before the first change and restored when the
    # window closes, so this borrows AOD for the night rather than turning it off. If they
    # never had it on, nothing happens at all.
    _aod_base="/data/adb/asb/aod_baseline"
    # Look for the vendor key too, not just the AOSP one.
    #
    # doze_always_on came back EMPTY on a CPH2581 while the wakelock report showed 25 AOD
    # alarms an hour - HIDE_TIME x16 plus UPDATE_TIME x9, the largest single group of RTC
    # wakeups in that capture. Empty is not "off": ColorOS and OxygenOS keep the switch
    # under their own key, so the AOSP one is simply never written and the pause never
    # armed on the devices that needed it most.
    #
    # First key that answers wins, and its name is remembered so the restore writes back
    # to the same place. A device that uses none of them still reports empty and is left
    # alone, exactly as before.
    _aod_key=""
    for _ak in secure:doze_always_on \
               secure:aod_mode \
               system:aod_mode \
               secure:oplus_aod_switch \
               system:oplus_customize_aod_switch; do
      _aod_ns="${_ak%%:*}"; _aod_nm="${_ak##*:}"
      _aod_try="$(asb_set_get "$_aod_ns" "$_aod_nm")"
      case "$_aod_try" in ''|null) continue ;; esac
      _aod_key="$_ak"; break
    done
    [ -n "$_aod_key" ] || _aod_key="secure:doze_always_on"
    _aod_ns="${_aod_key%%:*}"; _aod_nm="${_aod_key##*:}"
    _aod_now="$(asb_set_get "$_aod_ns" "$_aod_nm")"
    if [ "$_in_night" = "1" ]; then
      if [ "$_aod_now" = "1" ]; then
        [ -f "$_aod_base" ] || printf '1\n' > "$_aod_base" 2>/dev/null
        printf '%s\n' "$_aod_key" > "${_aod_base}.key" 2>/dev/null
        asb_set_put "$_aod_ns" "$_aod_nm" 0 >/dev/null 2>&1 \
          && echo "doze: AOD paused for the night window ($_aod_key)"
      fi
    elif [ -f "$_aod_base" ]; then
      # Restore through the key we actually paused, not the AOSP default.
      _aod_rk="$(cat "${_aod_base}.key" 2>/dev/null || echo 'secure:doze_always_on')"
      asb_set_put "${_aod_rk%%:*}" "${_aod_rk##*:}" "$(cat "$_aod_base" 2>/dev/null || echo 1)" >/dev/null 2>&1
      rm -f "$_aod_base" "${_aod_base}.key" 2>/dev/null
      echo "doze: AOD restored"
    fi
    ;;
esac

# night outside its window is stock, and has to actually clear the constants rather than
# leaving last night's aggressive values in place all day.
# Whitelist trimming, aggressive and night only.
#
# Constants decide how soon Doze starts; the whitelist decides who ignores it. An app on
# the exemption list keeps its alarms and network through every idle window, so a phone
# can sit in deep doze all night while three exempted apps wake it anyway. This is the
# part Frosty gets at by freezing packages outright - we do not freeze anything, but we
# can stop apps that added THEMSELVES to the list from being exempt.
#
# System entries are never touched: the list also contains the dialer, the SMS app, the
# alarm clock and the root manager, and dropping those is how a module ends up being
# blamed for a missed alarm. Only user-installed packages, and only ones the user has not
# separately marked as unrestricted in Android's own battery settings.
# Packages that keep their exemption whatever the level. 0 = protected.
#
# Authenticators: a 2FA push that arrives late is a login that fails (user report, Microsoft
# Authenticator). The Bluetooth stack and telecom: a trimmed A2DP stack showed up as
# headphones dropping in 1-5 minute fragments. Wearable companions ride the same link: an
# OP15 had com.samsung.wearable.watch7plugin trimmed, and a watch plugin under Doze loses
# its Bluetooth session and the notifications it forwards. Caller-ID / call blockers act on
# an incoming call in real time - Truecaller was trimmed on the same phone.
#
# Matched on substring so vendor variants and regional builds are covered without
# maintaining an exhaustive list of package names.
_doze_protected() {
  _doze_rule_protected "$1" && return 0
  # An enabled LSPosed module works inside other apps: Doze must not cut off its own process.
  grep -qxF "$1" "${_DZ_DIR}/zygisk_lsposed_modules" 2>/dev/null && return 0
  if [ -f "${_DZ_DIR}/doze_whitelist_keep" ] && \
     grep -qxF "$1" "${_DZ_DIR}/doze_whitelist_keep" 2>/dev/null; then
    return 0
  fi
  return 1
}

asb_doze_keep_grants() {
  command -v dumpsys >/dev/null 2>&1 || return 0
  [ -n "${_third:-}" ] || _third="$(pm list packages -3 2>/dev/null | sed 's/^package://')"
  [ -n "$_third" ] || return 0
  mkdir -p "$_DZ_DIR" 2>/dev/null
  _ga_file="${_DZ_DIR}/doze_whitelist_added"
  _kp_file="${_DZ_DIR}/doze_whitelist_keep"
  if [ -s "$_ga_file" ]; then
    _ga_keep=""
    while IFS= read -r _p || [ -n "$_p" ]; do
      case "$_p" in *[!A-Za-z0-9_.]*|'') continue ;; esac
      if printf '%s\n' "$_third" | grep -qxF "$_p" && grep -qxF "$_p" "$_kp_file" 2>/dev/null; then
        _ga_keep="${_ga_keep}${_p}
"
      else
        dumpsys deviceidle whitelist "-$_p" >/dev/null 2>&1
        echo "doze: $_p is no longer kept - the exemption ASB gave it is withdrawn"
      fi
    done < "$_ga_file"
    printf '%s' "$_ga_keep" > "$_ga_file" 2>/dev/null
  fi
  if [ -f "$_kp_file" ]; then
    _wl_now="$(dumpsys deviceidle whitelist 2>/dev/null | grep -E '^user,' | cut -d, -f2)"
    while IFS= read -r _p || [ -n "$_p" ]; do
      case "$_p" in *[!A-Za-z0-9_.]*|'') continue ;; esac
      printf '%s\n' "$_third" | grep -qxF "$_p" || continue
      printf '%s\n' "$_wl_now" | grep -qxF "$_p" && continue
      if dumpsys deviceidle whitelist "+$_p" >/dev/null 2>&1; then
        grep -qxF "$_p" "$_ga_file" 2>/dev/null || echo "$_p" >> "$_ga_file"
        echo "doze: $_p is kept - ASB made it exempt from Doze"
      fi
    done < "$_kp_file"
  fi
}

asb_doze_trim_whitelist() {
  command -v dumpsys >/dev/null 2>&1 || return 0
  command -v pm >/dev/null 2>&1 || return 0
  _wl_file="${_DZ_DIR}/doze_whitelist_removed"
  mkdir -p "$_DZ_DIR" 2>/dev/null
  # Third-party packages only: pm list packages -3 is the definition Android itself uses.
  _third="$(pm list packages -3 2>/dev/null | sed 's/^package://')"
  [ -n "$_third" ] || return 0

  # Give back what an earlier run trimmed and the rules now protect (or the user has since
  # put on the keep-list, or a system app the old substring test let through): the record
  # says we took it, so we return it.
  if [ -s "$_wl_file" ]; then
    _wl_keep=""
    _wl_user="$(dumpsys deviceidle whitelist 2>/dev/null | grep -E '^user,' | cut -d, -f2)"
    while IFS= read -r _p; do
      [ -n "$_p" ] || continue
      case "$_p" in *[!A-Za-z0-9_.]*) continue ;; esac
      if _doze_protected "$_p" || ! printf '%s\n' "$_third" | grep -qxF "$_p"; then
        dumpsys deviceidle whitelist "+$_p" >/dev/null 2>&1
        echo "doze: $_p exempt again (protected or not a user app)"
      # On the list again although ASB took it off: the user set "unrestricted" by hand
      # (Smart Switch, owner 12.12). Trimming it at every boot undid that choice each time;
      # it goes on the keep-list instead, where the WebUI shows it and can untick it.
      elif printf '%s\n' "$_wl_user" | grep -qxF "$_p"; then
        grep -qxF "$_p" "${_DZ_DIR}/doze_whitelist_keep" 2>/dev/null || echo "$_p" >> "${_DZ_DIR}/doze_whitelist_keep"
        echo "doze: $_p was made unrestricted again by the user - kept from now on"
      else
        _wl_keep="${_wl_keep}${_p}
"
      fi
    done < "$_wl_file"
    printf '%s' "$_wl_keep" > "$_wl_file" 2>/dev/null
  fi

  asb_doze_keep_grants

  for _p in $(dumpsys deviceidle whitelist 2>/dev/null \
              | grep -E '^user,' | cut -d, -f2); do
    # A package name is [A-Za-z0-9_.] and nothing else. It reaches a shell command, and the
    # keep-list is a user-editable file, so anything carrying a quote, a slash or a space is
    # refused outright rather than escaped.
    case "$_p" in
      *[!A-Za-z0-9_.]*|'') continue ;;
    esac
    # Whole-line match against the third-party list. A substring test let the system
    # Gboard (com.google.android.inputmethod.latin) through because a third-party fork is
    # named dev.jason.com.google.android.inputmethod.latin - an OP15 had both trimmed.
    printf '%s\n' "$_third" | grep -qxF "$_p" || continue
    _doze_protected "$_p" && continue
    if dumpsys deviceidle whitelist "-$_p" >/dev/null 2>&1; then
      grep -qxF "$_p" "$_wl_file" 2>/dev/null || echo "$_p" >> "$_wl_file"
    fi
  done
  [ -s "$_wl_file" ] && echo "doze: $(wc -l < "$_wl_file") user app(s) removed from the exemption list"
}

# Put them all back. Called when the level returns to stock and from uninstall.sh - an
# exemption the user granted deliberately must survive the module being removed.
asb_doze_withdraw_added() {
  command -v dumpsys >/dev/null 2>&1 || return 0
  _ga_file="${_DZ_DIR}/doze_whitelist_added"
  if [ -f "$_ga_file" ]; then
    while IFS= read -r _p || [ -n "$_p" ]; do
      case "$_p" in *[!A-Za-z0-9_.]*|'') continue ;; esac
      dumpsys deviceidle whitelist "-$_p" >/dev/null 2>&1
    done < "$_ga_file"
    rm -f "$_ga_file" 2>/dev/null
    echo "doze: exemptions ASB gave to kept apps withdrawn"
  fi
}

asb_doze_restore_removed() {
  command -v dumpsys >/dev/null 2>&1 || return 0
  _wl_file="${_DZ_DIR}/doze_whitelist_removed"
  [ -f "$_wl_file" ] || return 0
  while IFS= read -r _p; do
    [ -n "$_p" ] && dumpsys deviceidle whitelist "+$_p" >/dev/null 2>&1
  done < "$_wl_file"
  rm -f "$_wl_file" 2>/dev/null
  echo "doze: exemption list restored"
}

asb_doze_restore_whitelist() {
  asb_doze_withdraw_added
  asb_doze_restore_removed
}

_doze_off_restore() {
  case "$(_cfg doze_trim_whitelist)" in 1|on|true) _dz_trim_on=1 ;; *) _dz_trim_on=0 ;; esac
  if [ "$_lvl" = night ] && [ "$_dz_trim_on" = 1 ]; then
    asb_doze_restore_removed
    asb_doze_keep_grants
    echo "doze: night - outside the sleep window trimmed apps are back, ticked apps keep their exemption"
  else
    asb_doze_restore_whitelist
  fi
}

# One of the levels' own constants: what an older build left with no record is ASB's.
_dz_is_own() {
  case "$1" in "$_DZ_MODERATE"|"$_DZ_AGGRESSIVE"|"$_DZ_EXTREME") return 0 ;; esac
  return 1
}
# Write the constants, keeping what was there before ASB's first write. The profile's own
# write records the pre-ASB value in baseline.txt; that row wins over the current value,
# which may already be ASB's.
_dz_put() {
  if [ ! -f "$_DZ_ORIG" ]; then
    _dzo="$(asb_set_get global device_idle_constants)"
    _dzb="${ASB_BASELINE:-$_DZ_DIR/baseline.txt}"
    if grep -q '^settings|global|device_idle_constants|' "$_dzb" 2>/dev/null; then
      _dzo="$(sed -n 's/^settings|global|device_idle_constants|//p' "$_dzb" | head -n 1)"
      [ "$_dzo" = null ] && _dzo=""
    elif _dz_is_own "$_dzo"; then
      _dzo=""
    fi
    mkdir -p "$_DZ_DIR" 2>/dev/null
    { if [ -n "$_dzo" ]; then echo "had=1"; else echo "had=0"; fi; printf 'value=%s\n' "$_dzo"; } \
      > "$_DZ_ORIG.tmp" 2>/dev/null && mv -f "$_DZ_ORIG.tmp" "$_DZ_ORIG" 2>/dev/null || return 1
  fi
  asb_set_put global device_idle_constants "$1" || return 1
  printf '%s\n' "$1" > "$_DZ_ASB" 2>/dev/null
  return 0
}
# Stock: give the key back only while it still holds what ASB wrote. Prints what happened:
# restored, kept (someone else changed it since), or none (ASB has nothing set there).
_dz_release() {
  _dzc="$(asb_set_get global device_idle_constants)"
  if [ -f "$_DZ_ASB" ]; then
    if [ "$_dzc" = "$(cat "$_DZ_ASB" 2>/dev/null)" ]; then
      _dzv="$(sed -n 's/^value=//p' "$_DZ_ORIG" 2>/dev/null | head -n 1)"
      if [ "$(sed -n 's/^had=//p' "$_DZ_ORIG" 2>/dev/null | head -n 1)" = 1 ] && [ -n "$_dzv" ]; then
        asb_set_put global device_idle_constants "$_dzv" || return 1
      else
        asb_set_del global device_idle_constants || return 1
      fi
      _dzr=restored
    else
      _dzr=kept
    fi
    rm -f "$_DZ_ASB" "$_DZ_ORIG" 2>/dev/null
    echo "$_dzr"
  elif [ -n "$_dzc" ] && _dz_is_own "$_dzc"; then
    asb_set_del global device_idle_constants && echo restored
  else
    rm -f "$_DZ_ORIG" 2>/dev/null
    echo none
  fi
}

if [ "$_smart_night" = 1 ]; then
  _c="$_DZ_AGGRESSIVE"
  if _dz_put "$_c"; then
    echo "doze: Smart night - faster deep idle inside the learned sleep window (AOD and exemptions untouched)"
  else
    echo "doze: this ROM refused the setting - Android's own timings still apply"
  fi
  exit 0
fi
if [ "$_lvl" = "stock" ] || [ -z "$_c" ]; then
  # The exemptions are their own record: a constants write the ROM refused still left
  # trimmed apps behind, and they came back only on uninstall.
  _dzr="$(_dz_release)"
  _doze_off_restore
  case "$_dzr" in
    restored) echo "doze: stock - the constants ASB set are gone, the earlier timings apply" ;;
    kept) echo "doze: stock - the constants were changed outside ASB since; left as they are" ;;
    none) echo "doze: stock (no constants had been set by ASB)" ;;
    *) echo "doze: stock - the constants could not be given back; trying again next time" ;;
  esac
  exit 0
fi

# Trimming the exemption list is its own opt-in: constants are timings and reversible on
# the next boot, but removing an app's exemption changes when that app can reach the
# network, and a user who put it there had a reason.
case "$(_cfg doze_trim_whitelist)" in
  1|on|true)
    case "$_lvl" in
      aggressive|night|extreme) asb_doze_trim_whitelist ;;
      *)                asb_doze_restore_whitelist ;;
    esac ;;
  *) asb_doze_restore_whitelist ;;
esac

if _dz_put "$_c"; then
  case "$_lvl" in
    moderate)   echo "doze: moderate - idle begins after 5 minutes of screen-off instead of 30" ;;
    aggressive) echo "doze: aggressive - idle after 2 minutes; background messages may arrive late" ;;
    night)      echo "doze: night - aggressive idle inside the sleep window only, stock during the day" ;;
    extreme)    echo "doze: extreme (experimental) - deep idle about a minute after screen-off once the phone lies still; messages may arrive late" ;;
  esac
else
  # Some ROMs guard this key. Say so rather than leaving the card looking applied - the
  # value not sticking is indistinguishable from success unless it is read back.
  echo "doze: this ROM refused the setting - Android's own timings still apply"
fi
exit 0
