# Review findings — pass run after the trajectory projection commit (2a17068)

`/code-review high`. The reviewer resolved its range against `origin/main`,
which is 127 commits stale, so it audited the whole project rather than the
commit under review. Findings are split accordingly: one lands on the new code,
the rest are pre-existing and are recorded here rather than fixed, because they
are outside the feature loop and three of them touch the UI, which the task's
ground rules put out of scope.

`cargo test --lib` passed 20/20 during the review; `make test-backbone` and
`make build-nom` are green at HEAD.

## On the new code — fixed

Fixed in the commit that follows this file's first version.

- **`scheme/nom/trajectory.sls` `walk-events` is quadratic in the event log.**
  `histories` gains an entry per state-changing event, is never pruned, and is
  scanned by `assoc` on every event, with one more `assoc` per entity in the
  terminating `map`. The comment justifies the shape as avoiding a linear
  delete, but it pays that same linear cost on every event instead. nom
  designs for long sessions and `scaling-tests` already runs 10,000 entities,
  so an O(E²) projection is the one part of the outcome model that cannot be
  read on the sessions it exists for. Replace the association list with the
  hash discipline `base.sls` already provides.

  **Confirmed and fixed.** Measured before the fix at 1/4/13/47 ms over
  250/500/1000/2000 nodes — a clean quadruple per doubling — and after it at
  1/3/6/14 ms. `scaling-tests` now projects a trajectory over its 10,000-entity
  store (103 ms against a 400 ms bound) and the guard was confirmed to fail when
  `walk-events` is regressed to the association list.

## Pre-existing, not fixed here

Ordered by the reviewer's severity. Each needs its own verification before
anyone acts on it — this file records claims, not confirmed defects. Status
after the follow-up sessions: every entry below now carries its disposition
and none remain open.

- **HIGH `src/ui.rs:267` and `:356`** — `ListState::with_offset(first)` is set
  from absolute indices while `List` receives only `chat[first..first+count]`.
  In ratatui 0.30.2 both offset and selection index the *provided* items and
  clamp to `len-1`, so the pane highlights the wrong message and the operator
  reacts to something other than what is highlighted. The follow-to-end case
  works by accident, which is why nothing catches it.

  **Verified and fixed** (commit `9aca1ec`). The widget state was resolving
  absolute indices against a slice that already started at `first`, so any
  scrolled pane rendered its window partway into itself and put the highlight
  below the selection; follow-to-end hid it because the final window holds one
  item and everything clamps to zero. Selection is now computed slice-relative
  (`selected - first`, clamped to the slice length) and no offset is passed.
  Regression: `a_scrolled_pane_highlights_the_selected_message`, over a
  multi-item scrolled slice -- a single-message pane could never have caught
  this.
- **MEDIUM `scheme/nom/provider.sls:2191`** — the retry guard in
  `invoke-openai!` wraps `openai-response-execution!` rather than just
  `http-post-json`, so deterministic failures (invalid status range, oversized
  body, a route id that no longer resolves after `revise-configuration`) are
  classified `'retry` and re-sent. Three full billed POSTs before the error
  surfaces, and the superseded attempts record no usage, so metering
  under-reports.

  **Verified and fixed** (commit `fa58b1d`). The reachable case is the
  oversized body — `http-post-json` raises it after curl has paid for the
  response — and the route-revision ensure is the same shape one layer up,
  after `publish-artifact!` has already written the body, so each retry also
  published a duplicate artifact. The retried region is now exactly the wire:
  an oversized response raises a tagged `&http-oversized` condition and is
  re-raised rather than retried, and response processing runs outside the
  guard. `provider-http-tests`' `/overbound` scenario pins it (final state
  `failed`, endpoint asked exactly once), and removing the re-raise was
  confirmed to fail `and-was-billed-exactly-once` with 3 POSTs.
- **MEDIUM `scheme/nom/platform.sls:1871`** — a process reaped within the final
  poll tick is durably receipted as timed out. The wait loop tests the deadline
  before sleeping 10 ms, so a clean exit at ~4.995 s under `timeout-ms 5000`
  lands past the deadline with both pipes at EOF and all output captured, and
  `status->result` discards the real exit status.

  **Verified and fixed.** Reproduced 20/20 with a 40 ms child under a 45 ms
  bound — every clean `exit 7` receipted `(timed-out #f 15)`. The final check
  now tests open pipes only; every wait the adapter actually cuts short is
  flagged where it is cut (the wait-loop deadline branch, or pipes still open
  after the settle loop, which keeps the escaped-descendant receipts intact).
  Regression in `platform-tests` (`a-final-tick-exit-is-not-a-timeout`),
  confirmed to fail with the clock disjunct restored.
- **MEDIUM `src/main.rs:72`** — `--init` with both operands optional swallows
  the positional `DB` and `SESSION`; `nom-tui --init nom.sqlite3 session:main`
  silently initializes the wrong workspace with a bogus model. The comment
  claims this case is handled.

  **Verified and fixed** (commit `11a0d4d`). `--init` is a bare flag now;
  workspace and model come from named `--workspace PATH` / `--model MODEL`
  options, so it stops guessing which trailing arguments belong to it.
  Parsing moved into a testable `parse_arguments(impl IntoIterator<Item =
  OsString>)`, and four unit tests pin the shapes that used to be swallowed
  (including `--init DB SESSION`).
- **MEDIUM `scheme/nom/platform.sls:694`** — `installed-mode-at` collapses every
  non-executable mode to `#o644`, so an approved `write-file` against a file the
  operator restricted to `0600` republishes it world-readable.

  **Verified, and it is a deliberate documented choice rather than an
  oversight** — which changes what should be done about it. The line is
  `(if (zero? (bitwise-and mode #o100)) #o644 #o755)`, and the comment above it
  states the intent outright: "Executability is preserved… Nothing else is: the
  prior mode is not copied, so no write can carry a setuid, setgid, or sticky
  bit onto its result, and the modes this harness installs are exactly two."

  So there are two stated goals, not one. The reviewer's fix (mask `#o7000`,
  keep `#o777`) serves the first and abandons the second — predictability, that
  a nom write installs one of exactly two modes. What the written rationale does
  *not* cover is the confidentiality case: an operator who approves a `write-file`
  is approving *content*, and the permission widening is a second, unrequested
  effect that the approval does not name and the receipt does not record.

  That is a design decision with a recorded rationale, so it is not silently
  reversed here. The narrow question for whoever decides: is "exactly two modes"
  worth a tool call that can widen `0600` to `0644` without saying so? If the
  answer is no, the minimal change is to preserve `mode & #o777` and mask
  `#o7000`, and to name the resulting mode in the effect receipt either way, so
  the widening stops being invisible.

  **Resolved** (commit `d08b23b`), exactly as the question above anticipated:
  the answer was no. The two guarantees are now each satisfied on their own
  terms instead of through the shared shortcut that quietly traded one for the
  other. `installed-mode-at` reads the prior mode through the same
  fd-relative authority walk as before and masks it to `#o777`, so
  setuid/setgid/sticky still cannot ride onto the result; a file that does not
  exist yet installs as `#o644`. The mode is read *before* the write and passed
  explicitly into `atomic-write-workspace-file`, so the `(mode ...)` field the
  write-file receipt now carries in its usage data names the mode this write
  actually installed -- permission effects are on the record either way.
  Regressions: `platform-tests`' `a-restricted-write-stays-restricted` (a file
  pre-chmod'ed `0600` must survive an approved overwrite as `0600`; the old
  check asserted the widening itself) and `tools-tests`'
  `write-receipt-names-the-mode`. Confirmed by break: forcing the group/other
  read bits back on while leaving executability and special-bit stripping
  intact fails only `a-restricted-write-stays-restricted` (`#o644` ≠ `#o600`).
- **LOW/MEDIUM `src/app.rs:298`** — `App::settle()` busy-spins at full CPU for
  the whole 120 s service deadline when the transport channel disconnects,
  because `Harness::wait` returns `None` for both timeout and disconnect.
  `Harness::blocking` distinguishes them and returns `Broken`.

  **Verified and fixed** (commit `aa462ae`). `Harness::wait` now returns
  `Waited::{Reply, TimedOut, Gone}`, so a never-opened or torn-down transport
  answers `Gone` in zero time instead of as a timeout tick; `App::settle`
  fails the pending request immediately on `Gone` through a `fail_pending`
  helper shared with `check_deadline`, and `Harness::blocking` reports the
  closed transport for what it is. Regressions:
  `a_dead_transport_reports_gone_not_a_timeout` and
  `settle_ends_promptly_when_the_transport_is_gone`. Breaking the fix by
  routing `Disconnected` to `TimedOut` reproduced the defect live: a 60+ s
  hang before the test finally failed.
- **LOW `scheme/nom-cli.ss:865`** — `read-service-line` counts characters
  against `canonical-byte-limit`, a byte bound, so a line of 4-byte characters
  accumulates ~4 MB before the refusal the comment promises at 1 MiB.

  **Verified and fixed.** A live 1.4 MB line of two-byte characters passed the
  reader (700k chars) and was only caught downstream after allocation; the
  count now advances by each character's UTF-8 length and the reader refuses
  at the bound ("request line exceeds the protocol byte bound").
- **LOW `scheme/nom/tools.sls:584`** — the `unsearchable` count in a search
  receipt reports `(length skipped)` after the skip list was capped at 64, so a
  search that could not read 500 files durably records 64. The `partial` flag
  still fires, so absence is not falsely licensed, but the number is wrong.

  **Verified and fixed.** The walk carries an exact skip count beside the
  bounded sample; receipt and notes report the count, the artifact keeps the
  64-entry sample. Pinned in `tools-tests` with 70 unreadable files (count 70,
  sample 64, `partial`), confirmed to fail (64 ≠ 70) when regressed.
- **LOW `src/model.rs:518`** — the `SAMPLE` fixture still carries
  `(blocked ...)` while `parse_status` now matches on the `blockers` tag, so the
  new guard is untested even though the production path is correct.

  **Verified and fixed** (commit `ad997b9`). The fixture speaks the tag the
  service actually emits, `parses_versioned_snapshot` now asserts blockers are
  captured, and `a_mistagged_status_entry_is_not_the_blockers` pins the old
  tag as a non-match so a parser regression in that path has coverage.

## Review pass: A3 step 5, increment (c) — activation appends

- **MEDIUM `scheme/nom/context.sls:969`, `scheme/nom/reducer.sls:2249`,
  `scheme/nom/runtime.sls:1420,1724`** — every fold-pressure measurement names
  `selection-summarized` outright, while the route names its own selection and
  the prompt is compiled through *that*. The two agree for every route that
  ships (`selection-summarized` is `make-route`'s default) and for
  `selection-recent`/`selection-retrieval` the measurement over-counts, which
  is conservative. `selection-full-history` is the one that inverts: the append
  leaves covered nodes on the lineage, that selection renders them, and the
  scheduler measuring the summarized view would read pressure as *relieved* on
  a prompt that is still growing.

  This is not new breakage so much as a known consequence coming due.
  `PROMPT_PROJECTION.md` §7 step 4 already proves `selection-full-history`
  exhausts the usable window on the `auto14` shape (93,721 > 57,344 at 40
  nodes) and `capacity-tests` pins it. What the append changes is that a
  summary can no longer relieve it *at all*: before step 5(c) the rebase took
  covered nodes off the stored path, so even a full-history render was
  compacted. So the `summary-capacity` requirement
  `selection-full-history` declares — "this selection does not bound its own
  output, so something else must" — stays true as a statement and becomes
  unsatisfiable in fact.

  **Resolved, in part, and narrower than it first looked.** The trigger itself
  was never selection-blind: `pending-fold-pressure` sizes the request through
  `provider-context-size`, which compiles it with the route's own selection.
  What the fold sites name `selection-summarized` for is the *source*
  selection and the trigger cap, and both are safe either way -- a source has
  to be coverable, and the cap only makes folding more eager.

  The one site where naming a selection did harm is the room check, and it is
  fixed: `context-path-bytes` resolves `route-selection-selector` from the
  work's route. Measured against a compacted view no prompt of that route ever
  carries, a `selection-full-history` cell is told it has room it does not have
  and keeps running tools until the endpoint refuses the request;
  `architecture-tests`' `unbounded` scenario pins the difference.

  What remains is the declaration, not the arithmetic. `selection-full-history`
  still owes `summary-capacity`, and after the append no summary discharges it
  -- the fold lands and the render grows. That reading is deliberate and
  documented (`context-tests` asserts the two selections have parted company,
  and §7 step 4 proves this selection exhausts the usable window unaided), so
  the honest statement is that a route naming it is a route the operator has
  chosen to run unbounded, now with a room check that says so at the boundary.
  Whether the vocabulary should offer that at all is step 6's question.

  **Resolved** (commit `5311e0b`). The declaration was the false statement,
  and it came out the other way: `summary-capacity` now means "this selection
  is bounded by the summaries it renders", `selection-full-history` no longer
  declares it, and `pending-fold-pressure` folds only for routes whose
  selection does. The unbounded scenario flipped from pinning the waste (a
  summary bought and relieving nothing) to pinning the refusal to buy it, and
  the admission arithmetic no longer refuses a full-history route over fold
  bounds that buy it nothing. The wedge the old declaration guarded against
  cannot recur, because the scheduler never folds for such a route. This is
  the coeffect discipline of `SYNTHESIS.md` §5 applied at its own seam.

- **Checked and not a defect: `leading-summary-nodes` under the append.** The
  concern was that a summary now lands at the head, so a walk from the front of
  the view would always return `'()` and the gigafold/anchor branches of
  `select-fold-source` would be dead. It does not: the summary's covered nodes
  are dropped from the view, so the summary *is* the front of it, and the next
  nodes append behind. The gigafold checks in `architecture-tests` exercise the
  branch and pass. The one shape where the walk returns `'()` is a summary that
  landed behind nodes appended while it generated, and there the whole view
  including the summary is candidate material, which is correct.
