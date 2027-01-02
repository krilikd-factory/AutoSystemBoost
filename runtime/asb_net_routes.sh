#!/system/bin/sh
# asb_net_routes.sh - initial congestion / receive window, chosen per link.
#
# WHY THIS IS NOT THE USUAL initcwnd SCRIPT
#
# The common approach writes `initcwnd 10 initrwnd <rmem/mtu, capped at 20>` onto every
# route, re-runs itself from a `while true; sleep` loop, and drops every open TCP
# connection when the congestion algorithm changes. Each of those three is a real problem:
#
# * initcwnd 10 is RFC 6928's value for the general internet.
# One number cannot be right for both.
#
# So: the window is derived from the link actually in front of us, the re-apply is
# event-driven with no loop, and nothing is ever disconnected.
#
#   net_route_tune   auto | off | conservative | aggressive
#
# auto classify the link and pick (default) conservative RFC value everywhere - the safe floor
# aggressive one class higher than measured, for people who know their link off restore what
# the routes had before ASB touched them
#
# Usage: asb_net_routes.sh [apply|restore|watch|alive]
#   watch  follow the network; exits at once when a watcher already runs
#   alive  exit code 0 while a watcher runs

case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
MODE="${1:-apply}"
WATCH_DIR="${ASB_NET_STATE_DIR:-/data/adb/asb}"
STATE="$WATCH_DIR/net_routes_orig"
APPLIED="$WATCH_DIR/net_routes_applied"
WLOCK="$WATCH_DIR/net_routes_watch.lock"

# One watcher, decided by a lock and not by pgrep. "pgrep -f" also matches another pgrep that
# looks for the same words at that moment: at boot the private DNS helper and service.sh ask
# together, each saw the other's question, and nobody started the watcher until the half-hour
# maintenance pass. The holder is checked by its command line - the lock survives a reboot and
# the number in it may then belong to any process.
_watch_alive() {
  _wl_pid=""
  { read -r _wl_pid < "$WLOCK/pid"; } 2>/dev/null
  case "$_wl_pid" in ''|*[!0-9]*|$$) return 1 ;; esac
  case "$( { tr '\000' ' ' < "/proc/$_wl_pid/cmdline"; } 2>/dev/null)" in
    *"asb_net_routes.sh watch"*) return 0 ;;
  esac
  return 1
}
# Two starts can both find a dead holder's lock and both replace it: the last one to write its
# number stays, the other sees a foreign number a second later and leaves.
_watch_lock() {
  mkdir -p "$WATCH_DIR" 2>/dev/null
  if ! mkdir "$WLOCK" 2>/dev/null; then
    _watch_alive && return 1
    sleep 1
    _watch_alive && return 1
    rm -rf "$WLOCK" 2>/dev/null
    mkdir "$WLOCK" 2>/dev/null || return 1
  fi
  echo "$$" > "$WLOCK/pid" 2>/dev/null
  sleep 1
  _watch_mine
}
_watch_mine() {
  _wl_pid=""
  { read -r _wl_pid < "$WLOCK/pid"; } 2>/dev/null
  [ "$_wl_pid" = "$$" ]
}
[ "$MODE" != alive ] || { _watch_alive; exit $?; }

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r'
}
_has() { command -v "$1" >/dev/null 2>&1; }
# iproute2, never the root manager's BusyBox applet. KernelSU and Magisk put their BusyBox
# first on PATH, and its `ip` has no `monitor`, `initcwnd` or `congctl`: a fix44 diag shows
# "ip_monitor_ended after 0s: BusyBox v1.36.1.1 ... Usage: ip [OPTIONS]", every window
# change refused, and per-route congctl reported "not in use". Android's own binary is
# /system/bin/ip; PATH is only the fallback.
ASB_IP="${ASB_IP:-}"
if [ -z "$ASB_IP" ]; then
  for _ipb in /system/bin/ip /system/xbin/ip /vendor/bin/ip; do
    [ -x "$_ipb" ] && { ASB_IP="$_ipb"; break; }
  done
fi
[ -n "$ASB_IP" ] || ASB_IP="$(command -v ip 2>/dev/null)"
[ -n "$ASB_IP" ] || ASB_IP=ip
[ -x "$ASB_IP" ] || _has "$ASB_IP" || { echo "net_routes: no ip(8), nothing to do"; exit 0; }

# --- link classification --------------------------------------------------------------
#
# Returns a class name on stdout. The inputs are all cheap reads of what the kernel
# already knows - no probing, no traffic generated.
#
#   fast    WiFi 5/6 or 5G-class: high rate, low loss, deep buffers upstream
#   normal  ordinary 4G / 2.4 GHz WiFi
#   weak    anything reporting a low negotiated rate, or a link we cannot measure
#
# Unmeasurable links deliberately fall to "weak", not to "normal". Being wrong upwards
# costs retransmits on someone's metered connection; being wrong downwards costs a few
# milliseconds on the first round trip.
_classify_link() {
  _cl_if="$1"
  _cl_rate=""

  # Wired/tethered links report negotiated speed directly, in Mbit/s.
  [ -r "/sys/class/net/$_cl_if/speed" ] && \
    _cl_rate="$(cat "/sys/class/net/$_cl_if/speed" 2>/dev/null)"

  # WiFi: the negotiated bitrate is the honest number, not the band. A 6 GHz link
  # sitting at 60 Mbit/s behind a wall is not a fast link, whatever its name suggests.
  if [ -z "$_cl_rate" ] && _has iw; then
    _cl_rate="$(iw dev "$_cl_if" link 2>/dev/null \
                | grep -m1 -oE 'tx bitrate: [0-9]+' | grep -oE '[0-9]+')"
  fi

  case "$_cl_rate" in
    ''|*[!0-9]*) : ;;
    *)
      [ "$_cl_rate" -ge 300 ] 2>/dev/null && { echo fast;   return; }
      [ "$_cl_rate" -ge 50  ] 2>/dev/null && { echo normal; return; }
      [ "$_cl_rate" -gt 0   ] 2>/dev/null && { echo weak;   return; }
      ;;
  esac

  # Mobile with no rate exposed: use the radio technology as a coarse stand-in.
  case "$_cl_if" in
    rmnet*|ccmni*|wwan*|v4-rmnet*|v4-ccmni*)
      _cl_rat="$(getprop gsm.network.type 2>/dev/null)"
      case "$_cl_rat" in
        # Most specific first. *LTE_CA* after *LTE* was unreachable - carrier aggregation
        # was being classed as plain LTE, which happened to give the same answer here but
        # is the kind of dead branch that becomes a real bug the moment the two need to
        # differ. CA aggregates carriers and behaves closer to 5G than to single-carrier
        # LTE, so it gets the faster window.
        *NR*|*5G*)          echo fast;   return ;;
        *LTE_CA*|*LTE-CA*)  echo fast;   return ;;
        *LTE*)              echo normal; return ;;
        *)                  echo weak;   return ;;
      esac
      ;;
  esac
  echo weak
}

# --- window sizing ---------------------------------------------------------------------
#
# initcwnd: how many segments may go out before the first ACK.
#
# initrwnd: how much the receiver advertises up front. Sized from the bandwidth-delay
# product rather than a flat cap, because the flat cap is what makes the setting useless
# on a fast link and harmful on a slow one:
#
#   BDP_bytes = rate_bits/8 * rtt_s      -> segments = BDP / MSS
#
# with rtt taken as a conservative 60 ms (typical mobile RTT to a nearby CDN edge) and the
# result bounded by what the receive buffer can actually hold. Advertising more than the
# buffer can store is a promise the kernel cannot keep.
_window_for() {
  _wf_class="$1"; _wf_mtu="$2"; _wf_rate="$3"
  _wf_mss=$(( _wf_mtu - 40 ))
  [ "$_wf_mss" -lt 536 ] 2>/dev/null && _wf_mss=536

  case "$_wf_class" in
    fast)   _wf_cwnd=24 ;;
    normal) _wf_cwnd=16 ;;
    *)      _wf_cwnd=10 ;;
  esac

  # Ceiling from the receive buffer the kernel is actually willing to give us.
  _wf_rmax="$(awk '{print $3}' /proc/sys/net/ipv4/tcp_rmem 2>/dev/null)"
  case "$_wf_rmax" in ''|*[!0-9]*) _wf_rmax=6291456 ;; esac
  _wf_buf_seg=$(( _wf_rmax / _wf_mss ))

  # BDP ceiling, when we have a rate to work from.
  _wf_bdp_seg=0
  case "$_wf_rate" in
    ''|*[!0-9]*) : ;;
    *) [ "$_wf_rate" -gt 0 ] 2>/dev/null && \
         _wf_bdp_seg=$(( _wf_rate * 7500 / _wf_mss )) ;;   # = rate*125000*60/1000, reordered: 32-bit safe
  esac

  _wf_rwnd="$_wf_buf_seg"
  [ "$_wf_bdp_seg" -gt 0 ] 2>/dev/null && [ "$_wf_bdp_seg" -lt "$_wf_rwnd" ] && \
    _wf_rwnd="$_wf_bdp_seg"

  # Never below the cwnd (pointless), never absurd.
  [ "$_wf_rwnd" -lt "$_wf_cwnd" ] 2>/dev/null && _wf_rwnd="$_wf_cwnd"
  [ "$_wf_rwnd" -gt 64 ] 2>/dev/null && _wf_rwnd=64

  echo "$_wf_cwnd $_wf_rwnd"
}

# --- record originals once per route, so "off" and uninstall can put them back ---------
# Default routes from EVERY table.
#
# Android keeps no default route in the main table: each network gets its own table
# ("default via 10.46.26.44 dev rmnet_data2 table rmnet_data2 proto static"), and ip rules
# pick the table per uid and mark. `ip route show` reads only main, so on every Android
# phone this tuning found no route, applied nothing, and the report said "waiting for a
# link" forever. The lines from `table all` carry their "table X" token, so passing one
# back to `ip route change` addresses exactly the route it came from.
_defaults() {
  if [ "$1" = 6 ]; then "$ASB_IP" -6 route show table all 2>/dev/null
  else "$ASB_IP" -4 route show table all 2>/dev/null; fi | grep '^default'
}

# These interfaces have routes ASB has never owned. In particular, a VPN's tun route is
# not a physical Internet path: changing the underlying Wi-Fi/mobile routes while tun0 is
# selected can break the VPN transport even though the tunnel's own route was skipped.
_owned_if() {
  case "$1" in ''|lo|dummy*|ifb*|sit*|ip6tnl*|tun*|vgate*|ipsec*|ppp*) return 1 ;; esac
  return 0
}
_vpn_owns_default() {
  _vd="$($ASB_IP route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -1)"
  case "$_vd" in tun*|ipsec*|ppp*) return 0 ;; esac
  { _defaults 4; _defaults 6; } | grep -qE ' dev (tun|ipsec|ppp)[^ ]*( |$)' && return 0
  return 1
}
# The word after the last " $2 " of a route line into $_fv, without a process.
_fld() {
  _fv=""
  case "$1" in *" $2 "*) _fv="${1##* $2 }"; _fv="${_fv%% *}" ;; esac
}
# An IPv6 default route learned from a router announcement is the kernel's: a changed copy loses its
# "learned" mark, and Android then stops refreshing the addresses and DNS that came with it. ip also
# refuses the "expires Nsec" it prints, so every try failed. These routes keep the stock window.
_ra_route() { case "$1 " in *" proto ra "*|*" expires "*) return 0 ;; esac; return 1; }
# The key of a route line into $_rk. A mobile IPv6 default has no gateway and so no colon: ip prints
# "pref" for IPv6 routes only.
_route_key() {
  _rk_line="$1"; _rk_fam="$2"
  _fld "$_rk_line" dev; _rk_if="$_fv"
  _fld "$_rk_line" table; _rk_tbl="$_fv"
  [ -n "$_rk_fam" ] || case "$_rk_line" in *:*|*" pref "*) _rk_fam=6 ;; *) _rk_fam=4 ;; esac
  _rk="$_rk_fam|$_rk_if|${_rk_tbl:-main}"
}
# Windows and per-route congestion are mutable tuning attributes, not route identity. Neither is
# the lifetime an IPv6 router gave the route: it counts down every second.
_route_identity() {
  printf '%s' "$1" | sed -e 's/ initcwnd [0-9]*//' -e 's/ initrwnd [0-9]*//' \
    -e 's/ congctl [a-z0-9_]*//' -e 's/ expires [-0-9]*sec//'
}
_find_saved_route() {
  _fs_file="$1"; _fs_key="$2"
  [ -f "$_fs_file" ] || return 1
  while IFS= read -r _fs_line; do
    [ -n "$_fs_line" ] || continue
    _route_key "$_fs_line" ""; [ "$_rk" = "$_fs_key" ] || continue
    printf '%s\n' "$_fs_line"
    return 0
  done < "$_fs_file"
  return 1
}
_find_live_route() {
  _fl_key="$1"; _fl_fam="$2"
  _defaults "$_fl_fam" | while IFS= read -r _fl_line; do
    _route_key "$_fl_line" "$_fl_fam"; [ "$_rk" = "$_fl_key" ] || continue
    printf '%s\n' "$_fl_line"
    break
  done
}

# The saved originals belong to one boot: every route is new after a restart. Files of builds before
# V68 may also hold IPv6 rows that were saved after ASB had already changed them.
_state_boot() {
  _sb=""; { read -r _sb < /proc/sys/kernel/random/boot_id; } 2>/dev/null
  _sbo=""; { read -r _sbo < "$STATE.boot"; } 2>/dev/null
  [ -n "$_sb" ] && [ "$_sb" != "$_sbo" ] || return 0
  rm -f "$STATE" "$APPLIED" 2>/dev/null
  mkdir -p "$WATCH_DIR" 2>/dev/null && printf '%s\n' "$_sb" > "$STATE.boot" 2>/dev/null
  return 0
}
_save_orig() {
  mkdir -p "$WATCH_DIR" 2>/dev/null || return 1
  _state_boot
  _so_tmp="$STATE.new.$$"
  touch "$_so_tmp" 2>/dev/null || return 1
  for _so_fam in 4 6; do
    _defaults "$_so_fam" | while IFS= read -r _so_rt; do
      [ -n "$_so_rt" ] || continue
      _ra_route "$_so_rt" && continue
      _fld "$_so_rt" dev
      _owned_if "$_fv" || continue
      _route_key "$_so_rt" "$_so_fam"; _so_key="$_rk"
      _so_old="$(_find_saved_route "$STATE" "$_so_key")"
      _so_keep="$_so_rt"
      if [ -n "$_so_old" ]; then
        _so_applied="$(_find_saved_route "$APPLIED" "$_so_key")"
        if [ -n "$_so_applied" ]; then
          # Same route ASB tuned last time: retain its pre-ASB baseline. A different
          # identity is Android's reconnect/replacement, so its current windows are stock.
          [ "$(_route_identity "$_so_rt")" = "$(_route_identity "$_so_applied")" ] \
            && _so_keep="$_so_old"
        elif [ "$(_route_identity "$_so_rt")" = "$(_route_identity "$_so_old")" ]; then
          # Upgrade path from the old originals-only state file.
          _so_keep="$_so_old"
        fi
      fi
      printf '%s\n' "$_so_keep" >> "$_so_tmp"
    done
  done
  mv "$_so_tmp" "$STATE" 2>/dev/null
}

_restore() {
  _state_boot
  [ -f "$STATE" ] || { echo "net_routes: nothing recorded, nothing to restore"; return 0; }
  _rn=0; _rf=0
  while IFS= read -r _rl; do
    [ -n "$_rl" ] || continue
    _ra_route "$_rl" && continue
    _fld "$_rl" dev; _rif="$_fv"
    # Legacy state included tun0 even though the apply path never owned it. Never replay it.
    _owned_if "$_rif" || continue
    case "$_rl" in *:*|*" pref "*) _rfam=6; _ipc="$ASB_IP -6" ;; *) _rfam=4; _ipc="$ASB_IP" ;; esac
    _route_key "$_rl" "$_rfam"; _rkey="$_rk"
    _cur="$(_find_live_route "$_rkey" "$_rfam")"
    [ -n "$_cur" ] || continue   # a vanished route needs no handback
    _ra_route "$_cur" && continue
    # Restore ONLY our window attributes on the route that exists now. Replaying the whole
    # old line could resurrect a stale gateway and could erase another owner's congctl.
    _clean="$(printf '%s' "$_cur" | sed -e 's/ initcwnd [0-9]*//' -e 's/ initrwnd [0-9]*//')"
    _ocwnd="$(printf '%s' "$_rl" | sed -n 's/.* initcwnd \([0-9]*\).*/\1/p')"
    _orwnd="$(printf '%s' "$_rl" | sed -n 's/.* initrwnd \([0-9]*\).*/\1/p')"
    _rok=1
    if [ -n "$_ocwnd" ] && [ -n "$_orwnd" ]; then
      $_ipc route change $_clean initcwnd "$_ocwnd" initrwnd "$_orwnd" >/dev/null 2>&1 || _rok=0
    elif [ -n "$_ocwnd" ]; then
      $_ipc route change $_clean initcwnd "$_ocwnd" >/dev/null 2>&1 || _rok=0
    elif [ -n "$_orwnd" ]; then
      $_ipc route change $_clean initrwnd "$_orwnd" >/dev/null 2>&1 || _rok=0
    else
      $_ipc route change $_clean >/dev/null 2>&1 || _rok=0
    fi
    if [ "$_rok" = 1 ]; then _rn=$((_rn+1)); else _rf=$((_rf+1)); fi
  done < "$STATE"
  if [ "$_rf" -eq 0 ]; then
    rm -f "$STATE" "$APPLIED" 2>/dev/null
  else
    echo "net_routes: $_rf route(s) could not be restored; baseline retained" >&2
  fi
  echo "net_routes: restored $_rn route(s)"
}

# --- apply -------------------------------------------------------------------------------
_apply() {
  _mode="$(_cfg net_route_tune)"
  case "$_mode" in
    ''|auto) _mode=auto ;;
    off) _restore
         # "off" is a successful application of the stock state, not an absence of one -
         # the badge needs a token either way or it cannot tell "restored" from "never ran".
         printf 'net_route_tune=ok\n' >> /data/adb/asb/net_apply_result 2>/dev/null
         return 0 ;;
    conservative|aggressive) : ;;
    *) _mode=auto ;;
  esac

  # A VPN owns the selected default route through tun*, but its encrypted transport still
  # uses the underlying Wi-Fi/mobile defaults. Leave those routes alone while the VPN is up;
  # if an earlier non-VPN apply tuned them, hand our window attributes back now.
  if _vpn_owns_default; then
    _restore
    echo 'net_routes: VPN active, physical route windows left stock'
    return 0
  fi

  _save_orig || { echo 'route_tune=FAILED'; return 1; }
  _done=0; _report=""
  _applied_tmp="$APPLIED.new.$$"
  touch "$_applied_tmp" 2>/dev/null || { echo 'route_tune=FAILED'; return 1; }

  # Only default routes: those are the ones carrying traffic off-device. Rewriting every
  # on-link subnet route achieves nothing and multiplies the chances of mangling one.
  for _fam in 4 6; do
    if [ "$_fam" = "4" ]; then _ipc="$ASB_IP"; else _ipc="$ASB_IP -6"; fi
    _defaults "$_fam" | while IFS= read -r _rt; do
      _ra_route "$_rt" && continue
      _fld "$_rt" dev; _if="$_fv"
      [ -n "$_if" ] || continue
      # Placeholder and loopback tables carry a default too; none of them moves traffic.
      _owned_if "$_if" || continue
      _fld "$_rt" table; _tbl="$_fv"
      # The interface came FROM a default route, so it is carrying traffic by definition.
      # rmnet reports operstate "unknown" even then (virtual link over the modem IPA
      # path), so requiring "up" skipped every mobile route and net_route_tune silently
      # never touched them. Accept "unknown" when IFF_UP is set; "down" stays excluded.
      _ost="$(cat "/sys/class/net/$_if/operstate" 2>/dev/null)"
      case "$_ost" in
        up) : ;;
        unknown)
          _fl="$(cat "/sys/class/net/$_if/flags" 2>/dev/null)"
          case "$_fl" in ''|*[!0-9a-fAxX]*) continue ;; esac
          [ $(( _fl & 1 )) -eq 1 ] 2>/dev/null || continue
          ;;
        *) continue ;;
      esac

      _mtu="$(cat "/sys/class/net/$_if/mtu" 2>/dev/null)"
      case "$_mtu" in ''|*[!0-9]*) _mtu=1500 ;; esac

      _rate=""
      [ -r "/sys/class/net/$_if/speed" ] && _rate="$(cat "/sys/class/net/$_if/speed" 2>/dev/null)"
      _class="$(_classify_link "$_if")"

      case "$_mode" in
        conservative) _class=weak ;;
        aggressive)
          case "$_class" in weak) _class=normal ;; normal) _class=fast ;; esac
          ;;
      esac

      set -- $(_window_for "$_class" "$_mtu" "$_rate")
      _cwnd="$1"; _rwnd="$2"

      # Strip any window options already on the route before re-adding, or `ip` refuses
      # the change on some kernels with "RTNETLINK answers: File exists".
      _clean="$(printf '%s' "$_rt" | sed -e 's/ initcwnd [0-9]*//' -e 's/ initrwnd [0-9]*//')"

      if $_ipc route change $_clean initcwnd "$_cwnd" initrwnd "$_rwnd" >/dev/null 2>&1; then
        # Read it back. A route change can be accepted and silently not stick when the
        # route is replaced by the connectivity stack a moment later, and a tuning that
        # reports success without checking is how "it does nothing" reports start.
        _now="$($_ipc route show table "${_tbl:-main}" 2>/dev/null | grep '^default' \
                 | grep -E " dev $_if( |\$)" | head -1)"
        case "$_now" in
          *"initcwnd $_cwnd"*)
            # Identity for the next apply: a reconnect with the same dev/table but a new
            # gateway must capture a new baseline instead of restoring the old route.
            printf '%s\n' "$_now" >> "$_applied_tmp"
            echo "net_routes: $_if ipv$_fam $_class mtu=$_mtu cwnd=$_cwnd rwnd=$_rwnd" ;;
          *) echo "net_routes: $_if ipv$_fam applied but did not stick (route replaced?)" ;;
        esac
      fi
    done
  done
  mv "$_applied_tmp" "$APPLIED" 2>/dev/null || { echo 'route_tune=FAILED'; return 1; }

  # Deliberately absent: dropping established connections to "apply" the change. These
  # values are read when a connection is created, so existing ones were never going to
  # pick them up, and killing them to pretend otherwise costs the user real transfers.
  return 0
}

# --- watch: re-apply on link change, without a polling loop -------------------------------
#
# `ip monitor` blocks on a netlink socket and wakes only when a route actually changes.
# That is a few events a day instead of a wakeup every N seconds forever - the reason this
# does not need the sleep loop the usual implementations run.
# Default routes with the tokens ASB itself writes removed, as one checksum. The remaining lifetime
# of an IPv6 route goes too: with it no two looks were ever equal, and every router announcement
# re-applied all network settings on a network that had not changed.
_route_fp() {
  { _defaults 4; _defaults 6; } \
    | sed -e 's/ initcwnd [0-9]*//' -e 's/ initrwnd [0-9]*//' -e 's/ congctl [a-z0-9_]*//' \
      -e 's/ expires [-0-9]*sec//' -e 's/  */ /g' -e 's/ $//' \
    | sort | cksum 2>/dev/null
}
# Windows, then the per-route congestion algorithm: a re-created route has lost both.
_reapply() {
  # Route windows only when they are on: the watcher also runs for per-link congctl alone,
  # and "off" would otherwise replay the restore on every reconnect.
  case "$(_cfg net_route_tune)" in auto|conservative|aggressive) _apply >/dev/null 2>&1 ;; esac
  # Plan N2: choose the measured best variant for the network just joined before the per-route
  # pass reads it.
  if [ "$(_cfg net_per_network)" = 1 ] && [ -f "$MODDIR/runtime/asb_readouts.sh" ]; then
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_readouts.sh" line-pick >/dev/null 2>&1
  fi
  [ -f "$MODDIR/runtime/asb_net_apply.sh" ] && \
    MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_net_apply.sh" routes >/dev/null 2>&1
  # Plan 4 L4: a car's Wi-Fi joining or leaving is a route change; the check waits a bounded
  # minute in the background so this watcher keeps reading events.
  if [ -f "$WATCH_DIR/aa_wifi/on" ] && [ -f "$MODDIR/runtime/asb_aa_wifi.sh" ]; then
    ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_aa_wifi.sh" route >/dev/null 2>&1 & )
  fi
  # Plan N3: private DNS per network follows the transport the default route now uses.
  if [ -f "$MODDIR/runtime/asb_private_dns.sh" ] && [ -f "$WATCH_DIR/pdns.watch" ]; then
    ( MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_private_dns.sh" apply >/dev/null 2>&1 & )
  fi
}

_watch() {
  # Record why this stops, so a later diag can say more than "NOT running".
  #
  # ip monitor either blocks forever or dies for a reason - no ip binary, a netlink socket
  # SELinux will not open, or a kernel that refuses the subscription. All three look
  # identical from outside once the process is gone, and the six possible causes need
  # different fixes. One line on the way out turns a guess into an answer.
  _nrw_note() {
    mkdir -p "$WATCH_DIR" 2>/dev/null
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$1" \
      > $WATCH_DIR/net_routes_watch.exit 2>/dev/null || true
  }
  _watch_lock || exit 0
  trap '_watch_mine && rm -rf "$WLOCK" 2>/dev/null' EXIT
  [ -x "$ASB_IP" ] || _has "$ASB_IP" || { _nrw_note "missing_ip"; exit 0; }
  rm -f $WATCH_DIR/net_routes_watch.exit "$WATCH_DIR/net_routes_watch.count" 2>/dev/null
  mkdir -p "$WATCH_DIR" 2>/dev/null
  echo monitor > $WATCH_DIR/net_routes_watch.mode 2>/dev/null
  _w0="$(date +%s 2>/dev/null || echo 0)"
  _fp="$(_route_fp)"
  # stderr kept: "rc=0" alone said nothing about why the monitor stopped (the pipeline's
  # status is the while loop's, not ip's), and the cause decides the fix.
  "$ASB_IP" monitor route 2>$WATCH_DIR/net_routes_watch.err | while IFS= read -r _ev; do
    case "$_ev" in
      # A route change is the one event that can change a qdisc verdict.
      #
      # asb_net_apply marks a refused qdisc so it stops retrying something the kernel or
      # the vendor stack will refuse identically forever. That marker has to be cleared
      # by whatever could make the answer different - a new default route means a new or
      # re-created interface, which is exactly that case. Clearing it here rather than on
      # a timer keeps the retry event-driven, which is the point of this watcher.
      # Only when the set of default routes really changed. Our own `ip route change`
      # is itself a route event, so reacting to every *default* line re-applied, which
      # raised another event, which re-applied - a loop every two seconds for as long
      # as the monitor lived. The fingerprint strips the tokens we write.
      *default*)
        _nfp="$(_route_fp)"
        [ "$_nfp" = "$_fp" ] && continue
        rm -rf "$WATCH_DIR/qdisc_cool" 2>/dev/null
        # The set is read before the re-apply: a route that comes while it runs then differs, and
        # its own event, waiting in the monitor, is not taken for handled.
        sleep 2; _fp="$(_route_fp)"; _reapply
        _rcount=$(( ${_rcount:-0} + 1 ))
        printf '%s %s\n' "$_rcount" "$_w0" > "$WATCH_DIR/net_routes_watch.count" 2>/dev/null ;;
    esac
  done
  _w1="$(date +%s 2>/dev/null || echo 0)"
  _werr="$(head -c 120 $WATCH_DIR/net_routes_watch.err 2>/dev/null | tr '\n' ' ')"
  # Reached only if ip monitor terminated: a healthy watcher never gets here.
  _nrw_note "ip_monitor_ended after $((_w1 - _w0))s${_werr:+: $_werr}"

  # A monitor that dies within a minute gets a bounded bridge until the existing
  # half-hour reconcile can retry netlink. Fifteen one-minute polls cover a reconnect
  # without leaving another permanent shell worker on ROMs where ip monitor is broken.
  [ $((_w1 - _w0)) -lt 60 ] 2>/dev/null || exit 0
  if ! { _defaults 4; _defaults 6; } | grep -q '^default'; then
    echo dormant > "$WATCH_DIR/net_routes_watch.mode" 2>/dev/null
    _nrw_note "dormant: event monitor unavailable; no active default route"
    exit 0
  fi
  echo poll > "$WATCH_DIR/net_routes_watch.mode" 2>/dev/null
  _fp="$(_route_fp)"
  _poll_left=15
  while [ "$_poll_left" -gt 0 ]; do
    _poll_left=$((_poll_left - 1))
    sleep 60
    if ! { _defaults 4; _defaults 6; } | grep -q '^default'; then
      echo dormant > "$WATCH_DIR/net_routes_watch.mode" 2>/dev/null
      _nrw_note "dormant: event monitor unavailable; active route lost"
      exit 0
    fi
    _nfp="$(_route_fp)"
    [ "$_nfp" = "$_fp" ] && continue
    rm -rf "$WATCH_DIR/qdisc_cool" 2>/dev/null
    sleep 2; _fp="$(_route_fp)"; _reapply
  done
  echo dormant > "$WATCH_DIR/net_routes_watch.mode" 2>/dev/null
  _nrw_note "dormant: event monitor unavailable; fallback TTL exhausted after 15 polls"
  exit 0
}

case "$MODE" in
  apply)   _apply ;;
  restore) _restore ;;
  watch)   _watch ;;
  *)       _apply ;;
esac
exit 0
