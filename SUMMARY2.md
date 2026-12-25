# SUMMARY2 — session handover: review pass + out-of-scope fixes

**Status snapshot for picking this session back up.** Companion to
[`SUMMARY.md`](SUMMARY.md) (full project history through A3); this document
covers only the current `/loop` session's work, which is a strict review pass
over the just-landed work followed by fixing the items previously marked
"out of scope: UI" or left as open design decisions in
[`research/REVIEW_FINDINGS.md`](research/REVIEW_FINDINGS.md).

Governing principle throughout: Bennett's Razor (arXiv:2301.12987) — prefer
the weakest hypothesis with the same admissible set.

---

## 1. What triggered this session

Running under `/loop`, autonomous, no user approval gate (user AFK). The
active instruction chain, most recent first:

- **"Good work, review pass and after fixing everything continue on the out
  of scope work!"** — the instruction driving all of Phase 2 below.
- Before that: "Please run a strict review pass, and work on all of the
  important work items! There is a high chance that mistakes were
  made/research was not properly used, so review is from first principles
  before continuing!" → "Please go ahead" / "go ahead" → `/loop continue`.

## 2. Phase 1 — Scheme backbone review-and-fix (complete, committed)

Strict review pass on landed A3-step-5 work found and fixed 5 pre-existing
defects, each committed with a break-test (commit fix → scripted single-line
break asserted unique → confirm the *named* check fails → exact inverse
restore → reconfirm green):

1. **Provider retry over-broad** (`scheme/nom/provider.sls`,
   `scheme/nom/http.sls`) — retry region in `invoke-openai!` narrowed to
   exactly the transport call + status classification. New `&http-oversized`
   condition type added so oversized responses are re-raised, not retried.
   New fixture: `/overbound` in `scheme/fixtures/http-server.rb` +
   `scheme/provider-http-tests.ss`.
2. **Fold-relief gate mismatch** (`scheme/nom/context.sls`,
   `scheme/nom/runtime.sls`) — `selection-requirement-table` entry for
   `selection-full-history` corrected to `(selection-full-history)` (was
   incorrectly declaring `summary-capacity`); `pending-fold-pressure` now
   filters via `selection-requires?`. Both sides of the declaration/
   enforcement pair had to move together.
3. **`fold-request` entity field audit** (`scheme/nom/domain.sls`,
   `scheme/nom/reducer.sls`, `scheme/nom/context.sls`,
   `scheme/nom/policy.sls`, `scheme/nom/runtime.sls`) — traced every
   `entity-field ... 'fieldname` read site before deleting anything. Result
   **overturned** the plan's own assumption that most fields were
   re-derivable from pressure: only `compiler` and `requested-at-ms` were
   genuinely dead and dropped. `rebase-bytes` renamed to
   `tail-reserve-bytes` throughout (naming, not behavior). Plan increments
   (f)/(g) reversed as unnecessary once the audit was done.
4. **Platform timeout race**, **CLI byte-counting**, **search unsearchable
   count** — three smaller pre-existing review-finding defects, each fixed
   and break-tested individually (see commit history for exact diffs;
   messages follow the "review claim confirmed" convention visible in
   `git log`).

Also shipped in this phase: the new **`assessment` entity** feature
(SYNTHESIS §6 item 4) — `(assessment (recorded) (subject head-sequence judge
criteria score evidence))`, full reducer validation chain including
`record-assessment`, CLI `nom assess`/`nom assessments` commands, client
methods, and test coverage across `vocabulary-tests.ss`, `reducer-tests.ss`,
`scripts/test-cli.sh`.

All of Phase 1 is committed. `research/REVIEW_FINDINGS.md`,
`research/SYNTHESIS.md`, `backbone/PROMPT_PROJECTION.md`, `TODO.md` were
updated to reflect it.

## 3. Phase 2 — out-of-scope (Rust/TUI) fixes

Four items previously deferred as "out of scope: UI" in
`research/REVIEW_FINDINGS.md`, now being worked through with the same
break-test discipline as Phase 1.

### Fix 1 — ratatui `ListState` offset bug (HIGH, committed)

`src/ui.rs`. Both the chat pane and the development pane render functions
were building `ListState::default().with_offset(first).with_selected(app.chat_selected)`
— i.e. resolving the selection against **absolute indices into the full
backing collection**. ratatui 0.30.2 resolves offset/selection against the
slice actually handed to the `List` widget, not the backing collection, so a
scrolled pane highlighted the wrong row. Fixed by computing
`selected = app.chat_selected.saturating_sub(first).min(count.saturating_sub(1))`
and passing only `.with_selected(selected)` (no `.with_offset`). New test:
`a_scrolled_pane_highlights_the_selected_message`. A single-message test
could never have caught this — the fix's regression test uses a multi-item
scrolled slice specifically to expose it.

### Fix 2 — `--init` argument parsing (MEDIUM, committed)

`src/main.rs`. `--init [WORKSPACE [MODEL]]` positional-with-optional-tail
parsing replaced with a bare `--init` flag plus named `--workspace PATH` /
`--model MODEL` options, so `--init` stops guessing which trailing arguments
belong to it. `parse_options()` now delegates to a testable
`parse_arguments(impl IntoIterator<Item = OsString>)`. New `#[cfg(test)] mod
tests` with 4 tests.

### Fix 3 — `App::settle()` busy-spin on dead transport (LOW/MEDIUM, committed)

`src/harness.rs`, `src/app.rs`, `tests/service.rs`. `Harness::wait`
previously returned `Option<(Ticket, Reply)>`, which cannot distinguish "no
reply yet, keep waiting" from "no reply will ever come" (a dead/disconnected
transport). Replaced with `pub enum Waited { Reply(Ticket, Reply), TimedOut,
Gone }`, matching `RecvTimeoutError::Timeout` vs. `Disconnected` vs.
no-transport explicitly. `App::settle()` now handles `Gone` via a new
`fail_pending(&mut self, reason: &str)` helper (shared with
`check_deadline`). New test seam `install_severed_transport` and test
`a_dead_transport_reports_gone_not_a_timeout` / `settle_ends_promptly_when_the_transport_is_gone`.

**Notable break-test result**: intentionally breaking this fix (routing
`Disconnected` to `TimedOut` instead of `Gone`) produced an actually-observed
60+ second hang in the test harness before the test finally failed — a live
reproduction of the exact defect, treated as strong empirical confirmation
rather than a tooling problem. Reverted via exact inverse edit; suite
reconfirmed green afterward.

### Fix 4 — mistagged status field in snapshot model (LOW, committed)

`src/model.rs`. The `SAMPLE` fixture used `(blocked (approval "approval:1"))`
but the real service emits `(blockers ...)` — the fixture didn't speak the
tag the service actually emits, so a parser bug in the blockers path had no
regression coverage. Fixed the fixture tag, added a blockers-captured
assertion to `parses_versioned_snapshot`, and a new test
`a_mistagged_status_entry_is_not_the_blockers` that pins the *wrong* tag as
a non-match.

### Fix 5 — `installed-mode-at` permission widening (MEDIUM, committed)

This was the last item on the punch list. See §4.

## 4. Fix 5 — closed

**The defect** (per the existing `research/REVIEW_FINDINGS.md` entry):
`installed-mode-at` in `scheme/nom/platform.sls` bundled two independent
rationales into one function — (a) preserve executability so scripts don't
silently lose `+x`, and (b) never carry forward setuid/setgid/sticky bits —
and satisfied both by discarding the *entire* prior mode and picking from
exactly two fixed values (`#o644` / `#o755`). Side effect: a file
deliberately `chmod 0600`'d (confidentiality-restricted) got silently
widened to `0644` on overwrite, with no record of the widening anywhere.

**The fix**: preserve all permission bits via `(bitwise-and mode #o777)`
while still stripping special bits (which live outside `#o777`), and plumb
the resulting mode into the `write-file!` tool's receipt so the permission
effect is no longer invisible.

**Resolution notes**:

- The signature question flagged below as an immediate risk resolved as a
  non-issue: `atomic-write-workspace-file` takes `. maybe-mode` (rest-style),
  so passing `mode` as a bare 5th positional argument binds `maybe-mode` to
  `(mode)` correctly — no `(list mode)` restructuring needed.
- Committed as `d08b23b`. Regressions:
  `a-restricted-write-stays-restricted` (platform-tests) and
  `write-receipt-names-the-mode` (tools-tests, new this pass).
- Break-test took three iterations: discarding the prior mode entirely trips
  `executable-bit-preserved` first (harness aborts at first failure), and
  forcing read bits on without masking specials trips `setuid-bit-not-copied`
  first. The isolating break — strip specials but force group/other read on,
  `(bitwise-ior #o044 (bitwise-and mode #o777))` — fails *only* the named
  check with irritants `(420 384)` (`#o644` vs `#o600`). Restored via exact
  inverse edit; suites reconfirmed green.
- Resolution recorded under the `installed-mode-at` entry in
  `research/REVIEW_FINDINGS.md`; the design adopted is exactly the one that
  entry's closing question anticipated.

## 5. Remaining work — none offline

The exhaustive sweep of `research/REVIEW_FINDINGS.md` is done: every entry
(1 new-code finding, 9 pre-existing, 2 A3-step-5 follow-ups) carries its
disposition and none remain open. The four entries fixed earlier in Phase 2
that still read "Out of scope: UI" were annotated with their resolutions so
the file matches reality.

## 6. Continuation session — review pass + TODO §3a items (all committed)

A follow-up pass reviewed the landed Fix 5 (clean: `get-mode` is a Chez
primitive, no receipt-usage consumers parse exact shapes, all other
`atomic-write-workspace-file` call sites pass 4 args) and then worked the
TODO.md §3a list:

- **Item 4 answered** (`9cb65e8`): a deterministically-refused fold costs
  exactly one provider round trip and never retries — `next-fold-attempt`
  returns `#f` for retry-class `deterministic`, so `schedule-fold!` never
  re-submits the same source-key+configuration. BONE-17's id fix is the
  second lock behind that gate.
- **Item 3 resolved** (`8eb6cb2`): three of `validate-fold-source`'s four
  uncovered refusals now pinned clause-by-clause in `context-tests` with
  per-clause break confirmation; the fourth, `source-missing`, was deleted as
  provably unreachable behind the staleness probe (trace recorded in code).
- **Item 2 built** (`d0a4df1`): `accumulate-tests`, a new suite running the
  auto14 shape offline — accumulated multi-turn history, folds landing as a
  clean cascade mid-request, zero corrections — with two break-test
  confirmations (scheduling disabled; BONE-19-style single-boundary
  selection).

**Still open, both needing the operator:**

1. **The live re-run (`auto15`)** — needs ~$1 of real credits and someone to
   ask before spending. It remains the only end-to-end evidence that a real
   session folds and finishes.
2. **§3a item 5 / §3 decisions** — `fold-limits` store migration timing and
   the declined missing-store message patch are deliberate-decision items,
   not patches.

## 7. The prototype phase

Direction changed by operator decision: stop converging toward the common
harness shape; build the organs only this substrate can host. The plan of
record is now [`research/PROTOTYPE.md`](research/PROTOTYPE.md) — oracles as
adapters (A2/A8), speculative frames on git-worktree worlds (A5/A6), justified
revisable memory (ATMS discipline), situations written down (A10
completed). First organ landed: **the refinement-typed tool vocabulary**
(`c367bdf`) — six closed forms over tool arguments declared once in
`tool-schema-table`, projected twice (model bundle + validator), refusals
returned as structured type errors that ride the corrective-turn path
verbatim; fifteen ad-hoc ensures deleted; horizon published in-module. 25
suites green. Evidence base since: `research/COMPETITIVE-GAPS.md` (rival
score engines mapped to organs), `research/BENCHMARK-SMOKE.md` (first live
smoke: 4/4 environments + SIGKILL-reconcile-complete arc, $0.15),
`research/FANOUT.md` (**subagent = cache + subtree measured live**: sibling
cells share a 12,948-byte identical request head; delegation survived two
wire defects caught by the benchmark itself).

A merciless review pass over the vocabulary (`2e78287`) found five defects,
all of the same shape — *what does a malformed declaration do?* — and fixed
them: unknown tools crashed into prose instead of the typed verdict;
unknown base types refused every value while blaming the value; enum
rendering crashed on numeric members inside its own failure path;
declarations were never audited (now validated when a bundle is built);
and apply-patch's base-tree had been silently narrowed to 4096 chars —
reverted to the weaker older admissibility, with `unbounded-lengths` added
to the horizon as the honest record of why. Two bound names that were one
quotient collapsed into one. Bennett's razor applied concretely: prefer
the behavior that admits more, and make every silent narrowing either
justified or undone.

## 6. Working discipline established this session (apply to all remaining work)

- Before any batch/irreversible edit: commit first so a diff exists
  afterward (global `CLAUDE.md` instruction).
- Every fix: minimal regression test that fails without the fix → apply
  fix → test passes → commit → deliberately break the fix with a scripted,
  uniqueness-asserted substitution → run the *specific named* check and
  confirm it fails → restore via the *exact inverse* substitution (never
  `git checkout` to revert — see memory `never-git-checkout-to-revert`) →
  full suite green again.
- Trace real call/read sites before deleting anything "apparently dead" —
  the `fold-request` audit is the cautionary example: the plan's own prior
  assumption was wrong.
- Match rationale to code 1:1 — when a function bundles two independent
  behavioral guarantees (as `installed-mode-at` did), fix so each
  guarantee is satisfied on its own terms, not via a shared shortcut that
  quietly satisfies one at the expense of the other.
