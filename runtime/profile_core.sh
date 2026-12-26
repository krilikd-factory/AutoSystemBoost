# Settings wrapper: falls back to the content provider where the `settings` command
# cannot reach the service. On a OnePlus 15R every call returned "Failure calling
# service settings" while exiting 0, so writes looked successful and reads returned the
# error text as a value - this makes those calls work without changing any of them.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh"

command -v asb_settings_put >/dev/null 2>&1 || asb_settings_put() {
  settings put "$1" "$2" "$3" >/dev/null 2>&1 || true
}
#!/system/bin/sh
MODID="AutoSystemBoost"
ASB_STATE_DIR="/dev/.asb_profile_state"
mkdir -p "$ASB_STATE_DIR" >/dev/null 2>&1 || true

asb_resolve_moddir() {
  local _hint="$1" _d
  for _d in \
    "$_hint" \
    "${0%/*}" \
    "/data/adb/modules/$MODID" \
    "/data/adb/modules_update/$MODID" \
    "/data/adb/modules/${MODID}_TMP" \
    "/data/adb/modules_update/${MODID}_TMP" \
    /data/adb/modules/*AutoSystemBoost* \
    /data/adb/modules_update/*AutoSystemBoost*
  do
    [ -n "$_d" ] || continue
    [ -f "$_d/module.prop" ] && { echo "$_d"; return 0; }
  done
  echo "/data/adb/modules/$MODID"
}

MODDIR="$(asb_resolve_moddir "$MODDIR")"
[ -r "$MODDIR/runtime/asb_arbiter.sh" ] && . "$MODDIR/runtime/asb_arbiter.sh"
[ -r "$MODDIR/runtime/asb_device_bounds.sh" ] && . "$MODDIR/runtime/asb_device_bounds.sh"

has() { command -v "$1" >/dev/null 2>&1; }
readf() { [ -r "$1" ] && cat "$1" 2>/dev/null; }
# Two attempts, 60 ms apart - not eight attempts 180 ms apart.
#
# The old figures assumed a node that is briefly busy and will settle. Measurement says
# otherwise: a boot timeline put post_boot_core_policy at 44-56 seconds of a 113-129 second
# startup, and the arithmetic of this file accounts for it exactly - 40 calls at up to 8
# tries and 0.18 s each is 51 seconds of sleeping per pass, doubled by the per-cluster loop.
#
# A sysfs node that has refused the same value twice in 120 ms is not going to accept it on
# the sixth try; it is owned by the vendor or writable in name only. Two attempts still
# absorb the genuine transient case - a node busy for a few milliseconds during boot - while
# cutting the worst case from about 100 seconds to under 5.
#
# The dead-node memory below still helps, but only for repeated calls: a boot makes exactly
# one pass, so the first pass had to get cheaper on its own.
asb_profile_value_equal() {
  [ "$2" = "$3" ] && return 0
  case "$1" in
    */*uclamp.min|*/*uclamp.max)
      awk -v a="$2" -v b="$3" 'BEGIN { n="^[0-9]+([.][0-9]+)?$"; exit !(a~n && b~n && a+0==b+0) }' ;;
    */cpus|*/cpuset.cpus)
      awk -v a="$2" -v b="$3" '
        function expand(s, set,   fields,range,i,j,n,count) {
          count=split(s,fields,",")
          for(i=1;i<=count;i++) {
            if(fields[i] !~ /^[0-9]+(-[0-9]+)?$/) return 0
            n=split(fields[i],range,"-"); if(n==1) range[2]=range[1]
            if(range[1]+0>range[2]+0 || range[2]+0>8191) return 0
            for(j=range[1]+0;j<=range[2]+0;j++) set[j]=1
          }
          return count>0
        }
        BEGIN {
          if(!expand(a,x) || !expand(b,y)) exit 1
          for(i in x) if(!(i in y)) exit 1
          for(i in y) if(!(i in x)) exit 1
        }' ;;
    *) return 1 ;;
  esac
}
writef_retry() {
  local _actual _i _p="$1" _v="$2" _tries="${3:-5}" _delay="${4:-0.12}"
  if command -v asb_profile_baseline_capture_path >/dev/null 2>&1; then
    asb_profile_baseline_capture_path "$_p" || return 1
  fi
  _i=1
  [ -e "$_p" ] || return 1
  while [ "$_i" -le "$_tries" ]; do
    [ -w "$_p" ] || return 1
    if echo "$_v" > "$_p" 2>/dev/null; then
      _actual="$(cat "$_p" 2>/dev/null)" && asb_profile_value_equal "$_p" "$_v" "$_actual" && return 0
    fi
    sleep "$_delay"
    _i=$((_i+1))
  done
  # A full round of retries and it still is not holding: remember that.
  case " ${ASB_WRITEF_DEAD:-} " in
    *" $_p "*) ;;
    *) ASB_WRITEF_DEAD="${ASB_WRITEF_DEAD:-} $_p" ;;
  esac
  return 1
}

sysctlw() {
  local k="$1" v="$2" p
  p="/proc/sys/$(echo "$k" | tr . /)"
  if command -v asb_profile_baseline_capture_path >/dev/null 2>&1; then
    asb_profile_baseline_capture_path "$p" || return 1
  fi
  if has sysctl; then sysctl -w "$k=$v" >/dev/null 2>&1 && return 0; fi
  [ -w "$p" ] || return 1
  echo "$v" > "$p" 2>/dev/null
}

# Keep this standalone fallback aligned with runtime/asb_utils.sh: unavailable or malformed
# feature state must disable writers rather than activating every optional domain.
asb_feature_enabled() {
  local _key="$1" _line _value
  [ -n "$_key" ] || return 1
  [ -r "$MODDIR/features.conf" ] || return 1
  _line="$(grep -E "^[[:space:]]*${_key}=" "$MODDIR/features.conf" 2>/dev/null | tail -n 1)"
  [ -n "$_line" ] || return 1
  _value="${_line#*=}"
  _value="${_value%%#*}"
  _value="$(printf '%s' "$_value" | tr -d '[:space:]\r')"
  [ "$_value" = "1" ]
}

asb_update_desc() {
  local _s _p _z
  _p="$(cat "$MODDIR/current_profile" 2>/dev/null)"
  # Second copy of this function - asb_utils.sh has the other. This one wins because
  # profile_core is sourced later, and it was missing the ''|none arm: a fresh install
  # with no profile fell through to *) so the module card said "Balanced" while the
  # WebUI correctly said "not selected". Same shape as the duplicate install.sh.
  case "$_p" in
    performance) _s='description=[Performance 🔥 active ✅]' ;;
    battery)     _s='description=[Battery 🔋 active ✅]' ;;
    smart)       _s='description=[Smart Mode 🤖 active ✅]' ;;
    stock)       _s='description=[Stock 👶🏻 active ✅]' ;;
    ''|none)     _s='description=[no profile selected — open the WebUI to choose one]' ;;
    *)           _s='description=[Balanced ⚖️ active ✅]' ;;
  esac
  _z=''
  case "$_p" in
    ''|none) ;;
    *) [ -f "$MODDIR/runtime/asb_module_desc.sh" ] && _z="$(MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_module_desc.sh" suffix 2>/dev/null)" ;;
  esac
  case "$_z" in *[/\&\\]*) _z='' ;; esac
  [ -n "$_z" ] && _s="$_s   $_z"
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

asb_cpu_cluster_init() {
  _cpu_sys="${ASB_CPU_SYSFS:-/sys/devices/system/cpu}"   # overridable for host tests
  LITTLE_POLICY=""
  BIG_POLICY=""
  CPU_MAX=7
  LITTLE_END=5
  for _p in $_cpu_sys/cpufreq/policy*; do
    [ -d "$_p" ] || continue
    [ -z "$LITTLE_POLICY" ] && LITTLE_POLICY="$_p"
    BIG_POLICY="$_p"
  done
  [ -z "$LITTLE_POLICY" ] && LITTLE_POLICY=$_cpu_sys/cpufreq/policy0
  [ -z "$BIG_POLICY" ] && BIG_POLICY="$LITTLE_POLICY"
  if [ -r $_cpu_sys/present ]; then
    _present="$(cat $_cpu_sys/present 2>/dev/null)"
    case "$_present" in *-*) CPU_MAX="${_present##*-}" ;; *) CPU_MAX="$_present" ;; esac
  fi
  [ -n "$CPU_MAX" ] || CPU_MAX=7
  if [ -r "$LITTLE_POLICY/related_cpus" ]; then
    _last="$(tr ' ' '\n' < "$LITTLE_POLICY/related_cpus" | tail -n 1)"
    case "$_last" in ''|*[!0-9]*) : ;; *) LITTLE_END="$_last" ;; esac
  fi
  [ "$LITTLE_END" -ge "$CPU_MAX" ] 2>/dev/null && LITTLE_END=$((CPU_MAX>1 ? CPU_MAX-1 : CPU_MAX))
  FG_CPUS="0-$CPU_MAX"
  BG_CPUS="0-$LITTLE_END"
  # Foreground and top-app may use every present core on every profile (fix233).
  # Battery still owns lower frequency/uclamp ceilings and BG_CPUS keeps background work
  # off the faster clusters. Pinning its visible apps below the prime cluster made the
  # unlock/launch lift raise a prime ceiling that launcher/SystemUI could never use.
}

asb_pick_nearest_freq() {
  _dir="$1"
  _target="$2"
  [ -d "$_dir" ] || return 1
  if [ -r "$_dir/scaling_available_frequencies" ]; then
    _pick="$(tr ' ' '\n' < "$_dir/scaling_available_frequencies" | grep -v '^$' | sort -n | awk -v t="$_target" '$1<=t{v=$1} END{print v}')"
    [ -n "$_pick" ] || _pick="$(tr ' ' '\n' < "$_dir/scaling_available_frequencies" | grep -v '^$' | sort -n | head -1)"
  else
    _pick="$_target"
  fi
  [ -n "$_pick" ] && echo "$_pick"
}

asb_pick_freq_pct() {
  _dir="$1"
  _pct="$2"
  [ -d "$_dir" ] || return 1
  _max="$(cat "$_dir/cpuinfo_max_freq" 2>/dev/null)"
  [ -n "$_max" ] || return 1
  _target=$(( _max * _pct / 100 ))
  asb_pick_nearest_freq "$_dir" "$_target"
}

asb_pick_gpu_pct() {
  _dir=/sys/class/kgsl/kgsl-3d0/devfreq
  _pct="$1"
  [ -d "$_dir" ] || return 1
  _max="$(cat "$_dir/max_freq" 2>/dev/null)"
  [ -n "$_max" ] || return 1
  _target=$(( _max * _pct / 100 ))
  if [ -r "$_dir/available_frequencies" ]; then
    _pick="$(tr ' ' '\n' < "$_dir/available_frequencies" | grep -v '^$' | sort -n | awk -v t="$_target" '$1<=t{v=$1} END{print v}')"
    [ -n "$_pick" ] || _pick="$(tr ' ' '\n' < "$_dir/available_frequencies" | grep -v '^$' | sort -n | head -1)"
  else
    _pick="$_target"
  fi
  [ -n "$_pick" ] && echo "$_pick"
}

# The arbiter lease covers a whole resource. Claim it only if every exposed
# node accepted its value. Keep the actual readback for each attempted write.
asb_profile_group_write() {
  local node="$1" want="$2" live outcome reason
  [ -e "$node" ] || return 0
  _group_seen=$((_group_seen + 1))
  outcome=rejected
  if writef_retry "$node" "$want" 2 0.06; then outcome=applied; fi
  if ! live="$(cat "$node" 2>/dev/null)"; then live=unknown; outcome=unavailable; fi
  if [ "$outcome" = applied ] && ! asb_profile_value_equal "$node" "$want" "$live"; then outcome=rejected; fi
  [ "$outcome" != applied ] || _group_ok=$((_group_ok + 1))
  _group_want="$want"; _group_live="$live"
  reason="$(printf '%s' "$node" | tr '/' '.')"
  command -v asb_arbiter_note >/dev/null 2>&1 && asb_arbiter_note "$_group_resource" profile "$reason" "$want" "$live" "$outcome"
  return 0
}
asb_profile_group_finish() {
  local result
  if [ "$_group_seen" -eq 0 ]; then result=unavailable
  elif [ "$_group_ok" -eq "$_group_seen" ]; then result=applied
  elif [ "$_group_ok" -eq 0 ]; then result=rejected
  else result=partial; fi
  if [ "$result" = applied ]; then
    command -v asb_arbiter_claim >/dev/null 2>&1 && asb_arbiter_claim "$_group_resource" profile 30 120 profile_apply
  else
    command -v asb_arbiter_release >/dev/null 2>&1 && asb_arbiter_release "$_group_resource" profile
  fi
  command -v asb_arbiter_note >/dev/null 2>&1 && asb_arbiter_note "$_group_resource" profile profile_apply "${_group_want:--}" "${_group_live:--}" "$result"
  return 0
}

asb_apply_cpuset() {
  asb_feature_enabled CPU || return 0
  local _root _grp _cam_guard
  local _group_resource=cpuset_fg _group_seen=0 _group_ok=0 _group_want= _group_live=
  _cam_guard=0
  [ -f /dev/.asb/camera_guard ] && _cam_guard=1
  for _root in /dev/cpuset /sys/fs/cgroup; do
    [ -d "$_root" ] || continue
    for _grp in background system-background; do
      [ -e "$_root/$_grp/cpus" ] && writef_retry "$_root/$_grp/cpus" "$BG_CPUS" 2 0.06 || true
      [ -e "$_root/$_grp/cpuset.cpus" ] && writef_retry "$_root/$_grp/cpuset.cpus" "$BG_CPUS" 2 0.06 || true
    done
    # Camera owns foreground/top-app placement while a stream is active. A
    # profile switch may update background groups, but must not pull the camera
    # back to LITTLE cores or overwrite the guard snapshot. The generic lease
    # also protects this path from a future higher-priority safety policy.
    [ "$_cam_guard" = "1" ] && continue
    command -v asb_arbiter_can_write >/dev/null 2>&1 && ! asb_arbiter_can_write cpuset_fg profile && continue
    for _grp in foreground top-app; do
      asb_profile_group_write "$_root/$_grp/cpus" "$FG_CPUS"
      asb_profile_group_write "$_root/$_grp/cpuset.cpus" "$FG_CPUS"
    done
  done
  [ "$_cam_guard" = 1 ] || asb_profile_group_finish
}

asb_apply_uclamp() {
  asb_feature_enabled CPU || return 0
  local _root _tier _min _max _cam_guard
  local _group_resource=uclamp_max _group_seen=0 _group_ok=0 _group_want= _group_live=
  _cam_guard=0
  [ -f /dev/.asb/camera_guard ] && _cam_guard=1

  # Lower the GLOBAL uclamp.min ceiling before touching the per-cgroup values.
  #
  # /proc/sys/kernel/sched_util_clamp_min is the maximum any task may REQUEST as its
  # minimum utilisation. OxygenOS ships it at 1024, i.e. "anything may demand full
  # capacity", and a vendor boost framework then does exactly that - so the scheduler
  # holds frequencies up regardless of real load, and the per-cgroup UCL_TOP_MIN this
  # function writes is quietly outranked. Measured 1024 on an OP13 that users reported
  # as running hot; the README has claimed 0 since V57 and nothing implemented it.
  #
  # Not set to 0. Zero forbids any minimum at all, including the ones the system uses
  # for touch response and audio, and the phone feels sluggish where it matters most.
  # The cap is the profile's own top-app minimum instead: tasks may still ask for a
  # floor, just not for one above what this profile considers reasonable.
  #
  # sched_util_clamp_max is left alone - it is the ceiling on maximum, and lowering it
  # would cap peak performance rather than stop the needless boosting.
  if [ -w /proc/sys/kernel/sched_util_clamp_min ]; then
    _gmin="$(( ( ${UCL_TOP_MIN:-50} * 1024 ) / 100 ))"
    # Never below 20%: some ROMs treat a very low global ceiling as "no boosting at
    # all" and audio glitches under load.
    [ "$_gmin" -lt 205 ] && _gmin=205
    _gcur="$(cat /proc/sys/kernel/sched_util_clamp_min 2>/dev/null)"
    case "$_gcur" in
      ''|*[!0-9]*) _gcur=1024 ;;
    esac
    # V67-test14: one rule for a boot and for a switch. With the native governor running nothing
    # writes this node at boot (the ROM's value stays), yet a profile switch lowered it here and
    # it stayed lowered until the next reboot: the same profile behaved in two ways depending on
    # whether the phone had been restarted since it was chosen. Under a live governor the node
    # is left as the ROM has it, and a value an earlier switch of this boot lowered goes back.
    _gkeep="${ASB_UCLAMP_GMIN_ROM:-/dev/.asb/uclamp_gmin_rom}"
    if asb_profile_gov_alive; then
      if [ -s "$_gkeep" ]; then
        read -r _grom < "$_gkeep" 2>/dev/null || _grom=""
        case "$_grom" in ''|*[!0-9]*) : ;; *)
          [ "$_gcur" -ne "$_grom" ] && { writef_retry /proc/sys/kernel/sched_util_clamp_min "$_grom" 2 0.06 || true
            asb_log "uclamp: global min ceiling ${_gcur} -> ${_grom} (the ROM's value, as at boot with the governor)"; } ;;
        esac
        rm -f "$_gkeep" 2>/dev/null
      fi
    elif [ "$_gcur" -ne "$_gmin" ]; then
      [ -s "$_gkeep" ] || printf '%s\n' "$_gcur" > "$_gkeep" 2>/dev/null
      writef_retry /proc/sys/kernel/sched_util_clamp_min "$_gmin" 2 0.06 || true
      asb_log "uclamp: global min ceiling ${_gcur} -> ${_gmin} (profile top-app min ${UCL_TOP_MIN:-50}%)"
    fi
  fi
  for _root in /dev/cpuctl /sys/fs/cgroup /dev/cgroup; do
    [ -d "$_root" ] || continue
    # Optional headroom trim, applied on top of whatever the profile decided.
    #
    # Asked for as "lower the ceiling 10-15% per device model". A per-model table would be
    # the wrong shape: it needs a row for every phone the module is installed on, it goes
    # stale the moment a new one appears, and it would disagree with the per-device bounds
    # work that already scales these numbers to real hardware.
    #
    # Scaling the profile's own value composes with that instead of competing with it. The
    # profile already knows what 70% means on this chip; this says "and take a bit less
    # than that". One control, correct on hardware nobody has tested.
    #
    # 100 = no change, which is the default. Nothing moves for anyone who does not ask.
    _pc="$(grep -E '^[[:space:]]*perf_ceiling_pct=' "$MODDIR/config/governor.conf" 2>/dev/null \
           | head -1 | sed 's/.*=//' | tr -d ' \r')"
    case "$_pc" in ''|*[!0-9]*) _pc=100 ;; esac
    [ "$_pc" -lt 60 ] 2>/dev/null && _pc=60
    [ "$_pc" -gt 100 ] 2>/dev/null && _pc=100

    for _tier in background system-background foreground top-app; do
      case "$_tier" in
        background|system-background) _min="${UCL_BG_MIN:-}"; _max="${UCL_BG_MAX:-40}" ;;
        foreground) _min="${UCL_FG_MIN:-}"; _max="${UCL_FG_MAX:-70}" ;;
        *) _min="${UCL_TOP_MIN:-}"; _max="${UCL_TOP_MAX:-85}" ;;
      esac
      # Only the ceilings are scaled. The floors are what keep touch response and audio
      # alive; trimming those would trade heat for jank, which is not the deal on offer.
      # perf_ceiling_pct does not apply to the foreground.
      #
      # It multiplied every tier including top-app, so a profile with UCL_TOP_MAX=85 and
      # perf_ceiling_pct=70 published uclamp.max=59 for the app the user is looking at. A
      # device diag shows exactly that: "lease uclamp_max desired=59 applied=59" while the
      # prime cluster sat at 24% of hardware. The scheduler then refuses to raise frequency
      # past 59% no matter what the task asks for - on top of the frequency cap, not instead
      # of it. Two independent ceilings on the same work.
      #
      # That is the mechanism behind "I only scrolled a feed and it got hot": the work cannot
      # finish quickly, so it finishes slowly with the display and radio awake throughout.
      #
      # The setting keeps its meaning where it was intended - background and foreground tiers,
      # which is where a performance ceiling saves energy. top-app is what the user is
      # actually waiting on and is left to the profile rail alone.
      case "$_tier" in top-app) : ;; *)
      if [ "$_pc" -lt 100 ] 2>/dev/null; then
        case "$_max" in
          ''|*[!0-9]*) : ;;
          *) _max=$(( _max * _pc / 100 ))
             [ "$_max" -lt 10 ] && _max=10 ;;
        esac
      fi
      esac
      [ -e "$_root/$_tier/cpu.uclamp.min" ] && writef_retry "$_root/$_tier/cpu.uclamp.min" "$_min" 2 0.06 || true
      [ -e "$_root/$_tier/uclamp.min" ] && writef_retry "$_root/$_tier/uclamp.min" "$_min" 2 0.06 || true
      # Camera guard deliberately lifts max ceilings for deadline-sensitive
      # encode work. Keep writing minima, but defer every max write until it
      # releases its lease.
      # Never write an empty or zero ceiling.
      #
      # uclamp.max is a percentage and 0 is a legal value meaning "this group needs no CPU
      # at all" - the scheduler then refuses to raise frequency for it no matter what the
      # task does. An unset UCL_* variable expanded to the empty string here, which the
      # kernel accepts as exactly that. A device diag reads:
      #
      #   top-app uclamp.max = 0.00      foreground uclamp.max = 70.00
      #   background uclamp.max = 0.00   system-background uclamp.max = 0.00
      #
      # foreground got its value and the rest were clamped to zero. The app on screen was
      # told it needs no CPU, which is the strongest possible version of the "everything is
      # slow and the phone is hot" report: the work cannot go fast, so it goes long, with
      # the display and radio awake throughout.
      #
      # service.sh already guarded the same variables with :- defaults; this path did not.
      case "$_max" in
        ''|*[!0-9]*) _max="" ;;
        *) [ "$_max" -lt 1 ] 2>/dev/null && _max="" ;;
      esac
      if [ -n "$_max" ] && [ "$_cam_guard" != "1" ] && { ! command -v asb_arbiter_can_write >/dev/null 2>&1 || asb_arbiter_can_write uclamp_max profile; }; then
        asb_profile_group_write "$_root/$_tier/cpu.uclamp.max" "$_max"
        asb_profile_group_write "$_root/$_tier/uclamp.max" "$_max"
      fi
    done
    [ -e "$_root/top-app/cpu.uclamp.latency_sensitive" ] && writef_retry "$_root/top-app/cpu.uclamp.latency_sensitive" "$LATENCY_SENSITIVE" 2 0.06 || true
    [ -e "$_root/top-app/uclamp.latency_sensitive" ] && writef_retry "$_root/top-app/uclamp.latency_sensitive" "$LATENCY_SENSITIVE" 2 0.06 || true
  done
  [ "$_cam_guard" = 1 ] || asb_profile_group_finish
}

asb_profile_gov_alive() {
  if command -v asb_governor_running >/dev/null 2>&1 && [ -z "${ASB_GOV_PIDFILE:-}" ]; then
    asb_governor_running; return
  fi
  local _gp=""
  read -r _gp 2>/dev/null < "${ASB_GOV_PIDFILE:-/dev/.asb/governor.pid}"
  case "$_gp" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$_gp" 2>/dev/null
}

asb_apply_walt() {
  asb_feature_enabled CPU || return 0
  [ -d /proc/sys/walt ] || return 0
  # A live native governor owns the window and idle_enough (asb_writer.h): the shell writing
  # its profile value in between is a write war. These writes stay the no-governor fallback.
  if ! asb_profile_gov_alive; then
  [ -e /proc/sys/walt/sched_ravg_window_nr_ticks ] && [ ! -e /dev/.asb/walt_ravg_rom ] && writef_retry /proc/sys/walt/sched_ravg_window_nr_ticks "$RAVG_TICKS" 2 0.06 || true
  [ -e /proc/sys/walt/sched_idle_enough ] && writef_retry /proc/sys/walt/sched_idle_enough "$WALT_IDLE" 2 0.06 || true
  fi
  # The governor never writes the per-cluster idle_enough, so a profile switch still sets it.
  [ -e /proc/sys/walt/sched_idle_enough_clust ] && writef_retry /proc/sys/walt/sched_idle_enough_clust "$WALT_IDLE_CLUST" 2 0.06 || true
  [ -e /proc/sys/walt/sched_cluster_util_thres_pct ] && writef_retry /proc/sys/walt/sched_cluster_util_thres_pct "$WALT_CLUSTER" 2 0.06 || true
  [ -e /proc/sys/walt/sched_cluster_util_thres_pct_clust ] && writef_retry /proc/sys/walt/sched_cluster_util_thres_pct_clust "$WALT_CLUSTER_CLUST" 2 0.06 || true
  [ -e /proc/sys/walt/sched_min_task_util_for_colocation ] && writef_retry /proc/sys/walt/sched_min_task_util_for_colocation "$WALT_COLOC" 2 0.06 || true
  [ -e /proc/sys/walt/sched_pipeline_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_util_thres "$WALT_PIPE" 2 0.06 || true
  [ -e /proc/sys/walt/sched_pipeline_non_special_task_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_non_special_task_util_thres "$WALT_PIPE_NONSP" 2 0.06 || true
  [ -e /proc/sys/walt/sched_pipeline_special_task_util_thres ] && writef_retry /proc/sys/walt/sched_pipeline_special_task_util_thres "$WALT_PIPE_SP" 2 0.06 || true
  [ -e /proc/sys/walt/sched_busy_hyst_ns ] && writef_retry /proc/sys/walt/sched_busy_hyst_ns "$WALT_BUSY_HYST" 2 0.06 || true
  [ -e /proc/sys/walt/sched_ed_boost ] && writef_retry /proc/sys/walt/sched_ed_boost "$WALT_ED_BOOST" 2 0.06 || true
  [ -e /proc/sys/walt/sched_topapp_weight_pct ] && writef_retry /proc/sys/walt/sched_topapp_weight_pct "$WALT_TOPAPP_WEIGHT" 2 0.06 || true
  [ -e /proc/sys/walt/sched_min_task_util_for_boost ] && writef_retry /proc/sys/walt/sched_min_task_util_for_boost "$WALT_BOOST_MIN_UTIL" 2 0.06 || true
  [ -e /proc/sys/walt/sched_boost ] && writef_retry /proc/sys/walt/sched_boost "$WALT_SCHED_BOOST" 2 0.06 || true
}

asb_apply_cpu() {
  asb_feature_enabled CPU || return 0
  for _p in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$_p" ] || continue
    # CPU CAP OWNERSHIP: scaling_max/min are written ONLY by service.sh
    : # caps intentionally not computed or written here

    [ -w "$_p/schedutil/rate_limit_us" ] && writef_retry "$_p/schedutil/rate_limit_us" "$SCHED_RATE" 2 0.06 || true
    [ -w "$_p/schedutil/up_rate_limit_us" ] && writef_retry "$_p/schedutil/up_rate_limit_us" "$SCHED_UP_RATE" 2 0.06 || true
    [ -w "$_p/schedutil/down_rate_limit_us" ] && writef_retry "$_p/schedutil/down_rate_limit_us" "$SCHED_DOWN_RATE" 2 0.06 || true
    [ -w "$_p/schedutil/hispeed_load" ] && writef_retry "$_p/schedutil/hispeed_load" "$SCHED_HISPEED_LOAD" 2 0.06 || true
    [ -w "$_p/schedutil/hispeed_freq" ] && [ -n "$SCHED_HISPEED_FREQ" ] && writef_retry "$_p/schedutil/hispeed_freq" "$SCHED_HISPEED_FREQ" 2 0.06 || true
  done
  asb_apply_cpuset
  asb_apply_uclamp
}

asb_apply_gpu() {
  asb_feature_enabled CPU || return 0
  [ -w /sys/class/kgsl/kgsl-3d0/idle_timer ] && writef_retry /sys/class/kgsl/kgsl-3d0/idle_timer "$GPU_IDLE_TIMER" 2 0.06 || true
  [ -w /sys/class/kgsl/kgsl-3d0/force_no_nap ] && writef_retry /sys/class/kgsl/kgsl-3d0/force_no_nap "$GPU_FORCE_NO_NAP" 2 0.06 || true
  [ -w /sys/class/kgsl/kgsl-3d0/bus_split ] && [ -n "$GPU_BUS_SPLIT" ] && writef_retry /sys/class/kgsl/kgsl-3d0/bus_split "$GPU_BUS_SPLIT" 2 0.06 || true
  [ -w /sys/class/kgsl/kgsl-3d0/throttling ] && [ -n "$GPU_THROTTLING" ] && writef_retry /sys/class/kgsl/kgsl-3d0/throttling "$GPU_THROTTLING" 2 0.06 || true
  # GPU FREQ OWNERSHIP (single-owner, mirrors the CPU refactor): devfreq
  : # GPU freq caps intentionally not written here
}

asb_apply_vm() {
  asb_feature_enabled VM || return 0
  # Camera guard owns swappiness while a recording is in flight.
  #
  # service.sh already checks this and smart_dynamic_tune.sh does too, but the profile path did
  # not - so switching profile mid-recording wrote the profile's swappiness straight over the
  # guard's 10, and on release the guard restored a value that was captured before the switch.
  # Same bug the tuner had; this was the last writer still missing the check.
  [ -r /dev/.asb/camera_guard ] || sysctlw vm.swappiness "$VM_SWAPPINESS" || true
  sysctlw vm.dirty_expire_centisecs "$VM_DIRTY_EXPIRE" || true
  sysctlw vm.dirty_writeback_centisecs "$VM_DIRTY_WRITEBACK" || true
  sysctlw vm.vfs_cache_pressure "$VM_VFS" || true
  [ -e /proc/sys/vm/stat_interval ] && sysctlw vm.stat_interval "$VM_STAT_INTERVAL" || true
  [ -e /proc/sys/vm/page-cluster ] && writef_retry /proc/sys/vm/page-cluster "$VM_PAGE_CLUSTER" 2 0.06 || true
  # Smart screen-off: the tuner holds the sleep watermark and keeps the screen-on value in
  # wmark_restore. A re-apply now updates that saved value instead of undoing the sleep hold.
  if [ "${ASB_PROFILE:-}" = smart ] && [ -f "${ASB_WMARK_RESTORE:-/data/adb/asb/wmark_restore}" ]; then
    [ -n "$VM_WMARK" ] && echo "$VM_WMARK" > "${ASB_WMARK_RESTORE:-/data/adb/asb/wmark_restore}" 2>/dev/null
  else
    [ -e /proc/sys/vm/watermark_scale_factor ] && sysctlw vm.watermark_scale_factor "$VM_WMARK" || true
  fi
  [ -e /proc/sys/vm/min_free_kbytes ] && sysctlw vm.min_free_kbytes "$VM_MINFREE" || true
  asb_apply_io_vm
}

# Per-profile writeback, compaction, laptop_mode and block queue depth/readahead. One owner
# for boot (service.sh apply_vm / tune_io_queues) and for a manual switch, which used to keep
# the previous profile's values until the next boot. Part: vm, io, or both when empty.
asb_apply_io_vm() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  local _part="${1:-all}" _b
  if [ "$_part" != io ] && [ -e /proc/sys/vm/compaction_proactiveness ]; then
    case "$ASB_PROFILE" in
      performance) sysctlw vm.compaction_proactiveness 0 ;;
      battery)     sysctlw vm.compaction_proactiveness 20 ;;
      *)           sysctlw vm.compaction_proactiveness 10 ;;
    esac
  fi
  # Smart's tuner (smart_dynamic_tune.sh) owns writeback, laptop_mode and the queues and
  # re-runs at its first tick; it never sets compaction, so that stays above.
  [ "${ASB_PROFILE:-}" = smart ] && return 0
  if [ "$_part" != io ]; then
    if [ ! -f /dev/.asb/camera_guard ]; then
      if [ -e /proc/sys/vm/dirty_bytes ] && [ -e /proc/sys/vm/dirty_background_bytes ]; then
        sysctlw vm.dirty_ratio 0
        sysctlw vm.dirty_background_ratio 0
        case "$ASB_PROFILE" in
          performance)
            sysctlw vm.dirty_bytes 33554432
            sysctlw vm.dirty_background_bytes 8388608 ;;
          battery)
            sysctlw vm.dirty_bytes 134217728
            sysctlw vm.dirty_background_bytes 33554432 ;;
          *)
            sysctlw vm.dirty_bytes 67108864
            sysctlw vm.dirty_background_bytes 16777216 ;;
        esac
      else
        case "$ASB_PROFILE" in
          performance) sysctlw vm.dirty_ratio 5; sysctlw vm.dirty_background_ratio 2 ;;
          battery) sysctlw vm.dirty_ratio 40; sysctlw vm.dirty_background_ratio 10 ;;
          *) sysctlw vm.dirty_ratio 20; sysctlw vm.dirty_background_ratio 5 ;;
        esac
      fi
    fi
    # One writer, one value: battery's 5 (apply_kernel's value, which won at boot).
    if [ "$ASB_PROFILE" = "battery" ]; then
      [ -e /proc/sys/vm/laptop_mode ] && sysctlw vm.laptop_mode 5 || true
      [ -e /proc/sys/vm/block_dump ] && writef_retry /proc/sys/vm/block_dump 0 1 0 || true
    else
      [ -e /proc/sys/vm/laptop_mode ] && sysctlw vm.laptop_mode 0 || true
    fi
  fi
  [ "$_part" = vm ] && return 0
  for _b in "${ASB_SYS_BLOCK:-/sys/block}"/sd* "${ASB_SYS_BLOCK:-/sys/block}"/mmcblk* "${ASB_SYS_BLOCK:-/sys/block}"/dm-*; do
    [ -d "$_b/queue" ] || continue
    [ -r "$_b/queue/rotational" ] && [ "$(cat "$_b/queue/rotational" 2>/dev/null)" = "1" ] && continue
    case "$ASB_PROFILE" in
      performance)
        writef_retry "$_b/queue/read_ahead_kb" 512 1 0
        [ -w "$_b/queue/nr_requests" ] && writef_retry "$_b/queue/nr_requests" 256 1 0 || true ;;
      battery)
        writef_retry "$_b/queue/read_ahead_kb" 64 1 0
        [ -w "$_b/queue/nr_requests" ] && writef_retry "$_b/queue/nr_requests" 64 1 0 || true ;;
      *)
        writef_retry "$_b/queue/read_ahead_kb" 128 1 0
        [ -w "$_b/queue/nr_requests" ] && writef_retry "$_b/queue/nr_requests" 128 1 0 || true ;;
    esac
  done
  return 0
}

# EAS, conservative placement and region-2 suppression follow every profile switch, not only
# the boot pass (service.sh apply_kernel). Battery 1/1/1, performance 0/0/0, the rest 1/0/0.
asb_apply_kernel_sched() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  case "${ASB_PROFILE:-}" in ''|stock|none) return 0 ;; esac
  asb_feature_enabled KERNEL || return 0
  [ -f /dev/.asb/camera_guard ] && return 0
  local _eas=1 _cpl=0 _sr2=0
  case "$ASB_PROFILE" in
    battery) _cpl=1; _sr2=1 ;;
    performance) _eas=0 ;;
  esac
  [ -e /proc/sys/kernel/sched_energy_aware ] && sysctlw kernel.sched_energy_aware "$_eas" || true
  [ -e /proc/sys/walt/sched_conservative_pl ] && writef_retry /proc/sys/walt/sched_conservative_pl "$_cpl" 1 0 || true
  [ -e /proc/sys/walt/sched_suppress_region2_cpus ] && writef_retry /proc/sys/walt/sched_suppress_region2_cpus "$_sr2" 1 0 || true
  return 0
}

# network_stats_poll_interval per profile (service.sh apply_network_stats_poll calls this too).
asb_apply_netstats_poll() {
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  has settings || return 0
  asb_feature_enabled LOG || return 0
  local _eff_batt=0 _alpha
  if [ "$ASB_PROFILE" = "battery" ]; then
    _eff_batt=1
  elif [ "$ASB_PROFILE" = "smart" ]; then
    _alpha="$(grep -m1 '^smart_alpha_battery=' "${ASB_GOV_STATE:-/dev/.asb/state}" 2>/dev/null | sed 's/^smart_alpha_battery=//')"
    case "$_alpha" in
      ''|*[!0-9]*) : ;;                                  # no/!num reading -> leave default
      *) [ "$_alpha" -ge 800 ] 2>/dev/null && _eff_batt=1 ;;
    esac
  fi
  if [ "$_eff_batt" = "1" ]; then
    asb_settings_put global network_stats_poll_interval 7200000
  else
    asb_settings_put global network_stats_poll_interval 1800000
  fi
}

asb_apply_net() {
  asb_feature_enabled NET || return 0
  sysctlw net.ipv4.tcp_rmem "$NET_TCP_RMEM" || true
  sysctlw net.ipv4.tcp_wmem "$NET_TCP_WMEM" || true
  [ -e /proc/sys/net/ipv6/tcp_rmem ] && sysctlw net.ipv6.tcp_rmem "$NET_TCP_RMEM" || true
  [ -e /proc/sys/net/ipv6/tcp_wmem ] && sysctlw net.ipv6.tcp_wmem "$NET_TCP_WMEM" || true
  sysctlw net.core.rmem_max "$NET_RMEM_MAX" || true
  sysctlw net.core.wmem_max "$NET_WMEM_MAX" || true
  sysctlw net.core.optmem_max "$NET_OPTMEM_MAX" || true
  sysctlw net.core.netdev_max_backlog "$NET_BACKLOG" || true
  sysctlw net.core.netdev_budget "$NET_BUDGET" || true
  sysctlw net.core.netdev_budget_usecs "$NET_BUDGET_USECS" || true
  sysctlw net.core.dev_weight "$NET_DEV_WEIGHT" || true
  sysctlw net.ipv4.tcp_fastopen "$NET_TCP_FASTOPEN" || true
  [ -e /proc/sys/net/ipv4/tcp_notsent_lowat ] && sysctlw net.ipv4.tcp_notsent_lowat "$NET_TCP_NOTSENT" || true
  # LPM night/save/fast own the keepalive until their next transition (normal writes ours).
  _lpm=""; IFS='|' read -r _lpm _x 2>/dev/null < "${ASB_LPM_MODE_FILE:-/dev/.asb/lpm_mode}"
  case "$_lpm" in
    night|save|fast) : ;;
    *) sysctlw net.ipv4.tcp_keepalive_time "$NET_TCP_KEEPIDLE" || true ;;
  esac
  sysctlw net.ipv4.tcp_fin_timeout "$NET_TCP_FIN" || true
  # tcp_mtu_probing is absent too: runtime/asb_net_mtu.sh is its only writer. A profile value here
  # undid the user's "on" on Battery, and elsewhere it stood under a card set to Stock and was then
  # recorded as the device's own value.
  [ -n "$NET_UDP_MEM" ] && [ -e /proc/sys/net/ipv4/udp_mem ] && sysctlw net.ipv4.udp_mem "$NET_UDP_MEM" || true
  # buildfix28: DNS Happy Eyeballs priority is owned by the ROM. The vendor-private
  # cloud_dns_happy_eyeballs_priority_enabled key is absent or rejected on supported
  # ColorOS builds; do not keep writing it on every profile apply.
  # qdisc is deliberately absent here. runtime/asb_net_apply.sh is its sole owner:
  # it resolves a full tc, checks noqueue/support, applies cooldown and verifies read-back.
  # apply_profile.sh invokes that owner after the profile pass; a second raw writer here
  # could overwrite its decision and made diagnostics disagree with the live interface.
}

# OEM-owned settings need a baseline that is captured ONCE, before ASB has ever touched them,
# and never re-captured.
asb_oem_baseline_save() {
  _ob_log="/data/adb/asb/oem_restore.log"
  mkdir -p /data/adb/asb 2>/dev/null || true
  [ -f "$_ob_log" ] || true > "$_ob_log" 2>/dev/null
  grep -q "^$1|" "$_ob_log" 2>/dev/null && return 0
  echo "$1|$(settings get global "$1" 2>/dev/null)" >> "$_ob_log" 2>/dev/null || true
}

# Turn RAM expansion off the way OxygenOS itself records it.
#
# OOS tracks this toggle in THREE keys, not two: ram_expand_size, ram_expand_size_list and
# ram_expand_switch_state.
# Reported from the field on a OnePlus 13: "after every uninstall the RAM expansion slider
# turns itself on and the phone heats up".
asb_ram_expand_apply() {
  has settings || return 0
  for _rk in ram_expand_size ram_expand_size_list ram_expand_switch_state; do
    asb_oem_baseline_save "$_rk"
  done
  if [ "$1" = "0" ]; then
    asb_settings_put global ram_expand_size 0
    asb_settings_put global ram_expand_size_list 0
    asb_settings_put global ram_expand_switch_state 0
  else
    asb_settings_put global ram_expand_switch_state 1
    asb_settings_put global ram_expand_size "$1"
  fi
}

_asb_ux_uptime_s() {
  _u="$(cut -d. -f1 /proc/uptime 2>/dev/null)"
  case "$_u" in ''|*[!0-9]*) echo 0 ;; *) echo "$_u" ;; esac
}
asb_apply_ux() {
  asb_feature_enabled FPS || asb_feature_enabled VM || return 0
  has settings || return 0
  local _anim_changed=0
  local _ux_base="$MODDIR/config/ux_baseline.conf"

  # Load the WebUI-controlled UX_MANAGE_* flags from governor.conf. These are
  _ux_conf="$MODDIR/config/governor.conf"
  if [ -r "$_ux_conf" ]; then
    # UX_MANAGE_ANIM_SCALE was dropped here in V60: its WebUI card was removed and the
    # animation block below is gated on UX_MANAGE_TIMEOUTS, which owns both the scales and the
    # touch timeouts.
    for _uxk in UX_MANAGE_TIMEOUTS UX_MANAGE_OEM_TOGGLES \
                UX_ANIM_FORCE_RESTART; do
      _uxv="$(grep -E "^[[:space:]]*${_uxk}=" "$_ux_conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
      case "$_uxv" in
        1|on)  eval "$_uxk=1" ;;
        0|off) eval "$_uxk=0" ;;
        # absent or unexpected → leave whatever is already set (default 0 via :-)
      esac
    done
    # Also read the OEM-toggle TARGET values (what to actually write when the user
    for _uxk in UX_RAM_EXPAND UX_ADAPTIVE_BAT UX_LOW_HEAT; do
      _uxv="$(grep -E "^[[:space:]]*${_uxk}=" "$_ux_conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
      case "$_uxv" in
        ''|*[!0-9]*) : ;;            # absent/non-numeric → leave unset
        *) eval "$_uxk=$_uxv" ;;
      esac
    done
  fi
  # When the user turns ON "Manage OEM Toggles" without having picked explicit
  if [ "${UX_MANAGE_OEM_TOGGLES:-0}" = "1" ] && [ -z "$UX_RAM_EXPAND" ]; then
    UX_RAM_EXPAND=0
  fi

  # ANIMATION SCALES — manage OR restore.
  local _ux_dd="${ASB_DATA_DIR:-/data/adb/asb}"
  local _ux_written="$_ux_dd/ux_anim_written"
  local _ux_legacy="$_ux_dd/ux_anim_legacy_checked"
  local _ux_speed _ux_speed_set=0 _cur_anim _mine _restore
  _ux_speed="$(grep -E '^[[:space:]]*anim_speed=' "$_ux_conf" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
  case "$_ux_speed" in ''|-1|profile) _ux_speed_set=0 ;; *) _ux_speed_set=1 ;; esac
  if [ "$_ux_speed_set" = "1" ]; then
    [ -r "$MODDIR/runtime/asb_anim_apply.sh" ] && \
      MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_anim_apply.sh" --if-changed >/dev/null 2>&1
  elif [ -n "$UX_ANIM_SCALE" ] && [ "${UX_MANAGE_TIMEOUTS:-0}" = "1" ]; then
    if [ ! -f "$_ux_base" ]; then
      mkdir -p "$MODDIR/config" 2>/dev/null
      {
        echo "BASE_WIN_ANIM=$(settings get global window_animation_scale 2>/dev/null)"
        echo "BASE_TRANS_ANIM=$(settings get global transition_animation_scale 2>/dev/null)"
        echo "BASE_DUR_ANIM=$(settings get global animator_duration_scale 2>/dev/null)"
        echo "BASE_LONG_PRESS=$(settings get secure long_press_timeout 2>/dev/null)"
        echo "BASE_MULTI_PRESS=$(settings get secure multi_press_timeout 2>/dev/null)"
      } > "$_ux_base" 2>/dev/null
    fi
    _cur_anim="$(settings get global window_animation_scale 2>/dev/null)"
    if [ "$_cur_anim" != "$UX_ANIM_SCALE" ]; then
      asb_settings_put global animator_duration_scale "$UX_ANIM_SCALE"
      asb_settings_put global transition_animation_scale "$UX_ANIM_SCALE"
      asb_settings_put global window_animation_scale "$UX_ANIM_SCALE"
      _anim_changed=1
    fi
    mkdir -p "$_ux_dd" 2>/dev/null
    printf '%s\n' "$UX_ANIM_SCALE" > "$_ux_written" 2>/dev/null
  elif [ -f "$_ux_base" ]; then
    . "$_ux_base" 2>/dev/null
    case "$BASE_WIN_ANIM" in ''|null) BASE_WIN_ANIM=1 ;; esac
    case "$BASE_TRANS_ANIM" in ''|null) BASE_TRANS_ANIM=1 ;; esac
    case "$BASE_DUR_ANIM" in ''|null) BASE_DUR_ANIM=1 ;; esac
    case "$BASE_WIN_ANIM" in
      0.8|0.80|0.9|0.90) BASE_WIN_ANIM=1.0; BASE_TRANS_ANIM=1.0; BASE_DUR_ANIM=1.0 ;;
    esac
    _cur_anim="$(settings get global window_animation_scale 2>/dev/null)"
    _mine="$(cat "$_ux_written" 2>/dev/null)"
    _restore=0
    if [ -n "$_mine" ]; then
      [ "$_cur_anim" = "$_mine" ] && _restore=1
    else
      case "$_cur_anim" in 0.8|0.80|0.9|0.90) _restore=1 ;; esac
    fi
    if [ "$_restore" = "1" ] && [ "$_cur_anim" != "$BASE_WIN_ANIM" ]; then
      asb_settings_put global animator_duration_scale "$BASE_DUR_ANIM"
      asb_settings_put global transition_animation_scale "$BASE_TRANS_ANIM"
      asb_settings_put global window_animation_scale "$BASE_WIN_ANIM"
      _anim_changed=1
    fi
    rm -f "$_ux_written" 2>/dev/null
  elif [ ! -f "$_ux_legacy" ]; then
    _cur_anim="$(settings get global window_animation_scale 2>/dev/null)"
    case "$_cur_anim" in
      0.8|0.80|0.9|0.90)
        asb_settings_put global animator_duration_scale 1.0
        asb_settings_put global transition_animation_scale 1.0
        asb_settings_put global window_animation_scale 1.0
        _anim_changed=1
        ;;
    esac
    mkdir -p "$_ux_dd" 2>/dev/null
    true > "$_ux_legacy" 2>/dev/null
  fi
  # Plan I1: a per-scale override is written on top of whatever the branch above chose, and a
  # scale an override owned goes back to its baseline once its override is off again.
  if [ "$_ux_speed_set" != "1" ] && [ -r "$MODDIR/runtime/asb_anim_apply.sh" ] && \
     { grep -qE '^[[:space:]]*anim_(window|transition|animator)=[0-8]' "$_ux_conf" 2>/dev/null || \
       [ -s "$_ux_dd/anim_split_owned" ]; }; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_anim_apply.sh" --if-changed >/dev/null 2>&1
  fi

  # TOUCH TIMEOUTS — manage OR restore once.
  if [ "${UX_MANAGE_TIMEOUTS:-0}" = "1" ]; then
    [ -n "$UX_LONG_PRESS" ] && asb_settings_put secure long_press_timeout "$UX_LONG_PRESS"
    [ -n "$UX_MULTI_PRESS" ] && asb_settings_put secure multi_press_timeout "$UX_MULTI_PRESS"
  elif [ -f "$_ux_base" ]; then
    . "$_ux_base" 2>/dev/null
    [ -n "$BASE_LONG_PRESS" ] && [ "$BASE_LONG_PRESS" != "null" ] && \
      asb_settings_put secure long_press_timeout "$BASE_LONG_PRESS"
    [ -n "$BASE_MULTI_PRESS" ] && [ "$BASE_MULTI_PRESS" != "null" ] && \
      asb_settings_put secure multi_press_timeout "$BASE_MULTI_PRESS"
    rm -f "$_ux_base" 2>/dev/null
  fi

  # OEM-owned settings (RAM expansion, adaptive battery, low-heat). These are
  if [ "${UX_MANAGE_OEM_TOGGLES:-0}" = "1" ]; then
    [ -n "$UX_ADAPTIVE_BAT" ] && asb_settings_put global adaptive_battery_management_enabled "$UX_ADAPTIVE_BAT"
    if [ -n "$UX_RAM_EXPAND" ]; then
      # Record what OOS currently has BEFORE we touch it, so a field report can
      if has settings; then
        _re_before=$(settings get global ram_expand_size 2>/dev/null)
        # Only log a real change. This fired on every profile apply and every boot,
        # writing "before=0 want=0" - a no-op - over and over: 147 lines on a device
        # that had been up for a few hours, none of which said anything.
        if [ "$_re_before" != "$UX_RAM_EXPAND" ]; then
          mkdir -p /data/adb/asb 2>/dev/null || true
          echo "$(date '+%F %T') apply ram_expand: before=${_re_before} want=${UX_RAM_EXPAND}" >> /data/adb/asb/ram_expand.log 2>/dev/null || true
        fi
      fi
      asb_ram_expand_apply "$UX_RAM_EXPAND"
    fi
    # L12: a One UI key; on ColorOS/OxygenOS it only left a dead entry in Settings.
    [ -n "$UX_LOW_HEAT" ] && [ -n "$(getprop ro.build.version.oneui 2>/dev/null)" ] && asb_settings_put global sem_low_heat_mode "$UX_LOW_HEAT"
  fi
  # Do not modify google_core_control here. Its meaning is ROM/OEM-specific and
  # ASB has no explicit opt-in, baseline or restore contract for this setting.

  # Blur is a user-owned display preference.  On ColorOS/OxygenOS a late WindowManager
  # reconfiguration can make the OEM re-resolve display scale/density during boot.  Therefore
  # the default `disable_blur=0` is true stock/no-touch: only an explicit "disable blur" choice
  # may write the WindowManager setting.  The WebUI helper still restores blur once when a user
  # deliberately changes the card back to stock.
  _blur_want="$(grep -E '^[[:space:]]*disable_blur=' "$_ux_conf" 2>/dev/null \
                | head -1 | sed 's/.*=//' | tr -d ' \r')"
  # V67-test14: only when the setting is not there yet. This ran `wm disable-blur true` on every
  # boot and four times on a profile switch; asb_blur_apply.sh was guarded against exactly that
  # (the late WindowManager transaction makes ColorOS/OxygenOS re-resolve the display scale: an
  # Ace 5 lost its screen-scale choice at every reboot) and this copy of the write was not. The
  # setting persists by itself and the framework reads it as it starts.
  case "$_blur_want" in
    1) if [ "$(settings get global disable_window_blurs 2>/dev/null | tr -d ' \r')" != "1" ]; then
         asb_settings_put global disable_window_blurs 1
         [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && [ "$(_asb_ux_uptime_s)" -ge 180 ] && { wm disable-blur true >/dev/null 2>&1 || true; }
       fi ;;
    0) : ;;  # stock mode does not touch WindowManager or display configuration
  esac

  # Never broadcast a configuration change while the screen is on.
  #
  # CONFIGURATION_CHANGED makes every process holding a Configuration re-read it, and
  # SystemUI responds by rebuilding its views. Done while the user is looking at the
  # screen that is a visible hitch at best; if it lands during another reconfiguration -
  # a rotation, a theme switch, an app resuming - SystemUI can lose the race and restart.
  # A user reported exactly that, and nothing in the module restarts SystemUI directly,
  # so a broadcast we send at a bad moment is the plausible mechanism.
  #
  # Animation scales are read at process start, so the broadcast only matters for the
  # next thing that reads them, not for anything on screen now. Deferring it to screen-off
  # costs the user nothing and takes the module out of the risky window entirely.
  if [ "$_anim_changed" = "1" ]; then
    _scr_on=1
    case "$(dumpsys deviceidle get screen 2>/dev/null)" in
      false|Asleep) _scr_on=0 ;;
    esac
    if [ "$_scr_on" = "0" ]; then
      am broadcast -a android.intent.action.CONFIGURATION_CHANGED >/dev/null 2>&1 || true
    else
      # Leave a marker; the screen-off pass picks it up rather than dropping the change.
      mkdir -p /data/adb/asb 2>/dev/null
      true > /data/adb/asb/anim_broadcast_pending 2>/dev/null || true
    fi
  fi
  # SystemUI caches the animation scales at process start, so a restart is only meaningful when
  # a scale was actually rewritten this run - restarting it on every boot regardless would be a
  # visible hitch for nothing.
  # Never on an AUTOMATIC profile change.
  #
  # Killing SystemUI blanks the screen for a couple of seconds, drops the user at the lock
  # screen and tears down every overlay another module has drawn into the status bar.
  #
  # Auto-battery switches profiles at 20% on its own, and the profiles carry different
  # animation scales (balanced 0.9, battery 1.0), so _anim_changed was set and the kill fired.
  # Reported from the field as "at 19% the screen goes black for a moment, comes back on the
  # lock screen, and my status-bar icon module resets" - which reads exactly like a SystemUI
  # crash and is in fact us.
  #
  # The scales are written either way; SystemUI simply picks them up when it is next restarted
  # for its own reasons.
  #
  # PROFILE_FLAG is "user" for a tap in the WebUI, "auto" for an automatic switch, and UNSET
  # when service.sh re-applies the profile at boot.
  # The result: roughly a minute into startup the reinforce pass found the animation scales
  # still at their pre-boot values, set _anim_changed, and killed SystemUI.
  #
  # Requiring the word "user" makes both silent cases - boot and auto-switch - fall through.
  # SystemUI is never restarted from a profile switch.
  #
  # The restart existed so a changed animation scale took effect at once.
  # What the restart DID do was blank the screen for a couple of seconds, drop the user at the
  # lock screen, and tear down every overlay another module had drawn into the status bar -
  # reported by two users, once as a suspected SystemUI crash.
  #
  # Gating it on "the user asked for this switch" was the previous compromise and it was
  # still wrong: someone who taps Performance is asking for a power profile, not for their
  # status bar to be rebuilt. The scales are written either way, which is the whole job.
  :
}

asb_apply_wifi() {
  asb_feature_enabled WIFI || return 0
  [ -e /sys/class/net/wlan0/tx_queue_len ] && writef_retry /sys/class/net/wlan0/tx_queue_len "$WIFI_TXQLEN" 2 0.06 || true
  ip link set wlan0 txqueuelen "$WIFI_TXQLEN" >/dev/null 2>&1 || true
  has iw && [ -n "$WIFI_COUNTRY" ] && iw reg set "$WIFI_COUNTRY" >/dev/null 2>&1 || true
  # V67-test14: a profile that forces the Wi-Fi power save notes what was there before, and the
  # next profile that leaves it alone ("auto": Smart, Balanced, Stock) puts that back. Performance
  # wrote "off" and nothing ever undid it: after one visit to Performance the radio stayed awake
  # between beacons on every other profile until Wi-Fi reconnected or the phone rebooted.
  _wpf="${ASB_DATA_DIR:-/data/adb/asb}/wifipm_profile"
  _wpn="${ASB_WLAN_PM_NODE:-/sys/module/wlan/parameters/wlan_pm}"
  case "$WIFI_PM_MODE" in
    off|on)
      if [ ! -s "$_wpf" ]; then
        _wp_iw=""; has iw && _wp_iw="$(iw dev wlan0 get power_save 2>/dev/null | grep -oE 'on|off' | head -n 1)"
        _wp_pm=""; [ -r "$_wpn" ] && _wp_pm="$(tr -d ' \r\n' < "$_wpn" 2>/dev/null)"
        case "$_wp_pm" in 0|1) : ;; *) _wp_pm="" ;; esac
        [ -n "$_wp_iw$_wp_pm" ] && printf '%s|%s\n' "$_wp_iw" "$_wp_pm" > "$_wpf" 2>/dev/null
      fi ;;
  esac
  case "$WIFI_PM_MODE" in
    off) has iw && iw dev wlan0 set power_save off >/dev/null 2>&1 || true; [ -e "$_wpn" ] && writef_retry "$_wpn" 0 2 0.06 || true ;;
    on)  has iw && iw dev wlan0 set power_save on  >/dev/null 2>&1 || true; [ -e "$_wpn" ] && writef_retry "$_wpn" 1 2 0.06 || true ;;
    auto)
      if [ -s "$_wpf" ]; then
        IFS='|' read -r _wp_iw _wp_pm < "$_wpf" 2>/dev/null || true
        case "$_wp_iw" in on|off) has iw && iw dev wlan0 set power_save "$_wp_iw" >/dev/null 2>&1 || true ;; esac
        case "$_wp_pm" in 0|1) [ -e "$_wpn" ] && writef_retry "$_wpn" "$_wp_pm" 2 0.06 || true ;; esac
        rm -f "$_wpf" 2>/dev/null
      fi ;;
  esac
  return 0
}

asb_load_profile() {
  ASB_STOCK_PROFILE=0
  if [ -r "$MODDIR/current_profile" ]; then
    _cp="$(cat "$MODDIR/current_profile" 2>/dev/null)"
    [ -n "$_cp" ] && PROFILE="$_cp"
  fi
  # "not selected" has to be handled BEFORE the catch-all, or it never is.
  #
  # The *) arm rewrote PROFILE to balanced for anything unrecognised, and none/empty are
  # unrecognised - so the none check further down could never fire and a fresh install
  # applied the balanced rails anyway. Same shape as the module card saying "Balanced"
  # while the app said "not selected": a catch-all swallowing a case that has meaning.
  case "$PROFILE" in
    stock)
      ASB_PROFILE=stock
      ASB_STOCK_PROFILE=1
      command -v asb_stock_enter >/dev/null 2>&1 && asb_stock_enter
      command -v asb_log >/dev/null 2>&1 && asb_log 'stock profile - immediate ASB profile baseline restore requested; native policy stopped'
      return 0
      ;;
    battery|balanced|performance) : ;;
    smart)
      _SHELL_BOOT_PROFILE=balanced
      ;;
    ''|none) PROFILE=none ;;
    *) PROFILE=balanced ;;
  esac
  _SHELL_BOOT_PROFILE="${_SHELL_BOOT_PROFILE:-$PROFILE}"
  # No profile chosen: apply nothing and say so.
  #
  # A fresh install leaves current_profile absent on purpose. Falling through to a
  # profile file here would write that profile's rails anyway, which is how "installed
  # clean, Balanced was already active" happened - the label said one thing and the CPU
  # caps said another.
  case "$_SHELL_BOOT_PROFILE" in
    ''|none)
      asb_log "no profile selected - leaving CPU, GPU and VM at their stock values"
      return 0 ;;
  esac
  # Remember what was actually REQUESTED before sourcing a profile file, because every
  # profiles/*.sh opens with PROFILE="<its own name>" and would otherwise rewrite it - on smart
  # that turns the request into "balanced" before anyone can read it.
  _ASB_REQUESTED="$PROFILE"
  # Per-device frequencies, before the profile reads its defaults.
  #
  # The profiles hold OnePlus 15 numbers - CPU_CAP_LITTLE=1190400 and friends - and every
  # one of them is written as "${BALANCED_CPU_CAP_LITTLE:-1190400}", i.e. an environment
  # override wins. asb_synthesize_bounds.sh already writes exactly those variable names to
  # device_bounds.env, scaled to this device's real hardware and snapped to frequencies it
  # actually has. Nothing was sourcing it: the governor read the file for its own internal
  # bounds while the shell path, which is what writes scaling_max_freq, carried on with
  # the reference numbers.
  #
  # That is why a OnePlus 13 asked its policy0 for 1190400 all day and sat at 2227200 -
  # the cap was for a cluster layout the device does not have. On OP15 policy0 is the
  # little cluster; on OP13 and Ace 5 it covers cpu0-5, so a cap that fails to hold costs
  # six cores rather than two, which is the heat those users reported and the reason OP15
  # and Ace 6 owners saw nothing wrong.
  if [ "$(grep -E '^[[:space:]]*device_bounds_override=' "$MODDIR/config/governor.conf" 2>/dev/null \
          | head -1 | sed 's/.*=//' | tr -d ' \r')" = "1" ]; then
    # Schema, current build fingerprint and the measured 2/3/4-policy signature must all
    # match before any value reaches a profile. The helper assigns an explicit allow-list:
    # device_bounds.env is data, never shell code, and stale files remain untouched for diag.
    if command -v asb_device_bounds_import >/dev/null 2>&1; then
      asb_device_bounds_import /data/adb/asb/device_bounds.env || \
        asb_log "device_bounds: shell import ${ASB_BOUNDS_STATUS:-skipped}/${ASB_BOUNDS_REASON:-unknown}; compiled profile defaults in force"
    else
      asb_log "device_bounds: shell validator unavailable; compiled profile defaults in force"
    fi
  fi
  if [ -f "$MODDIR/profiles/$_SHELL_BOOT_PROFILE.sh" ]; then
    . "$MODDIR/profiles/$_SHELL_BOOT_PROFILE.sh"
  else
    _SHELL_BOOT_PROFILE=balanced
    . "$MODDIR/profiles/balanced.sh"
  fi
  PROFILE="$_ASB_REQUESTED"
  unset _SHELL_BOOT_PROFILE
  # ASB_PROFILE is what service.sh branches on - 21 case/if sites covering doze constants, WiFi
  # DTIM, sched_energy_aware, lpm_prediction, page-cluster and TCP pacing.
  # This function overrides the one in asb_utils.sh (sourced first, so this one wins) and used
  # to set only PROFILE, leaving ASB_PROFILE empty forever: every one of those 21 sites fell
  # through to its "*)" balanced branch, so the Battery profile never applied its deepest power
  # savings and Performance never applied its loosest ones.
  #
  # It carries the REQUESTED profile, including "smart" - not _SHELL_BOOT_PROFILE.
  # The shell layer loads balanced.sh for smart because the native governor owns the
  # frequencies, but a branch asking "is this battery?" must not be told "balanced" when the
  # user picked smart.
  ASB_PROFILE="$_ASB_REQUESTED"
  unset _ASB_REQUESTED
  # Populate the _P_* mapped variables that service.sh's apply_* helpers read.
  command -v asb_map_profile_vars >/dev/null 2>&1 && asb_map_profile_vars
}

asb_apply_profile_once() {
  asb_load_profile
  [ "${ASB_STOCK_PROFILE:-0}" = "1" ] && return 0
  # Mark exactly this profile transaction as baseline-owned. The setting/path wrappers record
  # the pre-ASB value only once; independent WebUI actions (notably manual audio) never set it.
  ASB_PROFILE_BASELINE_CAPTURE=1
  export ASB_PROFILE_BASELINE_CAPTURE
  asb_cpu_cluster_init
  asb_update_desc
  asb_apply_walt
  asb_apply_kernel_sched
  asb_apply_cpu
  asb_apply_gpu
  asb_apply_vm
  asb_apply_net
  asb_apply_wifi
  asb_apply_ux
  unset ASB_PROFILE_BASELINE_CAPTURE
}
