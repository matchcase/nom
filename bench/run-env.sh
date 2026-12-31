#!/usr/bin/env bash
# Run one benchmark environment end to end and print its verdict.
#
#   run-env.sh ENV_NAME [DB_PATH]
#
# Provider comes from the environment: NOM_PROVIDER_MODE=openai with the four
# NOM_*_MICROS_PER_MILLION token prices, NOM_FIXED_MICROS_PER_REQUEST, and
# NOM_API_KEY for a live run, or NOM_PROVIDER_MODE=scripted with NOM_SCRIPT for
# an offline pipeline check.
# The verification contract is always the environment's own; the model
# never grades itself.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# dist/nom is the package DIRECTORY; the executable inside it is dist/nom/nom.
# The default pointed at the directory, and `test -x` says yes to a directory,
# so the misconfiguration surfaced as a confusing failure from the first nom
# call rather than from the check written to catch it.
NOM_BIN="${NOM_BIN:-$HERE/../dist/nom/nom}"
ENV_NAME="$1"
DB="${2:-$HERE/run/$ENV_NAME.sqlite3}"
ENV_DIR="$HERE/envs/$ENV_NAME"

test -f "$NOM_BIN" && test -x "$NOM_BIN" || {
  echo "missing or non-executable $NOM_BIN (make package)" >&2
  exit 1
}
test -d "$ENV_DIR" || { echo "unknown environment $ENV_NAME" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/nom-bench-$ENV_NAME-XXXXXX")"
SESSION="session:$ENV_NAME"
INPUT_ID="input:task"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)"

cp -R "$ENV_DIR/seed/"* "$WORK"/ 2>/dev/null || true
cp "$ENV_DIR/check.py" "$WORK"/check.py 2>/dev/null || true
cp "$ENV_DIR/instruction.txt" "$WORK"/INSTRUCTION.txt
if [ -n "${EXTRA_SEED:-}" ]; then cp -R "${EXTRA_SEED}/." "$WORK"/; fi

export NOM_VERIFICATION="$(cat "$ENV_DIR/contract.sexp")"
export NOM_SESSION_BUDGET_MICROS="${NOM_SESSION_BUDGET_MICROS:-200000}"
export NOM_POLICY="${NOM_POLICY:-autonomous}"
: "${NOM_ENDPOINT:=https://api.deepseek.com/v1/chat/completions}"
: "${NOM_INPUT_MICROS_PER_MILLION:=1000000}"
: "${NOM_CACHE_READ_MICROS_PER_MILLION:=100000}"
: "${NOM_CACHE_WRITE_MICROS_PER_MILLION:=0}"
: "${NOM_OUTPUT_MICROS_PER_MILLION:=2000000}"
: "${NOM_FIXED_MICROS_PER_REQUEST:=0}"
export NOM_ENDPOINT NOM_INPUT_MICROS_PER_MILLION NOM_CACHE_READ_MICROS_PER_MILLION \
       NOM_CACHE_WRITE_MICROS_PER_MILLION NOM_OUTPUT_MICROS_PER_MILLION \
       NOM_FIXED_MICROS_PER_REQUEST

echo "=== bench/$ENV_NAME ==="
"$NOM_BIN" init "$DB" "$SESSION" "$WORK" "${NOM_MODEL:-deepseek-v4-flash}"
"$NOM_BIN" send "$DB" "$SESSION" "$INPUT_ID" "Read INSTRUCTION.txt in the workspace root and complete the task it describes exactly."
STARTED=$SECONDS
"$NOM_BIN" drive "$DB" "$SESSION" || DRIVE_RC=$? || true
ELAPSED=$(( SECONDS - STARTED ))

echo "--- drive exit: ${DRIVE_RC:-0} in ${ELAPSED}s ---"
# A nonzero drive is a MODEL outcome, not a harness one -- a refused task
# still produced a valid store -- so it is reported and carried into the
# verdict rather than aborting the run.
"$NOM_BIN" status "$DB" "$SESSION" || true
# `nom ledger` aggregates across sessions; its optional second argument is an
# integer task index, not a session id -- passing one made every bench report
# its costs through a swallowed error.
"$NOM_BIN" ledger "$DB" || true

# Store validity IS a harness claim, so it is not swallowed. Every race
# result written so far says "store replay verified after each drive"; with
# `|| true` here a corrupt store printed its complaint and the run reported
# a pass anyway. The exit code now reaches the verdict line and the caller.
if "$NOM_BIN" verify-store "$DB" "$SESSION"; then
  STORE=valid
else
  STORE=INVALID
fi

echo "--- independent checker cross-check ---"
if (cd "$WORK" && python3 check.py); then
  echo "CHECKER: pass"
  CHECKER=pass
  SCORE=1
else
  echo "CHECKER: fail"
  CHECKER=fail
  SCORE=0
fi

# Record a mechanical assessment so VOC progress has data on every session.
# Judge is the checker itself; criteria names what was measured.
#
# `-` is the subject: the checker grades the whole session, not one work
# request. This used to name a hardcoded request digest copied out of one
# fizzbuzz store. It happened to match everywhere because it derives from
# the prompt text below, which is identical for every environment -- so
# editing that string would have silently stopped every assessment, under a
# `|| true` that hid it. No store produced by this script has ever actually
# contained one: the two assessments on record were typed by hand.
#
# The input id carries the start time so a second run against the same DB
# does not collide with the first on an id that must be unique.
if ! "$NOM_BIN" assess "$DB" "$SESSION" "input:assess-$RUN_ID" \
       - "checker" "(verification-contract)" "$SCORE"; then
  echo "HARNESS: assessment not recorded" >&2
  ASSESSED=no
else
  ASSESSED=yes
fi

# One machine-readable row per run. Race tables were assembled by reading
# these logs by eye and retyping the numbers, which is how a deepseek fanout
# result from the previous day ended up inside an ox-alpha sweep.
echo "VERDICT env=$ENV_NAME model=${NOM_MODEL:-deepseek-v4-flash}" \
     "checker=$CHECKER store=$STORE drive_rc=${DRIVE_RC:-0}" \
     "elapsed_s=$ELAPSED assessed=$ASSESSED db=$DB"

# The run is a harness failure only when nom itself failed to keep its own
# promises. A model that could not do the task exits 0 with checker=fail.
if [ "$STORE" != valid ] || [ "$ASSESSED" != yes ]; then
  exit 1
fi
