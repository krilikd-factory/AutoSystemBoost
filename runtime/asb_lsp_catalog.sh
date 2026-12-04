#!/system/bin/sh
# asb_lsp_catalog.sh status - plan 4 L7: checked LSPosed fixes for ColorOS, read-only.
#
# ASB ships none of these and installs nothing: the Infirmary lists them with what they fix,
# and this says for each whether it is installed, enabled in LSPosed and scoped to the
# processes its author names. Nothing is written; LSPosed's database is read with the same
# read-only inventory asbdiag uses.
#
#   rom=oplus|other  major=<ColorOS major or ?>  cn=yes|no  lsposed=yes|no  db=ok|<reason>
#   mod_<id>=missing|installed|disabled|enabled|scope   (scope: enabled, a named scope missing)
#   miss_<id>=<missing scopes, comma-separated>
MODDIR="${MODDIR:-/data/adb/modules/AutoSystemBoost}"
LSPD="${ASB_LSPD_DIR:-/data/adb/lspd}"
DB="$LSPD/config/modules_config.db"
GOV="${ASB_GOV_BIN:-$MODDIR/bin/asb}"
set -f

# id | package(s), first found wins | scopes the author names (any of a|b counts)
CATALOG='fcmfix|io.github.artifical0.fcmfix.coloros com.kooritea.fcmfix com.fcmfix.coloros com.kooritea.fcmfix.op15|system,com.oplus.battery
aodnotify|io.github.makish003.aodnotify|com.android.systemui,com.oplus.aod
fkcoloros|*fkcoloros*|system'

_rom() { getprop ro.build.version.oplusrom 2>/dev/null; getprop ro.build.version.oplusrom.display 2>/dev/null; }
_cn() {
  for _rg in ro.vendor.oplus.regionmark ro.oplus.regionmark persist.sys.oplus.region; do
    _rv="$(getprop "$_rg" 2>/dev/null | tr -d ' \r')"
    [ -n "$_rv" ] && { [ "$_rv" = CN ]; return; }
  done
  return 1
}
_inst() { pm path "$1" 2>/dev/null | grep -q '^package:'; }
# A package the catalog names by pattern: from LSPosed's own list first, then Package Manager.
_find() {
  case "$1" in
    \**)
      _pat="$(printf '%s' "$1" | tr -d '*')"
      _hit="$(printf '%s\n' "$INV" | awk -F'|' -v p="$_pat" '$1 == "module" && tolower($2) ~ p { print $2; exit }')"
      [ -n "$_hit" ] || _hit="$(pm list packages "$_pat" 2>/dev/null | sed -n 's/^package://p' | head -n 1 | tr -d '\r')"
      [ -n "$_hit" ] && echo "$_hit" ;;
    *) _inst "$1" && echo "$1" ;;
  esac
}

_r="$(_rom | tr -d '\r' | head -c 40)"
if [ -n "$_r" ]; then echo "rom=oplus"; else echo "rom=other"; fi
_mj="$(printf '%s\n' "$_r" | sed -n 's/^[^0-9]*\([0-9][0-9]*\).*/\1/p' | head -n 1)"
echo "major=${_mj:-?}"
if _cn; then echo "cn=yes"; else echo "cn=no"; fi
INV=''
if [ -d "$LSPD" ]; then
  echo "lsposed=yes"
  if [ -f "$GOV" ]; then
    INV="$("$GOV" --lspd modules "$DB" 2>/dev/null)"
    _st="$(printf '%s\n' "$INV" | sed -n 's/^reason=//p' | head -n 1)"
    [ -n "$_st" ] || { printf '%s\n' "$INV" | grep -qx 'format=v1' && _st=ok || _st=unknown; }
  else
    _st=no_governor
  fi
  echo "db=$_st"
else
  echo "lsposed=no"; echo "db=none"
fi

printf '%s\n' "$CATALOG" | while IFS='|' read -r _id _pkgs _scopes; do
  [ -n "$_id" ] || continue
  _p=''
  for _c in $_pkgs; do _p="$(_find "$_c")" && [ -n "$_p" ] && break; _p=''; done
  if [ -z "$_p" ]; then echo "mod_$_id=missing"; continue; fi
  _row="$(printf '%s\n' "$INV" | awk -F'|' -v p="$_p" '$1 == "module" && $2 == p { print $3; exit }')"
  if [ -z "$_row" ]; then echo "mod_$_id=installed"; continue; fi
  [ "$_row" = 1 ] || { echo "mod_$_id=disabled"; continue; }
  _have="$(printf '%s\n' "$INV" | awk -F'|' -v p="$_p" '$1 == "scope" && $2 == p { print $3 }')"
  _miss=''
  for _s in $(printf '%s' "$_scopes" | tr ',' ' '); do
    _ok=0
    for _a in $(printf '%s' "$_s" | tr '|' ' '); do
      printf '%s\n' "$_have" | grep -qx "$_a" && _ok=1
      [ "$_a" = system ] && printf '%s\n' "$_have" | grep -qx android && _ok=1
    done
    [ "$_ok" = 1 ] || _miss="${_miss:+$_miss,}$_s"
  done
  if [ -n "$_miss" ]; then echo "mod_$_id=scope"; echo "miss_$_id=$_miss"; else echo "mod_$_id=enabled"; fi
done
exit 0
