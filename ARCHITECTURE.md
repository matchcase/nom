# Architecture

This document states what nom is, in the weakest terms that still say
something. It is a specification of a target, not a description of the current
codebase. Where the two disagree, this document is the intent.

It has two companions and is subordinate to both:

- `AGENT.md` states what an agent is. It is logically prior: this document is a
  hypothesis, and that document is what the hypothesis must remain a model of.
  Nothing here may weaken past the point where §2.1–§2.6 of that document stop
  being expressible.
- `ASSUMPTIONS.md` traces what the previous design assumed and what each
  assumption hid. It is the excavation this specification answers.

This is a rewrite. The first draft (commit `31836f9`) was reviewed and found to
have four fatal defects and ten serious ones; every section below either repairs
one or exists because of one. The defects are named where they were fixed, so
that the repairs are auditable rather than merely present.

---

## 1. The principle

**nom is to other agent harnesses what continuations and higher-order functions
are to plain loops.**

Other harnesses bake the loop in — prompt, model, tool, append, repeat. Control
flow is fixed, so the transcript is flat and grows without bound, and every
capability beyond "keep going" (retry, branch, speculate, backtrack, ask a
human) has to be added as a special case.

nom makes control flow a first-class, durable, inspectable value. Everything
else follows from taking that seriously.

## 2. The criterion

The first draft stated the criterion as "a harness should be no more specific
than necessary" and stopped. That is half of Bennett's Razor and the wrong
half: unconstrained maximisation of weakness selects the empty hypothesis, and
the reviewer was right that nothing in the draft could refuse it. The paper's
Definition 8 maximises weakness **subject to modelling the observed task**. The
constraint is not optional; it is what makes the criterion a criterion.

`AGENT.md` supplies the constraint. So:

> **An architecture is admissible only if every computation satisfying
> `AGENT.md` §1–§2 is expressible on it without modifying its core. Among
> admissible architectures, prefer the weakest — the one asserting least about
> what an agent is.**

Both halves are load-bearing. Weakness without admissibility selects a bare
evaluator with a disk. Admissibility without weakness selects whatever we
happen to be building this year.

### 2a. The two knobs — admissibility is not a second stage

A later close reading of the paper (`research/bennett-razor.md`) shows the
two-stage form above is *correct in effect and one stage too many*. Definition 3
reads

    M_α = { l ∈ L_v : Z_{S_α} ∩ Z_l = D_α }

and the membership condition is an **equality**: a model must permit exactly the
correct decisions on the observed situations. `h = ∅` has `Z_∅ = L_v`, so
`Z_{S_α} ∩ Z_∅ = Z_{S_α}`, which equals `D_α` only for a task that demands
nothing. Bennett names the empty hypothesis himself (fn. 10) and calls it
*correct given no information*. The degeneracy is therefore excluded by `M_α`,
not by anything bolted in front of it.

So there are exactly **two design knobs**, and weakness is not one of them:

| knob | what it is | what it decides | where nom sets it |
|---|---|---|---|
| `v` | the vocabulary | what can be *said* at all | tool schemas, `known-selections`, route fields, the event/command algebra |
| `S_α` | the situations | what must come out *right* | — |

Given `v` and `S_α`, the weakest admissible architecture is *determined*.
Design freedom lives entirely in the two knobs; "prefer the weakest" is the
consequence, not the instruction. The statement above survives as an operational
restatement, with `AGENT.md`'s six properties read as **elements of `S_α`**
rather than as a separate constraint layer.

Two obligations follow, and nom discharges neither today.

**The `S_α` obligation.** The empty column in that table is not a formatting
gap. nom has never written down `S_α`, so it has never computed `M_α`, so every
claim it has made about weakness has been a claim about an unpopulated
constraint set. Every nom suite certifies *conformance* — that the harness does
what nom said it does — and none certifies that a decision **completed a task**.
This is `ASSUMPTIONS.md` A10, and it is the root assumption: the razor has been
running open-loop. See `research/SYNTHESIS.md` §2.

**The `v` obligation.** The Apperception remark has a second half:

> "Obviously this can work well, but only for the subset of possible tasks that
> the vocabulary is able to describe in this way (anything else will not be able
> to be represented as a universally quantified rule, and so will not be
> represented at all)."

A vocabulary deletes a region of task space, and the deletion is invisible from
inside the vocabulary. Since `v` is one of only two knobs, **a closed vocabulary
must publish its own horizon**: whenever nom fixes a finite set of admissible
symbols, it records what thereby became inexpressible, so the deletion is a
decision on the record rather than a blind spot.

**A note on evidence.** Weakness "is a consequence of extension, not form"
— Bennett is explicit that a simple statement need not be weak. Line counts,
module counts and grep counts are therefore *defect-density* evidence, which is
good engineering argument and **not** razor argument. Both kinds appear below;
they are labelled.

Three corollaries govern every decision below.

**Shortest is the path; weakest is the destination.** Given admissibility, the
shortest implementation is the one adding no commitment beyond it. Every line
past that is an assertion about what an agent is.

**Small is not weak.** These come apart, and the first draft conflated them. A
core without concurrency is *smaller* and expresses *fewer* architectures. The
quantity being maximised is the extension — what can be built without touching
the core — and code size is only a heuristic for it. Where they conflict, the
extension wins, and any appeal to smallness must show that the deleted
mechanism was not carrying extension.

**Usefulness is never the ranking criterion.** Chasing usefulness is how a
system accretes specificity, and a specific system is useful only for what was
foreseen. Usefulness follows from faithful implementation, often in forms that
were not on any feature list.

The practical measure of success: **how many distinct agent architectures are
expressible without modifying the core.**

## 3. The root

> **nom is an interpreter for computations that perform effects, in which
> continuations are durable data and effects are given meaning by handlers.**

The word *agent* does not appear, and must not. nom is not a coding agent that
could be generalised. It is a general evaluator, and an agent is a program that
runs on it.

## 4. The core

Four things at the object level, and a closed boundary underneath them.

1. **A small interpreted expression language.** Interpreted, not compiled, so
   that the state of an in-progress computation is data rather than a host stack
   frame.
2. **`perform`** — raise a request. The core does not know what requests exist;
   the signature is open.
3. **`handle`** — install an interpretation for some requests, receiving the
   continuation as a value.
4. **A store** of computation states, addressable and durable.

A **continuation** is `(expression, environment, handler stack)`. It is
ordinary data: serializable, addressable, storable, and re-invocable across
process restarts.

### 4.1 What is closed

The draft claimed an open signature and left the bottom unnamed, which is
incoherent: a handler is a value in the expression language, so it cannot itself
open a socket. Something must, and that something is not a program.

The core is **open at the object level and closed at the host level.** There is
a fixed, small set of **host primitives** — the operations the interpreter
performs that are not expressible as programs:

- read an address from the store
- extend the store
- transmit a request to a host **channel** and suspend until it answers

Everything else — HTTP, subprocess, filesystem, clock, randomness, another nom
— is a **channel adapter**: host code, registered under an address, outside the
core, and never captured inside a continuation. A continuation refers to an
adapter by address, not by closure, which is exactly what keeps continuations
serializable.

This is a real commitment and it should be stated as one rather than hidden:
**the set of host primitives is closed; the set of channels is open.** Adding a
capability means registering an adapter, not extending the core. Changing the
three primitives is a change to the architecture, and acceptance test 5 exists
to detect it.

### 4.2 Multi-shot resumption is a core property

The draft deferred this to "undecided". That was wrong: whether a continuation
may be resumed more than once constrains the expression language (no
destructive mutation of captured environments), the store (persistent
structures, sharing by address), and the handler stack (re-entry must restore,
not resume). It cannot be decided later without rebuilding all three.

**A captured continuation may be resumed any number of times.** This is the
mechanism `AGENT.md` §2.3 forces, and without it §2.3 is unimplementable — an
architecture in which the only response to a mistake is to start over does not
host agents.

Consequences, stated so they are not rediscovered as bugs:

- Environments are immutable. Mutable state is an effect, not a binding.
- Resumption restores the handler stack as captured. It does not rewind the
  world; see §6.

**Realised as `fork`.** Until it existed, this section was a promise: nom could
resume only the frontier. `recover` re-invokes the latest continuation after a
crash, which is single-shot resumption of one particular continuation, and
nothing could take an older one and invoke it with a different successor. That
gap is the whole distance between having a stack and having continuations.

`fork-context NODE ...` opens work at a node rather than at the frontier. It
needed no new mechanism, because both halves were already here:

- A frame (`lineage`) is a *position* in the context-node parent chain rather
  than a set of nodes, so a frame rooted at an existing node inherits the
  record up to that node and nothing after it. That is the capture.
- A frame is named by `(position, invocation)`, not by position. Two forks at
  one node are two frames, which is multi-shot resumption of one continuation
  and the thing a stack cannot express.

The one thing it required was separating two ideas that every other frame makes
equal: a node's **parent**, and the head its frame's compare-and-swap expects.
A fork's first node hangs off the fork point in a frame whose head is still
`#f`.

### 4.3 Handler state under resumption

Resuming twice raises a question with no neutral answer: does a budget
consumed in one branch count against the other? This is the ordering of state
and nondeterminism, and it is a genuine choice, not an oversight.

The core does not make it. It makes **both expressible**, because it provides
two places for a handler to keep state:

- **In its own bindings**, which are captured with the continuation. Resuming
  twice gives each branch its own copy. Budgets kept here are branch-local.
- **In the store**, which is reachable through a host primitive and is not
  captured. Resuming twice sees one shared value. Budgets kept here are global.

A handler chooses by where it writes. That is the weakest available answer: the
architecture asserts only that both disciplines exist, and the choice sits in
the handler where the policy already lives.

`fork` answers it for authority by writing to the store: a fork rewinds the
CONTEXT and not the STATE. Every authorization keeps the state it already had,
so a spent single-use authorization stays spent in both branches. Implemented
the obvious other way -- "replay to sequence N and continue" -- it would have
resurrected spent authority, which is why `a-fork-does-not-resurrect-spent-
authority` is pinned rather than assumed.

### 4.4 Authority

The draft had no authority model, so a program could install its own approval
handler and approve itself. That defect is structural, not a hardening detail:
if `handle` is unrestricted, every guarantee expressed as a handler is
advisory.

**The right to interpret an effect is a capability.** `handle` for effect `E`
requires holding `E`'s capability. The outermost handler stack is installed by
the host and by no program. A handler running a sub-computation may pass on the
capabilities it holds, or fewer, and never more.

The core defines only that `handle` consumes a capability and that delegation is
downward. It defines no policy — who holds what, and what is granted to a
sub-computation, are handler decisions.

### 4.5 Why not a fixed set of control operators

A closed vocabulary of continuation kinds makes every new capability a change to
the core. A complete combinator basis (suspend / resume / fork / return /
sequence) is better but still enumerates: it fixes the algebra and gives `fork`
one meaning.

A free structure over an open signature imposes no equations beyond those the
shape forces, so every consistent interpretation of the signature remains
available. Note precisely what this does and does not claim. Freeness is
**initiality** — a unique homomorphism *out* to any interpretation — and the
draft's identification of that with Bennett's extension cardinality was an
equivocation. The correct statement is narrower and sufficient: *a free
structure maximises the space of interpretations by imposing no equations of its
own*, which is the property the criterion wants, obtained for a structural
reason rather than by naming it weakness.

So the core does not choose the control operators; handlers define them.

The equational commitment the free structure does **not** settle is `handle`
itself. `handle` is the eliminator, not an operation of the signature, and
whether it is deep or shallow — whether a handler re-wraps the continuation it
resumes — is an unmade choice. §9 records it as such.

### 4.6 Why not applicative or selective

Staying in the applicative/selective range makes the shape of a computation
statically visible, which is genuinely useful for scheduling and cost
estimation. It buys that by asserting the shape is knowable in advance, which
excludes every computation whose future effects depend on results not yet
received — that is, everything `AGENT.md` §2.2 describes. Smaller extension,
stronger hypothesis, inadmissible.

Representing continuations as data buys the same inspectability and costs
nothing from the extension. It is a representation choice, not a restriction.

### 4.7 Why an interpreter rather than defunctionalization

The draft argued that defunctionalization "readmits the closed set" and that an
interpreter "is the only version that survives a process restart." Both claims
are wrong, and the honest argument is a trade, not a denial.

Defunctionalizing a program in continuation-passing style — Reynolds'
transformation, Danvy's functional correspondence — yields an abstract machine
whose control stack *is* the defunctionalized continuation. A CEK machine is
that machine. **nom's interpreter is a defunctionalized machine**, and its
frame kinds are an enumeration. The enumeration is not avoided. It is moved.

The trade: defunctionalizing the *object program* enumerates that program's
closures, so the vocabulary changes whenever a program does, and it is a
whole-program transformation. Defunctionalizing the *interpreter* enumerates
only the interpreter's own frame kinds — a fixed metalevel vocabulary,
finite, small, and independent of every program written on it. The object level
stays open because the enumeration sits one level below it.

That is a good trade and it is the reason for the choice. It is not an escape
from enumeration, and claiming otherwise would hide exactly the kind of
commitment §9 says to name.

## 5. Admissibility

`AGENT.md` §2 states six properties any agent must have. Admissibility is the
claim that each is expressible here without core modification. The mechanism is
named for each, so that the claim can be attacked.

| `AGENT.md` requires | Mechanism | If removed |
|---|---|---|
| 2.1 Suspension | continuation as `(expression, environment, handler stack)`; `perform` suspends | in-progress state is a host stack frame and cannot outlive the process |
| 2.2 History-dependence | the store is durable, append-only, and is the ground truth | knowledge becomes a summary and is unauditable |
| 2.3 Fallibility | multi-shot resumption (§4.2), reached by `fork` | the only response to a mistake is to start over |
| 2.4 Irreversibility | effect disciplines and isolation (§6) | branching silently re-does irreversible work |
| 2.5 Boundedness | scheduling is a handler over plural live heads (§7) | order of work is fixed by the core |
| 2.6 Non-closure | `perform` over an open signature; channels by address (§4.1) | what may answer is fixed by the core |

Every row is a proof obligation. A mechanism that turns out not to support its
row is a defect in this document, not in the requirement.

## 6. The world

The store is immutable and append-only; the world is neither, and every unsound
thing in agent systems lives on that seam.

The governing fact, and the sharpest thing the first draft contained:

> **Re-invoking a frame containing an effect does not re-decide it, it re-does
> it.**

First-class control and irreversible effects are in direct tension, and the
tension is only invisible while nothing is ever invoked twice. §4.2 makes
re-invocation ordinary, so the tension is now permanent and must be structural.

**Every effect declares a discipline.** Three exist:

- **Replayable** — performing it again is performing it once. Reads of
  immutable data; pure computation.
- **Compensable** — it declares an inverse, and the inverse is itself an
  effect with a discipline.
- **Isolable** — it is confined to a world that a branch can be given its own
  copy of.

An effect with none of these is **irreversible**, and the core's only obligation
is that the discipline is *recorded and visible*: a handler asked to resume past
an irreversible effect can refuse, compensate, isolate, or proceed knowingly.
It may not proceed unknowingly.

Compare-and-swap — an effect carrying a precondition on what was observed — is
one way to build the replayable discipline, and a good one where the domain
supports it. The draft elevated it to *the* definition of an effect on the
world, which is too strong: sending mail, charging a card, and starting a
subprocess have no prior-state hash to assert. CAS is a discipline available in
some domains, not the shape of interaction with the world.

**On isolation.** A version-controlled workspace is a real isolation mechanism
and is already present in nom's effect domain, which is what `ASSUMPTIONS.md`
A6 found. It is also weaker than the draft implied: branches of a repository
share a working tree, a filesystem outside it, network ports, and any database
the program touches. Isolation is a property of a *domain*, established by that
domain's adapter, and its boundary must be stated. "It is a git repository" is
the beginning of an isolation argument, not the end of one.

## 7. What is policy

Every item here was structure in the previous design and is policy here.

| Not a primitive | What it is instead |
|---|---|
| agent | a program |
| session, turn, message | conventions of one client |
| model / provider | an effect |
| tool | an effect |
| user | a handler that answers slowly |
| prompt / context | computed by a handler from the store |
| budget | a handler that refuses (§4.3) |
| approval | a handler that suspends, holding a capability (§4.4) |
| retry, backtracking, speculation, debate | handlers over resumption (§8) |
| scheduler / strategy | a handler choosing among live heads |

The draft also listed *fold / compaction* as "a handler that rewrites a request
before passing it on". That row is deleted: it contradicts the row above it. If
the prompt is computed per invocation from the store, there is no accumulated
object to compact, and reintroducing a rewriter reintroduces the subsystem
`ASSUMPTIONS.md` A3 deletes. Selection is a parameter of the projection.

## 8. The worked example

The draft's example — nondeterminism as `choose : [a] → a`, given four meanings
by four handlers — does not work, and the reasons are worth keeping because
each is a constraint on any replacement. Backtracking needs a `fail` the
signature did not have; speculation needs concurrency and cancellation;
debate needs sub-computations, an oracle signature, and a way to combine
results; `[a] → a` carries no scores, so best-first is inexpressible; and a
handler cannot introduce a choice point a program did not write.

The last point is the important one, and it inverts the example. The branching
that matters is not something a program requests. It is something a handler
does at a point every agent program already has: **the oracle call.**

An agent program performs `ask` and uses the answer. That is `AGENT.md` §2.6
and it is unavoidable. A handler for `ask` receives the continuation, and what
it does with it is the entire strategy:

- resume once with the answer — the agent loop every other harness hardcodes
- resume once, and on failure resume the *previous* `ask`'s continuation
  differently — retry and backtracking
- resume several times with several answers, take the first to finish —
  speculation
- resume several times against different channels and resume a further `ask`
  with their disagreement — debate
- store the continuation and resume it when a person replies — human in the
  loop
- never resume, and record the continuation as a live head for a scheduler —
  search

*The same program. No branching vocabulary in it. No modification.* The
capability that makes all of it available is one: multi-shot resumption at the
point of deferral, which is why §4.2 is core and not deferred.

What this example still needs, and does not hide: resuming several times
against several channels requires concurrency (§9), and taking the first
requires cancellation of the others, which is an effect discipline question
(§6).

## 9. Acceptance tests

The design is wrong if any of these fails. The draft's second test — "one
unmodified program takes different meanings under different handlers" — is
deleted; it is analytically true of any free structure and therefore tests
nothing.

1. **Extension.** Adding backtracking, speculation, debate, human-in-the-loop
   approval, or a long-running monitor requires zero changes to the core, and
   each is written as a handler for `ask` per §8 rather than as a new effect.
2. **Multi-shot with authority.** A program that contains no branching
   vocabulary produces a single line of work under one `ask` handler and a tree
   under another, and cannot install either handler itself without holding the
   capability.
3. **Durability.** A continuation is captured, serialized, the process is
   killed, it is reloaded and resumed twice. Every effect crossed by the second
   resumption is replayed, compensated, isolated, or refused, according to its
   declared discipline, and the choice is recorded. Refusal is a pass only if
   the discipline says irreversible.
4. **Substitution.** Replacing a model with a human, a cache, a fixture, or a
   different model is a channel swap and touches no program. This is also what
   makes the system testable offline at all.
5. **Structure.** The core's specification can be stated without using any term
   from `AGENT.md` §4 — no *model*, *tool*, *goal*, *human*, *turn*,
   *session*. Grep is not the test; the specification is. And the host primitive
   set of §4.1 is unchanged: if a capability required a fourth primitive, the
   architecture was wrong, not the capability.

## 10. What is deliberately undecided

Named so that later choices are recognised as choices. Multi-shot resumption
has been removed from this list and promoted to §4.2; it was never a deferral.

- **The expression language.** Its syntax, whether it is typed, and whether
  effect signatures are tracked in the type system or checked dynamically.
- **Deep or shallow handlers.** Whether resuming re-wraps the handler (§4.5).
  This is an equational commitment the free structure does not settle, and it
  changes what a recursive handler means.
- **Concurrency.** Whether concurrent advancement is a handler or a property of
  the interpreter. §8 needs it and §6 needs cancellation with it; this is now
  the deepest open problem here.
- **Sharing of environments.** A continuation captures an environment, which
  may hold large values; addressing the continuation means addressing the
  environment, and the sharing discipline is unspecified.
- **Handler composition.** Ordering semantics when several handlers interpret
  overlapping signatures.
- **Capability granularity.** §4.4 fixes that authority exists and flows
  downward; it does not fix whether capabilities are per-effect, per-channel,
  or finer.
- **Cost of interpretation.** An interpreted core is slower than a compiled
  one. For workloads dominated by external latency this is likely irrelevant,
  but it is an assumption and not a measurement.

## 11. Standing method

- If effort concentrates in one subsystem, that subsystem is bearing weight it
  should not. A bug cluster is a design report, not a work queue.
- Numbers are derived, not chosen. A constant picked to make an equation
  solvable is a postulate picked to make a proof go through, and it cuts models
  out of the space.
- Prompts are data, addressed by digest and referenced by the program that uses
  them. Text compiled into the core is a captured free variable.
- Verification does not become a decision procedure. Evidence checks whether an
  implementation is faithful; it does not choose the design.
- A claim that a mechanism is weaker must say what it drops. A claim that it is
  smaller must show the deleted mechanism was not carrying extension.
