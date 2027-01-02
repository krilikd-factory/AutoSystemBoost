#!/system/bin/sh
# smart_dynamic_tune.sh — Smart Mode runtime tuner.

case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
set -u

# Config reader. The Wi-Fi power-save block below called _cfg, which this script never
# defined: the call failed with "_cfg: not found", the mode read as empty, and
# wifi_powersave=screen_off/always never took effect - found by running the tuner under a
# built mksh with the module present.
# Evolution plan E5: a night experiment's setting (runtime/asb_evolution_night.sh) stands in for
# the configured one while the screen is off - only for the keys a night knob owns, only inside
# the night_arm's window, never in Safe mode. EVN_CFG holds it; the screen coming on removes it
# before anything below reads a key, so every restore runs on the user's own setting.
EVN_CFG="${ASB_EVN_CFG:-/dev/.asb/evo_night_cfg}"
EVN_ARM="${ASB_EVN_ARM:-/data/adb/asb/evolution/night_arm}"
EVN_ON="${ASB_EVN_ON:-/data/adb/asb/evolution/night_on}"
EVN_APP="${ASB_EVN_APPLIED:-/dev/.asb/evo_night_applied}"
# The keys this script reads, taken from the config once per run (each look used to be grep, head,
# sed and tr); the first line of a key counts.
_cfg_all="$(grep -E '^[[:space:]]*(wifi_powersave|net_screen_off_lte|mglru_mode|io_scheduler|net_txqueue)=' \
  "${ASB_CONF:-/data/adb/modules/AutoSystemBoost/config/governor.conf}" 2>/dev/null)"
_cfg() {
  if [ -s "$EVN_CFG" ]; then
    _ov="$(grep -m1 "^$1=" "$EVN_CFG" 2>/dev/null | sed 's/.*=//' | tr -d ' \r')"
    [ -n "$_ov" ] && { printf '%s\n' "$_ov"; return 0; }
  fi
  case "$1" in wifi_powersave|net_screen_off_lte|mglru_mode|io_scheduler|net_txqueue) : ;; *) return 1 ;; esac
  _cl="
$_cfg_all
"
  while :; do
    case "$_cl" in *"$1="*) : ;; *) return 0 ;; esac
    _cb="${_cl%%"$1="*}"; _cl="${_cl#*"$1="}"
    # the key starts its line: only blanks since the last line break
    case "${_cb##*
}" in *[!\ \	]*) continue ;; esac
    break
  done
  _cv="${_cl%%
*}"; _cv="${_cv##*=}"
  case "$_cv" in *[!a-z0-9_-]*) _cv="$(printf '%s' "$_cv" | tr -d ' \r')" ;; esac
  printf '%s\n' "$_cv"
}
# 16.12: a Smart "radio" grant (asb_smart_authority.sh) turns the user's off into screen_off.
_wps_mode() {
  _wm="$(_cfg wifi_powersave)"
  [ "${_wm:-off}" = off ] && [ -f "${ASB_RADIO_GRANT:-/data/adb/asb/smart_auth/radio_wifi}" ] && _wm=screen_off
  printf '%s\n' "$_wm"
}

HINT="${1:-2}"
THERM="${2:-0}"
SCREEN="${3:-1}"
MODE="${4:-smart}"

_evn_field() { printf '%s\n' "$1" | tr '|' '\n' | sed -n "s/^$2=//p" | head -n 1; }
# Why this screen-off did or did not run the night's setting - one line for asbdiag; nights
# that did not count used to leave no trace of the reason.
EVN_WHY="${ASB_EVN_WHY:-/dev/.asb/evo_night_why}"
_evn_why() { printf 'why=%s|ts=%s\n' "$1" "${_en:-0}" > "$EVN_WHY" 2>/dev/null; return 0; }
_evn_set() {
  rm -f "$EVN_CFG" "$EVN_APP" 2>/dev/null
  [ "$SCREEN" = "0" ] || return 0
  [ -f "$EVN_ON" ] || return 0
  _en="$(date +%s 2>/dev/null)"
  [ ! -f /dev/.asb/safe_mode ] || { _evn_why safe_mode; return 0; }
  _el="$(head -n 1 "$EVN_ARM" 2>/dev/null)"
  case "$_el" in night1\|*) : ;; *) _evn_why no_plan; return 0 ;; esac
  _ek="$(_evn_field "$_el" key)"; _ev="$(_evn_field "$_el" value)"
  _ef="$(_evn_field "$_el" from)"; _eu="$(_evn_field "$_el" until)"
  case "$_ek=$_ev" in
    net_screen_off_lte=0|net_screen_off_lte=1|wifi_powersave=off|wifi_powersave=screen_off) : ;;
    *) _evn_why bad_plan; return 0 ;;
  esac
  case "$_ef$_eu$_en" in ''|*[!0-9]*) _evn_why bad_plan; return 0 ;; esac
  # The planner writes tomorrow night's window when a night is closed. A night that left no
  # line (the phone on the charger, under three hours with the screen off, switched off) closes
  # nothing, so the window stayed yesterday's and the following night ran without its setting
  # and could not count: on one phone every night after a gap was lost that way. The same
  # window repeats each night until the planner writes the next (two weeks at most).
  if [ "$_en" -ge "$_eu" ] && [ $((_en - _eu)) -lt 1209600 ]; then
    _ed=$(( (_en - _eu) / 86400 + 1 ))
    _eu=$((_eu + _ed * 86400)); _ef=$((_eu - 43200))
  fi
  [ "$_en" -ge "$_ef" ] && [ "$_en" -lt "$_eu" ] || { _evn_why outside_window; return 0; }
  # The setting the experiment compares against is the user's own. Changed since the plan was
  # made (by hand, by a preset), the user's new choice stands tonight and the planner starts
  # over from it at its next close.
  _ec="$(_evn_field "$_el" champ)"
  if [ -n "$_ec" ]; then
    _eo="$(_cfg "$_ek")"
    case "$_ek" in
      net_screen_off_lte) [ "$_eo" = 1 ] || _eo=0 ;;
      wifi_powersave) case "$_eo" in screen_off|always|live) : ;; *) _eo=off ;; esac ;;
    esac
    [ "$_eo" = "$_ec" ] || { _evn_why setting_changed; return 0; }
  fi
  mkdir -p "${EVN_CFG%/*}" 2>/dev/null
  printf '%s=%s\n' "$_ek" "$_ev" > "$EVN_CFG" 2>/dev/null || { _evn_why write_failed; return 0; }
  printf 'exp=%s|arm=%s|ts=%s\n' "$(_evn_field "$_el" exp)" "$(_evn_field "$_el" arm)" "$_en" > "$EVN_APP" 2>/dev/null
  _evn_why applied
}
_evn_set

writef() {
  [ "$MODE" = manual ] && return 0
  [ -w "$1" ] || return 0
  # Already there: not written again. A repeated nr_requests freezes and drains the queue on some
  # kernels, and this ran over every block device on every app change.
  _rd "$1" && [ "$_f" = "$2" ] && return 0
  echo "$2" > "$1" 2>/dev/null || true
}

# L12: one run at a time wins - the newest. The governor starts this script in the background
# on every screen change; a quick off/on (a glance) started a screen-off run and, seconds
# later, a screen-on one. The OP15 asbdiag at 01:58 read the screen on with the screen-off
# choices still in force (I/O queue none, BORE 0): the slower screen-off run finished last.
# Each run stamps its generation; a run that finds a newer stamp at the next section stops,
# leaving every node to the newer run. Without a writable stamp nothing is skipped.
SDT_GEN="${ASB_SDT_GEN:-/dev/.asb/sdt_gen}"
# One small file into _f, white space at the ends aside. $(<file) is built into Android's shell and
# starts no process; "read" is not a substitute, /proc/sys gives it only the first digit.
_rd() {
  _f=""; [ -r "$1" ] || return 1
  case "${KSH_VERSION:-}" in *KSH*) { _f="$(<"$1")"; } 2>/dev/null ;; *) _f="$(cat "$1" 2>/dev/null)" ;; esac
  return 0
}
_sdt_me="$$:$HINT:$THERM:$SCREEN"
_sdt_gen_ok=0
_rd "$SDT_GEN"; _sdt_prev="${_f%%:*}"
{ { [ -d "${SDT_GEN%/*}" ] || mkdir -p "${SDT_GEN%/*}"; } && printf '%s\n' "$_sdt_me" > "$SDT_GEN"; } 2>/dev/null && _sdt_gen_ok=1
_sdt_stale() { [ "$_sdt_gen_ok" = 1 ] && { _rd "$SDT_GEN"; [ "$_f" != "$_sdt_me" ]; }; }
# The older run may be inside a section; it stops at the next one. Wait for it (8 s at most)
# so its last write cannot land after ours.
case "$_sdt_prev" in
  ''|*[!0-9]*) : ;;
  *) if [ "$_sdt_gen_ok" = 1 ] && [ "$_sdt_prev" != "$$" ]; then
       _sdt_w=0
       while [ "$_sdt_w" -lt 8 ] && kill -0 "$_sdt_prev" 2>/dev/null; do sleep 1; _sdt_w=$((_sdt_w + 1)); done
     fi ;;
esac

# The KRILIKD wakeup blocker's "only while the screen is off" list. The five-minute pass of
# service.sh was the only thing that looked at it between boots, and its sleep counts awake
# time: the better a phone slept, the later in the night the list went live, and after the
# unlock it stayed for minutes of use. The governor runs this script on every screen change, so
# the list follows the screen here; that pass stays the safety net. After the wait above, so
# the newest screen state is written last. Without such rules, or once the list for this
# screen state is in force, it is a file test and no process.
WBM="${ASB_WAKEUP_MODE_STATE:-/dev/.asb/wakeup_blocker_mode}"
_wb_screen_rules() {
  _wbd="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
  [ -s "${ASB_WAKEUP_SLEEP_POLICY:-$_wbd/config/wakeup_blocklist_sleep.conf}" ] || return 0
  [ -w "${ASB_WAKEUP_BLOCKLIST_NODE:-/sys/kernel/asb_wakeup/blocklist}" ] || return 0
  [ ! -f "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ] && [ -f "$_wbd/runtime/asb_wakeup_blocker.sh" ] || return 0
  case "$SCREEN" in 0) _wbs=off ;; *) _wbs=on ;; esac
  _wbm=""; [ -r "$WBM" ] && read -r _wbm < "$WBM" 2>/dev/null
  case "$_wbm" in "$_wbs|"*) return 0 ;; esac
  MODDIR="$_wbd" ASB_WAKEUP_SCREEN_STATE="$_wbs" sh "$_wbd/runtime/asb_wakeup_blocker.sh" apply auto >/dev/null 2>&1
  return 0
}
_sdt_stale || _wb_screen_rules

# Smart V8 (T5) helpers begin
# Smart's memory policy (src/asb_memory.h) only CHOOSES: a trial value or a kept winner per RAM
# size, in /dev/.asb/smart_mem_choice, written only after the report period and with the yes
# (the desk class on Autopilot, or smart_memory=2). This script stays the owner - it applies the choice, reads it back and puts its own
# value back when the file is gone. Smart mode only (writef does nothing in manual mode).
SMC_FILE="${ASB_SMC_FILE:-/dev/.asb/smart_mem_choice}"
SMC_WBASE="${ASB_SMC_WBASE:-/data/adb/asb/wmark_smart_base}"
SMC_WNODE="${ASB_SMC_WNODE:-/proc/sys/vm/watermark_scale_factor}"
_smc() { [ -s "$SMC_FILE" ] || return 0; sed -n "s/^$1=//p" "$SMC_FILE" 2>/dev/null | head -n 1 | tr -dc '0-9-'; }
# Screen on: Smart's watermark_scale_factor (10..300) over the profile's; "base written" kept so
# the profile's own value comes back - unless someone else changed the node since.
_t5_wmark() {
  [ "$MODE" = manual ] && return 0
  [ -w "$SMC_WNODE" ] || return 0
  [ -s "$SMC_FILE" ] || [ -s "$SMC_WBASE" ] || return 0   # nothing chosen, nothing to give back
  _tw="$(_smc watermark_on)"
  _tn="$(tr -dc '0-9' < "$SMC_WNODE" 2>/dev/null)"
  _tb=''; _tl=''
  [ -s "$SMC_WBASE" ] && read -r _tb _tl < "$SMC_WBASE" 2>/dev/null
  _tb="${_tb:-}"; _tl="${_tl:-}"
  case "$_tw" in ''|*[!0-9]*) _tw='' ;; *) { [ "$_tw" -ge 10 ] && [ "$_tw" -le 300 ]; } || _tw='' ;; esac
  if [ -n "$_tw" ]; then
    case "$_tb" in ''|*[!0-9]*) _tb="$_tn" ;; esac
    case "$_tl" in ''|*[!0-9]*) : ;; *) [ "$_tn" = "$_tl" ] || _tb="$_tn" ;; esac
    [ "$_tn" = "$_tw" ] || writef "$SMC_WNODE" "$_tw"
    _tr="$(tr -dc '0-9' < "$SMC_WNODE" 2>/dev/null)"
    [ "$_tr" = "$_tw" ] && printf '%s %s\n' "$_tb" "$_tw" > "$SMC_WBASE" 2>/dev/null
  elif [ -n "$_tb" ]; then
    case "$_tb" in *[!0-9]*) : ;; *) [ "$_tn" = "$_tl" ] && writef "$SMC_WNODE" "$_tb" ;; esac
    rm -f "$SMC_WBASE" 2>/dev/null
  fi
  return 0
}
# Smart V8 (T5) helpers end

_sdt_stale && exit 0
# I/O tuning: read_ahead_kb + nr_requests per scenario.
case "$HINT" in
  4) ra=512; nrq=256 ;;   # gaming
  3) ra=384; nrq=192 ;;   # heavy
  2) ra=192; nrq=128 ;;   # medium
  1) ra=96;  nrq=64  ;;   # light
  *) ra=64;  nrq=64  ;;   # idle
esac
# Screen off drops readahead further regardless of hint.
[ "$SCREEN" = "0" ] && { ra=48; nrq=64; }

# A hot phone gets the short queue at once: it used to be given the scenario's here and the short
# one at the end of the same run. Mapped volumes (dm-*) keep the scenario's, as before.
for b in "${ASB_SDT_BLOCK:-/sys/block}"/sd* "${ASB_SDT_BLOCK:-/sys/block}"/mmcblk* "${ASB_SDT_BLOCK:-/sys/block}"/dm-*; do
  [ -d "$b/queue" ] || continue
  _rd "$b/queue/rotational"; [ "$_f" = 1 ] && continue
  case "$THERM:${b##*/}" in
    2:sd*|2:mmcblk*) writef "$b/queue/read_ahead_kb" 64; writef "$b/queue/nr_requests" 64 ;;
    *) writef "$b/queue/read_ahead_kb" "$ra"; writef "$b/queue/nr_requests" "$nrq" ;;
  esac
done

if [ "$MODE" != manual ] && [ "$(_cfg mglru_mode)" = smart ]; then
  # Always 7. arm64 has no non-leaf young bit (4), so the former light step of 5 left 0x0001: it
  # switched the page-table walk (2) off, also on phones whose kernel starts with it on
  # (OnePlus 15: 0x0003 at boot). 7 reads back 0x0003 there. One value also means one write.
  _lg=7
  _kc_mod="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
  _lgn="${ASB_MGLRU_ENABLED_NODE:-/sys/kernel/mm/lru_gen/enabled}"
  _lgf="${ASB_MGLRU_MEMO_DIR:-/dev/.asb}/lru_gen_took_$_lg"
  _rd "$_lgf"; _lgt="$_f"
  _rd "$_lgn"; _lgc="$_f"
  if [ -r "$_kc_mod/runtime/asb_kernel_controls.sh" ] && { [ -z "$_lgc" ] || [ "$_lgc" != "$_lgt" ]; }; then
    _kc_result="$(MODDIR="$_kc_mod" ASB_CONF="${ASB_CONF:-$_kc_mod/config/governor.conf}" \
      sh "$_kc_mod/runtime/asb_kernel_controls.sh" apply mglru_mode "$_lg" 2>/dev/null || true)"
    case "$_kc_result" in
      mglru_mode\|applied\|*)
        cat "$_lgn" > "$_lgf" 2>/dev/null || true
        ;;
      mglru_mode\|readback_mismatch\|*\|0x0001\|*)
        # A kernel that keeps only the core bit answers 0x0001. Memoize that stable answer only;
        # write_failed/baseline_failed/other mismatches must be retried.
        cat "$_lgn" > "$_lgf" 2>/dev/null || true
        ;;
    esac
  fi
fi

_sdt_stale && exit 0
# I/O scheduler: only Smart + Auto is scenario-owned. Gaming/heavy prefer ADIOS,
# ordinary screen-on work prefers Kyber, idle prefers mq-deadline, and screen-off
# tries the minimal none queue first with only runtime-discovered fallbacks.
# The registered helper performs discovery, per-device baselines and readback. Explicit
# manual schedulers, including experimental BFQ, never enter this branch.
if [ "$MODE" != manual ] && [ "$(_cfg io_scheduler)" = auto ]; then
  _ios_mod="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
  _rd "$_ios_mod/current_profile"; _ios_profile="${_f%%[!a-z_]*}"
  if [ "$_ios_profile" = smart ] && [ -r "$_ios_mod/runtime/asb_io_scheduler.sh" ]; then
    MODDIR="$_ios_mod" ASB_CONF="${ASB_CONF:-$_ios_mod/config/governor.conf}" ASB_PROFILE=smart \
      sh "$_ios_mod/runtime/asb_io_scheduler.sh" smart "$HINT" "$SCREEN" >/dev/null 2>&1 || true
  fi
fi

_sdt_stale && exit 0
if [ "$MODE" != manual ] && [ -r "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_kernel_controls.sh" ]; then
  MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}" ASB_CONF="${ASB_CONF:-${MODDIR:-/data/adb/modules/AutoSystemBoost}/config/governor.conf}" \
    sh "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_kernel_controls.sh" smart "$HINT" "$THERM" "$SCREEN" >/dev/null 2>&1
fi

_sdt_stale && exit 0
# Only an explicit Smart network-queue selection is scenario-owned. The queue
# returns to its captured value outside an active, cool game. Do no work while
# its desired phase is unchanged; manual network choices remain untouched.
{
  _ns_mod="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
  _rd "$_ns_mod/current_profile"; _ns_profile="${_f%%[!a-z_]*}"
  _ns_file="${ASB_NET_SMART_PHASE_FILE:-/dev/.asb/net_smart_phase}"
  _ns_phase=idle
  if [ "$MODE" != manual ] && [ "$_ns_profile" = smart ] && [ "$HINT" = 4 ] && [ "$THERM" = 0 ] && [ "$SCREEN" = 1 ]; then _ns_phase=game; fi
  _rd "$_ns_file"
  if [ "$_f" != "$_ns_phase" ]; then
    mkdir -p "$(dirname "$_ns_file")" 2>/dev/null || true
    if printf '%s\n' "$_ns_phase" > "$_ns_file" 2>/dev/null && [ "$(_cfg net_txqueue)" = smart ]; then
      MODDIR="$_ns_mod" ASB_CONF="${ASB_CONF:-$_ns_mod/config/governor.conf}" sh "$_ns_mod/runtime/asb_net_offload.sh" >/dev/null 2>&1 || true
    fi
  fi
}

_sdt_stale && exit 0
# The camera guard owns the VM knobs while a capture is streaming: it lowers swappiness for the
# duration and restores exactly what it found.
_cam_guard=0
[ -f /dev/.asb/camera_guard ] && _cam_guard=1

# VM dirty limits — favour aggressive flushing on screen-off + cool device so writeback
# completes during idle and doesn't bite during the next session.
#
# dirty_ratio and dirty_bytes are MUTUALLY EXCLUSIVE in the kernel: writing one zeroes the
# other (mm/page-writeback.c).
# service.sh's apply_vm deliberately picks the BYTES family where the device offers it - it
# even zeroes the ratios on purpose to switch modes - so writing ratios here silently destroyed
# the profile's byte limits on the first tuner run and reverted the device to the percentage
# model.
_dirty_mode="ratio"
if [ -r /proc/sys/vm/dirty_bytes ]; then
  _rd /proc/sys/vm/dirty_bytes; _db_cur="$_f"
  case "$_db_cur" in ''|0) : ;; *) _dirty_mode="bytes" ;; esac
fi

if [ "$_cam_guard" = "0" ]; then
  if [ "$SCREEN" = "0" ]; then
    if [ "$_dirty_mode" = "bytes" ]; then
      writef /proc/sys/vm/dirty_bytes 268435456
      writef /proc/sys/vm/dirty_background_bytes 67108864
    else
      writef /proc/sys/vm/dirty_ratio 40
      writef /proc/sys/vm/dirty_background_ratio 10
    fi
    writef /proc/sys/vm/laptop_mode 1
    # Wi-Fi power save on while the screen is off.
    #
    # The radio otherwise stays fully awake between beacons. Power save lets it sleep in
    # the gaps and wake on the beacon, which is what the mode exists for - the trade is
    # a few milliseconds of extra latency on the first packet, invisible with the screen
    # off and material to nothing running there.
    #
    # Only for profiles that left it at auto: battery already forces it on and
    # performance deliberately forces it off, and neither choice should be overridden
    # from here. Restored on wake by the branch below, using its own marker and baseline.
    # Driven by the wifi_powersave tweak now, not by profile alone.
    #
    #   off        - do nothing, the shipped default
    #   screen_off - sleep the radio between beacons while the display is off
    #   always     - leave power save on regardless of screen state
    #
    # Default off because this is the user's radio: on a phone that streams or casts with
    # the screen off, the extra beacon latency is real, and nobody should discover a new
    # behaviour they did not ask for.
    _wpm="$(_wps_mode)"
    #   live       - plan N4: as screen_off while the display is off; with it on, power save
    #                stays on except during a game, a phone call or a voice/video call
    #                (runtime/asb_wifi_ps.sh decides, below in the screen-on branch)
    case "$_wpm" in screen_off|always|live) : ;; *) _wpm=off ;; esac
    # P1 (owner): when Smart's radio grant (not the user's knob) asks for screen-off Wi-Fi PS,
    # let asb_wifi_ps.sh own the set so game/call/voip stay exempt even with the screen off. The
    # crude set below still serves the user's own screen_off/always/live knob, and is the fallback
    # when asb_wifi_ps.sh is absent, so the lever never half-applies.
    _wps="${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_wifi_ps.sh"
    if [ "$_wpm" != "off" ] && [ "$(_cfg wifi_powersave)" = off ] && [ -f "${ASB_RADIO_GRANT:-/data/adb/asb/smart_auth/radio_wifi}" ] && [ -f "$_wps" ]; then
      ASB_WPS_HINT="$HINT" sh "$_wps" tick >/dev/null 2>&1 || true
    elif [ "$_wpm" != "off" ] && command -v iw >/dev/null 2>&1; then
      _pm_now="$(iw dev wlan0 get power_save 2>/dev/null | grep -oE 'on|off' | head -1)"
      # What the ROM shipped, written once and never overwritten - the reference for the
      # marker-less restore above. Only an answer counts: with Wi-Fi off the radio gave none,
      # and the empty line written then stood for good as the state the ROM shipped.
      case "$_pm_now" in on|off)
        [ -f /data/adb/asb/wifipm_restore ] || grep -qxE 'on|off' /data/adb/asb/wifipm_baseline 2>/dev/null || \
          printf '%s\n' "$_pm_now" > /data/adb/asb/wifipm_baseline 2>/dev/null ;;
      esac
      if [ "$_pm_now" = "off" ]; then
        printf 'off\n' > /data/adb/asb/wifipm_restore 2>/dev/null
        iw dev wlan0 set power_save on >/dev/null 2>&1 || true
      fi
    fi
    # Relax background reclaim while the screen is off.
    #
    # The profiles set vm.watermark_scale_factor well above the kernel default of 10 -
    # balanced 60, battery 150 - which makes kswapd keep a large free-memory gap: it
    # wakes early and pushes pages into zram, and every app that wakes pulls them back.
    # A field capture shows 7.8 GiB compressed and 8.6 GiB decompressed inside DEEP_IDLE
    # with memory PSI at zero - no pressure at all, just churn - and DEEP_IDLE samples
    # drew 120 mA while zram moved against 44 mA while it held still.
    #
    # That split is a correlation: an app waking both costs current and faults memory
    # back in. What is not in doubt is that a large watermark gap buys nothing in sleep -
    # it exists to spare foreground allocations a direct-reclaim stall, and with the
    # screen off there is no foreground to spare. So sleep runs at the kernel default and
    # the profile value comes back on wake. Saved only when above 10, so a second
    # screen-off call cannot overwrite the saved value with the lowered one.
    _wm_node=/proc/sys/vm/watermark_scale_factor
    if [ -w "$_wm_node" ]; then
      _rd "$_wm_node"; _wm_now="$_f"
      case "$_wm_now" in ''|*[!0-9]*) _wm_now=0 ;; esac
      if [ "$MODE" != manual ] && [ "$_wm_now" -gt 10 ] 2>/dev/null; then
        printf '%s\n' "$_wm_now" > /data/adb/asb/wmark_restore 2>/dev/null
        writef "$_wm_node" 10
      fi
    fi
  else
    writef /proc/sys/vm/laptop_mode 0
    # Screen on: restore the profile watermark if sleep lowered it. A missing file means
    # nothing was lowered, so nothing is touched.
    _rd /data/adb/asb/wmark_restore; _wm_save="$_f"
    case "$_wm_save" in ''|*[!0-9]*) : ;; *)
      [ -w /proc/sys/vm/watermark_scale_factor ] && writef /proc/sys/vm/watermark_scale_factor "$_wm_save"
      rm -f /data/adb/asb/wmark_restore 2>/dev/null ;;
    esac
    _t5_wmark   # Smart V8 (T5): Smart's screen-on watermark, or the profile's back
    # Screen on: put Wi-Fi power save back only if we turned it on.
    #
    # The marker is written only when the mode was off beforehand, so a user who set it
    # on themselves is never flipped, and a missing file means we touched nothing.
    # "always" means keep it on with the screen up too, so skip the restore there.
  # Turn power save back off even when our marker is gone.
  #
  # The restore only ran if /data/adb/asb/wifipm_restore existed - the note we drop when
  # WE turned power save on. Lose that file (a reinstall, a cleared state dir, a reboot
  # between enable and restore) and the radio keeps sleeping between beacons forever,
  # with the tweak switched off and nothing to switch it back: a user reported Wi-Fi
  # dropping and reconnecting every few seconds "regardless of settings", which is what
  # aggressive power save looks like on an access point that does not tolerate it.
  #
  # The baseline recorded at first run says what the ROM shipped. If the ROM had it off
  # and it is on now with the tweak off, it is ours, marker or not.
  _wpm="$(_wps_mode)"
  if [ "$MODE" != manual ] && [ "$_wpm" = "off" ] && [ ! -f /data/adb/asb/wifipm_restore ] \
     && { _rd /data/adb/asb/wifipm_baseline; [ "$_f" = "off" ]; } \
     && command -v iw >/dev/null 2>&1; then
    if [ "$(iw dev wlan0 get power_save 2>/dev/null | grep -oE 'on|off' | head -1)" = "on" ]; then
      iw dev wlan0 set power_save off >/dev/null 2>&1 || true
    fi
  fi
  if [ "$_wpm" != "always" ] && [ "$_wpm" != "live" ] && [ -f /data/adb/asb/wifipm_restore ] && command -v iw >/dev/null 2>&1; then
      iw dev wlan0 set power_save off >/dev/null 2>&1 || true
      rm -f /data/adb/asb/wifipm_restore 2>/dev/null
    fi
    # Plan N4: Live follows the activity on every call of this tuner; leaving Live gives the
    # radio its first state back when Live was the one that switched it.
    _wps="${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_wifi_ps.sh"
    if [ -f "$_wps" ]; then
      if [ "$_wpm" = live ]; then ASB_WPS_HINT="$HINT" sh "$_wps" tick >/dev/null 2>&1 || true
      elif [ -f /data/adb/asb/wifipm_live ]; then sh "$_wps" restore >/dev/null 2>&1 || true; fi
    fi
    case "$HINT" in
      4|3) _dr=5;  _dbr=2  ; _dby=33554432;  _dbby=8388608  ;;
      *)   _dr=20; _dbr=5  ; _dby=134217728; _dbby=33554432 ;;
    esac
    if [ "$_dirty_mode" = "bytes" ]; then
      writef /proc/sys/vm/dirty_bytes "$_dby"
      writef /proc/sys/vm/dirty_background_bytes "$_dbby"
    else
      writef /proc/sys/vm/dirty_ratio "$_dr"
      writef /proc/sys/vm/dirty_background_ratio "$_dbr"
    fi
  fi
fi

_sdt_stale && exit 0
# Swappiness — NUDGE the profile's value, never replace it.
#
# This used to write a flat 60/80/90 for every scenario, which overrode the profile outright:
# performance asks for 12 and got 60, balanced asks for 35 and got 90.
# The user's memory setting was meaningless in Smart Mode and the action screen reported a live
# value nobody had chosen - which is exactly what the field reports showed.
#
# The profile owns the baseline. Screen-off and idle can afford to lean harder on zram
# because nothing is waiting on a page; gaming and heavy pull the other way so a fault
# on the hot path is less likely. The nudge is bounded and clamped to 0..100.
if [ "$_cam_guard" = "0" ]; then
  _rd /data/adb/asb/active_profile; _prof="$_f"
  [ -n "$_prof" ] || { _rd /data/adb/modules/AutoSystemBoost/current_profile; _prof="$_f"; }
  case "$_prof" in
    performance|battery) : ;;
    *) _prof="balanced" ;;   # smart blends battery<->balanced; balanced is its baseline
  esac
  _base="$(grep -m1 -E '^VM_SWAPPINESS=' "/data/adb/modules/AutoSystemBoost/profiles/${_prof}.sh" 2>/dev/null)"
  _base="${_base##*=}"
  case "$_base" in *[!0-9]*) _base="$(printf '%s' "$_base" | tr -d ' \r')" ;; esac
  case "$_base" in ''|*[!0-9]*) _base=35 ;; esac

  # Screen off raises swappiness only when memory is actually tight.
  #
  # The old rule was unconditional: +20 whenever the screen went off. A capture shows
  # what that costs - zram grew by 3.2 GiB during DEEP_IDLE alone. Compressing three
  # gigabytes is CPU work done while the phone is supposed to be asleep, and every one
  # of those pages has to be decompressed again when the user picks the phone up.
  #
  # Swapping out background apps is worth it when something needs the RAM. With half the
  # memory free it is pure overhead: the pages are evicted, then faulted straight back.
  #
  # 25% free is the line: below it the device is genuinely under pressure and the old
  # behaviour is right; above it, keep the profile value and let the pages sit.
  # PSI, not free-memory share: it measures pressure instead of its aftermath.
#
# A field snapshot reads available=3883 of 15109 - 25%, right on the threshold - while
# memory PSI some/avg60 sits at 0.17, which is nothing. The two disagree because zram had
# already absorbed 6.3 GiB: the system evicted gigabytes, and "available" looks healthy
# BECAUSE of that work, not instead of it. Gating on the share therefore raises swappiness
# exactly when the swapping has already happened.
#
# PSI "some" is the fraction of time at least one task stalled waiting on memory. Above 5
# there is real contention worth swapping for; below it the pages would be faulted back.
# Free share stays as the fallback where PSI is absent.
_rd "${ASB_PSI_MEMORY:-/proc/pressure/memory}"; _psi_all="$_f"
_psi_i=""
case "$_psi_all" in *"some "*avg60=*) _psi_i="${_psi_all#*some }"; _psi_i="${_psi_i#*avg60=}"; _psi_i="${_psi_i%%.*}" ;; esac
case "$_psi_i" in ''|*[!0-9]*) _psi_i="" ;; esac
_freepct=100
if [ -z "$_psi_i" ] && [ "$SCREEN" = "0" ]; then
  _mt="$(grep -m1 MemTotal /proc/meminfo 2>/dev/null | tr -dc "0-9")"
  _ma="$(grep -m1 MemAvailable /proc/meminfo 2>/dev/null | tr -dc "0-9")"
  [ -n "$_mt" ] && [ "$_mt" -gt 0 ] 2>/dev/null && [ -n "$_ma" ] && \
    _freepct=$(( _ma / (_mt / 100 + 1) ))   # divide first: _ma*100 overflows mksh's 32 bits on 24 GB phones
fi
if [ "$SCREEN" = "0" ] && { [ -n "$_psi_i" ] && [ "$_psi_i" -ge 5 ] 2>/dev/null \
   || { [ -z "$_psi_i" ] && [ "$_freepct" -lt 25 ] 2>/dev/null; }; }; then
    _swp=$((_base + 20))
  elif [ "$SCREEN" = "0" ]; then
    _swp=$_base
  else
    case "$HINT" in
      4|3) _swp=$((_base - 10)) ;;
      1|0) _swp=$((_base + 10)) ;;
      *)   _swp=$_base ;;
    esac
    # Screen on and the system is STALLING on memory (fix107): favour zram over the file
    # cache, never the other way round.
    #
    # PSI "full" is the share of time in which every runnable task waited on memory - the
    # phone is frozen for that fraction. With low swappiness the kernel answers pressure by
    # dropping file pages, i.e. app code and dex that the very next frame needs again: each
    # is re-read from storage (a refault) while the UI waits. On a 12-16 GB OnePlus with lz4
    # zram, parking idle anon pages in zram is far cheaper than that. The HEAVY/GAMING "-10"
    # above is right on a calm system and exactly wrong on a stalling one; the OP15 debug6
    # boot read full avg10 4.78 at swappiness 25. Only the stall raises it; a calm phone
    # keeps the profile's value.
    _psf_i=0
    case "$_psi_all" in *"full "*avg10=*) _psf_i="${_psi_all#*full }"; _psf_i="${_psf_i#*avg10=}"; _psf_i="${_psf_i%%.*}" ;; esac
    case "$_psf_i" in ''|*[!0-9]*) _psf_i=0 ;; esac
    # V67-test14: which pages the stall is waiting for. The rule above assumes the phone
    # stalls on file pages it dropped. An OP15 report shows the other case: 6.5 GiB of app
    # memory in zram (four fifths of all of it) beside 7 GiB of free cache, 52 GiB of swap
    # slots turned over in 2.6 h and "full" at 0.7 % - the phone waits for app pages to come
    # back OUT of zram. Raising swappiness there evicts more of exactly what is being faulted
    # back. The kernel counts both kinds (workingset_refault_anon / _file); the change since
    # this script's previous run says which it is. Mostly app memory (twice the file
    # refaults, 1 MiB or more together): the profile's value stays. No counters, or a sample
    # older than 15 minutes: the rule as it was.
    _rfd=file
    _rfn="$(awk '$1 == "workingset_refault_anon" { a = $2 } $1 == "workingset_refault_file" { f = $2 }
                 END { if (a != "" && f != "") print a, f }' "${ASB_VMSTAT:-/proc/vmstat}" 2>/dev/null)"
    _rfs="${ASB_SDT_REFAULT:-/dev/.asb/sdt_refault}"
    _rfu=0; [ -r "${ASB_UPTIME:-/proc/uptime}" ] && { read -r _rfu _rfx < "${ASB_UPTIME:-/proc/uptime}" || _rfu=0; }; _rfu="${_rfu%%.*}"
    case "$_rfu" in ''|*[!0-9]*) _rfu=0 ;; esac
    if [ -n "$_rfn" ] && [ "$_rfu" -gt 0 ]; then
      _rfp=""; [ -r "$_rfs" ] && { read -r _rfp < "$_rfs" || _rfp=""; }
      set -- $_rfn $_rfp
      case "${3:-x}${4:-x}${5:-x}" in *[!0-9]*) : ;; *)
        _rda=$(($1 - $3)); _rdf=$(($2 - $4)); _rdt=$((_rfu - $5))
        if [ "$_rdt" -ge 0 ] && [ "$_rdt" -le 900 ] && [ "$_rda" -ge 0 ] && [ "$_rdf" -ge 0 ] && \
           [ $((_rda + _rdf)) -ge 256 ] && [ "$_rda" -ge $((_rdf * 2)) ]; then _rfd=anon; fi ;;
      esac
      printf '%s %s %s\n' "$1" "$2" "$_rfu" > "$_rfs" 2>/dev/null
    fi
    if [ "$_psf_i" -ge 2 ] 2>/dev/null && [ "$_swp" -lt $((_base + 20)) ]; then
      if [ "$_rfd" = anon ]; then
        printf 'kept|swp=%s|anon=%s|file=%s|up=%s\n' "$_swp" "$_rda" "$_rdf" "$_rfu" > "${ASB_SDT_STALL:-/dev/.asb/sdt_stall}" 2>/dev/null
      else
        _swp=$((_base + 20))
        printf 'raised|swp=%s|anon=%s|file=%s|up=%s\n' "$_swp" "${_rda:--}" "${_rdf:--}" "$_rfu" > "${ASB_SDT_STALL:-/dev/.asb/sdt_stall}" 2>/dev/null
      fi
    fi
    # Smart V8 (T5): Smart's swappiness trial or winner for this RAM size, a nudge of at most
    # 20 either way on a calm screen-on phone - never against the stall rule above.
    _smd="$(_smc swappiness_delta)"
    case "$_smd" in -[0-9]|-[0-9][0-9]|[0-9]|[0-9][0-9])
      if [ "$_smd" -ge -20 ] && [ "$_smd" -le 20 ] && [ "$_psf_i" -lt 2 ] 2>/dev/null; then _swp=$((_swp + _smd)); fi ;;
    esac
  fi
  [ "$_swp" -lt 0 ]   && _swp=0
  [ "$_swp" -gt 100 ] && _swp=100
  writef /proc/sys/vm/swappiness "$_swp"
fi

# DSP is deliberately outside Smart ownership. Its user-requested effects are applied by
# the audio owner; the independent loudspeaker thermal guard remains profile-neutral.

# Prefer LTE with the screen off (opt-in, net_screen_off_lte). The script owns all the
# safety: delay, call check, save/verify/restore. Screen-off only starts its timer;
# screen-on always restores, whatever the toggle says, so turning the option off can
# never strand the modem without 5G.
if [ "$SCREEN" != "0" ] && [ -s /data/adb/asb/zygisk_guard_active ] && [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk_guard.sh ]; then
  sh /data/adb/modules/AutoSystemBoost/runtime/asb_zygisk_guard.sh screen_on >/dev/null 2>&1
fi
if [ -f /data/adb/modules/AutoSystemBoost/runtime/asb_lte_screenoff.sh ]; then
  if [ "$SCREEN" = "0" ]; then
    sh /data/adb/modules/AutoSystemBoost/runtime/asb_lte_screenoff.sh arm >/dev/null 2>&1
  else
    # screen_on, not restore (fix114): it gives back what the screen-off mode took and
    # starts the light-traffic watcher (net_lte_light). This tuner runs on every app-tier,
    # heat-band and memory-stall change too, so a plain restore here would undo a light
    # LTE choice within minutes of making it.
    sh /data/adb/modules/AutoSystemBoost/runtime/asb_lte_screenoff.sh screen_on >/dev/null 2>&1
  fi
fi

exit 0
