# The prototype: a closed-loop epistemic harness

This document is the plan of record for the prototype phase. It supersedes
the *ordering* in `SYNTHESIS.md` §6 (which remains correct about findings)
and names the composition that makes nom worth prototyping rather than merely
worth maintaining. Everything here is grounded three ways: an entry in
`ASSUMPTIONS.md`, a finding in `research/`, and a seam that already exists in
the backbone. Where an organ has no third leg, it is not scheduled.

The governing criterion is unchanged: **a harness should be no more specific
than necessary.** Two knobs exist -- the vocabulary `v` and the situations
`S_α`; design freedom lives entirely in them (`SYNTHESIS.md` §1). Every organ
below tightens one knob or removes specificity from the harness itself.

---

## What is built

| organ | assumption | finding | commit |
|---|---|---|---|
| trajectory projection, `(verdicts …)` | A10 | SYNTHESIS §3 | before this file |
| selection requirements as coeffects | A3/BONE-18 | Cordis `σ ⊨ d` | before this file |
| `assessment`: graded after-the-fact judgement recorded as evidence | A10.1 | LaaV §4 | before this file |
| **refinement-typed tool vocabulary** | A9/CRITIQUE §6.1 | Apperception §second-half | `c367bdf` |

The refinement grammar is the first organ that strengthens knob `v` rather
than trimming the harness. Six closed forms; compound requirements frozen
into a named pattern table; failures returned as structured data riding the
existing tool-rejected path verbatim into the corrective turn along
nom's authority chain. Its horizon is published in the module,
as every closed vocabulary's must now be.

## The arc, in order

### 1. Deciding is an effect (A2, A8)

The provider is the last distinguished subsystem. Nom models everything else
as proposal → authorization → effect → receipt with preconditions and
reconciliation; a model call is the same shape, minus the inheritance. The
move: collapse `provider.sls`'s dispatch path onto the effect path so that
*an oracle is an adapter choice* among {model route, human, cache, fixture,
second nom}. A8 collapses with it: approval becomes an oracle answering yes/no;
a question becomes invoking the high-latency high-value oracle.

A8 collapses with it under the same razor: an oracle is a procedure,
and nom already proves providers are procedures. The human is a
procedure with high latency -- a blocking question is a continuation
captured at the ask point with the drive loop returned; resuming is
applying the stored answer across replay-to-point. The await record is
already that continuation's durable shadow; nothing new is built, only
recognized.

What makes this nom's own and not Cordis's: the inverse stays a durable
receipted event, not an in-process closure. Swapping cognition mid-session --
model to human to second model -- across process death, with in-doubt
semantics for undecided calls, is the capability neither Cordis
nor any field harness has. Seam: `ProviderConsumer` already enumerates
consumers; the callback/scripted adapters already prove non-model oracles
drive the same reducer.

### 2. Plural heads are a list of continuations (A5, A6)

> **Superseded.** The `call/cc` design below was built (`speculate.sls`) and
> then deleted once `THREE-FORKS.md` §2 established that a fork is a position
> in a durable DAG. The durable form is `fork-context` over frames in the
> log; the winder half survives as `world-mount!`
> (`research/MOUNT-CAPTURE.md`).

No frame entities, no head DAG in the store, no scheduler subsystem. The
razor applied to this organ dissolved it: **a subagent is a captured
continuation**, and plural heads are a plain Scheme list of held
continuation values. Speculation invokes one inside a `dynamic-wind`
whose winders mount/unmount a git worktree -- empirically confirmed in
Chez (`research/poc-winder-reentry.ss`): every re-entry remounts, so a
worktree literally *is* the winder pair.

Because `reduce` is pure and store appends are atomic batches,
speculation needs no sandbox entity either: fork the state VALUE in
memory, run branch obligations against the candidate, let effects land
in the branch worktree, and promote by appending the batch. Discarded
branches leave zero work/outcome events -- Bennett applied to control
flow, the log states only that one verified path happened -- while
spent-token cost evidence is still recorded, because money moved.

What survives process death is unchanged: only promoted paths ever
committed. Held continuations are live-process control, which is the
whole point -- determinism bought is finally spent within a drive, not
invented as storage.

### 3. Revisable memory is cascade invalidation, not an engine (A5/A6 adjacent)

The ATMS framing was more specific than necessary. The log already is
truth-maintenance-shaped: causal parents everywhere, supersession
events, receipts binding evidence, fold provenance citing exact source
nodes, covered-pin digests invalidating dependents on change. The
weakest sufficient addition is ONE reducer rule generalizing that last
pattern: when a node cited in another node's provenance is superseded,
mark the dependent stale. A foreign key with cascading invalidation --
not a label-computing engine. Labels defer until a situation demands
them; skills gated on a justification frontier inherit all of this for
free once the cascade exists.

### 4. Situations, written down (completing A10)

`S_α` becomes verification contracts per task class, stated where the task is
stated. Verdicts aggregate per trajectory (`nom ledger` already refuses to
fold `unjudged` into `passed`). The progress signal arrives without new
machinery: LLM-as-a-Verifier's VOC is Spearman correlation over step-ordered
scores, and nom's assessments pin step order natively -- stalled separates from
unfinished, A7 weakens, and `M_α` becomes computable for the first time. The
razor cuts against recorded outcomes instead of prose.

### 5. Horizons everywhere (SYNTHESIS §4)

One obligation, now demonstrated by the refinement grammar and
`tool-vocabulary-horizon`: every closed set -- `known-selections`, entity
schemas, the command algebra -- publishes what it made inexpressible. Cheap,
and it converts silent deletion into recorded decision.

---

## Why the composition is peerless

Each organ is imitable alone. Composed they are not: oracles-as-adapters
presupposes the effect/receipt substrate; speculative worlds presuppose
durable one-shot continuations; revisable justified memory presupposes the
event log as ground truth; and the closed-loop razor presupposes all three.
A competitor who wants any one of them honestly ends up adopting the
substrate that gives the others away. That is what "maximizing the benefits
of the framework" means operationally: build the organs only this framework
can host, and let the slop-harness convergence happen to everyone else.

## Discipline, unchanged

Every organ ships with: a regression test that fails without it, a scripted
break confirming the named check catches its absence, an exact-inverse
restore, and -- where it closes a vocabulary -- a horizon statement in the
same commit. Money, UI, packaging, and benchmark theater remain out of scope;
they are downstream of proof, and proof is what this phase produces.
