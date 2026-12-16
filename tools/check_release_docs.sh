#!/usr/bin/env bash
# The README status tables must name the version update.json ships as stable, and a testing row
# must not name that version or an older one (V66 release: README still said Stable V65).
# Usage: tools/check_release_docs.sh [repo dir]
cd "${1:-.}" || exit 2
v=$(sed -n 's/.*"version": *"\(V[0-9][0-9]*\)".*/\1/p' update.json | head -1)
[ -n "$v" ] || { echo "update.json: no version"; exit 2; }
fail=0
row() { sed -n "s/^| [^|]* \*\*$2\*\* | \([^ |]*\) |.*/\1/p" "$1" | head -1; }
for pair in "README.md:Stable:Testing" "docs/README.ru.md:Стабильный:Тестовый"; do
  IFS=: read -r f st te <<<"$pair"
  s=$(row "$f" "$st") t=$(row "$f" "$te")
  [ "$s" = "$v" ] || { echo "::error file=$f::status table: $st = '$s', update.json ships $v"; fail=1; }
  case $t in V[0-9]*) [ "${t#V}" -gt "${v#V}" ] || { echo "::error file=$f::status table: $te = $t, not newer than $v"; fail=1; } ;; esac
done
[ "$fail" = 0 ] && echo "README status tables match update.json ($v)"
exit "$fail"
