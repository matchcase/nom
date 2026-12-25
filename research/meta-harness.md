# Meta-Harness: End-to-End Optimization of Model Harnesses (arXiv:2603.28052)

Lee, Nair, Zhang, Lee, Khattab, Finn — Stanford IRIS Lab + MIT, March 2026.
Code: `github.com/stanford-iris-lab/meta-harness`.

## The formalism

A **harness** is "the code that determines what to store, retrieve, and present
to the model" — a stateful program wrapping a fixed LLM. The objective:

    H* = argmax_H  E_{x ~ 𝒳, τ ~ p_M(H,x)} [ r(τ, x) ]

- `H` — harness (stateful program)
- `M` — *fixed* language model
- `𝒳` — task distribution
- `τ` — rollout trajectory
- `r(τ,x)` — task reward

The harness constructs prompts, receives responses, updates internal state.

## The method

An agentic outer loop. A **proposer** (Claude Code / Opus-4.6) is given a
filesystem `𝒟` holding *source code, scores and execution traces* of every prior
candidate, and writes new harnesses by `grep`/`cat` over it. Per iteration the
proposer reads a median of 82 files and references 20+ prior candidates. Output
is the Pareto frontier of non-dominated harnesses.

The design claim is about the *feedback channel*, not the search operator:
"the proposer is not limited to scalar rewards or fixed summaries; it can inspect
raw code, execution traces, and prior failures." Richer evidence → more distinct
designs explored, rather than local edits.

## What actually gets optimized

| Domain | Discovered components |
|---|---|
| Text classification | memory curation, retrieval routing, prompt construction (draft-verify vs. label-priming), **context selection rules** |
| Math reasoning | retrieval policy, subject-specific **routing**, reranking by difficulty, dedup thresholds |
| Agentic coding | environment bootstrapping, tool scaffolding, completion checking, output caps, state management |

The math harness is a *lexical router* assigning problems to four routes, each
with its own BM25 retrieval, dedup rule and reranking criterion.

## Numbers

- **6× performance gap** on the same benchmark from changing the harness alone.
- Text classification: **48.6%** at 11.4K context tokens vs. ACE's 40.9% at
  50.8K — **+7.7 points on 4× fewer tokens**. Reaches OpenEvolve/TTT-Discover
  final accuracy in 0.1× the evaluations.
- OOD (9 unseen datasets): 73.1% vs. ACE 70.2%, best on 6/9.
- Math (IMO-level, 200 problems): a single harness searched using only
  GPT-OSS-20B gives **+4.7 points averaged over five held-out models**.
- TerminalBench-2 (89 tasks): Opus 4.6 **76.4%** (beats Terminus-KIRA 74.7%,
  #2 among Opus agents behind ForgeCode 81.8%); Haiku 4.5 **37.6%**, #1 among
  reported Haiku agents.

## Why this matters to nom, precisely

**1. It names nom's A3 selection function as the highest-leverage object in the
system, and independently.** "What to store, retrieve, and present" is exactly
`compile-context-spec`'s selection parameter. The components Meta-Harness
searches over — *context selection rules, retrieval routing, memory curation* —
are the components nom made into `known-selections` and the route `selection`
field in A3 steps 2–3. nom arrived there from Bennett; they arrived there from
gradient-free search. That is convergent evidence, not corroboration by
authority.

**2. It refutes "more context is better" with numbers.** +7.7 points on 4× fewer
tokens is the empirical form of nom's `capacity-tests.ss` result (a bounded
projection renders identical bytes at 40 and 80 nodes). nom proved the prompt
*can* be bounded; Meta-Harness shows bounded is also *better*, not merely
cheaper.

**3. It supplies the missing half of nom's design: `r(τ,x)`.** nom's route
`selection` field is a *point*; Meta-Harness is a *search over that space*. nom
cannot search — not because it lacks a search loop, but because it has **no
evaluable objective over a trajectory**. Every nom measurement is a
*conformance* check (replay determinism, byte identity, capacity bounds), which
answers "did the harness do what it said" and never "was the outcome good".

**4. The Bennett reading is a warning, not a licence.** Meta-Harness's answer to
"which harness" is *search*, which is a large, specific mechanism. Adding an
agentic outer loop to nom would be adding machinery, i.e. moving the wrong way
along the razor. The weak move nom can take is narrower and is the precondition
for search anyway: **make trajectories scoreable**. A harness with a reward seam
permits every search strategy including none; a harness with a search loop and
no reward seam permits nothing.

**5. Their proposer works because its evidence is rich and replayable.** The
paper's own explanation for why it beats scalar-reward search is that the
proposer reads *raw traces*. nom's event log is a strictly better version of
that filesystem: byte-deterministic, replayable, receipted, causally ordered.
This is nom's structural advantage over Meta-Harness's own substrate, and it is
currently unexposed — there is no way to hand a nom session's trajectory to
anything as an evaluable object.

## Open questions this leaves

- Their harnesses are *readable transferable strategies*; nom's equivalent unit
  would be a named selection + route config. Is a nom route serialisable and
  shippable as an artifact? (It is a store entity today, not a document.)
- They report harness transfer across models. nom has never measured whether a
  route tuned on one provider holds on another, because it has no metric to
  measure it with.
