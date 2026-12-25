# Fork is not a subsystem

The decisive test of "context as continuation". Design first, because if
this needs a new entity kind the thesis is wrong and the code should say so
before anything is built.

## The claim

nom can only resume the **frontier**. `recover` re-invokes the latest
continuation after a crash. There is no verb that takes a stored
continuation out of the log and invokes it with a *different* successor.

That one missing verb is the whole distance between having a stack and
having continuations. Everything still unexpressible needs it:

| architecture | what it needs |
|---|---|
| backtracking | invoke an **older** continuation |
| tree search | invoke **one** continuation *n* times |
| debate | invoke one continuation *n* times, join the disagreement |
| long-running task | **store** a continuation, resume it days later |

Multi-shot invocation is what Scheme's `call/cc` gives that a stack does
not, and nom's version is stronger than Chez's: because the continuation is
a durable value and replay is deterministic, it is multi-shot *across
process death*.

## The one wrong idea, in two places

A lineage is currently defined as **"the nodes tagged with this lineage"**.
It should be defined as **"a named position in the node DAG"**.

The node's `lineage` field is a *creation stamp* — which frame this node was
written into — not a membership claim about which paths may traverse it.
Two checks confuse the two:

1. `context-path` (context.sls) refuses to walk a node whose `lineage` field
   differs from the lineage being walked.
2. `apply-event` for `context-head-changed` (domain.sls) refuses to set a
   lineage's head to a node whose `lineage` field differs.

Both are defensive rather than load-bearing. Every caller of `context-path`
passes a head that came from `(state-context-head state lineage)`, so the
check never fires in normal operation; it exists to catch a caller mixing
two lineages by hand. The real invariants — the node exists, the chain is
acyclic — are checked separately and stay.

Relax those two and a lineage becomes a cursor into a shared DAG. Nothing
about frames breaks: a delegated child's first node has `parent #f`, so its
chain terminates at its own root and no walk leaks into the caller. That was
already true and is what makes the relaxation safe.

## Then fork falls out

**A fork is a cell in a fresh lineage whose head is an existing node.**

Compare what already exists:

- `apply-delegation` creates a child cell in a fresh lineage with head `#f`
  — an empty frame, arguments only.
- A fork creates a cell in a fresh lineage with head `X` — the frame
  inherits everything up to the fork point.

Same operation, parameterized by the starting head. Delegation is the
`#f` case.

And one level up, `send-message` has the identical shape, with frame zero
hardcoded in three places: the `make-work` lineage, the
`append-context-payloads` lineage, and the compile obligation's lineage.
Fork is `send-message` with the frame as an argument — which is exactly the
shape the frames change had, one level up, and exactly what the guiding note
means by a captured free variable.

## What it costs

- Two `ensure`s relaxed (a deletion).
- One event, reusing `context-head-changed`, to seed the new frame's head at
  the fork point. `(context-head-changed L' #f X)` — no new event shape.
- One principal command that parameterizes what `send-message` hardcodes.

No new entity kind. No new channel. No new subsystem. `workflow-cont` is
already the stored continuation, replay already reconstructs the state, and
frames already give a fresh context to resume into.

**If the implementation exceeds roughly this, the design is wrong and the
right move is to stop and say so, not to make it fit.**

## What to watch

- **Budget and authority.** A forked cell is new work in an existing
  session. It needs its own allocation from the session ceiling, and its
  effects need their own authorizations. Forking must not be a way to
  re-spend an authorization that was single-use.
- **The verification contract.** A fork inherits a request's goal but is not
  that request. Whether a forked cell can satisfy the original contract is a
  policy question, not an implementation detail.
- **Multi-shot cost.** Invoking one continuation *n* times means *n* worlds.
  A cell that names a world runs in a mount of it (`fork-context` may name
  one from a receipt), so forking the *context* without forking the *world*
  gives two cells writing to one filesystem.
  Tree search over code edits needs both, and that pairing is where the
  third fork question (assumptions, filesystems, contexts) gets answered.
