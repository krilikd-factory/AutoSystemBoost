#!/usr/bin/env bash
# Host regression for the native observer/lifecycle core, allowlist and pressure diagnostics.
# No Android app is injected here; on-device Zygisk validation remains a separate requirement.

t_zygisk_park_runtime() (
  # KernelSU-Next hides the WebUI and action of a module whose zygisk/ folder has files while no
  # Zygisk provider runs. ASB sets its libraries aside when the shared registry PROVES there is
  # no provider and brings them back when it proves one is enabled. V66 test31: unknown,
  # ambiguous, binary-only, YukiSU built-in, a Zygisk module without a known provider, an
  # unreadable or partial scan change nothing - byte for byte. Only ASB's own folders move.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk park: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"
  mkdir -p "$A/zygisk" "$A/config" "$A/runtime" "$T/adb"
  cp "$ROOT/runtime/asb_zygisk_providers.sh" "$A/runtime/"
  : > "$A/zygisk/arm64-v8a.so"; echo x > "$A/zygisk/policy"
  run() { env -u KSU -u APATCH -u ZYGISK_ENABLED PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" ASB_ZP_SEEN="$T/seen" sh "$ROOT/runtime/asb_zygisk_park.sh" "$@"; }
  lib() { run "$@" | sed -n 's/^asb_libraries=//p'; }
  snap() { (cd "$A" && find . -print | LC_ALL=C sort; cat "$A"/zygisk*/arm64-v8a.so "$A"/zygisk*/policy 2>/dev/null) | sha256sum; }
  same() {  # label cmd: the libraries' state must not change at all
    _b="$(snap)"; _o="$(run "$2")"; [ "$(snap)" = "$_b" ] || fail "$1 changed the libraries: $_o"
    printf '%s\n' "$_o" | grep -qx 'parking_decision=no_mutation' || fail "$1 is not no_mutation: $_o"
  }
  prov() { mkdir -p "$M/$1"; printf 'id=%s\nname=%s\nversion=%s\n' "$2" "$3" "${4:-1.0}" > "$M/$1/module.prop"; }
  # Proven absent (complete scan, nothing provider-like): parked, idempotently.
  [ "$(lib boot)" = parked ] && [ ! -e "$A/zygisk" ] && [ -f "$A/zygisk.off/arm64-v8a.so" ] || fail 'no provider: not parked'
  [ "$(lib boot)" = parked ] || fail 'second boot'
  grep -q '^POLICY="${ASB_ZYGISK_POLICY:-$ZMOD/policy}"' "$ROOT/runtime/asb_zygisk.sh" || fail 'asb_zygisk.sh does not follow the parked folder'
  ( MODDIR="$A"; ZMOD="$MODDIR/zygisk"; [ -d "$ZMOD" ] || [ ! -d "$MODDIR/zygisk.off" ] || ZMOD="$MODDIR/zygisk.off"; [ "$ZMOD" = "$A/zygisk.off" ] ) || fail 'resolver'
  # A disabled provider is not an enabled one.
  prov zygisksu zygisksu NeoZygisk; : > "$M/zygisksu/disable"
  [ "$(lib unpark)" = parked ] || fail 'disabled provider unparked'
  rm -f "$M/zygisksu/disable"
  out="$(run unpark)"; printf '%s\n' "$out" | grep -qx 'asb_libraries=active' && printf '%s\n' "$out" | grep -qx 'park_result=unparked' || fail "enabled provider: $out"
  [ -f "$A/zygisk/arm64-v8a.so" ] && [ ! -e "$A/zygisk.off" ] && [ -f "$T/seen" ] || fail 'libraries not restored / sighting not remembered'
  [ "$(lib unpark)" = active ] || fail 'unpark is not idempotent'
  : > "$M/zygisksu/remove"
  # The boot after a sighting: one boot of grace; the post-boot pass never parks and forgets it.
  out="$(run boot)"; printf '%s\n' "$out" | grep -q 'boot_grace_after_sighting' && [ "$(lib status)" = active ] || fail "grace: $out"
  [ "$(lib unpark)" = active ] || fail 'unpark must never park'
  [ ! -e "$T/seen" ] || fail 'sighting kept without a provider'
  [ "$(lib boot)" = parked ] || fail 'pending removal still counted'
  rm -rf "$M/zygisksu"
  # Unknown evidence: nothing moves (parked stays parked, active stays active).
  mkdir -p "$M/odd/bin"; : > "$M/odd/bin/zygiskd"; same 'binary-only zygiskd' boot; rm -rf "$M/odd"
  mkdir -p "$M/lsp/zygisk"; printf 'id=zygisk_lsposed\nname=LSPosed\n' > "$M/lsp/module.prop"; : > "$M/lsp/zygisk/arm64-v8a.so"
  same 'a Zygisk module without a known provider' boot
  : > "$M/lsp/disable"; [ "$(lib boot)" = parked ] || fail 'a disabled Zygisk module counted'; rm -rf "$M/lsp"
  mkdir -p "$T/adb/ksu/lib/yukizygisk"; printf 'ksud ensure_yukizygisk\n' > "$T/adb/ksud"; same 'YukiSU built-in (no module dir)' boot
  out="$(run status)"; printf '%s\n' "$out" | grep -qx 'provider_kind=yukizygisk' && printf '%s\n' "$out" | grep -qx 'provider_family=yukisu_builtin' || fail "Yuki built-in: $out"
  # V66 test31: the same payload files without the YukiSU daemon claim no provider and move nothing.
  rm -f "$T/adb/ksud"; same 'a payload left without the YukiSU daemon' boot
  rm -rf "$T/adb/ksu"
  prov a zygisksu NyaZygisk; prov b zygisksu NeoZygisk; same 'two enabled providers' boot; rm -rf "$M/a" "$M/b"
  if [ "$(id -u)" != 0 ]; then
    prov p zygisksu NyaZygisk; chmod 000 "$M/p/module.prop"; same 'an unreadable module.prop' boot; chmod 644 "$M/p/module.prop"; rm -rf "$M/p"
  fi
  i=0; while [ $i -lt 70 ]; do mkdir -p "$M/m$i"; i=$((i + 1)); done; same 'a partial scan (over 64 modules)' boot; rm -rf "$M"/m[0-9]*
  # Unpark with an enabled Zygisk Next (id + name), then the folders' own safety.
  prov zn zygisksu 'Zygisk Next'; [ "$(lib unpark)" = active ] || fail 'Zygisk Next not seen'
  mkdir -p "$A/zygisk.off"; same 'both folders present' boot; rmdir "$A/zygisk.off"
  rm -rf "$M/zn"; rm -f "$T/seen"
  if [ "$(id -u)" != 0 ]; then
    chmod 555 "$A"; out="$(run boot)"; chmod 755 "$A"
    printf '%s\n' "$out" | grep -qx 'park_result=failed' && [ -d "$A/zygisk" ] || fail "a failed rename reported as success: $out"
  fi
  grep -q 'asb_zygisk_park.sh" boot' "$ROOT/post-fs-data.sh" || fail 'post-fs-data does not park'
  awk '/asb_zygisk_park.sh" boot/{p=NR} /asb_zygisk.sh" sync/{s=NR} END{exit !(p && s && p < s)}' "$ROOT/post-fs-data.sh" || fail 'park must run before the policy sync'
  grep -q 'asb_zygisk_park.sh" unpark' "$ROOT/service.sh" || fail 'service does not unpark'
  grep -q "asb_libraries" "$ROOT/runtime/asb_zygisk_info.sh" || fail 'provider section lacks the library state'
  ! grep -q 'rm -rf' "$ROOT/runtime/asb_zygisk_park.sh" || fail 'the parking script deletes files'
  echo 'PASS zygisk park: proven absent parks, one enabled provider unparks, unknown/ambiguous/binary-only/Yuki built-in/Zygisk module without provider/unreadable/partial change nothing byte for byte, boot grace, both folders and failed renames never reported as success, nothing deleted'
)

t_zygisk_providers_runtime() (
  # V66 test31: the shared provider registry on fixtures of the seven providers (module.prop
  # markers from the reviewed sources named in asb_zygisk_providers.sh), shared ids, Onyx by
  # id/name/binary, both Yuki forms, conflicting and hostile metadata - and the SAME result in
  # the parking script, the device page collector and the Passport. Nothing is written.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk providers: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"; mkdir -p "$A/runtime" "$T/adb"; cp "$ROOT/runtime/asb_zygisk_providers.sh" "$A/runtime/"
  reg() { env -u KSU -u APATCH -u ZYGISK_ENABLED PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" sh "$ROOT/runtime/asb_zygisk_providers.sh" show; }
  kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
  clean() { find "$M" -mindepth 1 -maxdepth 1 ! -name AutoSystemBoost -exec rm -rf {} +; rm -rf "$T/adb"; mkdir -p "$T/adb"; }
  prov() { mkdir -p "$M/$1"; printf 'id=%s\nname=%s\nversion=%s\n' "$2" "$3" "${4:-1.0}" > "$M/$1/module.prop"; }
  for spec in 'nyazygisk:zygisksu:NyaZygisk:zygisksu' 'neozygisk:zygisksu:NeoZygisk:zygisksu' 'zygisk_next:zygisksu:Zygisk Next:zygisksu' \
              'rezygisk:rezygisk:ReZygisk:rezygisk' 'brezygisk:rezygisk:BreZygisk:rezygisk' 'onyxzygisk:onyxzygisk:OnyxZygisk:onyxzygisk' \
              'yukizygisk:yukizygisk:YukiZygisk:yukizygisk_standalone'; do
    kind="${spec%%:*}"; r="${spec#*:}"; id="${r%%:*}"; r="${r#*:}"; name="${r%%:*}"; fam="${r#*:}"
    clean; prov "$kind-dir" "$id" "$name" 'v2.6 (100)'; o="$(reg)"
    [ "$(kv "$o" provider_kind)" = "$kind" ] && [ "$(kv "$o" provider_family)" = "$fam" ] && [ "$(kv "$o" confidence)" = exact ] \
      && [ "$(kv "$o" install_state)" = present ] && [ "$(kv "$o" parking_decision)" = allow_unpark ] && [ "$(kv "$o" runtime_state)" = not_runtime-discoverable ] \
      || fail "$kind: $o"
  done
  # Shared ids without a telling name: the family, never a guessed kind.
  clean; prov x zygisksu 'Some Zygisk'; o="$(reg)"; [ "$(kv "$o" provider_kind)" = unknown ] && [ "$(kv "$o" provider_family)" = zygisksu ] && [ "$(kv "$o" confidence)" = family ] || fail "shared zygisksu: $o"
  clean; prov x rezygisk 'Something'; o="$(reg)"; [ "$(kv "$o" provider_kind)" = unknown ] && [ "$(kv "$o" provider_family)" = rezygisk ] || fail "shared rezygisk: $o"
  # Onyx: id+name exact (above), name under another id, binary only - three confidences.
  clean; prov o other OnyxZygisk; o="$(reg)"; [ "$(kv "$o" provider_kind)" = onyxzygisk ] && [ "$(kv "$o" confidence)" = name_only ] || fail "onyx name only: $o"
  clean; mkdir -p "$M/o/bin"; : > "$M/o/bin/zygiskd64"; o="$(reg)"
  [ "$(kv "$o" provider_kind)" = unknown ] && [ "$(kv "$o" confidence)" = binary_only ] && [ "$(kv "$o" parking_decision)" = no_mutation ] || fail "binary only: $o"
  # Yuki: built-in (no module dir) vs standalone module.
  clean; mkdir -p "$T/adb/ksu/lib/yukizygisk"; printf 'ksud ensure_yukizygisk\n' > "$T/adb/ksud"; o="$(reg)"
  [ "$(kv "$o" provider_family)" = yukisu_builtin ] && [ "$(kv "$o" install_state)" = present ] && [ "$(kv "$o" injection_model)" = kernel ] \
    && [ "$(kv "$o" root_stack)" = yukisu_lkm ] && [ "$(kv "$o" parking_decision)" = no_mutation ] || fail "Yuki built-in: $o"
  # YukiSU disables other Zygisk implementations when its own is on: that is not "absent".
  prov n zygisksu NyaZygisk; : > "$M/n/disable"; o="$(reg)"; [ "$(kv "$o" parking_decision)" = no_mutation ] || fail "Yuki built-in with a disabled module: $o"
  clean; mkdir -p "$T/adb/ksu"; prov y yukizygisk YukiZygisk; o="$(reg)"; [ "$(kv "$o" provider_family)" = yukizygisk_standalone ] && [ "$(kv "$o" root_stack)" = kernelsu ] || fail "Yuki standalone: $o"
  # Conflicts, states, hostile metadata.
  clean; prov a zygisksu NyaZygisk; prov b rezygisk ReZygisk; o="$(reg)"; [ "$(kv "$o" provider_kind)" = ambiguous ] && [ "$(kv "$o" parking_decision)" = no_mutation ] || fail "two enabled: $o"
  : > "$M/b/disable"; o="$(reg)"; [ "$(kv "$o" provider_kind)" = nyazygisk ] && printf '%s\n' "$o" | grep -q '^provider|rezygisk|rezygisk|disabled|' || fail "one enabled one disabled: $o"
  clean; prov a zygisksu NyaZygisk; : > "$M/a/remove"; o="$(reg)"; [ "$(kv "$o" install_state)" = pending_remove ] && [ "$(kv "$o" parking_decision)" = allow_park ] || fail "pending removal: $o"
  clean; o="$(reg)"; [ "$(kv "$o" install_state)" = absent ] && [ "$(kv "$o" parking_decision)" = allow_park ] || fail "none: $o"
  clean; mkdir -p "$M/h"; printf 'id=zygisksu\r\nname=Nya`id`$(id)Zygisk<b>\r\nversion=$(reboot);x\r\n' > "$M/h/module.prop"; o="$(reg)"
  printf '%s\n' "$o" | grep -q '\$(\|`\|<b>' && fail "hostile metadata echoed: $o"
  # One registry for every reader: park, the device page collector and the Passport agree.
  clean; prov n zygisksu NyaZygisk 'v2.6'
  p="$(env -u KSU -u APATCH PATH=/usr/bin:/bin MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" ASB_ZP_SEEN="$T/seen" sh "$ROOT/runtime/asb_zygisk_park.sh" status)"
  [ "$(kv "$p" provider_kind)" = nyazygisk ] && [ "$(kv "$p" parking_decision)" = allow_unpark ] || fail "park disagrees: $p"
  i="$(DATA="$T/x" MODDIR="$A" PROC="$T/proc" ASB_ZYGISK_MODULES_DIR="$M" ASB_ZYGISK_ADB_DIR="$T/adb" ASB_ZP_REGISTRY="$ROOT/runtime/asb_zygisk_providers.sh" sh -c '
      _emit() { printf "%s|%s=%s\n" "$1" "$2" "$3"; }; _read() { cat "$1" 2>/dev/null; }; . "$1"; _asb_zygisk_provider_info' x "$ROOT/runtime/asb_zygisk_info.sh")"
  printf '%s\n' "$i" | grep -qx 'zygisk_provider|provider=NyaZygisk' && printf '%s\n' "$i" | grep -qx 'zygisk_provider|provider_kind=nyazygisk' || fail "device page disagrees: $i"
  mkdir -p "$T/pp/adb"; ln -s "$M" "$T/pp/adb/modules"
  q="$(MODDIR="$A" ASB_ZP_REGISTRY="$ROOT/runtime/asb_zygisk_providers.sh" ASB_PP_ADB="$T/pp/adb" ASB_PP_SYS="$T/none" ASB_PP_PROC="$T/none" ASB_PP_DEV="$T/none" ASB_EVO_LAB="$T/none" sh "$ROOT/runtime/asb_passport.sh" show 2>/dev/null)"
  [ "$(kv "$q" zygisk_provider)" = nyazygisk ] && [ "$(kv "$q" zygisk_family)" = zygisksu ] || fail "Passport disagrees: $(kv "$q" zygisk_provider)"
  # Read-only, no process or network access.
  ! grep -Eq '(^|[^a-z_])(rm|mv|touch|chmod|setprop|resetprop|insmod|reboot)[[:space:]]' "$ROOT/runtime/asb_zygisk_providers.sh" || fail 'the registry contains a writer'
  ! grep -Eq 'curl|wget|/proc/[0-9*]+/cmdline|ps -A|pidof' "$ROOT/runtime/asb_zygisk_providers.sh" || fail 'the registry scans processes or the network'
  echo 'PASS zygisk providers: Nya/Neo/Zygisk Next/Re/Bre/Onyx/Yuki exact; shared ids as family; Onyx name-only and binary-only; Yuki built-in vs standalone; conflicts, states, hostile metadata; park, device page and Passport read one registry; read-only'
)

t_zygisk_native_core_runtime() (
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer native core: $*" >&2; exit 1; }
  command -v g++ >/dev/null 2>&1 || { echo 'SKIP observer native core: no g++'; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  cat > "$T/core.cpp" <<'CPP'
#include "asb_observer_core.h"
#include <cassert>
#include <iostream>
static AsbObserverFrame frame(int pid, const char *pkg, long long ms) {
  AsbObserverFrame f{}; f.magic=ASB_OBSERVER_MAGIC; f.version=ASB_OBSERVER_VERSION;
  f.kind=ASB_OBSERVER_EVENT_PROCESS_START; f.size=sizeof(f); f.pid=pid;
  f.process_start_ticks=99; f.monotonic_ms=ms; snprintf(f.package,sizeof(f.package),"%s",pkg); return f;
}
int main() {
  assert(asb_observer_package_valid("com.example.app"));
  assert(!asb_observer_package_valid("system_server"));
  assert(!asb_observer_package_valid("com.example..app"));
  assert(!asb_observer_package_valid("com.example.app:remote"));
  assert(asb_observer_base_package("com.example.app:remote") == "com.example.app");
  assert(asb_observer_package_denied("system_server"));
  assert(asb_observer_package_denied("com.android.systemui"));
  assert(asb_observer_package_denied("com.topjohnwu.magisk"));
  assert(asb_observer_package_denied("com.sukisu.nova"));
  assert(asb_observer_package_denied("com.qualcomm.qti.service"));
  assert(!asb_observer_package_denied("com.example.app:remote"));
  AsbObserverCore c; auto a=frame(10,"com.example.app",1000);
  assert(c.start(a,1000)==AsbObserverResult::accepted && c.loaded()==1 && c.events_total()==1);
  assert(c.start(a,1001)==AsbObserverResult::duplicate && c.dropped()==1);
  auto b=frame(11,"com.example.app",1500);
  assert(c.start(b,1500)==AsbObserverResult::accepted && c.rate_limited()==0); // a sibling process in the same second
  b=frame(14,"com.example.app",1600);
  assert(c.start(b,1600)==AsbObserverResult::accepted && c.rate_limited()==0);
  b=frame(15,"com.example.app",1700);
  assert(c.start(b,1700)==AsbObserverResult::rate_limited && c.rate_limited()==1); // a fourth start in one second
  b=frame(15,"com.example.app",2600);
  assert(c.start(b,2600)==AsbObserverResult::accepted); // the second has passed
  assert(c.exit(11) && c.exit(14) && c.exit(15));
  auto bad=frame(12,"system_server",3000);
  assert(c.start(bad,3000)==AsbObserverResult::invalid && c.invalid()==1);
  bad=frame(13,"com.example.app",3000); bad.magic=0;
  assert(c.start(bad,3000)==AsbObserverResult::invalid);
  bad=frame(13,"com.example.app",3000); bad.size=1;
  assert(c.start(bad,3000)==AsbObserverResult::invalid);
  assert(c.exit(10) && !c.exit(10) && c.loaded()==0);
  AsbObserverCore limit;
  for (int i=0;i<70;i++) { auto f=frame(1000+i,"com.example.app",1000+i*1100); limit.start(f,1000+i*1100); }
  assert(limit.loaded()<=ASB_OBSERVER_MAX_PROCESSES);
  assert(limit.capacity_dropped()+limit.rate_limited()>0);
  AsbObserverCore hints;
  assert(!hints.hint_permit(0));
  assert(hints.hint_permit(1000));
  assert(!hints.hint_permit(2999)); // two-second anti-chatter interval
  for (int64_t t=3000;t<=15000;t+=2000) assert(hints.hint_permit(t));
  assert(!hints.hint_permit(17000)); // ninth request inside one minute is vetoed locally
  assert(hints.hint_permit(61000)); // expired rate window, not a timer or polling loop
  c.prune(120000); // expired history is bounded; live-process semantics are unchanged
  // fix272: one-shot spawn frames, the cold-start budget, the ledger and the policy file.
  auto sp=frame(20,"",5000); sp.kind=ASB_OBSERVER_EVENT_SPAWN; sp.flags=ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH;
  assert(asb_observer_frame_valid(sp));
  sp.flags=ASB_OBSERVER_FLAG_LAUNCH; assert(!asb_observer_frame_valid(sp)); // launch needs top-app
  sp.flags=ASB_OBSERVER_FLAG_TOP_APP; assert(!asb_observer_frame_valid(sp)); // nothing requested
  sp.flags=ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH|32u; assert(!asb_observer_frame_valid(sp)); // unknown bit
  sp.flags=ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH|ASB_OBSERVER_FLAG_DENYLIST; assert(asb_observer_frame_valid(sp));
  sp.flags=ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH; snprintf(sp.package,sizeof(sp.package),"com.example.app");
  assert(asb_observer_frame_valid(sp)); // fix286: a launch-only record may name its package for the class lookup
  snprintf(sp.package,sizeof(sp.package),"com.android.systemui"); assert(!asb_observer_frame_valid(sp));
  snprintf(sp.package,sizeof(sp.package),"bad name"); assert(!asb_observer_frame_valid(sp));
  snprintf(sp.package,sizeof(sp.package),"com.example.app");
  sp.flags=ASB_OBSERVER_FLAG_LEDGER; assert(asb_observer_frame_valid(sp));
  snprintf(sp.package,sizeof(sp.package),"com.android.systemui"); assert(!asb_observer_frame_valid(sp));
  sp.version=1; snprintf(sp.package,sizeof(sp.package),"com.example.app"); assert(!asb_observer_frame_valid(sp));
  auto spawn_as_start=frame(21,"com.example.app",6000); spawn_as_start.kind=ASB_OBSERVER_EVENT_SPAWN; spawn_as_start.flags=ASB_OBSERVER_FLAG_LEDGER;
  AsbObserverCore s2; assert(s2.start(spawn_as_start,6000)==AsbObserverResult::invalid && s2.loaded()==0);
  // fix339: an allowlisted app's SPAWN frame (OBSERVE) starts the record; it must name a valid,
  // unprotected package. An exit counts once and only for the instance that was started.
  spawn_as_start.flags=ASB_OBSERVER_FLAG_OBSERVE; assert(asb_observer_frame_valid(spawn_as_start));
  spawn_as_start.flags=ASB_OBSERVER_FLAG_OBSERVE|ASB_OBSERVER_FLAG_LEDGER|ASB_OBSERVER_FLAG_DENYLIST; assert(asb_observer_frame_valid(spawn_as_start));
  auto obs_empty=spawn_as_start; obs_empty.package[0]=0; assert(!asb_observer_frame_valid(obs_empty));
  auto obs_denied=spawn_as_start; snprintf(obs_denied.package,sizeof(obs_denied.package),"com.android.systemui"); assert(!asb_observer_frame_valid(obs_denied));
  assert(s2.start(spawn_as_start,6000)==AsbObserverResult::accepted && s2.loaded()==1 && s2.events_total()==1);
  assert(s2.has(21,99) && !s2.has(21,98) && !s2.exit_if(21,98) && s2.loaded()==1);
  assert(s2.exit_if(21,99) && !s2.exit_if(21,99) && !s2.exit(21) && s2.loaded()==0 && s2.events_total()==2);
  AsbObserverCore lc;
  assert(!lc.launch_permit(0) && lc.launch_permit(1000) && !lc.launch_permit(1999) && lc.launch_permit(2000));
  int granted=2; for (int64_t t=3000;t<60000;t+=1000) if (lc.launch_permit(t)) ++granted;
  assert(granted==20); // 20 cold starts a minute, then local veto until the window moves
  assert(lc.launch_permit(62000));
  AsbObserverCore lg;
  lg.ledger_record("com.example.sync",0,false,1); lg.ledger_record("com.example.sync",0,false,2);
  lg.ledger_record("com.example.sync",1,true,3); lg.ledger_record("com.example.sync",-1,false,4);
  assert(lg.ledger().at("com.example.sync").screen_off==2 && lg.ledger().at("com.example.sync").screen_on==2);
  assert(lg.ledger().at("com.example.sync").top_app==1 && lg.ledger_events()==4);
  for (int i=0;i<200;i++) lg.ledger_record("com.example.p"+std::to_string(i),1,false,100+i);
  assert(lg.ledger().size()==ASB_OBSERVER_LEDGER_MAX && lg.ledger_evicted()>0);
  assert(lg.ledger().count("com.example.sync")==1); // the busy entry survives one-off churn
  // fix277: the screen-off burst is a 5-minute window over a fixed ring, never a lifetime total.
  assert(lg.ledger().at("com.example.sync").burst_off==2);
  AsbObserverCore bl;
  for (int i=0;i<8;i++) bl.ledger_record("com.example.loop",0,false,1000+i*10000);
  assert(bl.ledger().at("com.example.loop").burst_off==8);
  for (int i=0;i<8;i++) bl.ledger_record("com.example.slow",0,false,1000+int64_t(i)*ASB_OBSERVER_BURST_WINDOW_MS);
  assert(bl.ledger().at("com.example.slow").burst_off==1 && bl.ledger().at("com.example.slow").screen_off==8);
  for (int i=0;i<100;i++) bl.ledger_record("com.example.storm",0,false,1000+i);
  assert(bl.ledger().at("com.example.storm").burst_off==ASB_OBSERVER_BURST_KEEP);
  bl.ledger_record("com.example.loop",1,true,500000); assert(bl.ledger().at("com.example.loop").burst_off==8);
  assert(asb_observer_regular_app_uid(10123) && asb_observer_regular_app_uid(1010123));
  assert(!asb_observer_regular_app_uid(1000) && !asb_observer_regular_app_uid(99123) && !asb_observer_regular_app_uid(90001));
  assert(!asb_observer_regular_app_uid(20123) && !asb_observer_regular_app_uid(-1));
  AsbObserverPolicy pol; const char ok[]="v=2\ngen=1730000000\nobserver=1\nhints=0\nlaunch=1\nledger=0\npkg=com.example.app\npkg=org.example.game\n";
  assert(asb_observer_policy_parse(ok,sizeof(ok)-1,pol) && pol.active() && pol.launch && !pol.ledger && pol.packages==2);
  assert(pol.generation==1730000000UL && pol.selected("org.example.game") && !pol.selected("com.example"));
  const char xok[]="v=2\ngen=1730000001\nobserver=1\nhints=1\nlaunch=1\nledger=1\npkg=com.example.app\npkg=org.example.game\nxpkg=com.example.compat\nxpkg=org.example.game\n";
  assert(asb_observer_policy_parse(xok,sizeof(xok)-1,pol) && pol.active() && pol.excluded_packages==2);
  assert(pol.excluded("com.example.compat") && pol.excluded("org.example.game") && !pol.excluded("com.example.app"));
  assert(pol.selected("com.example.app") && !pol.selected("org.example.game")); // exclusion wins over allowlist
  const char xbad[]="v=2\nlaunch=1\nxpkg=com.android.systemui\n"; assert(!asb_observer_policy_parse(xbad,sizeof(xbad)-1,pol));
  const char xdup[]="v=2\nlaunch=1\nxpkg=com.example.compat\nxpkg=com.example.compat\n"; assert(!asb_observer_policy_parse(xdup,sizeof(xdup)-1,pol));
  const char pdup[]="v=2\nobserver=1\npkg=com.example.app\npkg=com.example.app\n"; assert(!asb_observer_policy_parse(pdup,sizeof(pdup)-1,pol));
  std::string xmany="v=2\nlaunch=1\n"; for (int i=0;i<65;i++) xmany+="xpkg=com.example.x"+std::to_string(i)+"\n";
  assert(!asb_observer_policy_parse(xmany.data(),xmany.size(),pol));
  const char nover[]="observer=1\npkg=com.example.app\n"; assert(!asb_observer_policy_parse(nover,sizeof(nover)-1,pol) && !pol.active());
  const char badpkg[]="v=2\nobserver=1\npkg=com.android.systemui\n"; assert(!asb_observer_policy_parse(badpkg,sizeof(badpkg)-1,pol));
  const char unknown[]="v=2\nlaunch=1\ncap=3000000\n"; assert(!asb_observer_policy_parse(unknown,sizeof(unknown)-1,pol));
  const char flag2[]="v=2\nlaunch=2\n"; assert(!asb_observer_policy_parse(flag2,sizeof(flag2)-1,pol));
  const char idle[]="v=2\nobserver=0\nhints=1\nlaunch=0\nledger=0\n"; assert(asb_observer_policy_parse(idle,sizeof(idle)-1,pol) && !pol.active());
  std::string many="v=2\nobserver=1\n"; for (int i=0;i<65;i++) many+="pkg=com.example.p"+std::to_string(i)+"\n";
  assert(!asb_observer_policy_parse(many.data(),many.size(),pol));
  // fix286: launch classes - strict, bounded, and an invalid file leaves every app normal.
  static AsbObserverClasses cl;
  const char cok[]="v=1\nslow=com.example.heavy\nslow=org.example.hooked\nfast=com.example.light\n";
  assert(asb_observer_classes_parse(cok,sizeof(cok)-1,cl) && cl.valid && cl.slow==2 && cl.fast==1);
  assert(cl.lookup("com.example.heavy")==ASB_LAUNCH_LONG && cl.lookup("org.example.hooked")==ASB_LAUNCH_LONG);
  assert(cl.lookup("com.example.light")==ASB_LAUNCH_SHORT && cl.lookup("com.example.other")==ASB_LAUNCH_NORMAL);
  assert(cl.lookup("")==ASB_LAUNCH_NORMAL && cl.lookup(nullptr)==ASB_LAUNCH_NORMAL);
  const char cnov[]="slow=com.example.heavy\n"; assert(!asb_observer_classes_parse(cnov,sizeof(cnov)-1,cl) && cl.lookup("com.example.heavy")==ASB_LAUNCH_NORMAL);
  const char cv2[]="v=2\nslow=com.example.heavy\n"; assert(!asb_observer_classes_parse(cv2,sizeof(cv2)-1,cl));
  const char cdup[]="v=1\nslow=com.example.app\nfast=com.example.app\n"; assert(!asb_observer_classes_parse(cdup,sizeof(cdup)-1,cl));
  const char cdup2[]="v=1\nfast=com.example.app\nfast=com.example.app\n"; assert(!asb_observer_classes_parse(cdup2,sizeof(cdup2)-1,cl));
  const char cden[]="v=1\nslow=com.android.systemui\n"; assert(!asb_observer_classes_parse(cden,sizeof(cden)-1,cl));
  const char ckey[]="v=1\nslow=com.example.heavy\nlift=10\n"; assert(!asb_observer_classes_parse(ckey,sizeof(ckey)-1,cl) && !cl.valid);
  const char cbad[]="v=1\nslow=com.example.heavy;rm\n"; assert(!asb_observer_classes_parse(cbad,sizeof(cbad)-1,cl));
  const char cnoeq[]="v=1\nslow\n"; assert(!asb_observer_classes_parse(cnoeq,sizeof(cnoeq)-1,cl));
  std::string cmany="v=1\n"; for (int i=0;i<65;i++) cmany+="slow=com.example.s"+std::to_string(i)+"\n";
  assert(!asb_observer_classes_parse(cmany.data(),cmany.size(),cl));
  std::string cfull="v=1\n"; for (int i=0;i<64;i++) cfull+="slow=com.example.s"+std::to_string(i)+"\nfast=com.example.f"+std::to_string(i)+"\n";
  assert(cfull.size()<=ASB_OBSERVER_CLASSES_MAX_BYTES && asb_observer_classes_parse(cfull.data(),cfull.size(),cl) && cl.slow==64 && cl.fast==64);
  const char cempty[]="v=1\n"; assert(asb_observer_classes_parse(cempty,sizeof(cempty)-1,cl) && cl.lookup("com.example.s1")==ASB_LAUNCH_NORMAL);
  std::cout << "observer core ok\n";
}
CPP
  g++ -std=c++17 -Wall -Wextra -Werror -I"$ROOT/src/zygisk" "$T/core.cpp" -o "$T/core" || fail 'C++ build'
  "$T/core" | grep -x 'observer core ok' >/dev/null || fail 'core assertions'
  echo 'PASS observer native core: validation, exclusions, lifecycle/hint/cold-start bounds, ledger, policy and launch-class parsers, exit and TTL'
)

t_zygisk_native_contract() (
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer native contract: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  S="$ROOT/src/zygisk/asb_observer.cpp"
  sh -n "$ROOT/runtime/asb_zygisk.sh" || fail 'allowlist shell syntax'
  bash -n "$ROOT/src/build_ndk_release.sh" || fail 'NDK build syntax'
  grep -q 'REGISTER_ZYGISK_MODULE(Observer)' "$S" || fail 'module entry missing'
  grep -q 'REGISTER_ZYGISK_COMPANION(companion_handler)' "$S" || fail 'companion entry missing'
  grep -q 'preServerSpecialize.*skip()' "$S" || fail 'system_server is not excluded'
  grep -q 'ASB_ZYGISK_POLICY_ABS' "$S" && grep -q 'ASB_ZYGISK_POLICY_REL' "$S" || fail 'generated policy is not the hot-path input'
  ! grep -q 'ASB_ZYGISK_CONFIG\|ASB_ZYGISK_DIR\|std::ifstream\|packages.list' "$S" \
    || fail 'app processes still parse governor.conf, the allowlist file or /data/adb/asb'
  grep -q 'asb_observer_regular_app_uid(args->uid)' "$S" && grep -q 'is_child_zygote' "$S" \
    || fail 'isolated/system/app-zygote processes are not filtered before any syscall'
  ! grep -q 'api_->exemptFd\|socket_ = sock\|package_ = base' "$S" \
    || fail 'an app-side retained socket/state returned'
  grep -q 'close(sock);' "$S" && grep -q 'return skip();' "$S" \
    || fail 'one-shot app lifecycle does not close and request unload'
  grep -q 'rm -f "$POLICY"' "$ROOT/runtime/asb_zygisk.sh" || fail 'safe mode/disable does not withdraw the policy'
  ! grep -q 'api_->hookJniNativeMethods\|api_->pltHook\|scaling_\|APP_FOREGROUND\|APP_CAMERA' "$S" \
    || fail 'observer gained hooks, hardware writes or unimplemented events'
  grep -q 'ASB_GOVERNOR_SOCKET "/dev/.asb/ctl.sock"' "$S" || fail 'bounded governor refresh channel missing'
  grep -q 'static const char command\[\] = "zygisk-refresh"' "$S" || fail 'refresh carries more than its fixed opcode'
  grep -q 'static const char command\[\] = "zygisk-launch"' "$S" || fail 'cold start carries more than its fixed opcode'
  grep -q 'static const char command\[\] = "zygisk-launch-long"' "$S" && grep -q 'static const char command\[\] = "zygisk-launch-short"' "$S" \
    || fail 'launch classes are not fixed opcodes'
  ! grep -q 'request_governor(frame\|request_governor(base\|request_governor(package\|request_governor(std::' "$S" || fail 'a package reaches the governor request'
  grep -q 'api_->getFlags() & zygisk::PROCESS_ON_DENYLIST' "$S" || fail 'the unmount flag is not counted'
  grep -q 'const bool observe = !base.empty() && policy.selected(base.c_str());' "$S" \
    || fail 'the unmount flag (every app without root on KernelSU) still silences the allowlist'
  [ "$(grep -c 'classes_locked()' "$S")" = 2 ] || fail 'launch classes are read outside the companion'
  sed -n '/void preAppSpecialize/,/void preServerSpecialize/p' "$S" | grep 'CLASSES' >/dev/null && fail 'the zygote side reads the launch classes'
  grep -q 'ASB_ZYGISK_CLASSES_ABS "/data/adb/modules/AutoSystemBoost/zygisk/classes"' "$ROOT/src/zygisk/asb_observer_protocol.h" || fail 'classes path'
  ! grep -q 'slow=\|fast=' "$ROOT/runtime/asb_zygisk.sh" || fail 'launch classes leaked into the process policy'
  grep -q "printf 'xpkg=%s" "$ROOT/runtime/asb_zygisk.sh" || fail 'owner exclusions do not reach the generated policy'
  ! grep -q 'fsync' "$S" || fail 'companion state is fsynced to flash on every event'
  grep -q 'ASB_GOVERNOR_HINT_TIMEOUT_US 100000' "$S" || fail 'governor round trip is not bounded to 100 ms'
  ! grep -q 'profile:\|start-session:\|zygisk-refresh:' "$S" || fail 'observer gained a profile/policy command'
  ! grep -q 'write_all(socket_' "$S" || fail 'the removed retained-socket START send returned'
  [ "$(grep -c 'send_spawn(sock,' "$S")" = 1 ] || fail 'more than the single one-shot spawn send exists'
  grep -q 'MSG_NOSIGNAL | MSG_DONTWAIT' "$S" || fail 'optional spawn telemetry can still block app startup'
  grep -q 'policy.excluded(base.c_str())' "$S" && grep -q 'policy.excluded(frame.package)' "$S" \
    || fail 'owner exclusion is not enforced on both app and companion sides'
  grep -q 'std::lock_guard<std::mutex>' "$S" || fail 'parallel companion handlers are not serialized'
  grep -q 'SO_PEERCRED' "$S" && grep -q 'process_start_ticks(frame.pid)' "$S" || fail 'peer/PID reuse validation missing'
  # fix339: exits are watched by the companion through process fds in one poll() without a
  # timeout - an event wait, not a periodic loop - and the watch set is bounded.
  grep -q 'const int pidfd = open_pidfd(frame.pid);' "$S" || fail 'allowlisted exits still depend on the app keeping its socket'
  grep -q 'poll(fds.data(), static_cast<nfds_t>(fds.size()), -1)' "$S" || fail 'the exit watcher is not a pure event wait'
  grep -q 'watches_.size() >= ASB_OBSERVER_MAX_PROCESSES' "$S" || fail 'the process-fd watch set is unbounded'
  G="$ROOT/src/asb_governor.c"
  sed -n '/else if (strcmp(cmd, "zygisk-refresh") == 0)/,/else if (strcmp(cmd, "status")/p' "$G" > "$T.hint"
  grep -q 'g_asb_cfg.zygisk_enabled' "$T.hint" && grep -q 'g_asb_cfg.zygisk_hints' "$T.hint" || fail 'governor hint opt-in gates missing'
  grep -q 'zygisk_observer/disable' "$T.hint" && grep -q 'err:screen_off' "$T.hint" || fail 'safe-mode/screen-off veto missing'
  grep -q 'need_metrics = 1' "$T.hint" && grep -q 'asb_smart_pkg_cache_invalidate' "$T.hint" || fail 'hint does not request fresh evidence'
  ! grep -q 'force_write = 1\|g_last_reassert = 0\|profile_idx =\|CPU_MAX\|scaling_' "$T.hint" || fail 'hint bypassed normal governor policy'
  rm -f "$T.hint"
  sed -n '/else if (strcmp(cmd, "zygisk-launch") == 0 ||/,/else if (strcmp(cmd, "status")/p' "$G" > "$T.launch"
  grep -q 'g_asb_cfg.zygisk_enabled' "$T.launch" && grep -q 'g_asb_cfg.zygisk_launch' "$T.launch" || fail 'cold-start opt-in gates missing'
  grep -q 'zygisk_observer/disable' "$T.launch" && grep -q 'err:screen_off' "$T.launch" || fail 'cold-start safe-mode/screen-off veto missing'
  grep -q 'g_unlock_cold_kick = asb_cold_kick_merge(g_unlock_cold_kick, cold_class);' "$T.launch" && grep -q 'need_metrics = 1' "$T.launch" \
    || fail 'cold start does not feed the existing lift'
  grep -q 'strcmp(cmd, "zygisk-launch-long") == 0 ? ASB_COLD_LONG' "$T.launch" && grep -q 'strcmp(cmd, "zygisk-launch-short") == 0 ? ASB_COLD_SHORT : ASB_COLD_NORMAL' "$T.launch" \
    || fail 'launch class opcodes are not decoded'
  grep -q 'strcmp(cmd, "zygisk-launch-long") == 0 ||' "$G" && grep -q 'strcmp(cmd, "zygisk-launch-short") == 0)' "$G" || fail 'class opcodes are logged on every launch'
  ! grep -q 'force_write = 1\|g_last_reassert = 0\|profile_idx =\|CPU_MAX\|scaling_\|g_unlock_until_ms' "$T.launch" \
    || fail 'cold start bypassed the lift gates or wrote a cap'
  rm -f "$T.launch"
  grep -q 'for _zabi in arm64-v8a armeabi-v7a' "$ROOT/src/build_ndk_release.sh" || fail 'both ABIs are not built'
  grep -q 'zygisk_module_entry' "$ROOT/src/build_ndk_release.sh" && grep -q 'zygisk_companion_entry' "$ROOT/src/build_ndk_release.sh" \
    || fail 'export verification missing'
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
  if command -v g++ >/dev/null 2>&1; then
    cat > "$T/jni.h" <<'JNI'
#pragma once
#include <cstdint>
typedef int32_t jint; typedef int64_t jlong; typedef uint8_t jboolean; typedef void* jobject; typedef jobject jstring; typedef jobject jintArray; typedef jobject jobjectArray;
struct JNINativeMethod { const char* name; const char* signature; void* fnPtr; };
struct JNIEnv { const char* GetStringUTFChars(jstring, void*){return nullptr;} void ReleaseStringUTFChars(jstring,const char*){} bool ExceptionCheck(){return false;} void ExceptionClear(){} };
JNI
    cat > "$T/server_abi.cpp" <<'CPP'
#include "zygisk.hpp"
struct ExpectedServerArgs {
  jint &uid; jint &gid; jintArray &gids; jint &runtime_flags;
  jlong &permitted_capabilities; jlong &effective_capabilities;
};
static_assert(sizeof(zygisk::ServerSpecializeArgs) == sizeof(ExpectedServerArgs),
              "Zygisk API 5 server argument layout must include gids");
CPP
    g++ -std=c++17 -Wall -Wextra -Werror -I"$T" -I"$ROOT/src/zygisk" -fsyntax-only "$T/server_abi.cpp" || fail 'server specialization ABI'
    g++ -std=c++17 -Wall -Wextra -Werror -Wno-unused-parameter -I"$T" -I"$ROOT/src/zygisk" \
      -DASB_ABI_TAG='"arm64-v8a"' -fsyntax-only "$S" || fail 'native source syntax'
    cat > "$T/ipc.cpp" <<'CPP'
#include <string>
std::string test_dir, test_socket;
#define ASB_GOVERNOR_SOCKET (test_socket.c_str())
#define ASB_GOVERNOR_CLIENT_DIR (test_dir.c_str())
#include "asb_observer.cpp"
#include <cassert>
#include <thread>
static int reply_server_socket() {
  int fd=socket(AF_UNIX,SOCK_DGRAM|SOCK_CLOEXEC,0); assert(fd>=0);
  sockaddr_un addr{}; addr.sun_family=AF_UNIX;
  snprintf(addr.sun_path,sizeof(addr.sun_path),"%s",test_socket.c_str());
  unlink(addr.sun_path); assert(bind(fd,reinterpret_cast<sockaddr*>(&addr),sizeof(addr))==0);
  return fd;
}
static void reply_server(int fd,const char *reply) {
  timeval tv{1,0}; setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&tv,sizeof(tv));
  char buf[64]{}; sockaddr_un src{}; socklen_t len=sizeof(src);
  ssize_t n=recvfrom(fd,buf,sizeof(buf)-1,0,reinterpret_cast<sockaddr*>(&src),&len);
  assert(n==14 && std::strcmp(buf,"zygisk-refresh")==0); // no package/PID/cap payload
  assert(sendto(fd,reply,std::strlen(reply),0,reinterpret_cast<sockaddr*>(&src),len)==static_cast<ssize_t>(std::strlen(reply)));
  close(fd); unlink(test_socket.c_str());
}
int main(int argc,char **argv) {
  assert(argc==2); test_dir=argv[1]; test_socket=test_dir+"/missing.sock";
  assert(request_governor_refresh()==GovernorHintResult::unavailable);
  test_socket=test_dir+"/governor.sock";
  int ok_fd=reply_server_socket(); std::thread ok(reply_server,ok_fd,"ok");
  assert(request_governor_refresh()==GovernorHintResult::accepted); ok.join();
  int veto_fd=reply_server_socket(); std::thread veto(reply_server,veto_fd,"err:screen_off");
  assert(request_governor_refresh()==GovernorHintResult::vetoed); veto.join();
  std::string client=test_dir+"/zygisk_hint_"+std::to_string(getpid())+".sock";
  assert(access(client.c_str(),F_OK)!=0); // no persistent governor socket left behind
  return 0;
}
CPP
    g++ -std=c++17 -Wall -Wextra -Werror -Wno-unused-parameter -pthread -I"$T" -I"$ROOT/src/zygisk" \
      -DASB_ABI_TAG='"arm64-v8a"' "$T/ipc.cpp" -o "$T/ipc" || fail 'native IPC fixture build'
    "$T/ipc" "$T" || fail 'governor refresh ack/veto/timeout runtime'
  fi
  # fix285: the companion's windows and state age are on the suspend-aware clock.
  grep -q 'clock_gettime(CLOCK_BOOTTIME, &ts)' "$ROOT/src/zygisk/asb_observer_protocol.h" || fail 'no CLOCK_BOOTTIME source'
  grep -q 'const int64_t now = asb_observer_boottime_ms();' "$ROOT/src/zygisk/asb_observer.cpp" || fail 'companion windows still on CLOCK_MONOTONIC'
  grep -q 'updated_boottime_ms' "$ROOT/src/zygisk/asb_observer.cpp" || fail 'state does not carry a boottime stamp'
  ! grep -q 'asb_observer_monotonic_ms()' "$ROOT/src/zygisk/asb_observer_core.h" || fail 'the core reads a clock itself'
  echo 'PASS observer native contract: fail-open, no hooks/cap writer, bounded refresh IPC, two ABIs, suspend-aware windows and synchronized diagnostics'
)

t_zygisk_policy_read_runtime() (
  # V66 dev29. dev23 added a stat-keyed policy cache to the Observer object. read_policy runs
  # from preAppSpecialize, i.e. in the freshly forked app process, so whatever it stores stays in
  # that process; under Magisk the module is even dlopened and constructed anew in every app
  # process. The cache could never serve the next fork and only added a stat and an fstat, so the
  # simple read is back. This drives the REAL Observer with wrapped libc calls: one open, one
  # parse, no stat per read; replacement, removal, malformed and inactive policies; every
  # failure leaves an empty inactive policy; EACCES falls back to the loader's module dir.
  # The policy is mapped after one fstat of the open descriptor, so the app's /proc/self/io
  # counts no read for it (only ordinary apps load it: a read-count detector compares them with
  # isolated ones); a refused fstat or mmap falls back to read().
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer policy read: $*" >&2; exit 1; }
  command -v g++ >/dev/null 2>&1 || { echo 'SKIP observer policy read: no g++'; exit 0; }
  ! grep -Eq 'policy_cached_|PolicyStamp|cached_policy_' "$ROOT/src/zygisk/asb_observer.cpp" || fail 'a cross-fork policy cache is back'
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/inc" "$T/mod/zygisk"
  cat > "$T/inc/jni.h" <<'JNI'
#pragma once
#include <cstdint>
typedef int32_t jint; typedef int64_t jlong; typedef uint8_t jboolean; typedef void* jobject; typedef jobject jstring; typedef jobject jintArray; typedef jobject jobjectArray;
struct JNINativeMethod { const char* name; const char* signature; void* fnPtr; };
struct JNIEnv { const char* GetStringUTFChars(jstring, void*){return nullptr;} void ReleaseStringUTFChars(jstring,const char*){} bool ExceptionCheck(){return false;} void ExceptionClear(){} };
JNI
  cat > "$T/read.cpp" <<'CPP'
#include <string>
static std::string g_policy_abs, g_policy_rel, g_run_dir, g_classes, g_gov_state, g_socket, g_client_dir;
#define ASB_ZYGISK_POLICY_ABS (g_policy_abs.c_str())
#define ASB_ZYGISK_POLICY_REL (g_policy_rel.c_str())
#define ASB_ZYGISK_RUN_DIR (g_run_dir.c_str())
#define ASB_ZYGISK_CLASSES_ABS (g_classes.c_str())
#define ASB_GOVERNOR_STATE (g_gov_state.c_str())
#define ASB_GOVERNOR_SOCKET (g_socket.c_str())
#define ASB_GOVERNOR_CLIENT_DIR (g_client_dir.c_str())
#include "zygisk.hpp"
#include "asb_observer_core.h"
#include <cassert>
#include <cerrno>
#include <cstdarg>
#include <cstdlib>
#include <fcntl.h>
#include <fstream>
#include <map>
#include <mutex>
#include <poll.h>
#include <pthread.h>
#include <set>
#include <sstream>
#include <string>
#include <sys/eventfd.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/un.h>
#include <unistd.h>
#include <vector>

static bool g_deny_abs = false, g_fail_stat = false, g_fail_open = false, g_fail_fstat = false;
static bool g_fail_fstatat = false, g_no_moddir = false, g_fail_mmap = false;
static int g_mmaps = 0, g_munmaps = 0;
static int g_moddir = -1;
static zygisk::internal::module_abi *g_abi = nullptr;
static bool register_module(zygisk::internal::api_table *, zygisk::internal::module_abi *abi) { g_abi = abi; return true; }
static int g_opens = 0, g_openats = 0, g_reads = 0, g_parses = 0, g_stats = 0, g_fstatats = 0, g_fstats = 0;
static std::set<int> g_policy_fds;
// Directory descriptors handed out by the fake getModuleDir(): like the real loader, a new
// one per call that the module owns; each must be closed by the module before it returns.
static std::set<int> g_dir_fds;
static int g_dir_handed = 0;
static bool is_abs(const char *p) { return p && g_policy_abs == p; }
static bool is_rel(const char *p) { return p && g_policy_rel == p; }
[[maybe_unused]] static int test_open(const char *path, int flags, ...) {
  if (is_abs(path) && g_deny_abs) { errno = EACCES; return -1; }
  if (is_abs(path) && g_fail_open) { errno = EIO; return -1; }
  mode_t mode = 0;
  if (flags & O_CREAT) { va_list ap; va_start(ap, flags); mode = static_cast<mode_t>(va_arg(ap, int)); va_end(ap); }
  const int fd = open(path, flags, mode);
  if (fd >= 0 && is_abs(path)) { ++g_opens; g_policy_fds.insert(fd); }
  return fd;
}
[[maybe_unused]] static int test_openat(int dir, const char *path, int flags, ...) {
  mode_t mode = 0;
  if (flags & O_CREAT) { va_list ap; va_start(ap, flags); mode = static_cast<mode_t>(va_arg(ap, int)); va_end(ap); }
  const int fd = openat(dir, path, flags, mode);
  if (fd >= 0 && is_rel(path)) { ++g_openats; g_policy_fds.insert(fd); }
  return fd;
}
[[maybe_unused]] static int test_stat(const char *path, struct stat *st) {
  if (is_abs(path)) {
    ++g_stats;
    if (g_deny_abs) { errno = EACCES; return -1; }
    if (g_fail_stat) { errno = EIO; return -1; }
  }
  return stat(path, st);
}
[[maybe_unused]] static int test_fstatat(int dir, const char *path, struct stat *st, int flags) {
  if (is_rel(path)) {
    ++g_fstatats;
    if (g_fail_fstatat) { errno = EIO; return -1; }
  }
  return fstatat(dir, path, st, flags);
}
[[maybe_unused]] static int test_fstat(int fd, struct stat *st) {
  if (g_policy_fds.count(fd)) { ++g_fstats; if (g_fail_fstat) { errno = EIO; return -1; } }
  return fstat(fd, st);
}
[[maybe_unused]] static void *test_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off) {
  if (g_policy_fds.count(fd)) { ++g_mmaps; if (g_fail_mmap) { errno = EACCES; return MAP_FAILED; } }
  return mmap(addr, len, prot, flags, fd, off);
}
[[maybe_unused]] static int test_munmap(void *addr, size_t len) { ++g_munmaps; return munmap(addr, len); }
static ssize_t test_read(int fd, void *buf, size_t cap) {
  if (g_policy_fds.count(fd)) ++g_reads;
  return read(fd, buf, cap);
}
[[maybe_unused]] static int test_close(int fd) { g_policy_fds.erase(fd); g_dir_fds.erase(fd); return close(fd); }
static bool test_parse(const char *text, size_t len, AsbObserverPolicy &out) {
  ++g_parses;
  return asb_observer_policy_parse(text, len, out);
}
#define private public
#define open(...) test_open(__VA_ARGS__)
#define openat(...) test_openat(__VA_ARGS__)
#define stat(path, st) test_stat(path, st)
#define fstatat(dir, path, st, flags) test_fstatat(dir, path, st, flags)
#define fstat(fd, st) test_fstat(fd, st)
#define read(fd, buf, cap) test_read(fd, buf, cap)
#define mmap(...) test_mmap(__VA_ARGS__)
#define munmap(addr, len) test_munmap(addr, len)
#define close(fd) test_close(fd)
#define asb_observer_policy_parse(text, len, out) test_parse(text, len, out)
#include "asb_observer.cpp"
#undef asb_observer_policy_parse
#undef close
#undef munmap
#undef mmap
#undef read
#undef fstat
#undef fstatat
#undef stat
#undef openat
#undef open
#undef private

static bool rd(Observer &o, AsbObserverPolicy &p) { Observer::ModuleDir dir(o.api_); return o.read_policy(p, dir); }
static void put_policy(const std::string &text) {
  const std::string tmp = g_policy_abs + ".tmp";
  { std::ofstream f(tmp, std::ios::trunc); f << text; f.close(); assert(f); }
  assert(rename(tmp.c_str(), g_policy_abs.c_str()) == 0);
}
static void reset_counts() {
  g_opens = g_openats = g_reads = g_parses = g_stats = g_fstatats = g_fstats = g_mmaps = g_munmaps = 0;
}
// read() calls the kernel counts for this process (syscr), or -1 where /proc/self/io is closed.
static long syscr() {
  char b[512]; const int fd = open("/proc/self/io", O_RDONLY | O_CLOEXEC);
  if (fd < 0) return -1;
  const ssize_t n = read(fd, b, sizeof(b) - 1); close(fd);
  if (n <= 0) return -1;
  b[n] = 0; const char *p = std::strstr(b, "syscr: ");
  return p ? std::strtol(p + 7, nullptr, 10) : -1;
}
int main(int argc, char **argv) {
  assert(argc == 2);
  g_policy_abs = std::string(argv[1]) + "/zygisk/policy";
  g_policy_rel = "zygisk/policy";
  g_run_dir = std::string(argv[1]) + "/run";
  g_classes = std::string(argv[1]) + "/zygisk/classes";
  g_gov_state = std::string(argv[1]) + "/state";
  g_socket = std::string(argv[1]) + "/ctl.sock";
  g_client_dir = argv[1];
  g_moddir = open(argv[1], O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  assert(g_moddir >= 0);
  zygisk::internal::api_table table{};
  table.registerModule = register_module;
  table.getModuleDir = [](void *) {
    if (g_no_moddir) return -1;
    const int d = dup(g_moddir);
    if (d >= 0) { g_dir_fds.insert(d); ++g_dir_handed; }
    return d;
  };
  zygisk_module_entry(&table, nullptr);
  assert(g_abi);
  Observer &observer = *static_cast<Observer *>(g_abi->impl);
  AsbObserverPolicy p;
  reset_counts();
  assert(!rd(observer, p) && !p.valid && !p.active());
  assert(g_opens == 0 && g_openats == 0 && g_parses == 0);

  put_policy("v=2\ngen=1\nobserver=1\nhints=0\nlaunch=0\nledger=0\npkg=com.example.aa\n");
  reset_counts();
  assert(rd(observer, p) && p.active() && p.generation == 1 && p.selected("com.example.aa"));
  assert(g_opens == 1 && g_openats == 0 && g_reads == 0 && g_parses == 1);
  assert(g_stats == 0 && g_fstats == 1 && g_fstatats == 0 && g_mmaps == 1 && g_munmaps == 1);
  for (int i = 0; i < 3; ++i) assert(rd(observer, p) && p.generation == 1);
  assert(g_opens == 4 && g_parses == 4 && g_stats == 0 && g_fstats == 4 && g_reads == 0);
  assert(g_policy_fds.empty());
  // What the kernel counts: the two io reads of the probe itself, and nothing for the policy.
  { const long a = syscr(), b = syscr();
    if (a >= 0) { const long base = b - a; const long c = syscr(); assert(rd(observer, p)); const long e = syscr();
      assert(e - c == base); } }
  // mmap or fstat refused: the same policy through read(), descriptor closed either way.
  g_fail_mmap = true; reset_counts();
  assert(rd(observer, p) && p.generation == 1 && g_reads == 2 && g_mmaps == 1 && g_munmaps == 0 && g_parses == 1);
  g_fail_mmap = false; g_fail_fstat = true; reset_counts();
  assert(rd(observer, p) && p.generation == 1 && g_reads == 2 && g_mmaps == 0 && g_parses == 1);
  g_fail_fstat = false;
  assert(g_policy_fds.empty());
  // Larger than the limit: refused on both paths, never mapped.
  put_policy(std::string("v=2\ngen=9\nobserver=1\nhints=0\nlaunch=0\nledger=0\n") + std::string(ASB_OBSERVER_POLICY_MAX_BYTES, '\n'));
  reset_counts();
  assert(!rd(observer, p) && !p.valid && g_mmaps == 0 && g_parses == 0);
  put_policy("v=2\ngen=1\nobserver=1\nhints=0\nlaunch=0\nledger=0\npkg=com.example.aa\n");

  put_policy("v=2\ngen=2\nobserver=1\nhints=1\nlaunch=0\nledger=0\npkg=com.example.bb\n");
  assert(rd(observer, p) && p.generation == 2 && p.hints && p.selected("com.example.bb"));
  assert(!p.selected("com.example.aa"));
  assert(unlink(g_policy_abs.c_str()) == 0);
  assert(!rd(observer, p) && !p.valid && !p.active() && p.packages == 0);

  put_policy("v=2\ngen=3\nobserver=1\nhints=0\nlaunch=0\nledger=0\npkg=com.example.cc\n");
  assert(rd(observer, p) && p.generation == 3);
  put_policy("v=2\nlaunch=1\ncap=1\n");
  assert(!rd(observer, p) && !p.valid && !p.active() && p.packages == 0);

  put_policy("v=2\ngen=4\nobserver=0\nhints=0\nlaunch=0\nledger=0\n");
  assert(rd(observer, p) && p.valid && !p.active());

  put_policy("v=2\ngen=5\nobserver=1\nhints=0\nlaunch=0\nledger=0\npkg=com.example.dd\n");
  g_fail_open = true; g_no_moddir = true;
  assert(!rd(observer, p) && !p.valid && !p.active() && p.packages == 0);
  g_no_moddir = false;
  reset_counts();
  g_dir_handed = 0;
  assert(rd(observer, p) && p.generation == 5 && g_opens == 0 && g_openats == 1);
  // test32: the module-dir descriptor is closed by the time the read returns.
  assert(g_dir_handed == 1 && g_dir_fds.empty());
  // One app start opens two files through the folder: one request to the daemon, not two, and
  // the descriptor is gone with the object. A refusal is not asked for again either.
  g_dir_handed = 0;
  { Observer::ModuleDir dir(observer.api_);
    assert(g_dir_handed == 0);
    assert(dir.open_file("zygisk/screenshot.policy", O_RDONLY | O_CLOEXEC) < 0);
    assert(observer.read_policy(p, dir) && p.generation == 5 && g_dir_handed == 1 && g_dir_fds.size() == 1); }
  assert(g_dir_handed == 1 && g_dir_fds.empty());
  { Observer::ModuleDir dir(observer.api_); g_no_moddir = true;
    assert(!observer.read_policy(p, dir)); g_no_moddir = false;
    assert(!observer.read_policy(p, dir) && g_dir_handed == 1); }
  g_fail_open = false;

  g_deny_abs = true;
  reset_counts();
  assert(rd(observer, p) && p.generation == 5 && g_opens == 0 && g_openats == 1);
  g_no_moddir = true;
  assert(!rd(observer, p) && !p.valid && !p.active());
  g_no_moddir = false;

  Observer fallback;
  fallback.onLoad(observer.api_, nullptr);
  reset_counts();
  assert(rd(fallback, p) && p.generation == 5 && p.selected("com.example.dd"));
  assert(g_opens == 0 && g_openats == 1 && g_reads == 0 && g_mmaps == 1 && g_parses == 1 && g_stats == 0 && g_fstatats == 0);
  assert(unlink(g_policy_abs.c_str()) == 0);
  assert(!rd(fallback, p) && !p.valid && !p.active() && p.packages == 0);
  // Also on the failure path (file gone after the directory was handed out).
  assert(g_dir_fds.empty());
  g_deny_abs = false;
  close(g_moddir);
  return 0;
}
CPP
  g++ -std=c++17 -Wall -Wextra -Werror -Werror=narrowing -Wno-unused-parameter -pthread -I"$T/inc" -I"$ROOT/src/zygisk" \
    -DASB_ABI_TAG='"arm64-v8a"' "$T/read.cpp" -o "$T/read" || fail 'policy read fixture build'
  "$T/read" "$T/mod" || fail 'policy read runtime assertions'
  # test32: every module-dir descriptor goes through the one object that closes it.
  [ "$(grep -c 'api_->getModuleDir()' "$ROOT/src/zygisk/asb_observer.cpp")" = 1 ] || fail 'getModuleDir() called outside ModuleDir'
  echo 'PASS observer policy read: one open, one fstat, one mapping and one parse per read, no counted read (read() only where fstat or mmap is refused), replacement, removal, malformed and inactive policies, fail-closed errors, EACCES module-dir fallback, one directory request per app start, its descriptor closed'
)

t_zygisk_hot_path_runtime() (
  # fix272: the REAL module and companion, driven through the Zygisk ABI on the host with a
  # fake loader table. Dormant = no policy, DLCLOSE and no companion; isolated/system
  # uids and app-zygote children never reach the policy; a top-app cold start sends one
  # package-free frame; the ledger names the package; an allowlisted process keeps its fd.
  # The companion turns those into a governor "zygisk-launch", a tmpfs ledger and counters.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer hot path: $*" >&2; exit 1; }
  command -v g++ >/dev/null 2>&1 || { echo 'SKIP observer hot path: no g++'; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/inc" "$T/run" "$T/gov"
  cat > "$T/inc/jni.h" <<'JNI'
#pragma once
#include <cstdint>
#include <string>
typedef int32_t jint; typedef int64_t jlong; typedef uint8_t jboolean; typedef void* jobject; typedef jobject jstring; typedef jobject jintArray; typedef jobject jobjectArray;
struct JNINativeMethod { const char* name; const char* signature; void* fnPtr; };
extern std::string g_nice;
struct JNIEnv { const char* GetStringUTFChars(jstring, void*){return g_nice.c_str();} void ReleaseStringUTFChars(jstring,const char*){} bool ExceptionCheck(){return false;} void ExceptionClear(){} };
JNI
  cat > "$T/hot.cpp" <<'CPP'
#include <string>
std::string g_nice;
#include "asb_observer_protocol.h"
#include <atomic>
// A frozen companion clock keeps the per-second rate-limit check independent of runner speed.
static std::atomic<int64_t> g_frozen_ms{-1};
static int64_t hot_boottime_ms(){ const int64_t f=g_frozen_ms.load(); return f>=0?f:asb_observer_boottime_ms(); }
#define asb_observer_boottime_ms hot_boottime_ms
#include "asb_observer.cpp"
#include <cassert>
#include <chrono>
#include <fstream>
#include <iostream>
#include <sys/wait.h>
#include <thread>
#include <vector>
using namespace zygisk::internal;
static module_abi *g_abi; static int g_connects=0, g_dlclose=0, g_exempt=0, g_peer=-1;
static bool g_fill_socket=false;
static bool reg(api_table*, module_abi *abi){ g_abi=abi; return true; }
static bool exempt(int){ ++g_exempt; return true; }
static int connect_c(void*){
  ++g_connects; int sv[2]; if (socketpair(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0,sv)) return -1;
  if(g_fill_socket){
    int small=4096; setsockopt(sv[0],SOL_SOCKET,SO_SNDBUF,&small,sizeof(small));
    int fl=fcntl(sv[0],F_GETFL,0); assert(fl>=0 && fcntl(sv[0],F_SETFL,fl|O_NONBLOCK)==0);
    char fill[4096]{}; while(send(sv[0],fill,sizeof(fill),MSG_NOSIGNAL)>0){}
    assert(errno==EAGAIN || errno==EWOULDBLOCK); assert(fcntl(sv[0],F_SETFL,fl)==0);
  }
  g_peer=sv[1]; return sv[0];
}
static void setopt(void*, zygisk::Option o){ if (o==zygisk::DLCLOSE_MODULE_LIBRARY) ++g_dlclose; }
static int moddir(void*){ return -1; }
static uint32_t g_flags=0;
static uint32_t flags_fn(void*){ return g_flags; }
static void put_policy(const char *text){ std::ofstream f(ASB_ZYGISK_POLICY_ABS); f<<text; }
static jint uid=10123, gid=10123, rf=0, me=0; static jintArray gids=nullptr; static jobjectArray rl=nullptr;
static jstring se=nullptr, nn=reinterpret_cast<jstring>(1), isa=nullptr, add=nullptr; static jboolean child=0, top=0;
static zygisk::AppSpecializeArgs args{uid,gid,gids,rf,rl,me,se,nn,isa,add,nullptr,&child,&top,nullptr,nullptr,nullptr,nullptr,nullptr};
static void pre(){ g_abi->preAppSpecialize(g_abi->impl,&args); }
static AsbObserverFrame take(){ AsbObserverFrame f{}; assert(g_peer>=0); assert(read_frame(g_peer,f)==1); return f; }
static std::vector<std::string> gov_cmds;
static void governor(int fd,int n){ for(int i=0;i<n;i++){ char b[64]{}; sockaddr_un src{}; socklen_t l=sizeof(src);
  timeval tv{2,0}; setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&tv,sizeof(tv));
  ssize_t r=recvfrom(fd,b,sizeof(b)-1,0,reinterpret_cast<sockaddr*>(&src),&l); if(r<=0) return; gov_cmds.push_back(b);
  sendto(fd,"ok",2,0,reinterpret_cast<sockaddr*>(&src),l);} }
static std::string state(){ std::ifstream f(std::string(ASB_ZYGISK_RUN_DIR)+"/state.arm64-v8a.tsv"); return std::string((std::istreambuf_iterator<char>(f)),{}); }
static long zval(const std::string &s, const char *key){ std::string k=std::string("Z\t")+key+"\t"; size_t at=s.find(k);
  return at==std::string::npos ? -1 : std::atol(s.c_str()+at+k.size()); }
static bool has_proc(const std::string &s, pid_t pid){ return s.find("\nP\t"+std::to_string(pid)+"\t")!=std::string::npos; }
static bool wait_state(bool (*ok)(const std::string&)){ for(int i=0;i<400;i++){ if(ok(state())) return true; std::this_thread::sleep_for(std::chrono::milliseconds(5)); } return false; }
// fix339: a real child process stands in for an allowlisted app. Its own connection gives
// SO_PEERCRED its PID, as the loader's companion socket does; "keep" is an app whose socket the
// loader let it keep (a START follows), otherwise the socket is gone right after SPAWN.
struct App { pid_t pid; int go; };
static std::string g_comp_path;
static App start_app(const char *pkg, bool keep){
  AsbObserverFrame sp=make_frame(ASB_OBSERVER_EVENT_SPAWN,ASB_OBSERVER_FLAG_OBSERVE|ASB_OBSERVER_FLAG_LEDGER,pkg);
  AsbObserverFrame st=make_frame(ASB_OBSERVER_EVENT_PROCESS_START,0,pkg);
  sockaddr_un a{}; a.sun_family=AF_UNIX; snprintf(a.sun_path,sizeof(a.sun_path),"%s",g_comp_path.c_str());
  int go[2]; assert(!pipe(go));
  pid_t pid=fork(); assert(pid>=0);
  if(pid==0){ close(go[1]);
    sp.pid=st.pid=getpid(); sp.process_start_ticks=st.process_start_ticks=process_start_ticks(sp.pid);
    int c=socket(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0);
    if(c<0 || connect(c,reinterpret_cast<sockaddr*>(&a),sizeof(a))) _exit(2);
    if(!write_all(c,&sp,sizeof(sp))) _exit(3);
    if(keep){ if(!write_all(c,&st,sizeof(st))) _exit(4); } else close(c);
    char b; while(read(go[0],&b,1)<0 && errno==EINTR){}
    _exit(0); }
  close(go[0]); return App{pid,go[1]};
}
static void stop_app(const App &app){ char z=1; assert(write(app.go,&z,1)==1); close(app.go); int st=0; assert(waitpid(app.pid,&st,0)==app.pid && WIFEXITED(st) && WEXITSTATUS(st)==0); }
static void companion_send(const AsbObserverFrame &f){ int sv[2]; assert(!socketpair(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0,sv));
  std::thread t(zygisk_companion_entry,sv[1]); assert(write_all(sv[0],&f,sizeof(f))); close(sv[0]); t.join(); }
int main(){
  api_table table{}; table.registerModule=reg; table.exemptFd=exempt; table.connectCompanion=connect_c;
  table.setOption=setopt; table.getModuleDir=moddir; table.getFlags=flags_fn;
  JNIEnv env; zygisk_module_entry(&table,&env); assert(g_abi);
  // Dormant: no policy file, so DLCLOSE and no companion.
  g_nice="com.example.app"; top=1; pre(); assert(g_dlclose==1 && g_connects==0);
  auto t0=std::chrono::steady_clock::now(); for(int i=0;i<20000;i++) pre();
  double ns=std::chrono::duration<double,std::nano>(std::chrono::steady_clock::now()-t0).count()/20000;
  std::cout<<"dormant_ns="<<static_cast<long>(ns)<<"\n";
  assert(g_connects==0);
  // Cold-start lift only: a top-app regular app sends one frame and unloads. fix286: the frame
  // names the package for the companion's launch-class lookup (never stored, never sent on).
  put_policy("v=2\ngen=7\nobserver=0\nhints=0\nlaunch=1\nledger=0\n");
  int dl=g_dlclose; pre(); assert(g_connects==1 && g_dlclose==dl+1 && g_exempt==0);
  AsbObserverFrame f=take(); assert(f.kind==ASB_OBSERVER_EVENT_SPAWN && std::string(f.package)=="com.example.app");
  assert(f.flags==(ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH) && asb_observer_frame_valid(f));
  char extra; assert(recv(g_peer,&extra,1,0)==0); close(g_peer); g_peer=-1; // closed in pre-specialize
  top=0; pre(); assert(g_connects==1); // background start: nothing to say
  // Isolated services, system uids and app-zygote children are filtered before the policy.
  top=1; uid=99001; pre(); uid=1000; pre(); uid=10123; child=1; pre(); child=0; assert(g_connects==1);
  // Ledger: every regular app start, package named, screen state taken from the governor.
  put_policy("v=2\ngen=8\nobserver=0\nhints=0\nlaunch=0\nledger=1\n");
  top=0; g_nice="com.example.sync:worker"; pre(); f=take();
  assert(f.flags==ASB_OBSERVER_FLAG_LEDGER && std::string(f.package)=="com.example.sync"); close(g_peer); g_peer=-1;
  g_nice="com.android.settings"; uid=10200; pre(); assert(g_connects==2); uid=10123; // protected name: nothing sent
  // An app zygote the provider did not flag as a child zygote (NyaZygisk on a OnePlus 15:
  // com.netflix.mediaclient_zygote as a top-app start) is not an app start: no frame, unloaded.
  { int zc=g_connects, zd=g_dlclose; top=1; child=0; g_nice="com.netflix.mediaclient_zygote"; pre();
    assert(g_connects==zc && g_dlclose==zd+1); top=0; }
  // Known limitation, kept visible: an installed package whose own name ends in "_zygote" is
  // indistinguishable by name from an app zygote and is not observed either (no field case seen;
  // a probe of se_info would add a JNI read to every start and is not proven on ColorOS).
  { int zc=g_connects; top=1; g_nice="com.example.my_zygote"; pre(); assert(g_connects==zc); top=0; }
  // dev46: the owner's compatibility exclusion covers even a package also present in the
  // allowlist, and its process suffix. No companion connection, ledger or launch frame is made.
  put_policy("v=2\ngen=81\nobserver=1\nhints=1\nlaunch=1\nledger=1\npkg=com.example.compat\nxpkg=com.example.compat\n");
  g_nice="com.example.compat"; top=1; int xc=g_connects, xd=g_dlclose; pre();
  assert(g_connects==xc && g_dlclose==xd+1);
  g_nice="com.example.compat:worker"; top=0; pre(); assert(g_connects==xc && g_dlclose==xd+2);
  // A full companion queue used to block the blocking send in preAppSpecialize forever. The
  // child alarm makes the old defect fail in two seconds instead of hanging the whole suite.
  put_policy("v=2\ngen=82\nobserver=0\nhints=0\nlaunch=1\nledger=0\n");
  g_nice="com.example.app"; top=1; g_fill_socket=true;
  pid_t full_child=fork(); assert(full_child>=0);
  if(full_child==0){ alarm(2); pre(); _exit(0); }
  int full_status=0; assert(waitpid(full_child,&full_status,0)==full_child);
  g_fill_socket=false;
  assert(WIFEXITED(full_status) && WEXITSTATUS(full_status)==0); // optional telemetry never stalls startup
  // Allowlisted process: one SPAWN, no exemptFd, socket EOF and an explicit unload request.
  // post-specialize is intentionally silent; the root companion's pidfd owns exit tracking.
  put_policy("v=2\ngen=9\nobserver=1\nhints=0\nlaunch=1\nledger=0\npkg=com.example.app\n");
  g_nice="com.example.app"; top=1; dl=g_dlclose; int ex0=g_exempt; pre();
  assert(g_exempt==ex0 && g_dlclose==dl+1);
  f=take(); assert(f.kind==ASB_OBSERVER_EVENT_SPAWN && (f.flags&ASB_OBSERVER_FLAG_LAUNCH) && (f.flags&ASB_OBSERVER_FLAG_OBSERVE));
  assert(std::string(f.package)=="com.example.app" && asb_observer_frame_valid(f));
  g_abi->postAppSpecialize(g_abi->impl,&args); assert(recv(g_peer,&extra,1,0)==0); close(g_peer); g_peer=-1;
  // Observer only (no ledger, no cold-start lift): exactly the same one-shot/unload lifecycle.
  put_policy("v=2\ngen=10\nobserver=1\nhints=0\nlaunch=0\nledger=0\npkg=com.example.app\n");
  top=0; dl=g_dlclose; pre(); assert(g_dlclose==dl+1);
  f=take(); assert(f.kind==ASB_OBSERVER_EVENT_SPAWN && f.flags==ASB_OBSERVER_FLAG_OBSERVE && asb_observer_frame_valid(f));
  g_abi->postAppSpecialize(g_abi->impl,&args); assert(recv(g_peer,&extra,1,0)==0);
  close(g_peer); g_peer=-1; top=1;
  put_policy("v=2\ngen=9\nobserver=1\nhints=0\nlaunch=1\nledger=0\npkg=com.example.app\n");
  // fix287: the root manager's unmount flag (KernelSU sets it for every app without root) is
  // counted in the one-shot record and never stops an allowlisted app from being observed.
  g_flags=zygisk::PROCESS_ON_DENYLIST; dl=g_dlclose; pre();
  assert(g_exempt==ex0 && g_dlclose==dl+1);
  f=take(); assert((f.flags&ASB_OBSERVER_FLAG_DENYLIST) && (f.flags&ASB_OBSERVER_FLAG_LAUNCH) && asb_observer_frame_valid(f));
  g_abi->postAppSpecialize(g_abi->impl,&args); assert(recv(g_peer,&extra,1,0)==0);
  close(g_peer); g_peer=-1; g_flags=0;
  // A protected name still starts with the plain, package-free launch record.
  g_nice="com.android.settings"; pre(); f=take(); assert(f.package[0]==0 && asb_observer_frame_valid(f)); close(g_peer); g_peer=-1;
  g_nice="com.example.app";
  // A malformed policy observes nothing.
  put_policy("v=2\nlaunch=1\ncap=1\n"); int c0=g_connects; pre(); assert(g_connects==c0);
  // Companion: a published screen-off state vetoes locally without a datagram and without
  // consuming the one-second launch budget. The next screen-on start must reach the governor;
  // only the following start inside that second is throttled. The ledger still keeps both sides.
  put_policy("v=2\ngen=11\nobserver=1\nhints=0\nlaunch=1\nledger=1\npkg=com.example.app\nxpkg=com.example.compat\n");
  { std::ofstream st(ASB_GOVERNOR_STATE); st<<"state=IDLE\nprofile=battery\nscreen=0\n"; }
  int gfd=socket(AF_UNIX,SOCK_DGRAM|SOCK_CLOEXEC,0); sockaddr_un ga{}; ga.sun_family=AF_UNIX;
  snprintf(ga.sun_path,sizeof(ga.sun_path),"%s",ASB_GOVERNOR_SOCKET); unlink(ga.sun_path);
  assert(bind(gfd,reinterpret_cast<sockaddr*>(&ga),sizeof(ga))==0);
  AsbObserverFrame l=make_frame(ASB_OBSERVER_EVENT_SPAWN,ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH|ASB_OBSERVER_FLAG_LEDGER,"com.example.sync");
  companion_send(l);
  timeval no_ipc_tv{0,100000}; setsockopt(gfd,SOL_SOCKET,SO_RCVTIMEO,&no_ipc_tv,sizeof(no_ipc_tv));
  char no_ipc[64]{}; sockaddr_un no_ipc_src{}; socklen_t no_ipc_len=sizeof(no_ipc_src);
  assert(recvfrom(gfd,no_ipc,sizeof(no_ipc),0,reinterpret_cast<sockaddr*>(&no_ipc_src),&no_ipc_len)<0 &&
         (errno==EAGAIN || errno==EWOULDBLOCK)); // any datagram here is a regression
  { std::ofstream st(ASB_GOVERNOR_STATE); st<<"state=ACTIVE\nprofile=battery\nscreen=1\n"; }
  std::thread gt(governor,gfd,1);
  companion_send(l); gt.join();
  assert(gov_cmds.size()==1 && gov_cmds[0]=="zygisk-launch");
  l=make_frame(ASB_OBSERVER_EVENT_SPAWN,ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH|ASB_OBSERVER_FLAG_LEDGER,"com.example.sync");
  companion_send(l); // inside one second after the real screen-on launch: throttled locally
  AsbObserverFrame spoof=l; spoof.pid=1234567; companion_send(spoof); // peer/PID mismatch
  AsbObserverFrame g=make_frame(ASB_OBSERVER_EVENT_SPAWN,ASB_OBSERVER_FLAG_LEDGER,"com.example.sync"); companion_send(g);
  // Companion-side enforcement closes the rolling-update and forged-frame paths as well: no
  // pidfd, ledger row, launch-class lookup, governor datagram or legacy PROCESS_START record.
  companion_send(make_frame(ASB_OBSERVER_EVENT_SPAWN,ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH|ASB_OBSERVER_FLAG_LEDGER|ASB_OBSERVER_FLAG_OBSERVE,"com.example.compat"));
  companion_send(make_frame(ASB_OBSERVER_EVENT_PROCESS_START,0,"com.example.compat"));
  assert(gov_cmds.size()==1);
  std::string s=state();
  assert(s.find("Z\texcluded_spawns\t2\n")!=std::string::npos);
  assert(s.find("com.example.compat")==std::string::npos);
  assert(s.find("Z\tlaunch_accepted\t1\n")!=std::string::npos);
  assert(s.find("Z\tlaunch_vetoed\t1\n")!=std::string::npos);
  assert(s.find("Z\tlaunch_screen_off\t1\n")!=std::string::npos);
  assert(s.find("Z\tlaunch_throttled\t1\n")!=std::string::npos);
  assert(s.find("L\tcom.example.sync\t1\t3\t3\t1\n")!=std::string::npos);
  assert(s.find("Z\tevents_dropped_invalid\t1\n")!=std::string::npos);
  assert(s.find("Z\tpolicy_generation_seen\t11\n")!=std::string::npos);
  close(gfd);
  // fix277: an observed process's RSS is read once per TTL, not on every state rewrite.
  put_policy("v=2\ngen=12\nobserver=1\nhints=0\nlaunch=0\nledger=1\npkg=com.example.app\n");
  { int sv[2]; assert(!socketpair(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0,sv)); std::thread t(zygisk_companion_entry,sv[1]);
    AsbObserverFrame st=make_frame(ASB_OBSERVER_EVENT_PROCESS_START,0,"com.example.app"); assert(write_all(sv[0],&st,sizeof(st)));
    for(int i=0;i<5;i++){ AsbObserverFrame lf=make_frame(ASB_OBSERVER_EVENT_SPAWN,ASB_OBSERVER_FLAG_LEDGER,"com.example.mail"); assert(write_all(sv[0],&lf,sizeof(lf))); }
    for(int i=0;i<200 && state().find("L\tcom.example.mail\t0\t5\t")==std::string::npos;i++) std::this_thread::sleep_for(std::chrono::milliseconds(5));
    s=state(); assert(s.find("\nP\t")!=std::string::npos); assert(s.find("Z\trss_reads\t1\n")!=std::string::npos);
    close(sv[0]); t.join(); }
  // fix286: launch classes. A slow app's cold start asks for "zygisk-launch-long", a fast one's
  // for "zygisk-launch-short", anything else for the plain opcode - never a package. A governor
  // that does not answer a class opcode gets the plain one. A broken classes file = all normal.
  put_policy("v=2\ngen=13\nobserver=0\nhints=0\nlaunch=1\nledger=0\n");
  { std::ofstream c(ASB_ZYGISK_CLASSES_ABS); c<<"v=1\nslow=com.example.heavy\nfast=com.example.light\n"; }
  { std::ofstream st(ASB_GOVERNOR_STATE); st<<"state=ACTIVE\nprofile=battery\nscreen=1\n"; }
  gov_cmds.clear();
  gfd=socket(AF_UNIX,SOCK_DGRAM|SOCK_CLOEXEC,0); unlink(ga.sun_path);
  assert(bind(gfd,reinterpret_cast<sockaddr*>(&ga),sizeof(ga))==0);
  std::thread ct(governor,gfd,3);
  const uint32_t lf=ASB_OBSERVER_FLAG_TOP_APP|ASB_OBSERVER_FLAG_LAUNCH;
  std::this_thread::sleep_for(std::chrono::milliseconds(1050)); // outside the previous launch's 1 s gap
  companion_send(make_frame(ASB_OBSERVER_EVENT_SPAWN,lf,"com.example.heavy"));
  std::this_thread::sleep_for(std::chrono::milliseconds(1050));
  companion_send(make_frame(ASB_OBSERVER_EVENT_SPAWN,lf,"com.example.light"));
  std::this_thread::sleep_for(std::chrono::milliseconds(1050));
  companion_send(make_frame(ASB_OBSERVER_EVENT_SPAWN,lf,"com.example.plain"));
  ct.join();
  assert(gov_cmds.size()==3 && gov_cmds[0]=="zygisk-launch-long" && gov_cmds[1]=="zygisk-launch-short" && gov_cmds[2]=="zygisk-launch");
  s=state();
  assert(s.find("Z\tlaunch_long\t1\n")!=std::string::npos && s.find("Z\tlaunch_short\t1\n")!=std::string::npos);
  assert(s.find("Z\tclasses_loaded\t1\n")!=std::string::npos && s.find("Z\tclasses_slow\t1\n")!=std::string::npos);
  assert(s.find("Z\tclasses_reads\t1\n")!=std::string::npos); // re-read only when the file changes
  assert(s.find("com.example.plain")==std::string::npos && s.find("com.example.heavy")==std::string::npos); // not stored
  close(gfd);
  // An older governor ignores the class opcode: one 100 ms timeout, then the plain request.
  gov_cmds.clear();
  gfd=socket(AF_UNIX,SOCK_DGRAM|SOCK_CLOEXEC,0); unlink(ga.sun_path);
  assert(bind(gfd,reinterpret_cast<sockaddr*>(&ga),sizeof(ga))==0);
  std::thread ot([&]{ for(int i=0;i<2;i++){ char b[64]{}; sockaddr_un src{}; socklen_t l=sizeof(src);
    timeval tv{2,0}; setsockopt(gfd,SOL_SOCKET,SO_RCVTIMEO,&tv,sizeof(tv));
    ssize_t r=recvfrom(gfd,b,sizeof(b)-1,0,reinterpret_cast<sockaddr*>(&src),&l); if(r<=0) return; gov_cmds.push_back(b);
    if (std::strcmp(b,"zygisk-launch")==0) sendto(gfd,"ok",2,0,reinterpret_cast<sockaddr*>(&src),l);} });
  std::this_thread::sleep_for(std::chrono::milliseconds(1050));
  companion_send(make_frame(ASB_OBSERVER_EVENT_SPAWN,lf,"com.example.heavy"));
  ot.join();
  assert(gov_cmds.size()==2 && gov_cmds[0]=="zygisk-launch-long" && gov_cmds[1]=="zygisk-launch");
  s=state(); assert(s.find("Z\tlaunch_class_fallback\t1\n")!=std::string::npos);
  close(gfd);
  { std::ofstream c(ASB_ZYGISK_CLASSES_ABS); c<<"v=1\nslow=com.android.systemui\n"; }
  gov_cmds.clear();
  gfd=socket(AF_UNIX,SOCK_DGRAM|SOCK_CLOEXEC,0); unlink(ga.sun_path);
  assert(bind(gfd,reinterpret_cast<sockaddr*>(&ga),sizeof(ga))==0);
  std::thread bt(governor,gfd,1);
  std::this_thread::sleep_for(std::chrono::milliseconds(1050));
  companion_send(make_frame(ASB_OBSERVER_EVENT_SPAWN,lf,"com.example.heavy"));
  bt.join(); assert(gov_cmds.size()==1 && gov_cmds[0]=="zygisk-launch");
  s=state(); assert(s.find("Z\tclasses_loaded\t0\n")!=std::string::npos);
  // The denylist record is counted, not acted on.
  companion_send(make_frame(ASB_OBSERVER_EVENT_SPAWN,ASB_OBSERVER_FLAG_LEDGER|ASB_OBSERVER_FLAG_DENYLIST,"com.example.bank"));
  s=state(); assert(s.find("Z\tdenylist_spawns\t1\n")!=std::string::npos);
  close(gfd); unlink(ASB_ZYGISK_CLASSES_ABS);
  // fix286: with the screen off (as the governor published it) a lifecycle refresh is not
  // sent - the governor would only veto it after waking up; with the screen on it is.
  put_policy("v=2\ngen=14\nobserver=1\nhints=1\nlaunch=0\nledger=0\npkg=com.example.hint\n");
  { std::ofstream st(ASB_GOVERNOR_STATE); st<<"state=IDLE\nprofile=battery\nscreen=0\n"; }
  gov_cmds.clear();
  gfd=socket(AF_UNIX,SOCK_DGRAM|SOCK_CLOEXEC,0); unlink(ga.sun_path);
  assert(bind(gfd,reinterpret_cast<sockaddr*>(&ga),sizeof(ga))==0);
  companion_send(make_frame(ASB_OBSERVER_EVENT_PROCESS_START,0,"com.example.hint"));
  s=state(); assert(s.find("Z\thints_screen_off\t2\n")!=std::string::npos); // start and exit
  { std::ofstream st(ASB_GOVERNOR_STATE); st<<"state=ACTIVE\nprofile=battery\nscreen=1\n"; }
  std::thread ht(governor,gfd,1);
  std::this_thread::sleep_for(std::chrono::milliseconds(1050));
  companion_send(make_frame(ASB_OBSERVER_EVENT_PROCESS_START,0,"com.example.hint"));
  ht.join(); assert(gov_cmds.size()==1 && gov_cmds[0]=="zygisk-refresh");
  s=state(); assert(s.find("Z\thints_screen_off\t2\n")!=std::string::npos);
  close(gfd);
  // fix339: exit tracking without the app's help. An app whose socket is gone right after SPAWN
  // is still recorded, watched through a process fd, and its exit is counted once it dies. An
  // app that kept its socket is confirmed by its START and its exit is still counted once, not
  // twice (socket EOF and process fd). A rate-limited start opens no watch.
  put_policy("v=2\ngen=15\nobserver=1\nhints=0\nlaunch=0\nledger=1\npkg=com.example.watch\npkg=com.example.keep\n");
  g_comp_path=std::string(ASB_ZYGISK_RUN_DIR)+"/comp.sock"; unlink(g_comp_path.c_str());
  int lfd=socket(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0); sockaddr_un la{}; la.sun_family=AF_UNIX;
  snprintf(la.sun_path,sizeof(la.sun_path),"%s",g_comp_path.c_str());
  assert(bind(lfd,reinterpret_cast<sockaddr*>(&la),sizeof(la))==0 && listen(lfd,4)==0);
  s=state(); const long ev0=zval(s,"events_total"), ret0=zval(s,"observe_retained"), dup0=zval(s,"events_dropped_duplicate"), peer0=zval(s,"exits_peer");
  const long policy_reads0=zval(s,"policy_reads"), policy_hits0=zval(s,"policy_cache_hits");
  assert(policy_reads0>=1 && policy_hits0>=0);
  assert(zval(s,"observe_pidfd")==0 && zval(s,"observe_watching")==0 && zval(s,"exits_pidfd")==0);
  App a=start_app("com.example.watch",false);
  { int c=accept(lfd,nullptr,nullptr); assert(c>=0); std::thread t(zygisk_companion_entry,c); t.join(); }
  s=state(); assert(has_proc(s,a.pid) && zval(s,"observe_requested")==1 && zval(s,"observe_pidfd")==1);
  assert(zval(s,"observe_watching")==1 && zval(s,"observe_retained")==ret0 && zval(s,"events_total")==ev0+1 && zval(s,"exits_peer")==peer0);
  stop_app(a);
  assert(wait_state([](const std::string &x){ return zval(x,"exits_pidfd")==1 && zval(x,"observe_watching")==0; }));
  s=state(); assert(!has_proc(s,a.pid) && zval(s,"events_total")==ev0+2);
  g_frozen_ms=hot_boottime_ms(); // b, c, d and e start within one companion second
  App b=start_app("com.example.keep",true);
  int bc=accept(lfd,nullptr,nullptr); assert(bc>=0); std::thread bt2(zygisk_companion_entry,bc);
  assert(wait_state([](const std::string &x){ return zval(x,"observe_pidfd")==2; }));
  for(int i=0;i<400 && zval(state(),"observe_retained")!=ret0+1;i++) std::this_thread::sleep_for(std::chrono::milliseconds(5));
  s=state(); assert(has_proc(s,b.pid) && zval(s,"observe_retained")==ret0+1 && zval(s,"events_total")==ev0+3);
  // V66 dev16: two sibling processes inside one second of b are watched; a fourth start is
  // rate-limited and opens no watch.
  const long rl0=zval(s,"events_dropped_rate_limit");
  App c=start_app("com.example.keep",false);
  { int cc=accept(lfd,nullptr,nullptr); assert(cc>=0); std::thread t(zygisk_companion_entry,cc); t.join(); }
  s=state(); assert(has_proc(s,c.pid) && zval(s,"observe_requested")==3 && zval(s,"observe_watching")==2);
  App d=start_app("com.example.keep",false);
  { int cc=accept(lfd,nullptr,nullptr); assert(cc>=0); std::thread t(zygisk_companion_entry,cc); t.join(); }
  s=state(); assert(has_proc(s,d.pid) && zval(s,"observe_requested")==4 && zval(s,"observe_watching")==3);
  App e=start_app("com.example.keep",false);
  { int cc=accept(lfd,nullptr,nullptr); assert(cc>=0); std::thread t(zygisk_companion_entry,cc); t.join(); }
  s=state(); assert(!has_proc(s,e.pid) && zval(s,"observe_requested")==5 && zval(s,"observe_watching")==3 && zval(s,"events_dropped_rate_limit")==rl0+1);
  g_frozen_ms=-1;
  stop_app(e); stop_app(d); stop_app(c);
  stop_app(b); bt2.join();
  assert(wait_state([](const std::string &x){ return zval(x,"observe_watching")==0; }));
  s=state(); assert(!has_proc(s,b.pid) && zval(s,"events_total")==ev0+8 && zval(s,"events_dropped_duplicate")==dup0);
  assert(zval(s,"exits_pidfd")+zval(s,"exits_peer")-peer0==4 && zval(s,"observe_untracked")==0);
  close(lfd); unlink(g_comp_path.c_str());
  // The long-lived companion parsed one unchanged inode once, not once per frame/exit.
  // Lookups besides that read: four SPAWNs, b's START and close, and two to four exit passes (exits
  // that come together share one). V67-test6: the close after a one-shot SPAWN is no longer one
  // (it was: 13 or 14 lookups).
  assert(zval(s,"policy_reads")==policy_reads0+1);
  { const long hits=zval(s,"policy_cache_hits")-policy_hits0; assert(hits>=8 && hits<=11); }
  // No policy: the companion ignores late one-shot frames instead of acting on stale state.
  unlink(ASB_ZYGISK_POLICY_ABS); companion_send(g); s=state();
  assert(s.find("Z\tevents_policy_absent\t1\n")!=std::string::npos);
  std::cout<<"hot path ok\n";
  return 0;
}
CPP
  g++ -std=c++17 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -Wno-missing-field-initializers -pthread \
    -I"$T/inc" -I"$ROOT/src/zygisk" -DASB_ABI_TAG='"arm64-v8a"' \
    -DASB_ZYGISK_POLICY_ABS="\"$T/policy\"" -DASB_ZYGISK_RUN_DIR="\"$T/run\"" -DASB_ZYGISK_CLASSES_ABS="\"$T/classes\"" \
    -DASB_GOVERNOR_STATE="\"$T/gov/state\"" -DASB_GOVERNOR_SOCKET="\"$T/gov/ctl.sock\"" \
    -DASB_GOVERNOR_CLIENT_DIR="\"$T/gov\"" "$T/hot.cpp" -o "$T/hot" 2>"$T/cc.log" || { cat "$T/cc.log" >&2; fail 'host harness build'; }
  out="$("$T/hot")" || fail "runtime: $out"
  printf '%s\n' "$out" | grep -x 'hot path ok' >/dev/null || fail "$out"
  if grep -q 'api_->exemptFd\|socket_ = sock\|package_ = base' "$ROOT/src/zygisk/asb_observer.cpp"; then
    fail 'app-side retained socket state returned'
  fi
  ns="$(printf '%s\n' "$out" | sed -n 's/^dormant_ns=//p')"
  echo "PASS observer hot path: dormant ${ns} ns/fork on this host, uid/child prefilter, owner exclusions before companion IPC, full-socket nonblocking spawn, cold start with class lookup, unmount flag counted and never silencing the allowlist, ledger, allowlisted/observer-only one-shot SPAWN with socket close and DLCLOSE and no exemptFd, legacy START compatibility, companion exit by process fd or legacy socket counted once, companion launch/class opcodes/old-governor fallback/screen-off launch veto without IPC or budget use/screen-off refresh skipped/throttle/spoof/ledger/no-policy"
)

t_zygisk_allowlist_runtime() (
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer allowlist: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/mod/config" "$T/state"
  printf 'zygisk_enabled=0\nzygisk_mode=observer\n' > "$T/mod/config/governor.conf"
  run() { ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_DIR="$T/state" sh "$ROOT/runtime/asb_zygisk.sh" "$@"; }
  run list | grep . >/dev/null && fail 'default allowlist is not empty'
  run set-packages com.example.app org.example.game:remote >/dev/null 2>&1 && fail 'process suffix was accepted'
  run set-packages com.android.systemui >/dev/null 2>&1 && fail 'SystemUI was accepted'
  run set-packages com.topjohnwu.magisk >/dev/null 2>&1 && fail 'root manager was accepted'
  run set-packages "com.example.app;touch${IFS}/tmp/pwn" >/dev/null 2>&1 && fail 'shell metacharacters were accepted'
  run set-packages com.example.app com.example.app >/dev/null 2>&1 && fail 'duplicate was accepted'
  run set-packages com.example.app org.example.game || fail 'valid packages rejected'
  [ "$(run list | wc -l)" = 2 ] || fail 'valid allowlist was not saved'
  run enable || fail 'explicit enable failed'
  grep -qx 'zygisk_enabled=1' "$T/mod/config/governor.conf" || fail 'enable did not update config'
  run safe-mode on || fail 'safe mode on failed'
  [ -f "$T/state/disable" ] && grep -qx 'zygisk_enabled=0' "$T/mod/config/governor.conf" || fail 'safe mode did not disable new injection'
  run enable >/dev/null 2>&1 && fail 'safe mode was bypassed by enable'
  run safe-mode off || fail 'safe mode off failed'
  grep -qx 'zygisk_enabled=0' "$T/mod/config/governor.conf" || fail 'clearing safe mode silently enabled observer'
  run enable || fail 'explicit re-enable failed'
  args=''; i=0; while [ $i -lt 65 ]; do args="$args com.example.p$i"; i=$((i+1)); done
  # shellcheck disable=SC2086
  run set-packages $args >/dev/null 2>&1 && fail '65-package list exceeded the bound'
  [ "$(run list | wc -l)" = 2 ] || fail 'rejected list damaged the previous allowlist'
  echo 'PASS observer allowlist: empty default, native-equivalent validation, protected names, bounds and explicit safe mode'
)

t_zygisk_auto_setup_runtime() (
  # fix284: one-tap automation is bounded to observation, the existing evidence guard and ART.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer automatic setup: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/mod/config" "$T/mod/runtime" "$T/mod/zygisk" "$T/state/zygisk_observer" "$T/run" "$T/bin"
  cp "$ROOT/config/governor.conf" "$ROOT/config/governor.conf.shipped" "$T/mod/config/"
  cp "$ROOT/runtime/asb_config_safe.sh" "$ROOT/runtime/asb_zygisk_guard.sh" "$ROOT/runtime/asb_zygisk_aot.sh" "$T/mod/runtime/"
  printf 'com.example.manual\norg.example.keep\n' > "$T/state/zygisk_observer/packages.list"
  : > "$T/packages"
  i=0; while [ $i -lt 70 ]; do printf 'com.example.p%02d\n' "$i" >> "$T/packages"; i=$((i+1)); done
  printf 'com.android.systemui\ncom.topjohnwu.magisk\n' >> "$T/packages"
  cat > "$T/bin/pm" <<'SH'
#!/bin/sh
if [ "$1 $2 $3" = "list packages -3" ]; then sed 's/^/package:/' "$PKG_FILE"; fi
SH
  cat > "$T/bin/logcat" <<'SH'
#!/bin/sh
exit 0
SH
  chmod +x "$T/bin/pm" "$T/bin/logcat"
  run() { PATH="$T/bin:$PATH" PKG_FILE="$T/packages" ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_DIR="$T/state/zygisk_observer" ASB_ZYGISK_RUN_DIR="$T/run" sh "$ROOT/runtime/asb_zygisk.sh" "$@"; }
  run safe-mode on
  run auto-enable > "$T/safe.out" 2>/dev/null && fail 'automatic setup cleared or bypassed Safe mode'
  grep -qx 'result=safe_mode' "$T/safe.out" || fail 'Safe mode refusal not explicit'
  [ ! -e "$T/state/zygisk_guard" ] && [ ! -e "$T/state/zygisk_aot" ] || fail 'Safe-mode refusal enabled features'
  run safe-mode off
  printf 'b test\ncom.example.p69 900 0\ncom.example.p05 800 0\n' > "$T/state/zygisk_aot_count"
  run auto-enable > "$T/enable.out" || fail "automatic enable failed: $(cat "$T/enable.out")"
  grep -qx 'result=enabled' "$T/enable.out" && grep -qx 'packages=64' "$T/enable.out" || fail "wrong enable result: $(cat "$T/enable.out")"
  [ "$(run list | wc -l)" = 64 ] || fail 'automatic list exceeded or missed the 64-package bound'
  run list | grep -x 'com.example.p69' >/dev/null || fail 'usage history did not prioritise frequently opened apps'
  run list | grep -x 'com.example.p05' >/dev/null || fail 'second usage-ranked app missing'
  run list | grep -E 'com\.android\.systemui|com\.topjohnwu\.magisk' >/dev/null && fail 'protected/system package entered automatic list'
  grep -qx 'zygisk_enabled=1' "$T/mod/config/governor.conf" && grep -qx 'zygisk_ledger=1' "$T/mod/config/governor.conf" || fail 'Observe did not enable observer + ledger'
  grep -qx 'zygisk_hints=0' "$T/mod/config/governor.conf" && grep -qx 'zygisk_launch=0' "$T/mod/config/governor.conf" || fail 'Observe enabled launch policy'
  [ ! -e "$T/state/zygisk_guard" ] && [ ! -e "$T/state/zygisk_aot" ] || fail 'Observe enabled AppOps guard or ART'
  grep -qx 'mode=observe' "$T/state/zygisk_observer/auto" || fail 'Observe marker absent'
  grep -qx 'observer=1' "$T/mod/zygisk/policy" && grep -qx 'ledger=1' "$T/mod/zygisk/policy" || fail 'automatic policy incomplete'
  run status | grep -x 'automatic=on' >/dev/null && run status | grep -x 'automatic_profile=observe' >/dev/null || fail 'status does not expose automatic ownership/profile'
  # Unchanged refresh does not advance policy generation or rewrite the policy.
  before="$(sha256sum "$T/mod/zygisk/policy")"; sleep 1
  run auto-refresh > "$T/refresh.out"
  after="$(sha256sum "$T/mod/zygisk/policy")"; [ "$before" = "$after" ] || fail 'unchanged automatic refresh rewrote policy'
  # A newly installed, frequently opened app joins without a new worker; a package-manager
  # outage keeps the last good list instead of proving that no apps exist.
  printf 'com.example.new 1000 0\n' >> "$T/state/zygisk_aot_count"
  printf 'com.example.new\n' >> "$T/packages"
  run auto-refresh >/dev/null; run list | grep -x 'com.example.new' >/dev/null || fail 'new user app not added on refresh'
  : > "$T/packages"; run auto-refresh >/dev/null
  run list | grep -x 'com.example.new' >/dev/null || fail 'empty Package Manager response erased the last good list'
  run auto-enable launch > "$T/launch.out" || fail 'Launch profile failed'
  grep -qx 'zygisk_launch=1' "$T/mod/config/governor.conf" && grep -qx 'zygisk_hints=0' "$T/mod/config/governor.conf" || fail "Launch profile has wrong observer switches: $(cat "$T/launch.out") $(cat "$T/state/zygisk_observer/auto") $(grep '^zygisk_' "$T/mod/config/governor.conf" | tr '\n' ' ')"
  [ ! -e "$T/state/zygisk_guard" ] && [ ! -e "$T/state/zygisk_aot" ] || fail 'Launch enabled AppOps guard or ART'
  run auto-enable battery >/dev/null || fail 'Battery profile failed'
  grep -qx wakers "$T/state/zygisk_guard" || fail 'Battery did not enable evidence guard'
  [ ! -e "$T/state/zygisk_aot" ] || fail 'Battery implicitly enabled ART'
  grep -qx 'zygisk_launch=0' "$T/mod/config/governor.conf" || fail 'Battery left launch assist enabled'
  run auto-enable auto > "$T/auto.out" || fail 'Auto profile failed'
  for kv in zygisk_enabled=1 zygisk_hints=1 zygisk_launch=1 zygisk_ledger=1; do grep -qx "$kv" "$T/mod/config/governor.conf" || fail "Auto has wrong switch set: $kv"; done
  grep -qx wakers "$T/state/zygisk_guard" && grep -qx 'mode=auto' "$T/state/zygisk_observer/auto" || fail 'Auto did not retain evidence guard and marker'
  [ ! -e "$T/state/zygisk_aot" ] || fail 'Auto implicitly enabled ART'
  run status | grep -x 'automatic_profile=auto' >/dev/null || fail 'Auto profile absent from status'
  run auto-enable observe >/dev/null || fail 'switch back to Observe failed'
  [ ! -e "$T/state/zygisk_guard" ] && [ ! -e "$T/state/zygisk_aot" ] || fail 'Observe retained automatic guard/ART'
  run auto-disable > "$T/disable.out" || fail 'automatic disable failed'
  grep -qx 'result=disabled' "$T/disable.out" || fail 'disable result missing'
  printf 'com.example.manual\norg.example.keep\n' > "$T/want"
  cmp -s "$T/want" "$T/state/zygisk_observer/packages.list" || fail 'previous manual list was not restored exactly'
  for k in zygisk_enabled zygisk_hints zygisk_launch zygisk_ledger; do grep -qx "$k=0" "$T/mod/config/governor.conf" || fail "$k left enabled after auto disable"; done
  [ ! -e "$T/state/zygisk_guard" ] && [ ! -e "$T/state/zygisk_aot" ] && [ ! -e "$T/state/zygisk_observer/auto" ] || fail 'automatic flags survived disable'
  [ ! -e "$T/mod/zygisk/policy" ] || fail 'automatic disable left an active policy'
  grep -q 'zygisk_observer/auto' "$ROOT/service.sh" && grep -q 'auto-refresh' "$ROOT/service.sh" || fail 'existing service refresh hook missing'
  grep -q 'zygisk_observer/packages.before_auto' "$ROOT/uninstall.sh" || fail 'uninstall cleanup missing'
  ! grep -qE 'auto.*(appops|RUN_ANY_IN_BACKGROUND)|appops.*auto' "$ROOT/runtime/asb_zygisk.sh" || fail 'automatic package selection became an AppOps writer'
  sed -i 's/^zygisk_enabled=.*/zygisk_enabled=1/; s/^zygisk_hints=.*/zygisk_hints=1/; s/^zygisk_launch=.*/zygisk_launch=0/; s/^zygisk_ledger=.*/zygisk_ledger=0/' "$T/mod/config/governor.conf"
  printf 'loops\n' > "$T/state/zygisk_guard"; : > "$T/state/zygisk_aot"
  run auto-enable launch >/dev/null || fail 'automatic enable over manual state failed'
  run auto-disable >/dev/null || fail 'restore over manual state failed'
  for kv in zygisk_enabled=1 zygisk_hints=1 zygisk_launch=0 zygisk_ledger=0; do grep -qx "$kv" "$T/mod/config/governor.conf" || fail "previous config not restored: $kv"; done
  grep -qx loops "$T/state/zygisk_guard" && [ -f "$T/state/zygisk_aot" ] || fail 'previous manual guard/ART state not restored'
  echo 'PASS observer automatic setup: compatible Observe/Launch/Battery plus unified Auto, no implicit ART, 64 bound, safe-mode refusal, unchanged refresh and exact pre-automatic state restore'
)

t_zygisk_policy_sync_runtime() (
  # fix272: runtime/asb_zygisk.sh is the only writer of the zygote-side policy. Every switch
  # change rewrites it atomically; disable, safe mode or nothing selected removes it (absent =
  # dormant module); and what the shell writes is exactly what the native parser accepts.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer policy sync: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/mod/config" "$T/mod/zygisk" "$T/state"
  printf 'zygisk_enabled=0\nzygisk_mode=observer\nzygisk_hints=0\nzygisk_launch=0\nzygisk_ledger=0\n' > "$T/mod/config/governor.conf"
  run() { ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_DIR="$T/state" ASB_ZYGISK_AOT_EXCLUDE="$T/state/zygisk_aot_exclude" sh "$ROOT/runtime/asb_zygisk.sh" "$@"; }
  P="$T/mod/zygisk/policy"
  run sync | grep -x 'policy=absent' >/dev/null || fail 'disabled master wrote a policy'
  [ ! -e "$P" ] || fail 'policy exists while disabled'
  run enable
  [ ! -e "$P" ] || fail 'enabled with nothing selected still wrote a policy'
  sed -i 's/^zygisk_launch=0/zygisk_launch=1/' "$T/mod/config/governor.conf"
  run sync | grep '^policy=written .*launch=1 ledger=0' >/dev/null || fail 'cold-start policy not written'
  grep -qx 'v=2' "$P" && grep -qx 'launch=1' "$P" && grep -qx 'observer=0' "$P" || fail "policy content: $(cat "$P")"
  [ "$(stat -c %a "$P")" = 600 ] || fail "policy is not root-only: $(stat -c %a "$P")"
  ! grep -q '^pkg=' "$P" || fail 'launch-only policy names packages'
  _policy_before="$(stat -c '%i:%Y:%s' "$P")"
  _gen_before="$(sed -n 's/^gen=//p' "$P")"
  sleep 1
  run sync | grep "^policy=unchanged gen=$_gen_before " >/dev/null || fail 'unchanged sync rewrote policy generation'
  [ "$(stat -c '%i:%Y:%s' "$P")" = "$_policy_before" ] || fail 'unchanged sync replaced the policy inode/mtime'
  find "$T" -name 'policy.payload.*.tmp' -print | grep . >/dev/null && fail 'policy payload temporary file survived sync'
  run set-packages com.example.app org.example.game
  grep -qx 'pkg=com.example.app' "$P" && grep -qx 'pkg=org.example.game' "$P" && grep -qx 'observer=1' "$P" \
    || fail 'allowlist change did not reach the policy'
  sed -i 's/^zygisk_ledger=0/zygisk_ledger=1/' "$T/mod/config/governor.conf"
  printf 'com.example.compat\n' > "$T/state/zygisk_aot_exclude"; run sync >/dev/null
  grep -qx 'ledger=1' "$P" && grep -qx 'xpkg=com.example.compat' "$P" || fail 'ledger or owner exclusion did not reach the policy'
  run set-packages com.android.shellx >/dev/null 2>&1 && fail 'a name the native module denies was accepted'
  if command -v g++ >/dev/null 2>&1; then
    cat > "$T/parse.cpp" <<'CPP'
#include "asb_observer_protocol.h"
#include <fstream>
#include <iostream>
int main(int, char **argv) {
  std::ifstream f(argv[1]); std::string s((std::istreambuf_iterator<char>(f)), {});
  AsbObserverPolicy p; if (!asb_observer_policy_parse(s.data(), s.size(), p) || !p.active()) return 1;
  if (!p.excluded("com.example.compat") || p.selected("com.example.compat")) return 2;
  std::cout << p.observer << p.launch << p.ledger << ' ' << p.packages << ' ' << p.excluded_packages << "\n"; return 0;
}
CPP
    g++ -std=c++17 -Wall -Wextra -Werror -I"$ROOT/src/zygisk" "$T/parse.cpp" -o "$T/parse" || fail 'parser build'
    [ "$("$T/parse" "$P")" = '111 2 1' ] || fail "native parser rejected the shell policy: $(cat "$P")"
  fi
  run safe-mode on
  [ ! -e "$P" ] || fail 'safe mode left the policy for new processes'
  run safe-mode off
  [ ! -e "$P" ] || fail 'clearing safe mode silently re-enabled injection'
  run enable; [ -s "$P" ] || fail 're-enable did not restore the policy'
  mkdir -p "$T/mod/runtime"
  cat > "$T/mod/runtime/asb_zygisk_link.sh" <<'SH'
#!/bin/sh
printf 'v=1\nslow=com.example.partial\n' > "$ASB_ZYGISK_CLASSES"
exit 1
SH
  printf 'v=1\nslow=com.example.previous\n' > "$T/mod/zygisk/classes"
  cp "$P" "$T/policy.good"; cp "$T/mod/zygisk/classes" "$T/classes.good"
  run sync > "$T/rollback.out" 2>/dev/null && fail 'classes writer failure was masked'
  grep -qx 'policy=rolled_back reason=classes_write_failed' "$T/rollback.out" || fail "rollback result: $(cat "$T/rollback.out")"
  cmp -s "$P" "$T/policy.good" && cmp -s "$T/mod/zygisk/classes" "$T/classes.good" || fail 'policy/classes pair was not restored exactly'
  [ ! -e "$P.rollback.tmp" ] && [ ! -e "$T/mod/zygisk/classes.rollback.tmp" ] || fail 'rollback temporary files survived'
  rm -f "$T/mod/runtime/asb_zygisk_link.sh"
  run disable; [ ! -e "$P" ] || fail 'disable left the policy'
  run status | grep -x 'policy=absent' >/dev/null || fail 'status does not report the policy'
  grep -q 'asb_zygisk.sh" sync' "$ROOT/post-fs-data.sh" || fail 'boot does not regenerate the policy before zygote'
  grep -q "asb_zygisk.sh') + ' sync" "$ROOT/webroot/index.html" || fail 'WebUI switches do not regenerate the policy'
  echo 'PASS observer policy sync: atomic generation, absent when off/safe/empty, native parser agrees, boot and WebUI regenerate'
)

t_zygisk_dormant_marker_runtime() (
  # Contract C-A: with no ASB Zygisk policy and no screenshot selection, ASB's own zygisk/dormant
  # asks KriZygisk v4.1 not to load the library into apps. Every active write removes it first.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk dormant marker: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/mod/config" "$T/mod/zygisk" "$T/mod/runtime" "$T/state" "$T/other/zygisk"
  cp "$ROOT/runtime/asb_screenshot_policy.sh" "$ROOT/runtime/asb_wifi_view.sh" "$ROOT/runtime/asb_ltpo_lock.sh" "$T/mod/runtime/"
  printf 'zygisk_enabled=0\nzygisk_mode=observer\nzygisk_hints=0\nzygisk_launch=0\nzygisk_ledger=0\n' > "$T/mod/config/governor.conf"
  export ASB_SCREENSHOT_STATE_DIR="$T/shot" ASB_WIFI_VIEW_STATE_DIR="$T/wifi" ASB_SCREENSHOT_SAFE_MODE="$T/safe" ASB_SCREENSHOT_ZYGISK_DISABLE="$T/state/disable"
  run() { ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_DIR="$T/state" ASB_ZYGISK_RUN_DIR="$T/run" sh "$ROOT/runtime/asb_zygisk.sh" "$@"; }
  Z="$T/mod/zygisk"; D="$Z/dormant"
  run sync | grep -qx 'policy=absent' || fail 'default sync'
  [ -f "$D" ] && [ ! -s "$D" ] || fail 'no empty marker while nothing is selected'
  [ ! -e "$T/other/zygisk/dormant" ] || fail 'touched another module'
  run enable; [ -f "$D" ] || fail 'enable with nothing selected woke the library'
  # Removed before the active write: even a failed write leaves the library awake.
  sed -i 's/^zygisk_launch=0/zygisk_launch=1/' "$T/mod/config/governor.conf"
  mkdir "$Z/policy.tmp"
  run sync 2>/dev/null | grep -qx 'policy=write_failed' || fail 'blocked policy write was not reported'
  [ ! -e "$D" ] || fail 'marker survived an attempted activation'
  rmdir "$Z/policy.tmp"; run sync >/dev/null; [ -s "$Z/policy" ] && [ ! -e "$D" ] || fail 'active policy with marker'
  true > "$D"; run sync | grep -q '^policy=unchanged' || fail 'unchanged sync'
  [ ! -e "$D" ] || fail 'unchanged active policy kept a stale marker'
  run disable; [ ! -e "$Z/policy" ] && [ -f "$D" ] || fail 'disable did not put the library to sleep'
  run enable; run safe-mode on; [ -f "$D" ] || fail 'safe mode'
  run safe-mode off; [ -f "$D" ] || fail 'safe mode off'; run enable
  # Screenshot selection: its live file keeps the library awake although the policy is absent.
  sed -i 's/^zygisk_launch=1/zygisk_launch=0/' "$T/mod/config/governor.conf"
  run sync >/dev/null; [ -f "$D" ] || fail 'launch off'
  mkdir -p "$T/shot"; printf 'ASB_SCREENSHOT_V1\n0|org.example.one\nEND=1\n' > "$T/shot/selection.policy"
  run sync | grep -qx 'policy=absent' || fail 'screenshot sync'
  [ -s "$Z/screenshot.policy" ] && [ ! -e "$D" ] || fail 'screenshot selection left the library asleep'
  S() { MODDIR="$T/mod" ASB_SCREENSHOT_CONF="$T/mod/config/governor.conf" sh "$T/mod/runtime/asb_screenshot_policy.sh" "$@"; }
  printf 'ASB_SCREENSHOT_V1\nEND=0\n' > "$T/shot/selection.policy"; S publish >/dev/null
  [ ! -e "$Z/screenshot.policy" ] && [ -f "$D" ] || fail 'empty screenshot selection did not sleep'
  printf 'ASB_SCREENSHOT_V1\n0|org.example.one\nEND=1\n' > "$T/shot/selection.policy"; S publish >/dev/null
  [ -s "$Z/screenshot.policy" ] && [ ! -e "$D" ] || fail 'screenshot publish did not wake first'
  # The screenshot helper never sleeps the library under an active observer policy.
  sed -i 's/^zygisk_launch=0/zygisk_launch=1/' "$T/mod/config/governor.conf"; run sync >/dev/null
  printf 'ASB_SCREENSHOT_V1\nEND=0\n' > "$T/shot/selection.policy"; S publish >/dev/null
  [ -s "$Z/policy" ] && [ ! -e "$D" ] || fail 'screenshot helper slept an active policy'
  # The Wi-Fi list is a third reason to stay awake, in both directions.
  sed -i 's/^zygisk_launch=1/zygisk_launch=0/' "$T/mod/config/governor.conf"; run sync >/dev/null; [ -f "$D" ] || fail 'nothing selected again'
  mkdir -p "$T/wifi"; printf 'ASB_WIFI_VIEW_V1\n0|org.example.one\nEND=1\n' > "$T/wifi/selection.policy"
  run sync | grep -qx 'policy=absent' || fail 'Wi-Fi list sync'
  [ -s "$Z/wifi_view.policy" ] && [ ! -e "$D" ] || fail 'Wi-Fi list left the library asleep'
  S publish >/dev/null; [ ! -e "$D" ] || fail 'an empty screenshot list slept the Wi-Fi list'
  printf 'ASB_WIFI_VIEW_V1\nEND=0\n' > "$T/wifi/selection.policy"; run sync >/dev/null
  [ ! -e "$Z/wifi_view.policy" ] && [ -f "$D" ] || fail 'empty Wi-Fi list did not sleep'
  echo 'PASS zygisk dormant marker: created only with no policy and no screenshot selection, removed before every activation, own module only'
)

t_pressure_score_runtime() (
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL pressure score: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/sys/devices/system/cpu" "$T/proc" "$T/bin"
  printf '0-7\n' > "$T/sys/devices/system/cpu/online"
  printf '1.25 1 1 1/1 1\n' > "$T/proc/loadavg"
  printf 'MemTotal: 16000000 kB\nMemAvailable: 9000000 kB\nSwapTotal: 8000000 kB\nSwapFree: 7000000 kB\n' > "$T/proc/meminfo"
  printf 'cpu 100 0 100 800 0 0 0 0 0 0\n' > "$T/proc/stat"
  cat > "$T/run.sh" <<'SH'
#!/bin/sh
set -eu
ROOT="$1"; OUT="$2"
_read() { [ -r "$1" ] && cat "$1" 2>/dev/null; }
_mem() { sed -n "s/^$2:[[:space:]]*//p" "$1" 2>/dev/null | head -n 1; }
_emit() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$OUT"; }
. "$ROOT/runtime/asb_pressure.sh"
_asb_pressure_collect
SH
  chmod +x "$T/run.sh"
  : > "$T/out"; PROC="$T/proc" SYS="$T/sys" OUT="$T/out" ASB_PRESSURE_CPU_SAMPLE_S=0 "$T/run.sh" "$ROOT" "$T/out"
  grep -q $'^system_load\tcoverage_pct\t65$' "$T/out" || fail 'missing components were not excluded'
  grep -q $'^system_load\tscore\t8$' "$T/out" || fail 'load+memory weighted result'
  grep -q $'^system_load\tband\tlight$' "$T/out" || fail 'light band'
  grep -q $'^system_load\tswap_role\tsupporting signal only' "$T/out" || fail 'swap entered the score'
  : > "$T/out"; printf 'bad\n' > "$T/proc/loadavg"; : > "$T/proc/meminfo"
  PROC="$T/proc" SYS="$T/sys" OUT="$T/out" ASB_PRESSURE_CPU_SAMPLE_S=0 "$T/run.sh" "$ROOT" "$T/out"
  grep -q $'^system_load\tscore\tunknown$' "$T/out" && grep -q $'^system_load\tcoverage_pct\t0$' "$T/out" || fail 'malformed/missing data produced a score'
  # Full-component deterministic CPU delta and exposed GPU reading.
  printf '2.00 1 1 1/1 1\n' > "$T/proc/loadavg"; printf '0-1\n' > "$T/sys/devices/system/cpu/online"
  printf 'MemTotal: 1000 kB\nMemAvailable: 300 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n' > "$T/proc/meminfo"
  cat > "$T/bin/sleep" <<'SH'
#!/bin/sh
printf 'cpu 150 0 150 900 0 0 0 0 0 0\n' > "$PROC/stat"
SH
  chmod +x "$T/bin/sleep"; : > "$T/gpu"; printf '50 %%\n' > "$T/gpu"; : > "$T/out"
  PATH="$T/bin:$PATH" PROC="$T/proc" SYS="$T/sys" OUT="$T/out" ASB_PRESSURE_CPU_SAMPLE_S=0.20 ASB_PRESSURE_GPU_BUSY="$T/gpu" "$T/run.sh" "$ROOT" "$T/out"
  grep -q $'^system_load\tcoverage_pct\t100$' "$T/out" || fail 'full coverage'
  grep -q $'^system_load\tcpu_busy_pct\t50.0$' "$T/out" || fail 'CPU delta was not measured'
  grep -q $'^system_load\tgpu_busy_pct\t50.0$' "$T/out" || fail 'GPU busy was not measured'
  grep -q $'^system_load\tscore\t53$' "$T/out" && grep -q $'^system_load\tband\thigh$' "$T/out" || fail 'full formula result'
  # fix271: an idle Adreno reports "0 0" (no busy and no total time since the last read).
  # That is a measured 0 %, not a missing counter that would drop the GPU weight.
  printf '0 0\n' > "$T/gpu"; : > "$T/out"
  PATH="$T/bin:$PATH" PROC="$T/proc" SYS="$T/sys" OUT="$T/out" ASB_PRESSURE_CPU_SAMPLE_S=0.20 ASB_PRESSURE_GPU_BUSY="$T/gpu" "$T/run.sh" "$ROOT" "$T/out"
  grep -q $'^system_load\tgpu_busy_pct\t0.0$' "$T/out" || fail 'idle Adreno 0 0 was not read as 0 %'
  grep -q $'^system_load\tgpu_weight\t10$' "$T/out" || fail 'idle GPU dropped its weight'
  grep -q $'^system_load\tbasis\tloadavg and memory share$' "$T/out" || fail 'no-PSI basis label'
  grep -q $'^system_load\tpsi_cpu_weight\t0$' "$T/out" && grep -q $'^system_load\tgpu_clock_mhz\tnot exposed$' "$T/out" || fail 'absent PSI/clock invented values'
  # dev61: with PSI the score uses stall time instead of loadavg + memory share,
  # and the GPU counts busy share x clock / max clock (62 % at 160 of 900 MHz = 11 %).
  mkdir -p "$T/proc/pressure" "$T/sys/class/kgsl/kgsl-3d0/devfreq"
  printf 'some avg10=3.00 avg60=2.00 avg300=1.00 total=1\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' > "$T/proc/pressure/cpu"
  printf 'some avg10=0.50 avg60=0.10 avg300=0.00 total=1\nfull avg10=0.20 avg60=0.00 avg300=0.00 total=0\n' > "$T/proc/pressure/memory"
  printf 'some avg10=1.25 avg60=0.10 avg300=0.00 total=1\nfull avg10=0.40 avg60=0.00 avg300=0.00 total=0\n' > "$T/proc/pressure/io"
  printf '620 1000\n' > "$T/sys/class/kgsl/kgsl-3d0/gpu_busy"
  printf '160000000\n' > "$T/sys/class/kgsl/kgsl-3d0/devfreq/cur_freq"
  printf '900000000 700000000 500000000 160000000\n' > "$T/sys/class/kgsl/kgsl-3d0/devfreq/available_frequencies"
  printf 'cpu 100 0 100 800 0 0 0 0 0 0\n' > "$T/proc/stat"; : > "$T/out"
  PATH="$T/bin:$PATH" PROC="$T/proc" SYS="$T/sys" OUT="$T/out" ASB_PRESSURE_CPU_SAMPLE_S=0.20 "$T/run.sh" "$ROOT" "$T/out"
  grep -q $'^system_load\tbasis\tpressure stall information (PSI)$' "$T/out" || fail "PSI basis: $(grep basis "$T/out")"
  grep -q $'^system_load\tload_weight\t0$' "$T/out" && grep -q $'^system_load\tmemory_weight\t0$' "$T/out" || fail 'loadavg/memory share still weighted next to PSI'
  grep -q $'^system_load\tpsi_cpu_component\t6.0$' "$T/out" && grep -q $'^system_load\tpsi_cpu_weight\t30$' "$T/out" || fail 'PSI cpu component'
  grep -q $'^system_load\tpsi_memory_component\t2.5$' "$T/out" && grep -q $'^system_load\tpsi_memory_weight\t25$' "$T/out" || fail 'PSI memory component'
  grep -q $'^system_load\tpsi_io_component\t5.0$' "$T/out" && grep -q $'^system_load\tpsi_io_weight\t10$' "$T/out" || fail 'PSI io component'
  grep -q $'^system_load\tgpu_busy_pct\t62.0$' "$T/out" && grep -q $'^system_load\tgpu_clock_mhz\t160$' "$T/out" || fail 'kgsl busy/clock'
  grep -q $'^system_load\tgpu_work_pct\t11.0$' "$T/out" && grep -q $'^system_load\tgpu_component\t11.0$' "$T/out" || fail "GPU work did not replace busy share: $(grep gpu_ "$T/out")"
  grep -q $'^system_load\tcoverage_pct\t100$' "$T/out" && grep -q $'^system_load\tscore\t17$' "$T/out" && grep -q $'^system_load\tband\tlight$' "$T/out" || fail "PSI score: $(grep -E 'score|coverage' "$T/out")"
  rm -rf "$T/sys/class/kgsl"; mkdir -p "$T/sys/kernel/gpu"
  printf '62 %%\n' > "$T/sys/kernel/gpu/gpu_busy"; printf '160\n' > "$T/sys/kernel/gpu/gpu_clock"; printf '160 500 900\n' > "$T/sys/kernel/gpu/gpu_freq_table"
  printf 'cpu 100 0 100 800 0 0 0 0 0 0\n' > "$T/proc/stat"; : > "$T/out"
  PATH="$T/bin:$PATH" PROC="$T/proc" SYS="$T/sys" OUT="$T/out" ASB_PRESSURE_CPU_SAMPLE_S=0.20 "$T/run.sh" "$ROOT" "$T/out"
  grep -q $'^system_load\tgpu_clock_mhz\t160$' "$T/out" && grep -q $'^system_load\tgpu_work_pct\t11.0$' "$T/out" || fail 'MHz clock table was not read'
  printf '900\n' > "$T/gpu.clk"; printf '160 900\n' > "$T/gpu.tab"; : > "$T/out"
  printf 'cpu 100 0 100 800 0 0 0 0 0 0\n' > "$T/proc/stat"
  PATH="$T/bin:$PATH" PROC="$T/proc" SYS="$T/sys" OUT="$T/out" ASB_PRESSURE_CPU_SAMPLE_S=0.20 ASB_PRESSURE_GPU_CLK="$T/gpu.clk" ASB_PRESSURE_GPU_FREQS="$T/gpu.tab" "$T/run.sh" "$ROOT" "$T/out"
  grep -q $'^system_load\tgpu_work_pct\t62.0$' "$T/out" && grep -q $'^system_load\tgpu_component\t62.0$' "$T/out" || fail 'busy at the top clock must count in full'
  printf 'garbage\n' > "$T/proc/pressure/memory"; : > "$T/out"
  printf 'cpu 100 0 100 800 0 0 0 0 0 0\n' > "$T/proc/stat"
  PATH="$T/bin:$PATH" PROC="$T/proc" SYS="$T/sys" OUT="$T/out" ASB_PRESSURE_CPU_SAMPLE_S=0.20 "$T/run.sh" "$ROOT" "$T/out"
  grep -q $'^system_load\tbasis\tloadavg and memory share$' "$T/out" && grep -q $'^system_load\tload_weight\t35$' "$T/out" && grep -q $'^system_load\tpsi_cpu_weight\t0$' "$T/out" || fail 'partial PSI must fall back to loadavg + memory share'
  echo 'PASS pressure score: renormalized weights, insufficient/malformed coverage, CPU delta, GPU and unscored swap; dev61 PSI basis, GPU busy x clock (kgsl, MHz table, override), partial-PSI fallback'
)

t_zygisk_info_runtime() (
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer diagnostics: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/mod/runtime" "$T/mod/config" "$T/mod/zygisk" "$T/data/asb/zygisk_observer" "$T/run" "$T/proc/4242"
  cp "$ROOT/runtime/asb_zygisk.sh" "$ROOT/runtime/asb_zygisk_info.sh" "$ROOT/runtime/asb_zygisk_providers.sh" "$T/mod/runtime/"
  printf 'zygisk_enabled=1\nzygisk_mode=observer\nzygisk_hints=1\nzygisk_launch=1\nzygisk_ledger=1\n' > "$T/mod/config/governor.conf"
  printf 'com.example.app\n' > "$T/data/asb/zygisk_observer/packages.list"
  printf 'v=2\ngen=42\nobserver=1\nhints=1\nlaunch=1\nledger=1\npkg=com.example.app\n' > "$T/mod/zygisk/policy"
  python3 - "$T/proc/4242/stat" <<'PY'
import sys
fields=['S']+['0']*18+['777']
open(sys.argv[1],'w').write('4242 (fixture app) '+' '.join(fields)+'\n')
PY
  printf 'Name:\tfixture\nVmRSS:\t 2222 kB\n' > "$T/proc/4242/status"
  printf '1000.0 0.0\n' > "$T/proc/uptime"
  cat > "$T/run/state.arm64-v8a.tsv" <<'EOF'
Z	schema	2
Z	policy_generation_seen	42
Z	spawn_events	30
Z	launch_events	9
Z	launch_accepted	6
Z	launch_vetoed	2
Z	launch_unavailable	0
Z	launch_throttled	1
Z	ledger_events	21
L	com.example.sync	12	3	1	7
L	com.example.mail	2	5	0	x9
L	com.example.idle	0	4	0
L	bad;pkg	9	9	9	99
Z	updated_monotonic_ms	999000
Z	events_total	10
Z	events_dropped_total	2
Z	events_dropped_rate_limit	1
Z	events_dropped_duplicate	0
Z	events_dropped_invalid	1
Z	events_dropped_capacity	0
Z	ipc_cpu_ms	3
Z	ipc_wakeups	12
Z	policy_hints	7
Z	hints_accepted	4
Z	hints_vetoed	1
Z	hints_unavailable	1
Z	hints_throttled	3
P	4242	777	com.example.app	1234
P	4242	999	com.example.stale	9999
P	bad	777	com.example.bad	1
EOF
  : > "$T/out"
  _read() { [ -r "$1" ] && cat "$1" 2>/dev/null; }
  _emit() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$T/out"; }
  MODDIR="$T/mod"; PROC="$T/proc"; DATA="$T/data"; ASB_ZYGISK_DIR="$T/data/asb/zygisk_observer"; ASB_ZYGISK_RUN_DIR="$T/run"
  printf 'L\tcom.example.sync\t5\t0\t0\t9\nZ\tlaunch_accepted\t1\n' > "$T/run/state.armeabi-v7a.tsv"
  printf 'Z\tlaunch_long\t4\nZ\tlaunch_short\t2\nZ\tlaunch_class_fallback\t1\nZ\tclasses_loaded\t1\nZ\tclasses_slow\t5\nZ\tclasses_fast\t3\nZ\tdenylist_spawns\t6\nZ\texcluded_spawns\t4\nZ\tlaunch_long\tx\nZ\thints_screen_off\t9\nZ\tlaunch_screen_off\t1\n' >> "$T/run/state.arm64-v8a.tsv"
  printf 'Z\tlaunch_long\t1\nZ\tdenylist_spawns\t2\nZ\texcluded_spawns\t3\nZ\tlaunch_screen_off\t1\n' >> "$T/run/state.armeabi-v7a.tsv"
  mkdir -p "$T/run_old"; cp "$T/run/state.arm64-v8a.tsv" "$T/run_old/"
  printf 'Z\tobserve_requested\t5\nZ\tobserve_retained\t0\nZ\tobserve_pidfd\t4\nZ\tobserve_untracked\t1\nZ\tobserve_watching\t2\nZ\texits_pidfd\t2\nZ\texits_peer\t0\n' >> "$T/run/state.arm64-v8a.tsv"
  printf 'Z\tobserve_requested\t1\nZ\tobserve_pidfd\t1\nZ\tobserve_watching\tx\n' >> "$T/run/state.armeabi-v7a.tsv"
  . "$ROOT/runtime/asb_zygisk_info.sh"; _asb_zygisk_info
  want() { grep -Fqx "zygisk_observer	$1	$2" "$T/out" || fail "missing $1=$2: $(cat "$T/out")"; }
  want launch_long 5; want launch_short 2; want launch_class_fallback 1; want launch_classes_loaded 1
  want launch_classes 'slow 5, fast 3'; want denylist_spawns 8; want excluded_spawns 7; want hints_screen_off 9; want launch_screen_off 2
  want enabled 1; want enabled_packages 1; want loaded_processes 1; want events_total 10; want link_state connected
  want auto_mode 0
  want events_dropped_rate_limit 1; want ipc_cpu_ms 3; want ipc_wakeups 12; want memory_kb 2222
  want state_freshness current; want crash_count unknown; want anr_count unknown; want policy_hints 7
  want lifecycle_hints 1; want hints_accepted 4; want hints_vetoed 1; want hints_unavailable 1; want hints_throttled 3
  want launch_hints 1; want spawn_ledger 1; want policy_generation 42; want policy_seen_generation 42
  want spawn_events 30; want launch_events 9; want launch_accepted 7; want launch_vetoed 2; want launch_throttled 1
  want ledger_events 21; want ledger_top_screen_off 'com.example.sync 17/3, com.example.mail 2/5'
  want ledger_restart_loops 'com.example.sync 9/5min'
  # fix339: exit tracking per ABI is summed; a companion built before it reads as unknown, not as
  # zero tracked processes.
  want observe_requested 6; want observe_retained 0; want observe_pidfd 5; want observe_untracked 1
  want observe_watching 2; want exits_pidfd 2; want exits_peer 0
  : > "$T/out.old"
  ( _emit() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$T/out.old"; }; ASB_ZYGISK_RUN_DIR="$T/run_old"; _asb_zygisk_info )
  grep -Fqx "$(printf 'zygisk_observer\tobserve_requested\tunknown')" "$T/out.old" && ! grep -q 'observe_pidfd' "$T/out.old" \
    || fail "an older companion's state reads as tracked counters: $(grep observe "$T/out.old")"
  ! grep -q 'bad;pkg\|com.example.idle 0' "$T/out" || fail 'malformed or screen-on-only ledger rows leaked into the top list'
  # A reused PID with different start ticks and malformed rows never contributes RSS/processes.
  ! grep -q '9999\|com.example.stale\|com.example.bad' "$T/out" || fail 'stale/malformed process leaked into diagnostics'
  before="$(sha256sum "$T/mod/config/governor.conf" "$T/mod/zygisk/policy" "$T/run/state.arm64-v8a.tsv")"
  ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_DIR="$T/data/asb/zygisk_observer" \
    ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZYGISK_PROC="$T/proc" ASB_ZYGISK_DATA="$T/data" \
    sh "$ROOT/runtime/asb_zygisk.sh" link-status > "$T/link.out"
  after="$(sha256sum "$T/mod/config/governor.conf" "$T/mod/zygisk/policy" "$T/run/state.arm64-v8a.tsv")"
  [ "$before" = "$after" ] || fail 'link-status mutated configuration, policy or event state'
  grep -Fqx "$(printf 'D\tzygisk_observer\tloaded_processes\t1')" "$T/link.out" || fail 'link-status omitted validated live process evidence'
  grep -Fqx "$(printf 'D\tzygisk_observer\tstate_freshness\tcurrent')" "$T/link.out" || fail 'link-status omitted freshness evidence'
  grep -Fqx "$(printf 'D\tzygisk_observer\tpolicy_seen_generation\t42')" "$T/link.out" || fail 'link-status omitted companion acknowledgement'

  grep -Fqx "$(printf 'D\tzygisk_observer\tlink_state\tconnected')" "$T/link.out" || fail 'shared machine verdict missing'
  # fix287: link-status read its state from /data/asb instead of /data/adb/asb (the WebUI's
  # Zygisk page, header and Actions), so automatic setup, the observed apps and safe mode
  # always read "off/0" there. Without any directory override it must find /data/adb/asb.
  grep -q 'DATA="${ASB_ZYGISK_DATA:-/data/adb}"' "$ROOT/runtime/asb_zygisk.sh" || fail 'link-status data root is not /data/adb'
  grep -q 'DATA="${ASB_DEVINFO_DATA:-/data/adb}"' "$ROOT/tools/asb_device_info.sh" || fail 'collectors disagree on the data root'
  mkdir -p "$T/adb/asb/zygisk_observer"
  printf 'version=1\nupdated=5\n' > "$T/adb/asb/zygisk_observer/auto"
  printf 'com.example.app\norg.example.two\n' > "$T/adb/asb/zygisk_observer/packages.list"
  env -u ASB_ZYGISK_DIR ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZYGISK_PROC="$T/proc" ASB_ZYGISK_DATA="$T/adb" \
    sh "$ROOT/runtime/asb_zygisk.sh" link-status > "$T/link2.out"
  grep -Fqx "$(printf 'D\tzygisk_observer\tauto_mode\t1')" "$T/link2.out" || fail "automatic setup not seen by link-status: $(grep auto_mode "$T/link2.out")"
  grep -Fqx "$(printf 'D\tzygisk_observer\tauto_profile\tlegacy')" "$T/link2.out" || fail 'legacy automatic profile was not reported honestly'
  grep -Fqx "$(printf 'D\tzygisk_observer\tenabled_packages\t2')" "$T/link2.out" || fail 'observed apps not seen by link-status'
  printf 'version=2\nmode=auto\nupdated=6\n' > "$T/adb/asb/zygisk_observer/auto"
  env -u ASB_ZYGISK_DIR ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZYGISK_PROC="$T/proc" ASB_ZYGISK_DATA="$T/adb" \
    sh "$ROOT/runtime/asb_zygisk.sh" link-status | grep -Fx "$(printf 'D\tzygisk_observer\tauto_profile\tauto')" >/dev/null || fail 'Auto automatic profile was not exposed by diagnostics'
  : > "$T/adb/asb/zygisk_observer/disable"
  env -u ASB_ZYGISK_DIR ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZYGISK_PROC="$T/proc" ASB_ZYGISK_DATA="$T/adb" \
    sh "$ROOT/runtime/asb_zygisk.sh" link-status | grep -Fx "$(printf 'D\tzygisk_observer\tsafe_mode\ton')" >/dev/null || fail 'safe mode not seen by link-status'
  {
    sed -n '/^T_ZY_HEAD=/,/^T_ZY_UNKNOWN=/p' "$ROOT/action.sh"
    printf '_f() { _sfmt="$1"; shift; printf "$_sfmt\\n" "$@"; }\n'
    # test53: the sections are wrapped in "{ … } >>buffer" groups; the block alone runs bare.
    sed -n '/# Compact, current Zygisk evidence/,/^echo "  ⚙️  \${H_SYSTEM}"$/p' "$ROOT/action.sh" | sed '$d' \
      | grep -vE '^\{$|^\} >>"\$\(_ao_to [a-z]+\)"$'
  } > "$T/action.zy.sh"
  MODDIR="$T/mod" ASB_ZYGISK_MODDIR="$T/mod" ASB_ZYGISK_DIR="$T/data/asb/zygisk_observer" \
    ASB_ZYGISK_RUN_DIR="$T/run" ASB_ZYGISK_PROC="$T/proc" ASB_ZYGISK_DATA="$T/data" \
    sh "$T/action.zy.sh" > "$T/action.out" || fail 'Actions Zygisk block failed'
  grep -q 'Zygisk · ASB link: Connected' "$T/action.out" || fail "Actions verdict absent: $(cat "$T/action.out")"
  grep -q 'live processes 1 · events 10 · spawn 30' "$T/action.out" || fail 'Actions evidence counters absent'
  grep -q 'Policy: applied by the observer' "$T/action.out" || fail 'Actions policy acknowledgement absent'
  grep -q 'generation 42' "$T/action.out" && fail 'Actions still prints raw policy generations'
  grep -q 'not pure ASB cost' "$T/action.out" || fail 'Actions RSS basis is not honest'
  awk '/^echo "  🌙  \${H_SLEEP}"/ { s=NR } /T_ZY_HEAD.*_zy_label/ { z=NR } /^echo "  ⚙️  \${H_SYSTEM}"/ { y=NR } END { if (!(s && z && y && s < z && z < y)) exit 1 }' "$ROOT/action.sh" || fail 'Actions Zygisk block is not between Sleep and System'
  {
    printf 'P() { printf "%%s\\n" "$*"; }\nNOTE() { printf "%%s\\n" "$*"; }\n'
    printf '_asb_observer_diag="$(cat "$T/diag.rows")"\n'
    sed -n '/^    _asb_zdiag_field() {/,/^    P "  RAW PRESSURE/p' "$ROOT/tools/asb_diag.sh" | sed '$d'
  } > "$T/asbdiag.zy.sh"
  awk -F '\t' '$1 == "D" && $2 == "zygisk_observer" { print $2 "\t" $3 "\t" $4 }' "$T/link.out" > "$T/diag.rows"
  T="$T" sh "$T/asbdiag.zy.sh" > "$T/asbdiag.out" || fail 'asbdiag summary failed'
  grep -q 'CONNECTED - validated live observed process(es)' "$T/asbdiag.out" || fail 'asbdiag connected verdict absent'
  grep -q 'written_gen=42 acknowledged_gen=42' "$T/asbdiag.out" || fail 'asbdiag policy evidence absent'
  grep -q 'ASB <-> ZYGISK / INJECTION VERDICT' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag verdict missing'
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag entry points differ'

  : > "$T/out"; rm -rf "$T/proc/4242"; printf '999.0 0.0\n' > "$T/proc/uptime"; _asb_zygisk_info
  want loaded_processes 0; want state_freshness current; want link_state confirmed; want state_age_clock file_mtime
  # fix285: a companion writing only CLOCK_MONOTONIC falls behind /proc/uptime by every second
  # of deep sleep. A night of suspend must not turn a file written just now into "stale".
  printf '20000.0 0.0\n' > "$T/proc/uptime"
  : > "$T/out"; _asb_zygisk_info; want state_freshness current; want link_state confirmed
  # Pin both sides of the file-mtime calculation. Under the eight-worker CI queue a slow
  # scheduling slice otherwise turns this exact 600 s fixture into a flaky 601/602 s result.
  _zi_fixture_now="$(date +%s)"
  touch -d "@$(( _zi_fixture_now - 600 ))" "$T/run/state.arm64-v8a.tsv" "$T/run/state.armeabi-v7a.tsv"
  : > "$T/out"; ASB_ZYGISK_NOW_S="$_zi_fixture_now" _asb_zygisk_info; unset ASB_ZYGISK_NOW_S
  want state_freshness stale_over_5_minutes; want link_state quiet; want state_age_ms 600000
  sed -i 's/^gen=42$/gen=43/' "$T/mod/zygisk/policy"
  : > "$T/out"; _asb_zygisk_info; want state_freshness stale_over_5_minutes; want link_state stale
  sed -i 's/^gen=43$/gen=42/' "$T/mod/zygisk/policy"
  # A rebuilt companion also writes CLOCK_BOOTTIME; that is compared with /proc/uptime directly.
  printf 'Z\tupdated_boottime_ms\t19990000\n' >> "$T/run/state.arm64-v8a.tsv"
  touch -d "@$(( $(date +%s) - 3600 ))" "$T/run/state.arm64-v8a.tsv" "$T/run/state.armeabi-v7a.tsv"
  : > "$T/out"; _asb_zygisk_info; want state_freshness current; want state_age_ms 10000; want state_age_clock boottime
  printf '21000.0 0.0\n' > "$T/proc/uptime"
  : > "$T/out"; _asb_zygisk_info; want state_freshness stale_over_5_minutes; want state_age_ms 1010000; want link_state quiet
  echo 'PASS observer diagnostics: live PID/start-ticks validation, current RSS, counters, stale TTL on suspend-aware clocks and honest unknowns'
)

t_zygisk_ui_runtime() (
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer UI: $*" >&2; exit 1; }
  command -v node >/dev/null 2>&1 || { echo 'SKIP observer UI: no node'; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  {
    cat <<'JS'
const window=globalThis; const ASB_LANG='en'; const MD='/data/adb/modules/AutoSystemBoost';
function T(k,d){return d;} function deviceFill(k,d,v){let s=d;for(const x in v)s=s.replace('{'+x+'}',v[x]);return s;}
function deviceFallbackLabel(k){return String(k).replace(/_/g,' ');}
function deviceVal(d,s,k){return d&&d.sections&&d.sections[s]&&d.sections[s][k]!=null?String(d.sections[s][k]):'—';}
function mk(tag){const e={tagName:tag,className:'',children:[],style:{},disabled:false,value:'',attrs:{},setAttribute(k,v){e.attrs[k]=String(v);},getAttribute(k){return e.attrs[k];},classList:{add(...cs){e.className=(e.className+' '+cs.join(' ')).trim();},remove(...cs){e.className=e.className.split(/\s+/).filter(c=>c&&!cs.includes(c)).join(' ');}},appendChild(c){e.children.push(c);c.parentNode=e;return c;},querySelector(sel){const c=sel.slice(1);return find(e,c);},replaceChild(n,o){const i=e.children.indexOf(o);if(i>=0){e.children[i]=n;n.parentNode=e;}return o;}};Object.defineProperty(e,'textContent',{get(){return e._text||''},set(v){e._text=String(v);e.children=[];}});return e;}
const hosts=Array.from({length:5},()=>mk('div'));
const document={createElement:mk,querySelectorAll(sel){if(sel==='.hdr-info')return hosts;if(sel==='.zygisk-header-link')return hosts.map(h=>find(h,'zygisk-header-link')).filter(Boolean);return [];}};
function _el(){return null;} function openZygiskPage(){} function shQuote(s){return "'"+s+"'";} function dozePkgOk(s){return /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/.test(s||'');}
function logReportSec(t,icon){const e=mk('div');e.className='lgr-sec';if(icon)e.setAttribute('data-zygisk-icon',icon);const h=mk('div');h.textContent=t;e.appendChild(h);return e;}
function zygiskButtonIcon(btn){return btn;}
function asbRunDetached(tag,cmd){return run(cmd);}
let _zyGuard={enabled:true,level:'wakers'},_zyAot={enabled:true}; function zygiskGuardParse(s){return {enabled:/^enabled=1$/m.test(s),level:(/^level=(.+)$/m.exec(s)||[])[1]||'off'};} function zygiskAotParse(s){return {enabled:/^enabled=1$/m.test(s)};}
function uiSound(){} function haptic(){} let pageRenders=0; function zygiskPageRender(){pageRenders++;} let _zygiskOpen=true; let _cfgVals={}; let _cfgLoadSig='x';
const CFG_ITEMS=[
 {key:'zygisk_enabled',type:'bool',def:'0',name:'ASB Zygisk'},
 {key:'zygisk_hints',type:'bool',def:'0',name:'Zygisk Lifecycle Refresh'},
 {key:'zygisk_launch',type:'bool',def:'0',name:'Zygisk Cold-Start Lift'},
 {key:'zygisk_ledger',type:'bool',def:'0',name:'Zygisk Process-Start Ledger'}
];
let cfgWrites=[],pageLoads=0,paintYields=0;
async function cfgSet(key,val,ctl){cfgWrites.push({key,val:String(val),busy:!!(ctl&&ctl.className.includes('busy'))});_cfgVals[key]=String(val);}
async function zygiskPageLoad(){pageLoads++;}
function cfgRenderRow(list,it){const cur=_cfgVals[it.key]===undefined?it.def:_cfgVals[it.key];const row=mk('div');row.className='cfg-row';row.setAttribute('data-key',it.key);const sw=mk('div');sw.className='cfg-switch'+(cur==='1'?' on':'');sw.setAttribute('role','switch');sw.setAttribute('aria-checked',cur==='1'?'true':'false');row.appendChild(sw);list.appendChild(row);}
 function logReportNote(t){const e=mk('div');e.textContent=t;return e;}
function deviceSnapshotCard(title,value,detail,tone){const e=mk('div');e.textContent=title+' '+value+' '+detail+' '+tone;return e;} function deviceSizeKb(v){return v+' KiB';}
let commands=[],refreshes=0,toastText=''; async function asbPaintYield(){paintYields++;} async function run(c){commands.push(c);return {errno:0,stdout:''};} function runOk(r){return r.errno===0;} function runText(r){return r.stdout||'';} function toast(t){toastText=t;} function asbDeviceInfoLoad(){refreshes++;}
JS
    sed -n '/^const TECH_ICON_PATHS = {/,/^};/p; /^function parseDeviceInfo(/,/^}/p; /^function devicePressureScale(/,/^}/p; /^function deviceZygiskLinkState(/,/^}/p; /^function deviceZygiskLinkVerdict(/,/^}/p; /^function deviceZygiskLink(/,/^}/p; /^let _zygiskHeaderSeq/p; /^let _zygiskHeaderAt/p; /^const ZYGISK_HEADER_TTL_MS/p; /^const _ASB_PART/p; /^const _asbBatchCache = /p; /^const _asbBatchPerf = /p; /^function runBatchCmd(/,/^}/p; /^function runBatchSplit(/,/^}/p; /^async function runBatch(/,/^}/p; /^let _zygiskLoadSeq/p; /^const ZYGISK_MODES = \[/,/^\];/p; /^function zygiskModeOf(/,/^}/p; /^function zygiskModeLabel(/,/^}/p; /^function zygiskAutoCard(/,/^}/p; /^const ZYGISK_CONTROL_KEYS =/p; /^const ZYGISK_FEATURE_KEYS =/p; /^let _zygiskControlBusy/p; /^let _zygiskControlsExpanded/p; /^function zygiskControlsCard(/,/^}/p; /^async function zygiskControlSet(/,/^}/p; /^function zygiskOpenSettings(/,/^}/p; /^function zygiskOffCard(/,/^}/p; /^async function zygiskAutoSet(/,/^}/p; /^async function zygiskGuardPackage(/,/^}/p; /^function zygiskModeCard(/,/^}/p; /^async function zygiskModeSet(/,/^}/p; /^function zygiskHeaderPaint(/,/^}/p; /^function zygiskHeaderWordmark(/,/^}/p; /^const ZYGISK_HEADER_CACHE_KEY/p; /^const ZYGISK_HEADER_CACHE_MAX_MS/p; /^function zygiskHeaderCacheSave(/,/^}/p; /^function zygiskHeaderCacheLoad(/,/^}/p; /^function zygiskHeaderInit(/,/^}/p; /^function zygiskHeaderPublish(/,/^}/p; /^const ZYGISK_HEADER_JOIN_MS/p; /^let _zygiskHeaderRun = null;$/p; /^function zygiskHeaderRefresh(/,/^}/p; /^async function zygiskHeaderRead(/,/^}/p; /^function zygiskHeaderRefreshLazy(/,/^}/p; /^function asbAfterNavAnim(/,/^}/p; /^var _asbNavAnimUntil = 0, _asbNavAnimTimer = 0;$/p; /^function cfgConsoleGroupPanel(/,/^}/p; /^function cfgRenderZygiskCard(/,/^}/p; /^function deviceZygiskOverview(/,/^}/p; /^function deviceZygiskEditor(/,/^}/p' "$ROOT/webroot/index.html"
    cat <<'JS'
let bad=0;const chk=(c,m)=>{if(!c){console.log('FAIL '+m);bad++;}};
function find(n,c){if(n.className&&n.className.split(/\s+/).includes(c))return n;for(const x of n.children||[]){const r=find(x,c);if(r)return r;}return null;}
const d={sections:{system_load:{score:'53',band:'high',coverage_pct:'100'},zygisk_observer:{enabled_package_list:'com.example.app',safe_mode:'off'}}};
let scale=devicePressureScale(d),marker=find(scale,'dev-pressure-marker');chk(marker&&marker.style.left==='53%','valid pressure marker');chk(find(scale,'dev-pressure-score').textContent==='53/100','score text');
d.sections.system_load.score='unknown';scale=devicePressureScale(d);chk(!find(scale,'dev-pressure-marker'),'unknown gained a marker');chk(find(scale,'dev-pressure-score').textContent==='unknown','unknown not shown');
const linkBase={enabled:'1',safe_mode:'off',state_freshness:'no event state',loaded_processes:'0',events_total:'0',spawn_events:'0',policy_seen_generation:'0',policy_generation:'0',enabled_packages:'0',launch_hints:'0',spawn_ledger:'0',installed_abis:'arm64-v8a,armeabi-v7a'};
const linkData=p=>({sections:{zygisk_observer:Object.assign({},linkBase,p||{})}});
const linkState=(p,w)=>chk(deviceZygiskLinkState(linkData(p))===w,'link state '+w+' with '+JSON.stringify(p||{}));
linkState({},'idle'); // The supplied fix272 diagnostic: installed/enabled, but no selected work or events.
linkState({enabled_packages:'1',enabled_package_list:'com.example.app'},'waiting');
linkState({launch_hints:'1'},'waiting');linkState({spawn_ledger:'1'},'waiting');
linkState({state_freshness:'current',loaded_processes:'2',events_total:'2'},'connected');
linkState({state_freshness:'current',events_total:'1'},'confirmed');
linkState({state_freshness:'current',spawn_events:'1'},'confirmed');
linkState({state_freshness:'current',policy_seen_generation:'42',policy_generation:'42'},'confirmed');
linkState({state_freshness:'stale_over_5_minutes',events_total:'9'},'stale');
linkState({state_freshness:'stale_over_5_minutes',spawn_events:'438',policy_seen_generation:'7',policy_generation:'7'},'quiet');
linkState({state_freshness:'stale_over_5_minutes',spawn_events:'438',policy_seen_generation:'6',policy_generation:'7'},'stale');
linkState({link_state:'quiet'},'quiet');
linkState({safe_mode:'on',state_freshness:'current',loaded_processes:'2'},'safe');
linkState({enabled:'0'},'off');linkState({events_total:'broken',state_freshness:'current'},'unknown');
linkState({enabled:'—'},'unknown');linkState({state_freshness:'not exposed'},'unknown');
let link=deviceZygiskLink(linkData({state_freshness:'current',loaded_processes:'2',events_total:'2'}));
chk(link.className.includes('dev-zygisk-link-connected'),'connected badge class');chk(find(link,'dev-zygisk-link-state').textContent==='Connected','connected badge text');chk(find(link,'dev-zygisk-link-detail').textContent.includes('2'),'live process evidence missing');
link=deviceZygiskLink(linkData({}));chk(link.className.includes('dev-zygisk-link-idle'),'installed ABI files falsely confirmed a channel');chk(find(link,'dev-zygisk-link-state').textContent==='Enabled · nothing selected','empty-selection badge text');
const zeroNote=p=>find(deviceZygiskOverview(linkData(p)),'dev-zygisk-zero');
chk(zeroNote({state_freshness:'current',loaded_processes:'0'}),'current enabled zero-resident snapshot lacks its bounded explanation');
chk(zeroNote({state_freshness:'current',loaded_processes:'0'}).textContent.includes('not an injection-failure count'),'zero-resident explanation lost the evidence boundary');
chk(!zeroNote({state_freshness:'current',loaded_processes:'1'}),'resident process still shows the zero explanation');
chk(!zeroNote({state_freshness:'stale_over_5_minutes',loaded_processes:'0'}),'stale snapshot claims a current zero-resident state');
chk(!zeroNote({state_freshness:'current',loaded_processes:'0',safe_mode:'on'}),'safe mode incorrectly uses the ordinary zero explanation');
chk(!zeroNote({state_freshness:'current',loaded_processes:'0',enabled:'0'}),'disabled observer incorrectly uses the enabled zero explanation');
zygiskHeaderInit();chk(hosts.every(h=>!!find(h,'zygisk-header-link')),'not all five page headers received the badge');
chk(hosts.every(h=>find(h,'zygisk-header-link').attrs['data-state']==='unknown'),'missing evidence did not remain unknown');
zygiskHeaderPublish(linkData({state_freshness:'current',loaded_processes:'2',events_total:'2'}));
chk(hosts.every(h=>find(h,'zygisk-header-link').attrs['data-state']==='connected'),'validated live process did not paint every header');
zygiskHeaderPublish(linkData({}));chk(hosts.every(h=>find(h,'zygisk-header-link').attrs['data-state']==='idle'),'installed ABI files falsely connected a page header');
const unifiedList=mk('div');cfgRenderZygiskCard(unifiedList,CFG_ITEMS);
const unified=find(unifiedList,'cfg-zygisk-card');
const zyPanels=unified?unified.children.filter(c=>/cfg-zygisk-panel/.test(c.className)):[];
const zyRows=zyPanels.flatMap(p=>p.children.filter(c=>c.attrs&&c.attrs['data-key']));
chk(!!unified&&!!find(unified,'dev-zygisk-link')&&zyPanels.length===2&&zyRows.length===4,'Settings card must contain verdict, a master panel, a feature panel and ZYGISK navigation');
chk(unified&&!find(unified,'cfg-zygisk-preset'),'Settings still exposes a second preset panel');
chk(zyRows.filter(r=>find(r,'cfg-switch')).length===4,'Settings does not expose all four Zygisk switches');
const zyRow0=zyPanels[0]?zyPanels[0].children.find(c=>c.attrs&&c.attrs['data-key']):null;
chk(zyRow0&&zyRow0.attrs['data-key']==='zygisk_enabled','the first Settings switch is not the master');
chk(zyRow0&&zyRow0.querySelector('.cfg-switch').attrs['aria-checked']==='true','Settings master is not synchronized from the same evidence as its indicator');
chk(unified&&find(unified,'cfg-zygisk-open')&&find(unified,'cfg-zygisk-open').onclick===openZygiskPage,'Settings lost its ZYGISK navigation');
(async()=>{const ed=deviceZygiskEditor(d),input=find(ed,'dev-zygisk-input'),buttons=ed.children.flatMap(x=>x.children||[]).filter(x=>x.tagName==='button');
chk(input.tagName==='textarea'&&input.rows===4,'allowlist editor is not a four-row wrapping textarea');
input.value='com.example.app;touch /tmp/pwn';await buttons[0].onclick();chk(commands.length===0,'malformed package reached shell');chk(refreshes===0,'malformed package refreshed collector');
input.value='com.example.app, org.example.game';await buttons[0].onclick();chk(commands.length===1&&commands[0].includes("set-packages 'com.example.app' 'org.example.game'"),'valid allowlist command');chk(refreshes===1,'valid save did not refresh');
await buttons[1].onclick();chk(commands[1].endsWith('safe-mode on'),'safe mode command');chk(refreshes===2,'safe mode did not refresh');
// Coalesced reads are sequence-checked: an older response cannot replace newer evidence.
commands=[];const deferred=[];run=c=>{commands.push(c);return new Promise(resolve=>deferred.push(resolve));};
const raw=p=>Object.entries(Object.assign({},linkBase,p)).map(([k,v])=>'D\tzygisk_observer\t'+k+'\t'+v).join('\n');
/* webui-perf B4: a plain call during a read joins it; only a forced one (a settings change) queues one more read. */
const older=zygiskHeaderRefresh(true);zygiskHeaderRefresh();zygiskHeaderRefresh(true);zygiskHeaderRefresh(true);chk(commands.length===1&&commands[0].includes('link-status'),'concurrent header reads were not coalesced');
deferred[0]({errno:0,stdout:raw({state_freshness:'current',loaded_processes:'2',events_total:'2'}),stderr:''});await older;
await new Promise(r=>setTimeout(r,0));chk(commands.length===2,'queued header refresh did not start');chk(hosts.every(h=>find(h,'zygisk-header-link').attrs['data-state']==='idle'),'stale header response overwrote newer request');
deferred[1]({errno:0,stdout:raw({state_freshness:'current',loaded_processes:'2',events_total:'2'}),stderr:''});await new Promise(r=>setTimeout(r,0));
chk(hosts.every(h=>find(h,'zygisk-header-link').attrs['data-state']==='connected'),'newest header evidence was not published');chk(commands.every(c=>!c.includes(' sync')),'evidence read unexpectedly wrote policy');
// fix305: three user goals own automatic selection, four switches and the guard baseline.
const md=p=>({sections:{zygisk_observer:Object.assign({enabled:'1',lifecycle_hints:'0',launch_hints:'1',spawn_ledger:'1',safe_mode:'off',auto_mode:'1',auto_profile:'launch'},p)}});
_zyGuard={enabled:false,level:'off'};
chk(zygiskModeOf(md({enabled:'0'}))==='off','master off is Off whatever the automatic marker says');
chk(zygiskModeOf(md({}))==='performance','Launch baseline is Performance');
_zyGuard={enabled:true,level:'wakers'};
chk(zygiskModeOf(md({auto_profile:'battery',launch_hints:'0'}))==='battery','Battery requires its exact switches and wakers guard');
chk(zygiskModeOf(md({auto_profile:'auto',lifecycle_hints:'1'}))==='auto','Auto combines all switches and wakers guard');
chk(zygiskModeOf(md({auto_profile:'battery'}))==='custom','Battery with cold-start lift still on becomes Custom');
chk(zygiskModeOf(md({auto_profile:'battery',launch_hints:'0',lifecycle_hints:'1'}))==='custom','Battery with lifecycle requests becomes Custom');
chk(zygiskModeOf(md({auto_profile:'auto',lifecycle_hints:'1',spawn_ledger:'0'}))==='custom','Auto with ledger manually removed becomes Custom');
_zyGuard={enabled:false,level:'off'};
chk(zygiskModeOf(md({auto_profile:'auto',lifecycle_hints:'1'}))==='custom','Auto with a changed guard does not keep the Auto label');
chk(zygiskModeOf(md({auto_profile:'battery',launch_hints:'0'}))==='custom','Battery with guard off becomes Custom');
chk(zygiskModeOf(md({auto_mode:'0'}))==='custom','manual Settings switches are Custom, not false automatic ownership');
chk(zygiskModeOf(md({enabled:'—'}))==='unknown','an unreadable master is unknown, not Off');
_zyGuard=null;chk(zygiskModeOf(md({}))==='unknown','pending guard evidence does not confirm Performance');
chk(zygiskModeOf(md({auto_profile:'battery',launch_hints:'0',lifecycle_hints:'1'}))==='custom','a known switch conflict is Custom even before guard evidence arrives');
_zyGuard={enabled:false,level:'off'};
let card=zygiskModeCard(md({})),seg=find(card,'zy-mode-seg');
chk(card.attrs['data-zygisk-icon']==='zygisk_mode','Mode still reuses the Controls glyph');
chk(seg&&seg.children.length===3,'unified mode does not have exactly three choices');
chk(seg&&seg.children[2].className.split(/\s+/).includes('on')&&seg.children.filter(b=>b.className.split(/\s+/).includes('on')).length===1,'exactly Performance is selected');
chk(seg&&seg.children.every(b=>b.title&&b.title.length>20),'unified mode buttons lack their explanatory native titles');
chk(seg.children[0].textContent==='Auto'&&seg.children[1].textContent==='Battery'&&seg.children[2].textContent==='Performance','unified mode labels/order changed');
card=zygiskModeCard(md({auto_profile:'battery',launch_hints:'0',lifecycle_hints:'1'}));seg=find(card,'zy-mode-seg');
chk(seg.children.every(b=>!b.className.split(/\s+/).includes('on'))&&find(card,'zy-custom-note'),'Custom selects no preset and explains the manual override');
// fix306: one control panel owns the master and all three feature switches.
_zyGuard={enabled:false,level:'off'};_cfgVals={zygisk_enabled:'0',zygisk_hints:'0',zygisk_launch:'0',zygisk_ledger:'0'};
const controls=zygiskControlsCard(md({}));
chk(controls.attrs['data-zygisk-icon']==='switches','Controls lost its dedicated sliders glyph');
const controlPanel=find(controls,'zy-controls-panel');
chk(controlPanel&&controlPanel.hidden===true&&find(controls,'zy-controls-reveal').attrs['aria-expanded']==='false','ZYGISK controls are not collapsed by default');
const controlRows=controlPanel.children.filter(r=>r.attrs&&r.attrs['data-key']);
chk(controlRows.length===4&&controlRows.map(r=>r.attrs['data-key']).join(',')===ZYGISK_CONTROL_KEYS.join(','),'ZYGISK panel does not own all four controls in order');
chk(controlRows[0].querySelector('.cfg-switch').attrs['aria-checked']==='true','master is not synchronized from current evidence');
chk(controlRows[1].querySelector('.cfg-switch').attrs['aria-checked']==='false'&&controlRows[2].querySelector('.cfg-switch').attrs['aria-checked']==='true'&&controlRows[3].querySelector('.cfg-switch').attrs['aria-checked']==='true','feature switches are not synchronized from current evidence');
const off=zygiskOffCard();chk(find(off,'zy-off-enable')&&find(off,'zy-off-settings'),'Off state lacks Enable or Settings navigation');
chk(off.attrs['data-zygisk-icon']==='zygisk_master','Off state still reuses the Controls glyph');
chk(!find(off,'zy-mode-seg')&&!find(off,'zy-auto-actions')&&!find(off,'dev-zygisk-editor'),'Off state exposes inactive preset/automatic/app controls');
chk(off.children.some(x=>String(x.textContent).includes('already running')&&String(x.textContent).includes('restarted')),'Off state does not bound the restart semantics');
cfgWrites=[];pageLoads=0;paintYields=0;_cfgVals={zygisk_enabled:'0',zygisk_hints:'1',zygisk_launch:'0',zygisk_ledger:'1',other:'kept'};
await find(off,'zy-off-enable').onclick();await new Promise(r=>setTimeout(r,0));
chk(cfgWrites.length===1&&cfgWrites[0].key==='zygisk_enabled'&&cfgWrites[0].val==='1'&&cfgWrites[0].busy,'Off Enable did not use the single master config write');
chk(_cfgVals.zygisk_hints==='1'&&_cfgVals.zygisk_launch==='0'&&_cfgVals.zygisk_ledger==='1'&&_cfgVals.other==='kept','Off to On silently reset the saved feature setup');
chk(pageLoads===1&&paintYields===1,'Zygisk write did not paint busy state and refresh the page');
_cfgVals.zygisk_hints='0';await controlRows[1].querySelector('.cfg-switch').onclick({stopPropagation(){}});await new Promise(r=>setTimeout(r,0));
chk(cfgWrites.length===2&&cfgWrites[1].key==='zygisk_hints'&&cfgWrites[1].val==='1','feature switch bypassed the shared config writer');
chk(pageLoads===2,'feature switch did not refresh preset/Custom evidence');
await zygiskControlSet('not_a_setting','1',null);chk(cfgWrites.length===2,'unknown key reached the config writer');
// fix284: automatic card, its single-shell command flow and read-only package editor.
_zyGuard={enabled:true,level:'wakers'};
let autoCard=zygiskAutoCard(md({auto_mode:'1',auto_profile:'battery',enabled_packages:'64',enabled:'1',lifecycle_hints:'0',launch_hints:'0',spawn_ledger:'1'}));
chk(find(autoCard,'zy-auto-summary').textContent.includes('64')&&find(autoCard,'zy-auto-summary').textContent.includes('Loops + night wakers')&&find(autoCard,'zy-auto-summary').textContent.includes('ART (independent): On'),'automatic summary does not show actual profile/package/guard/independent ART state');
chk(find(autoCard,'zy-auto-current').textContent==='Current independent switches: Observer: Enabled · Lifecycle hints: Disabled · Cold-start lift: Disabled · Process ledger: Enabled','automatic profile hides or misreports the independent Zygisk switches');
chk(!find(autoCard,'zy-auto-profiles'),'automatic card still exposes competing profile buttons');
chk(find(autoCard,'zy-auto-actions').children.length===2,'enabled automatic card lacks refresh/disable actions');
chk(zygiskAutoCard(md({auto_mode:'0'})).children.length>0&&find(zygiskAutoCard(md({auto_mode:'0'})),'zy-auto-actions').children.length===0,'off automatic card has an obsolete combined enable action');
const autoEd=deviceZygiskEditor(md({auto_mode:'1',enabled_package_list:'com.example.auto'}));
chk(find(autoEd,'dev-zygisk-input').attrs.readonly==='readonly','automatic package editor is not read-only');
chk(autoEd.children.flatMap(x=>x.children||[]).filter(x=>x.tagName==='button')[0].hidden===true,'manual save remains visible in automatic mode');
const autoOutput=(result,auto)=>result+'\n'+_ASB_PART+'set\n'+raw({auto_mode:auto?'1':'0',enabled_packages:auto?'64':'0'})+'\n'+_ASB_PART+'link\nversion=1\nenabled='+(auto?'1':'0')+'\nlevel=wakers\n'+_ASB_PART+'guard\nversion=1\nenabled='+(auto?'1':'0')+'\n'+_ASB_PART+'aot';
let busyAtRun='',labelAtRun='';
commands=[];run=async c=>{commands.push(c);busyAtRun=_zygiskAutoBusy;labelAtRun=find(zygiskModeCard(md({auto_mode:'0'})),'zy-mode-seg').children[2].textContent;return {errno:0,stdout:autoOutput('result=enabled',true),stderr:''};};
await zygiskAutoSet('enable','launch');
chk(busyAtRun==='enable:launch'&&labelAtRun==='Setting up…','the selected unified mode did not say it was working while setup ran');
chk(_zygiskAutoBusy==='','fix287: the busy label outlived the setup');
chk(commands.length===1&&commands[0].includes('auto-enable launch'),'automatic enable is not one profile-specific shell');
chk(commands[0].indexOf('auto-enable')<commands[0].indexOf('link-status')&&commands[0].includes('asb_zygisk_guard.sh')&&commands[0].includes('asb_zygisk_aot.sh'),'automatic enable did not refresh all state');
chk(/Mode applied/.test(toastText),'unified mode result not reported');
commands=[];_cfgVals={};run=async c=>{commands.push(c);return {errno:0,stdout:autoOutput('result=enabled',true),stderr:''};};
await zygiskModeSet('auto');
chk(commands.length===1&&commands[0].includes('auto-enable auto'),'Auto mode does not delegate to the single transactional Auto profile');
chk(_cfgVals.zygisk_enabled==='1'&&_cfgVals.zygisk_hints==='1'&&_cfgVals.zygisk_launch==='1'&&_cfgVals.zygisk_ledger==='1','Auto did not synchronize all four Settings switches');
chk(ZYGISK_MODES[0].icon==='zygisk_mode_auto'&&ZYGISK_MODES[2].icon==='zygisk_mode_performance','Auto/Performance lost their dedicated mode icons');
chk(TECH_ICON_PATHS.zygisk_mode_auto.includes('M18.8 8A7.5')&&TECH_ICON_PATHS.zygisk_mode_performance.includes('M3.5 17a8.5'),'dedicated mode glyphs regressed');
chk(ZYGISK_MODES[2].icon!=='zygisk_launch'&&TECH_ICON_PATHS.zygisk_launch.includes('M11 13 19.5 4.5'),'Performance icon change leaked into Cold-start');
chk(['zygisk_master','zygisk_mode','zygisk_art'].every(k=>typeof TECH_ICON_PATHS[k]==='string'&&TECH_ICON_PATHS[k].length>20),'master/Mode/ART dedicated glyphs are missing');
chk(new Set([TECH_ICON_PATHS.zygisk_master,TECH_ICON_PATHS.zygisk_mode,TECH_ICON_PATHS.zygisk_art,TECH_ICON_PATHS.switches,TECH_ICON_PATHS.zygisk_observer,TECH_ICON_PATHS.zygisk_launch]).size===6,'semantically different Zygisk sections still share identical glyph geometry');
commands=[];run=async c=>{commands.push(c);return {errno:0,stdout:autoOutput('result=refreshed',true),stderr:''};};await zygiskAutoSet('refresh');chk(commands.length===1&&commands[0].includes('auto-refresh')&&/refreshed/.test(toastText),'automatic refresh flow failed');
commands=[];run=async c=>{commands.push(c);return {errno:0,stdout:autoOutput('result=disabled',false),stderr:''};};await zygiskAutoSet('disable');chk(commands.length===1&&commands[0].includes('auto-disable')&&/previous Zygisk state restored/.test(toastText),'automatic disable/restore flow failed');
commands=[];run=async c=>{commands.push(c);return {errno:0,stdout:'result=approved\n'+_ASB_PART+'set\nversion=1\nenabled=1\nlevel=wakers\n'+_ASB_PART+'guard\n',stderr:''};};
await zygiskGuardPackage('approve','com.loop.app');
chk(commands.length===1&&commands[0].includes("asb_zygisk_guard.sh' approve 'com.loop.app'")&&commands[0].includes("asb_zygisk_guard.sh' status"),'guard approval is not one shell followed by a fresh status');
chk(_zyGuard.enabled&&_zyGuard.level==='wakers'&&!_zygiskModeBusy&&/two-session evidence/.test(toastText),'guard approval did not update state/busy/toast');
commands=[];run=async c=>{commands.push(c);return {errno:0,stdout:'result=released\n'+_ASB_PART+'set\nversion=1\nenabled=1\nlevel=wakers\n'+_ASB_PART+'guard\n',stderr:''};};
await zygiskGuardPackage('release','com.loop.app');
chk(commands.length===1&&commands[0].includes("asb_zygisk_guard.sh' release 'com.loop.app'")&&/Previous background mode restored/.test(toastText),'emergency per-package release flow failed');
commands=[];await zygiskGuardPackage('delete','com.loop.app');chk(commands.length===0,'an unsupported guard package action reached the shell');
commands=[];run=async c=>{commands.push(c);return {errno:0,stdout:autoOutput('result=safe_mode',false),stderr:''};};await zygiskAutoSet('enable','battery');chk(/Safe mode is on/.test(toastText)&&!/_cfgLoadSig/.test(''),'Safe mode refusal was not explained');
if(bad)process.exit(1);console.log('ok');})().catch(e=>{console.error(e);process.exit(1)});
JS
  } > "$T/test.js"
  out="$(node "$T/test.js" 2>&1)" || fail "$out"
  [ "$out" = ok ] || fail "$out"
  python3 - "$ROOT/webroot/i18n" <<'PY' || fail 'link badge locales'
import json, pathlib, sys
states = ('connected', 'confirmed', 'waiting', 'idle', 'quiet', 'stale', 'safe', 'off', 'unknown')
files = sorted(pathlib.Path(sys.argv[1]).glob('*.json'))
assert len(files) == 13
for p in files:
    d = json.loads(p.read_text(encoding='utf-8'))
    for state in states:
        assert d['dev_zygisk_link_' + state].strip(), (p, state)
        assert d['dev_zygisk_link_' + state + '_detail'].strip(), (p, state)
    assert d['dev_zygisk_link_connected_detail'].count('{n}') == 1, p
    assert d['cfg_ui_section_zygisk'].strip(), p
    assert d['cfg_ui_section_zygisk_hint'].strip(), p
    auto_keys = ('title','recommended','desc','enable','refresh','disable','summary','note','enabled','refreshed','disabled','failed','safe','managed_label','managed_note')
    for key in auto_keys:
        assert d['zy_auto_' + key].strip(), (p, key)
    unified_keys = ('zy_mode_battery', 'zy_mode_battery_desc',
                    'zy_mode_performance', 'zy_mode_performance_desc',
                    'zy_mode_auto', 'zy_mode_auto_desc', 'zy_mode_custom_short',
                    'zy_mode_custom_unified', 'zy_mode_custom_warning',
                    'zy_auto_managed_by_mode', 'zy_auto_desc_unified',
                    'zy_settings_mode', 'zy_settings_custom', 'dev_zygisk_zero_processes',
                    'zy_settings_open', 'zy_sec_controls', 'zy_controls_note', 'zy_control_failed',
                    'zy_off_title', 'zy_off_desc', 'zy_off_kept', 'zy_off_enable', 'zy_off_settings')
    for key in unified_keys:
        assert d[key].strip(), (p, key)
source = (pathlib.Path(sys.argv[1]).parent / 'index.html').read_text(encoding='utf-8')
page = source.split('function zygiskPageRender(d, state) {', 1)[1].split('/* fix280:', 1)[0]
assert page.index("const zyOn = deviceVal(d, 'zygisk_observer', 'enabled') !== '0';") < page.index('const modeCard = zygiskModeCard(d);') < page.index('if (!zyOn) {')
assert page.index('const modeCard = zygiskModeCard(d);') < page.index('body.appendChild(zygiskOffCard());')
assert page.index('const controls = zygiskControlsCard(d, true);') < page.index('const modeCard = zygiskModeCard(d);') < page.index('st.appendChild(mode);') < page.index('const automatic = zygiskAutoCard(d, true);')
assert "mode.className = 'zy-merged-subsection'" in page and 'body.appendChild(mode);' not in page
assert "lsp.id = 'zy-lsp'" in page and 'engine.appendChild(lsp); body.appendChild(engine);' in page
assert "['zy-lsp', T('zy_nav_lsp'" not in page
assert "st.appendChild(controls);" in page and "T('zy_sec_link_controls', 'Connection and controls')" in page, 'controls are not merged into the Connection card'
hero = source.split('function zygiskHero(d) {', 1)[1].split('\n}', 1)[0]
assert "E('div', 'inf-hero is-cat')" in hero and "tx.appendChild(deviceZygiskLink(d))" in hero and "Tn('zy_hero_procs', 'live processes'" in hero and "'zy-apps'" in hero and "'zy-controls'" in hero and "'zy-mode'" in hero, 'Zygisk hero lost the Infirmary layout, the link verdict or its jump tiles'
assert "zygisk_enabled:'zygisk_master'" in source, 'master still reuses Connection evidence glyph'
assert "logReportSec(T('zy_sec_mode', 'Mode'), 'zygisk_mode')" in source, 'Mode still reuses Controls glyph'
assert "logReportSec(T('zy_sec_controls', 'ASB Zygisk controls'), 'switches')" in source, 'Controls glyph changed unexpectedly'
assert "logReportSec(T('zy_aot_title', 'Faster app starts (ART)'), 'zygisk_art')" in source, 'ART still reuses Cold-start glyph'
assert "logReportSec(T('zy_off_title', 'ASB Zygisk is off'), 'zygisk_master')" in source, 'Off still reuses Controls glyph'
assert "zygiskButtonIcon(open, 'switches');" in source, 'Open ZYGISK navigation still duplicates Connection glyph'
assert 'zygiskGoalGuide' not in source and 'zy-auto-profiles' not in source, 'obsolete competing Zygisk controls remain'
assert 'zy_mode_fine' not in page and 'Fine-tune in Settings' not in source, 'obsolete second fine-tuning panel remains'
writer = source.split('async function cfgSet(key, val, ctl) {', 1)[1].split('let _cfgRebootArmed', 1)[0]
assert "if (/^zygisk_/.test(key))" in writer and 'asb_zygisk.sh' in writer and ' sync ' in writer, 'shared Zygisk sync writer was lost'
assert "T('t_cfg_next'" in writer.split("if (/^zygisk_/.test(key))", 1)[1].split("if (key === 'log_level')", 1)[0], 'Zygisk writes still fall through to a false reboot toast'
lazy = source.split('function zygiskHeaderRefreshLazy() {', 1)[1].split('\n}', 1)[0]
assert lazy.count('zygiskHeaderRefresh();') == 1, 'lazy header refresh must have exactly one delayed refresh call'
PY
  echo 'PASS observer UI: three unified presets, Custom conflicts, four Settings controls, default-collapsed complete ZYGISK panel, preserved Off/On state, bounded evidence, 13 locales and safe editor'
)

t_zygisk_capture_digest_runtime() (
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL observer capture digest: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  CAP="$T/capture"; mkdir -p "$CAP"
  printf 'current_profile: smart\n' > "$CAP/env.txt"
  _snap() {
    _file="$1"; _state="$2"; _base="$3"
    {
      printf 'M\tcaptured_epoch=1000\n'
      printf 'D\tzygisk_observer\tlink_state\t%s\n' "$_state"
      printf 'D\tzygisk_observer\tenabled\t1\nD\tzygisk_observer\tsafe_mode\toff\n'
      printf 'D\tzygisk_observer\tstate_freshness\tcurrent\nD\tzygisk_observer\tloaded_processes\t1\n'
      printf 'D\tzygisk_observer\tpolicy_generation\t42\nD\tzygisk_observer\tpolicy_seen_generation\t42\n'
      printf 'D\tzygisk_observer\tenabled_packages\t1\nD\tzygisk_observer\tinstalled_abis\tarm64-v8a\n'
      printf 'D\tzygisk_observer\tlifecycle_hints\t1\nD\tzygisk_observer\tlaunch_hints\t1\nD\tzygisk_observer\tspawn_ledger\t1\nD\tzygisk_observer\tmemory_kb\t2222\n'
      printf 'D\tzygisk_observer\tledger_top_screen_off\tcom.example.sync 17/3\nD\tzygisk_observer\tledger_restart_loops\t4\n'
      for _k in events_total spawn_events launch_events launch_accepted launch_vetoed launch_unavailable launch_throttled launch_screen_off policy_hints hints_accepted hints_vetoed ledger_events events_dropped_total ipc_cpu_ms ipc_wakeups; do
        printf 'D\tzygisk_observer\t%s\t%s\n' "$_k" "$_base"
      done
    } > "$_file"
  }
  _set_counter() {
    awk -F '\t' -v OFS='\t' -v key="$2" -v value="$3" '$3 == key { $4=value } { print }' "$1" > "$1.tmp"
    mv "$1.tmp" "$1"
  }
  _snap "$CAP/zygisk_observer_start.tsv" waiting 10
  _snap "$CAP/zygisk_observer_latest.tsv" connected 15
  out="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP")"
  zy="$(printf '%s\n' "$out" | awk -F '\t' '$1 == "zygisk"')"
  printf '%s\n' "$zy" | grep $'^zygisk\tstate=connected\tstart_state=waiting\tcoverage=start_latest' >/dev/null || fail "capture verdict missing: $zy"
  printf '%s\n' "$zy" | grep $'events_total_delta=5' >/dev/null || fail 'event delta missing'
  printf '%s\n' "$zy" | grep $'launch_accepted_delta=5' >/dev/null || fail 'launch delta missing'
  printf '%s\n' "$zy" | grep $'launch_vetoed_delta=5' >/dev/null && printf '%s\n' "$zy" | grep $'launch_unavailable_delta=5' >/dev/null && printf '%s\n' "$zy" | grep $'launch_throttled_delta=5' >/dev/null && printf '%s\n' "$zy" | grep $'launch_screen_off_delta=5' >/dev/null || fail 'cold-start outcome deltas missing'
  printf '%s\n' "$zy" | grep $'memory_kb=2222' >/dev/null && printf '%s\n' "$zy" | grep $'ledger_top_screen_off=com.example.sync 17/3' >/dev/null && printf '%s\n' "$zy" | grep $'ledger_restart_loops=4' >/dev/null || fail 'ledger diagnostics missing'
  printf '%s\n' "$zy" | grep $'ipc_cpu_ms_delta=5' >/dev/null || fail 'IPC delta missing'
  printf '%s\n' "$zy" | grep $'deltas=available' >/dev/null || fail 'valid deltas not acknowledged'
  # Governor-side action evidence comes only from the state blocks already present in
  # before/after snapshots. Decoys outside that block must never enter the projection.
  cat > "$CAP/before.txt" <<'EOF_GOV_BEFORE'
===== before =====
zygisk_launch_accepted=999
--- state (key=value) ---
zygisk_launch_accepted=10
zygisk_launch_vetoed=2
zygisk_refresh_accepted=7
zygisk_refresh_vetoed=1
unlock_cold_lifts=4
unlock_cold_extends=3
unlock_cold_long=2
unlock_cold_trims=1
unrelated_counter=500
--- end state ---
unlock_cold_lifts=999
EOF_GOV_BEFORE
  cat > "$CAP/after.txt" <<'EOF_GOV_AFTER'
===== after =====
--- state (key=value) ---
zygisk_launch_accepted=15
zygisk_launch_vetoed=4
zygisk_refresh_accepted=10
zygisk_refresh_vetoed=2
unlock_cold_lifts=7
unlock_cold_extends=5
unlock_cold_long=4
unlock_cold_trims=2
--- end state ---
EOF_GOV_AFTER
  gov="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP" | awk -F '\t' '$1 == "zygov"')"
  printf '%s\n' "$gov" | grep $'^zygov\tcoverage=start_latest' >/dev/null || fail "governor coverage missing: $gov"
  for field in zygisk_launch_accepted_delta=5 zygisk_launch_vetoed_delta=2 zygisk_refresh_accepted_delta=3 zygisk_refresh_vetoed_delta=1 unlock_cold_lifts_delta=3 unlock_cold_extends_delta=2 unlock_cold_long_delta=2 unlock_cold_trims_delta=1 deltas=available; do
    printf '%s\n' "$gov" | grep "	$field" >/dev/null || fail "governor action projection: $field: $gov"
  done
  ! printf '%s\n' "$gov" | grep '999\|unrelated_counter' >/dev/null || fail 'state-block allowlist leaked decoy evidence'
  # A capture zipped while the recorder still runs has no after.txt yet: the newest hourly
  # snapshot is its latest point, as it already is for the Smart counters.
  mv "$CAP/after.txt" "$CAP/after.hold"
  cp "$CAP/after.hold" "$CAP/snapshot_1794000100.txt"
  sed 's/^zygisk_launch_accepted=15$/zygisk_launch_accepted=12/' "$CAP/after.hold" > "$CAP/snapshot_1794000000.txt"
  gov="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP" | awk -F '\t' '$1 == "zygov"')"
  printf '%s\n' "$gov" | grep $'^zygov\tcoverage=start_latest' >/dev/null && printf '%s\n' "$gov" | grep $'\tzygisk_launch_accepted_delta=5\t' >/dev/null \
    || fail "a live export without after.txt did not read the newest snapshot: $gov"
  rm -f "$CAP"/snapshot_*.txt; mv "$CAP/after.hold" "$CAP/after.txt"
  sed -i 's/^unlock_cold_lifts=7$/unlock_cold_lifts=3/' "$CAP/after.txt"
  gov="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP" | awk -F '\t' '$1 == "zygov"')"
  for k in zygisk_launch_accepted zygisk_launch_vetoed zygisk_refresh_accepted zygisk_refresh_vetoed unlock_cold_lifts unlock_cold_extends unlock_cold_long unlock_cold_trims; do
    printf '%s\n' "$gov" | grep "	${k}_delta=unknown" >/dev/null || fail "governor reset invented $k: $gov"
  done
  printf '%s\n' "$gov" | grep $'deltas=counter_reset_or_restart' >/dev/null || fail 'governor reset was not named'
  rm "$CAP/before.txt"
  gov="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP" | awk -F '\t' '$1 == "zygov"')"
  printf '%s\n' "$gov" | grep $'coverage=latest_only' >/dev/null && printf '%s\n' "$gov" | grep $'unlock_cold_lifts_latest=3' >/dev/null && printf '%s\n' "$gov" | grep $'unlock_cold_lifts_delta=unknown' >/dev/null || fail "single governor snapshot was not bounded: $gov"
  rm "$CAP/after.txt"
  # SM8750 field shape: an outcome decreased across a companion restart while the total
  # stayed at ten and accepted rose. No cold-start delta is comparable in that window;
  # independent spawn activity remains a valid monotonic counter.
  _snap "$CAP/zygisk_observer_start.tsv" confirmed 0
  _snap "$CAP/zygisk_observer_latest.tsv" confirmed 0
  for pair in 'launch_events 10' 'launch_accepted 8' 'launch_vetoed 0' 'launch_unavailable 2' 'launch_throttled 0' 'spawn_events 92'; do
    set -- $pair; _set_counter "$CAP/zygisk_observer_start.tsv" "$1" "$2"
  done
  for pair in 'launch_events 10' 'launch_accepted 9' 'launch_vetoed 0' 'launch_unavailable 1' 'launch_throttled 0' 'spawn_events 102'; do
    set -- $pair; _set_counter "$CAP/zygisk_observer_latest.tsv" "$1" "$2"
  done
  zy="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP" | awk -F '\t' '$1 == "zygisk"')"
  for k in launch_events launch_accepted launch_vetoed launch_unavailable launch_throttled launch_screen_off; do
    printf '%s\n' "$zy" | grep "	${k}_delta=unknown" >/dev/null || fail "reset launch family invented $k: $zy"
  done
  printf '%s\n' "$zy" | grep $'spawn_events_delta=10' >/dev/null || fail 'an independent monotonic spawn counter was discarded'
  printf '%s\n' "$zy" | grep $'deltas=counter_reset_or_restart' >/dev/null || fail 'partial cold-start reset was not named'
  _snap "$CAP/zygisk_observer_start.tsv" waiting 10
  _snap "$CAP/zygisk_observer_latest.tsv" connected 4
  zy="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP" | awk -F '\t' '$1 == "zygisk"')"
  printf '%s\n' "$zy" | grep $'events_total_delta=unknown' >/dev/null || fail 'counter reset invented a delta'
  printf '%s\n' "$zy" | grep $'deltas=counter_reset_or_restart' >/dev/null || fail 'counter reset was not named'
  rm "$CAP/zygisk_observer_start.tsv"
  zy="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP" | awk -F '\t' '$1 == "zygisk"')"
  printf '%s\n' "$zy" | grep $'coverage=latest_only' >/dev/null || fail 'single snapshot not bounded'
  printf '%s\n' "$zy" | grep $'events_total_delta=unknown' >/dev/null || fail 'single snapshot invented a delta'
  rm "$CAP/zygisk_observer_latest.tsv"
  legacy="$(ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/state" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP")"
  ! printf '%s\n' "$legacy" | grep '^zygisk' >/dev/null || fail 'legacy capture gained fake Zygisk evidence'
  ! printf '%s\n' "$legacy" | grep '^zygov' >/dev/null || fail 'legacy capture gained fake Governor action evidence'
  echo 'PASS observer capture digest: companion/Governor start/latest verdicts, newest hourly snapshot for a live export, monotonic deltas, full-family resets, single-snapshot and legacy-capture honesty'
)

t_zygisk_link_runtime() (
  # fix286: one engine. The REAL runtime/asb_zygisk_link.sh joins LSPosed's scope (through the
  # same "asb --lspd modules" reader asbdiag uses), Android's launch log and the guard/ART/
  # protection files. It writes the launch classes the companion reads - parsed here by the
  # native parser itself, so a name the native side would refuse can never invalidate the file
  # - writes them only when they change, withdraws them with the cold-start lift, keeps the
  # list of LSPosed module apps the guard never restricts, and reports one row per app.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk link: $*" >&2; exit 1; }
  S="$ROOT/runtime/asb_zygisk_link.sh"
  sh -n "$S" || fail syntax
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/mod/config" "$T/mod/zygisk" "$T/mod/runtime" "$T/asb/zygisk_observer" "$T/run" "$T/lspd/config" "$T/bin" "$T/tmp" \
    "$T/mods/zygisk_lsposed/zygisk" "$T/mods/other_x/zygisk" "$T/mods/sym_only/zygisk" "$T/mods/plain" "$T/mods/AutoSystemBoost/zygisk"
  cp "$ROOT/runtime/asb_zygisk_aot.sh" "$T/mod/runtime/"
  printf 'zygisk_enabled=1\nzygisk_launch=1\nzygisk_ledger=1\n' > "$T/mod/config/governor.conf"
  : > "$T/lspd/config/modules_config.db"
  cat > "$T/bin/asb" <<'SH'
#!/bin/sh
[ "$1" = --lspd ] && [ "$2" = modules ] || exit 1
cat "$ZL_T/lspd.out"
SH
  cat > "$T/bin/logcat" <<'SH'
#!/bin/sh
case "$*" in *"-b events"*) cat "$ZL_T/events" 2>/dev/null ;; esac
SH
  cat > "$T/bin/pm" <<'SH'
#!/bin/sh
[ "$1 $2 $3" = "list packages -3" ] && printf 'package:com.luckyzyx.luckytool\npackage:com.example.plainapp\n'
exit 0
SH
  chmod +x "$T/bin/"*
  cat > "$T/lspd.out" <<'E'
format=v1
module|com.luckyzyx.luckytool|1|x
module|it.dhd.oxygencustomizer|1|x
module|com.off.mod|0|x
scope|com.luckyzyx.luckytool|com.android.systemui|0
scope|com.luckyzyx.luckytool|android|0
scope|com.luckyzyx.luckytool|system|0
scope|com.luckyzyx.luckytool|com.example.hooked|0
scope|it.dhd.oxygencustomizer|com.android.systemui|0
scope|it.dhd.oxygencustomizer|com.example.hooked|0
scope|it.dhd.oxygencustomizer|com.example.hookedfast|0
scope|com.luckyzyx.luckytool|com.example.hookedfast|0
scope|com.off.mod|com.example.offonly|0
scope|com.luckyzyx.luckytool|com.example.hookednolaunch|0
scope|it.dhd.oxygencustomizer|com.example.hookedmid|0
E
  now=1730000000
  { for i in 1 2 3 4; do echo "$((now+i))|com.example.slowapp|$((1200+i*10))|1"; done
    for i in 1 2 3; do echo "$((now+10+i))|com.example.fastapp|$((300+i))|1"; done
    for i in 1 2 3; do echo "$((now+20+i))|com.example.midapp|700|1"; done
    for i in 1 2 3; do echo "$((now+30+i))|com.example.hookedfast|350|1"; done
    echo "$((now+40))|com.example.hooked|1300|1"; echo "$((now+41))|com.example.hooked|200|0"
    for i in 1 2 3; do echo "$((now+50+i))|com.android.settings|1500|1"; done
    for i in 1 2 3; do echo "$((now+60+i))|com.example.offonly|500|1"; done
    for i in 1 2 3; do echo "$((now+65+i))|com.example.hookedmid|800|1"; done
  } > "$T/asb/zygisk_aot_launch"
  printf 'b boot-1 %s\ncom.example.slowapp 30 20 4 0 0 0\n' "$now" > "$T/asb/zygisk_guard_hist"
  printf 'com.example.midapp|default|default|%s|7|loop|7|0\n' "$now" > "$T/asb/zygisk_guard_active"
  printf 'com.example.fastapp|4|verify|install|%s|0|-|0|-\n' "$now" > "$T/asb/zygisk_aot_apps"
  printf 'com.example.midapp|1|2\n' > "$T/asb/notif_fix"
  printf 'name=Zygisk - LSPosed\n' > "$T/mods/zygisk_lsposed/module.prop"; : > "$T/mods/zygisk_lsposed/zygisk/arm64-v8a.so"
  printf 'name=★ . ★\n' > "$T/mods/sym_only/module.prop"; : > "$T/mods/sym_only/zygisk/arm64-v8a.so"
  printf 'name=Other `x`;$(id)\n' > "$T/mods/other_x/module.prop"; : > "$T/mods/other_x/zygisk/arm64-v8a.so"; : > "$T/mods/other_x/disable"
  : > "$T/mods/AutoSystemBoost/zygisk/arm64-v8a.so"
  printf 'zygisk_launch_long=4\nzygisk_launch_short=2\nunlock_cold_long=3\nunlock_cold_trims=1\nzygisk_launch_accepted=20\n' > "$T/gstate"
  printf 'Z\tevents_total\t3\nZ\tlaunch_long\t5\nZ\tlaunch_short\t3\nZ\tdenylist_spawns\t7\nZ\tclasses_loaded\t1\n' > "$T/run/state.arm64-v8a.tsv"
  run() { PATH="$T/bin:$PATH" ZL_T="$T" MODDIR="$T/mod" ASB_ZL_DIR="$T/asb" ASB_ZYGISK_RUN_DIR="$T/run" ASB_LSPD_DIR="$T/lspd" \
    ASB_GOV_BIN="$T/bin/asb" ASB_ZL_MODULES="$T/mods" ASB_ZL_GOV_STATE="$T/gstate" ASB_ZL_TMP="$T/tmp" ASB_DOZE_KEEP="$T/asb/keep" sh "$S" "$@"; }
  out="$(run classes)"; [ "$out" = 'result=written slow=1 fast=2' ] || fail "classes: $out"
  C="$T/mod/zygisk/classes"
  [ "$(stat -c %a "$C")" = 600 ] || fail "launch classes are not root-only: $(stat -c %a "$C")"
  [ "$(cat "$C")" = "$(printf 'v=1\nslow=com.example.slowapp\nfast=com.example.fastapp\nfast=com.example.hookedfast')" ] \
    || fail "classes file: $(cat "$C")"
  grep -q 'systemui\|android$\|=system$\|settings\|offonly\|midapp\|hookednolaunch' "$C" && fail 'a protected, unhooked-by-enabled, usual or never-measured hooked app was classed'
  [ "$(cat "$T/asb/zygisk_lsposed_modules")" = "$(printf 'com.luckyzyx.luckytool\nit.dhd.oxygencustomizer')" ] || fail "module list: $(cat "$T/asb/zygisk_lsposed_modules")"
  if command -v g++ >/dev/null 2>&1; then
    cat > "$T/p.cpp" <<'CPP'
#include "asb_observer_protocol.h"
#include <cassert>
#include <fstream>
#include <iostream>
#include <sstream>
int main(int, char **argv) {
  std::ifstream f(argv[1]); std::stringstream b; b << f.rdbuf(); const std::string t = b.str();
  static AsbObserverClasses c;
  assert(asb_observer_classes_parse(t.data(), t.size(), c) && c.slow == 1 && c.fast == 2);
  assert(c.lookup("com.example.slowapp") == ASB_LAUNCH_LONG && c.lookup("com.example.hookedfast") == ASB_LAUNCH_SHORT);
  std::cout << "parsed\n";
}
CPP
    g++ -std=c++17 -Wall -Wextra -Werror -I"$ROOT/src/zygisk" "$T/p.cpp" -o "$T/p" || fail 'parser fixture build'
    [ "$("$T/p" "$C")" = parsed ] || fail 'the native parser refused the generated classes'
    # V67: one name the native side denies makes the whole file invalid. On the owner's phone the
    # root manager com.sukisu.nova, opened often, switched every launch class off. Every name of the
    # native list is refused by the shell too; the names are read from the header itself.
    _names="$(sed -n '/^inline bool asb_observer_package_denied/,/^}/p' "$ROOT/src/zygisk/asb_observer_protocol.h" | sed -n '/exact\[\]/,/};/p; /prefixes\[\]/,/};/p' | grep -o '"[^"]*"' | tr -d '"')"
    [ "$(printf '%s\n' "$_names" | wc -l)" -ge 20 ] || fail "native deny list not read: $_names"
    for _n in $_names; do case "$_n" in *.) _n="${_n}x.app" ;; esac
      [ -z "$(echo "$_n" | awk "$(sed -n "/^NAMEOK='/,/^'/p" "$S" | sed "1s/^NAMEOK='//; \$d")"' ok($1) { print }')" ] || fail "the shell lets $_n into the classes, the native parser refuses the whole file for it"
    done
  fi
  m0="$(stat -c %Y.%i "$C")"; chmod 644 "$C"; sleep 1
  out="$(run classes)"; [ "$out" = 'result=unchanged slow=1 fast=2' ] && [ "$(stat -c %Y.%i "$C")" = "$m0" ] || fail "an unchanged pass rewrote the file: $out"
  [ "$(stat -c %a "$C")" = 600 ] || fail 'an unchanged pass kept legacy world-readable classes'
  ls "$T/asb" | grep 'zygisk_link\.' >/dev/null && fail "temporary files left: $(ls "$T/asb")"
  st="$(run status)"
  for want in version=1 classes=on classes_slow=1 classes_fast=2 comp_state=1 comp_supported=1 comp_long=5 comp_short=3 comp_classes_loaded=1 \
      denylist_spawns=7 gov_launch=20 gov_long=4 gov_short=2 gov_cold_long=3 gov_trims=1 lsposed=1 lsposed_modules=2 lsposed_apps=5 lsposed_system=1 lsposed_sysui=2 \
      'zmod|other_x|0|Other x(id)' 'zmod|sym_only|1|sym_only' 'zmod|zygisk_lsposed|1|Zygisk - LSPosed' 'cmp|575|2|700|5'; do
    printf '%s\n' "$st" | grep -xF "$want" >/dev/null || fail "status lacks '$want': $st"
  done
  printf '%s\n' "$st" | grep 'AutoSystemBoost' >/dev/null && fail 'ASB listed itself among other Zygisk modules'
  printf '%s\n' "$st" | grep -xF 'app|com.example.midapp|normal|normal|measured|3|700|0|-|3|-1|loop|-|notif|0' >/dev/null || fail "guarded + protected row: $st"
  printf '%s\n' "$st" | grep -xF 'app|com.example.slowapp|slow|slow|measured|4|1225|0|-|4|46|-|-|-|0' >/dev/null || fail "slow row with background history: $st"
  printf '%s\n' "$st" | grep -xF 'app|com.example.fastapp|fast|fast|measured|3|302|0|-|3|-1|-|verify|-|0' >/dev/null || fail "fast row with ART: $st"
  printf '%s\n' "$st" | grep -xF 'app|com.example.hooked|normal|normal|hooks|1|1300|2|it.dhd.oxygencustomizer,com.luckyzyx.luckytool|2|-1|-|-|-|0' >/dev/null \
    || printf '%s\n' "$st" | grep -xF 'app|com.example.hooked|normal|normal|hooks|1|1300|2|com.luckyzyx.luckytool,it.dhd.oxygencustomizer|2|-1|-|-|-|0' >/dev/null || fail "one hooked slow launch must keep the normal lift: $st"
  printf '%s\n' "$st" | grep '^app|com.example.hookednolaunch|' >/dev/null && fail "fix287: a hooked app never opened is listed or classed: $st"
  printf '%s\n' "$st" | grep -xF 'app|com.android.settings|normal|normal|excluded|3|1500|0|-|3|-1|-|-|-|0' >/dev/null || fail "excluded row: $st"
  printf '%s\n' "$st" | grep -xF 'app|com.example.hookedmid|normal|normal|measured|3|800|1|it.dhd.oxygencustomizer|3|-1|-|-|-|0' >/dev/null || fail "measured beats hooks: $st"
  printf '%s\n' "$st" | awk -F'|' '$1 == "app" && NF != 15 { exit 1 }' || fail 'an app row is not 15 fields'
  [ "$(printf '%s\n' "$st" | sed -n '/^app|/{p;q}' | cut -d'|' -f2)" = com.example.slowapp ] || fail "rows not ordered by action, then use: $st"
  ASB_ZL_ROWS=2 run status | grep -c '^app|' | grep -qx 2 || fail 'row cap ignored'
  ls "$T/tmp" | grep . >/dev/null && fail "status left temporary files: $(ls "$T/tmp")"
  # fix321: hooks remain context, not an evidence shortcut. The same app earns the long
  # class only after the ordinary three-sample measured median is available.
  printf '%s\n' "$((now+42))|com.example.hooked|1250|1" "$((now+43))|com.example.hooked|1200|1" >> "$T/asb/zygisk_aot_launch"
  out="$(run classes)"; [ "$out" = 'result=written slow=2 fast=2' ] || fail "measured hooked app was not promoted: $out"
  grep -qx 'slow=com.example.hooked' "$C" || fail "three slow hooked launches did not produce the measured class"
  run status | grep -E '^app\|com\.example\.hooked\|slow\|slow\|measured\|3\|1250\|2\|' >/dev/null || fail "promoted hooked row is not measured: $(run status | grep hooked)"
  printf 'v=1\nslow=com.example.oldstale\n' > "$C"
  run status | grep -xF 'app|com.example.oldstale|slow|normal|-|0|0|0|-|0|-1|-|-|-|0' >/dev/null || fail "a class in effect without evidence is not shown as changing: $(run status | grep oldstale)"
  printf '%s\n' "$((now+70)).100  1000  1500 I am_proc_start: [0,4001,10201,com.example.newapp,next-top-activity,{com.example.newapp/.Main}]" \
    "$((now+70)).600  1000  1500 I wm_activity_launch_time: [0,111,com.example.newapp/.Main,1500]" > "$T/events"
  run classes --no-scan >/dev/null
  grep -q "|com.example.newapp|" "$T/asb/zygisk_aot_launch" && fail 'the boot-time pass read the log'
  run classes >/dev/null
  grep -q "|com.example.newapp|1500|1" "$T/asb/zygisk_aot_launch" || fail 'without ART the classes pass did not read the launch log'
  [ ! -e "$T/asb/zygisk_aot" ] && [ ! -e "$T/asb/zygisk_aot_apps.new" ] || fail 'the scan enabled or ran ART'
  sed -i 's/^zygisk_launch=1/zygisk_launch=0/' "$T/mod/config/governor.conf"
  out="$(run classes)"; [ "$out" = 'result=absent slow=0 fast=0' ] && [ ! -e "$C" ] || fail "classes survived the lift being switched off: $out"
  [ -s "$T/asb/zygisk_lsposed_modules" ] || fail 'the guard lost the module list with the lift off'
  run status | grep -x 'classes=absent' >/dev/null || fail 'status after withdraw'
  sed -i 's/^zygisk_launch=0/zygisk_launch=1/' "$T/mod/config/governor.conf"; : > "$T/asb/zygisk_observer/disable"
  out="$(run classes)"; [ "$out" = 'result=absent slow=0 fast=0' ] || fail "safe mode kept classes: $out"
  rm -f "$T/asb/zygisk_observer/disable"
  printf 'format=v1\nmodule|com.luckyzyx.luckytool|0|x\n' > "$T/lspd.out"
  run classes >/dev/null; [ ! -e "$T/asb/zygisk_lsposed_modules" ] || fail 'a disabled module stayed protected'
  printf 'format=v1\nmodule|com.luckyzyx.luckytool|1|x\n' > "$T/lspd.out"; run classes >/dev/null
  # The guard never restricts an enabled LSPosed module app; another user app is not protected by it.
  : > "$T/asb/zygisk_guard"
  g() { PATH="$T/bin:$PATH" MODDIR="$T/mod" ASB_ZG_DIR="$T/asb" ASB_ZG_TMP="$T/tmp" ASB_ZYGISK_RUN_DIR="$T/run" ASB_DOZE_KEEP="$T/asb/keep" sh "$ROOT/runtime/asb_zygisk_guard.sh" "$@"; }
  [ "$(g ghost-restrict com.luckyzyx.luckytool)" = result=protected ] || fail 'the guard would restrict an LSPosed module app'
  [ "$(g ghost-restrict com.example.plainapp)" != result=protected ] || fail 'the module list protected an ordinary app'
  out="$(run restore-all)"; [ "$out" = result=removed ] && [ ! -e "$T/asb/zygisk_lsposed_modules" ] || fail "restore-all: $out"
  # Wiring: the policy sync builds or withdraws the classes, the service refreshes them, the
  # uninstaller removes them, the workflows ship the script, asbdiag and the page show it.
  grep -q 'asb_zygisk_link.sh" classes --no-scan' "$ROOT/runtime/asb_zygisk.sh" && grep -q '_zygisk_classes$' "$ROOT/runtime/asb_zygisk.sh" && grep -q 'rm -f "$POLICY" "$POLICY.tmp" "$CLASSES" "$CLASSES.tmp"' "$ROOT/runtime/asb_zygisk.sh" || fail 'sync does not drive the classes'
  grep -q 'asb_zygisk_link.sh" classes' "$ROOT/service.sh" || fail 'no periodic refresh'
  grep -q 'asb_zygisk_link.sh" restore-all' "$ROOT/uninstall.sh" || fail 'uninstall does not clean up'
  grep -q 'runtime/asb_zygisk_link.sh' "$ROOT/.github/workflows/build-test.yml" && grep -q 'runtime/asb_zygisk_link.sh' "$ROOT/.github/workflows/build-release.yml" || fail 'not in the workflow file lists'
  grep -q 'grep -qxF "$1" "$LSPMOD"' "$ROOT/runtime/asb_zygisk_guard.sh" || fail 'guard protection missing'
  grep -q 'link_class :' "$ROOT/tools/asb_diag.sh" && cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag does not show it'
  grep -Fq "engine.appendChild(lsp); body.appendChild(engine);" "$ROOT/webroot/index.html" || fail 'the Zygisk page does not show it'
  echo 'PASS zygisk link: classes from LSPosed scope and measured cold starts, accepted by the native parser, written only on change, withdrawn with the lift or safe mode, LSPosed module apps protected from the guard, per-app evidence'
)

t_zygisk_link_ui_runtime() (
  # fix286: the page parses the engine status defensively and says what each app gets.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk link UI: $*" >&2; exit 1; }
  command -v node >/dev/null 2>&1 || { echo 'SKIP zygisk link UI: no node'; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  H="$ROOT/webroot/index.html"
  {
    echo "const T = (k, d) => d;"
    for fn in dozePkgOk zygiskLinkParse zygiskLinkAppValue; do sed -n "/^function $fn(/,/^}/p" "$H"; done
    cat <<'JS'
let bad = 0; const chk = (c, m) => { if (!c) { console.log('FAIL ' + m); bad++; } };
const out = [
  'version=1', 'launch=1', 'classes=on', 'classes_slow=3', 'comp_supported=0', 'comp_state=1', 'gov_long=-',
  'zmod|zygisk_lsposed|1|Zygisk - LSPosed', 'zmod|bad id;|1|x', 'zmod|other_x|0|Other <b>x</b>',
  'cmp|1192|2|700|3',
  'app|com.example.slowapp|slow|slow|measured|4|1225|0|-|4|46|-|-|-|0',
  'app|com.example.hooked|slow|fast|hooks|1|900|5|com.a.mod,com.b.mod,com.c.mod|2|-1|loop|speed-profile|notif|0',
  'app|com.luckyzyx.luckytool|normal|normal|-|0|0|0|-|1|-1|-|-|keep|1',
  'app|com.android.settings|normal|slow|excluded|3|1500|0|-|3|-1|-|-|-|0',
  'app|bad pkg|slow|slow|measured|4|1|0|-|4|0|-|-|-|0', 'app|com.x.y|slow|slow|measured|4',
  'classes_at=$(id)'
].join('\n');
const g = zygiskLinkParse(out);
chk(g.ok && g.kv.classes === 'on' && g.kv.comp_supported === '0' && g.kv.gov_long === '-' && !('classes_at' in g.kv), 'kv: ' + JSON.stringify(g.kv));
chk(g.apps.length === 4, 'unsafe rows rejected: ' + g.apps.length);
chk(g.zmods.length === 2 && g.zmods[1].name === 'Other bxb' && !g.zmods[1].on, 'module names sanitized: ' + JSON.stringify(g.zmods));
chk(g.cmp && g.cmp.hooked === 1192 && g.cmp.plainN === 3, 'cmp');
const nm = p => ({ 'com.a.mod': 'Mod A' })[p] || p;
const v0 = zygiskLinkAppValue(g.apps[0], nm);
chk(v0 === 'slow start · median 1225 ms over 4', 'slow app: ' + v0);
const v1 = zygiskLinkAppValue(g.apps[1], nm);
chk(/^slow start · 1 of 3 cold starts measured · next update: fast start · LSPosed: Mod A, com\.b\.mod, com\.c\.mod \+2 · background restricted · ART speed.profile · notification fix$/.test(v1), 'hooked app: ' + v1);
chk(/LSPosed module, never restricted/.test(zygiskLinkAppValue(g.apps[2], nm)) && /Doze keep list/.test(zygiskLinkAppValue(g.apps[2], nm)), 'module app');
const v3 = zygiskLinkAppValue(g.apps[3], nm);
chk(v3 === 'usual start · protected system app, never classed', 'excluded app: ' + v3);
// Launch classes off: no "next update" promise, the measured facts stay.
const v1off = zygiskLinkAppValue(g.apps[1], nm, false);
chk(!/next update/.test(v1off) && /1 of 3 cold starts measured/.test(v1off), 'classes off still promises a class: ' + v1off);
chk(!/%[0-9s]/.test(v0 + v1 + v3), 'placeholder left');
process.exit(bad ? 1 : 0);
JS
  } > "$T/l.js"
  node "$T/l.js" || fail 'parser/value assertions'
  # V68: the classes are built before the clock is set; the page said "built at 17:48" of 1970.
  grep -qF 'clock(+kv.classes_at > 1e9 ? +kv.classes_at : 0)' "$H" || fail 'a build time from before the clock was set is shown as real'
  echo 'PASS zygisk link UI: defensive parse, sanitized module names, per-app value text'
)

t_zygisk_package_list_complete_runtime() (
# dev48: the Device diagnostics collector cut every value at 600 characters, and the allowlist
# is one value: the owner's 64 apps ended mid-name ("...,com.paypal."). That page also renders
# the manual allowlist editor, so Save could have written the cut list and dropped the rest.
# The list is now emitted whole (package characters only) and the editor refuses to save a
# list that does not match its own count.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL zygisk package list: $*" >&2; exit 1; }
mkdir -p "$T/m/runtime" "$T/m/config" "$T/data/asb/zygisk_observer" "$T/proc"
cp "$ROOT/runtime/asb_zygisk_info.sh" "$T/m/runtime/"
printf 'zygisk_enabled=1\nzygisk_mode=observer\n' > "$T/m/config/governor.conf"
cat > "$T/m/runtime/asb_zygisk.sh" <<'Z'
#!/bin/sh
[ "$1" = list ] || exit 0
i=0; while [ "$i" -lt 64 ]; do printf 'com.example.longvendorname.application%02d\n' "$i"; i=$((i + 1)); done
Z
{
  sed -n '/^_clean() {$/,/^}$/p' "$ROOT/tools/asb_device_info.sh"
  sed -n '/^_emit() {$/,/^}$/p' "$ROOT/tools/asb_device_info.sh"
  printf '%s\n' '_read() { [ -r "$1" ] && cat "$1" 2>/dev/null; }'
  printf '%s\n' ". \"\$MODDIR/runtime/asb_zygisk_info.sh\"" '_asb_zygisk_info'
} > "$T/run.sh"
grep -q 'cut -c1-600' "$T/run.sh" || fail 'collector value cap not found; the test no longer models the device page'
OUT="$(MODDIR="$T/m" PROC="$T/proc" DATA="$T/data" sh "$T/run.sh" 2>/dev/null)"
LIST="$(printf '%s\n' "$OUT" | awk -F'\t' '$2 == "zygisk_observer" && $3 == "enabled_package_list" { print $4 }')"
N="$(printf '%s\n' "$OUT" | awk -F'\t' '$2 == "zygisk_observer" && $3 == "enabled_packages" { print $4 }')"
[ "$N" = 64 ] || fail "package count: $N"
[ "$(printf '%s' "$LIST" | tr ',' '\n' | grep -c '^com\.example\.longvendorname\.application[0-9][0-9]$')" -eq 64 ] || fail "list cut or damaged: ${#LIST} chars"
[ "${#LIST}" -gt 600 ] || fail 'the fixture does not exceed the old cap'
H="$ROOT/webroot/index.html"
grep -Fq "const incomplete = isFinite(counted) && counted !== listed;" "$H" && grep -Fq "if (incomplete) { save.disabled = true; input.setAttribute('readonly', 'readonly'); }" "$H" \
  || fail 'the editor can still save a list that does not match its count'
grep -Fq "'dev_zygisk_list_incomplete'" "$H" || fail 'an incomplete list is not explained'
echo "PASS zygisk package list: 64 long names survive the 600-character collector cap whole, and the editor never saves a list that disagrees with its count"
)

t_screenshot_observer_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
command -v g++ >/dev/null 2>&1 || { echo 'SKIP screenshot observer: no C++ compiler'; return 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/inc"
cat > "$T/inc/jni.h" <<'JNI'
#pragma once
#include <cstdint>
#include <string>
typedef int32_t jint; typedef int64_t jlong; typedef uint8_t jboolean; typedef void* jobject; typedef jobject jstring; typedef jobject jintArray; typedef jobject jobjectArray;
struct JNINativeMethod { const char* name; const char* signature; void* fnPtr; };
extern std::string g_package;
struct JNIEnv { const char* GetStringUTFChars(jstring,void*) {return g_package.c_str();} void ReleaseStringUTFChars(jstring,const char*) {} bool ExceptionCheck(){return false;} void ExceptionClear(){} };
JNI
cat > "$T/test.cpp" <<'CPP'
#include <string>
std::string g_package, wifi_path, dex_path, screen_path, safe_path, disable_path, observer_path;
#define ASB_SCREENSHOT_POLICY_ABS (screen_path.c_str())
#define ASB_WIFI_VIEW_POLICY_ABS (wifi_path.c_str())
#define ASB_WIFI_VIEW_DEX_ABS (dex_path.c_str())
#define ASB_SCREENSHOT_SAFE_MODE (safe_path.c_str())
#define ASB_SCREENSHOT_ZYGISK_DISABLE (disable_path.c_str())
#define ASB_ZYGISK_POLICY_ABS (observer_path.c_str())
// Tests run as root, which no file mode stops: paths under g_deny answer EACCES here.
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <unistd.h>
static std::string g_deny, g_moddir;
static bool denied(const char *p){ if(g_deny.empty()||std::strncmp(p,g_deny.c_str(),g_deny.size())) return false; errno=EACCES; return true; }
static int t_access(const char *p,int m){ return denied(p) ? -1 : access(p,m); }
static int t_open(const char *p,int f,int m=0){ return denied(p) ? -1 : open(p,f,m); }
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/un.h>
#include <atomic>
#include <map>
#include <mutex>
#include <set>
#include <thread>
#include <vector>
#define access t_access
#define open t_open
#include "asb_observer.cpp"
#undef access
#undef open
#include <cassert>
#include <fstream>
static int unloads=0, installs=0; static bool install_ok=true;
bool asb_screenshot_install(zygisk::Api *,JNIEnv *) { ++installs; return install_ok; }
static int views=0; static std::string g_dex;
bool asb_wifi_view_install(JNIEnv *, const std::string &dex) { ++views; g_dex=dex; return true; }
static zygisk::internal::module_abi *abi=nullptr;
static bool reg(zygisk::internal::api_table *,zygisk::internal::module_abi *a){abi=a;return true;}
static void option(void *,zygisk::Option o){ if(o==zygisk::DLCLOSE_MODULE_LIBRARY) ++unloads; }
static int moddir(void *){return g_moddir.empty()?-1:open(g_moddir.c_str(),O_RDONLY|O_DIRECTORY);}
static long syscr(){ char b[512]; const int fd=open("/proc/self/io",O_RDONLY|O_CLOEXEC); if(fd<0) return -1;
  const ssize_t n=read(fd,b,sizeof(b)-1); close(fd); if(n<=0) return -1; b[n]=0;
  const char *p=std::strstr(b,"syscr: "); return p?std::strtol(p+7,nullptr,10):-1; }
int main(int argc,char **argv) {
  assert(argc==2); const std::string d=argv[1]; screen_path=d+"/screen"; wifi_path=d+"/wifi"; dex_path=d+"/dex"; safe_path=d+"/safe"; disable_path=d+"/disabled"; observer_path=d+"/observer";
  zygisk::internal::api_table host{};host.registerModule=reg;host.setOption=option;host.getModuleDir=moddir;
  JNIEnv env;zygisk_module_entry(&host,&env);assert(abi);
  jint uid=10123,gid=10123,flags=0,mount=0;jintArray gids=nullptr;jobjectArray rlimits=nullptr;
  jstring se=nullptr,name=reinterpret_cast<jstring>(1),isa=nullptr,dir=nullptr;jboolean child=0,top=0;
  zygisk::AppSpecializeArgs a{uid,gid,gids,flags,rlimits,mount,se,name,isa,dir,nullptr,&child,&top,nullptr,nullptr,nullptr,nullptr,nullptr};
  auto pre=[&]{abi->preAppSpecialize(abi->impl,&a);};auto post=[&]{abi->postAppSpecialize(abi->impl,&a);};
  g_package="org.example.one";pre();post();assert(unloads==1 && installs==0);
  {std::ofstream f(screen_path);f<<"ASB_SCREENSHOT_V1\n0|org.example.one\nEND=1\n";}
  pre();assert(unloads==1);post();assert(installs==1);
  // The policy is mapped: a selected app start adds no read() to the app's /proc/self/io.
  { const long a=syscr(), b=syscr();
    if(a>=0){ const long c=syscr(); pre(); const long e=syscr(); post(); assert(e-c==b-a && installs==2 && unloads==1); installs=1; } }
  g_package="org.example.one:player"; pre();post();assert(unloads==1 && installs==2);
  g_package="org.example.other:player"; pre();post();assert(unloads==2 && installs==2);
  // An app zygote named after a selected app's process maps to the selected base package, but
  // hooks installed in a child zygote would reach every process it forks: never installed.
  { const int u=unloads, i=installs; g_package="org.example.one:svc_zygote"; pre();post();
    assert(installs==i && unloads==u+1); unloads=u; /* keep the counts below unchanged */ }
  g_package="org.example.one"; uid=1010123;pre();post();assert(unloads==3 && installs==2);uid=10123;
  {std::ofstream f(safe_path);f<<"1";} pre();post();assert(unloads==4 && installs==2);unlink(safe_path.c_str());
  // Global Zygisk disable switch: same effect as Safe mode, nothing installed. An unreadable
  // marker (here: a path below a regular file, ENOTDIR) is unknown, not permission to hook.
  { const int u=unloads, i=installs;
    {std::ofstream f(disable_path);f<<"1";} pre();post();assert(installs==i && unloads==u+1); unlink(disable_path.c_str());
    const std::string keep=disable_path; {std::ofstream f(d+"/plainfile");f<<"x";} disable_path=d+"/plainfile/disable";
    pre();post();assert(installs==i && unloads==u+2); disable_path=keep; unloads=u;
    pre();post();assert(installs==i+1 && unloads==u); installs=i; /* re-enabled: installs again */ }
  // Current KernelSU: zygote may not search /data/adb. The absolute policy and the marker both
  // answer EACCES; the policy is read through the module directory and the hooks go in.
  { const int u=unloads, i=installs; const std::string kp=screen_path, kd=disable_path;
    g_deny=d+"/adb/"; screen_path=g_deny+"zygisk/screenshot.policy"; disable_path=g_deny+"disable"; g_moddir=d+"/mod";
    pre();post();assert(installs==i+1 && unloads==u);
    {std::ofstream f(safe_path);f<<"1";} pre();post();assert(installs==i+1 && unloads==u+1);unlink(safe_path.c_str());
    unlink((g_moddir+"/zygisk/screenshot.policy").c_str()); pre();post();assert(installs==i+1 && unloads==u+2);
    g_deny.clear(); g_moddir.clear(); screen_path=kp; disable_path=kd; unloads=u; installs=i; }
  {std::ofstream f(screen_path);f<<"ASB_SCREENSHOT_V1\n0|org.example.one\nEND=2\n";} pre();post();assert(unloads==5 && installs==2);
  {std::ofstream f(screen_path);f<<"ASB_SCREENSHOT_V1\n0|org.example.one\nEND=1\n";}
  install_ok=false;pre();post();assert(unloads==6 && installs==3);
  // Wi-Fi for chosen apps: its own list. The helper goes in once and the library is unloaded.
  assert(views==0); unlink(screen_path.c_str()); install_ok=true;
  {std::ofstream f(wifi_path);f<<"ASB_WIFI_VIEW_V1\n0|org.example.one\nEND=1\n";}
  pre();assert(unloads==7);post();assert(views==0 && installs==3);   // no helper in this build
  {std::ofstream f(dex_path);f<<"dex-bytes";}
  pre();assert(unloads==7);post();assert(views==1 && g_dex=="dex-bytes" && unloads==8 && installs==3);
  g_package="org.example.two";pre();post();assert(views==1 && unloads==9);g_package="org.example.one";
  {std::ofstream f(safe_path);f<<"1";} pre();post();assert(views==1 && unloads==10);unlink(safe_path.c_str());
  {std::ofstream f(wifi_path);f<<"ASB_SCREENSHOT_V1\n0|org.example.one\nEND=1\n";} pre();post();assert(views==1 && unloads==11);
  {std::ofstream f(wifi_path);f<<"ASB_WIFI_VIEW_V1\n0|org.example.one\nEND=1\n";}
  {std::ofstream f(screen_path);f<<"ASB_SCREENSHOT_V1\n0|org.example.one\nEND=1\n";}
  pre();post();assert(views==2 && installs==4 && unloads==11);       // both: the screenshot hook stays loaded
  { const std::string big(300*1024,'x'); std::ofstream f(dex_path);f<<big; } unlink(screen_path.c_str());
  pre();post();assert(views==2 && unloads==12);                       // an oversized helper is not used
}
CPP
mkdir -p "$T/mod/zygisk"; printf 'ASB_SCREENSHOT_V1\n0|org.example.one\nEND=1\n' > "$T/mod/zygisk/screenshot.policy"
g++ -std=c++17 -Wall -Wextra -Werror -Wno-unused-parameter -pthread -I"$T/inc" -I"$ROOT/src/zygisk" "$T/test.cpp" -o "$T/test"
"$T/test" "$T"
echo 'PASS screenshot observer: policy mapped (no counted read), opt-in app/user, safe mode, global disable switch (present or unreadable), malformed policy and failed hook; the Wi-Fi list installs its helper and unloads the library'
)

t_wifi_view_runtime() (
# Wi-Fi for chosen apps, on the real helper class with stand-in framework classes: what an app on
# mobile data sees, what a real Wi-Fi leaves alone, and that a missing member changes nothing.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
command -v javac >/dev/null 2>&1 && command -v g++ >/dev/null 2>&1 || { echo 'SKIP Wi-Fi view: no javac or C++ compiler'; return 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
F="$ROOT/tests/fixtures/wifi_view"; J="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
[ -f "$J/include/jni.h" ] || { echo 'SKIP Wi-Fi view: no jni.h'; return 0; }
sh "$F/android_stubs.sh" "$T/src"; mkdir -p "$T/src/asb" "$T/c"
cp "$ROOT/src/wifi_view/asb/WifiView.java" "$F"/*.java "$T/src/asb/"
find "$T/src" -name '*.java' > "$T/list"; javac -nowarn -d "$T/c" @"$T/list" 2> "$T/log" || { cat "$T/log"; echo 'FAIL Wi-Fi view: helper does not compile'; exit 1; }
cat > "$T/j.cpp" <<'CPP'
#include "asb_wifi_view.h"
extern "C" JNIEXPORT jboolean JNICALL Java_asb_Sim_start(JNIEnv *e, jclass, jclass h) { return asb_wifi_view::start(e, h); }
CPP
g++ -std=c++17 -shared -fPIC -Wall -Wextra -Werror -I"$J/include" -I"$J/include/linux" -I"$ROOT/src/zygisk" "$T/j.cpp" -o "$T/l.so"
java -Xcheck:jni -cp "$T/c" asb.Sim "$T/l.so" > "$T/out" 2>&1 || { cat "$T/out"; echo 'FAIL Wi-Fi view'; exit 1; }
java -Xcheck:jni -cp "$T/c" asb.Sim "$T/l.so" broken > "$T/out" 2>&1 || { cat "$T/out"; echo 'FAIL Wi-Fi view: missing member'; exit 1; }
# Its own list: same writer, separate header and files, and the build tells whether the helper is in it.
mkdir -p "$T/bin" "$T/z"; printf '#!/bin/sh\necho package:/data/app/x/base.apk\n' > "$T/bin/cmd"; chmod +x "$T/bin/cmd"; printf 'zygisk_enabled=1\n' > "$T/conf"
W() { PATH="$T/bin:$PATH" MODDIR="$ROOT" ASB_WIFI_VIEW_STATE_DIR="$T/wv" ASB_SCREENSHOT_STATE_DIR="$T/shot" ASB_SCREENSHOT_ZYGISK_DIR="$T/z" ASB_SCREENSHOT_CONF="$T/conf" \
  ASB_SCREENSHOT_SAFE_MODE="$T/safe" ASB_SCREENSHOT_ZYGISK_DISABLE="$T/off" sh "$ROOT/runtime/asb_wifi_view.sh" "$@"; }
W add 0 org.example.one | grep -q '^status=saved' || { echo 'FAIL Wi-Fi list save'; exit 1; }
[ "$(head -n 1 "$T/z/wifi_view.policy")" = ASB_WIFI_VIEW_V1 ] && [ ! -e "$T/shot" ] && [ ! -e "$T/z/screenshot.policy" ] || { echo 'FAIL Wi-Fi list mixed with the screenshot list'; exit 1; }
W status | grep -qx 'helper=0' || { echo 'FAIL missing helper not reported'; exit 1; }
echo x > "$T/z/wifi_view.dex"; W status | grep -qx 'helper=1' || { echo 'FAIL helper not reported'; exit 1; }
W remove 0 org.example.one >/dev/null; [ ! -e "$T/z/wifi_view.policy" ] || { echo 'FAIL empty Wi-Fi list left a live policy'; exit 1; }
echo 'PASS Wi-Fi view: mobile data reads as unmetered Wi-Fi in the chosen app, real Wi-Fi untouched, missing member = no change, separate list'
)
t_screenshot_parcel_hook_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
command -v g++ >/dev/null 2>&1 || { echo 'SKIP screenshot hook: no C++ compiler'; return 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
g++ -std=c++17 -Wall -Wextra -Werror -Wno-unused-parameter \
  -I"$ROOT/tests/fixtures/screenshot_jni" -I"$ROOT/src/zygisk" \
  "$ROOT/tests/fixtures/screenshot_jni/test.cpp" -o "$T/test"
"$T/test"
echo 'PASS screenshot hook: known window parcel only, mask preservation and position restoration'
)

t_screenshot_hook_matrix() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
command -v g++ >/dev/null 2>&1 || { echo 'SKIP screenshot matrix: no C++ compiler'; return 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
F="$ROOT/tests/fixtures/screenshot_jni"
g++ -std=c++17 -O1 -Wall -Wextra -Werror -Wno-unused-parameter -I"$F" -I"$ROOT/src/zygisk" "$F/matrix.cpp" -o "$T/matrix"
"$T/matrix"
# Memory and UB check of both host tests (the matrix walks real parcel bounds).
if command -v clang++ >/dev/null 2>&1; then
  for t in test matrix; do
    clang++ -std=c++17 -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all -Wno-unused-parameter \
      -I"$F" -I"$ROOT/src/zygisk" "$F/$t.cpp" -o "$T/$t.san"
    "$T/$t.san" >/dev/null
  done
else
  echo 'SKIP screenshot matrix sanitizers: no clang++'
fi
command -v python3 >/dev/null 2>&1 || { echo 'SKIP screenshot mutations: no python3'; exit 0; }
sh "$F/mutations.sh" "$ROOT"
echo 'PASS screenshot matrix: flags/mask, AOSP 35/36/37 JNI and transaction tables, parcel hygiene with binder objects, partial registration, unrestricted A/B identical, protected layers untouched'
)

t_screenshot_filter_contract() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
command -v g++ >/dev/null 2>&1 || { echo 'SKIP screenshot filter: no C++ compiler'; return 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/test.cpp" <<'CPP'
#include "asb_screenshot_filter.h"
#include <cassert>
using namespace asb_screenshot;
int main() {
  assert(supported(35,8)); assert(supported(36,8)); assert(supported(37,8)); assert(!supported(34,8)); assert(!supported(38,8)); assert(!supported(37,4));
  assert(is_window_session("android.view.IWindowSession"));
  assert(!is_window_session("android.view.IWindowSession.bad"));
  assert(!is_window_session(nullptr));
  WindowFields w{-1,-2,0,0,1,0x40002001};
  assert(candidate(w)); assert(filtered(w.flags)==0x40000001);
  w.type=0; assert(!candidate(w)); w.type=3000; assert(!candidate(w));
  w.type=1; w.width=-3; assert(!candidate(w)); w.width=16385; assert(!candidate(w));
  w.width=1; w.y=16385; assert(!candidate(w)); w.y=0; w.flags=1; assert(!candidate(w));
}
CPP
g++ -std=c++17 -Wall -Wextra -Werror -I"$ROOT/src/zygisk" "$T/test.cpp" -o "$T/test"
"$T/test"
echo 'PASS screenshot filter: exact interface, supported ABI and fail-closed window fields'
)

t_screenshot_policy_writer_runtime() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/cmd" <<'EOF'
#!/bin/sh
case "$*" in 'package path --user 0 org.example.one'|'package path --user 999 org.example.one'|'package path --user 0 org.example.two') echo 'package:/data/app/example/base.apk';; *) echo 'Failure calling service package' ;; esac
EOF
chmod +x "$T/bin/cmd"
printf 'zygisk_enabled=1\n' > "$T/governor.conf"
export PATH="$T/bin:$PATH" MODDIR="$ROOT" ASB_SCREENSHOT_STATE_DIR="$T/state" ASB_SCREENSHOT_ZYGISK_DIR="$T/zygisk" ASB_SCREENSHOT_CONF="$T/governor.conf" ASB_SCREENSHOT_SAFE_MODE="$T/safe" ASB_SCREENSHOT_ZYGISK_DISABLE="$T/disabled"
S="$ROOT/runtime/asb_screenshot_policy.sh"
[ "$(sh "$S" status)" = 'backend=experimental selected=0 policy=empty zygisk_enabled=1 policy_published=0' ] || { echo 'FAIL initial status'; exit 1; }
[ ! -e "$T/state" ] || { echo 'FAIL status mutated state'; exit 1; }
sh "$S" add 0 org.example.one | grep -q 'status=saved backend=experimental selected=1'
sh "$S" add 999 org.example.one | grep -q 'selected=2'
sh "$S" add 0 org.example.one | grep -q 'selected=2'
cmp -s "$T/state/selection.policy" "$T/zygisk/screenshot.policy"
sh "$S" status | grep -q 'policy_published=1' || { echo 'FAIL matching live policy not reported'; exit 1; }
[ "$(stat -c %a "$T/zygisk/screenshot.policy")" = 600 ] || { echo 'FAIL selection permissions'; exit 1; }
grep -qx '0|org.example.one' "$T/zygisk/screenshot.policy"
grep -qx '999|org.example.one' "$T/zygisk/screenshot.policy"
printf 'zygisk_enabled=0\n' > "$T/governor.conf"
sh "$S" publish >/dev/null
[ ! -e "$T/zygisk/screenshot.policy" ] && [ -f "$T/state/selection.policy" ] || { echo 'FAIL master off'; exit 1; }
printf 'zygisk_enabled=1\n' > "$T/governor.conf"
sh "$S" publish >/dev/null
touch "$T/safe"; sh "$S" publish >/dev/null
[ ! -e "$T/zygisk/screenshot.policy" ] || { echo 'FAIL safe mode'; exit 1; }
sh "$S" status | grep -q 'policy_published=0' || { echo 'FAIL safe mode reported live policy'; exit 1; }
rm "$T/safe"; sh "$S" publish >/dev/null
if command -v g++ >/dev/null 2>&1; then
  cat > "$T/reader.cpp" <<'CPP'
#include "asb_screenshot_policy.h"
#include <cassert>
#include <fstream>
#include <iterator>
#include <string>
int main(int argc, char **argv) {
  assert(argc==2); std::ifstream f(argv[1]); std::string s((std::istreambuf_iterator<char>(f)),{});
  assert(asb_screenshot::selected(s.data(),s.size(),10123,"org.example.one"));
  assert(asb_screenshot::selected(s.data(),s.size(),99910123,"org.example.one"));
  assert(!asb_screenshot::selected(s.data(),s.size(),10123,"org.example.two"));
}
CPP
  g++ -std=c++17 -Wall -Wextra -Werror -I"$ROOT/src/zygisk" "$T/reader.cpp" -o "$T/reader"
  "$T/reader" "$T/zygisk/screenshot.policy"
fi
if sh "$S" add 0 'org.example.one;bad' >/dev/null 2>&1; then echo 'FAIL invalid package accepted'; exit 1; fi
if sh "$S" add 0 org.example.missing >/dev/null 2>&1; then echo 'FAIL uninstalled package accepted'; exit 1; fi
sh "$S" remove 0 org.example.one | grep -q 'selected=1'
! grep -q '^0|' "$T/zygisk/screenshot.policy"
grep -qx '999|org.example.one' "$T/zygisk/screenshot.policy"
mkdir -p "$T/failbin"
printf '#!/bin/sh\nexit 1\n' > "$T/failbin/chmod"; chmod +x "$T/failbin/chmod"
if PATH="$T/failbin:$PATH" sh "$S" add 0 org.example.two >/dev/null 2>&1; then echo 'FAIL publish failure accepted'; exit 1; fi
[ ! -e "$T/zygisk/screenshot.policy" ] || { echo 'FAIL old live policy survived failed publish'; exit 1; }
sh "$S" publish | grep -q 'status=published backend=experimental'
grep -qx '0|org.example.two' "$T/zygisk/screenshot.policy" || { echo 'FAIL pending selection did not recover'; exit 1; }
cat > "$T/failbin/mktemp" <<'EOF'
#!/bin/sh
case "$1" in */zygisk/.screenshot-policy.*) exit 1;; *) exec /usr/bin/mktemp "$@";; esac
EOF
chmod +x "$T/failbin/mktemp"
if PATH="$T/failbin:$PATH" sh "$S" remove 0 org.example.two >/dev/null 2>&1; then echo 'FAIL live temporary failure accepted'; exit 1; fi
[ ! -e "$T/zygisk/screenshot.policy" ] || { echo 'FAIL stale policy after temporary failure'; exit 1; }
sh "$S" publish | grep -q 'status=published backend=experimental'
sh "$S" add 0 org.example.two >/dev/null
printf '#!/bin/sh\nexit 0\n' > "$T/failbin/sleep"; chmod +x "$T/failbin/sleep"
ln -s "$$" "$T/state/selection.lock"
if PATH="$T/failbin:$PATH" sh "$S" remove 0 org.example.two >/dev/null 2>&1; then echo 'FAIL live writer lock stolen'; exit 1; fi
grep -qx '0|org.example.two' "$T/zygisk/screenshot.policy" || { echo 'FAIL busy writer changed selection'; exit 1; }
rm "$T/state/selection.lock"
printf 'corrupted\n' > "$T/state/selection.policy"
[ "$(sh "$S" status)" = 'backend=experimental selected=unknown policy=invalid zygisk_enabled=1 policy_published=0' ] || { echo 'FAIL corrupt status'; exit 1; }
if sh "$S" add 0 org.example.two >/dev/null 2>&1; then echo 'FAIL corrupt policy accepted'; exit 1; fi
[ ! -e "$T/zygisk/screenshot.policy" ] || { echo 'FAIL corrupt selection retained live policy'; exit 1; }
sh "$S" clear | grep -q 'selected=0'
grep -qx 'END=0' "$T/state/selection.policy" || { echo 'FAIL corrupt selection cannot be cleared'; exit 1; }
[ ! -e "$T/zygisk/screenshot.policy" ] || { echo 'FAIL empty selection left live policy'; exit 1; }
mkdir -p "$T/parked/runtime" "$T/parked/config" "$T/parked/zygisk.off"
cp "$ROOT/runtime/asb_ltpo_lock.sh" "$T/parked/runtime/"
printf 'zygisk_enabled=1\n' > "$T/parked/config/governor.conf"
env -u ASB_SCREENSHOT_ZYGISK_DIR -u ASB_SCREENSHOT_CONF MODDIR="$T/parked" ASB_SCREENSHOT_STATE_DIR="$T/parked-state" \
  sh "$S" add 0 org.example.one >/dev/null
[ ! -d "$T/parked/zygisk" ] && [ -f "$T/parked/zygisk.off/screenshot.policy" ] || { echo 'FAIL parked Zygisk layout'; exit 1; }
echo 'PASS screenshot policy writer: per-user selection, validation, atomic publication and corrupt-state fail closed'
)

t_screenshot_policy_contract() (
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
command -v g++ >/dev/null 2>&1 || { echo 'SKIP screenshot policy: no C++ compiler'; return 0; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/test.cpp" <<'CPP'
#include "asb_screenshot_policy.h"
#include <cassert>
#include <string>
using asb_screenshot::selected;
static bool check(const std::string &s, int uid, const char *pkg) { return selected(s.data(),s.size(),uid,pkg); }
int main() {
  const std::string valid="ASB_SCREENSHOT_V1\n0|org.example.app\n999|org.example.app\nEND=2\n";
  assert(check(valid,10123,"org.example.app"));
  assert(check(valid,99910123,"org.example.app"));
  assert(!check(valid,1010123,"org.example.app"));
  assert(!check(valid,10123,"org.example.other"));
  assert(!check(valid,1000,"org.example.app"));
  assert(!check(valid,99000,"org.example.app"));
  assert(!check(valid.substr(0,valid.size()-1),10123,"org.example.app"));
  assert(!check("ASB_SCREENSHOT_V1\n0|org.example.app\nEND=2\n",10123,"org.example.app"));
  assert(!check("ASB_SCREENSHOT_V1\n0|org.example.app\nEND=1\n0|org.example.app\n",10123,"org.example.app"));
  assert(!check("ASB_SCREENSHOT_V1\n0|*\nEND=1\n",10123,"org.example.app"));
  assert(!check("ASB_SCREENSHOT_V1\n0|org.example.app\n0|bad package\nEND=2\n",10123,"org.example.app"));
  assert(!check("ASB_SCREENSHOT_V1\n0|org.example.app\n0|org.example.app\nEND=2\n",10123,"org.example.app"));
  assert(!check("ASB_SCREENSHOT_V1\n00|org.example.app\nEND=1\n",10123,"org.example.app"));
  std::string too_many="ASB_SCREENSHOT_V1\n";
  for (int i=0;i<65;i++) too_many += "0|org.example.app\n";
  too_many += "END=65\n"; assert(!check(too_many,10123,"org.example.app"));
}
CPP
g++ -std=c++17 -Wall -Wextra -Werror -I"$ROOT/src/zygisk" "$T/test.cpp" -o "$T/test"
"$T/test"
echo 'PASS screenshot policy: per-user scope, bounded entries, fail-closed malformed input'
)

t_zygisk_provider_coexistence_runtime() (
  # YukiSU stages its embedded YukiZygisk payload in /data/adb/ksu/lib/yukizygisk; beside it the
  # standalone YukiZygisk module is ONE provider, not a conflict (a field report said
  # multiple_enabled_providers with enabled_count=1). P-01..P-15: every other combination beside
  # the payload stays fail-closed, NoMount is never a provider, and the registry, parking,
  # device page and Passport agree. Libraries move only when the decision allows it.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk provider coexistence: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"; R="$ROOT/runtime/asb_zygisk_providers.sh"
  mkdir -p "$A/runtime" "$A/config" "$T/adb"; cp "$R" "$A/runtime/"
  reg() { env -u KSU -u APATCH -u ZYGISK_ENABLED PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" sh "$R" show; }
  park() { env -u KSU -u APATCH -u ZYGISK_ENABLED PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" ASB_ZP_SEEN="$T/seen" ASB_ZP_REGISTRY="$R" sh "$ROOT/runtime/asb_zygisk_park.sh" "$@"; }
  dev() { DATA="$T/x" MODDIR="$A" PROC="$T/proc" ASB_ZYGISK_MODULES_DIR="$M" ASB_ZYGISK_ADB_DIR="$T/adb" ASB_ZP_REGISTRY="$R" sh -c '
      _emit() { printf "%s|%s=%s\n" "$1" "$2" "$3"; }; _read() { cat "$1" 2>/dev/null; }; . "$1"; _asb_zygisk_provider_info' x "$ROOT/runtime/asb_zygisk_info.sh"; }
  pass() { mkdir -p "$T/pp/adb"; ln -sfn "$M" "$T/pp/adb/modules"; rm -rf "$T/pp/adb/ksu" "$T/pp/adb/ap"; [ -d "$T/adb/ksu" ] && cp -R "$T/adb/ksu" "$T/pp/adb/ksu"; [ -d "$T/adb/ap" ] && cp -R "$T/adb/ap" "$T/pp/adb/ap"; rm -f "$T/pp/adb/ksud"; [ -f "$T/adb/ksud" ] && cp "$T/adb/ksud" "$T/pp/adb/ksud"
    MODDIR="$A" ASB_ZP_REGISTRY="$R" ASB_PP_ADB="$T/pp/adb" ASB_PP_SYS="$T/none" ASB_PP_PROC="$T/none" ASB_PP_DEV="$T/none" ASB_EVO_LAB="$T/none" sh "$ROOT/runtime/asb_passport.sh" show 2>/dev/null; }
  kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
  clean() { find "$M" -mindepth 1 -maxdepth 1 ! -name AutoSystemBoost -exec rm -rf {} +; rm -rf "$T/adb" "$T/seen" "$A/zygisk" "$A/zygisk.off"; mkdir -p "$T/adb" "$A/zygisk"; : > "$A/zygisk/arm64-v8a.so"; echo gen=1 > "$A/zygisk/policy"; }
  prov() { mkdir -p "$M/$1"; printf 'id=%s\nname=%s\nversion=%s\n' "$2" "$3" "${4:-1.0}" > "$M/$1/module.prop"; }
  builtin() { mkdir -p "$T/adb/ksu/lib/yukizygisk"; : > "$T/adb/ksu/lib/yukizygisk/libzygisk64.so"; : > "$T/adb/ksu/lib/yukizygisk/libyukizncore64.so"; printf 'ksud ensure_yukizygisk\n' > "$T/adb/ksud"; }
  nomount() { mkdir -p "$M/nomount"; printf 'id=nomount\nname=NoMount\nversion=v2.3.1\nversionCode=786\nmetamodule=1\n' > "$M/nomount/module.prop"; }
  snap() { (cd "$A" && find . -print | LC_ALL=C sort; cat "$A"/zygisk*/arm64-v8a.so "$A"/zygisk*/policy 2>/dev/null; cd "$T/adb" && find . -print | LC_ALL=C sort) | sha256sum; }
  nomut() {  # label: registry no_mutation and parking changes nothing, byte for byte
    o="$(reg)"; [ "$(kv "$o" parking_decision)" = no_mutation ] || fail "$1 not no_mutation: $o"
    _b="$(snap)"; park boot >/dev/null; park unpark >/dev/null; [ "$(snap)" = "$_b" ] || fail "$1 parking changed files"
  }
  target() { clean; builtin; prov yukizygisk yukizygisk YukiZygisk 'v0.5.0-10165'; }
  # P-01 built-in only: unchanged earlier verdict, nothing moves.
  clean; builtin; o="$(reg)"
  [ "$(kv "$o" provider_family)" = yukisu_builtin ] && [ "$(kv "$o" coexistence_class)" = builtin_only ] && [ "$(kv "$o" enabled_module_provider_count)" = 0 ] || fail "P-01: $o"
  nomut P-01
  # P-02 standalone only (KSU root dir, no staged payload).
  clean; mkdir -p "$T/adb/ksu"; prov yukizygisk yukizygisk YukiZygisk; o="$(reg)"
  [ "$(kv "$o" install_state)" = present ] && [ "$(kv "$o" parking_decision)" = allow_unpark ] && [ "$(kv "$o" enabled_providers)" = 1 ] \
    && [ "$(kv "$o" builtin_payload_state)" = absent ] && [ "$(kv "$o" coexistence_class)" = none ] || fail "P-02: $o"
  # P-03 the field case: yukisu_lkm + payload + one exact standalone + NoMount.
  target; nomount; o3="$(reg)"
  for want in provider_kind=yukizygisk provider_family=yukizygisk_standalone install_state=present enabled_providers=1 \
      enabled_module_provider_count=1 builtin_payload_state=present coexistence_class=standalone_with_builtin_payload \
      conflict_reason=none parking_decision=allow_unpark root_stack=yukisu_lkm confidence=exact; do
    printf '%s\n' "$o3" | grep -qx "$want" || fail "P-03 missing $want: $o3"
  done
  printf '%s\n' "$o3" | grep -q '^provider|.*nomount' && fail "P-03 NoMount listed as a provider: $o3"
  # its consumers: parking unparks ASB's own folder only; device page and Passport say the same
  mv "$A/zygisk" "$A/zygisk.off"; _adb0="$(cd "$T/adb" && find . -print | LC_ALL=C sort | sha256sum)"
  p="$(park boot)"; printf '%s\n' "$p" | grep -qx 'park_result=unparked' && [ -d "$A/zygisk" ] && [ ! -e "$A/zygisk.off" ] || fail "P-03 park: $p"
  [ "$(cd "$T/adb" && find . -print | LC_ALL=C sort | sha256sum)" = "$_adb0" ] || fail 'P-03 parking touched the YukiSU payload'
  [ -f "$T/adb/ksu/lib/yukizygisk/libzygisk64.so" ] && [ -f "$M/nomount/module.prop" ] || fail 'P-03 foreign files changed'
  i="$(dev)"
  for want in 'zygisk_provider|provider=YukiZygisk' 'zygisk_provider|install_state=enabled' 'zygisk_provider|enabled_count=1' \
      'zygisk_provider|conflict=none' 'zygisk_provider|coexistence_class=standalone_with_builtin_payload' 'zygisk_provider|builtin_payload=present' \
      'zygisk_provider|root_stack=yukisu_lkm'; do
    printf '%s\n' "$i" | grep -qxF "$want" || fail "P-03 device page missing $want: $i"
  done
  q="$(pass)"; [ "$(kv "$q" zygisk_provider)" = yukizygisk ] && [ "$(kv "$q" zygisk_family)" = yukizygisk_standalone ] \
    && [ "$(kv "$q" zygisk_install)" = present ] && [ "$(kv "$q" zygisk_coexistence)" = standalone_with_builtin_payload ] || fail "P-03 Passport: $q"
  # P-04 the same without NoMount: the identical verdict (NoMount is not counted anywhere).
  rm -rf "$M/nomount"; o4="$(reg)"; [ "$o4" = "$o3" ] || fail "P-04 verdict depends on NoMount: $(printf '%s\n%s' "$o3" "$o4" | sort | uniq -u)"
  # P-05 another family beside the payload: fail-closed (no_mutation). V66 test31: it is ONE
  # provider whose coexistence is unproven, not "multiple enabled".
  clean; builtin; prov n zygisksu NyaZygisk; o="$(reg)"
  [ "$(kv "$o" provider_kind)" = nyazygisk ] && [ "$(kv "$o" coexistence_class)" = unproven ] && [ "$(kv "$o" install_state)" = present ] \
    && [ "$(kv "$o" conflict_reason)" = single_enabled_with_unproven_builtin_payload ] || fail "P-05: $o"; nomut P-05
  clean; builtin; prov r rezygisk ReZygisk; nomut P-05-rezygisk
  # P-06 two enabled modules, one of them the exact standalone YukiZygisk.
  target; prov n zygisksu NyaZygisk; o="$(reg)"
  [ "$(kv "$o" parking_reason)" = multiple_enabled_providers ] && [ "$(kv "$o" enabled_module_provider_count)" = 2 ] || fail "P-06: $o"; nomut P-06
  # P-07 lookalikes: name only under another id, the yukizygisk id with another name.
  clean; builtin; prov y yukizygisk_fork 'YukiZygisk'; o="$(reg)"; [ "$(kv "$o" confidence)" != exact ] || fail "P-07 exact by name: $o"; nomut P-07-name
  clean; builtin; prov y yukizygisk 'Something Else'; nomut P-07-family
  # P-08 an unexpected root stack beside payload + standalone (KSU and APatch roots both present).
  target; mkdir -p "$T/adb/ap"; o="$(reg)"; [ "$(kv "$o" root_stack)" = ambiguous ] || fail "P-08 stack: $o"; nomut P-08
  # P-09 a disabled standalone beside the payload: built-in only, unchanged.
  target; : > "$M/yukizygisk/disable"; o="$(reg)"; [ "$(kv "$o" provider_family)" = yukisu_builtin ] || fail "P-09: $o"; nomut P-09
  target; : > "$M/yukizygisk/remove"; nomut P-09-remove
  # P-10 two independent providers, no payload: conflict as before.
  clean; prov a zygisksu NyaZygisk; prov b rezygisk ReZygisk; o="$(reg)"; [ "$(kv "$o" parking_reason)" = multiple_enabled_providers ] || fail "P-10: $o"; nomut P-10
  # P-11 a partial scan (more than 64 modules): no verdict, nothing moves.
  target; _i=0; while [ "$_i" -lt 70 ]; do mkdir -p "$M/m$_i"; _i=$((_i + 1)); done
  o="$(reg)"; [ "$(kv "$o" module_scan)" = partial ] || fail "P-11: $o"; nomut P-11
  # P-12 binary-only zygiskd: never YukiZygisk; beside the target pair it blocks the coexistence verdict.
  clean; builtin; mkdir -p "$M/bin1/bin"; : > "$M/bin1/bin/zygiskd64"; o="$(reg)"; [ "$(kv "$o" provider_kind)" != yukizygisk ] || [ "$(kv "$o" provider_family)" = yukisu_builtin ] || fail "P-12: $o"; nomut P-12
  target; mkdir -p "$M/bin1/bin"; : > "$M/bin1/bin/zygiskd64"; nomut P-12-beside-target
  # P-13 park safety in the target case: both ASB folders present, a failed rename.
  target; mkdir -p "$A/zygisk.off"; _b="$(snap)"; p="$(park boot)"; [ "$(snap)" = "$_b" ] && printf '%s\n' "$p" | grep -q both_folders_present || fail "P-13 both: $p"
  target; mv "$A/zygisk" "$A/zygisk.off"; mkdir -p "$A/zygisk_x"; chmod 555 "$A"
  p="$(park boot)"; chmod 755 "$A"
  if [ "$(id -u)" != 0 ]; then printf '%s\n' "$p" | grep -qx 'park_result=failed' && [ -d "$A/zygisk.off" ] || fail "P-13 failed rename reported as $p"; fi
  # P-14 hostile metadata on the standalone id: classified, never echoed or executed.
  target; printf 'id=yukizygisk\nname=YukiZygisk`id`$(touch %s/pwn)<b>\tx\nversion=$(reboot);`id`\n' "$T" > "$M/yukizygisk/module.prop"; o="$(reg)"
  [ ! -e "$T/pwn" ] || fail 'P-14 metadata executed'
  printf '%s\n' "$o" | grep -q '\$(\|`\|<b>' && fail "P-14 metadata echoed: $o"
  [ "$(printf '%s\n' "$o" | awk -F'|' '$1 == "provider" && NF != 7' | wc -l)" = 0 ] || fail "P-14 broken provider row: $o"
  # P-15 every earlier provider verdict: the existing fixture suite runs in this regression too.
  grep -q '^t_zygisk_providers_runtime() ($' "$0" && grep -q '^t_zygisk_park_runtime() ($' "$0" || fail 'P-15 legacy suites missing'
  echo 'PASS zygisk provider coexistence: P-01..P-15 (payload alone, standalone alone, payload+standalone+NoMount = one provider and allow_unpark, NoMount never counted, other families/two modules/lookalikes/unexpected stack/disabled/partial/binary-only/hostile metadata fail-closed and byte-for-byte unchanged; registry, parking, device page and Passport agree)'
)

t_zygisk_companion_reasons_runtime() (
  # V66 test32: the REAL companion (asb_observer.cpp) counts one primary reason per refused
  # frame (O-01..O-12). The YukiZygisk topology - zygiskd creates the socketpair and hands one
  # end to the app, one to the companion (zygiskd.cpp send_companion_connection) - makes
  # SO_PEERCRED name zygiskd, never the app: a plain write is refused as peer_pid_mismatch, the
  # field symptom. The app's kernel-checked SCM_CREDENTIALS (send_spawn) authenticate the real
  # sender; forging them is refused by the kernel; start-tick, frame and policy checks are
  # unchanged; reasons always sum to events_dropped_invalid. Host evidence, not a phone.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL companion reasons: $*" >&2; exit 1; }
  command -v g++ >/dev/null 2>&1 || { echo 'SKIP companion reasons: no g++'; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/inc" "$T/run"
  cat > "$T/inc/jni.h" <<'JNI'
#pragma once
#include <cstdint>
#include <string>
typedef int32_t jint; typedef int64_t jlong; typedef uint8_t jboolean; typedef void* jobject; typedef jobject jstring; typedef jobject jintArray; typedef jobject jobjectArray;
struct JNINativeMethod { const char* name; const char* signature; void* fnPtr; };
struct JNIEnv { const char* GetStringUTFChars(jstring, void*){return "";} void ReleaseStringUTFChars(jstring,const char*){} bool ExceptionCheck(){return false;} void ExceptionClear(){} };
JNI
  cat > "$T/reasons.cpp" <<'CPP'
#include "asb_observer.cpp"
#include <arpa/inet.h>
#include <cassert>
#include <fstream>
#include <iostream>
#include <netinet/in.h>
#include <sys/wait.h>
#include <thread>
static std::string state(){ std::ifstream f(std::string(ASB_ZYGISK_RUN_DIR)+"/state.arm64-v8a.tsv"); return std::string((std::istreambuf_iterator<char>(f)),{}); }
static long zval(const std::string &s, const char *key){ std::string k=std::string("Z\t")+key+"\t"; size_t at=s.find(k);
  return at==std::string::npos ? -1 : std::atol(s.c_str()+at+k.size()); }
static void put_policy(const char *text){ std::ofstream f(ASB_ZYGISK_POLICY_ABS); f<<text; }
static void send_fd(int sock,int fd){ char d=0; iovec io{&d,1}; char cb[CMSG_SPACE(sizeof(int))]{}; msghdr m{}; m.msg_iov=&io; m.msg_iovlen=1;
  m.msg_control=cb; m.msg_controllen=sizeof(cb); cmsghdr *c=CMSG_FIRSTHDR(&m); c->cmsg_level=SOL_SOCKET; c->cmsg_type=SCM_RIGHTS;
  c->cmsg_len=CMSG_LEN(sizeof(int)); memcpy(CMSG_DATA(c),&fd,sizeof(fd)); assert(sendmsg(sock,&m,0)==1); }
static int recv_fd(int sock){ char d=0; iovec io{&d,1}; char cb[CMSG_SPACE(sizeof(int))]{}; msghdr m{}; m.msg_iov=&io; m.msg_iovlen=1;
  m.msg_control=cb; m.msg_controllen=sizeof(cb); assert(recvmsg(sock,&m,0)==1); int fd=-1; memcpy(&fd,CMSG_DATA(CMSG_FIRSTHDR(&m)),sizeof(fd)); return fd; }
/* zygiskd: another process creates the pair and hands both ends over (send_companion_connection). */
static void zygiskd_pair(int &app,int &comp){ int ctl[2]; assert(!socketpair(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0,ctl));
  pid_t d=fork(); assert(d>=0);
  if(d==0){ int sv[2]; if(socketpair(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0,sv)) _exit(1); send_fd(ctl[1],sv[0]); send_fd(ctl[1],sv[1]); _exit(0); }
  app=recv_fd(ctl[0]); comp=recv_fd(ctl[0]); int st=0; waitpid(d,&st,0); close(ctl[0]); close(ctl[1]); }
static void same_pair(int &app,int &comp){ int sv[2]; assert(!socketpair(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0,sv)); app=sv[0]; comp=sv[1]; }
static void run_companion(int comp){ std::thread t(zygisk_companion_entry,comp); t.join(); }
/* legacy sender: plain write queued before the companion asks for credentials */
static void legacy(int app,int comp,const AsbObserverFrame &f){ assert(write(app,&f,sizeof(f))==(ssize_t)sizeof(f)); close(app); run_companion(comp); }
static void current(int app,int comp,const AsbObserverFrame &f){ assert(send_spawn(app,&f,sizeof(f))); close(app); run_companion(comp); }
static long delta(const char *key, long before){ return zval(state(),key)-before; }
static long sum_reasons(const std::string &s){ long t=0; for(unsigned r=0;r<ASB_REJECT_COUNT;++r){ std::string k=std::string("invalid_")+asb_observer_reject_name(r); long v=zval(s,k.c_str()); assert(v>=0); t+=v; } return t; }
int main(){
  const uint32_t led=ASB_OBSERVER_FLAG_LEDGER;
  put_policy("v=2\ngen=31\nobserver=1\nhints=0\nlaunch=0\nledger=1\n");
  int app,comp; std::string s;
  // O-05 the field defect: on the zygiskd topology a legacy (credential-less) frame is refused
  // as peer_pid_mismatch, although it is a genuine frame of this process.
  zygiskd_pair(app,comp); legacy(app,comp,make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"));
  s=state(); assert(zval(s,"invalid_peer_pid_mismatch")==1 && zval(s,"events_dropped_invalid")==1 && zval(s,"ledger_events")==0);
  // O-01 the same topology, current sender: SCM_CREDENTIALS authenticate it, the frame is taken.
  long led0=zval(s,"ledger_events"), inv0=zval(s,"events_dropped_invalid");
  zygiskd_pair(app,comp); current(app,comp,make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"));
  s=state(); assert(zval(s,"auth_by_credentials")==1 && zval(s,"events_dropped_invalid")==inv0 && zval(s,"ledger_events")==led0+1);
  // O-11 a Magisk-style pair (the app end connected by the app): legacy frames still pass through SO_PEERCRED.
  same_pair(app,comp); legacy(app,comp,make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.two"));
  s=state(); assert(zval(s,"auth_by_peercred")==1 && zval(s,"events_dropped_invalid")==inv0);
  // ...and a reader that never asks for credentials receives the current frame byte for byte.
  same_pair(app,comp); { AsbObserverFrame f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.two"), g{};
    assert(send_spawn(app,&f,sizeof(f))); assert(recv(comp,&g,sizeof(g),MSG_WAITALL)==(ssize_t)sizeof(g) && !memcmp(&f,&g,sizeof(f))); close(app); close(comp); }
  // O-05/O-12 a frame naming another PID: by the kernel's credentials (current sender) or by
  // SO_PEERCRED (legacy sender) - refused either way, with its own reason.
  { AsbObserverFrame f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"); f.pid=1234567;
    long a=zval(state(),"invalid_cred_pid_mismatch"); zygiskd_pair(app,comp); current(app,comp,f); assert(delta("invalid_cred_pid_mismatch",a)==1);
    long b=zval(state(),"invalid_peer_pid_mismatch"); same_pair(app,comp); legacy(app,comp,f); assert(delta("invalid_peer_pid_mismatch",b)==1); }
  // O-12 forging the credentials themselves: the kernel refuses another pid to an unprivileged sender.
  if (getuid()!=0) { int sv[2]; assert(!socketpair(AF_UNIX,SOCK_STREAM,0,sv)); AsbObserverFrame f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"x.y");
    iovec io{&f,sizeof(f)}; union{char b[CMSG_SPACE(sizeof(ucred))]; cmsghdr a;} cb{}; msghdr m{}; m.msg_iov=&io; m.msg_iovlen=1; m.msg_control=cb.b; m.msg_controllen=sizeof(cb.b);
    cmsghdr *c=CMSG_FIRSTHDR(&m); c->cmsg_level=SOL_SOCKET; c->cmsg_type=SCM_CREDENTIALS; c->cmsg_len=CMSG_LEN(sizeof(ucred));
    ucred forged{getpid()+1,getuid(),getgid()}; memcpy(CMSG_DATA(c),&forged,sizeof(forged));
    assert(sendmsg(sv[0],&m,MSG_NOSIGNAL)<0 && errno==EPERM); close(sv[0]); close(sv[1]); }
  // O-06 start ticks: missing, forged and unavailable (the process has exited) are told apart.
  { AsbObserverFrame f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"); f.process_start_ticks=0;
    long a=zval(state(),"invalid_start_ticks_missing"); zygiskd_pair(app,comp); current(app,comp,f); assert(delta("invalid_start_ticks_missing",a)==1);
    f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"); f.process_start_ticks+=1;
    a=zval(state(),"invalid_start_ticks_mismatch"); zygiskd_pair(app,comp); current(app,comp,f); assert(delta("invalid_start_ticks_mismatch",a)==1);
    a=zval(state(),"invalid_start_ticks_unavailable"); zygiskd_pair(app,comp);
    pid_t c=fork(); assert(c>=0); if(c==0){ AsbObserverFrame g=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"); _exit(send_spawn(app,&g,sizeof(g))?0:1); }
    int st=0; waitpid(c,&st,0); assert(WIFEXITED(st)&&WEXITSTATUS(st)==0); close(app); run_companion(comp); assert(delta("invalid_start_ticks_unavailable",a)==1); }
  // O-02 a truncated stream and a read error.
  { AsbObserverFrame f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"); long a=zval(state(),"invalid_read_truncated");
    same_pair(app,comp); assert(write(app,&f,sizeof(f)/2)>0); close(app); run_companion(comp); assert(delta("invalid_read_truncated",a)==1);
    int pfd[2]; assert(!pipe(pfd)); a=zval(state(),"invalid_read_error"); close(pfd[1]); run_companion(pfd[0]); assert(delta("invalid_read_error",a)==1); }
  // O-04 no credentials at all (a transport without SO_PEERCRED / SCM_CREDENTIALS).
  { int l=socket(AF_INET,SOCK_STREAM|SOCK_CLOEXEC,0); sockaddr_in a{}; a.sin_family=AF_INET; a.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    assert(l>=0 && bind(l,(sockaddr*)&a,sizeof(a))==0 && listen(l,1)==0); socklen_t al=sizeof(a); getsockname(l,(sockaddr*)&a,&al);
    int c=socket(AF_INET,SOCK_STREAM|SOCK_CLOEXEC,0); assert(connect(c,(sockaddr*)&a,sizeof(a))==0); int srv=accept(l,nullptr,nullptr); close(l);
    long b=zval(state(),"invalid_peer_cred_unavailable"); legacy(c,srv,make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"));
    assert(delta("invalid_peer_cred_unavailable",b)==1); }
  // O-03 malformed frames (structure before sender; the remaining fields after it).
  struct Case { const char *key; void (*edit)(AsbObserverFrame&); };
  const Case cases[] = {
    {"invalid_frame_magic",[](AsbObserverFrame &f){ f.magic=0; }}, {"invalid_frame_version",[](AsbObserverFrame &f){ f.version=99; }},
    {"invalid_frame_size",[](AsbObserverFrame &f){ f.size=7; }}, {"invalid_frame_time",[](AsbObserverFrame &f){ f.monotonic_ms=0; }},
    {"invalid_frame_flags",[](AsbObserverFrame &f){ f.flags|=0x80000000u; }}, {"invalid_frame_package",[](AsbObserverFrame &f){ memset(f.package,'a',sizeof(f.package)); }},
    {"invalid_frame_kind",[](AsbObserverFrame &f){ f.kind=9; }} };
  for (const auto &c : cases) { AsbObserverFrame f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"); c.edit(f);
    long a=zval(state(),c.key); zygiskd_pair(app,comp); current(app,comp,f); assert(delta(c.key,a)==1); }
  { AsbObserverFrame f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.one"); f.pid=1;
    assert(asb_observer_frame_reason(f)==ASB_REJECT_FRAME_PID); f=make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"system_server");
    assert(asb_observer_frame_reason(f)==ASB_REJECT_FRAME_PACKAGE); }
  // O-07 policy absent and an owner exclusion are their own counters, never "invalid".
  { long inv=zval(state(),"events_dropped_invalid"), abs0=zval(state(),"events_policy_absent");
    unlink(ASB_ZYGISK_POLICY_ABS); zygiskd_pair(app,comp); current(app,comp,make_frame(ASB_OBSERVER_EVENT_PROCESS_START,0,"com.example.one"));
    s=state(); assert(zval(s,"events_policy_absent")==abs0+1 && zval(s,"events_dropped_invalid")==inv);
    put_policy("v=2\ngen=32\nobserver=1\nhints=0\nlaunch=0\nledger=1\nxpkg=com.example.blocked\n"); long ex0=zval(s,"excluded_spawns");
    zygiskd_pair(app,comp); current(app,comp,make_frame(ASB_OBSERVER_EVENT_SPAWN,led,"com.example.blocked"));
    s=state(); assert(zval(s,"excluded_spawns")==ex0+1 && zval(s,"events_dropped_invalid")==inv); }
  // O-08 a duplicate START stays a duplicate.
  { put_policy("v=2\ngen=33\nobserver=1\nhints=0\nlaunch=0\nledger=0\npkg=com.example.dup\n");
    long inv=zval(state(),"events_dropped_invalid"); AsbObserverFrame f=make_frame(ASB_OBSERVER_EVENT_PROCESS_START,0,"com.example.dup");
    int a1,c1,a2,c2; zygiskd_pair(a1,c1); zygiskd_pair(a2,c2);
    assert(send_spawn(a1,&f,sizeof(f)) && send_spawn(a2,&f,sizeof(f)));
    std::thread t1(zygisk_companion_entry,c1); std::this_thread::sleep_for(std::chrono::milliseconds(50));
    std::thread t2(zygisk_companion_entry,c2); std::this_thread::sleep_for(std::chrono::milliseconds(50));
    close(a2); t2.join(); close(a1); t1.join();
    s=state(); assert(zval(s,"events_dropped_duplicate")>=1 && zval(s,"events_dropped_invalid")==inv); }
  // Counter consistency: the reasons always sum to the aggregate.
  s=state(); assert(sum_reasons(s)==zval(s,"events_dropped_invalid") && zval(s,"events_dropped_invalid")>0);
  // No payload in the counters: no package name of a refused frame, no PID, no tick.
  assert(s.find("com.example.blocked")==std::string::npos);
  std::cout << "ok\n"; return 0;
}
CPP
  g++ -std=c++17 -O1 -Wall -Wextra -Werror -Wno-unused-parameter -Wno-missing-field-initializers -pthread \
    -I"$T/inc" -I"$ROOT/src/zygisk" -DASB_ABI_TAG='"arm64-v8a"' \
    -DASB_ZYGISK_POLICY_ABS="\"$T/policy\"" -DASB_ZYGISK_RUN_DIR="\"$T/run\"" -DASB_ZYGISK_CLASSES_ABS="\"$T/classes\"" \
    -DASB_GOVERNOR_SOCKET="\"$T/gov.sock\"" -DASB_GOVERNOR_STATE="\"$T/gov.state\"" -DASB_GOVERNOR_CLIENT_DIR="\"$T\"" \
    -o "$T/reasons" "$T/reasons.cpp" 2> "$T/cc.log" || { cat "$T/cc.log" >&2; fail 'build'; }
  out="$("$T/reasons" 2>&1)" || fail "runtime: $out"
  [ "$out" = ok ] || fail "$out"
  # The state reader takes the new rows (bounded names) and nothing else from them.
  grep -q 'peer_pid_mismatch cred_pid_mismatch' "$ROOT/runtime/asb_zygisk_info.sh" && grep -q 'invalid_reasons_consistent' "$ROOT/runtime/asb_zygisk_info.sh" || fail 'collector does not read the reason counters'
  echo 'PASS companion reasons: zygiskd-created pair refused as peer_pid_mismatch for credential-less frames (field symptom) and accepted with the app'"'"'s kernel-checked SCM_CREDENTIALS; Magisk-style pairs still pass by SO_PEERCRED; forged PIDs and forged credentials refused; start ticks missing/forged/unavailable, truncated, read error, no credentials, every malformed field counted apart; policy-absent, exclusion and duplicates never invalid; reasons sum to events_dropped_invalid'
)

t_zygisk_unified_verdict_runtime() (
  # V66 test32 U-01..U-10 and D-01..D-06: one evidence model for the module card, WebUI link
  # state/header, Actions, asbdiag, Passport and the capture digest. Field shape (V66-test30):
  # fresh state, nothing accepted, 277 refused frames - the card said connected, WebUI waiting.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL unified verdict: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/mod"; Z="$T/data/asb/zygisk_observer"; R="$T/run"; PR="$T/proc"
  mkdir -p "$M/config" "$M/zygisk" "$M/runtime" "$M/tools" "$Z" "$R" "$PR/4242" "$T/data/modules"
  cp "$ROOT/runtime/asb_zygisk.sh" "$ROOT/runtime/asb_zygisk_info.sh" "$ROOT/runtime/asb_zygisk_providers.sh" \
     "$ROOT/runtime/asb_module_desc.sh" "$ROOT/runtime/asb_passport.sh" "$M/runtime/"
  : > "$M/zygisk/arm64-v8a.so"; printf 'gen=7\n' > "$M/zygisk/policy"
  printf '1000.0 0.0\n' > "$PR/uptime"
  printf '4242 (app) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 777 19\n' > "$PR/4242/stat"
  printf 'VmRSS:\t100 kB\n' > "$PR/4242/status"
  export ASB_ZYGISK_MODDIR="$M" ASB_ZYGISK_DIR="$Z" ASB_ZYGISK_RUN_DIR="$R" ASB_ZYGISK_PROC="$PR" ASB_ZYGISK_DATA="$T/data"
  cfg() { printf 'zygisk_enabled=%s\nzygisk_mode=observer\nzygisk_hints=0\nzygisk_launch=%s\nzygisk_ledger=0\n' "$1" "${2:-0}" > "$M/config/governor.conf"; }
  sel() { printf 'com.example.app\n' > "$Z/packages.list"; }
  st() { printf '%b' "$1" > "$R/state.arm64-v8a.tsv"; }
  link() { sh "$M/runtime/asb_zygisk.sh" link-status > "$T/link.out"; awk -F '\t' '$1 == "D" && $2 == "zygisk_observer" && $3 == "link_state" { print $4 }' "$T/link.out"; }
  card() { MODDIR="$M" sh "$M/runtime/asb_module_desc.sh" state; }
  # Actions block, exactly as shipped.
  {
    sed -n '/^T_ZY_HEAD=/,/^T_ZY_UNKNOWN=/p' "$ROOT/action.sh"
    printf '_f() { _sfmt="$1"; shift; printf "$_sfmt\\n" "$@"; }\n'
    # test53: the sections are wrapped in "{ … } >>buffer" groups; the block alone runs bare.
    sed -n '/# Compact, current Zygisk evidence/,/^echo "  ⚙️  \${H_SYSTEM}"$/p' "$ROOT/action.sh" | sed '$d' \
      | grep -vE '^\{$|^\} >>"\$\(_ao_to [a-z]+\)"$'
  } > "$T/action.zy.sh"
  actions() { MODDIR="$M" sh "$T/action.zy.sh"; }
  # asbdiag Zygisk block and C. VERDICT, exactly as shipped; ZYF/ZYD are printed afterwards.
  {
    printf 'P() { printf "%%s\\n" "$*"; }\nNOTE() { printf "%%s\\n" "$*"; }\nZYF=0; ZYF_LIST=""; ZYD=0\n'
    printf '_asb_observer_diag="$(cat "$T/diag.rows")"\n'
    sed -n '/^    _asb_zdiag_field() {/,/^    P "  RAW PRESSURE/p' "$ROOT/tools/asb_diag.sh" | sed '$d'
    printf 'FAIL=0; HELDN=0; DEGN=0; _ux_refused=0; PASS=5; NA=0; OFFN=0; INFO=0; CHK_LIST=""; HELD_LIST=""\n'
    sed -n '/^P "  C. VERDICT"$/,/^P "     Why another phone/p' "$ROOT/tools/asb_diag.sh" | sed '$d'
    sed -n '/^P "  PASS=\$PASS   FAIL=/p' "$ROOT/tools/asb_diag.sh"
    printf 'echo "ZYF=$ZYF ZYD=$ZYD"\n'
  } > "$T/diag.zy.sh"
  diag() {
    awk -F '\t' '$1 == "D" && ($2 == "zygisk_observer" || $2 == "zygisk_provider") { print $2 "\t" $3 "\t" $4 }' "$T/link.out" > "$T/diag.rows"
    MODDIR="$M" T="$T" sh "$T/diag.zy.sh"
  }
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag entry points differ'
  # WebUI functions, exactly as shipped, fed the same link-status rows.
  command -v node >/dev/null 2>&1 && HAVE_NODE=1 || HAVE_NODE=0
  {
    cat <<'JS'
const fs=require('fs');function T(k,d){return d;}
function deviceFill(k,d,v){let t=T(k,d);Object.keys(v||{}).forEach(function(x){t=t.split('{'+x+'}').join(String(v[x]));});return t;}
function deviceVal(d,s,k){return d&&d.sections&&d.sections[s]&&d.sections[s][k]!=null?String(d.sections[s][k]):'—';}
function mk(tag){const e={tagName:tag,className:'',children:[],attrs:{},setAttribute(k,v){e.attrs[k]=String(v);},appendChild(c){e.children.push(c);return c;}};Object.defineProperty(e,'textContent',{get(){return e._t||'';},set(v){e._t=String(v);}});Object.defineProperty(e,'innerHTML',{set(){throw new Error('innerHTML used');}});return e;}
const document={createElement:mk};
JS
    sed -n '/^function deviceIsLimitedValue(/,/^}/p; /^function deviceZygiskLinkState(/,/^}/p; /^function deviceZygiskLinkVerdict(/,/^}/p; /^function deviceZygiskLink(/,/^}/p; /^function deviceRootManagerDisplay(/,/^}/p' "$ROOT/webroot/index.html"
    cat <<'JS'
const d={sections:{}};
for(const l of fs.readFileSync(process.argv[2],'utf8').split('\n')){const p=l.split('\t');if(p[0]==='D'&&p.length>=4){(d.sections[p[1]]=d.sections[p[1]]||{})[p[2]]=p.slice(3).join('\t');}}
const v=deviceZygiskLinkVerdict(d);const w=deviceZygiskLink(d);
const txt=[];(function walk(n){if(n._t)txt.push(n._t);(n.children||[]).forEach(walk);})(w);
process.stdout.write(deviceZygiskLinkState(d)+'\n'+v.status+'\n'+v.detail+'\n'+w.className+'\n');
JS
  } > "$T/ui.js"
  ui() { [ "$HAVE_NODE" = 1 ] || { echo skip; return 0; }; node "$T/ui.js" "$T/link.out"; }
  agree() {  # U-08: every representation says the same word for one fixture
    _w="$1"; _l="$(link)"; [ "$_l" = "$_w" ] || fail "$2: collector $_l, want $_w"
    _c="$(card)"; [ "$_c" = "$_w" ] || fail "$2: module card $_c, want $_w"
    if [ "$HAVE_NODE" = 1 ]; then _u="$(ui | head -n 1)"; [ "$_u" = "$_w" ] || fail "$2: WebUI $_u, want $_w"; fi
    _p="$(MODDIR="$M" ASB_PP_ADB="$T/data" ASB_PP_PROC="$PR" ASB_PP_SYS="$T/sys" ASB_PP_DEV="$T/dev" sh "$M/runtime/asb_passport.sh" show 2>/dev/null | sed -n 's/^zygisk_link=//p')"
    [ "$_p" = "$_w" ] || fail "$2: Passport $_p, want $_w"
  }
  FIELD='Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t0\nZ\tspawn_events\t0\nZ\tpolicy_generation_seen\t0\nZ\tevents_dropped_total\t277\nZ\tevents_dropped_invalid\t277\nZ\tinvalid_peer_pid_mismatch\t277\nZ\tauth_by_credentials\t0\nZ\tauth_by_peercred\t0\n'

  # U-01 the field snapshot -> rejected, never waiting or connected; D-01 asbdiag cannot end in a plain FAIL=0.
  cfg 1; sel; st "$FIELD"; agree rejected U-01
  grep -Fqx "$(printf 'D\tzygisk_observer\tinvalid_reasons\tpeer_pid_mismatch=277')" "$T/link.out" || fail 'U-01 reasons'
  grep -Fqx "$(printf 'D\tzygisk_observer\tinvalid_reasons_consistent\tyes')" "$T/link.out" || fail 'U-01 reason sum'
  a="$(actions)"; printf '%s\n' "$a" | grep -q 'Zygisk · ASB link: Companion rejected events' || fail "U-01 Actions: $a"
  printf '%s\n' "$a" | grep -q 'Refused frames: 277 · reasons peer_pid_mismatch=277' || fail 'U-01 Actions refused line'
  o="$(diag)"; printf '%s\n' "$o" | grep -q 'link       : REJECTED' || fail "U-01 asbdiag verdict: $o"
  printf '%s\n' "$o" | grep -q 'health     : FAIL - companion rejected every frame (peer_pid_mismatch=277)' || fail 'D-01 health line'
  printf '%s\n' "$o" | grep -q 'ZYGISK_FAIL=1 - overall health is NOT PASS even when FAIL=0' || fail 'D-01 verdict line'
  printf '%s\n' "$o" | grep -q 'FAIL=0 for settings readbacks only - overall health is NOT PASS' || fail 'D-01 FAIL=0 still reads as all-clear'
  ! printf '%s\n' "$o" | grep -q 'everything this report can check for your settings is in effect' || fail 'D-01 unqualified all-clear'
  printf '%s\n' "$o" | grep -q 'PASS=5   FAIL=0 .*ZYGISK_FAIL=1' || fail 'D-01 totals line'
  if [ "$HAVE_NODE" = 1 ]; then u="$(ui)"
    printf '%s\n' "$u" | sed -n 2p | grep -qx 'Companion rejected events' || fail "U-01 WebUI label: $u"
    printf '%s\n' "$u" | sed -n 3p | grep -q 'refused all 277 frames (peer_pid_mismatch=277)' || fail "U-01 WebUI detail: $u"
    printf '%s\n' "$u" | sed -n 4p | grep -q 'dev-zygisk-link-rejected' || fail 'U-01 WebUI class'
  fi
  [ "$(MODDIR="$M" sh "$M/runtime/asb_module_desc.sh" suffix)" = '[Zygisk 🧩 companion rejected events ⚠️]' ] || fail 'U-01 card text'

  # U-02 a non-empty state file without accepted evidence is never connected.
  st 'Z\tevents_total\t3\n'; agree waiting U-02
  rm -f "$Z/packages.list"; agree idle U-02-idle
  st 'Z\tupdated_boottime_ms\t999000\n'; sel; agree waiting U-02-fresh-empty
  # U-03 validated live process stays connected; U-04 accepted event / policy ack stays confirmed.
  st 'Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t3\nP\t4242\t777\tcom.example.app\t100\n'; agree connected U-03
  st 'Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t1\n'; agree confirmed U-04
  st 'Z\tupdated_boottime_ms\t999000\nZ\tpolicy_generation_seen\t7\n'; agree confirmed U-04-ack
  # U-05 accepted health is not hidden by a few refusals; refusals >= accepted reads degraded.
  st 'Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t10\nZ\tevents_dropped_invalid\t2\nZ\tinvalid_frame_time\t2\nP\t4242\t777\tcom.example.app\t100\n'; agree connected U-05
  actions | grep -q 'Refused frames: 2 · reasons frame_time=2' || fail 'U-05 refusals not visible beside a healthy link'
  st 'Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t2\nZ\tevents_dropped_invalid\t5\nZ\tinvalid_peer_pid_mismatch\t5\n'; agree degraded U-05-degraded
  o="$(diag)"; printf '%s\n' "$o" | grep -q 'ZYF=0 ZYD=1' && printf '%s\n' "$o" | grep -q 'ZYGISK_DEGRADED=1' || fail "U-05 asbdiag degraded: $o"
  # U-06 stale / quiet / policy mismatch keep the suspend-aware rules (pure decision).
  . "$ROOT/runtime/asb_zygisk_info.sh"
  dec() { asb_zygisk_link_decide "$@"; }
  [ "$(dec 1 off stale_over_5_minutes 0 3 5 7 7 1 0 0 0)" = quiet ] || fail 'U-06 quiet'
  [ "$(dec 1 off stale_over_5_minutes 0 3 5 6 7 1 0 0 0)" = stale ] || fail 'U-06 policy mismatch'
  [ "$(dec 1 off stale_over_5_minutes 0 0 0 0 7 1 0 0 277)" = stale ] || fail 'U-06 stale rejection is not current'
  printf '1400.0 0.0\n' > "$PR/uptime"; st "$FIELD"
  [ "$(link)" = stale ] && [ "$(card)" = stale ] || fail 'U-06 an old rejection is stale, not current'; printf '1000.0 0.0\n' > "$PR/uptime"
  # U-07 off / safe / idle / unknown: no false protocol failure, no false connection.
  cfg 0; st "$FIELD"; agree off U-07-off
  o="$(diag)"; printf '%s\n' "$o" | grep -q 'ZYF=0 ZYD=0' && printf '%s\n' "$o" | grep -q 'health     : OFF' || fail "D-02 off counted: $o"
  printf '%s\n' "$o" | grep -q 'FAIL=0 - everything this report can check' || fail 'D-02 off changed the plain verdict'
  cfg 1; : > "$Z/disable"; [ "$(link)" = safe ] && [ "$(card)" = safe ] || fail 'U-07 safe'
  o="$(diag)"; printf '%s\n' "$o" | grep -q 'ZYF=0' || fail 'D-02 safe counted'; rm -f "$Z/disable"
  rm -f "$Z/packages.list"; st 'Z\tupdated_boottime_ms\t999000\n'; agree idle U-07-idle
  o="$(diag)"; printf '%s\n' "$o" | grep -q 'ZYF=0 ZYD=0' && printf '%s\n' "$o" | grep -q 'health     : N/A - nothing selected' || fail "D-02 idle: $o"
  [ "$(dec 1 off 'not exposed' 0 0 0 0 0 1 0 0 9)" = unknown ] || fail 'U-07 unknown freshness'
  [ "$(dec x off current 1 1 1 1 1 1 0 0 0)" = off ] || fail 'U-07 malformed enable'
  # U-09 malformed counters: negative, overflow, non-numeric, duplicate and hostile rows never
  # become connected and never execute; the reason list stays a fixed vocabulary.
  sel
  st 'Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t-5\nZ\tevents_total\t99999999999999999999999\nZ\tevents_dropped_invalid\t$(touch '"$T"'/pwn)\nZ\tinvalid_peer_pid_mismatch\t1;touch '"$T"'/pwn2\nZ\tinvalid_<script>\t4\nP\t4242\t999\tcom.example.app\t1\nP\t$(id)\t777\tx\t1\n'
  l="$(link)"; [ "$l" != connected ] && [ "$l" != confirmed ] || fail "U-09 malformed counters raised the link: $l"
  [ ! -e "$T/pwn" ] && [ ! -e "$T/pwn2" ] || fail 'U-09 counter text executed'
  ! grep -q 'script\|touch\|id)' "$T/link.out" || fail 'U-09 hostile row text leaked'
  [ "$(dec 1 off current 0 0 0 0 0 1 0 0 -3)" = waiting ] && [ "$(dec 1 off current 0 '' 0 0 0 1 0 0 '1x')" = waiting ] || fail 'U-09 pure decision with malformed numbers'
  [ "$(dec 1 off current 0 0 0 0 0 1 0 0 1234567890123456789012)" = waiting ] || fail 'U-09 overflow'
  st 'Z\tupdated_boottime_ms\t999000\nZ\tevents_dropped_invalid\t5\nZ\tinvalid_peer_pid_mismatch\t2\nZ\tinvalid_peer_pid_mismatch\t2\n'
  link >/dev/null; grep -Fqx "$(printf 'D\tzygisk_observer\tinvalid_reasons_consistent\tno')" "$T/link.out" || fail 'U-09 duplicate rows hid a mismatched sum'
  if [ "$HAVE_NODE" = 1 ]; then
    sed -i 's/^\(D\tzygisk_observer\tinvalid_reasons\t\).*/\1x=1,<b>=2/' "$T/link.out"
    ui | sed -n 3p | grep -q 'reason not reported' || fail 'U-09 WebUI took unvalidated reasons'
    sed -i 's/^\(D\tzygisk_observer\tevents_dropped_invalid\t\).*/\1broken/; s/^\(D\tzygisk_observer\tlink_state\t\).*/\1hacked/' "$T/link.out"
    [ "$(ui | head -n 1)" = unknown ] || fail 'U-09 WebUI malformed invalid counter'
  fi
  # U-10 locales and DOM: every shipped locale carries the new keys with the same placeholders;
  # values are set with textContent (the DOM stub throws on innerHTML); no new polling API.
  python3 - "$ROOT" <<'PY' || fail 'U-10 locales'
import json, re, sys, glob, os
root = sys.argv[1]
en = json.load(open(os.path.join(root, 'webroot/i18n/en.json'), encoding='utf-8'))
keys = ['dev_zygisk_link_rejected', 'dev_zygisk_link_rejected_detail', 'dev_zygisk_link_degraded', 'dev_zygisk_link_degraded_detail',
        'dev_zygisk_link_reasons_unknown', 'dev_root_stack_classification', 'dev_root_stack_evidence', 'dev_root_registry_class', 'dev_insight_root_registry']
files = sorted(glob.glob(os.path.join(root, 'webroot/i18n/*.json')))
assert len(files) == 13, files
for f in files:
    d = json.load(open(f, encoding='utf-8'))
    for k in keys:
        assert k in d and d[k].strip(), (f, k)
        assert sorted(re.findall(r'\{\w+\}', d[k])) == sorted(re.findall(r'\{\w+\}', en[k])), (f, k)
        if not f.endswith('en.json') and k != 'dev_zygisk_link_reasons_unknown': assert d[k] != en[k], (f, k, 'English fallback')
h = open(os.path.join(root, 'webroot/index.html'), encoding='utf-8').read()
assert h.count('setInterval') == 1, 'new interval timer'
for k in ('dev_zygisk_link_reasons_unknown', 'dev_root_registry_class', 'dev_insight_root_registry'): assert "'" + k + "'" in h, k
assert "T('dev_zygisk_link_' + state" in h and "'stack_classification', 'stack_evidence'" in h
for l in glob.glob(os.path.join(root, 'runtime/i18n/action_*.sh')):
    s = open(l, encoding='utf-8').read()
    for k in ('T_ZY_REJECTED', 'T_ZY_DEGRADED', 'T_ZY_REFUSED'): assert '\n' + k + '="' in s, (l, k)
    assert re.search(r'\nT_ZY_REFUSED="[^"\n]*(%s[^"\n]*){4}"', s), (l, 'four %s')
PY

  # D-03 provider conflict: two enabled module providers beside the YukiSU payload.
  mkdir -p "$T/data/ksu/lib/yukizygisk" "$T/data/modules/zygisksu" "$T/data/modules/rezygisk"; printf 'ksud ensure_yukizygisk\n' > "$T/data/ksud"
  printf 'id=zygisksu\nname=NeoZygisk\nversion=1\n' > "$T/data/modules/zygisksu/module.prop"
  printf 'id=rezygisk\nname=ReZygisk\nversion=1\n' > "$T/data/modules/rezygisk/module.prop"
  before="$(find "$T/data" -type f -exec sha256sum {} + | sort)"
  st 'Z\tupdated_boottime_ms\t999000\nZ\tevents_total\t1\n'; link >/dev/null
  o="$(diag)"; printf '%s\n' "$o" | grep -q 'ZYF=1' && printf '%s\n' "$o" | grep -q 'provider conflict' || fail "D-03 conflict not in health: $o"
  r="$(ASB_ZP_MODULES="$T/data/modules" ASB_ZP_ADB="$T/data" MODDIR="$M" sh "$M/runtime/asb_zygisk_providers.sh" show)"
  printf '%s\n' "$r" | grep -qx 'parking_decision=no_mutation' && printf '%s\n' "$r" | grep -qx 'coexistence_class=conflict' || fail 'D-03 parking'
  [ "$before" = "$(find "$T/data" -type f -exec sha256sum {} + | sort)" ] || fail 'D-03 provider files changed'
  rm -rf "$T/data/modules/rezygisk" "$T/data/modules/zygisksu"

  # D-04 root wording: registry classification and daemon self-identification stay apart.
  r="$(ASB_ZP_MODULES="$T/data/modules" ASB_ZP_ADB="$T/data" MODDIR="$M" sh "$M/runtime/asb_zygisk_providers.sh" show)"
  printf '%s\n' "$r" | grep -qx 'root_stack=yukisu_lkm' && printf '%s\n' "$r" | grep -qx 'root_stack_evidence=ksud_yukizygisk_marker+payload_path' || fail 'D-04 registry evidence'
  awk '/^if \[ "\$_root_mgr" = .ksu. \]; then/,/^fi$/' "$ROOT/tools/asb_device_info.sh" > "$T/rootblk"
  ! grep -qi "yukisu\|10785" "$T/rootblk" || fail 'D-04 daemon variant guessed from a name list or a hardcoded version'
  grep -q 'stack_classification' "$ROOT/tools/asb_device_info.sh" && grep -q 'stack_evidence' "$ROOT/tools/asb_device_info.sh" || fail 'D-04 collector rows'
  if [ "$HAVE_NODE" = 1 ]; then
    cat > "$T/root.js" <<'JS'
const fs=require('fs');eval(fs.readFileSync(process.argv[2],'utf8').split('const d={sections:{}};')[0]);
const mkd=(r)=>({sections:{root:r}});
const g=deviceRootManagerDisplay('ksu',mkd({variant:'not exposed',version:'1.0.5',stack_classification:'yukisu_lkm',stack_evidence:'ksu_dir+yukizygisk_payload_path'}));
if(!/registry classification: yukisu_lkm \(directory layout\)/.test(g)||!/exact variant not exposed/.test(g)||/YukiSU|SukiSU|KernelSU Next/.test(g)){console.log('bad generic '+g);process.exit(1);}
const e=deviceRootManagerDisplay('ksu',mkd({variant:'SukiSU Ultra',version:'3.1',stack_classification:'yukisu_lkm'}));
if(e!=='SukiSU Ultra 3.1'){console.log('bad exact '+e);process.exit(1);}
const u=deviceRootManagerDisplay('ksu',mkd({variant:'not exposed',stack_classification:'ambiguous'}));
if(/registry classification/.test(u)){console.log('ambiguous named');process.exit(1);}
JS
    node "$T/root.js" "$T/ui.js" || fail 'D-04 WebUI root wording'
  fi
  # D-05 managed properties: wording and readback only; the collector writes no property.
  grep -q "readback_vocabulary 'configured = the value in the ASB block that was selected" "$ROOT/tools/asb_device_info.sh" || fail 'D-05 vocabulary row'
  # (the KriZygisk status file name safe-resetprop.status is read, not run: "-resetprop." is no call)
  ! grep -nE '(^|[^_a-z-])(setprop|resetprop)([^_a-z.]|$)' "$ROOT/tools/asb_device_info.sh" "$ROOT/runtime/asb_zygisk_info.sh" "$ROOT/runtime/asb_passport.sh" "$ROOT/runtime/asb_module_desc.sh" \
    || fail 'D-05 a read-only collector gained a property writer'
  # D-06 digest: the refused counter joins the reset rule; reasons are a bounded snapshot.
  CAP="$T/cap"; mkdir -p "$CAP"; printf 'current_profile: smart\n' > "$CAP/env.txt"
  snap() { { printf 'M\tcaptured_epoch=1000\nD\tzygisk_observer\tlink_state\t%s\n' "$2"
      printf 'D\tzygisk_observer\tevents_total\t%s\nD\tzygisk_observer\tevents_dropped_invalid\t%s\nD\tzygisk_observer\tinvalid_reasons\t%s\n' "$3" "$4" "$5"
      printf 'D\tzygisk_observer\tauth_by_credentials\t%s\nD\tzygisk_observer\tinvalid_reasons_consistent\tyes\n' "$6"; } > "$1"; }
  dg() { ASB_LK_LOCK="$T/no-lock" ASB_LK_STATE_DIR="$T/lkstate" ASB_CFG_FILE="$T/no-config" sh "$ROOT/tools/logkit/asb_fullday_digest.sh" "$CAP" | awk -F '\t' '$1 == "zygisk"'; }
  snap "$CAP/zygisk_observer_start.tsv" rejected 0 239 peer_pid_mismatch=239 0
  snap "$CAP/zygisk_observer_latest.tsv" rejected 0 277 peer_pid_mismatch=277 0
  zy="$(dg)"; printf '%s\n' "$zy" | grep -q $'\tevents_dropped_invalid_delta=38\t' && printf '%s\n' "$zy" | grep -q $'\tinvalid_reasons=peer_pid_mismatch=277\t' \
    && printf '%s\n' "$zy" | grep -q $'\tstate=rejected\t' || fail "D-06 growth: $zy"
  snap "$CAP/zygisk_observer_latest.tsv" confirmed 4 3 'frame_time=3' 4
  zy="$(dg)"; printf '%s\n' "$zy" | grep -q $'\tevents_dropped_invalid_delta=unknown\t' && printf '%s\n' "$zy" | grep -q $'\tdeltas=counter_reset_or_restart' \
    && printf '%s\n' "$zy" | grep -q $'\tauth_by_credentials=4\t' || fail "D-06 restart invented a delta: $zy"
  snap "$CAP/zygisk_observer_latest.tsv" confirmed 4 3 "$(printf 'a=1;rm -rf /,%%0a')" 'x'
  zy="$(dg)"; printf '%s\n' "$zy" | grep -q $'\tinvalid_reasons=unknown\t' && printf '%s\n' "$zy" | grep -q $'\tauth_by_credentials=unknown' || fail "D-06 hostile reasons: $zy"
  rm "$CAP/zygisk_observer_start.tsv"; zy="$(dg)"
  printf '%s\n' "$zy" | grep -q $'coverage=latest_only' && printf '%s\n' "$zy" | grep -q $'events_dropped_invalid_delta=unknown' || fail 'D-06 single snapshot'
  grep -q "events_dropped_invalid: (/^\\\\d{1,15}\$/.test(z.events_dropped_invalid_latest" "$ROOT/webroot/index.html" || fail 'D-06 capture page does not pass refusals to the shared verdict'
  echo 'PASS unified verdict: U-01 field snapshot (277 refused, nothing accepted) reads rejected in collector, module card, WebUI, Actions, asbdiag and Passport; U-02 state file alone never connected; U-03/U-04 connected/confirmed kept; U-05 refusals visible, degraded when refusals >= accepted; U-06 quiet/stale; U-07 off/safe/idle/unknown; U-09 malformed/hostile rows inert; U-10 13 locales, textContent, no new timer; D-01 FAIL=0 qualified + ZYGISK_FAIL; D-02 off/idle no FAIL; D-03 provider conflict FAIL + no_mutation; D-04 registry vs daemon wording; D-05 no property writer; D-06 digest reset/bounded reasons'
)

t_zygisk_provider_manager_env_runtime() (
  # Field 30.11 (V66-test30, source 88abac33): YukiSU LKM + staged payload + ONE enabled module
  # (YukiZygisk in m219/m221/m222, BreZygisk in m225) read enabled_count=1 but
  # multiple_enabled_providers. With one enabled module that verdict needs _mb=1, and with
  # root_stack=yukisu_lkm no magisk binary or directory exists, so only ZYGISK_ENABLED=1 can set
  # it: YukiZygisk publishes that variable into the KernelSU manager's process, and the WebUI's
  # children inherit it. The earlier fixtures ran with ZYGISK_ENABLED unset and never saw it.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk provider manager env: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"; R="$ROOT/runtime/asb_zygisk_providers.sh"
  mkdir -p "$A/zygisk" "$T/adb"; : > "$A/zygisk/arm64-v8a.so"
  reg() { env -u KSU -u APATCH ZYGISK_ENABLED="${ZE:-1}" PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" sh "$R" show; }
  park() { env -u KSU -u APATCH ZYGISK_ENABLED="${ZE:-1}" PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" ASB_ZP_SEEN="$T/seen" ASB_ZP_REGISTRY="$R" sh "$ROOT/runtime/asb_zygisk_park.sh" "$@"; }
  kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
  want() { for w in $2; do printf '%s\n' "$3" | grep -qx "$w" || fail "$1 missing $w: $(printf '%s' "$3" | grep -v '^provider|' | tr '\n' ' ')"; done; }
  reset() { find "$M" -mindepth 1 -maxdepth 1 ! -name AutoSystemBoost -exec rm -rf {} +; rm -rf "$T/adb"; mkdir -p "$T/adb"; }
  prov() { mkdir -p "$M/$1"; printf 'id=%s\nname=%s\nversion=1\n' "$2" "$3" > "$M/$1/module.prop"; }
  payload() { mkdir -p "$T/adb/ksu/lib/yukizygisk"; : > "$T/adb/ksu/lib/yukizygisk/libzygisk64.so"; printf 'ksud ensure_yukizygisk\n' > "$T/adb/ksud"; }
  snap() { (cd "$T" && find . -print | LC_ALL=C sort) | sha256sum; }
  # ZP-02/ZP-03 m219-like: exact standalone YukiZygisk + payload on yukisu_lkm, manager env set.
  reset; payload; prov yukizygisk yukizygisk YukiZygisk; o="$(reg)"
  want ZP-02 'root_stack=yukisu_lkm enabled_providers=1 provider_kind=yukizygisk coexistence_class=standalone_with_builtin_payload conflict_reason=none parking_decision=allow_unpark' "$o"
  ZE= o0="$(ZE=0 reg)"; [ "$(kv "$o0" coexistence_class)" = standalone_with_builtin_payload ] || fail "ZP-02 without the variable: $o0"
  # ZP-05 m225-like: BreZygisk beside the payload is ONE provider whose coexistence is unproven
  # (V66 test31: no longer "multiple_enabled"); nothing moves.
  reset; payload; prov rezygisk rezygisk BreZygisk; o="$(reg)"
  want ZP-05 'provider_kind=brezygisk install_state=present coexistence_class=unproven parking_decision=no_mutation conflict_reason=single_enabled_with_unproven_builtin_payload enabled_providers=1' "$o"
  b="$(snap)"; park boot >/dev/null; park unpark >/dev/null; [ "$(snap)" = "$b" ] || fail 'ZP-05 parking changed files'
  # ZP-01/ZP-12 m213/m228-like: payload only, manager env set -> built-in, not Magisk.
  reset; payload; o="$(reg)"
  want ZP-01 'provider_family=yukisu_builtin coexistence_class=builtin_only parking_decision=no_mutation enabled_providers=0' "$o"
  # ZP-04 two enabled modules stay a conflict with or without the variable.
  reset; payload; prov yukizygisk yukizygisk YukiZygisk; prov rezygisk rezygisk ReZygisk
  for ze in 1 0; do o="$(ZE=$ze reg)"; want "ZP-04/$ze" 'conflict_reason=multiple_enabled_providers parking_decision=no_mutation coexistence_class=conflict' "$o"; done
  # Plain KernelSU / APatch: the variable alone is not Magisk either.
  reset; mkdir -p "$T/adb/ksu"; prov zygisksu zygisksu 'Zygisk Next'; o="$(reg)"
  want ZP-03-ksu 'root_stack=kernelsu provider_kind=zygisk_next parking_decision=allow_unpark' "$o"
  reset; mkdir -p "$T/adb/ap"; o="$(reg)"; [ "$(kv "$o" provider_kind)" != magisk_builtin ] || fail "ZP-03 apatch: $o"
  # Magisk keeps its meaning: its own variable still names Magisk's built-in Zygisk ...
  reset; mkdir -p "$T/adb/magisk"; o="$(reg)"
  want ZP-03-magisk 'root_stack=magisk provider_kind=magisk_builtin parking_decision=allow_unpark' "$o"
  # ... and a Zygisk module beside Magisk's own Zygisk is still two providers.
  prov zygisksu zygisksu 'Zygisk Next'; o="$(reg)"; want ZP-03-magisk2 'conflict_reason=multiple_enabled_providers parking_decision=no_mutation' "$o"
  # Before the root stack is known (no root directory at all), the variable keeps its old reading.
  reset; o="$(reg)"; want ZP-03-unknown 'root_stack=unknown provider_kind=magisk_builtin' "$o"
  # ZP-11 ambiguous root (two root directories): never the Magisk built-in from the variable.
  reset; mkdir -p "$T/adb/ksu" "$T/adb/magisk"; o="$(reg)"; [ "$(kv "$o" root_stack)" = ambiguous ] && [ "$(kv "$o" provider_kind)" != magisk_builtin ] || fail "ZP-11: $o"
  grep -q '_zp_magisk_builtin "$ROOT_STACK"' "$R" || fail 'the detector does not see the root stack'
  echo 'PASS zygisk provider manager env: ZYGISK_ENABLED=1 from the YukiZygisk-specialized manager no longer reads as Magisk built-in on yukisu_lkm/kernelsu/apatch/ambiguous (m219: standalone + payload = one provider; m225: BreZygisk + payload = conflict for the honest reason); two modules stay a conflict; Magisk and unknown keep the old meaning; parking unchanged where no_mutation'
)

t_zygisk_header_startup_runtime() (
  # Field 30.11: the shared ZYGISK header badge stayed grey (unknown) until the Zygisk or report
  # page was opened - zygiskHeaderInit painted the cache/unknown and nothing read live evidence.
  # ZH-01..ZH-08: one coalesced read after the first paint through the existing lazy/refresh
  # path, single flight, newest sequence wins, a failed read is not a fresh verdict, no timer.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk header startup: $*" >&2; exit 1; }
  command -v node >/dev/null 2>&1 || { echo 'SKIP zygisk header startup: no node'; exit 0; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  H="$ROOT/webroot/index.html"
  {
    cat <<'JS'
const window=globalThis; const MD='/m'; let _asbModuleDescSynced=true;
function T(k,d){return d;} function deviceFill(k,d,v){let t=d;Object.keys(v||{}).forEach(function(x){t=t.split('{'+x+'}').join(String(v[x]));});return t;}
function deviceVal(d,s,k){return d&&d.sections&&d.sections[s]&&d.sections[s][k]!=null?String(d.sections[s][k]):'—';}
function shQuote(s){return "'"+s+"'";} function runText(r){return r.stdout||'';} function _el(){return null;} function openZygiskPage(){} function run(){return Promise.resolve({errno:0});}
const store={}; const localStorage={getItem(k){return k in store?store[k]:null;},setItem(k,v){store[k]=String(v);}};
let now=1e6; Date.now=()=>now; const performance={now:()=>now};
let timers=[]; globalThis.setTimeout=function(fn,ms){timers.push({fn,at:now+(ms||0)});return timers.length;}; globalThis.setInterval=function(){throw new Error('setInterval used');};
async function flush(){for(let i=0;i<20;i++){const due=timers.filter(t=>t.at<=now+100000);timers=timers.filter(t=>t.at>now+100000);if(!due.length)break;for(const t of due)t.fn();await new Promise(r=>setImmediate(r));}}
let requests=[]; function asbRunDetached(tag,cmd){let res;const p=new Promise(r=>res=r);requests.push({tag,cmd,res});return p;}
function mk(tag){const e={tagName:tag,className:'',children:[],attrs:{},setAttribute(k,v){e.attrs[k]=String(v);},getAttribute(k){return e.attrs[k];},appendChild(c){e.children.push(c);return c;},querySelector(sel){return find(e,sel.slice(1));}};Object.defineProperty(e,'innerHTML',{set(v){e._h=v;}});Object.defineProperty(e,'textContent',{get(){return e._t||'';},set(v){e._t=String(v);}});return e;}
function find(n,c){if(n.className&&n.className.split(/\s+/).includes(c))return n;for(const x of n.children||[]){const r=find(x,c);if(r)return r;}return null;}
const hosts=[mk('div'),mk('div'),mk('div')];
const document={hidden:false,createElement:mk,querySelectorAll(sel){if(sel==='.hdr-info')return hosts;if(sel==='.zygisk-header-link')return hosts.map(h=>find(h,'zygisk-header-link')).filter(Boolean);return [];}};
JS
    sed -n '/^function parseDeviceInfo(/,/^}/p; /^function deviceIsLimitedValue(/,/^}/p; /^function deviceZygiskLinkState(/,/^}/p; /^function deviceZygiskLinkVerdict(/,/^}/p; /^let _zygiskHeaderSeq/p; /^let _zygiskHeaderAt/p; /^const ZYGISK_HEADER_TTL_MS/p; /^function zygiskHeaderRefreshLazy(/,/^}/p; /^function zygiskHeaderPaint(/,/^}/p; /^function zygiskHeaderWordmark(/,/^}/p; /^const ZYGISK_HEADER_CACHE_KEY/p; /^const ZYGISK_HEADER_CACHE_MAX_MS/p; /^function zygiskHeaderCacheSave(/,/^}/p; /^function zygiskHeaderCacheLoad(/,/^}/p; /^function zygiskHeaderInit(/,/^}/p; /^function zygiskHeaderPublish(/,/^}/p; /^const ZYGISK_HEADER_JOIN_MS/p; /^let _zygiskHeaderRun = null;$/p; /^function zygiskHeaderRefresh(/,/^}/p; /^async function zygiskHeaderRead(/,/^}/p; /^function asbAfterNavAnim(/,/^}/p; /^var _asbNavAnimUntil = 0, _asbNavAnimTimer = 0;$/p' "$H"
    cat <<'JS'
const zrows=o=>Object.keys(o).map(k=>'D\tzygisk_observer\t'+k+'\t'+o[k]).join('\n');
const base={enabled:'1',safe_mode:'off',state_freshness:'current',loaded_processes:'0',events_total:'0',spawn_events:'0',policy_seen_generation:'0',policy_generation:'7',enabled_packages:'3',launch_hints:'0',spawn_ledger:'1',events_dropped_invalid:'0'};
const CONNECTED=zrows(Object.assign({},base,{loaded_processes:'3',events_total:'29',spawn_events:'242',policy_seen_generation:'7',link_state:'connected'}));
const REJECTED=zrows(Object.assign({},base,{events_dropped_invalid:'277',invalid_reasons:'peer_pid_mismatch=277',link_state:'rejected'}));
const states=()=>hosts.map(h=>find(h,'zygisk-header-link').attrs['data-state']);
const cls=()=>find(hosts[0],'zygisk-header-link').className;
let bad=0; const chk=(c,m)=>{if(!c){console.log('FAIL '+m);bad++;}};
(async function(){
  const S=process.env.SCEN;
  if(S==='main'){
    zygiskHeaderInit();
    chk(requests.length===0,'ZH-02 a request before the first paint');
    chk(states().every(s=>s==='unknown'),'ZH-02 initial badge is not unknown: '+states());
    await flush();
    chk(requests.length===1,'ZH-01 no live read after init without visiting the Zygisk page: '+requests.length);
    if(!requests.length){process.exit(1);}
    zygiskHeaderInit(); zygiskHeaderRefreshLazy(); await flush();
    chk(requests.length===1,'ZH-03 startup + repeated init + lazy made '+requests.length+' requests');
    chk(requests[0].tag==='zyhdr' && /asb_zygisk\.sh' link-status/.test(requests[0].cmd),'ZH-01 not the existing link-status path: '+requests[0].cmd);
    zygiskHeaderRefreshLazy(); zygiskHeaderInit(); await flush();
    chk(requests.length===1,'ZH-03 navigation during the flight added a request');
    requests[0].res({errno:0,stdout:CONNECTED}); await flush();
    chk(states().every(s=>s==='connected'),'ZH-01 header not updated on the shared page: '+states());
    chk(!/cached/.test(cls()),'ZH-01 a fresh read still drawn as cached');
    now+=1000; zygiskHeaderRefreshLazy(); zygiskHeaderInit(); await flush();
    chk(requests.length===1,'ZH-06 re-entry within the TTL made a new request');
    /* ZH-04: a newer request (a settings change) wins over the late answer of an older one. */
    now+=200000; const a=zygiskHeaderRefresh(); const b=zygiskHeaderRefresh(true); await flush();
    chk(requests.length===2,'ZH-04 the queued call ran in parallel: '+requests.length);
    requests[1].res({errno:0,stdout:CONNECTED}); await a; await flush();
    chk(requests.length===3,'ZH-04 queued refresh did not follow');
    requests[2].res({errno:0,stdout:REJECTED}); await flush();
    chk(states().every(s=>s==='rejected'),'ZH-04/FAIL newest evidence not shown or rejected shown as PASS: '+states());
    chk(Object.keys(store).length===1,'cache not written once per key');
  } else if(S==='error'){
    store['asb_zygisk_header']=JSON.stringify({t:now-1000,x:CONNECTED});
    zygiskHeaderInit();
    chk(states().every(s=>s==='connected') && /zygisk-header-cached/.test(cls()),'cache paint is not marked cached: '+cls());
    await flush(); chk(requests.length===1,'ZH-05 no startup read');
    requests[0].res({errno:1,stdout:''}); await flush();
    chk(/zygisk-header-cached/.test(cls()),'ZH-05 a failed read turned the cache into a fresh verdict');
  } else if(S==='none'){
    zygiskHeaderInit(); await flush(); requests[0].res({errno:0,stdout:''}); await flush();
    chk(states().every(s=>s==='unknown'),'ZH-02 no evidence became '+states());
  } else if(S==='hidden'){
    document.hidden=true; zygiskHeaderInit(); await flush();
    chk(requests.length===0,'a hidden WebView read in the background');
  }
  if(bad) process.exit(1);
})();
JS
  } > "$T/h.js"
  for s in main error none hidden; do SCEN=$s node "$T/h.js" || fail "scenario $s"; done
  python3 - "$H" <<'PY' || fail 'ZH-07/08 source audit'
import re, sys
s = open(sys.argv[1], encoding='utf-8').read()
init = s[s.index('function zygiskHeaderInit() {'):s.index('\n}\n', s.index('function zygiskHeaderInit() {'))]
lazy = s[s.index('function zygiskHeaderRefreshLazy() {'):s.index('\n}\n', s.index('function zygiskHeaderRefreshLazy() {'))]
assert init.count('zygiskHeaderRefreshLazy();') == 1 and 'setTimeout' not in init and 'setInterval' not in init
assert lazy.count('zygiskHeaderRefresh();') == 1
assert s.count('setInterval') == 1, 'new interval timer'
paint = s[s.index('function zygiskHeaderPaint() {'):s.index('\n}\n', s.index('function zygiskHeaderPaint() {'))]
assert 'innerHTML' not in paint
PY
  echo 'PASS zygisk header startup: one live read after the first paint without visiting the Zygisk page (ZH-01), unknown until it answers (ZH-02), init/navigation/lazy coalesced (ZH-03), newest request wins (ZH-04), a failed read keeps the cache marked (ZH-05), no repeat within the TTL (ZH-06), no timer (ZH-07), text via attributes/textContent (ZH-08)'
)

t_zygisk_provider_root_identity_runtime() (
  # Field 30.11 (V66-test31, owner: KernelSU Next + BreZygisk): every report read root_stack=yukisu_lkm
  # (a YukiSU payload directory left in /data/adb/ksu) and install_state=multiple_enabled with
  # enabled_count=1, provider=conflict - while the companion was healthy (invalid=0, accepted
  # credentials, policy ACK). Root identity needs the daemon's own word; one provider is one.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk provider root identity: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"; R="$ROOT/runtime/asb_zygisk_providers.sh"
  mkdir -p "$A/zygisk" "$T/adb"; : > "$A/zygisk/arm64-v8a.so"
  reg() { env -u KSU -u APATCH ZYGISK_ENABLED=1 PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" sh "$R" show; }
  park() { env -u KSU -u APATCH ZYGISK_ENABLED=1 PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" ASB_ZP_SEEN="$T/seen" ASB_ZP_REGISTRY="$R" sh "$ROOT/runtime/asb_zygisk_park.sh" "$@"; }
  dev() { DATA="$T/x" MODDIR="$A" PROC="$T/proc" ASB_ZYGISK_MODULES_DIR="$M" ASB_ZYGISK_ADB_DIR="$T/adb" ASB_ZP_REGISTRY="$R" sh -c '
      _emit() { printf "%s|%s=%s\n" "$1" "$2" "$3"; }; _read() { cat "$1" 2>/dev/null; }; . "$1"; _asb_zygisk_provider_info' x "$ROOT/runtime/asb_zygisk_info.sh"; }
  want() { for w in $2; do printf '%s\n' "$3" | grep -qx "$w" || fail "$1 missing $w: $(printf '%s' "$3" | grep -v '^provider|' | tr '\n' ' ')"; done; }
  reset() { find "$M" -mindepth 1 -maxdepth 1 ! -name AutoSystemBoost -exec rm -rf {} +; rm -rf "$T/adb" "$T/seen"; mkdir -p "$T/adb/ksu"; }
  prov() { mkdir -p "$M/$1"; printf 'id=%s\nname=%s\nversion=1\n' "$2" "$3" > "$M/$1/module.prop"; }
  payload() { mkdir -p "$T/adb/ksu/lib/yukizygisk"; : > "$T/adb/ksu/lib/yukizygisk/libzygisk64.so"; }
  ksud() { printf '\177ELF %s\n' "$1" > "$T/adb/ksud"; }
  snap() { (cd "$T" && find . -print | LC_ALL=C sort; cat "$A"/zygisk*/arm64-v8a.so 2>/dev/null) | sha256sum; }
  # The field stack: KernelSU Next daemon, BreZygisk, a stale YukiSU payload directory.
  reset; ksud 'KernelSU Next ksud'; payload; prov bre rezygisk BreZygisk; o="$(reg)"
  # test49: KernelSU Next's own daemon carries no YukiZygisk staging code, so nothing loads the
  # payload: it is inert, one provider, parking allowed (it was "unproven" until test48).
  want field 'root_stack=kernelsu_next root_stack_evidence=ksud_names_kernelsu_next+payload_path_without_yukisu_daemon provider_kind=brezygisk install_state=present enabled_providers=1 coexistence_class=stale_payload_inert conflict_reason=none parking_decision=allow_unpark parking_reason=one_enabled_provider_stale_payload_inert builtin_payload_state=present' "$o"
  i="$(dev)"
  for w in 'zygisk_provider|provider=BreZygisk' 'zygisk_provider|install_state=enabled' 'zygisk_provider|enabled_count=1' \
      'zygisk_provider|conflict=none' 'zygisk_provider|coexistence_class=stale_payload_inert' 'zygisk_provider|root_stack=kernelsu_next'; do
    printf '%s\n' "$i" | grep -qxF "$w" || fail "field device page missing $w: $i"
  done
  printf '%s\n' "$i" | grep -q 'multiple_enabled\|provider=conflict' && fail "field device page still says multiple/conflict: $i"
  # Without the stale payload the existing positive gate applies.
  reset; ksud 'KernelSU Next ksud'; prov bre rezygisk BreZygisk; o="$(reg)"
  want no-payload 'root_stack=kernelsu_next provider_kind=brezygisk parking_decision=allow_unpark coexistence_class=none' "$o"
  # ...but a daemon that names nothing keeps the old fail-closed verdict with a provider beside it.
  reset; ksud 'ksud 1.0'; payload; prov bre rezygisk BreZygisk; o="$(reg)"
  want plain-ksu-provider 'root_stack=kernelsu coexistence_class=unproven parking_decision=no_mutation conflict_reason=single_enabled_with_unproven_builtin_payload' "$o"
  b="$(snap)"; park boot >/dev/null; park unpark >/dev/null; [ "$(snap)" = "$b" ] || fail 'plain kernelsu: parking moved files'
  # A daemon that names nothing stays plain kernelsu; no daemon readable stays kernelsu too.
  reset; ksud 'ksud 1.0'; payload; o="$(reg)"; want plain-ksu 'root_stack=kernelsu builtin_payload_state=present' "$o"
  [ "$(printf '%s\n' "$o" | sed -n 's/^provider_family=//p')" != yukisu_builtin ] || fail "payload alone made the built-in provider: $o"
  reset; payload; o="$(reg)"; want no-daemon 'root_stack=kernelsu root_stack_evidence=ksu_dir+payload_path_without_yukisu_daemon' "$o"
  # YukiSU proven by its daemon: unchanged verdicts.
  reset; ksud 'ensure_yukizygisk lib/yukizygisk'; payload; o="$(reg)"
  want yukisu-builtin 'root_stack=yukisu_lkm root_stack_evidence=ksud_yukizygisk_marker+payload_path provider_family=yukisu_builtin coexistence_class=builtin_only parking_decision=no_mutation' "$o"
  prov y yukizygisk YukiZygisk; o="$(reg)"
  want yukisu-standalone 'provider_kind=yukizygisk coexistence_class=standalone_with_builtin_payload parking_decision=allow_unpark' "$o"
  # True conflicts stay conflicts.
  reset; ksud 'KernelSU Next ksud'; payload; prov bre rezygisk BreZygisk; prov zn zygisksu 'Zygisk Next'; o="$(reg)"
  want two 'install_state=ambiguous coexistence_class=conflict conflict_reason=multiple_enabled_providers parking_decision=no_mutation' "$o"
  i="$(dev)"; printf '%s\n' "$i" | grep -qxF 'zygisk_provider|install_state=multiple_enabled' || fail "two providers not multiple on the device page: $i"
  reset; ksud 'KernelSU Next ksud'; payload; prov bre rezygisk BreZygisk; mkdir -p "$M/z/bin"; : > "$M/z/bin/zygiskd64"; o="$(reg)"
  want binonly 'parking_decision=no_mutation' "$o"; [ "$(printf '%s\n' "$o" | sed -n 's/^coexistence_class=//p')" != unproven ] || fail "binary-only beside a provider read as one provider: $o"
  # asbdiag: one provider with unproven coexistence is UNPROVEN, not a provider-conflict FAIL; a
  # healthy companion is shown as PASS apart from it. Two providers stay ZYGISK_FAIL.
  {
    printf 'P() { printf "%%s\\n" "$*"; }\nNOTE() { printf "%%s\\n" "$*"; }\nZYF=0; ZYF_LIST=""; ZYD=0; ZYU=0\n'
    printf '_asb_observer_diag="$(cat "$T/rows")"\n'
    sed -n '/^    _asb_zdiag_field() {/,/^    P "  RAW PRESSURE/p' "$ROOT/tools/asb_diag.sh" | sed '$d'
    printf 'echo "ZYF=$ZYF ZYU=$ZYU"\n'
  } > "$T/diag.sh"
  rows() { printf 'zygisk_observer\t%s\t%s\n' enabled 1 safe_mode off link_state connected events_dropped_invalid 0 policy_generation 7 policy_seen_generation 7 auth_by_credentials 248 > "$T/rows"
    printf 'zygisk_provider\t%s\t%s\n' "$@" >> "$T/rows"; }
  rows provider_kind brezygisk install_state enabled coexistence_class unproven conflict single_enabled_with_unproven_builtin_payload
  o="$(MODDIR="$T/none" T="$T" sh "$T/diag.sh")"
  printf '%s\n' "$o" | grep -q 'ZYF=0 ZYU=1' && printf '%s\n' "$o" | grep -q 'health     : UNPROVEN' && printf '%s\n' "$o" | grep -q 'companion  : PASS' || fail "diag unproven: $o"
  rows provider_kind ambiguous install_state multiple_enabled coexistence_class conflict conflict multiple_enabled_providers
  o="$(MODDIR="$T/none" T="$T" sh "$T/diag.sh")"; printf '%s\n' "$o" | grep -q 'ZYF=1 ZYU=0' && printf '%s\n' "$o" | grep -q 'companion  : PASS' || fail "diag true conflict: $o"
  grep -q 'ZYGISK_UNPROVEN=' "$ROOT/tools/asb_diag.sh" && cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag totals/identity'
  echo 'PASS zygisk provider root identity: KernelSU Next + BreZygisk + stale payload = kernelsu_next, ONE provider, stale payload inert, parking allowed (not yukisu_lkm, not multiple_enabled); an unnamed ksud stays unproven/no_mutation; YukiSU only with its daemon marker; true conflicts and binary-only stay fail-closed; asbdiag UNPROVEN with companion PASS shown apart'
)

t_zygisk_krizygisk_provider_runtime() (
  # Owner 30.11: KriZygisk (ASB's own Zygisk, id zygisksu, name KriZygisk) was not recognised on
  # the device page - the registry knew zygisksu only as Zygisk Next / NeoZygisk / NyaZygisk and
  # called it an ambiguous family. Now it is an exact provider, parking may unpark for it, and
  # its documented status interface (work-dir module.prop, watcher.status, safe-resetprop.status)
  # gives the device page and asbdiag a real runtime state - fixed codes only, only when that
  # file names KriZygisk, and a file from before this boot is reported as stale.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk krizygisk provider: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"; R="$ROOT/runtime/asb_zygisk_providers.sh"; K="$T/krz"
  mkdir -p "$A/zygisk" "$T/adb/ksu" "$K" "$T/proc"; : > "$A/zygisk/arm64-v8a.so"
  printf '\177ELF KernelSU Next ksud\n' > "$T/adb/ksud"
  reg() { env -u KSU -u APATCH PATH="/usr/bin:/bin" MODDIR="$A" ASB_ZP_MODULES="$M" ASB_ZP_ADB="$T/adb" sh "$R" show; }
  dev() { DATA="$T/x" MODDIR="$A" PROC="$T/proc" ASB_KRZ_DIR="$K" ASB_ZYGISK_MODULES_DIR="$M" ASB_ZYGISK_ADB_DIR="$T/adb" ASB_ZP_REGISTRY="$R" sh -c '
      _emit() { printf "%s|%s=%s\n" "$1" "$2" "$3"; }; _read() { cat "$1" 2>/dev/null; }; . "$1"; _asb_zygisk_provider_info' x "$ROOT/runtime/asb_zygisk_info.sh"; }
  has() { printf '%s\n' "$2" | grep -qxF "$3" || fail "$1: missing [$3] in: $(printf '%s' "$2" | tr '\n' ' ')"; }
  mkdir -p "$M/zygisksu"; printf 'id=zygisksu\nname=KriZygisk\nversion=v2.6-kri.1 (412-0365de2-release)\nversionCode=412\n' > "$M/zygisksu/module.prop"
  awk 'BEGIN { srand(); print 3600 ".00 1.00" }' > "$T/proc/uptime"
  o="$(reg)"
  for w in provider_kind=krizygisk provider_family=zygisksu provider_display=KriZygisk confidence=exact install_state=present parking_decision=allow_unpark root_stack=kernelsu_next; do
    printf '%s\n' "$o" | grep -qx "$w" || fail "registry missing $w: $(printf '%s' "$o" | tr '\n' ' ')"
  done
  # The card name styled like ASB's ("-" and Unicode bold letters) is still exactly KriZygisk.
  printf 'id=zygisksu\nname=-\360\235\227\236\360\235\227\277\360\235\227\266\360\235\227\255\360\235\230\206\360\235\227\264\360\235\227\266\360\235\230\200\360\235\227\270\nversion=v2.6-kri.1\n' > "$M/zygisksu/module.prop"
  o="$(reg)"
  for w in provider_kind=krizygisk provider_display=KriZygisk confidence=exact parking_decision=allow_unpark; do
    printf '%s\n' "$o" | grep -qx "$w" || fail "bold-name registry missing $w: $(printf '%s' "$o" | tr '\n' ' ')"
  done
  printf 'id=zygisksu\nname=KriZygisk\nversion=v2.6-kri.1 (412-0365de2-release)\nversionCode=412\n' > "$M/zygisksu/module.prop"
  # After v4.8 KriZygisk has an id of its own; the earlier copy waits for the reboot, marked.
  : > "$M/zygisksu/remove"; : > "$M/zygisksu/disable"; mkdir -p "$M/krizygisk"
  for n in KriZygisk '-\360\235\227\236\360\235\227\277\360\235\227\266\360\235\227\255\360\235\230\206\360\235\227\264\360\235\227\266\360\235\230\200\360\235\227\270'; do
    printf "id=krizygisk\nname=$n\nversion=v4.9\n" > "$M/krizygisk/module.prop"; o="$(reg)"
    for w in provider_kind=krizygisk provider_family=zygisksu provider_display=KriZygisk confidence=exact install_state=present enabled_providers=1 parking_decision=allow_unpark; do
      printf '%s\n' "$o" | grep -qx "$w" || fail "own-id registry missing $w: $(printf '%s' "$o" | tr '\n' ' ')"
    done
  done
  rm -f "$M/zygisksu/remove" "$M/zygisksu/disable"; o="$(reg)"
  printf '%s\n' "$o" | grep -qx parking_reason=multiple_enabled_providers || fail "both ids enabled is not reported as two providers: $(printf '%s' "$o" | tr '\n' ' ')"
  rm -rf "$M/krizygisk"
  # Healthy KriZygisk status interface.
  printf 'name=KriZygisk\nversion=v2.6-kri.1\nmonitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
  printf 'watcher_mode=inotify\nlast_result=applied\nlast_error=none\n' > "$K/watcher.status"
  printf 'state=already_ok\napplied=0\n' > "$K/safe-resetprop.status"
  i="$(dev)"
  for w in 'zygisk_provider|provider=KriZygisk' 'zygisk_provider|install_state=enabled' 'zygisk_provider|runtime_state=running' \
      'zygisk_provider|krizygisk_monitor=tracing' 'zygisk_provider|krizygisk_zygote=64=injected' 'zygisk_provider|krizygisk_daemon=64=running' \
      'zygisk_provider|krizygisk_config_watcher=inotify (last applied, error none)' 'zygisk_provider|krizygisk_safe_resetprop=already_ok' \
      'zygisk_provider|active_evidence=KriZygisk status interface (monitor, zygote, daemon)'; do has healthy "$i" "$w"; done
  printf '%s\n' "$i" | grep -q 'unknown\|ambiguous\|not runtime-discoverable' && fail "healthy KriZygisk still unknown: $i"
  # Partial (daemon crashed), not running (monitor stopped).
  printf 'name=KriZygisk\nmonitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=crashed\n' > "$K/module.prop"
  has partial "$(dev)" 'zygisk_provider|runtime_state=partial'
  printf 'name=KriZygisk\nmonitor_status=stopped\nzygote_64_status=not_injected\ndaemon_64_status=crashed\n' > "$K/module.prop"
  has stopped "$(dev)" 'zygisk_provider|runtime_state=not_running'
  # Released init after boot on purpose (detach_init_after_boot): still running, never "not running".
  printf 'name=KriZygisk\nmonitor_status=detached\nmonitor_stop_reason=detached after boot\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
  i="$(dev)"; has detached "$i" 'zygisk_provider|runtime_state=running'; has detached-mon "$i" 'zygisk_provider|krizygisk_monitor=detached'
  # A status file from the previous boot is not current.
  printf 'name=KriZygisk\nmonitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
  touch -d '@1000000000' "$K/module.prop"
  has stale "$(dev)" 'zygisk_provider|runtime_state=stale_from_previous_boot'
  # A status file that does not name KriZygisk is not trusted.
  printf 'name=NyaZygisk\nmonitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
  i="$(dev)"; has foreign "$i" 'zygisk_provider|runtime_state=not reported (KriZygisk status file missing)'
  printf '%s\n' "$i" | grep -q 'krizygisk_monitor' && fail "foreign status file was read: $i"
  # Hostile values are reduced to fixed codes.
  printf 'name=KriZygisk\nmonitor_status=<img src=x onerror=1>$(id)\nzygote_64_status=injected;rm\ndaemon_64_status=running\n' > "$K/module.prop"
  printf 'watcher_mode=inotify<b>\nlast_result=$(reboot)\n' > "$K/watcher.status"
  i="$(dev)"; printf '%s\n' "$i" | grep 'krizygisk_' | grep -q '[<>$;`]' && fail "hostile value passed through: $i"
  has hostile "$i" 'zygisk_provider|krizygisk_monitor=imgsrcxonerror1id'
  # KriZygisk's boot guard and installer leftovers (read-only; counted with their folder name).
  printf 'name=KriZygisk\nmonitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
  printf 'watcher_mode=inotify\nlast_result=applied\nlast_error=none\n' > "$K/watcher.status"
  printf 'schema=1\nstate=armed\nfailed_boots=0\nlimit=2\nrival=\n' > "$K/boot_guard.status"
  i="$(dev)"; has guard-armed "$i" 'zygisk_provider|krizygisk_guard=armed'
  printf '%s\n' "$i" | grep -q 'krizygisk_rival\|krizygisk_leftovers' && fail "rival/leftovers without cause: $i"
  KD="$(dirname "$K")/kzdiag"; mkdir -p "$KD" "$KD/gone_parent" "$KD/rezygisk"
  printf '%s\n%s\n%s\n' "$KD/rezygisk" "$KD/missing_zygisk" '$(reboot)' > "$KD/leftovers"
  printf 'schema=1\nstate=rival\nfailed_boots=0\nlimit=2\nrival=rezygisk magisk;<b>\n' > "$K/boot_guard.status"
  i="$(ASB_KRZ_DIAG="$KD" dev)"
  has guard-rival "$i" 'zygisk_provider|krizygisk_guard=rival'
  has guard-rival-names "$i" 'zygisk_provider|krizygisk_rival=rezygisk magiskb'
  has guard-leftovers "$i" 'zygisk_provider|krizygisk_leftovers=1 (kzdiag/rezygisk)'
  # Two leftovers of one name (OP15 04.12: "yukizygisk, yukizygisk") are told apart by folder.
  mkdir -p "$KD/ksu/lib/yukizygisk" "$KD/ksu/yukizygisk"
  printf '%s\n%s\n' "$KD/ksu/lib/yukizygisk" "$KD/ksu/yukizygisk" > "$KD/leftovers"
  has guard-leftovers-folder "$(ASB_KRZ_DIAG="$KD" dev)" 'zygisk_provider|krizygisk_leftovers=2 (lib/yukizygisk, ksu/yukizygisk)'
  printf 'schema=1\nstate=$(id)\n' > "$K/boot_guard.status"
  has guard-hostile "$(dev)" 'zygisk_provider|krizygisk_guard=unknown'
  grep -q 'KriZygisk did not start this boot: another Zygisk is enabled' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag rival warning'
  grep -q "key === 'krizygisk_guard'" "$ROOT/webroot/index.html" || fail 'WebUI guard value mapping'
  for f in "$ROOT"/webroot/i18n/*.json; do
    for k in krizygisk_guard krizygisk_rival krizygisk_leftovers kzg_armed kzg_safe kzg_rival; do
      grep -q "\"dev_zygisk_provider_$k\"" "$f" || fail "${f##*/} missing dev_zygisk_provider_$k"
    done
  done
  rm -f "$K/boot_guard.status"
  # NyaZygisk and NeoZygisk keep their own names; no runtime claim for them.
  printf 'id=zygisksu\nname=NyaZygisk\nversion=v2.6\n' > "$M/zygisksu/module.prop"
  i="$(dev)"; has nya "$i" 'zygisk_provider|provider=NyaZygisk'
  has nya "$i" 'zygisk_provider|runtime_state=not runtime-discoverable from module metadata alone'
  # asbdiag prints the KriZygisk line from the collector rows.
  grep -q 'krizygisk  : runtime=\$(_zd_pfield runtime_state)' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag KriZygisk line'
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
  for f in "$ROOT"/webroot/i18n/*.json; do
    for k in krizygisk_monitor krizygisk_zygote krizygisk_daemon krizygisk_config_watcher krizygisk_safe_resetprop rt_running rt_partial rt_not_running rt_stale_from_previous_boot; do
      grep -q "\"dev_zygisk_provider_$k\"" "$f" || fail "${f##*/} missing dev_zygisk_provider_$k"
    done
  done
  echo 'PASS zygisk KriZygisk provider: exact (zygisksu + KriZygisk), allow_unpark on KernelSU Next, device page/asbdiag read its status interface (running/partial/not_running/stale), foreign or hostile status inert, NyaZygisk/NeoZygisk unchanged, 13 locales'
)

t_zygisk_krizygisk_monitor_mode_runtime() (
  # KriZygisk v3.3 (log review): the monitor writes monitor_mode (one line, no schema) - exec_gate,
  # ptrace_init, ptrace_init_detached, ptrace_init_after_gate_safemode. With the KRILIKD exec gate
  # monitor_status still says "tracing"; the device page and asbdiag show exec_gate. It may also
  # write zygote_32_status=unsupported (32-bit apps run without modules): information, never
  # "partial". Read-only; KriZygisk's README is the contract.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk krizygisk monitor_mode: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"; R="$ROOT/runtime/asb_zygisk_providers.sh"; K="$T/krz"
  mkdir -p "$A/zygisk" "$T/adb/ksu" "$K" "$T/proc" "$M/zygisksu"; : > "$A/zygisk/arm64-v8a.so"
  printf '\177ELF KernelSU Next ksud\n' > "$T/adb/ksud"
  printf 'id=zygisksu\nname=KriZygisk\nversion=v3.3-kri.1\nversionCode=520\n' > "$M/zygisksu/module.prop"
  awk 'BEGIN { print 3600 ".00 1.00" }' > "$T/proc/uptime"
  dev() { for sh in sh dash; do command -v "$sh" >/dev/null 2>&1 || continue
      DATA="$T/x" MODDIR="$A" PROC="$T/proc" ASB_KRZ_DIR="$K" ASB_ZYGISK_MODULES_DIR="$M" ASB_ZYGISK_ADB_DIR="$T/adb" ASB_ZP_REGISTRY="$R" "$sh" -c '
      _emit() { printf "%s|%s=%s\n" "$1" "$2" "$3"; }; _read() { cat "$1" 2>/dev/null; }; . "$1"; _asb_zygisk_provider_info' x "$ROOT/runtime/asb_zygisk_info.sh" > "$T/out.$sh"
    done; cat "$T/out.sh"; [ ! -f "$T/out.dash" ] || cmp -s "$T/out.sh" "$T/out.dash" || fail "sh and dash differ"; }
  has() { printf '%s\n' "$2" | grep -qxF "$3" || fail "$1: missing [$3] in: $(printf '%s' "$2" | tr '\n' ' ')"; }
  hasnt() { printf '%s\n' "$2" | grep -qF "$3" && fail "$1: unexpected [$3] in: $(printf '%s' "$2" | tr '\n' ' ')"; true; }
  # Fixture 1: exec gate, a 64-bit Zygote injected, no 32-bit line.
  printf 'name=KriZygisk\nmonitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
  echo exec_gate > "$K/monitor_mode"
  i="$(dev)"
  has gate "$i" 'zygisk_provider|runtime_state=running'
  has gate-mon "$i" 'zygisk_provider|krizygisk_monitor=exec_gate'
  has gate-mode "$i" 'zygisk_provider|krizygisk_monitor_mode=exec_gate'
  hasnt gate-no32 "$i" 'krizygisk_zygote32'
  # Fixture 2: ptrace init with a 32-bit Zygote KriZygisk cannot inject: still running, an
  # information line, and the 32-bit status is not in the zygote list.
  printf 'name=KriZygisk\nmonitor_status=tracing\nzygote_64_status=injected\nzygote_32_status=unsupported\ndaemon_64_status=running\n' > "$K/module.prop"
  echo ptrace_init > "$K/monitor_mode"
  i="$(dev)"
  has z32 "$i" 'zygisk_provider|runtime_state=running'
  has z32-mon "$i" 'zygisk_provider|krizygisk_monitor=tracing'
  has z32-mode "$i" 'zygisk_provider|krizygisk_monitor_mode=ptrace_init'
  has z32-info "$i" 'zygisk_provider|krizygisk_zygote32=unsupported (32-bit apps run without modules)'
  has z32-list "$i" 'zygisk_provider|krizygisk_zygote=64=injected'
  # A 32-bit Zygote that is NOT injected (not "unsupported") still makes the runtime partial.
  printf 'name=KriZygisk\nmonitor_status=tracing\nzygote_64_status=injected\nzygote_32_status=not_injected\ndaemon_64_status=running\n' > "$K/module.prop"
  has z32-bad "$(dev)" 'zygisk_provider|runtime_state=partial'
  # Detached after boot, after gate safe mode, a missing file and a hostile one.
  printf 'name=KriZygisk\nmonitor_status=detached\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
  echo ptrace_init_detached > "$K/monitor_mode"
  i="$(dev)"; has det "$i" 'zygisk_provider|krizygisk_monitor=detached'; has det-mode "$i" 'zygisk_provider|krizygisk_monitor_mode=ptrace_init_detached'
  printf 'name=KriZygisk\nmonitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
  echo ptrace_init_after_gate_safemode > "$K/monitor_mode"
  i="$(dev)"; has safe "$i" 'zygisk_provider|krizygisk_monitor=tracing'; has safe-mode "$i" 'zygisk_provider|krizygisk_monitor_mode=ptrace_init_after_gate_safemode'
  rm -f "$K/monitor_mode"
  i="$(dev)"; has nofile "$i" 'zygisk_provider|krizygisk_monitor=tracing'; hasnt nofile-mode "$i" 'krizygisk_monitor_mode'
  printf '$(reboot)<b>exec_gate\n' > "$K/monitor_mode"
  i="$(dev)"; has hostile "$i" 'zygisk_provider|krizygisk_monitor_mode=unknown'; has hostile-mon "$i" 'zygisk_provider|krizygisk_monitor=tracing'
  # The README this reads (contract) names these codes; the device page maps them; 13 locales.
  H="$ROOT/webroot/index.html"
  grep -q "/^(tracing|exec_gate|detached)\$/.test(v)" "$H" || fail 'WebUI does not mark exec_gate as healthy'
  grep -q "T('dev_zygisk_provider_kzm_' + value" "$H" && grep -q "T('dev_zygisk_provider_kz32_unsupported'" "$H" || fail 'WebUI value mapping'
  for f in "$ROOT"/webroot/i18n/*.json; do
    for k in krizygisk_monitor_mode krizygisk_zygote32 kzm_exec_gate kzm_ptrace_init kzm_ptrace_init_detached kzm_ptrace_init_after_gate_safemode kz32_unsupported; do
      grep -q "\"dev_zygisk_provider_$k\"" "$f" || fail "${f##*/} missing dev_zygisk_provider_$k"
    done
  done
  grep -q 'mode=$(_zd_pfield krizygisk_monitor_mode)' "$ROOT/tools/asb_diag.sh" && grep -q 'kz 32-bit  :' "$ROOT/tools/asb_diag.sh" || fail 'asbdiag mode / 32-bit lines'
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
  echo 'PASS zygisk KriZygisk monitor_mode: exec_gate shown instead of tracing, ptrace modes named, zygote_32_status=unsupported is an information line and not partial, missing/hostile file inert, 13 locales'
)

t_zygisk_krizygisk_v41_runtime() (
  # KriZygisk v4.1 facts: exec gate verdict (KRILIKD caps x monitor_mode x monitor_gate_fallback),
  # launch.status only from this boot, and ASB's library asleep by zygisk/dormant (contract C-A).
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk krizygisk v4.1: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"; R="$ROOT/runtime/asb_zygisk_providers.sh"; K="$T/krz"; C="$T/caps"
  mkdir -p "$A/zygisk" "$T/adb/ksu" "$K" "$T/proc" "$M/zygisksu"; true > "$A/zygisk/arm64-v8a.so"
  printf '\177ELF KernelSU Next ksud\n' > "$T/adb/ksud"
  printf 'id=zygisksu\nname=KriZygisk\nversion=v4.1\nversionCode=700\n' > "$M/zygisksu/module.prop"
  awk 'BEGIN { print 3600 ".00 1.00" }' > "$T/proc/uptime"
  dev() { for sh in sh dash; do command -v "$sh" >/dev/null 2>&1 || continue
      DATA="$T/x" MODDIR="$A" PROC="$T/proc" ASB_KRZ_DIR="$K" ASB_KRILIKD_CAPS="$C" ASB_ZYGISK_MODULES_DIR="$M" ASB_ZYGISK_ADB_DIR="$T/adb" ASB_ZP_REGISTRY="$R" "$sh" -c '
      _emit() { printf "%s|%s=%s\n" "$1" "$2" "$3"; }; _read() { cat "$1" 2>/dev/null; }; . "$1"; _asb_zygisk_provider_info' x "$ROOT/runtime/asb_zygisk_info.sh" > "$T/out.$sh"
    done; cat "$T/out.sh"; [ ! -f "$T/out.dash" ] || cmp -s "$T/out.sh" "$T/out.dash" || fail "sh and dash differ"; }
  line() { printf '%s\n' "$1" | sed -n "s/^zygisk_provider|$2=//p"; }
  prop() {  # fallback: none = key absent
    printf 'name=KriZygisk\nmonitor_status=tracing\nzygote_64_status=injected\ndaemon_64_status=running\n' > "$K/module.prop"
    case "$1" in none) ;; garbage) printf 'monitor_gate_fallback=$(id)<x>\n' >> "$K/module.prop" ;; *) printf 'monitor_gate_fallback=%s\n' "$1" >> "$K/module.prop" ;; esac
  }
  for caps in absent plain execgate; do
    case "$caps" in absent) rm -f "$C" ;; plain) printf 'contract=1\ntokens=BORE SUSFS\n' > "$C" ;; execgate) printf 'contract=1\ntokens=BORE EXECGATE SUSFS\n' > "$C" ;; esac
    for mode in exec_gate ptrace_init ptrace_init_after_gate_safemode; do
      echo "$mode" > "$K/monitor_mode"
      for fb in none protocol no_node garbage; do
        prop "$fb"
        if [ "$caps" = absent ]; then want=''
        elif [ "$mode" = exec_gate ]; then want=gate_ok
        elif [ "$caps" = plain ]; then want=''
        elif [ "$mode" = ptrace_init_after_gate_safemode ]; then want=gate_safemode
        else case "$fb" in none|garbage) want=gate_unused_unknown ;; *) want="gate_unused_$fb" ;; esac; fi
        got="$(line "$(dev)" krizygisk_gate)"
        [ "$got" = "$want" ] || fail "caps=$caps mode=$mode fallback=$fb: gate [$got], want [$want]"
      done
    done
  done
  # No key is "turned off" only when config.prop says so (a pre-C-B build writes none for a missing node).
  printf 'contract=1\ntokens=EXECGATE\n' > "$C"; echo ptrace_init > "$K/monitor_mode"; prop none
  for v in off 0; do printf 'x=1\nexec_gate=%s\n' "$v" > "$K/config.prop"
    [ "$(line "$(dev)" krizygisk_gate)" = gate_unused_config_off ] || fail "exec_gate=$v in config.prop"; done
  printf 'exec_gate=on\n' > "$K/config.prop"; [ "$(line "$(dev)" krizygisk_gate)" = gate_unused_unknown ] || fail 'exec_gate=on read as off'
  prop no_node; printf 'exec_gate=off\n' > "$K/config.prop"; [ "$(line "$(dev)" krizygisk_gate)" = gate_unused_no_node ] || fail 'the reported fallback wins over config'
  rm -f "$K/config.prop"
  # The other two fallback codes; a stale module.prop gives no verdict.
  printf 'contract=1\ntokens=EXECGATE\n' > "$C"; echo ptrace_init_detached > "$K/monitor_mode"
  for fb in open refused; do prop "$fb"; [ "$(line "$(dev)" krizygisk_gate)" = "gate_unused_$fb" ] || fail "fallback $fb"; done
  touch -d '3 hours ago' "$K/module.prop"; [ -z "$(line "$(dev)" krizygisk_gate)" ] || fail 'stale module.prop gave a gate verdict'
  prop none
  # launch.status: present only when written this boot; old files without the v4.1 keys still work.
  L="$K/launch.status"
  [ -z "$(line "$(dev)" krizygisk_launch)" ] || fail 'launch line without launch.status'
  printf 'schema=1\nsamples=9\nwindow=9\nmedian_us=800\np90_us=2100\nmax_us=2500\n' > "$L"
  [ "$(line "$(dev)" krizygisk_launch)" = 'median 800 us, p90 2100 us (9 sampled launches)' ] || fail "old-format launch line: $(dev)"
  printf 'schema=1\nsamples=40\nwindow=40\nmedian_us=700\np90_us=1900\nmax_us=2600\nipc_total=512\nstatus_writes=7\n' > "$L"
  [ "$(line "$(dev)" krizygisk_launch)" = 'median 700 us, p90 1900 us (40 sampled launches)' ] || fail 'v4.1 launch line'
  line "$(dev)" krizygisk_launch | grep -q '%' && fail 'launch line shows a percentage'
  touch -d '2 hours ago' "$L"; [ -z "$(line "$(dev)" krizygisk_launch)" ] || fail 'launch.status from a previous boot shown'
  printf 'schema=1\nsamples=0\nwindow=0\nmedian_us=0\np90_us=0\nmax_us=0\n' > "$L"
  [ -z "$(line "$(dev)" krizygisk_launch)" ] || fail 'empty launch.status shown'
  printf 'samples=99999999999999999999999\nmedian_us=1\np90_us=2\n' > "$L"; dev >/dev/null
  # ASB's library: marker plus KriZygisk's own confirmation when its modules.status says so.
  [ "$(line "$(dev)" krizygisk_dormant)" = loaded ] || fail 'no marker: loaded'
  true > "$A/zygisk/dormant"
  [ "$(line "$(dev)" krizygisk_dormant)" = requested ] || fail 'marker without modules.status: requested'
  printf 'reporter=daemon\nmodule=AutoSystemBoost|ok\n' > "$K/modules.status"
  [ "$(line "$(dev)" krizygisk_dormant)" = requested ] || fail 'marker not confirmed: requested'
  printf 'dormant.AutoSystemBoost=1\n' >> "$K/modules.status"
  [ "$(line "$(dev)" krizygisk_dormant)" = sleeping ] || fail 'confirmed: sleeping'
  # Only KriZygisk's word from this boot counts: a previous boot's modules.status, or KriZygisk not
  # current (another Zygisk took over and ignores the marker), leaves it at "requested".
  touch -d '2 hours ago' "$K/modules.status"; [ "$(line "$(dev)" krizygisk_dormant)" = requested ] || fail 'stale modules.status: requested'
  touch "$K/modules.status"; touch -d '3 hours ago' "$K/module.prop"
  [ "$(line "$(dev)" krizygisk_dormant)" = requested ] || fail 'KriZygisk not current: requested'
  prop none
  rm -f "$A/zygisk/dormant"; [ "$(line "$(dev)" krizygisk_dormant)" = loaded ] || fail 'marker removed: loaded'
  # Device page, Zygisk page, 13 locales, asbdiag.
  H="$ROOT/webroot/index.html"
  grep -q "T('dev_zygisk_provider_kz_' + value" "$H" && grep -q "\['krizygisk_dormant', 'krizygisk_gate', 'krizygisk_launch'\]" "$H" || fail 'WebUI rows'
  for f in "$ROOT"/webroot/i18n/*.json; do
    for k in krizygisk_dormant krizygisk_gate krizygisk_launch kz_sleeping kz_requested kz_loaded kz_gate_ok kz_gate_safemode \
             kz_gate_unused_open kz_gate_unused_protocol kz_gate_unused_refused kz_gate_unused_no_node kz_gate_unused_config_off kz_gate_unused_unknown; do
      grep -q "\"dev_zygisk_provider_$k\"" "$f" || fail "${f##*/} missing dev_zygisk_provider_$k"
    done
  done
  for k in krizygisk_dormant krizygisk_gate krizygisk_launch; do grep -q "_zd_pfield $k)" "$ROOT/tools/asb_diag.sh" || fail "asbdiag $k"; done
  cmp -s "$ROOT/tools/asb_diag.sh" "$ROOT/system/bin/asbdiag" || fail 'asbdiag copies differ'
  echo 'PASS zygisk KriZygisk v4.1: gate verdict matrix (caps x mode x fallback), launch.status only this boot (old format ok), ASB library sleeping only with KriZygisk confirming it this boot (else requested/loaded), config_off only from config.prop, 13 locales, asbdiag'
)

t_zygisk_krizygisk_events_asbdiag_runtime() (
# KriZygisk idea 8: asbdiag shows the last lines of KriZygisk's events.log in the Zygisk section:
# age and text, package-like tokens masked, module ids kept, control bytes dropped, junk skipped.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL kz events: $*" >&2; fail=1; }
sed -n '/^kz_events_fmt() {/,/^}/p' "$ROOT/tools/asb_diag.sh" > "$T/fn.sh"
[ -s "$T/fn.sh" ] || { echo "FAIL kz events: kz_events_fmt missing in asbdiag" >&2; exit 1; }
. "$T/fn.sh"
o="$(printf '%s\n' '1000000 module zygisk_lsposed did not load in app: dlopen_failed' 'junk line' \
  "$(printf '1003000 canary_start vector\033[31m')" '1090000 bisect step 2 com.example.shop.app half=a' | kz_events_fmt 1093600)"
[ "$(printf '%s\n' "$o" | wc -l | tr -d ' ')" = 3 ] || f "junk line kept or line lost: $o"
[ "$(printf '%s\n' "$o" | sed -n 1p)" = '   1d ago  module zygisk_lsposed did not load in app: dlopen_failed' ] || f "age in days / module id: $o"
[ "$(printf '%s\n' "$o" | sed -n 2p)" = '   1d ago  canary_start vector[31m' ] || f "canary line: $o"
[ "$(printf '%s\n' "$o" | sed -n 3p)" = ' 1h0m ago  bisect step 2 <app> half=a' ] || f "package masked: $o"
printf '%s\n' "$o" | grep -q 'com\.example' && f "package name leaked: $o"
printf '%s\n' "$o" | grep -q "$(printf '\033')" && f "control byte kept: $o"
D="$ROOT/tools/asb_diag.sh"
grep -q '_kz_ev="${_kz_dir:-/data/system_de/kzd}/events.log"' "$D" || f "asbdiag does not read events.log"
grep -q '/data/system_de/kzd /data/system_de/nyazygisk /data/system_de/neozygisk' "$D" || f "asbdiag does not probe KriZygisk work dir"
# A work directory of another Zygisk under a known name is passed over.
mkdir -p "$T/w/kzd" "$T/w/nyazygisk"; echo 'name=OtherZygisk' > "$T/w/kzd/module.prop"; echo 'name=KriZygisk (v4)' > "$T/w/nyazygisk/module.prop"
sed -n '/^_asb_krz_dir() {/,/^}/p' "$ROOT/runtime/asb_zygisk_info.sh" | sed "s#/data/system_de#$T/w#g" > "$T/kd.sh"
[ "$(unset ASB_KRZ_DIR; . "$T/kd.sh"; _asb_krz_dir)" = "$T/w/nyazygisk" ] || f "a foreign kzd directory is taken for KriZygisk's"
grep -q 'tail -n 10 "$_kz_ev" 2>/dev/null | kz_events_fmt' "$D" || f "asbdiag does not show the last 10 events"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || f "system/bin/asbdiag differs from tools/asb_diag.sh"
[ "$fail" = 0 ] && echo 'PASS kz events: asbdiag shows KriZygisk events.log tail with packages masked'
exit "$fail"
)

t_zygisk_krizygisk_jni_signature_runtime() (
# KriZygisk K4 (owner: "Касаемо 4. Да, делать"): asbdiag says whether KriZygisk found this
# build's Zygote native methods. hook.cpp logs "no matching signature for <method>" from zygote
# (tag zygisk-core64/32) when no known variant is registered; the verdict is "matched" only when
# the log still reaches back to zygote's start, otherwise "not known" - never a guess.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; f() { echo "FAIL kz jni: $*" >&2; fail=1; }
sed -n '/^kz_jni_verdict() {/,/^}/p' "$ROOT/tools/asb_diag.sh" > "$T/fn.sh"
[ -s "$T/fn.sh" ] || { echo "FAIL kz jni: kz_jni_verdict missing in asbdiag" >&2; exit 1; }
. "$T/fn.sh"
printf '%s\n' '1764900000.100  1234  1234 E zygisk-core64: no matching signature for nativeForkAndSpecialize; injection will not work on this build' \
  '1764900000.200  1234  1234 E zygisk-core64: no matching signature for nativeSpecializeAppProcess; injection will not work on this build' \
  '1764900000.300  1235  1235 E zygisk-core32: no matching signature for nativeForkAndSpecialize; injection will not work on this build' > "$T/miss"
printf '%s\n' '1764900000.100  1234  1234 W zygisk-core64: JNI_GetCreatedJavaVMs not found' > "$T/novm"
printf '%s\n' '1764900000.100  1234  1234 I zygisk-core64: module loaded' > "$T/clean"
printf '%s\n' '1764900000.100  999  999 E SomeApp: no matching signature for nativeForkAndSpecialize; injection will not work on this build' > "$T/other"
v="$(kz_jni_verdict "$T/miss" 100 200)"
[ "$v" = "mismatch|nativeForkAndSpecialize nativeSpecializeAppProcess" ] || f "mismatch: $v"
[ "$(kz_jni_verdict "$T/miss" 300 200)" = "$v" ] || f "a logged mismatch must stand even when the log does not reach zygote's start"
[ "$(kz_jni_verdict "$T/novm" 100 200)" = "no_vm|JNI_GetCreatedJavaVMs" ] || f "no vm: $(kz_jni_verdict "$T/novm" 100 200)"
[ "$(kz_jni_verdict "$T/clean" 100 200)" = "matched|nativeForkAndSpecialize nativeSpecializeAppProcess nativeForkSystemServer" ] || f "covered clean log: $(kz_jni_verdict "$T/clean" 100 200)"
[ "$(kz_jni_verdict "$T/clean" 200 200)" = "matched|nativeForkAndSpecialize nativeSpecializeAppProcess nativeForkSystemServer" ] || f "log starting with zygote"
[ "$(kz_jni_verdict "$T/clean" 201 200)" = "unknown|" ] || f "rotated log called matched"
[ "$(kz_jni_verdict "$T/clean" '' 200)" = "unknown|" ] || f "no log epoch called matched"
[ "$(kz_jni_verdict "$T/clean" 100 '')" = "unknown|" ] || f "no zygote start called matched"
[ "$(kz_jni_verdict "$T/other" 300 200)" = "unknown|" ] || f "another tag's line counted"
[ "$(kz_jni_verdict "$T/absent" 100 200)" = "matched|nativeForkAndSpecialize nativeSpecializeAppProcess nativeForkSystemServer" ] || f "empty zygisk log with coverage"
D="$ROOT/tools/asb_diag.sh"
grep -q 'logcat -d -b main -v epoch -s zygisk-core64 zygisk-core32' "$D" || f "asbdiag does not read KriZygisk's zygote log"
grep -q '_kj_v="$(kz_jni_verdict "$_kj_log" "$_kj_old" "$_kj_zs")"' "$D" || f "asbdiag does not use the verdict"
grep -q 'P "     zygote jni : matched' "$D" && grep -q 'P "     zygote jni : not known' "$D" || f "asbdiag verdict lines"
grep -q '\[WARN\] KriZygisk found no known JNI signature for' "$D" || f "asbdiag mismatch warning"
# Same three entry points as KriZygisk's hook.cpp.
grep -q 'for (const char \*name :' "$D" && f "native code copied into asbdiag"
cmp -s "$D" "$ROOT/system/bin/asbdiag" || f "system/bin/asbdiag differs from tools/asb_diag.sh"
[ "$fail" = 0 ] && echo "PASS kz jni: asbdiag reports a KriZygisk Zygote JNI signature mismatch per method, a missing VM, matched only when the log reaches zygote's start, and not known otherwise"
exit "$fail"
)

t_zygisk_bench_runtime() (
  # Zygisk provider tester (runtime/asb_zygisk_bench.sh): provider processes by executable path
  # under the registry's module directory, Zygote, 1 warmup + 8 cold starts of Settings with
  # median/IQR/max, refusals before anything starts, the lock, history kept to 30 rows and the
  # comparison with the newest comparable row ("same" while |delta| <= IQR). All of /proc, am,
  # dumpsys, getprop, pm, cmd, pidof and settings are fixtures; modules are never touched.
  set -eu
  ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
  fail() { echo "FAIL zygisk bench: $*" >&2; exit 1; }
  T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
  M="$T/modules"; A="$M/AutoSystemBoost"; P="$T/proc"; B="$T/bin"
  mkdir -p "$A/runtime" "$A/zygisk" "$T/adb" "$T/state" "$T/run" "$T/batt" "$B" "$P/sys/kernel/random"
  cp "$ROOT/runtime/asb_zygisk_providers.sh" "$ROOT/runtime/asb_settings.sh" "$A/runtime/"
  printf 'id=AutoSystemBoost\nversion=V66\n' > "$A/module.prop"; echo smart > "$A/current_profile"
  prov() { mkdir -p "$M/$1"; printf 'id=%s\nname=%s\nversion=%s\n' "$2" "$3" "${4:-1.0}" > "$M/$1/module.prop"; }
  prov zygisksu zygisksu KriZygisk 4.1; prov zygisksu2 other Other; mkdir -p "$M/lsp/zygisk"; prov lsp zygisk_lsposed LSPosed
  echo '1000.50 3000.00' > "$P/uptime"; echo 'MemAvailable:  4000000 kB' > "$P/meminfo"; echo 'b00t-1d' > "$P/sys/kernel/random/boot_id"
  proc() {  # pid exe-target pss private_dirty swap threads utime
    mkdir -p "$P/$1"; ln -s "$2" "$P/$1/exe"
    printf 'Rss: %s kB\nPss: %s kB\nPss_Anon: 999 kB\nPrivate_Dirty: %s kB\nSwap: %s kB\n' $(($3 * 2)) "$3" "$4" "$5" > "$P/$1/smaps_rollup"
    printf 'Name:\tx\nThreads:\t%s\n' "$6" > "$P/$1/status"
    echo "$1 (my proc) S 1 1 0 0 -1 0 0 0 0 0 $7 3 0 0 20 0 1 0 500" > "$P/$1/stat"
  }
  proc 100 "$M/zygisksu/bin/zygiskd64" 1000 800 100 4 10
  proc 101 "$M/zygisksu/bin/zygisk-ptrace64 (deleted)" 200 150 0 2 5
  proc 200 "$M/zygisksu2/bin/zygiskd64" 7777 7777 7777 9 99
  proc 300 /system/bin/app_process64 50000 30000 2000 20 7
  echo 300 > "$T/batt/temp"; echo 80 > "$T/batt/capacity"; echo Discharging > "$T/batt/status"
  echo Awake > "$T/wake"; echo 0 > "$T/therm"; echo 0 > "$T/lowp"; : > "$T/window"; echo com.android.settings > "$T/top"
  cat > "$B/am" <<'S'
#!/bin/sh
echo "$*" >> "$ZT/am.log"
[ "$1" = start ] || exit 0
n="$(cat "$ZT/am.n" 2>/dev/null || echo 0)"; n=$((n + 1)); echo "$n" > "$ZT/am.n"
u="$(cut -d' ' -f15 "$ZT/proc/100/stat")"; sed -i "s/^\(100 (my proc) S 1 1 0 0 -1 0 0 0 0 0\) $u /\1 $((u + 1)) /" "$ZT/proc/100/stat"
t="$(sed -n "${n}p" "$ZT/times")"; printf 'Starting: Intent\nStatus: ok\nLaunchState: COLD\nActivity: x\nTotalTime: %s\nWaitTime: %s\nComplete\n' "${t:-300}" $((${t:-300} + 5))
S
  cat > "$B/dumpsys" <<'S'
#!/bin/sh
case "$1" in
  power) echo "  mWakefulness=$(cat "$ZT/wake")" ;;
  window) cat "$ZT/window" ;;
  thermalservice) echo "Thermal Status: $(cat "$ZT/therm")" ;;
  activity) echo "  topResumedActivity=ActivityRecord{1 u0 $(cat "$ZT/top")/.Settings t9}" ;;
esac
S
  printf '#!/bin/sh\ncase "$1" in ro.build.fingerprint) cat "$ZT/fp" 2>/dev/null || echo OnePlus/x/y:15 ;; persist.device_config.runtime_native.usap_pool_enabled) echo false ;; esac\n' > "$B/getprop"
  printf '#!/bin/sh\n[ "$2" = com.android.settings ] && echo package:/system/priv-app/Settings/Settings.apk\n' > "$B/pm"
  printf '#!/bin/sh\necho "priority=0 preferredOrder=0"\necho com.android.settings/.Settings\n' > "$B/cmd"
  printf '#!/bin/sh\n[ "$1" = zygote64 ] && echo 300\n' > "$B/pidof"
  printf '#!/bin/sh\n[ "$1 $2 $3" = "get global low_power" ] && cat "$ZT/lowp"\n' > "$B/settings"
  printf '#!/bin/sh\necho 100\n' > "$B/getconf"; printf '#!/bin/sh\nexit 0\n' > "$B/sleep"
  chmod 755 "$B"/*
  zb() { env -u KSU -u APATCH -u ZYGISK_ENABLED ZT="$T" PATH="$B:/usr/bin:/bin" MODDIR="$A" ASB_ZB_MODULES="$M" ASB_ZB_ADB="$T/adb" \
           ASB_ZB_PROC="$P" ASB_ZB_STATE="$T/state" ASB_ZB_RUN="$T/run" ASB_ZB_BATT="$T/batt" sh "$ROOT/runtime/asb_zygisk_bench.sh" "$@"; }
  kv() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
  times() { : > "$T/times"; for x in "$@"; do echo "$x" >> "$T/times"; done; rm -f "$T/am.n"; : > "$T/am.log"; }
  starts() { grep -c '^start -W -S -n com.android.settings/.Settings$' "$T/am.log" || true; }
  snap() { (cd "$M" && find . -print | LC_ALL=C sort; cat "$M"/*/module.prop) | sha256sum; }
  before="$(snap)"
  [ "$(zb last | head -n 2 | tr '\n' ' ')" = 'schema=1 state=none ' ] || fail 'last before any run'

  times 900 340 300 370 310 360 320 350 330; o="$(zb run)"
  [ "$(printf '%s\n' "$o" | head -n 2 | tr '\n' ' ')" = 'schema=1 state=done ' ] || fail "first run: $o"
  for e in provider_kind=krizygisk provider_display=KriZygisk provider_version=4.1 provider_scope=module prov_n=2 prov_pss_kb=1200 \
           prov_pdirty_kb=950 prov_swap_kb=100 prov_threads=6 prov_cpu_test_ticks=9 prov_cpu_test_ms=90 zy_pss_kb=50000 zy_pdirty_kb=30000 \
           zy_threads=20 cold_n=8 cold_discarded=0 cold_med_ms=335 cold_min_ms=300 cold_max_ms=370 cold_iqr_ms=40 wait_med_ms=340 \
           zmods=1 asb_zlib=loaded profile=smart charging=0 level=80 bat_temp_dc=300 uptime_s=1000 cmp_verdict=none; do
    printf '%s\n' "$o" | grep -qx "$e" || fail "first run lacks $e: $o"
  done
  [ "$(starts)" = 9 ] && grep -qx 'force-stop com.android.settings' "$T/am.log" || fail "1 warmup + 8 starts, then force-stop: $(cat "$T/am.log")"
  [ "$(grep -vc '^#' "$T/state/zygisk_bench.tsv")" = 1 ] && head -n 1 "$T/state/zygisk_bench.tsv" | grep -q '^#ts	boot_id	' || fail 'history row/header'
  [ "$(zb last)" = "$o" ] || fail 'last differs from the run output'
  zb history | grep -q "	KriZygisk	4.1	module	" || fail 'history verb'
  [ ! -e "$T/run/zbench.lock" ] || fail 'lock left behind'

  # Same conditions, +20 ms with the same spread: within the IQR -> no visible difference.
  times 900 360 320 390 330 380 340 370 350; o="$(zb run)"
  [ "$(kv "$o" cmp_verdict)" = same ] && [ "$(kv "$o" cmp_delta_ms)" = 20 ] && [ "$(kv "$o" cmp_cold_med_ms)" = 335 ] \
    && [ "$(kv "$o" cmp_provider)" = KriZygisk ] && [ "$(kv "$o" cmp_prov_mem_delta_kb)" = 0 ] || fail "within IQR: $o"
  printf '%s\n' "$o" | grep -q '^hist=KriZygisk|4.1|335|40|' || fail "earlier runs: $o"
  # +100 ms: a measured difference against the newest comparable row (355 ms).
  times 900 460 420 490 430 480 440 470 450; o="$(zb run)"
  [ "$(kv "$o" cmp_verdict)" = diff ] && [ "$(kv "$o" cmp_delta_ms)" = 100 ] && [ "$(kv "$o" cmp_cold_med_ms)" = 355 ] || fail "beyond IQR: $o"
  printf '%s\n' "$o" | grep -q '%' && fail "a percentage in the output: $o"
  # Charging is part of the comparison key: no comparable row.
  echo Charging > "$T/batt/status"; times; o="$(zb run)"
  [ "$(kv "$o" charging)" = 1 ] && [ "$(kv "$o" cmp_verdict)" = none ] || fail "charging compared with battery runs: $o"
  echo Discharging > "$T/batt/status"
  # So is the kernel build: a rebuild of one version differs only by its stack id.
  mkdir -p "$A/runtime"; cp "$ROOT/runtime/asb_kernel_id.sh" "$A/runtime/"; echo stack_id=k-aaaaaaaaaaaa > "$T/caps"; export ASB_KRILIKD_CAPS="$T/caps"
  times 900 460 420 490 430 480 440 470 450; o="$(zb run)"; [ "$(kv "$o" cmp_verdict)" = none ] || fail "compared with another kernel build: $o"
  times 900 460 420 490 430 480 440 470 450; o="$(zb run)"; [ "$(kv "$o" cmp_verdict)" = same ] || fail "one kernel build is not compared with itself: $o"
  unset ASB_KRILIKD_CAPS; rm -f "$A/runtime/asb_kernel_id.sh"

  # Refusals: nothing starts and no row is written.
  rows="$(grep -vc '^#' "$T/state/zygisk_bench.tsv")"
  refuse() {  # reason setup undo
    eval "$2"; times; o="$(zb run)"; eval "$3"
    [ "$(kv "$o" state)" = refused ] && [ "$(kv "$o" reason)" = "$1" ] || fail "$1 not refused: $o"
    [ ! -s "$T/am.log" ] || fail "$1: am was called: $(cat "$T/am.log")"
    [ "$(grep -vc '^#' "$T/state/zygisk_bench.tsv")" = "$rows" ] || fail "$1 wrote a history row"
  }
  refuse screen_off 'echo Asleep > "$T/wake"' 'echo Awake > "$T/wake"'
  refuse locked 'echo "    mShowingDream=false mDreamingLockscreen=true" > "$T/window"' ': > "$T/window"'
  refuse hot 'echo 2 > "$T/therm"' 'echo 0 > "$T/therm"'
  refuse hot 'echo 425 > "$T/batt/temp"' 'echo 300 > "$T/batt/temp"'
  refuse battery_saver 'echo 1 > "$T/lowp"' 'echo 0 > "$T/lowp"'
  refuse battery_saver 'echo 12 > "$T/batt/capacity"' 'echo 80 > "$T/batt/capacity"'
  refuse boot_settling 'echo "120.00 200.00" > "$P/uptime"' 'echo "1000.50 3000.00" > "$P/uptime"'
  refuse provider_ambiguous 'prov rz rezygisk ReZygisk' 'rm -rf "$M/rz"'

  # The lock: a fresh one answers busy without starting anything; a stale one is taken over.
  mkdir "$T/run/zbench.lock"; times; o="$(zb run)"
  [ "$(kv "$o" state)" = busy ] && [ ! -s "$T/am.log" ] && [ -d "$T/run/zbench.lock" ] || fail "busy: $o"
  touch -d '2020-01-01 00:00:00' "$T/run/zbench.lock"; times; o="$(zb run)"
  [ "$(kv "$o" state)" = done ] && [ ! -e "$T/run/zbench.lock" ] || fail "stale lock: $o"

  # Another window on top twice in a row: failed, Settings still force-stopped, no row.
  rows="$(grep -vc '^#' "$T/state/zygisk_bench.tsv")"; echo com.other.app > "$T/top"; times; o="$(zb run)"; echo com.android.settings > "$T/top"
  [ "$(kv "$o" state)" = failed ] && [ "$(kv "$o" reason)" = launch_invalid ] && grep -qx 'force-stop com.android.settings' "$T/am.log" \
    && [ "$(grep -vc '^#' "$T/state/zygisk_bench.tsv")" = "$rows" ] || fail "launch_invalid: $o"
  [ "$(kv "$o" cold_n)" = 0 ] || fail "no valid launch counted as one: $o"

  # A per-tap token: the same tap asked again never measures twice.
  times; o="$(zb run tap-1)"
  [ "$(kv "$o" state)" = done ] && [ "$(kv "$o" run_id)" = tap-1 ] || fail "token run: $o"
  times; [ "$(zb run tap-1)" = "$o" ] && [ ! -s "$T/am.log" ] || fail 'repeat of a finished tap measured again'
  mkdir "$T/run/zbench.lock"; times; o="$(zb run tap-1)"; rmdir "$T/run/zbench.lock"
  [ "$(kv "$o" state)" = busy ] && [ ! -s "$T/am.log" ] || fail "repeat while the lock is held: $o"
  echo tap-2 > "$T/run/zbench.id"; times; o="$(zb run tap-2)"
  [ "$(kv "$o" state)" = failed ] && [ "$(kv "$o" reason)" = interrupted ] && [ ! -s "$T/am.log" ] || fail "repeat of an interrupted tap: $o"

  # A provider module without a running process is not measured as zero.
  mv "$P/100" "$T/p100"; mv "$P/101" "$T/p101"; times; o="$(zb run)"; mv "$T/p100" "$P/100"; mv "$T/p101" "$P/101"
  [ "$(kv "$o" state)" = done ] && [ "$(kv "$o" provider_scope)" = not_running ] && [ "$(kv "$o" prov_n)" = - ] \
    && ! printf '%s\n' "$o" | grep -q '^prov_pdirty_kb=' && ! printf '%s\n' "$o" | grep -q '^cmp_prov_mem_delta_kb=' || fail "provider not running: $o"

  # A built-in provider is not measured as zero; no provider at all is the baseline.
  mkdir -p "$T/adb/ksu/lib/yukizygisk"; printf 'ksud ensure_yukizygisk\n' > "$T/adb/ksud"; mv "$M/zygisksu" "$T/zs"; times; o="$(zb run)"
  [ "$(kv "$o" provider_scope)" = builtin_not_separable ] && [ "$(kv "$o" prov_n)" = - ] || fail "Yuki built-in: $o"
  rm -rf "$T/adb/ksu" "$T/adb/ksud"; times; o="$(zb run)"
  [ "$(kv "$o" state)" = done ] && [ "$(kv "$o" provider_scope)" = none ] && [ "$(kv "$o" zmods)" = 1 ] && [ "$(kv "$o" prov_n)" = - ] || fail "Zygisk module without a provider: $o"
  mv "$M/lsp" "$T/lsp"; times; o="$(zb run)"
  [ "$(kv "$o" state)" = done ] && [ "$(kv "$o" provider_kind)" = none ] && [ "$(kv "$o" provider_scope)" = none ] && [ "$(kv "$o" zmods)" = 0 ] || fail "baseline: $o"
  mv "$T/zs" "$M/zygisksu"; mv "$T/lsp" "$M/lsp"

  # History keeps the last 30 rows under its header.
  r="$(grep -v '^#' "$T/state/zygisk_bench.tsv" | tail -n 1)"
  i=0; while [ $i -lt 40 ]; do printf '%s\n' "$r" >> "$T/state/zygisk_bench.tsv"; i=$((i + 1)); done
  times; zb run > /dev/null
  [ "$(grep -vc '^#' "$T/state/zygisk_bench.tsv")" = 30 ] && [ "$(grep -c '^#' "$T/state/zygisk_bench.tsv")" = 1 ] || fail 'history not trimmed to 30'

  [ "$(snap)" = "$before" ] || fail 'the module tree changed'
  S="$ROOT/runtime/asb_zygisk_bench.sh"
  ! grep -Eq 'setprop|resetprop|curl|wget|/dev/tcm0|settings put|svc |> *"\$MODS' "$S" || fail 'the tester writes system state, modules or the network'
  ! grep -nE '(^|[;&|{(]|[[:space:]]):[[:space:]]*>' "$S" || fail 'special-builtin redirect'
  for wf in build-test.yml build-release.yml; do
    [ "$(grep -c 'runtime/asb_zygisk_bench.sh' "$ROOT/.github/workflows/$wf")" -ge 2 ] || fail "$wf does not ship the script"
  done
  echo 'PASS zygisk bench: provider processes by exe path (deleted binary counted, look-alike module not), Zygote, 1 warmup + 8 cold starts with median/IQR/max, CPU ticks during the test; same/diff/none comparison against the newest comparable row; screen off, locked, hot, battery saver, boot settling and ambiguous refused before any launch; lock busy and stale; launch_invalid force-stops with cold_n=0; per-tap token never measures twice; provider not running and built-in not zero; baseline without provider; 30-row history; modules untouched'
)

_asb_tests() { declare -F | awk '$3 ~ /^t_/ { print substr($3, 3) }'; }
case "${1:-}" in
  --list) _asb_tests ;;
  --source) "_c_${2:?fixture name}" ;;
  *)
    _asb_failed=0
    for _asb_t in ${*:-$(_asb_tests)}; do
      if [ "${ASB_UI_REQUIRE_BROWSER:-0}" = 1 ]; then
        # webui-perf Q2: CI installs Node + Playwright + Chromium and sets this, so a browser or
        # node block that skips itself is a failure there, never a silent pass.
        _asb_o="$(mktemp)"
        "t_$_asb_t" > "$_asb_o" 2>&1
        _asb_rc=$?
        cat "$_asb_o"
        if grep -Eq '^SKIP .*(no node|node (missing|unavailable)|playwright)' "$_asb_o"; then
          printf 'FAILED: %s skipped its node/browser part although ASB_UI_REQUIRE_BROWSER=1\n' "$_asb_t" >&2
          _asb_rc=1
        fi
        rm -f "$_asb_o"
      else
        "t_$_asb_t"
        _asb_rc=$?
      fi
      [ "$_asb_rc" -eq 0 ] || { printf 'FAILED: %s\n' "$_asb_t" >&2; _asb_failed=$((_asb_failed + 1)); }
    done
    [ "$_asb_failed" -eq 0 ]
    ;;
esac
