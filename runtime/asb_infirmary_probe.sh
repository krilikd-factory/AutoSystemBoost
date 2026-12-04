#!/system/bin/sh
# Infirmary candidates for OnePlus (plan 4, stage 1): diagnosis before treatment.
#
#   asb_infirmary_probe.sh show     key=value lines, read-only
#
# L1 push delivery (FCM): ColorOS can hold Google's push after Play services received it. The
#    probe reads whether GMS, GSF and Play Store are on the Doze allowlist (class only: user,
#    system, excidle_only, absent), the GMS standby bucket and whether FCMFix is installed.
# L2 calls without 3G: with VoLTE unregistered and 2G blocked a call rings into nothing. The
#    probe reads, per inserted SIM slot, whether the enable_2g reason of the allowed network
#    types still allows GSM/GPRS/EDGE, and whether IMS reports itself registered.
# L3 slow GPS: the XTRA CA path in gps.conf (set, does it exist, how many certificates),
#    PSDS/XTRA servers configured, and the platform's own TTFF statistics.
#
# Nothing is written. No identifier is read or printed: the SIM rows are queried for the slot
# index and the allowed-types column only, the Doze list is reduced to a class per package, and
# from the location dump only the two TTFF statistic numbers are kept (never a position).

_run() { "$@" 2>/dev/null; }
_dumpsys() { _run dumpsys "$@"; }

_rom() {
  _v="$(getprop ro.build.version.oplusrom.display 2>/dev/null)"
  [ -n "$_v" ] || _v="$(getprop ro.build.version.oplusrom 2>/dev/null)"
  echo "rom_version=$(printf '%s' "${_v:-unknown}" | tr -cd 'A-Za-z0-9._ -' | cut -c1-40)"
  _r=""
  for _p in ro.vendor.oplus.regionmark ro.oplus.regionmark persist.sys.oplus.region; do
    _r="$(getprop "$_p" 2>/dev/null)"; [ -n "$_r" ] && break
  done
  echo "rom_region=$(printf '%s' "${_r:-unknown}" | tr -cd 'A-Za-z0-9_' | cut -c1-12)"
}

# Doze allowlist class of one package: user | system | excidle_only | absent.
_idle_class() {
  printf '%s\n' "$_IDLE" | awk -F, -v p="$1" '
    $2 == p { if ($1 == "user") u = 1; else if ($1 == "system") s = 1; else if ($1 == "system-excidle") e = 1 }
    END { if (u) print "user"; else if (s) print "system"; else if (e) print "excidle_only"; else print "absent" }'
}

_push() {
  _IDLE="$(_dumpsys deviceidle whitelist | tr -d '\r')"
  if [ -z "$_IDLE" ]; then
    echo "push_idle=unknown"; echo "push_symptom=unknown"
  else
    _g="$(_idle_class com.google.android.gms)"
    echo "push_gms_idle=$_g"
    echo "push_gsf_idle=$(_idle_class com.google.android.gsf)"
    echo "push_vending_idle=$(_idle_class com.android.vending)"
    case "$_g" in user|system) echo "push_symptom=no" ;; *) echo "push_symptom=yes" ;; esac
  fi
  _b="$(_run am get-standby-bucket com.google.android.gms | tr -cd '0-9' | cut -c1-3)"
  echo "push_gms_bucket=${_b:-unknown}"
  _fcm=absent
  for _fp in io.github.artifical0.fcmfix.coloros com.kooritea.fcmfix com.fcmfix.coloros com.kooritea.fcmfix.op15; do
    _run pm path "$_fp" | grep -q '^package:' && { _fcm=installed; break; }
  done
  echo "push_fcmfix=$_fcm"
}

# GSM | GPRS | EDGE in TelephonyManager's network type bitmask (bits 15, 0 and 1).
TWO_G_BITS=32771

_calls() {
  _rows="$(_run content query --uri content://telephony/siminfo --projection sim_id:allowed_network_types_for_reasons | tr -d '\r')"
  _n=0; _blocked=0
  if [ -n "$_rows" ]; then
    _list="$(printf '%s\n' "$_rows" | awk '
      /sim_id=/ {
        s = $0; sub(/.*sim_id=/, "", s); sub(/[^0-9-].*/, "", s)
        if (s == "" || s + 0 < 0) next
        e = "default"
        if (match($0, /enable_2g=[0-9]+/)) e = substr($0, RSTART + 10, RLENGTH - 10)
        print s " " e
      }')"
    while read -r _slot _e; do
      [ -n "$_slot" ] || continue
      _n=$((_n + 1))
      if [ "$_e" = default ]; then _st=default_allowed
      elif [ $((_e & TWO_G_BITS)) -ne 0 ]; then _st=allowed
      else _st=blocked; _blocked=$((_blocked + 1)); fi
      echo "calls_slot${_slot}_2g=$_st"
    done <<EOF
$_list
EOF
  fi
  [ "$_n" -gt 0 ] || echo "calls_2g=unknown"
  _ims="$(_dumpsys phone | grep -oE 'mImsRegistered[ =:]+(true|false)' | head -n 2 | grep -oE 'true|false' | tr '\n' ' ')"
  case "$_ims" in
    *true*) _i=registered ;;
    *false*) _i=not_registered ;;
    *) _i=unknown ;;
  esac
  echo "calls_ims=$_i"
  if [ "$_blocked" -gt 0 ] && [ "$_i" = not_registered ]; then echo "calls_symptom=yes"
  elif [ "$_blocked" -gt 0 ]; then echo "calls_symptom=watch"
  elif [ "$_n" -gt 0 ]; then echo "calls_symptom=no"
  else echo "calls_symptom=unknown"; fi
}

_gnss() {
  _ca=""; _src=""
  for _f in ${ASB_GPS_CONFS:-/odm/etc/gps.conf /vendor/etc/gps.conf /vendor/odm/etc/gps.conf /system/etc/gps.conf}; do
    [ -f "$_f" ] || continue
    _ca="$(sed -n 's/^[[:space:]]*XTRA_CA_PATH[[:space:]]*=[[:space:]]*//p' "$_f" | head -n 1 | tr -d '\r ' | tr -cd 'A-Za-z0-9/._-' | cut -c1-120)"
    [ -n "$_ca" ] && { _src="$_f"; break; }
  done
  _x=no
  if [ -n "$_ca" ]; then
    echo "gnss_xtra_ca_path=$_ca"
    echo "gnss_xtra_ca_source=$_src"
    if [ -d "${ASB_GNSS_ROOT:-}$_ca" ]; then
      _x=yes; echo "gnss_xtra_ca_exists=yes"
      echo "gnss_xtra_ca_certs=$(ls "${ASB_GNSS_ROOT:-}$_ca" 2>/dev/null | grep -c .)"
    else
      echo "gnss_xtra_ca_exists=no"
    fi
  else
    echo "gnss_xtra_ca_path=unset"
  fi
  _ps=0
  for _f in ${ASB_GPS_CONFS:-/odm/etc/gps.conf /vendor/etc/gps.conf /vendor/odm/etc/gps.conf /system/etc/gps.conf} \
    ${ASB_GPS_DEBUG_CONFS:-/vendor/etc/gps_debug.conf /system/etc/gps_debug.conf}; do
    [ -f "$_f" ] || continue
    _ps=$((_ps + $(grep -cE '^[[:space:]]*(LONGTERM_PSDS_SERVER_[0-9]|NORMAL_PSDS_SERVER|REALTIME_PSDS_SERVER|XTRA_SERVER_[0-9])[[:space:]]*=' "$_f")))
  done
  echo "gnss_psds_servers=$_ps"
  _loc="$(_dumpsys location | grep -iE 'ttff' | head -n 6)"
  _mean="$(printf '%s\n' "$_loc" | grep -iE 'mean' | grep -oE '[0-9]+(\.[0-9]+)?' | head -n 1)"
  _cnt="$(printf '%s\n' "$_loc" | grep -iE 'number|count|samples' | grep -oE '[0-9]+' | tail -n 1)"
  echo "gnss_ttff_mean_s=${_mean:-unknown}"
  echo "gnss_ttff_samples=${_cnt:-unknown}"
  if [ -n "$_ca" ] && [ "$_x" = no ]; then echo "gnss_symptom=yes"
  elif [ -n "$_mean" ] && awk -v m="$_mean" 'BEGIN { exit !(m > 30) }'; then echo "gnss_symptom=slow"
  elif [ -n "$_mean" ]; then echo "gnss_symptom=no"
  else echo "gnss_symptom=unknown"; fi
}

case "${1:-show}" in
  show) _rom; _push; _calls; _gnss ;;
  *) echo "usage: $0 show" >&2; exit 2 ;;
esac
