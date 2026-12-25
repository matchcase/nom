#!/bin/sh
set -eu

nom_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
nom_tmp=$(mktemp -d)
trap 'find "$nom_tmp" -depth -delete' EXIT HUP INT TERM

nom_db="$nom_tmp/nom.sqlite3"
nom_workspace="$nom_tmp/workspace"
mkdir "$nom_workspace"

nom_cli=${NOM_PACKAGED_CLI:-}
if [ -n "$nom_cli" ]; then
    mkdir "$nom_tmp/link-one" "$nom_tmp/link-two"
    ln -s "$nom_cli" "$nom_tmp/link-one/nom-target"
    ln -s "../link-one/nom-target" "$nom_tmp/link-two/nom"
    nom_cli="$nom_tmp/link-two/nom"
fi

export NOM_INPUT_MICROS_PER_MILLION=0
export NOM_CACHE_READ_MICROS_PER_MILLION=0
export NOM_CACHE_WRITE_MICROS_PER_MILLION=0
export NOM_OUTPUT_MICROS_PER_MILLION=0
export NOM_FIXED_MICROS_PER_REQUEST=0
export NOM_VERIFICATION=none
export NOM_PROVIDER_MODE=scripted
export NOM_SCRIPT='((answer "Completed by CLI."))'

nom() {
    if [ -n "$nom_cli" ]; then
        "$nom_cli" "$@"
    else
        chez --libdirs "$nom_root/scheme" \
            --program "$nom_root/scheme/nom-cli.ss" "$@"
    fi
}

# A scripted provider has no endpoint and no account, so its prices default to
# zero rather than being demanded. What must not change is that a mode which can
# bill still refuses to guess: the credential is supplied here so the refusal
# has to come from the price and not from something checked earlier.
unset_prices() {
    unset NOM_INPUT_MICROS_PER_MILLION NOM_CACHE_READ_MICROS_PER_MILLION
    unset NOM_CACHE_WRITE_MICROS_PER_MILLION NOM_OUTPUT_MICROS_PER_MILLION
    unset NOM_FIXED_MICROS_PER_REQUEST
}

price_db="$nom_tmp/price.sqlite3"
if ! (
    unset_prices
    nom init "$price_db" "session:price" "$nom_workspace" "model:test"
) > "$nom_tmp/price-scripted.out" 2>&1; then
    printf '%s\n' "scripted initialization demanded a price" >&2
    cat "$nom_tmp/price-scripted.out" >&2
    exit 1
fi

billing_db="$nom_tmp/billing.sqlite3"
if (
    unset_prices
    NOM_PROVIDER_MODE=openai NOM_API_KEY=must-not-be-reached \
        nom init "$billing_db" "session:billing" "$nom_workspace" "model:test"
) > "$nom_tmp/price-billing.out" 2>&1; then
    printf '%s\n' "a billing provider initialized without prices" >&2
    exit 1
fi
rg -q 'NOM_INPUT_MICROS_PER_MILLION' "$nom_tmp/price-billing.out"

retry_db="$nom_tmp/retry.sqlite3"
if NOM_INPUT_MICROS_PER_MILLION=not-an-integer \
    nom init "$retry_db" "session:retry" "$nom_workspace" "model:test" \
    > "$nom_tmp/retry-invalid.out" 2>&1; then
    printf '%s\n' "invalid initialization unexpectedly succeeded" >&2
    exit 1
fi
nom init "$retry_db" "session:retry" "$nom_workspace" "model:test" \
    > "$nom_tmp/retry-valid.out"

# `init` mutates on the open-or-create path, so re-initializing a database that
# another process holds must be refused rather than written underneath. The
# lease fails fast instead of waiting, so the observable is a refusal while the
# holder lives and success once it exits. The first run takes no lease at all --
# a database that does not exist yet has nobody to race with -- so this can only
# be checked against an existing database, which is exactly the reported case.
flock "$retry_db" sleep 3 &
nom_lease_holder=$!
sleep 0.3
if nom init "$retry_db" "session:retry" "$nom_workspace" "model:test" \
    > "$nom_tmp/retry-contended.out" 2>&1; then
    printf '%s\n' "init wrote while another process held the lease" >&2
    exit 1
fi
wait "$nom_lease_holder"
nom init "$retry_db" "session:retry" "$nom_workspace" "model:test" \
    > "$nom_tmp/retry-released.out"

nom init "$nom_db" "session:cli" "$nom_workspace" "model:test" \
    > "$nom_tmp/init.out"
nom send "$nom_db" "session:cli" "input:message" "Complete the request." \
    > "$nom_tmp/send.out"
nom_message_id=$(
    sed -n 's/^(client-send "\([^"]*\)".*/\1/p' "$nom_tmp/send.out"
)
if [ -z "$nom_message_id" ]; then
    printf '%s\n' "send did not return a message identifier" >&2
    exit 1
fi
nom drive "$nom_db" "session:cli" > "$nom_tmp/drive.out"
nom react "$nom_db" "session:cli" "input:react" "reaction:cli" \
    "$nom_message_id" "👍" > "$nom_tmp/react.out"
nom chat "$nom_db" "session:cli" > "$nom_tmp/chat-reacted.out"
nom unreact "$nom_db" "session:cli" "input:unreact" "reaction:cli" \
    "user-removed" > "$nom_tmp/unreact.out"
nom assess "$nom_db" "session:cli" "input:assess" - "judge:cli-operator" \
    '(criteria 1 (overall))' '(score 1 ((overall 900)) 1000)' \
    "Looked right end to end." > "$nom_tmp/assess.out"
nom assessments "$nom_db" "session:cli" > "$nom_tmp/assessments.out"
nom steer "$nom_db" "session:cli" "input:steer" "Remember this constraint." \
    > "$nom_tmp/steer.out"
nom pin "$nom_db" "session:cli" "input:pin" "pin:global" \
    "scope:root" global "Pinned constraint." > "$nom_tmp/pin.out"
nom unpin "$nom_db" "session:cli" "input:unpin" "pin:global" none \
    > "$nom_tmp/unpin.out"
# A premise is a principal's: recordable, and withdrawable with a reason.
# A second withdrawal is refused because the premise is no longer held.
nom assume "$nom_db" "session:cli" "input:assume" "assumption:cli" \
    "scope:root" "The API is idempotent." > "$nom_tmp/assume.out"
rg -q ' accepted ' "$nom_tmp/assume.out"
nom retract "$nom_db" "session:cli" "input:retract" "assumption:cli" \
    "No longer believed." > "$nom_tmp/retract.out"
rg -q ' accepted ' "$nom_tmp/retract.out"
set +e
nom retract "$nom_db" "session:cli" "input:retract-again" "assumption:cli" \
    "Again." > "$nom_tmp/retract-again.out" 2>&1
nom_retract_code=$?
set -e
if [ "$nom_retract_code" -ne 65 ]; then
    printf '%s\n' "a second retract exited $nom_retract_code, expected 65" >&2
    cat "$nom_tmp/retract-again.out" >&2
    exit 1
fi
rg -q 'assumption-not-held' "$nom_tmp/retract-again.out"
nom status "$nom_db" "session:cli" > "$nom_tmp/status.out"
nom development "$nom_db" "session:cli" > "$nom_tmp/development.out"
nom snapshot "$nom_db" "session:cli" > "$nom_tmp/snapshot.out"
nom verify-store "$nom_db" "session:cli" > "$nom_tmp/verify.out"
nom cancel "$nom_db" "session:cli" "input:cancel" "scope:root" \
    "reason with spaces" > "$nom_tmp/cancel.out"
# A rejected submission exits 65, not 0. Every script that drives nom reads
# the exit code, so a refusal that exits 0 is a refusal the caller cannot
# see -- the bench runner reported a recorded assessment for a submission
# the reducer had rejected. `set -eu' is off for the call so the code can be
# captured rather than aborting here.
set +e
nom assess "$nom_db" "session:cli" "input:assess-rejected" \
    "request:does-not-exist" "judge:cli-operator" \
    '(criteria 1 (overall))' '(score 1 ((overall 900)) 1000)' \
    > "$nom_tmp/assess-rejected.out"
nom_rejected_code=$?
set -e
if [ "$nom_rejected_code" -ne 65 ]; then
    echo "FAIL rejected submission exited $nom_rejected_code, expected 65" >&2
    exit 1
fi
rg -q 'rejected unknown-work-request' "$nom_tmp/assess-rejected.out"

nom events "$nom_db" "session:cli" > "$nom_tmp/events.out"
nom trajectory "$nom_db" "session:cli" > "$nom_tmp/trajectory.out"
nom trajectory "$nom_db" "session:cli" 1000000 > "$nom_tmp/trajectory-tail.out"

rg -q 'completed' "$nom_tmp/status.out"
rg -q '"👍"' "$nom_tmp/chat-reacted.out"
rg -q '[(]assessment "assessment:input:assess" #f [0-9]+ "judge:cli-operator"' \
    "$nom_tmp/assessments.out"
rg -q '[(]score 1 [(][(]overall 900[)][)] 1000[)]' "$nom_tmp/assessments.out"
rg -q '[(]development 4 [(]window ' "$nom_tmp/development.out"
rg -q '[(]snapshot 1 [(]chat 5 [(]window ' "$nom_tmp/snapshot.out"
rg -q '[(]pending 2 ' "$nom_tmp/snapshot.out"
rg -q '[(]status 2 ' "$nom_tmp/status.out"
rg -q '[(]scopes ' "$nom_tmp/status.out"
rg -q 'store-valid' "$nom_tmp/verify.out"
rg -q '"reason with spaces"' "$nom_tmp/events.out"
# The events projection is canonical data, not an error string, and it
# carries its cursor. It used to map EVERY event in the store, so a long
# session produced a datum over the canonical node/byte bounds; the CLI
# could not render it and fell back to printing the whole thing escaped
# inside `(error noncanonical-cli-result ...)`. A session became unreadable
# exactly when it had the most to say.
rg -q '^\(events 1 0 \(' "$nom_tmp/events.out"
rg -q '\(more #f\)\)$' "$nom_tmp/events.out"

# The outcome projection reaches a shell. All three parts of an outcome must
# be present -- what was asked, what was done, what went wrong -- and the
# cursor must page the steps.
rg -q '[(]nom-trajectory 2 "session:cli" ' "$nom_tmp/trajectory.out"
# A page reports its own window: cursor, kept, dropped, and a resume cursor or
# #f. A reader must be able to tell a complete page from a truncated one.
rg -q '[(]window 0 [1-9][0-9]* 0 #f[)]' "$nom_tmp/trajectory.out"
rg -q '[(]window 1000000 0 [1-9][0-9]* #f[)]' "$nom_tmp/trajectory-tail.out"
# `(workspace ` matches `(workspace #f)` and `(goals (` matches `(goals ())`,
# which is the same prefix defect fixed for `(requests ((` below -- a hollowed
# out specification would pass both. Require real content.
rg -q '[(]workspace "' "$nom_tmp/trajectory.out"
rg -q '[(]goals [(][(]' "$nom_tmp/trajectory.out"
rg -q '[(]init-artifact [(]artifact-ref ' "$nom_tmp/trajectory.out"
rg -q '[(]requests [(][(]' "$nom_tmp/trajectory.out"
rg -q '[(]settled [1-9]' "$nom_tmp/trajectory.out"
# Cost is legitimately zero: a scripted provider cannot bill, so the price
# variables default to zero. What must hold is that the field is present and
# whole-session on both pages.
rg -q '[(]settled-micros [0-9]' "$nom_tmp/trajectory.out"
rg -q 'work-attempt' "$nom_tmp/trajectory.out"
# A cursor past the head keeps every whole-session part and drops every step.
# A summary recomputed over the window would read as a complete outcome and
# describe a fragment; this is the check that it does not.
rg -q '[(]requests [(][(]' "$nom_tmp/trajectory-tail.out"
rg -q '[(]settled [1-9]' "$nom_tmp/trajectory-tail.out"
rg -q '[(]settled-micros [0-9]' "$nom_tmp/trajectory-tail.out"
! rg -q 'work-attempt' "$nom_tmp/trajectory-tail.out"

# The aggregate reaches a shell, and reports the one thing it exists to
# report. This store ran under NOM_VERIFICATION=none, which is the default and
# the ordinary way nom is used -- so the default verifier recorded a
# `verification` resting in `passed` with reason `explicitly-disabled`.
#
# Anything reading that state alone would call this store a clean sweep. The
# ledger must call it unjudged, and must publish a `judged` denominator of 0
# so that no success rate can be quoted off it at all. This is the end-to-end
# form of the check `ledger-tests` makes against the projection.
nom ledger "$nom_db" > "$nom_tmp/ledger.out"
rg -q '[(]nom-ledger 1 ' "$nom_tmp/ledger.out"
# The header counts sessions rather than listing them: the list grows with the
# store and is repeated on every page. Each task row names its own session.
rg -q '[(]sessions 1 [(]taskless 0[)][)]' "$nom_tmp/ledger.out"
! rg -q '[(]sessions 1 [(]"' "$nom_tmp/ledger.out"
rg -q '[(]verdict unjudged[)]' "$nom_tmp/ledger.out"
rg -q '[(]verdict-reason explicitly-disabled[)]' "$nom_tmp/ledger.out"
rg -q '[(]tasks 1[)]' "$nom_tmp/ledger.out"
rg -q '[(]unjudged 1[)]' "$nom_tmp/ledger.out"
rg -q '[(]judged 0[)]' "$nom_tmp/ledger.out"
rg -q '[(]passed 0[)]' "$nom_tmp/ledger.out"
# A task row is a real row, not an empty shell: `(request "` rather than the
# `(requests ((` prefix defect fixed above.
rg -q '[(]request "request:' "$nom_tmp/ledger.out"
rg -q '[(]state completed[)]' "$nom_tmp/ledger.out"
# The window is reported here for the same reason it is on a trajectory.
rg -q '[(]window 0 1 0 #f[)]' "$nom_tmp/ledger.out"
# A cursor past the end keeps the whole-population tally and drops every row.
nom ledger "$nom_db" 1000 > "$nom_tmp/ledger-tail.out"
rg -q '[(]window 1000 0 1 #f[)]' "$nom_tmp/ledger-tail.out"
rg -q '[(]tasks 1[)]' "$nom_tmp/ledger-tail.out"
! rg -q '[(]verdict unjudged[)]' "$nom_tmp/ledger-tail.out"

# A fork opens work at an existing node rather than at the frontier, and the
# node comes from `nom context' -- which is how an operator has one to name.
# Its own store: a fork opens a second task, and the population counts above
# are asserted against a session with exactly one.
fork_db="$nom_tmp/fork.sqlite3"
nom init "$fork_db" "session:fork" "$nom_workspace" "model:test" \
    > "$nom_tmp/fork-init.out"
nom send "$fork_db" "session:fork" "input:message" "Complete the request." \
    > "$nom_tmp/fork-send.out"
nom drive "$fork_db" "session:fork" > "$nom_tmp/fork-drive.out"
nom context "$fork_db" "session:fork" > "$nom_tmp/context.out"
# The path's node ids in order. The fork point is the SECOND, not the first:
# forking at the root leaves one node on the inherited side, so "inherits the
# record up to the fork point" cannot be told from "inherits the fork point",
# which is the weakness the Scheme suite had here too.
nom_path_nodes=$(
    sed 's/.*(path (//' "$nom_tmp/context.out" \
        | rg -o '\(context-node "[^"]*"' \
        | sed 's/(context-node "//; s/"$//'
)
nom_fork_root=$(printf '%s\n' "$nom_path_nodes" | sed -n 1p)
nom_fork_node=$(printf '%s\n' "$nom_path_nodes" | sed -n 2p)
if [ -z "$nom_fork_root" ] || [ -z "$nom_fork_node" ]; then
    printf '%s\n' "context did not report a record to fork inside" >&2
    exit 1
fi
# Without this the two checks below pass on a root fork with nothing to say,
# which is how this exercise came to be the weak version.
if [ "$nom_fork_root" = "$nom_fork_node" ]; then
    printf '%s\n' "the fork point is the record's root: nothing to inherit" >&2
    exit 1
fi
nom fork "$fork_db" "session:fork" "input:fork" "$nom_fork_node" \
    "Try it differently." > "$nom_tmp/fork.out"
# `nom fork` and `nom send` are two acts; their summaries say which.
rg -q '^[(]client-fork "message:' "$nom_tmp/fork.out"
rg -q ' accepted ' "$nom_tmp/fork.out"
nom context "$fork_db" "session:fork" > "$nom_tmp/context-forked.out"
nom_fork_frame=$(
    rg -o '[(]frame "[^"]*"' "$nom_tmp/context-forked.out" \
        | sed 's/(frame "//; s/"$//' \
        | rg -v '^lineage:main$' \
        | head -1
)
if [ -z "$nom_fork_frame" ]; then
    printf '%s\n' "the fork did not open a frame of its own" >&2
    exit 1
fi
nom context "$fork_db" "session:fork" "$nom_fork_frame" \
    > "$nom_tmp/context-fork-frame.out"

# The forked frame walks the record up to the fork point and stops there:
# the fork point is on its path, the session's later head is not.
nom_fork_path=$(sed 's/.*(path (//' "$nom_tmp/context-fork-frame.out")
# The first `(head ...)' in the report, not the last: the frames listing
# carries one per frame, and a greedy match would read some other frame's.
nom_session_head=$(
    sed -n 's/^(context 2 (lineage "[^"]*") (head "\([^"]*\)").*/\1/p' \
        "$nom_tmp/context.out"
)
if [ -z "$nom_session_head" ]; then
    printf '%s\n' "context did not report the session head" >&2
    exit 1
fi
# The whole prefix, not just the fork point: everything at or before it is
# inherited...
printf '%s' "$nom_fork_path" | rg -q "$nom_fork_root"
printf '%s' "$nom_fork_path" | rg -q "$nom_fork_node"
# ...and nothing after it is.
if printf '%s' "$nom_fork_path" | rg -q "$nom_session_head"; then
    printf '%s\n' "the fork inherited work done after the fork point" >&2
    exit 1
fi

# A world a fork may name is one this session's log records producing, so a
# tree oid this session never wrote is refused -- mounting is otherwise an
# unaudited bulk write where `write-file` needs an approval per file.
set +e
NOM_FORK_WORLD=0123456789abcdef0123456789abcdef01234567 \
    nom fork "$fork_db" "session:fork" "input:fork-world" "$nom_fork_node" \
    "In another world." > "$nom_tmp/fork-world.out" 2>&1
nom_fork_world_code=$?
set -e
if [ "$nom_fork_world_code" -ne 65 ]; then
    printf '%s\n' "an unearned world exited $nom_fork_world_code, expected 65" >&2
    cat "$nom_tmp/fork-world.out" >&2
    exit 1
fi
rg -q 'world was not produced by this session' "$nom_tmp/fork-world.out"

# A fork may also name the premises its cell runs under. Extending the root
# with an assumption the session already holds is accepted; naming an
# environment the log never recorded is refused, which is what proves the
# datum reached the reducer rather than being silently dropped.
nom assume "$fork_db" "session:fork" "input:assume-fork" "assumption:cli-fork" \
    "scope:root" "The tree is clean." > "$nom_tmp/assume-fork.out"
rg -q ' accepted ' "$nom_tmp/assume-fork.out"
NOM_FORK_ENVIRONMENT='(extend "assumption:cli-fork")' \
    nom fork "$fork_db" "session:fork" "input:fork-environment" \
    "$nom_fork_node" "Under the premise." > "$nom_tmp/fork-environment.out"
rg -q ' accepted ' "$nom_tmp/fork-environment.out"
set +e
NOM_FORK_ENVIRONMENT='(environment "environment:missing")' \
    nom fork "$fork_db" "session:fork" "input:fork-environment-missing" \
    "$nom_fork_node" "Under nothing." > "$nom_tmp/fork-environment-missing.out" 2>&1
nom_fork_environment_code=$?
set -e
if [ "$nom_fork_environment_code" -ne 65 ]; then
    printf '%s\n' "an unknown environment exited $nom_fork_environment_code, expected 65" >&2
    cat "$nom_tmp/fork-environment-missing.out" >&2
    exit 1
fi
rg -q 'environment was not produced by this session' \
    "$nom_tmp/fork-environment-missing.out"

# The same for `send`. Both commands report their status inside a
# `client-send`/`client-fork` datum rather than a `submission`, so both used
# to exit 0 when refused -- and a caller that cannot see `nom send` being
# refused proceeds as though work were running.
# The main session's root scope was cancelled above, so it refuses work.
set +e
nom send "$nom_db" "session:cli" "input:after-cancel" "Too late." \
    > "$nom_tmp/send-refused.out" 2>&1
nom_send_refused_code=$?
set -e
if [ "$nom_send_refused_code" -ne 65 ]; then
    printf '%s\n' "a refused send exited $nom_send_refused_code, expected 65" >&2
    cat "$nom_tmp/send-refused.out" >&2
    exit 1
fi
rg -q 'scope does not accept work' "$nom_tmp/send-refused.out"

# A fork is events like any other, so the store must still replay to the same
# state with them in it.
nom verify-store "$fork_db" "session:fork" > "$nom_tmp/verify-forked.out"
rg -q '^[(]store-valid "session:fork" [1-9]' "$nom_tmp/verify-forked.out"

# --- promotion ----------------------------------------------------------
#
# `promote` moves the session's world to a terminal forked cell's outcome.
# Two things need the CLI specifically: the verb itself (it lived in the
# reducer and was unreachable from here) and the keyed scripted form. Each
# CLI invocation is a fresh process, so the script restarts at entry one;
# `(for PROVIDER_ID ENTRY)` is what lets two different works run different
# tools across processes. The route generation pins the adapter
# configuration, so the script must be byte-identical at init and every
# drive -- which is why the provider ids are learned from throwaway
# sessions that only `send`.
(
    promo_workspace="$nom_tmp/promo-workspace"
    mkdir "$promo_workspace"
    git -C "$promo_workspace" init -q -b main
    git -C "$promo_workspace" config user.email t@nom.local
    git -C "$promo_workspace" config user.name nom
    printf 'seed\n' > "$promo_workspace/seed.txt"
    git -C "$promo_workspace" add seed.txt
    git -C "$promo_workspace" commit -q -m seed

    promo_probe() {
        probe_db=$1
        probe_session=$2
        probe_input=$3
        NOM_SCRIPT='()' nom init "$probe_db" "$probe_session" \
            "$nom_workspace" "model:test" >/dev/null
        NOM_SCRIPT='()' nom send "$probe_db" "$probe_session" \
            "$probe_input" "probe" >/dev/null
        NOM_SCRIPT='()' nom status "$probe_db" "$probe_session" \
            | rg -o 'provider-attempt "provider:[0-9a-f]+"' \
            | head -1 | rg -o 'provider:[0-9a-f]+'
    }
    promo_provider=$(promo_probe "$nom_tmp/promo-probe-promo.sqlite3" \
        "session:promo-probe" "input:promo")
    fork_provider=$(promo_probe "$nom_tmp/promo-probe-fork.sqlite3" \
        "session:fork-probe" "input:fork")
    if [ -z "$promo_provider" ] || [ -z "$fork_provider" ]; then
        printf '%s\n' "could not learn the scripted provider ids" >&2
        exit 1
    fi
    NOM_SCRIPT=$(
        cat <<EOF | tr -d '\n'
((for "$promo_provider" (tool run-process ((program "sh") (argv ("-c" "printf session > session.txt")) (cwd ".") (network #f) (timeout-ms 5000) (output-max 4096))))
 (for "$promo_provider" (answer "session done"))
 (for "$fork_provider" (tool run-process ((program "sh") (argv ("-c" "printf forked > forked.txt")) (cwd ".") (network #f) (timeout-ms 5000) (output-max 4096))))
 (for "$fork_provider" (answer "fork done")))
EOF
    )
    export NOM_SCRIPT

    promo_db="$nom_tmp/promo.sqlite3"
    NOM_POLICY=autonomous nom init "$promo_db" "session:promo" \
        "$promo_workspace" "model:test" >/dev/null
    nom send "$promo_db" "session:promo" "input:promo" "Do it." >/dev/null
    nom drive "$promo_db" "session:promo" >/dev/null
    if ! rg -q '^session$' "$promo_workspace/session.txt"; then
        printf '%s\n' "the session effect did not land" >&2
        exit 1
    fi
    promo_world=$(
        nom events "$promo_db" "session:promo" \
            | rg -o '\(world "[0-9a-f]{40}"\)' | head -1 \
            | rg -o '[0-9a-f]{40}'
    )
    promo_node=$(
        nom context "$promo_db" "session:promo" \
            | rg -o '\(context-node "[^"]*"' | head -1 \
            | sed 's/(context-node "//; s/"$//'
    )
    NOM_FORK_WORLD="$promo_world" nom fork "$promo_db" "session:promo" \
        "input:fork" "$promo_node" "Fork it." > "$nom_tmp/promo-fork.out"
    rg -q ' accepted ' "$nom_tmp/promo-fork.out"
    promo_work=$(
        rg -o '"work:[0-9a-f]+"' "$nom_tmp/promo-fork.out" | head -1 | tr -d '"'
    )
    nom drive "$promo_db" "session:promo" >/dev/null
    nom promote "$promo_db" "session:promo" "input:promote" \
        "$promo_work" "promotion:cli" > "$nom_tmp/promo.out"
    rg -q ' accepted ' "$nom_tmp/promo.out"
    nom drive "$promo_db" "session:promo" >/dev/null
    if ! rg -q '^forked$' "$promo_workspace/forked.txt"; then
        printf '%s\n' "the promoted world did not reach the session workspace" >&2
        exit 1
    fi
    # The apply is base-checked against the live workspace, so a second
    # decision for the same cell after the promotion moved the session is
    # refused `session-moved' -- the boundary the reducer cannot check and
    # the reason promote is an obligation. (A "the session's file survives"
    # check here would assert nothing: session.txt is in the fork's base.)
    nom promote "$promo_db" "session:promo" "input:stale" \
        "$promo_work" "promotion:stale" > "$nom_tmp/promo-stale.out"
    rg -q ' accepted ' "$nom_tmp/promo-stale.out"
    nom drive "$promo_db" "session:promo" >/dev/null
    nom events "$promo_db" "session:promo" > "$nom_tmp/promo-events.out"
    # The refusal is a batch result, not an event payload; the transition to
    # `refused' and the reason are what the event list carries.
    rg -q '\(entity promotion "promotion:stale" 1 refused' \
        "$nom_tmp/promo-events.out"
    rg -q 'session-moved' "$nom_tmp/promo-events.out"
    # A cell the session never had is refused, and the refusal is visible to
    # a caller as exit 65 like every other rejected command.
    set +e
    nom promote "$promo_db" "session:promo" "input:bad" \
        "work:nope" "promotion:bad" > "$nom_tmp/promo-bad.out" 2>&1
    promo_bad_code=$?
    set -e
    if [ "$promo_bad_code" -ne 65 ]; then
        printf '%s\n' \
            "an unknown promotion cell exited $promo_bad_code, expected 65" >&2
        cat "$nom_tmp/promo-bad.out" >&2
        exit 1
    fi
    rg -q 'unknown-cell' "$nom_tmp/promo-bad.out"
    # `promote` mutates, so it takes the exclusive lease like every other
    # mutating command; without it the write is unguarded. The message is
    # what distinguishes this from the reducer's own refusals: a mutant that
    # dropped promote from `mutating-cli-commands' answers 0 here.
    flock "$promo_db" sleep 3 &
    promo_lease_holder=$!
    sleep 0.3
    set +e
    nom promote "$promo_db" "session:promo" "input:held" \
        "$promo_work" "promotion:held" > "$nom_tmp/promo-held.out" 2>&1
    promo_held_code=$?
    set -e
    wait "$promo_lease_holder"
    if [ "$promo_held_code" -eq 0 ]; then
        printf '%s\n' "promote ran while another process held the lease" >&2
        exit 1
    fi
    rg -q 'held by another nom writer' "$nom_tmp/promo-held.out"
)

if [ -n "$nom_cli" ]; then
    mkdir "$nom_tmp/bin"
    ln -s "../link-two/nom" "$nom_tmp/bin/nom"
    env PATH="$nom_tmp/bin:$PATH" \
        nom status "$nom_db" "session:cli" > "$nom_tmp/path-status.out"
    rg -q 'completed' "$nom_tmp/path-status.out"
fi

printf '%s\n' \
    "PASS cli: init/send/drive/chat/reactions/assess/development/steer/fork/promote/assume-retract/pins/cancel/trajectory/ledger/replay"
