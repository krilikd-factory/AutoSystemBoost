# shellcheck shell=sh
# Sourced by asb_log_full_day.sh (the infinite log). Two timelines the owner asked for to settle
# questions that a single asbdiag snapshot cannot:
#
# 1. Bluetooth codec / sample rate over time (the "192 kHz does not always hold" report). The
#    codec helper's own state file and its last-8 ledger are read on every poll (two small file
#    reads, no dumpsys); a row is written only when something changed - route, playback,
#    codec, quality, rate, outcome, rearm, helper alive. The stack's own A2DP codec readout
#    (dumpsys bluetooth_manager) is taken only on such a change while the route is Bluetooth,
#    at most once per LKS_STACK_MIN_S seconds. New ledger lines are copied with wall time and
#    the boot they belong to, so the seconds-long 96 kHz windows around playback start, route
#    changes and reboots survive in the capture even when no poll lands inside them.
# 2. KRILIKD kernel + KriZygisk stack per boot: kernel identity, exec gate node, KriZygisk
#    version, monitor mode, injection / daemon state, crash protection, Safe mode, and the
#    KriZygisk kernel-log mirror. A full snapshot at the capture start, at every boot the
#    capture survives and whenever the compact state changes; otherwise nothing is written.
#    BORE switched by ASB itself (kernel_bore=auto) is one line of bore_switches.tsv instead.
#    The snapshot also holds the scheduler (BORE), the I/O scheduler of each sd* disk, zram,
#    TCP congestion control and KriZygisk's own diagnostics status (+/- lines and Result);
#    at start, boot and end the count of kernel-module load errors, and from boot or end on
#    the tombstones written since the capture started (name, time, process, signal).
#    KriZygisk's own events.log (module load failures, crash-guard suspensions, canary,
#    integrity, self-test, bisect) is copied at the same moments into krizygisk_events.tsv:
#    only lines written since the capture started, each once.
# 3. Kernel sleep per tick (kstate_trace.tsv): the KRILIKD energy counter (suspends, sleep and
#    awake time and charge), /sys/power/suspend_stats and the first line of each PSI file.
#    Shell built-ins only - no process is started for it. Two screen columns (format 2): the
#    display at the tick before the row, where the row's interval starts, and at this tick.
#
# Read-only: nothing here writes a setting, a property or another module's file.

LKS_BT_STATE="${ASB_LKS_BT_STATE:-/data/adb/asb/bt_ldac.state}"
LKS_BT_PID="${ASB_LKS_BT_PID:-/data/adb/asb/bt_ldac.pid}"
if [ -n "${ASB_LKS_KZ_WORK:-}" ]; then
  LKS_KZ_WORK="$ASB_LKS_KZ_WORK"
else
  # KriZygisk's work dir moved nyazygisk -> kzd in v4.5; probe known names (builtins only).
  LKS_KZ_WORK=/data/system_de/kzd
  for _kzc in /data/system_de/kzd /data/system_de/nyazygisk /data/system_de/neozygisk; do
    [ -r "$_kzc/module.prop" ] && { LKS_KZ_WORK="$_kzc"; break; }
  done
fi
LKS_KZ_DIAG="${ASB_LKS_KZ_DIAG:-/data/adb/krizygisk}"
LKS_KZ_MOD="${ASB_LKS_KZ_MOD:-/data/adb/modules/krizygisk}"
# KriZygisk up to v4.8 is installed as zygisksu.
[ -n "${ASB_LKS_KZ_MOD:-}" ] || [ -d "$LKS_KZ_MOD" ] || LKS_KZ_MOD=/data/adb/modules/zygisksu
LKS_MODS="${ASB_LKS_MODS:-/data/adb/modules}"
LKS_GATE="${ASB_LKS_GATE:-/dev/krilikd_exec_gate}"
LKS_CAPS="${ASB_LKS_CAPS:-/sys/kernel/krilikd/caps}"
LKS_PROC="${ASB_LKS_PROC:-/proc}"
LKS_STACK_MIN_S="${ASB_LKS_STACK_MIN_S:-20}"
LKS_ENERGY="${ASB_LKS_ENERGY:-/sys/kernel/krilikd/energy}"
LKS_SUSP="${ASB_LKS_SUSP:-/sys/power/suspend_stats}"
LKS_PSI="${ASB_LKS_PSI:-/proc/pressure}"
LKS_SYSCTL="${ASB_LKS_SYSCTL:-/proc/sys}"
LKS_BLOCK="${ASB_LKS_BLOCK:-/sys/block}"
LKS_TOMB="${ASB_LKS_TOMB:-/data/tombstones}"
LKS_KZ_DIAGSH="${ASB_LKS_KZ_DIAGSH:-$LKS_KZ_MOD/diagnostics.sh}"
LKS_CODEC_SIG=""
LKS_STACK_SIG=""
LKS_STACK_AT=0
LKS_CODEC_REST=""
LKS_STACK_LAST=""

lks_kv() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }
# Several keys of a small file in one built-in pass: LKV_<key> for every key named after the
# file, the first line of each, empty when there is none. For the reads of every tick.
lks_kvs() {
  _lkf="$1"; shift
  for _lkk in "$@"; do eval "LKV_$_lkk="; done
  _lks=" $* "
  [ -r "$_lkf" ] || return 0
  while IFS= read -r _lkl || [ -n "$_lkl" ]; do
    _lkk="${_lkl%%=*}"
    case "$_lkk" in ''|"$_lkl"|*[!A-Za-z0-9_]*) continue ;; esac
    case "$_lks" in *" $_lkk "*) _lks="${_lks%" $_lkk "*} ${_lks##*" $_lkk "}"; eval "LKV_$_lkk=\${_lkl#*=}" ;; esac
  done 2>/dev/null < "$_lkf"
  return 0
}
lks_boot() { _lb="$(cut -c1-8 "$LKS_PROC/sys/kernel/random/boot_id" 2>/dev/null)"; printf '%s' "${_lb:-unknown}"; }
lks_uptime() { _lu="$(cut -d' ' -f1 "$LKS_PROC/uptime" 2>/dev/null)"; printf '%s' "${_lu%%.*}"; }
lks_tsv() { printf '%s' "$1" | tr '\t\n' '  '; }

# The helper is alive when its pid file names a live helper process - the same test as _alive()
# in runtime/asb_bt_codec.sh. The pid file is "pid|want|rate|born" (born = the process start
# time from /proc/<pid>/stat), not a bare number: read as one number it never matched, and the
# field report (log 16729) said "helper NOT running" through 9147 s of playback it was serving.
# A reused pid is caught by the start time, another process by its command line.
# The answer in LKS_HELPER, without a process.
lks_helper_read() {
  LKS_HELPER=0
  _lh=""; _lh_q=""; _lh_r=""; _lh_born=""
  [ -r "$LKS_BT_PID" ] || return 0
  IFS='|' read -r _lh _lh_q _lh_r _lh_born 2>/dev/null < "$LKS_BT_PID" || [ -n "$_lh" ] || return 0
  case "$_lh" in ''|*[!0-9]*) return 0 ;; esac
  [ -r "$LKS_PROC/$_lh/cmdline" ] || return 0
  if [ -n "$_lh_born" ]; then
    # Field 22 of stat; the name in field 2 may hold blanks and brackets.
    _lh_st=""; read -r _lh_st 2>/dev/null < "$LKS_PROC/$_lh/stat" || :
    _lh_st="${_lh_st##*") "}"; _lh_n=1
    while [ "$_lh_n" -lt 20 ]; do _lh_st="${_lh_st#* }"; _lh_n=$((_lh_n + 1)); done
    [ "${_lh_st%% *}" = "$_lh_born" ] || return 0
  fi
  # The shell drops the NULs between the arguments itself.
  _lh_st=""; IFS= read -r _lh_st 2>/dev/null < "$LKS_PROC/$_lh/cmdline" || :
  case "$_lh_st" in *asb_btcodec*|*asb.BtCodec*) LKS_HELPER=1 ;; esac
  return 0
}
lks_helper_alive() { lks_helper_read; echo "$LKS_HELPER"; }

# The stack's own view of the active A2DP codec: "LHDC V5 192000 24". Same reading as asbdiag.
lks_stack_codec() {
  dumpsys bluetooth_manager 2>/dev/null | awk '/A2dpStateMachine for .*\(Active\)/ { a = 1 }
    a && /mCodecConfig:/ {
      n = $0; sub(/.*codecName:/, "", n); sub(/,.*/, "", n)
      r = $0; sub(/.*mSampleRate:[^(]*\(/, "", r); sub(/\).*/, "", r)
      b = $0; sub(/.*mBitsPerSample:[^(]*\(/, "", b); sub(/\).*/, "", b)
      print n " " r " " b; exit }'
}

lk_codec_observe() {  # [now]
  _co_now="${1:-$(date +%s)}"
  _co_f="$LK_OUT_DIR/codec_timeline.tsv"
  [ -s "$_co_f" ] || printf '# epoch\tiso\tboot\tuptime\troute\tplayback\tcodec\tquality\trate\tcaps_max\twant_rate\toutcome\trearm\trearm_count\twatch\tlast_event\tstack_codec\tpb_src\n' > "$_co_f" 2>/dev/null
  _co_st="$LKS_BT_STATE"
  _co_codec=none; _co_q=-; _co_rate=-; _co_caps=-; _co_pb=-; _co_out=-; _co_rearm=-; _co_rc=-; _co_ev=-; _co_src=-
  if [ -r "$_co_st" ]; then
    lks_kvs "$_co_st" codec quality rate caps_rates_list playback_active outcome rearm_state rearm_count last_event_action
    _co_codec="$LKV_codec"; _co_q="$LKV_quality"; _co_rate="$LKV_rate"; _co_caps="${LKV_caps_rates_list%%,*}"
    _co_pb="$LKV_playback_active"; _co_src=helper; _co_out="$LKV_outcome"
    _co_rearm="$LKV_rearm_state"; _co_rc="$LKV_rearm_count"; _co_ev="$LKV_last_event_action"
  fi
  # Without the helper the recorder's own poll of the audio service says whether something plays.
  case "$_co_pb" in ''|-) case "${LK_AUDIO_PLAY:-}" in 0|1) _co_pb="$LK_AUDIO_PLAY"; _co_src=recorder ;; esac ;; esac
  lks_kvs "${ASB_LKS_CONFIG:-/data/adb/asb/config.prop}" bt_ldac_rate; _co_want="$LKV_bt_ldac_rate"
  lks_helper_read; _co_watch="$LKS_HELPER"
  _co_route="${LK_AUDIO_ROUTE:-unknown}"
  _co_rest="$_co_route|$_co_src|$_co_codec|$_co_q|$_co_rate|$_co_caps|${_co_want:-?}|$_co_out|$_co_rearm|$_co_watch"
  _co_sig="$_co_pb|$_co_rest"
  if [ "$_co_sig" != "$LKS_CODEC_SIG" ]; then
    LKS_CODEC_SIG="$_co_sig"
    _co_stack=-
    # A row for a start or a stop of playback only the recorder saw repeats the readout of its
    # route: without the helper that would be a stack dump per track, where there was none.
    _co_keep=0
    if [ "$_co_src" = recorder ] && [ "$_co_rest" = "$LKS_CODEC_REST" ]; then
      case "$LKS_STACK_LAST" in ''|-|rate_limited) : ;; *) _co_keep=1 ;; esac
    fi
    LKS_CODEC_REST="$_co_rest"
    case "$_co_route" in
      bt*) if [ "$_co_keep" = 1 ]; then _co_stack="$LKS_STACK_LAST"
           elif [ $((_co_now - LKS_STACK_AT)) -ge "$LKS_STACK_MIN_S" ]; then
             LKS_STACK_AT="$_co_now"; _co_stack="$(lks_stack_codec)"; [ -n "$_co_stack" ] || _co_stack=unreadable
           else _co_stack=rate_limited; fi ;;
    esac
    LKS_STACK_LAST="$_co_stack"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$_co_now" "$(date '+%F %T')" \
      "$(lks_boot)" "$(lks_uptime)" "$_co_route" "${_co_pb:--}" "$(lks_tsv "${_co_codec:--}")" "${_co_q:--}" "${_co_rate:--}" "${_co_caps:--}" \
      "${_co_want:-?}" "${_co_out:--}" "${_co_rearm:--}" "${_co_rc:--}" "$_co_watch" "${_co_ev:--}" "$(lks_tsv "$_co_stack")" "$_co_src" >> "$_co_f" 2>/dev/null
  fi
  # Ledger lines the capture has not copied yet (the helper keeps only its last 8).
  # The same eight lines as at the last copy hold nothing new.
  if [ -r "$_co_st.ledger" ]; then
    _co_led=""
    if command -v lk_slurp >/dev/null 2>&1; then lk_slurp "$_co_st.ledger"; _co_led="$LK_RV"; fi
    [ -n "$_co_led" ] && [ "$_co_led" = "${LKS_LEDGER_SEEN:-}" ] || { lks_ledger_copy "$_co_now" && LKS_LEDGER_SEEN="$_co_led"; }
  fi
  return 0
}

# Copy the helper's new ledger lines, each with the boot it was written in.
#
# The ledger is persistent (/data/adb/asb) and append-only in a sliding window of 8 lines; u=
# is SystemClock.uptimeMillis()/1000 of the writer, so within one boot u never decreases and
# never exceeds /proc/uptime. The old copy keyed "seen" lines by the CURRENT boot, so after a
# reboot - and at every capture start - the previous boot's lines were copied again as this
# boot's (field log 16729: u=740..938 lines at uptime 102). Now:
#  * the last line processed is remembered (.codec_ledger_mark: boot, line); only the lines
#    after it are new;
#  * a drop of u starts another boot; only the last such segment can be this boot's, and only
#    when its newest u is <= this boot's uptime and the file was written since this boot began;
#  * lines after the mark in the mark's own segment were written by the boot the mark was taken
#    in (after the last poll, before a reboot) and keep that boot; anything else is not
#    attributed to any boot and is not copied.
lks_ledger_copy() {  # now
  _lc_now="$1"; _lc_l="$LKS_BT_STATE.ledger"
  _lc_mark="$LK_OUT_DIR/.codec_ledger_mark"
  _lc_led="$LK_OUT_DIR/codec_ledger.tsv"
  [ -s "$_lc_led" ] || printf '# copied_epoch\tboot\tledger line (u = helper uptime s, excludes suspend; sent/read = quality@rate; rearm = forced renegotiation)\n' > "$_lc_led" 2>/dev/null
  _lc_b="$(lks_boot)"; _lc_up="$(lks_uptime)"
  case "$_lc_up" in ''|*[!0-9]*) _lc_up=0 ;; esac
  _lc_mb=""; _lc_mt=""
  if [ -s "$_lc_mark" ]; then
    _lc_mb="$(sed -n 1p "$_lc_mark" 2>/dev/null)"; _lc_mt="$(sed -n 2p "$_lc_mark" 2>/dev/null)"
  elif [ -s "$LK_OUT_DIR/.codec_ledger_seen" ]; then
    # A capture resumed from a build that kept "boot|line" pairs: its newest pair is the mark.
    _lc_ls="$(tail -n 1 "$LK_OUT_DIR/.codec_ledger_seen" 2>/dev/null)"
    _lc_mb="${_lc_ls%%\|*}"; _lc_mt="${_lc_ls#*\|}"
  fi
  # Written since this boot began? (toybox stat, else date -r; unknown counts as yes.)
  _lc_mok=1
  _lc_mtime="$(stat -c %Y "$_lc_l" 2>/dev/null)"
  case "$_lc_mtime" in ''|*[!0-9]*) _lc_mtime="$(date -r "$_lc_l" +%s 2>/dev/null)" ;; esac
  case "$_lc_mtime:$_lc_now" in
    *[!0-9:]*|:*|*:) : ;;
    *) [ "$_lc_mtime" -lt $(( _lc_now - _lc_up - 5 )) ] 2>/dev/null && _lc_mok=0 ;;
  esac
  awk -v e="$_lc_now" -v cur="$_lc_b" -v up="$_lc_up" -v mb="$_lc_mb" -v mt="$_lc_mt" -v mok="$_lc_mok" -v mark="$_lc_mark.tmp" '
    NF { n++; L[n] = $0; U[n] = -1
         if (match($0, /(^| )u=[0-9]+/)) { v = substr($0, RSTART, RLENGTH); sub(/.*u=/, "", v); U[n] = v + 0 } }
    END {
      if (n == 0) exit
      k = 0
      if (mt != "") for (i = n; i >= 1; i--) if (L[i] == mt) { k = i; break }
      seg = 1; S[1] = 1
      for (i = 2; i <= n; i++) { if (U[i] >= 0 && U[i - 1] >= 0 && U[i] < U[i - 1]) seg++; S[i] = seg }
      curok = (mok == 1 && U[n] >= 0 && U[n] <= up + 0)
      for (i = k + 1; i <= n; i++) {
        if (U[i] < 0) continue
        b = ""
        if (S[i] == S[n] && curok) b = cur
        else if (k > 0 && S[i] == S[k] && mb != "") b = mb
        if (b != "") print e "\t" b "\t" L[i]
      }
      print cur > mark; print L[n] > mark
    }' "$_lc_l" >> "$_lc_led" 2>/dev/null
  [ -s "$_lc_mark.tmp" ] && mv -f "$_lc_mark.tmp" "$_lc_mark" 2>/dev/null
  rm -f "$_lc_mark.tmp" "$LK_OUT_DIR/.codec_ledger_seen" 2>/dev/null
  return 0
}

# Forced-renegotiation episodes and below-maximum windows from codec_ledger.tsv (field 2 =
# boot, field 3 = the helper's line), per boot in file order. rearm= is sticky - every later
# line of a successful episode carries rearm=success too - so lines are not episodes: an
# episode starts when rearm enters pending/intermediate_applied and ends at the next
# success (ok) or failed/gave_up/refused (fail); one still open at the end is in progress.
# A success or failure reached from another state without a pending line in the window counts
# once; the first line of a boot sets the state without counting (it may be an earlier episode's).
# Below-maximum windows: read rate under the highest rate the boot's ledger shows, timed by u=
# (helper uptime: excludes suspend, and the phone is awake while it plays).
# stdout: "ok wait fail low_eps low_s" then one "ep<TAB>boot<TAB>u0<TAB>u1<TAB>rate<TAB>max" per window.
lks_ledger_episodes() {  # codec_ledger.tsv
  awk -F'\t' '
    function flush(   j, r, p, open, ul, lr) {
      if (nb == 0) return
      p = ""; open = 0; mx = 0
      for (j = 1; j <= nb; j++) { if (RR[j] > mx) mx = RR[j]; if (SR[j] > mx) mx = SR[j] }
      ul = -1
      for (j = 1; j <= nb; j++) {
        r = RST[j]
        if (r ~ /^(pending|intermediate_applied)/) { if (!open) { open = 1 } }
        else if (r ~ /^success/) { if (open || (p != "" && p !~ /^success/)) ok++; open = 0 }
        else if (r ~ /^(failed|gave_up|refused)/) { if (open || (p != "" && p !~ /^(failed|gave_up|refused)/)) fail++; open = 0 }
        p = r
        if (RR[j] > 0 && mx > 0 && UU[j] >= 0) {
          if (RR[j] < mx && ul < 0) { ul = UU[j]; lr = RR[j] }
          else if (RR[j] >= mx && ul >= 0) { eps++; secs += UU[j] - ul; E[eps] = bt "\t" ul "\t" UU[j] "\t" lr "\t" mx; ul = -1 }
        }
      }
      if (open) wait++
      nb = 0
    }
    /^#/ || NF < 3 { next }
    $2 != bt { flush(); bt = $2 }
    {
      nb++; l = $3
      RST[nb] = ""; if (match(l, /rearm=[^ ]+/)) RST[nb] = substr(l, RSTART + 6, RLENGTH - 6)
      UU[nb] = -1; if (match(l, /(^| )u=[0-9]+/)) { v = substr(l, RSTART, RLENGTH); sub(/.*u=/, "", v); UU[nb] = v + 0 }
      RR[nb] = 0; if (match(l, /read=[^ @]*@[0-9]+/)) { v = substr(l, RSTART, RLENGTH); sub(/.*@/, "", v); RR[nb] = v + 0 }
      SR[nb] = 0; if (match(l, /sent=[^ @]*@[0-9]+/)) { v = substr(l, RSTART, RLENGTH); sub(/.*@/, "", v); SR[nb] = v + 0 }
    }
    END {
      flush()
      printf "%d %d %d %d %d\n", ok, wait, fail, eps, secs
      for (i = 1; i <= eps; i++) print "ep\t" E[i]
    }' "$1" 2>/dev/null
}

# Compact stack state: what changes when the kernel / KriZygisk link changes.
lks_stack_sig() {
  _ss_w="$LKS_KZ_WORK"
  _ss_caps=""
  if [ -r "$LKS_CAPS" ]; then while IFS= read -r _ss_l; do _ss_caps="$_ss_caps;$_ss_l"; done < "$LKS_CAPS"; fi
  # TCP and the disks' I/O schedulers: one built-in read each, so a change is seen. BORE is
  # compared on its own (lk_stack_observe): ASB itself may be the one switching it.
  for _ss_f in "$LKS_SYSCTL/net/ipv4/tcp_congestion_control" "$LKS_BLOCK"/sd*/queue/scheduler "$LKS_BLOCK"/zram*/comp_algorithm; do
    _ss_l=""; [ -r "$_ss_f" ] && read -r _ss_l < "$_ss_f" 2>/dev/null; _ss_caps="$_ss_caps;$_ss_l"
  done
  lks_kvs "$_ss_w/module.prop" monitor_status zygote_64_status zygote_32_status daemon_64_status
  _ss_g=nogate; [ -e "$LKS_GATE" ] && _ss_g=gate
  _ss_m=""; [ -r "$_ss_w/monitor_mode" ] && IFS= read -r _ss_m < "$_ss_w/monitor_mode" 2>/dev/null
  _ss_s=""
  if [ -r "$_ss_w/crash_protection.status" ]; then
    while IFS= read -r _ss_l || [ -n "$_ss_l" ]; do case "$_ss_l" in suspended=*) _ss_s="$_ss_s${_ss_l#suspended=}," ;; esac; done < "$_ss_w/crash_protection.status"
  fi
  _ss_n=normal; [ -e "$LKS_KZ_DIAG/safe_mode" ] && _ss_n=safe
  echo "$_ss_caps|$_ss_g|$_ss_m|$LKV_monitor_status|$LKV_zygote_64_status|$LKV_zygote_32_status|$LKV_daemon_64_status|$_ss_s|$_ss_n"
}

lk_stack_snapshot() {  # tag
  _sn_f="$LK_OUT_DIR/stack_timeline.txt"
  _sn_w="$LKS_KZ_WORK"
  {
    echo "===== STACK $1 $(date '+%F %T') epoch=$(date +%s) boot=$(lks_boot) uptime=$(lks_uptime) ====="
    echo "kernel_release=$(uname -r 2>/dev/null)"
    # The whole first line (bounded): a cut at 300 bytes lost the build date (field log 16729).
    echo "kernel_version=$(head -n 1 "$LKS_PROC/version" 2>/dev/null | head -c 1024 | tr -d '\n')"
    # uname can be a fixed SUSFS text; the release in /proc/version is the running kernel's.
    _sn_v="$(awk 'NR == 1 { print $3 }' "$LKS_PROC/version" 2>/dev/null)"
    [ -z "$_sn_v" ] || echo "uname_spoof=$([ "$_sn_v" = "$(uname -r 2>/dev/null)" ] && echo no || echo yes)"
    # The caps file is the marker (SUSFS can spoof uname); the name is only a fallback for old builds.
    if [ -r "$LKS_CAPS" ] || { uname -r 2>/dev/null; cat "$LKS_PROC/version" 2>/dev/null; } | grep -qi krilikd; then echo "krilikd_marker=yes"; else echo "krilikd_marker=no"; fi
    echo "exec_gate_node=$([ -e "$LKS_GATE" ] && echo present || echo absent)"
    if [ -r "$LKS_CAPS" ]; then
      echo "krilikd_caps_contract=$(sed -n 's/^contract=//p' "$LKS_CAPS" | head -n 1 | tr -cd '0-9' | cut -c1-4)"
      echo "krilikd_tokens=$(sed -n 's/^tokens=//p' "$LKS_CAPS" | head -n 1 | tr -cd 'A-Z0-9_ ' | cut -c1-120 | sed 's/^ *//; s/ *$//')"
      echo "krilikd_stack_id=$(sed -n 's/^stack_id=//p' "$LKS_CAPS" | head -n 1 | tr -cd 'a-z0-9-' | cut -c1-20)"
    else
      echo "krilikd_caps=absent"
    fi
    if [ -r "$LKS_KZ_MOD/module.prop" ]; then
      echo "krizygisk_module=$(lks_kv "$LKS_KZ_MOD/module.prop" name | tr -d '\n') $(lks_kv "$LKS_KZ_MOD/module.prop" version) code=$(lks_kv "$LKS_KZ_MOD/module.prop" versionCode)"
      echo "krizygisk_disabled=$([ -e "$LKS_KZ_MOD/disable" ] && echo yes || echo no)"
    else
      echo "krizygisk_module=absent"
    fi
    # The rest of the stack by what is installed; the two of our own are named when absent too.
    # krisufs is the id KriSUSFS had up to v0.1.3.
    for _sn_k in krisusfs krisufs krintegrity teesim tricky_store playintegrityfork; do
      if [ -r "$LKS_MODS/$_sn_k/module.prop" ]; then
        if [ -e "$LKS_MODS/$_sn_k/disable" ]; then _sn_v=disabled; else _sn_v=enabled; fi
        echo "stack_module.$_sn_k=$(lks_kv "$LKS_MODS/$_sn_k/module.prop" version) code=$(lks_kv "$LKS_MODS/$_sn_k/module.prop" versionCode) $_sn_v"
      else
        case "$_sn_k" in krisusfs|krintegrity) echo "stack_module.$_sn_k=absent" ;; esac
      fi
    done
    echo "monitor_mode=$(cat "$_sn_w/monitor_mode" 2>/dev/null)"
    for _sn_k in monitor_status monitor_stop_reason zygote_64_status zygote_32_status daemon_64_status daemon_32_status daemon_64_error daemon_32_error; do
      _sn_v="$(lks_kv "$_sn_w/module.prop" "$_sn_k")"; [ -n "$_sn_v" ] && echo "$_sn_k=$_sn_v"
    done
    for _sn_s in kernel_hiding.status crash_protection.status watcher.status boot_guard.status; do
      [ -r "$_sn_w/$_sn_s" ] && sed "s/^/${_sn_s%.status}./" "$_sn_w/$_sn_s" 2>/dev/null | head -n 20
    done
    if [ -r "$_sn_w/modules.status" ]; then
      awk -F'|' '/^module=/ { n++; s = $2; c[s]++ } /^reporter=/ { r = $0 }
        END { printf "modules: %d", n + 0; for (k in c) printf " %s=%d", k, c[k]; if (r != "") printf " (%s)", r; print "" }' "$_sn_w/modules.status" 2>/dev/null
    fi
    echo "safe_mode=$([ -e "$LKS_KZ_DIAG/safe_mode" ] && echo on || echo off)"
    lks_stack_extra "$1"
    [ -r "$LKS_KZ_DIAG/diag/boot.state" ] && sed 's/^/boot_guard_state./' "$LKS_KZ_DIAG/diag/boot.state" 2>/dev/null
    echo "dmesg (KriZygisk mirror, last 20):"
    dmesg 2>/dev/null | grep -E 'krizygisk: |krilikd' | tail -n 20 | sed 's/^/  /'
    # KriZygisk's own log lines (a debug build of KriZygisk logs every stage); bounded read of the
    # buffer tail, only at snapshot moments (start, boot, change, end), never per poll.
    echo "logcat (zygisk lines, last 40):"
    logcat -d -t 4000 2>/dev/null | grep -iE 'zygisk|krilikd' | tail -n 40 | sed 's/^/  /'
    echo ""
  } >> "$_sn_f" 2>/dev/null
  lks_kz_events
  LKS_STACK_SIG="$(lks_stack_sig)"
  lks_bore_read; LKS_BORE_LAST="$LKS_BORE_NOW"
  return 0
}

LKS_BORE_LAST=""; LKS_BORE_NOW=""
lks_bore_read() { LKS_BORE_NOW=""; [ -r "$LKS_SYSCTL/kernel/sched_bore" ] && read -r LKS_BORE_NOW < "$LKS_SYSCTL/kernel/sched_bore" 2>/dev/null; return 0; }

# New lines of KriZygisk's events.log ("<epoch> <text>", capped 32 KB, oldest lines dropped):
# the last copied line is the mark; lines after it are new. When the mark has rolled out of the
# file, lines with a later epoch are. Lines older than the capture start are never copied.
lks_kz_events() {
  _ke_l="$LKS_KZ_WORK/events.log"; _ke_o="$LK_OUT_DIR/krizygisk_events.tsv"; _ke_m="$LK_OUT_DIR/.kz_events_mark"
  [ -s "$_ke_l" ] || return 0
  [ -s "$_ke_o" ] || printf '#epoch\tKriZygisk event\n' > "$_ke_o" 2>/dev/null
  _ke_mt=""; [ -s "$_ke_m" ] && _ke_mt="$(cat "$_ke_m" 2>/dev/null)"
  awk -v t0="${LK_START_EPOCH:-0}" -v mt="$_ke_mt" -v mark="$_ke_m.tmp" '
    $1 ~ /^[0-9]+$/ { n++; L[n] = $0 }
    END {
      if (!n) exit
      k = 0; me = 0
      if (mt != "") { for (i = n; i >= 1; i--) if (L[i] == mt) { k = i; break }; split(mt, mm, " "); me = mm[1] + 0 }
      for (i = k + 1; i <= n; i++) {
        split(L[i], f, " "); e = f[1] + 0
        if (e < t0 + 0 || (k == 0 && e <= me)) continue
        x = L[i]; sub(/^[0-9]+[ \t]*/, "", x); gsub(/[^ -~]/, "", x)
        print e "\t" substr(x, 1, 200)
      }
      print L[n] > mark
    }' "$_ke_l" >> "$_ke_o" 2>/dev/null
  [ -s "$_ke_m.tmp" ] && mv -f "$_ke_m.tmp" "$_ke_m" 2>/dev/null
  rm -f "$_ke_m.tmp" 2>/dev/null
  return 0
}

# Scheduler, disks, zram, TCP and KriZygisk's own status: read at snapshot moments only.
lks_bracket() { sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$1" 2>/dev/null | head -n 1 | tr -cd 'A-Za-z0-9_.-'; }
lks_stack_extra() {  # tag
  [ -r "$LKS_SYSCTL/kernel/sched_bore" ] && echo "sched_bore=$(head -c 16 "$LKS_SYSCTL/kernel/sched_bore" | tr -cd '0-9')"
  for _sx_f in "$LKS_SYSCTL"/kernel/sched_burst_*; do
    [ -r "$_sx_f" ] && echo "${_sx_f##*/}=$(head -c 16 "$_sx_f" | tr -cd '0-9-')"
  done
  for _sx_d in "$LKS_BLOCK"/sd*; do
    [ -r "$_sx_d/queue/scheduler" ] && echo "io_scheduler.${_sx_d##*/}=$(lks_bracket "$_sx_d/queue/scheduler")"
  done
  for _sx_d in "$LKS_BLOCK"/zram*; do
    [ -r "$_sx_d/comp_algorithm" ] || continue
    echo "zram.${_sx_d##*/}=algo=$(lks_bracket "$_sx_d/comp_algorithm") mm_stat=$(awk 'NR == 1 { print $1 + 0, $2 + 0, $3 + 0 }' "$_sx_d/mm_stat" 2>/dev/null)"
  done
  [ -r "$LKS_SYSCTL/net/ipv4/tcp_congestion_control" ] && echo "tcp_congestion=$(head -c 32 "$LKS_SYSCTL/net/ipv4/tcp_congestion_control" | tr -cd 'a-z0-9_')"
  if [ -r "$LKS_KZ_DIAGSH" ]; then
    echo "krizygisk_diag:"
    sh "$LKS_KZ_DIAGSH" status 2>/dev/null | grep -E '^[[:space:]]*[-+x!?][[:space:]]|Result' | head -n 40 | cut -c1-160 | sed 's/^[[:space:]]*/  /'
  fi
  case "$1" in start|boot|end|restart)
    echo "module_load_errors=$(dmesg 2>/dev/null | grep -cE 'Unknown symbol|disagrees about version|module verification failed')" ;;
  esac
  case "$1" in boot|end|change|restart) lks_tombstones ;; esac
  return 0
}

# Tombstones written since the capture started: file name, mtime, the process (Cmdline's first
# word) and the signal line. The file is rewritten whole; nothing else of a tombstone is copied.
lks_tombstones() {
  _tb_t0="${LK_START_EPOCH:-0}"; _tb_o="$LK_OUT_DIR/tombstones_new.tsv"
  {
    printf '#name\tmtime\tprocess\tsignal\n'
    for _tb_f in "$LKS_TOMB"/tombstone_*; do
      [ -f "$_tb_f" ] || continue
      case "$_tb_f" in *.pb) continue ;; esac
      _tb_m="$(stat -c %Y "$_tb_f" 2>/dev/null)"
      [ "${_tb_m:-0}" -ge "$_tb_t0" ] 2>/dev/null || continue
      _tb_p="$(grep -m 1 '^Cmdline:' "$_tb_f" 2>/dev/null | sed 's/^Cmdline:[[:space:]]*//; s/[[:space:]].*//' | tr -cd 'A-Za-z0-9_.:/@-' | cut -c1-80)"
      _tb_s="$(grep -m 1 '^signal ' "$_tb_f" 2>/dev/null | tr '\t' ' ' | cut -c1-120)"
      printf '%s\t%s\t%s\t%s\n' "${_tb_f##*/}" "$_tb_m" "${_tb_p:--}" "${_tb_s:--}"
    done
  } > "$_tb_o.tmp" 2>/dev/null && mv "$_tb_o.tmp" "$_tb_o" 2>/dev/null
  return 0
}

# Per tick: the KRILIKD energy counter, suspend_stats and PSI with shell built-ins only.
lks_cell() { case "$1" in ''|*[!0-9-]*) _kt_row="$_kt_row	-" ;; *) _kt_row="$_kt_row	$1" ;; esac; }
# V67-test15: column 3 has always been the display state the recorder knew when the tick began,
# that is the state at the tick BEFORE this row - the start of the interval the row's counter
# deltas belong to. The digest read it as the state at the row and asked for "off" on two rows
# running, so the first interval of every screen-off stretch was lost: 224 suspends in 23 min
# reported where the counters had 440 (owner's capture, 24.12). The column keeps its place and
# meaning; column 19 adds the state read in this tick, and the header says which is which.
lk_kstate_tick() {  # now [screen at the last tick: Awake|Asleep|Dozing] [screen read in this tick]
  _kt_o="$LK_OUT_DIR/kstate_trace.tsv"
  [ -s "$_kt_o" ] || printf '#epoch\tboot\tscreen\tsuspends\tsleep_ms\tawake_ms\tsleep_uah\tawake_uah\tss_success\tss_fail\tss_failed_suspend\tss_failed_freeze\tss_last_failed_dev\tpsi_cpu\tpsi_mem\tpsi_io\tsleep_valid_ms\tawake_valid_ms\tscreen_now\n#format=2 screen = the display at the tick before this row (where its interval starts), screen_now = at this tick; rows of 18 columns are format 1\n' > "$_kt_o" 2>/dev/null
  # The kernel's rules (docs/fixtures/krilikd/index.json): trusted only with contract=1,
  # source=battery and the five counters as integers; no *_valid_ms (first contract) means all
  # of the time counts as valid. An untrusted file gives "-" for every energy column.
  _kt_su=""; _kt_sl=""; _kt_aw=""; _kt_slu=""; _kt_awu=""; _kt_c=""; _kt_src=""; _kt_svm=""; _kt_avm=""
  if [ -r "$LKS_ENERGY" ]; then
    while IFS='=' read -r _kt_k _kt_v; do
      case "$_kt_k" in
        contract) _kt_c="$_kt_v" ;; source) _kt_src="$_kt_v" ;;
        suspends) _kt_su="$_kt_v" ;; sleep_ms) _kt_sl="$_kt_v" ;; awake_ms) _kt_aw="$_kt_v" ;;
        sleep_uah) _kt_slu="$_kt_v" ;; awake_uah) _kt_awu="$_kt_v" ;;
        sleep_valid_ms) _kt_svm="$_kt_v" ;; awake_valid_ms) _kt_avm="$_kt_v" ;;
      esac
    done < "$LKS_ENERGY"
  fi
  _kt_ok=0
  if [ "$_kt_c" = 1 ] && [ "$_kt_src" = battery ]; then
    _kt_ok=1
    for _kt_v in "$_kt_su" "$_kt_sl" "$_kt_aw" "$_kt_slu" "$_kt_awu"; do case "$_kt_v" in ''|*[!0-9]*) _kt_ok=0 ;; esac; done
  fi
  if [ "$_kt_ok" = 1 ]; then
    [ -n "$_kt_svm" ] || _kt_svm="$_kt_sl"; [ -n "$_kt_avm" ] || _kt_avm="$_kt_aw"
  else
    _kt_su=""; _kt_sl=""; _kt_aw=""; _kt_slu=""; _kt_awu=""; _kt_svm=""; _kt_avm=""
  fi
  _kt_b=""; [ -r "$LKS_PROC/sys/kernel/random/boot_id" ] && read -r _kt_b < "$LKS_PROC/sys/kernel/random/boot_id"
  _kt_b="${_kt_b%%-*}"; case "$_kt_b" in *[!0-9a-f]*|'') _kt_b=unknown ;; esac
  case "${2:-}" in Asleep|Dozing) _kt_s=off ;; Awake) _kt_s=on ;; *) _kt_s=- ;; esac
  _kt_row="${1:-0}	$_kt_b	$_kt_s"
  for _kt_v in "$_kt_su" "$_kt_sl" "$_kt_aw" "$_kt_slu" "$_kt_awu"; do lks_cell "$_kt_v"; done
  for _kt_n in success fail failed_suspend failed_freeze; do
    _kt_v=""; [ -r "$LKS_SUSP/$_kt_n" ] && read -r _kt_v < "$LKS_SUSP/$_kt_n"
    lks_cell "$_kt_v"
  done
  _kt_v=""; [ -r "$LKS_SUSP/last_failed_dev" ] && read -r _kt_v < "$LKS_SUSP/last_failed_dev"
  case "$_kt_v" in *[!A-Za-z0-9_.:-]*|'') _kt_v="-" ;; esac
  _kt_row="$_kt_row	$_kt_v"
  for _kt_n in cpu memory io; do
    _kt_v=""; [ -r "$LKS_PSI/$_kt_n" ] && read -r _kt_v < "$LKS_PSI/$_kt_n"
    case "$_kt_v" in *avg10=*) _kt_v="${_kt_v#*avg10=}"; _kt_v="${_kt_v%% *}" ;; *) _kt_v="-" ;; esac
    case "$_kt_v" in *[!0-9.]*|'') _kt_v="-" ;; esac
    _kt_row="$_kt_row	$_kt_v"
  done
  lks_cell "$_kt_svm"; lks_cell "$_kt_avm"
  case "${3:-}" in Asleep|Dozing) _kt_row="$_kt_row	off" ;; Awake) _kt_row="$_kt_row	on" ;; *) _kt_row="$_kt_row	-" ;; esac
  printf '%s\n' "$_kt_row" >> "$_kt_o" 2>/dev/null
  # A tombstone newer than the list rewrites it (test -nt is a built-in; the list's own work
  # runs only then).
  for _kt_f in "$LKS_TOMB"/tombstone_*; do
    [ "$_kt_f" -nt "$LK_OUT_DIR/tombstones_new.tsv" ] && { lks_tombstones; break; }
  done
  return 0
}

# OnePlus's HMBird II (sched_ext) takes games and the camera over from the kernel's own scheduler.
# Two built-in reads per tick; enable_seq counts the starts, so one shorter than a tick is seen too.
LKS_SCX="${ASB_SCHED_EXT_DIR:-/sys/kernel/sched_ext}"; LKS_HB_LAST=""
lks_hmbird_observe() {
  _hb_s=""; _hb_n=""
  [ -r "$LKS_SCX/state" ] && read -r _hb_s < "$LKS_SCX/state" 2>/dev/null
  [ -n "$_hb_s" ] || return 0
  [ -r "$LKS_SCX/enable_seq" ] && read -r _hb_n < "$LKS_SCX/enable_seq" 2>/dev/null
  [ "$_hb_s:$_hb_n" = "$LKS_HB_LAST" ] && return 0
  _hb_f="$LK_OUT_DIR/hmbird_switches.tsv"
  [ -s "$_hb_f" ] || printf '#epoch\told\tnew\tenable_seq\n' > "$_hb_f" 2>/dev/null
  _hb_o="${LKS_HB_LAST%%:*}"
  printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "${_hb_o:--}" "$_hb_s" "${_hb_n:--}" >> "$_hb_f" 2>/dev/null
  LKS_HB_LAST="$_hb_s:$_hb_n"
}
# runs, seconds on (as the ticks saw them), last state. A lower counter is a new boot.
lks_hmbird_sum() {
  awk -F'\t' '/^#/ { next }
    { if (on && $2 != "-") s += $1 - at
      if ($4 ~ /^[0-9]+$/) { if (seen && $4 + 0 >= q) r += $4 - q; else if (seen) r += $4; q = $4 + 0; seen = 1 }
      on = ($3 == "enabled"); at = $1; l = $3 }
    END { if (l != "") printf "%d %d %s\n", r + 0, s + 0, l }' "$1" 2>/dev/null
}

# With kernel_bore=auto ASB switches BORE itself, on for use and off for rest: many times a
# day, and each switch used to take a full snapshot (dmesg, logcat, every tombstone). There a
# switch is one line of bore_switches.tsv; with stock, on or off it is a surprise and still a
# snapshot. The config is read only when the value moved.
lk_stack_observe() {
  lks_hmbird_observe
  _so_sig="$(lks_stack_sig)"
  lks_bore_read; _so_b=0
  if [ "$LKS_BORE_NOW" != "$LKS_BORE_LAST" ]; then
    _so_b=1
    if grep -q '^kernel_bore=auto[[:space:]]*$' "${LK_MODDIR:-${MODDIR:-/data/adb/modules/AutoSystemBoost}}/config/governor.conf" 2>/dev/null; then
      _so_b=0; _so_f="$LK_OUT_DIR/bore_switches.tsv"
      [ -s "$_so_f" ] || printf '#epoch\told\tnew\n' > "$_so_f" 2>/dev/null
      printf '%s\t%s\t%s\n' "$(date +%s)" "${LKS_BORE_LAST:--}" "${LKS_BORE_NOW:--}" >> "$_so_f" 2>/dev/null
      LKS_BORE_LAST="$LKS_BORE_NOW"
    fi
  fi
  [ "$_so_sig" = "$LKS_STACK_SIG" ] && [ "$_so_b" = 0 ] && return 0
  lk_stack_snapshot change
}

# ----- report sections ----------------------------------------------------------------------
# The codec of a timeline row, for awk: the helper's, or the stack readout ("LHDC V5 192000 24")
# where the helper has none; "" when neither knows. pick() answers with the one that played over
# Bluetooth the longest, or without playback the last one seen. bt_sco is a call, not playback,
# and bt_le does not use the A2DP codec the stack readout is about.
LKS_CODEC_AWK='
  function played(i) { return route[i] ~ /^bt/ && route[i] != "bt_sco" && pb[i] == 1 }
  function codec_of(i,   k, m, s, c) {
    kr = "-"; kc = "-"; ks = ""
    if (codec[i] != "" && codec[i] != "none" && codec[i] != "-") { kr = rate[i]; kc = caps[i]; ks = "helper"; return codec[i] }
    if (route[i] !~ /^bt/ || route[i] == "bt_le") return ""
    m = split(stack[i], s, " "); c = ""
    for (k = 1; k <= m; k++) { if (s[k] ~ /^[0-9][0-9][0-9][0-9]+$/) { kr = s[k]; ks = "stack"; return c } c = c (c == "" ? "" : " ") s[k] }
    return ""
  }
  # LDAC/4 of the helper and LDAC of the stack are one codec.
  function family(c) { sub(/\/.*/, "", c); sub(/ V[0-9]+$/, "", c); return c }
  function add_codec(i, d,   c, key, f) {
    c = codec_of(i); if (c == "") return
    lastc = c; lastr = kr; lastk = kc; lasts = ks
    if (!played(i) || d <= 0) return
    f = family(c); if (!(f in fams)) { fams[f] = 1; ncodec++ }
    key = f SUBSEP kr; t[key] += d; name[key] = c; krate[key] = kr; kcap[key] = kc; ksrc[key] = ks; ft[f] += d
  }
  function pick(   key, f, best, bf) {
    bf = ""; best = ""
    for (f in ft) if (bf == "" || ft[f] > ft[bf]) bf = f
    for (key in t) if (family(name[key]) == bf && (best == "" || t[key] > t[best])) best = key
    if (best != "") { pc = name[best]; pr = krate[best]; pk = kcap[best]; ps = ksrc[best] }
    else if (lastc != "") { pc = lastc; pr = lastr; pk = lastk; ps = lasts }
    else { pc = "none"; pr = "-"; pk = "-"; ps = "-" }
  }'

lk_emit_codec_report() {
  echo "----- BLUETOOTH CODEC / SAMPLE RATE TIMELINE (192 kHz question) -----"
  _cr_f="$LK_OUT_DIR/codec_timeline.tsv"
  _cr_l="$LK_OUT_DIR/codec_ledger.tsv"
  if [ ! -s "$_cr_f" ] || [ "$(grep -vc '^#' "$_cr_f" 2>/dev/null)" = 0 ]; then
    echo "no codec rows (the codec helper is off, or nothing was observed)"; echo ""; return 0
  fi
  _cr_ep=""; [ -s "$_cr_l" ] && _cr_ep="$(lks_ledger_episodes "$_cr_l")"
  awk -F'\t' -v now="$(date +%s)" -v ep="$(printf '%s\n' "$_cr_ep" | head -n 1)" "$LKS_CODEC_AWK"'
    /^#/ { next }
    { n++; e[n] = $1; iso[n] = $2; boot[n] = $3; route[n] = $5; pb[n] = $6; codec[n] = $7; rate[n] = $9; caps[n] = $10
      watch[n] = $15; stack[n] = $17; rec[n] = ($18 == "recorder"); boots[$3] = 1 }
    END {
      nb = 0; for (b in boots) nb++
      printf "rows: %d over %d boot(s)\n", n, nb
      for (i = 1; i <= n; i++) {
        d = ((i < n) ? e[i + 1] : now) - e[i]; if (d < 0) d = 0
        # "-" is a row of an older recorder with the codec helper off (no state file).
        if (pb[i] ~ /^[01]$/) { tracked++; if (!rec[i]) helped++ }
        else if (route[i] ~ /^bt/) btunk += d
        add_codec(i, d)
        if (played(i)) {
          bt += d; if (rec[i]) btrec += d
          if (caps[i] ~ /^[0-9]+$/ && rate[i] ~ /^[0-9]+$/ && rate[i] + 0 < caps[i] + 0) { low += d; lowep++
            printf "  below the link maximum: %s for %ds (poll-sampled) at %s (link max %s) codec %s, helper %s, stack says %s\n", iso[i], d, rate[i], caps[i], codec[i], (watch[i] == 1 ? "running" : "NOT running"), stack[i] }
          if (watch[i] != 1 && !rec[i]) nowatch += d
        }
        sr = ""
        if (stack[i] ~ / [0-9]+ / && rate[i] ~ /^[0-9]+$/) { m = split(stack[i], s, " "); for (k = 1; k <= m; k++) if (s[k] ~ /^[0-9][0-9][0-9][0-9]+$/) { sr = s[k]; break }
          if (sr != "" && sr + 0 != rate[i] + 0) mism++ }
      }
      # The helper ledger times a window to the second (u=); a poll only bounds it by its interval.
      split(ep, q, " ")
      if (q[4] + 0 > 0) lows = sprintf("%ds in %d episode(s) (helper ledger)", q[5], q[4])
      else lows = sprintf("%ds in %d sampled episode(s) (poll granularity)", low, lowep + 0)
      # 06.12 logs: with the helper off every row has "-" there, and the line read "Bluetooth
      # playback observed: 0s" next to hours on a Bluetooth route.
      if (!tracked) printf "Bluetooth playback: not tracked (the codec helper is off, so no row says whether audio played; %ds on a Bluetooth route)\n", btunk
      else if (!helped) printf "Bluetooth playback observed (recorder): %ds (to the poll; no data from the codec helper)%s\n", bt, (btunk > 0 ? sprintf("; on a Bluetooth route with playback not tracked: %ds", btunk) : "")
      else printf "Bluetooth playback observed: %ds; below the link maximum: %s; helper not running during playback: %ds%s\n", bt, lows, nowatch, (btunk > 0 ? sprintf("; on a Bluetooth route with playback not tracked: %ds", btunk) : "")
      if (helped && btrec > 0) printf "  %ds of it seen by the recorder without the helper\n", btrec
      pick()
      if (pc != "none") printf "%s: %s at %s Hz (%s)%s\n", (ncodec > 0 ? "codec played the longest" : "last codec seen"), pc, pr, (ps == "helper" ? "codec helper" : "stack readout"), (ncodec > 1 ? sprintf("; %d codecs played", ncodec) : "")
      printf "stack readout disagreeing with the helper: %d row(s)\n", mism + 0
    }' "$_cr_f"
  if [ -s "$_cr_l" ]; then
    _cr_n="$(grep -vc '^#' "$_cr_l")"
    set -- $(printf '%s\n' "$_cr_ep" | head -n 1) 0 0 0 0 0
    echo "helper ledger: $_cr_n line(s); forced renegotiations (episodes, not lines): success $1, in progress $2, failed $3"
    printf '%s\n' "$_cr_ep" | awk -F'\t' '$1 == "ep" { printf "  below the link maximum (helper ledger): boot %s u=%s..%s, %ds at %s (highest in this boot %s)\n", $2, $3, $4, $4 - $3, $5, $6 }'
    echo "last ledger lines (copied epoch, boot, line):"
    grep -v '^#' "$_cr_l" | tail -n 12 | sed 's/^/  /'
  fi
  # V66 test34: what the Bluetooth audio HAL itself started each A2DP session with (only where the
  # ROM logs it). This is the final stage the helper cannot read back.
  _cr_h="$LK_OUT_DIR/bt_lifecycle_events.tsv"
  if [ -s "$_cr_h" ] && grep -q 'a2dp_session_config' "$_cr_h" 2>/dev/null; then
    awk -F'\t' '$3 == "a2dp_session_config" { n++; split($4, w, /[= ]/); r = w[3]; c[r]++; last = $2 " " $4 }
      END { printf "audio HAL configurations (a row per new connection or changed rate): %d;", n; for (r in c) printf " rate %s x%d", r, c[r]; printf "; last %s\n", last }' "$_cr_h"
    awk -F'\t' '$3 == "a2dp_session_config"' "$_cr_h" | tail -n 8 | awk -F'\t' '{ printf "  %s %s\n", $2, $4 }'
  else
    echo "audio HAL session rate: not logged by this ROM (or no session started during the capture)"
  fi
  echo "a short 96 kHz window at playback start that the helper corrects (rearm=success) is the stack renegotiating; a lasting one, or one with the helper not running, is the case to send."
  echo "after a call on the headset the helper may rearm once more at the next music start (rearm_cause=after_call)."
  echo "files: codec_timeline.tsv (one row per change), codec_ledger.tsv (helper outcomes with wall time and boot)"
  echo ""
}

lk_emit_stack_report() {
  echo "----- KERNEL + KRIZYGISK STACK -----"
  _sr_f="$LK_OUT_DIR/stack_timeline.txt"
  if [ ! -s "$_sr_f" ]; then echo "no stack snapshot"; echo ""; return 0; fi
  awk '/^===== STACK / { n++; tag = $3; boot = ""; for (i = 1; i <= NF; i++) if ($i ~ /^boot=/) boot = substr($i, 6); t[tag]++; b[boot] = 1; next }
    /^krilikd_marker=/ { km = substr($0, 16) } /^exec_gate_node=/ { g[substr($0, 16)]++ } /^monitor_mode=/ { m[substr($0, 14)]++ }
    /^krilikd_tokens=/ { kt = substr($0, 16) } /^krilikd_stack_id=/ { ks = substr($0, 18) }
    /^krizygisk_module=/ { kz = substr($0, 18) } /^safe_mode=on/ { safe++ }
    /^(zygote_64_status|zygote_32_status)=not_injected/ { noinj++ } /^daemon_(64|32)_status=crashed/ { crash++ }
    /^crash_protection\.suspended=/ { susp++ }
    END {
      nb = 0; for (x in b) nb++
      printf "snapshots: %d over %d boot(s):", n, nb; for (x in t) printf " %s=%d", x, t[x]; print ""
      printf "KRILIKD marker: %s; exec gate node:", km; for (x in g) printf " %s=%d", x, g[x]; printf "; monitor mode:"; for (x in m) printf " %s=%d", (x == "" ? "unknown" : x), m[x]; print ""
      if (ks != "") printf "KRILIKD caps: %s; stack %s\n", (kt == "" ? "no components" : kt), ks
      printf "KriZygisk: %s\n", kz
      printf "snapshots with Safe mode: %d, with a Zygote not injected: %d, with a crashed daemon: %d, with suspended modules: %d\n", safe + 0, noinj + 0, crash + 0, susp + 0
    }' "$_sr_f"
  echo "file: stack_timeline.txt (full snapshot at start, every boot, every change, end; with the KriZygisk dmesg mirror)"
  if [ -s "$LK_OUT_DIR/bore_switches.tsv" ]; then
    echo "BORE switched by ASB (kernel_bore=auto): $(grep -vc '^#' "$LK_OUT_DIR/bore_switches.tsv") times (bore_switches.tsv: epoch, old, new)"
  fi
  if [ -s "$LK_OUT_DIR/hmbird_switches.tsv" ]; then
    lks_hmbird_sum "$LK_OUT_DIR/hmbird_switches.tsv" | while read -r _sr_r _sr_s _sr_l; do
      echo "HMBird (OnePlus game and camera scheduler): started $_sr_r times, on for about $_sr_s s, last state $_sr_l (hmbird_switches.tsv; while it is on, BORE and FAIR do not place its tasks)"
    done
  fi
  lks_kz_events
  if [ -s "$LK_OUT_DIR/krizygisk_events.tsv" ]; then
    awk -F'\t' '/^#/ { next } { n++; k = $2; sub(/ .*/, "", k); if (k ~ /^(canary_|integrity_|selftest|bisect)/) c[k]++; else if ($2 ~ /did not load/) c["load_failed"]++; else if ($2 ~ /suspend/) c["suspended"]++; else c["other"]++ }
      END { if (!n) exit; printf "KriZygisk events: %d", n; for (x in c) printf " %s=%d", x, c[x]; print "" }' "$LK_OUT_DIR/krizygisk_events.tsv"
    awk -F'\t' '/^#/ { next } { L[++n] = $0 } END { for (i = (n > 10 ? n - 9 : 1); i <= n; i++) { split(L[i], f, "\t"); print "  " f[1] "  " f[2] } }' "$LK_OUT_DIR/krizygisk_events.tsv"
    echo "file: krizygisk_events.tsv (KriZygisk events.log lines written during the capture, epoch + text)"
  fi
  echo ""
}

# Two digest rows for the WebUI log report (asb_fullday_digest.sh). Tab-separated key=value.
lks_digest() {  # capture dir
  _dg_d="$1"
  if [ -s "$_dg_d/codec_timeline.tsv" ]; then
    # Episodes, not lines (rearm= is sticky); below-maximum time from the ledger when it has any.
    _dg_r="$(lks_ledger_episodes "$_dg_d/codec_ledger.tsv" | head -n 1)"
    # The last row lasts until now only while the capture runs; a finished one ends with its
    # last phase, else a capture opened days later shows those days as playback.
    _dg_end="$(date +%s)"
    if [ "${_running:-1}" = 0 ]; then
      _dg_le="$(awk -F'\t' '$3 ~ /^[0-9]+$/ { e = $3 } END { print e }' "$_dg_d/phase_ledger.tsv" 2>/dev/null)"
      [ -n "$_dg_le" ] && _dg_end="$_dg_le"
    fi
    awk -F'\t' -v now="$_dg_end" -v r="$_dg_r" "$LKS_CODEC_AWK"'
      /^#/ { next }
      { n++; e[n] = $1; boot[n] = $3; route[n] = $5; pb[n] = $6; codec[n] = $7; rate[n] = $9; caps[n] = $10; watch[n] = $15; stack[n] = $17; rec[n] = ($18 == "recorder"); boots[$3] = 1 }
      END {
        if (!n) exit
        for (i = 1; i <= n; i++) {
          d = ((i < n) ? e[i + 1] : now) - e[i]; if (d < 0) d = 0
          add_codec(i, d)
          if (played(i)) { bt += d
            if (caps[i] ~ /^[0-9]+$/ && rate[i] ~ /^[0-9]+$/ && rate[i] + 0 < caps[i] + 0) { low += d; eps++ }
            if (watch[i] != 1 && !rec[i]) nw += d }
          sr = ""; m = split(stack[i], s, " "); for (k = 1; k <= m; k++) if (s[k] ~ /^[0-9][0-9][0-9][0-9]+$/) { sr = s[k]; break }
          if (sr != "" && rate[i] ~ /^[0-9]+$/ && sr + 0 != rate[i] + 0) mism++
        }
        nb = 0; for (b in boots) nb++
        split(r, rr, " ")
        src = "poll"; if (rr[4] + 0 > 0) { low = rr[5] + 0; eps = rr[4] + 0; src = "ledger" }
        pick(); gsub(/\t/, " ", pc)
        printf "btcodec\trows=%d\tboots=%d\tbt_s=%d\tlow_s=%d\tlow_eps=%d\tnowatch_s=%d\tmism=%d\tcodec=%s\trate=%s\tcaps=%s\trearm_ok=%d\trearm_wait=%d\trearm_fail=%d\tlow_src=%s\tcodecs=%d\tsrc=%s\n",
          n, nb, bt, low, eps, nw, mism, pc, pr, pk, rr[1] + 0, rr[2] + 0, rr[3] + 0, src, ncodec, ps
      }' "$_dg_d/codec_timeline.tsv" 2>/dev/null
  fi
  if [ -s "$_dg_d/hmbird_switches.tsv" ]; then
    lks_hmbird_sum "$_dg_d/hmbird_switches.tsv" | while read -r _dg_r _dg_s _dg_l; do printf 'hmbird\truns=%s\ton_s=%s\tlast=%s\n' "$_dg_r" "$_dg_s" "$_dg_l"; done
  fi
  if [ -s "$_dg_d/stack_timeline.txt" ]; then
    # The last BORE value: ASB's own switches are not in the snapshots.
    _dg_b=""; [ -s "$_dg_d/bore_switches.tsv" ] && _dg_b="$(tail -n 1 "$_dg_d/bore_switches.tsv" 2>/dev/null | tr '\t' ' ')"
    awk -v sw="$_dg_b" '/^===== STACK / { n++; for (i = 1; i <= NF; i++) { if ($i ~ /^boot=/) b[substr($i, 6)] = 1; if ($i ~ /^epoch=/) se = substr($i, 7) + 0 } next }
      /^krilikd_marker=/ { km = substr($0, 16) } /^exec_gate_node=present/ { g++ } /^monitor_mode=/ { mm = substr($0, 14) }
      /^krizygisk_module=/ { kz = substr($0, 18); gsub(/\t/, " ", kz) } /^safe_mode=on/ { safe++ }
      /^(zygote_64_status|zygote_32_status)=not_injected/ { noinj++ } /^daemon_(64|32)_status=crashed/ { crash++ }
      /^crash_protection\.suspended=/ { susp++ } /^krilikd_stack_id=/ { sid = substr($0, 18) }
      /^krilikd_tokens=/ { tok = substr($0, 16); gsub(/ /, ",", tok) } /^krilikd_caps=absent/ { tok = "absent" }
      /^sched_bore=/ { bore = substr($0, 12) }
      /^io_scheduler\./ { v = $0; sub(/^[^=]*=/, "", v); if (v != "" && !(v in iov)) { iov[v] = 1; io = io (io == "" ? "" : ",") v } }
      /^zram\./ { v = $0; sub(/^[^=]*=algo=/, "", v); sub(/ .*/, "", v); if (v != "") zr = v }
      /^tcp_congestion=/ { tcp = substr($0, 16) }
      /^krizygisk_diag:/ { indg = 1; dok = 0; dbad = 0; next }
      indg && /^  / { l = substr($0, 3); if (l ~ /^\+/) dok++; else if (l ~ /^[x!]/) dbad++; if (l ~ /Result/) { res = l; sub(/.*Result[^A-Za-z0-9]*/, "", res); gsub(/[^A-Za-z0-9 ._\/()-]/, "", res); res = substr(res, 1, 40) } next }
      { indg = 0 }
      /^module_load_errors=/ { v = substr($0, 20) + 0; if (m0 == "") m0 = v; m1 = v }
      END { if (!n) exit; nb = 0; for (x in b) nb++
        if (split(sw, w, " ") == 3 && w[1] ~ /^[0-9]+$/ && w[1] + 0 > se && w[3] ~ /^[0-9]+$/) bore = w[3]
        printf "stackx\tsnaps=%d\tboots=%d\tkrilikd=%s\tgate=%d\tmode=%s\tkz=%s\tnoinj=%d\tcrash=%d\tsafe=%d\tsusp=%d\tsid=%s", n, nb, km, g + 0, (mm == "" ? "unknown" : mm), kz, noinj + 0, crash + 0, safe + 0, susp + 0, (sid == "" ? "-" : sid)
        printf "\ttokens=%s\tbore=%s\tio=%s\tzram=%s\ttcp=%s\tkzres=%s\tkzok=%d\tkzbad=%d\tmodfail0=%s\tmodfail1=%s\n", (tok == "" ? "-" : tok), (bore == "" ? "-" : bore), (io == "" ? "-" : io), (zr == "" ? "-" : zr), (tcp == "" ? "-" : tcp), (res == "" ? "-" : res), dok + 0, dbad + 0, (m0 == "" ? "-" : m0), (m1 == "" ? "-" : m1) }' "$_dg_d/stack_timeline.txt" 2>/dev/null
  fi
  # Kernel sleep: counter deltas inside each boot (a reboot restarts them), the longest stretch
  # with the screen off and no suspend, and the PSI peaks. Energy columns count only when the
  # kernel's file was trusted (else "-"); then suspend_stats' success count stands in.
  # V67-test15 (off_rule=2, see lk_kstate_tick): an interval is screen-off time when it BEGAN
  # with the screen off (column 3 of the row that ends it) - the recorder's own off/on times,
  # for captures of either format. A phone cannot suspend with the display on, so every
  # suspend counts as a screen-off one (off_susp), and an interval that began with the screen
  # on adds the time it slept. The attempts of the fail-rate KPI (ss_ok_off / ss_fail_off) come
  # from intervals that began or ended with the screen off or held a suspend; failures with the
  # screen on at both ends stay out, as before.
  if [ -s "$_dg_d/kstate_trace.tsv" ]; then
    _dg_k="$(awk -F'\t' '
      function num(v) { return v ~ /^[0-9]+$/ }
      /^#/ { next }
      { n++; e = $1 + 0; b = $2; scr = $3
        if (!(b in bs)) { bs[b] = 1; nb++ }
        if (num($4)) kd++
        if (n > 1 && b == pb) {
          for (c = 4; c <= 18; c++) if ((c <= 12 || c >= 17) && num($c) && num(p[c]) && $c + 0 >= p[c] + 0) dl[c] += $c - p[c]
          k = 0; if (num($4) && num(p[4])) k = 4; else if (num($9) && num(p[9])) k = 9
          dk = (k && $k + 0 > p[k] + 0) ? $k - p[k] : 0
          dsl = (num($5) && num(p[5]) && $5 + 0 > p[5] + 0) ? ($5 - p[5]) / 1000 : 0
          # L12: suspend_stats successes/failures with the screen off only (the KPI window).
          dok = 0; dfl = 0
          if (num($9) && num(p[9]) && num($10) && num(p[10]) && $9 + 0 >= p[9] + 0 && $10 + 0 >= p[10] + 0) { dok = $9 - p[9]; dfl = $10 - p[10] }
          offs += dk
          if (scr == "off") {
            if (k) {
              off += e - pe
              if (!rs) rs = pe
              if (dk > 0) rs = e
              else if (e - rs > best) { best = e - rs; bat = rs }
            }
            ook += dok; ofl += dfl
          } else {
            rs = 0
            if (dsl > 0) off += (dsl < e - pe) ? dsl : e - pe
            if (dk > 0 || dok > 0 || dsl > 0 || (NF >= 19 && $19 == "off")) { ook += dok; ofl += dfl }
          }
        } else rs = 0
        for (c = 14; c <= 16; c++) if ($c ~ /^[0-9]+(\.[0-9]+)?$/ && (pm[c] == "" || $c + 0 > pm[c] + 0)) pm[c] = $c
        if ($13 != "-" && $13 != "") ld = $13
        for (c = 1; c <= NF; c++) p[c] = $c; pb = b; pe = e
      }
      END {
        if (!n) exit
        src = kd ? "krilikd" : "stats"
        printf "ksusp\trows=%d\tboots=%d\tsrc=%s", n, nb, src
        if (kd) printf "\tsusp=%d\tsleep_s=%d\tawake_s=%d\tsleep_mah=%.1f\tawake_mah=%.1f\tsvalid_s=%d\tavalid_s=%d", dl[4], dl[5] / 1000, dl[6] / 1000, dl[7] / 1000, dl[8] / 1000, dl[17] / 1000, dl[18] / 1000
        else printf "\tsusp=-\tsleep_s=-\tawake_s=-\tsleep_mah=-\tawake_mah=-\tsvalid_s=-\tavalid_s=-"
        printf "\tss_ok=%d\tss_fail=%d\tss_fsusp=%d\tss_ffreeze=%d\tlast_dev=%s\toff_s=%d\toff_susp=%d\tnosusp_s=%d\tnosusp_at=%d\tpsi_cpu=%s\tpsi_mem=%s\tpsi_io=%s\tss_ok_off=%d\tss_fail_off=%d\toff_rule=2\n",
          dl[9], dl[10], dl[11], dl[12], (ld == "" ? "-" : ld), off, offs, best, bat, (pm[14] == "" ? "-" : pm[14]), (pm[15] == "" ? "-" : pm[15]), (pm[16] == "" ? "-" : pm[16]), ook, ofl
      }' "$_dg_d/kstate_trace.tsv" 2>/dev/null)"
    if [ -n "$_dg_k" ]; then
      _dg_at="${_dg_k##*	nosusp_at=}"; _dg_at="${_dg_at%%	*}"; _dg_hm="-"
      [ "${_dg_at:-0}" -gt 0 ] 2>/dev/null && _dg_hm="$(date -d "@$_dg_at" '+%H:%M' 2>/dev/null || date -r "$_dg_at" '+%H:%M' 2>/dev/null)"
      printf '%s\n' "$_dg_k" | sed "s/	nosusp_at=[0-9]*/	nosusp_at=${_dg_hm:--}/"
    fi
  fi
  # Tombstones written during the capture (the recorder's own list): count, the latest
  # process and its signal.
  if [ -s "$_dg_d/tombstones_new.tsv" ]; then
    _dg_t="$(awk -F'\t' '/^#/ { next } $2 ~ /^[0-9]+$/ { n++; if (!(($3) in ps)) { ps[$3] = 1; np++ }
        if ($2 + 0 >= lt) { lt = $2 + 0; lp = $3; ls = $4 } }
      END { if (!n) exit; sg = "-"; if (match(ls, /SIG[A-Z]+/)) sg = substr(ls, RSTART, RLENGTH)
        printf "ktomb\tn=%d\tprocs=%d\tlast=%s\tlepoch=%d\tsig=%s\n", n, np, lp, lt, sg }' "$_dg_d/tombstones_new.tsv" 2>/dev/null)"
    if [ -n "$_dg_t" ]; then
      _dg_at="${_dg_t##*	lepoch=}"; _dg_at="${_dg_at%%	*}"
      _dg_hm="$(date -d "@$_dg_at" '+%H:%M' 2>/dev/null || date -r "$_dg_at" '+%H:%M' 2>/dev/null)"
      printf '%s\tltime=%s\n' "$_dg_t" "${_dg_hm:--}"
    fi
  fi
  return 0
}
