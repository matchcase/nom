# SUMMARY — challenge, critique, and the A3 deletion

**Complete history of the nom agent harness work through the A3 pass (steps
1–4) and the primary-source pass that followed it (Part V), and the plan for
what comes next.** This is not a handover doc; it is a
full account: the project's foundations, the BONE series that motivated the
work, the architecture arc, the external critique and its review-testing, the
prototype comparison, the design decisions, everything executed so far with its
commit history, and every item planned from now on. A cold reader should be
able to understand why nom exists, what it believes, why the fold subsystem is
being deleted, and exactly where the work stands.

Companion documents (read them for depth): [`CRITIQUE.md`](CRITIQUE.md) (the
review-tested thesis), [`backbone/PROMPT_PROJECTION.md`](backbone/PROMPT_PROJECTION.md)
(the A3 design and step-by-step plan), `AGENT.md`, `ARCHITECTURE.md`,
`ASSUMPTIONS.md`, `THEORY.md`, `TODO.md`, `ISSUES.md`, `CONTRACT.md`.

---

# Part I. Context for a cold reader

## 1. What nom is

nom is an agent harness — a program that runs a language model as an agent with
guarantees rather than as a chat loop. Its load-bearing commitments:

- **A Scheme backbone** (`scheme/nom/*.sls`): the core is `base`, `artifact`,
  `domain` (entities, state, reducers), `context` (prompt compilation, protocol
  projection, pins, fold), `policy` (routes, budgets, tool validation,
  verification), `store` (SQLite-backed durable entity store), `reducer`
  (command/event log, replays), `provider` (provider adapters, request
  serialization, prefix cache), `runtime`, `client`. A Rust/TUI client exists
  (`src/*.rs`, Ratatui) but is **out of scope for the core thesis** — it is a
  replaceable projection of the headless API and should stay decoupled.
- **Event-sourced, replayable, durable execution.** Every command is a batch of
  transitions; every state is derived from an event log in a SQLite store;
  replay is byte-deterministic; a single-writer lease guards the store.
- **Typed tool authority.** Tools are proposed by the model, validated against
  typed schemas before execution, executed under a principal, and every effect
  is receipted and reconciled (optimistic-concurrency authority), so a tool can
  be revoked, compensated, or isolated after the fact.
- **Durable one-shot continuations (CPS).** A provider attempt is a captured
  continuation that is applied exactly once; in-doubt requests are reconciled
  by re-deriving the attempt under the same id (idempotency).
- **Prompt compilation with a stable/dynamic split and a physical prefix
  cache.** The stable prefix is byte-identical across turns of a route and
  cached; the dynamic suffix carries the stimulus.
- **Context compaction via "fold."** When a lineage grows past capacity, the
  history is summarized: a one-node summary of a protocol-closed segment is
  spliced into the lineage (a reducer pre-pass with scheduling, retry,
  activation, and gigafolding). **This subsystem is the subject of the A3
  deletion — the core of this document.**
- **Theory.** nom is designed against Bennett, "The Weakest Model of an Agent"
  (arXiv:2301.12987): an agent should be the *weakest* hypothesis that models
  the observed task, conditioned on *admissibility*; and the Apperception
  Engine lesson — weakness is bought with a *strong vocabulary*, not by
  refusing to choose one.

## 2. The intellectual framework (the paper, stated precisely)

Bennett's result is narrow and conditional:

- Generalisation is inference over a **lattice of declarative statements** over
  a fixed vocabulary `𝔳`. A statement `l` has an **extension**
  `Z_l = {b : l ⊆ b}`; **weakness** is the extension cardinality `|Z_l|` (how
  many decisions the statement permits); **description length** is `|l|`.
- A task is `⟨S, D, M⟩`; induction picks `h ∈ argmax_{m ∈ M_α} q(m)`; the
  generalisation condition is `h ∈ M_ω`.
- Proposition 1: weakness is **sufficient** for generalisation (probability of
  generalising is monotone in `|Z_h|`). Proposition 2: it is **necessary**.
- The whole result is conditioned on **Definition 4: a uniform distribution
  over tasks** — repeated as a qualifier in the abstract and §6.
- The razor: *"Explanations should be no more specific than necessary."*
- The Apperception Engine remark is the subtle half: the engine generalises
  **because of its vocabulary** — a tailored `𝔳` that makes only
  universally-quantified (hence weak) formulae expressible. Weakness there is
  *achieved through a strong choice of vocabulary*.

`ARCHITECTURE.md` imports the first half (weakness maximised subject to
modelling the observed task); the second half — weakness paid for with a strong
vocabulary — is the half that matters for a harness.

## 3. The task and its ground rules

1. **Challenge the core beliefs of the harness**, using arXiv:2301.12987 as
   the mental framework.
2. **Compare nom to more recent, powerful harnesses** ("prime" —
   `PrimeIntellect-ai/prime` — GPU compute / remote sandboxes / RL evals, not a
   coding harness; the real comparators are Claude Code, Codex CLI, Cline,
   Goose, opencode), and identify what would make nom stronger.
3. **Review-test the critique and thesis with a review subagent before doing
   work** (the user's explicit gate).
4. **Ignore the UI entirely** — the TUI/Rust client is decoupled from the core
   thesis; nom should be harnessed via whatever form serves its purpose.
5. **Document everything**, and **commit frequently** after working on files.
6. **Study an OCaml and Python agent prototype** for ideas.

The working belief: nom is theoretically strong and potentially the strongest
harness in its class. The critique found this *largely* true, with the
strongest honest objection being the fold subsystem itself (see BONE series).

---

# Part II. Complete history

## 4. The foundations (commits 1–12)

The repo holds **137 commits** total. The first twelve establish the frame:

```
d2ac98b  docs: define nom runtime theory
9ded4c4  docs: repair runtime soundness contract
7294338  docs: record theory review findings
ae31311  docs: resolve theory review findings
bb6539b  feat: implement stage 0 backbone spike
1f05367  feat: implement complete Scheme backbone
de2f17a  fix: drive must not close the runtime under a live adapter
28ee35e  feat: accept parallel tool calls, drained sequentially
2f6eda6  fix: harden live provider continuations
576b20f  docs: visitor feedback on the interior/boundary rigor asymmetry
0fcad60  feat: define provider conformance boundary
710cae3  test: record live GLM provider behavior
```

Theory first, then stage-0/1 backbone, then provider conformance — the
"diagnosis culture" of the project was already present: every claim is
recorded against a contract, every contract against a test, every test against
a live re-run.

## 5. The BONE series: what the live audits found (before the architecture arc)

The project runs live audits (`auto8`…`auto14`) against cheap models to find
defects. The pattern that matters: **each re-run launched to confirm the last
fix instead found the next defect in the same machinery** — the fold subsystem.
This is the empirical evidence for the A3 thesis, and it drove everything after
it.

| run | drive | outcome |
|---|---|---|
| `auto8` | 27 steps | `(context-exhausted 147383 122176)`, no fold possible |
| `auto9` | — | two folds fired, both refused (reductiveness bug) |
| `auto10` | 3 turns | three folds requested, **two activated**, one correctly declined; $0.076; store verified at 327 events |
| `auto11` | halted | `driver-error` on a refused fold — **BONE-15** |
| `auto12` | 31 steps, clean | `(context-exhausted 149418 122176)`, one fold superseded — **BONE-16** |
| `auto13` | 28 steps, clean | `(context-exhausted 177488 122176)` ×4, **no fold requested at all** — **BONE-18** |
| `auto14` | 83 steps, clean | both byte bounds under half, every fold refused on **node** counts — **BONE-19**; $1.06 vs `auto13`'s $0.33 |

The defects, in brief (from `TODO.md`; BONE-17, BONE-19 and BONE-20 were each
reproducible by reverting their fix while all 18 suites stayed green — the
suite did not catch them; BONE-16 shipped with its scenarios, BONE-21 with
coverage):

- **BONE-15**: a refused fold produced a `driver-error` that halted the drive;
  a skip keeps the drive alive.
- **BONE-16**: the fold's summary takes a provider round trip and the request
  kept appending tool results, so the rebase bound was blown before the
  summary landed. Fix: a lineage stops growing while its own fold generates
  (`select-ready` holds back tool dispatch and new turns) — contradicting a
  deliberate "not a stop-the-world phase" comment, which was kept and qualified.
- **BONE-17**: `schedule-fold!` submitted under a driver-id stable while the
  payload carried a moving causal frontier, so a refused fold re-derived the
  same source under a bound id forever — `idempotency-conflict` every step,
  invisible. The id now covers the source digest and the clock. **Still has no
  regression test.**
- **BONE-18**: no fold was requested at all — every attempt refused
  `fold-source-stale (invalid rebase-bound-exceeded)` on its first try. The
  split arithmetic: a legal split exists only when
  `source + rebase ≥ ceiling + 2 × turn`; the shipped route needed 269,632 and
  had 192,000, so it was never foldable in general. `route-segment-limit` was
  re-solved from the split-window inequality, and `validate-provider-capacity!`
  now refuses a route that cannot meet it.
- **BONE-19**: the byte repair held (source 67,394/150,000, tail
  93,280/152,400) and the fold was *still* refused — on a 41-node tail against
  a node bound of 16. Node counts cannot be solved by resizing (nothing bounds
  how many nodes a turn emits) — **the node counts are deleted, not resized**.
- **BONE-20**: `max-covered-pins` — past 128 pins, folding is off for the life
  of the session; deleted because the bytes are already refused at `nom pin`.
- **BONE-21**: the source bound required one *segment* when it must reach one
  whole *turn* — a band of routes admit every node and still stop short of the
  first split point; fixed so the source must reach the first node.

The recurring finding: **the fold machinery is where the defects live, six of
six in one week (BONE-16…21)**, and the test suite cannot catch them because
the fold scenarios use synchronous callback adapters that cannot exhibit the
timing shapes. The only instrument that found the later ones was *reading the
arithmetic* rather than running — two of the last three findings cost nothing.

Still owed: a live re-run (`auto15`) of BONE-19..21; three consecutive re-runs
have refuted their own fix-launch, so there is no end-to-end proof a real
session folds and finishes.

## 6. The architecture arc (commits 13–15): the theory catches up

- **`31836f9` docs: the target architecture, as first drafted and before
  review.** The first full architecture write-up.
- **`17362f2` docs: the weakest model of an agent, as the constraint on the
  architecture.** The review of the draft found the design criterion
  degenerate: it took Bennett's maxim and dropped the constraint it is
  *maximised subject to* — unconstrained weakness selects the empty hypothesis
  (a bare evaluator and a disk). This is the missing constraint, stated
  intensionally: not a list of workloads, but the properties any admissible
  agent must have.
- **`f149f62` docs: rewrite the architecture against the model of an agent.**
  The draft had four fatal defects and ten serious ones; this replaced it
  rather than patched it. The repairs, in the order they mattered:
  1. The criterion became **admissibility-then-weakness** (AGENT.md supplies
     admissibility; a new section maps each of its six required properties to
     the mechanism that carries it).
  2. **"Free = weakest" was an equivocation** — free is initiality, not
     extension cardinality; downgraded to the claim actually needed.
  3. **Multi-shot resumption moved from "undecided" into the core** — it
     constrains the expression language, the store, and the handler stack.
  4. The choose-with-four-handlers example was replaced by **forking at the
     oracle call** (the handler introduces the choice point; the program needs
     no branching vocabulary).
  5. The **host boundary is now named**: three primitives, closed; channels,
     open — what keeps handlers serializable.
  6. An **authority model**: interpreting an effect requires a capability and
     delegation is downward, so a program cannot approve itself.
  7. **Handler state under resumption**: captured bindings branch-local, the
     store global — both disciplines expressible.
  8. **Defunctionalization** argued as a trade (the interpreter is a
     defunctionalized machine; enumeration moved to the metalevel).
  9. **CAS demoted** from the definition of a world effect to one discipline
     among three; git isolation qualified.
  10. Acceptance test 2 deleted as analytically true; test 5 restated
      structurally.
  11. **Deleted the fold-as-rewriter row, which contradicted
      prompt-as-projection.**
  12. **Small distinguished from weak** (a core without concurrency is smaller
      and expresses less).

Item 11 is the seed of everything this session executed: the architecture's
own document already says the fold's role belongs to the projection.

## 7. The enabling refactor (commit 16): the projection seam

**`eb2f656` Refactor provider prompt compilation onto a context-projection
descriptor.** The bare `fold?` boolean in `compile-prompt` became a first-class
`(context-projection ...)` descriptor (`make-work-projection` /
`make-fold-projection` / `projection-fold?`), threaded through `compile-prompt`
and its three call sites. Byte-identical; all suites green. This is the first,
non-destructive step of `ASSUMPTIONS.md` A3 (prompt as projection) — the seam
the rest of the work widens.

## 8. The critique (commit 17): challenge, review-test, verdicts

**`7be3203` Add reviewed critique and A3 prompt-projection design docs.**

Seven aggressive claims about nom's core beliefs were put to an adversarial
review subagent with file citations. The verdicts (full write-up in
`CRITIQUE.md` §2–§5):

| # | Claim | Verdict |
|---|-------|---------|
| 1 | The paper does not license nom's criterion; "weak" was re-meant as "general/minimal" | **Refuted** — `ARCHITECTURE.md:38–43` and `:189–197` already retract the cardinality equivocation; the critique attacked a position the cited file had already retracted |
| 2 | Dropping the uniform prior decides against nom | **Weakened** — defeats only "proven", not "heuristic"; nom's floor is admissibility, not usefulness |
| 3 | Admissibility does little work; real content is strong commitments | **Weakened** — the six AGENT.md properties carry Forces clauses and an expressibility-vs-simulation distinction |
| 4 | Multi-shot resumption is specified, not shipped | **Supported**, with a correction: one-shot durable CPS *is* shipped and load-bearing; the gap is multi-shot |
| 5 | By its own razor, nom is failing (A0–A9, the BONE cluster in the fold) | **Supported** — six of six defects that week lived in fold machinery |
| 6 | prime is not a harness; nobody has continuations; nom wins safety/ops, not capability | **Supported** |
| 7 | What survives: typed tool authority, durable execution, no giga-agent, diagnosis culture | **Supported** |

**The corrected thesis** (CRITIQUE.md §5): nom has the right safety thesis and
a largely correct architecture; the critique's aggression was a strawman in
exactly the places nom's own documents already held the corrected position.
The work is execution, not discovery. The four-item plan fell out of the
critique: **(1) execute A3 — prompt as projection, delete the fold subsystem**
(the only genuine deletion; the root of the BONE cluster; do it first);
(2) close the sandbox gap; (3) choose a strong vocabulary; (4) benchmark
capability axes.

## 9. Lessons from a research prototype

The prototype combines **typed tool calls** (a refinement-typed IR with
Enum/Range/Length/Pattern/Brand/Taint — typechecked *before* any tool runs,
with type errors fed back to the model to repair) and **revisable memory** (an ATMS +
event-calculus substrate: every belief carries *why it is held*, persists
across process death, and is *retractable on contradiction* — "newer wins",
receipted). Three inspirations for nom (CRITIQUE.md §6):

1. **Static refinement types on tool proposals** — the Apperception lesson
   applied to tools: a strong vocabulary (a type system over tool arguments)
   is what makes weakness safe. nom validates at runtime after the fact.
2. **Justified, revisable memory** — append-only history can supersede but not
   revise; a revisable belief layer is the missing mechanism for the
   "no giga-agent / shared inspectable state" goal (THEORY.md §1.2). nom's
   A4/A5/A7/A8 assumptions are all consequences of append-only single-lineage
   memory.
3. **Procedural memory / skill reuse** — a successful typed program promoted
   to a skill runs with *zero LLM calls*, gated by re-validating its
   justification frontier. nom's prefix caching is byte-level prompt reuse, not
   semantic outcome reuse — the direct answer to `TODO.md §1e` ($0.21 for a
   wc-clone: the cheapest token is the one never spent).

None was scheduled this session; all are recorded future direction.

## 10. The A3 design (commit 17, in `backbone/PROMPT_PROJECTION.md`)

`ASSUMPTIONS.md` A3 and the BONE cluster say, in essence: the fold subsystem
exists only to reconcile nom to a wire format that a pure projection would
never need. **The thesis: the prompt is a projection `f(frame, store)`, not an
accumulated object.** `compile-prompt` is already a function of
`(store state context-spec route projection provider)`; the change is to make
the *selection function* a parameter, so fold becomes one selection function
among several and is then deleted.

The design doc fixes these decisions (all made this session, recorded in §8 of
the doc):

- **Selection signature** (decided): `(store state lineage head
  stimulus-artifact) -> node-path`, deterministic given `(store, frame, route)`.
- **§8.1 — Does selection identity enter the physical prefix key?** **No.**
  The physical prefix key already ends in `(sha256-hex
  serialized-prefix-bytes)` — a hash of the serialised stable prefix. Different
  selections render different stable node-views, hence different bytes, hence
  different keys. The degenerate case (two selections rendering byte-identical
  stable prefixes) is safe because identical content is correctly reusable.
  Adding selection identity would only fragment the cache.
- **§8.4 — Route config field.** `make-route` gains an optional `selection`
  field: a symbol from `known-selections` (`selection-full-history`,
  `selection-recent`, `selection-retrieval`, `selection-summarized`), default
  `selection-summarized`, an immutable-generation field like
  `version`/`split-policy`. Until step 5 deletes the fold pre-pass,
  `selection-summarized` is byte-identical to `selection-full-history` (the
  reducer has already compacted the lineage before selection runs), so the
  default is behaviour-preserving.
- **Embedder choice**: deterministic **lexical** embedding (word uni/bigrams
  + char trigrams, sha256 feature-hashed into 256 buckets, TF-weighted) over
  learned embeddings — replay and offline tests demand determinism.
- **What must be preserved**: physical prefix identity, protocol closure
  (active approvals/questions/effects live in `relevant-protocol-view`, never
  inside a summarised segment), raw provenance (summary is a derived index,
  not a destructive replacement), and the byte-exact stable/dynamic split.
- **The deletion inventory** (approximate grep counts — the precise per-file
  list is in `PROMPT_PROJECTION.md` §4): `runtime.sls` (170 refs:
  `latest-fold-attempt`, `next-fold-attempt`, `active-fold?`,
  `discover-fold-schedule-source`, `current-fold-retry-at`, `schedule-fold!`,
  `latest-fold-generations`, `actionable-fold-retries`, `fold-blocker`,
  `fold-source-blocker`), `reducer.sls` (156: `request-fold`, `retry-fold`,
  `close-fold-candidate`, `apply-fold-activation`, `validate-fold-candidate`,
  `create-fold-request-transition`, `apply-fold-provider`,
  `fold-provider-owner`, `cancel-fold`), `context.sls` (219: the fold retry
  machine `make-fold-retry-spec`, `decode-fold-retry`, `fold-retry-spec->datum`,
  the fold policy config `context-policy-fold-trigger`,
  `context-policy-fold-limits`, and the summarised-path recursion `gigafold?`),
  `provider.sls` (83: `fold-tool`, `fold-protocol-prompt`,
  `provider-fold-data` — the fold projection descriptor stays only while
  `selection-summarized` does), `policy.sls` (17), `domain.sls` (7).

## 11. Execution: A3 steps 1–4 (commits 18–27)

Each step landed green and committed; details in §13 (file inventory).

- **Step 1 — the selection seam (`26f31a2`, `a392036`).** `compile-context-spec`
  gained an optional `. maybe-selection` rest argument defaulting to the
  current `context-path` walk. Byte-identical; call sites unchanged; seam test
  added to `context-tests.ss`.
- **Design commit (`63023b4`)** — the retrieval design decided in
  `PROMPT_PROJECTION.md` (lexical embedder, §8.1, §8.4 above).
- **Step 2 — three selectors + a lexical embedder (`55bab32`).** New library
  `scheme/nom/retrieve.sls` (`embed-text`, `cosine-similarity`); three
  selectors in `context.sls`:
  - `selection-full-history` — default; byte-identical `context-path` walk.
  - `selection-recent` — last-N window (N = 16), lineage order preserved.
  - `selection-retrieval` — top-K (K = 8) by cosine similarity vs. the
    stimulus, falling back to `selection-recent`; **re-sorted into lineage
    order** (rank for selection, lineage for rendering — see §12).
  - `compile-context-spec` now takes `store`; both provider call sites
    updated; `build-nom.ss` library order fixed (`store`, `retrieve` before
    `context`); `retrieve-tests.ss` added.
  - Two real bugs caught while making this green: `word-bigrams` crashed on
    empty text; I'd used Chez's non-standard `sort` (predicate-first) instead
    of R6RS `list-sort`.
- **Step 3 — the route `selection` field (`b371558`).** `make-route` gained
  the optional `selection` field (validated against `known-selections`,
  default `selection-summarized`); `route-selection` accessor exported;
  `compile-context-spec` resolves its default selector from the route field via
  `route-selection-selector`. The closed route schema in `domain.sls` gained
  `selection`; `datum->entity` backfills it for pre-step route datums;
  `validate-configuration!` (`reducer.sls`) rejects unknown selections on the
  durable config path; the dev route view (`client.sls`) shows the field.
- **Step 4 — the offline capacity proof (`bd4e159`).** New
  `scheme/capacity-tests.ss` (5 checks) replicates the BONE-19 shape against a
  real initialized runtime and proves:

  | history | `selection-full-history` | `selection-recent` | usable window |
  |---|---|---|---|
  | 40 nodes | **93,721** ❌ exhausts | **38,243** ✅ | 57,344 (65536−8192) |
  | 80 nodes | **186,201** ❌ grows ~linearly | **38,243** ✅ byte-for-byte identical | 57,344 |

  `selection-recent` renders the *same request bytes* at 40 and 80 nodes: the
  prompt is a bounded projection, not an accumulated object. This is the A3
  thesis proven offline — and it made `TODO.md` §3a item 2 (the offline
  `auto14` replication) cheap: no scripted provider or fold drive needed.

## 12. The review passes (the user's gate, run before and during work)

Two adversarial review subagent passes were run. Findings and resolutions:

### Review 1 — on step 3 (before commit `b371558`)

- **Blocking — closed-schema decode break.** Route datums serialized before
  the `selection` field existed would fail the closed-schema check on replay.
  Fixed: `datum->entity` backfills `selection` → `selection-summarized`
  (`domain.sls`); covered by a new `domain-tests` check.
- **Blocking — silent fallback on the durable config path.** An unknown
  `selection` symbol would silently compile as full-history. Fixed two ways:
  `validate-configuration!` rejects unknown selections; `route-selection-selector`
  is strict (ensure + error on fall-through).
- **Should-fix — route validation ordering.** `compile-context-spec` now
  validates the route (entity, kind, state) before reading its fields.
- **Nits.** Equivalence test added (summarized ≡ full-history); `selection`
  added to the developer route-view table.

### Review 2 — on steps 1–3 (after `b371558`)

- **Should-fix (real correctness bug): `selection-retrieval` returned nodes in
  similarity order, but `compile-context-spec` treats the last element of the
  view as the newest node for the stimulus split.** With a committed stimulus
  node, the stimulus ranks first (sim 1.0), so the split logic would pick the
  *least* similar node and the stimulus would render twice. Fixed in
  `4228994`: `selection-retrieval` re-sorts its top-K back into lineage order.
- **Nits fixed in `4228994`**: `route-selection-selector` names
  `selection-summarized`/`selection-full-history` explicitly and errors on any
  known-but-unmapped symbol (a future selection can't silently degrade to
  full-history); `selection-recent` window-boundary (16/17) and drop-oldest
  tests; retrieval lineage-order test (mid-lineage best match must not scramble
  the view); the identical-similarity cosine check is now `(> … 0.999)`
  (`retrieve-tests.ss:28–31`) rather than an exact `=` (the `= 0.0` empty-text
  check is exact by construction).
- The reviewer verified clean: no off-by-one in the recent window; safe
  `store = #f` handling; every route decode path goes through the backfilled
  `datum->entity`; no other hardcoded route field lists; §8.1 prefix-key
  soundness (the content hash disambiguates); `selection-summarized` aliasing
  sound until the pre-pass is deleted.

### Review 3 — on this SUMMARY (see §16 for the outcome and this doc's
corrections)

A third review pass audited an earlier draft of this document. It confirmed
nearly every claim against the repo (paper reading, verdict table, prototype,
design decisions, capacity numbers 93,721/186,201/38,243/57,344, all review
fixes) and flagged two gaps — the missing BONE-series history and the missing
`ac883b6` commit entry — plus one miscount on the reviewer's own side (it could
not run tests; the actual `domain-tests.ss` count is 12). All three were
addressed: this Part II now carries the BONE series (§5) and the full arc
(§§4–7), §16 lists the complete commit log, and the domain count was re-verified
by running the suite (`PASS domain: 12 checks`).

## 13. Test suite status (current)

`make test-backbone` is green across all 20 suites, with the counts below
recorded from an actual run in this session; `make build-nom` (whole program)
green; working tree clean.

```
base 334 · json 32 · domain 12 · context 28 · policy 51 · reducer 68/118
sqlite 7 (3.53.3) · retrieve 15 · capacity 5 · store 25 · scaling 15 (10000 entities)
platform 39 · tools 33 · runtime 57 · cancellation 8 · provider/http 43
provider conformance 95 · provider cache 30 · architecture 78 · cli (full)
```

---

# Part III. What is planned from now on

## 14. Steps 5–6: the deletion (the remaining real work)

**Step 5** — delete the fold scheduling/retry/activation machinery; fold
becomes a selection that renders an existing summary node, and summary
*generation* becomes a non-prompt effect (a one-shot provider call), not a
compaction pre-pass.

**Step 6** — delete `fold-tool`, `fold-protocol-prompt`, `provider-fold-data`,
and the fold projection descriptor.

What this means concretely:

- **Delete** (from the §10 inventory): runtime fold scheduling and retry
  (`schedule-fold!`, `active-fold?`, `latest-fold-attempt`, `next-fold-attempt`,
  `discover-fold-schedule-source`, `current-fold-retry-at`,
  `latest-fold-generations`, `actionable-fold-retries`, `fold-blocker`,
  `fold-source-blocker`), reducer fold transitions and command handlers
  (`request-fold`, `retry-fold`, `apply-fold-provider`, `fold-provider-owner`,
  `validate-fold-candidate`, `close-fold-candidate`, `apply-fold-activation`,
  `create-fold-request-transition`, `cancel-fold`), context fold config, retry
  forms, and the summarised-path recursion (`make-fold-retry-spec`,
  `decode-fold-retry`, `fold-retry-spec->datum`, `context-policy-fold-trigger`,
  `context-policy-fold-limits`, `gigafold?`), provider fold forms (`fold-tool`,
  `fold-protocol-prompt`, `provider-fold-data`), and the fold projection
  descriptor (`make-fold-projection`).
- **Demote** `selection-summarized` from an alias of `selection-full-history`
  to a real selection: it reads the existing summary node and renders
  `summary node + post-summary tail`. Summary *generation* survives as a
  one-shot, non-prompt provider call whose result a selection may render —
  removing the "fold as asynchronous continuation" stop-the-world coupling
  (BONE-16's hold) at the root. This also deletes BONE-15/17/18/19/20/21 with
  their machinery, because the arithmetic they lived in is gone.
- **Preserve**: raw provenance (summaries were always derived indices; the
  source nodes remain addressable), protocol closure (active approvals,
  questions, effects always render via the live relevant-protocol projection,
  never inside a summarised segment), and the byte-exact stable/dynamic split
  (each selection is deterministic given `(store, frame, route)`).
- **Test migration**: `architecture-tests.ss` (292 fold references — the bulk
  of the work) — its fold scenarios (selection, activation, retry, gigafold,
  the BONE-16-shape in-request scenarios) become *selection-function*
  scenarios: each selector renders the correct node-view from the same store,
  and the prompt stays within capacity. `context-tests.ss` (48),
  `provider-cache-tests.ss` (21), `policy-tests.ss` (7) fold cases move to
  selection-function coverage. `reducer-tests.ss` / `runtime-tests.ss` /
  `cancellation-tests.ss` fold cases are deleted with their machinery.
  `capacity-tests.ss` remains as the capacity regression guard.
- **Ordering**: each step green. Recommend: (a) demote `selection-summarized`
  to a real selection while the pre-pass still exists — **done**, and the
  description here was wrong. "The summary node + tail" means *the newest*
  summary node, which drops every older one; `gigafold?` fires on two or more
  stacked summaries, so that shape is expected, and the discarded summaries are
  compacted history whose raw nodes were already replaced. The byte-identical
  rule is "drop every non-summary node that precedes the newest summary node;
  keep everything else". See `backbone/PROMPT_PROJECTION.md` §7 step 5(a);
  **(b) — done, and it is not the deletion.** The rule (a) landed reads
  *position*, and position is only a proxy for coverage while `activate-fold`
  rebases. The one-shot summary effect appends at the head and rebases
  nothing, so a summary made from nodes 1–5 lands behind nodes 6–8 and the
  position rule drops all eight — three of them unrecoverable. Deleting the
  scheduler first would have shipped that. `selection-summarized` now drops a
  node when a summary in the path names it in its `provenance`, which is
  byte-identical today (the rebase already removed covered nodes from the
  path) and stays correct without the rebase. §7 step 5(b);
  **(c) — done, and it is still not the deletion.** `activate-fold` appends
  its summary at the head instead of rebasing the tail onto it, which is what
  makes the BONE-16 hold removable and what stops a fold from duplicating an
  active lineage. It also breaks the identity *stored path = rendered view*,
  so the three fold-pressure measurements that were walking the store now walk
  the view, `select-fold-source` refuses to select while the lineage head is
  open (an append has nowhere to land mid-exchange), and the leftover race is
  `superseded` rather than `rejected` so it is retried. `rebase-bound-exceeded`
  is gone with the rebase. §7 step 5(c) and `research/REVIEW_FINDINGS.md`;
  (d) remove the BONE-16 stop-the-world hold (`folding-lineages`,
  `fold-held?`), whose entire justification was that a rebase goes stale;
  (e) build the one-shot summary effect, which nothing yet does and without
  which deleting the scheduler leaves nothing generating summaries at all;
  (f) delete the runtime scheduling/retry machinery and the reducer fold
  transitions, migrating architecture tests in the same commit; (g) delete the
  provider fold forms and the fold projection descriptor, then the context
  fold-config/retry forms and the `fold-limits` plumbing in
  `make-route`/`make-context-policy`/`context-policy-fold-*`, then a final
  sweep for dead code (`fold` symbols, `fold-limits` references, `fold?`
  flags) with a whole-program build as the sentinel.

**(d) — done, and it is a halving rather than a removal.** BONE-16 held two
steps for the whole of a summary's round trip: tool dispatches and non-fold
turns. The dispatch half existed only because a rebase had to be validated
against a lineage that had stopped moving, and it is gone -- tools run
throughout a fold now. The turn half stays for a reason BONE-16 recorded but
did not file it under: a cell over its allowance is refused `context-exhausted`
on every turn until the summary lands and spends a correction each time. In its
place is a hold aimed at the fold rather than at the session
(`fold-activation-held?`): an append needs a protocol-closed head, so the
*activation* waits for one instead of throwing away a summary already paid for.

**Review follow-up to (c), landed with it**: the room check
(`context-path-bytes`) named `selection-summarized` outright. After the append a
`selection-full-history` route renders more than that, and was being told it had
room it did not have. It reads `route-selection-selector` now, pinned by a new
`unbounded` architecture scenario.

**(e) — done as an audit, and the audit reversed the remainder of the plan.**
The dead half of the `fold-request` entity is gone (`compiler` and
`requested-at-ms`, both written and never read, deleted end to end through the
`fold-retry` wire datum, now version 2). Everything else survived for a reason
pressure cannot re-derive: `transient`/`retry-after-ms` is pacing, not
selection; `manual-requested`/`retry-fold` is the operator's escape from a
deterministic refusal; `configuration-generation` is what keeps `deterministic`
from being a permanent verdict; `anchor` still cuts the summarisation call's
stable view.

**(f)/(g) — cancelled as deletion inventories.** The step-5/6 deletion lists
above were written when "delete the fold" meant removing a pre-pass with
stop-the-world coupling, rebase staleness, and a duplicated tail; (a)–(d)
removed all three by redesign, and every item on the step-6 inventory has a
live caller in what remains — the weakest scheduled-summary design found so
far: a durable, paced, operator-visible asynchronous call. The sweep that was
honestly left is done: `rebase-bytes` is `tail-reserve-bytes` (the admission
arithmetic was always its real job), `rebase-bound-exceeded` went with the
rebase, the dead entity fields went with (e). A separate review pass this
session also made folding *selective*: `pending-fold-pressure` folds only for
routes whose selection declares `summary-capacity`, `selection-full-history`
no longer declares it, and an unbounded route is refused `context-exhausted`
by the room check instead of buying summaries that relieve nothing.

**SYNTHESIS §6 item 4 — done.** A graded, after-the-fact judgement is now
statable: the immutable `assessment` entity (subject, trajectory prefix by
head-sequence, judge, opaque criteria/score, evidence ref), the
`record-assessment` command (principal or runtime; a provider adapter is
refused), `nom assess` / `nom assessments`, and census guards moved on the
record (entity cardinality 27). Nothing consults one — evidence, never
authority. With items 0–4 landed, what remains of the §6 ordering is item 5's
future work: sandbox isolation, refinement-typed tools, and
revisable memory.

The BONE ledger under the redesign: BONE-15's skip is still the live behaviour
(a refused fold does not halt the drive), BONE-16 is resolved by (c)/(d),
BONE-18's class is refused at admission by the `summary-capacity` arithmetic
where it applies and cannot arise where it does not (no fold is scheduled for
an undeclared selection), and the remaining BONE numbers name defects in
machinery that now behaves as specified under the append. `TODO.md` keeps the
per-BONE record.

**Step 5 was the subject of an interrupted decision point** in an earlier session
(asked via the ask tool; the tool call was interrupted before the user could
answer): how to proceed — write the precise call-graph deletion plan first /
proceed deleting now with per-increment review / checkpoint here. All three
options stand; `PROMPT_PROJECTION.md` §7 steps 5–6 plus §4's inventory are the
starting material either way.

## 15. Follow-ups after the deletion (already nom's own stated positions)

1. **Live re-run (`auto15`)** — the still-owed confirmation of BONE-19..21
   fixes; roughly $1 of real credits; needs asking before spending.
2. **Close the sandbox gap** — `run-process` network isolation is "declared
   intent, not enforced isolation" (`README.md`, `backbone/CONTRACT.md` §9);
   Codex-style Landlock/Seccomp is the biggest capability gap against the
   field.
3. **Choose a strong vocabulary** — the Apperception move: good tool schemas,
   workspace context (AGENTS.md-style), effective default prompts; apply
   static refinement types to tool proposals (§9).
4. **Benchmark capability axes** — cost/task, wall-clock/task, end-to-end
   success — not replay/crash demos (`TODO.md §2` has not done this).
5. **Revisable, justified memory** and **zero-LLM skill
   reuse** (§9) address the
   "no giga-agent / shared inspectable state" goal and the "$0.21 wc-clone"
   cost problem.
6. **`fold-limits` versioning** — six→four→three fields; stores written before
   a change fail `parse-fold-limits` on replay, loud but unhandled; decide
   deliberately before the first store somebody cares about (moot if the
   deletion removes `fold-limits` entirely).

---

# Part IV. Reference

## 16. File inventory (this work)

| File | Role |
|---|---|
| `CRITIQUE.md` | The review-tested critique: paper, 7 claims + verdicts, corrected thesis, prototype, the 4-item plan. |
| `backbone/PROMPT_PROJECTION.md` | The A3 design: selection signature, preserved properties, deletion inventory, test migration, migration order (steps 1–6; 1–4 done). |
| `SUMMARY.md` | This document. |
| `scheme/nom/retrieve.sls` | **New library** `(nom retrieve)`: deterministic lexical `embed-text`, `cosine-similarity`. |
| `scheme/retrieve-tests.ss` | **New** (15 checks): embedder + selectors + route-driven retrieval + window boundary. |
| `scheme/capacity-tests.ss` | **New** (5 checks): offline BONE-19-shaped capacity proof. |
| `scheme/nom/context.sls` | The selectors, `known-selections`, `route-selection-selector`, widened `compile-context-spec` (store + selection), retrieval re-sort fix. |
| `scheme/nom/policy.sls` | `make-route` `selection` field + validation; `route-selection` accessor. |
| `scheme/nom/domain.sls` | Route schema + `selection`; `datum->entity` backfill for pre-step route datums. |
| `scheme/nom/provider.sls` | Two `compile-context-spec` call sites pass `store` (selection default resolves from the route). |
| `scheme/nom/reducer.sls` | `validate-configuration!` rejects unknown selections. |
| `scheme/nom/client.sls` | Developer route view shows `selection`. |
| `scheme/build-nom.ss` | Library order fixed (`store`, `retrieve` before `context`). |
| `Makefile` | `retrieve-tests.ss`, `capacity-tests.ss` wired into `test-backbone`. |
| `scheme/context-tests.ss` | Selection-seam tests + summarized≡full-history equivalence. |
| `scheme/policy-tests.ss` | Route-selection default/explicit/refused tests. |
| `scheme/domain-tests.ss` | Pre-step route datum backfill test. |

## 17. Complete commit log (current arc, oldest → newest; HEAD = ac883b6)

The arc that this document covers begins at `31836f9`; the 123 commits before
it are the foundations (§4) and the BONE series (§5).

```
b96cdc6  Expand SUMMARY into a complete history + forward plan
ac883b6  Add session summary (A3 steps 1-4, critique, reviews, decisions, backlog)
bd4e159  Add offline capacity scenario proving the projection thesis (A3 step 4)
4228994  Fix retrieval ordering and harden selector tests (review follow-up)
b371558  Add a route selection field (A3 step 3)
55bab32  Add selection functions and a lexical embedder (A3 step 2)
63023b4  Decide retrieval design in PROMPT_PROJECTION.md
a392036  Add selection-seam test to context-tests (A3 step 1)
26f31a2  Add selection argument to compile-context-spec (A3 step 1)
7be3203  Add reviewed critique and A3 prompt-projection design docs
eb2f656  Refactor provider prompt compilation onto a context-projection descriptor
f149f62  docs: rewrite the architecture against the model of an agent
17362f2  docs: the weakest model of an agent, as the constraint on the architecture
31836f9  docs: the target architecture, as first drafted and before review
```

Notable pre-arc commits (among the 123): the theory/backbone foundations
(`d2ac98b`…`710cae3`, §4) and the BONE-15..21 fixes (`42e640d`, `7c6a01f`,
`b6ca75e`, `6b205c1`, `e54df5d`, …) documented in §5.

---

# Part V. The primary-source pass and what it changed

## 18. The research (`research/`, commit `f99df59`)

Four primary sources were read directly and each note ends with what it changes
about nom rather than a summary for its own sake. Index in
[`research/README.md`](research/README.md).

| note | source |
|---|---|
| `bennett-razor.md` | arXiv:2301.12987, the full PDF rather than the abstract |
| `meta-harness.md` | arXiv:2603.28052, Stanford IRIS + MIT |
| `llm-as-a-verifier.md` | arXiv:2607.05391 |
| `cordis-deepseek-harness.md` | "A Programming Paradigm for Spatiotemporal Composability" (PKU + DeepSeek-AI) and the Cordis / DeepSeek Harness docs |

**Three corrections to nom's reading of its own founding paper.** The
empty-hypothesis degeneracy is named by Bennett himself (fn. 10) and excluded
by `M_α`'s equality condition, not by a bolt-on admissibility gate. Weakness is
"a consequence of extension, not form," so line counts and grep counts are
*defect-density* evidence and never razor evidence. And the Apperception remark
has a second half nom had never recorded: a tailored vocabulary works "only for
the subset of possible tasks that the vocabulary is able to describe in this
way (anything else … will not be represented at all)."

## 19. The finding (`research/SYNTHESIS.md`, commit `e004286`)

**nom's criterion had a stage too many and a knob too few.** Admissibility is
not a gate in front of the razor; it *is* the razor's `M_α`. That leaves
exactly two design knobs — the vocabulary `v` and the situations `S_α` — and
weakness is then determined rather than chosen. nom has never written down
`S_α`. Every one of its suites certifies *conformance* (that the harness does
what nom said it does); none certifies that a decision **completed a task**. So
`D_α` is unexpressible, `M_α` uncomputable, and the razor has been running
open-loop.

One cause behind three separately filed problems: `TODO.md` §2 never done (not
neglect — "success" is not a statement nom can make), the BONE cluster found by
reading arithmetic rather than by running (running emitted no outcome to read),
and A7 undroppable (stalled vs. unfinished is a claim about trajectory quality).

`CRITIQUE.md` §5 was therefore *understated and mislocated*: the fold is a
defect cluster; this is a missing hemisphere. Recorded as `ASSUMPTIONS.md` **A10**
and as `ARCHITECTURE.md` **§2a**; `CRITIQUE.md` gains §8 with the revised
ordering.

Convergent, independent corroboration: Meta-Harness names the harness itself as
the optimisation target and searches over *exactly* nom's A3 selection seam;
Cordis ships `ASSUMPTIONS.md` **A2** — everything, including the agent loop, is
a component `𝔇_Γ × ℰ_Γ` — with four years and 4,000 plugins in production.

## 20. What shipped against it

Each landed green, was committed, went through a review pass, and had every
central claim verified by breaking it and watching a *named* check fail.

| commit | feature |
|---|---|
| `2a17068` | **The trajectory projection.** `(nom trajectory)`: the store read as an outcome — causal order plus the three parts an outcome has (what was asked, what was done, what went wrong), which are LaaV's three coding criteria, structural in nom's log and textual everywhere else. Pure, decides nothing, adds no state. |
| `a07e002` | **Vocabulary horizons.** Every closed vocabulary states what it made inexpressible, with cardinality tripwires so adding a symbol fails until someone restates the horizon. `vocabulary-tests.ss`, 27 checks. |
| `a260610` | **Selection requirements as coeffects.** Cordis's `σ ⊨ d` at nom's seam. |
| `7cc3799` | **The trajectory walk made logarithmic.** |
| `79ebbcd` | **`nom trajectory DB SESSION [AFTER_SEQUENCE]`.** |

**Two real defects found, not merely refactors.**

1. `selection-retrieval` given no store returned K nodes in **hash order** —
   neither similar nor recent, dropping nodes arbitrarily and able to omit the
   newest node the stimulus split needs. Reads are guarded, so every node
   embedded to `""`, every similarity tied, and the entity-id tie-break decided
   the prompt. The documented fall-through to `selection-recent` never fired:
   it triggers on an absent stimulus or an empty path, never on an absent
   store. Verified against a 12-node lineage; now refused.
2. `validate-provider-capacity!` levied the *summary* arithmetic on **every**
   route — BONE-18's refusal applied to configurations that cannot suffer
   BONE-18. Verified: with the gate removed a `selection-recent` route with
   unusable fold bounds is refused at `initialize`; with it, accepted.

Plus two caught by the new tests rather than by reading: `observed`, not only
`reconciled`, is where a successful effect comes to rest; and step history used
improper pairs, which are not canonical datums, so the whole projection was
unreadable from outside the process.

Test suite: **20 → 22 suites**, all green, whole-program build green.
`scaling` now also projects a trajectory over its 10,000-entity store
(≈104 ms against a 400 ms bound, the guard confirmed to fail on the quadratic
shape).

## 21. Open threads

- **A3 steps 5–6 — delete the fold.** Still the largest committed deletion, and
  now better positioned: `selection-summarized` declares `summary-capacity`, so
  the demotion can be stated rather than assumed. §14's ordering stands.
- **Record verifier scores against a trajectory as evidence** — the last step
  that closes A10's loop. Never as authority: LaaV's own worked case study
  leaves a 23% error rate.
- **Two unverified review claims worth acting on**, in
  [`research/REVIEW_FINDINGS.md`](research/REVIEW_FINDINGS.md): the
  `invoke-openai!` retry guard re-billing deterministic failures, and
  `installed-mode-at` widening a `0600` file to `0644` on write.
- **`auto15` live re-run** — still needs approval to spend ~$1 of real credits.
- The steps 5–6 go/no-go ask from the previous session is superseded: work
  proceeded with a review pass per increment, which is option two.