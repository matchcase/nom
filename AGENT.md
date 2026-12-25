# What an agent is

This document exists to constrain `ARCHITECTURE.md`. It is logically prior to
it: the architecture is a hypothesis, and this is the thing the hypothesis must
remain a model of.

It contains no usage examples, no user stories, and no reference to any
particular technology. That is deliberate. A constraint stated as a list of
workloads is an overfit to the workloads we happened to think of, and it dates
the moment agent technology moves. A constraint stated as necessary properties
does not.

The requirement is that this be **weak enough to be true of agents nobody has
built yet**, and **strong enough to reject things that are not agents at all**.
Both halves matter. Weakness alone selects the empty model.

---

## 1. The model

> **An agent is a computation that interleaves acting on and observing a world
> it neither controls nor fully observes.**

That is the whole definition. Everything in §2 is derived from it, not added to
it.

Two clauses are doing the work. *Interleaves* — action and observation
alternate, so the computation is not a single evaluation. *Neither controls nor
fully observes* — the world is external and partial, so the agent's only route
to knowledge about it is to act and see what comes back.

## 2. What follows necessarily

Each of these is a consequence of §1, and each forces something of any
architecture that claims to host agents.

### 2.1 Suspension

The world answers on its own schedule, not the computation's. An agent must
therefore be able to stop mid-computation, persist, and continue when an answer
arrives.

*Forces:* the state of an in-progress computation must be a value, not a stack
frame in some host language's runtime.

### 2.2 History-dependence

The world is partial, so what the agent knows about it is exactly what has come
back so far. There is no other source. Knowledge is therefore a function of
history, and any question about what the agent knows is a question about its
past.

*Forces:* a durable record of what was asked and what returned — and the record,
not a summary of it, is the ground truth.

### 2.3 Fallibility

An agent acts before it knows the outcome; that is what acting under partial
observation means. So some actions will be mistakes, and this is not a defect to
be engineered out but a consequence of the definition.

*Forces:* revision must be expressible — the ability to return to an earlier
state of the computation and proceed differently. An architecture in which the
only response to a mistake is to start over does not host agents; it hosts
attempts.

### 2.4 Irreversibility

Some actions cannot be taken back, because the world is not the agent's to
rewind. And even where the world is reversible, **observation is not**: once an
answer has come back, the agent's history contains it, and a computation cannot
un-know something.

This is in direct tension with 2.3, and the tension is constitutive rather than
accidental. Returning to an earlier state does not undo what was done from it.

*Forces:* actions must be distinguishable by whether they can be repeated,
compensated, or isolated. An architecture that treats all actions alike cannot
implement 2.3 without lying.

### 2.5 Boundedness

Acting takes time, and the world moves meanwhile. Whatever else is finite —
money, attention, patience, context — duration alone guarantees the agent cannot
do everything it might.

*Forces:* choosing what to do next is part of being an agent, not a scheduling
detail layered on top. Any architecture in which the order of work is fixed has
made that choice on the agent's behalf.

### 2.6 Non-closure

Some questions the agent cannot answer from its own resources — that is the
force of *does not fully observe*. It must be able to put a question to
something outside itself and wait.

Nothing in the definition says what that something is. It may be a person, a
sensor, a model, a cache, a program, or another agent. The architecture must not
know either.

*Forces:* deferral to an external answerer is a primitive, and what answers must
be substitutable without changing the computation that asked.

## 3. What this rejects

The model is only useful if it excludes things. It does.

- **A pure function.** No interleaving; evaluation does not consult a world.
- **A batch pipeline.** Acts, but does not observe and adapt within the same
  computation.
- **A bare evaluator with a disk.** This is the important one, because it is
  what maximising weakness selects if nothing constrains it. It fails 2.1, 2.4,
  and 2.6: it has no notion of suspending on an external answer, no notion of an
  action that cannot be replayed, and no notion of deferring to something it
  does not implement. It can *simulate* all three, which is precisely the point
  — so can a Turing machine, and that is why unconstrained weakness is
  degenerate.
- **A fixed control loop over a model and a tool set.** Fails 2.3 and 2.5: the
  order of work is decided in advance and there is no way back.

## 4. What this deliberately does not assume

Each of these is absent because no argument from §1 requires it, and every one
of them is a place where a stronger model would date badly.

- that the agent is, or uses, a language model
- that it uses tools, a filesystem, or a network
- that it communicates in natural language, or in text at all
- that it has a goal, an objective function, or any teleology
- that it is autonomous, or that it is supervised
- that it learns
- that there is one of it
- that there is a human anywhere
- that interaction has turns, sessions, or conversations
- that work terminates
- that it is intelligent

## 5. Tests of the model's weakness

The model is too strong if any of these is not an agent under it. These are not
requirements to build — they are probes for hidden specificity.

1. An agent that is a population, where the "computation" is a swarm and no
   member is distinguished.
2. An agent that never terminates, whose entire value is its ongoing behaviour.
3. An agent whose oracle is another agent, recursively, with no bottom.
4. An agent embedded in hardware, whose observations are sensor readings and
   whose actions are physical.
5. An agent that is a human being, with a computational substrate assisting.
6. An agent built on a technology that does not exist yet, whose relation to
   its world is nothing like inference.

All six pass. If a future case does not, the model was too strong and this
document is what changes — not the case.

## 6. How this is used

`ARCHITECTURE.md` proposes a substrate. This document is the constraint that
proposal must satisfy:

> **An architecture is admissible only if every computation satisfying §1–§2 is
> expressible on it without modifying its core. Among admissible architectures,
> prefer the weakest — the one asserting least about what an agent is.**

That ordering is the whole method, and both halves are load-bearing. Weakness
without admissibility selects the empty model (§3). Admissibility without
weakness selects whatever we happen to be building this year.

The direction matters too: **it is far easier to specialise a weak model into a
strong implementation than to generalise a strong one.** Every commitment made
early is paid for at every later step, and the ones made for convenience are the
expensive kind — they are invisible, because they look like facts about agents
rather than choices about architecture.

## 7. Falsifying this document

Name something that is uncontroversially an agent and violates one of §2.1–§2.6.
That is not a bug report against an implementation; it is a refutation of the
model, and the model is what gives way.
