#!/system/bin/sh
# asb_net_offload.sh - spread network softirq work across cores, and size the transmit queue.
#
# WHAT THESE ARE
#
# RPS (Receive Packet Steering) hands received packets to other CPUs instead of processing
# them all on the one core the interrupt landed on. RFS (Receive Flow Steering) goes a step
# further and steers each flow to the core where the app reading that socket actually runs,
# so the data is already in the right cache.
#
# On a phone the single-core bottleneck is real at Wi-Fi 6/7 speeds: one little core doing
# all softirq work caps throughput and pins that core high, which costs battery as well as
# speed. Spreading it lets several cores each do a little at a low frequency.
#
# txqueuelen is the transmit queue depth of the interface. The stock 1000 is a wired-Ethernet
# default from the 1990s that survived into wireless drivers; on a link that varies as much
# as Wi-Fi it mostly adds latency under load (bufferbloat) without adding throughput.
#
# WHY IT IS OFF BY DEFAULT
#
# RPS trades a little CPU for throughput: waking a second core to process packets is not
# free, and on a slow link it is a loss. It earns its keep when the link is fast.
#
#   net_rps      = stock | little | all
#   net_txqueue  = stock | short | shorter
#
# Everything here is restored to the values captured before the first change - with one
# exception: the queue of wlan0 belongs to the power profile while this setting is on stock,
# so "stock" gives it the length of the profile in use, not the one of the profile that
# happened to be active when the user picked "short".

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="${ASB_CONF:-$MODDIR/config/governor.conf}"
STATE="${ASB_NET_OFFLOAD_STATE:-/data/adb/asb/net_offload_prev}"
NETSYS="${ASB_NET_SYSFS:-/sys/class/net}"
PBASE="${ASB_PROFILE_BASELINE:-/data/adb/asb/profile_runtime_baseline.v1}"

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'
}

_txq_set() {
  case "$2" in ''|*[!0-9]*) return 1 ;; esac
  _tq="$NETSYS/$1/tx_queue_len"
  if [ -w "$_tq" ]; then
    echo "$2" > "$_tq" 2>/dev/null
    [ "$(cat "$_tq" 2>/dev/null)" = "$2" ] && return 0
  fi
  for _tb in /system/bin/ip /system/xbin/ip /vendor/bin/ip; do
    [ -x "$_tb" ] || continue
    "$_tb" link set dev "$1" txqueuelen "$2" >/dev/null 2>&1 && return 0
  done
  return 1
}

# The queue length the profile in use writes to interface $1; fails when none does (Stock, no
# profile chosen, the Wi-Fi feature off).
_profile_txq() {
  [ "$1" = wlan0 ] || return 1
  grep -Eq '^[[:space:]]*WIFI=1' "$MODDIR/features.conf" 2>/dev/null || return 1
  _pq="$(tr -d ' \t\r\n' < "$MODDIR/current_profile" 2>/dev/null)"
  case "$_pq" in
    ''|none|stock) return 1 ;;
    battery|performance) : ;;
    *) _pq=balanced ;;
  esac
  _pq="$(sed -n 's/^WIFI_TXQLEN=\([0-9][0-9]*\).*/\1/p' "$MODDIR/profiles/$_pq.sh" 2>/dev/null | head -n 1)"
  [ -n "$_pq" ] && printf '%s' "$_pq"
}
# Give the queue of $1 back: to the profile, or to the recorded value $2 where no profile owns it.
_txq_back() {
  _tv="$(_profile_txq "$1")" || _tv="$2"
  [ -n "$_tv" ] && _txq_set "$1" "$_tv"
}
# The device's own length of $1: under a profile the live one is the profile's, and the profile
# has noted what was there before it.
_txq_own() {
  _to=""
  _profile_txq "$1" >/dev/null && \
    _to="$(sed -n "s#^path|/sys/class/net/$1/tx_queue_len|\([0-9][0-9]*\)\$#\1#p" "$PBASE" 2>/dev/null | head -n 1)"
  [ -n "$_to" ] || _to="$(cat "$NETSYS/$1/tx_queue_len" 2>/dev/null)"
  printf '%s' "$_to"
}

# Only real network interfaces, and only ones that are up. Writing to a down interface
# succeeds and is then undone by the driver when it comes up, which looks like the setting
# silently failing.
_ifaces() {
  for _d in "$NETSYS"/*; do
    _n="$(basename "$_d")"
    # Skip tunnels, mirrors and stubs - RPS there costs setup and moves no packets.
    #
    # A field diag lists RPS applied to erspan0, gre0, gretap0, ifb0-2, ip6_vti0, ip6gre0,
    # ip_vti0, ovnet0-2 and p2p0 - fourteen interfaces that carry nothing on a phone -
    # alongside the two that matter. Every one of them is a write and a queue-length read
    # on every apply, and the report becomes unreadable: the real interfaces are buried.
    #
    # ifb* are ingress mirrors, gre/erspan/vti/ip6gre are tunnels, ovnet* are virtual
    # overlays and p2p0 only exists while Wi-Fi Direct is up.
    case "$_n" in
      lo|dummy*|sit*|ip6tnl*|bond*) continue ;;
      # ip6gre* listed separately: "gre*" does not match it, and the field list above names it.
      ifb*|gre*|ip6gre*|erspan*|*vti*|ovnet*|p2p*|tun*|tap*) continue ;;
    esac
    [ -d "$_d/queues" ] || continue
    echo "$_n"
  done
}

# Cellular data interfaces are left to the platform.
#
# Both controls are argued for Wi-Fi in their own descriptions, yet they were applied to every
# rmnet interface too. On Qualcomm the cellular receive path runs through the IPA hardware and
# the rmnet driver, which spread flows themselves. A manual "little" mask moved that work onto
# the LITTLE cluster, whose ceiling sits at 1440 MHz in most states and which the vendor clamps
# lower still - during a large download the packet processing and TLS work then compete on the
# slowest cores. A field capture with net_rps=little showed every rmnet queue on that mask while
# downloads peaked near 20-30 Mbit/s and the user reported slow browser downloads.
_is_cellular() {
  case "$1" in rmnet*|r_rmnet*|rev_rmnet*|ccmni*|rmnet_ipa*) return 0 ;; esac
  return 1
}
# Put a cellular interface back on the values it had before ASB (from the saved baseline), so
# a mask written by an older build does not linger until reboot. Lines are kept in the file:
# a later full restore applying them again is harmless.
_restore_iface_stock() {
  _ri="$1"
  [ -f "$STATE" ] || return 0
  while IFS= read -r _line; do
    case "$_line" in
      "TXQ:$_ri="*) _v="${_line#*=}"; [ -n "$_v" ] && _txq_set "$_ri" "$_v" ;;
      "RPS:$NETSYS/$_ri/queues/"*)
        _q="${_line#RPS:}"; _q="${_q%%=*}"; _v="${_line#*=}"
        [ -w "$_q/rps_cpus" ] && echo "${_v:-0}" > "$_q/rps_cpus" 2>/dev/null ;;
    esac
  done < "$STATE"
}

# CPU mask as hex. little = the first cluster only, all = every online core.
# Deliberately not offering "prime only": steering softirq onto the big cores is the one
# choice that reliably costs battery for no throughput a phone can use.
_mask() {
  _n="$(grep -c ^processor /proc/cpuinfo 2>/dev/null)"
  [ -n "$_n" ] && [ "$_n" -gt 0 ] 2>/dev/null || _n=8
  case "$1" in
    little)
      # cluster 0 = the cores sharing policy0's affected_cpus
      _c="$(cat /sys/devices/system/cpu/cpufreq/policy0/affected_cpus 2>/dev/null)"
      [ -n "$_c" ] || _c="0 1 2 3"
      _m=0
      for _i in $_c; do _m=$(( _m | (1 << _i) )); done
      printf '%x' "$_m"
      ;;
    all)
      _m=$(( (1 << _n) - 1 ))
      printf '%x' "$_m"
      ;;
    *) printf '0' ;;
  esac
}

# Builds up to V67-test15 also wrote the mask fc to wlan0 and the rmnet links at every boot, and
# a baseline taken after that holds it as the device's own. Once per file: such a record takes the
# live mask (the driver has set the interface up again since), or 0, the kernel's default, where
# the live one is a mask ASB wrote.
_drop_boot_mask() {
  [ -f "$STATE" ] || return 0
  grep -qx 'V=2' "$STATE" 2>/dev/null && return 0
  _dm_out="V=2"
  while IFS= read -r _line; do
    case "$_line" in
      RPS:*=fc)
        _q="${_line#RPS:}"; _q="${_q%=fc}"
        _v="$(cat "$_q/rps_cpus" 2>/dev/null)"
        case "$_v" in ''|fc|"$(_mask little)"|"$(_mask all)") _v=0 ;; esac
        _line="RPS:$_q=$_v" ;;
    esac
    _dm_out="$_dm_out
$_line"
  done < "$STATE"
  printf '%s\n' "$_dm_out" > "$STATE" 2>/dev/null
}

# A resource is recorded only by the setting that is about to write it. With both recorded
# whichever setting was on, choosing RPS alone filed the queue length of the profile in use as
# the device's own, and the next run on another profile put it back.
_save_once() {
  mkdir -p "$(dirname "$STATE")" 2>/dev/null
  [ -f "$STATE" ] || echo 'V=2' > "$STATE" 2>/dev/null || return 1
  grep -q '^RFS_ENTRIES=' "$STATE" 2>/dev/null || printf 'RFS_ENTRIES=%s\n' "$(cat /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null)" >> "$STATE" || return 1
  for _i in $(_ifaces); do
    [ "$_txq" = stock ] || grep -qF "TXQ:$_i=" "$STATE" 2>/dev/null || printf 'TXQ:%s=%s\n' "$_i" "$(_txq_own "$_i")" >> "$STATE" || return 1
    [ "$_rps" != stock ] || continue
    for _q in "$NETSYS/$_i"/queues/rx-*; do
      [ -r "$_q/rps_cpus" ] || continue
      grep -qF "RPS:$_q=" "$STATE" 2>/dev/null || printf 'RPS:%s=%s\n' "$_q" "$(cat "$_q/rps_cpus" 2>/dev/null)" >> "$STATE" || return 1
    done
  done
}

# Restore just one kind of record, leaving the other side of the file alone.
#
# Same parsing as _restore, filtered by prefix, and the consumed lines are dropped from
# the baseline so a later full restore does not try them twice.
_restore_kind() {
  _rk="$1"
  grep -q "^$_rk:" "$STATE" 2>/dev/null || return 0
  _rk_keep=""
  while IFS= read -r _line; do
    [ -n "$_line" ] || continue
    case "$_line" in
      "$_rk":*)
        case "$_line" in
          TXQ:*) _if="${_line#TXQ:}"; _if="${_if%%=*}"; _v="${_line#*=}"
                 _txq_back "$_if" "$_v" ;;
          RPS:*) _q="${_line#RPS:}"; _q="${_q%%=*}"; _v="${_line#*=}"
                 [ -w "$_q/rps_cpus" ] && echo "${_v:-0}" > "$_q/rps_cpus" 2>/dev/null ;;
        esac
        ;;
      *) _rk_keep="${_rk_keep}${_line}
" ;;
    esac
  done < "$STATE"
  printf '%s' "$_rk_keep" > "$STATE" 2>/dev/null
  echo "net offload: ${_rk} given back"
}

_restore() {   # $1 = raw: the recorded values as they are (uninstall)
  [ -f "$STATE" ] || return 0
  while IFS= read -r _line; do
    case "$_line" in
      RFS_ENTRIES=*) echo "${_line#*=}" > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null ;;
      TXQ:*)  _if="${_line#TXQ:}"; _if="${_if%%=*}"; _v="${_line#*=}"
              if [ "${1:-}" = raw ]; then [ -n "$_v" ] && _txq_set "$_if" "$_v"
              else _txq_back "$_if" "$_v"; fi ;;
      RPS:*)  _q="${_line#RPS:}"; _q="${_q%%=*}"; _v="${_line#*=}"
              [ -w "$_q/rps_cpus" ] && echo "${_v:-0}" > "$_q/rps_cpus" 2>/dev/null ;;
    esac
  done < "$STATE"
  rm -f "$STATE" 2>/dev/null
}

_drop_boot_mask

# Explicit restore, used by uninstall.sh. Reading the config there would be wrong: the
# module is being removed, so what the user last chose is no longer the question.
if [ "${1:-}" = "restore" ] || [ "${ASB_FORCE_RESTORE:-0}" = "1" ]; then
  _restore raw
  echo "net offload: restored to the values captured before ASB"
  exit 0
fi

_rps="$(_cfg net_rps)";      case "$_rps" in little|all) : ;; *) _rps=stock ;; esac
_txq="$(_cfg net_txqueue)"
if [ "$_txq" = smart ]; then
  _phase="$(cat "${ASB_NET_SMART_PHASE_FILE:-/dev/.asb/net_smart_phase}" 2>/dev/null)"
  _profile="$(cat "$MODDIR/current_profile" 2>/dev/null | tr -d ' \t\r\n')"
  if [ "$_profile" = smart ] && [ "$_phase" = game ] && [ ! -e "${ASB_SAFE_MODE_FILE:-/dev/.asb/safe_mode}" ]; then
    _txq=short
  else
    _txq=stock
  fi
fi
case "$_txq" in short|shorter) : ;; *) _txq=stock ;; esac

# Restore per resource, not only when both are stock.
#
# The all-or-nothing check meant net_rps=stock with net_txqueue=short left RPS on the
# value ASB had written: the user set one control back to stock, the UI agreed, and the
# setting did not move. Each control owns its own resource and has to be undone on its
# own.
if [ "$_rps" = "stock" ] && [ "$_txq" != "stock" ]; then
  _restore_kind RPS
elif [ "$_txq" = "stock" ] && [ "$_rps" != "stock" ]; then
  _restore_kind TXQ
fi

if [ "$_rps" = "stock" ] && [ "$_txq" = "stock" ]; then
  _restore
  echo "net offload: stock - RPS and queue length left as the device had them"
  exit 0
fi

if ! _save_once; then
  echo "net offload: cannot save baseline; no settings changed" >&2
  exit 1
fi

if [ "$_rps" != "stock" ]; then
  _m="$(_mask "$_rps")"
  # The flow table has to be sized before RFS does anything; without it RPS spreads packets
  # but nothing steers them to the reading core, which is the half that helps latency.
  [ -w /proc/sys/net/core/rps_sock_flow_entries ] && \
    echo 32768 > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null
  _n=0
  for _i in $(_ifaces); do
    if _is_cellular "$_i"; then _restore_iface_stock "$_i"; continue; fi
    for _q in "$NETSYS/$_i"/queues/rx-*; do
      [ -w "$_q/rps_cpus" ] || continue
      echo "$_m" > "$_q/rps_cpus" 2>/dev/null
      [ -w "$_q/rps_flow_cnt" ] && echo 4096 > "$_q/rps_flow_cnt" 2>/dev/null
      _n=$(( _n + 1 ))
    done
  done
  echo "net offload: RPS/RFS on $_n queue(s), mask 0x$_m ($_rps)"
fi

if [ "$_txq" != "stock" ]; then
  case "$_txq" in short) _len=256 ;; shorter) _len=128 ;; esac
  _n=0
  for _i in $(_ifaces); do
    if _is_cellular "$_i"; then _restore_iface_stock "$_i"; continue; fi
    _txq_set "$_i" "$_len" && _n=$(( _n + 1 ))
  done
  echo "net offload: tx queue $_len on $_n interface(s)"
fi
exit 0
