#!/system/bin/sh
# asb_lifecycle.sh - find, stop and start ASB's own running service stack (V66 test36).
#
# Used by the live update (runtime/asb_update_apply.sh hot) and by the KernelSU quick-restart
# hook (emulated-soft-reboot.sh). Both need the same thing: the processes the PREVIOUS
# service.sh started must be gone before a new service.sh runs, or two shell stacks and two
# governors would write the same nodes.
#
# What counts as ASB's stack - nothing else is ever signalled:
#   service   a shell running "$MODDIR/service.sh" (the boot script and every "( ... ) &"
#             loop it forked keep that command line);
#   governor  the native daemon: argv0 "$MODDIR/bin/asb" with no argument, or the pid in
#             /dev/.asb/governor.pid when that process is "<something>/bin/asb" alone;
#   attach    the DSP attacher /data/adb/asb/asb_dsp_attach (directly or via linker64);
#   resident  the long-running watchers service.sh or the WebUI start in the background and
#             that outlive their parent (listed in RESIDENTS below, script + mode);
#   child     any process descended from one of the above at the moment of the scan
#             (sleep, getevent, a helper script in mid-pass).
# A process is matched by its exact argument list, never by a substring: a `grep` or `cat`
# that merely names service.sh is not a shell running it. The caller and its ancestors are
# always excluded. Root-manager process groups are NOT used: KernelSU starts module scripts
# in init's process group, so a group signal would reach init's whole group.
#
# Stop: TERM to every matched process at once (their own EXIT/TERM traps release locks), up to
# 2.5 s for them to go, KILL for what is left (identity re-checked by start time, so a pid that
# was reused in the meantime is never hit), then a fresh scan; one more round for anything a
# dying loop started in between, after which the scan must find nothing. Worst case about 7 s
# (3.5 s with --once, which the quick-restart hook uses: KernelSU gives that stage 5 s), typically
# well under one. A
# stale governor pid file is removed so asb_governor_running cannot mistake a reused pid.
#
#   asb_lifecycle.sh list    one line per matched process: pid role
#   asb_lifecycle.sh count   governor=N service=N attach=N resident=N child=N
#   asb_lifecycle.sh stop [--once]  prints stop=ok|incomplete and counts; exit 1 when incomplete
#   asb_lifecycle.sh start   starts "$MODDIR/service.sh" detached; prints started_pid=N
#
# Host tests point ASB_LC_MODDIR, ASB_GOV_PIDFILE and ASB_LC_ATTACH at a fixture tree and run
# real stub processes; the scan itself always reads the real /proc.

MODDIR="${ASB_LC_MODDIR:-${MODDIR:-/data/adb/modules/AutoSystemBoost}}"
GOV_PIDFILE="${ASB_GOV_PIDFILE:-/dev/.asb/governor.pid}"
ATTACH="${ASB_LC_ATTACH:-/data/adb/asb/asb_dsp_attach}"
PROC=/proc
# script:mode - an empty mode matches any arguments.
RESIDENTS="asb_drain_meter.sh:run asb_net_routes.sh:watch asb_ltpo_video.sh:watch asb_wifi_fallback.sh:watch asb_ltpo_touch.sh:"

_lc_sane_moddir() {
  case "$MODDIR" in
    "/"*"/AutoSystemBoost") return 0 ;;
  esac
  echo "error=bad_moddir"
  return 1
}

# Every process: "pid ppid state starttime". comm may hold spaces and parentheses, so the
# fields are taken after the LAST ')'.
_lc_table() {
  cat "$PROC"/[0-9]*/stat 2>/dev/null | awk '
    {
      s = $0; p = 0
      while ((k = index(substr(s, p + 1), ")")) > 0) p += k
      if (p == 0) next
      n = split(substr(s, p + 2), f, " ")
      if (n < 20) next
      split(s, h, " ")
      print h[1], f[2], f[1], f[20]
    }'
}

_lc_base() { echo "${1##*/}"; }

# Role of one pid from its argument list, or nothing.
_lc_role() {
  _lr_pid="$1"
  [ -r "$PROC/$_lr_pid/cmdline" ] || return 0
  _lr_ifs="$IFS"
  IFS='
'
  set -f
  # shellcheck disable=SC2046
  set -- $(tr '\0' '\n' < "$PROC/$_lr_pid/cmdline" 2>/dev/null)
  set +f
  IFS="$_lr_ifs"
  [ "$#" -gt 0 ] || return 0
  _lr_a1="$1"; _lr_a2="${2:-}"; _lr_a3="${3:-}"; _lr_a4="${4:-}"; _lr_n="$#"
  # governor: argv0 is the module binary and there is no argument (CLI calls carry one).
  if [ "$_lr_n" = 1 ] && [ "$_lr_a1" = "$MODDIR/bin/asb" ]; then echo governor; return 0; fi
  if [ "$_lr_n" = 1 ] && [ -n "${_lc_govpid:-}" ] && [ "$_lr_pid" = "$_lc_govpid" ]; then
    case "$_lr_a1" in */bin/asb) echo governor; return 0 ;; esac
  fi
  # attach: direct, or handed to the dynamic linker.
  if [ "$_lr_a1" = "$ATTACH" ]; then echo attach; return 0; fi
  case "$(_lc_base "$_lr_a1")" in
    linker|linker64) [ "$_lr_a2" = "$ATTACH" ] && { echo attach; return 0; } ;;
  esac
  # A shell running a script: "sh path [mode]" or "busybox sh path [mode]".
  _lr_script=""; _lr_mode=""
  case "$(_lc_base "$_lr_a1")" in
    sh|ash|mksh|bash|dash) _lr_script="$_lr_a2"; _lr_mode="$_lr_a3" ;;
    busybox|busybox64) [ "$_lr_a2" = sh ] && { _lr_script="$_lr_a3"; _lr_mode="$_lr_a4"; } ;;
  esac
  [ -n "$_lr_script" ] || return 0
  if [ "$_lr_script" = "$MODDIR/service.sh" ]; then echo service; return 0; fi
  for _lr_r in $RESIDENTS; do
    _lr_rn="${_lr_r%%:*}"; _lr_rm="${_lr_r#*:}"
    [ "$_lr_script" = "$MODDIR/runtime/$_lr_rn" ] || continue
    if [ -z "$_lr_rm" ] || [ "$_lr_mode" = "$_lr_rm" ]; then echo resident; return 0; fi
  done
  return 0
}

# Pids whose argument list contains the module dir or the attacher path. Never blind: an empty
# candidate list would let a new service start next to the old one.
#   1. One `head` over every cmdline file: it prints a "==> file <==" header before each, so
#      three processes read them all whatever their number; NULs become spaces after the read.
#   2. grep -l over the files, when this grep reads past a NUL (GNU and toybox do; busybox may
#      not, which the probe shows).
#   3. One read per process - slower, always right.
_lc_candidates() {
  _cd_out="$(head -c 8192 "$PROC"/[0-9]*/cmdline 2>/dev/null | tr '\0' ' ' | awk -v a="$MODDIR/" -v b="$ATTACH" '
    /^==> .*cmdline <==$/ { n = split($2, x, "/"); pid = x[n - 1]; hdr++; next }
    pid != "" && (index($0, a) || index($0, b)) { print pid }
    END { print "#hdr=" (hdr + 0) }')"
  _cd_hdr="$(printf '%s\n' "$_cd_out" | sed -n 's/^#hdr=//p')"
  if [ "${_cd_hdr:-0}" -ge 2 ] 2>/dev/null; then
    printf '%s\n' "$_cd_out" | grep -v '^#hdr=' | sort -u
    return 0
  fi
  if [ "$(printf 'sh\000/x/AutoSystemBoost/service.sh\000' | grep -lF -e '/x/AutoSystemBoost/' 2>/dev/null)" ]; then
    grep -lF -e "$MODDIR/" -e "$ATTACH" "$PROC"/[0-9]*/cmdline 2>/dev/null \
      | sed -n 's|^.*/\([0-9][0-9]*\)/cmdline$|\1|p'
    return 0
  fi
  for _cd_f in "$PROC"/[0-9]*/cmdline; do
    case "$(tr '\0' ' ' < "$_cd_f" 2>/dev/null)" in
      *"$MODDIR/"*|*"$ATTACH"*) _cd_p="${_cd_f%/cmdline}"; echo "${_cd_p##*/}" ;;
    esac
  done
}

# Matched processes and their descendants, minus the caller's own chain.
# Output: "pid start role" per line.
_lc_scan() {
  _lc_govpid=""
  [ -r "$GOV_PIDFILE" ] && { read -r _lc_govpid < "$GOV_PIDFILE"; } 2>/dev/null
  case "$_lc_govpid" in ''|*[!0-9]*) _lc_govpid="" ;; esac
  _lc_tab="$(_lc_table)"
  # The caller and every ancestor (a hot-apply or quick-restart script runs from the module).
  _lc_self=" $$ "
  _lc_p="$$"
  _lc_i=0
  while [ -n "$_lc_p" ] && [ "$_lc_p" != 0 ] && [ "$_lc_p" != 1 ] && [ "$_lc_i" -lt 64 ]; do
    _lc_p="$(printf '%s\n' "$_lc_tab" | awk -v p="$_lc_p" '$1 == p { print $2; exit }')"
    [ -n "$_lc_p" ] && _lc_self="$_lc_self$_lc_p "
    _lc_i=$((_lc_i + 1))
  done
  # Candidates: only processes whose argument list names the module dir, the attacher or the
  # governor pid. One grep over every cmdline instead of one read per process.
  _lc_cand="$(_lc_candidates)"
  [ -n "$_lc_govpid" ] && _lc_cand="$_lc_cand $_lc_govpid"
  _lc_roots=""
  for _lc_c in $_lc_cand; do
    case "$_lc_self" in *" $_lc_c "*) continue ;; esac
    case " $_lc_roots " in *" $_lc_c:"*) continue ;; esac
    _lc_r="$(_lc_role "$_lc_c")"
    [ -n "$_lc_r" ] && _lc_roots="$_lc_roots $_lc_c:$_lc_r"
  done
  printf '%s\n' "$_lc_tab" | awk -v roots="$_lc_roots" -v self="$_lc_self" '
    BEGIN {
      n = split(roots, r, " ")
      for (i = 1; i <= n; i++) { split(r[i], x, ":"); role[x[1]] = x[2] }
      m = split(self, s, " ")
      for (i = 1; i <= m; i++) skip[s[i]] = 1
    }
    { pp[$1] = $2; st[$1] = $3; start[$1] = $4; pid[NR] = $1 }
    END {
      changed = 1
      while (changed) {
        changed = 0
        for (i = 1; i <= NR; i++) {
          q = pid[i]
          if ((q in role) || (q in skip)) continue
          if (pp[q] in role) { role[q] = "child"; changed = 1 }
        }
      }
      for (q in role) {
        if (q in skip) continue
        if (!(q in st)) continue
        if (st[q] == "Z") continue
        print q, start[q], role[q]
      }
    }'
}

# The subset of "pid start ..." lines that is still the same live process.
_lc_still() {
  _ls_want="$(printf '%s\n' "$1" | awk 'NF >= 2 { printf "%s:%s ", $1, $2 }')"
  [ -n "$_ls_want" ] || return 0
  _lc_table | awk -v want="$_ls_want" '
    BEGIN { n = split(want, w, " "); for (i = 1; i <= n; i++) { split(w[i], x, ":"); s[x[1]] = x[2] } }
    ($1 in s) && s[$1] == $4 && $3 != "Z" { print $1, $4 }'
}

_lc_counts() {
  printf '%s\n' "$1" | awk '
    NF >= 3 { c[$3]++ }
    END { printf "governor=%d service=%d attach=%d resident=%d child=%d\n", c["governor"], c["service"], c["attach"], c["resident"], c["child"] }'
}

# One TERM -> wait -> KILL round over a given set; prints the number KILLed.
_lc_round() {
  _rd_set="$1"
  # shellcheck disable=SC2046
  kill -TERM $(printf '%s\n' "$_rd_set" | awk '{print $1}') 2>/dev/null
  _rd_i=0
  _rd_left="$(_lc_still "$_rd_set")"
  while [ -n "$_rd_left" ] && [ "$_rd_i" -lt 25 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _rd_i=$((_rd_i + 1))
    _rd_left="$(_lc_still "$_rd_set")"
  done
  if [ -z "$_rd_left" ]; then echo 0; return 0; fi
  # shellcheck disable=SC2046
  kill -KILL $(printf '%s\n' "$_rd_left" | awk '{print $1}') 2>/dev/null
  _rd_i=0
  while [ -n "$(_lc_still "$_rd_left")" ] && [ "$_rd_i" -lt 7 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    _rd_i=$((_rd_i + 1))
  done
  printf '%s\n' "$_rd_left" | awk 'NF' | wc -l | tr -d ' '
}

lc_stop() {
  _lc_sane_moddir || return 1
  _st_set="$(_lc_scan)"
  if [ -z "$_st_set" ]; then
    echo "stop=ok"
    echo "stopped=0 killed=0"
    _lc_pidfile_clean
    return 0
  fi
  _lc_counts "$_st_set" | sed 's/^/found_/; s/ / found_/g'
  _st_total=0; _st_killed=0; _st_round=0
  # Every matched process at once, then a fresh scan: a loop that forked a child, or a liveness
  # loop that restarted the governor, between the scan and its own TERM is caught by a second
  # round instead of being left behind. --once (the quick-restart hook) skips the second round:
  # KernelSU moves on after 5 s and starts the new boot stages, which a late scan must not see.
  _st_rounds=2; [ "${1:-}" = --once ] && _st_rounds=1
  while [ -n "$_st_set" ] && [ "$_st_round" -lt "$_st_rounds" ]; do
    _st_round=$((_st_round + 1))
    _st_total=$((_st_total + $(printf '%s\n' "$_st_set" | awk 'NF' | wc -l | tr -d ' ')))
    _st_k="$(_lc_round "$_st_set")"
    case "$_st_k" in ''|*[!0-9]*) _st_k=0 ;; esac
    _st_killed=$((_st_killed + _st_k))
    _st_set="$(_lc_scan)"
  done
  _lc_pidfile_clean
  if [ -n "$_st_set" ]; then
    echo "stop=incomplete"
    echo "stopped=$_st_total killed=$_st_killed"
    echo "left=$(printf '%s\n' "$_st_set" | awk '{printf "%s%s:%s", (NR > 1 ? "," : ""), $1, $3}')"
    return 1
  fi
  echo "stop=ok"
  echo "stopped=$_st_total killed=$_st_killed"
  return 0
}

# Remove the governor pid file when it no longer names a live governor.
_lc_pidfile_clean() {
  _pc_pid=""
  [ -e "$GOV_PIDFILE" ] || return 0
  { read -r _pc_pid < "$GOV_PIDFILE"; } 2>/dev/null
  case "$_pc_pid" in ''|*[!0-9]*) rm -f "$GOV_PIDFILE" 2>/dev/null; return 0 ;; esac
  _lc_govpid="$_pc_pid"
  if [ "$(_lc_role "$_pc_pid")" != governor ]; then
    rm -f "$GOV_PIDFILE" 2>/dev/null
  fi
  return 0
}

lc_start() {
  _lc_sane_moddir || return 1
  [ -f "$MODDIR/service.sh" ] || { echo "error=no_service_sh"; return 1; }
  # The same shape as the root manager's service stage: "sh <path>", working directory the
  # module, no terminal. A shell that ignores SIGPIPE (the KernelSU hot-install runner does)
  # passes that on, and all output goes to /dev/null anyway.
  ( cd "$MODDIR" 2>/dev/null || cd /; exec sh "$MODDIR/service.sh" ) </dev/null >/dev/null 2>&1 &
  echo "started_pid=$!"
  return 0
}

case "${1:-}" in
  list)  _lc_sane_moddir || exit 1; _lc_scan | awk '{print $1, $3}' ;;
  count) _lc_sane_moddir || exit 1; _lc_counts "$(_lc_scan)" ;;
  stop)  lc_stop "${2:-}"; exit $? ;;
  start) lc_start; exit $? ;;
  *) echo "usage: asb_lifecycle.sh list|count|stop|start" >&2; exit 64 ;;
esac
