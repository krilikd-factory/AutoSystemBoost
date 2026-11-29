# YukiSU compatibility of the ASB installer

The fixtures (`tests/fixtures/installer_compat/installer_compat.sh`, run by `tests/asb_system.sh` (`installer_compat_runtime`)) run ASB's real `customize.sh` and
`common/functions.sh` under a model of the installer, on a host. They do not prove that a
physical OnePlus 15 installs or boots ASB.

## What failed

The install log ended in `common/functions.sh` → `require_new_ksu()`:

```text
Please install KernelSU v0.6.6+!
! Module installation failed
```

The template gate was `$KSU && [ $KSU_VER_CODE -lt 11184 ] && require_new_ksu`.

- It came from MMT-Extended v3.3 (commit `0e4a36d`, 2023-08-13): "min ksu version now
  v0.6.6, added support for boot-completed scripts".
- `11184` is the version code of classic KernelSU v0.6.6, the first release with
  boot-completed scripts. ASB ships no `boot-completed.sh`.
- YukiSU counts its ksud builds in its own series. Its `manager/build.gradle.kts` computes
  `10000 - 3135 + commit count`: v1.9.0 is 10745, `8beb0f77` is 10785.
- `10785 < 11184` therefore says nothing about age or features. The gate refused a supported
  install.

## Compatibility model

The version tells which numbering series applies. The installer contract decides whether ASB
can proceed.

| Environment | Identity | Version rule | Contract |
|---|---|---|---|
| YukiSU | `KSU=true` and `YUKISU=1`. ksud exports both to every module script (`module.cpp: apply_common_script_env`) | `KSU_VER_CODE` must be a plain number; no comparison with KernelSU's 11184 | required |
| KernelSU-compatible (classic KernelSU, KernelSU Next, unknown forks) | `KSU=true`, no `YUKISU=1` | plain number and `>= 11184`, as before | required |
| Magisk | `KSU` unset | unchanged | not applied |
| APatch with `KSU` unset | `APATCH=true` | unchanged; normalised to `KSU=true` after the check, as before | not applied |
| Recovery (`BOOTMODE=false`) | — | unchanged | uninstall-only path, as before |

An unknown fork reporting `10785` without `YUKISU=1` stays in the KernelSU series and is
refused. It is reported as "KernelSU-compatible", never as YukiSU. The package name in the
cached ZIP path is not used to detect the provider.

The installer contract is the set of things ASB's install path actually uses. Every check is
read-only:

- `MODPATH`, `MODID`, `ZIPFILE`, `TMPDIR` and `NVBASE` are set;
- `ZIPFILE` is a file, and `MODPATH` and `TMPDIR` exist;
- `MODPATH` is `$NVBASE/modules_update/$MODID` (boot) or `$NVBASE/modules/$MODID`;
- `BOOTMODE` is `true` or `false`, and `API` is a plain number;
- the installer provides `ui_print`, `set_perm`, `set_perm_recursive` and `unzip`.

A malformed version code (empty, non-numeric, signed, with spaces or longer than 9 digits) or a
missing capability ends the install with one specific message, and nothing is changed:

```text
ASB installer compatibility check failed:
 - root provider: YukiSU (ksud exports YUKISU=1) | KernelSU-compatible
 - reported userspace version: <KSU_VER> (<KSU_VER_CODE>)[, YukiSU module-compat override active]
 - missing or invalid capability: <item>
 No provider settings were changed.
```

The legacy path used to let a malformed code through: the failing `[` simply skipped the gate.
It is now refused.

## YukiSU module-compat

`ksud module-compat` (`/data/adb/ksu/.module_compat.json`) can replace the version values
exported to module scripts. ksud then also exports `YUKISU_MODULE_COMPAT`.

- ASB reports the values it is given. When the variable is present, the report adds "module-compat
  override active": the numbers may not be the actual versions.
- ASB never reads, writes or resets the compat config, and never assigns a `KSU_VER*` value.
  Turning compat on is never the fix: the YukiSU path does not compare the number at all.

## Native installer and NoMount metainstall

ksud builds an installer wrapper (`module.cpp: build_install_wrapper_script`):

- **with an active metamodule that has `metainstall.sh`** (for example NoMount): that script
  is sourced. NoMount 6849f00a only prints a line and calls the stock `install_module`. It
  hot-installs only when `KSU_HAS_HOT_INSTALL` is not `true`, and YukiSU sets it to `true`;
- **without one**: `install_module kagami` runs (built-in Kagami metainstall). Its
  `handle_partition` is a no-op.

ASB stays an ordinary module in both cases. The fixtures cover both:

- ASB keeps the standard layout: only `system/bin` files plus scripts and `webroot`;
- ASB does not mount itself and does not touch Kasumi, Kagami, NoMount, YukiZygisk, DenyList
  or `kernel_umount` state;
- ASB does not need Kasumi, Kagami or YukiZygisk to install.

### Mirrors

The template's KernelSU branch remounted the global `/mnt` read-write, mounted read-only
mirrors under `/mnt/mirror`, and remounted `/mnt` read-only again at cleanup. Nothing in ASB
reads through these mirrors (`$ORIGDIR` is used only by the template itself). On YukiSU the
same `/mnt` also holds Kagami's mirror storage (`/mnt/<random>`, `kagami/src/mount/storage.cpp`).

- **YukiSU:** the mirror setup is skipped.
- **Other providers:** it is unchanged.
- **Unmount:** `umount_mirrors` now unmounts only mirrors this installer mounted itself. Before,
  an `abort` that ran before `ORIGDIR` was set turned `[ -d $ORIGDIR ]` into `[ -d ]` (true), and
  the loop then ran `umount -l` on every `/*`.

### No hot install

ASB never sets `MODULE_HOT_INSTALL_REQUEST`. Its boot stages (`post-fs-data.sh`, `service.sh`)
and the mounted `system/bin` tools need the normal reboot after installation.

## Not checked by the installer

These are runtime matters, not installer matters:

- whether a tweak works on the current firmware;
- whether every `system` file is mounted;
- YukiZygisk, Kasumi, Kagami backends and Kasumi counters. A module that is not assigned to
  Kasumi or has no mountable content shows zero counters; that is not an ASB fault.

## Minimal install failure report

1. Keep the whole install log, before any retry.
2. If the message is the compatibility check above, it already names the provider, the reported
   version and the missing item. Attach it as is.
3. For more detail, create `/data/adb/asb/install_trace` (or export `ASB_INSTALL_TRACE=1`) and
   install once more. The trace adds a few whitelisted lines and the shell trace: provider,
   versions, compat on/off, metamodule, BOOTMODE, API and the contract result. It never adds a
   full environment, package lists, serial numbers, IMEI or account data.
4. Remove the marker afterwards.
