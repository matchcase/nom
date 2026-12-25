# The stack never pops

A design report, not a work queue.

## The measurement

`bench/run/fanout-ox.sqlite3` — the delegation environment, live on
ox-alpha-free, 652 events. Four cells: one parent, three children spawned
by `nom_delegate` and collected through one join.

Every context node in that store — all 32 — lives on `lineage:main`, and
every one of them is in the parent's compiled path. Broken down by the cell
whose provider attempt authored it:

| cell | nodes | model-authored bytes |
|---|---|---|
| parent | 4 | 5,189 |
| child A | 5 | 13,992 |
| child B | 5 | 10,832 |
| child C | 3 | 6,553 |

**31,377 of 36,566 bytes — 86% — of the parent's context is child
transcript.** Three sub-computations ran, returned, and left their entire
working history in the caller's context. What a call would have kept is
three results.

## What that means

`nom_delegate` is documented as the call. It is not one. It spawns, and it
joins, and nothing pops: the child's frame is spliced into the parent's
lineage instead of collapsing to its return value.

So context growth in nom is not, today, a stack-depth problem being solved
by a stack. It is a flat append being managed by compaction — which is why
the fold subsystem exists at the size it does: a `fold-request` entity with
seven states, ~80KB of context.sls, a retry class, a covered-pin digest, a
schema/decoder/validator triple that has to agree on which byte bound it
means, and a live soak apparatus to prove any of it fires.

That subsystem is doing the work `return` would have done for free.

## The rule this violated

From the project's own guiding intuition, recorded before this session:

> Context growth is a *stack depth* problem, not a compaction problem: a
> returned sub-computation's transcript should be dropped, keeping only its
> result (`nom_delegate` already is this call). The fold subsystem is
> compensating for a call discipline nom already has.

The parenthesis is the part that turned out to be wrong, and it is the load
-bearing part. nom does not have the call discipline. It has the *syntax*
of one.

## What it took (resolved)

The fix is one sentence: **a cell now says which frame it is in.**

nom already had the stack. `state-context-heads` is a table keyed by
lineage, context nodes already carry a lineage, and
`append-context-payloads` already takes one. Every push just named frame
zero, because `(session-lineage state)` was hardcoded at each of the eleven
append sites and, one level down, inside `make-assistant-node` and
`make-tool-node` themselves.

So:

- `work-attempt` carries `lineage`. Root cells get the session's; a
  delegated cell gets `(derived-id 'lineage join-id kind)`.
- The six cell-authored append sites and both node constructors take the
  frame from the cell. The three principal-authored sites -- send-message,
  steer, respond-user-wait -- correctly stay on the root frame.
- A child opens on its own empty frame with the delegation prompt as its
  argument, rather than inheriting the caller's history.

**The return needed nothing written at all.** The synthesis obligation has
always carried `((join-outcomes ,outcomes))` into the parent's next
request. Once children stop spilling transcripts into the caller's lineage,
join simply *is* a return. No new entity, no new channel, no new mechanism:
a hardcoded constant became a parameter and a subsystem's job disappeared.

Pinned in architecture-tests, which already drove a real two-child split
offline: each child has its own frame, the children do not share one, no
node written in a child's frame reaches the caller's, and the children
genuinely wrote nodes into their own. Break-tested by putting children back
on the session lineage.

One semantic consequence to watch: the delegate prompt is now an argument
list and has to be complete. A caller that relied on the child seeing its
history will find the child cannot.

## What follows

The move is a deletion, not a feature.

1. **Give a child cell its own lineage.** It already has its own work
   attempt, its own provider attempts, its own budget allocation. The
   lineage is the one thing it shares, and sharing it is what welds the
   frame open.
2. **Make join a return.** The parent's context gains the join result. The
   child's transcript stays in the store — it is durable, replayable,
   inspectable, and that is the point of an event log — but it is not in
   the compiled prompt, because the call returned.
3. ~~Then measure the fold subsystem again.~~ Done; see below. On this evidence it should
   lose most of its reason to fire on any well-structured task, and what
   remains is the honest case: a single cell whose own linear history
   outgrows its window. That is a much smaller thing to own than what is
   there now.

The order matters. Improving the fold before doing this is optimising the
compensator.

## The measurement, after — RETRACTED

Everything this section originally reported was measured on children that
could not see their own work, and the conclusion drawn from it was wrong.

**The change was half-wired.** Frames parameterised every site that decides
where a node is *written* and no site that decides which frame a request
*compiles*. A delegated cell wrote into its own frame and read the
caller's. From its second turn onward it never saw its own tool results.

The numbers, restated with what they actually meant:

- A child's frame grew to 304,273 bytes across 27 nodes while every request
  it sent stayed at ~7,950 bytes with an identical prefix digest — the same
  prompt, eight times. It read a 60 KB file eight times and was shown the
  result zero times.
- On the live run, child input tokens were flat across ten turns against
  frames of 73,020 / 49,286 / 36,663 bytes. Requests did not grow with the
  frame because the frame was not in them.
- The reported "caller holds 4% of the context" is arithmetically true and
  inferentially empty. The caller was decoupled from its children because
  the children were decoupled from everything.
- The reported "4.5× as much total work" was three children looping, and
  none of that volume entered a request.

And the explanation offered for the failed run — *"the child rediscovers
the caller's findings at the caller's expense … the fix is a prompt, not
machinery"* — is retracted outright, not amended. The children were
amnesiac. Two of three spent their whole budget re-issuing tool calls whose
results they could not see. The `nom_delegate` description was rewritten on
that wrong diagnosis; it now describes behaviour the harness did not have
until the read sites were fixed.

Found by two independent review passes, which agreed. What neither the four
frame checks nor the four fold checks could see: all eight were about node
*placement*, and placement was never the broken half. The check that would
have caught it on day one is one line — a running cell's provider attempt
must be anchored to a node in its own frame — and it is now in
accumulate-tests, break-tested against the exact shipped state.

## The measurement, redone — offline, because the live one cannot be had

The live benchmark could not supply this. `fanout` has now failed five
consecutive times on ox-alpha-free: four before delegating at all, and once
with `invalid delegated cell kinds`. It is not an instrument for this
question and no more free runs will be spent on it.

The scripted delegating scenario in accumulate-tests is, and it reports the
real compiled request size. A child's requests, turn by turn, against its
own frame of twenty-five nodes:

    6,335 → 69,069 → 73,219 → 70,689 → 69,846 → 74,062 → 74,905 → 71,532 → 72,376

Before the read sites were fixed the same series was

    6,335 → 7,950 → 7,951 → 7,950 → 7,950 → ...

flat, with an identical prefix digest, while the frame grew to 304 KB. The
first request is the same in both — an empty frame plus the delegation
prompt, which was always correct. Every request after it now carries the
frame, growing more than tenfold as the child works.

**That is the property, and it is pinned rather than observed once.**
`a-childs-requests-grow-with-its-frame` asserts the last request exceeds
twice the first, because *flat* is the failure mode and a check for "merely
different" would pass on noise. Break-tested by reverting all three read
sites to the shipped state.

A live delegating run is still owed for the end-to-end story, and needs an
environment the model can actually complete.

## The methodological error underneath

This was found while acting on a parity map that ranked work by "what would
actually block nom on a real repository". That ranking is the error. The
project's rule is explicit — never rank design work by expected usefulness,
because chasing usefulness is how a system accretes specificity — and the
whole map inherited it. A rival's feature list is the strongest possible
form of that gravity: it is a ranking by someone else's foreseen uses.

The measurement above cost one query against a store that already existed.
It was available the entire time.

---

# Step 3: what the fold still owes

## What frames already settled

Delegation-driven fold pressure on a caller is gone, and that did not need a
fold measurement to establish -- the byte measurement above is the same
fact. A caller held 100% of its session's context; it now holds 4%, and the
run that produced that number did four and a half times the work of the one
before it without the caller growing. Fold pressure is a function of a
frame's size, and a caller's frame no longer grows with what it delegates.

What remains for the fold is the honest case it was always for: **one cell
whose own linear history outgrows its window.** That case is unchanged by
frames and always will be.

## The instrument problem

Confirming the other half live -- that folds now fire in child frames rather
than the caller's -- did not work. `fanout` failed four consecutive times on
ox-alpha-free, three of them before delegating at all, every one with
`malformed-provider-response ... "unknown provider tool call"`: the model
calling a tool that does not exist and exhausting its corrections. One
earlier pass now looks like the outlier.

A benchmark that fails for reasons unrelated to what it measures is not an
instrument. Fold behaviour under delegation needs a **scripted, deterministic
workload** -- nom has scripted provider adapters and `smoke.ss` already
drives whole sessions with them -- rather than more free runs against a model
that cannot reliably reach the branch. That is the next measurement, and it
should be built before it is spent.

## The deletion step 3 pointed at, and why it is withdrawn

**Correction.** The section below argued that the third fold bound should be
deleted because its values "are not chosen, they are solved". That was a
misreading, and the code is better than it credited.

`route-segment-limit` is *already* solved, and it is solved from exactly
this quantity. The invariant is stated in policy.sls:

    source + rebase >= ceiling + 2 * turn

and the comment beside it says the segment limit "is solved for instead of
guessed", substituting the allowance into that inequality and taking
equality. So the system already derives a quantity from these bounds rather
than trusting them, and `validate-provider-capacity!` checks the result at
startup rather than assuming it. The move this note proposed -- derive
something from the window instead of configuring it -- is one the file made
before I got here, at a different variable.

That also disposes of the "barely independent" argument. `source` and
`tail` appear as a sum because the invariant is *about* their sum; that is
the constraint having a shape, not two knobs duplicating each other. They
are two free inputs to one solved output, and the split between them is
meaningful: `source` bounds what a single fold can swallow, `tail` bounds
what may accumulate behind a landed summary.

What survives is the first point only, and it needed no deletion to fix.
The third bound caused a live outage because it sat adjacent to the
candidate bound and both were read positionally, in four files, as
`(list-ref limits 2)` and `(list-ref limits 3)`. That is a naming and
access problem, and it is already closed: `fold-limits-source-bytes`,
`-candidate-bytes` and `-tail-reserve-bytes` are the only legal readers now
and `match-tagged-list` pins the arity behind them. No caller counts.

The lesson for me is the one this file already makes about the parity map:
I went looking for a deletion because deletions are the right shape of
work, and argued myself into one the evidence did not support. Wanting the
answer to be a deletion is its own version of ranking by expected
usefulness.

## The original argument, for the record

`fold-limits` carries three configured bounds -- source, candidate, tail
reserve. The third is the one worth removing, and the case against it is
already on the record:

1. **It caused a live outage.** `fold-tool` advertised the tail reserve while
   `activate-fold` enforced the candidate bound, so every schema-obeying
   model wrote summaries that could never activate. The response decoder had
   the same confusion and kept it for longer. Two adjacent numbers with
   similar names, read positionally, in four files.
2. **It is barely independent.** Of its four load-bearing uses, two read it
   only as `source + tail-reserve` (the window solve in policy.sls, the
   split-point check in provider.sls) and a third is the constraint
   `candidate + tail-reserve < usable`. Only the post-fold envelope uses it
   alone.
3. **Its values are not chosen, they are solved.** The shipped defaults are
   the literals 150000 / 32768 / 152400, and the fixtures carry 62432 -- a
   number nobody picks. `route-segment-limit` is already *derived* from this
   same inequality, with a comment saying so. Half the arithmetic is solved
   and half is knobs.

None of which holds up, for the reasons above. The one real defect in this
area was the positional reads, and those are gone.
