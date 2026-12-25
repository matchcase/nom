# Critique of the core thesis (review-tested)

Status: an external challenge to nom's core beliefs, written after reading the
codebase, the theory, the excavation, and the paper the theory leans on, then
submitted to an adversarial review subagent. Where the critique was wrong, the
review killed it and this document says so. It is subordinate to nothing: it is
a critique, and it is expected to be wrong in places, exactly like the documents
it criticises.

Companion reading: `AGENT.md` (what an agent is), `ARCHITECTURE.md` (the
hypothesis), `ASSUMPTIONS.md` (the excavation this document extends), and
arXiv:2301.12987 (the paper).

---

## 1. What the paper actually says

It is worth stating precisely, because the misreading matters. Bennett's
result is narrow and conditional.

- Generalisation is inference from a set `A` of a hypothesis sufficient to
  construct a superset `B`. The formalism is a **lattice of declarative
  statements** over a fixed vocabulary `𝔳`.
- A statement `l` has an **extension** `Z_l = {b : l ⊆ b}`. **Weakness** is the
  cardinality `|Z_l|` — how many decisions the statement permits. **Description
  length** is `|l|` — how many symbols the statement uses.
- A **task** is `⟨S, D, M⟩`: situations, correct decisions, and *models* `M`
  (the hypotheses that generalise). Induction (Definition 8) is: given a child
  task `α` and an unknown parent `ω` (`α ⊏ ω`), pick `h ∈ argmax_{m ∈ M_α} q(m)`
  for some proxy `q`; generalisation holds iff `h ∈ M_ω`.
- Proposition 1 proves weakness is **sufficient**: the probability of
  generalising is monotone in `|Z_h|`. Proposition 2 proves it **necessary**.
- The whole thing is conditioned on **Definition 4: "we assume a uniform
  distribution over tasks."** The abstract and §6 repeat the qualifier: the
  result holds *if tasks are uniformly distributed*.
- The paper's razor: *"Explanations should be no more specific than necessary."*
- The Apperception Engine remark is the subtle one: the engine generalises
  **because of its vocabulary** — a tailored `𝔳` that makes only
  universally-quantified (hence weak) formulae expressible. Weakness there is
  *achieved through a strong choice of vocabulary*, not through refusing to
  choose one.

The first half — weakness maximised subject to modelling the observed task — is
what `ARCHITECTURE.md` imports. The second half — that the weakness is bought
with a strong vocabulary — is the half that matters for a harness, and the half
`ASSUMPTIONS.md` is closest to already knowing.

## 2. The critique, before review

Seven claims were put to the reviewer:

1. The paper does not license nom's criterion; "weak" was re-meant as
   "general/minimal."
2. Dropping the uniform prior decides against nom, and nom makes that argument
   against itself.
3. Admissibility does little work; the real content is strong, specific
   commitments, not weakness.
4. Multi-shot resumption is specified, not shipped — the implemented contract is
   one-shot.
5. By its own razor, nom is failing (A0–A9, the BONE cluster in the fold
   subsystem).
6. The landscape: prime is not a harness; nobody has continuations; nom wins
   safety/ops, not capability.
7. What survives: typed tool authority, durable/auditable execution, no
   giga-agent, diagnosis culture.

## 3. What the review killed

Three of the aggressive claims did not survive, and each was a strawman of a
position nom already holds.

- **Claim 1's central charge is refuted.** nom does not convert the theorem into
  an unconditional principle. `ARCHITECTURE.md:38–43` says the first draft
  stated "only half of Bennett's Razor and the wrong half," and that weakness is
  maximised *subject to modelling the observed task*. `ARCHITECTURE.md:189–197`
  already retracts the identification of freeness with Bennett's extension
  cardinality as "an equivocation," and states the narrower, structural claim in
  its place. The "weak was re-meant" observation is therefore something nom
  itself says. The critique attacked a position the file it cited had already
  retracted.
- **Claim 2 contains a non-sequitur.** The uniform-prior fact is correct, and
  nom's admission that "weakness alone selects the empty model"
  (`AGENT.md` §6) is correct. But "real workloads are non-uniform ⇒ prefer
  weakest is the argument against nom" defeats only the claim that the heuristic
  is *proven*; it does not defeat the heuristic. And nom's floor is
  *admissibility*, not usefulness — usefulness is expressly excluded as a
  ranking criterion (`ARCHITECTURE.md:69–72`), so "usefulness floor" is a
  mischaracterisation.
- **Claim 3 mischaracterises the constraint.** The six `AGENT.md` §2 properties
  carry *Forces* clauses (state-as-a-value, revision, repeat/compensate/isolate)
  and an expressibility-vs-simulation distinction that a "laptop with a
  database" does not satisfy. nom names its strong commitments as commitments
  (`ARCHITECTURE.md:123–127`, `:237–239`) rather than hiding them. And the
  weakness is substantive, not prose: §7 demotes session/turn/message/model/tool
  /prompt/budget/approval/scheduler to policy, and acceptance test 5 requires
  the core spec be statable without any agent vocabulary.

## 4. What survives

- **Multi-shot resumption is specified, not shipped.** `ARCHITECTURE.md §4.2`
  makes "a captured continuation may be resumed any number of times" a core
  property; `CONTRACT.md §5` ships one-shot records (`WorkflowCont
  Pending | Consumed`, "every provider attempt is single-shot", "one-shot
  continuation application"); `ASSUMPTIONS.md A5` says "nom stores continuations
  and never invokes one twice." One correction: **one-shot durable CPS *is*
  shipped and is the load-bearing half** — the gap is *multi-shot*, not
  "continuations."
- **nom fails its own razor, and knows it.** `ASSUMPTIONS.md` is a ten-entry
  confession of over-specificity (A0–A9), several load-bearing. A1 records that
  BONE-16 through BONE-21, six of six defects that week, were in machinery that
  exists only because a turn is a distinguished thing. The fold subsystem — the
  whole BONE cluster — exists to reconcile nom to a wire format that A3 says
  should be deleted. (Nuance: A0 is self-described as a leaf; the *spec* already
  deletes the fold row, `ARCHITECTURE.md:319–323` — the over-specificity is in
  the shipped code.)
- **The landscape.** `PrimeIntellect-ai/prime` is GPU compute / remote
  sandboxes / RL environments / eval infrastructure, not a coding harness;
  `pi-mono` 404s. The real comparators (Claude Code, Codex CLI, Cline, Goose,
  opencode) converge on thin loop + good prompt + MCP + OS sandbox +
  subagent-as-tool, and **none** has durable continuations or event-sourced
  execution. nom is the outlier on that axis. The axes nom wins on — durability,
  audit, typed authority, in-doubt reconciliation, cost accounting — are
  safety/ops properties, not capability properties, and the capability numbers
  are the weak ones: wc-clone at $0.21, `auto14` at $1.06 for 83 steps with no
  artifact, three consecutive fold re-runs each refuting the fix they were
  launched to confirm.
- **What survives is real.** Typed tool authority + optimistic-concurrency
  *authority* + receipts + reconciliation is ahead of everyone (Codex's sandbox
  is OS-level, nom's is proposal-level). Durable/replayable/auditable execution
  with idempotency and a single-writer lease has no peer. "No giga-agent / no
  private plan" (`THEORY.md §1.2`) is the deepest alignment with the paper. The
  diagnosis culture is unusually honest.

## 5. The corrected thesis

The critique is strongest where it is least original, and weakest where it is
most aggressive. That is itself the finding.

- nom's **theory** is sound and self-correcting: it conditions weakness on
  admissibility and retracts the cardinality equivocation in the same documents
  that lead with "Bennett's Razor."
- What invites misreading is the **prose**, not the theory: "prefer the weakest"
  as the lead, the razor as the frame, invites reading an inductive-inference
  theorem as a proof of an architecture. That is a presentation issue, and it is
  mostly already covered by `ARCHITECTURE.md`'s "specification of a target, not
  a description of the current codebase" label.
- The work is **already named in nom's own documents**. Every actionable
  conclusion below is a position `ASSUMPTIONS.md`, `TODO.md`, or
  `ARCHITECTURE.md` already states. The task is execution, not discovery.

## 6. Three ideas from a research prototype

An OCaml and Python prototype highlights three of nom's weak spots.

1. **Static refinement types on tool proposals.** The model emits
   a refinement-typed IR (Enum, Range, Length, Pattern, Brand,
   Taint) that is *typechecked before any tool runs*; an unsanitized value
   flowing into a SQL sink is a type error, not a runtime CVE; type errors are
   fed back to the model to repair. nom has typed tool authority and corrective
   turns, but the types are *runtime schema validation after the fact*. This is
   the Apperception lesson applied to tools: a strong *vocabulary* (a type
   system over tool arguments) is what makes weakness safe.
2. **Justified, revisable memory.** The prototype uses an ATMS +
   event-calculus substrate: every belief carries *why it is held*, persists
   across process death, and can be *retracted on contradiction* ("newer wins",
   with a receipted reason). nom's memory is append-only history plus summaries
   — it can supersede but not revise. `ASSUMPTIONS.md` A4/A5/A7/A8 (one voice,
   linear history, terminal answers, user-outside) are all consequences of an
   append-only, single-lineage memory. A revisable belief layer is the missing
   mechanism for the "no giga-agent / shared inspectable state" goal
   (`THEORY.md §1.2`): beliefs, needs, and disagreements as justified state that
   can change its mind.
3. **Procedural memory / skill reuse.** The prototype promotes a successful typed
   program to a *skill*: a repeat or paraphrased task runs with **zero LLM
   calls**, gated by a re-validation that refuses skills whose *justification
   frontier* has been retracted — cache invalidation by truth maintenance. nom
   has prompt-prefix caching, but that is byte-level reuse of the *prompt*, not
   semantic reuse of the *outcome*. This is the direct answer to `TODO.md §1e`
   ($0.21 for a wc-clone is not sellable): the cheapest token is the one never
   spent.

## 7. The plan, in order

1. **Execute A3 — prompt as projection, delete the fold subsystem.** The
   inventory: fold machinery spans `context.sls` (219 refs), `reducer.sls`
   (156), `runtime.sls` (170), `provider.sls` (83), `policy.sls` (17),
   `domain.sls` (7) — selection (`select-fold-source`), validation
   (`validate-fold-source`/`-candidate`), activation (`activate-fold`),
   scheduling (`schedule-fold`/`request-fold`), retry (`retry-fold`,
   `make-fold-retry-spec`), and recursion (`gigafold`). Counts are approximate
   grep counts. The projection seam already exists: `compile-prompt`
   (`provider.sls:727`) is a function of
   `(store state context-spec route projection provider)`. The change is to make the
   prompt a pure projection `f(frame, store)` whose *selection function is a
   parameter*, so fold becomes one selection function among several (full
   history, retrieval, recency-plus-pins) and then is deleted. This is the root
   of the BONE cluster and the item `ASSUMPTIONS.md` already ranks first among
   the deletions. The detailed design — target interface, delete/demote
   inventory, test migration, and migration order — is in
   [`backbone/PROMPT_PROJECTION.md`](backbone/PROMPT_PROJECTION.md). The
   enabling refactor (the first, non-destructive step) landed in `provider.sls`:
   the bare `fold?` boolean is now a first-class context-projection descriptor.
2. **Close the sandbox gap.** `run-process` network isolation is "declared
   intent, not enforced isolation" (`README.md`, `CONTRACT.md §9`). Codex-style
   Landlock/Seccomp is the single biggest capability gap against the field.
3. **Choose a strong vocabulary.** Good tool schemas, workspace context
   (AGENTS.md-style), effective default prompts — the Apperception move
   applied to tool proposals (§6).
4. **Benchmark capability axes.** Cost/task, wall-clock/task, end-to-end success
   — not replay/crash demos. `TODO.md §2` already lists this and has not done it.

Items 2–4 are already nom's own stated positions. Item 1 is the only one that is
a genuine deletion, and it is the one to do first, because every later item
builds on a prompt that is computed rather than accumulated.

## 8. Revision after the primary-source pass

This plan was written before reading Meta-Harness (arXiv:2603.28052),
LLM-as-a-Verifier (arXiv:2607.05391), the Cordis/DeepSeek Harness paper, and
Bennett's paper in full. See [`research/`](research/) and in particular
[`research/SYNTHESIS.md`](research/SYNTHESIS.md). Three of the seven verdicts
above move.

**Claim 5 ("by its own razor, nom is failing") was *understated*, and mislocated.**
The verdict pointed at the fold cluster. The fold is a defect cluster. The
actual failure is `ASSUMPTIONS.md` A10: every nom suite certifies conformance and
none certifies task completion, so `D_α` is unexpressible, `M_α` is
uncomputable, and the razor has had nothing to cut against. That also explains
why item 4 below ("benchmark capability axes") has never been done — it is not
neglect, "success" is simply not a statement nom can make.

**Claim 5's evidence needs relabelling.** "Six of six defects that week lived in
fold machinery" is defect-density evidence. Bennett is explicit that "weakness
is a consequence of extension, not form," so grep counts and line counts are
*engineering* argument, never razor argument. The razor argument for deleting
the fold is different and stronger: a fold-bearing harness cannot express a
route whose prompt is a retrieval, a recency window or a human transcript,
because the compaction pre-pass owns the lineage.

**Claim 6 ("nobody has continuations; nom wins safety/ops, not capability")
needs a named exception.** Cordis — the plugin kernel under DeepSeek Harness,
four years in production under Koishi with 4,000+ plugins — is the closest
public relative of nom. It is `ASSUMPTIONS.md` A2
shipped: models, tools, sessions, sandboxes, storage and *the agent loop itself*
are all one thing, a component `𝔇_Γ × ℰ_Γ`. nom still holds the half Cordis
lacks — its inverse is a durable receipted event rather than an in-process
closure — but A2 is no longer a speculative weakening. It is a structure a
competitor ships.

**Revised ordering of §7.** Insert a new item 0 and demote the rest:

0. **Make the trajectory an evaluable artifact** (A10). The weakest available
   change: a pure projection of the store, forbidding nothing, and the
   precondition for benchmarking, verification, progress tracking, transfer
   measurement and any harness search.
1. **Publish vocabulary horizons.** The Apperception lesson's second half — a
   closed vocabulary deletes task space invisibly, so it must record what it
   deleted. Cheap; the only upkeep the `v` knob demands.
2. **Selection requirements as coeffects.** Generalises
   `validate-provider-capacity!` from a fold-specific arithmetic check into a
   declared requirement; makes BONE-18's whole class statically refusable.
3. **Execute A3 steps 5–6 — delete the fold.** Unchanged and still the largest
   committed deletion.
4. **Record verifier scores as evidence.** After 0; never as authority — their
   own worked case study leaves a 23% error rate.
5. Sandbox isolation, refinement-typed tools, revisable
   memory — unchanged from §6–§7 above.
