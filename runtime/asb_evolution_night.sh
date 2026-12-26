#!/system/bin/sh
# ASB Evolution, plan E5: a whole night as the unit of an experiment.
#
# Some settings only show over a night: the radio with the screen off, Wi-Fi power save. The
# governor's night sampler (src/asb_evonight.h) writes one line per night to nights.tsv - the
# screen-off, unplugged time between 00:00 and 06:00, the charge spent in it, the share awake,
# the traffic, and with a KRILIKD kernel the split into sleep and awake. This script plans which
# setting the next night runs and decides from the nights; the screen-off tuner applies the
# night's setting (smart_dynamic_tune.sh) and takes it back when the screen comes on.
#
#   start [knob]  begin night experiments (night_on); without a knob the next one by the order
#   stop          end them: nothing is applied from the next screen-off on
#   close         the governor ran it after writing a night: count it, decide, arm the next one
#   confirm allow|deny   answer a win waiting for the user ("ask"; "report" takes no allow)
#   status        key=value and nplan|/nknob|/nnight| lines for the WebUI and asbdiag
#
# The rules, the same as the lab's in spirit:
# - champion A is the setting the user has; challenger B the other one. Nights alternate ABBA,
#   so a weekly rhythm or a slow trend cannot favour one side; a pair is two nights next to
#   each other in the plan. A night counts only when its arm was applied in every stretch it
#   counted, it ran 3 h or more, music played under 10 % of it, and nothing else was mixed in.
# - each night's cost is corrected for its mobile traffic (the user's, not the setting's) with
#   a slope learnt on champion nights; the awake share is reported, never subtracted, because a
#   radio setting can change it.
# - a decision needs at least 4 pairs; at most 7. A win: median and mean of the pair
#   differences 3 % or more cheaper and the t statistic beyond the 97.5 % point. Plainly dearer
#   (5 %, same t) ends it at once. Where the phone's own night-to-night noise would need more
#   than 7 pairs to show 3 %, the setting is "unmeasurable" here and not tried - and an
#   experiment that began before enough nights were known ends as soon as they say so.
# - where Wi-Fi power save is on without ASB, its two settings are the same night: "already_on",
#   not tried.
# - the LTE switch acts only while mobile data moves, so a night without any tells nothing
#   about it and does not count for that knob.
# - a win changes governor.conf only in the autopilot mode (asb_config_safe.sh, the one writer),
#   otherwise it waits (asb_evolution.sh's one mode); then 4 canary nights, rolled back if the night costs
#   3 % more than the old setting did. Safe mode or "stop" removes the night's setting at once.
# - the fleet's hints (asb_evolution_fleet.tsv) only change the order of the knobs. Nothing is
#   applied because another phone won with it.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
D="${ASB_EVO_DIR:-/data/adb/asb/evolution}"
NIGHTS="$D/nights.tsv"
PLAN="$D/night_plan"
RES="$D/night_results.tsv"
VERD="$D/night_verdicts.tsv"
ARM="$D/night_arm"
ON="$D/night_on"
SAFE="${ASB_EVO_SAFE:-/dev/.asb/safe_mode}"
MODE="$D/mode"
CONFIRM="$D/confirm_each"
FLEET="${ASB_EVO_FLEET:-$MODDIR/runtime/asb_evolution_fleet.tsv}"
CONF="${ASB_CONF:-$MODDIR/config/governor.conf}"
CFGW="${ASB_EVO_CFGW:-$MODDIR/runtime/asb_config_safe.sh}"
KNOBS='night_lte night_wifi_ps'
SEQ='ABBAABBAABBAAB'
MIN_PAIRS=4
MAX_PAIRS=7
CANARY_NIGHTS=4
MAX_DAYS=28
RECHECK_DAYS=60

_now() { case "${ASB_EVO_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_EVO_NOW" ;; esac; }
_cfg() { grep -m1 "^[[:space:]]*$1=" "$CONF" 2>/dev/null | sed 's/.*=//' | tr -d ' \r'; }
_f() { printf '%s\n' "$1" | tr '|' '\n' | sed -n "s/^$2=//p" | head -n 1; }
# asb_evolution.sh's one mode, read the same way: report, ask or auto.
_mode() {
  _md="$(head -n 1 "$MODE" 2>/dev/null | tr -cd 'a-z')"
  case "$_md" in report|ask|auto) echo "$_md"; return ;; esac
  if [ -e "$CONFIRM" ]; then echo ask; else echo auto; fi
}

# The knobs: config key, the two settings and which of them the user has.
_knob() {
  K_KEY=; K_A=; K_B=
  case "$1" in
    night_lte) K_KEY=net_screen_off_lte; K_A="$(_cfg net_screen_off_lte)"
      case "$K_A" in 1) K_B=0 ;; *) K_A=0; K_B=1 ;; esac ;;
    # "live" is a mode of its own, not one of the two compared here: read as "off", its user
    # would lose power save on half the nights, and a win would write screen_off over it.
    night_wifi_ps) K_KEY=wifi_powersave; K_A="$(_cfg wifi_powersave)"
      case "$K_A" in screen_off) K_B=off ;; always|live) return 1 ;; *) K_A=off; K_B=screen_off ;; esac ;;
    *) return 1 ;;
  esac
  return 0
}

# Local time pieces without date -d: the start of today and the hour.
_clock() {
  NOW="$(_now)"
  set -- $(date -d "@$NOW" '+%H %M %S' 2>/dev/null || date '+%H %M %S')
  HOUR="$(echo "${1:-0}" | sed 's/^0\(.\)/\1/')"; _cm="$(echo "${2:-0}" | sed 's/^0\(.\)/\1/')"; _cs="$(echo "${3:-0}" | sed 's/^0\(.\)/\1/')"
  MIDNIGHT=$((NOW - HOUR * 3600 - _cm * 60 - _cs))
}

_plan_get() { _f "$(head -n 1 "$PLAN" 2>/dev/null)" "$1"; }
_plan_set() {
  # _plan_set key value ... - rewrites the one plan line
  _pl="$(head -n 1 "$PLAN" 2>/dev/null)"
  while [ "$#" -ge 2 ]; do
    case "|$_pl|" in
      *"|$1="*) _pl="$(printf '%s\n' "$_pl" | awk -F'|' -v k="$1" -v v="$2" 'BEGIN{OFS="|"} { for (i = 2; i <= NF; i++) if (index($i, k "=") == 1) $i = k "=" v; print }')" ;;
      *) _pl="$_pl|$1=$2" ;;
    esac
    shift 2
  done
  printf '%s\n' "$_pl" > "$PLAN.t" && mv -f "$PLAN.t" "$PLAN"
}

# The arm a night at plan position idx runs.
_arm_at() { printf '%s' "$SEQ" | cut -c$(( $1 + 1 ))-$(( $1 + 1 )); }

# The next night's setting for the tuner: from 18:00 today (or now, when later) to the next 06:00.
_arm_write() {
  _clock
  _st="$(_plan_get state)"
  case "$_st" in running|canary) : ;; *) rm -f "$ARM"; return 0 ;; esac
  [ -f "$ON" ] && [ ! -f "$SAFE" ] || { rm -f "$ARM"; return 0; }
  _k="$(_plan_get knob)"; _key="$(_plan_get key)"
  if [ "$_st" = canary ]; then _a=A; _v="$(_plan_get champ)"
  else
    _i="$(_plan_get idx)"; _a="$(_arm_at "${_i:-0}")"
    [ -n "$_a" ] || { rm -f "$ARM"; return 0; }
    if [ "$_a" = B ]; then _v="$(_plan_get chal)"; else _v="$(_plan_get champ)"; fi
  fi
  _from=$((MIDNIGHT + 64800)); [ "$NOW" -gt "$_from" ] && _from=$NOW
  if [ "$HOUR" -lt 6 ]; then _until=$((MIDNIGHT + 21600)); _from=$NOW; else _until=$((MIDNIGHT + 86400 + 21600)); fi
  # champ: the user's own setting when the plan was made - the tuner leaves the night alone
  # once the user has changed it (see _user_changed).
  printf 'night1|exp=%s|knob=%s|arm=%s|key=%s|value=%s|from=%s|until=%s|champ=%s\n' \
    "$(_plan_get exp)" "$_k" "$_a" "$_key" "$_v" "$_from" "$_until" "$(_plan_get champ)" > "$ARM.t" && mv -f "$ARM.t" "$ARM"
}

# The experiment compares against the user's own setting. One phone's plan read champ=0 a week
# after its owner had set the switch to 1 (a preset): every champion night took the choice back
# with the screen off, and the comparison was no longer about what the user has. A setting
# changed under a running plan ends it - "setting_changed", no winner, nothing written - and the
# knob starts over from the new value.
_user_changed() {
  case "$(_plan_get state)" in running|canary) : ;; *) return 1 ;; esac
  _knob "$(_plan_get knob)" || return 0      # the knob no longer applies (Wi-Fi power save "always")
  [ "$K_A" != "$(_plan_get champ)" ]
}

# This phone's stack, the way the fleet names it.
_stack() {
  _mo="$(getprop ro.product.model 2>/dev/null | tr ' /|' '___')"
  _sdk="$(getprop ro.build.version.sdk 2>/dev/null | tr -cd '0-9')"
  _kmm="$(uname -r 2>/dev/null | sed -n 's/^\([0-9]*\.[0-9]*\).*/\1/p')"
  if [ -r /sys/kernel/krilikd/caps ]; then _kr=k; else _kr=s; fi
  printf '%s/%s/%s/%s' "${_mo:-?}" "${_sdk:-?}" "${_kmm:-?}" "$_kr"
}

# The order of the knobs: decided ones (within RECHECK_DAYS) are skipped; the fleet's hints for
# this stack (or its model, or everyone) put a knob with more wins than losses first.
_order() {
  _st="$(_stack)"; _mo="${_st%%/*}"
  _clock
  for _k in $KNOBS; do
    _knob "$_k" || continue
    _last="$(grep "|knob=$_k|" "$VERD" 2>/dev/null | grep -E '[|]verdict=(no_clear_saving|lost_dearer|unmeasurable|already_on|canary_passed|canary_rolled_back|denied|too_few_nights)[|]' | tail -n 1)"
    _lts="$(_f "$_last" ts)"
    # An older build broke the verdict of a plan without counted nights over two lines and lost its
    # time; the plan's own start stands in for it, or the same knob would go first once more.
    [ -n "$_lts" ] || _lts="$(_f "$_last" exp | sed -n 's/^n\([0-9][0-9]*\)$/\1/p')"
    if [ -n "$_lts" ] && [ $((NOW - _lts)) -lt $((RECHECK_DAYS * 86400)) ] 2>/dev/null; then continue; fi
    _score="$(awk -F'|' -v k="$_k" -v a="$_st" -v m="$_mo/*/*/*" '
      $1 == "hint" && $3 == k && ($2 == a || $2 == m || $2 == "*/*/*/*") {
        w = 0; l = 0
        for (i = 5; i <= NF; i++) { if ($i ~ /^wins=/) w = substr($i, 6) + 0; if ($i ~ /^losses=/) l = substr($i, 8) + 0 }
        s = (w - l) * (($2 == a) ? 4 : ($2 == m ? 2 : 1)); if (s > best || !seen) { best = s; seen = 1 }
      } END { print seen ? best : 0 }' "$FLEET" 2>/dev/null)"
    printf '%s %s\n' "${_score:-0}" "$_k"
  done | sort -s -k1,1nr | awk '{ print $2 }'
}

_verdict() {
  # _verdict <verdict> [median_x1000] [pairs]
  printf 'nverdict|exp=%s|knob=%s|champ=%s|chal=%s|verdict=%s|nights=%s|pairs=%s|median_x1000=%s|ts=%s\n' \
    "$(_plan_get exp)" "$(_plan_get knob)" "$(_plan_get champ)" "$(_plan_get chal)" "$1" \
    "$(_count_nights)" "${3:-0}" "${2:-0}" "$(_now)" >> "$VERD"
}
# grep -c prints its 0 and fails as well: an "|| echo 0" behind it made two lines of a verdict
# without nights, the second one with its time, and the knob was asked again every morning.
_count_nights() { _cnn="$(grep -c "^nres|exp=$(_plan_get exp)|" "$RES" 2>/dev/null)"; echo "${_cnn:-0}"; }

# The traffic slope (mW per KiB/s) from the champion's nights in nights.tsv: the plain least
# squares of the night's cost on its traffic, never negative, from 6 nights on.
_slope() {
  awk -F'|' '
    $1 == "n1" { mw = -1; k = -1; arm = ""
      for (i = 2; i <= NF; i++) { split($i, p, "="); if (p[1] == "mw") mw = p[2] + 0; if (p[1] == "kibps_x10") k = p[2] / 10; if (p[1] == "arm") arm = p[2] }
      if (mw > 0 && k >= 0 && (arm == "A" || arm == "-")) { n++; sx += k; sy += mw; sxx += k * k; sxy += k * mw } }
    END { if (n < 6) { print 0; exit } d = sxx - sx * sx / n; b = d > 1e-9 ? (sxy - sx * sy / n) / d : 0; if (b < 0) b = 0; printf "%.4f\n", b }' "$NIGHTS" 2>/dev/null
}

# Pairs from the counted nights of this experiment: consecutive plan positions 2i/2i+1.
# Prints: pairs mean median t
_stats() {
  _b="$(_slope)"
  awk -F'|' -v ex="$(_plan_get exp)" -v b="${_b:-0}" '
    $1 == "nres" { e = ""; idx = -1; mw = -1; k = 0
      for (i = 2; i <= NF; i++) { split($i, p, "="); if (p[1] == "exp") e = p[2]; if (p[1] == "idx") idx = p[2] + 0
        if (p[1] == "mw") mw = p[2] + 0; if (p[1] == "kibps_x10") k = p[2] / 10; if (p[1] == "arm") am = p[2] }
      if (e != ex || idx < 0 || mw <= 0 || (am != "A" && am != "B")) next
      v[idx] = mw - b * k; arm[idx] = am }
    END {
      n = 0
      for (i = 0; i < 64; i += 2) {
        if (!((i in v) && ((i + 1) in v))) continue
        if (arm[i] == "A") { ca = v[i]; cb = v[i + 1] } else { ca = v[i + 1]; cb = v[i] }
        if (ca <= 0) continue
        d = (cb - ca) / ca; if (d > 0.5) d = 0.5; if (d < -0.5) d = -0.5
        n++; x[n] = d; s += d
      }
      if (n == 0) { print "0 0 0 0"; exit }
      m = s / n; ss = 0; for (i = 1; i <= n; i++) ss += (x[i] - m) ^ 2
      sd = n > 1 ? sqrt(ss / (n - 1)) : 0; t = (sd > 0) ? m / (sd / sqrt(n)) : 0
      for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (x[j] < x[i]) { y = x[i]; x[i] = x[j]; x[j] = y }
      med = (n % 2) ? x[(n + 1) / 2] : (x[n / 2] + x[n / 2 + 1]) / 2
      printf "%d %.4f %.4f %.3f\n", n, m, med, t
    }' "$RES" 2>/dev/null
}
# Two-sided 97.5 % points of Student t for 3..6 degrees of freedom (4..7 pairs).
_tcrit() { case "$1" in 4) echo 3.182 ;; 5) echo 2.776 ;; 6) echo 2.571 ;; *) echo 2.447 ;; esac; }

# The phone's own night-to-night noise: the change between two champion nights in a row of the
# same run (a run's end, a new value after a win, is not noise), spread by the median absolute
# deviation so one odd night does not make the phone look noisy. Pairs needed to show 3 % at
# the 7-pair t point.
_need() {
  awk -F'|' '
    $1 == "n1" { mw = -1; arm = ""; ex = ""
      for (i = 2; i <= NF; i++) { split($i, p, "="); if (p[1] == "mw") mw = p[2] + 0; if (p[1] == "arm") arm = p[2]; if (p[1] == "exp") ex = p[2] }
      if (mw <= 0 || (arm != "A" && arm != "-")) next
      if (prev > 0 && ex == pex) { d = (mw - prev) / prev; if (d > 0.5) d = 0.5; if (d < -0.5) d = -0.5; n++; x[n] = d }
      prev = mw; pex = ex }
    function med(a, m,   i, j, t) { for (i = 1; i <= m; i++) for (j = i + 1; j <= m; j++) if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
      return (m % 2) ? a[(m + 1) / 2] : (a[m / 2] + a[m / 2 + 1]) / 2 }
    END { if (n < 5) { print 0; exit }
      for (i = 1; i <= n; i++) y[i] = x[i]; c = med(y, n)
      for (i = 1; i <= n; i++) z[i] = (x[i] > c) ? x[i] - c : c - x[i]
      sd = 1.4826 * med(z, n)
      need = (2.447 * sd / 0.03) ^ 2; printf "%d\n", need + 0.999 }' "$NIGHTS" 2>/dev/null
}

_apply() {
  # _apply key value - through the one config writer
  [ -f "$CFGW" ] || return 1
  sh "$CFGW" set "$1" "$2" >/dev/null 2>&1
}

# "screen_off" turns the radio's power save on when it is off, and "off" leaves it alone: with
# it on already both arms are one setting.
_same_arms() {
  [ "$1" = night_wifi_ps ] || return 1
  case "$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_ps.sh" state 2>/dev/null)" in *" effect=none") return 0 ;; esac
  return 1
}
_begin() {
  _k="$1"
  _knob "$_k" || return 1
  _clock
  if _same_arms "$_k"; then
    printf 'nplan1|exp=n%s|knob=%s|key=%s|champ=%s|chal=%s|idx=0|started=%s|state=done|last_date=0\n' "$NOW" "$_k" "$K_KEY" "$K_A" "$K_B" "$NOW" > "$PLAN"
    _verdict already_on
    return 2
  fi
  _need_n="$(_need)"
  if [ "${_need_n:-0}" -gt "$MAX_PAIRS" ] 2>/dev/null; then
    printf 'nplan1|exp=n%s|knob=%s|key=%s|champ=%s|chal=%s|idx=0|started=%s|state=done|last_date=0\n' "$NOW" "$_k" "$K_KEY" "$K_A" "$K_B" "$NOW" > "$PLAN"
    _verdict unmeasurable
    return 2
  fi
  printf 'nplan1|exp=n%s|knob=%s|key=%s|champ=%s|chal=%s|idx=0|started=%s|state=running|last_date=0\n' \
    "$NOW" "$_k" "$K_KEY" "$K_A" "$K_B" "$NOW" > "$PLAN"
  return 0
}

_next_knob() {
  for _k in $(_order); do _begin "$_k" && return 0; done
  rm -f "$PLAN"
  return 1
}

# A night line counts for the plan when it belongs to it and is clean. NWHY says why it did not.
_take_night() {
  _l="$1"; NWHY=
  _exp="$(_plan_get exp)"; _st="$(_plan_get state)"
  [ "$(_f "$_l" exp)" = "$_exp" ] || { NWHY=other_plan; return 1; }
  _a="$(_f "$_l" arm)"; _segs="$(_f "$_l" segs)"; _ap="$(_f "$_l" applied)"
  _h="$(_f "$_l" h_x100)"; _mu="$(_f "$_l" music_s)"; _mw="$(_f "$_l" mw)"
  case "$_a" in A|B) : ;; *) NWHY=mixed; return 1 ;; esac
  [ "${_segs:-0}" -ge 1 ] && [ "${_ap:-0}" -ge "${_segs:-1}" ] 2>/dev/null || { NWHY=not_applied; return 1; }
  [ "${_h:-0}" -ge 300 ] 2>/dev/null || { NWHY=short; return 1; }
  [ $(( ${_mu:-0} * 1000 )) -lt $(( ${_h:-0} * 360 )) ] 2>/dev/null || { NWHY=music; return 1; }
  case "$_mw" in ''|-*) NWHY=no_meter; return 1 ;; esac
  if [ "$_st" = canary ]; then
    printf 'nres|exp=%s|idx=c%s|arm=C|date=%s|mw=%s|awake_x1000=%s|kibps_x10=%s|h_x100=%s\n' "$_exp" "$(_plan_get cidx)" \
      "$(_f "$_l" date)" "$_mw" "$(_f "$_l" awake_x1000)" "$(_f "$_l" kibps_x10)" "$_h" >> "$RES"
    return 0
  fi
  _i="$(_plan_get idx)"
  [ "$(_arm_at "${_i:-0}")" = "$_a" ] || { NWHY=other_plan; return 1; }
  # Both arms of the LTE switch are the same phone on such a night (Wi-Fi, or mobile data off).
  # Canary nights above still count: they only watch that nothing got dearer, and with no limit
  # in days a phone that sleeps on Wi-Fi would otherwise stay in the canary for good.
  [ "$(_plan_get knob)" != night_lte ] || [ "$(_f "$_l" kibps_x10)" != 0 ] || { NWHY=no_mobile_data; return 1; }
  printf 'nres|exp=%s|idx=%s|arm=%s|date=%s|mw=%s|awake_x1000=%s|kibps_x10=%s|h_x100=%s|ksleep_uah=%s|ksleep_vms=%s\n' "$_exp" "$_i" "$_a" \
    "$(_f "$_l" date)" "$_mw" "$(_f "$_l" awake_x1000)" "$(_f "$_l" kibps_x10)" "$_h" "$(_f "$_l" ksleep_uah)" "$(_f "$_l" ksleep_vms)" >> "$RES"
  return 0
}

_decide() {
  set -- $(_stats)
  _np="${1:-0}"; _mean="${2:-0}"; _med="${3:-0}"; _t="${4:-0}"
  _mx="$(awk -v m="$_med" 'BEGIN { printf "%d", m * 1000 }')"
  [ "$_np" -ge 3 ] && awk -v m="$_mean" -v t="$_t" -v c="$(_tcrit "$_np")" 'BEGIN { exit !(m >= 0.05 && t >= c) }' && {
    _plan_set state done; _verdict lost_dearer "$_mx" "$_np"; return 0; }
  [ "$_np" -ge "$MIN_PAIRS" ] || return 1
  if awk -v m="$_mean" -v d="$_med" -v t="$_t" -v c="$(_tcrit "$_np")" 'BEGIN { exit !(m <= -0.03 && d <= -0.03 && -t >= c) }'; then
    if [ "$(_mode)" = auto ]; then
      _old="$(_plan_get champ)"; _new="$(_plan_get chal)"
      if _apply "$(_plan_get key)" "$_new"; then
        _plan_set state canary champ "$_new" chal "$_old" cidx 0 won_mx "$_mx" won_np "$_np"
        _verdict won "$_mx" "$_np"
      else
        _plan_set state await won_mx "$_mx" won_np "$_np"; _verdict await_write_failed "$_mx" "$_np"
      fi
    else
      _plan_set state await won_mx "$_mx" won_np "$_np"; _verdict awaiting_confirmation "$_mx" "$_np"
    fi
    return 0
  fi
  if [ "$_np" -ge "$MAX_PAIRS" ]; then _plan_set state done; _verdict no_clear_saving "$_mx" "$_np"; return 0; fi
  return 1
}

# Canary: the new setting's nights against what the old one cost in this experiment.
_canary() {
  _exp="$(_plan_get exp)"
  _cn="$(grep -c "^nres|exp=$_exp|idx=c" "$RES" 2>/dev/null)"
  [ "${_cn:-0}" -ge "$CANARY_NIGHTS" ] || return 1
  _ratio="$(awk -F'|' -v e="$_exp" '
    $1 == "nres" && index($0, "|exp=" e "|") { mw = 0; arm = ""
      for (i = 2; i <= NF; i++) { split($i, p, "="); if (p[1] == "mw") mw = p[2] + 0; if (p[1] == "arm") arm = p[2] }
      if (arm == "A") { an++; as += mw } else if (arm == "C") { cn++; cs += mw } }
    END { if (!an || !cn) print 0; else printf "%.4f\n", (cs / cn) / (as / an) }' "$RES")"
  if awk -v r="$_ratio" 'BEGIN { exit !(r > 1.03) }'; then
    _apply "$(_plan_get key)" "$(_plan_get chal)" && _plan_set champ "$(_plan_get chal)" chal "$(_plan_get champ)"
    _plan_set state done; _verdict canary_rolled_back
  else
    _plan_set state done; _verdict canary_passed
  fi
  return 0
}

cmd_close() {
  mkdir -p "$D" 2>/dev/null
  # nights.tsv keeps its last 120 nights
  if [ "$(wc -l < "$NIGHTS" 2>/dev/null || echo 0)" -gt 140 ] 2>/dev/null; then
    tail -n 120 "$NIGHTS" > "$NIGHTS.t" && mv -f "$NIGHTS.t" "$NIGHTS"
  fi
  [ -f "$ON" ] || { rm -f "$ARM"; return 0; }
  [ -s "$PLAN" ] || _next_knob || { rm -f "$ARM"; return 0; }
  if _user_changed; then
    _plan_set state done; _verdict setting_changed
    _next_knob || { rm -f "$ARM"; return 0; }
  fi
  _last="$(_plan_get last_date)"
  _clock
  _started="$(_plan_get started)"
  tail -n 4 "$NIGHTS" 2>/dev/null | while IFS= read -r _l; do
    _dt="$(_f "$_l" date)"
    [ -n "$_dt" ] && [ "$_dt" -gt "${_last:-0}" ] 2>/dev/null || continue
    if _take_night "$_l"; then
      if [ "$(_plan_get state)" = canary ]; then _plan_set cidx $(( $(_plan_get cidx) + 1 ))
      else _plan_set idx $(( $(_plan_get idx) + 1 )); fi
    elif [ "$NWHY" != other_plan ]; then
      # a night of this plan that could not count: how many, and why the last one
      _sk="$(_plan_get skipped)"; case "$_sk" in ''|*[!0-9]*) _sk=0 ;; esac
      _plan_set skipped $((_sk + 1)) last_skip "$NWHY"
    fi
    _plan_set last_date "$_dt"
  done
  case "$(_plan_get state)" in
    # A verdict the nights already carry stands. Without one, a phone whose champion nights
    # have shown it to be too uneven stops here: _begin could not know with a few nights, and
    # every further night would change the user's setting for an answer that cannot come.
    running) _decide || {
      _need_n="$(_need)"
      if [ "${_need_n:-0}" -gt "$MAX_PAIRS" ] 2>/dev/null; then
        set -- $(_stats)
        _plan_set state done
        _verdict unmeasurable "$(awk -v m="${3:-0}" 'BEGIN { printf "%d", m * 1000 }')" "${1:-0}"
      fi; } ;;
    canary) _canary ;;
  esac
  if [ "$(_plan_get state)" = running ] && [ $((NOW - ${_started:-$NOW})) -gt $((MAX_DAYS * 86400)) ]; then
    _plan_set state done; _verdict too_few_nights
  fi
  [ "$(_plan_get state)" = done ] && _next_knob
  _arm_write
  return 0
}

cmd_start() {
  mkdir -p "$D" 2>/dev/null || return 1
  [ -f "$SAFE" ] && { echo "result=refused_safe_mode"; return 1; }
  true > "$ON"
  if [ -n "${1:-}" ]; then
    case " $KNOBS " in *" $1 "*) : ;; *) echo "result=unknown_knob"; return 1 ;; esac
    _begin "$1" || { echo "result=not_started"; return 1; }
  elif [ ! -s "$PLAN" ] || [ "$(_plan_get state)" = done ]; then
    _next_knob || { echo "result=nothing_to_try"; _arm_write; return 0; }
  elif [ "$(_plan_get state)" = stopped ]; then
    # a stopped experiment goes on where it was: its counted nights stand, the next night is the
    # next position in its order
    _w="$(_plan_get was)"; case "$_w" in canary) : ;; *) _w=running ;; esac
    _plan_set state "$_w"
  fi
  _arm_write
  echo "result=started"
  echo "knob=$(_plan_get knob)"
}

cmd_stop() {
  rm -f "$ON" "$ARM"
  case "$(_plan_get state 2>/dev/null)" in
    running|canary) _plan_set was "$(_plan_get state)" state stopped; _verdict stopped ;;
  esac
  echo "result=stopped"
}

cmd_confirm() {
  [ "$(_plan_get state)" = await ] || { echo "result=nothing_waiting"; return 1; }
  case "${1:-}" in
    allow)
      [ "$(_mode)" = report ] && { echo "result=report_only"; return 1; }
      _old="$(_plan_get champ)"; _new="$(_plan_get chal)"
      _apply "$(_plan_get key)" "$_new" || { echo "result=write_failed"; return 1; }
      _plan_set state canary champ "$_new" chal "$_old" cidx 0
      _verdict won "$(_plan_get won_mx)" "$(_plan_get won_np)"; _arm_write; echo "result=applied" ;;
    deny)
      _plan_set state done; _verdict denied "$(_plan_get won_mx)" "$(_plan_get won_np)"
      [ -f "$ON" ] && _next_knob; _arm_write; echo "result=denied" ;;
    *) echo "result=bad_answer"; return 1 ;;
  esac
}

cmd_status() {
  if [ -f "$ON" ]; then echo "night_on=1"; else echo "night_on=0"; fi
  echo "mode=$(_mode)"
  if [ -r /sys/kernel/krilikd/energy ]; then echo "kernel_energy=1"; else echo "kernel_energy=0"; fi
  _cnn="$(grep -c '^n1|' "$NIGHTS" 2>/dev/null)"; echo "nights=${_cnn:-0}"
  echo "need_pairs=$(_need)"
  echo "stack=$(_stack)"
  if [ -s "$PLAN" ]; then
    set -- $(_stats)
    _i="$(_plan_get idx)"
    printf 'nplan|knob=%s|key=%s|champ=%s|chal=%s|state=%s|night=%s|of=%s|next_arm=%s|pairs=%s|mean_x1000=%s|median_x1000=%s|t_x100=%s\n' \
      "$(_plan_get knob)" "$(_plan_get key)" "$(_plan_get champ)" "$(_plan_get chal)" "$(_plan_get state)" "${_i:-0}" \
      "$((MAX_PAIRS * 2))" "$(_arm_at "${_i:-0}")" "${1:-0}" \
      "$(awk -v m="${2:-0}" 'BEGIN { printf "%d", m * 1000 }')" "$(awk -v m="${3:-0}" 'BEGIN { printf "%d", m * 1000 }')" \
      "$(awk -v m="${4:-0}" 'BEGIN { printf "%d", m * 100 }')"
    _np="${1:-0}"; _nmx="$(awk -v m="${3:-0}" 'BEGIN { printf "%d", m * 1000 }')"
    # Nights of this plan that could not count and why the last one did not; "changed" when the
    # user's setting is no longer the one the plan compares against (it ends at the next close).
    _sk="$(_plan_get skipped)"; case "$_sk" in ''|*[!0-9]*) _sk=0 ;; esac
    _ch=0; _user_changed && _ch=1
    printf 'nskip|knob=%s|skipped=%s|last=%s|changed=%s\n' "$(_plan_get knob)" "$_sk" "$(_plan_get last_skip | grep . || echo -)" "$_ch"
  fi
  # One line per night knob for the fleet: what it is, how it stands, never when or where.
  for _k in $KNOBS; do
    _knob "$_k" || { printf 'nknob|%s|not_applicable|-|-|nights=0|pairs=0|median_x1000=0|verdict=-\n' "$_k"; continue; }
    _v="$(grep "|knob=$_k|" "$VERD" 2>/dev/null | tail -n 1)"
    _st=idle
    [ -s "$PLAN" ] && [ "$(_plan_get knob)" = "$_k" ] && _st="$(_plan_get state)"
    # A knob under way reports its plan: the verdict file only knows finished experiments, so
    # the line read nights=0 pairs=0 for as long as an experiment ran - on the page and for the
    # fleet alike.
    case "$_st" in running|canary|await)
      printf 'nknob|%s|%s|%s|%s|nights=%s|pairs=%s|median_x1000=%s|verdict=%s\n' "$_k" "$_st" \
        "$(_plan_get champ)" "$(_plan_get chal)" "$(_count_nights)" "${_np:-0}" "${_nmx:-0}" "$(_f "$_v" verdict | grep . || echo -)"
      continue ;;
    esac
    printf 'nknob|%s|%s|%s|%s|nights=%s|pairs=%s|median_x1000=%s|verdict=%s\n' "$_k" "$_st" \
      "$(_f "$_v" champ | grep . || echo "$K_A")" "$(_f "$_v" chal | grep . || echo "$K_B")" "$(_f "$_v" nights | grep . || echo 0)" \
      "$(_f "$_v" pairs | grep . || echo 0)" "$(_f "$_v" median_x1000 | grep . || echo 0)" "$(_f "$_v" verdict | grep . || echo -)"
  done
  # The last nights, numbers only.
  tail -n 7 "$NIGHTS" 2>/dev/null | awk -F'|' '$1 == "n1" { o = "nnight"
    for (i = 2; i <= NF; i++) { split($i, p, "="); if (p[1] ~ /^(arm|knob|h_x100|mw|awake_x1000|kibps_x10|suspends|segs|applied|ksrc|ksleep_uah|ksleep_vms|kawake_uah|kawake_vms)$/) o = o "|" $i }
    print o }'
}

case "${1:-status}" in
  start) shift; cmd_start "$@" ;;
  stop) cmd_stop ;;
  close) cmd_close ;;
  confirm) shift; cmd_confirm "$@" ;;
  status) cmd_status ;;
  *) echo "usage: $0 start [knob] | stop | close | confirm allow|deny | status" >&2; exit 2 ;;
esac
