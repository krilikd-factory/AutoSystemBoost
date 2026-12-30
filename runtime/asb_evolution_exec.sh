#!/system/bin/sh
# ASB Evolution Engine, stage 4: the manual bounded A/B/A Executor, with its Planner, Safety Gate,
# Strategy Registry and recovery. The Evaluator (asb_evolution.sh) stays read-only.
#
# Roles, kept apart:
#   Planner      proposes exactly one next candidate and explains it; writes nothing, starts
#                nothing.
#   Safety Gate  checks a declared candidate independently and fails closed: an unknown
#                schema, capability, owner or read-back denies it.
#   Executor     makes no decision. On an explicit user action that the Gate allowed, it writes
#                ONE request line for the knob's existing owner (the Smart lab in the governor)
#                and pokes it through the governor's existing control socket ("asb evo-check").
#                It never writes a setting, a path, a shell command or a value of its own: the
#                request names a knob from the allowlist and an arm index the owner validates
#                again. Apply, read-back, the windows, harm stops and the restore are the
#                owner's; its account (ASB_EXEC_OWNER_OUT) is the only read-back used here.
#   Journal      the Evaluator's hash-chained journal, through its "note" command: proposal,
#                gate decision, apply, read-backs, windows, verdict, restore and rollback.
#                Rejected, inconclusive and failed runs are kept.
#   Registry     declarative, versioned entries (no code): the default champion, per-context
#                champions validated on THIS device stack and generation, rejected variants
#                with reasons. Another generation's entry is never applied: it needs a new run.
#
# Workflow: Champion -> field A/A (champion against itself) -> manual A/B/A -> restore proof ->
# predeclared holdout -> the user confirms -> the owner adopts the arm (or nothing changes).
# A reboot, a governor restart, Safe mode, a damaged journal, a generation change or an expired
# request never leaves a challenger in force and never resumes one.
#
# No timer and no worker: it runs when the Evolution page or asbdiag reads it, on a user's
# action, and once from the existing boot waiter ("recover").
#
#   sh asb_evolution_exec.sh status | propose | gate <action> | start-aa | start-aba confirm |
#      continue-holdout confirm | stop | promote <exp> | rollback <exp> | canary-optin | export |
#      devpacket | recover | passport
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
D="${ASB_EVO_DIR:-/data/adb/asb/evolution}"
X="$D/exp"
LAB="${ASB_EVO_LAB:-/dev/.asb/smart_lab.txt}"
SAFE="${ASB_EVO_SAFE:-/dev/.asb/safe_mode}"
PIN="${ASB_EXEC_PIN:-/dev/.asb/evo_pin}"
OWNER_OUT="${ASB_EXEC_OWNER_OUT:-$D/evo_lab.txt}"
ASB_BIN="${ASB_EXEC_BIN:-$MODDIR/bin/asb}"
XPOL="${ASB_EXEC_POLICY:-$MODDIR/runtime/asb_evolution_exec.policy}"
EVAL="${ASB_EXEC_EVAL:-$MODDIR/runtime/asb_evolution.sh}"
PASSPORT="${ASB_EXEC_PASSPORT:-$MODDIR/runtime/asb_passport.sh}"
BATT="${ASB_EXEC_BATTERY:-/sys/class/power_supply/battery}"
GSTATE="${ASB_EXEC_GOV_STATE:-/dev/.asb/state}"
ST="$X/state"
WIN="$X/windows"
REG="$D/registry"
LEDGER="$D/ledger"
XSCHEMA=1
KNOB=membus_off
CTX=screen_off_quiet_idle
ARMS='bus_free bus_50% bus_lowest'

_now() { case "${ASB_EVO_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_EVO_NOW" ;; esac; }
_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -c1-64; else cksum | tr -c '0-9\n' ' ' | awk '{ printf "ck%s\n", $1 }'; fi; }
_clean() { tr ' ' '_' | tr -cd 'A-Za-z0-9_.:=,;+%/-'; }
# Milliseconds modulo 1e9 (about 11.5 days), built from the digits as a string: Android's
# /system/bin/sh (mksh) does 32-bit arithmetic, where the old $((ns / 1000000)) overflowed and
# every duration from it was noise (V66 test31). A difference across the wrap is negative and
# is treated as unknown by its callers.
_ms() {
  _t="$(date +%s%N 2>/dev/null)"
  case "$_t" in ''|*[!0-9]*) _t="$(date +%s 2>/dev/null)000000" ;; esac
  case "$_t" in ''|*[!0-9]*) echo 0; return ;; esac
  [ "${#_t}" -gt 12 ] && _t="${_t%??????}" || _t="${_t}000"
  [ "${#_t}" -gt 9 ] && _t="${_t#"${_t%?????????}"}"
  while [ "${#_t}" -gt 1 ] && [ "${_t#0}" != "$_t" ]; do _t="${_t#0}"; done
  echo "$_t"
}

# ---- state ----------------------------------------------------------------------------------
_get() { sed -n "s/^$1=//p" "$ST" 2>/dev/null | head -n 1; }
# V66 test31: the Executor owns the lifecycle of its directory "exp" (state, windows, starts,
# history). It is made on first need, idempotently, private to root; nothing else creates it,
# so a phone that never ran an experiment has none (owner's E1: devpacket failed on it).
_ensure_x() {
  [ -d "$X" ] && [ -w "$X" ] && return 0
  mkdir -p "$X" 2>/dev/null && chmod 0700 "$X" 2>/dev/null; [ -d "$X" ] && [ -w "$X" ]
}
_set() {  # key value [key value ...] - one atomic rewrite
  _ensure_x || return 1
  __acc=''; while [ $# -ge 2 ]; do __acc="$__acc$1=$(printf '%s' "$2" | _clean)
"; shift 2; done
  { printf '%s' "$__acc"; if [ -r "$ST" ]; then awk -F= -v keys="$(printf '%s' "$__acc" | cut -d= -f1 | tr '\n' ' ')" 'BEGIN { n = split(keys, k, " "); for (i = 1; i <= n; i++) s[k[i]] = 1 } !($1 in s)' "$ST"; fi; } > "$ST.t" && mv -f "$ST.t" "$ST"
}
_note() { MODDIR="$MODDIR" ASB_EVO_DIR="$D" sh "$EVAL" note "$1" "$2" 2>/dev/null; }

# ---- serialization (V66 test31) ----------------------------------------------------------------
# One Executor operation at a time: every compound mutation (start, stop, promote, rollback,
# recover, the sync inside a status read) holds $D/.xlock for its whole sequence - journal
# notes, request line, state and the owner poke - not only one journal append. The lock names
# its holder by pid and that process's start time (its own bounded metadata, no cmdline): a
# lock whose holder is gone is taken over; a live holder means "busy" (exit 3, nothing changed).
# A start also leaves an intent ($X/txn) until its state is written; the next holder of the lock
# finds an interrupted start there, withdraws its request and journals the abort (a new entry,
# nothing rewritten).
XL="$D/.xlock"; XL_HELD=0
_starttime() { sed 's/^.*) //' "/proc/$1/stat" 2>/dev/null | awk '{ print $20 }'; }
_xunlock() { [ "$XL_HELD" = 1 ] || return 0; rm -f "$XL/owner" 2>/dev/null; rmdir "$XL" 2>/dev/null; XL_HELD=0; }
_xlock() {  # op [notrap]
  mkdir -p "$D" 2>/dev/null || return 1
  _xi=0
  while [ "$_xi" -lt 2 ]; do
    if mkdir "$XL" 2>/dev/null; then
      printf '%s %s %s %s\n' "$$" "$(_starttime $$)" "$(_now)" "$1" > "$XL/owner.t" 2>/dev/null && mv -f "$XL/owner.t" "$XL/owner" 2>/dev/null
      XL_HELD=1
      [ "${2:-}" = notrap ] || { trap '_xunlock' EXIT; trap '_xunlock; exit 130' INT TERM HUP; }
      _txn_recover
      # Test hook only: keeps the lock for a while so a parallel call meets it (ASB_EXEC_HOLD_S).
      [ "$1" != status ] && [ -n "${ASB_EXEC_HOLD_S:-}" ] && sleep "$ASB_EXEC_HOLD_S"
      return 0
    fi
    _lp=''; _ls=''
    [ -r "$XL/owner" ] && read -r _lp _ls _lt _lo < "$XL/owner" 2>/dev/null
    case "$_lp" in
      ''|*[!0-9]*)
        # A holder between its mkdir and its owner line is live; a lock left like that for over
        # a minute is a holder that died in between.
        [ -n "$(find "$XL" -maxdepth 0 -mmin +1 2>/dev/null)" ] || return 1 ;;
      *) if [ -d "/proc/$_lp" ] && [ "$(_starttime "$_lp")" = "$_ls" ]; then return 1; fi ;;
    esac
    mv "$XL" "$XL.dead.$$" 2>/dev/null && rm -rf "$XL.dead.$$" 2>/dev/null
    _xi=$((_xi + 1))
  done
  return 1
}
_busy() { echo 'result=busy'; echo 'reason=executor_busy'; exit 3; }
_txn() { _ensure_x && printf 'exp=%s\nkind=%s\nstep=%s\n' "$1" "$2" "$3" > "$X/txn.t" && mv -f "$X/txn.t" "$X/txn"; }
# Test hook only: dies at a named step without cleanup (ASB_EXEC_CRASH_AT), as a killed process.
_crash() { [ "${ASB_EXEC_CRASH_AT:-}" = "$1" ] && kill -KILL $$; return 0; }
_txn_recover() {
  [ -s "$X/txn" ] || return 0
  _te="$(sed -n 's/^exp=//p' "$X/txn" | head -n 1)"; _tstep="$(sed -n 's/^step=//p' "$X/txn" | head -n 1 | _clean)"
  case "$_te" in ''|*[!0-9a-f]*) rm -f "$X/txn"; return 0 ;; esac
  if [ "$(_get exp_id)" != "$_te" ]; then
    # It never reached its state: no run of it exists. Its request is withdrawn.
    if grep -q "|exp=$_te|" "$PIN" 2>/dev/null; then rm -f "$PIN" 2>/dev/null; _poke; fi
    _note abort "exp=$_te;why=interrupted_start;step=${_tstep:-unknown}" >/dev/null
    _set last_reason interrupted_start
  fi
  rm -f "$X/txn"
}

# ---- constitution ---------------------------------------------------------------------------
_xpolicy() {
  XP_OK=0; XP_HASH=none
  [ -r "$XPOL" ] || return 1
  XP_HASH="$(_sha < "$XPOL" | cut -c1-12)"
  eval "$(awk -F= '
    /^[[:space:]]*#/ || !NF { next }
    { k = $1; v = substr($0, length($1) + 2) }
    k == "schema" && v == "1" { s = 1 }
    k == "active" && v == "membus_off" { act = v }
    k == "canary" && v == "off" { can = 1 }
    k ~ /^(aa_plan|aba_plan|holdout_plan)$/ && v ~ /^[ABab]+$/ && length(v) <= 24 { pl[k] = v }
    k ~ /^(aa_min_pairs|aba_min_pairs|holdout_min_pairs|aa_max_age_days|ttl_h|daily_budget|soc_min_points|night_min|stale_days)$/ && v ~ /^[1-9][0-9]*$/ { num[k] = v }
    k ~ /^(aa_max_bias|aa_t|min_gain|t_min|dearer|meter_ratio_tol)$/ && v ~ /^[0-9]+(\.[0-9]+)?$/ && v + 0 > 0 { num[k] = v }
    END {
      need = "aa_min_pairs aba_min_pairs holdout_min_pairs aa_max_age_days ttl_h daily_budget soc_min_points night_min stale_days aa_max_bias aa_t min_gain t_min dearer meter_ratio_tol"
      m = split(need, w, " "); good = s && act != "" && can && ("aa_plan" in pl) && ("aba_plan" in pl) && ("holdout_plan" in pl)
      for (i = 1; i <= m; i++) if (!(w[i] in num)) good = 0
      # Floors: never looser than the lab (src/asb_lab.h) or the shipped protocol.
      if (num["aa_min_pairs"] + 0 < 3 || num["aba_min_pairs"] + 0 < 3 || num["holdout_min_pairs"] + 0 < 2 || num["t_min"] + 0 < 2.5 ||
          num["aa_t"] + 0 > 2.5 || num["aa_max_bias"] + 0 > 0.03 || num["min_gain"] + 0 < 0.03 || num["dearer"] + 0 > 0.15 ||
          num["ttl_h"] + 0 > 72 || num["daily_budget"] + 0 > 2 || num["meter_ratio_tol"] + 0 > 0.5 || num["night_min"] + 0 < 180 ||
          num["aa_max_age_days"] + 0 > 30 || num["stale_days"] + 0 > 14 || num["soc_min_points"] + 0 < 2) good = 0
      if (pl["aa_plan"] ~ /[Bb]/ || pl["aba_plan"] !~ /^A(BA)+$/ || pl["holdout_plan"] !~ /^a(ba)+$/ || length(pl["aa_plan"]) % 2) good = 0
      for (i = 1; i <= m; i++) if (w[i] in num) printf "XP_%s=%s\n", w[i], num[w[i]]
      for (k in pl) printf "XP_%s=%s\n", k, pl[k]
      printf "XP_GOOD=%d\n", good
    }' "$XPOL" 2>/dev/null)"
  [ "${XP_GOOD:-0}" = 1 ] && XP_OK=1
  [ "$XP_OK" = 1 ]
}

# ---- inputs: evaluator, owner, lab, passport ------------------------------------------------
EVOUT=''
_evaluator() { EVOUT="$(MODDIR="$MODDIR" ASB_EVO_DIR="$D" ASB_EVO_LAB="$LAB" ASB_EVO_SAFE="$SAFE" sh "$EVAL" status 2>/dev/null)"; }
_ev() { printf '%s\n' "$EVOUT" | sed -n "s/^$1=//p" | head -n 1; }
OWNER=''
_owner() { OWNER="$("$ASB_BIN" evo-status 2>/dev/null | grep -m1 '^evo|active=')"; }
_ow() { printf '%s\n' "$OWNER" | tr '|' '\n' | sed -n "s/^$1=//p" | head -n 1; }
_poke() { "$ASB_BIN" evo-check >/dev/null 2>&1; }
# The knob's champion as the owner publishes it (arm index from the arm's name).
_lab_champ() {
  awk -F'|' -v arms="$ARMS" '$1 == "knob" && $2 == "membus_off" { n = split(arms, a, " "); b = $4; gsub(/ /, "_", b)
    for (i = 1; i <= n; i++) if (a[i] == b) { print i - 1; exit } }' "$LAB" 2>/dev/null
}
_lab_state() { awk -F'|' '$1 == "knob" && $2 == "membus_off" { print $3; exit }' "$LAB" 2>/dev/null; }
_lab_build() { awk -F'|' '$1 == "kstat" && $2 == "membus_off" { print $10; exit }' "$LAB" 2>/dev/null; }
PP=''
_passport() { PP="$(MODDIR="$MODDIR" ASB_EVO_LAB="$LAB" ASB_PP_LIVE=0 sh "$PASSPORT" show 2>/dev/null)"; }
_pp() { printf '%s\n' "$PP" | sed -n "s/^$1=//p" | head -n 1; }
# The Champion key: device stack + ASB payload + ROM/kernel + capability generation + knob +
# context. Opaque; a change in any part is a different key.
GEN=''
_gen() {
  _id="$(_ev generation)"; _sg="$(_pp stack_gen)"; _rg="$(_pp rom_gen)"; _kg="$(_pp kernel_gen)"; _cg="$(_pp cap_gen)"
  GEN_OK=1; GEN_WHY=''
  case "$_id:$_sg:$_rg:$_kg:$_cg" in *unknown*|*::*|:*|*:) GEN_OK=0 ;; esac
  [ "$(_ev identity_complete)" = 1 ] || GEN_OK=0
  # V66 test31: a passport read before the lab published its bus probe hashes "unprobed" into
  # cap_gen; such a generation is incomplete (it changes by itself once the probe is known -
  # owner's 4e05b9c4e238 -> 5fc4f0f0e8d6 on one build) and is never compared or stored.
  [ "$(_pp bus_kind)" = unprobed ] && { GEN_OK=0; GEN_WHY=capability_probe_pending; }
  # V66 test31: the owner's build identity (the ROM/kernel hash its store is keyed to, kstat
  # field 10) must be a real uint32: missing or 0 is unknown, anything else malformed - and no
  # usable generation is made from it.
  _lb="$(_lab_build)"
  case "$_lb" in
    ''|0) GEN_OK=0; GEN_WHY="${GEN_WHY:-owner_build_unknown}" ;;
    *[!0-9]*) GEN_OK=0; GEN_WHY="${GEN_WHY:-owner_build_invalid}" ;;
    *) if [ "${#_lb}" -gt 10 ] || { [ "${#_lb}" = 10 ] && [ "$_lb" \> 4294967295 ]; }; then GEN_OK=0; GEN_WHY="${GEN_WHY:-owner_build_invalid}"; fi ;;
  esac
  GEN="$(printf '%s|%s|%s|%s|%s|%s|%s|%s' "$_id" "$_sg" "$_rg" "$_kg" "$_cg" "$(_lab_build)" "$KNOB" "$CTX" | _sha | cut -c1-12)"
  # D12: the parts, each as a short opaque hash, so a closed gate can say WHAT changed (the
  # owner's A/A of 10.12 stopped counting on 12.12 and the page only said "another build").
  GENP=''
  for _p in "measure:${_id%%:*}" "stack:$_sg" "rom:$_rg" "kernel:$_kg" "caps:$_cg" "owner:$_lb"; do
    GENP="$GENP${GENP:+,}${_p%%:*}=$(printf '%s' "${_p#*:}" | _sha | cut -c1-8)"
  done
}
# The parts of $GENP that differ from a stored part list ($1); unknown without one.
_gen_changed() {
  [ -n "$1" ] || { echo unknown; return; }
  printf '%s\n%s\n' "$1" "$GENP" | awk -F, 'NR == 1 { for (i = 1; i <= NF; i++) a[i] = $i; next }
    { for (i = 1; i <= NF; i++) if (a[i] != $i) { split($i, k, "="); o = o (o ? "," : "") k[1] } }
    END { print (o ? o : "none") }'
}
_battery_full() {  # uAh, or nothing
  for f in charge_full charge_full_design; do
    _v="$(head -n 1 "$BATT/$f" 2>/dev/null | tr -cd '0-9')"
    [ -n "$_v" ] && [ "$_v" -gt 100000 ] 2>/dev/null && { echo "$_v"; return 0; }
  done
}

# ---- evaluation of owner windows --------------------------------------------------------------
# Owner window line: win|exp|idx|phase|arm|res|dur|mw|cc0|cc1|soc0|soc1|t0|tmin|tmax|traffic|busy|spell|ab|wall
# mode aa: every odd kept champion window against its kept neighbours, as mode sel reads a B.  mode sel: B windows of the
# uppercase plan against their kept A neighbours.  mode hold: the same, lowercase only (the
# holdout never takes part in selection, and selection never sees it).
EVAL_X='
function numok(x) { return x ~ /^-?[0-9]+(\.[0-9]+)?$/ }
function pairable(i, j,   dt, dtp, dsoc, lo, hi) {
  dt = wall[i] - wall[j]; if (dt < 0) dt = -dt; if (dt > 14400) return 0
  dtp = t0[i] - t0[j]; if (dtp < 0) dtp = -dtp; if (dtp > 25) return 0
  dsoc = soc0[i] - soc0[j]; if (dsoc < 0) dsoc = -dsoc; if (dsoc > 25) return 0
  if (tr[i] >= 0 && tr[j] >= 0) { lo = tr[i] < tr[j] ? tr[i] : tr[j]; hi = tr[i] < tr[j] ? tr[j] : tr[i]; if (hi > 1 && hi > 2 * lo) return 0 }
  return 1
}
$1 == "win" && $2 == xid {
  if (NF != 20) { malformed++; next }
  if ($6 != "kept") { notkept[$6]++; next }
  if (!(numok($3) && numok($8) && numok($9) && numok($10) && numok($11) && numok($12) && numok($13) && numok($16) && numok($18) && numok($20)) || $8 + 0 <= 1 || $8 + 0 > 30000) { malformed++; next }
  if (($4 == "B" || $4 == "b") && $19 != "ok") { malformed++; next }
  i = $3 + 0; ph[i] = $4; mw[i] = $8 + 0; wall[i] = $20 + 0; t0[i] = $13 + 0; soc0[i] = $11 + 0; tr[i] = $16 + 0
  ccd[i] = $9 - $10; socd[i] = $11 - $12; spell[i] = $18 + 0; have[i] = 1; if (i > maxi) maxi = i
  if (spell[i] > 0 && wall[i] - spell[i] > night) night = wall[i] - spell[i]
  if (oldest == "" || wall[i] < oldest) oldest = wall[i]
}
END {
  n = 0; s = 0; mixed = 0; worst = -9
  for (i = 0; i <= maxi; i++) if (have[i]) { cc += ccd[i]; sd_ += socd[i]; kept++ }
  if (mode == "aa") {
    # V66 test36: an A/A is read with the A/B/A estimator, every odd window as a B against the
    # mean of its two neighbours. Each pair used to be "the later window against the earlier
    # one", so the drift of a night read as a difference between two identical arms: one owner
    # night went 50, 63, 63, 69, 70 mW window by window, +25 % and +10 % on the first two pairs.
    # A steady drift cancels here, as it does in the A/B/A this A/A vouches for, and a bias tied
    # to the window position (what would bias a B) still shows.
    for (i = 1; i <= maxi; i += 2) {
      if (!have[i]) continue
      r = 0; c = 0
      if (have[i - 1]) { if (pairable(i, i - 1)) { r += mw[i - 1]; c++ } else mixed++ }
      if (have[i + 1]) { if (pairable(i, i + 1)) { r += mw[i + 1]; c++ } else mixed++ }
      if (!c) continue
      r /= c; d = (mw[i] - r) / r; n++; dd[n] = d; s += d
    }
  } else {
    A = (mode == "sel") ? "A" : "a"; B = (mode == "sel") ? "B" : "b"
    for (i = 0; i <= maxi; i++) {
      if (!have[i] || ph[i] != B) continue
      r = 0; c = 0
      if (have[i - 1] && ph[i - 1] == A) { if (pairable(i, i - 1)) { r += mw[i - 1]; c++ } else mixed++ }
      if (have[i + 1] && ph[i + 1] == A) { if (pairable(i, i + 1)) { r += mw[i + 1]; c++ } else mixed++ }
      if (!c) continue
      r /= c; d = (mw[i] - r) / r; n++; dd[n] = d; s += d; if (d > worst) worst = d
    }
  }
  mean = n ? s / n : 0; v = 0
  for (k = 1; k <= n; k++) v += (dd[k] - mean) ^ 2
  sd = (n > 1) ? sqrt(v / (n - 1)) : 0
  t = (sd > 0) ? mean / (sd / sqrt(n)) : 0
  # The charge counter against the SOC, as two separate measures - never a correction factor.
  socc = "unknown"
  if (cf > 0 && kept > 0) {
    if (sd_ < soc_min) socc = "unresolvable"
    else { ratio = (cc / cf * 100) / sd_; socc = (ratio < 1 - tol || ratio > 1 + tol) ? "inconsistent" : "consistent" }
  }
  q = "valid"; qwhy = "-"
  if (malformed > 0) { q = "invalid"; qwhy = "readback_unavailable" }
  else if (n == 0) { q = "unknown"; qwhy = "insufficient_window_coverage" }
  else if (socc == "inconsistent") { q = "limited"; qwhy = "meter_inconsistent" }
  else if (socc == "unknown") { q = "limited"; qwhy = "meter_unknown" }
  else if (mixed > 0) { q = "limited"; qwhy = "mixed_context" }
  else if (oldest != "" && now - oldest > stale_s) { q = "limited"; qwhy = "stale_evidence" }
  # Verdicts: harm before sample size, sample size before benefit.
  if (mode == "aa") {
    if (n < aa_min) { v_ = "inconclusive"; w_ = (mixed ? "mixed_context" : "insufficient_window_coverage") }
    else if ((mean >= aa_bias || mean <= -aa_bias) && (t >= aa_t || t <= -aa_t)) { v_ = "failed"; w_ = "field_AA_failed" }
    else { v_ = "passed"; w_ = "no_systematic_difference" }
  } else {
    need = (mode == "sel") ? sel_min : hold_min
    if (n >= 1 && worst >= 2 * dearer) { v_ = "rejected"; w_ = "early_dearer" }
    else if (n >= 2 && mean >= dearer) { v_ = "rejected"; w_ = "dearer" }
    else if (n < need) { v_ = "inconclusive"; w_ = (mixed ? "mixed_context" : "too_few_pairs") }
    else if (mode == "hold") {
      if (mean <= -min_gain && worst < 0) v_ = (q == "valid") ? "passed" : "inconclusive"
      else if (mean >= 0) v_ = "failed"
      else v_ = "inconclusive"
      w_ = (v_ == "passed") ? "replicated" : (v_ == "failed" ? "holdout_failed" : (q == "valid" ? "within_noise" : qwhy))
    }
    else if (mean <= -min_gain && -t >= t_min) { if (q == "valid") { v_ = "eligible_for_holdout"; w_ = "cheaper_significant" } else { v_ = "inconclusive"; w_ = qwhy } }
    else if (t >= t_min) { v_ = "rejected"; w_ = "dearer_significant" }
    else { v_ = "inconclusive"; w_ = "within_noise" }
  }
  printf "res|%s|%s|%d|%.4f|%.4f|%.2f|%s|%s|%s|%d|%d|%d|%d\n", v_, w_, n, mean, sd, t, q, qwhy, socc, mixed, malformed, kept, night
}'
_judge() {  # mode exp
  awk -F'|' -v mode="$1" -v xid="$2" -v cf="$(_battery_full)" -v now="$(_now)" \
    -v aa_min="${XP_aa_min_pairs:-3}" -v aa_bias="${XP_aa_max_bias:-0.03}" -v aa_t="${XP_aa_t:-2.5}" \
    -v sel_min="${XP_aba_min_pairs:-3}" -v hold_min="${XP_holdout_min_pairs:-2}" -v min_gain="${XP_min_gain:-0.03}" \
    -v t_min="${XP_t_min:-2.5}" -v dearer="${XP_dearer:-0.15}" -v soc_min="${XP_soc_min_points:-3}" \
    -v tol="${XP_meter_ratio_tol:-0.35}" -v stale_s="$(( ${XP_stale_days:-7} * 86400 ))" "$EVAL_X" "$WIN" 2>/dev/null
}

# ---- Safety Gate ------------------------------------------------------------------------------
# Independent of the Planner: it re-reads every input itself and denies on anything unknown.
GATE_WHY=''
_deny() { case ",$GATE_WHY," in *",$1,"*) : ;; *) GATE_WHY="${GATE_WHY:+$GATE_WHY,}$1" ;; esac; }
_gate() {  # action: start_aa | start_aba | continue_holdout | promote | rollback | canary
  GATE_WHY=''
  # V66 test31: the first reason is the primary one (x_primary_reason); the order runs from
  # what overrides everything to what follows from something earlier.
  [ -e "$SAFE" ] && _deny safe_mode
  case "$(_ev journal)" in ok|empty) : ;; *) _deny journal_damaged ;; esac
  _xpolicy || _deny policy_invalid
  [ "$(_ev policy)" = ok ] || _deny evaluator_policy_invalid
  [ "$(_ev trust)" = trusted ] || _deny evaluator_untrusted
  [ "$(_ev identity_complete)" = 1 ] || _deny incomplete_identity
  [ "$(_pp bus_kind)" = unprobed ] && _deny capability_probe_pending
  case "$GEN_OK:$GEN_WHY" in 1:*|0:capability_probe_pending) : ;; 0:owner_build_*) _deny "$GEN_WHY" ;; *) _deny generation_unknown ;; esac
  [ -r "$LAB" ] || _deny no_lab
  case "$(_lab_state)" in ''|off|free) _deny lab_off ;; esac
  _c="$(_lab_champ)"; case "$_c" in [0-2]) : ;; *) _deny champion_unknown ;; esac
  # The owner: reachable, of the version that reads back, idle, holding no foreign value.
  case "$OWNER" in *'|rp_pending='*) : ;; *) _deny owner_unreachable ;; esac
  # V66 test31: write capability is checked per action. A field A/A of the free champion writes
  # nothing (the owner accepts it on a probed stack without a usable voter and measures its
  # champion windows); everything with a challenger, an adoption or a capped champion needs a
  # probed bus with an active voter. Not probed yet is said above. A voter seen yielded to
  # another writer is an owner conflict for every action (it confounds A/A windows too); an
  # unknown count is not_exposed, not a conflict.
  BUS_OK=1
  if [ "$(_pp bus_kind)" != unprobed ]; then
    case "$(_pp bus_kind)" in bus_dcvs|devfreq) : ;; *) BUS_OK=0 ;; esac
    case "$(_pp bus_yielded)" in 0) : ;; ''|*[!0-9]*) BUS_OK=0 ;; *) _deny owner_conflict ;; esac
    case "$(_pp bus_active)" in ''|*[!0-9]*|0) BUS_OK=0 ;; esac
    case "$1" in
      start_aa) [ "$BUS_OK" = 1 ] || [ "$_c" = 0 ] || _deny not_exposed ;;
      *) [ "$BUS_OK" = 1 ] || _deny not_exposed ;;
    esac
  fi
  # A critical thermal state (the governor's own thermal cap) blocks new runs; the owner also
  # refuses windows under it. An unreadable state leaves that to the owner, and says so.
  [ "$(sed -n 's/^thermal=//p' "$GSTATE" 2>/dev/null | head -n 1)" = 1 ] && _deny thermal_critical
  case "$1" in
    start_aa|start_aba|continue_holdout)
      [ "$(_ow active)" = 0 ] || _deny owner_busy
      case "$(_get exp_state)" in aa_running|experiment_A|experiment_B|holdout_running|restoring) _deny experiment_running ;; esac
      [ "$(_get restore_state)" = failed ] && _deny restore_failed
      [ "$(_get restore_state)" = unverified ] && _deny restore_unverified
      _k=aa; [ "$1" = start_aba ] && _k=aba; [ "$1" = continue_holdout ] && _k=holdout
      # test33: a run that never got a window (no beg line of its own) does not use the day's
      # budget - field: an A/A starved all night by the records, stopped in the morning, then
      # refused "daily_budget" for 24 h. Starts written before test33 carry no id and count.
      # Evolution plan E14: the day's budget is spent by a run that FINISHED (its plan done, or
      # stopped for harm), not by one a reboot or the user cut short - the owner's last A/A was
      # stopped after one pair and the next one was refused for a day. Starts that got a window
      # still have a hard cap of their own (daily_starts, 6 unless the policy says otherwise).
      # test38: an A/A that ended inconclusive (too few comparable pairs - the owner's field runs
      # ended "mixed_context, 2 of 3 pairs") leaves the day open for another try; daily_starts
      # still caps the number of runs.
      _n="$(awk -F'|' -v k="$_k" -v now="$(_now)" -v S="$X/starts" '
        BEGIN { while ((getline l < S) > 0) { split(l, f, " "); if (f[3] != "") st[f[3]] = f[2] } }
        $1 == "hist" && $4 == k && ($3 in st) && now - st[$3] < 86400 && (($9 == "plan_done" && !(k == "aa" && $5 == "inconclusive")) || $5 == "rejected") { n++ }
        END { print n + 0 }' "$X/history" 2>/dev/null)"
      [ "${_n:-0}" -lt "${XP_daily_budget:-1}" ] || _deny daily_budget
      _ns="$(awk -v now="$(_now)" -v W="$WIN" '
        BEGIN { while ((getline l < W) > 0) { split(l, f, "|"); if (f[1] == "beg") used[f[2]] = 1 } }
        now - $2 < 86400 && ($3 == "" || ($3 in used)) { n++ }
        END { print n + 0 }' "$X/starts" 2>/dev/null)"
      [ "${_ns:-0}" -lt "${XP_daily_starts:-6}" ] || _deny daily_start_cap ;;
  esac
  case "$1" in
    # V66 test31: a reason that only compares against an earlier result (its generation, age,
    # champion) is checked once that result exists; before it, the missing result is the one
    # reason (the gate stays closed either way - nothing is allowed by leaving one out).
    start_aba)
      if [ "$(_get aa_state)" != passed ]; then _deny field_AA_missing
      else
        [ "$(_get aa_gen)" = "$GEN" ] || _deny generation_mismatch
        _ats="$(_get aa_ts | tr -cd '0-9')"; _age=$(( $(_now) - ${_ats:-0} )); [ "$_age" -le $(( ${XP_aa_max_age_days:-14} * 86400 )) ] || _deny stale_evidence
      fi
      case "$_c" in 0|1) : ;; *) _deny no_next_step ;; esac ;;
    continue_holdout)
      [ "$(_get aa_state)" = passed ] && [ "$(_get aa_gen)" = "$GEN" ] || _deny field_AA_missing
      if [ "$(_get sel_state)" != eligible_for_holdout ]; then _deny holdout_not_ready
      else
        [ "$(_get sel_gen)" = "$GEN" ] || _deny generation_mismatch
        [ "$(_get restore_state)" = proven ] || _deny restore_unproven
        [ "$(_get sel_champ)" = "$_c" ] || _deny champion_changed
      fi ;;
    promote)
      [ "$(_get aa_state)" = passed ] && [ "$(_get aa_gen)" = "$GEN" ] || _deny field_AA_missing
      if [ "$(_get holdout_state)" != passed ]; then _deny holdout_missing
      else
        [ "$(_get sel_gen)" = "$GEN" ] || _deny generation_mismatch
        [ "$(_get restore_state)" = proven ] || _deny restore_unproven
        [ "$(_get sel_champ)" = "$_c" ] || _deny champion_changed
      fi
      [ "$(_ow active)" = 0 ] || _deny owner_busy ;;
    rollback)
      if [ "$(_get promo_state)" != promoted ]; then _deny no_promotion
      else
        [ "$(_get promo_gen)" = "$GEN" ] || _deny generation_mismatch
        [ "$(_get promo_arm)" = "$_c" ] || _deny champion_changed
      fi
      [ "$(_ow active)" = 0 ] || _deny owner_busy ;;
    canary)
      # Stage 5 is locked in this build: its prerequisites are field evidence (several manual
      # A/B/A runs validated by a holdout, each with a restore proof, on this generation) and
      # an executor for it, which this build does not contain. Host fixtures cannot open it.
      _v="$(grep -c "|status=field_validated|gen=$GEN|" "$REG" 2>/dev/null)"
      [ "${_v:-0}" -ge 3 ] || _deny canary_prerequisites_missing
      _deny canary_not_in_this_build ;;
    start_aa|export) : ;;
    *) _deny unknown_action ;;
  esac
  [ -z "$GATE_WHY" ]
}

# ---- Executor: one request line, the owner does the rest -----------------------------------
_exp_id() {
  _r="$(od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -cd '0-9a-f')"
  [ "${#_r}" -ge 16 ] || _r="$(printf '%s%s' "$(_now)" "$$" | _sha | cut -c1-16)"
  printf '%s' "$_r" | cut -c1-16
}
_write_pin() {  # exp kind plan arm champ [until idx0]
  _iss="$(_now)"; _unt="${6:-$(( _iss + ${XP_ttl_h:-36} * 3600 ))}"
  mkdir -p "$(dirname "$PIN")" 2>/dev/null
  printf 'evo1|exp=%s|knob=%s|kind=%s|plan=%s|arm=%s|champ=%s|issued=%s|until=%s%s\n' "$1" "$KNOB" "$2" "$3" "$4" "$5" "$_iss" "$_unt" "${7:+|idx0=$7}" 2>/dev/null > "$PIN.t" \
    && chmod 600 "$PIN.t" 2>/dev/null && mv -f "$PIN.t" "$PIN"
}
_pull_pin() { [ -e "$PIN" ] && mv -f "$PIN" "$PIN.stopped" 2>/dev/null; rm -f "$PIN.stopped" 2>/dev/null; _poke; }
# Waits briefly for the owner to answer a poke (the governor ticks every few seconds). Bounded:
# at most ASB_EXEC_WAIT_S seconds, then the outcome says "pending" - never assumed.
_await() {  # grep pattern in owner output
  _w=0; _max="${ASB_EXEC_WAIT_S:-12}"
  while [ "$_w" -lt "$_max" ]; do
    grep -q "$1" "$OWNER_OUT" 2>/dev/null && return 0
    sleep 1; _w=$((_w + 1))
  done
  grep -q "$1" "$OWNER_OUT" 2>/dev/null
}

_start() {  # kind(aa|aba|holdout) plan arm champ
  _ensure_x || { echo 'result=error'; echo 'reason=exp_dir_unwritable'; return 6; }
  _e="$(_exp_id)"
  _txn "$_e" "$1" begin || { echo 'result=error'; echo 'reason=exp_dir_unwritable'; return 6; }
  _crash begin
  _note proposal "$(_contract "$_e" "$1" "$2" "$3" "$4")" | grep -q '^result=recorded$' \
    || { rm -f "$X/txn"; echo 'result=blocked'; echo 'reason=journal_unwritable'; return 5; }
  _txn "$_e" "$1" proposal; _crash proposal
  _note gate "exp=$_e;decision=allow;gen=$GEN" >/dev/null
  if ! _write_pin "$_e" run "$2" "$3" "$4"; then
    # Proposed but never requested: the abort is a new journal entry, never "accepted".
    rm -f "$PIN.t" 2>/dev/null; _note abort "exp=$_e;why=request_unwritable" >/dev/null; rm -f "$X/txn"
    echo 'result=error'; echo 'reason=request_unwritable'; return 6
  fi
  _txn "$_e" "$1" pin; _crash pin
  # Windows of earlier runs stay (each line names its run); bounded.
  [ -s "$WIN" ] && tail -n 500 "$WIN" > "$WIN.t" 2>/dev/null && mv -f "$WIN.t" "$WIN"
  printf '%s %s %s\n' "$1" "$(_now)" "$_e" >> "$X/starts"
  _set exp_id "$_e" exp_kind "$1" exp_plan "$2" exp_arm "$3" exp_champ "$4" exp_gen "$GEN" exp_genp "$GENP" exp_started "$(_now)" exp_resumes 0 \
       exp_state "$( [ "$1" = aa ] && echo aa_running || ([ "$1" = holdout ] && echo holdout_running || echo experiment_A))" \
       restore_state none last_reason requested halt_reason ""
  case "$1" in aa) _set aa_state running aa_exp "$_e" ;; holdout) _set holdout_state running holdout_exp "$_e" ;; aba) _set sel_state running sel_exp "$_e" sel_arm "$3" sel_champ "$4" sel_gen "$GEN" holdout_state missing ;; esac
  _crash state
  rm -f "$X/txn"
  _poke
  if _await "^acc|$_e|"; then _note apply "exp=$_e;owner=accepted" >/dev/null; echo 'result=accepted'
  elif _r="$(grep -m1 "^ref|$_e|" "$OWNER_OUT" 2>/dev/null)"; then echo 'result=refused'; echo "reason=$(printf '%s' "$_r" | cut -d'|' -f3)"
  else echo 'result=pending'; echo 'reason=owner_not_answered_yet'; fi
  echo "exp=$_e"
}

# Ends whatever runs and waits for the owner's own account of the release and restore.
_halt() {  # reason
  _e="$(_get exp_id)"
  _pull_pin
  _set exp_state restoring last_reason "$1" restore_state pending halt_reason "$1"
  _note stop "exp=$_e;why=$1" >/dev/null
}

# ---- sync: the owner's account into state and journal --------------------------------------
# New owner lines of one experiment into its windows file, journaled once each.
_import() {  # exp
  if [ -r "$OWNER_OUT" ]; then
    grep -E "^(acc|beg|ab|win|rel|done|rp|ref)[|]$1[|]" "$OWNER_OUT" 2>/dev/null | while IFS= read -r _l; do
      grep -qxF "$_l" "$WIN" 2>/dev/null && continue
      printf '%s\n' "$_l" >> "$WIN"
      _k="$(printf '%s' "$_l" | cut -d'|' -f1)"
      case "$_k" in
        win) _note window "$(printf '%s' "$_l" | awk -F'|' '{ printf "exp=%s;idx=%s;phase=%s;arm=%s;res=%s;dur=%s;mw=%s;ab=%s", $2, $3, $4, $5, $6, $7, $8, $19 }')" >/dev/null ;;
        ab) _note readback "$(printf '%s' "$_l" | awk -F'|' '{ printf "exp=%s;idx=%s;pct=%s;cap_now=%s;owned=%s;yielded=%s;result=%s", $2, $3, $4, $5, $6, $7, $8 }')" >/dev/null ;;
        rp) _note restore "$(printf '%s' "$_l" | awk -F'|' '{ printf "exp=%s;applied=%s;cap_now=%s;owned=%s;yielded=%s;result=%s", $2, $3, $4, $5, $6, $7 }')" >/dev/null ;;
        rel) _note rollback "$(printf '%s' "$_l" | awk -F'|' '{ printf "exp=%s;release=%s", $2, $3 }')" >/dev/null ;;
        ref) _note abort "$(printf '%s' "$_l" | awk -F'|' '{ printf "exp=%s;refused=%s", $2, $3 }')" >/dev/null ;;
      esac
    done
  fi
}
_sync() {
  _e="$(_get exp_id)"; _s="$(_get exp_state)"
  [ -n "$_e" ] || return 0
  case "$_s" in aa_running|experiment_A|experiment_B|holdout_running|restoring) : ;; *) return 0 ;; esac
  _ensure_x
  _import "$_e"
  # Guards that end a running request at once.
  if [ "$_s" != restoring ] && [ -e "$PIN" ]; then
    _g=''
    [ -e "$SAFE" ] && _g=safe_mode
    case "$(_ev journal)" in ok|empty) : ;; *) _g=journal_damaged ;; esac
    [ "$(_ev trust)" = trusted ] || _g=evaluator_untrusted
    [ "$(_ev identity_complete)" = 1 ] || _g=incomplete_identity
    [ "$(_get exp_gen)" = "$GEN" ] || _g=generation_mismatch
    [ -n "$_g" ] && { _halt "$_g"; _s=restoring; _import "$_e"; }
  fi
  _ref="$(grep -m1 "^ref|$_e|" "$WIN" 2>/dev/null | cut -d'|' -f3)"
  _rel="$(grep -m1 "^rel|$_e|" "$WIN" 2>/dev/null | cut -d'|' -f3)"
  _rp="$(grep -m1 "^rp|$_e|" "$WIN" 2>/dev/null | cut -d'|' -f7)"
  _beg="$(grep -c "^beg|$_e|" "$WIN" 2>/dev/null)"
  # A release this side asked for keeps its own reason (the owner only saw the request go).
  [ "$_rel" = pin_removed ] && [ -n "$(_get halt_reason)" ] && _rel="$(_get halt_reason)"
  if [ -n "$_ref" ] && [ -z "$_rel" ]; then
    # Refused by the owner. A request it never ran needs no restore; one it ran and a new
    # governor refused as stale was interrupted (a restart): its proof is the owner's state.
    rm -f "$PIN" 2>/dev/null
    if [ "${_beg:-0}" -gt 0 ]; then _rel="interrupted:$_ref"; else
      _set exp_state blocked last_reason "$_ref" restore_state not_needed
      _finish_kind refused "$_ref"; return 0
    fi
  fi
  if [ -z "$_rel" ] && [ "$_s" != restoring ] && [ ! -e "$PIN" ] && [ ! -r "$OWNER_OUT" ]; then _rel=interrupted_by_reboot; fi
  if [ -z "$_rel" ] && [ "$_s" != restoring ]; then
    # Still running: the phase is the owner's current window.
    _ph="$(_ow phase)"
    case "$_ph" in B) _set exp_state experiment_B ;; A) [ "$(_get exp_kind)" = aa ] && _set exp_state aa_running || _set exp_state experiment_A ;;
      a|b) _set exp_state holdout_running ;; esac
    return 0
  fi
  # Released: the restore proof, from the owner's read-back line or, after a restart or
  # reboot, from the owner's own state holding no experiment and no cap of it.
  if [ "$_rp" = ok ]; then _set restore_state proven restore_src owner_readback
  elif [ "$_rp" = failed ]; then _set restore_state failed restore_src owner_readback exp_state restore_failed last_reason restore_failed
    _note verdict "exp=$_e;verdict=restore_failed" >/dev/null; return 0
  elif [ "$_rel" != interrupted_by_reboot ] && case "$_rel" in interrupted:*) true ;; *) false ;; esac && _open_challenger "$_e"; then
    # The governor stopped inside a challenger window without a reboot: its cap may still be on
    # the bus nodes, and a new governor would read it as the value before ASB. Not proven.
    _set restore_state unverified restore_src crash_in_challenger_window exp_state held last_reason restore_unverified
    _note verdict "exp=$_e;verdict=restore_unverified;why=crash_in_challenger_window;advice=reboot" >/dev/null; return 0
  elif [ -n "$OWNER" ] && [ "$(_ow active)" = 0 ] && [ "$(_ow rp_pending)" = 0 ] && [ "$(_ow exp)" = - ] && \
       { [ "$_rel" = interrupted_by_reboot ] || [ "${_REBOOT:-0}" = 1 ] || case "$_rel" in interrupted:*) true ;; *) false ;; esac; }; then
    # After a restart or a reboot the owner that ran it is gone; the new one holds no
    # experiment (its own statement), so no challenger of this run is in force. Bus caps it
    # holds now are the lab's own knobs, not this run's.
    _set restore_state proven restore_src owner_state_after_restart
  elif [ -n "$OWNER" ] && ! _owner_runs "$_e" && ! _chal_applied "$_e"; then
    # V66 test34 (field: OnePlus 15R, A/A of the free champion, Smart lab switched off): the
    # owner released the run and no challenger value of it was ever written (an A/A, or a run
    # released before its first challenger write; the owner's own beg/ab lines say so). There
    # is nothing to restore - an honest outcome of its own, never a restore proof. Before this,
    # such a run waited for a read-back that cannot come and stayed "restoring" for good.
    _set restore_state not_required restore_src no_challenger_applied
  elif [ -n "$OWNER" ] && ! _owner_runs "$_e" && ! _owner_owes "$_e"; then
    # A challenger of this run was applied, the owner released it and owes it no read-back
    # (a restarted owner): its rp line will never come. The owner's own state decides: holding
    # no cap and no yielded voter, the bus holds nothing of ASB (already free - still not a
    # proof that the owner restored); anything held is unverified, as after a crash.
    if [ "$(_ow owned)" = 0 ] && [ "$(_ow cap_now)" = 0 ] && [ "$(_ow yielded)" = 0 ]; then
      _set restore_state already_free restore_src owner_holds_no_cap
    else
      _set restore_state unverified restore_src owner_holds_cap exp_state held last_reason restore_unverified
      _note verdict "exp=$_e;verdict=restore_unverified;why=owner_holds_cap;advice=reboot" >/dev/null; return 0
    fi
  else
    # The owner still runs this request, still owes its read-back, or cannot be read: pending.
    _set exp_state restoring restore_state pending last_reason "${_rel:-$(_get last_reason)}"; return 0
  fi
  # A stop the owner never answered with a release keeps the reason this side asked for.
  _finish_kind released "${_rel:-$(_get halt_reason | grep . || echo requested)}"
}

# The owner's statement about one run: still running it, or still owing its restore read-back.
_owner_runs() { [ "$(_ow active)" = 1 ] && [ "$(_ow exp)" = "$1" ]; }
_owner_owes() { [ "$(_ow rp_pending)" = 1 ] && [ "$(_ow done)" = "$1" ]; }
# A challenger value of this run reached the bus: the owner began a challenger window (beg with
# phase B/b) or read a challenger write back (ab). An A/A has neither.
_chal_applied() { grep -Eq "^(ab[|]$1[|]|beg[|]$1[|][0-9]+[|][Bb][|])" "$WIN" 2>/dev/null; }

# A challenger window was opened and never closed (no window line for it after its start).
_open_challenger() {  # exp
  awk -F'|' -v x="$1" '$2 == x && $1 == "beg" { open = ($4 == "B" || $4 == "b"); idx = $3 } $2 == x && $1 == "win" && $3 == idx { open = 0 } END { exit !open }' "$WIN" 2>/dev/null
}

# A run is over and its restore is proven: its verdict, receipt and registry entry.
_finish_kind() {  # how why
  _e="$(_get exp_id)"; _k="$(_get exp_kind)"
  if [ "$1" = refused ]; then
    case "$_k" in aa) _set aa_state missing aa_reason "$2" ;; aba) _set sel_state inconclusive sel_reason "$2" ;; holdout) _set holdout_state missing holdout_reason "$2" ;; esac
    _note verdict "exp=$_e;kind=$_k;verdict=refused;why=$2" >/dev/null; return 0
  fi
  case "$2" in plan_done) _full=1 ;; *) _full=0 ;; esac
  _mode=aa; [ "$_k" = aba ] && _mode=sel; [ "$_k" = holdout ] && _mode=hold
  _r="$(_judge "$_mode" "$_e")"
  _v="$(printf '%s' "$_r" | cut -d'|' -f2)"; _w="$(printf '%s' "$_r" | cut -d'|' -f3)"
  case "$2" in early_dearer) _v=rejected; _w=early_dearer ;; readback_mismatch) _v=inconclusive; _w=readback_unavailable ;; esac
  # A run cut short is never judged as complete: what it measured is kept, its verdict is not
  # better than inconclusive (a harm verdict stands).
  if [ "$_full" = 0 ] && [ "$_v" != rejected ]; then
    case "$2" in early_dearer|readback_mismatch) : ;; *) _v=inconclusive; _w="$(printf '%s' "$2" | cut -d: -f1)" ;; esac
  fi
  _n="$(printf '%s' "$_r" | cut -d'|' -f4)"; _m="$(printf '%s' "$_r" | cut -d'|' -f5)"; _t="$(printf '%s' "$_r" | cut -d'|' -f7)"
  _q="$(printf '%s' "$_r" | cut -d'|' -f8)"; _soc="$(printf '%s' "$_r" | cut -d'|' -f10)"; _night="$(printf '%s' "$_r" | cut -d'|' -f14)"
  _final="$_v"
  case "$_k" in
    aa) _set aa_state "$_v" aa_reason "$_w" aa_pairs "$_n" aa_mean "$_m" aa_t "$_t" aa_gen "$(_get exp_gen)" aa_genp "$(_get exp_genp)" aa_ts "$(_now)" aa_quality "$_q"
        [ "$_v" = passed ] && _final=ready_for_manual_aba
        [ "$_v" = failed ] && _final=aa_failed
        [ "$_v" = inconclusive ] && _final=aa_required ;;
    aba) _set sel_state "$_v" sel_reason "$_w" sel_pairs "$_n" sel_mean "$_m" sel_t "$_t" sel_quality "$_q"
        [ "$_v" = rejected ] && printf 'strat|v=%s|status=rejected|gen=%s|knob=%s|ctx=%s|arm=%s|exp=%s|why=%s|ts=%s\n' "$XSCHEMA" "$(_get exp_gen)" "$KNOB" "$CTX" "$(_get exp_arm)" "$_e" "$_w" "$(_now)" >> "$REG" ;;
    holdout) _set holdout_state "$_v" holdout_reason "$_w" holdout_pairs "$_n" holdout_mean "$_m" holdout_quality "$_q"
        if [ "$_v" = passed ] && [ "$(_get sel_state)" = eligible_for_holdout ]; then
          _final=field_validated
          printf 'strat|v=%s|status=field_validated|gen=%s|knob=%s|ctx=%s|arm=%s|exp=%s|sel=%s|ts=%s\n' "$XSCHEMA" "$(_get exp_gen)" "$KNOB" "$CTX" "$(_get exp_arm)" "$_e" "$(_get sel_exp)" "$(_now)" >> "$REG"
        fi
        [ "$_v" = failed ] && { _final=rejected; printf 'strat|v=%s|status=rejected|gen=%s|knob=%s|ctx=%s|arm=%s|exp=%s|why=holdout_failed|ts=%s\n' "$XSCHEMA" "$(_get exp_gen)" "$KNOB" "$CTX" "$(_get exp_arm)" "$_e" "$(_now)" >> "$REG"; } ;;
  esac
  [ "$_full" = 0 ] && [ "$_final" != rejected ] && _final=rolled_back
  _set exp_state "$_final" last_reason "$_w" last_release "$2"
  # Decision Receipt: what was decided, on which rules, engine, generation and evidence.
  _note verdict "exp=$_e;kind=$_k;verdict=$_v;why=$_w;pairs=$_n;mean=$_m;t=$_t;quality=$_q;soc=$_soc;night_s=$_night;release=$2;restore=$(_get restore_state);xpolicy=$XP_HASH;xengine=$XENGINE;gen=$(_get exp_gen)" >/dev/null
  printf 'hist|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' "$(_now)" "$_e" "$_k" "$_v" "$_w" "$_n" "$_m" "$2" "$(_get restore_state)" >> "$X/history"
  tail -n 60 "$X/history" > "$X/history.t" 2>/dev/null && mv -f "$X/history.t" "$X/history"
}

# V67-test14: how long the autopilot waits before it starts the accuracy check again, in seconds.
# It was asked for every two hours until one passed, and a run holds the screen-off windows for
# up to 36 h: on a phone that seldom rests 20 minutes off the charger the check never passed and
# never stopped either - two field phones gave every screen-off stretch to it for two weeks,
# and the Smart records and the lab's own trial got none. Now each run that ended without a pass
# makes the next automatic one wait longer: 6 h, a day, three days, then a week (runs older than
# 14 days are forgotten, a pass clears it; a run a reboot or the user cut short is not counted -
# 32 field reports show such runs, and they say nothing about the phone). The button on the page
# is not held by this.
_auto_wait() {
  [ -s "$X/history" ] || { echo 0; return 0; }
  awk -F'|' -v now="$(_now)" '
    $1 == "hist" && $4 == "aa" && $2 ~ /^[0-9]+$/ {
      if ($9 == "user_stop" || $9 ~ /^interrupted/) next      # a reboot or a stop says nothing about the phone
      if ($5 == "passed" || now - $2 > 1209600 || $2 > now) n = 0; else { n++; last = $2 } }
    END { w = (n == 0) ? 0 : (n == 1) ? 21600 : (n == 2) ? 86400 : (n == 3) ? 259200 : 604800
          r = (n > 0) ? last + w - now : 0; print (r > 0) ? r : 0 }' "$X/history" 2>/dev/null || echo 0
}
# Evolution plan E14: an A/A a reboot cut short goes on where it stopped instead of being judged
# "inconclusive" on the windows it had - it changes nothing (the champion against itself), so
# continuing it is safe. The same run (same id, same deadline), from its next window, only when
# the governor answers, is idle and is on the run's own generation. A run with a challenger is
# never resumed: its restore proof comes first. V66 test65 (field: 3-5 reboots a day, mostly
# updates, and a hot phone right after boot): an A/A of the free champion writes nothing to the
# bus, so it has no resume cap and no thermal refusal - the owner itself opens no window while
# hot. Any other A/A keeps both. A run the owner ended for good before the reboot is not resumed.
_resumable() {
  [ "$(_get exp_kind)" = aa ] && [ "$(_get exp_state)" = aa_running ] || return 1
  [ ! -e "$SAFE" ] && [ "$GEN_OK" = 1 ] && [ "$(_get exp_gen)" = "$GEN" ] || return 1
  [ "${XP_OK:-0}" = 1 ] || return 1
  grep -q "^rel[|]$(_get exp_id)[|]" "$WIN" 2>/dev/null && return 1
  _free=0; [ "$(_get exp_champ)" = 0 ] && [ "$(_get exp_arm)" = 0 ] && _free=1
  [ "$_free" = 0 ] && [ "$(_get exp_resumes | tr -cd '0-9')" -ge 3 ] 2>/dev/null && return 1
  _st="$(_get exp_started | tr -cd '0-9')"; [ -n "$_st" ] || return 1
  [ $(( _st + ${XP_ttl_h:-36} * 3600 - $(_now) )) -gt 2400 ] || return 1
  [ -n "$OWNER" ] && [ "$(_ow active)" = 0 ] && [ "$(_ow exp)" = - ] || return 1
  [ "$_free" = 0 ] && [ "$(sed -n 's/^thermal=//p' "$GSTATE" 2>/dev/null | head -n 1)" = 1 ] && return 1
  return 0
}
_resume() {
  _e="$(_get exp_id)"; _r=$(( $(_get exp_resumes | tr -cd '0-9' | grep . || echo 0) + 1 ))
  _st="$(_get exp_started | tr -cd '0-9')"
  _i0="$(awk -F'|' -v x="$_e" '$1 == "win" && $2 == x && $6 == "kept" && $3 + 1 > m { m = $3 + 1 } END { print m + 0 }' "$WIN" 2>/dev/null)"
  if ! _write_pin "$_e" run "$(_get exp_plan)" "$(_get exp_arm)" "$(_get exp_champ)" $(( _st + ${XP_ttl_h:-36} * 3600 )) "$_i0"; then
    rm -f "$OWNER_OUT" 2>/dev/null; _note recover "exp=$_e;why=reboot" >/dev/null; _sync; return 0
  fi
  _set exp_resumes "$_r" last_reason resumed_after_reboot
  _note recover "exp=$_e;why=reboot;resumed=$_r;idx0=$_i0" >/dev/null
  _poke
}

# The candidate contract, declarative: what is changed, by whom, how it is read back, restored and
# judged, and what excludes a window. Journaled with every proposal; shown on the page.
_contract() {  # exp kind plan arm champ
  # changes = settings the run may change; system_writes = bus writes it may make (an A/A of the
  # champion changes nothing and writes nothing beyond what the champion already does).
  _chg=1; [ "$2" = aa ] && _chg=0
  printf 'exp=%s;kind=%s;schema=%s;xpolicy=%s;xengine=%s;gen=%s;id=%s;stack=%s;knob=%s;ctx=%s;champ=%s;arm=%s;changes='"$_chg"';system_writes='"$_chg"';owner=smart_lab;iface=evo_pin+evo_check;readback=ab:cap_now==arm_pct,owned>0,yielded==0;restore=champion;restore_verify=rp:cap_now==applied,owned==0_if_free;plan=%s;holdout=%s;window=1200-2400s_screen_off;metrics=cc_mw,soc,temp,traffic,busy;harm=owner:+30%%_once_or_+15%%_twice,eval:dearer_0.15;excl=short,climate,busy,traffic,no_charge_counter,out_of_range,not_applied,readback_mismatch;ttl_h=%s' \
    "$1" "$2" "$XSCHEMA" "$XP_HASH" "$XENGINE" "$GEN" "$(_ev identity)" "$(_pp stack_gen)" "$KNOB" "$CTX" "$5" "$4" "$3" "${XP_holdout_plan:-ababa}" "${XP_ttl_h:-36}"
}

# ---- Planner: one candidate, explained; never applied ----------------------------------------
_propose() {
  _c="$(_lab_champ)"
  case "$_c" in
    0|1) printf 'cand|%s|champ=%s|chal=%s|ctx=%s|mechanism=bus_cap_screen_off|cost_windows=%s|risk=low|stop=owner_early_dearer,readback_mismatch,user_stop,expiry\n' \
           "$KNOB" "$_c" "$((_c + 1))" "$CTX" "$(printf '%s%s' "${XP_aba_plan:-ABABABA}" "${XP_holdout_plan:-ababa}" | wc -c | tr -d ' ')" ;;
    2) printf 'cand|-|champ=2|reason=no_next_step\n' ;;
    *) printf 'cand|-|reason=champion_unknown\n' ;;
  esac
  # Every other knob is shadow-only: the Evaluator re-checks the lab's own trials of it.
  for k in radio wake_lift membus_on app1 app2 app3 krilikd_fair; do printf 'shadow|%s|reason=no_owner_readback_review\n' "$k"; done
  # Priority is evidence quality and risk, never the biggest preliminary percentage.
  echo 'priority|membus_off|evidence_first|screen_off_only|owner_reads_back'
}

# ---- output -----------------------------------------------------------------------------------
_controls() {
  for a in start_aa start_aba continue_holdout promote rollback canary; do
    if _gate "$a"; then echo "ctl|$a|1|-"; else echo "ctl|$a|0|$GATE_WHY"; fi
  done
  case "$(_get exp_state)" in aa_running|experiment_A|experiment_B|holdout_running|restoring) echo 'ctl|stop|1|-' ;; *) echo 'ctl|stop|0|no_experiment' ;; esac
  echo 'ctl|export|1|-'
}
_debt() {
  echo "debt|field_aa|$( [ "$(_get aa_state)" = passed ] && [ "$(_get aa_gen)" = "$GEN" ] && echo 1 || echo 0)|1"
  _lp="$(_live_pairs aa)"
  echo "debt|aa_pairs|${_lp:-$(_get aa_pairs | grep -E '^[0-9]+$' || echo 0)}|${XP_aa_min_pairs:-3}"
  echo "debt|aba_pairs|$(_get sel_pairs | grep -E '^[0-9]+$' || echo 0)|${XP_aba_min_pairs:-3}"
  echo "debt|holdout_pairs|$(_get holdout_pairs | grep -E '^[0-9]+$' || echo 0)|${XP_holdout_min_pairs:-2}"
  echo "debt|restore|$( [ "$(_get restore_state)" = proven ] && echo 1 || echo 0)|1"
  _ns="$(_judge aa "$(_get aa_exp)" | cut -d'|' -f14)"
  echo "debt|night_window_min|$(( ${_ns:-0} / 60 ))|${XP_night_min:-180}"
}
# V66 test49: a running experiment's own progress, from the owner's window lines. A field A/A
# ran all night (04.12, OnePlus 15) with 3 of 6 windows measured, and the page said "0 of 3
# pairs": the pair count is written only when a run ends. Counting what is in WIN changes no
# verdict - the judge still decides at the end.
_progress() {
  _pe="$(_get exp_id)"
  [ -n "$_pe" ] || return 0
  case "$(_get exp_state)" in aa_running|experiment_A|experiment_B|holdout_running|restoring) : ;; *) return 0 ;; esac
  _pp_plan="$(_get exp_plan)"
  awk -F'|' -v x="$_pe" -v n="${#_pp_plan}" '
    $1 == "acc" && $2 == x { st = $8 }
    $1 == "win" && $2 == x {
      w++; last = $6; lts = $20; ldur = $7
      if ($6 == "kept") { k++; if ($4 == "A" || $4 == "a") ka++; else kb++ }
      else if ($6 == "short") sh++
      else { rj++; r[$6]++ }
    }
    END {
      rs = ""; for (q in r) rs = rs (rs == "" ? "" : ",") q ":" r[q]
      pr = (ka < kb ? ka : kb); if (kb == 0) pr = int(ka / 2)
      printf "x_prog_n=%d\nx_prog_kept=%d\nx_prog_short=%d\nx_prog_rejected=%d\nx_prog_reasons=%s\nx_prog_pairs=%d\nx_prog_last=%s\nx_prog_last_ts=%s\nx_prog_started=%s\nx_prog_last_dur=%s\n",
        n, k, sh, rj, (rs == "" ? "-" : rs), pr, (last == "" ? "-" : last), (lts == "" ? "-" : lts), (st == "" ? "-" : st), (ldur == "" ? "-" : ldur)
    }' "$WIN" 2>/dev/null
}
_live_pairs() {  # kind: live pairs of the running experiment of this kind, else nothing
  [ "$(_get exp_kind)" = "$1" ] || return 0
  _progress | sed -n 's/^x_prog_pairs=//p'
}
_display_state() {
  # The state the page shows: a hold or block outranks the stored workflow state.
  _s="$(_get exp_state)"
  [ -e "$SAFE" ] && { echo safe_mode; return; }
  case "$(_ev journal)" in ok|empty) : ;; *) echo journal_damaged; return ;; esac
  [ "$(_ev trust)" = trusted ] || { echo evaluator_untrusted; return; }
  [ "$(_get restore_state)" = failed ] && { echo restore_failed; return; }
  [ "$(_get restore_state)" = unverified ] && { echo held; return; }
  # Waiting for a restore the owner cannot confirm (unreachable): said as such, never shown as a
  # run that measures.
  [ "$_s" = restoring ] && [ -z "$OWNER" ] && { echo restore_unconfirmed; return; }
  # D12: a passed A/A of another generation is no ground for a comparison: the page offered
  # "comparison possible" while start_aba stayed closed on generation_mismatch.
  [ "$_s" = ready_for_manual_aba ] && [ "$(_get aa_gen)" != "$GEN" ] && _s=aa_required
  case "$_s" in
    ''|none|blocked|aa_required|aa_failed)
      if _gate start_aa; then [ "$_s" = aa_failed ] && echo aa_failed || echo aa_required
      else case "$GATE_WHY" in *owner_conflict*) echo owner_conflict ;; capability_probe_pending*) echo capability_pending ;; *) [ "$_s" = aa_failed ] && echo aa_failed || echo blocked ;; esac; fi ;;
    *) echo "$_s" ;;
  esac
}
# V66 test31: the reason contract. The page and asbdiag read structured codes, never prose:
# x_primary_reason is the one reason that explains the state, x_reasons the further unmet
# prerequisites of the next step (evidence debt stays on its own debt| lines). A blocked state
# always carries a primary reason.
_reasons() {  # display state
  _pr=''; _rs=''
  case "$1" in
    safe_mode|journal_damaged|evaluator_untrusted|restore_failed|held) _pr="$1" ;;
    restore_unconfirmed) _pr=owner_unreachable; _rs="$(_get last_reason)"; [ -n "$_rs" ] || _rs=- ;;
    blocked|capability_pending|owner_conflict) _gate start_aa; _pr="${GATE_WHY%%,*}"; _rs="${GATE_WHY#"$_pr"}"; _rs="${_rs#,}"; [ -n "$_pr" ] || _pr=unknown ;;
    aa_required) _pr=field_aa_required; _gate start_aba; _rs="$GATE_WHY"
      # D12: an A/A that passed on an earlier generation: say which part of the key moved.
      if [ "$(_get aa_state)" = passed ] && [ -n "$(_get aa_gen)" ] && [ "$(_get aa_gen)" != "$GEN" ]; then
        _pr=generation_mismatch; _rs="$(_gen_changed "$(_get aa_genp)" | sed 's/[^,]*/gen_changed_&/g')"
      fi ;;
    aa_failed) _pr=field_aa_failed ;;
    ready_for_manual_aba) _pr=-; _gate start_aba || _rs="$GATE_WHY" ;;
    *) _pr="$(_get last_reason)"; [ -n "$_pr" ] || _pr=- ;;
  esac
  echo "x_primary_reason=$_pr"
  echo "x_reasons=${_rs:--}"
}
XENGINE="$( [ -r "$0" ] && _sha < "$0" | cut -c1-12 || echo none)"
_status() {
  _t0="$(_ms)"
  _xpolicy; _tA="$(_ms)"; _evaluator; _tB="$(_ms)"; _owner; _tC="$(_ms)"; _passport; _tD="$(_ms)"; _gen
  # The sync imports the owner's account and may finish a run: a mutation, so it runs only
  # under the Executor lock; while an action holds it this read stays read-only and says so.
  if _xlock status notrap; then _sync; _xunlock; SYNC=done; else SYNC=skipped_busy; fi
  _tE="$(_ms)"
  _owner
  # The Evaluator read the A/A and holdout state before this sync; the current values replace them.
  printf '%s\n' "$EVOUT" | sed -e "s/^field_aa=.*/field_aa=$(_get aa_state | grep . || echo missing)/" \
    -e "s/^holdout=.*/holdout=$(_get holdout_state | grep . || echo missing)/"
  echo "x_version=1"
  echo "x_schema=$XSCHEMA"
  echo "x_policy=$([ "$XP_OK" = 1 ] && echo ok || echo invalid)"
  echo "x_policy_hash=$XP_HASH"
  echo "x_engine_hash=$XENGINE"
  echo "x_mode=manual_aba"
  _dst="$(_display_state)"
  echo "x_state=$_dst"
  _rsn="$(_reasons "$_dst")"
  printf '%s\n' "$_rsn"
  # x_reason: the primary reason while blocked, the last run's reason otherwise.
  case "$_dst" in blocked|capability_pending|owner_conflict|safe_mode|journal_damaged|evaluator_untrusted) echo "x_reason=$(printf '%s\n' "$_rsn" | sed -n 's/^x_primary_reason=//p')" ;;
    *) echo "x_reason=$(_get last_reason)" ;; esac
  # One snapshot: every line of this output comes from the same read; the lab summary's age
  # says how fresh the bus/capability part of it is.
  echo "x_snapshot_ts=$(_now)"
  _lm="$(stat -c %Y "$LAB" 2>/dev/null | tr -cd '0-9')"
  echo "x_lab_age_s=$( [ -n "$_lm" ] && echo $(( $(_now) - _lm )) || echo unknown)"
  for k in exp_id exp_kind exp_plan exp_arm exp_champ aa_state aa_reason aa_pairs aa_mean aa_t aa_quality sel_state sel_reason sel_pairs sel_mean sel_t sel_quality sel_arm holdout_state holdout_reason holdout_pairs holdout_mean holdout_exp restore_state restore_src promo_state promo_arm promo_exp last_release; do
    echo "x_$k=$(_get "$k")"; done
  _progress
  echo "x_knob=$KNOB"
  echo "x_context=$CTX"
  echo "x_champion=$(_lab_champ)"
  echo "x_gen=$GEN"
  echo "x_gen_complete=$GEN_OK"
  [ -n "$(_get aa_gen)" ] && [ "$(_get aa_gen)" != "$GEN" ] && echo "x_gen_changed=$(_gen_changed "$(_get aa_genp)")"
  echo "x_owner=$([ -n "$OWNER" ] && echo reachable || echo unreachable)"
  [ -n "$OWNER" ] && echo "x_owner_phase=$(_ow phase)" && echo "x_owner_window=$(_ow window)" && echo "x_owner_cap_now=$(_ow cap_now)"
  echo "x_canary=locked"
  # V67-test14: with the autopilot on and no passed check, when it will try by itself again.
  if [ -e "$D/auto" ] && ! { [ "$(_get aa_state)" = passed ] && [ "$(_get aa_gen)" = "$GEN" ]; }; then echo "x_auto_wait_s=$(_auto_wait)"; fi
  echo "x_passport_stack=$(_pp stack_gen)"
  echo "x_passport_cap=$(_pp cap_gen)"
  echo "x_bus_kind=$(_pp bus_kind)"
  echo "x_thermal=$(sed -n 's/^thermal=//p' "$GSTATE" 2>/dev/null | head -n 1 | grep -E '^[01]$' || echo owner_enforced)"
  # The recorder's own cost: what the reads of this page cost. It runs only on screen-on reads,
  # outside the screen-off windows it measures; a costly read is still named.
  awk -F'|' '$1 == "led" && $3 ~ /^[0-9]+$/ { n++; s += $3 } END { a = n ? s / n : 0; print "x_recorder=" ((a > 4000) ? "recorder_overhead_limited" : (n ? "ok" : "unknown")) }' "$LEDGER" 2>/dev/null || echo 'x_recorder=unknown'
  # The default champion: what the owner runs now, as a registry line of its own.
  printf 'strat|v=%s|status=default|gen=%s|knob=%s|ctx=%s|arm=%s|exp=-|ts=%s|scope=this_generation\n' "$XSCHEMA" "$GEN" "$KNOB" "$CTX" "$(_lab_champ)" "$(_now)"
  _c="$(_lab_champ)"; case "$_c" in 0|1) echo "contract|$(_contract proposed aba "${XP_aba_plan:-ABABABA}" "$((_c + 1))" "$_c")" ;; esac
  _controls
  _debt
  _propose
  # The current run's windows, newest last; the owner's lines verbatim (numbers only).
  grep -E '^(win|ab|rp|rel|ref)[|]' "$WIN" 2>/dev/null | tail -n 30 | sed 's/^/x/'
  tail -n 12 "$X/history" 2>/dev/null
  grep '^strat|' "$REG" 2>/dev/null | tail -n 12 | awk -F'|' -v g="$GEN" '{ s = ($4 == "gen=" g) ? "this_generation" : "revalidate"; print $0 "|scope=" s }'
  echo "x_sync=$SYNC"
  # Where a read's time goes (V66 test31): evaluator, owner query, passport, sync, the rest.
  _tF="$(_ms)"
  echo "x_timing=eval:$((_tB - _tA)),owner:$((_tC - _tB)),passport:$((_tD - _tC)),sync:$((_tE - _tD)),gates:$((_tF - _tE)),total:$((_tF - _t0))"
  # Overhead ledger: what this read cost.
  _dt=$(( $(_ms) - _t0 )); [ "$_dt" -ge 0 ] || _dt=0
  printf 'led|status|%s|%s\n' "$_dt" "$( [ -s "$D/journal" ] && wc -c < "$D/journal" | tr -d ' ' || echo 0)" >> "$LEDGER" 2>/dev/null
  tail -n 50 "$LEDGER" > "$LEDGER.t" 2>/dev/null && mv -f "$LEDGER.t" "$LEDGER"
  awk -F'|' '$1 == "led" && $3 ~ /^[0-9]+$/ { n++; s += $3; if ($3 > m) m = $3 } END { printf "x_overhead=reads:%d,avg_ms:%d,max_ms:%d\n", n, n ? s / n : 0, m }' "$LEDGER" 2>/dev/null
}

_action_prelude() { _xpolicy; _evaluator; _owner; _passport; _gen; _sync; _owner; }

# ---- read-only snapshots: single-flight and a short bounded cache (V66 test31) ----------------
# Parallel reads of the same state (the page, asbdiag, export) share ONE real read: the first
# computes while the others wait (bounded) and then take its result. A snapshot is reused only
# while it is younger than ASB_EXEC_SNAP_TTL_MS (3 s) AND nothing it depends on changed
# (Executor state, journal, lab summary, request line, owner account, Safe mode, registry,
# windows, constitution, governor state, manifest, the owner's own status line); every action
# drops it. Each output says fresh|shared|cached, its id and its age.
SNAP="$D/.snap"; RL="$D/.rlock"
_vkey() { { for _vf in "$ST" "$D/journal" "$LAB" "$PIN" "$OWNER_OUT" "$SAFE" "$REG" "$WIN" "$XPOL" "$GSTATE" "${ASB_EVO_MANIFEST:-$MODDIR/release-manifest.json}"; do
    stat -c '%y.%s' "$_vf" 2>/dev/null || echo -; done; "$ASB_BIN" evo-status 2>/dev/null | grep -m1 '^evo|active='; } | _sha | cut -c1-16; }
_snap_valid() {  # prints the snapshot if usable
  [ -s "$SNAP" ] || return 1
  # cut, not a parameter pattern: mksh reads a bare pipe sign in one as an alternative.
  _sh="$(head -n 1 "$SNAP")"; _sts="$(printf '%s' "$_sh" | cut -d'|' -f2)"; _skey="$(printf '%s' "$_sh" | cut -d'|' -f4)"
  case "$_sh" in snap'|'*) : ;; *) return 1 ;; esac
  case "$_sts" in ''|*[!0-9]*) return 1 ;; esac
  _age=$(( $(_ms) - _sts )); [ "$_age" -ge 0 ] && [ "$_age" -lt "${ASB_EXEC_SNAP_TTL_MS:-3000}" ] || return 1
  [ "$_skey" = "$(_vkey)" ] || return 1
  SNAP_AGE="$_age"; SNAP_ID="$(printf '%s' "$_sh" | cut -d'|' -f3)"
  return 0
}
_snap_drop() { rm -f "$SNAP" 2>/dev/null; }
_status_shared() {
  mkdir -p "$D" 2>/dev/null
  if _snap_valid; then tail -n +2 "$SNAP"; echo 'x_snapshot=cached'; echo "x_snapshot_id=$SNAP_ID"; echo "x_snapshot_age_ms=$SNAP_AGE"; return 0; fi
  if ! mkdir "$RL" 2>/dev/null; then
    _rp=''; [ -r "$RL/owner" ] && read -r _rp _rs < "$RL/owner" 2>/dev/null
    # A lock with no owner line yet is a reader between its mkdir and that line, not a dead one:
    # removed, it let two readers both build the snapshot. It is dead only once it is 10 s old.
    _rm="$(stat -c %Y "$RL" 2>/dev/null)"
    if { [ -n "$_rp" ] && [ -d "/proc/$_rp" ] && [ "$(_starttime "$_rp")" = "$_rs" ]; } ||
       { [ -z "$_rp" ] && [ -n "$_rm" ] && [ $(( $(date +%s) - _rm )) -lt 10 ]; }; then
      _w=0; while [ -d "$RL" ] && [ "$_w" -lt "${ASB_EXEC_SNAP_WAIT:-40}" ]; do sleep 0.25; _w=$((_w + 1)); done
      if _snap_valid; then tail -n +2 "$SNAP"; echo 'x_snapshot=shared'; echo "x_snapshot_id=$SNAP_ID"; echo "x_snapshot_age_ms=$SNAP_AGE"; return 0; fi
    else rm -rf "$RL" 2>/dev/null; fi
    mkdir "$RL" 2>/dev/null || { _status; echo 'x_snapshot=fresh'; echo "x_snapshot_id=-"; echo 'x_snapshot_age_ms=0'; return 0; }
  fi
  printf '%s %s\n' "$$" "$(_starttime $$)" > "$RL/owner" 2>/dev/null
  _sid="$(printf '%s%s' "$(_ms)" "$$" | _sha | cut -c1-12)"
  _st0="$(_ms)"
  # Test hook only: a slow read, so parallel readers meet it (ASB_EXEC_SLOW_READ_S).
  [ -n "${ASB_EXEC_SLOW_READ_S:-}" ] && sleep "$ASB_EXEC_SLOW_READ_S"
  _status > "$SNAP.$$" 2>/dev/null
  # The key is taken after the read: a sync inside it may have changed the state it covers.
  { printf 'snap|%s|%s|%s\n' "$_st0" "$_sid" "$(_vkey)"; cat "$SNAP.$$"; } > "$SNAP.$$.t" && mv -f "$SNAP.$$.t" "$SNAP"
  cat "$SNAP.$$"; rm -f "$SNAP.$$"
  echo 'x_snapshot=fresh'; echo "x_snapshot_id=$_sid"; echo 'x_snapshot_age_ms=0'
  rm -f "$RL/owner"; rmdir "$RL" 2>/dev/null
}

case "${1:-status}" in
  status) _status_shared ;;
  passport) MODDIR="$MODDIR" ASB_EVO_LAB="$LAB" sh "$PASSPORT" show ;;
  propose) _xpolicy; _propose ;;
  gate) _action_prelude; if _gate "${2:-}"; then echo "gate|${2:-}|allow|-"; else echo "gate|${2:-}|deny|$GATE_WHY"; exit 1; fi ;;
  start-aa)
    _xlock start_aa || _busy; _snap_drop
    _action_prelude
    _gate start_aa || { _note gate "decision=deny;action=start_aa;why=$GATE_WHY" >/dev/null; echo 'result=blocked'; echo "reason=$GATE_WHY"; exit 1; }
    _c="$(_lab_champ)"; _start aa "${XP_aa_plan:-AAAAAAAA}" "$_c" "$_c" ;;
  auto-aa)
    # D12: with the autopilot on, the accuracy check (the champion against itself: nothing on
    # the phone changes) starts by itself once after boot when this generation has none - the
    # owner's engine stood still from 10.12 on, waiting for a tap after each new build. The
    # Safety Gate decides as for the button; the comparison itself still waits for the user.
    [ -e "$D/auto" ] || { echo 'result=skipped'; echo 'reason=not_autopilot'; exit 0; }
    _xlock start_aa || _busy; _snap_drop
    _action_prelude
    [ "$(_get aa_state)" = passed ] && [ "$(_get aa_gen)" = "$GEN" ] && { echo 'result=skipped'; echo 'reason=aa_current'; exit 0; }
    _aw="$(_auto_wait)"; case "$_aw" in ''|*[!0-9]*) _aw=0 ;; esac
    [ "$_aw" -gt 0 ] && { echo 'result=skipped'; echo 'reason=auto_backoff'; echo "retry_in_s=$_aw"; exit 0; }
    _gate start_aa || { echo 'result=blocked'; echo "reason=$GATE_WHY"; exit 1; }
    _note gate "decision=allow;action=start_aa;why=autopilot" >/dev/null
    _c="$(_lab_champ)"; _start aa "${XP_aa_plan:-AAAAAAAA}" "$_c" "$_c" ;;
  start-aba)
    [ "${2:-}" = confirm ] || { echo 'result=blocked'; echo 'reason=confirmation_required'; exit 1; }
    _xlock start_aba || _busy; _snap_drop
    _action_prelude
    _gate start_aba || { _note gate "decision=deny;action=start_aba;why=$GATE_WHY" >/dev/null; echo 'result=blocked'; echo "reason=$GATE_WHY"; exit 1; }
    _c="$(_lab_champ)"; _start aba "${XP_aba_plan:-ABABABA}" "$((_c + 1))" "$_c" ;;
  continue-holdout)
    [ "${2:-}" = confirm ] || { echo 'result=blocked'; echo 'reason=confirmation_required'; exit 1; }
    _xlock continue_holdout || _busy; _snap_drop
    _action_prelude
    _gate continue_holdout || { echo 'result=blocked'; echo "reason=$GATE_WHY"; exit 1; }
    _start holdout "${XP_holdout_plan:-ababa}" "$(_get sel_arm)" "$(_get sel_champ)" ;;
  stop)
    _xlock stop || _busy; _snap_drop
    _action_prelude
    case "$(_get exp_state)" in aa_running|experiment_A|experiment_B|holdout_running|restoring) : ;; *) echo 'result=nothing_running'; exit 0 ;; esac
    # Idempotent: a run already released waits for its restore; a second stop asks nothing new
    # and journals nothing again.
    [ "$(_get exp_state)" = restoring ] || _halt user_stop
    _e="$(_get exp_id)"
    if _await "^rp|$_e|"; then _sync; _owner; echo "result=$(_get restore_state | sed 's/^proven$/restored/')"
    else echo 'result=restoring'; echo 'reason=owner_restore_pending'; fi ;;
  promote)
    _xlock promote || _busy; _snap_drop
    _action_prelude
    [ -n "${2:-}" ] && [ "$2" = "$(_get holdout_exp)" ] || { echo 'result=blocked'; echo 'reason=confirmation_required'; exit 1; }
    _gate promote || { echo 'result=blocked'; echo "reason=$GATE_WHY"; exit 1; }
    _e="$(_exp_id)"; _a="$(_get sel_arm)"; _c="$(_lab_champ)"
    _note promote "exp=$_e;validated_by=$2;knob=$KNOB;from=$_c;to=$_a;gen=$GEN" | grep -q '^result=recorded$' || { echo 'result=blocked'; echo 'reason=journal_unwritable'; exit 5; }
    _write_pin "$_e" adopt - "$_a" "$_c"; _poke
    if _await "^adopt|$_e|"; then
      rm -f "$PIN" 2>/dev/null
      _set promo_state promoted promo_arm "$_a" promo_prev "$_c" promo_gen "$GEN" promo_exp "$_e" exp_state field_validated
      printf 'strat|v=%s|status=champion|gen=%s|knob=%s|ctx=%s|arm=%s|exp=%s|prev=%s|ts=%s\n' "$XSCHEMA" "$GEN" "$KNOB" "$CTX" "$_a" "$_e" "$_c" "$(_now)" >> "$REG"
      _note adopt "exp=$_e;owner=adopted;arm=$_a" >/dev/null; echo 'result=promoted'
    else _r="$(grep -m1 "^ref|$_e|" "$OWNER_OUT" 2>/dev/null | cut -d'|' -f3)"; rm -f "$PIN" 2>/dev/null; echo "result=$([ -n "$_r" ] && echo refused || echo pending)"; echo "reason=${_r:-owner_not_answered_yet}"; fi ;;
  rollback)
    _xlock rollback || _busy; _snap_drop
    _action_prelude
    [ -n "${2:-}" ] && [ "$2" = "$(_get promo_exp)" ] || { echo 'result=blocked'; echo 'reason=confirmation_required'; exit 1; }
    _gate rollback || { echo 'result=blocked'; echo "reason=$GATE_WHY"; exit 1; }
    _e="$(_exp_id)"; _p="$(_get promo_prev)"; _c="$(_lab_champ)"
    _note rollback "exp=$_e;knob=$KNOB;from=$_c;to=$_p;gen=$GEN" >/dev/null
    _write_pin "$_e" adopt - "$_p" "$_c"; _poke
    if _await "^adopt|$_e|"; then rm -f "$PIN" 2>/dev/null; _set promo_state rolled_back exp_state rolled_back last_reason user_rollback
      printf 'strat|v=%s|status=rolled_back|gen=%s|knob=%s|ctx=%s|arm=%s|exp=%s|ts=%s\n' "$XSCHEMA" "$GEN" "$KNOB" "$CTX" "$_c" "$_e" "$(_now)" >> "$REG"; echo 'result=rolled_back'
    else rm -f "$PIN" 2>/dev/null; echo 'result=pending'; echo 'reason=owner_not_answered_yet'; fi ;;
  canary-optin)
    _action_prelude
    _gate canary; echo 'result=blocked'; echo "reason=$GATE_WHY"; exit 1 ;;
  recover)
    # From the boot waiter: a request from before this boot is gone (tmpfs) or stale; an A/A
    # that was in progress goes on (E14), any other run is recorded as interrupted.
    _xlock recover || _busy; _snap_drop
    _xpolicy; _evaluator; _owner; _passport; _gen
    rm -f "$PIN" "$PIN.t" 2>/dev/null
    case "$(_get exp_state)" in aa_running|experiment_A|experiment_B|holdout_running|restoring)
      _e="$(_get exp_id)"; _REBOOT=1
      # V66 test65: the old governor's account (on /data now) comes in first, so windows kept
      # before the reboot count; this boot's owner starts its own. Its stop at shutdown (or no
      # end at all) is not this run's end: kept, renamed, never read as one.
      if [ -s "$OWNER_OUT" ]; then _import "$_e"; true > "$OWNER_OUT"; fi
      case "$(grep -m1 "^rel|$_e|" "$WIN" 2>/dev/null | cut -d'|' -f3)" in ''|governor_stop)
        [ -s "$WIN" ] && awk -F'|' -v x="$_e" 'BEGIN { OFS = "|" } $2 == x && ($1 == "rel" || $1 == "ref" || $1 == "rp" || $1 == "done") { $1 = "was_" $1 } { print }' "$WIN" > "$WIN.t" 2>/dev/null \
          && mv -f "$WIN.t" "$WIN" ;; esac
      if _resumable; then _resume
      elif [ "${2:-}" != final ] && [ ! -e "$SAFE" ] && [ "$(_get exp_kind)" = aa ] && [ "$(_get exp_state)" = aa_running ] && { [ "$GEN_OK" != 1 ] || [ -z "$OWNER" ]; }; then
        # Right after boot the lab, its bus probe or the governor may not be up yet: the boot
        # waiter asks again (the run stays as it is, the account stays readable); "final" decides.
        echo 'reason=owner_not_ready'
      else rm -f "$OWNER_OUT" 2>/dev/null; _note recover "exp=$_e;why=reboot" >/dev/null; _sync; fi ;; esac
    echo "result=$(_get exp_state)" ;;
  export)
    # Sanitized: states, reasons, receipts, debt, generations and history - no package names,
    # no identifiers, no app content.
    _status | grep -E '^(version|identity|identity_complete|trust|trust_reason|journal|journal_bad|journal_entries|policy|policy_hash|engine_hash|field_aa|holdout|record|x_[a-z_]+)=|^(ev|audit|ctl|debt|cand|shadow|priority|hist|strat|contract|xwin|xab|xrp|xrel|xref)[|]' ;;
  devpacket)
    # Stage 6, the sanitized developer packet: the evidence a human needs to judge a change in
    # the normal diff/test/PR loop. It proposes nothing to itself and changes nothing.
    # V66 test31: built in private temporary files inside the Executor's own directory (made
    # here if it is missing), printed only once complete, removed on success, failure or a
    # signal. A missing or unwritable directory is one error with a non-zero exit - never a
    # string of grep errors around a packet that looks valid.
    _ensure_x || { echo 'result=error'; echo 'reason=exp_dir_unwritable'; exit 4; }
    for _f in "$X"/.dp.*; do [ -e "$_f" ] || continue; _p="${_f##*.}"; case "$_p" in *[!0-9]*|'') continue ;; esac; [ -d "/proc/$_p" ] || rm -f "$_f" "$_f.out"; done
    DPF="$X/.dp.$$"; DPO="$X/.dp.$$.out"
    trap 'rm -f "$DPF" "$DPO"' EXIT; trap 'rm -f "$DPF" "$DPO"; exit 130' INT TERM HUP
    ( umask 077; _status > "$DPF" ) 2>/dev/null && [ -s "$DPF" ] || { echo 'result=error'; echo 'reason=packet_unwritable'; exit 4; }
    {
    echo 'packet_version=2'
    if [ -s "$X/history" ]; then echo 'packet_state=history'; else echo 'packet_state=no_experiment'; fi
    grep -E '^(identity|identity_complete|x_gen|x_gen_complete|x_state|x_primary_reason|x_snapshot_ts|x_lab_age_s|x_passport_stack|x_passport_cap|x_bus_kind|x_policy_hash|x_engine_hash|engine_hash|policy_hash)=' "$DPF"
    awk -F'|' '$1 == "hist" { n++; k[$4 ":" $5]++; if ($5 == "rejected") r++; if ($9 == "user_stop" || $9 ~ /^interrupted/) rb++; if ($5 == "inconclusive") inc[$6]++; if ($4 == "aa" && $5 == "failed") aaf++; if ($4 == "holdout") { h++; if ($5 == "passed") hp++ } }
      END { printf "metric|runs=%d|rejected=%d|rollbacks=%d|aa_failed=%d|holdouts=%d|holdout_passed=%d\n", n, r, rb, aaf, h, hp; for (x in inc) printf "metric|inconclusive_reason=%s|n=%d\n", x, inc[x] }' "$X/history" 2>/dev/null
    awk -F'|' '$1 == "strat" && $3 == "status=champion" { c++ } $1 == "strat" && $3 == "status=rolled_back" { rb++ } END { printf "metric|promotions=%d|later_rolled_back=%d\n", c, rb }' "$REG" 2>/dev/null
    awk -F'|' '$1 == "win" { n++; if ($6 == "kept") k++ } END { printf "metric|cost_windows=%d|kept_windows=%d\n", n, k }' "$WIN" 2>/dev/null
    grep -E '^(x_overhead)=' "$DPF"
    grep -E '^(hist|strat)[|]' "$DPF"
    # Proposals are suggestions for a human, not evidence that any experiment ran.
    echo 'proposal|regression=add the window lines of this packet as a fixture of tests/asb_smart.sh t_evolution_executor_runtime'
    echo 'proposal|rollback=asb_evolution_exec.sh rollback <promotion exp> (the owner adopts the previous arm)'
    } > "$DPO" 2>/dev/null || { echo 'result=error'; echo 'reason=packet_unwritable'; exit 4; }
    cat "$DPO"
    rm -f "$DPF" "$DPO" ;;
  *) echo 'usage: asb_evolution_exec.sh status|propose|gate <action>|start-aa|auto-aa|start-aba confirm|continue-holdout confirm|stop|promote <exp>|rollback <exp>|canary-optin|export|devpacket|recover|passport' >&2; exit 2 ;;
esac
