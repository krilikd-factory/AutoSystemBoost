#!/system/bin/sh
# KernelSU hot-install entry (MODULE_HOT_RUN_SCRIPT, set by customize.sh only for an update that
# changes runtime files alone). ksud has already moved the new module into place and runs this
# without arguments, in init's mount namespace, with up to 30 s before it stops waiting.
# Everything else lives in asb_update_apply.sh ("hot").
MODDIR="${0%/*}"
MODDIR="${MODDIR%/runtime}"
exec sh "$MODDIR/runtime/asb_update_apply.sh" hot
