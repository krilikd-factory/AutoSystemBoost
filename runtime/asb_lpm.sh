#!/system/bin/sh
# asb_lpm.sh - modem low-power mode, driven by what the device is actually doing.
#
# LPM was declared in features.conf, offered at install and printed on the action
# screen, and had no code behind it at all. This is that code.
#
# The idea is that a modem power policy should not be one setting.
# During an online match you want the data call hot and the radio in a connected state, because
# the cost of coming back up from idle is exactly the latency spike that loses the round.
#
# What this deliberately does NOT touch: preferred_network_mode. Dropping someone from
# 5G to LTE would save real power and is a favourite trick, but a restore that fails
# once leaves the user stuck on a slower network with no idea why. Not worth it.
#
# Modes: fast screen on, heavy/gaming - keep the data call up, short keepalive normal screen
# on, ordinary use - the profile's own values save screen off / idle - let the radio idle,
# stretch keepalives
#
# Everything is read once into a baseline before it is first changed, so turning the
# LPM feature off or uninstalling puts back what the user had.

# Settings wrapper: falls back to the content provider where the `settings` command
# cannot reach the service. On a OnePlus 15R every call returned "Failure calling
# service settings" while exiting 0, so writes looked successful and reads returned the
# error text as a value - this makes those calls work without changing any of them.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh"

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
MODE="${1:-normal}"
BASE="/data/adb/asb/lpm_baseline.conf"
STATE="/dev/.asb/lpm_mode"

# A WebUI change must refresh the policy in the CURRENT governor-selected mode. Calling
# normal unconditionally would wake the mobile data context during save/night and defeat
# standby policy, so `refresh` decodes the persisted mode and never invents one.
if [ "$MODE" = "refresh" ]; then
  _saved_mode="$(cat "$STATE" 2>/dev/null | cut -d'|' -f1)"
  case "$_saved_mode" in fast|normal|save|night) MODE="$_saved_mode" ;; *) MODE="normal" ;; esac
fi

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r'
}

_feat_on() {
  _fv="$(grep -E "^[[:space:]]*$1=" "$MODDIR/features.conf" 2>/dev/null \
         | head -1 | sed 's/#.*$//' | sed 's/.*=//' | tr -d ' \r')"
  [ "$_fv" = "1" ]
}

_sset() { settings put global "$1" "$2" >/dev/null 2>&1 || true; }
_sysc() { [ -w "/proc/sys/$(echo "$1" | tr . /)" ] && echo "$2" > "/proc/sys/$(echo "$1" | tr . /)" 2>/dev/null || true; }

# The power profile must not silently become an antenna/radio preference. The radio master is
# off by default, so a no-SIM device (or a user who simply wants stock telephony behaviour)
# cannot get mobile-data context or TCP keepalive changes merely by selecting Balanced/Smart.
_radio_policy_enabled() { [ "$(_cfg radio_policy_enable)" = "1" ]; }

_ASB_WAKEUP_STATE=/data/adb/asb/lpm_wakeup_prev
# Result of the last gate pass. On a CPH2745 the gate runs every night and matches ZERO
# nodes (no IPA/rmnet wakeup-class entries, no writable interface wakeup attrs), which in
# a field log is indistinguishable from "never ran". This file makes the difference
# visible: asbdiag and the day log can say "ran, nothing gateable" instead of guessing.
_ASB_GATE_RESULT=/data/adb/asb/lpm_gate_result
# Test hook: fixtures point this at a synthetic sysfs tree. Unset on a real device.
_SYSCLASS="${ASB_LPM_SYSCLASS:-/sys/class}"

# Never modify a wakeup node unless its original state has been durably recorded.
_lpm_gate_one() {
  _key="$1"; _path="$2"; _value="$3"
  if ! grep -Fxq -- "$_key=enabled" "$_ASB_WAKEUP_STATE" 2>/dev/null && ! grep -Fxq -- "$_key=disabled" "$_ASB_WAKEUP_STATE" 2>/dev/null; then
    printf '%s=%s\n' "$_key" "$_value" >> "$_ASB_WAKEUP_STATE" 2>/dev/null || return 1
    grep -Fxq -- "$_key=$_value" "$_ASB_WAKEUP_STATE" 2>/dev/null || return 1
  fi
  printf '%s\n' disabled > "$_path" 2>/dev/null || return 1
  [ "$(cat "$_path" 2>/dev/null)" = disabled ]
}

_lpm_wakeup_gate() {
  # $1 = "disabled" to gate, "enabled" to release
  _want="$1"
  [ -d "$_SYSCLASS/net" ] || return 0
  mkdir -p /data/adb/asb 2>/dev/null
  _g_ws=0
  _g_if=0
  _gate_failed=0
  # Wi-Fi as well as the modem path.
  #
  # The first version covered rmnet* only, because the capture that prompted it was all IPA
  # and rmnet_ctl. A later capture on another device shows the same modem traffic plus
  # "300 WLAN_CE_2" 76 times - the Wi-Fi copy engine resuming the SoC on its own. Gating one
  # radio and leaving the other is half a fix: that phone spent 62% of "sleep" awake.
  #
  # Same rule as before: this is a wakeup-timing change on the data path, not a power or
  # association change. Wi-Fi stays connected and calls are unaffected; a push that arrives
  # over Wi-Fi may wait for the next wake, which is the deal this tweak already states.
  # The IPA device itself, not only the interfaces it feeds.
  #
  # A kernel wake-source table shows where the night actually goes: rmnet_ctl 177 wakeups,
  # IPA_CLIENT_APPS_WAN_LOW_LAT_CONS 177, IPA_CLIENT_APPS_LAN_CONS 182 - about 500 in an
  # hour, holding the SoC for ~101 s, with mobile traffic near zero. Those are kernel
  # wakelocks held by the packet accelerator, and gating /sys/class/net/rmnet* does not
  # reach them: the interface is what carries traffic, the IPA device is what wakes up.
  #
  # There is no API to release a named kernel wakelock, so the only lever is the device's
  # own wakeup attribute - the same one already used for the interfaces, applied one level
  # down. Recorded and restored by the same loop, so a device that does not expose it, or
  # ignores the write, is left exactly as it was.
  # Find the wakeup node by the name the kernel reports, not by a guessed path.
  #
  # The previous version hard-coded /sys/devices/platform/soc/*ipa*/power/wakeup and
  # /sys/bus/platform/devices/*ipa*/power/wakeup. Neither exists on a CPH2745 - the user
  # checked, both globs came back empty - so the gate silently did nothing while the
  # night capture still showed 73 IPA wakeups. A path I invented is not evidence.
  #
  # /sys/class/wakeup is the canonical index: every wakeup source registers there with a
  # name file, whatever its device path. Matching on the name the wake_reason log itself
  # prints means the lookup follows the kernel rather than my model of it.
  for _wsdir in "$_SYSCLASS"/wakeup/wakeup*; do
    [ -d "$_wsdir" ] || continue
    _wsname="$(cat "$_wsdir/name" 2>/dev/null)"
    case "$_wsname" in
      # Ace 6 diag 18.12: the top aborter is "IPA_WS" (407x), which *ipa* never matched (case).
      *IPA_CLIENT*|*IPA_WS*|*ipa*|*rmnet_ctl*) : ;;
      *) continue ;;
    esac
    # The wakeup class entry is a symlink into the device; its power/wakeup is what the
    # runtime-PM interface actually honours.
    _ipa="$(readlink -f "$_wsdir/device/power/wakeup" 2>/dev/null)"
    [ -n "$_ipa" ] && [ -e "$_ipa" ] || continue
    _cur="$(cat "$_ipa" 2>/dev/null)"
    case "$_cur" in enabled|disabled) : ;; *) continue ;; esac
    _g_ws=$((_g_ws + 1))
    if [ "$_want" = disabled ]; then
      _lpm_gate_one "$_ipa" "$_ipa" "$_cur" || _gate_failed=1
    fi
  done

  for _if in "$_SYSCLASS"/net/rmnet* "$_SYSCLASS"/net/wlan*; do
    [ -e "$_if/device/power/wakeup" ] || continue
    _n="$(basename "$_if")"
    _cur="$(cat "$_if/device/power/wakeup" 2>/dev/null)"
    case "$_cur" in enabled|disabled) : ;; *) continue ;; esac
    _g_if=$((_g_if + 1))
    if [ "$_want" = disabled ]; then
      _lpm_gate_one "$_n" "$_if/device/power/wakeup" "$_cur" || _gate_failed=1
    fi
  done
  # "Ran and matched nothing" must be on disk, not only in my head: the day-log snapshot
  # has no other way to tell a no-op gate from a gate that never fired.
  # A pass in which a switch did not take is rolled back by the caller: the record says so.
  _g_res=ok; [ "$_gate_failed" = 0 ] || _g_res=failed
  printf 'ts=%s action=%s wakeup_nodes=%s net_ifaces=%s result=%s\n' \
    "$(date +%s 2>/dev/null)" "$1" "$_g_ws" "$_g_if" "$_g_res" > "$_ASB_GATE_RESULT" 2>/dev/null
  [ "$_gate_failed" = 0 ]
}

_lpm_wakeup_restore() {
  [ -f "$_ASB_WAKEUP_STATE" ] || return 0
  _restore_failed=0
  while IFS='=' read -r _n _v; do
    case "$_v" in enabled|disabled) : ;; *) _restore_failed=1; continue ;; esac
    case "$_n" in
      /*) _restore_path="$_n" ;;
      ''|*[!A-Za-z0-9_]*) _restore_failed=1; continue ;;
      *) _restore_path="$_SYSCLASS/net/$_n/device/power/wakeup" ;;
    esac
    if [ ! -e "$_restore_path" ] || ! printf '%s\n' "$_v" > "$_restore_path" 2>/dev/null ||
       [ "$(cat "$_restore_path" 2>/dev/null)" != "$_v" ]; then
      _restore_failed=1
    fi
  done < "$_ASB_WAKEUP_STATE"
  [ "$_restore_failed" = 0 ] || return 1
  rm -f "$_ASB_WAKEUP_STATE" 2>/dev/null
}


# Feature or explicit radio policy off: restore whatever we saved, once, then stay out of the way.
if ! _feat_on LPM || ! _radio_policy_enabled; then
  _wake_rc=0
  _lpm_wakeup_restore || _wake_rc=1
  if [ -f "$BASE" ]; then
    . "$BASE" 2>/dev/null
    [ -n "${BASE_MDAO:-}" ] && [ "$BASE_MDAO" != "null" ] && _sset mobile_data_always_on "$BASE_MDAO"
    for _entry in "tcp_keepalive_time:${BASE_KEEPIDLE:-}" "tcp_keepalive_intvl:${BASE_KEEPINTVL:-}" "tcp_keepalive_probes:${BASE_KEEPPROBES:-}"; do
      _key="${_entry%%:*}"; _value="${_entry#*:}"
      case "$_value" in ''|*[!0-9]*) continue ;; esac
      _sysc "net.ipv4.$_key" "$_value"
    done
    if [ "$_wake_rc" = 0 ]; then rm -f "$BASE" "$STATE" 2>/dev/null; fi
  fi
  [ "$_wake_rc" = 0 ] || exit 1
  exit 0
fi

# Baseline, captured once before the first change.
if [ ! -f "$BASE" ]; then
  mkdir -p /data/adb/asb 2>/dev/null
  {
    echo "BASE_MDAO=$(settings get global mobile_data_always_on 2>/dev/null)"
    echo "BASE_KEEPIDLE=$(cat /proc/sys/net/ipv4/tcp_keepalive_time 2>/dev/null)"
    # The probe pair too, because night mode changes it. Anything this script writes and
    # never records is a setting the user cannot get back - these two would otherwise
    # stay at their 3am values for the whole following day.
    echo "BASE_KEEPINTVL=$(cat /proc/sys/net/ipv4/tcp_keepalive_intvl 2>/dev/null)"
    echo "BASE_KEEPPROBES=$(cat /proc/sys/net/ipv4/tcp_keepalive_probes 2>/dev/null)"
  } > "$BASE" 2>/dev/null
fi
. "$BASE" 2>/dev/null
case "${BASE_KEEPIDLE:-}" in ''|*[!0-9]*) BASE_KEEPIDLE=300 ;; esac
case "${BASE_KEEPINTVL:-}" in ''|*[!0-9]*) BASE_KEEPINTVL=75 ;; esac
case "${BASE_KEEPPROBES:-}" in ''|*[!0-9]*) BASE_KEEPPROBES=9 ;; esac

# The profile owns the keepalive baseline; LPM scales it.
# A fixed "600 for sleep" would have been SHORTER than balanced's own 3600 and caused more
# radio wakeups overnight, not fewer, which is the exact opposite of what this mode is for.
_prof="$(cat /data/adb/asb/active_profile 2>/dev/null)"
[ -n "$_prof" ] || _prof="$(cat "$MODDIR/current_profile" 2>/dev/null)"
case "$_prof" in performance|battery) : ;; *) _prof="balanced" ;; esac
_ka="$(grep -E '^NET_TCP_KEEPIDLE=' "$MODDIR/profiles/${_prof}.sh" 2>/dev/null \
       | head -1 | sed 's/.*=//' | tr -d ' \r"')"
case "$_ka" in ''|*[!0-9]*) _ka="$BASE_KEEPIDLE" ;; esac

# Fast handover is deliberately limited to an awake/normal or fast LPM state.  The
# framework still decides when WiFi is unusable; we only avoid waiting for the modem's data
# context to wake after that decision.  The save/night cases below remain authoritative.
HANDOVER_FAST=0
HANDOVER_ACTIVE=0
# One ladder instead of three toggles that were never independent.
#
# net_handover_active already forced net_handover_fast on, and net_avoid_bad_wifi and
# net_wifi_leave_rssi answered the same question from a different angle: when to give
# up on a Wi-Fi link that is present but not working. Four switches for one decision
# meant a user could set contradictory combinations that the code then silently
# resolved on its own.
#
# net_wifi_leave expands here into the same variables the rest of the file uses, so
# nothing downstream changes:
#   off        - stock behaviour, Wi-Fi is released only when it drops
#   weak       - leave on a weak signal (-80 dBm)
#   unusable   - the above, plus leave a link that carries no traffic
#   aggressive - the above, plus hand over to mobile without waiting
case "$(_cfg net_wifi_leave)" in
  weak)       HANDOVER_FAST=1 ;;
  unusable)   HANDOVER_FAST=1 ;;
  aggressive) HANDOVER_ACTIVE=1; HANDOVER_FAST=1 ;;
esac
STATE_TAG="${MODE}|handover=${HANDOVER_FAST}|active=${HANDOVER_ACTIVE}"

# Re-apply when either LPM or the user-facing handover choice changed. Older state files
# contain only MODE, so the first run after an update safely refreshes them once.
if [ -r "$STATE" ] && [ "$(cat "$STATE" 2>/dev/null)" = "$STATE_TAG" ]; then
  # A ledger during night is expected while wakeups are gated. In other modes it
  # means a previous restore failed, so the next transition must retry it.
  if [ "$MODE" = night ] || [ ! -f "$_ASB_WAKEUP_STATE" ]; then exit 0; fi
fi


# ── modem-path wakeup gating ────────────────────────────────────────────────
#
# TCP keepalive is the top of the stack; these are the bottom. A night capture on an OP15
# shows what actually resumed the SoC over a full sleep:
#
#   x37  "Pending Wakeup Sources: IPA_CLIENT_APPS_WAN_LOW_LAT_CONS rmnet_ctl IPA_..._LAN_CONS"
#   x24  "IPA_CLIENT_APPS_WAN_LOW_LAT_CONS rmnet_ctl"
#   x21  "404 ipa"
#   x20  "Last active Wakeup Source: qrtr_ws_cmd"
#   x14  "264 hs_uart_wakeup"
#
# Over a hundred resumes from the packet accelerator and the modem control channel. Those
# have their own timers; stretching keepalive never reached them, which is why the night
# tweak helped less than it promised.
#
# WHAT THIS DOES NOT TOUCH: the modem itself, airplane mode, radio power, QMI, or the
# telephony wakeup path. Calls and SMS arrive over the modem's own channel and are not
# gated here. What is gated is the DATA path waking the application processor - so a push
# notification may land at the next wake instead of instantly, which is the deal the night
# tweak already offers for keepalive.
#
# Every interface touched is recorded with its previous value and restored on exit, because
# a device left with wakeup disabled after the module goes away is a phone that silently
# stops receiving overnight - the worst failure this file could produce.

_wake_rc=0
case "$MODE" in
  fast)
    _lpm_wakeup_restore || _wake_rc=1
    # Data call stays up: coming back from an idle RRC state is the latency spike that matters
    # in an online match, and it costs far more than the power saved.
    _sset mobile_data_always_on 1
    # Undo the night probe pair: leaving it set would carry a 3am setting into daytime.
    _sysc net.ipv4.tcp_keepalive_intvl "$BASE_KEEPINTVL"
    _sysc net.ipv4.tcp_keepalive_probes "$BASE_KEEPPROBES"
    _kaf=$((_ka / 4)); [ "$_kaf" -lt 120 ] && _kaf=120
    _sysc net.ipv4.tcp_keepalive_time "$_kaf"
    ;;
  night)
    if ! _lpm_wakeup_gate disabled; then
      _lpm_wakeup_restore || :
      exit 1
    fi
    # Inside the learner's own sleep window: the same idea as "save", taken further.
    #
    # save halves the radio's reasons to wake; night removes most of them. Keepalives go
    # to six times the profile value rather than two - at 3am a socket that checks in
    # every twelve minutes instead of every two costs nothing anyone will notice, and one
    # night capture showed the modem path waking the SoC about a thousand times.
    #
    # Deliberately NOT touched: airplane mode, the radio power state, or anything that
    # could stop a call arriving. Every change here is timing - the phone still rings,
    # high-priority push still lands, and the window came from the user's own nights.
    _sset mobile_data_always_on 0
    _kan=$((_ka * 6)); [ "$_kan" -gt 43200 ] && _kan=43200
    _sysc net.ipv4.tcp_keepalive_time "$_kan"
    # Fewer, later probes once a socket does go quiet: nine retries two seconds apart is
    # a burst of wakeups for a connection that is already idle.
    _sysc net.ipv4.tcp_keepalive_intvl 75
    _sysc net.ipv4.tcp_keepalive_probes 5
    ;;
  save)
    _lpm_wakeup_restore || _wake_rc=1
    # Screen off. Let the framework drop the always-on data call so the radio can sit
    # idle, and stretch keepalives so fewer sockets drag it back up - that traffic is
    # the biggest single modem drain overnight.
    _sset mobile_data_always_on 0
    # Undo the night probe pair: leaving it set would carry a 3am setting into daytime.
    _sysc net.ipv4.tcp_keepalive_intvl "$BASE_KEEPINTVL"
    _sysc net.ipv4.tcp_keepalive_probes "$BASE_KEEPPROBES"
    _kas=$((_ka * 2)); [ "$_kas" -gt 43200 ] && _kas=43200
    _sysc net.ipv4.tcp_keepalive_time "$_kas"
    ;;
  *)
    # Default/normal mode: the phone is in use, the data path must wake it.
    _lpm_wakeup_restore || _wake_rc=1
    MODE="normal"
    STATE_TAG="${MODE}|handover=${HANDOVER_FAST}|active=${HANDOVER_ACTIVE}"
    if [ "$HANDOVER_FAST" = "1" ]; then
      # Keep only the cellular context warm while Android is awake. This does not force a
      # route, toggle WiFi or change OEM signal/roam thresholds; it only removes the modem
      # wake-up delay once ConnectivityService itself leaves weak WiFi.
      _sset mobile_data_always_on 1
    else
      _sset mobile_data_always_on "${BASE_MDAO:-1}"
    fi
    # Hand keepalive straight back to the PROFILE. Restoring the boot-time baseline
    # here would quietly override whatever the active profile asked for the moment the
    # screen came on - the same shape of conflict the Smart tuner had with swappiness.
    _sysc net.ipv4.tcp_keepalive_intvl "$BASE_KEEPINTVL"
    _sysc net.ipv4.tcp_keepalive_probes "$BASE_KEEPPROBES"
    _sysc net.ipv4.tcp_keepalive_time "$_ka"
    ;;
esac

[ "$_wake_rc" = 0 ] || exit 1
mkdir -p /dev/.asb 2>/dev/null
echo "$STATE_TAG" > "$STATE" 2>/dev/null
exit 0
