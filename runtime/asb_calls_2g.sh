#!/system/bin/sh
# Calls on networks without 3G (plan 4 L2, option net_calls_2g, off by default).
#
#   asb_calls_2g.sh status    helper state and, per active SIM, whether 2G is allowed
#   asb_calls_2g.sh apply     with the option on: allow 2G where the enable-2G reason blocks it
#   asb_calls_2g.sh restore   give every saved mask back (option off, uninstall)
#
# Where 3G is gone, a call VoLTE cannot carry falls back to 2G. Some ColorOS builds keep 2G
# blocked through the enable-2G reason of the allowed network types, so the call rings into
# nothing. apply adds the 2G class (GSM, GPRS, EDGE, CDMA, 1xRTT) to that reason's mask on each
# active SIM, after saving the original once; the write is read back. restore writes the saved
# mask back. The user's own network type choice (the "user" reason, LTE/5G preference) is never
# touched. The Java part is asb.Net2g in bin/asb_btcodec.dex (src/btcodec), run as root by
# app_process. Only subscription ids, slot indexes and masks are read; no phone identifiers.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
D="${ASB_C2G_DIR:-/data/adb/asb}"
SAVE="$D/calls_2g.save"
LOGF="$D/calls_2g.log"
DEX="${ASB_C2G_DEX:-$MODDIR/bin/asb_btcodec.dex}"
CLASS_2G=32843
GSM_FAMILY=32771

_cfg() { grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'; }
_ap() {
  # ASB_C2G_APP_PROCESS: host fixtures only (a fake runtime); never set on a device.
  if [ -n "${ASB_C2G_APP_PROCESS:-}" ] && [ -x "$ASB_C2G_APP_PROCESS" ]; then echo "$ASB_C2G_APP_PROCESS"
  elif [ -x /system/bin/app_process64 ]; then echo /system/bin/app_process64
  elif [ -x /system/bin/app_process ]; then echo /system/bin/app_process
  fi
}
_ready() { [ -f "$DEX" ] && [ -n "$(_ap)" ]; }
_j() { CLASSPATH="$DEX" "$(_ap)" /system/bin asb.Net2g "$@" 2>/dev/null | tr -d '\r'; }
_log() {
  mkdir -p "$D" 2>/dev/null
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "$1" >> "$LOGF" 2>/dev/null
  [ "$(wc -l < "$LOGF" 2>/dev/null)" -gt 200 ] 2>/dev/null && { tail -n 100 "$LOGF" > "$LOGF.t" && mv -f "$LOGF.t" "$LOGF"; }
}
_num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
# One helper call per pass, with its exit status: a failed or silent helper is reported as an
# error, never as "no SIM" (the helper prints nothing and exits 0 only when no SIM is active).
_subs_read() {
  _raw="$(CLASSPATH="$DEX" "$(_ap)" /system/bin asb.Net2g subs 2>/dev/null; echo "rc=$?")"
  _raw="$(printf '%s\n' "$_raw" | tr -d '\r')"
  _SUBS="$(printf '%s\n' "$_raw" | sed -n 's/^sub=\([0-9][0-9]*\) slot=\(-\{0,1\}[0-9][0-9]*\)$/\1:\2/p')"
  _SERR=""
  case "$_raw" in
    *result=error*)
      _SERR="$(printf '%s\n' "$_raw" | sed -n 's/^result=error reason=\([A-Za-z0-9_.$]*\).*/\1/p' | head -n 1)"
      [ -n "$_SERR" ] || _SERR=unknown ;;
  esac
  if [ -z "$_SERR" ] && [ -z "$_SUBS" ] && [ "$_raw" != "rc=0" ]; then
    if [ -z "$(printf '%s\n' "$_raw" | grep -v '^rc=')" ]; then _SERR=no_output; else _SERR=bad_output; fi
  fi
}
_mask() { _j get "$1" | sed -n 's/^mask=\([0-9][0-9]*\)$/\1/p'; }
_saved() { awk -F'|' -v s="$1" '$1 == s { print $2; exit }' "$SAVE" 2>/dev/null; }

_status() {
  echo "enabled=$([ "$(_cfg net_calls_2g)" = 1 ] && echo 1 || echo 0)"
  _ready || { echo "helper=missing"; return 0; }
  _subs_read
  if [ -n "$_SERR" ]; then echo "helper=error reason=$_SERR"; _log "status: helper error ($_SERR)"; return 0; fi
  echo "helper=ok"
  _n=0
  for _l in $_SUBS; do
    _s="${_l%%:*}"; _sl="${_l#*:}"
    _m="$(_mask "$_s")"
    if _num "$_m"; then
      if [ $((_m & GSM_FAMILY)) -ne 0 ]; then _st=allowed; else _st=blocked; fi
    else _st=unknown; fi
    _a=no; [ -n "$(_saved "$_s")" ] && _a=yes
    echo "slot$_sl=$_st asb=$_a"
    _n=$((_n + 1))
  done
  [ "$_n" -gt 0 ] || echo "sims=none"
}

_apply() {
  [ "$(_cfg net_calls_2g)" = 1 ] || { echo "result=off"; return 0; }
  _ready || { echo "result=unavailable"; _log "apply: helper missing"; return 1; }
  mkdir -p "$D" 2>/dev/null
  _subs_read
  if [ -n "$_SERR" ]; then echo "result=helper_error"; _log "apply: helper error ($_SERR)"; return 1; fi
  _res=ok; _n=0
  for _l in $_SUBS; do
    _s="${_l%%:*}"; _sl="${_l#*:}"; _n=$((_n + 1))
    _m="$(_mask "$_s")"
    _num "$_m" || { _log "apply: slot $_sl unreadable"; _res=partial; continue; }
    [ $((_m & GSM_FAMILY)) -ne 0 ] && continue
    [ -n "$(_saved "$_s")" ] || printf '%s|%s\n' "$_s" "$_m" >> "$SAVE"
    _w=$((_m | CLASS_2G))
    if _j set "$_s" "$_w" | grep -q '^result=ok'; then
      _log "apply: slot $_sl 2G allowed (mask $_m -> $_w)"
    else
      _log "apply: slot $_sl write not kept (mask $_m)"; _res=partial
    fi
  done
  [ "$_n" -gt 0 ] || _res=no_sim
  echo "result=$_res"
}

_restore() {
  [ -s "$SAVE" ] || { rm -f "$SAVE" 2>/dev/null; echo "result=ok"; return 0; }
  _ready || { echo "result=unavailable"; return 1; }
  _keep=""
  while IFS='|' read -r _s _m; do
    _num "$_s" && _num "$_m" || continue
    if _j set "$_s" "$_m" | grep -q '^result=ok'; then _log "restore: sub $_s mask $_m"
    else _keep="$_keep$_s|$_m
"; _log "restore: sub $_s not kept, will retry"; fi
  done < "$SAVE"
  if [ -n "$_keep" ]; then printf '%s' "$_keep" > "$SAVE"; echo "result=partial"
  else rm -f "$SAVE"; echo "result=ok"; fi
}

case "${1:-status}" in
  status) _status ;;
  apply) _apply ;;
  restore) _restore ;;
  *) echo "result=bad_request"; exit 2 ;;
esac
exit 0
