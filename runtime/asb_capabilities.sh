#!/system/bin/sh
# asb_capabilities.sh — on-demand, read-only hardware capability manifest.
#
# Do not assume a node is usable simply because it exists. This probe records
# the nodes ASB can see; policy writers and diagnostics can use it to explain
# why a device-specific feature is unavailable. It runs once on demand/boot,
# not in the governor tick.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
STATE="${ASB_CAP_STATE:-/data/adb/asb}"
OUT="${ASB_CAP_MANIFEST:-$STATE/capabilities.env}"

_die() { echo "asb_capabilities: $*" >&2; exit 1; }
_num_or_zero() { case "$1" in ''|*[!0-9-]*) echo 0 ;; *) echo "$1" ;; esac; }

# A modem is declared by a telephony feature file; Wi-Fi-only tablets (OnePlus Pad, OPPO Pad,
# Pixel Tablet) ship none. Readable from post-fs-data, unlike pm.
# ColorOS / OxygenOS / realme UI: their own Settings keys and packages exist only there.
_oplus() {
  [ -n "$(getprop ro.build.version.oplusrom 2>/dev/null)" ] && { echo 1; return; }
  case "$(getprop ro.product.manufacturer 2>/dev/null | tr 'A-Z' 'a-z')" in oneplus*|oppo*|realme*) echo 1 ;; *) echo 0 ;; esac
}

_telephony() {
  case "$(getprop ro.radio.noril 2>/dev/null)" in yes|true|1) echo 0; return ;; esac
  for _t in vendor odm system product system_ext my_product; do
    for _f in "${ASB_CAP_ROOT:-}/$_t/etc/permissions"/android.hardware.telephony*.xml; do [ -f "$_f" ] && { echo 1; return; }; done
  done
  echo 0
}

_probe() {
  mkdir -p "$STATE" 2>/dev/null || _die "cannot create state directory"
  _tmp="$OUT.tmp.$$"
  _now="$(date +%s 2>/dev/null || echo 0)"
  _policies=0; _opp_complete=1; _cpu_nodes=0
  _min_freq=0; _max_freq=0
  for _p in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$_p" ] || continue
    _policies=$((_policies + 1))
    [ -r "$_p/scaling_max_freq" ] && _cpu_nodes=$((_cpu_nodes + 1))
    _avail="$(tr ' ' '\n' < "$_p/scaling_available_frequencies" 2>/dev/null | awk 'NF && $1 ~ /^[0-9]+$/ {print}' | sort -n)"
    [ -n "$_avail" ] || _opp_complete=0
    _lo="$(printf '%s\n' "$_avail" | head -1)"; _hi="$(printf '%s\n' "$_avail" | tail -1)"
    case "$_lo" in ''|*[!0-9]*) ;; *) [ "$_min_freq" -eq 0 ] || [ "$_lo" -lt "$_min_freq" ] && _min_freq="$_lo" ;; esac
    case "$_hi" in ''|*[!0-9]*) ;; *) [ "$_hi" -gt "$_max_freq" ] && _max_freq="$_hi" ;; esac
  done

  _cg_v1=0; [ -d /dev/cpuctl ] || [ -d /dev/cpuset ] && _cg_v1=1
  _cg_v2=0; [ -r /sys/fs/cgroup/cgroup.controllers ] && _cg_v2=1
  _uclamp=0; [ -e /dev/cpuctl/top-app/cpu.uclamp.max ] || [ -e /sys/fs/cgroup/top-app/cpu.uclamp.max ] && _uclamp=1
  _thermal=0; _thermal_headroom=0
  for _h in /sys/class/thermal/thermal_zone*/temp; do
    [ -r "$_h" ] && { _thermal=1; break; }
  done
  grep -Eq '"headroom_valid"[[:space:]]*:[[:space:]]*1[[:space:]]*[,}]' /dev/.asb/status 2>/dev/null && _thermal_headroom=1
  _battery_current=0
  for _b in /sys/class/power_supply/battery/current_now /sys/class/power_supply/battery/current_avg /sys/class/power_supply/battery/constant_charge_current; do [ -r "$_b" ] && { _battery_current=1; break; }; done
  _gpu=0
  # Probe only graphics-named devfreq directories. Generic devfreq also exposes memory/ISP/NPU
  # nodes, which must never be treated as a GPU capability merely because they have max_freq.
  for _g in /sys/class/kgsl/kgsl-3d0/devfreq/max_freq \
            /sys/class/devfreq/*gpu*/max_freq /sys/class/devfreq/*mali*/max_freq \
            /sys/class/devfreq/*powervr*/max_freq /sys/class/devfreq/*xclipse*/max_freq \
            /sys/class/devfreq/*adreno*/max_freq /sys/class/devfreq/*kgsl*/max_freq; do
    [ -e "$_g" ] && { _gpu=1; break; }
  done
  _camera=0; [ -d /dev/cpuset/foreground ] || [ -d /sys/fs/cgroup/foreground ] && _camera=1
  
  # Memory cgroups: BG_TRIM is built on them and silently does nothing without them.
  #
  # A CPH2769 diag reports "no memcg path (BG_TRIM limited)" while the WebUI still shows the
  # tweak Enabled. Its owner sees no change and concludes the module does not work - fairly,
  # since the switch says it is on. Recording the capability lets the UI say "unavailable on
  # this device" instead of promising what the hardware cannot do.
  # What the writer (service.sh asb_bg_trim_apply_memcg) can reach: per-app v2 groups at the
  # root or, on Android 15+, under apps/. v1 directories alone give it nothing to write.
  # This runs from post-fs-data, before zygote creates uid_*; init has already enabled the
  # controller for child groups, so subtree_control is the boot-time answer.
  _memcg=0
  for _m in /sys/fs/cgroup/cgroup.subtree_control /sys/fs/cgroup/apps/cgroup.subtree_control; do
    grep -qw memory "$_m" 2>/dev/null && { _memcg=1; break; }
  done
  for _m in /sys/fs/cgroup/uid_*/memory.low /sys/fs/cgroup/apps/uid_*/memory.low; do
    [ -e "$_m" ] && { _memcg=1; break; }
  done
  # msm_performance is how the governor registers its caps; without it cap ownership can
  # never read as ours - a fortnight of misdiagnosis on its own.
  _perfnode=0
  [ -r /sys/kernel/msm_performance/parameters/cpu_max_freq ] && _perfnode=1
  # The DSP effect needs its library present; several models ship without it.
  # Which audio config the platform actually reads.
  #
  # ColorOS ships several SKU trees in one image - a captured Ace 5 has sku_pineapple,
  # sku_cliffs and their _qssi variants side by side - and the framework loads exactly one,
  # chosen by ro.board.platform. ASB's audio paths list has no SKU component at all, so on
  # such a device it would find and patch a file the system never reads: the effect gets
  # registered in one config while audioserver loads another, which is the shape of failure
  # that takes audioserver down and SystemUI and the camera with it.
  #
  # Nothing here patches anything. It records which tree is live so the audio code has a
  # correct target the day DSP support reaches this platform, and so a diag can show it.
  _audio_sku=""
  _plat="$(getprop ro.board.platform 2>/dev/null)"
  case "$_plat" in ''|*[!a-z0-9_]*) _plat="" ;; esac
  if [ -n "$_plat" ]; then
    for _c in "/vendor/etc/audio/sku_${_plat}" "/odm/etc/audio/sku_${_plat}" \
              "/vendor/etc/audio/sku_${_plat}_qssi"; do
      [ -d "$_c" ] && { _audio_sku="$_c"; break; }
    done
  fi
  _dsp=0
  # Look for the library ASB installs, in every place the installer puts it.
  #
  # The first version checked three soundfx directories and asked only whether the directory
  # existed. Both halves were wrong: the installer also writes /system/vendor/lib*/soundfx
  # and /odm/lib/soundfx, and a soundfx directory exists on plenty of devices that have no
  # ASB effect in it. On a CPH2769 with a working, audible DSP the probe reported
  # dsp_soundfx=0, and the WebUI then greyed out all four DSP tweaks as "unavailable on this
  # device" - telling the user a feature they can hear is not supported.
  #
  # Test for the file, not the folder, and cover every install path.
  for _d in /vendor/lib64/soundfx /vendor/lib/soundfx \
            /system/vendor/lib64/soundfx /system/vendor/lib/soundfx \
            /system/lib64/soundfx /system/lib/soundfx \
            /odm/lib64/soundfx /odm/lib/soundfx \
            "$MODDIR/system/vendor/lib64/soundfx" "$MODDIR/system/vendor/lib/soundfx"; do
    # The module's own staged copy counts too: the probe runs in post-fs-data, before the
    # root manager has mounted the overlay, so the live path is still empty at that moment
    # (OP15 capabilities.env: dsp_soundfx=0 on a phone with the effect attached and audible).
    for _l in "$_d"/lib*asbdsp*.so; do
      [ -f "$_l" ] && { _dsp=1; break 2; }
    done
  done

  {
    echo "schema=1"
    echo "generated_at=$_now"
    echo "cpu_policy_count=$_policies"
    echo "cpu_scaling_nodes=$_cpu_nodes"
    echo "cpu_opp_complete=$_opp_complete"
    echo "cpu_min_freq=$_min_freq"
    echo "cpu_max_freq=$_max_freq"
    echo "cgroup_v1=$_cg_v1"
    echo "cgroup_v2=$_cg_v2"
    echo "uclamp=$_uclamp"
    echo "thermal_sensors=$_thermal"
    echo "thermal_headroom_source=$_thermal_headroom"
    echo "battery_current=$_battery_current"
    echo "gpu_devfreq=$_gpu"
    echo "camera_cpuset=$_camera"
    echo "memcg=$_memcg"
    echo "msm_performance=$_perfnode"
    echo "dsp_soundfx=$_dsp"
    echo "audio_sku_dir=${_audio_sku:-none}"
    echo "board_platform=${_plat:-unknown}"
    echo "telephony=$(_telephony)"
    case "$(getprop ro.build.characteristics 2>/dev/null)" in *tablet*) echo "form_factor=tablet" ;; *) echo "form_factor=phone" ;; esac
    if [ "$(_oplus)" = 1 ]; then echo "rom_family=oplus"
    else case "$(getprop ro.product.manufacturer 2>/dev/null | tr 'A-Z' 'a-z')" in google) echo "rom_family=pixel" ;; *) echo "rom_family=other" ;; esac; fi
  } > "$_tmp" || { rm -f "$_tmp"; _die "cannot write manifest"; }
  chmod 0644 "$_tmp" 2>/dev/null || true
  mv -f "$_tmp" "$OUT" || _die "cannot replace manifest"
  cat "$OUT"
}

case "${1:-probe}" in
  probe) _probe ;;
  telephony) [ "$(_telephony)" = 1 ] && echo 'ok|modem' || echo 'absent|no_modem' ;;
  oplus) [ "$(_oplus)" = 1 ] && echo 'ok|coloros' || echo 'absent|not_coloros' ;;
  show) [ -r "$OUT" ] || _die "manifest unavailable; run probe"; cat "$OUT" ;;
  *) _die "usage: $0 [probe|show|telephony|oplus]" ;;
esac
