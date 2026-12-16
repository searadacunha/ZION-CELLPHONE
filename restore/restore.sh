#!/bin/bash
# Undo pending phone changes from restore/journal.tsv, newest first.
#   restore/restore.sh            undo every group
#   restore/restore.sh <group>    undo one group (e.g. G1)
#   restore/restore.sh --dry-run [group]
# Installed apps are listed, not uninstalled (uninstalling deletes their data): remove them by hand if wanted.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
DRY=0; [ "${1:-}" = --dry-run ] && { DRY=1; shift; }
WANT=${1:-}
J=restore/journal.tsv
fail() { echo "restore: $*" >&2; exit 1; }
[ $# -le 1 ] && [ "$WANT" != ALL ] && [[ $WANT != -* ]] || fail "usage: $0 [--dry-run] [group]"
run() {
  if [ $DRY = 1 ]; then echo "would: $*"
  else a shell "$@" || fail "failed $op for $target in $g; check device state before retrying"
  fi
}
q() {  # one argument for the phone's shell, whatever it holds. No ${1//\'/...}: bash 3.2 (the Mac's /bin/bash, and CI's
  # bash) mangles a quote in the replacement and sent 'it\'\\'\'s' to the phone (found by the first CI run, 18/11)
  local s=$1 out=
  while [[ $s == *\'* ]]; do out+="${s%%\'*}'\\''"; s=${s#*\'}; done
  printf "'%s'" "$out$s"
}

# Read and validate before the first change. A BSD-only tail -r in a pipeline
# used to turn read errors into successful restores on GNU systems.
before=$(cksum < "$J") || fail "cannot read $J"
last=$(tail -c 1 "$J") || fail "cannot read $J"
[ -z "$last" ] || fail "incomplete last line in $J"
pending=$(awk -v want="$WANT" -f restore/pending.awk "$J") || fail "cannot plan restore from $J"
[ -n "$pending" ] || { echo "nothing to restore"; exit 0; }
if [ $DRY = 0 ]; then
  . ./adb.sh || fail "cannot load adb.sh"
  a get-state | grep -qx device || { echo "Seeker not connected"; exit 2; }
fi
while IFS=$'\t' read -r t g op target old new; do
  case $op in
    disable) run pm enable --user 0 "$target" ;;
    setting) ns=${target%%/*}; key=${target#*/}
             if [ "$old" = null ]; then run settings delete "$ns" "$key"; else run settings put "$ns" "$key" "$(q "$old")"; fi ;;
    install) echo "installed by SEEKER-ZERO, kept: $target (uninstall: adb shell pm uninstall $target)" ;;
    revoke)  pkg=${target% *}; perm=${target#* }
             run pm clear-permission-flags "$pkg" "$perm" user-set; run pm grant "$pkg" "$perm" ;;
    role)    if [ "$old" = - ]; then run cmd role remove-role-holder "$target" "$new" 0
             else for h in ${old//;/ }; do run cmd role add-role-holder "$target" "$h" 0; done; fi ;;
    ime)     run ime set "$old" ;;
    appop)   run appops set --uid "${target% *}" "${target#* }" "$old" ;;
    doze)    run dumpsys deviceidle whitelist "-$target" ;;
    start)   echo "$target: stops by itself at the next reboot" ;;
    wallpaper) run am start -n zero.seeker.launcher/.Main --es wallpaper restore ;;  # the launcher puts its saved copy back
    netblock|netallow)
             enabled=false; [ "$old" = "$target:allow" ] && enabled=true
             run cmd connectivity set-package-networking-enabled "$enabled" "$target"
             if [ $DRY = 0 ]; then
               state=$(a shell cmd connectivity get-package-networking-enabled "$target") || fail "cannot read $target state"
               [ "${state//$'\r'/}" = "$old" ] || fail "network state did not revert for $target"
             fi ;;
    netchain) run cmd connectivity set-chain3-enabled "$old"
              if [ $DRY = 0 ]; then
                state=$(a shell cmd connectivity get-chain3-enabled) || fail "cannot read chain state"
                expected=chain:disabled; [ "$old" = true ] && expected=chain:enabled
                [ "${state//$'\r'/}" = "$expected" ] || fail "chain state did not revert"
              fi ;;
    *) fail "unknown op $op for $target" ;;
  esac
done <<< "$pending"
if [ $DRY = 0 ]; then
  [ "$(cksum < "$J")" = "$before" ] || fail "journal changed during restore; review pending changes"
  printf '%s\t%s\trestored\t%s\t\t\n' "$(date '+%F %T')" "${WANT:-ALL}" "restore.sh" >> "$J" || fail "cannot record restore"
fi
echo "done; check: tests/seedvault_check.sh"
