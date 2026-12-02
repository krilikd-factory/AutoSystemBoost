#!/system/bin/sh
# asb_log_cap.sh - keep a tmpfs log from growing for the whole uptime (V66 test35).
#
# /dev/.asb_profile_state/runtime_apply.log and apply_profile.log live on tmpfs, i.e. in RAM,
# and nothing bounded them within a boot. Once a log passes MAX bytes it is cut to:
#   - its HEAD (the first HEAD bytes, whole lines): the boot lines asbdiag reads - "post-boot
#     policy took N ms", the soter_ lines - stay exactly where they were;
#   - one marker line saying how many lines and bytes were removed, and how many of them
#     were "governor: pid N had died" lines, so asbdiag's restart count stays the total since
#     boot (it adds the "deaths=" figures of the marker lines to what it still finds);
#   - its TAIL (the last TAIL bytes, whole lines): the recent lines a report needs.
# A second cut folds the earlier marker's figures into the new one, so nothing is counted
# twice and nothing is lost. A log under MAX is not touched; the check is one `wc -c`.
# During an infinite-log capture the removed lines go to the capture folder instead of away.
#
# Sourced by service.sh (the half-hour step of the existing five-minute pass) and by
# apply_profile.sh (once per profile switch). Run directly: asb_log_cap.sh FILE [MAX HEAD TAIL]

asb_log_cap() {
  _lc_f="$1"; _lc_max="${2:-262144}"; _lc_head="${3:-65536}"; _lc_tail="${4:-131072}"
  [ -f "$_lc_f" ] || return 0
  _lc_sz="$(wc -c < "$_lc_f" 2>/dev/null | tr -d ' ')"
  case "$_lc_sz" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_lc_sz" -gt "$_lc_max" ] || return 0
  _lc_now="$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null || echo now)"
  # While an infinite-log capture runs, the removed middle is not dropped: it is appended to
  # the capture folder (on /data, not RAM) as <log>.cut.log, so the capture keeps every line.
  _lc_spill=""
  _lc_lock="${ASB_LOG_CAP_CAPTURE_LOCK:-/data/adb/asb/logkit/full_day_webui.lock}"
  _lc_pid=""; [ -f "$_lc_lock/pid" ] && _lc_pid="$(tr -dc '0-9' < "$_lc_lock/pid" 2>/dev/null)"
  if [ -n "$_lc_pid" ] && kill -0 "$_lc_pid" 2>/dev/null; then
    _lc_out="$(head -n 1 "$_lc_lock/output_dir" 2>/dev/null)"
    case "$_lc_out" in /*) [ -d "$_lc_out" ] && [ -w "$_lc_out" ] && _lc_spill="$_lc_out/${_lc_f##*/}.cut.log" ;; esac
  fi
  LC_ALL=C awk -v total="$_lc_sz" -v hb="$_lc_head" -v tb="$_lc_tail" -v now="$_lc_now" -v spill="$_lc_spill" '
    function marker() {
      printf "[%s] asb_log_cap: removed lines=%d bytes=%d deaths=%d (log kept to its first and last lines)\n", now, nl, nb, nd
      done = 1
    }
    {
      len = length($0) + 1; pos += len
      if (pos <= hb) { print; next }
      if (pos > total - tb) { if (!done) marker(); print; next }
      if (index($0, "asb_log_cap: removed lines=")) {
        s = $0; sub(/.*removed lines=/, "", s); split(s, a, /[^0-9]+/)
        t = $0; sub(/.* bytes=/, "", t); split(t, b, /[^0-9]+/)
        u = $0; sub(/.* deaths=/, "", u); split(u, c, /[^0-9]+/)
        nl += a[1]; nb += b[1]; nd += c[1]
        next
      }
      nl++; nb += len
      if (spill != "") print >> spill
      if ($0 ~ /governor: pid [0-9]+ had died/) nd++
    }
    END { if (!done) marker() }' "$_lc_f" > "$_lc_f.cap.$$" 2>/dev/null \
    && cat "$_lc_f.cap.$$" > "$_lc_f" 2>/dev/null
  rm -f "$_lc_f.cap.$$" 2>/dev/null
  return 0
}

case "${0##*/}" in
  asb_log_cap.sh) [ -n "${1:-}" ] && asb_log_cap "$@" ;;
esac
