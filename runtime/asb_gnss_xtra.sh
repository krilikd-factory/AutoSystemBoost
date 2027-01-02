#!/system/bin/sh
# Slow GPS fix: the XTRA certificate path experiment (plan 4 L3, Infirmary, off until started).
#
#   asb_gnss_xtra.sh status    what gps.conf says, whether the fix is offered, A/B numbers
#   asb_gnss_xtra.sh apply     start: record "before" TTFF, take effect from the next boot
#   asb_gnss_xtra.sh undo      stop: the stock file again from the next boot
#   asb_gnss_xtra.sh boot      post-fs-data: bind the patched copy (only while started)
#   asb_gnss_xtra.sh booted    service.sh after boot_completed: clear the boot fuse
#   asb_gnss_xtra.sh fixfile F installer: bring a copied gps.conf in line with the state
#
# A tester found that the gps.conf of a OnePlus 15 (ColorOS 17) points XTRA_CA_PATH at a
# directory that does not exist, so the GNSS stack may not verify the XTRA/PSDS download and
# every first fix starts cold. The same key holds /system/etc/security/cacerts on Pixel builds.
# That this is the cause is not proven, so this is an A/B experiment: it is offered only when
# the configured directory is missing on a ColorOS/OxygenOS build, records the platform's own
# time-to-first-fix numbers of the boot it was started in, and shows them next to the numbers
# of the boots that follow.
#
# How it changes the file: post-fs-data runs before the GNSS HAL starts. There a copy of the
# live gps.conf, with only the XTRA_CA_PATH value replaced, is bind-mounted over that file,
# with the file's own SELinux label, and read back. The copy is rebuilt from the live file on
# every boot, so a system update cannot be overwritten by an old copy; if the live file no
# longer holds the recorded value the bind is skipped ("stale"). A boot that starts with the
# bind and does not reach boot_completed trips a fuse: the next boot skips it ("fused").
# The module's own gps.conf copies (location tuning) get the same one-line change, so the
# layer that wins carries it either way. Undo and uninstall give back the recorded value.
# Only gps.conf paths and TTFF statistics are read; never a position.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
D="${ASB_GX_DIR:-/data/adb/asb/gnss_xtra}"
STATE="$D/state"
PAY="$D/gps.conf"
PEND="$D/pending"
BLOCKF="${ASB_GX_BLOCK:-/data/adb/asb/vendor_overlay_blocked}"
LOGF="$D/log"
CONFS="${ASB_GPS_CONFS:-/odm/etc/gps.conf /vendor/etc/gps.conf /vendor/odm/etc/gps.conf /system/etc/gps.conf}"
R="${ASB_GNSS_ROOT:-}"
CA_NEW_LIST="${ASB_GX_CA_LIST:-/system/etc/security/cacerts /apex/com.android.conscrypt/cacerts}"

_log() {
  mkdir -p "$D" 2>/dev/null
  printf '%s %s\n' "$(date '+%m-%d %H:%M:%S' 2>/dev/null)" "$1" >> "$LOGF" 2>/dev/null
  [ "$(wc -l < "$LOGF" 2>/dev/null)" -gt 120 ] 2>/dev/null && { tail -n 60 "$LOGF" > "$LOGF.t" && mv -f "$LOGF.t" "$LOGF"; }
}
_sv() { sed -n "s/^$1=//p" "$STATE" 2>/dev/null | head -n 1; }
_clean() { tr -d '\r ' | tr -cd 'A-Za-z0-9/._-' | cut -c1-120; }
_xval() { sed -n 's/^[[:space:]]*XTRA_CA_PATH[[:space:]]*=[[:space:]]*//p' "$1" 2>/dev/null | head -n 1 | _clean; }
_oplus() { [ -n "$(getprop ro.build.version.oplusrom 2>/dev/null)$(getprop ro.build.version.oplusrom.display 2>/dev/null)" ]; }
_certs() { ls "$R$1" 2>/dev/null | grep -c .; }

# SUSFS st_dev/mnt_id alignment for the bound gps.conf, mirroring asb_odm_rebind.sh's bind owners.
# A bind points the path at a payload on /data (f2fs, dm-NN), so a non-root stat() reports a device
# that differs from the file's /odm|/vendor neighbours - a st_dev "mount detector" flags exactly
# that. add_sus_kstat snapshots the genuine inode BEFORE the bind, update_sus_kstat re-applies it
# AFTER, so a non-su stat() on the bound path keeps the partition dev+ino. The CLI (ksu_susfs) is
# present only on a SUSFS setup; a call on any other kernel just no-ops. ASB_GX_SUSFS=0 turns the
# hider off, ASB_GX_KSTAT=0 only the kstat snapshot.
_SUS=""
_sus_cli() {
  [ -n "$_SUS" ] && { [ "$_SUS" = off ] && return 1; return 0; }
  for _sc in "${ASB_KSU_SUSFS:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/ksu_susfs" ksu_susfs; do
    [ -n "$_sc" ] && command -v "$_sc" >/dev/null 2>&1 && { _SUS="$_sc"; return 0; }
  done
  _SUS=off; return 1
}
_SUS_SUBS=""
_sus_can() {
  _sus_cli || return 1
  [ -n "$_SUS_SUBS" ] || _SUS_SUBS=" $("$_SUS" 2>&1 | sed -n 's/^    \([a-z_]*\).*/\1/p' | tr '\n' ' ') "
  case "$_SUS_SUBS" in *" $1 "*) return 0 ;; esac
  return 1
}
_sus_hide() {   # $1 = mountpoint just bound (mnt_id hiding; SUSFS 2.x has no add_sus_mount -> no-op)
  [ -n "$1" ] || return 0
  [ "${ASB_GX_SUSFS:-1}" = 0 ] && return 0
  _sus_cli || return 0
  _sus_can add_sus_mount || { _log "action=gnss_sus_hide target=$1 result=no_add_sus_mount"; return 0; }
  if "$_SUS" add_sus_mount "$1" >/dev/null 2>&1; then _log "action=gnss_sus_hide target=$1 result=hidden"
  else _log "action=gnss_sus_hide target=$1 result=failed"; fi
  return 0
}
_sus_kstat_pre() {   # $1 = target, while the path is still the original inode (not yet bound)
  [ -n "$1" ] || return 0
  [ "${ASB_GX_SUSFS:-1}" = 0 ] && return 0
  [ "${ASB_GX_KSTAT:-1}" = 0 ] && return 0
  _sus_cli || return 0
  if "$_SUS" add_sus_kstat "$1" >/dev/null 2>&1; then _log "action=gnss_sus_kstat target=$1 result=snapshot"
  else _log "action=gnss_sus_kstat target=$1 result=snapshot_failed"; fi
  return 0
}
_sus_kstat_post() {   # $1 = target, after a successful bind
  [ -n "$1" ] || return 0
  [ "${ASB_GX_SUSFS:-1}" = 0 ] && return 0
  [ "${ASB_GX_KSTAT:-1}" = 0 ] && return 0
  _sus_cli || return 0
  if "$_SUS" update_sus_kstat "$1" >/dev/null 2>&1; then _log "action=gnss_sus_kstat target=$1 result=applied"
  else _log "action=gnss_sus_kstat target=$1 result=apply_failed"; fi
  return 0
}

# NoMount as the metamodule: it serves the module's own gps.conf copy to every process without a
# mount, so when that copy carries the new value the bind adds nothing but a mount in front of it.
_nomount() {
  _mm="${ASB_GX_META:-/data/adb/metamodule}"
  [ -f "$_mm/module.prop" ] && [ ! -e "$_mm/disable" ] && [ ! -e "$_mm/remove" ] && [ ! -e "$MODDIR/skip_mount" ] || return 1
  grep -qi '^id=.*nomount' "$_mm/module.prop" 2>/dev/null || return 1
  for _nc in "${ASB_NM:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/nm" "${ASB_ADB_DIR:-/data/adb}/ap/bin/nm"; do
    [ -n "$_nc" ] && [ -x "$_nc" ] && return 0
  done
  return 1
}

# The first gps.conf that sets XTRA_CA_PATH: "file value".
_source() {
  for _f in $CONFS; do
    [ -f "$_f" ] || continue
    _v="$(_xval "$_f")"
    [ -n "$_v" ] && { echo "$_f $_v"; return 0; }
  done
  return 1
}
_ca_new() {
  for _c in $CA_NEW_LIST; do
    [ "$(_certs "$_c")" -gt 0 ] 2>/dev/null && { echo "$_c"; return 0; }
  done
  return 1
}

# TTFF statistics of this boot from the location service: "mean samples fail_pct".
_ttff() {
  _l="$(dumpsys location 2>/dev/null | tr -d '\r' | grep -iE 'ttff|location failure' | head -n 12)"
  _m="$(printf '%s\n' "$_l" | grep -i ttff | grep -i mean | grep -oE '[0-9]+(\.[0-9]+)?' | head -n 1)"
  _n="$(printf '%s\n' "$_l" | grep -i ttff | grep -iE 'number|count|reports|samples' | grep -oE '[0-9]+' | tail -n 1)"
  _p="$(printf '%s\n' "$_l" | grep -i 'location failure' | grep -oE '[0-9]+(\.[0-9]+)?' | head -n 1)"
  echo "${_m:-unknown} ${_n:-unknown} ${_p:-unknown}"
}

# Replace the XTRA_CA_PATH value $2 by $3 in file $1 (only that line, only that value).
_swap() {
  [ -f "$1" ] || return 0
  [ "$(_xval "$1")" = "$2" ] || return 0
  _sw="$1.gx.$$"
  awk -v o="$2" -v n="$3" '
    !done && /^[[:space:]]*XTRA_CA_PATH[[:space:]]*=/ {
      v = $0; sub(/^[^=]*=[[:space:]]*/, "", v); sub(/[[:space:]\r]*$/, "", v)
      if (v == o) { p = $0; sub(/=.*/, "", p); print p "=" n; done = 1; next }
    }
    { print }' "$1" > "$_sw" 2>/dev/null && [ -s "$_sw" ] && cat "$_sw" > "$1"
  rm -f "$_sw"
}
_module_copies() {
  for _m in "$MODDIR/system/vendor/etc/gps.conf" "$MODDIR/system/odm/etc/gps.conf" "$MODDIR/system/vendor/odm/etc/gps.conf"; do
    [ -f "$_m" ] && echo "$_m"
  done
}

_status() {
  _oplus && echo "rom=oplus" || echo "rom=other"
  _s="$(_source)"
  if [ -n "$_s" ]; then
    _f="${_s%% *}"; _v="${_s#* }"
    echo "source=$_f"; echo "ca_path=$_v"
    [ -d "$R$_v" ] && echo "ca_exists=yes certs=$(_certs "$_v")" || echo "ca_exists=no"
  else
    echo "ca_path=unset"
  fi
  _n="$(_ca_new)"; echo "ca_new=${_n:-none}"
  _on="$(_sv on)"
  if [ "$_on" = 1 ]; then
    if [ -f "$D/fused" ]; then echo "state=fused"
    elif [ -f "$D/stale" ]; then echo "state=stale"
    elif [ -n "$_s" ] && [ "${_s#* }" = "$(_sv new)" ]; then echo "state=active"
    elif [ -f "$BLOCKF" ]; then echo "state=fused"
    else echo "state=after_reboot"; fi
  else
    echo "state=off"
  fi
  # Offered: an Oppo-family ROM, the configured directory missing, a replacement present.
  if [ "$_on" != 1 ] && _oplus && [ -n "$_s" ] && [ ! -d "$R${_s#* }" ] && [ -n "$_n" ]; then echo "offer=yes"; else echo "offer=no"; fi
  if [ -n "$(_sv a_at)" ]; then
    echo "a_mean=$(_sv a_mean) a_samples=$(_sv a_samples) a_fail=$(_sv a_fail)"
    set -- $(_ttff)
    echo "now_mean=$1 now_samples=$2 now_fail=$3"
  fi
}

_apply() {
  [ "$(_sv on)" = 1 ] && { echo "result=already"; return 0; }
  _oplus || { echo "result=not_oplus"; return 0; }
  _s="$(_source)" || { echo "result=no_conf"; return 0; }
  _f="${_s%% *}"; _v="${_s#* }"
  [ -d "$R$_v" ] && { echo "result=not_needed"; return 0; }
  _n="$(_ca_new)" || { echo "result=no_certs"; return 0; }
  mkdir -p "$D" 2>/dev/null || { echo "result=write_failed"; return 1; }
  set -- $(_ttff)
  rm -f "$D/fused" "$D/stale" "$PEND" 2>/dev/null
  { echo "on=1"; echo "target=$_f"; echo "orig=$_v"; echo "new=$_n"
    echo "a_mean=$1"; echo "a_samples=$2"; echo "a_fail=$3"; echo "a_at=$(date +%s)"; } > "$STATE.t" \
    && mv -f "$STATE.t" "$STATE" || { echo "result=write_failed"; return 1; }
  for _m in $(_module_copies); do _swap "$_m" "$_v" "$_n"; done
  _log "apply: $_f XTRA_CA_PATH $_v -> $_n from next boot; before: mean $1 s over $2 fixes, failure $3 %"
  [ "$(_sv on)" = 1 ] && [ "$(_sv new)" = "$_n" ] || { echo "result=readback_failed"; return 1; }
  echo "result=ok reboot=1"
}

_undo() {
  [ -f "$STATE" ] || { echo "result=ok"; return 0; }
  _o="$(_sv orig)"; _n="$(_sv new)"
  if [ -n "$_o" ] && [ -n "$_n" ]; then
    for _m in $(_module_copies); do _swap "$_m" "$_n" "$_o"; done
  fi
  # The recorded value stays (on=0) so an installer run in this boot, which copies the still
  # bound file, can give it back; uninstall removes the directory.
  sed -i 's/^on=.*/on=0/' "$STATE" 2>/dev/null
  rm -f "$PAY" "$PEND" "$D/fused" "$D/stale" 2>/dev/null
  _log "undo: stock XTRA_CA_PATH from next boot"
  [ "$(_sv on)" = 0 ] || { echo "result=readback_failed"; return 1; }
  echo "result=ok reboot=1"
}

_boot() {
  [ "$(_sv on)" = 1 ] || return 0
  _t="$(_sv target)"; _o="$(_sv orig)"; _n="$(_sv new)"
  [ -f "$BLOCKF" ] && { _log "boot: vendor overlays blocked by boot protection; skipped"; return 0; }
  if [ -f "$PEND" ]; then
    true > "$D/fused"; rm -f "$PEND"
    _log "boot: the last boot with the bind did not complete; skipped (fused)"
    return 0
  fi
  # The fuse skips one boot only; left in place, status said "fused" while this boot bound again.
  rm -f "$D/fused" "$D/copy"
  [ -f "$_t" ] || { true > "$D/stale"; _log "boot: $_t missing; skipped"; return 0; }
  _cur="$(_xval "$_t")"
  [ "$_cur" = "$_n" ] && { _log "boot: $_t already says $_n"; return 0; }
  [ "$_cur" = "$_o" ] || { true > "$D/stale"; _log "boot: $_t now says ${_cur:-nothing}, not $_o; skipped (stale)"; return 0; }
  [ "$(_certs "$_n")" -gt 0 ] 2>/dev/null || { true > "$D/stale"; _log "boot: $_n empty; skipped"; return 0; }
  rm -f "$D/stale"
  _mc="$MODDIR/system$_t"
  if [ -f "$_mc" ] && [ "$(_xval "$_mc")" = "$_n" ] && _nomount; then
    true > "$D/copy"; _log "boot: $_t left to the module copy (XTRA_CA_PATH=$_n)"; return 0
  fi
  cat "$_t" > "$PAY.t" 2>/dev/null && _swap "$PAY.t" "$_o" "$_n" && mv -f "$PAY.t" "$PAY" || { rm -f "$PAY.t"; _log "boot: copy failed"; return 0; }
  [ "$(_xval "$PAY")" = "$_n" ] || { _log "boot: copy check failed"; return 0; }
  chmod 0644 "$PAY" 2>/dev/null
  _ctx="$(ls -Z "$_t" 2>/dev/null | awk '{print $1}')"
  case "$_ctx" in u:object_r:*) chcon "$_ctx" "$PAY" 2>/dev/null ;; esac
  true > "$PEND"
  # Snapshot the genuine OEM inode while $_t still is it (the checks above proved it still reads
  # the original value, so it is not yet bound), then re-apply after the bind so a non-su stat()
  # sees the partition dev+ino, not the /data payload's - closes the st_dev neighbour mismatch.
  _sus_kstat_pre "$_t"
  if ${ASB_GX_MOUNT:-mount} --bind "$PAY" "$_t" 2>/dev/null && [ "$(_xval "$_t")" = "$_n" ]; then
    _sus_hide "$_t"; _sus_kstat_post "$_t"
    _log "boot: $_t bound (XTRA_CA_PATH=$_n)"
  else
    rm -f "$PEND"; _log "boot: bind over $_t did not show"
  fi
}

case "${1:-status}" in
  status) _status ;;
  apply) _apply ;;
  undo) _undo ;;
  boot) _boot ;;
  booted)
    # PEND survives only a bind that showed; with no bind this boot, stock is the honest read.
    _bd=0; [ -f "$PEND" ] && _bd=1
    [ -f "$D/copy" ] && _bd=2
    rm -f "$PEND" "$D/copy" 2>/dev/null
    # A later mount layer (metamodule, KernelSU module mounts) can cover the post-fs-data bind;
    # read the file the way the GNSS HAL sees it (init's namespace) so the log says so.
    _t="$(_sv target)"
    if [ "$_bd" != 0 ] && [ "$(_sv on)" = 1 ] && [ -f "$_t" ]; then
      _v="$( { [ -z "$R" ] && nsenter -t 1 -m -- cat "$_t" 2>/dev/null || cat "$_t" 2>/dev/null; } \
        | sed -n 's/^[[:space:]]*XTRA_CA_PATH[[:space:]]*=[[:space:]]*//p' | head -n 1 | _clean)"
      if [ "$_v" = "$(_sv new)" ]; then :
      elif [ "$_bd" = 2 ]; then _log "booted: the module copy of $_t is not in front after boot; the GNSS stack reads XTRA_CA_PATH=${_v:-nothing}"
      else _log "booted: bind over $_t not in front after boot (another mount layer covers it); the GNSS stack reads XTRA_CA_PATH=${_v:-nothing}"; fi
    fi ;;
  fixfile)
    [ -n "${2:-}" ] && [ -f "$STATE" ] || exit 0
    if [ "$(_sv on)" = 1 ]; then _swap "$2" "$(_sv orig)" "$(_sv new)"; else _swap "$2" "$(_sv new)" "$(_sv orig)"; fi ;;
  *) echo "result=bad_request"; exit 2 ;;
esac
exit 0
