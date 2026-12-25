# Prompt projection (A3): delete the fold subsystem

Status: proposed design. Implements `ASSUMPTIONS.md` A3. Companion reading:
`CRITIQUE.md` (why), `ASSUMPTIONS.md` A1/A3 (the excavation this answers),
`THEORY.md` §7 (the fold as it exists today). This is a design, not a contract:
the interface below is a proposal to review before the deletion is executed.

---

## 1. The problem

Context is *accumulated* and then *compacted*. A lineage is walked by
`context-path` (`context.sls:379`) to build the stable node-view, and when that
chain grows, the fold subsystem summarises a protocol-closed segment into a
summary node (`activate-fold`, `context.sls:1246`). The fold exists to keep the
walked chain short.

`ASSUMPTIONS.md` A3 says this is the wrong shape. If the prompt is a
*projection* — a function of the frame and the store, computed per invocation —
there is no accumulated object to compact. There is a **selection function**,
and it is a parameter. Summarise-and-append is one such function. Retrieval is
another. Full history is another. Recency-plus-pins is another.

The fold's real error is not any of its bounds (BONE-14 through BONE-21). It is
that the prompt is treated as an object with a history rather than a view with
a query.

## 2. Current state (after the enabling refactor)

This session landed the first, non-destructive step: the bare `fold?` boolean
became a first-class **context-projection descriptor** (`make-work-projection`,
`make-fold-projection`, `projection-fold?`, `provider.sls:715–725`), and
`compile-prompt` (`provider.sls:727`) now takes a `projection` instead of a
flag. `make test-backbone` is green. That parameterises the *render* side.

The *selection* side is still hard-coded. `compile-context-spec`
(`context.sls:737`) always selects its stable segments by walking
`context-path` over the lineage. Fold is a reducer pre-pass that compacts the
lineage *before* selection runs. The selection function is therefore not yet a
parameter — that is this design's job.

## 3. Target interface

```
prompt = render(store, state, frame, selection, projection)
```

- `projection` — which dynamic suffix and system prompt to render. Already a
  first-class descriptor (work / fold).
- `selection` — the *new* parameter: how the stable node-view is chosen.

A selection is a function over the store and the frame, not a walk of a
pre-compacted object:

```
selection : (store state lineage head stimulus-artifact) -> node-path
```

It returns the stable *node path*; the node-view derivation (stimulus
splitting, segment framing) stays in `compile-context-spec`. §9 fixes the
concrete signature.

Every selection below is expressible against the store today; none requires new
host primitives.

| Selection | What it renders |
|---|---|
| `selection-full-history` | the raw lineage, uncompacted (`context-path`) |
| `selection-recent` | a recency window over the lineage (pins render separately) |
| `selection-retrieval` | a store query keyed by the current stimulus |
| `selection-summarized` | today's fold: a summary node over a protocol-closed segment |

`compile-context-spec` gains a selection argument defaulting to the current
`context-path` walk, so step 1 is byte-identical. `compile-prompt` already takes
the projection descriptor, so the two parameters are symmetric: **selection
chooses the stable view; projection chooses the dynamic render.**

## 4. Delete vs demote inventory

Three classes, grounded in the current file/line surface.

### Demote — keep, as one selection function among several

The selection mechanics stay, but stop being the *only* strategy and stop
running as a reducer pre-pass:

- `context.sls` — `select-fold-source` (1067), `validate-fold-source` (1180),
  `rebase-node` (1231), `activate-fold` (1246), `fold-covered-pin-view` (1052),
  `make-fold-limits` (929), `fold-source?` + accessors (1006–1030),
  `fold-request-source` (1034), `parse-fold-limits` (142), `parse-fold-source`
  (157), `require-fold-source` (187).

### Delete — fold as a scheduling/retry/compaction subsystem

The machinery that exists only because compaction is a *pre-pass that rewrites
the lineage*, rather than a view computed at render time:

- `runtime.sls` — `fold-obligation?` (806), `folding-lineages` (836),
  `fold-held?` (853), `route-fold-trigger` (1207), `pending-fold-pressure`
  (1256), `fold-source-key` (1330), `fold-configuration-generation` (1338),
  `latest-fold-attempt` (1353), `next-fold-attempt` (1374), `active-fold?`
  (1391), `discover-fold-schedule-source` (1399), `current-fold-retry-at`
  (1445), `schedule-fold!` (1456), `latest-fold-generations` (1664),
  `actionable-fold-retries` (1682), `fold-blocker` (1705),
  `fold-source-blocker` (1756).
- `reducer.sls` — `request-fold` (4699), `retry-fold` (4727),
  `close-fold-candidate` (4768), `apply-fold-activation` (4788),
  `validate-fold-candidate` (4832), `create-fold-request-transition` (4640),
  `apply-fold-provider` (2121), `fold-provider-owner` (2114), `cancel-fold`
  (5833).
- `context.sls` — the fold *retry* machine: `make-fold-retry-spec` (98),
  `decode-fold-retry` (192), `fold-retry-spec->datum` (213), and the fold
  *policy config* `context-policy-fold-trigger` (278), `context-policy-fold-limits`
  (287).
- `provider.sls` — `fold-tool` (429), `fold-protocol-prompt` (465),
  `provider-fold-data` (674). The fold projection descriptor stays only while
  `selection-summarized` does.

## 5. What must be preserved

These are load-bearing and independent of whether compaction is a pre-pass or a
view. None is a reason to keep the pre-pass shape.

- **Physical prefix identity.** The physical prefix key (`make-physical-prefix-key`,
  `context.sls:880`) must incorporate the *selection identity*, or two
  selections collide on the same cache key. This is the one genuinely new
  obligation the parameter introduces, and it is the correctness-critical one.
- **Protocol closure.** Active approvals, questions, and effects live in the
  relevant-protocol projection (`relevant-protocol-view`) and are selected into
  fresh exact views. They never sit inside a summarised segment. A selection
  that drops them is wrong by construction.
- **Raw provenance.** Raw history is retained; a summary is a derived index, not
  a destructive replacement. `selection-summarized` reads the summary node but
  the source nodes remain addressable.
- **Byte-exact stable/dynamic split.** Prefix caching depends on the stable
  prefix being byte-identical across turns of one route. The selection must be
  deterministic given (store, frame, route), exactly as `context-path` is today.

## 6. Test migration

- `architecture-tests.ss` carries 292 fold references and is the bulk of the
  work. Its fold scenarios (selection, activation, retry, gigafold, the
  BONE-16-shape in-request scenarios) become *selection-function* scenarios:
  each selector renders the correct node-view from the same store, and the
  prompt stays within capacity.
- New coverage, the highest-value item in the backlog (`TODO.md` §3a item 2):
  an offline replication of the `auto14` shape — a long, awkward history that
  accumulates against a scripted provider — proving a bounded selection keeps
  the prompt within capacity where the fold arithmetic could not.
- `context-tests.ss` (48), `provider-cache-tests.ss` (21), `policy-tests.ss` (7)
  fold cases move to the corresponding selection-function coverage.
- `reducer-tests.ss`/`runtime-tests.ss`/`cancellation-tests.ss` fold cases are
  deleted with their machinery.

## 7. Migration order (each step green)

1. Add a `selection` argument to `compile-context-spec`, defaulting to the
   current `context-path` walk. Byte-identical; all suites green. **Done.**
   (`compile-context-spec` now takes an optional `. maybe-selection` rest
   argument defaulting to `context-path`; all call sites unchanged.)
2. Add `selection-full-history`, `selection-recent`, `selection-retrieval`
   as store-side selectors, unused in production, tested in isolation. **Done.**
   (New `(nom retrieve)` lexical embedder; the three selectors live in
   `context.sls`; covered by `retrieve-tests.ss`.)
3. Add a route configuration field naming the selection; default
   `selection-summarized` (today's fold). Immutable generation, same as the
   existing route fields. **Done.** (`make-route` gains an optional
   `selection` field validated against `known-selections`; `route-selection`
   accessor exported; `compile-context-spec` resolves the default selector
   from the route field. §8.1 decided: selection identity does not enter the
   physical prefix key. Backfill on decode: pre-step route datums decode with
   the default. Reviewed; blocking issues fixed.)
4. Prove `selection-full-history` plus a bounded window meets capacity for the
   `auto14` shape — the offline scenario from §6. **Done.** (`capacity-tests.ss`
   replicates the BONE-19 shape — many ~1.8 KB nodes, fold byte bounds under
   half — and proves `selection-full-history` exhausts the usable window
   (93,721 > 57,344 at 40 nodes, doubling to 186,201 at 80) while
   `selection-recent` stays byte-for-byte bounded (38,243 at both 40 and 80).)
5. Delete the fold scheduling/retry/activation machinery; fold becomes a
   selection that renders an existing summary node, and summary *generation*
   becomes a non-prompt effect (a one-shot provider call), not a compaction
   pre-pass.

   **(a) — `selection-summarized` becomes a real selection. Done**, and the
   description above needed correcting to do it. "Renders an existing summary
   node" — read as *the newest* summary node plus the tail after it — drops
   every older summary in the path. That is not a corner case:
   `select-fold-source`'s `gigafold?` fires on `(>= (length summaries) 2)`, so
   stacked summary layers are an expected shape, and what the naive rule
   discards is the compacted history of everything before them, which is *not*
   recoverable because the raw nodes those summaries stood for were already
   replaced. Followed literally this increment would have been a silent
   history-loss regression billed as byte-identical.

   The rule increment (a) landed was **drop every non-summary node that
   precedes the newest summary node; keep everything else** — byte-identical
   today, and wrong the moment the pre-pass is deleted. See (b).

   **(b) — `selection-summarized` reads coverage, not position. Done.** The
   position rule above is correct only while `activate-fold` *rebases*: it
   parents the summary at the source anchor and re-parents the post-source
   tail onto it, so a covered node is off the path and every summary leads.
   Position is a proxy for coverage and the rebase is what keeps the proxy
   true. Step 5 replaces the pre-pass with a one-shot summary effect that
   appends its summary at the head and rebases nothing — and then a summary
   generated over nodes 1–5, landing after nodes 6–8 that arrived while it
   generated, drops 1–8 under the position rule, discarding three nodes it
   never read. Unrecoverable, because no summary ever stood for them: the same
   class of silent context loss (a) was corrected to avoid, arriving with the
   deletion rather than with the definition.

   The rule that survives: **drop a node when some summary node in the path
   names it in its `provenance`; keep everything else.** A summary already
   records what it was made from — `activate-fold` passes `fold-source-nodes`
   as the provenance — so coverage is a fact the node carries. Byte-identical
   today for the same reason the position rule was, and for a reason that is
   now asserted rather than assumed: the rebase has already taken every
   covered node off the path, so nothing matches.

   `context-tests` asserts byte-identity on both fold-produced shapes (the
   three-layer stacked `state5`, and `tail-activated-state`, which
   `activate-fold` really produced and which mixes a summary with a raw tail),
   the leading-summary-block invariant the rebase maintains, and the
   divergence on the append-at-head shape — where the covered nodes are
   dropped, the uncovered node behind the summary is kept, and the position
   rule is shown dropping it.

   **(c) — activation appends instead of rebasing. Done.** `activate-fold`
   parented the summary at the source anchor and re-created every node
   appended since on top of it. Two costs came with that and neither was
   incidental: a rebase has to be validated against a lineage that has stopped
   moving, which is why BONE-16 holds the lineage still for the duration of a
   provider round trip; and a rebase copies, so folding an active lineage
   duplicated its whole tail. An append creates one node and cannot go stale —
   whatever arrives while the summary generates is simply not covered by it and
   stays in the view, which is exactly what (b) taught the selection to read.

   What the append breaks, and what (c) had to repair, is the identity
   *stored path = rendered view*. Under the rebase a covered node left the
   path, so any measurement could walk either one. Three sites were walking the
   store: `fold-blocker` (a pressure figure no fold could relieve),
   `discover-fold-schedule-source` (a freshly folded lineage read as over
   pressure and folded again), and `context-path-bytes` in the reducer (tool
   turns refused `context-exhausted` over history the prompt no longer
   carried). All three now measure the view.

   What the append needs that the rebase did not: the head it lands on must be
   protocol-closed, or the summary comes between an assistant message and the
   tool results it is waiting for. `select-fold-source` refuses to select while
   the head is open — a refusal that costs nothing, against paying for a
   summary and finding nowhere to put it — and the leftover race is classed
   `superseded` at activation, so it is retried when the head closes rather
   than never. `rebase-bound-exceeded` is gone with the rebase it bounded; a
   live audit refused every in-request fold that way and raising the bound
   six-fold changed nothing, because a bound on a tail that grows while the
   summary is written moves the race rather than settling it. What actually
   bounds the tail is that it stays uncovered, counts toward pressure, and the
   next fold takes it.

   One consequence had to be repaired in the same step. The room check
   (`context-path-bytes`, which decides whether a tool result still fits)
   named `selection-summarized` outright. A route rendering more than that —
   `selection-full-history` renders the covered nodes too — was then told it
   had room it did not have, and kept running tools on a figure describing a
   different route's prompt. It resolves the route's own selector now. The
   trigger never had the problem: `pending-fold-pressure` sizes the request
   through `provider-context-size`, which compiles it with the route's own
   selection. See `research/REVIEW_FINDINGS.md`.

   The remaining increments renumber: **(d)** the BONE-16 stop-the-world hold;
   **(e)** build the one-shot summary effect; **(f)** delete the runtime
   scheduling/retry machinery and the reducer fold transitions; **(g)** the
   provider, context, and dead-code sweeps.

   **(e) needs restating before it is built.** "Summary generation becomes a
   one-shot provider call rather than a compaction pre-pass" describes what the
   request already is. `create-fold-request-transition` compiles the fold's
   prompt at the source *anchor*, which is `#f` on an unstacked lineage, so the
   stable view is empty and the request is the fold instruction plus the source
   nodes and the covered pins — a summarisation call over a fixed set of nodes,
   not a projection of the working prompt. `seen` dedupes artifact text across
   the two renderings, so nothing is sent twice either.

   What is actually left of the pre-pass is *entity weight*, not prompt shape:
   a 22-field `fold-request` with seven states, retry classification
   (`transient`/`deterministic`/`superseded`/`manual-requested`/`exhausted`),
   configuration generations, manual retry, cancellation and blocker reporting.
   So (e) is the question "what of that survives once a summary is a call you
   can simply make again", and the one part that must survive is the
   `deterministic` class: `candidate-not-reductive` and `source-digest` repeat
   exactly on a retry, and without a class that refuses to retry them a
   rescheduled summary is bought over and over. Everything else the scheduler
   can re-derive from pressure on the next step.

   **(e) — audited; the last sentence above was too strong. Done.** The
   field-by-field audit found the retry machinery almost entirely
   load-bearing, and each survivor for a reason pressure cannot re-derive:

   - `retry-class transient` + `retry-after-ms` — *pacing*. Pressure names
     what to fold, not when to ask again; without the pace, every drive step
     past a down endpoint buys another transport round (which itself retries
     three times), a hot spin priced in provider calls.
   - `retry-class deterministic` — the one the restatement already defended.
   - `manual-requested` + `manual-generation` + the `retry-fold` command — the
     operator's escape from a deterministic refusal. A provider call is
     stochastic, so "buy the identical call again" is a real decision distinct
     from "revise the configuration", and the blocker advertises the command
     precisely when a session is wedged over its allowance. Removing it
     narrows what an operator can decide; the razor keeps the weaker system
     that decides less on its own.
   - `configuration-generation` + `source-key` + `attempt` — the identity that
     makes `deterministic` an answer about *this* configuration rather than a
     permanent verdict: a route revision starts a fresh attempt series.
   - `anchor` — vestigial in `path-segment-exact?` but load-bearing in the
     fold *prompt* (it is where the summarisation call's stable view is cut)
     and in the `source-key` hash.

   What was actually dead after (c)/(d): `compiler` (written from
   `context-compiler-version`, read by nothing) and `requested-at-ms`
   (a clock reading carried runtime → wire → entity and never consulted;
   pacing runs on `retry-after-ms`, set where a failure is classified). Both
   fields are gone, along with the wire slot (`fold-retry` datum version 2)
   and the spec accessor. The genuine weight reduction — the seven states,
   the scheduler, the blocker reporting — is (f)'s deletion, as planned; (e)'s
   finding is that none of it can honestly go *before* the fold stops being a
   scheduled subsystem.

   **(f)/(g) — cancelled as deletion inventories; what survives is a sweep.
   Done.** The audit above is the reason, applied to the plan itself. The
   inventories were written when "delete the fold" meant removing a compaction
   pre-pass with stop-the-world coupling, rebase staleness, and a duplicated
   tail. Increments (a)–(d) removed all three *by redesign*: coverage instead
   of position, an append instead of a rebase, a landing hold instead of a
   session hold, and folding only where a summary relieves the route. What
   remains under those names is the weakest scheduled-summary design this
   project has found — a durable, paced, operator-visible asynchronous call,
   which is nom's own answer (A2, `SYNTHESIS.md` §5) to running such a call as
   an in-process closure. Every item on the step-6 inventory (`fold-tool`,
   `fold-protocol-prompt`, `provider-fold-data`, `make-fold-projection`) has a
   live caller in that design, and deleting the request entity would move its
   fields into the provider attempt rather than remove them.

   The sweep that was honestly left: `rebase-bytes` renamed to
   `tail-reserve-bytes` (the admission arithmetic was always its real job),
   the dead `compiler`/`requested-at-ms` chain deleted in (e), and the
   `rebase-bound-exceeded` class already gone with the rebase in (c). The
   "demote `selection-summarized`" half of step 5 was likewise reached by
   another road: it *is* a real selection now — it drops covered nodes and is
   the only selection folding serves.

   **(d) — the stop-the-world hold, halved and re-aimed. Done.** BONE-16 held
   the two steps that extend a folding lineage: tool dispatches and non-fold
   turns. The dispatch half existed only because a rebase had to be validated
   against a lineage that had stopped moving, and it is gone — a result landing
   behind an appended summary is simply not covered by it, so tools run
   throughout a fold.

   The turn half stays, and the reason it stays is not the one BONE-16 was
   filed under. A cell over its context allowance is refused `context-exhausted`
   on every turn until the summary lands, and spends one of its four
   corrections each time; a live cell burned all four and failed with its own
   rescue still in flight. That is a fact about corrections, not about rebasing,
   and the append does not touch it. It is coarser than the fact it protects —
   a lineage past the trigger but under its allowance waits for nothing — and
   the precise rule ("hold a turn `context-exhaustion` would refuse") belongs
   with the summary effect, where the relief stops being a fold at all.

   In its place, a hold aimed at the fold rather than at the session. An append
   needs a protocol-closed head to land on, and a summary is a round trip, so
   the head that was closed when the source was chosen is routinely open when
   the candidate arrives. The activation waits for a head instead of being
   refused, superseding the fold and buying the identical summary a second
   time. `architecture-tests` pins the difference: without the hold the
   allowance-driven scenario supersedes one fold `head-not-protocol-closed`
   every run.

   Note also that `summary-capacity` was at first kept required for *both*
   `selection-summarized` and `selection-full-history` after the split, on the
   worst-case argument (a lineage with no summary node gives the former
   nothing to drop). The review pass that followed reversed that for
   `selection-full-history`: after the append a fold makes its render strictly
   *larger*, so the declaration promised a bound nothing could discharge, and
   the scheduler was buying summaries that relieved nothing. The requirement
   now means "this selection is bounded by the summaries it renders",
   `selection-full-history` does not declare it, `pending-fold-pressure` folds
   only for selections that do, and a full-history route is stopped by the
   route-aware room check instead — refused `context-exhausted` against the
   bytes it actually renders.
6. Delete `fold-tool`, `fold-protocol-prompt`, `provider-fold-data`; delete the
   fold projection descriptor.

## 8. Open questions

1. **Does selection identity enter the physical prefix key?** **No.** The
   physical prefix key already ends in `(sha256-hex serialized-prefix-bytes)` —
   a hash of the serialised stable prefix. Different selections render
   different stable node-views, hence different bytes, hence different keys.
   The degenerate case (two selections rendering byte-identical stable
   prefixes) is safe, because identical content is correctly reusable. Adding
   selection identity to the key would fragment the cache without preventing
   any real collision. The obligation this imposes is the one §5 already
   states: each selection must be deterministic given `(store, frame, route)`.
2. **What is the exact `node-view` type a selection returns?** Today it is a
   list of `(context-segment …)` records. A retrieval selection may want
   non-segment artifacts (documents, diffs); that widens the type.
3. **Is summary generation a selection or a separate effect?** A3's answer: it
   is a separate non-prompt effect whose result a selection may render. That
   removes the "fold as asynchronous continuation" coupling (`TODO.md` BONE-16's
   stop-the-world hold) at the root.
4. **Route config field.** **Decided.** `make-route` gains an optional
   `selection` field of type symbol, one of `known-selections`
   (`selection-full-history`, `selection-recent`, `selection-retrieval`,
   `selection-summarized`), defaulting to `selection-summarized` — an
   immutable-generation field like `version`/`split-policy`, so changing it is
   a new route revision that flows through the existing
   configuration-generation machinery. Until step 5 deletes the fold pre-pass,
   `selection-summarized` renders byte-identically to `selection-full-history`
   (the reducer has already compacted the lineage before selection runs, so
   every summary node leads the path and the rule has nothing to drop), so the
   default is behaviour-preserving. As of step 5(a) it is a distinct procedure
   rather than an alias, and the equality is asserted in `context-tests`
   instead of being a property of the dispatch table.

## 9. Retrieval design (decided)

Resolves §8.2–§8.3 for step 2; §8.1 (prefix-key identity) and §8.4 (route
config field) stay open for step 3.

### Selection signature

Concretised as `(store state lineage head stimulus-artifact) -> node-path`.
`store` is needed to read candidate text; `stimulus-artifact` is the query.
`compile-context-spec` gains a `store` parameter — both call sites
(`compile-provider-material`, `provider-context-size`) already hold one. The
default selection is a wrapper over `context-path` that ignores the two added
arguments, keeping the default byte-identical.

### Embedder

A deterministic lexical embedder in a new `(nom retrieve)` module uses
lowercase word unigrams, word bigrams, and character trigrams,
feature-hashed into 256 buckets through a stable `sha256-hex`-derived bucket,
TF-weighted, L2-normalised. Similarity is the dot product of two normalised
vectors. Deterministic and dependency-free — what nom's replay and offline-test
requirements demand. Learned embeddings are rejected: they add a model
dependency and break determinism.

### The three selectors

- `selection-full-history` — `context-path` unchanged (the uncompacted lineage).
- `selection-recent` — the last N nodes of the lineage. Pins are not
  re-selected: they render in the pin-view (`list-ref context-spec 5`) on every
  selection, so "recent" bounds node recency only.
- `selection-retrieval` — embeds the stimulus, embeds each lineage node's text,
  returns the top-K by cosine similarity; falls back to `selection-recent` when
  there is no stimulus.

N and K are named constants for now (unused in production). Their derivation —
from the route window and byte budget — belongs to step 3, the route
configuration field, the same way `route-segment-limit` is solved from the fold
split window rather than chosen.
