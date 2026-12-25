# The three forks are one fork

`FORK-AUTHORITY.md` ends by saying the pairing of a context fork with a world
fork "is the next design question, and it is the same one the three forks
raise (assumptions in an ATMS, filesystems in a worktree, contexts in a
frame). It should be answered before either mechanism grows a third."

`fork-context` shipped. This is the answer, written before the second
mechanism grows.

## 1. What a fork is

A fork is one operation: **re-enter a continuation with something different.**
What differs is the only thing that distinguishes the three.

| fork | what differs | where nom keeps it |
| --- | --- | --- |
| context | the record the cell compiles | the context-node DAG, in the log |
| world | the filesystem it acts on | a `dynamic-wind` extent, in one process's memory |
| assumptions | the facts it believes | nowhere; not built |

Set out this way the answer is already visible, and it is not "make all three
use `call/cc`".

## 2. Why the context fork is durable and the world fork is not

`fork-context` survives process death, and it costs nothing to make it do so,
because a frame is a **position in a DAG that is already in the log**. A
`lineage` names a node; the node's parents are events; re-entering the frame
is a walk, not a replay. Nothing has to be re-executed and nothing has to be
held in memory between invocations. That is the whole reason nom claims a
durable log is *stronger* than in-process `call/cc`: the continuation is a
value in a database, so it can be invoked tomorrow, from another process, in
any order, any number of times.

`speculate.sls` was the opposite, and it is worth being blunt about it: **it
was the harness nom was built to replace, living inside nom.** It captured a
real Chez continuation, mounted a git worktree in a `dynamic-wind`
before-thunk, and re-invoked the continuation to remount — genuinely elegant,
tested, and gone the instant the process dies. Its variants were thunks. Its
worlds were mounts. Neither was a fact. Nothing in the harness core called it;
only its own three test files did.

So nom briefly contained both theses. The one it argues for is in
`fork-context`. The other was **deleted rather than extended** when §6's
order was carried out: its winder pair survives as the mount primitive
(`world-mount!`, `research/MOUNT-CAPTURE.md`), its `call/cc` does not.

## 3. The unification

The rule the context fork follows, stated so the other two can follow it:

> **Anything a fork must vary has to be a durable, content-addressed position
> in a DAG. Materialising that position is a separate, disposable act.**

Frames already obey it. The other two can:

- **A world is a position in the commit DAG.** Git supplies exactly what a
  lineage supplies — a content-addressed, immutable, forkable position with
  parent pointers. A commit hash *is* a world. A worktree is not a world; it is
  a **mount** of one, the way a rendered prompt is not a context but a
  projection of one. The prototype's winder already took a `base-ref`, so the
  position was already an argument; it simply was not a fact anyone recorded.

- **An assumption set is a position in a justification DAG.** That is what an
  ATMS environment already is: a set of assumptions, with derived beliefs
  labelled by the environments that support them. `fork_focus` is a move to
  another position, not a copy of a belief store.

Three DAGs. Three positions. One mechanism.

A cell's frame is one field today (`lineage`). Under this reading it is a
**triple** — (context position, world position, assumption position) — and a
fork is naming a different triple. The three verbs collapse into one verb with
three arguments, defaulting to "same as the caller's".

## 4. What that makes `dynamic-wind`

Not the fork primitive. The prototype said "the remount IS the fork
primitive", and that was the sentence this section retracts.

`dynamic-wind` is what **materialises** a position and tears it down: mount
this commit at this path, unmount it on the way out. That is real and worth
keeping — the after-thunk-on-every-exit guarantee is exactly right for a mount,
and the `keep-mounted?` flag that survives a promotion jump is a genuinely
sharp piece of work. But it belongs to *execution*, beneath the fork, in the
same layer as the process runner. It is not the thing that makes a second
future exist. The log is.

The test of this claim is a question the deleted prototype could not answer:
kill the process mid-speculation and ask which variants ran. Under the triple,
the answer is in the log, and the mounts are re-derivable from it.

## 5. Why this is not "just add two fields"

Three real costs, stated so they are not discovered as bugs.

**Effects become world-relative.** Every tool today resolves against one
session workspace. A world position means `with-workspace-directory` takes the
cell's world, execution digests are computed against it, and the `expected`
precondition on `write-file` is a precondition *in that world*. This is the
half `FORK-AUTHORITY.md` §5 already identified as missing: two cells forked
from one point hold the same stale digest, so the second write is correctly
refused and uselessly refused. Under world positions they are writing to
different worlds and both proceed — which is the point, and which is also a
new way to be wrong, because two worlds that both succeed must eventually be
reconciled or one discarded.

**Promotion is a merge, and merges fail.** Today a promoted world just stays
mounted. With durable worlds, promotion means moving the session's world
position to a child of the branch that won, and that can conflict. There is no
honest way to make that automatic; it is a decision, which means it is a
command, which means it is a new entry in the closed command vocabulary and
needs its own authority path.

**The ATMS leg is the least ready.** A context DAG and a commit DAG both exist
and are already content-addressed. A justification DAG does not exist here at
all, and adding one before the world leg is done would be building the third
mechanism before the second is honest — precisely what the sentence at the top
of this file warns against.

## 6. The order

1. **World positions.** `work-attempt` gains a world alongside its lineage, and
   `fork` may name one. Mounting becomes a runtime concern keyed by that
   durable id. `speculate.sls` was **deleted rather than extended** here: its
   winder pair survives as the mount primitive (`world-mount!`), its `call/cc`
   does not.
2. **Promotion as a command,** with the merge decision explicit and audited.
3. **Assumptions,** once the first two share one shape and the shape has
   survived contact.

Nothing here should be built until step 1's authority questions are answered
the way the fork's were — and the sharpest one is already visible: *a world is
a place effects happen, so who may name one?* A principal who can fork into an
arbitrary commit can run auto-approved tools against a tree the session never
reviewed.
