#!/system/bin/sh
# /odm runtime binds, applied and then CHECKED.
#
# service.sh used to run "mount --bind payload target" for every manifest line and log
# "odm_bind_late result=applied" when any one of them returned 0. A field diag on a
# OnePlus 15 (KernelSU-Next, NoMount) showed exactly that line for the boot, yet neither
# camera file was in front of the camera: the retouch list read 4 apps in init's
# namespace while the payload had 19, and the tone table was stock. The audio effects
# bind from the same manifest worked, so "applied" was true for one line and said
# nothing about the others.
#
# Each line is now judged by what init's namespace actually reads back after the bind:
#   ok        - content matches the payload
#   already   - it matched before we did anything
#   pinned    - camera file matched through a layer with no mount (NoMount); our own bind now holds it
#   redirected- as pinned, but the bind did not land on the path, so it was undone (nothing stacks)
#   retry_ok  - the first bind did not show; stale binds on that path were peeled and a
#               fresh one shows
#   scoped    - NoMount serves the payload to system processes only; apps read the stock file
#   hidden    - mount returned success but the path still reads something else
#               (another layer sits in front - logged with the mountinfo line)
#   failed    - mount itself failed
# One log line per target, so the next diag names the file and the reason.
#
#   apply  [camera]   bind every line (or only the camera ones), verify, log
#   status            one line per target: state and what init's namespace reads
#   yield             park/restore ASB camera files another enabled module ships (post-fs-data)
# Env overrides (tests): ASB_ODM_MAN, ASB_ODM_LOG, ASB_ODM_MOUNTINFO, ASB_ODM_NS ("none" = run
# commands in this namespace instead of nsenter into init's).

MAN="${ASB_ODM_MAN:-/data/adb/asb/odm_bind_manifest.txt}"
LOG="${ASB_ODM_LOG:-/data/adb/asb/vendor_mounts.log}"
MI="${ASB_ODM_MOUNTINFO:-/proc/1/mountinfo}"
# Camera "stock for a minute" (asb_camera_tools.sh peek, plan K3): while this tmpfs flag
# exists the camera payload deliberately holds the stock table, so a pass in between (the
# action screen's self-heal, the boot's second camera pass) binds it as it is instead of
# copying the graded module file back over it. /dev is cleared by a reboot, and so is this.
PEEK="${ASB_ODM_PEEK:-/dev/.asb/camera_tools/peek}"

_ns() {
  if [ "${ASB_ODM_NS:-}" != none ] && command -v nsenter >/dev/null 2>&1; then
    nsenter -t 1 -m -- "$@"
  else
    "$@"
  fi
}

_mounted() { grep -qs " $1 " "$MI"; }

_log() { echo "ts=$(date +%s) $*" >> "$LOG" 2>/dev/null; }

# SUSFS: hide a freshly-created bind from non-su /proc/self/mountinfo the moment it is made.
# ksu_susfs add_sus_mount flags one struct mount, so every (re-)bind has to register itself:
# the one-shot boot pass (runtime/asb_susfs_hide.sh) runs once near end of boot and cannot see
# the effect/camera re-binds this script makes a minute later (backgrounded apply effects/
# camera), nor a mixer re-bind from a runtime audio/DAC toggle - those land as new, unhidden
# mount structs and a mount scanner then lists them. Registering here, at the bind, closes that
# gap. No-op where SUSFS or its CLI is absent; idempotent; never changes the bind's result.
#
# One lazy resolver for the ksu_susfs CLI, shared by the mount- and kstat-hiders below.
# Returns 0 and sets _SUS to the CLI path when usable, 1 otherwise. Honours ASB_KSU_SUSFS /
# ASB_ADB_DIR. SUSFS presence is detected by the CLI itself (ksu_susfs is installed only on a
# SUSFS setup): an older /sys/kernel/susfs gate silently disabled every hider on newer SUSFS
# kernels (NoMount v2.4.0, OnePlus 15) that expose no such node while the CLI and its ioctls
# work. A call on a non-SUSFS kernel just fails and no-ops (hiders log on success only).
_SUS=""
_sus_cli() {
  [ -n "$_SUS" ] && { [ "$_SUS" = off ] && return 1; return 0; }
  for _sc in "${ASB_KSU_SUSFS:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/ksu_susfs" ksu_susfs; do
    [ -n "$_sc" ] && command -v "$_sc" >/dev/null 2>&1 && { _SUS="$_sc"; return 0; }
  done
  _SUS=off
  return 1
}

# 0 when this ksu_susfs lists subcommand $1 in its usage text (read once per run).
_SUS_SUBS=""
_sus_can() {
  _sus_cli || return 1
  [ -n "$_SUS_SUBS" ] || _SUS_SUBS=" $("$_SUS" 2>&1 | sed -n 's/^    \([a-z_]*\).*/\1/p' | tr '\n' ' ') "
  case "$_SUS_SUBS" in *" $1 "*) return 0 ;; esac
  return 1
}

_sus_hide() {   # $1 = mountpoint just bound
  [ -n "$1" ] || return 0
  [ "${ASB_ODM_SUSFS:-1}" = 0 ] && return 0
  _sus_cli || return 0
  # SUSFS 2.x (v2.4.0 on the OnePlus 15) has no per-mount add_sus_mount: its CLI offers only
  # the global hide_sus_mnts_for_non_su_procs, and the binds made from su showed SUSFS-range
  # mount ids (2000007283) in init's mountinfo. Log that plainly instead of a "failed" per bind.
  _sus_can add_sus_mount || { _log "action=odm_sus_hide target=$1 result=no_add_sus_mount"; return 0; }
  if "$_SUS" add_sus_mount "$1" >/dev/null 2>&1; then
    _log "action=odm_sus_hide target=$1 result=hidden"
  else
    _log "action=odm_sus_hide target=$1 result=failed"
  fi
  return 0
}

# st_dev/st_ino spoof for a bound file. add_sus_mount hides the mountinfo LINE, but a bind points
# the path at a payload on /data (f2fs, dm-NN), so stat() still reports a device that differs from
# the /odm partition its siblings sit on - a "mount detector" that compares st_dev of a file with
# its neighbours flags exactly that, and it survives add_sus_mount (seen on device: /odm/etc/
# audio_effects_config.xml and mixer_paths.xml listed by st_dev while their mountinfo was hidden).
#   _sus_kstat_pre  runs BEFORE the first bind of this boot, while the path still resolves to the
#                   original /odm inode, and snapshots its genuine dev+ino (add_sus_kstat).
#   _sus_kstat_post runs AFTER each bind and re-applies that snapshot (update_sus_kstat): the path
#                   keeps the /odm dev+ino while size/blocks follow the file now in front.
# Non-su stat() on the bound path then reports the /odm device, same as its siblings. A re-bind
# later in the boot only needs the post step - the snapshot persists for the path. No-op without
# SUSFS/CLI or a kstat subcommand (older builds); idempotent; never changes the bind's result.
# ASB_ODM_KSTAT=0 turns it off.
_sus_kstat_pre() {   # $1 = target, while the path is still the original inode (not yet bound)
  [ -n "$1" ] || return 0
  [ "${ASB_ODM_SUSFS:-1}" = 0 ] && return 0
  [ "${ASB_ODM_KSTAT:-1}" = 0 ] && return 0
  _sus_cli || return 0
  if "$_SUS" add_sus_kstat "$1" >/dev/null 2>&1; then _log "action=odm_sus_kstat target=$1 result=snapshot"
  else _log "action=odm_sus_kstat target=$1 result=snapshot_failed"; fi
  return 0
}
_sus_kstat_post() {   # $1 = target, after a successful bind
  [ -n "$1" ] || return 0
  [ "${ASB_ODM_SUSFS:-1}" = 0 ] && return 0
  [ "${ASB_ODM_KSTAT:-1}" = 0 ] && return 0
  _sus_cli || return 0
  if "$_SUS" update_sus_kstat "$1" >/dev/null 2>&1; then _log "action=odm_sus_kstat target=$1 result=applied"
  else _log "action=odm_sus_kstat target=$1 result=apply_failed"; fi
  return 0
}

# Make a freshly-made bind read-only, so a root process cannot write through it into the payload
# on /data. It does not change what an app sees: the kernel checks the file mode before the mount's
# read-only flag, so for a non-root app faccessat(W_OK) on the 0644 root-owned payload answers
# EACCES with or without this remount, where the genuine neighbours on the read-only /odm (/vendor)
# partition answer EROFS (host check as uid 20000: bind and bind-ro both EACCES). Only a read-only
# file system, or no mount at all (_nm_scope below), gives EROFS. The HAL and the camera provider
# only READ these files; ASB never writes through the bind (payloads are replaced on /data and
# re-bound, never written in place), so RO changes nothing functional. Two-step bind-ro remount
# (bind first, then remount,bind,ro) is the kernel idiom. No-op/logged where the remount is
# refused; idempotent; never changes the bind's result. ASB_ODM_BINDRO=0 turns it off.
_sus_ro() {   # $1 = mountpoint just bound
  [ -n "$1" ] || return 0
  [ "${ASB_ODM_BINDRO:-1}" = 0 ] && return 0
  if _ns mount -o remount,bind,ro "$1" 2>/dev/null; then
    _log "action=odm_bind_ro target=$1 result=ro"
  else
    _log "action=odm_bind_ro target=$1 result=skip"
  fi
  return 0
}

# NoMount can serve a file to a range of uids. An audio file is read by the HAL and audioserver
# only, so the rule covers uids below 10000 and an app reads the genuine /odm file: same mount id,
# attributes, birth time and EROFS answer as its neighbours, which no bind can give (field report
# 30.12.2026: mnt_id, btime, immutable attribute and W_OK of audio_effects_config.xml). Camera
# files stay with the bind, because the camera app reads them itself. ASB_ODM_NM=0 turns it off.
_NM=""
_nm_cli() {
  [ -n "$_NM" ] && { [ "$_NM" = off ] && return 1; return 0; }
  if [ "${ASB_ODM_NM:-1}" != 0 ]; then
    for _nc in "${ASB_NM:-}" "${ASB_ADB_DIR:-/data/adb}/ksu/bin/nm" "${ASB_ADB_DIR:-/data/adb}/ap/bin/nm"; do
      [ -n "$_nc" ] && [ -x "$_nc" ] && "$_nc" version >/dev/null 2>&1 && { _NM="$_nc"; return 0; }
    done
  fi
  _NM=off
  return 1
}
_nm_drop() { _nm_cli && "$_NM" rule del --uid-range 0-9999 "$1" >/dev/null 2>&1; return 0; }
_nm_scope() {   # $1 target $2 payload -> 0 when system processes read the payload through the rule
  case "$1" in */camera/*) return 1 ;; esac
  _mounted "$1" && return 1
  _nm_cli || return 1
  if "$_NM" rule add --uid-range 0-9999 "$1" "$2" >/dev/null 2>&1 && _ns cmp -s "$2" "$1" 2>/dev/null; then
    return 0
  fi
  _nm_drop "$1"
  return 1
}

_bind() {   # $1 payload $2 target
  # Snapshot the genuine /odm kstat only while the path is still the original inode: if init's
  # namespace has no bind on it yet, the live file is that original. A re-bind (path already
  # mounted) reuses the snapshot taken on the first bind of this boot and only re-applies it.
  _mounted "$2" || _sus_kstat_pre "$2"
  if _ns mount --bind "$1" "$2" 2>/dev/null; then _sus_hide "$2"; _sus_kstat_post "$2"; _sus_ro "$2"; return 0; fi
  if mount --bind "$1" "$2" 2>/dev/null; then _sus_hide "$2"; _sus_kstat_post "$2"; _sus_ro "$2"; return 0; fi
  return 1
}

MD="${ASB_ODM_MODDIR:-${MODDIR:-/data/adb/modules/AutoSystemBoost}}"
MODS="${ASB_ODM_MODS:-/data/adb/modules}"
YD="$MD/.camera_yield"

# 14.12 (group, Ace 5 camera fix module): a camera file another enabled module ships is
# that module's to deliver - ASB neither binds over it nor peels its mount.
_other() {   # $1 path containing /odm/etc/camera/ -> 0 and _ON=module id when another ships it
  case "$1" in */odm/etc/camera/*) _or="${1#*/odm/etc/camera/}" ;; *) return 1 ;; esac
  for _od in "$MODS"/*; do
    [ -d "$_od" ] || continue
    [ "${_od%/}" = "${MD%/}" ] && continue
    { [ -e "$_od/disable" ] || [ -e "$_od/remove" ]; } && continue
    for _of in odm system/odm system/vendor/odm vendor/odm; do
      [ -f "$_od/$_of/etc/camera/$_or" ] && { _ON="${_od##*/}"; return 0; }
    done
  done
  return 1
}

# Before the root manager mounts modules: park ASB's copy of such a file out of the mounted
# tree, and put it back once the other module is gone.
do_yield() {
  for _yf in "$MD"/odm/etc/camera/* "$MD"/odm/etc/camera/*/* "$MD"/system/odm/etc/camera/* \
             "$MD"/system/odm/etc/camera/*/* "$MD"/system/vendor/odm/etc/camera/* "$MD"/system/vendor/odm/etc/camera/*/*; do
    [ -f "$_yf" ] || continue
    _other "$_yf" || continue
    _yr="${_yf#"$MD"/}"; mkdir -p "$YD/${_yr%/*}" 2>/dev/null
    mv -f "$_yf" "$YD/$_yr" 2>/dev/null && _log "action=camera_yield file=$_yr module=$_ON result=parked"
  done
  [ -d "$YD" ] || return 0
  find "$YD" -type f 2>/dev/null | while IFS= read -r _yf; do
    _yr="${_yf#"$YD"/}"
    _other "/$_yr" && continue
    mkdir -p "$MD/${_yr%/*}" 2>/dev/null
    mv -f "$_yf" "$MD/$_yr" 2>/dev/null && _log "action=camera_yield file=$_yr result=restored"
  done
  find "$YD" -depth -type d -empty -exec rmdir {} \; 2>/dev/null
  return 0
}

# Camera payloads follow the module's own copy.
#
# The payload under /data/adb/asb/odm_patched was written once, at install, and nothing
# refreshed it: a field diag showed the module copy graded (BlendWeight 1, 1, 1) while the
# bound payload held the stock table (0.35, 0.5, 0.7) - the bind was perfect and delivered
# the wrong file. The module copy is the one post-fs-data re-grades from the stock baseline
# with the current settings on every boot, so it is the source of truth; the payload is
# replaced atomically; _one then binds the new inode over any earlier live mount.
_sync_payload() {   # $1 target $2 payload
  case "$1" in
    */odm/etc/camera/*) _rel="${1#*/odm/etc/camera/}" ;;
    *) return 0 ;;
  esac
  for _src in "$MD/odm/etc/camera/$_rel" "$MD/system/odm/etc/camera/$_rel" \
              "$MD/system/vendor/odm/etc/camera/$_rel"; do
    [ -s "$_src" ] && break
    _src=""
  done
  [ -n "$_src" ] && [ -f "$2" ] || return 0
  # Whole-line // comments are stripped on the way, as the installer does: the payload is
  # meant to be strict JSON, and a module copy that kept them must not undo that.
  if grep -q '^[[:space:]]*//' "$_src" 2>/dev/null; then
    _clean="$2.sync.$$"
    sed -e '/^[[:space:]]*\/\//d' -e 's#[[:space:]]//[^"]*$##' "$_src" > "$_clean" 2>/dev/null \
      || { rm -f "$_clean"; return 0; }
    _src="$_clean"
  fi
  if cmp -s "$_src" "$2" 2>/dev/null; then rm -f "$2.sync.$$"; return 0; fi
  # Same structural gate the overlay guard applies to every payload.
  _so="$(tr -cd '{' < "$_src" 2>/dev/null | wc -c)"
  _sc="$(tr -cd '}' < "$_src" 2>/dev/null | wc -c)"
  [ "$_so" = "$_sc" ] && [ "${_so:-0}" -gt 0 ] 2>/dev/null || { rm -f "$2.sync.$$"; _log "action=odm_payload_sync target=$1 result=rejected_unbalanced"; return 0; }
  # Never truncate the live payload in place: a reboot, failed write or two paths
  # referring to the same inode could leave a nonempty file full of NUL bytes.
  # Stage a distinct file and atomically replace the path; _one rebinds the new
  # inode over the old mount after comparing their contents.
  _staged="$2.stage.$$"
  if cp -f "$_src" "$_staged" 2>/dev/null && cmp -s "$_src" "$_staged" 2>/dev/null; then
    chmod --reference="$2" "$_staged" 2>/dev/null || chmod 0644 "$_staged" 2>/dev/null || true
    _ctx="$(ls -Zd "$2" 2>/dev/null | awk '{print $1}')"
    case "$_ctx" in u:object_r:*) chcon "$_ctx" "$_staged" 2>/dev/null || true ;; esac
    if mv -f "$_staged" "$2" 2>/dev/null; then
      _log "action=odm_payload_sync target=$1 result=updated"
      _synced=1
    else
      _log "action=odm_payload_sync target=$1 result=write_failed"
    fi
  else
    _log "action=odm_payload_sync target=$1 result=write_failed"
  fi
  rm -f "$_staged" 2>/dev/null
  rm -f "$2.sync.$$" 2>/dev/null
}

_one() {   # $1 target $2 payload -> prints the verdict
  if ! _ns test -f "$1" 2>/dev/null || [ ! -f "$2" ]; then echo missing; return; fi
  if _ns cmp -s "$2" "$1" 2>/dev/null; then
    # A camera match with no mount of ours is served by a layer ASB does not own (NoMount) and can
    # vanish later in the boot: pin our own bind, but keep it only if it really sits on this path.
    case "$1" in */odm/etc/camera/*)
      if ! _mounted "$1" && _bind "$2" "$1"; then
        _mounted "$1" && { echo pinned; return; }
        _ns umount "$1" 2>/dev/null || umount "$1" 2>/dev/null
        echo redirected; return
      fi ;;
    esac
    echo already; return
  fi
  if _nm_scope "$1" "$2"; then echo scoped; return; fi
  if ! _bind "$2" "$1"; then echo failed; return; fi
  if _ns cmp -s "$2" "$1" 2>/dev/null; then echo ok; return; fi
  # Something in front of the new bind, or an older bind of a stale payload stacked
  # under a layer that wins. Peel what is mounted exactly on this path (bounded: never
  # more than our own few layers) and bind once more.
  _pl=0
  while [ "$_pl" -lt 4 ] && _mounted "$1"; do
    _ns umount "$1" 2>/dev/null || umount "$1" 2>/dev/null || break
    _pl=$((_pl + 1))
  done
  if _bind "$2" "$1" && _ns cmp -s "$2" "$1" 2>/dev/null; then echo retry_ok; return; fi
  echo hidden
}

do_apply() {
  [ -f "$MAN" ] || return 0
  _any=0; _aud=0; _bad=0; _camnew=0
  while IFS='|' read -r _t _p; do
    case "$_t" in ''|'#'*) continue ;; esac
    case "$_t" in */camera/*) _is_cam=1 ;; *) _is_cam=0 ;; esac
    [ "${1:-}" = camera ] && [ "$_is_cam" = 0 ] && continue
    if [ "$_is_cam" = 1 ] && _other "$_t"; then _log "action=odm_bind_target target=$_t result=other_module module=$_ON"; continue; fi
    if [ "${1:-}" = effects ]; then
      case "$_t" in */audio_effects.xml|*/audio_effects_config.xml) : ;; *) continue ;; esac
    fi
    _synced=0
    [ "$_is_cam" = 1 ] && [ ! -f "$PEEK" ] && _sync_payload "$_t" "$_p"
    _v="$(_one "$_t" "$_p")"
    # A payload rewritten under a bind that was already in place reads "already", yet the
    # camera now sees new content - count it as a change.
    [ "$_synced" = 1 ] && [ "$_v" = already ] && _camnew=1
    case "$_v" in
      ok|retry_ok|scoped) _any=1; if [ "$_is_cam" = 0 ]; then _aud=1; else _camnew=1; fi ;;
      hidden|failed) _bad=1 ;;
    esac
    if [ "$_v" = hidden ]; then
      _mil="$(grep -s " $_t " "$MI" | tail -n 1 | awk '{print $5, $(NF-2), $(NF-1)}')"
      _log "action=odm_bind_target target=$_t result=hidden mountinfo=${_mil:-none}"
    else
      _log "action=odm_bind_target target=$_t result=$_v"
    fi
  done < "$MAN"
  [ "$_any" = 1 ] && _log "action=odm_bind_late result=applied${1:+ scope=$1}"
  [ "$_bad" = 1 ] && _log "action=odm_bind_late result=incomplete${1:+ scope=$1}"
  # A camera file that changed under a running camera stack: the provider may hold the
  # table it read at start. Restart it (and cameraserver) once - only at boot, where the
  # caller asks for it and nobody is in the camera yet; the action screen never does.
  if [ "$_camnew" = 1 ] && [ "${ASB_ODM_RESTART_CAM:-0}" = 1 ]; then
    for _svc in $(getprop 2>/dev/null | sed -n 's/^\[init\.svc\.\(vendor\.camera[^]]*provider[^]]*\)\]: \[running\]$/\1/p'); do
      setprop ctl.restart "$_svc" 2>/dev/null
    done
    setprop ctl.restart cameraserver 2>/dev/null
    _log "action=odm_bind_late camera_stack=restarted"
  fi
  # Exit 10 = an audio-side file changed: the caller restarts audioserver for that only.
  [ "$_aud" = 1 ] && return 10
  return 0
}

do_status() {
  [ -f "$MAN" ] || { echo "no manifest"; return 0; }
  while IFS='|' read -r _t _p; do
    case "$_t" in ''|'#'*) continue ;; esac
    if [ ! -f "$_p" ]; then _s=payload_missing
    elif _ns cmp -s "$_p" "$_t" 2>/dev/null; then _s=live
    else _s=NOT_LIVE
    fi
    _m=no; _mounted "$_t" && _m=yes
    echo "$_t state=$_s mounted=$_m"
  done < "$MAN"
}

# Effects-config crash fuse.
#
# fix73 registers the DSP in the effects config a HIDL audio HAL actually reads
# (/odm/etc/audio_effects.xml on SM8650). That is the first time the library is loaded by
# that HAL generation, and a library the HAL cannot take shows up as audioserver dying over
# and over - no sound, and SystemUI/camera stalling behind it - while the phone itself
# boots fine, so the boot fuse never sees it.
# Watched for a few minutes after boot: three or more audioserver restarts while an
# effects config is bound means the effect goes. Every effects-config line leaves the
# manifest and is unmounted, a flag stops the next install from registering it again, and
# audioserver is restarted once on stock configs.
# audioserver and the HAL that loads effects: a library the HAL cannot take kills the HAL,
# and audioserver follows it. A poll counts once when either pid moved to a new value; a
# pid missing mid-restart is not a change (it would double-count one restart).
_hal_pid() {
  for _an in audiohalservice.qti android.hardware.audio.service \
             android.hardware.audio.service_64; do
    _hp="$(pidof "$_an" 2>/dev/null | awk '{print $1}')"
    [ -n "$_hp" ] && { echo "$_hp"; return 0; }
  done
  echo ""
}

do_effects_guard() {
  # The Hi-Fi DAC mixer (asb_dac_apply.sh, payloads under odm_patched/dac/) is read by the same
  # HAL, so the same fuse covers it: a trip cannot tell which of the two the HAL refused.
  grep -q 'audio_effects\|/odm_patched/dac/' "$MAN" 2>/dev/null || return 0
  _polls="${ASB_ODM_GUARD_POLLS:-18}"; _gap="${ASB_ODM_GUARD_SLEEP:-10}"
  _la="$(pidof audioserver 2>/dev/null | awk '{print $1}')"; _lh="$(_hal_pid)"
  _deaths=0; _i=0
  while [ "$_i" -lt "$_polls" ]; do
    sleep "$_gap"
    _na="$(pidof audioserver 2>/dev/null | awk '{print $1}')"; _nh="$(_hal_pid)"
    _moved=0
    [ -n "$_na" ] && [ -n "$_la" ] && [ "$_na" != "$_la" ] && _moved=1
    [ -n "$_nh" ] && [ -n "$_lh" ] && [ "$_nh" != "$_lh" ] && _moved=1
    [ "$_moved" = 1 ] && _deaths=$((_deaths + 1))
    [ -n "$_na" ] && _la="$_na"
    [ -n "$_nh" ] && _lh="$_nh"
    _i=$((_i + 1))
  done
  if [ "$_deaths" -lt 3 ]; then
    _log "action=effects_guard result=stable restarts=$_deaths"
    return 0
  fi
  # Preserve bounded crash-buffer evidence before undo/restart; PID changes alone
  # do not establish that the DSP caused them. Do not clear or weaken the guard.
  _evidence="${ASB_ODM_STATE:-/data/adb/asb}/dsp_guard_evidence.txt"
  rm -f "$_evidence" 2>/dev/null || true
  if command -v logcat >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
    _evtmp="$_evidence.tmp.$$"
    (umask 077; timeout 8 logcat -b crash -d -t 300 -v threadtime 2>/dev/null | awk '
      BEGIN { IGNORECASE=1; left=0; n=0 }
      { line=tolower($0); if (line ~ /audioserver|android.hardware.audio|audiohalservice|asbdsp/) left=5;
        if (left > 0 && n < 80) { print substr($0,1,240); n++; left-- } }
    ' > "$_evtmp")
    if [ -s "$_evtmp" ]; then mv -f "$_evtmp" "$_evidence" 2>/dev/null || rm -f "$_evtmp"; else rm -f "$_evtmp"; fi
  fi
  _had_fx=0; grep -q 'audio_effects' "$MAN" 2>/dev/null && _had_fx=1
  _keep="$MAN.keep.$$"; true > "$_keep"
  while IFS='|' read -r _t _p; do
    case "$_t" in
      */audio_effects*.xml)
        _pl=0
        while [ "$_pl" -lt 4 ] && _mounted "$_t"; do
          _ns umount "$_t" 2>/dev/null || umount "$_t" 2>/dev/null || break
          _pl=$((_pl + 1))
        done
        _nm_drop "$_t"
        rm -f "$_p" 2>/dev/null
        _log "action=effects_guard target=$_t result=unbound" ;;
      '') ;;
      *)
        case "$_p" in
          */odm_patched/dac/*)
            _pl=0
            while [ "$_pl" -lt 4 ] && _mounted "$_t"; do
              _ns umount "$_t" 2>/dev/null || umount "$_t" 2>/dev/null || break
              _pl=$((_pl + 1))
            done
            _nm_drop "$_t"
            rm -f "$_p" 2>/dev/null
            echo "ts=$(date +%s) restarts=$_deaths" > "${ASB_ODM_STATE:-/data/adb/asb}/dac_mixer_blocked" 2>/dev/null
            _log "action=effects_guard target=$_t result=unbound"
            continue ;;
        esac
        echo "$_t|$_p" >> "$_keep" ;;
    esac
  done < "$MAN"
  if [ -s "$_keep" ]; then cat "$_keep" > "$MAN"; else rm -f "$MAN"; fi
  rm -f "$_keep" 2>/dev/null
  [ "$_had_fx" = 1 ] && echo "ts=$(date +%s) restarts=$_deaths" > "${ASB_ODM_STATE:-/data/adb/asb}/dsp_effects_blocked" 2>/dev/null
  _log "action=effects_guard result=tripped restarts=$_deaths"
  setprop ctl.restart audioserver 2>/dev/null
  return 0
}

case "${1:-apply}" in
  apply)  do_apply "${2:-}" ;;
  status) do_status ;;
  effects-guard) do_effects_guard ;;
  yield) do_yield ;;
  *) echo "usage: $0 apply [camera] | status | effects-guard | yield" >&2; exit 2 ;;
esac
