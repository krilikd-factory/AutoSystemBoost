#!/system/bin/sh
# asb_dsp_live.sh - sourced, not run. What AudioFlinger is doing with ASB's effect right now
# (fix135).
#
# The reports said "effect registered with audioflinger" and nothing else, so "the sound went
# flat" could be four different things with one symptom: the gain was lowered, the attach
# daemon let go of the effect (route not selected), the effect is attached but disabled, or
# AudioFlinger SUSPENDED it. The last one is a platform rule: when any app enables an effect
# on its own audio session, every effect of the global mix on that output is suspended until
# that app's effect goes away ("well behaved effect control panels" win). A suspended effect
# still shows as registered and enabled from the client side.
#
# asb_dsp_live_state [dump file] prints one line:
#   found=1 thread=AudioOut_1D type=MIXER rate=48000 session=0 state=ACTIVE enabled=y suspended=n others_enabled=0
#   found=0
# others_enabled counts effects enabled on per-app sessions on the same output - the ones
# that suspend global effects. The column names are read from the dump's own header line,
# so a platform that adds or drops a column is still parsed by name.
# rate (fix139) is the output thread's sample rate - a hi-res output runs at 96 or 192 kHz,
# and the effect follows it there. Input threads are skipped: the echo canceller and noise
# suppressor a call or a voice app enables live on capture sessions, which come after the
# outputs in the dump and were counted against the last output thread as "others_enabled".
asb_dsp_live_state() {
  if [ -n "${1:-}" ]; then
    cat "$1" 2>/dev/null
  else
    dumpsys media.audio_flinger 2>/dev/null
  fi | awk '
    /Output thread / {
      t = $0; sub(/.*name /, "", t)
      nm = t; sub(/,.*/, "", nm)
      ty = t; sub(/.*\(/, "", ty); sub(/\).*/, "", ty)
      cur = nm; curty = ty; next
    }
    /^[ \t]*(Input|Record) thread / { cur = ""; curty = ""; next }
    /^[ \t]*Sample rate: [0-9]+ Hz/ { if (cur != "" && !(cur in rt)) rt[cur] = $3; next }
    /Effect ID [0-9]+:/ { hdr = ""; vals = ""; next }
    /Session .*State/ {
      hdr = $0; gsub(/:/, "", hdr)
      if ((getline line) > 0) vals = line
      next
    }
    /- UUID: / {
      n = split(hdr, H, " "); split(vals, V, " ")
      ses = ""; st = ""; en = "?"; su = "?"
      for (i = 1; i <= n; i++) {
        if (H[i] == "Session") ses = V[i]
        else if (H[i] == "State") st = V[i]
        else if (H[i] == "Enabled") en = V[i]
        else if (H[i] == "Suspended") su = V[i]
      }
      u = $NF
      if (u ~ /^a5b10001-7e55-4c60-9f21-/) {
        if (!(found && fst + 0 == 3)) {
          found = 1; fth = cur; fty = curty; fses = ses; fst = st; fen = en; fsu = su
        }
      } else if (cur != "" && ses != "" && ses + 0 != 0 && en == "y") {
        oth[cur]++
      }
      hdr = ""; vals = ""
    }
    END {
      if (!found) { print "found=0"; exit }
      s = fst + 0
      nmx = "?"
      if (fst != "") {
        nmx = (s == 0) ? "IDLE" : (s == 1) ? "RESTART" : (s == 2) ? "STARTING" : (s == 3) ? "ACTIVE" : \
              (s == 4) ? "STOPPING" : (s == 5) ? "STOPPED" : (s == 6) ? "DESTROYED" : "?"
      }
      printf "found=1 thread=%s type=%s rate=%s session=%d state=%s enabled=%s suspended=%s others_enabled=%d\n", \
             (fth == "" ? "?" : fth), (fty == "" ? "?" : fty), ((fth in rt) ? rt[fth] : "?"), \
             fses + 0, nmx, fen, fsu, oth[fth] + 0
    }'
}

# One human line for asbdiag and the action screen.
asb_dsp_live_explain() {
  case "$1" in
    found=0*) echo "no live instance - the attach daemon is not holding the effect now (nothing playing on a selected output, or audioserver just restarted)" ;;
    *suspended=y*) echo "SUSPENDED by AudioFlinger - an app has its own effect enabled on this output, and global effects yield to it until that effect is released" ;;
    *state=ACTIVE*) echo "processing" ;;
    *enabled=n*) echo "attached but disabled" ;;
    *) echo "attached, idle (nothing playing through this output)" ;;
  esac
}

# asb_dsp_live_where [dump file] [route] - is the effect on the output the music plays on?
# (V66 test35)
#
# A global effect (session 0) sits on ONE output thread. When the music moves to another
# output - Bluetooth at 192 kHz opens its own thread - the effect can stay behind on the old,
# now silent mixer: state=STARTING there, "registered, enabled, not suspended", and nothing
# is processed. Reported from the field at +30 dB on LHDC 192 kHz: no difference on or off.
#   where=on_music  the effect is on a playing output of this route
#   where=stranded  music plays on a mixer output the effect is not on - a new attach
#                   places it there (Android puts a new global effect on the output that
#                   plays music)
#   where=offload   music plays on a compress-offload output (thread type 4): the decoder
#                   runs in the audio DSP and Android admits no effect without offload
#                   support there, so the effect waits on a mixer (05.12 log: AudioOut_9D
#                   type 4 on Bluetooth, the effect on the 48 kHz AudioOut_25). Only music
#                   that leaves offload can be processed - asb_dsp_follow.sh sees to that
#   where=direct    music plays on a direct, bit-perfect or MMAP output: Android lets no
#                   effect into those, whatever ASB does
#   where=idle      nothing plays on this route
#   where=none      the effect is not in the dump
# Then eff=<thread> eff_type=<type> play=<thread> play_type=<type> play_rate=<Hz>.
# "Plays" means a music track where the dump lists tracks (issue #29): a thread whose active
# tracks are only a notification, ringtone or alarm (stream type other than 3, usage other
# than media or game) is not the music output, so a notification on the effect's mixer does
# not hide music on an offload output. A dump without a track table keeps the older rule
# (any output out of standby).
#
# V66 test36: with the ringtone option on, the attacher holds a second instance on the primary
# output (/dev/.asb/dsp_ring: state=on io=<handle>; AudioFlinger names that thread AudioOut_<hex
# handle>). That instance is not the music's: it is left out of eff=, and the line ends with
#   ring=ok      one ASB instance on the primary output, as intended
#   ring=moved   none there: the policy carried it to the music output along with the music
#                instance (moveEffects), so the music gets both gains and ringtones get none
#   ring=shared  two on the primary output: the music moved there and brought its instance
# asb_dsp_follow.sh restarts the attacher for moved and shared. Without the option the line is
# unchanged.
# test44: an instance registered as the ringtone stream's default effect (via=session, io=0)
# lives on the ringtone track's own session and goes with it: there is no ring thread to check,
# and only the global sessions (0 and the output stage, -1) are counted below, so a ringtone
# playing with its own ASB instance never looks like the music effect.
asb_dsp_live_ring_thread() {
  _rs="${ASB_DSP_RING_STATE:-/dev/.asb/dsp_ring}"
  _rl="$(head -n 1 "$_rs" 2>/dev/null)"
  case "$_rl" in state=on" "*) ;; *) return 0 ;; esac
  case "$_rl" in *" via=session"*) return 0 ;; esac
  _ri="$(printf '%s\n' "$_rl" | sed -n 's/.* io=\([0-9][0-9]*\).*/\1/p')"
  [ -n "$_ri" ] && [ "$_ri" != 0 ] && printf 'AudioOut_%X' "$_ri"
}
asb_dsp_live_where() {
  _ring_th="$(asb_dsp_live_ring_thread)"
  if [ -n "${1:-}" ]; then
    cat "$1" 2>/dev/null
  else
    dumpsys media.audio_flinger 2>/dev/null
  fi | awk -v route="${2:-}" -v ringth="$_ring_th" '
    function tyname(s,   n) {
      if (s ~ /^[A-Z_]+$/) return s
      n = s + 0
      return (n == 0) ? "MIXER" : (n == 1) ? "DIRECT" : (n == 2) ? "DUPLICATING" : (n == 4) ? "OFFLOAD" : \
             (n == 5) ? "MMAP_PLAYBACK" : (n == 7) ? "SPATIALIZER" : (n == 8) ? "BIT_PERFECT" : "?"
    }
    /^[ \t]*Output thread / {
      t = $0; nm = t; sub(/.*name /, "", nm); sub(/,.*/, "", nm)
      ty = "?"
      if (t ~ /\(/) { ty = t; sub(/.*\(/, "", ty); sub(/\).*/, "", ty) }
      else if (t ~ /type [0-9]+/) { ty = t; sub(/.*type /, "", ty); sub(/[^0-9].*/, "", ty) }
      cur = nm; n++; ord[n] = nm; typ[nm] = tyname(ty); ses = "0"; next
    }
    /^[ \t]*(Input|Record|Mmap capture) thread / { cur = ""; next }
    cur == "" { next }
    # A FAST (low-latency) output cannot host the ASB effect - Android never attaches an aux
    # effect to a FAST track - so remember the flag per thread and treat such an output like
    # DIRECT below, instead of burning the attacher restart budget on something that will
    # never take the effect (fleet logs: result=reattached_still_stranded restarts=2,3,4 on
    # music sitting on a PRIMARY|FAST output while the effect was on a DEEP_BUFFER thread).
    /AudioStreamOut: .* flags 0x[0-9a-fA-F]+ \(/ {
      v = $0; sub(/.*flags 0x[0-9a-fA-F]+ \(/, "", v); sub(/\).*/, "", v)
      if (v ~ /FAST/) fast[cur] = 1
      next
    }
    /^[ \t]*Standby: / { v = $0; sub(/.*Standby: */, "", v); sub(/[^a-z].*/, "", v); sb[cur] = v; next }
    /^[ \t]*Sample rate: [0-9]+/ { if (!(cur in rt)) { v = $0; sub(/.*Sample rate: */, "", v); sub(/[^0-9].*/, "", v); rt[cur] = v }; next }
    /Output devices?:/ { dev[cur] = dev[cur] " " $0; next }
    /effects for session -?[0-9]+/ { ses = $0; sub(/.*effects for session /, "", ses); sub(/[^-0-9].*/, "", ses); next }
    /- UUID: a5b10001-7e55-4c60-9f21-/ { if (ses == "0" || ses == "-1") effc[cur]++; next }
    / (yes|no) / {
      ai = 0
      for (k = 1; k <= NF; k++) if ($k == "yes" || $k == "no") { ai = k; break }
      if (ai) for (k = ai + 1; k + 4 <= NF; k++) {
        if (length($k) != 8 || length($(k + 1)) != 8) continue
        if ($k !~ /^[0-9A-Fa-f]+$/ || $(k + 1) !~ /^[0-9A-Fa-f]+$/ || $(k + 3) !~ /^[0-9]+$/) continue
        trk[cur] = 1
        u = tolower($(k + 4)); sub(/^0x/, "", u)
        if ($ai == "yes" && ($(k + 3) == 3 || u == "1" || u == "e")) mus[cur] = 1
        break
      }
      next
    }
    END {
      eff = ""
      for (i = 1; i <= n; i++) {
        x = ord[i]; m = effc[x] + 0
        if (ringth != "" && x == ringth) m--
        if (m > 0 && eff == "") eff = x
      }
      rs = ""
      if (ringth != "") rs = (effc[ringth] + 0 == 0) ? "moved" : (effc[ringth] + 0 >= 2) ? "shared" : "ok"
      re = ""
      if (route == "bt") re = "BLUETOOTH_A2DP|BLUETOOTH_BLE|BLE_HEADSET|BLE_SPEAKER|BLE_BROADCAST|bt_a2dp|ble_"
      else if (route == "speaker") re = "SPEAKER"
      else if (route == "wired") re = "WIRED|USB|HEADSET|HEADPHONE|LINE"
      if (eff == "") { print "where=none" (rs == "" ? "" : " ring=" rs " ring_th=" ringth); exit }
      play = ""; pm = ""
      for (i = 1; i <= n; i++) {
        x = ord[i]
        if (sb[x] != "no") continue
        if (re != "" && dev[x] != "" && dev[x] !~ re) continue
        if (trk[x] && !mus[x]) continue
        if (x == eff) { play = x; pm = ""; break }
        if (mus[x] && pm == "") pm = x
        if (play == "") play = x
      }
      if (pm != "") play = pm
      if (play == "") w = "idle"
      else if (play == eff) w = "on_music"
      else if (typ[play] == "OFFLOAD") w = "offload"
      else if (typ[play] ~ /^(DIRECT|BIT_PERFECT|MMAP_PLAYBACK)$/) w = "direct"
      else if (fast[play]) w = "direct"
      else w = "stranded"
      printf "where=%s eff=%s eff_type=%s play=%s play_type=%s play_rate=%s%s\n", w, eff, typ[eff], \
             (play == "" ? "-" : play), (play == "" ? "-" : typ[play]), ((play in rt) ? rt[play] : "?"), \
             (rs == "" ? "" : " ring=" rs " ring_th=" ringth)
    }'
}

# A stranded effect a new attach cannot place: the attacher asks for the global mix and leaves the
# output to the audio policy, which on some phones always answers with the deep-buffer output, also
# while the music plays on the primary (fast) one. A restart lands on the same thread again, so
# after two of them under one audioserver asb_dsp_follow.sh stops asking for that pair.
# /dev/.asb/dsp_follow_held keeps the last pair in one line:
#   route= eff= play= audioserver=<pid> fails=<n>
# asb_dsp_live_pair prints that line's key for a look ($1) and route ($2): nothing for a look that
# is not stranded, for one where the ringtone instance is misplaced too (a restart does fix that),
# or when audioserver's pid is not known.
asb_dsp_live_pair() {
  case "$1" in *" ring=moved"*|*" ring=shared"*) return 0 ;; "where=stranded eff="*) ;; *) return 0 ;; esac
  _pe="${1#* eff=}"; _pe="${_pe%% *}"; _pp="${1#* play=}"; _pp="${_pp%% *}"
  _pa="$(pidof audioserver 2>/dev/null)"; _pa="${_pa%% *}"
  case "$_pa" in ''|*[!0-9]*) return 0 ;; esac
  echo "route=${2:--} eff=$_pe play=$_pp audioserver=$_pa"
}
# asb_dsp_live_fails LOOK ROUTE - how many restarts in a row left this very pair stranded.
asb_dsp_live_fails() {
  _hn=0; _hl=""
  [ -r "${ASB_DSP_FOLLOW_HELD:-/dev/.asb/dsp_follow_held}" ] && \
    { IFS= read -r _hl < "${ASB_DSP_FOLLOW_HELD:-/dev/.asb/dsp_follow_held}"; } 2>/dev/null
  if [ -n "$_hl" ]; then
    _hk="$(asb_dsp_live_pair "$1" "${2:-}")"
    [ -n "$_hk" ] && [ "${_hl% fails=*}" = "$_hk" ] && _hn="${_hl##* fails=}"
  fi
  case "$_hn" in ''|*[!0-9]*) _hn=0 ;; esac
  echo "$_hn"
}
asb_dsp_live_held() { [ "$(asb_dsp_live_fails "$1" "${2:-}")" -ge 2 ]; }

# Every output thread in one line each (V66 test36, for asbdiag): name, type, rate, standby,
# devices, and how many ASB instances sit on it. The 05.12 capture had the effect ACTIVE on a
# 48 kHz mixer with Bluetooth at 192 kHz and nothing audible; without the other threads there
# was no telling where the music really went.
asb_dsp_live_threads() {
  if [ -n "${1:-}" ]; then
    cat "$1" 2>/dev/null
  else
    dumpsys media.audio_flinger 2>/dev/null
  fi | awk '
    function tyname(s,   n) {
      if (s !~ /^[0-9]+$/) return s
      n = s + 0
      return (n == 0) ? "MIXER" : (n == 1) ? "DIRECT" : (n == 2) ? "DUPLICATING" : (n == 4) ? "OFFLOAD" : \
             (n == 5) ? "MMAP_PLAYBACK" : (n == 7) ? "SPATIALIZER" : (n == 8) ? "BIT_PERFECT" : s
    }
    function out() { if (nm != "") printf "%s type=%s rate=%s standby=%s dev=%s asb=%d%s\n", nm, tyname(ty), (rt == "" ? "?" : rt), (sb == "" ? "?" : sb), (dv == "" ? "-" : dv), ef, (fg == "" ? "" : " flags=" fg) }
    /^[ \t]*Output thread / {
      out(); t = $0; nm = t; sub(/.*name /, "", nm); sub(/,.*/, "", nm)
      ty = "?"
      if (t ~ /\(/) { ty = t; sub(/.*\(/, "", ty); sub(/\).*/, "", ty) }
      else if (t ~ /type [0-9]+/) { ty = t; sub(/.*type /, "", ty); sub(/[^0-9].*/, "", ty) }
      rt = ""; sb = ""; dv = ""; ef = 0; fg = ""; next
    }
    /^[ \t]*(Input|Record|Mmap capture) thread / { out(); nm = ""; next }
    nm == "" { next }
    /^[ \t]*Standby: / && sb == "" { v = $0; sub(/.*Standby: */, "", v); sub(/[^a-z].*/, "", v); sb = v; next }
    /^[ \t]*Sample rate: [0-9]+/ && rt == "" { v = $0; sub(/.*Sample rate: */, "", v); sub(/[^0-9].*/, "", v); rt = v; next }
    /Output devices?:/ && dv == "" { v = $0; if (v ~ /\(/) { sub(/.*\(/, "", v); sub(/\).*/, "", v) } else { sub(/.*: */, "", v) }; gsub(/AUDIO_DEVICE_OUT_/, "", v); gsub(/[ \t]+/, "", v); dv = v; next }
    /AudioStreamOut: .* flags 0x[0-9a-fA-F]+ \(/ && fg == "" { v = $0; sub(/.*flags 0x[0-9a-fA-F]+ \(/, "", v); sub(/\).*/, "", v); gsub(/AUDIO_OUTPUT_FLAG_/, "", v); gsub(/[ \t]/, "", v); fg = v; next }
    /- UUID: a5b10001-7e55-4c60-9f21-/ { ef++; next }
    END { out() }' | head -n 16
}

# asb_dsp_live_a2dp_ports [audio_policy dump] - the connected A2DP device's own profile (the
# rates a mixer may open at), then the output mix ports audio policy can route to Bluetooth
# A2DP: name, flags, formats, sample rates. The DSP needs the music on a mixer; a
# player's Hi-Res mode takes a DIRECT port instead, and the mixer runs at whatever rate its own
# port allows. Device addresses are never printed: a port counts as A2DP from the device type.
asb_dsp_live_a2dp_ports() {
  if [ -n "${1:-}" ]; then
    cat "$1" 2>/dev/null
  else
    dumpsys media.audio_policy 2>/dev/null
  fi | awk '
    function add(l, v) { if (v == "" || index("," l ",", "," v ",")) return l; return (l == "") ? v : l "," v }
    function out() {
      if (pn != "" && a2) printf "module=%s port=\"%s\" flags=%s formats=%s rates=%s\n", mod, pn, (fl == "" ? "-" : fl), (fm == "" ? "-" : fm), (rs == "" ? "-" : rs)
      pn = ""; a2 = 0
    }
    function dout() { if (da) printf "device=BLUETOOTH_A2DP rates=%s formats=%s\n", (dr == "" ? "-" : dr), (df == "" ? "-" : df); da = 0; dr = ""; df = "" }
    /Available output devices/ { av = 1; next }
    av && /Available input devices|Hardware modules \(/ { dout(); av = 0 }
    av && /Port ID: / { dout(); da = ($0 ~ /BLUETOOTH_A2DP/) ? 1 : 0; next }
    av && da && /AUDIO_FORMAT_[A-Z0-9_]+/ && /"; / { v = $0; sub(/.*AUDIO_FORMAT_/, "", v); sub(/[^A-Z0-9_].*/, "", v); df = add(df, v); next }
    av && da && /sampling rates: / { v = $0; sub(/.*sampling rates: */, "", v); gsub(/[ \t]/, "", v); n = split(v, a, ","); for (i = 1; i <= n; i++) dr = add(dr, a[i]); next }
    /Hardware modules \(/ { hw = 1; next }
    !hw { next }
    /^ *[0-9]+\. Handle: [0-9-]+; "/ { out(); m = $0; sub(/^[^"]*"/, "", m); sub(/".*/, "", m); mod = m; sec = ""; next }
    /- Output MixPorts/ { out(); sec = "out"; next }
    /- (Input MixPorts|Declared devices|Dynamic devices|Audio Routes)|[Dd]ump:/ { out(); sec = ""; next }
    sec != "out" { next }
    /^ *[0-9]+\. "[^"]*"; 0x[0-9a-fA-F]+/ {
      out(); p = $0; sub(/^[^"]*"/, "", p); n = p; sub(/".*/, "", n); pn = n
      f = p; sub(/^[^;]*; */, "", f)
      if (f ~ /\(/) { sub(/^[^(]*\(/, "", f); sub(/\)[^)]*$/, "", f) }
      gsub(/AUDIO_OUTPUT_FLAG_/, "", f); gsub(/[ \t]/, "", f); fl = f; fm = ""; rs = ""
      a2 = (mod ~ /[Aa]2[Dd][Pp]|[Bb]luetooth/) ? 1 : 0; next
    }
    pn == "" { next }
    /AUDIO_FORMAT_[A-Z0-9_]+/ && /"; / {
      v = $0; sub(/.*AUDIO_FORMAT_/, "", v); sub(/[^A-Z0-9_].*/, "", v); fm = add(fm, v)
      if ($0 ~ /\[dynamic rates\]/) rs = add(rs, "dynamic"); next
    }
    /sampling rates: / { v = $0; sub(/.*sampling rates: */, "", v); gsub(/[ \t]/, "", v); n = split(v, a, ","); for (i = 1; i <= n; i++) rs = add(rs, a[i]); next }
    /BLUETOOTH_A2DP/ { a2 = 1; next }
    END { dout(); out() }' | head -n 12
}

# asb_dsp_live_a2dp_xml [file...] - the same ports as the vendor XML files declare them, for
# comparing what the HAL reports with what is on disk: mix ports whose name says Bluetooth,
# A2DP or hi-res, and the routes into an A2DP sink.
asb_dsp_live_a2dp_xml() {
  _adx_f="$*"
  [ -n "$_adx_f" ] || _adx_f="$(ls /vendor/etc/audio_policy_configuration*.xml /vendor/etc/audio/*/audio_policy_configuration*.xml /vendor/etc/audio/audio_policy_configuration*.xml /odm/etc/audio_policy_configuration*.xml /odm/etc/audio/*/audio_policy_configuration*.xml /vendor/etc/bluetooth_audio_policy_configuration*.xml 2>/dev/null)"
  for _adx in $_adx_f; do
    [ -r "$_adx" ] || continue
    awk -v F="$_adx" '
      function attr(s, k,   v) { v = s; if (v !~ (k "=\"")) return ""; sub(".*" k "=\"", "", v); sub(/".*/, "", v); return v }
      /<mixPort/ { mp = 1; nm = attr($0, "name"); rl = attr($0, "role"); fl = attr($0, "flags"); rs = "" }
      mp && /<profile/ { v = attr($0, "samplingRates"); if (v != "") rs = (rs == "") ? v : rs "," v }
      mp && (/<\/mixPort>/ || (/<mixPort/ && /\/>/)) {
        mp = 0
        if (rl == "source" && nm ~ /[Aa]2[Dd][Pp]|[Bb]luetooth|BT|[Hh]i-?[Rr]es|[Hh][Ii][Ff][Ii]/) { printf "%s: mixPort \"%s\" flags=%s rates=%s\n", F, nm, (fl == "" ? "-" : fl), (rs == "" ? "dynamic" : rs); c++ }
      }
      /<route/ { rb = ""; ro = 1 }
      ro { rb = rb " " $0; if ($0 ~ /\/>|<\/route>/) { ro = 0; sk = attr(rb, "sink"); if (sk ~ /A2DP/) { printf "%s: route %s <- %s\n", F, sk, attr(rb, "sources"); c++ } } }
      c >= 10 { exit }' "$_adx" 2>/dev/null
  done | head -n 16
}

# DSP plan D1: the latency journal asb_dsp_follow.sh keeps in /dev/.asb/dsp_latency (one line per
# music start, the last 20). asb_dsp_latency_rows [file] [n] prints the newest n first, one per
# line: clock route within path landed result (the fields the action screen words; "-" for one
# a line does not have).
asb_dsp_latency_rows() {
  _lf="${1:-${ASB_DSP_LATENCY_LOG:-/dev/.asb/dsp_latency}}"
  [ -s "$_lf" ] || return 0
  tail -n "${2:-20}" "$_lf" 2>/dev/null | awk '
    { split("", v)
      for (i = 1; i <= NF; i++) { p = index($i, "="); if (p > 1) v[substr($i, 1, p - 1)] = substr($i, p + 1) }
      r[NR] = sprintf("%s %s %s %s %s %s", f(v["clock"]), f(v["route"]), f(v["within"]), f(v["path"]), f(v["landed"]), f(v["result"])) }
    function f(s) { return (s == "") ? "-" : s }
    END { for (i = NR; i >= 1; i--) print r[i] }'
}
