#!/system/bin/sh
# KernelSU quick userspace restart (ksud soft-reboot) runs this stage first, then post-fs-data,
# the service stage and boot-completed again. Without it the previous ASB service stack kept
# running and a second one started next to it. Stop ASB's own processes (exact command lines,
# runtime/asb_lifecycle.sh) and note the restart for the update status; the service stage that
# follows starts one new stack.
MODDIR="${0%/*}"
[ -f "$MODDIR/runtime/asb_update_apply.sh" ] || exit 0
MODDIR="$MODDIR" sh "$MODDIR/runtime/asb_update_apply.sh" soft-restart >/dev/null 2>&1
exit 0
