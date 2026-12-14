#!/system/bin/sh
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
PASSPORT="${ASB_PROBE_PASSPORT:-$MODDIR/runtime/asb_tweak_passport.tsv}"
STATE="${ASB_PROBE_STATE:-/data/adb/asb/tweak_probe.tsv}"
CONF="${ASB_PROBE_CONF:-$MODDIR/config/governor.conf}"
LOCK="$STATE.lock"
[ -r "$MODDIR/runtime/asb_settings.sh" ] && . "$MODDIR/runtime/asb_settings.sh"

asb_probe_setting() {
  command -v asb_set_ok >/dev/null 2>&1 || { echo 'absent|settings_helper_missing'; return 1; }
  asb_set_ok >/dev/null 2>&1 || { echo 'absent|settings_unavailable'; return 1; }
  _pb_ns="$1" _pb_key="$2" _pb_fb="${3:-}"
  case "$_pb_ns" in system|secure|global) ;; *) echo 'error|bad_namespace'; return 1 ;; esac
  _pb_orig="$(asb_setting_read_baseline "$_pb_ns" "$_pb_key")" || { echo 'error|read_failed'; return 1; }
  [ -n "$_pb_orig" ] || _pb_orig=null
  if [ "$_pb_orig" = null ]; then
    [ -n "$_pb_fb" ] || { echo 'absent|key_absent'; return 1; }
    _pb_try="$_pb_fb"
  else
    _pb_try="$_pb_orig"
  fi
  if ! asb_set_put "$_pb_ns" "$_pb_key" "$_pb_try" >/dev/null 2>&1; then
    [ "$_pb_orig" = null ] && asb_set_del "$_pb_ns" "$_pb_key" >/dev/null 2>&1
    echo 'rejected|readback_mismatch'
    return 1
  fi
  if [ "$_pb_orig" = null ]; then
    asb_set_del "$_pb_ns" "$_pb_key" >/dev/null 2>&1
    _pb_back="$(asb_setting_read_baseline "$_pb_ns" "$_pb_key")"
    case "$_pb_back" in null|'') ;; *) echo 'restore_failed|delete_not_kept'; return 1 ;; esac
  fi
  echo 'ok|readback'
}

asb_probe_any() {
  command -v asb_set_ok >/dev/null 2>&1 || { echo 'absent|settings_helper_missing'; return 1; }
  asb_set_ok >/dev/null 2>&1 || { echo 'absent|settings_unavailable'; return 1; }
  _pa_ns="$1" _pa_keys="$2"
  _pa_old="$IFS"; IFS=,
  set -- $_pa_keys
  IFS="$_pa_old"
  for _pa_k in "$@"; do
    _pa_v="$(asb_setting_read_baseline "$_pa_ns" "$_pa_k")" || continue
    case "$_pa_v" in null|'') ;; *) echo 'ok|key_present'; return 0 ;; esac
  done
  echo 'absent|key_absent'
  return 1
}

asb_probe_node() {
  _pn="$1"
  [ -e "$_pn" ] || { echo 'absent|no_node'; return 1; }
  [ -r "$_pn" ] || { echo 'absent|not_readable'; return 1; }
  _pn_cur="$(head -n 1 "$_pn" 2>/dev/null | tr -d '\r')" || { echo 'absent|not_readable'; return 1; }
  [ -n "$_pn_cur" ] || { echo 'absent|empty_read'; return 1; }
  [ -w "$_pn" ] || { echo 'rejected|read_only'; return 1; }
  printf '%s\n' "$_pn_cur" > "$_pn" 2>/dev/null || { echo 'rejected|write_refused'; return 1; }
  _pn_back="$(head -n 1 "$_pn" 2>/dev/null | tr -d '\r')"
  [ "$_pn_back" = "$_pn_cur" ] || { echo 'mismatch|readback_differs'; return 1; }
  echo 'ok|readback'
}

asb_probe_cmd() {
  _pc_script="$1"; shift
  case "$_pc_script" in ''|*/*|*..*) echo 'error|bad_script'; return 1 ;; esac
  [ -f "$MODDIR/runtime/$_pc_script" ] || { echo 'absent|helper_missing'; return 1; }
  _pc_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/$_pc_script" "$@" 2>/dev/null | tail -n 1)"
  _pc_rc=$?
  case "$_pc_out" in
    ok\|*) echo "$_pc_out"; return 0 ;;
    absent\|*|rejected\|*|mismatch\|*|restore_failed\|*) echo "$_pc_out"; return 1 ;;
  esac
  [ "$_pc_rc" = 0 ] && [ -z "$_pc_out" ] && { echo 'ok|helper'; return 0; }
  echo 'error|helper_answer'
  return 1
}

asb_probe_conf() {
  [ -r "$CONF" ] || { echo 'absent|no_config'; return 1; }
  case "$1" in ''|*[!A-Za-z0-9_]*) echo 'error|bad_key'; return 1 ;; esac
  echo 'ok|asb_setting'
}

asb_probe_part() {
  _pp="$1"
  _pp_kind="${_pp%%:*}"; _pp_rest="${_pp#*:}"
  case "$_pp_kind" in
    setting)
      _pp_ns="${_pp_rest%%:*}"; _pp_rest="${_pp_rest#*:}"
      _pp_key="${_pp_rest%%:*}"; _pp_fb=""
      [ "$_pp_key" = "$_pp_rest" ] || _pp_fb="${_pp_rest#*:}"
      asb_probe_setting "$_pp_ns" "$_pp_key" "$_pp_fb" ;;
    any)
      asb_probe_any "${_pp_rest%%:*}" "${_pp_rest#*:}" ;;
    node) asb_probe_node "$_pp_rest" ;;
    cmd)
      _pp_old="$IFS"; IFS=' '
      set -- $_pp_rest
      IFS="$_pp_old"
      asb_probe_cmd "$@" ;;
    conf) asb_probe_conf "$_pp_rest" ;;
    *) echo 'error|bad_probe'; return 1 ;;
  esac
}

asb_probe_spec() {
  _ps_spec="$1"
  _ps_last='ok|empty'
  while [ -n "$_ps_spec" ]; do
    _ps_one="${_ps_spec%%+*}"
    if [ "$_ps_one" = "$_ps_spec" ]; then _ps_spec=""; else _ps_spec="${_ps_spec#*+}"; fi
    _ps_last="$(asb_probe_part "$_ps_one")" || { echo "$_ps_last"; return 1; }
  done
  echo "$_ps_last"
}

_probe_fp() {
  if [ -n "${ASB_PROBE_FP:-}" ]; then printf '%s' "$ASB_PROBE_FP"; return; fi
  getprop ro.build.fingerprint 2>/dev/null | tr -d '\r\n|'
}
# test53: a verdict also depends on the check helpers (touch_rate learned nodes 182/184 with the
# passport unchanged and stayed "node_unsupported"), so the module build is part of the key.
_probe_sum() { { cat "$PASSPORT"; grep -E '^version(Code)?=' "$MODDIR/module.prop"; } 2>/dev/null | cksum | awk '{print $1}'; }
_probe_rows() { grep -v '^[[:space:]]*#' "$PASSPORT" 2>/dev/null | grep '|'; }

_probe_run() {
  [ -r "$PASSPORT" ] || { echo 'probe|error|no_passport'; return 1; }
  mkdir -p "${STATE%/*}" 2>/dev/null
  mkdir "$LOCK" 2>/dev/null || { echo 'probe|busy|'; return 0; }
  trap 'rmdir "$LOCK" 2>/dev/null' EXIT HUP INT TERM
  _pr_only=" $* "
  _pr_tmp="$STATE.tmp.$$"
  printf '#fp=%s|passport=%s|time=%s\n' "$(_probe_fp)" "$(_probe_sum)" "$(date +%s 2>/dev/null)" > "$_pr_tmp" || { rmdir "$LOCK" 2>/dev/null; return 1; }
  _probe_rows | while IFS='|' read -r _pr_id _pr_keys _pr_grp _pr_spec _pr_rev _pr_test; do
    [ -n "$_pr_id" ] || continue
    if [ "$_pr_only" != "  " ] && [ "${_pr_only#* $_pr_id }" = "$_pr_only" ]; then
      _pr_old="$(awk -F'|' -v id="$_pr_id" '$1==id {print; exit}' "$STATE" 2>/dev/null)"
      [ -n "$_pr_old" ] && { printf '%s\n' "$_pr_old" >> "$_pr_tmp"; continue; }
    fi
    _pr_res="$(asb_probe_spec "$_pr_spec")"
    printf '%s|%s|%s\n' "$_pr_id" "$_pr_res" "$(date +%s 2>/dev/null)" >> "$_pr_tmp"
  done
  mv -f "$_pr_tmp" "$STATE" 2>/dev/null
  rmdir "$LOCK" 2>/dev/null
  trap - EXIT HUP INT TERM
  _probe_status
}

_probe_fresh() {
  [ -s "$STATE" ] || { echo missing; return 1; }
  _pf_head="$(head -n 1 "$STATE")"
  case "$_pf_head" in "#fp=$(_probe_fp)|passport=$(_probe_sum)|"*) echo fresh; return 0 ;; esac
  case "$_pf_head" in "#fp=$(_probe_fp)|"*) echo passport; return 1 ;; esac
  echo firmware
  return 1
}

_probe_status() {
  _st_f="$(_probe_fresh)"
  if [ "$_st_f" = fresh ]; then echo 'probe|fresh|'; else echo "probe|stale|$_st_f"; fi
  _probe_rows | while IFS='|' read -r _st_id _st_keys _st_grp _st_spec _st_rev _st_test; do
    [ -n "$_st_id" ] || continue
    _st_row="$(awk -F'|' -v id="$_st_id" '$1==id {print $2 "|" $3; exit}' "$STATE" 2>/dev/null)"
    [ -n "$_st_row" ] || _st_row='unprobed|'
    printf 'tweak|%s|%s|%s\n' "$_st_id" "$_st_row" "$_st_keys"
  done
}

_probe_check() {
  _pk="$(awk -F'|' -v id="$1" '$1==id {print $2; exit}' "$STATE" 2>/dev/null)"
  [ "$_pk" = ok ]
}

case "${1:-status}" in
  status) _probe_status ;;
  run) shift; _probe_run "$@" ;;
  boot)
    _probe_fresh >/dev/null 2>&1 || { _probe_run >/dev/null 2>&1; exit 0; }
    # 14.12 (L-ab6602 group log): a read-only audio probe that ran before the DSP library was
    # mounted (hot install) kept "no_dsp_library" until the next update. Re-check those at boot.
    _pb_ids="$(awk -F'|' '$2=="absent" && $3 ~ /^(no_dsp_library|library_predates_ring_eq|attacher_predates_ring_eq|no_maker_effect|attacher_predates_ring_vendor)$/ {printf "%s ", $1}' "$STATE" 2>/dev/null)"
    [ -n "$_pb_ids" ] && _probe_run $_pb_ids >/dev/null 2>&1
    ;;
  check) _probe_check "${2:-}" ;;
  spec) asb_probe_spec "${2:-}" ;;
  lib) : ;;
  *) echo 'usage: asb_probe.sh status|run [id...]|boot|check <id>|spec <probe>' >&2; exit 2 ;;
esac
