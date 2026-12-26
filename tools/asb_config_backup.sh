#!/system/bin/sh
# asb_config_backup.sh — named, validated ASB settings profiles.
# Profiles contain explicit user settings plus an optional, separately checksummed Smart-learning
# payload. Device bounds, topology, runtime state and thermal constants are never copied.
set -eu

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
WRITER="$MODDIR/runtime/asb_config_safe.sh"
STATE="${ASB_CONFIG_STATE:-/data/adb/asb}"
# Tests may point learner state elsewhere; devices use the same durable ASB state directory.
SMART_STATE="${ASB_SMART_STATE:-$STATE}"
# The compact Smart model lives under SMART_STATE, while governor session outcomes and
# aggregate learned stats have their own durable destinations.
RUNTIME_STATE="${ASB_RUNTIME_STATE:-$MODDIR/runtime}"
PROFILES="$STATE/config_profiles"
SNAPSHOT="$STATE/governor.conf.snapshot"
# External copies are a convenience for user backup/sharing. Downloads/Documents keep their
# fixed ASB-Profiles subfolder; any other folder goes through export-path/import-path, which
# validate the path first (see _path_ok). The canonical restore source remains the
# checksum-protected ASB profile store above.
EXPORT_ROOT="${ASB_PROFILE_EXPORT_ROOT:-/sdcard}"

hash_file() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; return; fi
  if command -v toybox >/dev/null 2>&1; then toybox sha256sum "$1" 2>/dev/null | awk '{print $1}'; return; fi
  echo unavailable
}
_now() { date +%s 2>/dev/null || echo 0; }
_profile_ok() { case "${1:-}" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac; [ "${#1}" -le 32 ] 2>/dev/null; }
_key_ok() { case "${1:-}" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac; }
_profile_file() { printf '%s/%s.conf' "$PROFILES" "$1"; }
_profile_sha() { printf '%s/%s.conf.sha256' "$PROFILES" "$1"; }
_prepare_dir() { mkdir -p "$PROFILES" 2>/dev/null || { echo 'cannot create profile store' >&2; exit 1; }; }
_smart_dir() { printf '%s/%s.smart' "$PROFILES" "$1"; }
_smart_sum() { printf '%s/%s.smart.sha256' "$PROFILES" "$1"; }
# Bucket/appheat/window files are the compact Smart model. Session history and persistent
# stats are also bounded startup policy inputs: the governor reads them after boot for battery
# feedback. Keep their portable names flat, but restore each file to its canonical directory.
_smart_file_ok() { case "${1:-}" in buckets.bin|buckets.bin.bak|smart_appheat.bin|night_window.conf|smart_mode_enabled|smart_prev_profile|session_history.jsonl|session_stats.json|pstats_battery.json|pstats_balanced.json|pstats_performance.json) return 0 ;; *) return 1 ;; esac; }
_smart_source() {
  case "${1:-}" in
    session_stats.json|pstats_battery.json|pstats_balanced.json|pstats_performance.json) printf '%s/%s' "$RUNTIME_STATE" "$1" ;;
    *) printf '%s/%s' "$SMART_STATE" "$1" ;;
  esac
}
_smart_target() { _smart_source "$1"; }
_smart_max_bytes() { case "${1:-}" in session_history.jsonl) printf '%s' 5242880 ;; *) printf '%s' 1048576 ;; esac; }
_smart_prop() { getprop "$1" 2>/dev/null | tr -d '\r\n'; }
_smart_size() { wc -c < "$1" 2>/dev/null | tr -d ' '; }

# The sidecar carries the complete portable learning state. History is bounded to 5 MiB by
# the governor and is included because startup battery feedback reads it; it remains optional
# so existing profiles and users with no history restore normally.
smart_save() {
  _name="$1"; _dir="$(_smart_dir "$_name")"; _sum="$(_smart_sum "$_name")"
  rm -rf "$_dir"; rm -f "$_sum"
  _tmp="$_dir.tmp.$$"; mkdir -p "$_tmp" 2>/dev/null || { echo 'smart_learning=unavailable'; return 0; }
  _n=0; _total=0
  {
    echo '# ASB_SMART_PROFILE_SCHEMA=3'
    echo "# created_at=$(_now)"
    echo "# board=$(_smart_prop ro.board.platform)"
    echo "# device=$(_smart_prop ro.product.device)"
    for _f in buckets.bin buckets.bin.bak smart_appheat.bin night_window.conf smart_mode_enabled smart_prev_profile session_history.jsonl session_stats.json pstats_battery.json pstats_balanced.json pstats_performance.json; do
      _src="$(_smart_source "$_f")"; [ -s "$_src" ] || continue
      _bytes="$(_smart_size "$_src")"; case "$_bytes" in ''|*[!0-9]*) continue ;; esac
      [ "$_bytes" -le "$(_smart_max_bytes "$_f")" ] 2>/dev/null || continue
      cp -f "$_src" "$_tmp/$_f" 2>/dev/null || continue
      _hash="$(hash_file "$_tmp/$_f")"; [ -n "$_hash" ] && [ "$_hash" != unavailable ] || { rm -f "$_tmp/$_f"; continue; }
      printf '%s|%s|%s\n' "$_f" "$_bytes" "$_hash"; _n=$((_n + 1)); _total=$((_total + _bytes))
    done
  } > "$_tmp/manifest"
  if [ "$_n" -eq 0 ]; then rm -rf "$_tmp"; echo 'smart_learning=empty'; return 0; fi
  hash_file "$_tmp/manifest" > "$_tmp/manifest.sha256" || { rm -rf "$_tmp"; echo 'smart_learning=unavailable'; return 0; }
  mv -f "$_tmp" "$_dir" && hash_file "$_dir/manifest" > "$_sum.tmp.$$" && mv -f "$_sum.tmp.$$" "$_sum" || { rm -rf "$_dir"; echo 'smart_learning=unavailable'; return 0; }
  echo "smart_learning=saved"
  echo "smart_learning_files=$_n"
  echo "smart_learning_bytes=$_total"
}

# Is there any Smart learning on this phone to save? (fix134: the save dialog offers the
# choice only then.) Prints smart_learning=available|empty and the file count.
smart_available() {
  _sa_n=0
  for _f in buckets.bin buckets.bin.bak smart_appheat.bin night_window.conf session_history.jsonl session_stats.json pstats_battery.json pstats_balanced.json pstats_performance.json; do
    [ -s "$(_smart_source "$_f")" ] && _sa_n=$((_sa_n + 1))
  done
  if [ "$_sa_n" -gt 0 ]; then echo 'smart_learning=available'; else echo 'smart_learning=empty'; fi
  echo "smart_learning_files=$_sa_n"
}

# Return saved, empty, invalid or incompatible. An invalid sidecar never invalidates the
# settings profile: restore may still safely apply the separately checksummed settings.
smart_status_dir() {
  _dir="$1"; [ -d "$_dir" ] || { echo empty; return 0; }
  _manifest="$_dir/manifest"; _msum="$_dir/manifest.sha256"
  [ -r "$_manifest" ] && [ -r "$_msum" ] || { echo invalid; return 0; }
  _expect="$(cat "$_msum" 2>/dev/null | tr -d ' \r\n')"; _actual="$(hash_file "$_manifest")"
  [ -n "$_expect" ] && [ "$_expect" = "$_actual" ] || { echo invalid; return 0; }
  _schema="$(grep '^# ASB_SMART_PROFILE_SCHEMA=' "$_manifest" 2>/dev/null | head -1)"
  case "$_schema" in '# ASB_SMART_PROFILE_SCHEMA=1'|'# ASB_SMART_PROFILE_SCHEMA=2'|'# ASB_SMART_PROFILE_SCHEMA=3') : ;; *) echo invalid; return 0 ;; esac
  _board_saved="$(grep '^# board=' "$_manifest" 2>/dev/null | head -1 | cut -d= -f2-)"; _board_now="$(_smart_prop ro.board.platform)"
  [ -z "$_board_saved" ] || [ -z "$_board_now" ] || [ "$_board_saved" = "$_board_now" ] || { echo incompatible; return 0; }
  _seen=' '
  while IFS='|' read -r _f _bytes _hash; do
    case "$_f" in ''|'#'*) continue ;; esac
    _smart_file_ok "$_f" || { echo invalid; return 0; }
    case "$_seen" in
      *" $_f "*) echo invalid; return 0 ;;
      *) _seen="$_seen$_f " ;;
    esac
    case "$_bytes:$_hash" in *[!0-9a-fA-F:]*|:*|*::*) echo invalid; return 0 ;; esac
    [ "$_bytes" -gt 0 ] 2>/dev/null && [ "$_bytes" -le "$(_smart_max_bytes "$_f")" ] 2>/dev/null || { echo invalid; return 0; }
    [ -r "$_dir/$_f" ] && [ "$(_smart_size "$_dir/$_f")" = "$_bytes" ] && [ "$(hash_file "$_dir/$_f")" = "$_hash" ] || { echo invalid; return 0; }
  done < "$_manifest"
  case "$_seen" in ' ') echo empty ;; *) echo saved ;; esac
}
smart_status() {
  _name="$1"; _dir="$(_smart_dir "$_name")"; _sum="$(_smart_sum "$_name")"
  [ -d "$_dir" ] || { echo empty; return 0; }
  _expect="$(cat "$_sum" 2>/dev/null | tr -d ' \r\n')"; _actual="$(hash_file "$_dir/manifest")"
  [ -n "$_expect" ] && [ "$_expect" = "$_actual" ] || { echo invalid; return 0; }
  smart_status_dir "$_dir"
}
smart_restore() {
  _name="$1"; _src="$(_smart_dir "$_name")"; _status="$(smart_status "$_name")"
  case "$_status" in empty) echo 'smart_learning=none'; return 0 ;; incompatible) echo 'smart_learning=skipped_incompatible_device'; return 0 ;; invalid) echo 'smart_learning=skipped_invalid'; return 0 ;; esac
  mkdir -p "$SMART_STATE" "$RUNTIME_STATE" 2>/dev/null || { echo 'smart_learning=restore_failed'; return 1; }

  # Do not trust a previous validation across a series of copies. Build a private stage and
  # re-check every declared byte count and SHA before touching the live learner state.
  _stage="$SMART_STATE/.smart_restore.stage.$$"; _rollback="$SMART_STATE/.smart_restore.rollback.$$"
  rm -rf "$_stage" "$_rollback"; mkdir -p "$_stage" "$_rollback" 2>/dev/null || { rm -rf "$_stage" "$_rollback"; echo 'smart_learning=restore_failed'; return 1; }
  _n=0; _total=0
  while IFS='|' read -r _f _bytes _hash; do
    case "$_f" in ''|'#'*) continue ;; esac
    cp -f "$_src/$_f" "$_stage/$_f" 2>/dev/null || { rm -rf "$_stage" "$_rollback"; echo 'smart_learning=restore_failed'; return 1; }
    [ "$(_smart_size "$_stage/$_f")" = "$_bytes" ] && [ "$(hash_file "$_stage/$_f")" = "$_hash" ] || { rm -rf "$_stage" "$_rollback"; echo 'smart_learning=restore_failed'; return 1; }
    _n=$((_n + 1)); _total=$((_total + _bytes))
  done < "$_src/manifest"
  [ "$_n" -gt 0 ] 2>/dev/null || { rm -rf "$_stage" "$_rollback"; echo 'smart_learning=restore_failed'; return 1; }

  _was=0
  if [ "${ASB_SMART_RESTORE_SKIP_DAEMON:-0}" != 1 ] && pgrep -f '/bin/asb$' >/dev/null 2>&1; then
    _was=1; pkill -f '/bin/asb$' 2>/dev/null || true; sleep 1
  fi
  # Snapshot only declared targets. The marker distinguishes an intentionally absent old file
  # from a zero-byte file, so any failed partial commit can be restored precisely.
  _ok=1
  while IFS='|' read -r _f _bytes _hash; do
    case "$_f" in ''|'#'*) continue ;; esac
    _target="$(_smart_target "$_f")"
    if [ -e "$_target" ]; then cp -pf "$_target" "$_rollback/$_f" 2>/dev/null || _ok=0
    else true > "$_rollback/$_f.absent" 2>/dev/null || _ok=0
    fi
  done < "$_src/manifest"
  if [ "$_ok" = 1 ]; then
    while IFS='|' read -r _f _bytes _hash; do
      case "$_f" in ''|'#'*) continue ;; esac
      _target="$(_smart_target "$_f")"
      cp -f "$_stage/$_f" "$_target.restore.$$" 2>/dev/null && mv -f "$_target.restore.$$" "$_target" || { _ok=0; break; }
    done < "$_src/manifest"
  fi
  if [ "$_ok" != 1 ]; then
    while IFS='|' read -r _f _bytes _hash; do
      case "$_f" in ''|'#'*) continue ;; esac
      _target="$(_smart_target "$_f")"
      if [ -e "$_rollback/$_f.absent" ]; then rm -f "$_target"
      elif [ -e "$_rollback/$_f" ]; then cp -pf "$_rollback/$_f" "$_target" 2>/dev/null || true
      fi
    done < "$_src/manifest"
    rm -rf "$_stage" "$_rollback"
    if [ "$_was" = 1 ] && [ -x "$MODDIR/bin/asb" ]; then "$MODDIR/bin/asb" >/dev/null 2>&1 & fi
    echo 'smart_learning=restore_failed_rolled_back'; return 1
  fi
  rm -rf "$_stage" "$_rollback"
  if [ "$_was" = 1 ] && [ -x "$MODDIR/bin/asb" ]; then "$MODDIR/bin/asb" >/dev/null 2>&1 & fi
  echo 'smart_learning=restored'
  echo "smart_learning_files=$_n"
  echo "smart_learning_bytes=$_total"
}

write_profile() {
  _name="$1" _replace="$2"; shift 2
  # fix134: --no-smart saves the settings without the Smart learning (a configuration to
  # share with another phone, or to start learning fresh). Default: learning included.
  _with_smart=1
  if [ "${1:-}" = "--no-smart" ]; then _with_smart=0; shift; fi
  _profile_ok "$_name" || { echo 'invalid profile name: use 1..32 letters, digits, _ or -' >&2; exit 2; }
  [ "$#" -gt 0 ] || { echo 'profile needs allowed keys' >&2; exit 2; }
  [ -r "$CONF" ] || { echo "config unavailable: $CONF" >&2; exit 1; }
  _prepare_dir
  _out="$(_profile_file "$_name")"; _sum="$(_profile_sha "$_name")"
  [ "$_replace" = 1 ] || [ ! -e "$_out" ] || { echo 'profile already exists' >&2; exit 3; }
  _tmp="$_out.tmp.$$"
  {
    echo '# ASB_PROFILE_SCHEMA=1'
    echo "# created_at=$(_now)"
    echo "# module_version=$(grep '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)"
    echo "# device=$(getprop ro.product.model 2>/dev/null) / $(getprop ro.board.platform 2>/dev/null)"
    for _key in "$@"; do
      _key_ok "$_key" || { rm -f "$_tmp"; echo 'invalid allowed key' >&2; exit 2; }
      _val="$(awk -F= -v k="$_key" '$1 ~ "^[[:space:]]*" k "[[:space:]]*$" {v=$2; sub(/#.*/,"",v); gsub(/[[:space:]]/,"",v); print v; exit}' "$CONF")"
      [ -n "$_val" ] && printf '%s=%s\n' "$_key" "$_val"
    done
  } > "$_tmp"
  # "|| true": grep -c prints its own 0 when it fails, so an "|| echo 0" printed two lines.
  _count="$(grep -c '^[A-Za-z0-9_]*=' "$_tmp" 2>/dev/null || true)"
  [ "$_count" -gt 0 ] 2>/dev/null || { rm -f "$_tmp"; echo 'profile contains no current user settings' >&2; exit 1; }
  mv -f "$_tmp" "$_out"
  hash_file "$_out" > "$_sum.tmp.$$" && mv -f "$_sum.tmp.$$" "$_sum"
  if [ "$_with_smart" = 1 ]; then
    _smart="$(smart_save "$_name")"
  else
    # A replaced profile must not keep the learning of its previous version.
    rm -rf "$(_smart_dir "$_name")"; rm -f "$(_smart_sum "$_name")"
    _smart='smart_learning=skipped_by_choice'
  fi
  echo "profile=$_name"
  echo "keys=$_count"
  echo "checksum=$(cat "$_sum" 2>/dev/null || true)"
  echo "$_smart"
}

verify_profile() {
  _name="$1"; _profile_ok "$_name" || { echo 'invalid profile name' >&2; exit 2; }
  _in="$(_profile_file "$_name")"; _sum="$(_profile_sha "$_name")"
  [ -r "$_in" ] || { echo 'profile not found' >&2; exit 1; }
  _expect="$(cat "$_sum" 2>/dev/null | tr -d ' \r\n')"; _actual="$(hash_file "$_in")"
  [ -n "$_expect" ] && [ "$_expect" != unavailable ] && [ "$_expect" = "$_actual" ] || {
    echo 'profile checksum mismatch or absent' >&2; exit 1;
  }
  printf '%s' "$_in"
}

preview_file() {
  _in="$1"; shift
  [ -r "$CONF" ] || { echo "config unavailable: $CONF" >&2; exit 1; }
  [ -r "$_in" ] || { echo 'profile unreadable' >&2; exit 1; }
  _tmpdir="${TMPDIR:-/data/local/tmp}"; [ -d "$_tmpdir" ] || _tmpdir="/tmp"
  _candidate="$_tmpdir/asb_profile_preview.$$.conf"; cp "$CONF" "$_candidate"
  _allowed=" $* "
  while IFS= read -r _line || [ -n "$_line" ]; do
    _line="$(printf '%s' "$_line" | tr -d '\r')"
    case "$_line" in ''|'#'*) continue ;; esac
    case "$_line" in *=*) ;; *) rm -f "$_candidate"; echo 'invalid profile line' >&2; exit 1 ;; esac
    _key="${_line%%=*}"; _val="${_line#*=}"
    case "$_allowed" in *" $_key "*) ;; *) continue ;; esac
    _key_ok "$_key" || { rm -f "$_candidate"; echo 'invalid profile key' >&2; exit 1; }
    awk -v k="$_key" -v v="$_val" '
      { p=index($0,"="); key=substr($0,1,p-1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key); if (p && key==k) {print k "=" v; next} print }
    ' "$_candidate" > "$_candidate.next"
    mv -f "$_candidate.next" "$_candidate"
  done < "$_in"
  sh "$WRITER" validate "$_candidate"
  echo '--- preview diff ---'; diff -u "$CONF" "$_candidate" || true
  rm -f "$_candidate"
}

list_profiles() {
  _prepare_dir; _found=0
  for _f in "$PROFILES"/*.conf; do
    [ -f "$_f" ] || continue
    _name="${_f##*/}"; _name="${_name%.conf}"
    _created="$(grep '^# created_at=' "$_f" 2>/dev/null | head -1 | cut -d= -f2)"
    _count="$(grep -c '^[A-Za-z0-9_]*=' "$_f" 2>/dev/null || true)"
    _expected="$(cat "$(_profile_sha "$_name")" 2>/dev/null | tr -d ' \r\n')"; _actual="$(hash_file "$_f")"
    _status=ok; [ -n "$_expected" ] && [ "$_expected" = "$_actual" ] || _status=checksum_bad
    _smart="$(smart_status "$_name")"
    printf '%s|%s|%s|%s|%s\n' "$_name" "${_created:-0}" "$_count" "$_status" "$_smart"; _found=1
  done
  [ "$_found" = 1 ] || true
}

restore_profile() {
  _name="$1"; shift; _restore_smart=1
  if [ "${1:-}" = "--no-smart" ]; then _restore_smart=0; shift; fi
  [ "$#" -gt 0 ] || { echo 'restore needs allowed keys' >&2; exit 2; }
  _in="$(verify_profile "$_name")"
  # What changed, for the WebUI's outcome panel (fix142): the config before the import and
  # after it, key by key. Best effort - no copy, no figure.
  _rb_tmp="${TMPDIR:-/data/local/tmp}"; [ -d "$_rb_tmp" ] || _rb_tmp=/tmp
  _rb_before="$_rb_tmp/asb_restore_before.$$"
  cp "$CONF" "$_rb_before" 2>/dev/null || _rb_before=""
  sh "$WRITER" import "$_in" "$SNAPSHOT" "$@" || { [ -n "$_rb_before" ] && rm -f "$_rb_before"; echo 'profile_restore_failed' >&2; return 1; }
  echo "restored=$_name"
  echo "keys=$(grep -c '^[A-Za-z0-9_]*=' "$_in" 2>/dev/null || true)"
  if [ -n "$_rb_before" ]; then
    echo "changed=$(awk '
      function kv(line,  p, k) { p = index(line, "="); if (!p) return ""; k = substr(line, 1, p - 1); gsub(/[[:space:]]/, "", k); return k }
      function val(line,  v) { v = substr(line, index(line, "=") + 1); sub(/#.*/, "", v); gsub(/[[:space:]]/, "", v); return v }
      /^[[:space:]]*#/ { next }
      NR == FNR { k = kv($0); if (k != "") b[k] = val($0); next }
      { k = kv($0); if (k != "" && (!(k in b) || b[k] != val($0))) c++ }
      END { print c + 0 }' "$_rb_before" "$CONF" 2>/dev/null)"
    rm -f "$_rb_before"
  fi
  if [ "$_restore_smart" = 1 ]; then smart_restore "$_name"; else echo "smart_learning=kept_by_choice"; fi
}
delete_profile() {
  _name="$1"; _profile_ok "$_name" || { echo 'invalid profile name' >&2; exit 2; }
  _prepare_dir; _in="$(_profile_file "$_name")"; [ -f "$_in" ] || { echo 'profile not found' >&2; exit 1; }
  rm -f "$_in" "$(_profile_sha "$_name")" "$(_smart_sum "$_name")"; rm -rf "$(_smart_dir "$_name")"; echo "deleted=$_name"
}

_external_base() {
  case "${1:-}" in
    downloads) printf '%s/Download' "$EXPORT_ROOT" ;;
    documents) printf '%s/Documents' "$EXPORT_ROOT" ;;
    *) return 1 ;;
  esac
}
_export_dir() {
  _base="$(_external_base "$1")" || return 1
  printf '%s/ASB-Profiles' "$_base"
}
# V63 and early V64 builds wrote one unchecksummed whole-config file directly to Documents.
# The manager cannot safely enumerate arbitrary .conf files, but it can adopt this exact,
# known legacy filename after checking its ASB schema header and bounding its size. The source
# file is only copied; it is never deleted or modified.
_migrate_legacy_external() {
  _legacy_where="$1"; _legacy_base="$(_external_base "$_legacy_where")" || return 0
  _legacy_src="$_legacy_base/asb_settings_backup.conf"; _legacy_name="asb-settings-backup"
  [ -r "$_legacy_src" ] || return 0
  _legacy_bytes="$(_smart_size "$_legacy_src")"; case "$_legacy_bytes" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_legacy_bytes" -gt 0 ] 2>/dev/null && [ "$_legacy_bytes" -le 1048576 ] 2>/dev/null || return 0
  _legacy_header="$(head -n 1 "$_legacy_src" 2>/dev/null | tr -d '\r')"
  case "$_legacy_header" in '# ASB_BACKUP_SCHEMA=1'|'# ASB_BACKUP_SCHEMA=2') : ;; *) return 0 ;; esac
  _legacy_dir="$(_export_dir "$_legacy_where")" || return 0
  [ -r "$_legacy_dir/$_legacy_name.conf" ] && [ -r "$_legacy_dir/$_legacy_name.conf.sha256" ] && return 0
  mkdir -p "$_legacy_dir" 2>/dev/null || return 0
  _legacy_tmp="$_legacy_dir/.$_legacy_name.conf.migrate.$$"
  cp -f "$_legacy_src" "$_legacy_tmp" 2>/dev/null || { rm -f "$_legacy_tmp"; return 0; }
  _legacy_hash="$(hash_file "$_legacy_tmp")"; [ -n "$_legacy_hash" ] && [ "$_legacy_hash" != unavailable ] || { rm -f "$_legacy_tmp"; return 0; }
  mv -f "$_legacy_tmp" "$_legacy_dir/$_legacy_name.conf" 2>/dev/null || { rm -f "$_legacy_tmp"; return 0; }
  printf '%s\n' "$_legacy_hash" > "$_legacy_dir/$_legacy_name.conf.sha256"
}
export_profile() {
  _name="$1" _where="$2"; _profile_ok "$_name" || { echo 'invalid profile name' >&2; exit 2; }
  _in="$(verify_profile "$_name")"; _dir="$(_export_dir "$_where")" || { echo 'invalid export location' >&2; exit 2; }
  mkdir -p "$_dir" 2>/dev/null || { echo 'cannot create export directory' >&2; exit 1; }
  cp -f "$_in" "$_dir/$_name.conf" && cp -f "$(_profile_sha "$_name")" "$_dir/$_name.conf.sha256" || {
    echo 'cannot export profile' >&2; exit 1;
  }
  _smart="$(smart_status "$_name")"
  if [ "$_smart" = saved ]; then
    _stage="$_dir/.$_name.smart.export.$$"; rm -rf "$_stage"
    cp -R "$(_smart_dir "$_name")" "$_stage" 2>/dev/null && [ "$(smart_status_dir "$_stage")" = saved ] || {
      rm -rf "$_stage"; echo 'cannot export Smart learning' >&2; exit 1;
    }
    rm -rf "$_dir/$_name.smart"; mv -f "$_stage" "$_dir/$_name.smart" || { rm -rf "$_stage"; echo 'cannot export Smart learning' >&2; exit 1; }
  else
    rm -rf "$_dir/$_name.smart"
  fi
  chmod 0644 "$_dir/$_name.conf" "$_dir/$_name.conf.sha256" 2>/dev/null || true
  echo "exported=$_dir/$_name.conf"
  echo "smart_learning=$_smart"
}
# Arbitrary-folder export/import for the WebUI file browser.
#
# The browser lets a user save to, or open from, any folder they can navigate to - the same
# freedom a file manager gives - so the path itself is now an input and is validated here:
# absolute, no ".." or "." segments, no control characters, and never inside pseudo or system
# filesystems where a write could not be a user backup (/proc, /sys, /dev, the system and
# vendor partitions, the root itself). The payload format is unchanged: NAME.conf, its
# NAME.conf.sha256 and the optional NAME.smart learning folder, all checksum-verified.
_path_ok() {
  _po="${1:-}"
  case "$_po" in /*) : ;; *) return 1 ;; esac
  # A literal newline: $(printf '\n') would be stripped to an empty string by the command
  # substitution, and "**" then matches every path.
  _nl='
'
  case "$_po" in *"$_nl"*|*"$(printf '\t')"*) return 1 ;; esac
  case "/$_po/" in */../*|*/./*) return 1 ;; esac
  case "$_po" in
    /|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/system|/system/*|/system_ext|/system_ext/*|\
    /vendor|/vendor/*|/product|/product/*|/odm|/odm/*|/apex|/apex/*|/linkerconfig|/linkerconfig/*|\
    /config|/config/*|/acct|/acct/*) return 1 ;;
  esac
  return 0
}
# ---- One file per saved configuration (fix125) ----------------------------------------
#
# A copy in a folder used to be NAME.conf, NAME.conf.sha256 and a NAME.smart folder with a
# manifest, its checksum and up to eleven learning files - fourteen entries for one saved
# configuration, any of which a file manager, a cloud sync or a messenger could drop on the
# way. Now it is one file, NAME.asb: a tar archive (gzip-compressed where tar can) holding
# exactly those pieces, unchanged. Nothing about the checks is new: on import the archive is
# listed first and refused if it holds anything but those names for one profile, unpacked
# into a private folder, refused if it contains a link, and then goes through the same
# checksum and manifest verification as before. Old multi-file copies still import.
BUNDLE_MAX_BYTES=33554432
_bundle_have_tar() { command -v tar >/dev/null 2>&1; }
_bundle_gz() { [ "$(head -c 2 "$1" 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n')" = 1f8b ]; }
_bundle_list() { if _bundle_gz "$1"; then tar -tzf "$1"; else tar -tf "$1"; fi; }
_bundle_extract() { if _bundle_gz "$1"; then tar -xzf "$1" -C "$2"; else tar -xf "$1" -C "$2"; fi; }
# Write profile NAME (internal store) to FILE as one archive.
_bundle_write() {
  _bn="$1" _bout="$2"
  _bin="$(verify_profile "$_bn")"
  _bstage="$PROFILES/.bundle.$_bn.$$"; rm -rf "$_bstage"
  mkdir -p "$_bstage" 2>/dev/null || { echo 'cannot stage the configuration' >&2; exit 1; }
  {
    echo 'ASB_BUNDLE=1'
    echo "name=$_bn"
    echo "created_at=$(_now)"
    echo "module_version=$(grep '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)"
    echo "device=$(_smart_prop ro.product.model) / $(_smart_prop ro.board.platform)"
  } > "$_bstage/ASB_BUNDLE"
  cp -f "$_bin" "$_bstage/$_bn.conf" && cp -f "$(_profile_sha "$_bn")" "$_bstage/$_bn.conf.sha256" || {
    rm -rf "$_bstage"; echo 'cannot export profile' >&2; exit 1; }
  _bsmart="$(smart_status "$_bn")"; _bparts="ASB_BUNDLE $_bn.conf $_bn.conf.sha256"
  if [ "$_bsmart" = saved ]; then
    cp -R "$(_smart_dir "$_bn")" "$_bstage/$_bn.smart" 2>/dev/null && [ "$(smart_status_dir "$_bstage/$_bn.smart")" = saved ] || {
      rm -rf "$_bstage"; echo 'cannot export Smart learning' >&2; exit 1; }
    _bparts="$_bparts $_bn.smart"
  fi
  _btmp="${_bout%/*}/.${_bout##*/}.tmp.$$"; rm -f "$_btmp"
  # shellcheck disable=SC2086
  ( cd "$_bstage" && tar -czf "$_btmp" $_bparts ) 2>/dev/null || \
    ( rm -f "$_btmp"; cd "$_bstage" && tar -cf "$_btmp" $_bparts ) 2>/dev/null || {
    rm -rf "$_bstage"; rm -f "$_btmp"; echo 'cannot write the configuration file' >&2; exit 1; }
  rm -rf "$_bstage"
  mv -f "$_btmp" "$_bout" || { rm -f "$_btmp"; echo 'cannot write the configuration file' >&2; exit 1; }
  chmod 0644 "$_bout" 2>/dev/null || true
  echo "exported=$_bout"
  echo "smart_learning=$_bsmart"
}
# Import FILE.asb into the internal store; the profile name comes from inside the archive.
_bundle_import() {
  _bf="$1"
  _bundle_have_tar || { echo 'this device has no tar - cannot open .asb configurations' >&2; exit 1; }
  _bbytes="$(_smart_size "$_bf")"; case "$_bbytes" in ''|*[!0-9]*) _bbytes=0 ;; esac
  [ "$_bbytes" -gt 0 ] 2>/dev/null && [ "$_bbytes" -le "$BUNDLE_MAX_BYTES" ] 2>/dev/null || { echo 'not an ASB configuration' >&2; exit 1; }
  _blist="$(_bundle_list "$_bf" 2>/dev/null)" || { echo 'not an ASB configuration' >&2; exit 1; }
  _bname=""; _bhead=0; _bconf=0; _bsum=0
  _nl='
'
  _oifs="$IFS"; IFS="$_nl"; set -f
  for _bm in $_blist; do
    IFS="$_oifs"
    _bm="${_bm#./}"
    case "$_bm" in ''|.|./) continue ;; esac
    _bmn=""
    case "$_bm" in
      ASB_BUNDLE) _bhead=1 ;;
      */*/*) echo 'not an ASB configuration (unexpected entry)' >&2; exit 1 ;;
      *.smart/|*.smart) _bmn="${_bm%/}"; _bmn="${_bmn%.smart}" ;;
      *.smart/*)
        _bmd="${_bm%%/*}"; _bmf="${_bm#*/}"; _bmn="${_bmd%.smart}"
        case "$_bmf" in manifest|manifest.sha256) : ;; *) _smart_file_ok "$_bmf" || { echo 'not an ASB configuration (unexpected entry)' >&2; exit 1; } ;; esac ;;
      *.conf.sha256) _bmn="${_bm%.conf.sha256}"; _bsum=1 ;;
      *.conf) _bmn="${_bm%.conf}"; _bconf=1 ;;
      *) echo 'not an ASB configuration (unexpected entry)' >&2; exit 1 ;;
    esac
    if [ -n "$_bmn" ]; then
      _profile_ok "$_bmn" || { echo 'not an ASB configuration (bad name inside)' >&2; exit 1; }
      [ -z "$_bname" ] && _bname="$_bmn"
      [ "$_bmn" = "$_bname" ] || { echo 'not an ASB configuration (two profiles inside)' >&2; exit 1; }
    fi
  done
  IFS="$_oifs"; set +f
  [ "$_bhead" = 1 ] && [ "$_bconf" = 1 ] && [ "$_bsum" = 1 ] && [ -n "$_bname" ] || { echo 'not an ASB configuration' >&2; exit 1; }
  _prepare_dir
  _bunpack="$PROFILES/.unpack.$$"; rm -rf "$_bunpack"; mkdir -p "$_bunpack" || { echo 'cannot unpack the configuration' >&2; exit 1; }
  trap 'rm -rf "$_bunpack"' EXIT
  _bundle_extract "$_bf" "$_bunpack" 2>/dev/null || { echo 'the configuration file is damaged' >&2; exit 1; }
  [ -z "$(find "$_bunpack" -type l 2>/dev/null | head -n 1)" ] || { echo 'not an ASB configuration (link inside)' >&2; exit 1; }
  [ -z "$(find "$_bunpack" ! -type f ! -type d 2>/dev/null | head -n 1)" ] || { echo 'not an ASB configuration (special file inside)' >&2; exit 1; }
  grep -qx 'ASB_BUNDLE=1' "$_bunpack/ASB_BUNDLE" 2>/dev/null || { echo 'not an ASB configuration' >&2; exit 1; }
  _import_from "$_bunpack" "$_bname"
}

# Copy profile NAME from the internal store into DIR as NAME.conf + .sha256 [+ .smart].
_export_into() {
  _name="$1" _dir="$2"
  _in="$(verify_profile "$_name")"
  mkdir -p "$_dir" 2>/dev/null || { echo 'cannot create export directory' >&2; exit 1; }
  [ -w "$_dir" ] || { echo 'folder is not writable' >&2; exit 1; }
  cp -f "$_in" "$_dir/$_name.conf" && cp -f "$(_profile_sha "$_name")" "$_dir/$_name.conf.sha256" || {
    echo 'cannot export profile' >&2; exit 1;
  }
  _smart="$(smart_status "$_name")"
  if [ "$_smart" = saved ]; then
    _stage="$_dir/.$_name.smart.export.$$"; rm -rf "$_stage"
    cp -R "$(_smart_dir "$_name")" "$_stage" 2>/dev/null && [ "$(smart_status_dir "$_stage")" = saved ] || {
      rm -rf "$_stage"; echo 'cannot export Smart learning' >&2; exit 1;
    }
    rm -rf "$_dir/$_name.smart"; mv -f "$_stage" "$_dir/$_name.smart" || { rm -rf "$_stage"; echo 'cannot export Smart learning' >&2; exit 1; }
  else
    rm -rf "$_dir/$_name.smart"
  fi
  chmod 0644 "$_dir/$_name.conf" "$_dir/$_name.conf.sha256" 2>/dev/null || true
  echo "exported=$_dir/$_name.conf"
  echo "smart_learning=$_smart"
}
# Import DIR/NAME.conf (+ .sha256, optional .smart) into the internal store as NAME.
_import_from() {
  _dir="$1" _name="$2"
  _in="$_dir/$_name.conf" _sum="$_dir/$_name.conf.sha256"
  [ -r "$_in" ] || { echo 'file not found' >&2; exit 1; }
  [ -r "$_sum" ] || { echo "the checksum file $_name.conf.sha256 must be next to it" >&2; exit 1; }
  _bytes="$(_smart_size "$_in")"; case "$_bytes" in ''|*[!0-9]*) _bytes=0 ;; esac
  [ "$_bytes" -gt 0 ] 2>/dev/null && [ "$_bytes" -le 1048576 ] 2>/dev/null || { echo 'not an ASB configuration' >&2; exit 1; }
  _expected="$(cat "$_sum" 2>/dev/null | tr -d ' \r\n')"; _actual="$(hash_file "$_in")"
  [ -n "$_expected" ] && [ "$_expected" = "$_actual" ] || { echo 'checksum mismatch - the file was changed or is incomplete' >&2; exit 1; }
  _prepare_dir
  cp -f "$_in" "$(_profile_file "$_name")" && cp -f "$_sum" "$(_profile_sha "$_name")" || {
    echo 'cannot import exported profile' >&2; exit 1;
  }
  _smart="$(smart_status_dir "$_dir/$_name.smart")"
  if [ "$_smart" = saved ]; then
    _stage="$PROFILES/.$_name.smart.import.$$"; rm -rf "$_stage"
    cp -R "$_dir/$_name.smart" "$_stage" 2>/dev/null && [ "$(smart_status_dir "$_stage")" = saved ] || {
      rm -rf "$_stage"; echo 'cannot import Smart learning' >&2; exit 1;
    }
    rm -rf "$(_smart_dir "$_name")"; rm -f "$(_smart_sum "$_name")"
    mv -f "$_stage" "$(_smart_dir "$_name")" && hash_file "$(_smart_dir "$_name")/manifest" > "$(_smart_sum "$_name")" || {
      rm -rf "$_stage" "$(_smart_dir "$_name")" "$(_smart_sum "$_name")"; echo 'cannot import Smart learning' >&2; exit 1;
    }
  else
    rm -rf "$(_smart_dir "$_name")"; rm -f "$(_smart_sum "$_name")"
  fi
  echo "imported=$_name"
  echo "smart_learning=$_smart"
}
export_path_profile() {
  _name="$1" _dir="$2"; _profile_ok "$_name" || { echo 'invalid profile name' >&2; exit 2; }
  _path_ok "$_dir" || { echo 'this folder cannot be used for backups' >&2; exit 2; }
  [ -d "$_dir" ] || { echo 'folder not found' >&2; exit 1; }
  [ -w "$_dir" ] || { echo 'folder is not writable' >&2; exit 1; }
  # One file (fix125); the old three-part copy only where this device has no tar.
  _bundle_have_tar || { _export_into "$_name" "$_dir"; return; }
  _bundle_write "$_name" "$_dir/$_name.asb"
  # An older multi-part copy of the same name in this folder is ours and now superseded:
  # removed, so the folder holds one file per configuration. Only when its .conf carries the
  # ASB profile header - a user's own file of that name is never touched.
  if head -n 1 "$_dir/$_name.conf" 2>/dev/null | grep -q '^# ASB_PROFILE_SCHEMA='; then
    rm -f "$_dir/$_name.conf" "$_dir/$_name.conf.sha256"; rm -rf "$_dir/$_name.smart"
  fi
}
# ---- Older copies that lost a part on the way (fix134) --------------------------------
#
# The multi-file copies (NAME.conf + NAME.conf.sha256 + NAME.smart) and the pre-V64
# whole-config backups (asb_settings_backup.conf) still open through _import_from when they
# arrive intact. What arrives through a messenger, a cloud drive or a second download is
# often not intact: the .sha256 and the .smart folder stay behind (a folder cannot be sent),
# and the file is called "name (1).conf". Those were refused outright ("the checksum file
# must be next to it", "file name must use 1-32 letters").
#
# A checksum guards against a broken copy, not against a hostile one - anyone can recompute
# it - and every value is validated again when the configuration is applied. So a file that
# says it is ASB's (its header), or that holds known ASB settings, is read line by line
# instead: comments and blank lines dropped, "key=value" kept when the key is a known setting
# and the value a plain token, the first of a repeated key kept. A value the current module
# rejects (a range that changed since) is left out by name, so one stale line no longer sinks
# the whole backup. The result goes into the store with a fresh checksum and says what it did.
_legacy_name() {
  _ln="${1##*/}"; _ln="${_ln%.conf}"
  _ln="$(printf '%s' "$_ln" | tr -c 'A-Za-z0-9_-' '-' | tr -s '-' | sed 's/^-*//; s/-*$//' | cut -c1-32)"
  [ -n "$_ln" ] || _ln=imported
  printf '%s' "$_ln"
}
# Keys a validation message names, so they can be left out (compound rules name a pair).
_legacy_reject_keys() {
  case "$1" in
    *"sustained temperature hysteresis"*) echo 'sustained_temp_enter sustained_temp_exit' ;;
    *"auto battery thresholds"*)          echo 'auto_battery_low_pct auto_battery_high_pct' ;;
    *"night quiet hours"*)                echo 'night_quiet_hour_start night_quiet_hour_end' ;;
    *"headroom thresholds must descend"*) echo 'thermal_budget_light_headroom_pct thermal_budget_moderate_headroom_pct thermal_budget_severe_headroom_pct' ;;
    *"Smart confidence bounds"*)          echo 'smart_conf_low smart_conf_high' ;;
    *"invalid value for "*)               printf '%s\n' "${1##*invalid value for }" ;;
    *) printf '%s\n' "$1" | sed -nE 's/^(missing or non-numeric |missing or non-decimal |invalid decimal |invalid scalar value for |unknown key: )?([A-Za-z0-9_]+).*/\2/p' | head -1 ;;
  esac
}
_legacy_import() {
  _lf="$1"; _lsrc_dir="${_lf%/*}"; _lorig="${_lf##*/}"; _lorig="${_lorig%.conf}"
  _lbytes="$(_smart_size "$_lf")"; case "$_lbytes" in ''|*[!0-9]*) _lbytes=0 ;; esac
  [ "$_lbytes" -gt 0 ] 2>/dev/null && [ "$_lbytes" -le 1048576 ] 2>/dev/null || { echo 'not an ASB configuration' >&2; exit 1; }
  [ -r "$CONF" ] || { echo "config unavailable: $CONF" >&2; exit 1; }
  _lname="$(_legacy_name "$_lf")"
  _prepare_dir
  _lstage="$PROFILES/.legacy.$$"; _lcand="$PROFILES/.legacy_cand.$$"
  rm -f "$_lstage" "$_lcand"
  trap 'rm -f "$_lstage" "$_lcand" "$_lcand.next" "$PROFILES/.legacy_txn.$$"' EXIT
  _lhead="$(head -n 1 "$_lf" 2>/dev/null | tr -d '\r')"
  _lknown=0; _lseen=' '
  {
    echo '# ASB_PROFILE_SCHEMA=1'
    echo "# created_at=$(_now)"
    echo "# imported_from=$(printf '%s' "$_lorig" | tr -c 'A-Za-z0-9_. ()-' '_')"
  } > "$_lstage"
  while IFS= read -r _ll || [ -n "$_ll" ]; do
    _ll="$(printf '%s' "$_ll" | tr -d '\r')"
    case "$_ll" in ''|'#'*|[[:space:]]'#'*) continue ;; esac
    case "$_ll" in *=*) : ;; *) continue ;; esac
    _lk="${_ll%%=*}"; _lv="${_ll#*=}"
    _lk="$(printf '%s' "$_lk" | tr -d ' \t')"
    # Trim, do not squeeze: "a b" is not a value this module wrote, and dropping the
    # space would turn it into one ("ab") the validator does not check for every key.
    _lv="${_lv%%#*}"; _lv="$(printf '%s' "$_lv" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    _key_ok "$_lk" || continue
    case "$_lv" in ''|*[!A-Za-z0-9_.+:-]*) continue ;; esac
    grep -qE "^[[:space:]]*${_lk}[[:space:]]*=" "$CONF" 2>/dev/null || continue
    case "$_lseen" in *" $_lk "*) continue ;; esac
    _lseen="$_lseen$_lk "; _lknown=$((_lknown + 1))
    printf '%s=%s\n' "$_lk" "$_lv" >> "$_lstage"
  done < "$_lf"
  case "$_lhead" in
    '# ASB_PROFILE_SCHEMA='*|'# ASB_BACKUP_SCHEMA='*) [ "$_lknown" -gt 0 ] || { echo 'this ASB file holds no setting this module knows' >&2; exit 1; } ;;
    *) [ "$_lknown" -ge 5 ] || { echo 'not an ASB configuration' >&2; exit 1; } ;;
  esac
  # Leave out what the current module rejects, by name, up to ten times.
  _ldropped=""; _ltries=0
  while [ "$_ltries" -lt 10 ]; do
    _ltries=$((_ltries + 1))
    cp -f "$CONF" "$_lcand"
    while IFS= read -r _ll; do
      case "$_ll" in ''|'#'*) continue ;; esac
      _lk="${_ll%%=*}"; _lv="${_ll#*=}"
      awk -v k="$_lk" -v v="$_lv" '{ p=index($0,"="); key=substr($0,1,p-1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key); if (p && key==k) {print k "=" v; next} print }' "$_lcand" > "$_lcand.next" && mv -f "$_lcand.next" "$_lcand"
    done < "$_lstage"
    _lerr="$(ASB_CONFIG_TXN="$PROFILES/.legacy_txn.$$" sh "$WRITER" validate "$_lcand" 2>&1 >/dev/null)" && break
    _lbad=""
    for _lk in $(_legacy_reject_keys "$(printf '%s' "$_lerr" | tail -n 1 | sed 's/^[^:]*: //')"); do
      grep -q "^$_lk=" "$_lstage" && _lbad="$_lbad $_lk"
    done
    [ -n "$_lbad" ] || { echo "cannot use this file: ${_lerr:-validation failed}" >&2; exit 1; }
    for _lk in $_lbad; do
      grep -v "^$_lk=" "$_lstage" > "$_lstage.next" && mv -f "$_lstage.next" "$_lstage"
      _ldropped="$_ldropped${_ldropped:+,}$_lk"
    done
  done
  grep -q '^[A-Za-z0-9_]*=' "$_lstage" || { echo 'no setting in this file can be used' >&2; exit 1; }
  mv -f "$_lstage" "$(_profile_file "$_lname")" && hash_file "$(_profile_file "$_lname")" > "$(_profile_sha "$_lname")" || {
    echo 'cannot import the configuration' >&2; exit 1; }
  # Its Smart folder, if it travelled with it and is intact.
  _lsmart="$(smart_status_dir "$_lsrc_dir/$_lorig.smart")"
  if [ "$_lsmart" = saved ]; then
    _stage="$PROFILES/.$_lname.smart.import.$$"; rm -rf "$_stage"
    if cp -R "$_lsrc_dir/$_lorig.smart" "$_stage" 2>/dev/null && [ "$(smart_status_dir "$_stage")" = saved ]; then
      rm -rf "$(_smart_dir "$_lname")"; rm -f "$(_smart_sum "$_lname")"
      mv -f "$_stage" "$(_smart_dir "$_lname")" && hash_file "$(_smart_dir "$_lname")/manifest" > "$(_smart_sum "$_lname")" || {
        rm -rf "$_stage" "$(_smart_dir "$_lname")" "$(_smart_sum "$_lname")"; _lsmart=invalid; }
    else
      rm -rf "$_stage"; _lsmart=invalid
    fi
  else
    rm -rf "$(_smart_dir "$_lname")"; rm -f "$(_smart_sum "$_lname")"
  fi
  echo "imported=$_lname"
  echo "format=older_checked_line_by_line"
  echo "keys=$(grep -c '^[A-Za-z0-9_]*=' "$(_profile_file "$_lname")" 2>/dev/null || true)"
  [ -n "$_ldropped" ] && echo "skipped_keys=$_ldropped"
  echo "smart_learning=$_lsmart"
}
import_path_profile() {
  _file="$1"
  _path_ok "$_file" || { echo 'this location cannot be read' >&2; exit 2; }
  [ -f "$_file" ] || { echo 'file not found' >&2; exit 1; }
  case "$_file" in
    *.asb) _bundle_import "$_file"; return ;;
    *.conf) : ;;
    *) echo 'choose an .asb (or older .conf) configuration' >&2; exit 2 ;;
  esac
  _base="${_file##*/}"; _base="${_base%.conf}"
  # An intact multi-file copy keeps the strict path: name, checksum and Smart folder as saved.
  if _profile_ok "$_base" && [ -r "${_file%/*}/$_base.conf.sha256" ] && \
     [ "$(cat "${_file%/*}/$_base.conf.sha256" 2>/dev/null | tr -d ' \r\n')" = "$(hash_file "$_file")" ]; then
    _import_from "${_file%/*}" "$_base"; return
  fi
  _legacy_import "$_file"
}

list_external_profiles() {
  _where="$1"; _dir="$(_export_dir "$_where")" || { echo 'invalid export location' >&2; exit 2; }
  _migrate_legacy_external "$_where"
  [ -d "$_dir" ] || exit 0
  for _f in "$_dir"/*.conf; do
    [ -f "$_f" ] || continue
    _name="${_f##*/}"; _name="${_name%.conf}"; _profile_ok "$_name" || continue
    _expected="$(cat "$_f.sha256" 2>/dev/null | tr -d ' \r\n')"; _actual="$(hash_file "$_f")"
    _status=ok; [ -n "$_expected" ] && [ "$_expected" = "$_actual" ] || _status=checksum_bad
    _count="$(grep -c '^[A-Za-z0-9_]*=' "$_f" 2>/dev/null || true)"
    _smart="$(smart_status_dir "$_dir/$_name.smart")"
    printf '%s|%s|%s|%s\n' "$_name" "$_count" "$_status" "$_smart"
  done
}
import_external_profile() {
  _where="$1" _name="$2"; _profile_ok "$_name" || { echo 'invalid profile name' >&2; exit 2; }
  _dir="$(_export_dir "$_where")" || { echo 'invalid import location' >&2; exit 2; }
  _migrate_legacy_external "$_where"
  _in="$_dir/$_name.conf" _sum="$_dir/$_name.conf.sha256"
  [ -r "$_in" ] && [ -r "$_sum" ] || { echo 'exported profile not found' >&2; exit 1; }
  _expected="$(cat "$_sum" 2>/dev/null | tr -d ' \r\n')"; _actual="$(hash_file "$_in")"
  [ -n "$_expected" ] && [ "$_expected" = "$_actual" ] || { echo 'exported profile checksum mismatch' >&2; exit 1; }
  _prepare_dir
  cp -f "$_in" "$(_profile_file "$_name")" && cp -f "$_sum" "$(_profile_sha "$_name")" || {
    echo 'cannot import exported profile' >&2; exit 1;
  }
  _smart="$(smart_status_dir "$_dir/$_name.smart")"
  if [ "$_smart" = saved ]; then
    _stage="$PROFILES/.$_name.smart.import.$$"; rm -rf "$_stage"
    cp -R "$_dir/$_name.smart" "$_stage" 2>/dev/null && [ "$(smart_status_dir "$_stage")" = saved ] || {
      rm -rf "$_stage"; echo 'cannot import Smart learning' >&2; exit 1;
    }
    rm -rf "$(_smart_dir "$_name")"; rm -f "$(_smart_sum "$_name")"
    mv -f "$_stage" "$(_smart_dir "$_name")" && hash_file "$(_smart_dir "$_name")/manifest" > "$(_smart_sum "$_name")" || {
      rm -rf "$_stage" "$(_smart_dir "$_name")" "$(_smart_sum "$_name")"; echo 'cannot import Smart learning' >&2; exit 1;
    }
  else
    rm -rf "$(_smart_dir "$_name")"; rm -f "$(_smart_sum "$_name")"
  fi
  echo "imported=$_name"
  echo "smart_learning=$_smart"
}

# Kept for existing terminal workflows: a path argument preserves the original schema-2
# whole-config backup/preview interface. New WebUI profiles never use this path.
legacy_create() {
  _out="$1"; [ -r "$CONF" ] || { echo "config unavailable: $CONF" >&2; exit 1; }
  mkdir -p "$(dirname "$_out")" 2>/dev/null || true
  _tmp="$_out.tmp.$$"
  { echo '# ASB_BACKUP_SCHEMA=2'; echo "# created_at=$(_now)"; grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$CONF"; } > "$_tmp"
  mv -f "$_tmp" "$_out"; hash_file "$_out" > "$_out.sha256"
  echo "backup=$_out"; echo "checksum=$(cat "$_out.sha256")"
}
legacy_preview() {
  _in="$1"; [ -r "$_in" ] || { echo "backup unreadable: $_in" >&2; exit 1; }
  _expect="$(cat "$_in.sha256" 2>/dev/null || true)"; _actual="$(hash_file "$_in")"
  if [ -n "$_expect" ] && [ "$_expect" != unavailable ] && [ "$_expect" != "$_actual" ]; then echo 'checksum mismatch' >&2; exit 1; fi
  _tmpdir="${TMPDIR:-/data/local/tmp}"; [ -d "$_tmpdir" ] || _tmpdir="/tmp"
  _candidate="$_tmpdir/asb_backup_preview.$$.conf"; cp "$CONF" "$_candidate"
  # Same candidate rewrite as the original helper, followed by full writer validation;
  # preview never writes the active config.
  while IFS= read -r _line || [ -n "$_line" ]; do
    case "$_line" in ''|'#'*) continue ;; esac
    _k="${_line%%=*}"; _v="${_line#*=}"; _key_ok "$_k" || continue
    grep -qE "^[[:space:]]*${_k}=" "$CONF" 2>/dev/null || continue
    awk -v k="$_k" -v v="$_v" '{ p=index($0,"="); key=substr($0,1,p-1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key); if (p && key==k) {print k "=" v; next} print }' "$_candidate" > "$_candidate.next"
    mv -f "$_candidate.next" "$_candidate"
  done < "$_in"
  sh "$WRITER" validate "$_candidate"; echo '--- preview diff ---'; diff -u "$CONF" "$_candidate" || true; rm -f "$_candidate"
}

case "${1:-}" in
  list) [ "$#" -eq 1 ] || { echo "usage: $0 list" >&2; exit 2; }; list_profiles ;;
  create)
    case "${2:-}" in */*) [ "$#" -eq 2 ] || { echo "usage: $0 create OUT" >&2; exit 2; }; legacy_create "$2" ;;
      *) [ "$#" -ge 3 ] || { echo "usage: $0 create NAME ALLOWED_KEY..." >&2; exit 2; }; _n="$2"; shift 2; write_profile "$_n" 0 "$@" ;;
    esac ;;
  replace) [ "$#" -ge 3 ] || { echo "usage: $0 replace NAME ALLOWED_KEY..." >&2; exit 2; }; _n="$2"; shift 2; write_profile "$_n" 1 "$@" ;;
  preview)
    case "${2:-}" in */*) [ "$#" -eq 2 ] || { echo "usage: $0 preview BACKUP" >&2; exit 2; }; legacy_preview "$2" ;;
      *) [ "$#" -ge 3 ] || { echo "usage: $0 preview NAME ALLOWED_KEY..." >&2; exit 2; }; _n="$2"; shift 2; _in="$(verify_profile "$_n")"; preview_file "$_in" "$@"; echo '--- Smart learning ---'; echo "status=$(smart_status "$_n")" ;;
    esac ;;
  restore) [ "$#" -ge 3 ] || { echo "usage: $0 restore NAME ALLOWED_KEY..." >&2; exit 2; }; _n="$2"; shift 2; restore_profile "$_n" "$@" ;;
  delete) [ "$#" -eq 2 ] || { echo "usage: $0 delete NAME" >&2; exit 2; }; delete_profile "$2" ;;
  export) [ "$#" -eq 3 ] || { echo "usage: $0 export NAME {downloads|documents}" >&2; exit 2; }; export_profile "$2" "$3" ;;
  list-external) [ "$#" -eq 2 ] || { echo "usage: $0 list-external {downloads|documents}" >&2; exit 2; }; list_external_profiles "$2" ;;
  export-path) [ "$#" -eq 3 ] || { echo "usage: $0 export-path NAME DIR" >&2; exit 2; }; export_path_profile "$2" "$3" ;;
  import-path) [ "$#" -eq 2 ] || { echo "usage: $0 import-path FILE.asb|FILE.conf" >&2; exit 2; }; import_path_profile "$2" ;;
  smart-available) smart_available ;;
  import-external) [ "$#" -eq 3 ] || { echo "usage: $0 import-external {downloads|documents} NAME" >&2; exit 2; }; import_external_profile "$2" "$3" ;;
  *) echo "usage: $0 {list|create|replace|preview|restore|delete|export|list-external|import-external|export-path|import-path|smart-available} ..." >&2; exit 2 ;;
esac
