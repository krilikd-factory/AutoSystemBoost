#!/system/bin/sh
# asb_haptics_apply.sh - vibration strength, through the path this device actually uses.
#
# What the probe found on a OnePlus 15, and why this script looks the way it does:
#
# /sys/class/leds/vibrator/ does not exist /sys/class/timed_output/ does not exist
# /sys/class/qcom-haptics/ not present either vendor.oplus.vibrator running, with
# ro.oplus.haptic.lra_* properties
#
# So there is no sysfs node to write.
#
# The ro.oplus.haptic.lra_* properties are read-only calibration data written at first boot -
# the LRA's measured resonance range for THIS unit.
# They are not intensity controls, and overriding them means telling the driver to drive the
# motor off its resonant frequency: quieter and rougher, not stronger, with real wear on the
# actuator.
#
# What is left, and what actually works, is the framework layer.
# On this device most read "null", which means "never set, use the default" - so there is room
# to raise them.
#
# Scale: 0 = off, 1 = light, 2 = medium (Android's default), 3 = strong.

# Settings wrapper: falls back to the content provider where the `settings` command
# cannot reach the service. On a OnePlus 15R every call returned "Failure calling
# service settings" while exiting 0, so writes looked successful and reads returned the
# error text as a value - this makes those calls work without changing any of them.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh"
# Keep the per-key haptics baseline for immediate stock restoration, and also record every
# ASB-owned framework write in the common uninstall baseline with its correct `system` namespace.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_baseline.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_baseline.sh"

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
BASE="${ASB_HAP_BASE:-/data/adb/asb/haptics_baseline.conf}"
[ -f "$CONF" ] || { echo "config not found: $CONF"; exit 1; }

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]'
}
_asb_setting_put() {
  if command -v asb_settings_put >/dev/null 2>&1; then asb_settings_put "$@"; else settings put "$@" >/dev/null 2>&1; fi
}

_lvl="$(_cfg haptic_strength)"
_lvl_touch="$(_cfg haptic_touch_strength)"
# Plan E3: ring, notifications and alarm each may leave the alert group (-1 = as alerts).
_kind_lvl() { case "$1" in 0|1|2|3|4|5|6|7|8|9|10) echo "$1" ;; *) echo "" ;; esac; }
_k_ring="$(_kind_lvl "$(_cfg haptic_ring_strength)")"
_k_notif="$(_kind_lvl "$(_cfg haptic_notif_strength)")"
_k_alarm="$(_kind_lvl "$(_cfg haptic_alarm_strength)")"
_k_any="$_k_ring$_k_notif$_k_alarm"
# The keys a kind override owns; the alert group leaves them alone.
_kind_of() {
  case "$1" in
    ring_vibration_intensity|ring_stepless_vibration_intensity) echo "$_k_ring" ;;
    notification_vibration_intensity|notification_stepless_vibration_intensity) echo "$_k_notif" ;;
    alarm_vibration_intensity) echo "$_k_alarm" ;;
    *) echo "" ;;
  esac
}

# OnePlus keeps the real control in its OWN settings, not Android's.
#
# The standard *_vibration_intensity keys accept 0-3 and were ALREADY at 3 on this
# device - which is why setting them to 3 changed nothing at all, and why "поставил 3,
# разницы не чувствую" was an accurate report rather than a perception problem.
#
# Watching what the OEM's own slider writes settles it: moving it rewrites
# *_stepless_vibration_intensity, a much finer scale - observed 900, 1400, 2000, 2300, 2400 -
# while the coarse key stays at 3.
#
# 2400 is the ceiling because that is the highest value the OEM slider was seen to produce.
#
# An earlier version used 2550, reasoned from the values all dividing by 10 and Android's
# amplitude running 1..255 - so 255 x 10 looked like full scale.
#
# The arithmetic was a hypothesis and the device disagreed. 2400 is not a guess: it is a
# value observed coming out of the OEM's own slider, which makes it a value the vendor
# service is known to accept.
ASB_HAP_MAX="$(_cfg haptic_stepless_max)"
case "$ASB_HAP_MAX" in ''|*[!0-9]*) ASB_HAP_MAX=2400 ;; esac
[ "$ASB_HAP_MAX" -lt 500 ] 2>/dev/null && ASB_HAP_MAX=500
# Hard ceiling.
[ "$ASB_HAP_MAX" -gt 2400 ] 2>/dev/null && ASB_HAP_MAX=2400
# Two groups, because the OEM treats them as two and so does the user.
#
# There is no duration control to expose - a full dump of system, global and secure while
# moving the OEM slider shows only these three keys change, and nothing anywhere carries a
# duration, length or time.
#
# What the dump DOES show is that the OEM sets the three independently - 1500 for
# notifications, 1600 for ring and touch - while we were writing one value to all three.
_coarse_alert="notification_vibration_intensity ring_vibration_intensity alarm_vibration_intensity media_vibration_intensity"
_coarse_touch="haptic_feedback_intensity"
_stepless_alert="notification_stepless_vibration_intensity ring_stepless_vibration_intensity"
_stepless_touch="touch_stepless_vibration_intensity"
_coarse="$_coarse_alert $_coarse_touch"
_stepless="$_stepless_alert $_stepless_touch"
_keys="$_coarse $_stepless"

case "$_lvl" in
  0|off)                    _want=0 ;;
  1|2|3|4|5|6|7|8|9|10)     _want="$_lvl" ;;
  light)                    _want=3 ;;
  medium)                   _want=6 ;;
  strong)                   _want=10 ;;
  *)                        _want="" ;;
esac

# Touch level: its own value if set, otherwise follow the alert level.
case "$_lvl_touch" in
  0|1|2|3|4|5|6|7|8|9|10) _want_t="$_lvl_touch" ;;
  *)                      _want_t="$_want" ;;
esac

# The keys ASB itself has set, one per line. Only these are ever handed back, each to the value it
# had right before ASB's first write. Every key of a group on "stock" used to get its row of a
# baseline taken once: with touch alone set here, a ring level changed in Android's own settings
# went back to a long outdated value at every boot.
OWNED="${ASB_HAP_OWNED:-${BASE%/*}/haptics_owned}"
_owned() { grep -qx "$1" "$OWNED" 2>/dev/null; }
# What the config asks of a key now; empty = that key is on stock.
_want_of() {
  _wk="$(_kind_of "$1")"
  [ -z "$_wk" ] || { echo "$_wk"; return 0; }
  case " $_coarse_touch $_stepless_touch " in *" $1 "*) echo "$_want_t" ;; *) echo "$_want" ;; esac
}
_hap_row_drop() {
  { grep -v "^$1|" "$BASE" 2>/dev/null; true; } > "$BASE.tmp.$$" 2>/dev/null && mv -f "$BASE.tmp.$$" "$BASE" 2>/dev/null
}
_hap_own() {
  _owned "$1" && return 0
  grep -q "^$1|" "$BASE" 2>/dev/null && _hap_row_drop "$1"
  echo "$1|$(settings get system "$1" 2>/dev/null)" >> "$BASE" 2>/dev/null
  echo "$1" >> "$OWNED" 2>/dev/null
}
mkdir -p "${BASE%/*}" 2>/dev/null
if [ ! -f "$OWNED" ]; then
  # Rows of a build without the list: a key the config still sets is ASB's, and with everything
  # just put on stock all of them are. The rest was never written or was given back already.
  true > "$OWNED" 2>/dev/null
  for _k in $_keys; do
    grep -q "^$_k|" "$BASE" 2>/dev/null || continue
    if [ -n "$(_want_of "$_k")" ] || [ -z "$_want$_want_t$_k_any" ]; then echo "$_k" >> "$OWNED" 2>/dev/null
    else _hap_row_drop "$_k"; fi
  done
fi
# All of them before the first write: a slider moved twice starts a second run beside this one, and
# key by key that run would meet values just set here and keep them as the user's own.
for _k in $_keys; do [ -z "$(_want_of "$_k")" ] || _hap_own "$_k"; done

# Hand a key back to its baseline, once, if it is ASB's.
_hap_restore_key() {
  _rk="$1"
  _owned "$_rk" || return 0
  _rv="$(grep "^$_rk|" "$BASE" 2>/dev/null | head -1 | sed 's/^[^|]*|//')"
  if [ -z "$_rv" ] || [ "$_rv" = "null" ]; then
    settings delete system "$_rk" >/dev/null 2>&1 || return 0
  else
    settings put system "$_rk" "$_rv" >/dev/null 2>&1 || return 0
  fi
  # The list stays, even empty: without it the next run would take the config for its content.
  { grep -vx "$_rk" "$OWNED" 2>/dev/null; true; } > "$OWNED.tmp.$$" 2>/dev/null && mv -f "$OWNED.tmp.$$" "$OWNED" 2>/dev/null
  _hap_row_drop "$_rk"
}

# Both on stock -> restore everything and leave.
#
# The early exit used to fire on "$_want" alone.
if [ -z "$_want" ] && [ -z "$_want_t" ] && [ -z "$_k_any" ]; then
  for _k in $_keys; do _hap_restore_key "$_k"; done
  echo "haptics: stock (restored)"
  exit 0
fi

# Everything off.
if [ "$_want" = "0" ] && [ "$_want_t" = "0" ] && [ -z "$_k_any" ]; then
  for _k in $_coarse;   do _asb_setting_put system "$_k" 0 || true; done
  for _k in $_stepless; do _asb_setting_put system "$_k" 0 || true; done
  echo "haptics: off"
  exit 0
fi

# --- alerts (notification / ring / alarm / media) ---
if [ -z "$_want" ]; then
  # Master on stock while touch is set: leave the alert side exactly as the device
  # had it instead of dragging it along.
  for _k in $_coarse_alert $_stepless_alert; do
    [ -n "$(_kind_of "$_k")" ] || _hap_restore_key "$_k"
  done
  _amp=""
else
  for _k in $_coarse_alert; do
    [ -n "$(_kind_of "$_k")" ] && continue
    _asb_setting_put system "$_k" 3 || true
  done
  _amp=$(( ASB_HAP_MAX * _want / 10 ))
fi

# --- per-kind overrides (plan E3) ---
# The coarse key is Android's 0-3 switch for that kind, the stepless key the OEM's fine level.
# The alarm has no stepless key in the OEM's dump, so its 0-10 level maps onto 0-3.
for _kk in ring_vibration_intensity notification_vibration_intensity; do
  _kl="$(_kind_of "$_kk")"; [ -n "$_kl" ] || continue
  if [ "$_kl" = 0 ]; then _asb_setting_put system "$_kk" 0 || true
  else _asb_setting_put system "$_kk" 3 || true; fi
done
if [ -n "$_k_alarm" ]; then
  case "$_k_alarm" in 0) _ka=0 ;; 1|2|3) _ka=1 ;; 4|5|6) _ka=2 ;; *) _ka=3 ;; esac
  _asb_setting_put system alarm_vibration_intensity "$_ka" || true
fi

# --- touch ---
if [ -z "$_want_t" ]; then
  _hap_restore_key haptic_feedback_intensity
  _hap_restore_key touch_stepless_vibration_intensity
  _amp_t=""
else
  # if/else, not "A && B || C": a failed `settings put` in the middle of that idiom
  # falls through to the C branch and writes 3 where 0 was wanted.
  if [ "$_want_t" = "0" ]; then
    _asb_setting_put system haptic_feedback_intensity 0 || true
  else
    _asb_setting_put system haptic_feedback_intensity 3 || true
  fi
  _amp_t=$(( ASB_HAP_MAX * _want_t / 10 ))
fi

# Write, then read back.
# The vendor service silently refuses a value it does not like - the setting keeps its old
# contents and the phone just stops buzzing, with nothing anywhere reporting a problem.
for _k in $_stepless; do
  case " $_stepless_touch " in
    *" $_k "*) _try="$_amp_t" ;;
    *)         _try="$_amp"
               _kl="$(_kind_of "$_k")"
               [ -n "$_kl" ] && _try=$(( ASB_HAP_MAX * _kl / 10 )) ;;
  esac
  [ -z "$_try" ] && continue                 # that side is on stock - already restored
  if [ "$_try" = "0" ]; then
    _asb_setting_put system "$_k" 0 || true
    continue
  fi
  while [ "$_try" -ge 200 ]; do
    _asb_setting_put system "$_k" "$_try" || true
    [ "$(settings get system "$_k" 2>/dev/null)" = "$_try" ] && break
    _try=$(( _try - 150 ))
  done
done

# Touch feedback has its own on/off switch; an intensity set while it is off does
# nothing. Only ever turn it ON, and only when a touch level is actually active.
if [ -n "$_want_t" ] && [ "$_want_t" != "0" ]; then
  [ "$(settings get system haptic_feedback_enabled 2>/dev/null)" = "0" ] && \
    _asb_setting_put system haptic_feedback_enabled 1 || true
fi

_hap_fmt() { [ -z "$1" ] && echo "stock" || { [ "$1" = "0" ] && echo "off" || echo "$1/10"; }; }
echo "haptics: alerts $(_hap_fmt "$_want") ($_amp) - touch $(_hap_fmt "$_want_t") ($_amp_t)${_k_any:+ - ring $(_hap_fmt "$_k_ring") notifications $(_hap_fmt "$_k_notif") alarm $(_hap_fmt "$_k_alarm")}"
exit 0
