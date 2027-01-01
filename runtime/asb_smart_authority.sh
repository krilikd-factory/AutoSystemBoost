#!/system/bin/sh
# Smart V8 stage 4: the authority desk. One place decides how far Smart may go per lever class
# (report, ask, autopilot), keeps the proposals the user accepts or declines, the daily limit of
# automatic changes (G4) and the journal of every change with its undo and "don't touch" (G5, in
# the Evolution journal format). It never writes another owner's setting: the governor chooses
# the refresh ceiling and asb_ltpo_touch.sh applies it; asb_smart7.sh restricts and restores a
# background app; asb_doze_apply.sh and asb_night_charge.sh read the grant files written here.
# Runs on the service's five-minute pass and from the WebUI. Starts no worker, polls nothing.
# Smart V8 stage 5 adds two classes: "unusual" (U12 - hold back on a day the governor found unusual,
# "want|unusual|<day>|<why>" in /dev/.asb/smart_goal.txt; a G3 jank guard there rolls it back) and
# "morning" (A10 - a few minutes before the learned wake, on the charger with the screen off, after
# the R6 night window ended: the launcher's and the trusted morning apps' files read into the file
# cache by runtime/asb_morning_prefetch.sh; no app is ever started).
# Smart V8 stage 6 adds four classes, read from the governor's /dev/.asb/smart_heat.txt: "thermal"
# (A6/R10 - a game's sustainable point, target the package, value the steps under the profile's
# ceiling; once granted the governor moves the point itself and every move is journaled here as a
# verdict; its G3 guard rolls it back), "zram" (T6 - night zram recompression on the KRILIKD
# kernel, run here inside the learned night window by runtime/asb_zram_recomp.sh), "cached" (T7 -
# the cached-process limit by RAM, written and read back by runtime/asb_cached_procs.sh, checked on
# every pass and given up when the system overrides it, until another ROM build) and "warm" (T10 -
# the governor reads the trusted next apps into the file cache on screen-on or on the charger once
# granted; the measured effect is asb_morning_prefetch.sh effect).
# Class "quiet_charge_night" (B6 by Smart): the grant file smart_auth/quiet_charge (start/end HHMM,
# learned night to the charge-to-wake end or wake - lead - 60 min) makes asb_charge_extra.sh lower the
# charge current inside it while night_quiet_charge is off; no B6 node or a failed live test hides it.
#
#   status | tick | accept <id> | decline <id> | undo <seq> | notouch <pkg> on|off | verify | restore-all
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
D="${ASB_AU_DIR:-/data/adb/asb/smart_auth}"
CONF="${ASB_AU_CONF:-$MODDIR/config/governor.conf}"
RSTATE="${ASB_AU_STATE:-/dev/.asb/state}"
SUM="${ASB_AU_SUM:-/dev/.asb/smart_authority.txt}"
T11="${ASB_AU_T11:-/dev/.asb/smart_r5_candidates}"
WS="${ASB_AU_WS:-/data/adb/asb/smart_working_set}"
PSY="${ASB_AU_PSY:-/sys/class/power_supply/battery}"
PSYROOT="${ASB_AU_PSYROOT:-${PSY%/*}}"
KE="${ASB_AU_KE:-/sys/kernel/krilikd/energy}"
NETD="${ASB_AU_NET:-/sys/class/net}"
S7="${ASB_AU_S7:-$MODDIR/runtime/asb_smart7.sh}"
EVO="${ASB_AU_EVO:-$MODDIR/runtime/asb_evolution.sh}"
EVOX="${ASB_AU_EVOX:-$MODDIR/runtime/asb_evolution_exec.sh}"
EVOD="${ASB_AU_EVOD:-/data/adb/asb/evolution}"
DOZE="${ASB_AU_DOZE:-$MODDIR/runtime/asb_doze_apply.sh}"
NCH="${ASB_AU_NC:-$MODDIR/runtime/asb_night_charge.sh}"
SAFE="${ASB_AU_SAFE:-/dev/.asb/safe_mode}"
LOGROOT="${ASB_AU_LOGS:-/sdcard/ASB/logs}"
LOGLOCK="${ASB_AU_LOGLOCK:-/data/adb/asb/logkit/full_day_webui.lock/output_dir}"
KEEP="${ASB_AU_KEEP:-/data/adb/asb/doze_whitelist_keep}"
LSPMOD="${ASB_AU_LSPMOD:-${D%/*}/zygisk_lsposed_modules}"
NFL="${ASB_AU_NOTIF:-/data/adb/asb/notif_fix}"
S7EVID="${ASB_AU_S7EVID:-/data/adb/asb/smart7/evidence}"
S5="${ASB_AU_S5:-/dev/.asb/smart_goal.txt}"
PREFETCH="${ASB_AU_PREFETCH:-$MODDIR/runtime/asb_morning_prefetch.sh}"
S6="${ASB_AU_S6:-/dev/.asb/smart_heat.txt}"
ZRS="${ASB_AU_ZRAM:-$MODDIR/runtime/asb_zram_recomp.sh}"
CPS="${ASB_AU_CACHED:-$MODDIR/runtime/asb_cached_procs.sh}"
CXS="${ASB_AU_CX:-$MODDIR/runtime/asb_charge_extra.sh}"
REPORT_DAYS=14
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"
command -v asb_set_get >/dev/null 2>&1 || asb_set_get() { settings get "$1" "$2" 2>/dev/null; }
CLASSES='refresh background doze radio charging quiet_night unusual morning thermal zram cached warm quiet_charge_night'

NL='
'
# V67-test6: this desk runs every five minutes and one pass started 335 processes (date, awk, cut,
# grep, tr and - Android's shell having no printf - printf). Inside a pass the clock, the settings,
# the state and the small ledgers are read by the shell itself.
_now() { [ -z "${_au_now:-}" ] || { echo "$_au_now"; return 0; }; case "${ASB_AU_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_AU_NOW" ;; esac; }
_mod() {
  case "${ASB_AU_MIN:-}" in ''|*[!0-9]*) ;; *) echo "$ASB_AU_MIN"; return 0 ;; esac
  [ -z "${_au_mod:-}" ] || { echo "$_au_mod"; return 0; }
  _mh="$(date +'%H %M' 2>/dev/null)"; _h="${_mh%% *}"; _m="${_mh##* }"
  case "$_h$_m" in ''|*[!0-9]*) echo 720 ;; *) echo $((1$_h * 60 + 1$_m - 6100)) ;; esac
}
_num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
_pkgok() {
  case "$1" in ''|*[!A-Za-z0-9_.]*|.*|*..*|*.) return 1 ;; *.*) return 0 ;; esac
  return 1
}
# test65: a tick reads governor.conf and the governor state once (_AU_SNAP=1) and parses the
# keys from those copies; outside a tick every call reads the file as before.
_cfg() {
  if [ "${_AU_SNAP:-0}" = 1 ]; then
    eval "_cv=\"\${_ac_$1-}\""
  else
    _cv="$(grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -n 1 | sed 's/^[^=]*=//' | tr -d ' \r')"
  fi
  printf '%s\n' "${_cv:-$2}"
}
# One pass reads each file once into variables (_ac_KEY, _as_KEY); the first line of a key counts.
# V67-test7: not one long string cut with ${x#*key=}. mksh tries that cut at every position, so a
# key near the end of governor.conf cost 125 ms of CPU a look, dozens of looks a pass - a field
# phone (13R) spent 250 s more in an hour on it than with awk.
_snap_vars() {
  awk -v q="'" -v p1="$1" -v f1="$2" -v p2="$3" -v f2="$4" -v r1="$5" -v r2="$6" -v r3="$7" '
    function vars(p, f,   l, i, k, v) {
      while ((getline l < f) > 0) {
        sub(/^[ \t]+/, "", l); if (l !~ /^[A-Za-z0-9_]+=/) continue
        i = index(l, "="); k = substr(l, 1, i - 1); if ((p k) in seen) continue; seen[p k] = 1
        v = substr(l, i + 1); gsub(/[ \r]/, "", v); gsub(q, "", v); print p k "=" q v q
      }
    }
    function tag(t) { if (!(t in tg)) { tg[t] = 1; o = o t " " } }
    function tags(f,   l, a, n) {
      if (f == "") return
      while ((getline l < f) > 0) {
        n = split(l, a, "|"); if (n < 2 || a[1] !~ /^[a-z0-9_]+$/) continue
        tag(a[1]); if (a[2] ~ /^[a-z0-9_]+$/) tag(a[1] "|" a[2])
      }
    }
    BEGIN { o = " "; vars(p1, f1); vars(p2, f2); tags(r1); tags(r2); tags(r3); print "_au_tags=" q o q }' 2>/dev/null
}
# One awk for the pass: the settings and the state as variables, and which kinds of lines the
# governor's three reports hold ("want|refresh", "opened", ...), so that a class none of them
# mentions starts nothing.
_snap() {
  eval "$(_snap_vars _ac_ "$CONF" _as_ "$RSTATE" "$S6" "$SUM" "$S5")"
  _AU_SNAP=1
}
_has() {
  [ "${_AU_SNAP:-0}" = 1 ] || return 0
  case "$_au_tags" in *" $1 "*) return 0 ;; esac
  return 1
}
_st() {
  if [ "${_AU_SNAP:-0}" = 1 ]; then
    eval "_cv=\"\${_as_$1-}\""; [ -z "$_cv" ] || printf '%s\n' "$_cv"
    return 0
  fi
  sed -n "s/^$1=//p" "$RSTATE" 2>/dev/null | head -n 1 | tr -d ' \r'
}
# In Android's shell every $(function) is a fork, and a pass did about three hundred of them for
# answers it already holds in variables. The _V* readers leave the answer in _V instead of printing
# it; the caller uses it at once, the next reader overwrites it.
_Vrd() {
  _V=""; [ -r "$1" ] && { read -r _V < "$1"; } 2>/dev/null
  case "$_V" in *[!A-Za-z0-9_./:,+-]*) _V="$(printf '%s\n' "$_V" | tr -d ' \r')" ;; esac
}
_rd() { _Vrd "$1"; printf '%s\n' "$_V"; }
_Vcfg() {
  if [ "${_AU_SNAP:-0}" = 1 ]; then eval "_V=\"\${_ac_$1-}\""; [ -n "$_V" ] || _V="$2"; else _V="$(_cfg "$1" "$2")"; fi
}
_Vst() { if [ "${_AU_SNAP:-0}" = 1 ]; then eval "_V=\"\${_as_$1-}\""; else _V="$(_st "$1")"; fi; }
_Vnow() { _V="${_au_now:-}"; [ -n "$_V" ] || _V="$(_now)"; }
_Vmod() { _V="${_au_mod:-}"; [ -n "$_V" ] || _V="$(_mod)"; }
_Vlast() { _V=""; if _line "$D/last" "$1"; then _f2 "$_ln"; _V="$_fv"; fi; }
# Field $1 of the "|" line $2.
_Vfld() {
  _V="$2"; _vi="$1"
  while [ "$_vi" -gt 1 ]; do case "$_V" in *"|"*) _V="${_V#*"|"}" ;; *) _V=""; return 0 ;; esac; _vi=$((_vi - 1)); done
  _V="${_V%%"|"*}"
}
_Vkey() {
  _V_def=2; _V_key=""   # a class an older build left in a ledger has no setting
  case "$1" in
    refresh) _V_key=smart_refresh; _V_def=3 ;; background) _V_key=smart_bg_apps ;; doze) _V_key=smart_doze ;;
    radio) _V_key=smart_radio; _V_def=1 ;; charging) _V_key=smart_charge_wake ;; quiet_night) _V_key=smart_quiet_night ;;
    unusual) _V_key=smart_unusual ;; morning) _V_key=smart_morning ;;
    thermal) _V_key=smart_thermal_point; _V_def=3 ;; zram) _V_key=smart_zram_recomp ;; cached) _V_key=smart_cached_procs ;;
    warm) _V_key=smart_warm_start; _V_def=3 ;; quiet_charge_night) _V_key=smart_quiet_charge ;;
  esac
}
_Vlvl() {
  _Vkey "$1"; _vd="$_V_def"
  _Vcfg "$_V_key" "$_vd"
  _num "$_V" || _V="$_vd"
  [ "$_V" -le 3 ] || _V=3
}
_level() { _Vlvl "$1"; echo "$_V"; }
# The line of a small "key|..." ledger whose first field is $2 (and the second $3, when given), into _ln.
_line() {
  _ln=""; [ -s "$1" ] || return 1
  while IFS= read -r _lx || [ -n "$_lx" ]; do
    case "$_lx" in "$2|$3"|"$2|$3|"*) _ln="$_lx"; return 0 ;; "$2|"*) [ $# -gt 2 ] || { _ln="$_lx"; return 0; } ;; esac
  done < "$1"
  return 1
}
_f2() { _fv="${1#*"|"}"; _fv="${_fv%%"|"*}"; }
_Vdays() { _V=0; if _line "$D/ladder" "$1"; then _f2 "$_ln"; case "$_fv" in ''|*[!0-9]*) ;; *) _V="$_fv" ;; esac; fi; }
_days() { _Vdays "$1"; echo "$_V"; }
_trust() { _Vcfg smart_trust 0; [ "$_V" = 1 ]; }
_Veff() {
  _Vlvl "$1"; _el="$_V"
  [ "$_el" -gt 1 ] || return 0
  if ! _trust; then _Vdays "$1"; [ "$_V" -ge "$REPORT_DAYS" ] || _el=1; fi
  _V="$_el"
}
_eff() { _Veff "$1"; echo "$_V"; }
_limit() { _trust && { echo 10; return 0; }; _dl="$(_cfg smart_daily_changes 2)"; _num "$_dl" || _dl=2; [ "$_dl" -gt 10 ] && _dl=10; echo "$_dl"; }

_journal() {
  JSEQ=0; _au_used=""
  mkdir -p "$D" 2>/dev/null
  _jo="$(ASB_EVO_DIR="$D" MODDIR="$MODDIR" ASB_EVO_NOW="${ASB_AU_NOW:-}" sh "$EVO" note "$1" "$2" 2>/dev/null)"
  case "$_jo" in *result=recorded*) ;; *) return 1 ;; esac
  JSEQ="$(tail -n 1 "$D/journal" 2>/dev/null | cut -d'|' -f1)"
  _num "$JSEQ" || JSEQ=0
  return 0
}
_used() {
  [ -s "$D/journal" ] || { echo 0; return 0; }
  awk -F'|' -v now="$(_now)" '$3 == "note:apply" && $4 ~ /(^|;)by=smart(;|$)/ && now - $2 < 86400 && now >= $2 { n++ } END { print n + 0 }' "$D/journal"
}
_granted() { ! _line "$D/granted" "$1" "$2" || printf '%s\n' "$_ln"; }
_is_granted() { _line "$D/granted" "$1" "$2"; }
_notouch() { grep -qxF "$1" "$D/notouch" 2>/dev/null; }
# Never restricted, whatever else says so (_r5_pick), beside the lists in KEEP, LSPMOD and NFL.
PROT_RE='authenticator|\.auth\.|\.otp\.|twofactor|passkey|\.mfa\.|bluetooth|wearable|\.wear\.|watch|fitbit|garmin|amazfit|zepp|huami|health|truecaller|callerid|callblock|vpn|wireguard|\.clock|alarm|maps|navi|waze|^org\.telegram\.|^com\.whatsapp|^org\.thoughtcrime\.securesms|^im\.vector\.|^com\.viber\.|^com\.discord$|^com\.Slack$|^com\.microsoft\.teams|^com\.skype\.|^jp\.naver\.line\.|^com\.facebook\.orca$|^com\.kakao\.talk$|^com\.tencent\.mm$|^com\.wire$|^ch\.threema\.|^com\.google\.android\.gm$|^com\.microsoft\.office\.outlook$|\.mail|\.email|music|player|audio|podcast|audiobook|radio|spotify|deezer|tidal|soundcloud|vlc|aimp|^com\.zoom\.|^us\.zoom\.|launcher|\.home$|inputmethod|keyboard|^com\.android\.|^com\.google\.android\.gms|^com\.oplus\.|^com\.coloros\.|^com\.heytap\.|^com\.oneplus\.'
# The user's own apps, asked of Package Manager once a day.
_userapps_fresh() {
  _ua="$D/user_apps"; _uat=""
  { read -r _uat < "$_ua"; } 2>/dev/null; _num "$_uat" || _uat=0
  _Vnow; _uad=$((_V - _uat))
  [ "$_uad" -lt 0 ] || [ "$_uad" -ge 86400 ] || return 0
  { _now; pm list packages -3 2>/dev/null | sed -n 's/^package:\([A-Za-z0-9_.]*\).*/\1/p' | head -n 600; } > "$_ua.t" 2>/dev/null && mv -f "$_ua.t" "$_ua"
}
_set_line() {
  _sf="$1"; _sk="$2"; _sl="$3"
  # test65: an unchanged line is not rewritten (a tick re-stored "screen|1" every pass).
  if [ -n "$_sl" ] && _line "$_sf" "$_sk" && [ "$_ln" = "$_sl" ]; then return 0; fi
  { [ ! -f "$_sf" ] || while IFS= read -r _lx || [ -n "$_lx" ]; do
      case "$_lx" in "$_sk"|"$_sk|"*) ;; *) printf '%s\n' "$_lx" ;; esac
    done < "$_sf"
    [ -z "$_sl" ] || printf '%s\n' "$_sl"; } > "$_sf.t" 2>/dev/null && mv -f "$_sf.t" "$_sf"
}
_get_line() { _line "$D/last" "$1" || return 0; _f2 "$_ln"; echo "$_fv"; }
_put_last() { _set_line "$D/last" "$1" "$1|$2"; }

_night() {
  NREADY=0; NSLEEP=-1; NWAKE=-1
  _Vst night_auto_ready; [ "$_V" = 1 ] || return 0
  _Vst night_sleep_min; _ns="$_V"; _Vst night_wake_min
  if _num "$_ns" && _num "$_V"; then NREADY=1; NSLEEP="$_ns"; NWAKE="$_V"; fi
}
_in_win() {
  [ "$NREADY" = 1 ] || return 1
  _Vmod; _iw="$_V"; _ia=$(( ($1 + 1440) % 1440 )); _ib=$(( ($2 + 1440) % 1440 ))
  if [ "$_ia" -gt "$_ib" ]; then [ "$_iw" -ge "$_ia" ] || [ "$_iw" -lt "$_ib" ]; else [ "$_iw" -ge "$_ia" ] && [ "$_iw" -lt "$_ib" ]; fi
}
_hm() { printf '%02d:%02d' $(( ($1 + 1440) % 1440 / 60 )) $(( ($1 + 1440) % 60 )); }
_plugged() {
  for _pl in usb ac wireless dc; do _Vrd "$PSYROOT/$_pl/online"; [ "$_V" = 1 ] && return 0; done
  _Vrd "$PSY/status"; case "$_V" in Charging|Full) return 0 ;; esac
  return 1
}
_screen_on() { _Vst screen; [ "$_V" = 1 ]; }
_energy() {
  if [ -r "$KE" ]; then
    _ke="$(awk -F= '$1 == "contract" { c = $2 } $1 == "source" { s = $2 } $1 == "sleep_uah" { a = $2; n++ } $1 == "awake_uah" { b = $2; n++ }
      END { if (c == 1 && s ~ /^battery/ && n == 2) print a + b }' "$KE" 2>/dev/null)"
    _num "$_ke" && { echo "krilikd $_ke"; return 0; }
  fi
  _cc="$(_rd "$PSY/charge_counter")"
  _num "$_cc" && { echo "charge_counter $_cc"; return 0; }
  echo "none 0"
}
_aod() {
  for _ak in secure:doze_always_on secure:aod_mode system:aod_mode secure:oplus_aod_switch system:oplus_customize_aod_switch; do
    _av="$(asb_set_get "${_ak%%:*}" "${_ak##*:}" 2>/dev/null | tr -d ' \r')"
    case "$_av" in ''|null) continue ;; 0) echo 0; return 0 ;; *) echo 1; return 0 ;; esac
  done
  echo -
}

_alarm_read() {
  _ar="$(_get_line alarm_read)"; _num "$_ar" || _ar=0
  [ $(( $(_now) - _ar )) -ge 1800 ] || [ $(( $(_now) - _ar )) -lt 0 ] || return 0
  _Vnow; _put_last alarm_read "$_V"
  _t=""; command -v timeout >/dev/null 2>&1 && _t="timeout 5"
  _al="$($_t dumpsys alarm 2>/dev/null | awk '
    /[Nn]ext alarm clock|nextAlarmClock|NextAlarmClock/ { f = 1; c = 0 }
    f { c++; s = $0
        if (match(s, /time[:=][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]/)) { print substr(s, RSTART + 5, 10); exit }
        if (c > 6) f = 0 }')"
  _num "$_al" || _al=0
  _put_last alarm "$_al"
}
_Valarm() {
  _Vnow; _an="$_V"; _Vlast alarm; _aa="$_V"; _V=-1
  _num "$_aa" || return 0
  [ "$_aa" -gt "$_an" ] && [ $(( _aa - _an )) -lt 86400 ] || return 0
  _Vmod; _V=$(( ( _V + (_aa - _an) / 60 ) % 1440 ))
}

_proposal() {
  _pc="$1"; _pt="$2"; _pv="$3"; _pw="$4"
  awk -F'|' -v c="$_pc" -v t="$_pt" -v now="$(_now)" '$2 == c && $3 == t && ($7 == "pending" || ($7 == "declined" && now - $6 < 30 * 86400)) { f = 1 } END { exit !f }' "$D/proposals" 2>/dev/null && return 0
  _pn="$(_rd "$D/pseq")"; _num "$_pn" || _pn=0; _pn=$((_pn + 1)); echo "$_pn" > "$D/pseq"
  printf '%s|%s|%s|%s|%s|%s|pending\n' "$_pn" "$_pc" "$_pt" "$_pv" "$_pw" "$(_now)" >> "$D/proposals"
  _journal proposal "id=$_pn;class=$_pc;target=$_pt;value=$_pv;why=$_pw"
}
_would() {
  _Vnow; _wt="$_V"
  if _line "$D/would" "$1" "$2"; then
    _wl="$_ln"; _Vfld 5 "$_wl"
    _num "$_V" && [ $((_V / 86400)) = $((_wt / 86400)) ] && return 0
    _Vfld 3 "$_wl"; _wn="$_V"
  else
    _wn=0
  fi
  _num "$_wn" || _wn=0
  { [ -f "$D/would" ] && awk -F'|' -v c="$1" -v t="$2" '!($1 == c && $2 == t)' "$D/would" | tail -n 40; printf '%s|%s|%s|%s|%s\n' "$1" "$2" $((_wn + 1)) "$3" "$_wt"; } > "$D/would.t" && mv -f "$D/would.t" "$D/would"
}
_measuring() {
  [ "$1" = refresh ] && grep -q '^r1|[^|]*|[^|]*|testing|' "$SUM" 2>/dev/null && return 0
  awk -F'|' -v c="$1" -v now="$(_now)" '$1 == c && $4 == "smart" && now - $5 < 86400 { f = 1 } END { exit !f }' "$D/granted" 2>/dev/null
}
_auto_ok() {
  [ "${AUTO_DONE:-0}" = 0 ] || return 1
  # One count of the journal and one look at the limit a pass: only a change made in it moves them,
  # and then AUTO_DONE has already answered.
  if [ "${_AU_SNAP:-0}" = 1 ]; then
    [ -n "${_au_used:-}" ] || { _au_used="$(_used)"; _au_lim="$(_limit)"; }
    [ "$_au_used" -lt "$_au_lim" ] || return 1
  else
    [ "$(_used)" -lt "$(_limit)" ] || return 1
  fi
  _measuring "$1" && return 1
  return 0
}
_held() {
  [ -s "$D/held" ] || return 1
  awk -F'|' -v c="$1" -v t="$2" -v now="$(_now)" '$1 == c && $2 == t && now >= $3 && now - $3 < $4 { f = 1 } END { exit !f }' "$D/held" 2>/dev/null
}
_hold() {
  { [ -f "$D/held" ] && awk -F'|' -v c="$1" -v t="$2" -v now="$(_now)" '!($1 == c && $2 == t) && now - $3 < $4' "$D/held"; printf '%s|%s|%s|%s\n' "$1" "$2" "$(_now)" "$3"; } | tail -n 64 > "$D/held.t" 2>/dev/null && mv -f "$D/held.t" "$D/held"
}
_offer() {
  _oc="$1"; _ot="$2"; _ov="$3"; _ow="$4"
  _is_granted "$_oc" "$_ot" && return 0
  _held "$_oc" "$_ot" && return 0
  _Veff "$_oc"
  case "$_V" in
    3) if _auto_ok "$_oc"; then _grant "$_oc" "$_ot" "$_ov" smart "$_ow" auto && AUTO_DONE=1; fi ;;
    2) _proposal "$_oc" "$_ot" "$_ov" "$_ow" ;;
    1) _would "$_oc" "$_ot" "$_ow" ;;
  esac
  return 0
}

_grant() {
  _gc="$1"; _gt="$2"; _gv="$3"; _gb="$4"; _gw="$5"; _gi="$6"
  _is_granted "$_gc" "$_gt" && return 0
  case "$_gc" in
    background)
      _so="$(MODDIR="$MODDIR" sh "$S7" apply budget "$_gt" smart 2>/dev/null)"
      _gv="$(printf '%s\n' "$_so" | sed -n 's/^id=//p' | head -n 1)"
      _num "$_gv" || return 1 ;;
    refresh|doze|charging|quiet_night|unusual|morning|thermal|zram|warm|quiet_charge_night|radio) ;;
    cached)
      _co="$(ASB_CP_DIR="$D" sh "$CPS" apply "$_gv" 2>/dev/null | tail -n 1)"
      case "$_co" in result=ok*) ;; *) _journal verdict "class=cached;target=$_gt;value=$_gv;result=failed;$(printf '%s' "$_co" | tr '|' ';')" || true; return 1 ;; esac ;;
    *) return 1 ;;
  esac
  _journal apply "id=$_gi;class=$_gc;target=$_gt;value=$_gv;why=$_gw;by=$_gb" || true
  printf '%s|%s|%s|%s|%s|%s\n' "$_gc" "$_gt" "$_gv" "$_gb" "$(_now)" "$JSEQ" >> "$D/granted"
  [ -s "$D/proposals" ] && awk -F'|' -v OFS='|' -v c="$_gc" -v t="$_gt" -v now="$(_now)" '$2 == c && $3 == t && $7 == "pending" { $7 = "accepted"; $6 = now } { print }' "$D/proposals" > "$D/proposals.t" && mv -f "$D/proposals.t" "$D/proposals"
  case "$_gc" in
    doze|quiet_night) _doze_sync ;;
    charging) _charge_sync ;;
    quiet_charge_night) _qc_sync ;;
    radio) _radio_sync ;;
  esac
  return 0
}
_revoke() {
  _rc="$1"; _rt="$2"; _rk="$3"; _rw="$4"; _rb="$5"
  _rl="$(_granted "$_rc" "$_rt")"
  [ -n "$_rl" ] || return 1
  _rv="$(printf '%s' "$_rl" | cut -d'|' -f3)"; _rs="$(printf '%s' "$_rl" | cut -d'|' -f6)"
  awk -F'|' -v c="$_rc" -v t="$_rt" '!($1 == c && $2 == t)' "$D/granted" > "$D/granted.t" 2>/dev/null && mv -f "$D/granted.t" "$D/granted"
  _rr=restored
  case "$_rc" in
    background) MODDIR="$MODDIR" sh "$S7" undo "$_rv" 2>/dev/null | grep -q 'restore=external' && _rr=external ;;
    refresh) { [ -f "$D/undo" ] && awk -F'|' -v t="$_rt" '!($1 == "refresh" && $2 == t)' "$D/undo" | tail -n 15; printf 'refresh|%s|%s\n' "$_rt" "$(_now)"; } > "$D/undo.t" && mv -f "$D/undo.t" "$D/undo" ;;
    doze) _doze_sync ;;
    quiet_night) _qn_release; _doze_sync ;;
    charging) _charge_sync ;;
    quiet_charge_night) _qc_sync ;;
    radio) _radio_sync ;;
    cached) ASB_CP_DIR="$D" sh "$CPS" restore 2>/dev/null | grep -q 'result=restored' || _rr=nothing_to_restore ;;
  esac
  _journal "$_rk" "ref=$_rs;class=$_rc;target=$_rt;value=$_rv;why=$_rw;by=$_rb;result=$_rr" || true
  case "$_rk:$_rw" in
    rollback:*) _hold "$_rc" "$_rt" 1209600 ;;
    *:undo|*:dont_touch) _hold "$_rc" "$_rt" 2592000 ;;
  esac
  return 0
}

_doze_want() {
  _Vcfg doze_level stock; [ "$_V" = stock ] || return 1
  { _is_granted doze night; } || { _is_granted quiet_night night; } || return 1
  _in_win $((NSLEEP + 15)) $((NWAKE - 20)) || return 1
  _Valarm; _am="$_V"
  if [ "$_am" -ge 0 ] 2>/dev/null; then
    _Vmod; _left=$(( (_am - _V + 1440) % 1440 ))
    [ "$_left" -gt 30 ] || return 1
  fi
  return 0
}
_doze_sync() {
  _night
  _dw=0; _doze_want && _dw=1
  _dh=0; [ -f "$D/doze_night" ] && _dh=1
  [ "$_dw" = "$_dh" ] && return 0
  if [ "$_dw" = 1 ]; then echo "since=$(_now)" > "$D/doze_night"; else rm -f "$D/doze_night"; fi
  [ -f "$DOZE" ] && MODDIR="$MODDIR" ASB_DOZE_SMART="$D/doze_night" sh "$DOZE" >/dev/null 2>&1
  return 0
}
_charge_sync() {
  _night
  _Vcfg night_charge_enable 0
  if [ "$_V" != 1 ] && _is_granted charging wake && [ "$NREADY" = 1 ]; then
    _lead="$(_get_line lead)"; _num "$_lead" || _lead=60
    _end=$(( (NWAKE - _lead + 1440) % 1440 ))
    _Valarm; _am="$_V"
    if [ "$_am" -ge 0 ] 2>/dev/null; then
      _ae=$(( (_am - _lead - 15 + 1440) % 1440 ))
      _dE=$(( (_end - NSLEEP + 1440) % 1440 )); _dA=$(( (_ae - NSLEEP + 1440) % 1440 ))
      [ "$_dA" -lt "$_dE" ] && [ "$_dA" -gt 0 ] && _end="$_ae"
    fi
    _new="start=$NSLEEP
end=$_end
lead=$_lead"
    [ "$(cat "$D/charge_wake" 2>/dev/null)" = "$_new" ] || printf '%s\n' "$_new" > "$D/charge_wake"
  else
    [ -f "$D/charge_wake" ] || return 0
    rm -f "$D/charge_wake"
  fi
  [ -f "$NCH" ] && MODDIR="$MODDIR" sh "$NCH" tick >/dev/null 2>&1
  return 0
}

_cx() { MODDIR="$MODDIR" ASB_CX_CONF="$CONF" ASB_CX_PSY="$PSY" ASB_CX_STATE="${D%/*}" ASB_CX_SMART="$D/quiet_charge" sh "$CXS" "$@" 2>/dev/null; }
_hhmm() { printf '%02d%02d' $(( ($1 + 1440) % 1440 / 60 )) $(( ($1 + 1440) % 60 )); }
_qc_sync() {
  _night
  _Vcfg night_quiet_charge 0
  if [ "$_V" != 1 ] && _is_granted quiet_charge_night night && [ "$NREADY" = 1 ]; then
    _qce="$(sed -n 's/^end=//p' "$D/charge_wake" 2>/dev/null | head -n 1)"
    if ! _num "$_qce"; then _lead="$(_get_line lead)"; _num "$_lead" || _lead=60; _qce=$((NWAKE - _lead - 60)); fi
    _qcl=$(( (_qce - NSLEEP + 2880) % 1440 ))
    # a short night can put the end before NSLEEP, which _in_night would read as a near-24h window
    if [ "$_qcl" -gt 0 ] && [ "$_qcl" -lt $(( (NWAKE - NSLEEP + 1440) % 1440 )) ]; then
      _new="start=$(_hhmm "$NSLEEP")
end=$(_hhmm "$_qce")"
      [ "$(cat "$D/quiet_charge" 2>/dev/null)" = "$_new" ] || printf '%s\n' "$_new" > "$D/quiet_charge"
    else
      rm -f "$D/quiet_charge"
    fi
  else
    [ -f "$D/quiet_charge" ] || return 0
    rm -f "$D/quiet_charge"
  fi
  [ -f "$CXS" ] && _cx tick >/dev/null
  return 0
}
_qc_sup() {
  [ -w "$PSY/constant_charge_current" ] || return 1
  _qck="$(_cx quiet-check)"
  case "$_qck" in node=ok\|test=holds\|*|node=ok\|test=none\|*) return 0 ;; esac
  return 1
}

_r5_cands() {
  {
    [ -s "$T11" ] && awk -F'|' 'NF >= 2 && $2 + 0 > 0 { print $1 "|t11:" $2 }' "$T11"
    _ed="$(_rd "$LOGLOCK")"
    [ -d "$_ed" ] || _ed="$(ls -dt "$LOGROOT"/asb_log_full_day_* 2>/dev/null | head -n 1)"
    if [ -n "$_ed" ] && [ -d "$_ed" ]; then
      _wr="$(ls -t "$_ed"/*_wakelock_report.txt 2>/dev/null | head -n 1)"
      [ -n "$_wr" ] && awk '/TOP APPS BY HELD WAKELOCK TIME/ { f = 1; next } f && /^-----/ { f = 0 }
        f && $1 ~ /^[0-9]+m$/ && $3 ~ /^[A-Za-z0-9_.]+$/ { m = $1; sub(/m$/, "", m); if (m + 0 >= 5) print $3 "|wakelock_min:" m + 0 }' "$_wr" | head -n 10
    fi
  } > "$D/.cand" 2>/dev/null
  if [ -s "$D/.cand" ]; then _userapps_fresh; _r5_pick "$D/.cand"; fi
  rm -f "$D/.cand"
}
# V68: the candidates an app lever may have. Each one used to be asked of every list on its own -
# up to eleven processes an app, 150 and more a pass, the largest part of this desk's CPU. One awk
# reads the same lists once and applies the same checks in the same order: a package name, not in
# the working set, not "don't touch", not protected (PROT_RE and the three lists), not granted already, an app of the user.
_r5_pick() {
  ASB_PROT_RE="$PROT_RE" awk -F'|' -v ws="$WS" -v nt="$D/notouch" -v kp="$KEEP" -v ls="$LSPMOD" -v nf="$NFL" \
    -v gr="$D/granted" -v ev="$S7EVID" -v ua="$D/user_apps" '
    function whole(f, set,   l) { while ((getline l < f) > 0) set[l] = 1; close(f) }
    function first(f, set,   l, i) { while ((getline l < f) > 0) { i = index(l, "|"); set[i ? substr(l, 1, i - 1) : l] = 1 }; close(f) }
    BEGIN {
      re = ENVIRON["ASB_PROT_RE"]
      first(ws, out); whole(nt, out); whole(kp, out); whole(ls, out); first(nf, out)
      while ((getline l < gr) > 0) { split(l, a, "|"); if (a[1] == "background") out[a[2]] = 1 }
      while ((getline l < ev) > 0) if (split(l, a, "|") > 2 && a[1] == "i") own[a[2]] = 1
      n = 0; while ((getline l < ua) > 0) if (n++) own[l] = 1
    }
    seen[$1]++ { next }
    $1 !~ /^[A-Za-z0-9_.]+$/ || $1 !~ /\./ || $1 ~ /^\./ || $1 ~ /\.$/ || $1 ~ /\.\./ { next }
    ($1 in out) || !($1 in own) || $1 ~ re { next }
    { print $1 "|" substr($0, length($1) + 2); if (++k >= 8) exit }' "$1" 2>/dev/null
}
_Vbudget() { _Vlast budget; _num "$_V" || _V=4; }
_budget() { _Vbudget; echo "$_V"; }
_qn_release() {
  # V67-test14: a night that found nobody to hold leaves this file empty; "nothing to release"
  # then kept it, and a file that is there means "this night is already set up" - the quiet night
  # never held anything again after its first empty night.
  [ -f "$D/qn_active" ] || return 0
  [ -s "$D/qn_active" ] || { rm -f "$D/qn_active"; return 0; }
  while IFS='|' read -r _qp _qi; do
    _num "$_qi" || continue
    MODDIR="$MODDIR" sh "$S7" undo "$_qi" >/dev/null 2>&1
    _journal window "class=quiet_night;target=$_qp;value=$_qi;state=released" || true
  done < "$D/qn_active"
  rm -f "$D/qn_active"
}

_tick_r1() {
  _Vlvl refresh; [ "$_V" -ge 1 ] || return 0
  [ -s "$SUM" ] || return 0
  _has 'want|refresh' || _has 'verdict|refresh' || return 0
  _Veff refresh; _lr="$_V"
  grep '^want|refresh|' "$SUM" > "$D/.want" 2>/dev/null
  while IFS='|' read -r _w _c _p _k _cap; do
    _pkgok "$_p" || continue
    _notouch "$_p" && continue
    _offer refresh "$_p" "$_cap" "${_k}_ceiling_test"
    [ "$_lr" = 3 ] && [ "$AUTO_DONE" = 1 ] && break
  done < "$D/.want"
  grep '^verdict|refresh|' "$SUM" > "$D/.want" 2>/dev/null
  while IFS='|' read -r _v _c _p _s _ts _det; do
    _pkgok "$_p" || continue
    grep -qxF "refresh:$_p:$_s:$_ts" "$D/seen" 2>/dev/null && continue
    echo "refresh:$_p:$_s:$_ts" >> "$D/seen"
    case "$_s" in
      kept) _journal verdict "class=refresh;target=$_p;result=kept;$_det" || true ;;
      no_difference) _journal verdict "class=refresh;target=$_p;result=no_difference;$_det" || true
        _revoke refresh "$_p" restore no_difference smart || true ;;
      guard) _revoke refresh "$_p" rollback "guard;$_det" smart || true ;;
    esac
  done < "$D/.want"
  rm -f "$D/.want"
}
_tick_r5() {
  _Vlvl background; [ "$_V" -ge 1 ] || return 0
  _Vnow; _now5="$_V"
  # Only an app this class holds can have been opened too early.
  _act=0
  if [ -s "$D/granted" ]; then
    while IFS='|' read -r _gc5 _gr5; do [ "$_gc5" = background ] && _act=$((_act + 1)); done < "$D/granted"
  fi
  if [ "$_act" -gt 0 ] && _has opened; then
  grep '^opened|' "$SUM" > "$D/.opened" 2>/dev/null
  while IFS='|' read -r _o _p _ts; do
    _gl="$(_granted background "$_p")"; [ -n "$_gl" ] || continue
    _gts="$(printf '%s' "$_gl" | cut -d'|' -f5)"
    _num "$_ts" && _num "$_gts" && [ "$_ts" -gt "$_gts" ] || continue
    _revoke background "$_p" rollback guard_user_open smart
    _bb="$(_budget)"; _bb=$((_bb / 2)); [ "$_bb" -lt 1 ] && _bb=1
    _put_last budget "$_bb"; _put_last budget_rollback "$_now5"
  done < "$D/.opened"
  rm -f "$D/.opened"
  _act="$(awk -F'|' '$1 == "background" { n++ } END { print n + 0 }' "$D/granted" 2>/dev/null)"; _num "$_act" || _act=0
  fi
  _Vbudget; _bb="$_V"; _Vlast budget_rollback; _br="$_V"; _num "$_br" || _br=0
  _Vlast budget_grow; _bg="$_V"; _num "$_bg" || { _bg="$_now5"; _put_last budget_grow "$_bg"; }
  if [ "$_act" -ge "$_bb" ] && [ $((_now5 - _br)) -ge 604800 ] && [ $((_now5 - _bg)) -ge 604800 ] && [ "$_bb" -lt 8 ]; then
    _bb=$((_bb + 1)); _put_last budget "$_bb"; _put_last budget_grow "$_now5"
    _journal verdict "class=background;budget=$_bb;why=no_rollback_7d" || true
  fi
  [ "$_act" -lt "$_bb" ] || return 0
  _r5_cands > "$D/r5_cands" 2>/dev/null
  _room=$((_bb - _act))
  while IFS='|' read -r _p _w; do
    [ "$_room" -gt 0 ] || break
    _offer background "$_p" rare "$_w"
    _room=$((_room - 1))
  done < "$D/r5_cands"
}
_tick_night() {
  _night
  # V67-test14: both of these sat behind the "night is known" line below. The owner's own setting
  # takes a grant back whether or not the night is known; and a night that stops being known
  # (the governor is still learning after a restart, or it lost the window) lets go of what
  # the last one holds - the night Doze, the charge window and the quiet-night apps stayed held
  # into the day until the window was learned again.
  _Vcfg doze_level stock
  if [ "$_V" != stock ]; then
    _is_granted doze night && _revoke doze night restore user_setting user
  fi
  _Vcfg night_charge_enable 0
  if [ "$_V" = 1 ]; then
    _is_granted charging wake && _revoke charging wake restore user_setting user
  fi
  if [ "$NREADY" != 1 ]; then
    _doze_sync
    _charge_sync
    _qn_release
    return 0
  fi
  _Vlvl doze; _dl="$_V"; _Vcfg doze_level stock
  if [ "$_dl" -ge 1 ] && [ "$_V" = stock ]; then
    _offer doze night fast learned_sleep_window
  fi
  _Vlvl charging; _cl="$_V"; _Vcfg night_charge_enable 0
  if [ "$_cl" -ge 1 ] && [ "$_V" != 1 ] && ! _is_granted charging wake; then
    _ncif="$(MODDIR="$MODDIR" sh "$NCH" status 2>/dev/null | sed -n 's/^interface=//p' | head -n 1)"
    case "$_ncif" in limit|switch|mmi|mmi_psy) _offer charging wake 80 learned_wake ;; esac
  fi
  _Vlvl quiet_night
  if [ "$_V" -ge 1 ]; then
    _offer quiet_night night on learned_sleep_window
  fi
  _doze_sync
  _charge_sync
  _qn_in=0; _in_win "$NSLEEP" "$NWAKE" && _qn_in=1
  if [ "$_qn_in" = 1 ] && _is_granted quiet_night night && [ ! -f "$D/qn_active" ]; then
    true > "$D/qn_active"
    _r5_cands | head -n 3 | while IFS='|' read -r _p _w; do
      _so="$(MODDIR="$MODDIR" sh "$S7" apply budget "$_p" smart 2>/dev/null)"
      _qi="$(printf '%s\n' "$_so" | sed -n 's/^id=//p' | head -n 1)"
      _num "$_qi" || continue
      printf '%s|%s\n' "$_p" "$_qi" >> "$D/qn_active"
      _journal window "class=quiet_night;target=$_p;value=$_qi;state=held;why=$_w" || true
    done
  elif [ "$_qn_in" = 0 ] && [ -f "$D/qn_active" ]; then
    _qn_release
  fi
}

# The Evolution accuracy check (field A/A) with the autopilot on. The boot waiter asks for it once,
# a minute after boot - when the phone is often still hot or the owner busy - and a refusal then
# held until the next reboot: a field phone stood at "interrupted by a reboot, 0 pairs" for days
# with nothing blocking it. Asked again every two hours of awake time while this phone has no
# passed check and none is running; the Safety Gate decides as before.
_tick_aa() {
  [ -e "$EVOD/auto" ] && [ -f "$EVOX" ] || return 0
  _aas="$(sed -n 's/^exp_state=//p' "$EVOD/exp/state" 2>/dev/null | head -n 1)"
  case "$_aas" in aa_running|experiment_A|experiment_B|holdout_running|restoring) return 0 ;; esac
  _aan="$(_now)"; _aal="$(_get_line aa)"; _num "$_aal" || _aal=0
  _aap=7200; grep -q '^aa_state=passed$' "$EVOD/exp/state" 2>/dev/null && _aap=86400   # only a new generation asks again
  [ $((_aan - _aal)) -ge "$_aap" ] || [ "$_aan" -lt "$_aal" ] || return 0
  _put_last aa "$_aan"
  MODDIR="$MODDIR" ASB_EXEC_WAIT_S=0 sh "$EVOX" auto-aa >/dev/null 2>&1 || true
}

_tick_unusual() {
  _Vlvl unusual; [ "$_V" -ge 1 ] || return 0
  _uw=""; _gu=""
  _has 'want|unusual' && _uw="$(grep '^want|unusual|' "$S5" 2>/dev/null | head -n 1)"
  _Vfld 3 "$_uw"; _ud="$_V"; _Vfld 4 "$_uw"; _uy="$_V"
  _num "$_ud" || _ud=""
  _has 'guard|unusual' && _gu="$(grep '^guard|unusual|' "$S5" 2>/dev/null | head -n 1 | cut -d'|' -f3)"
  if _num "$_gu" && _is_granted unusual "$_gu"; then _revoke unusual "$_gu" rollback guard smart; fi
  if _line "$D/granted" unusual; then
    awk -F'|' '$1 == "unusual" { print $2 }' "$D/granted" > "$D/.un" 2>/dev/null
    while read -r _gd; do
      [ -n "$_gd" ] && [ "$_gd" != "$_ud" ] && _revoke unusual "$_gd" restore day_over smart
    done < "$D/.un"
    rm -f "$D/.un"
  fi
  [ -n "$_ud" ] || return 0
  _offer unusual "$_ud" hold "${_uy:-unusual}"
}
_tick_morning() {
  _Vlvl morning; [ "$_V" -ge 1 ] || return 0
  _night
  [ "$NREADY" = 1 ] || return 0
  _mw="$NWAKE"
  _Valarm; _am="$_V"
  if [ "$_am" -ge 0 ] 2>/dev/null; then
    _dA=$(( (_am - NSLEEP + 1440) % 1440 )); _dW=$(( (NWAKE - NSLEEP + 1440) % 1440 ))
    [ "$_dA" -lt "$_dW" ] && [ "$_dA" -gt 0 ] && _mw="$_am"
  fi
  _in_win $((_mw - 20)) $((_mw - 5)) || return 0
  _plugged || return 0
  _screen_on && return 0
  [ -f "$D/doze_night" ] && return 0
  _today=$(( $(_now) / 86400 ))
  [ "$(_get_line morning_day)" = "$_today" ] && return 0
  _offer morning day prefetch learned_wake
  _is_granted morning day || return 0
  _put_last morning_day "$_today"
  _apps="$(grep '^morning|' "$S5" 2>/dev/null | head -n 1 | tr '|' '\n' | sed -n 's/^apps=//p')"
  _po="$(MODDIR="$MODDIR" ASB_PF_APPS="${_apps:--}" sh "$PREFETCH" run 2>/dev/null | tail -n 1)"
  _journal window "class=morning;target=day;state=prefetched;$(printf '%s' "$_po" | tr '|' ';')" || true
}

# ---- Smart V8 stage 6 ----
_s6() {
  # The heat report is written once per pass of its own; a class it does not mention costs nothing.
  _s6_has "$1" || return 1
  grep "^$1|" "$S6" 2>/dev/null
}
_s6_has() { case "$1" in *"|"*"|"*) _has "${1%"|"*}" ;; *) _has "$1" ;; esac; }
_seen() {
  grep -qxF "$1" "$D/seen6" 2>/dev/null && return 0
  { [ -f "$D/seen6" ] && tail -n 199 "$D/seen6"; printf '%s\n' "$1"; } > "$D/seen6.t" 2>/dev/null && mv -f "$D/seen6.t" "$D/seen6"
  return 1
}
_tick_thermal() {
  _Vlvl thermal; [ "$_V" -ge 1 ] || return 0
  [ -s "$S6" ] || return 0
  _has 'guard|thermal' || _has 'point|thermal' || _has 'want|thermal' || return 0
  _s6 'guard|thermal' > "$D/.t6"
  while IFS='|' read -r _x _c _p _gw; do
    _pkgok "$_p" || continue
    _is_granted thermal "$_p" && _revoke thermal "$_p" rollback "guard;$_gw" smart
  done < "$D/.t6"
  _s6 'point|thermal' > "$D/.t6"
  while IFS='|' read -r _x _c _p _l _pw _ts; do
    _pkgok "$_p" || continue
    _num "$_l" && _num "$_ts" || continue
    _seen "thermal:$_p:$_l:$_ts" && continue
    _journal verdict "class=thermal;target=$_p;point=$_l;why=$_pw" || true
  done < "$D/.t6"
  _s6 'want|thermal' > "$D/.t6"
  while IFS='|' read -r _x _c _p _l _pw; do
    _pkgok "$_p" || continue
    _num "$_l" || continue
    _notouch "$_p" && continue
    _offer thermal "$_p" "$_l" "$_pw"
    [ "$AUTO_DONE" = 1 ] && break
  done < "$D/.t6"
  rm -f "$D/.t6"
}
_tick_qcn() {
  _Vlvl quiet_charge_night; [ "$_V" -ge 1 ] || return 0
  if ! _qc_sup; then
    _is_granted quiet_charge_night night && _revoke quiet_charge_night night restore unsupported smart
    return 0
  fi
  _Vcfg night_quiet_charge 0
  if [ "$_V" = 1 ]; then
    _is_granted quiet_charge_night night && _revoke quiet_charge_night night restore user_setting user
    return 0
  fi
  _night
  [ "$NREADY" = 1 ] || return 0
  _offer quiet_charge_night night quiet learned_sleep_window
  _qc_sync
  [ -f "$D/quiet_charge" ] || return 0
  case "$(_cx quiet-check)" in *'|held=1|'*) ;; *) return 0 ;; esac
  _qcn="$(_zram_night)"
  [ "$(_get_line qcn_night)" = "$_qcn" ] && return 0
  _put_last qcn_night "$_qcn"
  _qck="$(_cx quiet-check)"; _qr=applied
  [ "$(printf '%s' "$_qck" | tr '|' '\n' | sed -n 's/^limit=//p')" = "$(printf '%s' "$_qck" | tr '|' '\n' | sed -n 's/^readback=//p')" ] || _qr=readback_mismatch
  _journal verdict "class=quiet_charge_night;target=night;result=$_qr;window=$(tr '\n' '-' < "$D/quiet_charge" | sed 's/start=//; s/end=//; s/-$//');$(printf '%s' "$_qck" | tr '|' ';')" || true
}
_zram_night() { echo $(( ( $(_now) - 43200 ) / 86400 )); }
_tick_zram() {
  _Vlvl zram; [ "$_V" -ge 1 ] || return 0
  [ -s "$S6" ] || return 0
  _zg=""; _zw=""
  _s6_has 'guard|zram|night' && _zg="$(_s6 'guard|zram|night' | head -n 1 | cut -d'|' -f4)"
  if [ -n "$_zg" ] && _is_granted zram night; then _revoke zram night rollback "guard;$_zg" smart; return 0; fi
  _s6_has 'want|zram|night' && _zw="$(_s6 'want|zram|night' | head -n 1)"
  if [ -z "$_zw" ]; then
    _is_granted zram night && _revoke zram night restore hidden smart
    return 0
  fi
  _offer zram night recompress "$(printf '%s' "$_zw" | cut -d'|' -f5)"
  _is_granted zram night || return 0
  _night
  [ "$NREADY" = 1 ] || return 0
  _plugged || ! _screen_on || return 0
  _zn="$(_zram_night)"
  if [ "$(_get_line zram_mark)" != "$_zn" ]; then
    _in_win $((NSLEEP + 30)) $((NWAKE - 165)) || return 0
    _zo="$(sh "$ZRS" mark 2>/dev/null | tail -n 1)"
    _put_last zram_mark "$_zn"; _put_last zram_mark_ts "$(_now)"
    _journal window "class=zram;target=night;state=marked;$(printf '%s' "$_zo" | tr '|' ';')" || true
  elif [ "$(_get_line zram_run)" != "$_zn" ]; then
    _zt="$(_get_line zram_mark_ts)"; _num "$_zt" || return 0
    [ $(( $(_now) - _zt )) -ge 7200 ] || return 0
    _in_win $((NSLEEP + 30)) $((NWAKE - 45)) || return 0
    _zo="$(ASB_ZR_HIST="$D/zram_hist" sh "$ZRS" run 2>/dev/null | tail -n 1)"
    _put_last zram_run "$_zn"
    _journal window "class=zram;target=night;state=recompressed;$(printf '%s' "$_zo" | tr '|' ';')" || true
  fi
}
_tick_cached() {
  _Vlvl cached; [ "$_V" -ge 1 ] || return 0
  [ -s "$S6" ] || return 0
  if [ -f "$D/cached_hidden" ]; then
    _is_granted cached procs && _revoke cached procs restore does_not_hold smart
    # The record is about the ROM build it was made on, and a build only changes over a reboot:
    # the owner is asked once a boot. On another build it drops the record, and the lever is
    # offered again below like the first time.
    _chm="${SUM%/*}/cached_build_checked"
    [ -f "$_chm" ] && return 0
    true > "$_chm" 2>/dev/null
    case "$(ASB_CP_DIR="$D" sh "$CPS" hidden 2>/dev/null | tail -n 1)" in
      result=new_build*) ;;
      *) return 0 ;;
    esac
  fi
  _cg=""; _cw=""
  _s6_has 'guard|cached|procs' && _cg="$(_s6 'guard|cached|procs' | head -n 1 | cut -d'|' -f4)"
  if [ -n "$_cg" ] && _is_granted cached procs; then _revoke cached procs rollback "guard;$_cg" smart; return 0; fi
  if _is_granted cached procs; then
    _cv="$(ASB_CP_DIR="$D" sh "$CPS" verify 2>/dev/null | tail -n 1)"
    case "$_cv" in
      result=does_not_hold*)
        _journal verdict "class=cached;target=procs;result=does_not_hold;$(printf '%s' "$_cv" | tr '|' ';')" || true
        _revoke cached procs restore does_not_hold smart ;;
      result=overridden*) _journal verdict "class=cached;target=procs;result=overridden;$(printf '%s' "$_cv" | tr '|' ';')" || true ;;
    esac
    return 0
  fi
  _s6_has 'want|cached|procs' && _cw="$(_s6 'want|cached|procs' | head -n 1)"
  [ -n "$_cw" ] || return 0
  _cn="$(printf '%s' "$_cw" | cut -d'|' -f4)"; _num "$_cn" || return 0
  _offer cached procs "$_cn" "$(printf '%s' "$_cw" | cut -d'|' -f5)"
}
_tick_warm() {
  _Vlvl warm; [ "$_V" -ge 1 ] || return 0
  [ -s "$S6" ] || return 0
  _wg=""
  _s6_has 'guard|warm|apps' && _wg="$(_s6 'guard|warm|apps' | head -n 1 | cut -d'|' -f4)"
  if [ -n "$_wg" ] && _is_granted warm apps; then _revoke warm apps rollback "guard;$_wg" smart; return 0; fi
  _s6_has 'want|warm|apps' && _s6 'want|warm|apps' | grep -q . && _offer warm apps prefetch trusted_next_app
  _wl="${ASB_PF_WARM_LOG:-$D/warm_log}"
  [ -s "$_wl" ] || return 0
  _Vlast warm_effect; _we="$_V"; _num "$_we" || _we=0
  [ $(( $(_now) - _we )) -ge 1800 ] || [ $(( $(_now) - _we )) -lt 0 ] || return 0
  _put_last warm_effect "$(_now)"
  MODDIR="$MODDIR" ASB_PF_WARM_LOG="$_wl" sh "$PREFETCH" effect >/dev/null 2>&1
  return 0
}

# The night's own drain. A line in $D/meter while the learned window runs:
#   start|energy|source|mode|aod|plugged|screen-on s|last pass|best s|best uAh|from|from uAh|to|to uAh
# Fields 9-14 are the longest stretch of passes with the screen off. An owner whose learned night
# is 23:55-08:06 uses the phone at both its ends: 20-68 min of screen in the window left out every
# night for weeks, and Smart had one measured night after eighteen days. Such a night is told by
# its longest quiet stretch now, three hours or more; one with ten minutes of screen or less is
# measured from end to end as before.
_meter() {
  _night
  _mi=0; _in_win "$NSLEEP" "$NWAKE" && _mi=1
  _mo=""; [ -s "$D/meter" ] && _mo="$(cat "$D/meter" 2>/dev/null)"
  if [ "$_mi" = 1 ] && [ -z "$_mo" ] && ! _plugged && ! _screen_on; then
    set -- $(_energy)
    [ "$1" = none ] && return 0
    _mm=base; [ -f "$D/doze_night" ] && _mm=smart
    _mn="$(_now)"
    printf '%s|%s|%s|%s|%s|0|0|%s|0|0|%s|%s|%s|%s\n' "$_mn" "$2" "$1" "$_mm" "$(_aod)" "$_mn" "$_mn" "$2" "$_mn" "$2" > "$D/meter"
  elif [ -n "$_mo" ]; then
    _plugged && { printf '%s\n' "$_mo" | awk -F'|' -v OFS='|' '{ $6 = 1; print }' > "$D/meter"; _mo="$(cat "$D/meter")"; }
    # L12: the night is a screen-off baseline. The OP15 owner's R6 night read 119730 uAh/h -
    # three times the 0.6 %/h the same night measured - because the screen was on in the
    # middle of it. Screen-on time inside the window (field 7, from field 8's last pass, at most
    # 15 min a pass) over 10 minutes leaves the night out of the baseline.
    _so=0; _screen_on && _so=1
    set -- $(_energy)
    printf '%s\n' "$_mo" | awk -F'|' -v OFS='|' -v n="$(_now)" -v so="$_so" -v src="$1" -v e="$2" -v fin="$((1 - _mi))" '{
        if ($7 == "") $7 = 0; if ($8 == "") $8 = n
        d = n - $8; if (d < 0) d = 0; if (d > 900) d = 900
        if (so == 1) $7 += d; $8 = n
        if ($9 == "") { $9 = 0; $10 = 0; $11 = ""; $12 = ""; $13 = ""; $14 = "" }
        if (so == 0 && src == $3 && $6 == 0) { if ($11 == "") { $11 = n; $12 = e }; $13 = n; $14 = e }
        if ((so == 1 || fin == 1 || src != $3) && $11 != "") {
          u = ($3 == "krilikd") ? $14 - $12 : $12 - $14
          if ($13 - $11 > $9) { $9 = $13 - $11; $10 = u }
          $11 = ""; $12 = ""; $13 = ""; $14 = "" }
        print }' > "$D/meter.t" && mv -f "$D/meter.t" "$D/meter"
    [ "$_mi" = 1 ] && return 0
    IFS='|' read -r _m0 _e0 _src _mm _ma _inv _son _slast _bs _bu _mrest < "$D/meter"
    rm -f "$D/meter"
    [ "$_inv" = 0 ] || return 0
    _num "$_son" || _son=0; _msx=""
    if [ "$_son" -gt 600 ]; then
      if ! { _num "$_bs" && _num "$_bu" && [ "$_bs" -ge 10800 ] && [ "$_bu" -gt 0 ]; }; then
        _num "$_bs" || _bs=0
        _journal verdict "class=night;result=skipped;reason=screen_on;screen_on_s=$_son;longest_quiet_s=$_bs" || true
        return 0
      fi
      _hrs="$_bs"; _used_uah="$_bu"; _msx=";quiet_stretch_s=$_bs;screen_on_s=$_son"
    else
      [ "$1" = "$_src" ] || return 0
      _hrs=$(( $(_now) - _m0 ))
      [ "$_hrs" -ge 10800 ] || return 0
      if [ "$_src" = krilikd ]; then _used_uah=$(( $2 - _e0 )); else _used_uah=$(( _e0 - $2 )); fi
      [ "$_used_uah" -gt 0 ] || return 0
    fi
    # In awk: the shell on the phone counts in 32 bits, and more than 596 mAh times 3600 came out
    # as a negative figure - on just the nights with the highest drain.
    _uph="$(awk -v u="$_used_uah" -v s="$_hrs" 'BEGIN { printf "%d", u * 3600 / s }')"
    { [ -f "$D/nights" ] && tail -n 27 "$D/nights"; printf '%s|%s|%s|%s|%s\n' "$(( $(_now) / 86400 ))" "$_mm" "$_uph" "$_ma" "$_src"; } > "$D/nights.t" && mv -f "$D/nights.t" "$D/nights"
    _journal verdict "class=night;mode=$_mm;uah_per_h=$_uph;aod=$_ma;source=$_src$_msx" || true
  fi
}
_a8() {
  _Vnow; _n8="$_V"; _Vlast a8_ts; _l8="$_V"; _num "$_l8" || _l8=0
  _Vrd "$PSY/capacity"; _cap8="$_V"; _full=0
  _plugged && [ "$_cap8" = 100 ] && _full=1
  _Vlast a8_full; _f8="$_V"
  _put_last a8_ts "$_n8"; _put_last a8_full "$_full"
  _dt=$((_n8 - _l8)); [ "$_dt" -gt 900 ] && _dt=900; [ "$_dt" -lt 0 ] && _dt=0
  _day=$((_n8 / 86400)); _r9=0; _is_granted charging wake && _r9=1
  _add=0; [ "$_full" = 1 ] && [ "$_f8" = 1 ] && _add="$_dt"
  _night; _t8=""; _plugged && _in_win "$NSLEEP" "$NWAKE" && { _Vrd "$PSY/temp"; _t8="$_V"; }
  _num "$_t8" || _t8=""
  # Most passes add nothing to a day that already has its row.
  if [ "$_add" = 0 ] && [ -z "$_t8" ] && _line "$D/a8" "$_day"; then
    [ "$_r9" = 0 ] && return 0
    _Vfld 5 "$_ln"; [ "$_V" = 1 ] && return 0
  fi
  { [ -f "$D/a8" ] && cat "$D/a8"; } | awk -F'|' -v OFS='|' -v d="$_day" -v a="$_add" -v t="$_t8" -v r="$_r9" '
    $1 == d { $2 += a; if (t != "") { $3 += t; $4 += 1; }; if (r) $5 = 1; f = 1; }
    { print }
    END { if (!f) print d, a + 0, (t != "" ? t : 0), (t != "" ? 1 : 0), r }' | tail -n 28 > "$D/a8.t" && mv -f "$D/a8.t" "$D/a8"
}
# Minutes from 80 to 100 % on the charger this phone really uses, plus ten: when the hold has to end.
# Measured over the whole top-up, "top" in $D/last being soc|time|last pass of its first pass at
# 80 % or more. Two neighbouring passes used to be compared, and only a gap of ten minutes counted:
# passes come every five, so a normal charge told nothing and one late pass set the figure alone,
# to one end of its range or the other.
_r9_lead() {
  # A lead of that kind is let go once: 60 minutes stands until a charge has been measured.
  _Vlast lead_by
  [ "$_V" = top ] || { for _lk in lead rate_soc rate_ts; do _set_line "$D/last" "$_lk" ""; done; _put_last lead_by top; }
  _ls=""; _lt=""; _lp=""
  if _line "$D/last" top; then
    _tl="$_ln"; _Vfld 2 "$_tl"; _ls="$_V"; _Vfld 3 "$_tl"; _lt="$_V"; _Vfld 4 "$_tl"; _lp="$_V"
  fi
  # ASB's own hold, pause or quiet current makes the charge slower than the charger is.
  if [ "$_pp$_pn" != 11 ] || [ -e "${D%/*}/night_charge.ledger" ] || [ -e "${D%/*}/charge_quiet.ledger" ] || [ -e "${D%/*}/charge_pause.ledger" ]; then
    _put_last top ""; return 0
  fi
  _Vrd "$PSY/capacity"; _c9="$_V"; _Vnow; _n9="$_V"
  _num "$_c9" && [ "$_c9" -ge 80 ] || { _put_last top ""; return 0; }
  if [ "$_c9" -lt 100 ]; then
    # Still at the first level: the clock starts over, so a phone that itself waits at 80 % until
    # the morning is timed from where it goes on.
    if ! _num "$_ls" || [ "$_c9" -le "$_ls" ]; then _ls="$_c9"; _lt="$_n9"; fi
    _put_last top "$_ls|$_lt|$_n9"
    return 0
  fi
  _put_last top ""
  # The moment 100 % was reached is known only when the pass before was a usual one.
  _num "$_ls" && _num "$_lt" && _num "$_lp" && [ "$_ls" -le 90 ] && [ $((_n9 - _lp)) -le 1200 ] && [ "$_n9" -gt "$_lt" ] || return 0
  _ld=$(( (_n9 - _lt) / 60 * 20 / (100 - _ls) + 10 )); [ "$_ld" -lt 30 ] && _ld=30; [ "$_ld" -gt 150 ] && _ld=150
  _Vlast lead; _num "$_V" && _ld=$(( (_ld + _V) / 2 ))
  _put_last lead "$_ld"
}
_r9_guard() {
  _pn=0; _plugged && _pn=1; _Vlast plug; _pp="$_V"
  _put_last plug "$_pn"
  if [ "$_pp" = 0 ] && [ "$_pn" = 1 ]; then _put_last plug_soc "$(_rd "$PSY/capacity")"; _put_last plug_ts "$(_now)"; _alarm_read; fi
  _r9_lead
  if [ "$_pp" = 1 ] && [ "$_pn" = 0 ]; then
    _cu="$(_rd "$PSY/capacity")"
    if _is_granted charging wake && _num "$_cu" && [ "$_cu" -lt 97 ]; then
      _mw=$(( ( $(_mod) - NWAKE + 1440 ) % 1440 ))
      if _in_win "$NSLEEP" "$NWAKE" || [ "$_mw" -le 120 ]; then
        _sh9="$(_get_line shorts)"; _num "$_sh9" || _sh9=0
        _put_last shorts "$((_sh9 + 1))"
        _revoke charging wake rollback "guard_charge_target;soc=$_cu" smart
        _put_last charge_hold "$(_now)"
      fi
    fi
  fi
}
# 16.12 (owner): class "radio" may now ask or act. The grant file smart_auth/radio_wifi makes
# smart_dynamic_tune.sh treat wifi_powersave=off as screen_off; never during a call or tethering,
# and the user's own wifi_powersave choice revokes it.
_radio_sync() {
  _rq=0
  if _is_granted radio screen_off && { _Vcfg wifi_powersave off; [ "$_V" = off ]; }; then
    _Vst no_experiment
    case "$_V" in call|tethering) ;; *)
      # P1 (owner, "Smart decides"): engage only on nights Smart sees the screen-off wakelock
      # storm - the screen-off classifier's "noisy" verdict (screen off, awake, nothing benign).
      # Screen-off only; game/call/voip stay exempt downstream in asb_wifi_ps.sh.
      if ! _screen_on && [ "$(sed -n 's/^class=//p' "${ASB_AU_SCREENOFF:-/dev/.asb/screenoff_class}" 2>/dev/null | head -n 1)" = noisy ]; then _rq=1; fi ;;
    esac
  fi
  if [ "$_rq" = 1 ]; then [ -f "$D/radio_wifi" ] || echo "since=$(_now)" > "$D/radio_wifi"; elif [ -f "$D/radio_wifi" ]; then rm -f "$D/radio_wifi"; fi
  return 0
}
_r8() {
  _Vcfg wifi_powersave off
  if [ "$_V" != off ] && _is_granted radio screen_off; then _revoke radio screen_off restore user_setting user; fi
  _radio_sync
  _Vlvl radio; [ "$_V" -ge 1 ] || return 0
  _screen_on && return 0
  _wf=0
  for _ni in "$NETD"/wlan*; do _Vrd "$_ni/operstate"; [ "$_V" = up ] && _wf=1; done
  [ "$_wf" = 1 ] || return 0
  _Vst no_experiment; _ne="$_V"
  _Vnow; _day=$((_V / 86400))
  _ps=0; _Vcfg wifi_powersave off; [ "$_V" = off ] && _ps=1
  # Where the radio saves power without ASB there is nothing to count or to offer.
  if [ "$_ps" = 1 ]; then case "$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_ps.sh" state 2>/dev/null)" in *" effect=none") _ps=0 ;; esac; fi
  _lt=0; _Vcfg net_screen_off_lte 0; [ "$_V" = 0 ] && _lt=1
  _bc=0; [ "$_ne" = call ] && _bc=1
  _bt=0; [ "$_ne" = tethering ] && _bt=1
  [ "$_bc$_bt" != 00 ] && { _ps=0; _lt=0; }
  { [ -f "$D/r8" ] && cat "$D/r8"; } | awk -F'|' -v OFS='|' -v d="$_day" -v p="$_ps" -v l="$_lt" -v c="$_bc" -v t="$_bt" '
    $1 == d { $2 += 1; $3 += p; $4 += l; $5 += c; $6 += t; f = 1 } { print }
    END { if (!f) print d, 1, p, l, c, t }' | tail -n 14 > "$D/r8.t" && mv -f "$D/r8.t" "$D/r8"
  [ "$_ps" = 1 ] && _offer radio screen_off wifi_ps screen_off_wifi
  return 0
}
_ladder() {
  _Vnow; _today=$((_V / 86400))
  for _c in $CLASSES; do
    _Vlvl "$_c"; [ "$_V" -ge 1 ] || continue
    _ld=""; _lday=""
    if _line "$D/ladder" "$_c"; then _f2 "$_ln"; _ld="$_fv"; _lday="${_ln#*"|"}"; _lday="${_lday#*"|"}"; _lday="${_lday%%"|"*}"; fi
    _num "$_ld" || _ld=0
    [ "$_lday" = "$_today" ] && continue
    _set_line "$D/ladder" "$_c" "$_c|$((_ld + 1))|$_today"
  done
}
_tick_levels() {
  [ -s "$D/granted" ] || return 0
  _tl=0
  while IFS='|' read -r _vc _vt _vx; do _Vlvl "$_vc"; [ "$_V" -ge 2 ] || _tl=1; done < "$D/granted"
  [ "$_tl" = 1 ] || return 0
  # A copy, since _revoke rewrites the list.
  cut -d'|' -f1,2 "$D/granted" > "$D/.lv" 2>/dev/null
  while IFS='|' read -r _vc _vt; do
    _Vlvl "$_vc"; [ "$_V" -ge 2 ] || _revoke "$_vc" "$_vt" restore user_setting user
  done < "$D/.lv"
  rm -f "$D/.lv"
}
_expire() {
  [ -s "$D/proposals" ] || return 0
  _Vnow; _xo=0; _xn=0
  # Rewritten when one ran out or the list has outgrown the 60 lines kept.
  while IFS='|' read -r _xi _xc _xt _xv _xw _xs _xr; do
    _xn=$((_xn + 1))
    [ "$_xr" = pending ] && _num "$_xs" && [ $((_V - _xs)) -gt 604800 ] && _xo=1
  done < "$D/proposals"
  [ "$_xo" = 1 ] || [ "$_xn" -gt 60 ] || return 0
  awk -F'|' -v OFS='|' -v now="$_V" '$7 == "pending" && now - $6 > 7 * 86400 { $7 = "expired" } { print }' "$D/proposals" | tail -n 60 > "$D/proposals.t" && mv -f "$D/proposals.t" "$D/proposals"
}
# V67-test14: the warm-return guard of the builds before could not tell a drop from the scatter of
# a few returns (src/asb_guard.h) and stopped both memory levers on the phones that granted them.
# The governor lets its own record of that go once (asb_memnight.h); the 14-day hold this desk
# wrote for the same rollback is let go once here, or the lever would wait it out all the same.
# Only the guard's hold: an owner's Undo or "don't touch" (30 days) stays.
_rel14() {
  [ -f "$D/.rel14" ] && return 0
  if [ -s "$D/held" ]; then
    awk -F'|' '!(($1 == "cached" && $2 == "procs") || ($1 == "zram" && $2 == "night")) || $4 != 1209600' "$D/held" > "$D/held.t" 2>/dev/null &&
      mv -f "$D/held.t" "$D/held" 2>/dev/null
  fi
  true > "$D/.rel14" 2>/dev/null
  return 0
}
_tick() {
  [ -f "$SAFE" ] && return 0
  [ -d "$D" ] || mkdir -p "$D" 2>/dev/null || return 0
  if ! mkdir "$D/.tick" 2>/dev/null; then
    [ -n "$(find "$D/.tick" -maxdepth 0 -mmin +10 2>/dev/null)" ] || return 0
  fi
  AUTO_DONE=0
  _au_used=""; _au_now=""; _au_mod=""; _au_now="$(_now)"; _au_mod="$(_mod)"
  _rel14
  _snap
  _ladder
  _expire
  _tick_levels
  _night
  _sn=0; _screen_on && _sn=1; _Vlast screen; _sp="$_V"; _put_last screen "$_sn"
  [ "$_sp" = 1 ] && [ "$_sn" = 0 ] && _alarm_read
  _r9_guard
  _a8
  _r8
  _tick_r1
  _tick_r5
  _tick_night
  _tick_qcn
  _tick_unusual
  _tick_morning
  _tick_thermal
  _tick_zram
  _tick_cached
  _tick_warm
  _tick_aa
  _meter
  _AU_SNAP=0; _au_tags=""; _au_now=""; _au_mod=""
  rmdir "$D/.tick" 2>/dev/null
  return 0
}

_status() {
  echo 'version=1'
  [ -f "$SAFE" ] && echo 'safe=1' || echo 'safe=0'
  echo "daily_limit=$(_limit)"
  _trust && echo "trust=1" || echo "trust=0"
  echo "daily_used=$(_used)"
  _night
  echo "night_ready=$NREADY"
  [ "$NREADY" = 1 ] && echo "night=$(_hm "$NSLEEP")-$(_hm "$NWAKE")"
  for _c in $CLASSES; do
    _wc="$(awk -F'|' -v c="$_c" '$1 == c { n += $3 } END { print n + 0 }' "$D/would" 2>/dev/null)"
    echo "class|$_c|$(_level "$_c")|$(_eff "$_c")|$(_days "$_c")|$REPORT_DAYS|${_wc:-0}"
  done
  echo "budget=$(_budget)"
  echo "doze_level=$(_cfg doze_level stock)"
  echo "night_charge_enable=$(_cfg night_charge_enable 0)"
  [ -f "$D/doze_night" ] && echo 'doze_night=1' || echo 'doze_night=0'
  _al="$(_get_line alarm)"; _num "$_al" && [ "$_al" -gt 0 ] && echo "next_alarm=$_al"
  echo "lead=$(_get_line lead)"
  [ -f "$D/charge_wake" ] && sed -n 's/^end=/charge_end=/p' "$D/charge_wake"
  [ -s "$D/proposals" ] && awk -F'|' 'NF == 7 { print "p|" $0 }' "$D/proposals" | tail -n 30
  [ -s "$D/granted" ] && awk -F'|' 'NF == 6 { print "g|" $0 }' "$D/granted"
  [ -s "$D/notouch" ] && sed 's/^/n|/' "$D/notouch"
  [ -s "$D/would" ] && awk -F'|' 'NF == 5 { print "w|" $0 }' "$D/would" | tail -n 20
  [ -s "$D/journal" ] && tail -n 60 "$D/journal" | awk -F'|' 'NF >= 6 { print "j|" $1 "|" $2 "|" $3 "|" $4 }'
  [ -s "$SUM" ] && grep -E '^(au|r1)[|]' "$SUM"
  [ -s "$D/a8" ] && awk -F'|' 'NF == 5 { if ($5 == 1) { fa += $2; na++; if ($4) { ta += $3 / $4; ka++ } } else { fb += $2; nb++; if ($4) { tb += $3 / $4; kb++ } } }
    END { printf "a8|days_before=%d|days_after=%d|full_h_week_before=%s|full_h_week_after=%s|night_temp_before=%s|night_temp_after=%s\n", nb, na,
      nb ? sprintf("%.1f", fb / 3600 / nb * 7) : "-", na ? sprintf("%.1f", fa / 3600 / na * 7) : "-",
      kb ? sprintf("%.1f", tb / kb / 10) : "-", ka ? sprintf("%.1f", ta / ka / 10) : "-" }' "$D/a8"
  # A figure below zero is one an older build overflowed: no night to average.
  [ -s "$D/nights" ] && awk -F'|' 'NF == 5 && $3 >= 0 { if ($2 == "smart") { s += $3; ns++ } else { b += $3; nb++ }
      if ($4 == "1") { ao += $3; no++ } else if ($4 == "0") { af += $3; nf++ }; src = $5 }
    END { printf "r6|nights_base=%d|nights_smart=%d|uah_h_base=%s|uah_h_smart=%s|source=%s\n", nb, ns, nb ? int(b / nb) : "-", ns ? int(s / ns) : "-", src
      printf "aod|nights_on=%d|nights_off=%d|uah_h_on=%s|uah_h_off=%s\n", no, nf, no ? int(ao / no) : "-", nf ? int(af / nf) : "-" }' "$D/nights"
  [ -s "$D/r8" ] && awk -F'|' 'NF == 6 { t += $2; p += $3; l += $4; c += $5; x += $6; n++ }
    END { printf "r8|days=%d|screen_off_wifi_passes=%d|would_wifi_powersave=%d|would_lte=%d|blocked_call=%d|blocked_tethering=%d|weak_signal=unmeasured\n", n, t, p, l, c, x }' "$D/r8"
  echo "shorts=$(_get_line shorts)"
  [ -s "$D/qn_active" ] && sed 's/^/q|/' "$D/qn_active"
  [ -s "$S5" ] && grep -E '^(proof|goal|budget|unusual|morning|habit|fleet)[|]' "$S5"
  [ -s "$S6" ] && grep -E '^(thermal|game|zram|cached|warm)[|]' "$S6"
  [ -f "$D/cached_hidden" ] && echo "cached_hidden=$(head -n 1 "$D/cached_hidden" | cut -d'|' -f1)"
  [ -s "$D/zram_hist" ] && tail -n 1 "$D/zram_hist" | sed 's/^/zram_last|/'
  [ -s "$D/cached_state" ] && head -n 1 "$D/cached_state" | sed 's/^/cached_state|/'
  _qc_sup && echo 'quiet_charge_supported=1' || echo 'quiet_charge_supported=0'
  echo "quiet_charge_check=$(printf '%s' "$_qck" | tr '|' ';')"
  [ -f "$D/quiet_charge" ] && echo "quiet_charge_window=$(tr '\n' '-' < "$D/quiet_charge" | sed 's/start=//; s/end=//; s/-$//')"
  return 0
}

_undo() {
  _ul="$(awk -F'|' -v s="$1" '$1 == s && $3 == "note:apply" { print $4; exit }' "$D/journal" 2>/dev/null)"
  [ -n "$_ul" ] || return 1
  _uc="$(printf '%s' "$_ul" | tr ';' '\n' | sed -n 's/^class=//p' | head -n 1)"
  _ut="$(printf '%s' "$_ul" | tr ';' '\n' | sed -n 's/^target=//p' | head -n 1)"
  _ug="$(_granted "$_uc" "$_ut")"
  [ -n "$_ug" ] && [ "$(printf '%s' "$_ug" | cut -d'|' -f6)" = "$1" ] || return 1
  _revoke "$_uc" "$_ut" restore undo user
}

case "${1:-status}" in
  status) _status ;;
  tick) _tick ;;
  accept|decline)
    _num "${2:-}" || { echo 'result=bad_request'; exit 2; }
    _pl="$(awk -F'|' -v i="$2" '$1 == i && $7 == "pending"' "$D/proposals" 2>/dev/null)"
    [ -n "$_pl" ] || { echo 'result=not_pending'; exit 1; }
    _pc="$(printf '%s' "$_pl" | cut -d'|' -f2)"; _pt="$(printf '%s' "$_pl" | cut -d'|' -f3)"
    _pv="$(printf '%s' "$_pl" | cut -d'|' -f4)"; _pw="$(printf '%s' "$_pl" | cut -d'|' -f5)"
    _ns="accepted"; [ "$1" = decline ] && _ns=declined
    awk -F'|' -v OFS='|' -v i="$2" -v s="$_ns" -v now="$(_now)" '$1 == i { $7 = s; $6 = now } { print }' "$D/proposals" > "$D/proposals.t" && mv -f "$D/proposals.t" "$D/proposals"
    _journal consent "what=proposal;id=$2;class=$_pc;target=$_pt;state=$_ns" || true
    if [ "$1" = accept ]; then
      _night
      if _grant "$_pc" "$_pt" "$_pv" user "$_pw" "$2"; then echo 'result=ok'; else echo 'result=failed'; exit 1; fi
    else
      echo 'result=ok'
    fi ;;
  undo)
    _num "${2:-}" || { echo 'result=bad_request'; exit 2; }
    _night
    if _undo "$2"; then echo 'result=ok'; else echo 'result=not_active'; exit 1; fi ;;
  notouch)
    _pkgok "${2:-}" || { echo 'result=bad_request'; exit 2; }
    mkdir -p "$D" 2>/dev/null
    case "${3:-}" in
      on)
        grep -qxF "$2" "$D/notouch" 2>/dev/null || echo "$2" >> "$D/notouch"
        tail -n 32 "$D/notouch" > "$D/notouch.t" && mv -f "$D/notouch.t" "$D/notouch"
        _night
        for _c in $CLASSES; do _is_granted "$_c" "$2" && _revoke "$_c" "$2" restore dont_touch user; done
        [ -s "$D/proposals" ] && awk -F'|' -v OFS='|' -v t="$2" -v now="$(_now)" '$3 == t && $7 == "pending" { $7 = "declined"; $6 = now } { print }' "$D/proposals" > "$D/proposals.t" && mv -f "$D/proposals.t" "$D/proposals"
        _journal consent "what=notouch;target=$2;state=on" || true
        echo 'result=on' ;;
      off)
        [ -f "$D/notouch" ] && grep -vxF "$2" "$D/notouch" > "$D/notouch.t"; [ -f "$D/notouch.t" ] && mv -f "$D/notouch.t" "$D/notouch"
        _journal consent "what=notouch;target=$2;state=off" || true
        echo 'result=off' ;;
      *) echo 'result=bad_request'; exit 2 ;;
    esac ;;
  verify) ASB_EVO_DIR="$D" MODDIR="$MODDIR" sh "$EVO" verify ;;
  restore-all)
    [ -s "$D/granted" ] && for _gl in $(cut -d'|' -f1,2 "$D/granted"); do _revoke "${_gl%%\|*}" "${_gl#*\|}" restore uninstall user; done
    _qn_release
    ASB_CP_DIR="$D" sh "$CPS" restore >/dev/null 2>&1
    rm -f "$D/doze_night" "$D/charge_wake" "$D/quiet_charge" "$D/radio_wifi" /dev/.asb/smart_refresh_choice 2>/dev/null
    echo 'result=ok' ;;
  *) echo 'result=bad_request'; exit 2 ;;
esac
exit 0
