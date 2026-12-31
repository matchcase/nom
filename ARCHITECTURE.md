# Architecture

This document specifies the target architecture of `nom` in the weakest terms
that still exclude non-agents. Where the current implementation differs from
this target, this document states the architectural intent.

---

## 1. The principle

**nom is to other agent harnesses what continuations and higher-order functions
are to plain loops.**

Conventional harnesses hardcode a single loop: prompt, model, tool, append,
repeat. Control flow is fixed, transcripts stay flat and grow without bound,
and every capability beyond "keep going" (retry, branching, speculation,
backtracking, human approval) must be bolted on as a special case.

`nom` makes control flow a first-class, durable, inspectable value. Everything
else follows from taking that seriously.

## 2. Requirements and design criterion

An **agent** is a computation that interleaves acting on and observing a world
it neither controls nor fully observes. Six properties follow necessarily from
that definition, and any admissible architecture must express all six without
modifying its core:

1. **Suspension:** the world answers on its own schedule, so in-progress
   computation state must persist as data rather than living only on a host
   call stack.
2. **History-dependence:** the world is partially observed, so the durable
   record of what was asked and returned (not merely a prose summary) is ground
   truth.
3. **Fallibility:** acting under partial observation produces mistakes, so
   returning to an earlier state and continuing differently must be
   expressible.
4. **Irreversibility:** actions and observations cannot always be undone, so
   returning to an earlier computation state does not rewind the world.
5. **Boundedness:** time, money, and context are finite, so choosing what work
   advances next cannot be hardcoded by the core.
6. **Non-closure:** the computation must defer questions to external answerers
   (a model, human, cache, sensor, or program) that are substitutable without
   changing the asking program.

This constraint excludes a pure function, a batch pipeline, a fixed model-tool
loop, and a bare evaluator with a disk. At the same time, it deliberately avoids
baking domain-specific assumptions (language models, tools, goals, humans,
turns, or sessions) into the core substrate.

> **Design criterion:** an architecture is admissible only if every computation
> satisfying properties 1 through 6 is expressible on it without modifying its
> core. Among admissible architectures, prefer the weakest: the one asserting
> least about what an agent is (Bennett's Razor, arXiv:2301.12987).

### 2a. The two design knobs

In Bennett's formalism (Definition 3), the set of admissible models for a task
`α = ⟨S_α, D_α, M_α⟩` over vocabulary `v` is defined by an equality:

```text
M_α = { l ∈ L_v : Z_{S_α} ∩ Z_l = D_α }
```

Because membership requires permitting *exact* correct decisions on observed
situations `S_α`, the empty hypothesis (`h = ∅`) is already excluded whenever a
task demands anything non-trivial. Design freedom therefore lives in exactly
**two knobs**:

| Knob | Meaning | What it decides | Where `nom` sets it |
|---|---|---|---|
| `v` | the vocabulary | what can be represented at all | tool schemas, `known-selections`, route fields, event and command algebras |
| `S_α` | the situations | what must come out right | task verification contracts and behavioral requirements |

Given `v` and `S_α`, the weakest admissible architecture is determined. Two
standing obligations follow:

- **The `S_α` obligation:** conformance tests alone only verify that the
  runtime obeys its own rules. Closing the loop requires grounding `S_α` in
  verifiable task outcomes rather than treating internal consistency as
  sufficiency.
- **The `v` obligation (published horizons):** a closed vocabulary deletes a
  region of task space, and that deletion is invisible from inside the
  vocabulary. Whenever `nom` fixes a finite symbol set, it publishes an
  explicit **horizon** recording what became inexpressible, guarded by
  cardinality tests so vocabulary growth is always deliberate.

Weakness is a property of *extension* (what can be built without modifying the
core), not code form. Line counts and module counts are engineering
defect-density evidence, not razor evidence. Three corollaries follow:

- **Shortest is the path; weakest is the destination.** Given admissibility,
  avoid adding commitments beyond what the requirements force.
- **Small is not weak.** Removing concurrency produces a smaller core that
  expresses fewer architectures. Where size and extension conflict, extension
  wins.
- **Usefulness is not the ranking criterion.** Optimizing for immediate
  feature lists accretes specificity; broad usefulness follows from a faithful,
  general substrate.

The practical test of the architecture is **how many distinct agent
architectures can be expressed without modifying the core.**

## 3. The root

> **nom is an interpreter for computations that perform effects, in which
> continuations are durable data and effects are given meaning by handlers.**

Domain concepts such as *agent*, *model*, or *session* do not belong in this
statement. `nom` is a general effectful evaluator; an agent is a program that
runs on it.

## 4. The core

Four concepts sit at the object level over a small, closed host boundary:

1. **A small interpreted expression language.** Interpreted rather than
   compiled to host stack frames, so in-progress state is inspectable data.
2. **`perform`:** raise a request over an open effect signature.
3. **`handle`:** install an interpretation for selected requests, receiving the
   suspended continuation as a first-class value.
4. **A durable, addressable store** of computation states and evidence.

A **continuation** is `(expression, environment, handler stack)`. It is
ordinary serializable, addressable data that can be stored and re-invoked
across process restarts.

### 4.1 Closed host boundary, open channels

A handler is a value in the expression language and cannot directly open a
socket or spawn a subprocess. The core is therefore **open at the object level
and closed at the host level**, exposing three fixed **host primitives**:

- read an address from the store;
- extend the store;
- transmit a request to a host **channel** and suspend until it answers.

Everything external (HTTP providers, subprocesses, filesystems, clocks,
randomness, other runtimes) is a **channel adapter** registered outside the
core and referenced by address rather than closure. Referring to adapters by
address keeps continuations serializable. Adding a capability means registering
an adapter, not extending the core.

### 4.2 Multi-shot resumption

**A captured continuation may be resumed any number of times.** Multi-shot
resumption is a core architectural property, not a later add-on: it dictates
immutable captured environments, persistent store structures shared by address,
and handler stacks restored rather than destructively mutated on re-entry.
Without it, fallibility collapses to starting over from scratch.

In the current runtime, multi-shot resumption is realized at the context layer
by `fork`:

- A frame (`lineage`) is a *position* in the context-node parent chain rather
  than a mutable set of nodes, so a frame rooted at an existing node inherits
  the exact prefix up to that node and nothing after it.
- Frames are identified by `(position, invocation)` rather than position alone,
  so two forks at the same node create two independent futures from one stored
  past.
- Separating a node's **parent** from the compare-and-swap head expected by its
  frame allows a fork's first node to branch off an existing point cleanly.

### 4.3 Handler state under resumption

Resuming a continuation twice raises a semantic choice: should state such as a
budget consumed in one branch count against another? The core makes **both
disciplines expressible** by offering two storage locations to handlers:

- **Handler bindings**, captured with the continuation, giving each resumed
  branch its own branch-local copy.
- **The store**, reached through host primitives and not captured, giving all
  branches a single shared value.

`fork` applies the shared-store discipline to authority: forking rewinds
**context**, not **authority state**. Spent single-use authorizations remain
spent across all branches, preventing replay-based authority resurrection.

### 4.4 Capability-based authority

If any program could install arbitrary handlers, policy and approval guarantees
would be advisory. **The right to interpret an effect is a capability.**
Installing `handle` for effect `E` requires holding `E`'s capability. The
outermost handler stack is installed by the host; any handler running a
sub-computation may delegate the capabilities it holds, or fewer, and never
more. Policy over who holds what stays outside the core.

### 4.5 Free structure over an open signature

A fixed vocabulary of control operators turns every new orchestration pattern
into a core change. A free structure over an open effect signature imposes no
equations beyond those forced by its shape, preserving the widest possible
space of handler interpretations. (Freeness is initiality, a structural
property that keeps interpretations open rather than an identity with extension
cardinality.)

The eliminator `handle` itself still leaves an equational design choice between
deep and shallow handlers, recorded in Section 10.

### 4.6 Why not applicative or selective

Applicative or selective formulations expose computation structure statically,
which simplifies scheduling and cost estimation, but they assert that future
effects are knowable before prior observations arrive. That violates
history-dependence (Section 2, property 2). Representing continuations as data
preserves inspectability without restricting dynamic control flow.

### 4.7 Interpretation versus whole-program defunctionalization

Defunctionalizing a continuation-passing program yields an abstract machine
(such as a CEK machine) whose control frames form a finite enumeration. An
interpreted core does not eliminate enumeration; it moves it down one level.

Defunctionalizing the *object program* enumerates that program's closures,
requiring whole-program transformation whenever the program changes.
Defunctionalizing the *interpreter* enumerates only the interpreter's fixed
metalevel frame kinds, leaving the object-level effect and handler space open.

## 5. Admissibility

Each of the six necessary agent properties from Section 2 maps to a concrete
core mechanism:

| Required property | Core mechanism | Consequence if removed |
|---|---|---|
| 1. Suspension | continuation as `(expression, environment, handler stack)`; `perform` suspends | in-progress state lives on a host stack and cannot outlive the process |
| 2. History-dependence | durable, append-only store as ground truth | knowledge collapses into an unauditable summary |
| 3. Fallibility | multi-shot resumption (Section 4.2), realized via `fork` | the only response to a mistake is restarting from zero |
| 4. Irreversibility | declared effect disciplines and isolation (Section 6) | branching silently repeats irreversible side effects |
| 5. Boundedness | scheduling as a handler over plural live heads (Section 7) | work ordering is hardcoded by the core |
| 6. Non-closure | `perform` over an open signature; channels addressed externally (Section 4.1) | answerers are fixed by the core |

## 6. The world

The store is immutable and append-only; the external world is neither.

> **Re-invoking a frame containing an effect does not re-decide it; it re-does
> it.**

Because multi-shot resumption makes re-invocation ordinary, the tension between
first-class control and external side effects must be handled structurally.
**Every effect declares a discipline:**

- **Replayable:** performing it again equals performing it once (pure reads of
  immutable data, deterministic computation).
- **Compensable:** declares an explicit inverse effect with its own discipline.
- **Isolable:** confined to a world state that a branch can mount or copy
  independently.

An effect without one of these is **irreversible**. The core guarantees that
every effect's discipline is recorded and visible so a handler resuming across
it must explicitly refuse, compensate, isolate, or proceed knowingly.

Compare-and-swap (preconditions on prior observed state) is a valuable way to
construct replayable or safe effects where the domain supports it (such as
versioned files), but not every external action (sending email, charging a
card, running a subprocess) has a prior-state hash. Similarly, workspace
isolation via Git trees is a concrete domain mechanism with an explicit
boundary: separate mounts do not isolate external filesystems, network ports,
or outside databases, and every adapter must state its exact containment
boundary honestly.

## 7. What is policy

Concepts that conventional harnesses hardcode as core primitives belong in
programs, effects, or handlers:

| Conventional primitive | Role in `nom` |
|---|---|
| agent | a program |
| session, turn, message | client conventions |
| model / provider | an effect |
| tool | an effect |
| user | a handler that answers asynchronously |
| prompt / context | projected by a handler from the store via a selection parameter |
| budget | a handler that refuses (Section 4.3) |
| approval | a handler that suspends while holding a capability (Section 4.4) |
| retry, backtracking, speculation, debate | handlers over resumption (Section 8) |
| scheduler / strategy | a handler choosing among live heads |

Because prompts are computed per invocation as projections over the store,
context compaction is not a separate core subsystem: selection (full history,
recency window, retrieval, or summarized views over raw provenance) is a
parameter of the projection.

## 8. Worked example: control strategies from one `ask` effect

Branching strategies do not need special syntax inside an agent program. Every
agent program already performs an external deferral: **the oracle call `ask`**.
A handler for `ask` receives the continuation and determines the entire search
or orchestration strategy:

- **Standard loop:** resume once with the returned answer.
- **Retry and backtracking:** resume once, and on failure re-invoke an earlier
  `ask` continuation with a different answer or feedback.
- **Speculation:** resume multiple times against candidate answers in parallel
  and keep the first verified completion.
- **Debate:** resume multiple times against distinct channels and pass their
  disagreement into a subsequent `ask`.
- **Human in the loop:** store the continuation durably and resume it when a
  person responds.
- **Tree search:** record continuations as live heads for a scheduler handler
  to prioritize.

All six run the *same unmodified program* with no branching primitives baked
into the program itself. Multi-shot resumption at deferral points provides the
foundation; concurrent speculation additionally depends on concurrency and
cancellation semantics (Sections 6 and 10).

## 9. Acceptance tests

The target architecture fails if any of the following breaks:

1. **Extension:** backtracking, speculation, debate, human-in-the-loop
   approval, and long-running monitors are expressible as handlers over `ask`
   with zero changes to the core.
2. **Multi-shot with authority:** a program with no branching constructs yields
   a linear trace under one `ask` handler and a branching tree under another,
   and cannot install either handler without holding its capability.
3. **Durability:** a continuation is captured, serialized, survives process
   termination, and is reloaded and resumed twice; every effect crossed by the
   second resumption is replayed, compensated, isolated, or explicitly refused
   according to its declared discipline, and that decision is recorded.
4. **Substitution:** replacing a model with a human, a decision cache, a test
   fixture, or another model is a channel swap that leaves the program
   untouched.
5. **Structure:** the core specification can be stated without domain terms
   (*model*, *tool*, *goal*, *human*, *turn*, *session*), and the three host
   primitives of Section 4.1 remain unchanged.

## 10. Deliberately undecided

Open choices kept explicit so future commitments are recognized as choices:

- **Expression language:** concrete syntax, static vs dynamic typing, and
  whether effect signatures are checked statically or dynamically.
- **Deep vs shallow handlers:** whether resuming a continuation re-wraps the
  handler (Section 4.5), affecting recursive handler semantics.
- **Concurrency:** whether concurrent advancement and cancellation are
  expressed as handlers or provided by the interpreter.
- **Environment sharing:** structural sharing and addressing discipline for
  large captured environments.
- **Handler composition:** ordering semantics when multiple handlers intercept
  overlapping signatures.
- **Capability granularity:** whether capabilities are scoped per effect, per
  channel, or more finely.
- **Interpretation overhead:** measuring whether interpretation cost matters
  under external-latency-dominated workloads.

## 11. Standing method

- When defect effort concentrates in one subsystem, treat it as an
  architectural signal rather than an endless bug queue.
- Derive numerical bounds rather than choosing arbitrary constants; arbitrary
  constants silently carve valid models out of the design space.
- Treat prompts as addressed data referenced by programs, not prose hardcoded
  into core logic.
- Use verification as evidence of faithfulness to a specification, not as a
  substitute for architectural judgment.
- Any claim that a design is weaker must state what commitment it drops; any
  claim that it is smaller must show it did not sacrifice extension.
