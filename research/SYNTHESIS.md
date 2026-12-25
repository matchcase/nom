# Synthesis: what the three papers change about nom's theory

Reading order: [`bennett-razor.md`](bennett-razor.md) (the razor, exactly),
[`meta-harness.md`](meta-harness.md), [`llm-as-a-verifier.md`](llm-as-a-verifier.md),
[`cordis-deepseek-harness.md`](cordis-deepseek-harness.md).

The three papers were read independently. They converge on one finding, and it
is not the finding any of them states.

---

## 1. The two-knob restatement — admissibility was never a second stage

`ARCHITECTURE.md` states nom's design criterion as **admissibility-then-weakness**:
first require the six properties of `AGENT.md`, then maximise weakness within
what remains. That two-stage form was adopted (commit `17362f2`) to escape a
degeneracy: unconstrained weakness appeared to select the empty hypothesis — a
bare evaluator and a disk.

Reading Definition 3 exactly dissolves the two stages:

    M_α = { l ∈ L_v : Z_{S_α} ∩ Z_l = D_α }

The membership condition is an **equality**. A model must permit *exactly* the
correct decisions on the observed situations. `h = ∅` has `Z_∅ = L_v`, so
`Z_{S_α} ∩ Z_∅ = Z_{S_α}`, which equals `D_α` only when every decision is
correct — i.e. only for a task that demands nothing. Bennett names the empty
hypothesis himself (fn. 10) and calls it *correct given no information*.

So there is no second stage to add. There are exactly **two knobs**, and
weakness is not one of them:

| knob | what it is | what it decides | where nom sets it |
|---|---|---|---|
| `v` | the vocabulary | what can be *said* at all | tool schemas, `known-selections`, route fields, the event/command algebra |
| `S_α` | the situations | what must come out *right* | — |

Given `v` and `S_α`, the weakest admissible harness is *determined*. Design
freedom lives entirely in the two knobs; "maximise weakness" is the consequence,
not the instruction.

**This is a simplification of nom's own criterion, and it is the razor applied
to nom's statement of the razor.** Admissibility is not a primitive; it is
`M_α`, and `AGENT.md`'s six properties are best read as *situations* — elements
of `S_α` — rather than as a separate constraint layer. The risk they guard
against is real but differently located: not degeneracy, but **an `S_α` written
too thin**, under which the bare evaluator is genuinely admissible.

---

## 2. The finding: nom's razor has been running open-loop

Look at the right-hand column of that table. **nom has no `S_α`.**

Every test nom runs — all 20 suites, 800-odd checks — certifies the harness
against *its own contract*:

| suite | what it certifies |
|---|---|
| `reducer`, `store`, `scaling` | replay is byte-deterministic; the log derives the state |
| `provider cache`, `context` | the stable prefix is byte-identical across turns |
| `capacity` | a bounded projection stays under the window |
| `provider conformance` | the adapter matches the declared wire contract |
| `policy`, `tools` | a proposal validates against its schema before execution |
| `architecture` | the scenarios reach the states the design says they reach |

Not one of them asks whether a decision **completed a task**. Under Definition 3
that is the only thing `M_α` membership means: membership requires knowing
`D_α`, the set of *correct* decisions. **nom has never computed `D_α`, so nom
has never computed `M_α`, so every claim nom has made about weakness has been a
claim about an unpopulated constraint set.**

This is not a claim that the tests are bad. Conformance is exactly what they
should certify and nom is unusually good at it. It is a claim about *what the
razor has been permitted to cut*. Weakness maximised subject to nothing is,
by Bennett's own footnote, the empty hypothesis; nom did not degenerate to it
only because `AGENT.md` was doing the job of `S_α` **informally, in prose, and
without a decision procedure**.

Three consequences that were previously mysterious now have one cause:

- **`TODO.md §2` has never been done.** "Benchmark capability axes — cost/task,
  wall-clock/task, end-to-end success" has sat undone across the whole project.
  Not from neglect: nom has no vocabulary in which "success" is a statement.
  It is `D_α`, and `D_α` is not expressible.
- **The BONE cluster was found by *reading arithmetic*, not by running.**
  `SUMMARY.md §5` records this as a virtue ("two of the last three findings cost
  nothing"). It is also a symptom: running produced no signal to read, because
  a nom run emits conformance events and no outcome.
- **`ASSUMPTIONS.md` A7 ("that work terminates with an answer") could not be
  dropped.** Dropping it requires distinguishing *stalled* from *unfinished*,
  which is a statement about trajectory quality, which is `D_α` again.

**The critique in `CRITIQUE.md` §5 — "by its own razor, nom is failing" — was
weaker than the truth. The defect is not that nom applied its razor and got the
fold subsystem wrong. It is that nom's razor has had nothing to cut against.**

### Correction, found while building the projection

The paragraph above is one entity too strong, and the correction sharpens it.
`verification` — states `pending running passed failed cancelled`, fields
`request work contract evidence reason` — *is* `D_α` for the request it names,
and it has been in `domain.sls` all along. nom could always state whether a
decision completed a task.

What was actually true: the verdict was **never projected** (no view of a
session reported it until `(verdicts …)` was added), it is **caller-supplied
and narrow** (it answers the question its contract asked and no other — and a
session with no contract does not yield *no verdict*, it yields `passed`; see
below), it is **never aggregated**
(one verdict per request, no measure across requests or sessions), and **no
suite treats it as a measure** — `runtime-tests` runs a contract to check that
the contract machinery works, which is a conformance claim about verification
rather than a claim about the work.

So the razor ran open-loop not because `D_α` was unstatable but because it was
stated, unprojected, unaggregated and unused. This makes the weakest repair
weaker still: the first move is not to add a way of judging, it is to *read
what is already recorded*. Aggregation across tasks — `TODO.md` §2's real
content — is what remains after that, and it is the part a per-request boolean
genuinely cannot supply on its own.

### Second correction, found while building the aggregate

The correction above still had one sentence too generous, and this is the one
that matters. "A session with no contract yields no verdict" is false, and the
truth is worse.

`make-default-verifier` answers `(verification-contract none)` — the default,
under `NOM_VERIFICATION=none` — with `(passed <artifact> explicitly-disabled)`.
The reducer takes `passed?` from `(eq? (car result) 'passed)`, so the
`verification` entity rests in **`passed`**. Every uncontracted request in
every store nom has ever written is, by state, a success.

This is the razor's own failure mode, in nom, at the seam the razor was
supposed to govern. `M_α = {l : Z_{S_α} ∩ Z_l = D_α}` is an equality; reading
`passed` off an uncontracted request asserts membership in `D_α` from an empty
observation. That is a maximally *specific* claim on no evidence — precisely
what "explanations should be no more specific than necessary" forbids. And the
error is not random: it inflates exactly when contracts are absent, so the
measure looks best on the population it knows least about, and *improves* when
verification is removed.

Bennett's Remark 1 gives the prior `2^{|Z_h|}/2^{|L_v|}` — weaker hypotheses
are exponentially more probable. `unjudged` is the weaker reading of the same
observation and it costs nothing to adopt: `explicitly-disabled` is already in
the reason field. `(nom ledger)` classifies on state *and* reason, keeps
`unjudged` as its own class, refuses to fold it into `passed`, and publishes
`judged` as a separate denominator so that no rate can be quoted without it.

The general lesson, which is the part worth carrying past nom: **a closed
vocabulary with no state for "not attempted" will launder absence into
whichever state is nearest.** nom's verification states are `pending running
passed failed cancelled` — none of them means *closed unchecked*, so the
runtime picked the least bad neighbour and the fact became invisible one layer
up. §4's horizon obligation says a closed vocabulary must publish what it made
unrepresentable; this is the cost of an unpublished one, and it is not that the
missing case cannot be said. It is that it gets said as something else.

---

## 3. Closing the loop, weakly

Meta-Harness and LLM-as-a-Verifier compose into exactly the missing piece.

Meta-Harness's objective is `H* = argmax_H E_{x,τ}[r(τ,x)]` — the harness *is*
the optimisation target, and the components it searches over (context selection
rules, retrieval routing, memory curation) are precisely the objects nom's A3
work turned into `known-selections` and the route `selection` field. Two
independent derivations of the same seam, one from Bennett and one from
gradient-free search.

LLM-as-a-Verifier supplies `r` with no training: `R(x,τ)` as an expectation over
score-token logprobs across criteria and repeats, calibrated (SNR 0.775 → 0.799
from `G=1` to `G=20`) and general (identical hyperparameters across coding,
robotics, medicine).

But **nom must not adopt either mechanism yet**, and the razor says why.

Meta-Harness's answer to "which harness" is an agentic outer search loop with a
population, a proposer and a Pareto frontier. That is a large, specific
mechanism; bolting it onto nom moves the wrong way along the razor. LaaV's
answer to "is this good" is a scoring policy with fixed criteria and a
tournament; adopting it as *authority* would let a 23%-error sensor (their own
worked case study) decide.

The weak move is the one both mechanisms *presuppose* and neither is:

> **Make the trajectory an evaluable artifact. Record outcomes as evidence.
> Decide nothing.**

A trajectory projection permits every downstream use — search, verification,
benchmarking, progress tracking, human review, none — and forbids none. A search
loop without an evaluable trajectory permits nothing. Under Prop. 1 that is not
a stylistic preference: the extension of "there is a `τ`" strictly contains the
extension of "there is a `τ` and a search over it".

And nom's `τ` is better than anyone's. LaaV scores a transcript and must *infer*
its three coding criteria from prose. nom's trajectory is a causally ordered,
receipted, byte-replayable event log in which those criteria are already
structural:

| LaaV criterion | inferred from text elsewhere | already structured in nom |
|---|---|---|
| specification | reread the prompt | frame + route + stimulus artifact |
| output | parse the final message | the terminal artifact and its kind |
| errors | grep for tracebacks | receipts, refusals, `driver-error`, budget events |

Meta-Harness's own explanation for beating scalar-reward search is that its
proposer reads *raw code, traces and prior failures* off a filesystem. nom's
event log is a strictly better version of that substrate — and it is currently
unexposed. There is no way to hand a nom session's trajectory to anything as an
object.

**This, not the fold, is nom's largest gap against the field.** The fold is a
defect cluster. This is a missing hemisphere.

---

## 4. The vocabulary horizon — the Apperception lesson's unrecorded second half

nom's documents quote the first half: the Apperception Engine generalises
because a tailored vocabulary makes only universally quantified, hence weak,
formulae expressible — weakness bought with a *strong* vocabulary. The next
sentence is the one nom has never recorded:

> "Obviously this can work well, but **only for the subset of possible tasks
> that the vocabulary is able to describe in this way (anything else will not be
> able to be represented as a universally quantified rule, and so will not be
> represented at all)**."

Every vocabulary choice silently deletes a region of task space, and **the
deletion is invisible from inside the vocabulary**. A tool schema with no way to
say "ask a human" does not handle that case badly; the case does not exist.
`known-selections` is a vocabulary: a task whose right prompt is neither
full-history nor recent nor retrieval nor summarized is not badly served, it is
unrepresentable.

Since knob `v` is one of only two, and since choosing it well is the whole
Apperception move, this yields a standing obligation nom does not discharge:

> **A closed vocabulary must publish its own horizon.** Whenever nom fixes a
> finite set of admissible symbols, it records what became inexpressible, so the
> deletion is a decision on the record rather than a blind spot.

Concretely: `known-selections`, `canonical-tool-schemas`, the closed entity
schemas in `domain.sls`, and the command/event algebra are all closed
vocabularies with no horizon statement. This is cheap to fix and it is the only
maintenance the razor's *first* knob requires.

---

## 5. Cordis confirms A2 from outside, and lends the weak form of dependency

`ASSUMPTIONS.md` A2 — "that the provider is a subsystem rather than an effect" —
is nom's own sharpest self-criticism, and until now it was speculative. Cordis
is the four-year-validated public instance of it: models, tools, skills,
sessions, sandboxes, storage, the UI **and the agent loop itself** are all one
thing, a component `𝔇_Γ × ℰ_Γ` (coeffect spec × effect function), ACTIVE iff its
effects are applied and `σ ⊨ d`.

A2's status changes: not a weakening nom might attempt, but a structure a
competitor ships. And the extension nom forbids by keeping the provider special
is concrete — nom cannot answer a model call with a human, a cache, a fixture,
or a second nom.

But nom should take only half. Cordis's inverse `φ` is a closure in a process;
when the process dies the ability to unwind dies with it. nom's inverse is a
durable receipted event, which is why nom reconciles an in-doubt provider call
across a crash and Cordis cannot. Durability is a *specific* commitment, but it
is required by `AGENT.md`, so it survives the razor where "the provider is
special" does not.

The half worth taking is **the coeffect discipline**: a component declares what
it needs; it activates only when the need is satisfied; it deactivates when the
need is withdrawn. Applied at nom's actual seam, that is:

> **A selection declares what it requires of the store and the route. A route is
> admissible only if its selection's requirements are satisfiable.**

This is not new machinery — it is the *generalisation of machinery nom already
has*. `validate-provider-capacity!` is exactly one hard-coded instance: a
fold-specific arithmetic check that refuses a route that cannot meet the split
window. BONE-18 was a route that could never satisfy its selection's
requirements, shipped for weeks because the requirement was implicit in the
arithmetic instead of declared. Under the coeffect form, BONE-18 is a *static*
refusal, and the fold-specific check is deleted along with the fold.

---

## 6. What this changes about the plan

`CRITIQUE.md` §7's four-item plan stands, but its ordering was set before this
reading and the ordering is wrong. Revised:

0. **Make the trajectory an evaluable artifact** (§3). New, and first.
   Everything else — benchmarking, verification, search, progress, transfer
   measurement — is downstream of it, and it is the weakest single change
   available: a pure projection that forbids nothing.
1. **Publish vocabulary horizons** (§4). Cheap, and it is the only upkeep the
   `v` knob demands.
2. **Selection requirements as coeffects** (§5). Generalises
   `validate-provider-capacity!`; makes BONE-18's class statically refusable;
   a precondition for demoting `selection-summarized` honestly, since that
   selection *requires a summary node* and nothing currently says so.
3. **Execute A3 steps 5–6 — delete the fold** (unchanged, still the largest
   committed deletion, now with a coeffect to state what `selection-summarized`
   needs).
4. **Record verifier scores as evidence** (§3). After 0; never as authority.
   **Done**: the `assessment` entity kind — an immutable after-the-fact
   judgement with a judge, opaque criteria/score data, and the head-sequence
   pinning which trajectory prefix was judged. Recorded by command
   (`nom assess`), read by projection (`nom assessments`), consulted by
   nothing; the entity-kind horizon's class (2) moved with it. What this
   deliberately does not include is any *caller* of a live verifier: wiring a
   model into the judge seat is an operator's or a driver's choice, made
   outside the store, and the record is indifferent to who sat there.
5. Sandbox isolation, refinement-typed tools, revisable
   memory — unchanged from `CRITIQUE.md` §6–7.

## 7. The one-paragraph version

nom's design criterion had a stage too many and a knob too few. Admissibility is
not a gate in front of the razor, it is the razor's own `M_α`; there are exactly
two design knobs, the vocabulary `v` and the situations `S_α`, and nom has never
written down the second. That is why "benchmark capability axes" has never been
done, why the BONE defects had to be found by reading arithmetic, and why A7
could not be dropped: nom can certify that it does what it says, and cannot
state what it is for. Meta-Harness names the harness itself as the object to
optimise and names nom's own selection seam as its content; LLM-as-a-Verifier
supplies a training-free score over trajectories; Cordis ships nom's own A2 as a
four-year-old production system. The move all three presuppose, and none is, is
the weakest one: **make the trajectory an object, record outcomes as evidence,
and decide nothing yet.**
