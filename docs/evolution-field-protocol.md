# Evolution Engine and LDAC/LHDC — field protocol (OnePlus 15, V66-test30 stage 4, test31 fixes)

Host tests (`tests/asb_smart.sh`, `tests/asb_ui.sh`) run the real code over fixtures. They do
not prove anything about a physical OnePlus 15, ColorOS or its WebView. This protocol is what
turns the host result into field evidence. Nothing in it is done for you by the module.

Run destructive checks (steps 4) only in an isolated state directory, never on your real
journal. Commands are for a root shell (`su`); nothing below reads or prints a secret.

```sh
M=/data/adb/modules/AutoSystemBoost
E="sh $M/runtime/asb_evolution_exec.sh"
```

## 1. Install the new generation

Flash exactly the new build and reboot. Then check the identity is complete and new:

```sh
sh $M/runtime/asb_evolution.sh status | grep -E '^(identity|identity_complete|trust|journal)='
$E status | grep -E '^x_(state|gen|gen_complete|owner|bus_kind|policy)='
```

Expect `identity_complete=1`, `trust=trusted`, `journal=ok|empty`, `x_owner=reachable`,
`x_policy=ok`, `x_bus_kind=bus_dcvs` (or `devfreq`).

test31: right after a boot the Smart lab may not have published its bus probe yet. The page
then reads «проверка шины памяти ещё не опубликована» (`x_state=capability_pending`,
`x_primary_reason=capability_probe_pending`, `x_gen_complete=0`): that is `unknown`, not
"not supported" - start nothing, read again a minute later. One read gives one snapshot:
`x_snapshot_ts` and `x_lab_age_s` say when and how fresh; never combine lines of two reads.

## 2. The real ColorOS WebView

Open Settings: the section reads «МЕНЮ»; the row is «Конфиги» · «Движок Эволюции» (atom) ·
«Лечебница», in that order, nothing cut off. Check: Configs → save / open / reset (reset asks
for confirmation; cancel changes nothing); the Evolution page opens and reads once; rotate and
change the font size; long Russian strings; dark and light theme; Safe mode on (the page says
so); a failed read (the previous reading stays, marked old).

## 3. Consistency of the read paths

```sh
sh $M/runtime/asb_evolution.sh evaluate > /sdcard/evo_eval.txt
sh $M/runtime/asb_evolution.sh status | grep '^ev|' > /sdcard/evo_status.txt
cmp /sdcard/evo_eval.txt /sdcard/evo_status.txt && echo same
$E export > /sdcard/evo_export.txt
```

## 4. Damage and recovery, in an isolated state only

```sh
T=/data/local/tmp/evo_test; rm -rf $T; mkdir -p $T; cp -r /data/adb/asb/evolution/. $T/ 2>/dev/null
export ASB_EVO_DIR=$T
sed -i '1s/^\([0-9]*\)|[0-9]*|/\1|1|/' $T/journal; sh $M/runtime/asb_evolution.sh verify; echo "exit=$?"   # journal=damaged exit=7
ASB_EVO_MANIFEST=/nonexistent $E status | grep -E '^(identity_complete|x_state)='     # 0 / blocked
mkdir $T/.lock; sh $M/runtime/asb_evolution.sh record; echo "exit=$?"                     # result=busy exit=3
rmdir $T/.lock; unset ASB_EVO_DIR; rm -rf $T
```

## 5. Field A/A (before any A/B/A)

On the Evolution page: «Начать полевой A/A». The plan (six screen-off windows, champion against
itself) and its exclusion rules are fixed before any result. Leave the phone idle with the
screen off; windows are 20–40 minutes each, so one night is enough. Next morning, open the page:
`field A/A passed` unlocks the A/B/A; `failed` means the method found a difference where there
is none — stop here and send the export.

## 6. Night window

A night verdict needs one continuous screen-off spell of at least 180 minutes; the page shows it
as evidence debt (`screen-off spell, min`). The A/B/A verdict is a relative cost of the bus cap
in quiet screen-off idle, not a night-drain claim.

## 7. One manual A/B/A with restore read-back

«Начать ручной A/B/A» (tap twice). Windows A·B·A·B·A·B·A run on the next screen-off stretches; the
owner applies the challenger only inside its windows, reads every write back, and gives the bus
back when the screen comes on. «Остановить и вернуть чемпиона» works at any time. Check
`Restore proof: proven` afterwards (`x_restore_state=proven`).

## 8. Holdout

Only after `eligible for a holdout check`: «Запустить holdout» (tap twice). Its windows were
declared at the A/B/A start and never took part in the selection.

## 9. Send

```sh
$E export > /sdcard/evo_export.txt; $E devpacket > /sdcard/evo_devpacket.txt; echo "devpacket exit=$?"
sh $M/runtime/asb_passport.sh show > /sdcard/evo_passport.txt; asbdiag
```

The export contains states, reasons, receipts, debt, generations and history only. test31:
`devpacket` makes the Executor's `exp` directory itself if it is missing; it must end with
exit 0 and `packet_state=no_experiment` (no runs yet) or `history`. Any `result=error` line
with exit 4 is a finding to send, not a packet. Check the files' times before sending: a copy
on /sdcard that did not change since the last read is not a new snapshot.

## 10. Not before the data is checked

Do not promote («Сделать чемпионом») and do not treat anything as `field_validated` until the
exported windows of steps 5–8 have been looked at. The canary (stage 5) stays locked in this
build whatever the results.

## 11. After installing the test31 fix (no step below is done by the module for you)

Nothing here is a PASS until it is done on the phone; what was not run is reported `not_run`.

1. Wait for a stable probe: `x_bus_kind`, `x_gen` and the page agree in ONE read; if it stays
   `unprobed`, write down `unknown` and start nothing.
2. Tap «Начать полевой A/A» once. Nothing starts before the tap; the request has only A
   (champion) windows: `cat /dev/.asb/evo_pin` shows `plan=AAAAAA` and `arm=` = `champ=`.
3. Let the three A/A pairs run in quiet screen-off idle, off the charger; do not shorten windows
   and do not carry results to another generation.
4. Check the owner never wrote a challenger during A/A: `asb evo-status` and the `ab|` lines of
   the export (an A/A has no `ab|...|ok` line). A stop, conflict or climate exclusion is its
   own outcome, never a valid pair.
5. Only then may «Начать ручной A/B/A» be enabled; it is a separate tap. Its first challenger
   window must show a read-back (`ab|`) and the release a restore proof (`rp|...|ok`); on a
   mismatch or owner conflict the owner stops and restores.
6. Repeat `status`, `evaluate`, `export`, `devpacket`: one generation, `journal=ok`, no missing
   `exp` error. Holdout and promotion stay closed until their prerequisites; no saving is
   claimed before a holdout; smoothness and ceiling in screen-off stay "not measured".
7. On the ColorOS WebView: solid and Liquid Glass, light and dark, RU and EN, enabled and
   disabled buttons, a read after the probe transition (no stale `unprobed`), and the cobalt
   accent (no violet) on the Evolution button, page banner, atom and report buttons.

## 12. Bluetooth LDAC/LHDC (test31)

For each case send the sanitized block of `asbdiag` («LDAC/sample-rate helper»): `live_outcome`,
`live_reason`, `live_q_*` and `live_r_*` (requested / candidate / sent / readback / match /
verdict), `live_caps_rates_list`, `live_codec`, `live_retained`. It holds no MAC address,
serial or account. Do not use Developer options as the fix; a value already set there by hand
may be reported as a control observation only.

1. The OnePlus 15 with the LHDC V5 headset: quality 990/909 with rate 96 kHz (manual) - expect
   a terminal outcome within about 15 s (`applied`/`retained`, or `not_kept` with
   `q_readback=32777` if the stack keeps 0x8009 - never an endless `pending`); then quality
   «Максимум» + rate «Максимум» - with `caps_rates_list=192000,96000,48000` the first
   candidate is 192000; report what reads back after a minute and after a reconnect.
2. The headset from the external report (if its owner can send a new asbdiag): start from 48 kHz,
   choose «Максимум», read back, reconnect, read back again.
3. LDAC headphones, if any: one manual value and «Максимум». Without LDAC hardware this item
   stays `not_run`.

## 13. Second round of test31 (A/A prerequisites, timing, providers)

- A/A and A/B/A have different prerequisites now. A field A/A of the free champion ("bus free")
  needs a known bus probe, a reachable owner, a complete identity and generation, a trusted
  evaluator and an intact journal - but no usable bus voter, because it writes nothing
  (`changes=0;system_writes=0` in its contract). The A/B/A, the holdout, promotion and rollback
  still need a probed bus with an active voter and no owner conflict. A passed A/A proves the
  measuring method, never a saving.
- Two taps at once: one runs, the other answers `result=busy` (exit 3) and changes nothing.
- `x_overhead` from earlier builds is not usable: its milliseconds overflowed in mksh. Compare
  only readings of this build; `x_timing` splits a read into evaluator / owner / passport /
  sync / gates; `x_snapshot=fresh|shared|cached` with its age says whether a reading was reused.
- Evidence freshness: identify a reading by source_commit + payload_sha256 + experiment id +
  observed_at (x_snapshot_ts). A copied file with the same bytes is the same reading.
- Zygisk provider: `sh $M/runtime/asb_zygisk_providers.sh` shows kind, family, install state,
  confidence and the parking decision. Runtime state stays not_runtime-discoverable; other
  providers than the one installed are `not_tested_on_device`.

## 14. Restore outcomes after a release (test34)

Field report (OnePlus 15R, Android 17, V66-test31): a field A/A of the free champion stayed
`restoring` / `restore_state=pending` / `aa_state=running` for about a day after the Smart lab was
switched off, while the owner reported `active=0|exp=-|owned=0|rp_pending=0`. Two causes, both
fixed: the owner waited for a bus write different from the "challenger" (in an A/A, the champion
itself, 0 %) before reading back, and with the lab off it writes 0 on every tick, so the proof
never came; after a governor restart the Executor knew no way out of `pending` for a release that
was not an interruption.

The owner now reads back the first write after a release when no challenger value of the run was
ever written (an A/A, or a run released before its first challenger write). The Executor ends a
released run with one of these `x_restore_state` values; older journal entries keep their wording.

| `x_restore_state` | `x_restore_src` | Meaning | Counts as the restore proof |
|---|---|---|---|
| `proven` | `owner_readback` | the owner's `rp|…|ok` read-back | yes |
| `proven` | `owner_state_after_restart` | interrupted by a reboot/restart, the new owner holds no experiment (unchanged) | yes |
| `not_required` | `no_challenger_applied` | the owner released it and no challenger value of it reached the bus | no |
| `already_free` | `owner_holds_no_cap` | a challenger was applied, the owner (restarted) owes no read-back and holds no cap or yielded voter | no |
| `unverified` | `owner_holds_cap` / `crash_in_challenger_window` | the owner still holds a cap, or stopped inside a challenger window: held, reboot advised | no, blocks new runs |
| `failed` | `owner_readback` | the read-back did not match | no, blocks new runs |
| `pending` | – | the owner still runs the request, still owes this run its read-back, or cannot be read | – |

`restore_unconfirmed` is the page state of a `pending` restore with an unreachable owner. A run
is described as measuring only while the owner reports a window phase (`x_owner_phase` A/B/a/b);
`restoring` and `restore_unconfirmed` are never shown as the comparison stage. `stop` and
`recover` are idempotent: a second stop journals nothing new, a recover of a finished run changes
nothing. A finished run (`rolled_back`, `rejected`, …) no longer blocks a start as
`experiment_running`; the gates (field A/A, generation, holdout, restore proof, Safe mode, canary
lock) are unchanged.

## 15. Nights, goal, registry, launch times, music, fleet (test35)

Evolution plan E4, E5 and E17-E21. Everything below is off or neutral until the owner turns it
on, and none of it has been measured on a phone yet: these are rules, not savings.

**E5 — a night as the unit.** The governor's night sampler (`src/asb_evonight.h`) writes one line
to `/data/adb/asb/evolution/nights.tsv` per night: the unplugged screen-off time between 00:00
and 06:00 local time (3 h or more, stretches of 60 s or more), the charge spent, the share awake,
the mobile traffic, the suspends, whether the night's setting was applied in every stretch and
how long music played. `runtime/asb_evolution_night.sh start` turns night experiments on (Evolution
page → Night experiments). Two knobs: `night_lte` (`net_screen_off_lte` 0/1) and `night_wifi_ps`
(`wifi_powersave` off/screen_off; skipped with `always` and `live`). Nights alternate ABBA; a night counts
only when clean (applied in every stretch, ≥ 3 h, music under 10 %, the same arm all night), and
for `night_lte` only when mobile data moved, because the switch does nothing without it. The
cost is corrected for traffic with a slope learnt on champion nights; the awake share is shown,
never subtracted. A decision needs 4-7 pairs: a win is a median and mean 3 % or more cheaper with
t beyond the 97.5 % point; plainly dearer (5 %) stops after 3 pairs; where the phone's own
night-to-night noise (median absolute deviation of consecutive champion nights of one run) would
need more than 7 pairs, the knob is `unmeasurable`: not started, and ended when a running
experiment's own nights show it before a verdict. `night_wifi_ps` is `already_on` and not tried
where the radio saves power without ASB (`asb_wifi_ps.sh state` says `effect=none`): both of its
settings are the same there. A win is written by `asb_config_safe.sh` only
in the autopilot mode; in "ask" it waits for "Apply the winner", in "reports only" it is shown and
never applied (one mode, `asb_evolution.sh mode report|ask|auto`). Four canary nights follow; 3 %
dearer than the old setting rolls it back. The tuner applies the night's value only with the
screen off, inside the armed window, never in Safe mode, and drops it when the screen comes on.

**E4 — KRILIKD energy.** With a KRILIKD kernel that has `/sys/kernel/krilikd/energy` (contract 1,
source battery), the night line also carries the kernel's split into sleep and awake time and
charge (`ksrc=krilikd`); otherwise `ksrc=none`. The ASB side reads only `contract=1`.

**E17 — registry.** `runtime/asb_evolution_registry.tsv`: every setting the engine may try, with
unit, owner, context, values, metric, guards, rollback, needs and status. `asb_evolution.sh
registry` adds `have=0/1` for what this phone has. Games and navigation are `protected`.

**E18 — goal.** `asb_evolution.sh goal battery|balance|performance` (Evolution page → Goal).
Battery keeps the guards' usual slack, balance halves it, performance allows no measurable loss
and does not try the settings that give up speed (wake lift −15, a bus cap with the screen on, an
app leaning lower). The choice is journaled as a consent.

**E19 — music with the screen off.** A separate lab knob `membus_music` (bus free / 75 % / 50 %)
runs its own blocks while music plays with the screen off; the quiet-idle knob no longer gets
those blocks. Traffic is weighted ×2 in its guard. Nothing detects an audible dropout: only the
two steps are tried, and the champion comes back at the end of every block.

**E20 — launch times.** After an app block the governor runs `runtime/asb_launch_probe.sh` once,
within its fork budget: it reads Android's own launch-time logs for that one app since the block
began (`wm_activity_launch_time`, or the "Displayed" line) and writes only numbers to
`/dev/.asb/launch.txt`. A challenger whose median launch is slower than the champion's by more
than the goal's slack (15 % on battery) + 30 ms, with 5 launches a side, loses. No logged
launches, no guard. Log formats differ between Android versions; not yet checked on a phone.

**E21 — fleet hints.** `runtime/asb_evolution_fleet.tsv` comes from the ASB-logs intake
(`scripts/fleet_hints.py`), counted by reports, not devices. A hint only changes which night knob
is tried first; nothing is applied because another phone won with it. Lab hints are only shown.

**measure_gen 3.** The night sampler is measuring code: pairs of test34 and earlier are not
compared with pairs of test35.

What to send after a week: `asbdiag` (sections "Night experiments", "kenergy", "klaunch", "reg",
"Fleet hints") and the Evolution page's Night experiments fold.
