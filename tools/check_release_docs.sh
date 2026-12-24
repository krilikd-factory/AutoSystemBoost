#!/usr/bin/env bash
# The README files describe ASB and name no release version (owner, 24.12.2026: a README is not a
# changelog): the version lives in update.json, the CHANGELOG and the release itself, and the status
# table links to the latest release instead.
# Usage: tools/check_release_docs.sh [repo dir]
cd "${1:-.}" || exit 2
fail=0
for f in README.md docs/README.ru.md docs/README.advanced.md docs/README.advanced.ru.md; do
  # Embedded images and links may hold anything; only the text counts.
  hit=$(sed -E 's/base64,[A-Za-z0-9+\/=%]+//g; s/\]\([^)]*\)/]/g' "$f" | grep -nE '(^|[^A-Za-z0-9])V[0-9]{2,}([^A-Za-z0-9]|$)' | cut -c1-160)
  [ -z "$hit" ] || { echo "::error file=$f::release version in the README: $hit"; fail=1; }
done
for pair in "README.md:Stable" "docs/README.ru.md:Стабильный"; do
  IFS=: read -r f st <<<"$pair"
  grep -q "^| [^|]* \*\*$st\*\* | .*/releases/latest)" "$f" ||
    { echo "::error file=$f::status table: the $st row must link to releases/latest"; fail=1; }
done
[ "$fail" = 0 ] && echo "README files name no release version and link to the latest release"
exit "$fail"
