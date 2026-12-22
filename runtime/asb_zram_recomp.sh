#!/system/bin/sh
# Smart V8 stage 6 (T6): night zram recompression - the owner. The authority desk
# (asb_smart_authority.sh, class "zram") runs it in its five-minute pass, inside the learned night
# window, once granted: `mark` 30 minutes after the learned sleep (every zram page marked idle),
# `run` two hours later (the pages still idle are the cold ones: recompressed with the secondary,
# denser algorithm, at most MAX_PAGES), on the charger or with the screen off, once a night, and
# never later than 45 minutes before the learned wake. Only on the KRILIKD kernel
# (/sys/kernel/krilikd/caps) with the secondary algorithm already set up at boot (recomp_algorithm
# shows "#1: ... [algo]" - it cannot be set once zram is initialised, so it is never written here)
# and the recompress and idle nodes; anything else is "hidden" (G7). It writes no setting: the
# pages it recompressed decompress by themselves when touched. mm_stat before and after give the
# KiB the pass saved (mem_used_total).
#
#   probe | mark | run | status
case "${KSH_VERSION:-}" in *KSH*) printf() { case "$#:$1" in '2:%s\n') print -r -- "$2" ;; '2:%s') print -rn -- "$2" ;; *) command printf "$@" ;; esac; } ;; esac  # asb_settings.sh: no printf process
ZD="${ASB_ZR_DIR:-/sys/block/zram0}"
KR="${ASB_ZR_KRILIKD:-/sys/kernel/krilikd/caps}"
OUT="${ASB_ZR_OUT:-/dev/.asb/smart_zram_recomp.txt}"
HIST="${ASB_ZR_HIST:-/data/adb/asb/smart_auth/zram_hist}"
MAXP="${ASB_ZR_MAX_PAGES:-65536}"
case "$MAXP" in ''|*[!0-9]*) MAXP=65536 ;; esac
[ "$MAXP" -gt 262144 ] && MAXP=262144

_now() { case "${ASB_ZR_NOW:-}" in ''|*[!0-9]*) date +%s 2>/dev/null || echo 0 ;; *) echo "$ASB_ZR_NOW" ;; esac; }
_algo() { sed -n 's/^#[0-9]*:.*\[\([a-z0-9_-]*\)\].*/\1/p' "$ZD/recomp_algorithm" 2>/dev/null | head -n 1; }
_probe() {
  [ -e "$KR" ] || { echo 'supported=0|why=stock_kernel'; return 1; }
  [ -r "$ZD/recomp_algorithm" ] || { echo 'supported=0|why=no_recomp_node'; return 1; }
  _a="$(_algo)"
  [ -n "$_a" ] || { echo 'supported=0|why=no_secondary_algorithm'; return 1; }
  { [ -w "$ZD/recompress" ] && [ -w "$ZD/idle" ]; } || { echo 'supported=0|why=no_recompress_or_idle_node'; return 1; }
  echo "supported=1|why=ok|algo=$_a"
}
_used_kb() { awk '{ if ($3 ~ /^[0-9]+$/) print int($3 / 1024) }' "$ZD/mm_stat" 2>/dev/null; }
_put() { mkdir -p "${OUT%/*}" 2>/dev/null; printf '%s\n' "$1" > "$OUT.t" 2>/dev/null && mv -f "$OUT.t" "$OUT"; }
_hist() { mkdir -p "${HIST%/*}" 2>/dev/null; { [ -f "$HIST" ] && tail -n 29 "$HIST"; printf '%s\n' "$1"; } > "$HIST.t" 2>/dev/null && mv -f "$HIST.t" "$HIST"; }

case "${1:-status}" in
  probe) _probe; exit 0 ;;
  mark)
    _pr="$(_probe)" || { echo "result=hidden|$_pr"; exit 1; }
    if echo all > "$ZD/idle" 2>/dev/null; then _r="result=marked|at=$(_now)"; else _r="result=failed|at=$(_now)|step=mark"; fi
    _put "$_r"; echo "$_r" ;;
  run)
    _pr="$(_probe)" || { echo "result=hidden|$_pr"; exit 1; }
    _a="${_pr##*algo=}"
    _b="$(_used_kb)"
    if echo "type=idle max_pages=$MAXP" > "$ZD/recompress" 2>/dev/null; then _st=ok; else _st=failed; fi
    _e="$(_used_kb)"
    _sv=-1
    case "$_b:$_e" in *[!0-9:]*|:*|*:) ;; *) _sv=$((_b - _e)) ;; esac
    _r="result=$_st|at=$(_now)|algo=$_a|max_pages=$MAXP|used_kib_before=${_b:--1}|used_kib_after=${_e:--1}|saved_kib=$_sv"
    _put "$_r"; _hist "$_r"; echo "$_r" ;;
  status)
    _probe
    cat "$OUT" 2>/dev/null || echo 'result=none'
    true ;;
  *) echo 'result=bad_request'; exit 2 ;;
esac
exit 0
