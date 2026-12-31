#!/system/bin/sh
# asb_wakelock_watch.sh - name what is keeping the phone awake, and act only where it is safe.
#
# Six full-day captures put the same finding in front of us repeatedly: on some phones the
# CPU stays awake 73-84% of a screen-off night while every tuning knob in the module is
# already set correctly. No cap, profile or Doze level helps there, because the phone never
# reaches the state those settings govern. The drain is not the module's to fix by tuning -
# but it can be named, and a named cause is one the user can act on.
#
# Deliberately conservative about acting. A wakelock is held by an app that believes it
# needs one, and killing them wholesale is how a battery module becomes the reason an alarm
# did not ring or a message arrived an hour late. So: measure always, report always, and
# release only partial wakelocks held by user-installed packages, only while the screen has
# been off for a long stretch, and only when the user has switched it on.

case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
D="${ASB_WL_DIR:-/data/adb/asb}"
RSTATE="${ASB_WL_STATE:-/dev/.asb/state}"
STATE="$D/wakelock_top"
[ -f "$CONF" ] || exit 0

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]'
}
_has() { command -v "$1" >/dev/null 2>&1; }
if [ -f "$MODDIR/runtime/asb_appops.sh" ]; then
  . "$MODDIR/runtime/asb_appops.sh"
else
  asb_appops() { appops "$@"; }
fi

_wl_bs_read() {
  _br="$(dumpsys batterystats --charged 2>/dev/null)"
  case "$_br" in
    ''|*'Unknown option'*) dumpsys batterystats 2>/dev/null ;;
    *) cat <<EOF_WL_BR
$_br
EOF_WL_BR
       ;;
  esac
}
_WL_BSRAW=""
_WL_BSRAW_SET=""
_wl_bs_fetch() {
  [ -n "$_WL_BSRAW_SET" ] && return 0
  _WL_BSRAW="$(_wl_bs_read)"
  _WL_BSRAW_SET=1
}
_wl_bs_dump() {
  if [ -n "$_WL_BSRAW_SET" ]; then
    [ -n "$_WL_BSRAW" ] && cat <<EOF_WL_BSRAW
$_WL_BSRAW
EOF_WL_BSRAW
    return 0
  fi
  _wl_bs_read
}

# --- measure -------------------------------------------------------------------------
#
# /sys/kernel/debug/wakeup_sources is the kernel's own account and needs no permissions
# beyond root. active_since is what matters: a source held right now, and for how long.
asb_wl_snapshot() {
  _src="${ASB_WAKEUP_SOURCES:-/sys/kernel/debug/wakeup_sources}"
  [ -r "$_src" ] || { asb_wl_snapshot_class; return $?; }
  mkdir -p "$D" 2>/dev/null
  # Columns vary between kernels; find active_since by header rather than by position,
  # because assuming column 7 is how this breaks silently on the next SoC.
  awk 'NR==1 {
         for (i = 1; i <= NF; i++) {
           if ($i == "name")          n = i;
           if ($i == "active_since")  a = i;
           if ($i == "active_count")  c = i;
         }
         next
       }
       n && a && $a + 0 >= 5000 {   # the five seconds of the class reader below
         printf "%s|%s|%s\n", $n, $a, (c ? $c : 0)
       }' "$_src" 2>/dev/null | sort -t'|' -k2 -rn | head -12 > "$STATE" 2>/dev/null
  _wl_src debugfs
  [ -s "$STATE" ]
}
# Which reader wrote the list: the two kernel ones give the hold that is running, batterystats
# a total since the last unplug. The report must not divide the first by the times taken.
_wl_src() { echo "$1" > "$STATE.src" 2>/dev/null; }
# The same three columns from /sys/class/wakeup where debugfs is not exposed (an OP15 build:
# the list then came from batterystats alone, totals since the last unplug and never "held
# right now"). active_time_ms is how long a source has been held at this moment, 0 when it is
# not. One grep over the class, once a pass; a source that goes away mid-read is stepped over.
#
# Only a hold of five seconds or more counts. Something is always active for a few
# milliseconds at the moment of an hourly pass - the pass runs because the phone is awake -
# and a list made of that alone replaced the batterystats totals, the Wi-Fi multicast row
# with them: one row "held 4 ms" where four rows of minutes had stood. With nothing held that
# long the read fails and batterystats is the list, as before this reader existed.
asb_wl_snapshot_class() {
  _cls="${ASB_WAKEUP_CLASS:-/sys/class/wakeup}"
  [ -d "$_cls" ] || return 1
  mkdir -p "$D" 2>/dev/null
  ( cd "$_cls" 2>/dev/null || exit 1
    grep -H '' wakeup*/name wakeup*/active_time_ms wakeup*/active_count 2>/dev/null ) | awk '
      { i = index($0, ":"); j = index($0, "/"); if (!i || !j || j > i) next
        id = substr($0, 1, j - 1); f = substr($0, j + 1, i - j - 1); v = substr($0, i + 1)
        if (f == "name") nm[id] = v
        else if (f == "active_time_ms") at[id] = v + 0
        else if (f == "active_count") ac[id] = v + 0 }
      END {
        for (id in nm) if (nm[id] != "" && at[id] >= 5000) {
          n = nm[id]; gsub(/[|]/, "_", n); printf "%s|%d|%d\n", n, at[id], ac[id] }
      }' | sort -t'|' -k2 -rn | head -12 > "$STATE" 2>/dev/null
  _wl_src class
  [ -s "$STATE" ]
}

# --- act -----------------------------------------------------------------------------
#
# Only ever partial wakelocks from third-party packages. Never a kernel source, never a
# system one: those are the modem, the display, the alarm timer and the sensors, and a
# module that releases them is breaking the phone rather than saving power.
# WiFi multicast is its own problem, and a bigger one than any single app wakelock.
#
# A multicast lock tells the Wi-Fi chip to receive packets addressed to the whole network,
# not just to this phone - so the radio cannot enter its low-power filter mode. On the
# capture that prompted this it was held 11 minutes out of 60, more than five times the
# next holder, by an app doing device discovery in the background.
#
# Casting, printer discovery and some smart-home apps genuinely need it WHILE IN USE. None
# of them need it with the screen off for the better part of an hour, which is the only
# case this touches.
# Limit multicast for apps that are not being used.
#
# The report-only version named the holder and stopped there, on the grounds that casting
# and printer discovery genuinely need this while in use. That reasoning still holds - but
# a capture now shows 35 minutes of multicast wakelock in a single session, on a phone
# whose owner reported the battery going faster. A multicast lock keeps the Wi-Fi chip
# receiving every packet on the network instead of just its own, so the radio cannot enter
# its low-power filter mode for as long as it is held.
#
# The same three conditions as the GPS trim, for the same reason: user-installed app, its
# process CACHED, screen off. An app being looked at is never touched, and neither is a
# system component. Recorded per package so it is undone on uninstall.
# Multicast ledger: package|first_seen|last_seen|original_mode. Legacy package-only
# entries remain readable and acquire a fresh observation window instead of being orphaned.
# There is no TTL worker: expiry and foreground release run on the existing watcher pass.
_wl_mc_line() {
  [ -s "$D/multicast_restricted" ] || return 1
  awk -F'|' -v p="$1" '$1 == p { print; exit }' "$D/multicast_restricted" 2>/dev/null
}
_wl_mc_mode() {
  _mcm="$(asb_appops get "$1" WIFI_MULTICAST 2>/dev/null | grep -v 'Uid mode' \
    | sed -n 's/.*WIFI_MULTICAST: \([a-z_]*\).*/\1/p' | head -1)"
  printf '%s' "${_mcm:-default}"
}
_wl_mc_release() {
  _mcr="$(_wl_mc_line "$1")" || return 0
  _mco="$(printf '%s' "$_mcr" | cut -d'|' -f4)"
  case "$_mco" in allow|default) : ;; *) _mco=default ;; esac
  # Never overwrite another owner's newer mode. If ASB's ignore is gone, the entry is
  # already released; if it is still ours, hand back the exact recorded original.
  if [ "$(_wl_mc_mode "$1")" = ignore ]; then
    asb_appops set "$1" WIFI_MULTICAST "$_mco" >/dev/null 2>&1 || return 1
  fi
  awk -F'|' -v p="$1" 'NF >= 4 && $1 != p { print }' "$D/multicast_restricted" 2>/dev/null > "$D/multicast_restricted.tmp" 2>/dev/null
  if [ -s "$D/multicast_restricted.tmp" ]; then
    mv -f "$D/multicast_restricted.tmp" "$D/multicast_restricted" 2>/dev/null
  else
    rm -f "$D/multicast_restricted.tmp" "$D/multicast_restricted" 2>/dev/null
  fi
  echo "wakelock: $1 multicast restored to $_mco (in use, policy off, or no qualifying observation for 20 min)"
  return 0
}

asb_wl_relax_multicast() {
  _act="${1:-0}"
  _has dumpsys || return 0
  MC="$D/wakelock_multicast"
  _mc_now="$(date +%s 2>/dev/null)"
  case "$_mc_now" in ''|*[!0-9]*) _mc_now=0 ;; esac

  # com.google.android.gms is privileged/system, so it is absent from the third-party holder
  # map (pm list packages -3 -U) and a GMS multicast lock otherwise resolves to no package and
  # is bucketed "system" below - never limited, even when held all night with the screen off.
  # Make GMS, and only GMS, resolvable here so a cached GMS multicast holder runs through the
  # same limiter as a user app: the casting/printing/mDNS grace list, the 10-minute discovery
  # window, restore-on-use and the 20-minute TTL all still apply to it unchanged. No other
  # system component is made actionable. Fail-closed: with no pm, GMS not installed, or GMS
  # already in the map, nothing is added and stock behaviour stands.
  if _has pm; then
    case " $_map " in
      *" com.google.android.gms"*) : ;;
      *)
        _mc_gms="$(pm list packages -U com.google.android.gms 2>/dev/null \
          | sed -n 's/^package:com\.google\.android\.gms uid:\([0-9][0-9]*\).*/\1 com.google.android.gms/p' | head -1)"
        case "$_mc_gms" in
          [0-9]*" com.google.android.gms") _map="$(printf '%s\n' "$_map" "$_mc_gms")" ;;
        esac ;;
    esac
  fi

  # Read the current holders once. An aged entry with a holder still present is refreshed
  # below, not restored and immediately restricted again; TTL expires only after the
  # qualifying observation itself has been absent for twenty minutes.
  _mc_wifi="$(dumpsys wifi 2>/dev/null)"
  _mc_uids="$(printf '%s\n' "$_mc_wifi" \
    | sed -n 's/.*Multicaster{.* uid=\([0-9][0-9]*\).*/\1/p' | sort -u)"
  _mc_current=""
  for _u in $_mc_uids; do
    _pl="$(printf '%s\n' "$_map" | awk -v u="$_u" '$1 == u { print $2 }')"
    for _p in $_pl; do
      case " $_mc_current " in *" $_p "*) ;; *) _mc_current="$_mc_current $_p" ;; esac
    done
  done

  # Reevaluate entries even when the package is not a holder in this snapshot. The old
  # package-only ledger kept denying multicast until uninstall, including after the app
  # became visible or all qualifying evidence disappeared.
  if [ -s "$D/multicast_restricted" ] && _has appops; then
    rm -f "$D/multicast_restricted.keep" 2>/dev/null
    while IFS='|' read -r _mrp _mrf _mrl _mro; do
      case "$_mrp" in ''|*[!A-Za-z0-9_.]*) continue ;; esac
      case "${_mrl:-}" in ''|*[!0-9]*) _mrl="$_mc_now" ;; esac
      _mr_release=0
      [ "$_act" = 1 ] || _mr_release=1
      if [ "$_mc_now" -gt 0 ] && [ "$_mrl" -gt 0 ] && [ $((_mc_now - _mrl)) -ge 1200 ]; then
        case " $_mc_current " in *" $_mrp "*) : ;; *) _mr_release=1 ;; esac
      fi
      if _wl_in_use "$_mrp" || _wl_fgs_running "$_mrp"; then _mr_release=1; fi
      if [ "$_mr_release" = 1 ]; then
        # A failed restore must keep both the ledger and the last-seen evidence: dropping
        # the record here would leave ASB's ignore in force with no way to undo it later.
        _wl_mc_release "$_mrp" || \
          printf '%s|%s|%s|%s\n' "$_mrp" "${_mrf:-$_mc_now}" "$_mrl" "${_mro:-default}" >> "$D/multicast_restricted.keep"
      else
        printf '%s|%s|%s|%s\n' "$_mrp" "${_mrf:-$_mc_now}" "$_mrl" "${_mro:-default}" >> "$D/multicast_restricted.keep"
      fi
    done < "$D/multicast_restricted"
    if [ -s "$D/multicast_restricted.keep" ]; then
      mv -f "$D/multicast_restricted.keep" "$D/multicast_restricted" 2>/dev/null
    else
      rm -f "$D/multicast_restricted.keep" "$D/multicast_restricted" 2>/dev/null
    fi
  fi

  # Hours included. The old parse took "^([0-9]*)m" and read "1h 2m" as nothing at all -
  # so the worst case, multicast held for over an hour, was the one case never reported.
  _mcs="$(_wl_bs_dump | awk "$_WL_DUR_AWK"'
    /Total WiFi Multicast wakelock time:/ { s = $0; sub(/.*time: /, "", s); print dur(s); exit }')"
  case "$_mcs" in ''|*[!0-9]*) _mcs=0 ;; esac
  mkdir -p "$D" 2>/dev/null
  echo "total|$_mcs" > "$MC.tmp" 2>/dev/null || return 0
  # Holders right now. WifiMulticastLockManager prints each as "Multicaster{tag uid=10123}";
  # the old sed expected a package name after the uid and captured an empty string, so
  # the trim below never had a candidate. Resolved by uid like the CPU wakelocks.
  for _u in $_mc_uids; do
    _pl="$(printf '%s\n' "$_map" | awk -v u="$_u" '$1 == u { print $2 }')"
    if [ -z "$_pl" ]; then
      # A system component (Nearby, the cast receiver, the framework). Named, never touched.
      echo "uid $_u|system" >> "$MC.tmp"
      continue
    fi
    for _p in $_pl; do
      _mc_line="$(_wl_mc_line "$_p")"
      if [ -n "$_mc_line" ]; then
        _v=restricted
        _mc_first="$(printf '%s' "$_mc_line" | cut -d'|' -f2)"
        _mc_orig="$(printf '%s' "$_mc_line" | cut -d'|' -f4)"
        # A ROM reset is re-asserted only while fresh cached-holder evidence remains.
        _mc_reapplied=0
        if [ "$(_wl_mc_mode "$_p")" != ignore ]; then
          asb_appops set "$_p" WIFI_MULTICAST ignore >/dev/null 2>&1 || true
          _mc_reapplied=1
        fi
        if [ "$(_wl_mc_mode "$_p")" = ignore ]; then
          [ "$_mc_reapplied" = 0 ] || echo "wakelock: $_p had WIFI_MULTICAST reset by the system - denial re-applied"
          awk -F'|' -v p="$_p" 'NF >= 4 && $1 != p { print }' "$D/multicast_restricted" 2>/dev/null > "$D/multicast_restricted.tmp" 2>/dev/null
          printf '%s|%s|%s|%s\n' "$_p" "${_mc_first:-$_mc_now}" "$_mc_now" "${_mc_orig:-default}" >> "$D/multicast_restricted.tmp"
          mv -f "$D/multicast_restricted.tmp" "$D/multicast_restricted" 2>/dev/null
        else
          _v=report
          _wl_mc_release "$_p" || true
        fi
      else
        # Casting, printing and local-device control need multicast the moment the user
        # opens them; breaking those is a worse outcome than the battery cost.
        case "$_p" in
          *cast*|*chromecast*|*printer*|*print*|*dlna*|*upnp*|*smartthings*|\
          *homeassistant*|*miio*|*tuya*|*yeelight*|*sonos*|*spotify*) _v=protected ;;
          *)
            # Only a CACHED process: an app the user is looking at, listening to or that
            # runs a foreground service is never touched.
            _labs="$(_wl_lru_labels "$_p")"
            case "$_labs" in
              '') _v=report; [ -n "$_lru" ] && _v=cached ;;
              *)  _v=cached
                  for _l in $_labs; do case "$_l" in cch*|cac*) : ;; *) _v=in_use ;; esac; done ;;
            esac
            # Ten minutes of held multicast is well past discovery and into "something
            # forgot to release it". Below that, leave it alone.
            if [ "$_v" = cached ]; then
              _v=report
              if [ "$_act" = 1 ] && [ "$_mcs" -ge 600 ] && _has appops; then
                _mc_orig="$(_wl_mc_mode "$_p")"
                # An ignore already owned by the user/another tool is never adopted.
                if [ "$_mc_orig" != ignore ] && asb_appops set "$_p" WIFI_MULTICAST ignore >/dev/null 2>&1 \
                   && [ "$(_wl_mc_mode "$_p")" = ignore ]; then
                  printf '%s|%s|%s|%s\n' "$_p" "$_mc_now" "$_mc_now" "$_mc_orig" >> "$D/multicast_restricted"
                  echo "wakelock: $_p held multicast while cached - limited; restored on use, policy off, or after 20 min without qualifying observations"
                  _v=restricted
                fi
              fi
            fi ;;
        esac
      fi
      echo "$_p|$_v" >> "$MC.tmp"
    done
  done
  mv -f "$MC.tmp" "$MC" 2>/dev/null
  return 0
}

# --- rank apps by the CPU time they kept awake ----------------------------------------
#
# The parsers this replaces matched the formats of an older Android and found nothing on
# a current one. dumpsys power writes the holder as "(uid=10493 pid=20367)", not as a
# package in brackets, and batterystats writes "Wake lock u0a493 PedometerLib:tag: ..." -
# the old sed took "PedometerLib" for a package name. A capture with wakelock_action=1
# shows PedometerLib holding the CPU for minutes at a time, LONG-flagged, and the watcher
# never once acted or reported: every candidate failed the third-party check because it
# was a tag, not a package. A switch that does nothing while saying it is on is worse than
# no switch.
#
# Holders are now resolved by uid. Jobs run by the system on an app's behalf carry the
# app's uid in their WorkSource, so a JobScheduler lock is charged to the app that asked
# for it rather than to uid 1000. The map comes from `pm list packages -3 -U`, which also
# makes "third-party only" a property of the data instead of a substring test.
APPS="$D/wakelock_apps"

# Duration "1d 2h 3m 4s 5ms (..." -> seconds. Shared by every batterystats parse here.
_WL_DUR_AWK='
function dur(s,  n, t, i, v, tot) {
  tot = 0; n = split(s, t, " ")
  for (i = 1; i <= n; i++) {
    v = t[i]
    if (v ~ /^\(/) break
    if (v ~ /^[0-9]+d$/) tot += (v + 0) * 86400
    else if (v ~ /^[0-9]+h$/) tot += (v + 0) * 3600
    else if (v ~ /^[0-9]+m$/) tot += (v + 0) * 60
    else if (v ~ /^[0-9]+s$/) tot += v + 0
  }
  return tot
}'

# Adjustment labels of every process the package runs ("fg", "vis", "prcp", "cch+"...).
_wl_lru_labels() {
  [ -n "$_lru" ] || return 0
  printf '%s\n' "$_lru" | awk -v p="$1" '
    { for (i = 3; i <= NF; i++) if (index($i, ":" p "/") || index($i, ":" p ":")) { print $2; break } }'
}

_wl_pkgmap() {
  pm list packages -3 -U 2>/dev/null \
    | sed -n 's/^package:\([^ ]*\) uid:\([0-9]*\).*/\2 \1/p'
}

# uid -> seconds held since batterystats last reset (the last unplug), summed over tags.
_wl_bs_uid_secs() {
  if [ -n "${_WL_BS_SET:-}" ]; then
    [ -n "$_WL_BS" ] && printf '%s\n' "$_WL_BS"
    return 0
  fi
  _wl_bs_dump | awk "$_WL_DUR_AWK"'
    /^[ \t]*Wake lock u[0-9]+a[0-9]+ / {
      u = $3; sub(/^u/, "", u); split(u, p, "a")
      uid = p[1] * 100000 + 10000 + p[2]
      s = $0; sub(/^[ \t]*Wake lock [^ ]+ /, "", s)
      if (!match(s, /: [0-9]/)) next
      tag = substr(s, 1, RSTART - 1)
      d = dur(substr(s, RSTART + 2))
      k = uid SUBSEP tag
      if (d > best[k]) best[k] = d
    }
    END { for (k in best) { split(k, q, SUBSEP); sum[q[1]] += best[k] }
          for (u in sum) if (sum[u] > 0) print u, sum[u] }'
}

_wl_bs_load() {
  _WL_BS="$(_wl_bs_uid_secs)"
  _WL_BS_SET=1
}

WLHIST="$D/wakelock_hist"
WLBASE="$D/wakelock_hist_base"
_wl_hist_update() {
  [ -n "${_WL_BS_SET:-}" ] && [ -n "$_map" ] || return 0
  mkdir -p "$D" 2>/dev/null
  _hn="$(date +%s 2>/dev/null)"
  case "$_hn" in ''|*[!0-9]*) return 0 ;; esac
  printf '%s\n' "$_WL_BS" | ASB_WL_MAP="$_map" awk -v bf="$WLBASE" -v now="$_hn" -v hf="$WLHIST.add" -v nb="$WLBASE.new" '
    BEGIN {
      n = split(ENVIRON["ASB_WL_MAP"], a, "\n")
      for (i = 1; i <= n; i++) if (split(a[i], b, " ") == 2) pkg[b[1]] = (pkg[b[1]] ? pkg[b[1]] "," : "") b[2]
      while ((getline ln < bf) > 0) { if (split(ln, f, " ") == 2 && f[2] ~ /^[0-9]+$/) base[f[1]] = f[2] + 0 }
      printf "" > hf; printf "" > nb
    }
    NF == 2 && ($1 in pkg) && $2 ~ /^[0-9]+$/ {
      c = $2 + 0; np = split(pkg[$1], pa, ",")
      for (i = 1; i <= np; i++) {
        p = pa[i]; d = (p in base && c >= base[p]) ? c - base[p] : c
        if (d > 0) printf "%d|%s|%d\n", now, p, d >> hf
        printf "%s %d\n", p, c >> nb
      }
    }' 2>/dev/null || { rm -f "$WLHIST.add" "$WLBASE.new"; return 0; }
  mv -f "$WLBASE.new" "$WLBASE" 2>/dev/null
  _hc=$((_hn - ${ASB_WL_HIST_DAYS:-7} * 86400))
  { cat "$WLHIST" 2>/dev/null; cat "$WLHIST.add" 2>/dev/null; } \
    | awk -F'|' -v cut="$_hc" 'NF == 3 && $1 ~ /^[0-9]+$/ && $1 >= cut && $2 ~ /^[A-Za-z0-9_.]+$/ && $3 ~ /^[0-9]+$/' \
    | tail -n 3000 > "$WLHIST.tmp" 2>/dev/null && mv -f "$WLHIST.tmp" "$WLHIST" 2>/dev/null
  rm -f "$WLHIST.add" "$WLHIST.tmp" 2>/dev/null
  [ -s "$WLHIST" ] || rm -f "$WLHIST" 2>/dev/null
  return 0
}
_wl_hist_sum() {
  _hs="$(date +%s 2>/dev/null)"
  case "$_hs" in ''|*[!0-9]*) return 0 ;; esac
  awk -F'|' -v cut="$((_hs - ${ASB_WL_HIST_DAYS:-7} * 86400))" 'NF == 3 && $1 >= cut { s[$2] += $3 } END { for (p in s) if (s[p] > 0) print p, s[p] }' "$WLHIST" 2>/dev/null
}

# uids holding a partial wakelock right now that the framework has flagged LONG (> 1 min).
_wl_lock_age_s() {
  dumpsys power 2>/dev/null | awk -v u="$1" '
    /DISABLED/ { next }
    /PARTIAL_WAKE_LOCK/ && index($0, "uid=" u " ") {
      if (!match($0, /ACQ=-[0-9hms]+/)) next
      t = substr($0, RSTART + 5, RLENGTH - 5); s = 0; n = ""
      for (i = 1; i <= length(t); i++) {
        c = substr(t, i, 1)
        if (c ~ /[0-9]/) { n = n c; continue }
        if (c == "h") s += n * 3600
        else if (c == "m" && substr(t, i + 1, 1) == "s") { i++; n = "" ; continue }
        else if (c == "m") s += n * 60
        else if (c == "s") s += n
        n = ""
      }
      if (best == "" || s < best) best = s
    }
    END { if (best != "") print best }'
}
_wl_uid_of() { printf '%s\n' "$_map" | awk -v p="$1" '$2 == p { print $1; exit }'; }
_wl_fit_set_at() {
  _sa="$(grep "^$1|" "$2" 2>/dev/null | tail -1 | cut -d'|' -f"$3")"
  case "$_sa" in ''|*[!0-9]*) echo 0 ;; *) echo "$_sa" ;; esac
}
_wl_held_since_set() {
  _hu="$(_wl_uid_of "$1")"
  [ -n "$_hu" ] || return 1
  _ha="$(_wl_lock_age_s "$_hu")"
  case "$_ha" in ''|*[!0-9]*) return 1 ;; esac
  [ "$2" -gt 0 ] 2>/dev/null || return 1
  _hn="$(date +%s 2>/dev/null || echo 0)"
  [ "$_ha" -lt $((_hn - $2)) ] 2>/dev/null
}
_wl_power_long_uids() {
  dumpsys power 2>/dev/null | awk '
    # A DISABLED lock is one PowerManager no longer honours (app-op, idle, standby): it
    # does not hold the CPU, so it is not a holder.
    /DISABLED/ { next }
    /PARTIAL_WAKE_LOCK/ && / LONG / {
      uid = ""
      if (match($0, /\(uid=[0-9]+/)) uid = substr($0, RSTART + 5, RLENGTH - 5) + 0
      if (uid < 10000) {
        if (match($0, /WorkChain\{\([0-9]+/)) uid = substr($0, RSTART + 11, RLENGTH - 11) + 0
        else if (match($0, /WorkSource\{[0-9]+/)) uid = substr($0, RSTART + 11, RLENGTH - 11) + 0
      }
      if (uid >= 10000) print uid
    }' | sort -u
}

# 0 when the package has a process the user can see or hear (foreground, visible,
# perceptible - a playing player, a navigation app, a step counter with its notification).
# Those are never restricted, whatever they hold.
_wl_in_use() {
  [ -n "$_lru" ] || return 0
  _labs="$(_wl_lru_labels "$1")"
  [ -n "$_labs" ] || return 1
  for _l in $_labs; do
    case "$_l" in cch*|cac*|svcb|svc|prev|empt*) : ;; *) return 0 ;; esac
  done
  return 1
}

# Notification-bearing and tracking apps. An authenticator or a messenger that cannot wake
# is worse than a warm phone; a fitness tracker that cannot wake silently loses the user's
# steps, which is the very thing it is installed for.
_wl_protected() {
  # Package identifiers rarely contain the literal word `messaging`: WhatsApp, Telegram
  # and Signal are examples in real wake traces. These apps are notification-bearing, so
  # never auto-restrict them here; a user can still manage them directly in Android Settings.
  case "$1" in
    *authenticator*|*.auth.*|*.otp.*|*.mfa.*|*passkey*|\
    *dialer*|*.mms*|*messaging*|*whatsapp*|*telegram*|*signal*|*viber*|\
    *line*|*discord*|*slack*|*matrix*|*threema*|*wechat*|*kakao*|\
    *clock*|*alarm*|\
    *health*|*fitness*|*pedometer*|*fitbit*|*garmin*|*strava*|*wear*|*watch*|*band*) return 0 ;;
    # Messengers, calls and mail whose package id carries none of the words above (fix136).
    # A field capture had Signal - org.thoughtcrime.securesms - moved to the restricted
    # bucket: "*signal*" never matched it, and a messenger lost timely delivery.
    org.thoughtcrime.securesms|im.molly.*|org.thunderdog.challegram|\
    com.tencent.mm|com.tencent.mobileqq|com.facebook.orca|com.facebook.mlite|\
    com.skype.*|com.microsoft.teams*|us.zoom.*|im.vector.*|eu.siacs.conversations|\
    chat.simplex.*|network.loki.messenger|com.wire|com.wire.*|com.vk.im|com.vkontakte.android|\
    ru.oneme.app|ru.ok.tamtam|com.icq.*|com.google.android.apps.tachyon|\
    com.google.android.gm|*mail*|*.voip|*.voip.*|\
    *waze*|*.maps|*.maps.*|*navigation*|*navigator*|*inputmethod*|*keyboard*|com.touchtype.*) return 0 ;;
    # fix141, from the package list of the OP15 capture 2830: Wickr and Truecaller are
    # installed there and matched nothing above. Telegram clients other than the official
    # one (exteraGram, AyuGram, Nekogram, Nagram, Cherrygram) carry no "telegram" in their id;
    # the wearable and headphone companions keep a watch or earbuds connected; Moovit is
    # navigation by another name.
    *messenger*|*wickr*|com.truecaller|com.truecaller.*|*callerid*|\
    com.radolyn.ayugram|tw.nekomimi.nekogram|xyz.nextalone.nagram|uz.unnarsx.cherrygram|\
    com.samsung.accessory.*|com.sony.songpal.*|com.tranzmate|*transit*) return 0 ;;
    # The network path itself (fix177): a VPN, a proxy or a DNS filter carries every other
    # app's traffic. In capture 3970 a Telegram WebSocket proxy (com.amurcanov.tgwsproxy) held
    # its service wakelock in 78% of the screen-off samples and was moved to the restricted
    # bucket early in the morning, under a report line promising that "a proxy, a VPN" is left
    # alone. Restricting one saves its own few minutes and cuts the messenger behind it off.
    *vpn*|*proxy*|*tunnel*|*wireguard*|*v2ray*|*xray*|*clash*|*shadowsocks*|*shadowrocket*|\
    *singbox*|*sing.box*|*nekobox*|*hiddify*|*amnezia*|*outline*|*orbot*|org.torproject.*|\
    *adguard*|*nextdns*|*rethinkdns*|*blokada*|*netguard*|*dnsfilter*|*byedpi*|*zapret*|\
    *psiphon*|*lantern*|*mullvad*|*windscribe*|com.cloudflare.onedotonedotone|\
    io.nekohasekai.*|moe.nb4a) return 0 ;;
  esac
  return 1
}

# A foreground service running right now (fix177). The lru label is read once per pass and
# OxygenOS demotes a service process to "cached" in the middle of the night; the service
# record says what the app is actually doing. Asked only for an app about to be restricted.
_wl_fgs_running() {
  _has dumpsys || return 1
  dumpsys activity services "$1" 2>/dev/null | grep -q 'isForeground=true'
}

# Notifications switched off in Android for an app that is protected as a messenger. A field night
# (Ace 6) had such an app hold the CPU 36 of the 41 minutes the phone was awake, on push messages
# Android then threw away. It is still never restricted without the user - but it is named, so
# they can turn its notifications on or put it to sleep. A foreground service (VPN, call) and a
# step counter work without notifications and are not reported.
_wl_muted() {
  _mt_o="$(asb_appops get "$1" POST_NOTIFICATION 2>/dev/null)" || return 1
  _mt="$(printf '%s\n' "$_mt_o" | sed -n 's/.*Uid mode: POST_NOTIFICATION: \([a-z_]*\).*/\1/p' | head -1)"
  case "$_mt" in ''|default) _mt="$(printf '%s\n' "$_mt_o" | grep -v 'Uid mode' | sed -n 's/.*POST_NOTIFICATION: \([a-z_]*\).*/\1/p' | head -1)" ;; esac
  case "$_mt" in ignore|deny|errored) : ;; *) return 1 ;; esac
  ! _wl_fitness "$1" && ! _wl_fgs_running "$1" </dev/null
}

# Apps Android itself exempts from battery optimisation (fix136): the user's own "not
# optimised" list and the system's. A messenger is put there for exactly this reason - Signal
# asks for it at setup - and a watcher that restricts it from the side undoes the user's
# choice. Read once per pass, and only when something might be restricted or released.
_WL_DOZE_EX=""
_wl_doze_exempt_load() {
  _WL_DOZE_EX="$(cat "$D/doze_whitelist_removed" "$D/doze_whitelist_keep" 2>/dev/null | grep -E '^[A-Za-z0-9_.]+$')"
  _has dumpsys || return 0
  _WL_DOZE_EX="${_WL_DOZE_EX}
$(dumpsys deviceidle whitelist 2>/dev/null \
                 | sed -n 's/^[[:space:]]*[a-z-]*,\([A-Za-z0-9_.]*\),[0-9]*.*/\1/p')"
}
_wl_doze_exempt() {
  [ -n "$_WL_DOZE_EX" ] || return 1
  printf '%s\n' "$_WL_DOZE_EX" | grep -qxF "$1"
}

# Used today, by Android's own standby bucket: 5 exempted, 10 active, 20 working_set.
_wl_used_today() {
  _has am || return 1
  _bk="$(am get-standby-bucket "$1" 2>/dev/null | tr -dc '0-9')"
  case "$_bk" in 5|10|20) return 0 ;; esac
  return 1
}

# Restrictions made under the looser pre-fix137 rule (two minutes of any lock, used today or
# not) are handed back once; an app that still meets the stricter rule is restricted again
# by a later pass, on its own evidence.
_wl_rules_migrate() {
  _mk="$D/wakelock_rules_v137"
  [ -f "$_mk" ] && return 0
  if [ -s "$D/wakelock_restricted" ] && _has am; then
    while IFS= read -r _rp; do
      [ -n "$_rp" ] && am set-standby-bucket "$_rp" active >/dev/null 2>&1 \
        && echo "wakelock: $_rp released - restricted under the earlier, looser rule"
    done < "$D/wakelock_restricted"
    rm -f "$D/wakelock_restricted" 2>/dev/null
  fi
  mkdir -p "$D" 2>/dev/null
  true > "$_mk" 2>/dev/null
}

# Hand back what an earlier pass restricted but would not restrict today (fix136): a
# messenger the old name list missed, or an app the user has since exempted.
_wl_release_protected() {
  [ -s "$D/wakelock_restricted" ] || return 0
  _has am || return 0
  true > "$D/wakelock_restricted.tmp" 2>/dev/null || return 0
  while IFS= read -r _rp; do
    [ -n "$_rp" ] || continue
    if _wl_protected "$_rp" || _wl_doze_exempt "$_rp" || _wl_fgs_running "$_rp"; then
      am set-standby-bucket "$_rp" active >/dev/null 2>&1
      echo "wakelock: $_rp released from the restricted bucket - messengers, VPNs/proxies, apps with a foreground service and apps exempt from battery optimisation are never restricted"
    else
      echo "$_rp" >> "$D/wakelock_restricted.tmp"
    fi
  done < "$D/wakelock_restricted"
  if [ -s "$D/wakelock_restricted.tmp" ]; then
    mv -f "$D/wakelock_restricted.tmp" "$D/wakelock_restricted" 2>/dev/null
  else
    rm -f "$D/wakelock_restricted.tmp" "$D/wakelock_restricted" 2>/dev/null
  fi
}

# Step counters and workout trackers - the narrow subset of the protected list that
# wakelock_fitness=limit may act on. Watch and band companions are NOT in it: a companion
# that cannot wake stops forwarding notifications to the wrist, which is a different and
# worse loss than a coarser step timeline.
_wl_fit_companion() {
  case "$1" in
    *wear*|*watch*|*smartband*|*miband*|*fitband*|*.band|*.band.*|com.xiaomi.wearable|com.mi.health|com.xiaomi.hm.health|com.huami.*|com.zepp.*|\
    com.huawei.health|com.huawei.smarthome|com.heytap.health|com.oplus.health|com.oneplus.health|\
    com.amazfit.*|com.mobvoi.*|com.fossil.*|com.polar.*|com.coros.*|com.suunto.*|com.withings.*|\
    com.garmin.android.apps.connectmobile|com.fitbit.FitbitMobile) return 0 ;;
  esac
  return 1
}
_wl_fitness() {
  _wl_fit_companion "$1" && return 1
  case "$1" in
    *health*|*fitness*|*pedometer*|*stepcounter*|*fitbit*|*garmin*|*strava*) return 0 ;;
    # Step and run trackers whose ids carry none of the words above (fix177).
    *steptrack*|*runtastic*|*runkeeper*|com.nike.plusgps|cc.pacer.*|com.corusen.*|\
    *komoot*|*sportstracker*) return 0 ;;
  esac
  return 1
}

# wakelock_fitness: protect (default) | limit.
#
# Samsung Health's PedometerLib was the largest single night holder in three captures -
# minutes of CPU held awake, every night. It is protected above for a good reason: a
# tracker that cannot wake loses what it was installed for. But the choice belongs to the
# user, and someone who does not use step counting should be able to say so.
#
# limit = app-op WAKE_LOCK ignore for the installed step/fitness apps (see the pass at the
# bottom of this file). Android then treats its wakelocks as released: the app
# keeps running whenever the phone is awake for any other reason, it just cannot keep the
# CPU up by itself. The step sensor counts in the sensor hub regardless, so the daily total
# usually survives; what can suffer is the minute-by-minute timeline, and a workout
# recorded with the screen off. The mode the app had before is recorded and given back on
# protect or uninstall - an app the user limited themselves stays as they left it.
FIT="$D/wakelock_fitness_limited"
FIT_IGN="$D/wakelock_fitness_ignored"
_wl_fit_mode() { _cfg wakelock_fitness; }
_wl_fit_on() { case "$(_wl_fit_mode)" in limit|strict) return 0 ;; esac; return 1; }
FIT_BG="$D/wakelock_fitness_bg"
_wl_fit_rab() {
  _rb_raw="$(asb_appops get "$1" RUN_ANY_IN_BACKGROUND 2>/dev/null)" || { printf 'unknown'; return; }
  _rb="$(printf '%s\n' "$_rb_raw" | grep -v 'Uid mode' | sed -n 's/.*RUN_ANY_IN_BACKGROUND: \([a-z_]*\).*/\1/p' | head -1)"
  printf '%s' "${_rb:-default}"
}
_wl_fit_bg_limit() {
  _has appops || return 1
  if grep -q "^$1|" "$FIT_BG" 2>/dev/null; then
    [ "$(_wl_fit_rab "$1")" = ignore ] && return 0
    asb_appops set "$1" RUN_ANY_IN_BACKGROUND ignore >/dev/null 2>&1
    [ "$(_wl_fit_rab "$1")" = ignore ] || return 1
    echo "wakelock: $1 had its background restriction reset by the system - put back (wakelock_fitness=strict)"
    return 0
  fi
  _bo="$(_wl_fit_rab "$1")"
  case "$_bo" in ignore|unknown) return 1 ;; esac
  asb_appops set "$1" RUN_ANY_IN_BACKGROUND ignore >/dev/null 2>&1 || return 1
  if [ "$(_wl_fit_rab "$1")" != ignore ]; then
    asb_appops set "$1" RUN_ANY_IN_BACKGROUND "$_bo" >/dev/null 2>&1
    echo "wakelock: $1 - Android did not keep the background restriction; left as it was"
    return 1
  fi
  echo "$1|$_bo|$(date +%s 2>/dev/null || echo 0)" >> "$FIT_BG"
  if [ -s "$FIT_IGN" ]; then
    grep -vxF "$1" "$FIT_IGN" > "$FIT_IGN.tmp" 2>/dev/null
    if [ -s "$FIT_IGN.tmp" ]; then mv -f "$FIT_IGN.tmp" "$FIT_IGN"; else rm -f "$FIT_IGN.tmp" "$FIT_IGN"; fi
  fi
  echo "wakelock: $1 ignores the WAKE_LOCK limit on this ROM - restricted in the background like Android's \"Restricted\" battery setting (wakelock_fitness=strict)"
  return 0
}
_wl_fit_bg_release() {
  [ -s "$FIT_BG" ] || return 0
  _has appops || return 0
  while IFS='|' read -r _bp _bo _bt; do
    [ -n "$_bp" ] || continue
    [ "$(_wl_fit_rab "$_bp")" = ignore ] && asb_appops set "$_bp" RUN_ANY_IN_BACKGROUND "${_bo:-default}" >/dev/null 2>&1
  done < "$FIT_BG"
  rm -f "$FIT_BG" "$FIT_BG.ign" 2>/dev/null
  echo "wakelock: fitness apps are no longer restricted in the background"
}
_wl_fit_strict_pass() {
  if [ "$(_wl_fit_mode)" != strict ]; then
    _wl_fit_bg_release
    return 0
  fi
  _has pm || return 0
  for _sp in $(cat "$FIT_IGN" "$FIT_REF" 2>/dev/null; cut -d'|' -f1 "$FIT_BG" 2>/dev/null); do
    case "$_sp" in ''|*[!A-Za-z0-9_.]*) continue ;; esac
    if [ -z "$(pm path "$_sp" 2>/dev/null | head -1)" ]; then
      grep -v "^$_sp|" "$FIT_BG" > "$FIT_BG.tmp" 2>/dev/null
      if [ -s "$FIT_BG.tmp" ]; then mv -f "$FIT_BG.tmp" "$FIT_BG"; else rm -f "$FIT_BG.tmp" "$FIT_BG"; fi
      continue
    fi
    _wl_fitness "$_sp" || continue
    _wl_fit_bg_limit "$_sp"
  done
}

# The package's own mode. asb_appops get prints "Uid mode: WAKE_LOCK: <m>" FIRST when a per-uid
# mode is set (fix177), and this read whichever WAKE_LOCK line came first: with a uid line a
# freshly set package "ignore" read back as the uid's mode, the limit counted as not accepted
# and no ledger was written - one way the owner's Samsung Health and Renpho ended up in no
# ledger with limit chosen, and the WebUI read "no fitness apps".
_wl_fit_orig() {
  _o_raw="$(asb_appops get "$1" WAKE_LOCK 2>/dev/null)" || { printf 'unknown'; return; }
  _o="$(printf '%s\n' "$_o_raw" | grep -v 'Uid mode' \
        | sed -n 's/.*WAKE_LOCK: \([a-z_]*\).*/\1/p' | head -1)"
  printf '%s' "${_o:-default}"
}
_wl_fit_uidmode() {
  _fu_raw="$(asb_appops get "$1" WAKE_LOCK 2>/dev/null)" || { printf 'unknown'; return; }
  printf '%s\n' "$_fu_raw" | sed -n 's/.*Uid mode: WAKE_LOCK: \([a-z_]*\).*/\1/p' | head -1
}
# What Android goes by: AppOpsService checks a uid mode before the package's own.
_wl_fit_eff() {
  _fu="$(_wl_fit_uidmode "$1")"
  case "$_fu" in ''|default) _wl_fit_orig "$1" ;; *) printf '%s' "$_fu" ;; esac
}
# A uid mode that would override the package limit is set too, and recorded on its own
# ledger (pkg|mode) so protect and uninstall hand back exactly that.
FIT_UID="$D/wakelock_fitness_uidmode"
FIT_REF="$D/wakelock_fitness_refused"
FIT_RA="$D/wakelock_fitness_reapply"
_wl_fit_note() {
  if _fn_raw="$(asb_appops get "$1" WAKE_LOCK 2>/dev/null)"; then
    _fn_raw="$(printf '%s\n' "$_fn_raw" | grep -m1 . | tr -d '|\r' | cut -c1-80)"
  else
    _fn_raw="appops transport unavailable"
  fi
  { grep -v "^$1|" "$FIT_RA" 2>/dev/null; printf '%s|%s|%s|%s\n' "$1" "$(date +%s 2>/dev/null || echo 0)" "$2" "${_fn_raw:--}"; } > "$FIT_RA.tmp" 2>/dev/null \
    && mv -f "$FIT_RA.tmp" "$FIT_RA" 2>/dev/null
  rm -f "$FIT_RA.tmp" 2>/dev/null
}
_wl_fit_uid_limit() {
  _fu="$(_wl_fit_uidmode "$1")"
  case "$_fu" in ''|default|ignore) return 0 ;; esac
  asb_appops set --uid "$1" WAKE_LOCK ignore >/dev/null 2>&1 || return 0
  grep -q "^$1|" "$FIT_UID" 2>/dev/null || echo "$1|$_fu" >> "$FIT_UID"
}
_wl_fit_uid_release() {
  [ -s "$FIT_UID" ] || return 0
  _fl="$(grep "^$1|" "$FIT_UID" 2>/dev/null | head -1)"
  [ -n "$_fl" ] || return 0
  asb_appops set --uid "$1" WAKE_LOCK "${_fl#*\|}" >/dev/null 2>&1
  grep -v "^$1|" "$FIT_UID" > "$FIT_UID.tmp" 2>/dev/null
  if [ -s "$FIT_UID.tmp" ]; then mv -f "$FIT_UID.tmp" "$FIT_UID"; else rm -f "$FIT_UID.tmp" "$FIT_UID"; fi
}
_wl_fit_limit() {
  _has appops || return 1
  # Recorded is not the same as in force (fix100). An app update, a ROM "reset app
  # permissions" pass or OPlus' own boot-time app-op sweep puts WAKE_LOCK back to default,
  # and this returned 0 on the record alone - so the op stayed lapsed for good while the
  # report kept saying "limited". An OP15 asbdiag showed exactly that: "now: ?" (no
  # WAKE_LOCK entry at all) for both fitness apps. Re-assert, keeping the ORIGINAL mode on
  # record - the one to hand back is still what the app had before ASB, not "default".
  if grep -q "^$1|" "$FIT" 2>/dev/null; then
    [ "$(_wl_fit_eff "$1")" = ignore ] && return 0
    if [ "$(_wl_fit_orig "$1")" != ignore ]; then
      asb_appops set "$1" WAKE_LOCK ignore >/dev/null 2>&1 || return 1
    fi
    _wl_fit_uid_limit "$1"
    _fn_eff="$(_wl_fit_eff "$1")"
    _wl_fit_note "$1" "${_fn_eff:-default}"
    [ "$_fn_eff" = ignore ] || return 1
    # Any "Android does not enforce it" verdict was drawn while the op was not set.
    if [ -s "$FIT_IGN" ]; then
      grep -vxF "$1" "$FIT_IGN" > "$FIT_IGN.tmp" 2>/dev/null
      mv -f "$FIT_IGN.tmp" "$FIT_IGN" 2>/dev/null
    fi
    echo "wakelock: $1 had WAKE_LOCK reset by the system - limit re-applied"
    # Marked for this pass's verdict (the proactive pass runs in a pipeline subshell, so a
    # variable would not reach asb_wl_relax).
    echo "$1" >> "$FIT.reapplied" 2>/dev/null
    return 0
  fi
  _orig="$(_wl_fit_orig "$1")"
  # Already ignored by someone else (the user, another tool): not ours to record or undo.
  [ "$(_wl_fit_eff "$1")" = ignore ] && return 1
  if [ "$_orig" != ignore ]; then
    asb_appops set "$1" WAKE_LOCK ignore >/dev/null 2>&1 || return 1
  fi
  _wl_fit_uid_limit "$1"
  if [ "$(_wl_fit_eff "$1")" != ignore ]; then
    # Not accepted: put back what was changed, so nothing unrecorded is left behind, and
    # say so - the WebUI badge reads it instead of waiting on "pending" for good (fix177).
    [ "$_orig" != ignore ] && asb_appops set "$1" WAKE_LOCK "$_orig" >/dev/null 2>&1
    _wl_fit_uid_release "$1"
    grep -qxF "$1" "$FIT_REF" 2>/dev/null || echo "$1" >> "$FIT_REF"
    echo "wakelock: $1 - the WAKE_LOCK app-op did not take (reads back $(_wl_fit_eff "$1")); left as it was"
    return 1
  fi
  if [ -s "$FIT_REF" ]; then
    grep -vxF "$1" "$FIT_REF" > "$FIT_REF.tmp" 2>/dev/null
    if [ -s "$FIT_REF.tmp" ]; then mv -f "$FIT_REF.tmp" "$FIT_REF"; else rm -f "$FIT_REF.tmp" "$FIT_REF"; fi
  fi
  echo "$1|$_orig" >> "$FIT"
  _wl_fit_note "$1" ignore
  echo "wakelock: $1 may no longer hold the CPU awake (wakelock_fitness=limit)"
  return 0
}
_wl_fit_forget() {
  for _ff in "$FIT" "$FIT_UID" "$FIT_RA"; do
    [ -s "$_ff" ] || continue
    grep -v "^$1|" "$_ff" > "$_ff.tmp" 2>/dev/null
    if [ -s "$_ff.tmp" ]; then mv -f "$_ff.tmp" "$_ff"; else rm -f "$_ff.tmp" "$_ff"; fi
  done
  for _ff in "$FIT_IGN" "$FIT_REF"; do
    [ -s "$_ff" ] || continue
    grep -vxF "$1" "$_ff" > "$_ff.tmp" 2>/dev/null
    if [ -s "$_ff.tmp" ]; then mv -f "$_ff.tmp" "$_ff"; else rm -f "$_ff.tmp" "$_ff"; fi
  done
}
_wl_fit_prune() {
  [ -s "$FIT" ] || return 0
  _has pm || return 0
  for _fpp in $(cut -d'|' -f1 "$FIT" 2>/dev/null); do
    case "$_fpp" in ''|*[!A-Za-z0-9_.]*) continue ;; esac
    if _wl_fit_companion "$_fpp"; then
      _fpo="$(grep "^$_fpp|" "$FIT" 2>/dev/null | head -1)"
      _has appops && asb_appops set "$_fpp" WAKE_LOCK "${_fpo#*\|}" >/dev/null 2>&1
      _wl_fit_uid_release "$_fpp"
      _wl_fit_forget "$_fpp"
      echo "wakelock: $_fpp keeps a watch or band connected - its wakelocks are handed back"
      continue
    fi
    [ -n "$(pm path "$_fpp" 2>/dev/null | head -1)" ] && continue
    _wl_fit_forget "$_fpp"
    echo "wakelock: $_fpp is no longer installed - its fitness ledger entry was dropped"
  done
}
_wl_fit_release() {
  _wl_fit_bg_release
  rm -f "$FIT_REF" 2>/dev/null
  [ -s "$FIT" ] || return 0
  _has appops || return 0
  while IFS='|' read -r _fp _fo; do
    [ -n "$_fp" ] || continue
    asb_appops set "$_fp" WAKE_LOCK "${_fo:-default}" >/dev/null 2>&1
    _wl_fit_uid_release "$_fp"
  done < "$FIT"
  rm -f "$FIT" "$FIT_IGN" "$FIT_UID" "$FIT_REF" "$FIT_RA" 2>/dev/null
  echo "wakelock: fitness apps may hold wakelocks again (wakelock_fitness=protect)"
}

# Writes $APPS: pkg|seconds|held_now(0/1)|verdict, worst first, at most eight.
# Always runs - the report names the holder whether or not anything is done about it.
# Acts only when $1 is 1 (switch on, long screen-off, awake share over the bar).
asb_wl_relax() {
  _act="${1:-0}"
  _has dumpsys || return 0
  _has pm || return 0
  [ -n "$_map" ] || return 0
  mkdir -p "$D" 2>/dev/null
  _fitmode="$(_wl_fit_mode)"
  printf '%s\n' "$_map" > "$APPS.map" 2>/dev/null || return 0
  _rows="$( { _wl_bs_uid_secs; _wl_power_long_uids | sed 's/$/ L/'; } | awk '
    NR == FNR { pkg[$1] = (pkg[$1] ? pkg[$1] "," : "") $2; next }
    $2 == "L" { held[$1] = 1; next }
    { secs[$1] = $2 }
    END {
      for (u in secs) if (u in pkg) print secs[u], (held[u] ? 1 : 0), pkg[u]
      for (u in held) if ((u in pkg) && !(u in secs)) print 0, 1, pkg[u]
    }' "$APPS.map" - | sort -rn | head -8)"
  rm -f "$APPS.map" 2>/dev/null
  true > "$APPS.tmp" 2>/dev/null || return 0
  printf '%s\n' "$_rows" | while read -r _s _h _pl; do
    [ -n "$_pl" ] || continue
    # Two minutes since the last unplug, or a lock held past the framework's LONG mark
    # right now. Below that it is ordinary background chatter.
    [ "$_s" -ge 120 ] 2>/dev/null || [ "$_h" = 1 ] || continue
    for _p in $(printf '%s' "$_pl" | tr ',' ' '); do
      if [ -n "$(_wl_man_line "$_p")" ]; then
        # fix276: the explicit list owns this app's WAKE_LOCK op; do not additionally move
        # its standby bucket through the generic automatic policy. Read-back stays decisive.
        if [ "$(_wl_fit_eff "$_p")" = ignore ]; then
          _v=manual
        else
          _wl_man_apply "$_p" >/dev/null 2>&1
          [ "$(_wl_fit_eff "$_p")" = ignore ] && _v=manual || _v=manual_lapsed
        fi
      elif grep -qxF "$_p" "$D/wakelock_restricted" 2>/dev/null; then
        _v=restricted
      elif grep -q "^$_p|" "$FIT_BG" 2>/dev/null; then
        if [ "$_h" = 1 ] && _wl_held_since_set "$_p" "$(_wl_fit_set_at "$_p" "$FIT_BG" 3)"; then
          grep -qxF "$_p" "$FIT_BG.ign" 2>/dev/null || echo "$_p" >> "$FIT_BG.ign"
          _v=strict_ignored
        else
          _v=strict
        fi
      elif grep -q "^$_p|" "$FIT" 2>/dev/null && { [ "$_fitmode" != limit ] && [ "$_fitmode" != strict ] || _wl_fit_limit "$_p" >/dev/null; }; then
        # (_wl_fit_limit above re-asserts a lapsed op before any verdict is drawn: a lock
        # held while the op had been reset says nothing about enforcement.)
        # Verified, not assumed. A lock PowerManager still honours (LONG, not DISABLED) on a
        # later pass than the one that set the op means this Android does not enforce the
        # WAKE_LOCK app-op - a field capture had Samsung Health holding PedometerLib for
        # 17 minutes, not DISABLED, hours after "limited". Say so instead of claiming it.
        if grep -qxF "$_p" "$FIT.reapplied" 2>/dev/null; then
          # Just re-asserted: whatever it held, it held without the op in force.
          _v=limited
        elif grep -qxF "$_p" "$FIT_IGN" 2>/dev/null; then
          _v=limit_ignored
        elif [ "$_h" = 1 ] && _wl_held_since_set "$_p" "$(_wl_fit_set_at "$_p" "$FIT_RA" 2)"; then
          echo "$_p" >> "$FIT_IGN"
          echo "wakelock: $_p took a wakelock after WAKE_LOCK was set to ignore and it is still honoured - this Android does not enforce the app-op"
          _v=limit_ignored
        else
          _v=limited
        fi
      elif { [ "$_fitmode" = limit ] || [ "$_fitmode" = strict ]; } && _wl_fitness "$_p" && _wl_fit_limit "$_p"; then
        # The user's explicit choice for this class of app, so it does not wait for the
        # awake-share gate the generic path needs: that gate exists because the generic
        # path acts on apps nobody named.
        _v=limited
      elif _wl_protected "$_p" || _wl_doze_exempt "$_p"; then
        _v=protected
        [ "$_s" -ge 600 ] 2>/dev/null && _wl_muted "$_p" && _v=muted
      elif _wl_in_use "$_p"; then
        _v=in_use
      elif [ "$_act" = 1 ] && [ "$_s" -lt 600 ] 2>/dev/null && [ "$_h" != 1 ]; then
        # Acting needs a real hold (fix137): ten minutes since the last unplug, or a lock
        # held past the LONG mark right now. Two minutes is where naming starts, not where
        # restricting does - an OP15 night restricted com.anthropic.claude for one 3 m 27 s
        # WorkManager job, while the awake share that opened the gate was Bluetooth audio.
        # JobScheduler already caps a job at ten minutes and defers it in Doze.
        _v=report
      elif [ "$_act" = 1 ] && _wl_used_today "$_p"; then
        # Android's own usage verdict (fix137): active (10) and working_set (20) mean the
        # user opened it today. Background trimming already leaves those alone for the
        # same reason - restricting an app someone uses daily delays its notifications for
        # a battery saving Android would make by itself once it really goes unused.
        _v=used_today
      elif [ "$_act" = 1 ] && _wl_fgs_running "$_p"; then
        # A foreground service is work the user can see in the notification shade - the
        # report has always said those are left alone (fix177).
        _v=in_use
      elif [ "$_act" = 1 ]; then
        # forcestop is not used: it kills the app. Standby-bucket restricted tells Android
        # to stop honouring its background requests, which the platform already knows how
        # to undo. Recorded so uninstall can undo exactly what we did and nothing else.
        if am set-standby-bucket "$_p" restricted >/dev/null 2>&1; then
          echo "$_p" >> "$D/wakelock_restricted"
          echo "wakelock: $_p moved to restricted (held a wakelock during a long screen-off)"
          _v=restricted
        else
          _v=report
        fi
      else
        _v=report
      fi
      echo "$_p|$_s|$_h|$_v" >> "$APPS.tmp"
    done
  done
  mv -f "$APPS.tmp" "$APPS" 2>/dev/null
  return 0
}

# Snapshot from batterystats when debugfs is unavailable.
#
# /sys/kernel/debug/wakeup_sources is not mounted on every ROM, and when it is missing the
# whole feature went silent - no file, no names, nothing in the report. batterystats has
# the same information in a different shape and needs no debugfs, so it is worth having as
# the fallback rather than giving up.
#
# It also carries something wakeup_sources does not: WiFi Multicast, which on the capture
# that prompted this was the single largest holder at 11 minutes out of 60.
#
# Same row shape as the debugfs path: name|ms|times. The sed this replaces kept the human
# duration ("7m 38s 441ms") and dropped "(N times)", so every row read "0x" in asbdiag, and
# the rows came in dump order rather than by how long each source was held.
_wl_bs_ms() {
  awk '
    function ms(s,   n, i, t, v) {
      n = split(s, t, " "); v = 0
      for (i = 1; i <= n; i++) {
        if (t[i] ~ /^[0-9]+ms$/) v += t[i] + 0
        else if (t[i] ~ /^[0-9]+s$/) v += (t[i] + 0) * 1000
        else if (t[i] ~ /^[0-9]+m$/) v += (t[i] + 0) * 60000
        else if (t[i] ~ /^[0-9]+h$/) v += (t[i] + 0) * 3600000
        else if (t[i] ~ /^[0-9]+d$/) v += (t[i] + 0) * 86400000
        else break
      }
      return v
    }
    /Kernel Wake lock / {
      l = $0; sub(/.*Kernel Wake lock /, "", l)
      p = index(l, ": "); if (p < 2) next
      name = substr(l, 1, p - 1); rest = substr(l, p + 2)
      if (name in seen) next
      seen[name] = 1
      c = 0
      if (match(rest, /\([0-9]+ times?\)/)) c = substr(rest, RSTART + 1, RLENGTH - 1) + 0
      t = rest; sub(/[ ]*\(.*$/, "", t); sub(/[ ]*realtime.*$/, "", t)
      printf "%s|%.0f|%d\n", name, ms(t), c
      next
    }
    /Total WiFi Multicast wakelock time: / {
      if (mc++) next
      t = $0; sub(/.*Total WiFi Multicast wakelock time: /, "", t)
      # No "(N times)" on this line: the count is left empty rather than printed as 0.
      printf "WiFi-Multicast|%.0f|\n", ms(t)
    }'
}
asb_wl_snapshot_bs() {
  _has dumpsys || return 1
  mkdir -p "$D" 2>/dev/null
  _wl_bs_dump | _wl_bs_ms > "$STATE.bs" 2>/dev/null
  # Kernel sources by held time, longest first; multicast is its own problem and stays
  # named separately after them, as before.
  grep -v '^WiFi-Multicast|' "$STATE.bs" 2>/dev/null | sort -t'|' -k2,2 -rn | head -12 > "$STATE" 2>/dev/null
  grep '^WiFi-Multicast|' "$STATE.bs" 2>/dev/null | head -1 >> "$STATE" 2>/dev/null
  rm -f "$STATE.bs" 2>/dev/null
  _wl_src batterystats
  [ -s "$STATE" ]
}

# --- explicit per-app WAKE_LOCK control (fix276) --------------------------------------
#
# The automatic watcher above remains conservative. This separate, user-named list is the
# deliberate exception: only a user-installed package, only Android's WAKE_LOCK app-op, and
# only after the WebUI's warning/confirmation. Kernel wakeup sources and system packages are
# never writable targets. The ledger stores BOTH original modes before the first change;
# read-back, not the ledger, decides whether a limit is actually in force.
MAN="$D/wakelock_manual"
_wl_man_pkgok() {
  case "$1" in ''|*[!A-Za-z0-9_.]*|.*|*..*) return 1 ;; esac
  return 0
}
_wl_man_installed() {
  _wl_man_pkgok "$1" || return 1
  _has pm || return 1
  pm list packages -3 2>/dev/null | sed -n 's/^package:\([^ ]*\).*/\1/p' | grep -qxF "$1"
}
# Component windows can also be opened from a system-package report row. This broader
# installed-package check is deliberately local to explicit component management: the
# package-wide WAKE_LOCK controls above remain restricted to third-party packages.
_wl_cmp_core() {
  case "$1" in
    android|com.android.systemui|com.android.phone|com.android.server.telecom|com.android.shell|\
    com.android.providers.settings|com.android.providers.telephony|com.android.providers.media.module|\
    com.android.permissioncontroller|com.google.android.permissioncontroller|\
    com.android.packageinstaller|com.google.android.packageinstaller|\
    com.android.networkstack|com.google.android.networkstack|com.android.networkstack.tethering|\
    com.google.android.networkstack.tethering|com.android.bluetooth|com.android.se|com.android.nfc|\
    com.android.inputdevices|com.android.externalstorage|com.android.wifi.resources|com.google.android.wifi.resources|\
    me.weishu.kernelsu|com.rifsxd.ksunext|com.sukisu.nova|com.sukisu.ultra|com.resukisu.resukisu|com.topjohnwu.magisk|me.bmax.apatch) return 0 ;;
  esac
  return 1
}
_wl_cmp_installed() {
  _wl_man_pkgok "$1" || return 1
  _has pm || return 1
  pm list packages 2>/dev/null | sed -n 's/^package:\([^ ]*\).*/\1/p' | grep -qxF "$1"
}
_wl_man_line() { awk -F'|' -v p="$1" '$1 == p { print; exit }' "$MAN" 2>/dev/null; }
_wl_man_gone() {
  _wl_man_pkgok "$1" || return 1
  _has pm || return 1
  _mg="${2:-$(pm list packages 2>/dev/null)}"
  [ -n "$_mg" ] || return 1
  printf '%s\n' "$_mg" | sed -n 's/^package:\([^ ]*\).*/\1/p' | grep -qxF "$1" && return 1
  return 0
}
_wl_man_eff() {
  _me_o="$(asb_appops get "$1" WAKE_LOCK 2>/dev/null)"
  _me_u="$(printf '%s\n' "$_me_o" | sed -n 's/.*Uid mode: WAKE_LOCK: \([a-z_]*\).*/\1/p' | head -1)"
  case "$_me_u" in
    ''|default) _me_u="$(printf '%s\n' "$_me_o" | grep -v 'Uid mode' | sed -n 's/.*WAKE_LOCK: \([a-z_]*\).*/\1/p' | head -1)"
                printf '%s' "${_me_u:-default}" ;;
    *) printf '%s' "$_me_u" ;;
  esac
}
_wl_man_drop() {
  [ -s "$MAN" ] || return 0
  awk -F'|' -v p="$1" '$1 != p' "$MAN" > "$MAN.tmp" 2>/dev/null || return 1
  if [ -s "$MAN.tmp" ]; then mv -f "$MAN.tmp" "$MAN"; else rm -f "$MAN.tmp" "$MAN"; fi
}
# Apply an existing ledger entry without replacing its original modes. This is used by the
# existing boot and screen-off passes, not by a new polling worker.
_wl_man_apply() {
  _ml="$(_wl_man_line "$1")"
  [ -n "$_ml" ] || return 1
  _has appops || return 1
  [ "$(_wl_fit_eff "$1")" = ignore ] && return 0
  _mo="$(printf '%s' "$_ml" | cut -d'|' -f2)"
  _mu="$(printf '%s' "$_ml" | cut -d'|' -f3)"
  [ "$(_wl_fit_orig "$1")" = ignore ] || asb_appops set "$1" WAKE_LOCK ignore >/dev/null 2>&1 || return 1
  case "${_mu:-default}" in ''|default) : ;; *) asb_appops set --uid "$1" WAKE_LOCK ignore >/dev/null 2>&1 || : ;; esac
  [ "$(_wl_fit_eff "$1")" = ignore ]
}
_wl_man_limit() {
  _has appops || { printf 'result=unavailable\n'; return 1; }
  _wl_man_installed "$1" || { printf 'result=not_user_app\n'; return 1; }
  if [ -n "$(_wl_man_line "$1")" ]; then
    if _wl_man_apply "$1"; then printf 'result=limited\neffective=ignore\n'; return 0; fi
    printf 'result=not_enforced\neffective=%s\n' "$(_wl_fit_eff "$1")"; return 1
  fi
  # A restriction made by the user or another tool is not ours to record or later undo.
  if [ "$(_wl_fit_eff "$1")" = ignore ]; then
    printf 'result=external_ignore\neffective=ignore\n'; return 1
  fi
  _mo="$(_wl_fit_orig "$1")"; _mu="$(_wl_fit_uidmode "$1")"; _mu="${_mu:-default}"
  [ "$_mo" = ignore ] || asb_appops set "$1" WAKE_LOCK ignore >/dev/null 2>&1
  case "$_mu" in default) : ;; *) asb_appops set --uid "$1" WAKE_LOCK ignore >/dev/null 2>&1 || : ;; esac
  if [ "$(_wl_fit_eff "$1")" = ignore ]; then
    mkdir -p "$D" 2>/dev/null
    printf '%s|%s|%s\n' "$1" "${_mo:-default}" "$_mu" >> "$MAN"
    printf 'result=limited\neffective=ignore\n'; return 0
  fi
  # Refusal is rolled back immediately; no unrecorded half-change is left behind.
  asb_appops set "$1" WAKE_LOCK "${_mo:-default}" >/dev/null 2>&1
  [ "$_mu" = default ] || asb_appops set --uid "$1" WAKE_LOCK "$_mu" >/dev/null 2>&1
  printf 'result=not_enforced\neffective=%s\n' "$(_wl_fit_eff "$1")"
  return 1
}
_wl_man_restore() {
  _ml="$(_wl_man_line "$1")"
  [ -n "$_ml" ] || { printf 'result=not_selected\n'; return 1; }
  if _wl_man_gone "$1"; then
    _wl_man_drop "$1" && { printf 'result=uninstalled\neffective=unknown\n'; return 0; }
  fi
  _has appops || { printf 'result=unavailable\n'; return 1; }
  _mo="$(printf '%s' "$_ml" | cut -d'|' -f2)"; _mu="$(printf '%s' "$_ml" | cut -d'|' -f3)"
  asb_appops set "$1" WAKE_LOCK "${_mo:-default}" >/dev/null 2>&1 || { printf 'result=restore_failed\n'; return 1; }
  [ "${_mu:-default}" = default ] || asb_appops set --uid "$1" WAKE_LOCK "$_mu" >/dev/null 2>&1
  # Verify the individual modes too: a stale uid override must not survive a "Restore" tap.
  _rp="$(_wl_fit_orig "$1")"; _ru="$(_wl_fit_uidmode "$1")"; _ru="${_ru:-default}"
  if [ "$_rp" = "${_mo:-default}" ] && [ "$_ru" = "${_mu:-default}" ]; then
    _wl_man_drop "$1" && printf 'result=restored\neffective=%s\n' "$(_wl_fit_eff "$1")" && return 0
  fi
  printf 'result=restore_failed\neffective=%s\n' "$(_wl_fit_eff "$1")"
  return 1
}
_wl_man_reapply() {
  [ -s "$MAN" ] || return 0
  _has pm || return 0
  _mall="$(pm list packages 2>/dev/null)"
  _musr="$(pm list packages -3 2>/dev/null | sed -n 's/^package:\([^ ]*\).*/\1/p')"
  [ -n "$_mall" ] && [ -n "$_musr" ] || return 0
  _mgone=''
  while IFS='|' read -r _mp _mo _mu; do
    _wl_man_pkgok "$_mp" || continue
    if _wl_man_gone "$_mp" "$_mall"; then _mgone="$_mgone $_mp"; continue; fi
    printf '%s\n' "$_musr" | grep -qxF "$_mp" || continue
    _wl_man_apply "$_mp" </dev/null >/dev/null 2>&1 || :
  done < "$MAN"
  for _mp in $_mgone; do _wl_man_drop "$_mp"; done
}
# Read-only ranked candidates. Battery-stats durations are cumulative since the last unplug,
# not a current-capture energy attribution; the WebUI labels that basis explicitly.
_wl_man_scan() {
  _has dumpsys && _has pm || return 1
  [ -n "${_map:-}" ] || _map="$(_wl_pkgmap)"
  [ -n "$_map" ] || return 1
  _wl_bs_load
  _wl_hist_update
  _week="$(_wl_hist_sum)"
  { printf '%s\n' "$_WL_BS"; _wl_power_long_uids | sed 's/$/ L/'; } | ASB_WL_MAP="$_map" ASB_WL_WEEK="$_week" awk '
    BEGIN { n=split(ENVIRON["ASB_WL_MAP"],a,"\n"); for(i=1;i<=n;i++) if(split(a[i],b," ")==2)
              pkg[b[1]]=(pkg[b[1]] ? pkg[b[1]] "," : "") b[2]
            n=split(ENVIRON["ASB_WL_WEEK"],a,"\n"); for(i=1;i<=n;i++) if(split(a[i],b," ")==2) wk[b[1]]=b[2]+0 }
    $2 == "L" { held[$1]=1; next }
    NF == 2 { secs[$1]=$2 }
    END { for(u in pkg) { n=split(pkg[u],pa,","); for(i=1;i<=n;i++) {
              p=pa[i]; s=(u in secs)?secs[u]+0:0; h=held[u]?1:0; w=wk[p]+0
              if(s>=30 || h || w>=30) print ((s>w)?s:w) "|" p "|" s "|" h "|" w } } }' \
    | sort -t'|' -k1,1nr -k2,2 | cut -d'|' -f2- | head -16
}
_wl_man_status() {
  _map=""; _has pm && _map="$(_wl_pkgmap)"
  _rows="$(_wl_man_scan)"; _scan=$?
  printf 'version=1\nscan=%s\n' "$([ "$_scan" -eq 0 ] && echo ok || echo unavailable)"
  _n=0; [ -s "$MAN" ] && _n="$(grep -c '|' "$MAN" 2>/dev/null)"
  printf 'selected=%s\n' "${_n:-0}"
  # Candidate rows plus selected apps that have no current batterystats row.
  { printf '%s\n' "$_rows"; [ -s "$MAN" ] && cut -d'|' -f1 "$MAN" | sed 's/$/|0|0|0/'; } \
    | awk -F'|' 'NF>=4 && $1!="" && !seen[$1]++ { print $1 "|" $2 "|" $3 "|" $4 }'
  [ "$_scan" -eq 0 ] && printf '%s\n' "$_map" | ASB_WL_ROWS="$_rows" awk -v man="$MAN" '
    BEGIN { n=split(ENVIRON["ASB_WL_ROWS"],a,"\n"); for(i=1;i<=n;i++) { split(a[i],b,"|"); if(b[1]!="") skip[b[1]]=1 }
            while ((getline ln < man) > 0) { split(ln,b,"|"); if(b[1]!="") skip[b[1]]=1 } }
    NF == 2 && !($2 in skip) && !seen[$2]++ { print "other|" $2 }'
}
# --- explicit individual service control (fix319) -------------------------------------
# AppOps WAKE_LOCK above is package/uid-wide and is NOT a service freezer. This separate
# API disables one currently running, user-app service component with pm. The candidate
# list is read-only and on demand. A ledger entry stores the exact original state we can
# prove (default or enabled); pre-disabled/external components are never adopted. Android
# persists the component state itself, so there is no polling or reapply worker.
SVC="$D/wakelock_services"
_wl_svc_compok() {
  _wl_man_pkgok "${1:-}" || return 1
  case "${2:-}" in
    "${1}/"*) _scc="${2#*/}" ;;
    *) return 1 ;;
  esac
  case "$_scc" in ''|.*|*..*|*[!A-Za-z0-9_.\$]*) return 1 ;; esac
  return 0
}
_wl_svc_line() { awk -F'|' -v c="${2:-}" '$2 == c { print; exit }' "$SVC" 2>/dev/null; }
_wl_svc_drop() {
  [ -s "$SVC" ] || return 0
  awk -F'|' -v c="${2:-}" '$2 != c' "$SVC" > "$SVC.tmp" 2>/dev/null || return 1
  if [ -s "$SVC.tmp" ]; then mv -f "$SVC.tmp" "$SVC"; else rm -f "$SVC.tmp" "$SVC"; fi
}
_wl_svc_state() {
  # $1 is a package dump, $2 the fully qualified package/Class component. An empty
  # result means Android's default state, not a proven manifest-enabled flag; only a
  # service seen running may be newly disabled with that original state recorded.
  awk -v c="${2:-}" '
    BEGIN { k=index(c,"/"); p=substr(c,1,k-1); q=substr(c,k+1); if (substr(q,1,1)==".") q=p q }
    /^[ \t]*disabledComponents:/ { m="disabled"; next }
    /^[ \t]*enabledComponents:/ { m="enabled"; next }
    /^[ \t]*[A-Za-z][A-Za-z ]*:/ { m="" }
    m != "" { n=split($0,a,/[ \t,]+/); for(i=1;i<=n;i++) if(a[i]==c || (k>1 && a[i]==q)) { print m; exit } }' <<EOF_WL_PKG
${1:-}
EOF_WL_PKG
}
_wl_svc_running() {
  _has dumpsys || return 1
  dumpsys activity services "$1" 2>/dev/null | awk -v p="$1" '
    { s=$0; while(match(s,/[A-Za-z0-9_.$]+\/[A-Za-z0-9_.$]+/)) {
        c=substr(s,RSTART,RLENGTH); if(index(c,p "/")==1) print c;
        s=substr(s,RSTART+RLENGTH) } }' | sort -u
}
_wl_svc_restore_state() {
  case "${2:-}" in
    enabled) pm enable --user 0 "$1" >/dev/null 2>&1 ;;
    default) pm default-state --user 0 "$1" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
_wl_svc_status() {
  _sp="${1:-}"
  _wl_man_installed "$_sp" || { printf 'result=not_user_app\nscan=unavailable\n'; return 1; }
  _has dumpsys || { printf 'result=unavailable\nscan=unavailable\n'; return 1; }
  _sd="$(dumpsys package "$_sp" 2>/dev/null)"
  [ -n "$_sd" ] || { printf 'result=unavailable\nscan=unavailable\n'; return 1; }
  _sr="$(_wl_svc_running "$_sp")"
  printf 'version=1\nscan=ok\n'
  _sn=0; [ -s "$SVC" ] && _sn="$(awk -F'|' -v p="$_sp" '$1 == p { n++ } END { print n+0 }' "$SVC")"
  printf 'selected=%s\n' "${_sn:-0}"
  { printf '%s\n' "$_sr"; [ -s "$SVC" ] && awk -F'|' -v p="$_sp" '$1 == p { print $2 }' "$SVC"; } \
    | awk 'NF && !seen[$0]++' | while IFS= read -r _sc; do
        _wl_svc_compok "$_sp" "$_sc" || continue
        _sl="$(_wl_svc_line "$_sp" "$_sc")"; _ss=0; [ -n "$_sl" ] && _ss=1
        _st="$(_wl_svc_state "$_sd" "$_sc")"; _st="${_st:-default}"
        _run=0; printf '%s\n' "$_sr" | grep -qxF "$_sc" && _run=1
        [ "$_ss" = 1 ] || [ "$_run" = 1 ] || continue
        [ "$_ss" = 1 ] || [ "$_st" != disabled ] || continue
        printf 'service|%s|%s|%s|%s\n' "$_sc" "$_ss" "$_st" "$_run"
      done
}
_wl_svc_disable() {
  _sp="${1:-}"; _sc="${2:-}"
  _wl_svc_compok "$_sp" "$_sc" || { printf 'result=bad_request\n'; return 1; }
  _wl_man_installed "$_sp" || { printf 'result=not_user_app\n'; return 1; }
  _has dumpsys && _has pm || { printf 'result=unavailable\n'; return 1; }
  _sd="$(dumpsys package "$_sp" 2>/dev/null)"; [ -n "$_sd" ] || { printf 'result=unavailable\n'; return 1; }
  _sl="$(_wl_svc_line "$_sp" "$_sc")"
  if [ -n "$_sl" ]; then
    _st="$(_wl_svc_state "$_sd" "$_sc")"
    [ "$_st" = disabled ] && { printf 'result=disabled\neffective=disabled\n'; return 0; }
    printf 'result=not_enforced\neffective=%s\n' "${_st:-unknown}"; return 1
  fi
  _st="$(_wl_svc_state "$_sd" "$_sc")"
  [ "$_st" = disabled ] && { printf 'result=external_disabled\neffective=disabled\n'; return 1; }
  if [ "$_st" = enabled ]; then _orig=enabled
  elif [ -z "$_st" ] && _wl_svc_running "$_sp" | grep -qxF "$_sc"; then _orig=default
  else printf 'result=not_running\neffective=%s\n' "${_st:-unknown}"; return 1
  fi
  pm disable --user 0 "$_sc" >/dev/null 2>&1 || { printf 'result=not_enforced\neffective=%s\n' "$_orig"; return 1; }
  _after="$(_wl_svc_state "$(dumpsys package "$_sp" 2>/dev/null)" "$_sc")"
  if [ "$_after" != disabled ]; then
    _wl_svc_restore_state "$_sc" "$_orig" >/dev/null 2>&1 || :
    printf 'result=not_enforced\neffective=%s\n' "${_after:-unknown}"; return 1
  fi
  mkdir -p "$D" 2>/dev/null && printf '%s|%s|%s\n' "$_sp" "$_sc" "$_orig" >> "$SVC" || {
    _wl_svc_restore_state "$_sc" "$_orig" >/dev/null 2>&1 || :
    printf 'result=not_recorded\neffective=%s\n' "$_orig"; return 1;
  }
  printf 'result=disabled\neffective=disabled\n'; return 0
}
_wl_svc_restore() {
  _sp="${1:-}"; _sc="${2:-}"
  _wl_svc_compok "$_sp" "$_sc" || { printf 'result=bad_request\n'; return 1; }
  _sl="$(_wl_svc_line "$_sp" "$_sc")"; [ -n "$_sl" ] || { printf 'result=not_selected\n'; return 1; }
  if _wl_man_gone "$_sp"; then
    _wl_svc_drop "$_sp" "$_sc" && { printf 'result=uninstalled\neffective=unknown\n'; return 0; }
  fi
  _has dumpsys && _has pm || { printf 'result=unavailable\n'; return 1; }
  _orig="$(printf '%s' "$_sl" | cut -d'|' -f3)"
  _wl_svc_restore_state "$_sc" "$_orig" || { printf 'result=restore_failed\neffective=unknown\n'; return 1; }
  _after="$(_wl_svc_state "$(dumpsys package "$_sp" 2>/dev/null)" "$_sc")"; _after="${_after:-default}"
  if [ "$_after" = "$_orig" ]; then
    _wl_svc_drop "$_sp" "$_sc" && printf 'result=restored\neffective=%s\n' "$_orig" && return 0
  fi
  printf 'result=restore_failed\neffective=%s\n' "$_after"; return 1
}
# On-demand Activity + Service discovery. Current records are volatile, so they are
# combined with Package Manager's declared inventory and exact batterystats job tags.
# A Worker name is never invented as a Service: *job*...@pkg/Class yields only the real
# shared component (for WorkManager this is SystemJobService). Historical evidence makes
# a candidate actionable, but disable still requires original-state proof and read-back.
_wl_cmp_running() {
  _has dumpsys || return 1
  _cp="${1:-}"
  _wl_man_pkgok "$_cp" || return 1
  for _ck in activities services; do
    dumpsys activity "$_ck" "$_cp" 2>/dev/null | awk -v p="$_cp" -v k="${_ck%s}" '
      { s=$0; while(match(s,/[A-Za-z0-9_.$]+\/[A-Za-z0-9_.$]+/)) {
          c=substr(s,RSTART,RLENGTH); if(index(c,p "/")==1) print k "|" c
          s=substr(s,RSTART+RLENGTH) } }'
  done | sort -u
}
_wl_cmp_jobs() {
  _cp="${1:-}"
  _wl_man_pkgok "$_cp" || return 1
  _wl_bs_dump | awk -v p="$_cp" '
    /[*]job[*]|Job|job/ {
      s=$0
      while (match(s,/[A-Za-z0-9_.$]+\/[A-Za-z0-9_.$]+/)) {
        c=substr(s,RSTART,RLENGTH)
        if (index(c,p "/")==1 && RSTART > 1 && substr(s,RSTART-1,1)=="@") print "service|" c
        s=substr(s,RSTART+RLENGTH)
      }
    }' | sort -u
}
# WorkManager Workers seen in the same exact job tags, with the real component that ran them:
# *job*[r]/#<Worker>#@[<namespace>@]<pkg>/<HostService>. A Worker is not an Android component
# (it cannot be disabled on its own); this only names which shared host it runs inside, so a
# report's "background task X" can be found in the component list.
_wl_cmp_workers() {
  _cp="${1:-}"
  _wl_man_pkgok "$_cp" || return 1
  _wl_bs_dump | awk -v p="$_cp" '
    /[*]job[*]/ {
      s = $0
      while (match(s, /#[A-Za-z0-9_.$-]+#@([A-Za-z0-9_.$-]+@)?[A-Za-z0-9_.]+\/[A-Za-z0-9_.$]+/)) {
        t = substr(s, RSTART + 1, RLENGTH - 1); s = substr(s, RSTART + RLENGTH)
        w = t; sub(/#.*/, "", w)
        c = t; sub(/^[^#]*#@/, "", c); sub(/^[A-Za-z0-9_.$-]+@/, "", c)
        if (index(c, p "/") == 1 && length(w) <= 120) print "worker|" c "|" w
      }
    }' | sort -u
}
_wl_cmp_declared() {
  _cp="${1:-}"
  awk -v p="$_cp" '
    /^[ \t]*Service Resolver( Table)?:/ { k="service"; next }
    /^[ \t]*Activity Resolver( Table)?:/ { k="activity"; next }
    /^[ \t]*[A-Z][A-Za-z ]*:/ { k="" }
    k != "" {
      s=$0; while(match(s,/[A-Za-z0-9_.$]+\/[A-Za-z0-9_.$]+/)) {
        c=substr(s,RSTART,RLENGTH); if(index(c,p "/")==1) print k "|" c
        s=substr(s,RSTART+RLENGTH)
      }
    }' <<EOF_WL_DECL | sort -u
${2:-}
EOF_WL_DECL
}
_wl_cmp_actionable() {
  _cp="${1:-}"; _cc="${2:-}"; _ck="${3:-service}"
  _wl_cmp_running "$_cp" | cut -d'|' -f2 | grep -qxF "$_cc" && return 0
  [ "$_ck" = service ] && _wl_cmp_jobs "$_cp" | cut -d'|' -f2 | grep -qxF "$_cc"
}
_wl_cmp_status() {
  _sp="${1:-}"
  _wl_cmp_installed "$_sp" || { printf 'result=not_user_app\nscan=unavailable\n'; return 1; }
  _has dumpsys || { printf 'result=unavailable\nscan=unavailable\n'; return 1; }
  _sd="$(dumpsys package "$_sp" 2>/dev/null)"; [ -n "$_sd" ] || { printf 'result=unavailable\nscan=unavailable\n'; return 1; }
  _cr="$(_wl_cmp_running "$_sp")"
  _cj="$(_wl_cmp_jobs "$_sp")"
  _cd="$(_wl_cmp_declared "$_sp" "$_sd")"
  printf 'version=3\nscan=ok\n'
  _sn=0; [ -s "$SVC" ] && _sn="$(awk -F'|' -v p="$_sp" '$1 == p { n++ } END { print n+0 }' "$SVC")"
  printf 'selected=%s\n' "${_sn:-0}"
  { printf '%s\n' "$_cr"; printf '%s\n' "$_cj"; printf '%s\n' "$_cd"; [ -s "$SVC" ] && awk -F'|' -v p="$_sp" '$1 == p { print (($4 == "activity") ? "activity" : "service") "|" $2 }' "$SVC"; } \
    | awk -F'|' 'NF == 2 && $2 != "" && !seen[$2]++ { print }' | while IFS='|' read -r _ck _sc; do
        _wl_svc_compok "$_sp" "$_sc" || continue
        [ "$_ck" = activitie ] && _ck=activity
        _sl="$(_wl_svc_line "$_sp" "$_sc")"; _ss=0; [ -n "$_sl" ] && _ss=1
        _st="$(_wl_svc_state "$_sd" "$_sc")"; _st="${_st:-default}"
        _run=0; printf '%s\n' "$_cr" | cut -d'|' -f2 | grep -qxF "$_sc" && _run=1
        _job=0; printf '%s\n' "$_cj" | cut -d'|' -f2 | grep -qxF "$_sc" && _job=1
        _decl=0; printf '%s\n' "$_cd" | cut -d'|' -f2 | grep -qxF "$_sc" && _decl=1
        [ "$_ss" = 1 ] || [ "$_run" = 1 ] || [ "$_job" = 1 ] || [ "$_decl" = 1 ] || continue
        [ "$_ss" = 1 ] || [ "$_st" != disabled ] || continue
        _origin=declared; _act=0
        [ "$_job" = 1 ] && { _origin=job_history; [ "$_ck" = service ] && _act=1; }
        [ "$_run" = 1 ] && { _origin=running; _act=1; }
        [ "$_ss" = 1 ] && { _origin=saved; _act=1; }
        printf 'component|%s|%s|%s|%s|%s|%s|%s\n' "$_ck" "$_sc" "$_ss" "$_st" "$_run" "$_origin" "$_act"
      done
  # Evidence only, never a component line: which Worker ran inside which shared host.
  _wl_cmp_workers "$_sp" | while IFS='|' read -r _wk _wc _wn; do
    _wl_svc_compok "$_sp" "$_wc" && printf 'worker|%s|%s\n' "$_wc" "$_wn"
  done
}
_wl_cmp_disable() {
  _sp="${1:-}"; _sc="${2:-}"; _ck="${3:-service}"; _cm="${4:-}"
  _wl_svc_compok "$_sp" "$_sc" || { printf 'result=bad_request\n'; return 1; }
  _wl_cmp_core "$_sp" && { printf 'result=protected\neffective=unchanged\n'; return 1; }
  _wl_cmp_installed "$_sp" || { printf 'result=not_user_app\n'; return 1; }
  _has dumpsys && _has pm || { printf 'result=unavailable\n'; return 1; }
  _sd="$(dumpsys package "$_sp" 2>/dev/null)"; [ -n "$_sd" ] || { printf 'result=unavailable\n'; return 1; }
  _sl="$(_wl_svc_line "$_sp" "$_sc")"
  if [ -n "$_sl" ]; then
    _st="$(_wl_svc_state "$_sd" "$_sc")"
    [ "$_st" = disabled ] && { printf 'result=disabled\neffective=disabled\n'; return 0; }
    printf 'result=not_enforced\neffective=%s\n' "${_st:-unknown}"; return 1
  fi
  _st="$(_wl_svc_state "$_sd" "$_sc")"
  [ "$_st" = disabled ] && { printf 'result=external_disabled\neffective=disabled\n'; return 1; }
  if [ "$_st" = enabled ]; then _orig=enabled
  elif [ -z "$_st" ] && _wl_cmp_actionable "$_sp" "$_sc" "$_ck"; then _orig=default
  elif [ -z "$_st" ] && [ "$_cm" = manual ] && [ "$_ck" = "${_ck#component}" ] \
       && _wl_cmp_declared "$_sp" "$_sd" | grep -qxF "$_ck|$_sc"; then
    # buildfix28: an explicit full package/Class may add a declared component even
    # when it is not running. Package Manager proves both its declaration and default
    # state; the same exact disable, read-back and restoration ledger remain mandatory.
    _orig=default
  else printf 'result=not_running\neffective=%s\n' "${_st:-unknown}"; return 1
  fi
  pm disable --user 0 "$_sc" >/dev/null 2>&1 || { printf 'result=not_enforced\neffective=%s\n' "$_orig"; return 1; }
  _after="$(_wl_svc_state "$(dumpsys package "$_sp" 2>/dev/null)" "$_sc")"
  if [ "$_after" != disabled ]; then
    _wl_svc_restore_state "$_sc" "$_orig" >/dev/null 2>&1 || :
    printf 'result=not_enforced\neffective=%s\n' "${_after:-unknown}"; return 1
  fi
  mkdir -p "$D" 2>/dev/null && printf '%s|%s|%s|%s\n' "$_sp" "$_sc" "$_orig" "$_ck" >> "$SVC" || {
    _wl_svc_restore_state "$_sc" "$_orig" >/dev/null 2>&1 || :
    printf 'result=not_recorded\neffective=%s\n' "$_orig"; return 1;
  }
  printf 'result=disabled\neffective=disabled\n'; return 0
}
# All ASB-owned exact component changes, independent of which page opened the manager.
# This is a read-only projection of the same ledger used by Infinite Log and Restore.
_wl_cmp_ledger() {
  printf 'version=1\nscan=ok\n'
  _sn=0; [ -s "$SVC" ] && _sn="$(awk -F'|' 'NF >= 3 { n++ } END { print n+0 }' "$SVC")"
  printf 'selected=%s\n' "${_sn:-0}"
  [ -s "$SVC" ] || return 0
  awk -F'|' 'NF >= 3 && !seen[$2]++ { print }' "$SVC" | while IFS='|' read -r _lp _lc _lo _lk; do
    _wl_svc_compok "$_lp" "$_lc" || continue
    case "$_lk" in activity) : ;; *) _lk=service ;; esac
    _ls=unknown
    if _wl_cmp_installed "$_lp" && _has dumpsys; then
      _ld="$(dumpsys package "$_lp" 2>/dev/null)"
      [ -n "$_ld" ] && _ls="$(_wl_svc_state "$_ld" "$_lc")" && _ls="${_ls:-default}"
    fi
    printf 'component|%s|%s|1|%s|0|saved|1\n' "$_lk" "$_lc" "${_ls:-unknown}"
  done
}
if [ "${1:-}" = component-ledger ]; then _wl_cmp_ledger; exit $?; fi
if [ "${1:-}" = component-list ]; then _wl_cmp_status "${2:-}"; exit $?; fi
if [ "${1:-}" = component-set ]; then
  case "${3:-}" in
    disable) _wl_cmp_disable "${2:-}" "${4:-}" "${5:-service}" "${6:-}" ;;
    restore) _wl_svc_restore "${2:-}" "${4:-}" ;;
    *) printf 'result=bad_request\n'; exit 2 ;;
  esac
  exit $?
fi
if [ "${1:-}" = service-list ]; then _wl_svc_status "${2:-}"; exit $?; fi
if [ "${1:-}" = service-set ]; then
  case "${3:-}" in
    disable) _wl_svc_disable "${2:-}" "${4:-}" ;;
    restore) _wl_svc_restore "${2:-}" "${4:-}" ;;
    *) printf 'result=bad_request\n'; exit 2 ;;
  esac
  exit $?
fi

if [ "${1:-}" = manual-status ]; then
  _wl_man_status | while IFS='|' read -r _a _b _c _d; do
    case "$_a" in
      version=*|scan=*|selected=*) printf '%s\n' "$_a" ;;
      other) case "$_b" in ''|*[!A-Za-z0-9_.]*) : ;; *) printf 'app|%s\n' "$_b" ;; esac ;;
      ''|*[!A-Za-z0-9_.]*) : ;;
      *) _sel=0; [ -n "$(_wl_man_line "$_a")" ] && _sel=1
         _eff=unknown; _has appops && _eff="$(_wl_man_eff "$_a" </dev/null)"
         _prot=0; _wl_protected "$_a" && _prot=1
         _mut=''
         [ "$_prot" = 1 ] && { [ "${_b:-0}" -ge 600 ] || [ "${_d:-0}" -ge 600 ]; } 2>/dev/null && _wl_muted "$_a" && _mut='|muted'
         printf 'row|%s|%s|%s|%s|%s|%s|%s%s\n' "$_a" "${_b:-0}" "${_c:-0}" "$_sel" "${_eff:-unknown}" "$_prot" "${_d:-0}" "$_mut" ;;
    esac
  done
  exit 0
fi
if [ "${1:-}" = manual-set ]; then
  case "${3:-}" in
    ignore) _wl_man_limit "${2:-}" ;;
    restore) _wl_man_restore "${2:-}" ;;
    *) printf 'result=bad_request\n'; exit 2 ;;
  esac
  exit $?
fi
if [ "${1:-}" = manual-reapply ]; then _wl_man_reapply; exit 0; fi

# fitness-status (fix177): what the WebUI badge needs, read-only. Installed step/fitness apps
# (third-party: the class wakelock_fitness acts on), how many ASB recorded as limited, how
# many have the limit in force with no record (set before - by the user, another tool or an
# earlier install), how many this ROM was seen ignoring, how many refused the op. The badge
# counted only the ledger lines and read "no fitness apps" on a phone with two whenever the
# ledger was empty, whatever the reason.
if [ "${1:-}" = fitness-status ]; then
  _fs_n=0; _fs_f=0; _fs_names=""; _fs_c=0; _fs_cn=""
  if _has pm; then
    for _fs_p in $(pm list packages -3 2>/dev/null | sed -n 's/^package://p'); do
      if _wl_fit_companion "$_fs_p"; then
        _fs_c=$((_fs_c + 1)); _fs_cn="${_fs_cn}${_fs_cn:+,}$_fs_p"
        continue
      fi
      _wl_fitness "$_fs_p" || continue
      _fs_n=$((_fs_n + 1)); _fs_names="${_fs_names}${_fs_names:+,}$_fs_p"
      # Recorded apps are counted from the ledger; appops (a Java client each) only for the
      # others - the case this exists for, an op already in force with no record.
      grep -q "^$_fs_p|" "$FIT" 2>/dev/null && continue
      _has appops && [ "$(_wl_fit_eff "$_fs_p")" = ignore ] && _fs_f=$((_fs_f + 1))
    done
  fi
  _fs_l=0; _fs_i=0; _fs_r=0; _fs_x=0
  [ -s "$FIT" ] && _fs_l="$(grep -c '|' "$FIT" 2>/dev/null)"
  [ -s "$FIT_RA" ] && _fs_x="$(awk -F'|' '$3 != "ignore" { n++ } END { print n + 0 }' "$FIT_RA" 2>/dev/null)"
  [ -s "$FIT_IGN" ] && _fs_i="$(grep -c . "$FIT_IGN" 2>/dev/null)"
  [ -s "$FIT_REF" ] && _fs_r="$(grep -c . "$FIT_REF" 2>/dev/null)"
  _fs_b=0; _fs_bi=0; _fs_bn=""; _fs_in=""
  [ -s "$FIT_BG" ] && _fs_b="$(grep -c '|' "$FIT_BG" 2>/dev/null)" && _fs_bn="$(cut -d'|' -f1 "$FIT_BG" | tr '\n' ',' | sed 's/,$//')"
  [ -s "$FIT_BG.ign" ] && _fs_bi="$(grep -c . "$FIT_BG.ign" 2>/dev/null)"
  [ -s "$FIT_IGN" ] && _fs_in="$(tr '\n' ',' < "$FIT_IGN" | sed 's/,$//')"
  printf 'installed=%s\npreset=%s\nlimited=%s\nignored=%s\nrefused=%s\nnot_kept=%s\nnames=%s\n' \
    "$_fs_n" "$_fs_f" "${_fs_l:-0}" "${_fs_i:-0}" "${_fs_r:-0}" "${_fs_x:-0}" "$_fs_names"
  printf 'companions=%s\ncompanion_names=%s\nstrict=%s\nstrict_ignored=%s\nstrict_names=%s\nignored_names=%s\n' \
    "$_fs_c" "$_fs_cn" "${_fs_b:-0}" "${_fs_bi:-0}" "$_fs_bn" "$_fs_in"
  exit 0
fi

# fitness: put the user's fitness limit back and nothing else (fix143).
#
# OPlus' boot-time sweep resets the WAKE_LOCK app-op, and the hourly screen-off pass was the
# first thing to set it again - an hour or more after every reboot with the limit off. Capture
# 26147 began three minutes after a reboot, asbdiag read "limit lapsed", and PedometerLib held
# the CPU up to 21 minutes at a stretch with the screen off. service.sh runs this on its first
# two ticks after boot. No measurement, no batterystats: pm and appops for the fitness apps.
if [ "${1:-}" = fitness ]; then
  _wl_fit_on || { _wl_fit_bg_release >/dev/null; exit 0; }
  _has pm || exit 0
  _map="$(_wl_pkgmap)"
  [ -n "$_map" ] || exit 0
  rm -f "$FIT.reapplied" 2>/dev/null
  _wl_fit_prune >/dev/null
  printf '%s\n' "$_map" | while read -r _fu _fp; do
    [ -n "$_fp" ] && _wl_fitness "$_fp" && _wl_fit_limit "$_fp" >/dev/null
  done
  # A verdict "this Android ignores the limit" drawn while the op had lapsed says nothing:
  # the report shows "limited" until the next full pass checks it again with the op in force.
  if [ -s "$FIT.reapplied" ] && [ -s "$APPS" ]; then
    awk -F'|' -v OFS='|' 'NR == FNR { r[$0] = 1; next } ($1 in r) && $4 == "limit_ignored" { $4 = "limited" } { print }' \
      "$FIT.reapplied" "$APPS" > "$APPS.fit" 2>/dev/null && mv -f "$APPS.fit" "$APPS" 2>/dev/null
    rm -f "$APPS.fit" 2>/dev/null
  fi
  rm -f "$FIT.reapplied" 2>/dev/null
  _wl_fit_strict_pass >/dev/null
  exit 0
fi

# A manual choice is independent of the automatic wakelock_action gate. Re-assert it after
# ROM permission sweeps on this existing pass; never create another worker for it.
_wl_man_reapply

_has dumpsys && _wl_bs_fetch
asb_wl_snapshot || asb_wl_snapshot_bs || :

# Whether this pass may act. The ranking below runs either way: measure always, report
# always, act only when switched on and the evidence is overwhelming.
_wl_may_act() {
  case "$(_cfg wakelock_action)" in
    1|on|true) : ;;
    *) return 1 ;;
  esac
  # On the charger a held lock costs no battery: never restrict an app for it.
  [ "$(grep -m1 '^charging=' "$RSTATE" 2>/dev/null | cut -d= -f2)" = 1 ] && return 1
  # Screen must have been off a while. A partial wakelock during active use is normal and
  # none of our business; the same lock two hours into the night is the reported problem.
  _awake="$(grep -m1 '^awake_pct_screenoff=' "$RSTATE" 2>/dev/null | cut -d= -f2)"
  _win="$(grep -m1 '^awake_window_min=' "$RSTATE" 2>/dev/null | cut -d= -f2)"
  case "${_awake:--1}" in ''|-1) return 1 ;; esac
  [ "${_win:-0}" -ge 45 ] 2>/dev/null || return 1
  # 25% stands: a safety contract pins it, and the reasoning behind that is sound.
  #
  # Field nights sit at 16-17% awake, so this watcher does not fire on them - I lowered
  # the bar to 15 and test_wakelock_watch_safety_contract caught it. The contract exists
  # because this path CHANGES APP STATE without asking: restricting a standby bucket is
  # visible to the user as an app that stopped syncing. A high bar means it only acts
  # when the evidence is overwhelming, and 16% of a night is not that.
  #
  # The right answer for those nights is naming the apps in the report so the user can
  # decide - which the ranking does - not lowering the bar at which the module acts.
  [ "${_awake:-0}" -ge 25 ] 2>/dev/null || return 1
  # And the screen must be off now, not merely earlier in the window.
  case "$(dumpsys deviceidle get screen 2>/dev/null)" in *true*|*on*) return 1 ;; esac
  return 0
}

_has pm && _map="$(_wl_pkgmap)" || _map=""
if _has dumpsys && [ -n "$_map" ]; then
  _wl_bs_load
  _wl_hist_update
fi
_lru="$(dumpsys activity lru 2>/dev/null)"
# Switched off: hand back what this watcher restricted.
#
# Turning wakelock_action off used to change nothing for apps already moved: they stayed
# in the restricted bucket, and multicast stayed denied, until ASB was uninstalled - so
# "off" in the WebUI did not mean what it said. The GPS trim already releases on off; this
# does the same, using the per-package records that uninstall reads.
case "$(_cfg wakelock_action)" in
  1|on|true) : ;;
  *)
    if [ -s "$D/wakelock_restricted" ] && _has am; then
      while IFS= read -r _rp; do
        [ -n "$_rp" ] && am set-standby-bucket "$_rp" active >/dev/null 2>&1
      done < "$D/wakelock_restricted"
      rm -f "$D/wakelock_restricted" 2>/dev/null
      echo "wakelock: off - apps ASB had restricted are released"
    fi
    # Multicast is released by asb_wl_relax_multicast 0 below. That path checks that
    # the current ignore is still ASB-owned and retains the ledger if restoration fails.
    ;;
esac

# wakelock_fitness is independent of wakelock_action: either may be on without the other.
#
# limit acts on every installed step/fitness app, not only on one caught holding a lock.
# The first version waited to SEE the hold - 2+ minutes in batterystats or LONG in
# dumpsys power at the moment the hourly screen-off pass ran. On the OP15 the batterystats
# dump carries no per-app durations, and the pedometer's 35-minute hold that night ended
# before the pass came round, so nothing was ever limited although the user had chosen it.
# The choice is about a class of app the user named, so it applies to that class.
rm -f "$FIT.reapplied" 2>/dev/null
case "$(_wl_fit_mode)" in
  limit|strict)
    _wl_fit_prune
    if [ -n "$_map" ]; then
      printf '%s\n' "$_map" | while read -r _fu _fp; do
        [ -n "$_fp" ] && _wl_fitness "$_fp" && _wl_fit_limit "$_fp" >/dev/null
      done
    fi
    _wl_fit_strict_pass
    ;;
  *) _wl_fit_release ;;
esac

case "$(_cfg wakelock_action)" in 1|on|true) _wl_rules_migrate ;; esac
if _wl_may_act; then
  _wl_doze_exempt_load
  _wl_release_protected
  asb_wl_relax 1
  asb_wl_relax_multicast 1
else
  # Not acting this pass, but a wrong restriction from an earlier one is still released.
  if [ -s "$D/wakelock_restricted" ]; then
    _wl_doze_exempt_load
    _wl_release_protected
  fi
  asb_wl_relax 0
  asb_wl_relax_multicast 0
fi
rm -f "$FIT.reapplied" 2>/dev/null
exit 0
