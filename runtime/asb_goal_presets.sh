#!/system/bin/sh
# Plan X1 and S4 (07.12.2026): the record of what a goal preset (or a memory profile) changed,
# so one button can give it all back. The presets themselves live in the WebUI: they only set
# existing ASB settings through the normal save path, one by one, each with its own apply and
# read-back. This file only remembers "key: value before -> value the preset set".
#
#   asb_goal_presets.sh status <set>                         goal|head|<set>|<id>|<time> + goal|row|key|old|new
#   asb_goal_presets.sh record <set> <id> <key> <old> <new> [<key> <old> <new> ...]
#   asb_goal_presets.sh forget <set> [<key> ...]             drop rows (all without keys)
#
# <set> is "goals" (the five goal presets) or "mem" (the memory profile). A second preset
# applied on top keeps the value from before the FIRST one, so a revert always lands where the
# user started. Values are ASB config values: letters, digits and . : , _ - only.
D="${ASB_GP_DIR:-/data/adb/asb}"

_set_ok() { case "$1" in goals|mem) return 0 ;; esac; return 1; }
_id_ok() { case "$1" in ''|*[!a-z0-9_]*) return 1 ;; esac; [ "${#1}" -le 24 ]; }
_key_ok() { case "$1" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac; [ "${#1}" -le 64 ]; }
_val_ok() { case "$1" in *[!A-Za-z0-9.:,_-]*) return 1 ;; esac; [ "${#1}" -le 64 ]; }

_cmd="${1:-}"; _set="${2:-}"
_set_ok "$_set" || { echo 'goal|error|bad_set'; exit 2; }
F="$D/goal_preset.$_set"

case "$_cmd" in
  status)
    [ -s "$F" ] || { echo "goal|head|$_set|-|-"; exit 0; }
    head -n 1 "$F" | sed -n "s/^#id=\([a-z0-9_]*\)|time=\([0-9]*\)$/goal|head|$_set|\1|\2/p"
    tail -n +2 "$F" | sed 's/^/goal|row|/'
    ;;
  record)
    _id="${3:-}"; _id_ok "$_id" || { echo 'goal|error|bad_id'; exit 2; }
    shift 3
    [ $(($# % 3)) -eq 0 ] && [ "$#" -gt 0 ] || { echo 'goal|error|bad_rows'; exit 2; }
    mkdir -p "$D" 2>/dev/null
    _old_rows=""; [ -s "$F" ] && _old_rows="$(tail -n +2 "$F")"
    _new_rows="$_old_rows"
    while [ "$#" -ge 3 ]; do
      _key_ok "$1" && _val_ok "$2" && _val_ok "$3" || { echo "goal|error|bad_value|$1"; exit 2; }
      _first="$(printf '%s\n' "$_old_rows" | awk -F'|' -v k="$1" '$1==k {print $2; exit}')"
      _keep="$(printf '%s\n' "$_old_rows" | awk -F'|' -v k="$1" '$1==k {f=1} END {print f+0}')"
      [ "$_keep" = 1 ] || _first="$2"
      _new_rows="$(printf '%s\n' "$_new_rows" | awk -F'|' -v k="$1" 'NF && $1!=k')
$1|$_first|$3"
      shift 3
    done
    { printf '#id=%s|time=%s\n' "$_id" "$(date +%s 2>/dev/null || echo 0)"; printf '%s\n' "$_new_rows" | awk 'NF'; } > "$F.tmp" \
      && mv -f "$F.tmp" "$F" || { echo 'goal|error|write_failed'; exit 1; }
    echo "goal|recorded|$_set|$(tail -n +2 "$F" | grep -c .)"
    ;;
  forget)
    shift 2
    [ -s "$F" ] || { echo "goal|forgot|$_set|0"; exit 0; }
    if [ "$#" -eq 0 ]; then rm -f "$F"; echo "goal|forgot|$_set|0"; exit 0; fi
    _h="$(head -n 1 "$F")"; _r="$(tail -n +2 "$F")"
    for _k in "$@"; do _key_ok "$_k" && _r="$(printf '%s\n' "$_r" | awk -F'|' -v k="$_k" 'NF && $1!=k')"; done
    if [ -z "$_r" ]; then rm -f "$F"; echo "goal|forgot|$_set|0"
    else { printf '%s\n' "$_h"; printf '%s\n' "$_r"; } > "$F.tmp" && mv -f "$F.tmp" "$F"; echo "goal|forgot|$_set|$(printf '%s\n' "$_r" | grep -c .)"; fi
    ;;
  *) echo 'usage: asb_goal_presets.sh status|record|forget <goals|mem> ...' >&2; exit 2 ;;
esac
