# What a fork may do

Answered before building the verb, because the command-algebra horizon says
why: *"A new command means a new way for a principal to affect session
state, which means a new authority path that needs its own validation and
audit trail."* Three of the four questions settle cleanly. The fourth
constrains the implementation, and the fifth is genuinely open.

## 1. Budget — no new authority. Settled.

The session budget is one entity with a `session-ceiling`, and
`reaccount-budget` exhausts it whenever `reserved + settled + unsettled`
crosses that ceiling. The gate is global and applies at reservation time,
not per cell.

So a forked cell reserves exactly as any cell does, and forking cannot
exceed the ceiling. It can spend the budget *faster* — but so can
`send-message`, and a principal who can send a message can already exhaust
a session. **Fork grants no spend authority that a principal does not
already hold.**

## 2. Authorization replay — no hazard, and this constrains the design

An authorization is durable, `single-use`, bound to an execution digest,
and transitions to `consumed` with a `consumed-by`. The obvious worry is
that forking hands back a second live authorization for an execution that
already ran.

It does not, **because a fork rewinds the context and not the state.** The
new cell is created in the current state — every entity at its current
revision, every consumed authorization still consumed. What is "old" is
only the context head: the frame the cell compiles from.

This is the load-bearing design constraint and it should be written into
the implementation rather than left as a property that happens to hold:

> A fork must never be implemented as *replay to sequence N and continue.*

That is the obvious implementation and it is the wrong one. It would
reconstruct a state in which authorizations were unconsumed, reservations
unsettled, and effects unobserved — handing a principal a way to re-spend
authority the record says was already spent. The correct implementation
creates an ordinary cell in a fresh frame whose head is an existing node,
and touches no other entity.

## 3. Scope and cancellation — inherits. Settled.

A forked cell takes a scope like any other work, and `open-work` already
validates `scope-accepts-work?`. Cancellation is scope-keyed, so cancelling
a scope reaches its forks. A fork cannot outlive the scope it was opened
in, which is the right default: a fork is work in this session, not a
detached process.

## 4. Verification — a fork is a different request. Settled by construction.

A forked cell carries its own verification contract, because it carries its
own work-request. It inherits a *history* from the fork point; it does not
inherit the original request's contract or its verdict. A fork therefore
cannot satisfy the request it forked from, and `nom ledger` continues to
tally states and verdicts apart. Nothing needs adding.

## 5. The world — open, and the authority model shows why

Forking the context does not fork the filesystem. Two cells resumed from
one point write to one workspace.

The authority model already makes this **safe**: `write-file` is authorized
against an exact `absent`-or-SHA256 precondition, and `apply-patch` against
a Git state digest. Two cells forked from the same point both hold the same
stale expectation, so the first write succeeds and the second is *refused*
— not silently clobbered. The receipt records the refusal honestly.

And that is exactly why context-only forking is insufficient for the thing
it was wanted for. Safe-but-refused is correct and useless for tree search:
the second branch does not corrupt anything, it simply cannot proceed.

**So the fork verb is sound for what it addresses — backtracking and
branching over *conversation*, where the world is read rather than written
— and incomplete for branching over *edits*.** Tree search over code needs
the context fork paired with a world fork, and nom already forks worlds:
the prototype's `speculate.sls` mounted a git worktree per candidate as a
`dynamic-wind` extent, so re-entering the extent remounted the world.

That pairing is the next design question, and it is the same one the three
forks raise (assumptions in an ATMS, filesystems in a worktree, contexts in
a frame). It should be answered before either mechanism grows a third.

**Answered in `THREE-FORKS.md`:** they are one fork over three DAGs. What
makes the context fork durable is that a frame is a position in a DAG that is
already in the log; a world can be one too, because a commit is exactly that.
Which makes `dynamic-wind` the thing that *materialises* a position rather
than the fork primitive the (since deleted) prototype called it.

## What this changes about the build

- The verb is worth building, with the constraint in §2 stated in the code
  and pinned by a test: forking must leave every authorization, reservation
  and effect at the revision it already had.
- Its documented scope is conversational branching. Claiming tree-search
  over edits would be claiming §5 is solved when it is not.

## Addendum: which nodes are legal fork points

Written after the verb shipped, because a review found the question had not
been answered — the source cited this file as having settled the authority
questions, and it had settled the *state-rewind* question and said nothing
about which frames are forkable. Two restrictions were candidates. Both are
refused, and the reasons are worth keeping because both look prudent.

### Not "a node in the session's own frame"

Any context node in the session is a legal fork point, including one written
by a delegated child cell into its private frame. A principal can therefore
lift a child's working history into a cell of their own scope.

This grants nothing. Every frame is already readable session-wide through
`client-context`, which lists one frame per cell and walks the frame it is
given — a principal who can fork a child's context could already read it and
paste it into a `send`. And authority does not travel with context: a fork
inherits nodes, never authorizations. The forked cell proposes its own
operations, which are approved or refused on their own merits under the
scope the fork names.

An ownership rule would introduce frame ownership — a concept nothing else
in the system has — in order to withhold what the principal can already
read. It is a larger system that protects nothing.

What it would protect against, if anything, is a *future* nom where frames
belong to different principals. That is a real design question and it is not
this one; when frames get owners, they get owners everywhere, and this verb
inherits the answer along with `client-context`.

### Not "a protocol-closed node"

`fold` requires `protocol-boundary-closed?` of its anchor, on the stated
grounds that a summary cannot come between an assistant turn and the results
that belong to it. A user message is a stronger intrusion than a summary, so
the same rule looks like it should apply here — and applying it is a
one-line `ensure`.

It is wrong twice.

First, mechanically: `make-user-node` writes `(protocol-closed #f)` on every
user message. Every prompt in the record is a protocol-open node, so the rule
forbids forking at a prompt — "try this differently", the single most useful
thing the verb does.

Second, and the reason the analogy fails: **a fold replaces, a fork does
not.** A fold writes a summary node into the record in place of the nodes it
covers, so a mid-group anchor destroys the call/result pairing permanently
and for every later compile. A fork writes nothing into the frame it forks
from. Its mid-group prefix degrades to a fenced turn in the *new* frame's
prompts alone, which is the same fallback `plan-native-wire` already gives
every provider without native tool replay. Fidelity is lost, in one frame,
recoverably; nothing is destroyed.

So the condition is the whole of it: **the fork point must be a context node
that exists.** `append-context-payloads` enforces the same thing a layer
down, as "a frame may only begin at a node that exists".
