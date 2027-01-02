#!/system/bin/sh
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
D="${ASB_NF_DIR:-/data/adb/asb}"
LED="$D/notif_fix"
KEEP="${ASB_DOZE_KEEP:-$D/doze_whitelist_keep}"
WLMAN="$D/wakelock_manual"
PUSHF="$D/notif_push_fix"
PUSH_PKGS="com.google.android.gms com.google.android.gsf com.android.vending"
[ -f "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"

_has() { command -v "$1" >/dev/null 2>&1; }
_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'
}
_pkgok() {
  case "$1" in ''|*[!A-Za-z0-9_.]*|.*|*..*) return 1 ;; esac
  return 0
}
_users() {
  pm list packages -3 -U 2>/dev/null | sed -n 's/^package:\([A-Za-z0-9_.]*\) uid:\([0-9]*\).*/\1 \2/p'
}
. "$MODDIR/runtime/asb_appops.sh" || exit 1
_ops() { asb_appops get "$1" 2>/dev/null; }
_pmode() {
  printf '%s\n' "$1" | grep -v 'Uid mode' | sed -n "s/^[[:space:]]*$2: \([a-z_]*\).*/\1/p" | head -1
}
_umode() {
  printf '%s\n' "$1" | sed -n "s/.*Uid mode: $2: \([a-z_]*\).*/\1/p" | head -1
}
_eff() {
  _ef="$(_umode "$1" "$2")"
  case "$_ef" in ''|default) _ef="$(_pmode "$1" "$2")" ;; esac
  printf '%s' "${_ef:-default}"
}
_wlist() { dumpsys deviceidle whitelist 2>/dev/null; }
_wl_kind() {
  printf '%s\n' "$1" | awk -F, -v p="$2" '$2 == p { k = $1; if (k == "user") { print "user"; f = 1; exit } }
    END { if (!f) print (k != "" ? "system" : "none") }'
}
_np_cmd() {
  case "$2" in deny) _nc_a=blacklist; _nc_b=denylist ;; *) _nc_a=whitelist; _nc_b=allowlist ;; esac
  _nc_o="$(cmd netpolicy "$1" "restrict-background-$_nc_a" $3 2>&1)"
  case "$_nc_o" in
    *[Ee]rror*|*[Uu]nknown*|*[Ii]nvalid*|*[Uu]nsupported*) cmd netpolicy "$1" "restrict-background-$_nc_b" $3 2>&1 ;;
    *) printf '%s\n' "$_nc_o" ;;
  esac
}
_np_list() { _np_cmd list "$1" "" | sed 's/^[^:]*://' | tr ' ,' '\n\n' | grep -E '^[0-9]+$'; }
_np_saver() {
  case "$(cmd netpolicy get restrict-background 2>/dev/null)" in *enabled*) echo on ;; *) echo off ;; esac
}
_bucket() {
  _bk="$(am get-standby-bucket "$1" 2>/dev/null | tr -d ' \r' | head -1)"
  case "$_bk" in
    ''|*[!0-9A-Za-z_]*) echo unknown ;;
    *) printf '%s' "$_bk" ;;
  esac
}
_line() { awk -F'|' -v p="$1" '$1 == p { print; exit }' "$LED" 2>/dev/null; }
# Plan 4 L5: Athena (ColorOS/OxygenOS background manager) skips packages listed in the secure
# setting no_frozen, a comma-separated list. A chosen app is added there next to its Doze
# exemption; the record keeps whether ASB added it, so restore takes out only that entry.
# Athena may drop entries; the boot reapply and a tap on the card put them back (no watcher).
_athena() { pm path com.oplus.athena 2>/dev/null | grep -q '^package:'; }
_nfz_get() { asb_set_get secure no_frozen 2>/dev/null | tr -d ' \r'; }
_nfz_has() { _nfz_get | tr ',' '\n' | grep -qxF "$1"; }
_nfz_add() {
  _nfz_has "$1" && return 0
  _nz="$(_nfz_get)"
  asb_set_put secure no_frozen "${_nz:+$_nz,}$1" >/dev/null 2>&1
  _nfz_has "$1"
}
_nfz_del() {
  _nfz_has "$1" || return 0
  _nz="$(_nfz_get | tr ',' '\n' | grep -vxF "$1" | awk 'NF { printf "%s%s", (n++ ? "," : ""), $0 }')"
  if [ -n "$_nz" ]; then asb_set_put secure no_frozen "$_nz" >/dev/null 2>&1
  else asb_set_del secure no_frozen >/dev/null 2>&1; fi
}
_drop() {
  [ -s "$LED" ] || return 0
  awk -F'|' -v p="$1" '$1 != p' "$LED" > "$LED.tmp" 2>/dev/null || return 1
  if [ -s "$LED.tmp" ]; then mv -f "$LED.tmp" "$LED"; else rm -f "$LED.tmp" "$LED"; fi
}
_setf() {
  awk -F'|' -v OFS='|' -v p="$1" -v i="$2" -v v="$3" '$1 == p { $i = v } { print }' "$LED" > "$LED.tmp" 2>/dev/null \
    && mv -f "$LED.tmp" "$LED"
}
_keep_add() {
  grep -qxF "$1" "$KEEP" 2>/dev/null && return 1
  mkdir -p "${KEEP%/*}" 2>/dev/null
  printf '%s\n' "$1" >> "$KEEP"
}
_keep_del() {
  [ -f "$KEEP" ] || return 0
  grep -vxF "$1" "$KEEP" > "$KEEP.tmp" 2>/dev/null
  mv -f "$KEEP.tmp" "$KEEP" 2>/dev/null
}
# An incoming call in a messenger opens over the lock screen through a full-screen notification.
# Android 14+ lets that be switched off per app (USE_FULL_SCREEN_INTENT), and the call then
# arrives as an ordinary banner. A chosen app gets it back; fields 15 and 16 keep what was there
# (added on the first pass over an older record). How long the app rings or vibrates is its own.
_fsi_keep() {
  [ -n "$(_line "$1" | cut -d'|' -f15)" ] && return 0
  awk -F'|' -v OFS='|' -v p="$1" -v a="$(_pmode "$2" USE_FULL_SCREEN_INTENT)" -v b="$(_umode "$2" USE_FULL_SCREEN_INTENT)" '
    $1 == p { $15 = (a == "" ? "default" : a); $16 = (b == "" ? "default" : b) } { print }' "$LED" > "$LED.tmp" 2>/dev/null \
    && mv -f "$LED.tmp" "$LED"
}
_record() {
  _ro="$(_ops "$1")" || return 1
  _rw="$(_wlist)"
  _rd=0; [ "$(_wl_kind "$_rw" "$1")" = user ] && _rd=1
  _rdn=0; _np_list deny | grep -qx "$2" && _rdn=1
  _raw=0; grep -q "^$1|" "$WLMAN" 2>/dev/null && _raw=1
  _rk=0; grep -qxF "$1" "$KEEP" 2>/dev/null || _rk=1
  _rnf=0; _athena && ! _nfz_has "$1" && _rnf=1
  mkdir -p "$D" 2>/dev/null
  printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|0|%s|%s|%s\n' "$1" "$2" "$_rd" \
    "$(_pmode "$_ro" RUN_ANY_IN_BACKGROUND | sed 's/^$/default/')" "$(_umode "$_ro" RUN_ANY_IN_BACKGROUND | sed 's/^$/default/')" \
    "$(_pmode "$_ro" RUN_IN_BACKGROUND | sed 's/^$/default/')" "$(_umode "$_ro" RUN_IN_BACKGROUND | sed 's/^$/default/')" \
    "$(_pmode "$_ro" WAKE_LOCK | sed 's/^$/default/')" "$(_umode "$_ro" WAKE_LOCK | sed 's/^$/default/')" \
    "$_rdn" "$_raw" "$_rk" "$_rnf" >> "$LED"
  _fsi_keep "$1" "$_ro"
  # Field 17: 1 once the fix was applied. An app ticked while its notifications are off is only
  # recorded; what appears on the lists before they are on again is the owner's own.
  _setf "$1" 17 0
}
# test15: an app on the list whose notifications are switched off in Android. A field night had
# one hold the CPU for push messages Android then threw away - its worker ran every 30 min until
# morning, kept alive by this fix. The fix is not applied to such an app, and what the ledger
# shows ASB added is taken back: the app-op allows and the no-freeze entry (and its bucket is
# no longer lifted). The Doze exemption and the data rules are left alone - and so is the
# keep-list entry, because without it ASB's own Doze trim would take the exemption away.
# The ledger line stays, so the next pass gives everything back once notifications are on again.
# Never for a fitness or wearable app, nor while the app runs a foreground service - those do
# their work without notifications - and never on a guess: when the app-ops or the service list
# cannot be read, the app stays as the last readable pass left it.
# MUTED names the suspended apps for diagnostics, one "package|since" per line.
MUTED="$D/notif_fix_muted"
_silent_class() {
  case "$1" in
    *health*|*fitness*|*pedometer*|*stepcounter*|*steptrack*|*fitbit*|*garmin*|*strava*|*runtastic*|*runkeeper*|\
    *komoot*|*sportstracker*|com.nike.plusgps|cc.pacer.*|com.corusen.*|\
    *wear*|*watch*|*smartband*|*miband*|*fitband*|*.band|*.band.*|com.huami.*|com.zepp.*|com.amazfit.*|\
    com.huawei.smarthome|com.mobvoi.*|com.fossil.*|com.polar.*|com.coros.*|com.suunto.*|com.withings.*) return 0 ;;
  esac
  return 1
}
_muted() {   # $1 = package, $2 = its app-ops as read; 0 = muted, 1 = not, 2 = cannot tell
  # Notifications on is the usual case: answered from the text already read, nothing started.
  case "$2" in *"POST_NOTIFICATION: ignore"*|*"POST_NOTIFICATION: deny"*) : ;; *) return 1 ;; esac
  case "$(_eff "$2" POST_NOTIFICATION)" in ignore|deny) : ;; *) return 1 ;; esac
  _silent_class "$1" && return 1
  case "$(dumpsys activity services "$1" 2>/dev/null)" in
    *isForeground=true*) return 1 ;;
    *'ACTIVITY MANAGER SERVICES'*) return 0 ;;
  esac
  return 2
}
_mute_has() { [ -s "$MUTED" ] && awk -F'|' -v p="$1" '$1 == p { f = 1 } END { exit !f }' "$MUTED" 2>/dev/null; }
_mute_clear() {
  _mute_has "$1" || return 0
  awk -F'|' -v p="$1" '$1 != p' "$MUTED" > "$MUTED.tmp" 2>/dev/null || return 0
  if [ -s "$MUTED.tmp" ]; then mv -f "$MUTED.tmp" "$MUTED"; else rm -f "$MUTED.tmp" "$MUTED"; fi
}
_suspend() {   # $1 = package, $2 = its app-ops as read
  _mute_has "$1" && return 0
  _ml="$(_line "$1")"
  [ -n "$_ml" ] || return 0
  _rp="$1"; _ro="$2"
  _oifs="$IFS"; IFS='|'; set -- $_ml; IFS="$_oifs"
  _rop RUN_ANY_IN_BACKGROUND "${4:-default}" "${5:-default}"
  _rop RUN_IN_BACKGROUND "${6:-default}" "${7:-default}"
  _rop WAKE_LOCK "${8:-default}" "${9:-default}"
  [ -z "${15:-}" ] || _rop USE_FULL_SCREEN_INTENT "${15}" "${16:-default}"
  [ "${14:-0}" = 1 ] && _nfz_del "$_rp"
  if [ "${12:-0}" = 1 ] && [ -f "$MODDIR/runtime/asb_wakelock_watch.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakelock_watch.sh" manual-set "$_rp" ignore >/dev/null 2>&1
  fi
  printf '%s|%s\n' "$_rp" "$(date +%s)" >> "$MUTED"
}
_apply() {
  _ap="$1"; _au="$2"
  _aok=0; _ao="$(_ops "$_ap")" && _aok=1
  _am=2; [ "$_aok" = 1 ] && { _muted "$_ap" "$_ao"; _am=$?; }
  case "$_am" in
    0) _suspend "$_ap" "$_ao"; return 0 ;;
    2) _mute_has "$_ap" && return 0 ;;
  esac
  _mute_clear "$_ap"
  if [ "$(_line "$_ap" | cut -d'|' -f17)" = 0 ]; then
    # The first real pass over an app that was ticked while muted: an exemption or a keep entry
    # that is there by now came from the owner, so the record says so before anything is added.
    [ "$(_wl_kind "$(_wlist)" "$_ap")" = user ] && _setf "$_ap" 3 1
    grep -qxF "$_ap" "$KEEP" 2>/dev/null && _setf "$_ap" 13 0
    _setf "$_ap" 17 1
  fi
  [ "$(_wl_kind "$(_wlist)" "$_ap")" = none ] && dumpsys deviceidle whitelist "+$_ap" >/dev/null 2>&1
  [ "$_aok" = 1 ] && _fsi_keep "$_ap" "$_ao"
  for _aop in RUN_ANY_IN_BACKGROUND RUN_IN_BACKGROUND WAKE_LOCK USE_FULL_SCREEN_INTENT; do
    case "$(_pmode "$_ao" "$_aop")" in ignore|deny|errored) asb_appops set "$_ap" "$_aop" allow >/dev/null 2>&1 ;; esac
    case "$(_umode "$_ao" "$_aop")" in ignore|deny|errored) asb_appops set --uid "$_ap" "$_aop" allow >/dev/null 2>&1 ;; esac
  done
  _np_list deny | grep -qx "$_au" && _np_cmd remove deny "$_au" >/dev/null 2>&1
  if [ "$(_np_saver)" = on ] && ! _np_list allow | grep -qx "$_au"; then
    _np_cmd add allow "$_au" >/dev/null 2>&1
    _np_list allow | grep -qx "$_au" && _setf "$_ap" 11 1
  fi
  case "$(_bucket "$_ap")" in 40|45|rare|restricted) am set-standby-bucket "$_ap" working_set >/dev/null 2>&1 ;; esac
  am set-inactive "$_ap" false >/dev/null 2>&1
  _athena && _nfz_add "$_ap"
  _keep_add "$_ap" >/dev/null 2>&1
  if grep -q "^$_ap|" "$WLMAN" 2>/dev/null && [ -f "$MODDIR/runtime/asb_wakelock_watch.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakelock_watch.sh" manual-set "$_ap" restore >/dev/null 2>&1
  fi
}
_nfz_ctx() { _CATH=0; _CNFZ=""; _athena && { _CATH=1; _CNFZ="$(_nfz_get | tr ',' '\n')"; }; }
_check() {
  _co="$(_ops "$1")" || _co=unavailable
  _cd="$(_wl_kind "$(_wlist)" "$1")"
  _cra="$(_eff "$_co" RUN_ANY_IN_BACKGROUND)"; _crb="$(_eff "$_co" RUN_IN_BACKGROUND)"; _cwk="$(_eff "$_co" WAKE_LOCK)"
  _cpn="$(_eff "$_co" POST_NOTIFICATION)"
  [ "$_co" != unavailable ] || _cpn=unknown
  _cfs="$(_eff "$_co" USE_FULL_SCREEN_INTENT)"
  _cbg=ok
  _np_list deny | grep -qx "$2" && _cbg=denied
  [ "$_cbg" = ok ] && [ "$(_np_saver)" = on ] && ! _np_list allow | grep -qx "$2" && _cbg=saver
  _cok=1
  case "$_cpn" in ignore|deny|errored|unknown) _cok=0 ;; esac
  [ "$_cd" = none ] && _cok=0
  case "$_cra$_crb$_cwk$_cfs" in *ignore*|*deny*|*errored*) _cok=0 ;; esac
  [ "$_cbg" = ok ] || _cok=0
  _cbk="$(_bucket "$1")"
  case "$_cbk" in 40|45|rare|restricted) _cok=0 ;; esac
  _cnf=na
  if [ "$_CATH" = 1 ]; then _cnf=no; printf '%s\n' "$_CNFZ" | grep -qxF "$1" && _cnf=yes; fi
  [ "$_cnf" = no ] && _cok=0
  _czo="$(cat "${ASB_ZYGISK_RUN_DIR:-/dev/.asb/zygisk}"/state.*.tsv 2>/dev/null | awk -F'\t' -v p="$1" '$1 == "L" && $2 == p { s += $3; f = 1 } END { print (f ? s : "-") }')"
  printf 'row|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$1" "$_cok" "$_cd" "$_cra" "$_crb" "$_cwk" "$_cpn" "$_cbk" "$_cbg" "${_czo:--}" "$_cnf" "$_cfs"
}
_rop() {
  [ "$(_pmode "$_ro" "$1" | sed 's/^$/default/')" = "$2" ] || asb_appops set "$_rp" "$1" "$2" >/dev/null 2>&1
  [ "$(_umode "$_ro" "$1" | sed 's/^$/default/')" = "$3" ] || asb_appops set --uid "$_rp" "$1" "$3" >/dev/null 2>&1
}
_restore() {
  _l="$(_line "$1")"
  [ -n "$_l" ] || return 0
  _oifs="$IFS"; IFS='|'; set -- $_l; IFS="$_oifs"
  _rp="$1"; _ru="$2"; _rdz="$3"; _rdn="${10}"; _ral="${11}"; _raw="${12}"; _rk="${13}"; _rnf="${14:-0}"
  [ "${17:-1}" = 0 ] && { _rk=0; _rnf=0; }   # never applied: nothing on those lists is ASB's
  _ro="$(_ops "$_rp")"
  _rop RUN_ANY_IN_BACKGROUND "${4:-default}" "${5:-default}"
  _rop RUN_IN_BACKGROUND "${6:-default}" "${7:-default}"
  _rop WAKE_LOCK "${8:-default}" "${9:-default}"
  [ -z "${15:-}" ] || _rop USE_FULL_SCREEN_INTENT "${15}" "${16:-default}"
  if [ "$_rdz" = 0 ] && [ "$_rk" = 1 ]; then
    [ "$(_wl_kind "$(_wlist)" "$_rp")" = user ] && dumpsys deviceidle whitelist "-$_rp" >/dev/null 2>&1
  fi
  [ "$_rnf" = 1 ] && _nfz_del "$_rp"
  [ "$_rdn" = 1 ] && _np_cmd add deny "$_ru" >/dev/null 2>&1
  [ "$_ral" = 1 ] && _np_cmd remove allow "$_ru" >/dev/null 2>&1
  if [ "${ASB_NF_UNINSTALL:-0}" != 1 ]; then
    [ "$_rk" = 1 ] && _keep_del "$_rp"
    if [ "$_raw" = 1 ] && [ -f "$MODDIR/runtime/asb_wakelock_watch.sh" ]; then
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wakelock_watch.sh" manual-set "$_rp" ignore >/dev/null 2>&1
    fi
  fi
  _mute_clear "$_rp"
  _drop "$_rp"
}
_installed() { pm list packages "$1" 2>/dev/null | grep -qx "package:$1"; }
_region_cn() {
  for _rg in ro.vendor.oplus.regionmark ro.oplus.regionmark persist.sys.oplus.region; do
    _rv="$(getprop "$_rg" 2>/dev/null | tr -d ' \r')"
    [ -n "$_rv" ] && { [ "$_rv" = CN ]; return; }
  done
  return 1
}
_push_fix() {
  _has dumpsys && _has pm || { echo 'result=unavailable'; return 1; }
  _pw="$(_wlist)"
  # test15: "strict" is in force only when Play services is really off the Doze whitelist. On a
  # ROM that keeps it system-exempt the setting changes nothing there, and the repair for the
  # other push packages was refused for a restriction that did not exist.
  [ "$(_cfg gms_trim)" = strict ] && [ "$(_wl_kind "$_pw" com.google.android.gms)" = none ] && { echo 'result=gms_strict'; return 1; }
  mkdir -p "$D" 2>/dev/null
  for _pp in $PUSH_PKGS; do
    _installed "$_pp" || continue
    [ "$(_wl_kind "$_pw" "$_pp")" = none ] || continue
    grep -q "^$_pp|" "$PUSHF" 2>/dev/null && continue
    dumpsys deviceidle whitelist "+$_pp" >/dev/null 2>&1
    _pk=0; _keep_add "$_pp" && _pk=1
    printf '%s|%s\n' "$_pp" "$_pk" >> "$PUSHF"
  done
  _pw="$(_wlist)"; _pbad=0
  for _pp in $PUSH_PKGS; do
    _installed "$_pp" || continue
    _pc="$(_wl_kind "$_pw" "$_pp")"
    echo "push|$_pp|$_pc"
    [ "$_pc" = none ] && _pbad=1
  done
  if [ "$_pbad" = 0 ]; then echo 'result=ok'; else echo 'result=readback_failed'; fi
}
_push_undo() {
  if [ -s "$PUSHF" ]; then
    _pw="$(_wlist)"
    while IFS='|' read -r _pp _pk; do
      _pkgok "$_pp" || continue
      grep -q "^$_pp|" "$LED" 2>/dev/null && continue
      [ "$(_wl_kind "$_pw" "$_pp")" = user ] && dumpsys deviceidle whitelist "-$_pp" >/dev/null 2>&1
      [ "$_pk" = 1 ] && [ "${ASB_NF_UNINSTALL:-0}" != 1 ] && _keep_del "$_pp"
    done < "$PUSHF"
  fi
  rm -f "$PUSHF" 2>/dev/null
  echo 'result=ok'
}
_findings() {
  _fs=""
  # test15: the setting alone is not the finding - the live list is asked. "Push waits for a
  # maintenance window" was reported on phones whose Play services stayed exempt (a system
  # entry no script can remove), sending the user to change a setting that was doing nothing.
  _fgt="$(_cfg gms_trim)"; _fgk="$(_wl_kind "$(_wlist)" com.google.android.gms)"
  [ "$_fgt" = strict ] && [ "$_fgk" = none ] && ! grep -q '^com.google.android.gms|' "$PUSHF" 2>/dev/null && _fs="$_fs gms_strict"
  if [ "$_fgt" != strict ] && [ "$_fgk" = none ] \
     && pm list packages com.google.android.gms 2>/dev/null | grep -qx 'package:com.google.android.gms'; then
    _fs="$_fs gms_not_exempt"
  fi
  [ -s "$PUSHF" ] && _fs="$_fs push_fix_on"
  # FCMFix: upstream and the ColorOS 16/17 fork (renamed packages included).
  _fcm=0; for _fp in io.github.artifical0.fcmfix.coloros com.kooritea.fcmfix com.fcmfix.coloros com.kooritea.fcmfix.op15; do _installed "$_fp" && _fcm=1; done
  _region_cn && _installed com.google.android.gms && [ "$_fcm" = 0 ] && _fs="$_fs fcmfix_cn"
  case "$(_cfg doze_level)" in aggressive|extreme) _fs="$_fs doze_aggressive" ;; night) _fs="$_fs doze_night" ;; esac
  [ "$(_cfg doze_trim_whitelist)" = 1 ] && _fs="$_fs doze_trim"
  [ "$(_cfg wakelock_action)" = 1 ] && _fs="$_fs wakelock_action"
  [ "$(_cfg heytap_mcs)" = off ] && _fs="$_fs heytap_off"
  if [ "$(_cfg athena_service)" != off ]; then
    if [ -s "$LED" ] && _athena; then _fs="$_fs athena_nofrozen"; else _fs="$_fs athena_on"; fi
  fi
  [ "$(settings get global low_power 2>/dev/null | tr -d ' \r')" = 1 ] && _fs="$_fs battery_saver"
  [ "$(_np_saver)" = on ] && _fs="$_fs data_saver"
  printf 'findings=%s\n' "${_fs# }"
}
_status() {
  echo 'version=1'
  { _has appops || _has cmd; } && _has dumpsys && _has pm || { echo 'tools=missing'; return 0; }
  _findings
  _nfz_ctx
  _sn=0; [ -s "$LED" ] && _sn="$(grep -c '|' "$LED" 2>/dev/null)"
  echo "selected=${_sn:-0}"
  [ -s "$LED" ] || return 0
  [ -s "$MUTED" ] && echo "fix_suspended=$(cut -d'|' -f1 "$MUTED" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')"
  # Whose Doze exemption a muted app still has: one the phone had before ASB is never taken back.
  [ -s "$MUTED" ] && cut -d'|' -f1 "$MUTED" 2>/dev/null | while IFS= read -r _sm; do
    _line "$_sm" | awk -F'|' -v p="$_sm" 'NF { print "fix_suspended_doze=" p " " ($3 == "0" && $13 == "1" && $17 != "0" ? "asb" : "owner") }'
  done
  _su="$(_users)"
  while IFS='|' read -r _sp _suid _rest; do
    _pkgok "$_sp" || continue
    if printf '%s\n' "$_su" | grep -q "^$_sp "; then _check "$_sp" "$_suid" </dev/null
    else printf 'row|%s|0|gone|-|-|-|-|-|-|-\n' "$_sp"; fi
  done < "$LED"
}
_set() {
  { _has appops || _has cmd; } && _has dumpsys && _has pm || { echo 'result=unavailable'; return 1; }
  _su="$(_users)"
  [ -n "$_su" ] || { echo 'result=unavailable'; return 1; }
  _want=""
  for _wp in "$@"; do
    _pkgok "$_wp" || continue
    printf '%s\n' "$_su" | grep -q "^$_wp " || continue
    _want="$_want $_wp"
  done
  if [ -s "$LED" ]; then
    for _op in $(cut -d'|' -f1 "$LED"); do
      case " $_want " in *" $_op "*) : ;; *) _restore "$_op" ;; esac
    done
  fi
  _n=0
  for _wp in $_want; do
    _wu="$(printf '%s\n' "$_su" | awk -v p="$_wp" '$1 == p { print $2; exit }')"
    [ -n "$(_line "$_wp")" ] || _record "$_wp" "$_wu" || { echo result=unavailable; return 1; }
    _apply "$_wp" "$_wu"
    _n=$((_n + 1))
  done
  echo "result=ok"
  echo "selected=$_n"
  _nfz_ctx
  for _wp in $_want; do
    _check "$_wp" "$(printf '%s\n' "$_su" | awk -v p="$_wp" '$1 == p { print $2; exit }')"
  done
}
_reapply() {
  [ -s "$LED" ] || return 0
  { _has appops || _has cmd; } && _has dumpsys && _has pm || return 0
  _su="$(_users)"
  [ -n "$_su" ] || return 0
  _gone=""
  while IFS='|' read -r _rp _ruid _rest; do
    _pkgok "$_rp" || continue
    if printf '%s\n' "$_su" | grep -q "^$_rp "; then _apply "$_rp" "$_ruid" </dev/null
    else _gone="$_gone $_rp"; fi
  done < "$LED"
  for _rp in $_gone; do
    [ "$(_line "$_rp" | cut -d'|' -f13)" = 1 ] && _keep_del "$_rp"
    _mute_clear "$_rp"
    _drop "$_rp"
  done
}
_restore_all() {
  [ -f "$PUSHF" ] && _push_undo >/dev/null
  [ -s "$LED" ] || { rm -f "$LED" 2>/dev/null; return 0; }
  for _op in $(cut -d'|' -f1 "$LED"); do
    _pkgok "$_op" && _restore "$_op"
  done
  rm -f "$LED" "$LED.tmp" "$MUTED" "$MUTED.tmp" 2>/dev/null
}

case "${1:-status}" in
  status) _status ;;
  apps)
    _users | while read -r _ap _au; do echo "A $_ap"; done
    [ -s "$LED" ] && cut -d'|' -f1 "$LED" | while read -r _ap; do _pkgok "$_ap" && echo "S $_ap"; done
    ;;
  set) shift; _set "$@" ;;
  reapply) _reapply ;;
  restore-all) _restore_all ;;
  push-fix) _push_fix ;;
  push-undo) _push_undo ;;
  *) echo 'result=bad_request'; exit 2 ;;
esac
exit 0
