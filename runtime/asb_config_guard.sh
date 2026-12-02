#!/system/bin/sh
# asb_config_guard.sh - keep the user's WebUI settings across updates (V66 test39).
#
# A field report: after an update every category setting was back at the shipped default
# (72 changed settings -> 0), while Smart learning, the power profile and the durable
# snapshot kept the user's state. Whatever reset governor.conf, the next update then
# "preserved" the defaults faithfully, because the installer migrates from the live module
# config first. Three guards, all of them local files under /data/adb/asb:
#
#   backup LABEL [FILE]   copy the live config before an update (newest 5 kept)
#   pick SRC SNAPSHOT     installer: print the migration source. SRC normally wins; the
#                         snapshot wins when SRC is (almost) all defaults and the snapshot
#                         still holds the user's choices - a reset nobody asked for
#   check                 boot: the same test for the live config; restores through the
#                         config writer (validated, atomic) and records what it did
#   restore               WebUI: restore the newest backup or the snapshot explicitly
#   mark-reset            WebUI "reset all": a deliberate reset is never undone
#   status                one key=value view for the WebUI and asbdiag
#
# "Differs from the default" is counted against governor.conf.shipped, over keys the shipped
# file has. Keys ASB sets by itself (Zygisk auto-config, device bounds) do not count, so the
# automatic Zygisk enable after a boot does not hide a reset.

MODDIR="${ASB_GUARD_MODDIR:-${MODDIR:-/data/adb/modules/AutoSystemBoost}}"
STATE_DIR="${ASB_GUARD_STATE_DIR:-/data/adb/asb}"
CONF="${ASB_GUARD_CONF:-$MODDIR/config/governor.conf}"
SHIPPED="${ASB_GUARD_SHIPPED:-$MODDIR/config/governor.conf.shipped}"
SNAPSHOT="${ASB_GUARD_SNAPSHOT:-$STATE_DIR/governor.conf.snapshot}"
BACKUPS="$STATE_DIR/config_backups"
RESET_MARK="$STATE_DIR/config_reset_by_user"
GUARD_STATE="$STATE_DIR/config_guard.state"
KEEP=5
# A config this close to the defaults, next to a source with this many more choices, is a reset.
NEAR_DEFAULT_MAX=2
MIN_GAIN=5
SKIP_KEYS=" zygisk_enabled zygisk_hints zygisk_launch zygisk_ledger zygisk_mode device_bounds_override "

_now() { date +%s 2>/dev/null || echo 0; }

# Lines "key=value" of FILE whose value differs from the shipped default (first occurrence wins,
# keys the shipped file does not have are ignored).
_diff_lines() {
  [ -f "$1" ] && [ -f "$SHIPPED" ] || return 0
  awk -v skip="$SKIP_KEYS" '
    function kv(l,   k) { if (l !~ /^[ \t]*[A-Za-z_][A-Za-z0-9_]*=/) return ""; k = l; sub(/^[ \t]*/, "", k); sub(/=.*/, "", k); return k }
    FNR == NR { k = kv($0); if (k != "" && !(k in d)) { v = $0; sub(/^[^=]*=/, "", v); gsub(/\r/, "", v); d[k] = v }; next }
    { k = kv($0); if (k == "" || (k in seen)) next; seen[k] = 1
      if (!(k in d) || index(skip, " " k " ")) next
      v = $0; sub(/^[^=]*=/, "", v); gsub(/\r/, "", v)
      if (v != d[k]) print k "=" v }
  ' "$SHIPPED" "$1" 2>/dev/null
}
_diff_count() { _diff_lines "$1" | awk 'END { print NR + 0 }'; }

_newest_backup() {
  _nb=""
  for _b in "$BACKUPS"/governor.*.conf; do [ -f "$_b" ] && _nb="$_b"; done
  # Names carry a zero-padded epoch, so the glob order is the time order.
  [ -n "$_nb" ] && echo "$_nb"
}

_mtime() { stat -c %Y "$1" 2>/dev/null || echo 0; }

# The best source to restore from: the snapshot, else the newest backup newer than a
# deliberate reset. Prints "path count" or nothing.
_best_source() {
  _cur_n="$1"
  _bs=""; _bs_n=0
  for _cand in "$SNAPSHOT" "$(_newest_backup)"; do
    [ -n "$_cand" ] && [ -f "$_cand" ] || continue
    if [ -f "$RESET_MARK" ] && [ "$(_mtime "$RESET_MARK")" -ge "$(_mtime "$_cand")" ]; then continue; fi
    _cn="$(_diff_count "$_cand")"
    if [ "$_cn" -gt "$_bs_n" ] 2>/dev/null; then _bs="$_cand"; _bs_n="$_cn"; fi
  done
  [ -n "$_bs" ] && [ "$_bs_n" -ge $((_cur_n + MIN_GAIN)) ] && echo "$_bs $_bs_n"
}

_state() {
  mkdir -p "$STATE_DIR" 2>/dev/null
  { echo "ts=$(_now)"; for _kv in "$@"; do echo "$_kv"; done; } > "$GUARD_STATE.tmp.$$" 2>/dev/null \
    && mv -f "$GUARD_STATE.tmp.$$" "$GUARD_STATE" 2>/dev/null
  rm -f "$GUARD_STATE.tmp.$$" 2>/dev/null
}

guard_backup() {
  _label="$(printf '%s' "${1:-manual}" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-40)"
  _src="${2:-$CONF}"
  [ -f "$_src" ] || { echo "backup=none"; return 0; }
  # A config at the defaults is not worth a slot: it would push out a real one.
  _bn="$(_diff_count "$_src")"
  [ "$_bn" -gt "$NEAR_DEFAULT_MAX" ] 2>/dev/null || { echo "backup=skipped_defaults"; return 0; }
  mkdir -p "$BACKUPS" 2>/dev/null && chmod 700 "$BACKUPS" 2>/dev/null
  _dst="$BACKUPS/governor.$(printf '%012d' "$(_now)").$_label.conf"
  cp -f "$_src" "$_dst" 2>/dev/null && chmod 600 "$_dst" 2>/dev/null || { echo "backup=failed"; return 0; }
  _all="$(ls "$BACKUPS"/governor.*.conf 2>/dev/null | wc -l | tr -d ' ')"
  if [ "${_all:-0}" -gt "$KEEP" ] 2>/dev/null; then
    ls "$BACKUPS"/governor.*.conf 2>/dev/null | head -n $((_all - KEEP)) | while IFS= read -r _old; do rm -f "$_old"; done
  fi
  echo "backup=$_dst changed=$_bn"
}

guard_pick() {
  _ps="$1"; _psn="$2"
  if [ -z "$_ps" ] || [ ! -f "$_ps" ]; then echo "$_ps"; return 0; fi
  _pn="$(_diff_count "$_ps")"
  if [ "$_pn" -le "$NEAR_DEFAULT_MAX" ] 2>/dev/null && [ -n "$_psn" ] && [ -f "$_psn" ]; then
    SNAPSHOT="$_psn"
    _pb="$(_best_source "$_pn")"
    if [ -n "$_pb" ]; then echo "${_pb%% *}"; return 0; fi
  fi
  echo "$_ps"
}

_restore_from() {
  _rf="$1"; _rf_why="$2"
  _pairs="$(_diff_lines "$_rf")"
  [ -n "$_pairs" ] || { echo "restored=0"; return 1; }
  set --
  while IFS= read -r _l; do
    [ -n "$_l" ] || continue
    _k="${_l%%=*}"
    # Only keys whose live value differs: the writer then touches nothing else.
    _lv="$(sed -n "s/^[[:space:]]*$_k=//p" "$CONF" 2>/dev/null | head -n 1 | tr -d '\r')"
    [ "$_lv" = "${_l#*=}" ] && continue
    set -- "$@" "$_k" "${_l#*=}"
  done <<EOF
$_pairs
EOF
  _rn=$(($# / 2))
  [ "$_rn" -gt 0 ] || { echo "restored=0"; return 1; }
  if MODDIR="$MODDIR" ASB_CONFIG_STATE="$STATE_DIR" ASB_TXN_KEY=config_guard_restore \
       sh "$MODDIR/runtime/asb_config_safe.sh" set-many --snapshot "$SNAPSHOT" "$@" >/dev/null 2>&1; then
    _state "action=restored" "count=$_rn" "source=$_rf" "why=$_rf_why"
    echo "restored=$_rn source=$_rf"
    return 0
  fi
  _state "action=restore_failed" "count=$_rn" "source=$_rf" "why=$_rf_why"
  echo "restored=failed"
  return 1
}

guard_check() {
  [ -f "$CONF" ] && [ -f "$SHIPPED" ] || return 0
  _cn="$(_diff_count "$CONF")"
  [ "$_cn" -le "$NEAR_DEFAULT_MAX" ] 2>/dev/null || { echo "check=ok changed=$_cn"; return 0; }
  _cb="$(_best_source "$_cn")"
  [ -n "$_cb" ] || { echo "check=ok changed=$_cn"; return 0; }
  _restore_from "${_cb%% *}" "config_at_defaults"
}

guard_restore() {
  _cn="$(_diff_count "$CONF")"
  _best=""; _best_n=0
  for _cand in "$(_newest_backup)" "$SNAPSHOT"; do
    [ -n "$_cand" ] && [ -f "$_cand" ] || continue
    _n="$(_diff_count "$_cand")"
    if [ "$_n" -gt "$_best_n" ] 2>/dev/null; then _best="$_cand"; _best_n="$_n"; fi
  done
  [ -n "$_best" ] || { echo "restored=0 reason=no_backup"; return 1; }
  rm -f "$RESET_MARK" 2>/dev/null
  _restore_from "$_best" "user_restore"
}

guard_status() {
  echo "current_changed=$(_diff_count "$CONF")"
  echo "snapshot_changed=$(_diff_count "$SNAPSHOT")"
  _nb="$(_newest_backup)"
  echo "backup_changed=$([ -n "$_nb" ] && _diff_count "$_nb" || echo 0)"
  echo "backup_ts=$([ -n "$_nb" ] && _mtime "$_nb" || echo 0)"
  echo "backups=$(ls "$BACKUPS"/governor.*.conf 2>/dev/null | wc -l | tr -d ' ')"
  if [ -f "$GUARD_STATE" ]; then sed 's/^/last_/' "$GUARD_STATE" 2>/dev/null; fi
}

case "${1:-}" in
  backup)     guard_backup "${2:-}" "${3:-}" ;;
  pick)       guard_pick "${2:-}" "${3:-}" ;;
  check)      guard_check ;;
  restore)    guard_restore || exit 1 ;;
  mark-reset) mkdir -p "$STATE_DIR" 2>/dev/null; date +%s > "$RESET_MARK" 2>/dev/null; echo "marked=1" ;;
  status)     guard_status ;;
  *) echo "usage: $0 backup LABEL [FILE] | pick SRC SNAPSHOT | check | restore | mark-reset | status" >&2; exit 2 ;;
esac
exit 0
