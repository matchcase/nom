#!/usr/bin/env bash
# Crash-resume demonstration: start a real task, SIGKILL the driver while a
# provider call is in flight, reopen, and require honest recovery plus task
# completion under the environment's own verifier.
#
#   crash-demo.sh [ENV_NAME]   (default: needle)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
NOM_BIN="${NOM_BIN:-$HERE/nom}"
ENV_NAME="${1:-needle}"
DB="$HERE/run/crash-$ENV_NAME.db"
ENV_DIR="$HERE/envs/$ENV_NAME"

rm -f "$DB"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/nom-crash-$ENV_NAME-XXXXXX")"
cp -R "$ENV_DIR/seed/"* "$WORK"/ 2>/dev/null || true
cp "$ENV_DIR/check.py" "$WORK"/check.py
cp "$ENV_DIR/instruction.txt" "$WORK"/INSTRUCTION.txt
if [ -n "${EXTRA_SEED:-}" ]; then cp -R "${EXTRA_SEED}/." "$WORK"/; fi

export NOM_VERIFICATION="$(cat "$ENV_DIR/contract.sexp")"
export NOM_SESSION_BUDGET_MICROS=200000
export NOM_POLICY=autonomous
: "${NOM_ENDPOINT:=https://api.deepseek.com/v1/chat/completions}"
: "${NOM_INPUT_MICROS_PER_MILLION:=1000000}"
: "${NOM_CACHE_READ_MICROS_PER_MILLION:=100000}"
: "${NOM_CACHE_WRITE_MICROS_PER_MILLION:=0}"
: "${NOM_OUTPUT_MICROS_PER_MILLION:=2000000}"
: "${NOM_FIXED_MICROS_PER_REQUEST:=0}"
export NOM_ENDPOINT NOM_INPUT_MICROS_PER_MILLION NOM_CACHE_READ_MICROS_PER_MILLION \
       NOM_CACHE_WRITE_MICROS_PER_MILLION NOM_OUTPUT_MICROS_PER_MILLION \
       NOM_FIXED_MICROS_PER_REQUEST

SESSION="session:crash-$ENV_NAME"

echo "=== crash demo on $ENV_NAME ==="
"$NOM_BIN" init "$DB" "$SESSION" "$WORK" "${NOM_MODEL:-deepseek-v4-flash}" >/dev/null
"$NOM_BIN" send "$DB" "$SESSION" "input:task" \
  "Read INSTRUCTION.txt in the workspace root and complete the task it describes exactly." >/dev/null

# First drive in the background; kill it hard once a provider call is live.
"$NOM_BIN" drive "$DB" "$SESSION" >/dev/null 2>&1 &
DRIVE_PID=$!
sleep "${KILL_AFTER:-2}"
if ! kill -0 "$DRIVE_PID" 2>/dev/null; then
  echo "drive finished before the kill landed; increase KILL_AFTER" >&2
  exit 1
fi
kill -9 "$DRIVE_PID" 2>/dev/null || true
(wait "$DRIVE_PID" 2>/dev/null) || true
echo "--- SIGKILL delivered mid-drive ---"

# Reopen. Recovery must classify the in-flight call (lost / in-doubt) rather
# than silently re-dispatch it.
"$NOM_BIN" status "$DB" "$SESSION" | grep -oE '\((provider-attempt "[^"]+" [0-9]+ (lost|started|completed|failed))' | sort -u || true

echo "--- resuming ---"
for round in 1 2 3 4 5 6; do
  OUT=$("$NOM_BIN" drive "$DB" "$SESSION" 2>&1 | head -c 300) || true
  STATE=$("$NOM_BIN" status "$DB" "$SESSION" | grep -oE 'work-request "request:[a-f0-9]+" [0-9]+ (completed|failed)' | tail -1 | grep -oE '(completed|failed)$' || true)
  echo "round $round: ${STATE:-running}"
  [ -n "$STATE" ] && break
done

"$NOM_BIN" verify-store "$DB" "$SESSION"
if (cd "$WORK" && python3 check.py); then CHECK=pass; else CHECK=fail; fi
echo "CHECKER: $CHECK"
