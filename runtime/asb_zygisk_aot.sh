#!/system/bin/sh
case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
D="${ASB_ZA_DIR:-/data/adb/asb}"
RUN="${ASB_ZYGISK_RUN_DIR:-/dev/.asb/zygisk}"
ON="$D/zygisk_aot"
APPS="$D/zygisk_aot_apps"
CUM="$D/zygisk_aot_count"
LAUNCH="$D/zygisk_aot_launch"
SCAN="$D/zygisk_aot_scan"
LOG="$D/zygisk_aot_log"
LOCK="$D/zygisk_aot.lock"
CHARGE="$D/zygisk_aot_charge"
EXCL="$D/zygisk_aot_exclude"
ZMOD="$MODDIR/zygisk"; [ -d "$ZMOD" ] || [ ! -d "$MODDIR/zygisk.off" ] || ZMOD="$MODDIR/zygisk.off"
CLASSES="${ASB_ZYGISK_CLASSES:-$ZMOD/classes}"
POWER="${ASB_ZA_POWER:-/sys/class/power_supply/battery}"
BOOTID="${ASB_ZA_BOOTID:-/proc/sys/kernel/random/boot_id}"
TOP="${ASB_ZA_TOP:-8}"
MAXRUN="${ASB_ZA_MAX:-4}"
RETRY="${ASB_ZA_RETRY_S:-604800}"
# V67-test6: an app installed or updated after its compile starts from scratch - a day, not a week.
RETRY_UPD="${ASB_ZA_RETRY_UPD_S:-86400}"
REFRESH="${ASB_ZA_REFRESH_S:-21600}"
HOT="${ASB_ZA_HOT:-400}"
CTIME="${ASB_ZA_TIMEOUT:-900}"
AGE_S="${ASB_ZA_AGE_S:-1209600}"
AGE_TOP="${ASB_ZA_AGE_TOP:-200}"

# The tick runs every five minutes of awake time and mostly finds nothing to do: it reads the clock
# once, and its small files with the shell's own read.
_now() { [ -z "${_zn:-}" ] || { echo "$_zn"; return 0; }; date +%s 2>/dev/null || echo 0; }
# The first word of file $1 into _V, empty when there is none.
_first() { _V=""; [ -r "$1" ] && { read -r _V _vx < "$1"; } 2>/dev/null; return 0; }
# The value of the first "$2=" line of file $1 into _V.
_key() {
  _V=""; [ -r "$1" ] || return 0
  while IFS= read -r _kl || [ -n "$_kl" ]; do
    case "$_kl" in "$2="*) _V="${_kl#*=}"; return 0 ;; esac
  done < "$1"
}
_pkgok() {
  case "$1" in ''|*[!A-Za-z0-9_.]*|.*|*..*|*.) return 1 ;; *.*) return 0 ;; esac
  return 1
}
_gov_live() {
  _gp=""; read -r _gp < "${ASB_ZA_GOVPID:-/dev/.asb/governor.pid}" 2>/dev/null
  case "$_gp" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$_gp" 2>/dev/null
}
_screen_off() {
  if _gov_live; then
    [ "$(grep -m1 '^screen=' "${ASB_ZA_STATE:-/dev/.asb/state}" 2>/dev/null)" = screen=0 ]
    return
  fi
  case "$(dumpsys power 2>/dev/null | grep -m1 'mWakefulness=' | sed 's/.*mWakefulness=//; s/[^A-Za-z].*//')" in
    Asleep|Dozing) return 0 ;;
  esac
  return 1
}
_charging() {
  _first "$POWER/status"
  case "$_V" in
    Charging|Full) return 0 ;;
  esac
  return 1
}
_cool() {
  _first "$POWER/temp"; _bt="$_V"
  # Missing thermal evidence is not permission to compile on a charger.
  case "$_bt" in ''|*[!0-9-]*) return 1 ;; esac
  [ "$_bt" -lt "$HOT" ]
}
_charge_session() {
  _cs_state=0; _charging && _cs_state=1
  _first "$BOOTID"; _cs_boot="${_V:-unknown}"
  _key "$CHARGE" state; _cs_old="$_V"
  _key "$CHARGE" boot; _cs_oboot="$_V"
  _key "$CHARGE" batch; _cs_batch="$_V"
  case "$_cs_batch" in 0|1) ;; *) _cs_batch=0 ;; esac
  if [ "$_cs_state" != "$_cs_old" ] || [ "$_cs_boot" != "$_cs_oboot" ]; then
    _cs_batch=0
    mkdir -p "$D" 2>/dev/null
    { echo "state=$_cs_state"; echo "batch=0"; echo "boot=$_cs_boot"; } > "$CHARGE.tmp" 2>/dev/null && mv -f "$CHARGE.tmp" "$CHARGE"
  fi
}
_charge_batch_consume() {
  [ "$_cs_state" = 1 ] && [ "$_cs_batch" = 0 ] || return 1
  { echo 'state=1'; echo 'batch=1'; echo "boot=$_cs_boot"; } > "$CHARGE.tmp" 2>/dev/null && mv -f "$CHARGE.tmp" "$CHARGE" || return 1
  _cs_batch=1
}
_running() {
  [ -d "$LOCK" ] || return 1
  _lp=""; read -r _lp < "$LOCK/pid" 2>/dev/null
  case "$_lp" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$_lp" 2>/dev/null
}
_note() {
  mkdir -p "$D" 2>/dev/null
  { [ -f "$LOG" ] && tail -n 39 "$LOG"; printf '%s|%s|%s|%s\n' "$(_now)" "$1" "$2" "$3"; } > "$LOG.tmp" 2>/dev/null \
    && mv -f "$LOG.tmp" "$LOG"
}
_excluded() {
  [ -s "$EXCL" ] && grep -qxF "$1" "$EXCL" 2>/dev/null
}
_observer_policy_sync() {
  _ops="$MODDIR/runtime/asb_zygisk.sh"
  [ -f "$_ops" ] || { echo 'observer_policy=unavailable'; return 1; }
  if ASB_ZYGISK_MODDIR="$MODDIR" MODDIR="$MODDIR" ASB_ZYGISK_DIR="${ASB_ZYGISK_DIR:-$D/zygisk_observer}" \
     ASB_ZYGISK_AOT_EXCLUDE="$EXCL" ASB_ZYGISK_AOT_COUNT="$CUM" \
     sh "$_ops" sync >/dev/null 2>&1; then
    echo 'observer_policy=synced'
    return 0
  fi
  echo 'observer_policy=failed'
  return 1
}
# "<pkg>_zygote" is an app zygote, not an app: a provider that does not flag child zygotes let
# it into the ledger as a top-app start. Older counts carrying such names are dropped here too.
#
# The totals fade: every AGE_S they are halved ("h <epoch>" is the last time), and a halved total
# above AGE_TOP is set to it. A total that only grew kept the first place for good - an app that
# once restarted thousands of times in front stayed ahead of the ones opened every day. A count
# without that line has collected for an unknown time and is halved at once. The order of the
# others does not change, and what an app started in this boot (the third field) is never touched,
# so no start is counted twice.
_count_update() {
  _first "$BOOTID"; _bid="$_V"
  _obid=""; [ -r "$CUM" ] && { read -r _ok _obid _ox < "$CUM"; } 2>/dev/null
  _same=0; [ -n "$_bid" ] && [ "$_bid" = "$_obid" ] && [ "$_ok" = b ] && _same=1
  [ -d "$D" ] || mkdir -p "$D" 2>/dev/null
  set -- "$RUN"/state.*.tsv
  awk -v same="$_same" -v bid="${_bid:-none}" -v cf="$CUM" -v out="$CUM.tmp" -v now="$(_now)" -v age="$AGE_S" -v top_max="$AGE_TOP" '
    BEGIN {
      while ((getline ln < cf) > 0) {
        n = split(ln, f, " ")
        if (n == 2 && f[1] == "h" && f[2] ~ /^[0-9]+$/) at = f[2]
        if (n == 3 && f[1] ~ /^[A-Za-z0-9_.]+$/ && f[1] !~ /_zygote$/) { tot[f[1]] = f[2] + 0; last[f[1]] = same ? f[3] + 0 : 0 }
      }
      # A clock not set yet (1970 after a boot) says nothing about the age; one set back restarts it.
      if (now + 0 > 1600000000) {
        if (at == "" || now - at >= age) {
          for (p in tot) { tot[p] = int(tot[p] / 2); if (tot[p] > top_max) tot[p] = top_max }
          at = now
        } else if (now + 0 < at + 0) at = now
      }
      for (i = 1; i < ARGC; i++) while ((getline ln < ARGV[i]) > 0) {
        if (substr(ln, 1, 2) != "L\t") continue
        split(ln, f, "\t"); if (f[2] ~ /^[A-Za-z0-9_.]+$/ && f[2] !~ /_zygote$/) top[f[2]] += f[5]
      }
      for (p in top) if (top[p] > 0) { c = top[p]; l = last[p] + 0; tot[p] += (c >= l) ? c - l : c; last[p] = c }
      m = 0; for (p in tot) m++
      # No more than 64 apps are kept: the least opened go.
      while (m > 64) {
        lp = ""; for (p in tot) if (lp == "" || tot[p] < ls || (tot[p] == ls && p > lp)) { lp = p; ls = tot[p] }
        delete tot[lp]; m--
      }
      print "b " bid > out
      if (at != "") print "h " at > out
      for (p in tot) print p, tot[p] + 0, last[p] + 0 > out
    }' "$@" 2>/dev/null && mv -f "$CUM.tmp" "$CUM" 2>/dev/null
  return 0
}
_launch_scan() {
  _key "$SCAN" scan; _since="$_V"
  case "$_since" in ''|*[!0-9]*) _since=0 ;; esac
  [ -d "$D" ] || mkdir -p "$D" 2>/dev/null
  # V67-test6: with a known last event the log is asked for what came after it instead of the whole
  # buffer every five minutes. An empty answer then means "nothing new", not "no events buffer".
  _evn=0; _evt=""
  _key "$SCAN" ev; if [ "$_since" -gt 0 ] && [ "$_V" = 1 ]; then _evt="$_since.000"; fi
  _new="$(if [ -n "$_evt" ]; then logcat -b events -d -v epoch -T "$_evt" -s wm_activity_launch_time:I am_proc_start:I 2>/dev/null && echo 'ASB_LC_OK'
  else logcat -b events -d -v epoch -s wm_activity_launch_time:I am_proc_start:I 2>/dev/null; fi | awk -v since="$_since" '
    {
      t = int($1 + 0); if (t <= since) next
      if (index($0, "am_proc_start: [")) {
        s = $0; sub(/.*am_proc_start: \[/, "", s); n = split(s, f, ",")
        if (n >= 5 && f[5] ~ /activity/) { p = f[4]; sub(/:.*/, "", p); ps[p] = t }
        next
      }
      if (index($0, "wm_activity_launch_time: [")) {
        s = $0; sub(/.*wm_activity_launch_time: \[/, "", s); sub(/\].*/, "", s); n = split(s, f, ",")
        if (n < 4) next
        p = f[3]; sub(/\/.*/, "", p); ms = f[n] + 0
        cold = ((p in ps) && t - ps[p] >= 0 && t - ps[p] <= 15) ? 1 : 0
        if (cold) delete ps[p]
        if (p ~ /^[A-Za-z0-9_.]+$/ && ms > 0 && ms < 60000) printf "%d|%s|%d|%d\n", t, p, ms, cold
      }
    }
    END { if (NR > 0) print "ASB_EV_END" }' 2>/dev/null)"
  case "$_new" in
  *ASB_EV_END)
    # The marker goes, and the line break before it.
    _evn=1; _new="${_new%ASB_EV_END}"; _new="${_new%?}" ;;
  *)
    _new="$(logcat -d -v epoch -s ActivityTaskManager:I ActivityManager:I 2>/dev/null | awk -v since="$_since" '
      {
        t = int($1 + 0); if (t <= since) next
        if (match($0, /Start proc [0-9]+:[A-Za-z0-9_.]+/) && $0 ~ /for [a-z-]*activity/) {
          s = substr($0, RSTART + 11, RLENGTH - 11); sub(/^[0-9]+:/, "", s); ps[s] = t; next
        }
        if (match($0, /Displayed [A-Za-z0-9_.]+\//)) {
          p = substr($0, RSTART + 10, RLENGTH - 11)
          if (!match($0, /: \+[0-9]+(s[0-9]+)?ms/) && !match($0, /: \+[0-9]+s/)) next
          v = substr($0, RSTART + 3, RLENGTH - 3); ms = 0
          if (v ~ /^[0-9]+s/) { split(v, q, "s"); ms = (q[1] + 0) * 1000 + (q[2] + 0) } else ms = v + 0
          cold = ((p in ps) && t - ps[p] >= 0 && t - ps[p] <= 15) ? 1 : 0
          if (cold) delete ps[p]
          if (ms > 0 && ms < 60000) printf "%d|%s|%d|%d\n", t, p, ms, cold
        }
      }' 2>/dev/null)" ;;
  esac
  _last="$_since"
  if [ -n "$_new" ]; then
    { [ -f "$LAUNCH" ] && cat "$LAUNCH"; printf '%s\n' "$_new"; } | _launch_trim > "$LAUNCH.tmp" 2>/dev/null && mv -f "$LAUNCH.tmp" "$LAUNCH"
    _last="$(tail -n 1 "$LAUNCH" | cut -d'|' -f1)"
  fi
  case "$_last" in ''|*[!0-9]*) _last="$_since" ;; esac
  { echo "scan=${_last:-0}"; echo "at=$(_now)"; echo "ev=$_evn"; } > "$SCAN" 2>/dev/null
}
_launch_trim() {
  awk -F'|' '
    { r[NR] = $0; k[NR] = ($4 == 1); if (k[NR]) c++ }
    END {
      cm = (c > 300) ? 300 : c; wm = 400 - cm
      for (i = NR; i > 0; i--) if (k[i] ? cm-- > 0 : wm-- > 0) o[i] = 1
      for (i = 1; i <= NR; i++) if (i in o) print r[i]
    }'
}
_filter() {
  _fx="$(dumpsys package "$1" 2>/dev/null | sed -n '/^Dexopt state:/,/^[^ ]/p')"
  case "$_fx" in *'[status='*) ;; *) _fx="$(pm art dump "$1" 2>/dev/null)" ;; esac
  printf '%s\n' "$_fx" | awk '
    /\[status=/ {
      s = $0; sub(/.*\[status=/, "", s); sub(/\].*/, "", s)
      r = "-"; if ($0 ~ /\[reason=/) { r = $0; sub(/.*\[reason=/, "", r); sub(/\].*/, "", r) }
      if (first == "") first = s " " r
      if ($0 ~ /primary-abi/) { print s " " r; done = 1; exit }
    }
    END { if (!done) print (first == "" ? "unknown -" : first) }'
}
_weak() {
  case "$1" in
    verify|quicken|extract|assume-verified|run-from-apk|run-from-apk-fallback|run-from-vdex-fallback|space|space-profile|error) return 0 ;;
  esac
  return 1
}
_strong() {
  case "$1" in speed-profile|speed|everything|everything-profile) return 0 ;; esac
  return 1
}
_home() {
  _hh="$(head -n 1 "${ASB_ZA_LCACHE:-/data/adb/asb/smart_auth/launcher}" 2>/dev/null)"; _hd="${_hh%%\|*}"; _hh="${_hh#*\|}"
  if [ "$_hd" != $(( $(_now) / 86400 )) ] || ! _pkgok "$_hh"; then
    _hh="$(_t5 cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null \
      | tr -d '\r' | sed -n 's#^\([A-Za-z0-9_.]*\)/.*#\1#p' | tail -n 1)"
    _pkgok "$_hh" || _hh=
  fi
  echo "$_hh"
}
_t5() { if command -v timeout >/dev/null 2>&1; then timeout 5 "$@"; else "$@"; fi; }
_ranked() {
  awk -v home="$1" -v cf="$CUM" -v lf="$LAUNCH" -v kf="$CLASSES" -v xf="$EXCL" '
    BEGIN {
      while ((getline ln < xf) > 0) x[ln] = 1
      while ((getline ln < cf) > 0) { n = split(ln, f, " "); if (n == 3 && f[1] ~ /^[A-Za-z0-9_.]+$/ && f[1] !~ /_zygote$/) z[f[1]] = f[2] + 0 }
      while ((getline ln < lf) > 0) { n = split(ln, f, "|"); if (n == 4 && f[2] ~ /^[A-Za-z0-9_.]+$/) e[f[2]]++ }
      while ((getline ln < kf) > 0) if (ln ~ /^slow=[A-Za-z0-9_.]+$/) sl[substr(ln, 6)] = 1
      for (p in z) sc[p] = z[p]
      for (p in e) if (!(p in sc) || e[p] > sc[p]) sc[p] = e[p]
      if (home != "") { sl[home] = 1; if (sc[home] + 0 < 2) sc[home] = 2 }
      for (p in sc) if (!(p in x)) print p, sc[p], (p in sl) ? 1 : 0
    }' | awk '$2 >= 2' | sort -k3,3nr -k2,2nr | head -n "$(( TOP + 4 ))" | awk '{ print $1, $2 }'
}
# An app whose ART state cannot be read can never be compiled, so it takes none of the TOP places:
# the ranking is read a few apps further down instead. Two such rows are still written, for the
# notice on the page, and so is every row with a compile on record - one failed read must not
# lose its before/after times.
_refresh() {
  _rt="$(_now)"
  mkdir -p "$D" 2>/dev/null
  true > "$APPS.new" 2>/dev/null || return 0
  _kn=0; _un=0
  _ranked "$(_home)" | while read -r _rp _rn; do
    _pkgok "$_rp" || continue
    _old="$(grep -m1 "^$_rp|" "$APPS" 2>/dev/null)"
    _fr="$(_filter "$_rp")"
    _f="${_fr%% *}"; _r="${_fr#* }"
    case "$_f" in ''|*[!a-z-]*) _f=unknown ;; esac
    case "$_r" in ''|*[!A-Za-z0-9_.-]*) _r=- ;; esac
    _tr="$(printf '%s' "$_old" | cut -d'|' -f6)"; _res="$(printf '%s' "$_old" | cut -d'|' -f7)"
    _ca="$(printf '%s' "$_old" | cut -d'|' -f8)"; _bf="$(printf '%s' "$_old" | cut -d'|' -f9)"
    if [ "$_f" = unknown ]; then
      case "${_ca:-0}" in
        0|*[!0-9]*) [ "$_un" -lt 2 ] || continue; _un=$((_un + 1)) ;;
      esac
    else
      _kn=$((_kn + 1))
    fi
    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$_rp" "$_rn" "$_f" "$_r" "$_rt" "${_tr:-0}" "${_res:--}" "${_ca:-0}" "${_bf:--}" >> "$APPS.new"
    [ "$_kn" -lt "$TOP" ] || break
  done
  mv -f "$APPS.new" "$APPS" 2>/dev/null
}
_due() {
  [ -s "$APPS" ] || return 0
  _ck=""; { IFS='|' read -r _d1 _d2 _d3 _d4 _ck _d6 < "$APPS"; } 2>/dev/null
  case "$_ck" in ''|*[!0-9]*) return 0 ;; esac
  [ $(( $(_now) - _ck )) -ge "$REFRESH" ]
}
_candidates() {
  _cn="$(_now)"
  awk -F'|' -v now="$_cn" -v retry="$RETRY" -v upd="$RETRY_UPD" -v lg="$LOG" -v xf="$EXCL" '
    # The log also answers for an app that left the top list and came back: its row is new and says
    # "never tried", and a field phone compiled the same system app on two nights in a row.
    BEGIN {
      while ((getline ln < xf) > 0) x[ln] = 1
      while ((getline ln < lg) > 0) { n = split(ln, f, "|"); if (n >= 3 && f[3] ~ /^(compiled|no_profile|failed|timeout)$/) { lt[f[2]] = f[1] + 0; lr[f[2]] = f[3] } }
    }
    { t = $6 + 0; r = $7; if (lt[$1] > t) { t = lt[$1]; r = lr[$1] } }
    !($1 in x) && $3 ~ /^(verify|quicken|extract|assume-verified|run-from-apk|run-from-apk-fallback|run-from-vdex-fallback|space|space-profile|error)$/ && (now - t >= retry || (r == "compiled" && $4 ~ /^install/ && now - t >= upd)) { print $1 }' "$APPS" 2>/dev/null
}
_set_row() {
  awk -F'|' -v OFS='|' -v p="$1" -v f="$2" -v r="$3" -v tr="$4" -v res="$5" -v ca="$6" -v bf="$7" -v ck="$(_now)" '
    $1 == p { $3 = f; $4 = r; $5 = ck; $6 = tr; $7 = res; if (ca != "") $8 = ca; $9 = bf } { print }' "$APPS" > "$APPS.t" 2>/dev/null \
    && mv -f "$APPS.t" "$APPS"
}
_compile_run() {
  mkdir -p "$D" 2>/dev/null
  if ! mkdir "$LOCK" 2>/dev/null; then
    _running && return 0
    rm -rf "$LOCK" 2>/dev/null
    mkdir "$LOCK" 2>/dev/null || return 0
  fi
  echo $$ > "$LOCK/pid"
  _done=0
  for _cp in $(_candidates); do
    [ "$_done" -lt "$MAXRUN" ] || break
    _pkgok "$_cp" || continue
    _excluded "$_cp" && continue
    [ -f "$ON" ] || break
    if ! _charging || ! _screen_off || ! _cool; then _note "$_cp" stopped -; break; fi
    _b="$(_filter "$_cp")"; _bf="${_b%% *}"
    if _strong "$_bf"; then _set_row "$_cp" "$_bf" "${_b#* }" "$(_now)" already "" "$_bf"; continue; fi
    if command -v timeout >/dev/null 2>&1; then
      _o="$(timeout "$CTIME" pm compile -r bg-dexopt "$_cp" 2>&1)"; _rc=$?
      case "$_o" in *Success*) ;; *) [ "$_rc" = 124 ] || { _o="$(timeout "$CTIME" pm compile -m speed-profile "$_cp" 2>&1)"; _rc=$?; } ;; esac
    else
      _o="$(pm compile -r bg-dexopt "$_cp" 2>&1)"; _rc=$?
      case "$_o" in *Success*) ;; *) _o="$(pm compile -m speed-profile "$_cp" 2>&1)"; _rc=$? ;; esac
    fi
    _a="$(_filter "$_cp")"; _af="${_a%% *}"
    _t="$(_now)"
    if _strong "$_af"; then
      _set_row "$_cp" "$_af" "${_a#* }" "$_t" compiled "$_t" "$_bf"; _note "$_cp" compiled "$_bf>$_af"
    elif [ "$_rc" = 124 ]; then
      _set_row "$_cp" "$_af" "${_a#* }" "$_t" timeout "" "$_bf"; _note "$_cp" timeout "$_bf"
    elif [ "$_af" = "$_bf" ]; then
      _set_row "$_cp" "$_af" "${_a#* }" "$_t" no_profile "" "$_bf"; _note "$_cp" no_profile "$_bf"
    else
      _set_row "$_cp" "$_af" "${_a#* }" "$_t" failed "" "$_bf"; _note "$_cp" failed "$_bf>$_af"
    fi
    _done=$((_done + 1))
  done
  rm -rf "$LOCK" 2>/dev/null
}
_asb_compiled() {
  [ "$(awk -F'|' -v p="$1" '$1 == p { print $7; exit }' "$APPS" 2>/dev/null)" = compiled ] && return 0
  [ -s "$LOG" ] && awk -F'|' -v p="$1" '$2 == p && $3 == "compiled" { f = 1 } END { exit !f }' "$LOG" 2>/dev/null
}
_reset() {
  _rb="$(_filter "$1")"; _rbf="${_rb%% *}"
  if command -v timeout >/dev/null 2>&1; then
    _ro="$(timeout "$CTIME" pm compile --reset "$1" 2>&1)"
  else
    _ro="$(pm compile --reset "$1" 2>&1)"
  fi
  _ra="$(_filter "$1")"; _raf="${_ra%% *}"
  case "$_rbf" in ''|*[!a-z-]*) _rbf=unknown ;; esac
  case "$_raf" in ''|*[!a-z-]*) _raf=unknown ;; esac
  case "$_ro" in
    *Success*) _note "$1" reset "$_rbf>$_raf"; echo 'reset=ok' ;;
    *) _note "$1" reset_failed "$_rbf>$_raf"; echo 'reset=failed' ;;
  esac
}
_exclude() {
  _pkgok "$1" || { echo 'result=bad_request'; return 2; }
  mkdir -p "$D" 2>/dev/null
  { [ -s "$EXCL" ] && grep -vxF "$1" "$EXCL"; echo "$1"; } | tail -n 64 > "$EXCL.tmp" 2>/dev/null && mv -f "$EXCL.tmp" "$EXCL" \
    || { rm -f "$EXCL.tmp" 2>/dev/null; echo 'result=failed'; return 1; }
  if ! _asb_compiled "$1"; then
    echo 'reset=skipped'
  elif [ "${ASB_ZA_SYNC:-0}" = 1 ]; then
    _reset "$1"
  else
    MODDIR="$MODDIR" sh "$0" reset "$1" >/dev/null 2>&1 &
    echo 'reset=started'
  fi
  if [ -f "$APPS" ]; then
    awk -F'|' -v p="$1" '$1 != p' "$APPS" > "$APPS.t" 2>/dev/null && mv -f "$APPS.t" "$APPS"
  fi
  if _observer_policy_sync; then
    echo 'result=excluded'
  else
    echo 'result=partial reason=observer_policy'
    return 1
  fi
}
_include() {
  _pkgok "$1" || { echo 'result=bad_request'; return 2; }
  if [ -s "$EXCL" ]; then
    grep -vxF "$1" "$EXCL" > "$EXCL.tmp" 2>/dev/null
    if [ -s "$EXCL.tmp" ]; then mv -f "$EXCL.tmp" "$EXCL"; else rm -f "$EXCL.tmp" "$EXCL" 2>/dev/null; fi
  fi
  if _observer_policy_sync; then
    echo 'result=included'
  else
    echo 'result=partial reason=observer_policy'
    return 1
  fi
}
_tick() {
  [ -f "$ON" ] || return 0
  _zn=""; _zn="$(_now)"
  _charge_session
  _key "$SCAN" at; _sa="$_V"
  case "$_sa" in ''|*[!0-9]*) _sa=0 ;; esac
  if ! _screen_off || [ $(( $(_now) - _sa )) -ge 1800 ]; then _launch_scan; fi
  _count_update
  _due && _refresh
  _charging && _screen_off && _cool || return 0
  _running && return 0
  [ -n "$(_candidates)" ] || return 0
  [ "$_cs_batch" = 0 ] || return 0
  _charge_batch_consume || return 0
  _zn=""   # a compile takes minutes: it reads the clock itself
  if [ "${ASB_ZA_SYNC:-0}" = 1 ]; then _compile_run; else MODDIR="$MODDIR" sh "$0" compile-run >/dev/null 2>&1 & fi
}
_status() {
  echo 'version=1'
  [ -f "$ON" ] && echo 'enabled=1' || echo 'enabled=0'
  [ -n "$(cat "$RUN"/state.*.tsv 2>/dev/null | awk -F'\t' '$1 == "L"' | head -1)" ] && echo 'ledger=1' || echo 'ledger=0'
  _charging && echo 'charging=1' || echo 'charging=0'
  _screen_off && echo 'screen=0' || echo 'screen=1'
  _running && echo 'running=1' || echo 'running=0'
  _csb="$(sed -n 's/^batch=//p' "$CHARGE" 2>/dev/null | head -n 1)"
  case "$_csb" in 0) echo 'last_charge_batch=available' ;; 1) echo 'last_charge_batch=used' ;; *) echo 'last_charge_batch=unknown' ;; esac
  _ck="$(head -n 1 "$APPS" 2>/dev/null | cut -d'|' -f5)"
  echo "checked=${_ck:-0}"
  _lc="$(grep -c '|' "$LAUNCH" 2>/dev/null)"
  echo "launches=${_lc:-0}"
  [ -s "$APPS" ] && awk -F'|' -v lf="$LAUNCH" '
    function med(p, lo, hi,   i, m, s, k, x, j) {
      delete w; delete u; m = 0
      for (i = 1; i <= cnt[p]; i++) if (tt[p, i] >= lo && tt[p, i] < hi) w[++m] = vv[p, i]
      s = (m > 15) ? m - 15 : 0; k = 0
      for (i = s + 1; i <= m; i++) u[++k] = w[i]
      for (i = 2; i <= k; i++) { x = u[i]; j = i - 1; while (j >= 1 && u[j] > x) { u[j + 1] = u[j]; j-- } u[j + 1] = x }
      if (k == 0) return "0|0"
      return k "|" ((k % 2) ? u[(k + 1) / 2] : int((u[k / 2] + u[k / 2 + 1]) / 2))
    }
    BEGIN {
      while ((getline ln < lf) > 0) {
        n = split(ln, f, "|")
        if (n == 4 && f[4] == 1) { c = ++cnt[f[2]]; tt[f[2], c] = f[1] + 0; vv[f[2], c] = f[3] + 0 }
      }
    }
    NF >= 9 && $1 ~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/ {
      ca = ($8 ~ /^[0-9]+$/) ? $8 + 0 : 0
      pre = (ca > 0) ? med($1, 0, ca) : "0|0"; post = (ca > 0) ? med($1, ca, 9999999999) : "0|0"
      printf "app|%s|%s|%s|%s|%s|%s|%d|%s|%s|%s|%s\n", $1, $2, $3, $4, ($6 == "" ? 0 : $6), ($7 == "" ? "-" : $7), ca, ($9 == "" ? "-" : $9), med($1, 0, 9999999999), pre, post
    }' "$APPS" 2>/dev/null
  [ -s "$EXCL" ] && while IFS= read -r _xp; do
    _pkgok "$_xp" && printf 'exclude|%s\n' "$_xp"
  done < "$EXCL"
  [ -s "$LOG" ] && tail -n 12 "$LOG" | while IFS='|' read -r _le _lp _lw _ld; do
    _pkgok "$_lp" && printf 'event|%s|%s|%s|%s\n' "$_le" "$_lp" "$_lw" "$_ld"
  done
  return 0
}

case "${1:-status}" in
  status) _status ;;
  enable)
    mkdir -p "$D" 2>/dev/null
    true > "$ON" 2>/dev/null || { echo 'result=failed'; exit 1; }
    if [ "${ASB_ZA_SYNC:-0}" = 1 ]; then
      _launch_scan; _count_update; _refresh
    else
      MODDIR="$MODDIR" sh "$0" refresh </dev/null >/dev/null 2>&1 &
    fi
    echo 'result=enabled' ;;
  refresh) [ -f "$ON" ] || exit 0; _launch_scan; _count_update; _refresh ;;
  disable) rm -f "$ON" 2>/dev/null; echo 'result=disabled' ;;
  tick) _tick ;;
  scan) _launch_scan ;;
  compile-run) _compile_run ;;
  exclude) _exclude "${2:-}" || exit $? ;;
  include) _include "${2:-}" || exit $? ;;
  reset) _pkgok "${2:-}" || { echo 'result=bad_request'; exit 2; }; _reset "$2" ;;
  restore-all) rm -rf "$EXCL" "$EXCL.tmp" "$ON" "$APPS" "$APPS.new" "$APPS.t" "$CUM" "$CUM.tmp" "$CUM.new" "$LAUNCH" "$LAUNCH.tmp" "$SCAN" "$LOG" "$LOG.tmp" "$LOCK" "$CHARGE" "$CHARGE.tmp" 2>/dev/null; _observer_policy_sync >/dev/null 2>&1 || true ;;
  *) echo 'result=bad_request'; exit 2 ;;
esac
exit 0
