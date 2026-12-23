#!/system/bin/sh
# Plan S2 and Z1 (07.12.2026): one app's card - what ASB and Android do with it, in one read,
# and two buttons.
#
#   asb_app_card.sh probe              ok when the standby bucket, AppOps and Doze answer
#   asb_app_card.sh status <pkg>       card|<field>|<value> lines, read-only
#   asb_app_card.sh messenger <pkg>    "like a messenger": the existing notification fix
#                                      (asb_notif_fix.sh) for this app, added to its list
#   asb_app_card.sh sleep <pkg>        "put to sleep": restricted standby bucket and no
#                                      background run (RUN_ANY_IN_BACKGROUND ignore)
#   asb_app_card.sh undo <pkg>         both buttons taken back to what the app had before
#   asb_app_card.sh undo-all           every sleep given back (uninstall)
#
# "Sleep" keeps app_card/<pkg>.sleep with the bucket and the AppOps mode it found, written
# before the first change; undo puts back only what still reads as ASB left it. The app is
# taken off the never-trim list while asleep and put back on undo if it was there. Nothing
# is killed or uninstalled.
#
# An app outside battery optimisation cannot be put to sleep at all: Android keeps it in bucket
# 5 (exempted), ignores set-standby-bucket for it without an error, and does not apply the
# background restriction. The user's exemption is therefore lifted first (field 6 of the record)
# and given back by undo; Android leaves bucket 5 a moment later, so the write is repeated.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
D="${ASB_AC_DIR:-/data/adb/asb}"
CD="$D/app_card"
KEEP="${ASB_DOZE_KEEP:-$D/doze_whitelist_keep}"
NF="$D/notif_fix"
. "$MODDIR/runtime/asb_appops.sh" || exit 1

_pkgok() {
  case "$1" in ''|*[!A-Za-z0-9_.]*|.*|*.|*..*) return 1 ;; esac
  case "$1" in *.*) : ;; *) return 1 ;; esac
  [ "${#1}" -le 150 ]
}
_bucket() {
  _bk="$(am get-standby-bucket "$1" 2>/dev/null | tr -d ' \r' | head -n 1)"
  case "$_bk" in ''|*[!0-9]*) echo unknown ;; *) echo "$_bk" ;; esac
}
_installed() { pm list packages "$1" 2>/dev/null | grep -qx "package:$1"; }
# The buttons act on user apps only: a system app put to sleep can take calls or the keyboard
# with it, so the card shows its state and offers nothing to change.
_third() { pm list packages -3 "$1" 2>/dev/null | grep -qx "package:$1"; }
_wl_kind() {
  _w="$(dumpsys deviceidle whitelist 2>/dev/null)"
  if printf '%s\n' "$_w" | grep -qx "user,$1,[0-9]*"; then echo user
  elif printf '%s\n' "$_w" | grep -q "^[a-z-]*,$1,"; then echo system
  else echo none; fi
}
_in() { grep -qxF "$1" "$2" 2>/dev/null; }
_nf_list() { [ -s "$NF" ] && cut -d'|' -f1 "$NF" 2>/dev/null | grep -E '^[A-Za-z0-9_.]+$'; }
_nf_has() { _nf_list | grep -qxF "$1"; }
_nf_set() { MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_notif_fix.sh" set "$@" >/dev/null 2>&1; }

_status() {
  _installed "$1" && echo 'card|installed|1' || { echo 'card|installed|0'; return 0; }
  echo "card|user_app|$(_third "$1" && echo 1 || echo 0)"
  echo "card|bucket|$(_bucket "$1")"
  for _op in RUN_ANY_IN_BACKGROUND RUN_IN_BACKGROUND WAKE_LOCK POST_NOTIFICATION; do
    echo "card|op|$_op|$(asb_appops_mode "$1" "$_op" 2>/dev/null || echo unknown)"
  done
  echo "card|doze|$(_wl_kind "$1")"
  echo "card|keep|$(_in "$1" "$KEEP" && echo 1 || echo 0)"
  echo "card|doze_trimmed|$(_in "$1" "$D/doze_whitelist_removed" && echo 1 || echo 0)"
  echo "card|bucket_trimmed|$(grep -q "^$1|" "$D/bg_buckets_orig" 2>/dev/null && echo 1 || echo 0)"
  echo "card|wakelock_rule|$(grep -q "^$1|" "$D/wakelock_manual" 2>/dev/null && echo 1 || echo 0)"
  echo "card|messenger|$(_nf_has "$1" && echo 1 || echo 0)"
  echo "card|sleep|$([ -f "$CD/$1.sleep" ] && echo 1 || echo 0)"
  _z="$(cat "${ASB_ZYGISK_RUN_DIR:-/dev/.asb/zygisk}"/state.*.tsv 2>/dev/null | awk -F'\t' -v p="$1" '$1 == "L" && $2 == p { s += $3; f = 1 } END { print (f ? s : "-") }')"
  echo "card|zygisk_launches|${_z:--}"
  return 0
}

# Restricted, read back. Repeated while Android still shows the old bucket (up to 8 tries).
_restrict() {
  _rn=0
  while :; do
    am set-standby-bucket "$1" restricted >/dev/null 2>&1
    [ "$(_bucket "$1")" = 45 ] && return 0
    _rn=$((_rn + 1)); [ "$_rn" -lt "$2" ] || return 1
    sleep "${ASB_AC_WAIT:-1}"
  done
}

_wake() {
  [ -f "$CD/$1.sleep" ] || return 0
  IFS='|' read -r _wb _wm _wk _wsb _wsm _wd < "$CD/$1.sleep"
  _wrc=0
  if [ "$(_bucket "$1")" = 45 ]; then
    case "$_wb" in 10|20|30|40) am set-standby-bucket "$1" "$_wb" >/dev/null 2>&1 ;; *) am set-standby-bucket "$1" active >/dev/null 2>&1 ;; esac
  fi
  if [ "$(asb_appops_mode "$1" RUN_ANY_IN_BACKGROUND 2>/dev/null)" = ignore ] && [ "$_wm" != ignore ]; then
    asb_appops set "$1" RUN_ANY_IN_BACKGROUND "${_wm:-default}" >/dev/null 2>&1
    [ "$(asb_appops_mode "$1" RUN_ANY_IN_BACKGROUND 2>/dev/null)" = "${_wm:-default}" ] || _wrc=1
  fi
  if [ "${_wd:-0}" = 1 ] && [ "$(_wl_kind "$1")" = none ]; then
    dumpsys deviceidle whitelist "+$1" >/dev/null 2>&1
    [ "$(_wl_kind "$1")" != none ] || _wrc=1
  fi
  if [ "$_wk" = 1 ] && ! _in "$1" "$KEEP"; then mkdir -p "${KEEP%/*}" 2>/dev/null; printf '%s\n' "$1" >> "$KEEP"; fi
  [ "$_wrc" = 0 ] || { echo 'card|result|restore_failed'; return 1; }
  rm -f "$CD/$1.sleep"
  return 0
}

_sleep() {
  # Bucket 5 now, exemption gone or about to go: Android needs a moment to leave it.
  _st=1; [ "$(_bucket "$1")" = 5 ] && _st=8
  if _nf_has "$1"; then _nf_set $(_nf_list | grep -vxF "$1"); fi
  _sd="$(_wl_kind "$1")"; [ "$_sd" = system ] && _st=1
  if [ ! -f "$CD/$1.sleep" ]; then
    _sb="$(_bucket "$1")"; _sm="$(asb_appops_mode "$1" RUN_ANY_IN_BACKGROUND 2>/dev/null)" || { echo 'card|result|unavailable'; return 1; }
    _sk=0; _in "$1" "$KEEP" && _sk=1
    mkdir -p "$CD" 2>/dev/null
    _sx=0; [ "$_sd" = user ] && _sx=1
    printf '%s|%s|%s|45|ignore|%s\n' "$_sb" "$_sm" "$_sk" "$_sx" > "$CD/$1.sleep" || { echo 'card|result|ledger_failed'; return 1; }
  fi
  if [ -f "$KEEP" ] && _in "$1" "$KEEP"; then grep -vxF "$1" "$KEEP" > "$KEEP.tmp" 2>/dev/null; mv -f "$KEEP.tmp" "$KEEP"; fi
  [ "$_sd" = user ] && dumpsys deviceidle whitelist "-$1" >/dev/null 2>&1
  _restrict "$1" "$_st"
  asb_appops set "$1" RUN_ANY_IN_BACKGROUND ignore >/dev/null 2>&1
  if [ "$(_bucket "$1")" != 45 ] || [ "$(asb_appops_mode "$1" RUN_ANY_IN_BACKGROUND 2>/dev/null)" != ignore ]; then
    _wake "$1" >/dev/null
    echo 'card|result|not_kept'; return 1
  fi
  echo 'card|result|ok'
}

_messenger() {
  _wake "$1" || return 1
  _nf_set $(_nf_list) "$1"
  _nf_has "$1" || { echo 'card|result|not_kept'; return 1; }
  echo 'card|result|ok'
}

_undo() {
  _wake "$1" || return 1
  if _nf_has "$1"; then
    _nf_set $(_nf_list | grep -vxF "$1")
    _nf_has "$1" && { echo 'card|result|restore_failed'; return 1; }
  fi
  echo 'card|result|ok'
}

_probe() {
  command -v am >/dev/null 2>&1 && command -v dumpsys >/dev/null 2>&1 && command -v pm >/dev/null 2>&1 || { echo 'absent|tools_missing'; return 1; }
  [ "$(_bucket com.android.settings)" != unknown ] || { echo 'absent|no_standby_bucket'; return 1; }
  asb_appops_mode com.android.settings RUN_ANY_IN_BACKGROUND >/dev/null 2>&1 || { echo 'absent|appops_unavailable'; return 1; }
  dumpsys deviceidle whitelist >/dev/null 2>&1 || { echo 'absent|no_deviceidle'; return 1; }
  [ -f "$MODDIR/runtime/asb_notif_fix.sh" ] || { echo 'absent|notif_fix_missing'; return 1; }
  echo 'ok|card_sources'
}

_cmd="${1:-}"
case "$_cmd" in
  probe) _probe; exit $? ;;
  undo-all)
    for _f in "$CD"/*.sleep; do [ -f "$_f" ] || continue; _p="${_f##*/}"; _p="${_p%.sleep}"; _pkgok "$_p" && _wake "$_p"; done
    exit 0 ;;
  status|messenger|sleep|undo) : ;;
  *) echo 'usage: asb_app_card.sh probe|status|messenger|sleep|undo <package>|undo-all' >&2; exit 2 ;;
esac
_pkgok "${2:-}" || { echo 'card|result|bad_package'; exit 2; }
case "$_cmd" in
  status) _status "$2" ;;
  messenger) _third "$2" || { echo 'card|result|not_user_app'; exit 1; }; _messenger "$2" ;;
  sleep) _third "$2" || { echo 'card|result|not_user_app'; exit 1; }; _sleep "$2" ;;
  undo) _undo "$2" ;;
esac
