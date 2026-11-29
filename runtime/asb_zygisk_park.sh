#!/system/bin/sh
# KernelSU-Next hides the WebUI and action of a module whose zygisk/ folder has files while no
# Zygisk provider runs, so ASB sets its own libraries aside when no provider is there and brings
# them back when one is. V66 test31: the decision comes from the shared provider registry
# (asb_zygisk_providers.sh) and is fail-safe - unknown, ambiguous, partial or unreadable
# evidence changes nothing (the libraries stay as they are). Only ASB's own two folders are
# ever renamed; nothing is deleted; a failed rename is reported as failed.
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
ON="$MODDIR/zygisk"
OFF="$MODDIR/zygisk.off"
SEEN="${ASB_ZP_SEEN:-/data/adb/asb/zygisk_provider_seen}"
REG="${ASB_ZP_REGISTRY:-$MODDIR/runtime/asb_zygisk_providers.sh}"
# shellcheck disable=SC1090
. "$REG" || { echo 'asb_libraries=unknown'; echo 'park_result=failed'; echo 'parking_reason=registry_missing'; exit 1; }

zp_state() {
  if [ -d "$ON" ] && [ -d "$OFF" ]; then echo both
  elif [ -d "$ON" ]; then echo active
  elif [ -d "$OFF" ]; then echo parked
  else echo none
  fi
}

zp_seen_mark() {
  if [ "$1" = 1 ]; then
    [ -f "$SEEN" ] && return 0
    mkdir -p "${SEEN%/*}" 2>/dev/null
    true > "$SEEN" 2>/dev/null
  else
    rm -f "$SEEN" 2>/dev/null
  fi
  return 0
}

# One rename of ASB's own folder, checked afterwards. $1 from, $2 to.
_zp_move() {
  [ -d "$1" ] && [ ! -L "$1" ] || { RESULT=failed; REASON="${REASON}:source_not_asb_dir"; return 1; }
  [ -e "$2" ] && { RESULT=unchanged; REASON="${REASON}:destination_exists"; return 1; }
  if mv "$1" "$2" 2>/dev/null && [ -d "$2" ] && [ ! -e "$1" ]; then return 0; fi
  RESULT=failed; REASON="${REASON}:rename_failed"; return 1
}

# $1: boot | unpark. unpark (the post-boot pass) never parks.
zp_apply() {
  zp_registry; RESULT=unchanged; REASON="$REASON"
  _s="$(zp_state)"
  if [ "$_s" = both ]; then DECISION=no_mutation; REASON="${REASON}:both_folders_present_manual_recovery"; return 0; fi
  case "$DECISION" in
    allow_unpark)
      zp_seen_mark 1
      [ "$_s" = parked ] && _zp_move "$OFF" "$ON" && RESULT=unparked ;;
    allow_park)
      if [ "$1" = unpark ]; then zp_seen_mark 0; return 0; fi
      # A provider seen on an earlier pass and gone at this boot is given one boot of grace:
      # the post-boot pass decides (and forgets the sighting) - never a park on a stale view.
      if [ -f "$SEEN" ]; then REASON="${REASON}:boot_grace_after_sighting"; return 0; fi
      [ "$_s" = active ] && _zp_move "$ON" "$OFF" && RESULT=parked ;;
    *) : ;;
  esac
  return 0
}

_zp_report() {
  echo "asb_libraries=$(zp_state)"
  echo "park_result=$RESULT"
  echo "parking_decision=$DECISION"
  echo "parking_reason=$REASON"
  echo "provider_kind=$KIND"
  echo "provider_family=$FAMILY"
}

case "${1:-status}" in
  boot) zp_apply boot; _zp_report ;;
  unpark) zp_apply unpark; _zp_report ;;
  status)
    zp_registry
    case "$DECISION" in allow_unpark) echo provider=present ;; allow_park) echo provider=absent ;; *) echo provider=unknown ;; esac
    if [ -f "$SEEN" ]; then echo provider_seen=1; else echo provider_seen=0; fi
    echo "asb_libraries=$(zp_state)"
    echo "parking_decision=$DECISION"
    echo "parking_reason=$REASON"
    echo "provider_kind=$KIND"
    echo "provider_family=$FAMILY"
    ;;
  *)
    echo "usage: $0 boot|unpark|status" >&2
    exit 2
    ;;
esac
