#!/bin/sh
set -eu

# Durability under SIGKILL.
#
# The store tests already inject `crashed-before-commit` and
# `crashed-after-commit`, but they do it inside `store-submit!`, which exercises
# the code path and nothing underneath it. What that cannot show is whether the
# database survives the process dying between the commit and anything else --
# WAL state, the lease, an effect that was mid-flight. For a harness whose whole
# claim is durability, that is the property, and only a real kill tests it.
#
# So this kills `nom drive` outright at a spread of moments and requires, every
# time: the store verifies clean, recovery succeeds and is stable under repeat,
# and an effect that was in flight comes back `in-doubt` rather than resolved.
# The last one is the one worth the trouble. `run-process` is opaque -- once the
# process is launched nothing in the log can say whether it ran -- so the only
# honest state after a kill is "unknown", and the driver must refuse to move
# instead of guessing either way.

nom_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
nom_tmp=$(mktemp -d)
trap 'find "$nom_tmp" -depth -delete 2>/dev/null || true' EXIT HUP INT TERM

nom_workspace="$nom_tmp/workspace"
mkdir "$nom_workspace"

nom_cli=${NOM_PACKAGED_CLI:-}

export NOM_VERIFICATION=none
export NOM_PROVIDER_MODE=scripted
export NOM_SCRIPT='((tool run-process ((program "sh") (argv ("-c" "sleep 0.4")) (cwd ".") (timeout-ms 5000) (output-max 4096) (network #f))) (answer "Done."))'

nom() {
    if [ -n "$nom_cli" ]; then
        "$nom_cli" "$@"
    else
        chez --libdirs "$nom_root/scheme" \
            --program "$nom_root/scheme/nom-cli.ss" "$@"
    fi
}

# Backgrounded directly rather than through the function, so `$!` is the process
# that holds the database and not a subshell that happens to have spawned it.
# A kill aimed at the wrong pid would leave the writer alive and quietly turn
# this whole file into a test of nothing.
drive_in_background() {
    if [ -n "$nom_cli" ]; then
        "$nom_cli" drive "$1" "$2" >/dev/null 2>&1 &
    else
        chez --libdirs "$nom_root/scheme" \
            --program "$nom_root/scheme/nom-cli.ss" drive "$1" "$2" \
            >/dev/null 2>&1 &
    fi
    nom_drive_pid=$!
}

head_sequence() {
    nom status "$1" "$2" | sed -n 's/.*(head \([0-9]*\)).*/\1/p'
}

# Kill timings have to be relative to how long a drive actually takes here, not
# absolute. The packaged binary starts in tens of milliseconds and the source
# CLI takes over a second to load its libraries, so a fixed schedule that lands
# mid-effect against one lands entirely inside process startup against the
# other -- which is exactly what happened, and what the anti-vacuity checks at
# the bottom caught.
now_ms() {
    nom_now=$(date +%s%N 2>/dev/null || printf 'unsupported')
    case "$nom_now" in
        ''|*[!0-9]*) printf 'unsupported' ;;
        *) printf '%s' $((nom_now / 1000000)) ;;
    esac
}

first_field() {
    sed -n "s/.*($1 \"\([^\"]*\)\".*/\1/p" "$2"
}

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

# One session driven to the point where the killed drive is about to launch the
# opaque process: sent, planned, proposed, approved, granted.
prepare_session() {
    prepared_db="$nom_tmp/$1.sqlite3"
    nom init "$prepared_db" "session:$1" "$nom_workspace" "model:test" >/dev/null
    nom send "$prepared_db" "session:$1" "input:one" "Sleep a moment." >/dev/null
    nom drive "$prepared_db" "session:$1" >/dev/null
    nom pending "$prepared_db" "session:$1" > "$nom_tmp/$1.pending"
    prepared_approval=$(first_field approval "$nom_tmp/$1.pending")
    prepared_digest=$(
        sed -n 's/.*(execution-digest "\([^"]*\)".*/\1/p' "$nom_tmp/$1.pending"
    )
    [ -n "$prepared_approval" ] || fail "no approval was raised for $1"
    nom grant "$prepared_db" "session:$1" "input:grant" \
        "$prepared_approval" "$prepared_digest" >/dev/null
}

if [ "$(now_ms)" = unsupported ]; then
    printf '%s\n' \
        "SKIP durability: date(1) has no sub-second resolution on this host" >&2
    exit 0
fi

# The control. Nothing is killed, so this is what an undisturbed run reaches and
# what every interrupted run is measured against. Its wall-clock time is also
# the scale every kill below is expressed in.
prepare_session control
nom_started=$(now_ms)
nom drive "$nom_tmp/control.sqlite3" "session:control" >/dev/null
nom_control_ms=$(( $(now_ms) - nom_started ))
[ "$nom_control_ms" -gt 0 ] || nom_control_ms=1
nom verify-store "$nom_tmp/control.sqlite3" "session:control" \
    > "$nom_tmp/control.verify"
rg -q 'store-valid' "$nom_tmp/control.verify" \
    || fail "the undisturbed control did not verify"
control_head=$(head_sequence "$nom_tmp/control.sqlite3" "session:control")
[ "$control_head" -gt 0 ] || fail "the control reported no head sequence"

nom_interrupted=0
nom_in_doubt=0

for nom_tenth in 2 3 4 5 6 7 8 9; do
    nom_delay_ms=$(( nom_control_ms * nom_tenth / 10 ))
    nom_delay=$(printf '%d.%03d' \
        $(( nom_delay_ms / 1000 )) $(( nom_delay_ms % 1000 )))
    nom_case="kill$nom_tenth"
    prepare_session "$nom_case"
    nom_db="$nom_tmp/$nom_case.sqlite3"
    nom_session="session:$nom_case"

    drive_in_background "$nom_db" "$nom_session"
    sleep "$nom_delay"
    kill -9 "$nom_drive_pid" 2>/dev/null || true
    wait "$nom_drive_pid" 2>/dev/null || true

    # A killed writer must leave a database that re-derives to the same state it
    # records. This is the claim; everything else here is about what happens
    # next.
    nom verify-store "$nom_db" "$nom_session" > "$nom_tmp/$nom_case.verify" \
        || fail "verify failed outright after a kill at $nom_delay"
    rg -q 'store-valid' "$nom_tmp/$nom_case.verify" \
        || fail "the store did not verify after a kill at $nom_delay"

    nom_head=$(head_sequence "$nom_db" "$nom_session")
    if [ "$nom_head" -lt "$control_head" ]; then
        nom_interrupted=$((nom_interrupted + 1))
    fi

    # Recovery must succeed, and a second pass must find nothing left to do.
    # An unstable recovery would mean the first one left durable work behind.
    nom recover "$nom_db" "$nom_session" > "$nom_tmp/$nom_case.recover" \
        || fail "recovery failed after a kill at $nom_delay"
    nom recover "$nom_db" "$nom_session" > "$nom_tmp/$nom_case.recover-again" \
        || fail "the second recovery failed after a kill at $nom_delay"
    rg -q 'recovery-stable' "$nom_tmp/$nom_case.recover-again" \
        || fail "recovery was not stable after a kill at $nom_delay"

    nom pending "$nom_db" "$nom_session" > "$nom_tmp/$nom_case.pending"
    nom drive "$nom_db" "$nom_session" > "$nom_tmp/$nom_case.drive" \
        || fail "the driver failed to resume after a kill at $nom_delay"

    nom_effect=$(first_field effect-attempt "$nom_tmp/$nom_case.pending")
    if [ -n "$nom_effect" ]; then
        nom_in_doubt=$((nom_in_doubt + 1))

        # The process was launched and its outcome is unobservable. The driver
        # must say so and stop, not assume it succeeded and not assume it
        # failed.
        rg -q "in-doubt-effects \(\"$nom_effect\"\)" "$nom_tmp/$nom_case.drive" \
            || fail "the driver did not block on the in-doubt effect at $nom_delay"

        # And it must accept the operator's judgement and carry on.
        nom resolve-effect "$nom_db" "$nom_session" "input:resolve" \
            "$nom_effect" failed "the process was killed" >/dev/null \
            || fail "the in-doubt effect could not be resolved at $nom_delay"
        nom drive "$nom_db" "$nom_session" >/dev/null \
            || fail "the driver did not resume after resolution at $nom_delay"
    fi

    nom verify-store "$nom_db" "$nom_session" > "$nom_tmp/$nom_case.reverify"
    rg -q 'store-valid' "$nom_tmp/$nom_case.reverify" \
        || fail "the store did not verify after resuming at $nom_delay"
done

# Without these the sweep could pass by never landing a kill anywhere
# interesting, which is the way a test like this rots. Both are what the timings
# above were chosen to produce.
[ "$nom_interrupted" -gt 0 ] \
    || fail "no kill landed mid-drive; the sweep proved nothing"
[ "$nom_in_doubt" -gt 0 ] \
    || fail "no kill landed inside the effect; the sweep proved nothing"

printf '%s\n' \
    "PASS durability: ${nom_interrupted} interrupted, ${nom_in_doubt} in-doubt, all verified (drive ${nom_control_ms} ms)"
