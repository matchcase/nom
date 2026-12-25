#!/usr/bin/env bash
# Test-time selection, nom-style: sample up to K independent candidate runs
# of one environment and promote the first whose mechanical verifier passes.
#
#   pass-at-k.sh ENV_NAME [K]
#
# Prints one line per candidate (verdict + settled micros) and a summary:
# k-used, total cost, and pass@k outcome. Each candidate is a fresh session;
# candidates share nothing yet -- shared-prefix candidates are what frames
# (PROTOTYPE.md organ 2) will make structural.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_NAME="$1"
K="${2:-3}"
SUMMARY=""

for k in $(seq 1 "$K"); do
  DB="$HERE/run/passk-$ENV_NAME-$k.db"
  rm -f "$DB"
  OUT=$(bash "$HERE/run-env.sh" "$ENV_NAME" "$DB" 2>&1 || true)
  VERDICT=$(echo "$OUT" | grep -oE 'verification "verification:[a-f0-9]+" [0-9]+ (passed|failed)' | head -1 | grep -oE '(passed|failed)$' || echo crashed)
  SETTLED=$(echo "$OUT" | grep -oE '\(settled-micros [0-9]+\)' | grep -oE '[0-9]+' | awk '{s+=$1} END {print s+0}')
  TOTAL=$(( ${TOTAL:-0} + SETTLED ))
  SUMMARY="$SUMMARY
candidate $k: $VERDICT settled=${SETTLED}us"
  echo "candidate $k: $VERDICT (settled ${SETTLED}us)"
  if [ "$VERDICT" = "passed" ]; then
    echo "PASS@$k"
    echo "--- summary ---$SUMMARY
total settled: ${TOTAL}us across $k candidate(s)"
    exit 0
  fi
done
echo "FAIL@K=$K"
echo "--- summary ---$SUMMARY"
exit 1
