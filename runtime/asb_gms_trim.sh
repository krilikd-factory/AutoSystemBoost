#!/system/bin/sh
# asb_gms_trim.sh - reduce what Google Play services does in the background.
#
# Deliberately NOT a package freezer. Disabling com.google.android.gms breaks push
# notifications, sign-in, payments and the Play Store, and a user who wanted that would
# use a tool built for it. What this does instead is narrow the background work GMS is
# allowed to do while leaving the parts people depend on intact.
#
# Everything here is reversible and recorded: each AppOps mode is kept before the first change
# (asb_appops.sh, gms_appops_orig) and given back as it was found, the standby bucket resets
# itself, and no package is ever disabled.

MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
CONF="$MODDIR/config/governor.conf"
[ -f "$CONF" ] || exit 0
[ -r "$MODDIR/runtime/asb_baseline.sh" ] && . "$MODDIR/runtime/asb_baseline.sh"
[ -r "$MODDIR/runtime/asb_appops.sh" ] && . "$MODDIR/runtime/asb_appops.sh"
command -v asb_appops_set_kept >/dev/null 2>&1 || exit 0

_cfg() {
  grep -E "^[[:space:]]*$1=" "$CONF" 2>/dev/null \
    | head -1 | sed 's/.*=//' | tr -d ' \r' | tr '[:upper:]' '[:lower:]'
}
_has() { command -v "$1" >/dev/null 2>&1; }

GMS=com.google.android.gms
GSB=com.google.android.googlequicksearchbox
GSA=com.google.android.apps.gsa.staticplugins

_lvl="$(_cfg gms_trim)"
case "$_lvl" in stock|lite|strict) : ;; *) _lvl=stock ;; esac

_has cmd || exit 0

# Undo what strict alone does, whenever the level is below strict.
#
# Stock and lite never put these back. Removing GMS from the Doze exemption list through
# deviceidle is persisted by Android (it survives reboot), so strict -> stock left Google
# push outside Doze exemption until ASB was uninstalled, and strict -> lite kept strict's
# RUN_ANY_IN_BACKGROUND=ignore under a level whose description promises it is not set.
# The whitelist is re-added only if this script removed it (marker), so an exemption the
# user or ROM never had is not invented.
GMS_WL_MARK="${ASB_GMS_MARK:-/data/adb/asb/gms_doze_removed}"
# test15: what this run really left behind, for diagnostics - one line
# "outcome=<stock|lite|strict_removed|strict_system_exempt|strict_pushfix>". The setting alone
# read "strict" on phones where Play services stays Doze-exempt and none of strict's Doze step
# is in force. strict_system_exempt = strict was asked for and Play services is still exempt.
GMS_STATE="${ASB_GMS_STATE:-${GMS_WL_MARK%/*}/gms_trim.state}"
_gms_outcome() {
  _go=""; [ -r "$GMS_STATE" ] && read -r _go < "$GMS_STATE" 2>/dev/null
  [ "$_go" = "outcome=$1" ] && return 0
  mkdir -p "${GMS_STATE%/*}" 2>/dev/null
  echo "outcome=$1" > "$GMS_STATE.tmp" 2>/dev/null && mv -f "$GMS_STATE.tmp" "$GMS_STATE" 2>/dev/null
  return 0
}
_gms_undo_strict() {
  asb_appops_give_back "$GMS" RUN_ANY_IN_BACKGROUND ignore || true
  if [ -f "$GMS_WL_MARK" ] && _has dumpsys; then
    dumpsys deviceidle whitelist +"$GMS" >/dev/null 2>&1 && rm -f "$GMS_WL_MARK" 2>/dev/null
  fi
}

if [ "$_lvl" = "stock" ]; then
  _gms_undo_strict
  # Installs from before the marker: stock means the ROM's own list, and every GMS ROM
  # exempts GMS. Absent from the list at stock, it was strict that took it out.
  if _has dumpsys && pm list packages 2>/dev/null | grep -qx "package:$GMS" \
     && ! dumpsys deviceidle whitelist 2>/dev/null | grep -q ",$GMS,"; then
    dumpsys deviceidle whitelist +"$GMS" >/dev/null 2>&1 || true
  fi
  # Hand everything back. Push, location and sync return to the mode found before ASB
  # (issue #29: not a blanket "allow" over what the user or the ROM had set).
  asb_appops_give_back "$GMS" WAKE_LOCK allow || true
  asb_appops_give_back "$GMS" PSEUDO_LOCATION_REPORTING ignore || true
  asb_appops_give_back "$GSB" RUN_IN_BACKGROUND ignore || true
  am set-standby-bucket "$GMS" active                         >/dev/null 2>&1 || true
  am set-standby-bucket "$GSB" active                         >/dev/null 2>&1 || true
  _gms_outcome stock
  echo "gms trim: stock - nothing restricted"
  exit 0
fi

# --- lite ---------------------------------------------------------------------------
# Location reporting and the search widget's background work. Neither is needed for a
# notification to arrive, and both run constantly on a stock phone.
asb_appops_set_kept "$GMS" PSEUDO_LOCATION_REPORTING ignore || true
asb_appops_set_kept "$GSB" RUN_IN_BACKGROUND ignore || true
am set-standby-bucket "$GSB" rare                       >/dev/null 2>&1 || true
# GMS itself stays in working_set: pushing it lower is what delays messages.
am set-standby-bucket "$GMS" working_set                >/dev/null 2>&1 || true

if [ "$_lvl" = "lite" ]; then
  _gms_undo_strict
  _gms_outcome lite
  echo "gms trim: lite - location reporting and search background work restricted"
  exit 0
fi

# --- strict -------------------------------------------------------------------------
# The Infirmary's push fix (plan 4 L1) is an explicit owner choice to keep Google push
# exempt; strict then keeps lite's savings and leaves GMS's Doze exemption, background
# mode and bucket alone, the way Doze trimming honors the keep list.
PUSHF="${ASB_NF_PUSHF:-/data/adb/asb/notif_push_fix}"
if grep -q "^$GMS|" "$PUSHF" 2>/dev/null; then
  _gms_undo_strict
  _gms_outcome strict_pushfix
  echo "gms trim: strict - push fix on: GMS stays Doze-exempt, lite restrictions only"
  exit 0
fi
# Additionally drops GMS out of the Doze whitelist. This is the line that actually saves
# battery on a GMS-heavy device, and also the line that can delay a notification by
# minutes while the phone is asleep - which is why it is not in lite and why the WebUI
# says so plainly rather than burying it.
if _has dumpsys; then
  # The ROM's own entry ("system,...") cannot be removed, so it is looked for first: with it in
  # place taking the user entry out saves nothing, and every run took it out and put it back.
  if dumpsys deviceidle whitelist 2>/dev/null | grep -q "system,$GMS,"; then
    _gms_undo_strict
    _gms_outcome strict_system_exempt
    echo "gms trim: strict - GMS is system-exempt on this ROM, Doze removal not possible; lite restrictions only"
    exit 0
  fi
  # Marked only when the read-back shows it gone, so lite/stock know there is something to give
  # back.
  if dumpsys deviceidle whitelist 2>/dev/null | grep -q "user,$GMS,"; then
    dumpsys deviceidle whitelist -"$GMS" >/dev/null 2>&1
    dumpsys deviceidle whitelist 2>/dev/null | grep -q "user,$GMS," \
      || { mkdir -p "${GMS_WL_MARK%/*}" 2>/dev/null; true > "$GMS_WL_MARK"; }
  fi
fi
# The outcome is what the live list says now, not what was asked for; a list that cannot be
# read (or comes back empty - a real one always holds the ROM's own entries) leaves no claim.
# Read before the background restriction goes on: with GMS still on the list (an entry that
# will not go) that restriction is all cost - pushes can lag and Doze saves nothing - and the
# outcome said "lite in force" while it was applied. Now it is lite that is in force.
_gw=""; _gr=1
if _has dumpsys; then _gw="$(dumpsys deviceidle whitelist 2>/dev/null)"; _gr=$?; fi
case "$_gr:$_gw" in
  [!0]*|0:|*"Can't find service"*) : ;;
  *"system,$GMS,"*|*"user,$GMS,"*)
    _gms_undo_strict
    _gms_outcome strict_system_exempt
    echo "gms trim: strict - GMS is still on the doze whitelist (its entry did not go); lite restrictions only"
    exit 0 ;;
esac
asb_appops_set_kept "$GMS" RUN_ANY_IN_BACKGROUND ignore || true
am set-standby-bucket "$GMS" rare                  >/dev/null 2>&1 || true
case "$_gr:$_gw" in
  [!0]*|0:|*"Can't find service"*) rm -f "$GMS_STATE" 2>/dev/null ;;
  *) _gms_outcome strict_removed ;;
esac
echo "gms trim: strict - GMS removed from the doze whitelist, notifications may lag"
exit 0
