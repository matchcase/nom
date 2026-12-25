# Strict review pass: SUMMARY3 and the session behind it

> **Status: all findings dispositioned.** Every fix below was break-tested —
> reverted, the named check watched to fail, restored by exact inverse edit,
> suites reconfirmed. `make test` is 37 suites / 1416 checks green, `make
> smoke` green, and the build works for the first time since it broke.
> Commits `9021062`, `4ba5292`, `9fea7be`, `6d4a8ad`, `4829ffd`, `c3a16d7`,
> `f51072b`. Disposition is recorded per finding.

Method: every falsifiable claim in SUMMARY3.md was checked against the
repository, the test suites, and the bench stores on disk. Where a claim was
about a *fix being pinned*, the fix was deliberately broken and the named
check re-run — the discipline this project established in SUMMARY2 §6 and
SUMMARY.md §20. Reviewed against SUMMARY.md and SUMMARY2.md for continuity of
standards, not just internal consistency.

Everything below is reproducible from the commands in each finding.

---

## HIGH

### H1. The fold-tool "regression suite" pins nothing. The headline fix is unprotected.

> **Fixed** (`9021062`). Suite pins summary.maxLength and token_estimate.maximum to the candidate bound and pins that neither is the tail reserve. Break-tested: `summary-maxlength-is-the-candidate-bound` fails with `(24000 expected 2000)`. Writing it surfaced a second live bug — the native response decoder still bounded incoming summaries by tail-reserve, so an oversized candidate was published and refused only at activation; the scripted provider mirrored the same wrong bound, which is why offline suites never reproduced the live geometry. Both fixed, with a provider-conformance regression proving nothing is published.

SUMMARY3 (repairs table): *"Advertises candidate bound; regression suite pins it."*
Commit `80ccc6b`: *"Regression suite scheme/fold-tool-tests.ss walks route-tools-json
and pins summary.maxLength to the candidate bound."*
`research/FOLD-SOAK.md`: *"regression suite ... pins summary.maxLength to the
candidate bound."*

`scheme/fold-tool-tests.ss` contains exactly one assertion — that a tool named
`nom_fold` is advertised. It computes `parameters` and `props-list` in its last
five lines and then **never asserts on them**. `maxLength` appears nowhere in
the file.

Verified by break-test: reverted `fold-tool` in `scheme/nom/provider.sls` from
index 2 (candidate) to index 3 (tail-reserve) — the exact bug the live soak
found — and re-ran:

```
PASS fold-tool: 1 checks
fold-tool-tests EXIT=0
```

The suite passes with the bug fully restored. Fix restored by exact inverse
edit; tree confirmed clean.

This is the same defect class the session's own first review pass caught in
`oracle-registry-tests` ("printed FAILED but exited 0") — a harness that
cannot fail — reintroduced in the file written to prevent it, and then asserted
as done in three separate documents.

**Fix:** assert `(jref parameters "properties") → "summary" → "maxLength"` equals
2000 (the candidate bound from the fixture's `make-fold-limits`), and confirm
the assertion fails under the index-3 break before committing.

### H2. The error-mending repair has zero regression coverage anywhere.

> **Fixed** (`4ba5292`). context-tests drives `drop-error-chains` over real effect-attempts in three outcome states, plus a whole-lineage walk. Break-tested twice: predicate replaced with `#f` (five nodes kept where three expected), and the original state-based misclassification (the reconciled receipt and its reply dropped, the failed one kept — the defect exactly inverted).

SUMMARY3 (repairs table): *"`tool-result-errored?` ... Now classifies on outcome
`(succeeded ...)` regardless of observed/reconciled."*

Verified by break-test: replaced the `effect-attempt` arm of
`tool-result-errored?` in `scheme/nom/context.sls` with `#f`, disabling error
mending completely.

- `make smoke` — green, exit 0, all five organs "passed".
- `make test-backbone` — **green, exit 0, all 30 suites**, 1356 checks.

Nothing in the repository detects that error mending has been switched off.
The `mending-cascade` smoke organ only asserts that the work-request reaches
`completed` after a failing effect, which is true with mending disabled. Fix
restored by exact inverse edit; suites reconfirmed green.

By contrast the cascade repair **is** properly pinned: emptying
`provider-attempt-negative-states` fails `node-by-lost-attempt-is-stale` in
`context-tests` (exit 255). That is what H1 and H2 should look like.

### H3. "ox-alpha-free swept 9/9 environments" — the fanout row is a deepseek run from the previous session.

> **Corrected** (`4829ffd`). RACE-LADDER reads 8/9 with a store named per row, fanout marked not raced, and all eight re-verified. SUMMARY3 carries the correction.

SUMMARY3 and `research/RACE-LADDER.md` both list `fanout (delegation) 45–98s`
in the ox-alpha-free 9/9 table, dated 2026-08-25, under "store replay verified
after each drive".

Eight ox-alpha stores exist and check out — each `(model "ox-alpha-free")`, each
with one `completed` work-request, replay valid:

```
fizzbuzz-ox wordcount-ox needle-ox fixcalc-ox roman-ox datapipe-ox
implspec-ox multifile-ox      → all completed, all ox-alpha-free
```

There is **no ox-alpha fanout store**. All three fanout stores are
`(model "deepseek-v4-flash")`, and the newest (`fanout.sqlite3`) is dated
Aug 24 05:44 — before this session's races (07:22–08:07 on Aug 25).

So the evidenced result is **8/9 for ox-alpha**, with fanout carried over from
a different model on a different day. The "9/9 sweep" is the headline number in
both the summary and the race ladder, and it is the one number in the document
that the stores contradict.

**Fix:** either run fanout on ox-alpha and keep the store, or restate as 8/9
with fanout listed under deepseek where its evidence actually lives.

### H4. The break-test discipline was abandoned, silently.

> **Back in force.** Every fix in this pass names the check that failed when it was reverted. SUMMARY3's corrections section records that the discipline was dropped.

SUMMARY2 §6 records the rule as binding on all remaining work: *"deliberately
break the fix with a scripted, uniqueness-asserted substitution → run the
specific named check and confirm it fails → restore via the exact inverse."*
SUMMARY.md §20: *"had every central claim verified by breaking it and watching a
named check fail."* SUMMARY2 §4 shows what compliance looked like — three break
iterations recorded, with irritants, for a single permission-bit fix.

Commit bodies mentioning a break, an inverse edit, or a named regression check:

- 2026-08-01 → 08-22 (prior sessions): **22**
- 2026-08-23 → HEAD (this session): **1**, and that one is an incidental
  word match, not a break-test.

H1 and H2 are the direct consequence: two fixes shipped with claims of
regression coverage that does not exist. SUMMARY3 does not mention the
discipline, does not claim to have followed it, and does not disclose dropping
it. A reader of the three summaries in sequence would reasonably assume it held.

---

## MEDIUM

### M1. `ed505ca` is a 15-file, 730/691-line batch rewrite committed as one "review pass".

Twelve distinct behavioral fixes in one commit — `provider.sls` (±298),
`context.sls` (±139), `oracle-registry-tests.ss` (±253), plus a suite deletion —
with no per-fix regression named and no break-test evidence. Prior sessions
committed one fix per commit with its regression check named in the body
(`d08b23b` is the model). Nothing in this commit can be reverted independently,
and H2's undetectable regression is inside it.

### M2. The assessment wiring in `bench/run-env.sh` has never actually run.

> **Fixed and exercised** (`9fea7be`). Subject is `-`, the input id carries the run's start time, failure is loud. Verified offline end to end against a scripted provider — the path records for the first time. Break-testing the new guard found a defect in nom itself: `nom assess` printed `(submission rejected ...)` and exited 0, so no script could see a refusal. Rejected submissions now exit 65, pinned in `scripts/test-cli.sh`.

SUMMARY3: *"`run-env.sh` now records a mechanical assessment after every env run
— checker pass/fail as score via `nom assess` ... Verified live against
fizzbuzz-ox store with two same-score assessments producing `(voc stalled)`."*

The VOC half is true and verified: `nom status bench/run/fizzbuzz-ox.sqlite3
session:fizzbuzz` → `(voc stalled (assessments 2))`.

But those two assessments have input ids `input:assess-manual` and
`input:assess-manual-2` — recorded by hand. Querying every bench store:

```
fizzbuzz-ox   → 2 assessments (both manual)
needle-ox, fixcalc-ox, roman-ox, fanout → (assessments)   [empty]
```

No store anywhere contains an assessment produced by the script's `input:assess`
path. The line added in `287e5c4` has never been exercised end to end, and its
`|| true` means it never will fail loudly if it doesn't work.

Two latent problems in that line, both hidden by the `|| true`:
- the subject is a hardcoded digest,
  `request:3cae5b4b6fc0…`. It happens to be stable across environments because
  it derives from the identical prompt text — change that string in the script
  and every assessment silently stops recording. `nom assess` accepts `-` for
  the subject; use it.
- `input:assess` is a fixed input id, so a second run against the same DB
  collides.

### M3. `run-env.sh` swallows every exit code the "zero harness failures" claim rests on.

> **Fixed** (`9fea7be`). `verify-store`'s exit code reaches the verdict and the caller; each run prints one machine-readable `VERDICT` row so race tables stop being retyped by eye.

`drive`, `status`, `ledger`, and `verify-store` all end in `|| true`.
SUMMARY3 and RACE-LADDER assert *"Zero harness failures across every run"* and
*"store replay verified after each drive"* — but a failed replay in this script
prints and continues, and the run still reports its checker verdict. The claim
happens to be true (I re-ran `verify-store` on `fizzbuzz-ox`, `multifile-ox`,
`datapipe-fold`: all `store-valid`), but the harness was not in a position to
detect the opposite. The evidence for the claim is my re-run, not the races.

### M4. "~1550 checks" is ~200 checks high.

> **Corrected** (`4829ffd`). Now 1416 across 37 suites under the full `make test`.

Measured, full `make test-backbone`, exit 0, 61s wall:

```
30 suites, 1356 checks
```

30 suites is exact. 1356 ≠ ~1550, even adding the four smoke-only suites
(+33 → 1389). Same number is repeated in commit bodies. Use 1356.

### M5. The speculative organ's advertised mechanism is not the mechanism.

> **Corrected** (`6d4a8ad`). The header now says the flag is the mechanism, and why `dynamic-wind` forces it.

SUMMARY3: *"promote-K keeps world mounted, skip-K unwinds"* — echoed from the
`speculate.sls` header: *"jumping to it from inside a winder returns WITHOUT
unwinding, so the promoted world stays mounted."*

That is not how `dynamic-wind` behaves, and the code knows it: the inline
comment twelve lines lower says *"dynamic-wind runs AFTER on every exit,
including the promote jump — so the after thunk guards itself"*, and promotion
is actually implemented with a mutable `keep-mounted?` flag. The interesting
claim (continuation semantics do the work) is false; the boring implementation
(a flag) is correct. The module header and the summary should say so.

### M6. "base-ref threads through for non-HEAD forks" is false at the cell.

> **Fixed** (`6d4a8ad`). Optional trailing argument, validated. Break-tested: restore the hardcoded `"HEAD"` and `base-ref-forks-where-it-says` fails with `((#t #t) expected (#t #f))`.

Added to SUMMARY3's speculative row in the post-review rewrite.
`speculative-cell` hardcodes `"HEAD"`:

```scheme
[winder (make-worktree-winder source path "HEAD" index)]
```

`make-worktree-winder` takes a `base-ref`, but no caller of `speculative-cell`
can supply one. Non-HEAD forks are not reachable through the organ.

---

## LOW

### L1. The five new vocabulary horizons are exempt from the distinctness check.

> **Fixed** (`4829ffd`). One `every-horizon` list feeds distinctness, a census pinned at ten, and the substantive floor. Break-tested by duplicating an entry.

`vocabulary-tests.ss:156` builds `horizons` from the five original horizons
only. The five added this session (`provider-consumer-kind`, `await-target`,
`command-algebra`, `oracle-kind`, `containment-class`) are cardinality-pinned
but never checked for being copies of each other — the exact failure the check
exists to catch (*"a copied horizon is worse than none"*). The section header
also says "the four organ horizons" above five of them.

### L2. Two of the five smoke organs are named for mechanisms they do not exercise.

> **Fixed** (`4829ffd`). Renamed `refusal` and `failed-effect`; the header names where each real mechanism is pinned.

- `gate` does not reach `validate-oracle-response`; its own comment says the
  scripted adapter fails during decode, before the reducer. (The gate itself is
  real and correctly wired — `reducer.sls:2693`, on the live dispatch path,
  six unit checks. It is just not what this organ tests.)
- `mending-cascade` tests neither mending nor cascade (see H2), and its comment
  block is a verbatim copy of `gate`'s, describing a read-file/max-bytes case
  while the code runs `run-process false`.

Five organ groups totalling six checks is thin for "the ignition switch".

### L3. `RESULT variant=none attempts=0` misreports the speculative measurement.

> **Fixed** (`f51072b`). Reports candidates walked. The driver's K is now one list rather than three copies of two names, and the `measure-only` flag is validated instead of silently falling back to promote mode.

`speculate-live.ss:196` prints `attempts=0` whenever no candidate promotes,
because the count only exists inside a successful result record. In
measure-only mode — which refuses every candidate by design — two candidates
did run (13 and 5 turns, both `completed`). The raw output at
`/tmp/opencode/spec-ox.txt` reads `RESULT variant=none attempts=0` directly
under evidence of two full drives.

### L4. Speculative and reference-harness evidence lives only in `/tmp`.

The ox-alpha K=2 measurement survives as `/tmp/opencode/spec-ox.txt`; the three
reference harnesses are `/tmp/opencode/reference/{deepseek-harness,prime-agent}`.
Nothing under `bench/run/` records the speculative runs (the `spec*` directories
there are empty, dated Aug 23). Every number in RACE-LADDER's "Speculative
economics" section is unreproducible after a reboot.

### L5. Cross-model fold table leaves `?` where the store has the answer.

> **Filled in** (`4829ffd`) from the store, with the replay recipe.

RACE-LADDER's comparison table lists deepseek's rejected/failed columns as `?`.
The store answers directly:

```
datapipe-fold    (ox)  10 folds: 4 activated, 1 rejected, 5 failed
datapipe-fold-ds (ds)  12 folds: 7 activated, 5 rejected, 0 failed
```

### L6. Unit drift: "256-token blocks" (SUMMARY3) vs "256-byte cache-read blocks" (RACE-LADDER).

> **Corrected** (`4829ffd`).

The field is cache-read **tokens**. RACE-LADDER is wrong.

### L7. Findings ledger not updated; skill file written outside the repo.

> **Partly fixed.** The scheme-quality skill is vendored at `.claude/skills/scheme-quality/SKILL.md` so it survives a clone, and installed for Claude Code. `research/REVIEW_FINDINGS.md` still does not carry this pass's entries — this file is the ledger for it.

`research/REVIEW_FINDINGS.md` was last touched 2026-08-22, `TODO.md` 2026-08-22.
SUMMARY2 §5 established that every review finding gets an entry with its
disposition there. Seven reviewer invocations this session produced no entries;
their findings exist only in commit bodies and SUMMARY3. Separately, the
twelve-rule skill file was written to `~/.config/opencode/skills/scheme-quality/`
— outside the repo, unversioned. SUMMARY3 does disclose this.

### L8. Deleted suite: defensible, slightly narrower replacement.

`oracle-substitutability-tests.ss` (187 lines) was deleted in `ed505ca` as "the
superseded twin suite". It was **never wired into the Makefile**, so no CI
coverage was lost, and `oracle-registry-tests.ss` is a genuine replacement that
drives three oracle types end to end. Note only that the surviving shape
assertion covers three entity kinds where the deleted one required five
(`verification` and `work-request` dropped).

---

## Verified accurate — no action

These were checked against code, suites, or stores and hold:

- **Uniform gate is real and live.** `validate-oracle-response` is called at
  `reducer.sls:2693` before dispatch, ahead of every response arm, with six
  unit checks in `reducer-tests`.
- **Cascade repair is properly pinned.** Break-test fails
  `node-by-lost-attempt-is-stale`, exit 255.
- **`make smoke` green, ~3.5s; `smoke.ss` alone 0.93s.** Both corrected numbers
  in the rewritten SUMMARY3 are accurate.
- **30 backbone suites, green, exit 0.**
- **Fold soak numbers exact.** ox 10/4/1/5 and deepseek 12/7 confirmed by
  replaying both stores' `fold-request` transitions.
- **Eight ox-alpha env runs are real** — right model, completed, replay valid.
- **VOC is live and correct.** `(voc stalled (assessments 2))` on fizzbuzz-ox.
- **Speculative cross-candidate finding is correct.** `/tmp/opencode/spec-ox.txt`
  shows candidate B's first turn at `cache-read=0`, candidate A 13 turns,
  candidate B 5.
- **Ten vocabulary horizons with cardinality tripwires**, five added this
  session — count exact.
- **Decision-cache hit path is tested**, not only the miss (`oracle-tests.ss:120`).
- **The honest-assessment section is honest.** Its caveats — toy-tier task
  evidence, n=2 both OpenAI-compatible, folds never fired until forced — are
  the right ones and are not softened.

---

## Assessment

The live work is sound and the numbers drawn from stores are accurate — I could
not find a fabricated measurement. The failure is in the *verification layer*:
two of the three repaired organs ship with regression coverage that does not
exist (H1, H2), one headline sweep number is not backed by its stores (H3), and
the project's own break-test rule — the thing that would have caught all three
before commit — was dropped without disclosure (H4).

SUMMARY3's post-review rewrite is a real improvement in framing, but it
corrected prose while leaving the coverage claims underneath it false. The
"pre-existing organs repaired this session" framing is also worth a second look:
cascade invalidation (`8fe6533`, Aug 23 18:10) and error mending (`147c130`,
Aug 24 02:19) were written *by this same work arc*, roughly fifteen hours before
being repaired. Calling them "pre-existing" is true of the calendar and
misleading about authorship — this arc shipped both dead on arrival, and that is
the more useful lesson than "found by review".

**Recommended order:** H1 and H2 first (write the two assertions, break-test
both, commit). Then H3 (run fanout on ox-alpha, or restate as 8/9). Then M4's
number and M2's `-` subject. H4 is a process decision for the operator, not a
patch.

---

## What is still owed

Everything above is dispositioned. These are the items that a patch cannot
close:

1. **Fanout on ox-alpha.** The sweep is honestly 8/9 until it is raced. Costs
   nothing but time — ox-alpha-free is free.
2. **Rung 2.** Every competitive claim still rests on fizzbuzz and roman
   numerals. One real-repository benchmark, even a small one, is the
   difference between a defensible kernel claim and a defensible harness
   claim.
3. **Speculative evidence that survives a reboot.** The K=2 measurements live
   in `/tmp/opencode/spec-ox.txt`; every other number on RACE-LADDER replays
   from a store. The driver should write its stores under `bench/run/`.
4. **`research/REVIEW_FINDINGS.md`.** Untouched since 2026-08-22 despite two
   review passes. The ledger convention from SUMMARY2 §5 is worth keeping or
   worth retiring deliberately — drifting out of it silently is the worst of
   the three.
5. **CI has never actually run.** The workflow is written and its targets all
   pass locally, but nothing has executed it on GitHub yet. Until a run goes
   green it is a plan, not a gate.
6. **`reducer.sls` is 6,741 lines.** Not urgent, but H2's defect — a
   predicate that could be switched off with nothing noticing — is the kind
   that lives in files that size.

---

## Addendum: is this a professional harness or a student project?

Asked directly, so answered directly. The honest answer is that nom is two
things at different maturity levels, and the summaries do not distinguish them.

### The kernel is not a toy

These are real and verified, and the named competitors do not have them:

- **Event-sourced store with replay verification that actually holds.**
  `verify-store` returns `(store-valid "session:multi-file-refactor" 628)` on a
  628-event live session. opencode's event log is an append-only stream for the
  UI; it is not a reducer whose replay is checked to reproduce state.
- **A real authority chain**: proposal → approval → authorization →
  execution-digest → single-use consumption, each an entity in the store, the
  consumption verifiable after the fact. `smoke-authority-granted-and-consumed`
  checks it end to end.
- **Structural budget enforcement** and typed receipts carrying footprints.
- **Vocabulary horizons with cardinality tripwires** — closed symbol sets that
  fail the build when they grow until someone restates what became unsayable.
  I have not seen this discipline in any comparable codebase.
- 30 suites, 1356 checks, deterministic replay, 17 Rust tests green.

### The harness around it is a student project

**1. It does not build.** — **fixed** (`9fea7be`): the library order is
derived from the import graph now, `make test` passes end to end in 84s,
and the packaged CLI starts in 38ms against the source CLI's ~1s. What
follows is the finding as written.

`make build-nom` failed:

```
Exception in compile-whole-program: "build/chez/lib/nom/refine.wpo"
does not define expected compilation instance of library (nom refine)
```

That takes down `make build`, `make package`, `make test-package`,
`make release-smoke`, and therefore `make test` — the only green targets are
`test-backbone` and `smoke`. `dist/nom` is a stale binary from Aug 3 that
predates `nom assess`. Every race this session ran through `bench/nom`, the
source CLI, at ~1s of library loading per invocation. This is recorded in a
code comment in `bench/nom` and **nowhere else** — not in TODO.md, not in
research/BENCHMARK.md, not in any of the three summaries. A session-closing
status document that reports "30 suites green" while the build is red is
reporting the half that passes.

**2. There is no CI.** — **fixed** (`9fea7be`): `.github/workflows/ci.yml`
runs smoke + backbone as one job and build + tui + package as another.
As written: no `.github/`, no pipeline. "Green before every commit"
is an honor system on one laptop — and H1/H2 above are what that produces.

**3. No transport resilience.** — **fixed** (`c3a16d7`): `Retry-After` is
honored via `CURLINFO_RETRY_AFTER`, the endpoint's window beating nom's
guess, clamped so a broken proxy cannot park a cell, jitter retained. The
rest of nom's policy turned out to be ahead of opencode's already: the
transient set is a range (529, Cloudflare 520-524) and only the wire is
retried. As written: SUMMARY3 lists opencode's retry policy
(maxRetries=8, exponential backoff with jitter, `Retry-After` honored, 429/500
only) under "patterns observed but NOT yet adopted". A harness that does not
handle 429 does not survive an afternoon against a real provider under load.
This is the single highest-value item on that list and it is unimplemented.

**4. The tool vocabulary is seven tools** — *withdrawn.* This one assumed a
consumer harness. nom is deliberately a development "race car" first, with
the consumer harness derived from it later, and a closed seven-tool
vocabulary is a coherent choice for that. The horizon documents it. What
remains true is that comparisons to opencode should say which surface is
being compared.: read-file, list-files, search-files,
write-file, apply-patch, run-process, git-status. No web fetch, no search, no
LSP or symbol-level navigation, no plan/todo surface. `tool-vocabulary-horizon`
is admirably explicit that this is deliberate — but "deliberate" and
"competitive with opencode" are different claims, and the summaries lean on the
first to imply the second.

**5. The task evidence is toy-tier and the summaries know it.** fizzbuzz,
roman numerals, wordcount. The competitors are measured on SWE-bench-Lite and
Terminal-Bench class work against real repositories. RACE-LADDER's rung 2
("rally") is exactly this and is marked "not yet". Until that rung is climbed,
"goes toe to toe with DeepSeek Harness / prime-agent / opencode" is not a
supportable claim, and SUMMARY3's own honest-assessment section says so.

**6. Code shape.** `reducer.sls` is 6,741 lines and 300 KB in one file — a
quarter of the Scheme in the project. `provider.sls` is 2,684. Files that size
are where H2-class defects hide: a predicate can be silently disabled and no
suite notices.

**7. Operational hygiene.** The benchmark runner swallows every exit code
(`|| true`), carries a hardcoded request digest, and writes its evidence to
`/tmp` — where the speculative measurements and all three reference-harness
clones currently live, one reboot from gone.

### What this means for the next move

The differentiator claim in SUMMARY3's opening — typed receipts,
execution-binding digests, structural budget enforcement — is *true and
defensible*, and it is the thing worth building on. But it is a kernel claim,
and the gap to the named competitors is not another organ. In rough order of
leverage:

1. Fix the whole-program build; get a release artifact that isn't from Aug 3.
2. Wire CI on `make test-backbone` + `make smoke`, so H1/H2 cannot recur.
3. Implement the retry/backoff pattern already documented in provider.sls's
   target list.
4. Climb rung 2: one real repository benchmark, even a small one. Every
   competitive claim currently rests on fizzbuzz.
5. Widen the tool vocabulary, or stop comparing against harnesses whose surface
   is ten times larger.

Organs 2 through 4 are the interesting research. None of them is what stands
between nom and being taken seriously.
