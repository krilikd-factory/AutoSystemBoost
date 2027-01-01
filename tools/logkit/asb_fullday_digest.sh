#!/system/bin/sh
#
# asb_fullday_digest.sh - machine-readable digest of a session capture, for the WebUI report.
#
# The full-day recorder writes a rich but long report aimed at a developer reading a text
# file. The WebUI "Log report" sheet needs the same facts in a form it can render and
# explain in plain words, and it needs them fast: no dumpsys, no batterystats, only awk
# over files the recorder already wrote. This script is that projection.
#
# Output: TAB-separated lines, one fact per line:
#   meta     elapsed_min=<n>  target_h=<n>  running=0|1  started=<YYYY-MM-DD HH:MM>  profile=<name>
#   meta2    model=<m>  device=<codename>  soc=<soc>  rom=<build>  mod=<build>  install=<16 hex|->   (fix213, C4)
#   kpinorm  id=<figure> n=<n> lo=<x> med=<x> hi=<x>   usual range for the model (U5, from config/asb_model_norms.tsv)
#   capture  dir=<absolute capture path>             (report.json export target, fix225)
#   cover    on_min=<n>  off_min=<n>  on_pct=<n>
#   drain    pctph=<x.x>  total_drop=<n>  hours=<x.x>  ma=<n>
#            segments=<n>  latest_drop=<n>  latest_hours=<x.x>  latest_pctph=<x.x>
#            total_drop is the SUM over separate off-charger windows, not one battery
#            cycle; the latest_* fields describe only the last such window (fix338).
#   night    dur_min=<n>  drop=<n>  pctph=<x.x>  awake=<n>
#   nightd   ma=<n>  radio_mib=<x.x>  cpu_t=<n>  skin_t=<n>  wake_pk=<n>
#   idlemax  awake=<n>  phase=<name>  dur_min=<n>
#   offawk   awake=<n>  min=<n>       (time-weighted over all screen-off phases)
#   jank     pct=<x.x>  jps=<x.x>  frames=<n>
#   japp     pkg=<package>  frames=<n>  pct=<x.x>      (up to 4 rows, most frames first)
#   jwake    wakes=<n>  pct=<x.x>  ord=<x.x>  frames=<n>  top=<pkg>  top_pct=<x.x>   (fix220)
#            [sysui_pct=<x.x> sysui_share=<n> rest_pct=<x.x> rest_frames=<n>]   SystemUI and everything else
#   jphase   phase=<name>  intv=<n>  frames=<n>  pct=<x.x>  jps=<x.xx>               (fix220)
#   jstate   state=<name>  intv=<n>  frames=<n>  pct=<x.x>  jps=<x.xx>               (fix220)
#            jphase and jstate also carry act_frames= act_pct= act_jps= (intervals of 20 frames/s or
#            more) and still_frames= still_pct= (the near-still ones) when the trace is there
#   jactive  intv=<n> frames=<n> pct=<x.x> jps=<x.xx>  (ordinary >=20 FPS intervals only)
#   hz       mode=<60|90|120|..>  share=<n>  ma=<n>    (one row per refresh rate)
#   idleq    min=<n> drop=<x> pieces=<n> longest_min=<n> cc_s=<n> cc_mah=<x>     (idle pieces of 30+ min)
#   ccsum    all_s= all_mah= all_pts= use_s= use_mah= media_s= media_mah= idle_s= idle_mah=   (counter rows)
#   cccheck  ok=<0|1> mah_per_pt=<x> nominal=<x> pts=<n> note=<why>              (second pass)
#   sleepb   off_s=<n> ok=<n> sleep_s=<n|-> awake_s=<n|-> chg_s=<n>              (screen off, on battery)
#   asbcost  cpu_msh=<n>  writes_h=<n>  wakes_h=<n>  [basis=delta  win_s=<n> win_cpu_ms=<n> win_on_s=<n>]
#   capcheck total=<n> ok=<n> vendor=<n> other=<n>  (cap_verify observations)
#   wifileave releases=<n> returned=<n> failed=<n> recovered=<n>
#   gauge    factor=<x.xx>  windows=<n>  mult=<x.x>    (current_now vs SOC, fix220)
#   audio    spk_min=<n>  pctph=<x.x>  ma=<n>
#   charge   types=<Fast(17) N/A(197)>
#   smart    watching=<n>  testing=<n>  helped=<n>  nothelped=<n>  ctxlearn=<n>
#   smartlive state=<adapting|active|manual|disabled|unknown> profile=<name>
#            feedback=<native status> coverage=<start_latest|...>
#            accepted_delta=<n|unknown> ... (native log-feedback counters, fix321)
#   mwake    n=<n>  nights=<n|unknown>  per_night=<x.x>  typical_s=<n>
#   cfg      key=<setting>  value=<v>                  (the settings the advice can point at)
#   zygisk   state=<verdict> coverage=<start_latest|...> ..._delta=<n|unknown>  (fix275)
#   zygov    coverage=<start_latest|...> ..._delta=<n|unknown>  (governor-side actions)
#   wl       pkg=<package>  sec=<n>            (up to 5 rows, worst first)
#   wl       none=1                            (nothing recorded)
#   wlive    tag=<cleaned tag>  pct=<n>  min=<n>  pkg=<package|''>  kind=<k>  n=<screen-off samples>   (up to 3 rows)
#   wlivenone samples=<n> [unread=<u>]   (no holder qualified; unread = unreadable dumps, a tenth or more)
#   wlt      tag=<wakelock tag>  n=<count>      (top 5 partial holders by occurrence, n>=3)
#   wla      tag=<alarm source>  n=<count>      (top 4 alarm/wakeup sources, n>=2)
#   sradio   mib=<x.x>                          (idle/sleep mobile traffic, screen off)
#   kwk      tag=<kernel wakelock>  min=<n>      (up to 3 rows, holders on the charger)
#   wkh      src=<kernel wake source>  held_s=<n>  pct_off=<n>  stretches=<n>  cls=<modem|bt|wifi|alarm|other>
#            (up to 4 rows, longest first: time active over the screen-off stretches of
#             30+ min on battery, from wake_kernel_delta.tsv)
#   prof     name=<profile>  on_min=<n>  off_min=<n>  on_pctph=<x.x>  off_pctph=<x.x>
#   scr      on_pctph=<x.x>  off_pctph=<x.x>  on_min=<n>  off_min=<n>
#   phase    name=<p>  min=<n>  drop=<signed n>  pctph=<x.x>  [ma=<n>]   (up to 10 rows, longest first; ma by the charge counter)
#   chg      min=<n>  gain=<n>  sess=<n>
#   chgh     min=<n> full_min=<n> run_min=<n> peak_c=<x.x|-> hot_min=<n|-> cycles=<n|-> limit=<0|1|->   (charge_trace)
#   ltpo     n=<n>  min=<n>  basis=<capture|lifetime>  [state=covered]   (touch idle covers it)
#   aod      lit=<n>  of=<n>
#   crash    count=<n>  asb=<n>  latest=<cmdline|none>  ltime=<HH:MM>
#   sysui    count=<n>  crash=<n>  (crash: restarts with a crash verdict)
#   thermal  cpu=<n>  surf=<n>
#   heat     peak_phase=<name>  peak_c=<n>  warm_min=<n>  skin_min=<n>
#            warm_episodes=<n>  warm_run_min=<n>  (episode count and longest continuous run)
#            p95=<n>  sensor=<zone>  (95 % of the screen-on readings are at or below p95; the zone
#            the hottest of them came from; absent under 60 readings)
#   throttle clamps=<n>  owner=<dominant>  by=<owner:n,...>   (per-owner split, fix219)
#   radio    mib=<x.x>
#   hist     started=<...>  night=<x.x>  drain=<x.x>  jank=<x.x>  cpu=<n>  clamps=<n>
#            device=<codename> rom=<build> mod=<build> elapsed=<n> on_pct=<n> off_min=<n>
#            (up to 3 earlier finished captures, newest first; six-field legacy rows remain
#             readable but are not comparable; context fields were added in fix225)
#   cfgrec   key=<setting>  value=<v>   the same keys as they were DURING the capture (C1)
#   cfgna    key=<setting>  reason=no_wifi   the setting had nothing to act on in this capture
#   error    no_capture                        (no capture directory found)
#
# Sections are emitted only when their source file exists, so a capture that just started
# yields meta alone - the caller treats that as "too early", not as a failure.
#
# Capture directory resolution, first match wins:
#   1. $1 / $ASB_LK_DIGEST_DIR       (explicit, used by tests)
#   2. the dir published in the WebUI launch lock (the RUNNING capture)
#   3. the newest capture under each base's ASB/logs, then legacy root-level captures
# The lock wins over "newest dir" so a finished capture made AFTER a failed/aborted one
# never shadows the capture the user is actually running.

set -u

_STATE="${ASB_LK_STATE_DIR:-/data/adb/asb/logkit}"
_LOCK="${ASB_LK_LOCK:-$_STATE/full_day_webui.lock}"

_DIR="${1:-${ASB_LK_DIGEST_DIR:-}}"
if [ -z "$_DIR" ] && [ -f "$_LOCK/output_dir" ]; then
  _c="$(cat "$_LOCK/output_dir" 2>/dev/null)"
  if [ -n "$_c" ] && [ -d "$_c" ]; then _DIR="$_c"; fi
fi
if [ -z "$_DIR" ]; then
  for _b in /sdcard/ASB/logs /storage/emulated/0/ASB/logs /data/local/tmp/ASB/logs /sdcard /storage/emulated/0 /data/local/tmp; do
    [ -d "$_b" ] || continue
    _c="$(ls -dt "$_b"/asb_log_full_day_* 2>/dev/null | head -n 1)"
    if [ -n "$_c" ]; then _DIR="$_c"; break; fi
  done
fi
if [ -z "$_DIR" ] || [ ! -d "$_DIR" ]; then
  printf 'error\tno_capture\n'
  exit 0
fi
# A closed epoch whose raw traces were removed to bound the capture (lk_epoch_prune): there is
# nothing left to count, so its digest is the one kept when it closed.
if [ -s "$_DIR/raw_traces_removed.txt" ] && [ -s "$_DIR/epoch_digest.tsv" ]; then
  cat "$_DIR/epoch_digest.tsv"
  exit 0
fi

# ----- eternal log plan: the second pass (U3, C3, C8, R5, R8, R3, R2, C9, R6, C6, C5) --------
# The sections below print what they find, one fact per line, as before. A second pass then
# reads that output back (it passes through unchanged) and adds lines that combine several
# sections, plus a few files the recorder writes once per epoch:
#   kpi      id=<name> v=<x> unit=<u> win_min=<n> q=<ok|short|nosignal|none> why=<code> ma=<n> mw=<n> src=<s> n=<n>
#            the twelve key metrics with fixed windows (docs/log_schemas.md, "Key metrics")
#   units    cap_mah=<n> cap_src=<passport|charge_trace|none> mv=<n> sign=<...>   (C3)
#   reccost  held_msh=<n> off_held_msh=<n|-> off_min=<n|-> ticks_h=<x.x> deferred=<n>  (C8, the recorder itself)
#   phys     rule=<id> a=<x> b=<x>          one per broken physical rule        (R5)
#   physsum  n=<n> rules=<n checked>
#   sig      name=<signal> state=<ok|missing> src=<s> note=<n>                  (C2 passport)
#   blind    sig=<signal> why=<code>        a signal this phone does not give   (R8)
#   set      file=<f> key=<k> value=<v> stock=<v>                               (C1 / R3)
#   setsum   n=<n> schema=<s> src=<capture|none>
#   setchg   at=<HH:MM> key=<k> old=<v> new=<v>     changes inside the capture (up to 20)
#   epoch    id=<n> start=<epoch s> end=<epoch s> reason=<code> from=<build> to=<build> min=<n> dir=<rel>  (R2)
#            on_min= off_min= on_pctph= off_pctph= night_pctph= jank_pct=   its key numbers, "-" when absent
#   epochcur id=<n> start=<epoch s>
#   scen     goal=<night|day|game|check|-> night=<0|1> screen=<0|1> charge=<0|1> media=<0|1>  (C9)
#   nexttime do=<night|screen|longer|none>                                       (R6)
#   tl       t=<epoch s> on=<0-100> pct=<n> cpu=<n> chg=<0|1> ph=<phase>    15-minute rows (C6)
#   tev      tweak=<t> event=<e> n=<n> med=<x> max=<x> ok=<n>                   (C5 journal)
_digest_post() {
  awk -F'\t' -v dir="$1" -v now="$(date +%s)" '
  function g(k,   i) { for (i = 2; i <= NF; i++) if (index($i, k "=") == 1) return substr($i, length(k) + 2); return "" }
  function num(x) { return (x ~ /^-?[0-9]+(\.[0-9]+)?$/) }
  function kpi(id, v, unit, win, q, why, ma, src, n, pv,   mw) {
    mw = (num(ma) && mv > 0) ? sprintf("%d", ma * mv / 1000) : "-"
    printf "kpi\tid=%s\tv=%s\tunit=%s\twin_min=%s\tq=%s\twhy=%s\tma=%s\tmw=%s\tsrc=%s\tn=%s%s\n", id, (v == "" ? "-" : v), unit, (win == "" ? "-" : win), q, (why == "" ? "-" : why), (ma == "" ? "-" : ma), mw, (src == "" ? "-" : src), (n == "" ? "-" : n), (pv == "" ? "" : "\tpct_v=" pv)
  }
  # A figure from the charge counter: mAh over seconds as %/h of the full capacity.
  function ccp(mah, sec) { return sprintf("%.1f", mah * 3600 / sec * 100 / cap) }
  function ma_of(p) { return (num(p) && cap > 0) ? sprintf("%d", p * cap / 100) : "" }
  function phys(rule, a, b) { printf "phys\trule=%s\ta=%s\tb=%s\n", rule, a, b; nphys++ }
  function med(V, n,   x, y, z) { for (x = 2; x <= n; x++) { y = V[x]; z = x - 1; while (z > 0 && V[z] > y) { V[z + 1] = V[z]; z-- } V[z + 1] = y }
    return (n % 2) ? V[(n + 1) / 2] : (V[n / 2] + V[n / 2 + 1]) / 2 }
  function fmt(x) { return (x == int(x)) ? sprintf("%d", x) : sprintf("%.2f", x) }
  { print }
  $1 == "meta" { el = g("elapsed_min"); started = g("started") }
  $1 == "cover" { con = g("on_min"); coff = g("off_min"); cop = g("on_pct") }
  $1 == "drain" { dh = g("hours"); dma = g("ma"); dp = g("pctph"); dtot = g("total_drop") }
  $1 == "night" { ndur = g("dur_min"); np = g("pctph"); nawk = g("awake") }
  $1 == "nightd" { nma = g("ma") }
  $1 == "scr" { son = g("on_min"); soff = g("off_min"); sonp = g("on_pctph"); soffp = g("off_pctph"); sidp = g("idle_pctph"); sidm = g("idle_min") }
  $1 == "phase" { pn = g("name"); pm = g("min") + 0; pd = g("drop") + 0; ptot += pm
    if (pn == "gap") gap += pm
    if (pn == "active" || pn == "post_wake") { um += pm; ud += pd }
    else if (pn ~ /game|video/ || (pn ~ /^audio/ && pn ~ /_scr$/)) { mm += pm; md += pd }
    if (pn ~ /^audio_bt/) btm += pm }
  $1 == "idleq" { hiq = 1; iqm = g("min") + 0; iqd = g("drop") + 0; iqn = g("pieces"); iql = g("longest_min"); iqcs = g("cc_s") + 0; iqcm = g("cc_mah") + 0 }
  $1 == "ccsum" { cas = g("all_s") + 0; cam = g("all_mah") + 0; cpts = g("all_pts") + 0; cus = g("use_s") + 0; cum = g("use_mah") + 0; cms = g("media_s") + 0; cmm = g("media_mah") + 0 }
  $1 == "sleepb" { hsb = 1; sbo = g("off_s"); sbk = g("ok"); sbs = g("sleep_s"); sba = g("awake_s") }
  $1 == "ksusp" { kok = g("ss_ok"); kfail = g("ss_fail"); koff = g("off_s"); kook = g("ss_ok_off"); kofl = g("ss_fail_off"); ksl = g("sleep_s"); ksrc = g("src"); kmah = g("sleep_mah") }
  $1 == "jactive" { jap = g("pct"); jaf = g("frames"); jai = g("intv"); jout = g("out"); if (jout != "") { jap = g("rest_pct"); jaf = g("rest_frames") } }
  $1 == "jwake" { jwp = g("pct"); jwn = g("wakes"); jwr = g("rest_pct"); jwrf = g("rest_frames") }
  $1 == "thermal" { tcpu = g("cpu") }
  $1 == "heat" { hwarm = g("warm_min"); hpk = g("peak_c") }
  # L12: the KPI is heat throttling. The ASB caps (screen-off ceilings, Battery) are policy,
  # not heat, and mostly fall outside the screen-on hours the rate is divided by.
  $1 == "throttle" { thc = g("clamps"); tby = "," g("by") ","; ta = tby; if (sub(/.*,asb:/, "", ta)) { sub(/,.*/, "", ta); if (num(thc) && num(ta)) thc = thc - ta }
    # V67-test6: the periods inside the hours the rate is divided by - screen on, off the charger.
    if (g("on_batt") != "") thc = g("on_batt") }
  $1 == "asbcost" { acpu = g("cpu_msh"); awk_h = g("wakes_h"); abas = g("basis"); aws = g("win_s"); awc = g("win_cpu_ms"); awo = g("win_on_s") }
  $1 == "crash" { cra = g("count") }
  $1 == "sysui" { sui = g("crash"); if (sui == "") sui = g("count") }
  $1 == "bt" { btd = g("interrupt") + 0 }   # drops that came back while listening; the ends of a session are no fault
  $1 == "chg" { chs = g("sess") }
  $1 == "jank" { jpct = g("pct") }
  $1 == "cfgrec" { k = g("key"); if (k != "") { if (!(k in RV)) RK[++nrk] = k; RV[k] = g("value") } }
  $1 == "cfgna" { k = g("key"); if (k != "") NA[k] = 1 }
  $1 == "hcur" { hevo = g("evo"); hfin = g("final") }
  $1 == "hist" && index($0, "\tcfg=") { nh++; HN[nh] = g("night"); HD[nh] = g("drain"); HJ[nh] = g("jank"); HC[nh] = g("cpu"); HE[nh] = g("evo"); HG[nh] = "," g("cfg") ","; HO[nh] = g("on_pct"); HL[nh] = g("elapsed") }
  END {
    # C2: the signal passport, then C3: the capacity and voltage the units are converted with.
    f = dir "/signal_passport.tsv"
    while ((getline l < f) > 0) { if (l ~ /^#/) continue; split(l, a, "\t"); if (a[1] == "") continue
      printf "sig\tname=%s\tstate=%s\tsrc=%s\tnote=%s\n", a[1], a[2], a[3], a[4]; hp = 1; st[a[1]] = a[2]; nt[a[1]] = a[4]
      if (a[1] == "full_capacity" && match(a[4], /mah=[0-9]+/)) { cap = substr(a[4], RSTART + 4, RLENGTH - 4) + 0; csrc = "passport" }
      if (a[1] == "battery_voltage" && match(a[4], /mv=[0-9]+/)) mv = substr(a[4], RSTART + 3, RLENGTH - 3) + 0
      if (a[1] == "battery_current" && match(a[4], /sign=[a-z_]+/)) sgn = substr(a[4], RSTART + 5, RLENGTH - 5) }
    close(f)
    if (!(cap > 0)) { f = dir "/charge_trace.txt"
      while ((getline l < f) > 0) { split(l, a, "|"); if (a[13] ~ /^[0-9]+$/ && a[13] + 0 > 0) { cap = int(a[13] / 1000); csrc = "charge_trace" } }
      close(f) }
    # The passport holds one reading from the start of the recording: 4.4 V on a phone started full,
    # 3.7 V on one started low, a fifth apart for the same draw. The power uses the average of the
    # trace, of the screen-on rows off the charger when there are enough of them; the single reading
    # stays for a capture without the trace.
    f = dir "/battery_trace.txt"; vs = 0; vn = 0; us = 0; un = 0
    while ((getline l < f) > 0) { split(l, a, "|"); if (a[8] !~ /^[0-9]+$/ || a[8] + 0 <= 1000000) continue
      vs += a[8] / 1000; vn++
      if (a[5] == "1" && !(sgn == "discharge_positive" && a[7] + 0 < 0) && !(sgn == "discharge_negative" && a[7] + 0 > 0)) { us += a[8] / 1000; un++ } }
    close(f); if (un >= 10) mv = int(us / un); else if (vn >= 10 || (vn && !(mv > 0))) mv = int(vs / vn)
    printf "units\tcap_mah=%s\tcap_src=%s\tmv=%s\tsign=%s\n", (cap > 0 ? cap : "-"), (cap > 0 ? csrc : "none"), (mv > 0 ? mv : "-"), (sgn == "" ? "-" : sgn)
    # U3: the twelve key metrics. A metric without data stays, with the reason.
    if (ndur == "") kpi("night", "", "pctph", "", "none", "no_3h_screen_off")
    else kpi("night", np, "pctph", ndur, (ndur + 0 >= 180 ? "ok" : "short"), (ndur + 0 >= 180 ? "" : "night_under_3h"), (num(nma) && nma + 0 > 0 ? nma : ma_of(np)), (num(kmah) ? "krilikd" : "estimate"))
    # The counter check: its mAh per displayed point over the discharge rows it covers must be
    # within 15 % of a hundredth of the full capacity, over 15 points or more. Then a figure
    # whose rows the counter covers (four fifths or more) is taken from it, with the figure by
    # percent steps beside it (pct_v): the displayed percent lags while the screen is off.
    ccok = 0
    if (cas > 0 && cap > 0) { cr = (cpts >= 15 ? cam / cpts : 0); if (cr >= cap * 0.0085 && cr <= cap * 0.0115) ccok = 1
      printf "cccheck\tok=%d\tmah_per_pt=%.1f\tnominal=%.1f\tpts=%d\tnote=%s\n", ccok, cr, cap / 100, cpts, (ccok ? "percent_lags_screen_off" : (cpts < 15 ? "few_points" : "counter_disagrees")) }
    if (sidm == "" || sidm + 0 <= 0) kpi("idle", "", "pctph", "", "none", "no_idle")
    else if (!hiq) kpi("idle", sidp, "pctph", sidm, (sidm + 0 >= 60 ? "ok" : "short"), (sidm + 0 >= 60 ? "" : "idle_under_1h"), ma_of(sidp), "phases")
    else if (iqm <= 0) kpi("idle", "", "pctph", sidm, "none", "idle_pieces_short", "", "", iqn)
    else { v = sprintf("%.1f", iqd * 60 / iqm)
      if (ccok && iqcs >= iqm * 48) kpi("idle", ccp(iqcm, iqcs), "pctph", iqm, (iqm >= 60 ? "ok" : "short"), (iqm >= 60 ? "" : "idle_under_1h"), sprintf("%d", iqcm * 3600 / iqcs + 0.5), "counter", iqn, v)
      else kpi("idle", v, "pctph", iqm, (iqm >= 60 ? "ok" : "short"), (iqm >= 60 ? "" : "idle_under_1h"), ma_of(v), "phases", iqn) }
    if (um <= 0) kpi("screen_use", "", "pctph", "", "none", "no_screen_use")
    else { v = sprintf("%.1f", ud * 60 / um)
      if (ccok && cus >= um * 48) kpi("screen_use", ccp(cum, cus), "pctph", um, (um >= 30 ? "ok" : "short"), (um >= 30 ? "" : "screen_under_30m"), sprintf("%d", cum * 3600 / cus + 0.5), "counter", "", v)
      else kpi("screen_use", v, "pctph", um, (um >= 30 ? "ok" : "short"), (um >= 30 ? "" : "screen_under_30m"), ma_of(v), "phases") }
    if (mm <= 0) kpi("screen_media", "", "pctph", "", "none", "no_media")
    else { v = sprintf("%.1f", md * 60 / mm)
      if (ccok && cms >= mm * 48) kpi("screen_media", ccp(cmm, cms), "pctph", mm, (mm >= 20 ? "ok" : "short"), (mm >= 20 ? "" : "media_under_20m"), sprintf("%d", cmm * 3600 / cms + 0.5), "counter", "", v)
      else kpi("screen_media", v, "pctph", mm, (mm >= 20 ? "ok" : "short"), (mm >= 20 ? "" : "media_under_20m"), ma_of(v), "phases") }
    if (!num(kok) || kok + kfail == 0) kpi("kernel_sleep", "", "fail_pct", "", (st["suspend_stats"] == "missing" ? "nosignal" : "none"), (st["suspend_stats"] == "missing" ? "no_suspend_stats" : "no_ksusp"))
    # L12: the window is the screen-off time, so the ratio is too (screen-on attempts left out);
    # an older capture without the screen-off counts keeps the whole-capture ratio, no window.
    # The figure is rated like the two sleep figures below it: under half an hour of screen-off
    # time a few short stretches decide the ratio, and without a window it cannot be rated at all.
    else if (num(kook) && num(kofl) && kook + kofl > 0) { kq = (num(koff) && koff + 0 >= 1800 ? "ok" : "short")
      kpi("kernel_sleep", sprintf("%.1f", kofl * 100 / (kook + kofl)), "fail_pct", (num(koff) ? int(koff / 60) : ""), kq, (kq == "short" ? "screen_off_under_30m" : ""), "", ksrc, kook + kofl) }
    else kpi("kernel_sleep", sprintf("%.1f", kfail * 100 / (kok + kfail)), "fail_pct", "", "short", "no_screen_off_window", "", ksrc, kok + kfail)
    # 13R (24.12): two thirds of the suspends "failed" on every model - each wake costs one aborted
    # retry, so that ratio does not tell a good sleeper from a bad one, and time on the charger
    # (98 % awake) diluted it. Two figures from the screen-off rows on battery stand beside it:
    # successful suspends (wake-ups from sleep) per hour, and the share of that time spent awake.
    if (!hsb) { }
    else if (!num(sbo) || sbo + 0 <= 0) { kpi("sleep_wakes", "", "per_h_off", "", "none", "no_screen_off_on_battery"); kpi("sleep_awake", "", "pct", "", "none", "no_screen_off_on_battery") }
    else { sq = (sbo + 0 >= 1800 ? "ok" : "short"); sw = (sbo + 0 >= 1800 ? "" : "screen_off_under_30m")
      kpi("sleep_wakes", sprintf("%.0f", sbk * 3600 / sbo), "per_h_off", int(sbo / 60), sq, sw, "", "kstate", sbk)
      if (num(sbs) && num(sba) && sbs + sba > 0) kpi("sleep_awake", sprintf("%.0f", sba * 100 / (sbs + sba)), "pct", int(sbo / 60), sq, sw, "", "kstate")
      else kpi("sleep_awake", "", "pct", int(sbo / 60), "none", "no_sleep_time") }
    if (jap == "") kpi("smooth", "", "late_pct", "", "none", "no_active_frames")
    else kpi("smooth", jap, "late_pct", "", (jaf + 0 >= 20000 ? "ok" : "short"), (jaf + 0 >= 20000 ? (jout == "" ? "" : "one_app_left_out") : "few_frames"), "", "gfxinfo", jaf)
    if (jwp == "") kpi("smooth_wake", "", "late_pct", "", "none", "no_wakes")
    else kpi("smooth_wake", jwp, "late_pct", "", (jwn + 0 >= 5 ? "ok" : "short"), (jwn + 0 >= 5 ? "" : "few_wakes"), "", "gfxinfo", jwn)
    # Without SystemUI: its lock and always-on frames differ from model to model whatever ASB
    # does, so only this part compares across phones. Printed only when the split is known.
    if (jwr != "") kpi("smooth_wake_apps", jwr, "late_pct", "", (jwn + 0 >= 5 && jwrf + 0 >= 5000 ? "ok" : "short"), (jwn + 0 >= 5 ? (jwrf + 0 >= 5000 ? "" : "few_frames") : "few_wakes"), "", "gfxinfo", jwn)
    if (st["cpu_temp"] == "missing" || tcpu == "" || tcpu + 0 <= 0) kpi("heat", "", "c", "", "nosignal", (st["cpu_temp"] == "missing" ? "no_zone" : "no_temp_data"))
    else kpi("heat", tcpu, "c", el, "ok", "", "", "zones", hwarm)
    hon = (son != "" ? son : con) + 0
    if (thc == "") kpi("throttle", "", "per_h_screen", "", "none", "no_throttle_trace")
    else if (hon < 30) kpi("throttle", "", "per_h_screen", hon, "short", "screen_under_30m", "", "", thc)
    else kpi("throttle", sprintf("%.1f", thc * 60 / hon), "per_h_screen", hon, "ok", "", "", "trace", thc)
    # Fleet 15R (24.12): an epoch of "510 min" with 12 recorded ones rated its 286 ms/h "ok".
    # The window is what the rate was measured over: the delta window when the report used
    # one, else the recorded minutes (screen on + off), else the elapsed time as before.
    awm = (num(aws) && aws + 0 > 0 ? int(aws / 60) : (num(con) && num(coff) && con + coff < el + 0 ? con + coff : el))
    if (acpu == "") kpi("asb_cost", "", "ms_per_h", "", "none", "no_asbcost")
    else kpi("asb_cost", acpu, "ms_per_h", awm, (awm + 0 >= 120 ? "ok" : "short"), (awm + 0 >= 120 ? "" : (num(aws) && aws + 0 > 0 ? "window_under_2h" : "capture_under_2h")), "", "proc", awk_h)
    # The governor cost follows the screen (5-10 s of CPU per screen-on hour, next to nothing
    # while the phone sleeps), so two days with different use compare by this figure only.
    # It is taken from the same window as the CPU delta; a delta whose window is not known
    # gets no figure rather than the ratio of the whole capture.
    if (num(aws) && aws + 0 > 0) { if (num(awc) && num(awo) && awo + 0 >= 1800) printf "asbcoston\tcpu_ms_onh=%d\ton_min=%d\twin_min=%d\n", awc * 3600 / awo, awo / 60, aws / 60 }
    else if (abas != "delta" && num(acpu) && acpu + 0 > 0 && num(el) && num(con) && con + 0 >= 30) printf "asbcoston\tcpu_ms_onh=%d\ton_min=%d\n", acpu * el / con, con
    if (el == "" || el + 0 < 60) kpi("stability", "", "per_day", el, "short", "capture_under_1h")
    else kpi("stability", sprintf("%.1f", (cra + sui) * 1440 / el), "per_day", el, "ok", "", "", "tombstones", cra + sui)
    if (btm < 10) kpi("bt", "", "drops_per_h", btm, "none", "no_bt_playback")
    else kpi("bt", sprintf("%.2f", btd * 60 / btm), "drops_per_h", btm, (btm >= 30 ? "ok" : "short"), (btm >= 30 ? "" : "playback_under_30m"), "", "bt_lifecycle", btd + 0)
    # C8: what the recording itself cost (its own wakelock), apart from the module.
    f = dir "/recorder_overhead.env"; rh = ""
    while ((getline l < f) > 0) { p = index(l, "="); if (p) R[substr(l, 1, p - 1)] = substr(l, p + 1) }
    close(f)
    # The screen-off figure is read as "per hour with the screen off", so it is divided by the
    # recorded screen-off minutes (off_min, printed beside it), not by the whole capture: on a day
    # spent mostly with the screen on the old ratio shrank to nothing. No screen-off time, no figure.
    if (("held_cs" in R) && el + 0 > 0) printf "reccost\theld_msh=%d\toff_held_msh=%s\toff_min=%s\tticks_h=%.1f\tdeferred=%d\n", R["held_cs"] * 10 * 60 / el, (num(coff) && coff + 0 > 0 ? sprintf("%d", R["screen_off_held_cs"] * 10 * 60 / coff) : "-"), (num(coff) ? coff : "-"), R["ticks"] * 60 / el, R["deferred"]
    # R5: physical rules the numbers must obey. A broken rule means the data argue with each other.
    nr = 0
    if (num(dh) && num(el) && el + 0 > 0) { nr++; if (dh * 60 > el * 1.05 + 5) phys("drain_window", int(dh * 60), el) }
    if (num(con) && num(coff) && num(el) && el + 0 > 0) { nr++; if (con + coff > el * 1.05 + 5) phys("cover_sum", con + coff, el) }
    # scr leaves the charger out, so its screen-on and screen-off minutes can only be smaller.
    if (num(con) && num(son)) { nr++; if (son + 0 > con * 1.1 + 15) phys("screen_counters", son, con); else if (num(soff) && num(coff) && soff + 0 > coff * 1.1 + 15) phys("screen_counters", soff, coff) }
    if (num(ksl) && num(coff)) { nr++; if (ksl / 60 > coff * 1.05 + 5) phys("sleep_gt_off", int(ksl / 60), coff) }
    else if (num(ksl) && num(soff)) { nr++; if (ksl / 60 > soff * 1.05 + 5) phys("sleep_gt_off", int(ksl / 60), soff) }
    if (ptot > 0 && num(el) && el + 0 > 0) { nr++; if (ptot > el * 1.05 + 5) phys("phase_sum", ptot, el) }
    if (num(el) && el + 0 >= 60) { nr++; if (tcpu != "" && tcpu + 0 == 0 && st["cpu_temp"] != "missing") phys("temp_zero", 0, el)
      if (num(dtot) && dtot + 0 > 3 && num(dma) && dma + 0 == 0) phys("current_zero", dtot, 0) }
    printf "physsum\tn=%d\trules=%d\n", nphys, nr
    # R8: what this phone does not measure. From the passport when there is one, else from the data.
    if (hp) { for (s in st) if (st[s] == "missing" && s ~ /^(cpu_temp|skin_temp|gpu_load|battery_current|refresh_rate|suspend_stats)$/) printf "blind\tsig=%s\twhy=%s\n", s, nt[s] }
    else if (num(el) && el + 0 >= 60 && (tcpu == "" || tcpu + 0 == 0)) printf "blind\tsig=cpu_temp\twhy=no_data\n"
    # C1 / R3: the settings that differ from the shipped defaults, recorded with the capture.
    f = dir "/settings_snapshot.tsv"; ns = 0; sch = "-"
    while ((getline l < f) > 0) { if (l ~ /^# schema=/) { sch = substr(l, 10); continue } if (l ~ /^#/) continue
      split(l, a, "\t"); if (a[2] == "") continue; ns++; printf "set\tfile=%s\tkey=%s\tvalue=%s\tstock=%s\n", a[1], a[2], a[3], a[4] }
    close(f)
    printf "setsum\tn=%d\tschema=%s\tsrc=%s\n", ns, sch, (sch != "-" || ns ? "capture" : "none")
    f = dir "/config_changes.txt"; nc = 0
    while ((getline l < f) > 0 && nc < 20) { split(l, a, "|"); if (a[1] !~ /^[0-9]+$/) continue; nc++
      printf "setchg\tat=%s\tkey=%s\told=%s\tnew=%s\n", substr(a[2], 12, 5), a[4], substr(a[5], 1, 24), substr(a[6], 1, 24) }
    close(f)
    # R2: the epochs of this capture, for the picker.
    f = dir "/epoch_history.tsv"
    while ((getline l < f) > 0) { if (l ~ /^#/) continue; split(l, a, "\t"); if (a[1] !~ /^[0-9]+$/) continue
      m = ""; if (match(a[9], /min=[0-9]+/)) m = substr(a[9], RSTART + 4, RLENGTH - 4)
      # The key numbers the recorder left at the close of the epoch, so the page can put the
      # builds side by side without opening a single epoch directory.
      ex = ""; ne2 = split("on_min off_min on_pctph off_pctph night_pctph jank_pct", ek, " ")
      for (i = 1; i <= ne2; i++) { v = "-"; if (match("," a[9], "," ek[i] "=-?[0-9.]+")) v = substr("," a[9], RSTART + length(ek[i]) + 2, RLENGTH - length(ek[i]) - 2); ex = ex "\t" ek[i] "=" v }
      printf "epoch\tid=%s\tstart=%s\tend=%s\treason=%s\tfrom=%s\tto=%s\tmin=%s\tdir=epochs/epoch-%03d%s\n", a[1], a[2], a[3], a[4], (a[7] == "" ? "-" : a[7]), (a[8] == "" ? "-" : a[8]), (m == "" ? int((a[3] - a[2]) / 60) : m), a[1], ex }
    close(f)
    f = dir "/.epoch_id"; if ((getline l < f) > 0 && l ~ /^[0-9]+$/) { cs = ""; g2 = dir "/.capture_start_epoch"; if ((getline cs < g2) <= 0) cs = "-"; close(g2); printf "epochcur\tid=%s\tstart=%s\n", l, cs }
    close(f)
    # C9 / R6: what the tester meant to record, what the capture holds, and what to record next.
    goal = "-"; f = dir "/capture_goal.txt"; if ((getline l < f) > 0 && l ~ /^goal=/) goal = substr(l, 6); close(f)
    hn = (ndur + 0 >= 180); hs = ((son != "" ? son : con) + 0 >= 30); hc = (chs + 0 > 0); hm = (mm >= 20)
    printf "scen\tgoal=%s\tnight=%d\tscreen=%d\tcharge=%d\tmedia=%d\n", goal, hn, hs, hc, hm
    nx = "none"
    if (goal == "night" && !hn) nx = "night"; else if (goal == "game" && !hm && !hs) nx = "screen"
    else if (el + 0 < 120) nx = "longer"; else if (!hn) nx = "night"; else if (!hs) nx = "screen"
    printf "nexttime\tdo=%s\n", nx
    # C6: 15-minute rows from the battery trace, the base of the day strip and the charts.
    f = dir "/battery_trace.txt"
    while ((getline l < f) > 0) { split(l, a, "|"); if (a[1] !~ /^[0-9]+$/) continue
      b = a[1] - a[1] % 900; if (!(b in TN)) { TO[++nt2] = b; TN[b] = 0 }
      TN[b]++; if (a[5] == "1") TS[b]++; if (a[6] ~ /^[0-9]+$/) TP[b] = a[6]
      if (a[10] ~ /^[0-9]+$/ && a[10] + 0 > TC[b] + 0) TC[b] = a[10]
      if (a[3] ~ /CHARG/ || a[3] ~ /^Charging/) TG[b] = 1 }
    close(f)
    f = dir "/phase_ledger.tsv"; np2 = 0
    while ((getline l < f) > 0) { if (l ~ /^#/) continue; split(l, a, "\t"); if (a[2] !~ /^[0-9]+$/) continue; np2++; PN[np2] = a[1]; PS[np2] = a[2]; PE[np2] = a[3] }
    close(f)
    for (i = 1; i <= nt2 && i <= 400; i++) { b = TO[i]; ph = "-"
      for (j = 1; j <= np2; j++) if (PS[j] <= b + 450 && PE[j] > b + 450) { ph = PN[j]; break }
      if (ph ~ /^charging/) TG[b] = 1
      printf "tl\tt=%d\ton=%d\tpct=%s\tcpu=%s\tchg=%d\tph=%s\n", b, (TN[b] ? TS[b] * 100 / TN[b] : 0), (b in TP ? TP[b] : "-"), (TC[b] + 0 > 0 ? TC[b] : "-"), TG[b] + 0, ph }
    # C5: the shared tweak event journal (time, tweak, event, value, result), summed per event.
    f = dir "/tweak_events.tsv"
    while ((getline l < f) > 0) { if (l ~ /^#/) continue; split(l, a, "\t"); if (a[2] == "") continue
      k = a[2] SUBSEP a[3]; if (!(k in EN)) EK[++ne] = k; EN[k]++
      if (num(a[4])) { EV[k, EN[k]] = a[4] + 0; if (!(k in EM) || a[4] + 0 > EM[k]) EM[k] = a[4] + 0 }
      if (a[5] == "ok") EO[k]++ }
    close(f)
    for (i = 1; i <= ne; i++) { k = EK[i]; split(k, kk, SUBSEP); c = 0
      for (j = 1; j <= EN[k]; j++) if ((k, j) in EV) V[++c] = EV[k, j]
      for (x = 2; x <= c; x++) { y = V[x]; z = x - 1; while (z > 0 && V[z] > y) { V[z + 1] = V[z]; z-- } V[z + 1] = y }
      printf "tev\ttweak=%s\tevent=%s\tn=%d\tmed=%s\tmax=%s\tok=%d\n", kk[1], kk[2], EN[k], (c ? V[int((c + 1) / 2)] : "-"), (k in EM ? EM[k] : "-"), EO[k] + 0 }
    # R4: did a setting help? For each report setting the capture ran with, the earlier captures
    # (report_history.tsv, the ones that recorded their settings) split into "after" (the same
    # value as now, plus this capture once finished) and "before" (any other value). Captures
    # with an Evolution window are left out. Medians, lower is better; a difference inside the
    # noise (15 % of "before", at least the floor of that figure) is "same", fewer than two
    # captures on a side is "few". No percentage is printed, only the two medians.
    # Whole-capture drain, jank and peak temperature follow how much the screen was on far more
    # than they follow a setting, so those three compare only captures of the same kind as this
    # one (screen on for half the time or more is a day, less is a night) that ran two hours or
    # longer. The night figure is a screen-off window already and keeps every capture. A row
    # without a screen share or a length stays in, as before.
    # A Wi-Fi setting acts only on a Wi-Fi link: a capture that never had Wi-Fi on (cfgna for
    # this one, "no_wifi:1" in the fingerprint of an earlier one) says nothing about it and
    # counts on neither side.
    split("night drain jank cpu", KN, " "); FL["night"] = 0.1; FL["drain"] = 0.3; FL["jank"] = 0.5; FL["cpu"] = 2
    CU["night"] = np; CU["drain"] = dp; CU["jank"] = jpct; CU["cpu"] = tcpu
    # The kind comes from the same screen share the history line of this capture will carry, so
    # a capture near the half is not one kind today and the other when the next report reads it.
    curc = num(cop) ? (cop + 0 >= 50 ? "day" : "night") : ""
    for (i = 1; i <= nrk; i++) { k = RK[i]; cv = RV[k]
      for (x = 1; x <= 4; x++) { m = KN[x]; na = 0; nb = 0
        if (hfin == 1 && hevo != 1 && !(k in NA) && num(CU[m]) && (m == "night" || !(el + 0 > 0) || el + 0 >= 120)) A[++na] = CU[m] + 0
        for (j = 1; j <= nh; j++) { if (HE[j] == 1) continue
          v = (m == "night" ? HN[j] : m == "drain" ? HD[j] : m == "jank" ? HJ[j] : HC[j]); if (!num(v)) continue
          if (m != "night") { if (HL[j] + 0 > 0 && HL[j] + 0 < 120) continue
            if (curc != "" && num(HO[j]) && (HO[j] + 0 >= 50 ? "day" : "night") != curc) continue }
          if (k ~ /^wifi_/ && index(HG[j], ",no_wifi:1,")) continue
          if (!match(HG[j], "," k ":[^,]*,")) continue
          hv = substr(HG[j], RSTART + length(k) + 2, RLENGTH - length(k) - 3)
          if (hv == cv) A[++na] = v + 0; else B[++nb] = v + 0 }
        if (!nb || !na) continue
        ma2 = med(A, na); mb = med(B, nb)
        if (na < 2 || nb < 2) vd = "few"
        else { d = ma2 - mb; t = mb < 0 ? -mb : mb; t = t * 0.15; if (t < FL[m]) t = FL[m]
          vd = (d < 0 ? -d : d) < t ? "same" : (d < 0 ? "better" : "worse") }
        printf "setverdict\tkey=%s\tkpi=%s\tvalue=%s\tbefore=%s\tafter=%s\tnb=%d\tna=%d\tverdict=%s\n", k, m, cv, fmt(mb), fmt(ma2), nb, na, vd } }
  }'
}
if [ "${ASB_LK_DIGEST_PASS:-}" != 1 ]; then
  ASB_LK_DIGEST_PASS=1 sh "$0" "$_DIR" | _digest_post "$_DIR"
  exit 0
fi

# The open (still running) phase lives in .phase_open.tsv, appended by the interim report
# snapshot. Concatenating it after the committed ledger lets a live capture report the
# stretch it is in right now instead of ending at the last transition. Piped to each
# consumer, never written out: a scratch file inside the capture dir would get swept into
# the recorder's own hidden-artifact snapshot.
_LEDGER="$_DIR/phase_ledger.tsv"
_lock_runs() {
  [ -f "$_LOCK/output_dir" ] && [ -f "$_LOCK/pid" ] || return 1
  [ "$(cat "$_LOCK/output_dir" 2>/dev/null)" = "$_DIR" ] || return 1
  _lrb="$(cat "$_LOCK/boot_id" 2>/dev/null | tr -d ' \r\n')"
  _lcb="$(cat "${ASB_LK_BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}" 2>/dev/null | tr -d ' \r\n')"
  if [ -n "$_lrb" ] && [ -n "$_lcb" ] && [ "$_lrb" != "$_lcb" ]; then return 1; fi
  _lrp="$(cat "$_LOCK/pid" 2>/dev/null | tr -dc '0-9')"
  [ -n "$_lrp" ] && kill -0 "$_lrp" 2>/dev/null || return 1
  [ -r "/proc/$_lrp/cmdline" ] || return 0
  case "$(tr '\000' ' ' < "/proc/$_lrp/cmdline" 2>/dev/null)" in *asb_log_full_day*) return 0 ;; esac
  return 1
}
_OPEN_ROW="$_DIR/.phase_open.tsv"
[ -s "$_OPEN_ROW" ] || _OPEN_ROW="$_DIR/.phase_live.tsv"
_cat_ledger() {
  cat "$_LEDGER" 2>/dev/null
  [ -s "$_OPEN_ROW" ] && cat "$_OPEN_ROW" 2>/dev/null
  return 0
}
_HAVE_LEDGER=0
if [ -s "$_LEDGER" ] || [ -s "$_OPEN_ROW" ]; then _HAVE_LEDGER=1; fi

# ----- meta -----------------------------------------------------------------
_el=""
_th=""
if [ -f "$_DIR/_full_day_report.txt" ]; then
  _hl="$(grep 'min elapsed' "$_DIR/_full_day_report.txt" 2>/dev/null | tail -n 1)"
  _th="$(printf '%s\n' "$_hl" | sed -n 's/^ capture: \([0-9][0-9]*\)h target.*/\1/p')"
  _el="$(printf '%s\n' "$_hl" | sed -n 's/.*, \([0-9][0-9]*\) min elapsed.*/\1/p')"
fi
# fix214: while the capture runs, the elapsed time comes from the ledger and the clock,
# not from the interim report. The interim line is rewritten every fifteen minutes, so
# between writes it read "15 min" while the live sections right below (computed fresh
# from the traces) already showed 24 - one sheet disagreeing with itself.
# (The ledger leads with a "# phase start end ..." comment - skip it.)
if [ "$_HAVE_LEDGER" = "1" ]; then
  _fs="$(_cat_ledger | awk -F'\t' '!/^#/ { print $2; exit }')"
  case "$_fs" in
    ''|*[!0-9]*) : ;;
    *) _el_live=$(( ($(date +%s) - _fs) / 60 ))
       # A finished capture keeps the report-writer number; a running one goes live.
       _lock_runs && _el="$_el_live"
       # Owner 12.12: the fast stop kept the 20:00 interim line, so a capture stopped at 20:05
       # read "19:01 -> 20:00, 59 min" under a 1 h 6 min battery window. A stopped capture ends
       # at its last heartbeat when that is later than the report-writer number.
       if ! _lock_runs; then
         _le="$(sed -n 's/^epoch=//p' "$_DIR/recorder_heartbeat.env" 2>/dev/null |
                 awk '$1 ~ /^[0-9]+$/ && $1 + 0 > m { m = $1 + 0 } END { printf "%d", m }')"
         if [ "${_le:-0}" -gt "$_fs" ]; then
           _el_end=$(( (_le - _fs) / 60 ))
           [ "$_el_end" -le "$_el_live" ] && { [ -z "$_el" ] || [ "$_el" -lt "$_el_end" ]; } && _el="$_el_end"
         fi
       fi
       [ -z "$_el" ] && _el="$_el_live" ;;
  esac
fi
# A live PID proves only process existence. Freshness requires a same-recorder, same-boot
# monotonic heartbeat; an old build without one is explicitly unknown, never green/running.
_process_alive=0
_lock_runs && _process_alive=1
_running=0
_recorder_state=stopped
_hb_age=-1
_hb_stage=-
_hb_tick=0
_hb_poll=0
_HB="$_DIR/recorder_heartbeat.env"
# Seconds awake since boot, see lk_awake_read in asb_log_full_day.sh. Sets _aw_s.
_awake_read() {
  _aw_s=; _aw_n=0
  while [ "$_aw_n" -lt 6 ] && read -r _aw_a _aw_b _aw_v _aw_r; do
    _aw_n=$(( _aw_n + 1 ))
    [ "$_aw_a $_aw_b" = "now at" ] || continue
    case "$_aw_v" in ''|*[!0-9]*) ;; *) _aw_s="${_aw_v%?????????}"; [ "$_aw_s" != "$_aw_v" ] || _aw_s= ;; esac
    break
  done 2>/dev/null < "${ASB_LK_TIMER_FILE:-/proc/timer_list}" || :
}
_hb_value() { sed -n "s/^$1=//p" "$_HB" 2>/dev/null | head -n 1 | tr -d '\t\r\n'; }
if [ "$_process_alive" = 1 ]; then
  _recorder_state=unknown
  _hb_pid="$(_hb_value pid)"
  _hb_mono="$(_hb_value mono)"
  _hb_boot="$(_hb_value boot_id | tr -d ' \r\n')"
  _hb_poll="$(_hb_value poll_s)"
  _hb_tick="$(_hb_value tick)"
  # Do not repair malformed evidence by deleting its bad characters: `mono=12x3` is
  # unknown, not timestamp 123. Only an actually numeric same-PID heartbeat can run green.
  case "$_hb_pid" in ''|*[!0-9]*) _hb_pid= ;; esac
  case "$_hb_mono" in ''|*[!0-9]*) _hb_mono= ;; esac
  case "$_hb_tick" in ''|*[!0-9]*) _hb_tick=0 ;; esac
  _hb_stage="$(_hb_value stage | cut -c1-80)"
  [ -n "$_hb_stage" ] || _hb_stage=unknown
  _now_mono="$(awk '{printf "%d", $1}' "${ASB_LK_UPTIME_FILE:-/proc/uptime}" 2>/dev/null || echo 0)"
  case "$_now_mono" in ''|*[!0-9]*) _now_mono=0 ;; esac
  if [ -s "$_HB" ] && [ -n "$_hb_pid" ] && [ "$_hb_pid" = "${_lrp:-}" ] && \
     [ -n "$_hb_mono" ] && [ "$_now_mono" -ge "$_hb_mono" ] && \
     { [ -z "${_lrb:-}" ] || [ -z "$_hb_boot" ] || [ "$_hb_boot" = "$_lrb" ]; }; then
    _hb_age=$(( _now_mono - _hb_mono ))
    # A phone in deep sleep stops the recorder's `sleep` too: that time is not a stall.
    _hb_awake="$(_hb_value awake)"
    case "$_hb_stage:$_hb_awake" in sleep:|sleep:*[!0-9]*) ;; sleep:*)
      _awake_read
      if [ -n "$_aw_s" ] && [ "$_aw_s" -ge "$_hb_awake" ]; then _hb_age=$(( _aw_s - _hb_awake )); fi ;;
    esac
    _stale_after="${ASB_LK_STALE_AFTER_S:-180}"
    case "$_stale_after" in ''|*[!0-9]*|0) _stale_after=180 ;; esac
    case "$_hb_poll" in ''|*[!0-9]*) _hb_poll=0 ;; esac
    [ $(( _hb_poll * 3 )) -le "$_stale_after" ] || _stale_after=$(( _hb_poll * 3 ))
    if [ "$_hb_age" -le "$_stale_after" ]; then
      _recorder_state=running
      _running=1
    else
      _recorder_state=stale
    fi
  fi
fi
_collector_timeouts=0
_last_collector=-
if [ -s "$_DIR/collector_events.tsv" ]; then
  _collector_timeouts="$(awk -F'|' '$3 ~ /^dumpsys:/ && ($4 == 124 || $4 == 137 || $4 == 143) { n++ } END { print n+0 }' "$_DIR/collector_events.tsv" 2>/dev/null)"
  _last_collector="$(awk -F'|' '$3 ~ /^dumpsys:/ && ($4 == 124 || $4 == 137 || $4 == 143) { c=$3 } END { print c }' "$_DIR/collector_events.tsv" 2>/dev/null | tr -d '\t\r\n' | cut -c1-80)"
  [ -n "$_last_collector" ] || _last_collector=-
fi
# fix200: when the capture started and under which profile, so the sheet can name a SAVED
# capture ("started 2026-10-20 23:10, smart") instead of pretending it is live.
_started=""
if [ "$_HAVE_LEDGER" = "1" ]; then
  _fs0="$(_cat_ledger | awk -F'\t' '!/^#/ { print $2; exit }')"
  case "$_fs0" in
    ''|*[!0-9]*) : ;;
    *) _started="$(date -d "@$_fs0" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$_fs0" '+%Y-%m-%d %H:%M' 2>/dev/null)" ;;
  esac
fi
_prof="$(sed -n 's/^current_profile:[[:space:]]*//p' "$_DIR/env.txt" 2>/dev/null | head -n 1 | tr -cd 'a-z')"
printf 'meta\telapsed_min=%s\ttarget_h=%s\trunning=%d\tstarted=%s\tprofile=%s\n' \
  "${_el:-0}" "${_th:-0}" "$_running" "${_started:-}" "${_prof:-}"
printf 'recorder\tstate=%s\tprocess_alive=%d\theartbeat_age_s=%d\tstage=%s\ttick=%s\tcollector_timeouts=%s\tlast_collector=%s\n' \
  "$_recorder_state" "$_process_alive" "$_hb_age" "${_hb_stage:--}" "${_hb_tick:-0}" "$_collector_timeouts" "$_last_collector"
# The structured report export belongs beside the capture, not in an unrelated global state
# directory. This is a path, not device content; the WebUI shell-quotes it before writing.
printf 'capture\tdir=%s\n' "$_DIR"
# ----- Zygisk / ASB injection evidence over the capture (fix275) ----------------------
# Start and latest are snapshots, not a continuous history. Deltas are emitted only when
# both counters are numeric and monotonic; a companion restart/reset is named, never hidden.
_ZY_S="$_DIR/zygisk_observer_start.tsv"
_ZY_L="$_DIR/zygisk_observer_latest.tsv"
if [ -f "$_ZY_S" ] || [ -f "$_ZY_L" ]; then
  set --
  [ -f "$_ZY_S" ] && set -- "$@" "$_ZY_S"
  [ -f "$_ZY_L" ] && set -- "$@" "$_ZY_L"
  awk -F '\t' -v SF="$_ZY_S" -v LF="$_ZY_L" '
    function store(which, key, value) {
      if (which == "S") { SV[key]=value; hs=1 } else { LV[key]=value; hl=1 }
    }
    FILENAME == SF && $1 == "M" {
      for (i=2;i<=NF;i++) if ($i ~ /^captured_epoch=/) { se=substr($i,16) }
      next
    }
    FILENAME == LF && $1 == "M" {
      for (i=2;i<=NF;i++) if ($i ~ /^captured_epoch=/) { le=substr($i,16) }
      next
    }
    $1 == "D" && $2 == "zygisk_observer" && NF >= 4 {
      v=$4; for (i=5;i<=NF;i++) v=v "\t" $i
      store((FILENAME == SF ? "S" : "L"), $3, v)
    }
    END {
      if (!hs && !hl) {
        printf "zygisk\tstate=unknown\tcoverage=unavailable\tdeltas=unavailable\n"; exit
      }
      cov=(hs && hl ? "start_latest" : (hl ? "latest_only" : "start_only"))
      split("", U)
      if (hl) for (k in LV) U[k]=LV[k]
      else for (k in SV) U[k]=SV[k]
      out="zygisk"
      add("state", U["link_state"] != "" ? U["link_state"] : "unknown")
      add("start_state", hs && SV["link_state"] != "" ? SV["link_state"] : "unknown")
      add("coverage", cov); add("start_epoch", se); add("latest_epoch", le)
      add("enabled", U["enabled"]); add("safe_mode", U["safe_mode"])
      add("freshness", U["state_freshness"]); add("loaded", U["loaded_processes"]); add("age_ms", U["state_age_ms"])
      add("policy_generation", U["policy_generation"]); add("policy_seen_generation", U["policy_seen_generation"])
      add("packages", U["enabled_packages"]); add("abis", U["installed_abis"])
      add("lifecycle_hints", U["lifecycle_hints"]); add("launch_hints", U["launch_hints"]); add("spawn_ledger", U["spawn_ledger"])
      add("memory_kb", U["memory_kb"])
      add("ledger_top_screen_off", U["ledger_top_screen_off"])
      add("ledger_restart_loops", U["ledger_restart_loops"])
      # V66 test32: refused-frame reasons and sender authentication are latest snapshots of a
      # fixed vocabulary; anything outside it is reported as unknown, never passed through.
      rr=U["invalid_reasons"]
      if (rr !~ /^(none|not_reported|[a-z_]+=[0-9]+(,[a-z_]+=[0-9]+)*)$/ || length(rr) > 600) rr="unknown"
      add("invalid_reasons", rr)
      rc=U["invalid_reasons_consistent"]; if (rc !~ /^(yes|no|not_reported)$/) rc="unknown"; add("invalid_reasons_consistent", rc)
      ac=U["auth_by_credentials"]; if (ac !~ /^([0-9]+|not_reported)$/) ac="unknown"; add("auth_by_credentials", ac)
      ap=U["auth_by_peercred"]; if (ap !~ /^([0-9]+|not_reported)$/) ap="unknown"; add("auth_by_peercred", ap)
      reset=0; launch_reset=0
      nd=split("events_total spawn_events launch_events launch_accepted launch_vetoed launch_unavailable launch_throttled launch_screen_off launch_long launch_short launch_class_fallback denylist_spawns policy_hints hints_accepted hints_vetoed hints_screen_off ledger_events events_dropped_total events_dropped_invalid ipc_cpu_ms ipc_wakeups", keys, " ")
      # A decreasing cold-start outcome proves a restart/reset of the whole launch
      # counter family. The total and the other outcomes can look monotonic by chance:
      # an unchanged 10 -> 10 beside accepted 8 -> 9 and unavailable 2 -> 1 is not a
      # zero-launch window. Keep independent spawn/ledger channels usable, but make
      # every cold-start delta unknown rather than inventing a partial reconciliation.
      for (i=1;i<=nd;i++) {
        k=keys[i]; sv=SV[k]; lv=LV[k]
        if (hs && hl && sv ~ /^[0-9]+$/ && lv ~ /^[0-9]+$/ && lv+0 < sv+0) {
          reset=1
          if (k ~ /^launch_/) launch_reset=1
        }
      }
      for (i=1;i<=nd;i++) {
        k=keys[i]; sv=SV[k]; lv=LV[k]
        if (hs && hl && sv ~ /^[0-9]+$/ && lv ~ /^[0-9]+$/ && lv+0 >= sv+0) d=lv-sv
        else d="unknown"
        if (launch_reset && k ~ /^launch_/) d="unknown"
        add(k "_start", hs ? sv : "unknown"); add(k "_latest", hl ? lv : "unknown"); add(k "_delta", d)
      }
      add("deltas", hs && hl && !reset ? "available" : (reset ? "counter_reset_or_restart" : "unavailable"))
      print out
    }
    function add(k,v) { if (v == "") v="unknown"; gsub(/[\t\r\n]/, " ", v); out=out "\t" k "=" v }
  ' "$@" 2>/dev/null
fi

# Governor-side outcome evidence. The companion's accepted counter is only an IPC
# acknowledgement; these independent counters show whether the existing governor actually
# armed, extended or shortened a cold-start lift. They still do not prove a cap write or
# an A/B benefit. A governor restart resets the whole family, so one decrease invalidates
# every governor-side delta instead of producing a partly reconciled interval.
_ZG_S="$_DIR/before.txt"
_ZG_L="$_DIR/after.txt"
[ -r "$_ZG_L" ] || _ZG_L="$(ls -1 "$_DIR"/snapshot_*.txt 2>/dev/null | sort | tail -n 1)"
[ -n "$_ZG_L" ] || _ZG_L="$_DIR/after.txt"
if [ -f "$_ZG_S" ] || [ -f "$_ZG_L" ]; then
  set --
  [ -f "$_ZG_S" ] && set -- "$@" "$_ZG_S"
  [ -f "$_ZG_L" ] && set -- "$@" "$_ZG_L"
  awk -v SF="$_ZG_S" -v LF="$_ZG_L" '
    function wanted(k) {
      return k == "zygisk_launch_accepted" || k == "zygisk_launch_vetoed" ||
             k == "zygisk_refresh_accepted" || k == "zygisk_refresh_vetoed" ||
             k == "unlock_cold_lifts" || k == "unlock_cold_extends" ||
             k == "unlock_cold_long" || k == "unlock_cold_trims"
    }
    FNR == 1 { inside=0 }
    $0 == "--- state (key=value) ---" { inside=1; next }
    inside && ($0 ~ /^--- / || $0 ~ /^===== /) { inside=0; next }
    inside {
      p=index($0, "="); if (p <= 1) next
      k=substr($0,1,p-1); v=substr($0,p+1)
      if (!wanted(k) || v !~ /^[0-9]+$/) next
      if (FILENAME == SF) { SV[k]=v; hs=1 } else if (FILENAME == LF) { LV[k]=v; hl=1 }
    }
    END {
      if (!hs && !hl) exit
      cov=(hs && hl ? "start_latest" : (hl ? "latest_only" : "start_only"))
      out="zygov"; add("coverage",cov)
      nd=split("zygisk_launch_accepted zygisk_launch_vetoed zygisk_refresh_accepted zygisk_refresh_vetoed unlock_cold_lifts unlock_cold_extends unlock_cold_long unlock_cold_trims",keys," ")
      reset=0
      for (i=1;i<=nd;i++) {
        k=keys[i]; sv=SV[k]; lv=LV[k]
        if (hs && hl && sv ~ /^[0-9]+$/ && lv ~ /^[0-9]+$/ && lv+0 < sv+0) reset=1
      }
      for (i=1;i<=nd;i++) {
        k=keys[i]; sv=SV[k]; lv=LV[k]
        if (!reset && hs && hl && sv ~ /^[0-9]+$/ && lv ~ /^[0-9]+$/ && lv+0 >= sv+0) d=lv-sv
        else d="unknown"
        add(k "_start",hs && sv ~ /^[0-9]+$/ ? sv : "unknown")
        add(k "_latest",hl && lv ~ /^[0-9]+$/ ? lv : "unknown")
        add(k "_delta",d)
      }
      add("deltas",hs && hl && !reset ? "available" : (reset ? "counter_reset_or_restart" : "unavailable"))
      print out
    }
    function add(k,v) { if (v == "") v="unknown"; gsub(/[\t\r\n]/," ",v); out=out "\t" k "=" v }
  ' "$@" 2>/dev/null
fi

if [ -s "$_DIR/reboots.txt" ]; then
  awk -F'|' '!/^#/ && $1 ~ /^[0-9]+$/ {
      if ($6 ~ /^same_boot:/) { s++; if ($3 ~ /^[0-9]+$/) sd += $3; if ($6 == "same_boot:framework_restart") f++; next }
      n++; if ($3 ~ /^[0-9]+$/) d += $3
      m = $4; r = $5; gsub(/[\t=]/, " ", m); gsub(/[\t=]/, " ", r)
    } END { if (n > 0) printf "reboot\tn=%d\tdown_min=%d\tmod=%s\trom=%s\n", n, d / 60, m, r
            if (s > 0) printf "restart\tn=%d\tframework=%d\tgap_min=%d\n", s, f, sd / 60 }' "$_DIR/reboots.txt" 2>/dev/null
fi

# ----- meta2: device context (fix213, audit 8.1) ----------------------------------
# The page used to be device-blind, so no advice could know the device it talked about.
# All of it is in env.txt, written by the recorder when the capture started - reading it
# costs nothing extra. The module build is the one that RAN the capture, which is the
# honest answer to "which build was this day measured on".
if [ -f "$_DIR/env.txt" ]; then
  _m2() { sed -n "s/^$1:[[:space:]]*//p" "$_DIR/env.txt" 2>/dev/null | head -n 1 | tr -d '\t'; }
  # Plan C4: the anonymous install number (16 hex digits, random, made on the phone) when the
  # capture has one; "-" on captures written before it.
  _m2i="$(_m2 install_id | tr -dc '0-9a-f')"; [ "${#_m2i}" = 16 ] || _m2i=-
  printf 'meta2\tmodel=%s\tdevice=%s\tsoc=%s\trom=%s\tmod=%s\tinstall=%s\n' \
    "$(_m2 model)" "$(_m2 device)" "$(_m2 soc_model)" "$(_m2 oem_build)" "$(_m2 module_version)" "$_m2i"
  # Plan U5: the usual range of each key figure for this model, from the table that ships with
  # the module (made from the logs testers sent, by ASB-logs scripts/model_norms.py). No network.
  _nm_md="$(CDPATH= cd -- "$(dirname "$0")/../.." 2>/dev/null && pwd)"
  _nm_f="${ASB_MODEL_NORMS:-$_nm_md/config/asb_model_norms.tsv}"
  _nm_model="$(_m2 model | tr -cd 'A-Za-z0-9._+-')"
  if [ -n "$_nm_model" ] && [ -s "$_nm_f" ]; then
    awk -F'\t' -v m="$_nm_model" '!/^#/ && $1 == m && $2 ~ /^[a-z_]+$/ && $3 ~ /^[0-9]+$/ && $4 ~ /^-?[0-9.]+$/ && $6 ~ /^-?[0-9.]+$/ {
        printf "kpinorm\tid=%s\tn=%s\tlo=%s\tmed=%s\thi=%s\n", $2, $3, $4, $5, $6 }' "$_nm_f" 2>/dev/null
  fi
fi

# Direct cap readback observations already collected at finalization. These are snapshots,
# not unique writes: ok, ok (shell-applied) and ok_asb_* are all successful readbacks.
# The legacy "vendor" digest field is the external-override bucket: vendor clamps/raises
# and shell overrides belong there, never in the residual. These are observations, not an
# ASB failure or an energy outcome. Keep unknown future verdicts visible in "other".
if [ -s "$_DIR/cap_verify.txt" ]; then
  awk '/^policy[0-9]+ .* -> / {
    n++
    if ($0 ~ /-> ok( |$)/ || $0 ~ /-> ok_asb_/) ok++
    else if ($0 ~ /-> (DESYNC_vendor_(clamp|raised)|(DESYNC_)?shell_overridden_(up|down))/) vendor++
    else other++
  } END {
    if (n > 0) printf "capcheck\ttotal=%d\tok=%d\tvendor=%d\tother=%d\n", n, ok, vendor, other
  }' "$_DIR/cap_verify.txt" 2>/dev/null
fi

# ----- cover (screen on/off split, time-weighted) ---------------------------
# Same rule as the report writer: an interval counts as screen-on only when it started
# with the screen on and is no longer than five minutes - while suspended the recorder
# does not sample, so long gaps belong to screen-off time regardless.
_h_cover_line=""
if [ -s "$_DIR/battery_trace.txt" ]; then
  _h_cover_line="$(awk -F'|' '$1 ~ /^[0-9]+$/ {
      if (pe != "") { dt = $1 - pe; if (dt > 300 || ps != "1") off += dt; else on += dt }
      pe = $1; ps = $5
    } END {
      t = on + off
      if (t >= 600) printf "cover\ton_min=%d\toff_min=%d\ton_pct=%d\n", on / 60, off / 60, 100 * on / t
    }' "$_DIR/battery_trace.txt" 2>/dev/null)"
  [ -n "$_h_cover_line" ] && printf '%s\n' "$_h_cover_line"
fi

# ----- drain (off-charger windows only) --------------------------------------
# Charging rows have a negative drop and would cancel real drain out of the average.
# A continuous capture can cross the charger several times, so total_drop is a SUM of
# consumption over separate windows and may legitimately exceed 100. It is NOT the drop
# of one battery charge. Keep that sum for the normalized whole-capture rate, but project
# the latest window separately so the UI never has to present 181% as one lost charge.
#
# A phase not named charging* can still gain percentage when the cable was attached inside
# it (the raw report marks those rows). Such a mixed row is excluded completely: adding its
# negative delta would net charging energy against consumption, while keeping its duration
# would contaminate off-charger time. A level increase between rows also starts a new window.
# mA is the duration-weighted mean of trusted per-phase averages in eligible rows only.
if [ "$_HAVE_LEDGER" = "1" ]; then
  # fix213: the line is captured, not printed straight, so the history block at the end
  # can lift the headline figure for the trend without recomputing it.
  _h_drain_line="$(_cat_ledger | awk -F'\t' '
    function close_window() {
      if (!in_window) return
      latest_drop = window_drop; latest_sec = window_sec
      in_window = 0
    }
    /^#/ { next }
    NF >= 5 {
      charging = ($1 ~ /^charging/)
      d = $4 - $5; dur = $3 - $2
      if (charging) {
        close_window(); previous_end = -1
        next
      }
      if (dur <= 0) next
      if (d < 0) {
        close_window(); previous_end = $5
        next
      }
      if (in_window && previous_end >= 0 && $4 > previous_end) close_window()
      if (!in_window) {
        in_window = 1; window_drop = 0; window_sec = 0; segments++
      }
      drop += d; sec += dur
      window_drop += d; window_sec += dur
      # Phase drain (column 17: charge counter first) when the ledger has it; column 13, the
      # mean of awake-only current samples, only for a ledger written before it existed.
      dm = (NF >= 18) ? $17 + 0 : $13 + 0
      if (dm > 0) { ma += dm * dur; maw += dur }
      previous_end = $5
    }
    END {
      close_window()
      if (drop < 0) drop = 0
      if (sec > 0 && drop > 0)
        printf "drain\tpctph=%.1f\ttotal_drop=%d\thours=%.1f\tma=%d\tsegments=%d\tlatest_drop=%d\tlatest_hours=%.1f\tlatest_pctph=%.1f\n", \
          drop * 3600 / sec, drop, sec / 3600, (maw > 0 ? ma / maw : 0), segments, \
          latest_drop, latest_sec / 3600, (latest_sec > 0 ? latest_drop * 3600 / latest_sec : 0)
    }' 2>/dev/null)"
  [ -n "$_h_drain_line" ] && printf '%s\n' "$_h_drain_line"

  # ----- night (longest uninterrupted idle/sleep chain) ---------------------
  # Consecutive idle/sleep rows with at most two minutes between them are one stretch:
  # that is the number a user recognises as "how my phone did overnight". Reported only
  # from fifteen minutes up - shorter stretches say nothing about idle drain.
  # fix207: the same pass keeps the chain's detail - average current, mobile traffic,
  # peak CPU/skin temperatures, the wakeup-source peak - so the sheet can give the
  # night its own section ("потрачено за ночь, почему") instead of one bare rate.
  _h_night_line="$(_cat_ledger | awk -F'\t' '
    function flush() {
      if (in_c && cd > bd) {
        bd = cd; bdrop = cdrop; baw = (cawt > 0 ? caw / cawt : 0)
        bma = (cmaw > 0 ? cma / cmaw : 0); br = cr; bct = cct; bst = cst; bwp = cwp
        bs = cs; be = pe
      }
    }
    /^#/ { next }
    $1 == "idle" || $1 == "sleep" {
      dur = $3 - $2
      if (!(in_c && ($2 - pe) <= 120)) {
        flush()
        in_c = 1; cs = $2; cd = 0; cdrop = 0; caw = 0; cawt = 0
        cma = 0; cmaw = 0; cr = 0; cct = 0; cst = 0; cwp = 0
      }
      cdrop += ($4 - $5); cd = $3 - cs
      if (dur > 0) {
        caw += $12 * dur; cawt += dur
        dm = (NF >= 18) ? $17 + 0 : $13 + 0
        if (dm > 0) { cma += dm * dur; cmaw += dur }
      }
      cr += $14 + $15
      if (($6 + 0) > cct) cct = $6 + 0
      if (($7 + 0) > cst) cst = $7 + 0
      if (($11 + 0) > cwp) cwp = $11 + 0
      pe = $3
      next
    }
    { flush(); in_c = 0 }
    END {
      flush()
      if (bd >= 900) {
        printf "night\tdur_min=%d\tdrop=%d\tpctph=%.1f\tawake=%d\n", \
          bd / 60, bdrop, (bdrop > 0 ? bdrop * 3600 / bd : 0), baw
        printf "nightd\tma=%d\tradio_mib=%.1f\tcpu_t=%d\tskin_t=%d\twake_pk=%d\n", \
          bma, br / 1048576, bct, bst, bwp
        printf "nightw\t%d\t%d\n", bs, be
      }
    }' 2>/dev/null)"
  _h_night_win="$(printf '%s\n' "$_h_night_line" | sed -n 's/^nightw\t//p')"
  _h_night_line="$(printf '%s\n' "$_h_night_line" | grep -v '^nightw')"
  if [ -n "$_h_night_win" ] && [ -s "$_DIR/battery_trace.txt" ]; then
    _h_night_skin="$(awk -F'|' -v w="$_h_night_win" '
      BEGIN { split(w, b, "\t") }
      $1 ~ /^[0-9]+$/ && $1 >= b[1] && $1 <= b[2] && ($12 + 0) > 0 && ($10 + 0) > 0 {
        n++; if (($12 + 0) > m) m = $12 + 0; if (($10 + 0) > c) c = $10 + 0 }
      END { if (n >= 3) print c " " m }' "$_DIR/battery_trace.txt" 2>/dev/null)"
    if [ -n "$_h_night_skin" ]; then
      _h_night_cpu="${_h_night_skin%% *}"; _h_night_skin="${_h_night_skin##* }"
      _h_night_line="$(printf '%s\n' "$_h_night_line" | sed "s/\tcpu_t=[0-9]*\tskin_t=[0-9]*\t/\tcpu_t=$_h_night_cpu\tskin_t=$_h_night_skin\t/")"
    fi
  fi
  [ -n "$_h_night_line" ] && printf '%s\n' "$_h_night_line"
  # Android's own Doze time (doze_trace.tsv): over all screen-off stretches with a figure, and
  # over those inside the night above.
  if [ -s "$_DIR/doze_trace.tsv" ]; then
    awk -F'\t' -v w="$_h_night_win" '
      BEGIN { nw = split(w, b, "\t") }
      /^#/ || $4 !~ /^[0-9]+$/ || $5 !~ /^[0-9]+$/ || $3 + 0 <= 0 { next }
      { n++; s += $3; l += $4; d += $5; if ($5 + 0 > 0) dn++
        if (nw == 2 && $1 > b[1] && $1 <= b[2] + 2) { ns += $3; nl += $4; nd += $5 } }
      function pct(x, t,   v) { v = x / t / 10; return sprintf("%d", (v > 100 ? 100 : v) + 0.5) }
      END {
        if (!n) exit
        printf "doze\toff_min=%d\tlight=%s\tdeep=%s\tn=%d\tdeep_n=%d", s / 60, pct(l, s), pct(d, s), n, dn
        if (ns > 0) printf "\tnight_min=%d\tnight_light=%s\tnight_deep=%s", ns / 60, pct(nl, ns), pct(nd, ns)
        print ""
      }' "$_DIR/doze_trace.tsv" 2>/dev/null
  fi

  # ----- idlemax (worst screen-off awake share) -----------------------------
  # awake% is the share of a screen-off phase the phone spent NOT in suspend. A high
  # value on a long phase is the classic "something keeps waking it" signal.
  _cat_ledger | awk -F'\t' '
    /^#/ { next }
    ($1 == "idle" || $1 == "sleep" || $1 == "gap") && ($3 - $2) >= 300 {
      if (($12 + 0) > mx) { mx = $12 + 0; mp = $1; md = $3 - $2 }
    }
    # L12: the awake share over the WHOLE screen-off time (time-weighted), for the Screen off
    # tile next to the whole-screen-off rate; the night chain keeps its own figure.
    ($1 == "idle" || $1 == "sleep" || $1 == "gap") && $3 > $2 && $12 ~ /^[0-9]+(\.[0-9]+)?$/ { ow += ($3 - $2) * $12; ot += $3 - $2 }
    END {
      if (mx > 0) printf "idlemax\tawake=%d\tphase=%s\tdur_min=%d\n", mx, mp, md / 60
      if (ot >= 1800) printf "offawk\tawake=%d\tmin=%d\n", int(ow / ot + 0.5), ot / 60
    }' 2>/dev/null

  # ----- thermal peaks -------------------------------------------------------
  # test44 (OP15 capture): the body ("surface") column is the board when the governor found the
  # dedicated surface zone pinned (surface_source=zone_pinned) or had only a board zone. The board
  # is the PCB under the SoC: it read 40-53 C while the shell sensor (shell_frame, the vendor's own
  # body estimate) stayed at 33-39 C, and the report flagged "body above 40 C for 1 h 16 min".
  # Then the shell column stands for the body - if it carries at least ten readings.
  _h_sc=12
  # L12: any snapshot, not the newest one. A running capture re-rendered after each new snapshot
  # flipped between the board and the shell column, so the body peak changed from one render to
  # the next; once a capture saw the pinned zone it keeps the shell column.
  _h_ssrc="$(cat "$_DIR/after.txt" $(ls "$_DIR"/snapshot_*.txt 2>/dev/null | sort -r) "$_DIR/before.txt" 2>/dev/null |
    sed -n 's/^surface_source=//p' | grep -m1 -E '^(zone_pinned|board)$')"
  # Owner 12.12: before.txt said surface_source=zone and the governor pinned the zone only later,
  # so the running report showed "body 50 C, 27 min above 40" from the board and the stopped one
  # 37 C. A surface column that equals the board column in 80 % of rows is the board, whatever
  # the marker says.
  _h_sb="$( [ -s "$_DIR/battery_trace.txt" ] && awk -F'|' '$1 ~ /^[0-9]+$/ && ($11 + 0) > 20 && ($11 + 0) < 70 { n++; if ($12 != "" && $12 == $13) e++ }
    END { print n + 0, e + 0 }' "$_DIR/battery_trace.txt" 2>/dev/null)"
  _h_sbn="${_h_sb%% *}"; _h_sbe="${_h_sb##* }"
  case "$_h_sbn" in ''|*[!0-9]*) _h_sbn=0 ;; esac
  case "$_h_sbe" in ''|*[!0-9]*) _h_sbe=0 ;; esac
  if [ "$_h_sbn" -ge 10 ]; then
    case "$_h_ssrc" in
      zone_pinned|board) _h_sc=11 ;;
      *) [ $(( _h_sbe * 10 )) -ge $(( _h_sbn * 8 )) ] && _h_sc=11 ;;
    esac
    # Ace 6 (01.01): the surface zone is sys-therm-6, a thermistor on the board; it jumped to 41-49 C
    # with the CPU while the shell read 33-41, and the report counted the body above 40 C.
    grep -qhE '^surface_zone_type=sys-therm' "$_DIR/after.txt" "$_DIR"/snapshot_*.txt "$_DIR/before.txt" 2>/dev/null && _h_sc=11
  fi
  _h_trace_peak=""
  [ -s "$_DIR/battery_trace.txt" ] && _h_trace_peak="$(awk -F'|' -v sc="$_h_sc" '
    $1 ~ /^[0-9]+$/ && ($10 + 0) > 0 { n++; if (($10 + 0) > c) c = $10 + 0; if (($sc + 0) > s) s = $sc + 0 }
    END { if (n >= 10) printf "%d %d\n", c, s }' "$_DIR/battery_trace.txt" 2>/dev/null)"
  _h_thermal_line="$(_cat_ledger | awk -F'\t' -v tp="$_h_trace_peak" '
    /^#/ { next }
    ($3 - $2) <= 0 { next }
    { if (($6 + 0) > c) c = $6 + 0; if (($7 + 0) > s) s = $7 + 0 }
    END {
      if (tp != "") { split(tp, tv, " "); if ((tv[1] + 0) > 0) c = tv[1] + 0; if ((tv[2] + 0) > 0) s = tv[2] + 0 }
      if (c > 0 || s > 0) printf "thermal\tcpu=%d\tsurf=%d\n", c, s
    }' 2>/dev/null)"
  [ -n "$_h_thermal_line" ] && printf '%s\n' "$_h_thermal_line"

  # ----- heat detail (fix213, audit 8.3/К9) -----------------------------------
  # A peak alone does not say how LONG the phone ran hot, and the duration is what
  # costs battery and comfort: minutes at cpu>=45 / skin>=40, plus the phase that
  # saw the cpu peak, so the advice can name WHEN the day ran hot.
  # fix218: a "gap" is a sub-two-minute screen-off pause - it carries the heat of
  # whatever the phone was doing around it, so naming it "the hottest phase" tells
  # the user nothing (a field capture read "Hottest phase: Recording gap" while the
  # gap itself lasted three minutes). The peak is attributed to the hottest NAMED
  # phase; gap minutes still count in the durations. peak_c reports that phase's own
  # peak, so the sheet can show the number next to the name.
  _h_trace_heat=""
  [ -s "$_DIR/battery_trace.txt" ] && _h_trace_heat="$(awk -F'|' -v sc="$_h_sc" '
    $1 ~ /^[0-9]+$/ {
      if (($10 + 0) > 0) n++   # the same ten readings as the peak above, or the two lines use different sensors
      if (pe != "") {
        dt = $1 - pe
        if (dt > 0 && dt <= 300) {
          if (pc >= 45) {
            w += dt
            if (!warm) { episodes++; run = 0 }
            warm = 1; run += dt; if (run > longest) longest = run
          } else { warm = 0; run = 0 }
          if (ps >= 40) k += dt
        } else { warm = 0; run = 0 }
      }
      pe = $1; pc = $10 + 0; ps = $sc + 0
    }
    END { if (n >= 10) printf "%d %d %d %d\n", w / 60, k / 60, episodes, longest / 60 }' "$_DIR/battery_trace.txt" 2>/dev/null)"
  # One sample of one sensor makes the peak, and the sensor ASB reads sits elsewhere on every SoC.
  # Beside it: the temperature that 95 % of the screen-on readings stay under, and the zone the
  # hottest of them came from, so two models are not ranked by a single spike.
  _h_p95=""
  [ -s "$_DIR/battery_trace.txt" ] && _h_p95="$(awk -F'|' '
    $1 ~ /^[0-9]+$/ && $5 == "1" && $10 + 0 > 0 && $10 + 0 < 200 { t = int($10); n++; C[t]++
      if ($22 ~ /^[A-Za-z0-9_.-]+$/ && $22 != "none") Z[t, $22]++ }
    END { if (n < 60) exit
      for (t = 199; t > 0; t--) { c += C[t]; if (c > n * 0.05) break }
      for (k in Z) { split(k, a, SUBSEP); if (a[1] + 0 >= t) W[a[2]] += Z[k] }
      for (z in W) if (W[z] > m || (W[z] == m && z < b)) { m = W[z]; b = z }
      printf "\tp95=%d\tsensor=%s", t, (b == "" ? "-" : b) }' "$_DIR/battery_trace.txt" 2>/dev/null)"
  _cat_ledger | awk -F'\t' -v th="$_h_trace_heat" -v pq="$_h_p95" '
    /^#/ { next }
    ($3 - $2) <= 0 { next }
    {
      c = $6 + 0; s = $7 + 0; dur = ($3 - $2) / 60
      if (c > mc) { mc = c; mpa = $1 }
      if ($1 != "gap" && c > mcn) { mcn = c; mp = $1 }
      if (c >= 45) cm += dur
      if (s >= 40) sm += dur
    }
    END {
      if (th != "") { split(th, tv, " "); cm = tv[1] + 0; sm = tv[2] + 0; ce = tv[3] + 0; cl = tv[4] + 0 }
      if (mp == "") { mp = mpa; mcn = mc }
      if (mc > 0) printf "heat\tpeak_phase=%s\tpeak_c=%d\twarm_min=%d\tskin_min=%d\twarm_episodes=%d\twarm_run_min=%d%s\n", mp, mcn, cm, sm, ce, cl, pq
    }' 2>/dev/null

  # ----- radio traffic -------------------------------------------------------
  # Byte counters outgrow mksh 32-bit arithmetic, hence awk for the sum.
  # fix210: the idle/sleep share is split out (sradio) - mobile traffic while the screen
  # was OFF is background sync, one of the real causes of a restless idle, and the sheet
  # names it in the wake section instead of only in the day-wide total.
  _cat_ledger | awk -F'\t' '
    /^#/ { next }
    { rx += $14 + 0; tx += $15 + 0
      off = ($1 == "idle" || $1 == "sleep")
      if (off) { irx += $14 + 0; itx += $15 + 0 }
      if ($1 ~ /_scr$/ || $1 == "active" || $1 == "post_wake" || $1 == "gaming") { orx += $14 + 0; otx += $15 + 0 }
      # 14.12 (OP15): ~9 GiB in 30 min (a system update over 5G) was read as a day of traffic.
      # A run of rows at >= 50 MiB/min is one transfer; the largest run over 500 MiB is reported
      # on its own and kept out of the screen-off background figure.
      r = ($14 + $15) / 1048576; d = $3 - $2
      if (r >= 20 && (d <= 0 ? r >= 100 : r * 60 / d >= 50)) {
        if (!(cur > 0) || $2 > ce + 120) { cur = 0; coff = 0; cs = $2 }
        cur += r; ce = $3; if (off) coff += r
        if (cur > bm) { bm = cur; bs = cs; be = ce; boff = coff }
      } else if ($2 > ce + 120) cur = 0 }
    END {
      if (bm < 500) { bm = 0; boff = 0 }
      m = (rx + tx) / 1048576; if (m >= 0.1) printf "radio\tmib=%.1f\ton=%.1f\n", m, (orx + otx) / 1048576
      im = (irx + itx) / 1048576 - boff; if (im >= 0.1) printf "sradio\tmib=%.1f\n", im
      if (bm > 0) printf "bulk\tmib=%.0f\tmin=%d\tat=%d\toff_mib=%.0f\n", bm, int((be - bs + 59) / 60), bs, boff
    }' 2>/dev/null
fi

# The dump taken at the stop is the freshest one; a capture stopped in the morning has no hourly one.
_rn_f="$_DIR/netstats_uid_end.txt"
[ -s "$_rn_f" ] && [ ! "$_DIR/netstats_uid_latest.txt" -nt "$_rn_f" ] || _rn_f="$_DIR/netstats_uid_latest.txt"
if [ -s "$_rn_f" ] && [ -n "${_fs0:-}" ]; then
  _rn_out="$(awk -v A="$_fs0" -v MAP="$_DIR/uid_map.txt" '
      BEGIN { while ((getline ln < MAP) > 0) { split(ln, f, " "); if (f[1] != "") NAME[f[1] + 0] = f[2] } close(MAP) }
      NR == 1 && /epoch=[0-9]+/ { z = $0; sub(/.*epoch=/, "", z); sub(/[^0-9].*/, "", z); Z = z + 0 }
      /\{uid=[0-9]+,package=/ {
        s = $0
        while (match(s, /\{uid=[0-9]+,package=[^}]+\}/)) {
          t = substr(s, RSTART, RLENGTH); u = t; sub(/.*uid=/, "", u); sub(/,.*/, "", u)
          n = t; sub(/^.*package=/, "", n); sub(/\}.*/, "", n)
          if (!((u + 0) in NAME)) NAME[u + 0] = n
          s = substr(s, RSTART + RLENGTH)
        }
      }
      /^UID stats:/ { sec = 1; next }
      /^[A-Za-z][A-Za-z ]*:/ { sec = 0; CUR = ""; next }
      sec && /uid=[0-9]+[ \t]+set=/ {
        CUR = ""
        if ($0 ~ /type=0[,}]/ && $0 ~ /tag=0x0([^0-9a-f]|$)/) { u = $0; sub(/.*uid=/, "", u); sub(/[ \t].*/, "", u); CUR = u + 0 }
        next
      }
      sec && CUR != "" && /st=[0-9]+[ \t]+rb=[0-9]+/ {
        st = $0; sub(/.*st=/, "", st); sub(/[ \t].*/, "", st)
        rb = $0; sub(/.*rb=/, "", rb); sub(/[ \t].*/, "", rb)
        tb = $0; sub(/.*tb=/, "", tb); sub(/[ \t].*/, "", tb)
        if (st + 7200 > A && (Z == 0 || st < Z)) {
          BY[CUR] += rb + tb; TOT += rb + tb
          if (FIRST == "" || st < FIRST) FIRST = st + 0
        }
      }
      END {
        if (TOT < 1048576) exit
        since = (FIRST > A) ? FIRST : A
        printf "rnet\ttot=%.1f\tsince=%d\n", TOT / 1048576, since
        for (i = 0; i < 4; i++) {
          best = ""; bv = 0
          for (u in BY) if (BY[u] + 0 > bv) { bv = BY[u] + 0; best = u }
          if (best == "" || bv < 8388608) break
          p = ((best + 0) in NAME) ? NAME[best + 0] : ((best + 0) < 10000 ? "system" : "uid " best)
          gsub(/[\t=]/, " ", p)
          printf "rapp\tpkg=%s\tmib=%.1f\n", p, bv / 1048576
          delete BY[best]
        }
      }' "$_rn_f" 2>/dev/null)"
  if [ -n "$_rn_out" ]; then
    _rn_s="$(printf '%s\n' "$_rn_out" | sed -n 's/^rnet\t.*since=\([0-9]*\).*/\1/p')"
    _rn_h="$(date -d "@$_rn_s" '+%H:%M' 2>/dev/null || date -r "$_rn_s" '+%H:%M' 2>/dev/null)"
    printf '%s\n' "$_rn_out" | sed "s/^\(rnet\t.*\tsince=\)[0-9]*/\1${_rn_h:-?}/"
  fi
fi
# Owner 24.12: "LTE + 5G NSA in 5 of 5 checks - two radios powered" came from overrideNetwork=
# NR_NSA alone, which is the status-bar icon rule: three of those checks were taken while 5G
# was out of the allowed mask. In NSA the data RAT and the serving cell stay LTE, so only a
# carrier line can tell. A check is NSA only with one in the same snapshot: nrState=CONNECTED,
# an NR entry in the physical channel list (mNetworkType=NR) or a valid NR signal (ssRsrp=-N).
# "No 5G carrier" needs a line that says so: another nrState, or a channel list without NR.
#   nsa   = a 5G carrier recorded next to the LTE anchor       sa = data on NR itself
#   lte   = LTE without a 5G carrier; noleg of them showed the 5G icon all the same
#   icon  = 5G icon shown and no carrier line in the snapshot: not recorded either way
# The ratev lines (the epoch of a check that recorded 5G in use) stay inside the script, for the
# LTE-hold minutes below.
_rat_ev=""
if [ -s "$_DIR/network_trace.txt" ]; then
  _rat_out="$(awk '
       function civ(y, mo, d, hh, mi, ss,   yy, era, yoe, doy, doe) {
         yy = y - (mo <= 2 ? 1 : 0); era = int(yy / 400); yoe = yy - era * 400
         doy = int((153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5) + d - 1
         doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
         return (era * 146097 + doe - 719468) * 86400 + hh * 3600 + mi * 60 + ss
       }
       function flush() {
         if (have) {
           n++
           if (isa) sa++
           else if (leg) nsa++
           else if (ico && !ev) icon++
           else if (ilte || ico) { lte++; if (ico) noleg++ }
           if (at > 0 && (isa || leg)) printf "ratev\t%d\n", at
         }
         have = 0; isa = 0; leg = 0; ico = 0; ev = 0; ilte = 0
       }
       /^===== NETWORK / {
         flush(); at = 0
         if (match($0, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z/)) {
           t = substr($0, RSTART, RLENGTH)
           at = civ(substr(t, 1, 4) + 0, substr(t, 6, 2) + 0, substr(t, 9, 2) + 0, substr(t, 12, 2) + 0, substr(t, 15, 2) + 0, substr(t, 18, 2) + 0)
         }
         next
       }
       /^  data_rat: / {
         if (have) flush()
         have = 1
         if ($0 ~ /network=NR([^_]|$)/) isa = 1
         else if ($0 ~ /network=LTE/) ilte = 1
         if ($0 ~ /overrideNetwork=NR_(NSA|ADVANCED)/) ico = 1
       }
       /nrState=[A-Z_]+/ { ev = 1; if ($0 ~ /nrState=CONNECTED/) leg = 1 }
       /(mN|n)etworkType=[A-Z0-9_]+/ { ev = 1; if ($0 ~ /(mN|n)etworkType=NR([^_A-Za-z]|$)/) leg = 1 }
       /mRat=[0-9]+/ { ev = 1; if ($0 ~ /mRat=20([^0-9]|$)/) leg = 1 }
       /ssRsrp ?= ?-[0-9]+/ { ev = 1; leg = 1 }
       END { flush(); if (n > 0) printf "rat\tnsa=%d\tsa=%d\tlte=%d\tof=%d\ticon=%d\tnoleg=%d\n", nsa, sa, lte, n, icon, noleg }' "$_DIR/network_trace.txt" 2>/dev/null)"
  _rat_ev="$(printf '%s\n' "$_rat_out" | awk -F'\t' '$1 == "ratev" { printf "%s ", $2 }')"
  printf '%s\n' "$_rat_out" | awk -F'\t' '$1 == "rat"'
fi
if [ -s "$_DIR/battery_trace.txt" ]; then
  awk -F'|' '$1 == "epoch" { for (i = 1; i <= NF; i++) C[$i] = i; next }
    $1 ~ /^[0-9]+$/ && ("screen" in C) && ("bat_mA" in C) && ("rmnet_rx" in C) && ("rmnet_tx" in C) {
      # A failed read leaves the counter cells empty; that is not a counter at zero.
      if ($(C["rmnet_rx"]) !~ /^[0-9]+$/ || $(C["rmnet_tx"]) !~ /^[0-9]+$/) { pe = ""; next }
      b = $(C["rmnet_rx"]) + $(C["rmnet_tx"]); s = $(C["screen"]); ma = $(C["bat_mA"]) + 0
      if (ma >= 100000) ma = ma / 1000
      if (pe != "" && $1 - pe > 0 && $1 - pe <= 200 && ps == "1" && s == "1" && b >= pb && ma > 0) {
        r = (b - pb) / ($1 - pe)
        if (r < 5120) { lo += ma; ln++ } else if (r >= 51200) { hi += ma; hn++ }
      }
      pe = $1; ps = s; pb = b
    }
    END { if (ln >= 20 && hn >= 20) printf "netma\tlo=%d\tlo_n=%d\thi=%d\thi_n=%d\n", lo / ln, ln, hi / hn, hn }' "$_DIR/battery_trace.txt" 2>/dev/null
fi
if [ -f "$_DIR/_full_day_report.txt" ]; then
  _bt_line="$(awk '
    /^link drops \(ACL disconnects\): [0-9]+ - / {
      n = $5; l = $0; sub(/.*lost link \(timeout\): /, "", l); sub(/,.*/, "", l)
      r = $0; sub(/.*ended by the headset: /, "", r); sub(/,.*/, "", r)
      o = $0; sub(/.*ended by this phone: /, "", o); sub(/,.*/, "", o)
      acl = "acl=" n "\tlost=" l + 0 "\tby_dev=" r + 0 "\tby_phone=" o + 0
    }
    /^media drops: [0-9]+ / {
      m = $3; w = $0; sub(/.*whole device \(call profile too\): /, "", w); sub(/;.*/, "", w)
      med = "media=" m + 0 "\twhole=" w + 0
    }
    END { if (acl != "" || med != "") printf "%s%s%s\n", acl, (acl != "" && med != "" ? "\t" : ""), med }' "$_DIR/_full_day_report.txt" 2>/dev/null)"
  _bt_st=0
  # L12: a stop counts only after 5 s or more of playing (or with no start seen before it). The
  # OP15 day said "the music stopped 120 times" - mostly notification and key sounds under 5 s.
  [ -s "$_DIR/bt_lifecycle_stack_evidence.tsv" ] && _bt_st="$(awk -F'\t' '$1 ~ /^[0-9]+$/ {
      if ($0 ~ /A2dpStateMachine: Connected: started playing/) st = $1
      else if ($0 ~ /A2dpStateMachine: Connected: stopped playing/) { if (st == "" || $1 - st >= 5) n++; st = "" }
    } END { print n + 0 }' "$_DIR/bt_lifecycle_stack_evidence.tsv" 2>/dev/null)"
  case "$_bt_st" in ''|*[!0-9]*) _bt_st=0 ;; esac
  if [ -n "$_bt_line" ] || [ "$_bt_st" -gt 0 ]; then
    # The media profile also goes away when the case is closed or the car is left, and those are
    # most of the drops. A listener is interrupted when the sound goes and comes back: the same
    # device within three minutes, and not because someone asked for it on the phone. Everything
    # else is the end of a session. A lost-link reason does not settle it - a car that switches
    # off times out the same way - so it is not used here. Every drop of the report is counted;
    # only the list below stops at four.
    _bt_sum="$(awk '/^media-profile drops in the Bluetooth service history/ { t = 1; next }
         t && /^  [0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]/ {
           n++; g = -1
           if (match($0, /back after [0-9]+m[0-9]+s/)) { split(substr($0, RSTART + 11, RLENGTH - 12), a, "m"); g = a[1] * 60 + a[2] }
           else if (match($0, /back after [0-9]+s/)) g = substr($0, RSTART + 11, RLENGTH - 12) + 0
           if (g >= 0 && g <= 180 && $0 !~ /asked for on th(e|is) phone/) k++
           next
         }
         t { exit }
         END { if (n) printf "\tinterrupt=%d\tsession_end=%d", k, n - k }' "$_DIR/_full_day_report.txt" 2>/dev/null)"
    printf 'bt\t%s%sstreams=%s%s\n' "$_bt_line" "$([ -n "$_bt_line" ] && printf '\t')" "$_bt_st" "$_bt_sum"
    awk '/^media-profile drops in the Bluetooth service history/ { t = 1; next }
         t && /^  [0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]/ {
           who = ($0 ~ /asked for on th(e|is) phone|turned off on the phone|by this phone/) ? "phone" : "stack"
           whole = ($0 ~ /call profile dropped with it/) ? 1 : 0
           back = ($0 ~ /not back within/) ? 0 : 1
           printf "btdrop\tat=%s %s\twho=%s\twhole=%d\tback=%d\n", $1, substr($2, 1, 5), who, whole, back
           c++; if (c >= 4) exit; next
         }
         t { exit }' "$_DIR/_full_day_report.txt" 2>/dev/null
  fi
fi
# Sound lost to underruns (audio_xrun.tsv), one row per route. Only the growth of the same track
# between two snapshots counts: a track seen for the first time may have lost its frames before the
# capture. ms = lost frames at the track's own rate; an app that pauses its stream without stopping
# it adds to them as well, so this is an upper bound for audible gaps. lean_* = the stretches in
# which every governor sample (fsm_media_trace.tsv) was LIGHT_IDLE or DEEP_IDLE.
if [ -s "$_DIR/audio_xrun.tsv" ]; then
  _axf=/dev/null; [ -s "$_DIR/fsm_media_trace.tsv" ] && _axf="$_DIR/fsm_media_trace.tsv"
  awk '
    /^#/ { next }
    FILENAME != ARGV[2] { split($0, q, "|"); if (q[4] != "" && q[4] != "-") { m++; T[m] = q[1] + 0; L[m] = (q[4] ~ /^(LIGHT|DEEP)_IDLE$/) } next }
    { split($0, q, "\t")
      if (q[10] !~ /^[0-9]+$/) { hidden++; next }
      k = q[2] SUBSEP q[6] SUBSEP q[8]; r = q[4]
      if ((k in F) && R[k] == r && q[10] + 0 >= F[k] && q[1] + 0 > E[k]) {
        lean = 0; seen = 0
        for (i = 1; i <= m; i++) if (T[i] > E[k] && T[i] <= q[1] + 0) { seen++; if (L[i]) lean++ }
        lean = (seen > 0 && lean == seen)
        d = q[10] - F[k]; ms = (q[9] + 0 > 0) ? d * 1000 / q[9] : 0
        if (!(r in N)) order[++nr] = r
        N[r] += 0; if (d > 0) N[r]++; M[r] += ms
        if (!((r, E[k], q[1]) in once)) { once[r, E[k], q[1]] = 1; S[r] += q[1] - E[k]; if (lean) LS[r] += q[1] - E[k] }
        if (lean) { if (d > 0) LN[r]++; LM[r] += ms }
      }
      F[k] = q[10] + 0; E[k] = q[1] + 0; R[k] = r }
    END {
      for (i = 1; i <= nr; i++) { r = order[i]
        printf "axrun\troute=%s\tmin=%d\tn=%d\tms=%.1f\tlean_min=%d\tlean_n=%d\tlean_ms=%.1f\n", r, S[r] / 60, N[r], M[r], LS[r] / 60, LN[r], LM[r] }
      if (!nr && hidden) print "axrun\tnot_exposed=1"
    }' "$_axf" "$_DIR/audio_xrun.tsv" 2>/dev/null
fi
# Bluetooth codec / sample-rate timeline, the KRILIKD + KriZygisk stack and kernel sleep
# (asb_log_stack.sh): rows btcodec, stackx, ksusp and ktomb, computed from the capture's own files.
_lks_here="$(CDPATH= cd -- "$(dirname "$0")" 2>/dev/null && pwd)"
if [ -r "$_lks_here/asb_log_stack.sh" ]; then ( . "$_lks_here/asb_log_stack.sh" && lks_digest "$_DIR" ); fi
_lte_snaps="$(for _sf in "$_DIR"/before.txt "$_DIR"/snapshot_*.txt "$_DIR"/reboot_*.txt; do
  [ -s "$_sf" ] || continue
  _se=0; case "$_sf" in */before.txt) _se=0 ;; *) _se="$(basename "$_sf" .txt | tr -dc '0-9')" ;; esac
  printf '%s %s\n' "${_se:-0}" "$_sf"
done | sort -n | awk '{ print $2 }')"
if [ -n "$_lte_snaps" ]; then
  awk -F= '
    /^battery_hold_(kept|released|testing)=[0-9]+$/ { k = $1; sub(/^battery_hold_/, "", k); v[k] = $2 + 0 }
    /^thermal_spike_(holds|last_c|last_peer_hi|last_peer_n)=[0-9]+$/ { t[$1] = $2 + 0 }
    END {
      if (("kept" in v) && ("released" in v) && ("testing" in v) && v["kept"] + v["released"] + v["testing"] > 0)
        printf "bhold\tkept=%d\treleased=%d\ttesting=%d\n", v["kept"], v["released"], v["testing"]
      if ("thermal_spike_holds" in t)
        printf "tspike\tholds=%d\tlast_c=%d\tpeer_hi=%d\tpeer_n=%d\n", t["thermal_spike_holds"], t["thermal_spike_last_c"], t["thermal_spike_last_peer_hi"], t["thermal_spike_last_peer_n"]
    }' "$(printf '%s\n' "$_lte_snaps" | tail -n 1)" 2>/dev/null
  printf '%s\n' "$_lte_snaps" | while IFS= read -r _sf; do
    awk '/^  lte_screenoff status:/ { t = 1; next }
         t && /^    [a-z_]+=/ { l = $0; sub(/^ +/, "", l); k = l; sub(/=.*/, "", k); v = l; sub(/^[^=]*=/, "", v); V[k] = v; next }
         t { exit }
         END { if ("enabled" in V) printf "%s %s %s %s %s %s %s %s %s\n", V["enabled"], V["light"], V["applies"] + 0, V["lte_minutes"] + 0, V["light_watch"] + 0, V["unsupported"] + 0, V["quiet_windows"] + 0, V["stamp"] + 0, (V["applied"] == 1 ? 1 : 0) }' "$_sf" 2>/dev/null
  done | awk -v ev="$_rat_ev" '
    # Owner 24.12: "LTE chosen 0 times, 2 h 39 min on LTE" - a record kept across a reboot while
    # 5G was allowed. The lever counts by its record; where a network check taken with a snapshot
    # that says "applied" recorded 5G in use, the record was not in force, and the minutes it
    # then counts for that stretch are left out (not_held_min), until the record goes or LTE is
    # applied again. No such check: as before.
    function on5g(t,   i) { for (i = 1; i <= ne; i++) if (ET[i] + 0 >= t - 60 && ET[i] + 0 <= t + 180) return 1; return 0 }
    BEGIN { ne = split(ev, ET, " ") }
    NF >= 7 { n++; if (n == 1) { a0 = $3; m0 = $4; q0 = $7; s0 = $8 + 0 }
      else { if ($4 - pm > 0 && bad) nm += $4 - pm
             if ($9 != 1 || $3 != a1) bad = 0 }
      if ($9 == 1 && $8 + 0 > 0 && on5g($8 + 0)) bad = 1
      pm = $4; en = $1; li = $2; a1 = $3; m1 = $4; q1 = $7; s1 = $8 + 0; if ($5 == 1) w++; if ($6 == 1) us = 1 }
    END { if (n >= 2 && (en == 1 || li == 1)) {
            lm = m1 - m0 - nm; if (lm < 0) lm = 0
            # A restore closes a stretch that may have begun before the first snapshot: never more than the log itself.
            if (s0 > 0 && s1 > s0 && lm > int((s1 - s0) / 60)) lm = int((s1 - s0) / 60)
            printf "lte\ten=%d\tlight=%d\tapplies=%d\tlte_min=%d\twatch=%d\tsnaps=%d\tunsup=%d\tquiet=%d%s\n", en, li, a1 - a0, lm, w, n, us, q1 - q0, (nm > 0 ? sprintf("\tnot_held_min=%d", nm) : "") } }'
fi

# Recent scroll-hold verdicts are already event-driven governor output.  Republish
# at most the last six; never start a collector or invent a verdict for a missing log.
if [ -s "$_DIR/governor.log.session" ]; then
  awk '
    /battery_hold: .* - (kept|released|a scroll run|full test)/ {
      line = $0; sub(/^.*battery_hold: /, "", line)
      app = line; sub(/ - .*/, "", app); gsub(/[\t\r\n]/, " ", app)
      state = "inconclusive"
      if (line ~ /: kept$/ || line ~ /: helps scrolling/) state = "kept"
      else if (line ~ /does not help/) state = "released"
      without = "-"; with = "-"
      if (line ~ /janky [0-9.]+% without, [0-9.]+% with/) {
        rates = line; sub(/^.*janky /, "", rates)
        without = rates; sub(/%.*/, "", without)
        with = rates; sub(/^[^,]*, /, "", with); sub(/%.*/, "", with)
      }
      n++; apps[n] = app; states[n] = state; wo[n] = without; wi[n] = with
    }
    END { start = n > 6 ? n - 5 : 1
      for (i = start; i <= n; i++)
        printf "bhv\tapp=%s\tstate=%s\twithout=%s\twith=%s\n", apps[i], states[i], wo[i], wi[i]
    }' "$_DIR/governor.log.session" 2>/dev/null
fi

# ----- wakelocks (top apps by held time) -------------------------------------
# Primary source: the per-uid delta the recorder maintains during the capture, mapped to
# package names. Fallback: the human report's own "top tag" table, so the sheet still has
# names for a capture made by an older recorder that never wrote the delta files.
_wl_out=""
if [ -s "$_DIR/.wl_uid_delta" ]; then
  _wl_out="$(awk -v MAP="$_DIR/.uid_package_map.tsv" '
      BEGIN { while ((getline l < MAP) > 0) { split(l, a, "|"); if (a[1] != "") pkg[a[1]] = a[2] } close(MAP) }
      NF >= 2 { s = $2 + 0; if (s > 0) { p = (($1) in pkg) ? pkg[$1] : "uid " $1; tot[p] += s } }
      END { for (p in tot) printf "%d\t%s\n", tot[p], p }
    ' "$_DIR/.wl_uid_delta" 2>/dev/null | sort -rn | head -n 5 | \
    awk -F'\t' '{ printf "wl\tpkg=%s\tsec=%d\n", $2, $1 }')"
fi
if [ -z "$_wl_out" ] && [ -f "$_DIR/_full_day_report.txt" ]; then
  _wl_out="$(awk '/^ *[0-9]+m [0-9]+s / {
      m = $1; sub(/m$/, "", m); s = $2; sub(/s$/, "", s)
      printf "%d\t%s\n", m * 60 + s, $3
    }' "$_DIR/_full_day_report.txt" 2>/dev/null | sort -rn | head -n 5 | \
    awk -F'\t' '{ printf "wl\tpkg=%s\tsec=%d\n", $2, $1 }')"
fi
if [ -n "$_wl_out" ]; then
  printf '%s\n' "$_wl_out"
else
  printf 'wl\tnone=1\n'
fi

# ----- live wakelock holders (fix206) -----------------------------------------
# The per-uid delta only moves when batterystats counts - and it counts nothing while
# charging, and sometimes nothing at all over a whole capture (owner's log: awake 30%
# at night, delta flat, the sheet then claimed "no wakelocks - great" while the phone
# plainly had holders). The report's LIVE WAKELOCK HOLDERS section samples the power
# manager directly, so it sees holders regardless. Up to three rows, as listed.
if [ -f "$_DIR/_full_day_report.txt" ]; then
  # V66 test34: only the exact holder row is a holder. The section's own summary line, printed
  # when nothing qualified ("no partial wakelock held in 10% of the samples or for 10 minutes
  # at a stretch"), also contains "held in" and became a lock named after the sentence (pct=10,
  # min=0) in a tester's report. It now yields one wlivenone row with the sample count instead.
  awk '/LIVE WAKELOCK HOLDERS/ { t = 1; next }
       t && /^----- / { t = 0 }
       t && /^screen-off samples: [0-9]+$/ { ns = $3 + 0; next }
       t && /^unreadable power dumps: [0-9]+/ { nu = $4 + 0; next }
       t && /^[ ]+no partial wakelock held in / { none = 1; next }
       t && /^[ ]+held in +[0-9]+% of samples, longest hold +[0-9]+ min  / {
         # "  held in  23% of samples, longest hold    9 min  TAG  (pkg)"
         line = $0
         pct = line; sub(/.*held in[ ]*/, "", pct); sub(/%.*/, "", pct)
         mn  = line; sub(/.*longest hold[ ]*/, "", mn); sub(/[^0-9].*/, "", mn)
         tag = line; sub(/.*min[ ]+/, "", tag)
         pkg = ""
         if (tag ~ /\(/) {
           pkg = tag; sub(/^[^(]*\(/, "", pkg); sub(/\).*/, "", pkg)
           sub(/[ ]*\(.*/, "", tag)
         }
         kind = "lock"
         if (tag ~ /^\*sync\*\// || tag ~ /^\*job\*r?\/@SyncManager@/) {
           kind = "sync"; au = tag
           sub(/^\*sync\*\//, "", au); sub(/^\*job\*r?\/@SyncManager@/, "", au); sub(/\/.*/, "", au)
           if (au ~ /^com\.android\.(contacts|calendar)$/ || au ~ /^com\.google\.android\.gms\./) { n = split(au, seg, "."); au = seg[n] }
           tag = au
         } else if (tag ~ /^\*job\*r?\/#[^#]+#/) {
           kind = "worker"; sub(/^\*job\*r?\/#/, "", tag); sub(/#.*/, "", tag)
           n = split(tag, seg, "."); tag = seg[n]
         } else if (tag ~ /^\*job\*/) {
           kind = "job"; sub(/^\*job\*r?\//, "", tag)
           n = split(tag, seg, "/"); if (n > 1) tag = seg[n]
         } else if (tag ~ /^\*alarm\*?\//) {
           kind = "alarm"; sub(/^\*alarm\*?\//, "", tag)
           n = split(tag, seg, "/"); if (n > 1) tag = seg[n]
         } else {
           n = split(tag, seg, "/"); if (n > 1) tag = seg[n]
         }
         sub(/^\.+/, "", tag)
         if (pkg ~ /^system uid/) pkg = ""
         gsub(/[\t=]/, " ", tag); gsub(/[\t=]/, " ", pkg)
         gsub(/^[ ]+|[ ]+$/, "", tag)
         if (tag != "" && pct + 0 >= 3 && !((kind SUBSEP tag SUBSEP pkg) in seen)) {
           seen[kind, tag, pkg] = 1
           printf "wlive\ttag=%s\tpct=%d\tmin=%d\tpkg=%s\tkind=%s\tn=%d\n", tag, pct, mn, pkg, kind, ns
           c++; if (c >= 3) exit
         }
         next
       }
       t && NF == 0 { t = 0 }
       END {
         # L12: a tenth or more of the dumps unreadable (335 of 434 on the OP15) - "no proven
         # holder" is then only what the readable part shows, and the row says so.
         u = (nu * 10 >= ns + nu) ? nu : 0
         if (!c && ((none && ns > 0) || u > 0)) printf "wlivenone\tsamples=%d%s\n", ns, u ? "\tunread=" u : ""
       }' "$_DIR/_full_day_report.txt" 2>/dev/null
fi

# ----- wake causes by occurrence (fix210) ---------------------------------------
# The per-uid held-time delta above is a DURATION counter: it stays flat while charging
# and on several ROM builds simply never moves. "Nothing recorded" then sat next to a
# restless idle and the sheet could not name a single cause - while the capture's own
# wakelock report had them, counted by occurrence:
#   TOP PARTIAL WAKELOCK HOLDERS:  "  x54   taken  *alarm*"   (each = one partial hold)
#   TOP ALARM / WAKEUP SOURCES:    "  x18    *walarm*:tag"    (each = one scheduled wakeup)
# Counts, not seconds - but "the alarm manager fired 54 times over a restless night" IS
# the answer to "what kept waking it", and it exists even when every duration is zero.
if [ -f "$_DIR/_wakelock_report.txt" ]; then
  awk '/TOP PARTIAL WAKELOCK HOLDERS/ { t = 1; next }
       t && /^-----/ { t = 0; next }
       t && $1 ~ /^x[0-9]+$/ && $2 == "taken" {
         n = $1; sub(/^x/, "", n)
         tag = ""
         for (i = 3; i <= NF; i++) tag = (tag == "" ? $i : tag " " $i)
         gsub(/[\t=]/, " ", tag); gsub(/^[ ]+|[ ]+$/, "", tag)
         if (tag != "" && n + 0 >= 3) {
           printf "wlt\ttag=%s\tn=%d\n", tag, n
           c++; if (c >= 5) exit
         }
       }' "$_DIR/_wakelock_report.txt" 2>/dev/null
  awk '/TOP ALARM \/ WAKEUP SOURCES/ { t = 1; next }
       t && /^-----/ { t = 0; next }
       t && $1 ~ /^x[0-9]+$/ && $2 ~ /^\*walarm\*:/ {
         n = $1; sub(/^x/, "", n)
         tag = ""
         for (i = 2; i <= NF; i++) tag = (tag == "" ? $i : tag " " $i)
         sub(/^\*walarm\*:/, "", tag)
         gsub(/[\t=]/, " ", tag); gsub(/^[ ]+|[ ]+$/, "", tag)
         if (tag != "" && n + 0 >= 2) {
           printf "wla\ttag=%s\tn=%d\n", tag, n
           c++; if (c >= 4) exit
         }
       }' "$_DIR/_wakelock_report.txt" 2>/dev/null
  # 14.12 (OP15): 2973 failed suspends were read as "alarmtimer" (the last failed device), while
  # the kernel's own abort reasons named modem data 1993 times. ab_* = sleeps called off, wk_* = resumes.
  awk '/-- kernel wake_reason/ { t = 1; next }
       t && !/^  x[0-9]+ +"/ { if (seen) exit; next }
       t {
         seen = 1; n = $1; sub(/^x/, "", n); l = $0; sub(/^[^"]*"/, "", l); sub(/"[^"]*$/, "", l)
         c = "other"
         if (l ~ /hs_uart|bt_host_wake|bluetooth|btfmslim/) c = "bt"
         else if (l ~ /IPA_|[0-9] ipa$|qrtr|rmnet|smp2p-modem|modem|mpss/) c = "modem"
         else if (l ~ /wlan|cnss|WLAN|wcnss|qcom_rx_wakelock/) c = "wifi"
         else if (l ~ /alarmtimer|rtc/) c = "alarm"
         else if (l ~ /pwrkey|gpio_keys|touch|fts_|goodix/) c = "input"
         if (l ~ /^Abort:/) { ab[c] += n; at += n } else { wk[c] += n; wt += n }
       }
       END { if (at + wt > 0) printf "wsub\tab_total=%d\tab_modem=%d\tab_alarm=%d\tab_wifi=%d\tab_bt=%d\tab_other=%d\twk_total=%d\twk_modem=%d\twk_alarm=%d\twk_wifi=%d\twk_bt=%d\n", at, ab["modem"], ab["alarm"], ab["wifi"], ab["bt"], ab["other"] + ab["input"], wt, wk["modem"], wk["alarm"], wk["wifi"], wk["bt"] }' "$_DIR/_wakelock_report.txt" 2>/dev/null
fi
# Kernel wake sources by the time they were active while the screen was off. The abort reasons
# above name only what was pending when a suspend was tried; a source held active stops Android
# from trying at all and logs no abort. The recorder already brackets every screen-off stretch
# with a read of /sys/class/wakeup (wake_kernel_delta.tsv, S and W rows). Only stretches of half
# an hour or more on battery count: a stretch ends at the first tick that sees the screen on, up
# to a slow poll late, so a short one is mostly the touch and display work of the wake itself.
# The recorder's own source, and the two that stand for userspace wakelocks (their holders are
# the wl/wlive rows), are left out. A source needs a minute and a percent of the time to be named.
if [ -s "$_DIR/wake_kernel_delta.tsv" ]; then
  awk -F'\t' '
    $1 == "S" { if ($8 == "battery" && $4 ~ /^[0-9]+$/ && $4 + 0 >= 1800 && $9 ~ /^[0-9]+$/) { ok[$2] = 1; sd += $4 }; next }
    $1 == "W" && ($2 in ok) && $7 ~ /^[0-9]+$/ {
      if ($3 == "" || $3 ~ /^asb_logkit_/ || $3 ~ /^SuspendControl\./ || $3 ~ /^PowerManagerService\./) next
      ms[$3] += $7; st[$3]++
    }
    END {
      if (sd <= 0) exit
      for (k = 1; k <= 4; k++) {
        m = ""
        for (n in ms) if (!(n in out) && ms[n] >= 60000 && ms[n] >= sd * 10 && (m == "" || ms[n] > ms[m] || (ms[n] == ms[m] && n < m))) m = n
        if (m == "") break
        out[m] = 1
        # The same subsystem rule as the abort reasons (wsub).
        c = "other"
        if (m ~ /hs_uart|bt_host_wake|bluetooth|btfmslim/) c = "bt"
        else if (m ~ /IPA_|qrtr|rmnet|smp2p-modem|modem|mpss/) c = "modem"
        else if (m ~ /wlan|cnss|WLAN|wcnss|qcom_rx_wakelock/) c = "wifi"
        else if (m ~ /alarmtimer|rtc/) c = "alarm"
        p = int(ms[m] / 10 / sd); if (p > 100) p = 100
        nm = m; gsub(/[=\t]/, "_", nm)
        printf "wkh\tsrc=%s\theld_s=%d\tpct_off=%d\tstretches=%d\tcls=%s\n", nm, ms[m] / 1000, p, st[m], c
      }
    }' "$_DIR/wake_kernel_delta.tsv" 2>/dev/null
fi
# V67-test7: what the Wi-Fi chip woke the phone for (network_trace.txt, one row a snapshot; none is
# taken through the night, so the longest gap is the night). A counter that went down is a restart.
[ -f "$_DIR/network_trace.txt" ] && awk '
  /^===== NETWORK/ { t = $0; sub(/^.*T/, "", t); split(t, h, ":"); at = h[1] * 3600 + h[2] * 60 + h[3]; next }
  /^  multicast_active: / { act = $0; sub(/^[^:]*: */, "", act); gsub(/[{} ]/, "", act); gsub(/=[0-9]+/, "", act); next }
  /^  wifi_wake: / {
    split("", v); for (i = 2; i < NF; i += 2) v[$i] = $(i + 1)
    if (n++) {
      g = at - pt; if (g < 0) g += 86400
      r = 0; for (k in v) if (v[k] + 0 < p[k] + 0) r = 1
      split("", d); for (k in v) { d[k] = r ? v[k] + 0 : v[k] - p[k]; s[k] += d[k] }
      if (g > gm) { gm = g; split("", b); for (k in d) b[k] = d[k] }
    }
    split("", p); for (k in v) p[k] = v[k]; pt = at
  }
  END { if (n > 1) printf "wwake\tuni=%d\tmc=%d\tbc=%d\tfw=%d\tcmd=%d\tgap_min=%d\tgap_uni=%d\tgap_mc=%d\tgap_bc=%d\tgap_fw=%d\tact=%s\n",
      s["rxUnicast"], s["rxMulticast"], s["rxBroadcast"], s["totalDriverFwLocalWake"], s["totalCmdEventWake"], gm / 60,
      b["rxUnicast"], b["rxMulticast"], b["rxBroadcast"], b["totalDriverFwLocalWake"], (act == "" ? "-" : act) }' "$_DIR/network_trace.txt" 2>/dev/null

# The night's wakes in one row (night_wakes.txt: the recorder's snapshot half a minute after a
# screen-off stretch of 30 minutes or more, before an epoch closes and at a stop). Report only.
#   nwake  off_min=<n> per_h=<x.x|-> fail_h=<x.x|-> power=<battery|charger|mixed|unknown>
#          wifi_pct=<n|->  share of the stretch's resume reasons that name the Wi-Fi chip
#          uni_pct=<n|->   unicast share of the chip's data wakes since the snapshot before
#          attr=<0|1> top_uid= top_app= top_port= top_proto= top_n= ev=   (attr=0: this ROM marks no wakeup packets)
#          src=<wake|epoch_close|stop>  text=<the same in words>
# The longest stretch is the night. per_h = successful suspends per hour of it: every one of
# them is the phone going to sleep after something woke it.
if [ -s "$_DIR/night_wakes.txt" ]; then
  _nw_nt="$_DIR/network_trace.txt"; [ -f "$_nw_nt" ] || _nw_nt=/dev/null
  awk -v NT="$_nw_nt" '
    function kv(l, k,   r) { r = l; if (!sub(".* " k "=", "", r) && !sub("^" k "=", "", r)) return ""; sub(/ .*/, "", r); return r }
    function ww(l, V,   i, m, f) { split("", V); m = split(l, f, " "); for (i = 2; i < m; i += 2) V[f[i]] = f[i + 1] }
    BEGIN {
      # The chip counters at each post-night snapshot against the snapshot before it.
      while ((getline l < NT) > 0) {
        if (l ~ /^===== NETWORK/) { pn = (l ~ /\[postnight\]/) ? l : ""; sub(/^.*\] /, "", pn); sub(/ .*/, "", pn); continue }
        if (l !~ /^  wifi_wake: /) continue
        ww(l, v)
        if (pn != "" && hv) {
          r = 0; for (k in v) if (v[k] + 0 < p[k] + 0) r = 1
          dt[pn] = r ? v["totalRxDataWake"] + 0 : v["totalRxDataWake"] - p["totalRxDataWake"]
          du[pn] = r ? v["rxUnicast"] + 0 : v["rxUnicast"] - p["rxUnicast"]
        }
        split("", p); for (k in v) p[k] = v[k]; hv = 1
      }
    }
    /^===== POSTNIGHT/ { b++; src[b] = $3; gsub(/[^a-z_]/, "", src[b]); iso[b] = $4; next }
    !b { next }
    /^stretch: off_epoch=/ { off[b] = kv($0, "off_s") + 0; ok[b] = kv($0, "suspend_ok"); fl[b] = kv($0, "suspend_fail"); pw[b] = kv($0, "power"); next }
    /^wake_reason: / { wn[b] = (kv($0, "window") == "stretch") ? kv($0, "n") + 0 : 0; next }
    /^  x[0-9]+ +"/ { if (wn[b] > 0 && $0 ~ /wlan|cnss|WLAN|wcnss|qcom_rx_wakelock/) { c = $1; sub(/^x/, "", c); wf[b] += c }; next }
    /^wakeup_events: / { ev[b] = $2 + 0; next }
    /^wakeup_event: / { if (!(b in tn)) { tn[b] = kv($0, "n"); tu[b] = kv($0, "uid"); ta[b] = kv($0, "app"); tp[b] = kv($0, "src_port"); if (tp[b] == "-") tp[b] = kv($0, "dst_port"); tr[b] = kv($0, "proto") }; next }
    END {
      # The first block of a stretch is the one taken at its end (an epoch close repeats it later).
      for (i = 1; i <= b; i++) if (off[i] >= 1800 && (!m || off[i] > off[m])) m = i
      if (!m) exit
      ph = (ok[m] ~ /^[0-9]+$/) ? sprintf("%.1f", ok[m] * 3600 / off[m]) : "-"
      fh = (fl[m] ~ /^[0-9]+$/) ? sprintf("%.1f", fl[m] * 3600 / off[m]) : "-"
      wp = (wn[m] > 0) ? sprintf("%d", 100 * wf[m] / wn[m]) : "-"
      up = (iso[m] in dt && dt[iso[m]] > 0) ? sprintf("%d", 100 * du[iso[m]] / dt[iso[m]]) : "-"
      # The event buffer outlives the per-interface totals (Android clears those when it
      # uploads them), so a listed event is what makes the sender attributable.
      at = (m in tn) ? 1 : 0
      t = "night wakes: " (ph == "-" ? "rate not recorded" : sprintf("%d per hour", ph + 0.5))
      if (pw[m] == "charger" || pw[m] == "mixed") t = t " (on the charger" (pw[m] == "mixed" ? " for a part" : "") ")"
      if (up != "-") t = t ", Wi-Fi unicast " up " %"
      if (at && tu[m] + 0 < 0) t = t sprintf(", most marked packets had no owning uid (not an app socket): %d of the last %d", tn[m], ev[m])
      else if (at) t = t sprintf(", top uid %s (%s) port %s: %d of the last %d marked packets", tu[m], ta[m], tp[m], tn[m], ev[m])
      else t = t ", sender not attributable on this ROM"
      gsub(/\t/, " ", t)
      printf "nwake\toff_min=%d\tper_h=%s\tfail_h=%s\tpower=%s\twifi_pct=%s\tuni_pct=%s\tattr=%d\ttop_uid=%s\ttop_app=%s\ttop_port=%s\ttop_proto=%s\ttop_n=%s\tev=%s\tsrc=%s\ttext=%s\n", \
        off[m] / 60, ph, fh, (pw[m] == "" ? "unknown" : pw[m]), wp, up, at, (at ? tu[m] : "-"), (at ? ta[m] : "-"), (at ? tp[m] : "-"), (at ? tr[m] : "-"), (at ? tn[m] : "-"), (at ? ev[m] : "-"), (src[m] == "" ? "-" : src[m]), t
    }' "$_DIR/night_wakes.txt" 2>/dev/null
fi

# 14.12: recommendations applied from an earlier report (the WebUI writes them with the rates they
# were based on); the report compares those rates with this capture's.
for _rj in "$_DIR/rec_journal.tsv" "${ASB_REC_JOURNAL:-/data/adb/asb/rec_journal.tsv}"; do
  [ -s "$_rj" ] || continue
  tail -n 12 "$_rj" 2>/dev/null | awk -F'\t' 'NF >= 7 && $1 ~ /^[0-9]+$/ && $2 ~ /^[a-z0-9_]+$/ && $3 ~ /^[A-Za-z0-9_.+-]*$/ && $4 ~ /^[A-Za-z0-9_.+-]+$/ {
    printf "recj\tat=%s\tkey=%s\tfrom=%s\tto=%s\tnight=%.1f\ton=%.1f\toff=%.1f\n", $1, $2, $3, $4, $5 + 0, $6 + 0, $7 + 0 }'
  break
done

# 14.12: what the night modem wakeup gate matched on its last pass (0/0 = nothing gateable here).
for _lg in "$_DIR/lpm_gate_result" "${ASB_LPM_GATE_RESULT:-/data/adb/asb/lpm_gate_result}"; do
  [ -s "$_lg" ] || continue
  head -n 1 "$_lg" 2>/dev/null | awk '{ a = ""; n = ""; f = ""; t = ""
    for (i = 1; i <= NF; i++) { split($i, kv, "=")
      if (kv[1] == "action" && kv[2] ~ /^[a-z]+$/) a = kv[2]; else if (kv[1] == "wakeup_nodes" && kv[2] ~ /^[0-9]+$/) n = kv[2]
      else if (kv[1] == "net_ifaces" && kv[2] ~ /^[0-9]+$/) f = kv[2]; else if (kv[1] == "ts" && kv[2] ~ /^[0-9]+$/) t = kv[2] }
    if (a != "" && n != "" && f != "") printf "lpmg\taction=%s\tnodes=%s\tifaces=%s\tat=%s\n", a, n, f, t }'
  break
done

# ----- per-profile drain attribution (fix206) -----------------------------------
# battery_trace field 4 is the active profile at every sample, so a day spent switching
# profiles (the tester who ran all of them, night on performance) can be split per
# profile without config_changes. Same interval rule as cover: an interval belongs to
# the profile at its start, counts only when not longer than five minutes, and only
# positive drops count (charging would fake a negative "drain"). Emitted only when two
# or more profiles actually ran - a one-profile day has nothing to compare.
if [ -s "$_DIR/battery_trace.txt" ]; then
  awk -F'|' '$1 ~ /^[0-9]+$/ {
      p = $4; if (p == "") p = "unknown"
      seen[p] = 1
      if (pe != "") {
        dt = $1 - pe
        if (dt > 0 && dt <= 300) {
          d = pb - $6
          if (ps == "1") { on[pp] += dt; if (d > 0) od[pp] += d }
          else           { off[pp] += dt; if (d > 0) fd[pp] += d }
        }
      }
      pe = $1; pp = p; ps = $5; pb = $6
    } END {
      np = 0
      for (p in seen) if ((on[p] + off[p]) >= 120) { np++; ord[np] = p }
      if (np >= 2) {
        # most time first, insertion-order bubble (np <= 8 in practice)
        for (i = 1; i <= np; i++) for (j = i + 1; j <= np; j++)
          if (on[ord[j]] + off[ord[j]] > on[ord[i]] + off[ord[i]]) {
            t = ord[i]; ord[i] = ord[j]; ord[j] = t
          }
        if (np > 8) np = 8
        for (i = 1; i <= np; i++) {
          p = ord[i]
          op = (on[p]  > 0 && od[p] > 0) ? od[p] * 3600 / on[p]  : 0
          fp = (off[p] > 0 && fd[p] > 0) ? fd[p] * 3600 / off[p] : 0
          printf "prof\tname=%s\ton_min=%d\toff_min=%d\ton_pctph=%.1f\toff_pctph=%.1f\n", \
            p, on[p] / 60, off[p] / 60, op, fp
        }
      }
    }' "$_DIR/battery_trace.txt" 2>/dev/null
fi

# ----- screen on/off drain split (fix207) ---------------------------------------
# "Самый долгий простой 0.7 %/ч, а Монитор пишет Экран выкл 1.3 %/ч": three different
# windows, three right answers. The night figure is ONE deep-sleep-heavy chain; the
# Monitor meter averages clean stretches of an hour or more, WITHOUT music; this split
# is the whole ledger - the same classification the report writer uses (screen-on:
# *_scr, active, gaming, post_wake, charging_active), charging and gap excluded, only
# positive drops count. The sheet shows all three, so the numbers stop contradicting.
# Same awk pass emits the per-phase table (fix207): every phase's time, signed drop
# (negative = charge gained) and drain rate - the detailed breakdown section.
if [ "$_HAVE_LEDGER" = "1" ]; then
  # 13R (24.12): "idle 4.4 %/h" was the sum of pieces of 2-7 min right after screen-off; the one
  # piece of 16 min read 0.47 %/h. Idle is rated on pieces that can show it: idle/sleep rows in
  # a row, counted from 10 min after the screen went off, outside the first hour after a boot
  # recorded in the capture, 30 min or longer (idleq). The charger never counts: its rows end
  # a piece.
  # 15R (24.12): the displayed percent lags with the screen off and catches up after the wake,
  # so percent steps book idle drain to the screen (9.0 against 6.5 %/h by the charge counter).
  # Rows whose drain came from the counter (drainSrc cc) are summed apart (ccsum); the second
  # pass uses them only when the counter agrees with the displayed percent over the capture.
  _idb="$(awk -F'|' '!/^#/ && $1 ~ /^[0-9]+$/ { printf "%s ", $1 }' "$_DIR/reboots.txt" 2>/dev/null)"
  _cat_ledger | awk -F'\t' -v boots="$_idb" '
    function piece_end() {
      if (qs >= 1800) { iqs += qs; iqd += qd; iqcs += qcs; iqcm += qcm; iqn++ }
      if (qs > iql) iql = qs
      qs = 0; qd = 0; qcs = 0; qcm = 0; inp = 0
    }
    BEGIN { nb = split(boots, B, " ") }
    /^#/ { next }
    NF >= 5 {
      ph = $1; dd = $3 - $2; d = $4 - $5
      if (dd <= 0) next
      dur[ph] += dd; drop[ph] += d; seen[ph] = 1
      cc = (NF >= 18 && $18 == "cc" && $17 ~ /^[0-9]+$/) ? $17 * dd / 3600 : -1
      if (cc >= 0) { ccs[ph] += dd; ccm[ph] += cc }
      scron = (ph ~ /_scr$/ || ph == "active" || ph == "gaming" || ph == "post_wake" || ph == "charging_active")
      if (scron || sos == "") sos = scron ? 0 : $2
      else if (sos == 0) sos = $2
      if (ph == "idle" || ph == "sleep") {
        a = $2; if (sos > 0 && sos + 600 > a) a = sos + 600
        for (i = 1; i <= nb; i++) if (B[i] + 0 <= $3 && B[i] + 3600 > a) a = B[i] + 3600
        if (a < $3) { f = ($3 - a) / dd; qs += $3 - a; if (d > 0) qd += d * f; if (cc >= 0) { qcs += $3 - a; qcm += cc * f } }
        inp = 1; nid++
      } else if (inp) piece_end()
      if (cc >= 0 && ph !~ /^charging/ && ph != "gap") {
        cas += dd; cam += cc; cap += d
        if (ph == "active" || ph == "post_wake") { cus += dd; cum += cc }
        else if (ph ~ /game|video/ || (ph ~ /^audio/ && ph ~ /_scr$/)) { cms += dd; cmm += cc }
        else if (ph == "idle" || ph == "sleep") { cis += dd; cim += cc }
      }
      if (ph ~ /^charging/ || ph == "gap") next
      if (ph ~ /_scr$/ || ph == "active" || ph == "gaming" || ph == "post_wake") {
        on += dd; if (d > 0) ond += d
      } else {
        off += dd; if (d > 0) offd += d
        if (ph == "idle" || ph == "sleep") { idl += dd; if (d > 0) idd += d }
        else if (ph ~ /^audio_/) mus += dd
      }
    }
    END {
      if (on >= 300 || off >= 300)
        printf "scr\ton_pctph=%.1f\toff_pctph=%.1f\ton_min=%d\toff_min=%d\tidle_pctph=%.1f\tidle_min=%d\tmusic_min=%d\n", \
          (on > 0 && ond > 0 ? ond * 3600 / on : 0), \
          (off > 0 && offd > 0 ? offd * 3600 / off : 0), on / 60, off / 60, \
          (idl > 0 && idd > 0 ? idd * 3600 / idl : 0), idl / 60, mus / 60
      if (inp) piece_end()
      if (nid) printf "idleq\tmin=%d\tdrop=%.2f\tpieces=%d\tlongest_min=%d\tcc_s=%d\tcc_mah=%.1f\n", iqs / 60, iqd, iqn, iql / 60, iqcs, iqcm
      if (cas > 0) printf "ccsum\tall_s=%d\tall_mah=%.1f\tall_pts=%d\tuse_s=%d\tuse_mah=%.1f\tmedia_s=%d\tmedia_mah=%.1f\tidle_s=%d\tidle_mah=%.1f\n", cas, cam, cap, cus, cum, cms, cmm, cis, cim
      np = 0
      for (p in seen) if (dur[p] >= 120) { np++; ord[np] = p }
      for (i = 1; i <= np; i++) for (j = i + 1; j <= np; j++)
        if (dur[ord[j]] > dur[ord[i]]) { t = ord[i]; ord[i] = ord[j]; ord[j] = t }
      if (np > 10) np = 10
      for (i = 1; i <= np; i++) {
        p = ord[i]
        r = (drop[p] > 0) ? drop[p] * 3600 / dur[p] : 0
        # A short phase is one or two percent steps, 0 or 30 %/h at random; the charge counter
        # gives its current when it covered four fifths of the phase. A phase that ended higher
        # than it began had a charger in it: no drain to name.
        ma = (p !~ /^charging/ && drop[p] >= 0 && ccs[p] >= 0.8 * dur[p]) ? int(ccm[p] * 3600 / ccs[p] + 0.5) : 0
        printf "phase\tname=%s\tmin=%d\tdrop=%d\tpctph=%.1f%s\n", p, dur[p] / 60, drop[p], r, (ma > 0 ? "\tma=" ma : "")
      }
    }' 2>/dev/null
fi

# Screen-off rows of the kernel sleep trace with the charger left out (the ledger's charging
# phases): seconds, successful suspends, time asleep and awake. A row pair counts by its middle.
# Column 3 is the display state at the tick before the row, where the row's interval begins
# (lk_kstate_tick), so one "off" marks a screen-off interval - the same rule as the recorder's
# own digest. Asking for "off" on two rows running lost the first interval of every stretch.
if [ -s "$_DIR/kstate_trace.tsv" ]; then
  _sbc=""
  [ "$_HAVE_LEDGER" = "1" ] && _sbc="$(_cat_ledger | awk -F'\t' '!/^#/ && $1 ~ /^charging/ && $3 > $2 { printf "%s:%s ", $2, $3 }' 2>/dev/null)"
  awk -F'\t' -v chg="$_sbc" '
    function num(v) { return v ~ /^[0-9]+$/ }
    BEGIN { nc = split(chg, C, " "); for (i = 1; i <= nc; i++) { split(C[i], x, ":"); CA[i] = x[1] + 0; CB[i] = x[2] + 0 } }
    /^#/ { next }
    { n++; e = $1 + 0
      if (n > 1 && $2 == pb && $3 == "off" && e > pe) {
        m = (e + pe) / 2; oc = 0
        for (i = 1; i <= nc; i++) if (m >= CA[i] && m < CB[i]) { oc = 1; break }
        if (oc) cs += e - pe
        else { off += e - pe
          if (num($9) && num(p9) && $9 + 0 >= p9 + 0) ok += $9 - p9
          if (num($5) && num(p5) && num($6) && num(p6) && $5 + 0 >= p5 + 0 && $6 + 0 >= p6 + 0) { sl += $5 - p5; aw += $6 - p6; ht = 1 } }
      }
      pb = $2; pe = e; p5 = $5; p6 = $6; p9 = $9 }
    END { if (n > 1) printf "sleepb\toff_s=%d\tok=%d\tsleep_s=%s\tawake_s=%s\tchg_s=%d\n", off, ok, (ht ? int(sl / 1000) : "-"), (ht ? int(aw / 1000) : "-"), cs }' "$_DIR/kstate_trace.tsv" 2>/dev/null
fi

# Boundary-observed activity components for expensive screen-on phases. These are
# correlations for inspection, not per-activity energy measurements or freeze advice.
if [ -s "$_DIR/phase_activity.tsv" ]; then
  awk -F'\t' '
    NF >= 8 && $1 ~ /^(active|post_wake)$/ && $4 ~ /^[0-9]+$/ && $4 >= 300 &&
      $5 ~ /^[0-9]+$/ && $6 ~ /^[0-9]+([.][0-9]+)?$/ && $6 + 0 >= 8 {
      a = ($7 ~ /^[A-Za-z0-9_.]+\/[A-Za-z0-9_.$-]+$/ && length($7) <= 255) ? $7 : "unknown"
      b = ($8 ~ /^[A-Za-z0-9_.]+\/[A-Za-z0-9_.$-]+$/ && length($8) <= 255) ? $8 : "unknown"
      printf "appact\tphase=%s\tmin=%d\tdrop=%s\tpctph=%s\tstart=%s\tend=%s\n", $1, $4 / 60, $5, $6, a, b
      if (++n >= 5) exit
    }' "$_DIR/phase_activity.tsv" 2>/dev/null
fi

# ----- kernel wakelock holders on the charger (fix207) ---------------------------
# batterystats counts no app wakelock while charging; the report lists the KERNEL
# holders it sampled instead ("kernel holder on the charger: rx_wake_lock 343 min").
# They explain a warm phone on a wireless pad - surface them in the wake section.
if [ -f "$_DIR/_full_day_report.txt" ]; then
  awk '/kernel holder on the charger:/ {
         line = $0; sub(/.*charger:[ ]*/, "", line)
         mn = line; sub(/[ ]*min$/, "", mn); sub(/.*[ ]/, "", mn)
         sub(/[ ]+[0-9]+ min$/, "", line)
         tag = line; gsub(/[\t=]/, " ", tag); gsub(/^[ ]+|[ ]+$/, "", tag)
         if (tag != "" && mn ~ /^[0-9]+$/ && mn + 0 >= 1) {
           printf "kwk\ttag=%s\tmin=%d\n", tag, mn
           c++; if (c >= 3) exit
         }
       }' "$_DIR/_full_day_report.txt" 2>/dev/null
fi

# The module this digest belongs to: its shipped defaults fill a key the snapshot leaves out.
_MD="$(CDPATH= cd -- "$(dirname "$0")/../.." 2>/dev/null && pwd)"

# ----- charging sessions (fix206) -------------------------------------------------
# The user on 5W wireless all day gained 62% across nearly 400 minutes of charging and
# the old sheet said nothing about it. Ledger rows are charging_idle/charging_active;
# sessions are contiguous rows with at most two minutes between them.
if [ "$_HAVE_LEDGER" = "1" ]; then
  _cat_ledger | awk -F'\t' '
    /^#/ { next }
    $1 ~ /^charging/ {
      dur = $3 - $2; g = $5 - $4
      if (dur > 0) { tot += dur; if (g > 0) gain += g }
      if (pe == "" || ($2 - pe) > 120) sess++
      pe = $3
    }
    END {
      if (tot >= 300) printf "chg\tmin=%d\tgain=%d\tsess=%d\n", tot / 60, gain, sess
    }' 2>/dev/null
fi
# What the time on the charger did to the battery: minutes held at 100 % and the longest of them
# in one go, the peak temperature, minutes at 40 C or more, the cycle count. An interval counts
# by the row that opens it; a hole over ten minutes is unplugged time or a stopped recorder. A
# reading the phone does not give is left out. limit is the night ceiling during the capture.
if [ -s "$_DIR/charge_trace.txt" ]; then
  _ncl=""
  if [ -s "$_DIR/settings_snapshot.tsv" ]; then
    _ncl="$(awk -F'\t' '$1 == "governor" && $2 == "night_charge_enable" { v = $3 } END { print v }' "$_DIR/settings_snapshot.tsv" 2>/dev/null)"
    [ -n "$_ncl" ] || _ncl="$(grep -E '^[[:space:]]*night_charge_enable=' "${ASB_CFG_SHIPPED:-$_MD/config/governor.conf.shipped}" 2>/dev/null | tail -n 1 | sed 's/^[^=]*=//; s/#.*//' | tr -d ' \t\r')"
  fi
  awk -F'|' -v lim="${_ncl:--}" '
    $1 !~ /^[0-9]+$/ || NF < 18 { next }
    { e = $1 + 0; g = (pe != "" && e > pe && e - pe <= 600) ? e - pe : 0
      tot += g
      if (g && pf) { full += g; run += g; if (run > best) best = run } else run = 0
      if (g && ph) hot += g
      t = ($11 ~ /^[0-9]+$/ && $11 + 0 > 0) ? $11 + 0 : 0
      if (t > pk) pk = t
      if ($18 ~ /^[0-9]+$/ && $18 + 0 > 0) cyc = $18
      pe = e; pf = ($3 == "Full" || $8 == "100"); ph = (t >= 400) }
    END {
      if (tot >= 300) printf "chgh\tmin=%d\tfull_min=%d\trun_min=%d\tpeak_c=%s\thot_min=%s\tcycles=%s\tlimit=%s\n", tot / 60, full / 60, best / 60, \
        (pk ? sprintf("%.1f", pk / 10) : "-"), (pk ? int(hot / 60) : "-"), (cyc != "" ? cyc : "-"), lim
    }' "$_DIR/charge_trace.txt" 2>/dev/null
fi

# ----- native crashes inside the capture window ------------------------------
# Window start: the first ledger row (the ledger leads with a "# ..." comment - skip it),
# else derived from the elapsed time, else - for a capture that is RUNNING but has
# written neither the ledger nor the interim report yet (the first snapshot lands after
# fifteen minutes) - the capture's own launch time, stamped on the lock's pid file
# (fix204). Only when nothing is known at all does the window reach back 24h. Without
# the launch-time step a fresh capture counted tombstones from BEFORE it started at
# minute 0 (a com.oplus.screenshot crash from an earlier screenshot), and that count then
# "disappeared" the moment the first ledger row landed - the crash list must not change
# under the user's eyes.
_start=""
if [ -s "$_LEDGER" ]; then
  _start="$(awk -F'\t' '!/^#/ { print $2; exit }' "$_LEDGER" 2>/dev/null)"
fi
case "$_start" in
  ''|*[!0-9]*)
    if [ -n "$_el" ]; then
      _start=$(( $(date +%s) - _el * 60 ))
    elif [ "$_process_alive" = "1" ]; then
      _start="$(stat -c %Y "$_LOCK/pid" 2>/dev/null || date -r "$_LOCK/pid" +%s 2>/dev/null)"
      case "$_start" in ''|*[!0-9]*) _start="$(date +%s)" ;; esac
    else
      _start=$(( $(date +%s) - 86400 ))
    fi ;;
esac
_tdir="${ASB_TOMBSTONE_DIR:-/data/tombstones}"
_cn=0; _ca=0; _cl=""; _clt=0
if [ -d "$_tdir" ]; then
  for _f in "$_tdir"/tombstone_[0-9][0-9]; do
    [ -f "$_f" ] || continue
    _mt="$(stat -c %Y "$_f" 2>/dev/null || date -r "$_f" +%s 2>/dev/null || echo 0)"
    case "$_mt" in ''|*[!0-9]*) _mt=0 ;; esac
    [ "$_mt" -lt "$_start" ] && continue
    _cn=$((_cn + 1))
    # Match the full recorder's evidence boundary: an ASB path in a memory map only
    # says that the process loaded/mapped something, not that ASB code crashed it.
    _dcmd="$(grep -m1 '^Cmdline:' "$_f" 2>/dev/null)"
    _dbt="$(awk '/^backtrace:/ { b = 1; next } b && /^[[:space:]]*$/ { exit } b' "$_f" 2>/dev/null)"
    if printf '%s\n%s\n' "$_dcmd" "$_dbt" | grep -qE 'asbdsp|asb_dsp_attach|AutoSystemBoost|/data/adb/asb/'; then
      _ca=$((_ca + 1))
    fi
    if [ "$_mt" -gt "$_clt" ]; then
      _clt="$_mt"
      _cl="$(grep -m1 '^Cmdline:' "$_f" 2>/dev/null | sed 's/^Cmdline:[ ]*//' | awk '{ print $1 }' | cut -c1-60)"
    fi
  done
fi
# The crash time lets the user place it ("that was when I took the screenshot") instead
# of wondering who crashed and why - the sheet shows "latest: proc, HH:MM".
_clh=""
if [ "$_clt" -gt 0 ] 2>/dev/null; then
  _clh="$(date -d "@$_clt" '+%H:%M' 2>/dev/null || date -r "$_clt" '+%H:%M' 2>/dev/null)"
fi
printf 'crash\tcount=%d\tasb=%d\tlatest=%s\tltime=%s\n' "$_cn" "$_ca" "${_cl:-none}" "${_clh:-}"

# ----- SystemUI restarts ------------------------------------------------------
_sn=0
if [ -f "$_DIR/sysui_restarts.txt" ]; then
  _sn="$(grep -c '^===== SYSTEMUI RESTART' "$_DIR/sysui_restarts.txt" 2>/dev/null)"
fi
case "$_sn" in ''|*[!0-9]*) _sn=0 ;; esac
# Only a restart with a crash verdict counts toward stability; a system kill or theme change is no crash.
# V67-test6: a restart of the whole framework is not a SystemUI crash either (its verdict says so,
# and four of five in the field logs were soft restarts with no crash behind them). It counts only
# with a system_server crash or watchdog in the dropbox within ten minutes of it.
_sx="$(awk '
  function mins(d, t,   a) { split(t, a, ":"); return d == "" ? -1 : a[1] * 60 + a[2] }
  /^===== SYSTEMUI RESTART / { day = $4; at = mins($4, $5); ev = 0; vd = 0; next }
  day != "" && $1 == day && $3 ~ /^system_server_(crash|native_crash|watchdog)$/ { m = mins($1, $2); if (m - at <= 10 && at - m <= 10) ev = 1 }
  /^verdict: / && !vd { vd = 1
    if ($0 ~ /^verdict: no SystemUI crash/) next
    if ($0 ~ /^verdict: the whole Android framework restarted/ && !ev) next
    n++ }
  END { print n + 0 }' "$_DIR/sysui_restarts.txt" 2>/dev/null)"
case "$_sx" in ''|*[!0-9]*) _sx=0 ;; esac
_sf="$(grep -c '^verdict: the whole Android framework restarted' "$_DIR/sysui_restarts.txt" 2>/dev/null)"
case "$_sf" in ''|0|*[!0-9]*) _sf="" ;; *) _sf="$(printf '\tfw=%d' "$_sf")" ;; esac
printf 'sysui\tcount=%d\tcrash=%d%s\n' "$_sn" "$_sx" "$_sf"
if [ "$_sn" -gt 0 ] 2>/dev/null; then
  _ss="$(grep -c '^verdict: no SystemUI crash - restarted after .* written from a shell' "$_DIR/sysui_restarts.txt" 2>/dev/null)"
  case "$_ss" in ''|*[!0-9]*) _ss=0 ;; esac
  [ "$_ss" -gt 0 ] && printf 'sysuiset\tn=%d\n' "$_ss"
  awk '
    function pkgof(line,   l, p) {
      l = line; sub(/.*\/data\/app\//, "", l)
      if (l ~ /^~~/) sub(/^[^\/]*\//, "", l)
      p = l; sub(/[-\/].*/, "", p)
      return p
    }
    function addhook(n) {
      gsub(/^[ \t]+|[ \t]+$/, "", n); gsub(/[\t=]/, " ", n)
      if (n == "" || length(n) > 40 || (n in seen) || nh >= 3) return
      seen[n] = 1; nh++; hooks = hooks (hooks == "" ? "" : ", ") n
    }
    function civ(y, mo, d, hh, mi, ss,   yy, era, yoe, doy, doe) {
      yy = y - (mo <= 2 ? 1 : 0); era = int(yy / 400); yoe = yy - era * 400
      doy = int((153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5) + d - 1
      doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
      return (era * 146097 + doe) * 86400 + hh * 3600 + mi * 60 + ss
    }
    function tsfull(x) { return civ(substr(x, 1, 4) + 0, substr(x, 6, 2) + 0, substr(x, 9, 2) + 0, substr(x, 12, 2) + 0, substr(x, 15, 2) + 0, substr(x, 18, 2) + 0) }
    function tslog(x) { return civ(ry, substr(x, 1, 2) + 0, substr(x, 4, 2) + 0, substr(x, 7, 2) + 0, substr(x, 10, 2) + 0, substr(x, 13, 2) + 0) }
    function near(t) { return (rt > 0 && rt - t <= 300 && rt - t >= -60) }
    function flush() {
      if (!inb) return
      p = (vip != "") ? vip : ((ip != "" && dfresh && (dproc == 1 || (dproc < 0 && bm))) ? ip : "")
      if (p != "") cnt[p]++
    }
    /^===== SYSTEMUI RESTART/ {
      flush(); inb = 1; dn = 0; bm = 0; ip = ""; vip = ""; dproc = -1; dfresh = 0; rt = 0
      if ($4 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ && $5 ~ /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/) { rt = tsfull($4 " " $5); ry = substr($4, 1, 4) + 0 }
      next
    }
    /^--- dropbox system_app_native_crash/ { dn = 1; next }
    dn && /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9] system_app_native_crash/ { ip = ""; dproc = -1; dfresh = near(tsfull($1 " " $2)); next }
    /^--- / { dn = 0; next }
    /^verdict: / {
      dn = 0
      if ($0 ~ / injected by [A-Za-z0-9_.]+,/) { v = $0; sub(/.* injected by /, "", v); sub(/,.*/, "", v); vip = v }
      if ($0 ~ /loaded into SystemUI: /) { v = $0; sub(/.*loaded into SystemUI: /, "", v); n = split(v, a, /, /); for (i = 1; i <= n; i++) addhook(a[i]) }
      next
    }
    dn && /^Process: / { dproc = ($0 ~ /^Process: com\.android\.systemui([^.]|$)/) ? 1 : 0; next }
    dn && ip == "" && /#[0-9]+ pc / && /\/data\/app\// { ip = pkgof($0) }
    /BootMonitorClient/ && /pkg=com\.android\.systemui / && /type=crash/ && /^[0-9][0-9]-[0-9][0-9] / { if (near(tslog($0))) bm = 1 }
    /\]\[E\]\[com\.android\.systemui\]/ { if (match($0, /\[[^]]+\]\[E\]\[com\.android\.systemui\]/)) { h = substr($0, RSTART + 1, RLENGTH - 1); sub(/\].*/, "", h); addhook(h) } }
    / Version: .* package: com\.android\.systemui loaded/ { h = $0; sub(/ Version: .*/, "", h); sub(/.*: /, "", h); addhook(h) }
    END {
      flush()
      best = ""; bn = 0
      for (p in cnt) if (cnt[p] > bn) { best = p; bn = cnt[p] }
      if (best != "" || hooks != "") printf "sysuiinj\tpkg=%s\tn=%d\thooks=%s\n", best, bn, hooks
    }' "$_DIR/sysui_restarts.txt" 2>/dev/null
fi

_sdr="$_DIR/_full_day_report.txt"
if [ -f "$_sdr" ]; then
  _sd="$(sed -n 's/^com\.android\.systemui missed deadlines in \([0-9][0-9]*\) of \([0-9][0-9]*\) screen-on intervals.*/\1 \2/p' "$_sdr" 2>/dev/null | head -n 1)"
  if [ -n "$_sd" ]; then
    _sj="$(awk '$1 == "com.android.systemui" && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $3 > 0 { printf "%.1f", $2 * 100 / $3; exit }' "$_sdr" 2>/dev/null)"
    _sdc="$_DIR/display_config.txt"
    _sns="$(sed -n 's/^system: show_network_speed=\([0-9]\).*/\1/p' "$_sdc" 2>/dev/null | head -n 1)"
    _scs='?'
    if grep -Eq '^(secure|system): clock_seconds=1|^global: oost_systemui_permanent_clock_seconds=1' "$_sdc" 2>/dev/null; then _scs=1
    elif grep -Eq '^(secure|system): clock_seconds=0' "$_sdc" 2>/dev/null; then _scs=0; fi
    _slw='?'
    if grep -q '^wallpaper: static image' "$_sdc" 2>/dev/null; then _slw=0
    elif grep -q '^wallpaper: .*wallpaper service' "$_sdc" 2>/dev/null; then _slw=1; fi
    _shk="$(sed -n 's/^sysui_hook: \([A-Za-z0-9_.]*\)$/\1/p' "$_sdc" 2>/dev/null | head -n 4 | awk 'NF { s = s (s ? ", " : "") $0 } END { print s }')"
    printf 'sysuidraw\tintv=%s\tof=%s\tpct=%s\tnetspeed=%s\tclocksec=%s\tlivewp=%s\thooks=%s\n' \
      "${_sd% *}" "${_sd#* }" "${_sj:-0}" "${_sns:-?}" "$_scs" "$_slw" "$_shk"
  fi
fi

# ----- throttling periods -----------------------------------------------------
# A new period starts when the cap owner changes or the trace goes quiet for over three
# minutes (the throttle ended and later came back - two episodes, not one).
# fix219: the sheet blamed every period on the LAST period's owner - a field capture
# showed "16 (asb)" for a day of 3 ASB + 6 vendor + 6 shell + 1 unknown periods. The
# owner is now the one with the most periods (the more recent wins a tie) and the
# per-owner breakdown rides along as by=owner:n,... so the sheet can name them all.
if [ -s "$_DIR/throttle_trace.txt" ]; then
  _h_throttle_line="$(awk -F'|' '$1 ~ /^[0-9]+$/ {
      t = $1 + 0; o = ""
      for (i = 1; i <= NF; i++) if ($i ~ /^cap_owner=/) { o = $i; sub(/^cap_owner=/, "", o) }
      if (o == "") o = "unknown"
      if (n == 0 || (t - pt) > 180 || o != po) { n++; cnt[o]++; last[o] = t }
      pt = t; po = o
      # V67-test6: what the KPI counts. A field 13R read 13.4 an hour: most of its periods were on
      # the charger while the hours are screen-on on battery, and most were the ROM one step under
      # ASB (1939200 for 2035200, -5 %) - not heat a user could feel. Counted here: screen on, off
      # the charger, not ASB, and - where the row says what was asked (req=) - 8 % or more under it.
      if ($2 !~ /_scr$/ && $2 != "active" && $2 != "gaming" && $2 != "post_wake") next
      if (o == "asb" || o == "asb_governor") next
      deep = -1; split("", lv)
      for (i = 3; i <= NF; i++) {
        if ($i ~ /^p0_max=/) { v = substr($i, 8); sub(/\/.*/, "", v); lv[1] = v + 0 }
        else if ($i ~ /^p6_max=/) { v = substr($i, 8); sub(/\/.*/, "", v); lv[2] = v + 0 }
        else if ($i ~ /^req=/) { split(substr($i, 5), rq, "/"); deep = 0
          for (k = 1; k <= 2; k++) if (rq[k] + 0 > 0 && lv[k] > 0 && lv[k] <= rq[k] * 0.92) deep = 1 }
      }
      if (deep == 0) next
      if (!bn || (t - bt) > 180) bn++
      bt = t
    } END {
      if (n > 0) {
        best = ""; bc = -1; bl = -1
        for (o in cnt) if (cnt[o] > bc || (cnt[o] == bc && last[o] > bl)) { best = o; bc = cnt[o]; bl = last[o] }
        by = ""
        while (1) {
          bo = ""; bc2 = -1; bl2 = -1
          for (o in cnt) if (!(o in done) && (cnt[o] > bc2 || (cnt[o] == bc2 && last[o] > bl2))) { bo = o; bc2 = cnt[o]; bl2 = last[o] }
          if (bo == "") break
          done[bo] = 1; by = by (by == "" ? "" : ",") bo ":" bc2
        }
        printf "throttle\tclamps=%d\towner=%s\tby=%s\ton_batt=%d\n", n, best, by, bn
      }
    }' "$_DIR/throttle_trace.txt" 2>/dev/null)"
  [ -n "$_h_throttle_line" ] && printf '%s\n' "$_h_throttle_line"
fi

# ----- report-derived facts (fix200) -------------------------------------------
# The interim/final human report already computed these; the sheet reuses its numbers
# instead of recomputing them. Every pattern tolerates a missing file or a missing table
# (a capture that just started writes its first interim report after fifteen minutes).
_RPT="$_DIR/_full_day_report.txt"
if [ -f "$_RPT" ]; then
  # UI smoothness headline: "all screen-on intervals: 167  frames 366481  janky 5.1%  ..."
  _jl="$(grep -m1 '^all screen-on intervals:' "$_RPT" 2>/dev/null)"
  if [ -n "$_jl" ]; then
    _jf="$(printf '%s\n' "$_jl" | sed -n 's/.*frames \([0-9][0-9]*\).*/\1/p')"
    _jp="$(printf '%s\n' "$_jl" | sed -n 's/.*janky \([0-9.][0-9.]*\)%.*/\1/p')"
    _js="$(sed -n 's/^janky frames per second on screen: \([0-9.]*\).*/\1/p' "$_RPT" 2>/dev/null | head -n 1)"
    if [ -n "$_jf" ] && [ -n "$_jp" ]; then
      printf 'jank\tpct=%s\tjps=%s\tframes=%s\n' "$_jp" "${_js:-0}" "$_jf"
    fi
  fi
  # Active drawing, excluding wake-spanning rows and near-still intervals. Android's
  # deadline share on a handful of waiting frames is not comparable with a scrolling or
  # video interval; the capture in buildfix20 had 30.2% in LIGHT_IDLE on only 354 frames.
  if [ -s "$_DIR/jank_trace.tsv" ]; then
    awk -F'|' '
      /^#/ || NF < 17 || $18 == "wake" { next }
      $5 !~ /^[0-9]+$/ || $5 <= 0 || $9 !~ /^[0-9]+$/ || $9 <= 0 || $10 !~ /^[0-9]+$/ { next }
      $9 * 1.0 / $5 >= 20 { n++; sec += $5; frames += $9; late += $10
        k = split($17, jp, ","); for (i = 1; i <= k; i++) if (split(jp[i], q, ":") == 3) { al[q[1]] += q[2]; af[q[1]] += q[3] } }
      # V67-test6: one app that misses its own deadlines is not the phone. A terminal drew 142000 of
      # 240000 late frames of a 13R day and turned 4 % into 10.5 %. An app with 30 % or more of its
      # own frames late that makes up over half of all late frames is named and left out of the KPI.
      END { if (n > 0 && frames > 0) {
        ex = ""
        for (p in al) if (af[p] > 0 && al[p] / af[p] >= 0.3 && al[p] * 2 > late && frames > af[p] && late >= al[p]) {
          ex = sprintf("\tout=%s\tout_pct=%.1f\trest_pct=%.1f\trest_frames=%d", p, 100.0 * al[p] / af[p], 100.0 * (late - al[p]) / (frames - af[p]), frames - af[p]); break }
        printf "jactive\tintv=%d\tframes=%d\tpct=%.1f\tjps=%.2f%s\n", n, frames, 100.0 * late / frames, late / sec, ex } }
    ' "$_DIR/jank_trace.tsv" 2>/dev/null
  fi
  # Per-app jank, the "app in front" table: unindented rows of "pkg frames pct% jps",
  # most frames first, up to four. The indented per-interval table above it must not
  # match - its rows lead with two spaces.
  awk '/^app in front / { t = 1; next }
       t && $1 ~ /^[a-z0-9._]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9.]+%$/ {
         if ($1 == "multi") next   # split-screen frames belong to no app
         p = $3; sub(/%$/, "", p)
         printf "japp\tpkg=%s\tframes=%s\tpct=%s\n", $1, $2, p
         n++; if (n >= 4) exit; next
       }
       t { exit }' "$_RPT" 2>/dev/null
  # Wake smoothness (fix220): "the wake itself: 23 wake(s), ... frames 109484, janky 8.0%
  # (ordinary screen-on intervals: 7.2%)" plus the top wake janker from the "at the wakes,
  # by app:" line below it. The wake rows are exactly where ColorOS 17 janked (lock/unlock,
  # open/close), so the sheet shows them next to the day average.
  _wk="$(grep -m1 '^the wake itself:' "$_RPT" 2>/dev/null)"
  if [ -n "$_wk" ]; then
    _wn="$(printf '%s\n' "$_wk" | sed -n 's/^the wake itself: \([0-9][0-9]*\) wake.*/\1/p')"
    _wf="$(printf '%s\n' "$_wk" | sed -n 's/.* frames \([0-9][0-9]*\),.*/\1/p')"
    _wp="$(printf '%s\n' "$_wk" | sed -n 's/.*janky \([0-9.][0-9.]*\)%.*/\1/p')"
    _wo="$(printf '%s\n' "$_wk" | sed -n 's/.*ordinary screen-on intervals: \([0-9.][0-9.]*\)%.*/\1/p')"
    _wt="$(sed -n 's/^  at the wakes, by app: \([a-z0-9._]*\) [0-9][0-9]* of [0-9][0-9]* janky (\([0-9.][0-9.]*\)%.*/\1 \2/p' "$_RPT" 2>/dev/null | head -n 1)"
    if [ -n "$_wn" ] && [ -n "$_wp" ]; then
      # SystemUI apart from everything else, from the trace itself so a recording of an earlier
      # build gets it too: how late SystemUI was, its share of the late frames, and the rest.
      _ws=""
      [ -s "$_DIR/jank_trace.tsv" ] && _ws="$(awk -F'|' '
        !/^#/ && NF >= 18 && $18 == "wake" { F += $9; J += $10; m = split($17, kk, ",")
          for (x = 1; x <= m; x++) if (split(kk[x], z, ":") == 3 && z[1] == "com.android.systemui") { sj += z[2]; sf += z[3] } }
        END { if (sf > 0 && F > sf && J >= sj && J > 0) printf "\tsysui_pct=%.1f\tsysui_share=%d\trest_pct=%.1f\trest_frames=%d", 100 * sj / sf, 100 * sj / J + 0.5, 100 * (J - sj) / (F - sf), F - sf }' "$_DIR/jank_trace.tsv" 2>/dev/null)"
      printf 'jwake\twakes=%s\tpct=%s\tord=%s\tframes=%s\ttop=%s\ttop_pct=%s%s\n' \
        "$_wn" "$_wp" "${_wo:-0}" "${_wf:-0}" "${_wt%% *}" "${_wt##* }" "$_ws"
    fi
  fi
  # Smoothness by phase and by ASB state (fix220): the two small tables under the
  # smoothness headline - "phase  intervals  frames  janky  janky/s" and the same with
  # "ASB state". Headers are matched in full so the drain phase table (dur_min, pct/h)
  # further down cannot leak in.
  # The same rows split at 20 frames a second, the rule of jactive above: a few frames a second
  # on a nearly still screen miss their deadline in every state, and LIGHT_IDLE is mostly made
  # of them. Taken from the trace, so a recording of an earlier build is split too.
  _jsp=""
  [ -s "$_DIR/jank_trace.tsv" ] && _jsp="$(awk -F'|' '
    /^#/ || NF < 13 || $18 == "wake" || $5 !~ /^[0-9]+$/ || $5 + 0 <= 0 || $9 !~ /^[0-9]+$/ || $10 !~ /^[0-9]+$/ { next }
    { for (i = 1; i <= 2; i++) { k = (i == 1 ? "p:" $3 : "s:" $4); K[k] = 1
        if ($9 / $5 >= 20) { af[k] += $9; aj[k] += $10; as[k] += $5 } else { sf[k] += $9; sj[k] += $10 } } }
    END { for (k in K) printf "%s:%d:%s:%s:%d:%s ", k, af[k], (af[k] > 0 ? sprintf("%.1f", 100 * aj[k] / af[k]) : "-"), (as[k] > 0 ? sprintf("%.2f", aj[k] / as[k]) : "-"),
        sf[k], (sf[k] > 0 ? sprintf("%.1f", 100 * sj[k] / sf[k]) : "-") }' "$_DIR/jank_trace.tsv" 2>/dev/null)"
  awk -v SP="$_jsp" '
       function split_of(k,   n, a, i, z) { n = split(SP, a, " ")
         for (i = 1; i <= n; i++) if (index(a[i], k ":") == 1) { split(substr(a[i], length(k) + 2), z, ":")
           return sprintf("\tact_frames=%s\tact_pct=%s\tact_jps=%s\tstill_frames=%s\tstill_pct=%s", z[1], z[2], z[3], z[4], z[5]) }
         return "" }
       !done && /^phase[ \t]+intervals[ \t]+frames[ \t]+janky[ \t]+janky\/s[ \t]*$/ { t = 1; done = 1; next }
       /^ASB state[ \t]+intervals[ \t]+frames[ \t]+janky[ \t]+janky\/s[ \t]*$/ { t = 2; next }
       t && $1 ~ /^[A-Za-z_]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9.]+%$/ {
         p = $4; sub(/%$/, "", p)
         if (t == 1 && $1 ~ /^[a-z_]+$/) printf "jphase\tphase=%s\tintv=%s\tframes=%s\tpct=%s\tjps=%s%s\n", $1, $2, $3, p, $5, split_of("p:" $1)
         else if (t == 2) printf "jstate\tstate=%s\tintv=%s\tframes=%s\tpct=%s\tjps=%s%s\n", $1, $2, $3, p, $5, split_of("s:" $1)
         next
       }
       t == 2 { exit }
       { t = 0 }' "$_RPT" 2>/dev/null
  # Late frames with a cluster at the ASB ceiling and below it. The split is by the share of
  # each interval spent at the ceiling (time_in_state, columns 14/15 of jank_trace.tsv; at the
  # ceiling = a fifth of the interval or more), with the intervals counted on both sides. The
  # report's yes/no line is one reading at the poll that ends an interval of a minute or more:
  # it flagged intervals that spent a percent or two at the ceiling and missed ones held there.
  # It stays the source (src=snap) only for a cluster whose rows carry no time share.
  _jcap_tis=""
  if [ -s "$_DIR/jank_trace.tsv" ]; then
    _jcap_tis="$(awk -F'|' '
      function add(cl, v,   b) { b = cl SUBSEP (v + 0 >= 20 ? "y" : "n"); f[b] += $9; j[b] += $10; s[b] += $5; c[b]++; have[cl] = 1 }
      function pct(a, b) { return b > 0 ? sprintf("%.1f", 100.0 * a / b) : "-" }
      function rate(a, b) { return b > 0 ? sprintf("%.2f", a / b) : "-" }
      function row(cl,   y, n) { if (!(cl in have)) return; y = cl SUBSEP "y"; n = cl SUBSEP "n"
        printf "jcap_%s\tyes=%s\tyes_f=%d\tyes_jps=%s\tno=%s\tno_f=%d\tno_jps=%s\tyes_n=%d\tno_n=%d\tsrc=tis\n", cl, pct(j[y], f[y]), f[y], rate(j[y], s[y]), pct(j[n], f[n]), f[n], rate(j[n], s[n]), c[y], c[n] }
      /^#/ || NF < 13 { next }
      NF >= 18 && $18 == "wake" { next }
      { if (NF >= 14 && $14 ~ /^[0-9]+$/) add("main", $14)
        if (NF >= 15 && $15 ~ /^[0-9]+$/) add("prime", $15) }
      END { row("main"); row("prime") }' "$_DIR/jank_trace.tsv" 2>/dev/null)"
    [ -n "$_jcap_tis" ] && printf '%s\n' "$_jcap_tis"
  fi
  _jcap_have=""
  case "$_jcap_tis" in *jcap_main*) _jcap_have="main" ;; esac
  case "$_jcap_tis" in *jcap_prime*) _jcap_have="$_jcap_have prime" ;; esac
  awk -v have="$_jcap_have" '/^(main|little|prime) cores at the ASB ceiling \((end of interval|point sample at the end of each interval)\): yes / {
         cl = $1; y = ""; yf = ""; yj = ""; n = ""; nf = ""; nj = ""
         for (i = 1; i <= NF; i++) {
           if ($i == "yes") { y = $(i + 1); yf = $(i + 3); yj = $(i + 5) }
           if ($i == "no") { n = $(i + 1); nf = $(i + 3); nj = $(i + 5) }
         }
         gsub(/[%(),]/, "", y); gsub(/[%(),]/, "", n); gsub(/[()\/s,]/, "", yj); gsub(/[()\/s,]/, "", nj)
         if (cl == "little") cl = "main"
         if (index(" " have " ", " " cl " ")) next
         printf "jcap_%s\tyes=%s\tyes_f=%s\tyes_jps=%s\tno=%s\tno_f=%s\tno_jps=%s\tsrc=snap\n", cl, y, yf + 0, yj, n, nf + 0, nj
       }' "$_RPT" 2>/dev/null
  awk '/^steady floor: [0-9.]+ janky frames a second/ { q = $3; getline; b = $1 }
       /^the floor: [a-z0-9._]+ drew [0-9.]+% of the janky frames/ { a = $3; sh = $5; sub(/%$/, "", sh) }
       END { if (q != "") printf "jfloor\tquiet=%s\tbusy=%s\tapp=%s\tshare=%s\n", q, b, a, sh }' "$_RPT" 2>/dev/null
  if [ -s "$_DIR/jank_detail.tsv" ]; then
    awk -F'|' '
      /^#/ { next }
      NF < 20 || $4 !~ /^[0-9]+$/ || $4 + 0 == 0 || $3 !~ /^[A-Za-z0-9_.]+$/ || $2 !~ /^[A-Za-z_-]+$/ { next }
      {
        k = $3 SUBSEP $2
        if (!(k in fr)) ord[++n] = k
        fr[k] += $4; jk[k] += $5; ui[k] += $6; dr[k] += $7; ni[k]++
        if ($16 + 0 > 0 && $17 ~ /^[0-9]+$/ && $18 ~ /^[0-9]+$/) { gn[k] += $16; g8[k] += $17; g16[k] += $18
          if ($18 + 0 > mx16[k] + 0) { mx16[k] = $18; mxf[k] = $4; mxj[k] = $5; mxu[k] = $6; mxd[k] = $7; mxgn[k] = $16; mxg8[k] = $17; mxe[k] = $1 } }
        if ($14 ~ /^[0-9]+$/ && $16 + 0 > 0) { gp[k] += $14 * $16; gw[k] += $16 }
        if ($11 ~ /^[0-9]+$/) { fp[k] += $11 * $4; fw[k] += $4 }
        if ($19 ~ /^[0-9]+$/) { lv[k SUBSEP $19] += $4; if ($20 ~ /^[0-9]+$/) mz[$19] = $20 }
        else if ($20 ~ /^[0-9]+$/) { lv[k SUBSEP "-" $20] += $4; mz["-" $20] = $20 }
      }
      # Same rule as lk_emit_jank_why: the GPU histogram counts all frames (gn), the
      # slow-UI/draw counters only the late ones - scale the GPU share to the frames drawn.
      function gpu_explains(c, f, j, g) { return g > 0 && c * f * 100 >= j * g * 40 }
      function cause_of(f, j, u, d, g, e8, e16) {
        if (j < 30) return "few"
        if (gpu_explains(e16, f, j, g)) return "gpu"
        if (u * 100 >= j * 40) return "ui"
        # The RenderThread also waits for the GPU inside "slow draw": where a fifth of all frames
        # carry 8 ms or more of GPU work, the GPU is named, not the CPU side of drawing.
        if (e8 * 5 >= g && gpu_explains(e8, f, j, g)) return "gpu8"
        if (d * 100 >= j * 40) return "draw"
        if (gpu_explains(e8, f, j, g)) return "gpu8"
        if (g == 0) return "unknown"
        return "other"
      }
      # Same burst rule as lk_emit_jank_why: one interval with half or more of the frames over a
      # 60 Hz frame of GPU work, and no "gpu" from the other intervals without it, is a burst
      # (cause=gpu_burst with rest=<what the other intervals say> and the epoch of that interval),
      # not the GPU ceiling of the state. An app seen in one interval keeps the plain verdict.
      function cause(k,   c, r) {
        c = cause_of(fr[k], jk[k], ui[k], dr[k], gn[k], g8[k], g16[k])
        if (c == "gpu" && ni[k] >= 2 && mx16[k] * 2 >= g16[k]) {
          r = cause_of(fr[k] - mxf[k], jk[k] - mxj[k], ui[k] - mxu[k], dr[k] - mxd[k], gn[k] - mxgn[k], g8[k] - mxg8[k], g16[k] - mx16[k])
          if (r != "gpu") return "gpu_burst\trest=" r "\tburst_epoch=" (mxe[k] ~ /^[0-9]+$/ ? mxe[k] : "-")
        }
        return c
      }
      END {
        for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (jk[ord[j]] > jk[ord[i]]) { t = ord[i]; ord[i] = ord[j]; ord[j] = t }
        shown = 0
        for (i = 1; i <= n && shown < 6; i++) {
          k = ord[i]; if (fr[k] < 120) continue
          split(k, z, SUBSEP)
          best = "-"; bv = -1
          for (x in lv) { split(x, y, SUBSEP); if (y[1] == z[1] && y[2] == z[2] && lv[x] > bv) { best = y[3]; bv = lv[x] } }
          printf "jwhy\tpkg=%s\tstate=%s\tframes=%d\tjanky=%d\tui=%d\tdraw=%d\tgn=%d\tg8=%d\tg16=%d\tgp90=%s\tfp90=%s\tlvl=%s\tmhz=%s\tcause=%s\n", \
            z[1], z[2], fr[k], jk[k], ui[k], dr[k], gn[k], g8[k], g16[k], \
            (gw[k] > 0 ? sprintf("%d", gp[k] / gw[k] + 0.5) : "-"), (fw[k] > 0 ? sprintf("%d", fp[k] / fw[k] + 0.5) : "-"), \
            (best ~ /^-/ ? "-" : best), ((best in mz) ? mz[best] : "-"), cause(k)
          shown++
        }
      }' "$_DIR/jank_detail.tsv" 2>/dev/null
  fi
  awk '/^who held the lower ceiling, per cluster \(/ { t = 1; n = $0; sub(/^[^(]*\(/, "", n); sub(/[^0-9].*$/, "", n); next }
       t && /^  (main|little|prime):/ {
         k = ($1 == "prime:") ? "prime" : "main"
         line = $0; sub(/^  [a-z]+:[ ]*/, "", line)
         c = split(line, it, ", ")
         for (i = 1; i <= c; i++) {
           split(it[i], kv, " ")
           if (kv[1] == "vendor") v[k] += kv[2]
           else if (kv[1] ~ /^asb/) a[k] += kv[2]
         }
         next
       }
       t { t = 0 }
       END { if (n != "") printf "vcap\tn=%s\tmain_vendor=%d\tmain_asb=%d\tprime_vendor=%d\tprime_asb=%d\n", n, v["main"], a["main"], v["prime"], a["prime"] }' "$_RPT" 2>/dev/null
  # Display refresh split: rows "60  112  64%  30  264" under the refresh_hz header.
  # The brightness table right below starts "0-24 ..." - the dash keeps it out.
  awk '/^refresh_hz[ \t]/ { t = 1; next }
       t && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+%$/ && $5 ~ /^[0-9]+$/ {
         s = $3; sub(/%$/, "", s)
         printf "hz\tmode=%s\tshare=%s\tma=%s\n", $1, s, $5; next
       }
       t && $1 == "?" && $2 ~ /^[0-9]+$/ { next }
       t { t = 0 }
       /^average brightness while on: [0-9]+%/ { b = $5; sub(/%.*/, "", b); printf "bright\tavg=%d\n", b }' "$_RPT" 2>/dev/null
  # ASB's own cost.
  _cc="$(sed -n 's/^  governor cpu[ ]*: \([0-9][0-9]*\) ms\/h.*/\1/p' "$_RPT" 2>/dev/null | head -n 1)"
  if [ -n "$_cc" ]; then
    _cw="$(sed -n 's/^  physical write calls[ ]*: \([0-9][0-9]*\)\/h.*/\1/p' "$_RPT" 2>/dev/null | head -n 1)"
    # Reports from older releases used the old label; keep their saved captures readable.
    [ -n "$_cw" ] || _cw="$(sed -n 's/^  physical writes[ ]*: \([0-9][0-9]*\)\/h.*/\1/p' "$_RPT" 2>/dev/null | head -n 1)"
    _ck="$(sed -n 's/^  timer wakeups[ ]*: \([0-9][0-9]*\)\/h.*/\1/p' "$_RPT" 2>/dev/null | head -n 1)"
    _cbs="$(grep -m1 '^    by screen state[ ]*: screen on [0-9]*/h, screen off [0-9]*/h' "$_RPT" 2>/dev/null)"
    _cbo="$(printf '%s\n' "$_cbs" | sed -n 's/.*screen on \([0-9][0-9]*\)\/h.*/\1/p')"
    _cbf="$(printf '%s\n' "$_cbs" | sed -n 's/.*screen off \([0-9][0-9]*\)\/h.*/\1/p')"
    _cbn=0; case "$_cbs" in *"none of them wakes a sleeping phone"*) _cbn=1 ;; esac
    # Fleet 15R (24.12): "12705 ms per screen-on hour" was a 72-minute rate (2932 ms/h) times
    # the whole epoch's elapsed/on ratio (806/186). When the report took this capture's own
    # delta (earliest snapshot of the governor run to the newest counters), the same two files
    # give the window here and the screen-on time is counted inside it. A window that does not
    # reproduce the report's rate is not used.
    _cwx=""
    case "$(grep -m1 '^  governor cpu ' "$_RPT" 2>/dev/null)" in *"(this capture;"*)
      _cwx="$(printf '\tbasis=delta')"
      # One line per file: snapshot time (0 for after.txt), governor uptime, governor CPU. The
      # end of the window is the longest governor run on record, its start the earliest
      # snapshot of that run that reproduces the rate (a reboot inside the capture starts
      # another run, which does not).
      _cwp="$(for _cs in "$_DIR"/snapshot_*.txt "$_DIR/after.txt"; do
          [ -r "$_cs" ] || continue
          _ct="${_cs##*/snapshot_}"; _ct="${_ct%.txt}"; case "$_ct" in ''|*[!0-9]*) _ct=0 ;; esac
          awk -v t="$_ct" '/^governor_uptime_s=[0-9]+$/ && u == "" { u = substr($0, 19) } /^governor_cpu_ms=[0-9]+$/ && c == "" { c = substr($0, 17) }
            END { if (u != "" && c != "") print t, u, c }' "$_cs" 2>/dev/null
        done | awk -v cc="$_cc" '{ n++; T[n] = $1; U[n] = $2 + 0; C[n] = $3 + 0; if (U[n] > mu) { mu = U[n]; e = n } }
          END { tol = cc / 50 + 2
            for (i = 1; i <= n; i++) { if (T[i] + 0 <= 0 || U[i] >= mu || C[e] < C[i]) continue
              r = int((C[e] - C[i]) * 3600 / (mu - U[i])); d = r - cc; if (d < 0) d = -d
              if (d <= tol && (b == 0 || U[i] < U[b])) b = i }
            if (b) print T[b], mu - U[b], C[e] - C[b] }')"
      if [ -n "$_cwp" ]; then
        _cw0="${_cwp%% *}"; _cwc="${_cwp##* }"; _cws="${_cwp#* }"; _cws="${_cws%% *}"
        _cwo="$(awk -F'|' -v a="$_cw0" -v b="$(( _cw0 + _cws ))" '$1 ~ /^[0-9]+$/ {
            if (pe != "" && $1 - pe <= 300 && ps == "1") { x = (pe > a ? pe : a); y = ($1 < b ? $1 : b); if (y > x) on += y - x }
            pe = $1; ps = $5
          } END { printf "%d", on }' "$_DIR/battery_trace.txt" 2>/dev/null)"
        _cwx="$(printf '\tbasis=delta\twin_s=%s\twin_cpu_ms=%s\twin_on_s=%s' "$_cws" "$_cwc" "${_cwo:-0}")"
      fi ;;
    esac
    # Under an hour of uptime the rate is the bare total (a one-hour denominator): a recording closed
    # by a reboot read "239 ms an hour" from 94 s, and the norm of the model took it in.
    _cwu=""
    if [ -z "$_cwx" ] && grep -q "^  governor cpu[ ]*: $_cc ms/h ($_cc ms total)" "$_RPT" 2>/dev/null; then
      _cwu="$(cat "$_DIR/after.txt" "$_DIR"/snapshot_*.txt "$_DIR/before.txt" "$_DIR"/reboot_*.txt 2>/dev/null |
        awk '/^governor_uptime_s=[0-9]+$/ { u = substr($0, 19) + 0; if (u > m) m = u; n++ } END { if (n) print m }')"
    fi
    [ -n "$_cwu" ] && [ "$_cwu" -lt 3000 ] || printf 'asbcost\tcpu_msh=%s\twrites_h=%s\twakes_h=%s\twakes_on=%s\twakes_off=%s\tnoalarm=%s%s\n' "$_cc" "${_cw:-0}" "${_ck:-0}" "${_cbo:-}" "${_cbf:-}" "$_cbn" "$_cwx"
  fi
  # Gauge check (fix220): "governor's gauge check: on screen-on windows current_now
  # integrates to x0.34 of the SOC-derived drain (40 windows) - multiply screen-on mA by
  # about 2.9; ...". On the OP15 the sensor under-reads by ~3x, which makes every mA figure
  # in the sheet look better than the battery's own count - the sheet says so.
  _gl="$(grep -m1 "^governor's gauge check:" "$_RPT" 2>/dev/null)"
  if [ -n "$_gl" ]; then
    _gf="$(printf '%s\n' "$_gl" | sed -n 's/.* integrates to x\([0-9.][0-9.]*\) of .*/\1/p')"
    _gw="$(printf '%s\n' "$_gl" | sed -n 's/.* (\([0-9][0-9]*\) windows).*/\1/p')"
    _gm="$(printf '%s\n' "$_gl" | sed -n -e 's/.*inverse ratio \([0-9.][0-9.]*\).*/\1/p' -e 's/.*multiply screen-on mA by about \([0-9.][0-9.]*\).*/\1/p')"
    [ -n "$_gf" ] && printf 'gauge\tfactor=%s\twindows=%s\tmult=%s\n' "$_gf" "${_gw:-0}" "${_gm:-0}"
  fi
  # Speaker playback cost, from the phase table (the one whose header carries pct/h -
  # the "sampled current" table further down lists audio rows too, with mA in this
  # column, so the header match must be exact).
  awk '/^phase[ \t]+dur_min[ \t]+d_pct[ \t]+pct\/h/ { t = 1; next }
       t && $1 ~ /^[a-z_]+$/ && $2 ~ /^[0-9.]+$/ {
         if ($1 == "audio_spk_scr") {
           p = $4; sub(/[^0-9.].*$/, "", p); m = $5; sub(/[^0-9].*$/, "", m)
           printf "audio\tspk_min=%d\tpctph=%s\tma=%d\n", $2, p, m
         }
         next
       }
       t { exit }' "$_RPT" 2>/dev/null
  # Charging flavours seen.
  _ct="$(sed -n 's/^  charge types seen[ ]*: *//p' "$_RPT" 2>/dev/null | head -n 1 | tr '\t' ' ' | tr -s ' ' | sed 's/ $//')"
  [ -n "$_ct" ] && printf 'charge\ttypes=%s\n' "$_ct"
  # LTPO video drop (fix206): "ltpo_video (lifetime): lowered N times, M min at the
  # lower rate, ..." - proof the panel savings actually engage.
  _lt="$(sed -n 's/^ltpo_video (capture): lowered \([0-9][0-9]*\) times, \([0-9][0-9]*\) min at the lower rate.*/\1 \2/p' "$_RPT" 2>/dev/null | head -n 1)"
  _ltb=capture
  if [ -z "$_lt" ]; then
    _lt="$(sed -n 's/^ltpo_video (lifetime): lowered \([0-9][0-9]*\) times, \([0-9][0-9]*\) min at the lower rate.*/\1 \2/p' "$_RPT" 2>/dev/null | head -n 1)"
    _ltb=lifetime
  fi
  if [ -n "$_lt" ]; then
    # Owner 24.12: "0 times ... the reason is not available in this record" while the watcher's
    # own log, saved in every snapshot, ended with "covered by touch idle - watcher stops":
    # touch idle already drops the panel to its idle rate, so the watcher stays out. The last
    # line of that log in the newest snapshot is its latest decision.
    _lts=""
    for _ltf in "$_ZG_L" "$_DIR/before.txt"; do
      [ -r "$_ltf" ] || continue
      case "$(awk '/^--- ltpo_video\.log \(tail\) ---$/ { t = 1; l = ""; next }
                   t && / ltpo_video: / { l = $0; next }
                   t { t = 0 }
                   END { print l }' "$_ltf" 2>/dev/null)" in
        *"ltpo_video: covered by touch idle"*) _lts="$(printf '\tstate=covered')" ;;
      esac
      break
    done
    printf 'ltpo\tn=%s\tmin=%s\tbasis=%s%s\n' "${_lt% *}" "${_lt#* }" "$_ltb" "$_lts"
  fi
  # Wi-Fi Leave's own action counters. A recovered failing streak is not a release and
  # none of these numbers proves a network or battery benefit.
  awk '/^releases: [0-9]+ / {
      releases=$2
      x=$0; sub(/^.*\(out of range /, "", x); out_range=x+0
      x=$0; sub(/^.*no internet /, "", x); no_internet=x+0
      x=$0; sub(/^.*given back after the window: /, "", x); returned=x+0
      x=$0; sub(/^.*could not disable: /, "", x); failed=x+0
    }
    /^failing streaks that recovered before a release: [0-9]+/ { recovered=$NF }
    END {
      if (releases != "") printf "wifileave\treleases=%d\tout_of_range=%d\tno_internet=%d\treturned=%d\tfailed=%d\trecovered=%d\n", releases, out_range, no_internet, returned, failed, recovered
    }' "$_RPT" 2>/dev/null
  # Always-on display share of screen-off time (fix206): "always-on display: X of Y
  # screen-off samples had the panel lit ..." - AOD is a steady idle drain worth naming.
  _ao="$(sed -n 's/^always-on display: \([0-9][0-9]*\) of \([0-9][0-9]*\) screen-off samples had the panel lit.*/\1 \2/p' "$_RPT" 2>/dev/null | head -n 1)"
  if [ -n "$_ao" ]; then
    printf 'aod\tlit=%s\tof=%s\n' "${_ao% *}" "${_ao#* }"
  fi
fi

# ----- Smart learner progress (fix200) ------------------------------------------
if [ -s "$_DIR/smart_records.txt" ]; then
  _sm="$(grep -m1 '^smooth|' "$_DIR/smart_records.txt" 2>/dev/null)"
  if [ -n "$_sm" ]; then
    _cl="$(awk -F'|' '$1 ~ /^(off_night|off_day|on_light_dim|on_light_bright|on_medium_dim|on_medium_bright)$/ && $2 != "measuring" { n++ } END { print n + 0 }' "$_DIR/smart_records.txt" 2>/dev/null)"
    # Split pipe-delimited fields by their exact names. A greedy .*helped= match used to
    # read not_helped as helped and could invent retained headroom that Smart never kept.
    printf '%s\n' "$_sm" | awk -F'|' -v ctx="${_cl:-0}" '
      { for (i = 1; i <= NF; i++) {
          split($i, kv, "=")
          if (kv[1] == "watching") watching = kv[2]
          else if (kv[1] == "testing") testing = kv[2]
          else if (kv[1] == "helped") helped = kv[2]
          else if (kv[1] == "not_helped") nothelped = kv[2]
        } }
      END { printf "smart\twatching=%d\ttesting=%d\thelped=%d\tnothelped=%d\tctxlearn=%d\n", watching, testing, helped, nothelped, ctx }'
  fi
  # ----- night habits (fix213, audit 8.8) ---------------------------------------
  # The microwake learner's summary rides in the same file. A reassuring fact the page
  # never showed: how rarely the phone stirs at night and for how long - deliberately a
  # calm row, not an alarm.
  _mw="$(grep -m1 '^microwake|' "$_DIR/smart_records.txt" 2>/dev/null)"
  if [ -n "$_mw" ]; then
    _mwn="$(printf '%s' "$_mw" | sed -n 's/.*learned=\([0-9]*\).*/\1/p')"
    _mw_nights="$(printf '%s' "$_mw" | sed -n 's/.*nights=\([0-9]*\).*/\1/p')"
    [ -n "$_mwn" ] && printf 'mwake\tn=%s\tnights=%s\tper_night=%s\ttypical_s=%s\n' \
      "$_mwn" "${_mw_nights:-unknown}" \
      "$(printf '%s' "$_mw" | sed -n 's/.*per_night=\([0-9.]*\).*/\1/p')" \
      "$(printf '%s' "$_mw" | sed -n 's/.*typical_s=\([0-9]*\).*/\1/p')"
  fi
fi

# ----- Smart live state versus stored decisions (fix321) -------------------------
# A smart_records.txt summary is a governor-session store, not proof that Smart ran during
# this capture. Use the live state only for the capture that is still running; a saved
# capture uses its own end/latest/before snapshots. Counter deltas need two monotonic
# snapshots: a restart or a single snapshot leaves them unknown instead of relabelling
# cumulative values as work done by this capture.
_SM_S="$_DIR/before.txt"
_SM_L=""
if [ "$_process_alive" = 1 ] && [ -r "${ASB_GOV_STATE_FILE:-/dev/.asb/state}" ]; then
  _SM_L="${ASB_GOV_STATE_FILE:-/dev/.asb/state}"
elif [ -r "$_DIR/after.txt" ]; then
  _SM_L="$_DIR/after.txt"
else
  _SM_L="$(ls -1 "$_DIR"/snapshot_*.txt 2>/dev/null | sort | tail -n 1)"
fi
set --
[ -r "$_SM_S" ] && set -- "$@" "$_SM_S"
[ -n "$_SM_L" ] && [ -r "$_SM_L" ] && [ "$_SM_L" != "$_SM_S" ] && set -- "$@" "$_SM_L"
if [ "$#" -gt 0 ]; then
  awk -v SF="$_SM_S" -v LF="$_SM_L" '
    function wanted(k) {
      return k == "profile" || k == "smart_mode" || k == "smooth_log_status" ||
             k == "smooth_log_accepted" || k == "smooth_log_rejected" ||
             k == "smooth_log_suppressed" || k == "smooth_log_checks" ||
             k == "smooth_log_reads"
    }
    FNR == 1 { inside=(FILENAME !~ /\.txt$/); marked=0 }
    $0 == "--- state (key=value) ---" { inside=1; marked=1; next }
    marked && $0 ~ /^--- / { inside=0; next }
    inside {
      p=index($0,"="); if (p <= 1) next
      k=substr($0,1,p-1); v=substr($0,p+1)
      if (!wanted(k)) next
      if (FILENAME == SF) { SV[k]=v; hs=1 }
      if (FILENAME == LF && LF != SF) { LV[k]=v; hl=1 }
    }
    function add(k,v) { if (v == "") v="unknown"; gsub(/[\t\r\n]/," ",v); out=out "\t" k "=" v }
    END {
      if (!hs && !hl) exit
      for (k in LV) U[k]=LV[k]
      for (k in SV) if (!(k in U)) U[k]=SV[k]
      p=U["profile"]; en=U["smart_mode"]
      state=(p == "" ? "unknown" : (p != "smart" ? "manual" : (en == "0" ? "disabled" : (en == "1" ? "active" : "unknown"))))
      cov=(hs && hl ? "start_latest" : (hl ? "latest_only" : "start_only"))
      reset=0
      n=split("smooth_log_accepted smooth_log_rejected smooth_log_suppressed smooth_log_checks smooth_log_reads", keys, " ")
      for (i=1;i<=n;i++) {
        k=keys[i]
        if (hs && hl && SV[k] ~ /^[0-9]+$/ && LV[k] ~ /^[0-9]+$/ && LV[k]+0 < SV[k]+0) reset=1
      }
      if (state == "active" && !reset && hs && hl && SV["smooth_log_accepted"] ~ /^[0-9]+$/ &&
          LV["smooth_log_accepted"] ~ /^[0-9]+$/ && LV["smooth_log_accepted"]+0 > SV["smooth_log_accepted"]+0) state="adapting"
      out="smartlive"; add("state",state); add("profile",p); add("smart_mode",en)
      add("feedback",U["smooth_log_status"]); add("coverage",cov)
      for (i=1;i<=n;i++) {
        k=keys[i]; short=k; sub(/^smooth_log_/,"",short)
        if (!reset && hs && hl && SV[k] ~ /^[0-9]+$/ && LV[k] ~ /^[0-9]+$/ && LV[k]+0 >= SV[k]+0) d=LV[k]-SV[k]
        else d="unknown"
        add(short "_start",hs && SV[k] ~ /^[0-9]+$/ ? SV[k] : "unknown")
        add(short "_latest",hl && LV[k] ~ /^[0-9]+$/ ? LV[k] : "unknown")
        add(short "_delta",d)
      }
      add("deltas",hs && hl ? (reset ? "counter_reset_or_restart" : "available") : "unavailable")
      print out
    }' "$@" 2>/dev/null
fi

# ----- Evolution windows (test49) -------------------------------------------------
# The windows the Smart lab measured for an explicit experiment: from the capture's copy, else
# the live file. Counts and reasons only; the report shows how far the experiment got.
# in= counts the windows inside this capture (report plan M13: such a night is not compared).
_evf="$_DIR/evo_lab.txt"; [ -r "$_evf" ] || _evf="${ASB_EVO_LAB_FILE:-/data/adb/asb/evolution/evo_lab.txt}"
if [ -r "$_evf" ]; then
  awk -F'|' -v t0="${_fs0:-0}" '$1 == "win" && NF >= 20 { n++; if ($20 + 0 >= t0 + 0) w++; if ($6 == "kept") k++; else if ($6 == "short") sh++; else { rj++; r[$6]++ }; last = $6 }
    END { if (!n) exit; rs = ""; for (q in r) rs = rs (rs == "" ? "" : ",") q ":" r[q]
      printf "evo\tn=%d\tkept=%d\tshort=%d\trej=%d\treasons=%s\tlast=%s\tin=%d\n", n, k, sh, rj, rs, last, w + 0 }' "$_evf" 2>/dev/null
fi

# ----- the settings the advice can point at (fix200) -----------------------------
# Read from the CURRENT config, not the capture: a saved week's-old log should still give
# advice that matches the settings as they are now. The list is fixed; values are
# sanitized to one word.
_CFG="${ASB_CFG_FILE:-$_MD/config/governor.conf}"
_h_cfg=""
# Wi-Fi power saving acts only while Wi-Fi is on. A capture whose every network snapshot says
# "Wi-Fi is disabled" (and none shows a link) tells nothing about that setting, yet the "did it
# help" table credited it with the day's battery and temperature. Such a capture is marked: cfgna
# for this report, "no_wifi:1" in the history fingerprint for the next ones. The setting's own
# value stays as it is, the advice and "what changed" read it. A snapshot without a Wi-Fi state
# (the dump failed) decides nothing; no state at all leaves the capture counted, as before.
_wifi_used=1
[ -s "$_DIR/network_trace.txt" ] && awk '
  /^# wifi link/ { s = 1; next }
  /^#/ || /^=====/ { s = 0 }
  s && /^  Wi-Fi is / { if ($0 ~ /^  Wi-Fi is disabled/) off = 1; else on = 1 }
  s && /^  link: / && $0 !~ /^  link: not connected/ { on = 1 }
  END { exit !(off && !on) }' "$_DIR/network_trace.txt" 2>/dev/null && _wifi_used=0
# Eternal log plan C1/R3: cfgrec is the value DURING the capture, from its settings snapshot (a
# key absent there had its shipped default). The advice above keeps the current value (cfg); the
# history fingerprint and "did the advice work" compare the settings the capture ran with.
# One awk for the whole block: it was up to nine processes for each of the 14 keys. The last
# line is the fingerprint, "h=key:value,...".
if [ -f "$_CFG" ]; then
  _cf_out="$(awk -v C="$_CFG" -v S="$_DIR/settings_snapshot.tsv" -v D="${ASB_CFG_SHIPPED:-$_MD/config/governor.conf.shipped}" -v W="$_wifi_used" '
    function conf(f, V,   l, k, v) {
      while ((getline l < f) > 0) {
        if (l !~ /^[ \t\r\v\f]*[a-z_]+=/) continue
        k = l; sub(/=.*/, "", k); gsub(/[ \t\r\v\f]/, "", k)
        v = l; sub(/^[^=]*=/, "", v); sub(/#.*/, "", v); gsub(/[ \t\r]/, "", v); V[k] = v
      }
      close(f)
    }
    BEGIN {
      n = split("wakelock_action ltpo_video night_modem_idle net_screen_off_lte wifi_powersave gms_freeze doze_level doze_trim_whitelist ltpo_force ltpo_idle_speed sustained_temp_mode sustained_temp_enter perf_ceiling_pct cpu_vendor_unlock", K, " ")
      conf(C, V); conf(D, B)
      while ((getline l < S) > 0) { rec = 1; split(l, a, "\t"); if (a[1] == "governor") R[a[2]] = a[3] }
      for (i = 1; i <= n; i++) {
        k = K[i]; v = V[k]
        if (v != "") printf "cfg\tkey=%s\tvalue=%s\n", k, v
        if (rec) {
          v = R[k]; if (v == "") v = B[k]
          if (v != "") printf "cfgrec\tkey=%s\tvalue=%s\n", k, v
          if (v != "" && k == "wifi_powersave" && W == 0) printf "cfgna\tkey=%s\treason=no_wifi\n", k
        }
        if (v != "") { gsub(/[,:]/, "", v); h = h (h == "" ? "" : ",") k ":" v }
      }
      printf "h=%s\n", h (W == 0 && h != "" ? ",no_wifi:1" : "")
    }' 2>/dev/null)"
  _cf_nl='
'
  case "$_cf_out" in *"$_cf_nl"*) printf '%s\n' "${_cf_out%"$_cf_nl"*}" ;; esac
  _h_cfg="${_cf_out##*"$_cf_nl"}"; _h_cfg="${_h_cfg#h=}"
fi

# ----- capture history + trend (fix213, audit 8.2) --------------------------------
# A finished capture leaves one compact line in report_history.tsv; the NEXT report then
# answers the question no single-day report could: "did what I changed actually help?"
# Keyed by the capture's start minute (a re-opened report rewrites its own line instead
# of duplicating it), the last 12 kept. Strictly best-effort - on a device where the
# state dir is unwritable the report works exactly as before, just without a trend.
_hkv() { printf '%s\n' "$1" | grep -E "^$2[[:space:]]" | head -n 1 | tr '\t' '\n' | sed -n "s/^$3=//p"; }
_h_dp="$(_hkv "${_h_drain_line:-}" drain pctph)"
_h_np="$(_hkv "${_h_night_line:-}" night pctph)"
_h_cp="$(_hkv "${_h_thermal_line:-}" thermal cpu)"
_h_tc="$(_hkv "${_h_throttle_line:-}" throttle clamps)"
_h_on="$(_hkv "${_h_cover_line:-}" cover on_pct)"
_h_off="$(_hkv "${_h_cover_line:-}" cover off_min)"
_h_env() { sed -n "s/^$1:[[:space:]]*//p" "$_DIR/env.txt" 2>/dev/null | head -n 1 | tr -d '\t'; }
_h_device="$(_h_env device)"; _h_rom="$(_h_env oem_build)"; _h_mod="$(_h_env module_version)"
# Report plan stage 3 (I7, M10, M13, M27): what the NEXT report needs to tell a changed setting
# from a changed day - the settings fingerprint (the cfg keys above, k:v,...), the kernel
# stack id, whether an Evolution experiment ran a window inside this capture, and the
# minutes the recorder did not see (the phone off between reboots, framework restarts).
_h_stack="$(sed -n 's/^krilikd_stack_id=//p' "$_DIR/stack_timeline.txt" 2>/dev/null | tail -n 1 | tr -cd 'a-z0-9-' | cut -c1-20)"
_h_evo=0
[ -r "$_DIR/evo_lab.txt" ] && awk -F'|' -v t0="${_fs0:-0}" '$1 == "win" && NF >= 20 && $20 + 0 >= t0 + 0 { f = 1 } END { exit !f }' "$_DIR/evo_lab.txt" 2>/dev/null && _h_evo=1
_h_down="$(awk -F'|' '!/^#/ && $1 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ { s += $3 } END { printf "%d", s / 60 }' "$_DIR/reboots.txt" 2>/dev/null)"
_h_gap="${_h_down:-0}"
# Eternal log plan R4: the second pass compares the settings the captures ran with; it needs
# to know whether THIS capture ran an Evolution window and whether it is finished.
_h_fin=0; [ "$_running" = 0 ] && [ "$_process_alive" = 0 ] && _h_fin=1
printf 'hcur\tevo=%s\tfinal=%s\n' "$_h_evo" "$_h_fin"
_HF="$_STATE/report_history.tsv"
if [ -s "$_HF" ]; then
  # Up to seven earlier captures, newest first: the median the page compares with, and a
  # sparkline of the last seven. Lines written before stage 3 have 13 columns and keep
  # their 13 fields; the four new ones are appended only when the line has them.
  awk -F'\t' -v k="${_started:-}" '
    $1 != k { r[++n] = $0 }
    END {
      for (i = n; i >= 1 && s < 7; i--) {
        m = split(r[i], f, "\t"); s++
        printf "hist\tstarted=%s\tnight=%s\tdrain=%s\tjank=%s\tcpu=%s\tclamps=%s\tdevice=%s\trom=%s\tmod=%s\telapsed=%s\ton_pct=%s\toff_min=%s\tdm=%s", \
          f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10], f[11], f[12], f[13]
        if (m >= 17) printf "\tcfg=%s\tstack=%s\tevo=%s\tgap=%s", f[14], f[15], f[16], f[17]
        printf "\n"
      }
    }' "$_HF" 2>/dev/null
fi
if [ -z "${ASB_LK_DIGEST_NO_HISTORY:-}" ] && [ "$_running" = 0 ] && [ "$_process_alive" = 0 ] && [ -n "${_started:-}" ] && { [ -n "$_h_dp" ] || [ -n "$_h_np" ]; }; then
  if mkdir -p "$_STATE" 2>/dev/null && touch "$_HF" 2>/dev/null; then
    { awk -F'\t' -v k="$_started" '$1 != k' "$_HF" 2>/dev/null
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$_started" "${_h_np:--}" "${_h_dp:--}" "${_jp:--}" "${_h_cp:--}" "${_h_tc:--}" \
        "${_h_device:--}" "${_h_rom:--}" "${_h_mod:--}" "${_el:-0}" "${_h_on:--}" "${_h_off:--}" 3 "${_h_cfg:--}" "${_h_stack:--}" "$_h_evo" "${_h_gap:-0}"
    } | tail -n 12 > "$_HF.tmp" 2>/dev/null && mv "$_HF.tmp" "$_HF" 2>/dev/null || rm -f "$_HF.tmp"
  fi
fi

exit 0
