#!/bin/bash
# Apply one group file (debloat/groups/<G>.txt): disable each package, then run the health checks.
# Stops on the first failed check; undo with restore/restore.sh <G>.
set -u
cd "$(dirname "$0")/.." && . ./adb.sh
G=$1; F=debloat/groups/$G.txt; [ -f "$F" ] || { echo "no $F"; exit 2; }
GROUP=$G; . debloat/ops.sh || exit 1
tests/seedvault_check.sh >/dev/null || { echo "Seed Vault check fails BEFORE $G: stopping"; exit 1; }
export SINCE=$(a shell date +%s)
while read -r p comment; do
  [[ -z $p || $p == '#'* ]] && continue
  op_disable "$p" || exit 1
done < "$F" || exit 1
sleep 5
tests/health.sh || { echo "HEALTH FAILED after $G -> restore/restore.sh $G"; exit 1; }
