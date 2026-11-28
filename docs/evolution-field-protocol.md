# Evolution Engine — field protocol (OnePlus 15, V66-test30 stage 4)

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
sed -i '1s/^\([0-9]*\)|[0-9]*|/\1|1|/' $T/journal; sh $M/runtime/asb_evolution.sh verify   # journal=damaged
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
$E export > /sdcard/evo_export.txt; $E devpacket > /sdcard/evo_devpacket.txt
sh $M/runtime/asb_passport.sh show > /sdcard/evo_passport.txt; asbdiag
```

The export contains states, reasons, receipts, debt, generations and history only.

## 10. Not before the data is checked

Do not promote («Сделать чемпионом») and do not treat anything as `field_validated` until the
exported windows of steps 5–8 have been looked at. The canary (stage 5) stays locked in this
build whatever the results.
