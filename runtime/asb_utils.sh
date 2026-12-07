
asb_map_profile_vars() {
  _P_RAVG="$RAVG_TICKS"
  _P_IDLE="$WALT_IDLE"
  _P_IDLEC="$WALT_IDLE_CLUST"
  _P_CLUT="$WALT_CLUSTER"
  _P_CLUTC="$WALT_CLUSTER_CLUST"
  _P_COLOC="$WALT_COLOC"
  _P_PIPE="$WALT_PIPE"
  _P_PIPEN="$WALT_PIPE_NONSP"
  _P_PIPES="$WALT_PIPE_SP"
  _P_CPUL="$CPU_MIN_LITTLE"
  _P_CPUB="$CPU_MIN_BIG"
  _P_SWAP="$VM_SWAPPINESS"
  _P_DEXP="$VM_DIRTY_EXPIRE"
  _P_DWB="$VM_DIRTY_WRITEBACK"
  _P_GTMR="$GPU_IDLE_TIMER"
  _P_BHYST="$WALT_BUSY_HYST"
  _P_EDB="$WALT_ED_BOOST"
  _P_TOPW="$WALT_TOPAPP_WEIGHT"
  _P_MINTB="$WALT_BOOST_MIN_UTIL"
  _P_SBOOST="$WALT_SCHED_BOOST"
  _P_UCL_BG="$UCL_BG_MIN"
  _P_UCL_FG="$UCL_FG_MIN"
  _P_UCL_TOP="$UCL_TOP_MIN"
  # CPU caps are NOT loaded here.
  # Leaving the legacy absolute CPU_CAP_*/CPU_MAX_* in them caused apply_cpufreq_caps to
  # misread an absolute kHz as a percent.
  _P_CPUCAP_L=""
  _P_CPUCAP_B=""
  _P_CPU_MAXL=""
  _P_CPU_MAXB=""
  case "$WIFI_PM_MODE" in
    off) _P_WLAN_PM=0 ;;
    on) _P_WLAN_PM=1 ;;
    *) _P_WLAN_PM=2 ;;
  esac
  _P_WLAN_TXQLEN="$WIFI_TXQLEN"
  _P_LATENCY_SENSITIVE="$LATENCY_SENSITIVE"
  _P_GPU_MIN_PCT="$GPU_MIN_PCT"
  _P_GPU_MAX_PCT="$GPU_MAX_PCT"
  _P_VFS="$VM_VFS"
  _P_STATINT="$VM_STAT_INTERVAL"
  _P_WMARK="$VM_WMARK"
  _P_MINFREE="$VM_MINFREE"
  _P_QDISC="$NET_QDISC"
  _P_TCP_RMEM="$NET_TCP_RMEM"
  _P_TCP_WMEM="$NET_TCP_WMEM"
  _P_TCP_NOTSENT="$NET_TCP_NOTSENT"
  _P_NET_BACKLOG="$NET_BACKLOG"
  _P_NET_BUDGET="$NET_BUDGET"
  _P_NET_BUDGET_US="$NET_BUDGET_USECS"
  _P_DEV_WEIGHT="$NET_DEV_WEIGHT"
  _P_TCP_FASTOPEN="$NET_TCP_FASTOPEN"
  _P_TCP_KEEPIDLE="$NET_TCP_KEEPIDLE"
  _P_TCP_FIN="$NET_TCP_FIN"
  _P_UDP_MEM="$NET_UDP_MEM"
  _P_TCP_MTU_PROBING="$NET_TCP_MTU_PROBING"
  _P_TCP_THIN="$NET_TCP_THIN"
  _P_TCP_RTO_MAX="$NET_TCP_RTO_MAX"
}

asb_load_profile() {
  ASB_PROFILE="$(cat "$MODDIR/current_profile" 2>/dev/null)"
  case "$ASB_PROFILE" in
    performance|battery|balanced) : ;;
    # "none" is a real state, not a missing value.
    #
    # A fresh install now leaves current_profile absent so the module applies nothing
    # until the user picks something. Every reader here defaulted to balanced, which
    # meant deleting the file changed the label and nothing else - the CPU still got
    # balanced's rails. Reported as: installed clean, Balanced was already on.
    #
    # Kept separate from smart: smart still steers, it just decides for itself. none
    # means nobody is steering, which is what an untouched install should look like.
    ''|none) ASB_PROFILE=none ;;
    *) ASB_PROFILE=balanced ;;
  esac
  PROFILE="$ASB_PROFILE"
  if [ -r "$MODDIR/profiles/$ASB_PROFILE.sh" ]; then
    . "$MODDIR/profiles/$ASB_PROFILE.sh"
  elif [ -r "$MODDIR/profiles/balanced.sh" ]; then
    PROFILE=balanced
    ASB_PROFILE=balanced
    . "$MODDIR/profiles/balanced.sh"
  fi
  asb_map_profile_vars
}

# Feature state is safety-critical: a missing/corrupt features.conf must never enable a
# property, sysfs or framework writer by accident.  Old builds are migrated by install.sh;
# runtime itself is deliberately fail-closed.
asb_feature_enabled() {
  _key="$1"
  [ -n "$_key" ] || return 1
  [ -r "$MODDIR/features.conf" ] || return 1
  _line="$(grep -E "^[[:space:]]*${_key}=" "$MODDIR/features.conf" 2>/dev/null | tail -n 1)"
  [ -n "$_line" ] || return 1
  _value="${_line#*=}"
  _value="${_value%%#*}"
  _value="$(printf '%s' "$_value" | tr -d '[:space:]\r')"
  [ "$_value" = "1" ]
}

# Broad Bluetooth stack mutations are never implied by BT=1.  BT=1 only declares that the
# package/device supports the domain; this marker is an explicit user experiment opt-in.
asb_bt_policy_enabled() {
  asb_feature_enabled BT && [ -f /data/adb/asb/enable_bt_policy ]
}

# WebUI audio actions persist their own explicit intent here.  This is intentionally separate
# from AUDIO=1, which merely makes manual audio controls available.
asb_audio_boot_policy_enabled() {
  asb_feature_enabled AUDIO && [ -f /data/adb/asb/audio_user_policy_enabled ]
}

has() { command -v "$1" >/dev/null 2>&1; }
asb_has_risky_vendor_stack() {
  for _d in /data/adb/modules /data/adb/modules_update /data/adb/ksu/modules /data/adb/ksu/modules_update; do
    [ -d "$_d" ] || continue
    ls "$_d" 2>/dev/null | grep -qiE 'zeromount|overlayfs|susfs' && return 0
  done
  return 1
}
writef() { [ -w "$1" ] || return 1; echo "$2" > "$1" 2>/dev/null; }
readf() { [ -r "$1" ] && cat "$1" 2>/dev/null; }
writef_retry() {
  local _p="$1" _v="$2" _tries="${3:-3}" _delay="${4:-0.25}"
  [ -e "$_p" ] || return 1
  local i=1
  while [ $i -le $_tries ]; do
    [ -w "$_p" ] || return 1
    echo "$_v" > "$_p" 2>/dev/null || true
    [ -r "$_p" ] || return 0
    [ "$(cat "$_p" 2>/dev/null)" = "$_v" ] && return 0
    sleep "$_delay"
    i=$((i+1))
  done
  return 1
}
wait_path() {
  local _p="$1" _t="${2:-8}" i=0
  while [ $i -lt $_t ]; do
    [ -e "$_p" ] && return 0
    sleep 1
    i=$((i+1))
  done
  return 1
}
writef_verify() {
  _p="$1"; _v="$2"
  writef "$_p" "$_v" || return 1
  [ -r "$_p" ] || return 0
  _cur="$(cat "$_p" 2>/dev/null)"
  [ "$_cur" = "$_v" ] && return 0
  return 1
}
# Keep a copy of the chosen profile outside the module directory.
#
# The install-time carry-over reads /data/adb/modules/AutoSystemBoost/current_profile,
# which is gone if the module was removed before reinstalling. /data/adb/asb survives
# that, so a reinstall after a manual uninstall still remembers the choice - and if the
# user genuinely wants a clean slate, uninstall.sh clears the whole directory.
asb_backup_profile() {
  _bp="$(cat "$MODDIR/current_profile" 2>/dev/null | tr -d " \r\n")"
  case "$_bp" in
    performance|battery|balanced|smart|none)
      mkdir -p /data/adb/asb 2>/dev/null
      printf '%s\n' "$_bp" > /data/adb/asb/current_profile.bak 2>/dev/null ;;
  esac
}

asb_update_desc() {
  _p="$(cat "$MODDIR/current_profile" 2>/dev/null)"
  case "$_p" in
    performance) _s="description=[Performance 🔥 active ✅]" ;;
    battery) _s="description=[Battery 🔋 active ✅]" ;;
    smart) _s="description=[Smart Mode 🤖 active ✅]" ;;
    stock) _s="description=[Stock 👶🏻 active ✅]" ;;
    ''|none) _s="description=[no profile selected — open the WebUI to choose one]" ;;
    *) _s="description=[Balanced ⚖️ active ✅]" ;;
  esac
  # R2 audit: called on every apply pass; an unchanged line leaves module.prop alone.
  [ "$(grep -m 1 '^description=' "$MODDIR/module.prop" 2>/dev/null)" = "$_s" ] && return 0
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
sysctlw() {
  # local, not globals.
  # This function is shadowed by profile_core.sh's version today purely because service.sh
  # sources that one second - flip the sourcing order and this one starts clobbering any caller
  # variable named k, v or p, which is a very quiet way to break a loop.
  local k="$1" v="$2" p
  if has sysctl; then
    sysctl -w "$k=$v" >/dev/null 2>&1 && return 0
  fi
  p="/proc/sys/$(echo "$k" | tr . /)"
  [ -w "$p" ] || return 1
  echo "$v" > "$p" 2>/dev/null
}

ASB_GOV="$MODDIR/bin/asb"
ASB_GOV_ENABLED=0
[ -r "$MODDIR/runtime/asb_stock_policy.sh" ] && . "$MODDIR/runtime/asb_stock_policy.sh"

asb_governor_running() {
  [ -f /dev/.asb/governor.pid ] || return 1
  _gpid="$(cat /dev/.asb/governor.pid 2>/dev/null)"
  [ -n "$_gpid" ] && kill -0 "$_gpid" 2>/dev/null
}

asb_governor_start() {
  [ -x "$ASB_GOV" ] || return 1
  # Stock is deliberately no-intervention: do not turn a missing daemon into a recovery
  # event or start a policy writer merely because the CPU feature exists.
  if command -v asb_stock_profile_active >/dev/null 2>&1 && asb_stock_profile_active; then
    ASB_GOV_ENABLED=0
    return 2
  fi
  asb_governor_running && return 0
  mkdir -p "$MODDIR/config"
  if [ ! -f "$MODDIR/config/governor.conf" ] && [ -f "$MODDIR/config/governor.conf.shipped" ]; then
    cp "$MODDIR/config/governor.conf.shipped" "$MODDIR/config/governor.conf"
  fi
  mkdir -p /dev/.asb
  nice -n 10 "$ASB_GOV" >/dev/null 2>&1 &
  sleep 0.3
  asb_governor_running || return 1
  ASB_GOV_ENABLED=1
  asb_log "governor started (pid=$(cat /dev/.asb/governor.pid 2>/dev/null))"
  return 0
}

asb_governor_set_profile() {
  [ "$ASB_GOV_ENABLED" -eq 1 ] || return 0
  asb_governor_running || return 0
  "$ASB_GOV" "profile:$ASB_PROFILE" >/dev/null 2>&1 || true
}

# service.sh may source this library during early init, before Android's framework and
# vendor PowerHAL are ready.  Starting a metrics/policy daemon at that point is precisely
# why non-Stock boots were materially slower than Stock.  The service starts it from the
# post-boot worker instead; direct/runtime callers retain the historical autostart behaviour.
if [ "${ASB_DEFER_GOVERNOR_START:-0}" != "1" ] && \
   asb_feature_enabled CPU && [ -x "$ASB_GOV" ] && \
   { ! command -v asb_stock_profile_active >/dev/null 2>&1 || ! asb_stock_profile_active; }; then
  asb_governor_start && ASB_GOV_ENABLED=1
fi
