#!/system/bin/sh
# asb_kernel_id.sh - which kernel is running, for everything that keeps a value per kernel build:
# stock values of kernel controls and I/O schedulers, the passport, Evolution, the Zygisk tester.
#
# uname is not proof: SUSFS can answer it with a fixed text that survives a kernel flash.
# /proc/version carries the same release and version and is not rewritten, so on a phone without
# a spoof the result is what uname says. A KRILIKD build also names its exact component stack,
# because its version text is the same in every rebuild.
#
# Source it, then: asb_kernel_read   sets AK_REL, AK_VER and AK_STACK (no process started)
#                  asb_kernel_id     prints "release|version" and "|stack" when there is one
#                  asb_kernel_is ID  the saved id names this kernel, in today's form or as uname
#                                    gave it to an older ASB; AK_OLD=1 says it was the older one
asb_kernel_read() {
  AK_REL=''; AK_VER=''; AK_STACK=''; _ak_l=''
  [ -r "${ASB_PROC_VERSION:-/proc/version}" ] && read -r _ak_l < "${ASB_PROC_VERSION:-/proc/version}" 2>/dev/null
  case "$_ak_l" in
    'Linux version '*' #'*) AK_REL="${_ak_l#Linux version }"; AK_REL="${AK_REL%% *}"; AK_VER="#${_ak_l##* #}" ;;
    *) AK_REL="$(uname -r 2>/dev/null)"; AK_VER="$(uname -v 2>/dev/null)" ;;
  esac
  [ -r "${ASB_KRILIKD_CAPS:-/sys/kernel/krilikd/caps}" ] || return 0
  while IFS='=' read -r _ak_k _ak_v; do
    [ "$_ak_k" = stack_id ] || continue
    case "$_ak_v" in ''|*[!a-z0-9-]*) ;; *) AK_STACK="$_ak_v" ;; esac
    break
  done < "${ASB_KRILIKD_CAPS:-/sys/kernel/krilikd/caps}" 2>/dev/null
  return 0
}
asb_kernel_id() { asb_kernel_read; printf '%s\n' "$AK_REL|$AK_VER${AK_STACK:+|$AK_STACK}"; }
# An older ASB saved the uname text. Refusing it would take the value ASB itself wrote for this
# kernel's own; the callers replace it with today's form at their next write.
asb_kernel_is() {
  AK_OLD=0; asb_kernel_read
  [ "$1" = "$AK_REL|$AK_VER${AK_STACK:+|$AK_STACK}" ] && return 0
  [ "$1" = "$(uname -r 2>/dev/null)|$(uname -v 2>/dev/null)" ] || return 1
  AK_OLD=1
}
