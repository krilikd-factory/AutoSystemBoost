DM_DIR="${ASB_DM_DIR:-/data/adb/asb}"
case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
DM_FILE="$DM_DIR/drain_meter"
DM_LIVE="${ASB_DM_LIVE:-/dev/.asb_drain_meter}"
DM_PSY="${ASB_DM_PSY:-/sys/class/power_supply}"
DM_PS="${ASB_DM_PS:-$DM_PSY/battery}"
DM_BL="${ASB_DM_BL:-/sys/class/backlight}"
DM_PROF_FILE="${ASB_DM_PROFILE:-/data/adb/modules/AutoSystemBoost/current_profile}"
DM_PROFILES="smart balanced battery performance stock"
DM_BOOT="${ASB_DM_BOOT:-$DM_LIVE.boot}"
DM_BOOTID="${ASB_DM_BOOTID:-/proc/sys/kernel/random/boot_id}"
dm_b_id=""; dm_b_on=0; dm_b_off=0; dm_b_onx=0; dm_b_pct=""; dm_b_chg=0; dm_b_ts=""; dm_b_scr=""
dm_b_last=0; dm_b_last_s=0; dm_b_last_at=0
dm_b_don=0; dm_bp_on=0; dm_bp_onx=0; dm_bp_prof="-"; dm_bp_since=0

dm_prof=""
dm_prev_ts=""
dm_prev_pct=""
dm_prev_scr=""
dm_off_ts=""
dm_off_pct=""
dm_off_media_s=0
dm_prev_m=0
dm_glance_ts=""
dm_glance_pct=""
# The fuel gauge's charge counter (uAh) at the two ends of the screen-off window, see dm_cc_x.
dm_off_uah=""
dm_glance_uah=""
# One continuous, validated screen-on session per profile. Only completed sessions
# become history; the recurring 30-second sampler must not look like many sessions.
dm_on_s=0; dm_on_x=0; dm_on_at=0
# A glance does not end a night (fix178): a screen-on shorter than this is folded into the
# screen-off window, as the governor's own screen-off meter does. Checking the time once in
# the night split every window under the hour, and no profile ever got a screen-off figure.
DM_GLANCE_S="${ASB_DM_GLANCE_S:-120}"
# A short notification or an audio-thread blip must not discard a whole night. Sustained
# playback still does: count at most two minutes per sample, so suspend cannot invent audio.
DM_MEDIA_REJECT_S="${ASB_DM_MEDIA_REJECT_S:-600}"
dm_dirty=0
dm_flush_ts=0
# Screen-off windows that did not count, and why (fix189). An OP15's meter had no screen-off
# figure for Smart, the profile it runs most, while the governor counted five windows - with
# nothing on disk to say whether the windows were short, had playback in them or ended on the
# charger. "media short charge" counts, then the latest: profile:reason:minutes.
DM_REJ="$DM_DIR/drain_meter.rej"
DM_NIGHT="$DM_DIR/drain_meter.night"
dm_night_x=0; dm_night_s=0; dm_night_at=0
dm_rej_media=0; dm_rej_short=0; dm_rej_charge=0; dm_rej_last="-"
dm_rej() {   # $1 reason  $2 seconds
  case "$1" in
    media) dm_rej_media=$((dm_rej_media + 1)) ;;
    short) dm_rej_short=$((dm_rej_short + 1)) ;;
    charge) dm_rej_charge=$((dm_rej_charge + 1)) ;;
  esac
  dm_rej_last="${dm_prof:-?}:$1:$(($2 / 60))"
  dm_dirty=1
}

dm_get() {
  eval "printf '%s' \"\${dm_${1}_${2}:-0}\""
}

dm_set() {
  eval "dm_${1}_${2}=\$3"
}

# dm_rd VAR PROFILE FIELD: the value into VAR without a subshell. The publish path runs every
# 30 s with the screen on and read 75 values through "$(dm_get ...)", one fork each (R2 audit).
dm_rd() {
  eval "$1=\${dm_${2}_${3}:-0}"
}

dm_night_load() {
  dm_night_x=0; dm_night_s=0; dm_night_at=0
  [ -r "$DM_NIGHT" ] || return 0
  read -r _nx _ns _na < "$DM_NIGHT" 2>/dev/null
  case "${_nx:-x}${_ns:-x}${_na:-x}" in ''|*[!0-9]*) return 0 ;; esac
  [ "${_ns:-0}" -ge 10800 ] && [ "${_na:-0}" -gt 0 ] || return 0
  dm_night_x="$_nx"; dm_night_s="$_ns"; dm_night_at="$_na"
}

dm_load() {
  dm_night_load
  for _dp in $DM_PROFILES; do
    for _df in on_s on_x off_s off_x off_n off_last off_last_s off_last_at on_last on_last_s on_last_at night_last night_last_s night_last_at off_last_src off_last_under night_last_src night_last_under; do dm_set "$_dp" "$_df" 0; done
  done
  if [ -r "$DM_REJ" ]; then
    read -r _rm _rs _rc _rl < "$DM_REJ" 2>/dev/null
    case "$_rm$_rs$_rc" in ''|*[!0-9]*) : ;; *) dm_rej_media="$_rm"; dm_rej_short="$_rs"; dm_rej_charge="$_rc"; dm_rej_last="${_rl:--}" ;; esac
  fi
  [ -r "$DM_FILE" ] || return 0
  while read -r _dp _a _b _c _d _e _f _g _h _i _j _k _l _m _n _x1 _x2 _x3 _x4 _rest; do
    case " $DM_PROFILES " in *" $_dp "*) : ;; *) continue ;; esac
    for _dv in "$_a" "$_b" "$_c" "$_d" "$_e"; do
      case "$_dv" in ''|*[!0-9]*) continue 2 ;; esac
    done
    dm_set "$_dp" on_s "$_a"; dm_set "$_dp" on_x "$_b"
    dm_set "$_dp" off_s "$_c"; dm_set "$_dp" off_x "$_d"; dm_set "$_dp" off_n "$_e"
    # fix253 appends the latest qualifying window. Six-field files from older releases stay
    # valid and simply have no latest-window figure until the next screen-off stretch ends.
    for _dv in "${_f:-0}" "${_g:-0}" "${_h:-0}"; do
      case "$_dv" in ''|*[!0-9]*) _f=0; _g=0; _h=0; break ;; esac
    done
    dm_set "$_dp" off_last "${_f:-0}"; dm_set "$_dp" off_last_s "${_g:-0}"; dm_set "$_dp" off_last_at "${_h:-0}"
    # fix21 appends the latest completed screen-on session and last qualifying night.
    # Old 6/9-field files remain valid and expose no synthetic per-profile history.
    for _dv in "${_i:-0}" "${_j:-0}" "${_k:-0}" "${_l:-0}" "${_m:-0}" "${_n:-0}"; do
      case "$_dv" in ''|*[!0-9]*) _i=0; _j=0; _k=0; _l=0; _m=0; _n=0; break ;; esac
    done
    dm_set "$_dp" on_last "${_i:-0}"; dm_set "$_dp" on_last_s "${_j:-0}"; dm_set "$_dp" on_last_at "${_k:-0}"
    dm_set "$_dp" night_last "${_l:-0}"; dm_set "$_dp" night_last_s "${_m:-0}"; dm_set "$_dp" night_last_at "${_n:-0}"
    # test15 appends how the latest window and the last night were measured (dm_add_off).
    # Older files have no such fields and read as 0 = not recorded.
    for _dv in "${_x1:-0}" "${_x2:-0}" "${_x3:-0}" "${_x4:-0}"; do
      case "$_dv" in ''|*[!0-9]*) _x1=0; _x2=0; _x3=0; _x4=0; break ;; esac
    done
    dm_set "$_dp" off_last_src "${_x1:-0}"; dm_set "$_dp" off_last_under "${_x2:-0}"
    dm_set "$_dp" night_last_src "${_x3:-0}"; dm_set "$_dp" night_last_under "${_x4:-0}"
  done < "$DM_FILE"
}

dm_table() {
  for _dp in $DM_PROFILES; do
    _dl="$_dp"
    for _df in on_s on_x off_s off_x off_n off_last off_last_s off_last_at on_last on_last_s on_last_at night_last night_last_s night_last_at off_last_src off_last_under night_last_src night_last_under; do
      dm_rd _dv "$_dp" "$_df"; _dl="$_dl $_dv"
    done
    printf '%s\n' "$_dl"
  done
}

dm_publish() {
  { dm_table; printf 'current %s\n' "${dm_prof:-none}"; } > "$DM_LIVE.tmp" 2>/dev/null \
    && mv -f "$DM_LIVE.tmp" "$DM_LIVE" 2>/dev/null
}

dm_flush() {
  mkdir -p "$DM_DIR" 2>/dev/null
  dm_table > "$DM_FILE.tmp" 2>/dev/null && mv -f "$DM_FILE.tmp" "$DM_FILE" 2>/dev/null
  printf '%s %s %s %s\n' "$dm_rej_media" "$dm_rej_short" "$dm_rej_charge" "$dm_rej_last" > "$DM_REJ.tmp" 2>/dev/null \
    && mv -f "$DM_REJ.tmp" "$DM_REJ" 2>/dev/null
  dm_dirty=0
  dm_flush_ts="$1"
}

dm_on_finish() {
  [ "${dm_on_s:-0}" -ge 600 ] && [ "${dm_on_x:-0}" -gt 0 ] && [ -n "$dm_prof" ] || { dm_on_s=0; dm_on_x=0; dm_on_at=0; return 0; }
  dm_set "$dm_prof" on_last "$dm_on_x"; dm_set "$dm_prof" on_last_s "$dm_on_s"; dm_set "$dm_prof" on_last_at "${dm_on_at:-0}"
  dm_on_s=0; dm_on_x=0; dm_on_at=0; dm_dirty=1
}

dm_add_on() {
  dm_on_s=$(( ${dm_on_s:-0} + $1 )); dm_on_x=$(( ${dm_on_x:-0} + $2 * 100 ))

  dm_rd _ds "$dm_prof" on_s; dm_rd _dx "$dm_prof" on_x
  _ds=$(( _ds + $1 )); _dx=$(( _dx + $2 * 100 ))
  if [ "$_ds" -gt 14400 ]; then _ds=$((_ds / 2)); _dx=$((_dx / 2)); fi
  dm_set "$dm_prof" on_s "$_ds"; dm_set "$dm_prof" on_x "$_dx"
  dm_dirty=1
}

# test15: the screen-off window by the fuel gauge's charge counter. Whole battery percent cannot
# resolve a night: four steps over 463 min read 0.51 %/h and stand for anything from 0.39 to
# 0.65, and a field night that drew 23 mA read "0.00 %/h" because no step fell inside it.
# The counter is used only when the gauge is believable: a full charge of 1-30 Ah in uAh, both
# readings inside it (a counter in mAh is a thousand times too small and is not), going down,
# and a result inside what the percent steps of the same window allow: N whole steps mean more
# than N-1 percent were drawn, a fifth of slack for a gauge whose percent is not exactly a
# hundredth of its full charge - a counter that barely moved while two steps fell is a stale
# counter, not a night of 0.00 %/h. Upwards the room is a tenth and two percent more: many
# gauges hold 100 % while the first two or three percent go, and a night that began on the
# charger would otherwise be told by its one step. Anything else keeps the percent figure.
# $1/$2 = the counter at the start and the end (uAh), $3 = whole percent moved. The answer in
# _ccx: hundredths of a percent of the full charge.
dm_cc_x() {
  case "${1:-x}${2:-x}" in *[!0-9]*) return 1 ;; esac
  _cf=""; [ -r "$DM_PS/charge_full" ] && read -r _cf < "$DM_PS/charge_full" 2>/dev/null
  case "$_cf" in ''|*[!0-9]*) return 1 ;; esac
  # No leading zero (octal to the shell) and at most eight digits (its arithmetic is 32-bit).
  case " $1 $2 $_cf " in *" 0"*) return 1 ;; esac
  [ "${#1}" -le 8 ] && [ "${#2}" -le 8 ] && [ "${#_cf}" -le 8 ] || return 1
  [ "$_cf" -ge 1000000 ] && [ "$_cf" -le 30000000 ] || return 1
  [ "$1" -gt "$2" ] && [ "$1" -le $(( _cf + _cf / 5 )) ] && [ "$2" -ge $(( _cf / 200 )) ] || return 1
  _ccx=$(( ($1 - $2) / (_cf / 10000) ))
  case "${3:-x}" in ''|*[!0-9]*) return 1 ;; esac
  _ccl=$(( ($3 - 1) * 80 )); [ "$_ccl" -ge 0 ] || _ccl=0
  [ "$_ccx" -ge "$_ccl" ] && [ "$_ccx" -le $(( $3 * 110 + 200 )) ] || return 1
  return 0
}

dm_add_off() {
  # test15: $4 = the same window by the charge counter in hundredths of a percent (dm_cc_x),
  # empty = whole percent steps as before. _ax is what the window drew, _asrc how it is known
  # (1 = percent steps, 2 = charge counter). Whole steps that did not move are no measurement
  # of zero: the window drew less than one step, and _aund is that bound (%/h x100) - published
  # next to the figure, which itself stays 0 as it always was for such a window.
  _ax=$(( $2 * 100 )); _asrc=1; _aund=0
  # A counter figure too small to show in hundredths of a percent an hour is no measurement
  # either: the percent figure and its bound say what is known about such a window.
  case "${4:-}" in ''|*[!0-9]*) : ;; *) [ $(( $4 * 3600 / $1 )) -gt 0 ] && { _ax="$4"; _asrc=2; } ;; esac
  [ "$_asrc" = 1 ] && [ "$2" = 0 ] && _aund=$(( (360000 + $1 - 1) / $1 ))
  # Keep the just-finished window alongside the long-term aggregate. After a night the Monitor
  # must be able to show that night, not only an average dominated by older ones.
  dm_set "$dm_prof" off_last "$(( _ax * 3600 / $1 ))"
  dm_set "$dm_prof" off_last_s "$1"
  dm_set "$dm_prof" off_last_at "${3:-0}"
  dm_set "$dm_prof" off_last_src "$_asrc"; dm_set "$dm_prof" off_last_under "$_aund"
  # Latest completed idle window in this boot, published separately from profile history.
  dm_b_last=$(( _ax * 3600 / $1 )); dm_b_last_s="$1"; dm_b_last_at="${3:-0}"
  # Only an overnight window of at least three hours, ending from 04:00 through 11:59 local
  # time, may be called "last night". A daytime idle stretch remains generic history instead.
  # If the ROM's date cannot convert epoch time, leave the last proven night untouched.
  if [ "$1" -ge 10800 ] && [ "${3:-0}" -gt 0 ] 2>/dev/null; then
    _nh="$(date -d "@$3" '+%H' 2>/dev/null)"
    case "$_nh" in
      04|05|06|07|08|09|10|11)
        dm_night_x=$(( _ax * 3600 / $1 )); dm_night_s="$1"; dm_night_at="$3"
        dm_set "$dm_prof" night_last "$dm_night_x"; dm_set "$dm_prof" night_last_s "$1"; dm_set "$dm_prof" night_last_at "$3"
        dm_set "$dm_prof" night_last_src "$_asrc"; dm_set "$dm_prof" night_last_under "$_aund"
        mkdir -p "$DM_DIR" 2>/dev/null
        # The first line is what it always was; how the night was measured goes on a second
        # one, which the readers of the first never see.
        printf '%s %s %s\nsrc=%s under=%s\n' "$dm_night_x" "$dm_night_s" "$dm_night_at" "$_asrc" "$_aund" > "$DM_NIGHT.tmp" 2>/dev/null \
          && mv -f "$DM_NIGHT.tmp" "$DM_NIGHT" 2>/dev/null
        # Plan Y1: every proven night is kept (end time, seconds, %/h x100), so a wakeup rule
        # can be shown with the nights before and after it. At most 60 lines.
        printf '%s %s %s\n' "$3" "$1" "$dm_night_x" >> "$DM_NIGHT.log" 2>/dev/null \
          && tail -n 60 "$DM_NIGHT.log" > "$DM_NIGHT.log.tmp" 2>/dev/null && mv -f "$DM_NIGHT.log.tmp" "$DM_NIGHT.log" 2>/dev/null ;;
    esac
  fi
  dm_rd _ds "$dm_prof" off_s; dm_rd _dx "$dm_prof" off_x; dm_rd _dn "$dm_prof" off_n
  _ds=$(( _ds + $1 )); _dx=$(( _dx + _ax )); _dn=$(( _dn + 1 ))
  if [ "$_ds" -gt 172800 ]; then
    _ds=$((_ds / 2)); _dx=$((_dx / 2)); _dn=$((_dn / 2)); [ "$_dn" -ge 1 ] || _dn=1
  fi
  dm_set "$dm_prof" off_s "$_ds"; dm_set "$dm_prof" off_x "$_dx"; dm_set "$dm_prof" off_n "$_dn"
  dm_dirty=1
}

dm_step() {
  _n="$1"; _p="$2"; _c="$3"; _s="$4"; _pf="$5"; _m="$6"; _u="${7:-}"
  case " $DM_PROFILES " in *" $_pf "*) : ;; *) _pf="" ;; esac
  if [ "$_pf" != "$dm_prof" ]; then
    dm_on_finish
    dm_prof="$_pf"; dm_on_s=0; dm_on_x=0; dm_on_at=0; dm_prev_ts=""; dm_prev_scr=""; dm_off_ts=""; dm_off_media_s=0; dm_glance_ts=""
  fi
  [ -n "$dm_prof" ] || return 0
  case "$_p" in ''|*[!0-9]*) dm_prev_ts=""; return 0 ;; esac
  case "$_n" in ''|*[!0-9]*) return 0 ;; esac
  if [ "$_c" = 1 ]; then
    dm_on_finish
    # A window of ten minutes or more ended by the charger is worth knowing about.
    [ -n "$dm_off_ts" ] && [ $((_n - dm_off_ts)) -ge 600 ] && dm_rej charge $((_n - dm_off_ts))
    dm_prev_ts=""; dm_off_ts=""; dm_off_media_s=0; dm_glance_ts=""; dm_prev_scr="$_s"
    return 0
  fi
  if [ "$_s" = 1 ]; then
    [ "${dm_on_s:-0}" -gt 0 ] || dm_on_at="$_n"
    if [ -n "$dm_off_ts" ]; then
      # The window ends where the screen came on, once it has stayed on past a glance.
      [ -n "$dm_glance_ts" ] || { dm_glance_ts="$_n"; dm_glance_pct="$_p"; dm_glance_uah="$_u"; }
      if [ $((_n - dm_glance_ts)) -ge "$DM_GLANCE_S" ]; then
        _dd=$((dm_glance_ts - dm_off_ts)); _dq=$((dm_off_pct - dm_glance_pct))
        # L12: playback must also be a tenth of the window - an eight-hour night is not
        # "music" for ten minutes of notification blips.
        _mrej="$DM_MEDIA_REJECT_S"; [ $((_dd / 10)) -gt "$_mrej" ] && _mrej=$((_dd / 10))
        if [ "$_dd" -ge 3600 ] && [ "$dm_off_media_s" -lt "$_mrej" ] && [ "$_dq" -ge 0 ] && [ "$_dq" -le 50 ]; then
          _dcx=""; dm_cc_x "$dm_off_uah" "$dm_glance_uah" "$_dq" && _dcx="$_ccx"
          dm_add_off "$_dd" "$_dq" "$dm_glance_ts" "$_dcx"
        elif [ "$_dd" -ge 3600 ] && [ "$dm_off_media_s" -ge "$_mrej" ]; then
          dm_rej media "$_dd"
        elif [ "$_dd" -ge 600 ] && [ "$_dd" -lt 3600 ]; then
          dm_rej short "$_dd"
        fi
        dm_off_ts=""; dm_off_media_s=0; dm_glance_ts=""
      fi
    fi
    if [ "$dm_prev_scr" = 1 ] && [ -n "$dm_prev_ts" ]; then
      _dd=$((_n - dm_prev_ts)); _dq=$((dm_prev_pct - _p))
      if [ "$_dd" -gt 0 ] && [ "$_dd" -le 90 ]; then
        { [ "$_dq" -gt 0 ] && [ "$_dq" -le 5 ]; } || _dq=0
        dm_add_on "$_dd" "$_dq"
      fi
    fi
  else
    dm_on_finish
    # Off again within the glance: the same window goes on.
    dm_glance_ts=""
    if [ -z "$dm_off_ts" ]; then dm_off_ts="$_n"; dm_off_pct="$_p"; dm_off_uah="$_u"; dm_off_media_s=0; fi
    # Only sustained playback invalidates an idle window. Two one-minute samples used to throw
    # away a whole five-hour night after a notification or an audio-thread blip. The first
    # screen-off sample is not timed: it can still contain activity from screen-on playback.
    # L12: two playing samples in a row. On a phone without a readable PCM state one
    # AudioOut thread blip (a notification) read as playback and cost the OP15 its night.
    if [ "$_m" = 1 ] && [ "$dm_prev_m" = 1 ] && [ "$dm_prev_scr" = 0 ] && [ -n "$dm_prev_ts" ]; then
      _md=$((_n - dm_prev_ts))
      if [ "$_md" -gt 0 ]; then
        [ "$_md" -le 120 ] || _md=120
        dm_off_media_s=$((dm_off_media_s + _md))
      fi
    fi
  fi
  dm_prev_ts="$_n"; dm_prev_pct="$_p"; dm_prev_scr="$_s"; dm_prev_m="$_m"
  return 0
}

dm_screen() {
  _dsv="$(getprop debug.tracing.screen_state 2>/dev/null)"
  case "$_dsv" in
    2|6) return 0 ;;
    1|3|4) return 1 ;;
  esac
  for _db in "$DM_BL"/*/brightness; do
    [ -r "$_db" ] || continue
    _dbv=0; read -r _dbv < "$_db" 2>/dev/null
    [ "${_dbv:-0}" -gt 0 ] 2>/dev/null && return 0
  done
  return 1
}

dm_charging() {
  _dst=""; [ -r "$DM_PS/status" ] && read -r _dst < "$DM_PS/status" 2>/dev/null
  case "$_dst" in
    Charging|Full) return 0 ;;
    Discharging) return 1 ;;
  esac
  for _dsn in usb ac dc wireless wls pc_port; do
    _dso=""; [ -r "$DM_PSY/$_dsn/online" ] && read -r _dso < "$DM_PSY/$_dsn/online" 2>/dev/null
    [ "$_dso" = 1 ] && return 0
  done
  return 1
}

dm_boot_load() {
  dm_b_id=""; [ -r "$DM_BOOTID" ] && read -r dm_b_id < "$DM_BOOTID" 2>/dev/null
  dm_b_id="$(printf '%s' "$dm_b_id" | tr -dc '0-9a-f' | cut -c1-12)"
  [ -n "$dm_b_id" ] || dm_b_id=0
  dm_b_on=0; dm_b_off=0; dm_b_onx=0; dm_b_pct=""; dm_b_chg=0; dm_b_ts=""; dm_b_scr=""
  dm_b_last=0; dm_b_last_s=0; dm_b_last_at=0
  dm_b_don=0; dm_bp_on=0; dm_bp_onx=0; dm_bp_prof="-"; dm_bp_since=0
  [ -r "$DM_BOOT" ] || return 0
  read -r _bi _bon _boff _bonx _blast _blasts _blastat _bdon _bpon _bponx _bpprof _bpsince < "$DM_BOOT" 2>/dev/null
  [ "$_bi" = "$dm_b_id" ] || return 0
  case "$_bon$_boff${_bonx:-0}${_blast:-0}${_blasts:-0}${_blastat:-0}" in ''|*[!0-9]*) return 0 ;; esac
  dm_b_on="$_bon"; dm_b_off="$_boff"; dm_b_onx="${_bonx:-0}"
  dm_b_last="${_blast:-0}"; dm_b_last_s="${_blasts:-0}"; dm_b_last_at="${_blastat:-0}"
  case "${_bdon:-x}${_bpon:-x}${_bponx:-x}${_bpsince:-x}" in *[!0-9]*) return 0 ;; esac
  dm_b_don="$_bdon"
  case " $DM_PROFILES " in *" ${_bpprof:-x} "*) : ;; *) return 0 ;; esac
  dm_bp_on="$_bpon"; dm_bp_onx="$_bponx"; dm_bp_prof="$_bpprof"; dm_bp_since="$_bpsince"
}

dm_boot_step() {
  _bpf="${5:-}"; _bpnew=0
  case " $DM_PROFILES " in *" $_bpf "*) : ;; *) _bpf="" ;; esac
  if [ -n "$_bpf" ] && [ "$_bpf" != "$dm_bp_prof" ]; then
    dm_bp_prof="$_bpf"; dm_bp_on=0; dm_bp_onx=0; dm_bp_since="$1"; _bpnew=1
  fi
  if [ -n "$dm_b_ts" ]; then
    _bd=$(( $1 - dm_b_ts ))
    if [ "$_bd" -gt 0 ]; then
      if [ "$dm_b_scr" = 1 ]; then
        _bon_step=30; [ "$_bd" -le 120 ] && _bon_step="$_bd"
        dm_b_on=$((dm_b_on + _bon_step))
        [ "$_bd" -le 120 ] || dm_b_off=$((dm_b_off + _bd - 30))
        # SOC-derived percent/hour for this boot only. Charging, resets and implausible
        # jumps are excluded; sampled current_now is deliberately not used here.
        if [ "$_bd" -le 120 ] && [ "${3:-}" != '' ] && [ "$dm_b_pct" != '' ] && [ "${4:-0}" = 0 ] && [ "$dm_b_chg" = 0 ]; then
          case "$3$dm_b_pct" in *[!0-9]*) : ;; *)
            _bq=$((dm_b_pct - $3))
            if [ "$_bq" -ge 0 ] && [ "$_bq" -le 5 ]; then
              dm_b_onx=$((dm_b_onx + _bq * 100)); dm_b_don=$((dm_b_don + _bd))
              if [ -n "$_bpf" ] && [ "$_bpnew" = 0 ]; then
                dm_bp_on=$((dm_bp_on + _bd)); dm_bp_onx=$((dm_bp_onx + _bq * 100))
              fi
            fi ;;
          esac
        fi
      else
        dm_b_off=$((dm_b_off + _bd))
      fi
    fi
  fi
  dm_b_ts="$1"; dm_b_scr="$2"; dm_b_pct="${3:-}"; dm_b_chg="${4:-0}"
  printf '%s %s %s %s %s %s %s %s %s %s %s %s\n' "$dm_b_id" "$dm_b_on" "$dm_b_off" "$dm_b_onx" \
    "$dm_b_last" "$dm_b_last_s" "$dm_b_last_at" "$dm_b_don" "$dm_bp_on" "$dm_bp_onx" "$dm_bp_prof" "$dm_bp_since" > "$DM_BOOT.tmp" 2>/dev/null \
    && mv -f "$DM_BOOT.tmp" "$DM_BOOT" 2>/dev/null
  return 0
}

dm_loop() {
  dm_load
  dm_boot_load
  _dl_dir="$(dirname "$0")"
  [ -r "$_dl_dir/asb_audio_activity.sh" ] && . "$_dl_dir/asb_audio_activity.sh"
  while :; do
    _ln="$(date +%s 2>/dev/null)"
    _lp=""; [ -r "$DM_PS/capacity" ] && read -r _lp < "$DM_PS/capacity" 2>/dev/null
    _lc=0; dm_charging && _lc=1
    _ls=0; dm_screen && _ls=1
    _lf=""; [ -r "$DM_PROF_FILE" ] && read -r _lf < "$DM_PROF_FILE" 2>/dev/null
    _lm=0
    if [ "$_ls" = 0 ] && command -v asb_audio_sig >/dev/null 2>&1; then
      # The thread-activity probe compares with its previous call, and it is only called with
      # the screen off - so the first call after a screen-on period counted everything the
      # audio threads did while the phone was in use (taps, a video) as screen-off playback,
      # and every window was dropped as "music". The ROMs without readable PCM status (the
      # OP15 among them) measured no screen-off drain at all (fix178). Start it afresh here.
      [ "$dm_prev_scr" = 0 ] || _aa_prev=""
      asb_audio_sig
      [ -n "${_aa_sig:-}" ] && _lm=1
    fi
    # The charge counter is read only at the two ends of a screen-off window: when the screen
    # goes off with no window open, and when it comes on over one.
    _lu=""
    if { [ "$_ls" = 0 ] && [ -z "$dm_off_ts" ]; } || { [ "$_ls" = 1 ] && [ -n "$dm_off_ts" ] && [ -z "$dm_glance_ts" ]; }; then
      [ -r "$DM_PS/charge_counter" ] && read -r _lu < "$DM_PS/charge_counter" 2>/dev/null
    fi
    _was="$dm_prof"; _was_scr="$dm_prev_scr"
    dm_boot_step "$_ln" "$_ls" "$_lp" "$_lc" "$_lf"
    dm_step "$_ln" "$_lp" "$_lc" "$_ls" "$_lf" "$_lm" "$_lu"
    if [ "$dm_dirty" = 1 ] || [ "$_was" != "$dm_prof" ]; then dm_publish; fi
    if [ "$dm_dirty" = 1 ]; then
      if [ "$_was" != "$dm_prof" ] || { [ "$_was_scr" = 1 ] && [ "$_ls" = 0 ]; } || [ $((_ln - dm_flush_ts)) -ge 600 ]; then
        dm_flush "$_ln"
      fi
    fi
    [ -s "$DM_LIVE" ] || dm_publish
    if [ "$_ls" = 1 ]; then sleep 30; else sleep 60; fi
  done
}

case "${1:-}" in
  run)
    _dl_pid="$DM_LIVE.pid"
    if [ -r "$_dl_pid" ]; then
      read -r _dl_old < "$_dl_pid" 2>/dev/null
      [ -n "${_dl_old:-}" ] && kill -0 "$_dl_old" 2>/dev/null && exit 0
    fi
    echo $$ > "$_dl_pid" 2>/dev/null
    dm_loop
    ;;
esac
