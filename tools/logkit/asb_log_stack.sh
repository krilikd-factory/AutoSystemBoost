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
#
# Read-only: nothing here writes a setting, a property or another module's file.

LKS_BT_STATE="${ASB_LKS_BT_STATE:-/data/adb/asb/bt_ldac.state}"
LKS_BT_PID="${ASB_LKS_BT_PID:-/data/adb/asb/bt_ldac.pid}"
LKS_KZ_WORK="${ASB_LKS_KZ_WORK:-/data/system_de/nyazygisk}"
LKS_KZ_DIAG="${ASB_LKS_KZ_DIAG:-/data/adb/krizygisk}"
LKS_KZ_MOD="${ASB_LKS_KZ_MOD:-/data/adb/modules/zygisksu}"
LKS_GATE="${ASB_LKS_GATE:-/dev/krilikd_exec_gate}"
LKS_PROC="${ASB_LKS_PROC:-/proc}"
LKS_STACK_MIN_S="${ASB_LKS_STACK_MIN_S:-20}"
LKS_CODEC_SIG=""
LKS_STACK_SIG=""
LKS_STACK_AT=0

lks_kv() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }
lks_boot() { _lb="$(cut -c1-8 "$LKS_PROC/sys/kernel/random/boot_id" 2>/dev/null)"; printf '%s' "${_lb:-unknown}"; }
lks_uptime() { _lu="$(cut -d' ' -f1 "$LKS_PROC/uptime" 2>/dev/null)"; printf '%s' "${_lu%%.*}"; }
lks_tsv() { printf '%s' "$1" | tr '\t\n' '  '; }

# The helper is alive when its pid file names a live process. A pid only means something in the
# boot that wrote it, but the helper's pid file lives next to its state and is rewritten on
# every start, so a stale number after a reboot reads as "not running" once the process is gone.
lks_helper_alive() {
  _lh="$(cat "$LKS_BT_PID" 2>/dev/null)"
  case "$_lh" in ''|*[!0-9]*) echo 0; return 0 ;; esac
  [ -r "$LKS_PROC/$_lh/cmdline" ] && echo 1 || echo 0
}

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
  [ -s "$_co_f" ] || printf '# epoch\tiso\tboot\tuptime\troute\tplayback\tcodec\tquality\trate\tcaps_max\twant_rate\toutcome\trearm\trearm_count\twatch\tlast_event\tstack_codec\n' > "$_co_f" 2>/dev/null
  _co_st="$LKS_BT_STATE"
  _co_codec=none; _co_q=-; _co_rate=-; _co_caps=-; _co_pb=-; _co_out=-; _co_rearm=-; _co_rc=-; _co_ev=-
  if [ -r "$_co_st" ]; then
    _co_codec="$(lks_kv "$_co_st" codec)"; _co_q="$(lks_kv "$_co_st" quality)"; _co_rate="$(lks_kv "$_co_st" rate)"
    _co_caps="$(lks_kv "$_co_st" caps_rates_list)"; _co_caps="${_co_caps%%,*}"
    _co_pb="$(lks_kv "$_co_st" playback_active)"; _co_out="$(lks_kv "$_co_st" outcome)"
    _co_rearm="$(lks_kv "$_co_st" rearm_state)"; _co_rc="$(lks_kv "$_co_st" rearm_count)"; _co_ev="$(lks_kv "$_co_st" last_event_action)"
  fi
  _co_want="$(sed -n 's/^bt_ldac_rate=//p' "${ASB_LKS_CONFIG:-/data/adb/asb/config.prop}" 2>/dev/null | head -n 1)"
  _co_watch="$(lks_helper_alive)"
  _co_route="${LK_AUDIO_ROUTE:-unknown}"
  _co_sig="$_co_route|$_co_pb|$_co_codec|$_co_q|$_co_rate|$_co_caps|${_co_want:-?}|$_co_out|$_co_rearm|$_co_watch"
  if [ "$_co_sig" != "$LKS_CODEC_SIG" ]; then
    LKS_CODEC_SIG="$_co_sig"
    _co_stack=-
    case "$_co_route" in
      bt*) if [ $((_co_now - LKS_STACK_AT)) -ge "$LKS_STACK_MIN_S" ]; then
             LKS_STACK_AT="$_co_now"; _co_stack="$(lks_stack_codec)"; [ -n "$_co_stack" ] || _co_stack=unreadable
           else _co_stack=rate_limited; fi ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$_co_now" "$(date '+%F %T')" \
      "$(lks_boot)" "$(lks_uptime)" "$_co_route" "${_co_pb:--}" "$(lks_tsv "${_co_codec:--}")" "${_co_q:--}" "${_co_rate:--}" "${_co_caps:--}" \
      "${_co_want:-?}" "${_co_out:--}" "${_co_rearm:--}" "${_co_rc:--}" "$_co_watch" "${_co_ev:--}" "$(lks_tsv "$_co_stack")" >> "$_co_f" 2>/dev/null
  fi
  # Ledger lines the capture has not copied yet (the helper keeps only its last 8).
  if [ -r "$_co_st.ledger" ]; then
    _co_seen="$LK_OUT_DIR/.codec_ledger_seen"
    _co_led="$LK_OUT_DIR/codec_ledger.tsv"
    [ -s "$_co_led" ] || printf '# copied_epoch\tboot\tledger line (u = helper uptime s; sent/read = quality@rate; rearm = forced renegotiation)\n' > "$_co_led" 2>/dev/null
    [ -f "$_co_seen" ] || true > "$_co_seen"
    _co_b="$(lks_boot)"
    awk -v e="$_co_now" -v b="$_co_b" 'FILENAME == ARGV[1] { seen[$0] = 1; next } NF && !seen[b "|" $0] { print e "\t" b "\t" $0 }' \
      "$_co_seen" "$_co_st.ledger" >> "$_co_led" 2>/dev/null
    { cat "$_co_seen"; sed "s/^/$_co_b|/" "$_co_st.ledger"; } 2>/dev/null | tail -n 64 > "$_co_seen.tmp" && mv -f "$_co_seen.tmp" "$_co_seen"
  fi
  return 0
}

# Compact stack state: what changes when the kernel / KriZygisk link changes.
lks_stack_sig() {
  _ss_w="$LKS_KZ_WORK"
  printf '%s|%s|%s|%s|%s|%s|%s|%s' \
    "$([ -e "$LKS_GATE" ] && echo gate || echo nogate)" "$(cat "$_ss_w/monitor_mode" 2>/dev/null)" \
    "$(lks_kv "$_ss_w/module.prop" monitor_status)" "$(lks_kv "$_ss_w/module.prop" zygote_64_status)" \
    "$(lks_kv "$_ss_w/module.prop" zygote_32_status)" "$(lks_kv "$_ss_w/module.prop" daemon_64_status)" \
    "$(sed -n 's/^suspended=//p' "$_ss_w/crash_protection.status" 2>/dev/null | tr '\n' ',')" \
    "$([ -e "$LKS_KZ_DIAG/safe_mode" ] && echo safe || echo normal)"
}

lk_stack_snapshot() {  # tag
  _sn_f="$LK_OUT_DIR/stack_timeline.txt"
  _sn_w="$LKS_KZ_WORK"
  {
    echo "===== STACK $1 $(date '+%F %T') epoch=$(date +%s) boot=$(lks_boot) uptime=$(lks_uptime) ====="
    echo "kernel_release=$(uname -r 2>/dev/null)"
    echo "kernel_version=$(head -c 300 "$LKS_PROC/version" 2>/dev/null | tr '\n' ' ')"
    if { uname -r 2>/dev/null; cat "$LKS_PROC/version" 2>/dev/null; } | grep -qi krilikd; then echo "krilikd_marker=yes"; else echo "krilikd_marker=no"; fi
    echo "exec_gate_node=$([ -e "$LKS_GATE" ] && echo present || echo absent)"
    if [ -r "$LKS_KZ_MOD/module.prop" ]; then
      echo "krizygisk_module=$(lks_kv "$LKS_KZ_MOD/module.prop" name | tr -d '\n') $(lks_kv "$LKS_KZ_MOD/module.prop" version) code=$(lks_kv "$LKS_KZ_MOD/module.prop" versionCode)"
      echo "krizygisk_disabled=$([ -e "$LKS_KZ_MOD/disable" ] && echo yes || echo no)"
    else
      echo "krizygisk_module=absent"
    fi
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
    [ -r "$LKS_KZ_DIAG/diag/boot.state" ] && sed 's/^/boot_guard_state./' "$LKS_KZ_DIAG/diag/boot.state" 2>/dev/null
    echo "dmesg (KriZygisk mirror, last 20):"
    dmesg 2>/dev/null | grep -E 'krizygisk: |krilikd' | tail -n 20 | sed 's/^/  /'
    # KriZygisk's own log lines (a debug build of KriZygisk logs every stage); bounded read of the
    # buffer tail, only at snapshot moments (start, boot, change, end), never per poll.
    echo "logcat (zygisk lines, last 40):"
    logcat -d -t 4000 2>/dev/null | grep -iE 'zygisk|krilikd' | tail -n 40 | sed 's/^/  /'
    echo ""
  } >> "$_sn_f" 2>/dev/null
  LKS_STACK_SIG="$(lks_stack_sig)"
  return 0
}

lk_stack_observe() {
  _so_sig="$(lks_stack_sig)"
  [ "$_so_sig" = "$LKS_STACK_SIG" ] && return 0
  lk_stack_snapshot change
}

# ----- report sections ----------------------------------------------------------------------
lk_emit_codec_report() {
  echo "----- BLUETOOTH CODEC / SAMPLE RATE TIMELINE (192 kHz question) -----"
  _cr_f="$LK_OUT_DIR/codec_timeline.tsv"
  _cr_l="$LK_OUT_DIR/codec_ledger.tsv"
  if [ ! -s "$_cr_f" ] || [ "$(grep -vc '^#' "$_cr_f" 2>/dev/null)" = 0 ]; then
    echo "no codec rows (the codec helper is off, or nothing was observed)"; echo ""; return 0
  fi
  awk -F'\t' -v now="$(date +%s)" '
    /^#/ { next }
    { n++; e[n] = $1; iso[n] = $2; boot[n] = $3; route[n] = $5; pb[n] = $6; codec[n] = $7; rate[n] = $9; caps[n] = $10
      watch[n] = $15; stack[n] = $17; boots[$3] = 1 }
    END {
      nb = 0; for (b in boots) nb++
      printf "rows: %d over %d boot(s)\n", n, nb
      for (i = 1; i <= n; i++) {
        d = ((i < n) ? e[i + 1] : now) - e[i]; if (d < 0) d = 0
        if (route[i] ~ /^bt/ && pb[i] == 1) {
          bt += d
          if (caps[i] ~ /^[0-9]+$/ && rate[i] ~ /^[0-9]+$/ && rate[i] + 0 < caps[i] + 0) { low += d; lowep++
            printf "  below the link maximum: %s for %ds at %s (link max %s) codec %s, helper %s, stack says %s\n", iso[i], d, rate[i], caps[i], codec[i], (watch[i] == 1 ? "running" : "NOT running"), stack[i] }
          if (watch[i] != 1) nowatch += d
        }
        sr = ""
        if (stack[i] ~ / [0-9]+ / && rate[i] ~ /^[0-9]+$/) { m = split(stack[i], s, " "); for (k = 1; k <= m; k++) if (s[k] ~ /^[0-9][0-9][0-9][0-9]+$/) { sr = s[k]; break }
          if (sr != "" && sr + 0 != rate[i] + 0) mism++ }
      }
      printf "Bluetooth playback observed: %ds; below the link maximum: %ds in %d sampled episode(s); helper not running during playback: %ds\n", bt, low, lowep + 0, nowatch
      printf "stack readout disagreeing with the helper: %d row(s)\n", mism + 0
    }' "$_cr_f"
  if [ -s "$_cr_l" ]; then
    _cr_n="$(grep -vc '^#' "$_cr_l")"
    _cr_r="$(grep -c 'rearm=success' "$_cr_l")"; _cr_p="$(grep -cE 'rearm=(pending|intermediate_applied)' "$_cr_l")"
    _cr_x="$(grep -cE 'rearm=(failed|gave_up|refused)' "$_cr_l")"
    echo "helper ledger: $_cr_n line(s); forced renegotiations: success $_cr_r, in progress $_cr_p, failed $_cr_x"
    echo "last ledger lines (copied epoch, boot, line):"
    grep -v '^#' "$_cr_l" | tail -n 12 | sed 's/^/  /'
  fi
  echo "a short 96 kHz window at playback start that the helper corrects (rearm=success) is the stack renegotiating; a lasting one, or one with the helper not running, is the case to send."
  echo "files: codec_timeline.tsv (one row per change), codec_ledger.tsv (helper outcomes with wall time and boot)"
  echo ""
}

lk_emit_stack_report() {
  echo "----- KERNEL + KRIZYGISK STACK -----"
  _sr_f="$LK_OUT_DIR/stack_timeline.txt"
  if [ ! -s "$_sr_f" ]; then echo "no stack snapshot"; echo ""; return 0; fi
  awk '/^===== STACK / { n++; tag = $3; boot = ""; for (i = 1; i <= NF; i++) if ($i ~ /^boot=/) boot = substr($i, 6); t[tag]++; b[boot] = 1; next }
    /^krilikd_marker=/ { km = substr($0, 16) } /^exec_gate_node=/ { g[substr($0, 16)]++ } /^monitor_mode=/ { m[substr($0, 14)]++ }
    /^krizygisk_module=/ { kz = substr($0, 18) } /^safe_mode=on/ { safe++ }
    /^(zygote_64_status|zygote_32_status)=not_injected/ { noinj++ } /^daemon_(64|32)_status=crashed/ { crash++ }
    /^crash_protection\.suspended=/ { susp++ }
    END {
      nb = 0; for (x in b) nb++
      printf "snapshots: %d over %d boot(s):", n, nb; for (x in t) printf " %s=%d", x, t[x]; print ""
      printf "KRILIKD marker: %s; exec gate node:", km; for (x in g) printf " %s=%d", x, g[x]; printf "; monitor mode:"; for (x in m) printf " %s=%d", (x == "" ? "unknown" : x), m[x]; print ""
      printf "KriZygisk: %s\n", kz
      printf "snapshots with Safe mode: %d, with a Zygote not injected: %d, with a crashed daemon: %d, with suspended modules: %d\n", safe + 0, noinj + 0, crash + 0, susp + 0
    }' "$_sr_f"
  echo "file: stack_timeline.txt (full snapshot at start, every boot, every change, end; with the KriZygisk dmesg mirror)"
  echo ""
}

# Two digest rows for the WebUI log report (asb_fullday_digest.sh). Tab-separated key=value.
lks_digest() {  # capture dir
  _dg_d="$1"
  if [ -s "$_dg_d/codec_timeline.tsv" ]; then
    _dg_r="$( { grep -c 'rearm=success' "$_dg_d/codec_ledger.tsv"; grep -cE 'rearm=(pending|intermediate_applied)' "$_dg_d/codec_ledger.tsv"; grep -cE 'rearm=(failed|gave_up|refused)' "$_dg_d/codec_ledger.tsv"; } 2>/dev/null | tr '\n' ' ')"
    awk -F'\t' -v now="$(date +%s)" -v r="$_dg_r" '
      /^#/ { next }
      { n++; e[n] = $1; boot[n] = $3; route[n] = $5; pb[n] = $6; codec[n] = $7; rate[n] = $9; caps[n] = $10; watch[n] = $15; stack[n] = $17; boots[$3] = 1 }
      END {
        if (!n) exit
        for (i = 1; i <= n; i++) {
          d = ((i < n) ? e[i + 1] : now) - e[i]; if (d < 0) d = 0
          if (route[i] ~ /^bt/ && pb[i] == 1) { bt += d
            if (caps[i] ~ /^[0-9]+$/ && rate[i] ~ /^[0-9]+$/ && rate[i] + 0 < caps[i] + 0) { low += d; eps++ }
            if (watch[i] != 1) nw += d }
          sr = ""; m = split(stack[i], s, " "); for (k = 1; k <= m; k++) if (s[k] ~ /^[0-9][0-9][0-9][0-9]+$/) { sr = s[k]; break }
          if (sr != "" && rate[i] ~ /^[0-9]+$/ && sr + 0 != rate[i] + 0) mism++
        }
        nb = 0; for (b in boots) nb++
        split(r, rr, " ")
        gsub(/\t/, " ", codec[n])
        printf "btcodec\trows=%d\tboots=%d\tbt_s=%d\tlow_s=%d\tlow_eps=%d\tnowatch_s=%d\tmism=%d\tcodec=%s\trate=%s\tcaps=%s\trearm_ok=%d\trearm_wait=%d\trearm_fail=%d\n",
          n, nb, bt, low, eps, nw, mism, codec[n], rate[n], caps[n], rr[1] + 0, rr[2] + 0, rr[3] + 0
      }' "$_dg_d/codec_timeline.tsv" 2>/dev/null
  fi
  if [ -s "$_dg_d/stack_timeline.txt" ]; then
    awk '/^===== STACK / { n++; for (i = 1; i <= NF; i++) if ($i ~ /^boot=/) b[substr($i, 6)] = 1; next }
      /^krilikd_marker=/ { km = substr($0, 16) } /^exec_gate_node=present/ { g++ } /^monitor_mode=/ { mm = substr($0, 14) }
      /^krizygisk_module=/ { kz = substr($0, 18); gsub(/\t/, " ", kz) } /^safe_mode=on/ { safe++ }
      /^(zygote_64_status|zygote_32_status)=not_injected/ { noinj++ } /^daemon_(64|32)_status=crashed/ { crash++ }
      /^crash_protection\.suspended=/ { susp++ }
      END { if (!n) exit; nb = 0; for (x in b) nb++
        printf "stackx\tsnaps=%d\tboots=%d\tkrilikd=%s\tgate=%d\tmode=%s\tkz=%s\tnoinj=%d\tcrash=%d\tsafe=%d\tsusp=%d\n", n, nb, km, g + 0, (mm == "" ? "unknown" : mm), kz, noinj + 0, crash + 0, safe + 0, susp + 0 }' "$_dg_d/stack_timeline.txt" 2>/dev/null
  fi
  return 0
}
