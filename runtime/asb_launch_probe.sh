#!/system/bin/sh
# asb_launch_probe.sh <package> <since_epoch> - how fast one app opened its screens since a
# Smart lab block began (Evolution plan E20).
#
# Android logs every activity launch with the time from its start to its first frame: the event
# wm_activity_launch_time (events buffer) and the "Displayed <component>: +<time>" line of
# ActivityTaskManager (main buffer). Both are read once, after an app block, for that one package;
# the events buffer is used when it has the app's launches, the main line otherwise, never both
# (they describe the same launches).
#
# Writes /dev/.asb/launch.txt: "launch1 <package> <since> <n> <ms> ..." - only numbers, nothing
# else from the log leaves this script. The governor asks at most once per app block, within its
# fork budget; a probe still running makes the next one skip.

PKG="${1:-}"
SINCE="${2:-}"
OUT="${ASB_LAUNCH_OUT:-/dev/.asb/launch.txt}"
LOCK="${ASB_LAUNCH_LOCK:-/dev/.asb/launch.lock}"
LOGCAT="${ASB_LOGCAT:-logcat}"

case "$PKG" in ''|*[!A-Za-z0-9._]*) exit 0 ;; esac
case "$SINCE" in ''|*[!0-9]*) exit 0 ;; esac
mkdir -p "${OUT%/*}" 2>/dev/null
if ! mkdir "$LOCK" 2>/dev/null; then
  _now="$(date +%s 2>/dev/null)"
  _lt="$(stat -c %Y "$LOCK" 2>/dev/null)"
  case "$_now$_lt" in *[!0-9]*|'') exit 0 ;; esac
  [ $((_now - _lt)) -ge 60 ] || exit 0
  rmdir "$LOCK" 2>/dev/null
  mkdir "$LOCK" 2>/dev/null || exit 0
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

_ev() {
  "$LOGCAT" -b events -d -v epoch -s wm_activity_launch_time 2>/dev/null | awk -v p="$PKG" -v s="$SINCE" '
    { t = $1 + 0; if (t < s) next
      i = index($0, "["); if (!i) next
      body = substr($0, i + 1); sub(/\].*$/, "", body)
      n = split(body, f, ",")
      if (n < 4) next
      c = f[3]; sub(/\/.*$/, "", c)
      if (c != p) next
      ms = f[4] + 0
      if (ms > 0 && ms <= 20000) printf " %d", ms
    }'
}
_main() {
  "$LOGCAT" -b main -d -v epoch -s ActivityTaskManager:I 2>/dev/null | awk -v p="$PKG" -v s="$SINCE" '
    { t = $1 + 0; if (t < s) next
      i = index($0, "Displayed "); if (!i) next
      rest = substr($0, i + 10)
      c = rest; sub(/\/.*$/, "", c)
      if (c != p) next
      j = index(rest, "+"); if (!j) next
      d = substr(rest, j + 1); sub(/[^0-9sm].*$/, "", d)
      ms = 0
      if (match(d, /^[0-9]+s/)) { ms = substr(d, 1, RLENGTH - 1) * 1000; d = substr(d, RLENGTH + 1) }
      if (d ~ /^[0-9]+ms/) { sub(/ms.*$/, "", d); ms += d + 0 }
      if (ms > 0 && ms <= 20000) printf " %d", ms
    }'
}

_l="$(_ev)"
[ -n "$_l" ] || _l="$(_main)"
_n=0
for _x in $_l; do _n=$((_n + 1)); done
printf 'launch1 %s %s %s%s\n' "$PKG" "$SINCE" "$_n" "$_l" > "$OUT.tmp" 2>/dev/null && mv -f "$OUT.tmp" "$OUT" 2>/dev/null
exit 0
