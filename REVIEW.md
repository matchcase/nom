# Backbone review

## Scope

This report records the final independent necessity and adversarial-soundness
passes over the complete headless backbone. The reviews were performed after
the initial implementation and before its first complete commit.

Necessity used one criterion: a component belongs only when removing it causes
an undesired effect or obstructs the final effect. Soundness used concrete
counterexamples across replay, CPS ownership, prompt folding, provider
configuration, costs, tools/processes, cancellation, packaging, and scale.

Both initial passes requested changes. Every concrete counterexample below now
has an implementation disposition and executable evidence.

## Necessity findings

| ID | Finding | Disposition |
| --- | --- | --- |
| N1 | Durable positional lists were repeatedly revalidated by entity/event/obligation accessors, and validated proposals plus high-arity commands remained positional. | Replaced internal entity, event, obligation, validated-proposal, and high-arity command values with immutable records. Explicit boundary functions convert versioned tagged wire/log data exactly once. The 10,000-entity test improved from roughly 11 s append / 33 s replay to roughly 1 s / 2 s on the same host. |
| N2 | The completed Stage-0 Chez/Rust comparator had no dependency in the product effect but remained in normal builds and tests. | Removed its Rust and Scheme kernels, fixtures, packaging, reports, targets, and generated artifacts. The language decision remains in `THEORY.md` and repository history. |
| N3 | A 5,000-line reducer appeared to blur ownership between engines. | The proposed library split was not applied mechanically: it would export trusted transition internals without changing an authority boundary. Ownership is instead enforced by the existing CPS contract: only the reducer changes state; pure handlers return events/obligations; no handler drives work or invokes adapters; the driver only redelivers durable obligations. Command decoders and structured values were separated into records, while one exhaustive dispatcher remains the review point for semantic ownership. |
| N4 | The development projection was advertised as complete while omitting several lifecycle categories. | Projection version 3 now produces one ordered entry for every durable entity creation/transition, including session, active scope, context, pins, budgets, relationship metadata, and artifacts. Tests equate its entry count with lifecycle-event count. |
| N5 | Fold path/rebase and child-start loops rebuilt lists quadratically. | Converted the affected loops to tail-recursive `cons`/single-`reverse` accumulation. Child start also tracks event count directly and pattern-matches child specifications. Order-preservation tests cover fold source and rebased tail order. |

N3 is an intentional simplicity decision, not a deferred refactor. A module
boundary is required when it narrows authority or dependencies; line count
alone does not justify a callback/context framework around a pure reducer.

The criterion is sound; the sentence "one exhaustive dispatcher remains the
review point for semantic ownership" is not, and is corrected here. `reduce`
(`scheme/nom/reducer.sls:6101`) is a router with an `else` clause returning
`(rejection 'unknown-input ...)`; `deliver` (`:6025`) is a second router, also
with an `else`. Chez performs no exhaustiveness checking on either, so neither
is exhaustive in any enforced sense — an unhandled command is a runtime
rejection, which is the right behaviour and is not what "exhaustive" claims.
Nor are the dispatchers where semantic ownership lives. That is spread across
154 top-level definitions in a 6,176-line file, the largest being `cancel-work`
at 315 lines, `apply-grant` at 240, `finish-work` at 216, and `start-children`
and `provider-prepared` at 215 each. THEORY-6 is the concrete refutation: the
`pending-tools` queue's cross-cutting invariant had to be replicated by hand at
nine assignment sites precisely because no dispatcher owns it.

What survives is the part that carries the authority argument, and it is the
part N3 was answering: only the reducer changes state, pure handlers return
events and obligations, no handler drives work or invokes an adapter, and the
driver only redelivers durable obligations. Those are enforced by the CPS
contract and by `validate-projection`, not by file layout, and splitting the
file would not strengthen them — which is why the split was declined. The
review point for semantic ownership is the invariant list in `THEORY.md`
section 17, not a dispatcher.

## Soundness findings

| ID | Severity | Finding | Repair and evidence |
| --- | --- | --- | --- |
| S1 | High | Planned provider work was pinned only to a provider ID, so restart could silently substitute another endpoint/configuration. | Routes and attempts now persist the exact adapter ID, implementation, deployment, and configuration. Compilation and preparation recheck equality. A same-ID/different-configuration restart fails before reservation or request publication. |
| S2 | High | Configuration revision bypassed nonfoldable context-capacity preflight. | `revise-configuration` now uses the same candidate-state preflight as initialization and pinning. An undersized replacement is rejected atomically; the old generation remains active and usable. |
| S3 | High | Recovery and close could race a driver between committed `Started` and live-operation registration; recovery could also run after a worker moved from live state to a queued conclusive completion. | Both operations now hold the drive lock across live/completion checks and store mutation, with drive-before-queue ordering. Recovery rejects queued completions so the driver must consume their evidence first. Barrier-controlled and queued-completion tests cover both races. |
| S4 | Medium | Node/depth limits did not bound one enormous string or bignum. | Canonical input now has a 1 MiB aggregate UTF-8 bound, 100,000-node bound, depth 1,024, and 4,096 integer-digit bound. Tests reject oversized decoded leaves and a directly corrupted oversized SQLite event before replay. Large content belongs in bounded artifacts. |
| S5 | Medium | Packaging merged into `dist/nom`, allowing an old unknown file to survive. | Packaging builds and verifies a fresh exact-manifest sibling, rejects unsafe/unknown existing entries, swaps through a recoverable fixed backup, and removes only verified files. The package test seeds an unknown executable and proves replacement fails closed. |
| S6 | High | Runtime artifact publication could race `runtime-close!` and use SQLite while it was being closed. | Runtime publication now shares the drive/close lock and rechecks closed state after acquiring it. A barrier-controlled test proves publication cannot pass a driver turn; close therefore serializes after publication or wins and makes publication fail closed. |
| S7 | Medium | Multi-tool decoding published a valid write/patch artifact before validating later siblings, so a malformed later call refused the turn but left earlier planned content in the store. | Tool decoding now returns validated arguments plus unpublished artifact plans. The interpreter publishes them only after the entire batch passes. A regression case places a valid write before a malformed write and proves the request fails without publishing the first content. |
| S8 | High | The first Ratatui transport launched `nom drive` in one process but submitted steering and reactions through other CLI processes. Each process retained a different replay head, so a live completion could lose the store compare-and-swap after a UI mutation. | `nom serve` now keeps one Scheme runtime behind a bounded canonical line protocol. The TUI sends prompts, steering, decisions, snapshots, and drive requests through that runtime. A database-file lease rejects another mutating process. The packaged integration test steers while an adversarial provider is observably live and proves the cancelled branch is replaced and completed without a stale-head failure. |

## Additional repair

An interrupted HTTP contract test could orphan its Ruby fixture. The fixture
now exits when its test parent dies, and the suite removes its private temporary
directory through a signal/exit trap. Normal completion and forced-parent-death
checks both pass.

## Live-provider follow-up

A later live OpenAI-compatible run found three gaps that the deterministic
scripted path did not expose:

- `runtime-wait!` used `#f` for both timeout and quiescence, allowing the CLI to
  close while an adapter was live or a fold retry was still in backoff. Its
  contract now returns `#f` only for quiescence. Live-to-completion queue
  transfer is observed under one lock, removing the completion race.
- Providers may return several tool calls despite
  `parallel_tool_calls: false`. The calls are accepted as one turn but drained
  through the existing single-await dispatcher. Every proposal/await identity
  is collision-checked before the first call opens, so no later collision can
  make an already executed effect's terminal evidence unrecordable.
- The OpenAI adapter incorrectly read Anthropic's
  `cache_creation_input_tokens`. OpenAI Chat cache writes are now
  protocol-defined as zero; OpenAI cached-token and DeepSeek hit/miss evidence
  must describe one consistent input partition. A nonzero generic cache-write
  rate no longer makes every otherwise known OpenAI charge unsettled.

The fixture's port handoff also now uses write-then-rename, removing the race in
which the test observed an existing but still empty port file.

The subsequent structural boundary review was also accepted. Provider behavior
is now governed by `backbone/PROVIDER_CONFORMANCE.md`, and a first-class delayed
adversarial Scheme adapter feeds raw bodies and transport outcomes through the
same interpreter as the live HTTP adapter. The 80-check provider conformance
suite covers the observed failures plus absent/partial/contradictory usage,
repeated vendor call IDs, missing authority fields, truncation, overflow, 429,
500, disconnect evidence, and atomic rejection of planned artifacts across a
malformed multi-tool batch. The Ruby fixture is retained only for real
libcurl/socket integration.

The falsifiable unfamiliar-family check also ran against OpenCode Go GLM-5.2.
One isolated run ended at a raw-backed transient 500; an identical fresh
session completed the full provider/approval/write/receipt/final-answer path,
produced a 6,091-byte `konnichiwa.html`, and passed store verification. Its
intermittent null cache details are now pinned as unknown usage rather than
being inferred as free cache input.

## Final executable evidence

The complete backbone suite covers:

- 334 base, 29 JSON, 11 domain, 17 context, 37 policy, and 66 reducer checks;
- 7 SQLite, 24 store, 9 scaling, 36 platform, and 19 tool checks;
- 46 runtime, 8 cancellation, 23 HTTP-provider, 90 provider-conformance,
  23 cache/provider, and 50 architecture checks;
- 10,000 persisted entities with integrity verification and cold replay;
- source and packaged CLI workflows, launcher relocation/PATH/symlink behavior,
  exact package manifests, and stale-file rejection;
- 34 Rust client checks for strict projection/command decoding, canonical
  encoding at the service boundary, Unicode editing, display width, work-kind
  cycling, two-pane rendering, and refusal/staleness handling in the composer
  and decision keys;
- packaged TUI snapshot/store verification, Unicode workspace and symlink
  relocation, cross-process writer rejection, and steering during a live
  provider call through one session runtime.

Every one of those checks is a hand-written assertion against a fixed scenario.
`THEORY.md` sections 18.2 and 18.3 specify 35 property tests over generated
event sequences and a model-based reference machine driving randomized commands
and crashes; neither is implemented, and the suite contains no generator,
shrinker, or reference model. A check count measures how many cases someone
thought to write down. It does not measure whether the properties in 18.2 hold,
and this evidence section should not be read as if it did. The crash-window,
architecture, and provider-conformance suites are the strongest evidence here
because they inject real faults and feed real bodies through production code —
but they too test the cases their authors imagined.

`make test`, `make release-smoke`, and `git diff --check` are the release gates
recorded by this review. Exact external billing reconciliation, the
clean-machine per-target release matrix, and the falsifying test strategies of
18.2/18.3 remain outside local conformance.
