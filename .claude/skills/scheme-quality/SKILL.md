---
name: scheme-quality
description: Idiomatic Chez Scheme/R6RS rules for writing and reviewing Scheme code — match over car/cdr, evaluation-order hazards (map is unordered in Chez), quasiquote pitfalls, arity discipline, guard/condition safety, trace-based debugging per CSUG ch3. Use when writing, editing, reviewing, or debugging ANY .sls/.ss Scheme file.
---

# Scheme Quality (Chez / R6RS)

Apply every rule below when writing or touching Scheme. Each rule cites a
real incident where violating it cost a debugging session; the incidents are
why the rule exists.

## 1. Match at the boundary; never leak positional access

Durable values are tagged lists (`(tag field ...)`). Match them ONCE where
they enter your function, bind named fields, and work on those names.

```scheme
;; GOOD: house macro (nom base) — enforces tag AND exact length
(match-tagged-list segment
  [(context-segment id kind reference author trust roles provenance)
   (do-thing id kind reference)]
  [else #f])

;; BAD: positional access deep in computation — one inserted field shifts
;; every index silently
(list-ref segment 2)
(caddr segment)
```

Notes:
- `match-tagged-list` has NO wildcard: `[(answer _ _ _) ...]` expands to a
  lambda with duplicate `_` parameters and fails to compile. Bind distinct
  throwaway names (`ignored-id`).
- The vendored `(matchable)` library IS available for plain `match` with
  patterns like `[() ...]`, `[(first . rest) ...]`. Pattern variables are
  PLAIN IDENTIFIERS — never write quasiquote unquotes in patterns:
  `[(,req . ,_)]` is WRONG and matches nothing (real incident: an entire
  test file's assertions dead because of this).
- A match with `[else #t]` after exhaustive list patterns is DEAD — delete
  it or make it crash; silently reporting success on malformed data hides
  bugs.

## 2. Chez `map` does NOT promise application order

Proven by instrumentation: a constant three-element list declared
`[a b c]` was visited as `[c a b]` by `map`'s optimized routine. Any
lambda passed to `map`/`for-each` that mutates shared state (hashtables,
boxes, `seen` dedup sets) makes program output depend on unspecified order.

Rules:
- If visit ORDER is load-bearing (pairing turns with results, rendering
  with cross-element dedup), use an explicit named-let walk:

```scheme
(let loop ([rest items] [acc '()])
  (if (null? rest)
      (reverse acc)
      (loop (cdr rest) (cons (render (car rest)) acc))))
```

- Better: eliminate traversal-order dependence entirely. Compute a PLAN
  (pure function of the ordered input) in one explicit pass, then render
  from the plan. Stateful pairing through a renderer is forbidden — it
  shipped offline-green/live-broken once already.
- "Group commit": when pairing produces partial results, either commit ALL
  members of a group or NONE. Half-committed groups recreate exactly the
  illegality (orphaned answers) the grouping exists to prevent.

## 3. Quasiquote pitfalls

- Inside quasiquoted data, `(list ,x)` builds a literal list whose FIRST
  element is the SYMBOL `list`. To embed an evaluated list, splice the
  binding directly: `` `(initialize ,routes ...) `` where `routes =
  (list r1 r2)` computed OUTSIDE the qq. Real incident: initialize rejected
  forever with "invalid route revision table" because the payload carried
  `(#list <entity>)`.
- Never put `,x` inside match patterns (see §1).
- Prefer building data with `list`/`cons` outside templates when any piece
  is itself a list-valued expression.

## 4. Arity discipline — check signatures before calling

- Similar procedures with different conventions are the trap:
  `make-json-object` takes ONE argument (a members list);
  `jobject` is variadic over members. Calling one like the other raises
  "incorrect number of arguments" at runtime inside guards that then blame
  something else. Grep the definition first.
- `fprintf`/`printf`/`format`: count directives vs arguments EXACTLY,
  including `~n`. Mismatches warn at compile and drop output at runtime —
  silent loss during debugging is worse than a crash (recurring incident).

## 5. Conditions: total accessors only

Inside a `guard` clause you know nothing about the condition's type.

```scheme
;; BAD: condition-irritants RAISES on conditions without an &irritants
;; component — your handler becomes a new crash site
(fprintf (current-error-port) "~s" (condition-irritants c))

;; GOOD: condition-datum / condition-message are safe here
(fprintf (current-error-port) "msg=~s datum=~s~n"
         (condition-message c) (condition-datum c))
```

- A bare `(guard [c (else #f)])` around a big body converts ANY failure
  into "no" silently. Keep the guarded region minimal and validate shapes
  BEFORE the guard so malformed durable data degrades deliberately instead
  of vanishing.
- Raising errors: name the failing procedure as `who` and irritate with the
  whole datum: `(error 'validate-declarations "malformed refinement" spec)`.
  Never a generic module-wide `'refine`.

## 6. Validation order and shape guards

Check membership BEFORE dereferencing: `(cdr (assq x table))` explodes as
"`#f` is not a pair" for unknown keys unless membership is ensured first.
Bind the lookup once and reuse it. Shape guards must pin MINIMUM structure
before any `cadr`-family access: require `(pair? (cdr spec))` before
`(cadr spec)` — one missing arity check turned a friendly declaration error
into a raw crash (two reproduced incidents).

## 7. Degrade, don't poison

One malformed element of durable history must never crash every future use
of it. Defensive reads with defaults at trust boundaries:

```scheme
(json-object-ref call "id" #f)          ; not bare json-object-ref
(json-array-values (json-object-ref o "tool_calls" (make-json-array '())))
```

then filter (`(filter string? ...)`). A poisoned lineage compile is worse
than one fenced turn.

## 8. Mutation discipline

- No `set!` on closed-over variables inside lambdas passed to higher-order
  functions (see §2).
- Accumulator-passing named lets beat mutable boxes for walks; reach for
  `set!` only for genuinely long-lived state, and prefer records/hashtable
  for it.
- Dead bindings (`(let ([outcome #f]) ...)`) are review flags — delete.

## 9. Resources and cleanup

- `mkdir` FAILS if the path exists; `delete-directory` SILENTLY does nothing
  on non-empty trees; `file-directory?` FOLLOWS symlinks. Tree clearing:

```scheme
(define (clear-tree! path)
  (for-each
    (lambda (entry)
      (let ([child (string-append path "/" entry)])
        (cond
          ((file-symbolic-link? child) (delete-file child))
          ((file-directory? child)
           (clear-tree! child) (delete-directory child))
          (else (delete-file child)))))
    (directory-list path)))
```

- Test scratch roots come from `(cadr (command-line))` and the Makefile
  wraps each suite in its own `mktemp -d` + trap. NEVER hardcode
  `/tmp/opencode/foo-v6` paths (collisions + leaked iteration debris).
- Internal `define`s must precede all expressions in a body; interleaving
  `(mkdir x)` between defines is an immediate expansion error. If a body
  needs action-then-bind, switch to `let*`.

## 10. Debugging workflow (CSUG ch. 3 — https://www.scheme.com/csug7/debug.html)

Reach for Chez's built-in instrumentation BEFORE fprintf scaffolding:

- `(trace proc)` / `(trace-define name (args) body)` /
  `(trace-let name ([v init]) body)` print calls and returns with
  tail-call-aware indentation — this would have exposed the map-order bug
  in minutes instead of hours.
- After an uncaught error, `(debug)` reenters the saved continuation;
  `(inspect obj)` examines anything including continuations; commands `?`,
  `s` (show frames+source), `e expr` evaluate in frame context.
- Debug scaffolding must be env-gated (`(getenv "NOM_DEBUG")`) AND removed
  before commit — leftover box-tag counters and chatter prints are debt
  (recurring incident).
- `printf` diagnostics lie under concurrency: labels read from shared
  counters interleave across threads. Tag with per-invocation identity
  (unique object, eq?-keyed registry) or don't print.

## 11. Tests must be able to fail CI

- House assertion style ENDS IN ERROR, never print-and-count:
  `(error 'suite label actual 'expected expected)` — an uncaught error exits
  nonzero and stops make. A harness that prints FAILED but exits 0 ships
  red-invisible regressions (real incident).
- Drive loops fail LOUDLY with blockers as irritant on timeout; never fall
  through to soft NOTE prints.
- Assertions test BEHAVIOR not existence: `(procedure? f)` proves nothing.
  When a predicate gains semantics, add cases exercising both branches
  against real entity states.
- Don't duplicate a twin suite: one owner per scenario, registered in the
  Makefile; superseded twins get deleted, not maintained in parallel.
- Invariants over captured wire/request data should encode the FULL legal
  shape (both directions: no unanswered calls AND no orphaned answers),
  with helpers extracted so the walk stays readable.

## 12. Comments and horizons

- One authoritative comment near its subject; references elsewhere ("see
  control-tool-names above"). Triplicated rationale paragraphs drift.
- Census-bearing text (command lists, vocabulary horizons) must be DERIVED
  or tripwired: enumerate from dispatch into a bound list, interpolate the
  count, and pin the cardinality in vocabulary-tests. Hand-copied censuses
  rot within weeks — one shipped naming four nonexistent commands.
- A two-element vocabulary cannot honestly carry a "(3)" class marker;
  parameterize audits by expected class count instead of padding prose.

## Incident log (rules ← real bugs)

| Rule | Incident |
|---|---|
| §2 | FIFO-through-map visited out of order → live 400s, offline green |
| §2 | `seen` hashtable mutated in map → nondeterministic request bytes |
| §1 | `(,req . ,_)` unquote patterns matched nothing; file's checks dead |
| §3 | `(list ,route)` embedded symbol `list`; session never initialized |
| §4 | `make-json-object` called varargs → arity error inside guard |
| §4 | fprintf arg/directive mismatch ate the debug evidence |
| §5 | `condition-irritants` raised inside handler, escaped the guard |
| §6 | `(cdr (assq tool table))` crashed before its own friendly error |
| §7 | Missing `"id"` default would poison every future lineage compile |
| §9 | mkdir on existing dir; delete-directory silently no-op on trees |
| §11 | Print-only test harness exited 0 on failure |
| §12 | Command horizon enumerated commands that do not exist |
