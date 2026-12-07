#!/system/bin/sh
# Plan S1 (07.12.2026): own tweaks and the settings catcher.
#
# Owner decision: only the three standard Android settings tables (system, secure, global).
# Nothing here writes a kernel node, a system property or a file outside /data/adb/asb.
#
#   asb_own_tweaks.sh probe              ok|... when Settings answer and a test key round-trips
#   asb_own_tweaks.sh status             own|state|<on>|<fuse> and one own|row line per tweak
#   asb_own_tweaks.sh add <ns> <key> <value>
#   asb_own_tweaks.sh remove <ns> <key>  gives the original back first, then forgets the row
#   asb_own_tweaks.sh on | off           "apply my own tweaks" switch; off gives every original back
#   asb_own_tweaks.sh apply | restore [fuse]
#   asb_own_tweaks.sh snap | diff        the catcher: a snapshot, then what changed since it
#   asb_own_tweaks.sh boot               after boot: a tripped fuse restores first, else apply
#   asb_own_tweaks.sh fuse-count         post-fs-data: count a boot while own tweaks are held
#
# The original value of a key is written to the ledger BEFORE the first write and never
# replaced while the row is held. A restore writes it back only while the key still holds the
# value ASB wrote: a key the user or the firmware changed since is left alone. A write that
# does not read back is undone at once. Keys ASB itself manages (baseline.txt) and keys that
# can lock the user out of the phone are refused.
#
# Boot fuse: post-fs-data counts each boot that starts while the ledger holds a value, and
# service.sh clears the count once Android finished booting. A second start without a finished
# boot trips the fuse: the next service.sh restores every original before anything else runs
# and switches own tweaks off (the Infirmary card says so). Safe mode does the same.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
D="${ASB_OWN_DIR:-/data/adb/asb/own_tweaks}"
LIST="$D/list.tsv"
LEDGER="$D/ledger.tsv"
SNAP="$D/snap.tsv"
ASB_BASELINE="${ASB_BASELINE:-/data/adb/asb/baseline.txt}"
MAX_ROWS=40
[ -r "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"

_ns_ok() { case "$1" in system|secure|global) return 0 ;; esac; return 1; }
_key_ok() {
  case "$1" in ''|*[!A-Za-z0-9_.-]*|-*) return 1 ;; esac
  [ "${#1}" -le 96 ]
}
_val_ok() {
  case "$1" in ''|null|*'|'*|*"$(printf '\t')"*) return 1 ;; esac
  [ "$(printf '%s' "$1" | wc -l)" -eq 0 ] || return 1
  [ "${#1}" -le 200 ]
}
# Keys that can lock the user out, open the phone to others or stop setup and updates.
_denied() {
  case "$2" in
    device_provisioned|user_setup_complete|adb_enabled|adb_wifi_enabled|development_settings_enabled|\
    package_verifier_*|verifier_*|install_non_market_apps|secure_frp_mode|android_id|bluetooth_address|\
    enabled_accessibility_services|accessibility_enabled|default_input_method|enabled_input_methods|\
    lockscreen.*|lock_screen_*|lockscreen_*|airplane_mode_on|boot_count|setup_wizard_*|\
    location_mode|location_providers_allowed|mock_location|stay_on_while_plugged_in|\
    asb_*) return 0 ;;
  esac
  [ -f "$ASB_BASELINE" ] && grep -q "^settings|$1|$2|" "$ASB_BASELINE" 2>/dev/null && return 0
  return 1
}
_denied_why() {
  if [ -f "$ASB_BASELINE" ] && grep -q "^settings|$1|$2|" "$ASB_BASELINE" 2>/dev/null; then echo asb_managed; else echo protected; fi
}
_on() { [ -f "$D/on" ]; }
_get() { _g="$(asb_setting_read_baseline "$1" "$2")" || return 1; [ -n "$_g" ] || _g=null; printf '%s' "$_g"; }
_ledger_row() { awk -F'|' -v ns="$1" -v k="$2" '$1==ns && $2==k {print; exit}' "$LEDGER" 2>/dev/null; }
_drop() { [ -f "$2" ] || return 0; awk -F'|' -v ns="$1" -v k="$3" '!($1==ns && $2==k)' "$2" > "$2.tmp" 2>/dev/null && mv -f "$2.tmp" "$2"; }

_restore_one() {
  _ro_ns="$1" _ro_k="$2"
  _ro_row="$(_ledger_row "$_ro_ns" "$_ro_k")"
  [ -n "$_ro_row" ] || { echo "own|restore|$_ro_ns|$_ro_k|not_held"; return 0; }
  _ro_orig="$(printf '%s' "$_ro_row" | cut -d'|' -f3)"
  _ro_w="$(printf '%s' "$_ro_row" | cut -d'|' -f4-)"
  _ro_now="$(_get "$_ro_ns" "$_ro_k")" || { echo "own|restore|$_ro_ns|$_ro_k|read_failed"; return 1; }
  if [ "$_ro_now" != "$_ro_w" ]; then
    _drop "$_ro_ns" "$LEDGER" "$_ro_k"
    echo "own|restore|$_ro_ns|$_ro_k|left_changed"
    return 0
  fi
  if [ "$_ro_orig" = null ]; then asb_set_del "$_ro_ns" "$_ro_k" >/dev/null 2>&1
  else asb_set_put "$_ro_ns" "$_ro_k" "$_ro_orig" >/dev/null 2>&1; fi
  _ro_back="$(_get "$_ro_ns" "$_ro_k")"
  [ "$_ro_back" = "$_ro_orig" ] || { echo "own|restore|$_ro_ns|$_ro_k|restore_failed"; return 1; }
  _drop "$_ro_ns" "$LEDGER" "$_ro_k"
  echo "own|restore|$_ro_ns|$_ro_k|restored"
}

_apply_one() {
  _ap_ns="$1" _ap_k="$2" _ap_v="$3"
  _denied "$_ap_ns" "$_ap_k" && { echo "own|apply|$_ap_ns|$_ap_k|refused_$(_denied_why "$_ap_ns" "$_ap_k")"; return 1; }
  _ap_now="$(_get "$_ap_ns" "$_ap_k")" || { echo "own|apply|$_ap_ns|$_ap_k|read_failed"; return 1; }
  _ap_row="$(_ledger_row "$_ap_ns" "$_ap_k")"
  if [ -z "$_ap_row" ]; then
    [ "$_ap_now" = "$_ap_v" ] && { echo "own|apply|$_ap_ns|$_ap_k|already"; return 0; }
    mkdir -p "$D" 2>/dev/null
    printf '%s|%s|%s|%s\n' "$_ap_ns" "$_ap_k" "$_ap_now" "$_ap_v" >> "$LEDGER" 2>/dev/null \
      || { echo "own|apply|$_ap_ns|$_ap_k|ledger_failed"; return 1; }
  else
    _ap_held="$(printf '%s' "$_ap_row" | cut -d'|' -f4-)"
    [ "$_ap_now" = "$_ap_v" ] && [ "$_ap_held" = "$_ap_v" ] && { echo "own|apply|$_ap_ns|$_ap_k|held"; return 0; }
    _ap_orig="$(printf '%s' "$_ap_row" | cut -d'|' -f3)"
    _drop "$_ap_ns" "$LEDGER" "$_ap_k"
    printf '%s|%s|%s|%s\n' "$_ap_ns" "$_ap_k" "$_ap_orig" "$_ap_v" >> "$LEDGER" 2>/dev/null
  fi
  if asb_set_put "$_ap_ns" "$_ap_k" "$_ap_v" >/dev/null 2>&1 && [ "$(_get "$_ap_ns" "$_ap_k")" = "$_ap_v" ]; then
    echo "own|apply|$_ap_ns|$_ap_k|applied"
    return 0
  fi
  _ap_orig="$(_ledger_row "$_ap_ns" "$_ap_k" | cut -d'|' -f3)"
  if [ "$_ap_orig" = null ]; then asb_set_del "$_ap_ns" "$_ap_k" >/dev/null 2>&1
  else asb_set_put "$_ap_ns" "$_ap_k" "$_ap_orig" >/dev/null 2>&1; fi
  _drop "$_ap_ns" "$LEDGER" "$_ap_k"
  echo "own|apply|$_ap_ns|$_ap_k|rejected"
  return 1
}

_apply_all() {
  _on || { echo 'own|apply|-|-|off'; return 0; }
  [ -f "$D/fuse" ] && { echo 'own|apply|-|-|fused'; return 0; }
  [ -s "$LIST" ] || return 0
  _aa_rc=0
  while IFS='|' read -r _aa_ns _aa_k _aa_v; do
    [ -n "$_aa_ns" ] || continue
    _apply_one "$_aa_ns" "$_aa_k" "$_aa_v" || _aa_rc=1
  done < "$LIST"
  return "$_aa_rc"
}

_restore_all() {
  [ -s "$LEDGER" ] || { echo 'own|restore|-|-|nothing_held'; [ "${1:-}" = fuse ] && rm -f "$D/on"; return 0; }
  _ra_rc=0
  cp -f "$LEDGER" "$LEDGER.walk" 2>/dev/null
  while IFS='|' read -r _ra_ns _ra_k _ra_rest; do
    [ -n "$_ra_ns" ] || continue
    _restore_one "$_ra_ns" "$_ra_k" || _ra_rc=1
  done < "$LEDGER.walk"
  rm -f "$LEDGER.walk" 2>/dev/null
  if [ "${1:-}" = fuse ]; then
    rm -f "$D/on" 2>/dev/null
    date +%s > "$D/fused_at" 2>/dev/null
  fi
  return "$_ra_rc"
}

_status() {
  _st_ok=0; asb_set_ok >/dev/null 2>&1 && _st_ok=1
  echo "own|state|$(_on && echo 1 || echo 0)|$( [ -f "$D/fuse" ] && echo 1 || echo 0)|$(cat "$D/fused_at" 2>/dev/null)|$_st_ok"
  [ -s "$LIST" ] || return 0
  while IFS='|' read -r _st_ns _st_k _st_v; do
    [ -n "$_st_ns" ] || continue
    _st_live=unknown; [ "$_st_ok" = 1 ] && _st_live="$(_get "$_st_ns" "$_st_k")"
    _st_held=0; [ -n "$(_ledger_row "$_st_ns" "$_st_k")" ] && _st_held=1
    printf 'own|row|%s|%s|%s|%s|%s\n' "$_st_ns" "$_st_k" "$_st_held" "$_st_v" "$_st_live"
  done < "$LIST"
}

_add() {
  _ad_ns="$1" _ad_k="$2" _ad_v="$3"
  _ns_ok "$_ad_ns" || { echo 'own|refused|bad_table'; return 1; }
  _key_ok "$_ad_k" || { echo 'own|refused|bad_key'; return 1; }
  _val_ok "$_ad_v" || { echo 'own|refused|bad_value'; return 1; }
  _denied "$_ad_ns" "$_ad_k" && { echo "own|refused|$(_denied_why "$_ad_ns" "$_ad_k")"; return 1; }
  mkdir -p "$D" 2>/dev/null
  _drop "$_ad_ns" "$LIST" "$_ad_k"
  _ad_n="$(grep -c '|' "$LIST" 2>/dev/null)"; case "$_ad_n" in ''|*[!0-9]*) _ad_n=0 ;; esac
  [ "$_ad_n" -lt "$MAX_ROWS" ] || { echo 'own|refused|list_full'; return 1; }
  printf '%s|%s|%s\n' "$_ad_ns" "$_ad_k" "$_ad_v" >> "$LIST" || { echo 'own|refused|write_failed'; return 1; }
  if _on && [ ! -f "$D/fuse" ]; then _apply_one "$_ad_ns" "$_ad_k" "$_ad_v"; else echo "own|added|$_ad_ns|$_ad_k"; fi
}

_remove() {
  _ns_ok "$1" && _key_ok "$2" || { echo 'own|refused|bad_key'; return 1; }
  _restore_one "$1" "$2"
  _rm_rc=$?
  [ -n "$(_ledger_row "$1" "$2")" ] && return 1
  _drop "$1" "$LIST" "$2"
  return "$_rm_rc"
}

# The catcher reads the three tables with `settings list`. A value with a "|" or a line break
# is skipped; long values are cut to 120 characters for the screen. Only on the phone.
_list_ns() {
  command settings list "$1" 2>/dev/null | awk -v ns="$1" '
    index($0, "=") > 1 { k = substr($0, 1, index($0, "=") - 1); v = substr($0, index($0, "=") + 1)
      if (k !~ /^[A-Za-z0-9_.-]+$/ || length(k) > 96 || v ~ /\|/) next
      if (length(v) > 120) v = substr(v, 1, 120) "..."
      print ns "|" k "|" v }'
}
_snap() {
  asb_set_ok >/dev/null 2>&1 || { echo 'own|snap|settings_unavailable'; return 1; }
  mkdir -p "$D" 2>/dev/null
  { _list_ns system; _list_ns secure; _list_ns global; } > "$SNAP.tmp" 2>/dev/null
  [ -s "$SNAP.tmp" ] || { rm -f "$SNAP.tmp"; echo 'own|snap|empty'; return 1; }
  mv -f "$SNAP.tmp" "$SNAP"
  echo "own|snap|$(wc -l < "$SNAP" | tr -d ' ')|$(date +%s)"
}
_diff() {
  [ -s "$SNAP" ] || { echo 'own|diff|no_snapshot'; return 1; }
  { _list_ns system; _list_ns secure; _list_ns global; } > "$D/now.tmp" 2>/dev/null
  awk -F'|' -v base="$ASB_BASELINE" '
    BEGIN { while ((getline l < base) > 0) { split(l, b, "|"); if (b[1] == "settings") m[b[2] "|" b[3]] = 1 } }
    FNR == NR { k = $1 "|" $2; old[k] = substr($0, length(k) + 2); next }
    { k = $1 "|" $2; v = substr($0, length(k) + 2); seen[k] = 1
      if (!(k in old)) out[++n] = k "|<none>|" v "|" (k in m ? 1 : 0)
      else if (old[k] != v) out[++n] = k "|" old[k] "|" v "|" (k in m ? 1 : 0) }
    END { for (k in old) if (!(k in seen)) out[++n] = k "|" old[k] "|<none>|" (k in m ? 1 : 0)
      for (i = 1; i <= n && i <= 50; i++) print "own|diff|" out[i]
      print "own|diffn|" n }' "$SNAP" "$D/now.tmp"
  rm -f "$D/now.tmp" 2>/dev/null
}

_probe() {
  command -v asb_set_ok >/dev/null 2>&1 || { echo 'absent|settings_helper_missing'; return 1; }
  asb_set_ok >/dev/null 2>&1 || { echo 'absent|settings_unavailable'; return 1; }
  command settings list global >/dev/null 2>&1 || { echo 'absent|no_settings_list'; return 1; }
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_probe.sh" spec 'setting:global:asb_own_tweak_probe:1'
}

case "${1:-status}" in
  probe) _probe ;;
  status) _status ;;
  add) _add "${2:-}" "${3:-}" "${4:-}" ;;
  remove) _remove "${2:-}" "${3:-}" ;;
  on)
    mkdir -p "$D" 2>/dev/null
    rm -f "$D/fuse" "$D/fused_at" "$D/boots" 2>/dev/null
    true > "$D/on"
    _apply_all ;;
  off) rm -f "$D/on" 2>/dev/null; _restore_all ;;
  apply) _apply_all ;;
  restore) _restore_all "${2:-}" ;;
  snap) _snap ;;
  diff) _diff ;;
  boot)
    if [ -f "$D/fuse" ] || [ -f "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ]; then
      if [ -s "$LEDGER" ] || [ -f "$D/fuse" ]; then mkdir -p "$D" 2>/dev/null; true > "$D/fuse"; _restore_all fuse; fi
    else
      _apply_all
    fi ;;
  fuse-count)
    [ -s "$LEDGER" ] || { rm -f "$D/boots" 2>/dev/null; exit 0; }
    _fc="$(cat "$D/boots" 2>/dev/null)"; case "$_fc" in ''|*[!0-9]*) _fc=0 ;; esac
    _fc=$((_fc + 1)); echo "$_fc" > "$D/boots" 2>/dev/null
    [ "$_fc" -ge 2 ] && true > "$D/fuse"
    exit 0 ;;
  booted) rm -f "$D/boots" 2>/dev/null; exit 0 ;;
  *) echo 'usage: asb_own_tweaks.sh probe|status|add|remove|on|off|apply|restore [fuse]|snap|diff|boot|fuse-count|booted' >&2; exit 2 ;;
esac
