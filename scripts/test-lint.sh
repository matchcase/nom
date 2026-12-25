#!/bin/sh
# Break-tests for scripts/lint-scheme.ss. The linter is load-bearing now, so
# it gets the same treatment as the code it checks: each case must fail for
# the reason it names, and a case that could not fail is worth nothing.
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
lint="chez --program $root/scripts/lint-scheme.ss"
tmp=$(mktemp -d)
cleanup_lint_test() { find "$tmp" -depth -delete; }
trap cleanup_lint_test EXIT HUP INT TERM

cases="$tmp/cases"
mkdir "$cases"

fail() { echo "FAIL test-lint: $1" >&2; exit 1; }

expect_fail_containing() {
    name=$1
    pattern=$2
    shift 2
    if output=$($lint "$@" 2>&1); then
        fail "$name exited 0"
    fi
    case "$output" in
        *"$pattern"*) ;;
        *) echo "$output" >&2; fail "$name did not report: $pattern" ;;
    esac
}

expect_pass() {
    name=$1
    shift
    if ! output=$($lint "$@" 2>&1); then
        echo "$output" >&2
        fail "$name exited nonzero"
    fi
}

cat > "$cases/mismatch.ss" <<'EOF'
(define (f x)
  (let ([y 1]
        [z 2]) y])
EOF
expect_fail_containing \
    "exact-kind mismatch" "] closes ( opened at line 2" "$cases/mismatch.ss"

cat > "$cases/extra-closer.sls" <<'EOF'
(library (x)
  (export a))
  (define a 1))
EOF
expect_fail_containing "extra closer" "unmatched )" "$cases/extra-closer.sls"

cat > "$cases/missing-closer.ss" <<'EOF'
(define (f x)
  (+ x 1)
EOF
expect_fail_containing \
    "a missing closer" "unmatched ( opened at line 1" "$cases/missing-closer.ss"

# A backslash-newline inside a string is a line continuation (R6RS 4.2.7),
# and the line it ends still counts; without that, every line number after
# the string is off by one.
printf '(define s "a\\\nb")\n(let ([x 1]) x]\n' > "$cases/escaped-newline.ss"
expect_fail_containing \
    "a line number after a continued string" \
    "] closes ( opened at line 3" "$cases/escaped-newline.ss"

# Balanced brackets are not enough: the reader is the authority, and a dotted
# list with nothing after the dot gets past the scanner.
cat > "$cases/reader-refusal.ss" <<'EOF'
(define (f x) (cons x . ))
EOF
expect_fail_containing \
    "balanced brackets the reader refuses" \
    "the Chez reader refused" "$cases/reader-refusal.ss"

# `|...|' identifiers are not structure: brackets, `;' and `#|' inside them
# are symbol characters, and the reader accepts them.
cat > "$cases/bar-symbols.ss" <<'EOF'
(define |)x| 1)
(define |;| 2)
(define |#| 3)
(define after 4)
EOF
expect_pass "vertical-bar identifiers" "$cases/bar-symbols.ss"

# `#!r6rs' is a reader directive, not a shebang: code may follow it on the
# same line, and dropping that line loses a real mismatch.
printf '#!r6rs (define x 1))\n' > "$cases/inline-directive.ss"
expect_fail_containing \
    "a bracket error on the directive line" \
    "unmatched )" "$cases/inline-directive.ss"
printf '#!r6rs (library (y) (export) (import (chezscheme)))\n' \
    > "$cases/inline-directive.sls"
expect_pass "a library on the directive line" "$cases/inline-directive.sls"

# `read-error' is a legal symbol, not a sentinel: a private object is what
# tells a reader failure from a form whose name happens to be this one.
cat > "$cases/read-error-name.ss" <<'EOF'
(define a 1)
read-error
(define b 2)
EOF
expect_pass "a top-level read-error symbol" "$cases/read-error-name.ss"

# `file-exists?' is true for directories; that must be a diagnostic, not a
# raw Chez exception.
mkdir "$cases/a-directory"
expect_fail_containing \
    "a directory argument" "not a file" "$cases/a-directory"

cat > "$cases/two-forms.sls" <<'EOF'
(library (x)
  (export a)
  (import (chezscheme))
  (define a 1))
(define b 2)
EOF
expect_fail_containing \
    "a library in two forms" \
    "exactly one (library ...) form" "$cases/two-forms.sls"

cat > "$cases/accessor.ss" <<'EOF'
(define (f x) (cadr x))
EOF
expect_fail_containing \
    "unpinned accessor growth" "none pinned" "$cases/accessor.ss"

# The scanner must not see structure inside strings, comments, block
# comments, or character literals -- `#\)' and `#\"' are the traps.
cat > "$cases/literals.ss" <<'EOF'
#! /usr/bin/env chez --program
(define open-paren #\()
(define close-paren #\))
(define semi #\;)
(define quote #\")
(define s "a (string with [ brackets ] and #| not a comment |#")
;; a line comment with ( and ] and #\)
#| a block comment with ( ] and a nested #| ( |# still open? |#
(display s)
EOF
expect_pass "strings, comments, and character literals" "$cases/literals.ss"

cat > "$cases/clean.sls" <<'EOF'
(library (x)
  (export a)
  (import (chezscheme))
  (define a 1))
EOF
expect_pass "a clean library" "$cases/clean.sls"

# A self-referential vector is a datum the reader can hand back; the accessor
# walk must not follow it forever. `timeout' is the point: a regression here
# hangs rather than fails, which is worse.
cat > "$cases/vector-cycle.ss" <<'EOF'
#0=#(#0#)
EOF
if ! output=$(timeout 20 $lint "$cases/vector-cycle.ss" 2>&1); then
    echo "$output" >&2
    fail "a cyclic vector hung or failed"
fi

# The ratchet's other branches, in a throwaway tree so the real baseline is
# untouched: a decrease is a note rather than a failure, --update-baseline
# records it, and growth over a pinned count fails with its delta.
fake="$tmp/fake-repo"
mkdir -p "$fake/scripts" "$fake/scheme" "$fake/research"
cp "$root/scripts/lint-scheme.ss" "$fake/scripts/lint-scheme.ss"
printf '(display "poc")\n' > "$fake/research/poc-winder-reentry.ss"
cat > "$fake/scheme/pinned.ss" <<'EOF'
(define (f x) (cadr x))
EOF
cat > "$fake/scripts/accessor-baseline.sexp" <<'EOF'
(
  ("scheme/pinned.ss" 5)
)
EOF
fake_lint="chez --program $fake/scripts/lint-scheme.ss"
if ! output=$(cd "$fake" && $fake_lint 2>&1); then
    echo "$output" >&2
    fail "a decrease exited nonzero"
fi
case "$output" in
    *tighten*) ;;
    *) fail "a decrease did not suggest tightening the baseline" ;;
esac
(cd "$fake" && $fake_lint --update-baseline) >/dev/null 2>&1
if ! rg -q 'pinned.ss" 1' "$fake/scripts/accessor-baseline.sexp"; then
    fail "--update-baseline did not record the smaller count"
fi
if ! output=$(cd "$fake" && $fake_lint ./scheme/pinned.ss 2>&1); then
    echo "$output" >&2
    fail "a ./ spelling of a pinned path failed"
fi
printf '\n(define (g x) (caddr x))\n' >> "$fake/scheme/pinned.ss"
if output=$(cd "$fake" && $fake_lint 2>&1); then
    fail "growth over a pinned count exited 0"
fi
case "$output" in
    *"+1"*) ;;
    *) echo "$output" >&2; fail "growth did not report its delta" ;;
esac

echo "PASS test-lint: 14 cases and the ratchet's three branches"
