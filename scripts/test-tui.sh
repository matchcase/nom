#!/bin/sh
set -eu

nom_package=${1:?usage: test-tui.sh PACKAGE_DIR}
nom_tmp=$(mktemp -d)
nom_server=
cleanup_tui_test() {
    if [ -n "$nom_server" ]; then
        kill "$nom_server" 2>/dev/null || true
        wait "$nom_server" 2>/dev/null || true
    fi
    find "$nom_tmp" -depth -delete
}
trap cleanup_tui_test EXIT HUP INT TERM

nom_db="$nom_tmp/nom.sqlite3"
nom_workspace="$nom_tmp/workspace 🧬"
mkdir "$nom_workspace"

export NOM_INPUT_MICROS_PER_MILLION=0
export NOM_CACHE_READ_MICROS_PER_MILLION=0
export NOM_CACHE_WRITE_MICROS_PER_MILLION=0
export NOM_OUTPUT_MICROS_PER_MILLION=0
export NOM_FIXED_MICROS_PER_REQUEST=0
export NOM_VERIFICATION=none
export NOM_PROVIDER_MODE=scripted
export NOM_SCRIPT='((answer "TUI integration completed."))'

"$nom_package/nom" init \
    "$nom_db" "session:tui" "$nom_workspace" "model:test" >/dev/null
"$nom_package/nom" send \
    "$nom_db" "session:tui" "input:tui" "Exercise the two-pane client." >/dev/null
"$nom_package/nom" drive "$nom_db" "session:tui" >/dev/null

mkdir "$nom_tmp/relocated"
ln -s "$nom_package/nom" "$nom_tmp/relocated/nom"
ln -s "$nom_package/nom-tui" "$nom_tmp/relocated/nom-tui"
NOM_CLI="$nom_tmp/relocated/nom" \
    "$nom_tmp/relocated/nom-tui" --check "$nom_db" "session:tui" \
    >"$nom_tmp/check.out"

rg -q 'head=[1-9][0-9]*' "$nom_tmp/check.out"
rg -q 'chat=[1-9][0-9]*' "$nom_tmp/check.out"
rg -q 'development=[1-9][0-9]*' "$nom_tmp/check.out"
rg -q 'store-valid' "$nom_tmp/check.out"

nom_service_db="$nom_tmp/service.sqlite3"
nom_service_in="$nom_tmp/service.in"
nom_service_out="$nom_tmp/service.out"
mkfifo "$nom_service_in" "$nom_service_out"

export NOM_PROVIDER_MODE=adversarial-openai
export NOM_SCRIPT='((http 10000 200 75 "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"too late\"}}]}") (http 0 200 5 "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"after steering\"}}]}"))'
"$nom_package/nom" init \
    "$nom_service_db" "session:service" "$nom_workspace" "model:test" >/dev/null
"$nom_package/nom" serve \
    "$nom_service_db" "session:service" \
    <"$nom_service_in" >"$nom_service_out" &
nom_server=$!
exec 3>"$nom_service_in"
exec 4<"$nom_service_out"
IFS= read -r nom_response <&4
printf '%s\n' "$nom_response" |
    rg -q '^[(]nom-service 1 "session:service"[)]$'

if "$nom_package/nom" steer \
    "$nom_service_db" "session:service" "input:foreign" "stale writer" \
    >"$nom_tmp/foreign-writer.out" 2>&1
then
    printf '%s\n' "service admitted a second session writer" >&2
    exit 1
fi
rg -q 'session is held by another nom writer' \
    "$nom_tmp/foreign-writer.out"

# The line bound has to hold where the line is read, not after it is whole.
# `read-canonical` refuses more than a mebibyte, but only once it has something
# to refuse: 100 MB with no newline in it took `nom serve` to 3 GB resident
# without that check being reached, and the process that dies to the OOM killer
# is the one holding the exclusive write lease. Two mebibytes is enough to cross
# the bound; what matters is the answer and that the service is still there
# afterwards, having resynchronized on the next line rather than closed.
awk 'BEGIN {
    line = "x"
    while (length(line) < 2097152) line = line line
    printf "%s\n", substr(line, 1, 2097152)
}' >&3
IFS= read -r nom_response <&4
printf '%s\n' "$nom_response" |
    rg -q '^[(]response #f error "request line exceeds the protocol byte bound"[)]$'
printf '%s\n' '(request "request:resync" snapshot)' >&3
IFS= read -r nom_response <&4
printf '%s\n' "$nom_response" |
    rg -q '^[(]response "request:resync" ok '

printf '%s\n' \
    '(request "request:send" send "input:service" "start work" coding)' >&3
IFS= read -r nom_response <&4
printf '%s\n' "$nom_response" |
    rg -q '^[(]response "request:send" ok '
printf '%s\n' '(request "request:drive" drive)' >&3
IFS= read -r nom_response <&4
printf '%s\n' "$nom_response" |
    rg -q '^[(]response "request:drive" ok [(]driving[)]'

nom_live=false
for nom_index in $(seq 1 100); do
    printf '(request "request:live:%s" snapshot)\n' "$nom_index" >&3
    IFS= read -r nom_response <&4
    if printf '%s\n' "$nom_response" |
        rg -q '[(]live [(][(]"provider'
    then
        nom_live=true
        break
    fi
done
test "$nom_live" = true

# This is the transport property the TUI exists to preserve: steering commits
# through the same runtime while the provider is genuinely live. A second
# process with a stale replay head would make the later completion lose CAS.
printf '%s\n' \
    '(request "request:steer" steer "input:steer" "change direction")' >&3
IFS= read -r nom_response <&4
printf '%s\n' "$nom_response" |
    rg -q '^[(]response "request:steer" ok '

nom_completed=false
for nom_index in $(seq 1 300); do
    printf '(request "request:complete:%s" snapshot)\n' "$nom_index" >&3
    IFS= read -r nom_response <&4
    if printf '%s\n' "$nom_response" | rg -q 'after steering'
    then
        nom_completed=true
        break
    fi
done
test "$nom_completed" = true

exec 3>&-
exec 4<&-
wait "$nom_server"
nom_server=

printf '%s\n' \
    "PASS tui: panes/snapshot/Unicode/relocation/live steering/store verification"
