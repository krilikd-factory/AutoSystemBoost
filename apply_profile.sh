#!/system/bin/sh
MODID="AutoSystemBoost"
MODDIR="${0%/*}"
STATE_DIR="/dev/.asb_profile_state"
# The user has now chosen. Clear the "nothing selected" marker so the boot-time restore
# from active_profile starts working again - it is a useful feature once there is a
# choice to preserve, and only wrong before that.
rm -f /data/adb/asb/no_profile_chosen 2>/dev/null
PIDFILE="$STATE_DIR/worker.pid"
EPOCH_FILE="$STATE_DIR/profile_epoch"
EPOCH_LOCK="$STATE_DIR/profile_epoch.lock"
WORKER_LOCK="$STATE_DIR/profile_worker.lock"
LOGFILE="$STATE_DIR/apply_profile.log"
mkdir -p "$STATE_DIR" >/dev/null 2>&1 || true

asb_log() {
  echo "[$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || echo now)] $*" >> "$LOGFILE" 2>/dev/null || true
}

asb_resolve_moddir() {
  for _d in     "$MODDIR"     "/data/adb/modules/$MODID"     "/data/adb/modules_update/$MODID"     "/data/adb/modules/${MODID}_TMP"     "/data/adb/modules_update/${MODID}_TMP"     /data/adb/modules/*AutoSystemBoost*     /data/adb/modules_update/*AutoSystemBoost*
  do
    [ -n "$_d" ] || continue
    [ -f "$_d/module.prop" ] && { echo "$_d"; return 0; }
  done
  echo "/data/adb/modules/$MODID"
}
MODDIR="$(asb_resolve_moddir)"

mkdir -p /data/adb/asb 2>/dev/null

PROFILE_CORE=""
[ -r "$MODDIR/runtime/asb_baseline.sh" ] && . "$MODDIR/runtime/asb_baseline.sh"
[ -r "$MODDIR/runtime/asb_stock_policy.sh" ] && . "$MODDIR/runtime/asb_stock_policy.sh"
# apply_profile.log is on tmpfs: keep it bounded within a boot (head and tail kept).
[ -r "$MODDIR/runtime/asb_log_cap.sh" ] && . "$MODDIR/runtime/asb_log_cap.sh" && asb_log_cap "$LOGFILE"
for _pc in "$MODDIR/runtime/profile_core.sh" "$MODDIR/common/profile_core.sh"; do
  [ -r "$_pc" ] && { PROFILE_CORE="$_pc"; break; }
done

MODE="direct"
PROFILE="${1:-balanced}"
PROFILE_FLAG=""
WORKER_EPOCH=""
if [ "$1" = "--worker" ]; then
  MODE="worker"
  PROFILE="${2:-balanced}"
  PROFILE_FLAG="${3:-}"
  WORKER_EPOCH="${4:-}"
elif [ "$1" = "--stock-finish" ]; then
  # Background half of the Stock switch (fix177): the settings part of the profile ledger.
  MODE="stock_finish"
  PROFILE="stock"
  PROFILE_FLAG="user"
  WORKER_EPOCH="${2:-}"
else
  PROFILE_FLAG="${2:-}"
fi
case "$PROFILE" in
  stock|performance|balanced|battery)
    : ;;
  smart)
    mkdir -p /data/adb/asb 2>/dev/null
    echo "1" > /data/adb/asb/smart_mode_enabled 2>/dev/null
    if [ ! -r /data/adb/asb/smart_prev_profile ]; then
      _prev_for_save="$(cat "$MODDIR/current_profile" 2>/dev/null)"
      case "$_prev_for_save" in
        battery|balanced|performance) echo "$_prev_for_save" > /data/adb/asb/smart_prev_profile 2>/dev/null ;;
        *) echo "balanced" > /data/adb/asb/smart_prev_profile 2>/dev/null ;;
      esac
    fi
    ;;
  *)
    PROFILE="balanced"
    ;;
esac
# Normalise to one of exactly two words, and never to the empty string.
#
# "" used to mean "the user asked for this", because only apply_profile.sh ever set the
# variable. But service.sh re-applies the profile at boot without going through here, so
# an unset PROFILE_FLAG ALSO means "boot", and downstream code could not tell the two
# apart. profile_core reads it to decide whether it may restart SystemUI - so at boot it
# saw an empty flag, concluded the user had just asked for a profile change, and killed
# SystemUI a minute into startup. Naming the user case explicitly makes "unset" mean
# only what it actually is: nobody asked.
case "$PROFILE_FLAG" in
  auto) : ;;
  *)    PROFILE_FLAG="user" ;;
esac

if [ "$PROFILE" != "smart" ] && [ "$PROFILE_FLAG" != "auto" ]; then
  if [ "$(cat /data/adb/asb/smart_mode_enabled 2>/dev/null)" = "1" ]; then
    echo "0" > /data/adb/asb/smart_mode_enabled 2>/dev/null
    rm -f /data/adb/asb/smart_prev_profile 2>/dev/null
  fi
fi

if [ "$PROFILE_FLAG" = "auto" ]; then
  echo "$PROFILE" > /data/adb/asb/auto_switch_marker 2>/dev/null || true
fi

# Lock owners (issue #29). Both locks are directories with the holder's pid inside. A lock
# is stale when that pid is no longer an apply_profile.sh process (dead, or the number given to
# another process since), or when it has no pid and is older than a grace - the holder died
# between mkdir and writing it. A crash used to leave the epoch lock (no owner at all) until a
# reboot, and the worker lock whenever its pid was empty or reused.
profile_lock_owner_live() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$1" >/dev/null 2>&1 || return 1
  case "$(tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null)" in *apply_profile.sh*) return 0 ;; esac
  return 1
}

profile_lock_age() {
  _la="$(stat -c %Y "$1" 2>/dev/null)"; _ln="$(date +%s 2>/dev/null)"
  case "$_la" in ''|*[!0-9]*) echo 0; return 0 ;; esac
  case "$_ln" in ''|*[!0-9]*) echo 0; return 0 ;; esac
  echo $(( _ln - _la ))
}

profile_lock_stale() {
  _lo="$(cat "$1/pid" 2>/dev/null)"
  if [ -n "$_lo" ]; then
    profile_lock_owner_live "$_lo" && return 1
    return 0
  fi
  [ -d "$1" ] && [ "$(profile_lock_age "$1")" -ge "$2" ]
}

profile_next_epoch() {
  _tries=0
  _retry_sleep="${1:-1}"
  _max_tries="${2:-5}"
  while ! mkdir "$EPOCH_LOCK" 2>/dev/null; do
    if profile_lock_stale "$EPOCH_LOCK" 5; then
      rm -rf "$EPOCH_LOCK" 2>/dev/null
      asb_log "epoch lock of a holder that is gone removed"
      continue
    fi
    _tries=$((_tries + 1))
    [ "$_tries" -ge "$_max_tries" ] && return 1
    sleep "$_retry_sleep"
  done
  printf '%s\n' "$$" > "$EPOCH_LOCK/pid" 2>/dev/null
  _old="$(cat "$EPOCH_FILE" 2>/dev/null)"
  case "$_old" in ''|*[!0-9]*) _old=0 ;; esac
  _next=$((_old + 1))
  printf '%s\n' "$_next" > "$EPOCH_FILE.tmp.$$" 2>/dev/null && mv -f "$EPOCH_FILE.tmp.$$" "$EPOCH_FILE" 2>/dev/null
  rm -rf "$EPOCH_LOCK" 2>/dev/null || true
  printf '%s\n' "$_next"
}

profile_epoch_current() {
  _live="$(cat "$EPOCH_FILE" 2>/dev/null)"
  [ -n "$WORKER_EPOCH" ] && [ "$WORKER_EPOCH" = "$_live" ]
}

# $1: how many one-second waits before giving up (10 by default). A waiter whose epoch moved
# on stops waiting.
profile_worker_lock() {
  _tries=0
  _wmax="${1:-10}"
  while ! mkdir "$WORKER_LOCK" 2>/dev/null; do
    if profile_lock_stale "$WORKER_LOCK" 10; then
      rm -rf "$WORKER_LOCK" 2>/dev/null || true
      asb_log "worker lock of a holder that is gone removed"
      continue
    fi
    _tries=$((_tries + 1))
    [ "$_tries" -ge "$_wmax" ] && return 1
    [ -n "$WORKER_EPOCH" ] && ! profile_epoch_current && return 1
    sleep 1
  done
  printf '%s\n' "$$" > "$WORKER_LOCK/pid" 2>/dev/null
  return 0
}

profile_worker_unlock() {
  # Only one's own lock: a worker killed by a newer one must not remove the newer one's.
  [ "$(cat "$WORKER_LOCK/pid" 2>/dev/null)" = "$$" ] && rm -rf "$WORKER_LOCK" 2>/dev/null
  # A finished worker takes its pid file with it (only while the file still names it).
  [ "$(cat "$PIDFILE" 2>/dev/null)" = "$$" ] && rm -f "$PIDFILE" 2>/dev/null
  return 0
}

kill_prev_worker() {
  [ -r "$PIDFILE" ] || return 0
  _oldpid="$(cat "$PIDFILE" 2>/dev/null)"
  # R2 audit: the PID may have been given to another process since the worker ended; signal
  # it only while it is still an apply_profile.sh process (this runs as root).
  case "$_oldpid" in ''|*[!0-9]*) _oldpid='' ;; esac
  if [ -n "$_oldpid" ] && kill -0 "$_oldpid" >/dev/null 2>&1; then
    case "$(tr '\0' ' ' < "/proc/$_oldpid/cmdline" 2>/dev/null)" in
      *apply_profile.sh*) kill "$_oldpid" >/dev/null 2>&1 || true ;;
    esac
  fi
  rm -f "$PIDFILE" >/dev/null 2>&1 || true
}

asb_update_desc_fallback() {
  case "$1" in
    performance) _s='description=[Performance 🔥 active ✅]' ;;
    battery) _s='description=[Battery 🔋 active ✅]' ;;
    smart) _s='description=[Smart Mode 🤖 active ✅]' ;;
    stock) _s='description=[Stock 👶🏻 active ✅]' ;;
    *) _s='description=[Balanced ⚖️ active ✅]' ;;
  esac
  sed "s/^description=.*/$_s/g" "$MODDIR/module.prop" > "$MODDIR/module.prop.tmp" 2>/dev/null || true
  if grep -q '^description=' "$MODDIR/module.prop.tmp" 2>/dev/null; then
    # Replaced by a rename, never truncated in place: a reader (the eternal log's epoch
    # identity) must not catch a half-written module.prop. Mode, owner and context as before.
    chmod --reference="$MODDIR/module.prop" "$MODDIR/module.prop.tmp" 2>/dev/null || chmod 0644 "$MODDIR/module.prop.tmp" 2>/dev/null
    chown --reference="$MODDIR/module.prop" "$MODDIR/module.prop.tmp" 2>/dev/null
    _mpc="$(ls -Z "$MODDIR/module.prop" 2>/dev/null | awk '{print $1}')"
    case "$_mpc" in u:object_r:*) chcon "$_mpc" "$MODDIR/module.prop.tmp" 2>/dev/null ;; esac
    mv -f "$MODDIR/module.prop.tmp" "$MODDIR/module.prop" 2>/dev/null || cat "$MODDIR/module.prop.tmp" > "$MODDIR/module.prop"
  fi
  rm -f "$MODDIR/module.prop.tmp"
}

update_desc_now() {
  if [ -r "$PROFILE_CORE" ]; then
    PROFILE="$PROFILE"
    . "$PROFILE_CORE" >/dev/null 2>&1 || true
    command -v asb_update_desc >/dev/null 2>&1 && {
      asb_update_desc
      return 0
    }
  fi
  asb_update_desc_fallback "$PROFILE"
}

spawn_worker() {
  _epoch="$(profile_next_epoch)" || {
    asb_log "profile transaction failed: epoch lock unavailable"
    return 1
  }
  kill_prev_worker
  nohup /system/bin/sh "$MODDIR/apply_profile.sh" --worker "$PROFILE" "$PROFILE_FLAG" "$_epoch" >/dev/null 2>&1 &
  echo $! > "$PIDFILE" 2>/dev/null || true
  asb_log "scheduled profile=$PROFILE flag=$PROFILE_FLAG epoch=$_epoch moddir=$MODDIR"
}

notify_governor() {
  if [ "$PROFILE" = "stock" ]; then
    command -v asb_stock_enter >/dev/null 2>&1 && asb_stock_enter
    return 0
  fi
  # A non-Stock profile re-enables the native policy engine after a live Stock transition.
  command -v asb_stock_leave >/dev/null 2>&1 && asb_stock_leave
  if command -v asb_stock_start_governor >/dev/null 2>&1; then
    asb_stock_start_governor >/dev/null 2>&1 || asb_log "profile=$PROFILE: governor start pending service watchdog"
  fi
  _gov="$MODDIR/bin/asb"
  [ -x "$_gov" ] || _gov="$MODDIR/bin/$(uname -m)/asb"
  if [ -x "$_gov" ]; then
    if [ "$PROFILE_FLAG" = "auto" ]; then
      "$_gov" "profile:${PROFILE}:auto" >/dev/null 2>&1 &
    else
      "$_gov" "profile:$PROFILE" >/dev/null 2>&1 &
    fi
  fi
}

stock_cancel_pending_worker() {
  # Smart/other profile work may still be applying when the user requests Stock. Advance the
  # epoch with a short bounded lock attempt, then terminate the old worker. Stock has already
  # been persisted before this call, so a worker that wakes in the small race window reads Stock
  # and exits through profile_core's terminal boundary instead of writing another profile.
  profile_next_epoch 0.05 4 >/dev/null 2>&1 || asb_log 'stock: epoch lock busy; terminating previous worker anyway'
  kill_prev_worker
}

spawn_stock_finish() {
  _sf_epoch="$(cat "$EPOCH_FILE" 2>/dev/null)"
  nohup /system/bin/sh "$MODDIR/apply_profile.sh" --stock-finish "$_sf_epoch" </dev/null >/dev/null 2>&1 &
  echo $! > "$PIDFILE" 2>/dev/null || true
  asb_log "stock: settings restore scheduled in the background epoch=$_sf_epoch"
}

# The settings half of Stock. Holds the worker lock (a profile worker started meanwhile waits
# for it) and stops between keys the moment the epoch moves on - the ledger then stays, with
# the original values, for the next Stock.
run_stock_finish() {
  if ! profile_epoch_current; then
    asb_log "stock settings restore superseded before start epoch=$WORKER_EPOCH"
    exit 0
  fi
  _sf_try=0
  until profile_worker_lock; do
    _sf_try=$((_sf_try + 1))
    profile_epoch_current || { asb_log "stock settings restore superseded while waiting for the apply lock"; exit 0; }
    [ "$_sf_try" -ge 3 ] && { asb_log "stock settings restore deferred: apply lock busy (ledger kept for boot / next Stock)"; exit 0; }
  done
  # A newer profile kills this pass (kill_prev_worker): the shell runs the trap once the
  # settings call in flight returns, and exits - the lock is held until then, so the newer
  # worker's writes always land after the last restored key, never under it.
  trap 'profile_worker_unlock' EXIT
  trap 'profile_worker_unlock; exit 0' HUP INT TERM
  ASB_PB_GUARD=profile_epoch_current
  if command -v asb_stock_finish >/dev/null 2>&1; then
    asb_stock_finish
    _sf_rc=$?
  else
    _sf_rc=0
  fi
  unset ASB_PB_GUARD
  if profile_epoch_current && [ -f "$MODDIR/runtime/asb_vendor_cap.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_vendor_cap.sh" sync >/dev/null 2>&1
  fi
  if [ "$_sf_rc" = 2 ]; then
    asb_log "stock settings restore superseded by a newer profile - ledger kept"
  elif [ "$_sf_rc" != 0 ]; then
    asb_log "stock settings restore partial epoch=$WORKER_EPOCH; retained pending records"
  else
    asb_log "stock settings restore done epoch=$WORKER_EPOCH"
  fi
  exit 0
}

quick_return_or_spawn() {
  _prev="$(cat /data/adb/asb/active_profile 2>/dev/null)"
  [ -z "$_prev" ] && _prev="unknown"
  echo "$_prev" > "$STATE_DIR/prev_profile" 2>/dev/null || true
  echo "$PROFILE" > "$MODDIR/current_profile" 2>/dev/null || true
  echo "$PROFILE" > /data/adb/asb/active_profile 2>/dev/null || true

  # Plan B5: Android's own battery saver as the last step of the auto profile. The governor
  # writes auto_battery_origin before its low-battery switch and removes it before the switch
  # back; the helper turns the saver on only when the user has it off and gives back only a
  # saver it switched on itself.
  if [ -f "$MODDIR/runtime/asb_battery_saver.sh" ]; then
    if [ "$PROFILE" = battery ] && [ "$PROFILE_FLAG" = auto ] && [ -f /data/adb/asb/auto_battery_origin ]; then
      ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_battery_saver.sh" enter >/dev/null 2>&1 & )
    elif [ "$PROFILE" != battery ] && [ -f /data/adb/asb/battery_saver.ledger ]; then
      ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_battery_saver.sh" leave >/dev/null 2>&1 & )
    fi
  fi

  if [ "$PROFILE" = "stock" ]; then
    # The immediate part of the Stock transaction (fix177): stop ASB, release profile leases,
    # put every sysfs value back - then return. The settings part of the ledger is a Java
    # process per key (about 30 s on the owner's OP15, with the WebUI frozen the whole time),
    # so it runs in a detached pass that a newer profile supersedes (asb_stock_enter is the
    # complete transaction boot and the worker still use). Starting the ordinary worker
    # afterwards would only repeat the same no-policy branch behind the old Smart lock.
    stock_cancel_pending_worker
    if command -v asb_stock_enter_fast >/dev/null 2>&1; then
      asb_stock_enter_fast
      update_desc_now
      # profile_core (sourced by update_desc_now) brings the lease arbiter: release again now
      # that it is loaded - before, the direct path called the release without it.
      command -v asb_stock_release_profile_leases >/dev/null 2>&1 && asb_stock_release_profile_leases
      spawn_stock_finish
    else
      notify_governor
      update_desc_now
    fi
    asb_log 'stock applied immediately; no duplicate profile worker spawned'
    echo "Stock applied: ASB policy stopped"
    exit 0
  fi

  notify_governor
  update_desc_now
  spawn_worker
  echo "Profile scheduled: $PROFILE"
  exit 0
}

run_worker() {
  [ -n "$WORKER_EPOCH" ] || WORKER_EPOCH="$(cat "$EPOCH_FILE" 2>/dev/null)"
  if ! profile_epoch_current; then
    asb_log "worker superseded before start profile=$PROFILE epoch=$WORKER_EPOCH"
    exit 0
  fi
  # A superseded worker finishes its settings call in flight before its TERM trap runs, which
  # can take longer than 10 s: wait for it (and stop waiting once this epoch is superseded).
  if ! profile_worker_lock 60; then
    if profile_epoch_current; then
      asb_log "worker deferred: apply lock busy profile=$PROFILE epoch=$WORKER_EPOCH"
    else
      asb_log "worker superseded while waiting for the apply lock profile=$PROFILE epoch=$WORKER_EPOCH"
    fi
    exit 0
  fi
  # TERM from a newer worker: unlock AND stop. Unlocking alone let this pass go on applying
  # without the lock, under the newer worker (issue #29).
  trap 'profile_worker_unlock' EXIT
  trap 'profile_worker_unlock; exit 0' HUP INT TERM
  if ! profile_epoch_current; then
    asb_log "worker superseded after lock profile=$PROFILE epoch=$WORKER_EPOCH"
    exit 0
  fi
  if [ ! -r "$PROFILE_CORE" ]; then
    asb_log "worker failed: missing profile_core.sh (checked runtime/ and common/)"
    exit 1
  fi

  PROFILE="$PROFILE"
  # profile_core reads PROFILE_FLAG to tell an automatic switch from one the user asked
  # for - it must not restart SystemUI behind their back. Export it so the value is
  # visible to everything sourced below rather than only to this shell.
  export PROFILE_FLAG
  . "$PROFILE_CORE" || {
    asb_log "worker failed: source profile_core"
    exit 1
  }

  if ! command -v asb_apply_profile_once >/dev/null 2>&1; then
    asb_log "worker failed: asb_apply_profile_once missing"
    exit 1
  fi
  # A read-only profile-details sheet can separate this transaction from older ledger
  # rows and later dynamic FSM adjustments. The marker itself performs no device write.
  command -v asb_ledger_note >/dev/null 2>&1 &&     asb_ledger_note profile apply_begin "$PROFILE" "" "" deferred "epoch=$WORKER_EPOCH trigger=$PROFILE_FLAG" ""

  _rc=0
  _i=1
  # Stock is a release/restore transaction, not a profile that needs retrying. One guarded
  # pass makes the WebUI change immediate and avoids three needless stop/restore cycles.
  _passes=4
  [ "$PROFILE" = "stock" ] && _passes=1
  while [ "$_i" -le "$_passes" ]; do
    if ! profile_epoch_current; then
      asb_log "worker superseded profile=$PROFILE epoch=$WORKER_EPOCH pass=$_i"
      exit 0
    fi
    PROFILE="$PROFILE"
    asb_apply_profile_once || _rc=1
    sleep 2
    _i=$((_i + 1))
  done
  if [ "$PROFILE" != "stock" ] && profile_epoch_current; then
    [ -f "$MODDIR/runtime/asb_net_offload.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_offload.sh" >/dev/null 2>&1
    [ -f "$MODDIR/runtime/asb_net_apply.sh" ] && MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_apply.sh" >/dev/null 2>&1
    # Once per switch, not per pass: a framework Settings write (the boot pass wrote it only once).
    command -v asb_apply_netstats_poll >/dev/null 2>&1 && asb_feature_enabled VM && asb_apply_netstats_poll
    asb_log "profile=$PROFILE: network settings from the WebUI re-asserted over the profile rails"
  fi
  if [ "$PROFILE" != "stock" ] && profile_epoch_current && [ -f "$MODDIR/runtime/asb_kernel_controls.sh" ] && asb_feature_enabled KERNEL; then
    _kc_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_kernel_controls.sh" follow "$PROFILE" 2>/dev/null)"
    _kc_sum="$(printf '%s\n' "$_kc_out" | awk -F'|' '$3 == "auto" { k = $1; sub(/^kernel_/, "", k); printf "%s%s=%s:%s", (n++ ? " " : ""), k, $2, $4 }')"
    asb_log "profile=$PROFILE: kernel controls follow the profile ${_kc_sum:-(none set to auto)}"
  fi
  if profile_epoch_current && [ -f "$MODDIR/runtime/asb_vendor_cap.sh" ]; then
    _vc_out="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_vendor_cap.sh" sync 2>/dev/null | head -n 1)"
    asb_log "profile=$PROFILE: vendor CPU ceiling ${_vc_out:-result=none}"
  fi
  if command -v asb_ledger_note >/dev/null 2>&1; then
    _profile_result=applied
    [ "$_rc" = "0" ] || _profile_result=readback_mismatch
    asb_ledger_note profile apply_end "$PROFILE" "" "" "$_profile_result" "epoch=$WORKER_EPOCH rc=$_rc" ""
  fi
  asb_log "worker done profile=$PROFILE rc=$_rc"

  if [ "$_rc" = "0" ]; then
    _ts="$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || date)"
    _prev="$(cat "$STATE_DIR/prev_profile" 2>/dev/null)"
    [ -z "$_prev" ] && _prev="unknown"
    _trigger="${PROFILE_FLAG:-user}"
    printf '%s\t%s -> %s\ttrigger=%s\n' "$_ts" "$_prev" "$PROFILE" "$_trigger" >> /data/adb/asb/profile_switches.log 2>/dev/null
    rm -f "$STATE_DIR/prev_profile" 2>/dev/null || true
  fi

  exit $_rc
}

[ "$MODE" = "worker" ] && run_worker
[ "$MODE" = "stock_finish" ] && run_stock_finish
quick_return_or_spawn
