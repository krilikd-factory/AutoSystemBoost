#!/system/bin/sh
# Optional night charge ceiling, using only standard kernel power-supply controls.
# No vendor/SoC path is guessed. Every write is read back, and only a value still
# owned by ASB is restored. The scheduler lives in the existing service loop.

case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
PSY="${ASB_NC_PSY:-/sys/class/power_supply/battery}"
STATE="${ASB_NC_STATE:-/data/adb/asb}"
LEDGER="$STATE/night_charge.ledger"
STATUS="$STATE/night_charge.status"
LOCK="$STATE/night_charge.lock"
BOOTID_FILE="${ASB_NC_BOOTID:-/proc/sys/kernel/random/boot_id}"
PSYROOT="${ASB_NC_PSYROOT:-${PSY%/*}}"
OPLUS="${ASB_NC_OPLUS:-/sys/class/oplus_chg/battery}"
LEARN="$STATE/night_charge.learn"
UNPLUG="$STATE/night_charge.unplug"
PLUG="$STATE/night_charge.plug"
LEAD="${ASB_NC_LEAD_MIN:-90}"
SMART_WAKE="${ASB_NC_SMART:-$STATE/smart_auth/charge_wake}"
NC_SOURCE=user
NC_LEARNED=none
TARGET=80
START_MIN=1320
END_MIN=360
NC_START=22:00
NC_END=06:00
NC_KIND=none
NC_NODE=""
NC_ENABLED=0
NC_CAPACITY=unknown
NC_CHARGING=unknown
NC_BATTERY_STATUS=unknown
NC_BOOT=unknown
L_KIND=""; L_ORIG=""; L_APPLIED=""; L_OWNED=""; L_BOOT=""
L_FOUND=0

_nc_cfg_key() {
  # Read the small config synchronously in the shell. A pipeline here used to turn a
  # transient fork/read failure into an empty value, silently restoring 22:00-06:00.
  # Preserve the old grammar: first exact key, optional leading whitespace, and spaces/CR
  # removed from its value. No background process or retry loop is introduced.
  [ -r "$CONF" ] || return 0
  _ck_key="$1"; _ck_cr="$(printf '\r')"
  while IFS= read -r _ck_line || [ -n "$_ck_line" ]; do
    case "$_ck_line" in *=*) ;; *) continue ;; esac
    _ck_name="${_ck_line%%=*}"
    while :; do
      case "$_ck_name" in [[:space:]]*) _ck_name="${_ck_name#?}" ;; *) break ;; esac
    done
    [ "$_ck_name" = "$_ck_key" ] || continue
    _ck_value="${_ck_line#*=}"; _ck_out=""
    while [ -n "$_ck_value" ]; do
      _ck_rest="${_ck_value#?}"
      _ck_char="${_ck_value%"$_ck_rest"}"
      _ck_value="$_ck_rest"
      case "$_ck_char" in ' '|"$_ck_cr") ;; *) _ck_out="$_ck_out$_ck_char" ;; esac
    done
    printf '%s\n' "$_ck_out"
    return 0
  done < "$CONF"
}
_nc_cfg() { _nc_cfg_key night_charge_enable; }
FULL_ONCE="$STATE/night_charge.full_once"
NC_MODE=night
NC_MARGIN=0
_nc_load_target() {
  case "$(_nc_cfg_key charge_limit_pct)" in 70|80|85|90) TARGET="$(_nc_cfg_key charge_limit_pct)" ;; *) TARGET=80 ;; esac
  case "$(_nc_cfg_key charge_limit_mode)" in always) NC_MODE=always; NC_MARGIN=3 ;; *) NC_MODE=night; NC_MARGIN=0 ;; esac
}
# Smart V8 stage 4 (R9): with night_charge_enable off, an accepted "charge to the wake time" makes
# the authority desk write the learned window here: the hold starts at the learned sleep time and
# ends early enough to top up to 100 % at the learned wake (earlier for an earlier alarm). The
# user's own switch, when on, always wins and this file is not read.
_nc_smart() {
  [ -f "$SMART_WAKE" ] || return 1
  _ss=""; _se=""
  while IFS='=' read -r _sk _sv; do
    case "$_sk" in start) _ss="$_sv" ;; end) _se="$_sv" ;; esac
  done < "$SMART_WAKE"
  _nc_num "$_ss" && _nc_num "$_se" || return 1
  [ "$_ss" -le 1439 ] && [ "$_se" -le 1439 ] && [ "$_ss" != "$_se" ] || return 1
  START_MIN="$_ss"; END_MIN="$_se"; NC_SOURCE=smart; NC_LEARNED=none
  NC_START="$(printf '%02d:%02d' $((_ss / 60)) $((_ss % 60)))"; NC_END="$(printf '%02d:%02d' $((_se / 60)) $((_se % 60)))"
  return 0
}
_nc_num() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
_nc_hm_min() {
  case "$1" in [0-1][0-9]:[0-5][0-9]|2[0-3]:[0-5][0-9]) ;; *) return 1 ;; esac
  _h="${1%%:*}"; _m="${1##*:}"
  printf '%s\n' "$((1$_h * 60 + 1$_m - 6100))"
}
_nc_load_window() {
  _s="$(_nc_cfg_key night_charge_start)"; _e="$(_nc_cfg_key night_charge_end)"
  [ -n "$_s" ] || _s=22:00
  [ -n "$_e" ] || _e=06:00
  _sm="$(_nc_hm_min "$_s")" || return 1
  _em="$(_nc_hm_min "$_e")" || return 1
  # Equal endpoints are rejected rather than silently becoming a 24-hour hold.
  [ "$_sm" != "$_em" ] || return 1
  START_MIN="$_sm"; END_MIN="$_em"; NC_START="$_s"; NC_END="$_e"
  NC_LEARNED=none
  if [ -f "$LEARN" ]; then
    _le="$(_nc_learned_end)"
    if _nc_num "$_le" && [ "$_le" != "$START_MIN" ]; then
      END_MIN="$_le"; NC_LEARNED="$(printf '%02d:%02d' $((_le / 60)) $((_le % 60)))"; NC_END="$NC_LEARNED"
    fi
  fi
  return 0
}
_nc_plugged() {
  for _pn in usb ac wireless dc; do [ "$(_nc_read "$PSYROOT/$_pn/online")" = 1 ] && return 0; done
  return 1
}
_nc_clock() {
  if [ -n "${ASB_NC_NOW_MIN:-}" ]; then echo "$ASB_NC_NOW_MIN ${ASB_NC_NOW_WK:-1}"; return 0; fi
  _ck="$(date +'%H %M %u' 2>/dev/null)"
  set -- $_ck
  case "$1$2$3" in ''|*[!0-9]*) return 1 ;; esac
  echo "$((1$1 * 60 + 1$2 - 6100)) $3"
}
_nc_learn_note() {
  [ -f "$LEARN" ] || return 0
  _pl=0; _nc_plugged && _pl=1
  _po="$(cat "$PLUG" 2>/dev/null)"
  [ "$_po" = "$_pl" ] && return 0
  echo "$_pl" > "$PLUG" 2>/dev/null
  [ "$_po" = 1 ] && [ "$_pl" = 0 ] || return 0
  _cl="$(_nc_clock)" || return 0
  set -- $_cl
  [ "$1" -ge 180 ] && [ "$1" -le 720 ] || return 0
  _wk=0; [ "$2" -ge 6 ] && _wk=1
  { [ -f "$UNPLUG" ] && tail -n 27 "$UNPLUG"; printf '%s|%s|%s\n' "$(date +%s)" "$1" "$_wk"; } > "$UNPLUG.tmp" 2>/dev/null && mv -f "$UNPLUG.tmp" "$UNPLUG"
}
_nc_learned_end() {
  [ -s "$UNPLUG" ] || { echo none; return 0; }
  _cl="$(_nc_clock)" || { echo none; return 0; }
  set -- $_cl
  _wk=0; [ "$2" -ge 6 ] && _wk=1
  awk -F'|' -v now="$(date +%s)" -v wk="$_wk" -v lead="$LEAD" '
    function med(a, n,   i, j, x) { for (i = 2; i <= n; i++) { x = a[i]; j = i - 1; while (j >= 1 && a[j] > x) { a[j + 1] = a[j]; j-- } a[j + 1] = x } return (n % 2) ? a[(n + 1) / 2] : int((a[n / 2] + a[n / 2 + 1]) / 2) }
    NF == 3 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && now - $1 <= 28 * 86400 { all[++na] = $2 + 0; if ($3 == wk) cls[++nc] = $2 + 0 }
    END {
      if (nc >= 4) m = med(cls, nc); else if (na >= 5) m = med(all, na); else { print "none"; exit }
      e = m - lead; if (e < 180) e = 180; if (e > 600) e = 600
      print e }' "$UNPLUG"
}
# Read by the shell itself: the authority desk asks for the status on every five-minute pass.
_nc_read() {
  _ncv=""; [ -r "$1" ] && { IFS= read -r _ncv < "$1"; } 2>/dev/null
  case "$_ncv" in *[!A-Za-z0-9_./:,+-]*) printf '%s\n' "$_ncv" | tr -d ' \r\n' ;; *) echo "$_ncv" ;; esac
}
_nc_boot() {
  _b="$(_nc_read "$BOOTID_FILE")"
  case "$_b" in ''|*[!A-Za-z0-9-]*) NC_BOOT=unknown ;; *) NC_BOOT="$_b" ;; esac
}
_nc_probe_battery() {
  NC_CAPACITY="$(_nc_read "$PSY/capacity")"
  _nc_num "$NC_CAPACITY" || NC_CAPACITY=unknown
  _s="$(_nc_read "$PSY/status")"
  case "$_s" in Charging|Full|Discharging|"Not charging") NC_BATTERY_STATUS="$_s" ;; *) NC_BATTERY_STATUS=unknown ;; esac
  case "$_s" in Charging|Full) NC_CHARGING=1 ;; Discharging|'Not charging') NC_CHARGING=0 ;; *) NC_CHARGING=unknown ;; esac
}
_nc_discover() {
  NC_KIND=none; NC_NODE=""
  # A percent stop threshold. charge_control_limit is a current-throttle level (its max is in
  # driver units, e.g. 3000000), so writing a percentage there throttled charging instead.
  _lim="$PSY/charge_control_end_threshold"
  _cur="$(_nc_read "$_lim")"
  if [ -f "$_lim" ] && [ -w "$_lim" ] && _nc_num "$_cur" && [ "$_cur" -ge 1 ] 2>/dev/null \
     && [ "$_cur" -le 100 ] && [ "$TARGET" -le 100 ]; then
    NC_KIND=limit; NC_NODE="$_lim"; return 0
  fi
  for _sk in switch mmi mmi_psy; do
    _sw="$(_nc_node_for "$_sk")"
    _cur="$(_nc_read "$_sw")"
    if [ -f "$_sw" ] && [ -w "$_sw" ]; then
      case "$_cur" in 0|1) NC_KIND="$_sk"; NC_NODE="$_sw"; return 0 ;; esac
    fi
  done
  return 1
}
_nc_node_for() {
  case "$1" in
    limit) printf '%s\n' "$PSY/charge_control_end_threshold" ;;
    switch) printf '%s\n' "$PSY/charging_enabled" ;;
    mmi) printf '%s\n' "$OPLUS/mmi_charging_enable" ;;
    mmi_psy) printf '%s\n' "$PSY/mmi_charging_enable" ;;
    *) return 1 ;;
  esac
}
_nc_is_switch() { case "$1" in switch|mmi|mmi_psy) return 0 ;; esac; return 1; }
_nc_ledger_load() {
  L_KIND=""; L_ORIG=""; L_APPLIED=""; L_OWNED=""; L_BOOT=""; L_FOUND=0
  [ -f "$LEDGER" ] || return 1
  while IFS='=' read -r _k _v; do
    case "$_k" in
      kind) L_KIND="$_v" ;; original) L_ORIG="$_v" ;; applied) L_APPLIED="$_v" ;;
      owned) L_OWNED="$_v" ;; boot) L_BOOT="$_v" ;;
    esac
  done < "$LEDGER"
  case "$L_KIND" in limit|switch|mmi|mmi_psy) ;; *) return 1 ;; esac
  _nc_num "$L_ORIG" && _nc_num "$L_APPLIED" || return 1
  case "$L_OWNED" in 0|1) ;; *) return 1 ;; esac
  L_FOUND=1
  return 0
}
_nc_ledger_save() {
  mkdir -p "$STATE" 2>/dev/null || return 1
  [ ! -d "$LEDGER" ] || return 1
  _tmp="$LEDGER.tmp.$$"
  {
    echo 'version=1'
    echo "kind=$1"
    echo "original=$2"
    echo "applied=$3"
    echo "owned=$4"
    echo "boot=$NC_BOOT"
  } > "$_tmp" 2>/dev/null && mv -f "$_tmp" "$LEDGER" 2>/dev/null
}
_nc_mark_external() { _nc_ledger_save "$L_KIND" "$L_ORIG" "$L_APPLIED" 0; }
_nc_status() {
  _state="$1"
  _out="version=1
enabled=$NC_ENABLED
state=$_state
result=$_state
interface=$NC_KIND
capacity=$NC_CAPACITY
charging=$NC_CHARGING
target=$TARGET
window=$NC_START-$NC_END
source=$NC_SOURCE
mode=$NC_MODE"
  _old="$(cat "$STATUS" 2>/dev/null)"
  if [ "$_old" != "$_out" ]; then
    mkdir -p "$STATE" 2>/dev/null || true
    _tmp="$STATUS.tmp.$$"
    printf '%s\n' "$_out" > "$_tmp" 2>/dev/null && mv -f "$_tmp" "$STATUS" 2>/dev/null
  fi
  printf '%s\n' "$_out"
}
_nc_window() {
  [ "$NC_MODE" = always ] && [ "$NC_SOURCE" = user ] && return 0
  if [ -n "${ASB_NC_NOW_MIN:-}" ]; then
    _now="$ASB_NC_NOW_MIN"
  else
    _hm="$(date +'%H %M' 2>/dev/null)"
    _h="${_hm%% *}"; _m="${_hm##* }"
    case "$_h$_m" in ''|*[!0-9]*) return 1 ;; esac
    _now=$((1$_h * 60 + 1$_m - 6100))
  fi
  _nc_num "$_now" && [ "$_now" -le 1439 ] 2>/dev/null || return 1
  if [ "$START_MIN" -lt "$END_MIN" ]; then
    [ "$_now" -ge "$START_MIN" ] && [ "$_now" -lt "$END_MIN" ]
  else
    [ "$_now" -ge "$START_MIN" ] || [ "$_now" -lt "$END_MIN" ]
  fi
}
_nc_stale_boot() {
  _nc_ledger_load || return 1
  [ "$L_BOOT" != unknown ] && [ "$NC_BOOT" != unknown ] && [ "$L_BOOT" != "$NC_BOOT" ]
}
# Release only a node that still reads the exact value ASB wrote.
_nc_release() {
  _nc_ledger_load || { echo none; return 0; }
  _node="$(_nc_node_for "$L_KIND")" || { echo invalid; return 0; }
  [ "$L_OWNED" = 1 ] || { rm -f "$LEDGER" 2>/dev/null; echo external; return 0; }
  # An older build's "limit" ledger held a charge_control_limit value, not a percent: that
  # node goes back too (a hot install keeps the boot) while it still reads ASB's value.
  if [ "$L_KIND" = limit ] && { [ "$L_ORIG" -lt 1 ] || [ "$L_ORIG" -gt 100 ]; } 2>/dev/null; then
    _old="$PSY/charge_control_limit"
    if [ -w "$_old" ] && [ "$(_nc_read "$_old")" = "$L_APPLIED" ]; then
      printf '%s\n' "$L_ORIG" > "$_old" 2>/dev/null
      [ "$(_nc_read "$_old")" = "$L_ORIG" ] || { echo failed; return 0; }
      rm -f "$LEDGER" 2>/dev/null; echo restored; return 0
    fi
    rm -f "$LEDGER" 2>/dev/null; echo external; return 0
  fi
  [ -n "$_node" ] && [ -f "$_node" ] && [ -w "$_node" ] || { echo failed; return 0; }
  _cur="$(_nc_read "$_node")"
  if [ "$_cur" != "$L_APPLIED" ]; then
    _nc_mark_external
    echo external
    return 0
  fi
  printf '%s\n' "$L_ORIG" > "$_node" 2>/dev/null || { echo failed; return 0; }
  _back="$(_nc_read "$_node")"
  [ "$_back" = "$L_ORIG" ] || { echo failed; return 0; }
  rm -f "$LEDGER" 2>/dev/null
  echo restored
}
_nc_apply_new() {
  _kind="$1"; _node="$2"; _want="$3"
  _orig="$(_nc_read "$_node")"
  _nc_num "$_orig" || { _nc_status unknown; return 0; }
  if [ "$_orig" != "$_want" ]; then
    printf '%s\n' "$_want" > "$_node" 2>/dev/null || { _nc_status write_failed; return 0; }
    _back="$(_nc_read "$_node")"
    if [ "$_back" != "$_want" ]; then
      printf '%s\n' "$_orig" > "$_node" 2>/dev/null || true
      _nc_status write_failed
      return 0
    fi
  fi
  if ! _nc_ledger_save "$_kind" "$_orig" "$_want" 1; then
    [ "$_orig" = "$_want" ] || printf '%s\n' "$_orig" > "$_node" 2>/dev/null || true
    _nc_status write_failed
    return 0
  fi
  _nc_status holding
}
_nc_reconcile() {
  _nc_learn_note
  _nc_load_target
  NC_ENABLED=0
  [ "$(_nc_cfg)" = 1 ] && NC_ENABLED=1
  _window_ok=1; _nc_load_window || _window_ok=0
  if [ "$NC_ENABLED" != 1 ] && _nc_smart; then NC_ENABLED=1; _window_ok=1; fi
  _nc_probe_battery
  _nc_boot
  _nc_discover || true
  if _nc_stale_boot; then
    # sysfs is boot-scoped; never carry ownership into a new boot.
    rm -f "$LEDGER" 2>/dev/null
  fi
  if [ "$NC_ENABLED" != 1 ]; then
    rm -f "$FULL_ONCE" 2>/dev/null
    _r="$(_nc_release)"
    case "$_r" in failed|invalid) _nc_status restore_failed ;; *) _nc_status off ;; esac
    return 0
  fi
  if [ -f "$FULL_ONCE" ]; then
    if _nc_plugged; then
      _r="$(_nc_release)"
      case "$_r" in failed|invalid) _nc_status restore_failed ;; *) _nc_status full_once ;; esac
      return 0
    fi
    rm -f "$FULL_ONCE" 2>/dev/null
  fi
  [ "$NC_MODE" = always ] && [ "$NC_SOURCE" = user ] && _window_ok=1
  if [ "$_window_ok" != 1 ]; then
    # A malformed/equal window must never strand ASB's previous hold.
    _r="$(_nc_release)"
    case "$_r" in failed|invalid) _nc_status restore_failed ;; *) _nc_status invalid_window ;; esac
    return 0
  fi
  if ! _nc_window; then
    _r="$(_nc_release)"
    case "$_r" in failed|invalid) _nc_status restore_failed ;; *) _nc_status released ;; esac
    return 0
  fi
  if [ "$NC_KIND" = none ]; then
    if _nc_ledger_load && [ "$L_OWNED" = 1 ]; then _nc_status restore_failed; else _nc_status not_exposed; fi
    return 0
  fi
  if _nc_ledger_load; then
    [ "$L_KIND" = "$NC_KIND" ] || { _nc_status external_change; return 0; }
    # Whoever moved the charge switch keeps it for as long as that charger stays connected. With the
    # charger gone the session is over - a driver that puts its switch back at unplug is no owner -
    # and the limit the user chose starts afresh with the next one; in "always" mode no window ever
    # ends to clear this record.
    if _nc_is_switch "$L_KIND" && [ "$NC_BATTERY_STATUS" = Discharging ] && ! _nc_plugged \
       && { [ "$L_OWNED" != 1 ] || [ "$(_nc_read "$NC_NODE")" != "$L_APPLIED" ]; }; then
      rm -f "$LEDGER" 2>/dev/null
      _nc_status waiting
      return 0
    fi
    [ "$L_OWNED" = 1 ] || { _nc_status external_change; return 0; }
    _cur="$(_nc_read "$NC_NODE")"
    if [ "$_cur" != "$L_APPLIED" ]; then
      _nc_mark_external
      _nc_status external_change
      return 0
    fi
    # Discharging is an explicit unplug indication. "Not charging" is not: it is
    # also the normal result of our own limit/switch and must not cause a release/
    # apply oscillation on the next maintenance tick.
    _unplug=0
    if [ "$NC_BATTERY_STATUS" = Discharging ]; then
      _unplug=1
      _nc_is_switch "$NC_KIND" && _nc_plugged && _unplug=0
    fi
    if [ "$_unplug" = 1 ] || \
       { _nc_is_switch "$NC_KIND" && [ "$NC_CAPACITY" = unknown ]; } || \
       { _nc_is_switch "$NC_KIND" && [ "$NC_CAPACITY" != unknown ] \
         && [ "$NC_CAPACITY" -lt $(( TARGET - NC_MARGIN )) ] 2>/dev/null; }; then
      _r="$(_nc_release)"
      case "$_r" in restored|external|none) _nc_status waiting ;; *) _nc_status restore_failed ;; esac
    else
      _nc_status holding
    fi
    return 0
  fi
  if [ "$NC_CHARGING" != 1 ]; then
    _r="$(_nc_release)"
    case "$_r" in failed|invalid) _nc_status restore_failed ;; *) _nc_status waiting ;; esac
    return 0
  fi
  if [ "$NC_KIND" = limit ]; then
    _nc_apply_new limit "$NC_NODE" "$TARGET"
    return 0
  fi
  if [ "$NC_CAPACITY" = unknown ]; then _nc_status unknown; return 0; fi
  if [ "$NC_CAPACITY" -lt "$TARGET" ] 2>/dev/null; then _nc_status waiting; return 0; fi
  _nc_apply_new "$NC_KIND" "$NC_NODE" 0
}
_nc_status_only() {
  _nc_load_target
  NC_ENABLED=0
  [ "$(_nc_cfg)" = 1 ] && NC_ENABLED=1
  _window_ok=1; _nc_load_window || _window_ok=0
  if [ "$NC_ENABLED" != 1 ] && _nc_smart; then NC_ENABLED=1; _window_ok=1; fi
  _nc_probe_battery
  _nc_discover || true
  _st=unknown
  if [ -f "$STATUS" ]; then
    _st="$(grep -E '^state=' "$STATUS" 2>/dev/null | head -1 | sed 's/.*=//')"
    _if="$(grep -E '^interface=' "$STATUS" 2>/dev/null | head -1 | sed 's/.*=//')"
    case "$_st" in ''|*[!a-z_]*) _st=unknown ;; esac
    case "$_if" in limit|switch|mmi|mmi_psy) NC_KIND="$_if" ;; esac
  elif [ "$NC_ENABLED" = 1 ] && [ "$NC_KIND" = none ]; then
    _st=not_exposed
  fi
  if [ "$NC_ENABLED" = 1 ]; then
    [ "$_st" = off ] && _st=unknown
    # An invalid interval must not hide an earlier failed restore: the kernel node
    # may still be owned by ASB even though no new hold can be reconciled.
    [ "$NC_MODE" = always ] && [ "$NC_SOURCE" = user ] && _window_ok=1
    if [ "$_st" != restore_failed ] && [ "$_window_ok" != 1 ]; then
      _st=invalid_window
    fi
  else
    # A failed handback remains visible after the toggle is off; hiding it behind
    # a calm "off" badge would leave the user unaware of a still-owned node.
    case "$_st" in restore_failed) : ;; *) _st=off ;; esac
  fi
  printf '%s\n' "version=1" "enabled=$NC_ENABLED" "state=$_st" "result=$_st" \
    "interface=$NC_KIND" "capacity=$NC_CAPACITY" "charging=$NC_CHARGING" \
    "target=$TARGET" "window=$NC_START-$NC_END" "learn=$( [ -f "$LEARN" ] && echo 1 || echo 0)" "learned_end=$NC_LEARNED" \
    "unplug_samples=$( [ -s "$UNPLUG" ] && wc -l < "$UNPLUG" | tr -d ' ' || echo 0)" "source=$NC_SOURCE" \
    "mode=$NC_MODE" "full_once=$( [ -f "$FULL_ONCE" ] && echo 1 || echo 0)"
}
case "${1:-apply}" in
  status) _nc_status_only ;;
  probe)
    _nc_load_target
    _nc_discover || { echo 'absent|no_standard_charge_node'; exit 1; }
    _pr_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_probe.sh" spec "node:$NC_NODE" 2>/dev/null)"
    [ -n "$_pr_out" ] || _pr_out='error|probe_helper_missing'
    echo "$_pr_out"
    case "$_pr_out" in ok\|*) exit 0 ;; *) exit 1 ;; esac
    ;;
  full-once)
    mkdir -p "$STATE" 2>/dev/null || true
    _nc_plugged || { echo 'result=not_plugged'; exit 0; }
    true > "$FULL_ONCE" && echo 'result=full_once' || { echo 'result=failed'; exit 1; }
    exec sh "$0" apply >/dev/null 2>&1
    ;;
  learn)
    mkdir -p "$STATE" 2>/dev/null || true
    case "${2:-}" in
      on) true > "$LEARN" && echo 'result=on' ;;
      off) rm -f "$LEARN" "$PLUG" 2>/dev/null; echo 'result=off' ;;
      *) echo 'result=bad_request'; exit 2 ;;
    esac ;;
  apply|tick|restore)
    mkdir -p "$STATE" 2>/dev/null || true
    if ! mkdir "$LOCK" 2>/dev/null; then
      NC_ENABLED=0; [ "$(_nc_cfg)" = 1 ] && NC_ENABLED=1
      _nc_load_window || true
      _nc_probe_battery; _nc_discover || true; _nc_status unknown
      exit 0
    fi
    trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT HUP INT TERM
    if [ "$1" = restore ]; then
      NC_ENABLED=0; _nc_load_window || true; _nc_probe_battery; _nc_boot; _nc_discover || true
      if _nc_stale_boot; then rm -f "$LEDGER" 2>/dev/null; fi
      _r="$(_nc_release)"
      case "$_r" in failed|invalid) _nc_status restore_failed ;; *) _nc_status off ;; esac
    else
      _nc_reconcile
    fi
    ;;
  *) echo 'usage: asb_night_charge.sh apply|tick|status|restore|probe|full-once' >&2; exit 2 ;;
esac
