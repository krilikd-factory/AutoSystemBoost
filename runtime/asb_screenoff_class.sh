#!/system/bin/sh
# asb_screenoff_class.sh - say WHAT a screen-off stretch was, before anyone acts on it.
#
# P1-1 and P1-2 from the cross-device plan, in observe-only mode.
#
# Five full-day captures showed the same trap from different angles: the same phase label
# in the report can mean completely different physical work. An "idle" hour can be genuine
# deep sleep, or it can be Bluetooth playback, a VPN tunnel moving data, GNSS held by a
# cached app, or a phone on a charger. Treating those alike is how a night reference gets
# built from a media session, and how "the CPU policy failed" gets concluded from a current
# reading that was really the radio.
#
# This classifies and records. It changes no policy, restricts no app and writes no system
# node - deliberately, for a first release cycle. What it produces is evidence with a name
# on it, so the next decision has something honest to stand on.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
# ASB_SCREENOFF_*: host fixtures only; never set on a device.
OUT="${ASB_SCREENOFF_OUT:-/dev/.asb/screenoff_class}"
STATE="${ASB_SCREENOFF_HIST:-/data/adb/asb/screenoff_history}"
_has() { command -v "$1" >/dev/null 2>&1; }

_st() { grep -m1 "^$1=" "${ASB_SCREENOFF_STATE:-/dev/.asb/state}" 2>/dev/null | cut -d= -f2 | tr -d '"'; }

# --- inputs ----------------------------------------------------------------------------
_screen="$(dumpsys deviceidle get screen 2>/dev/null)"
case "$_screen" in *true*|*on*) exit 0 ;; esac   # screen on: nothing to classify

_awake="$(_st awake_pct_screenoff)"
case "$_awake" in ''|*[!0-9-]*) _awake=-1 ;; esac
_win="$(_st awake_window_min)"
case "$_win" in ''|*[!0-9]*) _win=0 ;; esac
_bconf="$(_st battery_window_confidence)"
case "$_bconf" in ''|*[!0-9]*) _bconf=0 ;; esac

# Charging first: it invalidates drain reasoning entirely, so nothing else matters.
_charging=0
for _p in ${ASB_SCREENOFF_SUPPLY:-/sys/class/power_supply}/*/online; do
  [ -r "$_p" ] || continue
  case "$(cat "$_p" 2>/dev/null)" in 1) _charging=1; break ;; esac
done

# Media: an audio session with the screen off is not idle, whatever the CPU is doing.
_media=0
if _has dumpsys; then
  # Only a live player's line ("AudioPlaybackConfiguration piid:.. state:started"). The event
  # history in the same dump keeps past starts, and "playing" matches field names - either
  # could label every screen-off stretch as media.
  dumpsys audio 2>/dev/null | grep -qE 'AudioPlaybackConfiguration .*state:started' && _media=1
fi

# Network: data moving over the mobile link or through a VPN tunnel means current tells you
# about the radio, not about CPU policy. A tunnel that is merely up is not that: proxy and
# DNS-filter apps keep tun0 up all day, and counting its presence labelled every night of
# such a phone "network" (18 of 24 classified field logs), so its stretches never served as
# a night reference and a quiet or a noisy night looked the same. The tunnel's own bytes
# decide now; an idle tunnel is still named in the reason.
_netd="${ASB_SCREENOFF_NET:-/sys/class/net}"
_tun=0
for _i in "$_netd"/tun* "$_netd"/ppp* "$_netd"/ipsec*; do
  [ -d "$_i" ] || continue
  # tunl0 is the kernel's own IPIP device, present and down on every phone built with it.
  case "${_i##*/}" in tunl*) continue ;; esac
  [ "$(cat "$_i/operstate" 2>/dev/null)" = down ] && continue
  _tun=1
done
# The baseline is this screen-off stretch's own (field log 16729). It used to be whatever the
# previous run left - an hour earlier, often in the previous stretch - so everything received
# while the screen was on in between counted as screen-off transfer and the stretch read
# "network". The baseline is stored with its time ("bytes epoch tunnel_bytes"); one taken
# before this stretch began (now - awake_window_min, the governor's measured screen-off window)
# is replaced, and this run only sets it. Without the governor's window, a baseline older than
# one classifier cadence (65 min) cannot be placed in the stretch and is replaced the same way.
_rxf="${ASB_SCREENOFF_RX:-/dev/.asb/screenoff_rx}"
# Byte counters in awk, not $(( )): Android's sh (mksh) does 32-bit arithmetic, so past
# 2 GiB received since boot the sum went negative, the saved value then failed the digit
# check, and "network" was never detected again until a reboot.
# ccmni*: MediaTek's mobile data links (fix122).
_rx1="$(cat "$_netd"/rmnet_data*/statistics/rx_bytes "$_netd"/ccmni*/statistics/rx_bytes 2>/dev/null | awk '{ s += $1 } END { printf "%.0f", s + 0 }')"
_trx1="$(cat "$_netd"/tun*/statistics/rx_bytes "$_netd"/ppp*/statistics/rx_bytes "$_netd"/ipsec*/statistics/rx_bytes 2>/dev/null | awk '{ s += $1 } END { printf "%.0f", s + 0 }')"
_now_rx="$(date +%s 2>/dev/null || echo 0)"
_prev=0; _prev_ts=0; _tprev=0
read -r _prev _prev_ts _tprev _rest 2>/dev/null < "$_rxf" || :
case "$_prev" in ''|*[!0-9]*) _prev=0 ;; esac
case "$_prev_ts" in ''|*[!0-9]*) _prev_ts=0 ;; esac
case "$_tprev" in ''|*[!0-9]*) _tprev=0 ;; esac
if [ "$_win" -gt 0 ] 2>/dev/null; then _stretch=$(( _now_rx - _win * 60 - 60 )); else _stretch=$(( _now_rx - 3900 )); fi
[ "$_prev_ts" -gt 0 ] 2>/dev/null && [ "$_prev_ts" -ge "$_stretch" ] 2>/dev/null || { _prev=0; _tprev=0; }
echo "$_rx1 $_now_rx $_trx1" > "$_rxf" 2>/dev/null
# A megabyte between samples is transfer, not keepalive chatter. Tunnelled data crosses the
# mobile link too, so a tunnel that moved data names the stretch even when both counters grew.
_mob=0; _tunx=0
awk -v a="$_rx1" -v b="$_prev" 'BEGIN { exit !(b > 0 && a - b > 1048576) }' && _mob=1
awk -v a="$_trx1" -v b="$_tprev" 'BEGIN { exit !(b > 0 && a - b > 1048576) }' && _tunx=1
_net=0; _netkind=none
if [ "$_tunx" = "1" ]; then _net=1; _netkind=tunnel
elif [ "$_mob" = "1" ]; then _net=1; _netkind=mobile
fi

# Noisy: something is holding the CPU awake and it is not one of the above.
#
# The same bar as every other screen-off awake verdict in ASB: asbdiag's "NOT suspending
# properly" (> 15), the capture's phase holders (> 15) and the phase table legend ("> 15% =
# something holds the CPU"). This said >= 25 on its own, so a stretch at 17-24% awake was a
# "quiet ... valid night reference" here while the report beside it called it held awake.
ASB_SCREENOFF_NOISY_AWAKE_PCT=15
_noisy=0
[ "$_awake" -gt "$ASB_SCREENOFF_NOISY_AWAKE_PCT" ] 2>/dev/null && _noisy=1

# Who it was. The wakelock watcher runs just before this script and keeps what every user app
# held since its previous pass (wakelock_hist: epoch|package|seconds). An app that held the CPU
# for 40 % of this stretch's awake time or more is the explanation; a field night read "19 % with
# nothing explaining it" while one app had held 36 of the 41 minutes.
_who=""; _whom=0
if [ "$_noisy" = 1 ] && [ "$_win" -ge 10 ] 2>/dev/null; then
  _wl="$(awk -F'|' -v from="$_stretch" -v aw="$((_win * _awake * 60 / 100))" '
    NF == 3 && $1 + 0 >= from && $2 ~ /^[A-Za-z0-9_.]+$/ { s[$2] += $3 }
    END { for (p in s) if (s[p] > m) { m = s[p]; b = p }
          if (m > aw) m = aw
          if (m >= 120 && m >= aw * 0.4) printf "%s %d", b, m / 60 }' "${ASB_SCREENOFF_WLHIST:-/data/adb/asb/wakelock_hist}" 2>/dev/null)"
  [ -n "$_wl" ] && { _who="${_wl% *}"; _whom="${_wl##* }"; }
fi

# --- classify --------------------------------------------------------------------------
#
# Order matters and is not arbitrary. Charging invalidates drain reasoning, so it wins.
# Media and network explain a high current that would otherwise look like a policy
# failure, so they outrank "noisy". Only when nothing explains the wakefulness is it
# genuinely unexplained - which is the one case worth investigating.
if   [ "$_charging" = "1" ]; then _class=charging; _why="on charger - excluded from drain adaptation"
elif [ "$_media" = "1" ];    then _class=media;    _why="audio session active - not idle, not a night reference"
elif [ "$_netkind" = "tunnel" ]; then _class=network; _why="VPN tunnel moved data - current reflects the radio"
elif [ "$_net" = "1" ];      then _class=network;  _why="active mobile transfer - current reflects the radio"
elif [ "$_awake" -lt 0 ] 2>/dev/null || [ "$_win" -lt 10 ] 2>/dev/null; then
  _class=unknown; _why="no measured screen-off window yet"
elif [ "$_noisy" = "1" ];    then _class=noisy
  if [ -n "$_who" ]; then _why="awake ${_awake}% - $_who held the CPU $_whom of $((_win * _awake / 100)) min"
  else _why="awake ${_awake}% with nothing explaining it"; fi
else                              _class=quiet;    _why="low awake, no media or network - valid night reference"
fi
# An idle tunnel does not name the stretch, but its keepalives are the first suspect when it
# reads noisy, so the reason says it is there.
[ "$_tun" = "1" ] && [ "$_class" != "network" ] && _why="$_why; VPN tunnel up, idle"

mkdir -p "$(dirname "$OUT")" "$(dirname "$STATE")" 2>/dev/null
{
  echo "class=$_class"
  echo "reason=$_why"
  echo "awake_pct=$_awake"
  echo "window_min=$_win"
  echo "battery_conf=$_bconf"
  echo "charging=$_charging"
  echo "media=$_media"
  echo "network=$_net"
  echo "network_kind=$_netkind"
  echo "tunnel=$_tun"
  echo "holder=$_who"
  echo "ts=$(date +%s 2>/dev/null || echo 0)"
} > "$OUT.tmp" 2>/dev/null && mv -f "$OUT.tmp" "$OUT" 2>/dev/null

# A short rolling history, so a pattern is visible without a full-day capture. Trimmed
# rather than appended forever: this is a hint for the next diagnosis, not an archive.
{
  echo "$(date +%s 2>/dev/null || echo 0)|$_class|$_awake|$_win"
  [ -f "$STATE" ] && head -47 "$STATE"
} > "$STATE.tmp" 2>/dev/null && mv -f "$STATE.tmp" "$STATE" 2>/dev/null

echo "screen-off: $_class - $_why"
exit 0
