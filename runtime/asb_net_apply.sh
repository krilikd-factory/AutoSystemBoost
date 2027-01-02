#!/system/bin/sh
# asb_net_apply.sh - user-facing network settings.
#
# ASB already tuned congestion control, the queue discipline and the TCP buffers, but only as a
# side effect of the power profile: nothing was exposed and nothing could be overridden.
# These four keys sit ON TOP of that - "auto" means "leave the profile's choice alone",
# anything else pins a value the profile will not undo.
#
# net_congestion auto | bbr | cubic net_qdisc auto | fq | fq_codel | cake wifi_country auto |
# CR | US | DE | JP ...
#
# Everything here is applied live and re-asserted at boot. Nothing needs a reboot,
# because none of it goes through the overlay - it is all sysctl and `cmd wifi`.

# Settings wrapper: falls back to the content provider where the `settings` command
# cannot reach the service. On a OnePlus 15R every call returned "Failure calling
# service settings" while exiting 0, so writes looked successful and reads returned the
# error text as a value - this makes those calls work without changing any of them.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_settings.sh"
# `wifi_scan_throttle_enabled` is a user-visible framework setting. Record its pre-ASB value
# once so uninstall restores the user's own scanning preference.
[ -f "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_baseline.sh" ] && \
  . "${MODDIR:-/data/adb/modules/AutoSystemBoost}/runtime/asb_baseline.sh"

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
[ -f "$CONF" ] || { echo "config not found: $CONF"; exit 1; }

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r'
}

_has() { command -v "$1" >/dev/null 2>&1; }
# iproute2, never the root manager's BusyBox applet. KernelSU and Magisk put their BusyBox
# first on PATH, and its `ip` has no `monitor`, `initcwnd` or `congctl`: a fix44 diag shows
# "ip_monitor_ended after 0s: BusyBox v1.36.1.1 ... Usage: ip [OPTIONS]", every window
# change refused, and per-route congctl reported "not in use". Android's own binary is
# /system/bin/ip; PATH is only the fallback.
ASB_IP=""
for _ipb in /system/bin/ip /system/xbin/ip /vendor/bin/ip; do
  [ -x "$_ipb" ] && { ASB_IP="$_ipb"; break; }
done
[ -n "$ASB_IP" ] || ASB_IP="$(command -v ip 2>/dev/null)"
[ -n "$ASB_IP" ] || ASB_IP=ip
_asb_setting_put() {
  if command -v asb_settings_put >/dev/null 2>&1; then asb_settings_put "$@"; else settings put "$@" >/dev/null 2>&1; fi
}

# Write a sysctl only if the value is one the kernel actually offers. Writing an
# unsupported congestion algorithm returns EINVAL and leaves the previous one in place,
# which looks like "the setting did nothing" rather than "your kernel lacks it".
_sysctl_w() {
  _k="$1"; _v="$2"
  _p="/proc/sys/$(printf '%s' "$_k" | tr '.' '/')"
  [ -w "$_p" ] || return 1
  echo "$_v" > "$_p" 2>/dev/null || return 1
  return 0
}
# A system-wide key back on auto: the value the device had before ASB, if it is not in force.
# apply_net in service.sh writes that too, but leaves the key alone while a per-link choice is
# set - and then the value pinned before stayed until the next reboot under a card on Auto.
_stock_back() {
  _sb_v="$(grep -m1 "^$1=" "${ASB_NET_STOCK:-/data/adb/asb/net_stock.env}" 2>/dev/null | sed 's/.*=//' | tr -d ' \r')"
  case "$_sb_v" in ''|*[!a-z0-9_]*) return 0 ;; esac
  [ "$(cat "/proc/sys/$(printf '%s' "$2" | tr '.' '/')" 2>/dev/null)" = "$_sb_v" ] || _sysctl_w "$2" "$_sb_v"
}

_out=""
# "routes": only the per-route congestion pass, for the route watcher after a reconnect.
ASB_NET_MODE="${1:-all}"

# --- link type -------------------------------------------------------------------------
# wifi | mobile | other. Names are the reliable signal here: Android is consistent about
# wlan* for WiFi and rmnet*/ccmni*/wwan* for the modem across every OEM that matters.
_iface_kind() {
  case "$1" in
    wlan*|p2p*|ap*)          echo wifi ;;
    # v4-rmnet*: the 464XLAT interface on an IPv6-only mobile network (fix119).
    rmnet*|ccmni*|wwan*|ppp*|v4-rmnet*|v4-ccmni*) echo mobile ;;
    *)                        echo other ;;
  esac
}

# Resolve a per-link key against the global one: "auto" on the specific key means
# "whatever the global says", the same way the touch haptics follow the master level.
# Plan N2: with net_per_network=1 the variant the line checks measured best on THIS network
# (asb_readouts.sh line-pick, runtime/asb_readouts.sh) stands in for the per-link key. No pick
# for the network in use (fewer than two checks of two variants): the settings rule as before.
_pick_for() {
  [ "$(_cfg net_per_network)" = 1 ] || return 1
  case "$2" in wifi|mobile) : ;; *) return 1 ;; esac
  _pk_row="$(grep -m1 "^$2|" "${ASB_RO_DIR:-/data/adb/asb/readouts}/net_pick" 2>/dev/null)" || return 1
  case "$1" in
    net_congestion) _pk_v="$(printf '%s' "$_pk_row" | cut -d'|' -f3)" ;;
    net_qdisc) _pk_v="$(printf '%s' "$_pk_row" | cut -d'|' -f4)" ;;
    *) return 1 ;;
  esac
  case "$_pk_v" in ''|*[!a-z0-9_]*) return 1 ;; auto) _cfg "$1"; return 0 ;; esac
  printf '%s' "$_pk_v"
}
# Plan N7 under Smart: with the link kind's key AND the global one on "auto", the chain
# asb_net_tune.sh measured best for this kind (net_tune/win_<kind>: ramp|queue) is Smart's
# choice; nothing measured for the kind -> the profile's value as before. A value the user set
# wins; outside the Smart profile the file is not read. Same passes and route events as the rest.
_tuned_for() {
  [ "$(tr -d ' \t\r\n' 2>/dev/null < "$MODDIR/current_profile")" = smart ] || return 1
  case "$2" in wifi|mobile) : ;; *) return 1 ;; esac
  _tf_r="$(head -n 1 "${ASB_NT_DIR:-/data/adb/asb/net_tune}/win_$2" 2>/dev/null)"
  case "$_tf_r" in *\|*) : ;; *) return 1 ;; esac
  case "$1" in net_congestion) _tf_v="${_tf_r%%\|*}" ;; net_qdisc) _tf_v="${_tf_r#*\|}" ;; *) return 1 ;; esac
  case "$_tf_v" in ''|*[!a-z0-9_]*) return 1 ;; esac
  printf '%s' "$_tf_v"
}
_resolve_for() {
  _rk_base="$1"; _rk_kind="$2"
  _pick_for "$_rk_base" "$_rk_kind" && return 0
  _rk_v=""
  case "$_rk_kind" in
    wifi)   _rk_v="$(_cfg "${_rk_base}_wifi")" ;;
    mobile) _rk_v="$(_cfg "${_rk_base}_mobile")" ;;
  esac
  case "$_rk_v" in ''|auto) _rk_v="$(_cfg "$_rk_base")" ;; esac   # per-interface auto defers to the global key
  case "$_rk_v" in ''|auto) _tuned_for "$_rk_base" "$_rk_kind" && return 0 ;; esac
  printf '%s' "$_rk_v"
}

# Does this kernel take a per-route congestion algorithm? Probe once against the real
# default route: `ip route change ... congctl X` either works or errors out, and knowing
# which decides between genuinely simultaneous per-link algorithms and the global switch.
#
# Every route read here goes through `table all`. Android has no default route in the main
# table - each network lives in its own ("... dev rmnet_data2 table rmnet_data2") - so the
# probe that read `ip route show` found nothing, concluded the kernel had no per-route
# congctl, and every phone got the global switch plus a "NOT SUPPORTED by this kernel"
# verdict for whichever link wanted a different algorithm. The kernel was never asked.
# A default route learned from an IPv6 router announcement is left to the kernel (asb_net_routes.sh,
# _ra_route): it keeps the system-wide algorithm.
_defaults() { "$ASB_IP" route show table all 2>/dev/null | grep '^default' | grep -vE ' proto ra( |$)| expires '; }
# The interface the phone is using right now: the route the kernel picks for an outside
# address, through the ip rules. First default in table order is not that.
_active_dev() {
  "$ASB_IP" route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -1
}
_congctl_ok=""
_probe_congctl() {
  [ -n "$_congctl_ok" ] && return 0
  _congctl_ok=0
  _pall="$(_defaults)"
  # No route to ask (early boot, airplane mode, between networks): the kernel was not
  # asked, so nothing is known yet (fix131). Treating it as "no per-route congctl" filed
  # a lasting "unsupported" for the Wi-Fi key on a phone whose kernel does it fine - an
  # OP15 asbdiag printed "[N/A] net_congestion_wifi (no per-route congctl)" two lines
  # above "per-route congctl: SUPPORTED".
  [ -n "$_pall" ] || { _congctl_ok=unknown; return 0; }
  # Evidence first (fix136): a default route that already carries congctl is the kernel
  # having accepted one. The single probe below could still fail on a route that was being
  # torn down or had an attribute `ip route change` will not take back - and that one
  # failure filed Wi-Fi as unsupported again while asbdiag listed rmnet_data2 with
  # congctl=bbr (OP15, fix133 build).
  case "$_pall" in *" congctl "*) _congctl_ok=1; return 0 ;; esac
  _pc="$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)"
  [ -n "$_pc" ] || { _congctl_ok=unknown; return 0; }
  _pa="$(_active_dev)"
  # Up to three candidates, the active link's first; one that works decides.
  _pcands="$( { [ -n "$_pa" ] && printf '%s\n' "$_pall" | grep -E " dev $_pa( |\$)"
               printf '%s\n' "$_pall" | grep -vE ' dev (lo|dummy[^ ]*|ifb[^ ]*|vgate[^ ]*)( |$)'; } \
             | awk 'NF && !seen[$0]++' | head -3)"
  [ -n "$_pcands" ] || { _congctl_ok=unknown; return 0; }
  while IFS= read -r _pr; do
    [ -n "$_pr" ] || continue
    _pclean="$(printf '%s' "$_pr" | sed -e 's/ congctl [a-z0-9_]*//')"
    if "$ASB_IP" route change $_pclean congctl "$_pc" >/dev/null 2>&1; then
      _congctl_ok=1
      break
    fi
  done <<EOF
$_pcands
EOF
  return 0
}

# --- congestion control --------------------------------------------------------------
_cc_any=0
_probe_congctl
_avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)"

if [ "$_congctl_ok" = "1" ]; then
  # Per-route: WiFi and mobile each carry their own algorithm at the same time. No
  # switching, so nothing has to notice when the active link changes.
  for _cif in $(ls /sys/class/net 2>/dev/null); do
    case "$_cif" in lo|dummy*|sit*|ip6tnl*) continue ;; esac
    # Same carrier rule as the qdisc loop below: rmnet reports operstate "unknown" for
    # its whole life (it is a virtual link over the modem IPA path), so requiring "up"
    # silently excluded every mobile link and net_congestion_mobile was stored but never
    # applied - the V65 field log shows exactly that verdict. Accept "unknown" when the
    # IFF_UP flag bit says the link is live; "down" is still excluded either way.
    _ost="$(cat "/sys/class/net/$_cif/operstate" 2>/dev/null)"
    case "$_ost" in
      up) : ;;
      unknown)
        _fl="$(cat "/sys/class/net/$_cif/flags" 2>/dev/null)"
        case "$_fl" in ''|*[!0-9a-fAxX]*) continue ;; esac
        [ $(( _fl & 1 )) -eq 1 ] 2>/dev/null || continue
        ;;
      *) continue ;;
    esac
    _kind="$(_iface_kind "$_cif")"
    [ "$_kind" = "other" ] && continue
    _want="$(_resolve_for net_congestion "$_kind")"
    # auto resolves to the captured stock value rather than being skipped. Skipping meant
    # whatever ASB set at boot stayed put and got reported as "auto", which is how a stock
    # kernel with no bbr ended up showing bbr on the auto setting.
    case "$_want" in
      ''|auto)
        _want="$(grep -E '^STOCK_TCP_CC=' /data/adb/asb/net_stock.env 2>/dev/null \
                 | head -1 | sed 's/.*=//' | tr -d ' \r')"
        [ -n "$_want" ] || continue ;;
    esac
    case " $_avail " in
      *" $_want "*) : ;;
      *) _out="$_out cc[$_kind]=$_want-unavailable"; continue ;;
    esac
    _defaults | grep -E " dev $_cif( |\$)" | while IFS= read -r _crt; do
      _cclean="$(printf '%s' "$_crt" | sed -e 's/ congctl [a-z0-9_]*//')"
      "$ASB_IP" route change $_cclean congctl "$_want" >/dev/null 2>&1
    done
    _out="$_out cc[$_kind:$_cif]=$_want"
    _cc_any=1
  done
  # A kind with no live link this run keeps its last verdict - except "unsupported": that
  # was filed by a run that could not probe the kernel, and per-route congctl has just
  # worked, so the honest state is "waiting for a link" (fix136).
  for _pk in wifi mobile; do
    case "$_out" in *"cc[$_pk"*) continue ;; esac
    _pw="$(_resolve_for net_congestion "$_pk")"
    case "$_pw" in ''|auto) continue ;; esac
    # ...and a kind with no verdict at all yet (fix138): "no verdict recorded (apply has not
    # run)" was printed for Wi-Fi on a phone that applies on every boot and route change -
    # the apply ran, the link was never up.
    _pv="$(grep -m1 "^net_congestion_$_pk=" "${ASB_NET_RESULT:-/data/adb/asb/net_apply_result}" 2>/dev/null)"
    case "$_pv" in ''|*=unsupported) _out="$_out cc[$_pk]=$_pw-pending" ;; esac
  done
fi
# No global choice, but a per-link one may still need the global switch as fallback.
_global_fallback() {
  [ "$_congctl_ok" != "1" ] || return 0
  _act="$(_active_dev)"
  [ -n "$_act" ] || return 0
  _akind="$(_iface_kind "$_act")"
  _want="$(_resolve_for net_congestion "$_akind")"
  case "$_want" in
    ''|auto) : ;;
    *) case " $_avail " in
         *" $_want "*)
           # Name the kind, not "active": the verdict mapper keys on wifi/mobile,
           # and an anonymous token meant the badge stayed "not_applied" while the
           # link really did get its algorithm through the global switch.
           _sysctl_w net.ipv4.tcp_congestion_control "$_want" && \
             _out="$_out cc[$_akind:$_act]=$_want(global-fallback)" ;;
       esac ;;
  esac
}

# A new route (Wi-Fi rejoined, mobile data re-attached) arrives without our congctl;
# the route watcher calls this mode to put it back without redoing everything else.
# Plan N7: on a kernel without per-route congctl the per-link ramp reaches the link that just
# became active only through the global switch - which this mode skipped, so a Wi-Fi and a
# mobile choice were swapped only at boot. The fallback is one sysctl write, no route event.
if [ "$ASB_NET_MODE" = routes ]; then
  case "$(_cfg net_congestion)" in ''|auto) _global_fallback ;; esac
fi
[ "$ASB_NET_MODE" = routes ] && exit 0

# Global setting: the only option when the kernel has no congctl, and still the right
# thing to write when the user set one value for everything.
_cc="$(_cfg net_congestion)"
case "$_cc" in
  ''|auto)
    # Without per-route congctl the system-wide value is the per-link one of the link in use.
    [ "$_congctl_ok" != 1 ] || _stock_back STOCK_TCP_CC net.ipv4.tcp_congestion_control
    _global_fallback
    ;;
  *)
    case " $_avail " in
      *" $_cc "*)
        if _sysctl_w net.ipv4.tcp_congestion_control "$_cc"; then
          [ -e /proc/sys/net/ipv6/tcp_congestion_control ] && \
            _sysctl_w net.ipv6.tcp_congestion_control "$_cc"
          _out="$_out congestion=$_cc"
          # Per-link verdicts when the kernel cannot do per-route congctl: a kind whose
          # own request equals the value the whole system just got IS served - by the
          # global knob, which covers every connection including the modem's. A kind
          # asking for something different cannot be served on this kernel at all.
          # Staying silent filed both halves as "not_applied" on a phone where mobile
          # traffic genuinely ran the requested algorithm (OP15 field log, V65).
          # Unknown capability (no route to probe): no per-link verdict this run - the last
          # known one stays, and the link watcher re-applies once a network is up.
          if [ "$_congctl_ok" = "0" ]; then
            for _k2 in wifi mobile; do
              _k2want="$(_cfg "net_congestion_$_k2")"
              case "$_k2want" in ''|auto) continue ;; esac
              if [ "$_k2want" = "$_cc" ]; then
                _out="$_out cc[$_k2]=$_cc(global)"
              else
                _out="$_out cc[$_k2]=$_k2want-unsupported"
              fi
            done
          fi
        else
          _out="$_out congestion=FAILED"
        fi
        ;;
      *) _out="$_out congestion=$_cc-unavailable(have:${_avail:-none})" ;;
    esac
    ;;
esac

# --- TCP PMTUD black-hole recovery ------------------------------------------------------
# Independent of congestion and route windows. routes-only reconnect passes must not
# rewrite it; the full apply owns the one-shot baseline capture and exact stock restore.
if [ -f "$MODDIR/runtime/asb_net_mtu.sh" ]; then
  _mtu_out="$(sh "$MODDIR/runtime/asb_net_mtu.sh" apply 2>/dev/null)" || true
  [ -n "$_mtu_out" ] && _out="$_out $_mtu_out"
elif [ "$(_cfg net_mtu_probing)" = "on" ]; then
  _out="$_out mtu_probing=unavailable"
fi

# --- queue discipline ----------------------------------------------------------------- This
# one IS per-interface in the kernel, so WiFi and mobile get their own without any tricks.
#
# Pick a tc that can actually manage qdiscs, not merely answer to the name.
#
# Field log (CPH2745, V65): boot and route-watch contexts resolve `tc` to a limited
# applet from the root solution's bin dir, which answers every qdisc write with
# "invalid argument 'root' to 'command'" - while /system/bin/tc on the same phone is
# full iproute2 and works. Every boot-time apply failed; every WebUI apply succeeded,
# and the same card showed both. Prefer the system binary, make it prove it can read
# before trusting it with a write, and let a fixture inject its own. profile_core.sh
# resolves its own the same way.
_ASB_TC="${ASB_TC:-}"
if [ -z "$_ASB_TC" ]; then
  for _tcc in /system/bin/tc "$(command -v tc 2>/dev/null)"; do
    [ -n "$_tcc" ] && [ -x "$_tcc" ] || continue
    "$_tcc" qdisc show dev lo 2>/dev/null | grep -q qdisc && { _ASB_TC="$_tcc"; break; }
  done
fi
# ColorOS keeps its own htb tree on the active link (per-app limits) and puts it back after a root
# replace, so a root fq_codel never stayed there (owner OP15 and Ace 6 diags 18.12: live htb, FAIL).
# Keep the tree and give its leaf classes the queue instead: a leaf still on the kernel's default
# pfifo (or already on one of ours) gets it, a leaf the vendor chose is left alone. Prints the count.
_qd_htb_leaves() {
  _hl_n=0
  for _hl_c in $("$_ASB_TC" class show dev "$1" 2>/dev/null | awk '$1 == "class" && $2 == "htb" && / leaf / { print $3 }'); do
    case "$_hl_c" in *[!0-9a-f:]*|'') continue ;; esac
    _hl_k="$(printf '%s\n' "$3" | awk -v p="$_hl_c" '$1 == "qdisc" && index($0, " parent " p " ") { print $2; exit }')"
    case "$_hl_k" in ''|pfifo|bfifo|pfifo_fast|fq|fq_codel|cake) : ;; *) continue ;; esac
    [ "$_hl_k" = "$2" ] && { _hl_n=$((_hl_n + 1)); continue; }
    case "$2" in
      fq)       "$_ASB_TC" qdisc replace dev "$1" parent "$_hl_c" fq pacing >/dev/null 2>&1 ;;
      fq_codel) "$_ASB_TC" qdisc replace dev "$1" parent "$_hl_c" fq_codel target 5ms interval 100ms ecn >/dev/null 2>&1 ;;
      cake)     "$_ASB_TC" qdisc replace dev "$1" parent "$_hl_c" cake besteffort triple-isolate >/dev/null 2>&1 ;;
      *)        false ;;
    esac && _hl_n=$((_hl_n + 1))
  done
  echo "$_hl_n"
}
#
# net.core.default_qdisc accepts any name - it is just stored for interfaces that come up later
# - so writing "cake" on a kernel with no cake module succeeds and means nothing.
# Reporting that as ok while every interface reported "not applied" is a contradiction the user
# has to resolve themselves.
_qd="$(_cfg net_qdisc)"
_qd_tried=0
_qd_ok=0
_qd_noqueue=0
case "$_qd" in
  ''|auto) _stock_back STOCK_QDISC net.core.default_qdisc ;;
  *) _sysctl_w net.core.default_qdisc "$_qd" ;;
esac

if [ -n "$_ASB_TC" ]; then
  for _if in $(ls /sys/class/net 2>/dev/null); do
    case "$_if" in lo|dummy*|sit*|ip6tnl*) continue ;; esac
    # A name still carrying a printf template is a driver placeholder, not a link.
    # The IPA driver registers "rmnet_ipa%d" and the kernel keeps the literal name: it is
    # flagged UP, classifies as mobile, carries no traffic of its own, and tc refuses a
    # qdisc on it with an error none of the classifiers recognise - which filed the whole
    # mobile kind as failed while the real rmnet_data links were fine.
    case "$_if" in *%*) continue ;; esac
    # Accept "unknown" as well as "up" - rmnet never reports "up".
    #
    # operstate is only meaningful for devices with a carrier concept. rmnet is a virtual
    # interface over the modem and the kernel leaves it at "unknown" for its whole life,
    # so this check silently excluded every mobile link. A capture over three hours of
    # mobile-only use shows the result: net_qdisc stored, never applied, with the diag
    # reporting "waiting for a link" while the link was up and carrying 1.5 GB.
    #
    # IFF_UP in flags is the authoritative bit; operstate stays as a fast path for real
    # carriers. "down" is still excluded either way.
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
    _kind="$(_iface_kind "$_if")"
    [ "$_kind" = "other" ] && continue
    _want="$(_resolve_for net_qdisc "$_kind")"
    case "$_want" in ''|auto) continue ;; esac
    # Arguments matter as much as the name: fq_codel with default target is not the same
    # tuning as fq_codel at 5 ms, and cake without an isolation mode is barely cake.
    # Check the live qdisc before replacing it.
    #
    # A device diag reports "[FAIL] net_qdisc want: fq_codel live: failed" while section 5a
    # on the same report shows "qdisc in force: fq_codel". Both are right: the value was
    # already correct, and `tc qdisc replace` on an interface whose root qdisc cannot be
    # swapped returns non-zero anyway - so a phone in the desired state was recorded as a
    # failure, every pass, forever.
    #
    # Same class as the uclamp fast-path bug: acting without reading first, then judging the
    # outcome by the write instead of by the state. Read, and skip when there is nothing to
    # do - it removes the write, the retry and the false FAIL together.
    _qd_show="$("$_ASB_TC" qdisc show dev "$_if" 2>/dev/null)"
    # A vendor htb root: never replaced (see _qd_htb_leaves), its leaves take the queue.
    case "$_qd_show" in
      "qdisc htb "*)
        _qd_hl="$(_qd_htb_leaves "$_if" "$_want" "$_qd_show")"
        if [ "${_qd_hl:-0}" -gt 0 ] 2>/dev/null; then
          _qd_tried=$(( _qd_tried + 1 ))
          _qd_ok=$(( _qd_ok + 1 ))
          _out="$_out qdisc[$_kind:$_if]=$_want-in-htb:$_qd_hl"
        else
          _qd_noqueue=$(( _qd_noqueue + 1 ))
          _out="$_out qdisc[$_kind:$_if]=$_want-vendor-htb-unsupported"
        fi
        continue ;;
    esac
    if printf '%s\n' "$_qd_show" | grep -q "qdisc $_want "; then
      _qd_tried=$(( _qd_tried + 1 ))
      _qd_ok=$(( _qd_ok + 1 ))
      _out="$_out qdisc[$_kind:$_if]=$_want-already"
      continue
    fi
    # A noqueue link has no root qdisc to replace at all. rmnet_data* on current Qualcomm
    # kernels (SM8650/SM8850, Android 15/16) is flagged noqueue - the modem/IPA path owns
    # the packets - and tc answers "Operation not supported" to any attach attempt. That is
    # a property of the link, not a failed write: report it as unsupported (diag reads it
    # as N/A), never as a failure, and do not spend the tc call that can only refuse.
    case "$_qd_show" in
      *"qdisc noqueue"*)
        _qd_noqueue=$(( _qd_noqueue + 1 ))
        _out="$_out qdisc[$_kind:$_if]=$_want-noqueue-unsupported"
        continue ;;
    esac
    # Keep tc's own words: they are the only thing that distinguishes the six causes.
    #
    # The failure was reported as a bare "failed", which covers a kernel without the qdisc
    # compiled in, a missing module, a vendor stack that owns the root qdisc, a down
    # interface, and an SELinux denial - each needing a different response, and none of them
    # a module bug. Discarding stderr threw away the one sentence that tells them apart.
    _qd_err=""
    case "$_want" in
      fq)       _qd_err="$("$_ASB_TC" qdisc replace dev "$_if" root fq pacing 2>&1 >/dev/null)" ;;
      fq_codel) _qd_err="$("$_ASB_TC" qdisc replace dev "$_if" root fq_codel target 5ms interval 100ms ecn 2>&1 >/dev/null)" ;;
      cake)     _qd_err="$("$_ASB_TC" qdisc replace dev "$_if" root cake besteffort triple-isolate 2>&1 >/dev/null)" ;;
      *)        continue ;;
    esac
    # Classify once, here, where the message is still in hand.
    _qd_why=""
    case "$_qd_err" in
      *"Unknown qdisc"*|*"unknown qdisc"*)  _qd_why="kernel_lacks_qdisc" ;;
      *"Operation not supported"*|*"Not supported"*) _qd_why="iface_noqueue" ;;
      *"No such file"*|*"not found"*)       _qd_why="module_missing" ;;
      *"Operation not permitted"*|*"Permission denied"*) _qd_why="permission_or_selinux" ;;
      *"Cannot find device"*|*"does not exist"*) _qd_why="iface_absent" ;;
      *"Device or resource busy"*)          _qd_why="root_qdisc_owned" ;;
      # A limited applet (root-solution bin dir ahead of /system/bin in boot contexts)
      # rejects the grammar itself, not the qdisc: "invalid argument 'root' to 'command'".
      *"invalid argument"*)                 _qd_why="tc_binary_limited" ;;
      "")                                   _qd_why="" ;;
      *)                                    _qd_why="tc_error" ;;
    esac
    # Read back: tc accepts a qdisc the kernel has no module for and silently keeps the
    # old one, which is indistinguishable from success unless you look.
    _qd_tried=$(( _qd_tried + 1 ))
    # One fallback when the kernel simply lacks the qdisc we asked for.
    #
    # fq_codel needs sch_fq_codel; cake needs sch_cake. A kernel without them refuses and
    # the interface keeps pfifo_fast - no queue management at all, which is the outcome
    # the tweak exists to avoid. A field report shows exactly this on mobile: requested
    # fq_codel, got a tc error, and the link stayed on the default.
    #
    # fq is built into every Android kernel that has fq_codel as a module, and it gives
    # most of the latency benefit. Tried once, only for the two causes where a different
    # qdisc can help - a permission or ownership failure would fail identically.
    case "$_qd_why" in
      kernel_lacks_qdisc|module_missing)
        if [ "$_want" != "fq" ] && "$_ASB_TC" qdisc replace dev "$_if" root fq pacing 2>/dev/null; then
          _qd_why="fell_back_to_fq"
          _qd_err=""
        fi
        ;;
    esac
    # Verify against what was actually installed, not only what was asked for.
    #
    # When fq_codel is missing the fallback above installs fq and marks fell_back_to_fq.
    # The check below still grepped for "$_want" (fq_codel) in the tc output, found "fq",
    # and filed a working fallback as a failure: net_qdisc_mobile=failed in every report
    # on a kernel where the link was in fact running fq. The token now records fq, so the
    # report shows the qdisc that is live and why.
    _qd_live="$_want"
    [ "$_qd_why" = "fell_back_to_fq" ] && _qd_live="fq"
    if "$_ASB_TC" qdisc show dev "$_if" 2>/dev/null | grep -qw "$_qd_live"; then
      _qd_ok=$(( _qd_ok + 1 ))
      _out="$_out qdisc[$_kind:$_if]=$_qd_live"
    elif [ "$_qd_why" = "iface_noqueue" ]; then
      # tc refused because the link has no queue at all (the noqueue pre-check above covers
      # the common case; this catches kernels whose tc shows a different placeholder but
      # still answers "Operation not supported"). Same reporting as the pre-check: an
      # unsupported link, not a failed write - and no cooldown marker or failure-log line,
      # because there is nothing transient to retry and nothing left to diagnose.
      _qd_tried=$(( _qd_tried - 1 ))
      _qd_noqueue=$(( _qd_noqueue + 1 ))
      _out="$_out qdisc[$_kind:$_if]=$_want-noqueue-unsupported"
    else
      # Report the cause, not just the outcome.
      #
      # "not-applied" is where six investigations start and none of them should: five of
      # the six causes are facts about the device, and only one is worth a code change.
      # A phone whose kernel has no fq_codel will say so now instead of looking broken.
      _out="$_out qdisc[$_kind:$_if]=$_want-not-applied${_qd_why:+:$_qd_why}"
      # Cooldown: do not retry a refusal that cannot succeed, and log it once.
      #
      # Five of the six causes are properties of the device - no qdisc in the kernel, no
      # module, a vendor stack owning the root qdisc, SELinux. Retrying those on every
      # apply is a tc invocation that will fail identically, and appending the reason each
      # time turns the log into a wall of the same line.
      #
      # A marker per interface and want, cleared by the caller on a link event. That is the
      # only thing that can plausibly change the answer, which is exactly the audit's rule:
      # retry on link event or policy change, not on a timer.
      mkdir -p /data/adb/asb/qdisc_cool 2>/dev/null
      _qd_mark="/data/adb/asb/qdisc_cool/$(printf '%s' "${_if}_${_want}" | tr -c 'A-Za-z0-9_' '_')"
      if [ -f "$_qd_mark" ]; then
        _qd_logged=1
      else
        _qd_logged=0
        true > "$_qd_mark" 2>/dev/null
      fi
      # Keep the raw sentence too - the classifier above only knows the messages it has
      # seen, and an unrecognised one is exactly the case worth reading in full.
      if [ -n "$_qd_err" ] && [ "$_qd_logged" = "0" ]; then
        mkdir -p /data/adb/asb 2>/dev/null
        printf '%s if=%s want=%s why=%s err=%s\n' \
          "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$_if" "$_want" \
          "${_qd_why:-unclassified}" "$_qd_err" \
          >> /data/adb/asb/qdisc_failures.log 2>/dev/null || true
        # Bounded: the once-per-link marker is cleared on every real route change, so a
        # link the kernel always refuses adds a line per reconnect for the life of the
        # install. Forty lines is weeks of reconnects and still one screen in a diag.
        if [ "$(wc -l < /data/adb/asb/qdisc_failures.log 2>/dev/null || echo 0)" -gt 40 ] 2>/dev/null; then
          tail -n 40 /data/adb/asb/qdisc_failures.log > /data/adb/asb/qdisc_failures.log.tmp 2>/dev/null \
            && mv -f /data/adb/asb/qdisc_failures.log.tmp /data/adb/asb/qdisc_failures.log 2>/dev/null
        fi
      fi
    fi
  done
  # A per-link qdisc whose link was not up in this run and has no verdict yet is "waiting for
  # a link", not "apply has not run" (fix138). An earlier verdict is kept as before.
  for _pk in wifi mobile; do
    case "$_out" in *"qdisc[$_pk"*) continue ;; esac
    _pw="$(_cfg "net_qdisc_$_pk")"
    case "$_pw" in ''|auto) continue ;; esac
    grep -q "^net_qdisc_$_pk=" "${ASB_NET_RESULT:-/data/adb/asb/net_apply_result}" 2>/dev/null && continue
    _out="$_out qdisc[$_pk]=$_pw-pending"
  done
else
  _qd_tool=0
fi

# One verdict for the global key, derived from the interfaces.
case "$_qd" in
  ''|auto) : ;;
  *)
    if [ "${_qd_tool:-1}" = "0" ]; then
      # No working tc anywhere: not "pending" (no link will fix a missing tool) and not
      # "failed" (nothing was refused). The default_qdisc sysctl above still applied.
      _out="$_out qdisc=$_qd-unavailable"
    elif [ "$_qd_tried" = "0" ]; then
      if [ "${_qd_noqueue:-0}" -gt 0 ]; then
        # Every candidate link was noqueue (modem-owned): nothing here can ever take a
        # qdisc, so "pending" (waiting for a link) would be a lie that never resolves.
        _out="$_out qdisc=$_qd-unsupported"
      else
      # Nothing to apply it to yet (no tc, or no link up). The value is stored and will be
      # used by the next interface that appears - that is "pending", not "working".
      _out="$_out qdisc=$_qd-pending"
      fi
    elif [ "$_qd_ok" = "0" ]; then
      _out="$_out qdisc=$_qd-not-applied"
    else
      _out="$_out qdisc=$_qd"
    fi
    ;;
esac

# --- WiFi regulatory domain ------------------------------------------------------------ `cmd
# wifi force-country-code` is the supported way in.
_wc="$(_cfg wifi_country)"
if _has cmd; then
  case "$_wc" in
    ''|auto)
      if [ -f /data/adb/asb/wifi_cc_set ]; then
        cmd -w wifi force-country-code disabled >/dev/null 2>&1
        rm -f /data/adb/asb/wifi_cc_set 2>/dev/null
        _out="$_out wifi_country=released"
      fi
      ;;
    [A-Z][A-Z])
      if cmd -w wifi force-country-code enabled "$_wc" >/dev/null 2>&1; then
        mkdir -p /data/adb/asb 2>/dev/null
        echo "$_wc" > /data/adb/asb/wifi_cc_set 2>/dev/null
        _out="$_out wifi_country=$_wc"
      else
        _out="$_out wifi_country=FAILED"
      fi
      ;;
  esac
fi

# --- WiFi scan throttle -----------------------------------------------------------------
# Bluetooth link stability, when the user has asked for it.
#
# One user reports headphones dropping repeatedly where nobody else does, so this is not a
# module defect to fix for everyone - it is a device-specific fault ASB can help with, and
# only for whoever turns it on.
#
# Wi-Fi scanning is the first thing to try: the 2.4 GHz band and Bluetooth share an antenna
# on every phone, and a scan sweeps the whole band. An A2DP stream that misses its slot
# does not degrade, it disconnects. Throttling scans costs slower network discovery, which
# nobody notices.
#
# Forced on top of whatever wifi_scan_throttle says, because both want the same thing here
# and the stability request is the more specific one.
# Plan 4 L4: while Android Auto holds scan throttling off, ASB's own writers hand their value
# to it (given back when car mode ends) instead of switching throttling on under the car.
_aa_hold() {
  _aaf="${ASB_AA_DIR:-/data/adb/asb/aa_wifi}/active"
  [ -f "$_aaf" ] || return 1
  echo "$1" > "$_aaf" 2>/dev/null
}
_btls="$(_cfg bt_link_stability)"
case "$_btls" in
  stable)
    _aa_hold 1 || _asb_setting_put global wifi_scan_throttle_enabled 1 || true
    _out="$_out bt_link=stable"
    ;;
  *) : ;;
esac

_wt="$(_cfg wifi_scan_throttle)"
# Six rungs now, including a 30-minute battery rung and one that stops background scanning entirely.
#
# The old control was auto/0/1 - throttling on or off. Wi-Fi scanning is a real
# drain on a phone that sits in one place all day, and the framework exposes an
# interval, not just a switch, so the user can trade discovery speed for battery
# instead of choosing between two extremes.
#
#   0 - no background scanning at all (networks are found only when you look)
#   1 - every 10 minutes    2 - every 5 minutes (framework default)
#   3 - every 2 minutes     4 - unthrottled, the stock pre-throttle behaviour
#   5 - every 30 minutes    (explicit battery rung; slower discovery of new networks)
#
# Rung 0 sets the interval to a day rather than writing a disable flag Android does
# not have: scanning stops in practice and nothing needs a reboot to come back.
# wifi_scan_throttle_enabled is a BOOLEAN key - the framework reads it with getInt and
# every consumer checks == 1 or != 0 - and wifi_scan_interval_ms is a separate key that
# keeps whatever a previous rung left in it. The old "2|*)" branch wrote the rung number
# itself into the boolean ("2" is not a valid boolean: a getInt(...)==1 consumer reads it
# as disabled, so the shipped default 2 silently ran unthrottled - the status screen showed
# exactly that on the reference device) and never wrote the 5-minute interval rung 2
# promises, so a device coming from rung 0 kept a day-long interval with throttling "on".
# Both keys are now written together per rung, and verified by read-back: `settings put`
# returns 0 on some ROMs even when the value does not stick.
_wt_write() {
  if _aa_hold "$1"; then
    _asb_setting_put global wifi_scan_interval_ms "$2" || true
    _out="$_out scan_throttle=$_wt"
    return 0
  fi
  _asb_setting_put global wifi_scan_throttle_enabled "$1" || true
  _asb_setting_put global wifi_scan_interval_ms "$2" || true
  # The verdict is the boolean the framework reads. wifi_scan_interval_ms is written too, but
  # no framework consumer of it is confirmed, so it is reported as INFO, never as a PASS.
  if [ "$(settings get global wifi_scan_throttle_enabled 2>/dev/null)" = "$1" ]; then
    _out="$_out scan_throttle=$_wt scan_interval=info"
  else
    _out="$_out scan_throttle=FAILED"
  fi
}
case "$_wt" in
  0) _wt_write 1 86400000 ;;   # no background scanning at all
  1) _wt_write 1 600000 ;;     # every 10 minutes
  2) _wt_write 1 300000 ;;     # every 5 minutes - framework default
  3) _wt_write 1 120000 ;;     # every 2 minutes
  # unthrottled; interval reset so re-enabling is sane. bt_link_stability=stable (above) asked
  # for throttling on, and the more specific request wins here too.
  4) if [ "$_btls" = stable ]; then _wt_write 1 300000; else _wt_write 0 300000; fi ;;
  5) _wt_write 1 1800000 ;;    # every 30 minutes - explicit battery rung
  # auto (and anything unrecognised) leaves both keys alone, as the config contract says:
  # writing an unrecognised token into a boolean key is exactly the bug fixed above.
  *) : ;;
esac

# Route windows live in their own script: they need link measurement and a netlink
# watcher, which has nothing to do with the sysctl writes above.
if [ -x "$MODDIR/runtime/asb_net_routes.sh" ] || [ -f "$MODDIR/runtime/asb_net_routes.sh" ]; then
  _rt_out="$(sh "$MODDIR/runtime/asb_net_routes.sh" apply 2>/dev/null)"
  [ -n "$_rt_out" ] && printf '%s\n' "$_rt_out"
fi

# Active fallback is separate from route-window tuning. It owns no radio setting; the
# watcher only starts/stops after config has committed, while LPM remains the sole
# mobile_data_always_on writer.
if [ -f "$MODDIR/runtime/asb_wifi_fallback.sh" ]; then
  _rp="$(grep -E '^[[:space:]]*radio_policy_enable=' "$CONF" 2>/dev/null | head -1 | sed 's/.*=//' | tr -d ' \r')"
  MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_wifi_fallback.sh" reconcile >/dev/null 2>&1 || true

  # Hand the decision to Android instead of pulling the radio down.
  #
  # net_handover_active works by disabling Wi-Fi outright, because that is the only way a
  # shell script can force the default route to move. It works, and it is also visible and
  # blunt: a user reported the phone leaving a good network and rejoining a minute later,
  # which is exactly what that mechanism looks like from the outside.
  #
  # network_avoid_bad_wifi is the platform's own switch for the same intent - when Wi-Fi
  # stops passing validation, move the default route to mobile - except the system does the
  # switching, the radio stays associated, and it moves back on its own when the link
  # recovers. That is the Pixel quick-settings behaviour people ask for, and choosing the
  # active network directly needs a system API no module can reach.
  #
  # Only written when the user asked for it, and only ever restored to the value the device
  # had: this is a system setting other things may care about.
  # Derived from net_wifi_leave - the "unusable" rung and above.
  #
  # avoid_bad_wifi tells the framework to abandon a Wi-Fi link that has no working
  # internet. That is the same decision the ladder makes, so it follows the ladder
  # rather than being a fourth switch a user could set against it.
  _nwl="$(sed -n 's/^[[:space:]]*net_wifi_leave=//p' "$CONF" 2>/dev/null | head -1 | tr -d ' \r')"
  case "$_nwl" in
    unusable|aggressive) _abw=1 ;;
    *)                   _abw=0 ;;
  esac
  # The device's own value, kept in a file of its own (fix134). The profile runtime baseline
  # below is consumed by a Stock transition and is not replayed on uninstall, so a phone that
  # had picked "unusable" once kept network_avoid_bad_wifi=1 after going back to off - and
  # after removing the module. This file is restored the moment the rung drops below
  # unusable, and by uninstall.sh.
  _abw_prev=/data/adb/asb/avoid_bad_wifi.prev
  case "$_abw" in
    1)
      if [ ! -f "$_abw_prev" ]; then
        _abw_old="$(settings get global network_avoid_bad_wifi 2>/dev/null | tr -d ' \r')"
        case "$_abw_old" in null|*[!0-9]*) _abw_old="" ;; esac
        mkdir -p /data/adb/asb 2>/dev/null
        printf '%s\n' "$_abw_old" > "$_abw_prev" 2>/dev/null
      fi
      # Capture the device's own value before the first write, so uninstall puts back what
      # was there rather than a guess. The recorder is idempotent - a second capture of an
      # already-recorded key is ignored - so calling it on every apply is safe.
      command -v asb_profile_baseline_capture_setting >/dev/null 2>&1 && \
        asb_profile_baseline_capture_setting global network_avoid_bad_wifi || true
      if command -v asb_ledger_settings >/dev/null 2>&1; then
        asb_ledger_settings global network_avoid_bad_wifi 1 "user opted in" || true
      else
        settings put global network_avoid_bad_wifi 1 >/dev/null 2>&1 || true
      fi
      _out="$_out avoid_bad_wifi=on" ;;
    *)
      # Off means "as the device had it", not "force 0": put back the value recorded before
      # ASB's first write, if ASB wrote one (fix134).
      if [ -f "$_abw_prev" ]; then
        _abw_old="$(head -1 "$_abw_prev" 2>/dev/null | tr -dc '0-9')"
        if [ -n "$_abw_old" ]; then
          settings put global network_avoid_bad_wifi "$_abw_old" >/dev/null 2>&1 || true
        else
          settings delete global network_avoid_bad_wifi >/dev/null 2>&1 || true
        fi
        rm -f "$_abw_prev" 2>/dev/null
        _out="$_out avoid_bad_wifi=restored"
      else
        _out="$_out avoid_bad_wifi=off"
      fi ;;
  esac
  # The leave watcher runs on every rung, master or not (fix134); the master only decides
  # whether the cellular context is kept warm for the handover (asb_lpm.sh).
  case "$_nwl" in weak|unusable|aggressive) _wf=1 ;; *) _wf=0 ;; esac
  case "$_rp" in
    1) _out="$_out radio_policy=on wifi_fallback=$_wf" ;;
    *) _out="$_out radio_policy=off wifi_fallback=$_wf" ;;
  esac
fi

# Machine-readable result for the WebUI.
#
# Without this the UI can only show what the user picked, not what the kernel accepted - so
# asking for bbr on a stock kernel left the button lit as though it had worked.
_res="${ASB_NET_RESULT:-/data/adb/asb/net_apply_result}"
_res_new="$_res.new"
mkdir -p /data/adb/asb 2>/dev/null
{
  for _tok in $_out; do
    case "$_tok" in
      congestion=*-unavailable*)    printf 'net_congestion=unavailable\n' ;;
      congestion=FAILED)            printf 'net_congestion=failed\n' ;;
      congestion=*)                 printf 'net_congestion=ok\n' ;;
      cc\[wifi*-unavailable*)       printf 'net_congestion_wifi=unavailable\n' ;;
      cc\[wifi*-unsupported*)       printf 'net_congestion_wifi=unsupported\n' ;;
      cc\[wifi*-pending*)           printf 'net_congestion_wifi=pending\n' ;;
      cc\[wifi*)                    printf 'net_congestion_wifi=ok\n' ;;
      cc\[mobile*-unavailable*)     printf 'net_congestion_mobile=unavailable\n' ;;
      cc\[mobile*-unsupported*)     printf 'net_congestion_mobile=unsupported\n' ;;
      cc\[mobile*-pending*)         printf 'net_congestion_mobile=pending\n' ;;
      cc\[mobile*)                  printf 'net_congestion_mobile=ok\n' ;;
      qdisc=*-unavailable)          printf 'net_qdisc=unavailable\n' ;;
      qdisc=*-pending)              printf 'net_qdisc=pending\n' ;;
      qdisc=*-unsupported)          printf 'net_qdisc=unsupported\n' ;;
      qdisc=*-not-applied)          printf 'net_qdisc=failed\n' ;;
      qdisc=FAILED)                 printf 'net_qdisc=failed\n' ;;
      qdisc=*)                      printf 'net_qdisc=ok\n' ;;
      qdisc\[wifi*-unsupported*)           printf 'net_qdisc_wifi=unsupported\n' ;;
      qdisc\[wifi*-pending*)        printf 'net_qdisc_wifi=pending\n' ;;
      qdisc\[wifi*not-applied*)     printf 'net_qdisc_wifi=failed\n' ;;
      qdisc\[wifi*)                 printf 'net_qdisc_wifi=ok\n' ;;
      qdisc\[mobile*-unsupported*)         printf 'net_qdisc_mobile=unsupported\n' ;;
      qdisc\[mobile*-pending*)      printf 'net_qdisc_mobile=pending\n' ;;
      qdisc\[mobile*not-applied*)   printf 'net_qdisc_mobile=failed\n' ;;
      qdisc\[mobile*)               printf 'net_qdisc_mobile=ok\n' ;;
      wifi_country=FAILED)          printf 'wifi_country=failed\n' ;;
      wifi_country=*)               printf 'wifi_country=ok\n' ;;
      scan_interval=*)              printf 'wifi_scan_interval=info\n' ;;
      scan_throttle=FAILED)         printf 'wifi_scan_throttle=failed\n' ;;
      scan_throttle=*)              printf 'wifi_scan_throttle=ok\n' ;;
      route_tune=FAILED)          printf 'net_route_tune=failed\n' ;;
      route_tune=*)               printf 'net_route_tune=ok\n' ;;
      mtu_probing=FAILED|mtu_probing=restore-FAILED)
                                    printf 'net_mtu_probing=failed\n' ;;
      mtu_probing=unavailable)      printf 'net_mtu_probing=unavailable\n' ;;
      mtu_probing=on)               printf 'net_mtu_probing=ok\n' ;;
      mtu_probing=stock|mtu_probing=restored)
                                    printf 'net_mtu_probing=off\n' ;;
      radio_policy=on)            printf 'radio_policy_enable=ok\n' ;;
      radio_policy=*)             printf 'radio_policy_enable=off\n' ;;
      wifi_fallback=1)            printf 'net_handover_active=ok\n' ;;
      wifi_fallback=*)            printf 'net_handover_active=off\n' ;;

    esac
  done
} > "$_res_new" 2>/dev/null

# A run only sees the links that are up right now. Overwriting the whole file erased the
# verdicts for every other link kind, so the diag and the WebUI badge flipped a working
# feature to "no verdict recorded" whenever the last apply happened to run on a mobile-only
# link event (field report: net_qdisc_wifi live on wlan0 for weeks, reported as never
# applied). New verdicts win; a key this run did not touch keeps its last known state until
# its own next apply. A key the user returned to auto loses its verdict instead - a stale
# "ok" on an auto card would be a worse lie than none.
if [ -s "$_res" ]; then
  while IFS= read -r _old_line; do
    case "$_old_line" in ''|*[!A-Za-z0-9_=]*) continue ;; esac
    _old_key="${_old_line%%=*}"
    grep -q "^${_old_key}=" "$_res_new" 2>/dev/null && continue
    case "$(_cfg "$_old_key")" in ''|auto) continue ;; esac
    printf '%s\n' "$_old_line" >> "$_res_new"
  done < "$_res"
fi
# One line per key. A run that touches several interfaces of one kind emits a token per
# interface, and the mapper printed a verdict line for each - the field file carried
# net_qdisc_mobile four times over, and first-match readers (the diag) could disagree
# with last-match readers (the WebUI) about the same card. Keep the worst verdict of
# the set: a partially applied kind is not "ok".
awk -F= '
  { k=$1; v=$2
    r=(v=="failed")?1:(v=="unsupported")?2:(v=="unavailable")?3:(v=="pending")?4:(v=="ok")?5:6
    if (!(k in seen)) { seen[k]=r; val[k]=v; ord[++n]=k }
    else if (r < seen[k]) { seen[k]=r; val[k]=v } }
  END { for (i=1;i<=n;i++) print ord[i] "=" val[ord[i]] }
' "$_res_new" > "$_res_new.d" 2>/dev/null && mv "$_res_new.d" "$_res_new" || rm -f "$_res_new.d"
mv "$_res_new" "$_res" 2>/dev/null || { cat "$_res_new" > "$_res" 2>/dev/null; rm -f "$_res_new"; }

[ -n "$_out" ] && echo "net:$_out" || echo "net: nothing to apply (all auto)"
exit 0
