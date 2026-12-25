# SUMMARY4: nom session — the stack pops, one fork, worlds, promotion

## What this era is

08-25 evening through 08-30. Forty-nine commits after SUMMARY3's last
correction (53254a3), ~5,455 insertions. The spine: "context as
continuation" stopped being a metaphor. Delegated cells got their own
frames; a stored continuation became invokable (`fork`); the three forks
were unified on paper; worlds became authority-checked positions; and the
era ends mid-flight in promotion — moving the session's world to a forked
cell's outcome.

The session ran under a standing loop: write, commit, review, fix, next
feature. Design questions were answered in `research/` **before** the
verb each time, the way FORK-AUTHORITY.md set the pattern.

## Arc 1: frames — the caller stops holding its children's transcript

Measured before built (ba1f8cc): **86% of a delegating cell's context was
its children's transcript**. Then a delegated cell writes into its own
frame (adabd33), pinned offline first — no child node reaches the caller's
context (c3283f7) — with an offline instrument for folds under delegation
finding the bug live testing had missed (4966240).

Measured live after (911466f), same environment, frames on — four cells,
three children, one join, four separate frames in the store:

```
caller (lineage:main)   6 nodes    6,358 bytes
child A                19 nodes   73,020 bytes
child B                18 nodes   49,286 bytes
child C                11 nodes   36,663 bytes
```

165,327 bytes of context across the frames; 6,358 of them — **4%** — in
the caller's, where before the change the caller held 100% of a
36,566-byte total.

Also this arc: frames were found half-wired (0ac5c13 — every write site
parameterised, no read site); `nom context` lists the frames and walks any
of them (d379d42); a session becoming unreadable exactly when it had the
most to say was fixed (4162d10); the fold folds the frame under pressure,
not the session's (68487f1). A retract-and-remeasure pair brackets the
arc: d7606fb withdrew numbers measured on amnesiac children, c9947ab took
the honest one offline (a child's requests against its own 25-node frame:
6,335 → 69,069 → 73,219 → 70,689 → 69,846 → 74,062 → 74,905, where the
flat pre-change figure was 7,950).

THE-STACK-NEVER-POPS.md records what the fix actually took.

## Arc 2: `fork` — invoke a stored continuation

The authority questions were answered before the verb existed (5189abd),
then `fork` shipped (2240d95). A lineage became a position in the DAG, not
a set of nodes (d19fd3d). Legal fork points were decided (484d951), the
third read site fixed — a cell you cannot steer (714ad7f) — the other
unbounded projection bounded (7de713b), half of "(position, invocation)"
found decorative and removed (b28ca23), and `fork-context` exposed at the
unit layer (ea293eb).

## Arc 3: the three forks are one fork

THREE-FORKS.md (e6b7ad0). A fork is one operation — **re-enter a
continuation with something different** — and what differs is the only
thing separating the three: contexts differ in the record the cell
compiles, worlds in the filesystem it acts on, assumptions in the facts it
believes.

Why `fork-context` came out durable for free: a frame is a position in a
DAG that is **already in the log**. Re-entering it is a walk, not a
replay; nothing is re-executed, nothing held between invocations. That is
the whole of nom's claim that a durable log beats in-process `call/cc`.
`speculate.sls` is the opposite and the document is blunt about it: the
harness nom was built to replace, living inside nom — real continuations,
worktree mounts, gone the instant the process dies. **Its deletion is owed
and not yet done**; speculate.sls, speculate-live.ss, speculate-tests.ss
and speculate-nom-tests.ss are all still on disk.

## Arc 4: worlds — from fingerprints to positions

WORLD-AUTHORITY.md first: nom had world *fingerprints*, not positions; who
may name one is an authority question; what inherits and what does not.

- **A world is one tree oid** (2fd2632). The positions committed an hour
  earlier could not rebuild a world: `git diff` skips untracked files and
  `untracked-content-state` ran `hash-object` without `-w` — names content
  without storing it. Same mistake twice, recorded as such: hashing throws
  away what a position needs, and the replacement threw away the same
  thing somewhere else. A world is now `git add -A` against a private
  index → one tree.
- Materialising a world, with a bound on how many (56e965f); a mount that
  fails must not keep the slot (3b8761b); a cell's world, and the one
  place containment is decided (42c242d); a cell with nowhere to run has
  **failed, not raised** (31e6592); reclaiming a mount a cell will never
  use again (fe3144e).
- **A fork may name a world**, if the session made it (97fb372).
- **Step 4 had not actually happened** (21390d1 + dcefdfe): the `world`
  threading edit landed on the wrong one of two delegated-child call
  sites; the build was clean because `world` is bound at both, and every
  test passed because nothing had yet asked a forked cell what world it
  carried. The fixture became a real git repository so `run-process`
  receipts record real positions. This is the era's signature failure
  mode — a step reading as done.
- A refused `send` exited 0 (295de9e) — scripts driving nom could not see
  a refusal.

## Arc 5: promotion — in flight, uncommitted

PROMOTE-AUTHORITY.md (committed, b2a38be) answers step 5 before the code.
The merge is a **base-checked apply, not a merge**: world trees are
write-tree snapshots with no ancestry for a merge-base, and endpoint diff
would revert the session's own drift. Requiring the session's world to
still equal the cell's fork base makes the apply clean by construction and
makes the refusal a fact (`session-moved`), not rejected hunks. The cell
must be terminal; the promoted world is the cell's **final receipt world**,
read from the object database, never re-observed from the mount. The one
rule a pure reducer cannot check — that the session has not moved — is why
this is an obligation (`run-promotion`) with a runtime observation, the
shape `validate-fold-candidate` already has.

The code WIP (~355 insertions, uncommitted, **does not load**):

- `domain.sls` — `promotion` entity kind (requested/landed/refused;
  scope cell base target landed-world reason), `run-promotion` obligation
  kind, terminal-state case. Vocabulary cardinality 27→28 in
  vocabulary-tests.ss, `promotion` registered as a lifecycle kind.
- `reducer.sls` — `promote` principal command (guards: principal,
  exact-3 payload, ids, known cell, duplicate promotion, terminal cell,
  cell has world, final-receipt-world resolvable → creates `requested`
  promotion + `run-promotion` obligation); `apply-promotion` deliver
  handler for `(promoted WORLD)` / `(promotion-refused REASON ...)`;
  `cell-final-receipt-world`.
- `tools.sls` — `world-promotion-merge!`: private `GIT_INDEX_FILE` scratch
  index, read base → diff base..cell-tree → apply, with
  `world-promotion-bytes` observation bound and typed refusals
  (`not-a-git-workspace`, `unknown-base`, `diff-failed`,
  `exceeds-observation-bound`, `apply-failed`, `session-moved`,
  `result-unobservable`).
- `runtime.sls` — `drive-promotion!`.

**Known broken, in order:** (1) `world-oid?` is referenced at
tools.sls:653 but defined privately inside reducer.sls:4280 — unbound on
load. (2) runtime.sls ~1166: `(obligation-payload payload)` self-reference,
must be `(obligation-payload obligation)`. (3) `drive-promotion!` has no
call site — the drive loop does not yet dispatch `run-promotion`. (4) No
promotion tests exist yet. (5) The new code violates scheme-quality §1 —
`promote` destructures its payload with `cadr`/`caddr` instead of matching
the tagged list at the boundary; this must be converted before commit.

## Corrections and discipline of this era

Recorded in commit bodies rather than quietly edited, per house rule:

- **"'37 suites' is not a number anyone measured"** (975233b). Twenty-eight
  commit messages said `make test` was 37 suites green; it reports 33 PASS
  lines (32 distinct — the CLI workflow runs twice) plus four cargo
  targets. The figure traced to a review summary, carried forward without
  a run — nine times by me, in messages that also said every claim must be
  verifiable. Consequence: no suite count is cited in this document,
  because none was measured this session either.
- **A page bounded by count is not bounded** (848daea), and then **an entry
  too big for a page** defeated the byte window too — `bounded-head` keeps
  one entry unconditionally (it must, or paging stalls), so a
  `provider-report` bounded only by `canonical-datum?` came back whole.
  Rendered as its own absence: `(event-elided SEQUENCE NODES BYTES)`. Same
  commit found an assertion that asserted nothing (62101dd).
- **The fold-bound deletion was withdrawn** (752212f): "I misread the
  code." §4.2 was recorded as no longer a promise rather than silently
  dropped (775d914).
- **Step 4 hadn't happened** (21390d1) — see arc 4.

## The interrupt: tooling (user's standing priority, not yet built)

Mid-promotion the user dropped the feature work: *"we need to use a
linter, indentation and some kind of paren assist"*, plus a correction
that I was **not** following /scheme-quality §1 — writing `car`/`cdr`/
`cadr` where the house rule is match-at-the-boundary. The paren failure
that motivated the request is real and mine: `world-promotion-merge!`
landed one closer short, hand-counted closer runs failed repeatedly, and
the worst symptom was misleading — an *extra* closer ended the library
form mid-file, so the reader parsed fine and expansion failed with
"unbound identifier" for a definition visibly present 300 lines earlier.

Research before building (user's instruction), findings:

- **No maintained Chez/R6RS formatter or linter exists.** `fmt` 0.8.11
  (synthcode) is a data pretty-printer, not a source formatter: Chez's
  reader erases `[` `]` identity, so read→print cannot round-trip house
  style. scheme-langserver is an editor LSP (Chez 9.x-era, buggy,
  diagnostics limited to library-not-found); rgherdt/scheme-lsp-server has
  no Chez support.
- **Emacs cannot lint Chez brackets.** `check-parens` accepts `(a]` — it
  treats both kinds as one paren class; Chez requires same-kind. Proven
  by minimal repro. `indent-region` in scheme-mode is not house style
  either: a 990-line diff on untouched base.sls (house style indents
  aligned continuations one column deeper).
- **Plan:** repo-owned `scripts/lint-scheme.ss` — an exact-kind bracket
  checker that is string/comment/`#\x`-literal aware, reports the
  unmatched opener's line, and defers to the Chez reader as authority
  (reader round-trip); an accessor ratchet pinning per-file counts of
  multi-level accessors (`cadr`/`caddr`/`cddr`…), failing on growth —
  plain `car`/`cdr` in named-let loops stays idiomatic; `make lint` wired
  into `make test`; `make indent` via `emacs --batch` only after a
  deliberate one-time normalisation commit. Interactive paren assist
  already exists in the user's Emacs (lispy, show-paren-mode) — the gap
  is CI-side, not editor-side.

## Where this leaves the loop

Done this era: frames, `fork`, three-forks unification, worlds as one-tree
positions with inheritance and containment, promotion design. Owed, in
order:

1. Land promotion: fix the `world-oid?` export, the
   `(obligation-payload payload)` self-reference, wire drive-loop
   dispatch for `run-promotion`, convert the new code to match-style per
   §1, add
   break-tested promotion tests, `make test` green, commit.
2. The tooling above — the user's explicit priority, dropped-in mid-era
   and still first in the queue.
3. Delete `speculate.sls` and its three satellites — the three-forks
   argument makes them the harness nom replaces.
4. Longer leg: assumptions/ATMS — "nowhere; not built" is still the
   third fork's row in the table.

## Honest assessment

Three of the era's four legs now exist as durable, authority-checked
operations: contexts re-entered (`fork`), worlds named and inherited,
promotion designed with its refusals typed. The third fork — assumptions —
remains unbuilt and honestly labelled so.

The era's failure mode was steps that read as done: the wrong-call-site
world threading (green build, green tests, nothing asked the question) and
the suite count carried forward unmeasured. Both were caught by review
passes run *after* the commits — late, which is why they cost rework
rather than minutes. The corrective is already house law (verify before
claiming; evidence must be checked); what this era shows is that it has to
be applied at commit time, not at review time.

And the standing confession: this document was written at the user's
request in a hurry, mid-break. The WIP numbers above (355 insertions,
line references) were read from the diff this session; the measurements
were read from commit bodies, not re-run. Nothing here should be cited as
a verified state of `make test`.

---

## Review pass (post-write)

Every falsifiable claim above was checked against the tree after writing.
Findings, in the house manner:

**One claim was imprecise, now corrected above.** "Whether the drive loop
dispatches `run-promotion` is unverified" understated it: `drive-promotion`
appears exactly once in runtime.sls — at its definition. There is no call
site. The dispatch does not exist, which is why the wording now says so.

**The review itself made the `(a]` mistake first.** Re-verifying the
Emacs claim, the initial repro used `(a] b)` and Emacs flagged it — which
looks like a refutation. It isn't: that file has a genuinely unmatched
`)`. The honest repro is a file containing only `(a]`: scheme-mode
`check-parens` passes it, and the Chez reader refuses it
("parenthesized list terminated by bracket"). The claim stands; the first
check of it was wrong, and the difference between the two repros is the
whole point — Emacs counts paren-class balance, Chez enforces paren-kind.

**Everything else held as written:** 49 commits and 5,455 insertions in
the era range; 355 insertions in the WIP; `world-oid?` unbound across
tools.sls:653 ← reducer.sls:4280; runtime.sls:1166's
`(obligation-payload payload)`; zero test files mentioning promotion; 14
accessor-call lines added in the WIP reducer diff (the §1 violation, now
counted); the 990-line `indent-region` diff on untouched base.sls,
re-measured at exactly 990; lispy and `show-paren-mode` present in
yuimacs.el; all four speculate files still on disk; and every measurement
in arcs 1–4 traced to the commit body that owns it.
