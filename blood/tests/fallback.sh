#!/bin/sh
# The digest must read the same whatever happens to the native program: absent, refusing, crashing,
# killed half way or not executable. Uses a small made-up capture.  $1 the program
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; BIN="$(cd "$(dirname "$1")" && pwd)/${1##*/}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
C="$T/cap"; mkdir -p "$C"
E=1790000000
printf '#phase\tstart\tend\nactive\t%s\t%s\t60\t100\t90\n' $E $((E + 3600)) > "$C/phase_ledger.tsv"
printf 'started=%s\nstart_epoch=%s\n' "2026-09-21 12:00" $E > "$C/session.env"
printf '10123 com.example.app\n' > "$C/uid_map.txt"
{ printf '===== NETSTATS epoch=%s\nUID stats:\n' $((E + 90000))
  printf '  ident=[{type=0, x}] uid=10123 set=DEFAULT tag=0x0\n      st=%s rb=52428800 rp=1 tb=1048576 tp=1 op=0\n' $((E + 7200)); } > "$C/netstats_uid_latest.txt"
printf '===== STACK a boot=1 epoch=%s\nkrilikd_marker=K\nsched_bore=1\nkrizygisk_diag:\n  + a\n  Result: ok\n' $E > "$C/stack_timeline.txt"
printf 'governor\tdoze_level\t2\t1\n' > "$C/settings_snapshot.tsv"
printf '# c\n doze_level=1 # x\nwifi_powersave=live\n' > "$T/conf"
printf 'ltpo_video=1\n' > "$T/shipped"
dig() { ASB_DIGEST_BIN="$1" ASB_CFG_FILE="$T/conf" ASB_CFG_SHIPPED="$T/shipped" ASB_LK_DIGEST_NO_HISTORY=1 ASB_LK_STATE_DIR="$T/st" \
  sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$C"; }
want="$(dig '')"
for row in 'cfg	key=doze_level	value=1' 'cfgrec	key=doze_level	value=2' 'stackx	snaps=1'; do
  printf '%s\n' "$want" | grep -qF "$row" || { echo "FAIL the original digest has no row: $row"; exit 1; }
done
mk() { printf '#!/bin/sh\n%s\n' "$2" > "$T/$1"; chmod 755 "$T/$1"; }
mk refuse 'exit 3'; mk trap 'echo half a row; exit 101'; mk killed 'echo half a row; kill -9 $$'
printf 'not a program' > "$T/plain"; printf '\177ELFbroken' > "$T/broken"; chmod 755 "$T/broken"
for b in "$BIN" "$T/absent" "$T/refuse" "$T/trap" "$T/killed" "$T/plain" "$T/broken"; do
  [ "$(dig "$b" 2>/dev/null)" = "$want" ] || { echo "FAIL the digest differs with ${b##*/}"; exit 1; }
done
# The program itself: whole rows or nothing.
if "$BIN" rnet x /dev/null /dev/null > "$T/o"; then echo "FAIL a bad number was accepted"; exit 1; fi
[ ! -s "$T/o" ] || { echo "FAIL output printed by a refused run"; exit 1; }
echo "PASS the digest is the same with the native program, without it and with a broken one"
