#!/bin/bash
# Per-app network block without root and without a VPN: Android's own firewall chain FIREWALL_CHAIN_OEM_DENY_3, driven
# by the shell user (adb, or Shizuku's rish on the phone). Every change goes to restore/journal.tsv (undo: restore.sh).
#   privacy/firewall.sh block PKG...     cut PKG off every network (Wi-Fi and mobile)
#   privacy/firewall.sh allow PKG...     give it back
#   privacy/firewall.sh status           chain on/off, and the state of every package journaled here
#   privacy/firewall.sh reapply          after a reboot (Android forgets the chain): block again what the journal says
# Never for the Seed Vault, Solana apps, Android core, Termux, Shizuku or this launcher (same list as debloat/ops.sh).
set -u
cd "$(dirname "$0")/.." && . ./adb.sh
GROUP=${GROUP:-P12-firewall}
. debloat/ops.sh || exit 1
cmd=${1:-status}; shift || true
state() {
  local result
  result=$(a shell cmd connectivity get-package-networking-enabled "$1") || return 1
  printf '%s\n' "${result//$'\r'/}"
}
chain() { a shell cmd connectivity get-chain3-enabled 2>&1 | tr -d '\r'; }  # "chain:enabled" or "chain:disabled" (seen on the Seeker, 13/11)
chain_on() {  # stops the script if the chain cannot be turned on: a block would be journaled but not real
  case $(chain) in
    chain:enabled) return 0 ;;
    chain:disabled) ;;
    *) echo "chain3 unavailable on this build: $(chain)"; exit 1 ;;
  esac
  log netchain chain3 false true || exit 1
  a shell cmd connectivity set-chain3-enabled true || exit 1
  [ "$(chain)" = chain:enabled ] || { echo "chain3 could not be enabled: $(chain)"; exit 1; }; }
system_uid() {  # a uid under 10000 is shared by Android itself (system_server, phone, network stack): never cut it off
  local uid; uid=$(a shell pm list packages -U "$1" | tr -d '\r' | grep -m1 "^package:$1 " | sed 's/.*uid://; s/,.*//')
  [[ ! $uid =~ ^[0-9]+$ ]] || [ "$uid" -lt 10000 ]; }
case $cmd in
  block|allow)
    [ $# -gt 0 ] || { echo "usage: $0 $cmd PKG..."; exit 2; }
    for p in "$@"; do
      if [[ $p =~ $PROTECTED || $p =~ ^(com\.termux|moe\.shizuku\.privileged\.api|zero\.seeker\.launcher)$ ]]; then echo "REFUSED (protected): $p"; continue; fi
      a shell pm list packages "$p" | tr -d '\r' | grep -Fqx "package:$p" || { echo "skip (not installed): $p"; continue; }
      if [ "$cmd" = block ] && system_uid "$p"; then echo "REFUSED (shares a system uid, or uid unknown): $p"; continue; fi
      before=$(state "$p") || exit 1
      [[ $before == "$p:allow" || $before == "$p:deny" ]] || { echo "unknown network state: $p" >&2; exit 1; }
      if [ "$cmd" = block ]; then
        chain_on
        enabled=false; want=deny
      else
        enabled=true; want=allow
      fi
      log "net$cmd" "$p" "$before" "$enabled" || exit 1
      a shell cmd connectivity set-package-networking-enabled "$enabled" "$p" || exit 1
      after=$(state "$p") || exit 1
      [ "$after" = "$p:$want" ] || { echo "FAILED: $p is $after, wanted $want" >&2; exit 1; }
      echo "$after"
    done ;;
  reapply|status)
    blocked=$(awk -v blocked=1 -f restore/pending.awk "$J") || { echo "Invalid journal: $J" >&2; exit 1; }
    if [ "$cmd" = status ]; then chain
    elif [ -n "$blocked" ]; then chain_on; fi
    for p in $blocked; do
      if [ "$cmd" = reapply ]; then a shell cmd connectivity set-package-networking-enabled false "$p" || exit 1; fi
      state "$p" || exit 1
    done ;;
  *) sed -n '2,8p' "$0"; exit 2 ;;
esac
