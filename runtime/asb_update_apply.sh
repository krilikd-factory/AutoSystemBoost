#!/system/bin/sh
# asb_update_apply.sh - apply an ASB update without a reboot where that is provably safe (V66 test36).
#
# An update changes three kinds of files, and each takes effect at a different moment:
#
#   runtime   service.sh, runtime/, profiles/, config/, bin/ (governor, DSP attacher, staged
#             DSP builds), webroot/, tools/, action.sh, uninstall.sh, module.prop.
#             Read from disk when they run: a restart of ASB's own service applies them.
#   boot      post-fs-data.sh (and post-mount.sh, boot-completed.sh), system.prop,
#             sepolicy.rule, features.conf, skip_mount. Read once at the start of a boot;
#             a KernelSU quick restart (ksud soft-reboot) runs that stage again.
#   mounted   everything under system/ (and vendor/, odm/, ... at the module root, which the
#             root manager moves there), deferred_overlay/, zygisk/ (not its runtime-written
#             policy/classes/screenshot.policy/wifi_view.policy/dormant), initrc/, preinit/. The mounted copy
#             keeps the old file until a full reboot; the audio HAL keeps the old DSP library
#             loaded until it restarts, and a quick restart does not restart vendor HALs.
#             Bind payloads under /data/adb/asb (odm/LTPO/multimedia/call-recording binds)
#             are the same class.
#
# Decision, made at the end of the install (customize.sh -> "prepare"):
#   only runtime files changed, a KernelSU-family manager with hot install (KSU_HAS_HOT_INSTALL),
#   previous version enabled               -> live: ksud swaps the module dir in place and runs
#                                             runtime/asb_hot_apply.sh -> "hot" below
#   boot files changed (nothing mounted)   -> regular update, a quick userspace restart applies
#                                             it when the running ASB can stop itself for one
#   anything mounted changed, or no hot install, first install, disabled/removed module
#                                          -> regular update, reboot (the existing behaviour)
# system/bin/asbdiag alone is not a reason to reboot: the WebUI runs the module's own copy, and
# from this version on the mounted terminal copy hands over to it when the two differ.
#
# "hot" (the live path): stop the previous service stack (runtime/asb_lifecycle.sh: exact
# command lines, never another process), carry over settings changed in the old module
# directory during the install, re-run the read-only boot probes, start the new service.sh and
# wait for it - and for the governor when one was running before. A failure leaves nothing
# half-started: no second governor, and the state says "reboot to finish".
#
# State: /data/adb/asb/update_apply.state (key=value). "status" turns it into one view for the
# WebUI and asbdiag; "status --line" is asbdiag's one-line summary.
#
#   prepare        (customize.sh) env ASB_UPD_OLD ASB_UPD_NEW ASB_UPD_HOT ASB_UPD_MANAGER
#                  ASB_UPD_BINDS_BEFORE ASB_UPD_USER_KEYS; prints ui=<line> and hot=0|1
#   binds-digest   fingerprint of the bind payloads (customize.sh, before the install)
#   classify OLD NEW
#   hot            the live apply (runtime/asb_hot_apply.sh)
#   boot-carry     first boot of the new version: settings changed after the install finished
#   hot-verify     late governor check, started by "hot" when the governor is slow to start
#   soft-restart   the quick-restart hook (emulated-soft-reboot.sh): stop the stack, note it
#   soft-apply     WebUI: start ksud's quick userspace restart for a pending update
#   status [--line]

MODID=AutoSystemBoost
_upd_self="$0"
case "$_upd_self" in */*) _upd_here="${_upd_self%/*}" ;; *) _upd_here=. ;; esac
MODDIR="${ASB_UPD_MODDIR:-${_upd_here%/runtime}}"
STATE_DIR="${ASB_UPD_STATE_DIR:-/data/adb/asb}"
STATE="$STATE_DIR/update_apply.state"
SNAPSHOT="$STATE_DIR/governor.conf.snapshot"
BASE="$STATE_DIR/update_base.conf"
TRASH_DIR="${ASB_UPD_TRASH_DIR:-/data/adb/ksu/hot_install_trash}"
STAGED="${ASB_UPD_STAGED:-/data/adb/modules_update/$MODID}"
BOOT_ID_FILE="${ASB_UPD_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"
LIFECYCLE="${ASB_UPD_LIFECYCLE:-$MODDIR/runtime/asb_lifecycle.sh}"
ARBITER_LOCK="${ASB_UPD_ARBITER_LOCK:-/dev/.asb/arbiter/.lock}"
VERIFY_S="${ASB_UPD_VERIFY_S:-20}"
LATE_VERIFY_S="${ASB_UPD_LATE_VERIFY_S:-90}"

_upd_now() { date +%s 2>/dev/null || echo 0; }
_upd_boot_id() { tr -d ' \r\n' < "$BOOT_ID_FILE" 2>/dev/null; }
_upd_prop() { sed -n "s/^$1=//p" "$2" 2>/dev/null | head -n 1 | tr -d '\r'; }
_upd_get() { [ -f "$STATE" ] || return 0; sed -n "s/^$1=//p" "$STATE" 2>/dev/null | tail -n 1; }
_upd_clean() { printf '%s' "$1" | tr -d '\r\n=' | cut -c1-240; }

# Replace the whole state with key=value lines from stdin.
_upd_state_write() {
  mkdir -p "$STATE_DIR" 2>/dev/null
  cat > "$STATE.tmp.$$" 2>/dev/null && mv -f "$STATE.tmp.$$" "$STATE" 2>/dev/null
  rm -f "$STATE.tmp.$$" 2>/dev/null
  return 0
}
# Set key=value pairs, keeping the rest. Pairs are "key=value" arguments.
_upd_state_set() {
  [ -f "$STATE" ] || return 0
  _ss_args=""
  for _ss_kv in "$@"; do _ss_args="$_ss_args$(_upd_clean "${_ss_kv%%=*}")=$(_upd_clean "${_ss_kv#*=}")
"; done
  ASB_UPD_SET="$_ss_args" awk '
    BEGIN { n = split(ENVIRON["ASB_UPD_SET"], s, "\n"); for (i = 1; i <= n; i++) if (s[i] != "") { k = s[i]; sub(/=.*/, "", k); v[k] = s[i]; order[++m] = k } }
    { k = $0; sub(/=.*/, "", k); if (k in v) { if (!(k in done)) { print v[k]; done[k] = 1 } next } print }
    END { for (i = 1; i <= m; i++) if (!(order[i] in done)) { print v[order[i]]; done[order[i]] = 1 } }
  ' "$STATE" > "$STATE.tmp.$$" 2>/dev/null && mv -f "$STATE.tmp.$$" "$STATE" 2>/dev/null
  rm -f "$STATE.tmp.$$" 2>/dev/null
  return 0
}

# ---- digests ---------------------------------------------------------------------------

_upd_hash_cmd() {
  if command -v sha256sum >/dev/null 2>&1; then echo sha256sum
  elif command -v md5sum >/dev/null 2>&1; then echo md5sum
  else echo cksum; fi
}

# One entry per file of the given relative paths (cwd = the module dir), as
# "<category> <logical path> F <mode> <label> <hash>" or "<category> <logical path> L <target>".
# A file whose content could not be hashed is reported as "ERR <path>": a digest that silently
# lost files would compare equal to another one that lost the same files. The link the root
# manager leaves at system/<partition> after moving that dir to the module root is layout, not
# content, and is skipped.
_upd_list() {
  _ul_files="$(find "$@" -type f 2>/dev/null)"
  _ul_links="$(find "$@" -type l 2>/dev/null)"
  _ul_hash="$(_upd_hash_cmd)"
  {
    if [ -n "$_ul_files" ]; then
      _ul_ifs="$IFS"; IFS='
'
      set -f
      # shellcheck disable=SC2086
      set -- $_ul_files
      set +f
      IFS="$_ul_ifs"
      for _ul_f in "$@"; do echo "P $_ul_f"; done
      if [ "$_ul_hash" = cksum ]; then
        cksum "$@" 2>/dev/null | awk '{ print "H", $3, $1 "-" $2 }'
      else
        "$_ul_hash" "$@" 2>/dev/null | awk '{ p = $2; sub(/^\*/, "", p); print "H", p, $1 }'
      fi
      # XML content without whitespace-only lines (test39): the installer patches copies of
      # the mounted, already-patched XMLs, and an older patcher left one empty line per
      # install. Those lines change nothing for the parser; they made every update of the
      # same build read as "mounted files changed - reboot".
      for _ul_f in "$@"; do
        case "$_ul_f" in
          *.xml) [ -r "$_ul_f" ] && echo "H $_ul_f x$(grep -v '^[[:space:]]*$' "$_ul_f" 2>/dev/null | cksum | awk '{ print $1 "-" $2 }')" ;;
        esac
      done
      stat -c 'M %n %a' "$@" 2>/dev/null
      ls -Zd "$@" 2>/dev/null | awk 'NF >= 2 { print "Z", $NF, $1 }'
    fi
    if [ -n "$_ul_links" ]; then
      printf '%s\n' "$_ul_links" | while IFS= read -r _ul_l; do
        [ -n "$_ul_l" ] && echo "L $_ul_l $(readlink "$_ul_l" 2>/dev/null)"
      done
    fi
  } | awk '
    # Written at runtime by asb_zygisk.sh/asb_screenshot_policy.sh, never shipped; the hot path
    # regenerates them with a sync, so they are state, not a Zygisk change that needs a reboot.
    $2 ~ /^zygisk\/(dormant|policy|classes|screenshot\.policy|wifi_view\.policy|\.screenshot-policy|\.wifi_view-policy)(\.|$)/ { next }
    function cat(p) {
      if (p ~ /^(zygisk|initrc|preinit)\//) return "restart"
      if (p ~ /^(system|vendor|odm|product|system_ext|my_product|mi_ext|deferred_overlay)(\/|$)/) {
        if (p == "system/bin/asbdiag") return "cli"
        return "overlay"
      }
      return "boot"
    }
    function logical(p) {
      if (p ~ /^(vendor|odm|product|system_ext|my_product|mi_ext)(\/|$)/) return "system/" p
      return p
    }
    $1 == "P" { files[$2] = 1; next }
    $1 == "H" { h[$2] = $3; next }
    $1 == "M" { m[$2] = $3; next }
    $1 == "Z" { z[$2] = $3; next }
    $1 == "L" {
      if ($2 ~ /^system\/(vendor|odm|product|system_ext|my_product|mi_ext)$/) next
      print cat($2), logical($2), "L", $3; next
    }
    END {
      for (p in files) {
        if (!(p in h)) { print "ERR", p; continue }
        print cat(p), logical(p), "F", ((p in m) ? m[p] : "-"), ((p in z) ? z[p] : "-"), h[p]
      }
    }'
}

_upd_digest() {
  [ -d "$1" ] || return 0
  (
    cd "$1" 2>/dev/null || exit 0
    _dg_list=""
    for _dg in system vendor odm product system_ext my_product mi_ext deferred_overlay zygisk initrc preinit; do
      [ -d "$_dg" ] && [ ! -L "$_dg" ] && _dg_list="$_dg_list $_dg"
    done
    for _dg in post-fs-data.sh post-mount.sh boot-completed.sh system.prop sepolicy.rule features.conf skip_mount; do
      { [ -e "$_dg" ] || [ -L "$_dg" ]; } && _dg_list="$_dg_list $_dg"
    done
    # shellcheck disable=SC2086
    [ -n "$_dg_list" ] && _upd_list $_dg_list
  ) | LC_ALL=C sort
}

# Bind payloads live under /data/adb/asb and are bound at boot: one fingerprint for all.
upd_binds_digest() {
  (
    cd "$STATE_DIR" 2>/dev/null || { echo none; exit 0; }
    _bd_list=""
    for _bd in odm_bind_manifest.txt odm_patched ltpo_bind_manifest.txt ltpo_patched \
               mmfeed_bind_manifest.txt mmfeed_patched callrec_line_manifest.txt callrec_patched; do
      [ -e "$_bd" ] && _bd_list="$_bd_list $_bd"
    done
    [ -n "$_bd_list" ] || { echo none; exit 0; }
    # shellcheck disable=SC2086
    _upd_list $_bd_list | LC_ALL=C sort | cksum | awk '{ print $1 "-" $2 }'
  )
}

# class=live|soft|reboot, reason, detail, cli_stale
upd_classify() {
  _cl_old="$1"; _cl_new="$2"
  _cl_a="$(_upd_digest "$_cl_old")"
  _cl_b="$(_upd_digest "$_cl_new")"
  { printf '%s\n' "$_cl_a" | sed 's/^/A /'; printf '%s\n' "$_cl_b" | sed 's/^/B /'; } | awk '
    $1 == "A" || $1 == "B" {
      side = $1; c = $2
      if (c == "") next
      if (c == "ERR") { err = err (err == "" ? "" : ",") $3; next }
      key = c " " $3
      val = $0; sub(/^[AB] [^ ]+ [^ ]+ /, "", val)
      if (side == "A") a[key] = val; else b[key] = val
      cat[key] = c; path[key] = $3
    }
    END {
      if (err != "") { print "class=reboot"; print "reason=digest_failed"; print "detail=" substr(err, 1, 200); print "cli_stale=0"; exit }
      for (k in cat) {
        if ((k in a) && (k in b) && a[k] == b[k]) continue
        n[cat[k]]++
        if (length(d[cat[k]]) < 180) d[cat[k]] = d[cat[k]] (d[cat[k]] == "" ? "" : ",") path[k]
      }
      if (n["overlay"]) { print "class=reboot"; print "reason=overlay_changed"; print "detail=" d["overlay"] }
      else if (n["restart"]) { print "class=reboot"; print "reason=zygisk_or_init_changed"; print "detail=" d["restart"] }
      else if (n["boot"]) { print "class=soft"; print "reason=boot_stage_changed"; print "detail=" d["boot"] }
      else { print "class=live"; print "reason=runtime_only"; print "detail=" }
      print "cli_stale=" (n["cli"] ? 1 : 0)
    }'
}

_upd_has_soft_hook() {
  # The hook of this version or later: it calls this script's soft-restart.
  [ -f "$1/emulated-soft-reboot.sh" ] \
    && grep -qF 'asb_update_apply.sh' "$1/emulated-soft-reboot.sh" 2>/dev/null \
    && grep -qF 'soft-restart' "$1/emulated-soft-reboot.sh" 2>/dev/null
}

# ---- prepare (customize.sh) -------------------------------------------------------------

upd_prepare() {
  _pp_old="${ASB_UPD_OLD:-}"; _pp_new="${ASB_UPD_NEW:-}"
  _pp_hot="${ASB_UPD_HOT:-0}"; _pp_mgr="$(_upd_clean "${ASB_UPD_MANAGER:-unknown}")"
  [ -n "$_pp_new" ] && [ -f "$_pp_new/module.prop" ] || { echo "hot=0"; return 0; }
  _pp_to="$(_upd_prop version "$_pp_new/module.prop")"
  _pp_to_code="$(_upd_prop versionCode "$_pp_new/module.prop")"
  _pp_ts="$(_upd_now)"; _pp_boot="$(_upd_boot_id)"
  if [ -z "$_pp_old" ] || [ ! -f "$_pp_old/module.prop" ] \
     || [ "$(_upd_prop id "$_pp_old/module.prop")" != "$MODID" ] || [ "$_pp_old" = "$_pp_new" ]; then
    _upd_state_write <<EOF
ts=$_pp_ts
boot_id=$_pp_boot
from_version=
to_version=$(_upd_clean "$_pp_to")
to_code=$(_upd_clean "$_pp_to_code")
manager=$_pp_mgr
decision=first_install
status=first_install
reason=first_install
detail=
EOF
    rm -f "$BASE" 2>/dev/null
    echo "hot=0"
    return 0
  fi
  _pp_from="$(_upd_prop version "$_pp_old/module.prop")"
  _pp_from_code="$(_upd_prop versionCode "$_pp_old/module.prop")"
  _pp_cls="$(upd_classify "$_pp_old" "$_pp_new")"
  _pp_class="$(printf '%s\n' "$_pp_cls" | sed -n 's/^class=//p')"
  _pp_reason="$(printf '%s\n' "$_pp_cls" | sed -n 's/^reason=//p')"
  _pp_detail="$(printf '%s\n' "$_pp_cls" | sed -n 's/^detail=//p')"
  _pp_cli="$(printf '%s\n' "$_pp_cls" | sed -n 's/^cli_stale=//p')"
  _pp_binds="$(upd_binds_digest)"
  if [ -z "${ASB_UPD_BINDS_BEFORE:-}" ]; then
    _pp_class=reboot; _pp_reason=bind_check_unavailable; _pp_detail=""
  elif [ "$ASB_UPD_BINDS_BEFORE" != "$_pp_binds" ]; then
    _pp_class=reboot; _pp_reason=bind_payload_changed; _pp_detail="/data/adb/asb binds"
  fi
  if [ -f "$_pp_old/remove" ]; then
    _pp_class=reboot; _pp_reason=old_marked_for_removal; _pp_detail=""
  elif [ -f "$_pp_old/disable" ]; then
    _pp_class=reboot; _pp_reason=old_disabled; _pp_detail=""
  fi
  _pp_soft_ok=0
  _upd_has_soft_hook "$_pp_old" && _pp_soft_ok=1
  _pp_hot_req=0
  case "$_pp_class" in
    live)
      if [ "$_pp_hot" = 1 ]; then
        _pp_decision=live; _pp_status=live_requested; _pp_hot_req=1
      elif [ "$_pp_mgr" = kernelsu ]; then
        # KernelSU without hot install: the quick restart still applies runtime files.
        _pp_decision=soft; _pp_status=pending_soft; _pp_reason=no_hot_install
      else
        _pp_decision=reboot; _pp_status=pending_reboot; _pp_reason=no_hot_install
      fi ;;
    soft)
      _pp_decision=soft; _pp_status=pending_soft
      [ "$_pp_mgr" = kernelsu ] || { _pp_decision=reboot; _pp_status=pending_reboot; } ;;
    *)
      _pp_decision=reboot; _pp_status=pending_reboot ;;
  esac
  if [ "$_pp_hot_req" = 1 ]; then
    mkdir -p "$_pp_new/.asb_update" 2>/dev/null
    cp -f "$_pp_old/config/governor.conf" "$_pp_new/.asb_update/old_governor.conf" 2>/dev/null
    cp -f "$_pp_old/current_profile" "$_pp_new/.asb_update/old_current_profile" 2>/dev/null
    printf '%s\n' ${ASB_UPD_USER_KEYS:-} > "$_pp_new/.asb_update/user_keys" 2>/dev/null
    {
      echo "ts=$_pp_ts"
      echo "from_version=$(_upd_clean "$_pp_from")"
      echo "to_version=$(_upd_clean "$_pp_to")"
    } > "$_pp_new/.asb_update/request" 2>/dev/null || _pp_hot_req=0
    if [ "$_pp_hot_req" != 1 ]; then
      _pp_decision=reboot; _pp_status=pending_reboot; _pp_reason=request_write_failed
      rm -rf "$_pp_new/.asb_update" 2>/dev/null
    fi
  fi
  # Until the new version boots, the WebUI keeps writing to the running module dir and to the
  # durable snapshot. Keep the snapshot as the installer left it, with the keys it migrates:
  # what differs from it at the first boot was chosen in between (see boot-carry).
  rm -f "$BASE" 2>/dev/null
  if [ -s "$SNAPSHOT" ] && [ -n "${ASB_UPD_USER_KEYS:-}" ]; then
    { echo "#keys "${ASB_UPD_USER_KEYS}; cat "$SNAPSHOT"; } > "$BASE.tmp.$$" 2>/dev/null \
      && mv -f "$BASE.tmp.$$" "$BASE" 2>/dev/null
    rm -f "$BASE.tmp.$$" 2>/dev/null
  fi
  _upd_state_write <<EOF
ts=$_pp_ts
boot_id=$_pp_boot
from_version=$(_upd_clean "$_pp_from")
from_code=$(_upd_clean "$_pp_from_code")
to_version=$(_upd_clean "$_pp_to")
to_code=$(_upd_clean "$_pp_to_code")
manager=$_pp_mgr
decision=$_pp_decision
status=$_pp_status
reason=$_pp_reason
detail=$(_upd_clean "$_pp_detail")
cli_stale=${_pp_cli:-0}
soft_ok=$_pp_soft_ok
EOF
  case "$_pp_status" in
    live_requested)
      echo "ui=- Update: only scripts, WebUI and the service changed - it applies live, no reboot"
      echo "ui=  ASB restarts its own service once the files are in place; your settings are kept" ;;
    pending_soft)
      if [ "$_pp_soft_ok" = 1 ]; then
        echo "ui=- Update: boot-stage files changed ($_pp_detail)"
        echo "ui=  Apply it with a quick userspace restart (ASB WebUI -> Apply) or reboot"
      else
        echo "ui=- Update: boot-stage files changed ($_pp_detail) - reboot to apply"
        echo "ui=  (the running ASB version cannot stop itself for a quick restart yet)"
      fi ;;
    pending_reboot)
      case "$_pp_reason" in
        overlay_changed|zygisk_or_init_changed)
          echo "ui=- Update changes mounted system/vendor files ($_pp_detail) - reboot to apply" ;;
        bind_payload_changed) echo "ui=- Update changes bound vendor files - reboot to apply" ;;
        no_hot_install) echo "ui=- This root manager has no live install - reboot to apply" ;;
        old_disabled) echo "ui=- ASB is disabled - the update stays disabled and applies at the next reboot" ;;
        *) echo "ui=- Reboot to apply the update ($_pp_reason)" ;;
      esac ;;
  esac
  echo "hot=$_pp_hot_req"
  return 0
}

# ---- hot (the live apply) ---------------------------------------------------------------

# The most recent dir ksud moved aside for this module, if it is still there.
_upd_trash_dir() {
  _td_best=""; _td_best_t=0
  for _td in "$TRASH_DIR"/"$MODID".*; do
    [ -d "$_td" ] && [ -f "$_td/module.prop" ] || continue
    [ "$(_upd_prop id "$_td/module.prop")" = "$MODID" ] || continue
    _td_t="${_td##*.}"
    case "$_td_t" in ''|*[!0-9]*) _td_t=0 ;; esac
    if [ -z "$_td_best" ] || [ "${#_td_t}" -gt "${#_td_best_t}" ] \
       || { [ "${#_td_t}" = "${#_td_best_t}" ] && [ "$_td_t" \> "$_td_best_t" ]; }; then
      _td_best="$_td"; _td_best_t="$_td_t"
    fi
  done
  [ -n "$_td_best" ] && echo "$_td_best"
}

# Write the key=value lines of a file through the config writer, like every runtime change:
# validated, atomic, and the durable snapshot follows.
_upd_write_keys() {
  _wk_f="$1"
  set --
  while IFS= read -r _wk_l; do
    [ -n "$_wk_l" ] && set -- "$@" "${_wk_l%%=*}" "${_wk_l#*=}"
  done < "$_wk_f"
  MODDIR="$MODDIR" ASB_CONFIG_STATE="$STATE_DIR" sh "$MODDIR/runtime/asb_config_safe.sh" \
    set-many --snapshot "$SNAPSHOT" "$@" >/dev/null 2>&1
}

# Settings changed in the OLD module dir between the installer's migration and the stop (a
# WebUI tap during the install): carry exactly those keys over. Only keys the installer itself
# migrates are carried; everything else in the new config stays as the installer wrote it.
_upd_carry_settings() {
  _cs_old="$1"; _cs_req="$MODDIR/.asb_update"
  _cs_n=0
  if [ -n "$_cs_old" ] && [ -f "$_cs_old/config/governor.conf" ] && [ -f "$_cs_req/old_governor.conf" ] \
     && [ -f "$MODDIR/config/governor.conf" ] && [ -s "$_cs_req/user_keys" ] \
     && ! cmp -s "$_cs_old/config/governor.conf" "$_cs_req/old_governor.conf"; then
    _cs_ch="$MODDIR/.asb_update/carry.$$"
    # The keys whose value in the old dir differs from what the installer migrated from.
    awk -v keysf="$_cs_req/user_keys" -v snapf="$_cs_req/old_governor.conf" '
      function kv(line,   k) { if (line !~ /^[ \t]*[A-Za-z_][A-Za-z0-9_]*=/) return ""; k = line; sub(/^[ \t]*/, "", k); sub(/=.*/, "", k); return k }
      BEGIN {
        while ((getline l < keysf) > 0) if (l != "") allow[l] = 1
        while ((getline l < snapf) > 0) { k = kv(l); if (k != "" && !(k in snap)) { v = l; sub(/^[^=]*=/, "", v); snap[k] = v } }
      }
      { k = kv($0); if (k == "" || (k in seen)) next; seen[k] = 1; v = $0; sub(/^[^=]*=/, "", v)
        if ((k in allow) && (!(k in snap) || snap[k] != v)) print k "=" v }
    ' "$_cs_old/config/governor.conf" > "$_cs_ch" 2>/dev/null
    _cs_n="$(awk 'NF' "$_cs_ch" 2>/dev/null | wc -l | tr -d ' ')"
    if [ "${_cs_n:-0}" -gt 0 ] 2>/dev/null; then
      _upd_write_keys "$_cs_ch" || _cs_n="failed"
    fi
    rm -f "$_cs_ch" 2>/dev/null
  fi
  _cs_p=0
  if [ -n "$_cs_old" ] && [ -f "$_cs_old/current_profile" ] && [ -f "$_cs_req/old_current_profile" ] \
     && ! cmp -s "$_cs_old/current_profile" "$_cs_req/old_current_profile"; then
    _cs_v="$(tr -d ' \r\n' < "$_cs_old/current_profile" 2>/dev/null)"
    case "$_cs_v" in
      stock|performance|battery|balanced|smart|none)
        printf '%s\n' "$_cs_v" > "$MODDIR/current_profile.asbcarry.$$" 2>/dev/null \
          && mv -f "$MODDIR/current_profile.asbcarry.$$" "$MODDIR/current_profile" 2>/dev/null && _cs_p=1 ;;
    esac
    rm -f "$MODDIR/current_profile.asbcarry.$$" 2>/dev/null
  fi
  echo "carried_keys=${_cs_n:-0} carried_profile=$_cs_p"
}

# First boot after an update that needed a restart: the WebUI wrote to the old module dir while
# the update was waiting, and that dir is gone now. Those choices are still in the durable
# snapshot, so the keys that moved there since the install are written to the new config - and
# only those: migrated values and new defaults stay as the installer wrote them. Both files are
# in the installer's key format, so nothing old-format can come back this way.
# "last" (service.sh) gives up for good after a failed write; post-fs-data leaves it one more try.
upd_boot_carry() {
  [ -f "$BASE" ] || return 0
  # The new version is not in place yet: this is still the old dir.
  [ -f "$STAGED/module.prop" ] && return 0
  [ -f "$MODDIR/config/governor.conf" ] || return 0
  if [ ! -s "$SNAPSHOT" ]; then rm -f "$BASE" 2>/dev/null; return 0; fi
  _bc_ch="$STATE_DIR/update_carry.$$"
  awk '
    function kv(line,   k) { if (line !~ /^[ \t]*[A-Za-z_][A-Za-z0-9_]*=/) return ""; k = line; sub(/^[ \t]*/, "", k); sub(/=.*/, "", k); return k }
    function val(line) { sub(/^[^=]*=/, "", line); gsub(/\r/, "", line); return line }
    FNR == 1 { f++ }
    f == 1 && FNR == 1 { n = split($0, a, " "); for (i = 2; i <= n; i++) allow[a[i]] = 1; next }
    { k = kv($0); if (k == "" || (f SUBSEP k) in seen) next; seen[f, k] = 1; v = val($0) }
    f == 1 { base[k] = v; next }
    f == 2 { live[k] = v; next }
    (k in allow) && (k in live) && v != "" && live[k] != v && (!(k in base) || base[k] != v) { print k "=" v }
  ' "$BASE" "$MODDIR/config/governor.conf" "$SNAPSHOT" > "$_bc_ch" 2>/dev/null
  _bc_n="$(awk 'NF' "$_bc_ch" 2>/dev/null | wc -l | tr -d ' ')"
  if [ "${_bc_n:-0}" -gt 0 ] 2>/dev/null; then
    # A lock left by the reboot must not hold up the boot for the writer's usual ten seconds.
    ASB_CONFIG_LOCK_WAIT_TICKS="${ASB_CONFIG_LOCK_WAIT_TICKS:-10}"; export ASB_CONFIG_LOCK_WAIT_TICKS
    if ! _upd_write_keys "$_bc_ch"; then
      if [ "${1:-}" != last ]; then rm -f "$_bc_ch" 2>/dev/null; echo "carried_keys=retry"; return 0; fi
      _bc_n=failed
    fi
  fi
  rm -f "$BASE" "$_bc_ch" 2>/dev/null
  _upd_state_set "carried_keys=${_bc_n:-0}"
  echo "carried_keys=${_bc_n:-0}"
  return 0
}

_upd_count() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | head -n 1; }

# 0 = the expected stack is up: the service ran and, when expected, exactly one governor.
# 2 = two governors. 1 = not (yet).
_upd_stack_ok() {
  _so_c="$(ASB_LC_MODDIR="$MODDIR" sh "$LIFECYCLE" count 2>/dev/null)"
  _so_g="$(_upd_count "$_so_c" governor)"; _so_s="$(_upd_count "$_so_c" service)"
  case "$_so_g" in ''|*[!0-9]*) _so_g=0 ;; esac
  case "$_so_s" in ''|*[!0-9]*) _so_s=0 ;; esac
  [ "$_so_g" -ge 2 ] && return 2
  if [ "$1" = 1 ]; then [ "$_so_g" = 1 ] && return 0; return 1; fi
  [ "$_so_s" -ge 1 ] && return 0
  [ "$_so_g" -ge 1 ] && return 0
  return 1
}

upd_hot() {
  _ht_req="$MODDIR/.asb_update/request"
  if [ ! -f "$_ht_req" ]; then
    echo "- ASB: no live-update request in this package; reboot to apply"
    return 0
  fi
  _ht_to="$(_upd_prop to_version "$_ht_req")"
  _ht_ts="$(_upd_prop ts "$_ht_req")"
  if [ "$(_upd_get ts)" != "$_ht_ts" ]; then
    # The state belongs to another install: rebuild the minimum this run needs.
    _upd_state_write <<EOF
ts=$_ht_ts
boot_id=$(_upd_boot_id)
from_version=$(_upd_clean "$(_upd_prop from_version "$_ht_req")")
to_version=$(_upd_clean "$_ht_to")
decision=live
status=live_requested
reason=runtime_only
EOF
  fi
  _upd_state_set "status=live_applying" "apply_boot_id=$(_upd_boot_id)" "apply_started=$(_upd_now)"
  echo "- ASB: applying $_ht_to live - stopping the running ASB service"
  _ht_before="$(ASB_LC_MODDIR="$MODDIR" sh "$LIFECYCLE" count 2>/dev/null)"
  _ht_gov="$(_upd_count "$_ht_before" governor)"
  case "$_ht_gov" in ''|*[!0-9]*) _ht_gov=0 ;; esac
  [ "$_ht_gov" -ge 1 ] && _ht_gov=1
  _ht_stop="$(ASB_LC_MODDIR="$MODDIR" sh "$LIFECYCLE" stop 2>&1)"
  _ht_rc=$?
  if [ "$_ht_rc" != 0 ] || ! printf '%s\n' "$_ht_stop" | grep -qx 'stop=ok'; then
    _ht_left="$(printf '%s\n' "$_ht_stop" | sed -n 's/^left=//p' | head -n 1)"
    _upd_state_set "status=live_failed" "fail_reason=stop_incomplete" "fail_detail=${_ht_left:-unknown}"
    echo "! ASB: the previous service did not stop completely (${_ht_left:-unknown}); nothing new was started"
    echo "! ASB: reboot to finish the update"
    return 0
  fi
  _ht_killed="$(printf '%s\n' "$_ht_stop" | sed -n 's/.*killed=\([0-9]*\).*/\1/p' | head -n 1)"
  # A lease lock is held for milliseconds; one that is still there after the stop belonged
  # to a process that is gone (KILL skips its trap).
  if [ -d "$ARBITER_LOCK" ]; then
    _ht_i=0
    while [ -d "$ARBITER_LOCK" ] && [ "$_ht_i" -lt 30 ]; do sleep 0.1 2>/dev/null || sleep 1; _ht_i=$((_ht_i + 1)); done
    [ -d "$ARBITER_LOCK" ] && rmdir "$ARBITER_LOCK" 2>/dev/null
  fi
  _ht_carry="$(_upd_carry_settings "$(_upd_trash_dir)")"
  # Carried here already; after a failed write the next boot tries again from the snapshot.
  case "$_ht_carry" in *failed*) ;; *) rm -f "$BASE" 2>/dev/null ;; esac
  # The read-only boot probes post-fs-data runs before the service: the new service and
  # governor may read fields an older probe did not write.
  # Bounded: ksud stops waiting for this script after 30 s.
  _ht_to_cmd=""; command -v timeout >/dev/null 2>&1 && _ht_to_cmd="timeout 10"
  [ -r "$MODDIR/runtime/asb_device_pack_manifest.sh" ] && \
    $_ht_to_cmd sh "$MODDIR/runtime/asb_device_pack_manifest.sh" >/dev/null 2>&1
  if [ -r "$MODDIR/runtime/asb_capabilities.sh" ]; then
    mkdir -p "$STATE_DIR" 2>/dev/null
    $_ht_to_cmd sh "$MODDIR/runtime/asb_capabilities.sh" probe > "$STATE_DIR/capabilities.last" 2>&1
  fi
  # The new dir ships no Zygisk runtime files (policy, classes, screenshot.policy, wifi_view.policy, dormant);
  # post-fs-data's sync writes them at boot, so write them here from the carried settings.
  [ -r "$MODDIR/runtime/asb_zygisk.sh" ] && ASB_ZYGISK_MODDIR="$MODDIR" ASB_ZYGISK_DIR="$STATE_DIR/zygisk_observer" \
    ASB_SCREENSHOT_STATE_DIR="$STATE_DIR/screenshot_fix" ASB_WIFI_VIEW_STATE_DIR="$STATE_DIR/wifi_view" $_ht_to_cmd sh "$MODDIR/runtime/asb_zygisk.sh" sync >/dev/null 2>&1
  _ht_start="$(ASB_LC_MODDIR="$MODDIR" sh "$LIFECYCLE" start 2>&1)"
  if ! printf '%s\n' "$_ht_start" | grep -q '^started_pid='; then
    _upd_state_set "status=live_failed" "fail_reason=service_not_started" "fail_detail=$(printf '%s' "$_ht_start" | head -n 1)"
    echo "! ASB: the new service could not be started - reboot to finish the update"
    return 0
  fi
  _upd_state_set "gov_expected=$_ht_gov" "stop_killed=${_ht_killed:-0}" "$(printf '%s' "$_ht_carry" | cut -d' ' -f1)" "$(printf '%s' "$_ht_carry" | cut -d' ' -f2)"
  _ht_t=0
  _ht_res=1
  while [ "$_ht_t" -lt "$VERIFY_S" ]; do
    sleep 1
    _ht_t=$((_ht_t + 1))
    _upd_stack_ok "$_ht_gov"; _ht_res=$?
    [ "$_ht_res" = 1 ] || break
  done
  rm -rf "$MODDIR/.asb_update" 2>/dev/null
  case "$_ht_res" in
    0)
      _upd_state_set "status=live_active" "applied=$(_upd_now)"
      echo "- ASB: $_ht_to is active - no reboot needed"
      [ "$(_upd_get cli_stale)" = 1 ] && \
        echo "  (the terminal command asbdiag shows the previous version until the next restart; the WebUI's asbdiag is current)"
      ;;
    2)
      _upd_state_set "status=live_failed" "fail_reason=two_governors"
      echo "! ASB: two governors are running - reboot to finish the update" ;;
    *)
      echo "- ASB: the new service is starting; the governor is not up yet - the WebUI shows the result"
      ( exec </dev/null >/dev/null 2>&1; sh "$MODDIR/runtime/asb_update_apply.sh" hot-verify "$_ht_ts" ) &
      ;;
  esac
  return 0
}

upd_hot_verify() {
  _hv_ts="$1"
  _hv_gov="$(_upd_get gov_expected)"
  _hv_t=0
  while [ "$_hv_t" -lt "$LATE_VERIFY_S" ]; do
    [ "$(_upd_get ts)" = "$_hv_ts" ] && [ "$(_upd_get status)" = live_applying ] || return 0
    _upd_stack_ok "${_hv_gov:-0}"
    case $? in
      0) _upd_state_set "status=live_active" "applied=$(_upd_now)"; return 0 ;;
      2) _upd_state_set "status=live_failed" "fail_reason=two_governors"; return 0 ;;
    esac
    sleep 2
    _hv_t=$((_hv_t + 2))
  done
  [ "$(_upd_get ts)" = "$_hv_ts" ] && [ "$(_upd_get status)" = live_applying ] && \
    _upd_state_set "status=live_failed" "fail_reason=governor_not_started"
  return 0
}

# ---- quick restart ----------------------------------------------------------------------

_upd_ksud() {
  if [ -n "${ASB_UPD_KSUD:-}" ]; then echo "$ASB_UPD_KSUD"; return 0; fi
  [ -x /data/adb/ksud ] && { echo /data/adb/ksud; return 0; }
  command -v ksud 2>/dev/null
}
_upd_soft_capable() {
  _sc_k="$(_upd_ksud)"
  [ -n "$_sc_k" ] && "$_sc_k" soft-reboot --help >/dev/null 2>&1
}

# KernelSU's quick restart runs <module>/emulated-soft-reboot.sh first; the stack stops here so
# the boot stages that follow start exactly one new one.
upd_soft_restart() {
  ASB_LC_MODDIR="$MODDIR" sh "$LIFECYCLE" stop --once >/dev/null 2>&1
  [ -f "$STATE" ] && _upd_state_set "soft_restart_ts=$(_upd_now)"
  return 0
}

upd_soft_apply() {
  _sa_view="$(upd_status | sed -n 's/^view=//p')"
  if [ "$_sa_view" != pending_soft ]; then echo "requested=0 reason=not_pending_soft"; return 1; fi
  _sa_k="$(_upd_ksud)"
  if [ -z "$_sa_k" ] || ! "$_sa_k" soft-reboot --help >/dev/null 2>&1; then echo "requested=0 reason=no_soft_reboot"; return 1; fi
  ( "$_sa_k" soft-reboot </dev/null >/dev/null 2>&1 & )
  echo "requested=1"
  return 0
}

# ---- status ------------------------------------------------------------------------------

upd_status() {
  if [ ! -f "$STATE" ]; then echo "view=none"; return 0; fi
  _st_status="$(_upd_get status)"; _st_ts="$(_upd_get ts)"; _st_boot="$(_upd_get boot_id)"
  _st_to="$(_upd_get to_version)"; _st_dec="$(_upd_get decision)"; _st_reason="$(_upd_get reason)"
  _st_now="$(_upd_now)"; _st_cur="$(_upd_boot_id)"
  case "$_st_ts" in ''|*[!0-9]*) _st_ts=0 ;; esac
  _st_age=$((_st_now - _st_ts))
  _st_same=0; [ -n "$_st_boot" ] && [ "$_st_boot" = "$_st_cur" ] && _st_same=1
  _st_inst="$(_upd_prop version "$MODDIR/module.prop")"
  _st_soft="$(_upd_get soft_restart_ts)"
  case "$_st_soft" in ''|*[!0-9]*) _st_soft=0 ;; esac
  _st_view=none
  case "$_st_status" in
    live_requested)
      if [ "$_st_same" = 1 ]; then
        if [ -f "$STAGED/module.prop" ] && [ "$(_upd_prop version "$STAGED/module.prop")" = "$_st_to" ]; then
          _st_view=pending_reboot; _st_reason=manager_fallback
        elif [ "$_st_age" -gt 120 ]; then
          _st_view=pending_reboot; _st_reason=hot_script_not_run
        else
          _st_view=live_applying
        fi
      fi ;;
    live_applying)
      if [ "$_st_same" = 1 ]; then
        _st_view=live_applying
        [ "$_st_age" -gt $((LATE_VERIFY_S + VERIFY_S + 120)) ] && { _st_view=live_failed; _st_reason=verify_timeout; }
      fi ;;
    live_active) [ "$_st_same" = 1 ] && _st_view=live_active ;;
    live_failed) [ "$_st_same" = 1 ] && { _st_view=live_failed; _st_reason="$(_upd_get fail_reason)"; } ;;
    pending_soft|pending_reboot)
      if [ "$_st_same" != 1 ]; then
        [ -n "$_st_to" ] && [ "$_st_inst" = "$_st_to" ] && _st_view=applied_reboot
      elif [ "$_st_soft" -gt "$_st_ts" ] && [ "$_st_inst" = "$_st_to" ]; then
        if [ "$_st_dec" = reboot ]; then _st_view=reboot_still_needed; else _st_view=applied_soft; fi
      elif [ "$_st_status" = pending_soft ] && [ "$(_upd_get soft_ok)" = 1 ] && _upd_soft_capable; then
        _st_view=pending_soft
      else
        _st_view=pending_reboot
        [ "$_st_status" = pending_soft ] && [ "$(_upd_get soft_ok)" != 1 ] && _st_reason=running_version_cannot_quick_restart
      fi ;;
  esac
  echo "view=$_st_view"
  echo "ts=$_st_ts"
  echo "from_version=$(_upd_get from_version)"
  echo "to_version=$_st_to"
  echo "decision=$_st_dec"
  echo "reason=$_st_reason"
  echo "detail=$(_upd_get detail)"
  echo "cli_stale=$(_upd_get cli_stale)"
  echo "carried_keys=$(_upd_get carried_keys)"
}

upd_status_line() {
  _sl="$(upd_status)"
  _sl_v="$(printf '%s\n' "$_sl" | sed -n 's/^view=//p')"
  [ -f "$STATE" ] || { echo "no update recorded yet"; return 0; }
  _sl_from="$(_upd_get from_version)"; _sl_to="$(_upd_get to_version)"
  _sl_r="$(printf '%s\n' "$_sl" | sed -n 's/^reason=//p')"
  _sl_d="$(printf '%s\n' "$_sl" | sed -n 's/^detail=//p')"
  _sl_when="$(date -d "@$(_upd_get ts)" '+%Y-%m-%d %H:%M' 2>/dev/null || _upd_get ts)"
  _sl_c="$(_upd_get carried_keys)"
  case "$_sl_c" in
    ''|0) _sl_c="" ;;
    failed) _sl_c="; settings changed before the restart could NOT be carried over" ;;
    *) _sl_c="; $_sl_c setting(s) changed before the restart were carried over" ;;
  esac
  _sl_head="${_sl_from:-?} -> ${_sl_to:-?} ($_sl_when)"
  case "$_sl_v" in
    live_active) echo "$_sl_head: applied live, no restart (runtime files only)$([ "$(_upd_get cli_stale)" = 1 ] && echo '; /system/bin/asbdiag is the previous copy until a restart')" ;;
    live_applying) echo "$_sl_head: live apply in progress" ;;
    live_failed) echo "$_sl_head: live apply FAILED ($_sl_r) - reboot to finish" ;;
    pending_soft) echo "$_sl_head: pending - a quick userspace restart applies it ($_sl_r${_sl_d:+: $_sl_d})" ;;
    pending_reboot) echo "$_sl_head: pending - reboot needed ($_sl_r${_sl_d:+: $_sl_d})" ;;
    applied_soft) echo "$_sl_head: applied by a quick userspace restart ($_sl_r)$_sl_c" ;;
    reboot_still_needed) echo "$_sl_head: moved in by a quick restart, but it changes mounted files - full reboot still needed ($_sl_r${_sl_d:+: $_sl_d})" ;;
    applied_reboot) echo "$_sl_head: applied by reboot ($(_upd_get decision): $_sl_r${_sl_d:+: $_sl_d})$_sl_c" ;;
    *)
      case "$(_upd_get status)" in
        first_install) echo "$_sl_head: first install" ;;
        live_active|live_failed|live_applying|live_requested) echo "$_sl_head: $(_upd_get status) in an earlier boot" ;;
        *) echo "$_sl_head: $(_upd_get status)" ;;
      esac ;;
  esac
}

case "${1:-}" in
  prepare)      upd_prepare ;;
  binds-digest) upd_binds_digest ;;
  classify)     upd_classify "${2:?old dir}" "${3:?new dir}" ;;
  digest)       _upd_digest "${2:?dir}" ;;
  hot)          upd_hot ;;
  boot-carry)   upd_boot_carry "${2:-}" ;;
  hot-verify)   upd_hot_verify "${2:-}" ;;
  soft-restart) upd_soft_restart ;;
  soft-apply)   upd_soft_apply ;;
  status)       if [ "${2:-}" = --line ]; then upd_status_line; else upd_status; fi ;;
  *) echo "usage: asb_update_apply.sh prepare|binds-digest|classify OLD NEW|digest DIR|hot|boot-carry [last]|hot-verify TS|soft-restart|soft-apply|status [--line]" >&2; exit 64 ;;
esac
