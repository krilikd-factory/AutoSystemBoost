#!/system/bin/sh
# Prefer LTE while the screen is off.  Opt-in (net_screen_off_lte=1), default OFF.
#
# Why: captures show this phone on LTE + 5G NSA most of the time (4 of 6 snapshots), and
# the costly screen-off case is listening to a stream - 47 MiB in 11 minutes with the
# display dark. NSA runs two radios at once; a screen-off audio stream needs nowhere near
# what an LTE link alone carries. Dropping the NR leg while nobody is looking is the
# saving.
#
# Why opt-in and careful: this changes the modem's allowed network types, and the switch
# re-registers the data connection. Done at the wrong moment it can drop a call or stall
# a download for a few seconds. So:
#   - only after the screen has been off for DELAY seconds (brief glances never trigger),
#     and only while mobile data is actually moving (fix122) - an idle phone keeps 5G;
#   - settled and re-checked against the power manager right before the switch (fix122);
#   - never during a call;
#   - only the default-data SIM, only if NR is currently allowed;
#   - the exact previous mask is saved and put back on screen-on, on toggle-off, at boot
#     and on uninstall - the allowed-types setting survives a reboot, so a phone restarted
#     while this was applied would otherwise stay off 5G for good;
#   - every write is read back. If the readback does not show the expected result the
#     original is restored and the device is marked unsupported, after which this does
#     nothing until the marker is removed.
#
# Uses the platform's own interface, `cmd phone set/get-allowed-network-types-for-users`,
# the same one the Settings 5G switch drives. No properties, no modem files.
#
# Second mode, net_lte_light (fix114): "5G only when it is needed" with the screen ON.
#   An OP15 capture (24817) spent 80 min on BT audio + feeds with the screen on at 12 %/h,
#   moving 512 MiB over mobile data - about 0.9 Mbit/s on average - on LTE + 5G NSA. NSA
#   keeps the LTE anchor AND the NR leg up for that trickle, and its tail timers keep both
#   awake between bursts. A watcher samples the mobile interfaces every 30 s while the
#   screen is on: after 3 minutes under 4 Mbit/s it drops the NR leg (same save/verify/
#   restore path as the screen-off mode, recorded as reason "light"); any 30 s window over
#   12 Mbit/s gives 5G back at once and holds it for 10 minutes. Never during a call,
#   tethering, a game in front, or on Wi-Fi. Opt-in, off by default.
#
# fix131 - a download is not light traffic, on either side of the screen.
#   An OP15 evening (capture 25429) spent 4368 s, 1284 s, 4345 s and 5432 s on LTE with the
#   screen on, and its owner reported slow downloads over mobile data. The give-back asked
#   for one 30 s window ABOVE 12 Mbit/s - measured on LTE, which on that cell tops out near
#   12-15 Mbit/s: a 17-minute download at 2-7 Mbit/s never got 5G back, and every give-back
#   in the log sits at 12.3-14.5 Mbit/s, just over the line. Now:
#     - while LTE is held for light traffic the watcher samples every 10 s, and two windows in
#       a row at 3 Mbit/s or more (sustained demand) give 5G back, as one window over
#       12 Mbit/s still does;
#     - the drop to LTE needs traffic under 2 Mbit/s (was 4), so the two marks no longer
#       overlap - between 2 and 3 Mbit/s the link stays where it is;
#     - screen off: a window at 3 Mbit/s or more is a transfer, not a stream - LTE is not
#       chosen then, and if LTE is already held the watcher stays on and gives 5G back
#       (the same evening switched to LTE in the middle of a 5-9 Mbit/s download at 21:59).
#       A give-back holds 5G for 10 minutes so a bursty transfer cannot flap the modem.
#
# Commands: arm | apply | restore | screen_on | status | nr

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
# `settings` through the fallback wrapper: on some OnePlus builds the cmd bridge answers
# "Failure calling service settings: Failed transaction" while exiting 0, and a script run
# as its own process does not inherit the wrapper from service.sh.
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
# Overridable only so the uninstaller can run a deferred restore from a staged copy after
# /data/adb/asb is gone (see uninstall.sh). Normal callers never set it.
STATE_DIR="${ASB_LTE_STATE_DIR:-/data/adb/asb}"
SAVE="$STATE_DIR/lte_screenoff.saved"          # subid|decimal_mask
PIDF="$STATE_DIR/lte_screenoff.pid"
UNSUP="$STATE_DIR/lte_screenoff.unsupported"
LOGF="$STATE_DIR/lte_screenoff.log"
# applies|restores|seconds_on_lte - what an A/B needs: how often it engaged and for how long.
STATS="$STATE_DIR/lte_screenoff.stats"
SINCE="$STATE_DIR/lte_screenoff.since"
DELAY="${ASB_LTE_DELAY_S:-90}"
RETRYF="$STATE_DIR/lte_screenoff.retry"
# fix122: an apply needs mobile data to save (KiB per DELAY seconds of wall time), and waits
# SETTLE_S before switching so a timer that fires as the phone wakes cannot apply under the
# user's thumb. QUIETF counts the screen-off windows that kept 5G because nothing moved.
OFF_MIN_KIB="${ASB_LTE_OFF_MIN_KIB:-512}"
SETTLE_S="${ASB_LTE_SETTLE_S:-3}"
QUIETF="$STATE_DIR/lte_screenoff.quiet"
RETRY_S="${ASB_LTE_RETRY_S:-300}"
RETRY_MAX=24
NR_BIT=524288                                   # 1 << (NETWORK_TYPE_NR - 1)
LPIDF="$STATE_DIR/lte_light.pid"                 # light-traffic watcher (screen on)
LHOLD="$STATE_DIR/lte_light.hold"               # epoch before which light must not re-apply
LCFGST="$STATE_DIR/lte_light.cfgstamp"          # when the watcher last read its switch; .m = the config's time then
LIGHT_LOW_KBPS="${ASB_LTE_LIGHT_LOW_KBPS:-2000}"     # drop to LTE below this (fix131: was 4000)
LIGHT_BUSY_KBPS="${ASB_LTE_LIGHT_BUSY_KBPS:-3000}"   # sustained demand on LTE: 5G back
LIGHT_BUSY_TICKS="${ASB_LTE_LIGHT_BUSY_TICKS:-4}"
LIGHT_BUSY_SPAN="${ASB_LTE_LIGHT_BUSY_SPAN:-6}"
[ "$LIGHT_BUSY_SPAN" -lt "$LIGHT_BUSY_TICKS" ] 2>/dev/null && LIGHT_BUSY_SPAN="$LIGHT_BUSY_TICKS"
LIGHT_HIGH_KBPS="${ASB_LTE_LIGHT_HIGH_KBPS:-12000}"
LIGHT_HIGH_TICKS="${ASB_LTE_LIGHT_HIGH_TICKS:-2}"
LIGHT_TICK_S="${ASB_LTE_LIGHT_TICK_S:-30}"
# Faster sampling while LTE is held for light traffic: a download has to be noticed in
# seconds, not minutes. Never slower than the normal tick (tests shorten that one).
LIGHT_TICK_LTE_S="${ASB_LTE_LIGHT_TICK_LTE_S:-10}"
[ "$LIGHT_TICK_LTE_S" -gt "$LIGHT_TICK_S" ] 2>/dev/null && LIGHT_TICK_LTE_S="$LIGHT_TICK_S"
# No 5G here (14.12 Bugs: a region without 5G, no 5G item in the phone's settings): the watcher
# had nothing to switch, yet Smart's lab kept testing "5G only when needed" with two identical
# arms and never finished. NONR stops the watcher: "mask" when the SIM does not allow 5G,
# "never <epoch>" after NONR_CHECKS looks with 5G allowed on mobile data never saw an NR cell.
NONR="$STATE_DIR/lte_light.nonr"
# "seen <epoch> <misses>" once a look found an NR leg, before that the number of looks without
# one. A "seen" is not for good: a phone taken to a place without 5G, or a carrier that dropped
# it, would keep Smart comparing two identical radios for ever. After NR_SEEN_S looks are taken
# again; a leg renews the time, NONR_CHECKS looks in a row without one end in "never" as usual.
# The word stays in the file meanwhile, so nothing changes until that is known. A "seen" from an
# older build carries no time and is looked at again at the next chance.
NRF="$STATE_DIR/lte_light.nr"
NR_SEEN_S="${ASB_LTE_NR_SEEN_S:-1209600}"         # two weeks
NONR_CHECKS="${ASB_LTE_NONR_CHECKS:-12}"
# test15: one look per 20 min by a stored time. The count used to live in the loop, which starts
# again at every screen-on, so each unlock on mobile data took a look within a minute and twelve
# unlocks wrote "never" for a week.
NR_LOOK_S="${ASB_LTE_NR_LOOK_S:-1200}"
NRLOOK="$STATE_DIR/lte_light.nr.look"             # when the last look was taken
# What counts as 5G changed with test15 (an attached leg only, see _nr_absent): a "never" reached
# under older rules is looked at again once. The marker holds the rules the verdict was made by.
NR_RULES=2
NRVER="$STATE_DIR/lte_light.nrver"
NONR_RETRY_S="${ASB_LTE_NONR_RETRY_S:-604800}"      # "never" is looked at again after a week
LIGHT_LOW_TICKS="${ASB_LTE_LIGHT_LOW_TICKS:-6}"
LIGHT_HOLD_S="${ASB_LTE_LIGHT_HOLD_S:-600}"
LIGHT_HOLD_MAX_S="${ASB_LTE_LIGHT_HOLD_MAX_S:-2400}"
LIGHT_FLAP_S="${ASB_LTE_LIGHT_FLAP_S:-300}"
LHOLDN="$STATE_DIR/lte_light.holdlen"
LABF="${ASB_LTE_LAB_FILE:-/dev/.asb/lab_radio}"
UPTIMEF="${ASB_LTE_UPTIME_FILE:-/proc/uptime}"
# Screen off: a window at this rate is a transfer (a download, an update, a backup), which
# finishes sooner on 5G - not the stream this mode is for (fix131).
OFF_BULK_KBPS="${ASB_LTE_OFF_BULK_KBPS:-3000}"
OFF_BULK_HOLD_S="${ASB_LTE_OFF_BULK_HOLD_S:-600}"
# Screen off: how many windows with data LTE waits for. A stay the user ended within
# OFF_FLAP_S cost two network-type changes and saved next to nothing, so it doubles the
# count, as LIGHT_FLAP_S does for the hold of the light mode; a longer stay halves it, and
# one of OFF_CALM_S clears it. No file = one window.
OFF_FLAP_S="${ASB_LTE_OFF_FLAP_S:-120}"
OFF_CALM_S="${ASB_LTE_OFF_CALM_S:-600}"
OFF_NEED_MAX="${ASB_LTE_OFF_NEED_MAX:-8}"
OFFNEED="$STATE_DIR/lte_screenoff.offneed"

mkdir -p "$STATE_DIR" 2>/dev/null

# Two lines per screen cycle is a few hundred a day, forever. Keep the tail only.
_stats_add() {   # <applies> <restores> <seconds>
  _sa=0; _sr=0; _ss=0
  [ -f "$STATS" ] && IFS='|' read -r _sa _sr _ss < "$STATS"
  case "$_sa$_sr$_ss" in *[!0-9]*|'') _sa=0; _sr=0; _ss=0 ;; esac
  printf '%s|%s|%s\n' $((_sa + $1)) $((_sr + $2)) $((_ss + $3)) > "$STATS" 2>/dev/null
}
_log() {
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S')" "$*" >> "$LOGF" 2>/dev/null
  _ls="$(wc -c < "$LOGF" 2>/dev/null)"
  if [ "${_ls:-0}" -gt 65536 ] 2>/dev/null; then
    tail -n 300 "$LOGF" > "$LOGF.tmp" 2>/dev/null && mv -f "$LOGF.tmp" "$LOGF" 2>/dev/null
  fi
}
# Evolution plan E5: the night experiment's value while the screen is off (smart_dynamic_tune.sh
# writes it at screen-off inside the night's window and removes it at screen-on).
_cfg() {
  # V67-test7: the watcher asks this every tick; grep alone, the rest in the shell.
  _ov=""; _of="${ASB_EVN_CFG:-/dev/.asb/evo_night_cfg}"
  [ -s "$_of" ] && _ov="$(grep -m1 "^$1=" "$_of" 2>/dev/null)" && _cfg_out "$_ov" && return 0
  _cfg_out "$(grep -m1 "^$1=" "$MODDIR/config/governor.conf" 2>/dev/null)"
  return 0
}
_LCR="$(printf '\r')"
_cfg_out() {   # $1 = a key=value line; 1 = nothing to print
  case "$1" in *=*) _ov="${1#*=}" ;; *) return 1 ;; esac
  while :; do case "$_ov" in *" "*) _ov="${_ov%% *}${_ov#* }" ;; *"$_LCR"*) _ov="${_ov%%"$_LCR"*}${_ov#*"$_LCR"}" ;; *) break ;; esac; done
  [ -n "$_ov" ] || return 1
  echo "$_ov"
}
# The governor's screen= line, read by the shell itself: 0, 1 or empty.
_state_screen() {
  _sst=""
  [ -r "${ASB_STATE_FILE:-/dev/.asb/state}" ] || return 0
  while IFS= read -r _ssl || [ -n "$_ssl" ]; do
    case "$_ssl" in screen=*) _sst="${_ssl#screen=}"; break ;; esac
  done < "${ASB_STATE_FILE:-/dev/.asb/state}"
}

_cmd_phone() {
  if command -v cmd >/dev/null 2>&1; then cmd phone "$@"
  elif [ -x /system/bin/cmd ]; then /system/bin/cmd phone "$@"
  else return 1; fi
}

# The SLOT of the SIM that carries data, or "d" for the platform default.
#
# `cmd phone ... -s N` takes a SIM slot index (0, 1), not a subscription id - the shell
# command maps the slot to its subscription itself. The first version passed the data
# subscription id from multi_sim_data_call (1, 2, ... on most phones), which addresses the
# wrong slot or an empty one; the readback then failed and the feature marked itself
# "unsupported" on a ROM that supports it fine.
#
# The slot comes from the subscription service's own dump, which prints each active
# subscription with its id and simSlotIndex. When that cannot be read, "d" leaves -s off
# and the command uses the default subscription - right on every single-SIM phone.
_data_slot() {
  _s="$(settings get global multi_sim_data_call 2>/dev/null | tr -dc '0-9-')"
  case "$_s" in ''|-*) return 1 ;; esac
  _sl="$(dumpsys isub 2>/dev/null | tr -d '\r' \
         | grep -E "(^|[^A-Za-z])id=${_s}([^0-9]|$)" | grep -m1 -oE 'simSlotIndex=[0-9]+' | cut -d= -f2)"
  case "$_sl" in ''|*[!0-9]*) _sl=d ;; esac
  printf '%s' "$_sl"
}

# What the SIM of a record's slot says: "loaded", "waits" (PIN, PUK, not read yet) or "other"
# (absent, an error, a ROM that prints nothing). gsm.sim.state has one field per slot, so the
# record's own field is the one that counts; for "d" - no slot known - every field must be
# loaded or absent. A SIM the user has switched off reads NOT_READY for good, so that word
# means "not read yet" in the first quarter of an hour after the start only.
_sim_of() {   # $1 = slot or d
  _so="$(getprop gsm.sim.state 2>/dev/null | tr -d ' \r')"
  [ -n "$_so" ] || { echo other; return 0; }
  if [ "$1" = d ]; then
    _sf=LOADED
    case ",$_so," in
      *,PIN_REQUIRED,*|*,PUK_REQUIRED,*) _sf=PIN_REQUIRED ;;
      *,NOT_READY,*|*,UNKNOWN,*|*,,*) _sf=NOT_READY ;;
      *,LOADED,*) : ;;
      *) _sf=ABSENT ;;
    esac
  else
    _sf="$(printf '%s' "$_so" | cut -d, -f$(( $1 + 1 )))"
  fi
  case "$_sf" in
    LOADED) echo loaded ;;
    PIN_REQUIRED|PUK_REQUIRED) echo waits ;;
    NOT_READY|UNKNOWN|'')
      _su="$(cut -d. -f1 "$UPTIMEF" 2>/dev/null)"
      case "$_su" in ''|*[!0-9]*) _su=0 ;; esac
      if [ "$_su" -lt 900 ]; then echo waits; else echo other; fi ;;
    *) echo other ;;
  esac
}

# Slot argument for cmd phone: none for "d".
_slot_args() { [ "$1" = "d" ] || printf -- '-s %s' "$1"; }

# Type name -> bit, AOSP TelephonyManager.NETWORK_TYPE_* (bit = 1 << (id-1)).
#
# The shell prints TelephonyManager.getNetworkTypeName(), and several of those names have
# spaces and lower case in them - "CDMA - EvDo rev. 0", "iDEN", "HSPA+". The name arrives
# here upper-cased with spaces removed, so both spellings are listed. An unknown name still
# fails: rebuilding a mask with a guessed bit could take away a network on restore.
_name_bit() {
  case "$1" in
    GPRS) echo 1 ;; EDGE) echo 2 ;; UMTS) echo 4 ;; CDMA) echo 8 ;;
    EVDO_0|CDMA-EVDOREV.0) echo 16 ;; EVDO_A|CDMA-EVDOREV.A) echo 32 ;;
    1XRTT|CDMA-1XRTT) echo 64 ;; HSDPA) echo 128 ;;
    HSUPA) echo 256 ;; HSPA) echo 512 ;; IDEN) echo 1024 ;; EVDO_B|CDMA-EVDOREV.B) echo 2048 ;;
    LTE) echo 4096 ;; EHRPD|CDMA-EHRPD) echo 8192 ;; HSPAP|HSPA+) echo 16384 ;; GSM) echo 32768 ;;
    TD_SCDMA|TD-SCDMA) echo 65536 ;; IWLAN) echo 131072 ;; LTE_CA|LTE-CA) echo 262144 ;; NR) echo 524288 ;;
    UNKNOWN) echo 0 ;;
    *) echo -1 ;;
  esac
}

# Read the allowed mask as a decimal number. Accepts the three shapes ROMs print:
# a "GSM|LTE|NR" name list, a binary string, or a plain decimal. Anything else fails.
_get_mask() {
  # shellcheck disable=SC2046
  _o="$(_cmd_phone get-allowed-network-types-for-users $(_slot_args "$1") 2>/dev/null | tr -d '\r' | tail -n 1)"
  _o="$(printf '%s' "$_o" | sed 's/^[^:]*: *//; s/ //g' | tr '[:lower:]' '[:upper:]')"
  case "$_o" in
    '') return 1 ;;
    *[!01]*) : ;;
    *) # Base-2 by hand: "$((2#...))" exists in mksh but is a parse error elsewhere, and
       # an arithmetic error can abort the whole script mid-change.
       _v=0; _r="$_o"
       while [ -n "$_r" ]; do _c="${_r%"${_r#?}"}"; _r="${_r#?}"; _v=$(( _v * 2 + _c )); done
       printf '%s' "$_v"; return 0 ;;
  esac
  case "$_o" in
    *[!0-9]*) : ;;
    *) printf '%s' "$_o"; return 0 ;;
  esac
  _v=0
  _old_ifs="$IFS"; IFS='|'
  for _n in $_o; do
    _b="$(_name_bit "$_n")"
    [ "$_b" = "-1" ] && { IFS="$_old_ifs"; return 1; }
    _v=$(( _v | _b ))
  done
  IFS="$_old_ifs"
  [ "$_v" -gt 0 ] || return 1
  printf '%s' "$_v"
}

_to_binary() {
  _n="$1"; _b=""
  [ "$_n" -eq 0 ] && { printf '0'; return; }
  while [ "$_n" -gt 0 ]; do _b="$(( _n % 2 ))$_b"; _n=$(( _n / 2 )); done
  printf '%s' "$_b"
}

# shellcheck disable=SC2046
_set_mask() { _cmd_phone set-allowed-network-types-for-users $(_slot_args "$1") "$(_to_binary "$2")" >/dev/null 2>&1; }

# The governor's state file first (cheap). If it still says "on", ask the power manager
# before giving up: older governors only refreshed the file when they wrote caps, so 90 s
# after a screen-off it could still read screen=1 and the apply silently never happened.
_screen_off_now() {
  # Android's own display state first (fix122): ON there is ON, whatever the governor's file
  # still says - at a wake the file lags the display by up to a tick.
  [ "$(getprop debug.tracing.screen_state 2>/dev/null)" = "2" ] && return 1
  _st="$(grep -m1 '^screen=' "${ASB_STATE_FILE:-/dev/.asb/state}" 2>/dev/null | cut -d= -f2)"
  [ "$_st" = "0" ] && return 0
  _wk="$(dumpsys power 2>/dev/null | grep -m1 -oE 'mWakefulness=[A-Za-z]+' | cut -d= -f2)"
  case "$_wk" in Asleep|Dozing) return 0 ;; esac
  return 1
}

# The check made right before the switch (fix122): the power manager and the display state,
# not the governor's file. The power manager turns Awake at the button press, before the
# panel and before the governor notices; the file is only the last resort.
_screen_off_strict() {
  _ds="$(getprop debug.tracing.screen_state 2>/dev/null)"
  [ "$_ds" = "2" ] && return 1
  _wk="$(dumpsys power 2>/dev/null | grep -m1 -oE 'mWakefulness=[A-Za-z]+' | cut -d= -f2)"
  case "$_wk" in Asleep|Dozing) return 0 ;; Awake|Dreaming) return 1 ;; esac
  case "$_ds" in 1|3|4) return 0 ;; esac
  [ "$(grep -m1 '^screen=' "${ASB_STATE_FILE:-/dev/.asb/state}" 2>/dev/null | cut -d= -f2)" = "0" ]
}

# Any SIM in a call counts. The registry prints one mCallState per phone; taking only the
# first line checked SIM 1 alone, so a call on the second SIM was invisible here.
_in_call() {
  dumpsys telephony.registry 2>/dev/null | grep -oE 'mCallState=[0-9]+' | grep -qv '=0$'
}

# Hotspot / USB / Bluetooth tethering: the phone is someone else's uplink, and with the
# screen off that is the normal way to use it. Dropping 5G there slows every client on the
# hotspot for the length of the session - the opposite of a saving nobody can see.
_tethering() {
  for _ti in /sys/class/net/*; do
    _tn="${_ti##*/}"
    case "$_tn" in
      ap[0-9]*|swlan[0-9]*|softap[0-9]*|rndis[0-9]*|ncm[0-9]*|usb[0-9]*|bt-pan|bnep[0-9]*) : ;;
      *) continue ;;
    esac
    [ "$(cat "$_ti/operstate" 2>/dev/null)" = "up" ] && return 0
  done
  return 1
}

# Why the mask was changed: "off" (screen-off mode) or "light" (light traffic, screen on).
# Old two-field records are screen-off ones.
_saved_reason() { _sr_read; echo "${_SR:-off}"; }
# The same answer left in _SR (empty without a record), and "is it a light record" on top of it.
# The watcher asks three times a tick while it holds LTE, and through $(_saved_reason) each of
# those was a forked shell. Read anew at every call, so no apply or restore can leave it stale.
_sr_read() {
  _SR=""
  [ -f "$SAVE" ] || return 0
  IFS='|' read -r _x1 _x2 _SR < "$SAVE" 2>/dev/null
  case "$_SR" in *" "*|*"$_LCR"*) _SR="$(printf '%s' "$_SR" | tr -d ' \r')" ;; esac
  _SR="${_SR:-off}"
}
_saved_light() { _sr_read; [ "$_SR" = light ]; }
# Smart's lab is in a block with 5G allowed: the watcher keeps away. Read by the shell itself.
_lab_nr() {
  _lab=""
  [ -r "$LABF" ] && read -r _lab < "$LABF" 2>/dev/null
  [ "$_lab" = nr ]
}

# KiB moved over the mobile data interfaces so far (rx + tx, every rmnet_data* - and every
# ccmni*, MediaTek's name for the same thing (fix122): with rmnet only, a Dimensity phone
# read 0 kbit/s forever, so the light mode dropped 5G under any download and never gave it
# back).
# V67-test14: one awk over the counter files instead of a subshell and a cat per interface.
# V67: no process at all. A Qualcomm phone lists a dozen and more rmnet_data* links, and the
# light-traffic watcher reads this every 10 s while it holds LTE - still 16 s of CPU an hour on an
# OP15. The byte counters pass 2^31 within a day and mksh arithmetic is 32-bit, so each is split at
# the million: H million bytes are H * 15625 / 16 KiB, exact and in range up to 2 TB.
_rmnet_read() {   # -> $_rk, KiB
  _rh=0; _rlo=0
  for _ri in "${ASB_NET_SYS:-/sys/class/net}"/rmnet_data* "${ASB_NET_SYS:-/sys/class/net}"/ccmni*; do
    [ -r "$_ri/statistics/rx_bytes" ] && [ -r "$_ri/statistics/tx_bytes" ] || continue
    for _rf in rx_bytes tx_bytes; do
      _rv=""; { IFS= read -r _rv < "$_ri/statistics/$_rf"; } 2>/dev/null
      case "$_rv" in ''|*[!0-9]*) continue ;; esac
      case "$_rv" in
        ???????*) _rm="${_rv%??????}"; _rh=$(( _rh + _rm )); _rlo=$(( _rlo + 1${_rv#"$_rm"} - 1000000 )) ;;
        *) _rlo=$(( _rlo + _rv )) ;;
      esac
    done
  done
  _rh=$(( _rh + _rlo / 1000000 )); _rlo=$(( _rlo % 1000000 ))
  _rk=$(( _rh / 16 * 15625 + ( _rh % 16 * 1000000 + _rlo ) / 1024 ))
}
_rmnet_kib() { _rmnet_read; printf '%s' "$_rk"; }
# Whether there is any mobile data interface to count at all.
_mobile_counters() {
  for _ri in "${ASB_NET_SYS:-/sys/class/net}"/rmnet_data* "${ASB_NET_SYS:-/sys/class/net}"/ccmni*; do
    [ -r "$_ri/statistics/rx_bytes" ] && return 0
  done
  return 1
}

# Android's own ip(8): the root manager's BusyBox applet does not know "table all".
_IPB=""
for _ipb in /system/bin/ip /system/xbin/ip /vendor/bin/ip; do
  [ -x "$_ipb" ] && { _IPB="$_ipb"; break; }
done
[ -n "$_IPB" ] || _IPB=ip

# Default route over mobile data (not Wi-Fi, not a VPN on Wi-Fi).
_on_mobile() {
  _dev=""; _rg="$("$_IPB" route get 1.1.1.1 2>/dev/null)"
  case "$_rg" in *" dev "*) _dev="${_rg#* dev }"; _dev="${_dev%%[!a-z0-9_.-]*}" ;; esac
  # v4-rmnet*: 464XLAT on an IPv6-only mobile network - the IPv4 route is the CLAT interface
  # on top of rmnet (fix119; it read as "not mobile" and the light mode never engaged).
  case "$_dev" in rmnet*|ccmni*|v4-rmnet*|v4-ccmni*) return 0 ;; esac
  # A VPN tunnel on top: look at what the tunnel itself rides on (fix119). Android keeps
  # each network's default route in its own table and the main table has none, so the old
  # plain "ip route" look never matched: for VPN users the mode was dead. Every table, then:
  # mobile underneath when a cellular default exists and a Wi-Fi one does not.
  case "$_dev" in tun*|wg*|ppp*|ipsec*)
    # netd's rule for unmarked local traffic with no uid range names the system default
    # network's table (fix148) - the one the tunnel rides on. A Wi-Fi that is connected but
    # not the default (no internet, mobile preferred) keeps a default route in its own table,
    # which the table scan below took for "on Wi-Fi".
    _sysdef="$("$_IPB" rule show 2>/dev/null | awk '$0 ~ "fwmark 0x0/0xffff iif lo .*lookup " && !/uidrange/ {
      sub(/.* lookup /, ""); print $1; exit }')"
    case "$_sysdef" in
      rmnet*|ccmni*|v4-rmnet*|v4-ccmni*) return 0 ;;
      wlan*) return 1 ;;
    esac
    _defs="$("$_IPB" route show table all 2>/dev/null | grep '^default')"
    printf '%s\n' "$_defs" | grep -q ' dev wlan' && return 1
    printf '%s\n' "$_defs" | grep -qE ' dev (rmnet|ccmni|v4-rmnet|v4-ccmni)' && return 0 ;;
  esac
  return 1
}

# A game in front: latency matters more than the radio there.
_game_front() {
  _h="$(grep -m1 '^smart_app_hint=' "${ASB_STATE_FILE:-/dev/.asb/state}" 2>/dev/null | cut -d= -f2)"
  case "$_h" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_h" -ge 4 ]
}

# One-time repair for phones hit by the dropped-record bug above: the log says a restore
# dropped its record, so NR may still be missing now. Give it back once, only if it is in
# fact missing, then never again - a user who turns 5G off later keeps that choice.
do_repair_dropped() {
  [ -f "$STATE_DIR/lte_screenoff.repaired" ] && return 0
  grep -q 'restore: bad save file dropped' "$LOGF" 2>/dev/null || { true > "$STATE_DIR/lte_screenoff.repaired"; return 0; }
  _rs="$(_data_slot)" || _rs=d
  _rc="$(_get_mask "$_rs")" || return 0
  if [ $(( _rc & NR_BIT )) -eq 0 ]; then
    _set_mask "$_rs" $(( _rc | NR_BIT ))
    _rn="$(_get_mask "$_rs")"
    if [ -n "$_rn" ] && [ $(( _rn & NR_BIT )) -ne 0 ]; then
      _log "repair: 5G given back (a previous restore had dropped its record; mask $_rc -> $_rn)"
    else
      _log "repair: could not give 5G back (readback ${_rn:-none}) - will try at the next screen-on"
      return 0
    fi
  fi
  true > "$STATE_DIR/lte_screenoff.repaired"
}

# The windows with data a screen-off switch waits for, in _on (1 without a readable file).
_offneed_read() {
  _on=""
  [ -r "$OFFNEED" ] && read -r _on < "$OFFNEED" 2>/dev/null
  case "$_on" in [1-9]|[1-9][0-9]) : ;; *) _on=1 ;; esac
}
# A screen-off stay of $1 seconds was ended by the screen: short ones make the next wait longer.
_offneed_note() {
  _offneed_read
  if [ "$1" -lt "$OFF_FLAP_S" ]; then
    _on=$(( _on * 2 )); [ "$_on" -gt "$OFF_NEED_MAX" ] && _on="$OFF_NEED_MAX"
    _log "off: LTE lasted ${1}s - the next screen-off switch waits for ${_on} windows with data"
  elif [ "$1" -ge "$OFF_CALM_S" ]; then _on=1
  else _on=$(( _on / 2 ))
  fi
  if [ "$_on" -gt 1 ]; then echo "$_on" > "$OFFNEED" 2>/dev/null; else rm -f "$OFFNEED" 2>/dev/null; fi
}

do_restore() {   # $1 = screen when the screen coming on is what ended the stay
  [ -f "$SAVE" ] || { do_repair_dropped; return 0; }
  # IFS-split, not a parameter-expansion split on "|". Every restore on the OP15 logged "bad save file dropped"
  # right after an apply that wrote a well-formed "0|916479" - four in a row across three
  # days - and since the drop also deleted the file, 5G was never given back: the modem
  # stayed on LTE with the screen on, and after a reboot too, the setting being persistent.
  # The parameter-expansion split is the only part of this that depends on the shell's
  # pattern dialect (a bare | inside the pattern), and the identical record parses fine
  # through read.
  _sub=""; _orig=""; _rsn=""
  # Third field (fix114): the reason, "off" or "light". Reading two fields put
  # "916479|light" into _orig and the record read as corrupt.
  IFS='|' read -r _sub _orig _rsn < "$SAVE" 2>/dev/null
  _sub="$(printf '%s' "$_sub" | tr -d ' \r')"; _orig="$(printf '%s' "$_orig" | tr -d ' \r')"
  _bad=0
  case "$_sub" in d|[0-9]|[0-9][0-9]) : ;; *) _bad=1 ;; esac
  # A SIM that still waits for its PIN, or is not read yet, answers with telephony's default
  # mask, which is what a typical record holds: the read-back would match while nothing had
  # been written, the record would go, and the SIM's own LTE-only mask would stay in force
  # with nothing left to give 5G back. The record waits; every screen-on tries again.
  if [ "$_bad" = 0 ] && [ "$(_sim_of "$_sub")" = waits ]; then
    _log "restore: the SIM of slot $_sub is not ready yet - record kept, will retry"
    return 0
  fi
  case "$_orig" in ''|*[!0-9]*) _bad=1 ;; esac
  if [ "$_bad" = 1 ]; then
    # Never just drop it: the one thing apply ever removed is the NR bit, so give that
    # back on whatever the modem holds now. Only then is the record gone.
    _fs="$_sub"; case "$_fs" in d|[0-9]|[0-9][0-9]) : ;; *) _fs="$(_data_slot)" || _fs=d ;; esac
    # Issue #29: the record went even when the mask could not be read or the write did not
    # read back, and 5G then stayed off with nothing left to give it back. It goes only once
    # NR is seen allowed.
    _cur="$(_get_mask "$_fs")"
    if [ -z "$_cur" ]; then
      _log "restore: unreadable save, and the mask cannot be read now - record kept, will retry"
      return 0
    fi
    if [ $(( _cur & NR_BIT )) -eq 0 ]; then
      _set_mask "$_fs" $(( _cur | NR_BIT ))
      _rn="$(_get_mask "$_fs")"
      if [ -z "$_rn" ] || [ $(( _rn & NR_BIT )) -eq 0 ]; then
        _log "restore: unreadable save - NR not given back (readback ${_rn:-none}) - record kept, will retry"
        return 0
      fi
      _log "restore: unreadable save ($(head -c 40 "$SAVE" 2>/dev/null | tr -c '[:print:]' '?')) - NR given back on the current mask $_cur"
    else
      _log "restore: unreadable save, 5G already allowed - record dropped"
    fi
    rm -f "$SAVE" "$SINCE"
    _stats_add 0 1 0
    return 0
  fi
  _set_mask "$_sub" "$_orig"
  _now="$(_get_mask "$_sub")"
  if [ "$_now" = "$_orig" ]; then
    rm -f "$SAVE"
    _t0="$(cat "$SINCE" 2>/dev/null)"; rm -f "$SINCE"
    case "$_t0" in ''|*[!0-9]*) _dt=0 ;; *) _dt=$(( $(date +%s) - _t0 )); [ "$_dt" -lt 0 ] && { _dt=0; _t0=""; } ;; esac
    # A record carried over a reboot would count the hours the phone was off (OP15 14.12: 38 h of LTE in a 19 h log).
    # Its length is unknown then, so it is no sign of a short stay below either.
    _up="$(cut -d. -f1 "$UPTIMEF" 2>/dev/null)"
    case "$_up" in ''|*[!0-9]*) : ;; *) [ "$_dt" -gt "$_up" ] && { _dt="$_up"; _t0=""; } ;; esac
    _stats_add 0 1 "$_dt"
    _log "restore: sub=$_sub mask=$_orig (5G allowed again after ${_dt}s on LTE)"
    # Only a stay the screen ended says how the phone is used: a transfer, a toggle or a boot
    # that gives 5G back does not, and neither does a stay whose start is not known.
    if [ "${1:-}" = screen ] && [ "${_rsn:-off}" = off ]; then
      case "$_t0" in ''|*[!0-9]*) : ;; *) _offneed_note "$_dt" ;; esac
    fi
  else
    # Keep the save file: the next screen-on, boot or toggle-off tries again.
    _log "restore: readback $_now != $_orig, will retry"
  fi
}

do_apply() {
  [ "$(_cfg net_screen_off_lte)" = "1" ] || return 0
  [ -f "$UNSUP" ] && return 0
  [ -f "$SAVE" ] && return 0                     # already applied
  _screen_off_now || return 0
  _in_call && { _retry_later "call in progress"; return 0; }
  _tethering && { _retry_later "tethering active"; return 0; }
  rm -f "$RETRYF" 2>/dev/null
  # Settle, then look again (fix122). The timer sleeps on the monotonic clock, which stops
  # while the phone is suspended, so it often runs out in the first moments of a wake - and
  # the wake that resumes a sleeping phone for long enough is usually the user's. An OP15
  # evening shows it: "apply" at 18:59:45, "screen ON" the same second, "restore" two
  # seconds later - two network-type changes and a data stall right at the unlock. Three
  # seconds are enough for the power manager to say Awake.
  [ "$SETTLE_S" -gt 0 ] 2>/dev/null && sleep "$SETTLE_S"
  _screen_off_strict || return 0
  _apply_nr_off off "LTE preferred, screen off"
  # The screen came on while the modem was being switched: give it straight back rather
  # than leave LTE under the user until the next screen cycle.
  if [ -f "$SAVE" ] && ! _screen_off_strict; then
    _log "apply: the screen came on during the switch - 5G given back"
    do_restore screen
  fi
}

# Drop the NR bit, save the original, verify. $1 = reason recorded with the save.
_apply_nr_off() {
  _reason="$1"; _why="$2"
  _sub="$(_data_slot)" || return 0
  _orig="$(_get_mask "$_sub")" || {
    _raw="$(_cmd_phone get-allowed-network-types-for-users $(_slot_args "$_sub") 2>&1 | tr -d '\r' | tail -n 1 | cut -c1-120)"
    _unsup_strike "cannot read allowed types (slot=$_sub, got: ${_raw:-nothing})"; return 0; }
  [ $(( _orig & NR_BIT )) -ne 0 ] || return 0    # 5G not allowed anyway
  _want=$(( _orig & ~NR_BIT ))
  printf '%s|%s|%s\n' "$_sub" "$_orig" "$_reason" > "$SAVE" 2>/dev/null && sync
  _set_mask "$_sub" "$_want"
  _now="$(_get_mask "$_sub")"
  if [ "$_now" = "$_want" ]; then
    date +%s > "$SINCE" 2>/dev/null
    rm -f "$UNSUP.n" 2>/dev/null
    _stats_add 1 0 0
    _log "apply: sub=$_sub $_orig -> $_want ($_why)"
  else
    do_restore
    _unsup_strike "readback $_now != $_want after the write (restored)"
  fi
}

# Three strikes, not one. A single failed read used to switch the feature off until the next
# reinstall: an OP15 logged "cannot read allowed types, marking unsupported" at 01:21 one
# night - the phone service was mid-restart - and the next apply came 18 hours later, after
# a reinstall cleared the flag. Only three failures in a row mean "this device cannot".
_unsup_strike() {
  _sn="$(cat "$UNSUP.n" 2>/dev/null)"; case "$_sn" in ''|*[!0-9]*) _sn=0 ;; esac
  _sn=$(( _sn + 1 ))
  if [ "$_sn" -ge 3 ]; then
    _log "apply: $1 - third time in a row, marking unsupported"
    true > "$UNSUP"; rm -f "$UNSUP.n" 2>/dev/null
  else
    _log "apply: $1 - attempt $_sn of 3, will try again at the next screen-off"
    echo "$_sn" > "$UNSUP.n" 2>/dev/null
  fi
}

# A skipped apply used to be final for the whole screen-off. An OP15 night shows it: at
# 03:12 "apply: skipped, call in progress", then nothing until the screen came on at 11:10 -
# eight hours on 5G with the option on, for a check that is only true for the length of a
# call. The skip now re-arms itself every RETRY_S while the screen stays off, at most
# RETRY_MAX times (two hours), and logs only the first skip of a run.
_retry_later() {
  _rn="$(cat "$RETRYF" 2>/dev/null)"; case "$_rn" in ''|*[!0-9]*) _rn=0 ;; esac
  [ "$_rn" -eq 0 ] && _log "apply: skipped, $1 - will retry every ${RETRY_S}s while the screen is off"
  [ "$_rn" -ge "$RETRY_MAX" ] && { _log "apply: still $1 after $_rn retries, giving up until the next screen-off"; rm -f "$RETRYF"; return 0; }
  echo $(( _rn + 1 )) > "$RETRYF" 2>/dev/null
  # Called from the timer's own loop (fix131): the next window is the retry.
  [ "${_ASB_LTE_IN_LOOP:-0}" = 1 ] && return 0
  do_arm "$RETRY_S"
}

# 0 = the number in pid file $1 is a live process of this script; it is then in _op.
# The files outlive a reboot and a killed watcher, and the number can by then belong to any
# process (or to a thread of one, which kill takes for the whole process). Such a number is
# never signalled and never read as "already running".
_ours() {
  _op=""
  [ -f "$1" ] || return 1
  read -r _op < "$1" 2>/dev/null
  case "$_op" in ''|*[!0-9]*) return 1 ;; esac
  case "$({ tr '\000' ' ' < "/proc/$_op/cmdline"; } 2>/dev/null)" in
    *asb_lte_screenoff.sh*) kill -0 "$_op" 2>/dev/null ;;
    *) return 1 ;;
  esac
}

do_arm() {
  _arm_delay="${1:-$DELAY}"
  [ "$(_cfg net_screen_off_lte)" = "1" ] || return 0
  [ -f "$UNSUP" ] && return 0
  # A screen-off record means the timer already did its job and exited without counters;
  # a light record kept at screen-off (both modes on) still needs the bulk watch below.
  [ -f "$SAVE" ] && [ "$(_saved_reason)" != light ] && return 0
  # One pending timer at a time: this script is called on every screen, profile and
  # thermal change, and only the first screen-off should start the clock.
  _ours "$PIDF" && return 0
  (
    exec </dev/null >/dev/null 2>&1   # detach here, not with a redirect on the ( ): mksh then waits for a body that uses $(...)
    # The sleep runs as a child the timer can take down with it: a disarm (screen on) kills
    # this subshell, and a plain foreground sleep would be left behind as an orphan.
    trap 'kill "$_sp" 2>/dev/null; exit 0' TERM INT
    _ASB_LTE_IN_LOOP=1
    # Only when there is mobile data to save (fix122).
    #
    # With the screen off and nothing moving, the modem sits in RRC idle on the LTE anchor -
    # the 5G NSA leg is not up, and dropping it saves nothing. It still costs two network-
    # type changes, the second one at the unlock, where the re-registration is a data stall
    # the user sees. An OP15 day: 14 screen-off cycles, 9 of them back on 5G within a minute
    # (2, 4, 6, 12, 16, 33, 39, 45, 49 s), on a phone that was idle in its pocket.
    #
    # So each window (DELAY seconds on the monotonic clock) is judged by the mobile data it
    # moved per second of wall time: a stream passes at once - the case this mode was
    # written for, 47 MiB in 11 minutes - while a phone that slept through the window moved
    # a few KiB over a long wall time and keeps 5G. The next window starts where this one
    # ended, for as long as the screen stays off.
    #
    # fix131: a window at OFF_BULK_KBPS or more is a transfer, not a stream - LTE is not
    # chosen for it, and once LTE is held the timer keeps watching (the sleep runs on the
    # monotonic clock, so a suspended phone costs no wakes) and gives 5G back when one
    # starts. After a give-back LTE waits OFF_BULK_HOLD_S.
    #
    # A phone picked up again soon after each switch waits for more windows (_offneed_note).
    # They are counted over the whole screen-off, not in a row: a player that fills its buffer
    # every few minutes leaves quiet windows between the busy ones and is still a stream.
    _k0="$(_rmnet_kib)"; _t0="$(date +%s)"; _hold=0; _bulk_noted=0; _wins=0
    while :; do
      sleep "$_arm_delay" & _sp=$!
      wait "$_sp"
      _k1="$(_rmnet_kib)"; _t1="$(date +%s)"
      _dk=0; _dt=$(( _t1 - _t0 ))
      case "$_k0$_k1" in *[!0-9]*|'') : ;; *) _dk=$(( _k1 - _k0 )) ;; esac
      [ "$_dk" -lt 0 ] && _dk=0
      [ "$_dt" -lt "$_arm_delay" ] && _dt="$_arm_delay"
      _rate=$(( _dk * 8 / _dt ))          # kbit/s (KiB x 8; the 1.024 is noise here)
      _k0="$_k1"; _t0="$_t1"; _arm_delay="$DELAY"
      _screen_off_now || { rm -f "$PIDF"; exit 0; }
      if [ -f "$SAVE" ]; then
        # LTE held (by this timer, or a light record kept at screen-off): watch for a transfer.
        _mobile_counters || { rm -f "$PIDF"; exit 0; }
        if [ "$_rate" -ge "$OFF_BULK_KBPS" ] 2>/dev/null; then
          do_restore
          [ -f "$SAVE" ] && continue          # readback failed: try again next window
          _hold=$(( _t1 + OFF_BULK_HOLD_S ))
          _log "bulk: ${_rate} kbit/s with the screen off - 5G back for at least ${OFF_BULK_HOLD_S}s"
        fi
        continue
      fi
      [ "$_t1" -lt "$_hold" ] && continue
      if _mobile_counters; then
        if [ "$_rate" -ge "$OFF_BULK_KBPS" ] 2>/dev/null; then
          [ "$_bulk_noted" = 1 ] || _log "arm: ${_rate} kbit/s with the screen off is a transfer - 5G kept while it runs"
          _bulk_noted=1
          continue
        fi
        if ! { [ "$_dk" -gt 0 ] && [ $(( _dk * DELAY )) -ge $(( OFF_MIN_KIB * _dt )) ]; }; then
          _qn="$(cat "$QUIETF" 2>/dev/null)"; case "$_qn" in ''|*[!0-9]*) _qn=0 ;; esac
          echo $(( _qn + 1 )) > "$QUIETF" 2>/dev/null
          continue
        fi
        _wins=$(( _wins + 1 ))
        _offneed_read
        [ "$_wins" -ge "$_on" ] || continue
        do_apply
        continue
      fi
      # Nothing to count on this phone: keep the old behaviour, apply after one window.
      rm -f "$PIDF"
      do_apply
      exit 0
    done
  ) &
  printf '%s\n' "$!" > "$PIDF" 2>/dev/null
}

do_disarm() {
  if [ -f "$PIDF" ]; then
    _ours "$PIDF" && kill "$_op" 2>/dev/null
    rm -f "$PIDF"
  fi
}

# ---- light-traffic mode (screen on) ------------------------------------------------------
do_light_stop() {
  if [ -f "$LPIDF" ]; then
    _ours "$LPIDF" && kill "$_op" 2>/dev/null
    rm -f "$LPIDF"
  fi
}

_light_tick() {   # $1 = kbit/s over the last window; streaks in/out via _lowN and _busyN
  _kb="$1"
  if _saved_light; then
    _lowN=0
    _bf=0
    [ "$_kb" -ge "$LIGHT_BUSY_KBPS" ] 2>/dev/null && _bf=1
    _bhist="${_bhist:-}$_bf"
    while [ "${#_bhist}" -gt "$LIGHT_BUSY_SPAN" ]; do _bhist="${_bhist#?}"; done
    _busyN=0; _bt="$_bhist"
    while [ -n "$_bt" ]; do
      case "$_bt" in 1*) _busyN=$((_busyN + 1)) ;; esac
      _bt="${_bt#?}"
    done
    if [ "$_kb" -gt "$LIGHT_HIGH_KBPS" ] 2>/dev/null; then _highN=$(( ${_highN:-0} + 1 )); else _highN=0; fi
    _why=""
    if [ "$_highN" -ge "$LIGHT_HIGH_TICKS" ] 2>/dev/null; then _why="${_kb} kbit/s over ${_highN} windows in a row"
    elif [ "$_busyN" -ge "$LIGHT_BUSY_TICKS" ] 2>/dev/null; then _why="${_kb} kbit/s sustained, busy in ${_busyN} of the last ${#_bhist} windows"
    fi
    if [ -z "$_why" ]; then
      [ "$_bf" = 1 ] && _lbursts=$(( ${_lbursts:-0} + 1 ))
      return 0
    fi
    _hn="$LIGHT_HOLD_S"
    _flap=""
    _st0="$(cat "$SINCE" 2>/dev/null)"
    case "$_st0" in
      ''|*[!0-9]*) : ;;
      *) if [ $(( $(date +%s) - _st0 )) -lt "$LIGHT_FLAP_S" ] 2>/dev/null; then
           _hp="$(cat "$LHOLDN" 2>/dev/null)"
           case "$_hp" in ''|*[!0-9]*) _hp="$LIGHT_HOLD_S" ;; esac
           _hn=$(( _hp * 2 ))
           [ "$_hn" -gt "$LIGHT_HOLD_MAX_S" ] && _hn="$LIGHT_HOLD_MAX_S"
           [ "$_hn" -lt "$LIGHT_HOLD_S" ] && _hn="$LIGHT_HOLD_S"
           _flap=" (LTE lasted $(( $(date +%s) - _st0 ))s)"
         fi ;;
    esac
    do_restore
    _busyN=0; _bhist=""; _highN=0
    echo "$_hn" > "$LHOLDN" 2>/dev/null
    echo $(( $(date +%s) + _hn )) > "$LHOLD" 2>/dev/null
    _log "light: ${_why} - 5G back for at least ${_hn}s${_flap}"
    return 0
  fi
  _busyN=0; _bhist=""; _highN=0
  [ -f "$SAVE" ] && { _lowN=0; return 0; }   # a screen-off record is not ours to touch
  _lab_nr && { _lowN=0; return 0; }
  if [ "$_kb" -lt "$LIGHT_LOW_KBPS" ] 2>/dev/null; then _lowN=$(( _lowN + 1 )); else _lowN=0; fi
  [ "$_lowN" -ge "$LIGHT_LOW_TICKS" ] || return 0
  _hu="$(cat "$LHOLD" 2>/dev/null)"; case "$_hu" in ''|*[!0-9]*) _hu=0 ;; esac
  [ "$(date +%s)" -ge "$_hu" ] || return 0
  _in_call && return 0
  _tethering && return 0
  _game_front && return 0
  _orig=""
  _apply_nr_off light "LTE preferred, light traffic ${_kb} kbit/s with the screen on"
  _lowN=0
  # test15: looks are taken on busy windows only, so a SIM that does not allow 5G is no longer
  # found a minute into the screen-on. The mask this apply has just read says the same thing,
  # with no further command to the phone service.
  [ -f "$SAVE" ] || case "$_orig" in
    ''|*[!0-9]*) : ;;
    *) [ $(( _orig & NR_BIT )) -ne 0 ] || echo mask > "$NONR" 2>/dev/null ;;
  esac
}

_light_bursts_note() {
  [ "${_lbursts:-0}" -gt 0 ] 2>/dev/null && _log "light: ${_lbursts} busy window(s) of a feed burst stayed on LTE"
  _lbursts=0
}

# 0 when a look is due, and the look is then booked: at most one per NR_LOOK_S, by a stored time
# that outlives the loop. Not due: _nrT gets the ticks to wait, so the clock is asked once.
_nr_look_due() {
  _nl=""; [ -r "$NRLOOK" ] && read -r _nl < "$NRLOOK" 2>/dev/null
  case "$_nl" in ''|*[!0-9]*) _nl=0 ;; esac
  _nn="$(date +%s)"
  case "$_nn" in ''|*[!0-9]*) return 1 ;; esac
  if [ "$_nn" -ge "$_nl" ] && [ $(( _nn - _nl )) -lt "$NR_LOOK_S" ]; then
    _nrT=0
    [ "$LIGHT_TICK_S" -gt 0 ] 2>/dev/null && _nrT=$(( (NR_LOOK_S - (_nn - _nl)) / LIGHT_TICK_S ))
    return 1
  fi
  echo "$_nn" > "$NRLOOK" 2>/dev/null
  _nrT=0
  [ "$LIGHT_TICK_S" -gt 0 ] 2>/dev/null && _nrT=$(( NR_LOOK_S / LIGHT_TICK_S ))
  return 0
}

# 0 while a "seen" is fresh: no look is needed. _nrw/_nrt/_nrm = the word, its time, its misses.
_nr_seen_fresh() {
  _nrw=""; _nrt=0; _nrm=0
  [ -r "$NRF" ] && IFS=' ' read -r _nrw _nrt _nrm < "$NRF" 2>/dev/null
  case "$_nrt" in ''|*[!0-9]*) _nrt=0 ;; esac
  case "$_nrm" in ''|*[!0-9]*) _nrm=0 ;; esac
  [ "$_nrw" = seen ] || return 1
  _nrn="$(date +%s)"; case "$_nrn" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_nrn" -ge "$_nrt" ] || return 0
  [ $(( _nrn - _nrt )) -lt "$NR_SEEN_S" ]
}

# 0 = no 5G here (NONR written). Looks only with 5G allowed by us (no record): while LTE is held
# the modem shows no NR whatever the cell.
#
# test15: only an attached NR leg is 5G seen - a physical channel on NR, a measured NR signal,
# an NR registration. The status-bar override is the carrier's icon rule: an owner phone showed
# NR_NSA on LTE band 3 alone, also while this script held the LTE-only mask, and its registry
# printed no nrState at all. The icon without a leg (and "not restricted", which says the same)
# is a third answer: it does not prove 5G and does not count toward "never" either, and a dump
# with nothing readable in it counts for nothing. Every look is logged with what it saw (_nr_saw).
_nr_absent() {
  _nr_saw=held
  _nr_seen_fresh && { _nr_saw=leg; return 1; }
  [ -f "$SAVE" ] && return 1
  _ns="$(_data_slot)" || _ns=d
  _nm="$(_get_mask "$_ns")" && [ $(( _nm & NR_BIT )) -eq 0 ] && { _nr_saw=mask; echo mask > "$NONR"; return 0; }
  _nd="$(dumpsys telephony.registry 2>/dev/null | grep -oE 'mNetworkType=NR($|[^_A-Za-z])|ssRsrp *= *-[1-9][0-9]*|accessNetworkTechnology=NR|mDataNetworkType=20|nrState=[A-Z_]+|overrideNetwork=[A-Z_]+|mServiceState=|mSignalStrength=')"
  _nw=""
  case "$_nd" in
    *mNetworkType=NR*) _nw="a physical channel on NR" ;;
    *ssRsrp*) _nw="a measured NR signal" ;;
    *accessNetworkTechnology=NR*|*mDataNetworkType=20*) _nw="registered on NR" ;;
    *nrState=CONNECTED*) _nw="an NR leg connected" ;;
  esac
  if [ -n "$_nw" ]; then
    _nr_saw=leg; echo "seen $(date +%s) 0" > "$NRF"
    _log "light: 5G look - $_nw, 5G is here"
    return 1
  fi
  case "$_nd" in
    *overrideNetwork=NR*|*nrState=NOT_RESTRICTED*)
      _nr_saw=icon
      _log "light: 5G look - the 5G icon without an NR leg (carrier display rule) - not counted either way"
      return 1 ;;
    '')
      _nr_saw=blind
      _log "light: 5G look - the phone registry gave nothing to read - not counted"
      return 1 ;;
  esac
  _nr_saw=none
  if [ "$_nrw" = seen ]; then _nc=$(( _nrm + 1 )); echo "seen $_nrt $_nc" > "$NRF"
  else
    _nc="$_nrw"; case "$_nc" in ''|*[!0-9]*) _nc=0 ;; esac
    _nc=$(( _nc + 1 )); echo "$_nc" > "$NRF"
  fi
  _log "light: 5G look - no NR leg and no 5G icon with data flowing ($_nc of $NONR_CHECKS)"
  [ "$_nc" -ge "$NONR_CHECKS" ] || return 1
  echo "never $(date +%s)" > "$NONR"; rm -f "$NRF"; return 0
}

# The watcher's switch, in _lcf. It changes only when a setting is saved, so the config is read
# again only when it may have changed, not on every tick:
#  - written since the last read: the stamp taken before that read is not newer than the file
#    (the same second counts as written);
#  - put back with another time on it (a restored copy, a clock set back): its time is not the
#    one noted at that read;
#  - the night's value file is there, or was at the last read;
#  - the stamp is not this watcher's: two started at the same moment share the file, and the one
#    that read a change first would hide it from the other, which would then go on switching
#    with the option turned off. The stamp carries the number of the shell that started the
#    watcher, so each of them reads the change for itself.
# Without the stamp or the noted time it is read every time, as before. Turning the switch off
# is still seen within one tick - nothing else stops this loop while the screen stays on.
_light_cfg() {
  _lcc="$MODDIR/config/governor.conf"
  _lco=""; [ -r "$LCFGST" ] && read -r _lco < "$LCFGST" 2>/dev/null
  if [ -n "$_lcf" ] && [ "$_lcE" = 0 ] && [ ! -s "${ASB_EVN_CFG:-/dev/.asb/evo_night_cfg}" ] \
     && [ "$_lco" = "$$" ] && [ -f "$LCFGST.m" ] && [ "$LCFGST" -nt "$_lcc" ] \
     && ! [ "$_lcc" -nt "$LCFGST.m" ] && ! [ "$_lcc" -ot "$LCFGST.m" ]; then
    return 0
  fi
  _lcE=0; [ -s "${ASB_EVN_CFG:-/dev/.asb/evo_night_cfg}" ] && _lcE=1
  # A stamp or a time that cannot be written keeps its old value, and that never reads as
  # "unchanged" for a config written since.
  echo "$$" > "$LCFGST" 2>/dev/null
  touch -r "$_lcc" "$LCFGST.m" 2>/dev/null
  _lcf="$(_cfg net_lte_light)"
}

do_light_loop() {
  # test65: _mob=1 once a tick has seen mobile data and taken the rmnet baseline. On Wi-Fi the
  # watcher keeps the slow tick and reads no rmnet counters; back on mobile, one tick re-baselines.
  _prev=0; _mob=0; _lowN=0; _busyN=0; _bhist=""; _highN=0; _lbursts=0; _nrT=0; _rtn=0
  # 1 while an NR leg seen lately stands: no look is taken then.
  _nrS=0; _nr_seen_fresh && _nrS=1
  _lcf=""; _lcE=0
  while :; do
    _tk="$LIGHT_TICK_S"
    if [ "$_mob" = 1 ] && _saved_light; then _tk="$LIGHT_TICK_LTE_S"; fi
    sleep "$_tk" & _sp=$!
    wait "$_sp"
    _light_cfg
    [ "$_lcf" = "1" ] || {
      _saved_light && do_restore
      break; }
    [ -f "$UNSUP" ] && break
    # Screen off: the record (if any) simply stays; the tuner's "arm" stops this loop too.
    # The state file only - no dumpsys power every 30 s with the screen on.
    _state_screen; [ "$_sst" = "0" ] && break
    # V67: while LTE is held (10 s ticks) the route is asked every third tick. A Wi-Fi that took over
    # in between only leaves the mobile counters quiet, and nothing is switched on that.
    if [ "$_mob" = 1 ] && [ "$_tk" = "$LIGHT_TICK_LTE_S" ] && [ "$_rtn" -gt 0 ]; then
      _rtn=$(( _rtn - 1 ))
    elif _on_mobile; then _rtn=2
    else _mob=0; _lowN=0; _busyN=0; _bhist=""; _highN=0; continue; fi
    if [ "$_mob" != 1 ]; then _mob=1; _rmnet_read; _prev="$_rk"; continue; fi
    _rmnet_read; _cur="$_rk"
    case "$_cur" in ''|*[!0-9]*) _cur="$_prev" ;; esac
    _d=$(( _cur - _prev )); _prev="$_cur"
    [ "$_d" -lt 0 ] && _d=0           # an interface went away and its counters with it
    # KiB per window -> kbit/s (x8; the 1.024 is noise next to the 2/3/12 Mbit/s marks).
    _kb=$(( _d * 8 / _tk ))
    # test15: a look for 5G only on a busy window with 5G allowed - that is when the network
    # adds the NR leg, and an idle phone on the LTE anchor proves nothing either way.
    [ "$_nrT" -gt 0 ] && _nrT=$(( _nrT - 1 ))
    if [ "$_nrS" = 0 ] && [ "$_nrT" -le 0 ] && [ "$_kb" -ge "$LIGHT_BUSY_KBPS" ] 2>/dev/null \
       && [ ! -f "$SAVE" ] && _nr_look_due; then
      _nr_absent
      [ "$_nr_saw" = leg ] && _nrS=1
    fi
    if [ -f "$NONR" ]; then
      _log "light: no 5G here ($(cut -d' ' -f1 "$NONR" 2>/dev/null)) - watcher off, Smart skips its 5G trial"
      break
    fi
    if _saved_light && _lab_nr; then
      do_restore
      _log "light: Smart lab block with 5G allowed - 5G back"
      _lowN=0; _busyN=0; _bhist=""; _highN=0
      continue
    fi
    _light_tick "$_kb"
    # The apply's own mask read found a SIM without 5G (see _light_tick).
    if [ -f "$NONR" ]; then
      _log "light: no 5G here ($(cut -d' ' -f1 "$NONR" 2>/dev/null)) - watcher off, Smart skips its 5G trial"
      break
    fi
  done
  _light_bursts_note
  rm -f "$LPIDF"
}

do_light_start() {
  [ "$(_cfg net_lte_light)" = "1" ] || return 0
  [ -f "$UNSUP" ] && return 0
  _nv=""; [ -r "$NRVER" ] && read -r _nv < "$NRVER" 2>/dev/null
  if [ "$_nv" != "$NR_RULES" ] && echo "$NR_RULES" > "$NRVER" 2>/dev/null; then
    # Once per change of the rules: the look count and a "never" made by the old ones go (the
    # old count took a look at every unlock, and "seen" could be the icon alone). A SIM mask
    # without NR stays - that one is asked again every 10 min anyway.
    case "$(cat "$NONR" 2>/dev/null)" in
      never*) rm -f "$NONR" 2>/dev/null
              _log "light: the 'no 5G here' verdict was made by older rules - looking again" ;;
    esac
    rm -f "$NRF" "$NRLOOK" 2>/dev/null
  fi
  if [ -f "$NONR" ]; then
    _nw="$(cat "$NONR" 2>/dev/null)"
    case "$_nw" in
      # test65: the SIM's mask is asked again at most every 10 min, not on every screen-on.
      mask) _nck=""; [ -r "$NONR.chk" ] && read -r _nck < "$NONR.chk" 2>/dev/null
            case "$_nck" in ''|*[!0-9]*) _nck=0 ;; esac
            _nnow="$(date +%s)"
            [ $(( _nnow - _nck )) -ge 600 ] || [ "$_nnow" -lt "$_nck" ] || return 0
            echo "$_nnow" > "$NONR.chk" 2>/dev/null
            _ns="$(_data_slot)" || _ns=d
            _nm="$(_get_mask "$_ns")" && [ $(( _nm & NR_BIT )) -ne 0 ] || return 0 ;;
      *) _ne="${_nw#never }"; case "$_ne" in ''|*[!0-9]*) _ne=0 ;; esac
         [ $(( $(date +%s) - _ne )) -ge "$NONR_RETRY_S" ] || return 0 ;;
    esac
    rm -f "$NONR" "$NONR.chk" "$NRF" 2>/dev/null
  fi
  _ours "$LPIDF" && return 0
  # The WebUI starts this loop when the switch is turned on: out of the manager app's
  # cgroups first, so the loop runs where the boot-started one does (fix141).
  [ -f "$MODDIR/runtime/asb_cgroup.sh" ] && . "$MODDIR/runtime/asb_cgroup.sh" && asb_cgroup_detach $$ >/dev/null 2>&1
  (
    exec </dev/null >/dev/null 2>&1
    trap 'kill "$_sp" 2>/dev/null; _light_bursts_note; exit 0' TERM INT
    do_light_loop
  ) &
  printf '%s\n' "$!" > "$LPIDF" 2>/dev/null
}

# Screen on: give back what the SCREEN-OFF mode took, keep a light-traffic record (the
# watcher decides about it), and start the watcher when the light mode is on.
do_screen_on() {
  do_disarm; rm -f "$RETRYF" 2>/dev/null
  if [ -f "$SAVE" ]; then
    if [ "$(_saved_reason)" != "light" ] || [ "$(_cfg net_lte_light)" != "1" ]; then
      do_restore screen
    fi
  else
    do_repair_dropped
  fi
  do_light_start
}

case "$1" in
  screen_on) do_screen_on ;;
  arm)
    do_light_stop
    # Screen off over a light-traffic record: keep it when the screen-off mode wants LTE
    # anyway; otherwise give 5G back - LTE with the screen off is its own toggle, and with
    # the watcher stopped nothing would notice a big download until the next screen-on.
    if [ -f "$SAVE" ] && [ "$(_saved_reason)" = "light" ] && [ "$(_cfg net_screen_off_lte)" != "1" ]; then
      do_restore
    fi
    do_arm ;;
  apply)   do_apply ;;
  restore) do_disarm; do_light_stop; rm -f "$RETRYF" 2>/dev/null; do_restore ;;
  # Boot (test39): a light-traffic record with "5G only when needed" still on is the policy's
  # own choice, not a leftover - an owner boot restored 5G at 16:41:46 and the watcher took it
  # away again at 16:49:35, eight minutes of 5G through the boot traffic and two modem mode
  # switches. Keep LTE then; the light watcher (started at screen-on) gives 5G back on demand.
  # Every other record - screen-off mode, light with the option off - is given back as before.
  boot)
    # test15: one look per boot at what the modem really holds. A record can outlive the LTE it
    # stands for (the mask was given back by hand, by the ROM, by a SIM change): boot then kept
    # "LTE applied" with 5G allowed, and LTE minutes were counted for it. Such a record goes,
    # with no minutes booked (its apply is closed with zero seconds, as for the other dropped
    # record) and nothing applied again - the watcher decides from here. The record's own slot
    # is asked; an unreadable mask or record changes nothing here.
    # Answers: dropped, kept, kept_unchecked (kept, but its SIM was not ready to be asked: the
    # caller comes back), pending (a restore still to do), restored.
    _bdrop=0; _bsim=other
    if [ -f "$SAVE" ]; then
      _bs=""; IFS='|' read -r _bs _bo < "$SAVE" 2>/dev/null
      case "$_bs" in
        d|[0-9]|[0-9][0-9])
          # Only with the record's SIM loaded: before a subscription is read telephony answers
          # with its default mask, 5G included, and a record dropped on that would leave the
          # SIM's own LTE-only mask in force with nothing left to give 5G back.
          _bsim="$(_sim_of "$_bs")"
          if [ "$_bsim" = loaded ] && _bm="$(_get_mask "$_bs")" && [ $(( _bm & NR_BIT )) -ne 0 ]; then
            rm -f "$SAVE" "$SINCE" 2>/dev/null
            [ -f "$SAVE" ] || { _bdrop=1; _stats_add 0 1 0; _log "boot: record said LTE but 5G is allowed - record dropped"; }
          fi ;;
      esac
    fi
    if [ "$_bdrop" = 1 ]; then
      echo dropped
    elif [ -f "$SAVE" ] && [ "$(_saved_reason)" = light ] && [ "$(_cfg net_lte_light)" = "1" ] && [ ! -f "$UNSUP" ]; then
      _log "boot: kept LTE (light-traffic record, 5G only when needed is on) - the light watcher decides"
      if [ "$_bsim" = waits ]; then echo kept_unchecked; else echo kept; fi
    else
      do_disarm; do_light_stop; rm -f "$RETRYF" 2>/dev/null; do_restore
      if [ -f "$SAVE" ]; then echo pending; else echo restored; fi
    fi ;;
  status)
    printf 'enabled=%s\n' "$(_cfg net_screen_off_lte)"
    printf 'applied=%s\n' "$([ -f "$SAVE" ] && echo 1 || echo 0)"
    printf 'reason=%s\n' "$([ -f "$SAVE" ] && _saved_reason || echo none)"
    printf 'light=%s\n' "$(_cfg net_lte_light)"
    printf 'light_watch=%s\n' "$(_ours "$LPIDF" && echo 1 || echo 0)"
    printf 'pending=%s\n' "$(_ours "$PIDF" && echo 1 || echo 0)"
    printf 'unsupported=%s\n' "$([ -f "$UNSUP" ] && echo 1 || echo 0)"
    printf 'nonr=%s\n' "$(cut -d' ' -f1 "$NONR" 2>/dev/null || echo 0)"
    printf 'last=%s\n' "$(tail -n 1 "$LOGF" 2>/dev/null | cut -d' ' -f3-)"
    _sa=0; _sr=0; _ss=0
    [ -f "$STATS" ] && IFS='|' read -r _sa _sr _ss < "$STATS"
    printf 'applies=%s\nrestores=%s\nlte_minutes=%s\n' "${_sa:-0}" "${_sr:-0}" $(( ${_ss:-0} / 60 ))
    _qn="$(cat "$QUIETF" 2>/dev/null)"; case "$_qn" in ''|*[!0-9]*) _qn=0 ;; esac
    printf 'quiet_windows=%s\n' "$_qn"
    _offneed_read; printf 'offneed=%s\n' "$_on"
    printf 'stamp=%s\n' "$(date +%s)"
    ;;
  # Whether the data SIM allows 5G right now: yes | no | unknown. Read with the same parser
  # restore uses, so the answer matches what the script itself would see.
  nr)
    _ns="$(_data_slot)" || _ns=d
    _nm="$(_get_mask "$_ns")" || { echo unknown; exit 0; }
    if [ $(( _nm & NR_BIT )) -ne 0 ]; then echo yes; else echo no; fi
    ;;
  *) echo "usage: $0 arm|apply|restore|boot|screen_on|status|nr" >&2; exit 2 ;;
esac
exit 0
