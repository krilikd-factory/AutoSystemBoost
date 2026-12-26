#!/system/bin/sh
# Infirmary: an app that refuses to open because of the certificate a keystore module hands it.
# Picks, keeps and undoes one setting per app in the installed keystore module's own config:
#   txt  - Tricky Store, Tricky Store OSS, TEESimulator-RS, AlwaysStrong (target.txt, "?" / "!")
#   ini  - Tricky Store with config.ini ([target], the same suffixes)
#   json - TEESimulator (config.json, one profile per mode)
#   toml - OhMyKeymint (injector.toml, an app is in the list or not)
# Modes: edit = the phone's own certificate with a few fields changed, gen = a new certificate,
# off = the module leaves the app alone. The keybox is never opened.
# Usage: asb_keystore_fix.sh status|list|trial|find PKG|answer yes|no|cancel|set PKG MODE|
#        remove PKG|apply|restore-all
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
STATE_DIR="${ASB_KF_STATE_DIR:-/data/adb/asb/keystore_fix}"
ADB="${ASB_KF_ADB:-/data/adb}"
OMK="${ASB_KF_OMK:-/data/misc/keystore/omk}"
BOOT_ID="${ASB_KF_BOOT_ID:-/proc/sys/kernel/random/boot_id}"
SYSPROP="${ASB_KF_SYSPROP:-/system/build.prop}"
WATCH="${ASB_KF_WATCH:-10}"
SETTLE="${ASB_KF_SETTLE:-2}"
LIST="$STATE_DIR/apps"
TRIAL="$STATE_DIR/trial"
TS="$ADB/tricky_store"
ASB_LTPO_LOCK_DIR="$STATE_DIR/run.lock"
[ -r "$MODDIR/runtime/asb_ltpo_lock.sh" ] || { echo 'error=lock_helper_missing'; exit 1; }
. "$MODDIR/runtime/asb_ltpo_lock.sh"

valid_package() {
  [ "${#1}" -le 127 ] || return 1
  case "$1" in ''|*[!A-Za-z0-9._]*|.*|*.|*..*) return 1 ;; *.*) return 0 ;; esac
  return 1
}
protected_package() {
  case "$1" in
    android|android.*|com.android.*|com.google.android.gms|com.google.android.gsf|com.qualcomm.*|com.qti.*) return 0 ;;
  esac
  return 1
}
clean() { printf '%s' "$1" | tr -cd 'A-Za-z0-9 ._()+-' | cut -c1-60; }

# ---- which module, which file ----
alive() { [ -d "$ADB/modules/$1" ] && [ ! -e "$ADB/modules/$1/disable" ] && [ ! -e "$ADB/modules/$1/remove" ]; }
detect() {
  KIND=none; CFG=''; MODES=''; NAME=''; DATES=0; _dm=''
  if alive teesim && [ -s "$ADB/teesim/config.json" ]; then
    KIND=json; CFG="$ADB/teesim/config.json"; MODES='edit gen off'; _dm=teesim
  elif alive tricky_store && [ -s "$TS/config.ini" ]; then
    KIND=ini; CFG="$TS/config.ini"; MODES='edit gen off'; _dm=tricky_store
  elif alive tricky_store && [ -f "$TS/target.txt" ]; then
    KIND=txt; CFG="$TS/target.txt"; MODES='edit gen off'; _dm=tricky_store
  elif alive oh_my_keymint && [ -s "$OMK/injector.toml" ]; then
    KIND=toml; CFG="$OMK/injector.toml"; MODES='gen off'; _dm=oh_my_keymint
  fi
  [ "$KIND" = none ] && return 1
  [ -L "$CFG" ] && { KIND=none; return 1; }
  _mp="$ADB/modules/$_dm/module.prop"
  NAME="$(clean "$(sed -n 's/^name=//p' "$_mp" 2>/dev/null | head -n 1)")"
  # Per-app patch dates exist only in the open forks. They are safe only while the system says
  # its real date: a module that also changes the property keeps the two in step by itself.
  if [ "$KIND" = txt ] && grep -qiE 'TrickyStoreOSS|Tricky Store OSS|TEESimulator|TEE-Simulator|AlwaysStrong' "$_mp" 2>/dev/null; then
    _now="$(getprop ro.build.version.security_patch 2>/dev/null)"
    _own="$(sed -n 's/^ro\.build\.version\.security_patch=//p' "$SYSPROP" 2>/dev/null | head -n 1 | tr -d ' \r')"
    [ -n "$_own" ] && [ "$_now" = "$_own" ] && DATES=1
  fi
  return 0
}
has_mode() { case " $MODES " in *" $1 "*) return 0 ;; esac; return 1; }

# ---- the four formats ----
_txt_awk='
function base(l) { sub(/\r$/, "", l); sub(/#.*$/, "", l); if (I) sub(/;.*$/, "", l)
  gsub(/^[ \t]+|[ \t]+$/, "", l); return l }
# "off" keeps the line as a comment, so it comes back in its own place and keybox section.
{ was = 0; l = $0; if (sub(/^#asb-off /, "", l)) was = 1; l = base(l) }
l ~ /^\[.*\]$/ { sec = l; if (W == "") next; print; next }
{ q = l; s = ""
  if (q ~ /[!?]$/) { s = substr(q, length(q), 1); q = substr(q, 1, length(q) - 1); gsub(/[ \t]+$/, "", q) }
  if (q == P && (!I || sec == "[target]")) {
    if (W == "") { if (!was) m = (s == "!") ? "gen" : (s == "?") ? "edit" : "auto"; next }
    if (W == "off" && !put) print "#asb-off " P; else if (W != "drop" && !put) print P S
    put = 1; next }
  if (W != "") print }
END { if (W == "") { print (m == "" ? "off" : m); exit }
}'

_txt() {   # $1 package, $2 mode or nothing to read it
  _tc=0; [ "$KIND" = ini ] && _tc=1
  case "$2" in edit) _ts='?' ;; gen) _ts='!' ;; *) _ts='' ;; esac
  case "$2" in edit|gen|auto)
    if ! grep -qE "^(#asb-off )?[[:space:]]*$(printf '%s' "$1" | sed 's/\./\\./g')[[:space:]]*[!?]?[[:space:]]*([#;].*)?\$" "$CFG" 2>/dev/null; then
      # A new line goes first: further down it could fall under another keybox section.
      if [ "$KIND" = txt ]; then printf '%s%s\n' "$1" "$_ts"; cat "$CFG"
      else awk -v L="$1$_ts" '{ print } !d && /^[ \t]*\[target\]/ { print L; d = 1 } END { if (!d) { print "[target]"; print L } }' "$CFG"; fi
      return
    fi ;;
  esac
  awk -v P="$1" -v W="$2" -v S="$_ts" -v I="$_tc" "$_txt_awk" "$CFG"
}

_toml() {
  awk -v P="$1" -v W="$2" '
    function strings(l,   a) { if (l ~ /^[ \t]*#/) { note[++c] = l; return "" }
      sub(/#.*$/, "", l)
      while (match(l, /"[^"]*"/)) { a = substr(l, RSTART + 1, RLENGTH - 2); l = substr(l, RSTART + RLENGTH); if (a == P) hit = 1; else if (a != "") k[++n] = a }
      return l }
    function emit(   i) { print "scoop = ["; for (i = 1; i <= c; i++) print note[i]; for (i = 1; i <= n; i++) print "  \"" k[i] "\","; if (W != "off") print "  \"" P "\","; print "]" }
    !done && !cap && /^[ \t]*scoop[ \t]*=/ { cap = 1 }
    cap { r = strings($0); if (r ~ /\]/) { cap = 0; done = 1; if (W != "") emit() } next }
    W != "" { print }
    END { if (!done) exit 3; if (W == "") print (hit ? "gen" : "off") }' "$CFG"
}

# TEESimulator: a mode belongs to a profile and an app to exactly one profile. The app moves into
# asb_edit / asb_gen, a copy of the profile it came from; everything else is written back as it was.
# Another module writes the same file and can put a line back into a second profile. Such an entry
# reads as "dup", which is no mode, so the next pass moves the app into one profile again.
_json() {   # $1 package, $2 "", edit, gen, off, drop or p:PROFILE
  awk -v P="$1" -v W="$2" '
    function str(s) { return substr(s, 2, length(s) - 2) }
    function lex(s,   i, c, b, e, len) {
      len = length(s); i = 1
      while (i <= len) {
        c = substr(s, i, 1)
        if (rem) { if (substr(s, i, 2) == "*/") { rem = 0; i++ } i++; continue }
        if (c ~ /[ \t\r\n]/) { i++; continue }
        if (c == "/" && substr(s, i + 1, 1) == "/") return
        if (c == "/" && substr(s, i + 1, 1) == "*") { rem = 1; i += 2; continue }
        if (c == "\"") { b = c; i++; e = 0
          while (i <= len) { c = substr(s, i, 1); b = b c; i++; if (e) e = 0; else if (c == "\\") e = 1; else if (c == "\"") break }
          t[++n] = b; continue }
        if (index("{}[]:,", c)) { t[++n] = c; i++; continue }
        b = ""
        while (i <= len) { c = substr(s, i, 1); if (c ~ /[ \t\r\n]/ || index("{}[]:,\"", c)) break; b = b c; i++ }
        t[++n] = b
      } }
    function skip(i,   d) {   # index of the last token of the value at i
      if (t[i] != "{" && t[i] != "[") return i
      d = 0
      for (; i <= n; i++) { if (t[i] == "{" || t[i] == "[") d++; else if (t[i] == "}" || t[i] == "]") { d--; if (!d) return i } }
      bad = 1; return n }
    function flat(a, b,   i, o) { o = ""; for (i = a; i <= b; i++) o = o t[i] (t[i] == "," || t[i] == ":" ? " " : ""); return o }
    function mine(a) { return a == P || (index(a, P "@") == 1 && substr(a, length(P) + 2) ~ /^[0-9]+$/) }
    function body(p, mode, list, copy,   i, o, k) {
      o = "      \"mode\": \"" mode "\""
      for (i = 1; i <= kn[p]; i++) { k = key[p, i]
        if (k == "mode" || k == "apps" || (copy && (k == "autoIncludeNewApps" || k == "applyProperties"))) continue
        o = o ",\n      \"" k "\": " val[p, i] }
      return o ",\n      \"apps\": [" list "]" }
    { lex($0) }
    END {
      if (t[1] != "{" || skip(1) != n) exit 3
      for (i = 2; i < n; i++) {
        k = str(t[i]); if (t[i + 1] != ":") exit 3
        a = i + 2; b = skip(a)
        if (k != "profiles") top[++tn] = "  " t[i] ": " flat(a, b)
        else {
          if (t[a] != "{") exit 3
          for (j = a + 1; j < b; j++) {
            p = str(t[j]); if (t[j + 1] != ":" || t[j + 2] != "{") exit 3
            pe = skip(j + 2); ord[++pn] = p; at[p] = pn; md[p] = "patch"
            for (x = j + 3; x < pe; x++) {
              k = str(t[x]); if (t[x + 1] != ":") exit 3
              y = x + 2; z = skip(y); key[p, ++kn[p]] = k; val[p, kn[p]] = flat(y, z)
              if (k == "mode") md[p] = str(t[y])
              if (k == "autoIncludeNewApps" && t[y] == "true") { auto = p; au[p] = 1 }
              if (k == "apps") for (q = y + 1; q < z; q++) if (t[q] != ",") {
                if (mine(str(t[q]))) { own = p; if (held[t[q]]++) dup = 1; else own_txt = own_txt (own_txt == "" ? "" : ", ") t[q] }
                else { li[p] = li[p] (li[p] == "" ? "" : ", ") t[q]; ln[p]++ } }
              x = z + 1; if (t[x] != "," && x != pe) exit 3
            }
            j = pe + 1; if (t[j] != "," && j != b) exit 3
          }
        }
        i = b + 1; if (t[i] != "," && i != n) exit 3
      }
      if (bad || !pn) exit 3
      if (W == "") { p = own != "" ? own : auto
        if (p == "") print "off|"; else print (dup ? "dup" : md[p] == "generation" ? "gen" : "edit") "|" own
        exit }
      if (W == "off" && auto != "") exit 4
      if (own_txt == "") own_txt = "\"" P "\""
      from = own != "" ? own : auto != "" ? auto : ("default" in at) ? "default" : ord[1]
      if (W == "edit" || W == "gen") dst = "asb_" W
      else if (W ~ /^p:/) { dst = substr(W, 3); if (!(dst in at)) dst = ("default" in at) ? "default" : ord[1] }
      if (dst != "") { if (!(dst in at)) { ord[++pn] = dst; fresh = dst }
        li[dst] = li[dst] (li[dst] == "" ? "" : ", ") own_txt; ln[dst]++ }
      for (i = 1; i <= pn; i++) { p = ord[i]
        if (!ln[p] && !(p in au)) { if (p ~ /^asb_/) continue; exit 5 }
        out = out (out == "" ? "" : ",\n") "    \"" p "\": {\n" \
          (p == fresh ? body(from, W == "gen" ? "generation" : "patch", li[p], 1) : body(p, md[p], li[p], 0)) "\n    }" }
      print "{"; for (i = 1; i <= tn; i++) print top[i] ","
      print "  \"profiles\": {\n" out "\n  }\n}"
    }' "$CFG"
}

current() {   # the app mode in the module config right now
  case "$KIND" in
    txt|ini) _txt "$1" '' ;;
    toml) _toml "$1" '' ;;
    json) _cj="$(_json "$1" '')" || return 1; printf '%s\n' "${_cj%%"|"*}" ;;
    *) return 1 ;;
  esac
}
origin() {   # what to give back later
  if [ "$KIND" = json ]; then
    _oj="$(_json "$1" '')" || return 1; _oj="${_oj#*"|"}"
    case "$_oj" in '') echo off ;; asb_*|*[!A-Za-z0-9_-]*) echo p:default ;; *) echo "p:$_oj" ;; esac
  else current "$1"; fi
}
# The module watches the file: write into the same inode, so its owner, mode and label stay.
commit() {   # $1 file, $2 new content
  cmp -s "$1" "$2" 2>/dev/null && return 0
  cat "$2" > "$1" 2>/dev/null && cmp -s "$1" "$2"
}
# The app lists have a second writer with a lock of its own: a file that changed while the new text
# was being built is read again, so the other writer's change is not lost.
write_mode() {   # $1 package, $2 mode or a value from origin()
  _wm="$2"; _new="$STATE_DIR/.new.$$"; _wn=0
  while :; do
    _src="$(cksum < "$CFG" 2>/dev/null)"
    case "$KIND" in
      json) case "$_wm" in auto) _wm=p:default ;; esac; _json "$1" "$_wm" > "$_new" ;;
      toml) case "$_wm" in off|drop) _wm=off ;; *) _wm=gen ;; esac; _toml "$1" "$_wm" > "$_new" ;;
      *) case "$_wm" in p:*) _wm=auto ;; esac; _txt "$1" "$_wm" > "$_new" ;;
    esac
    _rc=$?
    [ "$(cksum < "$CFG" 2>/dev/null)" = "$_src" ] && break
    _wn=$((_wn + 1)); [ $_wn -lt 3 ] || { _rc=1; break; }
  done
  [ $_rc = 0 ] && { [ -s "$_new" ] || [ "$KIND" = txt ]; } && commit "$CFG" "$_new"; _rc2=$?
  rm -f -- "$_new" 2>/dev/null
  [ $_rc = 0 ] && return $_rc2
  return $_rc
}

# ---- the phone's own patch dates for one app (txt forks) ----
SP="$TS/security_patch.txt"
dates_have() { grep -qxF "[$1]" "$SP" 2>/dev/null; }
dates_add() {   # success only when ASB added the section
  [ "$DATES" = 1 ] && [ ! -L "$SP" ] && ! dates_have "$1" || return 1
  _new="$STATE_DIR/.new.$$"
  { [ -s "$SP" ] && awk '{ print }' "$SP"; printf '[%s]\nall=device_default\n' "$1"; } > "$_new"
  _had=0; [ -f "$SP" ] && _had=1
  commit "$SP" "$_new"; _rc=$?; rm -f -- "$_new" 2>/dev/null
  [ $_had = 1 ] || chmod 0644 "$SP" 2>/dev/null
  return $_rc
}
dates_drop() {   # only the two lines ASB wrote
  [ "$KIND" = txt ] && [ -f "$SP" ] && [ ! -L "$SP" ] || return 0
  _new="$STATE_DIR/.new.$$"
  awk -v h="[$1]" '{ L[NR] = $0 } END { for (i = 1; i <= NR; i++) {
    if (L[i] == h && L[i + 1] == "all=device_default" && (i + 2 > NR || L[i + 2] ~ /^[ \t]*(\[|$)/)) { i++; continue } print L[i] } }' "$SP" > "$_new" && commit "$SP" "$_new"
  rm -f -- "$_new" 2>/dev/null
}
put_mode() {   # mode plus dates; DATED says whether the dates are ASB's
  write_mode "$1" "$2" || return $?
  DATED=0
  case "$2" in edit|gen) dates_add "$1" && DATED=1 ;; esac
  return 0
}
give_back() { [ "${3:-0}" = 1 ] && dates_drop "$1"
  _gb="$2"; [ "$_gb" = off ] && _gb=drop
  write_mode "$1" "$_gb"; }

# ---- saved choices: package|mode|before|dates ----
row() { awk -F'|' -v p="$1" '$1 == p { print; exit }' "$LIST" 2>/dev/null; }
field() { printf '%s' "$1" | cut -d'|' -f"$2"; }
save() {   # $1 package, $2 new row or nothing
  _st="$STATE_DIR/.apps.$$"
  { awk -F'|' -v p="$1" '$1 != p' "$LIST" 2>/dev/null; [ -z "$2" ] || printf '%s\n' "$2"; } > "$_st" && mv -f "$_st" "$LIST"
}

begin() {
  umask 077
  mkdir -p "$STATE_DIR" 2>/dev/null && [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] || { echo 'error=state_dir'; exit 1; }
  asb_ltpo_lock || { echo 'error=busy'; exit 1; }
  trap 'asb_ltpo_unlock' EXIT
  trap 'exit 1' HUP INT TERM
}

# ---- trial: change one setting, open the app, look, ask ----
tget() { sed -n "s/^$1=//p" "$TRIAL" 2>/dev/null | head -n 1; }
tput() {   # tput key value [key value ...]
  _tt="$STATE_DIR/.trial.$$"
  while [ $# -ge 2 ]; do
    { grep -v "^$1=" "$TRIAL" 2>/dev/null; printf '%s=%s\n' "$1" "$2"; } > "$_tt" && mv -f "$_tt" "$TRIAL"; shift 2
  done
}
bootid() { tr -cd 'a-f0-9-' < "$BOOT_ID" 2>/dev/null | cut -c1-40; }
tbusy() { [ "$(tget state)" = run ] && [ "$(tget boot)" = "$(bootid)" ] && _tp="$(tget pid)" && [ -n "$_tp" ] && kill -0 "$_tp" 2>/dev/null; }
trial_undo() {   # back to what the app had before the search
  _up="$(tget pkg)"; [ -n "$_up" ] || return 0
  _ur="$(row "$_up")"
  if [ -n "$_ur" ]; then
    [ "$(tget dated)" = 1 ] && [ "$(field "$_ur" 4)" != 1 ] && dates_drop "$_up"
    write_mode "$_up" "$(field "$_ur" 2)"
  else give_back "$_up" "$(tget orig)" "$(tget dated)"; fi
}
# refused: the main process ran and died, or the system logged its crash. asks: it is running, or
# nothing of it was seen (an app may use another process name) - then only the owner can tell.
look() {
  _i=0; _seen=0; _dead=0
  while [ $_i -lt "$WATCH" ]; do
    if pidof "$1" >/dev/null 2>&1; then _seen=1; _dead=0
    elif [ $_seen = 1 ]; then _dead=$((_dead + 1)); [ $_dead -ge 2 ] && { echo refused; return; }
    elif [ $_i -ge 2 ] && logcat -b events -d -T "$2" 2>/dev/null | grep -E 'am_crash' | grep -qF ",$1,"; then echo refused; return; fi
    sleep 1; _i=$((_i + 1))
  done
  echo ask
}
launch() {
  _c="$(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER "$1" 2>/dev/null | tail -n 1)"
  case "$_c" in
    "$1"/*) am start -n "$_c" >/dev/null 2>&1 ;;
    *) monkey -p "$1" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 ;;
  esac
}
worker() {
  _wp="$(tget pkg)"; valid_package "$_wp" || exit 1
  while :; do
    begin; detect || { tput state failed why no_module; exit 1; }
    [ "$(tget state)" = run ] && [ "$(tget pid)" = "$$" ] || exit 0
    _left="$(tget left)"; _m="${_left%% *}"
    if [ -z "$_m" ]; then trial_undo; am force-stop "$_wp" >/dev/null 2>&1; tput state none; exit 0; fi
    _rest=''; case "$_left" in *' '*) _rest="${_left#* }" ;; esac
    tput mode "$_m" left "$_rest"
    put_mode "$_wp" "$_m"; _pr=$?
    [ $_pr = 0 ] && [ "$DATED" = 1 ] && tput dated 1
    [ $_pr = 0 ] || { tput skipped "$(tget skipped)$_m,"; asb_ltpo_unlock; continue; }
    asb_ltpo_unlock
    am force-stop "$_wp" >/dev/null 2>&1; sleep "$SETTLE"
    _since="$(date '+%m-%d %H:%M:%S.000')"
    launch "$_wp"; _v="$(look "$_wp" "$_since")"
    begin; [ "$(tget state)" = run ] && [ "$(tget pid)" = "$$" ] || exit 0
    if [ "$_v" = ask ]; then tput state ask; exit 0; fi
    tput refused "$(tget refused)$_m,"; asb_ltpo_unlock
  done
}
spawn() { if command -v setsid >/dev/null 2>&1; then setsid sh "$0" run-trial </dev/null >/dev/null 2>&1 &
  else sh "$0" run-trial </dev/null >/dev/null 2>&1 & fi; }
trial_show() {
  [ -s "$TRIAL" ] || { echo 'trial|none'; return; }
  _s="$(tget state)"; [ "$_s" = run ] && ! tbusy && [ "$(( $(date +%s) - $(tget at) ))" -gt 15 ] 2>/dev/null && _s=stopped
  echo "trial|$_s|$(tget pkg)|$(tget mode)|$(tget total)|$(tget left | wc -w | tr -d ' ')|$(tget refused)"
}

case "${1:-status}" in
  status)
    detect
    _tee=unknown; [ "$KIND" = txt ] && case "$(cat "$TS/tee_status" "$TS/tee_status.txt" 2>/dev/null)" in *teeBroken=true*) _tee=broken ;; *teeBroken=false*) _tee=ok ;; esac
    echo "backend=$KIND modes=$(printf '%s' "$MODES" | tr ' ' ',') dates=$DATES tee=$_tee saved=$(cat "$LIST" 2>/dev/null | grep -c .)"
    echo "module|$NAME"; trial_show ;;
  list)
    detect
    [ -s "$LIST" ] || exit 0
    while IFS='|' read -r p m _o _d; do
      valid_package "$p" || continue
      _l=0; [ "$KIND" != none ] && [ "$(current "$p" 2>/dev/null)" = "$m" ] && _l=1
      echo "entry|$p|$m|$_l"
    done < "$LIST" ;;
  trial) trial_show ;;
  find|set)
    valid_package "${2:-}" && ! protected_package "$2" || { echo 'error=invalid_package'; exit 2; }
    cmd package path "$2" 2>/dev/null | grep -q '^package:' || pm path "$2" 2>/dev/null | grep -q '^package:' || { echo 'error=package_unavailable'; exit 1; }
    begin; detect || { echo 'error=no_module'; exit 1; }
    case "$(tget state)" in run|ask) if tbusy || [ "$(tget state)" = ask ]; then echo 'error=trial_running'; exit 1; fi; trial_undo ;; esac
    rm -f -- "$TRIAL" 2>/dev/null
    _r="$(row "$2")"; _before="$(field "$_r" 3)"; _dd="$(field "$_r" 4)"
    [ -n "$_before" ] || _before="$(origin "$2")" || { echo 'error=config_unreadable'; exit 1; }
    if [ "$1" = set ]; then
      has_mode "${3:-}" || { echo 'error=mode_unsupported'; exit 2; }
      put_mode "$2" "$3" || { echo 'error=write_failed'; exit 1; }
      [ "$DATED" = 1 ] && _dd=1
      save "$2" "$2|$3|$_before|${_dd:-0}" || { echo 'error=save_failed'; exit 1; }
      am force-stop "$2" >/dev/null 2>&1; echo "status=saved mode=$3"; exit 0
    fi
    # The mode it has now is the one that does not work - unless ASB can still give it the dates.
    _cur="$(current "$2")"; _q=''
    [ "$_cur" != off ] && [ "$DATES" = 1 ] && ! dates_have "$2" && _cur=''
    for m in $MODES; do [ "$m" = "$_cur" ] || _q="$_q $m"; done
    _q="${_q# }"
    printf 'pkg=%s\norig=%s\nboot=%s\nleft=%s\ntotal=%s\nat=%s\nstate=run\n' "$2" "$_before" "$(bootid)" "$_q" "$(echo $_q | wc -w | tr -d ' ')" "$(date +%s)" > "$TRIAL" || { echo 'error=save_failed'; exit 1; }
    asb_ltpo_unlock; spawn; echo 'status=started' ;;
  run-trial) mkdir -p "$STATE_DIR"; tput pid "$$"; worker ;;
  answer)
    begin; detect || { echo 'error=no_module'; exit 1; }
    [ "$(tget state)" = ask ] || { echo 'error=no_question'; exit 1; }
    if [ "${2:-}" = yes ]; then
      _p="$(tget pkg)"; _m="$(tget mode)"; _dd="$(tget dated)"; _r="$(row "$_p")"
      [ "$(field "$_r" 4)" = 1 ] && _dd=1
      [ "$(current "$_p")" = "$_m" ] || put_mode "$_p" "$_m" || { echo 'error=write_failed'; exit 1; }
      save "$_p" "$_p|$_m|$(tget orig)|${_dd:-0}" || { echo 'error=save_failed'; exit 1; }
      rm -f -- "$TRIAL" 2>/dev/null; echo "status=saved mode=$_m"
    elif [ "${2:-}" = no ]; then
      tput state run at "$(date +%s)"; asb_ltpo_unlock; spawn; echo 'status=started'
    else echo 'error=answer'; exit 2; fi ;;
  cancel)
    begin; [ -s "$TRIAL" ] || { echo 'status=none'; exit 0; }
    case "$(tget state)" in run|ask) detect && trial_undo ;; esac
    rm -f -- "$TRIAL" 2>/dev/null; echo 'status=cancelled' ;;
  remove)
    valid_package "${2:-}" || { echo 'error=invalid_package'; exit 2; }
    begin; _r="$(row "$2")"; [ -n "$_r" ] || { echo 'error=not_saved'; exit 1; }
    if detect; then give_back "$2" "$(field "$_r" 3)" "$(field "$_r" 4)" || { echo 'error=write_failed'; exit 1; }; fi
    save "$2" '' || { echo 'error=save_failed'; exit 1; }
    am force-stop "$2" >/dev/null 2>&1; echo 'status=removed' ;;
  apply)
    # Boot and the half-hour pass: another module may have rebuilt the list, or been replaced.
    [ -s "$LIST" ] || [ -s "$TRIAL" ] || exit 0
    begin; detect || { echo 'status=no_module'; exit 0; }
    if [ -s "$TRIAL" ] && [ "$(tget boot)" != "$(bootid)" ]; then
      case "$(tget state)" in run|ask) trial_undo ;; esac; rm -f -- "$TRIAL" 2>/dev/null
    fi
    _busy="$(tget pkg)"; case "$(tget state)" in run|ask) ;; *) _busy='' ;; esac
    _fixed=0; _todo="$(cat "$LIST" 2>/dev/null)"
    while IFS='|' read -r p m o d; do
      valid_package "$p" && [ "$p" != "$_busy" ] && has_mode "$m" || continue
      _was="$(current "$p")" || continue
      _sec=1; [ "$d" = 1 ] && [ "$DATES" = 1 ] && ! dates_have "$p" && _sec=0
      [ "$_was" = "$m" ] && [ $_sec = 1 ] && continue
      put_mode "$p" "$m" || continue
      _fixed=$((_fixed + 1)); [ "$DATED" = 1 ] && [ "$d" != 1 ] && save "$p" "$p|$m|$o|1"
    done <<_KF_EOF
$_todo
_KF_EOF
    echo "status=applied changed=$_fixed" ;;
  restore-all)
    [ -s "$LIST" ] || [ -s "$TRIAL" ] || exit 0
    begin
    if detect; then
      case "$(tget state)" in run|ask) trial_undo ;; esac
      while IFS='|' read -r p m o d; do valid_package "$p" && give_back "$p" "$o" "$d"; done < "$LIST"
    fi
    rm -f -- "$LIST" "$TRIAL" 2>/dev/null; echo 'status=restored' ;;
  *) echo 'usage: asb_keystore_fix.sh status|list|trial|find PKG|answer yes|no|cancel|set PKG MODE|remove PKG|apply|restore-all'; exit 2 ;;
esac
