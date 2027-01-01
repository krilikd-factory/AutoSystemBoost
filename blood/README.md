# asb-digest: an experiment in Blood

A small native program that can do three passes of the log digest
(`tools/logkit/asb_fullday_digest.sh` and `asb_log_stack.sh`) instead of awk and shell.
It is **not part of the module**: the package builds leave `blood/` out, and no ASB script sets
`ASB_DIGEST_BIN`. Blood is pre-alpha; the reasons and the figures are in [REPORT.ru.md](REPORT.ru.md).

| Command | Stands in for |
|---|---|
| `asb-digest cfg CONF SNAPSHOT SHIPPED WIFI_USED` | the settings rows, several processes for each of 14 keys |
| `asb-digest rnet SINCE UID_MAP NETSTATS` | traffic by app from `dumpsys netstats detail` |
| `asb-digest stack SWITCH TIMELINE` | the one-row summary of `stack_timeline.txt` |
| `asb-digest version` | |

## Contract

- Exit 0: every row is on stdout. Any other exit: the digest ignores the output and runs the original.
- Input awk would read in a way the program does not copy (a number like `0x1f`, a NUL, two apps with
  equal traffic) is refused with exit 3, never guessed.
- The originals stay in the scripts. `tests/equivalence.py` cuts them out of there, so a change to
  the awk that is not followed here fails the test.
- There is no time limit around the program: a hang would hold the digest. None was seen.

## Build and test

Blood 0.0.30 exactly (`toolchain` in `package.blood`; CI also checks the archive's SHA-256).

```sh
cd blood
blood check && blood lint && blood test
mkdir -p out
BLOOD_CPU=generic blood build asb_digest.main --release -o out/asb-digest-linux-x64
ANDROID_NDK_HOME=/path/to/android-ndk-r28c blood build asb_digest.main --release --target android-arm64 -o out/asb-digest

cd ..
python3 -I blood/tests/equivalence.py blood/out/asb-digest-linux-x64 --awk original-awk
sh blood/tests/fallback.sh blood/out/asb-digest-linux-x64
python3 -I blood/bench/bench.py blood/out/asb-digest-linux-x64 --awk original-awk
```

`original-awk` is the family of Android's awk, not the same build, and its speed differs several times
between builds; `mawk` and `gawk` are faster still. Only a phone gives the real difference. `.github/workflows/blood-experimental.yml` does all of this on the `experimental/blood` branch.

## On a phone

Nothing has been measured on a phone yet. To try it by hand, as root:

```sh
cp asb-digest /data/local/tmp/ && chmod 755 /data/local/tmp/asb-digest
D=/data/adb/modules/AutoSystemBoost/tools/logkit/asb_fullday_digest.sh   # from this branch
time sh $D > /data/local/tmp/a
time ASB_DIGEST_BIN=/data/local/tmp/asb-digest sh $D > /data/local/tmp/b
cmp /data/local/tmp/a /data/local/tmp/b && echo same
```
