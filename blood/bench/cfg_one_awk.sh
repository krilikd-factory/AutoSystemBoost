#!/bin/sh
# The settings rows of the digest in one awk instead of several processes per key: what the same
# idea gives without a new language. Used by bench.py only.  $1 conf  $2 snapshot  $3 shipped  $4 wifi
exec awk -v C="$1" -v S="$2" -v D="$3" -v W="$4" '
  function conf(f, V,   l, k, v) {
    while ((getline l < f) > 0) { if (l !~ /^[ \t\r\v\f]*[a-z_]+=/) continue
      k = l; sub(/=.*/, "", k); gsub(/[ \t\r\v\f]/, "", k); v = l; sub(/^[^=]*=/, "", v); sub(/#.*/, "", v); gsub(/[ \t\r]/, "", v); V[k] = v }
    close(f) }
  function row(tag, k, v) { printf "%s\tkey=%s\tvalue=%s\n", tag, k, v }
  BEGIN {
    n = split("wakelock_action ltpo_video night_modem_idle net_screen_off_lte wifi_powersave gms_freeze doze_level doze_trim_whitelist ltpo_force ltpo_idle_speed sustained_temp_mode sustained_temp_enter perf_ceiling_pct cpu_vendor_unlock", K, " ")
    conf(C, V); while ((getline l < S) > 0) { hs = 1; split(l, a, "\t"); if (a[1] == "governor") R[a[2]] = a[3] }
    conf(D, B)
    for (i = 1; i <= n; i++) { k = K[i]; v = V[k]; if (v != "") row("cfg", k, v)
      if (hs) { v = R[k]; if (v == "") v = B[k]
        if (v != "") { row("cfgrec", k, v); if (k == "wifi_powersave" && W == 0) printf "cfgna\tkey=%s\treason=no_wifi\n", k } }
      if (v != "") { gsub(/[,:]/, "", v); h = h (h == "" ? "" : ",") k ":" v } }
    if (W == 0 && h != "") h = h ",no_wifi:1"
    printf "fingerprint\t%s\n", h }'
